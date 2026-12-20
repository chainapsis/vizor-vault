import Foundation

/// Thin Swift relay over S6d `vault_protected_*`, `vault_protected_switch_*`,
/// and `vault_protected_reveal_*`. Begins the slot before acquiring VAULT_FACT_ROOT,
/// stores/reads plain ACCOUNT_REVEAL (intent=1, <=1536B) once, and syncs on the dirty bit.
final class IOSRustProtectedRelay {
  struct Effects {
    let acquireRoot: () throws -> (owner: IOSVaultStorageGate.Owner, use: IOSVaultStorageGate.Use)
    let applyResult: (VaultLifecycleResult) -> Void
    let wake: () -> Void
  }

  static let plainAccountRevealMaxBytes = 1536
  static let largeRevealMaxBytes = 96 * 1024

  private final class ActiveSlot {
    let ticket: UInt64
    let intent: UInt32
    var owner: IOSVaultStorageGate.Owner?
    var use: IOSVaultStorageGate.Use?
    var dispatchedRevision: UInt32 = 0
    var settling = false
    init(ticket: UInt64, intent: UInt32) { self.ticket = ticket; self.intent = intent }
  }

  private let worker: DispatchQueue
  private let nowMs: () -> UInt64
  private let effects: Effects
  private var activeSlot: ActiveSlot?
  private var activeSwitchTicket: UInt64 = 0
  private var activeRevealTicket: UInt64 = 0
  private var revealDispatchedRevision: UInt32 = 0
  private var switchDispatchedRevision: UInt32 = 0
  private var onSwitchSnapshot: ((VaultSwitchSnapshot) -> Void)?
  private var onRevealSnapshot: ((VaultRevealSnapshot) -> Void)?
  private var cancelRetryTimer: (() -> Void)?
  private var scheduledRetryRevision: UInt32?
  private var syncing = false
  private var pendingOwners: UInt32 = 0

  init(
    worker: DispatchQueue,
    nowMs: @escaping () -> UInt64 = IOSMonotonicClock.milliseconds,
    effects: Effects
  ) {
    self.worker = worker; self.nowMs = nowMs; self.effects = effects
  }

  deinit { cancelRetryTimer?() }

  var isSlotFree: Bool { vault_protected_is_slot_free() != 0 }
  var activeTicket: UInt64 { activeSlot?.ticket ?? max(activeRevealTicket, activeSwitchTicket) }

  /// Begins the Rust protected slot BEFORE acquiring `VAULT_FACT_ROOT`.
  func beginSlot(ticket: UInt64, intent: UInt32, facts: UInt32) -> VaultLifecycleResult {
    precondition(Thread.isMainThread)
    let res = vault_protected_begin(ticket, intent, nowMs(), facts)
    if res.status == 0 && res.reply == VAULT_PROTECTED_OUTCOME_NONE {
      activeSlot = ActiveSlot(ticket: ticket, intent: intent)
      applyResultOnMain(res)
    }
    return res
  }

  /// Acquires `VAULT_FACT_ROOT` only after the protected slot has already begun.
  func acquireRootForActiveSlot(ticket: UInt64) throws -> (owner: IOSVaultStorageGate.Owner, use: IOSVaultStorageGate.Use) {
    precondition(Thread.isMainThread)
    guard let slot = activeSlot, slot.ticket == ticket else {
      throw IOSVaultFailure.cancelled
    }
    if let owner = slot.owner, let use = slot.use { return (owner, use) }
    let acquired = try effects.acquireRoot()
    slot.owner = acquired.owner
    slot.use = acquired.use
    return acquired
  }

  func beginWork(ticket: UInt64, commitSent: Bool) -> VaultLifecycleResult {
    let res = vault_protected_begin_work(ticket, commitSent ? 1 : 0, nowMs())
    applyResult(res)
    return res
  }

  func workDone(ticket: UInt64, result: UInt32) -> VaultLifecycleResult {
    let res = vault_protected_work_done(ticket, result, nowMs())
    applyResult(res)
    return res
  }

  func cancelSlot(ticket: UInt64, reason: UInt32) -> VaultLifecycleResult {
    let res = vault_protected_cancel(ticket, reason, nowMs()); applyResult(res); return res
  }
  func releaseSlotResources(ticket: UInt64, confirmed: Bool) {
    precondition(Thread.isMainThread)
    guard let slot = activeSlot, slot.ticket == ticket else { return }
    if !confirmed { slot.use?.block() }
    slot.use?.close(); slot.use = nil; slot.owner?.close(); slot.owner = nil; activeSlot = nil
  }
  func beginSwitch(ticket: UInt64, target: UInt32, facts: UInt32,
                   onSnapshot: @escaping (VaultSwitchSnapshot) -> Void) -> VaultLifecycleResult {
    precondition(Thread.isMainThread)
    let res = vault_protected_switch_begin(ticket, target, nowMs(), facts)
    if res.status == 0 && res.reply == VAULT_PROTECTED_OUTCOME_NONE {
      activeSwitchTicket = ticket; switchDispatchedRevision = 0
      onSwitchSnapshot = onSnapshot; applyResultOnMain(res)
    }
    return res
  }
  func switchStep(ticket: UInt64, step: UInt32, status: UInt32) -> VaultLifecycleResult {
    let res = vault_protected_switch_step(ticket, step, status, nowMs()); applyResult(res); return res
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
  func revealStep(ticket: UInt64, step: UInt32) -> VaultLifecycleResult {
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
    let res = vault_protected_reveal_store(ticket, bytes.baseAddress, bytes.count, nowMs())
    applyResult(res); return res
  }

  /// Reads the reveal payload at most once. The returned buffer MUST be
  /// zeroized by the caller after rendering display output.
  func readRevealOnce(ticket: UInt64, maxBytes: Int) -> (status: UInt32, outcome: UInt32, payload: IOSWalletBytes?) {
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

  func sync(_ owners: UInt32 = VAULT_DIRTY_PROTECTED | VAULT_DIRTY_SWITCH | VAULT_DIRTY_REVEAL) {
    precondition(Thread.isMainThread)
    pendingOwners |= owners & (VAULT_DIRTY_PROTECTED | VAULT_DIRTY_SWITCH | VAULT_DIRTY_REVEAL)
    if syncing { return }
    syncing = true; defer { syncing = false }
    while pendingOwners != 0 {
      let current = pendingOwners
      pendingOwners = 0
      if current & VAULT_DIRTY_PROTECTED != 0 { syncSlot() }
      if current & VAULT_DIRTY_REVEAL != 0 { syncReveal() }
      if current & VAULT_DIRTY_SWITCH != 0 { syncSwitch() }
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

  private func syncSlot() {
    guard let slot = activeSlot, !slot.settling else { return }
    let snap = vault_protected_snapshot(slot.ticket)
    guard snap.ticket == slot.ticket else {
      releaseSlotResources(ticket: slot.ticket, confirmed: true); return
    }
    if (snap.flags & VAULT_PROTECTED_FLAG_RELEASE_PENDING) != 0 {
      if snap.retry_delay_ms > 0 { scheduleWake(revision: snap.revision, delayMs: snap.retry_delay_ms) }
      return
    }
    if snap.outcome != VAULT_PROTECTED_OUTCOME_NONE {
      slot.settling = true
      if snap.revision != 0 { applyResultOnMain(vault_protected_ack(slot.ticket, snap.revision, nowMs())) }
      releaseSlotResources(ticket: slot.ticket, confirmed: snap.outcome != VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN && snap.outcome != VAULT_PROTECTED_OUTCOME_STORAGE)
      return
    }
    if snap.retry_delay_ms > 0 {
      scheduleWake(revision: snap.revision, delayMs: snap.retry_delay_ms); return
    }
    if snap.action != 0 && slot.dispatchedRevision != snap.revision {
      slot.dispatchedRevision = snap.revision
      applyResultOnMain(vault_protected_ack(slot.ticket, snap.revision, nowMs()))
    }
  }

  private func syncSwitch() {
    let ticket = activeSwitchTicket
    guard ticket != 0 else { return }
    let snap = vault_protected_switch_snapshot(ticket)
    guard snap.ticket == ticket else {
      activeSwitchTicket = 0; onSwitchSnapshot = nil; return
    }
    if (snap.flags & VAULT_SWITCH_FLAG_RELEASE_PENDING) != 0 {
      if snap.retry_delay_ms > 0 { scheduleWake(revision: snap.revision, delayMs: snap.retry_delay_ms) }
      return
    }
    if snap.retry_delay_ms > 0 && snap.outcome == VAULT_PROTECTED_OUTCOME_NONE {
      scheduleWake(revision: snap.revision, delayMs: snap.retry_delay_ms); return
    }
    if snap.revision != switchDispatchedRevision {
      switchDispatchedRevision = snap.revision
      onSwitchSnapshot?(snap)
      if snap.revision != 0 {
        let ack = vault_protected_switch_ack(ticket, snap.revision, nowMs())
        applyResultOnMain(ack)
        #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
        if CoverageDevice.enabled && snap.outcome == VAULT_PROTECTED_OUTCOME_COMPLETED &&
            ack.status == 0 && ack.dirty_owners & VAULT_DIRTY_SWITCH == 0 {
          CoverageDevice.post("switch-acked")
        }
        #endif
      }
    }
    if snap.action == VAULT_SWITCH_ACTION_RETIRE || snap.outcome != VAULT_PROTECTED_OUTCOME_NONE {
      activeSwitchTicket = 0; onSwitchSnapshot = nil
    }
  }

  private func syncReveal() {
    let ticket = activeRevealTicket
    guard ticket != 0 else { return }
    let snap = vault_protected_reveal_snapshot(ticket)
    guard snap.ticket == ticket else {
      activeRevealTicket = 0; onRevealSnapshot = nil; return
    }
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
