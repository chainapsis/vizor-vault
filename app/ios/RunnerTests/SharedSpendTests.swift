import XCTest
import CryptoKit
@testable import Runner

final class SharedSpendTests: XCTestCase {
  private func onMain(_ body: () -> Void) {
    if Thread.isMainThread { body() }
    else { DispatchQueue.main.sync(execute: body) }
  }

  func testQrLifetimeTagsAndChannelValuesAreStrict() {
    XCTAssertEqual(
      IOSQrLifetime.capture(kind: 1, remainingMs: 100, now: 1),
      .timed(deadline: 1.1))
    XCTAssertEqual(IOSQrLifetime.capture(kind: 2, remainingMs: 0, now: 1), .untimed)
    XCTAssertNil(IOSQrLifetime.capture(kind: 0, remainingMs: 100, now: 1))
    XCTAssertNil(IOSQrLifetime.capture(kind: 1, remainingMs: 0, now: 1))
    XCTAssertNil(IOSQrLifetime.capture(kind: 2, remainingMs: 1, now: 1))
    XCTAssertTrue(IOSQrLifetime.validatesChannelValue(["kind": "untimed"]))
    XCTAssertTrue(IOSQrLifetime.validatesChannelValue(["kind": "timed", "remainingMs": 100]))
    XCTAssertFalse(IOSQrLifetime.validatesChannelValue(["kind": "timed", "remainingMs": 1.5]))
  }

  func testUntimedQrStillBoundsProtectedAction() {
    XCTAssertEqual(IOSQrLifetime.untimed.protectedActionDeadline(now: 10), 130)
    XCTAssertNil(IOSQrLifetime.untimed.remainingMilliseconds(now: 10))
    XCTAssertEqual(IOSQrLifetime.untimed.channelValue(now: 10)?["kind"] as? String, "untimed")
  }
  private func binding(seed: UInt8 = 1) -> IOSSharedSpendBinding {
    var value = VaultSpendBinding()
    withUnsafeMutableBytes(of: &value) { bytes in
      for index in bytes.indices { bytes[index] = seed &+ UInt8(index / 32) }
    }
    return IOSSharedSpendBinding(taking: &value)
  }

  private func independentBatchBinding(seed: UInt8 = 21) -> IOSSharedSpendBinding {
    var value = VaultNativeBatchBinding()
    withUnsafeMutableBytes(of: &value) { bytes in
      for index in bytes.indices { bytes[index] = seed &+ UInt8(index / 32) }
    }
    return IOSSharedSpendBinding(taking: &value)
  }

  private func independentBatchReviewBytes(
    _ binding: IOSSharedSpendBinding,
    mutate: (inout [String: Any]) -> Void = { _ in },
    mutateEnvelope: (inout [String: Any]) -> Void = { _ in }
  ) -> Data {
    let expected = binding.dictionary()!
    let batchDigest = stride(from: 0, to: 64, by: 2).map { offset -> Int in
      let start = expected["batchDigest"]!.index(
        expected["batchDigest"]!.startIndex, offsetBy: offset)
      let end = expected["batchDigest"]!.index(start, offsetBy: 2)
      return Int(expected["batchDigest"]![start..<end], radix: 16)!
    }
    let accountCommitment = [Int](repeating: 7, count: 32)
    let emptyMemo = [Int](arrayLiteral: 0xf6) + [Int](repeating: 0, count: 511)
    let items: [[String: Any]] = (0..<2).map { index in
      let externalAmount = 200_000 + index * 100_000
      let fee = 10_000
      let change = 1_000_000 - externalAmount - fee
      let review: [String: Any] = [
        "network": IOSVaultNetwork.selected.label,
        "account_commitment": accountCommitment,
        "transaction_version": 6, "consensus_branch_id": 933_566_043,
        "pool": "ironwood",
        "inputs": [[
          "action_index": 1, "value_zat": 1_000_000,
          "nullifier": [Int](repeating: 40 + index, count: 32),
          "randomized_key": [Int](repeating: 50 + index, count: 32),
        ]],
        "external": [
          "action_index": 0, "address": "u(IOSVaultNetwork.selected.label)-recipient-(index)",
          "receiver": [Int](repeating: 60 + index, count: 43),
          "amount_zat": externalAmount, "memo": emptyMemo, "memo_kind": "empty",
        ],
        "change": [
          "action_index": 1, "address": "u(IOSVaultNetwork.selected.label)-change-(index)",
          "receiver": [Int](repeating: 70 + index, count: 43),
          "amount_zat": change, "memo": emptyMemo, "memo_kind": "empty",
        ],
        "fee_zat": fee, "fee_above_standard": false,
        "expiry_height": 4_134_060, "action_count": 2,
      ]
      return [
        "index": index,
        "request_id": [Int](repeating: 10 + index, count: 32),
        "request_digest": [Int](repeating: 20 + index, count: 32),
        "review_hash": [Int](repeating: 30 + index, count: 32),
        "effect_hash": [Int](repeating: 80 + index, count: 32),
        "review": review,
      ]
    }
    var review: [String: Any] = [
      "network": IOSVaultNetwork.selected.label,
      "account_commitment": accountCommitment,
      "batch_id": [Int](repeating: 0xa1, count: 32),
      "batch_digest": batchDigest,
      "items": items,
      "total_recipient_zat": 500_000,
      "total_fee_zat": 20_000,
      "fee_above_standard": false,
      "total_debit_zat": 520_000,
    ]
    mutate(&review)
    var envelope: [String: Any] = [
      "ok": true,
      "handle": expected["handle"]!,
      "profile": "independent_transaction_batch_v1",
      "review": review,
      "batchDigest": expected["batchDigest"]!,
      "reviewHash": expected["reviewHash"]!,
      "lifetime": ["kind": "untimed"],
    ]
    mutateEnvelope(&envelope)
    return try! JSONSerialization.data(withJSONObject: envelope)
  }

  private func independentBatchReview(
    _ binding: IOSSharedSpendBinding
  ) -> IOSSharedSpendReview {
    independentBatchReviewBytes(binding).withUnsafeBytes {
      IOSSharedSpendReview(
        independentBatchBytes: UnsafeBufferPointer(
          start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count
        ),
        binding: binding
      )!
    }
  }

  private func independentBatchFrames(
    _ binding: IOSSharedSpendBinding,
    mutate: (inout [String: Any]) -> Void = { _ in }
  ) -> IOSSharedSpendFrames? {
    let expected = binding.dictionary()!
    let context = binding.boundIndependentBatchContext()!
    var value: [String: Any] = [
      "ok": true, "kind": "independentBatchResponse", "protocolVersion": 1,
      "profile": "independent_transaction_batch_v1", "batchId": context.batchId,
      "accountCommitment": context.accountCommitment,
      "batchDigest": expected["batchDigest"]!, "reviewHash": expected["reviewHash"]!,
      "itemCount": context.itemCount,
      "frames": [["size": 21, "modules": String(repeating: "0", count: 441)]],
    ]
    mutate(&value)
    let data = try! JSONSerialization.data(withJSONObject: value)
    return data.withUnsafeBytes {
      IOSSharedSpendFrames(
        bytes: UnsafeBufferPointer(
          start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count
        ), binding: binding
      )
    }
  }


  private func reviewBytes(_ binding: IOSSharedSpendBinding,
                           mutate: (inout [String: Any]) -> Void = { _ in }) -> Data {
    let expected = binding.dictionary()!
    var review: [String: Any] = [
      "schema_version": 2,
      "request_id": expected["requestId"]!,
      "request_digest": expected["requestDigest"]!,
      "review_hash": expected["reviewHash"]!,
      "network": IOSVaultNetwork.selected.label,
      "account_commitment": expected["accountCommitment"]!,
      "transaction_version": 5,
      "consensus_branch_id": 0,
      "expiry_height": 1,
      "scope": ["kind": "single"],
      "effect_hash": expected["effectHash"]!,
      "shielded_sighash": expected["shieldedSighash"]!,
      "inputs": [["pool": "orchard", "action_index": 0, "value_zat": 10_001,
        "nullifier": String(repeating: "11", count: 32), "randomized_key": String(repeating: "22", count: 32),
        "authorization": "required", "address_source": "standard"]],
      "outputs": [["pool": "orchard"]],
      "opaque_zero_outputs": [],
      "pool_balances": [["pool": "orchard"]],
      "fee_zat": 10_000,
      "conventional_fee_zat": 10_000,
      "fee_overpay_zat": 0,
      "fee_above_standard": false,
      "change_index_unusual": false,
      "external_payment_zat": 1,
      "external_debit_zat": 10_001,
      "required_signatures": [["pool": "orchard"]],
      "action_counts": [["pool": "orchard"]],
      "resource_usage": ["signer_pczt_bytes": 1],
    ]
    mutate(&review)
    return try! JSONSerialization.data(withJSONObject: review)
  }

  private func review(_ binding: IOSSharedSpendBinding) -> IOSSharedSpendReview {
    let bytes = reviewBytes(binding)
    return bytes.withUnsafeBytes {
      IOSSharedSpendReview(
        bytes: UnsafeBufferPointer(start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count),
        binding: binding
      )!
    }
  }

  private func frames(_ binding: IOSSharedSpendBinding,
                      mutate: (inout [String: Any]) -> Void = { _ in }) -> IOSSharedSpendFrames? {
    let expected = binding.dictionary()!
    var value: [String: Any] = [
      "ok": true, "kind": "signingResponse", "protocolVersion": 1,
      "requestId": expected["requestId"]!,
      "accountCommitment": expected["accountCommitment"]!,
      "requestDigest": expected["requestDigest"]!,
      "reviewHash": expected["reviewHash"]!,
      "effectHash": expected["effectHash"]!,
      "frames": [["size": 21, "modules": String(repeating: "01", count: 220) + "0"]],
    ]
    mutate(&value)
    let data = try! JSONSerialization.data(withJSONObject: value)
    return data.withUnsafeBytes {
      IOSSharedSpendFrames(
        bytes: UnsafeBufferPointer(start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count),
        binding: binding
      )
    }
  }


  private func scan(seed: UInt8 = 1, status: UInt32 = 0,
                    unique: UInt32 = 0, expected: UInt32 = 0) -> VaultSpendScanResult {
    var result = VaultSpendScanResult()
    result.status = status
    result.unique_fragments = unique
    result.expected_fragments = expected
    _ = withUnsafeMutableBytes(of: &result.handle) { $0.initializeMemory(as: UInt8.self, repeating: seed) }
    return result
  }

  private func resourceLimitScan(malformed: Bool = false) -> VaultSpendScanResult {
    var result = VaultSpendScanResult()
    result.status = 13
    if malformed {
      result.unique_fragments = 1
      _ = withUnsafeMutableBytes(of: &result.handle) {
        $0.initializeMemory(as: UInt8.self, repeating: 3)
      }
    }
    return result
  }

  private func unsupportedAddressScan() -> VaultSpendScanResult {
    var result = VaultSpendScanResult()
    result.status = 19
    return result
  }

  private func consensusBranchExpiryScan() -> VaultSpendScanResult {
    var result = VaultSpendScanResult()
    result.status = 20
    return result
  }

  private func phase(_ value: UInt32, remainingMs: UInt32 = 42_000) -> VaultSpendPhaseResult {
    VaultSpendPhaseResult(
      status: 0, phase: value, lifetime_kind: IOSQrLifetime.timedTag,
      remaining_ms: remainingMs)
  }

  private func token(_ seed: UInt8 = 9) -> VaultNativeToken {
    var value = VaultNativeToken()
    _ = withUnsafeMutableBytes(of: &value) {
      $0.initializeMemory(as: UInt8.self, repeating: seed)
    }
    return value
  }

  private func roundScan(_ seed: UInt8, state: UInt32 = 0,
                         unique: UInt32 = 0, expected: UInt32 = 0,
                         lifetimeKind: UInt32 = IOSQrLifetime.timedTag,
                         remainingMs: UInt32 = 42_000) -> VaultRoundScanResult {
    var value = VaultRoundScanResult()
    value.status = [UInt32(1), 2].contains(state) ? 4 : 0
    value.scan = token(seed)
    value.unique_fragments = unique
    value.expected_fragments = expected
    value.lifetime_kind = lifetimeKind
    value.remaining_ms = remainingMs
    value.frame_state = state
    return value
  }

  private func roundHidden(_ seed: UInt8,
                           lifetimeKind: UInt32 = IOSQrLifetime.timedTag,
                           remainingMs: UInt32 = 40_000) -> VaultRoundHiddenResult {
    var value = VaultRoundHiddenResult()
    value.status = 0
    value.hidden = token(seed)
    value.lifetime_kind = lifetimeKind
    value.remaining_ms = remainingMs
    return value
  }

  private func roundReplay(_ seed: UInt8,
                           lifetimeKind: UInt32 = IOSQrLifetime.timedTag,
                           remainingMs: UInt32 = 38_000) -> VaultRoundHiddenAcknowledgeResult {
    var value = VaultRoundHiddenAcknowledgeResult()
    value.status = 0
    value.outcome = 2
    value.response.display = token(seed)
    value.response.acknowledgement = token(seed &+ 1)
    value.lifetime_kind = lifetimeKind
    value.remaining_ms = remainingMs
    return value
  }

  private func roundReviewed(_ seed: UInt8, outcome: UInt32 = 1,
                             lifetimeKind: UInt32 = IOSQrLifetime.timedTag,
                             remainingMs: UInt32 = 38_000) -> VaultRoundHiddenAcknowledgeResult {
    var value = VaultRoundHiddenAcknowledgeResult()
    value.status = 0
    value.outcome = outcome
    value.review = token(seed)
    value.request_retire = token(seed &+ 1)
    value.terminal_cancel = token(seed &+ 2)
    value.lifetime_kind = lifetimeKind
    value.remaining_ms = remainingMs
    return value
  }

  private func roundHiddenFailure(_ status: UInt32) -> VaultRoundHiddenAcknowledgeResult {
    var value = VaultRoundHiddenAcknowledgeResult()
    value.status = status
    return value
  }

  private func roundScanFailure(_ status: UInt32) -> VaultRoundScanResult {
    var value = VaultRoundScanResult()
    value.status = status
    return value
  }

  private func roundLifetime(_ remainingMs: UInt32 = 36_000,
                             now: TimeInterval = IOSMonotonicClock.now()) -> IOSQrLifetime {
    .timed(deadline: now + TimeInterval(remainingMs) / 1_000)
  }

  private func roundReview(
    operationId: String, roundIndex: Int = 1, fragmentCount: Int = 1,
    canonicalBytes: Int = 1
  ) -> IOSSigningRoundReview {
    let approvalBinding = [UInt8](repeating: 7, count: 32)
    let digest = String(repeating: "ab", count: 32)
    let memberBinding = binding(seed: 55)
    var member = try! JSONSerialization.jsonObject(
      with: reviewBytes(memberBinding)
    ) as! [String: Any]
    member["schema_version"] = 3
    member["transparent_inputs"] = [Any]()
    let value: [String: Any] = [
      "schema_version": 2, "profile": "signing_round_v1", "purpose": "payment",
      "operation_id": operationId, "manifest_digest": digest,
      "round_index": roundIndex, "roundCount": roundIndex + 2, "first_ordinal": roundIndex, "end_ordinal": roundIndex + 1,
      "expected_prefix_digest": roundIndex == 0 ? NSNull() : digest,
      "projected_prefix_digest": digest,
      "final_round": false, "review_binding": IOSSharedSpendBinding.hex(approvalBinding),
      "projected_response_geometry": [
        "canonical_bytes": canonicalBytes, "fragment_count": fragmentCount,
        "max_qr_side": NSNull(), "qr_payload_bytes": NSNull(),
      ],
      "content": [
      "fee_zat": 10_000, "fee_above_standard": false, "change_index_unusual": false, "total_leaving_zat": 10_001,
      "pools": [[
        "pool": "orchard", "input_zat": 10_001, "owned_output_zat": 0,
        "external_output_zat": 1, "net_zat": "10001",
      ]],
      "verified_intermediates": [],
      "members": [["global_ordinal": roundIndex, "change_index_unusual": false, "review": member]],
      ],
    ]
    let data = try! JSONSerialization.data(withJSONObject: value)
    return data.withUnsafeBytes {
      IOSSigningRoundReview(bytes: UnsafeBufferPointer(
        start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count
      ), binding: approvalBinding)!
    }
  }

  private func votingRoundProjection() -> [String: Any] {
    let digest = String(repeating: "12", count: 32)
    let receiver = String(repeating: "13", count: 43)
    func member(_ ordinal: Int) -> [String: Any] {
      [
        "global_ordinal": ordinal,
        "review": [
          "schema_version": 2, "request_id": digest, "request_digest": digest,
          "review_hash": digest, "network": IOSVaultNetwork.selected.label,
          "account_commitment": digest, "consensus_branch_id": 1,
          "round_id": digest, "round_name": "Public synthetic round",
          "snapshot_height": 3_500_000,
          "raw_amount_zat": 19_000_000, "delegated_amount_zat": 12_500_000,
          "ballot_count": 1, "hotkey_address": "utest1publicsynthetic",
          "hotkey_receiver": receiver, "effect_hash": digest,
          "shielded_sighash": digest, "context_digest": digest,
          "required_signatures": [["pool": "ironwood", "action_index": 0]],
        ] as [String: Any],
      ]
    }
    return [
      "schema_version": 2, "profile": "signing_round_v1",
      "purpose": "voting_delegation", "operation_id": digest,
      "manifest_digest": digest, "round_index": 0, "roundCount": 1, "first_ordinal": 0,
      "end_ordinal": 2, "expected_prefix_digest": NSNull(),
      "projected_prefix_digest": digest, "final_round": true,
      "review_binding": digest,
      "projected_response_geometry": [
        "canonical_bytes": 500, "fragment_count": 2,
        "max_qr_side": NSNull(), "qr_payload_bytes": NSNull(),
      ],
      "content": [
        "round_id": digest, "round_name": "Public synthetic round",
        "snapshot_height": 3_500_000,
        "hotkey_address": "utest1publicsynthetic", "hotkey_receiver": receiver,
        "raw_amount_zat": 38_000_000, "delegated_amount_zat": 25_000_000,
        "ballot_count": 2, "members": [member(0), member(1)],
      ] as [String: Any],
    ]
  }

  private func parseVotingRound(_ value: [String: Any]) -> IOSSigningRoundReview? {
    let data = try! JSONSerialization.data(withJSONObject: value)
    return data.withUnsafeBytes {
      IOSSigningRoundReview(bytes: UnsafeBufferPointer(
        start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count
      ), binding: [UInt8](repeating: 0x12, count: 32))
    }
  }

  private func acceptsOnlyIntegerNumberTokens(_ source: String) -> Bool {
    Data(source.utf8).withUnsafeBytes {
      IOSSigningRoundReview.hasOnlyIntegerNumberTokens(UnsafeBufferPointer(
        start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count
      ))
    }
  }

  // Structurally aligned saved DTO; retained hashes are historical values,
  // not a new native PCZT validation receipt. See z3-z4-projection-provenance.json.
  private func rustSchemaTwoRoundFixture() -> (review: [String: Any], binding: [UInt8]) {
    let url = try! XCTUnwrap(
      Bundle(for: Self.self).url(forResource: "round-review-schema2", withExtension: "json")
    )
    let review = try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    let hex = review["review_binding"] as! String
    let binding = stride(from: 0, to: hex.count, by: 2).map { offset -> UInt8 in
      let start = hex.index(hex.startIndex, offsetBy: offset)
      let end = hex.index(start, offsetBy: 2)
      return UInt8(hex[start..<end], radix: 16)!
    }
    return (review, binding)
  }

  private func parseRustSchemaTwoRound(
    _ review: [String: Any], binding: [UInt8]
  ) -> IOSSigningRoundReview? {
    let data = try! JSONSerialization.data(withJSONObject: review)
    return data.withUnsafeBytes {
      IOSSigningRoundReview(bytes: UnsafeBufferPointer(
        start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count
      ), binding: binding)
    }
  }

  private func mutateVotingMember(
    _ value: inout [String: Any], index: Int = 0,
    _ mutate: (inout [String: Any]) -> Void
  ) {
    var content = value["content"] as! [String: Any]
    var members = content["members"] as! [[String: Any]]
    var envelope = members[index]
    var review = envelope["review"] as! [String: Any]
    mutate(&review)
    envelope["review"] = review
    members[index] = envelope
    content["members"] = members
    value["content"] = content
  }

  private func roundFrameEnvelope(
    roundIndex: Int = 0, frameCount: Int = 1, maxSide: Int = 21,
    canonicalBytes: Int = 1
  ) -> [String: Any] {
    let digest = String(repeating: "ab", count: 32)
    return [
      "ok": true, "kind": "signingRoundResponse", "protocolVersion": 1,
      "operationId": digest, "roundIndex": roundIndex, "roundDigest": digest,
      "aggregateReviewHash": String(repeating: "07", count: 32), "acceptedPrefixDigest": digest,
      "itemCount": 1, "canonicalBytes": canonicalBytes,
      "frameCount": frameCount, "maxSide": maxSide,
    ]
  }

  private func parseRoundFrames(_ value: [String: Any]) -> IOSSigningRoundMetadata? {
    let data = try! JSONSerialization.data(withJSONObject: value)
    return data.withUnsafeBytes {
      IOSSigningRoundMetadata(bytes: UnsafeBufferPointer(
        start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count
      ))
    }
  }

  private func roundFrames(
    roundIndex: Int = 0, frameCount: Int = 1, maxSide: Int = 21,
    canonicalBytes: Int = 1
  ) -> IOSSigningRoundMetadata {
    parseRoundFrames(roundFrameEnvelope(
      roundIndex: roundIndex, frameCount: frameCount, maxSide: maxSide,
      canonicalBytes: canonicalBytes
    ))!
  }

  func testBindingRequiresAllSevenExactFieldsAndErasesSource() {
    var native = VaultSpendBinding()
    withUnsafeMutableBytes(of: &native) { bytes in
      for index in bytes.indices { bytes[index] = UInt8(index / 32 + 1) }
    }
    let owner = IOSSharedSpendBinding(taking: &native)
    XCTAssertTrue(withUnsafeBytes(of: native) { $0.allSatisfy { $0 == 0 } })
    let exact = owner.dictionary()!
    XCTAssertEqual(Set(exact.keys), Set(IOSSharedSpendBinding.fieldNames))
    XCTAssertTrue(owner.matches(exact))
    var missing = exact; missing.removeValue(forKey: "shieldedSighash")
    XCTAssertFalse(owner.matches(missing))
    var extra = exact; extra["approved"] = "true"
    XCTAssertFalse(owner.matches(extra))
  }

  func testIndependentBatchBindingHasExactNinetySixByteShapeAndErasesSource() {
    XCTAssertEqual(MemoryLayout<VaultNativeBatchBinding>.size, 96)
    var native = VaultNativeBatchBinding()
    withUnsafeMutableBytes(of: &native) { bytes in
      for index in bytes.indices { bytes[index] = UInt8(index / 32 + 1) }
    }
    let owner = IOSSharedSpendBinding(taking: &native)
    XCTAssertTrue(withUnsafeBytes(of: native) { $0.allSatisfy { $0 == 0 } })
    let exact = owner.dictionary()!
    XCTAssertEqual(Set(exact.keys), ["profile", "handle", "batchDigest", "reviewHash"])
    XCTAssertEqual(exact["profile"], "independent_transaction_batch_v1")
    XCTAssertTrue(owner.matches(exact))
    var ordinary = binding().dictionary()!
    ordinary["profile"] = "independent_transaction_batch_v1"
    XCTAssertFalse(owner.matches(ordinary))
  }

  func testSigningRoundFramesParseAuthoritativeNativeCamelCaseOnly() {
    let parsed = parseRoundFrames(roundFrameEnvelope(roundIndex: 2))
    XCTAssertEqual(parsed?.operationId, String(repeating: "ab", count: 32))
    XCTAssertEqual(parsed?.roundIndex, 2)
    XCTAssertEqual(parsed?.count, 1)
    XCTAssertEqual(parsed?.identity.maxSide, 21)
    XCTAssertEqual(parsed?.identity.canonicalBytes, 1)

    var legacy = roundFrameEnvelope(roundIndex: 2)
    for (native, legacyName) in [
      ("protocolVersion", "protocol_version"),
      ("operationId", "operation_id"),
      ("roundIndex", "round_index"),
      ("roundDigest", "round_digest"),
      ("aggregateReviewHash", "aggregate_review_hash"),
      ("acceptedPrefixDigest", "accepted_prefix_digest"),
      ("itemCount", "item_count"),
    ] {
      legacy[legacyName] = legacy.removeValue(forKey: native)
    }
    XCTAssertNil(parseRoundFrames(legacy))
  }

  func testSigningRoundMetadataRejectsOldFramesAndEveryMalformedGeometryField() {
    let exact = roundFrameEnvelope()
    XCTAssertEqual(exact.count, 12)
    for key in exact.keys { var value = exact; value.removeValue(forKey: key); XCTAssertNil(parseRoundFrames(value), key) }
    for (key, bad): (String, Any) in [
      ("ok", 1), ("kind", "signingResponse"), ("protocolVersion", true),
      ("roundIndex", -1), ("roundIndex", 1.5), ("roundIndex", UInt64(UInt32.max) + 1),
      ("itemCount", 0), ("itemCount", 41), ("canonicalBytes", 0), ("canonicalBytes", 70 * 1024 + 1),
      ("frameCount", 0), ("frameCount", 33), ("frameCount", true), ("frameCount", 1.5),
      ("maxSide", 20), ("maxSide", 22), ("maxSide", 121), ("maxSide", "21"),
      ("roundDigest", String(repeating: "AB", count: 32)), ("acceptedPrefixDigest", NSNull()),
    ] { var value = exact; value[key] = bad; XCTAssertNil(parseRoundFrames(value), "\(key): \(bad)") }
    var eager = exact; eager["frames"] = [["size":21,"modules":String(repeating:"0",count:441)]]
    XCTAssertNil(parseRoundFrames(eager))
    var maximum = exact; maximum["frameCount"] = 32; maximum["maxSide"] = 117; maximum["canonicalBytes"] = 70 * 1024
    XCTAssertNotNil(parseRoundFrames(maximum))
    XCTAssertTrue(parseRoundFrames(exact)!.matches(roundReview(operationId:String(repeating:"ab",count:32),roundIndex:0)))
    var wrong = exact; wrong["aggregateReviewHash"] = String(repeating:"00",count:32)
    XCTAssertFalse(parseRoundFrames(wrong)!.matches(roundReview(operationId:String(repeating:"ab",count:32),roundIndex:0)))
    wrong = exact; wrong["acceptedPrefixDigest"] = String(repeating:"00",count:32)
    XCTAssertFalse(parseRoundFrames(wrong)!.matches(roundReview(operationId:String(repeating:"ab",count:32),roundIndex:0)))
  }

  func testSigningRoundRustSchemaTwoFixtureAndDerivedResponseBounds() {
    let fixture = rustSchemaTwoRoundFixture()
    XCTAssertNotNil(
      parseRustSchemaTwoRound(fixture.review, binding: fixture.binding),
      "The current JSON fixture preserves the standard-input native binding baseline."
    )

    var derivedAtLimit = fixture.review
    var geometry = derivedAtLimit["projected_response_geometry"] as! [String: Any]
    geometry["fragment_count"] = 32
    derivedAtLimit["projected_response_geometry"] = geometry
    let reviewAtLimit = try! XCTUnwrap(
      parseRustSchemaTwoRound(derivedAtLimit, binding: fixture.binding)
    )

    var finalAtLimit = roundFrameEnvelope(
      frameCount: 32, maxSide: 117, canonicalBytes: geometry["canonical_bytes"] as! Int
    )
    finalAtLimit["operationId"] = derivedAtLimit["operation_id"]
    finalAtLimit["aggregateReviewHash"] = derivedAtLimit["review_binding"]
    finalAtLimit["acceptedPrefixDigest"] = derivedAtLimit["projected_prefix_digest"]
    let metadataAtLimit = try! XCTUnwrap(parseRoundFrames(finalAtLimit))
    XCTAssertTrue(metadataAtLimit.matches(reviewAtLimit))

    var derivedOneOver = derivedAtLimit
    geometry["fragment_count"] = 33
    derivedOneOver["projected_response_geometry"] = geometry
    XCTAssertNil(parseRustSchemaTwoRound(derivedOneOver, binding: fixture.binding))

    var wrongProjection = finalAtLimit
    wrongProjection["frameCount"] = 31
    XCTAssertFalse(try! XCTUnwrap(parseRoundFrames(wrongProjection)).matches(reviewAtLimit))
    wrongProjection = finalAtLimit
    wrongProjection["canonicalBytes"] = (geometry["canonical_bytes"] as! Int) + 1
    XCTAssertFalse(try! XCTUnwrap(parseRoundFrames(wrongProjection)).matches(reviewAtLimit))

    var wrongSide = finalAtLimit
    wrongSide["maxSide"] = 121
    XCTAssertNil(parseRoundFrames(wrongSide))
  }

  func testSigningRoundIndexedCFrameChecksASCIIShapeLifetimeAndDisposesOnce() {
    var envelope=roundFrameEnvelope();envelope["frameCount"]=32;envelope["maxSide"]=117
    let metadata=parseRoundFrames(envelope)!.identity
    func check(
      _ index:Int, mutate:(inout VaultRoundFrameResult)->Void = {_ in},
      lifetime: IOSQrLifetime = .timed(deadline: 103), expect:IOSVaultFailure?=nil
    ) {
      let bytes=UnsafeMutablePointer<UInt8>.allocate(capacity:117*117)
      bytes.initialize(repeating:0x31,count:117*117)
      var native=VaultRoundFrameResult(status:0,modules:VaultMobileBuffer(data:bytes,len:117*117),
        index:UInt32(index),frame_count:32,side:117,lifetime_kind:1,remaining_ms:5000)
      mutate(&native)
      var frees=0
      let buffer=IOSSigningRoundFrameBuffer(native,free:{owned in
        frees+=1;XCTAssertEqual(owned.data,bytes);bytes.update(repeating:0,count:117*117);bytes.deallocate()
      })
      let result=buffer.copy(index:index,metadata:metadata,lifetime:lifetime,now:100)
      if let expect {XCTAssertEqual(result.failure,expect)}
      else {
        let (frame,lifetime)=try! result.get()
        XCTAssertEqual(frame.typedData()?.data,Data(repeating:0x31,count:117*117))
        XCTAssertEqual(lifetime,.timed(deadline:103),"An observation cannot extend the original response")
        frame.close();XCTAssertNil(frame.string())
      }
      buffer.close();buffer.close();XCTAssertEqual(frees,1)
      XCTAssertEqual(buffer.copy(index:index,metadata:metadata,lifetime:.untimed,now:100).failure,.native)
    }
    for index in [0,15,31] {check(index)}
    check(32,expect:.native)
    check(0,mutate:{$0.index=1},expect:.native)
    check(0,mutate:{$0.frame_count=31},expect:.native)
    check(0,mutate:{$0.side=113},expect:.native)
    check(0,mutate:{$0.side=121},expect:.native)
    check(0,mutate:{$0.modules.len-=1},expect:.native)
    check(0,mutate:{$0.modules.data![0]=1},expect:.native)
    check(0,mutate:{$0.lifetime_kind=2;$0.remaining_ms=0},expect:.native)
    check(0,lifetime:.timed(deadline:100),expect:.native)
    check(0,mutate:{$0.status=5},expect:.native)
    for (status,error):(UInt32,IOSVaultFailure) in [(5,.expired),(9,.storage),(11,.networkMismatch),(13,.resourceLimit),(20,.consensusBranchExpiry),(21,.oneTimeAddressVerificationDisabled)] {
      var failure=VaultRoundFrameResult();failure.status=status
      let buffer=IOSSigningRoundFrameBuffer(failure,free:{XCTAssertNil($0.data);XCTAssertEqual($0.len,0)})
      XCTAssertEqual(buffer.copy(index:0,metadata:metadata,lifetime:.untimed,now:100).failure,error)
      buffer.close()
    }
  }

  func testSigningRoundReviewRequiresConsistentRoundCount() {
    let exact=votingRoundProjection()
    XCTAssertNotNil(parseVotingRound(exact))
    var fortyOne=exact;fortyOne["roundCount"]=41;fortyOne["final_round"]=false
    XCTAssertNotNil(parseVotingRound(fortyOne))
    for bad:Any in [0,UInt64(UInt32.max)+1,true,1.5,"1",NSNull()] {
      var value=exact;value["roundCount"]=bad;XCTAssertNil(parseVotingRound(value))
    }
    var missing=exact;missing.removeValue(forKey:"roundCount");XCTAssertNil(parseVotingRound(missing))
    var snakeCase=exact;snakeCase["round_count"]=snakeCase.removeValue(forKey:"roundCount");XCTAssertNil(parseVotingRound(snakeCase))
    var wrongFinal=exact;wrongFinal["final_round"]=false;XCTAssertNil(parseVotingRound(wrongFinal))
    var atEnd=exact;atEnd["round_index"]=1;XCTAssertNil(parseVotingRound(atEnd))
  }

  func testSigningRoundReviewEnforcesRustFortyMemberLimit() {
    func projection(memberCount: Int) -> [String: Any] {
      var value = votingRoundProjection()
      var content = value["content"] as! [String: Any]
      let template = (content["members"] as! [[String: Any]])[0]
      content["members"] = (0..<memberCount).map { ordinal in
        var member = template
        member["global_ordinal"] = ordinal
        return member
      }
      content["raw_amount_zat"] = 19_000_000 * memberCount
      content["delegated_amount_zat"] = 12_500_000 * memberCount
      content["ballot_count"] = memberCount
      value["end_ordinal"] = memberCount
      value["content"] = content
      return value
    }

    XCTAssertNotNil(parseVotingRound(projection(memberCount: 40)))
    XCTAssertNil(parseVotingRound(projection(memberCount: 41)))
  }

  func testSigningRoundProgressAcceptsIndependentNativeBounds() {
    onMain {
      func accepted(unique: UInt32, expected: UInt32) -> Bool {
        let id = String(repeating: "a", count: 64)
        let gate = IOSVaultStorageGate()
        let owner = try! gate.reserveOwner()
        let coordinator = IOSSigningRoundCoordinator(
          foreground: { true },
          acknowledge: { _, _ in }, review: { _, _, _, _ in },
          finish: { _, _, _, _, _, _ in }, redisplay: { _, _, _, _, _ in },
          frame: { _, _, _, _, _, _, _, done in done(.failure(.unavailable)) },
          cancelIntake: { _ in 0 }, concealRequest: { _ in 0 }, terminalCancel: { _ in 0 },
          clearCamera: { _ in }, makeAlias: { String(repeating: "1", count: 64) },
          event: { _ in }
        )
        let adopted = try! coordinator.adopt(
          id: id, begin: roundScan(10), storageOwner: owner
        ).get()
        return coordinator.acceptFrame(
          roundScan(10, state: 1, unique: unique, expected: expected),
          handle: adopted.handle
        ) != nil
      }

      XCTAssertFalse(accepted(unique: 0, expected: 180))
      XCTAssertFalse(accepted(unique: 181, expected: 0))
      XCTAssertFalse(accepted(unique: 0, expected: 0))
      XCTAssertTrue(accepted(unique: 181, expected: 180))
      XCTAssertTrue(accepted(unique: 512, expected: 180))
      XCTAssertFalse(accepted(unique: 513, expected: 180))
      XCTAssertFalse(accepted(unique: 512, expected: 181))
    }
  }

  func testSigningRoundUnifiedAdoptionUsesIndependentProgressBounds() {
    onMain {
      func accepted(unique: UInt32, expected: UInt32) -> Bool {
        let gate = IOSVaultStorageGate()
        let coordinator = IOSSigningRoundCoordinator(
          now: { 100 }, foreground: { true },
          acknowledge: { _, _ in }, review: { _, _, _, _ in },
          finish: { _, _, _, _, _, _ in }, redisplay: { _, _, _, _, _ in },
          frame: { _, _, _, _, _, _, _, done in done(.failure(.unavailable)) },
          cancelIntake: { _ in 0 }, concealRequest: { _ in 0 }, terminalCancel: { _ in 0 },
          clearCamera: { _ in }, makeAlias: { String(repeating: "1", count: 64) },
          event: { _ in }
        )
        let result = coordinator.adoptUnified(
          id: String(repeating: "a", count: 64),
          result: roundScan(10, state: 1, unique: unique, expected: expected),
          originalLifetime: .timed(deadline: 200), storageOwner: try! gate.reserveOwner(),
          selectedHandle: String(repeating: "1", count: 64), stopped: nil,
          registerCamera: { _ in true }, cameraStoppedNative: { _ in self.roundHidden(11) }
        )
        if case .success(let adoption) = result {
          XCTAssertEqual(adoption.session["signingRound"] as? Bool, true)
          XCTAssertEqual(adoption.session["stagedFinalCandidate"] as? Bool, false)
          return true
        }
        return false
      }

      XCTAssertFalse(accepted(unique: 0, expected: 180))
      XCTAssertFalse(accepted(unique: 181, expected: 0))
      XCTAssertFalse(accepted(unique: 0, expected: 0))
      XCTAssertTrue(accepted(unique: 181, expected: 180))
      XCTAssertTrue(accepted(unique: 512, expected: 180))
      XCTAssertFalse(accepted(unique: 513, expected: 180))
      XCTAssertFalse(accepted(unique: 512, expected: 181))
    }
  }

  func testSharedSpendUnifiedAdoptionUsesSingleAndBatchFragmentBounds() {
    onMain {
      func accepted(profile: UInt32, unique: UInt32, expected: UInt32) -> Bool {
        let gate = IOSVaultStorageGate()
        var nativePhase = UInt32(2)
        let coordinator = IOSSharedSpendCoordinator(
          now: { 100 }, inspectPhase: { _ in self.phase(nativePhase) },
          inspectProfile: { _ in profile }, foreground: { true },
          review: { _, _, _, _ in }, finish: { _, _, _, _ in },
          render: { _, _, _, _, _, _ in },
          abortHandle: { _ in 0 }, abortLease: { _ in 0 },
          abortBatchLease: { _ in 0 }, clearCamera: { _ in }, event: { _ in }
        )
        let neutralHandle = String(repeating: "f", count: 64)
        let stopped = IOSUnifiedCaptureStop(
          handle: neutralHandle,
          admission: IOSCameraAdmission(
            token: 1, viewId: 1, handle: neutralHandle, generation: 1, purpose: .unified
          )
        )
        let id = String(repeating: profile == 1 ? "a" : "b", count: 64)
        let result = coordinator.adoptUnified(
          id: id, result: scan(seed: UInt8(profile), unique: unique, expected: expected),
          originalLifetime: .timed(deadline: 200), storageOwner: try! gate.reserveOwner(),
          stopped: stopped, registerCamera: { _ in false },
          cameraStoppedNative: { _ in nativePhase = 3; return 0 }
        )
        guard case .success = result else { return false }
        XCTAssertTrue(coordinator.cancel(id: id))
        coordinator.acknowledgeConcealed(id: id, displayId: nil) { _ = try? $0.get() }
        return true
      }

      for profile in [UInt32(1), 4] {
        XCTAssertTrue(accepted(profile: profile, unique: 128, expected: 128))
        XCTAssertTrue(accepted(profile: profile, unique: 256, expected: 128))
        XCTAssertFalse(accepted(profile: profile, unique: 256, expected: 129))
        XCTAssertFalse(accepted(profile: profile, unique: 257, expected: 128))
      }
    }
  }

  func testSharedSpendUnifiedAdoptionKeepsActualHandleAndStopBoundary() {
    onMain {
      func coordinator(
        nativePhase: @escaping () -> UInt32,
        profile: @escaping () -> UInt32,
        events: @escaping ([String: Any]) -> Void
      ) -> IOSSharedSpendCoordinator {
        IOSSharedSpendCoordinator(
          now: { 100 }, inspectPhase: { _ in self.phase(nativePhase()) },
          inspectProfile: { _ in profile() }, foreground: { true },
          review: { _, _, _, _ in }, finish: { _, _, _, _ in },
          render: { _, _, _, _, _, _ in },
          abortHandle: { _ in 0 }, abortLease: { _ in 0 },
          abortBatchLease: { _ in 0 }, clearCamera: { _ in }, event: events
        )
      }

      var phase = UInt32(1)
      var profile = UInt32(1)
      var events: [[String: Any]] = []
      let progressCoordinator = coordinator(
        nativePhase: { phase }, profile: { profile }, events: { events.append($0) }
      )
      let progressGate = IOSVaultStorageGate()
      let progress = progressCoordinator.adoptUnified(
        id: String(repeating: "a", count: 64),
        result: scan(seed: 10, status: 4, unique: 1, expected: 2),
        originalLifetime: .timed(deadline: 200),
        storageOwner: try! progressGate.reserveOwner(), stopped: nil,
        registerCamera: { _ in XCTFail("An open transferred camera is not re-registered"); return false },
        cameraStoppedNative: { _ in XCTFail("Progress is not CLOSED"); return 9 }
      )
      let progressValue = try! progress.get()
      let actualHandle = String(repeating: "0a", count: 32)
      XCTAssertEqual(progressValue.session["handle"] as? String, actualHandle)
      XCTAssertEqual(progressValue.session["signingRound"] as? Bool, false)
      XCTAssertEqual(progressValue.requestState, "scanning")
      XCTAssertTrue(progressCoordinator.owns(
        id: String(repeating: "a", count: 64), handle: actualHandle
      ))
      XCTAssertTrue(progressCoordinator.cancel(id: String(repeating: "a", count: 64)))
      XCTAssertTrue(progressCoordinator.owns(
        id: String(repeating: "a", count: 64), handle: actualHandle
      ), "retirement still owns cancellation join identity")
      progressCoordinator.acknowledgeConcealed(
        id: String(repeating: "a", count: 64), displayId: nil
      ) { _ = try? $0.get() }

      phase = 2
      profile = 4
      events.removeAll()
      let readyCoordinator = coordinator(
        nativePhase: { phase }, profile: { profile }, events: { events.append($0) }
      )
      let neutralHandle = String(repeating: "f", count: 64)
      let admission = IOSCameraAdmission(
        token: 1, viewId: 1, handle: neutralHandle, generation: 1, purpose: .unified
      )
      let stopped = IOSUnifiedCaptureStop(handle: neutralHandle, admission: admission)
      let readyGate = IOSVaultStorageGate()
      let ready = readyCoordinator.adoptUnified(
        id: String(repeating: "b", count: 64),
        result: scan(seed: 11, unique: 2, expected: 2),
        originalLifetime: .timed(deadline: 200),
        storageOwner: try! readyGate.reserveOwner(), stopped: stopped,
        registerCamera: { _ in XCTFail("CLOSED capture is transferred, not re-registered"); return false },
        cameraStoppedNative: { _ in phase = 3; return 0 }
      )
      let readyValue = try! ready.get()
      XCTAssertEqual(readyValue.requestState, "scanReady")
      XCTAssertEqual(readyValue.session["handle"] as? String, String(repeating: "0b", count: 32))
      XCTAssertEqual(readyValue.session["signingRound"] as? Bool, false)
      XCTAssertTrue(events.isEmpty, "Unified adoption publishes only through its caller")
      XCTAssertTrue(readyCoordinator.cancel(id: String(repeating: "b", count: 64)))
      readyCoordinator.acknowledgeConcealed(
        id: String(repeating: "b", count: 64), displayId: nil
      ) { _ = try? $0.get() }
    }
  }

  func testSharedSpendUnifiedAdoptionKeepsCanonicalUnsupportedFailuresTyped() {
    onMain {
      for (status, expected): (UInt32, IOSVaultFailure) in [
        (22, .unsupportedRequest), (23, .unsupportedVersion),
      ] {
        let gate = IOSVaultStorageGate()
        let coordinator = IOSSharedSpendCoordinator(
          inspectPhase: { _ in self.phase(1) }, foreground: { true },
          review: { _, _, _, _ in XCTFail() }, finish: { _, _, _, _ in XCTFail() },
          render: { _, _, _, _, _, _ in XCTFail() },
          abortHandle: { _ in 0 }, abortLease: { _ in 0 },
          abortBatchLease: { _ in 0 }, clearCamera: { _ in }, event: { _ in }
        )
        var canonical = VaultSpendScanResult()
        canonical.status = status
        let canonicalOwner = try! gate.reserveOwner()
        XCTAssertEqual(
          coordinator.adoptUnified(
            id: String(repeating: "c", count: 64), result: canonical,
            originalLifetime: .untimed, storageOwner: canonicalOwner,
            stopped: nil, registerCamera: { _ in false }, cameraStoppedNative: { _ in 9 }
          ).failure,
          expected
        )
        canonicalOwner.close()
        var malformed = canonical
        malformed.handle = token(9)
        let malformedOwner = try! gate.reserveOwner()
        XCTAssertEqual(
          coordinator.adoptUnified(
            id: String(repeating: "d", count: 64), result: malformed,
            originalLifetime: .untimed, storageOwner: malformedOwner,
            stopped: nil, registerCamera: { _ in false }, cameraStoppedNative: { _ in 9 }
          ).failure,
          .native
        )
        malformedOwner.close()
      }
    }
  }

  func testSigningRoundReviewAcceptsVotingPerBundleFloorAndPublicIdentity() {
    var value = votingRoundProjection()
    var geometry = value["projected_response_geometry"] as! [String: Any]
    geometry["canonical_bytes"] = 70 * 1024
    value["projected_response_geometry"] = geometry
    let parsed = parseVotingRound(value)
    XCTAssertEqual(parsed?.review["purpose"] as? String, "voting_delegation")
    let content = parsed?.review["content"] as? [String: Any]
    XCTAssertEqual(content?["raw_amount_zat"] as? Int, 38_000_000)
    XCTAssertEqual(content?["delegated_amount_zat"] as? Int, 25_000_000)
    XCTAssertEqual(content?["ballot_count"] as? Int, 2)
    XCTAssertEqual((content?["hotkey_receiver"] as? String)?.count, 86)
  }

  func testSigningRoundVotingReviewRequiresExactRootContentAndMemberKeys() {
    var extraRoot = votingRoundProjection(); extraRoot["private_context"] = []
    XCTAssertNil(parseVotingRound(extraRoot))
    var missingRoot = votingRoundProjection(); missingRoot.removeValue(forKey: "manifest_digest")
    XCTAssertNil(parseVotingRound(missingRoot))

    var extraContent = votingRoundProjection()
    var content = extraContent["content"] as! [String: Any]
    content["real_notes"] = []
    extraContent["content"] = content
    XCTAssertNil(parseVotingRound(extraContent))
    var missingContent = votingRoundProjection()
    content = missingContent["content"] as! [String: Any]
    content.removeValue(forKey: "snapshot_height")
    missingContent["content"] = content
    XCTAssertNil(parseVotingRound(missingContent))

    var extraMember = votingRoundProjection()
    mutateVotingMember(&extraMember) { $0["pczt"] = "private" }
    XCTAssertNil(parseVotingRound(extraMember))
    var missingMember = votingRoundProjection()
    mutateVotingMember(&missingMember) { $0.removeValue(forKey: "context_digest") }
    XCTAssertNil(parseVotingRound(missingMember))

    var wrongPurpose = votingRoundProjection(); wrongPurpose["purpose"] = "payment"
    XCTAssertNil(parseVotingRound(wrongPurpose))
  }

  func testSigningRoundVotingReviewBindsMemberIdentityAndNetwork() {
    let mutations: [(String, Int, (inout [String: Any]) -> Void)] = [
      ("account", 1, { $0["account_commitment"] = String(repeating: "34", count: 32) }),
      ("branch", 1, { $0["consensus_branch_id"] = 2 }),
      ("round", 1, { $0["round_id"] = String(repeating: "34", count: 32) }),
      ("title", 1, { $0["round_name"] = "Another round" }),
      ("snapshot", 1, { $0["snapshot_height"] = 3_500_001 }),
      ("address", 1, { $0["hotkey_address"] = "utest1other" }),
      ("receiver", 1, { $0["hotkey_receiver"] = String(repeating: "14", count: 43) }),
      ("network", 1, { $0["network"] = IOSVaultNetwork.selected == .mainnet ? "testnet" : "mainnet" }),
    ]
    for (name, index, mutation) in mutations {
      var value = votingRoundProjection()
      mutateVotingMember(&value, index: index, mutation)
      XCTAssertNil(parseVotingRound(value), "accepted mismatched \(name)")
    }

    var shortReceiver = votingRoundProjection()
    var shortContent = shortReceiver["content"] as! [String: Any]
    shortContent["hotkey_receiver"] = String(repeating: "13", count: 42)
    shortReceiver["content"] = shortContent
    mutateVotingMember(&shortReceiver, index: 0) {
      $0["hotkey_receiver"] = String(repeating: "13", count: 42)
    }
    mutateVotingMember(&shortReceiver, index: 1) {
      $0["hotkey_receiver"] = String(repeating: "13", count: 42)
    }
    XCTAssertNil(parseVotingRound(shortReceiver))
  }

  func testSigningRoundVotingReviewRejectsArithmeticAndJSONTypeDrift() {
    var wrongAggregate = votingRoundProjection()
    var content = wrongAggregate["content"] as! [String: Any]
    content["delegated_amount_zat"] = 37_500_000
    wrongAggregate["content"] = content
    XCTAssertNil(parseVotingRound(wrongAggregate))

    var overflow = votingRoundProjection()
    content = overflow["content"] as! [String: Any]
    content["raw_amount_zat"] = NSNumber(value: Int64.max)
    overflow["content"] = content
    XCTAssertNil(parseVotingRound(overflow))

    let memberMutations: [(String, (inout [String: Any]) -> Void)] = [
      ("boolean ballot", { $0["ballot_count"] = true }),
      ("string snapshot", { $0["snapshot_height"] = "3500000" }),
      ("fractional ballots", { $0["raw_amount_zat"] = 24_999_999 }),
    ]
    for (name, mutation) in memberMutations {
      var value = votingRoundProjection()
      mutateVotingMember(&value, mutation)
      XCTAssertNil(parseVotingRound(value), "accepted \(name)")
    }

    let wire = String(data: try! JSONSerialization.data(
      withJSONObject: votingRoundProjection(), options: .sortedKeys
    ), encoding: .utf8)!
    let aggregate = "\"raw_amount_zat\":38000000"
    XCTAssertTrue(wire.contains(aggregate))
    for floating in ["\"raw_amount_zat\":38000000.0", "\"raw_amount_zat\":38e6", "\"raw_amount_zat\":38E6"] {
      let drifted = wire.replacingOccurrences(of: aggregate, with: floating)
      XCTAssertNil(Data(drifted.utf8).withUnsafeBytes {
        IOSSigningRoundReview(bytes: UnsafeBufferPointer(
          start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count
        ), binding: [UInt8](repeating: 0x12, count: 32))
      })
    }

    var unsafeTitle = votingRoundProjection()
    content = unsafeTitle["content"] as! [String: Any]
    content["round_name"] = "Public\nsynthetic round"
    unsafeTitle["content"] = content
    mutateVotingMember(&unsafeTitle, index: 0) { $0["round_name"] = "Public\nsynthetic round" }
    mutateVotingMember(&unsafeTitle, index: 1) { $0["round_name"] = "Public\nsynthetic round" }
    XCTAssertNil(parseVotingRound(unsafeTitle))

    var oversizedCanonical = votingRoundProjection()
    var geometry = oversizedCanonical["projected_response_geometry"] as! [String: Any]
    geometry["canonical_bytes"] = 70 * 1024 + 1
    oversizedCanonical["projected_response_geometry"] = geometry
    XCTAssertNil(parseVotingRound(oversizedCanonical))
  }

  func testSigningRoundIntegerTokenPreflightSkipsStringsAndChecksBoundaries() {
    XCTAssertTrue(acceptsOnlyIntegerNumberTokens("[0,-1,9223372036854775807]"))
    XCTAssertTrue(acceptsOnlyIntegerNumberTokens(#"{"text":"1.0 \"2e3\" \\ 4E5","value":1}"#))
    XCTAssertFalse(acceptsOnlyIntegerNumberTokens("[1.0]"))
    XCTAssertFalse(acceptsOnlyIntegerNumberTokens("[-1e0]"))
    XCTAssertFalse(acceptsOnlyIntegerNumberTokens("[1E+0]"))
  }


  func testRequestParsersRequireExactDisplayOwnershipShapes() {
    let id = String(repeating: "a", count: 64)
    let displayId = String(repeating: "b", count: 64)
    func frame(_ index: Any) -> [String: Any] {
      ["version": 1, "id": id, "displayId": displayId, "index": index]
    }
    XCTAssertEqual(IOSSharedSpendRequest.frame(frame(0))?.displayId, displayId)
    XCTAssertEqual(IOSSharedSpendRequest.frame(frame(11))?.index, 11)
    XCTAssertNil(IOSSharedSpendRequest.frame(frame(12)))
    XCTAssertEqual(IOSSigningRoundRequest.frame(frame(31))?.index, 31)
    XCTAssertNil(IOSSigningRoundRequest.frame(frame(32)))
    for malformed: Any in [true, 1.5, "1", -1] {
      XCTAssertNil(IOSSharedSpendRequest.frame(frame(malformed)))
      XCTAssertNil(IOSSigningRoundRequest.frame(frame(malformed)))
    }
    XCTAssertNil(IOSSharedSpendRequest.frame(["version": 1, "id": id, "index": 0]))
    XCTAssertNil(IOSSharedSpendRequest.frame([
      "version": 1, "id": id, "displayId": id.uppercased(), "index": 0,
    ]))
    XCTAssertNil(IOSSharedSpendRequest.frame([
      "version": 1, "id": id, "displayId": displayId, "index": 0, "extra": true,
    ]))
    XCTAssertNil(IOSSigningRoundRequest.frame(["version": 1, "id": id, "index": 31]))
    XCTAssertNil(IOSSigningRoundRequest.frame([
      "version": 1, "id": id, "displayId": displayId, "index": 31, "extra": true,
    ]))

    XCTAssertNil(IOSSharedSpendRequest.concealed(["version": 1, "id": id]))
    XCTAssertNil(IOSSharedSpendRequest.concealed([
      "version": 1, "id": id, "displayId": "short",
    ]))
    XCTAssertEqual(
      IOSSharedSpendRequest.concealed([
        "version": 1, "id": id, "displayId": displayId,
      ])?.displayId,
      displayId
    )
    XCTAssertNotNil(IOSSharedSpendRequest.concealed([
      "version": 1, "id": id, "displayId": NSNull(),
    ]))
    XCTAssertNil(IOSSharedSpendRequest.concealed([
      "version": 1, "id": id, "displayId": NSNull(), "extra": true,
    ]))
  }

  func testNativeBridgeResponseFrameRouterUsesTheAdmittedOwnerLimits() {
    let id = String(repeating: "a", count: 64)
    let displayId = String(repeating: "b", count: 64)
    func request(_ index: Int) -> [String: Any] {
      ["version": 1, "id": id, "displayId": displayId, "index": index]
    }
    var signingRoundIndices: [Int] = []
    var genericIndices: [Int] = []
    var replies = 0

    func route(index: Int, canonicalOwner: Bool) -> Bool {
      IOSSharedSpendResponseFrameRouter.route(
        request(index),
        signingRoundOwns: { requestId, requestDisplayId in
          canonicalOwner && requestId == id && requestDisplayId == displayId
        },
        signingRoundFrame: { _, _, frameIndex, completion in
          signingRoundIndices.append(frameIndex)
          completion(.success([:]))
        },
        genericFrame: { _, _, frameIndex in
          genericIndices.append(frameIndex)
          return .success([:])
        },
        completion: { _, _ in replies += 1 }
      )
    }

    XCTAssertTrue(route(index: 31, canonicalOwner: true))
    XCTAssertEqual(signingRoundIndices, [31])
    XCTAssertEqual(genericIndices, [])
    XCTAssertEqual(replies, 1)

    XCTAssertFalse(route(index: 32, canonicalOwner: true))
    XCTAssertEqual(signingRoundIndices, [31])
    XCTAssertEqual(replies, 1)

    XCTAssertTrue(route(index: 11, canonicalOwner: false))
    XCTAssertEqual(genericIndices, [11])
    XCTAssertEqual(replies, 2)
    XCTAssertFalse(route(index: 13, canonicalOwner: false))
    XCTAssertEqual(genericIndices, [11])
    XCTAssertEqual(replies, 2)
  }

  func testSigningRoundActualMixedSourceFixturePreservesAmountsAndBinding() throws {
    // This checks saved presentation values and parser structure only; the
    // native runtime corpus separately revalidates current SDK-generated PCZTs.
    let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "one-time-mixed-round-review", withExtension: "json"))
    let data = try Data(contentsOf: url)
    // Exact entry in the coordinated public native presentation publication.
    XCTAssertEqual(data.count, 6324)
    XCTAssertEqual(
      SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
      "26eb8d3f120e934e53c986c4f95b82eb315092b51ec2e4538cf223aff6faf542"
    )
    let source = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let hex = try XCTUnwrap(source["review_binding"] as? String)
    let binding = stride(from: 0, to: hex.count, by: 2).map { offset -> UInt8 in
      let start = hex.index(hex.startIndex, offsetBy: offset)
      return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)!
    }
    let parsed = data.withUnsafeBytes {
      IOSSigningRoundReview(bytes: UnsafeBufferPointer(
        start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count), binding: binding)
    }
    let review = try XCTUnwrap(parsed)
    XCTAssertEqual(review.bindingHex, hex)
    let content = try XCTUnwrap(review.review["content"] as? [String: Any])
    XCTAssertEqual(content["fee_zat"] as? Int, 15000)
    XCTAssertEqual(content["total_leaving_zat"] as? Int, 265000)
    let members = try XCTUnwrap(content["members"] as? [[String: Any]])
    XCTAssertEqual(members.count, 1)
    let member = try XCTUnwrap(members.first?["review"] as? [String: Any])
    let inputs = try XCTUnwrap(member["inputs"] as? [[String: Any]])
    XCTAssertEqual(inputs.compactMap { $0["address_source"] as? String }, ["refund", "one_time", "standard"])
    XCTAssertEqual(inputs.compactMap { $0["value_zat"] as? Int }, [120000, 100000, 110000])
    XCTAssertEqual(member["external_payment_zat"] as? Int, 250000)
    XCTAssertEqual(member["fee_zat"] as? Int, 15000)
    XCTAssertEqual(member["external_debit_zat"] as? Int, 265000)
    let outputs = try XCTUnwrap(member["outputs"] as? [[String: Any]])
    XCTAssertEqual(outputs.compactMap { $0["amount_zat"] as? Int }, [65000, 250000])
    let sourceContent = try XCTUnwrap(source["content"] as? [String: Any])
    let sourceMembers = try XCTUnwrap(sourceContent["members"] as? [[String: Any]])
    XCTAssertEqual(member["review_hash"] as? String, (sourceMembers.first?["review"] as? [String: Any])?["review_hash"] as? String)
  }

  func testReviewParserRequiresVerifiedShieldedAddressSource() {
    func parse(_ mutate: (inout [String: Any]) -> Void) -> IOSSharedSpendReview? {
      let expected = binding()
      let data = reviewBytes(expected) { value in
        var inputs = value["inputs"] as! [[String: Any]]
        mutate(&inputs[0]); value["inputs"] = inputs
      }
      return data.withUnsafeBytes {
        IOSSharedSpendReview(bytes: UnsafeBufferPointer(
          start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count), binding: expected)
      }
    }
    for source in ["standard", "one_time", "refund"] {
      XCTAssertNotNil(parse { $0["pool"] = "ironwood"; $0["address_source"] = source })
    }
    XCTAssertNil(parse { $0["pool"] = "orchard"; $0["address_source"] = "one_time" })
    XCTAssertNil(parse { $0.removeValue(forKey: "address_source") })
    for bad: Any in [NSNull(), "unknown", "ONE_TIME", 0, true] {
      XCTAssertNil(parse { $0["address_source"] = bad })
    }
    XCTAssertNil(parse { $0["user_index"] = 1 })
    XCTAssertNil(parse { $0["authorization"] = "preauthorized_dummy"; $0["value_zat"] = 0; $0["address_source"] = "refund" })
  }

  func testRoundMembersRequireVerifiedShieldedAddressSource() {
    func parse(_ source: Any?, remove: Bool = false, pool: String = "ironwood") -> IOSSigningRoundReview? {
      let fixture = rustSchemaTwoRoundFixture()
      var value = fixture.review
      var content = value["content"] as! [String: Any]
      var members = content["members"] as! [[String: Any]]
      var member = members[0]["review"] as! [String: Any]
      var inputs = member["inputs"] as! [[String: Any]]
      inputs[0]["pool"] = pool
      if remove { inputs[0].removeValue(forKey: "address_source") }
      else { inputs[0]["address_source"] = source }
      member["inputs"] = inputs; members[0]["review"] = member; content["members"] = members; value["content"] = content
      return parseRustSchemaTwoRound(value, binding: fixture.binding)
    }
    for source in ["standard", "one_time", "refund"] { XCTAssertNotNil(parse(source)) }
    XCTAssertNil(parse(nil, remove: true))
    XCTAssertNil(parse("one_time", pool: "orchard"))
    for bad: Any in [NSNull(), "unknown", "oneTime", 0, true] { XCTAssertNil(parse(bad)) }
  }

  func testPaymentRoundFeeWarningRequiresExactAnyMemberBoolean() {
    let fixture = rustSchemaTwoRoundFixture()
    func parse(_ top: Any?, _ memberFlag: Any?) -> IOSSigningRoundReview? {
      var value = fixture.review
      var content = value["content"] as! [String: Any]
      var members = content["members"] as! [[String: Any]]
      for index in members.indices {
        var member = members[index]["review"] as! [String: Any]
        member["fee_above_standard"] = memberFlag
        members[index]["review"] = member
      }
      content["members"] = members; content["fee_above_standard"] = top
      value["content"] = content
      return parseRustSchemaTwoRound(value, binding: fixture.binding)
    }
    // Parser controls only; native remains the authority for the fee policy.
    for flag in [false, true] { XCTAssertNotNil(parse(flag, flag)) }
    XCTAssertNil(parse(false, true)); XCTAssertNil(parse(true, false))
    XCTAssertNil(parse(nil, false)); XCTAssertNil(parse(false, nil))
    for bad: Any in [NSNull(), 0, 1, "false"] {
      XCTAssertNil(parse(bad, false)); XCTAssertNil(parse(false, bad))
    }
  }

  func testReviewFeeWarningRequiresJSONBooleanWithoutDefault() {
    func parse(_ mutate: (inout [String: Any]) -> Void) -> IOSSharedSpendReview? {
      let expected = binding()
      return reviewBytes(expected, mutate: mutate).withUnsafeBytes {
        IOSSharedSpendReview(bytes: UnsafeBufferPointer(
          start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count), binding: expected)
      }
    }
    for flag in [false, true] {
      XCTAssertNotNil(parse { $0["fee_above_standard"] = flag })
    }
    XCTAssertNil(parse { _ = $0.removeValue(forKey: "fee_above_standard") })
    for bad: Any in [NSNull(), 0, 1, "false"] {
      XCTAssertNil(parse { $0["fee_above_standard"] = bad })
    }
  }

  func testReviewChangeIndexWarningRequiresJSONBooleanWithoutDefault() {
    func parse(_ mutate: (inout [String: Any]) -> Void) -> IOSSharedSpendReview? {
      let expected = binding()
      return reviewBytes(expected, mutate: mutate).withUnsafeBytes {
        IOSSharedSpendReview(bytes: UnsafeBufferPointer(
          start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count), binding: expected)
      }
    }
    // Parser controls only; these maps are not PCZT or binding fixtures.
    for flag in [false, true] {
      let parsed = parse { $0["change_index_unusual"] = flag }
      XCTAssertNotNil(parsed)
      XCTAssertEqual((parsed?.review["change_index_unusual"] as? NSNumber)?.boolValue, flag)
    }
    XCTAssertNil(parse { _ = $0.removeValue(forKey: "change_index_unusual") })
    for bad: Any in [NSNull(), 0, 1, 1.0, "false", [false]] {
      XCTAssertNil(parse { $0["change_index_unusual"] = bad })
    }
  }

  func testPaymentRoundRequiresTypedTerminalEnvelopeAndCandidateFlagsWithoutCandidateInference() {
    let fixture = rustSchemaTwoRoundFixture()
    func parse(_ top: Any?, _ candidate: Any?, terminal: Any?) -> IOSSigningRoundReview? {
      var value = fixture.review
      var content = value["content"] as! [String: Any]
      var members = content["members"] as! [[String: Any]]
      for index in members.indices {
        var member = members[index]["review"] as! [String: Any]
        member["change_index_unusual"] = candidate
        members[index]["review"] = member
        members[index]["change_index_unusual"] = terminal
      }
      content["members"] = members
      content["change_index_unusual"] = top
      value["content"] = content
      return parseRustSchemaTwoRound(value, binding: fixture.binding)
    }
    // Test the native JSON boundary, not the core's graph policy or hashes.
    for top in [false, true] {
      for terminal in [false, true] {
        for candidate in [false, true] {
          XCTAssertNotNil(parse(top, candidate, terminal: terminal))
        }
      }
    }
    let consumedIntermediate = parse(false, true, terminal: false)
    let consumedContent = consumedIntermediate?.review["content"] as? [String: Any]
    let consumedMember = (consumedContent?["members"] as? [[String: Any]])?.first
    let candidate = consumedMember?["review"] as? [String: Any]
    XCTAssertEqual((consumedContent?["change_index_unusual"] as? NSNumber)?.boolValue, false)
    XCTAssertEqual((consumedMember?["change_index_unusual"] as? NSNumber)?.boolValue, false)
    XCTAssertEqual((candidate?["change_index_unusual"] as? NSNumber)?.boolValue, true)
    XCTAssertNil(parse(nil, false, terminal: false))
    XCTAssertNil(parse(false, nil, terminal: false))
    XCTAssertNil(parse(false, false, terminal: nil))
    for bad: Any in [NSNull(), 0, 1, 1.0, "false", [false]] {
      XCTAssertNil(parse(bad, false, terminal: false))
      XCTAssertNil(parse(false, bad, terminal: false))
      XCTAssertNil(parse(false, false, terminal: bad))
    }
  }

  func testSingleReviewOpaqueZeroCountsRequireCanonicalClosedTypedArray() {
    func parse(_ value: Any?) -> IOSSharedSpendReview? {
      let expected = binding()
      return reviewBytes(expected, mutate: { $0["opaque_zero_outputs"] = value }).withUnsafeBytes {
        IOSSharedSpendReview(bytes: UnsafeBufferPointer(
          start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count), binding: expected)
      }
    }
    // JSON type controls only; Rust separately enforces counts against actions.
    for value: [[String: Any]] in [
      [], [["pool": "orchard", "count": 1]], [["pool": "ironwood", "count": 1]],
      [["pool": "orchard", "count": 1], ["pool": "ironwood", "count": 2]],
      [["pool": "ironwood", "count": Int(UInt32.max)]],
    ] {
      let parsed = parse(value)
      XCTAssertNotNil(parsed)
      XCTAssertEqual(parsed?.review["opaque_zero_outputs"] as? NSArray, value as NSArray)
    }
    let invalidValues: [Any?] = [
      nil, NSNull(), false, 0, "[]", [1],
      [["pool": "orchard"]], [["count": 1]],
      [["pool": "orchard", "count": 1, "extra": true]],
      [["pool": "ironwood", "count": 1], ["pool": "orchard", "count": 1]],
      [["pool": "orchard", "count": 1], ["pool": "orchard", "count": 2]],
      [["pool": "orchard", "count": 1], ["pool": "ironwood", "count": 1], ["pool": "ironwood", "count": 2]],
    ]
    for value in invalidValues { XCTAssertNil(parse(value)) }
    for pool: Any in ["transparent", "sapling", "Orchard", "", 1, true, NSNull()] {
      XCTAssertNil(parse([["pool": pool, "count": 1]]))
    }
    for count: Any in [0, -1, true, 1.5, "1", NSNull(), Int(UInt32.max) + 1] {
      XCTAssertNil(parse([["pool": "orchard", "count": count]]))
    }
  }

  func testOpaqueZeroCountRejectsIntegralFloatingJsonToken() {
    let expected = binding()
    let data = reviewBytes(expected) {
      $0["opaque_zero_outputs"] = [["pool": "orchard", "count": 1]]
    }
    let original = String(data: data, encoding: .utf8)!
    let altered = original.replacingOccurrences(of: "\"count\":1", with: "\"count\":1.0")
    XCTAssertNotEqual(altered, original)
    let parsed = Data(altered.utf8).withUnsafeBytes {
      IOSSharedSpendReview(bytes: UnsafeBufferPointer(
        start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count), binding: expected)
    }
    XCTAssertNil(parsed)
  }

  func testPaymentRoundOpaqueZeroCountsExistOnlyInsideRawReview() {
    let fixture = rustSchemaTwoRoundFixture()
    func parse(_ value: Any?) -> IOSSigningRoundReview? {
      var review = fixture.review
      var content = review["content"] as! [String: Any]
      var members = content["members"] as! [[String: Any]]
      var member = members[0]["review"] as! [String: Any]
      member["opaque_zero_outputs"] = value
      members[0]["review"] = member
      content["members"] = members
      review["content"] = content
      return parseRustSchemaTwoRound(review, binding: fixture.binding)
    }
    XCTAssertNotNil(parse([] as [Any]))
    XCTAssertNotNil(parse([["pool": "orchard", "count": 1], ["pool": "ironwood", "count": 1]]))
    XCTAssertNil(parse(nil))
    XCTAssertNil(parse([["pool": "orchard", "count": true]]))
    XCTAssertNil(parse([["pool": "orchard", "count": 1], ["pool": "orchard", "count": 1]]))
    var review = fixture.review
    var content = review["content"] as! [String: Any]
    content["opaque_zero_outputs"] = [] as [Any]
    review["content"] = content
    XCTAssertNil(parseRustSchemaTwoRound(review, binding: fixture.binding))
    content.removeValue(forKey: "opaque_zero_outputs")
    var members = content["members"] as! [[String: Any]]
    members[0]["opaque_zero_outputs"] = [] as [Any]
    content["members"] = members
    review["content"] = content
    XCTAssertNil(parseRustSchemaTwoRound(review, binding: fixture.binding))
  }

  func testIndependentBatchFeeWarningRequiresExactAnyChildBoolean() {
    func parse(_ mutate: (inout [String: Any]) -> Void) -> IOSSharedSpendReview? {
      let expected = independentBatchBinding()
      return independentBatchReviewBytes(expected, mutate: mutate).withUnsafeBytes {
        IOSSharedSpendReview(independentBatchBytes: UnsafeBufferPointer(
          start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count), binding: expected)
      }
    }
    func setFirstFlag(_ value: inout [String: Any], _ flag: Any?) {
      var items = value["items"] as! [[String: Any]]
      var child = items[0]["review"] as! [String: Any]
      child["fee_above_standard"] = flag
      items[0]["review"] = child; value["items"] = items
    }
    XCTAssertNotNil(parse { _ in })
    XCTAssertNotNil(parse { value in
      setFirstFlag(&value, true); value["fee_above_standard"] = true
    })
    XCTAssertNil(parse { value in setFirstFlag(&value, true) })
    XCTAssertNil(parse { value in setFirstFlag(&value, nil) })
    XCTAssertNil(parse { $0["fee_above_standard"] = true })
    XCTAssertNil(parse { _ = $0.removeValue(forKey: "fee_above_standard") })
    for bad: Any in [NSNull(), 0, 1, "false"] {
      XCTAssertNil(parse { $0["fee_above_standard"] = bad })
      XCTAssertNil(parse { value in setFirstFlag(&value, bad) })
    }
  }

  func testReviewParserBindsSchemaTwoToNativeFacts() {
    let acceptedBinding = binding()
    let accepted = reviewBytes(acceptedBinding).withUnsafeBytes {
      IOSSharedSpendReview(
        bytes: UnsafeBufferPointer(start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count),
        binding: acceptedBinding
      )
    }
    XCTAssertEqual(accepted?.review["schema_version"] as? Int, 2)
    XCTAssertEqual(Set(accepted!.channelResult()!.keys), ["review", "binding"])

    let unknownBinding = binding(seed: 7)
    let unknown = reviewBytes(unknownBinding) { $0["approved"] = true }.withUnsafeBytes {
      IOSSharedSpendReview(
        bytes: UnsafeBufferPointer(start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count),
        binding: unknownBinding
      )
    }
    XCTAssertNil(unknown)

    let mismatchBinding = binding(seed: 12)
    let mismatch = reviewBytes(mismatchBinding) { $0["review_hash"] = String(repeating: "0", count: 64) }.withUnsafeBytes {
      IOSSharedSpendReview(
        bytes: UnsafeBufferPointer(start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count),
        binding: mismatchBinding
      )
    }
    XCTAssertNil(mismatch)
  }

  func testIndependentBatchReviewBindsExactNativeFactsAndRejectsArithmeticDrift() {
    let acceptedBinding = independentBatchBinding()
    let accepted = independentBatchReviewBytes(acceptedBinding).withUnsafeBytes {
      IOSSharedSpendReview(
        independentBatchBytes: UnsafeBufferPointer(
          start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count
        ), binding: acceptedBinding
      )
    }
    XCTAssertEqual(Set(accepted!.channelResult()!.keys), ["profile", "review", "binding"])
    XCTAssertEqual(
      accepted!.channelResult()!["profile"] as? String,
      "independent_transaction_batch_v1"
    )
    XCTAssertEqual(acceptedBinding.boundIndependentBatchContext()?.itemCount, 2)

    for mutate: (inout [String: Any]) -> Void in [
      { $0["total_debit_zat"] = 520_001 },
      { $0["items"] = Array(($0["items"] as! [[String: Any]]).prefix(1)) },
      { value in
        var items = value["items"] as! [[String: Any]]
        var child = items[0]["review"] as! [String: Any]
        child["network"] = IOSVaultNetwork.selected == .mainnet ? "testnet" : "mainnet"
        items[0]["review"] = child; value["items"] = items
      },
      { value in
        var items = value["items"] as! [[String: Any]]
        var child = items[0]["review"] as! [String: Any]
        child["fee_zat"] = 10_001
        items[0]["review"] = child; value["items"] = items
      },
      { $0["batch_digest"] = [Int](repeating: 0, count: 32) },
    ] {
      let owner = independentBatchBinding(seed: 31)
      let parsed = independentBatchReviewBytes(owner, mutate: mutate).withUnsafeBytes {
        IOSSharedSpendReview(
          independentBatchBytes: UnsafeBufferPointer(
            start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count
          ), binding: owner
        )
      }
      XCTAssertNil(parsed)
    }
  }

  func testIndependentBatchReviewRequiresExactSdkEnvelopeBindingAndLifetime() {
    let timedOwner = independentBatchBinding(seed: 41)
    let timed = independentBatchReviewBytes(
      timedOwner,
      mutateEnvelope: { $0["lifetime"] = ["kind": "timed", "remainingMs": 1_000] }
    ).withUnsafeBytes {
      IOSSharedSpendReview(
        independentBatchBytes: UnsafeBufferPointer(
          start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count
        ), binding: timedOwner
      )
    }
    XCTAssertNotNil(timed)
    XCTAssertNotNil((timed?.channelResult()?["review"] as? [String: Any])?["batch_id"])

    for mutateEnvelope: (inout [String: Any]) -> Void in [
      { $0["ok"] = 1 },
      { $0["profile"] = "ordinary" },
      { $0["handle"] = String(repeating: "0", count: 64) },
      { $0["batchDigest"] = String(repeating: "0", count: 64) },
      { $0["reviewHash"] = String(repeating: "0", count: 64) },
      { $0["lifetime"] = ["kind": "timed", "remainingMs": 0] },
      { $0["lifetime"] = ["kind": "untimed", "remainingMs": 1] },
      { $0["lifetime"] = ["kind": "timed", "remainingMs": 1.5] },
      { $0["lifetime"] = ["kind": "untimed", "extra": true] },
    ] {
      let owner = independentBatchBinding(seed: 51)
      let parsed = independentBatchReviewBytes(
        owner, mutateEnvelope: mutateEnvelope
      ).withUnsafeBytes {
        IOSSharedSpendReview(
          independentBatchBytes: UnsafeBufferPointer(
            start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count
          ), binding: owner
        )
      }
      XCTAssertNil(parsed)
    }

    let bareOwner = independentBatchBinding(seed: 61)
    let wrapped = independentBatchReviewBytes(bareOwner)
    let bare = (try! JSONSerialization.jsonObject(with: wrapped) as! [String: Any])["review"]!
    let bareBytes = try! JSONSerialization.data(withJSONObject: bare)
    let parsedBare = bareBytes.withUnsafeBytes {
      IOSSharedSpendReview(
        independentBatchBytes: UnsafeBufferPointer(
          start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count
        ), binding: bareOwner
      )
    }
    XCTAssertNil(parsedBare)
  }





  func testReviewParserRejectsSaplingFactsAcrossSchemaTwoCollections() {
    for field in ["inputs", "outputs", "pool_balances", "required_signatures", "action_counts"] {
      let owner = binding(seed: UInt8(field.count + 30))
      let parsed = reviewBytes(owner) { $0[field] = [["pool": "sapling"]] }.withUnsafeBytes {
        IOSSharedSpendReview(
          bytes: UnsafeBufferPointer(start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count),
          binding: owner
        )
      }
      XCTAssertNil(parsed, "accepted Sapling in \(field)")
    }

    for (field, value) in [("address_kind", "sapling"), ("receiver_kind", "sapling")] {
      let owner = binding(seed: UInt8(field.count + 50))
      let parsed = reviewBytes(owner) {
        $0["outputs"] = [["pool": "orchard", field: value]]
      }.withUnsafeBytes {
        IOSSharedSpendReview(
          bytes: UnsafeBufferPointer(start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count),
          binding: owner
        )
      }
      XCTAssertNil(parsed, "accepted Sapling \(field)")
    }
  }

  func testResponseParserRetainsOnlyBoundedIndividualMatrices() {
    let owner = binding()
    let parsed = frames(owner)!
    XCTAssertEqual(parsed.count, 1)
    XCTAssertEqual(parsed.frame(at: 0)?.size, 21)
    XCTAssertEqual(parsed.frame(at: 0)?.string(), String(repeating: "01", count: 220) + "0")
    XCTAssertNil(parsed.frame(at: 1))

    let invalid = binding(seed: 9)
    XCTAssertNil(frames(invalid) { $0["frames"] = [["size": 21, "modules": "010"]] })
    let unknown = binding(seed: 10)
    XCTAssertNil(frames(unknown) { $0["canonicalResponse"] = "00" })
  }

  func testIndependentBatchResponseRequiresExactBindingContextAndCount() {
    let owner = independentBatchBinding()
    let review = independentBatchReview(owner)
    XCTAssertEqual(independentBatchFrames(owner)?.count, 1)
    XCTAssertNil(independentBatchFrames(owner) { $0["itemCount"] = 3 })
    XCTAssertNil(independentBatchFrames(owner) { $0["batchId"] = String(repeating: "0", count: 64) })
    XCTAssertNil(independentBatchFrames(owner) { $0["batchDigest"] = String(repeating: "0", count: 64) })
    XCTAssertNil(independentBatchFrames(owner) { $0["profile"] = "ordinary" })
    XCTAssertNil(independentBatchFrames(owner) {
      $0["frames"] = Array(
        repeating: ["size": 21, "modules": String(repeating: "0", count: 441)],
        count: 13
      )
    })
    withExtendedLifetime(review) {}
  }


  func testPrivacyCoverAllowsLivePhasesAndWaitsForRetirementDrainAndConcealment() {
    onMain {
      let gate = IOSVaultStorageGate()
      var foreground = true
      var nativePhase: UInt32 = 1
      var reviewCallback: ((Result<IOSSharedSpendReview, IOSVaultFailure>) -> Void)?
      var finishCallback: ((Result<(VaultNativeToken, IOSSharedSpendCanonicalResponse), IOSVaultFailure>) -> Void)?
      var renderCallback: ((Result<IOSSharedSpendFrames, IOSVaultFailure>) -> Void)?
      var cleanupCallback: ((Result<Void, IOSVaultFailure>) -> Void)?
      let coordinator = IOSSharedSpendCoordinator(
        inspectPhase: { _ in self.phase(nativePhase) }, inspectProfile: { _ in 1 },
        foreground: { foreground },
        review: { _, _, _, completion in reviewCallback = completion },
        finish: { _, _, _, completion in finishCallback = completion },
        render: { _, _, _, _, _, completion in renderCallback = completion },
        cancelProtected: { cleanupCallback = $0 },
        abortHandle: { _ in 0 }, abortLease: { _ in 0 }, abortBatchLease: { _ in 0 }, clearCamera: { _ in },
        makeDisplayId: { String(repeating: "d", count: 64) }, event: { _ in }
      )
      XCTAssertFalse(coordinator.requiresPrivacyCover)
      let id = String(repeating: "a", count: 64)
      let owner = try! gate.reserveOwner()
      let adopted = try! coordinator.adopt(id: id, begin: scan(), storageOwner: owner).get()
      XCTAssertTrue(coordinator.hasOwner)
      XCTAssertFalse(coordinator.requiresPrivacyCover, "Scanning is a live phase")
      nativePhase = 2
      _ = coordinator.acceptFrame(scan(), handle: adopted.handle)
      XCTAssertFalse(coordinator.requiresPrivacyCover, "Waiting for camera stop is a live phase")
      nativePhase = 3
      XCTAssertTrue(coordinator.cameraStopped(handle: adopted.handle, nativeStatus: 0) { true })
      XCTAssertFalse(coordinator.requiresPrivacyCover, "Waiting for hidden acknowledgement is a live phase")
      var reviewed = false
      coordinator.acknowledgeHidden(id: id) { reviewed = (try? $0.get()) != nil }
      XCTAssertNotNil(reviewCallback)
      XCTAssertFalse(reviewed)
      // The protected-read owner survives temporary OS prompt inactivity.
      // SceneDelegate, rather than the live owner, supplies the inactive cover.
      foreground = false
      XCTAssertTrue(owner.isCurrent)
      XCTAssertFalse(coordinator.requiresPrivacyCover)
      foreground = true
      let acceptedBinding = binding()
      nativePhase = 5
      reviewCallback?(.success(review(acceptedBinding)))
      XCTAssertTrue(reviewed)
      XCTAssertFalse(coordinator.requiresPrivacyCover, "Review must be visible after authentication")
      var response: [String: Any]?
      coordinator.finish(id: id, binding: acceptedBinding.dictionary()!) { response = try? $0.get() }
      XCTAssertNotNil(finishCallback)
      foreground = false
      XCTAssertTrue(owner.isCurrent)
      XCTAssertFalse(coordinator.requiresPrivacyCover, "Signing authentication preserves the same owner")
      foreground = true
      nativePhase = 8
      finishCallback?(.success((token(), IOSSharedSpendCanonicalResponse(
        VaultNativeFinishResult(status: 0, response: VaultMobileBuffer(data: nil, len: 0))
      ))))
      XCTAssertNotNil(renderCallback)
      XCTAssertFalse(coordinator.requiresPrivacyCover)
      renderCallback?(.success(frames(acceptedBinding)!))
      XCTAssertEqual(response?["phase"] as? String, "response")
      XCTAssertFalse(coordinator.requiresPrivacyCover, "Response must be visible after authentication")
      XCTAssertTrue(coordinator.cancel(id: id))
      XCTAssertTrue(coordinator.requiresPrivacyCover, "Retiring owner remains covered during cleanup")
      cleanupCallback?(.success(()))
      XCTAssertTrue(coordinator.requiresPrivacyCover, "Drained owner remains covered until concealment")
      XCTAssertTrue(owner.isCurrent)
      var concealed = false
      coordinator.acknowledgeConcealed(id: id, displayId: response?["displayId"] as? String) {
        concealed = (try? $0.get()) == true
      }
      XCTAssertTrue(concealed)
      XCTAssertFalse(owner.isCurrent)
      XCTAssertFalse(coordinator.hasOwner)
      XCTAssertFalse(coordinator.requiresPrivacyCover)
    }
  }

  func testPrivacyCoverPersistsAfterProtectedOrNativeCleanupFailure() {
    onMain {
      for protectedFailure in [false, true] {
        let gate = IOSVaultStorageGate()
        let coordinator = IOSSharedSpendCoordinator(
          inspectPhase: { _ in self.phase(1) }, inspectProfile: { _ in 1 }, foreground: { true },
          review: { _, _, _, _ in XCTFail("No protected review is requested") },
          finish: { _, _, _, _ in XCTFail("No signature is requested") },
          render: { _, _, _, _, _, _ in XCTFail("No response is rendered") },
          cancelProtected: { $0(protectedFailure ? .failure(.storage) : .success(())) },
          abortHandle: { _ in protectedFailure ? 0 : 1 }, abortLease: { _ in 0 }, abortBatchLease: { _ in 0 },
          clearCamera: { _ in }, event: { _ in }
        )
        let id = String(repeating: "a", count: 64)
        _ = try! coordinator.adopt(id: id, begin: scan(), storageOwner: try! gate.reserveOwner()).get()
        XCTAssertFalse(coordinator.requiresPrivacyCover)
        coordinator.interrupt()
        XCTAssertTrue(coordinator.requiresPrivacyCover)
        var failure: IOSVaultFailure?
        coordinator.acknowledgeConcealed(id: id, displayId: nil) { failure = $0.failure }
        XCTAssertEqual(failure, .storage)
        XCTAssertFalse(coordinator.hasOwner)
        XCTAssertTrue(coordinator.hasCleanupFault)
        XCTAssertTrue(gate.hasCleanupFault)
        XCTAssertTrue(coordinator.requiresPrivacyCover, "Concealment cannot clear a cleanup fault")
      }
    }
  }

  func testCoordinatorRequiresCameraStopAndHiddenAckBeforeReview() {
    onMain {
    var time: TimeInterval = 10
    let gate = IOSVaultStorageGate()
    var reviewed = 0
    var events: [[String: Any]] = []
    var nativePhase: UInt32 = 1
    let coordinator = IOSSharedSpendCoordinator(
      now: { time }, inspectPhase: { _ in self.phase(nativePhase) }, inspectProfile: { _ in 1 },
      foreground: { true },
      review: { _, _, _, completion in
        reviewed += 1
        nativePhase = 5
        completion(.success(self.review(self.binding())))
      },
      finish: { _, _, _, _ in XCTFail("finish is outside this test") },
      render: { _, _, _, _, _, completion in completion(.failure(.native)) },
      abortHandle: { _ in 0 }, abortLease: { _ in 0 }, abortBatchLease: { _ in 0 }, clearCamera: { _ in },
      event: { events.append($0) }
    )
    let owner = try! gate.reserveOwner()
    let started = coordinator.adopt(id: String(repeating: "a", count: 64), begin: scan(), storageOwner: owner)
    guard case .success(let accepted) = started else { return XCTFail("start failed") }
    let handle = accepted.handle
    XCTAssertEqual(accepted.lifetime.remainingMilliseconds(now: time), 42_000)
    var rejected = false
    coordinator.acknowledgeHidden(id: String(repeating: "a", count: 64)) {
      if case .failure(.busy) = $0 { rejected = true }
    }
    XCTAssertTrue(rejected)
    XCTAssertEqual(reviewed, 0)
    nativePhase = 2
    let terminal = coordinator.acceptFrame(scan(), handle: handle)
    XCTAssertEqual(terminal?["status"] as? String, "sharedSpendAccepted")
    nativePhase = 3
    XCTAssertTrue(coordinator.cameraStopped(handle: handle, nativeStatus: 0) { true })
    var completed = false
    coordinator.acknowledgeHidden(id: String(repeating: "a", count: 64)) {
      completed = (try? $0.get()) != nil
    }
    XCTAssertTrue(completed)
    XCTAssertEqual(reviewed, 1)
    XCTAssertEqual(events.last?["phase"] as? String, "review")
    time += 1
    }
  }

  func testCoordinatorFinishesWithOneFrameAtATimeAndStaleAckCannotCloseReplacement() {
    onMain {
    let gate = IOSVaultStorageGate()
    var events: [[String: Any]] = []
    var concealed: [String] = []
    var expectedBinding: IOSSharedSpendBinding?
    var nativePhase: UInt32 = 1
    let coordinator = IOSSharedSpendCoordinator(
      inspectPhase: { _ in self.phase(nativePhase) }, inspectProfile: { _ in 1 }, foreground: { true },
      review: { _, _, _, completion in
        let binding = self.binding()
        expectedBinding = binding
        nativePhase = 5
        completion(.success(self.review(binding)))
      },
      finish: { binding, _, _, completion in
        var lease = VaultNativeToken()
        _ = withUnsafeMutableBytes(of: &lease) { $0.initializeMemory(as: UInt8.self, repeating: 9) }
        nativePhase = 8
        completion(.success((lease, IOSSharedSpendCanonicalResponse(
          VaultNativeFinishResult(status: 0, response: VaultMobileBuffer(data: nil, len: 0))
        ))))
      },
      render: { _, _, binding, _, _, completion in completion(.success(self.frames(binding)!)) },
      abortHandle: { _ in 0 }, abortLease: { _ in 0 }, abortBatchLease: { _ in 0 }, clearCamera: { _ in },
      makeDisplayId: { String(repeating: "d", count: 64) },
      concealDisplay: { concealed.append($0) },
      event: { events.append($0) }
    )
    let firstId = String(repeating: "b", count: 64)
    let first = coordinator.adopt(id: firstId, begin: scan(), storageOwner: try! gate.reserveOwner())
    guard case .success(let accepted) = first else { return XCTFail("start failed") }
    let handle = accepted.handle
    nativePhase = 2
    _ = coordinator.acceptFrame(scan(), handle: handle)
    nativePhase = 3
    XCTAssertTrue(coordinator.cameraStopped(handle: handle, nativeStatus: 0) { true })
    coordinator.acknowledgeHidden(id: firstId) { _ = try? $0.get() }
    var response: [String: Any]?
    coordinator.finish(id: firstId, binding: expectedBinding!.dictionary()!) {
      response = try? $0.get()
    }
    XCTAssertEqual(response?["phase"] as? String, "response")
    let displayId = response?["displayId"] as! String
    XCTAssertEqual(displayId, String(repeating: "d", count: 64))
    XCTAssertNotEqual(displayId, firstId)
    let frame = try! coordinator.frame(id: firstId, displayId: displayId, index: 0).get()
    XCTAssertEqual(frame["displayId"] as? String, displayId)
    XCTAssertEqual((frame["modules"] as? String)?.count, 441)
    XCTAssertNil(try? coordinator.frame(id: firstId, displayId: firstId, index: 0).get())
    XCTAssertNil(try? coordinator.frame(id: firstId, displayId: displayId, index: 1).get())
    var mismatched = false
    XCTAssertFalse(coordinator.acknowledgeConcealed(id: firstId, displayId: nil) {
      if case .failure(.cancelled) = $0 { mismatched = true }
    })
    XCTAssertTrue(mismatched)
    var closed = false
    XCTAssertTrue(coordinator.acknowledgeConcealed(id: firstId, displayId: displayId) {
      closed = (try? $0.get()) == true
    })
    XCTAssertTrue(closed)
    XCTAssertEqual(concealed, [displayId])

    let secondId = String(repeating: "c", count: 64)
    nativePhase = 1
    XCTAssertNotNil(try? coordinator.adopt(id: secondId, begin: scan(seed: 2), storageOwner: try! gate.reserveOwner()).get())
    var stale: Bool?
    coordinator.acknowledgeConcealed(id: firstId, displayId: displayId) { stale = try? $0.get() }
    XCTAssertEqual(stale, false)
    XCTAssertEqual(concealed, [displayId])
    XCTAssertTrue(coordinator.cancel(id: secondId))
    coordinator.acknowledgeConcealed(id: secondId, displayId: nil) { _ = try? $0.get() }
    let revoked = events.filter { $0["phase"] as? String == "revoked" }
    XCTAssertEqual(revoked.count, 2)
    XCTAssertTrue(revoked.allSatisfy { ($0["result"] as? [String: Any])?.isEmpty == true })
    }
  }

  func testCoordinatorKeepsIndependentBatchTypedAcrossReviewApprovalAndResponse() {
    onMain {
      let gate = IOSVaultStorageGate()
      var nativePhase: UInt32 = 1
      var finishCalls = 0
      var ordinaryLeaseAborts = 0
      var batchLeaseAborts = 0
      var events: [[String: Any]] = []
      var displayIds = [String(repeating: "d", count: 64), String(repeating: "e", count: 64)]
      let acceptedBinding = independentBatchBinding(seed: 1)
      let coordinator = IOSSharedSpendCoordinator(
        inspectPhase: { _ in self.phase(nativePhase) }, inspectProfile: { _ in 4 },
        foreground: { true },
        review: { _, _, _, completion in
          nativePhase = 5
          completion(.success(self.independentBatchReview(acceptedBinding)))
        },
        finish: { binding, _, _, completion in
          finishCalls += 1
          XCTAssertEqual(binding.profile, .independentBatch)
          nativePhase = 8
          completion(.success((self.token(), IOSSharedSpendCanonicalResponse(
            VaultNativeFinishResult(
              status: 0, response: VaultMobileBuffer(data: nil, len: 0)
            )
          ))))
        },
        render: { _, _, binding, _, _, completion in
          completion(.success(self.independentBatchFrames(binding)!))
        },
        abortHandle: { _ in 0 },
        abortLease: { _ in ordinaryLeaseAborts += 1; return 0 },
        abortBatchLease: { _ in batchLeaseAborts += 1; return 0 },
        clearCamera: { _ in }, makeDisplayId: { displayIds.removeFirst() },
        event: { events.append($0) }
      )
      let id = String(repeating: "7", count: 64)
      let adopted = try! coordinator.adopt(
        id: id, begin: scan(), storageOwner: try! gate.reserveOwner()
      ).get()
      nativePhase = 2
      _ = coordinator.acceptFrame(scan(), handle: adopted.handle)
      nativePhase = 3
      XCTAssertTrue(coordinator.cameraStopped(
        handle: adopted.handle, nativeStatus: 0
      ) { true })
      let eventCount = events.count
      coordinator.acknowledgeHidden(id: id, emitEvent: false) {
        XCTAssertNotNil(try? $0.get())
      }
      XCTAssertEqual(events.count, eventCount, "Channel reply must not duplicate the review event")
      let ready = try! coordinator.reviewReadyReply(id: id).get()
      XCTAssertEqual(ready["phase"] as? String, "review")
      let result = ready["result"] as! [String: Any]
      XCTAssertEqual(Set(result.keys), ["profile", "review", "binding", "lifetime"])
      XCTAssertEqual(result["profile"] as? String, "independent_transaction_batch_v1")
      XCTAssertEqual(
        Set((result["binding"] as! [String: Any]).keys),
        ["profile", "handle", "batchDigest", "reviewHash"]
      )

      var changed = acceptedBinding.dictionary()!
      changed["batchDigest"] = String(repeating: "0", count: 64)
      coordinator.finish(id: id, binding: changed) { XCTAssertEqual($0.failure, .native) }
      XCTAssertEqual(finishCalls, 0)

      var response: [String: Any]?
      coordinator.finish(id: id, binding: acceptedBinding.dictionary()!) {
        response = try? $0.get()
      }
      XCTAssertEqual(finishCalls, 1)
      XCTAssertEqual(response?["phase"] as? String, "response")
      let firstDisplayId = response!["displayId"] as! String
      XCTAssertTrue(coordinator.ownsResponse(id: id, displayId: firstDisplayId))
      XCTAssertNotNil(try? coordinator.frame(
        id: id, displayId: firstDisplayId, index: 0
      ).get())
      let concealed = try! coordinator.concealResponse(
        id: id, displayId: firstDisplayId
      ).get()
      XCTAssertEqual(concealed["status"] as? String, "hidden")
      XCTAssertFalse(coordinator.ownsResponse(id: id, displayId: firstDisplayId))
      var redisplayed: [String: Any]?
      coordinator.redisplayResponse(id: id) { redisplayed = try? $0.get() }
      XCTAssertEqual(redisplayed?["phase"] as? String, "response")
      let secondDisplayId = redisplayed!["displayId"] as! String
      XCTAssertNotEqual(secondDisplayId, firstDisplayId)
      XCTAssertTrue(coordinator.ownsResponse(id: id, displayId: secondDisplayId))
      XCTAssertNotNil(try? coordinator.frame(
        id: id, displayId: secondDisplayId, index: 0
      ).get())
      var terminated: [String: Any]?
      coordinator.terminate(id: id) { terminated = try? $0.get() }
      XCTAssertEqual(terminated?["status"] as? String, "closed")
      XCTAssertEqual(ordinaryLeaseAborts, 0)
      XCTAssertEqual(batchLeaseAborts, 1)
      XCTAssertFalse(coordinator.hasOwner)
    }
  }

  func testRecoverableAuthenticationFailureRetainsOrdinaryAndBatchReviewForRetry() {
    onMain {
      for (profile, recoverable): (UInt32, IOSVaultFailure) in [UInt32(1), 4].flatMap({ profile in
        [IOSVaultFailure.authenticationCancelled, .authenticationFailed, .authenticationLocked,
         .authenticationTimeout, .authenticationUnavailable].map { (profile, $0) }
      }) {
        let gate = IOSVaultStorageGate()
        var nativePhase = UInt32(1)
        var finishAttempts = 0
        var now: TimeInterval = 100
        var finishDeadlines: [TimeInterval] = []
        var events: [[String: Any]] = []
        let scanSeed = UInt8(profile)
        let acceptedBinding = profile == 1
          ? binding(seed: scanSeed) : independentBatchBinding(seed: scanSeed)
        let coordinator = IOSSharedSpendCoordinator(
          now: { now }, inspectPhase: { _ in self.phase(nativePhase, remainingMs: UInt32((142 - now) * 1000)) },
          inspectProfile: { _ in profile }, foreground: { true },
          review: { _, _, _, completion in
            nativePhase = 5
            let acceptedReview = profile == 1
              ? self.review(acceptedBinding)
              : self.independentBatchReview(acceptedBinding)
            completion(.success(acceptedReview))
          },
          finish: { binding, deadline, _, completion in
            finishDeadlines.append(deadline)
            XCTAssertEqual(binding.dictionary(), acceptedBinding.dictionary())
            finishAttempts += 1
            if finishAttempts == 1 {
              nativePhase = 5
              now = 110
              completion(.failure(recoverable))
            } else {
              nativePhase = 8
              completion(.success((self.token(), IOSSharedSpendCanonicalResponse(
                VaultNativeFinishResult(
                  status: 0, response: VaultMobileBuffer(data: nil, len: 0)
                )
              ))))
            }
          },
          render: { _, _, binding, _, _, completion in
            let rendered = profile == 1
              ? self.frames(binding) : self.independentBatchFrames(binding)
            completion(.success(rendered!))
          },
          abortHandle: { _ in 0 }, abortLease: { _ in 0 },
          abortBatchLease: { _ in 0 }, clearCamera: { _ in },
          makeDisplayId: { String(repeating: profile == 1 ? "d" : "e", count: 64) },
          event: { events.append($0) }
        )
        let id = String(repeating: profile == 1 ? "6" : "7", count: 64)
        let adopted = try! coordinator.adopt(
          id: id, begin: scan(seed: scanSeed), storageOwner: try! gate.reserveOwner()
        ).get()
        nativePhase = 2
        _ = coordinator.acceptFrame(
          scan(seed: scanSeed), handle: adopted.handle
        )
        nativePhase = 3
        XCTAssertTrue(coordinator.cameraStopped(
          handle: adopted.handle, nativeStatus: 0
        ) { true })
        var reviewReady = false
        coordinator.acknowledgeHidden(id: id) {
          reviewReady = (try? $0.get()) != nil
          XCTAssertTrue(reviewReady)
        }
        guard reviewReady, let approvalBinding = acceptedBinding.dictionary() else {
          XCTFail("matching scan and review must retain an approval binding")
          return
        }

        var firstFailure: IOSVaultFailure?
        coordinator.finish(id: id, binding: approvalBinding) {
          firstFailure = $0.failure
        }
        XCTAssertEqual(firstFailure, recoverable)
        XCTAssertTrue(coordinator.hasOwner)
        XCTAssertEqual(events.last?["phase"] as? String, "review")
        XCTAssertFalse(events.contains { $0["phase"] as? String == "error" })

        var response: [String: Any]?
        coordinator.finish(id: id, binding: approvalBinding) {
          response = try? $0.get()
        }
        XCTAssertEqual(finishAttempts, 2)
        XCTAssertEqual(finishDeadlines, [142, 142], "Retry cannot refill the captured review lifetime")
        XCTAssertEqual(response?["phase"] as? String, "response")
        var terminated: [String: Any]?
        coordinator.terminate(id: id) { terminated = try? $0.get() }
        XCTAssertEqual(terminated?["status"] as? String, "closed")
        XCTAssertFalse(coordinator.hasOwner)
      }
    }
  }


  func testReviewDenialAndBackgroundRetireBeforeReplacement() {
    onMain {
      for background in [false, true] {
        let gate = IOSVaultStorageGate()
        var nativePhase: UInt32 = 1
        var reviewCallback: ((Result<IOSSharedSpendReview, IOSVaultFailure>) -> Void)?
        let coordinator = IOSSharedSpendCoordinator(
          inspectPhase: { _ in self.phase(nativePhase) }, inspectProfile: { _ in 1 },
          foreground: { true },
          review: { _, _, _, completion in reviewCallback = completion },
          finish: { _, _, _, _ in XCTFail("Denied review cannot sign") },
          render: { _, _, _, _, _, _ in XCTFail("Denied review cannot render") },
          abortHandle: { _ in 0 }, abortLease: { _ in 0 }, abortBatchLease: { _ in 0 }, clearCamera: { _ in },
          event: { _ in }
        )
        let id = String(repeating: background ? "8" : "6", count: 64)
        let adopted = try! coordinator.adopt(
          id: id, begin: scan(), storageOwner: try! gate.reserveOwner()
        ).get()
        nativePhase = 2
        _ = coordinator.acceptFrame(scan(), handle: adopted.handle)
        nativePhase = 3
        XCTAssertTrue(coordinator.cameraStopped(handle: adopted.handle, nativeStatus: 0) { true })
        var outcome: IOSVaultFailure?
        coordinator.acknowledgeHidden(id: id) { outcome = $0.failure }
        if background {
          coordinator.interrupt()
          XCTAssertEqual(outcome, .cancelled)
          reviewCallback?(.success(review(binding(seed: 1))))
        } else {
          reviewCallback?(.failure(.denied))
          XCTAssertEqual(outcome, .denied)
        }
        XCTAssertTrue(coordinator.requiresPrivacyCover)
        var concealed = false
        coordinator.acknowledgeConcealed(id: id, displayId: nil) {
          concealed = (try? $0.get()) == true
        }
        XCTAssertTrue(concealed)
        XCTAssertFalse(coordinator.hasOwner)
        nativePhase = 1
        let replacement = coordinator.adopt(
          id: String(repeating: "5", count: 64),
          begin: scan(seed: 2), storageOwner: try! gate.reserveOwner()
        )
        XCTAssertNotNil(try? replacement.get())
        XCTAssertTrue(coordinator.cancel(id: String(repeating: "5", count: 64)))
        coordinator.acknowledgeConcealed(id: String(repeating: "5", count: 64), displayId: nil) { _ in }
      }
    }
  }

  func testCoordinatorSeparatesOperationalErrorFromEmptyRevocation() {
    onMain {
      let gate = IOSVaultStorageGate()
      var snapshot = phase(1)
      var events: [[String: Any]] = []
      let coordinator = IOSSharedSpendCoordinator(
        inspectPhase: { _ in snapshot }, inspectProfile: { _ in 1 }, foreground: { true },
        review: { _, _, _, _ in XCTFail("review is outside this test") },
        finish: { _, _, _, _ in XCTFail("finish is outside this test") },
        render: { _, _, _, _, _, _ in XCTFail("render is outside this test") },
        abortHandle: { _ in 0 }, abortLease: { _ in 0 }, abortBatchLease: { _ in 0 }, clearCamera: { _ in },
        event: { events.append($0) }
      )
      let id = String(repeating: "d", count: 64)
      let adopted = try! coordinator.adopt(
        id: id, begin: scan(), storageOwner: try! gate.reserveOwner()
      ).get()
      snapshot = VaultSpendPhaseResult(status: 5, phase: 0, lifetime_kind: 0, remaining_ms: 0)
      XCTAssertNil(coordinator.acceptFrame(scan(status: 4), handle: adopted.handle))
      XCTAssertEqual(events.last?["phase"] as? String, "error")
      XCTAssertEqual((events.last?["result"] as? [String: Any])?["code"] as? String, "expired")
      XCTAssertFalse(events.contains { $0["phase"] as? String == "revoked" })
      coordinator.acknowledgeConcealed(id: id, displayId: nil) { _ = try? $0.get() }
    }
  }

  func testCoordinatorTypesOnlyCanonicalResourceLimitAndRecoversAfterCleanup() {
    onMain {
      let gate = IOSVaultStorageGate()
      var events: [[String: Any]] = []
      var cleared: [String] = []
      var aborts = 0
      let coordinator = IOSSharedSpendCoordinator(
        inspectPhase: { _ in self.phase(1) }, foreground: { true },
        review: { _, _, _, _ in XCTFail("resource intake must not read protected review") },
        finish: { _, _, _, _ in XCTFail("resource intake must not sign") },
        render: { _, _, _, _, _, _ in XCTFail("resource intake must not render") },
        abortHandle: { _ in aborts += 1; return 0 }, abortLease: { _ in 0 }, abortBatchLease: { _ in 0 },
        clearCamera: { cleared.append($0) }, event: { events.append($0) }
      )

      let firstId = String(repeating: "a", count: 64)
      let first = try! coordinator.adopt(
        id: firstId, begin: scan(), storageOwner: try! gate.reserveOwner()
      ).get()
      XCTAssertNil(coordinator.acceptFrame(resourceLimitScan(), handle: first.handle))
      XCTAssertEqual((events.last?["result"] as? [String: Any])?["code"] as? String, "resource_limit")
      var firstClosed = false
      XCTAssertTrue(coordinator.acknowledgeConcealed(id: firstId, displayId: nil) {
        firstClosed = (try? $0.get()) == true
      })
      XCTAssertTrue(firstClosed)
      XCTAssertFalse(coordinator.hasOwner)

      let secondId = String(repeating: "b", count: 64)
      let second = try! coordinator.adopt(
        id: secondId, begin: scan(seed: 2), storageOwner: try! gate.reserveOwner()
      ).get()
      XCTAssertNotEqual(first.handle, second.handle)
      XCTAssertNil(coordinator.acceptFrame(resourceLimitScan(malformed: true), handle: second.handle))
      XCTAssertEqual((events.last?["result"] as? [String: Any])?["code"] as? String, "native")
      XCTAssertTrue(coordinator.acknowledgeConcealed(id: secondId, displayId: nil) { _ = try? $0.get() })
      XCTAssertFalse(coordinator.hasOwner)
      XCTAssertEqual(cleared, [first.handle, second.handle])
      XCTAssertEqual(aborts, 2)
    }
  }

  func testCoordinatorPreservesOnlyCanonicalTypedRequestRefusals() {
    onMain {
      for (status, expectedCode): (UInt32, String) in [
        (1, "invalid_input"), (3, "binding_mismatch"), (8, "signing_failed"),
        (11, "network_mismatch"), (13, "resource_limit"), (19, "unsupported_address"),
        (20, "consensus_branch_expiry"), (21, "one_time_address_verification_disabled"),
        (22, "unsupported_request"), (23, "unsupported_version"),
      ] {
        let gate = IOSVaultStorageGate()
        var events: [[String: Any]] = []
        var reviewCalls = 0
        let coordinator = IOSSharedSpendCoordinator(
          inspectPhase: { _ in self.phase(1) }, foreground: { true },
          review: { _, _, _, _ in reviewCalls += 1 },
          finish: { _, _, _, _ in XCTFail("unsupported request must not authenticate or sign") },
          render: { _, _, _, _, _, _ in XCTFail("unsupported request must not publish a response") },
          abortHandle: { _ in 0 }, abortLease: { _ in 0 }, abortBatchLease: { _ in 0 },
          clearCamera: { _ in }, event: { events.append($0) }
        )

        let canonicalId = String(repeating: status == 22 ? "2" : "3", count: 64)
        let canonical = try! coordinator.adopt(
          id: canonicalId, begin: scan(), storageOwner: try! gate.reserveOwner()
        ).get()
        var rejection = VaultSpendScanResult()
        rejection.status = status
        XCTAssertNil(coordinator.acceptFrame(rejection, handle: canonical.handle))
        XCTAssertEqual(reviewCalls, 0)
        XCTAssertEqual(
          (events.last?["result"] as? [String: Any])?["code"] as? String,
          expectedCode
        )
        XCTAssertFalse(events.contains { $0["phase"] as? String == "response" })
        XCTAssertTrue(coordinator.acknowledgeConcealed(
          id: canonicalId, displayId: nil
        ) { _ = try? $0.get() })
        XCTAssertFalse(coordinator.hasOwner)

        let malformedId = String(repeating: status == 22 ? "4" : "5", count: 64)
        let malformed = try! coordinator.adopt(
          id: malformedId, begin: scan(seed: 2), storageOwner: try! gate.reserveOwner()
        ).get()
        XCTAssertNil(coordinator.acceptFrame(
          scan(seed: 9, status: status, unique: 1, expected: 0),
          handle: malformed.handle
        ))
        XCTAssertEqual(reviewCalls, 0)
        XCTAssertEqual(
          (events.last?["result"] as? [String: Any])?["code"] as? String,
          "native"
        )
        XCTAssertFalse(events.contains { $0["phase"] as? String == "response" })
        XCTAssertTrue(coordinator.acknowledgeConcealed(
          id: malformedId, displayId: nil
        ) { _ = try? $0.get() })
        XCTAssertFalse(coordinator.hasOwner)
      }
    }
  }

  func testResourceLimitRejectionRequiresExactCurrentScanningOwnerAndRecoversAfterCleanup() {
    onMain {
      let gate = IOSVaultStorageGate()
      var foreground = true
      var nativePhase: UInt32 = 1
      var events: [[String: Any]] = []
      var cleared: [String] = []
      let coordinator = IOSSharedSpendCoordinator(
        inspectPhase: { _ in self.phase(nativePhase) }, foreground: { foreground },
        review: { _, _, _, _ in XCTFail("camera resource rejection must not read review") },
        finish: { _, _, _, _ in XCTFail("camera resource rejection must not sign") },
        render: { _, _, _, _, _, _ in XCTFail("camera resource rejection must not render") },
        abortHandle: { _ in 0 }, abortLease: { _ in 0 }, abortBatchLease: { _ in 0 },
        clearCamera: { cleared.append($0) }, event: { events.append($0) }
      )
      let firstId = String(repeating: "c", count: 64)
      let first = try! coordinator.adopt(
        id: firstId, begin: scan(), storageOwner: try! gate.reserveOwner()
      ).get()

      nativePhase = 2
      XCTAssertFalse(coordinator.rejectResourceLimit(handle: first.handle))
      nativePhase = 1
      XCTAssertFalse(coordinator.rejectResourceLimit(handle: String(repeating: "f", count: 64)))
      foreground = false
      XCTAssertFalse(coordinator.rejectResourceLimit(handle: first.handle))
      foreground = true
      XCTAssertTrue(coordinator.rejectResourceLimit(handle: first.handle))
      XCTAssertEqual(cleared, [first.handle])
      XCTAssertEqual((events.last?["result"] as? [String: Any])?["code"] as? String, "resource_limit")
      XCTAssertFalse(coordinator.rejectResourceLimit(handle: first.handle))

      var firstClosed = false
      XCTAssertTrue(coordinator.acknowledgeConcealed(id: firstId, displayId: nil) {
        firstClosed = (try? $0.get()) == true
      })
      XCTAssertTrue(firstClosed)
      XCTAssertFalse(coordinator.hasOwner)

      let secondId = String(repeating: "d", count: 64)
      let secondOwner = try! gate.reserveOwner()
      let second = try! coordinator.adopt(
        id: secondId, begin: scan(seed: 2), storageOwner: secondOwner
      ).get()
      XCTAssertNotEqual(first.handle, second.handle)
      secondOwner.close()
      XCTAssertFalse(coordinator.rejectResourceLimit(handle: second.handle))
      XCTAssertTrue(coordinator.cancel(id: secondId))
      XCTAssertTrue(coordinator.acknowledgeConcealed(id: secondId, displayId: nil) { _ = try? $0.get() })
      XCTAssertFalse(coordinator.hasOwner)
    }
  }

  func testUnsupportedAddressRetiresBeforeReviewWithoutProtectedAccess() {
    onMain {
      let gate = IOSVaultStorageGate()
      var events: [[String: Any]] = []
      var reviewCalls = 0
      let coordinator = IOSSharedSpendCoordinator(
        inspectPhase: { _ in self.phase(1) }, foreground: { true },
        review: { _, _, _, _ in reviewCalls += 1 },
        finish: { _, _, _, _ in XCTFail("unsupported address must not sign") },
        render: { _, _, _, _, _, _ in XCTFail("unsupported address must not render") },
        abortHandle: { _ in 0 }, abortLease: { _ in 0 }, abortBatchLease: { _ in 0 },
        clearCamera: { _ in }, event: { events.append($0) }
      )
      let id = String(repeating: "c", count: 64)
      let adopted = try! coordinator.adopt(
        id: id, begin: scan(), storageOwner: try! gate.reserveOwner()
      ).get()

      XCTAssertNil(coordinator.acceptFrame(unsupportedAddressScan(), handle: adopted.handle))
      XCTAssertEqual(reviewCalls, 0)
      XCTAssertEqual(
        (events.last?["result"] as? [String: Any])?["code"] as? String,
        "unsupported_address"
      )
    }
  }

  func testConsensusBranchExpiryRetiresBeforeReviewWithoutProtectedAccess() {
    onMain {
      let gate = IOSVaultStorageGate()
      var events: [[String: Any]] = []
      var reviewCalls = 0
      let coordinator = IOSSharedSpendCoordinator(
        inspectPhase: { _ in self.phase(1) }, foreground: { true },
        review: { _, _, _, _ in reviewCalls += 1 },
        finish: { _, _, _, _ in XCTFail("branch expiry must not sign") },
        render: { _, _, _, _, _, _ in XCTFail("branch expiry must not render") },
        abortHandle: { _ in 0 }, abortLease: { _ in 0 }, abortBatchLease: { _ in 0 },
        clearCamera: { _ in }, event: { events.append($0) }
      )
      let id = String(repeating: "c", count: 64)
      let adopted = try! coordinator.adopt(
        id: id, begin: scan(), storageOwner: try! gate.reserveOwner()
      ).get()

      XCTAssertNil(coordinator.acceptFrame(consensusBranchExpiryScan(), handle: adopted.handle))
      XCTAssertEqual(reviewCalls, 0)
      XCTAssertEqual(
        (events.last?["result"] as? [String: Any])?["code"] as? String,
        "consensus_branch_expiry"
      )
    }
  }

  func testOneTimeAddressVerificationDisabledRetiresBeforeReviewWithoutProtectedAccess() {
    onMain {
      let gate = IOSVaultStorageGate()
      var events: [[String: Any]] = []
      var reviewCalls = 0
      let coordinator = IOSSharedSpendCoordinator(
        inspectPhase: { _ in self.phase(1) }, foreground: { true },
        review: { _, _, _, _ in reviewCalls += 1 },
        finish: { _, _, _, _ in XCTFail("disabled experimental request must not sign") },
        render: { _, _, _, _, _, _ in XCTFail("disabled experimental request must not render") },
        abortHandle: { _ in 0 }, abortLease: { _ in 0 }, abortBatchLease: { _ in 0 },
        clearCamera: { _ in }, event: { events.append($0) }
      )
      let id = String(repeating: "c", count: 64)
      let adopted = try! coordinator.adopt(
        id: id, begin: scan(), storageOwner: try! gate.reserveOwner()
      ).get()

      var disabled = VaultSpendScanResult(); disabled.status = 21
      XCTAssertNil(coordinator.acceptFrame(disabled, handle: adopted.handle))
      XCTAssertEqual(reviewCalls, 0)
      XCTAssertEqual(
        (events.last?["result"] as? [String: Any])?["code"] as? String,
        "one_time_address_verification_disabled"
      )
    }
  }

  func testCancellationCompletesDelayedReviewOnceAndClosesLateReview() {
    onMain {
      let gate = IOSVaultStorageGate()
      var nativePhase: UInt32 = 1
      var reviewCallback: ((Result<IOSSharedSpendReview, IOSVaultFailure>) -> Void)?
      let coordinator = IOSSharedSpendCoordinator(
        inspectPhase: { _ in self.phase(nativePhase) }, inspectProfile: { _ in 1 }, foreground: { true },
        review: { _, _, _, completion in reviewCallback = completion },
        finish: { _, _, _, _ in XCTFail("finish is outside this test") },
        render: { _, _, _, _, _, _ in XCTFail("render is outside this test") },
        abortHandle: { _ in 0 }, abortLease: { _ in 0 }, abortBatchLease: { _ in 0 }, clearCamera: { _ in },
        event: { _ in }
      )
      let id = String(repeating: "e", count: 64)
      let adopted = try! coordinator.adopt(
        id: id, begin: scan(), storageOwner: try! gate.reserveOwner()
      ).get()
      nativePhase = 2
      _ = coordinator.acceptFrame(scan(), handle: adopted.handle)
      nativePhase = 3
      XCTAssertTrue(coordinator.cameraStopped(handle: adopted.handle, nativeStatus: 0) { true })
      var outcomes: [Result<Void, IOSVaultFailure>] = []
      coordinator.acknowledgeHidden(id: id) { outcomes.append($0) }
      XCTAssertNotNil(reviewCallback)

      XCTAssertTrue(coordinator.cancel(id: id))
      XCTAssertEqual(outcomes.count, 1)
      XCTAssertEqual(outcomes.first?.failure, .cancelled)

      let lateBinding = binding(seed: 21)
      let lateReview = review(lateBinding)
      reviewCallback?(.success(lateReview))
      XCTAssertEqual(outcomes.count, 1)
      XCTAssertNil(lateBinding.dictionary())
      coordinator.acknowledgeConcealed(id: id, displayId: nil) { _ = try? $0.get() }
      XCTAssertFalse(coordinator.hasOwner)
    }
  }

  func testCancellationCompletesDelayedFinishOnceAndAbortsLateLease() {
    onMain {
      let gate = IOSVaultStorageGate()
      var nativePhase: UInt32 = 1
      var acceptedBinding: IOSSharedSpendBinding?
      var finishCallback: ((Result<(VaultNativeToken, IOSSharedSpendCanonicalResponse), IOSVaultFailure>) -> Void)?
      var abortedLeases = 0
      let coordinator = IOSSharedSpendCoordinator(
        inspectPhase: { _ in self.phase(nativePhase) }, inspectProfile: { _ in 1 }, foreground: { true },
        review: { _, _, _, completion in
          let value = self.binding()
          acceptedBinding = value
          nativePhase = 5
          completion(.success(self.review(value)))
        },
        finish: { _, _, _, completion in finishCallback = completion },
        render: { _, _, _, _, _, _ in XCTFail("render is outside this test") },
        abortHandle: { _ in 0 },
        abortLease: { _ in abortedLeases += 1; return 0 }, abortBatchLease: { _ in 0 },
        clearCamera: { _ in }, event: { _ in }
      )
      let id = String(repeating: "f", count: 64)
      let adopted = try! coordinator.adopt(
        id: id, begin: scan(), storageOwner: try! gate.reserveOwner()
      ).get()
      nativePhase = 2
      _ = coordinator.acceptFrame(scan(), handle: adopted.handle)
      nativePhase = 3
      XCTAssertTrue(coordinator.cameraStopped(handle: adopted.handle, nativeStatus: 0) { true })
      coordinator.acknowledgeHidden(id: id) { _ = try? $0.get() }
      var outcomes: [Result<[String: Any], IOSVaultFailure>] = []
      coordinator.finish(id: id, binding: acceptedBinding!.dictionary()!) { outcomes.append($0) }
      XCTAssertNotNil(finishCallback)

      XCTAssertTrue(coordinator.cancel(id: id))
      XCTAssertEqual(outcomes.count, 1)
      XCTAssertEqual(outcomes.first?.failure, .cancelled)

      let allocation = vault_custody_dictionary().response
      let response = IOSSharedSpendCanonicalResponse(
        VaultNativeFinishResult(status: 0, response: allocation)
      )
      finishCallback?(.success((token(41), response)))
      XCTAssertEqual(outcomes.count, 1)
      XCTAssertEqual(abortedLeases, 1)
      XCTAssertNil(response.withBytes { $0.count })
      coordinator.acknowledgeConcealed(id: id, displayId: nil) { _ = try? $0.get() }
      XCTAssertFalse(coordinator.hasOwner)
    }
  }

  func testCancellationCompletesDelayedRenderOnceAndErasesLateFrames() {
    onMain {
      let gate = IOSVaultStorageGate()
      var nativePhase: UInt32 = 1
      var acceptedBinding: IOSSharedSpendBinding?
      var renderCallback: ((Result<IOSSharedSpendFrames, IOSVaultFailure>) -> Void)?
      var abortedLeases = 0
      let coordinator = IOSSharedSpendCoordinator(
        inspectPhase: { _ in self.phase(nativePhase) }, inspectProfile: { _ in 1 }, foreground: { true },
        review: { _, _, _, completion in
          let value = self.binding()
          acceptedBinding = value
          nativePhase = 5
          completion(.success(self.review(value)))
        },
        finish: { _, _, _, completion in
          nativePhase = 8
          completion(.success((self.token(61), IOSSharedSpendCanonicalResponse(
            VaultNativeFinishResult(status: 0, response: VaultMobileBuffer(data: nil, len: 0))
          ))))
        },
        render: { _, _, _, _, _, completion in renderCallback = completion },
        abortHandle: { _ in 0 },
        abortLease: { _ in abortedLeases += 1; return 0 }, abortBatchLease: { _ in 0 },
        clearCamera: { _ in }, event: { _ in }
      )
      let id = String(repeating: "1", count: 64)
      let adopted = try! coordinator.adopt(
        id: id, begin: scan(), storageOwner: try! gate.reserveOwner()
      ).get()
      nativePhase = 2
      _ = coordinator.acceptFrame(scan(), handle: adopted.handle)
      nativePhase = 3
      XCTAssertTrue(coordinator.cameraStopped(handle: adopted.handle, nativeStatus: 0) { true })
      coordinator.acknowledgeHidden(id: id) { _ = try? $0.get() }
      var outcomes: [Result<[String: Any], IOSVaultFailure>] = []
      coordinator.finish(id: id, binding: acceptedBinding!.dictionary()!) { outcomes.append($0) }
      XCTAssertNotNil(renderCallback)
      let lateFrames = frames(acceptedBinding!)!

      XCTAssertTrue(coordinator.cancel(id: id))
      XCTAssertEqual(outcomes.count, 1)
      XCTAssertEqual(outcomes.first?.failure, .cancelled)
      XCTAssertEqual(abortedLeases, 1)

      renderCallback?(.success(lateFrames))
      XCTAssertEqual(outcomes.count, 1)
      XCTAssertNil(lateFrames.frame(at: 0)?.string())
      coordinator.acknowledgeConcealed(id: id, displayId: nil) { _ = try? $0.get() }
      XCTAssertFalse(coordinator.hasOwner)
    }
  }

  func testSigningRoundHiddenAcknowledgementPreservesNetworkCauseAndCleanup() {
    onMain {
      for (status, expected, malformed): (UInt32, IOSVaultFailure, Bool) in [
        (5, .expired, false), (11, .networkMismatch, false),
        (21, .oneTimeAddressVerificationDisabled, false), (21, .native, true),
        (26, .roundContinuationUnavailable, false), (26, .native, true),
        (3, .bindingMismatch, false), (9, .storage, false), (99, .native, false)
      ] {
        let id = String(repeating: "a", count: 64)
        let gate = IOSVaultStorageGate()
        let owner = try! gate.reserveOwner()
        var cancelled = 0
        var completions = 0
        var observed: IOSVaultFailure?
        var events: [[String: Any]] = []
        let coordinator = IOSSigningRoundCoordinator(
          foreground: { true },
          acknowledge: { _, done in
            var result = VaultRoundHiddenAcknowledgeResult(); result.status = status
            if malformed { result.review = self.token(12) }
            done(result)
          },
          review: { _, _, _, done in XCTFail("Failed intake must not review"); done(.failure(.native)) },
          finish: { _, _, _, _, _, done in XCTFail("Failed intake must not authenticate/sign"); done(.failure(.native)) },
          redisplay: { _, _, _, _, done in XCTFail("Failed intake must not redisplay"); done(.failure(.native)) },
          frame: { _, _, _, _, _, _, _, done in XCTFail("Failed intake must not display"); done(.failure(.native)) },
          cancelIntake: { _ in cancelled += 1; return 0 }, concealRequest: { _ in XCTFail("No review token"); return 0 },
          terminalCancel: { _ in XCTFail("No signed terminal token"); return 0 }, clearCamera: { _ in },
          makeAlias: { String(repeating: "b", count: 64) }, event: { events.append($0) }
        )
        let adopted = try! coordinator.adopt(id: id, begin: self.roundScan(10), storageOwner: owner).get()
        _ = coordinator.acceptFrame(self.roundScan(10, state: 3, unique: 1, expected: 1), handle: adopted.handle)
        XCTAssertTrue(coordinator.cameraStopped(handle: adopted.handle, result: self.roundHidden(11), completeCamera: { true }))
        coordinator.acknowledgeHidden(id: id, handle: adopted.handle) { result in
          completions += 1; observed = result.failure
        }
        XCTAssertEqual(observed, expected, "Native status \(status)")
        XCTAssertEqual(completions, 1); XCTAssertEqual(cancelled, 1)
        XCTAssertFalse(coordinator.hasOwner)
        XCTAssertEqual(coordinator.hasCleanupFault, expected == .storage)
        XCTAssertFalse(owner.isCurrent)
        let code = expected.channelCode.replacingOccurrences(of: "vault_", with: "")
        XCTAssertEqual((events.last?["result"] as? [String: Any])?["code"] as? String, code)
        if expected == .storage {
          XCTAssertTrue(gate.hasCleanupFault)
          do {
            let unexpected = try gate.reserveOwner()
            unexpected.close()
            XCTFail("Storage fault must block another owner")
          } catch {
            XCTAssertEqual(error as? IOSVaultFailure, .storage)
          }
        } else {
          XCTAssertFalse(gate.hasCleanupFault)
          let fresh = try! gate.reserveOwner(); fresh.close()
        }
      }
    }
  }

  func testSigningRoundHiddenAcknowledgementRequiresCurrentStageAlias() {
    onMain {
      let id = String(repeating: "a", count: 64)
      let aliases = ["1", "2", "3", "4", "5", "6"].map {
        String(repeating: $0, count: 64)
      }
      var nextAlias = 0
      var acknowledgement: ((VaultRoundHiddenAcknowledgeResult) -> Void)?
      var acknowledged = 0
      var redisplayRoundIndex = 0
      let gate = IOSVaultStorageGate()
      let owner = try! gate.reserveOwner()
      let coordinator = IOSSigningRoundCoordinator(
        foreground: { true },
        acknowledge: { _, completion in acknowledged += 1; acknowledgement = completion },
        review: { _, _, _, completion in
          completion(.success((self.roundReview(
            operationId: String(repeating: "ab", count: 32), roundIndex: 0
          ), self.roundLifetime())))
        },
        finish: { _, _, _, _, _, completion in
          completion(.success((self.roundReplay(12).response, self.roundLifetime())))
        },
        redisplay: { _, _, _, _, completion in
          completion(.success((self.roundFrames(roundIndex: redisplayRoundIndex), self.roundLifetime())))
        },
        frame: { _, _, _, _, _, _, _, done in done(.failure(.unavailable)) }, cancelIntake: { _ in 0 }, concealRequest: { _ in 0 }, terminalCancel: { _ in 0 },
        clearCamera: { _ in },
        makeAlias: { defer { nextAlias += 1 }; return aliases[nextAlias] },
        event: { _ in }
      )

      let first = try! coordinator.adopt(
        id: id, begin: roundScan(10), storageOwner: owner
      ).get()
      _ = coordinator.acceptFrame(
        roundScan(10, state: 3, unique: 1, expected: 1), handle: first.handle
      )
      XCTAssertTrue(coordinator.cameraStopped(
        handle: first.handle, result: roundHidden(11), completeCamera: { true }
      ))
      var reviewed: [String: Any]?
      coordinator.acknowledgeHidden(id: id, handle: first.handle) { reviewed = try? $0.get() }
      acknowledgement?(roundReviewed(12))
      XCTAssertEqual(acknowledged, 1)
      XCTAssertEqual(reviewed?["outcome"] as? String, "reviewed")
      var signed: [String: Any]?
      coordinator.finish(
        id: id,
        reviewId: reviewed!["reviewId"] as! String,
        binding: reviewed!["binding"] as! String
      ) { signed = try? $0.get() }
      XCTAssertEqual(try! coordinator.concealResponse(
        id: id, displayId: signed!["displayId"] as! String
      ).get()["status"] as? String, "hidden")

      let second = try! coordinator.adopt(
        id: id, begin: roundScan(
          20, state: 4, lifetimeKind: IOSQrLifetime.untimedTag, remainingMs: 0
        ), storageOwner: owner
      ).get()
      XCTAssertTrue(second.stagedFinalCandidate)
      _ = coordinator.acceptFrame(
        roundScan(20, state: 3, unique: 1, expected: 1), handle: second.handle
      )
      XCTAssertTrue(coordinator.cameraStopped(
        handle: second.handle, result: roundHidden(21), completeCamera: { true }
      ))

      var staleFailure: IOSVaultFailure?
      coordinator.acknowledgeHidden(id: id, handle: first.handle) { staleFailure = $0.failure }
      XCTAssertEqual(staleFailure, .busy)
      XCTAssertEqual(acknowledged, 1)
      var secondReplay: [String: Any]?
      coordinator.acknowledgeHidden(id: id, handle: second.handle) {
        secondReplay = try? $0.get()
      }
      XCTAssertEqual(acknowledged, 2)
      acknowledgement?(roundReplay(12))
      XCTAssertEqual(secondReplay?["outcome"] as? String, "replay")
      XCTAssertEqual(secondReplay?["ownerId"] as? String, id)
      XCTAssertEqual(try! coordinator.concealResponse(
        id: id, displayId: secondReplay!["displayId"] as! String
      ).get()["status"] as? String, "hidden")
      redisplayRoundIndex = 1
      var redisplayFailure: IOSVaultFailure?
      coordinator.redisplayResponse(id: id) { redisplayFailure = $0.failure }
      XCTAssertEqual(redisplayFailure, .native)
    }
  }

  func testSigningRoundFinalReplacementAdoptsFreshPolicyInBothDirections() {
    onMain {
      for oldTimed in [true, false] {
        let id = String(repeating: "a", count: 64)
        let oldKind = oldTimed ? IOSQrLifetime.timedTag : IOSQrLifetime.untimedTag
        let oldRemaining: UInt32 = oldTimed ? 40_000 : 0
        let freshKind = oldTimed ? IOSQrLifetime.untimedTag : IOSQrLifetime.timedTag
        let freshRemaining: UInt32 = oldTimed ? 0 : 30_000
        let oldLifetime: IOSQrLifetime = oldTimed ? .timed(deadline: 140) : .untimed
        let freshLifetime: IOSQrLifetime = oldTimed ? .untimed : .timed(deadline: 130)
        var alias = 0
        var acknowledgement: ((VaultRoundHiddenAcknowledgeResult) -> Void)?
        var reviewOperationId = String(repeating: "ab", count: 32)
        var reviewRoundIndex = 0
        var reviewLifetime = oldLifetime
        var clock: TimeInterval = 100
        let gate = IOSVaultStorageGate()
        let owner = try! gate.reserveOwner()
        let coordinator = IOSSigningRoundCoordinator(
          now: { clock }, foreground: { true },
          acknowledge: { _, completion in acknowledgement = completion },
          review: { _, _, _, completion in
            completion(.success((self.roundReview(
              operationId: reviewOperationId, roundIndex: reviewRoundIndex
            ), reviewLifetime)))
          },
          finish: { _, _, _, _, _, completion in
            completion(.success((self.roundReplay(12).response, oldLifetime)))
          },
          redisplay: { _, _, _, _, completion in
            completion(.success((self.roundFrames(roundIndex: 0), oldLifetime)))
          },
          frame: { _, _, _, _, _, _, _, done in done(.failure(.unavailable)) }, cancelIntake: { _ in 0 }, concealRequest: { _ in 0 }, terminalCancel: { _ in 0 },
          clearCamera: { _ in },
          makeAlias: {
            defer { alias += 1 }
            return String(format: "%064llx", UInt64(alias + 1))
          },
          event: { _ in }
        )

        let first = try! coordinator.adopt(
          id: id, begin: roundScan(10, lifetimeKind: oldKind, remainingMs: oldRemaining),
          storageOwner: owner
        ).get()
        _ = coordinator.acceptFrame(
          roundScan(10, state: 3, unique: 1, expected: 1,
                    lifetimeKind: oldKind, remainingMs: oldRemaining),
          handle: first.handle
        )
        XCTAssertTrue(coordinator.cameraStopped(
          handle: first.handle,
          result: roundHidden(11, lifetimeKind: oldKind, remainingMs: oldRemaining),
          completeCamera: { true }
        ))
        var reviewed: [String: Any]?
        coordinator.acknowledgeHidden(id: id, handle: first.handle) {
          reviewed = try? $0.get()
        }
        acknowledgement?(roundReviewed(
          12, lifetimeKind: oldKind, remainingMs: oldRemaining
        ))
        var signed: [String: Any]?
        coordinator.finish(
          id: id,
          reviewId: reviewed!["reviewId"] as! String,
          binding: reviewed!["binding"] as! String
        ) { signed = try? $0.get() }
        XCTAssertEqual(try! coordinator.concealResponse(
          id: id, displayId: signed!["displayId"] as! String
        ).get()["status"] as? String, "hidden")

        let admitted = roundScan(
          20, state: 4, lifetimeKind: IOSQrLifetime.untimedTag, remainingMs: 0
        )
        if oldTimed { clock = 141 }
        let second = try! coordinator.adopt(
          id: id, begin: admitted,
          storageOwner: owner
        ).get()
        XCTAssertTrue(second.stagedFinalCandidate)
        _ = coordinator.acceptFrame(
          roundScan(20, state: 3, unique: 1, expected: 1,
                    lifetimeKind: freshKind, remainingMs: freshRemaining),
          handle: second.handle
        )
        XCTAssertTrue(coordinator.cameraStopped(
          handle: second.handle, result: roundHidden(
            21, lifetimeKind: freshKind, remainingMs: freshRemaining
          ),
          completeCamera: { true }
        ))
        reviewOperationId = String(repeating: "cd", count: 32)
        reviewRoundIndex = 0
        reviewLifetime = freshLifetime
        var replacement: [String: Any]?
        coordinator.acknowledgeHidden(id: id, handle: second.handle) {
          replacement = try? $0.get()
        }
        acknowledgement?(roundReviewed(
          22, outcome: 3, lifetimeKind: freshKind, remainingMs: freshRemaining
        ))

        XCTAssertEqual(replacement?["outcome"] as? String, "replaced")
        XCTAssertNotEqual(replacement?["ownerId"] as? String, id)
        XCTAssertEqual(
          ((replacement?["review"] as? [String: Any])?["round_index"] as? NSNumber)?.intValue,
          0
        )
        let lifetime = replacement?["lifetime"] as? [String: Any]
        XCTAssertEqual(lifetime?["kind"] as? String, oldTimed ? "untimed" : "timed")
        if !oldTimed { XCTAssertEqual((lifetime?["remainingMs"] as? NSNumber)?.uint32Value, 30_000) }
      }
    }
  }

  func testSigningRoundFramesAreSerializedTypedAndFencedAfterConceal() {
    onMain {
      let id = String(repeating: "a", count: 64)
      let operationId = String(repeating: "ab", count: 32)
      var alias = 0
      var acknowledgement: ((VaultRoundHiddenAcknowledgeResult) -> Void)?
      var frameRequests = 0
      var frameCompletions: [
        (Result<(IOSSharedSpendFrame, IOSQrLifetime), IOSVaultFailure>) -> Void
      ] = []
      let gate = IOSVaultStorageGate()
      let owner = try! gate.reserveOwner()
      let coordinator = IOSSigningRoundCoordinator(
        now: { 100 }, foreground: { true },
        acknowledge: { _, completion in acknowledgement = completion },
        review: { _, _, _, completion in
          completion(.success((
            self.roundReview(operationId: operationId, roundIndex: 0, fragmentCount: 32),
            self.roundLifetime(now: 100)
          )))
        },
        finish: { _, _, _, _, _, completion in
          completion(.success((
            self.roundReplay(30).response, self.roundLifetime(now: 100)
          )))
        },
        redisplay: { _, _, _, _, completion in
          completion(.success((
            self.roundFrames(roundIndex: 0, frameCount: 32), self.roundLifetime(now: 100)
          )))
        },
        frame: { _, _, _, _, _, _, _, completion in
          frameRequests += 1
          frameCompletions.append(completion)
        },
        cancelIntake: { _ in 0 }, concealRequest: { _ in 0 }, terminalCancel: { _ in 0 },
        clearCamera: { _ in },
        makeAlias: {
          defer { alias += 1 }
          return String(format: "%064llx", UInt64(alias + 1))
        },
        event: { _ in }
      )

      let adopted = try! coordinator.adopt(
        id: id, begin: roundScan(10), storageOwner: owner
      ).get()
      _ = coordinator.acceptFrame(
        roundScan(10, state: 3, unique: 1, expected: 1), handle: adopted.handle
      )
      XCTAssertTrue(coordinator.cameraStopped(
        handle: adopted.handle, result: roundHidden(11), completeCamera: { true }
      ))
      var reviewed: [String: Any]?
      coordinator.acknowledgeHidden(id: id, handle: adopted.handle) {
        reviewed = try? $0.get()
      }
      acknowledgement?(roundReviewed(12))
      var response: [String: Any]?
      coordinator.finish(
        id: id,
        reviewId: reviewed!["reviewId"] as! String,
        binding: reviewed!["binding"] as! String
      ) { response = try? $0.get() }
      let firstDisplay = response!["displayId"] as! String

      var firstReply: Result<[String: Any], IOSVaultFailure>?
      coordinator.frame(id: id, displayId: firstDisplay, index: 31) { firstReply = $0 }
      var overlappingFailure: IOSVaultFailure?
      coordinator.frame(id: id, displayId: firstDisplay, index: 31) {
        overlappingFailure = $0.failure
      }
      XCTAssertEqual(frameRequests, 1)
      XCTAssertEqual(overlappingFailure, .native)

      let firstFrame = IOSSharedSpendFrame(size: 21, modules: [UInt8](repeating: 0x31, count: 441))
      frameCompletions.removeFirst()(.success((firstFrame, roundLifetime(now: 100))))
      let value = try! firstReply!.get()
      XCTAssertEqual(
        Set(value.keys),
        ["version", "id", "displayId", "index", "count", "size", "modules"]
      )
      XCTAssertEqual(value["version"] as? Int, 1)
      XCTAssertEqual(value["id"] as? String, id)
      XCTAssertEqual(value["displayId"] as? String, firstDisplay)
      XCTAssertEqual(value["index"] as? Int, 31)
      XCTAssertEqual(value["count"] as? Int, 32)
      XCTAssertEqual(value["size"] as? Int, 21)
      XCTAssertEqual(
        (value["modules"] as? FlutterStandardTypedData)?.data,
        Data(repeating: 0x31, count: 441)
      )
      XCTAssertNil(firstFrame.string())

      XCTAssertEqual(
        try! coordinator.concealResponse(id: id, displayId: firstDisplay).get()["status"] as? String,
        "hidden"
      )
      var redisplayed: [String: Any]?
      coordinator.redisplayResponse(id: id) { redisplayed = try? $0.get() }
      let secondDisplay = redisplayed!["displayId"] as! String
      var staleFailure: IOSVaultFailure?
      coordinator.frame(id: id, displayId: secondDisplay, index: 31) {
        staleFailure = $0.failure
      }
      XCTAssertEqual(frameRequests, 2)
      XCTAssertEqual(
        try! coordinator.concealResponse(id: id, displayId: secondDisplay).get()["status"] as? String,
        "hidden"
      )
      XCTAssertTrue(coordinator.hasPrivatePresentation)
      let staleFrame = IOSSharedSpendFrame(size: 21, modules: [UInt8](repeating: 0x30, count: 441))
      frameCompletions.removeFirst()(.success((staleFrame, roundLifetime(now: 100))))
      XCTAssertEqual(staleFailure, .cancelled)
      XCTAssertNil(staleFrame.string())
      XCTAssertFalse(coordinator.hasPrivatePresentation)
    }
  }

  func testSigningRoundCancelledFinalCandidateDoesNotRestoreExpiredPredecessor() {
    onMain {
      let id = String(repeating: "a", count: 64)
      let operationId = String(repeating: "ab", count: 32)
      let oldLifetime = IOSQrLifetime.timed(deadline: 101)
      var clock: TimeInterval = 100
      var alias = 0
      var acknowledgement: ((VaultRoundHiddenAcknowledgeResult) -> Void)?
      var terminalCount = 0
      let gate = IOSVaultStorageGate()
      let owner = try! gate.reserveOwner()
      let coordinator = IOSSigningRoundCoordinator(
        now: { clock }, foreground: { true },
        acknowledge: { _, completion in acknowledgement = completion },
        review: { _, _, _, completion in
          completion(.success((self.roundReview(
            operationId: operationId, roundIndex: 0
          ), oldLifetime)))
        },
        finish: { _, _, _, _, _, completion in
          completion(.success((self.roundReplay(30).response, oldLifetime)))
        },
        redisplay: { _, _, _, _, completion in
          completion(.success((self.roundFrames(roundIndex: 0), oldLifetime)))
        },
        frame: { _, _, _, _, _, _, _, done in done(.failure(.unavailable)) }, cancelIntake: { _ in 0 }, concealRequest: { _ in 0 },
        terminalCancel: { _ in terminalCount += 1; return 0 },
        clearCamera: { _ in },
        makeAlias: {
          defer { alias += 1 }
          return String(format: "%064llx", UInt64(alias + 1))
        },
        event: { _ in }
      )

      let first = try! coordinator.adopt(
        id: id, begin: roundScan(30, remainingMs: 1_000), storageOwner: owner
      ).get()
      _ = coordinator.acceptFrame(
        roundScan(30, state: 3, unique: 1, expected: 1, remainingMs: 1_000),
        handle: first.handle
      )
      XCTAssertTrue(coordinator.cameraStopped(
        handle: first.handle, result: roundHidden(31, remainingMs: 1_000),
        completeCamera: { true }
      ))
      var reviewed: [String: Any]?
      coordinator.acknowledgeHidden(id: id, handle: first.handle) {
        reviewed = try? $0.get()
      }
      acknowledgement?(roundReviewed(32, remainingMs: 1_000))
      var response: [String: Any]?
      coordinator.finish(
        id: id,
        reviewId: reviewed!["reviewId"] as! String,
        binding: reviewed!["binding"] as! String
      ) { response = try? $0.get() }
      XCTAssertEqual(try! coordinator.concealResponse(
        id: id, displayId: response!["displayId"] as! String
      ).get()["status"] as? String, "hidden")

      let admitted = roundScan(
        40, state: 4, lifetimeKind: IOSQrLifetime.untimedTag, remainingMs: 0
      )
      clock = 102
      let candidate = try! coordinator.adopt(
        id: id, begin: admitted, storageOwner: owner
      ).get()
      XCTAssertEqual(try! coordinator.cancelScan(
        id: id, handle: candidate.handle
      ).get()["status"] as? String, "revoked")
      XCTAssertFalse(coordinator.hasOwner)
      XCTAssertEqual(terminalCount, 1)
    }
  }

  func testSigningRoundDeniedFinishRetainsOwnerWithoutOldResponse() {
    onMain {
      let id = String(repeating: "a", count: 64)
      let operationId = String(repeating: "ab", count: 32)
      let aliases = ["1", "2", "3", "4", "5", "6"].map {
        String(repeating: $0, count: 64)
      }
      var nextAlias = 0
      var acknowledgement: ((VaultRoundHiddenAcknowledgeResult) -> Void)?
      var reviewCompletion: ((Result<(IOSSigningRoundReview, IOSQrLifetime), IOSVaultFailure>) -> Void)?
      var finishCompletion: ((Result<(VaultRoundResponseHandle, IOSQrLifetime), IOSVaultFailure>) -> Void)?
      var requestRetireCount = 0
      var terminalCount = 0
      let gate = IOSVaultStorageGate()
      let owner = try! gate.reserveOwner()
      let coordinator = IOSSigningRoundCoordinator(
        foreground: { true }, acknowledge: { _, completion in acknowledgement = completion },
        review: { _, _, _, completion in reviewCompletion = completion },
        finish: { _, _, _, _, _, completion in finishCompletion = completion },
        redisplay: { _, _, _, _, completion in
          completion(.success((self.roundFrames(), self.roundLifetime())))
        },
        frame: { _, _, _, _, _, _, _, done in done(.failure(.unavailable)) }, cancelIntake: { _ in 0 },
        concealRequest: { _ in requestRetireCount += 1; return 0 },
        terminalCancel: { _ in terminalCount += 1; return 0 },
        clearCamera: { _ in },
        makeAlias: { defer { nextAlias += 1 }; return aliases[nextAlias] },
        event: { _ in }
      )

      let first = try! coordinator.adopt(
        id: id, begin: roundScan(30), storageOwner: owner
      ).get()
      _ = coordinator.acceptFrame(
        roundScan(30, state: 3, unique: 1, expected: 1), handle: first.handle
      )
      XCTAssertTrue(coordinator.cameraStopped(
        handle: first.handle, result: roundHidden(31), completeCamera: { true }
      ))
      var firstReview: [String: Any]?
      coordinator.acknowledgeHidden(id: id, handle: first.handle) {
        firstReview = try? $0.get()
      }
      acknowledgement?(roundReviewed(32))
      reviewCompletion?(.success((
        roundReview(operationId: operationId, roundIndex: 0), roundLifetime()
      )))
      var firstResponse: [String: Any]?
      coordinator.finish(
        id: id,
        reviewId: firstReview!["reviewId"] as! String,
        binding: firstReview!["binding"] as! String
      ) { firstResponse = try? $0.get() }
      finishCompletion?(.success((roundReplay(32).response, roundLifetime())))
      XCTAssertEqual(try! coordinator.concealResponse(
        id: id, displayId: firstResponse!["displayId"] as! String
      ).get()["status"] as? String, "hidden")

      let second = try! coordinator.adopt(
        id: id, begin: roundScan(40), storageOwner: owner
      ).get()
      _ = coordinator.acceptFrame(
        roundScan(40, state: 3, unique: 1, expected: 1), handle: second.handle
      )
      XCTAssertTrue(coordinator.cameraStopped(
        handle: second.handle, result: roundHidden(41), completeCamera: { true }
      ))
      var reviewed: [String: Any]?
      coordinator.acknowledgeHidden(id: id, handle: second.handle) { reviewed = try? $0.get() }
      acknowledgement?(roundReviewed(42))
      reviewCompletion?(.success((roundReview(operationId: operationId), roundLifetime())))

      XCTAssertEqual(reviewed?["ownerId"] as? String, id)
      var finishFailure: IOSVaultFailure?
      coordinator.finish(
        id: id,
        reviewId: reviewed!["reviewId"] as! String,
        binding: reviewed!["binding"] as! String
      ) { finishFailure = $0.failure }
      finishCompletion?(.failure(.denied))
      XCTAssertEqual(finishFailure, .denied)
      XCTAssertEqual(requestRetireCount, 0)
      XCTAssertEqual(terminalCount, 1)
      XCTAssertTrue(coordinator.canStart(id: id))
      var redisplayFailure: IOSVaultFailure?
      coordinator.redisplayResponse(id: id) { redisplayFailure = $0.failure }
      XCTAssertEqual(redisplayFailure, .cancelled)
    }
  }

  func testSigningRoundTypedAuthenticationRetainsFrozenReviewForFreshRetry() {
    onMain {
      for failure in [IOSVaultFailure.authenticationCancelled, .authenticationFailed, .authenticationLocked,
                      .authenticationTimeout, .authenticationUnavailable] {
      let id = String(repeating: "a", count: 64)
      let operationId = String(repeating: "ab", count: 32)
      let aliases = ["1", "2", "3", "4", "5", "6"].map {
        String(repeating: $0, count: 64)
      }
      var nextAlias = 0
      var acknowledgement: ((VaultRoundHiddenAcknowledgeResult) -> Void)?
      var reviewCompletion: ((Result<(IOSSigningRoundReview, IOSQrLifetime), IOSVaultFailure>) -> Void)?
      var finishCompletion: ((Result<(VaultRoundResponseHandle, IOSQrLifetime), IOSVaultFailure>) -> Void)?
      var requestRetireCount = 0
      var terminalCount = 0
      var now: TimeInterval = 100
      var finishDeadlines: [TimeInterval] = []
      var redisplayRoundIndex = 0
      let gate = IOSVaultStorageGate()
      let owner = try! gate.reserveOwner()
      let coordinator = IOSSigningRoundCoordinator(
        now: { now }, foreground: { true }, acknowledge: { _, completion in acknowledgement = completion },
        review: { _, _, _, completion in reviewCompletion = completion },
        finish: { _, _, deadline, _, _, completion in
          finishDeadlines.append(deadline); finishCompletion = completion
        },
        redisplay: { _, _, _, _, completion in
          completion(.success((self.roundFrames(roundIndex: redisplayRoundIndex), self.roundLifetime(now: now))))
        },
        frame: { _, _, _, _, _, _, _, done in done(.failure(.unavailable)) }, cancelIntake: { _ in 0 },
        concealRequest: { _ in requestRetireCount += 1; return 0 },
        terminalCancel: { _ in terminalCount += 1; return 0 },
        clearCamera: { _ in },
        makeAlias: { defer { nextAlias += 1 }; return aliases[nextAlias] },
        event: { _ in }
      )

      let first = try! coordinator.adopt(
        id: id, begin: roundScan(30), storageOwner: owner
      ).get()
      _ = coordinator.acceptFrame(
        roundScan(30, state: 3, unique: 1, expected: 1), handle: first.handle
      )
      XCTAssertTrue(coordinator.cameraStopped(
        handle: first.handle, result: roundHidden(31), completeCamera: { true }
      ))
      var firstReview: [String: Any]?
      coordinator.acknowledgeHidden(id: id, handle: first.handle) {
        firstReview = try? $0.get()
      }
      acknowledgement?(roundReviewed(32))
      reviewCompletion?(.success((
        roundReview(operationId: operationId, roundIndex: 0), roundLifetime(now: now)
      )))
      var firstResponse: [String: Any]?
      coordinator.finish(
        id: id,
        reviewId: firstReview!["reviewId"] as! String,
        binding: firstReview!["binding"] as! String
      ) { firstResponse = try? $0.get() }
      finishCompletion?(.success((roundReplay(32).response, roundLifetime(now: now))))
      XCTAssertEqual(try! coordinator.concealResponse(
        id: id, displayId: firstResponse!["displayId"] as! String
      ).get()["status"] as? String, "hidden")

      let second = try! coordinator.adopt(
        id: id, begin: roundScan(40), storageOwner: owner
      ).get()
      _ = coordinator.acceptFrame(
        roundScan(40, state: 3, unique: 1, expected: 1), handle: second.handle
      )
      XCTAssertTrue(coordinator.cameraStopped(
        handle: second.handle, result: roundHidden(41), completeCamera: { true }
      ))
      var reviewed: [String: Any]?
      coordinator.acknowledgeHidden(id: id, handle: second.handle) { reviewed = try? $0.get() }
      acknowledgement?(roundReviewed(42))
      reviewCompletion?(.success((roundReview(operationId: operationId), roundLifetime(now: now))))

      XCTAssertEqual(reviewed?["ownerId"] as? String, id)
      var finishFailure: IOSVaultFailure?
      coordinator.finish(
        id: id,
        reviewId: reviewed!["reviewId"] as! String,
        binding: reviewed!["binding"] as! String
      ) { finishFailure = $0.failure }
      now = 110
      finishCompletion?(.failure(failure))
      XCTAssertEqual(finishFailure, failure)
      XCTAssertEqual(requestRetireCount, 0)
      XCTAssertEqual(terminalCount, 0)
      XCTAssertFalse(coordinator.canStart(id: id))
      var redisplayFailure: IOSVaultFailure?
      coordinator.redisplayResponse(id: id) { redisplayFailure = $0.failure }
      XCTAssertEqual(redisplayFailure, .cancelled)
      finishFailure = nil
      var retriedResponse: [String: Any]?
      coordinator.finish(id: id, reviewId: reviewed!["reviewId"] as! String,
        binding: reviewed!["binding"] as! String) {
          finishFailure = $0.failure
          retriedResponse = try? $0.get()
        }
      XCTAssertNil(finishFailure, "A fresh approval must reach its native finish callback")
      XCTAssertEqual(finishDeadlines, [136, 136, 136], "Authentication retry retains the original absolute review bound")
      redisplayRoundIndex = 1
      finishCompletion?(.success((roundReplay(42).response, roundLifetime(now: now))))
      XCTAssertNil(finishFailure)
      XCTAssertEqual(retriedResponse?["phase"] as? String, "response")
      XCTAssertEqual(terminalCount, 0)
      }
    }
  }

  func testSigningRoundRejectedReplacementStagesRetainSignedPredecessorWithoutAnotherApproval() {
    onMain {
      let id = String(repeating: "a", count: 64)
      let operationId = String(repeating: "ab", count: 32)
      var alias = 0
      var acknowledgement: ((VaultRoundHiddenAcknowledgeResult) -> Void)?
      var reviewCalls = 0
      var finishCalls = 0
      var redisplayCalls = 0
      var redisplayDeadlines: [TimeInterval] = []
      var events: [[String: Any]] = []
      let gate = IOSVaultStorageGate()
      let owner = try! gate.reserveOwner()
      let response = roundReplay(70).response
      let coordinator = IOSSigningRoundCoordinator(
        now: { 100 }, foreground: { true },
        acknowledge: { _, completion in acknowledgement = completion },
        review: { _, _, _, completion in
          reviewCalls += 1
          completion(.success((self.roundReview(operationId: operationId), self.roundLifetime(now: 100))))
        },
        finish: { _, _, _, _, _, completion in
          finishCalls += 1
          completion(.success((response, self.roundLifetime(now: 100))))
        },
        redisplay: { actual, deadline, _, _, completion in
          redisplayCalls += 1
          redisplayDeadlines.append(deadline)
          XCTAssertEqual(
            withUnsafeBytes(of: actual) { Array($0) },
            withUnsafeBytes(of: response) { Array($0) }
          )
          completion(.success((self.roundFrames(roundIndex: 1), self.roundLifetime(now: 100))))
        },
        frame: { _, _, _, _, _, _, _, done in done(.failure(.unavailable)) }, cancelIntake: { _ in 0 }, concealRequest: { _ in 0 }, terminalCancel: { _ in 0 },
        clearCamera: { _ in },
        makeAlias: {
          defer { alias += 1 }
          return String(format: "%064llx", UInt64(alias + 1))
        },
        event: { events.append($0) }
      )

      let first = try! coordinator.adopt(
        id: id, begin: roundScan(10), storageOwner: owner
      ).get()
      _ = coordinator.acceptFrame(
        roundScan(10, state: 3, unique: 1, expected: 1), handle: first.handle
      )
      XCTAssertTrue(coordinator.cameraStopped(
        handle: first.handle, result: roundHidden(11), completeCamera: { true }
      ))
      var reviewed: [String: Any]?
      coordinator.acknowledgeHidden(id: id, handle: first.handle) { reviewed = try? $0.get() }
      acknowledgement?(roundReviewed(12))
      var signed: [String: Any]?
      coordinator.finish(
        id: id,
        reviewId: reviewed!["reviewId"] as! String,
        binding: reviewed!["binding"] as! String
      ) { signed = try? $0.get() }
      XCTAssertNotNil(signed)
      XCTAssertEqual(reviewCalls, 1)
      XCTAssertEqual(finishCalls, 1)
      XCTAssertEqual(redisplayCalls, 1)
      XCTAssertEqual(try! coordinator.concealResponse(
        id: id, displayId: signed!["displayId"] as! String
      ).get()["status"] as? String, "hidden")

      let resourceStage = try! coordinator.adopt(
        id: id, begin: roundScan(20), storageOwner: owner
      ).get()
      XCTAssertNil(coordinator.acceptFrame(
        roundScanFailure(13), handle: resourceStage.handle
      ))
      XCTAssertTrue(coordinator.hasOwner)
      XCTAssertTrue(owner.isCurrent)
      XCTAssertTrue(coordinator.canStart(id: id))
      var afterResource: [String: Any]?
      coordinator.redisplayResponse(id: id) { afterResource = try? $0.get() }
      XCTAssertNotNil(afterResource)
      XCTAssertEqual(try! coordinator.concealResponse(
        id: id, displayId: afterResource!["displayId"] as! String
      ).get()["status"] as? String, "hidden")

      let expiryStage = try! coordinator.adopt(
        id: id, begin: roundScan(25), storageOwner: owner
      ).get()
      XCTAssertNil(coordinator.acceptFrame(
        roundScanFailure(20), handle: expiryStage.handle
      ))
      XCTAssertTrue(coordinator.hasOwner)
      XCTAssertTrue(owner.isCurrent)
      XCTAssertTrue(coordinator.canStart(id: id))
      var afterExpiry: [String: Any]?
      coordinator.redisplayResponse(id: id) { afterExpiry = try? $0.get() }
      XCTAssertNotNil(afterExpiry)
      XCTAssertEqual(try! coordinator.concealResponse(
        id: id, displayId: afterExpiry!["displayId"] as! String
      ).get()["status"] as? String, "hidden")

      let disabledStage = try! coordinator.adopt(
        id: id, begin: roundScan(27), storageOwner: owner
      ).get()
      XCTAssertNil(coordinator.acceptFrame(roundScanFailure(21), handle: disabledStage.handle))
      XCTAssertEqual((events.last?["result"] as? [String: Any])?["code"] as? String,
                     "one_time_address_verification_disabled")
      XCTAssertEqual(reviewCalls, 1)
      XCTAssertEqual(finishCalls, 1)
      XCTAssertTrue(owner.isCurrent)
      var afterDisabled: [String: Any]?
      coordinator.redisplayResponse(id: id) { afterDisabled = try? $0.get() }
      XCTAssertNotNil(afterDisabled)
      XCTAssertEqual(try! coordinator.concealResponse(
        id: id, displayId: afterDisabled!["displayId"] as! String
      ).get()["status"] as? String, "hidden")

      let wrongPrefixStage = try! coordinator.adopt(
        id: id, begin: roundScan(30), storageOwner: owner
      ).get()
      _ = coordinator.acceptFrame(
        roundScan(30, state: 3, unique: 1, expected: 1), handle: wrongPrefixStage.handle
      )
      XCTAssertTrue(coordinator.cameraStopped(
        handle: wrongPrefixStage.handle, result: roundHidden(31), completeCamera: { true }
      ))
      var wrongPrefixFailure: IOSVaultFailure?
      coordinator.acknowledgeHidden(id: id, handle: wrongPrefixStage.handle) {
        wrongPrefixFailure = $0.failure
      }
      acknowledgement?(roundHiddenFailure(2))
      XCTAssertEqual(wrongPrefixFailure, .native)
      XCTAssertTrue(coordinator.hasOwner)
      XCTAssertTrue(owner.isCurrent)
      XCTAssertTrue(coordinator.canStart(id: id))
      var afterWrongPrefix: [String: Any]?
      coordinator.redisplayResponse(id: id) { afterWrongPrefix = try? $0.get() }
      XCTAssertNotNil(afterWrongPrefix)
      XCTAssertEqual(reviewCalls, 1)
      XCTAssertEqual(finishCalls, 1)
      XCTAssertEqual(redisplayCalls, 5)
      XCTAssertEqual(redisplayDeadlines, [136, 136, 136, 136, 136])
      XCTAssertFalse(coordinator.hasCleanupFault)
      XCTAssertEqual(
        events.compactMap { ($0["result"] as? [String: Any])?["code"] as? String },
        ["resource_limit", "consensus_branch_expiry", "one_time_address_verification_disabled", "native"]
      )
    }
  }

  func testSigningRoundInternalStatusBlocksCustodyAtBeginAndDuringScan() {
    onMain {
      for failAtBegin in [true, false] {
        let gate = IOSVaultStorageGate()
        let coordinator = IOSSigningRoundCoordinator(
          foreground: { true }, acknowledge: { _, _ in XCTFail("no review") },
          review: { _, _, _, _ in XCTFail("no protected read") },
          finish: { _, _, _, _, _, _ in XCTFail("no signature") },
          redisplay: { _, _, _, _, _ in XCTFail("no redisplay") },
          frame: { _, _, _, _, _, _, _, _ in XCTFail("no frame") },
          cancelIntake: { _ in 0 }, concealRequest: { _ in 0 }, terminalCancel: { _ in 0 },
          clearCamera: { _ in }, event: { _ in })
        let owner = try! gate.reserveOwner()
        let begin = coordinator.adopt(id: String(repeating: "a", count: 64),
          begin: failAtBegin ? roundScanFailure(9) : roundScan(10), storageOwner: owner)
        if failAtBegin { XCTAssertEqual(begin.failure, .storage) }
        else {
          let handle = try! begin.get().handle
          XCTAssertNil(coordinator.acceptFrame(roundScanFailure(9), handle: handle))
        }
        XCTAssertTrue(coordinator.hasCleanupFault)
        XCTAssertFalse(coordinator.hasOwner)
        do {
          let unexpected = try gate.reserveOwner()
          unexpected.close()
          XCTFail("Storage fault must block another owner")
        } catch {
          XCTAssertEqual(error as? IOSVaultFailure, .storage)
        }
      }
    }
  }

  func testSigningRoundPreservesOnlyCanonicalTypedRequestRefusals() {
    onMain {
      for (status, expectedCode): (UInt32, String) in [
        (1, "invalid_input"), (3, "binding_mismatch"), (8, "signing_failed"),
        (11, "network_mismatch"), (13, "resource_limit"), (19, "unsupported_address"),
        (20, "consensus_branch_expiry"), (21, "one_time_address_verification_disabled"),
        (22, "unsupported_request"), (23, "unsupported_version"),
        (26, "round_continuation_unavailable"),
      ] {
        let id = String(repeating: status == 22 ? "2" : "3", count: 64)
        let gate = IOSVaultStorageGate()
        var alias = 0
        var events: [[String: Any]] = []
        let coordinator = IOSSigningRoundCoordinator(
          foreground: { true },
          acknowledge: { _, _ in XCTFail("unsupported request must not expose a review") },
          review: { _, _, _, _ in XCTFail("unsupported request must not read protected review") },
          finish: { _, _, _, _, _, _ in XCTFail("unsupported request must not authenticate or sign") },
          redisplay: { _, _, _, _, _ in XCTFail("unsupported request must not publish a response") },
          frame: { _, _, _, _, _, _, _, _ in XCTFail("unsupported request must not publish a frame") },
          cancelIntake: { _ in 0 }, concealRequest: { _ in 0 }, terminalCancel: { _ in 0 },
          clearCamera: { _ in },
          makeAlias: {
            defer { alias += 1 }
            return String(format: "%064llx", UInt64(alias + 1))
          },
          event: { events.append($0) }
        )

        let canonical = try! coordinator.adopt(
          id: id, begin: roundScan(10), storageOwner: try! gate.reserveOwner()
        ).get()
        XCTAssertNil(coordinator.acceptFrame(
          roundScanFailure(status), handle: canonical.handle
        ))
        XCTAssertEqual(
          (events.last?["result"] as? [String: Any])?["code"] as? String,
          expectedCode
        )
        XCTAssertFalse(events.contains { $0["phase"] as? String == "response" })
        XCTAssertFalse(coordinator.hasOwner)

        let malformed = try! coordinator.adopt(
          id: id, begin: roundScan(20), storageOwner: try! gate.reserveOwner()
        ).get()
        var malformedFailure = roundScanFailure(status)
        malformedFailure.scan = token(21)
        malformedFailure.unique_fragments = 1
        XCTAssertNil(coordinator.acceptFrame(
          malformedFailure, handle: malformed.handle
        ))
        XCTAssertEqual(
          (events.last?["result"] as? [String: Any])?["code"] as? String,
          "native"
        )
        XCTAssertFalse(events.contains { $0["phase"] as? String == "response" })
        XCTAssertFalse(coordinator.hasOwner)
      }
    }
  }

  func testSigningRoundPreparingCancellationWaitsForPendingDrainAndRetainsPredecessor() {
    onMain {
      let id = String(repeating: "b", count: 64)
      var alias = 0
      var acknowledgement: ((VaultRoundHiddenAcknowledgeResult) -> Void)?
      var drainCompletion: ((UInt32) -> Void)?
      var observedDrainStatuses: [UInt32] = []
      let gate = IOSVaultStorageGate()
      let owner = try! gate.reserveOwner()
      let coordinator = IOSSigningRoundCoordinator(
        now: { 100 }, foreground: { true },
        acknowledge: { _, completion in acknowledgement = completion },
        review: { _, _, _, completion in
          completion(.success((self.roundReview(
            operationId: String(repeating: "ab", count: 32), roundIndex: 0
          ), self.roundLifetime(now: 100))))
        },
        finish: { _, _, _, _, _, completion in
          completion(.success((self.roundReplay(42).response, self.roundLifetime(now: 100))))
        },
        redisplay: { _, _, _, _, completion in
          completion(.success((self.roundFrames(), self.roundLifetime(now: 100))))
        },
        frame: { _, _, _, _, _, _, _, done in done(.failure(.unavailable)) }, cancelIntake: { _ in XCTFail("Preparing cancellation must drain off the caller"); return 9 },
        drainIntake: { _, _, completion in
          observedDrainStatuses.append(4)
          drainCompletion = {
            observedDrainStatuses.append($0)
            completion($0)
          }
        },
        concealRequest: { _ in 0 }, terminalCancel: { _ in 0 }, clearCamera: { _ in },
        makeAlias: {
          defer { alias += 1 }
          return String(format: "%064llx", UInt64(alias + 1))
        },
        event: { _ in }
      )

      let predecessor = try! coordinator.adopt(
        id: id, begin: roundScan(40), storageOwner: owner
      ).get()
      _ = coordinator.acceptFrame(
        roundScan(40, state: 3, unique: 1, expected: 1), handle: predecessor.handle
      )
      XCTAssertTrue(coordinator.cameraStopped(
        handle: predecessor.handle, result: roundHidden(41), completeCamera: { true }
      ))
      var reviewed: [String: Any]?
      coordinator.acknowledgeHidden(id: id, handle: predecessor.handle) {
        reviewed = try? $0.get()
      }
      acknowledgement?(roundReviewed(42))
      var response: [String: Any]?
      coordinator.finish(
        id: id,
        reviewId: reviewed!["reviewId"] as! String,
        binding: reviewed!["binding"] as! String
      ) { response = try? $0.get() }
      XCTAssertEqual(try! coordinator.concealResponse(
        id: id, displayId: response!["displayId"] as! String
      ).get()["status"] as? String, "hidden")

      let replacement = try! coordinator.adopt(
        id: id, begin: roundScan(50, state: 4), storageOwner: owner
      ).get()
      XCTAssertTrue(replacement.stagedFinalCandidate)
      _ = coordinator.acceptFrame(
        roundScan(50, state: 3, unique: 1, expected: 1), handle: replacement.handle
      )
      XCTAssertTrue(coordinator.cameraStopped(
        handle: replacement.handle, result: roundHidden(51), completeCamera: { true }
      ))
      var preparationFailure: IOSVaultFailure?
      coordinator.acknowledgeHidden(id: id, handle: replacement.handle) {
        preparationFailure = $0.failure
      }
      XCTAssertEqual(try! coordinator.cancelScan(
        id: id, handle: replacement.handle
      ).get()["status"] as? String, "revoked")
      XCTAssertEqual(observedDrainStatuses, [4])
      XCTAssertTrue(coordinator.hasOwner)
      XCTAssertTrue(owner.isCurrent)
      XCTAssertFalse(coordinator.hasCleanupFault)

      acknowledgement?(roundReviewed(52))
      XCTAssertNil(preparationFailure)
      drainCompletion?(0)
      XCTAssertEqual(observedDrainStatuses, [4, 0])
      XCTAssertEqual(preparationFailure, .cancelled)
      XCTAssertTrue(coordinator.hasOwner)
      XCTAssertTrue(owner.isCurrent)
      XCTAssertTrue(coordinator.canStart(id: id))
      XCTAssertFalse(coordinator.hasCleanupFault)
      var retained: [String: Any]?
      coordinator.redisplayResponse(id: id) { retained = try? $0.get() }
      XCTAssertNotNil(retained)
    }
  }

  func testSigningRoundScanningTerminationDrainsBeforeClosingOwner() {
    onMain {
      let id = String(repeating: "c", count: 64)
      var drainCompletion: ((UInt32) -> Void)?
      var directCancels = 0
      let gate = IOSVaultStorageGate()
      let owner = try! gate.reserveOwner()
      let coordinator = IOSSigningRoundCoordinator(
        now: { 100 }, foreground: { true },
        acknowledge: { _, _ in XCTFail("Partial scanning must not acknowledge a request") },
        review: { _, _, _, _ in XCTFail("Partial scanning must not expose a review") },
        finish: { _, _, _, _, _, _ in XCTFail("Partial scanning must not sign") },
        redisplay: { _, _, _, _, _ in XCTFail("Partial scanning must not publish a response") },
        frame: { _, _, _, _, _, _, _, _ in XCTFail("Partial scanning must not publish a frame") },
        cancelIntake: { _ in directCancels += 1; return 2 },
        drainIntake: { _, _, completion in drainCompletion = completion },
        concealRequest: { _ in 0 }, terminalCancel: { _ in 0 }, clearCamera: { _ in },
        event: { _ in }
      )

      _ = try! coordinator.adopt(
        id: id, begin: roundScan(60), storageOwner: owner
      ).get()
      var termination: Result<[String: Any], IOSVaultFailure>?
      coordinator.terminate(id: id) { termination = $0 }

      XCTAssertNil(termination)
      XCTAssertEqual(directCancels, 0)
      XCTAssertTrue(coordinator.hasOwner)
      XCTAssertTrue(owner.isCurrent)
      XCTAssertFalse(coordinator.hasCleanupFault)

      drainCompletion?(0)

      XCTAssertEqual(try! termination!.get()["status"] as? String, "closed")
      XCTAssertEqual(directCancels, 1)
      XCTAssertFalse(coordinator.hasOwner)
      XCTAssertFalse(owner.isCurrent)
      XCTAssertFalse(coordinator.hasCleanupFault)
    }
  }

  func testSigningRoundScanningTerminationPreservesDrainFailure() {
    onMain {
      let id = String(repeating: "d", count: 64)
      var drainCompletion: ((UInt32) -> Void)?
      let gate = IOSVaultStorageGate()
      let owner = try! gate.reserveOwner()
      let coordinator = IOSSigningRoundCoordinator(
        now: { 100 }, foreground: { true },
        acknowledge: { _, _ in XCTFail("Partial scanning must not acknowledge a request") },
        review: { _, _, _, _ in XCTFail("Partial scanning must not expose a review") },
        finish: { _, _, _, _, _, _ in XCTFail("Partial scanning must not sign") },
        redisplay: { _, _, _, _, _ in XCTFail("Partial scanning must not publish a response") },
        frame: { _, _, _, _, _, _, _, _ in XCTFail("Partial scanning must not publish a frame") },
        cancelIntake: { _ in XCTFail("A failed drain must not retry on the caller"); return 9 },
        drainIntake: { _, _, completion in drainCompletion = completion },
        concealRequest: { _ in 0 }, terminalCancel: { _ in 0 }, clearCamera: { _ in },
        event: { _ in }
      )

      _ = try! coordinator.adopt(
        id: id, begin: roundScan(70), storageOwner: owner
      ).get()
      var termination: Result<[String: Any], IOSVaultFailure>?
      coordinator.terminate(id: id) { termination = $0 }

      XCTAssertNil(termination)
      drainCompletion?(9)

      XCTAssertEqual(termination?.failure, .storage)
      XCTAssertTrue(coordinator.hasOwner)
      XCTAssertFalse(owner.isCurrent)
      XCTAssertTrue(coordinator.hasCleanupFault)
    }
  }

  func testSigningRoundCancellingInterruptRetainsScanThroughDrain() {
    onMain {
      let id = String(repeating: "e", count: 64)
      var acknowledgement: ((VaultRoundHiddenAcknowledgeResult) -> Void)?
      var drainCompletion: ((UInt32) -> Void)?
      var directCancels = 0
      let gate = IOSVaultStorageGate()
      let owner = try! gate.reserveOwner()
      let coordinator = IOSSigningRoundCoordinator(
        now: { 100 }, foreground: { true },
        acknowledge: { _, completion in acknowledgement = completion },
        review: { _, _, _, _ in XCTFail("A cancelled preparation must not expose a review") },
        finish: { _, _, _, _, _, _ in XCTFail("A cancelled preparation must not sign") },
        redisplay: { _, _, _, _, _ in XCTFail("A cancelled preparation must not publish a response") },
        frame: { _, _, _, _, _, _, _, _ in XCTFail("A cancelled preparation must not publish a frame") },
        cancelIntake: { _ in directCancels += 1; return 2 },
        drainIntake: { _, _, completion in drainCompletion = completion },
        concealRequest: { _ in 0 }, terminalCancel: { _ in 0 }, clearCamera: { _ in },
        event: { _ in }
      )

      let adopted = try! coordinator.adopt(
        id: id, begin: roundScan(80), storageOwner: owner
      ).get()
      _ = coordinator.acceptFrame(
        roundScan(80, state: 3, unique: 1, expected: 1), handle: adopted.handle
      )
      XCTAssertTrue(coordinator.cameraStopped(
        handle: adopted.handle, result: roundHidden(81), completeCamera: { true }
      ))
      var preparationFailure: IOSVaultFailure?
      coordinator.acknowledgeHidden(id: id, handle: adopted.handle) {
        preparationFailure = $0.failure
      }
      XCTAssertNotNil(acknowledgement)
      XCTAssertEqual(try! coordinator.cancelScan(
        id: id, handle: adopted.handle
      ).get()["status"] as? String, "revoked")

      coordinator.interrupt()
      XCTAssertTrue(coordinator.hasOwner)
      XCTAssertTrue(owner.isCurrent)
      XCTAssertEqual(directCancels, 0)

      drainCompletion?(0)

      XCTAssertEqual(preparationFailure, .cancelled)
      XCTAssertEqual(directCancels, 1)
      XCTAssertFalse(coordinator.hasOwner)
      XCTAssertFalse(owner.isCurrent)
      XCTAssertFalse(coordinator.hasCleanupFault)
    }
  }
}

private extension Result {
  var failure: Failure? {
    guard case .failure(let failure) = self else { return nil }
    return failure
  }
}
