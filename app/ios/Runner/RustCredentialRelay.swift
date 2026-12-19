import Flutter
import Foundation

/// Exhaustive mapping of Rust `VAULT_CREDENTIAL_OUTCOME_*` codes.
/// Unknown codes never become success.
enum IOSRustCredentialOutcome: Equatable {
  case active
  case completed(changed: Bool, biometricEnrollmentRetired: Bool)
  case cancelled
  case absent
  case storage
  case stale
  case staleOperation
  case busy
  case inactive
  case expired
  case denied
  case unavailable(biometricEnrollmentRetired: Bool)
  case cleanupUncertain
  case invalidRequest
  case custodyMissing
  case custodyCorrupt
  case invalidLease
  case consumed

  init(raw: UInt32) {
    switch raw {
    case VAULT_CREDENTIAL_OUTCOME_NONE: self = .active
    case VAULT_CREDENTIAL_OUTCOME_COMPLETED:
      self = .completed(changed: false, biometricEnrollmentRetired: false)
    case VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED:
      self = .completed(changed: true, biometricEnrollmentRetired: false)
    case VAULT_CREDENTIAL_OUTCOME_COMPLETED_RETIRED:
      self = .completed(changed: false, biometricEnrollmentRetired: true)
    case VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED_RETIRED:
      self = .completed(changed: true, biometricEnrollmentRetired: true)
    case VAULT_CREDENTIAL_OUTCOME_CANCELLED: self = .cancelled
    case VAULT_CREDENTIAL_OUTCOME_ABSENT: self = .absent
    case VAULT_CREDENTIAL_OUTCOME_STORAGE: self = .storage
    case VAULT_CREDENTIAL_OUTCOME_STALE: self = .stale
    case VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION: self = .staleOperation
    case VAULT_CREDENTIAL_OUTCOME_BUSY: self = .busy
    case VAULT_CREDENTIAL_OUTCOME_INACTIVE: self = .inactive
    case VAULT_CREDENTIAL_OUTCOME_EXPIRED: self = .expired
    case VAULT_CREDENTIAL_OUTCOME_DENIED: self = .denied
    case VAULT_CREDENTIAL_OUTCOME_UNAVAILABLE:
      self = .unavailable(biometricEnrollmentRetired: false)
    case VAULT_CREDENTIAL_OUTCOME_UNAVAILABLE_RETIRED:
      self = .unavailable(biometricEnrollmentRetired: true)
    case VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN: self = .cleanupUncertain
    case VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST: self = .invalidRequest
    case VAULT_CREDENTIAL_OUTCOME_CUSTODY_MISSING: self = .custodyMissing
    case VAULT_CREDENTIAL_OUTCOME_CUSTODY_CORRUPT: self = .custodyCorrupt
    case VAULT_CREDENTIAL_OUTCOME_INVALID_LEASE: self = .invalidLease
    case VAULT_CREDENTIAL_OUTCOME_CONSUMED: self = .consumed
    default: self = .unavailable(biometricEnrollmentRetired: false)
    }
  }

  var isTerminal: Bool { self != .active }

  var isCompleted: Bool {
    if case .completed = self { return true }
    return false
  }

  var biometricEnrollmentRetired: Bool {
    switch self {
    case .completed(_, let retired), .unavailable(let retired): return retired
    default: return false
    }
  }

  /// Only CLEANUP_UNCERTAIN is unconfirmed; an ordinary STORAGE refusal never
  /// latches the permanent process cleanup fault.
  var isCleanupUncertain: Bool { self == .cleanupUncertain }

  var wireCode: String? {
    switch self {
    case .active, .completed, .cancelled, .absent: return nil
    case .storage: return "unavailable"
    case .stale, .staleOperation: return "staleOperation"
    case .busy: return "busy"
    case .inactive: return "inactive"
    case .expired: return "expired"
    case .denied, .consumed: return "denied"
    case .unavailable(let retired):
      return retired ? "biometricPolicyChanged" : "unavailable"
    case .cleanupUncertain: return "cleanupUncertain"
    case .invalidRequest, .invalidLease: return "invalidRequest"
    case .custodyMissing: return "custodyMissing"
    case .custodyCorrupt: return "custodyCorrupt"
    }
  }
}

/// Exhaustive mapping of Rust `VAULT_CREDENTIAL_FEEDBACK_*` codes.
/// Any unknown code fails closed (returns nil, never "none").
enum IOSRustCredentialFeedback: String {
  case none
  case mismatch
  case confirmationMismatch
  case duplicate
  case biometricCancelled
  case faceIDUnavailable
  case touchIDUnavailable
  case biometricsUnavailable
  case biometricsLockedOut
  case delayed

  init?(raw: UInt32) {
    switch raw {
    case VAULT_CREDENTIAL_FEEDBACK_NONE: self = .none
    case VAULT_CREDENTIAL_FEEDBACK_MISMATCH: self = .mismatch
    case VAULT_CREDENTIAL_FEEDBACK_CONFIRMATION_MISMATCH: self = .confirmationMismatch
    case VAULT_CREDENTIAL_FEEDBACK_DUPLICATE: self = .duplicate
    case VAULT_CREDENTIAL_FEEDBACK_BIOMETRIC_CANCELLED: self = .biometricCancelled
    case VAULT_CREDENTIAL_FEEDBACK_FACE_ID_UNAVAILABLE: self = .faceIDUnavailable
    case VAULT_CREDENTIAL_FEEDBACK_TOUCH_ID_UNAVAILABLE: self = .touchIDUnavailable
    case VAULT_CREDENTIAL_FEEDBACK_BIOMETRICS_UNAVAILABLE: self = .biometricsUnavailable
    case VAULT_CREDENTIAL_FEEDBACK_BIOMETRICS_LOCKED_OUT: self = .biometricsLockedOut
    case VAULT_CREDENTIAL_FEEDBACK_DELAYED: self = .delayed
    default: return nil
    }
  }

  /// Dart rejects `delayed` as a wire feedback value and renders delay with `mismatch`.
  var wireValue: String {
    self == .delayed ? "mismatch" : rawValue
  }
}

struct IOSRustCredentialSnapshot {
  let ticket: UInt64
  let action: UInt32
  let revision: UInt32
  let outcome: IOSRustCredentialOutcome
  let flags: UInt32
  let retryDelayMs: UInt64

  var releasePending: Bool { (flags & VAULT_CREDENTIAL_FLAG_RELEASE_PENDING) != 0 }

  init(
    ticket: UInt64,
    action: UInt32 = 0,
    revision: UInt32 = 0,
    outcome: IOSRustCredentialOutcome = .active,
    flags: UInt32 = 0,
    retryDelayMs: UInt64 = 0
  ) {
    self.ticket = ticket
    self.action = action
    self.revision = revision
    self.outcome = outcome
    self.flags = flags
    self.retryDelayMs = retryDelayMs
  }

  init(_ raw: VaultCredentialSnapshot) {
    ticket = raw.ticket
    action = raw.action
    revision = raw.revision
    outcome = IOSRustCredentialOutcome(raw: raw.outcome)
    flags = raw.flags
    retryDelayMs = raw.retry_delay_ms
  }
}

/// Thin Swift relay over the `vault_credential_*` C ABI for kind 1 (UNLOCK).
/// Rust owns every decision (admission, one-use token, retry/delay/deadline,
/// policy/biometric rules, commit/ACK order, outcome). Swift owns only OS
/// effects, queues, the relay's own retry timer, the single PIN buffer owner
/// (`IOSWalletPIN` -> `IOSWalletBytes`), and Flutter channel replies.
final class IOSRustCredentialRelay {
  typealias Reply = (Any?) -> Void
  typealias Schedule = (TimeInterval, @escaping () -> Void) -> () -> Void

  struct Effects {
    let readRoot: (@escaping (UnsafeBufferPointer<UInt8>) throws -> Void) throws -> Void
    let readPolicy: (IOSWalletCredentialIdentity) throws -> (enrolled: Bool, policy: UInt32)
    let evaluateBiometric: (IOSWalletCredentialIdentity, @escaping () -> Bool) -> UInt32
    let retireBiometric: (IOSWalletCredentialIdentity) throws -> Void
    let lockAfterCancelledUnlock: () throws -> Void
    let unlockCompletedPayload: () -> [String: Any]?
    let selectedSession: () -> String?
    let clock: () throws -> Data
    let safe: () -> Bool
    let sendRevoked: (String, String) -> Void
    let applyResult: (VaultLifecycleResult) -> Void
    let wake: () -> Void
  }

  private final class ActiveFlow {
    let id: String
    let ticket: UInt64
    let kind: UInt32
    let work: IOSPrivateWorkRegistration
    let storageOwner: IOSVaultStorageGate.Owner
    let storageUse: IOSVaultStorageGate.Use
    var pendingReply: Reply?
    var revocationWaiters: [Reply] = []
    var revocationNotified = false
    var deferredPromptRevision: UInt32?
    var dispatchedRevision: UInt32 = 0
    var settling = false
    var pendingCancelReason: UInt32?
    var probeIdentity: IOSWalletCredentialIdentity?

    init(
      id: String,
      ticket: UInt64,
      kind: UInt32,
      work: IOSPrivateWorkRegistration,
      storageOwner: IOSVaultStorageGate.Owner,
      storageUse: IOSVaultStorageGate.Use,
      pendingReply: @escaping Reply
    ) {
      self.id = id
      self.ticket = ticket
      self.kind = kind
      self.work = work
      self.storageOwner = storageOwner
      self.storageUse = storageUse
      self.pendingReply = pendingReply
    }
  }

  private static let actionOrder: [UInt32] = [
    VAULT_CREDENTIAL_ACTION_PROMPT,
    VAULT_CREDENTIAL_ACTION_ROOT_READ,
    VAULT_CREDENTIAL_ACTION_POLICY_READ,
    VAULT_CREDENTIAL_ACTION_PROBE,
    VAULT_CREDENTIAL_ACTION_BIOMETRIC,
    VAULT_CREDENTIAL_ACTION_RETIRE_BIOMETRIC,
    VAULT_CREDENTIAL_ACTION_STEP,
    VAULT_CREDENTIAL_ACTION_CANCEL,
    VAULT_CREDENTIAL_ACTION_REMOVE_ENROLLMENT,
  ]

  private let worker: DispatchQueue
  private let biometricQueue = DispatchQueue(label: "com.keplr.vizor.vault.credential-biometric")
  private let workEffects: IOSPrivateWorkEffects
  private let storageGate: IOSVaultStorageGate
  private let nowMs: () -> UInt64
  private let schedule: Schedule
  private let effects: Effects
  private let readSnapshot: (UInt64) -> IOSRustCredentialSnapshot
  private let onSettlement: () -> Void

  // Guards cross-thread state read by the biometric watch and worker probe.
  private let stateLock = NSLock()
  private var pendingPIN: IOSWalletPIN?
  private var cancelledTicket: UInt64 = 0
  private var activeCancelReason: UInt32?

  // Main-thread state.
  private var active: ActiveFlow?
  private var terminals: [(String, [String: Any])] = []
  private var cancelRetryTimer: (() -> Void)?
  private var scheduledRetryKey: (ticket: UInt64, revision: UInt32)?
  private var syncing = false
  private var syncAgain = false

  init(
    worker: DispatchQueue,
    workEffects: IOSPrivateWorkEffects,
    storageGate: IOSVaultStorageGate,
    nowMs: @escaping () -> UInt64 = IOSMonotonicClock.milliseconds,
    schedule: @escaping Schedule = { delay, callback in
      let work = DispatchWorkItem(block: callback)
      DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
      return { work.cancel() }
    },
    effects: Effects,
    readSnapshot: @escaping (UInt64) -> IOSRustCredentialSnapshot = {
      IOSRustCredentialSnapshot(vault_credential_snapshot($0))
    },
    onSettlement: @escaping () -> Void = {}
  ) {
    self.worker = worker
    self.workEffects = workEffects
    self.storageGate = storageGate
    self.nowMs = nowMs
    self.schedule = schedule
    self.effects = effects
    self.readSnapshot = readSnapshot
    self.onSettlement = onSettlement
  }

  deinit {
    cancelRetryTimer?()
    erasePendingPIN()
  }

  var hasActiveFlow: Bool {
    precondition(Thread.isMainThread)
    return active != nil
  }

  func owns(operation id: String) -> Bool {
    precondition(Thread.isMainThread)
    return active?.id == id || terminals.contains(where: { $0.0 == id })
  }

  private func erasePendingPIN() {
    stateLock.lock()
    let pin = pendingPIN
    pendingPIN = nil
    stateLock.unlock()
    pin?.erase()
  }

  private func replacePendingPIN(_ next: IOSWalletPIN) {
    stateLock.lock()
    let previous = pendingPIN
    pendingPIN = next
    stateLock.unlock()
    previous?.erase()
  }

  private func isCancelled(ticket: UInt64) -> Bool {
    stateLock.lock()
    defer { stateLock.unlock() }
    return cancelledTicket == ticket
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

  private func cancelReason(for ticket: UInt64) -> UInt32? {
    stateLock.lock()
    defer { stateLock.unlock() }
    return cancelledTicket == ticket ? activeCancelReason : nil
  }

  private func clearRetryTimer() {
    cancelRetryTimer?()
    cancelRetryTimer = nil
    scheduledRetryKey = nil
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

  private static func purposeString(_ raw: UInt32) -> String? {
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

  private static func methodString(_ raw: UInt32) -> String? {
    switch raw {
    case VAULT_CREDENTIAL_METHOD_PIN: return "pin"
    case VAULT_CREDENTIAL_METHOD_PASSWORD: return "password"
    default: return nil
    }
  }

  private static func donePayload(
    _ id: String,
    outcome: String,
    session: String?,
    value: [String: Any]?,
    retired: Bool
  ) -> [String: Any] {
    [
      "version": 1,
      "operation": id,
      "next": "done",
      "result": [
        "outcome": outcome,
        "selectionSession": (outcome == "completed" ? session : nil) as Any? ?? NSNull(),
        "biometricEnrollmentRetired": retired && outcome == "completed",
        "value": value as Any? ?? NSNull(),
      ],
    ]
  }

  /// Starts a Rust-owned unlock flow (kind 1). Caller checks that the old
  /// Swift credential owner is idle; this method also checks storageGate and
  /// Rust's `begin` admission.
  func beginUnlock(
    id: String,
    facts: UInt32,
    reply: @escaping Reply
  ) {
    precondition(Thread.isMainThread)
    guard IOSCredentialOperationOwner.validID(id) else {
      reply(IOSCredentialOperationOwner.failure(String(repeating: "0", count: 64), "invalidRequest"))
      return
    }
    guard active == nil else {
      reply(IOSCredentialOperationOwner.failure(id, "busy"))
      return
    }
    guard !terminals.contains(where: { $0.0 == id }) else {
      reply(IOSCredentialOperationOwner.failure(id, "staleOperation"))
      return
    }
    let clockData: Data
    do { clockData = try effects.clock() }
    catch {
      reply(IOSCredentialOperationOwner.failure(id, "unavailable"))
      return
    }
    guard clockData.count == 24 else {
      reply(IOSCredentialOperationOwner.failure(id, "unavailable"))
      return
    }
    var beganTicket: UInt64 = 0
    guard let work = workEffects.begin(VAULT_WORK_CREDENTIAL, retire: { [weak self] reason in
      guard let self, beganTicket != 0 else { return }
      self.cancel(ticket: beganTicket, reason: Self.retirementReason(reason))
    }) else {
      reply(IOSCredentialOperationOwner.failure(id, "busy"))
      return
    }
    let ticket = work.ticket
    beganTicket = ticket
    let result = clockData.withUnsafeBytes { raw -> VaultLifecycleResult in
      let buf = raw.bindMemory(to: UInt8.self)
      return vault_credential_begin(
        ticket,
        VAULT_CREDENTIAL_KIND_UNLOCK,
        VAULT_CREDENTIAL_PURPOSE_UNLOCK,
        0,
        VAULT_CREDENTIAL_METHOD_PIN,
        nil, 0,
        nil, 0,
        nowMs(),
        facts,
        0,
        buf.baseAddress, buf.count
      )
    }
    guard result.status == 0 else {
      work.end(confirmed: true)
      reply(IOSCredentialOperationOwner.failure(id, "unavailable"))
      return
    }
    let beginOutcome = IOSRustCredentialOutcome(raw: result.reply)
    if beginOutcome != .active {
      work.end(confirmed: !beginOutcome.isCleanupUncertain)
      reply(IOSCredentialOperationOwner.failure(id, beginOutcome.wireCode ?? "unavailable"))
      return
    }
    let storageOwner: IOSVaultStorageGate.Owner
    let storageUse: IOSVaultStorageGate.Use
    do {
      storageOwner = try storageGate.reserveOwner()
      do { storageUse = try storageOwner.acquireUse() }
      catch { storageOwner.close(); throw error }
    } catch {
      let failure = (error as? IOSVaultFailure) ?? .busy
      let code = failure == .busy ? "busy" : (failure == .storage ? "cleanupUncertain" : "unavailable")
      worker.async { [weak self] in
        guard let self else { return }
        _ = vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, self.nowMs())
        let snap = self.readSnapshot(ticket)
        if snap.ticket == ticket, snap.revision != 0 {
          _ = vault_credential_ack_action(ticket, snap.revision, self.nowMs())
        }
        DispatchQueue.main.async {
          work.end(confirmed: true)
          reply(IOSCredentialOperationOwner.failure(id, code))
        }
      }
      return
    }
    storageOwner.privateWork = work
    stateLock.lock()
    cancelledTicket = 0
    activeCancelReason = nil
    stateLock.unlock()
    erasePendingPIN()
    clearRetryTimer()
    active = ActiveFlow(
      id: id,
      ticket: ticket,
      kind: VAULT_CREDENTIAL_KIND_UNLOCK,
      work: work,
      storageOwner: storageOwner,
      storageUse: storageUse,
      pendingReply: reply
    )
    applyResultOnMain(result)
    sync()
  }

  /// Handles `"verify"`, `"commit"`, `"revoke"` for an operation owned by this relay.
  func handleChannel(
    _ method: String,
    fields: [String: IOSCredentialWirePacket.Value],
    packet: IOSCredentialWirePacket,
    reply: @escaping Reply
  ) {
    precondition(Thread.isMainThread)
    let id = packet.string(fields["operation"], maximum: 64) ?? String(repeating: "0", count: 64)
    guard case .integer(1)? = fields["version"], IOSCredentialOperationOwner.validID(id) else {
      reply(IOSCredentialOperationOwner.failure(id, "invalidRequest"))
      return
    }
    if method == "revoke" {
      guard Set(fields.keys) == ["version", "operation"] else {
        reply(IOSCredentialOperationOwner.failure(id, "invalidRequest"))
        return
      }
      if let terminal = terminals.first(where: { $0.0 == id })?.1 {
        reply(terminal)
        return
      }
      guard let flow = active, flow.id == id else {
        reply(Self.donePayload(id, outcome: "absent", session: nil, value: nil, retired: false))
        return
      }
      flow.revocationWaiters.append(reply)
      cancel(ticket: flow.ticket, reason: VAULT_CREDENTIAL_REASON_USER)
      return
    }
    guard method == "verify",
          Set(fields.keys) == ["version", "operation", "token", "method", "primary", "confirmation"],
          case .null? = fields["confirmation"] else {
      reply(IOSCredentialOperationOwner.failure(id, "invalidRequest"))
      return
    }
    guard let flow = active, flow.id == id, !flow.settling, !isCancelled(ticket: flow.ticket) else {
      reply(IOSCredentialOperationOwner.failure(id, "staleOperation"))
      return
    }
    guard flow.pendingReply == nil else {
      reply(IOSCredentialOperationOwner.failure(id, "busy"))
      return
    }
    guard let methodName = packet.string(fields["method"], maximum: 8),
          methodName == "pin" || methodName == "password" else {
      reply(IOSCredentialOperationOwner.failure(id, "invalidRequest"))
      return
    }
    let credentialMethod: IOSWalletCredentialMethod = methodName == "pin" ? .pin : .password
    let tokenBytes = IOSWalletBytes(count: 32)
    defer { tokenBytes.erase() }
    let tokenOK = packet.withInput(fields["token"]) { bytes -> Bool? in
      guard bytes.count == 32, let base = bytes.baseAddress else { return false }
      tokenBytes.pointer.update(from: base, count: 32)
      return true
    } == true
    guard tokenOK else {
      reply(IOSCredentialOperationOwner.failure(id, "staleOperation"))
      return
    }
    guard let ownedPIN = packet.withInput(fields["primary"], {
      IOSWalletPIN.adoptingASCII($0, method: credentialMethod)
    }) else {
      reply(IOSCredentialOperationOwner.failure(id, "invalidRequest"))
      return
    }
    guard effects.safe() else {
      ownedPIN.erase()
      reply(IOSCredentialOperationOwner.failure(id, "inactive"))
      return
    }
    replacePendingPIN(ownedPIN)
    flow.pendingReply = reply
    let result = vault_credential_submit(flow.ticket, tokenBytes.pointer, 32, nowMs())
    let submitOutcome = IOSRustCredentialOutcome(raw: result.reply)
    if result.status != 0 || submitOutcome != .active {
      erasePendingPIN()
      let waiter = flow.pendingReply
      flow.pendingReply = nil
      if result.status != 0 {
        waiter?(IOSCredentialOperationOwner.failure(id, "unavailable"))
      } else {
        waiter?(IOSCredentialOperationOwner.failure(id, submitOutcome.wireCode ?? "staleOperation"))
      }
      applyResultOnMain(result)
      sync()
      return
    }
    applyResultOnMain(result)
    sync()
  }

  func cancel(reason: UInt32) {
    precondition(Thread.isMainThread)
    guard let flow = active else { return }
    cancel(ticket: flow.ticket, reason: reason)
  }

  private func cancel(ticket: UInt64, reason: UInt32) {
    precondition(Thread.isMainThread)
    guard let flow = active, flow.ticket == ticket else { return }
    if flow.pendingCancelReason == nil { flow.pendingCancelReason = reason }
    markCancelled(ticket: ticket, reason: reason)
    erasePendingPIN()
    clearRetryTimer()
    let cancelReasonToSend = flow.pendingCancelReason ?? reason
    if flow.pendingReply == nil && !flow.revocationNotified && !flow.settling {
      flow.revocationNotified = true
      effects.sendRevoked(flow.id, Self.revocationReason(cancelReasonToSend))
    }
    worker.async { [weak self] in
      guard let self else { return }
      let result = vault_credential_cancel(ticket, cancelReasonToSend, self.nowMs())
      self.applyResult(result)
    }
  }

  func suspend() {
    precondition(Thread.isMainThread)
    // Prompt deferral is driven by effects.safe() on resume; active actions
    // continue under Rust's lifecycle decision.
  }

  func resume() {
    precondition(Thread.isMainThread)
    guard let flow = active, flow.deferredPromptRevision != nil, effects.safe() else { return }
    sync()
  }

  /// Drives `VAULT_LIFECYCLE_EFFECT_CREDENTIAL_CHANGED` on the main thread.
  func sync() {
    precondition(Thread.isMainThread)
    if syncing { syncAgain = true; return }
    syncing = true
    defer { syncing = false }
    repeat {
      syncAgain = false
      guard let flow = active, !flow.settling else { break }
      let snap = readSnapshot(flow.ticket)
      if snap.ticket != flow.ticket {
        erasePendingPIN()
        clearRetryTimer()
        let fallback = IOSRustCredentialOutcome.absent
        finishOnWorker(flow, outcome: fallback, revision: 0)
        break
      }
      // Rust's off-main cleanup worker still owns a release; the outcome is
      // not final yet even when it reads CLEANUP_UNCERTAIN.
      if snap.releasePending {
        erasePendingPIN()
        clearRetryTimer()
        break
      }
      if snap.outcome.isTerminal {
        erasePendingPIN()
        clearRetryTimer()
        finishOnWorker(flow, outcome: snap.outcome, revision: snap.revision)
        break
      }
      guard snap.action != 0 else { break }

      // Rule 2: only explicit retry_delay_ms holds an action. The relay owns
      // its own timer so a held action cannot be lost if a screen goes away.
      if snap.retryDelayMs > 0 {
        let key = (ticket: snap.ticket, revision: snap.revision)
        if scheduledRetryKey.map({ $0.ticket == key.ticket && $0.revision == key.revision }) != true {
          clearRetryTimer()
          scheduledRetryKey = key
          let delay = Double(snap.retryDelayMs) / 1000.0
          cancelRetryTimer = schedule(delay) { [weak self] in
            guard let self else { return }
            self.scheduledRetryKey = nil
            self.cancelRetryTimer = nil
            self.effects.wake()
            self.sync()
          }
        }
        break
      }
      clearRetryTimer()

      // Rule 3: execute each (ticket, revision) at most once.
      if flow.dispatchedRevision == snap.revision { break }

      // Defer PROMPT only while covered/unsafe; never defer CANCEL or worker steps.
      if snap.action == VAULT_CREDENTIAL_ACTION_PROMPT && !effects.safe() {
        flow.deferredPromptRevision = snap.revision
        break
      }
      flow.deferredPromptRevision = nil
      flow.dispatchedRevision = snap.revision

      for bit in Self.actionOrder where (snap.action & bit) != 0 {
        runAction(flow, snap: snap, bit: bit)
      }
    } while syncAgain
  }

  private func runAction(_ flow: ActiveFlow, snap: IOSRustCredentialSnapshot, bit: UInt32) {
    let ticket = snap.ticket
    let revision = snap.revision
    switch bit {
    case VAULT_CREDENTIAL_ACTION_PROMPT:
      erasePendingPIN()
      publishPrompt(flow, revision: revision)
    case VAULT_CREDENTIAL_ACTION_ROOT_READ:
      // Rule 4 / Review-1 B1: KEEP pendingPIN during ROOT_READ so PROBE can use it.
      worker.async { [weak self] in
        guard let self else { return }
        var sent = false
        do {
          try self.effects.readRoot { root in
            let result = vault_credential_work_done(
              ticket,
              VAULT_CREDENTIAL_WORK_ROOT_READ,
              VAULT_CREDENTIAL_WORK_RESULT_OK,
              revision,
              root.baseAddress,
              root.count,
              self.nowMs()
            )
            sent = true
            self.applyResult(result)
          }
        } catch {
          if !sent {
            let result = vault_credential_work_done(
              ticket,
              VAULT_CREDENTIAL_WORK_ROOT_READ,
              VAULT_CREDENTIAL_WORK_RESULT_FAILED,
              revision,
              nil, 0,
              self.nowMs()
            )
            self.applyResult(result)
          }
        }
      }
    case VAULT_CREDENTIAL_ACTION_PROBE:
      worker.async { [weak self] in
        guard let self else { return }
        self.stateLock.lock()
        let pin = self.pendingPIN
        self.stateLock.unlock()
        guard let pin, pin.isComplete else {
          let result = vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, self.nowMs())
          self.applyResult(result)
          return
        }
        let result = pin.withBytes { bytes in
          vault_credential_probe(
            ticket,
            bytes.baseAddress, bytes.count,
            nil, 0,
            self.nowMs()
          )
        }
        // Overwrite the PIN in its real owner unless Rust explicitly repeats PROBE.
        let after = IOSRustCredentialSnapshot(vault_credential_snapshot(ticket))
        let keepForRetry = after.ticket == ticket &&
          !after.outcome.isTerminal &&
          (after.action & VAULT_CREDENTIAL_ACTION_PROBE) != 0
        if !keepForRetry {
          self.erasePendingPIN()
        }
        self.applyResult(result)
      }
    case VAULT_CREDENTIAL_ACTION_POLICY_READ:
      worker.async { [weak self] in
        guard let self else { return }
        let work = vault_credential_work(ticket)
        defer { vault_mobile_free(work.bytes) }
        guard work.status == 0,
              work.work == VAULT_CREDENTIAL_WORK_POLICY_READ,
              work.revision == revision,
              work.bytes.len == 17,
              let pointer = work.bytes.data else {
          let result = vault_credential_work_done(
            ticket,
            VAULT_CREDENTIAL_WORK_POLICY_READ,
            VAULT_CREDENTIAL_WORK_RESULT_FAILED,
            revision,
            nil, 0,
            self.nowMs()
          )
          self.applyResult(result)
          return
        }
        let identityBytes = Data(bytes: pointer, count: 17)
        do {
          let identity = try identityBytes.withUnsafeBytes { raw in
            try IOSWalletCredentialIdentity(raw.bindMemory(to: UInt8.self))
          }
          DispatchQueue.main.async { [weak flow] in flow?.probeIdentity = identity }
          let (enrolled, policy) = try self.effects.readPolicy(identity)
          let payload: [UInt8] = [enrolled ? 1 : 0, UInt8(policy)]
          let result = payload.withUnsafeBufferPointer { buf in
            vault_credential_work_done(
              ticket,
              VAULT_CREDENTIAL_WORK_POLICY_READ,
              VAULT_CREDENTIAL_WORK_RESULT_OK,
              revision,
              buf.baseAddress, buf.count,
              self.nowMs()
            )
          }
          self.applyResult(result)
        } catch {
          let result = vault_credential_work_done(
            ticket,
            VAULT_CREDENTIAL_WORK_POLICY_READ,
            VAULT_CREDENTIAL_WORK_RESULT_FAILED,
            revision,
            nil, 0,
            self.nowMs()
          )
          self.applyResult(result)
        }
      }
    case VAULT_CREDENTIAL_ACTION_BIOMETRIC:
      // Run the blocking LAContext sheet on biometricQueue so cancel and Lock
      // DRAIN on rustQueue are never blocked behind it.
      guard let identity = flow.probeIdentity else {
        worker.async { [weak self] in
          guard let self else { return }
          let result = vault_credential_biometric_done(
            ticket, revision, VAULT_CREDENTIAL_BIOMETRIC_STORAGE, self.nowMs()
          )
          self.applyResult(result)
        }
        return
      }
      biometricQueue.async { [weak self] in
        guard let self else { return }
        let outcome = self.effects.evaluateBiometric(identity) { [weak self] in
          guard let self else { return false }
          return !self.isCancelled(ticket: ticket)
        }
        let result = vault_credential_biometric_done(ticket, revision, outcome, self.nowMs())
        self.applyResult(result)
      }
    case VAULT_CREDENTIAL_ACTION_RETIRE_BIOMETRIC:
      let identity = flow.probeIdentity
      worker.async { [weak self] in
        guard let self else { return }
        let status: UInt32
        if let identity {
          do {
            try self.effects.retireBiometric(identity)
            status = VAULT_CREDENTIAL_WORK_RESULT_OK
          } catch {
            status = VAULT_CREDENTIAL_WORK_RESULT_FAILED
          }
        } else {
          status = VAULT_CREDENTIAL_WORK_RESULT_FAILED
        }
        let result = vault_credential_work_done(
          ticket,
          VAULT_CREDENTIAL_WORK_BIOMETRIC_RETIRE,
          status,
          revision,
          nil, 0,
          self.nowMs()
        )
        self.applyResult(result)
      }
    case VAULT_CREDENTIAL_ACTION_STEP:
      worker.async { [weak self] in
        guard let self else { return }
        let result = vault_credential_step(ticket, self.nowMs())
        self.applyResult(result)
      }
    case VAULT_CREDENTIAL_ACTION_CANCEL:
      erasePendingPIN()
      let reason = flow.pendingCancelReason ?? cancelReason(for: ticket) ?? VAULT_CREDENTIAL_REASON_USER
      worker.async { [weak self] in
        guard let self else { return }
        let result = vault_credential_cancel(ticket, reason, self.nowMs())
        self.applyResult(result)
      }
    default:
      break
    }
  }

  private func publishPrompt(_ flow: ActiveFlow, revision: UInt32) {
    let prompt = vault_credential_prompt(flow.ticket)
    guard let purpose = Self.purposeString(prompt.purpose),
          let method = Self.methodString(prompt.method),
          let feedback = IOSRustCredentialFeedback(raw: prompt.feedback) else {
      cancel(ticket: flow.ticket, reason: VAULT_CREDENTIAL_REASON_USER)
      return
    }
    let token = IOSWalletBytes(count: 32)
    defer { token.erase() }
    let status = vault_credential_token(flow.ticket, token.pointer)
    guard status == 0 else {
      cancel(ticket: flow.ticket, reason: VAULT_CREDENTIAL_REASON_USER)
      return
    }
    guard let reply = flow.pendingReply else {
      cancel(ticket: flow.ticket, reason: VAULT_CREDENTIAL_REASON_USER)
      return
    }
    flow.pendingReply = nil
    reply([
      "version": 1,
      "operation": flow.id,
      "next": "needCredential",
      "purpose": purpose,
      "method": method,
      "remainingDelayMs": Int(min(prompt.delay_ms, 3_600_000)),
      "feedback": feedback.wireValue,
      "token": FlutterStandardTypedData(bytes: token.transportCopy()),
    ])
    let ack = vault_credential_ack_action(flow.ticket, revision, nowMs())
    applyResultOnMain(ack)
  }

  private func finishOnWorker(_ flow: ActiveFlow, outcome: IOSRustCredentialOutcome, revision: UInt32) {
    guard !flow.settling else { return }
    flow.settling = true
    let ticket = flow.ticket
    let wasCancelled = flow.pendingCancelReason ?? cancelReason(for: ticket)
    worker.async { [weak self] in
      guard let self else { return }
      var cleanupUncertain = outcome.isCleanupUncertain
      // Rule 5: take/release any grant BEFORE ending the work ticket.
      if outcome.isCompleted {
        let grant = IOSWalletBytes(count: 32)
        defer { grant.erase() }
        let takeStatus = vault_credential_take_grant(ticket, grant.pointer, self.nowMs())
        if takeStatus == 0 {
          _ = try? IOSWalletNative.cancel(token: grant.erasingData())
        }
        if wasCancelled != nil {
          do { try self.effects.lockAfterCancelledUnlock() }
          catch { cleanupUncertain = true }
        }
      }
      DispatchQueue.main.async {
        self.finalizeOnMain(
          flow, outcome: outcome, revision: revision,
          wasCancelled: wasCancelled, cleanupUncertain: cleanupUncertain)
      }
    }
  }

  #if DEBUG
  /// Exercises `RELEASE_PENDING` settlement rules without poisoning the
  /// process-wide Rust fault latch.
  func testSyncSynthetic(
    id: String,
    ticket: UInt64,
    work: IOSPrivateWorkRegistration,
    storageOwner: IOSVaultStorageGate.Owner,
    storageUse: IOSVaultStorageGate.Use,
    reply: @escaping Reply
  ) {
    precondition(Thread.isMainThread)
    active = ActiveFlow(
      id: id, ticket: ticket, kind: VAULT_CREDENTIAL_KIND_UNLOCK,
      work: work, storageOwner: storageOwner, storageUse: storageUse,
      pendingReply: reply)
    sync()
  }
  #endif

  private func finalizeOnMain(
    _ flow: ActiveFlow,
    outcome: IOSRustCredentialOutcome,
    revision: UInt32,
    wasCancelled: UInt32?,
    cleanupUncertain: Bool
  ) {
    guard active === flow else { return }
    erasePendingPIN()
    clearRetryTimer()
    if revision != 0 {
      _ = vault_credential_ack_action(flow.ticket, revision, nowMs())
    }
    let confirmed = !cleanupUncertain
    if !confirmed { flow.storageUse.block() }
    flow.storageUse.close()
    flow.storageOwner.close()
    let workSettled = flow.work.end(confirmed: confirmed)
    let finalConfirmed = confirmed && workSettled

    let rawTerminal: [String: Any]
    if !finalConfirmed {
      rawTerminal = IOSCredentialOperationOwner.failure(flow.id, "cleanupUncertain")
    } else if wasCancelled == VAULT_CREDENTIAL_REASON_DETACHED {
      rawTerminal = IOSCredentialOperationOwner.failure(flow.id, "inactive")
    } else if outcome.isCompleted {
      if wasCancelled != nil {
        rawTerminal = Self.donePayload(
          flow.id, outcome: "cancelled", session: nil,
          value: ["version": 2, "status": "cancelled"], retired: false)
      } else if let payload = effects.unlockCompletedPayload() {
        rawTerminal = Self.donePayload(
          flow.id, outcome: "completed", session: effects.selectedSession(),
          value: payload, retired: outcome.biometricEnrollmentRetired)
      } else {
        rawTerminal = IOSCredentialOperationOwner.failure(flow.id, "unavailable")
      }
    } else if outcome == .cancelled || outcome == .absent {
      rawTerminal = Self.donePayload(
        flow.id, outcome: "cancelled", session: nil,
        value: ["version": 2, "status": "cancelled"], retired: false)
    } else {
      rawTerminal = IOSCredentialOperationOwner.failure(flow.id, outcome.wireCode ?? "unavailable")
    }
    let terminal = FlutterStandardMethodCodec.sharedInstance()
      .encodeSuccessEnvelope(rawTerminal).count <= IOSCredentialWirePacket.maximumBytes
      ? rawTerminal
      : IOSCredentialOperationOwner.failure(flow.id, "unavailable")

    active = nil
    terminals.append((flow.id, terminal))
    if terminals.count > 8 { terminals.removeFirst() }

    let reply = flow.pendingReply
    flow.pendingReply = nil
    let waiters = flow.revocationWaiters
    flow.revocationWaiters.removeAll()

    // Rule 6: every ending with no waiting Flutter reply sends "operationRevoked".
    if reply == nil && !flow.revocationNotified && (!outcome.isCompleted || wasCancelled != nil || !finalConfirmed) {
      flow.revocationNotified = true
      let reason = outcome == .expired ? "expired" : Self.revocationReason(wasCancelled)
      effects.sendRevoked(flow.id, reason)
    }

    reply?(terminal)
    waiters.forEach { $0(terminal) }
    onSettlement()
  }

  private func applyResult(_ result: VaultLifecycleResult) {
    if Thread.isMainThread { applyResultOnMain(result) }
    else { DispatchQueue.main.async { [weak self] in self?.applyResultOnMain(result) } }
  }

  private func applyResultOnMain(_ result: VaultLifecycleResult) {
    effects.applyResult(result)
    sync()
  }
}
