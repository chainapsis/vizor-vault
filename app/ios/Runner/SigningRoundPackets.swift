import Flutter
import Foundation
import Security

/// The signing request lifecycle is native-owned from camera admission through
/// response concealment. Flutter receives review facts and one QR matrix at a
/// time; it never receives protected custody bytes or canonical response CBOR.
enum IOSSharedSpendBytes {
  static func randomAlias() -> String? {
    var bytes = [UInt8](repeating: 0, count: 32)
    guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
    return hex(bytes)
  }

  static func isDigest(_ value: String) -> Bool {
    value.utf8.count == 64 && value.utf8.allSatisfy {
      (48...57).contains($0) || (97...102).contains($0)
    }
  }

  static func hex<T>(_ value: T) -> String {
    withUnsafeBytes(of: value) { hex($0) }
  }

  static func hex<C: Collection>(_ bytes: C) -> String where C.Element == UInt8 {
    bytes.map { String(format: "%02x", $0) }.joined()
  }

  #if DEBUG
  // A test can count completed wipes without receiving the pointer or its contents.
  @TaskLocal static var observeErase: ((Int, Bool) -> Void)?
  #endif

  static func sameToken(_ lhs: VaultNativeToken, _ rhs: VaultNativeToken) -> Bool {
    withUnsafeBytes(of: lhs) { left in
      withUnsafeBytes(of: rhs) { right in
        var difference: UInt8 = 0
        for index in left.indices { difference |= left[index] ^ right[index] }
        return difference == 0
      }
    }
  }

  static func erase(_ bytes: UnsafeMutableRawBufferPointer) {
    _ = memset_s(bytes.baseAddress, bytes.count, 0, bytes.count)
    #if DEBUG
    observeErase?(bytes.count, bytes.allSatisfy { $0 == 0 })
    #endif
  }
}

/// Owns one fixed-size C handle. A queued borrow can outlive the cleanup
/// request, so it uses a separate, scoped copy and never holds the lock in C.
final class IOSNativeHandle<Value: BitwiseCopyable> {
  private let lock = NSLock()
  private var storage: Value
  private var closed = false

  init(_ value: Value) { storage = value }
  deinit { close() }

  func close() {
    lock.lock(); defer { lock.unlock() }
    guard !closed else { return }
    closed = true
    withUnsafeMutableBytes(of: &storage) { IOSSharedSpendBytes.erase($0) }
  }

  /// Synchronous calls on the owning executor borrow the current C value.
  var value: Value {
    lock.lock(); defer { lock.unlock() }
    return storage
  }

  func withValue<T>(_ body: (Value) throws -> T) rethrows -> T? {
    lock.lock()
    guard !closed else { lock.unlock(); return nil }
    var value = storage
    lock.unlock()
    defer { withUnsafeMutableBytes(of: &value) { IOSSharedSpendBytes.erase($0) } }
    return try body(value)
  }
}

/// Exact canonical signing-round lease held only across one fresh protected
/// vault read. Successful finish transfers the response capabilities out.
final class IOSSigningRoundLeaseOwner {
  private let lock = NSLock()
  private var token: VaultNativeToken
  private var closed = false

  init(taking token: inout VaultNativeToken) {
    self.token = token
    withUnsafeMutableBytes(of: &token) { IOSSharedSpendBytes.erase($0) }
  }

  deinit { close() }

  func withToken<T>(_ body: (VaultNativeToken) -> T) -> T? {
    lock.lock(); guard !closed else { lock.unlock(); return nil }
    var copy = token; lock.unlock()
    defer { withUnsafeMutableBytes(of: &copy) { IOSSharedSpendBytes.erase($0) } }
    return body(copy)
  }

  func close() {
    lock.lock()
    closed = true
    withUnsafeMutableBytes(of: &token) { IOSSharedSpendBytes.erase($0) }
    lock.unlock()
  }
  private var rolledBack = false

  func rollback(_ body: (VaultNativeToken) -> UInt32) -> Bool {
    lock.lock()
    // The keypad can roll back just before the action timer observes expiry.
    // Reuse only that owner's cleanup receipt, never its lease.
    guard !closed else {
      let confirmed = rolledBack
      lock.unlock()
      return confirmed
    }
    var copy = token
    closed = true
    withUnsafeMutableBytes(of: &token) { IOSSharedSpendBytes.erase($0) }
    lock.unlock()
    defer { withUnsafeMutableBytes(of: &copy) { IOSSharedSpendBytes.erase($0) } }
    let success = body(copy) == 0
    lock.lock(); rolledBack = success; lock.unlock()
    return success
  }
}

final class IOSSharedSpendFrame {
  let size: Int
  /// The length of the cycle this frame belongs to.
  let count: Int
  private let lock = NSLock()
  private var modules: [UInt8]

  init(size: Int, count: Int, modules: [UInt8]) {
    self.size = size
    self.count = count
    self.modules = modules
  }

  deinit { close() }

  func string() -> String? {
    lock.lock(); defer { lock.unlock() }
    guard !modules.isEmpty else { return nil }
    return String(bytes: modules, encoding: .utf8)
  }

  func typedData() -> FlutterStandardTypedData? {
    lock.lock(); defer { lock.unlock() }
    guard !modules.isEmpty else { return nil }
    return FlutterStandardTypedData(bytes: Data(modules))
  }

  func close() {
    lock.lock()
    modules.withUnsafeMutableBytes { bytes in
      _ = memset_s(bytes.baseAddress, bytes.count, 0, bytes.count)
    }
    modules.removeAll(keepingCapacity: false)
    lock.unlock()
  }
}

/// Native lifecycle owner for one signing request. Protected reads are
/// injected by IOSVaultCoordinator so this type cannot become a plaintext
/// custody getter.
final class IOSSigningRoundReviewBuffer {
  private let lock = NSLock()
  private var allocation: VaultMobileBuffer
  let status: UInt32

  init(_ result: VaultRoundReviewResult) {
    status = result.status
    allocation = result.review_json
  }

  deinit { close() }

  func close() {
    lock.lock()
    let owned = allocation
    allocation = VaultMobileBuffer(data: nil, len: 0)
    lock.unlock()
    vault_mobile_free(owned)
  }

  func withBytes<T>(_ body: (UnsafeBufferPointer<UInt8>) -> T) -> T? {
    lock.lock(); defer { lock.unlock() }
    guard status == 0, let data = allocation.data, allocation.len > 0,
          allocation.len <= NativeBridge.maximumPayloadBytes else { return nil }
    return body(UnsafeBufferPointer(start: data, count: allocation.len))
  }
}

/// Rust signing review and the exact 32-byte approval binding returned by the
/// canonical signing-round ABI. Rust owns every bound and Flutter decodes the
/// review for display. This owner only reads the correlation facts.
final class IOSSigningRoundReview {
  let review: [String: Any]
  private(set) var binding: [UInt8]
  let operationId: String
  let requestDigest: String
  let memberCount: Int
  let canonicalBytes: Int
  let fragmentCount: Int

  init?(bytes: UnsafeBufferPointer<UInt8>, binding: [UInt8]) {
    guard binding.count == 32,
          let review = try? JSONSerialization.jsonObject(with: Data(buffer: bytes)) as? [String: Any],
          let operationId = review["operation_id"] as? String,
          let requestDigest = review["request_digest"] as? String,
          let memberCount = review["member_count"] as? Int,
          let geometry = review["projected_response_geometry"] as? [String: Any],
          let canonicalBytes = geometry["canonical_bytes"] as? Int,
          let fragmentCount = geometry["fragment_count"] as? Int
    else { return nil }
    self.review = review
    self.binding = binding
    self.operationId = operationId
    self.requestDigest = requestDigest
    self.memberCount = memberCount
    self.canonicalBytes = canonicalBytes
    self.fragmentCount = fragmentCount
  }

  deinit { close() }

  var bindingHex: String { IOSSharedSpendBytes.hex(binding) }

  func close() {
    binding.withUnsafeMutableBytes { IOSSharedSpendBytes.erase($0) }
    binding.removeAll(keepingCapacity: false)
  }
}

/// Public response metadata as Rust derived it. Matrices are generated one at a
/// time by the indexed-frame ABI; this owner never retains a frame list.
final class IOSSigningRoundMetadata {
  struct Identity: Equatable, Decodable {
    let operationId: String
    let requestDigest: String
    let aggregateReviewHash: String
    let itemCount: Int
    let canonicalBytes: Int
    let frameCount: Int
    let maxSide: Int
    /// Rust's schedule: the coarser cycles after the primary one, then the primary playback's
    /// repair tail.
    let coarserFrameCounts: [Int]
    let repairFrameCount: Int
  }
  let identity: Identity
  private(set) var isClosed = false

  init?(bytes: UnsafeBufferPointer<UInt8>) {
    guard let identity = try? JSONDecoder().decode(Identity.self, from: Data(buffer: bytes)) else { return nil }
    self.identity = identity
  }

  func matches(_ review: IOSSigningRoundReview) -> Bool {
    !isClosed && identity.operationId == review.operationId && identity.requestDigest == review.requestDigest &&
      identity.aggregateReviewHash == review.bindingHex && identity.itemCount == review.memberCount &&
      identity.canonicalBytes == review.canonicalBytes && identity.frameCount == review.fragmentCount
  }

  func close() { isClosed = true }
}

/// Revokes exactly one display generation before queued work can publish.
/// The worker reads only this lock-protected bit, never a UIKit/Main predicate.
final class IOSSigningRoundFrameFence {
  private let lock = NSLock()
  private var open = true
  var isCurrent: Bool { lock.lock(); defer { lock.unlock() }; return open }
  func close() { lock.lock(); open = false; lock.unlock() }
}

/// Owns one C allocation through validation/copy. Every path disposes the exact
/// original allocation once; a successful platform copy has its own erasure.
final class IOSSigningRoundFrameBuffer {
  private var result: VaultRoundFrameResult
  private let free: (VaultMobileBuffer) -> Void
  private var disposed = false
  init(_ result: VaultRoundFrameResult, free: @escaping (VaultMobileBuffer) -> Void = vault_mobile_free) {
    self.result = result; self.free = free
  }
  deinit { close() }
  var nativeStatus: UInt32 { result.status }
  func close() {
    guard !disposed else { return }; disposed = true
    let owned = result.modules
    result.modules = VaultMobileBuffer(data: nil, len: 0)
    free(owned)
  }
  func copy() -> Result<IOSSharedSpendFrame, IOSVaultFailure> {
    guard !disposed else { return .failure(.native) }
    guard result.status == 0 else { return .failure(VaultNativeStatusTable.roundPacketFailure(result.status)) }
    guard let data = result.modules.data, result.modules.len == Int(result.side) * Int(result.side)
    else { return .failure(.native) }
    return .success(IOSSharedSpendFrame(
      size: Int(result.side), count: Int(result.frame_count),
      modules: Array(UnsafeBufferPointer(start: data, count: result.modules.len))))
  }
}

enum IOSSigningRoundFinishOutcome {
  case success(VaultRoundResponseHandle)
  case failure(IOSVaultFailure)
  /// A successful, well-formed approval lease elapsed before protected admission.
  case approvalLeaseExpired
}
