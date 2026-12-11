import Foundation

enum IOSSetupBackupPhase: String {
  case restoreInput, backupIntroduction, backupExhausted, backupConfirmed, saving
}

enum IOSSetupBackupAction: String {
  case revealWords, showWordsAgain, beginQuiz, save, resumeDisplay
}

enum IOSSetupQuizState {
  case ready(round: Int, triesLeft: Int), confirmed, exhausted
}

/// Public UI correlation only. Custody tokens, credentials and word data are
/// owned by the native recovery presentation and never enter these maps.
struct IOSSetupFlowRequest {
  let id: String
  let generation: Int64?
  let revision: Int64?
  let mode: IOSRecoverySession.Mode?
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
    var mode: IOSRecoverySession.Mode?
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

/// One admitted setup spans the public Lock page and all native secret steps.
/// The callbacks retain its exact recovery root/committer; a public return
/// detaches only the view and never invokes terminal custody cleanup.
final class IOSSetupFlowOwner {
  private let work: IOSPrivateWorkRegistration
  typealias Snapshot = [String: Any]
  typealias Reply = (Snapshot) -> Void
  typealias Start = (IOSWalletCredentialMethod, Bool, @escaping () -> Void) throws -> Void
  private enum Phase: String {
    case lockChoice, nativeFlow, restoreInput, backupIntroduction, wordsReady, quizReady, backupExhausted, backupConfirmed, saving
    case completed, cancelled, cancelledAfterBackupExhaustion, failed
  }
  private enum NativeReturn { case credentials, words }
  let id: String
  let generation: Int64
  private let mode: IOSRecoverySession.Mode
  private(set) var revision: Int64 = 1
  private var phase: Phase = .lockChoice
  private var method: IOSWalletCredentialMethod = .pin
  private var useBiometrics = false
  private let capability: IOSVaultBiometrics.SetupCapability
  private let idle: IOSIdlePreferenceController
  private let start: Start
  private let resumeCredential: Start
  private var credentialSetCheckpoint = false
  private let continueBackup: (IOSSetupBackupAction) throws -> Void
  private let cancelPresentation: () -> Void
  private var pendingContinue: Reply?
  private var completionWaiter: Reply?
  private var terminationWaiter: Reply?
  private var savingRevision: Int64?
  private var acceptedCreateSave = false
  private var backupActionInFlight = false
  private var nativeReturn: NativeReturn?
  private var biometricNoticeLater = false
  private var deliveredWordsRevision: Int64?
  private var continuedWordsRevision: Int64?
  private var suspendedRevision: Int64?
  private var suspendedDisplay: IOSWordDisplayRequest?
  private var displayAwaitingBorrow = false
  var displaySuspended: Bool { suspendedRevision != nil }
  var quizDisplayActive: Bool { quizScopeActive && !displaySuspended && !displayAwaitingBorrow }
  private(set) var quizScopeActive = false
  private(set) var quizReadAnswered = false
  private var quizRound = 0
  private var quizTriesLeft = 3
  private var quizEnd: String?
  private var quizCleanup = "settled"
  private var quizWakeOwner: String { "setupQuiz:\(id):\(generation)" }
  private var cancellationWaiters: [Reply] = []
  private var cancelling = false
  private var failure: IOSVaultFailure?
  private var interruptedFailure: IOSVaultFailure?
  var cancellationAllowsAdditionRetry: Bool {
    cancelling && (interruptedFailure == nil || interruptedFailure == .cancelled) && quizCleanup == "settled"
  }

  init(work: IOSPrivateWorkRegistration, id: String, generation: Int64, mode: IOSRecoverySession.Mode,
       capability: IOSVaultBiometrics.SetupCapability,
       idle: IOSIdlePreferenceController = .shared,
       start: @escaping Start, resumeCredential: @escaping Start = { _, _, _ in throw IOSVaultFailure.invalidInput },
       continueBackup: @escaping (IOSSetupBackupAction) throws -> Void,
       cancel: @escaping () -> Void) {
    precondition(generation > 0)
    self.work = work
    self.id = id; self.generation = generation; self.mode = mode; self.capability = capability
    self.idle = idle
    self.start = start; cancelPresentation = cancel
    self.resumeCredential = resumeCredential
    self.continueBackup = continueBackup
  }


  var isTerminal: Bool {
    switch phase {
    case .completed, .cancelled, .cancelledAfterBackupExhaustion, .failed: return true
    default: return false
    }
  }
  var isPublicChoice: Bool { !isTerminal && phase != .nativeFlow }
  func reportCurrentPhase() -> Bool {
    // The admitted parent survives transient OS cover. Its actual display
    // borrow still uses non-retainable SECRET_REVEAL and drains separately.
    work.phase(.retained)
  }
  func suspendDisplay() {
    guard !isTerminal, !cancelling,
          phase == .wordsReady || phase == .quizReady || quizScopeActive else { return }
    if suspendedRevision == nil {
      suspendedRevision = revision
      if phase == .wordsReady || phase == .quizReady {
        var request = IOSWordDisplayRequest(id: id, generation: generation, revision: revision)
        if phase == .quizReady { request.round = Int64(quizRound) }
        suspendedDisplay = request
      }
    }
    idle.endSecret(owner: quizWakeOwner)
  }
  func matchesSuspendedDisplay(_ request: IOSWordDisplayRequest) -> Bool {
    // A global cover does not turn foreign or stale requests into a resumable frame.
    !isTerminal && !cancelling && displaySuspended && suspendedDisplay == request
  }
  func resumeDisplay(_ request: IOSSetupFlowRequest,
                     refresh: () throws -> IOSSetupQuizState?, reply: Reply) throws {
    guard work.live, matches(request), let old = request.revision,
          let suspendedRevision, old >= suspendedRevision, old <= revision,
          mode == .create, !isTerminal, !cancelling, pendingContinue == nil,
          !backupActionInFlight,
          phase == .wordsReady || phase == .quizReady || phase == .backupConfirmed || phase == .backupExhausted,
          revision < Int64.max else { throw IOSVaultFailure.cancelled }
    let state = try refresh()
    if let state {
      switch state {
      case .ready(let round, let tries):
        guard (1...24).contains(round), (1...3).contains(tries) else { throw IOSVaultFailure.native }
        phase = .quizReady; quizRound = round; quizTriesLeft = tries; quizScopeActive = true
      case .confirmed: phase = .backupConfirmed; finishQuizCleanup(confirmed: true)
      case .exhausted: phase = .backupExhausted; finishQuizCleanup(confirmed: true)
      }
    } else {
      phase = .wordsReady; finishQuizCleanup(confirmed: true)
    }
    self.suspendedRevision = nil
    suspendedDisplay = nil
    displayAwaitingBorrow = true
    revision += 1; quizReadAnswered = false
    deliveredWordsRevision = nil; continuedWordsRevision = nil
    guard reportCurrentPhase() else { throw IOSVaultFailure.cancelled }
    reply(snapshot)
  }
  func matchesWords(_ request: IOSWordDisplayRequest) -> Bool {
    mode == .create && phase == .wordsReady && !cancelling && !displaySuspended &&
      request.id == id && request.generation == generation && request.revision == revision
  }
  func deliveredWords(_ request: IOSWordDisplayRequest) {
    if matchesWords(request) { deliveredWordsRevision = revision }
  }
  func displayReadStarted(_ request: IOSWordDisplayRequest) {
    guard matchesWords(request) || matchesQuiz(request) else { return }
    displayAwaitingBorrow = false
    if quizScopeActive { idle.beginSecret(owner: quizWakeOwner) }
  }

  func beginQuizScope(_ request: IOSWordDisplayRequest) throws {
    guard matchesWords(request), deliveredWordsRevision == revision,
          !quizScopeActive, terminationWaiter != nil else { throw IOSVaultFailure.invalidInput }
    quizScopeActive = true
    guard reportCurrentPhase() else { throw IOSVaultFailure.cancelled }
    idle.beginSecret(owner: quizWakeOwner)
  }
  func continuedWords(_ request: IOSWordDisplayRequest) {
    if phase == .wordsReady, !cancelling, request.id == id,
       request.generation == generation, request.revision == revision,
       quizScopeActive { continuedWordsRevision = revision }
  }
  func matchesQuiz(_ request: IOSWordDisplayRequest) -> Bool {
    quizScopeActive && !cancelling && !displaySuspended && phase == .quizReady &&
      request.id == id && request.generation == generation && request.revision == revision &&
      request.round == Int64(quizRound)
  }
  var isQuizReady: Bool { phase == .quizReady }
  func reserveQuizAnswer(_ request: IOSWordDisplayRequest) throws {
    guard matchesQuiz(request), !quizReadAnswered else { throw IOSVaultFailure.cancelled }
    quizReadAnswered = true
  }
  /// Called only after the prior borrow's actual cleanup; choose never publishes it.
  func publishQuiz(_ state: IOSSetupQuizState, advancing: Bool = false) throws {
    guard quizScopeActive, !cancelling, revision < Int64.max,
          advancing ? (phase == .quizReady && quizReadAnswered) :
            (phase == .nativeFlow && pendingContinue != nil && nativeReturn == .words) else {
      throw IOSVaultFailure.cancelled
    }
    switch state {
    case .ready(let round, let tries):
      guard (1...24).contains(round), (1...3).contains(tries) else { throw IOSVaultFailure.native }
      phase = .quizReady; quizRound = round; quizTriesLeft = tries
    case .confirmed: phase = .backupConfirmed
    case .exhausted: phase = .backupExhausted
    }
    revision += 1; quizReadAnswered = false; nativeReturn = nil; backupActionInFlight = false
    if phase != .quizReady { finishQuizCleanup(confirmed: true) }
    guard reportCurrentPhase() else { return }
    let reply = pendingContinue; pendingContinue = nil; reply?(snapshot)
  }
  func noteQuizFailure(_ value: IOSVaultFailure) {
    guard quizScopeActive else { return }
    let reason: String = switch value {
    case .cancelled: "cancelled"
    case .screenCaptureActive: "capture"
    case .recoveryScreenshotExposure, .screenshotTaken: "exposure"
    case .expired: "expired"
    case .inactive, .recoveryInterrupted: "interrupted"
    default: "unavailable"
    }
    let rank = { (reason: String) in ["exposure": 3, "capture": 2, "expired": 1][reason] ?? 0 }
    if quizEnd == nil || rank(reason) > rank(quizEnd!) {
      quizEnd = reason
      interruptedFailure = switch reason {
      case "interrupted": .recoveryInterrupted
      case "unavailable": .unavailable
      case "exposure": .recoveryScreenshotExposure
      default: value
      }
    }
  }
  func finishQuizCleanup(confirmed: Bool) {
    guard quizScopeActive else { return }
    quizCleanup = confirmed ? "settled" : "uncertain"
    quizScopeActive = false
    idle.endSecret(owner: quizWakeOwner)
  }

  func matches(_ request: IOSSetupFlowRequest) -> Bool {
    id == request.id && generation == request.generation
  }

  var snapshot: Snapshot {
    var value: Snapshot = ["version": 1, "id": id, "generation": generation,
      "revision": revision, "phase": phase.rawValue]
    if phase == .lockChoice {
      value["method"] = method == .pin ? "pin" : "password"
      value["useBiometrics"] = useBiometrics
      let name = capability.presentation.displayName
      value["biometricName"] = ["Face ID", "Touch ID", "Optic ID", "Biometrics"].contains(name)
        ? name : "Biometrics"
      switch capability.availability {
      case .available: value["biometricAvailability"] = "available"
      case .notEnrolled: value["biometricAvailability"] = "notEnrolled"
      case .lockedOut: value["biometricAvailability"] = "lockedOut"
      case .unavailable: value["biometricAvailability"] = "unavailable"
      case .noHardware: value["biometricAvailability"] = "noHardware"
      }
    } else if phase == .backupIntroduction {
      value["biometricNotice"] = biometricNoticeLater ? "later" : "none"
    } else if phase == .quizReady {
      value["round"] = quizRound; value["triesLeft"] = quizTriesLeft
    } else if phase == .failed { value["code"] = Self.failureCode(failure ?? .native) }
    if isTerminal, let quizEnd, phase == .failed || phase == .cancelled {
      value["quizEnd"] = quizEnd; value["cleanup"] = quizCleanup
    }
    return value
  }

  func proceed(_ request: IOSSetupFlowRequest, admitted: () -> Void = {}, reply: @escaping Reply) throws {
    precondition(Thread.isMainThread)
    guard work.live else { throw IOSVaultFailure.cancelled }
    if credentialSetCheckpoint {
      guard matches(request), request.revision == revision, !cancelling, pendingContinue == nil,
            request.action == nil, request.method == method, request.useBiometrics == useBiometrics else {
        throw IOSVaultFailure.invalidInput
      }
      admitted()
      credentialSetCheckpoint = false
      pendingContinue = reply
      let expected = revision
      do { try resumeCredential(method, useBiometrics) { [weak self] in self?.returnedToChoice(revision: expected) } }
      catch { interrupt((error as? IOSVaultFailure) ?? .native) }
      return
    }
    if let action = request.action {
      guard matches(request), request.revision == revision, mode == .create,
            !cancelling, !backupActionInFlight, pendingContinue == nil,
            (phase == .backupIntroduction && action == .revealWords)
              || (phase == .backupExhausted && action == .showWordsAgain)
              || (phase == .wordsReady && action == .beginQuiz && continuedWordsRevision == revision && quizScopeActive)
              || (phase == .backupConfirmed && action == .save) else { throw IOSVaultFailure.invalidInput }
      admitted()
      pendingContinue = reply
      backupActionInFlight = true
      if action == .beginQuiz {
        continuedWordsRevision = nil
        phase = .nativeFlow; revision += 1
        nativeReturn = .words
      }
      guard reportCurrentPhase() else { return }
      do {
        try continueBackup(action)
        if action == .revealWords || action == .showWordsAgain {
          phase = .wordsReady; revision += 1; deliveredWordsRevision = nil
          backupActionInFlight = false
          guard reportCurrentPhase() else { return }
          pendingContinue = nil
          reply(snapshot)
        }
      }
      catch { interrupt((error as? IOSVaultFailure) ?? .native) }
      return
    }
    guard matches(request), request.revision == revision, phase == .lockChoice,
          !cancelling, pendingContinue == nil,
          let method = request.method, let useBiometrics = request.useBiometrics,
          !useBiometrics || capability.availability == .available else {
      throw IOSVaultFailure.invalidInput
    }
    admitted()
    self.method = method; self.useBiometrics = useBiometrics
    phase = .nativeFlow; revision += 1
    nativeReturn = .credentials
    pendingContinue = reply
    guard reportCurrentPhase() else { return }
    let expected = revision
    do {
      try start(method, useBiometrics) { [weak self] in
        self?.returnedToChoice(revision: expected)
      }
    } catch { interrupt((error as? IOSVaultFailure) ?? .native) }
  }

  private func returnedToChoice(revision expected: Int64) {
    precondition(Thread.isMainThread)
    guard phase == .nativeFlow, nativeReturn == .credentials, revision == expected, !cancelling else { return }
    phase = .lockChoice; revision += 1
    credentialSetCheckpoint = false
    nativeReturn = nil
    let reply = pendingContinue; pendingContinue = nil
    reply?(snapshot)
  }

  var canRewindCredentialChild: Bool {
    phase == .nativeFlow && nativeReturn == .credentials && pendingContinue != nil &&
      !credentialSetCheckpoint && !cancelling && revision < Int64.max
  }

  func completeCredentialRewind() {
    precondition(Thread.isMainThread)
    guard canRewindCredentialChild else { return }
    credentialSetCheckpoint = true
    revision += 1
    let reply = pendingContinue; pendingContinue = nil
    reply?(["version": 1, "id": id, "generation": generation, "revision": revision, "status": "rewound"])
  }

  /// Only the accepted native submission reports this fact. It does not expose
  /// a frame or start work, and precedes a possible synchronous terminal reply.
  func acceptCreateSave() {
    precondition(Thread.isMainThread)
    guard mode == .create, phase == .backupConfirmed, backupActionInFlight,
          pendingContinue != nil, !isTerminal else { return }
    acceptedCreateSave = true
  }

  /// The exact recovery child is already concealed and detached under ground.
  func presentBackup(_ next: IOSSetupBackupPhase, biometricNoticeLater: Bool = false) {
    precondition(Thread.isMainThread)
    guard (mode == .restore) == (next == .restoreInput), !isTerminal, !cancelling, pendingContinue != nil else { return }
    if next == .saving {
      guard phase == .backupConfirmed, acceptedCreateSave, backupActionInFlight else { return }
    } else {
      guard phase == .nativeFlow,
            ((next == .backupIntroduction || next == .restoreInput) && nativeReturn == .credentials)
              || (next != .backupIntroduction && next != .restoreInput && nativeReturn == .words) else { return }
    }
    switch next {
    case .restoreInput: phase = .restoreInput
    case .backupIntroduction: phase = .backupIntroduction
    case .backupExhausted: phase = .backupExhausted
    case .backupConfirmed: phase = .backupConfirmed
    case .saving: phase = .saving
    }
    revision += 1
    nativeReturn = nil
    if next == .saving { savingRevision = revision }
    self.biometricNoticeLater = biometricNoticeLater
    backupActionInFlight = false
    guard reportCurrentPhase() else { return }
    let reply = pendingContinue; pendingContinue = nil
    reply?(snapshot)
  }

  func awaitCompletion(_ request: IOSSetupFlowRequest, reply: @escaping Reply) throws {
    precondition(Thread.isMainThread)
    guard matches(request), let requested = request.revision, acceptedCreateSave else {
      throw IOSVaultFailure.invalidInput
    }
    if isTerminal {
      guard requested == revision || requested == savingRevision else { throw IOSVaultFailure.invalidInput }
      reply(snapshot)
      return
    }
    guard phase == .saving, requested == savingRevision else { throw IOSVaultFailure.invalidInput }
    guard completionWaiter == nil else { throw IOSVaultFailure.busy }
    completionWaiter = reply
  }

  /// Observes this exact owner's terminal cleanup across every public phase.
  /// It grants no frame, continuation, cancellation or custody authority.
  func awaitTermination(_ request: IOSSetupFlowRequest, reply: @escaping Reply) throws {
    precondition(Thread.isMainThread)
    guard matches(request) else { throw IOSVaultFailure.invalidInput }
    if isTerminal { reply(snapshot); return }
    guard terminationWaiter == nil else { throw IOSVaultFailure.busy }
    terminationWaiter = reply
  }

  func cancel(reply: @escaping Reply) {
    precondition(Thread.isMainThread)
    guard !isTerminal else { reply(snapshot); return }
    noteQuizFailure(.cancelled)
    cancellationWaiters.append(reply)
    guard !cancelling else { return }
    cancelling = true
    cancelPresentation()
  }

  func interrupt(_ failure: IOSVaultFailure) {
    precondition(Thread.isMainThread)
    guard !isTerminal else { return }
    noteQuizFailure(failure)
    if interruptedFailure == nil { interruptedFailure = failure }
    cancel { _ in }
  }

  /// Called only after the native presentation and accepted workers drain.
  /// Durable publication wins a cancellation race.
  func settle(_ result: Result<Void, IOSVaultFailure>) {
    precondition(Thread.isMainThread)
    guard !isTerminal else { return }
    revision += 1
    switch result {
    case .success: phase = .completed
    case .failure(.storage) where quizEnd == nil: phase = .failed; failure = .storage
    case .failure(let value):
      let value = interruptedFailure ?? value
      switch value {
      case .cancelled: phase = .cancelled
      case .backupExhausted: phase = .cancelledAfterBackupExhaustion
      default: phase = .failed; failure = value
      }
    }
    let reply = pendingContinue; pendingContinue = nil
    let completion = completionWaiter; completionWaiter = nil
    let termination = terminationWaiter; terminationWaiter = nil
    let waiters = cancellationWaiters; cancellationWaiters.removeAll()
    let final = snapshot
    reply?(final)
    completion?(final)
    termination?(final)
    waiters.forEach { $0(final) }
  }

  private static func failureCode(_ failure: IOSVaultFailure) -> String {
    let code = NativeBridge.multiWalletChannelCode(failure)
    let allowed: Set<String> = ["invalid_argument", "vault_inactive", "vault_busy", "vault_expired",
      "vault_denied", "vault_unavailable", "vault_already_exists", "vault_missing", "vault_corrupt",
      "vault_storage", "vault_native", "vault_not_empty", "vault_wallet_full", "vault_recovery_interrupted",
      "vault_screen_capture_active", "vault_recovery_screenshot_exposure", "vault_screenshot_taken"]
    return allowed.contains(code) ? code : "vault_unavailable"
  }
}
