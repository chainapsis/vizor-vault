import Flutter
import Foundation
import Security

enum IOSSharedSpendRequest {
  static func id(_ arguments: Any?) -> String? { IOSAccountReveal.parse(arguments) }

  static func finish(_ arguments: Any?) -> (id: String, binding: Any)? {
    guard let source = arguments as? [String: Any],
          Set(source.keys) == ["version", "id", "binding"],
          let version = source["version"], let candidate = source["id"],
          let id = IOSAccountReveal.parse(["version": version, "id": candidate]),
          source["binding"] is [String: Any] else { return nil }
    return (id, source["binding"]!)
  }

  static func frame(_ arguments: Any?) -> (id: String, displayId: String, index: Int)? {
    frame(arguments, maximumFrames: IOSSharedSpendFrames.maximumFrames)
  }

  static func frame(
    _ arguments: Any?, maximumFrames: Int
  ) -> (id: String, displayId: String, index: Int)? {
    guard let source = arguments as? [String: Any],
          Set(source.keys) == ["version", "id", "displayId", "index"],
          let version = source["version"], let candidate = source["id"],
          let id = IOSAccountReveal.parse(["version": version, "id": candidate]),
          let displayId = source["displayId"] as? String,
          IOSSharedSpendBinding.isDigest(displayId),
          let index = source["index"] as? NSNumber,
          CFGetTypeID(index) != CFBooleanGetTypeID(),
          ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"].contains(String(cString: index.objCType)),
          index.int64Value >= 0, index.int64Value < Int64(maximumFrames)
    else { return nil }
    return (id, displayId, index.intValue)
  }

  static func concealed(_ arguments: Any?) -> (id: String, displayId: String?)? {
    guard let source = arguments as? [String: Any],
          Set(source.keys) == ["version", "id", "displayId"],
          let version = source["version"], let candidate = source["id"],
          let id = IOSAccountReveal.parse(["version": version, "id": candidate])
    else { return nil }
    let rawDisplay = source["displayId"]
    if rawDisplay is NSNull { return (id, nil) }
    guard let displayId = rawDisplay as? String,
          IOSSharedSpendBinding.isDigest(displayId) else { return nil }
    return (id, displayId)
  }
}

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
          let handle = source["handle"] as? String, IOSSharedSpendBinding.isDigest(handle)
    else { return nil }
    return (id, handle)
  }

  static func cancelReview(_ arguments: Any?) -> (id: String, reviewId: String)? {
    guard let source = arguments as? [String: Any],
          Set(source.keys) == ["version", "id", "reviewId"],
          let version = source["version"], let candidate = source["id"],
          let id = IOSAccountReveal.parse(["version": version, "id": candidate]),
          let reviewId = source["reviewId"] as? String,
          IOSSharedSpendBinding.isDigest(reviewId)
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
          IOSSharedSpendBinding.isDigest(reviewId), IOSSharedSpendBinding.isDigest(binding)
    else { return nil }
    return (id, reviewId, binding)
  }

  static func frame(_ arguments: Any?) -> (id: String, displayId: String, index: Int)? {
    IOSSharedSpendRequest.frame(arguments, maximumFrames: IOSSigningRoundLimits.maximumFrames)
  }

  static func conceal(_ arguments: Any?) -> (id: String, displayId: String)? {
    guard let source = arguments as? [String: Any],
          Set(source.keys) == ["version", "id", "displayId"],
          let version = source["version"], let candidate = source["id"],
          let id = IOSAccountReveal.parse(["version": version, "id": candidate]),
          let displayId = source["displayId"] as? String,
          IOSSharedSpendBinding.isDigest(displayId)
    else { return nil }
    return (id, displayId)
  }
}

/// The schema-2 spend path is native-owned from camera admission through
/// response concealment. Flutter receives review facts and one QR matrix at a
/// time; it never receives protected custody bytes or canonical response CBOR.
final class IOSSharedSpendBinding {
  static let fieldNames = [
    "handle", "requestId", "requestDigest", "accountCommitment",
    "reviewHash", "effectHash", "shieldedSighash",
  ]

  private let lock = NSLock()
  enum Profile: String {
    case ordinary = "ordinary"
    case independentBatch = "independent_transaction_batch_v1"

    var usesGenericNativeLifetime: Bool { self == .independentBatch }
  }

  private enum Value {
    case ordinary(OrdinaryBox)
    case independentBatch(IndependentBatchBox)
  }

  private final class OrdinaryBox { var value: VaultSpendBinding; init(_ value: VaultSpendBinding) { self.value = value } }
  private final class IndependentBatchBox {
    var value: VaultNativeBatchBinding
    init(_ value: VaultNativeBatchBinding) { self.value = value }
  }
  struct IndependentBatchContext {
    let batchId: String
    let accountCommitment: String
    let itemCount: Int
  }

  let profile: Profile
  private var value: Value?
  private var independentBatchContext: IndependentBatchContext?
  private var closed = false

  init(taking value: inout VaultSpendBinding) {
    profile = .ordinary
    self.value = .ordinary(OrdinaryBox(value))
    withUnsafeMutableBytes(of: &value) { Self.erase($0) }
  }

  init(taking value: inout VaultNativeBatchBinding) {
    profile = .independentBatch
    self.value = .independentBatch(IndependentBatchBox(value))
    withUnsafeMutableBytes(of: &value) { Self.erase($0) }
  }

  deinit { close() }

  func close() {
    lock.lock()
    guard !closed else { lock.unlock(); return }
    closed = true
    let owned = value
    value = nil
    switch owned {
    case .ordinary(let box): withUnsafeMutableBytes(of: &box.value) { Self.erase($0) }
    case .independentBatch(let box): withUnsafeMutableBytes(of: &box.value) { Self.erase($0) }
    case nil: break
    }
    independentBatchContext = nil
    lock.unlock()
  }

  func withValue<T>(_ body: (VaultSpendBinding) -> T) -> T? {
    lock.lock()
    guard !closed else { lock.unlock(); return nil }
    guard let stored = value, case .ordinary(let box) = stored else { lock.unlock(); return nil }
    var copy = box.value
    lock.unlock()
    defer { withUnsafeMutableBytes(of: &copy) { Self.erase($0) } }
    return body(copy)
  }

  func withIndependentBatchValue<T>(_ body: (VaultNativeBatchBinding) -> T) -> T? {
    lock.lock()
    guard !closed else { lock.unlock(); return nil }
    guard let stored = value, case .independentBatch(let box) = stored else {
      lock.unlock(); return nil
    }
    var copy = box.value
    lock.unlock()
    defer { withUnsafeMutableBytes(of: &copy) { Self.erase($0) } }
    return body(copy)
  }

  func handleHex() -> String? {
    switch profile {
    case .ordinary: return withValue { Self.hex($0.handle) }
    case .independentBatch: return withIndependentBatchValue { Self.hex($0.handle) }
    }
  }

  func dictionary() -> [String: String]? {
    if profile == .independentBatch {
      return withIndependentBatchValue { value in
        [
          "profile": Profile.independentBatch.rawValue,
          "handle": Self.hex(value.handle),
          "batchDigest": Self.hex(value.batch_digest),
          "reviewHash": Self.hex(value.review_hash),
        ]
      }
    }
    return withValue { value in
      let bytes = withUnsafeBytes(of: value) { Array($0) }
      guard bytes.count == 32 * Self.fieldNames.count else { return [:] }
      var result: [String: String] = [:]
      for (index, field) in Self.fieldNames.enumerated() {
        result[field] = Self.hex(bytes[(index * 32)..<((index + 1) * 32)])
      }
      return result
    }.flatMap { $0.count == Self.fieldNames.count ? $0 : nil }
  }

  func matches(_ source: Any?) -> Bool {
    let names = profile == .ordinary
      ? Self.fieldNames : ["profile", "handle", "batchDigest", "reviewHash"]
    guard let source = source as? [String: Any], Set(source.keys) == Set(names),
          let expected = dictionary() else { return false }
    return names.allSatisfy {
      guard let actual = source[$0] as? String else { return false }
      if $0 != "profile", !Self.isDigest(actual) { return false }
      return actual == expected[$0]
    }
  }

  func bindIndependentBatchContext(
    batchId: String, accountCommitment: String, itemCount: Int
  ) -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard !closed, profile == .independentBatch, independentBatchContext == nil,
          Self.isDigest(batchId), Self.isDigest(accountCommitment), (2...4).contains(itemCount)
    else { return false }
    independentBatchContext = IndependentBatchContext(
      batchId: batchId, accountCommitment: accountCommitment, itemCount: itemCount)
    return true
  }

  func boundIndependentBatchContext() -> IndependentBatchContext? {
    lock.lock(); defer { lock.unlock() }
    guard !closed, profile == .independentBatch else { return nil }
    return independentBatchContext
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

  static func erase(_ bytes: UnsafeMutableRawBufferPointer) {
    _ = memset_s(bytes.baseAddress, bytes.count, 0, bytes.count)
  }
}

/// Owns the public review JSON returned by Rust after a fresh protected read.
/// The parser rejects platform drift before anything crosses the channel.
final class IOSSharedSpendReview {
  static let maximumBytes = 131_072
  private static let maximumAmountZat = 2_100_000_000_000_000
  private static let fields: Set<String> = [
    "schema_version", "request_id", "request_digest", "review_hash", "network",
    "account_commitment", "transaction_version", "consensus_branch_id",
    "expiry_height", "scope", "effect_hash", "shielded_sighash", "inputs",
    "outputs", "opaque_zero_outputs", "pool_balances", "fee_zat", "conventional_fee_zat",
    "fee_overpay_zat", "fee_above_standard", "change_index_unusual", "external_payment_zat", "external_debit_zat",
    "required_signatures", "action_counts", "resource_usage",
  ]

  let review: [String: Any]
  let binding: IOSSharedSpendBinding

  init?(bytes: UnsafeBufferPointer<UInt8>, binding: IOSSharedSpendBinding) {
    guard !bytes.isEmpty, bytes.count <= Self.maximumBytes,
          let object = try? JSONSerialization.jsonObject(with: Data(buffer: bytes)),
          let review = object as? [String: Any], Set(review.keys) == Self.fields,
          Self.integer(review["schema_version"]) == 2,
          [5, 6].contains(Self.integer(review["transaction_version"]) ?? -1),
          review["network"] as? String == IOSVaultNetwork.selected.label,
          let scope = review["scope"] as? [String: Any], Set(scope.keys) == ["kind"],
          scope["kind"] as? String == "single",
          review["inputs"] is [[String: Any]], review["outputs"] is [[String: Any]],
          review["pool_balances"] is [[String: Any]],
          review["required_signatures"] is [[String: Any]],
          review["action_counts"] is [[String: Any]],
          review["resource_usage"] is [String: Any],
          Self.validateSupportedReviewFacts(review),
          let expected = binding.dictionary(),
          review["request_id"] as? String == expected["requestId"],
          review["request_digest"] as? String == expected["requestDigest"],
          review["account_commitment"] as? String == expected["accountCommitment"],
          review["review_hash"] as? String == expected["reviewHash"],
          review["effect_hash"] as? String == expected["effectHash"],
          review["shielded_sighash"] as? String == expected["shieldedSighash"]
    else { binding.close(); return nil }
    self.review = review
    self.binding = binding
  }

  init?(independentBatchBytes bytes: UnsafeBufferPointer<UInt8>,
        binding: IOSSharedSpendBinding) {
    let envelopeFields: Set<String> = [
      "ok", "handle", "profile", "review", "batchDigest", "reviewHash", "lifetime",
    ]
    let reviewFields: Set<String> = [
      "network", "account_commitment", "batch_id", "batch_digest", "items",
      "total_recipient_zat", "total_fee_zat", "fee_above_standard", "total_debit_zat",
    ]
    guard binding.profile == .independentBatch, !bytes.isEmpty, bytes.count <= Self.maximumBytes,
          let object = try? JSONSerialization.jsonObject(with: Data(buffer: bytes)),
          let envelope = object as? [String: Any], Set(envelope.keys) == envelopeFields,
          Self.boolean(envelope["ok"]) == true,
          envelope["profile"] as? String == IOSSharedSpendBinding.Profile.independentBatch.rawValue,
          IOSQrLifetime.validatesChannelValue(envelope["lifetime"]),
          let expected = binding.dictionary(),
          envelope["handle"] as? String == expected["handle"],
          envelope["batchDigest"] as? String == expected["batchDigest"],
          envelope["reviewHash"] as? String == expected["reviewHash"],
          let review = envelope["review"] as? [String: Any], Set(review.keys) == reviewFields,
          review["network"] as? String == IOSVaultNetwork.selected.label,
          let accountCommitment = Self.byteArray(review["account_commitment"], count: 32),
          let batchId = Self.byteArray(review["batch_id"], count: 32),
          let batchDigest = Self.byteArray(review["batch_digest"], count: 32),
          let items = review["items"] as? [[String: Any]], (2...4).contains(items.count),
          let feeAboveStandard = Self.boolean(review["fee_above_standard"]),
          feeAboveStandard == items.contains(where: { item in
            guard let child = item["review"] as? [String: Any] else { return false }
            return Self.boolean(child["fee_above_standard"]) == true
          }),
          let totalRecipient = Self.unsigned(review["total_recipient_zat"], maximum: Self.maximumAmountZat),
          let totalFee = Self.unsigned(review["total_fee_zat"], maximum: Self.maximumAmountZat),
          let totalDebit = Self.unsigned(review["total_debit_zat"], maximum: Self.maximumAmountZat),
          Self.checkedAdd(totalRecipient, totalFee) == totalDebit,
          IOSSharedSpendBinding.hex(batchDigest) == expected["batchDigest"],
          Self.validIndependentBatchItems(
            items, network: IOSVaultNetwork.selected.label,
            accountCommitment: accountCommitment,
            totalRecipient: totalRecipient, totalFee: totalFee, totalDebit: totalDebit
          ),
          binding.bindIndependentBatchContext(
            batchId: IOSSharedSpendBinding.hex(batchId),
            accountCommitment: IOSSharedSpendBinding.hex(accountCommitment),
            itemCount: items.count
          )
    else { binding.close(); return nil }
    self.review = review
    self.binding = binding
  }

  deinit { binding.close() }
  func close() { binding.close() }

  func channelResult() -> [String: Any]? {
    guard let binding = binding.dictionary() else { return nil }
    var result: [String: Any] = ["review": review, "binding": binding]
    if self.binding.profile == .independentBatch {
      result["profile"] = IOSSharedSpendBinding.Profile.independentBatch.rawValue
    }
    return result
  }

  private static func boolean(_ value: Any?) -> Bool? {
    guard let value = value as? NSNumber,
          CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
    return value.boolValue
  }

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

  private static func byteArray(_ value: Any?, count: Int) -> [UInt8]? {
    guard let values = value as? [Any], values.count == count else { return nil }
    var bytes: [UInt8] = []
    bytes.reserveCapacity(count)
    for value in values {
      guard let byte = unsigned(value, maximum: 255) else { return nil }
      bytes.append(UInt8(byte))
    }
    return bytes
  }

  private static func checkedAdd(_ lhs: Int, _ rhs: Int) -> Int? {
    let (sum, overflow) = lhs.addingReportingOverflow(rhs)
    return !overflow && sum <= maximumAmountZat ? sum : nil
  }

  private static func validIndependentBatchItems(
    _ items: [[String: Any]], network: String, accountCommitment: [UInt8],
    totalRecipient: Int, totalFee: Int, totalDebit: Int
  ) -> Bool {
    let fields: Set<String> = [
      "index", "request_id", "request_digest", "review_hash", "effect_hash", "review",
    ]
    var recipientSum = 0
    var feeSum = 0
    var debitSum = 0
    var requestIds = Set<String>()
    var requestDigests = Set<String>()
    var effectHashes = Set<String>()
    var nullifiers = Set<String>()
    for (offset, item) in items.enumerated() {
      guard Set(item.keys) == fields, integer(item["index"]) == offset,
            let requestId = byteArray(item["request_id"], count: 32),
            let requestDigest = byteArray(item["request_digest"], count: 32),
            byteArray(item["review_hash"], count: 32) != nil,
            let effectHash = byteArray(item["effect_hash"], count: 32),
            let child = item["review"] as? [String: Any],
            let amounts = validIndependentBatchChild(
              child, network: network, accountCommitment: accountCommitment,
              nullifiers: &nullifiers
            ),
            requestIds.insert(IOSSharedSpendBinding.hex(requestId)).inserted,
            requestDigests.insert(IOSSharedSpendBinding.hex(requestDigest)).inserted,
            effectHashes.insert(IOSSharedSpendBinding.hex(effectHash)).inserted,
            let nextRecipient = checkedAdd(recipientSum, amounts.recipient),
            let nextFee = checkedAdd(feeSum, amounts.fee),
            let nextDebit = checkedAdd(debitSum, amounts.debit)
      else { return false }
      recipientSum = nextRecipient
      feeSum = nextFee
      debitSum = nextDebit
    }
    return recipientSum == totalRecipient && feeSum == totalFee && debitSum == totalDebit
  }

  private static func validIndependentBatchChild(
    _ review: [String: Any], network: String, accountCommitment: [UInt8],
    nullifiers: inout Set<String>
  ) -> (recipient: Int, fee: Int, debit: Int)? {
    let fields: Set<String> = [
      "network", "account_commitment", "transaction_version", "consensus_branch_id", "pool",
      "inputs", "external", "change", "fee_zat", "fee_above_standard", "expiry_height", "action_count",
    ]
    guard Set(review.keys) == fields, review["network"] as? String == network,
          byteArray(review["account_commitment"], count: 32) == accountCommitment,
          integer(review["transaction_version"]) == 6,
          unsigned(review["consensus_branch_id"], maximum: Int(UInt32.max)) != nil,
          review["pool"] as? String == "ironwood",
          let inputs = review["inputs"] as? [[String: Any]], inputs.count == 1,
          let external = review["external"] as? [String: Any],
          let change = review["change"] as? [String: Any],
          let fee = unsigned(review["fee_zat"], maximum: maximumAmountZat),
          boolean(review["fee_above_standard"]) != nil,
          unsigned(review["expiry_height"], maximum: Int(UInt32.max)) != nil,
          integer(review["action_count"]) == 2,
          let externalAmount = validIndependentBatchOutput(external, requireEmptyMemo: false),
          let changeAmount = validIndependentBatchOutput(change, requireEmptyMemo: true),
          integer(external["action_index"]) != integer(change["action_index"]),
          let inputValue = validIndependentBatchInput(inputs[0], nullifiers: &nullifiers),
          let recipientAndChange = checkedAdd(externalAmount, changeAmount),
          let completeDebit = checkedAdd(externalAmount, fee),
          checkedAdd(recipientAndChange, fee) == inputValue
    else { return nil }
    return (externalAmount, fee, completeDebit)
  }

  private static func validIndependentBatchInput(
    _ input: [String: Any], nullifiers: inout Set<String>
  ) -> Int? {
    let fields: Set<String> = ["action_index", "value_zat", "nullifier", "randomized_key"]
    guard Set(input.keys) == fields,
          let index = integer(input["action_index"]), (0..<2).contains(index),
          let value = unsigned(input["value_zat"], maximum: maximumAmountZat),
          let nullifier = byteArray(input["nullifier"], count: 32),
          byteArray(input["randomized_key"], count: 32) != nil,
          nullifiers.insert(IOSSharedSpendBinding.hex(nullifier)).inserted
    else { return nil }
    return value
  }

  private static func validIndependentBatchOutput(
    _ output: [String: Any], requireEmptyMemo: Bool
  ) -> Int? {
    let fields: Set<String> = [
      "action_index", "address", "receiver", "amount_zat", "memo", "memo_kind",
    ]
    guard Set(output.keys) == fields,
          let index = integer(output["action_index"]), (0..<2).contains(index),
          let address = output["address"] as? String, !address.isEmpty,
          address.utf8.count <= 512,
          address.utf8.allSatisfy({ (33...126).contains($0) }),
          byteArray(output["receiver"], count: 43) != nil,
          let amount = unsigned(output["amount_zat"], maximum: maximumAmountZat), amount > 0,
          let memo = byteArray(output["memo"], count: 512),
          let memoKind = output["memo_kind"] as? String,
          ["empty", "text", "arbitrary"].contains(memoKind),
          validMemo(memo, kind: memoKind), !requireEmptyMemo || memoKind == "empty"
    else { return nil }
    return amount
  }

  private static func validMemo(_ memo: [UInt8], kind: String) -> Bool {
    let empty = memo.first == 0xf6 && memo.dropFirst().allSatisfy { $0 == 0 }
    let end = memo.firstIndex(of: 0) ?? memo.endIndex
    let text = memo.first.map({ $0 <= 0xf4 }) == true &&
      (end == memo.endIndex || memo[end...].allSatisfy { $0 == 0 }) &&
      String(bytes: memo[..<end], encoding: .utf8) != nil
    switch kind {
    case "empty": return empty
    case "text": return !empty && text
    case "arbitrary": return !empty && !text
    default: return false
    }
  }

  private static func validateSupportedReviewFacts(_ review: [String: Any]) -> Bool {
    guard boolean(review["fee_above_standard"]) != nil,
          boolean(review["change_index_unusual"]) != nil,
          validOpaqueZeroOutputs(review["opaque_zero_outputs"]) else { return false }
    let pools: Set<String> = ["transparent", "orchard", "ironwood"]
    for field in ["inputs", "outputs", "pool_balances", "required_signatures", "action_counts"] {
      guard let items = review[field] as? [[String: Any]],
            items.allSatisfy({ item in
              guard let pool = item["pool"] as? String else { return false }
              return pools.contains(pool)
            })
      else { return false }
    }
    guard validShieldedInputs(review["inputs"]),
          let outputs = review["outputs"] as? [[String: Any]] else { return false }
    return outputs.allSatisfy { output in
      let addressKind = output["address_kind"] as? String
      let receiverKind = output["receiver_kind"] as? String
      return (addressKind.map { ["unified", "transparent", "tex"].contains($0) } ?? true) &&
        (receiverKind.map { ["transparent", "orchard"].contains($0) } ?? true)
    }
  }

  /// Counts only; the native producer verifies the underlying zero actions.
  static func validOpaqueZeroOutputs(_ value: Any?) -> Bool {
    guard let outputs = value as? [[String: Any]], outputs.count <= 2 else { return false }
    var previousPool = -1
    for output in outputs {
      guard Set(output.keys) == ["pool", "count"],
            let pool = output["pool"] as? String,
            let index = ["orchard", "ironwood"].firstIndex(of: pool), index > previousPool,
            let count = unsigned(output["count"], maximum: Int(UInt32.max)), count > 0
      else { return false }
      previousPool = index
    }
    return true
  }

  /// Only native-verified public provenance crosses into review presentation.
  static func validShieldedInputs(_ value: Any?) -> Bool {
    guard let inputs = value as? [[String: Any]], inputs.count <= 128 else { return false }
    let fields: Set<String> = ["pool", "action_index", "value_zat", "nullifier",
      "randomized_key", "authorization", "address_source"]
    return inputs.allSatisfy { input in
      guard Set(input.keys) == fields,
            let pool = input["pool"] as? String, ["orchard", "ironwood"].contains(pool),
            let index = integer(input["action_index"]), (0...Int(UInt32.max)).contains(index),
            let amount = integer(input["value_zat"]), (0...2_100_000_000_000_000).contains(amount),
            let nullifier = input["nullifier"] as? String, IOSSharedSpendBinding.isDigest(nullifier),
            let randomizedKey = input["randomized_key"] as? String, IOSSharedSpendBinding.isDigest(randomizedKey),
            let authorization = input["authorization"] as? String,
            ["required", "preauthorized_dummy"].contains(authorization),
            let source = input["address_source"] as? String,
            ["standard", "one_time", "refund"].contains(source)
      else { return false }
      guard source == "standard" || pool == "ironwood" else { return false }
      return authorization != "preauthorized_dummy" || (amount == 0 && source == "standard")
    }
  }

}

/// Exact keyless request owner while a protected review is in flight. Success
/// transfers the Rust request to IOSSharedSpendCoordinator; failure cancels it.
final class IOSSharedSpendHandleOwner {
  private let lock = NSLock()
  private var token: VaultNativeToken
  private var transferred = false
  private var closed = false

  init(_ token: VaultNativeToken) { self.token = token }
  deinit { withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }

  func withToken<T>(_ body: (VaultNativeToken) -> T) -> T? {
    lock.lock(); guard !closed else { lock.unlock(); return nil }
    var copy = token; lock.unlock()
    defer { withUnsafeMutableBytes(of: &copy) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    return body(copy)
  }

  func transfer() -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard !closed, !transferred else { return false }
    transferred = true; return true
  }

  func close(cancel: (VaultNativeToken) -> UInt32) -> Bool {
    lock.lock()
    guard !closed else { lock.unlock(); return true }
    if transferred { closed = true; lock.unlock(); return true }
    var copy = token; lock.unlock()
    let released = [UInt32(0), 2, 5].contains(cancel(copy))
    withUnsafeMutableBytes(of: &copy) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    if released { lock.lock(); closed = true; lock.unlock() }
    return released
  }
}

/// Exact authorization lease held across the second fresh protected read.
final class IOSSharedSpendLeaseOwner {
  private let lock = NSLock()
  private var token: VaultNativeToken
  let profile: IOSSharedSpendBinding.Profile
  private var transferred = false
  private var closed = false
  init(taking token: inout VaultNativeToken, profile: IOSSharedSpendBinding.Profile) {
    self.token = token
    self.profile = profile
    withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
  }
  deinit { withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
  func withToken<T>(_ body: (VaultNativeToken) -> T) -> T? {
    lock.lock(); guard !closed else { lock.unlock(); return nil }
    var copy = token; lock.unlock()
    defer { withUnsafeMutableBytes(of: &copy) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    return body(copy)
  }
  func transfer() -> VaultNativeToken? {
    lock.lock(); defer { lock.unlock() }
    guard !closed, !transferred else { return nil }
    transferred = true
    return token
  }
  func close(abort: (VaultNativeToken) -> UInt32) -> Bool {
    lock.lock()
    guard !closed else { lock.unlock(); return true }
    if transferred { closed = true; lock.unlock(); return true }
    var copy = token; lock.unlock()
    let released = [UInt32(0), 5, 6].contains(abort(copy))
    withUnsafeMutableBytes(of: &copy) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    if released { lock.lock(); closed = true; lock.unlock() }
    return released
  }
  func rollback(_ body: (VaultNativeToken) -> VaultNativeRollbackResult) -> Bool {
    lock.lock()
    guard !closed, !transferred else { lock.unlock(); return false }
    var copy = token
    closed = true
    withUnsafeMutableBytes(of: &token) { IOSSharedSpendBinding.erase($0) }
    lock.unlock()
    defer { withUnsafeMutableBytes(of: &copy) { IOSSharedSpendBinding.erase($0) } }
    return body(copy).status == 0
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
    withUnsafeMutableBytes(of: &token) { IOSSharedSpendBinding.erase($0) }
  }

  deinit { close() }

  func withToken<T>(_ body: (VaultNativeToken) -> T) -> T? {
    lock.lock(); guard !closed else { lock.unlock(); return nil }
    var copy = token; lock.unlock()
    defer { withUnsafeMutableBytes(of: &copy) { IOSSharedSpendBinding.erase($0) } }
    return body(copy)
  }

  func close() {
    lock.lock()
    closed = true
    withUnsafeMutableBytes(of: &token) { IOSSharedSpendBinding.erase($0) }
    lock.unlock()
  }
  func rollback(_ body: (VaultNativeToken) -> VaultNativeRollbackResult) -> Bool {
    lock.lock()
    guard !closed else { lock.unlock(); return false }
    var copy = token
    closed = true
    withUnsafeMutableBytes(of: &token) { IOSSharedSpendBinding.erase($0) }
    lock.unlock()
    defer { withUnsafeMutableBytes(of: &copy) { IOSSharedSpendBinding.erase($0) } }
    return body(copy).status == 0
  }
}

final class IOSSharedSpendReviewBuffer {
  private let lock = NSLock()
  private var allocation: VaultMobileBuffer
  let status: UInt32
  init(_ result: VaultSpendReviewResult) { status = result.status; allocation = result.review_json }
  init(_ result: VaultIndependentBatchReviewResult) {
    status = result.status
    allocation = result.review_json
  }
  deinit { close() }
  func close() {
    lock.lock(); let owned = allocation; allocation = VaultMobileBuffer(data: nil, len: 0); lock.unlock()
    vault_mobile_free(owned)
  }
  func withBytes<T>(_ body: (UnsafeBufferPointer<UInt8>) -> T) -> T? {
    lock.lock(); defer { lock.unlock() }
    guard status == 0, let data = allocation.data, allocation.len > 0,
          allocation.len <= IOSSharedSpendReview.maximumBytes else { return nil }
    return body(UnsafeBufferPointer(start: data, count: allocation.len))
  }
}

/// A Rust-owned allocation that must be freed once. The canonical response is
/// only borrowed by the native renderer and never materialized as Swift Data.
final class IOSSharedSpendCanonicalResponse {
  private let lock = NSLock()
  private var allocation: VaultMobileBuffer
  let status: UInt32
  private let maximumBytes: Int

  init(_ result: VaultNativeFinishResult, maximumBytes: Int = 64 * 1024) {
    status = result.status
    allocation = result.response
    self.maximumBytes = maximumBytes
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
          allocation.len <= maximumBytes else { return nil }
    return body(UnsafeBufferPointer(start: data, count: allocation.len))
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

/// Parsed and bounded response matrices. This deliberately drops the whole
/// JSON allocation before Flutter can request any individual frame.
final class IOSSharedSpendFrames {
  static let maximumDisplayBytes = 192 * 1024
  static let maximumFrames = 12
  static let maximumSide = 117
  private static let fields: Set<String> = [
    "ok", "kind", "protocolVersion", "requestId", "accountCommitment",
    "requestDigest", "reviewHash", "effectHash", "frames",
  ]

  private let frames: [IOSSharedSpendFrame]

  init?(bytes: UnsafeBufferPointer<UInt8>, binding: IOSSharedSpendBinding) {
    guard !bytes.isEmpty, bytes.count <= Self.maximumDisplayBytes,
          let object = try? JSONSerialization.jsonObject(with: Data(buffer: bytes)),
          let value = object as? [String: Any], Self.boolean(value["ok"]) == true,
          Self.integer(value["protocolVersion"]) == 1,
          let expected = binding.dictionary(),
          let rawFrames = value["frames"] as? [[String: Any]],
          !rawFrames.isEmpty, rawFrames.count <= Self.maximumFrames
    else { return nil }
    switch binding.profile {
    case .ordinary:
      guard Set(value.keys) == Self.fields, value["kind"] as? String == "signingResponse",
            value["requestId"] as? String == expected["requestId"],
            value["accountCommitment"] as? String == expected["accountCommitment"],
            value["requestDigest"] as? String == expected["requestDigest"],
            value["reviewHash"] as? String == expected["reviewHash"],
            value["effectHash"] as? String == expected["effectHash"] else { return nil }
    case .independentBatch:
      let batchFields: Set<String> = [
        "ok", "kind", "protocolVersion", "profile", "batchId", "accountCommitment",
        "batchDigest", "reviewHash", "itemCount", "frames",
      ]
      guard Set(value.keys) == batchFields,
            value["kind"] as? String == "independentBatchResponse",
            value["profile"] as? String == IOSSharedSpendBinding.Profile.independentBatch.rawValue,
            value["batchDigest"] as? String == expected["batchDigest"],
            value["reviewHash"] as? String == expected["reviewHash"],
            let context = binding.boundIndependentBatchContext(),
            value["batchId"] as? String == context.batchId,
            value["accountCommitment"] as? String == context.accountCommitment,
            Self.integer(value["itemCount"]) == context.itemCount
      else { return nil }
    }
    var parsed: [IOSSharedSpendFrame] = []
    for frame in rawFrames {
      guard let value = Self.frame(frame) else { return nil }
      parsed.append(value)
    }
    frames = parsed
  }

  var count: Int { frames.count }
  func close() { frames.forEach { $0.close() } }
  func frame(at index: Int) -> IOSSharedSpendFrame? {
    frames.indices.contains(index) ? frames[index] : nil
  }

  private static func boolean(_ value: Any?) -> Bool? {
    guard let value = value as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
    return value.boolValue
  }

  private static func integer(_ value: Any?) -> Int? {
    guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
    return value.intValue
  }

  private static func frame(_ source: [String: Any]) -> IOSSharedSpendFrame? {
    guard Set(source.keys) == ["size", "modules"],
          let size = Self.integer(source["size"]), (21...Self.maximumSide).contains(size),
          size % 4 == 1,
          let modules = source["modules"] as? String,
          modules.utf8.count == size * size,
          modules.utf8.allSatisfy({ $0 == 48 || $0 == 49 }) else { return nil }
    return IOSSharedSpendFrame(size: size, modules: Array(modules.utf8))
  }
}

enum IOSSigningRoundLimits {
  static let maximumFrames = 32
  static let maximumMembers = 40
}

/// Native lifecycle owner for one schema-2 transaction. Protected reads are
/// injected by IOSVaultCoordinator so this type cannot become a plaintext
/// custody getter.
final class IOSSharedSpendCoordinator {
  struct Adoption {
    let handle: String
    let lifetime: IOSQrLifetime
  }
  typealias Review = (VaultNativeToken, TimeInterval, IOSVaultStorageGate.Owner,
                      @escaping (Result<IOSSharedSpendReview, IOSVaultFailure>) -> Void) -> Void
  typealias Finish = (IOSSharedSpendBinding, TimeInterval, IOSVaultStorageGate.Owner,
                      @escaping (Result<(VaultNativeToken, IOSSharedSpendCanonicalResponse), IOSVaultFailure>) -> Void) -> Void
  typealias Render = (VaultNativeToken, IOSSharedSpendCanonicalResponse,
                      IOSSharedSpendBinding, TimeInterval, IOSVaultStorageGate.Owner,
                      @escaping (Result<IOSSharedSpendFrames, IOSVaultFailure>) -> Void) -> Void
  typealias CancelProtected = (@escaping (Result<Void, IOSVaultFailure>) -> Void) -> Void
  typealias InspectPhase = (VaultNativeToken) -> VaultSpendPhaseResult
  typealias InspectProfile = (VaultNativeToken) -> UInt32
  typealias Event = ([String: Any]) -> Void

  private enum Phase {
    case scanning, awaitingCameraStop, awaitingHidden, reviewing, authorizing, responded, retiring
  }
  private final class Operation {
    let id: String
    let handle: VaultNativeToken
    let handleHex: String
    let storageOwner: IOSVaultStorageGate.Owner
    var phase = Phase.scanning
    var lifetime: IOSQrLifetime
    var timer: DispatchWorkItem?
    var review: IOSSharedSpendReview?
    var frames: IOSSharedSpendFrames?
    var displayId: String?
    var responseLease: VaultNativeToken?
    var profile: IOSSharedSpendBinding.Profile?
    var reviewReadyEnvelope: [String: Any]?
    var reviewCompletion: ((Result<Void, IOSVaultFailure>) -> Void)?
    var finishCompletion: ((Result<[String: Any], IOSVaultFailure>) -> Void)?
    var cleanup: Result<Void, IOSVaultFailure>?
    var waiters: [(Result<Bool, IOSVaultFailure>) -> Void] = []
    init(id: String, handle: VaultNativeToken, handleHex: String,
         lifetime: IOSQrLifetime, storageOwner: IOSVaultStorageGate.Owner) {
      self.id = id; self.handle = handle; self.handleHex = handleHex
      self.lifetime = lifetime; self.storageOwner = storageOwner
    }
  }

  private let now: () -> TimeInterval
  private let inspectPhase: InspectPhase
  private let inspectProfile: InspectProfile
  private let foreground: () -> Bool
  private let reviewProtected: Review
  private let finishProtected: Finish
  private let render: Render
  private let cancelProtected: CancelProtected
  private let abortHandle: (VaultNativeToken) -> UInt32
  private let abortLease: (VaultNativeToken) -> UInt32
  private let abortBatchLease: (VaultNativeToken) -> UInt32
  private let clearCamera: (String) -> Void
  private let makeDisplayId: () -> String?
  private let concealDisplay: (String) -> Void
  private let endKeepAwake: (String) -> Void
  private let event: Event
  private var operation: Operation?
  private(set) var hasCleanupFault = false

  init(now: @escaping () -> TimeInterval = IOSMonotonicClock.now,
       inspectPhase: @escaping InspectPhase = vault_spend_phase,
       inspectProfile: @escaping InspectProfile = vault_request_profile,
       foreground: @escaping () -> Bool, review: @escaping Review,
       finish: @escaping Finish, render: @escaping Render,
       cancelProtected: @escaping CancelProtected = { $0(.success(())) },
       abortHandle: @escaping (VaultNativeToken) -> UInt32,
       abortLease: @escaping (VaultNativeToken) -> UInt32,
       abortBatchLease: @escaping (VaultNativeToken) -> UInt32,
       clearCamera: @escaping (String) -> Void,
       makeDisplayId: @escaping () -> String? = IOSSharedSpendCoordinator.randomDisplayId,
       concealDisplay: @escaping (String) -> Void = { _ in },
       endKeepAwake: @escaping (String) -> Void = { _ in },
       event: @escaping Event) {
    self.now = now; self.inspectPhase = inspectPhase; self.inspectProfile = inspectProfile
    self.foreground = foreground; reviewProtected = review
    finishProtected = finish; self.render = render; self.cancelProtected = cancelProtected
    self.abortHandle = abortHandle
    self.abortLease = abortLease
    self.abortBatchLease = abortBatchLease
    self.clearCamera = clearCamera
    self.makeDisplayId = makeDisplayId; self.concealDisplay = concealDisplay
    self.endKeepAwake = endKeepAwake
    self.event = event
  }

  var hasOwner: Bool { operation != nil }
  var currentId: String? { operation?.id }
  var requiresPrivacyCover: Bool { operation?.phase == .retiring || hasCleanupFault }

  #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
  struct E2EDiagnostics {
    let hasOwner: Bool
    let phase: String?
    let responseLeaseRetained: Bool
    let framesRetained: Bool
    let cleanupFault: Bool
  }

  /// Read-only state for the excluded Simulator fault lane. No production
  /// callback or Flutter transport consumes this snapshot.
  func e2eDiagnostics() -> E2EDiagnostics {
    precondition(Thread.isMainThread)
    let phase: String?
    switch operation?.phase {
    case .scanning?: phase = "scanning"
    case .awaitingCameraStop?: phase = "awaitingCameraStop"
    case .awaitingHidden?: phase = "awaitingHidden"
    case .reviewing?: phase = "reviewing"
    case .authorizing?: phase = "authorizing"
    case .responded?: phase = "responded"
    case .retiring?: phase = "retiring"
    case nil: phase = nil
    }
    return E2EDiagnostics(
      hasOwner: operation != nil,
      phase: phase,
      responseLeaseRetained: operation?.responseLease != nil,
      framesRetained: operation?.frames != nil,
      cleanupFault: hasCleanupFault)
  }
  #endif

  func adopt(id: String, begin: VaultSpendScanResult,
             storageOwner: IOSVaultStorageGate.Owner) -> Result<Adoption, IOSVaultFailure> {
    precondition(Thread.isMainThread)
    let nonzero = withUnsafeBytes(of: begin.handle) { $0.contains { $0 != 0 } }
    if begin.status == 9 {
      hasCleanupFault = true; storageOwner.block()
      if nonzero { _ = abortHandle(begin.handle) }
      storageOwner.close(); return .failure(.storage)
    }
    guard begin.status == 0, nonzero else {
      storageOwner.close()
      return .failure(begin.status == 4 ? .busy : begin.status == 7 ? .unavailable : .native)
    }
    guard operation == nil, !hasCleanupFault, foreground() else {
      let released = [UInt32(0), 2, 5].contains(abortHandle(begin.handle))
      if !released { hasCleanupFault = true; storageOwner.block() }
      storageOwner.close()
      return .failure(operation == nil ? .inactive : .busy)
    }
    let handle = IOSSharedSpendBinding.hex(begin.handle)
    guard let lifetime = try? phase(begin.handle, expected: 1).get() else {
      let released = [UInt32(0), 2, 5].contains(abortHandle(begin.handle))
      if !released { hasCleanupFault = true; storageOwner.block() }
      storageOwner.close()
      return .failure(.native)
    }
    let current = Operation(id: id, handle: begin.handle, handleHex: handle,
                            lifetime: lifetime, storageOwner: storageOwner)
    operation = current
    schedule(current)
    return .success(Adoption(handle: handle, lifetime: lifetime))
  }

  func adoptUnified(
    id: String,
    result: VaultSpendScanResult,
    originalLifetime: IOSQrLifetime,
    storageOwner: IOSVaultStorageGate.Owner,
    stopped: IOSUnifiedCaptureStop?,
    registerCamera: (String) -> Bool,
    cameraStoppedNative: (VaultNativeToken) -> UInt32
  ) -> Result<(session: [String: Any], requestState: String), IOSVaultFailure> {
    precondition(Thread.isMainThread)
    let zeroHandle = IOSSharedSpendBinding.hex(result.handle) == String(repeating: "0", count: 64)
    if let failure = IOSVaultFailure.requestRefusal(result.status) {
      let canonical = zeroHandle && result.unique_fragments == 0 && result.expected_fragments == 0

      return .failure(canonical ? failure : .native)
    }
    let nonzero = !zeroHandle
    let isProgress = result.status == 4
    let isReady = result.status == 0
    guard nonzero, isProgress || isReady,
          (1...256).contains(result.unique_fragments),
          (1...128).contains(result.expected_fragments) else {
      if result.status == 9 { hasCleanupFault = true; storageOwner.block() }
      return .failure(hasCleanupFault ? .storage : (result.status == 5 ? .expired : .native))
    }
    let observed: IOSQrLifetime
    switch phase(result.handle, expected: isProgress ? 1 : 2) {
    case .success(let value): observed = value
    case .failure(let failure): return .failure(failure)
    }
    guard let lifetime = originalLifetime.tightened(with: observed),
          let channelLifetime = lifetime.channelValue(now: now()) else {
      return .failure(.expired)
    }
    let handle = IOSSharedSpendBinding.hex(result.handle)
    guard operation == nil, foreground(), !hasCleanupFault, storageOwner.isCurrent,
          IOSSharedSpendBinding.isDigest(handle), handle != stopped?.handle else {
      return .failure(hasCleanupFault ? .storage : (operation == nil ? .inactive : .busy))
    }
    let current = Operation(
      id: id, handle: result.handle, handleHex: handle,
      lifetime: lifetime, storageOwner: storageOwner
    )
    if isReady {
      switch inspectProfile(result.handle) {
      case 1: current.profile = .ordinary
      case 4: current.profile = .independentBatch
      default: return .failure(.native)
      }
      current.phase = .awaitingCameraStop
    }
    operation = current
    let requestState: String
    if isProgress {
      if let stopped {
        guard stopped.claim(selectedHandle: handle), registerCamera(handle) else {
          retire(current, .native)
          return .failure(hasCleanupFault ? .storage : .native)
        }
      }
      requestState = "scanning"
    } else {
      guard let stopped else {
        retire(current, .native)
        return .failure(hasCleanupFault ? .storage : .native)
      }
      let nativeStatus = cameraStoppedNative(result.handle)
      guard cameraStopped(
        handle: handle, nativeStatus: nativeStatus,
        completeCamera: { stopped.claim(selectedHandle: handle) }, emitEvent: false
      ) else { return .failure(hasCleanupFault ? .storage : .native) }
      requestState = "scanReady"
    }
    schedule(current)
    return .success((
      session: [
        "version": 1, "id": id, "handle": handle, "phase": "scanning",
        "lifetime": channelLifetime, "signingRound": false,
      ],
      requestState: requestState
    ))
  }

  func ownsHandle(_ handle: String) -> Bool { operation?.handleHex == handle }
  func owns(id: String, handle: String) -> Bool {
    operation?.id == id && operation?.handleHex == handle
  }
  func ownsResponse(id: String, displayId: String) -> Bool {
    operation?.id == id && operation?.displayId == displayId
  }
  func id(for handle: String) -> String? {
    operation?.handleHex == handle ? operation?.id : nil
  }
  func storageOwner(for handle: String) -> IOSVaultStorageGate.Owner? {
    guard let current = operation, current.handleHex == handle,
          current.phase != .retiring, current.storageOwner.isCurrent else { return nil }
    return current.storageOwner
  }
  func allowsCamera(_ handle: String) -> Bool {
    guard let current = operation, current.handleHex == handle, current.phase == .scanning,
          foreground(), current.storageOwner.isCurrent,
          (try? phase(current.handle, expected: 1).get()) != nil else { return false }
    return true
  }

  @discardableResult
  func rejectResourceLimit(handle: String) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, current.handleHex == handle, current.phase == .scanning,
          foreground(), current.storageOwner.isCurrent,
          (try? phase(current.handle, expected: 1).get()) != nil else { return false }
    retire(current, .resourceLimit)
    return true
  }

  func acceptFrame(_ result: VaultSpendScanResult, handle: String) -> [String: Any]? {
    precondition(Thread.isMainThread)
    guard let current = operation, current.handleHex == handle, current.phase == .scanning else { return nil }
    guard foreground(), current.storageOwner.isCurrent else {
      retire(current, current.storageOwner.isCurrent ? .cancelled : .storage); return nil
    }
    if result.status == 9 {
      hasCleanupFault = true; current.storageOwner.block()
      retire(current, .storage); return nil
    }
    if let failure = IOSVaultFailure.requestRefusal(result.status) {
      let zeroHandle = IOSSharedSpendBinding.hex(result.handle) == String(repeating: "0", count: 64)
      let canonical = zeroHandle && result.unique_fragments == 0 && result.expected_fragments == 0
      retire(current, canonical ? failure : .native)
      return nil
    }
    switch result.status {
    case 4:
      guard IOSSharedSpendBinding.hex(result.handle) == handle else { retire(current, .native); return nil }
      let lifetime: IOSQrLifetime
      switch phase(current.handle, expected: 1) {
      case .success(let value): lifetime = value
      case .failure(let failure): retire(current, failure); return nil
      }
      guard let tightened = current.lifetime.tightened(with: lifetime) else {
        retire(current, .native); return nil
      }
      current.lifetime = tightened
      schedule(current)
      guard let channelLifetime = tightened.channelValue(now: now()) else {
        retire(current, .expired); return nil
      }
      let progress: [String: Any] = [
        "uniqueFragments": result.unique_fragments,
        "expectedFragments": result.expected_fragments,
        "lifetime": channelLifetime,
      ]
      event(envelope(current, phase: "scanProgress", result: progress))
      return ["ok": true, "handle": handle, "status": "incomplete"]
        .merging(progress) { current, _ in current }
    case 0:
      guard IOSSharedSpendBinding.hex(result.handle) == handle else { retire(current, .native); return nil }
      switch inspectProfile(result.handle) {
      case 1: current.profile = .ordinary
      case 4: current.profile = .independentBatch
      default: retire(current, .native); return nil
      }
      let lifetime: IOSQrLifetime
      switch phase(current.handle, expected: 2) {
      case .success(let value): lifetime = value
      case .failure(let failure): retire(current, failure); return nil
      }
      current.phase = .awaitingCameraStop
      current.lifetime = lifetime
      schedule(current)
      return ["ok": true, "handle": handle, "status": "sharedSpendAccepted"]
    default:
      retire(current, result.status == 5 ? .expired : .native)
      return nil
    }
  }

  /// Must be called by the platform view only after stopRunning has returned.
  func cameraStopped(handle: String, nativeStatus: UInt32,
                     completeCamera: () -> Bool, emitEvent: Bool = true) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, current.handleHex == handle,
          current.phase == .awaitingCameraStop, nativeStatus == 0,
          completeCamera(), foreground(), current.storageOwner.isCurrent else {
      if let current = operation, current.handleHex == handle { retire(current, .native) }
      return false
    }
    let lifetime: IOSQrLifetime
    switch phase(current.handle, expected: 3) {
    case .success(let value): lifetime = value
    case .failure(let failure): retire(current, failure); return false
    }
    current.phase = .awaitingHidden
    current.lifetime = lifetime
    schedule(current)
    guard let channelLifetime = lifetime.channelValue(now: now()) else {
      retire(current, .expired); return false
    }
    if emitEvent {
      event(envelope(
        current, phase: "scanReady", result: ["handle": handle, "lifetime": channelLifetime]
      ))
    }
    return true
  }

  func acknowledgeHidden(
    id: String, emitEvent: Bool = true,
    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id else { completion(.failure(.cancelled)); return }
    guard current.phase == .awaitingHidden else { completion(.failure(.busy)); return }
    guard foreground(), current.storageOwner.isCurrent else {
      let failure: IOSVaultFailure = current.storageOwner.isCurrent ? .cancelled : .storage
      retire(current, failure); completion(.failure(failure)); return
    }
    let lifetime: IOSQrLifetime
    switch phase(current.handle, expected: 3) {
    case .success(let value): lifetime = value
    case .failure(let failure):
      retire(current, failure); completion(.failure(failure)); return
    }
    guard let tightened = current.lifetime.tightened(with: lifetime),
          let actionDeadline = tightened.protectedActionDeadline(now: now()) else {
      retire(current, .expired); completion(.failure(.expired)); return
    }
    current.lifetime = tightened
    current.phase = .reviewing
    current.timer?.cancel()
    current.reviewCompletion = completion
    reviewProtected(current.handle, actionDeadline, current.storageOwner) { result in
      guard self.operation === current, current.phase == .reviewing else {
        if case .success(let review) = result { review.close() }
        return
      }
      switch result {
      case .failure(.authenticationCancelled):
        current.phase = .reviewing
        current.finishCompletion = nil
        self.schedule(current)
        completion(.failure(.authenticationCancelled))
      case .failure(let failure): self.retire(current, failure)
      case .success(let review):
        guard review.binding.handleHex() == current.handleHex,
              review.binding.profile == current.profile,
              let payload = review.channelResult() else {
          self.retire(current, .native); return
        }
        let lifetime: IOSQrLifetime
        switch self.phase(current.handle, expected: 5) {
        case .success(let value): lifetime = value
        case .failure(let failure):
          self.retire(current, failure); return
        }
        current.review = review
        current.lifetime = lifetime
        self.schedule(current)
        guard let channelLifetime = lifetime.channelValue(now: self.now()) else {
          self.retire(current, .expired); return
        }
        var result = payload; result["lifetime"] = channelLifetime
        let ready = self.envelope(current, phase: "review", result: result)
        current.reviewReadyEnvelope = ready
        if emitEvent { self.event(ready) }
        let callback = current.reviewCompletion
        current.reviewCompletion = nil
        callback?(.success(()))
      }
    }
  }

  func reviewReadyReply(id: String) -> Result<[String: Any], IOSVaultFailure> {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id, current.phase == .reviewing,
          current.review != nil, let ready = current.reviewReadyEnvelope,
          foreground(), current.storageOwner.isCurrent else {
      return .failure(operation == nil ? .cancelled : .native)
    }
    let observed: IOSQrLifetime
    switch phase(current.handle, expected: 5) {
    case .failure(let failure):
      retire(current, failure)
      return .failure(failure)
    case .success(let value): observed = value
    }
    guard let tightened = current.lifetime.tightened(with: observed) else {
      retire(current, .native)
      return .failure(.native)
    }
    if let failure = tightened.failure(now: now()) {
      retire(current, failure)
      return .failure(failure)
    }
    return .success(ready)
  }

  func finish(id: String, binding source: Any?,
              completion: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id, current.phase == .reviewing,
          let review = current.review, review.binding.matches(source) else {
      completion(.failure(operation == nil ? .cancelled : .native)); return
    }
    guard foreground(), current.storageOwner.isCurrent else {
      let failure: IOSVaultFailure = current.storageOwner.isCurrent ? .cancelled : .storage
      retire(current, failure); completion(.failure(failure)); return
    }
    switch phase(current.handle, expected: 5) {
    case .failure(let failure): retire(current, failure); completion(.failure(failure)); return
    case .success(let observed):
      guard let tightened = current.lifetime.tightened(with: observed) else {
        retire(current, .native); completion(.failure(.native)); return
      }
      current.lifetime = tightened
    }
    guard let actionDeadline = current.lifetime.protectedActionDeadline(now: now()) else {
      retire(current, .expired); completion(.failure(.expired)); return
    }
    current.phase = .authorizing
    current.timer?.cancel()
    current.finishCompletion = completion
    finishProtected(review.binding, actionDeadline, current.storageOwner) { result in
      let deliveryAccepted = self.operation === current && current.phase == .authorizing
      #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
      let deliverySucceeded: Bool
      if case .success = result { deliverySucceeded = true }
      else { deliverySucceeded = false }
      IOSSigningFaultE2E.observeFinishDelivery(
        id: current.id, accepted: deliveryAccepted, succeeded: deliverySucceeded)
      #endif
      guard deliveryAccepted else {
        if case .success(let (lease, response)) = result {
          response.close()
          if ![UInt32(0), 5, 6].contains(self.abort(lease, profile: review.binding.profile)) {
            self.hasCleanupFault = true; current.storageOwner.block()
          }
        }
        return
      }
      switch result {
      case .failure(let failure):
        guard failure.isSigningAuthenticationOutcome else {
          self.retire(current, failure); return
        }
        let observed: IOSQrLifetime
        switch self.phase(current.handle, expected: 5) {
        case .failure(let phaseFailure):
          self.retire(current, phaseFailure); return
        case .success(let value): observed = value
        }
        guard let lifetime = current.lifetime.tightened(with: observed) else {
          self.retire(current, .native); return
        }
        if let lifetimeFailure = lifetime.failure(now: self.now()) {
          self.retire(current, lifetimeFailure); return
        }
        current.phase = .reviewing
        current.lifetime = lifetime
        self.schedule(current)
        let callback = current.finishCompletion
        current.finishCompletion = nil
        callback?(.failure(failure))
      case .success(let (lease, response)):
        let lifetime: IOSQrLifetime
        switch self.phase(lease, expected: 8) {
        case .success(let value): lifetime = value
        case .failure(let failure):
          #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
          IOSSigningFaultE2E.observeFinishPhaseRejection(
            id: current.id, code: self.sharedErrorCode(failure))
          #endif
          response.close(); self.retire(current, failure); return
        }
        current.responseLease = lease
        current.lifetime = lifetime
        guard let renderDeadline = lifetime.protectedActionDeadline(now: self.now()) else {
          response.close(); self.retire(current, .expired); return
        }
        self.render(lease, response, review.binding, renderDeadline, current.storageOwner) { rendered in
          response.close()
          guard self.operation === current, current.phase == .authorizing else {
            if case .success(let frames) = rendered { frames.close() }
            return
          }
          switch rendered {
          case .failure(let failure): self.retire(current, failure)
          case .success(let frames):
            let observed: IOSQrLifetime
            switch self.phase(lease, expected: 8) {
            case .success(let value): observed = value
            case .failure(let failure):
              frames.close(); self.retire(current, failure); return
            }
            guard let lifetime = current.lifetime.tightened(with: observed),
                  let channelLifetime = lifetime.channelValue(now: self.now()) else {
              frames.close(); self.retire(current, .expired); return
            }
            guard let displayId = self.makeDisplayId(), IOSSharedSpendBinding.isDigest(displayId) else {
              frames.close(); self.retire(current, .native); return
            }
            current.frames = frames
            current.displayId = displayId
            current.phase = .responded
            current.lifetime = lifetime
            self.schedule(current)
            let callback = current.finishCompletion
            current.finishCompletion = nil
            callback?(.success([
              "version": 1, "id": current.id, "phase": "response",
              "displayId": displayId, "frameCount": frames.count,
              "lifetime": channelLifetime,
            ]))
          }
        }
      }
    }
  }

  func frame(id: String, displayId: String, index: Int) -> Result<[String: Any], IOSVaultFailure> {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id, current.displayId == displayId,
          current.phase == .responded,
          let frames = current.frames, let frame = frames.frame(at: index), let modules = frame.string(),
          foreground(), current.storageOwner.isCurrent
    else { return .failure(operation == nil ? .cancelled : .native) }
    if case .failure(let failure) = phase(current.responseLease ?? current.handle, expected: 8) {
      retire(current, failure)
      return .failure(failure)
    }
    return .success([
      "version": 1, "id": id, "displayId": displayId,
      "index": index, "count": frames.count,
      "size": frame.size, "modules": modules,
    ])
  }

  func concealResponse(id: String, displayId: String) -> Result<[String: Any], IOSVaultFailure> {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id else {
      return .success(["version": 1, "id": id, "status": "absent"])
    }
    guard current.phase == .responded, current.displayId == displayId else {
      return .failure(.cancelled)
    }
    concealDisplay(displayId)
    current.displayId = nil
    return .success(["version": 1, "id": id, "status": "hidden"])
  }

  func redisplayResponse(
    id: String,
    completion: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id, current.phase == .responded,
          current.displayId == nil, let frames = current.frames,
          foreground(), current.storageOwner.isCurrent else {
      completion(.failure(operation == nil ? .cancelled : .busy)); return
    }
    let observed: IOSQrLifetime
    switch phase(current.responseLease ?? current.handle, expected: 8) {
    case .failure(let failure):
      retire(current, failure); completion(.failure(failure)); return
    case .success(let value): observed = value
    }
    guard let lifetime = current.lifetime.tightened(with: observed),
          let channelLifetime = lifetime.channelValue(now: now()) else {
      retire(current, .expired); completion(.failure(.expired)); return
    }
    guard let displayId = makeDisplayId(), IOSSharedSpendBinding.isDigest(displayId) else {
      retire(current, .native); completion(.failure(.native)); return
    }
    current.displayId = displayId
    current.lifetime = lifetime
    schedule(current)
    completion(.success([
      "version": 1, "id": id, "phase": "response",
      "displayId": displayId, "frameCount": frames.count,
      "lifetime": channelLifetime,
    ]))
  }

  @discardableResult
  func cancel(id: String) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id else { return false }
    retire(current, .cancelled); return true
  }

  @discardableResult
  func acknowledgeConcealed(id: String, displayId: String?,
                            completion: @escaping (Result<Bool, IOSVaultFailure>) -> Void) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id else {
      completion(hasCleanupFault ? .failure(.storage) : .success(false)); return false
    }
    guard current.displayId == displayId else {
      completion(.failure(.cancelled)); return false
    }
    current.waiters.append(completion)
    if current.phase == .retiring { finishRetirement(current) }
    else { retire(current, .cancelled) }
    return true
  }

  func terminate(
    id: String,
    completion: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    let displayId = operation?.id == id ? operation?.displayId : nil
    _ = acknowledgeConcealed(id: id, displayId: displayId) { result in
      completion(result.map { closed in
        ["version": 1, "id": id, "status": closed ? "closed" : "absent"]
      })
    }
  }

  func interrupt() {
    precondition(Thread.isMainThread)
    if let current = operation {
      let token = current.responseLease ?? current.handle
      retire(current, inspectPhase(token).status == 5 ? .expired : .cancelled)
    }
  }

  private func envelope(_ current: Operation, phase: String, result: [String: Any]) -> [String: Any] {
    ["version": 1, "kind": "sharedSpend", "id": current.id, "phase": phase, "result": result]
  }

  private func phase(_ token: VaultNativeToken, expected: UInt32) -> Result<IOSQrLifetime, IOSVaultFailure> {
    let snapshot = inspectPhase(token)
    guard snapshot.status == 0 else {
      return .failure(snapshot.status == 9 ? .storage : snapshot.status == 5 ? .expired : .native)
    }
    guard snapshot.phase == expected,
          let lifetime = IOSQrLifetime.capture(
            kind: snapshot.lifetime_kind, remainingMs: snapshot.remaining_ms, now: now())
    else { return .failure(.native) }
    return .success(lifetime)
  }

  static func randomDisplayId() -> String? {
    var bytes = [UInt8](repeating: 0, count: 32)
    let status = bytes.withUnsafeMutableBytes {
      SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!)
    }
    guard status == errSecSuccess else { return nil }
    return IOSSharedSpendBinding.hex(bytes)
  }

  private func schedule(_ current: Operation) {
    current.timer?.cancel()
    current.timer = nil
    guard case .timed(let deadline) = current.lifetime else { return }
    let remaining = deadline - now()
    guard remaining > 0 else { retire(current, .expired); return }
    let timer = DispatchWorkItem { [weak self, weak current] in
      guard let self, let current, self.operation === current else { return }
      self.retire(current, .expired)
    }
    current.timer = timer
    DispatchQueue.main.asyncAfter(deadline: .now() + remaining + 0.001, execute: timer)
  }

  private func retire(_ current: Operation, _ failure: IOSVaultFailure) {
    guard operation === current, current.phase != .retiring else { return }
    if failure == .storage { hasCleanupFault = true; current.storageOwner.block() }
    current.phase = .retiring
    current.timer?.cancel()
    let reviewCompletion = current.reviewCompletion
    current.reviewCompletion = nil
    let finishCompletion = current.finishCompletion
    current.finishCompletion = nil
    clearCamera(current.handleHex)
    if let displayId = current.displayId { concealDisplay(displayId) }
    if failure == .cancelled {
      event(envelope(current, phase: "revoked", result: [:]))
    } else {
      event(envelope(current, phase: "error", result: ["code": sharedErrorCode(failure)]))
    }
    cancelProtected { protectedCleanup in
      guard self.operation === current, current.phase == .retiring else { return }
      let status: UInt32
      let hadLease = current.responseLease != nil
      if let lease = current.responseLease, let profile = current.profile {
        status = self.abort(lease, profile: profile)
      } else if hadLease { status = 9 }
      else { status = self.abortHandle(current.handle) }
      let released = hadLease
        ? [UInt32(0), 5, 6].contains(status)
        : [UInt32(0), 2, 5].contains(status)
      if !released || (try? protectedCleanup.get()) == nil {
        self.hasCleanupFault = true; current.storageOwner.block()
      }
      current.review = nil; current.frames = nil; current.responseLease = nil
      current.cleanup = self.hasCleanupFault ? .failure(.storage) : .success(())
      self.finishRetirement(current)
    }
    reviewCompletion?(.failure(failure))
    finishCompletion?(.failure(failure))
  }

  private func abort(_ lease: VaultNativeToken,
                     profile: IOSSharedSpendBinding.Profile) -> UInt32 {
    profile.usesGenericNativeLifetime ? abortBatchLease(lease) : abortLease(lease)
  }

  private func sharedErrorCode(_ failure: IOSVaultFailure) -> String {
    switch failure {
    case .inactive: return "inactive"
    case .busy: return "busy"
    case .cancelled: return "cancelled"
    case .expired: return "expired"
    case .denied: return "denied"
    case .authenticationRequired: return "authentication_required"
    case .authenticationCancelled: return "authentication_cancelled"
    case .authenticationFailed: return "authentication_failed"
    case .authenticationLocked: return "authentication_locked"
    case .authenticationTimeout: return "authentication_timeout"
    case .authenticationUnavailable: return "authentication_unavailable"
    case .unavailable: return "unavailable"
    case .alreadyExists: return "already_exists"
    case .missing: return "missing"
    case .corrupt: return "corrupt"
    case .storage: return "storage"
    case .native, .passphraseMismatch: return "native"
    case .invalidInput: return "invalid_input"
    case .bindingMismatch: return "binding_mismatch"
    case .backupMismatch: return "backup_mismatch"
    case .backupExhausted: return "backup_exhausted"
    case .recoveryInterrupted: return "recovery_interrupted"
    case .phraseInterrupted: return "phrase_interrupted"
    case .screenCaptureActive: return "screen_capture_active"
    case .recoveryScreenshotExposure: return "recovery_screenshot_exposure"
    case .signingFailed: return "signing_failed"
    case .resourceLimit: return "resource_limit"
    case .unsupportedAddress: return "unsupported_address"
    case .unsupportedRequest: return "unsupported_request"
    case .unsupportedVersion: return "unsupported_version"
    case .roundContinuationUnavailable: return "round_continuation_unavailable"
    case .consensusBranchExpiry: return "consensus_branch_expiry"
    case .oneTimeAddressVerificationDisabled: return "one_time_address_verification_disabled"
    case .custodyMissing: return "custody_missing"
    case .custodyCorrupt: return "custody_corrupt"
    case .networkMismatch: return "network_mismatch"
    }
  }

  private func finishRetirement(_ current: Operation) {
    guard operation === current, let cleanup = current.cleanup, !current.waiters.isEmpty else { return }
    operation = nil
    endKeepAwake(current.id)
    current.storageOwner.close()
    let waiters = current.waiters; current.waiters.removeAll()
    waiters.forEach { waiter in
      switch cleanup {
      case .success: waiter(.success(true))
      case .failure(let failure): waiter(.failure(failure))
      }
    }
  }
}

/// Bounded Rust allocation for the public signing-round review projection.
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
  private static let maximumCanonicalResponseBytes = 70 * 1024
  private static let fields: Set<String> = [
    "schema_version", "profile", "purpose", "operation_id", "manifest_digest",
    "round_index", "roundCount", "first_ordinal", "end_ordinal", "expected_prefix_digest",
    "projected_prefix_digest", "final_round", "review_binding", "projected_response_geometry", "content",
  ]


  let review: [String: Any]
  private(set) var binding: [UInt8]
  let finalRound: Bool
  let operationId: String
  let roundIndex: Int

  init?(bytes: UnsafeBufferPointer<UInt8>, binding: [UInt8]) {
    guard binding.count == 32, !bytes.isEmpty, bytes.count <= 256 * 1024,
          Self.hasOnlyIntegerNumberTokens(bytes),
          let object = try? JSONSerialization.jsonObject(with: Data(buffer: bytes)),
          let review = object as? [String: Any], Set(review.keys) == Self.fields,
          Self.integer(review["schema_version"]) == 2,
          review["profile"] as? String == "signing_round_v1",
          Self.digest(review["operation_id"]), Self.digest(review["manifest_digest"]),
          Self.digest(review["projected_prefix_digest"]),
          Self.digest(review["review_binding"]),
          review["review_binding"] as? String == IOSSharedSpendBinding.hex(binding),
          let round = Self.uint(review["round_index"], maximum: 0xffff_ffff),
          let roundCount = Self.uint(review["roundCount"], maximum: 0xffff_ffff), roundCount > 0, round < roundCount,
          let first = Self.uint(review["first_ordinal"], maximum: 0xffff_ffff),
          let end = Self.uint(review["end_ordinal"], maximum: 0xffff_ffff),
          end > first, end - first <= IOSSigningRoundLimits.maximumMembers,
          Self.optionalDigest(review["expected_prefix_digest"], required: round > 0),
          Self.boolean(review["final_round"]) == (round + 1 == roundCount),
          let geometry = review["projected_response_geometry"] as? [String: Any],
          Set(geometry.keys) == ["canonical_bytes", "fragment_count", "max_qr_side", "qr_payload_bytes"],
          Self.uint(geometry["canonical_bytes"], maximum: Self.maximumCanonicalResponseBytes)
            .map({ $0 > 0 }) == true,
          Self.integer(geometry["fragment_count"]).map({ $0 > 0 && $0 <= IOSSigningRoundLimits.maximumFrames }) == true,
          geometry["max_qr_side"] is NSNull, geometry["qr_payload_bytes"] is NSNull,
          let purpose = review["purpose"] as? String,
          let content = review["content"] as? [String: Any],
          Self.validContent(content, purpose: purpose, first: first, end: end)
    else { return nil }
    self.review = review
    self.binding = binding
    self.finalRound = Self.boolean(review["final_round"])!
    self.operationId = review["operation_id"] as! String
    self.roundIndex = round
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

  var bindingHex: String { IOSSharedSpendBinding.hex(binding) }

  func close() {
    binding.withUnsafeMutableBytes { IOSSharedSpendBinding.erase($0) }
    binding.removeAll(keepingCapacity: false)
  }

  private static func digest(_ value: Any?) -> Bool {
    guard let value = value as? String else { return false }
    return IOSSharedSpendBinding.isDigest(value)
  }

  private static func optionalDigest(_ value: Any?, required: Bool) -> Bool {
    if value is NSNull { return !required }
    return required && digest(value)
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

  private static func uint(_ value: Any?, maximum: Int = 2_100_000_000_000_000) -> Int? {
    guard let value = integer(value), value >= 0, value <= maximum else { return nil }; return value
  }

  private static func validContent(_ content: [String: Any], purpose: String, first: Int, end: Int) -> Bool {
    let memberFields: Set<String> = purpose == "payment"
      ? ["global_ordinal", "change_index_unusual", "review"]
      : ["global_ordinal", "review"]
    guard let members = content["members"] as? [[String: Any]], members.count == end - first,
          members.enumerated().allSatisfy({ index, member in
            Set(member.keys) == memberFields && integer(member["global_ordinal"]) == first + index &&
              member["review"] is [String: Any] &&
              (purpose != "payment" || boolean(member["change_index_unusual"]) != nil)
          }) else { return false }
    switch purpose {
    case "payment":
      guard Set(content.keys) == ["fee_zat", "fee_above_standard", "change_index_unusual", "total_leaving_zat", "pools", "verified_intermediates", "members"],
            uint(content["fee_zat"]) != nil, uint(content["total_leaving_zat"]) != nil,
            Self.boolean(content["change_index_unusual"]) != nil,
            let feeAboveStandard = Self.boolean(content["fee_above_standard"]),
            feeAboveStandard == members.contains(where: { envelope in
              guard let member = envelope["review"] as? [String: Any] else { return false }
              return Self.boolean(member["fee_above_standard"]) == true
            }),
            let pools = content["pools"] as? [[String: Any]], (1...3).contains(pools.count), pools.allSatisfy(validPool),
            members.allSatisfy({ envelope in
              guard let member = envelope["review"] as? [String: Any],
                    Self.integer(member["schema_version"]) == 3,
                    Self.boolean(member["fee_above_standard"]) != nil,
                    Self.boolean(member["change_index_unusual"]) != nil,
                    IOSSharedSpendReview.validOpaqueZeroOutputs(member["opaque_zero_outputs"]) else { return false }
              return IOSSharedSpendReview.validShieldedInputs(member["inputs"])
            }),
            let intermediates = content["verified_intermediates"] as? [[String: Any]], intermediates.count <= 64, intermediates.allSatisfy(validIntermediate)
      else { return false }; return true
    case "voting_delegation": return validVotingContent(content, members: members)
    default: return false
    }
  }

  private static func validVotingContent(_ content: [String: Any], members: [[String: Any]]) -> Bool {
    let fields: Set<String> = ["round_id", "round_name", "snapshot_height", "hotkey_address", "hotkey_receiver", "raw_amount_zat", "delegated_amount_zat", "ballot_count", "members"]
    guard Set(content.keys) == fields, digest(content["round_id"]),
          let title = content["round_name"] as? String, (1...384).contains(title.utf8.count),
          !title.unicodeScalars.contains(where: { scalar in
            let c = scalar.value; return [0, 10, 11, 12, 13, 0x85, 0x61c, 0x200e, 0x200f, 0x2028, 0x2029].contains(c) || (0x202a...0x202e).contains(c) || (0x2066...0x2069).contains(c)
          }), uint(content["snapshot_height"], maximum: 0xffff_ffff) != nil,
          let address = content["hotkey_address"] as? String, !address.isEmpty, address.utf8.count <= 128,
          let receiver = content["hotkey_receiver"] as? String, receiver.count == 86, receiver.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
          let raw = uint(content["raw_amount_zat"]), let delegated = uint(content["delegated_amount_zat"]), let ballots = uint(content["ballot_count"], maximum: 168_000_000), ballots > 0,
          delegated == ballots * 12_500_000 else { return false }
    let memberFields: Set<String> = ["schema_version", "request_id", "request_digest", "review_hash", "network", "account_commitment", "consensus_branch_id", "round_id", "round_name", "snapshot_height", "raw_amount_zat", "delegated_amount_zat", "ballot_count", "hotkey_address", "hotkey_receiver", "effect_hash", "shielded_sighash", "context_digest", "required_signatures"]
    var rawSum = 0; var delegatedSum = 0; var ballotSum = 0
    var account: String?; var branch: Int?
    for envelope in members {
      guard let member = envelope["review"] as? [String: Any], Set(member.keys) == memberFields,
            integer(member["schema_version"]) == 2, member["network"] as? String == IOSVaultNetwork.selected.label,
            ["request_id", "request_digest", "review_hash", "account_commitment", "round_id", "effect_hash", "shielded_sighash", "context_digest"].allSatisfy({ digest(member[$0]) }),
            let memberBranch = uint(member["consensus_branch_id"], maximum: 0xffff_ffff),
            member["round_id"] as? String == content["round_id"] as? String, member["round_name"] as? String == title,
            integer(member["snapshot_height"]) == integer(content["snapshot_height"]), member["hotkey_address"] as? String == address, member["hotkey_receiver"] as? String == receiver,
            let memberRaw = uint(member["raw_amount_zat"]), let memberDelegated = uint(member["delegated_amount_zat"]), let memberBallots = uint(member["ballot_count"], maximum: 168_000_000), memberBallots > 0,
            memberRaw / 12_500_000 == memberBallots, memberDelegated == memberBallots * 12_500_000,
            let signatures = member["required_signatures"] as? [[String: Any]], signatures.count == 1,
            Set(signatures[0].keys) == ["pool", "action_index"], signatures[0]["pool"] as? String == "ironwood", integer(signatures[0]["action_index"]) == 0
      else { return false }
      let nextAccount = member["account_commitment"] as? String
      if let account, account != nextAccount { return false }; account = nextAccount
      if let branch, branch != memberBranch { return false }; branch = memberBranch
      let (r, ro) = rawSum.addingReportingOverflow(memberRaw); let (d, dover) = delegatedSum.addingReportingOverflow(memberDelegated); let (b, bo) = ballotSum.addingReportingOverflow(memberBallots)
      if ro || dover || bo { return false }; rawSum = r; delegatedSum = d; ballotSum = b
    }
    return rawSum == raw && delegatedSum == delegated && ballotSum == ballots
  }

  private static func validPool(_ value: [String: Any]) -> Bool {
    guard Set(value.keys) == ["pool", "input_zat", "owned_output_zat", "external_output_zat", "net_zat"],
          let pool = value["pool"] as? String,
          ["transparent", "sapling", "orchard", "ironwood"].contains(pool),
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
          let pool = value["pool"] as? String,
          ["transparent", "sapling", "orchard", "ironwood"].contains(pool) else { return false }
    return true
  }
}

/// Bounded public response metadata. Matrices are generated individually by
/// the native indexed-frame ABI; this owner never retains a frame list.
final class IOSSigningRoundMetadata {
  struct Identity: Equatable {
    let operationId: String
    let roundIndex: Int
    let roundDigest: String
    let aggregateReviewHash: String
    let acceptedPrefixDigest: String
    let itemCount: Int
    let canonicalBytes: Int
    let frameCount: Int
    let maxSide: Int
  }
  private static let fields: Set<String> = [
    "ok", "kind", "protocolVersion", "operationId", "roundIndex", "roundDigest",
    "aggregateReviewHash", "acceptedPrefixDigest", "itemCount", "canonicalBytes", "frameCount", "maxSide",
  ]
  let identity: Identity
  private(set) var isClosed = false
  var operationId: String { identity.operationId }
  var roundIndex: Int { identity.roundIndex }
  var count: Int { identity.frameCount }

  init?(bytes: UnsafeBufferPointer<UInt8>) {
    guard !bytes.isEmpty, bytes.count <= 4 * 1024,
          let object = try? JSONSerialization.jsonObject(with: Data(buffer: bytes)),
          let value = object as? [String: Any], Set(value.keys) == Self.fields,
          let ok = value["ok"] as? NSNumber, CFGetTypeID(ok) == CFBooleanGetTypeID(), ok.boolValue,
          value["kind"] as? String == "signingRoundResponse",
          Self.integer(value["protocolVersion"]) == 1,
          ["operationId", "roundDigest", "aggregateReviewHash", "acceptedPrefixDigest"].allSatisfy({
            guard let digest = value[$0] as? String else { return false }
            return IOSSharedSpendBinding.isDigest(digest)
          }),
          let round = Self.integer(value["roundIndex"]), (0...Int(UInt32.max)).contains(round),
          let items = Self.integer(value["itemCount"]),
          (1...IOSSigningRoundLimits.maximumMembers).contains(items),
          let bytes = Self.integer(value["canonicalBytes"]), (1...70 * 1024).contains(bytes),
          let count = Self.integer(value["frameCount"]), (1...IOSSigningRoundLimits.maximumFrames).contains(count),
          let side = Self.integer(value["maxSide"]), (21...IOSSharedSpendFrames.maximumSide).contains(side), side % 4 == 1
    else { return nil }
    identity = Identity(operationId: value["operationId"] as! String, roundIndex: round,
      roundDigest: value["roundDigest"] as! String, aggregateReviewHash: value["aggregateReviewHash"] as! String,
      acceptedPrefixDigest: value["acceptedPrefixDigest"] as! String, itemCount: items,
      canonicalBytes: bytes, frameCount: count, maxSide: side)
  }

  func matches(_ review: IOSSigningRoundReview) -> Bool {
    guard !isClosed, operationId == review.operationId, roundIndex == review.roundIndex,
      identity.aggregateReviewHash == review.bindingHex,
      identity.acceptedPrefixDigest == review.review["projected_prefix_digest"] as? String,
      let first = Self.integer(review.review["first_ordinal"]), let end = Self.integer(review.review["end_ordinal"]),
      end - first == identity.itemCount,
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
  func copy(index: Int, metadata: IOSSigningRoundMetadata.Identity,
            lifetime: IOSQrLifetime, now: TimeInterval) -> Result<(IOSSharedSpendFrame, IOSQrLifetime), IOSVaultFailure> {
    guard !disposed else { return .failure(.native) }
    if result.status != 0 {
      guard result.modules.data == nil, result.modules.len == 0, result.index == 0,
        result.frame_count == 0, result.side == 0, result.lifetime_kind == 0, result.remaining_ms == 0
      else { return .failure(.native) }
      switch result.status {
      case 5: return .failure(.expired)
      case 9: return .failure(.storage)
      case 11: return .failure(.networkMismatch)
      case 13: return .failure(.resourceLimit)
      case 20: return .failure(.consensusBranchExpiry)
      case 21: return .failure(.oneTimeAddressVerificationDisabled)
      case 22: return .failure(.unsupportedRequest)
      case 23: return .failure(.unsupportedVersion)
      default: return .failure(IOSVaultFailure.requestRefusal(result.status) ?? .native)
      }
    }
    guard result.index == index, result.frame_count == metadata.frameCount,
      index >= 0, index < metadata.frameCount,
      (21...metadata.maxSide).contains(Int(result.side)), result.side % 4 == 1,
      let data = result.modules.data, result.modules.len == Int(result.side) * Int(result.side),
      let observed = lifetime.tightened(kind: result.lifetime_kind, remainingMs: result.remaining_ms, now: now),
      observed.failure(now: now) == nil else { return .failure(.native) }
    let bytes = UnsafeBufferPointer(start: data, count: result.modules.len)
    guard bytes.allSatisfy({ $0 == 0x30 || $0 == 0x31 }) else { return .failure(.native) }
    return .success((IOSSharedSpendFrame(size: Int(result.side), modules: Array(bytes)), observed))
  }
}

/// Product owner for the canonical multi-round signing API. A logical id is
/// stable across stages; every camera, review, and display id is an app-only
/// alias. Rust tokens stay private to this object and the vault coordinator.
final class IOSSigningRoundCoordinator {
  struct Adoption {
    let handle: String
    let lifetime: IOSQrLifetime
    let stagedFinalCandidate: Bool
    init(handle: String, lifetime: IOSQrLifetime, stagedFinalCandidate: Bool = false) {
      self.handle = handle
      self.lifetime = lifetime
      self.stagedFinalCandidate = stagedFinalCandidate
    }
  }
  struct UnifiedAdoption {
    let session: [String: Any]
    let requestState: String
  }
  typealias Acknowledge = (VaultNativeToken, @escaping (VaultRoundHiddenAcknowledgeResult) -> Void) -> Void
  typealias DrainIntake = (VaultNativeToken, TimeInterval, @escaping (UInt32) -> Void) -> Void
  typealias Review = (VaultNativeToken, TimeInterval, IOSVaultStorageGate.Owner,
                      @escaping (Result<(IOSSigningRoundReview, IOSQrLifetime), IOSVaultFailure>) -> Void) -> Void
  typealias Finish = (VaultNativeToken, [UInt8], TimeInterval, IOSVaultStorageGate.Owner,
                      IOSPhraseDiagnosticTrace,
                      @escaping (Result<(VaultRoundResponseHandle, IOSQrLifetime), IOSVaultFailure>) -> Void) -> Void
  typealias Redisplay = (VaultRoundResponseHandle, TimeInterval, IOSVaultStorageGate.Owner,
                         IOSPhraseDiagnosticTrace,
                         @escaping (Result<(IOSSigningRoundMetadata, IOSQrLifetime), IOSVaultFailure>) -> Void) -> Void
  typealias Frame = (VaultRoundResponseHandle, Int, IOSSigningRoundMetadata.Identity, IOSQrLifetime,
                    IOSVaultStorageGate.Owner, IOSSigningRoundFrameFence, IOSPhraseDiagnosticTrace,
                    @escaping (Result<(IOSSharedSpendFrame, IOSQrLifetime), IOSVaultFailure>) -> Void) -> Void
  typealias Event = ([String: Any]) -> Void

  private enum Phase: Equatable {
    case scanning, awaitingCameraStop, awaitingHidden, preparing, reviewing, authorizing, cancelling
  }
  private final class Stage {
    let alias: String
    let scan: VaultNativeToken
    var hidden: VaultNativeToken?
    var phase: Phase = .scanning
    var review: IOSSigningRoundReview?
    var reviewToken: VaultNativeToken?
    var reviewId: String?
    var requestRetire: VaultNativeToken?
    var diagnostics: IOSPhraseDiagnosticTrace?
    var preparationCompletion: ((Result<[String: Any], IOSVaultFailure>) -> Void)?
    var lifetime: IOSQrLifetime
    let stagedFinalCandidate: Bool
    init(alias: String, scan: VaultNativeToken, lifetime: IOSQrLifetime,
         stagedFinalCandidate: Bool) {
      self.alias = alias; self.scan = scan; self.lifetime = lifetime
      self.stagedFinalCandidate = stagedFinalCandidate
    }
  }
  private final class Response {
    var handle: VaultRoundResponseHandle
    var metadata: IOSSigningRoundMetadata?
    let metadataIdentity: IOSSigningRoundMetadata.Identity
    var frameFence = IOSSigningRoundFrameFence()
    var framePending = false
    var displayId: String?
    var lifetime: IOSQrLifetime
    let roundIndex: Int
    let diagnostics: IOSPhraseDiagnosticTrace
    init(handle: VaultRoundResponseHandle, metadata: IOSSigningRoundMetadata, displayId: String?,
         lifetime: IOSQrLifetime, roundIndex: Int, diagnostics: IOSPhraseDiagnosticTrace) {
      self.handle = handle; self.metadata = metadata; self.displayId = displayId
      self.metadataIdentity = metadata.identity
      self.lifetime = lifetime; self.roundIndex = roundIndex
      self.diagnostics = diagnostics
    }
  }
  private final class Operation {
    var id: String
    var nativeOperationId: String?
    let storageOwner: IOSVaultStorageGate.Owner
    var stage: Stage?
    var response: Response?
    var retainedPrefix = false
    var terminalCancel: VaultNativeToken?
    var lifecycleTerminating = false
    var pendingTermination: (requestedId: String, completion: (Result<[String: Any], IOSVaultFailure>) -> Void)?
    init(id: String, storageOwner: IOSVaultStorageGate.Owner) {
      self.id = id; self.storageOwner = storageOwner
    }
  }

  private let now: () -> TimeInterval
  private let foreground: () -> Bool
  private let acknowledge: Acknowledge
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
  private var operation: Operation?
  private(set) var hasCleanupFault = false

  init(now: @escaping () -> TimeInterval = IOSMonotonicClock.now,
       foreground: @escaping () -> Bool, acknowledge: @escaping Acknowledge,
       review: @escaping Review, finish: @escaping Finish, redisplay: @escaping Redisplay,
       frame: @escaping Frame,
       cancelIntake: @escaping (VaultNativeToken) -> UInt32,
       drainIntake: DrainIntake? = nil,
       concealRequest: @escaping (VaultNativeToken) -> UInt32,
       terminalCancel: @escaping (VaultNativeToken) -> UInt32,
       clearCamera: @escaping (String) -> Void,
       makeAlias: @escaping () -> String? = IOSSharedSpendCoordinator.randomDisplayId,
       concealDisplay: @escaping (String) -> Void = { _ in },
       endKeepAwake: @escaping (String) -> Void = { _ in },
       event: @escaping Event) {
    self.now = now; self.foreground = foreground; self.acknowledge = acknowledge
    self.review = review; finishProtected = finish; redisplayProtected = redisplay; fetchFrame = frame
    self.cancelIntake = cancelIntake; self.concealRequest = concealRequest
    self.drainIntake = drainIntake ?? { token, _, completion in completion(cancelIntake(token)) }
    self.terminalCancel = terminalCancel; self.clearCamera = clearCamera
    self.makeAlias = makeAlias; self.concealDisplay = concealDisplay
    self.endKeepAwake = endKeepAwake; self.event = event
  }

  var hasOwner: Bool { operation != nil }
  func ownsResponse(id: String, displayId: String) -> Bool {
    operation?.id == id && operation?.response?.displayId == displayId
  }
  func activateKeepAwake(id: String, begin: (String) -> Bool) -> Bool {
    precondition(Thread.isMainThread)
    guard operation?.id == id else { return false }
    return begin(id)
  }
  var hasPrivatePresentation: Bool {
    guard let current = operation else { return false }
    return current.stage != nil || current.response?.metadata != nil || current.response?.framePending == true
  }
  var requiresPrivacyCover: Bool { hasCleanupFault }
  #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
  func e2eRetainsResponse(nativeOperationId: String, roundIndex: Int) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, current.nativeOperationId == nativeOperationId,
          current.stage == nil, let response = current.response else { return false }
    return response.roundIndex == roundIndex && response.metadata == nil && response.displayId == nil
  }
  #endif
  func canStart(id: String) -> Bool {
    guard let current = operation else { return true }
    return current.response?.framePending != true && current.id == id && current.stage == nil &&
      (current.response != nil || current.retainedPrefix)
  }
  func reusableStorageOwner(id: String) -> IOSVaultStorageGate.Owner? {
    guard let current = operation, current.id == id, current.stage == nil,
          (current.response != nil || current.retainedPrefix),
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
          begin.expected_fragments == 0, [UInt32(0), 4].contains(begin.frame_state),
          let lifetime = IOSQrLifetime.capture(
            kind: begin.lifetime_kind, remainingMs: begin.remaining_ms, now: now()) else {
      if nonzero { _ = cancelIntake(begin.scan) }
      if operation == nil { storageOwner.close() }
      return .failure(begin.status == 4 ? .busy : begin.status == 7 ? .unavailable : .native)
    }
    let stagedFinalCandidate = begin.frame_state == 4
    if stagedFinalCandidate && operation?.response == nil {
      let released = [UInt32(0), 2, 5].contains(cancelIntake(begin.scan))
      if !released {
        hasCleanupFault = true
        operation?.storageOwner.block()
      }
      if operation == nil { storageOwner.close() }
      return .failure(released ? .native : .storage)
    }
    guard foreground(), !hasCleanupFault, canStart(id: id),
          let alias = makeAlias(), IOSSharedSpendBinding.isDigest(alias) else {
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
    current.stage = Stage(
      alias: alias, scan: begin.scan, lifetime: lifetime,
      stagedFinalCandidate: stagedFinalCandidate)
    return .success(Adoption(
      handle: alias, lifetime: lifetime, stagedFinalCandidate: stagedFinalCandidate))
  }

  func adoptUnified(
    id: String,
    result: VaultRoundScanResult,
    originalLifetime: IOSQrLifetime,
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
          (1...512).contains(result.unique_fragments),
          (1...180).contains(result.expected_fragments),
          let observed = IOSQrLifetime.capture(
            kind: result.lifetime_kind, remainingMs: result.remaining_ms, now: now()),
          let lifetime = originalLifetime.tightened(with: observed) else {
      if result.status == 9 { hasCleanupFault = true; storageOwner.block() }
      if nonzero, ![UInt32(0), 2, 5].contains(cancelIntake(result.scan)) {
        hasCleanupFault = true; storageOwner.block()
      }
      return .failure(hasCleanupFault ? .storage : (result.status == 5 ? .expired : .native))
    }
    guard let channelLifetime = lifetime.channelValue(now: now()) else {
      if ![UInt32(0), 2, 5].contains(cancelIntake(result.scan)) {
        hasCleanupFault = true; storageOwner.block()
      }
      return .failure(hasCleanupFault ? .storage : .expired)
    }
    guard operation == nil, foreground(), !hasCleanupFault, storageOwner.isCurrent,
          IOSSharedSpendBinding.isDigest(alias),
          alias != stopped?.handle else {
      if ![UInt32(0), 2, 5].contains(cancelIntake(result.scan)) {
        hasCleanupFault = true; storageOwner.block()
      }
      return .failure(hasCleanupFault ? .storage : .busy)
    }
    let current = Operation(id: id, storageOwner: storageOwner)
    let stage = Stage(
      alias: alias, scan: result.scan, lifetime: lifetime,
      stagedFinalCandidate: false)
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
      let hidden = cameraStoppedNative(result.scan)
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
        "lifetime": channelLifetime, "signingRound": true,
        "stagedFinalCandidate": false,
      ],
      requestState: state))
  }

  func prepareUnifiedHandle() -> String? {
    precondition(Thread.isMainThread)
    guard operation == nil, let alias = makeAlias(),
          IOSSharedSpendBinding.isDigest(alias) else { return nil }
    return alias
  }

  func ownsHandle(_ alias: String) -> Bool { operation?.stage?.alias == alias }
  func id(for alias: String) -> String? { operation?.stage?.alias == alias ? operation?.id : nil }
  func token(for alias: String) -> VaultNativeToken? { operation?.stage?.alias == alias ? operation?.stage?.scan : nil }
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
          current.storageOwner.isCurrent, foreground() else { return false }
    return true
  }

  func allowsCamera(_ alias: String) -> Bool {
    guard let current = operation, let stage = current.stage,
          stage.alias == alias, stage.phase == .scanning,
          foreground(), current.storageOwner.isCurrent else { return false }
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
        result.expected_fragments == 0 && result.remaining_ms == 0 && result.frame_state == 0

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
    guard let observed = IOSQrLifetime.capture(
      kind: result.lifetime_kind, remainingMs: result.remaining_ms, now: now()) else {
      rollbackStage(current, stage: stage, failure: .native); return nil
    }
    guard Self.same(result.scan, stage.scan) else {
      rollbackStage(current, stage: stage, failure: .native); return nil
    }
    guard (1...512).contains(result.unique_fragments),
          (1...180).contains(result.expected_fragments) else {
      rollbackStage(current, stage: stage, failure: .native); return nil
    }
    let isProgress = result.status == 4 && [UInt32(1), 2].contains(result.frame_state)
    let isReady = result.status == 0 && result.frame_state == 3
    guard isProgress || isReady else {
      rollbackStage(current, stage: stage, failure: .native); return nil
    }
    let lifetime: IOSQrLifetime
    if stage.stagedFinalCandidate && isReady {
      lifetime = observed
    } else {
      guard let tightened = stage.lifetime.tightened(with: observed) else {
        rollbackStage(current, stage: stage, failure: .native); return nil
      }
      lifetime = tightened
    }
    stage.lifetime = lifetime
    if isProgress {
      guard let channelLifetime = lifetime.channelValue(now: now()) else {
        terminateCurrent(.expired); return nil
      }
      let progress: [String: Any] = [
        "uniqueFragments": result.unique_fragments,
        "expectedFragments": result.expected_fragments,
        "lifetime": channelLifetime,
      ]
      event(envelope(current, phase: "scanProgress", result: progress))
      return ["ok": true, "handle": alias, "status": "incomplete"]
        .merging(progress) { old, _ in old }
    }
    if isReady {
      stage.phase = .awaitingCameraStop
      return ["ok": true, "handle": alias, "status": "sharedSpendAccepted"]
    }
    rollbackStage(current, stage: stage, failure: .native)
    return nil
  }

  func cameraStopped(handle alias: String, result: VaultRoundHiddenResult,
                     completeCamera: () -> Bool, emitEvent: Bool = true) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, let stage = current.stage,
          stage.alias == alias, stage.phase == .awaitingCameraStop else { return false }
    guard result.status == 0, Self.nonzero(result.hidden),
          let observedLifetime = IOSQrLifetime.capture(
            kind: result.lifetime_kind, remainingMs: result.remaining_ms, now: now()),
          let lifetime = stage.lifetime.tightened(with: observedLifetime) else {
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
    stage.hidden = result.hidden
    stage.phase = .awaitingHidden
    stage.lifetime = lifetime
    guard let channelLifetime = lifetime.channelValue(now: now()) else {
      terminateCurrent(.expired); return false
    }
    if emitEvent {
      event(envelope(current, phase: "scanReady", result: ["handle": alias, "lifetime": channelLifetime]))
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
    stage.phase = .preparing
    stage.preparationCompletion = completion
    acknowledge(hidden) { native in
      guard self.operation === current, current.stage === stage else { return }
      if stage.phase == .cancelling { return }
      guard stage.phase == .preparing else { return }
      if current.lifecycleTerminating {
        if native.status == 0, [UInt32(1), 3].contains(native.outcome),
           Self.nonzero(native.terminal_cancel) {
          current.terminalCancel = native.terminal_cancel
        }
        _ = self.terminateNow(current)
        completion(.failure(.cancelled))
        return
      }
      guard native.status == 0,
            let observedLifetime = IOSQrLifetime.capture(
              kind: native.lifetime_kind, remainingMs: native.remaining_ms, now: self.now()) else {
        let failure: IOSVaultFailure
        switch native.status {
        case 5: failure = .expired
        case 9: failure = .storage
        case 11: failure = .networkMismatch
        case 1, 3, 8, 13, 19, 20, 22, 23, 26:
          let canonical = native.outcome == 0 && Self.zero(native.review) &&
            Self.zero(native.request_retire) && Self.zero(native.terminal_cancel) &&
            Self.zero(native.response.display) && Self.zero(native.response.acknowledgement) &&
            native.lifetime_kind == 0 && native.remaining_ms == 0
          failure = canonical ? (IOSVaultFailure.requestRefusal(native.status) ?? .native) : .native
        case 21:
          let canonical = native.outcome == 0 && Self.zero(native.review) &&
            Self.zero(native.request_retire) && Self.zero(native.terminal_cancel) &&
            Self.zero(native.response.display) && Self.zero(native.response.acknowledgement) &&
            native.lifetime_kind == 0 && native.remaining_ms == 0
          failure = canonical ? .oneTimeAddressVerificationDisabled : .native
        default: failure = .native
        }
        if failure == .storage {
          self.hasCleanupFault = true; current.storageOwner.block()
          completion(.failure(failure)); self.terminateCurrent(failure)
        } else if failure == .expired { completion(.failure(failure)); self.terminateCurrent(failure) }
        else { self.rollbackStage(current, stage: stage, failure: failure) }
        return
      }
      let lifetime: IOSQrLifetime
      if native.outcome == 1 {
        guard !stage.stagedFinalCandidate,
              let tightened = stage.lifetime.tightened(with: observedLifetime) else {
          self.rollbackStage(current, stage: stage, failure: .native)
          return
        }
        lifetime = tightened
      } else if native.outcome == 2 {
        guard stage.stagedFinalCandidate, let predecessor = current.response else {
          self.rollbackStage(current, stage: stage, failure: .native)
          return
        }
        guard predecessor.lifetime.failure(now: self.now()) == nil else {
          self.rollbackStage(current, stage: stage, failure: .expired)
          return
        }
        guard let selected = stage.lifetime.tightened(with: observedLifetime),
              let tightened = predecessor.lifetime.tightened(with: selected) else {
          self.rollbackStage(current, stage: stage, failure: .native)
          return
        }
        predecessor.lifetime = tightened
        lifetime = tightened
      } else if native.outcome == 3, stage.stagedFinalCandidate {
        guard let tightened = stage.lifetime.tightened(with: observedLifetime) else {
          self.rollbackStage(current, stage: stage, failure: .native)
          return
        }
        lifetime = tightened
      } else {
        self.rollbackStage(current, stage: stage, failure: .native)
        return
      }
      stage.lifetime = lifetime
      if native.outcome == 2 {
        guard Self.zero(native.review), Self.zero(native.request_retire), Self.zero(native.terminal_cancel),
              Self.validResponse(native.response),
              let predecessor = current.response,
              Self.same(native.response, predecessor.handle) else {
          completion(.failure(.native)); self.terminateCurrent(.native); return
        }
        guard let actionDeadline = lifetime.protectedActionDeadline(now: self.now()) else {
          completion(.failure(.expired)); self.terminateCurrent(.expired); return
        }
        self.redisplayProtected(
          native.response, actionDeadline, current.storageOwner, predecessor.diagnostics
        ) { result in
          guard self.operation === current, current.stage === stage else {
            if case .success(let (metadata, _)) = result { metadata.close() }
            return
          }
          if current.lifecycleTerminating {
            if case .success(let (metadata, _)) = result { metadata.close() }
            _ = self.terminateNow(current)
            completion(.failure(.cancelled))
            return
          }
          switch result {
          case .failure(let failure):
            predecessor.diagnostics.fail(failure.diagnosticReason)
            completion(.failure(failure)); self.terminateCurrent(failure)
          case .success(let (metadata, responseLifetime)):
            guard let committedLifetime = lifetime.tightened(with: responseLifetime) else {
              metadata.close(); completion(.failure(.native)); self.terminateCurrent(.native); return
            }
            if metadata.identity != predecessor.metadataIdentity {
              metadata.close(); completion(.failure(.native)); self.terminateCurrent(.native); return
            }
            guard let displayId = self.makeAlias() else {
              metadata.close(); completion(.failure(.native)); self.terminateCurrent(.native); return
            }
            current.nativeOperationId = metadata.operationId
            current.retainedPrefix = metadata.roundIndex > 0
            if let display = current.response?.displayId { self.concealDisplay(display) }
            current.response?.frameFence.close(); current.response?.metadata?.close()
            current.response = Response(handle: native.response, metadata: metadata, displayId: displayId,
                                        lifetime: committedLifetime, roundIndex: metadata.roundIndex,
                                        diagnostics: predecessor.diagnostics)
            current.stage = nil
            if let pending = current.pendingTermination {
              current.pendingTermination = nil
              let outcome = self.terminateNow(current)
              pending.completion(outcome)
              completion(.failure(.cancelled))
              return
            }
            guard var descriptor = self.responseDescriptor(
              current, displayId: displayId, count: metadata.count,
              lifetime: committedLifetime, outcome: "replay") else {
              metadata.close(); completion(.failure(.expired)); self.terminateCurrent(.expired); return
            }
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
      stage.reviewToken = native.review
      stage.requestRetire = native.request_retire
      current.terminalCancel = native.terminal_cancel
      stage.phase = .reviewing
      guard let actionDeadline = lifetime.protectedActionDeadline(now: self.now()) else {
        completion(.failure(.expired)); self.terminateCurrent(.expired); return
      }
      self.review(native.review, actionDeadline, current.storageOwner) { result in
        guard self.operation === current, current.stage === stage, stage.phase == .reviewing else {
          if case .success(let (review, _)) = result { review.close() }
          return
        }
        switch result {
        case .failure(let failure): completion(.failure(failure)); self.terminateCurrent(failure)
        case .success(let (review, reviewLifetime)):
          guard let tightenedReviewLifetime = stage.lifetime.tightened(with: reviewLifetime) else {
            review.close(); completion(.failure(.native)); self.terminateCurrent(.native); return
          }
          guard let reviewId = self.makeAlias() else {
            review.close(); completion(.failure(.native)); self.terminateCurrent(.native); return
          }
          let replacement = native.outcome == 3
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
          current.retainedPrefix = review.roundIndex > 0
          stage.review = review; stage.reviewId = reviewId; stage.lifetime = tightenedReviewLifetime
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
          guard let channelLifetime = tightenedReviewLifetime.channelValue(now: self.now()) else {
            completion(.failure(.expired)); self.terminateCurrent(.expired); return
          }
          completion(.success([
            "version": 1, "outcome": replacement ? "replaced" : "reviewed",
            "id": id, "ownerId": ownerId,
            "phase": "reviewing", "reviewId": reviewId,
            "binding": review.bindingHex, "review": review.review,
            "lifetime": channelLifetime,
          ]))
        }
      }
    }
  }

  func finish(id: String, reviewId: String, binding: String,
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
    guard let actionDeadline = stage.lifetime.protectedActionDeadline(now: now()) else {
      diagnostics.mark("signing-lifetime")
      diagnostics.fail("expired")
      completion(.failure(.expired)); terminateCurrent(.expired); return
    }
    stage.phase = .authorizing
    finishProtected(reviewToken, review.binding, actionDeadline, current.storageOwner, diagnostics) { result in
      guard self.operation === current, current.stage === stage, stage.phase == .authorizing else { return }
      if current.lifecycleTerminating {
        _ = self.terminateNow(current); completion(.failure(.cancelled)); return
      }
      switch result {
      case .failure(let failure):
        diagnostics.fail(failure.diagnosticReason)
        if failure.isSigningAuthenticationOutcome {
          guard let lifetimeFailure = stage.lifetime.failure(now: self.now()) else {
            stage.phase = .reviewing
            completion(.failure(failure))
            return
          }
          completion(.failure(lifetimeFailure)); self.terminateCurrent(lifetimeFailure)
        } else {
          completion(.failure(failure)); self.terminateCurrent(failure)
        }
      case .success(let (response, responseLifetime)):
        guard let redisplayDeadline = responseLifetime.protectedActionDeadline(now: self.now()) else {
          diagnostics.mark("signing-lifetime")
          diagnostics.fail("expired", nativeStatus: 0)
          completion(.failure(.expired)); self.terminateCurrent(.expired); return
        }
        self.redisplayProtected(response, redisplayDeadline, current.storageOwner, diagnostics) { displayed in
          guard self.operation === current, current.stage === stage else {
            if case .success(let (frames, _)) = displayed { frames.close() }
            return
          }
          if current.lifecycleTerminating {
            if case .success(let (metadata, _)) = displayed { metadata.close() }
            _ = self.terminateNow(current); completion(.failure(.cancelled)); return
          }
          switch displayed {
          case .failure(let failure):
            diagnostics.fail(failure.diagnosticReason)
            completion(.failure(failure)); self.terminateCurrent(failure)
          case .success(let (metadata, displayLifetime)):
            guard let originalLifetime = responseLifetime.tightened(with: displayLifetime),
              originalLifetime.failure(now: self.now()) == nil else {
              diagnostics.mark("signing-lifetime")
              diagnostics.fail("expired", nativeStatus: 0)
              metadata.close(); completion(.failure(.expired)); self.terminateCurrent(.expired); return
            }
            guard metadata.matches(review) else {
              diagnostics.mark("signing-metadata-match")
              diagnostics.fail("native", nativeStatus: 0)
              #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
              IOSAppE2E.recordSigningRoundCoordinatorReject("operationMismatch")
              #endif
              metadata.close(); completion(.failure(.native)); self.terminateCurrent(.native); return
            }
            guard metadata.roundIndex == review.roundIndex else {
              diagnostics.mark("signing-round-match")
              diagnostics.fail("native", nativeStatus: 0)
              #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
              IOSAppE2E.recordSigningRoundCoordinatorReject("roundMismatch")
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
            current.response = Response(handle: response, metadata: metadata, displayId: displayId,
                                        lifetime: originalLifetime,
                                        roundIndex: review.roundIndex, diagnostics: diagnostics)
            guard let descriptor = self.responseDescriptor(
              current, displayId: displayId, count: metadata.count, lifetime: originalLifetime) else {
              diagnostics.mark("signing-lifetime")
              diagnostics.fail("expired", nativeStatus: 0)
              metadata.close(); completion(.failure(.expired)); self.terminateCurrent(.expired); return
            }
            completion(.success(descriptor))
          }
        }
      }
    }
  }

  func frame(id: String, displayId: String, index: Int,
             completion reply: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id, !current.lifecycleTerminating,
      let response = current.response, response.displayId == displayId,
      let metadata = response.metadata, !metadata.isClosed, !response.framePending,
      (0..<metadata.count).contains(index), foreground(),
      current.storageOwner.isCurrent, response.lifetime.failure(now: now()) == nil else {
      reply(.failure(operation == nil ? .cancelled : .native)); return
    }
    let fence = response.frameFence
    response.framePending = true
    var replied = false
    fetchFrame(response.handle, index, metadata.identity, response.lifetime, current.storageOwner, fence,
               response.diagnostics) { result in
      precondition(Thread.isMainThread)
      // A platform adapter owns exactly one callback; reject a broken duplicate
      // without publishing its matrix or altering an already settled generation.
      guard !replied else { if case .success(let (frame, _)) = result { frame.close() }; return }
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
        self.foreground(), current.storageOwner.isCurrent,
        response.lifetime.failure(now: self.now()) == nil else {
        if case .success(let (frame, _)) = result { frame.close() }
        reply(.failure(.cancelled)); return
      }
      switch result {
      case .failure(let failure):
        response.diagnostics.fail(failure.diagnosticReason)
        reply(.failure(failure))
      case .success(let (frame, observed)):
        defer { frame.close() }
        guard let lifetime = response.lifetime.tightened(with: observed),
          lifetime.failure(now: self.now()) == nil, let modules = frame.typedData() else {
          reply(.failure(.expired)); return
        }
        response.lifetime = lifetime
        reply(.success([
          "version": 1, "id": id, "displayId": displayId,
          "index": index, "count": metadata.count, "size": frame.size, "modules": modules,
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
    guard !response.framePending, response.metadata == nil, foreground(), current.storageOwner.isCurrent,
          response.lifetime.failure(now: now()) == nil,
          let actionDeadline = response.lifetime.protectedActionDeadline(now: now())
    else { completion(.failure(.busy)); return }
    redisplayProtected(response.handle, actionDeadline, current.storageOwner, response.diagnostics) { result in
      guard self.operation === current, current.response === response else {
        if case .success(let (metadata, _)) = result { metadata.close() }
        return
      }
      switch result {
      case .failure(let failure):
        response.diagnostics.fail(failure.diagnosticReason)
        completion(.failure(failure))
      case .success(let (metadata, observed)):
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
        guard let lifetime = response.lifetime.tightened(with: observed) else {
          response.diagnostics.mark("signing-lifetime")
          response.diagnostics.fail("native", nativeStatus: 0)
          metadata.close(); completion(.failure(.native)); return
        }
        response.metadata = metadata; response.displayId = displayId; response.frameFence = IOSSigningRoundFrameFence()
        response.lifetime = lifetime
        guard let descriptor = self.responseDescriptor(
          current, displayId: displayId, count: metadata.count, lifetime: lifetime) else {
          metadata.close(); completion(.failure(.expired)); return
        }
        completion(.success(descriptor))
      }
    }
  }

  func diagnostic(id: String) -> [String: Any]? {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id else { return nil }
    return current.stage?.diagnostics?.wire ?? current.response?.diagnostics.wire
  }

  func cancelScan(id: String, handle alias: String) -> Result<[String: Any], IOSVaultFailure> {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id, let stage = current.stage,
          stage.alias == alias, [.scanning, .awaitingCameraStop, .awaitingHidden, .preparing].contains(stage.phase)
    else { return .success(["version": 1, "id": id, "status": "absent"])}
    guard rollbackStage(current, stage: stage, failure: .cancelled,
                        drainAsynchronously: stage.phase == .preparing) else {
      return .failure(.storage)
    }
    return .success(["version": 1, "id": id, "status": "revoked"])
  }

  func cancelReview(id: String, reviewId: String) -> Result<[String: Any], IOSVaultFailure> {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id, let stage = current.stage,
          stage.phase == .reviewing, stage.reviewId == reviewId,
          let token = stage.requestRetire else {
      let retained = operation.map { $0.response != nil || $0.retainedPrefix } ?? false
      return .success(["version": 1, "id": id, "status": "absent", "retained": retained])
    }
    let status = concealRequest(token)
    guard [UInt32(0), 2, 5].contains(status) else {
      hasCleanupFault = true; current.storageOwner.block(); return .failure(.storage)
    }
    stage.review?.close(); current.stage = nil
    let retained = current.retainedPrefix
    closeIfEmpty(current)
    return .success(["version": 1, "id": id, "status": "cancelled", "retained": retained])
  }

  func terminate(id: String,
                 completion: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id else {
      completion(.success(["version": 1, "id": id, "status": "absent"])); return
    }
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
    if let phase = current.stage?.phase, phase == .preparing || phase == .cancelling {
      guard current.pendingTermination == nil else { completion(.failure(.busy)); return }
      current.pendingTermination = (id, completion)
      return
    }
    completion(terminateNow(current))
  }

  private func terminateNow(_ current: Operation) -> Result<[String: Any], IOSVaultFailure> {
    let id = current.id
    let released: Bool
    if let token = current.terminalCancel {
      released = [UInt32(0), 2, 5].contains(terminalCancel(token))
    } else if let scan = current.stage?.scan {
      released = [UInt32(0), 2, 5].contains(cancelIntake(scan))
    } else { released = false }
    guard released else {
      hasCleanupFault = true; current.storageOwner.block(); return .failure(.storage)
    }
    close(current)
    return .success(["version": 1, "id": id, "status": "closed"])
  }

  func interrupt() {
    precondition(Thread.isMainThread)
    guard let current = operation else { return }
    if current.response?.framePending == true {
      current.lifecycleTerminating = true
      if let display = current.response?.displayId { concealDisplay(display) }
      current.response?.frameFence.close(); current.response?.metadata?.close(); current.response?.metadata = nil
      return
    }
    if let stage = current.stage,
       stage.phase == .preparing || stage.phase == .cancelling ||
         (stage.phase == .reviewing && stage.review == nil) ||
         stage.phase == .authorizing {
      current.lifecycleTerminating = true
      clearCamera(stage.alias)
      if let display = current.response?.displayId { concealDisplay(display) }
      current.response?.frameFence.close(); current.response?.metadata?.close(); current.response?.metadata = nil
      return
    }
    let released: Bool
    if let token = current.terminalCancel {
      released = [UInt32(0), 2, 5].contains(terminalCancel(token))
    } else if let scan = current.stage?.scan {
      released = [UInt32(0), 2, 5].contains(cancelIntake(scan))
    } else { released = false }
    if !released { hasCleanupFault = true; current.storageOwner.block() }
    close(current)
  }

  private func terminateCurrent(_ failure: IOSVaultFailure) {
    guard let current = operation else { return }
    if failure != .cancelled {
      event(envelope(current, phase: "error", result: ["code": errorCode(failure)]))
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
    if failure == .storage {
      hasCleanupFault = true; current.storageOwner.block()
      terminateCurrent(.storage); return operation !== current
    }
    guard stage.phase != .cancelling else { return true }
    if failure != .cancelled {
      event(envelope(current, phase: "error", result: ["code": errorCode(failure)]))
    }
    clearCamera(stage.alias)
    stage.phase = .cancelling
    let finish: (UInt32) -> Void = { status in
      precondition(Thread.isMainThread)
      guard self.operation === current, current.stage === stage,
            stage.phase == .cancelling else { return }
      let completion = stage.preparationCompletion
      stage.preparationCompletion = nil
      if status == 5 {
        self.close(current)
        completion?(.failure(.expired))
        return
      }
      guard [UInt32(0), 2].contains(status) else {
        self.hasCleanupFault = true
        current.storageOwner.block()
        completion?(.failure(.storage))
        return
      }
      if stage.stagedFinalCandidate,
         current.response?.lifetime.failure(now: self.now()) != nil {
        let terminated = self.terminateNow(current)
        if case .failure = terminated { completion?(.failure(.storage)) }
        else { completion?(.failure(failure)) }
        return
      }
      stage.review?.close()
      if current.lifecycleTerminating {
        _ = self.terminateNow(current)
        completion?(.failure(.cancelled))
        return
      }
      if let pending = current.pendingTermination {
        current.pendingTermination = nil
        pending.completion(self.terminateNow(current))
        completion?(.failure(.cancelled))
        return
      }
      current.stage = nil
      self.closeIfEmpty(current)
      completion?(.failure(failure))
    }
    let cleanupDeadline = now() + IOSQrLifetime.protectedActionSeconds
    if drainAsynchronously {
      drainIntake(stage.scan, cleanupDeadline, finish)
      return true
    }
    let status = cancelIntake(stage.scan)
    if status == 4 {
      drainIntake(stage.scan, cleanupDeadline, finish)
      return true
    }
    finish(status)
    return [UInt32(0), 2, 5].contains(status)
  }

  private func closeIfEmpty(_ current: Operation) {
    if current.stage == nil && current.response == nil && !current.retainedPrefix { close(current) }
  }

  private func close(_ current: Operation) {
    guard operation === current else { return }
    if let alias = current.stage?.alias { clearCamera(alias) }
    if let display = current.response?.displayId { concealDisplay(display) }
    let pending = current.pendingTermination
    current.pendingTermination = nil
    current.stage?.review?.close(); current.response?.frameFence.close(); current.response?.metadata?.close()
    current.stage = nil; current.response = nil; operation = nil
    endKeepAwake(current.id)
    current.storageOwner.close()
    pending?.completion(.failure(.cancelled))
  }

  private func responseDescriptor(_ current: Operation, displayId: String, count: Int,
                                  lifetime: IOSQrLifetime, outcome: String? = nil) -> [String: Any]? {
    guard let channelLifetime = lifetime.channelValue(now: now()) else { return nil }
    var value: [String: Any] = [
      "version": 1, "id": current.id, "phase": "response",
      "displayId": displayId, "frameCount": count, "lifetime": channelLifetime,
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
    case .signingFailed: return "signing_failed"
    case .inactive: return "inactive"
    case .busy: return "busy"
    case .cancelled: return "cancelled"
    case .expired: return "expired"
    case .denied: return "denied"
    case .authenticationRequired: return "authentication_required"
    case .authenticationCancelled: return "authentication_cancelled"
    case .authenticationFailed: return "authentication_failed"
    case .authenticationLocked: return "authentication_locked"
    case .authenticationTimeout: return "authentication_timeout"
    case .authenticationUnavailable: return "authentication_unavailable"
    case .unavailable: return "unavailable"
    case .storage: return "storage"
    case .resourceLimit: return "resource_limit"
    case .unsupportedAddress: return "unsupported_address"
    case .unsupportedRequest: return "unsupported_request"
    case .unsupportedVersion: return "unsupported_version"
    case .roundContinuationUnavailable: return "round_continuation_unavailable"
    case .networkMismatch: return "network_mismatch"
    case .consensusBranchExpiry: return "consensus_branch_expiry"
    case .oneTimeAddressVerificationDisabled: return "one_time_address_verification_disabled"
    default: return "native"
    }
  }
  private static func nonzero(_ token: VaultNativeToken) -> Bool {
    withUnsafeBytes(of: token) { $0.contains { $0 != 0 } }
  }
  private static func zero(_ token: VaultNativeToken) -> Bool { !nonzero(token) }
  private static func same(_ lhs: VaultNativeToken, _ rhs: VaultNativeToken) -> Bool {
    withUnsafeBytes(of: lhs) { Array($0) } == withUnsafeBytes(of: rhs) { Array($0) }
  }
  private static func same(
    _ lhs: VaultRoundResponseHandle, _ rhs: VaultRoundResponseHandle
  ) -> Bool {
    same(lhs.display, rhs.display) && same(lhs.acknowledgement, rhs.acknowledgement)
  }
  static func validResponse(_ response: VaultRoundResponseHandle) -> Bool {
    nonzero(response.display) && nonzero(response.acknowledgement)
  }
}
