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
  private let workExecutor: ((UInt32, UInt32, Data, @escaping (UInt32, Data) -> Void) -> Void)?
  private let cancelPresentation: () -> Void
  private var pendingContinue: Reply?
  private var completionWaiter: Reply?
  private var terminationWaiter: Reply?
  private var cancellationWaiters: [Reply] = []
  private var acceptedCreateSave = false
  private var quizReadAnsweredLocal = false
  private var effectsReported = false
  private var settledLocal = false
  private var waitingForAddition = false
  var isSettled: Bool { settledLocal && !waitingForAddition }
  private var beginRefused = false
  private var quizWakeOwner: String { "setupQuiz:\(id):\(generation)" }
  private var rawSnapshot: VaultSetupSnapshot { vault_setup_snapshot(ticket) }
  var revision: Int64 { Int64(rawSnapshot.public_revision) }
  var displaySuspended: Bool { (rawSnapshot.flags & VAULT_SETUP_FLAG_SUSPENDED) != 0 }
  var quizScopeActive: Bool {
    rawSnapshot.phase == VAULT_SETUP_PHASE_QUIZ_READY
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
       workExecutor: ((UInt32, UInt32, Data, @escaping (UInt32, Data) -> Void) -> Void)? = nil,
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
    lifecycle?.apply(res)
    if res.reply != 0 { beginRefused = true }
    return res
  }

  func drain(workHandler: ((VaultSetupWork) -> Void)? = nil) {
    precondition(Thread.isMainThread)
    let snap = rawSnapshot
    guard snap.ticket == ticket, snap.retry_delay_ms == 0 else { return }
    if waitingForAddition {
      waitingForAddition = false
      lifecycle?.apply(vault_setup_ack(ticket, snap.revision))
      deliverTerminal(snapshot)
      return
    }
    guard snap.action != 0 else { return }
    let now = IOSMonotonicClock.milliseconds()
    if (snap.action & VAULT_SETUP_ACTION_PROMPT) != 0 {
      lifecycle?.apply(vault_setup_ack(ticket, snap.revision))
      if snap.phase == VAULT_SETUP_PHASE_CHOICE
          || snap.phase == VAULT_SETUP_PHASE_INTRODUCTION
          || snap.phase == VAULT_SETUP_PHASE_RESTORE_INPUT {
        if snap.phase != VAULT_SETUP_PHASE_CHOICE && credentialChildTicket() != 0 { return }
        let cb = pendingContinue; pendingContinue = nil
        cb?(Self.mapSnapshot(snap, id: id, generation: generation, capability: capability))
      }
    } else if (snap.action & VAULT_SETUP_ACTION_WORK) != 0 {
      if snap.phase == VAULT_SETUP_PHASE_WORDS_READY || snap.phase == VAULT_SETUP_PHASE_QUIZ_READY {
        lifecycle?.apply(vault_setup_ack(ticket, snap.revision))
        return
      }
      var item = vault_setup_work(ticket)
      let kind = item.work
      let rev = item.revision
      let input = (item.bytes.data != nil && item.bytes.len > 0)
        ? Data(bytes: item.bytes.data!, count: item.bytes.len) : Data()
      defer {
        if let p = item.bytes.data, item.bytes.len > 0 { _ = memset_s(p, item.bytes.len, 0, item.bytes.len) }
        vault_mobile_free(item.bytes)
      }
      if let workHandler {
        workHandler(item)
        lifecycle?.apply(vault_setup_ack(ticket, snap.revision))
      } else if let workExecutor, kind != VAULT_SETUP_WORK_NONE {
        lifecycle?.apply(vault_setup_ack(ticket, snap.revision))
        workExecutor(kind, rev, input) { [weak self] status, out in
          guard let self else { return }
          var copy = out
          defer { if !copy.isEmpty { copy.resetBytes(in: copy.startIndex..<copy.endIndex) } }
          let doneRes: VaultLifecycleResult = copy.withUnsafeBytes { ptr in
            vault_setup_work_done(self.ticket, kind, status, rev,
              ptr.baseAddress?.assumingMemoryBound(to: UInt8.self), copy.count, IOSMonotonicClock.milliseconds())
          }
          self.lifecycle?.apply(doneRes)
        }
      } else {
        lifecycle?.apply(vault_setup_ack(ticket, snap.revision))
      }
    } else if (snap.action & VAULT_SETUP_ACTION_SECRET_ERASE) != 0 {
      idle.endSecret(owner: quizWakeOwner)
      lifecycle?.apply(vault_setup_erased(ticket, snap.revision, snap.quiz_end, 1, now))
      lifecycle?.apply(vault_setup_ack(ticket, snap.revision))
    } else if (snap.action & VAULT_SETUP_ACTION_RETIRE) != 0 {
      idle.endSecret(owner: quizWakeOwner)
      if !effectsReported {
        effectsReported = true
        let fault: UInt32 = snap.cleanup == 2 ? UInt32(VAULT_FACT_CLEANUP_FAULT) : 0
        lifecycle?.apply(vault_setup_effects_done(ticket, fault, now))
      }
      lifecycle?.apply(vault_setup_ack(ticket, snap.revision))
      if !settledLocal {
        if snap.phase == VAULT_SETUP_PHASE_COMPLETED { settle(.success(())) }
        cancelPresentation()
      }
    }
  }

  func suspendDisplay() {
    let s = rawSnapshot
    guard !isTerminal,
          s.phase == VAULT_SETUP_PHASE_WORDS_READY || s.phase == VAULT_SETUP_PHASE_QUIZ_READY
            || (s.flags & VAULT_SETUP_FLAG_BORROW_OPEN) != 0 else { return }
    if let r = lifecycle?.send(VAULT_LIFECYCLE_SETUP_SUSPEND, ticket) { lifecycle?.apply(r) }
    idle.endSecret(owner: quizWakeOwner)
  }

  func matchesSuspendedDisplay(_ request: IOSWordDisplayRequest) -> Bool {
    !isTerminal && displaySuspended && request.id == id && request.generation == generation
  }

  func resumeDisplay(_ request: IOSSetupFlowRequest, reply: Reply) throws {
    guard work.live, matches(request), let old = request.revision, old > 0 else {
      throw IOSVaultFailure.cancelled
    }
    guard rawSnapshot.permitted_actions & (1 << VAULT_SETUP_COMMAND_RESUME_DISPLAY) != 0 else { throw IOSVaultFailure.cancelled }
    let res = vault_setup_action(ticket, VAULT_SETUP_COMMAND_RESUME_DISPLAY,
      UInt32(old), 0, IOSMonotonicClock.milliseconds(), VAULT_FACT_FOREGROUND)
    lifecycle?.apply(res)
    if let resume = lifecycle?.send(VAULT_LIFECYCLE_SETUP_RESUME, ticket) { lifecycle?.apply(resume) }
    guard res.reply == 0 || res.reply == VAULT_SETUP_OUTCOME_NONE else { throw IOSVaultFailure.cancelled }
    quizReadAnsweredLocal = false
    reply(snapshot)
  }

  func matchesWords(_ request: IOSWordDisplayRequest) -> Bool {
    let s = rawSnapshot
    return mode == .create && s.phase == VAULT_SETUP_PHASE_WORDS_READY
      && (s.flags & VAULT_SETUP_FLAG_SUSPENDED) == 0
      && request.id == id && request.generation == generation && request.revision == Int64(s.public_revision)
  }

  func finishDisplayRead(_ item: VaultSetupWork, packet: IOSWordDisplayPacket) throws {
    let result = vault_setup_work_done(ticket, item.work, VAULT_SETUP_WORK_RESULT_OK,
      item.revision, nil, 0, IOSMonotonicClock.milliseconds())
    lifecycle?.apply(result)
    guard result.status == 0, result.ticket == ticket, result.reply == VAULT_SETUP_OUTCOME_NONE else {
      packet.close()
      throw IOSVaultFailure.cancelled
    }
  }

  func displayReadStarted(_ request: IOSWordDisplayRequest) {
    guard matchesWords(request) || matchesQuiz(request) else { return }
    if quizScopeActive { idle.beginSecret(owner: quizWakeOwner) }
  }

  func beginQuizScope(_ request: IOSWordDisplayRequest) throws {
    guard matchesWords(request), terminationWaiter != nil else { throw IOSVaultFailure.invalidInput }
    idle.beginSecret(owner: quizWakeOwner)
  }

  /// Called only after the OS borrow has closed and its buffer has been erased.
  func advanceDisplay(_ request: IOSWordDisplayRequest) -> Bool {
    let quiz = request.round != nil
    guard quiz ? matchesQuiz(request) && quizReadAnsweredLocal : matchesWords(request) else { return false }
    let command = quiz ? VAULT_SETUP_COMMAND_ADVANCE_QUIZ : VAULT_SETUP_COMMAND_ADVANCE_WORDS
    let result = vault_setup_action(ticket, command, UInt32(request.revision ?? 0), 0,
      IOSMonotonicClock.milliseconds(), VAULT_FACT_FOREGROUND)
    lifecycle?.apply(result)
    guard result.status == 0, result.ticket == ticket, result.reply == VAULT_SETUP_OUTCOME_NONE else { return false }
    quizReadAnsweredLocal = false
    return true
  }

  func matchesQuiz(_ request: IOSWordDisplayRequest) -> Bool {
    let s = rawSnapshot
    return s.phase == VAULT_SETUP_PHASE_QUIZ_READY && (s.flags & VAULT_SETUP_FLAG_SUSPENDED) == 0
      && request.id == id && request.generation == generation
      && request.revision == Int64(s.public_revision) && request.round == Int64(s.round)
  }

  func chooseQuiz(_ request: IOSWordDisplayRequest, slot: Int64) throws -> (correct: Bool, triesLeft: Int) {
    guard matchesQuiz(request), !quizReadAnsweredLocal, (1...5).contains(slot) else { throw IOSVaultFailure.cancelled }
    let result = vault_setup_action(ticket, VAULT_SETUP_COMMAND_CHOOSE_QUIZ, UInt32(request.revision ?? 0),
      UInt64(slot - 1), IOSMonotonicClock.milliseconds(), VAULT_FACT_FOREGROUND)
    lifecycle?.apply(result)
    guard result.status == 0, result.ticket == ticket,
          result.reply == VAULT_SETUP_OUTCOME_CHOICE_CORRECT || result.reply == VAULT_SETUP_OUTCOME_CHOICE_WRONG
      else { throw IOSVaultFailure.cancelled }
    quizReadAnsweredLocal = true
    return (result.reply == VAULT_SETUP_OUTCOME_CHOICE_CORRECT, Int(rawSnapshot.tries_left))
  }

  func noteQuizFailure(_ value: IOSVaultFailure) {
    guard !beginRefused else { return }
    lifecycle?.apply(vault_setup_erased(ticket, rawSnapshot.revision, Self.eraseCause(value), 1, IOSMonotonicClock.milliseconds()))
  }

  func finishQuizCleanup(confirmed: Bool) {
    idle.endSecret(owner: quizWakeOwner)
    guard !beginRefused else { return }
    lifecycle?.apply(vault_setup_erased(ticket, rawSnapshot.revision, 0, confirmed ? 1 : 0, IOSMonotonicClock.milliseconds()))
  }

  func matches(_ request: IOSSetupFlowRequest) -> Bool {
    id == request.id && generation == request.generation
  }

  var snapshot: Snapshot {
    Self.mapSnapshot(rawSnapshot, id: id, generation: generation, capability: capability)
  }

  func proceed(_ request: IOSSetupFlowRequest, admitted: () -> Void = {}, reply: @escaping Reply) throws {
    precondition(Thread.isMainThread)
    guard work.live, matches(request), let rev = request.revision else { throw IOSVaultFailure.cancelled }
    guard rev == Int64(rawSnapshot.public_revision) else { throw IOSVaultFailure.invalidInput }
    if let action = request.action {
      let cmd: UInt32
      switch action {
      case .revealWords: cmd = VAULT_SETUP_COMMAND_REVEAL_WORDS
      case .showWordsAgain: cmd = VAULT_SETUP_COMMAND_SHOW_WORDS_AGAIN
      case .beginQuiz: cmd = VAULT_SETUP_COMMAND_BEGIN_QUIZ
      case .save: cmd = VAULT_SETUP_COMMAND_SAVE
      case .resumeDisplay: cmd = VAULT_SETUP_COMMAND_RESUME_DISPLAY
      }
      guard rawSnapshot.permitted_actions & (1 << cmd) != 0 else { throw IOSVaultFailure.invalidInput }
      admitted()
      pendingContinue = reply
      do {
        try continueBackup(action)
        let result = vault_setup_action(ticket, cmd, UInt32(rev), 0,
          IOSMonotonicClock.milliseconds(), VAULT_FACT_FOREGROUND)
        lifecycle?.apply(result)
        guard result.status == 0, result.ticket == ticket, result.reply == VAULT_SETUP_OUTCOME_NONE
          else { throw IOSVaultFailure.cancelled }
        if action == .save { acceptedCreateSave = true }
        let cb = pendingContinue; pendingContinue = nil
        cb?(snapshot)
      } catch { interrupt((error as? IOSVaultFailure) ?? .native) }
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
        lifecycle?.apply(vault_setup_action(ticket, VAULT_SETUP_COMMAND_CHOOSE_METHOD,
          UInt32(rev), childTicket, IOSMonotonicClock.milliseconds(), VAULT_FACT_FOREGROUND | methodBits | bioBit))
      }
    } catch { interrupt((error as? IOSVaultFailure) ?? .native) }
  }

  func completeCredentialRewind() {
    precondition(Thread.isMainThread)
    guard canRewindCredentialChild else { return }
    lifecycle?.apply(vault_setup_action(ticket, VAULT_SETUP_COMMAND_BACK,
      rawSnapshot.revision, 0, IOSMonotonicClock.milliseconds(), VAULT_FACT_FOREGROUND))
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
      lifecycle?.apply(vault_setup_action(ticket, VAULT_SETUP_COMMAND_CANCEL,
        rawSnapshot.revision, 0, IOSMonotonicClock.milliseconds(), VAULT_FACT_FOREGROUND))
    }
    cancelPresentation()
    drain()
  }

  func interrupt(_ failure: IOSVaultFailure) {
    precondition(Thread.isMainThread)
    guard !settledLocal else { return }
    noteQuizFailure(failure)
    cancel { _ in }
  }

  func settle(_ result: Result<Void, IOSVaultFailure>) {
    precondition(Thread.isMainThread)
    guard !settledLocal else { return }
    settledLocal = true
    if !beginRefused && !effectsReported {
      effectsReported = true
      let fault: UInt32
      if case .failure(.storage) = result { fault = UInt32(VAULT_FACT_CLEANUP_FAULT) } else { fault = 0 }
      lifecycle?.apply(vault_setup_effects_done(ticket, fault, IOSMonotonicClock.milliseconds()))
    }
    if !beginRefused { lifecycle?.send(VAULT_LIFECYCLE_SETUP_FLOW_END, ticket) }
    // A cancelled addition can still be renewing its one-use setup permission.
    // Rust schedules the wake and publishes a fresh revision after that decision.
    waitingForAddition = rawSnapshot.retry_delay_ms != 0
    if !waitingForAddition { deliverTerminal(snapshot) }
  }

  private func deliverTerminal(_ final: Snapshot) {
    let reply = pendingContinue; pendingContinue = nil
    let completion = completionWaiter; completionWaiter = nil
    let termination = terminationWaiter; terminationWaiter = nil
    let waiters = cancellationWaiters; cancellationWaiters.removeAll()
    reply?(final); completion?(final); termination?(final); waiters.forEach { $0(final) }
  }

  private static func mapSnapshot(_ s: VaultSetupSnapshot, id: String, generation: Int64,
                                  capability: IOSVaultBiometrics.SetupCapability) -> Snapshot {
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
    if s.phase == VAULT_SETUP_PHASE_CHOICE {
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
    } else if s.phase == VAULT_SETUP_PHASE_QUIZ_READY {
      value["round"] = Int(s.round); value["triesLeft"] = Int(s.tries_left)
    } else if phase == "failed" {
      value["code"] = refusalCode(s.refusal)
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
