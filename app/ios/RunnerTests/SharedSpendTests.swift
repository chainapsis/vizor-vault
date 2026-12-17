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
    let display: String
  }

  private static let expected: [Fact] = [
    Fact(path: "mixed.json", network: "testnet", geometry: [353, 1],
         amounts: [15000, 250000, 265000],
         pools: ["transparent", "orchard", "ironwood"],
         inputs: ["ironwood:refund:required:120000", "ironwood:one_time:required:100000", "ironwood:standard:required:110000"],
         transparentScopes: [],
         outputs: ["ironwood:owned_internal:unified:65000:43", "ironwood:external_payment:unified:250000:43"],
         receiverKinds: ["orchard", "orchard"], display: "0.00265 TAZ"),
    Fact(path: "owned-external.json", network: "mainnet", geometry: [284, 1],
         amounts: [20000, 10000, 20000],
         pools: ["transparent", "orchard", "ironwood"],
         inputs: ["orchard:standard:required:0", "orchard:standard:required:100000", "ironwood:standard:preauthorized_dummy:0", "ironwood:standard:preauthorized_dummy:0"],
         transparentScopes: [],
         outputs: ["orchard:owned_internal:unified:70000:43", "ironwood:owned_external_payment:unified:10000:43"],
         receiverKinds: ["orchard", "orchard"], display: "0.0002 ZEC"),
    Fact(path: "owned-transparent.json", network: "mainnet", geometry: [215, 1],
         amounts: [10000, 75000, 85000],
         pools: ["transparent", "orchard", "ironwood"],
         inputs: [],
         transparentScopes: ["ephemeral"],
         outputs: ["transparent:external_payment:tex:75000:25"],
         receiverKinds: ["transparent"], display: "0.00085 ZEC"),
    Fact(path: "payments/external-ironwood.json", network: "testnet", geometry: [422, 1],
         amounts: [20000, 1980000, 2000000],
         pools: ["transparent", "sapling", "orchard", "ironwood"],
         inputs: ["ironwood:standard:preauthorized_dummy:0", "ironwood:standard:preauthorized_dummy:0", "sapling:standard:required:1000000", "sapling:standard:required:1000000"],
         transparentScopes: [],
         outputs: ["ironwood:owned_internal:unified:0:43", "ironwood:external_payment:unified:1980000:43", "sapling:owned_external_payment:sapling:0:43", "sapling:owned_internal:sapling:0:43"],
         receiverKinds: ["orchard", "orchard", "sapling", "sapling"], display: "0.02 TAZ"),
    Fact(path: "payments/owned-transparent.json", network: "testnet", geometry: [422, 1],
         amounts: [15000, 1985000, 15000],
         pools: ["transparent", "sapling", "orchard", "ironwood"],
         inputs: ["sapling:standard:required:1000000", "sapling:standard:required:1000000"],
         transparentScopes: [],
         outputs: ["sapling:owned_external_payment:sapling:0:43", "sapling:owned_internal:sapling:0:43", "transparent:owned_external_payment:transparent:1985000:25"],
         receiverKinds: ["sapling", "sapling", "transparent"], display: "0.00015 TAZ"),
    Fact(path: "payments/transparent.json", network: "testnet", geometry: [422, 1],
         amounts: [15000, 1985000, 2000000],
         pools: ["transparent", "sapling", "orchard", "ironwood"],
         inputs: ["sapling:standard:required:1000000", "sapling:standard:required:1000000"],
         transparentScopes: [],
         outputs: ["sapling:owned_external_payment:sapling:0:43", "sapling:owned_internal:sapling:0:43", "transparent:external_payment:transparent:1985000:25"],
         receiverKinds: ["sapling", "sapling", "transparent"], display: "0.02 TAZ"),
    Fact(path: "payments/transparent-script-hash.json", network: "testnet", geometry: [422, 1],
         amounts: [15000, 1985000, 2000000],
         pools: ["transparent", "sapling", "orchard", "ironwood"],
         inputs: ["sapling:standard:required:1000000", "sapling:standard:required:1000000"],
         transparentScopes: [],
         outputs: ["sapling:owned_external_payment:sapling:0:43", "sapling:owned_internal:sapling:0:43", "transparent:external_payment:transparent:1985000:23"],
         receiverKinds: ["sapling", "sapling", "transparent"], display: "0.02 TAZ"),
    Fact(path: "plain-t-mainnet.json", network: "mainnet", geometry: [215, 1],
         amounts: [15000, 100000, 115000],
         pools: ["transparent", "orchard", "ironwood"],
         inputs: ["ironwood:standard:preauthorized_dummy:0", "ironwood:standard:preauthorized_dummy:0"],
         transparentScopes: ["external"],
         outputs: ["ironwood:owned_internal:unified:135000:43", "transparent:external_payment:transparent:100000:25"],
         receiverKinds: ["orchard", "transparent"], display: "0.00115 ZEC"),
    Fact(path: "sapling-consolidation.json", network: "testnet", geometry: [422, 1],
         amounts: [10000, 1990000, 10000],
         pools: ["transparent", "sapling", "orchard", "ironwood"],
         inputs: ["sapling:standard:required:1000000", "sapling:standard:required:1000000"],
         transparentScopes: [],
         outputs: ["sapling:owned_external_payment:sapling:1990000:43", "sapling:owned_internal:sapling:0:43"],
         receiverKinds: ["sapling", "sapling"], display: "0.0001 TAZ"),
    Fact(path: "sapling-self.json", network: "testnet", geometry: [422, 1],
         amounts: [20000, 0, 20000],
         pools: ["transparent", "sapling", "orchard", "ironwood"],
         inputs: ["ironwood:standard:preauthorized_dummy:0", "ironwood:standard:preauthorized_dummy:0", "sapling:standard:required:1000000", "sapling:standard:required:1000000"],
         transparentScopes: [],
         outputs: ["ironwood:owned_internal:unified:0:43", "ironwood:owned_internal:unified:1980000:43", "sapling:owned_external_payment:sapling:0:43", "sapling:owned_internal:sapling:0:43"],
         receiverKinds: ["orchard", "orchard", "sapling", "sapling"], display: "0.0002 TAZ"),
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
  ].mapValues { "vault_mobile::round_api::tests::" + $0 }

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
          hash(data) == "faf0cf3e22c7f9dbc872d2dc43da4ae856f62d2841586bc27616dfd61795dd5e"
    else { throw Failure.inventory }
    let manifest = try object(data)
    return try verifyRows(manifest, paths: paths, files: files, reportOn: reportOn)
  }

  private static func verifyRows(_ manifest: Object, paths: Set<String>, files: [String: Data],
                                 reportOn: IOSVaultNetwork? = nil) throws -> [Sample] {
    guard manifest["synthetic_only"] as? Bool == true,
          manifest["regeneration"] as? String
            == "VAULT_WRITE_ADAPTER_CONTRACTS=1 cargo test --locked -p vault-mobile --lib round_api::tests",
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
    var refused = 0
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
      if item.fact.network != network.label {
        guard parsed == nil else { throw Failure.network }
        outcome = "refused"
        refused += 1
        continue
      }
      guard let review = parsed else { throw Failure.projection }
      phase = "bound projection"
      guard review.binding == item.binding,
            review.operationId == item.raw["operation_id"] as? String,
            review.requestDigest == item.raw["request_digest"] as? String,
            review.memberCount == 1,
            NSDictionary(dictionary: review.review).isEqual(to: item.raw)
      else { throw Failure.projection }
      phase = "payment facts and PIN detail"
      try checkFacts(review, item.fact)
      phase = "derived controls"
      try controls(item, ready: ready)
      outcome = "matched"
      positive += 1
    }
    guard positive == (network == .mainnet ? 3 : 7), refused == 10 - positive, ready()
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
    guard let detail = review.pinSigningDetail, detail.count == 2,
          detail["kind"] as? String == "amount", detail["display"] as? String == fact.display
    else { throw Failure.projection }
  }

  // Mutations exercise the Swift projection only. The pinned raw bytes stay intact.
  private static func controls(_ item: Sample, ready: () -> Bool) throws {
    func expect(_ value: Object, accepted: Bool = false, binding: [UInt8]? = nil) throws {
      guard ready(), IOSVaultNetwork.selected.label == item.fact.network else { throw Failure.network }
      let bytes = try JSONSerialization.data(withJSONObject: value)
      let parsed = parse(bytes, binding ?? item.binding)
      defer { parsed?.close() }
      guard (parsed != nil) == accepted else { throw Failure.control }
      if let parsed {
        do { try checkFacts(parsed, item.fact); throw Failure.control } catch Failure.projection {}
      }
    }
    let raw = item.raw
    var wrong = item.binding
    wrong[0] ^= 1
    try expect(raw, binding: wrong)
    for (key, value) in [("schema_version", 2), ("profile", "signing_round_v1"), ("member_count", 2),
                         ("request_digest", nil)] as [(String, Any?)] {
      var changed = raw
      changed[key] = value
      try expect(changed)
    }
    for key in ["manifest_digest", "round_index", "roundCount", "first_ordinal", "end_ordinal",
                "expected_prefix_digest", "projected_prefix_digest", "final_round", "extra"] {
      var changed = raw
      changed[key] = NSNull()
      try expect(changed)
    }
    for (key, value) in [("canonical_bytes", IOSSigningRoundLimits.ordinaryResponseBytes + 1), ("fragment_count", IOSSigningRoundLimits.ordinaryResponseFrames + 1)] {
      var changed = raw
      var geometry = try XCTUnwrap(raw["projected_response_geometry"] as? Object)
      geometry[key] = value
      changed["projected_response_geometry"] = geometry
      try expect(changed)
    }
    let content = try XCTUnwrap(raw["content"] as? Object)
    let members = try XCTUnwrap(content["members"] as? [Object])
    let first = try XCTUnwrap(members.first)
    let member = try XCTUnwrap(first["review"] as? Object)
    func alter(_ key: String, _ value: Any, accepted: Bool = false) throws {
      var root = raw
      var copy = content
      copy[key] = value
      root["content"] = copy
      try expect(root, accepted: accepted)
    }
    func child(_ key: String, _ value: Any) throws {
      var envelope = first
      var copy = member
      copy[key] = value
      envelope["review"] = copy
      try alter("members", [envelope])
    }
    var misplaced = first
    misplaced["ordinal"] = 1
    try alter("members", [misplaced])
    try alter("fee_above_standard", 0)
    try child("change_index_unusual", 1)
    try child("network", item.fact.network == "mainnet" ? "testnet" : "mainnet")
    let account = try XCTUnwrap(member["account_commitment"] as? String)
    try child("account_commitment", (account.first == "0" ? "1" : "0") + String(account.dropFirst()))

    guard item.fact.path == "sapling-self.json" else { return }
    let inputs = try XCTUnwrap(member["inputs"] as? [Object])
    let index = try XCTUnwrap(inputs.firstIndex { $0["pool"] as? String == "sapling" })
    var badSource = inputs
    badSource[index]["address_source"] = "unknown"
    try child("inputs", badSource)
    var unknown = inputs
    unknown[index]["pool"] = "sprout"
    try child("inputs", unknown)
    let pools = try XCTUnwrap(content["pools"] as? [Object])
    guard pools.count == 4 else { throw Failure.projection }
    var altered = pools
    altered[1]["pool"] = "sprout"
    try alter("pools", altered)
    try alter("pools", pools + [pools[1]])
    // The parser caps known rows. The separate fixture oracle requires the exact set.
    altered = pools
    altered[2]["pool"] = "sapling"
    try alter("pools", altered, accepted: true)
    try alter("pools", pools.filter { $0["pool"] as? String != "sapling" }, accepted: true)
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

enum PqReviewAdapterContract {
  static func load() throws -> [(name: String, cases: [[String: Any]], binding: [UInt8])] {
    let corpus = try IndependentAdapterCaptures.load("pq-review")
    XCTAssertEqual(corpus["schema"] as? String, "vault.pq-review-adapter-contract.v1")
    XCTAssertEqual(corpus["public_fixture"] as? Bool, true)
    XCTAssertEqual(corpus["normalized_fields"] as? [String], [])
    let families = try XCTUnwrap(corpus["families"] as? [[String: Any]])
    XCTAssertEqual(families.compactMap { $0["family"] as? String }, ["send", "move_in", "move_out", "shielding"])
    return try families.map { family in
      let name = try XCTUnwrap(family["family"] as? String)
      let cases = try XCTUnwrap(family["cases"] as? [[String: Any]])
      var ids = Set(["valid", "wrong_schema", "wrong_binding", "unknown_content_field", "member_count",
        "obsolete_role", "unknown_output_field", "total_leaving_conflict", "headline_conflict",
        "wrong_fee_type", "oversized_outputs", "oversized_geometry", "status_32", "status_33"])
      if ["send", "move_in"].contains(name) { ids.insert("own_role_conflict") }
      XCTAssertEqual(cases.count, ids.count)
      XCTAssertEqual(Set(cases.compactMap { $0["id"] as? String }), ids)
      let proof = try XCTUnwrap(family["binding_proof"] as? [String: Any])
      XCTAssertEqual(proof["review_hash_version"] as? Int, 1)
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

  func testReboundMessengerRejectsTheOldRoundReviewReply() throws {
    let corpus = try OrdinarySendAdapterContract.load()
    let valid = try XCTUnwrap(corpus.cases.first { $0["id"] as? String == "valid" })
    let raw = try XCTUnwrap(valid["review"] as? [String: Any])
    let parsed = try XCTUnwrap(parseRequestReview(raw, binding: corpus.binding))
    onMain {
      let id = String(repeating: "ab", count: 32)
      let gate = IOSVaultStorageGate()
      let owner = try! gate.reserveOwner()
      let original = roundReviewed(12)
      var pending: ((Result<IOSSigningRoundReview, IOSVaultFailure>) -> Void)?
      var cancelledRounds: [VaultNativeToken] = []
      let coordinator = IOSSigningRoundCoordinator(
        workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, retireRoot: { _ in },
        now: { 100 }, foreground: { true },
        acknowledge: { _, done in done(original) },
        review: { _, _, _, done in pending = done },
        finish: { _, _, _, _, _, _, _ in XCTFail("Rebinding must not approve") },
        redisplay: { _, _, _, _, _ in XCTFail("Rebinding must not request metadata") },
        frame: { _, _, _, _, _, _, _ in XCTFail("Rebinding must not request a frame") },
        cancelIntake: { _ in XCTFail("Reviewed root must use its terminal token"); return 9 },
        concealRequest: { _ in XCTFail("Terminal close must use its terminal token"); return 9 },
        terminalCancel: { cancelledRounds.append($0); return 0 }, clearCamera: { _ in }, event: { _ in }
      )
      let old = NativeBridgeTestMessenger()
      let bridge = VaultTests.signingBridgeFixture(coordinator, ownerID: id, storageGate: gate)
      old.configure(bridge, presenter: nil); bridge.didBecomeActive()
      let adopted = try! coordinator.adopt(id: id, begin: roundScan(10), storageOwner: owner).get()
      _ = coordinator.acceptFrame(roundScan(10, state: 3, unique: 1, expected: 1), handle: adopted.handle)
      XCTAssertTrue(coordinator.cameraStopped(handle: adopted.handle, result: roundHidden(11), completeCamera: { true }))
      var oldReply: Any?
      var replies = 0
      old.call("acknowledgeSigningScanHidden", arguments: ["version": 1, "id": id, "handle": adopted.handle]) {
        replies += 1; oldReply = $0
      }
      XCTAssertNotNil(pending)
      XCTAssertNil(oldReply)
      let successor = NativeBridgeTestMessenger()
      successor.configure(bridge, presenter: nil); bridge.didBecomeActive()
      pending?(.success(parsed))
      XCTAssertEqual(replies, 1)
      XCTAssertEqual((oldReply as? FlutterError)?.code, "vault_inactive")
      XCTAssertNil(oldReply as? [String: Any])
      // Rebinding fences delivery; it is not claimed to terminate the process
      // or retire the shared native owner. Cleanup uses the successor channel.
      var closed: Any?
      successor.call("terminateSigningOperation", arguments: ["version": 1, "id": id]) { closed = $0 }
      XCTAssertEqual((closed as? [String: Any])?["status"] as? String, "closed")
      XCTAssertEqual(cancelledRounds.count, 1)
      XCTAssertTrue(cancelledRounds.first.map { IOSSharedSpendBytes.sameToken($0, original.terminal_cancel) } == true)
      XCTAssertEqual(parsed.bindingHex, "")
      XCTAssertFalse(coordinator.hasOwner)
      XCTAssertFalse(coordinator.hasCleanupFault)
    }
  }

  func testInterruptedPublicFamilyReviewCannotResurrectAfterReplacement() throws {
    let ordinary = try OrdinarySendAdapterContract.load()
    let batch = try BatchReviewAdapterContract.load()
    var families: [(name: String, cases: [[String: Any]], binding: [UInt8])] = [
      ("ordinary-send", ordinary.cases, ordinary.binding),
      ("batch", batch.cases, batch.binding),
    ]
    families += try VotingReviewAdapterContract.load().map { ("voting/\($0.name)", $0.cases, $0.binding) }
    families += try PqReviewAdapterContract.load().map { ("pq/\($0.name)", $0.cases, $0.binding) }
    for family in families {
      let valid = try XCTUnwrap(family.cases.first { $0["id"] as? String == "valid" })
      let raw = try XCTUnwrap(valid["review"] as? [String: Any])
      if raw["network"] as? String != IOSVaultNetwork.selected.label {
        XCTAssertNil(parseRequestReview(raw, binding: family.binding))
        continue
      }
      let parsed = try XCTUnwrap(parseRequestReview(raw, binding: family.binding))
      onMain {
        let id = String(repeating: "ab", count: 32)
        let nextId = String(repeating: "cd", count: 32)
        let gate = IOSVaultStorageGate()
        let owner = try! gate.reserveOwner()
        let original = roundReviewed(12)
        var pending: ((Result<IOSSigningRoundReview, IOSVaultFailure>) -> Void)?
        var cancelledScans: [VaultNativeToken] = []
        var cancelledRounds: [VaultNativeToken] = []
        var concealedRequests: [VaultNativeToken] = []
        var replies = 0
        func cancelOwnedRound(_ token: VaultNativeToken) -> UInt32 {
          cancelledRounds.append(token)
          return 0
        }
        let coordinator = IOSSigningRoundCoordinator(
          workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, retireRoot: { _ in },
          now: { 100 }, foreground: { true },
          acknowledge: { _, done in done(original) },
          review: { token, _, storage, done in
            XCTAssertTrue(IOSSharedSpendBytes.sameToken(token, original.review))
            XCTAssertTrue(storage === owner)
            pending = done
          },
          finish: { _, _, _, _, _, _, _ in XCTFail("Interrupted review reached protected signing") },
          redisplay: { _, _, _, _, _ in XCTFail("Interrupted review published metadata") },
          frame: { _, _, _, _, _, _, _ in XCTFail("Interrupted review published a frame") },
          cancelIntake: { cancelledScans.append($0); return 0 },
          concealRequest: { concealedRequests.append($0); return 0 },
          terminalCancel: { cancelOwnedRound($0) },
          clearCamera: { _ in }, event: { _ in }
        )
        let adopted = try! coordinator.adopt(id: id, begin: roundScan(10), storageOwner: owner).get()
        _ = coordinator.acceptFrame(roundScan(10, state: 3, unique: 1, expected: 1), handle: adopted.handle)
        XCTAssertTrue(coordinator.cameraStopped(handle: adopted.handle, result: roundHidden(11), completeCamera: { true }))
        var outcome: Result<[String: Any], IOSVaultFailure>?
        coordinator.acknowledgeHidden(id: id, handle: adopted.handle) { replies += 1; outcome = $0 }
        XCTAssertNotNil(pending)
        coordinator.interrupt()
        XCTAssertTrue(coordinator.hasOwner)
        XCTAssertTrue(owner.isCurrent)
        XCTAssertNil(outcome)
        XCTAssertTrue(cancelledRounds.isEmpty)

        let complete = pending!
        let wipes = observedWipes { complete(.success(parsed)) }
        XCTAssertEqual(outcome?.failure, .cancelled, family.name)
        XCTAssertEqual(replies, 1)
        XCTAssertEqual(parsed.bindingHex, "")
        XCTAssertTrue(wipes.contains(32))
        XCTAssertFalse(coordinator.hasOwner)
        XCTAssertFalse(owner.isCurrent)
        XCTAssertEqual(cancelledRounds.count, 1)
        XCTAssertTrue(cancelledRounds.first.map { IOSSharedSpendBytes.sameToken($0, original.terminal_cancel) } == true)
        XCTAssertTrue(cancelledScans.isEmpty)
        XCTAssertTrue(concealedRequests.isEmpty)

        let successorOwner = try! gate.reserveOwner()
        let successorScan = roundScan(90)
        let successor = try! coordinator.adopt(id: nextId, begin: successorScan, storageOwner: successorOwner).get()
        complete(.success(parsed))
        XCTAssertEqual(replies, 1)
        XCTAssertTrue(coordinator.hasOwner)
        XCTAssertTrue(successorOwner.isCurrent)
        XCTAssertEqual(cancelledRounds.count, 1)
        XCTAssertTrue(cancelledScans.isEmpty)
        coordinator.cancelScan(id: nextId, handle: successor.handle) { XCTAssertEqual(try! $0.get()["status"] as? String, "revoked") }
        XCTAssertEqual(cancelledScans.count, 1)
        XCTAssertTrue(cancelledScans.first.map { IOSSharedSpendBytes.sameToken($0, successorScan.scan) } == true)
        XCTAssertFalse(coordinator.hasOwner)
        XCTAssertFalse(coordinator.hasCleanupFault)
      }
    }
  }

  func testPublicFamilyReviewsRejectForeignApprovalAuthorityBeforeProtectedWork() throws {
    let ordinary = try OrdinarySendAdapterContract.load()
    let batch = try BatchReviewAdapterContract.load()
    var families: [(name: String, cases: [[String: Any]], binding: [UInt8])] = [
      ("ordinary-send", ordinary.cases, ordinary.binding),
      ("batch", batch.cases, batch.binding),
    ]
    families += try VotingReviewAdapterContract.load().map { ("voting/\($0.name)", $0.cases, $0.binding) }
    families += try PqReviewAdapterContract.load().map { ("pq/\($0.name)", $0.cases, $0.binding) }
    for family in families {
      let valid = try XCTUnwrap(family.cases.first { $0["id"] as? String == "valid" })
      let raw = try XCTUnwrap(valid["review"] as? [String: Any])
      if raw["network"] as? String != IOSVaultNetwork.selected.label {
        XCTAssertNil(parseRequestReview(raw, binding: family.binding))
        continue
      }
      let parsed = try XCTUnwrap(parseRequestReview(raw, binding: family.binding))
      onMain {
        let id = String(repeating: "ab", count: 32)
        let gate = IOSVaultStorageGate()
        let owner = try! gate.reserveOwner()
        var protectedCalls = 0
        let originalScan = roundScan(10)
        let originalReview = roundReviewed(12)
        var cancelledScans: [VaultNativeToken] = []
        var concealedRequests: [VaultNativeToken] = []
        var cancelledRounds: [VaultNativeToken] = []
        let coordinator = IOSSigningRoundCoordinator(
          workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, retireRoot: { _ in },
          foreground: { true }, acknowledge: { _, done in done(originalReview) },
          review: { _, _, _, done in done(.success(parsed)) },
          finish: { _, _, _, _, _, _, _ in protectedCalls += 1; XCTFail("Foreign authority reached protected work") },
          redisplay: { _, _, _, _, done in done(.failure(.unavailable)) },
          frame: { _, _, _, _, _, _, done in done(.failure(.unavailable)) },
          cancelIntake: { cancelledScans.append($0); return 0 },
          concealRequest: { concealedRequests.append($0); return 0 },
          terminalCancel: { cancelledRounds.append($0); return 0 },
          clearCamera: { _ in }, event: { _ in }
        )
        let adopted = try! coordinator.adopt(id: id, begin: originalScan, storageOwner: owner).get()
        _ = coordinator.acceptFrame(roundScan(10, state: 3, unique: 1, expected: 1), handle: adopted.handle)
        XCTAssertTrue(coordinator.cameraStopped(handle: adopted.handle, result: roundHidden(11), completeCamera: { true }))
        var ready: [String: Any]?
        coordinator.acknowledgeHidden(id: id, handle: adopted.handle) { ready = try? $0.get() }
        XCTAssertEqual(ready?["phase"] as? String, "reviewing", family.name)
        XCTAssertEqual(NSDictionary(dictionary: ready!["review"] as! [String: Any]), NSDictionary(dictionary: raw))
        let reviewId = ready!["reviewId"] as! String
        let binding = ready!["binding"] as! String
        let wrongBinding = (binding.first == "0" ? "1" : "0") + String(binding.dropFirst())
        for (operation, review, observed) in [
          (String(repeating: "12", count: 32), reviewId, binding),
          (id, String(repeating: "34", count: 32), binding),
          (id, reviewId, wrongBinding),
        ] {
          var failure: IOSVaultFailure?
          coordinator.finish(id: operation, reviewId: review, binding: observed) { failure = $0.failure }
          XCTAssertEqual(failure, .native, family.name)
          XCTAssertEqual(protectedCalls, 0, family.name)
          XCTAssertTrue(coordinator.hasOwner, family.name)
          XCTAssertTrue(cancelledScans.isEmpty, family.name)
          XCTAssertTrue(concealedRequests.isEmpty, family.name)
          XCTAssertTrue(cancelledRounds.isEmpty, family.name)
        }
        var closed = false
        coordinator.terminate(id: id) { closed = (try? $0.get()) != nil }
        XCTAssertTrue(closed, family.name)
        XCTAssertTrue(cancelledScans.isEmpty, family.name)
        XCTAssertTrue(concealedRequests.isEmpty, family.name)
        XCTAssertEqual(cancelledRounds.count, 1, family.name)
        XCTAssertTrue(cancelledRounds.first.map {
          IOSSharedSpendBytes.sameToken($0, originalReview.terminal_cancel)
        } == true, "\(family.name) cleanup round")
        XCTAssertFalse(coordinator.hasOwner, family.name)
        XCTAssertFalse(coordinator.hasCleanupFault, family.name)
      }
    }
  }

  private func isRefusal(_ item: [String: Any]) throws -> Bool {
    let status = try XCTUnwrap(item["status"] as? UInt32)
    guard status != 0 else { return false }
    XCTAssertEqual(item["id"] as? String, "status_\(status)")
    let failure = IOSVaultFailure.ownerFailure(status) ?? .native
    XCTAssertEqual(failure, status == 32 ? .native : .rustStatus(status))
    return true
  }

  func testActualPqAdapterMutations() throws {
    let accepted = Set(["valid", "obsolete_role", "unknown_output_field", "total_leaving_conflict",
      "headline_conflict", "own_role_conflict", "oversized_outputs"])
    for family in try PqReviewAdapterContract.load() {
      for item in family.cases {
        if try isRefusal(item) { continue }
        let id = try XCTUnwrap(item["id"] as? String)
        let review = try XCTUnwrap(item["review"] as? [String: Any])
        let parsed = parseRequestReview(review, binding: family.binding)
        XCTAssertEqual(parsed != nil, accepted.contains(id) && review["network"] as? String == IOSVaultNetwork.selected.label, "\(family.name):\(id)")
        if let parsed {
          // Rust owns role and amount meaning; Swift forwards the bounded projection unchanged.
          XCTAssertEqual(NSDictionary(dictionary: parsed.review), NSDictionary(dictionary: review))
          XCTAssertEqual(parsed.binding, family.binding)
        }
      }
    }
  }

  func testReviewContentAndGeometryRequireExactlyTheGeneratedKeys() throws {
    func check(_ cases: [[String: Any]], binding: [UInt8], contentKeys: Set<String>) throws {
      let valid = try XCTUnwrap(cases.first { $0["id"] as? String == "valid" })
      let review = try XCTUnwrap(valid["review"] as? [String: Any])
      XCTAssertNotNil(parseRequestReview(review, binding: binding))
      for (field, keys) in [
        ("content", contentKeys),
        ("projected_response_geometry", SigningReviewKeys.projectedResponseGeometry),
      ] {
        let original = try XCTUnwrap(review[field] as? [String: Any])
        XCTAssertEqual(Set(original.keys), keys)
        var changed = review
        for key in keys {
          var missing = original
          missing.removeValue(forKey: key)
          changed[field] = missing
          XCTAssertNil(parseRequestReview(changed, binding: binding), "\(field).\(key)")
        }
        var extra = original
        extra["unexpected"] = NSNull()
        changed[field] = extra
        XCTAssertNil(parseRequestReview(changed, binding: binding), field)
      }
    }
    for payment in [try OrdinarySendAdapterContract.load(), try BatchReviewAdapterContract.load()] {
      try check(payment.cases, binding: payment.binding, contentKeys: SigningReviewKeys.paymentContent)
    }
    for vote in try VotingReviewAdapterContract.load() {
      try check(vote.cases, binding: vote.binding, contentKeys: SigningReviewKeys.votingContent)
    }
  }

  func testActualSingleAndMultiVotingAdapterMutations() throws {
    for family in try VotingReviewAdapterContract.load() {
      for item in family.cases {
        if try isRefusal(item) { continue }
        let id = try XCTUnwrap(item["id"] as? String)
        let review = try XCTUnwrap(item["review"] as? [String: Any])
        let parsed = parseRequestReview(review, binding: family.binding)
        // These two post-export edits are rejected upstream by producer_row_23_voting_totals.
        let projects = ["valid", "raw_total_conflict", "delegated_total_conflict"].contains(id)
        XCTAssertEqual(parsed != nil, projects, "\(family.name):\(id)")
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
      let accepted = ["valid", "wrong_member_schema", "request_digest_mismatch", "conflicting_fee_flag"].contains(id)
      XCTAssertEqual(parsed != nil, accepted, id)
      if let parsed {
        // Rust owns request-digest meaning; native forwards its bounded projection unchanged.
        XCTAssertEqual(NSDictionary(dictionary: parsed.review), NSDictionary(dictionary: review), id)
        XCTAssertEqual(parsed.binding, corpus.binding, id)
        XCTAssertEqual(parsed.memberCount, 2, id)
      }
    }
  }

  func testLiveOrdinarySendAdapterMutations() throws {
    let corpus = try OrdinarySendAdapterContract.load()
    for item in corpus.cases {
      if try isRefusal(item) { continue }
      let id = try XCTUnwrap(item["id"] as? String)
      let review = try XCTUnwrap(item["review"] as? [String: Any])
      if id == "valid" {
        var wrongSchema = review
        wrongSchema["schema_version"] = 3
        XCTAssertNil(parseRequestReview(wrongSchema, binding: corpus.binding))
      }
      let parsed = parseRequestReview(review, binding: corpus.binding)
      let accepted = ["valid", "wrong_member_schema", "missing_ownership_claim", "conflicting_fee_flag"].contains(id)
      XCTAssertEqual(parsed != nil, accepted, id)
      if let parsed {
        // Parser-only mutations do not bypass Rust's precommit projection gate.
        XCTAssertEqual(NSDictionary(dictionary: parsed.review), NSDictionary(dictionary: review), id)
        XCTAssertEqual(parsed.binding, corpus.binding, id)
      }
    }
  }

  private func onMain(_ body: () -> Void) {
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
    XCTAssertEqual(IOSProtectedAction.deadline(now: 10), 130)
    XCTAssertEqual(IOSProtectedAction.deadline(now: 10, budget: 0.5), 10.5)
    for budget in [0, -1, 121, TimeInterval.infinity, TimeInterval.nan] {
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

  private func roundScan(_ seed: UInt8, state: UInt32 = 0,
                         unique: UInt32 = 0, expected: UInt32 = 0) -> VaultRoundScanResult {
    var value = VaultRoundScanResult()
    value.status = [UInt32(1), 2].contains(state) ? 4 : 0
    value.scan = token(seed)
    value.unique_fragments = unique
    value.expected_fragments = expected
    value.frame_state = state
    return value
  }

  private func roundHidden(_ seed: UInt8) -> VaultRoundHiddenResult {
    var value = VaultRoundHiddenResult()
    value.status = 0
    value.hidden = token(seed)
    return value
  }

  private func roundReplay(_ seed: UInt8) -> VaultRoundHiddenAcknowledgeResult {
    var value = VaultRoundHiddenAcknowledgeResult()
    value.status = 0
    value.outcome = 2
    value.response.display = token(seed)
    value.response.acknowledgement = token(seed &+ 1)
    return value
  }

  private func roundReviewed(_ seed: UInt8, outcome: UInt32 = 1) -> VaultRoundHiddenAcknowledgeResult {
    var value = VaultRoundHiddenAcknowledgeResult()
    value.status = 0
    value.outcome = outcome
    value.review = token(seed)
    value.request_retire = token(seed &+ 1)
    value.terminal_cancel = token(seed &+ 2)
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



  private func roundReview(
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

  private func acceptsOnlyIntegerNumberTokens(_ source: String) -> Bool {
    Data(source.utf8).withUnsafeBytes {
      IOSSigningRoundReview.hasOnlyIntegerNumberTokens(UnsafeBufferPointer(
        start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count
      ))
    }
  }

  // Verified, lossless current producer capture; no historical fallback.
  private func currentPaymentFixture() -> (review: [String: Any], binding: [UInt8]) {
    let corpus = try! OrdinarySendAdapterContract.load()
    let valid = corpus.cases.first { $0["id"] as? String == "valid" }!
    return (valid["review"] as! [String: Any], corpus.binding)
  }

  private func parseRequestReview(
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
    canonicalBytes: Int = 1, coarserFrameCounts: [Int] = [], repairFrameCount: Int = 0
  ) -> [String: Any] {
    let digest = String(repeating: "ab", count: 32)
    return [
      "ok": true, "kind": "signingRoundResponse", "protocolVersion": 1,
      "operationId": digest, "requestDigest": digest,
      "aggregateReviewHash": String(repeating: "07", count: 32),
      "itemCount": 1, "canonicalBytes": canonicalBytes,
      "frameCount": frameCount, "maxSide": maxSide,
      "coarserFrameCounts": coarserFrameCounts, "repairFrameCount": repairFrameCount,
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
    frameCount: Int = 1, maxSide: Int = 21,
    canonicalBytes: Int = 1
  ) -> IOSSigningRoundMetadata {
    parseRoundFrames(roundFrameEnvelope(
      frameCount: frameCount, maxSide: maxSide,
      canonicalBytes: canonicalBytes
    ))!
  }

  func testSigningRoundFramesParseAuthoritativeNativeCamelCaseOnly() {
    let parsed = parseRoundFrames(roundFrameEnvelope())
    XCTAssertEqual(parsed?.operationId, String(repeating: "ab", count: 32))
    XCTAssertEqual(parsed?.identity.requestDigest, String(repeating: "ab", count: 32))
    XCTAssertEqual(parsed?.count, 1)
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

  func testSigningRoundMetadataRejectsOldFramesAndEveryMalformedGeometryField() {
    let exact = roundFrameEnvelope()
    XCTAssertEqual(exact.count, 12)
    for key in exact.keys { var value = exact; value.removeValue(forKey: key); XCTAssertNil(parseRoundFrames(value), key) }
    for (key, bad): (String, Any) in [
      ("ok", 1), ("kind", "signingResponse"), ("protocolVersion", true),
      ("itemCount", 0), ("itemCount", IOSSigningRoundLimits.maximumMembers + 1), ("canonicalBytes", 0), ("canonicalBytes", IOSSigningRoundLimits.maximumEnvelopeBytes + 1),
      ("frameCount", 0), ("frameCount", IOSSigningRoundLimits.maximumFrames + 1), ("frameCount", true), ("frameCount", 1.5),
      ("maxSide", 20), ("maxSide", 22), ("maxSide", 121), ("maxSide", "21"),
      ("requestDigest", String(repeating: "AB", count: 32)), ("requestDigest", NSNull()),
    ] { var value = exact; value[key] = bad; XCTAssertNil(parseRoundFrames(value), "\(key): \(bad)") }
    var eager = exact; eager["frames"] = [["size":21,"modules":String(repeating:"0",count:441)]]
    XCTAssertNil(parseRoundFrames(eager))
    // This parser has no purpose. Structural acceptance alone cannot authorize
    // publication; matches(_:) requires a family-bounded captured review.
    var maximum = exact; maximum["frameCount"] = IOSSigningRoundLimits.maximumFrames; maximum["maxSide"] = IOSSigningRoundLimits.maximumSide; maximum["canonicalBytes"] = IOSSigningRoundLimits.maximumEnvelopeBytes
    XCTAssertNotNil(parseRoundFrames(maximum))
    XCTAssertFalse(parseRoundFrames(maximum)!.matches(roundReview(operationId:String(repeating:"ab",count:32))))
    XCTAssertTrue(parseRoundFrames(exact)!.matches(roundReview(operationId:String(repeating:"ab",count:32))))
    var wrong = exact; wrong["aggregateReviewHash"] = String(repeating:"00",count:32)
    XCTAssertFalse(parseRoundFrames(wrong)!.matches(roundReview(operationId:String(repeating:"ab",count:32))))
    wrong = exact; wrong["requestDigest"] = String(repeating:"00",count:32)
    XCTAssertFalse(parseRoundFrames(wrong)!.matches(roundReview(operationId:String(repeating:"ab",count:32))))
  }

  func testPinDetailUsesOnlyTheFrozenNetwork() throws {
    let fixture = currentPaymentFixture()
    let content = try XCTUnwrap(fixture.review["content"] as? [String: Any])
    for (network, unit) in [(IOSVaultNetwork.mainnet, "ZEC"), (.testnet, "TAZ")] {
      let detail = IOSSigningRoundReview.pinSigningDetail(purpose: "payment", content: content, network: network)
      XCTAssertEqual(detail?["display"] as? String, "0.0003 \(unit)")
    }
    var missingNetwork = fixture.review
    missingNetwork.removeValue(forKey: "network")
    XCTAssertNil(parseRequestReview(missingNetwork, binding: fixture.binding))
  }

  func testCredentialSummaryUsesTheVerifiedBoundTotalAndNotRecipientArithmetic() throws {
    let fixture = currentPaymentFixture()
    var review = fixture.review
    var content = try XCTUnwrap(review["content"] as? [String: Any])
    let parsed = try XCTUnwrap(parseRequestReview(review, binding: fixture.binding))
    XCTAssertEqual(parsed.pinSigningDetail?["kind"] as? String, "amount")
    XCTAssertEqual(parsed.pinSigningDetail?["display"] as? String, "0.0003 ZEC")
    XCTAssertEqual(Set(parsed.pinSigningDetail?.keys.map { $0 } ?? []), ["kind", "display"])

    // An internal movement displays the same Rust total, which is only the fee.
    // Do not derive a replacement amount from its owned outputs.
    content["total_leaving_zat"] = content["fee_zat"]
    review["content"] = content
    let internalMove = try XCTUnwrap(parseRequestReview(review, binding: fixture.binding))
    XCTAssertEqual(internalMove.pinSigningDetail?["kind"] as? String, "amount")
    XCTAssertEqual(internalMove.pinSigningDetail?["display"] as? String, "0.0002 ZEC")
    XCTAssertEqual(Set(internalMove.pinSigningDetail?.keys.map { $0 } ?? []), ["kind", "display"])

    content["total_leaving_zat"] = 0
    review["content"] = content
    let invalidTotal = try XCTUnwrap(parseRequestReview(review, binding: fixture.binding))
    XCTAssertNil(invalidTotal.pinSigningDetail)
  }

  func testCredentialSummaryKeepsVoteWithoutAnAmount() throws {
    let vote = try XCTUnwrap(parseVotingRound(votingRoundProjection()))
    XCTAssertEqual(vote.pinSigningDetail?["kind"] as? String, "vote")
    XCTAssertEqual(Set(vote.pinSigningDetail?.keys.map { $0 } ?? []), ["kind"])
  }

  func testIndependentProducerFixtureAndDerivedResponseBounds() {
    let fixture = currentPaymentFixture()
    XCTAssertNotNil(
      parseRequestReview(fixture.review, binding: fixture.binding),
      "The current JSON fixture preserves the standard-input native binding baseline."
    )

    var derivedAtLimit = fixture.review
    var geometry = derivedAtLimit["projected_response_geometry"] as! [String: Any]
    // Synthetic adapter cap control, not a new producer/encoder capture.
    geometry["canonical_bytes"] = IOSSigningRoundLimits.ordinaryResponseBytes
    geometry["fragment_count"] = IOSSigningRoundLimits.ordinaryResponseFrames
    derivedAtLimit["projected_response_geometry"] = geometry
    let reviewAtLimit = try! XCTUnwrap(
      parseRequestReview(derivedAtLimit, binding: fixture.binding)
    )

    var finalAtLimit = roundFrameEnvelope(
      frameCount: IOSSigningRoundLimits.ordinaryResponseFrames, maxSide: IOSSigningRoundLimits.maximumSide, canonicalBytes: geometry["canonical_bytes"] as! Int
    )
    finalAtLimit["operationId"] = derivedAtLimit["operation_id"]
    finalAtLimit["aggregateReviewHash"] = derivedAtLimit["review_binding"]
    finalAtLimit["requestDigest"] = derivedAtLimit["request_digest"]
    let metadataAtLimit = try! XCTUnwrap(parseRoundFrames(finalAtLimit))
    XCTAssertTrue(metadataAtLimit.matches(reviewAtLimit))

    var derivedOneOver = derivedAtLimit
    geometry["fragment_count"] = IOSSigningRoundLimits.ordinaryResponseFrames + 1
    derivedOneOver["projected_response_geometry"] = geometry
    XCTAssertNil(parseRequestReview(derivedOneOver, binding: fixture.binding))

    var wrongProjection = finalAtLimit
    wrongProjection["frameCount"] = IOSSigningRoundLimits.ordinaryResponseFrames - 1
    XCTAssertFalse(try! XCTUnwrap(parseRoundFrames(wrongProjection)).matches(reviewAtLimit))
    wrongProjection = finalAtLimit
    wrongProjection["canonicalBytes"] = (geometry["canonical_bytes"] as! Int) + 1
    XCTAssertFalse(try! XCTUnwrap(parseRoundFrames(wrongProjection)).matches(reviewAtLimit))

    var wrongSide = finalAtLimit
    wrongSide["maxSide"] = IOSSigningRoundLimits.maximumSide + 4
    XCTAssertNil(parseRoundFrames(wrongSide))
  }

  private func assertResponseFamilyBounds(
    _ source: [String: Any], binding: [UInt8], bytes: Int, frames: Int,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    func projection(_ byteCount: Int, _ frameCount: Int) -> [String: Any] {
      var value = source
      value["projected_response_geometry"] = [
        "canonical_bytes": byteCount, "fragment_count": frameCount,
        "max_qr_side": NSNull(), "qr_payload_bytes": NSNull(),
      ]
      return value
    }
    // These controls test adapter admission and exact metadata matching. The
    // encoder owns fragment derivation.
    let piece = IOSSigningRoundLimits.responseFragmentBytes
    for (byteCount, frameCount) in [(1, 1), (bytes, (bytes + piece - 1) / piece), (bytes, frames)] {
      let parsed = try XCTUnwrap(parseRequestReview(projection(byteCount, frameCount), binding: binding),
        file: file, line: line)
      var metadata = roundFrameEnvelope(frameCount: frameCount, maxSide: 117, canonicalBytes: byteCount)
      metadata["operationId"] = source["operation_id"]
      metadata["requestDigest"] = source["request_digest"]
      metadata["aggregateReviewHash"] = source["review_binding"]
      metadata["itemCount"] = source["member_count"]
      XCTAssertTrue(try XCTUnwrap(parseRoundFrames(metadata), file: file, line: line).matches(parsed),
        file: file, line: line)
      // At the envelope ceiling, +1 must fail parsing. Use an in-range
      // mismatch as well so the exact review binding is still exercised.
      var wrongBytes = byteCount + 1
      if byteCount == IOSSigningRoundLimits.maximumEnvelopeBytes {
        var oversized = metadata
        oversized["canonicalBytes"] = wrongBytes
        XCTAssertNil(parseRoundFrames(oversized), file: file, line: line)
        wrongBytes = byteCount - 1
      }
      for (key, mismatch) in [("canonicalBytes", wrongBytes), ("frameCount", frameCount == 1 ? 2 : frameCount - 1)] {
        var wrong = metadata; wrong[key] = mismatch
        XCTAssertFalse(try XCTUnwrap(parseRoundFrames(wrong), file: file, line: line).matches(parsed),
          key, file: file, line: line)
      }
    }
    for (byteCount, frameCount) in [(0, 1), (1, 0), (bytes + 1, frames), (bytes, frames + 1)] {
      XCTAssertNil(parseRequestReview(projection(byteCount, frameCount), binding: binding),
        "bytes=\(byteCount), frames=\(frameCount)", file: file, line: line)
    }
    for key in ["max_qr_side", "qr_payload_bytes"] {
      var value = projection(bytes, frames)
      var geometry = value["projected_response_geometry"] as! [String: Any]
      geometry.removeValue(forKey: key); value["projected_response_geometry"] = geometry
      XCTAssertNil(parseRequestReview(value, binding: binding), key, file: file, line: line)
      geometry[key] = 1; value["projected_response_geometry"] = geometry
      XCTAssertNil(parseRequestReview(value, binding: binding), key, file: file, line: line)
    }
  }

  func testUnknownPurposeHasNoResponseLimits() {
    for purpose in ["", "unknown", "pq_transparent ", "PQ_TRANSPARENT", "voting"] {
      XCTAssertNil(IOSSigningRoundLimits.forReview(purpose))
    }
  }

  func testPaymentResponseFamilyByteAndFrameBoundaries() throws {
    let fixture = currentPaymentFixture()
    try assertResponseFamilyBounds(fixture.review, binding: fixture.binding, bytes: IOSSigningRoundLimits.ordinaryResponseBytes, frames: IOSSigningRoundLimits.ordinaryResponseFrames)
  }

  func testVotingResponseFamilyByteAndFrameBoundaries() throws {
    try assertResponseFamilyBounds(votingRoundProjection(),
      binding: [UInt8](repeating: 0x12, count: 32), bytes: IOSSigningRoundLimits.ordinaryResponseBytes, frames: IOSSigningRoundLimits.ordinaryResponseFrames)
  }

  func testSyntheticPqResponseFamilyByteAndFrameBoundaries() throws {
    let family = try XCTUnwrap(PqReviewAdapterContract.load().first { $0.name == "move_in" })
    let valid = try XCTUnwrap(family.cases.first { $0["id"] as? String == "valid" })
    var value = try XCTUnwrap(valid["review"] as? [String: Any])
    // Exercise geometry on the selected network. The unmodified Testnet
    // capture is tested separately by testActualPqAdapterMutations.
    var content = try XCTUnwrap(value["content"] as? [String: Any])
    content["network"] = IOSVaultNetwork.selected.label
    value["network"] = IOSVaultNetwork.selected.label
    value["content"] = content
    try assertResponseFamilyBounds(value, binding: family.binding,
      bytes: IOSSigningRoundLimits.pqResponseBytes, frames: IOSSigningRoundLimits.pqResponseFrames)
  }

  func testResponseMetadataMatchesRust() throws {
    let corpus = try IndependentAdapterCaptures.load("response-metadata")
    let cases = try XCTUnwrap(corpus["cases"] as? [[String: Any]])
    var accepted = Set<String>()
    for row in cases {
      let raw = try XCTUnwrap(row["metadata"] as? [String: Any])
      let parsed = parseRoundFrames(raw)
      let expected = try XCTUnwrap(row["accepted"] as? Bool)
      let id = try XCTUnwrap(row["id"] as? String)
      XCTAssertEqual(parsed != nil, expected, id)
      if let parsed {
        accepted.insert(try XCTUnwrap(row["family"] as? String))
        XCTAssertEqual(parsed.count, raw["frameCount"] as? Int)
        XCTAssertEqual(parsed.identity.coarserFrameCounts, raw["coarserFrameCounts"] as? [Int])
        XCTAssertEqual(parsed.identity.repairFrameCount, raw["repairFrameCount"] as? Int)
      }
    }
    XCTAssertEqual(accepted, ["ordinary", "pq"])
  }

  func testSigningRoundIndexedCFrameChecksASCIIShapeAndDisposesOnce() {
    // A 12,800-byte round: 22 frames, cycles of 64 and 128, then 297 slots of repair tail.
    let metadata=parseRoundFrames(roundFrameEnvelope(frameCount:22,maxSide:117,canonicalBytes:12_800,
      coarserFrameCounts:[64,128],repairFrameCount:297))!.identity
    func check(
      _ index:Int, mutate:(inout VaultRoundFrameResult)->Void = {_ in},
      expect:IOSVaultFailure?=nil
    ) {
      let bytes=UnsafeMutablePointer<UInt8>.allocate(capacity:117*117)
      bytes.initialize(repeating:0x31,count:117*117)
      var native=VaultRoundFrameResult(status:0,modules:VaultMobileBuffer(data:bytes,len:117*117),
        index:UInt32(index),frame_count:22,side:117)
      mutate(&native)
      var frees=0
      let buffer=IOSSigningRoundFrameBuffer(native,free:{owned in
        frees+=1;XCTAssertEqual(owned.data,bytes);bytes.update(repeating:0,count:117*117);bytes.deallocate()
      })
      let result=buffer.copy(index:index, metadata:metadata)
      if let expect {XCTAssertEqual(result.failure,expect)}
      else {
        let frame=try! result.get()
        XCTAssertEqual(frame.typedData()?.data,Data(repeating:0x31,count:117*117))
        frame.close();XCTAssertNil(frame.string())
      }
      buffer.close();buffer.close();XCTAssertEqual(frees,1)
      XCTAssertEqual(buffer.copy(index:index, metadata:metadata).failure,.native)
    }
    for index in [0,11,21] {check(index)}
    check(22,expect:.native)
    check(22,mutate:{$0.frame_count=64})
    check(85,mutate:{$0.frame_count=64})
    check(86,mutate:{$0.frame_count=128})
    check(213,mutate:{$0.frame_count=128})
    check(214,mutate:{$0.frame_count=128},expect:.native)
    // The primary playback's repair tail comes last.
    check(214)
    check(510)
    check(511,expect:.native)
    check(0,mutate:{$0.index=1},expect:.native)
    check(0,mutate:{$0.frame_count=21},expect:.native)
    check(0,mutate:{$0.side=113},expect:.native)
    check(0,mutate:{$0.side=121},expect:.native)
    check(0,mutate:{$0.modules.len-=1},expect:.native)
    check(0,mutate:{$0.modules.data![0]=1},expect:.native)
    check(0,mutate:{$0.status=5},expect:.native)
    for (status,error):(UInt32,IOSVaultFailure) in [(5,.expired),(9,.storage),(11,.rustStatus(11)),(13,.rustStatus(13)),(20,.rustStatus(20)),(21,.rustStatus(21))] {
      var failure=VaultRoundFrameResult();failure.status=status
      let buffer=IOSSigningRoundFrameBuffer(failure,free:{XCTAssertNil($0.data);XCTAssertEqual($0.len,0)})
      XCTAssertEqual(buffer.copy(index:0, metadata:metadata).failure,error)
      buffer.close()
    }
  }

  /// The schedules Rust's metadata gives (fixtures/mobile/response-schedules.json).
  private func responseSchedules() throws -> [[String: Any]] {
    let url = try XCTUnwrap(Bundle(for: SharedSpendTests.self).url(
      forResource: "response-schedules", withExtension: "json"))
    let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    return try XCTUnwrap(root["cases"] as? [[String: Any]])
  }

  func testSigningRoundMetadataAcceptsExactlyTheRustByteLimit() throws {
    let url = try XCTUnwrap(Bundle(for: SharedSpendTests.self).url(
      forResource: "response-limits", withExtension: "json"))
    let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    let limits = try XCTUnwrap(root["platform"] as? [String: Int])
    let maximum = try XCTUnwrap(limits["maximumMetadataBytes"])
    var bytes = Array(try JSONSerialization.data(withJSONObject: roundFrameEnvelope()))
    XCTAssertLessThan(bytes.count, maximum)
    bytes += Array(repeating: 0x20, count: maximum - bytes.count)
    XCTAssertNotNil(bytes.withUnsafeBufferPointer { IOSSigningRoundMetadata(bytes: $0) })
    bytes.append(0x20)
    XCTAssertNil(bytes.withUnsafeBufferPointer { IOSSigningRoundMetadata(bytes: $0) })
  }

  func testSigningRoundSlotLookupsFollowTheScheduleRustSends() throws {
    let cases = try responseSchedules()
    XCTAssertFalse(cases.isEmpty)
    for shape in cases {
      let bytes = try XCTUnwrap(shape["canonicalBytes"] as? Int)
      var envelope = roundFrameEnvelope(
        frameCount: try XCTUnwrap(shape["frameCount"] as? Int), maxSide: 117, canonicalBytes: bytes)
      envelope["coarserFrameCounts"] = shape["coarserFrameCounts"]
      envelope["repairFrameCount"] = shape["repairFrameCount"]
      let metadata = try XCTUnwrap(parseRoundFrames(envelope), "\(bytes) bytes").identity
      let starts = try XCTUnwrap(shape["starts"] as? [[Any]])
      let slots = try XCTUnwrap(shape["slotCount"] as? Int)
      for (part, start) in starts.enumerated() {
        let first = try XCTUnwrap(start[0] as? Int), count = try XCTUnwrap(start[1] as? Int)
        let primary = try XCTUnwrap(start[2] as? Bool)
        let end = part + 1 < starts.count ? try XCTUnwrap(starts[part + 1][0] as? Int) : slots
        for index in [first, end - 1] {
          XCTAssertEqual(metadata.countForSlot(index), count, "\(bytes) bytes, slot \(index)")
          XCTAssertEqual(metadata.isPrimarySlot(index), primary, "\(bytes) bytes, slot \(index)")
        }
      }
      XCTAssertNil(metadata.countForSlot(slots))
      XCTAssertNil(metadata.countForSlot(-1))
      // Flutter requests every slot of the schedule; the request parser admits each one.
      let request: [String: Any] = [
        "version": 1, "id": String(repeating: "a", count: 64),
        "displayId": String(repeating: "b", count: 64), "index": slots - 1,
      ]
      XCTAssertEqual(IOSSigningRoundRequest.frame(request)?.index, slots - 1, "\(bytes) bytes")
    }
  }

  func testSigningRoundScheduleOutsideTheTransportLimitsIsRefused() {
    // The three cycles use 72 of the 512 playback slots.
    var limit = roundFrameEnvelope(frameCount: 12, maxSide: 117, canonicalBytes: 4000)
    limit["coarserFrameCounts"] = [20, 40]
    limit["repairFrameCount"] = 440
    XCTAssertEqual(parseRoundFrames(limit)?.identity.repairFrameCount, 440)
    for (key, bad) in [
      ("coarserFrameCounts", [12] as Any), ("coarserFrameCounts", [40, 20]), ("coarserFrameCounts", [20, 129]),
      ("coarserFrameCounts", [20, 40, 80]), ("coarserFrameCounts", [20, "40"] as [Any]),
      // Cycles that leave no unique fragments, so no repair tail fits at all.
      ("coarserFrameCounts", [127, 128]),
      ("coarserFrameCounts", NSNull()), ("repairFrameCount", -1), ("repairFrameCount", 441),
      ("repairFrameCount", NSNull()), ("repairFrameCount", 1.5),
    ] {
      var value = limit
      value[key] = bad
      XCTAssertNil(parseRoundFrames(value), "\(key): \(bad)")
    }
    // Only a pair has the tighter first-cycle limit. Large responses use one cycle.
    func cycles(_ coarser: [Int]) -> IOSSigningRoundMetadata? {
      parseRoundFrames(roundFrameEnvelope(frameCount: 40, maxSide: 117, canonicalBytes: 24_000,
        coarserFrameCounts: coarser, repairFrameCount: 0))
    }
    XCTAssertNotNil(cycles([120]))
    XCTAssertNotNil(cycles([64, 128]))
    XCTAssertNil(cycles([65, 128]))
    XCTAssertNil(cycles([100, 117]))
    XCTAssertNil(cycles([100, 128]))
  }

  func testSigningRoundRepairFramesAreBoundedByThePrimarySide() {
    let metadata = parseRoundFrames(roundFrameEnvelope(frameCount: 14, maxSide: 101, canonicalBytes: 7_890,
      coarserFrameCounts: [40, 79], repairFrameCount: 378))!.identity
    func copy(_ index: Int, count: Int, side: Int) -> IOSVaultFailure? {
      let length = side * side
      let bytes = UnsafeMutablePointer<UInt8>.allocate(capacity: length)
      bytes.initialize(repeating: 0x30, count: length)
      let native = VaultRoundFrameResult(status: 0, modules: VaultMobileBuffer(data: bytes, len: length), index: UInt32(index), frame_count: UInt32(count), side: UInt32(side))
      let buffer = IOSSigningRoundFrameBuffer(native, free: { owned in
        XCTAssertEqual(owned.data, bytes)
        bytes.deallocate()
      })
      defer { buffer.close() }
      let result = buffer.copy(index: index, metadata: metadata)
      if case .success(let frame) = result { frame.close(); return nil }
      return result.failure
    }
    for index in [0, 133, 150, 510] {
      XCTAssertNil(copy(index, count: 14, side: 101), "slot \(index)")
      XCTAssertEqual(copy(index, count: 14, side: 105), .native, "slot \(index)")
    }
    XCTAssertNil(copy(14, count: 40, side: 117))
    XCTAssertNil(copy(54, count: 79, side: 117))
    XCTAssertEqual(copy(511, count: 14, side: 101), .native)
  }

  func testIndependentReviewRequiresExactCountLocalOrderAndContext() {
    let exact = votingRoundProjection()
    XCTAssertEqual(exact.count, 11)
    XCTAssertNotNil(parseVotingRound(exact))
    for bad: Any in [0, 1, 41, true, 1.5, "2", NSNull()] {
      var value = exact; value["member_count"] = bad; XCTAssertNil(parseVotingRound(value))
    }
    for key in exact.keys {
      var value = exact; value.removeValue(forKey: key); XCTAssertNil(parseVotingRound(value), key)
    }
    for key in ["manifest_digest", "round_index", "roundCount", "first_ordinal", "end_ordinal",
                "expected_prefix_digest", "projected_prefix_digest", "final_round"] {
      var value = exact; value[key] = NSNull(); XCTAssertNil(parseVotingRound(value), key)
    }
    var swapped = exact
    var content = swapped["content"] as! [String: Any]
    content["members"] = Array((content["members"] as! [[String: Any]]).reversed())
    swapped["content"] = content
    XCTAssertNil(parseVotingRound(swapped))
    var wrongAccount = exact; wrongAccount["account_commitment"] = String(repeating: "34", count: 32)
    XCTAssertNil(parseVotingRound(wrongAccount))
    var wrongNetwork = exact; wrongNetwork["network"] = IOSVaultNetwork.selected == .mainnet ? "testnet" : "mainnet"
    XCTAssertNil(parseVotingRound(wrongNetwork))
  }

  func testSigningRoundReviewEnforcesTheRustMemberLimit() {
    func projection(memberCount: Int) -> [String: Any] {
      var value = votingRoundProjection()
      var content = value["content"] as! [String: Any]
      let template = (content["members"] as! [[String: Any]])[0]
      content["members"] = (0..<memberCount).map { ordinal in
        var member = template
        member["ordinal"] = ordinal
        return member
      }
      content["raw_amount_zat"] = 19_000_000 * memberCount
      content["delegated_amount_zat"] = IOSSigningRoundLimits.votingUnitZat * memberCount
      content["ballot_count"] = memberCount
      value["member_count"] = memberCount
      value["content"] = content
      return value
    }

    XCTAssertNotNil(parseVotingRound(projection(memberCount: IOSSigningRoundLimits.maximumMembers)))
    XCTAssertNil(parseVotingRound(projection(memberCount: IOSSigningRoundLimits.maximumMembers + 1)))
  }

  func testSigningRoundFinalProgressBelongsToStoppedStage() {
    onMain {
      var events: [[String: Any]] = []
      let id = String(repeating: "a", count: 64)
      let gate = IOSVaultStorageGate()
      let owner = try! gate.reserveOwner()
      let coordinator = IOSSigningRoundCoordinator(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, retireRoot: { _ in },
        foreground: { true },
        acknowledge: { _, _ in }, review: { _, _, _, _ in },
        finish: { _, _, _, _, _, admit, _ in admit(); }, redisplay: { _, _, _, _, _ in },
        frame: { _, _, _, _, _, _, done in done(.failure(.unavailable)) },
        cancelIntake: { _ in 0 }, concealRequest: { _ in 0 }, terminalCancel: { _ in 0 },
        clearCamera: { _ in }, makeAlias: { String(repeating: "1", count: 64) },
        event: { events.append($0) }
      )
      let adopted = try! coordinator.adopt(
        id: id, begin: roundScan(10), storageOwner: owner
      ).get()
      let handle = adopted.handle
      XCTAssertNotNil(coordinator.acceptFrame(roundScan(10, state: 1, unique: 2, expected: 3), handle: handle))
      XCTAssertNotNil(coordinator.acceptFrame(roundScan(10, state: 3, unique: 4, expected: 3), handle: handle))
      XCTAssertNil(coordinator.readyProgress(id: id, handle: handle))
      XCTAssertTrue(coordinator.cameraStopped(handle: handle, result: roundHidden(11), completeCamera: { true }))
      XCTAssertEqual(events.last?["phase"] as? String, "scanReady")
      XCTAssertEqual(events.last?["result"] as? [String: String], ["handle": handle])
      XCTAssertEqual(coordinator.readyProgress(id: id, handle: handle), .init(unique: 4, expected: 3))
      XCTAssertNil(coordinator.readyProgress(id: handle, handle: handle))
      XCTAssertNil(coordinator.readyProgress(id: id, handle: id))
    }
  }

  func testSigningRoundProgressAcceptsIndependentNativeBounds() {
    onMain {
      func accepted(unique: UInt32, expected: UInt32) -> Bool {
        let id = String(repeating: "a", count: 64)
        let gate = IOSVaultStorageGate()
        let owner = try! gate.reserveOwner()
        let coordinator = IOSSigningRoundCoordinator(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, retireRoot: { _ in },
          foreground: { true },
          acknowledge: { _, _ in }, review: { _, _, _, _ in },
          finish: { _, _, _, _, _, admit, _ in admit(); }, redisplay: { _, _, _, _, _ in },
          frame: { _, _, _, _, _, _, done in done(.failure(.unavailable)) },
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
      XCTAssertTrue(accepted(unique: 512, expected: 256))
      XCTAssertFalse(accepted(unique: 512, expected: 257))
    }
  }

  func testSigningRoundUnifiedAdoptionUsesIndependentProgressBounds() {
    onMain {
      func accepted(unique: UInt32, expected: UInt32) -> Bool {
        let gate = IOSVaultStorageGate()
        let coordinator = IOSSigningRoundCoordinator(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, retireRoot: { _ in },
          now: { 100 }, foreground: { true },
          acknowledge: { _, _ in }, review: { _, _, _, _ in },
          finish: { _, _, _, _, _, admit, _ in admit(); }, redisplay: { _, _, _, _, _ in },
          frame: { _, _, _, _, _, _, done in done(.failure(.unavailable)) },
          cancelIntake: { _ in 0 }, concealRequest: { _ in 0 }, terminalCancel: { _ in 0 },
          clearCamera: { _ in }, makeAlias: { String(repeating: "1", count: 64) },
          event: { _ in }
        )
        let root = try! gate.reserveOwner()
        _ = IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }.bind(VAULT_WORK_UNIFIED_SCAN, root: root, protect: {}, retire: { _ in })
        let result = coordinator.adoptUnified(id: String(repeating: "a", count: 64), result: roundScan(10, state: 1, unique: unique, expected: expected), storageOwner: root, selectedHandle: String(repeating: "1", count: 64), stopped: nil, registerCamera: { _ in true }, cameraStoppedNative: { _ in self.roundHidden(11) })
        if case .success(let adoption) = result {
          XCTAssertEqual(adoption.session["signingRound"] as? Bool, true)
          XCTAssertEqual(adoption.session["replacementCandidate"] as? Bool, false)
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
      XCTAssertTrue(accepted(unique: 512, expected: 256))
      XCTAssertFalse(accepted(unique: 512, expected: 257))
    }
  }

  func testSigningRoundReviewAcceptsVotingPerBundleFloorAndPublicIdentity() {
    var value = votingRoundProjection()
    var geometry = value["projected_response_geometry"] as! [String: Any]
    geometry["canonical_bytes"] = IOSSigningRoundLimits.ordinaryResponseBytes
    geometry["fragment_count"] = IOSSigningRoundLimits.ordinaryResponseFrames
    value["projected_response_geometry"] = geometry
    let parsed = parseVotingRound(value)
    XCTAssertEqual(parsed?.review["purpose"] as? String, "voting_delegation")
    let content = parsed?.review["content"] as? [String: Any]
    XCTAssertEqual(content?["raw_amount_zat"] as? Int, 38_000_000)
    XCTAssertEqual(content?["delegated_amount_zat"] as? Int, 25_000_000)
    XCTAssertEqual(content?["ballot_count"] as? Int, 2)
    XCTAssertEqual((content?["hotkey_receiver"] as? String)?.count, 86)
  }

  func testVotingMemberRequiresIntegerSchemaOne() throws {
    var value = votingRoundProjection()
    mutateVotingMember(&value, index: 1) { $0["schema_version"] = "memberSchema" }
    // JSONSerialization can print 1.0 as 1. Preserve the exact wire token.
    let template = String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
    func accepts(_ token: String) -> Bool {
      let json = template.replacingOccurrences(of: #""memberSchema""#, with: token)
      return Data(json.utf8).withUnsafeBytes {
        IOSSigningRoundReview(bytes: $0.bindMemory(to: UInt8.self),
                              binding: [UInt8](repeating: 0x12, count: 32)) != nil
      }
    }
    XCTAssertTrue(accepts("1"))
    for token in ["0", "2", "3", "1.0", "2.0", #""1""#, "true", "null"] {
      XCTAssertFalse(accepts(token), token)
    }
  }

  func testSigningRoundVotingReviewRequiresExactRootContentAndMemberKeys() {
    var extraRoot = votingRoundProjection(); extraRoot["private_context"] = []
    XCTAssertNil(parseVotingRound(extraRoot))
    var missingRoot = votingRoundProjection(); missingRoot.removeValue(forKey: "request_digest")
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

  func testSigningRoundVotingReviewLeavesArithmeticToRustAndRejectsJSONTypeDrift() {
    var wrongAggregate = votingRoundProjection()
    var content = wrongAggregate["content"] as! [String: Any]
    content["delegated_amount_zat"] = 37_500_000
    wrongAggregate["content"] = content
    XCTAssertNotNil(parseVotingRound(wrongAggregate))

    var overflow = votingRoundProjection()
    content = overflow["content"] as! [String: Any]
    content["raw_amount_zat"] = NSNumber(value: Int64.max)
    overflow["content"] = content
    XCTAssertNil(parseVotingRound(overflow))

    let memberMutations: [(String, (inout [String: Any]) -> Void)] = [
      ("boolean ballot", { $0["ballot_count"] = true }),
      ("string snapshot", { $0["snapshot_height"] = "3500000" }),
      ("negative amount", { $0["raw_amount_zat"] = -1 }),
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
    geometry["canonical_bytes"] = IOSSigningRoundLimits.ordinaryResponseBytes + 1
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
    XCTAssertEqual(data.count, 9518)
    XCTAssertEqual(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
                   "12672e25dc8596d27b8f31ca7b903485ba744462dc84975c8c8eb33528548aca")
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

  func testRoundMembersRequireVerifiedShieldedAddressSource() {
    func parse(_ source: Any?, remove: Bool = false, pool: String = "ironwood") -> IOSSigningRoundReview? {
      let fixture = currentPaymentFixture()
      var value = fixture.review
      var content = value["content"] as! [String: Any]
      var members = content["members"] as! [[String: Any]]
      var member = members[0]["review"] as! [String: Any]
      var inputs = member["inputs"] as! [[String: Any]]
      inputs[0]["pool"] = pool
      if remove { inputs[0].removeValue(forKey: "address_source") }
      else { inputs[0]["address_source"] = source }
      member["inputs"] = inputs; members[0]["review"] = member; content["members"] = members; value["content"] = content
      return parseRequestReview(value, binding: fixture.binding)
    }
    for source in ["standard", "one_time", "refund"] { XCTAssertNotNil(parse(source)) }
    XCTAssertNil(parse(nil, remove: true))
    XCTAssertNotNil(parse("one_time", pool: "orchard"))
    for bad: Any in [NSNull(), "unknown", "oneTime", 0, true] { XCTAssertNil(parse(bad)) }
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
    XCTAssertNil(parse(nil, false)); XCTAssertNil(parse(false, nil))
    for bad: Any in [NSNull(), 0, 1, "false"] {
      XCTAssertNil(parse(bad, false)); XCTAssertNil(parse(false, bad))
    }
  }

  func testPaymentRoundRequiresTypedTerminalEnvelopeAndCandidateFlagsWithoutCandidateInference() {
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
    XCTAssertNil(parse(nil, false, terminal: false))
    XCTAssertNil(parse(false, nil, terminal: false))
    XCTAssertNil(parse(false, false, terminal: nil))
    for bad: Any in [NSNull(), 0, 1, 1.0, "false", [false]] {
      XCTAssertNil(parse(bad, false, terminal: false))
      XCTAssertNil(parse(false, bad, terminal: false))
      XCTAssertNil(parse(false, false, terminal: bad))
    }
  }

  func testPaymentRoundOpaqueZeroCountsExistOnlyInsideRawReview() {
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
    // Sapling-funded upstream padding can appear in all three shielded pools.
    XCTAssertNotNil(parse([["pool": "sapling", "count": 2], ["pool": "orchard", "count": 1], ["pool": "ironwood", "count": 1]]))
    XCTAssertNil(parse([["pool": "sapling", "count": 1], ["pool": "orchard", "count": 1], ["pool": "ironwood", "count": 1], ["pool": "ironwood", "count": 1]]))
    XCTAssertNil(parse(nil))
    XCTAssertNil(parse([["pool": "orchard", "count": true]]))
    // producer_row_08_payment_opaque_outputs owns pool/order/count semantics.
    XCTAssertNotNil(parse([["pool": "orchard", "count": 1], ["pool": "orchard", "count": 1]]))
    XCTAssertNotNil(parse([["pool": "ironwood", "count": 0], ["pool": "orchard", "count": 1]]))
    XCTAssertNil(parse(Array(repeating: ["pool": "orchard", "count": 1], count: 3)))
    var review = fixture.review
    var content = review["content"] as! [String: Any]
    content["opaque_zero_outputs"] = [] as [Any]
    review["content"] = content
    XCTAssertNil(parseRequestReview(review, binding: fixture.binding))
    content.removeValue(forKey: "opaque_zero_outputs")
    var members = content["members"] as! [[String: Any]]
    members[0]["opaque_zero_outputs"] = [] as [Any]
    content["members"] = members
    review["content"] = content
    XCTAssertNil(parseRequestReview(review, binding: fixture.binding))
  }

  func testPqReviewRequiresEveryContentKeyAndRejectsExtraKeys() throws {
    for family in try PqReviewAdapterContract.load() {
      let valid = try XCTUnwrap(family.cases.first { $0["id"] as? String == "valid" })
      var review = try XCTUnwrap(valid["review"] as? [String: Any])
      var content = try XCTUnwrap(review["content"] as? [String: Any])
      XCTAssertEqual(content.count, 14, family.name)
      // Exercise the content guard even when the selected network differs from the capture.
      // The original network is tested separately in testActualPqAdapterMutations.
      review["network"] = IOSVaultNetwork.selected.label
      content["network"] = IOSVaultNetwork.selected.label
      func parse(_ fields: [String: Any]) -> IOSSigningRoundReview? {
        var copy = review
        copy["content"] = fields
        return parseRequestReview(copy, binding: family.binding)
      }
      _ = try XCTUnwrap(parse(content), family.name)
      for (key, value) in content {
        var changed = content
        changed.removeValue(forKey: key)
        XCTAssertNil(parse(changed), "\(family.name) missing \(key)")
        changed["unexpected_\(key)"] = value
        XCTAssertNil(parse(changed), "\(family.name) renamed \(key)")
        changed[key] = value
        XCTAssertNil(parse(changed), "\(family.name) extra \(key)")
      }
    }
  }

  func testRustPqReviewsHaveOneClosedRoundAndUseTheBoundTotalForPIN() throws {
    for family in try PqReviewAdapterContract.load() {
      let valid = try XCTUnwrap(family.cases.first { $0["id"] as? String == "valid" })
      let review = try XCTUnwrap(valid["review"] as? [String: Any])
      let content = try XCTUnwrap(review["content"] as? [String: Any])
      func changed(_ key: String, _ value: Any) -> IOSSigningRoundReview? {
        var copy = review
        copy[key] = value
        return parseRequestReview(copy, binding: family.binding)
      }
      XCTAssertNil(changed("purpose", "payment"))
      XCTAssertNil(changed("review_binding", String(repeating: "00", count: 32)))
      XCTAssertNil(changed("member_count", 2))
      for key in ["manifest_digest", "round_index", "roundCount", "first_ordinal", "end_ordinal",
                  "expected_prefix_digest", "projected_prefix_digest", "final_round"] {
        XCTAssertNil(changed(key, NSNull()), key)
      }
      for (key, value) in [
        ("action", nil), ("members", [Any]()), ("fee_zat", true),
        ("total_leaving_zat", 2_100_000_000_000_001),
      ] as [(String, Any?)] {
        var copy = content
        copy[key] = value
        XCTAssertNil(changed("content", copy), key)
      }
      let parsed = parseRequestReview(review, binding: family.binding)
      if review["network"] as? String != IOSVaultNetwork.selected.label {
        XCTAssertNil(parsed, "Current capture retains its real producer network")
        continue
      }
      let accepted = try XCTUnwrap(parsed)
      XCTAssertEqual(accepted.memberCount, 1)
      XCTAssertNotNil(accepted.pinSigningDetail)
    }
  }

  func testAQuantumStorageKeyTheSeedDoesNotOwnEndsTheRoundWithItsCause() {
    onMain {
      let id = String(repeating: "a", count: 64)
      let aliases = ["1", "2", "3"].map { String(repeating: $0, count: 64) }
      var nextAlias = 0
      var acknowledgement: ((VaultRoundHiddenAcknowledgeResult) -> Void)?
      var finishCompletion: ((IOSSigningRoundFinishOutcome) -> Void)?
      var events: [[String: Any]] = []
      let gate = IOSVaultStorageGate()
      let owner = try! gate.reserveOwner()
      let held = roundReview(operationId: String(repeating: "ab", count: 32))
      let coordinator = IOSSigningRoundCoordinator(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, retireRoot: { _ in },
        now: { 100 }, foreground: { true }, acknowledge: { _, completion in acknowledgement = completion },
        review: { _, _, _, completion in completion(.success(held)) },
        finish: { _, _, _, _, _, admit, completion in admit(); finishCompletion = completion },
        redisplay: { _, _, _, _, completion in completion(.failure(.unavailable)) },
        frame: { _, _, _, _, _, _, done in done(.failure(.unavailable)) }, cancelIntake: { _ in 0 },
        concealRequest: { _ in 0 }, terminalCancel: { _ in 0 }, clearCamera: { _ in },
        makeAlias: { defer { nextAlias += 1 }; return aliases[nextAlias] }, event: { events.append($0) }
      )
      let scan = try! coordinator.adopt(id: id, begin: roundScan(30), storageOwner: owner).get()
      _ = coordinator.acceptFrame(roundScan(30, state: 3, unique: 1, expected: 1), handle: scan.handle)
      XCTAssertTrue(coordinator.cameraStopped(
        handle: scan.handle, result: roundHidden(31), completeCamera: { true }))
      var reviewed: [String: Any]?
      coordinator.acknowledgeHidden(id: id, handle: scan.handle) { reviewed = try? $0.get() }
      acknowledgement?(roundReviewed(32))
      var failure: IOSVaultFailure?
      coordinator.finish(id: id, reviewId: reviewed!["reviewId"] as! String,
        binding: reviewed!["binding"] as! String) { failure = $0.failure }
      finishCompletion?(.failure(IOSVaultFailure.ownerFailure(33)!))
      XCTAssertEqual(failure, .rustStatus(33))
      XCTAssertEqual(
        (events.last?["result"] as? [String: Any])?["nativeStatus"] as? UInt32, 33)
      XCTAssertNil((events.last?["result"] as? [String: Any])?["code"])
      XCTAssertFalse(events.contains { $0["phase"] as? String == "response" })
    }
  }

  func testSigningRoundHiddenAcknowledgementPreservesNetworkCauseAndCleanup() {
    onMain {
      for (status, expected, malformed): (UInt32, IOSVaultFailure, Bool) in [
        (5, .expired, false), (11, .rustStatus(11), false),
        (21, .rustStatus(21), false), (21, .native, true),
        (26, .rustStatus(26), false), (26, .native, true),
        (27, .rustStatus(27), false), (27, .native, true),
        (28, .rustStatus(28), false), (28, .native, true),
        (29, .rustStatus(29), false), (29, .native, true),
        (31, .rustStatus(31), false), (31, .native, true),
        (32, .native, false), (32, .native, true),
        (30, .rustStatus(30), false), (30, .native, true),
        (3, .rustStatus(3), false), (9, .storage, false), (99, .native, false)
      ] {
        let id = String(repeating: "a", count: 64)
        let gate = IOSVaultStorageGate()
        let owner = try! gate.reserveOwner()
        var cancelled = 0
        var completions = 0
        var observed: IOSVaultFailure?
        var events: [[String: Any]] = []
        let coordinator = IOSSigningRoundCoordinator(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, retireRoot: { _ in },
          foreground: { true },
          acknowledge: { _, done in
            var result = VaultRoundHiddenAcknowledgeResult(); result.status = status
            if malformed { result.review = self.token(12) }
            done(result)
          },
          review: { _, _, _, done in XCTFail("Failed intake must not review"); done(.failure(.native)) },
          finish: { _, _, _, _, _, admit, done in admit(); XCTFail("Failed intake must not authenticate/sign"); done(.failure(.native)) },
          redisplay: { _, _, _, _, done in XCTFail("Failed intake must not redisplay"); done(.failure(.native)) },
          frame: { _, _, _, _, _, _, done in XCTFail("Failed intake must not display"); done(.failure(.native)) },
          cancelIntake: { _ in cancelled += 1; return 0 }, concealRequest: { _ in XCTFail("No review token"); return 0 },
          terminalCancel: { _ in XCTFail("No signed terminal token"); return 0 }, clearCamera: { _ in },
          makeAlias: { String(repeating: "b", count: 64) }, event: { events.append($0) }
        )
        let adopted = try! coordinator.adopt(id: id, begin: self.roundScan(10), storageOwner: owner).get()
        _ = coordinator.acceptFrame(self.roundScan(10, state: 3, unique: 1, expected: 1), handle: adopted.handle)
        XCTAssertTrue(coordinator.cameraStopped(handle: adopted.handle, result: self.roundHidden(11), completeCamera: { true }))
        let wipes = observedWipes {
          coordinator.acknowledgeHidden(id: id, handle: adopted.handle) { result in
            completions += 1; observed = result.failure
          }
        }
        XCTAssertTrue(wipes.contains(MemoryLayout<VaultRoundHiddenAcknowledgeResult>.size))
        XCTAssertEqual(observed, expected, "Native status \(status)")
        XCTAssertEqual(completions, 1); XCTAssertEqual(cancelled, 1)
        XCTAssertFalse(coordinator.hasOwner)
        XCTAssertEqual(coordinator.hasCleanupFault, expected == .storage)
        XCTAssertFalse(owner.isCurrent)
        let payload = events.last?["result"] as? [String: Any]
        if let nativeStatus = expected.nativeStatus {
          XCTAssertEqual(payload?["nativeStatus"] as? UInt32, nativeStatus)
          XCTAssertNil(payload?["code"])
        } else {
          let code = expected.channelCode.replacingOccurrences(of: "vault_", with: "")
          XCTAssertEqual(payload?["code"] as? String, code)
          XCTAssertNil(payload?["nativeStatus"])
        }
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

  func testTransientInactivityPausesOnlyUnifiedAndMultiFrameSigningCapture() {
    XCTAssertTrue(IOSCameraPurpose.unified.pausesOnTransientInactivity)
    XCTAssertTrue(IOSCameraPurpose.requestReview.pausesOnTransientInactivity)
    XCTAssertFalse(IOSCameraPurpose.receiveAddress.pausesOnTransientInactivity)
  }

  func testTransientInactivityRetainsTheExactMultiFrameScanner() {
    onMain {
      let id = String(repeating: "a", count: 64)
      var clock: TimeInterval = 100
      var foreground = true
      var awake = false
      let idle = IOSIdlePreferenceController(read: { awake }, write: { awake = $0 })
      let wake = IOSRequestKeepAwakeController(idle: idle)
      let gate = IOSVaultStorageGate()
      let owner = try! gate.reserveOwner()
      let coordinator = IOSSigningRoundCoordinator(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, retireRoot: { _ in },
        now: { clock }, foreground: { foreground },
        acknowledge: { _, _ in XCTFail("no hidden acknowledgement") },
        review: { _, _, _, _ in XCTFail("no review") },
        finish: { _, _, _, _, _, admit, _ in admit(); XCTFail("no approval") },
        redisplay: { _, _, _, _, _ in XCTFail("no response") },
        frame: { _, _, _, _, _, _, done in done(.failure(.unavailable)) }, cancelIntake: { _ in 0 }, concealRequest: { _ in 0 }, terminalCancel: { _ in 0 },
        clearCamera: { _ in },
        makeAlias: { String(repeating: "1", count: 64) },
        endKeepAwake: { _ = wake.end(id: $0) },
        event: { _ in }
      )
      let stage = try! coordinator.adopt(id: id, begin: roundScan(10), storageOwner: owner).get()
      XCTAssertTrue(coordinator.activateKeepAwake(id: id, begin: wake.begin(id:)))
      // Transient inactivity: the bridge revokes keep-awake, intake stops, the stage stays.
      foreground = false
      XCTAssertTrue(wake.revokeAll()); XCTAssertFalse(awake)
      XCTAssertFalse(coordinator.allowsCamera(stage.handle))
      XCTAssertTrue(coordinator.canPauseCamera(stage.handle))
      coordinator.restoreKeepAwake(begin: wake.begin(id:))
      XCTAssertFalse(awake, "No grant returns while still inactive")
      foreground = true
      coordinator.restoreKeepAwake(begin: wake.begin(id:))
      XCTAssertTrue(awake, "Return restores the exact scanner grant")
      XCTAssertTrue(coordinator.allowsCamera(stage.handle))
      XCTAssertTrue(coordinator.hasOwner)
      XCTAssertFalse(coordinator.canPauseCamera(String(repeating: "2", count: 64)))
      clock += 43
      XCTAssertTrue(coordinator.canPauseCamera(stage.handle), "Elapsed display time does not revoke the exact scanner")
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
      var wrongRedisplayDigest = false
      var awake = false
      let idle = IOSIdlePreferenceController(read: { awake }, write: { awake = $0 })
      let wake = IOSRequestKeepAwakeController(idle: idle)
      let gate = IOSVaultStorageGate()
      let owner = try! gate.reserveOwner()
      let coordinator = IOSSigningRoundCoordinator(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, retireRoot: { _ in },
        foreground: { true },
        acknowledge: { _, completion in acknowledged += 1; acknowledgement = completion },
        review: { _, _, _, completion in
          completion(.success(self.roundReview(
            operationId: String(repeating: "ab", count: 32)
          )))
        },
        finish: { _, _, _, _, _, admit, completion in admit();
          completion(.success(self.roundReplay(12).response))
        },
        redisplay: { _, _, _, _, completion in
          var value = self.roundFrameEnvelope()
          if wrongRedisplayDigest { value["requestDigest"] = String(repeating: "cd", count: 32) }
          completion(.success(self.parseRoundFrames(value)!))
        },
        frame: { _, _, _, _, _, _, done in done(.failure(.unavailable)) }, cancelIntake: { _ in 0 }, concealRequest: { _ in 0 }, terminalCancel: { _ in 0 },
        clearCamera: { _ in },
        makeAlias: { defer { nextAlias += 1 }; return aliases[nextAlias] },
        endKeepAwake: { _ = wake.end(id: $0) },
        event: { _ in }
      )

      let first = try! coordinator.adopt(
        id: id, begin: roundScan(10), storageOwner: owner
      ).get()
      XCTAssertTrue(coordinator.activateKeepAwake(id: id, begin: wake.begin(id:)))
      XCTAssertTrue(awake)
      XCTAssertTrue(wake.revokeAll()); XCTAssertFalse(awake)
      coordinator.restoreKeepAwake(begin: wake.begin(id:))
      XCTAssertTrue(awake, "A surviving partial request scanner restores its exact grant")
      _ = coordinator.acceptFrame(
        roundScan(10, state: 3, unique: 1, expected: 1), handle: first.handle
      )
      XCTAssertTrue(coordinator.cameraStopped(
        handle: first.handle, result: roundHidden(11), completeCamera: { true }
      ))
      var reviewed: [String: Any]?
      coordinator.acknowledgeHidden(id: id, handle: first.handle) { reviewed = try? $0.get() }
      XCTAssertFalse(awake, "Rendered-hidden scanner releases wake before review preparation")
      coordinator.restoreKeepAwake(begin: wake.begin(id:))
      XCTAssertFalse(awake, "Review preparation cannot reacquire a scanner grant")
      acknowledgement?(roundReviewed(12))
      XCTAssertEqual(acknowledged, 1)
      XCTAssertEqual(reviewed?["outcome"] as? String, "reviewed")
      var signed: [String: Any]?
      coordinator.finish(
        id: id,
        reviewId: reviewed!["reviewId"] as! String,
        binding: reviewed!["binding"] as! String
      ) { signed = try? $0.get() }
      let predecessor = signed!["displayId"] as! String
      let second = try! coordinator.adopt(
        id: id, begin: roundScan(20, state: 4), storageOwner: owner
      ).get()
      XCTAssertTrue(second.replacementCandidate)
      var blocked: IOSVaultFailure?
      coordinator.frame(id: id, displayId: predecessor, index: 0) { blocked = $0.failure }
      XCTAssertEqual(blocked, .busy)
      blocked = nil
      coordinator.redisplayResponse(id: id) { blocked = $0.failure }
      XCTAssertEqual(blocked, .busy)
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
      wrongRedisplayDigest = true
      var redisplayFailure: IOSVaultFailure?
      coordinator.redisplayResponse(id: id) { redisplayFailure = $0.failure }
      XCTAssertEqual(redisplayFailure, .native)
    }
  }

  func testSigningRoundFinalReplacementAdoptsFreshOwner() {
    onMain {
      for _ in 0..<2 {
        let id = String(repeating: "a", count: 64)
        var alias = 0
        var acknowledgement: ((VaultRoundHiddenAcknowledgeResult) -> Void)?
        var reviewOperationId = String(repeating: "ab", count: 32)
        var deliverReview: (() -> Void)?
        var clock: TimeInterval = 100
        var protectedCalls = 0
        var acknowledgedTokens: [VaultNativeToken] = []
        var reviewedTokens: [VaultNativeToken] = []
        var cancelledRounds: [VaultNativeToken] = []
        func cancelReplacementRound(_ token: VaultNativeToken) -> UInt32 {
          cancelledRounds.append(token)
          return 0
        }
        let gate = IOSVaultStorageGate()
        let owner = try! gate.reserveOwner()
        let coordinator = IOSSigningRoundCoordinator(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, retireRoot: { _ in },
          now: { clock }, foreground: { true },
          acknowledge: { token, completion in acknowledgedTokens.append(token); acknowledgement = completion },
          review: { token, _, storage, completion in
            reviewedTokens.append(token)
            XCTAssertTrue(storage === owner)
            let review = self.roundReview(operationId: reviewOperationId)
            deliverReview = { completion(.success(review)) }
          },
          finish: { token, binding, _, storage, _, admit, completion in
            XCTAssertTrue(IOSSharedSpendBytes.sameToken(token, self.roundReviewed(12).review))
            XCTAssertEqual(IOSSharedSpendBytes.hex(binding), self.roundReview(
              operationId: String(repeating: "ab", count: 32)).bindingHex)
            XCTAssertTrue(storage === owner)
            protectedCalls += 1; admit();
            completion(.success(self.roundReplay(12).response))
          },
          redisplay: { response, _, storage, _, completion in
            XCTAssertTrue(IOSSharedSpendBytes.sameToken(response.display, self.roundReplay(12).response.display))
            XCTAssertTrue(IOSSharedSpendBytes.sameToken(response.acknowledgement, self.roundReplay(12).response.acknowledgement))
            XCTAssertTrue(storage === owner)
            completion(.success(self.roundFrames()))
          },
          frame: { _, _, _, _, _, _, done in XCTFail("A stale owner reached native frame work"); done(.failure(.unavailable)) },
          cancelIntake: { _ in XCTFail("A reviewed replacement must use terminal cleanup"); return 9 },
          concealRequest: { _ in XCTFail("Terminal cleanup must use the replacement token"); return 9 },
          terminalCancel: { cancelReplacementRound($0) },
          clearCamera: { _ in },
          makeAlias: {
            defer { alias += 1 }
            return String(format: "%064llx", UInt64(alias + 1))
          },
          event: { _ in }
        )

        let first = try! coordinator.adopt(
          id: id, begin: roundScan(10),
          storageOwner: owner
        ).get()
        _ = coordinator.acceptFrame(
          roundScan(10, state: 3, unique: 1, expected: 1),
          handle: first.handle
        )
        XCTAssertTrue(coordinator.cameraStopped(
          handle: first.handle,
          result: roundHidden(11),
          completeCamera: { true }
        ))
        var reviewed: [String: Any]?
        coordinator.acknowledgeHidden(id: id, handle: first.handle) {
          reviewed = try? $0.get()
        }
        acknowledgement?(roundReviewed(12))
        deliverReview?()
        deliverReview = nil
        var signed: [String: Any]?
        coordinator.finish(
          id: id,
          reviewId: reviewed!["reviewId"] as! String,
          binding: reviewed!["binding"] as! String
        ) { signed = try? $0.get() }
        XCTAssertEqual(try! coordinator.concealResponse(
          id: id, displayId: signed!["displayId"] as! String
        ).get()["status"] as? String, "hidden")

        let admitted = roundScan(20, state: 4)
        clock = 10_000
        let second = try! coordinator.adopt(
          id: id, begin: admitted,
          storageOwner: owner
        ).get()
        XCTAssertTrue(second.replacementCandidate)
        _ = coordinator.acceptFrame(
          roundScan(20, state: 3, unique: 1, expected: 1),
          handle: second.handle
        )
        XCTAssertTrue(coordinator.cameraStopped(
          handle: second.handle, result: roundHidden(21),
          completeCamera: { true }
        ))
        XCTAssertEqual((reviewed?["review"] as? [String: Any])?["operation_id"] as? String, reviewOperationId)
        reviewOperationId = String(repeating: "cd", count: 32)
        var replacement: [String: Any]?
        coordinator.acknowledgeHidden(id: id, handle: second.handle) {
          replacement = try? $0.get()
        }
        let wipes = observedWipes {
          acknowledgement?(roundReviewed(22, outcome: 3))
        }
        XCTAssertTrue(wipes.contains(MemoryLayout<VaultRoundHiddenAcknowledgeResult>.size))
        XCTAssertNil(replacement)
        deliverReview?()
        deliverReview = nil

        XCTAssertEqual(replacement?["outcome"] as? String, "replaced")
        XCTAssertNotEqual(replacement?["ownerId"] as? String, id)
        let fresh = replacement?["review"] as? [String: Any]
        XCTAssertEqual(fresh?["operation_id"] as? String, reviewOperationId)
        XCTAssertNotEqual(fresh?["operation_id"] as? String,
                          (reviewed?["review"] as? [String: Any])?["operation_id"] as? String)
        XCTAssertNil(fresh?["round_index"])
        XCTAssertEqual(acknowledgedTokens.count, 2)
        for (token, expected) in zip(acknowledgedTokens, [roundHidden(11).hidden, roundHidden(21).hidden]) {
          XCTAssertTrue(IOSSharedSpendBytes.sameToken(token, expected))
        }
        XCTAssertEqual(reviewedTokens.count, 2)
        for (token, expected) in zip(reviewedTokens, [roundReviewed(12).review, roundReviewed(22).review]) {
          XCTAssertTrue(IOSSharedSpendBytes.sameToken(token, expected))
        }
        let replacementId = replacement!["ownerId"] as! String
        var staleClose: [String: Any]?
        coordinator.terminate(id: id) { staleClose = try? $0.get() }
        XCTAssertEqual(staleClose?["id"] as? String, id)
        XCTAssertEqual(staleClose?["status"] as? String, "absent")
        XCTAssertTrue(cancelledRounds.isEmpty)
        XCTAssertTrue(owner.isCurrent)
        var staleFrame: IOSVaultFailure?
        coordinator.frame(id: id, displayId: signed!["displayId"] as! String, index: 0) {
          staleFrame = $0.failure
        }
        XCTAssertEqual(staleFrame, .native)
        XCTAssertEqual(protectedCalls, 1)
        var closed: [String: Any]?
        coordinator.terminate(id: replacementId) { closed = try? $0.get() }
        XCTAssertEqual(closed?["id"] as? String, replacementId)
        XCTAssertEqual(closed?["status"] as? String, "closed")
        XCTAssertEqual(cancelledRounds.count, 1)
        XCTAssertTrue(cancelledRounds.first.map {
          IOSSharedSpendBytes.sameToken($0, roundReviewed(22, outcome: 3).terminal_cancel)
        } == true)
        XCTAssertFalse(cancelledRounds.first.map {
          IOSSharedSpendBytes.sameToken($0, roundReviewed(12).terminal_cancel)
        } == true)
        XCTAssertFalse(coordinator.hasOwner)
        XCTAssertFalse(owner.isCurrent)
        XCTAssertFalse(coordinator.hasCleanupFault)
      }
    }
  }

  func testCoveredReviewAndResponseResumeUntilCaptureRevokesTheExactOwner() {
    onMain {
      let id = String(repeating: "a", count: 64)
      var foreground = true
      var finishes = 0
      var terminals = 0
      var events: [[String: Any]] = []
      var deliver: ((Result<IOSSharedSpendFrame, IOSVaultFailure>) -> Void)?
      let gate = IOSVaultStorageGate()
      let owner = try! gate.reserveOwner()
      let work = IOSTestPrivateWork()
      let coordinator = IOSSigningRoundCoordinator(
        workEffects: IOSPrivateWorkEffects { _ in work }, retireRoot: { _ in },
        now: { 100 }, foreground: { foreground },
        acknowledge: { _, done in done(self.roundReviewed(12)) },
        review: { _, _, _, done in
          done(.success(self.roundReview(operationId: String(repeating: "ab", count: 32))))
        },
        finish: { _, _, _, _, _, admit, done in
          finishes += 1; admit()
          foreground = false
          done(finishes == 1 ? .failure(.cancelled) : .success(self.roundReplay(30).response))
        },
        redisplay: { _, _, _, _, done in done(.success(self.roundFrames())) },
        frame: { _, _, _, _, _, _, done in deliver = done },
        cancelIntake: { _ in 0 }, concealRequest: { _ in 0 },
        terminalCancel: { _ in terminals += 1; return 0 },
        clearCamera: { _ in }, event: { events.append($0) })
      let stage = try! coordinator.adopt(id: id, begin: roundScan(10), storageOwner: owner).get()
      foreground = false
      coordinator.reportBackgroundDisplay()
      XCTAssertTrue(work.phases.isEmpty)
      XCTAssertNotNil(coordinator.acceptFrame(roundScan(10, state: 3, unique: 1, expected: 1), handle: stage.handle))
      XCTAssertTrue(coordinator.cameraStopped(handle: stage.handle, result: roundHidden(11), completeCamera: { true }))
      var review: [String: Any]?
      coordinator.acknowledgeHidden(id: id, handle: stage.handle) { review = try? $0.get() }
      guard let review else { return XCTFail("Lost the retained review") }
      coordinator.reportBackgroundDisplay()
      XCTAssertEqual(work.phases.values.first, .signingDisplay)
      let ticket = owner.privateWork!.ticket
      XCTAssertTrue(owner.privateWork!.phase(.retained))
      var response: [String: Any]?
      var failure: IOSVaultFailure?
      func finish() {
        coordinator.finish(id: id, reviewId: review["reviewId"] as! String, binding: review["binding"] as! String) {
          failure = $0.failure; response = try? $0.get()
        }
      }
      finish()
      XCTAssertEqual(failure, .inactive)
      XCTAssertEqual(finishes, 0)
      foreground = true
      finish()
      XCTAssertEqual(failure, .cancelled)
      XCTAssertTrue(coordinator.hasOwner)
      foreground = true
      finish()
      guard let display = response?["displayId"] as? String else { return XCTFail("Lost the response") }
      coordinator.reportBackgroundDisplay()
      XCTAssertEqual(work.phases[ticket], .signingDisplay)
      var frame: [String: Any]?
      func load() {
        coordinator.frame(id: id, displayId: display, index: 0) {
          failure = $0.failure; frame = try? $0.get()
        }
      }
      load()
      XCTAssertEqual(failure, .inactive)
      XCTAssertNil(deliver)
      foreground = true
      load()
      foreground = false
      let late = IOSSharedSpendFrame(size: 21, modules: [UInt8](repeating: 0x31, count: 441))
      deliver?(.success(late))
      XCTAssertEqual(failure, .inactive)
      XCTAssertNil(late.typedData())
      XCTAssertNil(frame)
      foreground = true
      load()
      deliver?(.success(IOSSharedSpendFrame(size: 21, modules: [UInt8](repeating: 0x31, count: 441))))
      XCTAssertEqual(frame?["displayId"] as? String, display)
      XCTAssertEqual(finishes, 2)
      XCTAssertEqual(terminals, 0)
      load()
      foreground = false
      coordinator.notifyPrivacyRevocation(cause: .capture)
      coordinator.interrupt()
      deliver?(.success(IOSSharedSpendFrame(size: 21, modules: [UInt8](repeating: 0x31, count: 441))))
      XCTAssertEqual(failure, .cancelled)
      XCTAssertNil(frame)
      foreground = true
      XCTAssertFalse(coordinator.hasOwner)
      XCTAssertEqual(terminals, 1)
      XCTAssertEqual((events.last?["result"] as? [String: String])?["cause"], "capture")
    }
  }

  func testSigningRoundFramesAreSerializedTypedAndFencedAfterConceal() {
    onMain {
      let id = String(repeating: "a", count: 64)
      let operationId = String(repeating: "ab", count: 32)
      var alias = 0
      var acknowledgement: ((VaultRoundHiddenAcknowledgeResult) -> Void)?
      var frameRequests = 0
      var requestedIndexes: [Int] = []
      var protectedFinishes = 0
      var frameCompletions: [
        (Result<IOSSharedSpendFrame, IOSVaultFailure>) -> Void
      ] = []
      let gate = IOSVaultStorageGate()
      let owner = try! gate.reserveOwner()
      let coordinator = IOSSigningRoundCoordinator(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, retireRoot: { _ in },
        now: { 100 }, foreground: { true },
        acknowledge: { _, completion in acknowledgement = completion },
        review: { _, _, _, completion in
          completion(.success(self.roundReview(operationId: operationId, fragmentCount: 32)))
        },
        finish: { _, _, _, _, _, admit, completion in protectedFinishes += 1; admit();
          completion(.success(self.roundReplay(30).response))
        },
        redisplay: { _, _, _, _, completion in
          completion(.success(self.roundFrames(frameCount: 32)))
        },
        frame: { pair, index, metadata, storageOwner, _, _, completion in
          XCTAssertTrue(IOSSharedSpendBytes.sameToken(pair.display, self.roundReplay(30).response.display))
          XCTAssertTrue(IOSSharedSpendBytes.sameToken(pair.acknowledgement, self.roundReplay(30).response.acknowledgement))
          XCTAssertEqual(metadata.frameCount, 32)
          XCTAssertTrue(storageOwner === owner)
          frameRequests += 1
          requestedIndexes.append(index)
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
      var firstReplies = 0
      coordinator.frame(id: id, displayId: firstDisplay, index: 31) { firstReplies += 1; firstReply = $0 }
      var overlappingFailure: IOSVaultFailure?
      coordinator.frame(id: id, displayId: firstDisplay, index: 31) {
        overlappingFailure = $0.failure
      }
      XCTAssertEqual(frameRequests, 1)
      XCTAssertEqual(overlappingFailure, .native)

      let firstFrame = IOSSharedSpendFrame(size: 21, modules: [UInt8](repeating: 0x31, count: 441))
      let firstCompletion = frameCompletions.removeFirst()
      firstCompletion(.success(firstFrame))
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

      // A broken duplicate for the completed request must not settle a newer load.
      var secondReply: Result<[String: Any], IOSVaultFailure>?
      coordinator.frame(id: id, displayId: firstDisplay, index: 30) { secondReply = $0 }
      XCTAssertEqual(frameRequests, 2)
      let duplicate = IOSSharedSpendFrame(size: 21, modules: [UInt8](repeating: 0x30, count: 441))
      firstCompletion(.success(duplicate))
      XCTAssertNil(duplicate.string())
      XCTAssertNil(duplicate.typedData())
      XCTAssertEqual(firstReplies, 1)
      XCTAssertEqual(protectedFinishes, 1)
      XCTAssertNil(secondReply)
      var duplicateOverlapFailure: IOSVaultFailure?
      coordinator.frame(id: id, displayId: firstDisplay, index: 29) { duplicateOverlapFailure = $0.failure }
      XCTAssertEqual(duplicateOverlapFailure, .native)
      XCTAssertEqual(frameRequests, 2)
      let secondFrame = IOSSharedSpendFrame(size: 21, modules: [UInt8](repeating: 0x31, count: 441))
      frameCompletions.removeFirst()(.success(secondFrame))
      let secondValue = try! secondReply!.get()
      XCTAssertEqual(secondValue["id"] as? String, id)
      XCTAssertEqual(secondValue["displayId"] as? String, firstDisplay)
      XCTAssertEqual(secondValue["index"] as? Int, 30)
      XCTAssertEqual(secondValue["count"] as? Int, 32)
      XCTAssertNil(secondFrame.string())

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
      XCTAssertEqual(frameRequests, 3)
      XCTAssertEqual(
        try! coordinator.concealResponse(id: id, displayId: secondDisplay).get()["status"] as? String,
        "hidden"
      )
      XCTAssertTrue(coordinator.hasPrivatePresentation)
      let staleFrame = IOSSharedSpendFrame(size: 21, modules: [UInt8](repeating: 0x30, count: 441))
      frameCompletions.removeFirst()(.success(staleFrame))
      XCTAssertEqual(staleFailure, .cancelled)
      XCTAssertNil(staleFrame.string())
      XCTAssertFalse(coordinator.hasPrivatePresentation)
      XCTAssertEqual(requestedIndexes, [31, 30, 31])
      XCTAssertEqual(protectedFinishes, 1)
    }
  }

  func testSigningRoundCancelledFinalCandidateRestoresRetainedPredecessor() {
    onMain {
      let id = String(repeating: "a", count: 64)
      let operationId = String(repeating: "ab", count: 32)
      var clock: TimeInterval = 100
      var alias = 0
      var acknowledgement: ((VaultRoundHiddenAcknowledgeResult) -> Void)?
      var terminalCount = 0
      let gate = IOSVaultStorageGate()
      let owner = try! gate.reserveOwner()
      let coordinator = IOSSigningRoundCoordinator(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, retireRoot: { _ in },
        now: { clock }, foreground: { true },
        acknowledge: { _, completion in acknowledgement = completion },
        review: { _, _, _, completion in
          completion(.success(self.roundReview(
            operationId: operationId
          )))
        },
        finish: { _, _, _, _, _, admit, completion in admit();
          completion(.success(self.roundReplay(30).response))
        },
        redisplay: { _, _, _, _, completion in
          completion(.success(self.roundFrames()))
        },
        frame: { _, _, _, _, _, _, done in done(.failure(.unavailable)) }, cancelIntake: { _ in 0 }, concealRequest: { _ in 0 },
        terminalCancel: { _ in terminalCount += 1; return 0 },
        clearCamera: { _ in },
        makeAlias: {
          defer { alias += 1 }
          return String(format: "%064llx", UInt64(alias + 1))
        },
        event: { _ in }
      )

      let first = try! coordinator.adopt(
        id: id, begin: roundScan(30), storageOwner: owner
      ).get()
      _ = coordinator.acceptFrame(
        roundScan(30, state: 3, unique: 1, expected: 1),
        handle: first.handle
      )
      XCTAssertTrue(coordinator.cameraStopped(
        handle: first.handle, result: roundHidden(31),
        completeCamera: { true }
      ))
      var reviewed: [String: Any]?
      coordinator.acknowledgeHidden(id: id, handle: first.handle) {
        reviewed = try? $0.get()
      }
      acknowledgement?(roundReviewed(32))
      var response: [String: Any]?
      coordinator.finish(
        id: id,
        reviewId: reviewed!["reviewId"] as! String,
        binding: reviewed!["binding"] as! String
      ) { response = try? $0.get() }
      XCTAssertEqual(try! coordinator.concealResponse(
        id: id, displayId: response!["displayId"] as! String
      ).get()["status"] as? String, "hidden")

      let admitted = roundScan(40, state: 4)
      clock = 10_000
      let candidate = try! coordinator.adopt(
        id: id, begin: admitted, storageOwner: owner
      ).get()
      coordinator.cancelHandle(id: id, handle: candidate.handle)
      XCTAssertTrue(coordinator.hasOwner)
      XCTAssertEqual(terminalCount, 0)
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
      var reviewCompletion: ((Result<IOSSigningRoundReview, IOSVaultFailure>) -> Void)?
      var finishCompletion: ((IOSSigningRoundFinishOutcome) -> Void)?
      var requestRetireCount = 0
      var terminalCount = 0
      let gate = IOSVaultStorageGate()
      let owner = try! gate.reserveOwner()
      let coordinator = IOSSigningRoundCoordinator(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, retireRoot: { _ in },
        foreground: { true }, acknowledge: { _, completion in acknowledgement = completion },
        review: { _, _, _, completion in reviewCompletion = completion },
        finish: { _, _, _, _, _, admit, completion in admit(); finishCompletion = completion },
        redisplay: { _, _, _, _, completion in
          completion(.success(self.roundFrames()))
        },
        frame: { _, _, _, _, _, _, done in done(.failure(.unavailable)) }, cancelIntake: { _ in 0 },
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
      reviewCompletion?(.success(roundReview(operationId: operationId)))
      var firstResponse: [String: Any]?
      coordinator.finish(
        id: id,
        reviewId: firstReview!["reviewId"] as! String,
        binding: firstReview!["binding"] as! String
      ) { firstResponse = try? $0.get() }
      finishCompletion?(.success(roundReplay(32).response))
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
      reviewCompletion?(.success(roundReview(operationId: operationId)))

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

  func testPrivacyRevocationRetiresTheVisibleReviewAndNotifiesItsExactOwnerOnce() {
    for screenshot in [false, true] {
      checkSigningRoundFinishFailure(.cancelled, hasPrior: false, privacyScreenshot: screenshot)
    }
  }

  func testSigningRoundCancellationRetainsFrozenReviewForFreshRetry() {
    checkSigningRoundFinishFailure(.cancelled, hasPrior: true)
  }

  func testExpiredApprovalBeforeAdmissionKeepsPriorRoundUntilReviewCancellation() {
    checkSigningRoundFinishFailure(.expired, hasPrior: true, approvalStatus: 0)
  }

  func testExpiredApprovalBeforeAdmissionCancelsCleanlyWithoutAPriorRound() {
    checkSigningRoundFinishFailure(.expired, hasPrior: false, approvalStatus: 0)
  }

  func testNativeExpiredApprovalRefusalTerminatesPriorRound() {
    checkSigningRoundFinishFailure(.expired, hasPrior: true, approvalStatus: 5)
  }

  func testNativeExpiredApprovalRefusalTerminatesWithoutPriorRound() {
    checkSigningRoundFinishFailure(.expired, hasPrior: false, approvalStatus: 5)
  }

  func testNativeBusyApprovalPreservesCredentialTerminalReplyWithPriorRound() {
    checkSigningRoundFinishFailure(.busy, hasPrior: true, approvalStatus: 4)
  }

  func testNativeBusyApprovalPreservesCredentialTerminalReplyWithoutPriorRound() {
    checkSigningRoundFinishFailure(.busy, hasPrior: false, approvalStatus: 4)
  }

  private func checkSigningRoundFinishFailure(_ failure: IOSVaultFailure, hasPrior: Bool,
                                            approvalStatus: UInt32? = nil,
                                            privacyScreenshot: Bool? = nil) {
    onMain {
      let id = String(repeating: "a", count: 64)
      let operationId = String(repeating: "ab", count: 32)
      let aliases = ["1", "2", "3", "4", "5", "6"].map {
        String(repeating: $0, count: 64)
      }
      var nextAlias = 0
      var acknowledgement: ((VaultRoundHiddenAcknowledgeResult) -> Void)?
      var reviewCompletion: ((Result<IOSSigningRoundReview, IOSVaultFailure>) -> Void)?
      var finishCompletion: ((IOSSigningRoundFinishOutcome) -> Void)?
      var requestRetireCount = 0
      var terminalCount = 0
      var now: TimeInterval = 100
      var finishAttempts = 0
      var admissions = 0
      var events: [[String: Any]] = []
      let gate = IOSVaultStorageGate()
      let owner = try! gate.reserveOwner()
      let approvalFixture = approvalStatus.map { VaultTests.signingApprovalFixture(status: $0) }
      let coordinator = IOSSigningRoundCoordinator(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, retireRoot: { _ in },
        now: { now }, foreground: { true }, acknowledge: { _, completion in acknowledgement = completion },
        review: { _, _, _, completion in reviewCompletion = completion },
        finish: { token, binding, detail, _, diagnostics, admit, completion in
          let firstPrior = hasPrior && finishAttempts == 0
          finishAttempts += 1
          if let (vault, _) = approvalFixture, !firstPrior {
            vault.finishSigningRound(review: token, binding: binding, pinDisplayDetail: detail,
              admitted: admit, diagnostics: diagnostics, completion: completion)
            return
          }
          if failure != .expired || firstPrior { admit() }
          finishCompletion = completion
        },
        redisplay: { _, _, _, _, completion in
          completion(.success(self.roundFrames()))
        },
        frame: { _, _, _, _, _, _, done in done(.failure(.unavailable)) }, cancelIntake: { _ in 0 },
        concealRequest: { _ in requestRetireCount += 1; return 0 },
        terminalCancel: { _ in terminalCount += 1; return 0 },
        clearCamera: { _ in },
        makeAlias: { defer { nextAlias += 1 }; return aliases[nextAlias] },
        event: { events.append($0) }
      )

      if hasPrior {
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
      reviewCompletion?(.success(roundReview(operationId: operationId)))
      var firstResponse: [String: Any]?
      coordinator.finish(
        id: id,
        reviewId: firstReview!["reviewId"] as! String,
        binding: firstReview!["binding"] as! String,
        admitted: { admissions += 1 }) { firstResponse = try? $0.get() }
      finishCompletion?(.success(roundReplay(32).response))
      XCTAssertEqual(try! coordinator.concealResponse(
        id: id, displayId: firstResponse!["displayId"] as! String
      ).get()["status"] as? String, "hidden")
      }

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
      reviewCompletion?(.success(roundReview(operationId: operationId)))

      XCTAssertEqual(reviewed?["ownerId"] as? String, id)
      if let screenshot = privacyScreenshot {
        let bridge = VaultTests.signingBridgeFixture(coordinator, ownerID: id, storageGate: gate)
        events.removeAll()
        if screenshot { bridge.revokePrivatePresentation(cause: .screenshot) }
        else { bridge.captureProtectionChanged() }
        bridge.captureProtectionChanged()
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?["id"] as? String, id)
        XCTAssertEqual(events.first?["version"] as? Int, 1)
        XCTAssertEqual(events.first?["kind"] as? String, "sharedSpend")
        XCTAssertEqual(events.first?["phase"] as? String, "revoked")
        XCTAssertEqual(events.first?["result"] as? [String: String],
                       ["cause": screenshot ? "other" : "capture"])
        XCTAssertFalse(coordinator.hasOwner)
        XCTAssertEqual(terminalCount, 1)
        XCTAssertEqual(finishAttempts, 0)
        return
      }
      if let status = approvalStatus {
        let bridge = VaultTests.signingBridgeFixture(coordinator, ownerID: id)
        let peer = NativeBridgeTestMessenger()
        peer.configure(bridge, presenter: nil); bridge.didBecomeActive()
        var rawReply: Any?
        peer.startReply = { rawReply = $0 }
        var reply: Any?
        peer.call("finishSharedSpend", arguments: ["version": 1, "id": id,
          "reviewId": reviewed!["reviewId"]!, "binding": reviewed!["binding"]!]) { reply = $0 }
        if status == 0 {
          XCTAssertEqual((reply as? FlutterError)?.code, "vault_expired")
          XCTAssertFalse(events.contains { ["error", "revoked"].contains($0["phase"] as? String ?? "") })
        } else {
          XCTAssertEqual((reply as? FlutterError)?.code, status == 4 ? "vault_busy" : "vault_expired")
          let terminal = rawReply as? [String: Any] ?? [:]
          XCTAssertEqual(terminal["version"] as? Int, 1)
          XCTAssertNotNil(terminal["operation"] as? String)
          XCTAssertEqual(terminal["next"] as? String, "failed")
          XCTAssertEqual(terminal["code"] as? String, status == 4 ? "busy" : "expired")
          XCTAssertNil(terminal["phase"], "A purpose error dictionary changes the Dart error code")
          XCTAssertNil(terminal["result"])
          XCTAssertTrue(events.contains { $0["phase"] as? String == "error" })
        }
        XCTAssertNil(peer.credentialChallenge)
        var cancelReply: Any?
        peer.call("cancelSharedSpendReview", arguments: ["version": 1, "id": id,
          "reviewId": reviewed!["reviewId"]!]) { cancelReply = $0 }
        let cancelled = cancelReply as? [String: Any] ?? [:]
        XCTAssertEqual(cancelled["status"] as? String, status == 0 ? "cancelled" : "absent")
        XCTAssertEqual(cancelled["retained"] as? Bool, false)
        XCTAssertEqual(requestRetireCount, status == 0 ? 1 : 0)
        XCTAssertEqual(terminalCount, status == 0 ? 0 : 1)
        XCTAssertEqual(admissions, hasPrior ? 1 : 0)
        XCTAssertTrue(coordinator.canStart(id: id))
        approvalFixture?.1()
        return
      }
      var finishFailure: IOSVaultFailure?
      coordinator.finish(
        id: id,
        reviewId: reviewed!["reviewId"] as! String,
        binding: reviewed!["binding"] as! String,
        admitted: { admissions += 1 }) { finishFailure = $0.failure }
      now = 110
      finishCompletion?(.failure(failure))
      XCTAssertEqual(finishFailure, failure)
      XCTAssertEqual(requestRetireCount, 0)
      XCTAssertEqual(terminalCount, 0)
      if failure == .expired {
        XCTAssertEqual(admissions, hasPrior ? 1 : 0, "Late approval expiry must precede credential admission")
        XCTAssertFalse(coordinator.hasCleanupFault)
        XCTAssertFalse(events.contains { ["error", "revoked"].contains($0["phase"] as? String ?? "") })
        let bridge = VaultTests.signingBridgeFixture(coordinator, ownerID: id)
        let peer = NativeBridgeTestMessenger()
        peer.configure(bridge, presenter: nil); bridge.didBecomeActive()
        var expiredReply: Any?
        peer.call("finishSharedSpend", arguments: ["version": 1, "id": id,
          "reviewId": reviewed!["reviewId"]!, "binding": reviewed!["binding"]!]) { expiredReply = $0 }
        finishCompletion?(.failure(.expired))
        XCTAssertEqual((expiredReply as? FlutterError)?.code, "vault_expired",
          "The real bridge must return an ordinary pre-admission error")
        XCTAssertNil(peer.credentialChallenge)
        var cancelReply: Any?
        peer.call("cancelSharedSpendReview", arguments: ["version": 1, "id": id,
          "reviewId": reviewed!["reviewId"]!]) { cancelReply = $0 }
        let cancelled = cancelReply as? [String: Any] ?? [:]
        XCTAssertEqual(cancelled["status"] as? String, "cancelled")
        XCTAssertEqual(cancelled["retained"] as? Bool, false)
        XCTAssertEqual(requestRetireCount, 1)
        XCTAssertEqual(terminalCount, 0)
        XCTAssertTrue(coordinator.canStart(id: id))
        return
      }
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
      XCTAssertEqual(finishAttempts, 3, "Cancellation retries retain the review and reach fresh native approval")
      finishCompletion?(.success(roundReplay(42).response))
      XCTAssertNil(finishFailure)
      XCTAssertEqual(retriedResponse?["phase"] as? String, "response")
      XCTAssertEqual(terminalCount, 0)
    }
  }

  func testStorageFailureRetainsItsCodeWhenItInvalidatesTheWalletContext() {
    onMain {
      let id = String(repeating: "a", count: 64)
      let gate = IOSVaultStorageGate()
      let rounds = IOSSigningRoundCoordinator(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, retireRoot: { _ in },
        now: { 100 }, foreground: { true },
        acknowledge: { _, done in done(self.roundHiddenFailure(9)) },
        review: { _, _, _, _ in XCTFail("Storage failure cannot produce a review") },
        finish: { _, _, _, _, _, admit, _ in admit(); XCTFail("Storage failure cannot sign") },
        redisplay: { _, _, _, _, _ in XCTFail("No response exists") },
        frame: { _, _, _, _, _, _, _ in XCTFail("No response frame exists") },
        cancelIntake: { _ in 0 }, concealRequest: { _ in 0 }, terminalCancel: { _ in 0 },
        clearCamera: { _ in }, makeAlias: { String(repeating: "b", count: 64) }, event: { _ in })
      let bridge = VaultTests.signingBridgeFixture(rounds, ownerID: id, storageGate: gate)
      let owner = try! gate.reserveOwner()
      let scan = try! rounds.adopt(id: id, begin: roundScan(30), storageOwner: owner).get()
      _ = rounds.acceptFrame(roundScan(30, state: 3, unique: 1, expected: 1), handle: scan.handle)
      XCTAssertTrue(rounds.cameraStopped(handle: scan.handle, result: roundHidden(31), completeCamera: { true }))
      let peer = NativeBridgeTestMessenger()
      peer.configure(bridge, presenter: nil); bridge.didBecomeActive()
      var reply: Any?
      peer.call("acknowledgeSigningScanHidden", arguments: ["version": 1, "id": id, "handle": scan.handle]) { reply = $0 }
      XCTAssertTrue(gate.hasCleanupFault)
      if let error = reply as? FlutterError { XCTAssertEqual(error.code, "vault_storage") }
      else { XCTAssertEqual((reply as? [String: Any])?["code"] as? String, "storage") }
      peer.call("startSigningScan", arguments: ["version": 1, "id": id]) { reply = $0 }
      XCTAssertEqual((reply as? FlutterError)?.code, "vault_storage")
    }
  }

  func testExplicitSigningCredentialRevokeWaitsForDrainAndRetriesTheSameReview() {
    checkSigningCredentialRevoke("explicit")
  }

  func testNativeExpiredSigningCredentialRequiresNewApprovalForSameReview() {
    checkSigningCredentialRevoke("expired")
  }

  func testCapturedSigningCredentialRevokeDrainsThenRetiresWithoutRetry() {
    checkSigningCredentialRevoke("capture")
  }

  private func checkSigningCredentialRevoke(_ exit: String) {
    onMain {
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }!
      let previous = scene.windows.first { $0.isKeyWindow }
      let host = UIViewController(), window = UIWindow(windowScene: scene)
      window.rootViewController = host; window.makeKeyAndVisible()
      defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
      let id = String(repeating: "a", count: 64)
      var alias = 0, nativeTerminations = 0, finishAttempts = 0
      var now: TimeInterval = 100
      var acknowledgement: ((VaultRoundHiddenAcknowledgeResult) -> Void)?
      var reviewCompletion: ((Result<IOSSigningRoundReview, IOSVaultFailure>) -> Void)?
      var drain: (() -> Void)?
      weak var nativeBridge: NativeBridge?
      let gate = IOSVaultStorageGate(), owner = try! gate.reserveOwner()
      let rounds = IOSSigningRoundCoordinator(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, retireRoot: { _ in },
        now: { now }, foreground: { true }, acknowledge: { _, done in acknowledgement = done },
        review: { _, _, _, done in reviewCompletion = done },
        finish: { _, _, _, _, _, admit, done in admit();
          finishAttempts += 1
          let prompt = IOSCredentialPrompt(purpose: .authorize) { result in
            if case .failure(let failure) = result { drain = { done(.failure(exit == "expired" ? .expired : failure)) } }
            else { if case .success(let input) = result { input.erase() }; XCTFail("No credential is submitted") }
          }
          try! nativeBridge!.requestCredential(prompt, from: host, current: { true })
        }, redisplay: { _, _, _, _, done in done(.failure(.unavailable)) },
        frame: { _, _, _, _, _, _, done in done(.failure(.unavailable)) }, cancelIntake: { _ in 0 },
        concealRequest: { _ in 0 }, terminalCancel: { _ in nativeTerminations += 1; return 0 },
        clearCamera: { _ in }, makeAlias: { alias += 1; return String(repeating: String(alias), count: 64) }, event: { _ in })
      let bridge = VaultTests.signingBridgeFixture(rounds, ownerID: id)
      nativeBridge = bridge
      let peer = NativeBridgeTestMessenger()
      peer.configure(bridge, presenter: host); bridge.didBecomeActive()
      let scan = try! rounds.adopt(id: id, begin: roundScan(30), storageOwner: owner).get()
      _ = rounds.acceptFrame(roundScan(30, state: 3, unique: 1, expected: 1), handle: scan.handle)
      XCTAssertTrue(rounds.cameraStopped(handle: scan.handle, result: roundHidden(31), completeCamera: { true }))
      var reviewed: [String: Any]?
      rounds.acknowledgeHidden(id: id, handle: scan.handle) { reviewed = try? $0.get() }
      acknowledgement?(roundReviewed(32))
      reviewCompletion?(.success(roundReview(operationId: String(repeating: "ab", count: 32))))
      let request: [String: Any] = ["version": 1, "id": id,
        "reviewId": reviewed!["reviewId"]!, "binding": reviewed!["binding"]!]
      var cancelled: Any?
      XCTAssertTrue(rounds.hasSigningDisplay)
      peer.call("finishSharedSpend", arguments: request) { cancelled = $0 }
      XCTAssertFalse(rounds.hasSigningDisplay)
      XCTAssertEqual(peer.credentialChallenge?["purpose"] as? String, "authorize")
      if exit == "capture" { bridge.revokePrivatePresentation() }
      else { XCTAssertEqual(peer.credentialAction(.back), .accepted) }
      XCTAssertNil(cancelled, "Revocation must wait for accepted native work")
      XCTAssertEqual(nativeTerminations, 0, "The authorizing parent must survive until its callback")
      XCTAssertNotNil(drain)
      drain?(); drain = nil
      XCTAssertNotNil(cancelled, "The purpose callback must settle the credential operation")
      XCTAssertNil(bridge.testCredentialPrompt)
      let retryable = exit != "capture"
      XCTAssertEqual(nativeTerminations, retryable ? 0 : 1)
      if retryable {
        XCTAssertTrue(rounds.hasSigningDisplay)
        if exit == "explicit" {
          XCTAssertEqual((cancelled as? [String: Any])?["status"] as? String, "cancelled")
        }
        peer.call("finishSharedSpend", arguments: request) { _ in }
        XCTAssertEqual(finishAttempts, 2)
        XCTAssertEqual(peer.credentialChallenge?["purpose"] as? String, "authorize")
        bridge.revokePrivatePresentation(); drain?(); drain = nil
      } else {
        var refused: Any?
        peer.call("finishSharedSpend", arguments: request) { refused = $0 }
        XCTAssertNotNil(refused)
        XCTAssertEqual(finishAttempts, 1, "A terminal parent cannot authorize again")
      }
      XCTAssertEqual(nativeTerminations, 1)
    }
  }

  func testDecodeRejectKeepsPreviousOwnerAndResponse() {
    for replacement in [false, true] {
      assertPrecommitFailureRetainsPredecessor(replacement: replacement, failure: .decode)
    }
  }

  func testReviewAliasAllocationRejectKeepsPreviousOwnerAndResponse() {
    for replacement in [false, true] {
      assertPrecommitFailureRetainsPredecessor(replacement: replacement, failure: .reviewAlias)
    }
  }

  func testReplacementAliasAllocationRejectKeepsPreviousOwnerAndResponse() {
    assertPrecommitFailureRetainsPredecessor(replacement: true, failure: .ownerAlias)
  }

  func testMalformedCommitReceiptQueriesOnceAndOldScanCleansTheCommittedReplacement() {
    assertPrecommitFailureRetainsPredecessor(replacement: true, failure: .receiptCleanup)
  }

  func testPreparedReadCancellationJoinsAbortAndDoesNotPublishTheLateReview() {
    assertPrecommitFailureRetainsPredecessor(replacement: true, failure: .readCancellation)
  }

  func testPreparedCommitCancellationJoinsAbortAndDoesNotAdoptTheLateReceipt() {
    assertPrecommitFailureRetainsPredecessor(replacement: true, failure: .commitCancellation)
  }

  func testBackgroundBeforePreparedReviewRetiresAfterAbortWithoutLateAdoption() {
    assertPrecommitFailureRetainsPredecessor(replacement: true, failure: .background)
  }

  func testPreparedCommitKeepsTheOriginalReadActionDeadline() {
    assertPrecommitFailureRetainsPredecessor(replacement: true, failure: .expiredCommit)
  }

  func testPreparedAbortWaitsForTheNativeReadContinuationBeforeReopeningIntake() {
    assertPrecommitFailureRetainsPredecessor(replacement: true, failure: .abortBeforeRead)
  }

  func testPreparedReceiptQueryAbortsWithoutResubmittingCommit() {
    assertPrecommitFailureRetainsPredecessor(replacement: true, failure: .preparedReceipt)
  }

  func testMismatchedCommittedReceiptBlocksOwnerReplacementAndRedisplay() {
    assertPrecommitFailureRetainsPredecessor(replacement: true, failure: .wrongReceipt)
  }

  func testTerminalCloseDuringPreparedReadWaitsForExactAbortAndTerminalDrain() {
    assertPrecommitFailureRetainsPredecessor(replacement: true, failure: .pendingTerminate)
  }

  func testMalformedPrepareDescriptorAbortsTheOriginalScanWithoutRotatingTheOwner() {
    assertPrecommitFailureRetainsPredecessor(replacement: true, failure: .malformedPrepare)
  }

  func testOriginalScanCannotCancelAfterTheCommittedReviewWasUsedForApproval() {
    for replacement in [false, true] {
      assertPrecommitFailureRetainsPredecessor(replacement: replacement, failure: .deliveredThenApproved)
    }
  }

  func testReplayCancellationJoinsMetadataAndScanDrainInEitherOrder() {
    for failure: PrecommitFailure in [.replayMetadataFirst, .replayDrainFirst,
                                      .replayFailureFirst, .replayDrainBeforeFailure] {
      assertPrecommitFailureRetainsPredecessor(replacement: true, failure: failure)
    }
  }

  func testFailedPreparedAbortSettlesRepeatedCancelAndTerminateWithStorage() {
    assertPrecommitFailureRetainsPredecessor(replacement: true, failure: .failedAbort)
  }

  func testDefinitiveCommitErrorCannotPublishAContradictoryCommittedState() {
    assertPrecommitFailureRetainsPredecessor(replacement: true, failure: .definitiveCommitError)
  }

  func testPreparedReviewAndCommitWaitForResumeWithoutResubmission() {
    for step in [PrecommitFailure.coverBeforeRead, .coverBeforeCommit, .coverAfterCommit, .coverBeforeDispatch] {
      assertPrecommitFailureRetainsPredecessor(replacement: true, failure: step)
    }
  }

  private enum PrecommitFailure {
    case coverBeforeRead, coverBeforeCommit, coverAfterCommit, coverBeforeDispatch
    case decode, reviewAlias, ownerAlias, receiptCleanup, readCancellation, commitCancellation,
      background, expiredCommit, abortBeforeRead, preparedReceipt, wrongReceipt, pendingTerminate,
      malformedPrepare, deliveredThenApproved, replayMetadataFirst, replayDrainFirst,
      replayFailureFirst, replayDrainBeforeFailure, failedAbort, definitiveCommitError
  }

  // Observe the existing private owners without adding a production fault switch.
  // Identity, open handles and frame fences matter here, not just equal reply fields.
  private func roundStoredValue(_ object: Any, _ name: String) -> Any? {
    guard let value = Mirror(reflecting: object).children.first(where: { $0.label == name })?.value else {
      return nil
    }
    let mirror = Mirror(reflecting: value)
    return mirror.displayStyle == .optional ? mirror.children.first?.value : value
  }

  private func assertPrecommitFailureRetainsPredecessor(
    replacement: Bool, failure: PrecommitFailure,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    onMain {
      let id = String(repeating: "a", count: 64)
      let nativeId = String(repeating: "ab", count: 32)
      let gate = IOSVaultStorageGate()
      let owner = try! gate.reserveOwner()
      var alias = 0
      var clock: TimeInterval = 100
      var foreground = true
      var failAliasAt: Int?
      var acknowledgement: ((VaultRoundHiddenAcknowledgeResult) -> Void)?
      var readCompletion: ((Result<IOSSigningRoundReview, IOSVaultFailure>) -> Void)?
      var reads = 0
      var approvals = 0
      var redisplays = 0
      var cancelledIntakes: [VaultNativeToken] = []
      var abortedCandidates: [VaultNativeToken] = []
      var commits = 0
      var commitCalls = 0
      var queries = 0
      var committedReceipt = VaultRoundCommitResult()
      var heldCommit: (() -> Void)?
      var heldAbort: (() -> Void)?
      var heldFinish: ((IOSSigningRoundFinishOutcome) -> Void)?
      var terminalCancels: [VaultNativeToken] = []
      var metadataCompletion: ((Result<IOSSigningRoundMetadata, IOSVaultFailure>) -> Void)?
      var scanDrain: ((UInt32) -> Void)?
      let replay = [PrecommitFailure.replayMetadataFirst, .replayDrainFirst,
                    .replayFailureFirst, .replayDrainBeforeFailure].contains(failure)
      let response = self.roundReplay(70).response
      let coordinator = IOSSigningRoundCoordinator(
        workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, retireRoot: { _ in },
        now: { clock }, foreground: { foreground },
        acknowledge: { _, done in acknowledgement = done },
        review: { _, _, storage, done in
          XCTAssertTrue(storage === owner)
          reads += 1
          readCompletion = done
        },
        finish: { _, _, _, _, _, admit, done in
          approvals += 1; admit()
          if approvals == 2 && failure == .deliveredThenApproved { heldFinish = done }
          else { done(.success(response)) }
        },
        redisplay: { actual, _, storage, _, done in
          XCTAssertTrue(storage === owner)
          XCTAssertEqual(withUnsafeBytes(of: actual) { Array($0) },
                         withUnsafeBytes(of: response) { Array($0) })
          redisplays += 1
          if replay && redisplays == 2 { metadataCompletion = done; return }
          done(.success(self.roundFrames()))
        },
        frame: { _, _, _, _, _, _, done in done(.failure(.unavailable)) },
        cancelIntake: { cancelledIntakes.append($0); return 0 },
        drainIntake: { _, _, done in scanDrain = done },
        concealRequest: { _ in XCTFail("No approval/review retirement before commit"); return 0 },
        terminalCancel: { terminalCancels.append($0); return 0 },
        clearCamera: { _ in },
        makeAlias: {
          alias += 1
          return alias == failAliasAt ? nil : String(format: "%064llx", UInt64(alias))
        }, event: { _ in }, preparedHandoff: .init(
          prepare: { _, done in
            acknowledgement = { old in
              var prepared = VaultRoundPreparedResult()
              prepared.status = old.status; prepared.outcome = old.outcome
              prepared.candidate = old.review; prepared.request_retire = old.request_retire
              prepared.terminal_cancel = old.terminal_cancel; prepared.response = old.response
              withUnsafeMutableBytes(of: &prepared.review_binding) { $0.initializeMemory(as: UInt8.self, repeating: 7) }
              prepared.review_bytes = 1
              if old.outcome == 2 {
                prepared.review_binding = VaultRoundPreparedResult().review_binding
                prepared.review_bytes = 0
              }
              if failure == .malformedPrepare, IOSSharedSpendBytes.sameToken(old.review, self.roundReviewed(22).review) {
                prepared.candidate = VaultNativeToken()
              }
              done(prepared)
            }
          },
          review: { _, _, storage, done in
            XCTAssertTrue(storage === owner); reads += 1; readCompletion = done
          },
          commit: { candidate, _, _, storage, done in
            XCTAssertTrue(storage === owner); commitCalls += 1
            if commitCalls == 2 && failure == .coverBeforeDispatch {
              foreground = false; done(nil); return
            }
            if commitCalls == 2 && failure == .preparedReceipt { done(VaultRoundCommitResult()); return }
            commits += 1
            var receipt = VaultRoundCommitResult()
            receipt.status = 0; receipt.state = 2; receipt.review = candidate
            let seed = withUnsafeBytes(of: candidate) { $0[0] }
            receipt.request_retire = self.token(seed &+ 1)
            receipt.terminal_cancel = self.token(seed &+ 2)
            committedReceipt = receipt
            if commits == 2 && failure == .coverAfterCommit { foreground = false }
            if commits == 2 && failure == .definitiveCommitError {
              var refused = VaultRoundCommitResult(); refused.status = 6
              done(refused); return
            }
            if commits == 2 && failure == .commitCancellation { heldCommit = { done(receipt) } }
            else if commits == 2 && (failure == .receiptCleanup || failure == .wrongReceipt) { done(VaultRoundCommitResult()) }
            else { done(receipt) }
          },
          state: { candidate, _, done in
            queries += 1
            XCTAssertTrue(IOSSharedSpendBytes.sameToken(candidate, self.roundReviewed(22).review))
            if failure == .preparedReceipt {
              var pending = VaultRoundCommitResult(); pending.state = 1; done(pending)
            } else if failure == .wrongReceipt {
              var wrong = committedReceipt; wrong.terminal_cancel = self.token(99); done(wrong)
            } else { done(committedReceipt) }
          },
          abort: { candidate, _, done in
            abortedCandidates.append(candidate)
            var result = VaultRoundAbortResult(); result.status = 0; result.retained = commits == 2 ? 0 : 1
            if failure == .failedAbort { result.status = 9; result.retained = 0 }
            if failure == .readCancellation || failure == .abortBeforeRead || failure == .commitCancellation ||
                failure == .background || failure == .pendingTerminate {
              heldAbort = { done(result) }
            } else { done(result) }
          },
          retire: { candidate, previous, _, done in
            terminalCancels.append(previous ?? candidate); done(0)
          }
        )
      )
      defer {
        acknowledgement = nil; readCompletion = nil; heldCommit = nil; heldAbort = nil
        metadataCompletion = nil; scanDrain = nil
        coordinator.interrupt()
        heldFinish?(.failure(.cancelled)); heldFinish = nil
      }

      let first = try! coordinator.adopt(id: id, begin: self.roundScan(10), storageOwner: owner).get()
      _ = coordinator.acceptFrame(self.roundScan(10, state: 3, unique: 1, expected: 1), handle: first.handle)
      XCTAssertTrue(coordinator.cameraStopped(handle: first.handle, result: self.roundHidden(11), completeCamera: { true }))
      var ready: [String: Any]?
      coordinator.acknowledgeHidden(id: id, handle: first.handle) { ready = try? $0.get() }
      acknowledgement?(self.roundReviewed(12))
      readCompletion?(.success(self.roundReview(operationId: nativeId)))
      var signed: [String: Any]?
      coordinator.finish(id: id, reviewId: ready!["reviewId"] as! String, binding: ready!["binding"] as! String) {
        signed = try? $0.get()
      }
      XCTAssertNotNil(signed)
      XCTAssertEqual(try! coordinator.concealResponse(id: id, displayId: signed!["displayId"] as! String).get()["status"] as? String, "hidden")

      let current = self.roundStoredValue(coordinator, "operation")!
      let oldResponse = self.roundStoredValue(current, "response")! as AnyObject
      let oldTerminal = self.roundStoredValue(current, "terminalCancel") as! IOSNativeHandle<VaultNativeToken>
      let oldPair = self.roundStoredValue(oldResponse, "handle") as! IOSNativeHandle<VaultRoundResponseHandle>
      let oldFence = self.roundStoredValue(oldResponse, "frameFence") as! IOSSigningRoundFrameFence
      // Conceal removes the decoded metadata; its exact identity remains on Response.
      let oldMetadata = self.roundStoredValue(oldResponse, "metadataIdentity") as! IOSSigningRoundMetadata.Identity
      let fenceWasCurrent = oldFence.isCurrent
      let second = try! coordinator.adopt(
        id: id, begin: self.roundScan(20, state: replacement ? 4 : 0), storageOwner: owner
      ).get()
      _ = coordinator.acceptFrame(self.roundScan(20, state: 3, unique: 1, expected: 1), handle: second.handle)
      XCTAssertTrue(coordinator.cameraStopped(handle: second.handle, result: self.roundHidden(21), completeCamera: { true }))
      var rejected: IOSVaultFailure?
      var candidateReply: [String: Any]?
      var hiddenReplies = 0
      coordinator.acknowledgeHidden(id: id, handle: second.handle) {
        hiddenReplies += 1
        rejected = $0.failure; candidateReply = try? $0.get()
      }
      if failure == .coverBeforeRead { foreground = false }
      acknowledgement?(replay ? self.roundReplay(70) : self.roundReviewed(22, outcome: replacement ? 3 : 1))
      if failure == .coverBeforeRead {
        XCTAssertEqual(reads, 1)
        foreground = true
        coordinator.restoreKeepAwake(begin: { _ in XCTFail("Not scanning"); return false })
      }
      if replay {
        XCTAssertNotNil(metadataCompletion)
        var cancels = 0
        var cancelled: [String: Any]?
        coordinator.cancelScan(id: id, handle: second.handle) {
          cancels += 1; cancelled = try? $0.get()
        }
        XCTAssertNotNil(scanDrain)
        let drainFirst = failure == .replayDrainFirst || failure == .replayDrainBeforeFailure
        if drainFirst {
          scanDrain?(0); scanDrain = nil
          XCTAssertEqual(cancels, 0, "Scan drain must still join the metadata callback")
          XCTAssertEqual(hiddenReplies, 0)
        }
        let metadata = self.roundFrames()
        let succeeds = failure == .replayMetadataFirst || failure == .replayDrainFirst
        metadataCompletion?(succeeds ? .success(metadata) : .failure(.cancelled))
        metadataCompletion = nil
        if !drainFirst {
          XCTAssertEqual(cancels, 0); XCTAssertEqual(hiddenReplies, 0)
          scanDrain?(0); scanDrain = nil
        }
        XCTAssertEqual(hiddenReplies, 1); XCTAssertEqual(rejected, .cancelled)
        XCTAssertEqual(cancels, 1); XCTAssertEqual(cancelled?["status"] as? String, "revoked")
        XCTAssertEqual(cancelled?["retained"] as? Bool, true)
        XCTAssertNil(candidateReply); XCTAssertTrue(coordinator.hasOwner)
        XCTAssertTrue(owner.isCurrent); XCTAssertTrue(coordinator.canStart(id: id))
        XCTAssertTrue(terminalCancels.isEmpty); XCTAssertEqual(commits, 1)
        XCTAssertFalse(coordinator.hasCleanupFault)
        if succeeds { XCTAssertTrue(metadata.isClosed) }
        return
      }
      XCTAssertEqual(reads, failure == .malformedPrepare ? 1 : 2)
      if failure != .malformedPrepare { XCTAssertNil(rejected) }
      // A successful hidden ACK alone must not transfer the predecessor's terminal capability.
      XCTAssertTrue((self.roundStoredValue(current, "terminalCancel") as? IOSNativeHandle<VaultNativeToken>) === oldTerminal,
                    "Candidate terminal token replaced the predecessor before native decode", file: file, line: line)
      XCTAssertEqual(self.roundStoredValue(current, "id") as? String, id)
      XCTAssertEqual(self.roundStoredValue(current, "nativeOperationId") as? String, nativeId)
      XCTAssertTrue(self.roundStoredValue(current, "response").map { $0 as AnyObject } === oldResponse)
      if failure != .malformedPrepare {
        var approvalFailure: IOSVaultFailure?
        coordinator.finish(id: id, reviewId: ready!["reviewId"] as! String, binding: ready!["binding"] as! String) {
          approvalFailure = $0.failure
        }
        XCTAssertEqual(approvalFailure, .native)
        XCTAssertEqual(approvals, 1, "A prepared candidate has no approval authority")
      }

      var cancelled: [String: Any]?
      var terminalReply: [String: Any]?
      if failure == .readCancellation || failure == .abortBeforeRead {
        coordinator.cancelScan(id: id, handle: second.handle) { cancelled = try? $0.get() }
        XCTAssertNil(cancelled); XCTAssertNil(rejected)
        if failure == .abortBeforeRead {
          heldAbort?(); heldAbort = nil
          XCTAssertNil(cancelled, "Rust abort alone does not drain the native read callback")
          XCTAssertNil(rejected)
          XCTAssertFalse(coordinator.canStart(id: id), "No next intake before native continuation settles")
        }
      } else if failure == .background { coordinator.interrupt() }
      else if failure == .pendingTerminate {
        coordinator.terminate(id: id) { terminalReply = try? $0.get() }
        XCTAssertNil(terminalReply)
      }
      if failure == .expiredCommit { clock = 220 }
      if failure == .coverBeforeCommit { foreground = false }
      if failure == .decode || failure == .failedAbort {
        let bytes = Array("{".utf8)
        let invalid = bytes.withUnsafeBufferPointer {
          IOSSigningRoundReview(bytes: $0, binding: [UInt8](repeating: 7, count: 32))
        }
        XCTAssertNil(invalid, "Exercise the real bounded JSON decoder")
        readCompletion?(.failure(.native))
      } else if failure != .malformedPrepare {
        if failure == .reviewAlias || failure == .ownerAlias {
          failAliasAt = alias + (failure == .ownerAlias ? 2 : 1)
        }
        readCompletion?(.success(self.roundReview(
          operationId: replacement ? String(repeating: "cd", count: 32) : nativeId
        )))
        if let failAliasAt { XCTAssertEqual(alias, failAliasAt) }
      }

      if [.coverBeforeRead, .coverBeforeCommit, .coverAfterCommit, .coverBeforeDispatch].contains(failure) {
        if failure != .coverBeforeRead {
          XCTAssertEqual(hiddenReplies, 0)
          foreground = true
          coordinator.restoreKeepAwake(begin: { _ in XCTFail("Not scanning"); return false })
        }
        XCTAssertEqual(hiddenReplies, 1)
        XCTAssertEqual(candidateReply?["outcome"] as? String, "replaced")
        XCTAssertEqual(commits, 2)
        XCTAssertEqual(approvals, 1)
        XCTAssertTrue(abortedCandidates.isEmpty)
        return
      }
      if failure == .failedAbort {
        XCTAssertEqual(rejected, .storage); XCTAssertTrue(coordinator.hasCleanupFault)
        var repeated: IOSVaultFailure?
        var terminal: IOSVaultFailure?
        coordinator.cancelScan(id: id, handle: second.handle) { repeated = $0.failure }
        coordinator.terminate(id: id) { terminal = $0.failure }
        XCTAssertEqual(repeated, .storage, "A failed cleanup cannot leave a new cancel callback pending")
        XCTAssertEqual(terminal, .storage, "A failed cleanup cannot leave terminal cleanup pending")
        XCTAssertEqual(abortedCandidates.count, 1); XCTAssertFalse(owner.isCurrent)
        return
      }
      if failure == .definitiveCommitError {
        XCTAssertNil(candidateReply); XCTAssertEqual(rejected, .cancelled)
        XCTAssertEqual(queries, 0, "Canonical rejection must not become a successful receipt query")
        XCTAssertEqual(abortedCandidates.count, 1)
        XCTAssertFalse(coordinator.hasOwner); XCTAssertFalse(coordinator.hasCleanupFault)
        return
      }

      if failure == .receiptCleanup {
        XCTAssertEqual(queries, 1); XCTAssertEqual(commits, 2)
        XCTAssertEqual(candidateReply?["outcome"] as? String, "replaced")
        XCTAssertNotEqual(candidateReply?["ownerId"] as? String, id)
        XCTAssertTrue(abortedCandidates.isEmpty)
        var staleClose: [String: Any]?
        coordinator.terminate(id: id) { staleClose = try? $0.get() }
        XCTAssertEqual(staleClose?["status"] as? String, "absent")
        XCTAssertTrue(coordinator.hasOwner)
        var wrongPair: [String: Any]?
        let replacementId = candidateReply!["ownerId"] as! String
        coordinator.cancelScan(id: replacementId, handle: second.handle) { wrongPair = try? $0.get() }
        XCTAssertEqual(wrongPair?["id"] as? String, replacementId)
        XCTAssertEqual(wrongPair?["status"] as? String, "absent")
        XCTAssertEqual(wrongPair?["retained"] as? Bool, false)
        XCTAssertTrue(abortedCandidates.isEmpty, "New owner ID cannot borrow the original scan alias")
        coordinator.cancelScan(id: id, handle: second.handle) { cancelled = try? $0.get() }
        XCTAssertEqual(cancelled?["retained"] as? Bool, false)
        XCTAssertEqual(cancelled?["status"] as? String, "revoked")
        XCTAssertEqual(abortedCandidates.count, 1)
        XCTAssertTrue(abortedCandidates.first.map {
          IOSSharedSpendBytes.sameToken($0, self.roundReviewed(22).review)
        } == true)
        XCTAssertFalse(coordinator.hasOwner); XCTAssertFalse(owner.isCurrent)
        XCTAssertTrue(terminalCancels.isEmpty)
        XCTAssertEqual(approvals, 1)
        var repeated: [String: Any]?
        coordinator.cancelScan(id: id, handle: second.handle) { repeated = try? $0.get() }
        XCTAssertEqual(repeated?["status"] as? String, "absent")
        XCTAssertEqual(repeated?["retained"] as? Bool, false)
        coordinator.cancelScan(id: replacementId, handle: second.handle) { repeated = try? $0.get() }
        XCTAssertEqual(repeated?["id"] as? String, replacementId)
        XCTAssertEqual(repeated?["retained"] as? Bool, false)
        XCTAssertEqual(abortedCandidates.count, 1)
        return
      }
      if failure == .deliveredThenApproved {
        let ready = candidateReply!
        coordinator.finish(id: ready["ownerId"] as! String, reviewId: ready["reviewId"] as! String,
                           binding: ready["binding"] as! String) { _ in }
        XCTAssertEqual(approvals, 2)
        coordinator.cancelScan(id: id, handle: second.handle) { cancelled = try? $0.get() }
        XCTAssertEqual(cancelled?["status"] as? String, "absent")
        XCTAssertEqual(cancelled?["retained"] as? Bool, false)
        XCTAssertTrue(coordinator.hasOwner, "An old handoff alias cannot cancel later protected work")
        XCTAssertTrue(abortedCandidates.isEmpty)
        return
      }
      if failure == .wrongReceipt {
        XCTAssertEqual(rejected, .storage); XCTAssertNil(candidateReply)
        XCTAssertEqual(commitCalls, 2); XCTAssertEqual(queries, 1)
        XCTAssertTrue(coordinator.hasOwner); XCTAssertTrue(coordinator.hasCleanupFault)
        XCTAssertFalse(owner.isCurrent); XCTAssertFalse(coordinator.canStart(id: id))
        XCTAssertEqual(self.roundStoredValue(current, "id") as? String, id)
        XCTAssertTrue(self.roundStoredValue(current, "response").map { $0 as AnyObject } === oldResponse)
        var redisplayFailure: IOSVaultFailure?
        coordinator.redisplayResponse(id: id) { redisplayFailure = $0.failure }
        XCTAssertEqual(redisplayFailure, .busy)
        XCTAssertEqual(redisplays, 1, "A blocked owner must not reach the redisplay worker")
        XCTAssertTrue(abortedCandidates.isEmpty); XCTAssertEqual(approvals, 1)
        var terminalFailure: IOSVaultFailure?
        coordinator.terminate(id: id) { terminalFailure = $0.failure }
        XCTAssertEqual(terminalFailure, .storage, "The fault stays latched after exact terminal cleanup")
        XCTAssertFalse(coordinator.hasOwner, "Unknown delivery must not leave native payload owners stuck on exit")
        XCTAssertTrue(coordinator.hasCleanupFault)
        return
      }
      if failure == .commitCancellation {
        XCTAssertEqual(commits, 2); XCTAssertNil(candidateReply)
        let pendingStage = self.roundStoredValue(current, "stage")!
        let reservedReviewId = self.roundStoredValue(pendingStage, "reviewId") as! String
        var approvalFailure: IOSVaultFailure?
        coordinator.finish(id: id, reviewId: reservedReviewId, binding: ready!["binding"] as! String) {
          approvalFailure = $0.failure
        }
        XCTAssertEqual(approvalFailure, .native)
        XCTAssertEqual(approvals, 1, "Even a reserved alias cannot approve before confirmed commit")
        coordinator.cancelScan(id: id, handle: second.handle) { cancelled = try? $0.get() }
        XCTAssertNil(cancelled); XCTAssertNil(rejected)
        heldCommit?()
        XCTAssertNil(candidateReply); XCTAssertTrue(coordinator.hasOwner)
        heldAbort?()
        XCTAssertEqual(rejected, .cancelled)
        XCTAssertEqual(cancelled?["retained"] as? Bool, false)
        XCTAssertFalse(coordinator.hasOwner); XCTAssertFalse(owner.isCurrent)
        XCTAssertEqual(abortedCandidates.count, 1)
        XCTAssertEqual(queries, 0); XCTAssertEqual(approvals, 1)
        return
      }
      if failure == .readCancellation || failure == .abortBeforeRead || failure == .background || failure == .pendingTerminate {
        XCTAssertNil(candidateReply)
        if failure != .abortBeforeRead { XCTAssertNil(rejected) }
        XCTAssertTrue(coordinator.hasOwner); XCTAssertTrue(owner.isCurrent)
        XCTAssertEqual(commits, 1)
        heldAbort?()
        if failure == .background || failure == .pendingTerminate {
          XCTAssertEqual(rejected, .cancelled)
          XCTAssertFalse(coordinator.hasOwner); XCTAssertFalse(owner.isCurrent)
          XCTAssertEqual(abortedCandidates.count, 1)
          XCTAssertEqual(terminalCancels.count, 1)
          if failure == .pendingTerminate { XCTAssertEqual(terminalReply?["status"] as? String, "closed") }
          return
        }
        XCTAssertEqual(cancelled?["retained"] as? Bool, true)
        var repeated: [String: Any]?
        coordinator.cancelScan(id: id, handle: second.handle) { repeated = try? $0.get() }
        XCTAssertEqual(repeated?["status"] as? String, "absent")
        XCTAssertEqual(repeated?["retained"] as? Bool, true)
      }

      XCTAssertEqual(rejected, failure == .readCancellation || failure == .abortBeforeRead ? .cancelled : failure == .expiredCommit ? .expired : .native)
      XCTAssertTrue(coordinator.hasOwner, "Precommit refusal retired the predecessor", file: file, line: line)
      XCTAssertTrue(owner.isCurrent, file: file, line: line)
      XCTAssertTrue(coordinator.canStart(id: id), file: file, line: line)
      XCTAssertEqual(self.roundStoredValue(current, "id") as? String, id)
      XCTAssertEqual(self.roundStoredValue(current, "nativeOperationId") as? String, nativeId)
      XCTAssertTrue((self.roundStoredValue(current, "terminalCancel") as? IOSNativeHandle<VaultNativeToken>) === oldTerminal,
                    file: file, line: line)
      XCTAssertTrue(self.roundStoredValue(current, "response").map { $0 as AnyObject } === oldResponse, file: file, line: line)
      XCTAssertEqual(withUnsafeBytes(of: oldPair.value) { Array($0) }, withUnsafeBytes(of: response) { Array($0) },
                     "Predecessor response handle was erased", file: file, line: line)
      XCTAssertEqual(oldFence.isCurrent, fenceWasCurrent)
      XCTAssertTrue((self.roundStoredValue(oldResponse, "frameFence") as? IOSSigningRoundFrameFence) === oldFence)
      XCTAssertEqual(self.roundStoredValue(oldResponse, "metadataIdentity") as? IOSSigningRoundMetadata.Identity, oldMetadata)
      XCTAssertTrue(terminalCancels.isEmpty, "Decode/allocation refusal used terminal cancellation", file: file, line: line)
      XCTAssertEqual(cancelledIntakes.count, failure == .malformedPrepare ? 1 : 0)
      if let token = cancelledIntakes.first {
        XCTAssertTrue(IOSSharedSpendBytes.sameToken(token, self.roundScan(20).scan))
      }
      XCTAssertEqual(abortedCandidates.count, failure == .malformedPrepare ? 0 : 1, "Abort the exact candidate stage", file: file, line: line)
      if let token = abortedCandidates.first {
        XCTAssertTrue(IOSSharedSpendBytes.sameToken(token, self.roundReviewed(22).review))
      }
      XCTAssertEqual(commits, 1, "Only the predecessor committed; no commit for the refused candidate")
      XCTAssertEqual(queries, failure == .preparedReceipt ? 1 : 0)
      XCTAssertEqual(commitCalls, failure == .preparedReceipt ? 2 : 1)
      var redisplayed: [String: Any]?
      coordinator.redisplayResponse(id: id) { redisplayed = try? $0.get() }
      XCTAssertEqual(redisplayed?["id"] as? String, id, file: file, line: line)
      XCTAssertEqual(redisplays, 2, file: file, line: line)
      XCTAssertEqual(approvals, 1, "No second protected read or approval", file: file, line: line)
      XCTAssertFalse(coordinator.hasCleanupFault)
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
      let coordinator = IOSSigningRoundCoordinator(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, retireRoot: { _ in },
        now: { 100 }, foreground: { true },
        acknowledge: { _, completion in acknowledgement = completion },
        review: { _, _, _, completion in
          reviewCalls += 1
          completion(.success(self.roundReview(operationId: operationId)))
        },
        finish: { _, _, _, _, _, admit, completion in admit();
          finishCalls += 1
          completion(.success(response))
        },
        redisplay: { actual, deadline, _, _, completion in
          redisplayCalls += 1
          redisplayDeadlines.append(deadline)
          XCTAssertEqual(
            withUnsafeBytes(of: actual) { Array($0) },
            withUnsafeBytes(of: response) { Array($0) }
          )
          completion(.success(self.roundFrames()))
        },
        frame: { _, _, _, _, _, _, done in done(.failure(.unavailable)) }, cancelIntake: { _ in 0 }, concealRequest: { _ in 0 }, terminalCancel: { _ in 0 },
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
      XCTAssertEqual((events.last?["result"] as? [String: Any])?["nativeStatus"] as? UInt32, 21)
      XCTAssertNil((events.last?["result"] as? [String: Any])?["code"])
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
      XCTAssertEqual(redisplayDeadlines, [220, 220, 220, 220, 220])
      XCTAssertFalse(coordinator.hasCleanupFault)
      let errors = events.filter { $0["phase"] as? String == "error" }.map {
        $0["result"] as? NSDictionary ?? NSDictionary()
      }
      XCTAssertEqual(errors, [
        ["nativeStatus": UInt32(13)], ["nativeStatus": UInt32(20)],
        ["nativeStatus": UInt32(21)], ["code": "native"],
      ] as [NSDictionary])
    }
  }

  func testSigningRoundInternalStatusBlocksCustodyAtBeginAndDuringScan() {
    onMain {
      for failAtBegin in [true, false] {
        let gate = IOSVaultStorageGate()
        let coordinator = IOSSigningRoundCoordinator(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, retireRoot: { _ in },
          foreground: { true }, acknowledge: { _, _ in XCTFail("no review") },
          review: { _, _, _, _ in XCTFail("no protected read") },
          finish: { _, _, _, _, _, admit, _ in admit(); XCTFail("no signature") },
          redisplay: { _, _, _, _, _ in XCTFail("no redisplay") },
          frame: { _, _, _, _, _, _, _ in XCTFail("no frame") },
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
      for status: UInt32 in [1, 3, 8, 11, 13, 19, 20, 21, 22, 23, 26, 27, 28, 29, 30, 31, 32, 33] {
        let id = String(repeating: status == 22 ? "2" : "3", count: 64)
        let gate = IOSVaultStorageGate()
        var alias = 0
        var events: [[String: Any]] = []
        let coordinator = IOSSigningRoundCoordinator(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, retireRoot: { _ in },
          foreground: { true },
          acknowledge: { _, _ in XCTFail("unsupported request must not expose a review") },
          review: { _, _, _, _ in XCTFail("unsupported request must not read protected review") },
          finish: { _, _, _, _, _, admit, _ in admit(); XCTFail("unsupported request must not authenticate or sign") },
          redisplay: { _, _, _, _, _ in XCTFail("unsupported request must not publish a response") },
          frame: { _, _, _, _, _, _, _ in XCTFail("unsupported request must not publish a frame") },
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
          (events.last?["result"] as? [String: Any])?["nativeStatus"] as? UInt32,
          status == 32 ? nil : status
        )
        XCTAssertEqual((events.last?["result"] as? [String: Any])?["code"] as? String,
                       status == 32 ? "native" : nil)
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
      let coordinator = IOSSigningRoundCoordinator(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, retireRoot: { _ in },
        now: { 100 }, foreground: { true },
        acknowledge: { _, completion in acknowledgement = completion },
        review: { _, _, _, completion in
          completion(.success(self.roundReview(
            operationId: String(repeating: "ab", count: 32)
          )))
        },
        finish: { _, _, _, _, _, admit, completion in admit();
          completion(.success(self.roundReplay(42).response))
        },
        redisplay: { _, _, _, _, completion in
          completion(.success(self.roundFrames()))
        },
        frame: { _, _, _, _, _, _, done in done(.failure(.unavailable)) }, cancelIntake: { _ in XCTFail("Preparing cancellation must drain off the caller"); return 9 },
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
      XCTAssertTrue(replacement.replacementCandidate)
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
      coordinator.cancelHandle(id: id, handle: replacement.handle)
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
      let work = IOSTestPrivateWork()
      let coordinator = IOSSigningRoundCoordinator(workEffects: IOSPrivateWorkEffects { _ in work }, retireRoot: { _ in },
        now: { 100 }, foreground: { true },
        acknowledge: { _, _ in XCTFail("Partial scanning must not acknowledge a request") },
        review: { _, _, _, _ in XCTFail("Partial scanning must not expose a review") },
        finish: { _, _, _, _, _, admit, _ in admit(); XCTFail("Partial scanning must not sign") },
        redisplay: { _, _, _, _, _ in XCTFail("Partial scanning must not publish a response") },
        frame: { _, _, _, _, _, _, _ in XCTFail("Partial scanning must not publish a frame") },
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
      XCTAssertEqual(work.pending.count, 1)
      XCTAssertEqual(owner.privateWork?.kind, VAULT_WORK_SIGNING_ROUND)

      let wipes = observedWipes { drainCompletion?(0) }
      XCTAssertTrue(wipes.contains(MemoryLayout<VaultNativeToken>.size))

      XCTAssertEqual(try! termination!.get()["status"] as? String, "closed")
      XCTAssertEqual(directCancels, 1)
      XCTAssertFalse(coordinator.hasOwner)
      XCTAssertFalse(owner.isCurrent)
      XCTAssertFalse(coordinator.hasCleanupFault)
      XCTAssertTrue(work.pending.isEmpty)
    }
  }

  func testSigningRoundScanningTerminationPreservesDrainFailure() {
    onMain {
      let id = String(repeating: "d", count: 64)
      var drainCompletion: ((UInt32) -> Void)?
      let gate = IOSVaultStorageGate()
      let owner = try! gate.reserveOwner()
      let coordinator = IOSSigningRoundCoordinator(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, retireRoot: { _ in },
        now: { 100 }, foreground: { true },
        acknowledge: { _, _ in XCTFail("Partial scanning must not acknowledge a request") },
        review: { _, _, _, _ in XCTFail("Partial scanning must not expose a review") },
        finish: { _, _, _, _, _, admit, _ in admit(); XCTFail("Partial scanning must not sign") },
        redisplay: { _, _, _, _, _ in XCTFail("Partial scanning must not publish a response") },
        frame: { _, _, _, _, _, _, _ in XCTFail("Partial scanning must not publish a frame") },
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
      let coordinator = IOSSigningRoundCoordinator(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, retireRoot: { _ in },
        now: { 100 }, foreground: { true },
        acknowledge: { _, completion in acknowledgement = completion },
        review: { _, _, _, _ in XCTFail("A cancelled preparation must not expose a review") },
        finish: { _, _, _, _, _, admit, _ in admit(); XCTFail("A cancelled preparation must not sign") },
        redisplay: { _, _, _, _, _ in XCTFail("A cancelled preparation must not publish a response") },
        frame: { _, _, _, _, _, _, _ in XCTFail("A cancelled preparation must not publish a frame") },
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
      coordinator.cancelHandle(id: id, handle: adopted.handle)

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

extension SharedSpendTests {
  private final class IndependentCancellationFixture {
    let test: SharedSpendTests
    let id = String(repeating: "a", count: 64)
    let gate = IOSVaultStorageGate()
    lazy var owner = try! gate.reserveOwner()
    var aliases = 0, reads = 0, approvals = 0, prepares = 0, commits = 0, aborts = 0
    let prepared: Bool
    var hidden: ((VaultRoundHiddenAcknowledgeResult) -> Void)?
    var candidate: ((VaultRoundPreparedResult) -> Void)?
    var drain: ((UInt32) -> Void)?
    var abort: ((VaultRoundAbortResult) -> Void)?
    init(_ test: SharedSpendTests, prepared: Bool = false) { self.test = test; self.prepared = prepared }
    lazy var rounds = IOSSigningRoundCoordinator(
      workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, retireRoot: { _ in },
      now: { 100 }, foreground: { true },
      acknowledge: { _, done in
        if self.reads == 0 { done(self.test.roundReviewed(12)) } else { self.hidden = done }
      },
      review: { _, _, _, done in self.reads += 1
        done(.success(self.test.roundReview(operationId: String(repeating: "ab", count: 32))))
      },
      finish: { _, _, _, _, _, admit, done in self.approvals += 1; admit()
        done(.success(self.test.roundReplay(12).response))
      },
      redisplay: { _, _, _, _, done in done(.success(self.test.roundFrames())) },
      frame: { _, _, _, _, _, _, done in done(.failure(.unavailable)) },
      cancelIntake: { _ in 4 }, drainIntake: { _, _, done in self.drain = done },
      concealRequest: { _ in 0 }, terminalCancel: { _ in 0 }, clearCamera: { _ in },
      makeAlias: { self.aliases += 1; return String(format: "%064llx", UInt64(self.aliases)) },
      event: { _ in }, preparedHandoff: prepared ? IOSSigningRoundCoordinator.PreparedHandoff(
        prepare: { _, done in self.prepares += 1
          if self.prepares == 1 { done(self.preparedResult()) } else { self.candidate = done }
        },
        review: { _, _, _, done in self.reads += 1
          done(.success(self.test.roundReview(operationId: String(repeating: "ab", count: 32))))
        },
        commit: { token, _, _, _, done in self.commits += 1
          let seed = withUnsafeBytes(of: token) { $0[0] }
          var result = VaultRoundCommitResult(); result.state = 2; result.review = token
          result.request_retire = self.test.token(seed &+ 1); result.terminal_cancel = self.test.token(seed &+ 2)
          done(result)
        },
        state: { _, _, _ in XCTFail("No lost receipt") },
        abort: { _, _, done in self.aborts += 1; self.abort = done },
        retire: { _, _, _, done in done(0) }) : nil)
    func preparedResult() -> VaultRoundPreparedResult {
      let native = test.roundReviewed(prepares == 1 ? 12 : 22, outcome: prepares == 1 ? 1 : 3)
      var result = VaultRoundPreparedResult()
      result.outcome = native.outcome; result.candidate = native.review
      result.request_retire = native.request_retire; result.terminal_cancel = native.terminal_cancel
      result.review_bytes = 1
      withUnsafeMutableBytes(of: &result.review_binding) { $0.initializeMemory(as: UInt8.self, repeating: 7) }
      return result
    }
    func signedPredecessor() {
      let first = try! rounds.adopt(id: id, begin: test.roundScan(10), storageOwner: owner).get()
      _ = rounds.acceptFrame(test.roundScan(10, state: 3, unique: 1, expected: 1), handle: first.handle)
      XCTAssertTrue(rounds.cameraStopped(handle: first.handle, result: test.roundHidden(11), completeCamera: { true }))
      var ready: [String: Any]?
      rounds.acknowledgeHidden(id: id, handle: first.handle) { ready = try? $0.get() }
      XCTAssertNotNil(ready); guard let ready else { return }
      var response: [String: Any]?
      rounds.finish(id: id, reviewId: ready["reviewId"] as! String, binding: ready["binding"] as! String) { response = try? $0.get() }
      XCTAssertNotNil(response); guard let response else { return }
      _ = try! rounds.concealResponse(id: id, displayId: response["displayId"] as! String).get()
      XCTAssertEqual(reads, 1); XCTAssertEqual(approvals, 1)
    }
    func replacement() -> String { try! rounds.adopt(id: id, begin: test.roundScan(20, state: 4), storageOwner: owner).get().handle }
    func preparing(_ alias: String, _ done: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void) {
      _ = rounds.acceptFrame(test.roundScan(20, state: 3, unique: 1, expected: 1), handle: alias)
      XCTAssertTrue(rounds.cameraStopped(handle: alias, result: test.roundHidden(21), completeCamera: { true }))
      rounds.acknowledgeHidden(id: id, handle: alias, completion: done)
    }
  }

  func testIndependentCancellationJoinsAutonomousInflightDrain() {
    onMain {
      for cameraFirst in [true, false] { for status: UInt32 in [0, 9] {
        let f = IndependentCancellationFixture(self); f.signedPredecessor()
        let alias = f.replacement(); var preparation: IOSVaultFailure?
        f.preparing(alias) { preparation = $0.failure }
        if cameraFirst { f.rounds.cancelHandle(id: f.id, handle: alias) }
        else { var refusal = VaultRoundHiddenAcknowledgeResult(); refusal.status = 33; f.hidden?(refusal) }
        var reply: [String: Any]?; var failure: IOSVaultFailure?
        f.rounds.cancelScan(id: f.id, handle: alias) { reply = try? $0.get(); failure = $0.failure }
        XCTAssertNil(reply); XCTAssertNil(failure); XCTAssertNil(preparation); XCTAssertNotNil(f.drain)
        XCTAssertFalse(f.rounds.canStart(id: f.id))
        if cameraFirst { f.hidden?(self.roundReviewed(22, outcome: 3)) }
        XCTAssertNil(reply, "Late native callback cannot finish the exact worker drain")
        f.drain?(status)
        if status == 9 {
          XCTAssertNil(reply); XCTAssertEqual(failure, .storage); XCTAssertEqual(preparation, .storage)
          XCTAssertTrue(f.rounds.hasCleanupFault)
        } else {
          XCTAssertEqual(reply?["status"] as? String, "revoked"); XCTAssertEqual(reply?["retained"] as? Bool, true)
          XCTAssertEqual(Set(reply?.keys.map { $0 } ?? []), ["version", "id", "status", "retained"])
          XCTAssertEqual(preparation, cameraFirst ? .cancelled : .rustStatus(33))
          var repeated: [String: Any]?
          f.rounds.cancelScan(id: f.id, handle: String(repeating: "f", count: 64)) { repeated = try? $0.get() }
          XCTAssertEqual(repeated?["retained"] as? Bool, false)
          f.rounds.cancelScan(id: f.id, handle: alias) { repeated = try? $0.get() }
          XCTAssertEqual(repeated?["status"] as? String, "absent"); XCTAssertEqual(repeated?["retained"] as? Bool, true)
          var display: [String: Any]?
          f.rounds.redisplayResponse(id: f.id) { display = try? $0.get() }
          XCTAssertNotNil(display)
          if let id = display?["displayId"] as? String { _ = try! f.rounds.concealResponse(id: f.id, displayId: id).get() }
          let fresh = f.replacement()
          f.rounds.cancelScan(id: f.id, handle: alias) { repeated = try? $0.get() }
          XCTAssertEqual(repeated?["retained"] as? Bool, false)
          f.rounds.cancelHandle(id: f.id, handle: fresh); f.drain?(0); f.rounds.terminate(id: f.id) { _ in }
        }
        XCTAssertEqual(f.reads, 1); XCTAssertEqual(f.approvals, 1)
      }}
    }
  }

  func testIndependentLatePreparedAbortReceiptControlsCancellation() {
    onMain { for failed in [false, true] {
      let f = IndependentCancellationFixture(self, prepared: true); f.signedPredecessor()
      let alias = f.replacement(); var preparation: IOSVaultFailure?
      f.preparing(alias) { preparation = $0.failure }; f.rounds.cancelHandle(id: f.id, handle: alias)
      var reply: [String: Any]?; var failure: IOSVaultFailure?
      f.rounds.cancelScan(id: f.id, handle: alias) { reply = try? $0.get(); failure = $0.failure }
      f.drain?(0); XCTAssertNil(reply); XCTAssertNil(failure); XCTAssertNil(preparation)
      f.candidate?(f.preparedResult()); XCTAssertEqual(f.aborts, 1)
      XCTAssertNil(reply, "Late candidate must drain its exact abort")
      var receipt = VaultRoundAbortResult(); receipt.status = failed ? 9 : 0; receipt.retained = failed ? 0 : 1
      f.abort?(receipt)
      if failed {
        XCTAssertNil(reply); XCTAssertEqual(failure, .storage); XCTAssertEqual(preparation, .storage)
        XCTAssertTrue(f.rounds.hasCleanupFault); XCTAssertFalse(f.owner.isCurrent)
      } else {
        XCTAssertNil(failure); XCTAssertEqual(preparation, .cancelled); XCTAssertEqual(reply?["retained"] as? Bool, true)
        XCTAssertTrue(f.rounds.canStart(id: f.id)); f.rounds.terminate(id: f.id) { _ in }
      }
      XCTAssertEqual(f.commits, 1); XCTAssertEqual(f.approvals, 1); XCTAssertEqual(f.reads, 1)
    }}
  }

  func testIndependentBridgeRevalidatesRevokedAndAbsentAfterCameraDrain() {
    onMain { for alreadyAborted in [false, true] { for storageFault in [false, true] {
      let f = IndependentCancellationFixture(self); f.signedPredecessor(); let alias = f.replacement()
      let bridge = VaultTests.signingBridgeFixture(f.rounds, ownerID: f.id, storageGate: f.gate)
      let peer = NativeBridgeTestMessenger(); peer.configure(bridge, presenter: nil); bridge.didBecomeActive()
      NativeBridgeTestMessenger.resumeReadiness(for: bridge)
      let presentation = Mirror(reflecting: bridge).children.first { $0.label == "scanPreviewPresentation" }!.value as! IOSScanPreviewPresentation
      let camera = IOSCameraAdmission(token: 1, viewId: 90, handle: alias, generation: 1, purpose: .requestReview)
      XCTAssertTrue(presentation.registerCameraWork(id: f.id, admission: camera))
      if alreadyAborted { f.rounds.cancelHandle(id: f.id, handle: alias); f.drain?(0) }
      var raw: Any?; var deliveries = 0
      peer.call("cancelSigningScan", arguments: ["version": 1, "id": f.id, "handle": alias]) { deliveries += 1; raw = $0 }
      if !alreadyAborted { f.drain?(0) }
      XCTAssertNil(raw, "Native success must wait for exact camera drain")
      XCTAssertEqual(deliveries, 0)
      if storageFault { f.gate.block() } else {
        var terminal: [String: Any]?; f.rounds.terminate(id: f.id) { terminal = try? $0.get() }
        XCTAssertEqual(terminal?["status"] as? String, "closed")
      }
      let stale = IOSCameraAdmission(token: camera.token, viewId: camera.viewId, handle: camera.handle,
        generation: camera.generation &+ 1, purpose: camera.purpose)
      bridge.scanPreviewCameraDrained(stale); XCTAssertNil(raw)
      XCTAssertEqual(deliveries, 0, "Stale drain must not deliver the fault or successful outcome")
      bridge.scanPreviewCameraDrained(camera)
      XCTAssertEqual(deliveries, 1)
      if storageFault { assertSharedSpendStorageFailure(raw, id: f.id) } else {
        let reply = raw as? [String: Any]
        XCTAssertEqual(reply?["id"] as? String, f.id); XCTAssertEqual(reply?["retained"] as? Bool, false)
        XCTAssertEqual(reply?["status"] as? String, alreadyAborted ? "absent" : "revoked")
        XCTAssertEqual(Set(reply?.keys.map { $0 } ?? []), ["version", "id", "status", "retained"])
      }
      XCTAssertEqual(f.approvals, 1); XCTAssertEqual(f.reads, 1)
    }}}
  }
}

extension SharedSpendTests {
  func testIndependentBridgePreservesLiveRetentionAndNativeDrainFailure() {
    onMain { for status: UInt32 in [0, 9] {
      let f = IndependentCancellationFixture(self); f.signedPredecessor(); let alias = f.replacement()
      let bridge = VaultTests.signingBridgeFixture(f.rounds, ownerID: f.id, storageGate: f.gate)
      let peer = NativeBridgeTestMessenger(); peer.configure(bridge, presenter: nil); bridge.didBecomeActive()
      NativeBridgeTestMessenger.resumeReadiness(for: bridge)
      let presentation = Mirror(reflecting: bridge).children.first { $0.label == "scanPreviewPresentation" }!.value as! IOSScanPreviewPresentation
      let camera = IOSCameraAdmission(token: 1, viewId: 90, handle: alias, generation: 1, purpose: .requestReview)
      XCTAssertTrue(presentation.registerCameraWork(id: f.id, admission: camera))
      var raw: Any?; var deliveries = 0
      peer.call("cancelSigningScan", arguments: ["version": 1, "id": f.id, "handle": alias]) {
        deliveries += 1; raw = $0
      }
      f.drain?(status)
      if status == 0 { XCTAssertNil(raw); XCTAssertEqual(deliveries, 0) }
      else { assertSharedSpendStorageFailure(raw, id: f.id); XCTAssertEqual(deliveries, 1) }
      let beforeCameraDrain = raw as? [String: Any]
      bridge.scanPreviewCameraDrained(camera)
      XCTAssertEqual(deliveries, 1)
      if status == 0 {
        XCTAssertEqual((raw as? [String: Any])?["retained"] as? Bool, true)
        XCTAssertTrue(f.owner.isCurrent)
        f.rounds.terminate(id: f.id) { _ in }
      } else {
        assertSharedSpendStorageFailure(raw, id: f.id)
        if let beforeCameraDrain, let afterCameraDrain = raw as? [String: Any] {
          XCTAssertEqual(NSDictionary(dictionary: beforeCameraDrain), NSDictionary(dictionary: afterCameraDrain))
        } else { XCTFail("The same exact typed failure must remain before and after camera drain") }
      }
      XCTAssertEqual(f.approvals, 1); XCTAssertEqual(f.reads, 1)
    }}
  }
}

extension SharedSpendTests {
  private func assertSharedSpendStorageFailure(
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
