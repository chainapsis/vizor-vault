import XCTest
import CryptoKit
import UIKit
@testable import Runner

func observedWipes(_ action: () throws -> Void) rethrows -> [Int] {
  var lengths: [Int] = []
  try IOSSharedSpendBytes.$observeErase.withValue({ count, cleared in
    XCTAssertTrue(cleared)
    lengths.append(count)
  }, operation: action)
  return lengths
}

// Public synthetic inputs only. Pin the manifest independently of bundle contents.
enum NativePaymentFixtures {
  typealias Object = [String: Any]
  enum Failure: Error { case inventory, identity, projection, network, control }

  private struct Fact {
    let path: String
    let network: String
    let geometry: [Int]
    let amounts: [Int] // fee, external payment, total leaving
    let pools: [String]
    let inputs: [String]
    let transparentScopes: [String]
    let outputs: [String] // pool, role, address kind, amount, receiver length
    let receiverKinds: [String]
  }

  private static let expected: [Fact] = [
    Fact(path: "mixed.json", network: "testnet", geometry: [349, 1],
         amounts: [15000, 250000, 265000],
         pools: ["transparent", "orchard", "ironwood"],
         inputs: ["ironwood:refund:required:120000", "ironwood:one_time:required:100000", "ironwood:standard:required:110000"],
         transparentScopes: [],
         outputs: ["ironwood:owned_internal:unified:65000:43", "ironwood:external_payment:unified:250000:43"],
         receiverKinds: ["orchard", "orchard"]),
    Fact(path: "owned-external.json", network: "mainnet", geometry: [281, 1],
         amounts: [20000, 10000, 20000],
         pools: ["transparent", "orchard", "ironwood"],
         inputs: ["orchard:standard:required:0", "orchard:standard:required:100000", "ironwood:standard:preauthorized_dummy:0", "ironwood:standard:preauthorized_dummy:0"],
         transparentScopes: [],
         outputs: ["orchard:owned_internal:unified:70000:43", "ironwood:owned_external_payment:unified:10000:43"],
         receiverKinds: ["orchard", "orchard"]),
    Fact(path: "owned-transparent.json", network: "mainnet", geometry: [212, 1],
         amounts: [10000, 75000, 85000],
         pools: ["transparent", "orchard", "ironwood"],
         inputs: [],
         transparentScopes: ["ephemeral"],
         outputs: ["transparent:external_payment:tex:75000:25"],
         receiverKinds: ["transparent"]),
    Fact(path: "payments/external-ironwood.json", network: "testnet", geometry: [419, 1],
         amounts: [20000, 1980000, 2000000],
         pools: ["transparent", "sapling", "orchard", "ironwood"],
         inputs: ["ironwood:standard:preauthorized_dummy:0", "ironwood:standard:preauthorized_dummy:0", "sapling:standard:required:1000000", "sapling:standard:required:1000000"],
         transparentScopes: [],
         outputs: ["ironwood:owned_internal:unified:0:43", "ironwood:external_payment:unified:1980000:43", "sapling:owned_external_payment:sapling:0:43", "sapling:owned_internal:sapling:0:43"],
         receiverKinds: ["orchard", "orchard", "sapling", "sapling"]),
    Fact(path: "payments/owned-transparent.json", network: "testnet", geometry: [419, 1],
         amounts: [15000, 1985000, 15000],
         pools: ["transparent", "sapling", "orchard", "ironwood"],
         inputs: ["sapling:standard:required:1000000", "sapling:standard:required:1000000"],
         transparentScopes: [],
         outputs: ["sapling:owned_external_payment:sapling:0:43", "sapling:owned_internal:sapling:0:43", "transparent:owned_external_payment:transparent:1985000:25"],
         receiverKinds: ["sapling", "sapling", "transparent"]),
    Fact(path: "payments/transparent.json", network: "testnet", geometry: [419, 1],
         amounts: [15000, 1985000, 2000000],
         pools: ["transparent", "sapling", "orchard", "ironwood"],
         inputs: ["sapling:standard:required:1000000", "sapling:standard:required:1000000"],
         transparentScopes: [],
         outputs: ["sapling:owned_external_payment:sapling:0:43", "sapling:owned_internal:sapling:0:43", "transparent:external_payment:transparent:1985000:25"],
         receiverKinds: ["sapling", "sapling", "transparent"]),
    Fact(path: "payments/transparent-script-hash.json", network: "testnet", geometry: [419, 1],
         amounts: [15000, 1985000, 2000000],
         pools: ["transparent", "sapling", "orchard", "ironwood"],
         inputs: ["sapling:standard:required:1000000", "sapling:standard:required:1000000"],
         transparentScopes: [],
         outputs: ["sapling:owned_external_payment:sapling:0:43", "sapling:owned_internal:sapling:0:43", "transparent:external_payment:transparent:1985000:23"],
         receiverKinds: ["sapling", "sapling", "transparent"]),
    Fact(path: "plain-t-mainnet.json", network: "mainnet", geometry: [212, 1],
         amounts: [15000, 100000, 115000],
         pools: ["transparent", "orchard", "ironwood"],
         inputs: ["ironwood:standard:preauthorized_dummy:0", "ironwood:standard:preauthorized_dummy:0"],
         transparentScopes: ["external"],
         outputs: ["ironwood:owned_internal:unified:135000:43", "transparent:external_payment:transparent:100000:25"],
         receiverKinds: ["orchard", "transparent"]),
    Fact(path: "sapling-consolidation.json", network: "testnet", geometry: [419, 1],
         amounts: [10000, 1990000, 10000],
         pools: ["transparent", "sapling", "orchard", "ironwood"],
         inputs: ["sapling:standard:required:1000000", "sapling:standard:required:1000000"],
         transparentScopes: [],
         outputs: ["sapling:owned_external_payment:sapling:1990000:43", "sapling:owned_internal:sapling:0:43"],
         receiverKinds: ["sapling", "sapling"]),
    Fact(path: "sapling-self.json", network: "testnet", geometry: [419, 1],
         amounts: [20000, 0, 20000],
         pools: ["transparent", "sapling", "orchard", "ironwood"],
         inputs: ["ironwood:standard:preauthorized_dummy:0", "ironwood:standard:preauthorized_dummy:0", "sapling:standard:required:1000000", "sapling:standard:required:1000000"],
         transparentScopes: [],
         outputs: ["ironwood:owned_internal:unified:0:43", "ironwood:owned_internal:unified:1980000:43", "sapling:owned_external_payment:sapling:0:43", "sapling:owned_internal:sapling:0:43"],
         receiverKinds: ["orchard", "orchard", "sapling", "sapling"]),
  ]

  // The Rust tests that write each review; their stale checks gate these bytes.
  private static let producers: [String: String] = [
    "mixed.json": "one_time_mixed_round_projects_sources_and_verifies_the_native_response",
    "owned-external.json": "mainnet_owned_external_payment_projects_native_review",
    "owned-transparent.json": "independent_native_reviews::tex_payment_review_matches_live_owner",
    "payments/external-ironwood.json": "sapling_payments_project_native_destination_and_debit",
    "payments/owned-transparent.json": "sapling_payments_project_native_destination_and_debit",
    "payments/transparent-script-hash.json": "sapling_payments_project_native_destination_and_debit",
    "payments/transparent.json": "sapling_payments_project_native_destination_and_debit",
    "plain-t-mainnet.json": "mainnet_plain_transparent_external_payment_projects_native_review",
    "sapling-consolidation.json": "sapling_consolidation_projects_owned_nonzero_outputs",
    "sapling-self.json": "self_only_sapling_round_projects_strict_native_review_before_approval",
  ].mapValues { "vizor_vault_mobile::round_api::tests::" + $0 }

  private struct Sample {
    let fact: Fact
    let bytes: Data
    let raw: Object
    let binding: [UInt8]
  }

  private static func hash(_ bytes: Data) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
  }

  private static func object(_ data: Data) throws -> Object {
    guard let value = (try? JSONSerialization.jsonObject(with: data)) as? Object else {
      throw Failure.inventory
    }
    return value
  }

  private static func files() throws -> [String: Data] {
    let root = try XCTUnwrap(Bundle(for: SharedSpendTests.self).resourceURL)
      .appendingPathComponent("independent-native-reviews", isDirectory: true)
    let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
    var result: [String: Data] = [:]
    func readDirectory(_ directory: URL, prefix: String) throws {
      let attrs = try directory.resourceValues(forKeys: keys)
      guard attrs.isDirectory == true, attrs.isSymbolicLink == false else { throw Failure.inventory }
      let urls = try FileManager.default.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: Array(keys), options: [])
      for url in urls {
        let path = prefix + url.lastPathComponent
        if path == "payments" {
          try readDirectory(url, prefix: "payments/")
          continue
        }
        let attrs = try url.resourceValues(forKeys: keys)
        guard path == "manifest.json" || expected.contains(where: { $0.path == path }),
              result[path] == nil, attrs.isRegularFile == true, attrs.isSymbolicLink == false,
              let size = attrs.fileSize, (1...IOSSigningRoundLimits.maximumReviewBytes).contains(size)
        else { throw Failure.inventory }
        result[path] = try Data(contentsOf: url)
      }
    }
    try readDirectory(root, prefix: "")
    return result
  }

  private static func validate(_ files: [String: Data], reportOn: IOSVaultNetwork? = nil) throws -> [Sample] {
    let paths = Set(expected.map(\.path))
    if let network = reportOn, let missing = expected.first(where: { files[$0.path] == nil }) {
      XCTFail("Native payment \(network.label) \(missing.path) missing from bundle")
      throw Failure.inventory
    }
    guard paths.count == 10, expected.count == 10,
          Set(files.keys) == paths.union(["manifest.json"]),
          let data = files["manifest.json"],
          hash(data) == "84691dc0115540a344f62d57d61e98fa841429c9d1d4a62029d0e618d64bf624"
    else { throw Failure.inventory }
    let manifest = try object(data)
    return try verifyRows(manifest, paths: paths, files: files, reportOn: reportOn)
  }

  private static func verifyRows(_ manifest: Object, paths: Set<String>, files: [String: Data],
                                 reportOn: IOSVaultNetwork? = nil) throws -> [Sample] {
    guard manifest["synthetic_only"] as? Bool == true,
          manifest["regeneration"] as? String
            == "VAULT_WRITE_ADAPTER_CONTRACTS=1 cargo test --locked -p vizor-vault-mobile --lib round_api::tests",
          let rows = manifest["reviews"] as? [Object], rows.count == 10,
          Set(rows.compactMap { $0["path"] as? String }) == paths
    else { throw Failure.inventory }
    return try expected.map { fact in
      var phase = "manifest row or raw bytes"
      defer {
        if let network = reportOn, !phase.isEmpty {
          XCTFail("Native payment \(network.label) \(fact.path) failed at \(phase)")
        }
      }
      guard let row = rows.first(where: { $0["path"] as? String == fact.path }),
            let data = files[fact.path], data.count == row["bytes"] as? Int,
            hash(data) == row["sha256"] as? String else { throw Failure.inventory }
      phase = "identity"
      let verified = try sample(fact, data, row)
      phase = ""
      return verified
    }
  }

  private static func sample(_ fact: Fact, _ data: Data, _ row: Object) throws -> Sample {
    let raw = try object(data)
    guard row["network"] as? String == fact.network,
          row["producer"] as? String == producers[fact.path],
          row["purpose"] as? String == "payment", row["profile"] as? String == "signing_request",
          row["schema_version"] as? Int == 1, raw["schema_version"] as? Int == 1,
          raw["member_count"] as? Int == 1,
          let hex = row["review_binding"] as? String, hex.utf8.count == 64, hex.count == 64
    else { throw Failure.identity }
    for field in ["network", "profile", "purpose", "request_digest", "review_binding"] {
      guard let value = row[field] as? String, raw[field] as? String == value else { throw Failure.identity }
    }
    var binding = [UInt8]()
    for index in stride(from: 0, to: 64, by: 2) {
      let start = hex.index(hex.startIndex, offsetBy: index)
      guard let byte = UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16) else {
        throw Failure.identity
      }
      binding.append(byte)
    }
    return Sample(fact: fact, bytes: data, raw: raw, binding: binding)
  }

  static func checkInventory() throws {
    let original = try files()
    let corpus = try validate(original)
    guard corpus.filter({ $0.fact.network == "mainnet" }).count == 3,
          corpus.filter({ $0.fact.network == "testnet" }).count == 7 else { throw Failure.inventory }
    let root = "owned-transparent.json"
    let nested = "payments/owned-transparent.json"
    var swapped = original
    swapped[root] = original[nested]
    swapped[nested] = original[root]
    var missing = original
    missing[nested] = nil
    var changed = original
    changed[root]?.append(0)
    var sameLength = original
    var flipped = try XCTUnwrap(original[root])
    // Change a charge digit while retaining valid JSON, length and root identity.
    let fee = try XCTUnwrap(flipped.range(of: Data(#""fee_zat":10000"#.utf8)))
    flipped[fee.upperBound - 1] = 49
    _ = try object(flipped)
    sameLength[root] = flipped
    for bad in [swapped, missing, changed, sameLength] {
      do { _ = try validate(bad); throw Failure.control } catch Failure.inventory {}
    }
    let manifest = try object(try XCTUnwrap(original["manifest.json"]))
    let rows = try XCTUnwrap(manifest["reviews"] as? [Object])
    var incomplete = manifest
    incomplete["reviews"] = Array(rows.dropLast())
    do {
      _ = try verifyRows(incomplete, paths: Set(expected.map(\.path)), files: original)
      throw Failure.control
    } catch Failure.inventory {}
    var row = try XCTUnwrap(rows.first { $0["path"] as? String == root })
    let other = try XCTUnwrap(rows.first { $0["path"] as? String == nested })
    let tex = try XCTUnwrap(corpus.first { $0.fact.path == root })
    row["review_binding"] = other["review_binding"]
    do { _ = try sample(tex.fact, tex.bytes, row); throw Failure.control } catch Failure.identity {}
  }

  private static func parse(_ bytes: Data, _ binding: [UInt8]) -> IOSSigningRoundReview? {
    bytes.withUnsafeBytes { buffer in
      IOSSigningRoundReview(bytes: buffer.bindMemory(to: UInt8.self), binding: binding)
    }
  }

  static func checkPayments(on network: IOSVaultNetwork, ready: () -> Bool) throws {
    let samples: [Sample]
    do {
      samples = try validate(files(), reportOn: network)
    } catch {
      XCTFail("Native payment \(network.label) failed at bundle preflight")
      throw Failure.inventory
    }
    var positive = 0
    var forwarded = 0
    let matching = samples.filter { $0.fact.network == network.label }
    let opposite = samples.filter { $0.fact.network != network.label }
    for item in matching + opposite {
      // Only the fixed public path, selected network and stage may reach diagnostics.
      let label = "Native payment \(network.label) \(item.fact.path)"
      var phase = "selection"
      var outcome: String?
      defer {
        if let outcome { print("\(label) \(outcome)") }
        else { XCTFail("\(label) failed at \(phase)") }
      }
      guard ready(), IOSVaultNetwork.selected == network else { throw Failure.network }
      phase = "raw parse"
      let parsed = parse(item.bytes, item.binding)
      defer { parsed?.close() }
      guard let review = parsed else { throw Failure.projection }
      // Rust refuses a network switch while a round is live; the adapter forwards either network.
      if item.fact.network != network.label {
        outcome = "forwarded"
        forwarded += 1
        continue
      }
      phase = "bound projection"
      guard review.binding == item.binding,
            review.operationId == item.raw["operation_id"] as? String,
            review.requestDigest == item.raw["request_digest"] as? String,
            review.memberCount == 1,
            NSDictionary(dictionary: review.review).isEqual(to: item.raw)
      else { throw Failure.projection }
      phase = "payment facts"
      try checkFacts(review, item.fact)
      phase = "derived controls"
      try controls(item, ready: ready)
      outcome = "matched"
      positive += 1
    }
    guard positive == (network == .mainnet ? 3 : 7), forwarded == 10 - positive, ready()
    else {
      XCTFail("Native payment \(network.label) failed at final inventory or readiness")
      throw Failure.network
    }
  }

  private static func checkFacts(_ review: IOSSigningRoundReview, _ fact: Fact) throws {
    let root = review.review
    guard let g = root["projected_response_geometry"] as? Object,
          g["canonical_bytes"] as? Int == fact.geometry[0], g["fragment_count"] as? Int == fact.geometry[1],
          let c = root["content"] as? Object, let members = c["members"] as? [Object],
          members.count == 1, members[0]["ordinal"] as? Int == 0,
          let m = members[0]["review"] as? Object, m["schema_version"] as? Int == 1,
          m["network"] as? String == fact.network,
          let account = root["account_commitment"] as? String, m["account_commitment"] as? String == account,
          c["fee_zat"] as? Int == fact.amounts[0], m["fee_zat"] as? Int == fact.amounts[0],
          m["external_payment_zat"] as? Int == fact.amounts[1],
          c["total_leaving_zat"] as? Int == fact.amounts[2], m["external_debit_zat"] as? Int == fact.amounts[2],
          (c["verified_intermediates"] as? [Object])?.isEmpty == true,
          let pools = c["pools"] as? [Object], pools.count == fact.pools.count,
          pools.compactMap({ $0["pool"] as? String }) == fact.pools,
          let inputs = m["inputs"] as? [Object], inputs.count == fact.inputs.count,
          let transparent = m["transparent_inputs"] as? [Object], transparent.count == fact.transparentScopes.count,
          transparent.compactMap({ $0["scope"] as? String }) == fact.transparentScopes,
          let outputs = m["outputs"] as? [Object], outputs.count == fact.outputs.count,
          outputs.count == fact.receiverKinds.count else { throw Failure.projection }
    for (i, input) in inputs.enumerated() {
      guard let pool = input["pool"] as? String, let source = input["address_source"] as? String,
            let auth = input["authorization"] as? String, let value = input["value_zat"] as? Int,
            "\(pool):\(source):\(auth):\(value)" == fact.inputs[i] else { throw Failure.projection }
    }
    for (i, output) in outputs.enumerated() {
      guard let pool = output["pool"] as? String, let role = output["role"] as? String,
            let address = output["address_kind"] as? String, let amount = output["amount_zat"] as? Int,
            let hex = output["receiver_hex"] as? String, hex.utf8.count.isMultiple(of: 2),
            "\(pool):\(role):\(address):\(amount):\(hex.utf8.count / 2)" == fact.outputs[i],
            output["receiver_kind"] as? String == fact.receiverKinds[i] else { throw Failure.projection }
    }
  }

  // Mutations exercise the Swift extraction only. The pinned raw bytes stay intact.
  private static func controls(_ item: Sample, ready: () -> Bool) throws {
    func expectRefused(_ value: Object) throws {
      guard ready(), IOSVaultNetwork.selected.label == item.fact.network else { throw Failure.network }
      let bytes = try JSONSerialization.data(withJSONObject: value)
      let parsed = parse(bytes, item.binding)
      defer { parsed?.close() }
      guard parsed == nil else { throw Failure.control }
    }
    let raw = item.raw
    for key in ["member_count", "operation_id", "request_digest"] {
      var changed = raw
      changed[key] = nil
      try expectRefused(changed)
    }
  }
}

enum IndependentAdapterCaptures {
  static func load(_ name: String) throws -> [String: Any] {
    let url = try XCTUnwrap(Bundle(for: SharedSpendTests.self).url(
      forResource: name, withExtension: "json"
    ))
    let data = try Data(contentsOf: url)
    let corpus = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    XCTAssertEqual(corpus["public_fixture"] as? Bool, true)
    XCTAssertEqual(corpus["normalized_fields"] as? [String], [])
    return corpus
  }
}

enum OrdinarySendAdapterContract {
  static func load() throws -> (cases: [[String: Any]], binding: [UInt8]) {
    let corpus = try IndependentAdapterCaptures.load("ordinary-send-review")
    XCTAssertEqual(corpus["schema"] as? String, "vault.ordinary-send-adapter-contract.v1")
    XCTAssertEqual(corpus["public_fixture"] as? Bool, true)
    XCTAssertEqual(corpus["normalized_fields"] as? [String], [])
    let cases = try XCTUnwrap(corpus["cases"] as? [[String: Any]])
    XCTAssertEqual(cases.count, 7)
    XCTAssertEqual(Set(cases.compactMap { $0["id"] as? String }), Set([
      "valid", "wrong_member_schema", "wrong_binding", "missing_ownership_claim",
      "conflicting_fee_flag", "oversized_geometry", "status_33",
    ]))
    let proof = try XCTUnwrap(corpus["binding_proof"] as? [String: Any])
    let hex = try XCTUnwrap(proof["review_binding"] as? String)
    let binding = try stride(from: 0, to: hex.count, by: 2).map { offset -> UInt8 in
      let start = hex.index(hex.startIndex, offsetBy: offset)
      let end = hex.index(start, offsetBy: 2)
      return try XCTUnwrap(UInt8(hex[start..<end], radix: 16))
    }
    XCTAssertEqual(binding.count, 32)
    return (cases, binding)
  }
}

enum BatchReviewAdapterContract {
  static func load() throws -> (cases: [[String: Any]], binding: [UInt8]) {
    let corpus = try IndependentAdapterCaptures.load("batch-review")
    XCTAssertEqual(corpus["schema"] as? String, "vault.batch-review-adapter-contract.v1")
    XCTAssertEqual(corpus["public_fixture"] as? Bool, true)
    XCTAssertEqual(corpus["normalized_fields"] as? [String], [])
    let cases = try XCTUnwrap(corpus["cases"] as? [[String: Any]])
    XCTAssertEqual(cases.count, 9)
    XCTAssertEqual(Set(cases.compactMap { $0["id"] as? String }), Set([
      "valid", "wrong_member_schema", "wrong_binding", "member_count", "member_order",
      "request_digest_mismatch", "account_commitment_mismatch", "conflicting_fee_flag",
      "oversized_geometry",
    ]))
    let proof = try XCTUnwrap(corpus["binding_proof"] as? [String: Any])
    let hex = try XCTUnwrap(proof["review_binding"] as? String)
    let binding = try stride(from: 0, to: hex.count, by: 2).map { offset -> UInt8 in
      let start = hex.index(hex.startIndex, offsetBy: offset)
      let end = hex.index(start, offsetBy: 2)
      return try XCTUnwrap(UInt8(hex[start..<end], radix: 16))
    }
    XCTAssertEqual(binding.count, 32)
    return (cases, binding)
  }
}

enum VotingReviewAdapterContract {
  static func load() throws -> [(name: String, cases: [[String: Any]], binding: [UInt8])] {
    let corpus = try IndependentAdapterCaptures.load("voting-review")
    XCTAssertEqual(corpus["schema"] as? String, "vault.voting-review-adapter-contract.v1")
    XCTAssertEqual(corpus["public_fixture"] as? Bool, true)
    XCTAssertEqual(corpus["normalized_fields"] as? [String], [])
    let families = try XCTUnwrap(corpus["families"] as? [[String: Any]])
    XCTAssertEqual(families.compactMap { $0["family"] as? String }, ["single", "multi"])
    return try families.map { family in
      let name = try XCTUnwrap(family["family"] as? String)
      let cases = try XCTUnwrap(family["cases"] as? [[String: Any]])
      var ids = Set(["valid", "wrong_member_schema", "wrong_binding", "member_count",
        "round_context_conflict", "snapshot_conflict", "hotkey_conflict", "raw_total_conflict",
        "delegated_total_conflict", "oversized_geometry", "status_30"])
      if name == "multi" { ids.insert("member_order") }
      XCTAssertEqual(cases.count, ids.count)
      XCTAssertEqual(Set(cases.compactMap { $0["id"] as? String }), ids)
      let proof = try XCTUnwrap(family["binding_proof"] as? [String: Any])
      let hex = try XCTUnwrap(proof["review_binding"] as? String)
      let binding = try stride(from: 0, to: hex.count, by: 2).map { offset -> UInt8 in
        let start = hex.index(hex.startIndex, offsetBy: offset)
        let end = hex.index(start, offsetBy: 2)
        return try XCTUnwrap(UInt8(hex[start..<end], radix: 16))
      }
      XCTAssertEqual(binding.count, 32)
      return (name, cases, binding)
    }
  }
}

final class SharedSpendTests: XCTestCase {
  func testIndependentNativeReviewBundleMatchesPinnedManifest() throws {
    try NativePaymentFixtures.checkInventory()
  }

  func testIndependentNativePaymentsOnSelectedMainnet() throws {
    try NativePaymentFixtures.checkPayments(on: .mainnet) { IOSVaultNetwork.selected == .mainnet }
  }

  private func isRefusal(_ item: [String: Any]) throws -> Bool {
    let status = try XCTUnwrap(item["status"] as? UInt32)
    guard status != 0 else { return false }
    XCTAssertEqual(item["id"] as? String, "status_\(status)")
    let failure = IOSVaultFailure.ownerFailure(status) ?? .native
    XCTAssertEqual(failure, status == 32 ? .native : .rustStatus(status))
    return true
  }

  func testActualSingleAndMultiVotingAdapterMutations() throws {
    for family in try VotingReviewAdapterContract.load() {
      for item in family.cases {
        if try isRefusal(item) { continue }
        let id = try XCTUnwrap(item["id"] as? String)
        let review = try XCTUnwrap(item["review"] as? [String: Any])
        let parsed = parseRequestReview(review, binding: family.binding)
        // Rust owns the review contract, the response QR geometry included.
        XCTAssertNotNil(parsed, "\(family.name):\(id)")
        if let parsed {
          XCTAssertEqual(NSDictionary(dictionary: parsed.review), NSDictionary(dictionary: review))
          XCTAssertEqual(parsed.binding, family.binding)
          XCTAssertEqual(parsed.memberCount, review["member_count"] as? Int)
        }
      }
    }
  }

  func testActualIndependentBatchAdapterMutations() throws {
    let corpus = try BatchReviewAdapterContract.load()
    for item in corpus.cases {
      if try isRefusal(item) { continue }
      let id = try XCTUnwrap(item["id"] as? String)
      let review = try XCTUnwrap(item["review"] as? [String: Any])
      let parsed = parseRequestReview(review, binding: corpus.binding)
      // Rust owns the review contract, the response QR geometry included.
      XCTAssertNotNil(parsed, id)
      if let parsed {
        XCTAssertEqual(NSDictionary(dictionary: parsed.review), NSDictionary(dictionary: review), id)
        XCTAssertEqual(parsed.binding, corpus.binding, id)
        XCTAssertEqual(parsed.memberCount, review["member_count"] as? Int, id)
      }
    }
  }

  func testLiveOrdinarySendAdapterMutations() throws {
    let corpus = try OrdinarySendAdapterContract.load()
    for item in corpus.cases {
      if try isRefusal(item) { continue }
      let id = try XCTUnwrap(item["id"] as? String)
      let review = try XCTUnwrap(item["review"] as? [String: Any])
      let parsed = parseRequestReview(review, binding: corpus.binding)
      // Rust owns the review contract, the response QR geometry included.
      XCTAssertNotNil(parsed, id)
      if let parsed {
        // Parser-only mutations do not bypass Rust's precommit projection gate.
        XCTAssertEqual(NSDictionary(dictionary: parsed.review), NSDictionary(dictionary: review), id)
        XCTAssertEqual(parsed.binding, corpus.binding, id)
      }
    }
  }

  func onMain(_ body: () -> Void) {
    if Thread.isMainThread { body() }
    else { DispatchQueue.main.sync(execute: body) }
  }

  func testHandleRetiresBothResponseTokensAndErasesAThrowingBorrow() throws {
    let handle = IOSNativeHandle(roundReplay(10).response)
    let wipes = try observedWipes {
      XCTAssertThrowsError(try handle.withValue { pair -> Bool in
        handle.close()
        XCTAssertTrue(IOSSharedSpendBytes.sameToken(pair.display, token(10)))
        XCTAssertTrue(IOSSharedSpendBytes.sameToken(pair.acknowledgement, token(11)))
        throw IOSVaultFailure.cancelled
      })
      handle.close()
      XCTAssertNil(handle.withValue { _ in true })
    }
    XCTAssertEqual(wipes, Array(repeating: MemoryLayout<VaultRoundResponseHandle>.size, count: 2))
  }

  func testHandleDeinitErasesTokenAndComparisonChecksEveryByte() {
    let wipes = observedWipes {
      let handle = IOSNativeHandle(token())
      for index in 0..<MemoryLayout<VaultNativeToken>.size {
        var other = token()
        withUnsafeMutableBytes(of: &other) { $0[index] ^= 1 }
        XCTAssertFalse(IOSSharedSpendBytes.sameToken(handle.value, other))
      }
    }
    XCTAssertEqual(wipes, [MemoryLayout<VaultNativeToken>.size])
  }



  func testProtectedActionBudgetRemainsFinitePositiveAndBounded() {
    XCTAssertEqual(IOSProtectedAction.deadline(now: 10), 310)
    XCTAssertEqual(IOSProtectedAction.cleanupSeconds, 120)
    XCTAssertEqual(IOSProtectedAction.deadline(now: 10, budget: 0.5), 10.5)
    for budget in [0, -1, 301, TimeInterval.infinity, TimeInterval.nan] {
      XCTAssertNil(IOSProtectedAction.deadline(now: 10, budget: budget))
    }
    for now in [-1, TimeInterval.infinity, TimeInterval.nan, TimeInterval.greatestFiniteMagnitude] {
      XCTAssertNil(IOSProtectedAction.deadline(now: now))
    }
  }
  private func token(_ seed: UInt8 = 9) -> VaultNativeToken {
    var value = VaultNativeToken()
    _ = withUnsafeMutableBytes(of: &value) {
      $0.initializeMemory(as: UInt8.self, repeating: seed)
    }
    return value
  }

  func roundScan(_ seed: UInt8, state: UInt32 = 0,
                 unique: UInt32 = 0, expected: UInt32 = 0) -> VaultRoundScanResult {
    var value = VaultRoundScanResult()
    value.status = [UInt32(1), 2].contains(state) ? 4 : 0
    value.scan = token(seed)
    value.unique_fragments = unique
    value.expected_fragments = expected
    value.frame_state = state
    return value
  }

  func roundHidden(_ seed: UInt8) -> VaultRoundHiddenResult {
    var value = VaultRoundHiddenResult()
    value.status = 0
    value.hidden = token(seed)
    return value
  }

  func roundReplay(_ seed: UInt8) -> VaultRoundHiddenAcknowledgeResult {
    var value = VaultRoundHiddenAcknowledgeResult()
    value.status = 0
    value.outcome = 2
    value.response.display = token(seed)
    value.response.acknowledgement = token(seed &+ 1)
    return value
  }

  func roundReview(
    operationId: String, fragmentCount: Int = 1,
    canonicalBytes: Int = 1
  ) -> IOSSigningRoundReview {
    let approvalBinding = [UInt8](repeating: 7, count: 32)
    // Lifecycle tests control the fake lease identity and geometry.
    var value = currentPaymentFixture().review
    value["operation_id"] = operationId
    value["request_digest"] = String(repeating: "ab", count: 32)
    value["review_binding"] = IOSSharedSpendBytes.hex(approvalBinding)
    var geometry = value["projected_response_geometry"] as! [String: Any]
    geometry["canonical_bytes"] = canonicalBytes
    geometry["fragment_count"] = fragmentCount
    value["projected_response_geometry"] = geometry
    return parseRequestReview(value, binding: approvalBinding)!
  }

  private func votingRoundProjection() -> [String: Any] {
    let family = try! VotingReviewAdapterContract.load().first { $0.name == "multi" }!
    var value = family.cases.first { $0["id"] as? String == "valid" }!["review"] as! [String: Any]
    // Two fractional units distinguish per-member flooring from aggregate flooring.
    value["review_binding"] = String(repeating: "12", count: 32)
    var content = value["content"] as! [String: Any]
    content["raw_amount_zat"] = 38_000_000
    content["delegated_amount_zat"] = 2 * IOSSigningRoundLimits.votingUnitZat
    content["ballot_count"] = 2
    value["content"] = content
    for index in 0..<2 {
      mutateVotingMember(&value, index: index) {
        $0["raw_amount_zat"] = 19_000_000
        $0["delegated_amount_zat"] = IOSSigningRoundLimits.votingUnitZat
        $0["ballot_count"] = 1
      }
    }
    return value
  }

  private func parseVotingRound(_ value: [String: Any]) -> IOSSigningRoundReview? {
    let data = try! JSONSerialization.data(withJSONObject: value)
    return data.withUnsafeBytes {
      IOSSigningRoundReview(bytes: UnsafeBufferPointer(
        start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count
      ), binding: [UInt8](repeating: 0x12, count: 32))
    }
  }

  // Verified, lossless current producer capture; no historical fallback.
  private func currentPaymentFixture() -> (review: [String: Any], binding: [UInt8]) {
    let corpus = try! OrdinarySendAdapterContract.load()
    let valid = corpus.cases.first { $0["id"] as? String == "valid" }!
    return (valid["review"] as! [String: Any], corpus.binding)
  }

  func parseRequestReview(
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
    frameCount: Int = 1, maxSide: Int = 21,
    canonicalBytes: Int = 1,
    operationId: String = String(repeating: "ab", count: 32)
  ) -> [String: Any] {
    let digest = String(repeating: "ab", count: 32)
    return [
      "ok": true, "kind": "signingRoundResponse", "protocolVersion": 1,
      "operationId": operationId, "requestDigest": digest,
      "aggregateReviewHash": String(repeating: "07", count: 32),
      "itemCount": 1, "canonicalBytes": canonicalBytes,
      "frameCount": frameCount, "maxSide": maxSide,
      "coarserFrameCounts": frameCount <= 64 ? [2 * frameCount] : [],
      "repairFrameCount": frameCount == 1 ? 0 : frameCount,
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

  func roundFrames(
    frameCount: Int = 1, maxSide: Int = 21,
    canonicalBytes: Int = 1,
    operationId: String = String(repeating: "ab", count: 32)
  ) -> IOSSigningRoundMetadata {
    parseRoundFrames(roundFrameEnvelope(
      frameCount: frameCount, maxSide: maxSide,
      canonicalBytes: canonicalBytes, operationId: operationId
    ))!
  }

  func testNativeNu9Reviews() throws {
    for name in ["self_upgrade", "pay_and_upgrade", "pay_and_upgrade_max", "pq_shielded"] {
      let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "json"))
      let data = try Data(contentsOf: url)
      let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
      let hex = try XCTUnwrap(raw["review_binding"] as? String)
      XCTAssertEqual(hex.count, 64)
      let binding = try stride(from: 0, to: hex.count, by: 2).map { offset -> UInt8 in
        let start = hex.index(hex.startIndex, offsetBy: offset)
        return try XCTUnwrap(UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16))
      }
      let review = try XCTUnwrap(data.withUnsafeBytes {
        IOSSigningRoundReview(bytes: $0.bindMemory(to: UInt8.self), binding: binding)
      })
      defer { review.close() }
      let switching = name != "pq_shielded"
      XCTAssertEqual(review.bindingHex, hex)
      XCTAssertEqual(review.review["network"] as? String, "testnet")
      XCTAssertEqual(review.review["purpose"] as? String, switching ? "key_switch" : name)
      XCTAssertEqual(review.memberCount, 1)
      XCTAssertEqual(review.operationId, raw["operation_id"] as? String)
      XCTAssertEqual(review.requestDigest, raw["request_digest"] as? String)
      XCTAssertEqual(review.canonicalBytes, switching ? 131072 : 9098)
      XCTAssertEqual(review.fragmentCount, switching ? 149 : 11)
    }
  }

  func testOnlyKeySwitchAllowsShorterPrimaryOnlyResponses() throws {
    let id = String(repeating: "ab", count: 32)
    var value = roundReview(operationId: id, fragmentCount: 149, canonicalBytes: 131072).review
    value["purpose"] = "key_switch"
    value["content"] = ["response_size_is_upper_bound": true]
    let binding = [UInt8](repeating: 7, count: 32)
    let review = try XCTUnwrap(parseRequestReview(value, binding: binding))
    var proof = roundFrameEnvelope(frameCount: 63, canonicalBytes: 55000)
    proof["coarserFrameCounts"] = [Int]()
    XCTAssertTrue(try XCTUnwrap(parseRoundFrames(proof)).matches(review))
    proof["canonicalBytes"] = 63 * 882
    XCTAssertTrue(try XCTUnwrap(parseRoundFrames(proof)).matches(review))
    for (key, other) in [("canonicalBytes", 63 * 882 + 1), ("frameCount", 64),
                         ("canonicalBytes", 131073), ("frameCount", 150), ("coarserFrameCounts", [126]),
                         ("requestDigest", "other")] as [(String, Any)] {
      var invalid = proof
      invalid[key] = other
      XCTAssertFalse(try XCTUnwrap(parseRoundFrames(invalid)).matches(review), key)
    }
    value["purpose"] = "pq_shielded"
    let payment = try XCTUnwrap(parseRequestReview(value, binding: binding))
    XCTAssertFalse(try XCTUnwrap(parseRoundFrames(proof)).matches(payment))
  }

  func testSigningRoundMetadataMatchesOnlyItsReview() throws {
    let exact = roundFrameEnvelope()
    for key in ["operationId", "requestDigest", "aggregateReviewHash", "itemCount", "canonicalBytes",
                "frameCount", "maxSide", "coarserFrameCounts", "repairFrameCount"] {
      var value = exact; value.removeValue(forKey: key); XCTAssertNil(parseRoundFrames(value), key)
    }
    let review = roundReview(operationId: String(repeating: "ab", count: 32))
    XCTAssertTrue(try XCTUnwrap(parseRoundFrames(exact)).matches(review))
    let zero = String(repeating: "00", count: 32)
    for (key, other) in [("operationId", zero), ("requestDigest", zero), ("aggregateReviewHash", zero),
                         ("itemCount", 2), ("canonicalBytes", 2), ("frameCount", 2)] as [(String, Any)] {
      var value = exact; value[key] = other
      XCTAssertFalse(try XCTUnwrap(parseRoundFrames(value)).matches(review), key)
    }
  }

  func testSigningRoundIndexedCFrameCopiesTheRustMatrixAndDisposesOnce() throws {
    func check(len: Int = 1712, status: UInt32 = 0, expect: IOSVaultFailure? = nil) throws {
      let bytes = UnsafeMutablePointer<UInt8>.allocate(capacity: 1712)
      bytes.initialize(repeating: 0x80, count: 1712)
      let native = VaultRoundFrameResult(status: status, modules: VaultMobileBuffer(data: bytes, len: len),
        index: 86, frame_count: 128, side: 117)
      var frees = 0
      let buffer = IOSSigningRoundFrameBuffer(native, free: { owned in
        frees += 1; XCTAssertEqual(owned.data, bytes); bytes.deallocate()
      })
      switch buffer.copy() {
      case .failure(let failure): XCTAssertEqual(failure, expect)
      case .success(let frame):
        XCTAssertNil(expect)
        XCTAssertEqual(frame.size, 117)
        XCTAssertEqual(frame.count, 128)
        XCTAssertEqual(frame.typedData()?.data, Data(repeating: 0x80, count: 1712))
        frame.close(); XCTAssertNil(frame.typedData())
      }
      buffer.close(); buffer.close(); XCTAssertEqual(frees, 1)
      XCTAssertEqual(buffer.copy().failure, .native)
    }
    try check()
    try check(len: 1712 - 1, expect: .native)
    for (status, error): (UInt32, IOSVaultFailure) in [(4, .busy), (5, .expired), (9, .storage),
      (11, .rustStatus(11)), (13, .rustStatus(13)), (20, .rustStatus(20)), (21, .rustStatus(21))] {
      try check(status: status, expect: error)
    }
  }

  func testSigningRoundFramesParseAuthoritativeNativeCamelCaseOnly() {
    let parsed = parseRoundFrames(roundFrameEnvelope())
    XCTAssertEqual(parsed?.identity.operationId, String(repeating: "ab", count: 32))
    XCTAssertEqual(parsed?.identity.requestDigest, String(repeating: "ab", count: 32))
    XCTAssertEqual(parsed?.identity.frameCount, 1)
    XCTAssertEqual(parsed?.identity.maxSide, 21)
    XCTAssertEqual(parsed?.identity.canonicalBytes, 1)

    var legacy = roundFrameEnvelope()
    for (native, legacyName) in [
      ("protocolVersion", "protocol_version"),
      ("operationId", "operation_id"),
      ("requestDigest", "request_digest"),
      ("aggregateReviewHash", "aggregate_review_hash"),
      ("itemCount", "item_count"),
    ] {
      legacy[legacyName] = legacy.removeValue(forKey: native)
    }
    XCTAssertNil(parseRoundFrames(legacy))
  }

  func testResponseMetadataMatchesRust() throws {
    let corpus = try IndependentAdapterCaptures.load("response-metadata")
    let cases = try XCTUnwrap(corpus["cases"] as? [[String: Any]])
    var accepted = Set<String>()
    for row in cases {
      let raw = try XCTUnwrap(row["metadata"] as? [String: Any])
      // Rust publishes only accepted metadata; Dart refuses the others.
      guard row["accepted"] as? Bool == true else { continue }
      let parsed = try XCTUnwrap(parseRoundFrames(raw))
      accepted.insert(try XCTUnwrap(row["family"] as? String))
      XCTAssertEqual(parsed.identity.frameCount, raw["frameCount"] as? Int)
      XCTAssertEqual(parsed.identity.coarserFrameCounts, raw["coarserFrameCounts"] as? [Int])
      XCTAssertEqual(parsed.identity.repairFrameCount, raw["repairFrameCount"] as? Int)
    }
    XCTAssertEqual(accepted, ["ordinary", "bonsai"])
  }

  func testIndependentReviewRequiresCorrelationFacts() throws {
    let exact = votingRoundProjection()
    XCTAssertEqual(exact.count, 11)
    let parsed = try XCTUnwrap(parseVotingRound(exact))
    let geometry = try XCTUnwrap(exact["projected_response_geometry"] as? [String: Any])
    XCTAssertEqual(parsed.operationId, exact["operation_id"] as? String)
    XCTAssertEqual(parsed.requestDigest, exact["request_digest"] as? String)
    XCTAssertEqual(parsed.memberCount, 2)
    XCTAssertEqual(parsed.canonicalBytes, geometry["canonical_bytes"] as? Int)
    XCTAssertEqual(parsed.fragmentCount, geometry["fragment_count"] as? Int)
    for key in ["operation_id", "request_digest", "member_count", "projected_response_geometry"] {
      var value = exact; value.removeValue(forKey: key); XCTAssertNil(parseVotingRound(value), key)
    }
    for key in ["operation_id", "request_digest"] {
      var value = exact; value[key] = 1; XCTAssertNil(parseVotingRound(value), key)
    }
  }

  func testSigningRoundReviewAcceptsVotingPerBundleFloorAndPublicIdentity() {
    var value = votingRoundProjection()
    var geometry = value["projected_response_geometry"] as! [String: Any]
    geometry["canonical_bytes"] = IOSSigningRoundLimits.maximumResponseBytes
    geometry["fragment_count"] = IOSSigningRoundLimits.maximumFrames
    value["projected_response_geometry"] = geometry
    let parsed = parseVotingRound(value)
    XCTAssertEqual(parsed?.review["purpose"] as? String, "voting_delegation")
    let content = parsed?.review["content"] as? [String: Any]
    XCTAssertEqual(content?["raw_amount_zat"] as? Int, 38_000_000)
    XCTAssertEqual(content?["delegated_amount_zat"] as? Int, 25_000_000)
    XCTAssertEqual(content?["ballot_count"] as? Int, 2)
    XCTAssertEqual((content?["hotkey_receiver"] as? String)?.count, 86)
  }

  func testResponseFrameRouterForwardsOnlyParsedRequestsAndPreservesDeferredReplies() {
    let id = String(repeating: "a", count: 64)
    let displayId = String(repeating: "b", count: 64)
    let request: [String: Any] = ["version": 1, "id": id, "displayId": displayId, "index": 7]
    var malformed = request
    malformed.removeValue(forKey: "displayId")
    XCTAssertFalse(IOSSharedSpendResponseFrameRouter.route(
      malformed, signingRoundFrame: { _, _, _, _ in XCTFail("Unexpected frame request") },
      completion: { _, _ in XCTFail("Unexpected reply") }
    ))

    for success in [true, false] {
      var pending: ((IOSSharedSpendResponseFrameRouter.Reply) -> Void)?
      var replies = 0
      XCTAssertTrue(IOSSharedSpendResponseFrameRouter.route(
        request, signingRoundFrame: { receivedID, display, index, reply in
          XCTAssertEqual(receivedID, id)
          XCTAssertEqual(display, displayId)
          XCTAssertEqual(index, 7)
          XCTAssertNil(pending)
          pending = reply
        }, completion: { receivedID, result in
          replies += 1
          XCTAssertEqual(receivedID, id)
          switch result {
          case .success(let frame):
            XCTAssertTrue(success)
            XCTAssertEqual(frame["index"] as? Int, 7)
          case .failure(let failure):
            XCTAssertFalse(success)
            XCTAssertEqual(failure, .busy)
          }
        }
      ))
      XCTAssertEqual(replies, 0)
      pending?(success ? .success(["index": 7]) : .failure(.busy))
      XCTAssertEqual(replies, 1)
    }
  }

  func testSigningRoundRequestParsersRequireExactDisplayOwnershipShapes() {
    let id = String(repeating: "a", count: 64)
    let displayId = String(repeating: "b", count: 64)
    func frame(_ index: Any) -> [String: Any] {
      ["version": 1, "id": id, "displayId": displayId, "index": index]
    }
    XCTAssertEqual(IOSSigningRoundRequest.frame(frame(0))?.displayId, displayId)
    XCTAssertEqual(IOSSigningRoundRequest.frame(frame(31))?.index, 31)
    XCTAssertEqual(IOSSigningRoundRequest.frame(frame(32))?.index, 32)
    XCTAssertEqual(IOSSigningRoundRequest.frame(frame(255))?.index, 255)
    XCTAssertEqual(IOSSigningRoundRequest.frame(frame(256))?.index, 256)
    XCTAssertEqual(IOSSigningRoundRequest.frame(frame(Int64(UInt32.max)))?.index, Int(UInt32.max))
    XCTAssertNil(IOSSigningRoundRequest.frame(frame(Int64(UInt32.max) + 1)))
    for malformed: Any in [true, 1.5, "0", -1] {
      XCTAssertNil(IOSSigningRoundRequest.frame(frame(malformed)))
    }
    XCTAssertNil(IOSSigningRoundRequest.frame(["version": 1, "id": id, "index": 0]))
    XCTAssertNil(IOSSigningRoundRequest.frame([
      "version": 1, "id": id, "displayId": displayId, "index": 0, "extra": true,
    ]))
    XCTAssertEqual(
      IOSSigningRoundRequest.conceal([
        "version": 1, "id": id, "displayId": displayId,
      ])?.displayId,
      displayId
    )
    XCTAssertNil(IOSSigningRoundRequest.conceal([
      "version": 1, "id": id, "displayId": displayId, "extra": true,
    ]))
  }


  func testSigningRoundActualSaplingReviewKeepsBoundFieldsAndInputSourceChecks() throws {
    let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "sapling-self-only-native-review", withExtension: "json"))
    let data = try Data(contentsOf: url)
    XCTAssertEqual(data.count, 9522)
    XCTAssertEqual(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
                   "f97c0166da32cc16b569185ceefdfd46403b53c518b9cc99f2411948da6fe3ab")
    let source = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let hex = try XCTUnwrap(source["review_binding"] as? String)
    let binding = stride(from: 0, to: hex.count, by: 2).map { offset -> UInt8 in
      let start = hex.index(hex.startIndex, offsetBy: offset)
      return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)!
    }
    XCTAssertNil(parseRequestReview(source, binding: binding),
      "Frozen schema-2 Sapling DTO is provenance, not an accepted current producer capture")
    // Fresh native Sapling acceptance/source/pool checks await the separately owned exporter.
  }

  func testSigningRoundActualMixedSourceFixturePreservesAmountsAndBinding() throws {
    // This checks saved presentation values and parser structure only; the
    // native runtime corpus separately revalidates current SDK-generated PCZTs.
    let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "one-time-mixed-round-review", withExtension: "json"))
    let data = try Data(contentsOf: url)
    // Exact entry in the coordinated public native presentation publication.
    XCTAssertEqual(data.count, 6328)
    XCTAssertEqual(
      SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
      "5f6f1fa128fa942cd4862a815f880188c3bcc07f315052332b192b3574076656"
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
    XCTAssertNil(parsed, "Historical mixed-source schema-2 DTO must refuse")
    let review = source
    XCTAssertEqual(review["review_binding"] as? String, hex)
    let content = try XCTUnwrap(review["content"] as? [String: Any])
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

  func testPaymentRoundFeeWarningExtractsBooleansWithoutRecomputingRustPolicy() {
    let fixture = currentPaymentFixture()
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
      return parseRequestReview(value, binding: fixture.binding)
    }
    // producer_row_09_payment_fee_warning rejects mismatched facts before prepare returns.
    for flag in [false, true] { XCTAssertNotNil(parse(flag, flag)) }
    XCTAssertNotNil(parse(false, true)); XCTAssertNotNil(parse(true, false))
  }

  func testPaymentRoundForwardsTerminalAndCandidateFlagsWithoutCandidateInference() {
    let fixture = currentPaymentFixture()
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
      return parseRequestReview(value, binding: fixture.binding)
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
  }

  func testPaymentRoundOpaqueZeroCountsBelongToThePreparedProducer() {
    let fixture = currentPaymentFixture()
    func parse(_ value: Any?) -> IOSSigningRoundReview? {
      var review = fixture.review
      var content = review["content"] as! [String: Any]
      var members = content["members"] as! [[String: Any]]
      var member = members[0]["review"] as! [String: Any]
      member["opaque_zero_outputs"] = value
      members[0]["review"] = member
      content["members"] = members
      review["content"] = content
      return parseRequestReview(review, binding: fixture.binding)
    }
    XCTAssertNotNil(parse([] as [Any]))
    XCTAssertNotNil(parse([["pool": "orchard", "count": 1], ["pool": "ironwood", "count": 1]]))
    // producer_row_08_payment_opaque_outputs owns pool/order/count semantics.
    XCTAssertNotNil(parse([["pool": "orchard", "count": 1], ["pool": "orchard", "count": 1]]))
    XCTAssertNotNil(parse([["pool": "ironwood", "count": 0], ["pool": "orchard", "count": 1]]))
  }

  func testRustCoinRoundForwardsBothTexMembers() throws {
    let url = try XCTUnwrap(Bundle(for: SharedSpendTests.self).url(
      forResource: "coin-linked_tex", withExtension: "json"
    ))
    let data = try Data(contentsOf: url)
    let review = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let hex = try XCTUnwrap(review["review_binding"] as? String)
    let binding = try stride(from: 0, to: hex.count, by: 2).map { offset -> UInt8 in
      let start = hex.index(hex.startIndex, offsetBy: offset)
      let end = hex.index(start, offsetBy: 2)
      return try XCTUnwrap(UInt8(hex[start..<end], radix: 16))
    }
    let accepted = try XCTUnwrap(parseRequestReview(review, binding: binding))
    XCTAssertEqual(accepted.memberCount, 2)
    XCTAssertEqual(NSDictionary(dictionary: accepted.review), NSDictionary(dictionary: review))
    XCTAssertEqual(accepted.binding, binding)
    XCTAssertNil(parseRequestReview(review, binding: Array(binding.dropLast())))
  }
}

extension SharedSpendTests {
  func assertSharedSpendStorageFailure(
    _ value: Any?, id: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    guard let fields = value as? [String: Any] else {
      XCTFail("Expected the closed sharedSpend purpose error", file: file, line: line); return
    }
    XCTAssertEqual(Set(fields.keys), ["version", "kind", "id", "phase", "result"], file: file, line: line)
    XCTAssertEqual(fields["version"] as? Int, 1, file: file, line: line)
    XCTAssertEqual(fields["kind"] as? String, "sharedSpend", file: file, line: line)
    XCTAssertEqual(fields["id"] as? String, id, file: file, line: line)
    XCTAssertEqual(fields["phase"] as? String, "error", file: file, line: line)
    guard let result = fields["result"] as? [String: Any] else {
      XCTFail("Expected typed storage failure result", file: file, line: line); return
    }
    XCTAssertEqual(Set(result.keys), ["code"], file: file, line: line)
    XCTAssertEqual(result["code"] as? String, "storage", file: file, line: line)
    XCTAssertNil(fields["status"], file: file, line: line)
    XCTAssertNil(fields["retained"], file: file, line: line)
  }
}

private extension Result where Failure == IOSVaultFailure {
  var failure: IOSVaultFailure? { if case .failure(let value) = self { return value }; return nil }
}
