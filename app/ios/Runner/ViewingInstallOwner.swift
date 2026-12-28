import Darwin
import Foundation

final class IOSViewingInstallOwner {
  private let lock = NSLock()
  private let cancelNative: (VaultNativeToken) -> UInt32
  private var token: VaultNativeToken
  private var closed = false

  init(_ token: inout VaultNativeToken, cancel: @escaping (VaultNativeToken) -> UInt32) {
    self.token = token
    cancelNative = cancel
    withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
  }

  func withToken<T>(_ body: (VaultNativeToken) -> T) -> T? {
    lock.lock()
    guard !closed else { lock.unlock(); return nil }
    var borrowed = token
    lock.unlock()
    defer { withUnsafeMutableBytes(of: &borrowed) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    return body(borrowed)
  }

  private func takeToken() -> VaultNativeToken? {
    lock.lock()
    guard !closed else { lock.unlock(); return nil }
    let owned = token
    closed = true
    withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    lock.unlock()
    return owned
  }

  func commit(_ body: (VaultNativeToken) -> UInt32) -> Bool {
    guard var owned = takeToken() else { return false }
    defer { withUnsafeMutableBytes(of: &owned) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    guard body(owned) == 0 else {
      _ = cancelNative(owned)
      return false
    }
    return true
  }

  private func cancelOwned() -> Bool {
    guard var owned = takeToken() else { return true }
    defer { withUnsafeMutableBytes(of: &owned) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    return VaultNativeStatusTable.releasedStatuses.contains(cancelNative(owned))
  }

  @discardableResult
  func cancel() -> Bool { cancelOwned() }

  deinit {
    _ = cancel()
    withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
  }
}
