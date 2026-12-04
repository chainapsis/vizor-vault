import Foundation

/// UI availability mirrors BIP39's NFKD comparison without trimming or folding
/// case. The temporary native UTF-16 allocations are wiped before returning;
/// as with UIKit entry, Foundation may make its own internal copies.
enum IOSPassphraseConfirmation {
  static func matches(_ first: String, _ confirmation: String) -> Bool {
    guard !first.isEmpty, !confirmation.isEmpty else { return false }
    func normalized(_ value: String, compare: (CFString) -> Bool) -> Bool {
      let source = value as CFString
      let count = CFStringGetLength(source)
      guard count <= IOSPassphraseUTF8.maximumUTF16Units else { return false }
      let capacity = IOSPassphraseUTF8.maximumUTF16Units * 32
      let buffer = UnsafeMutablePointer<UniChar>.allocate(capacity: capacity)
      buffer.initialize(repeating: 0, count: capacity)
      defer {
        _ = memset_s(buffer, capacity * MemoryLayout<UniChar>.stride, 0,
          capacity * MemoryLayout<UniChar>.stride)
        buffer.deallocate()
      }
      CFStringGetCharacters(source, CFRange(location: 0, length: count), buffer)
      guard let text = CFStringCreateMutableWithExternalCharactersNoCopy(
        kCFAllocatorDefault, buffer, count, capacity, kCFAllocatorNull) else { return false }
      CFStringNormalize(text, .KD)
      return compare(text)
    }
    return normalized(first) { lhs in
      normalized(confirmation) { rhs in CFStringCompare(lhs, rhs, []) == .compareEqualTo }
    }
  }
}

/// A short-lived UTF-8 allocation owned by the app. UIKit and Foundation may
/// retain their own text copies; this type only guarantees erasure of the
/// allocation it owns.
final class IOSPassphraseUTF8 {
  static let maximumUTF16Units = 1024
  private let pointer: UnsafeMutablePointer<UInt8>
  private let capacity: Int
  let count: Int
  private var closed = false

  init?(_ value: String) {
    let source = value as CFString
    let units = CFStringGetLength(source)
    guard units <= Self.maximumUTF16Units else { return nil }
    let capacity = CFStringGetMaximumSizeForEncoding(units, CFStringBuiltInEncodings.UTF8.rawValue)
    guard capacity >= 0 else { return nil }
    self.capacity = max(1, capacity)
    pointer = .allocate(capacity: self.capacity)
    var used = 0
    let consumed = CFStringGetBytes(
      source, CFRange(location: 0, length: units), CFStringBuiltInEncodings.UTF8.rawValue,
      0, false, pointer, capacity, &used)
    guard consumed == units else {
      _ = memset_s(pointer, max(1, capacity), 0, max(1, capacity))
      pointer.deallocate()
      return nil
    }
    count = used
  }

  func withBytes<T>(_ body: (UnsafeBufferPointer<UInt8>) -> T) -> T? {
    guard !closed else { return nil }
    return body(UnsafeBufferPointer(start: pointer, count: count))
  }

  func close() {
    guard !closed else { return }
    closed = true
    _ = memset_s(pointer, capacity, 0, capacity)
  }

  deinit {
    close()
    pointer.deallocate()
  }
}

/// Owns exactly one pending passphrase-context token. A successful submit may
/// retry platform authentication under the same accepted token.
final class IOSPassphraseContextOwner {
  enum Phase { case input, submitted, prepared, closing, closed }
  let id: String
  private let lock = NSLock()
  private let cancelNative: (VaultNativeToken) -> UInt32
  private var token: VaultNativeToken
  private var phase: Phase = .input
  private var cancelDeadline: TimeInterval?
  private static let cleanupBudget: TimeInterval = 120
  private static let retryDelay: TimeInterval = 0.01

  init(
    id: String, token: inout VaultNativeToken,
    cancel: @escaping (VaultNativeToken) -> UInt32
  ) {
    self.id = id
    self.token = token
    cancelNative = cancel
    withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
  }

  func submit(
    first: UnsafeBufferPointer<UInt8>, confirmation: UnsafeBufferPointer<UInt8>,
    body: (VaultNativeToken, UnsafeBufferPointer<UInt8>, UnsafeBufferPointer<UInt8>) -> UInt32
  ) -> UInt32? {
    lock.lock()
    guard phase == .input else { lock.unlock(); return nil }
    var borrowed = token
    lock.unlock()
    let status = body(borrowed, first, confirmation)
    withUnsafeMutableBytes(of: &borrowed) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    lock.lock()
    defer { lock.unlock() }
    guard phase == .input else { return nil }
    if status == 0 { phase = .submitted }
    return status
  }

  func prepare(_ body: (VaultNativeToken) -> UInt32) -> UInt32? {
    lock.lock()
    guard phase == .submitted else { lock.unlock(); return nil }
    var borrowed = token
    lock.unlock()
    let status = body(borrowed)
    withUnsafeMutableBytes(of: &borrowed) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    lock.lock()
    defer { lock.unlock() }
    guard phase == .submitted else { return nil }
    if status == 0 { phase = .prepared }
    return status
  }

  func withSubmittedToken<T>(_ body: (VaultNativeToken) -> T) -> T? {
    lock.lock()
    guard phase == .submitted else { lock.unlock(); return nil }
    var borrowed = token
    lock.unlock()
    defer { withUnsafeMutableBytes(of: &borrowed) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    return body(borrowed)
  }

  func commit(_ body: (VaultNativeToken) -> UInt32) -> Bool {
    lock.lock()
    guard phase == .prepared else { lock.unlock(); return false }
    var owned = token
    phase = .closed
    withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    lock.unlock()
    defer { withUnsafeMutableBytes(of: &owned) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    guard body(owned) == 0 else {
      _ = cancelNative(owned)
      return false
    }
    return true
  }

  @discardableResult
  func cancel() -> Bool {
    lock.lock()
    guard phase != .closed else { lock.unlock(); return true }
    phase = .closing
    let deadline = cancelDeadline ?? (IOSMonotonicClock.now() + Self.cleanupBudget)
    cancelDeadline = deadline
    var borrowed = token
    lock.unlock()
    defer { withUnsafeMutableBytes(of: &borrowed) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    while true {
      let status = cancelNative(borrowed)
      switch status {
      case 0, 2, 15:
        lock.lock()
        // Concurrent stale-delivery and retirement cleanup can both drain the
        // same exact owner. Once either caller reaches a terminal native
        // result, the other terminal result confirms the same owner is gone.
        // Treat that already-closed state as idempotent success rather than
        // latching a storage cleanup fault.
        if phase == .closed { lock.unlock(); return true }
        guard phase == .closing else { lock.unlock(); return false }
        phase = .closed
        withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
        lock.unlock()
        return true
      case 4, 5:
        guard IOSMonotonicClock.now() < deadline else { return false }
        Thread.sleep(forTimeInterval: Self.retryDelay)
      default:
        return false
      }
    }
  }

  var canRetryAuthentication: Bool {
    lock.lock(); defer { lock.unlock() }
    return phase == .submitted
  }

  deinit {
    _ = cancel()
    withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
  }
}

enum IOSPassphraseContextKind: String { case base, passphrase, unavailable }

enum IOSPassphraseRequest {
  static func parsesStatus(_ arguments: Any?) -> Bool {
    guard let source = arguments as? [String: Any], Set(source.keys) == ["version"],
          let version = source["version"] as? NSNumber,
          CFGetTypeID(version) != CFBooleanGetTypeID(),
          ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"].contains(String(cString: version.objCType)),
          version.int64Value == 1 else { return false }
    return true
  }
}
