import Flutter
import Foundation

/// Thin Swift relay over the `vault_credential_*` C ABI.
/// Rust owns every decision (admission, one-use token, retry/delay/deadline,
/// policy/biometric rules, commit/ACK order, outcome). Swift owns only OS
/// effects, queues, the relay's retry timer, the single PIN buffer owner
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
    let work: IOSPrivateWorkRegistration
    let storageOwner: IOSVaultStorageGate.Owner
    let storageUse: IOSVaultStorageGate.Use
    var pendingReply: Reply?
    var revocationWaiters: [Reply] = []
    var revocationNotified = false
    var deferredPromptRevision: UInt32?
    var dispatchedRevision: UInt32 = 0
    var settling = false
    var probeIdentity: IOSWalletCredentialIdentity?

    init(
      id: String,
      ticket: UInt64,
      work: IOSPrivateWorkRegistration,
      storageOwner: IOSVaultStorageGate.Owner,
      storageUse: IOSVaultStorageGate.Use,
      pendingReply: @escaping Reply
    ) {
      self.id = id
      self.ticket = ticket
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
  private let readSnapshot: (UInt64) -> VaultCredentialSnapshot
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
    readSnapshot: @escaping (UInt64) -> VaultCredentialSnapshot = { vault_credential_snapshot($0) },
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

  // MARK: - Rust ABI mappings (unknown codes never become success or "none")

  private static func isCompleted(_ outcome: UInt32) -> Bool {
    switch outcome {
    case VAULT_CREDENTIAL_OUTCOME_COMPLETED,
         VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED,
         VAULT_CREDENTIAL_OUTCOME_COMPLETED_RETIRED,
         VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED_RETIRED:
      return true
    default:
      return false
    }
  }

  private static func isRetired(_ outcome: UInt32) -> Bool {
    outcome == VAULT_CREDENTIAL_OUTCOME_COMPLETED_RETIRED ||
      outcome == VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED_RETIRED
  }

  private static func outcomeWireCode(_ outcome: UInt32) -> String {
    switch outcome {
    case VAULT_CREDENTIAL_OUTCOME_STALE, VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION:
      return "staleOperation"
    case VAULT_CREDENTIAL_OUTCOME_BUSY: return "busy"
    case VAULT_CREDENTIAL_OUTCOME_INACTIVE: return "inactive"
    case VAULT_CREDENTIAL_OUTCOME_EXPIRED: return "expired"
    case VAULT_CREDENTIAL_OUTCOME_DENIED, VAULT_CREDENTIAL_OUTCOME_CONSUMED:
      return "denied"
    case VAULT_CREDENTIAL_OUTCOME_UNAVAILABLE_RETIRED:
      return "biometricPolicyChanged"
    case VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN:
      return "cleanupUncertain"
    case VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST, VAULT_CREDENTIAL_OUTCOME_INVALID_LEASE:
      return "invalidRequest"
    case VAULT_CREDENTIAL_OUTCOME_CUSTODY_MISSING: return "custodyMissing"
    case VAULT_CREDENTIAL_OUTCOME_CUSTODY_CORRUPT: return "custodyCorrupt"
    default: return "unavailable"
    }
  }

  private static func feedbackWire(_ raw: UInt32) -> String? {
    switch raw {
    case VAULT_CREDENTIAL_FEEDBACK_NONE: return "none"
    case VAULT_CREDENTIAL_FEEDBACK_MISMATCH, VAULT_CREDENTIAL_FEEDBACK_DELAYED:
      return "mismatch"
    case VAULT_CREDENTIAL_FEEDBACK_CONFIRMATION_MISMATCH:
      return "confirmationMismatch"
    case VAULT_CREDENTIAL_FEEDBACK_DUPLICATE: return "duplicate"
    case VAULT_CREDENTIAL_FEEDBACK_BIOMETRIC_CANCELLED: return "biometricCancelled"
    case VAULT_CREDENTIAL_FEEDBACK_FACE_ID_UNAVAILABLE: return "faceIDUnavailable"
    case VAULT_CREDENTIAL_FEEDBACK_TOUCH_ID_UNAVAILABLE: return "touchIDUnavailable"
    case VAULT_CREDENTIAL_FEEDBACK_BIOMETRICS_UNAVAILABLE: return "biometricsUnavailable"
    case VAULT_CREDENTIAL_FEEDBACK_BIOMETRICS_LOCKED_OUT: return "biometricsLockedOut"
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

  private static func donePayload(
    _ id: String,
    outcome: String,
    session: String? = nil,
    value: [String: Any]? = nil,
    retired: Bool = false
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

  // MARK: - Single PIN buffer and cancel state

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

  // MARK: - Flow start and channel entry

  func beginUnlock(id: String, facts: UInt32, reply: @escaping Reply) {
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
    guard let clockData = try? effects.clock(), clockData.count == 24 else {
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
        ticket, VAULT_CREDENTIAL_KIND_UNLOCK, VAULT_CREDENTIAL_PURPOSE_UNLOCK, 0,
        VAULT_CREDENTIAL_METHOD_PIN, nil, 0, nil, 0, nowMs(), facts, 0,
        buf.baseAddress, buf.count
      )
    }
    guard result.status == 0, result.reply == VAULT_CREDENTIAL_OUTCOME_NONE else {
      let code = result.status == 0 ? Self.outcomeWireCode(result.reply) : "unavailable"
      work.end(confirmed: result.reply != VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN)
      reply(IOSCredentialOperationOwner.failure(id, code))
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
      id: id, ticket: ticket, work: work,
      storageOwner: storageOwner, storageUse: storageUse, pendingReply: reply
    )
    applyResultOnMain(result)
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
        reply(Self.donePayload(id, outcome: "absent"))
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
    guard let flow = active, flow.id == id, !flow.settling, cancelReason(for: flow.ticket) == nil else {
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
    let credentialMethod: IOSWalletCredentialMethod = methodName == "pin" ? .pin : .password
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
    if result.status != 0 || result.reply != VAULT_CREDENTIAL_OUTCOME_NONE {
      erasePendingPIN()
      let waiter = flow.pendingReply
      flow.pendingReply = nil
      waiter?(IOSCredentialOperationOwner.failure(
        id, result.status == 0 ? Self.outcomeWireCode(result.reply) : "unavailable"
      ))
    }
    applyResultOnMain(result)
  }

  func cancel(reason: UInt32) {
    precondition(Thread.isMainThread)
    guard let flow = active else { return }
    cancel(ticket: flow.ticket, reason: reason)
  }

  private func cancel(ticket: UInt64, reason: UInt32) {
    precondition(Thread.isMainThread)
    guard let flow = active, flow.ticket == ticket else { return }
    markCancelled(ticket: ticket, reason: reason)
    let sendReason = cancelReason(for: ticket) ?? reason
    erasePendingPIN()
    clearRetryTimer()
    if flow.pendingReply == nil && !flow.revocationNotified && !flow.settling {
      flow.revocationNotified = true
      effects.sendRevoked(flow.id, Self.revocationReason(sendReason))
    }
    worker.async { [weak self] in
      guard let self else { return }
      self.applyResult(vault_credential_cancel(ticket, sendReason, self.nowMs()))
    }
  }

  func resume() {
    precondition(Thread.isMainThread)
    guard let flow = active, flow.deferredPromptRevision != nil, effects.safe() else { return }
    sync()
  }

  // MARK: - Rust snapshot driver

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
        finishOnWorker(flow, outcome: VAULT_CREDENTIAL_OUTCOME_ABSENT, revision: 0)
        break
      }
      // Rust cleanup worker still owns a release; outcome is not final yet.
      if (snap.flags & VAULT_CREDENTIAL_FLAG_RELEASE_PENDING) != 0 {
        erasePendingPIN()
        clearRetryTimer()
        break
      }
      if snap.outcome != VAULT_CREDENTIAL_OUTCOME_NONE {
        erasePendingPIN()
        clearRetryTimer()
        finishOnWorker(flow, outcome: snap.outcome, revision: snap.revision)
        break
      }
      guard snap.action != 0 else { break }
      if snap.retry_delay_ms > 0 {
        let key = (ticket: snap.ticket, revision: snap.revision)
        if scheduledRetryKey.map({ $0.ticket == key.ticket && $0.revision == key.revision }) != true {
          clearRetryTimer()
          scheduledRetryKey = key
          cancelRetryTimer = schedule(Double(snap.retry_delay_ms) / 1000.0) { [weak self] in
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
      if flow.dispatchedRevision == snap.revision { break }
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

  private func reportWorkDone(
    ticket: UInt64,
    work: UInt32,
    status: UInt32,
    revision: UInt32,
    bytes: UnsafeBufferPointer<UInt8>? = nil
  ) {
    applyResult(vault_credential_work_done(
      ticket, work, status, revision, bytes?.baseAddress, bytes?.count ?? 0, nowMs()
    ))
  }

  private func runAction(_ flow: ActiveFlow, snap: VaultCredentialSnapshot, bit: UInt32) {
    let ticket = snap.ticket
    let revision = snap.revision
    switch bit {
    case VAULT_CREDENTIAL_ACTION_PROMPT:
      erasePendingPIN()
      publishPrompt(flow, revision: revision)
    case VAULT_CREDENTIAL_ACTION_ROOT_READ:
      // Keep pendingPIN across ROOT_READ so PROBE can borrow it.
      worker.async { [weak self] in
        guard let self else { return }
        var sent = false
        do {
          try self.effects.readRoot { root in
            sent = true
            self.reportWorkDone(
              ticket: ticket, work: VAULT_CREDENTIAL_WORK_ROOT_READ,
              status: VAULT_CREDENTIAL_WORK_RESULT_OK, revision: revision, bytes: root
            )
          }
        } catch {
          if !sent {
            self.reportWorkDone(
              ticket: ticket, work: VAULT_CREDENTIAL_WORK_ROOT_READ,
              status: VAULT_CREDENTIAL_WORK_RESULT_FAILED, revision: revision
            )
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
          self.applyResult(vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, self.nowMs()))
          return
        }
        let result = pin.withBytes { bytes in
          vault_credential_probe(ticket, bytes.baseAddress, bytes.count, nil, 0, self.nowMs())
        }
        let after = self.readSnapshot(ticket)
        let keepForRetry = after.ticket == ticket &&
          after.outcome == VAULT_CREDENTIAL_OUTCOME_NONE &&
          (after.action & VAULT_CREDENTIAL_ACTION_PROBE) != 0
        if !keepForRetry { self.erasePendingPIN() }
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
              let pointer = work.bytes.data,
              let identity = try? IOSWalletCredentialIdentity(
                UnsafeBufferPointer(start: pointer, count: 17)
              ) else {
          self.reportWorkDone(
            ticket: ticket, work: VAULT_CREDENTIAL_WORK_POLICY_READ,
            status: VAULT_CREDENTIAL_WORK_RESULT_FAILED, revision: revision
          )
          return
        }
        DispatchQueue.main.async { [weak flow] in flow?.probeIdentity = identity }
        do {
          let (enrolled, policy) = try self.effects.readPolicy(identity)
          let payload: [UInt8] = [enrolled ? 1 : 0, UInt8(policy)]
          payload.withUnsafeBufferPointer { buf in
            self.reportWorkDone(
              ticket: ticket, work: VAULT_CREDENTIAL_WORK_POLICY_READ,
              status: VAULT_CREDENTIAL_WORK_RESULT_OK, revision: revision, bytes: buf
            )
          }
        } catch {
          self.reportWorkDone(
            ticket: ticket, work: VAULT_CREDENTIAL_WORK_POLICY_READ,
            status: VAULT_CREDENTIAL_WORK_RESULT_FAILED, revision: revision
          )
        }
      }
    case VAULT_CREDENTIAL_ACTION_BIOMETRIC:
      // Run LAContext on biometricQueue so cancel and Lock DRAIN are never blocked.
      guard let identity = flow.probeIdentity else {
        worker.async { [weak self] in
          guard let self else { return }
          self.applyResult(vault_credential_biometric_done(
            ticket, revision, VAULT_CREDENTIAL_BIOMETRIC_STORAGE, self.nowMs()
          ))
        }
        return
      }
      biometricQueue.async { [weak self] in
        guard let self else { return }
        let outcome = self.effects.evaluateBiometric(identity) { [weak self] in
          self?.cancelReason(for: ticket) == nil
        }
        self.applyResult(vault_credential_biometric_done(ticket, revision, outcome, self.nowMs()))
      }
    case VAULT_CREDENTIAL_ACTION_RETIRE_BIOMETRIC:
      let identity = flow.probeIdentity
      worker.async { [weak self] in
        guard let self else { return }
        let ok = identity.map { (try? self.effects.retireBiometric($0)) != nil } ?? false
        self.reportWorkDone(
          ticket: ticket, work: VAULT_CREDENTIAL_WORK_BIOMETRIC_RETIRE,
          status: ok ? VAULT_CREDENTIAL_WORK_RESULT_OK : VAULT_CREDENTIAL_WORK_RESULT_FAILED,
          revision: revision
        )
      }
    case VAULT_CREDENTIAL_ACTION_STEP:
      worker.async { [weak self] in
        guard let self else { return }
        self.applyResult(vault_credential_step(ticket, self.nowMs()))
      }
    case VAULT_CREDENTIAL_ACTION_CANCEL:
      erasePendingPIN()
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
    guard let purpose = Self.purposeWire(prompt.purpose),
          let method = Self.methodWire(prompt.method),
          let feedback = Self.feedbackWire(prompt.feedback),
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
    flow.pendingReply = nil
    reply([
      "version": 1,
      "operation": flow.id,
      "next": "needCredential",
      "purpose": purpose,
      "method": method,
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
    let wasCancelled = cancelReason(for: ticket)
    worker.async { [weak self] in
      guard let self else { return }
      var cleanupUncertain = outcome == VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN
      if Self.isCompleted(outcome) {
        let grant = IOSWalletBytes(count: 32)
        defer { grant.erase() }
        if vault_credential_take_grant(ticket, grant.pointer, self.nowMs()) == 0 {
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
          wasCancelled: wasCancelled, cleanupUncertain: cleanupUncertain
        )
      }
    }
  }

  #if DEBUG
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
      id: id, ticket: ticket, work: work,
      storageOwner: storageOwner, storageUse: storageUse, pendingReply: reply
    )
    sync()
  }
  #endif

  private func finalizeOnMain(
    _ flow: ActiveFlow,
    outcome: UInt32,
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
    } else if Self.isCompleted(outcome) {
      if wasCancelled != nil {
        rawTerminal = Self.donePayload(
          flow.id, outcome: "cancelled", value: ["version": 2, "status": "cancelled"]
        )
      } else if let payload = effects.unlockCompletedPayload() {
        rawTerminal = Self.donePayload(
          flow.id, outcome: "completed", session: effects.selectedSession(),
          value: payload, retired: Self.isRetired(outcome)
        )
      } else {
        rawTerminal = IOSCredentialOperationOwner.failure(flow.id, "unavailable")
      }
    } else if outcome == VAULT_CREDENTIAL_OUTCOME_CANCELLED ||
      outcome == VAULT_CREDENTIAL_OUTCOME_ABSENT {
      rawTerminal = Self.donePayload(
        flow.id, outcome: "cancelled", value: ["version": 2, "status": "cancelled"]
      )
    } else {
      rawTerminal = IOSCredentialOperationOwner.failure(flow.id, Self.outcomeWireCode(outcome))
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

    if reply == nil && !flow.revocationNotified &&
      (!Self.isCompleted(outcome) || wasCancelled != nil || !finalConfirmed) {
      flow.revocationNotified = true
      let reason = outcome == VAULT_CREDENTIAL_OUTCOME_EXPIRED
        ? "expired" : Self.revocationReason(wasCancelled)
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
