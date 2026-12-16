import Flutter
import Foundation
import Security

/// Channel parsing for the canonical signing-round product path. Native
/// capabilities never cross this boundary; `handle`, `reviewId`, and
/// `displayId` are presentation aliases minted by the app.
enum IOSSigningRoundRequest {
  static func id(_ arguments: Any?) -> String? { IOSAccountReveal.parse(arguments) }

  static func acknowledgeHidden(_ arguments: Any?) -> (id: String, handle: String)? {
    cancelScan(arguments)
  }

  static func cancelScan(_ arguments: Any?) -> (id: String, handle: String)? {
    guard let source = arguments as? [String: Any],
          Set(source.keys) == ["version", "id", "handle"],
          let version = source["version"], let candidate = source["id"],
          let id = IOSAccountReveal.parse(["version": version, "id": candidate]),
          let handle = source["handle"] as? String, IOSSharedSpendBytes.isDigest(handle)
    else { return nil }
    return (id, handle)
  }

  static func cancelReview(_ arguments: Any?) -> (id: String, reviewId: String)? {
    guard let source = arguments as? [String: Any],
          Set(source.keys) == ["version", "id", "reviewId"],
          let version = source["version"], let candidate = source["id"],
          let id = IOSAccountReveal.parse(["version": version, "id": candidate]),
          let reviewId = source["reviewId"] as? String,
          IOSSharedSpendBytes.isDigest(reviewId)
    else { return nil }
    return (id, reviewId)
  }

  static func finish(_ arguments: Any?) -> (id: String, reviewId: String, binding: String)? {
    guard let source = arguments as? [String: Any],
          Set(source.keys) == ["version", "id", "reviewId", "binding"],
          let version = source["version"], let candidate = source["id"],
          let id = IOSAccountReveal.parse(["version": version, "id": candidate]),
          let reviewId = source["reviewId"] as? String,
          let binding = source["binding"] as? String,
          IOSSharedSpendBytes.isDigest(reviewId), IOSSharedSpendBytes.isDigest(binding)
    else { return nil }
    return (id, reviewId, binding)
  }

  static func frame(_ arguments: Any?) -> (id: String, displayId: String, index: Int)? {
    guard let source = arguments as? [String: Any],
          Set(source.keys) == ["version", "id", "displayId", "index"],
          let version = source["version"], let candidate = source["id"],
          let id = IOSAccountReveal.parse(["version": version, "id": candidate]),
          let displayId = source["displayId"] as? String,
          IOSSharedSpendBytes.isDigest(displayId),
          let index = source["index"] as? NSNumber,
          CFGetTypeID(index) != CFBooleanGetTypeID(),
          ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"].contains(String(cString: index.objCType)),
          // The response's slot schedule bounds the index where the display is known; here
          // it only has to be a slot index that Rust receives.
          index.int64Value >= 0, index.int64Value <= Int64(UInt32.max)
    else { return nil }
    return (id, displayId, index.intValue)
  }

  static func conceal(_ arguments: Any?) -> (id: String, displayId: String)? {
    guard let source = arguments as? [String: Any],
          Set(source.keys) == ["version", "id", "displayId"],
          let version = source["version"], let candidate = source["id"],
          let id = IOSAccountReveal.parse(["version": version, "id": candidate]),
          let displayId = source["displayId"] as? String,
          IOSSharedSpendBytes.isDigest(displayId)
    else { return nil }
    return (id, displayId)
  }
}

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

enum IOSSigningRoundValidation {
  private static func integer(_ value: Any?) -> Int? {
    guard let value = value as? NSNumber,
          CFGetTypeID(value) != CFBooleanGetTypeID(),
          ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"].contains(String(cString: value.objCType))
    else { return nil }
    return value.intValue
  }

  private static func unsigned(_ value: Any?, maximum: Int) -> Int? {
    guard let value = integer(value), (0...maximum).contains(value) else { return nil }
    return value
  }

  static func validOpaqueZeroOutputs(_ value: Any?) -> Bool {
    guard let outputs = value as? [[String: Any]], outputs.count <= 2 else { return false }
    for output in outputs {
      guard Set(output.keys) == ["pool", "count"],
            output["pool"] is String,
            unsigned(output["count"], maximum: Int(UInt32.max)) != nil
      else { return false }
    }
    return true
  }

  static func validShieldedInputs(_ value: Any?) -> Bool {
    guard let inputs = value as? [[String: Any]], inputs.count <= IOSSigningRoundLimits.maximumTotalActions else { return false }
    let fields: Set<String> = [
      "pool", "action_index", "value_zat", "nullifier",
      "randomized_key", "authorization", "address_source",
    ]
    return inputs.allSatisfy { input in
      guard Set(input.keys) == fields,
            let pool = input["pool"] as? String, ["sapling", "orchard", "ironwood"].contains(pool),
            let index = integer(input["action_index"]), (0...Int(UInt32.max)).contains(index),
            let amount = integer(input["value_zat"]), (0...IOSSigningRoundLimits.maximumMoney).contains(amount),
            let nullifier = input["nullifier"] as? String, IOSSharedSpendBytes.isDigest(nullifier),
            let randomizedKey = input["randomized_key"] as? String, IOSSharedSpendBytes.isDigest(randomizedKey),
            let authorization = input["authorization"] as? String,
            ["required", "preauthorized_dummy"].contains(authorization),
            let source = input["address_source"] as? String,
            ["standard", "one_time", "refund"].contains(source)
      else { return false }
      return authorization != "preauthorized_dummy" || (amount == 0 && source == "standard")
    }
  }
}
/// Exact canonical signing-round lease held only across one fresh protected
/// vault read. Successful finish transfers the response capabilities out.
final class IOSSigningRoundLeaseOwner {
  private let lock = NSLock()
  private var token: VaultNativeToken
  private var closed = false
  let pinDisplayDetail: [String: Any]?

  init(taking token: inout VaultNativeToken, pinDisplayDetail: [String: Any]? = nil) {
    self.pinDisplayDetail = pinDisplayDetail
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
  func rollback(_ body: (VaultNativeToken) -> UInt32) -> Bool {
    lock.lock()
    guard !closed else { lock.unlock(); return false }
    var copy = token
    closed = true
    withUnsafeMutableBytes(of: &token) { IOSSharedSpendBytes.erase($0) }
    lock.unlock()
    defer { withUnsafeMutableBytes(of: &copy) { IOSSharedSpendBytes.erase($0) } }
    return body(copy) == 0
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

/// Strict public review and the exact 32-byte approval binding returned by the
/// canonical signing-round ABI.
final class IOSSigningRoundReview {
  // Purpose-specific response policy; the generated platform ceilings also
  // cover unclassified metadata and must not replace these admission bounds.
  private static func responseLimits(for purpose: String) -> (bytes: Int, frames: Int)? {
    switch purpose {
    case "payment", "voting_delegation": return (IOSSigningRoundLimits.ordinaryResponseBytes, IOSSigningRoundLimits.ordinaryResponseFrames)
    case "pq_transparent": return (IOSSigningRoundLimits.pqResponseBytes, IOSSigningRoundLimits.pqResponseFrames)
    default: return nil
    }
  }

  private static let fields: Set<String> = [
    "schema_version", "profile", "purpose", "operation_id", "request_digest", "network",
    "account_commitment", "member_count", "review_binding", "projected_response_geometry", "content",
  ]


  let review: [String: Any]
  private(set) var binding: [UInt8]
  let operationId: String
  let requestDigest: String
  let memberCount: Int

  init?(bytes: UnsafeBufferPointer<UInt8>, binding: [UInt8]) {
    guard binding.count == 32, !bytes.isEmpty, bytes.count <= IOSSigningRoundLimits.maximumReviewBytes,
          Self.hasOnlyIntegerNumberTokens(bytes),
          let object = try? JSONSerialization.jsonObject(with: Data(buffer: bytes)),
          let review = object as? [String: Any], Set(review.keys) == Self.fields,
          Self.integer(review["schema_version"]) == 1,
          review["profile"] as? String == "signing_request",
          Self.digest(review["operation_id"]), Self.digest(review["request_digest"]),
          Self.digest(review["account_commitment"]),
          review["network"] as? String == IOSVaultNetwork.selected.label,
          Self.digest(review["review_binding"]),
          review["review_binding"] as? String == IOSSharedSpendBytes.hex(binding),
          let count = Self.uint(review["member_count"], maximum: IOSSigningRoundLimits.maximumMembers), count > 0,
          let purpose = review["purpose"] as? String,
          let responseLimits = Self.responseLimits(for: purpose),
          let geometry = review["projected_response_geometry"] as? [String: Any],
          Set(geometry.keys) == ["canonical_bytes", "fragment_count", "max_qr_side", "qr_payload_bytes"],
          Self.uint(geometry["canonical_bytes"], maximum: responseLimits.bytes)
            .map({ $0 > 0 }) == true,
          Self.integer(geometry["fragment_count"]).map({ $0 > 0 && $0 <= responseLimits.frames }) == true,
          geometry["max_qr_side"] is NSNull, geometry["qr_payload_bytes"] is NSNull,
          let content = review["content"] as? [String: Any],
          Self.validContent(content, purpose: purpose, count: count,
            network: review["network"] as! String, account: review["account_commitment"] as! String)
    else { return nil }
    self.review = review
    self.binding = binding
    self.operationId = review["operation_id"] as! String
    self.requestDigest = review["request_digest"] as! String
    self.memberCount = count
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

  /// The same bound total used by the preceding Rust review. Native formats
  /// it once; Dart receives no recipient, fee or amount arithmetic.
  var pinSigningDetail: [String: Any]? {
    if review["purpose"] as? String == "voting_delegation" { return ["kind": "vote"] }
    guard let purpose = review["purpose"] as? String,
          purpose == "payment" || purpose == "pq_transparent",
          let content = review["content"] as? [String: Any],
          let total = Self.uint(content["total_leaving_zat"]),
          let fee = Self.uint(content["fee_zat"]),
          total >= fee else { return nil }
    let fraction = String(format: "%08d", total % 100_000_000)
      .replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
    let whole = String(total / 100_000_000)
    let amount = fraction.isEmpty ? whole : whole + "." + fraction
    let unit: String
    switch IOSVaultNetwork.selected.label {
    case "mainnet": unit = "ZEC"
    #if DEBUG && VAULT_APP_E2E
    case "testnet": unit = "TAZ"
    #endif
    default: return nil
    }
    return ["kind": "amount", "display": amount + " " + unit]
  }

  var bindingHex: String { IOSSharedSpendBytes.hex(binding) }

  func close() {
    binding.withUnsafeMutableBytes { IOSSharedSpendBytes.erase($0) }
    binding.removeAll(keepingCapacity: false)
  }

  private static func digest(_ value: Any?) -> Bool {
    guard let value = value as? String else { return false }
    return IOSSharedSpendBytes.isDigest(value)
  }

  private static func boolean(_ value: Any?) -> Bool? {
    guard let value = value as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
    return value.boolValue
  }

  private static func integer(_ value: Any?) -> Int? {
    guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
          !["f", "d"].contains(String(cString: value.objCType)) else { return nil }
    return Int(value.stringValue)
  }

  private static func uint(_ value: Any?, maximum: Int = IOSSigningRoundLimits.maximumMoney) -> Int? {
    guard let value = integer(value), value >= 0, value <= maximum else { return nil }; return value
  }

  private static func validContent(
    _ content: [String: Any], purpose: String, count: Int, network: String, account: String
  ) -> Bool {
    if purpose == "pq_transparent" {
      return count == 1 && content["network"] as? String == network &&
        content["account_commitment"] as? String == account &&
        Set(content.keys) == PqReviewKeys.content &&
        uint(content["fee_zat"]) != nil && uint(content["total_leaving_zat"]) != nil
    }
    let memberFields: Set<String> = purpose == "payment"
      ? ["ordinal", "change_index_unusual", "review"]
      : ["ordinal", "review"]
    guard let members = content["members"] as? [[String: Any]],
          members.count == count,
          members.enumerated().allSatisfy({ index, member in
            Set(member.keys) == memberFields && uint(member["ordinal"], maximum: 0xffff_ffff) == index &&
              (member["review"] as? [String: Any])?["network"] as? String == network &&
              (member["review"] as? [String: Any])?["account_commitment"] as? String == account &&
              (purpose != "payment" || boolean(member["change_index_unusual"]) != nil)
          }) else { return false }
    switch purpose {
    case "payment":
      guard Set(content.keys) == ["fee_zat", "fee_above_standard", "change_index_unusual", "total_leaving_zat", "pools", "verified_intermediates", "members"],
            uint(content["fee_zat"]) != nil, uint(content["total_leaving_zat"]) != nil,
            Self.boolean(content["change_index_unusual"]) != nil,
            Self.boolean(content["fee_above_standard"]) != nil,
            let pools = content["pools"] as? [[String: Any]], (1...4).contains(pools.count), pools.allSatisfy(validPool),
            members.allSatisfy({ envelope in
              guard let member = envelope["review"] as? [String: Any],
                    Self.uint(member["schema_version"], maximum: 0xffff_ffff) != nil,
                    Self.boolean(member["fee_above_standard"]) != nil,
                    Self.boolean(member["change_index_unusual"]) != nil,
                    IOSSigningRoundValidation.validOpaqueZeroOutputs(member["opaque_zero_outputs"]) else { return false }
              return IOSSigningRoundValidation.validShieldedInputs(member["inputs"])
            }),
            let intermediates = content["verified_intermediates"] as? [[String: Any]], intermediates.count <= IOSSigningRoundLimits.maximumIntermediates, intermediates.allSatisfy(validIntermediate)
      else { return false }; return true
    case "voting_delegation": return validVotingContent(content, members: members)
    default: return false
    }
  }

  private static func validVotingContent(_ content: [String: Any], members: [[String: Any]]) -> Bool {
    let fields: Set<String> = ["round_id", "round_name", "snapshot_height", "hotkey_address", "hotkey_receiver", "raw_amount_zat", "delegated_amount_zat", "ballot_count", "members"]
    guard Set(content.keys) == fields, digest(content["round_id"]),
          let title = content["round_name"] as? String, (1...IOSSigningRoundLimits.maximumRoundNameBytes).contains(title.utf8.count),
          title.utf8.elementsEqual(title.precomposedStringWithCanonicalMapping.utf8),
          !title.unicodeScalars.contains(where: { scalar in
            let properties = scalar.properties
            return properties.isDefaultIgnorableCodePoint || properties.isNoncharacterCodePoint ||
              [.control, .format, .privateUse, .lineSeparator, .paragraphSeparator].contains(properties.generalCategory)
          }), uint(content["snapshot_height"], maximum: 0xffff_ffff) != nil,
          let address = content["hotkey_address"] as? String, !address.isEmpty, address.utf8.count <= IOSSigningRoundLimits.maximumRoundAddressBytes,
          let receiver = content["hotkey_receiver"] as? String, receiver.count == 86, receiver.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
          boundedVotingAmounts(content) else { return false }
    let memberFields: Set<String> = ["schema_version", "request_id", "request_digest", "review_hash", "network", "account_commitment", "consensus_branch_id", "round_id", "round_name", "snapshot_height", "raw_amount_zat", "delegated_amount_zat", "ballot_count", "hotkey_address", "hotkey_receiver", "effect_hash", "shielded_sighash", "context_digest", "required_signatures"]
    var branch: Int?
    for envelope in members {
      guard let member = envelope["review"] as? [String: Any], Set(member.keys) == memberFields,
            integer(member["schema_version"]) == 1, member["network"] as? String == IOSVaultNetwork.selected.label,
            ["request_id", "request_digest", "review_hash", "account_commitment", "round_id", "effect_hash", "shielded_sighash", "context_digest"].allSatisfy({ digest(member[$0]) }),
            let memberBranch = uint(member["consensus_branch_id"], maximum: 0xffff_ffff),
            member["round_id"] as? String == content["round_id"] as? String, member["round_name"] as? String == title,
            integer(member["snapshot_height"]) == integer(content["snapshot_height"]), member["hotkey_address"] as? String == address, member["hotkey_receiver"] as? String == receiver,
            boundedVotingAmounts(member),
            let signatures = member["required_signatures"] as? [[String: Any]], signatures.count == 1,
            Set(signatures[0].keys) == ["pool", "action_index"],
            knownPool(signatures[0]["pool"]), uint(signatures[0]["action_index"], maximum: 0xffff_ffff) != nil
      else { return false }
      if let branch, branch != memberBranch { return false }
      branch = memberBranch
    }
    return true
  }

  // Rust verifies quantization, totals and signature positions before export.
  private static func boundedVotingAmounts(_ value: [String: Any]) -> Bool {
    uint(value["raw_amount_zat"]) != nil && uint(value["delegated_amount_zat"]) != nil &&
      (uint(value["ballot_count"], maximum: IOSSigningRoundLimits.maximumBallots) ?? 0) > 0
  }

  private static func knownPool(_ value: Any?) -> Bool {
    guard let pool = value as? String else { return false }
    return ["transparent", "sapling", "orchard", "ironwood"].contains(pool)
  }

  private static func validPool(_ value: [String: Any]) -> Bool {
    guard Set(value.keys) == ["pool", "input_zat", "owned_output_zat", "external_output_zat", "net_zat"],
          knownPool(value["pool"]),
          integer(value["input_zat"]) != nil, integer(value["owned_output_zat"]) != nil,
          integer(value["external_output_zat"]) != nil,
          let net = value["net_zat"] as? String, !net.isEmpty,
          Int64(net) != nil else { return false }
    return true
  }

  private static func validIntermediate(_ value: [String: Any]) -> Bool {
    guard Set(value.keys) == ["parent_ordinal", "pool", "action_index", "value_zat"],
          integer(value["parent_ordinal"]) != nil,
          integer(value["action_index"]) != nil,
          integer(value["value_zat"]) != nil,
          knownPool(value["pool"]) else { return false }
    return true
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
          case let unique = count <= IOSSigningRoundLimits.compactResponseFrames
            ? IOSSigningRoundLimits.compactResponseUniqueFragments : IOSSigningRoundLimits.responseUniqueFragments,
          case let budget = unique - originals,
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
      let geometry = review.review["projected_response_geometry"] as? [String: Any],
      Self.integer(geometry["canonical_bytes"]) == identity.canonicalBytes,
      Self.integer(geometry["fragment_count"]) == count else { return false }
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
      switch result.status {
      case 5: return .failure(.expired)
      case 9: return .failure(.storage)
      default: return .failure(IOSVaultFailure.requestRefusal(result.status) ?? .native)
      }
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

/// Product owner for the canonical multi-round signing API. A logical id is
/// stable across stages; every camera, review, and display id is an app-only
/// alias. Rust tokens stay private to this object and the vault coordinator.
final class IOSSigningRoundCoordinator {
  struct Adoption {
    let handle: String
    let replacementCandidate: Bool
    init(handle: String, replacementCandidate: Bool = false) {
      self.handle = handle
      self.replacementCandidate = replacementCandidate
    }
  }
  struct UnifiedAdoption {
    let session: [String: Any]
    let requestState: String
  }
  typealias Acknowledge = (VaultNativeToken, @escaping (VaultRoundHiddenAcknowledgeResult) -> Void) -> Void
  typealias DrainIntake = (VaultNativeToken, TimeInterval, @escaping (UInt32) -> Void) -> Void
  typealias Review = (VaultNativeToken, TimeInterval, IOSVaultStorageGate.Owner,
                      @escaping (Result<IOSSigningRoundReview, IOSVaultFailure>) -> Void) -> Void
  typealias Finish = (VaultNativeToken, [UInt8], [String: Any]?, IOSVaultStorageGate.Owner,
                      IOSPhraseDiagnosticTrace, @escaping () -> Void,
                      @escaping (IOSSigningRoundFinishOutcome) -> Void) -> Void
  typealias Redisplay = (VaultRoundResponseHandle, TimeInterval, IOSVaultStorageGate.Owner,
                         IOSPhraseDiagnosticTrace,
                         @escaping (Result<IOSSigningRoundMetadata, IOSVaultFailure>) -> Void) -> Void
  typealias Frame = (VaultRoundResponseHandle, Int, IOSSigningRoundMetadata.Identity,
                    IOSVaultStorageGate.Owner, IOSSigningRoundFrameFence, IOSPhraseDiagnosticTrace,
                    @escaping (Result<IOSSharedSpendFrame, IOSVaultFailure>) -> Void) -> Void
  typealias Event = ([String: Any]) -> Void

  struct PreparedHandoff {
    let prepare: (VaultNativeToken, @escaping (VaultRoundPreparedResult) -> Void) -> Void
    let review: (VaultRoundPreparedResult, TimeInterval, IOSVaultStorageGate.Owner,
                 @escaping (Result<IOSSigningRoundReview, IOSVaultFailure>) -> Void) -> Void
    let commit: (VaultNativeToken, [UInt8], TimeInterval, IOSVaultStorageGate.Owner,
                 @escaping (VaultRoundCommitResult) -> Void) -> Void
    let state: (VaultNativeToken, TimeInterval, @escaping (VaultRoundCommitResult) -> Void) -> Void
    let abort: (VaultNativeToken, TimeInterval, @escaping (VaultRoundAbortResult) -> Void) -> Void
    let retire: (VaultNativeToken, VaultNativeToken?, TimeInterval, @escaping (UInt32) -> Void) -> Void
  }

  private enum Phase: Equatable {
    case scanning, awaitingCameraStop, awaitingHidden, preparing, committing, reviewing, authorizing, cancelling
  }
  private final class Stage {
    let alias: String
    let scan: IOSNativeHandle<VaultNativeToken>
    var hidden: IOSNativeHandle<VaultNativeToken>?
    var phase: Phase = .scanning
    var finalProgress: IOSSelectedScanMailbox.Progress?
    var review: IOSSigningRoundReview?
    var reviewToken: IOSNativeHandle<VaultNativeToken>?
    var reviewId: String?
    var requestRetire: IOSNativeHandle<VaultNativeToken>?
    var diagnostics: IOSPhraseDiagnosticTrace?
    var preparationCompletion: ((Result<[String: Any], IOSVaultFailure>) -> Void)?
    var prepared: IOSNativeHandle<VaultRoundPreparedResult>?
    var committed = false
    var originalId: String?
    var replacementId: String?
    var cancelCompletion: ((Result<[String: Any], IOSVaultFailure>) -> Void)?
    var actionDeadline: TimeInterval?
    var cleanupDeadline: TimeInterval?
    var nativeCallbacks = 0
    var cleanupReady: (() -> Void)?
    var cleanupFailed = false
    var lateAbortRetained: Bool?
    let replacementCandidate: Bool
    init(alias: String, scan: VaultNativeToken,
         replacementCandidate: Bool) {
      self.alias = alias; self.scan = IOSNativeHandle(scan)
      self.replacementCandidate = replacementCandidate
    }
    func closeHandles() {
      scan.close(); hidden?.close(); reviewToken?.close(); requestRetire?.close(); prepared?.close()
    }
    deinit { closeHandles() }
  }
  private final class Response {
    let handle: IOSNativeHandle<VaultRoundResponseHandle>
    var metadata: IOSSigningRoundMetadata?
    let metadataIdentity: IOSSigningRoundMetadata.Identity
    var frameFence = IOSSigningRoundFrameFence()
    var framePending = false
    var displayId: String?
    let diagnostics: IOSPhraseDiagnosticTrace
    init(handle: IOSNativeHandle<VaultRoundResponseHandle>, metadata: IOSSigningRoundMetadata, displayId: String?,
         diagnostics: IOSPhraseDiagnosticTrace) {
      self.handle = handle; self.metadata = metadata; self.displayId = displayId
      self.metadataIdentity = metadata.identity
      self.diagnostics = diagnostics
    }
  }
  private final class Operation {
    var id: String
    var nativeOperationId: String?
    let storageOwner: IOSVaultStorageGate.Owner
    var stage: Stage? {
      didSet { if oldValue !== stage { oldValue?.closeHandles() } }
    }
    var response: Response? {
      didSet { if oldValue !== response { oldValue?.handle.close() } }
    }
    var terminalCancel: IOSNativeHandle<VaultNativeToken>?
    var lifecycleTerminating = false
    var pendingTermination: (requestedId: String, completion: (Result<[String: Any], IOSVaultFailure>) -> Void)?
    var abortedScan: (id: String, alias: String, response: Response)?
    init(id: String, storageOwner: IOSVaultStorageGate.Owner) {
      self.id = id; self.storageOwner = storageOwner
    }
  }

  private let now: () -> TimeInterval
  private let foreground: () -> Bool
  private let acknowledge: Acknowledge
  private let preparedHandoff: PreparedHandoff?
  private let review: Review
  private let finishProtected: Finish
  private let redisplayProtected: Redisplay
  private let fetchFrame: Frame
  private let cancelIntake: (VaultNativeToken) -> UInt32
  private let drainIntake: DrainIntake
  private let concealRequest: (VaultNativeToken) -> UInt32
  private let terminalCancel: (VaultNativeToken) -> UInt32
  private let clearCamera: (String) -> Void
  private let makeAlias: () -> String?
  private let concealDisplay: (String) -> Void
  private let endKeepAwake: (String) -> Void
  private let event: Event
  private let workEffects: IOSPrivateWorkEffects
  private let retireRoot: (IOSVaultStorageGate.Owner) -> Void
  private var operation: Operation?
  private(set) var hasCleanupFault = false

  init(workEffects: IOSPrivateWorkEffects, retireRoot: @escaping (IOSVaultStorageGate.Owner) -> Void,
       now: @escaping () -> TimeInterval = IOSMonotonicClock.now,
       foreground: @escaping () -> Bool, acknowledge: @escaping Acknowledge,
       review: @escaping Review, finish: @escaping Finish, redisplay: @escaping Redisplay,
       frame: @escaping Frame,
       cancelIntake: @escaping (VaultNativeToken) -> UInt32,
       drainIntake: DrainIntake? = nil,
       concealRequest: @escaping (VaultNativeToken) -> UInt32,
       terminalCancel: @escaping (VaultNativeToken) -> UInt32,
       clearCamera: @escaping (String) -> Void,
       makeAlias: @escaping () -> String? = IOSSharedSpendBytes.randomAlias,
       concealDisplay: @escaping (String) -> Void = { _ in },
       endKeepAwake: @escaping (String) -> Void = { _ in },
       event: @escaping Event, preparedHandoff: PreparedHandoff? = nil) {
    self.now = now; self.foreground = foreground; self.acknowledge = acknowledge
    self.review = review; finishProtected = finish; redisplayProtected = redisplay; fetchFrame = frame
    self.cancelIntake = cancelIntake; self.concealRequest = concealRequest
    self.drainIntake = drainIntake ?? { token, _, completion in completion(cancelIntake(token)) }
    self.terminalCancel = terminalCancel; self.clearCamera = clearCamera
    self.makeAlias = makeAlias; self.concealDisplay = concealDisplay
    self.endKeepAwake = endKeepAwake; self.event = event
    self.workEffects = workEffects; self.retireRoot = retireRoot
    self.preparedHandoff = preparedHandoff
  }

  var hasOwner: Bool { operation != nil }
  func ownsResponse(id: String, displayId: String) -> Bool {
    operation?.id == id && operation?.response?.displayId == displayId
  }
  func activateKeepAwake(id: String, begin: (String) -> Bool) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id else { return false }
    guard current.stage?.phase == .scanning else { return true }
    return begin(id)
  }

  func restoreKeepAwake(begin: (String) -> Bool) {
    precondition(Thread.isMainThread)
    guard !hasCleanupFault, let current = operation, let stage = current.stage,
          allowsCamera(stage.alias) else { return }
    _ = begin(current.id)
  }
  var hasPrivatePresentation: Bool {
    guard let current = operation else { return false }
    return current.stage != nil || current.response?.metadata != nil || current.response?.framePending == true
  }
  var requiresPrivacyCover: Bool { hasCleanupFault }
  #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
  func e2eRetainsResponse(nativeOperationId: String) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, current.nativeOperationId == nativeOperationId,
          current.stage == nil, let response = current.response else { return false }
    return response.metadata == nil && response.displayId == nil
  }
  #endif
  func canStart(id: String) -> Bool {
    guard let current = operation else { return true }
    guard current.storageOwner.privateWork?.live == true else { return false }
    return current.response?.framePending != true && current.id == id && current.stage == nil &&
      current.response != nil
  }
  func reusableStorageOwner(id: String) -> IOSVaultStorageGate.Owner? {
    guard let current = operation, current.id == id, current.stage == nil,
          current.response != nil,
          current.storageOwner.isCurrent else { return nil }
    return current.storageOwner
  }

  func adopt(id: String, begin: VaultRoundScanResult,
             storageOwner: IOSVaultStorageGate.Owner) -> Result<Adoption, IOSVaultFailure> {
    precondition(Thread.isMainThread)
    let nonzero = Self.nonzero(begin.scan)
    if begin.status == 9 {
      hasCleanupFault = true; storageOwner.block()
      if nonzero { _ = cancelIntake(begin.scan) }
      if operation == nil { storageOwner.close() } else { terminateCurrent(.storage) }
      return .failure(.storage)
    }
    guard begin.status == 0, nonzero, begin.unique_fragments == 0,
          begin.expected_fragments == 0, [UInt32(0), 4].contains(begin.frame_state) else {
      if nonzero { _ = cancelIntake(begin.scan) }
      if operation == nil { storageOwner.close() }
      return .failure(begin.status == 4 ? .busy : begin.status == 7 ? .unavailable : .native)
    }
    let replacementCandidate = begin.frame_state == 4
    if replacementCandidate && operation?.response == nil {
      let released = [UInt32(0), 2, 5].contains(cancelIntake(begin.scan))
      if !released {
        hasCleanupFault = true
        operation?.storageOwner.block()
      }
      if operation == nil { storageOwner.close() }
      return .failure(released ? .native : .storage)
    }
    guard foreground(), !hasCleanupFault, canStart(id: id),
          let alias = makeAlias(), IOSSharedSpendBytes.isDigest(alias) else {
      let released = [UInt32(0), 2, 5].contains(cancelIntake(begin.scan))
      if !released { hasCleanupFault = true; storageOwner.block() }
      if operation == nil { storageOwner.close() }
      return .failure(operation == nil ? .inactive : .busy)
    }
    let current: Operation
    if let existing = operation {
      guard existing.storageOwner === storageOwner else {
        _ = cancelIntake(begin.scan); return .failure(.storage)
      }
      current = existing
    } else {
      current = Operation(id: id, storageOwner: storageOwner)
      operation = current
    }
    // Retain only the native predecessor for explicit rollback or replay.
    if let response = current.response {
      response.frameFence.close()
      if let displayId = response.displayId { concealDisplay(displayId) }
      response.metadata?.close()
      response.metadata = nil
      response.displayId = nil
    }
    current.stage = Stage(
      alias: alias, scan: begin.scan,
      replacementCandidate: replacementCandidate)
    current.stage?.originalId = id
    current.abortedScan = nil
    if storageOwner.privateWork == nil && workEffects.bind(VAULT_WORK_SIGNING_ROUND, root: storageOwner,
      protect: { [weak self, weak storageOwner] in
        self?.hasCleanupFault = true
        if let storageOwner { storageOwner.block(); self?.retireRoot(storageOwner) }
      },
      retire: { [weak self, weak storageOwner] _ in if let storageOwner { self?.retireRoot(storageOwner) } }) == nil {
      _ = rollbackStage(current, stage: current.stage!, failure: .busy)
      return .failure(hasCleanupFault ? .storage : .busy)
    }
    return .success(Adoption(
      handle: alias, replacementCandidate: replacementCandidate))
  }

  func adoptUnified(
    id: String,
    result: VaultRoundScanResult,
    storageOwner: IOSVaultStorageGate.Owner,
    selectedHandle alias: String,
    stopped: IOSUnifiedCaptureStop?,
    registerCamera: (String) -> Bool,
    cameraStoppedNative: (VaultNativeToken) -> VaultRoundHiddenResult
  ) -> Result<UnifiedAdoption, IOSVaultFailure> {
    precondition(Thread.isMainThread)
    let nonzero = Self.nonzero(result.scan)
    let isProgress = result.status == 4 && [UInt32(1), 2].contains(result.frame_state)
    let isReady = result.status == 0 && result.frame_state == 3
    guard nonzero, isProgress || isReady,
          (1...UInt32(IOSSigningRoundLimits.requestUniqueFragments)).contains(result.unique_fragments),
          (1...UInt32(IOSSigningRoundLimits.requestSourceParts)).contains(result.expected_fragments) else {
      if result.status == 9 { hasCleanupFault = true; storageOwner.block() }
      if nonzero, ![UInt32(0), 2, 5].contains(cancelIntake(result.scan)) {
        hasCleanupFault = true; storageOwner.block()
      }
      return .failure(hasCleanupFault ? .storage : (result.status == 5 ? .expired : .native))
    }

    guard operation == nil, foreground(), !hasCleanupFault, storageOwner.isCurrent,
          storageOwner.privateWork?.kind == VAULT_WORK_UNIFIED_SCAN, storageOwner.privateWork?.live == true,
          IOSSharedSpendBytes.isDigest(alias),
          alias != stopped?.handle else {
      if ![UInt32(0), 2, 5].contains(cancelIntake(result.scan)) {
        hasCleanupFault = true; storageOwner.block()
      }
      return .failure(hasCleanupFault ? .storage : .busy)
    }
    let current = Operation(id: id, storageOwner: storageOwner)
    let stage = Stage(
      alias: alias, scan: result.scan,
      replacementCandidate: false)
    stage.originalId = id
    current.stage = stage
    operation = current
    let state: String
    if isProgress {
      if let stopped {
        guard stopped.claim(selectedHandle: alias), registerCamera(alias) else {
          _ = rollbackStage(current, stage: stage, failure: .native)
          return .failure(hasCleanupFault ? .storage : .native)
        }
      }
      state = "scanning"
    } else {
      guard let stopped else {
        _ = rollbackStage(current, stage: stage, failure: .native)
        return .failure(hasCleanupFault ? .storage : .native)
      }
      stage.phase = .awaitingCameraStop
      var hidden = cameraStoppedNative(result.scan)
      defer { withUnsafeMutableBytes(of: &hidden) { IOSSharedSpendBytes.erase($0) } }
      guard cameraStopped(
        handle: alias, result: hidden,
        completeCamera: { stopped.claim(selectedHandle: alias) }, emitEvent: false) else {
        return .failure(hasCleanupFault ? .storage : .native)
      }
      state = "scanReady"
    }
    return .success(UnifiedAdoption(
      session: [
        "version": 1, "id": id, "handle": alias, "phase": "scanning",
        "signingRound": true,
        "replacementCandidate": false,
      ],
      requestState: state))
  }

  func prepareUnifiedHandle() -> String? {
    precondition(Thread.isMainThread)
    guard operation == nil, let alias = makeAlias(),
          IOSSharedSpendBytes.isDigest(alias) else { return nil }
    return alias
  }

  func ownsHandle(_ alias: String) -> Bool { operation?.stage?.alias == alias }
  func ownsScanCancellation(id: String, handle alias: String) -> Bool {
    guard let current = operation, let stage = current.stage else { return false }
    return stage.alias == alias && (stage.originalId ?? current.id) == id
  }
  func id(for alias: String) -> String? { operation?.stage?.alias == alias ? operation?.id : nil }
  func token(for alias: String) -> VaultNativeToken? { operation?.stage?.alias == alias ? operation?.stage?.scan.value : nil }
  func storageOwner(for alias: String) -> IOSVaultStorageGate.Owner? {
    guard let current = operation, current.stage?.alias == alias,
          current.storageOwner.isCurrent else { return nil }
    return current.storageOwner
  }
  func previewFailed(id: String, handle: String) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id, let stage = current.stage,
          stage.alias == handle, stage.phase != .authorizing else { return }
    _ = rollbackStage(current, stage: stage, failure: .unavailable,
                      drainAsynchronously: stage.phase == .preparing)
  }

  func reviewScanAlias(id: String, reviewId: String) -> String? {
    guard let current = operation, current.id == id, let stage = current.stage,
          stage.reviewId == reviewId else { return nil }
    return stage.alias
  }

  func isPresentationReady(id: String, handle: String) -> Bool {
    guard let current = operation, current.id == id, let stage = current.stage,
          stage.alias == handle, stage.phase == .reviewing, stage.review != nil,
          current.storageOwner.isCurrent, current.storageOwner.privateWork?.live == true,
          foreground() else { return false }
    return true
  }

  func allowsCamera(_ alias: String) -> Bool {
    guard let current = operation, let stage = current.stage,
          stage.alias == alias, stage.phase == .scanning,
          foreground(), current.storageOwner.isCurrent,
          current.storageOwner.privateWork?.live == true else { return false }
    return true
  }

  /// A live scanning stage stays paused across transient inactivity.
  func canPauseCamera(_ alias: String) -> Bool {
    guard !hasCleanupFault, let current = operation, let stage = current.stage,
          stage.alias == alias, stage.phase == .scanning, current.storageOwner.isCurrent,
          current.storageOwner.privateWork?.live == true else { return false }
    return true
  }

  func acceptFrame(_ result: VaultRoundScanResult, handle alias: String) -> [String: Any]? {
    precondition(Thread.isMainThread)
    guard let current = operation, let stage = current.stage,
          stage.alias == alias, stage.phase == .scanning else { return nil }
    if result.status == 9 {
      hasCleanupFault = true
      current.storageOwner.block()
      terminateCurrent(.storage)
      return nil
    }
    if let failure = IOSVaultFailure.requestRefusal(result.status) {
      let canonical = Self.zero(result.scan) && result.unique_fragments == 0 &&
        result.expected_fragments == 0 && result.frame_state == 0

      rollbackStage(current, stage: stage, failure: canonical ? failure : .native)
      return nil
    }
    guard foreground(), current.storageOwner.isCurrent else {
      terminateCurrent(.cancelled); return nil
    }
    if result.status == 5 { terminateCurrent(.expired); return nil }
    guard result.status == 0 || result.status == 4 else {
      rollbackStage(current, stage: stage, failure: .native); return nil
    }
    guard IOSSharedSpendBytes.sameToken(result.scan, stage.scan.value) else {
      rollbackStage(current, stage: stage, failure: .native); return nil
    }
    guard (1...UInt32(IOSSigningRoundLimits.requestUniqueFragments)).contains(result.unique_fragments),
          (1...UInt32(IOSSigningRoundLimits.requestSourceParts)).contains(result.expected_fragments) else {
      rollbackStage(current, stage: stage, failure: .native); return nil
    }
    let isProgress = result.status == 4 && [UInt32(1), 2].contains(result.frame_state)
    let isReady = result.status == 0 && result.frame_state == 3
    guard isProgress || isReady else {
      rollbackStage(current, stage: stage, failure: .native); return nil
    }
    if isProgress {

      let progress: [String: Any] = [
        "uniqueFragments": result.unique_fragments,
        "expectedFragments": result.expected_fragments,
      ]
      event(envelope(current, phase: "scanProgress", result: progress))
      return ["ok": true, "handle": alias, "status": "incomplete"]
        .merging(progress) { old, _ in old }
    }
    if isReady {
      stage.finalProgress = .init(unique: result.unique_fragments, expected: result.expected_fragments)
      stage.phase = .awaitingCameraStop
      return ["ok": true, "handle": alias, "status": "sharedSpendAccepted"]
    }
    rollbackStage(current, stage: stage, failure: .native)
    return nil
  }

  // The Flutter scanReady payload carries only the handle.
  func readyProgress(id: String, handle: String) -> IOSSelectedScanMailbox.Progress? {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id, let stage = current.stage,
          stage.alias == handle, stage.phase == .awaitingHidden else { return nil }
    return stage.finalProgress
  }

  func cameraStopped(handle alias: String, result: VaultRoundHiddenResult,
                     completeCamera: () -> Bool, emitEvent: Bool = true) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, let stage = current.stage,
          stage.alias == alias, stage.phase == .awaitingCameraStop else { return false }
    guard result.status == 0, Self.nonzero(result.hidden) else {
      if result.status == 9 {
        hasCleanupFault = true; current.storageOwner.block(); terminateCurrent(.storage)
      } else if result.status == 5 {
        terminateCurrent(.expired)
      }
      else { rollbackStage(current, stage: stage, failure: .native) }
      return false
    }
    guard completeCamera(), foreground(), current.storageOwner.isCurrent else {
      terminateCurrent(.cancelled)
      return false
    }
    stage.hidden = IOSNativeHandle(result.hidden)
    stage.phase = .awaitingHidden

    if emitEvent {
      event(envelope(current, phase: "scanReady", result: ["handle": alias]))
    }
    return true
  }

  func acknowledgeHidden(id: String, handle alias: String,
                         completion: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id, let stage = current.stage,
          stage.alias == alias, stage.phase == .awaitingHidden, let hidden = stage.hidden else {
      completion(.failure(operation == nil ? .cancelled : .busy)); return
    }
    guard foreground(), current.storageOwner.isCurrent else {
      completion(.failure(.cancelled)); terminateCurrent(.cancelled); return
    }
    endKeepAwake(current.id)
    stage.phase = .preparing
    stage.preparationCompletion = completion
    let receive: (VaultRoundHiddenAcknowledgeResult) -> Void = { result in
      var native = result
      defer { withUnsafeMutableBytes(of: &native) { IOSSharedSpendBytes.erase($0) } }
      guard self.operation === current, current.stage === stage else { return }
      if stage.phase == .cancelling { return }
      guard stage.phase == .preparing else { return }
      if current.lifecycleTerminating {
        if stage.prepared != nil {
          self.rollbackStage(current, stage: stage, failure: .cancelled, drainAsynchronously: true)
          return
        }
        if native.status == 0, [UInt32(1), 3].contains(native.outcome),
           Self.nonzero(native.terminal_cancel) {
          current.terminalCancel = IOSNativeHandle(native.terminal_cancel)
        }
        _ = self.terminateNow(current)
        completion(.failure(.cancelled))
        return
      }
      guard native.status == 0 else {
        let failure: IOSVaultFailure
        switch native.status {
        case 5: failure = .expired
        case 9: failure = .storage
        case 11: failure = .rustStatus(native.status)
        case 1, 3, 8, 13, 19, 20, 22, 23, 26, 27, 28, 29, 30, 31, 32, 33:
          let canonical = native.outcome == 0 && Self.zero(native.review) &&
            Self.zero(native.request_retire) && Self.zero(native.terminal_cancel) &&
            Self.zero(native.response.display) && Self.zero(native.response.acknowledgement)
          failure = canonical ? (IOSVaultFailure.requestRefusal(native.status) ?? .native) : .native
        case 21:
          let canonical = native.outcome == 0 && Self.zero(native.review) &&
            Self.zero(native.request_retire) && Self.zero(native.terminal_cancel) &&
            Self.zero(native.response.display) && Self.zero(native.response.acknowledgement)
          failure = canonical ? .rustStatus(native.status) : .native
        default: failure = .native
        }
        if failure == .storage {
          self.hasCleanupFault = true; current.storageOwner.block()
          completion(.failure(failure)); self.terminateCurrent(failure)
        } else if failure == .expired { completion(.failure(failure)); self.terminateCurrent(failure) }
        else { self.rollbackStage(current, stage: stage, failure: failure) }
        return
      }
      guard native.outcome == 1 && !stage.replacementCandidate ||
        native.outcome == 2 && stage.replacementCandidate && current.response != nil ||
        native.outcome == 3 && stage.replacementCandidate else {
        self.rollbackStage(current, stage: stage, failure: .native)
        return
      }
      if native.outcome == 2 {
        guard Self.zero(native.review), Self.zero(native.request_retire), Self.zero(native.terminal_cancel),
              Self.validResponse(native.response),
              let predecessor = current.response,
              Self.same(native.response, predecessor.handle.value) else {
          completion(.failure(.native)); self.terminateCurrent(.native); return
        }
        guard let actionDeadline = IOSProtectedAction.deadline(now: self.now()) else {
          completion(.failure(.expired)); self.terminateCurrent(.expired); return
        }
        stage.nativeCallbacks += 1
        var redisplayPending = true
        self.redisplayProtected(
          native.response, actionDeadline, current.storageOwner, predecessor.diagnostics
        ) { result in
          guard redisplayPending else {
            if case .success(let metadata) = result { metadata.close() }
            return
          }
          redisplayPending = false
          defer { self.finishPreparedCallback(stage) }
          guard self.operation === current, current.stage === stage, stage.phase == .preparing else {
            if case .success(let metadata) = result { metadata.close() }
            return
          }
          if current.lifecycleTerminating {
            if case .success(let metadata) = result { metadata.close() }
            _ = self.terminateNow(current)
            completion(.failure(.cancelled))
            return
          }
          switch result {
          case .failure(let failure):
            predecessor.diagnostics.fail(failure.diagnosticReason)
            completion(.failure(failure)); self.terminateCurrent(failure)
          case .success(let metadata):

            if metadata.identity != predecessor.metadataIdentity {
              metadata.close(); completion(.failure(.native)); self.terminateCurrent(.native); return
            }
            guard let displayId = self.makeAlias() else {
              metadata.close(); completion(.failure(.native)); self.terminateCurrent(.native); return
            }
            current.nativeOperationId = metadata.operationId
            if let display = current.response?.displayId { self.concealDisplay(display) }
            current.response?.frameFence.close(); current.response?.metadata?.close()
            current.response = Response(
              handle: IOSNativeHandle(predecessor.handle.value), metadata: metadata, displayId: displayId,
              diagnostics: predecessor.diagnostics)
            current.stage = nil
            if let pending = current.pendingTermination {
              current.pendingTermination = nil
              let outcome = self.terminateNow(current)
              pending.completion(outcome)
              completion(.failure(.cancelled))
              return
            }
            var descriptor = self.responseDescriptor(
              current, displayId: displayId, metadata: metadata.identity, outcome: "replay")
            descriptor["id"] = id
            descriptor["ownerId"] = current.id
            completion(.success(descriptor))
          }
        }
        return
      }
      guard [UInt32(1), 3].contains(native.outcome),
            Self.nonzero(native.review), Self.nonzero(native.request_retire),
            Self.nonzero(native.terminal_cancel), !Self.validResponse(native.response) else {
        completion(.failure(.native)); self.terminateCurrent(.native); return
      }
      stage.reviewToken = IOSNativeHandle(native.review)
      stage.requestRetire = IOSNativeHandle(native.request_retire)
      if stage.prepared == nil { current.terminalCancel = IOSNativeHandle(native.terminal_cancel) }
      stage.phase = stage.prepared == nil ? .reviewing : .preparing
      guard let actionDeadline = IOSProtectedAction.deadline(now: self.now()) else {
        completion(.failure(.expired)); self.terminateCurrent(.expired); return
      }
      stage.actionDeadline = actionDeadline
      let replacement = native.outcome == 3
      let read: Review = { token, deadline, owner, done in
        if let prepared = stage.prepared, let handoff = self.preparedHandoff {
          handoff.review(prepared.value, deadline, owner, done)
        } else { self.review(token, deadline, owner, done) }
      }
      let preparedRead = stage.prepared != nil
      if preparedRead { stage.nativeCallbacks += 1 }
      var readPending = true
      read(native.review, actionDeadline, current.storageOwner) { result in
        guard readPending else { return }
        readPending = false
        defer { if preparedRead { self.finishPreparedCallback(stage) } }
        guard self.operation === current, current.stage === stage,
              stage.phase == (stage.prepared == nil ? .reviewing : .preparing) else {
          if case .success(let review) = result { review.close() }
          return
        }
        switch result {
        case .failure(let failure):
          if stage.prepared != nil { self.rollbackStage(current, stage: stage, failure: failure) }
          else { completion(.failure(failure)); self.terminateCurrent(failure) }
        case .success(let review):

          if stage.prepared != nil {
            self.commitDecodedReview(review, current: current, stage: stage, replacement: replacement)
            return
          }

          guard let reviewId = self.makeAlias() else {
            review.close(); completion(.failure(.native)); self.terminateCurrent(.native); return
          }
          let priorNativeId = current.nativeOperationId
          guard replacement == (priorNativeId != nil && priorNativeId != review.operationId) else {
            review.close(); completion(.failure(.native)); self.terminateCurrent(.native); return
          }
          let ownerId: String
          if replacement {
            guard let replacementId = self.makeAlias() else {
              review.close(); completion(.failure(.native)); self.terminateCurrent(.native); return
            }
            current.id = replacementId
            ownerId = replacementId
          } else {
            ownerId = current.id
          }
          current.nativeOperationId = review.operationId
          if let display = current.response?.displayId { self.concealDisplay(display) }
          current.response?.frameFence.close(); current.response?.metadata?.close()
          current.response = nil
          stage.review = review; stage.reviewId = reviewId
          if let pending = current.pendingTermination {
            current.pendingTermination = nil
            if pending.requestedId != current.id {
              pending.completion(.success(["version": 1, "id": pending.requestedId, "status": "absent"]))
            } else {
              let outcome = self.terminateNow(current)
              pending.completion(outcome)
              completion(.failure(.cancelled))
              return
            }
          }
          if current.lifecycleTerminating {
            _ = self.terminateNow(current); completion(.failure(.cancelled)); return
          }

          completion(.success([
            "version": 1, "outcome": replacement ? "replaced" : "reviewed",
            "id": id, "ownerId": ownerId,
            "phase": "reviewing", "reviewId": reviewId,
            "binding": review.bindingHex, "review": review.review,
          ]))
        }
      }
    }
    if let handoff = preparedHandoff {
      stage.originalId = id
      stage.nativeCallbacks += 1
      var preparePending = true
      handoff.prepare(hidden.value) { result in
        guard preparePending else { return }
        preparePending = false
        defer { self.finishPreparedCallback(stage) }
        var prepared = result
        defer { withUnsafeMutableBytes(of: &prepared) { IOSSharedSpendBytes.erase($0) } }
        guard self.operation === current, current.stage === stage, stage.phase == .preparing else {
          if prepared.status == 0, Self.nonzero(prepared.candidate) {
            stage.nativeCallbacks += 1
            if stage.cleanupDeadline == nil { stage.cleanupDeadline = self.now() + IOSProtectedAction.seconds }
            var abortPending = true
            handoff.abort(prepared.candidate, stage.cleanupDeadline!) { result in
              guard abortPending else { return }; abortPending = false
              // A late candidate still owns cleanup. Do not discard its receipt
              // while a camera/refusal cancellation is waiting for the worker.
              if result.status == 0, result.retained <= 1,
                 result.retained == 0 || (!stage.committed && current.response != nil) {
                stage.lateAbortRetained = result.retained == 1
              } else if (current.lifecycleTerminating || current.pendingTermination != nil),
                        [UInt32(2), 5, 15].contains(result.status), result.retained == 0 {
                stage.lateAbortRetained = false
              } else {
                stage.cleanupFailed = true
                self.hasCleanupFault = true
                current.storageOwner.block()
              }
              self.finishPreparedCallback(stage)
            }
          }
          return
        }
        var mapped = VaultRoundHiddenAcknowledgeResult()
        mapped.status = prepared.status; mapped.outcome = prepared.outcome
        mapped.review = prepared.candidate; mapped.request_retire = prepared.request_retire
        mapped.terminal_cancel = prepared.terminal_cancel; mapped.response = prepared.response
        defer { withUnsafeMutableBytes(of: &mapped) { IOSSharedSpendBytes.erase($0) } }
        if prepared.status == 0, [UInt32(1), 3].contains(prepared.outcome) {
          guard Self.nonzero(prepared.candidate) else {
            self.rollbackStage(current, stage: stage, failure: .native); return
          }
          stage.prepared = IOSNativeHandle(prepared)
          guard Self.nonzero(prepared.request_retire), Self.nonzero(prepared.terminal_cancel),
                Self.zero(prepared.response.display), Self.zero(prepared.response.acknowledgement),
                prepared.review_bytes > 0,
                Int(prepared.review_bytes) <= IOSSigningRoundLimits.maximumReviewBytes else {
            self.rollbackStage(current, stage: stage, failure: .native); return
          }
        } else {
          guard withUnsafeBytes(of: prepared.review_binding, { $0.allSatisfy { $0 == 0 } }),
                prepared.review_bytes == 0 else {
            self.rollbackStage(current, stage: stage, failure: .native); return
          }
        }
        receive(mapped)
      }
    } else { acknowledge(hidden.value, receive) }
  }

  private func finishPreparedCallback(_ stage: Stage) {
    precondition(Thread.isMainThread && stage.nativeCallbacks > 0)
    stage.nativeCallbacks -= 1
    if stage.nativeCallbacks == 0 {
      let ready = stage.cleanupReady
      stage.cleanupReady = nil
      ready?()
      if let current = operation { rollbackPreparedOnExitIfReady(current, stage: stage) }
    }
  }

  private func rollbackPreparedOnExitIfReady(_ current: Operation, stage: Stage) {
    guard operation === current, current.stage === stage, stage.phase == .committing,
          stage.prepared != nil, stage.nativeCallbacks == 0,
          current.lifecycleTerminating || current.pendingTermination != nil else { return }
    rollbackStage(current, stage: stage, failure: .cancelled)
  }

  private func commitDecodedReview(
    _ review: IOSSigningRoundReview, current: Operation, stage: Stage, replacement: Bool
  ) {
    guard let prepared = stage.prepared, let handoff = preparedHandoff else {
      review.close(); return
    }
    let candidate = prepared.value
    let binding = withUnsafeBytes(of: candidate.review_binding) { Array($0) }
    guard let deadline = stage.actionDeadline, now() < deadline else {
      review.close(); rollbackStage(current, stage: stage, failure: .expired); return
    }
    guard review.binding == binding, foreground(), current.storageOwner.isCurrent,
          !current.lifecycleTerminating, current.pendingTermination == nil else {
      review.close(); rollbackStage(current, stage: stage, failure: .cancelled); return
    }
    guard review.pinSigningDetail != nil else {
      review.close(); rollbackStage(current, stage: stage, failure: .native); return
    }
    guard let reviewId = makeAlias(), IOSSharedSpendBytes.isDigest(reviewId),
          replacement == (current.nativeOperationId != nil && current.nativeOperationId != review.operationId) else {
      review.close(); rollbackStage(current, stage: stage, failure: .native); return
    }
    let ownerId: String
    if replacement {
      guard let alias = makeAlias(), IOSSharedSpendBytes.isDigest(alias), alias != current.id else {
        review.close(); rollbackStage(current, stage: stage, failure: .native); return
      }
      ownerId = alias
      stage.replacementId = alias
    } else { ownerId = current.id }
    // Reserve every local object/alias and the reply before the irreversible step.
    stage.review = review; stage.reviewId = reviewId; stage.phase = .committing
    let reply: [String: Any] = [
      "version": 1, "outcome": replacement ? "replaced" : "reviewed",
      "id": current.id, "ownerId": ownerId, "phase": "reviewing", "reviewId": reviewId,
      "binding": review.bindingHex, "review": review.review,
    ]
    func valid(_ receipt: VaultRoundCommitResult) -> Bool {
      receipt.status == 0 && receipt.state == 2 && Self.nonzero(receipt.review) &&
        IOSSharedSpendBytes.sameToken(receipt.request_retire, candidate.request_retire) &&
        IOSSharedSpendBytes.sameToken(receipt.terminal_cancel, candidate.terminal_cancel)
    }
    func resolve(_ receipt: VaultRoundCommitResult, queried: Bool) {
      guard self.operation === current, current.stage === stage, stage.phase == .committing else { return }
      if !queried, receipt.status != 0, receipt.state == 0,
         Self.zero(receipt.review), Self.zero(receipt.request_retire), Self.zero(receipt.terminal_cancel) {
        // The ABI's canonical error establishes refusal. A later state query
        // cannot turn that refusal into authority to publish or replace.
        let failure: IOSVaultFailure
        switch receipt.status {
        case 2, 6: failure = .cancelled
        case 5: failure = .expired
        default: failure = IOSVaultFailure.ownerFailure(receipt.status) ?? .native
        }
        if failure == .storage { self.hasCleanupFault = true; current.storageOwner.block() }
        self.rollbackStage(current, stage: stage, failure: failure)
        return
      }
      if valid(receipt) {
        stage.committed = true
        guard self.now() < deadline else {
          self.rollbackStage(current, stage: stage, failure: .expired); return
        }
        guard self.foreground(), current.storageOwner.isCurrent,
              !current.lifecycleTerminating, current.pendingTermination == nil else {
          self.rollbackStage(current, stage: stage, failure: .cancelled); return
        }
        stage.reviewToken?.close(); stage.requestRetire?.close()
        stage.reviewToken = IOSNativeHandle(receipt.review)
        stage.requestRetire = IOSNativeHandle(receipt.request_retire)
        current.terminalCancel = IOSNativeHandle(receipt.terminal_cancel)
        current.id = ownerId; current.nativeOperationId = review.operationId
        if let display = current.response?.displayId { self.concealDisplay(display) }
        current.response?.frameFence.close(); current.response?.metadata?.close()
        current.response = nil
        stage.phase = .reviewing
        let completion = stage.preparationCompletion
        stage.preparationCompletion = nil
        completion?(.success(reply))
      } else if !queried {
        // A malformed/lost result does not establish whether commit happened.
        // Query the exact candidate once; never resubmit commit.
        if stage.cleanupDeadline == nil { stage.cleanupDeadline = self.now() + IOSProtectedAction.seconds }
        stage.nativeCallbacks += 1
        var statePending = true
        handoff.state(candidate.candidate, stage.cleanupDeadline!) {
          guard statePending else { return }; statePending = false
          defer { self.finishPreparedCallback(stage) }
          resolve($0, queried: true)
        }
      } else if receipt.status == 0, [UInt32(1), 3, 4].contains(receipt.state),
                Self.zero(receipt.review), Self.zero(receipt.request_retire), Self.zero(receipt.terminal_cancel) {
        self.rollbackStage(current, stage: stage, failure: .native)
      } else if current.lifecycleTerminating || current.pendingTermination != nil {
        self.rollbackStage(current, stage: stage, failure: .cancelled)
      } else {
        // Unknown cleanup cannot admit another owner or offer an old response.
        self.hasCleanupFault = true; current.storageOwner.block()
        let completion = stage.preparationCompletion
        stage.preparationCompletion = nil
        completion?(.failure(.storage))
      }
    }
    stage.nativeCallbacks += 1
    var commitPending = true
    handoff.commit(candidate.candidate, binding, deadline, current.storageOwner) {
      guard commitPending else { return }; commitPending = false
      defer { self.finishPreparedCallback(stage) }
      resolve($0, queried: false)
    }
  }

  func finish(id: String, reviewId: String, binding: String,
              admitted: @escaping () -> Void = {},
              refused: @escaping () -> Void = {},
              completion: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id, let stage = current.stage,
          stage.phase == .reviewing, stage.reviewId == reviewId,
          let review = stage.review, review.bindingHex == binding,
          let reviewToken = stage.reviewToken else {
      completion(.failure(operation == nil ? .cancelled : .native)); return
    }
    let diagnostics = IOSPhraseDiagnosticTrace(signing: true)
    stage.diagnostics = diagnostics
    guard foreground(), current.storageOwner.isCurrent else {
      diagnostics.mark("signing-admission")
      diagnostics.fail("cancelled")
      completion(.failure(.cancelled)); terminateCurrent(.cancelled); return
    }
    // Matching approval arguments acknowledge delivery. The camera's original
    // scan alias no longer has authority over this review or later signing work.
    stage.prepared?.close(); stage.prepared = nil
    stage.originalId = nil; stage.replacementId = nil
    var protectedAdmitted = false
    finishProtected(reviewToken.value, review.binding, review.pinSigningDetail, current.storageOwner, diagnostics, {
      guard self.operation === current, current.stage === stage, stage.phase == .reviewing,
            !protectedAdmitted else { return }
      protectedAdmitted = true
      stage.phase = .authorizing
      admitted()
    }) { result in
      guard self.operation === current, current.stage === stage,
            stage.phase == (protectedAdmitted ? .authorizing : .reviewing) else { return }
      // Select the legacy terminal reply without granting a protected read.
      if !protectedAdmitted, case .failure = result { refused() }
      if current.lifecycleTerminating {
        _ = self.terminateNow(current); completion(.failure(.cancelled)); return
      }
      if !protectedAdmitted {
        if case .approvalLeaseExpired = result {
          // Keep the exact review owner for cancelSharedSpendReview. That
          // request concealment, rather than terminal cancel, preserves a
          // previously accepted round while Dart presents ordinary expiry.
          diagnostics.fail("expired")
          completion(.failure(.expired)); return
        }
        if case .success = result {
          completion(.failure(.native)); self.terminateCurrent(.native); return
        }
      }
      switch result {
      case .approvalLeaseExpired:
        completion(.failure(.native)); self.terminateCurrent(.native)
      case .failure(let failure):
        diagnostics.fail(failure.diagnosticReason)
        if failure == .cancelled {
          guard self.foreground(), current.storageOwner.isCurrent else {
            let terminalFailure: IOSVaultFailure = current.storageOwner.isCurrent ? .cancelled : .storage
            completion(.failure(terminalFailure)); self.terminateCurrent(terminalFailure)
            return
          }
          stage.phase = .reviewing
          completion(.failure(failure))
        } else {
          completion(.failure(failure)); self.terminateCurrent(failure)
        }
      case .success(let response):
        let responseOwner = IOSNativeHandle(response)
        guard let redisplayDeadline = IOSProtectedAction.deadline(now: self.now()) else {
          diagnostics.mark("signing-lifetime")
          diagnostics.fail("expired", nativeStatus: 0)
          completion(.failure(.expired)); self.terminateCurrent(.expired); return
        }
        self.redisplayProtected(response, redisplayDeadline, current.storageOwner, diagnostics) { displayed in
          guard self.operation === current, current.stage === stage else {
            if case .success(let frames) = displayed { frames.close() }
            return
          }
          if current.lifecycleTerminating {
            if case .success(let metadata) = displayed { metadata.close() }
            _ = self.terminateNow(current); completion(.failure(.cancelled)); return
          }
          switch displayed {
          case .failure(let failure):
            diagnostics.fail(failure.diagnosticReason)
            completion(.failure(failure)); self.terminateCurrent(failure)
          case .success(let metadata):

            guard metadata.matches(review) else {
              diagnostics.mark("signing-metadata-match")
              diagnostics.fail("native", nativeStatus: 0)
              #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
              IOSAppE2E.recordSigningRoundCoordinatorReject("operationMismatch")
              #endif
              metadata.close(); completion(.failure(.native)); self.terminateCurrent(.native); return
            }
            guard let displayId = self.makeAlias() else {
              diagnostics.mark("signing-admission")
              diagnostics.fail("native", nativeStatus: 0)
              metadata.close(); completion(.failure(.native)); self.terminateCurrent(.native); return
            }
            stage.review?.close(); stage.review = nil
            current.stage = nil
            current.response = Response(handle: responseOwner, metadata: metadata, displayId: displayId,
                                        diagnostics: diagnostics)
            let descriptor = self.responseDescriptor(
              current, displayId: displayId, metadata: metadata.identity)
            completion(.success(descriptor))
          }
        }
      }
    }
  }

  func frame(id: String, displayId: String, index: Int,
             completion reply: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    if operation?.id == id, operation?.stage != nil { reply(.failure(.busy)); return }
    guard let current = operation, current.id == id, !current.lifecycleTerminating,
      let response = current.response, response.displayId == displayId,
      let metadata = response.metadata, !metadata.isClosed, !response.framePending,
      let count = metadata.identity.countForSlot(index), foreground(),
      current.storageOwner.isCurrent else {
      reply(.failure(operation == nil ? .cancelled : .native)); return
    }
    let fence = response.frameFence
    response.framePending = true
    var replied = false
    fetchFrame(response.handle.value, index, metadata.identity, current.storageOwner, fence,
               response.diagnostics) { result in
      precondition(Thread.isMainThread)
      // A platform adapter owns exactly one callback; reject a broken duplicate
      // without publishing its matrix or altering an already settled generation.
      guard !replied else { if case .success(let frame) = result { frame.close() }; return }
      replied = true
      defer {
        response.framePending = false
        if current.lifecycleTerminating, self.operation === current {
          let pending = current.pendingTermination; current.pendingTermination = nil
          let closed = self.terminateNow(current)
          pending?.completion(closed)
        }
      }
      if case .failure(.storage) = result, self.operation === current, current.response === response {
        self.hasCleanupFault = true; current.storageOwner.block()
        response.diagnostics.fail(IOSVaultFailure.storage.diagnosticReason)
        reply(.failure(.storage)); self.terminateCurrent(.storage); return
      }
      guard self.operation === current, current.id == id, current.response === response,
        response.frameFence === fence, fence.isCurrent, !current.lifecycleTerminating,
        response.displayId == displayId, response.metadata === metadata, !metadata.isClosed,
        self.foreground(), current.storageOwner.isCurrent else {
        if case .success(let frame) = result { frame.close() }
        reply(.failure(.cancelled)); return
      }
      switch result {
      case .failure(let failure):
        response.diagnostics.fail(failure.diagnosticReason)
        reply(.failure(failure))
      case .success(let frame):
        defer { frame.close() }
        guard let modules = frame.typedData() else {
          reply(.failure(.native)); return
        }
        reply(.success([
          "version": 1, "id": id, "displayId": displayId,
          "index": index, "count": count, "size": frame.size, "modules": modules,
        ]))
      }
    }
  }

  func concealResponse(id: String, displayId: String) -> Result<[String: Any], IOSVaultFailure> {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id, let response = current.response else {
      return .success(["version": 1, "id": id, "status": "absent"])
    }
    guard response.displayId == displayId else { return .failure(.cancelled) }
    response.frameFence.close()
    concealDisplay(displayId)
    response.metadata?.close(); response.metadata = nil; response.displayId = nil
    return .success(["version": 1, "id": id, "status": "hidden"])
  }

  func redisplayResponse(id: String,
                         completion: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id, let response = current.response else {
      completion(.failure(.cancelled)); return
    }
    guard current.stage == nil, !response.framePending, response.metadata == nil, foreground(), current.storageOwner.isCurrent,
          let actionDeadline = IOSProtectedAction.deadline(now: now())
    else { completion(.failure(.busy)); return }
    response.frameFence.close()
    let presentation = IOSSigningRoundFrameFence()
    response.frameFence = presentation
    redisplayProtected(response.handle.value, actionDeadline, current.storageOwner, response.diagnostics) { result in
      guard self.operation === current, current.response === response else {
        if case .success(let metadata) = result { metadata.close() }
        return
      }
      guard current.stage == nil, response.frameFence === presentation, presentation.isCurrent else {
        if case .success(let metadata) = result { metadata.close() }
        completion(.failure(.busy)); return
      }
      switch result {
      case .failure(let failure):
        response.diagnostics.fail(failure.diagnosticReason)
        completion(.failure(failure))
      case .success(let metadata):
        guard metadata.identity == response.metadataIdentity else {
          response.diagnostics.mark("signing-metadata-match")
          response.diagnostics.fail("native", nativeStatus: 0)
          metadata.close(); completion(.failure(.native)); return
        }
        guard let displayId = self.makeAlias() else {
          response.diagnostics.mark("signing-admission")
          response.diagnostics.fail("native", nativeStatus: 0)
          metadata.close(); completion(.failure(.native)); return
        }

        response.metadata = metadata; response.displayId = displayId
        let descriptor = self.responseDescriptor(
          current, displayId: displayId, metadata: metadata.identity)
        completion(.success(descriptor))
      }
    }
  }

  func diagnostic(id: String) -> [String: Any]? {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id else { return nil }
    return current.stage?.diagnostics?.wire ?? current.response?.diagnostics.wire
  }

  func cancelHandle(id: String, handle alias: String) {
    precondition(Thread.isMainThread)
    guard let current = operation, let stage = current.stage,
          (stage.originalId ?? current.id) == id, stage.alias == alias,
          [.scanning, .awaitingCameraStop, .awaitingHidden, .preparing].contains(stage.phase) else { return }
    _ = rollbackStage(current, stage: stage, failure: .cancelled,
      drainAsynchronously: stage.phase == .preparing)
  }

  private func retainedAbortAssociation(_ current: Operation, id: String, alias: String) -> Bool {
    guard operation === current, current.id == id, let aborted = current.abortedScan,
          aborted.id == id, aborted.alias == alias else { return false }
    guard current.stage == nil, !current.lifecycleTerminating, current.pendingTermination == nil,
          !hasCleanupFault, current.storageOwner.isCurrent,
          current.response === aborted.response else {
      current.abortedScan = nil
      return false
    }
    return true
  }

  /// Called on the main thread after the exact camera/presentation drain.
  /// A saved native success may only lose retention, never acquire it later.
  func reconcileScanCancellation(id: String, handle alias: String, value: [String: Any])
    -> Result<[String: Any], IOSVaultFailure> {
    precondition(Thread.isMainThread)
    guard !hasCleanupFault else { return .failure(.storage) }
    let retained = value["retained"] as? Bool == true && operation.map {
      retainedAbortAssociation($0, id: id, alias: alias)
    } == true
    var reply = value
    reply["retained"] = retained
    return .success(reply)
  }

  func cancelScan(id: String, handle alias: String,
                  completion: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard !hasCleanupFault else { completion(.failure(.storage)); return }
    guard let current = operation else {
      completion(.success(["version": 1, "id": id, "status": "absent", "retained": false])); return
    }
    guard let stage = current.stage, stage.alias == alias,
          (stage.originalId ?? current.id) == id else {
      let retained = retainedAbortAssociation(current, id: id, alias: alias)
      completion(.success(["version": 1, "id": id, "status": "absent", "retained": retained])); return
    }
    guard !stage.cleanupFailed else { completion(.failure(.storage)); return }
    guard stage.cancelCompletion == nil else { completion(.failure(.busy)); return }
    if stage.phase == .cancelling {
      // Autonomous camera/refusal cleanup already owns the worker. Join its
      // exact pending receipt rather than reporting absence before it settles.
      stage.cancelCompletion = completion
      return
    }
    if stage.prepared == nil && ![.scanning, .awaitingCameraStop, .awaitingHidden, .preparing].contains(stage.phase) {
      completion(.success(["version": 1, "id": id, "status": "absent", "retained": false])); return
    }
    stage.cancelCompletion = completion
    _ = rollbackStage(current, stage: stage, failure: .cancelled, drainAsynchronously: true)
  }

  func cancelReview(id: String, reviewId: String) -> Result<[String: Any], IOSVaultFailure> {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id, let stage = current.stage,
          stage.phase == .reviewing, stage.reviewId == reviewId,
          let token = stage.requestRetire else {
      let retained = operation.map { $0.id == id && $0.storageOwner.isCurrent && $0.response != nil } ?? false
      return .success(["version": 1, "id": id, "status": "absent", "retained": retained])
    }
    let status = concealRequest(token.value)
    guard [UInt32(0), 2, 5].contains(status) else {
      hasCleanupFault = true; current.storageOwner.block(); return .failure(.storage)
    }
    stage.review?.close(); current.stage = nil
    let retained = false
    closeIfEmpty(current)
    return .success(["version": 1, "id": id, "status": "cancelled", "retained": retained])
  }

  func terminate(id: String,
                 completion: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id else {
      completion(.success(["version": 1, "id": id, "status": "absent"])); return
    }
    current.abortedScan = nil
    guard current.stage?.cleanupFailed != true else { completion(.failure(.storage)); return }
    if current.response?.framePending == true {
      guard current.pendingTermination == nil else { completion(.failure(.busy)); return }
      current.pendingTermination = (id, completion)
      interrupt()
      return
    }
    if let stage = current.stage, stage.phase == .scanning {
      guard current.pendingTermination == nil else { completion(.failure(.busy)); return }
      current.pendingTermination = (id, completion)
      precondition(stage.preparationCompletion == nil)
      stage.preparationCompletion = { result in
        guard case .failure(.storage) = result,
              let pending = current.pendingTermination else { return }
        current.pendingTermination = nil
        pending.completion(.failure(.storage))
      }
      _ = rollbackStage(
        current, stage: stage, failure: .cancelled, drainAsynchronously: true
      )
      return
    }
    if let phase = current.stage?.phase,
       phase == .preparing || phase == .committing || phase == .cancelling {
      guard current.pendingTermination == nil else { completion(.failure(.busy)); return }
      current.pendingTermination = (id, completion)
      if let stage = current.stage { rollbackPreparedOnExitIfReady(current, stage: stage) }
      return
    }
    completion(terminateNow(current))
  }

  private func terminateNow(_ current: Operation) -> Result<[String: Any], IOSVaultFailure> {
    if operation === current { endKeepAwake(current.id) }
    let id = current.id
    let released: Bool
    if let token = current.terminalCancel {
      released = [UInt32(0), 2, 5].contains(terminalCancel(token.value))
    } else if let scan = current.stage?.scan {
      released = [UInt32(0), 2, 5].contains(cancelIntake(scan.value))
    } else { released = false }
    guard released else {
      hasCleanupFault = true; current.storageOwner.block(); return .failure(.storage)
    }
    close(current)
    return hasCleanupFault ? .failure(.storage) : .success(["version": 1, "id": id, "status": "closed"])
  }

  func interrupt() {
    precondition(Thread.isMainThread)
    guard let current = operation else { return }
    current.abortedScan = nil
    if current.response?.framePending == true {
      current.lifecycleTerminating = true
      if let display = current.response?.displayId { concealDisplay(display) }
      current.response?.frameFence.close(); current.response?.metadata?.close(); current.response?.metadata = nil
      return
    }
    if let stage = current.stage,
       stage.phase == .preparing || stage.phase == .committing || stage.phase == .cancelling ||
         (stage.phase == .reviewing && stage.review == nil) ||
         stage.phase == .authorizing {
      current.lifecycleTerminating = true
      clearCamera(stage.alias)
      if let display = current.response?.displayId { concealDisplay(display) }
      current.response?.frameFence.close(); current.response?.metadata?.close(); current.response?.metadata = nil
      rollbackPreparedOnExitIfReady(current, stage: stage)
      return
    }
    let released: Bool
    if let token = current.terminalCancel {
      released = [UInt32(0), 2, 5].contains(terminalCancel(token.value))
    } else if let scan = current.stage?.scan {
      released = [UInt32(0), 2, 5].contains(cancelIntake(scan.value))
    } else { released = false }
    if !released { hasCleanupFault = true; current.storageOwner.block() }
    close(current)
  }

  private func terminateCurrent(_ failure: IOSVaultFailure) {
    guard let current = operation else { return }
    if failure != .cancelled {
      event(envelope(current, phase: "error", result: errorResult(failure)))
    }
    _ = terminateNow(current)
  }

  /// A replacement request is provisional until it produces a reviewed round
  /// or a replay response. Rejecting that stage restores an eligible predecessor;
  /// an expired predecessor is terminally retired instead.
  @discardableResult
  private func rollbackStage(
    _ current: Operation, stage: Stage, failure: IOSVaultFailure,
    drainAsynchronously: Bool = false
  ) -> Bool {
    guard operation === current, current.stage === stage else { return true }
    if failure == .storage && stage.prepared == nil {
      hasCleanupFault = true; current.storageOwner.block()
      terminateCurrent(.storage); return operation !== current
    }
    guard stage.phase != .cancelling else { return true }
    endKeepAwake(current.id)
    if failure != .cancelled {
      event(envelope(current, phase: "error", result: errorResult(failure)))
    }
    clearCamera(stage.alias)
    stage.phase = .cancelling
    var retainedOutcome: Bool?
    var terminalExitSettled = false
    if stage.cleanupDeadline == nil { stage.cleanupDeadline = now() + IOSProtectedAction.seconds }
    let cleanupDeadline = stage.cleanupDeadline!
    func finish(_ status: UInt32) {
      precondition(Thread.isMainThread)
      guard self.operation === current, current.stage === stage,
            stage.phase == .cancelling else { return }
      guard stage.nativeCallbacks == 0 else {
        stage.cleanupReady = { finish(status) }
        return
      }
      let status: UInt32 = stage.cleanupFailed ? 9 : status
      if stage.lateAbortRetained == false { retainedOutcome = false }
      if [UInt32(0), 2].contains(status),
         let handoff = self.preparedHandoff, !terminalExitSettled,
         current.lifecycleTerminating || current.pendingTermination != nil,
         let terminal = stage.prepared?.value.terminal_cancel ?? current.terminalCancel?.value {
        // Either exact terminal may own an unadopted replacement's closing
        // marker. Drain both on the worker before releasing the native owner.
        stage.nativeCallbacks += 1
        handoff.retire(terminal, current.terminalCancel?.value, cleanupDeadline) { status in
          defer { self.finishPreparedCallback(stage) }
          terminalExitSettled = true; retainedOutcome = false
          finish([UInt32(0), 2, 5].contains(status) ? 0 : 9)
        }
        return
      }
      let completion = stage.preparationCompletion
      stage.preparationCompletion = nil
      let cancelled = stage.cancelCompletion
      stage.cancelCompletion = nil
      let requestedId = stage.originalId ?? current.id
      func cancelledReply(_ retained: Bool) {
        if self.hasCleanupFault { cancelled?(.failure(.storage)) }
        else { cancelled?(.success(["version": 1, "id": requestedId, "status": "revoked", "retained": retained])) }
      }
      if status == 5 {
        self.close(current)
        completion?(.failure(.expired))
        cancelledReply(false)
        return
      }
      guard [UInt32(0), 2].contains(status) else {
        self.hasCleanupFault = true
        stage.cleanupFailed = true
        current.storageOwner.block()
        let pending = current.pendingTermination
        current.pendingTermination = nil
        pending?.completion(.failure(.storage))
        completion?(.failure(.storage))
        cancelled?(.failure(.storage))
        return
      }

      stage.review?.close()
      if retainedOutcome == false {
        let pending = current.pendingTermination
        current.pendingTermination = nil
        self.close(current)
        if let pending {
          pending.completion(self.hasCleanupFault ? .failure(.storage) :
            .success(["version": 1, "id": pending.requestedId, "status": "closed"]))
        }
        completion?(.failure(self.hasCleanupFault ? .storage : failure)); cancelledReply(false)
        return
      }
      if current.lifecycleTerminating {
        _ = self.terminateNow(current)
        completion?(.failure(.cancelled))
        cancelledReply(false)
        return
      }
      if let pending = current.pendingTermination {
        current.pendingTermination = nil
        pending.completion(self.terminateNow(current))
        completion?(.failure(.cancelled))
        cancelledReply(false)
        return
      }
      current.stage = nil
      self.closeIfEmpty(current)
      if let response = current.response, self.operation === current, current.storageOwner.isCurrent {
        current.abortedScan = (requestedId, stage.alias, response)
      }
      completion?(.failure(failure))
      cancelledReply(self.retainedAbortAssociation(current, id: requestedId, alias: stage.alias))
    }
    if let prepared = stage.prepared, let handoff = preparedHandoff {
      handoff.abort(prepared.value.candidate, cleanupDeadline) { result in
        if (current.lifecycleTerminating || current.pendingTermination != nil),
           [UInt32(2), 5, 15].contains(result.status), result.retained == 0 {
          retainedOutcome = false
          finish(0); return
        }
        guard result.status == 0, result.retained <= 1,
              result.retained == 0 || (!stage.committed && current.response != nil) else {
          finish(9); return
        }
        retainedOutcome = result.retained == 1
        finish(0)
      }
      return true
    }
    if drainAsynchronously {
      drainIntake(stage.scan.value, cleanupDeadline, finish)
      return true
    }
    let status = cancelIntake(stage.scan.value)
    if status == 4 {
      drainIntake(stage.scan.value, cleanupDeadline, finish)
      return true
    }
    finish(status)
    return [UInt32(0), 2, 5].contains(status)
  }

  private func closeIfEmpty(_ current: Operation) {
    if current.stage == nil && current.response == nil { close(current) }
  }

  private func close(_ current: Operation) {
    guard operation === current else { return }
    if let alias = current.stage?.alias { clearCamera(alias) }
    if let display = current.response?.displayId { concealDisplay(display) }
    let pending = current.pendingTermination
    current.pendingTermination = nil
    current.stage?.review?.close(); current.response?.frameFence.close(); current.response?.metadata?.close()
    current.stage = nil; current.response = nil; current.terminalCancel = nil
    current.abortedScan = nil
    operation = nil
    endKeepAwake(current.id)
    current.storageOwner.close()
    pending?.completion(.failure(.cancelled))
  }

  private func responseDescriptor(_ current: Operation, displayId: String, metadata: IOSSigningRoundMetadata.Identity,
                                  outcome: String? = nil) -> [String: Any] {
    var value: [String: Any] = [
      "version": 1, "id": current.id, "phase": "response",
      "displayId": displayId, "frameCount": metadata.frameCount,
      "coarserFrameCounts": metadata.coarserFrameCounts, "repairFrameCount": metadata.repairFrameCount,
    ]
    if let outcome { value["outcome"] = outcome }
    return value
  }

  private func envelope(_ current: Operation, phase: String, result: [String: Any]) -> [String: Any] {
    ["version": 1, "kind": "sharedSpend", "id": current.id, "phase": phase, "result": result]
  }
  private func errorCode(_ failure: IOSVaultFailure) -> String {
    switch failure {
    case .invalidInput: return "invalid_input"
    case .bindingMismatch: return "binding_mismatch"
    case .mixedPurpose: return "mixed_purpose"
    case .signingFailed: return "signing_failed"
    case .inactive: return "inactive"
    case .busy: return "busy"
    case .cancelled: return "cancelled"
    case .expired: return "expired"
    case .denied: return "denied"
    case .unavailable: return "unavailable"
    case .biometricPolicyChangedFaceID: return "biometric_policy_changed_face_id"
    case .biometricPolicyChangedTouchID: return "biometric_policy_changed_touch_id"
    case .biometricPolicyChangedOpticID: return "biometric_policy_changed_optic_id"
    case .biometricPolicyChangedBiometrics: return "biometric_policy_changed_biometrics"
    case .storage: return "storage"
    case .resourceLimit: return "resource_limit"
    case .unsupportedAddress: return "unsupported_address"
    case .externalSaplingRecipient: return "external_sapling_recipient"
    case .orchardInflow: return "orchard_inflow"
    case .saplingNewFunds: return "sapling_new_funds"
    case .unsupportedRequest: return "unsupported_request"
    case .unsupportedVersion: return "unsupported_version"
    case .roundContinuationUnavailable: return "round_continuation_unavailable"
    case .networkMismatch: return "network_mismatch"
    case .consensusBranchExpiry: return "consensus_branch_expiry"
    case .expiryOutOfRange: return "expiry_out_of_range"
    case .oneTimeAddressVerificationDisabled: return "one_time_address_verification_disabled"
    case .pqTransparentNotOwned: return "pq_transparent_not_owned"
    default: return "native"
    }
  }
  private func errorResult(_ failure: IOSVaultFailure) -> [String: Any] {
    if failure.nativeStatus != nil { return failure.signingErrorResult }
    return ["code": errorCode(failure)]
  }
  private static func nonzero(_ token: VaultNativeToken) -> Bool {
    withUnsafeBytes(of: token) { $0.contains { $0 != 0 } }
  }
  private static func zero(_ token: VaultNativeToken) -> Bool { !nonzero(token) }
  private static func same(
    _ lhs: VaultRoundResponseHandle, _ rhs: VaultRoundResponseHandle
  ) -> Bool {
    IOSSharedSpendBytes.sameToken(lhs.display, rhs.display) &&
      IOSSharedSpendBytes.sameToken(lhs.acknowledgement, rhs.acknowledgement)
  }
  static func validResponse(_ response: VaultRoundResponseHandle) -> Bool {
    nonzero(response.display) && nonzero(response.acknowledgement)
  }
}
