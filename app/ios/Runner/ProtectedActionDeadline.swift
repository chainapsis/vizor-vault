import Foundation

/// Authentication, reads and signing retain a finite budget independently of
/// the QR presentation owner. A native remaining budget can only shorten it.
enum IOSProtectedAction {
  static let seconds = TimeInterval(VAULT_LIMIT_PROTECTED_ACTION_MS) / 1_000
  static let cleanupSeconds = TimeInterval(VAULT_LIMIT_CLEANUP_MS) / 1_000
  static let setupSeconds = TimeInterval(VAULT_LIMIT_SETUP_DRAFT_MS) / 1_000

  static func deadline(now: TimeInterval, budget: TimeInterval = seconds) -> TimeInterval? {
    guard now.isFinite, now >= 0, budget.isFinite, budget > 0, budget <= seconds else { return nil }
    let deadline = now + budget
    return deadline.isFinite && deadline > now ? deadline : nil
  }
}
