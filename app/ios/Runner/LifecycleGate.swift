import Foundation

final class IOSLifecycleGate {
  struct Ticket: Equatable {
    fileprivate let generation: UInt64
  }

  private let lock = NSLock()
  private var isActive = false
  private var generation: UInt64 = 0
  private let admission: () -> Bool

  init(admission: @escaping () -> Bool = { true }) { self.admission = admission }

  /// OS foreground truth for public cleanup/guidance, never protected admission.
  var foregroundActive: Bool {
    lock.lock(); defer { lock.unlock() }
    return isActive
  }

  func didBecomeActive() {
    lock.lock()
    generation &+= 1
    isActive = true
    lock.unlock()
  }

  func didBecomeInactive() {
    lock.lock()
    generation &+= 1
    isActive = false
    lock.unlock()
  }

  func ticketIfActive() -> Ticket? {
    guard admission() else { return nil }
    lock.lock()
    defer { lock.unlock() }
    return isActive ? Ticket(generation: generation) : nil
  }

  func isCurrent(_ ticket: Ticket) -> Bool {
    guard admission() else { return false }
    lock.lock()
    defer { lock.unlock() }
    return isActive && ticket.generation == generation
  }
}
