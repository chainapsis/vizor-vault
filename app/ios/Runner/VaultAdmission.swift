import Foundation

/// Serializes generic Rust dispatch with custody admission, and invalidates
/// queued calls and queued results from before a custody transition.
final class IOSRustAdmission {
  struct Ticket: Equatable { fileprivate let generation: UInt64 }
  private let lock = NSLock()
  /// Guards only the counter, never a native call.
  private let generationLock = NSLock()
  private var generation: UInt64 = 0

  func ticket() -> Ticket {
    generationLock.lock()
    defer { generationLock.unlock() }
    return Ticket(generation: generation)
  }

  func isCurrent(_ ticket: Ticket) -> Bool { self.ticket() == ticket }

  func dispatch<T>(_ ticket: Ticket, _ body: () -> T) -> T? {
    lock.lock()
    defer { lock.unlock() }
    guard isCurrent(ticket) else { return nil }
    return body()
  }

  func transition<T>(_ body: () -> T) -> T {
    transitionWithTicket { _ in body() }
  }

  func transitionWithTicket<T>(_ body: (Ticket) -> T) -> T {
    lock.lock()
    defer { lock.unlock() }
    return body(advance())
  }

  /// Invalidates queued calls and results without waiting for a native call
  /// that is already running. Use it when there is no native state to change.
  func revoke() { _ = advance() }

  private func advance() -> Ticket {
    generationLock.lock()
    defer { generationLock.unlock() }
    generation &+= 1
    return Ticket(generation: generation)
  }
}

/// Temporary inactivity blocks new secret work. Only an explicitly admitted
/// selected-wallet authorization may remain behind the scene privacy cover.
/// Actual background always invalidates it.
final class IOSVaultLifetime {
  struct Ticket: Equatable {
    fileprivate let generation: UInt64
    fileprivate let id: UUID
    let deadline: TimeInterval?
  }

  private let lock = NSLock()
  private var generation: UInt64 = 0
  private var active = false
  private var pending: Ticket?
  private var submittedDeadline: TimeInterval?
  private let now: () -> TimeInterval
  private var cleanupPending = 0
  private var cleanupFault = false

  init(now: @escaping () -> TimeInterval = IOSMonotonicClock.now) { self.now = now }

  var isBusy: Bool {
    lock.lock()
    defer { lock.unlock() }
    return pending != nil || cleanupPending != 0
  }

  var hasCleanupFault: Bool {
    lock.lock()
    defer { lock.unlock() }
    return cleanupFault
  }

  var admissionFailure: IOSVaultFailure? {
    lock.lock()
    defer { lock.unlock() }
    if cleanupFault { return .storage }
    if pending != nil || cleanupPending != 0 { return .busy }
    return active ? nil : .inactive
  }

  func beginCleanup(_ ticket: Ticket) {
    lock.lock()
    cleanupPending += 1
    if pending == ticket { invalidateLocked() }
    lock.unlock()
  }

  func finishCleanup(released: Bool) {
    lock.lock()
    cleanupPending -= 1
    cleanupFault = cleanupFault || !released
    lock.unlock()
  }

  func latchCleanupFault() {
    lock.lock()
    cleanupFault = true
    lock.unlock()
  }

  func didBecomeActive() {
    lock.lock()
    active = true
    lock.unlock()
  }

  func reserve(deadline: TimeInterval? = nil) -> Ticket? {
    lock.lock()
    defer { lock.unlock() }
    guard active, pending == nil, cleanupPending == 0, !cleanupFault,
          deadline.map({ now() < $0 }) ?? true else { return nil }
    let ticket = Ticket(generation: generation, id: UUID(), deadline: deadline)
    pending = ticket
    return ticket
  }

  func bindSubmission(_ ticket: Ticket, slot: UInt64) -> Bool {
    guard let deadline = IOSProtectedAction.submittedDeadline(ticket: slot, now: now()) else { return false }
    lock.lock()
    defer { lock.unlock() }
    guard pending == ticket, ticket.deadline == nil, submittedDeadline == nil, now() < deadline else { return false }
    submittedDeadline = deadline
    return true
  }

  func suspend() {
    lock.lock()
    active = false
    lock.unlock()
  }

  func stop() {
    lock.lock()
    active = false
    invalidateLocked()
    lock.unlock()
  }

  func isCurrent(_ ticket: Ticket) -> Bool {
    currentFailure(ticket) == nil
  }

  func currentFailure(_ ticket: Ticket) -> IOSVaultFailure? {
    lock.lock()
    defer { lock.unlock() }
    return currentFailureLocked(ticket)
  }

  private func currentFailureLocked(_ ticket: Ticket) -> IOSVaultFailure? {
    guard pending == ticket, generation == ticket.generation else { return .cancelled }
    guard let deadline = ticket.deadline ?? submittedDeadline else { return nil }
    return now() < deadline ? nil : .expired
  }

  func finishIfActive(_ ticket: Ticket) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard active, currentFailureLocked(ticket) == nil else { return false }
    invalidateLocked()
    return true
  }

  // Only noninteractive storage or ownership commits run under this lock.
  // Keychain reads and phrase derivation stay outside for immediate cancellation.
  func commitIfActive<T>(_ ticket: Ticket, _ commit: () -> T) -> T? {
    lock.lock()
    defer { lock.unlock() }
    guard active, currentFailureLocked(ticket) == nil else { return nil }
    return commit()
  }

  func cancel(_ ticket: Ticket) {
    lock.lock()
    if pending == ticket { invalidateLocked() }
    lock.unlock()
  }

  func transferToUntimed(_ ticket: Ticket) -> Ticket? {
    lock.lock()
    defer { lock.unlock() }
    guard active, currentFailureLocked(ticket) == nil else { return nil }
    generation &+= 1
    let transferred = Ticket(generation: generation, id: UUID(), deadline: nil)
    submittedDeadline = nil
    pending = transferred
    return transferred
  }

  private func invalidateLocked() {
    generation &+= 1
    submittedDeadline = nil
    pending = nil
  }
}
