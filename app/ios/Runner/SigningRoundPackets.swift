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
    Self.pinSigningDetail(for: review)
  }

  static func pinSigningDetail(for review: [String: Any]) -> [String: Any]? {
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
    switch review["network"] as? String {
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
