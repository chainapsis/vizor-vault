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
  var removalPending: Bool { synchronized { removal != nil } }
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
      gate.synchronized {
        guard !closed, !gate.fault, gate.removal == nil,
              let owner, gate.owner === owner else { return false }
        closed = true
        owner.releaseChildLocked()
        return true
      }
    }
    func close() {
      gate.synchronized {
        guard !closed else { return }
        closed = true
        if let owner { owner.releaseChildLocked() }
        else { precondition(gate.observations > 0); gate.observations -= 1 }
      }
    }
  }

  /// Exact root ownership survives UI cancellation until every accepted child
  /// and its cleanup has drained. It carries no seed or platform UI reference.
  final class Owner {
    private let gate: IOSVaultStorageGate
    private var children = 0
    fileprivate var closeRequested = false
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
    func block() { gate.synchronized { if gate.owner === self { gate.fault = true } } }
    func abandon() {
      gate.synchronized {
        guard gate.owner === self else { return }
        gate.fault = true; closeRequested = true; releaseIfDrainedLocked()
      }
    }
    func close() {
      gate.synchronized {
        guard gate.owner === self else { return }
        closeRequested = true; releaseIfDrainedLocked()
      }
    }
    fileprivate func releaseChildLocked() {
      precondition(children > 0)
      children -= 1
      releaseIfDrainedLocked()
    }
    private func releaseIfDrainedLocked() {
      if closeRequested && children == 0 && gate.owner === self { gate.owner = nil }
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
    func requireCommitted() throws {
      try gate.synchronized {
        try gate.requireAvailable()
        guard gate.removal === self, consumed, !running, !closeRequested else { throw IOSVaultFailure.storage }
      }
    }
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
  func end(_ ticket: UInt64)
  func fault()
  var faulted: Bool { get }
}

enum IOSPrivateWorkPhase: UInt32 { case privateContent = 1, retained = 2 }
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
  func end(_ ticket: UInt64) { if vault_work_end(ticket) != 0 { fault() } }
  func fault() { _ = vault_work_fault(kind) }
  var faulted: Bool { vault_work_faults() != 0 }
}
