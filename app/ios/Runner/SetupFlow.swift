import Foundation

/// Public UI correlation only. Custody tokens, credentials and word data are
/// owned by the native recovery presentation and never enter these maps.
struct IOSSetupFlowRequest {
  let id: String
  let generation: Int64?
  let revision: Int64?
  let mode: IOSRecoverySession.Mode?
  let method: IOSWalletCredentialMethod?
  let useBiometrics: Bool?

  static func parse(_ command: String, _ arguments: Any?) -> Self? {
    let keys: Set<String>
    switch command {
    case "beginSetupFlow": keys = ["version", "id", "mode", "profile"]
    case "continueSetupFlow": keys = ["version", "id", "generation", "revision", "method", "useBiometrics"]
    case "readSetupFlow", "cancelSetupFlow": keys = ["version", "id", "generation"]
    case "acknowledgeSetupFrame": keys = ["version", "id", "generation", "revision"]
    default: return nil
    }
    guard let source = arguments as? [String: Any], Set(source.keys) == keys,
          integer(source["version"]) == 1,
          let id = source["id"] as? String, id.utf8.count == 64,
          id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
    var mode: IOSRecoverySession.Mode?
    var method: IOSWalletCredentialMethod?
    var biometrics: Bool?
    if command == "beginSetupFlow" {
      guard source["profile"] as? String == "ios-keychain-device-passcode" else { return nil }
      switch source["mode"] as? String {
      case "create": mode = .create
      case "restore": mode = .restore
      default: return nil
      }
    }
    if command == "continueSetupFlow" {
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
      mode: mode, method: method, useBiometrics: biometrics)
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
  typealias Snapshot = [String: Any]
  typealias Reply = (Snapshot) -> Void
  typealias Start = (IOSWalletCredentialMethod, Bool, @escaping () -> Void) throws -> Void
  private enum Phase: String {
    case lockChoice, nativeFlow, completed, cancelled, cancelledAfterBackupExhaustion, failed
  }
  static let frameBudget: TimeInterval = 10
  let id: String
  let generation: Int64
  private(set) var revision: Int64 = 1
  private var phase: Phase = .lockChoice
  private var method: IOSWalletCredentialMethod = .pin
  private var useBiometrics = false
  private let capability: IOSVaultBiometrics.SetupCapability
  private let start: Start
  private let cancelPresentation: () -> Void
  private let releaseFrameCover: () -> Bool
  private var pendingContinue: Reply?
  private var cancellationWaiters: [Reply] = []
  private var cancelling = false
  private var acknowledged = false
  private var failure: IOSVaultFailure?
  private var interruptedFailure: IOSVaultFailure?
  private var frameExpiry: DispatchWorkItem?

  init(id: String, generation: Int64,
       capability: IOSVaultBiometrics.SetupCapability,
       start: @escaping Start, cancel: @escaping () -> Void,
       releaseFrameCover: @escaping () -> Bool) {
    precondition(generation > 0)
    self.id = id; self.generation = generation; self.capability = capability
    self.start = start; cancelPresentation = cancel
    self.releaseFrameCover = releaseFrameCover
  }

  deinit { frameExpiry?.cancel() }

  var isTerminal: Bool { phase != .lockChoice && phase != .nativeFlow }
  var isPublicChoice: Bool { phase == .lockChoice }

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
    } else if phase == .failed { value["code"] = Self.failureCode(failure ?? .native) }
    return value
  }

  func awaitPublicFrame() {
    precondition(Thread.isMainThread)
    guard phase == .lockChoice, !acknowledged, !cancelling else { return }
    frameExpiry?.cancel()
    let expected = revision
    let work = DispatchWorkItem { [weak self] in self?.expirePublicFrame(revision: expected) }
    frameExpiry = work
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.frameBudget, execute: work)
  }

  func expirePublicFrame(revision expected: Int64) {
    guard phase == .lockChoice, revision == expected, !acknowledged, !cancelling else { return }
    interrupt(.expired)
  }

  func acknowledge(_ request: IOSSetupFlowRequest) throws -> Snapshot {
    precondition(Thread.isMainThread)
    guard matches(request), request.revision == revision,
          phase == .lockChoice, !cancelling else { throw IOSVaultFailure.invalidInput }
    if !acknowledged {
      guard releaseFrameCover() else { throw IOSVaultFailure.inactive }
      acknowledged = true
      frameExpiry?.cancel(); frameExpiry = nil
    }
    return ["version": 1, "id": id, "generation": generation,
      "revision": revision, "acknowledged": true]
  }

  func proceed(_ request: IOSSetupFlowRequest, reply: @escaping Reply) throws {
    precondition(Thread.isMainThread)
    guard matches(request), request.revision == revision, phase == .lockChoice,
          acknowledged, !cancelling, pendingContinue == nil,
          let method = request.method, let useBiometrics = request.useBiometrics,
          !useBiometrics || capability.availability == .available else {
      throw IOSVaultFailure.invalidInput
    }
    self.method = method; self.useBiometrics = useBiometrics
    phase = .nativeFlow; revision += 1; acknowledged = false
    pendingContinue = reply
    let expected = revision
    do {
      try start(method, useBiometrics) { [weak self] in
        self?.returnedToChoice(revision: expected)
      }
    } catch { interrupt((error as? IOSVaultFailure) ?? .native) }
  }

  private func returnedToChoice(revision expected: Int64) {
    precondition(Thread.isMainThread)
    guard phase == .nativeFlow, revision == expected, !cancelling else { return }
    phase = .lockChoice; revision += 1
    let reply = pendingContinue; pendingContinue = nil
    awaitPublicFrame()
    reply?(snapshot)
  }

  func cancel(reply: @escaping Reply) {
    precondition(Thread.isMainThread)
    guard !isTerminal else { reply(snapshot); return }
    cancellationWaiters.append(reply)
    guard !cancelling else { return }
    cancelling = true
    frameExpiry?.cancel(); frameExpiry = nil
    cancelPresentation()
  }

  func interrupt(_ failure: IOSVaultFailure) {
    precondition(Thread.isMainThread)
    guard !isTerminal else { return }
    if interruptedFailure == nil { interruptedFailure = failure }
    cancel { _ in }
  }

  /// Called only after the native presentation and accepted workers drain.
  /// Durable publication wins a cancellation race.
  func settle(_ result: Result<Void, IOSVaultFailure>) {
    precondition(Thread.isMainThread)
    guard !isTerminal else { return }
    frameExpiry?.cancel(); frameExpiry = nil
    revision += 1
    switch result {
    case .success: phase = .completed
    case .failure(.storage): phase = .failed; failure = .storage
    case .failure(let value):
      let value = interruptedFailure ?? value
      switch value {
      case .cancelled: phase = .cancelled
      case .backupExhausted: phase = .cancelledAfterBackupExhaustion
      default: phase = .failed; failure = value
      }
    }
    let reply = pendingContinue; pendingContinue = nil
    let waiters = cancellationWaiters; cancellationWaiters.removeAll()
    let final = snapshot
    reply?(final)
    waiters.forEach { $0(final) }
  }

  private static func failureCode(_ failure: IOSVaultFailure) -> String {
    let code = NativeBridge.multiWalletChannelCode(failure)
    let allowed: Set<String> = ["invalid_argument", "vault_inactive", "vault_busy", "vault_expired",
      "vault_denied", "vault_unavailable", "vault_already_exists", "vault_missing", "vault_corrupt",
      "vault_storage", "vault_native", "vault_not_empty", "vault_wallet_full", "vault_recovery_interrupted",
      "vault_screen_capture_active", "vault_recovery_screenshot_exposure"]
    return allowed.contains(code) ? code : "vault_unavailable"
  }
}
