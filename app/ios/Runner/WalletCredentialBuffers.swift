import Foundation

/// Owns native sensitive bytes. Roots and seeds stay off Swift String/Data and Flutter.
final class IOSWalletBytes {
  let pointer: UnsafeMutablePointer<UInt8>
  let count: Int
  init(count: Int) {
    self.count = count; pointer = .allocate(capacity: max(1,count))
    pointer.initialize(repeating: 0, count: max(1,count))
  }
  func withBytes<T>(_ body: (UnsafeBufferPointer<UInt8>) throws -> T) rethrows -> T {
    try body(UnsafeBufferPointer(start:pointer,count:count))
  }
  func erase() {
    IOSSharedSpendBytes.erase(UnsafeMutableRawBufferPointer(start: pointer, count: max(1, count)))
  }

  /// All Data aliases share this allocation until the last consumer releases it.
  func erasingData() -> Data {
    Data(bytesNoCopy: pointer, count: count, deallocator: .custom { [self] _, _ in erase() })
  }

  /// The channel may retain its own copy after the source capability is retired.
  func transportCopy() -> Data {
    let copy = IOSWalletBytes(count: count)
    copy.pointer.update(from: pointer, count: count)
    return copy.erasingData()
  }

  static func tokenData(_ token: VaultNativeToken, prefix: UInt8? = nil) -> Data {
    withUnsafeBytes(of: token) { bytes in
      let offset = prefix == nil ? 0 : 1
      let storage = IOSWalletBytes(count: offset + bytes.count)
      if let prefix { storage.pointer[0] = prefix }
      UnsafeMutableRawBufferPointer(start: storage.pointer + offset, count: bytes.count)
        .copyMemory(from: bytes)
      return storage.erasingData()
    }
  }
  deinit { erase(); pointer.deallocate() }
}

/// Bounded native credential storage. UIKit renders only bullets for PINs and
/// clears the secure password field before this owner is transferred.
final class IOSWalletPIN {
  static let pinCount = Int(VAULT_LIMIT_PIN_DIGITS)
  static let count = pinCount
  static let passwordMinimum = Int(VAULT_LIMIT_PASSWORD_MIN_BYTES)
  static let passwordMaximum = Int(VAULT_LIMIT_PASSWORD_MAX_BYTES)
  let method: IOSWalletCredentialMethod
  private let bytes = IOSWalletBytes(count: passwordMaximum)
  private(set) var length = 0
  var isComplete: Bool {
    switch method {
    case .pin: return length == Self.pinCount
    case .password: return length >= Self.passwordMinimum && length <= Self.passwordMaximum
    }
  }

  init(method: IOSWalletCredentialMethod = .pin) { self.method = method }

  /// Adopts a complete bounded channel submission without constructing a String
  /// or retaining a codec view. Only this native owner reaches the worker.
  static func adoptingASCII(
    _ input: UnsafeBufferPointer<UInt8>, method: IOSWalletCredentialMethod
  ) -> IOSWalletPIN? {
    switch method {
    case .pin:
      guard input.count == pinCount, input.allSatisfy({ (0x30...0x39).contains($0) }) else { return nil }
    case .password:
      guard (passwordMinimum...passwordMaximum).contains(input.count),
            input.allSatisfy({ (0x21...0x7e).contains($0) }),
            input.contains(where: { (0x41...0x5a).contains($0) || (0x61...0x7a).contains($0) }),
            input.contains(where: { (0x30...0x39).contains($0) }),
            input.contains(where: {
              !((0x30...0x39).contains($0) || (0x41...0x5a).contains($0) || (0x61...0x7a).contains($0))
            }) else { return nil }
    }
    guard let source = input.baseAddress else { return nil }
    let owned = IOSWalletPIN(method: method)
    owned.bytes.pointer.update(from: source, count: input.count)
    owned.length = input.count
    return owned
  }

  func append(_ digit: UInt8) -> Bool {
    guard method == .pin, length < Self.pinCount, digit < 10 else { return false }
    bytes.pointer[length] = 48 + digit
    length += 1
    return true
  }

  func removeLast() {
    guard length > 0 else { return }
    length -= 1
    bytes.pointer[length] = 0
  }
  func matches(_ other: IOSWalletPIN) -> Bool {
    guard method == other.method, isComplete, other.isComplete, length == other.length else { return false }
    var difference: UInt8 = 0
    for index in 0..<length { difference |= bytes.pointer[index] ^ other.bytes.pointer[index] }
    return difference == 0
  }
  func withBytes<T>(_ body: (UnsafeBufferPointer<UInt8>) throws -> T) rethrows -> T {
    precondition(isComplete)
    return try body(UnsafeBufferPointer(start: bytes.pointer, count: length))
  }
  #if DEBUG
  var testBackingBytesAllZero: Bool {
    bytes.withBytes { $0.allSatisfy { $0 == 0 } }
  }
  #endif
  func erase() { bytes.erase(); length = 0 }
  deinit { erase() }
}
