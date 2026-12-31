import Foundation

extension VaultLifecycleResult {
  // A nonzero transport status carries lifecycle replies, not owner outcomes.
  func isInvalidRequest(_ invalid: UInt32) -> Bool {
    status == UInt32(VAULT_STATUS_INVALID_INPUT) && reply == invalid
  }

  func ownerReply(storage: UInt32) -> UInt32 { status == 0 ? reply : storage }
}

protocol RustSlotSnapshot {
  var ticket: UInt64 { get }
  var action: UInt32 { get }
  var flags: UInt32 { get }
  var revision: UInt32 { get }
  var retry_delay_ms: UInt64 { get }
  var outcome: UInt32 { get }
}

extension VaultCredentialSnapshot: RustSlotSnapshot {}
extension VaultSettingsSnapshot: RustSlotSnapshot {}
extension VaultPresentationWriteSnapshot: RustSlotSnapshot {}
extension VaultRevealSnapshot: RustSlotSnapshot {}
extension VaultSwitchSnapshot: RustSlotSnapshot {}

protocol RustSlotFlow: AnyObject {
  var ticket: UInt64 { get }
  var settling: Bool { get }
  var dispatchedRevision: UInt32 { get set }
}

/// Only Rust publishes revisions and deadlines. Claim a revision before running
/// its effects, and drain any synchronous dirty notifications from a new snapshot.
final class RustOwnerRelay {
  typealias Schedule = (TimeInterval, @escaping () -> Void) -> () -> Void

  struct Outcomes {
    let storage: UInt32
    let uncertain: UInt32

    func failed(_ outcome: UInt32) -> Bool { outcome == storage || outcome == uncertain }

    static let credential = Self(storage: VAULT_CREDENTIAL_OUTCOME_STORAGE, uncertain: VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN)
    static let settings = Self(storage: VAULT_SETTINGS_OUTCOME_STORAGE, uncertain: VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN)
    static let presentation = Self(storage: VAULT_PRESENTATION_WRITE_OUTCOME_STORAGE, uncertain: VAULT_PRESENTATION_WRITE_OUTCOME_CLEANUP_UNCERTAIN)
    static let addition = Self(storage: VAULT_ADDITION_OUTCOME_STORAGE, uncertain: VAULT_ADDITION_OUTCOME_CLEANUP_UNCERTAIN)
    static let passphraseAccount = Self(storage: VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STORAGE, uncertain: VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLEANUP_UNCERTAIN)
    static let setup = Self(storage: VAULT_SETUP_OUTCOME_STORAGE, uncertain: VAULT_SETUP_OUTCOME_CLEANUP_UNCERTAIN)
    static let protected = Self(storage: VAULT_PROTECTED_OUTCOME_STORAGE, uncertain: VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN)
  }

  let outcomes: Outcomes
  private var pending: UInt32 = 0
  private var draining = false
  private var retryRevision: UInt32?
  private var cancelRetry: (() -> Void)?

  init(_ outcomes: Outcomes) { self.outcomes = outcomes }
  deinit { clearRetry() }

  @discardableResult
  func drain(_ owners: UInt32 = 1, _ consume: (UInt32) -> Void) -> Bool {
    precondition(Thread.isMainThread)
    pending |= owners
    guard !draining else { return false }
    draining = true
    defer { draining = false }
    while pending != 0 {
      let current = pending
      pending = 0
      consume(current)
    }
    return true
  }

  static func canRetireCredential(_ snapshot: VaultCredentialSnapshot, ticket: UInt64) -> Bool {
    snapshot.ticket == ticket && snapshot.revision != 0 && snapshot.outcome != 0
      && snapshot.flags & VAULT_CREDENTIAL_FLAG_RELEASE_PENDING == 0
  }

  func clearRetry() {
    cancelRetry?()
    cancelRetry = nil
    retryRevision = nil
  }

  static func schedule(_ delay: TimeInterval, _ callback: @escaping () -> Void) -> () -> Void {
    let item = DispatchWorkItem(block: callback)
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    return { item.cancel() }
  }

  func retry(_ revision: UInt32, after delay: UInt64, schedule: Schedule = RustOwnerRelay.schedule,
             wake: @escaping () -> Void) {
    guard retryRevision != revision else { return }
    clearRetry()
    retryRevision = revision
    cancelRetry = schedule(Double(delay) / 1000) { [weak self] in
      guard let self, self.retryRevision == revision else { return }
      self.retryRevision = nil
      self.cancelRetry = nil
      wake()
    }
  }

  func drive<F: RustSlotFlow, S: RustSlotSnapshot>(
    active: () -> F?, read: (UInt64) -> S, releasePending: UInt32,
    schedule: Schedule = RustOwnerRelay.schedule, wake: @escaping () -> Void,
    clear: () -> Void = {}, missing: (F, UInt32) -> Void, terminal: (F, S) -> Void,
    ready: (F, S) -> Bool = { _, _ in true }, work: (F, S) -> Void
  ) {
    drain { _ in
      guard let flow = active(), !flow.settling else { return }
      let snap = read(flow.ticket)
      guard snap.ticket == flow.ticket else { clear(); clearRetry(); missing(flow, outcomes.failed(snap.outcome) ? snap.outcome : outcomes.storage); return }
      guard snap.flags & releasePending == 0 else { clear(); clearRetry(); return }
      guard snap.outcome == 0 else { clear(); clearRetry(); terminal(flow, snap); return }
      guard snap.action != 0 else { return }
      if snap.retry_delay_ms > 0 {
        retry(snap.revision, after: snap.retry_delay_ms, schedule: schedule, wake: wake)
        return
      }
      clearRetry()
      guard flow.dispatchedRevision != snap.revision else { return }
      guard ready(flow, snap) else {
        pending = 0
        return
      }
      flow.dispatchedRevision = snap.revision
      work(flow, snap)
    }
  }

  /// A held SETTLING revision is woken by the lifecycle envelope itself.
  func released<S: RustSlotSnapshot>(_ snap: S, pendingFlag: UInt32,
                                     lifecycleWake: Bool = false, wake: @escaping () -> Void) -> Bool {
    let held = snap.flags & pendingFlag != 0
    if snap.retry_delay_ms > 0 {
      if !held && lifecycleWake { return false }
      if held || snap.outcome == VAULT_PROTECTED_OUTCOME_NONE {
        retry(snap.revision, after: snap.retry_delay_ms, wake: wake)
        return false
      }
    }
    return !held
  }

  /// Interpret only replies from this owner family. Never compare work status
  /// or a lifecycle event reply against an unrelated owner's outcome values.
  @discardableResult
  func apply(_ result: VaultLifecycleResult, block: () -> Void,
             publish: (VaultLifecycleResult) -> Void) -> Bool {
    let confirmed = result.status == 0 && !outcomes.failed(result.reply)
    if !confirmed { block() }
    publish(result)
    return confirmed
  }

  /// Called only after the owner has fenced new work (settling). ACK even on cancellation.
  func retire(_ outcome: UInt32, revision: UInt32, uncertain: Bool = false,
              gate: IOSVaultStorageGate, ack: () -> VaultLifecycleResult,
              apply: (VaultLifecycleResult) -> Void) -> Bool {
    clearRetry()
    let confirmed = !uncertain && !outcomes.failed(outcome)
    if !confirmed { gate.block() }
    guard revision != 0 else { return confirmed }
    return self.apply(ack(), block: gate.block, publish: apply) && confirmed
  }

  /// The root pointer is borrowed only during the OS callback. A cleanup error
  /// after work_done must never report a second result for the same claim.
  static func withRoot(
    _ read: (@escaping (UnsafeBufferPointer<UInt8>) throws -> Void) throws -> Void,
    prepare: () throws -> Void = {},
    report: @escaping (UnsafeBufferPointer<UInt8>) -> Void,
    failed: (Error) -> Void
  ) {
    var reported = false
    do {
      try prepare()
      try read { bytes in
        guard !reported else { return }
        reported = true
        report(bytes)
      }
    } catch {
      if !reported { failed(error) }
    }
  }

  static func deliver<T: AnyObject>(_ result: VaultLifecycleResult, to owner: T,
                                    _ apply: @escaping (T, VaultLifecycleResult) -> Void) {
    if Thread.isMainThread { apply(owner, result) }
    else { DispatchQueue.main.async { [weak owner] in
      if let owner { apply(owner, result) }
    } }
  }
}
