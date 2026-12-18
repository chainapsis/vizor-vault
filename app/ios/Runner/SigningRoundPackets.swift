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
  private let lock = NSLock()
  private var modules: [UInt8]

  init(size: Int, modules: [UInt8]) {
    self.size = size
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
/// canonical signing-round ABI. Rust owns the review contract and re-reads it
/// strictly before export; Flutter decodes it for display. This owner only
/// bounds the projected response QR and extracts the correlation facts.
final class IOSSigningRoundReview {
  let review: [String: Any]
  private(set) var binding: [UInt8]
  let operationId: String
  let requestDigest: String
  let memberCount: Int
  let canonicalBytes: Int
  let fragmentCount: Int

  init?(bytes: UnsafeBufferPointer<UInt8>, binding: [UInt8]) {
    guard binding.count == 32, !bytes.isEmpty, bytes.count <= IOSSigningRoundLimits.maximumReviewBytes,
          Self.hasOnlyIntegerNumberTokens(bytes),
          let object = try? JSONSerialization.jsonObject(with: Data(buffer: bytes)),
          let review = object as? [String: Any],
          let operationId = review["operation_id"] as? String,
          let requestDigest = review["request_digest"] as? String,
          let memberCount = Self.positive(review["member_count"], maximum: IOSSigningRoundLimits.maximumMembers),
          let purpose = review["purpose"] as? String,
          IOSSigningRoundLimits.supportsPurpose(purpose),
          let geometry = review["projected_response_geometry"] as? [String: Any],
          Set(geometry.keys) == SigningReviewKeys.projectedResponseGeometry,
          let canonicalBytes = Self.positive(geometry["canonical_bytes"], maximum: IOSSigningRoundLimits.maximumResponseBytes),
          let fragmentCount = Self.positive(geometry["fragment_count"], maximum: IOSSigningRoundLimits.maximumFrames),
          geometry["max_qr_side"] is NSNull, geometry["qr_payload_bytes"] is NSNull
    else { return nil }
    self.review = review
    self.binding = binding
    self.operationId = operationId
    self.requestDigest = requestDigest
    self.memberCount = memberCount
    self.canonicalBytes = canonicalBytes
    self.fragmentCount = fragmentCount
  }

  /// Foundation may normalize an integral JSON decimal such as `1.0` to an
  /// integer NSNumber. Preserve the canonical integer-only wire contract before
  /// JSONSerialization erases that distinction. JSONSerialization remains the
  /// grammar authority after this bounded lexical pass.
  static func hasOnlyIntegerNumberTokens(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
    var index = 0
    var insideString = false
    var escaped = false
    while index < bytes.count {
      let byte = bytes[index]
      if insideString {
        if escaped { escaped = false }
        else if byte == 0x5c { escaped = true }
        else if byte == 0x22 { insideString = false }
        index += 1
        continue
      }
      if byte == 0x22 {
        insideString = true
        index += 1
        continue
      }
      if byte == 0x2d || (0x30...0x39).contains(byte) {
        index += 1
        while index < bytes.count, (0x30...0x39).contains(bytes[index]) { index += 1 }
        if index < bytes.count, [UInt8(0x2e), 0x45, 0x65].contains(bytes[index]) { return false }
        continue
      }
      index += 1
    }
    return true
  }

  deinit { close() }

  var bindingHex: String { IOSSharedSpendBytes.hex(binding) }

  func close() {
    binding.withUnsafeMutableBytes { IOSSharedSpendBytes.erase($0) }
    binding.removeAll(keepingCapacity: false)
  }

  private static func positive(_ value: Any?, maximum: Int) -> Int? {
    guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
          !["f", "d"].contains(String(cString: value.objCType)),
          let integer = Int(value.stringValue), (1...maximum).contains(integer) else { return nil }
    return integer
  }
}

/// Bounded public response metadata. Matrices are generated individually by
/// the native indexed-frame ABI; this owner never retains a frame list.
final class IOSSigningRoundMetadata {
  struct Identity: Equatable {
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

    func countForSlot(_ index: Int) -> Int? {
      guard index >= 0 else { return nil }
      var position = index
      for count in [frameCount] + coarserFrameCounts {
        if position < count { return count }
        position -= count
      }
      return position < repairFrameCount ? frameCount : nil
    }

    /// Whether a slot shows the primary density, whose side the metadata bounds.
    func isPrimarySlot(_ index: Int) -> Bool {
      let repair = index - frameCount - coarserFrameCounts.reduce(0, +)
      return (0..<frameCount).contains(index) || (0..<repairFrameCount).contains(repair)
    }

  }
  private static let fields: Set<String> = [
    "ok", "kind", "protocolVersion", "operationId", "requestDigest",
    "aggregateReviewHash", "itemCount", "canonicalBytes", "frameCount", "maxSide",
    "coarserFrameCounts", "repairFrameCount",
  ]
  let identity: Identity
  private(set) var isClosed = false
  var operationId: String { identity.operationId }
  var count: Int { identity.frameCount }

  init?(bytes: UnsafeBufferPointer<UInt8>) {
    guard !bytes.isEmpty, bytes.count <= IOSSigningRoundLimits.maximumMetadataBytes,
          let object = try? JSONSerialization.jsonObject(with: Data(buffer: bytes)),
          let value = object as? [String: Any], Set(value.keys) == Self.fields,
          let ok = value["ok"] as? NSNumber, CFGetTypeID(ok) == CFBooleanGetTypeID(), ok.boolValue,
          value["kind"] as? String == "signingRoundResponse",
          Self.integer(value["protocolVersion"]) == 1,
          ["operationId", "requestDigest", "aggregateReviewHash"].allSatisfy({
            guard let digest = value[$0] as? String else { return false }
            return IOSSharedSpendBytes.isDigest(digest)
          }),
          let items = Self.integer(value["itemCount"]),
          (1...IOSSigningRoundLimits.maximumMembers).contains(items),
          let bytes = Self.integer(value["canonicalBytes"]), (1...IOSSigningRoundLimits.maximumEnvelopeBytes).contains(bytes),
          let count = Self.integer(value["frameCount"]), (1...IOSSigningRoundLimits.maximumFrames).contains(count),
          let side = Self.integer(value["maxSide"]), (21...IOSSigningRoundLimits.maximumSide).contains(side), side % 4 == 1,
          let coarser = Self.schedule(value["coarserFrameCounts"], after: count),
          let repair = Self.integer(value["repairFrameCount"]),
          // Bound the repair tail by the unique fragments left after all cycles.
          case let originals = count + coarser.reduce(0, +),
          case let budget = IOSSigningRoundLimits.responseUniqueFragments - originals,
          budget >= 0, repair >= 0, repair <= IOSSigningRoundLimits.repairSlotsPerFragment * budget,
          repair <= IOSSigningRoundLimits.maximumResponseSlots - originals
    else { return nil }
    identity = Identity(operationId: value["operationId"] as! String,
      requestDigest: value["requestDigest"] as! String, aggregateReviewHash: value["aggregateReviewHash"] as! String,
      itemCount: items,
      canonicalBytes: bytes, frameCount: count, maxSide: side,
      coarserFrameCounts: coarser, repairFrameCount: repair)
  }

  func matches(_ review: IOSSigningRoundReview) -> Bool {
    // A validated review already applies its purpose-specific byte/frame caps.
    // Unclassified metadata is publishable only with that exact projection.
    guard !isClosed, operationId == review.operationId, identity.requestDigest == review.requestDigest,
      identity.aggregateReviewHash == review.bindingHex,
      review.memberCount == identity.itemCount,
      review.canonicalBytes == identity.canonicalBytes,
      review.fragmentCount == count else { return false }
    return true
  }

  func close() { isClosed = true }

  private static func integer(_ value: Any?) -> Int? {
    guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
      !["f", "d"].contains(String(cString: value.objCType)) else { return nil }
    return Int(value.stringValue)
  }

  /// Rust derives the schedule; this only bounds it. Each coarser cycle is longer than the one
  /// before and within the fragment cap.
  private static func schedule(_ value: Any?, after frameCount: Int) -> [Int]? {
    guard let raw = value as? [Any], raw.count <= IOSSigningRoundLimits.maximumCoarserCycles else { return nil }
    var previous = frameCount
    var counts: [Int] = []
    for item in raw {
      guard let count = integer(item), count > previous,
        count <= IOSSigningRoundLimits.maximumCycleFrames else { return nil }
      counts.append(count)
      previous = count
    }
    if counts.count == 2 && counts[0] > IOSSigningRoundLimits.maximumFirstOfPair { return nil }
    return counts
  }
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
  func copy(index: Int, metadata: IOSSigningRoundMetadata.Identity) -> Result<IOSSharedSpendFrame, IOSVaultFailure> {
    guard !disposed else { return .failure(.native) }
    if result.status != 0 {
      guard result.modules.data == nil, result.modules.len == 0, result.index == 0,
        result.frame_count == 0, result.side == 0
      else { return .failure(.native) }
      return .failure(VaultNativeStatusTable.roundPacketFailure(result.status))
    }
    let maximumSide = metadata.isPrimarySlot(index) ? metadata.maxSide : IOSSigningRoundLimits.maximumSide
    guard let count = metadata.countForSlot(index),
      result.index == index, result.frame_count == count,
      (21...maximumSide).contains(Int(result.side)), result.side % 4 == 1,
      let data = result.modules.data, result.modules.len == Int(result.side) * Int(result.side) else { return .failure(.native) }
    let bytes = UnsafeBufferPointer(start: data, count: result.modules.len)
    guard bytes.allSatisfy({ $0 == 0x30 || $0 == 0x31 }) else { return .failure(.native) }
    return .success(IOSSharedSpendFrame(size: Int(result.side), modules: Array(bytes)))
  }
}

enum IOSSigningRoundFinishOutcome {
  case success(VaultRoundResponseHandle)
  case failure(IOSVaultFailure)
  /// A successful, well-formed approval lease elapsed before protected admission.
  case approvalLeaseExpired
}
