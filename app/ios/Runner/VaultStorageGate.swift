import Foundation

/// One process gate covers native roots, their queued work, public observations
/// and irreversible removal. A generation check alone cannot prove worker drain.
final class IOSVaultStorageGate {
  static let process = IOSVaultStorageGate()
  private let lock = NSLock()
  private var owner: Owner?
  private var removal: Removal?
  private var observations = 0
  private var generation: UInt64 = 0
  private var fault = false

  private func synchronized<T>(_ body: () throws -> T) rethrows -> T {
    lock.lock(); defer { lock.unlock() }
    return try body()
  }
  private func requireAvailable() throws {
    if fault { throw IOSVaultFailure.storage }
  }
  var hasCleanupFault: Bool { synchronized { fault } }
  func block() { synchronized { fault = true } }
  var removalPending: Bool { synchronized { removal != nil } }
  var currentOwner: Owner? { synchronized { owner } }
  var hasObservations: Bool { synchronized { observations != 0 } }
  func hasForeignOwner(_ expected: Owner?) -> Bool {
    synchronized { owner != nil && owner !== expected }
  }
  func reserveOwner() throws -> Owner {
    try synchronized {
      try requireAvailable()
      guard owner == nil, removal == nil, observations == 0 else { throw IOSVaultFailure.busy }
      generation &+= 1
      let value = Owner(gate: self)
      owner = value
      return value
    }
  }
  func acquireObservation() throws -> Observation {
    try synchronized {
      try requireAvailable()
      guard owner == nil, removal == nil else { throw IOSVaultFailure.busy }
      observations += 1
      return Observation(use: Use(gate: self, owner: nil), ticket: generation)
    }
  }
  func reserveRemoval() throws -> Removal {
    try synchronized {
      try requireAvailable()
      guard owner == nil, removal == nil, observations == 0 else { throw IOSVaultFailure.busy }
      generation &+= 1
      let value = Removal(gate: self)
      removal = value
      return value
    }
  }

  /// The generation and queued-work lease are captured in one critical section.
  /// A ticket without a live lease never authorizes touching storage or Rust.
  final class Observation {
    private let use: Use
    private let ticket: UInt64
    fileprivate init(use: Use, ticket: UInt64) { self.use = use; self.ticket = ticket }
    var isCurrent: Bool { use.isObservationCurrent(ticket) }
    func block() { use.block() }
    func close() { use.close() }
  }

  final class Use {
    private let gate: IOSVaultStorageGate
    private let owner: Owner?
    private var closed = false
    fileprivate init(gate: IOSVaultStorageGate, owner: Owner?) {
      self.gate = gate; self.owner = owner
    }
    deinit { block() }
    var isCurrent: Bool {
      gate.synchronized {
        !closed && !gate.fault && gate.removal == nil &&
          owner != nil && gate.owner === owner && owner?.closeRequested == false
      }
    }
    fileprivate func isObservationCurrent(_ ticket: UInt64) -> Bool {
      gate.synchronized {
        !closed && owner == nil && !gate.fault && gate.owner == nil &&
          gate.removal == nil && gate.generation == ticket
      }
    }
    func block() { gate.synchronized { if !closed { gate.fault = true } } }
    /// Consumes an accepted child after its caller proves cleanup has drained.
    /// A closing owner cannot admit work, but must retain its children until
    /// they finish. This grants no new work or storage-access authority.
    func closeAfterDrain() -> Bool {
      let (released, completion): (Bool, (() -> Void)?) = gate.synchronized {
        guard !closed, !gate.fault, gate.removal == nil,
              let owner, gate.owner === owner else { return (false, nil) }
        closed = true
        return (true, owner.releaseChildLocked())
      }
      completion?()
      return released
    }
    func close() {
      let completion: (() -> Void)? = gate.synchronized {
        guard !closed else { return nil }
        closed = true
        if let owner { return owner.releaseChildLocked() }
        precondition(gate.observations > 0); gate.observations -= 1
        return nil
      }
      completion?()
    }
  }

  /// Exact root ownership survives UI cancellation until every accepted child
  /// and its cleanup has drained. It carries no seed or platform UI reference.
  final class Owner {
    // Main-thread correlation for the same root across scan adoption.
    var privateWork: IOSPrivateWorkRegistration?
    private let gate: IOSVaultStorageGate
    private var children = 0
    fileprivate var closeRequested = false
    private var drained: Bool?
    private var drainCallback: ((Bool) -> Void)?
    fileprivate init(gate: IOSVaultStorageGate) { self.gate = gate }
    func belongs(to gate: IOSVaultStorageGate) -> Bool { self.gate === gate }
    var isCurrent: Bool { gate.synchronized { gate.owner === self && !closeRequested && !gate.fault } }
    func acquireUse() throws -> Use {
      try gate.synchronized {
        try gate.requireAvailable()
        guard gate.removal == nil else { throw IOSVaultFailure.busy }
        guard gate.owner === self, !closeRequested else { throw IOSVaultFailure.cancelled }
        children += 1
        return Use(gate: gate, owner: self)
      }
    }
    /// Exclusion only while the exact public terminal reply returns. Unlike a
    /// child use, this cannot read storage or delay the private cleanup receipt.
    func retainTerminalReply() -> Use? {
      gate.synchronized {
        guard gate.owner === self else { return nil }
        gate.observations += 1
        return Use(gate: gate, owner: nil)
      }
    }
    func block() { gate.synchronized { if gate.owner === self { gate.fault = true } } }
    func abandon() {
      let completion: (() -> Void)? = gate.synchronized {
        guard gate.owner === self else { return nil }
        gate.fault = true; closeRequested = true
        return releaseIfDrainedLocked()
      }
      completion?()
    }
    func close() {
      let completion: (() -> Void)? = gate.synchronized {
        guard gate.owner === self else { return nil }
        closeRequested = true
        return releaseIfDrainedLocked()
      }
      completion?()
    }
    /// One exact terminal resource receipt, delivered after releasing the lock.
    func whenDrained(_ completion: @escaping (Bool) -> Void) {
      let deliver: (() -> Void)? = gate.synchronized {
        if let drained { return { completion(drained) } }
        precondition(drainCallback == nil)
        drainCallback = completion
        return nil
      }
      deliver?()
    }
    fileprivate func releaseChildLocked() -> (() -> Void)? {
      precondition(children > 0)
      children -= 1
      return releaseIfDrainedLocked()
    }
    private func releaseIfDrainedLocked() -> (() -> Void)? {
      guard closeRequested, children == 0, gate.owner === self else { return nil }
      gate.owner = nil
      let result = !gate.fault
      drained = result
      let completion = drainCallback; drainCallback = nil
      return completion.map { callback in { callback(result) } }
    }
  }

  final class Removal {
    private let gate: IOSVaultStorageGate
    private var running = false
    private var consumed = false
    private var closeRequested = false
    fileprivate init(gate: IOSVaultStorageGate) { self.gate = gate }
    func belongs(to gate: IOSVaultStorageGate) -> Bool { self.gate === gate }
    private func requireUncommittedLocked() throws {
      try gate.requireAvailable()
      guard gate.removal === self, !consumed, !closeRequested else { throw IOSVaultFailure.cancelled }
    }
    func requireUncommitted() throws { try gate.synchronized { try requireUncommittedLocked() } }
    func commit<T>(_ body: () throws -> T) throws -> T {
      try gate.synchronized {
        try requireUncommittedLocked()
        consumed = true; running = true
      }
      // No storage, Rust, UI or caller callback runs while the gate is locked.
      defer { gate.synchronized {
        running = false
        if closeRequested && gate.removal === self { gate.removal = nil }
      } }
      do { return try body() }
      catch { block(); throw error }
    }
    func block() { gate.synchronized { if gate.removal === self { gate.fault = true } } }
    func close() {
      gate.synchronized {
        closeRequested = true
        if !running && gate.removal === self { gate.removal = nil }
      }
    }
  }
}

/// Rust keeps the process registry of admitted private work and its sticky
/// cleanup-fault latch. Owners report into it and read the fault back.
protocol IOSPrivateWork: AnyObject {
  /// A nonzero ticket, or nil while a fault is latched or the registry is full.
  func begin() -> UInt64?
  func phase(_ ticket: UInt64, _ phase: IOSPrivateWorkPhase) -> Bool
  func retirement(_ ticket: UInt64) -> IOSPrivateWorkRetirement
  func retained(_ ticket: UInt64, facts: UInt32) -> Bool
  func end(_ ticket: UInt64)
  func fault()
  var faulted: Bool { get }
}

enum IOSPrivateWorkPhase: UInt32 { case privateContent = 1, retained = 2, signingDisplay = 3 }
enum IOSPrivateWorkRetirement { case live, inactive, background, lock, unknown }

final class IOSRustPrivateWork: IOSPrivateWork {
  private let kind: UInt32
  init(kind: UInt32) { self.kind = kind }
  func begin() -> UInt64? { let ticket = vault_work_begin(kind); return ticket == 0 ? nil : ticket }
  func phase(_ ticket: UInt64, _ phase: IOSPrivateWorkPhase) -> Bool {
    vault_work_phase(ticket, phase.rawValue) == 0
  }
  func retirement(_ ticket: UInt64) -> IOSPrivateWorkRetirement {
    switch vault_work_retirement(ticket) {
    case 0: return .live
    case VAULT_WORK_RETIRE_INACTIVE: return .inactive
    case VAULT_WORK_RETIRE_BACKGROUND: return .background
    case VAULT_WORK_RETIRE_LOCK: return .lock
    default: fault(); return .unknown
    }
  }
  func retained(_ ticket: UInt64, facts: UInt32) -> Bool { vault_work_retained(ticket, facts) == 1 }
  func end(_ ticket: UInt64) { if vault_work_end(ticket) != 0 { fault() } }
  func fault() { _ = vault_work_fault(kind) }
  var faulted: Bool { vault_work_faults() != 0 }
}

/// Exact-ticket callback routing only. Rust owns retirement policy; this table
/// cannot authorize custody or prove that physical resources have drained.
/// Its coordinators admit, transfer and settle these bindings on the main thread.
final class IOSPrivateWorkEffects {
  private let makeWork: (UInt32) -> IOSPrivateWork
  private var owners: [ObjectIdentifier: IOSPrivateWorkRegistration] = [:]
  var hasWork: Bool { !owners.isEmpty }
  var hasLiveWork: Bool { owners.values.contains { $0.live } }
  func ownsRoot(_ root: IOSVaultStorageGate.Owner) -> Bool {
    guard let work = root.privateWork else { return false }
    return owners[ObjectIdentifier(work)] === work
  }

  init(makeWork: @escaping (UInt32) -> IOSPrivateWork) { self.makeWork = makeWork }

  func begin(_ kind: UInt32, retire: @escaping (IOSPrivateWorkRetirement) -> Void) -> IOSPrivateWorkRegistration? {
    begin(kind, using: makeWork(kind), retire: retire)
  }

  func begin(_ kind: UInt32, using work: IOSPrivateWork,
             retire: @escaping (IOSPrivateWorkRetirement) -> Void) -> IOSPrivateWorkRegistration? {
    guard let ticket = work.begin() else { return nil }
    let registration = IOSPrivateWorkRegistration(kind: kind, work: work, ticket: ticket, retire: retire) { [weak self] owner in
      self?.owners.removeValue(forKey: ObjectIdentifier(owner))
    }
    owners[ObjectIdentifier(registration)] = registration
    return registration
  }

  func bind(_ kind: UInt32, root: IOSVaultStorageGate.Owner,
            protect: @escaping () -> Void,
            retire: @escaping (IOSPrivateWorkRetirement) -> Void) -> IOSPrivateWorkRegistration? {
    guard root.privateWork == nil, let registration = begin(kind, retire: retire) else { return nil }
    root.privateWork = registration
    root.whenDrained { clean in
      let finish = { if !registration.end(confirmed: clean) { protect() } }
      if Thread.isMainThread { finish() } else { DispatchQueue.main.async(execute: finish) }
    }
    return registration
  }

  func applyRetirements() {
    // Cleanup can detach this or another binding while effects are dispatched.
    for owner in Array(owners.values) { owner.applyRetirement() }
  }

  /// Every result follows that exact owner's real native/resource cleanup.
  @discardableResult
  func applyRetirementsAndJoin(_ completion: @escaping (Bool) -> Void) -> () -> Void {
    let snapshot = Array(owners.values)
    guard !snapshot.isEmpty else { completion(true); return {} }
    var remaining = snapshot.count
    var confirmed = true
    var replied = false
    for owner in snapshot {
      owner.whenEnded { clean in
        guard !replied else { return }
        confirmed = confirmed && clean
        remaining -= 1
        if remaining == 0 { replied = true; completion(confirmed) }
      }
    }
    snapshot.forEach { $0.applyRetirement() }
    // Deadline failure never attests cleanup or removes the exact native debt.
    return {
      guard !replied else { return }
      replied = true
      snapshot.forEach { $0.faultIfPending() }
      completion(false)
    }
  }
}

final class IOSPrivateWorkRegistration {
  let kind: UInt32
  private let work: IOSPrivateWork
  let ticket: UInt64
  private var retire: ((IOSPrivateWorkRetirement) -> Void)?
  private let detach: (IOSPrivateWorkRegistration) -> Void
  private var retirementApplied = false
  private var ended = false
  private var cleanupConfirmed = false
  private var endWaiters: [(Bool) -> Void] = []

  init(kind: UInt32, work: IOSPrivateWork, ticket: UInt64, retire: @escaping (IOSPrivateWorkRetirement) -> Void,
       detach: @escaping (IOSPrivateWorkRegistration) -> Void) {
    self.kind = kind; self.work = work; self.ticket = ticket; self.retire = retire; self.detach = detach
  }

  var faulted: Bool { work.faulted }
  var live: Bool { !ended && work.retirement(ticket) == .live }
  /// Rust decides whether this exact work may keep its display.
  func retained(closing: Bool, rootLost: Bool) -> Bool {
    !ended && work.retained(ticket, facts: (closing ? VAULT_RETAIN_CLOSING : 0) | (rootLost ? VAULT_RETAIN_ROOT_LOST : 0))
  }
  /// Captured on main; workers query only the immutable exact Rust receipt.
  func liveReceipt() -> () -> Bool {
    let work = work, ticket = ticket
    return { work.retirement(ticket) == .live }
  }

  func phase(_ phase: IOSPrivateWorkPhase) -> Bool {
    guard !ended, !retirementApplied else { return false }
    if work.phase(ticket, phase) { return true }
    let reason = work.retirement(ticket)
    dispatch(reason == .live ? .unknown : reason)
    return false
  }

  func transfer(retire: @escaping (IOSPrivateWorkRetirement) -> Void) -> Bool {
    guard !ended, !retirementApplied, live else { return false }
    self.retire = retire
    return true
  }

  func applyRetirement() {
    guard !ended, !retirementApplied else { return }
    let reason = work.retirement(ticket)
    guard reason != .live else { return }
    dispatch(reason)
  }

  private func dispatch(_ reason: IOSPrivateWorkRetirement) {
    retirementApplied = true
    if reason == .unknown { work.fault() }
    retire?(reason)
  }

  func fault() { work.fault() }
  func faultIfPending() { if !ended { work.fault() } }
  func whenEnded(_ completion: @escaping (Bool) -> Void) {
    if ended { completion(cleanupConfirmed) } else { endWaiters.append(completion) }
  }

  /// Only the exact payload/authorization/resource cleanup receipt calls this.
  @discardableResult
  func end(confirmed: Bool) -> Bool {
    guard !ended else { return cleanupConfirmed }
    ended = true
    if !confirmed { work.fault() }
    retire = nil
    detach(self)
    work.end(ticket)
    cleanupConfirmed = confirmed && !work.faulted
    let waiters = endWaiters; endWaiters.removeAll()
    waiters.forEach { $0(cleanupConfirmed) }
    return cleanupConfirmed
  }
}
