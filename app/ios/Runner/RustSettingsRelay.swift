import Flutter
import Foundation

/// Thin Swift relay over `vault_settings_*` (biometric enable/disable and
/// signing-policy writes). Rust owns every decision: fallback eligibility,
/// bind/retire order, proof commands (2/3/33/4/10), deadline and outcome.
final class IOSRustSettingsRelay {
  typealias Reply = (Any?) -> Void
  typealias Schedule = (TimeInterval, @escaping () -> Void) -> () -> Void

  struct Effects {
    let readPolicy: (IOSWalletCredentialIdentity) throws -> (enrolled: Bool, policy: UInt32)
    let writePolicy: (IOSWalletCredentialIdentity, UInt32, @escaping () -> Bool) throws -> Void
    let evaluateBiometric: (IOSWalletCredentialIdentity, UInt32, @escaping () -> Bool) -> (outcome: UInt32, domainState: Data?)
    let bindEnrollment: (IOSWalletCredentialIdentity, Data) throws -> Void
    let retireEnrollment: (IOSWalletCredentialIdentity) throws -> Void
    let readRoot: (@escaping (UnsafeBufferPointer<UInt8>) throws -> Void) throws -> Void
    let clock: () throws -> Data
    let safe: () -> Bool
    let sendRevoked: (String, String) -> Void
    let applyResult: (VaultLifecycleResult) -> Void
    let wake: () -> Void
    let onCompleted: (UInt32) -> Void
  }

  private final class ActiveFlow {
    let id: String
    let ticket: UInt64
    let operation: UInt32
    let work: IOSPrivateWorkRegistration
    let storageOwner: IOSVaultStorageGate.Owner?
    let storageUse: IOSVaultStorageGate.Use?
    let completion: (Result<Void, IOSVaultFailure>) -> Void
    var pendingReply: Reply?
    var revocationWaiters: [Reply] = []
    var revocationNotified = false
    var dispatchedRevision: UInt32 = 0
    var deferredPromptRevision: UInt32?
    var resumePrompt = false
    var settling = false
    var boundIdentity: IOSWalletCredentialIdentity?
    var pendingDomainState: Data?

    init(id: String, ticket: UInt64, operation: UInt32, work: IOSPrivateWorkRegistration,
         storageOwner: IOSVaultStorageGate.Owner?, storageUse: IOSVaultStorageGate.Use?,
         completion: @escaping (Result<Void, IOSVaultFailure>) -> Void, pendingReply: Reply?) {
      self.id = id; self.ticket = ticket; self.operation = operation; self.work = work
      self.storageOwner = storageOwner; self.storageUse = storageUse
      self.completion = completion; self.pendingReply = pendingReply
    }
  }

  private static let actionOrder: [UInt32] = [
    VAULT_SETTINGS_ACTION_POLICY_READ,
    VAULT_SETTINGS_ACTION_BIOMETRIC_PROMPT,
    VAULT_SETTINGS_ACTION_BIOMETRIC_BIND,
    VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT,
    VAULT_SETTINGS_ACTION_ROOT_READ,
    VAULT_SETTINGS_ACTION_PROBE,
    VAULT_SETTINGS_ACTION_STEP,
    VAULT_SETTINGS_ACTION_POLICY_WRITE,
    VAULT_SETTINGS_ACTION_RETIRE_ENROLLMENT,
    VAULT_SETTINGS_ACTION_CANCEL,
  ]

  private let worker: DispatchQueue
  private let biometricQueue = DispatchQueue(label: "com.keplr.vizor.vault.settings-biometric")
  private let workEffects: IOSPrivateWorkEffects
  private let storageGate: IOSVaultStorageGate
  private let nowMs: () -> UInt64
  private let schedule: Schedule
  private let effects: Effects
  private let onSettlement: () -> Void

  private let stateLock = NSLock()
  private var pendingPIN: IOSWalletPIN?
  private var cancelledTicket: UInt64 = 0
  private var activeCancelReason: UInt32?

  private var active: ActiveFlow?
  private var terminals: [(String, [String: Any])] = []
  private var cancelRetryTimer: (() -> Void)?
  private var scheduledRetryRevision: UInt32?
  private var syncing = false
  private var syncAgain = false

  init(
    worker: DispatchQueue,
    workEffects: IOSPrivateWorkEffects,
    storageGate: IOSVaultStorageGate,
    nowMs: @escaping () -> UInt64 = IOSMonotonicClock.milliseconds,
    schedule: @escaping Schedule = { delay, callback in
      let item = DispatchWorkItem(block: callback)
      DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
      return { item.cancel() }
    },
    effects: Effects,
    onSettlement: @escaping () -> Void = {}
  ) {
    self.worker = worker; self.workEffects = workEffects; self.storageGate = storageGate
    self.nowMs = nowMs; self.schedule = schedule; self.effects = effects
    self.onSettlement = onSettlement
  }

  deinit {
    cancelRetryTimer?()
    setPendingPIN(nil)
  }

  var isBusy: Bool { precondition(Thread.isMainThread); return active != nil }

  func owns(operation id: String) -> Bool {
    precondition(Thread.isMainThread)
    return active?.id == id || terminals.contains(where: { $0.0 == id })
  }

  private func setPendingPIN(_ next: IOSWalletPIN?) {
    stateLock.lock()
    let prev = pendingPIN
    pendingPIN = next
    stateLock.unlock()
    prev?.erase()
  }

  private func takePendingPIN() -> IOSWalletPIN? {
    stateLock.lock(); defer { stateLock.unlock() }
    let pin = pendingPIN; pendingPIN = nil; return pin
  }

  private func markCancelled(ticket: UInt64, reason: UInt32) {
    stateLock.lock()
    if cancelledTicket != ticket { cancelledTicket = ticket; activeCancelReason = reason }
    else if activeCancelReason == nil { activeCancelReason = reason }
    stateLock.unlock()
  }

  private func cancelReason(for ticket: UInt64) -> UInt32? {
    stateLock.lock(); defer { stateLock.unlock() }
    return cancelledTicket == ticket ? activeCancelReason : nil
  }

  private func clearRetryTimer() {
    cancelRetryTimer?(); cancelRetryTimer = nil; scheduledRetryRevision = nil
  }

  private static func outcomeWireCode(_ outcome: UInt32) -> String {
    switch outcome {
    case VAULT_SETTINGS_OUTCOME_STALE, VAULT_SETTINGS_OUTCOME_STALE_OPERATION: return "staleOperation"
    case VAULT_SETTINGS_OUTCOME_BUSY: return "busy"
    case VAULT_SETTINGS_OUTCOME_INACTIVE: return "inactive"
    case VAULT_SETTINGS_OUTCOME_EXPIRED: return "expired"
    case VAULT_SETTINGS_OUTCOME_DENIED: return "denied"
    case VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN: return "cleanupUncertain"
    case VAULT_SETTINGS_OUTCOME_INVALID_REQUEST: return "invalidRequest"
    default: return "unavailable"
    }
  }

  private static func vaultFailure(_ outcome: UInt32) -> IOSVaultFailure {
    switch outcome {
    case VAULT_SETTINGS_OUTCOME_EXPIRED: return .expired
    case VAULT_SETTINGS_OUTCOME_INACTIVE: return .inactive
    case VAULT_SETTINGS_OUTCOME_BUSY: return .busy
    case VAULT_SETTINGS_OUTCOME_INVALID_REQUEST: return .invalidInput
    case VAULT_SETTINGS_OUTCOME_CANCELLED, VAULT_SETTINGS_OUTCOME_ABSENT,
         VAULT_SETTINGS_OUTCOME_STALE, VAULT_SETTINGS_OUTCOME_STALE_OPERATION: return .cancelled
    case VAULT_SETTINGS_OUTCOME_STORAGE, VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN: return .storage
    default: return .unavailable
    }
  }

  private static func retirementReason(_ reason: IOSPrivateWorkRetirement) -> UInt32 {
    switch reason {
    case .lock: return VAULT_SETTINGS_REASON_LOCK
    case .background, .inactive: return VAULT_SETTINGS_REASON_BACKGROUND
    case .unknown: return VAULT_SETTINGS_REASON_SELECTION_REPLACED
    case .live: return VAULT_SETTINGS_REASON_USER
    }
  }

  private static func revocationReason(_ reason: UInt32?) -> String {
    switch reason {
    case VAULT_SETTINGS_REASON_BACKGROUND: return "background"
    case VAULT_SETTINGS_REASON_LOCK: return "lock"
    case VAULT_SETTINGS_REASON_EXPIRED: return "expired"
    case VAULT_SETTINGS_REASON_SELECTION_REPLACED: return "selectionReplaced"
    case VAULT_SETTINGS_REASON_DETACHED: return "detached"
    case VAULT_SETTINGS_REASON_CAPTURE: return "capture"
    default: return "user"
    }
  }

  func begin(
    id: String,
    operation: UInt32,
    target: UInt32,
    session: Data,
    facts: UInt32,
    reply: @escaping Reply,
    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard active == nil else {
      reply(IOSCredentialOperationOwner.failure(id, "busy"))
      completion(.failure(.busy)); return
    }
    guard let clockData = try? effects.clock(), clockData.count == 24 else {
      reply(IOSCredentialOperationOwner.failure(id, "unavailable"))
      completion(.failure(.unavailable)); return
    }
    var beganTicket: UInt64 = 0
    guard let work = workEffects.begin(VAULT_WORK_CREDENTIAL, retire: { [weak self] reason in
      guard let self, beganTicket != 0 else { return }
      self.cancel(ticket: beganTicket, reason: Self.retirementReason(reason))
    }) else {
      reply(IOSCredentialOperationOwner.failure(id, "busy"))
      completion(.failure(.busy)); return
    }
    let ticket = work.ticket; beganTicket = ticket
    let owner: IOSVaultStorageGate.Owner
    let use: IOSVaultStorageGate.Use
    do {
      owner = try storageGate.reserveOwner()
      do { use = try owner.acquireUse() } catch { owner.close(); throw error }
    } catch {
      work.end(confirmed: true)
      let failure = (error as? IOSVaultFailure) ?? .busy
      reply(IOSCredentialOperationOwner.failure(id, failure == .busy ? "busy" : "unavailable"))
      completion(.failure(failure)); return
    }
    owner.privateWork = work
    let result = session.withUnsafeBytes { sessRaw in
      clockData.withUnsafeBytes { clockRaw in
        let s = sessRaw.bindMemory(to: UInt8.self)
        let c = clockRaw.bindMemory(to: UInt8.self)
        return vault_settings_begin(ticket, operation, target,
                                    s.baseAddress, s.count, nowMs(), facts,
                                    c.baseAddress, c.count)
      }
    }
    guard result.status == 0, result.reply == VAULT_SETTINGS_OUTCOME_NONE else {
      let confirmed = result.reply != VAULT_SETTINGS_OUTCOME_STORAGE && result.reply != VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN
      let outcome = result.status == 0 || !confirmed ? result.reply : VAULT_SETTINGS_OUTCOME_UNAVAILABLE
      if !confirmed { use.block() }
      use.close(); owner.close()
      work.end(confirmed: confirmed)
      reply(IOSCredentialOperationOwner.failure(id, confirmed ? Self.outcomeWireCode(outcome) : "cleanupUncertain"))
      completion(.failure(Self.vaultFailure(outcome))); return
    }
    stateLock.lock(); cancelledTicket = 0; activeCancelReason = nil; stateLock.unlock()
    setPendingPIN(nil); clearRetryTimer()
    active = ActiveFlow(id: id, ticket: ticket, operation: operation, work: work,
                        storageOwner: owner, storageUse: use,
                        completion: completion, pendingReply: reply)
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
    if method == "revoke" {
      if let terminal = terminals.first(where: { $0.0 == id })?.1 { reply(terminal); return }
      guard let flow = active, flow.id == id else {
        reply(IOSCredentialOperationOwner.donePayload(id, outcome: "absent", selectionSession: nil, value: nil, retired: false))
        return
      }
      flow.revocationWaiters.append(reply)
      cancel(ticket: flow.ticket, reason: VAULT_SETTINGS_REASON_USER)
      return
    }
    guard let flow = active, flow.id == id, !flow.settling, cancelReason(for: flow.ticket) == nil else {
      reply(IOSCredentialOperationOwner.failure(id, "staleOperation")); return
    }
    guard flow.pendingReply == nil else {
      reply(IOSCredentialOperationOwner.failure(id, "busy")); return
    }
    guard method == "verify",
          Set(fields.keys) == ["version", "operation", "token", "method", "primary", "confirmation"],
          case .null? = fields["confirmation"],
          let methodName = packet.string(fields["method"], maximum: 8),
          methodName == "pin" || methodName == "password" else {
      reply(IOSCredentialOperationOwner.failure(id, "invalidRequest")); return
    }
    let tokenBytes = IOSWalletBytes(count: 32)
    defer { tokenBytes.erase() }
    guard packet.withInput(fields["token"], { bytes -> Bool? in
      guard bytes.count == 32, let base = bytes.baseAddress else { return false }
      tokenBytes.pointer.update(from: base, count: 32); return true
    }) == true else {
      reply(IOSCredentialOperationOwner.failure(id, "invalidRequest")); return
    }
    let credMethod: IOSWalletCredentialMethod = methodName == "pin" ? .pin : .password
    guard let ownedPIN = packet.withInput(fields["primary"], {
      IOSWalletPIN.adoptingASCII($0, method: credMethod)
    }) else {
      reply(IOSCredentialOperationOwner.failure(id, "invalidRequest")); return
    }
    guard effects.safe() else {
      ownedPIN.erase(); flow.pendingReply = reply; flow.resumePrompt = true; return
    }
    setPendingPIN(ownedPIN)
    flow.pendingReply = reply
    let res = vault_settings_submit(flow.ticket, tokenBytes.pointer, 32, nowMs())
    if res.status != 0 || res.reply != VAULT_SETTINGS_OUTCOME_NONE {
      setPendingPIN(nil)
      cancel(ticket: flow.ticket, reason: VAULT_SETTINGS_REASON_USER); return
    }
    applyResultOnMain(res)
  }

  func cancel(reason: UInt32) {
    precondition(Thread.isMainThread)
    if let flow = active { cancel(ticket: flow.ticket, reason: reason) }
  }

  private func cancel(ticket: UInt64, reason: UInt32) {
    precondition(Thread.isMainThread)
    guard let flow = active, flow.ticket == ticket else { return }
    markCancelled(ticket: ticket, reason: reason)
    let sendReason = cancelReason(for: ticket) ?? reason
    setPendingPIN(nil); clearRetryTimer()
    if flow.pendingReply == nil && !flow.revocationNotified && !flow.settling {
      flow.revocationNotified = true
      effects.sendRevoked(flow.id, Self.revocationReason(sendReason))
    }
    let nowMs = self.nowMs
    worker.async { [weak self] in
      self?.applyResult(vault_settings_cancel(ticket, sendReason, nowMs()))
    }
  }

  func resume() {
    precondition(Thread.isMainThread)
    guard let flow = active, effects.safe() else { return }
    if flow.resumePrompt { flow.resumePrompt = false; publishPrompt(flow, revision: flow.dispatchedRevision); return }
    if flow.deferredPromptRevision != nil { sync() }
  }

  func sync() {
    precondition(Thread.isMainThread)
    if syncing { syncAgain = true; return }
    syncing = true; defer { syncing = false }
    repeat {
      syncAgain = false
      guard let flow = active, !flow.settling else { break }
      let snap = vault_settings_snapshot(flow.ticket)
      if snap.ticket != flow.ticket {
        markCancelled(ticket: flow.ticket, reason: VAULT_SETTINGS_REASON_SELECTION_REPLACED)
        setPendingPIN(nil); clearRetryTimer()
        finalizeOnMain(flow, outcome: VAULT_SETTINGS_OUTCOME_ABSENT, revision: 0)
        break
      }
      if (snap.flags & VAULT_SETTINGS_FLAG_RELEASE_PENDING) != 0 {
        setPendingPIN(nil); clearRetryTimer(); break
      }
      if snap.outcome != VAULT_SETTINGS_OUTCOME_NONE {
        setPendingPIN(nil); clearRetryTimer()
        finalizeOnMain(flow, outcome: snap.outcome, revision: snap.revision)
        break
      }
      guard snap.action != 0 else { break }
      if snap.retry_delay_ms > 0 {
        if scheduledRetryRevision != snap.revision {
          clearRetryTimer(); scheduledRetryRevision = snap.revision
          cancelRetryTimer = schedule(Double(snap.retry_delay_ms) / 1000.0) { [weak self] in
            guard let self else { return }
            self.scheduledRetryRevision = nil; self.cancelRetryTimer = nil
            self.effects.wake(); self.sync()
          }
        }
        break
      }
      clearRetryTimer()
      if flow.dispatchedRevision == snap.revision { break }
      if snap.action == VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT && !effects.safe() {
        flow.deferredPromptRevision = snap.revision; break
      }
      flow.deferredPromptRevision = nil
      flow.dispatchedRevision = snap.revision
      for bit in Self.actionOrder where (snap.action & bit) != 0 {
        runAction(flow, snap: snap, bit: bit)
      }
    } while syncAgain
  }

  // Claim the exact Rust revision before touching Keychain. A late worker
  // may see a different action after cancellation and must not perform it.
  private func claim(_ kind: UInt32, ticket: UInt64, revision: UInt32,
                     identity: IOSWalletCredentialIdentity? = nil, target: UInt32? = nil) -> Bool {
    let work = vault_settings_work(ticket)
    defer { vault_mobile_free(work.bytes) }
    guard work.status == 0, work.work == kind, work.revision == revision else {
      applyResult(vault_settings_cancel(ticket, VAULT_SETTINGS_REASON_USER, nowMs()))
      return false
    }
    if kind == VAULT_SETTINGS_WORK_ROOT_READ && work.bytes.len == 0 { return true }
    if let identity, let p = work.bytes.data, work.bytes.len == (target == nil ? 17 : 18),
       (try? IOSWalletCredentialIdentity(UnsafeBufferPointer(start: p, count: 17))) == identity,
       target == nil || UInt32(p[17]) == target { return true }
    reportWork(ticket: ticket, work: kind, status: VAULT_SETTINGS_WORK_RESULT_FAILED, revision: revision)
    return false
  }

  private func reportWork(ticket: UInt64, work: UInt32, status: UInt32, revision: UInt32,
                          bytes: UnsafeBufferPointer<UInt8>? = nil) {
    applyResult(vault_settings_work_done(
      ticket, work, status, revision, bytes?.baseAddress, bytes?.count ?? 0, nowMs()
    ))
  }

  private func runAction(_ flow: ActiveFlow, snap: VaultSettingsSnapshot, bit: UInt32) {
    let ticket = snap.ticket, revision = snap.revision
    switch bit {
    case VAULT_SETTINGS_ACTION_POLICY_READ:
      worker.async { [weak self] in
        guard let self else { return }
        let work = vault_settings_work(ticket)
        defer { vault_mobile_free(work.bytes) }
        guard work.status == 0, work.work == VAULT_SETTINGS_WORK_POLICY_READ,
              work.revision == revision else {
          self.applyResult(vault_settings_cancel(ticket, VAULT_SETTINGS_REASON_USER, self.nowMs())); return
        }
        guard work.bytes.len == 17, let p = work.bytes.data,
              let identity = try? IOSWalletCredentialIdentity(UnsafeBufferPointer(start: p, count: 17)) else {
          self.reportWork(ticket: ticket, work: VAULT_SETTINGS_WORK_POLICY_READ,
                          status: VAULT_SETTINGS_WORK_RESULT_FAILED, revision: revision); return
        }
        DispatchQueue.main.async { [weak flow] in flow?.boundIdentity = identity }
        do {
          let (enrolled, policy) = try self.effects.readPolicy(identity)
          let out: [UInt8] = [enrolled ? 1 : 0, UInt8(policy)]
          out.withUnsafeBufferPointer { buf in
            self.reportWork(ticket: ticket, work: VAULT_SETTINGS_WORK_POLICY_READ,
                            status: VAULT_SETTINGS_WORK_RESULT_OK, revision: revision, bytes: buf)
          }
        } catch {
          self.reportWork(ticket: ticket, work: VAULT_SETTINGS_WORK_POLICY_READ,
                          status: VAULT_SETTINGS_WORK_RESULT_FAILED, revision: revision)
        }
      }
    case VAULT_SETTINGS_ACTION_BIOMETRIC_PROMPT:
      guard let identity = flow.boundIdentity else {
        worker.async { [weak self] in
          guard let self else { return }
          self.applyResult(vault_settings_biometric_done(ticket, revision, VAULT_SETTINGS_BIOMETRIC_STORAGE, self.nowMs()))
        }
        return
      }
      let op = flow.operation
      biometricQueue.async { [weak self] in
        guard let self else { return }
        let res = self.effects.evaluateBiometric(identity, op) { [weak self] in
          self?.cancelReason(for: ticket) == nil
        }
        DispatchQueue.main.async { [weak flow] in flow?.pendingDomainState = res.domainState }
        self.applyResult(vault_settings_biometric_done(ticket, revision, res.outcome, self.nowMs()))
      }
    case VAULT_SETTINGS_ACTION_BIOMETRIC_BIND:
      let identity = flow.boundIdentity, domainState = flow.pendingDomainState
      worker.async { [weak self] in
        guard let self, self.claim(VAULT_SETTINGS_WORK_BIOMETRIC_BIND, ticket: ticket,
                                   revision: revision, identity: identity), let identity else { return }
        guard let domainState, self.cancelReason(for: ticket) == nil else {
          self.reportWork(ticket: ticket, work: VAULT_SETTINGS_WORK_BIOMETRIC_BIND,
                          status: VAULT_SETTINGS_WORK_RESULT_FAILED, revision: revision); return
        }
        do {
          try self.effects.bindEnrollment(identity, domainState)
          self.reportWork(ticket: ticket, work: VAULT_SETTINGS_WORK_BIOMETRIC_BIND,
                          status: VAULT_SETTINGS_WORK_RESULT_OK, revision: revision)
        } catch {
          // A partial write can leave either half of the enrollment behind.
          let status: UInt32
          do { try self.effects.retireEnrollment(identity); status = VAULT_SETTINGS_WORK_RESULT_FAILED }
          catch { self.storageGate.block(); status = VAULT_SETTINGS_WORK_RESULT_UNCERTAIN }
          self.reportWork(ticket: ticket, work: VAULT_SETTINGS_WORK_BIOMETRIC_BIND,
                          status: status, revision: revision)
        }
      }
    case VAULT_SETTINGS_ACTION_CREDENTIAL_PROMPT:
      setPendingPIN(nil); publishPrompt(flow, revision: revision)
    case VAULT_SETTINGS_ACTION_ROOT_READ:
      worker.async { [weak self] in
        guard let self, self.claim(VAULT_SETTINGS_WORK_ROOT_READ, ticket: ticket, revision: revision) else { return }
        var sent = false
        do {
          try self.effects.readRoot { root in
            sent = true
            self.reportWork(ticket: ticket, work: VAULT_SETTINGS_WORK_ROOT_READ,
                            status: VAULT_SETTINGS_WORK_RESULT_OK, revision: revision, bytes: root)
          }
        } catch {
          if !sent {
            self.reportWork(ticket: ticket, work: VAULT_SETTINGS_WORK_ROOT_READ,
                            status: VAULT_SETTINGS_WORK_RESULT_FAILED, revision: revision)
          }
        }
      }
    case VAULT_SETTINGS_ACTION_PROBE:
      worker.async { [weak self] in
        guard let self else { return }
        guard let pin = self.takePendingPIN(), pin.isComplete else {
          self.applyResult(vault_settings_cancel(ticket, VAULT_SETTINGS_REASON_USER, self.nowMs())); return
        }
        let result = pin.withBytes { buf in
          vault_settings_probe(ticket, buf.baseAddress, buf.count, self.nowMs())
        }
        let after = vault_settings_snapshot(ticket)
        let keep = after.ticket == ticket && after.outcome == VAULT_SETTINGS_OUTCOME_NONE &&
          (after.action & VAULT_SETTINGS_ACTION_PROBE) != 0 && self.cancelReason(for: ticket) == nil
        if keep {
          self.stateLock.lock()
          if self.pendingPIN == nil && self.cancelledTicket != ticket { self.pendingPIN = pin }
          else { pin.erase() }
          self.stateLock.unlock()
        } else { pin.erase() }
        self.applyResult(result)
      }
    case VAULT_SETTINGS_ACTION_STEP:
      worker.async { [weak self] in
        guard let self else { return }
        self.applyResult(vault_settings_step(ticket, self.nowMs()))
      }
    case VAULT_SETTINGS_ACTION_POLICY_WRITE:
      let target = snap.target
      let identity = flow.boundIdentity
      worker.async { [weak self] in
        guard let self, self.claim(VAULT_SETTINGS_WORK_POLICY_WRITE, ticket: ticket, revision: revision,
                                   identity: identity, target: target), let identity else { return }
        do {
          try self.effects.writePolicy(identity, target) { [weak self] in
            self?.cancelReason(for: ticket) == nil
          }
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
          if CoverageDevice.interruptPolicy {
            DispatchQueue.main.sync { self.cancel(reason: VAULT_SETTINGS_REASON_USER) }
            CoverageDevice.post("interrupted")
          }
    #endif
          self.reportWork(ticket: ticket, work: VAULT_SETTINGS_WORK_POLICY_WRITE,
                          status: VAULT_SETTINGS_WORK_RESULT_OK, revision: revision)
        } catch {
          self.reportWork(ticket: ticket, work: VAULT_SETTINGS_WORK_POLICY_WRITE,
                          status: VAULT_SETTINGS_WORK_RESULT_FAILED, revision: revision)
        }
      }
    case VAULT_SETTINGS_ACTION_RETIRE_ENROLLMENT:
      let identity = flow.boundIdentity
      worker.async { [weak self] in
        guard let self, self.claim(VAULT_SETTINGS_WORK_BIOMETRIC_RETIRE, ticket: ticket, revision: revision,
                                   identity: identity), let identity else { return }
        do {
          try self.effects.retireEnrollment(identity)
          self.reportWork(ticket: ticket, work: VAULT_SETTINGS_WORK_BIOMETRIC_RETIRE,
                          status: VAULT_SETTINGS_WORK_RESULT_OK, revision: revision)
        } catch {
          self.reportWork(ticket: ticket, work: VAULT_SETTINGS_WORK_BIOMETRIC_RETIRE,
                          status: VAULT_SETTINGS_WORK_RESULT_FAILED, revision: revision)
        }
      }
    case VAULT_SETTINGS_ACTION_CANCEL:
      markCancelled(ticket: ticket, reason: VAULT_SETTINGS_REASON_USER)
      setPendingPIN(nil)
      let reason = cancelReason(for: ticket) ?? VAULT_SETTINGS_REASON_USER
      worker.async { [weak self] in
        guard let self else { return }
        self.applyResult(vault_settings_cancel(ticket, reason, self.nowMs()))
      }
    default: break
    }
  }

  private func publishPrompt(_ flow: ActiveFlow, revision: UInt32) {
    let prompt = vault_settings_prompt(flow.ticket)
    let method = prompt.method == VAULT_CREDENTIAL_METHOD_PASSWORD ? "password" : "pin"
    let feedback: String
    switch prompt.feedback {
    case VAULT_SETTINGS_FEEDBACK_MISMATCH, VAULT_SETTINGS_FEEDBACK_DELAYED: feedback = "mismatch"
    case VAULT_SETTINGS_FEEDBACK_DUPLICATE: feedback = "duplicate"
    default: feedback = "none"
    }
    guard let reply = flow.pendingReply else {
      cancel(ticket: flow.ticket, reason: VAULT_SETTINGS_REASON_USER); return
    }
    let token = IOSWalletBytes(count: 32); defer { token.erase() }
    guard vault_settings_token(flow.ticket, token.pointer) == 0 else {
      cancel(ticket: flow.ticket, reason: VAULT_SETTINGS_REASON_USER); return
    }
    flow.pendingReply = nil
    reply([
      "version": 1, "operation": flow.id, "next": "needCredential",
      "purpose": "authorize", "method": method,
      "remainingDelayMs": Int(min(prompt.delay_ms, 3_600_000)),
      "feedback": feedback,
      "token": FlutterStandardTypedData(bytes: token.transportCopy()),
    ])
    applyResultOnMain(vault_settings_ack_action(flow.ticket, revision, nowMs()))
  }

  private func finalizeOnMain(_ flow: ActiveFlow, outcome: UInt32, revision: UInt32) {
    guard active === flow, !flow.settling else { return }
    flow.settling = true
    setPendingPIN(nil); clearRetryTimer()
    if revision != 0 { _ = vault_settings_ack_action(flow.ticket, revision, nowMs()) }
    let confirmed = outcome != VAULT_SETTINGS_OUTCOME_STORAGE && outcome != VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN
    if !confirmed { flow.storageUse?.block() }
    flow.storageUse?.close()
    flow.storageOwner?.close()
    let workSettled = flow.work.end(confirmed: confirmed)
    let finalConfirmed = confirmed && workSettled
    active = nil
    let terminal: [String: Any]
    let result: Result<Void, IOSVaultFailure>
    if !finalConfirmed {
      terminal = IOSCredentialOperationOwner.failure(flow.id, "cleanupUncertain")
      result = .failure(.storage)
    } else if outcome == VAULT_SETTINGS_OUTCOME_COMPLETED {
      effects.onCompleted(flow.operation)
      terminal = IOSCredentialOperationOwner.donePayload(
        flow.id, outcome: "completed", selectionSession: nil,
        value: ["version": 1, "status": "configured"], retired: false)
      result = .success(())
    } else if outcome == VAULT_SETTINGS_OUTCOME_CANCELLED || outcome == VAULT_SETTINGS_OUTCOME_ABSENT {
      terminal = IOSCredentialOperationOwner.donePayload(
        flow.id, outcome: "cancelled", selectionSession: nil, value: nil, retired: false)
      result = .failure(.cancelled)
    } else {
      terminal = IOSCredentialOperationOwner.failure(flow.id, Self.outcomeWireCode(outcome))
      result = .failure(Self.vaultFailure(outcome))
    }
    terminals.append((flow.id, terminal))
    if terminals.count > 8 { terminals.removeFirst() }
    let reply = flow.pendingReply; flow.pendingReply = nil
    let waiters = flow.revocationWaiters; flow.revocationWaiters.removeAll()
    if reply == nil && !flow.revocationNotified && outcome != VAULT_SETTINGS_OUTCOME_COMPLETED {
      flow.revocationNotified = true
      effects.sendRevoked(flow.id, outcome == VAULT_SETTINGS_OUTCOME_EXPIRED ? "expired" : "user")
    }
    reply?(terminal)
    waiters.forEach { $0(terminal) }
    flow.completion(result)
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

/// Thin Swift relay over `vault_presentation_write_*`.
/// Rust owns commands 12/33/4/11, fences and readback; Swift supplies the root
/// and displays the readback. Outcome 11 (CHANGED) is durable, not a failure.
final class IOSRustPresentationRelay {
  struct Effects {
    let readRoot: (@escaping (UnsafeBufferPointer<UInt8>) throws -> Void) throws -> Void
    let readPresentation: () throws -> IOSWalletPresentation
    let clock: () throws -> Data
    let applyResult: (VaultLifecycleResult) -> Void
    let wake: () -> Void
  }

  private final class ActiveFlow {
    let ticket: UInt64
    let work: IOSPrivateWorkRegistration
    let storageOwner: IOSVaultStorageGate.Owner
    let storageUse: IOSVaultStorageGate.Use
    let completion: (Result<IOSWalletPresentation, IOSVaultFailure>) -> Void
    var dispatchedRevision: UInt32 = 0
    var settling = false
    init(ticket: UInt64, work: IOSPrivateWorkRegistration,
         storageOwner: IOSVaultStorageGate.Owner, storageUse: IOSVaultStorageGate.Use,
         completion: @escaping (Result<IOSWalletPresentation, IOSVaultFailure>) -> Void) {
      self.ticket = ticket; self.work = work
      self.storageOwner = storageOwner; self.storageUse = storageUse; self.completion = completion
    }
  }

  private let worker: DispatchQueue
  private let workEffects: IOSPrivateWorkEffects
  private let storageGate: IOSVaultStorageGate
  private let nowMs: () -> UInt64
  private let effects: Effects
  private var active: ActiveFlow?
  private var cancelRetryTimer: (() -> Void)?
  private var scheduledRetryRevision: UInt32?
  private var syncing = false
  private var syncAgain = false

  init(worker: DispatchQueue, workEffects: IOSPrivateWorkEffects, storageGate: IOSVaultStorageGate,
       nowMs: @escaping () -> UInt64 = IOSMonotonicClock.milliseconds, effects: Effects) {
    self.worker = worker; self.workEffects = workEffects; self.storageGate = storageGate
    self.nowMs = nowMs; self.effects = effects
  }

  deinit { cancelRetryTimer?() }
  var isBusy: Bool { precondition(Thread.isMainThread); return active != nil }

  func begin(
    name: String?, avatar: UInt8?, session: IOSWalletSelectionSession, facts: UInt32,
    completion: @escaping (Result<IOSWalletPresentation, IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard active == nil else { completion(.failure(.busy)); return }
    guard let clockData = try? effects.clock(), clockData.count == 24 else {
      completion(.failure(.unavailable)); return
    }
    var beganTicket: UInt64 = 0
    guard let work = workEffects.begin(VAULT_WORK_CREDENTIAL, retire: { [weak self] _ in
      guard let self, beganTicket != 0 else { return }
      self.cancel(ticket: beganTicket, reason: VAULT_PRESENTATION_WRITE_REASON_LOCK)
    }) else { completion(.failure(.busy)); return }
    let ticket = work.ticket; beganTicket = ticket
    let owner: IOSVaultStorageGate.Owner
    let use: IOSVaultStorageGate.Use
    do {
      owner = try storageGate.reserveOwner()
      do { use = try owner.acquireUse() } catch { owner.close(); throw error }
    } catch {
      work.end(confirmed: true)
      completion(.failure((error as? IOSVaultFailure) ?? .busy)); return
    }
    owner.privateWork = work
    let sessionData = session.bytes
    let nameData = (name ?? "").data(using: .utf8) ?? Data()
    let avatarByte = UInt32(avatar ?? 0)
    let res = sessionData.withUnsafeBytes { sessRaw in
      nameData.withUnsafeBytes { nameRaw in
        clockData.withUnsafeBytes { clockRaw in
          let s = sessRaw.bindMemory(to: UInt8.self)
          let n = nameRaw.bindMemory(to: UInt8.self)
          let c = clockRaw.bindMemory(to: UInt8.self)
          return vault_presentation_write_begin(
            ticket, s.baseAddress, s.count,
            name == nil ? nil : n.baseAddress, name == nil ? 0 : n.count,
            avatarByte, nowMs(), facts, c.baseAddress, c.count)
        }
      }
    }
    guard res.status == 0, res.reply == VAULT_PRESENTATION_WRITE_OUTCOME_NONE else {
      let confirmed = res.reply != VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE && res.reply != VAULT_PRESENTATION_WRITE_OUTCOME_CLEANUP_UNCERTAIN
      if !confirmed { use.block() }
      use.close(); owner.close()
      work.end(confirmed: confirmed)
      let invalid = res.status == VaultStatusCode.invalidInput &&
        res.reply == VAULT_PRESENTATION_WRITE_OUTCOME_INVALID_REQUEST
      completion(.failure(Self.failure(res.status == 0 || invalid ? res.reply : VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE)))
      return
    }
    active = ActiveFlow(ticket: ticket, work: work, storageOwner: owner, storageUse: use, completion: completion)
    applyResultOnMain(res)
  }

  func cancel(reason: UInt32) {
    precondition(Thread.isMainThread)
    if let flow = active { cancel(ticket: flow.ticket, reason: reason) }
  }

  private func cancel(ticket: UInt64, reason: UInt32) {
    worker.async { [weak self] in
      guard let self else { return }
      self.applyResult(vault_presentation_write_cancel(ticket, reason, self.nowMs()))
    }
  }

  func sync() {
    precondition(Thread.isMainThread)
    if syncing { syncAgain = true; return }
    syncing = true; defer { syncing = false }
    repeat {
      syncAgain = false
      guard let flow = active, !flow.settling else { break }
      let snap = vault_presentation_write_snapshot(flow.ticket)
      if snap.ticket != flow.ticket {
        finalizeOnMain(flow, outcome: VAULT_PRESENTATION_WRITE_OUTCOME_ABSENT, revision: 0); break
      }
      if (snap.flags & VAULT_PRESENTATION_WRITE_FLAG_RELEASE_PENDING) != 0 {
        cancelRetryTimer?(); cancelRetryTimer = nil; scheduledRetryRevision = nil; break
      }
      if snap.outcome != VAULT_PRESENTATION_WRITE_OUTCOME_NONE {
        finalizeOnMain(flow, outcome: snap.outcome, revision: snap.revision); break
      }
      guard snap.action != 0 else { break }
      if snap.retry_delay_ms > 0 {
        if scheduledRetryRevision != snap.revision {
          cancelRetryTimer?(); scheduledRetryRevision = snap.revision
          let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.scheduledRetryRevision = nil; self.cancelRetryTimer = nil
            self.effects.wake(); self.sync()
          }
          cancelRetryTimer = { item.cancel() }
          DispatchQueue.main.asyncAfter(deadline: .now() + Double(snap.retry_delay_ms) / 1000.0, execute: item)
        }
        break
      }
      cancelRetryTimer?(); cancelRetryTimer = nil; scheduledRetryRevision = nil
      if flow.dispatchedRevision == snap.revision { break }
      flow.dispatchedRevision = snap.revision
      let ticket = snap.ticket, revision = snap.revision
      if (snap.action & VAULT_PRESENTATION_WRITE_ACTION_ROOT_READ) != 0 {
        worker.async { [weak self] in
          guard let self else { return }
          var sent = false
          do {
            try self.effects.readRoot { root in
              sent = true
              self.applyResult(vault_presentation_write_work_done(
                ticket, VAULT_PRESENTATION_WRITE_WORK_ROOT_READ,
                VAULT_PRESENTATION_WRITE_WORK_RESULT_OK, revision,
                root.baseAddress, root.count, self.nowMs()))
            }
          } catch {
            if !sent {
              self.applyResult(vault_presentation_write_work_done(
                ticket, VAULT_PRESENTATION_WRITE_WORK_ROOT_READ,
                VAULT_PRESENTATION_WRITE_WORK_RESULT_FAILED, revision,
                nil, 0, self.nowMs()))
            }
          }
        }
      } else if (snap.action & VAULT_PRESENTATION_WRITE_ACTION_STEP) != 0 {
        worker.async { [weak self] in
          guard let self else { return }
          self.applyResult(vault_presentation_write_step(ticket, self.nowMs()))
        }
      } else if (snap.action & VAULT_PRESENTATION_WRITE_ACTION_CANCEL) != 0 {
        cancel(ticket: ticket, reason: VAULT_PRESENTATION_WRITE_REASON_USER)
      }
    } while syncAgain
  }

  private static func failure(_ outcome: UInt32) -> IOSVaultFailure {
    switch outcome {
    case VAULT_PRESENTATION_WRITE_OUTCOME_EXPIRED: return .expired
    case VAULT_PRESENTATION_WRITE_OUTCOME_INACTIVE: return .inactive
    case VAULT_PRESENTATION_WRITE_OUTCOME_BUSY: return .busy
    case VAULT_PRESENTATION_WRITE_OUTCOME_INVALID_REQUEST: return .invalidInput
    case VAULT_PRESENTATION_WRITE_OUTCOME_CANCELLED,
         VAULT_PRESENTATION_WRITE_OUTCOME_ABSENT,
         VAULT_PRESENTATION_WRITE_OUTCOME_STALE: return .cancelled
    default: return .storage
    }
  }

  private func finalizeOnMain(_ flow: ActiveFlow, outcome: UInt32, revision: UInt32) {
    guard active === flow, !flow.settling else { return }
    flow.settling = true
    cancelRetryTimer?(); cancelRetryTimer = nil; scheduledRetryRevision = nil
    if revision != 0 { _ = vault_presentation_write_ack_action(flow.ticket, revision, nowMs()) }
    let confirmed = outcome != VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE && outcome != VAULT_PRESENTATION_WRITE_OUTCOME_CLEANUP_UNCERTAIN
    if !confirmed { flow.storageUse.block() }
    flow.storageUse.close(); flow.storageOwner.close()
    let settled = flow.work.end(confirmed: confirmed)
    active = nil
    if !confirmed || !settled { flow.completion(.failure(.storage)); return }
    if outcome == VAULT_PRESENTATION_WRITE_OUTCOME_COMPLETED ||
       outcome == VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED {
      if let saved = try? effects.readPresentation() {
        flow.completion(.success(saved))
      } else if outcome == VAULT_PRESENTATION_WRITE_OUTCOME_CHANGED {
        // Durable write committed; readback unavailable until unlock.
        flow.completion(.failure(.cancelled))
      } else {
        flow.completion(.failure(.storage))
      }
    } else {
      flow.completion(.failure(Self.failure(outcome)))
    }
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
