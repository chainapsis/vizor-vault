import Foundation

/// Delivers only specialized switch and reveal effects. Rust owns the common slot.
final class IOSRustProtectedRelay {
  struct Effects {
    let applyResult: (VaultLifecycleResult) -> Void
    let wake: () -> Void
    var observeOutcome: (UInt64, UInt32) -> Void = { _, _ in }
  }

  static let plainAccountRevealMaxBytes = 1536
  static let largeRevealMaxBytes = 96 * 1024

  private let nowMs: () -> UInt64
  private let effects: Effects
  private var activeSwitchTicket: UInt64 = 0
  private var activeRevealTicket: UInt64 = 0
  private var revealDispatchedRevision: UInt32 = 0
  private var switchDispatchedRevision: UInt32 = 0
  private var switchRetry: (() -> Void)?
  private var switchRetryDue = false
  private var onSwitchSnapshot: ((VaultSwitchSnapshot) -> Void)?
  private var onRevealSnapshot: ((VaultRevealSnapshot) -> Void)?
  private var cancelRetryTimer: (() -> Void)?
  private var scheduledRetryRevision: UInt32?
  private var syncing = false
  private var pendingOwners: UInt32 = 0

  init(
    nowMs: @escaping () -> UInt64 = IOSMonotonicClock.milliseconds,
    effects: Effects
  ) {
    self.nowMs = nowMs; self.effects = effects
  }

  deinit { cancelRetryTimer?() }

  var activeTicket: UInt64 { max(activeRevealTicket, activeSwitchTicket) }

  func beginSwitch(ticket: UInt64, target: UInt32, facts: UInt32,
                   onSnapshot: @escaping (VaultSwitchSnapshot) -> Void) -> VaultLifecycleResult {
    precondition(Thread.isMainThread)
    let res = vault_protected_switch_begin(ticket, target, nowMs(), facts)
    if res.status == 0 && res.ticket == ticket && res.reply == VAULT_PROTECTED_OUTCOME_NONE {
      activeSwitchTicket = ticket; switchDispatchedRevision = 0
      onSwitchSnapshot = onSnapshot; applyResultOnMain(res)
    }
    return res
  }
  func switchStep(ticket: UInt64, step: UInt32, status: UInt32) -> VaultLifecycleResult {
    let res = vault_protected_switch_step(ticket, step, status, nowMs()); applyResult(res); return res
  }
  /// The lifecycle drain can finish before Rust has collected a pending Lock.
  func settleSwitch(ticket: UInt64, lifecycleReply: UInt32, completion: @escaping (Bool) -> Void) {
    precondition(Thread.isMainThread)
    let snap = vault_protected_switch_snapshot(ticket)
    guard snap.ticket == ticket else { completion(false); return }
    let drained = lifecycleReply == VAULT_LIFECYCLE_REPLY_SETTLED
    if snap.phase == VAULT_SWITCH_PHASE_TERMINAL {
      completion(drained && snap.flags & VAULT_SWITCH_FLAG_RELEASE_PENDING == 0 && activeSwitchTicket != ticket)
      return
    }
    guard activeSwitchTicket == ticket, snap.phase == VAULT_SWITCH_PHASE_SETTLING else {
      completion(false); return
    }
    let result = switchStep(ticket: ticket, step: VAULT_SWITCH_STEP_SETTLED, status: VAULT_SWITCH_STEP_STATUS_OK)
    guard result.status == 0, result.ticket == ticket else { completion(false); return }
    if result.reply == VAULT_PROTECTED_OUTCOME_NONE && result.wake_ms > 0 {
      let held = vault_protected_switch_snapshot(ticket)
      if held.ticket == ticket, held.phase == VAULT_SWITCH_PHASE_SETTLING,
         held.action == VAULT_SWITCH_ACTION_SETTLE, held.retry_delay_ms > 0 {
        switchRetry = { [weak self] in
          self?.settleSwitch(ticket: ticket, lifecycleReply: lifecycleReply, completion: completion)
        }
        return
      }
    }
    completion(drained && result.reply == VAULT_PROTECTED_OUTCOME_COMPLETED && activeSwitchTicket != ticket)
  }

  func cancelSwitch(ticket: UInt64, reason: UInt32) -> VaultLifecycleResult {
    let res = vault_protected_switch_cancel(ticket, reason, nowMs()); applyResult(res); return res
  }
  func beginReveal(ticket: UInt64, intent: UInt32, facts: UInt32,
                   onSnapshot: @escaping (VaultRevealSnapshot) -> Void) -> VaultLifecycleResult {
    precondition(Thread.isMainThread)
    let res = vault_protected_reveal_begin(ticket, intent, nowMs(), facts)
    if res.status == 0 && res.reply == VAULT_PROTECTED_OUTCOME_NONE {
      activeRevealTicket = ticket; revealDispatchedRevision = 0
      onRevealSnapshot = onSnapshot; applyResultOnMain(res)
    }
    return res
  }
  #if DEBUG && targetEnvironment(simulator)
  enum TestRefusal { case authorization, store, read }
  var testRevealRefusal: (stage: TestRefusal, outcome: UInt32)?
  private func refusal(_ stage: TestRefusal, ticket: UInt64) -> VaultLifecycleResult? {
    guard let fault = testRevealRefusal, fault.stage == stage,
          fault.outcome == VAULT_PROTECTED_OUTCOME_STORAGE ||
          fault.outcome == VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN else { return nil }
    testRevealRefusal = nil
    var result = VaultLifecycleResult()
    result.ticket = ticket
    result.reply = fault.outcome
    return result
  }
  #endif

  func authorizeReveal(ticket: UInt64) -> IOSVaultFailure? {
    let step = revealStep(ticket: ticket, step: VAULT_REVEAL_STEP_AUTHORIZED)
    guard step.status == 0, step.ticket == ticket, step.reply == VAULT_PROTECTED_OUTCOME_NONE else {
      return Self.revealFailure(status: step.status, outcome: step.reply)
    }
    return nil
  }

  func revealStep(ticket: UInt64, step: UInt32) -> VaultLifecycleResult {
    #if DEBUG && targetEnvironment(simulator)
    if step == VAULT_REVEAL_STEP_AUTHORIZED, let result = refusal(.authorization, ticket: ticket) { return result }
    #endif
    let res = vault_protected_reveal_step(ticket, step, nowMs()); applyResult(res); return res
  }
  static func revealFailure(status: UInt32, outcome: UInt32) -> IOSVaultFailure {
    if status != 0 || outcome == VAULT_PROTECTED_OUTCOME_STORAGE ||
        outcome == VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN { return .storage }
    return .cancelled
  }

  static func endFailedReveal(_ failure: IOSVaultFailure, gate: IOSVaultStorageGate,
                              work: IOSPrivateWorkRegistration) -> IOSVaultFailure {
    let confirmed = failure != .storage && !gate.hasCleanupFault
    if !confirmed { gate.block() }
    guard work.end(confirmed: confirmed), confirmed else {
      gate.block()
      return .storage
    }
    return failure
  }

  func storeReveal(ticket: UInt64, bytes: UnsafeBufferPointer<UInt8>) -> VaultLifecycleResult {
    #if DEBUG && targetEnvironment(simulator)
    if let result = refusal(.store, ticket: ticket) { return result }
    #endif
    let res = vault_protected_reveal_store(ticket, bytes.baseAddress, bytes.count, nowMs())
    applyResult(res); return res
  }

  /// Reads the reveal payload at most once. The returned buffer MUST be
  /// zeroized by the caller after rendering display output.
  func readRevealOnce(ticket: UInt64, maxBytes: Int) -> (status: UInt32, outcome: UInt32, payload: IOSWalletBytes?) {
    #if DEBUG && targetEnvironment(simulator)
    if let result = refusal(.read, ticket: ticket) { return (result.status, result.reply, nil) }
    #endif
    let cap = max(0, min(maxBytes, Self.largeRevealMaxBytes))
    let buffer = IOSWalletBytes(count: cap)
    var written: Int = 0
    let res = vault_protected_reveal_read(ticket, buffer.pointer, cap, &written, nowMs())
    guard res.status == 0, res.outcome == VAULT_PROTECTED_OUTCOME_COMPLETED,
          written > 0, written <= cap else {
      buffer.erase()
      return (res.status, res.outcome, nil)
    }
    if written == cap {
      return (res.status, res.outcome, buffer)
    }
    let exact = IOSWalletBytes(count: written)
    exact.pointer.update(from: buffer.pointer, count: written)
    buffer.erase()
    return (res.status, res.outcome, exact)
  }

  func cancelReveal(ticket: UInt64, reason: UInt32) -> VaultLifecycleResult {
    let res = vault_protected_reveal_cancel(ticket, reason, nowMs())
    applyResult(res)
    return res
  }

  // MARK: - Snapshot and ACK delivery, including reentrant notifications

  func sync(_ owners: UInt32 = VAULT_DIRTY_SWITCH | VAULT_DIRTY_REVEAL) {
    precondition(Thread.isMainThread)
    pendingOwners |= owners & (VAULT_DIRTY_PROTECTED | VAULT_DIRTY_SWITCH | VAULT_DIRTY_REVEAL)
    if syncing { return }
    syncing = true
    while pendingOwners != 0 {
      let current = pendingOwners
      pendingOwners = 0
      // The shared slot is acknowledged through the exact specialized ticket.
      if current & (VAULT_DIRTY_PROTECTED | VAULT_DIRTY_REVEAL) != 0 { syncReveal() }
      if current & (VAULT_DIRTY_PROTECTED | VAULT_DIRTY_SWITCH) != 0 { syncSwitch() }
    }
    syncing = false
    if switchRetryDue {
      // ACK the wake revision before the next SETTLED can publish RETIRE.
      switchRetryDue = false
      let retry = switchRetry
      switchRetry = nil
      retry?()
    }
  }

  private func scheduleWake(revision: UInt32, delayMs: UInt64) {
    guard scheduledRetryRevision != revision else { return }
    cancelRetryTimer?()
    scheduledRetryRevision = revision
    let item = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.scheduledRetryRevision = nil
      self.cancelRetryTimer = nil
      self.effects.wake()
      self.sync()
    }
    cancelRetryTimer = { item.cancel() }
    DispatchQueue.main.asyncAfter(deadline: .now() + Double(delayMs) / 1000.0, execute: item)
  }

  private func syncSwitch() {
    let ticket = activeSwitchTicket
    guard ticket != 0 else { return }
    let snap = vault_protected_switch_snapshot(ticket)
    guard snap.ticket == ticket else {
      activeSwitchTicket = 0; onSwitchSnapshot = nil; return
    }
    effects.observeOutcome(ticket, snap.outcome)
    if (snap.flags & VAULT_SWITCH_FLAG_RELEASE_PENDING) != 0 {
      if snap.retry_delay_ms > 0 { scheduleWake(revision: snap.revision, delayMs: snap.retry_delay_ms) }
      return
    }
    if snap.retry_delay_ms > 0 && snap.phase == VAULT_SWITCH_PHASE_SETTLING {
      // The lifecycle envelope already armed the Rust WAKE. Leave this revision pending.
      return
    }
    if snap.retry_delay_ms > 0 && snap.outcome == VAULT_PROTECTED_OUTCOME_NONE {
      scheduleWake(revision: snap.revision, delayMs: snap.retry_delay_ms); return
    }
    if snap.revision != switchDispatchedRevision {
      switchDispatchedRevision = snap.revision
      if snap.phase == VAULT_SWITCH_PHASE_SETTLING, snap.action == VAULT_SWITCH_ACTION_SETTLE,
         switchRetry != nil { switchRetryDue = true }
      let observe = onSwitchSnapshot
      if snap.revision != 0 {
        let ack = vault_protected_switch_ack(ticket, snap.revision, nowMs())
        applyResultOnMain(ack)
        #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
        if CoverageDevice.enabled && snap.phase == VAULT_SWITCH_PHASE_TERMINAL &&
            snap.action == VAULT_SWITCH_ACTION_RETIRE && snap.outcome == VAULT_PROTECTED_OUTCOME_COMPLETED &&
            ack.status == 0 && ack.dirty_owners & VAULT_DIRTY_SWITCH == 0 {
          CoverageDevice.post("switch-acked")
        }
        #endif
      }
      if snap.phase == VAULT_SWITCH_PHASE_TERMINAL && snap.action == VAULT_SWITCH_ACTION_RETIRE {
        activeSwitchTicket = 0; onSwitchSnapshot = nil
      }
      observe?(snap)
    }
  }

  private func syncReveal() {
    let ticket = activeRevealTicket
    guard ticket != 0 else { return }
    let snap = vault_protected_reveal_snapshot(ticket)
    guard snap.ticket == ticket else {
      activeRevealTicket = 0; onRevealSnapshot = nil; return
    }
    effects.observeOutcome(ticket, snap.outcome)
    if (snap.flags & VAULT_REVEAL_FLAG_RELEASE_PENDING) != 0 {
      if snap.retry_delay_ms > 0 { scheduleWake(revision: snap.revision, delayMs: snap.retry_delay_ms) }
      return
    }
    if snap.retry_delay_ms > 0 && snap.outcome == VAULT_PROTECTED_OUTCOME_NONE {
      scheduleWake(revision: snap.revision, delayMs: snap.retry_delay_ms); return
    }
    if snap.revision != revealDispatchedRevision {
      revealDispatchedRevision = snap.revision
      onRevealSnapshot?(snap)
      if snap.revision != 0 {
        let ack = vault_protected_reveal_ack(ticket, snap.revision, nowMs())
        applyResultOnMain(ack)
        #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
        if CoverageDevice.enabled && snap.outcome == VAULT_PROTECTED_OUTCOME_COMPLETED &&
            ack.status == 0 && ack.dirty_owners & VAULT_DIRTY_REVEAL == 0 {
          CoverageDevice.post("reveal-acked")
        }
        #endif
      }
    }
    if snap.action == VAULT_REVEAL_ACTION_RETIRE || snap.outcome != VAULT_PROTECTED_OUTCOME_NONE {
      activeRevealTicket = 0; onRevealSnapshot = nil
    }
  }

  private func applyResult(_ result: VaultLifecycleResult) {
    if Thread.isMainThread { applyResultOnMain(result) }
    else { DispatchQueue.main.async { [weak self] in self?.applyResultOnMain(result) } }
  }

  private func applyResultOnMain(_ result: VaultLifecycleResult) {
    effects.applyResult(result)
    sync(result.dirty_owners)
  }
}
