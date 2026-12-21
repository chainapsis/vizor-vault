import Foundation

enum IOSSetupBackupPhase: String {
  case restoreInput, backupIntroduction, backupExhausted, backupConfirmed, saving
}

enum IOSSetupBackupAction: String {
  case revealWords, showWordsAgain, beginQuiz, save, resumeDisplay
}

/// Public UI correlation only. Custody tokens, credentials and word data are
/// owned by the native recovery presentation and never enter these maps.
struct IOSSetupFlowRequest {
  let id: String
  let generation: Int64?
  let revision: Int64?
  let mode: IOSRecoveryMode?
  let method: IOSWalletCredentialMethod?
  let useBiometrics: Bool?
  let action: IOSSetupBackupAction?

  static func parse(_ command: String, _ arguments: Any?) -> Self? {
    let keys: Set<String>
    switch command {
    case "beginSetupFlow": keys = ["version", "id", "mode", "profile"]
    case "continueSetupFlow":
      if (arguments as? [String: Any])?["action"] != nil {
        keys = ["version", "id", "generation", "revision", "action"]
      } else { keys = ["version", "id", "generation", "revision", "method", "useBiometrics"] }
    case "readSetupFlow", "cancelSetupFlow", "awaitSetupTermination": keys = ["version", "id", "generation"]
    case "awaitSetupCompletion": keys = ["version", "id", "generation", "revision"]
    default: return nil
    }
    guard let source = arguments as? [String: Any], Set(source.keys) == keys,
          integer(source["version"]) == 1,
          let id = source["id"] as? String, id.utf8.count == 64,
          id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
    var mode: IOSRecoveryMode?
    var method: IOSWalletCredentialMethod?
    var biometrics: Bool?
    var action: IOSSetupBackupAction?
    if command == "beginSetupFlow" {
      guard source["profile"] as? String == "ios-keychain-device-passcode" else { return nil }
      switch source["mode"] as? String {
      case "create": mode = .create
      case "restore": mode = .restore
      default: return nil
      }
    }
    if command == "continueSetupFlow", keys.contains("action") {
      guard let value = source["action"] as? String, let parsed = IOSSetupBackupAction(rawValue: value) else { return nil }
      action = parsed
    } else if command == "continueSetupFlow" {
      switch source["method"] as? String {
      case "pin": method = .pin
      case "password": method = .password
      default: return nil
      }
      guard let value = source["useBiometrics"] as? NSNumber,
            CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
      biometrics = value.boolValue
    }
    let generation = source["generation"].flatMap(integer)
    let revision = source["revision"].flatMap(integer)
    guard !keys.contains("generation") || generation != nil,
          !keys.contains("revision") || revision != nil else { return nil }
    return Self(id: id, generation: generation, revision: revision,
      mode: mode, method: method, useBiometrics: biometrics, action: action)
  }

  private static func integer(_ value: Any?) -> Int64? {
    guard let number = value as? NSNumber,
          CFGetTypeID(number) != CFBooleanGetTypeID(),
          ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"].contains(String(cString: number.objCType)),
          number.int64Value > 0, number.uint64Value <= UInt64(Int64.max) else { return nil }
    return number.int64Value
  }

  var absent: [String: Any] {
    ["version": 1, "id": id, "generation": generation!, "phase": "absent"]
  }
}

/// Thin main-thread relay for `vault_setup_*` and lifecycle events 81..83.
/// Rust owns every setup phase, revision, transition, deadline, suspend/resume
/// window, quiz cause ranking, cleanup verdict and terminal outcome.
final class IOSSetupFlowOwner {
  private let work: IOSPrivateWorkRegistration
  typealias Snapshot = [String: Any]
  typealias Reply = (Snapshot) -> Void
  typealias Start = (IOSWalletCredentialMethod, Bool, @escaping () -> Void) throws -> Void
  let id: String
  let generation: Int64
  var ticket: UInt64 { work.ticket }
  private let mode: IOSRecoveryMode
  private let lifecycle: IOSLifecycleDriver?
  private let capability: IOSVaultBiometrics.SetupCapability
  private let idle: IOSIdlePreferenceController
  private let start: Start
  private let resumeCredential: Start
  private let continueBackup: (IOSSetupBackupAction) throws -> Void
  private let credentialChildTicket: () -> UInt64
  private let workExecutor: ((UInt64, UInt32, UInt32, IOSWalletBytes, @escaping (UInt32, IOSWalletBytes) -> Void) -> Void)?
  private let cancelPresentation: () -> Void
  private var pendingContinue: Reply?
  private var completionWaiter: Reply?
  private var terminationWaiter: Reply?
  private var cancellationWaiters: [Reply] = []
  private var acceptedCreateSave = false
  private var quizReadAnsweredLocal = false
  private var effectsReported = false
  private var erasePending = false
  private let relay = RustOwnerRelay(.setup)
  // Cleanup can replace Rust's refusal before the terminal receipt is published.
  private var disclosureInterruption: IOSVaultFailure?
  private var cleanupFault = false
  private var presentationClosed = false
  private var awaitingRootDrain = false
  func requireRootDrain() { awaitingRootDrain = true }
  func rootDrained(confirmed: Bool) {
    awaitingRootDrain = false
    if !confirmed { markFault() }
    finishIfReady()
  }
  private var nativeCleanup: Result<Void, IOSVaultFailure>?
  private var terminalReceipt: Snapshot?
  private var releasedWordsRevision: Int64?
  var endDisplay: (String, @escaping (Bool) -> Void) -> Void = { _, complete in complete(true) }
  var blockStorage: () -> Void = {}
  private func markFault() {
    cleanupFault = true
    blockStorage()
  }
  private func closePresentation() {
    guard !presentationClosed else { return }
    presentationClosed = true
    cancelPresentation()
  }
  private var settledLocal = false
  private var waitingForAddition = false
  var isSettled: Bool { settledLocal && !waitingForAddition }
  private var beginRefused = false
  private var quizWakeOwner: String { "setupQuiz:\(id):\(generation)" }
  private var rawSnapshot: VaultSetupSnapshot {
    let value = vault_setup_snapshot(ticket)
    if admitted && !settledLocal && !effectsReported && value.ticket != ticket && !cleanupFault {
      markFault()
    }
    return value
  }
  private var admitted = false
  var revision: Int64 { Int64(rawSnapshot.public_revision) }
  var displaySuspended: Bool { (rawSnapshot.flags & VAULT_SETUP_FLAG_SUSPENDED) != 0 }
  var quizScopeActive: Bool {
    let s = rawSnapshot
    return s.phase == VAULT_SETUP_PHASE_QUIZ_READY ||
      (s.phase == VAULT_SETUP_PHASE_WORDS_READY && s.flags & VAULT_SETUP_FLAG_WORDS_RELEASED != 0)
  }
  var quizDisplayActive: Bool {
    let s = rawSnapshot
    return s.phase == VAULT_SETUP_PHASE_QUIZ_READY && (s.flags & VAULT_SETUP_FLAG_SUSPENDED) == 0
  }
  var quizReadAnswered: Bool { quizReadAnsweredLocal }
  var isQuizReady: Bool { rawSnapshot.phase == VAULT_SETUP_PHASE_QUIZ_READY }
  var isTerminal: Bool {
    if beginRefused { return true }
    switch rawSnapshot.phase {
    case 0, VAULT_SETUP_PHASE_COMPLETED, VAULT_SETUP_PHASE_CANCELLED,
         VAULT_SETUP_PHASE_CANCELLED_AFTER_BACKUP_EXHAUSTION, VAULT_SETUP_PHASE_FAILED: return true
    default: return false
    }
  }
  var isPublicChoice: Bool {
    let p = rawSnapshot.phase
    return !isTerminal && p != VAULT_SETUP_PHASE_CREDENTIAL && p != 0
  }
  var canRewindCredentialChild: Bool {
    let s = rawSnapshot
    return s.phase == VAULT_SETUP_PHASE_CREDENTIAL
      && (s.flags & VAULT_SETUP_FLAG_CREDENTIAL_REWOUND) == 0
      && pendingContinue != nil
  }

  init(work: IOSPrivateWorkRegistration, id: String, generation: Int64, mode: IOSRecoveryMode,
       lifecycle: IOSLifecycleDriver? = nil,
       credentialChildTicket: @escaping () -> UInt64 = { 0 },
       capability: IOSVaultBiometrics.SetupCapability,
       idle: IOSIdlePreferenceController = .shared,
       start: @escaping Start, resumeCredential: @escaping Start = { _, _, _ in throw IOSVaultFailure.invalidInput },
       continueBackup: @escaping (IOSSetupBackupAction) throws -> Void,
       workExecutor: ((UInt64, UInt32, UInt32, IOSWalletBytes, @escaping (UInt32, IOSWalletBytes) -> Void) -> Void)? = nil,
       cancel: @escaping () -> Void) {
    precondition(generation > 0)
    self.work = work; self.id = id; self.generation = generation; self.mode = mode
    self.lifecycle = lifecycle; self.credentialChildTicket = credentialChildTicket
    self.capability = capability; self.idle = idle
    self.start = start; self.resumeCredential = resumeCredential
    self.continueBackup = continueBackup; self.workExecutor = workExecutor; self.cancelPresentation = cancel
  }

  @discardableResult
  func begin(facts: UInt32) -> VaultLifecycleResult {
    let m = mode == .create ? VAULT_SETUP_MODE_CREATE : VAULT_SETUP_MODE_RESTORE
    let res = vault_setup_begin(ticket, m, IOSMonotonicClock.milliseconds(), facts)
    if res.status != 0 || res.reply != 0 { beginRefused = true }
    admitted = !beginRefused
    relay.apply(res, block: markFault) { lifecycle?.apply($0) }
    return res
  }

  private func checkedEffect(_ result: VaultLifecycleResult) -> Bool {
    let confirmed = relay.apply(result, block: markFault) { lifecycle?.apply($0) }
    if !confirmed { closePresentation(); finishIfReady() }
    return confirmed
  }

  func drain(workHandler: ((VaultSetupWork) -> Void)? = nil) {
    relay.drain { _ in drainSnapshot(workHandler) }
  }

  private func drainSnapshot(_ workHandler: ((VaultSetupWork) -> Void)?) {
    let snap = rawSnapshot
    if waitingForAddition {
      // The local cleanup receipt cannot settle waiters until Rust acknowledges
      // the addition handoff. A lost snapshot or ACK supersedes that receipt.
      if snap.ticket == ticket && snap.retry_delay_ms != 0 { return }
      waitingForAddition = false
      if snap.ticket != ticket || !checkedEffect(vault_setup_ack(ticket, snap.revision)) {
        if !cleanupFault { markFault() }
        terminalReceipt = Self.failedReceipt(snapshot, prior: snap, interruption: disclosureInterruption)
      }
      deliverTerminal(snapshot)
      return
    }
    guard snap.ticket == ticket else {
      guard !settledLocal, !beginRefused else { return }
      markFault()
      closePresentation()
      finishIfReady()
      return
    }
    guard snap.retry_delay_ms == 0 else { return }
    guard !settledLocal, !erasePending, snap.action != 0 else { return }
    if (snap.action & VAULT_SETUP_ACTION_PROMPT) != 0 {
      guard checkedEffect(vault_setup_ack(ticket, snap.revision)) else { return }
      if snap.phase == VAULT_SETUP_PHASE_CHOICE
          || snap.phase == VAULT_SETUP_PHASE_INTRODUCTION
          || snap.phase == VAULT_SETUP_PHASE_RESTORE_INPUT {
        if snap.phase != VAULT_SETUP_PHASE_CHOICE && credentialChildTicket() != 0 { return }
        let cb = pendingContinue; pendingContinue = nil
        cb?(Self.mapSnapshot(snap, id: id, generation: generation, capability: capability))
      }
    } else if (snap.action & VAULT_SETUP_ACTION_WORK) != 0 {
      if snap.phase == VAULT_SETUP_PHASE_WORDS_READY || snap.phase == VAULT_SETUP_PHASE_QUIZ_READY {
        guard checkedEffect(vault_setup_ack(ticket, snap.revision)) else { return }
        return
      }
      let item = vault_setup_work_native(ticket)
      let kind = item.work
      let rev = item.revision
      defer {
        if let p = item.bytes.data, item.bytes.len > 0 { _ = memset_s(p, item.bytes.len, 0, item.bytes.len) }
        vault_mobile_free(item.bytes)
      }
      if let workHandler {
        workHandler(item)
        guard checkedEffect(vault_setup_ack(ticket, snap.revision)) else { return }
      } else if let workExecutor, kind != VAULT_SETUP_WORK_NONE {
        guard checkedEffect(vault_setup_ack(ticket, snap.revision)) else { return }
        let input = IOSWalletBytes(count: item.bytes.len)
        if let bytes = item.bytes.data { input.pointer.update(from: bytes, count: item.bytes.len) }
        workExecutor(ticket, kind, rev, input) { [weak self] status, out in
          defer { out.erase() }
          guard let self else { return }
          let doneRes: VaultLifecycleResult = out.withBytes { ptr in
            vault_setup_work_done(self.ticket, kind, status, rev,
              ptr.baseAddress, ptr.count, IOSMonotonicClock.milliseconds())
          }
          self.relay.apply(doneRes, block: self.markFault) { self.lifecycle?.apply($0) }
        }
      } else {
        guard checkedEffect(vault_setup_ack(ticket, snap.revision)) else { return }
      }
    } else if (snap.action & VAULT_SETUP_ACTION_SECRET_ERASE) != 0 {
      let reason: String
      if displaySuspended { reason = "suspended" }
      else if snap.quiz_end != 0 { reason = Self.eraseCauseName(snap.quiz_end) }
      else { reason = isTerminal ? "cancelled" : "continued" }
      eraseDisplay(reason: reason, cause: snap.quiz_end, revision: snap.revision)
    } else if (snap.action & VAULT_SETUP_ACTION_RETIRE) != 0 {
      idle.endSecret(owner: quizWakeOwner)
      closePresentation()
      finishIfReady()
    }
  }

  private func eraseDisplay(reason: String, cause: UInt32, revision: UInt32) {
    guard !erasePending else { return }
    erasePending = true
    endDisplay(reason) { [self] confirmed in
      if !confirmed { markFault() }
      let result = vault_setup_erased(ticket, revision, cause, confirmed && !cleanupFault ? 1 : 0,
                                      IOSMonotonicClock.milliseconds())
      let refused = result.status != 0 || relay.outcomes.failed(result.reply) || result.reply == VAULT_SETUP_OUTCOME_STALE
      if refused { markFault() }
      lifecycle?.apply(result)
      erasePending = false
      if refused {
        closePresentation()
        finishIfReady()
      } else {
        drain()
        finishIfReady()
      }
    }
  }

  static func actionFailure(status: UInt32, reply: UInt32) -> IOSVaultFailure? {
    guard status == 0 else { return .storage }
    switch reply {
    case VAULT_SETUP_OUTCOME_NONE: return nil
    case VAULT_SETUP_OUTCOME_STORAGE, VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN: return .storage
    case VAULT_SETUP_OUTCOME_BUSY: return .busy
    case VAULT_SETUP_OUTCOME_INACTIVE: return .inactive
    case VAULT_SETUP_OUTCOME_EXPIRED: return .expired
    case VAULT_SETUP_OUTCOME_DENIED: return .denied
    case VAULT_SETUP_OUTCOME_SCREEN_CAPTURE: return .screenCaptureActive
    case VAULT_SETUP_OUTCOME_SCREENSHOT_EXPOSURE: return .recoveryScreenshotExposure
    case VAULT_SETUP_OUTCOME_UNAVAILABLE: return .unavailable
    case VAULT_SETUP_OUTCOME_INTERRUPTED: return .recoveryInterrupted
    case VAULT_SETUP_OUTCOME_INVALID_REQUEST: return .invalidInput
    default: return .cancelled
    }
  }

  func applySetupResult(_ result: VaultLifecycleResult) throws {
    let failure = Self.actionFailure(status: result.status, reply: result.reply)
      ?? (result.ticket == ticket ? nil : IOSVaultFailure.cancelled)
    if failure == .storage { markFault() }
    lifecycle?.apply(result)
    if let failure {
      if failure == .storage { interrupt(failure) }
      throw failure
    }
  }

  func completeDisplayWork(_ item: VaultSetupWork, success: Bool) throws {
    try applySetupResult(vault_setup_work_done(ticket, item.work,
      success ? VAULT_SETUP_WORK_RESULT_OK : VAULT_SETUP_WORK_RESULT_FAILED,
      item.revision, nil, 0, IOSMonotonicClock.milliseconds()))
  }

  func suspendDisplay() {
    let s = rawSnapshot
    guard !isTerminal,
          s.phase == VAULT_SETUP_PHASE_WORDS_READY || s.phase == VAULT_SETUP_PHASE_QUIZ_READY
            || (s.flags & VAULT_SETUP_FLAG_BORROW_OPEN) != 0 else { return }
    if let result = lifecycle?.send(VAULT_LIFECYCLE_SETUP_SUSPEND, ticket),
       Self.actionFailure(status: result.status, reply: result.reply) == .storage { interrupt(.storage) }
    idle.endSecret(owner: quizWakeOwner)
  }

  func matchesSuspendedDisplay(_ request: IOSWordDisplayRequest) -> Bool {
    !isTerminal && displaySuspended && request.id == id && request.generation == generation
  }

  func resumeDisplay(_ request: IOSSetupFlowRequest, reply: Reply) throws {
    guard work.live, matches(request), let old = request.revision, old > 0,
          let revision = UInt32(exactly: old) else { throw IOSVaultFailure.cancelled }
    guard rawSnapshot.permitted_actions & (1 << VAULT_SETUP_COMMAND_RESUME_DISPLAY) != 0 else { throw IOSVaultFailure.invalidInput }
    // ACTIVE alone leaves the setup ticket covered. Release it before revision admission.
    if let resume = lifecycle?.send(VAULT_LIFECYCLE_SETUP_RESUME, ticket),
       let failure = Self.actionFailure(status: resume.status, reply: resume.reply) {
      if failure == .storage { interrupt(failure) }
      throw failure
    }
    try applySetupResult(vault_setup_action(ticket, VAULT_SETUP_COMMAND_RESUME_DISPLAY,
      revision, 0, IOSMonotonicClock.milliseconds(), VAULT_FACT_FOREGROUND))
    quizReadAnsweredLocal = false
    reply(snapshot)
  }

  func matchesWords(_ request: IOSWordDisplayRequest) -> Bool {
    let s = rawSnapshot
    return mode == .create && s.phase == VAULT_SETUP_PHASE_WORDS_READY
      && (s.flags & VAULT_SETUP_FLAG_SUSPENDED) == 0
      && request.id == id && request.generation == generation && request.revision == Int64(s.public_revision)
  }

  func displayReadStarted(_ request: IOSWordDisplayRequest) {
    guard matchesWords(request) || matchesQuiz(request) else { return }
    if quizScopeActive { idle.beginSecret(owner: quizWakeOwner) }
  }

  func beginQuizScope(_ request: IOSWordDisplayRequest) throws {
    guard matchesWords(request), terminationWaiter != nil else { throw IOSVaultFailure.invalidInput }
    idle.beginSecret(owner: quizWakeOwner)
  }

  func advanceDisplay(_ request: IOSWordDisplayRequest) throws {
    let words = request.round == nil
    guard words ? matchesWords(request) : matchesQuiz(request) && quizReadAnsweredLocal else {
      throw IOSVaultFailure.cancelled
    }
    let command = words ? VAULT_SETUP_COMMAND_ADVANCE_WORDS : VAULT_SETUP_COMMAND_ADVANCE_QUIZ
    try applySetupResult(vault_setup_action(ticket, command, rawSnapshot.revision, 0,
                                   IOSMonotonicClock.milliseconds(), VAULT_FACT_FOREGROUND))
    drain()
    guard !erasePending, !cleanupFault else { throw IOSVaultFailure.storage }
    if words { releasedWordsRevision = request.revision }
    quizReadAnsweredLocal = false
    if !quizScopeActive { idle.endSecret(owner: quizWakeOwner) }
  }

  func matchesQuiz(_ request: IOSWordDisplayRequest) -> Bool {
    let s = rawSnapshot
    return s.phase == VAULT_SETUP_PHASE_QUIZ_READY && (s.flags & VAULT_SETUP_FLAG_SUSPENDED) == 0
      && request.id == id && request.generation == generation
      && request.revision == Int64(s.public_revision) && request.round == Int64(s.round)
  }

  func chooseQuiz(_ request: IOSWordDisplayRequest, slot: Int64) throws -> (correct: Bool, triesLeft: Int) {
    guard matchesQuiz(request), !quizReadAnsweredLocal, (1...5).contains(slot) else {
      throw IOSVaultFailure.cancelled
    }
    let result = vault_setup_action(ticket, VAULT_SETUP_COMMAND_CHOOSE_QUIZ, rawSnapshot.revision,
      UInt64(slot - 1), IOSMonotonicClock.milliseconds(), VAULT_FACT_FOREGROUND)
    guard result.status == 0, result.ticket == ticket, result.reply == VAULT_SETUP_OUTCOME_CHOICE_CORRECT ||
        result.reply == VAULT_SETUP_OUTCOME_CHOICE_WRONG else {
      try applySetupResult(result)
      throw IOSVaultFailure.native
    }
    quizReadAnsweredLocal = true
    lifecycle?.apply(result)
    return (result.reply == VAULT_SETUP_OUTCOME_CHOICE_CORRECT, Int(rawSnapshot.tries_left))
  }

  func matches(_ request: IOSSetupFlowRequest) -> Bool {
    id == request.id && generation == request.generation
  }

  var snapshot: Snapshot {
    terminalReceipt ?? Self.mapSnapshot(rawSnapshot, id: id, generation: generation, capability: capability, cleanupFault: cleanupFault)
  }

  func proceed(_ request: IOSSetupFlowRequest, admitted: () -> Void = {}, reply: @escaping Reply) throws {
    precondition(Thread.isMainThread)
    guard work.live, matches(request), let rev = request.revision else { throw IOSVaultFailure.cancelled }
    let current = rawSnapshot
    let released = request.action == .beginQuiz && releasedWordsRevision == rev &&
      current.flags & VAULT_SETUP_FLAG_WORDS_RELEASED != 0
    guard rev == Int64(current.public_revision) || released else { throw IOSVaultFailure.invalidInput }
    if let action = request.action {
      try continueBackup(action)
      let cmd: UInt32
      switch action {
      case .revealWords: cmd = VAULT_SETUP_COMMAND_REVEAL_WORDS
      case .showWordsAgain: cmd = VAULT_SETUP_COMMAND_SHOW_WORDS_AGAIN
      case .beginQuiz: cmd = VAULT_SETUP_COMMAND_BEGIN_QUIZ
      case .save: cmd = VAULT_SETUP_COMMAND_SAVE
      case .resumeDisplay: throw IOSVaultFailure.invalidInput
      }
      guard current.permitted_actions & (1 << cmd) != 0 else { throw IOSVaultFailure.invalidInput }
      admitted()
      try applySetupResult(vault_setup_action(ticket, cmd, current.revision, 0,
                                     IOSMonotonicClock.milliseconds(), VAULT_FACT_FOREGROUND))
      releasedWordsRevision = nil
      if action == .save { acceptedCreateSave = true }
      reply(snapshot)
      return
    }
    guard let method = request.method, let useBiometrics = request.useBiometrics,
          !useBiometrics || capability.availability == .available else { throw IOSVaultFailure.invalidInput }
    admitted()
    pendingContinue = reply
    let methodBits: UInt32 = (method == .pin ? 0 : 1) << 17
    let bioBit: UInt32 = useBiometrics ? (1 << 19) : 0
    let isRewound = (rawSnapshot.flags & VAULT_SETUP_FLAG_CREDENTIAL_REWOUND) != 0
    do {
      let starter = isRewound ? resumeCredential : start
      try starter(method, useBiometrics) { [weak self] in
        guard let self else { return }
        let snap = self.rawSnapshot
        if snap.phase != VAULT_SETUP_PHASE_CREDENTIAL {
          let cb = self.pendingContinue; self.pendingContinue = nil
          cb?(Self.mapSnapshot(snap, id: self.id, generation: self.generation, capability: self.capability))
        }
      }
      let childTicket = credentialChildTicket()
      if childTicket != 0 {
        try applySetupResult(vault_setup_action(ticket, VAULT_SETUP_COMMAND_CHOOSE_METHOD,
          UInt32(rev), childTicket, IOSMonotonicClock.milliseconds(), VAULT_FACT_FOREGROUND | methodBits | bioBit))
      }
    } catch { interrupt((error as? IOSVaultFailure) ?? .native) }
  }

  func completeCredentialRewind() {
    precondition(Thread.isMainThread)
    guard canRewindCredentialChild else { return }
    do {
      try applySetupResult(vault_setup_action(ticket, VAULT_SETUP_COMMAND_BACK,
        rawSnapshot.revision, 0, IOSMonotonicClock.milliseconds(), VAULT_FACT_FOREGROUND))
    } catch { interrupt((error as? IOSVaultFailure) ?? .storage); return }
    let reply = pendingContinue; pendingContinue = nil
    reply?(["version": 1, "id": id, "generation": generation, "revision": revision, "status": "rewound"])
  }

  func presentBackup(_ next: IOSSetupBackupPhase) {
    precondition(Thread.isMainThread)
    let cb = pendingContinue; pendingContinue = nil
    cb?(snapshot)
  }

  func awaitCompletion(_ request: IOSSetupFlowRequest, reply: @escaping Reply) throws {
    precondition(Thread.isMainThread)
    guard matches(request), request.revision != nil, acceptedCreateSave else { throw IOSVaultFailure.invalidInput }
    if isSettled { reply(snapshot); return }
    guard completionWaiter == nil else { throw IOSVaultFailure.busy }
    completionWaiter = reply
  }

  func awaitTermination(_ request: IOSSetupFlowRequest, reply: @escaping Reply) throws {
    precondition(Thread.isMainThread)
    guard matches(request) else { throw IOSVaultFailure.invalidInput }
    if isSettled { reply(snapshot); return }
    guard terminationWaiter == nil else { throw IOSVaultFailure.busy }
    terminationWaiter = reply
  }

  func cancel(reply: @escaping Reply) {
    precondition(Thread.isMainThread)
    guard !isSettled else { reply(snapshot); return }
    cancellationWaiters.append(reply)
    if waitingForAddition { return }
    if !isTerminal {
      guard checkedEffect(vault_setup_action(ticket, VAULT_SETUP_COMMAND_CANCEL,
        rawSnapshot.revision, 0, IOSMonotonicClock.milliseconds(), VAULT_FACT_FOREGROUND)) else { return }
    }
    drain()
    if !erasePending && (isTerminal || cleanupFault || rawSnapshot.phase != VAULT_SETUP_PHASE_SAVING) {
      closePresentation()
    }
  }

  func interrupt(_ failure: IOSVaultFailure) {
    precondition(Thread.isMainThread)
    guard !settledLocal, !beginRefused else { return }
    if failure == .storage { markFault() }
    if !isTerminal && (failure == .screenCaptureActive || failure == .recoveryScreenshotExposure || failure == .screenshotTaken) {
      if disclosureInterruption == nil { disclosureInterruption = failure }
      let reason = failure == .screenCaptureActive ? "capture" : "exposure"
      eraseDisplay(reason: reason, cause: Self.eraseCause(failure),
                   revision: rawSnapshot.revision)
    }
    cancel { _ in }
  }

  func settle(_ result: Result<Void, IOSVaultFailure>) {
    precondition(Thread.isMainThread)
    guard !settledLocal else { return }
    nativeCleanup = result
    presentationClosed = true
    if case .failure(let failure) = result {
      if failure == .storage { markFault() }
      if !isTerminal { interrupt(failure) }
    }
    finishIfReady()
  }

  private func finishIfReady() {
    guard nativeCleanup != nil, !awaitingRootDrain, !settledLocal, !erasePending, !effectsReported else { return }
    let snap = rawSnapshot
    if snap.action & VAULT_SETUP_ACTION_SECRET_ERASE != 0 && !cleanupFault { drain(); return }
    guard isTerminal || cleanupFault else { return }
    if snap.action & VAULT_SETUP_ACTION_WORK != 0 && !cleanupFault { drain(); return }
    effectsReported = true
    if snap.cleanup == 2 { markFault() }
    if !beginRefused && snap.ticket == ticket {
      if !isTerminal {
        lifecycle?.send(VAULT_LIFECYCLE_SETUP_FLOW_END, ticket)
      }
      let done = vault_setup_effects_done(ticket, cleanupFault ? VAULT_FACT_CLEANUP_FAULT : 0,
                                          IOSMonotonicClock.milliseconds())
      relay.apply(done, block: markFault) { lifecycle?.apply($0) }
      let receipt = rawSnapshot
      if receipt.ticket != ticket || receipt.flags & VAULT_SETUP_FLAG_RETIRED == 0 ||
          receipt.cleanup != 1 || !isTerminal || done.reply == VAULT_SETUP_OUTCOME_INVALID_REQUEST ||
          done.reply == VAULT_SETUP_OUTCOME_ABSENT || done.reply == VAULT_SETUP_OUTCOME_STALE { markFault() }
    }
    let final = cleanupFault
      ? Self.failedReceipt(snapshot, prior: snap, interruption: disclosureInterruption)
      : snapshot
    terminalReceipt = final
    settledLocal = true
    if !beginRefused, isTerminal, rawSnapshot.flags & VAULT_SETUP_FLAG_RETIRED != 0 {
      lifecycle?.send(VAULT_LIFECYCLE_SETUP_FLOW_END, ticket)
    }
    // Rust wakes us when renewal of the one-use addition permission completes.
    waitingForAddition = rawSnapshot.retry_delay_ms != 0
    if !waitingForAddition { deliverTerminal(final) }
  }

  static func failedReceipt(_ snapshot: Snapshot, prior: VaultSetupSnapshot,
                            interruption: IOSVaultFailure? = nil) -> Snapshot {
    var value = snapshot.filter { ["version", "id", "generation", "revision", "quizEnd"].contains($0.key) }
    value["phase"] = "failed"
    if value["quizEnd"] == nil && prior.quiz_end != 0 { value["quizEnd"] = eraseCauseName(prior.quiz_end) }
    if value["quizEnd"] != nil { value["cleanup"] = "uncertain" }
    switch value["quizEnd"] as? String {
    case "capture": value["code"] = "vault_screen_capture_active"
    case "exposure": value["code"] = "vault_recovery_screenshot_exposure"
    default:
      if prior.outcome == VAULT_SETUP_OUTCOME_SCREEN_CAPTURE || prior.refusal == VAULT_SETUP_REFUSAL_SCREEN_CAPTURE {
        value["code"] = "vault_screen_capture_active"
      } else if prior.outcome == VAULT_SETUP_OUTCOME_SCREENSHOT_EXPOSURE ||
                  prior.refusal == VAULT_SETUP_REFUSAL_SCREENSHOT_EXPOSURE {
        value["code"] = "vault_recovery_screenshot_exposure"
      }
      else if let code = snapshot["code"] as? String,
              ["vault_screen_capture_active", "vault_recovery_screenshot_exposure"].contains(code) { value["code"] = code }
      else if interruption == .screenCaptureActive { value["code"] = "vault_screen_capture_active" }
      else if interruption == .screenshotTaken || interruption == .recoveryScreenshotExposure {
        value["code"] = "vault_recovery_screenshot_exposure"
      } else { value["code"] = "vault_storage" }
    }
    return value
  }

  private func deliverTerminal(_ final: Snapshot) {
    let reply = pendingContinue; pendingContinue = nil
    let completion = completionWaiter; completionWaiter = nil
    let termination = terminationWaiter; terminationWaiter = nil
    let waiters = cancellationWaiters; cancellationWaiters.removeAll()
    reply?(final); completion?(final); termination?(final); waiters.forEach { $0(final) }
  }

  private static func mapSnapshot(_ s: VaultSetupSnapshot, id: String, generation: Int64,
                                  capability: IOSVaultBiometrics.SetupCapability,
                                  cleanupFault: Bool = false) -> Snapshot {
    let phase: String
    switch s.public_phase {
    case VAULT_SETUP_PHASE_CHOICE: phase = "lockChoice"
    case VAULT_SETUP_PHASE_CREDENTIAL: phase = "nativeFlow"
    case VAULT_SETUP_PHASE_INTRODUCTION: phase = "backupIntroduction"
    case VAULT_SETUP_PHASE_WORDS_READY: phase = "wordsReady"
    case VAULT_SETUP_PHASE_QUIZ_READY: phase = "quizReady"
    case VAULT_SETUP_PHASE_EXHAUSTED: phase = "backupExhausted"
    case VAULT_SETUP_PHASE_CONFIRMED: phase = "backupConfirmed"
    case VAULT_SETUP_PHASE_SAVING: phase = "saving"
    case VAULT_SETUP_PHASE_RESTORE_INPUT: phase = "restoreInput"
    case VAULT_SETUP_PHASE_COMPLETED: phase = "completed"
    case VAULT_SETUP_PHASE_CANCELLED: phase = "cancelled"
    case VAULT_SETUP_PHASE_CANCELLED_AFTER_BACKUP_EXHAUSTION: phase = "cancelledAfterBackupExhaustion"
    default: phase = "failed"
    }
    var value: Snapshot = ["version": 1, "id": id, "generation": generation,
      "revision": Int64(s.public_revision), "phase": phase]
    if s.public_phase == VAULT_SETUP_PHASE_CHOICE {
      value["method"] = s.method == VAULT_SETUP_METHOD_PASSWORD ? "password" : "pin"
      value["useBiometrics"] = (s.flags & VAULT_SETUP_FLAG_BIOMETRICS) != 0
      let name = capability.presentation.displayName
      value["biometricName"] = ["Face ID", "Touch ID", "Optic ID", "Biometrics"].contains(name) ? name : "Biometrics"
      switch capability.availability {
      case .available: value["biometricAvailability"] = "available"
      case .notEnrolled: value["biometricAvailability"] = "notEnrolled"
      case .lockedOut: value["biometricAvailability"] = "lockedOut"
      case .unavailable: value["biometricAvailability"] = "unavailable"
      case .noHardware: value["biometricAvailability"] = "noHardware"
      }
    } else if s.public_phase == VAULT_SETUP_PHASE_QUIZ_READY {
      value["round"] = Int(s.round); value["triesLeft"] = Int(s.tries_left)
    } else if phase == "failed" {
      value["code"] = (s.ticket == 0 && cleanupFault) ? "vault_storage" : refusalCode(s.refusal)
    }
    if s.quiz_end != 0 && (phase == "failed" || phase == "cancelled") {
      value["quizEnd"] = eraseCauseName(s.quiz_end)
      value["cleanup"] = s.cleanup == 2 ? "uncertain" : "settled"
    }
    return value
  }

  private static func eraseCause(_ value: IOSVaultFailure) -> UInt32 {
    switch value {
    case .cancelled: return VAULT_SETUP_CAUSE_CANCELLED
    case .screenCaptureActive: return VAULT_SETUP_CAUSE_CAPTURE
    case .recoveryScreenshotExposure, .screenshotTaken: return VAULT_SETUP_CAUSE_EXPOSURE
    case .expired: return VAULT_SETUP_CAUSE_EXPIRED
    case .inactive, .recoveryInterrupted: return VAULT_SETUP_CAUSE_INTERRUPTED
    default: return VAULT_SETUP_CAUSE_UNAVAILABLE
    }
  }

  private static func eraseCauseName(_ cause: UInt32) -> String {
    switch cause {
    case VAULT_SETUP_CAUSE_EXPOSURE: return "exposure"
    case VAULT_SETUP_CAUSE_CAPTURE: return "capture"
    case VAULT_SETUP_CAUSE_EXPIRED: return "expired"
    case VAULT_SETUP_CAUSE_CANCELLED: return "cancelled"
    case VAULT_SETUP_CAUSE_INTERRUPTED: return "interrupted"
    default: return "unavailable"
    }
  }

  private static func refusalCode(_ refusal: UInt32) -> String {
    switch refusal {
    case VAULT_SETUP_REFUSAL_STORAGE: return "vault_storage"
    case VAULT_SETUP_REFUSAL_EXPIRED: return "vault_expired"
    case VAULT_SETUP_REFUSAL_INACTIVE: return "vault_recovery_interrupted"
    case VAULT_SETUP_REFUSAL_DENIED: return "vault_denied"
    case VAULT_SETUP_REFUSAL_SCREEN_CAPTURE: return "vault_screen_capture_active"
    case VAULT_SETUP_REFUSAL_SCREENSHOT_EXPOSURE: return "vault_recovery_screenshot_exposure"
    default: return "vault_unavailable"
    }
  }
}
