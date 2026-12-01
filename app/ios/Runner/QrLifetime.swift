import Foundation

/// Native-authoritative lifetime captured for one logical QR exchange phase.
/// An untimed exchange still uses separate finite budgets for protected work.
enum IOSQrLifetime: Equatable {
  case timed(deadline: TimeInterval)
  case untimed

  static let timedTag: UInt32 = 1
  static let untimedTag: UInt32 = 2
  static let maximumPhaseMilliseconds: UInt32 = 300_000
  static let protectedActionSeconds: TimeInterval = 120

  static func capture(kind: UInt32, remainingMs: UInt32,
                      now: TimeInterval) -> IOSQrLifetime? {
    switch kind {
    case timedTag:
      guard remainingMs > 0, remainingMs <= maximumPhaseMilliseconds else { return nil }
      return .timed(deadline: now + TimeInterval(remainingMs) / 1_000)
    case untimedTag:
      return remainingMs == 0 ? .untimed : nil
    default:
      return nil
    }
  }

  /// Accept another observation of the same phase without extending its
  /// original deadline. A policy-kind change is never a valid observation.
  func tightened(kind: UInt32, remainingMs: UInt32,
                 now: TimeInterval) -> IOSQrLifetime? {
    guard let observed = Self.capture(kind: kind, remainingMs: remainingMs, now: now) else {
      return nil
    }
    switch (self, observed) {
    case (.untimed, .untimed): return .untimed
    case (.timed(let original), .timed(let candidate)):
      return .timed(deadline: min(original, candidate))
    default: return nil
    }
  }

  func tightened(with observed: IOSQrLifetime) -> IOSQrLifetime? {
    switch (self, observed) {
    case (.untimed, .untimed): return .untimed
    case (.timed(let original), .timed(let candidate)):
      return .timed(deadline: min(original, candidate))
    default: return nil
    }
  }

  func failure(now: TimeInterval) -> IOSVaultFailure? {
    if case .timed(let deadline) = self, now >= deadline { return .expired }
    return nil
  }

  /// Protected reads, authentication and signing remain finite even when the
  /// surrounding QR presentation is untimed.
  func protectedActionDeadline(now: TimeInterval,
                               budget: TimeInterval = protectedActionSeconds) -> TimeInterval? {
    let finite = now + budget
    switch self {
    case .untimed: return finite
    case .timed(let deadline): return now < deadline ? min(deadline, finite) : nil
    }
  }

  func remainingMilliseconds(now: TimeInterval) -> UInt32? {
    guard case .timed(let deadline) = self else { return nil }
    let milliseconds = Int64(((deadline - now) * 1_000).rounded(.down))
    guard milliseconds > 0 else { return 0 }
    return UInt32(min(milliseconds, Int64(UInt32.max)))
  }

  func channelValue(now: TimeInterval) -> [String: Any]? {
    switch self {
    case .untimed: return ["kind": "untimed"]
    case .timed:
      guard let remaining = remainingMilliseconds(now: now), remaining > 0 else { return nil }
      return ["kind": "timed", "remainingMs": remaining]
    }
  }

  static func validatesChannelValue(_ value: Any?) -> Bool {
    guard let source = value as? [String: Any], let kind = source["kind"] as? String else {
      return false
    }
    if kind == "untimed" { return Set(source.keys) == ["kind"] }
    guard kind == "timed", Set(source.keys) == ["kind", "remainingMs"],
          let remaining = source["remainingMs"] as? NSNumber,
          CFGetTypeID(remaining) != CFBooleanGetTypeID(),
          !CFNumberIsFloatType(remaining) else { return false }
    return remaining.int64Value > 0 && remaining.int64Value <= Int64(maximumPhaseMilliseconds)
  }
}
