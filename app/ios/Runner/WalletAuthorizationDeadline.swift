import Foundation

extension NativeBridge {
  /// Keeps one 120-second authorization deadline. Credential operations start
  /// before submission; Settings biometric toggles start at native admission.
  final class WalletAuthorizationDeadline {
    static let duration = IOSProtectedAction.seconds

    private let lock = NSRecursiveLock()
    private let now: () -> TimeInterval
    private var candidate: TimeInterval?
    private var terminal = false

    init(now: @escaping () -> TimeInterval = IOSMonotonicClock.now) {
      self.now = now
    }

    func beginCredentialAttempt() {
      begin()
    }

    func beginBiometricSettings() {
      begin()
    }

    private func begin() {
      lock.lock(); defer { lock.unlock() }
      guard !terminal else { return }
      candidate = now() + Self.duration
    }

    var successfulAttemptDeadline: TimeInterval? {
      lock.lock(); defer { lock.unlock() }
      return terminal ? nil : candidate
    }

    func isCurrent(_ deadline: TimeInterval) -> Bool {
      lock.lock(); defer { lock.unlock() }
      return !terminal && now() < deadline
    }

    /// Only noninteractive storage publication runs under this fence.
    func commit(_ deadline: TimeInterval, _ body: () throws -> Void) throws {
      lock.lock(); defer { lock.unlock() }
      guard !terminal, now() < deadline else { throw IOSVaultFailure.cancelled }
      try body()
    }

    func close() {
      lock.lock()
      terminal = true
      lock.unlock()
    }
  }
}
