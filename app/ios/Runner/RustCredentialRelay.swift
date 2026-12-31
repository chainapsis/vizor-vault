import Flutter
import Foundation

enum IOSBiometricRetry {
  static func feedback(_ code: UInt32) -> String? {
    switch code {
    case VAULT_CREDENTIAL_FEEDBACK_BIOMETRIC_CANCELLED: return "biometricCancelled"
    case VAULT_CREDENTIAL_FEEDBACK_BIOMETRICS_LOCKED_OUT: return "biometricsLockedOut"
    case VAULT_CREDENTIAL_FEEDBACK_BIOMETRICS_UNAVAILABLE: return "biometricsUnavailable"
    default: return nil
    }
  }

  static func submit(_ fields: [String: IOSCredentialWirePacket.Value], packet: IOSCredentialWirePacket,
                     perform: (UnsafePointer<UInt8>) -> VaultLifecycleResult) -> VaultLifecycleResult? {
    guard Set(fields.keys) == ["version", "operation", "token"] else { return nil }
    return packet.withInput(fields["token"]) { bytes -> VaultLifecycleResult? in
      guard bytes.count == 32, let base = bytes.baseAddress else { return nil }
      return perform(base)
    }
  }
}

/// Thin Swift relay over the `vault_credential_*` C ABI.
/// Rust owns every decision (admission, one-use token, retry/delay/deadline,
/// policy/biometric rules, commit/ACK order, outcome). Swift owns only OS
/// effects, queues, the relay's retry timer, the single PIN buffer owner
/// (`IOSWalletPIN` -> `IOSWalletBytes`), and Flutter channel replies.
final class IOSRustCredentialRelay {
  typealias Reply = (Any?) -> Void
  typealias Schedule = RustOwnerRelay.Schedule

  static func mustDefer(_ action: UInt32, safe: () -> Bool) -> Bool {
    (action == VAULT_CREDENTIAL_ACTION_PROMPT || action == VAULT_CREDENTIAL_ACTION_BIOMETRIC) && !safe()
  }

  static func canChangeBack(kind: UInt32, purpose: UInt32, pending: Bool) -> Bool {
    kind == VAULT_CREDENTIAL_KIND_CHANGE && purpose == VAULT_CREDENTIAL_PURPOSE_CONFIRM && !pending
  }

  struct Effects {
    let readRoot: (@escaping (UnsafeBufferPointer<UInt8>) throws -> Void) throws -> Void
    var prepareSetupStore: () throws -> Void = {}
    var invalidateViewing: () -> Bool = { true }
    let readPolicy: (IOSWalletCredentialIdentity) throws -> (enrolled: Bool, policy: UInt32)
    let evaluateBiometric: (IOSWalletCredentialIdentity, @escaping () -> Bool) -> UInt32
    let retireBiometric: (IOSWalletCredentialIdentity) throws -> Void
    let ensureSecurityLog: () -> Bool
    let onDeleteCompleted: () -> Void
    var observePostDeleteInventory: () -> IOSAppPrivacyCover.Inventory = { .deferred }
    var onPostDeleteInventory: (IOSAppPrivacyCover.Inventory) -> Void = { _ in }
    let biometryDisplayName: () -> String
    let lockAfterCancelledUnlock: () throws -> Void
    let unlockCompletedPayload: () -> [String: Any]?
    let selectedSession: () -> String?
    let clock: () throws -> Data
    let safe: () -> Bool
    var showBiometric: (String) -> (() -> Void) = { _ in {} }
    let sendRevoked: (String, String) -> Void
    let applyResult: (VaultLifecycleResult) -> Void
    let wake: () -> Void
  }

  private final class PendingParent {
    let id: String
    let method: String
    let parentID: String?
    let current: () -> Bool
    let cancel: (Bool, String?) -> Bool
    var reply: Reply?
    var revocationWaiters: [Reply] = []
    var admitted = false
    var terminalStartReplyRequired = false
    var revoked = false
    var revocationNotified = false
    var retired = false
    var deferredDelivery: ([String: Any], Any?, Bool)?

    init(id: String, method: String, parentID: String?, current: @escaping () -> Bool,
         cancel: @escaping (Bool, String?) -> Bool, reply: @escaping Reply) {
      self.id = id; self.method = method; self.parentID = parentID
      self.current = current; self.cancel = cancel; self.reply = reply
    }
  }

  private final class ActiveFlow: RustSlotFlow {
    let id: String
    let ticket: UInt64
    let kind: UInt32
    let requestId: String?
    let verificationOnly: Bool
    let work: IOSPrivateWorkRegistration
    let ownsWork: Bool
    let storageOwner: IOSVaultStorageGate.Owner?
    let storageUse: IOSVaultStorageGate.Use?
    let parentCompletion: ((Result<Data, IOSVaultFailure>) -> Void)?
    var observeTerminal: (([String: Any]) -> Void)?
    var pendingReply: Reply?
    var revocationWaiters: [Reply] = []
    var revocationNotified = false
    var deferredPromptRevision: UInt32?
    var resumePrompt = false
    var biometricRetry = false
    var dispatchedRevision: UInt32 = 0
    var lastPromptPurpose: UInt32 = 0
    var settling = false
    var commitSent = false
    var logRefused = false
    var rootAccessDenied = false
    var probeIdentity: IOSWalletCredentialIdentity?

    init(id: String, ticket: UInt64, kind: UInt32 = VAULT_CREDENTIAL_KIND_UNLOCK,
         requestId: String? = nil, verificationOnly: Bool = false,
         work: IOSPrivateWorkRegistration, ownsWork: Bool = true,
         storageOwner: IOSVaultStorageGate.Owner?, storageUse: IOSVaultStorageGate.Use?,
         parentCompletion: ((Result<Data, IOSVaultFailure>) -> Void)? = nil,
         pendingReply: Reply?) {
      self.id = id; self.ticket = ticket; self.kind = kind; self.requestId = requestId
      self.verificationOnly = verificationOnly; self.work = work; self.ownsWork = ownsWork
      self.storageOwner = storageOwner; self.storageUse = storageUse
      self.parentCompletion = parentCompletion; self.pendingReply = pendingReply
    }
  }

  private static let actionOrder: [UInt32] = [
    VAULT_CREDENTIAL_ACTION_PROMPT, VAULT_CREDENTIAL_ACTION_ROOT_READ,
    VAULT_CREDENTIAL_ACTION_POLICY_READ, VAULT_CREDENTIAL_ACTION_PROBE,
    VAULT_CREDENTIAL_ACTION_BIOMETRIC, VAULT_CREDENTIAL_ACTION_RETIRE_BIOMETRIC,
    VAULT_CREDENTIAL_ACTION_STEP, VAULT_CREDENTIAL_ACTION_CANCEL,
    VAULT_CREDENTIAL_ACTION_REMOVE_ENROLLMENT,
  ]

  private let worker: DispatchQueue
  private let biometricQueue = DispatchQueue(label: "com.keplr.vizor.vault.credential-biometric")
  private let workEffects: IOSPrivateWorkEffects
  private let storageGate: IOSVaultStorageGate
  private let nowMs: () -> UInt64
  private let schedule: Schedule
  private let effects: Effects
  private let readSnapshot: (UInt64) -> VaultCredentialSnapshot
  private let onSettlement: () -> Void

  // Guards cross-thread PIN/candidate ownership and cancel seen by workers.
  private let stateLock = NSLock()
  private var pendingPIN: IOSWalletPIN?
  private var candidatePIN: IOSWalletPIN?
  private var cancelledTicket: UInt64 = 0
  private var activeCancelReason: UInt32?
  private var trackedParentID: String?
  private var trackedParentRevoked = false

  private var active: ActiveFlow?
  private var pendingParent: PendingParent?
  private var terminals: [(String, [String: Any])] = []
  private let relay = RustOwnerRelay(.credential)

  #if DEBUG
  // Queue behind the current biometric evaluation and its Rust completion.
  func testAfterBiometricEvaluation(_ resume: @escaping () -> Void) {
    biometricQueue.async { DispatchQueue.main.async(execute: resume) }
  }

  var testRetryProbe: (() -> Bool)?
  var testProbeRestored: ((IOSWalletPIN?) -> Void)?
  var testBeforeProbeCall: ((IOSWalletPIN) -> Void)?
  private(set) var testLastObservedPIN: IOSWalletPIN?
  #endif

  init(
    worker: DispatchQueue,
    workEffects: IOSPrivateWorkEffects,
    storageGate: IOSVaultStorageGate,
    nowMs: @escaping () -> UInt64 = IOSMonotonicClock.milliseconds,
    schedule: @escaping Schedule = RustOwnerRelay.schedule,
    effects: Effects,
    readSnapshot: @escaping (UInt64) -> VaultCredentialSnapshot = { vault_credential_snapshot($0) },
    onSettlement: @escaping () -> Void = {}
  ) {
    self.worker = worker; self.workEffects = workEffects; self.storageGate = storageGate
    self.nowMs = nowMs; self.schedule = schedule; self.effects = effects
    self.readSnapshot = readSnapshot; self.onSettlement = onSettlement
  }

  deinit {
    setPendingPIN(nil)
    setCandidatePIN(nil)
  }

  var hasActiveFlow: Bool { precondition(Thread.isMainThread); return active != nil }
  var activeWorkTicket: UInt64 { precondition(Thread.isMainThread); return active?.ticket ?? 0 }
  var isBusy: Bool { precondition(Thread.isMainThread); return active != nil || pendingParent != nil }
  var pendingParentID: String? { precondition(Thread.isMainThread); return pendingParent?.id }
  var currentPromptPurpose: UInt32 { precondition(Thread.isMainThread); return active?.lastPromptPurpose ?? 0 }

  func owns(operation id: String) -> Bool {
    precondition(Thread.isMainThread)
    return active?.id == id || pendingParent?.id == id || terminals.contains(where: { $0.0 == id })
  }

  func ownsPendingParent(method: String) -> Bool {
    precondition(Thread.isMainThread)
    return pendingParent?.method == method
  }

  func didAdmitParent() {
    precondition(Thread.isMainThread)
    pendingParent?.admitted = true
  }

  func requireTerminalStartReply() {
    precondition(Thread.isMainThread)
    pendingParent?.terminalStartReplyRequired = true
  }

  /// Safe from worker threads (networkSwitch/accountReveal currentness closures).
  func isParentRevoked(id: String) -> Bool {
    stateLock.lock(); defer { stateLock.unlock() }
    guard trackedParentID == id else { return true }
    return trackedParentRevoked
  }

  private func trackParent(id: String?, revoked: Bool) {
    stateLock.lock()
    trackedParentID = id
    trackedParentRevoked = revoked
    stateLock.unlock()
  }

  // MARK: - Rust ABI mappings (unknown codes never become success or "none")

  private static func isCompleted(_ outcome: UInt32) -> Bool {
    outcome == VAULT_CREDENTIAL_OUTCOME_COMPLETED ||
      outcome == VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED ||
      outcome == VAULT_CREDENTIAL_OUTCOME_COMPLETED_RETIRED ||
      outcome == VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED_RETIRED
  }

  private static func isRetired(_ outcome: UInt32) -> Bool {
    outcome == VAULT_CREDENTIAL_OUTCOME_COMPLETED_RETIRED ||
      outcome == VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED_RETIRED
  }

  private static func outcomeWireCode(_ outcome: UInt32) -> String {
    switch outcome {
    case VAULT_CREDENTIAL_OUTCOME_STALE, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION: return "staleOperation"
    case VAULT_CREDENTIAL_OUTCOME_BUSY: return "busy"
    case VAULT_CREDENTIAL_OUTCOME_INACTIVE: return "inactive"
    case VAULT_CREDENTIAL_OUTCOME_EXPIRED: return "expired"
    case VAULT_CREDENTIAL_OUTCOME_DENIED, VAULT_CREDENTIAL_OUTCOME_CONSUMED: return "denied"
    case VAULT_CREDENTIAL_OUTCOME_UNAVAILABLE_RETIRED: return "biometricPolicyChanged"
    case VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN: return "cleanupUncertain"
    case VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST, VAULT_CREDENTIAL_OUTCOME_INVALID_LEASE: return "invalidRequest"
    case VAULT_CREDENTIAL_OUTCOME_CUSTODY_MISSING: return "custodyMissing"
    case VAULT_CREDENTIAL_OUTCOME_CUSTODY_CORRUPT: return "custodyCorrupt"
    default: return "unavailable"
    }
  }

  private static func vaultFailure(_ outcome: UInt32) -> IOSVaultFailure {
    switch outcome {
    case VAULT_CREDENTIAL_OUTCOME_EXPIRED: return .expired
    case VAULT_CREDENTIAL_OUTCOME_INACTIVE: return .inactive
    case VAULT_CREDENTIAL_OUTCOME_BUSY: return .busy
    case VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST, VAULT_CREDENTIAL_OUTCOME_INVALID_LEASE: return .invalidInput
    case VAULT_CREDENTIAL_OUTCOME_UNAVAILABLE_RETIRED: return IOSVaultBiometrics.policyChangedFailure()
    case VAULT_CREDENTIAL_OUTCOME_CUSTODY_MISSING: return .custodyMissing
    case VAULT_CREDENTIAL_OUTCOME_CUSTODY_CORRUPT: return .custodyCorrupt
    case VAULT_CREDENTIAL_OUTCOME_CANCELLED, VAULT_CREDENTIAL_OUTCOME_ABSENT,
         VAULT_CREDENTIAL_OUTCOME_STALE, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION: return .cancelled
    case VAULT_CREDENTIAL_OUTCOME_STORAGE, VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN: return .storage
    default: return .unavailable
    }
  }

  private func feedbackWire(_ raw: UInt32) -> String? {
    switch raw {
    case VAULT_CREDENTIAL_FEEDBACK_NONE: return "none"
    case VAULT_CREDENTIAL_FEEDBACK_MISMATCH, VAULT_CREDENTIAL_FEEDBACK_DELAYED: return "mismatch"
    case VAULT_CREDENTIAL_FEEDBACK_CONFIRMATION_MISMATCH: return "confirmationMismatch"
    case VAULT_CREDENTIAL_FEEDBACK_DUPLICATE: return "duplicate"
    case VAULT_CREDENTIAL_FEEDBACK_BIOMETRIC_CANCELLED: return "biometricCancelled"
    case VAULT_CREDENTIAL_FEEDBACK_FACE_ID_UNAVAILABLE: return "faceIDUnavailable"
    case VAULT_CREDENTIAL_FEEDBACK_TOUCH_ID_UNAVAILABLE: return "touchIDUnavailable"
    case VAULT_CREDENTIAL_FEEDBACK_BIOMETRICS_LOCKED_OUT: return "biometricsLockedOut"
    case VAULT_CREDENTIAL_FEEDBACK_BIOMETRICS_UNAVAILABLE:
      switch effects.biometryDisplayName() {
      case "Face ID": return "faceIDUnavailable"
      case "Touch ID": return "touchIDUnavailable"
      default: return "biometricsUnavailable"
      }
    default: return nil
    }
  }

  private static func revocationReason(_ reason: UInt32?) -> String {
    switch reason {
    case VAULT_CREDENTIAL_REASON_BACKGROUND: return "background"
    case VAULT_CREDENTIAL_REASON_LOCK: return "lock"
    case VAULT_CREDENTIAL_REASON_EXPIRED: return "expired"
    case VAULT_CREDENTIAL_REASON_SELECTION_REPLACED: return "selectionReplaced"
    case VAULT_CREDENTIAL_REASON_DETACHED: return "detached"
    case VAULT_CREDENTIAL_REASON_CAPTURE: return "capture"
    default: return "user"
    }
  }

  private static func retirementReason(_ reason: IOSPrivateWorkRetirement) -> UInt32 {
    switch reason {
    case .lock: return VAULT_CREDENTIAL_REASON_LOCK
    case .background, .inactive: return VAULT_CREDENTIAL_REASON_BACKGROUND
    case .unknown: return VAULT_CREDENTIAL_REASON_SELECTION_REPLACED
    case .live: return VAULT_CREDENTIAL_REASON_USER
    }
  }

  private static func purposeWire(_ raw: UInt32) -> String? {
    switch raw {
    case VAULT_CREDENTIAL_PURPOSE_UNLOCK: return "unlock"
    case VAULT_CREDENTIAL_PURPOSE_CURRENT: return "current"
    case VAULT_CREDENTIAL_PURPOSE_SET: return "set"
    case VAULT_CREDENTIAL_PURPOSE_CONFIRM: return "confirm"
    case VAULT_CREDENTIAL_PURPOSE_DELETE: return "delete"
    case VAULT_CREDENTIAL_PURPOSE_AUTHORIZE: return "authorize"
    default: return nil
    }
  }

  private static func methodWire(_ raw: UInt32) -> String? {
    switch raw {
    case VAULT_CREDENTIAL_METHOD_PIN: return "pin"
    case VAULT_CREDENTIAL_METHOD_PASSWORD: return "password"
    default: return nil
    }
  }

  // MARK: - Single PIN buffer and cancel state

  private func setPendingPIN(_ next: IOSWalletPIN?) {
    stateLock.lock()
    let previous = pendingPIN
    pendingPIN = next
    stateLock.unlock()
    previous?.erase()
  }

  private func takePendingPIN() -> IOSWalletPIN? {
    stateLock.lock()
    defer { stateLock.unlock() }
    let pin = pendingPIN
    pendingPIN = nil
    return pin
  }

  private func setCandidatePIN(_ next: IOSWalletPIN?) {
    stateLock.lock()
    let previous = candidatePIN
    candidatePIN = next
    stateLock.unlock()
    previous?.erase()
  }

  private func takeCandidatePIN() -> IOSWalletPIN? {
    stateLock.lock()
    defer { stateLock.unlock() }
    let pin = candidatePIN
    candidatePIN = nil
    return pin
  }

  private func markCancelled(ticket: UInt64, reason: UInt32) {
    stateLock.lock()
    if cancelledTicket != ticket {
      cancelledTicket = ticket
      activeCancelReason = reason
    } else if activeCancelReason == nil {
      activeCancelReason = reason
    }
    stateLock.unlock()
  }

  private func finishProbe(ticket: UInt64, pin: IOSWalletPIN, candidate: IOSWalletPIN?,
                           after: VaultCredentialSnapshot) {
    stateLock.lock()
    defer { stateLock.unlock() }
    if after.ticket == ticket, after.outcome == VAULT_CREDENTIAL_OUTCOME_NONE,
       after.action & VAULT_CREDENTIAL_ACTION_PROBE != 0, pendingPIN == nil,
       cancelledTicket != ticket || activeCancelReason == nil {
      pendingPIN = pin
      if let candidate { candidatePIN = candidate }
    } else {
      pin.erase()
      candidate?.erase()
    }
  }

  private func cancelReason(for ticket: UInt64) -> UInt32? {
    stateLock.lock()
    defer { stateLock.unlock() }
    return cancelledTicket == ticket ? activeCancelReason : nil
  }


  // MARK: - Flow start and channel entry

  func beginParent(id: String, method: String, parentID: String?,
                   current: @escaping () -> Bool, cancel: @escaping (Bool, String?) -> Bool,
                   reply: @escaping Reply) -> Bool {
    precondition(Thread.isMainThread)
    guard IOSCredentialOperationOwner.validID(id) else {
      reply(IOSCredentialOperationOwner.failure(String(repeating: "0", count: 64), "invalidRequest")); return false
    }
    guard active == nil, pendingParent == nil else {
      reply(IOSCredentialOperationOwner.failure(id, "busy")); return false
    }
    guard !terminals.contains(where: { $0.0 == id }) else {
      reply(IOSCredentialOperationOwner.failure(id, "staleOperation")); return false
    }
    pendingParent = PendingParent(id: id, method: method, parentID: parentID,
                                  current: current, cancel: cancel, reply: reply)
    trackParent(id: id, revoked: false)
    return true
  }

  func completeParent(id: String, value: Any?, cancelledChild: Bool = false) {
    precondition(Thread.isMainThread)
    guard let parent = pendingParent, parent.id == id else { return }
    let payload = value as? [String: Any]
    let purposeError = payload.flatMap { dict -> String? in
      guard dict["phase"] as? String == "error",
            let result = dict["result"] as? [String: Any] else { return nil }
      return result["code"] as? String
    }
    let terminal: [String: Any]
    if let error = value as? FlutterError {
      if error.code == "vault_cancelled" {
        terminal = IOSCredentialOperationOwner.donePayload(
          id, outcome: "cancelled", selectionSession: nil, value: nil, retired: false)
      } else {
        terminal = IOSCredentialOperationOwner.failure(
          id, IOSCredentialOperationOwner.failureCode(error.code))
      }
    } else if let purposeError, payload?["kind"] as? String == "sharedSpend",
              IOSVaultFailure.rustRefusalCauses.contains(purposeError) {
      terminal = IOSCredentialOperationOwner.donePayload(
        id, outcome: "completed", selectionSession: effects.selectedSession(),
        value: payload, retired: parent.retired)
    } else if let purposeError {
      terminal = purposeError == "cancelled"
        ? IOSCredentialOperationOwner.donePayload(
            id, outcome: "cancelled", selectionSession: nil, value: nil, retired: false)
        : IOSCredentialOperationOwner.failure(
            id, IOSCredentialOperationOwner.failureCode("vault_" + purposeError))
    } else {
      let cancelled = cancelledChild || parent.revoked || payload?["status"] as? String == "cancelled"
      terminal = IOSCredentialOperationOwner.donePayload(
        id, outcome: cancelled ? "cancelled" : "completed",
        selectionSession: cancelled ? nil : effects.selectedSession(),
        value: payload, retired: !cancelled && parent.retired)
    }
    let sendRaw = !parent.admitted && !parent.terminalStartReplyRequired &&
      (value is FlutterError || purposeError != nil)
    let expiredNotice = payload?["kind"] as? String == "sharedSpend" && purposeError == "expired"
    if let flow = active, flow.id == id {
      // Wait until the active Rust credential flow finishes cancelling and
      // ends its work ticket before replying to Flutter (so a follow-up
      // continueSetupFlow never races active != nil as busy).
      parent.deferredDelivery = (terminal, sendRaw ? value : nil, expiredNotice)
      cancel(ticket: flow.ticket, reason: VAULT_CREDENTIAL_REASON_USER)
      return
    }
    pendingParent = nil
    trackParent(id: nil, revoked: false)
    deliverParentTerminal(parent, terminal, rawStartReply: sendRaw ? value : nil,
                          expiredNotice: expiredNotice)
  }

  private func deliverParentTerminal(_ parent: PendingParent, _ rawTerminal: [String: Any],
                                     rawStartReply: Any? = nil, expiredNotice: Bool = false) {
    let terminal = FlutterStandardMethodCodec.sharedInstance()
      .encodeSuccessEnvelope(rawTerminal).count <= IOSCredentialWirePacket.maximumBytes
      ? rawTerminal : IOSCredentialOperationOwner.failure(parent.id, "unavailable")
    terminals.append((parent.id, terminal))
    if terminals.count > 8 { terminals.removeFirst() }
    let reply = parent.reply
    parent.reply = nil
    let waiters = parent.revocationWaiters
    parent.revocationWaiters.removeAll()
    if reply == nil && !parent.revocationNotified &&
      (expiredNotice || terminal["next"] as? String == "failed" || parent.revoked) {
      parent.revocationNotified = true
      effects.sendRevoked(parent.id, expiredNotice ? "expired" : "user")
    }
    reply?(rawStartReply ?? terminal)
    waiters.forEach { $0(terminal) }
  }

  /// Shared protected-slot work registration while an S6d reveal is active.
  /// Its credential child must reuse this exact ticket so Rust's
  /// `slot_busy_except(ticket)` permits the paired proof.
  private var activeSlotWork: IOSPrivateWorkRegistration?

  func setActiveSlotWork(_ work: IOSPrivateWorkRegistration?) {
    precondition(Thread.isMainThread)
    activeSlotWork = work
  }

  func beginReauthorization(
    kind: UInt32,
    parent: UInt64,
    method: IOSWalletCredentialMethod,
    intent: Data,
    session: Data,
    expectedSigningPolicy: UInt32,
    facts: UInt32,
    verificationOnly: Bool,
    completion: @escaping (Result<Data, IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard let parentOp = pendingParent, let reply = parentOp.reply, parentOp.current(),
          active == nil else {
      completion(.failure(active != nil ? .busy : .cancelled)); return
    }
    parentOp.reply = nil
    parentOp.admitted = true
    let rustMethod = method == .password ? VAULT_CREDENTIAL_METHOD_PASSWORD : VAULT_CREDENTIAL_METHOD_PIN
    let sharedWork = (kind == VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL ||
      kind == VAULT_CREDENTIAL_KIND_NETWORK_SWITCH) ? activeSlotWork : nil
    begin(id: parentOp.id, kind: kind, purpose: VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
          parent: parent, method: rustMethod, intent: intent, session: session,
          expectedSigningPolicy: expectedSigningPolicy, requestId: nil,
          verificationOnly: verificationOnly, ownsStorage: false, facts: facts,
          existingWork: sharedWork,
          parentCompletion: completion, reply: reply)
  }

  func beginSetup(
    parent: UInt64,
    method: IOSWalletCredentialMethod,
    facts: UInt32,
    completion: @escaping (Result<Data, IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard let parentOp = pendingParent, let reply = parentOp.reply, parentOp.current(),
          active == nil else {
      completion(.failure(active != nil ? .busy : .cancelled)); return
    }
    parentOp.reply = nil
    parentOp.admitted = true
    let rustMethod = method == .password ? VAULT_CREDENTIAL_METHOD_PASSWORD : VAULT_CREDENTIAL_METHOD_PIN
    begin(id: parentOp.id, kind: VAULT_CREDENTIAL_KIND_SETUP, purpose: VAULT_CREDENTIAL_PURPOSE_SET,
          parent: parent, method: rustMethod, intent: nil, session: nil,
          expectedSigningPolicy: 0, requestId: nil,
          verificationOnly: false, ownsStorage: false, facts: facts,
          parentCompletion: completion, reply: reply)
  }

  func beginUnlock(id: String, facts: UInt32, reply: @escaping Reply) {
    begin(id: id, kind: VAULT_CREDENTIAL_KIND_UNLOCK, purpose: VAULT_CREDENTIAL_PURPOSE_UNLOCK,
          method: VAULT_CREDENTIAL_METHOD_PIN, requestId: nil, facts: facts, reply: reply)
  }

  func beginDelete(id: String, requestId: String, method: IOSWalletCredentialMethod,
                   facts: UInt32, reply: @escaping Reply) {
    let rustMethod = method == .password ? VAULT_CREDENTIAL_METHOD_PASSWORD : VAULT_CREDENTIAL_METHOD_PIN
    begin(id: id, kind: VAULT_CREDENTIAL_KIND_DELETE, purpose: VAULT_CREDENTIAL_PURPOSE_DELETE,
          method: rustMethod, requestId: requestId, facts: facts, reply: reply)
  }

  func beginPasscodeChange(id: String, requestId: String, method: IOSWalletCredentialMethod,
                           facts: UInt32, observe: (() -> ([String: Any]) -> Void)? = nil,
                           reply: @escaping Reply) {
    let rustMethod = method == .password ? VAULT_CREDENTIAL_METHOD_PASSWORD : VAULT_CREDENTIAL_METHOD_PIN
    begin(id: id, kind: VAULT_CREDENTIAL_KIND_CHANGE, purpose: VAULT_CREDENTIAL_PURPOSE_CURRENT,
          method: rustMethod, requestId: requestId, facts: facts, observe: observe, reply: reply)
  }

  func cancelPasscodeChange(requestId: String, reply: @escaping Reply) {
    precondition(Thread.isMainThread)
    guard let flow = active, flow.kind == VAULT_CREDENTIAL_KIND_CHANGE, flow.requestId == requestId else {
      reply(["version": 1, "id": requestId, "status": "cancelled"])
      return
    }
    flow.revocationWaiters.append { value in
      guard let payload = value as? [String: Any] else { reply(value); return }
      if let result = payload["result"] as? [String: Any],
         let inner = result["value"] as? [String: Any] {
        reply(inner)
      } else if let result = payload["result"] as? [String: Any],
                result["outcome"] as? String == "cancelled" {
        reply(["version": 1, "id": requestId, "status": "cancelled"])
      } else if let code = payload["code"] as? String {
        reply(NativeBridge.flutterError(code: Self.channelErrorCode(code),
                                        message: "Passcode change did not complete."))
      } else {
        reply(["version": 1, "id": requestId, "status": "cancelled"])
      }
    }
    cancel(ticket: flow.ticket, reason: VAULT_CREDENTIAL_REASON_USER)
  }

  /// Bounded authorized read for completed selected-wallet re-authorization (kinds 4..=7).
  func authorizedRead(
    ticket: UInt64,
    root: UnsafeBufferPointer<UInt8>,
    intent: UnsafeBufferPointer<UInt8>
  ) -> (status: UInt32, record: IOSWalletBytes?) {
    let work = vault_credential_authorized_read(
      ticket, root.baseAddress, root.count, intent.baseAddress, intent.count, nowMs())
    defer { vault_mobile_free(work.bytes) }
    guard work.status == 0, work.bytes.len > 0, let data = work.bytes.data else {
      return (work.status, nil)
    }
    let copy = IOSWalletBytes(count: work.bytes.len)
    copy.pointer.update(from: data, count: work.bytes.len)
    return (0, copy)
  }

  private func begin(id: String, kind: UInt32, purpose: UInt32, parent: UInt64 = 0,
                     method: UInt32, intent: Data? = nil, session: Data? = nil,
                     expectedSigningPolicy: UInt32 = 0, requestId: String?,
                     verificationOnly: Bool = false, ownsStorage: Bool = true,
                     facts: UInt32, existingWork: IOSPrivateWorkRegistration? = nil,
                     parentCompletion: ((Result<Data, IOSVaultFailure>) -> Void)? = nil,
                     observe: (() -> ([String: Any]) -> Void)? = nil,
                     reply: @escaping Reply) {
    precondition(Thread.isMainThread)
    func failStart(_ code: String, _ outcome: UInt32 = VAULT_CREDENTIAL_OUTCOME_UNAVAILABLE) {
      if let parentCompletion {
        if pendingParent?.id == id { pendingParent = nil; trackParent(id: nil, revoked: false) }
        reply(IOSCredentialOperationOwner.failure(id, code))
        parentCompletion(.failure(Self.vaultFailure(outcome)))
      } else {
        reply(IOSCredentialOperationOwner.failure(id, code))
      }
    }
    guard IOSCredentialOperationOwner.validID(id) else {
      reply(IOSCredentialOperationOwner.failure(String(repeating: "0", count: 64), "invalidRequest"))
      parentCompletion?(.failure(.invalidInput)); return
    }
    guard active == nil else { failStart("busy", VAULT_CREDENTIAL_OUTCOME_BUSY); return }
    guard !terminals.contains(where: { $0.0 == id }) else {
      failStart("staleOperation", VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION); return
    }
    guard let clockData = try? effects.clock(), clockData.count == 24 else {
      failStart("unavailable"); return
    }
    var beganTicket: UInt64 = 0
    let work: IOSPrivateWorkRegistration
    let ownsWork: Bool
    if let existingWork {
      work = existingWork
      ownsWork = false
    } else {
      guard let started = workEffects.begin(VAULT_WORK_CREDENTIAL, retire: { [weak self] reason in
        guard let self, beganTicket != 0 else { return }
        self.cancel(ticket: beganTicket, reason: Self.retirementReason(reason))
      }) else {
        failStart("busy", VAULT_CREDENTIAL_OUTCOME_BUSY); return
      }
      work = started
      ownsWork = true
    }
    let ticket = work.ticket
    beganTicket = ticket
    let result = clockData.withUnsafeBytes { clockRaw -> VaultLifecycleResult in
      let clockBuf = clockRaw.bindMemory(to: UInt8.self)
      func callWithIntent(_ intentPtr: UnsafePointer<UInt8>?, _ intentLen: Int) -> VaultLifecycleResult {
        if let session, !session.isEmpty {
          return session.withUnsafeBytes { sessRaw in
            let sessBuf = sessRaw.bindMemory(to: UInt8.self)
            return vault_credential_begin(
              ticket, kind, purpose, parent, method, intentPtr, intentLen,
              sessBuf.baseAddress, sessBuf.count, nowMs(), facts,
              expectedSigningPolicy, clockBuf.baseAddress, clockBuf.count
            )
          }
        }
        return vault_credential_begin(
          ticket, kind, purpose, parent, method, intentPtr, intentLen,
          nil, 0, nowMs(), facts, expectedSigningPolicy, clockBuf.baseAddress, clockBuf.count
        )
      }
      if let intent, !intent.isEmpty {
        return intent.withUnsafeBytes { intentRaw in
          let intentBuf = intentRaw.bindMemory(to: UInt8.self)
          return callWithIntent(intentBuf.baseAddress, intentBuf.count)
        }
      }
      return callWithIntent(nil, 0)
    }
    guard result.status == 0, result.reply == VAULT_CREDENTIAL_OUTCOME_NONE else {
      let invalid = result.isInvalidRequest(VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST)
      let confirmed = invalid || (result.status == 0 && !relay.outcomes.failed(result.reply))
      if !confirmed { storageGate.block() }
      if ownsWork { work.end(confirmed: confirmed) }
      let outcome = invalid ? result.reply : result.ownerReply(storage: relay.outcomes.storage)
      failStart(confirmed ? Self.outcomeWireCode(outcome) : "cleanupUncertain", outcome); return
    }
    let storageOwner: IOSVaultStorageGate.Owner?
    let storageUse: IOSVaultStorageGate.Use?
    if ownsStorage {
      do {
        let reserved = try storageGate.reserveOwner()
        do { storageUse = try reserved.acquireUse() } catch { reserved.close(); throw error }
        storageOwner = reserved
      } catch {
        let failure = (error as? IOSVaultFailure) ?? .busy
        let code = failure == .busy ? "busy"
          : (storageGate.hasCleanupFault ? "cleanupUncertain" : "unavailable")
        let outcome = failure == .busy ? VAULT_CREDENTIAL_OUTCOME_BUSY
          : (storageGate.hasCleanupFault ? VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN
            : VAULT_CREDENTIAL_OUTCOME_UNAVAILABLE)
        worker.async {
          let cancelled = vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, self.nowMs())
          let snap = self.readSnapshot(ticket)
          let ack = RustOwnerRelay.canRetireCredential(snap, ticket: ticket)
            ? vault_credential_ack_action(ticket, snap.revision, self.nowMs()) : nil
          DispatchQueue.main.async {
            let clean = self.relay.apply(cancelled, block: self.storageGate.block, publish: self.applyResultOnMain)
            let acknowledged = ack.map {
              self.relay.apply($0, block: self.storageGate.block, publish: self.applyResultOnMain)
            } ?? false
            let confirmed = clean && acknowledged && !self.relay.outcomes.failed(snap.outcome)
            if !confirmed { self.storageGate.block() }
            let ended = !ownsWork || work.end(confirmed: confirmed)
            if !ended { self.storageGate.block() }
            if confirmed && ended { failStart(code, outcome) }
            else { failStart("cleanupUncertain", VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN) }
          }
        }
        return
      }
      storageOwner?.privateWork = work
    } else {
      storageOwner = nil; storageUse = nil
    }
    stateLock.lock(); cancelledTicket = 0; activeCancelReason = nil; stateLock.unlock()
    setPendingPIN(nil)
    setCandidatePIN(nil)
    relay.clearRetry()
    active = ActiveFlow(
      id: id, ticket: ticket, kind: kind, requestId: requestId,
      verificationOnly: verificationOnly, work: work, ownsWork: ownsWork,
      storageOwner: storageOwner, storageUse: storageUse,
      parentCompletion: parentCompletion, pendingReply: reply
    )
    active?.observeTerminal = observe?()
    applyResultOnMain(result)
  }

  func cancelDelete(requestId: String, reply: @escaping Reply) {
    precondition(Thread.isMainThread)
    guard let flow = active, flow.kind == VAULT_CREDENTIAL_KIND_DELETE, flow.requestId == requestId else {
      reply(["version": 1, "id": requestId, "status": "absent"])
      return
    }
    flow.revocationWaiters.append { value in
      guard let payload = value as? [String: Any] else { reply(value); return }
      if let result = payload["result"] as? [String: Any],
         let inner = result["value"] as? [String: Any] {
        reply(inner["status"] as? String == "refused"
              ? ["version": 1, "id": requestId, "status": "cancelled"] : inner)
      } else if let result = payload["result"] as? [String: Any],
                result["outcome"] as? String == "cancelled" {
        reply(["version": 1, "id": requestId, "status": "cancelled"])
      } else if let code = payload["code"] as? String {
        reply(NativeBridge.flutterError(code: Self.channelErrorCode(code),
                                        message: "The selected wallet was not removed."))
      } else {
        reply(NativeBridge.flutterError(code: "vault_unavailable",
                                        message: "The selected wallet was not removed."))
      }
    }
    cancel(ticket: flow.ticket, reason: VAULT_CREDENTIAL_REASON_USER)
  }

  private static func channelErrorCode(_ code: String) -> String {
    switch code {
    case "invalidRequest": return "invalid_argument"
    case "busy": return "vault_busy"
    case "inactive": return "vault_inactive"
    case "expired": return "vault_expired"
    case "denied": return "vault_denied"
    case "cleanupUncertain": return "vault_storage"
    case "custodyMissing": return "vault_custody_missing"
    case "custodyCorrupt": return "vault_custody_corrupt"
    default: return "vault_unavailable"
    }
  }

  func handleChannel(
    _ method: String,
    fields: [String: IOSCredentialWirePacket.Value],
    packet: IOSCredentialWirePacket,
    reply: @escaping Reply
  ) {
    precondition(Thread.isMainThread)
    let id = packet.string(fields["operation"], maximum: 64) ?? String(repeating: "0", count: 64)
    guard case .integer(1)? = fields["version"], IOSCredentialOperationOwner.validID(id) else {
      reply(IOSCredentialOperationOwner.failure(id, "invalidRequest")); return
    }
    if method == "revoke" {
      guard Set(fields.keys) == ["version", "operation"] else {
        reply(IOSCredentialOperationOwner.failure(id, "invalidRequest")); return
      }
      if let terminal = terminals.first(where: { $0.0 == id })?.1 { reply(terminal); return }
      if active == nil, let parent = pendingParent, parent.id == id {
        parent.revocationWaiters.append(reply)
        guard !parent.revoked, parent.deferredDelivery == nil else { return }
        parent.revoked = true
        trackParent(id: id, revoked: true)
        _ = parent.cancel(true, nil)
        return
      }
      guard let flow = active, flow.id == id else {
        reply(IOSCredentialOperationOwner.donePayload(id, outcome: "absent", selectionSession: nil, value: nil, retired: false))
        return
      }
      flow.revocationWaiters.append(reply)
      if let parent = pendingParent, parent.id == id, parent.deferredDelivery != nil {
        return
      }
      if flow.kind == VAULT_CREDENTIAL_KIND_SETUP, let parent = pendingParent, parent.id == id,
         parent.cancel(true, nil) {
        cancel(ticket: flow.ticket, reason: VAULT_CREDENTIAL_REASON_USER)
        return
      }
      cancel(ticket: flow.ticket, reason: VAULT_CREDENTIAL_REASON_USER)
      return
    }
    guard let flow = active, flow.id == id, !flow.settling, cancelReason(for: flow.ticket) == nil else {
      reply(IOSCredentialOperationOwner.failure(id, "staleOperation")); return
    }
    if method == "changeBack" {
      guard Set(fields.keys) == ["version", "operation"], Self.canChangeBack(
              kind: flow.kind, purpose: flow.lastPromptPurpose, pending: flow.pendingReply != nil),
            effects.safe() else {
        reply(IOSCredentialOperationOwner.failure(id, "invalidRequest")); return
      }
      setPendingPIN(nil)
      setCandidatePIN(nil)
      flow.pendingReply = reply
      applyResultOnMain(vault_credential_prompt_done(flow.ticket, VAULT_CREDENTIAL_PROMPT_DONE_BACK, nowMs()))
      return
    }
    if method == "retryBiometric" || flow.biometricRetry {
      guard flow.pendingReply == nil else {
        reply(IOSCredentialOperationOwner.failure(id, "busy")); return
      }
      guard method == "retryBiometric", flow.biometricRetry else {
        reply(IOSCredentialOperationOwner.failure(id, "invalidRequest")); return
      }
      flow.pendingReply = reply
      guard effects.safe() else { flow.resumePrompt = true; return }
      flow.biometricRetry = false
      guard let result = IOSBiometricRetry.submit(fields, packet: packet, perform: {
        vault_credential_submit(flow.ticket, $0, 32, nowMs())
      }), result.status == 0, result.reply == VAULT_CREDENTIAL_OUTCOME_NONE else {
        cancel(ticket: flow.ticket, reason: VAULT_CREDENTIAL_REASON_USER); return
      }
      applyResultOnMain(result)
      return
    }
    let isSetup = flow.kind == VAULT_CREDENTIAL_KIND_SETUP
    let isChange = flow.kind == VAULT_CREDENTIAL_KIND_CHANGE
    let isCommitPhase = isSetup || (isChange && (
      flow.lastPromptPurpose == VAULT_CREDENTIAL_PURPOSE_SET ||
      flow.lastPromptPurpose == VAULT_CREDENTIAL_PURPOSE_CONFIRM
    ))
    guard method == (isCommitPhase ? "commit" : "verify"),
          Set(fields.keys) == ["version", "operation", "token", "method", "primary", "confirmation"] else {
      reply(IOSCredentialOperationOwner.failure(id, "invalidRequest")); return
    }
    guard flow.pendingReply == nil else {
      reply(IOSCredentialOperationOwner.failure(id, "busy")); return
    }
    guard let methodName = packet.string(fields["method"], maximum: 8),
          methodName == "pin" || methodName == "password" else {
      flow.pendingReply = reply
      cancel(ticket: flow.ticket, reason: VAULT_CREDENTIAL_REASON_USER)
      return
    }
    let tokenBytes = IOSWalletBytes(count: 32)
    defer { tokenBytes.erase() }
    let tokenOK = packet.withInput(fields["token"]) { bytes -> Bool? in
      guard bytes.count == 32, let base = bytes.baseAddress else { return false }
      tokenBytes.pointer.update(from: base, count: 32)
      return true
    } == true
    guard tokenOK else {
      flow.pendingReply = reply
      cancel(ticket: flow.ticket, reason: VAULT_CREDENTIAL_REASON_USER)
      return
    }
    let credentialMethod: IOSWalletCredentialMethod = methodName == "pin" ? .pin : .password
    let newPassword = isCommitPhase && credentialMethod == .password &&
      flow.lastPromptPurpose == VAULT_CREDENTIAL_PURPOSE_SET
    let newPinFirst = isCommitPhase && credentialMethod == .pin &&
      flow.lastPromptPurpose == VAULT_CREDENTIAL_PURPOSE_SET
    if newPassword {
      if case .null? = fields["confirmation"] {
        flow.pendingReply = reply
        cancel(ticket: flow.ticket, reason: VAULT_CREDENTIAL_REASON_USER)
        return
      }
    } else if case .null? = fields["confirmation"] {
      // ok
    } else {
      flow.pendingReply = reply
      cancel(ticket: flow.ticket, reason: VAULT_CREDENTIAL_REASON_USER)
      return
    }
    guard let ownedPIN = packet.withInput(fields["primary"], {
      IOSWalletPIN.adoptingASCII($0, method: credentialMethod)
    }) else {
      flow.pendingReply = reply
      cancel(ticket: flow.ticket, reason: VAULT_CREDENTIAL_REASON_USER)
      return
    }
    let ownedCandidate: IOSWalletPIN?
    if newPassword {
      guard let adopted = packet.withInput(fields["confirmation"], {
        IOSWalletPIN.adoptingASCII($0, method: credentialMethod)
      }) else {
        ownedPIN.erase()
        flow.pendingReply = reply
        cancel(ticket: flow.ticket, reason: VAULT_CREDENTIAL_REASON_USER)
        return
      }
      if isChange {
        defer { adopted.erase() }
        guard ownedPIN.matches(adopted) else {
          ownedPIN.erase()
          flow.pendingReply = reply
          cancel(ticket: flow.ticket, reason: VAULT_CREDENTIAL_REASON_USER); return
        }
        ownedCandidate = nil
      } else { ownedCandidate = adopted }
    } else { ownedCandidate = nil }
    // Keep the reply when temporarily inactive so resume re-issues a fresh prompt.
    guard effects.safe() else {
      ownedPIN.erase(); ownedCandidate?.erase()
      flow.pendingReply = reply
      flow.resumePrompt = true
      return
    }
    if newPinFirst {
      setCandidatePIN(ownedPIN)
      setPendingPIN(nil)
    } else {
      #if DEBUG
      testLastObservedPIN = ownedPIN
      #endif
      setPendingPIN(ownedPIN)
      if let ownedCandidate { setCandidatePIN(ownedCandidate) }
    }
    flow.pendingReply = reply
    let result = vault_credential_submit(flow.ticket, tokenBytes.pointer, 32, nowMs())
    if result.status != 0 || result.reply != VAULT_CREDENTIAL_OUTCOME_NONE {
      setPendingPIN(nil)
      if newPinFirst || ownedCandidate != nil { setCandidatePIN(nil) }
      cancel(ticket: flow.ticket, reason: VAULT_CREDENTIAL_REASON_USER)
      return
    }
    applyResultOnMain(result)
  }

  func cancel(reason: UInt32) {
    precondition(Thread.isMainThread)
    if let flow = active {
      if pendingParent?.id == flow.id {
        pendingParent?.revoked = true
        trackParent(id: flow.id, revoked: true)
      }
      cancel(ticket: flow.ticket, reason: reason)
    } else if let parent = pendingParent {
      parent.revoked = true
      trackParent(id: parent.id, revoked: true)
      if !parent.revocationNotified {
        parent.revocationNotified = true
        effects.sendRevoked(parent.id, Self.revocationReason(reason))
      }
      _ = parent.cancel(false, Self.revocationReason(reason))
    }
  }

  private func cancel(ticket: UInt64, reason: UInt32) {
    precondition(Thread.isMainThread)
    guard let flow = active, flow.ticket == ticket else { return }
    if let flow = active, flow.ticket == ticket, pendingParent?.id == flow.id {
      pendingParent?.revoked = true
      trackParent(id: flow.id, revoked: true)
    }
    markCancelled(ticket: ticket, reason: reason)
    let sendReason = cancelReason(for: ticket) ?? reason
    setPendingPIN(nil)
    setCandidatePIN(nil)
    relay.clearRetry()
    if flow.pendingReply == nil && !flow.revocationNotified && !flow.settling {
      flow.revocationNotified = true
      effects.sendRevoked(flow.id, Self.revocationReason(sendReason))
    }
    let nowMs = self.nowMs
    worker.async { [weak self] in
      let result = vault_credential_cancel(ticket, sendReason, nowMs())
      self?.applyResult(result)
    }
  }

  func resume() {
    precondition(Thread.isMainThread)
    guard let flow = active, effects.safe() else { return }
    if flow.resumePrompt {
      flow.resumePrompt = false
      publishPrompt(flow, revision: flow.dispatchedRevision)
      return
    }
    if flow.deferredPromptRevision != nil {
      flow.deferredPromptRevision = nil
      sync()
    }
  }

  // MARK: - Rust snapshot driver

  func sync() {
    relay.drive(
      active: { active }, read: readSnapshot, releasePending: VAULT_CREDENTIAL_FLAG_RELEASE_PENDING,
      schedule: schedule, wake: { [weak self] in self?.effects.wake(); self?.sync() },
      clear: { setPendingPIN(nil) },
      missing: { flow, fault in
        markCancelled(ticket: flow.ticket, reason: VAULT_CREDENTIAL_REASON_SELECTION_REPLACED)
        finishOnWorker(flow, outcome: fault, revision: 0)
      },
      terminal: { flow, snap in
        if !Self.isCompleted(snap.outcome) {
          markCancelled(
            ticket: flow.ticket,
            reason: snap.outcome == VAULT_CREDENTIAL_OUTCOME_EXPIRED
              ? VAULT_CREDENTIAL_REASON_EXPIRED : VAULT_CREDENTIAL_REASON_USER
          )
        }
        finishOnWorker(flow, outcome: snap.outcome, revision: snap.revision)
      },
      ready: { flow, snap in
        // Admission can dirty this same revision asynchronously. Only resume may retry it.
        if flow.deferredPromptRevision == snap.revision { return false }
        if Self.mustDefer(snap.action, safe: effects.safe) {
          flow.deferredPromptRevision = snap.revision
          return false
        }
        flow.deferredPromptRevision = nil
        return true
      }
    ) { flow, snap in
      for bit in Self.actionOrder where (snap.action & bit) != 0 {
        runAction(flow, snap: snap, bit: bit)
      }
    }
  }

  private func reportWorkDone(ticket: UInt64, work: UInt32, status: UInt32, revision: UInt32,
                              bytes: UnsafeBufferPointer<UInt8>? = nil) {
    applyResult(vault_credential_work_done(
      ticket, work, status, revision, bytes?.baseAddress, bytes?.count ?? 0, nowMs()
    ))
  }

  private func runAction(_ flow: ActiveFlow, snap: VaultCredentialSnapshot, bit: UInt32) {
    let ticket = snap.ticket
    let revision = snap.revision
    switch bit {
    case VAULT_CREDENTIAL_ACTION_PROMPT:
      setPendingPIN(nil)
      publishPrompt(flow, revision: revision)
    case VAULT_CREDENTIAL_ACTION_ROOT_READ:
      // Keep pendingPIN across ROOT_READ so PROBE can take it.
      let isSetup = flow.kind == VAULT_CREDENTIAL_KIND_SETUP
      let isUnlock = flow.kind == VAULT_CREDENTIAL_KIND_UNLOCK
      worker.async { [weak self] in
        guard let self else { return }
        RustOwnerRelay.withRoot(self.effects.readRoot, prepare: {
          if isSetup {
            guard self.cancelReason(for: ticket) == nil else { throw IOSVaultFailure.cancelled }
            try self.effects.prepareSetupStore()
          }
        }, report: { root in
          self.reportWorkDone(ticket: ticket, work: VAULT_CREDENTIAL_WORK_ROOT_READ,
                              status: VAULT_CREDENTIAL_WORK_RESULT_OK, revision: revision, bytes: root)
        }, failed: { error in
          if isUnlock && error is IOSWalletRootStore.AccessDenied {
            // No root was returned. Cancel without acknowledging storage work.
            DispatchQueue.main.async {
              guard let active = self.active, active.ticket == ticket else { return }
              active.rootAccessDenied = true
              self.cancel(ticket: ticket, reason: VAULT_CREDENTIAL_REASON_USER)
            }
          } else {
            let failure = (error as? IOSVaultFailure)
              ?? (error as? IOSWalletRootObservationError)?.failure
              ?? (error is IOSWalletRootStore.AccessDenied ? .custodyCorrupt : nil)
            let status: UInt32
            switch failure {
            case .custodyCorrupt?, .corrupt?:
              status = VAULT_CREDENTIAL_WORK_RESULT_UNREADABLE
            case .custodyMissing?, .missing?:
              status = VAULT_CREDENTIAL_WORK_RESULT_LOST
            default:
              status = VAULT_CREDENTIAL_WORK_RESULT_FAILED
            }
            self.reportWorkDone(ticket: ticket, work: VAULT_CREDENTIAL_WORK_ROOT_READ,
                                status: status, revision: revision)
          }
        })
      }
    case VAULT_CREDENTIAL_ACTION_PROBE:
      // Take sole ownership so main cannot erase the buffer while Rust reads it.
      let needsCandidate = flow.kind == VAULT_CREDENTIAL_KIND_SETUP ||
        (flow.kind == VAULT_CREDENTIAL_KIND_CHANGE && flow.lastPromptPurpose == VAULT_CREDENTIAL_PURPOSE_CONFIRM)
      worker.async { [weak self] in
        guard let self else { return }
        guard let pin = self.takePendingPIN(), pin.isComplete else {
          self.setCandidatePIN(nil)
          self.applyResult(vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, self.nowMs()))
          return
        }
        let candidate = needsCandidate ? self.takeCandidatePIN() : nil
        if needsCandidate, candidate == nil {
          pin.erase()
          self.applyResult(vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, self.nowMs()))
          return
        }
        #if DEBUG
        self.testBeforeProbeCall?(pin)
        #endif
        #if DEBUG
        if self.testRetryProbe?() == true {
          self.finishProbe(ticket: ticket, pin: pin, candidate: candidate, after: self.readSnapshot(ticket))
          self.stateLock.lock()
          let restored = self.pendingPIN
          self.stateLock.unlock()
          self.testProbeRestored?(restored)
          return
        }
        #endif
        let result = pin.withBytes { bytes in
          if let candidate {
            return candidate.withBytes { candBytes in
              vault_credential_probe(ticket, bytes.baseAddress, bytes.count,
                                     candBytes.baseAddress, candBytes.count, self.nowMs())
            }
          }
          return vault_credential_probe(ticket, bytes.baseAddress, bytes.count, nil, 0, self.nowMs())
        }
        self.finishProbe(ticket: ticket, pin: pin, candidate: candidate, after: self.readSnapshot(ticket))
        self.applyResult(result)
      }
    case VAULT_CREDENTIAL_ACTION_POLICY_READ:
      worker.async { [weak self] in
        guard let self else { return }
        let work = vault_credential_work(ticket)
        defer { vault_mobile_free(work.bytes) }
        guard work.status == 0, work.work == VAULT_CREDENTIAL_WORK_POLICY_READ,
              work.revision == revision, work.bytes.len == 17, let pointer = work.bytes.data,
              let identity = try? IOSWalletCredentialIdentity(UnsafeBufferPointer(start: pointer, count: 17)) else {
          self.reportWorkDone(ticket: ticket, work: VAULT_CREDENTIAL_WORK_POLICY_READ,
                              status: VAULT_CREDENTIAL_WORK_RESULT_FAILED, revision: revision)
          return
        }
        DispatchQueue.main.async { [weak flow] in flow?.probeIdentity = identity }
        do {
          let (enrolled, policy) = try self.effects.readPolicy(identity)
          let payload: [UInt8] = [enrolled ? 1 : 0, UInt8(policy)]
          payload.withUnsafeBufferPointer { buf in
            self.reportWorkDone(ticket: ticket, work: VAULT_CREDENTIAL_WORK_POLICY_READ,
                                status: VAULT_CREDENTIAL_WORK_RESULT_OK, revision: revision, bytes: buf)
          }
        } catch {
          self.reportWorkDone(ticket: ticket, work: VAULT_CREDENTIAL_WORK_POLICY_READ,
                              status: VAULT_CREDENTIAL_WORK_RESULT_FAILED, revision: revision)
        }
      }
    case VAULT_CREDENTIAL_ACTION_BIOMETRIC:
      guard effects.safe() else {
        flow.dispatchedRevision = 0
        flow.deferredPromptRevision = revision
        return
      }
      // Run LAContext off rustQueue so cancel and Lock DRAIN are never blocked.
      guard let identity = flow.probeIdentity else {
        worker.async { [weak self] in
          guard let self else { return }
          self.applyResult(vault_credential_biometric_done(
            ticket, revision, VAULT_CREDENTIAL_BIOMETRIC_STORAGE, self.nowMs()
          ))
        }
        return
      }
      let dismiss = effects.showBiometric(flow.id)
      biometricQueue.async { [weak self] in
        defer { DispatchQueue.main.async { dismiss() } }
        guard let self else { return }
        let outcome = self.effects.evaluateBiometric(identity) { [weak self] in
          self?.cancelReason(for: ticket) == nil
        }
        self.applyResult(vault_credential_biometric_done(ticket, revision, outcome, self.nowMs()))
      }
    case VAULT_CREDENTIAL_ACTION_RETIRE_BIOMETRIC, VAULT_CREDENTIAL_ACTION_REMOVE_ENROLLMENT:
      let workKind = bit == VAULT_CREDENTIAL_ACTION_REMOVE_ENROLLMENT
        ? VAULT_CREDENTIAL_WORK_ENROLLMENT_REMOVE : VAULT_CREDENTIAL_WORK_BIOMETRIC_RETIRE
      let fallbackIdentity = flow.probeIdentity
      worker.async { [weak self] in
        guard let self else { return }
        var target = fallbackIdentity
        if bit == VAULT_CREDENTIAL_ACTION_REMOVE_ENROLLMENT {
          let work = vault_credential_work(ticket)
          defer { vault_mobile_free(work.bytes) }
          if work.status == 0, work.work == VAULT_CREDENTIAL_WORK_ENROLLMENT_REMOVE,
             work.bytes.len == 17, let pointer = work.bytes.data,
             let decoded = try? IOSWalletCredentialIdentity(UnsafeBufferPointer(start: pointer, count: 17)) {
            target = decoded
          }
        }
        let ok = target.map { (try? self.effects.retireBiometric($0)) != nil } ?? false
        self.reportWorkDone(ticket: ticket, work: workKind,
                            status: ok ? VAULT_CREDENTIAL_WORK_RESULT_OK : VAULT_CREDENTIAL_WORK_RESULT_FAILED,
                            revision: revision)
      }
    case VAULT_CREDENTIAL_ACTION_STEP:
      let needsLogArea = flow.kind == VAULT_CREDENTIAL_KIND_DELETE && !flow.commitSent
      worker.async { [weak self] in
        guard let self else { return }
        if needsLogArea {
          guard self.effects.ensureSecurityLog() else {
            DispatchQueue.main.async { [weak flow] in flow?.logRefused = true }
            self.applyResult(vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, self.nowMs()))
            return
          }
          DispatchQueue.main.async { [weak flow] in flow?.commitSent = true }
        }
        self.applyResult(vault_credential_step(ticket, self.nowMs()))
      }
    case VAULT_CREDENTIAL_ACTION_CANCEL:
      markCancelled(ticket: ticket, reason: VAULT_CREDENTIAL_REASON_USER)
      setPendingPIN(nil)
      let reason = cancelReason(for: ticket) ?? VAULT_CREDENTIAL_REASON_USER
      worker.async { [weak self] in
        guard let self else { return }
        self.applyResult(vault_credential_cancel(ticket, reason, self.nowMs()))
      }
    default:
      break
    }
  }

  private func publishPrompt(_ flow: ActiveFlow, revision: UInt32) {
    let prompt = vault_credential_prompt(flow.ticket)
    flow.lastPromptPurpose = prompt.purpose
    if prompt.purpose == VAULT_CREDENTIAL_PURPOSE_SET { setCandidatePIN(nil) }
    guard let purpose = Self.purposeWire(prompt.purpose),
          let method = Self.methodWire(prompt.method),
          let feedback = feedbackWire(prompt.feedback),
          let reply = flow.pendingReply else {
      cancel(ticket: flow.ticket, reason: VAULT_CREDENTIAL_REASON_USER)
      return
    }
    let token = IOSWalletBytes(count: 32)
    defer { token.erase() }
    guard vault_credential_token(flow.ticket, token.pointer) == 0 else {
      cancel(ticket: flow.ticket, reason: VAULT_CREDENTIAL_REASON_USER)
      return
    }
    flow.biometricRetry = IOSBiometricRetry.feedback(prompt.feedback) != nil
    flow.pendingReply = nil
    reply([
      "version": 1, "operation": flow.id, "next": "needCredential",
      "purpose": purpose, "method": method,
      "remainingDelayMs": Int(min(prompt.delay_ms, 3_600_000)),
      "feedback": feedback,
      "token": FlutterStandardTypedData(bytes: token.transportCopy()),
    ])
    applyResultOnMain(vault_credential_ack_action(flow.ticket, revision, nowMs()))
  }

  // MARK: - Terminal settlement

  private func finishOnWorker(_ flow: ActiveFlow, outcome: UInt32, revision: UInt32) {
    guard !flow.settling else { return }
    flow.settling = true
    let ticket = flow.ticket
    let kind = flow.kind
    let verificationOnly = flow.verificationOnly
    let handoffGrant = flow.parentCompletion != nil
    let changed = kind == VAULT_CREDENTIAL_KIND_CHANGE &&
      (outcome == VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED || outcome == VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED_RETIRED)
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    if changed && CoverageDevice.interruptChange {
      markCancelled(ticket: ticket, reason: VAULT_CREDENTIAL_REASON_LOCK)
    }
    #endif
    let wasCancelled = changed ? nil : cancelReason(for: ticket)
    worker.async { [weak self] in
      guard let self else { return }
      var cleanupUncertain = outcome == VAULT_CREDENTIAL_OUTCOME_STORAGE || outcome == VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN
      var handedGrant = Data()
      var postDeleteInventory: IOSAppPrivacyCover.Inventory = .deferred
      if Self.isCompleted(outcome) {
        if kind == VAULT_CREDENTIAL_KIND_DELETE {
          postDeleteInventory = self.effects.observePostDeleteInventory()
        }
        if handoffGrant && wasCancelled == nil {
          if !verificationOnly {
            let grant = IOSWalletBytes(count: 32)
            defer { grant.erase() }
            if vault_credential_take_grant(ticket, grant.pointer, self.nowMs()) == 0 {
              let data = grant.transportCopy()
              if data.count == 32, data.contains(where: { $0 != 0 }) {
                handedGrant = data
              }
            }
          }
        } else {
          if !verificationOnly {
            let grant = IOSWalletBytes(count: 32)
            defer { grant.erase() }
            if vault_credential_take_grant(ticket, grant.pointer, self.nowMs()) == 0 {
              _ = try? IOSWalletNative.cancel(token: grant.erasingData())
            }
          }
          if kind == VAULT_CREDENTIAL_KIND_UNLOCK && wasCancelled != nil {
            do { try self.effects.lockAfterCancelledUnlock() }
            catch { cleanupUncertain = true }
          }
        }
      }
      DispatchQueue.main.async {
        self.finalizeOnMain(flow, outcome: outcome, revision: revision,
                            wasCancelled: wasCancelled, cleanupUncertain: cleanupUncertain,
                            handedGrant: handedGrant, postDeleteInventory: postDeleteInventory)
      }
    }
  }

  private func finalizeOnMain(_ flow: ActiveFlow, outcome: UInt32, revision: UInt32,
                              wasCancelled: UInt32?, cleanupUncertain: Bool,
                              handedGrant: Data = Data(),
                              postDeleteInventory: IOSAppPrivacyCover.Inventory = .deferred) {
    guard active === flow else { return }
    setPendingPIN(nil)
    setCandidatePIN(nil)
    var confirmed = relay.retire(outcome, revision: revision, uncertain: cleanupUncertain, gate: storageGate,
      ack: { vault_credential_ack_action(flow.ticket, revision, nowMs()) },
      apply: effects.applyResult)
    if confirmed, flow.parentCompletion == nil,
       outcome == VAULT_CREDENTIAL_OUTCOME_CUSTODY_CORRUPT || outcome == VAULT_CREDENTIAL_OUTCOME_CUSTODY_MISSING,
       !effects.invalidateViewing() {
      storageGate.block()
      confirmed = false
    }
    flow.storageUse?.close()
    flow.storageOwner?.close()
    let workSettled = flow.ownsWork ? flow.work.end(confirmed: confirmed) : true
    let finalConfirmed = confirmed && workSettled

    if let parentCompletion = flow.parentCompletion {
      if let parent = pendingParent, parent.id == flow.id,
         let (deferredTerminal, rawStartReply, expiredNotice) = parent.deferredDelivery {
        parent.deferredDelivery = nil
        pendingParent = nil
        trackParent(id: nil, revoked: false)
        parent.revocationWaiters.append(contentsOf: flow.revocationWaiters)
        flow.revocationWaiters.removeAll()
        parent.revocationNotified = parent.revocationNotified || flow.revocationNotified
        if parent.reply == nil { parent.reply = flow.pendingReply }
        flow.pendingReply = nil
        active = nil
        deliverParentTerminal(parent, deferredTerminal, rawStartReply: rawStartReply,
                              expiredNotice: expiredNotice)
        parentCompletion(.failure(.cancelled))
        onSettlement()
        return
      }
      if Self.isCompleted(outcome), wasCancelled == nil, finalConfirmed,
         let parent = pendingParent, parent.id == flow.id,
         (flow.verificationOnly || flow.kind == VAULT_CREDENTIAL_KIND_SETUP || handedGrant.count == 32) {
        parent.reply = flow.pendingReply
        flow.pendingReply = nil
        parent.revocationWaiters.append(contentsOf: flow.revocationWaiters)
        flow.revocationWaiters.removeAll()
        parent.revocationNotified = parent.revocationNotified || flow.revocationNotified
        parent.retired = Self.isRetired(outcome)
        active = nil
        parentCompletion(.success(handedGrant))
        onSettlement()
        return
      }
      var grant = handedGrant
      if !grant.isEmpty {
        let toCancel = grant
        grant.resetBytes(in: grant.startIndex..<grant.endIndex)
        worker.async { _ = try? IOSWalletNative.cancel(token: toCancel) }
      }
      let failure: IOSVaultFailure
      if !finalConfirmed { failure = .storage }
      else if wasCancelled == VAULT_CREDENTIAL_REASON_DETACHED { failure = .inactive }
      else if Self.isCompleted(outcome) && wasCancelled != nil { failure = .cancelled }
      else if Self.isCompleted(outcome) && !flow.verificationOnly && handedGrant.count != 32 {
        failure = .storage
      } else { failure = Self.vaultFailure(outcome) }
      if finalConfirmed, let parent = pendingParent, parent.id == flow.id {
        // Keep the Flutter waiter attached until the parent finishes draining
        // (e.g. closing phrase/account/signing leases), matching completeParent.
        parent.reply = flow.pendingReply
        flow.pendingReply = nil
        parent.revocationWaiters.append(contentsOf: flow.revocationWaiters)
        flow.revocationWaiters.removeAll()
        parent.revocationNotified = parent.revocationNotified || flow.revocationNotified
        parent.revoked = parent.revoked || wasCancelled != nil ||
          outcome == VAULT_CREDENTIAL_OUTCOME_CANCELLED || outcome == VAULT_CREDENTIAL_OUTCOME_ABSENT
        active = nil
        parentCompletion(.failure(failure))
        onSettlement()
        return
      }
      let rawTerminal: [String: Any]
      if !finalConfirmed {
        rawTerminal = IOSCredentialOperationOwner.failure(flow.id, "cleanupUncertain")
      } else if wasCancelled == VAULT_CREDENTIAL_REASON_DETACHED {
        rawTerminal = IOSCredentialOperationOwner.failure(flow.id, "inactive")
      } else if outcome == VAULT_CREDENTIAL_OUTCOME_CANCELLED || outcome == VAULT_CREDENTIAL_OUTCOME_ABSENT ||
                  (Self.isCompleted(outcome) && wasCancelled != nil) {
        rawTerminal = IOSCredentialOperationOwner.donePayload(
          flow.id, outcome: "cancelled", selectionSession: nil, value: nil, retired: false)
      } else {
        rawTerminal = IOSCredentialOperationOwner.failure(flow.id, Self.outcomeWireCode(outcome))
      }
      let terminal = FlutterStandardMethodCodec.sharedInstance()
        .encodeSuccessEnvelope(rawTerminal).count <= IOSCredentialWirePacket.maximumBytes
        ? rawTerminal : IOSCredentialOperationOwner.failure(flow.id, "unavailable")
      if pendingParent?.id == flow.id { pendingParent = nil; trackParent(id: nil, revoked: false) }
      active = nil
      terminals.append((flow.id, terminal))
      if terminals.count > 8 { terminals.removeFirst() }
      let reply = flow.pendingReply; flow.pendingReply = nil
      let waiters = flow.revocationWaiters; flow.revocationWaiters.removeAll()
      if reply == nil && !flow.revocationNotified {
        flow.revocationNotified = true
        let reason = outcome == VAULT_CREDENTIAL_OUTCOME_EXPIRED
          ? "expired" : Self.revocationReason(wasCancelled)
        effects.sendRevoked(flow.id, reason)
      }
      reply?(terminal)
      waiters.forEach { $0(terminal) }
      parentCompletion(.failure(failure))
      onSettlement()
      return
    }

    let rawTerminal: [String: Any]
    if !finalConfirmed {
      rawTerminal = IOSCredentialOperationOwner.failure(flow.id, "cleanupUncertain")
    } else if flow.rootAccessDenied && outcome == VAULT_CREDENTIAL_OUTCOME_CANCELLED {
      rawTerminal = IOSCredentialOperationOwner.failure(flow.id, "unavailable")
    } else if wasCancelled == VAULT_CREDENTIAL_REASON_DETACHED {
      rawTerminal = IOSCredentialOperationOwner.failure(flow.id, "inactive")
    } else if flow.kind == VAULT_CREDENTIAL_KIND_CHANGE, let requestId = flow.requestId {
      if Self.isCompleted(outcome) {
        if wasCancelled != nil {
          rawTerminal = IOSCredentialOperationOwner.donePayload(
            flow.id, outcome: "cancelled", selectionSession: nil,
            value: ["version": 1, "id": requestId, "status": "cancelled"], retired: false)
        } else {
          rawTerminal = IOSCredentialOperationOwner.donePayload(
            flow.id, outcome: "completed", selectionSession: effects.selectedSession(),
            value: ["version": 1, "id": requestId, "status": "changed"], retired: Self.isRetired(outcome))
          #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
          if CoverageDevice.enabled { CoverageDevice.post("changed") }
          #endif
        }
      } else if outcome == VAULT_CREDENTIAL_OUTCOME_CANCELLED || outcome == VAULT_CREDENTIAL_OUTCOME_ABSENT {
        rawTerminal = IOSCredentialOperationOwner.donePayload(
          flow.id, outcome: "cancelled", selectionSession: nil,
          value: ["version": 1, "id": requestId, "status": "cancelled"], retired: false)
      } else {
        rawTerminal = IOSCredentialOperationOwner.failure(flow.id, Self.outcomeWireCode(outcome))
      }
    } else if flow.kind == VAULT_CREDENTIAL_KIND_DELETE, let requestId = flow.requestId {
      if Self.isCompleted(outcome) {
        effects.onDeleteCompleted()
        effects.onPostDeleteInventory(postDeleteInventory)
        rawTerminal = IOSCredentialOperationOwner.donePayload(
          flow.id, outcome: "completed", selectionSession: effects.selectedSession(),
          value: ["version": 1, "id": requestId, "status": "removed"], retired: Self.isRetired(outcome))
      } else if outcome == VAULT_CREDENTIAL_OUTCOME_CANCELLED && flow.logRefused {
        rawTerminal = IOSCredentialOperationOwner.donePayload(
          flow.id, outcome: "completed", selectionSession: nil,
          value: ["version": 1, "id": requestId, "status": "refused"], retired: false)
      } else if outcome == VAULT_CREDENTIAL_OUTCOME_CANCELLED || outcome == VAULT_CREDENTIAL_OUTCOME_ABSENT {
        rawTerminal = IOSCredentialOperationOwner.donePayload(
          flow.id, outcome: "cancelled", selectionSession: nil,
          value: ["version": 1, "id": requestId, "status": "cancelled"], retired: false)
      } else {
        rawTerminal = IOSCredentialOperationOwner.failure(flow.id, Self.outcomeWireCode(outcome))
      }
    } else if Self.isCompleted(outcome) {
      if wasCancelled != nil {
        rawTerminal = IOSCredentialOperationOwner.donePayload(
          flow.id, outcome: "cancelled", selectionSession: nil,
          value: ["version": 2, "status": "cancelled"], retired: false)
      } else if let payload = effects.unlockCompletedPayload() {
        rawTerminal = IOSCredentialOperationOwner.donePayload(
          flow.id, outcome: "completed", selectionSession: effects.selectedSession(),
          value: payload, retired: Self.isRetired(outcome))
      } else {
        rawTerminal = IOSCredentialOperationOwner.failure(flow.id, "unavailable")
      }
    } else if outcome == VAULT_CREDENTIAL_OUTCOME_CANCELLED || outcome == VAULT_CREDENTIAL_OUTCOME_ABSENT {
      rawTerminal = IOSCredentialOperationOwner.donePayload(
        flow.id, outcome: "cancelled", selectionSession: nil,
        value: ["version": 2, "status": "cancelled"], retired: false)
    } else {
      rawTerminal = IOSCredentialOperationOwner.failure(flow.id, Self.outcomeWireCode(outcome))
    }
    let terminal = FlutterStandardMethodCodec.sharedInstance()
      .encodeSuccessEnvelope(rawTerminal).count <= IOSCredentialWirePacket.maximumBytes
      ? rawTerminal : IOSCredentialOperationOwner.failure(flow.id, "unavailable")

    active = nil
    terminals.append((flow.id, terminal))
    if terminals.count > 8 { terminals.removeFirst() }

    let reply = flow.pendingReply
    flow.pendingReply = nil
    let waiters = flow.revocationWaiters
    flow.revocationWaiters.removeAll()

    if reply == nil && !flow.revocationNotified &&
      (!Self.isCompleted(outcome) || wasCancelled != nil || !finalConfirmed) {
      flow.revocationNotified = true
      let reason = outcome == VAULT_CREDENTIAL_OUTCOME_EXPIRED
        ? "expired" : Self.revocationReason(wasCancelled)
      effects.sendRevoked(flow.id, reason)
    }
    flow.observeTerminal?(terminal)
    reply?(terminal)
    waiters.forEach { $0(terminal) }
    onSettlement()
  }

  #if DEBUG
  func testFeedbackWire(_ raw: UInt32) -> String? { feedbackWire(raw) }
  func testSyncSynthetic(id: String, ticket: UInt64, work: IOSPrivateWorkRegistration,
                         storageOwner: IOSVaultStorageGate.Owner, storageUse: IOSVaultStorageGate.Use,
                         reply: Reply?) {
    precondition(Thread.isMainThread)
    active = ActiveFlow(id: id, ticket: ticket, work: work,
                        storageOwner: storageOwner, storageUse: storageUse,
                        pendingReply: reply ?? { _ in })
    if reply == nil { active?.pendingReply = nil }
    sync()
  }
  #endif

  private func applyResult(_ result: VaultLifecycleResult) {
    RustOwnerRelay.deliver(result, to: self) { $0.applyResultOnMain($1) }
  }

  private func applyResultOnMain(_ result: VaultLifecycleResult) {
    effects.applyResult(result)
    sync()
  }
}
