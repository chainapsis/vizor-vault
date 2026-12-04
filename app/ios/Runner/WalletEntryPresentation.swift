import Foundation

/// Presentation-only ownership for the public wallet-entry waiting surface.
/// This lease carries no custody, authorization, or storage authority.
final class IOSWalletEntryPresentationLease {
  enum Surface: String, Equatable {
    case home
    case entryFailure
  }

  private enum Reply: Equatable {
    case nack
    case surface(Surface)
  }

  let event: [String: Any]

  private let epoch: Int64
  private let isCurrent: (Surface) -> Bool
  private let release: () -> Void
  private var replyReceived = false
  private var reply: Reply?
  private var nativeSettled: (opened: Bool, cleanupSafe: Bool)?
  private var secretChildDetached = false
  private var invalidated = false
  private var retired = false
  private var released = false
  private var checkingIdentity = false

  init(epoch: Int64, isCurrent: @escaping (Surface) -> Bool,
       release: @escaping () -> Void) {
    precondition(Thread.isMainThread)
    precondition(epoch > 0)
    self.epoch = epoch
    event = ["version": 1, "epoch": epoch]
    self.isCurrent = isCurrent
    self.release = release
  }

  /// Consumes the first callback. An exact duplicate is harmless; a later
  /// callback cannot upgrade a malformed, NACK, or contradictory result.
  @discardableResult
  func receive(_ value: Any?) -> Bool {
    precondition(Thread.isMainThread)
    guard !retired, !invalidated else { return false }
    let parsed = Self.parseReply(value, epoch: epoch)
    if replyReceived {
      guard let parsed, reply == parsed else { return false }
      releaseIfReady()
      return true
    }
    replyReceived = true
    guard let parsed else { return false }
    reply = parsed
    releaseIfReady()
    return true
  }

  /// Records the native terminal result once. Cleanup uncertainty is terminal
  /// for ordinary release and cannot be upgraded by a later callback.
  func markNativeSettled(opened: Bool, cleanupSafe: Bool) {
    precondition(Thread.isMainThread)
    guard !retired, !invalidated else { return }
    if nativeSettled == nil { nativeSettled = (opened, cleanupSafe) }
    releaseIfReady()
  }

  func markSecretChildDetached() {
    precondition(Thread.isMainThread)
    guard !retired, !invalidated else { return }
    secretChildDetached = true
    releaseIfReady()
  }

  /// The caller proves that this lease is already beneath a privacy cover or
  /// an opaque successor. Retirement removes only this lease's public surface.
  func retireUnderOpaqueSuccessor() {
    precondition(Thread.isMainThread)
    guard !retired else { return }
    retired = true
    releaseOnce()
  }

  private func releaseIfReady() {
    guard !retired, !invalidated, !released, !checkingIdentity, secretChildDetached,
          let nativeSettled, nativeSettled.cleanupSafe,
          case let .surface(surface)? = reply,
          surface != .home || nativeSettled.opened else { return }

    checkingIdentity = true
    let current = isCurrent(surface)
    checkingIdentity = false
    guard !retired, !released else { return }
    guard current else {
      invalidated = true
      return
    }
    releaseOnce()
  }

  private func releaseOnce() {
    guard !released else { return }
    released = true
    release()
  }

  private static func parseReply(_ value: Any?, epoch: Int64) -> Reply? {
    guard let map = value as? [String: Any],
          Set(map.keys) == ["version", "epoch", "surface"],
          integer(map["version"]) == 1,
          integer(map["epoch"]) == epoch,
          epoch > 0 else { return nil }
    if map["surface"] is NSNull { return .nack }
    guard let raw = map["surface"] as? String,
          let surface = Surface(rawValue: raw) else { return nil }
    return .surface(surface)
  }

  private static func integer(_ value: Any?) -> Int64? {
    guard let number = value as? NSNumber,
          CFGetTypeID(number) != CFBooleanGetTypeID(),
          ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"].contains(String(cString: number.objCType)),
          number.int64Value > 0, number.uint64Value <= UInt64(Int64.max) else { return nil }
    return number.int64Value
  }
}
