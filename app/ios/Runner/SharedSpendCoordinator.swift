import Foundation

/// App-side owner of the one signing round. Rust owns its phase, every close,
/// rollback and wait. This object keeps the app-only aliases, the decoded
/// review, the response display and the storage root, and runs what Rust returns.
final class IOSSigningRoundCoordinator {
  typealias Reply = Result<[String: Any], IOSVaultFailure>
  typealias Completion = (Reply) -> Void
  struct Adoption {
    let handle: String
    let replacementCandidate: Bool
  }
  struct UnifiedAdoption {
    let session: [String: Any]
    let requestState: String
  }

  /// Everything the round asks of Rust, the vault and the app. Calls start on main.
  struct Native {
    var phase: () -> UInt32
    /// Reports one round event. The reply may wait for a drain.
    var request: (_ event: UInt32, _ arg: UInt64, _ reply: @escaping (UInt32) -> Void) -> Void
    var foreground: () -> Bool
    var prepare: (VaultNativeToken, @escaping (VaultRoundPreparedResult) -> Void) -> Void
    var review: (VaultRoundPreparedResult, TimeInterval, IOSVaultStorageGate.Owner,
                 @escaping (Result<IOSSigningRoundReview, IOSVaultFailure>) -> Void) -> Void
    /// nil means the lifecycle fence prevented dispatch, so nothing was committed.
    var commit: (VaultNativeToken, [UInt8], @escaping (VaultRoundCommitResult?) -> Void) -> Void
    var finish: (VaultNativeToken, [UInt8], IOSVaultStorageGate.Owner, IOSPhraseDiagnosticTrace,
                 @escaping () -> Void, @escaping (IOSSigningRoundFinishOutcome) -> Void) -> Void
    var redisplay: (VaultRoundResponseHandle, IOSVaultStorageGate.Owner, IOSPhraseDiagnosticTrace,
                    @escaping (Result<IOSSigningRoundMetadata, IOSVaultFailure>) -> Void) -> Void
    var frame: (VaultRoundResponseHandle, Int, IOSVaultStorageGate.Owner, IOSSigningRoundFrameFence, IOSPhraseDiagnosticTrace,
                @escaping (Result<IOSSharedSpendFrame, IOSVaultFailure>) -> Void) -> Void
    var reportCameraHidden: (UInt64) -> Void = { _ in }
    var concealDisplay: (String) -> Void
    var endKeepAwake: (String) -> Void
    var event: ([String: Any]) -> Void
    var makeAlias: () -> String? = IOSSharedSpendBytes.randomAlias
    var hasRoundScanAwaitingHidden: (VaultNativeToken) -> Bool = { _ in true }
  }

  /// One scan. Its alias may still cancel a review that never reached Flutter,
  /// so it stays until the first approval.
  final class Scan {
    let id: String
    let alias: String
    let token: IOSNativeHandle<VaultNativeToken>
    let replacementCandidate: Bool
    var progress: IOSSelectedScanProgress?
    var completion: Completion?
    var failure: IOSVaultFailure?
    /// Preparation continues here after transient inactivity.
    var resume: (() -> Void)?
    init(id: String, alias: String, token: VaultNativeToken, replacementCandidate: Bool) {
      self.id = id; self.alias = alias; self.token = IOSNativeHandle(token)
      self.replacementCandidate = replacementCandidate
    }
    deinit { token.close() }
  }
  final class Review {
    let id: String
    let token: IOSNativeHandle<VaultNativeToken>
    let value: IOSSigningRoundReview
    var diagnostics: IOSPhraseDiagnosticTrace?
    init(id: String, token: VaultNativeToken, value: IOSSigningRoundReview) {
      self.id = id; self.token = IOSNativeHandle(token); self.value = value
    }
    deinit { token.close(); value.close() }
  }
  final class Response {
    let handle: IOSNativeHandle<VaultRoundResponseHandle>
    let identity: IOSSigningRoundMetadata.Identity
    let diagnostics: IOSPhraseDiagnosticTrace
    var metadata: IOSSigningRoundMetadata?
    var displayId: String?
    var fence = IOSSigningRoundFrameFence()
    var framePending = false
    init(_ handle: VaultRoundResponseHandle, _ metadata: IOSSigningRoundMetadata, _ displayId: String,
         _ diagnostics: IOSPhraseDiagnosticTrace) {
      self.handle = IOSNativeHandle(handle); self.metadata = metadata; identity = metadata.identity
      self.displayId = displayId; self.diagnostics = diagnostics
    }
    deinit { handle.close() }
  }
  final class Operation {
    var id: String
    var nativeOperationId: String?
    let storageOwner: IOSVaultStorageGate.Owner
    var scan: Scan?
    var review: Review?
    var response: Response?
    var privacyRevocationSent = false
    /// A storage error was already reported for this operation's close.
    var storageErrorReported = false
    /// The native work was asked to end, so its close is announced.
    var ending = false
    /// The last cancelled scan whose earlier response stayed.
    var aborted: (id: String, alias: String)?
    init(id: String, storageOwner: IOSVaultStorageGate.Owner) {
      self.id = id; self.storageOwner = storageOwner
    }
  }

  let native: Native
  let workEffects: IOSPrivateWorkEffects
  let retireRoot: (IOSVaultStorageGate.Owner) -> Void
  // Only this type and its handoff extension change the operation.
  private var interruptedID: String?
  var operation: Operation? {
    didSet { if operation != nil { interruptedID = nil } }
  }
  var hasCleanupFault = false

  init(native: Native, workEffects: IOSPrivateWorkEffects,
       retireRoot: @escaping (IOSVaultStorageGate.Owner) -> Void) {
    self.native = native; self.workEffects = workEffects; self.retireRoot = retireRoot
  }

  // MARK: - Observation

  var hasOwner: Bool { operation != nil }
  var requiresPrivacyCover: Bool { hasCleanupFault }
  var hasPrivatePresentation: Bool {
    guard let current = operation else { return false }
    return current.scan != nil || current.review != nil || current.response?.metadata != nil ||
      current.response?.framePending == true
  }
  var hasSigningDisplay: Bool {
    guard !hasCleanupFault, let current = operation, retained(current) else { return false }
    if native.phase() == VAULT_ROUND_PHASE_REVIEW { return current.review != nil }
    return native.phase() == VAULT_ROUND_PHASE_RESPONSE && current.response?.displayId != nil
  }
  func retained(_ current: Operation) -> Bool {
    current.storageOwner.privateWork?.retained(
      closing: current.privacyRevocationSent || native.phase() == VAULT_ROUND_PHASE_CLOSING,
      rootLost: !current.storageOwner.isCurrent) == true
  }
  func ownsResponse(id: String, displayId: String) -> Bool {
    operation?.id == id && operation?.response?.displayId == displayId
  }
  #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
  func e2eRetainsResponse(nativeOperationId: String) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, current.nativeOperationId == nativeOperationId,
          current.scan == nil, let response = current.response else { return false }
    return response.metadata == nil && response.displayId == nil
  }
  #endif
  func canStart(id: String) -> Bool {
    operation == nil || reusableStorageOwner(id: id) != nil
  }
  /// A next scan reuses the root of the response it may replace.
  func reusableStorageOwner(id: String) -> IOSVaultStorageGate.Owner? {
    guard let current = operation, current.id == id, current.response?.framePending == false,
          native.phase() == VAULT_ROUND_PHASE_RESPONSE, current.storageOwner.isCurrent,
          current.storageOwner.privateWork?.live == true else { return nil }
    return current.storageOwner
  }
  func diagnostic(id: String) -> [String: Any]? {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id else { return nil }
    return current.review?.diagnostics?.wire ?? current.response?.diagnostics.wire
  }
  func reportBackgroundDisplay() {
    precondition(Thread.isMainThread)
    if hasSigningDisplay { _ = operation?.storageOwner.privateWork?.phase(VAULT_WORK_PHASE_SIGNING_DISPLAY) }
  }
  func activateKeepAwake(id: String, begin: (String) -> Bool) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id else { return false }
    guard native.phase() == VAULT_ROUND_PHASE_SCANNING, native.foreground() else { return true }
    return begin(id)
  }
  func restoreKeepAwake(begin: (String) -> Bool) {
    precondition(Thread.isMainThread)
    guard !hasCleanupFault, native.foreground(), let current = operation, let scan = current.scan else { return }
    if let resume = scan.resume {
      scan.resume = nil
      resume()
    } else if allowsCamera(scan.alias) { _ = begin(current.id) }
  }

  // MARK: - Close

  /// Hides what the close makes unusable, asks Rust for it and settles its answer.
  private func close(_ current: Operation, _ event: UInt32, announce: Bool = true,
                     _ done: @escaping (UInt32) -> Void = { _ in }) {
    native.endKeepAwake(current.id)
    if let scan = current.scan { scan.resume = nil }
    if event == VAULT_LIFECYCLE_ROUND_END { current.aborted = nil; hide(current.response) }
    current.ending = current.ending || announce && (event == VAULT_LIFECYCLE_ROUND_END || current.review != nil)
    native.request(event, 0) { [self] reply in
      settle(current, reply, event)
      done(reply)
    }
  }

  func hide(_ response: Response?) {
    guard let response else { return }
    response.fence.close()
    if let display = response.displayId { native.concealDisplay(display) }
    response.metadata?.close(); response.metadata = nil; response.displayId = nil
  }

  private func settle(_ current: Operation, _ reply: UInt32, _ event: UInt32) {
    guard operation === current else { return }
    let scan = current.scan
    let completion = scan?.completion
    let failure = scan?.failure
    scan?.completion = nil
    if reply == VAULT_LIFECYCLE_REPLY_STORAGE {
      hasCleanupFault = true; current.storageOwner.block()
    }
    // RUST owns keep/drop: ROUND_RETAINED keeps the predecessor response;
    // ROUND_ABSENT on a scan-cancel means no close ran and the response is still live.
    let keepsResponse = reply == VAULT_LIFECYCLE_REPLY_ROUND_RETAINED ||
      reply == VAULT_LIFECYCLE_REPLY_ROUND_ABSENT &&
      event == VAULT_LIFECYCLE_ROUND_CANCEL && current.response != nil
    if keepsResponse, !hasCleanupFault {
      current.scan = nil
      if let scan { current.aborted = (scan.id, scan.alias) }
    } else {
      current.scan = nil
      hide(current.response)
      current.review = nil; current.response = nil
      operation = nil
      current.storageOwner.close()
      if current.ending {
        if hasCleanupFault {
          if !current.storageErrorReported {
            current.storageErrorReported = true
            native.event(envelope(current, phase: "error", result: ["code": "storage"]))
          }
        } else if !current.privacyRevocationSent {
          native.event(envelope(current, phase: "revoked", result: [:]))
        }
      }
    }
    completion?(.failure(hasCleanupFault ? .storage : (failure ?? .cancelled)))
  }

  /// Reports a failure once and ends what it belongs to.
  func fail(_ current: Operation, _ failure: IOSVaultFailure, whole: Bool = false) {
    if failure != .cancelled {
      if failure == .storage {
        if !current.storageErrorReported {
          current.storageErrorReported = true
          native.event(envelope(current, phase: "error", result: errorResult(failure)))
        }
      } else {
        native.event(envelope(current, phase: "error", result: errorResult(failure)))
      }
      current.scan?.failure = failure
      if failure == .storage { hasCleanupFault = true; current.storageOwner.block() }
    }
    close(current, whole || failure == .storage ? VAULT_LIFECYCLE_ROUND_END : VAULT_LIFECYCLE_ROUND_CANCEL)
  }

  func end(_ current: Operation, _ done: @escaping (UInt32) -> Void) {
    close(current, VAULT_LIFECYCLE_ROUND_END, done)
  }

  func cancelHandle(id: String, handle alias: String) {
    precondition(Thread.isMainThread)
    guard let current = operation, let scan = current.scan, scan.id == id, scan.alias == alias,
          current.review == nil else { return }
    close(current, VAULT_LIFECYCLE_ROUND_CANCEL)
  }

  private func keeps(_ current: Operation?, id: String, alias: String) -> Bool {
    guard let current, let aborted = current.aborted, aborted == (id, alias) else { return false }
    return !hasCleanupFault && current.id == id && current.scan == nil && current.response != nil &&
      current.storageOwner.isCurrent && native.phase() == VAULT_ROUND_PHASE_RESPONSE
  }

  /// Called after the exact camera/presentation drain. A saved success may only
  /// lose retention, never acquire it later.
  func reconcileScanCancellation(id: String, handle alias: String, value: [String: Any]) -> Reply {
    precondition(Thread.isMainThread)
    guard !hasCleanupFault else { return .failure(.storage) }
    var reply = value
    reply["retained"] = value["retained"] as? Bool == true && keeps(operation, id: id, alias: alias)
    return .success(reply)
  }

  func cancelScan(id: String, handle alias: String, completion: @escaping Completion) {
    precondition(Thread.isMainThread)
    guard !hasCleanupFault else { completion(.failure(.storage)); return }
    func answer(_ status: String) {
      completion(.success(["version": 1, "id": id, "status": status,
                           "retained": keeps(operation, id: id, alias: alias)]))
    }
    guard let current = operation, let scan = current.scan, scan.id == id, scan.alias == alias else {
      answer("absent"); return
    }
    close(current, VAULT_LIFECYCLE_ROUND_CANCEL) { reply in
      if reply == VAULT_LIFECYCLE_REPLY_STORAGE { completion(.failure(.storage)) } else { answer("revoked") }
    }
  }

  func cancelReview(id: String, reviewId: String, completion: @escaping Completion) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id, current.review?.id == reviewId else {
      let retained = operation.map { $0.id == id && $0.storageOwner.isCurrent && $0.response != nil } ?? false
      completion(.success(["version": 1, "id": id, "status": "absent", "retained": retained])); return
    }
    close(current, VAULT_LIFECYCLE_ROUND_END, announce: false) { reply in
      completion(reply == VAULT_LIFECYCLE_REPLY_STORAGE ? .failure(.storage) :
        .success(["version": 1, "id": id, "status": "cancelled", "retained": false]))
    }
  }

  func terminate(id: String, completion: @escaping Completion) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id else {
      // A replacement engine may join after END_OWNERS already drained the round.
      if interruptedID == id {
        interruptedID = nil
        completion(hasCleanupFault ? .failure(.storage) : .success(["version": 1, "id": id, "status": "closed"]))
      } else {
        completion(.success(["version": 1, "id": id, "status": "absent"]))
      }
      return
    }
    end(current) { reply in
      completion(reply == VAULT_LIFECYCLE_REPLY_STORAGE ? .failure(.storage) :
        .success(["version": 1, "id": id, "status": "closed"]))
    }
  }

  func interrupt(endingOwner: Bool = false) {
    precondition(Thread.isMainThread)
    if let current = operation {
      if endingOwner { interruptedID = current.id }
      close(current, VAULT_LIFECYCLE_ROUND_END)
    }
  }

  enum RevocationCause: String { case capture, other }

  /// Capture can also retire the credential or unified parent synchronously.
  /// Notify the exact Flutter route before either parent can drop its round.
  func notifyPrivacyRevocation(cause: RevocationCause) {
    precondition(Thread.isMainThread)
    guard let current = operation, !current.privacyRevocationSent else { return }
    current.privacyRevocationSent = true
    native.event(envelope(current, phase: "revoked", result: ["cause": cause.rawValue]))
  }

  /// Rust says the running close or hide is late. It is never a cleanup result.
  func reportDelayedCleanup() {
    precondition(Thread.isMainThread)
    if let current = operation { native.event(envelope(current, phase: "cleanupDelayed", result: [:])) }
  }

  // MARK: - Wire

  func envelope(_ current: Operation, phase: String, result: [String: Any]) -> [String: Any] {
    ["version": 1, "kind": "sharedSpend", "id": current.id, "phase": phase, "result": result]
  }
  private func errorCode(_ failure: IOSVaultFailure) -> String {
    if let cause = failure.rustRefusalCause { return cause }
    switch failure {
    case .inactive: return "inactive"
    case .busy: return "busy"
    case .cancelled: return "cancelled"
    case .expired: return "expired"
    case .denied: return "denied"
    case .unavailable: return "unavailable"
    case .biometricPolicyChangedFaceID: return "biometric_policy_changed_face_id"
    case .biometricPolicyChangedTouchID: return "biometric_policy_changed_touch_id"
    case .biometricPolicyChangedOpticID: return "biometric_policy_changed_optic_id"
    case .biometricPolicyChangedBiometrics: return "biometric_policy_changed_biometrics"
    case .storage: return "storage"
    default: return "native"
    }
  }
  private func errorResult(_ failure: IOSVaultFailure) -> [String: Any] {
    failure.nativeStatus != nil ? failure.signingErrorResult : ["code": errorCode(failure)]
  }
  static func nonzero(_ token: VaultNativeToken) -> Bool {
    withUnsafeBytes(of: token) { $0.contains { $0 != 0 } }
  }
  static func validResponse(_ response: VaultRoundResponseHandle) -> Bool {
    nonzero(response.display) && nonzero(response.acknowledgement)
  }
}
