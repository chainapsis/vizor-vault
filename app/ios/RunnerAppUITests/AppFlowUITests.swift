import XCTest
import UIKit
import CryptoKit
import Darwin

private final class DarwinSignal {
  let expectation: XCTestExpectation
  private let name: CFString

  init(test: XCTestCase, name: String) {
    expectation = test.expectation(description: name)
    self.name = name as CFString
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
      Unmanaged.passUnretained(self).toOpaque(), { _, observer, _, _, _ in
        guard let observer else { return }
        Unmanaged<DarwinSignal>.fromOpaque(observer).takeUnretainedValue().expectation.fulfill()
      }, self.name, nil, .deliverImmediately)
  }

  deinit {
    CFNotificationCenterRemoveObserver(CFNotificationCenterGetDarwinNotifyCenter(),
      Unmanaged.passUnretained(self).toOpaque(), CFNotificationName(name), nil)
  }

  static func post(_ name: String) {
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
      CFNotificationName(name as CFString), nil, nil, true)
  }
}

final class AppFlowUITests: XCTestCase {
  private struct ExpectedOutput {
    let amount: Int64
    let address: String
  }

  private struct ExpectedFlow {
    let input: Int64
    let recipients: [ExpectedOutput]
    let fee: Int64
    let change: Int64
    let changeAddress: String
    let expiryHeight: Int64
  }

  private var app: XCUIApplication!
  private var nativeProducerLaunchAuthorized = false
  private var isCurrentSharedPairingTest: Bool {
    name.contains("testCurrentSharedPairingOrdinaryFlow")
      || name.contains("testCurrentCorePairingSigningFlow")
  }
  private var isCanonicalPairedTest: Bool {
    name.contains("testCanonicalPairedSigningRoundFlow")
  }
  private var isNativeProducerTest: Bool {
    name.contains("testNativeProducerSigningProfiles") || name.contains("testNativeCorpusSigningProfiles")
      || name.contains("testNativeImmediateSigningProfiles")
  }
  private var sharedRouteCase: String? {
    guard name.contains("testSharedTransparentRouteFlow") else { return nil }
    let value = ProcessInfo.processInfo.environment["SEAL_SHARED_ROUTE_CASE"]
    let allowed = [
      "linked-ordinary-shielded-parent-testnet",
      "linked-ordinary-transparent-parent-testnet",
      "ordinary-transparent-external-testnet",
      "shield-ephemeral-testnet",
    ]
    precondition(value != nil && allowed.contains(value!))
    return value
  }
  private var iosIntakeFaultCase: String? {
    if name.contains("testIOSIntakeFaultWrongAccount") { return "wrong-account" }
    if name.contains("testIOSIntakeFaultWrongNetwork") { return "wrong-network" }
    if name.contains("testIOSIntakeFaultMalformed") { return "malformed" }
    if name.contains("testIOSIntakeFaultValidReviewCancel") { return "valid-review-cancel" }
    return nil
  }
  private var isIOSSourcePartBoundaryTest: Bool {
    name.contains("testIOSSourcePartBoundaryRecovery")
  }

  private var isIOSIntakeBudgetTest: Bool {
    name.contains("testIOSIntakeBudgetRecovery")
  }

  private var isIOSByteBoundaryTest: Bool {
    name.contains("testIOSByteBoundaryRecovery")
  }
  private var iosSigningFaultCase: String? {
    if name.contains("testIOSSigningFaultCameraPermissionDenied") {
      return "camera_permission_denied"
    }
    if name.contains("testIOSSigningFaultConsumedLeaseReplay") {
      return "consumed_lease_replay"
    }
    return nil
  }
  private var isIOSSigningFaultBatch: Bool { name.contains("testIOSSigningFaultBatch") }
  private var signingRoundProfile: String? {
    if name.contains("testCanonicalSigningRoundOrdinaryReplay") ||
        name.contains("testCanonicalSigningRoundReviewBackgroundDrain") ||
        name.contains("testCanonicalSigningRoundRetainedResponseBackgroundDrain") {
      return "ordinary"
    }
    if name.contains("testCanonicalSigningRoundTwoRoundContinuation") { return "two-round" }
    if name.contains("testCanonicalSigningRoundHiddenContextLifecycle") {
      return "hidden-context"
    }
    return nil
  }
  private var signingRoundLifecycleCase: String? {
    if name.contains("testCanonicalSigningRoundReviewBackgroundDrain") { return "review" }
    if name.contains("testCanonicalSigningRoundRetainedResponseBackgroundDrain") {
      return "retained-response"
    }
    if name.contains("testCanonicalSigningRoundHiddenContextLifecycle") {
      return "hidden-context"
    }
    return nil
  }
  private struct NativeCorpusOutput: Decodable {
    let address: String
    let amountZat: Int64
    let pool: String
    let role: String
    let memoHex: String
    let memoKind: String
    enum CodingKeys: String, CodingKey {
      case address, pool, role
      case amountZat = "amount_zat", memoHex = "memo_hex", memoKind = "memo_kind"
    }
  }
  private struct NativeCorpusReview: Decodable {
    struct Input: Decodable {
      let pool: String
      let valueZat: Int64
      let authorization: String
      enum CodingKeys: String, CodingKey {
        case pool, authorization
        case valueZat = "value_zat"
      }
    }
    struct PoolBalance: Decodable {
      let pool: String
      let inputZat: Int64
      let outputZat: Int64
      enum CodingKeys: String, CodingKey {
        case pool
        case inputZat = "input_zat", outputZat = "output_zat"
      }
    }
    let network: String
    let schemaVersion: Int
    let externalPaymentZat: Int64
    let externalDebitZat: Int64
    let feeZat: Int64
    let expiryHeight: Int
    let inputs: [Input]
    let outputs: [NativeCorpusOutput]
    let poolBalances: [PoolBalance]
    enum CodingKeys: String, CodingKey {
      case network, inputs, outputs
      case schemaVersion = "schema_version", externalPaymentZat = "external_payment_zat"
      case externalDebitZat = "external_debit_zat", feeZat = "fee_zat"
      case expiryHeight = "expiry_height"
      case poolBalances = "pool_balances"
    }
  }
  private struct NativeCorpusCase: Decodable {
    let profile: String
    let network: String
    let manifestSha256: String
    let review: NativeCorpusReview
  }
  private struct NativeCorpusDescriptor: Decodable {
    let schema: String
    let network: String
    let indexSha256: String
    let cases: [NativeCorpusCase]
  }
  private struct CurrentSharedExpectedReview: Decodable {
    struct Output: Decodable {
      let outputIndex: Int
      let role: String
      let amountZat: Int64
      let address: String
      let pool: String
    }
    struct Display: Decodable {
      let accountIndex: Int
      let accountName: String
      let intent: String
      let amountZat: Int64
      let externalPaymentZat: Int64
      let feeZat: Int64
      let externalDebitZat: Int64
      let payments: [Output]
      let ownedOutputs: [Output]
    }
    struct Review: Decodable {
      struct Scope: Decodable { let kind: String }
      struct Input: Decodable {
        let pool: String
        let actionIndex: Int
        let valueZat: Int64
        let authorization: String
        enum CodingKeys: String, CodingKey {
          case pool, authorization
          case actionIndex = "action_index"
          case valueZat = "value_zat"
        }
      }
      struct Output: Decodable {
        let role: String
        let amountZat: Int64
        let address: String?
        let pool: String
        let addressKind: String?
        let receiverKind: String?
        let memoKind: String?
        enum CodingKeys: String, CodingKey {
          case role, address, pool
          case amountZat = "amount_zat"
          case addressKind = "address_kind"
          case receiverKind = "receiver_kind"
          case memoKind = "memo_kind"
        }
      }
      struct Signature: Decodable {
        let pool: String
        let actionIndex: Int
        enum CodingKeys: String, CodingKey {
          case pool
          case actionIndex = "action_index"
        }
      }
      let transactionVersion: Int?
      let scope: Scope?
      let inputs: [Input]?
      let outputs: [Output]
      let feeZat: Int64
      let conventionalFeeZat: Int64?
      let feeOverpayZat: Int64?
      let externalPaymentZat: Int64
      let externalDebitZat: Int64
      let requiredSignatures: [Signature]?
      enum CodingKeys: String, CodingKey {
        case scope, inputs, outputs
        case transactionVersion = "transaction_version"
        case feeZat = "fee_zat"
        case conventionalFeeZat = "conventional_fee_zat"
        case feeOverpayZat = "fee_overpay_zat"
        case externalPaymentZat = "external_payment_zat"
        case externalDebitZat = "external_debit_zat"
        case requiredSignatures = "required_signatures"
      }
    }
    let schema: String
    let caseName: String
    let network: String
    let review: Review
    let display: Display
    enum CodingKeys: String, CodingKey {
      case schema, network, review, display
      case caseName = "case"
    }
  }
  private struct CurrentSharedUIOracle {
    let expected: CurrentSharedExpectedReview
    let requestSha256: String
    let handoffSha256: String
  }
  private struct CurrentSharedSnapshotNode {
    let isStaticText: Bool
    let isScrollView: Bool
    let label: String
    let frame: CGRect
  }
  private static let nativeCorpusDescriptor: NativeCorpusDescriptor? = {
    guard let text = ProcessInfo.processInfo.environment["SEAL_NATIVE_CORPUS_UI_DESCRIPTOR"] else { return nil }
    let data = Data(text.utf8)
    precondition((1...(96 * 1024)).contains(data.count))
    let descriptor = try! JSONDecoder().decode(NativeCorpusDescriptor.self, from: data)
    let cases: [String]
    switch (descriptor.schema, descriptor.network) {
    case ("seal.ios-native-corpus-ui.v1", "mainnet"):
      cases = ["mainnet-ordinary", "mainnet-self-payment", "mainnet-maximum-no-change"]
    case ("seal.ios-native-corpus-ui.v1", "testnet"):
      cases = ["testnet-ordinary", "testnet-self-payment", "testnet-maximum-no-change"]
    case ("seal.ios-native-immediate-ui.v1", "mainnet"):
      cases = ["main-immediate-3", "main-immediate-17"]
    case ("seal.ios-native-immediate-ui.v1", "testnet"):
      cases = ["test-immediate-3", "test-immediate-17"]
    default: preconditionFailure("Invalid native corpus family or network")
    }
    let index = descriptor.schema == "seal.ios-native-immediate-ui.v1"
      ? "4138c8c78fcf503587eb33f86f3a621c71c5451b6f202d4338543cd675a48dd3"
      : "0436541e25f564876d69d10e9cd358101f277d2fa15f00270cabc13b88032b40"
    precondition(descriptor.indexSha256 == index
      && descriptor.cases.map(\.profile) == cases)
    for item in descriptor.cases {
      precondition(item.network == descriptor.network && item.review.network == descriptor.network
        && item.manifestSha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil
        && item.review.schemaVersion == 2 && (1...2).contains(item.review.outputs.count)
        && item.review.outputs.allSatisfy {
          ["external_payment", "owned_external_payment", "owned_internal"].contains($0.role)
            && ["orchard", "ironwood"].contains($0.pool) && $0.amountZat > 0 && $0.memoKind == "empty"
        })
    }
    return descriptor
  }()
  private static var nativeProducerProfiles: [String] {
    guard let nativeCorpusDescriptor else {
      preconditionFailure("Native-producer UI descriptor is required")
    }
    return nativeCorpusDescriptor.cases.map(\.profile)
  }
  private var twoAppNamespace: String? {
    guard let value = ProcessInfo.processInfo.environment["SEAL_TWO_APP_NAMESPACE"] else { return nil }
    precondition(value.count == 16 &&
      value.allSatisfy({ ("0"..."9").contains(String($0)) || ("a"..."f").contains(String($0)) }),
      "Invalid SEAL_TWO_APP_NAMESPACE")
    return value
  }
  private var multipleRecipient: Bool {
    ProcessInfo.processInfo.environment["SEAL_SIGNING_PROFILE"] == "multiple_recipient_v1"
  }
  private var independentBatch: Bool {
    ProcessInfo.processInfo.environment["SEAL_SIGNING_PROFILE"] == "independent_transaction_batch_v1"
  }

  private func amount(_ value: Int64) -> String {
    String(format: "%lld.%08lld ZEC", value / 100_000_000, value % 100_000_000)
  }

  private func semanticAmount(_ value: Int64) -> String {
    let whole = value / 100_000_000
    let remainder = value % 100_000_000
    if remainder == 0 { return "\(whole) ZEC" }
    var fraction = String(format: "%08lld", remainder)
    while fraction.last == "0" { fraction.removeLast() }
    return "\(whole).\(fraction) ZEC"
  }

  private func verifyTransactionValueFlow(
    _ expected: ExpectedFlow,
    sharedFields: Bool = true,
    includeDecisionTotal: Bool = true,
    capturePrefix: String? = nil
  ) {
    if sharedFields {
      reveal("From Account 0, selected input \(semanticAmount(expected.input)), input pool Ironwood")
    }
    for (index, recipient) in expected.recipients.enumerated() {
      let role = expected.recipients.count == 1 ? "To recipient" : "Recipient \(index + 1)"
      let summary = "\(role), \(semanticAmount(recipient.amount))"
      reveal(summary)
      if expected.recipients.count > 1 && index > 0 { tap(summary) }
      if sharedFields && index == 0 { reveal("Recipient output, Ironwood") }
      reveal("Full address, \(recipient.address)")
      if index == 0, let capturePrefix {
        recordDesignScreen("\(capturePrefix)-recipient-detail.png")
      }
    }
    if sharedFields { reveal("Network fee, \(semanticAmount(expected.fee))") }
    reveal("Change retained, \(semanticAmount(expected.change))")
    reveal("Back to Account 0 · verified by this phone")
    reveal("Change output, Ironwood")
    reveal("Full address, \(expected.changeAddress)")
    if sharedFields {
      tap("Details for support")
      reveal("Expires at block")
      reveal(String(expected.expiryHeight))
    }
    if includeDecisionTotal {
      reveal("Total leaving Account 0")
      let expectedTotal = "Total leaving Account 0\n" + semanticAmount(
        expected.recipients.reduce(0) { $0 + $1.amount } + expected.fee
      )
      XCTAssertEqual(element("Total leaving Account 0").label, expectedTotal)
    }
  }

  private func multipleRecipientFlow() -> ExpectedFlow {
    let recipients = [
      ExpectedOutput(
        amount: 100_000,
        address: "utest1synx0adsrnsph3m9rtxkv5tqlllcncaddn7nkutp0u360r0m0t8w5ehzgqhe4z3ys67aqnzkxrx0hsg7zggy3z2w73qvuy05rukd64gj"
      ),
      ExpectedOutput(
        amount: 120_000,
        address: "utest1p5jzj3xznpl0u5kh9p4qr99eferczlyz0js22xke9syj4dnctjy8c4anklu56sez0sdzegglh8jwstzkmh22hvrksmsask43hvt5nqua"
      ),
      ExpectedOutput(
        amount: 110_000,
        address: "utest1ssd8ujnd50cpxkr4enswv98sstcq3tm5rmcf7gu5qyyu509hln8amdgyzkcpx2p88nm05hgusqlax698hsm732rdskujz9k62cwyhzm8"
      ),
      ExpectedOutput(
        amount: 130_000,
        address: "utest1qhu8xk2vxvy0tx82sa5knul6yp3vhztgwm6nuw5vcd0kl32cy8m6kzus33tfd43ekna4a39t9rdtmwuh9464e79c8fkle35we5d9pzap"
      ),
    ]
    return ExpectedFlow(
      input: 1_000_000,
      recipients: recipients,
      fee: 25_000,
      change: 515_000,
      changeAddress: "utest1ha8pvk7kvp75ucl8skheqsvka4wjzdhx9dz2qtmg4qu66lsh77eugyqp5pxqvv6z0ed77qfel0jld456znzktzz2lsqrk2thwya3rkg3",
      expiryHeight: 10_000_040
    )
  }

  private func independentBatchFlows() -> [ExpectedFlow] {
    let addresses = [
      "utest1synx0adsrnsph3m9rtxkv5tqlllcncaddn7nkutp0u360r0m0t8w5ehzgqhe4z3ys67aqnzkxrx0hsg7zggy3z2w73qvuy05rukd64gj",
      "utest1ssd8ujnd50cpxkr4enswv98sstcq3tm5rmcf7gu5qyyu509hln8amdgyzkcpx2p88nm05hgusqlax698hsm732rdskujz9k62cwyhzm8",
      "utest1p5jzj3xznpl0u5kh9p4qr99eferczlyz0js22xke9syj4dnctjy8c4anklu56sez0sdzegglh8jwstzkmh22hvrksmsask43hvt5nqua",
    ]
    let changeAddresses = [
      "utest1ha8pvk7kvp75ucl8skheqsvka4wjzdhx9dz2qtmg4qu66lsh77eugyqp5pxqvv6z0ed77qfel0jld456znzktzz2lsqrk2thwya3rkg3",
      "utest1rm44uawkfepqfkxnm4puhy7u3tp7acxx5u6s04gy3hx4zprggm7eltcc6ma0jsa650rx8lep636ugxqlte5cvlp23lhn8g9ujvcc8wec",
      "utest1nvfsmvtxm68pm85rw8nxrhfzufc5janhrldxwyk8gqaw8c2ev9wjqxay5p7d67gcdanqvuj0gffn8qa5n4tgs503p6zkq4hfv5l2trkv",
    ]
    let amounts: [Int64] = [200_000, 350_000, 100_000]
    let changes: [Int64] = [790_000, 640_000, 890_000]
    return (0..<3).map { index in
      return ExpectedFlow(
        input: 1_000_000,
        recipients: [ExpectedOutput(
          amount: amounts[index],
          address: addresses[index]
        )],
        fee: 10_000,
        change: changes[index],
        changeAddress: changeAddresses[index],
        expiryHeight: 10_000_040
      )
    }
  }
  override func setUpWithError() throws {
    continueAfterFailure = false
    app = XCUIApplication(bundleIdentifier: "com.chainapsis.seal.e2e")
    app.launchArguments = ["--seal-app-e2e"]
    if name.contains("testSharedSpendV2SigningFlow") {
      app.launchArguments += ["--seal-ordinary-viewing-e2e"]
    }
    if let signingRoundProfile {
      app.launchArguments += ["--seal-signing-round-e2e", signingRoundProfile]
    }
    if let signingRoundLifecycleCase {
      app.launchArguments += ["--seal-signing-round-lifecycle-e2e", signingRoundLifecycleCase]
    }
    if name.contains("testPassphraseWalletNativeFlow") {
      app.launchArguments += ["--seal-passphrase-e2e"]
    }
    if name.contains("testSuccessfulCreationModeRestartAndRestore") {
      app.launchArguments += ["--seal-create-mode-e2e"]
      for key in ["SEAL_IOS_CREATION_RUN_ID", "SEAL_IOS_CREATION_NONCE"] {
        let value = try XCTUnwrap(ProcessInfo.processInfo.environment[key])
        guard value.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
          throw NSError(domain: "CreationModeTestSelection", code: 1)
        }
        app.launchEnvironment[key] = value
      }
    }
    if name.contains("testSuccessfulDiceCreationWithPublicUIAdapter") {
      app.launchArguments += ["--seal-dice-create-e2e"]
      for key in ["SEAL_IOS_DICE_RUN_ID", "SEAL_IOS_DICE_NONCE"] {
        let value = try XCTUnwrap(ProcessInfo.processInfo.environment[key])
        guard value.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
          throw NSError(domain: "DiceCreationTestSelection", code: 1)
        }
        app.launchEnvironment[key] = value
      }
    }
    if let iosIntakeFaultCase {
      app.launchArguments += ["--seal-ios-intake-fault-e2e", iosIntakeFaultCase]
    }
    if let sharedRouteCase {
      app.launchArguments += ["--seal-shared-route-e2e", sharedRouteCase]
    }
    if isIOSSourcePartBoundaryTest {
      app.launchArguments += ["--seal-ios-source-parts-e2e"]
    }
    if isIOSIntakeBudgetTest {
      app.launchArguments += ["--seal-ios-intake-budget-e2e"]
    }
    if isIOSByteBoundaryTest {
      app.launchArguments += ["--seal-ios-byte-boundaries-e2e"]
    }
    if let iosSigningFaultCase {
      let valid = [
        "camera_permission_denied", "review_auth_denied", "sign_auth_denied",
        "background_held_sign_completion", "expired_held_sign_completion",
        "custody_missing_at_sign", "custody_corrupt_at_sign",
        "response_render_rejected", "consumed_lease_replay",
      ]
      guard valid.contains(iosSigningFaultCase),
            let runId = ProcessInfo.processInfo.environment["SEAL_IOS_SIGNING_FAULT_RUN_ID"],
            let nonce = ProcessInfo.processInfo.environment["SEAL_IOS_SIGNING_FAULT_NONCE"],
            runId.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
            nonce.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
        throw NSError(domain: "IOSSigningFaultSelection", code: 1)
      }
      app.launchArguments += ["--seal-ios-signing-fault-e2e", iosSigningFaultCase]
      app.launchEnvironment["SEAL_IOS_SIGNING_FAULT_RUN_ID"] = runId
      app.launchEnvironment["SEAL_IOS_SIGNING_FAULT_NONCE"] = nonce
    }
    if name.contains("testAccountNameAndQrPresentationLifetime") ||
       name.contains("testColdLaunchViewingLifetime") {
      app.launchArguments += ["--seal-presentation-preferences-e2e", "--seal-presentation-fresh"]
    }
    if isNativeProducerTest {
      let selectedSchema = name.contains("testNativeImmediateSigningProfiles")
        ? "seal.ios-native-immediate-ui.v1"
        : name.contains("testNativeCorpusSigningProfiles") ? "seal.ios-native-corpus-ui.v1" : nil
      guard Self.nativeCorpusDescriptor?.schema == selectedSchema else {
        throw NSError(domain: "NativeCorpusTestSelection", code: 1)
      }
      let runId = try XCTUnwrap(ProcessInfo.processInfo.environment["SEAL_NATIVE_PRODUCER_RUN_ID"])
      let nonce = try XCTUnwrap(ProcessInfo.processInfo.environment["SEAL_NATIVE_PRODUCER_RUNTIME_NONCE"])
      guard nonce.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
        throw NSError(domain: "NativeProducerRuntimeNonce", code: 1)
      }
      app.launchEnvironment["SEAL_NATIVE_PRODUCER_RUN_ID"] = runId
      app.launchEnvironment["SEAL_NATIVE_PRODUCER_RUNTIME_NONCE"] = nonce
      app.launchArguments += ["--seal-native-producer-profile", Self.nativeProducerProfiles[0]]
      try awaitNativeProducerHostVerification(runId)
      nativeProducerLaunchAuthorized = true
    }
    if isCurrentSharedPairingTest {
      let namespace = try XCTUnwrap(ProcessInfo.processInfo.environment["SEAL_CURRENT_SHARED_NAMESPACE"])
      let runId = try XCTUnwrap(ProcessInfo.processInfo.environment["SEAL_CURRENT_SHARED_RUN_ID"])
      let network = try XCTUnwrap(ProcessInfo.processInfo.environment["SEAL_CURRENT_SHARED_NETWORK"])
      let profile = try currentSharedProfile()
      let sources = try currentSharedSourceEnvironment()
      guard namespace.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil,
            runId.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
            ["mainnet", "testnet"].contains(network) else {
        throw NSError(domain: "CurrentSharedPairing", code: 1)
      }
      app.launchArguments += ["--seal-current-shared-pairing", namespace]
      app.launchEnvironment["SEAL_CURRENT_SHARED_RUN_ID"] = runId
      app.launchEnvironment["SEAL_CURRENT_SHARED_PROFILE"] = profile
      try prepareCurrentSharedUIBridge(namespace: namespace, runId: runId,
                                       network: network, profile: profile, sources: sources)
      try awaitNativeProducerHostVerification(runId)
    }
    if isCanonicalPairedTest {
      let environment = ProcessInfo.processInfo.environment
      let namespace = try XCTUnwrap(environment["SEAL_CANONICAL_PAIRED_NAMESPACE"])
      let root = try XCTUnwrap(environment["SEAL_CANONICAL_PAIRED_ROOT"])
      let runId = try XCTUnwrap(environment["SEAL_CANONICAL_PAIRED_RUN_ID"])
      let network = try XCTUnwrap(environment["SEAL_CANONICAL_PAIRED_NETWORK"])
      guard namespace.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil,
            runId.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
            ["mainnet", "testnet"].contains(network), root.hasSuffix("/seal-canonical-paired/\(namespace)")
      else { throw NSError(domain: "CanonicalPairedSelection", code: 1) }
      app.launchArguments += ["--seal-canonical-paired", namespace]
      for name in ["RUN_ID", "NETWORK", "ROOT", "VAULT_COMMIT", "VAULT_TREE",
                   "COMPANION_COMMIT", "COMPANION_TREE"] {
        app.launchEnvironment["SEAL_CANONICAL_PAIRED_\(name)"] = try XCTUnwrap(
          environment["SEAL_CANONICAL_PAIRED_\(name)"])
      }
    }
    if name.contains("testNetworkAdoptionFlow") {
      let network = try XCTUnwrap(ProcessInfo.processInfo.environment["SEAL_ADOPTION_NETWORK"])
      guard ["mainnet", "testnet"].contains(network) else {
        throw NSError(domain: "NetworkAdoptionE2E", code: 1)
      }
      app.launchArguments += ["--seal-network-adoption-e2e", "--seal-adoption-scenario",
                              network == "mainnet" ? "consent-cancel" : "reverse"]
    }
    if let twoAppNamespace {
      app.launchArguments += ["--seal-two-app-e2e", twoAppNamespace]
    } else if multipleRecipient {
      app.launchArguments += ["--seal-multiple-recipient-e2e"]
    } else if independentBatch {
      app.launchArguments += ["--seal-independent-batch-e2e"]
    }
    if isIOSSigningFaultBatch { return }
    allowOwnedCameraPromptIfPresent()
    app.launch()
    if isCurrentSharedPairingTest {
      let runId = try XCTUnwrap(ProcessInfo.processInfo.environment["SEAL_CURRENT_SHARED_RUN_ID"])
      try awaitNativeProducerHostVerification(
        currentSharedSha256(Data(("current-shared-runtime:" + runId).utf8)))
    }
  }

  private func runTwoAppDynamicOrdinarySigningRoundTrip(namespace: String) throws {
    let signalPrefix = "com.chainapsis.seal.two-app.\(namespace)."
    tap("Create a wallet")
    for label in ["Use a dedicated phone", "Install current OS updates", "Turn off radios", "Prepare a private space"] { tap(label) }
    tap("Check device protection")
    tap("Inspect protection")
    restoreFixture()

    let ready = DarwinSignal(test: self, name: signalPrefix + "ready-written")
    DarwinSignal.post(signalPrefix + "ready")
    wait(for: [ready.expectation], timeout: 10)

    for _ in 0..<6 { app.swipeDown() }
    recordDesignScreen("two-app-home-before-signing.png")
    tap("Scan request")
    wait("Review before you sign")
    recordDesignScreen("two-app-scan-handoff.png")
    tap("Start scan")
    allowCameraIfPrompted()
    authenticate("Allow")
    wait("Review payment")
    recordDesignScreen("two-app-dynamic-review-top.png")
    for label in ["From Account 0", "To recipient", "Network fee", "Change retained",
                  "Expiry height", "Technical bindings", "Total leaving Account 0"] {
      reveal(label)
    }
    tap("Memo")
    reveal("Memo contents")
    let reviewScreenshot = XCTAttachment(screenshot: app.screenshot())
    reviewScreenshot.name = "two-app-dynamic-review.png"
    reviewScreenshot.lifetime = .keepAlways
    add(reviewScreenshot)

    let handoff = DarwinSignal(test: self, name: signalPrefix + "handoff-accepted")
    holdApproval()
    authenticate("Allow")
    wait("Signed response")
    let qr = "Signed response QR frame 1 of 1. Scan with your wallet app."
    reveal(qr)
    let screenshot = XCTAttachment(screenshot: app.screenshot())
    screenshot.name = "two-app-signed-response.png"
    screenshot.lifetime = .keepAlways
    add(screenshot)

    let visible = DarwinSignal(test: self, name: signalPrefix + "response-visible-written")
    DarwinSignal.post(signalPrefix + "response-visible")
    wait(for: [visible.expectation], timeout: 10)
    wait(for: [handoff.expectation], timeout: 118)

    tap("My wallet scanned it")
    wait("Signed locally")
    recordDesignScreen("two-app-signed-locally.png")
    XCTAssertFalse(element(qr).exists)
    tap("Back to home")
    waitForLockedHome()
    recordDesignScreen("two-app-home-after-signing.png")

    let completed = DarwinSignal(test: self, name: signalPrefix + "complete-written")
    DarwinSignal.post(signalPrefix + "complete")
    wait(for: [completed.expectation], timeout: 10)
  }

  private func recordDesignScreen(_ name: String) {
    let screenshot = XCTAttachment(screenshot: app.screenshot())
    screenshot.name = name
    screenshot.lifetime = .keepAlways
    add(screenshot)
  }

  override func record(_ issue: XCTIssue) {
    if (isNativeProducerTest && nativeProducerLaunchAuthorized || isCurrentSharedPairingTest
        || isCanonicalPairedTest
        || name.contains("testSharedTransparentRouteFlow")),
       let app, app.state == .runningForeground {
      let screenshot = XCTAttachment(screenshot: app.screenshot())
      screenshot.name = "native-producer-failure.png"
      screenshot.lifetime = .keepAlways
      add(screenshot)
      let hierarchy = XCTAttachment(string: app.debugDescription)
      hierarchy.name = "native-producer-failure-accessibility.txt"
      hierarchy.lifetime = .keepAlways
      add(hierarchy)
    }
    super.record(issue)
  }

  func testSharedSpendV2SigningFlow() throws {
    tap("Create a wallet")
    for label in ["Use a dedicated phone", "Install current OS updates", "Turn off radios", "Prepare a private space"] {
      tap(label)
    }
    tap("Check device protection")
    tap("Inspect protection")
    restoreFixture()

    // First owner: review uses the process viewing identity. The fresh read is
    // denied only after the deliberate signing gesture.
    tap("Scan request")
    allowCameraIfPrompted()
    wait("Review payment")
    XCTAssertFalse(app.alerts["Synthetic key access"].exists)
    slideToSign()
    authenticate("Deny")
    wait("Signing stopped. Scan a new request when you are ready.")
    tap("Try again")

    // Second owner: background cancellation wins while a delayed synthetic
    // authorization is still pending. Its later success must be ignored.
    wait("Review payment")
    XCTAssertFalse(app.alerts["Synthetic key access"].exists)
    slideToSign()
    authenticate("Allow after delay")
    XCUIDevice.shared.press(.home)
    Thread.sleep(forTimeInterval: 2.2)
    app.activate()
    waitForLockedHome()

    // Third owner: review remains viewing-only. One fresh protected read after
    // Slide revalidates and signs the exact request.
    tap("Scan request")
    wait("Review payment")
    XCTAssertFalse(app.alerts["Synthetic key access"].exists)
    verifyTransactionValueFlow(ExpectedFlow(
      input: 1_000_000,
      recipients: [ExpectedOutput(
        amount: 200_000,
        address: "utest1synx0adsrnsph3m9rtxkv5tqlllcncaddn7nkutp0u360r0m0t8w5ehzgqhe4z3ys67aqnzkxrx0hsg7zggy3z2w73qvuy05rukd64gj"
      )],
      fee: 10_000,
      change: 790_000,
      changeAddress: "utest1ha8pvk7kvp75ucl8skheqsvka4wjzdhx9dz2qtmg4qu66lsh77eugyqp5pxqvv6z0ed77qfel0jld456znzktzz2lsqrk2thwya3rkg3",
      expiryHeight: 10_000_040
    ))
    recordDesignScreen("shared-spend-v2-review.png")
    slideToSign()
    authenticate("Allow")
    wait("Show to your wallet app")
    let response = app.images.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Signed response QR frame ")
    ).firstMatch
    XCTAssertTrue(response.waitForExistence(timeout: 15), "Missing shared-spend response QR")
    let screenshot = XCTAttachment(screenshot: app.screenshot())
    screenshot.name = "shared-spend-v2-response.png"
    screenshot.lifetime = .keepAlways
    add(screenshot)
    tap("My wallet scanned it")
    waitForLockedHome()
  }

  func testCanonicalSigningRoundOrdinaryReplay() throws {
    prepareCanonicalSigningRoundWallet()

    tap("Scan request")
    allowCameraIfPrompted()
    wait("Review payment")
    XCTAssertFalse(app.alerts["Synthetic key access"].exists)
    slideToSign()
    authenticate("Allow")
    captureCanonicalSigningRoundResponse(
      profile: "signing-round-ordinary", suffix: "signed-response")

    // Product Done conceals the visible QR while retaining the native logical
    // owner. Scanning the same request must replay without another sign/read.
    tap("My wallet scanned it")
    waitForLockedHome()
    tap("Scan request")
    captureCanonicalSigningRoundResponse(
      profile: "signing-round-ordinary", suffix: "replay-response")
    XCTAssertFalse(app.alerts["Synthetic key access"].exists)
    // Deliberately leave the replay unacknowledged. Cleanup belongs to test
    // process teardown, not a second product action in this lane.
  }

  func testCanonicalSigningRoundReviewBackgroundDrain() throws {
    prepareCanonicalSigningRoundWallet()

    tap("Scan request")
    allowCameraIfPrompted()
    wait("Review payment")
    XCTAssertFalse(app.alerts["Synthetic key access"].exists)

    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) ||
      app.state == .runningBackgroundSuspended)
    app.activate()
    waitForLockedHome()
    XCTAssertFalse(app.alerts["Synthetic key access"].exists)
  }

  func testCanonicalSigningRoundRetainedResponseBackgroundDrain() throws {
    prepareCanonicalSigningRoundWallet()

    tap("Scan request")
    allowCameraIfPrompted()
    wait("Review payment")
    XCTAssertFalse(app.alerts["Synthetic key access"].exists)
    slideToSign()
    authenticate("Allow")
    captureCanonicalSigningRoundResponse(
      profile: "signing-round-ordinary", suffix: "lifecycle-signed-response")
    tap("My wallet scanned it")
    waitForLockedHome()

    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) ||
      app.state == .runningBackgroundSuspended)
    app.activate()
    waitForLockedHome()
    XCTAssertFalse(app.alerts["Synthetic key access"].exists)
  }

  func testCanonicalSigningRoundTwoRoundContinuation() throws {
    prepareCanonicalSigningRoundWallet()

    tap("Scan request")
    allowCameraIfPrompted()
    wait("Review payment")
    XCTAssertFalse(app.alerts["Synthetic key access"].exists)
    slideToSign()
    authenticate("Allow")
    captureCanonicalSigningRoundResponse(
      profile: "signing-round-two-round", suffix: "round-0-response")

    // Conceal round 0, retain its accepted prefix, then admit the exact child.
    tap("My wallet scanned it")
    waitForLockedHome()
    tap("Scan request")
    wait("Review payment")
    XCTAssertFalse(app.alerts["Synthetic key access"].exists)
    slideToSign()
    authenticate("Allow")
    captureCanonicalSigningRoundResponse(
      profile: "signing-round-two-round", suffix: "round-1-response")
    // Leave the final response visible. The wallet app has not acknowledged
    // round 1, so teardown remains the only cleanup action in this lane.
  }

  func testCanonicalSigningRoundHiddenContextLifecycle() throws {
    prepareCanonicalSigningRoundWallet()

    openSettings()
    tap("Open a passphrase wallet")
    wait("Open a passphrase wallet")
    let fill = "com.chainapsis.seal.signing-round-e2e.fill-nfkd-passphrase"
    let filled = DarwinSignal(test: self, name: fill + "-written")
    DarwinSignal.post(fill)
    wait(for: [filled.expectation], timeout: 10)
    tap("Open wallet")
    authenticate("Allow")
    wait("Passphrase wallet opened.")
    wait("Close passphrase wallet")

    tap("Back")
    tap("Back")
    waitForPassphraseHome()
    tap("Connect a wallet app")
    tap(renderedConditionalLabel(
      regular: "I understand this shares viewing access",
      compact: "Share viewing access"
    ))
    tap("Show account QR")
    authenticate("Allow")
    wait("Scan with your wallet app")
    let accountFrames = captureAccountQrFrames(
      attachmentPrefix: "signing-round-hidden-account")
    XCTAssertTrue((1...6).contains(accountFrames))
    tap("Hide account QR")
    waitForPassphraseHome()

    for round in 0..<2 {
      tap("Scan request")
      if round == 0 { allowCameraIfPrompted() }
      wait("Review payment")
      XCTAssertFalse(app.alerts["Synthetic key access"].exists)
      slideToSign()
      authenticate("Allow")
      captureCanonicalSigningRoundResponse(
        profile: "signing-round-hidden", suffix: "round-\(round)-response")
      tap("My wallet scanned it")
      waitForPassphraseHome()
    }

    let backgroundDrain = DarwinSignal(
      test: self,
      name: "com.chainapsis.seal.signing-round-e2e.background-drain-complete")
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) ||
      app.state == .runningBackgroundSuspended)
    wait(for: [backgroundDrain.expectation], timeout: 20)
    app.activate()
    waitForLockedHome()
    XCTAssertFalse(app.alerts["Synthetic key access"].exists)
  }

  private func prepareCanonicalSigningRoundWallet() {
    tap("Create a wallet")
    for label in ["Use a dedicated phone", "Install current OS updates", "Turn off radios", "Prepare a private space"] {
      tap(label)
    }
    tap("Check device protection")
    tap("Inspect protection")
    // The 23-abandon + art public vector is the seed used by the accepted
    // signing-round corpus and by the Android isolated lane.
    restoreFixture()
  }

  @discardableResult
  private func captureCanonicalSigningRoundResponse(profile: String, suffix: String) -> Int {
    wait("Show to your wallet app")
    return captureNativeProducerQr(
      profile: profile, label: "Signed response QR", suffix: suffix)
  }

  func testIOSSigningFaultCameraPermissionDenied() throws {
    XCTAssertEqual(iosSigningFaultCase, "camera_permission_denied")
    prepareSigningFaultWallet()
    tap("Scan request")
    denyOwnedCameraPrompt()
    wait("Camera permission is required. Allow it in settings and retry.")
    try captureSigningFaultDrain()
  }

  func testIOSSigningFaultBatch() throws {
    for scenario in [
      "review_auth_denied", "sign_auth_denied",
      "background_held_sign_completion", "expired_held_sign_completion",
      "custody_missing_at_sign", "custody_corrupt_at_sign",
      "response_render_rejected", "consumed_lease_replay",
    ] {
      try runIOSSigningFault(scenario)
    }
  }

  func testIOSSigningFaultConsumedLeaseReplay() throws {
    XCTAssertEqual(iosSigningFaultCase, "consumed_lease_replay")
    try runIOSSigningFault("consumed_lease_replay")
  }

  private func runIOSSigningFault(_ scenario: String) throws {
    let runId = try XCTUnwrap(ProcessInfo.processInfo.environment["SEAL_IOS_SIGNING_FAULT_RUN_ID"])
    let baseNonce = try XCTUnwrap(ProcessInfo.processInfo.environment["SEAL_IOS_SIGNING_FAULT_NONCE"])
    guard runId.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
          baseNonce.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
      throw NSError(domain: "IOSSigningFaultSelection", code: 2)
    }
    app.terminate()
    app.launchArguments = ["--seal-app-e2e", "--seal-ios-signing-fault-e2e", scenario]
    app.launchEnvironment["SEAL_IOS_SIGNING_FAULT_RUN_ID"] = runId
    app.launchEnvironment["SEAL_IOS_SIGNING_FAULT_NONCE"] = signingFaultNonce(baseNonce, scenario)
    app.launch()
    prepareSigningFaultWallet()
    tap("Scan request")
    allowCameraIfPrompted()
    if scenario == "review_auth_denied" {
      authenticate("Deny")
      wait("Request closed. Start a new scan when you are ready.")
      try proveSigningFaultReplacement()
      return
    }
    authenticate("Allow")
    wait("Review payment")
    if scenario == "custody_missing_at_sign" {
      slideToSign()
      wait("Protected storage is missing")
      XCTAssertFalse(element("Scan request").exists)
      XCTAssertFalse(element("Try again").exists)
      try captureSigningFaultDrain()
      return
    }
    slideToSign()
    if scenario == "sign_auth_denied" {
      authenticate("Deny")
      wait("Request closed. Start a new scan when you are ready.")
      try proveSigningFaultReplacement()
      return
    }
    let nonce = app.launchEnvironment["SEAL_IOS_SIGNING_FAULT_NONCE"]!
    let held = scenario.contains("held_sign_completion")
      ? DarwinSignal(test: self, name: "com.chainapsis.seal.signing-fault.\(runId).\(nonce).held")
      : nil
    authenticate("Allow")
    if let held { wait(for: [held.expectation], timeout: 15) }
    let release = "com.chainapsis.seal.signing-fault.\(runId).\(nonce).release"
    if scenario == "background_held_sign_completion" {
      XCUIDevice.shared.press(.home)
      Thread.sleep(forTimeInterval: 0.5)
      DarwinSignal.post(release)
      Thread.sleep(forTimeInterval: 0.5)
      app.activate()
      waitForLockedHome()
      try proveSigningFaultReplacement(fromHome: true)
      return
    }
    if scenario == "expired_held_sign_completion" {
      Thread.sleep(forTimeInterval: 120.25)
      DarwinSignal.post(release)
      wait("Request expired. Scan it again to start a new review.")
      try proveSigningFaultReplacement()
      return
    }
    if scenario == "custody_corrupt_at_sign" {
      wait("Vault data could not be validated")
      XCTAssertFalse(element("Scan request").exists)
      XCTAssertFalse(element("Try again").exists)
      try captureSigningFaultDrain()
      return
    }
    if scenario == "response_render_rejected" {
      wait("Signed response unavailable. Check your wallet app before signing again.")
      try proveSigningFaultReplacement()
      return
    }
    XCTAssertEqual(scenario, "consumed_lease_replay")
    wait("Show to your wallet app")
    let responseQr = app.images
      .matching(NSPredicate(format: "label BEGINSWITH %@", "Signed response QR frame ")).firstMatch
    XCTAssertTrue(responseQr.waitForExistence(timeout: 15))
    try captureSigningFaultObservation("response-visible")
    tap("My wallet scanned it")
    waitForLockedHome()
    try captureSigningFaultObservation("response-closed")
    try proveSigningFaultReplacement(fromHome: true)
  }

  private func proveSigningFaultReplacement(fromHome: Bool = false) throws {
    tap(fromHome ? "Scan request" : "Try again")
    wait("Scanning… 20% estimated")
    tap("Close request")
    waitForLockedHome()
    try captureSigningFaultDrain()
  }

  private func captureSigningFaultDrain() throws {
    try captureSigningFaultObservation("snapshot")
  }

  private func captureSigningFaultObservation(_ action: String) throws {
    let runId = try XCTUnwrap(app.launchEnvironment["SEAL_IOS_SIGNING_FAULT_RUN_ID"])
    let nonce = try XCTUnwrap(app.launchEnvironment["SEAL_IOS_SIGNING_FAULT_NONCE"])
    let prefix = "com.chainapsis.seal.signing-fault.\(runId).\(nonce)."
    let written = DarwinSignal(test: self, name: prefix + action + "-written")
    DarwinSignal.post(prefix + action)
    wait(for: [written.expectation], timeout: 10)
  }

  private func signingFaultNonce(_ base: String, _ scenario: String) -> String {
    SHA256.hash(data: Data((base + ":" + scenario).utf8))
      .map { String(format: "%02x", $0) }.joined()
  }

  private func prepareSigningFaultWallet() {
    tap("Create a wallet")
    for label in ["Use a dedicated phone", "Install current OS updates", "Turn off radios", "Prepare a private space"] {
      tap(label)
    }
    tap("Check device protection")
    tap("Inspect protection")
    restoreFixture()
  }

  private func slideToSign() {
    let slide = element("Slide to sign")
    XCTAssertTrue(slide.isEnabled && waitForStableAction("Slide to sign"))
    slide.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
      .press(forDuration: 0.15, thenDragTo:
        slide.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)))
  }

  func testIOSIntakeFaultWrongAccount() throws {
    runIOSIntakeFault(caseName: "wrong-account")
  }

  func testIOSIntakeFaultWrongNetwork() throws {
    runIOSIntakeFault(caseName: "wrong-network")
  }

  func testIOSIntakeFaultMalformed() throws {
    runIOSIntakeFault(caseName: "malformed")
  }

  func testIOSIntakeFaultValidReviewCancel() throws {
    runIOSIntakeFault(caseName: "valid-review-cancel")
  }

  func testIOSSourcePartBoundaryRecovery() throws {
    XCTAssertTrue(isIOSSourcePartBoundaryTest)
    tap("Create a wallet")
    for label in ["Use a dedicated phone", "Install current OS updates", "Turn off radios", "Prepare a private space"] {
      tap(label)
    }
    tap("Check device protection")
    tap("Inspect protection")
    restoreFixture()

    tap("Scan request")
    allowCameraIfPrompted()
    authenticate("Allow", timeout: 30)
    wait("Review migration")
    tap("Cancel request")
    waitForLockedHome()

    tap("Scan request")
    wait("This request exceeds the supported limits. Return to your wallet app to prepare a new request.")
    tap("Try again")
    authenticate("Allow", timeout: 30)
    wait("Review migration")
    tap("Cancel request")
    waitForLockedHome()
  }

  func testIOSIntakeBudgetRecovery() throws {
    XCTAssertTrue(isIOSIntakeBudgetTest)
    tap("Create a wallet")
    for label in ["Use a dedicated phone", "Install current OS updates", "Turn off radios", "Prepare a private space"] {
      tap(label)
    }
    tap("Check device protection")
    tap("Inspect protection")
    restoreFixture()

    for index in 0..<4 {
      tap("Scan request")
      if index == 0 { allowCameraIfPrompted() }
      wait("This request exceeds the supported limits. Return to your wallet app to prepare a new request.")
      tap("Try again")
      authenticate("Allow", timeout: 30)
      wait("Review migration")
      tap("Cancel request")
      waitForLockedHome()
    }
  }

  func testIOSByteBoundaryRecovery() throws {
    XCTAssertTrue(isIOSByteBoundaryTest)
    tap("Create a wallet")
    for label in ["Use a dedicated phone", "Install current OS updates", "Turn off radios", "Prepare a private space"] {
      tap(label)
    }
    tap("Check device protection")
    tap("Inspect protection")
    restoreFixture()

    tap("Scan request")
    allowCameraIfPrompted()
    authenticate("Allow", timeout: 30)
    wait("Review migration")
    tap("Cancel request")
    waitForLockedHome()

    let failureMessages = [
      "This request exceeds the supported limits. Return to your wallet app to prepare a new request.",
      "The request could not be verified. Try scanning again.",
      "This request exceeds the supported limits. Return to your wallet app to prepare a new request.",
    ]
    for message in failureMessages {
      tap("Scan request")
      wait(message)
      tap("Try again")
      authenticate("Allow", timeout: 30)
      wait("Review migration")
      tap("Cancel request")
      waitForLockedHome()
    }
  }

  private func runIOSIntakeFault(caseName: String) {
    XCTAssertEqual(iosIntakeFaultCase, caseName)
    tap("Create a wallet")
    for label in ["Use a dedicated phone", "Install current OS updates", "Turn off radios", "Prepare a private space"] {
      tap(label)
    }
    tap("Check device protection")
    tap("Inspect protection")
    restoreFixture()

    tap("Scan request")
    allowCameraIfPrompted()
    if caseName == "wrong-account" || caseName == "valid-review-cancel" {
      authenticate("Allow")
    }

    if caseName == "valid-review-cancel" {
      wait("Review payment")
      tap("Cancel request")
      waitForLockedHome()
      tap("Scan request")
    } else {
      wait("The request could not be verified. Try scanning again.")
      tap("Try again")
    }

    wait("Scanning… 20% estimated")
    tap("Close request")
    waitForLockedHome()
  }

  func testNativeProducerSigningProfiles() throws {
    try runNativeProducerSigningProfiles()
  }

  func testNativeCorpusSigningProfiles() throws {
    try runNativeProducerSigningProfiles()
  }

  func testNativeImmediateSigningProfiles() throws {
    try runNativeProducerSigningProfiles()
  }

  func testSharedTransparentRouteFlow() throws {
    let fixture = try XCTUnwrap(sharedRouteCase)
    let shielding = fixture == "shield-ephemeral-testnet"
    let linked = fixture.hasPrefix("linked-")
    let amount = shielding ? "0.00235 ZEC" : "0.001 ZEC"
    let fee = linked ? "0.00025 ZEC" : "0.00015 ZEC"
    let debit = shielding ? "0.00015 ZEC" : linked ? "0.00125 ZEC" : "0.00115 ZEC"
    let retained = linked ? "0.00125 ZEC" : "0.00135 ZEC"
    let recipient = "tmFxYdVvXwUpXC9DNuewqQoqPUBcxLsqV3L"

    tap("Create a wallet")
    for label in ["Use a dedicated phone", "Install current OS updates", "Turn off radios", "Prepare a private space"] {
      tap(label)
    }
    tap("Check device protection")
    tap("Inspect protection")
    restoreFixture()

    tap("Scan request")
    allowCameraIfPrompted()
    wait(shielding ? "Review shielding" : "Review payment")
    for label in [
      "From Account 0, validated value in 0.0025 ZEC",
      "Network fee, \(fee)",
    ] {
      reveal(label)
    }
    if shielding {
      reveal("Stays with you, \(amount)")
    } else {
      reveal("To recipient, \(amount)")
      reveal("Full address, \(recipient)")
      reveal("Change retained, \(retained)")
    }
    reveal("Total leaving Account 0\n\(debit)")
    XCTAssertFalse(app.alerts["Synthetic key access"].exists)
    reveal("Slide to sign")
    let slide = element("Slide to sign")
    XCTAssertTrue(slide.isEnabled && waitForStableAction("Slide to sign"))
    slide.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
      .press(forDuration: 0.15, thenDragTo:
        slide.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)))
    authenticate("Allow")
    wait("Show to your wallet app")
    let response = app.images.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Signed response QR frame ")
    ).firstMatch
    XCTAssertTrue(response.waitForExistence(timeout: 15))
    let responseCapture = XCTAttachment(screenshot: app.screenshot())
    responseCapture.name = "shared-route-\(fixture)-response.png"
    responseCapture.lifetime = .keepAlways
    add(responseCapture)
    tap("My wallet scanned it")
    waitForLockedHome()
    XCTAssertFalse(element("Show to your wallet app").exists)
  }

  func testCurrentSharedPairingOrdinaryFlow() throws {
    XCTAssertEqual(try currentSharedProfile(), "ordinary")
    try runCurrentCorePairingRoundTrip()
  }

  func testCurrentCorePairingSigningFlow() throws {
    try runCurrentCorePairingRoundTrip()
  }

  func testCanonicalPairedSigningRoundFlow() throws {
    let environment = ProcessInfo.processInfo.environment
    let namespace = try XCTUnwrap(environment["SEAL_CANONICAL_PAIRED_NAMESPACE"])
    let prefix = "com.chainapsis.seal.canonical-paired.\(namespace)."
    prepareCanonicalSigningRoundWallet()

    tap("Connect a wallet app")
    tap(renderedConditionalLabel(
      regular: "I understand this shares viewing access",
      compact: "Share viewing access"
    ))
    tap("Show account QR")
    authenticate("Allow")
    wait("Scan with your wallet app")
    let pairingVisible = DarwinSignal(test: self, name: prefix + "pairing-visible-written")
    let pairingConsumed = DarwinSignal(test: self, name: prefix + "pairing-consumed")
    _ = try captureCanonicalPairedQr(
      namespace: namespace, label: "Account QR", phase: "account")
    DarwinSignal.post(prefix + "pairing-visible")
    wait(for: [pairingVisible.expectation], timeout: 10)
    wait(for: [pairingConsumed.expectation], timeout: 125)
    tap("Hide account QR")
    waitForLockedHome()

    tap("Scan request")
    allowCameraIfPrompted()
    wait("Review payment")
    XCTAssertFalse(app.alerts["Synthetic key access"].exists)
    slideToSign()
    authenticate("Allow")
    wait("Show to your wallet app")
    let responseConsumed = DarwinSignal(test: self, name: prefix + "response-consumed")
    _ = try captureCanonicalPairedQr(
      namespace: namespace, label: "Signed response QR", phase: "response")
    DarwinSignal.post(prefix + "response-visible")
    wait(for: [responseConsumed.expectation], timeout: 125)

    tap("My wallet scanned it")
    waitForLockedHome()
    let completed = DarwinSignal(test: self, name: prefix + "complete-written")
    DarwinSignal.post(prefix + "complete")
    wait(for: [completed.expectation], timeout: 10)
  }

  private func runCurrentCorePairingRoundTrip() throws {
    let namespace = try XCTUnwrap(ProcessInfo.processInfo.environment["SEAL_CURRENT_SHARED_NAMESPACE"])
    let profile = try currentSharedProfile()
    let prefix = "com.chainapsis.seal.current-shared.\(namespace)."
    tap("Create a wallet")
    for label in ["Use a dedicated phone", "Install current OS updates", "Turn off radios", "Prepare a private space"] {
      tap(label)
    }
    tap("Check device protection")
    tap("Inspect protection")
    restoreFixture()

    tap("Connect a wallet app")
    tap("I understand this shares viewing access")
    tap("Show account QR")
    authenticate("Allow")
    wait("Scan with your wallet app")
    let pairingFrames = captureCurrentSharedQr(
      namespace: namespace, label: "Account QR", suffix: "pairing")
    captureCurrentShared(prefix: prefix, label: "pairing")
    tap("Hide account QR")
    waitForLockedHome()

    let oracle = try awaitCurrentSharedUIOracle(namespace: namespace)
    tap("Scan request")
    allowCameraIfPrompted()
    authenticate("Allow", timeout: 100)
    wait(profile == "immediate" ? "Review migration" : "Review payment")
    verifyCurrentSharedReview(oracle.expected)
    captureCurrentShared(prefix: prefix, label: "review")
    reveal("Slide to sign")
    let slide = element("Slide to sign")
    XCTAssertTrue(slide.isEnabled && waitForStableAction("Slide to sign"))
    slide.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
      .press(forDuration: 0.15, thenDragTo:
        slide.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)))
    authenticate("Allow")
    wait("Show to your wallet app")
    let responseFrames = captureCurrentSharedQr(
      namespace: namespace, label: "Signed response QR", suffix: "response")
    let consumed = DarwinSignal(test: self, name: prefix + "response-consumed")
    captureCurrentShared(prefix: prefix, label: "response")
    wait(for: [consumed.expectation], timeout: 118)
    tap("My wallet scanned it")
    waitForLockedHome()
    captureCurrentShared(prefix: prefix, label: "complete")
    try recordPublicDesignReceipt([
      "schema": "seal.ios-current-shared-pairing-ui.v1", "syntheticOnly": true,
      "namespace": namespace,
      "runId": app.launchEnvironment["SEAL_CURRENT_SHARED_RUN_ID"]!,
      "profile": profile, "pairingQrFrames": pairingFrames,
      "responseQrFrames": responseFrames, "terminalRoute": "locked-home",
      "requestSha256": oracle.requestSha256, "handoffSha256": oracle.handoffSha256,
    ], name: "seal-ios-current-shared-pairing-ui.json")
  }

  private func prepareCurrentSharedUIBridge(namespace: String, runId: String, network: String,
                                            profile: String,
                                            sources: [String: String]) throws {
    let root = currentSharedUIBridgeRoot(namespace: namespace)
    let manager = FileManager.default
    try manager.createDirectory(at: root.deletingLastPathComponent(),
                                withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
    guard !manager.fileExists(atPath: root.path) else {
      throw NSError(domain: "CurrentSharedPairingUIBridgeReuse", code: 1)
    }
    try manager.createDirectory(at: root, withIntermediateDirectories: false,
                                attributes: [.posixPermissions: 0o700])
    let captures = root.appendingPathComponent("captures", isDirectory: true)
    try manager.createDirectory(at: captures, withIntermediateDirectories: false,
                                attributes: [.posixPermissions: 0o700])
    for phase in ["pairing", "response"] {
      try manager.createDirectory(at: captures.appendingPathComponent(phase, isDirectory: true),
                                  withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
    }
    let marker: [String: Any] = [
      "schema": "seal.current-shared-ui-runner.v1", "syntheticOnly": true,
      "namespace": namespace, "runId": runId, "network": network, "profile": profile,
      "pocCommit": sources["pocCommit"]!, "pocTree": sources["pocTree"]!,
      "companionCommit": sources["companionCommit"]!,
      "companionTree": sources["companionTree"]!,
    ]
    let data = try JSONSerialization.data(withJSONObject: marker, options: [.sortedKeys])
    try writeCurrentSharedExclusive(data, to: root.appendingPathComponent("runner-launch.json"))
  }

  private func awaitCurrentSharedUIOracle(namespace: String) throws -> CurrentSharedUIOracle {
    let root = currentSharedUIBridgeRoot(namespace: namespace)
    let readyURL = root.appendingPathComponent("request-ready.json")
    let deadline = Date().addingTimeInterval(180)
    while !FileManager.default.fileExists(atPath: readyURL.path) && Date() < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    let inventory = Set(try FileManager.default.contentsOfDirectory(atPath: root.path))
    guard inventory == Set(["runner-launch.json", "handoff.json", "request-ready.json", "captures"])
    else { throw NSError(domain: "CurrentSharedPairingUIOracleInventory", code: 1) }
    let handoffData = try readCurrentSharedBounded(handoff: root.appendingPathComponent("handoff.json"),
                                                   maximum: 192 * 1024)
    let readyData = try readCurrentSharedBounded(handoff: readyURL, maximum: 4096)
    guard let handoff = try JSONSerialization.jsonObject(with: handoffData) as? [String: Any],
          let ready = try JSONSerialization.jsonObject(with: readyData) as? [String: Any],
          Set(handoff.keys) == Set(["schema", "syntheticOnly", "namespace", "runId", "network",
            "profile", "pocCommit", "pocTree", "companionCommit", "companionTree",
            "pairingSha256", "requestBytes", "requestSha256", "framesBytes", "framesSha256",
            "frameCount", "urType", "fragmentBytes", "intervalMs", "expectedReview",
            "expectedReviewSha256"]),
          handoff["schema"] as? String == "seal.current-shared-app-handoff.v1",
          handoff["syntheticOnly"] as? Bool == true,
          handoff["namespace"] as? String == namespace,
          handoff["runId"] as? String == app.launchEnvironment["SEAL_CURRENT_SHARED_RUN_ID"],
          let markerData = try? readCurrentSharedBounded(
            handoff: root.appendingPathComponent("runner-launch.json"), maximum: 4096),
          let marker = try? JSONSerialization.jsonObject(with: markerData) as? [String: Any],
          Set(marker.keys) == Set(["schema", "syntheticOnly", "namespace", "runId", "network", "profile",
                                  "pocCommit", "pocTree", "companionCommit", "companionTree"]),
          marker["schema"] as? String == "seal.current-shared-ui-runner.v1",
          marker["syntheticOnly"] as? Bool == true,
          marker["namespace"] as? String == namespace,
          marker["runId"] as? String == app.launchEnvironment["SEAL_CURRENT_SHARED_RUN_ID"],
          marker["profile"] as? String == app.launchEnvironment["SEAL_CURRENT_SHARED_PROFILE"],
          handoff["network"] as? String == marker["network"] as? String,
          handoff["pocCommit"] as? String == marker["pocCommit"] as? String,
          handoff["pocTree"] as? String == marker["pocTree"] as? String,
          handoff["companionCommit"] as? String == marker["companionCommit"] as? String,
          handoff["companionTree"] as? String == marker["companionTree"] as? String,
          handoff["profile"] as? String == marker["profile"] as? String,
          handoff["urType"] as? String == "bytes",
          isCurrentSharedDigest(handoff["pairingSha256"]),
          isCurrentSharedDigest(handoff["requestSha256"]),
          isCurrentSharedDigest(handoff["framesSha256"]),
          isCurrentSharedSource(handoff["pocCommit"]), isCurrentSharedSource(handoff["pocTree"]),
          isCurrentSharedSource(handoff["companionCommit"]),
          isCurrentSharedSource(handoff["companionTree"]),
          let expected = handoff["expectedReview"] as? [String: Any],
          let expectedData = try? JSONSerialization.data(withJSONObject: expected,
                                                          options: [.sortedKeys]),
          handoff["expectedReviewSha256"] as? String == currentSharedSha256(expectedData),
          Set(ready.keys) == Set(["schema", "namespace", "runId", "handoffSha256"]),
          ready["schema"] as? String == "seal.current-shared-request-ready.v1",
          ready["namespace"] as? String == namespace,
          ready["runId"] as? String == app.launchEnvironment["SEAL_CURRENT_SHARED_RUN_ID"],
          ready["handoffSha256"] as? String == currentSharedSha256(handoffData)
    else { throw NSError(domain: "CurrentSharedPairingUIOracle", code: 1) }
    let decoded = try JSONDecoder().decode(CurrentSharedExpectedReview.self, from: expectedData)
    guard decoded.schema == "seal.current-core-expected-review.v1",
          decoded.caseName == marker["profile"] as? String,
          decoded.network == handoff["network"] as? String, decoded.display.accountIndex == 0,
          decoded.display.accountName == "Account 0",
          decoded.caseName != "ordinary-four-change" || isExactCurrentSharedFourChange(decoded)
    else { throw NSError(domain: "CurrentSharedPairingUIReview", code: 1) }
    return CurrentSharedUIOracle(expected: decoded,
      requestSha256: handoff["requestSha256"] as! String,
      handoffSha256: currentSharedSha256(handoffData))
  }

  private func currentSharedUIBridgeRoot(namespace: String) -> URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("seal-current-shared-ui", isDirectory: true)
      .appendingPathComponent(namespace, isDirectory: true)
  }

  private func currentSharedSourceEnvironment() throws -> [String: String] {
    let names = [
      "pocCommit": "SEAL_CURRENT_SHARED_POC_COMMIT",
      "pocTree": "SEAL_CURRENT_SHARED_POC_TREE",
      "companionCommit": "SEAL_CURRENT_SHARED_COMPANION_COMMIT",
      "companionTree": "SEAL_CURRENT_SHARED_COMPANION_TREE",
    ]
    var result: [String: String] = [:]
    for (key, name) in names {
      let value = try XCTUnwrap(ProcessInfo.processInfo.environment[name])
      guard isCurrentSharedSource(value) else {
        throw NSError(domain: "CurrentSharedPairingSource", code: 1)
      }
      result[key] = value
    }
    return result
  }

  private func currentSharedProfile() throws -> String {
    let value = ProcessInfo.processInfo.environment["SEAL_CURRENT_SHARED_PROFILE"]
    if name.contains("testCurrentSharedPairingOrdinaryFlow") {
      guard value == nil || value == "ordinary" else {
        throw NSError(domain: "CurrentSharedPairingProfile", code: 1)
      }
      return "ordinary"
    }
    guard name.contains("testCurrentCorePairingSigningFlow"), let value else {
      throw NSError(domain: "CurrentSharedPairingProfile", code: 1)
    }
    guard ["ordinary", "ordinary-four-change",
           "self", "maximum", "immediate"].contains(value) else {
      throw NSError(domain: "CurrentSharedPairingProfile", code: 1)
    }
    return value
  }

  private func readCurrentSharedBounded(handoff url: URL, maximum: Int) throws -> Data {
    let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
    guard descriptor >= 0 else { throw NSError(domain: "CurrentSharedPairingUIRead", code: 1) }
    defer { close(descriptor) }
    var before = stat(), after = stat()
    guard fstat(descriptor, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
          before.st_nlink == 1, before.st_size > 0, before.st_size <= maximum
    else { throw NSError(domain: "CurrentSharedPairingUIRead", code: 2) }
    let data = try FileHandle(fileDescriptor: descriptor, closeOnDealloc: false).readToEnd() ?? Data()
    guard data.count == Int(before.st_size), fstat(descriptor, &after) == 0,
          before.st_dev == after.st_dev, before.st_ino == after.st_ino,
          before.st_size == after.st_size,
          before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
          before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec
    else { throw NSError(domain: "CurrentSharedPairingUIRead", code: 3) }
    return data
  }

  private func writeCurrentSharedExclusive(_ data: Data, to url: URL) throws {
    let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,
                          S_IRUSR | S_IWUSR)
    guard descriptor >= 0 else { throw NSError(domain: "CurrentSharedPairingUIWrite", code: 1) }
    defer { close(descriptor) }
    try data.withUnsafeBytes { bytes in
      var offset = 0
      while offset < bytes.count {
        let count = write(descriptor, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
        guard count > 0 else { throw NSError(domain: "CurrentSharedPairingUIWrite", code: 2) }
        offset += count
      }
    }
    guard fsync(descriptor) == 0 else { throw NSError(domain: "CurrentSharedPairingUIWrite", code: 3) }
  }

  private func currentSharedSha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  private func isCurrentSharedDigest(_ value: Any?) -> Bool {
    guard let value = value as? String else { return false }
    return value.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil
  }

  private func isCurrentSharedSource(_ value: Any?) -> Bool {
    guard let value = value as? String else { return false }
    return value.range(of: "^(?:[0-9a-f]{40}|[0-9a-f]{64})$", options: .regularExpression) != nil
  }

  private func verifyCurrentSharedReview(_ expected: CurrentSharedExpectedReview) {
    let display = expected.display
    XCTAssertEqual(expected.caseName, app.launchEnvironment["SEAL_CURRENT_SHARED_PROFILE"])
    XCTAssertEqual(display.accountIndex, 0)
    XCTAssertEqual(display.accountName, "Account 0")
    if expected.caseName == "ordinary-four-change" {
      XCTAssertTrue(isExactCurrentSharedFourChange(expected))
    }
    if expected.caseName == "immediate" {
      XCTAssertEqual(display.intent, "immediate_migration")
      XCTAssertTrue(display.payments.isEmpty)
      XCTAssertEqual(display.ownedOutputs.count, 1)
      verifyCurrentSharedReviewField(
        label: "Amount", value: corpusZec(display.amountZat))
      verifyCurrentSharedReviewField(
        label: "Fees", value: corpusZec(display.feeZat))
    } else {
      XCTAssertEqual(display.intent, "payment")
      XCTAssertFalse(display.payments.isEmpty)
      revealCurrentSharedReview("Amount")
      revealCurrentSharedReview(corpusZec(display.amountZat))
      if display.payments.count > 1 {
        revealCurrentSharedReview("Tx fee")
        revealCurrentSharedReview(corpusZec(display.feeZat))
      }
      for (index, payment) in display.payments.enumerated() {
        if display.payments.count > 1 {
          revealCurrentSharedReview("Recipient \(index + 1) of \(display.payments.count)")
        }
        revealCurrentSharedReview(corpusZec(payment.amountZat))
        revealCurrentSharedReview("To")
        if payment.role == "owned_external_payment" {
          revealCurrentSharedReview("This address belongs to Account 0")
        }
        revealCurrentSharedReview(payment.address)
        verifyCurrentSharedExactAddress(payment.address, kind: "payment")
        revealCurrentSharedReview("Output pool · \(payment.pool.capitalized)")
      }
      if display.payments.count == 1 {
        revealCurrentSharedReview("Tx fee")
        revealCurrentSharedReview(corpusZec(display.feeZat))
      }
    }
    revealCurrentSharedReview("Only on Vizor Vault")
    if display.ownedOutputs.isEmpty {
      revealCurrentSharedReview("No change returned")
    } else if expected.caseName == "immediate" {
      let output = display.ownedOutputs[0]
      XCTAssertEqual(output.pool, "ironwood")
      revealCurrentSharedReview("Belongs to Account 0 · verified by this phone")
      revealCurrentSharedReview("Ironwood")
      guard let fullAddress = revealCurrentSharedReview("Full address") else { return }
      XCTAssertTrue(fullAddress.isHittable)
      fullAddress.tap()
      revealCurrentSharedReview(output.address)
      verifyCurrentSharedExactAddress(output.address, kind: "Immediate owned Ironwood")
      XCTAssertFalse(element("Migration complete in").exists)
    } else {
      for (index, output) in display.ownedOutputs.enumerated() {
        let heading = display.ownedOutputs.count == 1
          ? "Change" : "Change \(index + 1) of \(display.ownedOutputs.count)"
        verifyNativeProducerInternalOutput(
          heading: heading, pool: output.pool.capitalized,
          amount: corpusZec(output.amountZat), address: output.address,
          hasPayments: !display.payments.isEmpty,
          currentSharedReview: true)
      }
    }
    if expected.caseName == "immediate" {
      verifyCurrentSharedReviewField(
        label: "Total leaving Account 0", value: corpusZec(display.externalDebitZat))
    } else {
      revealCurrentSharedReview("Total leaving Account 0")
      revealCurrentSharedReview(corpusZec(display.externalDebitZat))
    }
    revealCurrentSharedReview("Signing with")
    revealCurrentSharedReview("\(display.accountName) · Zcash \(expected.network)")
  }

  private func isExactCurrentSharedFourChange(_ expected: CurrentSharedExpectedReview) -> Bool {
    let review = expected.review
    guard review.transactionVersion == 6, review.scope?.kind == "single",
          review.feeZat == 25_000, review.conventionalFeeZat == 25_000,
          review.feeOverpayZat == 0, review.externalPaymentZat == 10_000,
          review.externalDebitZat == 35_000,
          let inputs = review.inputs, let signatures = review.requiredSignatures,
          inputs.allSatisfy({
            $0.pool == "ironwood" && $0.valueZat >= 0 &&
              ["required", "preauthorized_dummy"].contains($0.authorization) &&
              ($0.authorization != "preauthorized_dummy" || $0.valueZat == 0)
          })
    else { return false }
    let required = inputs.filter { $0.authorization == "required" }
    let positive = required.filter { $0.valueZat > 0 }
    let requiredLocations = required.map { "\($0.pool):\($0.actionIndex)" }.sorted()
    let signatureLocations = signatures.map { "\($0.pool):\($0.actionIndex)" }.sorted()
    guard inputs.reduce(Int64(0), { $0 + $1.valueZat }) == 100_000_000,
          positive.count == 1, positive[0].valueZat == 100_000_000,
          requiredLocations == signatureLocations else { return false }

    let payments = review.outputs.filter { $0.role == "external_payment" }
    let changes = review.outputs.filter { $0.role == "owned_internal" }
    return review.outputs.count == 5 && payments.count == 1 && changes.count == 4 &&
      review.outputs.allSatisfy { ["external_payment", "owned_internal"].contains($0.role) } &&
      payments[0].amountZat == 10_000 && payments[0].pool == "ironwood" &&
      payments[0].receiverKind == "orchard" && payments[0].memoKind == "empty" &&
      changes.allSatisfy {
        $0.amountZat == 24_991_250 && $0.pool == "ironwood" && $0.memoKind == "empty"
      } && review.outputs.reduce(Int64(0), { $0 + $1.amountZat }) == 99_975_000 &&
      expected.display.payments.count == 1 && expected.display.ownedOutputs.count == 4
  }

  private func verifyCurrentSharedExactAddress(_ address: String, kind: String) {
    let exact = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label == %@", address)).allElementsBoundByIndex
      .filter { $0.isHittable && !$0.frame.isEmpty }
    XCTAssertEqual(exact.count, 1, "Missing or ambiguous exact current paired \(kind) address")
  }

  private func verifyCurrentSharedReviewField(label: String, value: String) {
    guard revealCurrentSharedReview(label, captureBand: true) != nil else { return }
    let snapshot: XCUIElementSnapshot
    do {
      snapshot = try app.snapshot()
    } catch {
      XCTFail("Could not capture the current shared review accessibility snapshot: \(error)")
      return
    }
    let appFrame = snapshot.frame
    let nodes = currentSharedSnapshotNodes(snapshot)
    let scrollFrames = nodes.filter {
      $0.isScrollView && !$0.frame.isEmpty && !$0.frame.isNull &&
        !$0.frame.isInfinite && appFrame.intersects($0.frame)
    }.map(\.frame)
    guard scrollFrames.count == 1, let scrollFrame = scrollFrames.first else {
      XCTFail("Current shared review must expose exactly one visible scroll view")
      return
    }
    let textRows = nodes.filter {
      $0.isStaticText && !$0.frame.isEmpty && !$0.frame.isNull &&
        !$0.frame.isInfinite && scrollFrame.contains($0.frame)
    }.sorted { lhs, rhs in
      if lhs.frame.minY == rhs.frame.minY { return lhs.frame.minX < rhs.frame.minX }
      return lhs.frame.minY < rhs.frame.minY
    }
    let bandTop = appFrame.minY + appFrame.height * 0.16
    let bandBottom = appFrame.minY + appFrame.height * 0.34
    let headings = textRows.filter {
      $0.label == label && $0.frame.minY >= bandTop && $0.frame.maxY <= bandBottom
    }
    guard headings.count == 1, let heading = headings.first else {
      XCTFail("Current shared review must expose one exact field heading in the capture band: \(label)")
      return
    }
    let followingRows = textRows.filter { $0.frame.minY >= heading.frame.maxY - 1 }
    let observations = [
      "field=\(label) expected=\(value) scroll=\(scrollFrame) heading=\(heading.frame)",
      followingRows.prefix(8).map {
        "label=\($0.label) frame=\($0.frame)"
      }.joined(separator: "\n"),
    ].joined(separator: "\n")
    guard let row = currentSharedFirstFollowingRow(after: heading, in: textRows),
          row.label == value else {
      let geometry = XCTAttachment(string: observations)
      geometry.name = "current-shared-review-field-\(label)-geometry.txt"
      geometry.lifetime = .keepAlways
      add(geometry)
      let screenshot = XCTAttachment(screenshot: app.screenshot())
      screenshot.name = "current-shared-review-field-\(label)-failure.png"
      screenshot.lifetime = .keepAlways
      add(screenshot)
      XCTFail("Current shared review value is not the first row under \(label)")
      return
    }
    let associated = app.staticTexts.matching(NSPredicate(format: "label == %@", value))
      .allElementsBoundByIndex.filter { element in
        element.frame == row.frame
      }
    guard associated.count == 1, let liveRow = associated.first else {
      XCTFail("Current shared review value must have one live element at its associated snapshot frame")
      return
    }
    XCTAssertTrue(liveRow.isHittable, "Current shared review associated value must be hittable")
    XCTAssertEqual(liveRow.frame, row.frame, "Current shared review associated value moved after snapshot")
  }

  private func currentSharedFirstFollowingRow(
    after heading: CurrentSharedSnapshotNode,
    in sortedRows: [CurrentSharedSnapshotNode]
  ) -> CurrentSharedSnapshotNode? {
    sortedRows.first { $0.frame.minY >= heading.frame.maxY - 1 }
  }

  private func currentSharedSnapshotNodes(
    _ root: XCUIElementSnapshot
  ) -> [CurrentSharedSnapshotNode] {
    var result: [CurrentSharedSnapshotNode] = []
    var pending = [root]
    while let node = pending.popLast() {
      result.append(CurrentSharedSnapshotNode(
        isStaticText: node.elementType == .staticText,
        isScrollView: node.elementType == .scrollView,
        label: node.label,
        frame: node.frame))
      pending.append(contentsOf: node.children.reversed())
    }
    return result
  }

  @discardableResult
  private func revealCurrentSharedReview(
    _ label: String, captureBand: Bool = false
  ) -> XCUIElement? {
    let scrollViews = app.scrollViews.allElementsBoundByIndex.filter {
      $0.exists && !$0.frame.isEmpty && app.frame.intersects($0.frame)
    }
    guard scrollViews.count == 1, let scroll = scrollViews.first else {
      XCTFail("Current shared review must expose exactly one visible scroll view")
      return nil
    }
    let bandTop = app.frame.minY + app.frame.height * 0.16
    let bandBottom = app.frame.minY + app.frame.height * 0.34
    var observations = ["target=\(label) scroll=\(scroll.frame) captureBand=\(captureBand)"]

    for attempt in 0..<24 {
      let matches = app.descendants(matching: .any)
        .matching(NSPredicate(format: "label == %@", label)).allElementsBoundByIndex
      let candidates = matches.filter { element in
        let frame = element.frame
        return element.isHittable && !frame.isEmpty && !frame.isNull &&
          !frame.isInfinite && scroll.frame.contains(frame)
      }
      observations.append(
        "attempt=\(attempt) scroll=\(scroll.frame) " + matches.map {
          "type=\($0.elementType.rawValue) frame=\($0.frame) hittable=\($0.isHittable)"
        }.joined(separator: "; "))
      if candidates.count == 1, let candidate = candidates.first {
        if !captureBand ||
            (candidate.frame.minY >= bandTop && candidate.frame.maxY <= bandBottom) {
          return candidate
        }
        if candidate.frame.maxY < bandTop {
          break
        }
      } else if candidates.count > 1 {
        break
      }

      // Keep the gesture inside the review body's right gutter. Short drags
      // advance the document without hitting the fixed cancel/signing dock or
      // flinging past a clipped semantics node.
      scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.72))
        .press(forDuration: 0.05, thenDragTo:
          scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.52)),
          withVelocity: .slow, thenHoldForDuration: 0.2)
    }

    let geometry = XCTAttachment(string: observations.joined(separator: "\n"))
    geometry.name = "current-shared-review-scroll-geometry-\(label).txt"
    geometry.lifetime = .keepAlways
    add(geometry)
    let screenshot = XCTAttachment(screenshot: app.screenshot())
    screenshot.name = "current-shared-review-scroll-failure-\(label).png"
    screenshot.lifetime = .keepAlways
    add(screenshot)
    XCTFail("Current shared review field did not enter its required viewport: \(label)")
    return nil
  }

  private func captureCurrentShared(prefix: String, label: String) {
    let written = DarwinSignal(test: self, name: prefix + label + "-written")
    DarwinSignal.post(prefix + "capture-" + label)
    wait(for: [written.expectation], timeout: 10)
  }

  private func captureCanonicalPairedQr(
    namespace: String, label: String, phase: String
  ) throws -> Int {
    guard ["account", "response"].contains(phase) else {
      throw NSError(domain: "CanonicalPairedCapturePhase", code: 1)
    }
    let root = URL(fileURLWithPath: try XCTUnwrap(
      ProcessInfo.processInfo.environment["SEAL_CANONICAL_PAIRED_ROOT"]),
      isDirectory: true)
    let phaseRoot = root.appendingPathComponent("captures", isDirectory: true)
      .appendingPathComponent(phase, isDirectory: true)
    try FileManager.default.createDirectory(
      at: phaseRoot, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    let frame = app.images.matching(
      NSPredicate(format: "label BEGINSWITH %@", label + " frame ")).firstMatch
    XCTAssertTrue(frame.waitForExistence(timeout: 15))
    func position() -> (Int, Int)? {
      let pattern = "^" + NSRegularExpression.escapedPattern(for: label)
        + #" frame ([1-9][0-9]?) of ([1-9][0-9]?)\. Scan with your wallet app\.$"#
      let expression = try! NSRegularExpression(pattern: pattern)
      let text = frame.label
      guard let match = expression.firstMatch(
        in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
        let first = Range(match.range(at: 1), in: text),
        let second = Range(match.range(at: 2), in: text) else { return nil }
      return (Int(text[first])!, Int(text[second])!)
    }
    guard let initial = position(), (1...12).contains(initial.1) else {
      throw NSError(domain: "CanonicalPairedCaptureFrames", code: 1)
    }
    let count = initial.1
    if count > 1 {
      XCTAssertTrue(waitForStableAction("Pause QR"))
      tap("Pause QR"); wait("Play QR")
      for _ in 0..<count where position()?.0 != 1 { tap("Next frame") }
    }
    var captured: [[String: Any]] = []
    for index in 1...count {
      wait("\(label) frame \(index) of \(count). Scan with your wallet app.")
      XCTAssertEqual(position()?.0, index)
      XCTAssertEqual(position()?.1, count)
      let screenshot = app.screenshot(), png = screenshot.pngRepresentation
      let name = String(format: "frame-%03d.png", index)
      guard !png.isEmpty, png.count <= 16 * 1024 * 1024 else {
        throw NSError(domain: "CanonicalPairedCaptureBytes", code: 1)
      }
      try writeCurrentSharedExclusive(png, to: phaseRoot.appendingPathComponent(name))
      captured.append(["index": index - 1, "total": count, "file": name,
                       "pngBytes": png.count, "pngSha256": currentSharedSha256(png)])
      let attachment = XCTAttachment(screenshot: screenshot)
      attachment.name = "canonical-paired-\(namespace)-\(phase)-\(index).png"
      attachment.lifetime = .keepAlways; add(attachment)
      if index < count { tap("Next frame") }
    }
    let receipt: [String: Any] = [
      "schema": "seal.canonical-paired-ios-capture.v1", "syntheticOnly": true,
      "namespace": namespace, "phase": phase, "frameCount": count, "frames": captured,
    ]
    let data = try JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys])
    try writeCurrentSharedExclusive(
      data, to: root.appendingPathComponent("\(phase)-capture.json"))
    return count
  }

  private func captureCurrentSharedQr(namespace: String, label: String, suffix: String) -> Int {
    let frame = app.images.matching(NSPredicate(format: "label BEGINSWITH %@", label + " frame ")).firstMatch
    XCTAssertTrue(frame.waitForExistence(timeout: 15))
    func position() -> (Int, Int)? {
      let pattern = "^" + NSRegularExpression.escapedPattern(for: label)
        + #" frame ([1-9][0-9]?) of ([1-9][0-9]?)\. Scan with your wallet app\.$"#
      let expression = try! NSRegularExpression(pattern: pattern)
      let text = frame.label
      guard let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
            let first = Range(match.range(at: 1), in: text),
            let second = Range(match.range(at: 2), in: text) else { return nil }
      return (Int(text[first])!, Int(text[second])!)
    }
    guard let initial = position(), (1...12).contains(initial.1) else {
      XCTFail("Missing bounded current shared-pairing QR frame position")
      return 0
    }
    let count = initial.1
    if count > 1 {
      XCTAssertTrue(waitForStableAction("Pause QR"))
      tap("Pause QR")
      wait("Play QR")
      for _ in 0..<count where position()?.0 != 1 { tap("Next frame") }
    }
    var captured: [[String: Any]] = []
    for index in 1...count {
      wait("\(label) frame \(index) of \(count). Scan with your wallet app.")
      XCTAssertEqual(position()?.0, index)
      let screenshot = app.screenshot()
      let file = String(format: "frame-%03d.png", index)
      let png = screenshot.pngRepresentation
      XCTAssertGreaterThan(png.count, 0)
      XCTAssertLessThanOrEqual(png.count, 16 * 1024 * 1024)
      let phaseRoot = currentSharedUIBridgeRoot(namespace: namespace)
        .appendingPathComponent("captures", isDirectory: true)
        .appendingPathComponent(suffix, isDirectory: true)
      do { try writeCurrentSharedExclusive(png, to: phaseRoot.appendingPathComponent(file)) }
      catch { XCTFail("Could not publish current paired QR pixels: \(error)"); return 0 }
      captured.append(["index": index - 1, "file": file, "pngBytes": png.count,
                       "pngSha256": currentSharedSha256(png)])
      let attachment = XCTAttachment(screenshot: screenshot)
      attachment.name = String(format: "current-shared-%@-%@-frame-%03d.png",
                               namespace, suffix, index)
      attachment.lifetime = .keepAlways
      add(attachment)
      if index < count { tap("Next frame") }
    }
    do { try publishCurrentSharedCapture(namespace: namespace, phase: suffix,
                                         frameCount: count, frames: captured) }
    catch { XCTFail("Could not publish current paired QR capture receipt: \(error)"); return 0 }
    return count
  }

  private func publishCurrentSharedCapture(namespace: String, phase: String, frameCount: Int,
                                           frames: [[String: Any]]) throws {
    guard ["pairing", "response"].contains(phase), frames.count == frameCount else {
      throw NSError(domain: "CurrentSharedPairingCapture", code: 1)
    }
    let markerData = try readCurrentSharedBounded(
      handoff: currentSharedUIBridgeRoot(namespace: namespace)
        .appendingPathComponent("runner-launch.json"), maximum: 4096)
    let marker = try XCTUnwrap(
      JSONSerialization.jsonObject(with: markerData) as? [String: Any])
    let phaseRoot = currentSharedUIBridgeRoot(namespace: namespace)
      .appendingPathComponent("captures", isDirectory: true)
      .appendingPathComponent(phase, isDirectory: true)
    let receipt: [String: Any] = [
      "schema": "seal.current-shared-ui-capture.v1", "syntheticOnly": true,
      "namespace": namespace, "runId": marker["runId"]!, "network": marker["network"]!,
      "profile": marker["profile"]!,
      "pocCommit": marker["pocCommit"]!, "pocTree": marker["pocTree"]!,
      "companionCommit": marker["companionCommit"]!,
      "companionTree": marker["companionTree"]!,
      "phase": phase, "frameCount": frameCount, "orderedFrames": frames,
    ]
    let receiptData = try JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys])
    try writeCurrentSharedExclusive(receiptData,
      to: phaseRoot.appendingPathComponent("capture.json"))
    let ready: [String: Any] = [
      "schema": "seal.current-shared-ui-capture-ready.v1", "syntheticOnly": true,
      "namespace": namespace, "runId": marker["runId"]!, "phase": phase,
      "frameCount": frameCount, "captureSha256": currentSharedSha256(receiptData),
    ]
    let readyData = try JSONSerialization.data(withJSONObject: ready, options: [.sortedKeys])
    try writeCurrentSharedExclusive(readyData,
      to: phaseRoot.appendingPathComponent("capture-ready.json"))
  }

  private func runNativeProducerSigningProfiles() throws {
    XCTAssertNil(twoAppNamespace)
    XCTAssertFalse(multipleRecipient || independentBatch)
    for (index, profile) in Self.nativeProducerProfiles.enumerated() {
      if index > 0 {
        app.terminate()
        app.launchArguments = ["--seal-app-e2e", "--seal-native-producer-profile", profile]
        app.launch()
      }
      var actions: [[String: Any]] = []
      func observed(_ label: String) {
        actions.append(["sequence": actions.count + 1, "kind": "ui", "label": label])
      }
      tap("Create a wallet")
      for label in ["Use a dedicated phone", "Install current OS updates", "Turn off radios", "Prepare a private space"] {
        tap(label)
      }
      tap("Check device protection")
      tap("Inspect protection")
      restoreFixture()
      observed("restored-public-vault")

      // The native ACCOUNT scope belongs to this actual reveal flow.
      tap("Connect a wallet app")
      tap("I understand this shares viewing access")
      observed("account-consent")
      tap("Show account QR")
      authenticate("Allow")
      observed("account-authenticated")
      wait("Scan with your wallet app")
      let accountFrames = captureNativeProducerQr(profile: profile, label: "Account QR", suffix: "account")
      observed("account-qr-visible")
      captureNativeProducer(profile, "account")
      tap("Hide account QR")
      waitForLockedHome()
      observed("account-hidden-home")

      tap("Scan request")
      observed("request-scanned")
      allowCameraIfPrompted()
      wait(Self.nativeCorpusDescriptor?.schema == "seal.ios-native-immediate-ui.v1"
        ? "Review migration" : "Review payment")
      verifyNativeProducerReview(profile)
      observed("review-visible-without-key-access")
      captureNativeProducer(profile, "review")
      reveal("Slide to sign")
      let slide = element("Slide to sign")
      XCTAssertTrue(slide.isEnabled && waitForStableAction("Slide to sign"))
      slide.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
        .press(forDuration: 0.15, thenDragTo:
          slide.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)))
      observed("slide-approved")
      authenticate("Allow")
      observed("finish-authenticated")
      wait("Show to your wallet app")
      if Self.nativeCorpusDescriptor?.schema == "seal.ios-native-immediate-ui.v1",
         let expected = Self.nativeCorpusDescriptor?.cases.first(where: { $0.profile == profile }) {
        verifyNativeImmediateResponse(expected)
      }
      let responseFrames = captureNativeProducerQr(
        profile: profile, label: "Signed response QR", suffix: "signed-response")
      observed("response-visible")
      captureNativeProducer(profile, "response")
      tap("My wallet scanned it")
      waitForLockedHome()
      XCTAssertFalse(element("Show to your wallet app").exists)
      observed("response-hidden-home")
      captureNativeProducer(profile, "complete")
      observed("native-cleanup-captured")
      try recordPublicDesignReceipt([
        "schema": "seal.ios-native-producer-ui.v1", "syntheticOnly": true,
        "runId": app.launchEnvironment["SEAL_NATIVE_PRODUCER_RUN_ID"]!,
        "runtimeNonce": app.launchEnvironment["SEAL_NATIVE_PRODUCER_RUNTIME_NONCE"]!,
        "profile": profile, "actions": actions, "accountQrFrames": accountFrames,
        "responseQrFrames": responseFrames, "terminalRoute": "locked-home",
      ], name: "seal-ios-native-producer-ui-\(profile).json")
    }
  }

  private func awaitNativeProducerHostVerification(_ runId: String) throws {
    func invalid(_ code: Int) -> NSError { NSError(domain: "NativeProducerPrelaunch", code: code) }
    guard runId.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else { throw invalid(1) }
    let manager = FileManager.default
    let documents = manager.urls(for: .documentDirectory, in: .userDomainMask)[0]
    try manager.createDirectory(at: documents, withIntermediateDirectories: true)
    let container = documents.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
    let attributes = try manager.attributesOfItem(atPath: container.path)
    let ready = documents.appendingPathComponent("seal-native-producer-\(runId)-ready.json")
    let ack = documents.appendingPathComponent("seal-native-producer-\(runId)-ack.json")
    guard (try? manager.attributesOfItem(atPath: ready.path)) == nil,
          (try? manager.attributesOfItem(atPath: ack.path)) == nil else { throw invalid(2) }
    let data = try JSONSerialization.data(withJSONObject: [
      "schema": "seal.ios-native-producer-ready.v1", "runId": runId,
      "runnerDataContainer": container.path,
      "directoryDevice": (attributes[.systemNumber] as! NSNumber).stringValue,
      "directoryInode": (attributes[.systemFileNumber] as! NSNumber).stringValue,
    ], options: [.sortedKeys])
    try data.write(to: ready, options: [.atomic])
    let deadline = ProcessInfo.processInfo.systemUptime + 90
    while ProcessInfo.processInfo.systemUptime < deadline {
      if let attributes = try? manager.attributesOfItem(atPath: ack.path) {
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber,
              (1...4096).contains(size.intValue) else { throw invalid(3) }
        let handle = try FileHandle(forReadingFrom: ack)
        defer { try? handle.close() }
        let encoded = try handle.read(upToCount: 4097) ?? Data()
        guard encoded.count == size.intValue && (1...4096).contains(encoded.count),
              let value = try JSONSerialization.jsonObject(with: encoded) as? [String: String],
              value == ["schema": "seal.ios-native-producer-ack.v1", "runId": runId] else { throw invalid(4) }
        return
      }
      RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    throw NSError(domain: "NativeProducerPrelaunch", code: 5,
      userInfo: [NSLocalizedDescriptionKey: "Host did not verify deployed artifacts before app launch"])
  }

  private func captureNativeProducer(_ profile: String, _ label: String) {
    let prefix = "com.chainapsis.seal.native-producer-e2e.\(profile)."
    let written = DarwinSignal(test: self, name: prefix + label + "-written")
    DarwinSignal.post(prefix + "capture-" + label)
    wait(for: [written.expectation], timeout: 10)
  }

  private func captureNativeProducerQr(profile: String, label: String, suffix: String) -> Int {
    let frame = app.images.matching(NSPredicate(format: "label BEGINSWITH %@", label + " frame ")).firstMatch
    XCTAssertTrue(frame.waitForExistence(timeout: 15))
    func position() -> (Int, Int)? {
      let expression = try! NSRegularExpression(pattern:
        "^" + NSRegularExpression.escapedPattern(for: label) +
        #" frame ([1-9][0-9]?) of ([1-9][0-9]?)\. Scan with your wallet app\.$"#)
      let text = frame.label
      guard let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
            let first = Range(match.range(at: 1), in: text),
            let second = Range(match.range(at: 2), in: text) else { return nil }
      return (Int(text[first])!, Int(text[second])!)
    }
    guard let initial = position(), (1...12).contains(initial.1) else {
      XCTFail("Missing bounded native-producer QR frame position")
      return 0
    }
    let count = initial.1
    if count > 1 {
      XCTAssertTrue(waitForStableAction("Pause QR"), "Pause QR did not settle before capture")
      tap("Pause QR")
      wait("Play QR")
      for _ in 0..<count where position()?.0 != 1 { tap("Next frame") }
    }
    for index in 1...count {
      wait("\(label) frame \(index) of \(count). Scan with your wallet app.")
      XCTAssertEqual(position()?.0, index)
      XCTAssertEqual(position()?.1, count)
      recordDesignScreen(String(format: "native-producer-%@-%@-frame-%03d.png", profile, suffix, index))
      if index < count { tap("Next frame") }
    }
    return count
  }

  private func verifyNativeProducerReview(_ profile: String) {
    guard let expected = Self.nativeCorpusDescriptor?.cases.first(where: { $0.profile == profile }) else {
      XCTFail("Missing native-producer review descriptor for \(profile)")
      return
    }
    verifyNativeCorpusReview(expected)
  }

  private func verifyPassphraseHiddenReview() throws {
    let text = try XCTUnwrap(ProcessInfo.processInfo.environment["SEAL_PASSPHRASE_REVIEW_JSON"])
    let data = Data(text.utf8)
    XCTAssertTrue((1...64 * 1024).contains(data.count))
    XCTAssertEqual(
      SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
      "f59085e4c8455e90001b9cc938e5cd7dc7eda139f831adc096865729030b07cd")
    let review = try JSONDecoder().decode(NativeCorpusReview.self, from: data)
    XCTAssertEqual(review.network, "testnet")
    XCTAssertEqual(review.schemaVersion, 2)
    verifyNativeCorpusReview(NativeCorpusCase(
      profile: "passphrase-hidden", network: "testnet",
      manifestSha256: "a552a9bd476f36081ca6ac2a5ad3cbc0e0760e246df48865492d8669994d0d26",
      review: review
    ))
  }

  private func corpusZec(_ zats: Int64) -> String {
    precondition(zats >= 0)
    var fraction = String(format: "%08lld", zats % 100_000_000)
    while fraction.last == "0" { fraction.removeLast() }
    return "\(zats / 100_000_000)" + (fraction.isEmpty ? "" : ".\(fraction)") + " ZEC"
  }

  private func verifyNativeCorpusReview(_ expected: NativeCorpusCase) {
    let review = expected.review
    if Self.nativeCorpusDescriptor?.schema == "seal.ios-native-immediate-ui.v1" {
      verifyNativeImmediateReview(expected)
      return
    }
    let payments = review.outputs.filter { $0.role != "owned_internal" }
    let internalOutputs = review.outputs.filter { $0.role == "owned_internal" }
    XCTAssertEqual(payments.reduce(Int64(0)) { $0 + $1.amountZat }, review.externalPaymentZat)
    XCTAssertEqual(
      payments.filter { $0.role == "external_payment" }.reduce(review.feeZat) { $0 + $1.amountZat },
      review.externalDebitZat)
    verifyNativeCorpusSource(review)
    guard !payments.isEmpty else {
      XCTFail("Ordinary native corpus review must contain a recipient")
      return
    }
    for (index, payment) in payments.enumerated() {
      let title = payments.count == 1
        ? "To recipient"
        : "Recipient \(index + 1) of \(payments.count)"
      verifyNativeCorpusOutput(
        summary: "\(title), \(corpusZec(payment.amountZat))",
        poolLabel: "Recipient output, \(payment.pool.capitalized)",
        address: payment.address,
        ownershipNote: payment.role == "owned_external_payment"
          ? "This address belongs to \(nativeCorpusAccountLabel)" : nil,
        output: payment)
    }
    verifyNativeCorpusGlobalFact("Network fee, \(corpusZec(review.feeZat))")
    if internalOutputs.isEmpty { reveal("No change returned") }
    for (index, output) in internalOutputs.enumerated() {
      let heading = internalOutputs.count == 1
        ? "Change retained"
        : "Change retained \(index + 1) of \(internalOutputs.count)"
      verifyNativeCorpusOutput(
        summary: "\(heading), \(corpusZec(output.amountZat))",
        poolLabel: "Change output, \(output.pool.capitalized)",
        address: output.address,
        ownershipNote: "Back to \(nativeCorpusAccountLabel) · verified by this phone",
        output: output)
    }
    verifyNativeCorpusGlobalFact("Total leaving \(nativeCorpusAccountLabel)\n\(corpusZec(review.externalDebitZat))")
    verifyNativeCorpusGlobalFact("Signing with\n\(nativeCorpusAccountLabel) · Zcash \(expected.network)")
    inspectNativeCorpusExpiry(review.expiryHeight)
    _ = revealNativeProducerOutputForCapture(nativeCorpusSourceLabel(review))
    recordDesignScreen("native-producer-\(expected.profile)-review.png")
  }

  private func verifyNativeImmediateReview(_ expected: NativeCorpusCase) {
    let review = expected.review
    XCTAssertEqual(review.outputs.count, 1)
    let output = review.outputs[0]
    XCTAssertEqual(output.role, "owned_internal")
    XCTAssertEqual(output.pool, "ironwood")
    XCTAssertEqual(review.externalPaymentZat, 0)
    XCTAssertEqual(review.externalDebitZat, review.feeZat)
    verifyNativeCorpusSource(review)
    verifyNativeCorpusOutput(
      summary: "Migration output, \(corpusZec(output.amountZat))",
      poolLabel: "Change output, Ironwood",
      address: output.address,
      ownershipNote: "Stays in Account 0 · verified by this phone",
      output: output)
    verifyNativeCorpusGlobalFact("Network fee, \(corpusZec(review.feeZat))")
    verifyNativeCorpusGlobalFact("Total leaving Account 0\n\(corpusZec(review.externalDebitZat))")
    verifyNativeCorpusGlobalFact("Signing with\nAccount 0 · Zcash \(expected.network)")
    inspectNativeCorpusExpiry(review.expiryHeight)
    _ = revealNativeProducerOutputForCapture(nativeCorpusSourceLabel(review))
    recordDesignScreen("native-producer-\(expected.profile)-review.png")
  }

  private var nativeCorpusAccountLabel: String {
    name.contains("testPassphraseWalletNativeFlow") ? "Passphrase wallet (Account 0)" : "Account 0"
  }

  private func nativeCorpusSourceLabel(_ review: NativeCorpusReview) -> String {
    let selectedInput = review.inputs
      .filter { $0.authorization == "required" }
      .reduce(Int64(0)) { $0 + $1.valueZat }
    let pools = review.poolBalances
      .filter { $0.inputZat != 0 }
      .map { $0.pool.capitalized }
      .joined(separator: ", ")
    XCTAssertFalse(pools.isEmpty)
    return "From \(nativeCorpusAccountLabel), selected input \(corpusZec(selectedInput)), input pool \(pools)"
  }

  private func verifyNativeCorpusSource(_ review: NativeCorpusReview) {
    verifyNativeCorpusGlobalFact(nativeCorpusSourceLabel(review))
  }

  private func inspectNativeCorpusExpiry(_ height: Int) {
    let expiry = "Expires at block\n\(height)"
    let rows = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label == %@", expiry))
    XCTAssertEqual(rows.count, 0, "Support details must start collapsed")
    guard let open = nativeCorpusSupportControl() else { return }
    open.tap()
    verifyNativeCorpusGlobalFact(expiry)
    guard let close = nativeCorpusSupportControl() else { return }
    close.tap()
    let deadline = Date().addingTimeInterval(3)
    while rows.count != 0 && Date() < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    XCTAssertEqual(rows.count, 0, "Support details did not finish collapsing")
  }

  private func nativeCorpusSupportControl() -> XCUIElement? {
    let label = "Details for support"
    reveal(label)
    let query = app.buttons.matching(NSPredicate(format: "label == %@", label))
    XCTAssertEqual(query.count, 1, "Expected one exact support disclosure")
    let control = query.firstMatch
    let scroll = app.scrollViews.firstMatch
    XCTAssertTrue(scroll.exists)
    // The collapsed disclosure ends the scroll content and cannot be moved
    // into the upper capture band. Require a stable usable target in view.
    for _ in 0..<8 {
      let viewport = scroll.frame
      let frame = control.frame
      if control.isHittable && frame.height >= 44 && viewport.contains(frame) {
        guard waitForStableAction(label) else {
          XCTFail("Support disclosure did not settle before the tap")
          return nil
        }
        return control
      }
      if frame.midY < viewport.midY { app.swipeDown(velocity: .slow) }
      else { app.swipeUp(velocity: .slow) }
    }
    XCTFail("Support disclosure did not become a complete usable tap target")
    return nil
  }

  @discardableResult
  private func verifyNativeCorpusGlobalFact(_ label: String) -> XCUIElement {
    reveal(label)
    let query = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label == %@", label))
    XCTAssertEqual(query.count, 1, "Expected one exact native corpus fact: \(label)")
    XCTAssertTrue(query.firstMatch.isHittable, "Native corpus fact is not visible: \(label)")
    return query.firstMatch
  }

  private func nativeCorpusCard(summary: String) -> XCUIElement? {
    guard revealNativeProducerOutputForCapture(summary) != nil else { return nil }
    let summaryPredicate = NSPredicate(format: "label == %@", summary)
    let outputSummary = NSPredicate(format: "label MATCHES %@",
      #"^(To recipient|Recipient \d+ of \d+|Change retained(?: \d+ of \d+)?|Migration output), .+ ZEC$"#)
    let outputPool = NSPredicate(format: "label MATCHES %@", #"^(Recipient output|Change output), .+$"#)
    // Flutter exports the card's semantic parent with viewport-sized bounds;
    // its smaller visual-bounds node is a sibling of the actual facts.
    // Choose ancestry by structure and retain accessibility identity on scroll.
    let cards = app.otherElements.containing(summaryPredicate).allElementsBoundByAccessibilityElement
      .filter {
        let descendants = $0.descendants(matching: .any)
        let summaries = descendants.matching(outputSummary)
        return summaries.count == 1 && summaries.firstMatch.label == summary &&
          descendants.matching(outputPool).count == 1
      }
      .sorted { $0.descendants(matching: .any).count < $1.descendants(matching: .any).count }
    guard let card = cards.first else {
      XCTFail("Missing output card containing exact summary: \(summary)")
      return nil
    }
    let summaries = card.descendants(matching: .any).matching(summaryPredicate)
    XCTAssertEqual(summaries.count, 1, "Output card must contain its exact summary once: \(summary)")
    return card
  }

  @discardableResult
  private func revealNativeCorpusCardFact(
    _ label: String, in card: XCUIElement, summary: String
  ) -> XCUIElement? {
    let query = card.descendants(matching: .any)
      .matching(NSPredicate(format: "label == %@", label))
    XCTAssertEqual(query.count, 1, "Output card \(summary) must contain exact fact once: \(label)")
    for _ in 0..<16 {
      let field = query.firstMatch
      if field.exists && field.isHittable && !field.frame.isEmpty { return field }
      app.swipeUp(velocity: .slow)
    }
    XCTFail("Output card fact did not become visible for \(summary): \(label)")
    return nil
  }

  private func verifyNativeCorpusOutput(
    summary: String,
    poolLabel: String,
    address: String,
    ownershipNote: String?,
    output: NativeCorpusOutput
  ) {
    guard let card = nativeCorpusCard(summary: summary) else { return }
    if let ownershipNote {
      _ = revealNativeCorpusCardFact(ownershipNote, in: card, summary: summary)
    } else {
      XCTAssertEqual(card.descendants(matching: .any)
        .matching(NSPredicate(format: "label == %@", "This address belongs to Account 0")).count, 0)
    }
    _ = revealNativeCorpusCardFact(poolLabel, in: card, summary: summary)
    _ = revealNativeCorpusCardFact("Full address, \(address)", in: card, summary: summary)
    verifyNativeCorpusMemo(in: card, summary: summary, output: output)
  }

  private func verifyNativeCorpusMemo(
    in card: XCUIElement, summary: String, output: NativeCorpusOutput
  ) {
    XCTAssertEqual(output.memoKind, "empty")
    XCTAssertEqual(output.memoHex.count, 1024)
    XCTAssertNotNil(output.memoHex.range(of: "^[0-9a-f]{1024}$", options: .regularExpression))
    _ = revealNativeCorpusCardFact("Message", in: card, summary: summary)
    _ = revealNativeCorpusCardFact("Empty memo", in: card, summary: summary)
    guard let disclosure = revealNativeCorpusCardFact(
      "Inspect memo bytes", in: card, summary: summary) else { return }
    let rawMemos = card.descendants(matching: .any)
      .matching(NSPredicate(format: "label == %@", "Raw memo bytes, \(output.memoHex)"))
    XCTAssertEqual(rawMemos.count, 0, "Memo disclosure started open for \(summary)")
    disclosure.tap()
    for _ in 0..<20 where rawMemos.count != 1 {
      RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    XCTAssertEqual(rawMemos.count, 1, "Missing exact raw memo bytes for \(summary)")
    disclosure.tap()
    for _ in 0..<20 where rawMemos.count != 0 {
      RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    XCTAssertEqual(rawMemos.count, 0, "Memo disclosure did not close for \(summary)")
  }

  private func verifyNativeImmediateResponse(_ expected: NativeCorpusCase) {
    let migrated = expected.review.outputs.filter { $0.role == "owned_internal" && $0.pool == "ironwood" }
    XCTAssertEqual(migrated.count, 1)
    guard let output = migrated.first else { return }
    reveal("Amount")
    reveal(corpusZec(output.amountZat))
    reveal("To")
    reveal("This account")
    XCTAssertFalse(app.descendants(matching: .any)
      .matching(NSPredicate(format: "label == %@", "0 ZEC")).firstMatch.exists,
      "Immediate response must not present the zero external-payment amount")
    reveal("Signed migration details")
    XCTAssertTrue(element("Signed migration details").isHittable)
    tap("Signed migration details")
    reveal("Fees")
    tap("Signed migration details")

    let qr = app.images
      .matching(NSPredicate(format: "label BEGINSWITH %@", "Signed response QR frame ")).firstMatch
    let viewport = app.frame
    for _ in 0..<16 {
      let frame = qr.frame
      if qr.exists && !frame.isEmpty && frame.minY >= viewport.minY && frame.maxY <= viewport.maxY { return }
      app.swipeDown(velocity: .slow)
    }
    XCTFail("Immediate signed-response QR did not return fully into the capture viewport")
  }

  private func verifyNativeProducerInternalOutput(
    heading: String, pool: String, amount: String, address: String,
    hasPayments: Bool,
    currentSharedReview: Bool = false
  ) {
    let ownershipLabel = hasPayments
      ? "Back to Account 0 · verified by this phone"
      : "Belongs to Account 0 · verified by this phone"
    var observations: [String] = []
    for attempt in 0..<3 {
      let revealedTitle = currentSharedReview
        ? revealCurrentSharedReview(heading, captureBand: true)
        : revealNativeProducerOutputForCapture(heading)
      guard let title = revealedTitle else { return }
      let titleFrame = title.frame
      let viewport = app.frame
      guard titleFrame.minY >= viewport.minY + viewport.height * 0.16 &&
          titleFrame.maxY <= viewport.minY + viewport.height * 0.34 else {
        observations.append("attempt=\(attempt) heading left capture band: \(titleFrame)")
        continue
      }
      let candidates = app.buttons.matching(NSPredicate(format: "label == %@", "Full address"))
        .allElementsBoundByIndex.compactMap { element -> (XCUIElement, CGRect)? in
          guard element.exists, element.isHittable else { return nil }
          let frame = element.frame
          return !frame.isEmpty && frame.minY >= titleFrame.maxY
            ? (element, frame) : nil
        }.sorted { $0.1.minY < $1.1.minY }
      guard let (expand, expandFrame) = candidates.first else {
        if title.frame != titleFrame {
          observations.append("attempt=\(attempt) heading moved while locating its button")
          continue
        }
        XCTFail("Missing exact Full address button under native-producer internal output")
        return
      }
      let facts = [amount, ownershipLabel, pool].map { fact -> (String, Int) in
        let matches = app.descendants(matching: .any)
          .matching(NSPredicate(format: "label == %@", fact)).allElementsBoundByIndex
          .filter { element in
            guard element.exists, element.isHittable else { return false }
            let frame = element.frame
            return !frame.isEmpty &&
              frame.minY >= titleFrame.maxY && frame.maxY <= expandFrame.minY
          }
        return (fact, matches.count)
      }
      let finalTitle = title.frame
      let finalExpand = expand.frame
      observations.append("attempt=\(attempt) title=\(titleFrame)->\(finalTitle) " +
        "button=\(expandFrame)->\(finalExpand) facts=\(facts)")
      // Every row comparison uses the same anchors. If scrolling moved them
      // during collection, settle again before evaluating any fact count.
      if finalTitle != titleFrame || finalExpand != expandFrame { continue }
      let checkpoint = XCTAttachment(string: observations.joined(separator: "\n"))
      checkpoint.name = "native-producer-output-row-geometry.txt"
      checkpoint.lifetime = .keepAlways
      add(checkpoint)
      XCTAssertTrue(title.isHittable && expand.isHittable)
      for (fact, count) in facts {
        XCTAssertEqual(count, 1, "Missing or ambiguous exact internal-output fact: \(fact)")
      }
      if currentSharedReview {
        let visibleScrollViews = app.scrollViews.allElementsBoundByIndex.filter {
          $0.exists && !$0.frame.isEmpty && app.frame.intersects($0.frame)
        }
        guard visibleScrollViews.count == 1, let reviewScroll = visibleScrollViews.first else {
          XCTFail("Current shared review must expose exactly one visible scroll view")
          return
        }
        func visibleExactAddresses() -> [XCUIElement] {
          app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", address))
            .allElementsBoundByIndex.filter { element in
              guard element.exists, element.isHittable else { return false }
              let frame = element.frame
              return !frame.isEmpty && !frame.isNull &&
                !frame.isInfinite && reviewScroll.frame.contains(frame)
            }
        }

        func waitForStableAddressCount(_ expectedCount: Int) -> [XCUIElement]? {
          let deadline = Date().addingTimeInterval(5)
          var stableObservations = 0
          while Date() < deadline {
            let matches = visibleExactAddresses()
            if matches.count == expectedCount {
              stableObservations += 1
              if stableObservations >= 2 { return matches }
            } else {
              stableObservations = 0
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
          }
          return nil
        }

        guard visibleExactAddresses().isEmpty else {
          XCTFail("Current shared internal-output address must start collapsed")
          return
        }
        expand.tap()
        guard let expanded = waitForStableAddressCount(1), let exactAddress = expanded.first else {
          XCTFail("Current shared Full address did not expand exactly within its output row")
          return
        }
        XCTAssertEqual(exactAddress.label, address)
        XCTAssertTrue(exactAddress.isHittable,
          "Current shared exact internal-output address must be hittable in its output row")
        XCTAssertTrue(reviewScroll.frame.contains(exactAddress.frame),
          "Current shared exact internal-output address must fit fully inside the review scroll view")
        let expandedScreenshot = XCTAttachment(screenshot: app.screenshot())
        expandedScreenshot.name = "current-shared-\(heading)-expanded-address.png"
        expandedScreenshot.lifetime = .keepAlways
        add(expandedScreenshot)
        guard expand.isHittable else {
          XCTFail("Current shared Full address button must remain hittable for collapse")
          return
        }
        expand.tap()
        guard waitForStableAddressCount(0) != nil else {
          XCTFail("Current shared Full address did not collapse within its output row")
          return
        }
        return
      }
      expand.tap()
      let expandedAddress = app.descendants(matching: .any)
        .matching(NSPredicate(format: "label == %@", address)).firstMatch
      guard expandedAddress.waitForExistence(timeout: 5) else {
        XCTFail("Exact internal-output address did not appear after tapping its Full address button")
        return
      }
      if currentSharedReview { revealCurrentSharedReview(address) }
      else { reveal(address) }
      let addresses = app.descendants(matching: .any)
        .matching(NSPredicate(format: "label == %@", address)).allElementsBoundByIndex
        .filter { $0.isHittable && !$0.frame.isEmpty }
      XCTAssertEqual(addresses.count, 1, "Missing or ambiguous exact expanded internal-output address")
      return
    }
    let geometry = XCTAttachment(string: observations.joined(separator: "\n"))
    geometry.name = "native-producer-moving-output-row.txt"
    geometry.lifetime = .keepAlways
    add(geometry)
    XCTFail("Native-producer output row did not remain stable during fact collection")
  }

  private func settledNativeProducerHeading(
    _ label: String, observations: inout [String]
  ) -> (XCUIElement, CGRect)? {
    let deadline = Date().addingTimeInterval(5)
    var previous: CGRect?
    var unchanged = 0
    while Date() < deadline {
      let matches = app.descendants(matching: .any)
        .matching(NSPredicate(format: "label == %@", label)).allElementsBoundByIndex
        .compactMap { element -> (XCUIElement, CGRect)? in
          let frame = element.frame
          return frame.isEmpty ? nil : (element, frame)
        }
      guard matches.count == 1, let (element, frame) = matches.first else { return nil }
      unchanged = frame == previous ? unchanged + 1 : 0
      observations.append("settling label=\(label) frame=\(frame) unchanged=\(unchanged)")
      if unchanged >= 3 { return (element, frame) }
      previous = frame
      RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    }
    return nil
  }

  private func revealNativeProducerOutputForCapture(_ label: String) -> XCUIElement? {
    let viewport = app.frame
    let bandTop = viewport.minY + viewport.height * 0.16
    let bandBottom = viewport.minY + viewport.height * 0.34
    var observations: [String] = []

    // Plain review labels need not be exported as XCUI staticText elements.
    // Re-query exact labels after each bounded scroll and reject ambiguity.
    search: for reverseSearch in [false, true] {
      for _ in 0..<16 {
        let matches = app.descendants(matching: .any)
          .matching(NSPredicate(format: "label == %@", label)).allElementsBoundByIndex
        let visible = matches.filter { $0.isHittable && !$0.frame.isEmpty }
        observations.append("reverse=\(reverseSearch) " + matches.map {
          "type=\($0.elementType.rawValue) frame=\($0.frame) hittable=\($0.isHittable)"
        }.joined(separator: "; "))
        if visible.count > 1 { break search }
        let candidate = visible.first ?? (matches.count == 1 ? matches.first : nil)
        if candidate != nil, let (candidate, frame) = settledNativeProducerHeading(label, observations: &observations) {
          if candidate.isHittable && frame.minY >= bandTop && frame.maxY <= bandBottom {
            return candidate
          }
          let distance = frame.midY - ((bandTop + bandBottom) / 2)
          let travel = min(max(abs(distance) / viewport.height, 0.12), 0.45)
          let startY: CGFloat = distance > 0 ? 0.72 : 0.28
          let endY = distance > 0 ? startY - travel : startY + travel
          // Stop at the end of a slow drag before lifting to avoid a fling.
          app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: startY))
            .press(forDuration: 0.05, thenDragTo:
              app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: endY)),
              withVelocity: .slow, thenHoldForDuration: 0.3)
        } else {
          let startY: CGFloat = reverseSearch ? 0.28 : 0.72
          let endY: CGFloat = reverseSearch ? 0.72 : 0.28
          app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: startY))
            .press(forDuration: 0.05, thenDragTo:
              app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: endY)),
              withVelocity: .slow, thenHoldForDuration: 0.3)
        }
      }
    }

    let geometry = XCTAttachment(string: "Exact output label: \(label)\n" + observations.joined(separator: "\n"))
    geometry.name = "native-producer-output-geometry.txt"
    geometry.lifetime = .keepAlways
    add(geometry)
    XCTFail("Missing, ambiguous, or misplaced exact native-producer output label: \(label)")
    return nil
  }

  func testBasicNavigationAvoidsKeyAccessPrompt() throws {
    XCTAssertNil(twoAppNamespace)
    tap("Create a wallet")
    for label in ["Use a dedicated phone", "Install current OS updates", "Turn off radios", "Prepare a private space"] { tap(label) }
    tap("Check device protection")
    tap("Inspect protection")
    restoreFixture()
    recordDesignScreen("basic-home.png")
    tap("Settings")
    XCTAssertFalse(app.alerts["Synthetic key access"].exists)
    recordDesignScreen("basic-settings.png")
    tap("Protection")
    XCTAssertFalse(app.alerts["Synthetic key access"].exists)
    recordDesignScreen("basic-security.png")
    tap("Back")
    wait("Settings")
    XCTAssertFalse(app.alerts["Synthetic key access"].exists)
    recordDesignScreen("basic-settings-after-back.png")
    tap("Back")
    waitForLockedHome()
    XCTAssertFalse(app.alerts["Synthetic key access"].exists)
    recordDesignScreen("basic-home-after-back.png")
  }

  func testAccountNameAndQrPresentationLifetime() throws {
    XCTAssertNil(twoAppNamespace)
    XCTAssertFalse(multipleRecipient || independentBatch)
    tap("Create a wallet")
    for label in ["Use a dedicated phone", "Install current OS updates", "Turn off radios", "Prepare a private space"] {
      tap(label)
    }
    tap("Check device protection")
    tap("Inspect protection")
    restoreFixture()

    tap("Settings")
    tap("Account name")
    let input = app.textFields.firstMatch
    XCTAssertTrue(input.waitForExistence(timeout: 10))
    input.tap()
    input.typeText(String(repeating: "n", count: 49))
    tap("Save")
    wait("This name is too long. Try a shorter name.")
    tap("Cancel")
    wait("Settings")
    reveal("Account 0")

    tap("Account name")
    let validInput = app.textFields.firstMatch
    XCTAssertTrue(validInput.waitForExistence(timeout: 10))
    validInput.tap()
    validInput.typeText("Field signer")
    tap("Save")
    wait("Field signer")
    tap("Back")
    wait("Field signer (Account\u{00A0}0)")

    app.terminate()
    app.launchArguments = [
      "--seal-app-e2e", "--seal-presentation-preferences-e2e", "--seal-presentation-resume",
    ]
    app.launch()
    wait("Field signer (Account\u{00A0}0)")

    revealAccountQr()
    let brightnessApplied = DarwinSignal(
      test: self,
      name: "com.chainapsis.seal.presentation-e2e.manual-brightness-applied"
    )
    DarwinSignal.post("com.chainapsis.seal.presentation-e2e.manual-brightness")
    wait(for: [brightnessApplied.expectation], timeout: 10)
    tap("Done")
    waitForNamedHome()

    revealAccountQr()
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) ||
                  app.state == .runningBackgroundSuspended)
    app.activate()
    waitForNamedHome()
    XCTAssertFalse(element("Scan with your wallet app").exists)
  }

  func testColdLaunchViewingLifetime() throws {
    XCTAssertNil(twoAppNamespace)
    XCTAssertFalse(multipleRecipient || independentBatch)
    tap("Create a wallet")
    for label in ["Use a dedicated phone", "Install current OS updates", "Turn off radios", "Prepare a private space"] {
      tap(label)
    }
    tap("Check device protection")
    tap("Inspect protection")
    restoreFixture()

    app.terminate()
    app.launchArguments = [
      "--seal-app-e2e", "--seal-presentation-preferences-e2e",
      "--seal-presentation-resume", "--seal-cold-entry-e2e",
    ]
    app.launch()
    XCTAssertTrue(app.alerts["Synthetic key access"].waitForExistence(timeout: 15))
    captureColdEntrySnapshot("cold-pending")
    authenticate("Allow")
    waitForLockedHome()
    captureColdEntrySnapshot("cold-ready")

    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) ||
                  app.state == .runningBackgroundSuspended)
    app.activate()
    waitForLockedHome()
    XCTAssertFalse(app.alerts["Synthetic key access"].exists)
    captureColdEntrySnapshot("resume-ready")
  }

  private func captureColdEntrySnapshot(_ action: String) {
    let prefix = "com.chainapsis.seal.presentation-e2e.custody-\(action)"
    let written = DarwinSignal(test: self, name: prefix + "-written")
    DarwinSignal.post(prefix)
    wait(for: [written.expectation], timeout: 10)
  }

  /// Public fixtures cross the real Flutter route, native consent sheet and
  /// native adoption ABI. The key-access alert remains synthetic custody.
  func testNetworkAdoptionFlow() throws {
    XCTAssertNil(twoAppNamespace)
    XCTAssertFalse(multipleRecipient || independentBatch)
    let network = try XCTUnwrap(ProcessInfo.processInfo.environment["SEAL_ADOPTION_NETWORK"])
    let scenarios = network == "mainnet"
      ? ["consent-cancel", "auth-denied", "background-consent", "background-auth",
         "success", "postcommit", "foreign", "corrupt-marker", "corrupt-record"]
      : ["reverse", "unadoptable"]
    for (index, scenario) in scenarios.enumerated() {
      if index > 0 { launchNetworkAdoption(scenario) }
      try runNetworkAdoption(scenario, network: network)
    }
  }

  private func launchNetworkAdoption(_ scenario: String, resume: Bool = false) {
    app.terminate()
    app.launchArguments = ["--seal-app-e2e", "--seal-network-adoption-e2e",
                           "--seal-adoption-scenario", scenario]
    if resume { app.launchArguments.append("--seal-adoption-resume") }
    app.launch()
  }

  private func captureNetworkAdoption(_ scenario: String, _ label: String) {
    let prefix = "com.chainapsis.seal.network-adoption-e2e.\(scenario)."
    let written = DarwinSignal(test: self, name: prefix + label + "-written")
    DarwinSignal.post(prefix + "capture-" + label)
    wait(for: [written.expectation], timeout: 10)
  }

  private func runNetworkAdoption(_ scenario: String, network: String) throws {
    var actions: [[String: Any]] = []
    func observed(_ label: String) {
      actions.append(["sequence": actions.count + 1, "kind": "ui", "label": label])
    }
    func snapshot(_ label: String) {
      captureNetworkAdoption(scenario, label)
      observed("snapshot-" + label)
    }
    var terminalRoute = "blocked"
    if ["foreign", "reverse", "unadoptable", "corrupt-marker"].contains(scenario) {
      wait(scenario == "corrupt-marker" ? "Vault data could not be validated" : "Vault network differs")
      XCTAssertFalse(element("Update vault for Mainnet").exists)
      XCTAssertFalse(element("Finish Mainnet update").exists)
      XCTAssertFalse(element("Scan request").exists)
      XCTAssertFalse(app.alerts["Synthetic key access"].exists)
      XCTAssertFalse(app.buttons["networkAdoption.confirm"].exists)
      observed("blocked-without-consent-or-key-access")
      snapshot("terminal")
    } else {
      wait("Vault update available")
      XCTAssertFalse(app.alerts["Synthetic key access"].exists)
      observed("adoption-required")
      tap("Update vault for Mainnet")
      wait("Use this wallet on Zcash Mainnet")
      XCTAssertFalse(app.alerts["Synthetic key access"].exists)
      observed("native-consent-before-key-access")
      snapshot("sheet")
      if scenario == "consent-cancel" {
        tap("Cancel")
        observed("native-cancel")
      } else if scenario == "background-consent" {
        backgroundNetworkAdoption()
        observed("background-before-consent")
      } else {
        tap("Use on Mainnet")
        observed("native-confirm")
        XCTAssertTrue(app.alerts["Synthetic key access"].waitForExistence(timeout: 15))
        if scenario == "background-auth" {
          authenticate("Allow after delay")
          observed("delayed-authentication-scheduled")
          backgroundNetworkAdoption(waitForDelayedAuthentication: true)
          observed("background-during-key-access")
        } else {
          authenticate(scenario == "auth-denied" ? "Deny" : "Allow")
          observed(scenario == "auth-denied" ? "authentication-denied" : "authentication-allowed")
        }
      }

      if scenario == "success" {
        waitForLockedHome()
        observed("locked-home")
        snapshot("complete")
        terminalRoute = "locked-home"
      } else if scenario == "postcommit" {
        wait("The vault update needs to be checked again before signing.")
        XCTAssertFalse(element("Scan request").exists)
        XCTAssertFalse(app.alerts["Synthetic key access"].exists)
        observed("postcommit-blocked")
        snapshot("blocked")
        launchNetworkAdoption(scenario, resume: true)
        observed("process-restarted")
        wait("Vault update incomplete")
        XCTAssertFalse(element("Scan request").exists)
        XCTAssertFalse(app.alerts["Synthetic key access"].exists)
        observed("reconciliation-required")
        snapshot("resumed")
        tap("Finish Mainnet update")
        wait("Finish this phone's Mainnet update")
        XCTAssertFalse(app.alerts["Synthetic key access"].exists)
        observed("native-reconciliation-consent")
        tap("Finish update")
        observed("native-finish")
        authenticate("Allow")
        observed("reconciliation-authentication-allowed")
        waitForLockedHome()
        observed("locked-home")
        snapshot("complete")
        terminalRoute = "locked-home"
      } else {
        if scenario == "corrupt-record" {
          wait("Vault update did not complete. Inspect storage before trying again.")
          observed("corrupt-record-refused")
        } else {
          wait(scenario == "auth-denied"
            ? "Device authentication was denied. Your stored vault was not changed."
            : "Vault update cancelled. Your stored vault was not changed.")
          observed(scenario == "auth-denied" ? "adoption-denied" : "adoption-cancelled")
        }
        // Public metadata remains legacy even when protected validation fails.
        // Observe the route as well as the operation's transient result copy.
        wait("Vault update available")
        reveal("Update vault for Mainnet")
        XCTAssertTrue(element("Update vault for Mainnet").isEnabled)
        terminalRoute = "adoption-required"
        XCTAssertFalse(element("Scan request").exists)
        XCTAssertFalse(app.alerts["Synthetic key access"].exists)
        snapshot("terminal")
      }
    }
    recordDesignScreen("network-adoption-\(network)-\(scenario)-terminal.png")
    try recordPublicDesignReceipt([
      "schema": "seal.ios-network-adoption-ui.v1", "syntheticCustodyOnly": true,
      "buildNetwork": network, "scenario": scenario, "actions": actions,
      "terminalRoute": terminalRoute,
    ], name: "seal-ios-network-adoption-ui-\(scenario).json")
  }

  private func backgroundNetworkAdoption(waitForDelayedAuthentication: Bool = false) {
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) ||
                  app.state == .runningBackgroundSuspended)
    if waitForDelayedAuthentication { Thread.sleep(forTimeInterval: 2.2) }
    app.activate()
  }

  private func waitForNamedHome() {
    wait("Scan request")
    wait("Field signer (Account\u{00A0}0)")
    XCTAssertFalse(app.alerts["Synthetic key access"].exists)
  }

  private func revealAccountQr() {
    tap("Connect a wallet app")
    tap("I understand this shares viewing access")
    tap("Show account QR")
    authenticate("Allow")
    wait("Scan with your wallet app")
  }

  private func restorePublicFixtureForDesign() throws -> String {
    XCTAssertNil(twoAppNamespace)
    XCTAssertFalse(multipleRecipient || independentBatch)
    let revision = try XCTUnwrap(
      ProcessInfo.processInfo.environment["SEAL_EXPECTED_SOURCE_REVISION"]
    )
    XCTAssertNotNil(revision.range(of: "^[0-9a-f]{40}$", options: .regularExpression))
    wait("Your own path.")
    // This selects the setup intent only. Never invoke native generation in
    // the recordable case; restoreFixture enters the known public mnemonic.
    tap("Create a wallet")
    for label in ["Use a dedicated phone", "Install current OS updates", "Turn off radios", "Prepare a private space"] { tap(label) }
    tap("Check device protection")
    tap("Inspect protection")
    restoreFixture(captureDesign: true)
    return revision
  }

  func testPublicPersistedEntryDesign() throws {
    let revision = try restorePublicFixtureForDesign()
    assertPublicHomeAfterEntry()
    tap("Settings")
    recordDesignScreen("haze-entry-settings.png")
    tap("Back")
    assertPublicHomeAfterEntry()
    recordDesignScreen("haze-entry-home-after-back.png")
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) ||
                  app.state == .runningBackgroundSuspended)
    app.activate()
    assertPublicHomeAfterEntry()
    recordDesignScreen("haze-entry-home-after-resume.png")
    try recordPublicDesignReceipt([
      "schema": "haze.public-persisted-entry.v1",
      "sourceRevision": revision,
      "syntheticOnly": true,
      "nativeGenerationInvoked": false,
      "lockedHomeObservedAfter": ["restore", "settings-back", "background-return"],
      "normalSpeedMotionReviewed": false,
      "continuousNoReplayObservation": false,
      "realOSAuthenticationEstablished": false,
    ], name: "haze-public-persisted-entry.json")
  }

  func testPublicRecoveryDesign() throws {
    let revision = try restorePublicFixtureForDesign()
    assertPublicHomeAfterEntry()
    openSettings()
    tap("Protection")
    recordDesignScreen("haze-recovery-security.png")
    tap("Back")
    tap("View recovery words")
    wait("View in private")
    recordDesignScreen("haze-recovery-consent.png")
    tap("I am in a private place and will keep these words secret")
    tap("Authenticate to view words")
    authenticate("Allow")
    for page in 0..<4 {
      guard element("Your recovery words").waitForExistence(timeout: 10) else {
        failAfterConcealingUnverifiedPhrase()
        return
      }
      let first = page * 6 + 1
      let last = page * 6 + 6
      let words = app.descendants(matching: .any)
        .matching(NSPredicate(format: "label MATCHES %@", "^Recovery word [0-9]+$"))
      guard words.count == 6 else {
        failAfterConcealingUnverifiedPhrase()
        return
      }
      // Do not print an unexpected value or save a screenshot before checking
      // that this modal still contains only the public fixture.
      for position in first...last {
        let word = words.matching(
          NSPredicate(format: "label == %@", "Recovery word \(position)")
        ).firstMatch
        guard word.exists, word.value as? String == (position == 24 ? "art" : "abandon") else {
          failAfterConcealingUnverifiedPhrase()
          return
        }
      }
      recordDesignScreen("haze-recovery-page-\(page + 1)-entry.png")
      let next = page < 3 ? "Next words" : "Done viewing"
      reveal(next)
      XCTAssertTrue(element(next).isHittable && element(next).isEnabled)
      recordDesignScreen("haze-recovery-page-\(page + 1)-action.png")
      tap(next)
    }
    wait("Recovery words hidden.")
    XCTAssertFalse(element("Your recovery words").exists)
    recordDesignScreen("haze-recovery-hidden.png")
    tap("Close phrase viewing")
    reveal("View recovery words")
    tap("Back")
    assertPublicHomeAfterEntry()

    try recordPublicDesignReceipt([
      "schema": "haze.public-recovery-design.v1",
      "sourceRevision": revision,
      "syntheticOnly": true,
      "nativeGenerationInvoked": false,
      "lockedHomeObservedAfter": ["restore", "phrase-done"],
      "publicWordPageCounts": [6, 6, 6, 6],
      "normalSpeedMotionReviewed": false,
      "continuousNoReplayObservation": false,
      "realOSAuthenticationEstablished": false,
    ], name: "haze-public-recovery-design.json")
  }

  private func failAfterConcealingUnverifiedPhrase() {
    XCUIDevice.shared.press(.home)
    let backgrounded = app.wait(for: .runningBackground, timeout: 10) ||
      app.state == .runningBackgroundSuspended
    if backgrounded {
      app.activate()
      let cancelled = element("Phrase viewing cancelled.").waitForExistence(timeout: 10)
      if cancelled && !element("Your recovery words").exists {
        XCTFail("Public fixture validation failed; native viewing was concealed and cancelled")
        return
      }
    }
    XCUIDevice.shared.press(.home)
    let concealed = app.wait(for: .runningBackground, timeout: 10) ||
      app.state == .runningBackgroundSuspended
    XCTFail(concealed
      ? "Public fixture validation failed; background confirmed but cleanup was not confirmed"
      : "Public fixture validation failed; background and cleanup remain unconfirmed after two Home attempts")
  }

  private func recordPublicDesignReceipt(_ receipt: [String: Any], name: String) throws {
    let data = try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys])
    let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  private func assertPublicHomeAfterEntry() {
    waitForLockedHome()
    XCTAssertFalse(element("Wallet ready").exists)
    XCTAssertFalse(app.buttons["Continue"].exists)
    XCTAssertTrue(element("Settings").isHittable)
  }

  func testBasicRecoveryAccountAddressPhraseAndRetirementWithoutSigning() throws {
    XCTAssertNil(twoAppNamespace)
    XCTAssertFalse(multipleRecipient || independentBatch)
    try runNativeRecoveryAccountAddressPhraseAndRetirement(includeExpandedSigning: false)
  }

  func testPassphraseWalletNativeFlow() throws {
    XCTAssertNil(twoAppNamespace)
    XCTAssertFalse(multipleRecipient || independentBatch)
    restorePublicFixtureForPassphraseTest()
    capturePassphraseEvidence("restored")

    openSettings()
    tap("Open a passphrase wallet")
    wait("Open a passphrase wallet")
    recordDesignScreen("passphrase-overlay-light.png")

    let first = app.secureTextFields["Passphrase"]
    let confirmation = app.secureTextFields["Confirm passphrase"]
    XCTAssertTrue(first.waitForExistence(timeout: 10))
    XCTAssertTrue(confirmation.exists)
    first.tap(); first.typeText(" public café passphrase ")
    confirmation.tap(); confirmation.typeText(" public cafe passphrase ")
    tap("Open wallet")
    wait("The passphrases do not match.")
    XCTAssertFalse(app.alerts["Synthetic key access"].exists)
    capturePassphraseEvidence("mismatch")

    XCTAssertTrue(first.waitForExistence(timeout: 10))
    let fill = "com.chainapsis.seal.passphrase-e2e.fill-public-fixture"
    let filled = DarwinSignal(test: self, name: fill + "-written")
    DarwinSignal.post(fill)
    wait(for: [filled.expectation], timeout: 10)
    tap("Open wallet")
    authenticate("Deny")
    wait("Unlock was cancelled. Try again to open this wallet.")
    wait("Try passcode again")
    recordDesignScreen("passphrase-overlay-retry.png")
    capturePassphraseEvidence("denied")

    tap("Try passcode again")
    authenticate("Allow")
    wait("Passphrase wallet opened.")
    wait("Close passphrase wallet")
    capturePassphraseEvidence("opened")

    tap("Back")
    tap("Back")
    wait("Passphrase wallet (Account\u{00A0}0)")
    tap("Connect a wallet app")
    tap(renderedConditionalLabel(
      regular: "I understand this shares viewing access",
      compact: "Share viewing access"
    ))
    tap("Show account QR")
    authenticate("Allow")
    wait("Scan with your wallet app")
    let accountQrFrames = captureAccountQrFrames(attachmentPrefix: "passphrase-account")
    XCTAssertTrue((1...6).contains(accountQrFrames))
    capturePassphraseEvidence("account")
    tap("Hide account QR")
    waitForPassphraseHome()

    tap("Scan request")
    allowCameraIfPrompted()
    wait("Review payment")
    XCTAssertFalse(app.alerts["Synthetic key access"].exists)
    try verifyPassphraseHiddenReview()
    capturePassphraseEvidence("firstReview")
    slideToSign()
    authenticate("Deny")
    wait("Signing stopped. Scan a new request when you are ready.")
    XCTAssertFalse(element("Show to your wallet app").exists)
    capturePassphraseEvidence("signingDenied")

    tap("Try again")
    wait("Review payment")
    XCTAssertFalse(app.alerts["Synthetic key access"].exists)
    try verifyPassphraseHiddenReview()
    capturePassphraseEvidence("secondReview")
    slideToSign()
    authenticate("Allow")
    wait("Show to your wallet app")
    capturePassphraseEvidence("signed")
    let responseQrFrames = captureExpandedResponse(profile: "passphrase-hidden")
    tap("My wallet scanned it")
    waitForPassphraseHome()

    openSettings()
    tap("Close passphrase wallet")
    wait("Passphrase wallet closed.")
    wait("Open a passphrase wallet")
    capturePassphraseEvidence("closed")
    tap("Back")
    tap("Back")
    waitForLockedHome()
    XCTAssertFalse(element("Passphrase wallet (Account\u{00A0}0)").exists)
    XCTAssertFalse(app.alerts["Synthetic key access"].exists)

    try recordPublicDesignReceipt([
      "schema": "seal.ios-passphrase-ui.v1",
      "syntheticOnly": true,
      "systemAuthenticationExercised": false,
      "passphraseFixture": "public Unicode fixture with preserved surrounding spaces",
      "passphraseInput": "injected into the actual native secure fields by the excluded E2E adapter",
      "accountQrFrames": accountQrFrames,
      "viewportPoints": ["width": Double(app.frame.width), "height": Double(app.frame.height)],
      "cases": [
        "mismatchBeforeAuthentication", "nativeFieldPublicFixtureInjection",
        "credentialDenialAndRetry", "selectedAccountQr", "firstReviewWithoutKeyAccess",
        "deniedSigningWithoutResponse", "secondReviewWithoutKeyAccess",
        "freshProtectedSigningRead", "signedResponseQr", "freshCorrelationClose",
        "baseWarmReturn",
      ],
      "responseQrFrames": responseQrFrames,
    ], name: "passphrase-ui.json")
  }

  func testPassphraseOverlayVisualOnly() {
    restorePublicFixtureForPassphraseTest()
    openSettings()
    tap("Open a passphrase wallet")
    wait("Open a passphrase wallet")
    let first = app.secureTextFields["Passphrase"]
    XCTAssertTrue(first.waitForExistence(timeout: 10))
    first.tap()
    let open = app.buttons["Open wallet"]
    for _ in 0..<4 where !open.isHittable { app.swipeUp() }
    XCTAssertTrue(open.isHittable)
    XCTAssertTrue(app.buttons["Cancel"].exists)
    recordDesignScreen("passphrase-overlay-visual.png")
    if !app.buttons["Cancel"].isHittable { app.swipeUp() }
    XCTAssertTrue(app.buttons["Cancel"].isHittable)
    app.buttons["Cancel"].tap()
    reveal("Opening cancelled.")
    XCTAssertFalse(app.alerts["Synthetic key access"].exists)
  }

  func testNativeRecoveryAccountSigningAndReceiveAddressOwnership() throws {
    if let twoAppNamespace {
      try runTwoAppDynamicOrdinarySigningRoundTrip(namespace: twoAppNamespace)
      return
    }
    XCTAssertTrue(
      multipleRecipient || independentBatch,
      "Ordinary signing is covered by testSharedSpendV2SigningFlow"
    )
    try runNativeRecoveryAccountAddressPhraseAndRetirement(includeExpandedSigning: true)
  }

  private func runNativeRecoveryAccountAddressPhraseAndRetirement(
    includeExpandedSigning: Bool
  ) throws {
    wait("Your own path.")
    recordDesignScreen("haze-welcome.png")
    tap("Create a wallet")
    wait("Use a dedicated phone")
    recordDesignScreen("haze-preparation.png")
    for label in ["Use a dedicated phone", "Install current OS updates", "Turn off radios", "Prepare a private space"] { tap(label) }
    tap("Check device protection")
    tap("Inspect protection")
    wait("Create wallet")
    recordDesignScreen("haze-protection.png")
    tap("Create wallet")
    tap("Cancel")
    reveal("Vault setup cancelled.")
    recordDesignScreen("haze-create-cancelled.png")
    restoreFixture(captureDesign: true, exerciseEditReturn: true)
    tap("Connect a wallet app")
    tap(renderedConditionalLabel(
      regular: "I understand this shares viewing access",
      compact: "Share viewing access"
    ))
    tap("Show account QR")
    authenticate("Deny")
    wait("Authentication was cancelled. Reveal the account only when you are ready.")
    tap(renderedConditionalLabel(
      regular: "I understand this shares viewing access",
      compact: "Share viewing access"
    ))
    tap("Show account QR")
    authenticate("Allow")
    wait("Scan with your wallet app")
    if !includeExpandedSigning {
      captureAccountQrFrames(attachmentPrefix: "app-account")
    }
    tap("Hide account QR")
    waitForLockedHome()
    if includeExpandedSigning {
      for _ in 0..<6 { app.swipeDown() }
      tap("Scan request")
      wait("Review before you sign")
      if independentBatch {
        tap("Multiple transactions")
        tap("Start scan")
        allowCameraIfPrompted()
        authenticate("Allow")
        wait("Review transactions")
        recordDesignScreen("haze-independent-review-top.png")
        let flows = independentBatchFlows()
        let recipientTotal = flows.reduce(Int64(0)) {
          $0 + $1.recipients.reduce(Int64(0)) { $0 + $1.amount }
        }
        let feeTotal = flows.reduce(Int64(0)) { $0 + $1.fee }
        for label in ["Total leaving Account 0", amount(recipientTotal + feeTotal),
                      "Recipients receive", amount(recipientTotal), "Network fees", amount(feeTotal),
                      "3 independent transactions"] { reveal(label) }
        for (index, flow) in flows.enumerated() {
          revealHeadingForCapture("Transaction \(index + 1)")
          verifyTransactionValueFlow(
            flow,
            sharedFields: index == 0,
            includeDecisionTotal: false,
            capturePrefix: "haze-independent-transaction-\(index + 1)"
          )
        }
        holdApproval(capture: "haze-independent-review-approval.png")
        authenticate("Allow")
        wait("Signed response")
        captureExpandedResponse(profile: "independent-transaction-batch")
        tap("My wallet scanned it")
        wait("Signed locally")
        tap("Back to home")
        waitForLockedHome()
        return
      }
      tap("Multiple recipients")
      tap("Start scan")
      allowCameraIfPrompted()
      authenticate("Allow")
      wait("Review recipients")
      recordDesignScreen("haze-multiple-review-top.png")
      verifyTransactionValueFlow(
        multipleRecipientFlow(), capturePrefix: "haze-multiple"
      )
      holdApproval(capture: "haze-multiple-review-approval.png")
      authenticate("Allow")
      wait("Signed response")
      captureExpandedResponse(profile: "multiple-recipient")
      tap("My wallet scanned it")
      wait("Signed locally")
      tap("Back to home")
      waitForLockedHome()
      return
    }
    let addressesURL = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "receive-addresses", withExtension: "json"))
    let fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: addressesURL)) as! [String: Any]
    let cases = fixture["cases"] as! [[String: String]]
    for (index, name) in ["rotated_external", "rotated_external", "internal_change", "other_account"].enumerated() {
      tap("Check receive address")
      wait("Check a receiving address")
      tap("Scan address")
      allowCameraIfPrompted()
      let title = name == "rotated_external" ? "This address belongs to Account\u{00A0}0" :
        name == "internal_change" ? "This is a change address" : "Not from this wallet"
      wait(title)
      reveal(cases.first { $0["name"] == name }!["address"]!)
      for fact in ["Wallet account", "Account\u{00A0}0", "Wallet network", "Zcash testnet", "Shielded pool", "Orchard"] { reveal(fact) }
      if name != "rotated_external" {
        XCTAssertFalse(element("This address belongs to Account\u{00A0}0").exists)
      }
      // The public adapter intentionally repeats the external case. Capture
      // its second presentation so attachment names remain unique.
      if index > 0 {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "app-address-\(name).png"
        screenshot.lifetime = .keepAlways
        add(screenshot)
      }
      tap("Hide and return home")
      waitForLockedHome()
      XCTAssertFalse(element("Checked address").exists)
    }
    openSettings()
    tap("View recovery words")
    let consent = renderedConditionalLabel(
      regular: "I am in a private place and will keep these words secret",
      compact: "Keep these words private"
    )
    tap(consent); tap("Authenticate to view words"); authenticate("Deny")
    wait("Phrase viewing cancelled.")
    var pageCounts: [Int] = []
    tap(consent); tap("Authenticate to view words"); authenticate("Allow")
    for page in 0..<4 {
      wait("Your recovery words")
      reveal("Words \(page * 6 + 1)–\(page * 6 + 6) of 24")
      let words = app.descendants(matching: .any).matching(NSPredicate(format: "label MATCHES %@", "^Recovery word [0-9]+$"))
      XCTAssertEqual(words.count, 6)
      pageCounts.append(words.count)
      for position in page * 6..<(page * 6 + 6) {
        let word = words.matching(NSPredicate(format: "label == %@", "Recovery word \(position + 1)")).firstMatch
        XCTAssertTrue(word.exists)
        XCTAssertEqual(word.value as? String, position == 23 ? "art" : "abandon")
      }
      XCTAssertEqual(app.textFields.count, 0); XCTAssertEqual(app.textViews.count, 0)
      if page == 0 {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "app-phrase-view.png"; screenshot.lifetime = .keepAlways; add(screenshot)
      }
      if page == 1 {
        tap("Previous words")
        wait("Words 1–6 of 24")
        tap("Next words")
        wait("Words 7–12 of 24")
      }
      tap(page < 3 ? "Next words" : "Done viewing")
    }
    wait("Recovery words hidden.")
    XCTAssertFalse(element("Your recovery words").exists)
    tap(consent); tap("Authenticate to view words"); authenticate("Allow")
    wait("Your recovery words"); tap("Hide recovery words")
    wait("Recovery words hidden.")
    tap(consent); tap("Authenticate to view words"); authenticate("Allow")
    wait("Your recovery words")
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
    app.activate()
    wait("Phrase viewing cancelled.")
    XCTAssertFalse(element("Your recovery words").exists)
    let phraseCases = try JSONSerialization.data(withJSONObject: ["syntheticOnly": true,
      "cases": ["denied", "fourPages", "previousRoundTrip", "hide", "background"], "wordCounts": pageCounts], options: [.sortedKeys])
    let record = XCTAttachment(data: phraseCases, uniformTypeIdentifier: "public.json")
    record.name = "app-phrase-cases.json"; record.lifetime = .keepAlways; add(record)
    tap("Close phrase viewing"); reveal("View recovery words")
    openRemoval()
    reveal("Remove wallet")
    XCTAssertFalse(app.buttons["Remove wallet"].isEnabled)
    let removalScreenshot = XCTAttachment(screenshot: app.screenshot())
    removalScreenshot.name = "app-retirement-confirm.png"; removalScreenshot.lifetime = .keepAlways; add(removalScreenshot)
    tap("Keep wallet")
    wait("Removal cancelled. Your wallet has not been removed by this attempt.")
    tap("Keep wallet"); reveal("View recovery words")
    openRemoval()
    tap("I have a recovery copy or have verified that my funds moved")
    XCTAssertTrue(app.buttons["Remove wallet"].isEnabled)
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
    app.activate()
    wait("Removal cancelled. Your wallet has not been removed by this attempt.")
    tap("Keep wallet"); reveal("View recovery words")
    tap("View recovery words"); tap(consent); tap("Authenticate to view words")
    authenticate("Return corrupt fixture")
    wait("Vault data could not be validated")
    XCTAssertFalse(element("Your recovery words").exists)
    XCTAssertFalse(element("Inspect storage again").exists)
    XCTAssertFalse(element("Create wallet").exists)
    let faultScreenshot = XCTAttachment(screenshot: app.screenshot())
    faultScreenshot.name = "app-custody-fault-view.png"; faultScreenshot.lifetime = .keepAlways; add(faultScreenshot)
    tap("Review recovery steps"); wait("Recover on another signer")
    tap("My recovery words may be exposed"); wait("Protect a fresh wallet")
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
    app.activate(); wait("Protect a fresh wallet")
    tap("Back to storage status"); wait("Vault data could not be validated")
    XCTAssertFalse(element("Inspect storage again").exists)
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
    app.activate(); wait("Vault data could not be validated")
    let faultCases = try JSONSerialization.data(withJSONObject: ["schema": "seal.custody-fault-ui.v1",
      "syntheticOnly": true, "fault": "corrupt", "custodyRetained": true,
      "cases": ["protectedRead", "blocked", "noPublicRetry", "deviceFaultGuide", "exposureGuide", "background", "back"]], options: [.sortedKeys])
    let faultRecord = XCTAttachment(data: faultCases, uniformTypeIdentifier: "public.json")
    faultRecord.name = "app-custody-fault-cases.json"; faultRecord.lifetime = .keepAlways; add(faultRecord)
    removeFixture()
    XCTAssertFalse(element("Vault data could not be validated").exists)
    tap("Create a wallet")
    for label in ["Use a dedicated phone", "Install current OS updates", "Turn off radios", "Prepare a private space"] { tap(label) }
    tap("Check device protection"); tap("Check protection again")
    restoreFixture()
    openSettings(); reveal("View recovery words")
    removeFixture()
    XCTAssertFalse(element("Vault data could not be validated").exists)
    XCTAssertFalse(app.alerts["Synthetic key access"].exists)
    let retirementCases = try JSONSerialization.data(withJSONObject: ["schema": "seal.ios-retirement-app.v1", "syntheticOnly": true,
      "cases": ["nativeCheckbox", "cancelledHealthy", "preconfirmBackground", "corruptVault", "freshEmptyAfterRemoval",
        "freshRestore", "healthyVault", "nativeConfirmation", "noProtectedReadDuringRemoval"]], options: [.sortedKeys])
    let retirementRecord = XCTAttachment(data: retirementCases, uniformTypeIdentifier: "public.json")
    retirementRecord.name = "app-retirement-cases.json"; retirementRecord.lifetime = .keepAlways; add(retirementRecord)
  }

  private func openSettings() {
    tap("Settings")
    tap("Security")
  }

  /// Only the create-mode draft source is deterministic. The native editor,
  /// backup challenge, commit, restart and account export are real app paths.
  func testSuccessfulCreationModeRestartAndRestore() throws {
    XCTAssertNil(twoAppNamespace)
    XCTAssertFalse(multipleRecipient || independentBatch)
    wait("Your own path.")
    tap("Create a wallet")
    for label in ["Use a dedicated phone", "Install current OS updates", "Turn off radios", "Prepare a private space"] {
      tap(label)
    }
    tap("Check device protection"); tap("Inspect protection")
    wait("Create wallet"); tap("Create wallet")
    var pages: [Int] = []
    for page in 0..<4 {
      wait("Write down your recovery words")
      reveal("Words \(page * 6 + 1)–\(page * 6 + 6) of 24")
      let words = app.descendants(matching: .any)
        .matching(NSPredicate(format: "label MATCHES %@", "^Recovery word [0-9]+$"))
      XCTAssertEqual(words.count, 6)
      for position in page * 6..<(page * 6 + 6) {
        let item = words.matching(NSPredicate(format: "label == %@", "Recovery word \(position + 1)")).firstMatch
        XCTAssertTrue(item.exists)
        XCTAssertEqual(item.value as? String, position == 23 ? "art" : "abandon")
      }
      XCTAssertEqual(app.textFields.count, 0); XCTAssertEqual(app.textViews.count, 0)
      pages.append(words.count)
      if page == 1 {
        tap("Previous words")
        wait("Words 1–6 of 24")
        tap("Next words")
        wait("Words 7–12 of 24")
      }
      tap(page < 3 ? "Next words" : "I've written all 24 words")
    }
    var challenges: [Int] = []
    for _ in 0..<3 {
      let challenge = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "^Enter word [0-9]+$")).firstMatch
      XCTAssertTrue(challenge.waitForExistence(timeout: 10))
      let position = try XCTUnwrap(Int(challenge.label.replacingOccurrences(of: "Enter word ", with: "")))
      XCTAssertTrue((1...24).contains(position))
      challenges.append(position)
      word(position == 24)
    }
    XCTAssertEqual(Set(challenges).count, 3)
    wait("Backup confirmed"); tap("Protect vault")
    waitForLockedHome()
    XCTAssertFalse(element("Write down your recovery words").exists)
    captureCreationModeAccount("created")

    app.terminate()
    app.launchArguments = ["--seal-app-e2e", "--seal-create-mode-e2e", "--seal-create-mode-resume"]
    app.launch()
    authenticate("Allow")
    waitForLockedHome()
    XCTAssertFalse(element("Your own path.").exists)
    captureCreationModeAccount("restarted")

    // Remove only the isolated, public fixture before restoring the same
    // account through the actual recovery input and confirmation controls.
    openSettings(); removeFixture()
    tap("Create a wallet")
    for label in ["Use a dedicated phone", "Install current OS updates", "Turn off radios", "Prepare a private space"] {
      tap(label)
    }
    tap("Check device protection"); tap("Inspect protection")
    restoreFixture(exerciseEditReturn: true)
    captureCreationModeAccount("restored")
    tap("Check receive address"); tap("Scan address")
    allowCameraIfPrompted()
    wait("This address belongs to Account\u{00A0}0")
    let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "receive-addresses", withExtension: "json"))
    let fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: source)) as! [String: Any]
    let cases = fixture["cases"] as! [[String: String]]
    reveal(try XCTUnwrap(cases.first { $0["name"] == "rotated_external" }?["address"]))
    tap("Hide and return home"); waitForLockedHome()
    let receipt = try JSONSerialization.data(withJSONObject: [
      "schema": "seal.ios-create-mode-ui.v1", "syntheticCustodyOnly": true,
      "productionCreateExercised": false, "wordCounts": pages,
      "challengePositions": challenges,
      "cases": ["createModeReveal", "recoveryPreviousRoundTrip", "backupConfirmation", "protectedCommit", "accountQr",
        "processRestart", "protectedAccountQrAfterRestart", "removePublicFixture",
        "restoreEditReturn", "restoreSamePublicAccount", "rotatedAddressOwnership"],
    ], options: [.sortedKeys])
    let attachment = XCTAttachment(data: receipt, uniformTypeIdentifier: "public.json")
    attachment.name = "creation-mode-ui.json"; attachment.lifetime = .keepAlways; add(attachment)
  }

  /// The UI adapter uses a public final vector so screenshots and XCTest
  /// diagnostics cannot retain a random wallet. Production dice mixing is
  /// covered by the focused direct-C native test.
  func testSuccessfulDiceCreationWithPublicUIAdapter() throws {
    XCTAssertNil(twoAppNamespace)
    XCTAssertFalse(multipleRecipient || independentBatch)
    wait("Your own path.")
    tap("Create a wallet")
    for label in ["Use a dedicated phone", "Install current OS updates", "Turn off radios", "Prepare a private space"] {
      tap(label)
    }
    tap("Check device protection"); tap("Inspect protection")
    reveal("Create with physical dice"); tap("Create with physical dice")

    var basePages: [Int] = []
    for page in 0..<4 {
      wait("Write down the recomputation base")
      reveal("Base words \(page * 6 + 1)–\(page * 6 + 6) of 24")
      let words = app.descendants(matching: .any)
        .matching(NSPredicate(format: "label MATCHES %@", "^Recomputation base word [0-9]+$"))
      XCTAssertEqual(words.count, 6)
      for position in page * 6..<(page * 6 + 6) {
        let item = words.matching(
          NSPredicate(format: "label == %@", "Recomputation base word \(position + 1)"))
          .firstMatch
        XCTAssertTrue(item.exists)
        XCTAssertEqual(item.value as? String, position == 23 ? "art" : "abandon")
      }
      XCTAssertEqual(app.textFields.count, 0); XCTAssertEqual(app.textViews.count, 0)
      basePages.append(words.count)
      if page == 1 {
        tap("Previous base words"); wait("Base words 1–6 of 24")
        tap("Next base words"); wait("Base words 7–12 of 24")
      }
      tap(page < 3 ? "Next base words" : "I've written all 24 base words")
    }

    wait("Enter physical dice rolls")
    for index in 0..<50 { tap("Dice face \(index % 6 + 1)") }
    wait("50 of at least 50 rolls")
    tap("Undo last roll"); wait("49 of at least 50 rolls")
    tap("Dice face 6"); wait("50 of at least 50 rolls")
    tap("Mix and show wallet backup")

    var walletPages: [Int] = []
    for page in 0..<4 {
      wait("Write down your recovery words")
      reveal("Words \(page * 6 + 1)–\(page * 6 + 6) of 24")
      let words = app.descendants(matching: .any)
        .matching(NSPredicate(format: "label MATCHES %@", "^Recovery word [0-9]+$"))
      XCTAssertEqual(words.count, 6)
      for position in page * 6..<(page * 6 + 6) {
        let item = words.matching(NSPredicate(format: "label == %@", "Recovery word \(position + 1)"))
          .firstMatch
        XCTAssertTrue(item.exists)
        XCTAssertEqual(item.value as? String, position == 23 ? "art" : "abandon")
      }
      walletPages.append(words.count)
      tap(page < 3 ? "Next words" : "I've written all 24 words")
    }
    var challenges: [Int] = []
    for _ in 0..<3 {
      let challenge = app.staticTexts.matching(
        NSPredicate(format: "label MATCHES %@", "^Enter word [0-9]+$"))
        .firstMatch
      XCTAssertTrue(challenge.waitForExistence(timeout: 10))
      let position = try XCTUnwrap(Int(challenge.label.replacingOccurrences(of: "Enter word ", with: "")))
      guard (1...24).contains(position) else {
        XCTFail("Challenge position was invalid")
        return
      }
      challenges.append(position)
      word(position == 24)
    }
    XCTAssertEqual(Set(challenges).count, 3)
    wait("Backup confirmed"); tap("Protect vault")
    waitForLockedHome()

    tap("Connect a wallet app")
    tap(renderedConditionalLabel(
      regular: "I understand this shares viewing access",
      compact: "Share viewing access"
    ))
    tap("Show account QR"); authenticate("Allow"); wait("Scan with your wallet app")
    let frames = captureAccountQrFrames(attachmentPrefix: "dice-created-account")
    let createdGuidance = app.staticTexts.matching(NSPredicate(
      format: "label MATCHES %@",
      #"^This wallet was created on this phone in [0-9]{4}-(0[1-9]|1[0-2])\. In your wallet app, choose that month or an earlier one\.$"#
    )).firstMatch
    for _ in 0..<8 where !(createdGuidance.exists && createdGuidance.isHittable) {
      app.swipeUp(velocity: .slow)
    }
    XCTAssertTrue(createdGuidance.exists && createdGuidance.isHittable)
    tap("Hide account QR"); waitForLockedHome()

    let receipt = try JSONSerialization.data(withJSONObject: [
      "schema": "seal.ios-dice-create-ui.v1", "syntheticCustodyOnly": true,
      "publicFinalVector": true, "productionDiceMixExercised": false,
      "basePageCounts": basePages, "walletPageCounts": walletPages,
      "diceRollsBeforeMix": 50, "challengePositions": challenges,
      "accountQrFrames": frames, "setupOrigin": "created",
      "cases": ["diceSelector", "basePreviousRoundTrip", "fixedDiceControls", "undo",
        "publicWalletBackup", "backupConfirmation", "protectedCommit", "createdSetupMetadata",
        "accountQr"],
    ], options: [.sortedKeys])
    let attachment = XCTAttachment(data: receipt, uniformTypeIdentifier: "public.json")
    attachment.name = "dice-creation-ui.json"; attachment.lifetime = .keepAlways; add(attachment)
  }

  private func captureCreationModeAccount(_ stage: String) {
    tap("Connect a wallet app")
    tap(renderedConditionalLabel(
      regular: "I understand this shares viewing access",
      compact: "Share viewing access"
    ))
    tap("Show account QR"); authenticate("Allow"); wait("Scan with your wallet app")
    captureAccountQrFrames(attachmentPrefix: "creation-\(stage)-account")
    tap("Hide account QR"); waitForLockedHome()
  }

  @discardableResult
  private func captureAccountQrFrames(attachmentPrefix: String) -> Int {
    let frame = app.images.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Account QR frame ")
    ).firstMatch
    XCTAssertTrue(frame.waitForExistence(timeout: 15))
    func position() -> (Int, Int)? {
      let expression = try! NSRegularExpression(
        pattern: #"^Account QR frame ([1-9][0-9]?) of ([1-9][0-9]?)\. Scan with your wallet app\.$"#
      )
      let label = frame.label
      let range = NSRange(label.startIndex..<label.endIndex, in: label)
      guard let match = expression.firstMatch(in: label, range: range),
            let first = Range(match.range(at: 1), in: label),
            let second = Range(match.range(at: 2), in: label) else { return nil }
      return (Int(label[first])!, Int(label[second])!)
    }
    guard let initial = position(), (1...6).contains(initial.1) else {
      XCTFail("Missing bounded account QR frame position")
      return 0
    }
    let count = initial.1
    if count > 1 {
      tap("Pause QR")
      wait("Play QR")
      for _ in 0..<count where position()?.0 != 1 { tap("Next frame") }
    }
    for index in 1...count {
      wait("Account QR frame \(index) of \(count). Scan with your wallet app.")
      XCTAssertEqual(position()?.0, index)
      XCTAssertEqual(position()?.1, count)
      let capture = XCTAttachment(screenshot: app.screenshot())
      capture.name = "\(attachmentPrefix)-\(index).png"
      capture.lifetime = .keepAlways
      add(capture)
      if index < count { tap("Next frame") }
    }
    return count
  }

  private func capturePassphraseEvidence(_ phase: String) {
    let prefix = "com.chainapsis.seal.passphrase-e2e.capture-\(phase)"
    let written = DarwinSignal(test: self, name: prefix + "-written")
    DarwinSignal.post(prefix)
    wait(for: [written.expectation], timeout: 10)
  }

  private func restorePublicFixtureForPassphraseTest() {
    wait("Your own path.")
    tap("Create a wallet")
    for label in ["Use a dedicated phone", "Install current OS updates", "Turn off radios", "Prepare a private space"] {
      tap(label)
    }
    tap("Check device protection")
    tap("Inspect protection")
    restoreFixture()
  }

  private func waitForPassphraseHome() {
    wait("Scan request")
    XCTAssertTrue(element("Passphrase wallet (Account\u{00A0}0)").exists)
    XCTAssertFalse(app.alerts["Synthetic key access"].exists)
  }

  private func restoreFixture(
    captureDesign: Bool = false,
    exerciseEditReturn: Bool = false
  ) {
    tap("Use a recovery phrase instead"); wait("Restore your vault")
    if captureDesign { recordDesignScreen("haze-native-restore.png") }
    for _ in 0..<23 { word(false) }; word(true)
    if exerciseEditReturn {
      wait("Review your recovery words")
      tap("Recovery word 2")
      tap("Keep current word")
      wait("Word 2 kept")
      wait("Review your recovery words")
    }
    tap("Confirm recovery words")
    for _ in 0..<3 {
      let challenge = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "^Enter word [0-9]+$")).firstMatch
      XCTAssertTrue(challenge.waitForExistence(timeout: 10)); word(challenge.label == "Enter word 24")
    }
    if captureDesign {
      wait("Backup confirmed")
      recordDesignScreen("haze-native-backup-confirmation.png")
    }
    tap("Protect vault"); waitForLockedHome()
    if captureDesign { recordDesignScreen("haze-persisted-home.png") }
  }
  private func openRemoval() {
    tap("Remove wallet from this phone"); tap("Review removal on this phone")
    wait("This phone will stop signing for this wallet. Keep a recovery copy, or verify that your funds have moved to another wallet, before continuing.")
  }
  private func removeFixture() {
    openRemoval(); tap("I have a recovery copy or have verified that my funds moved"); tap("Remove wallet")
    wait("Wallet removed from this phone. Any other copies are unchanged.")
    wait("Create a wallet")
    XCTAssertFalse(element("Remove wallet").exists)
  }

  private func word(_ last: Bool) {
    tap("a")
    if last { tap("r"); tap("t") }
    tap(last ? "art" : "abandon")
  }
  private func authenticate(_ action: String, timeout: TimeInterval = 15) {
    let alert = app.alerts["Synthetic key access"]
    XCTAssertTrue(alert.waitForExistence(timeout: timeout))
    alert.buttons[action].tap()
  }
  private func renderedConditionalLabel(regular: String, compact: String) -> String {
    let deadline = Date().addingTimeInterval(5)
    var regularElement = element(regular), compactElement = element(compact)
    while regularElement.exists == compactElement.exists && Date() < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.05))
      regularElement = element(regular)
      compactElement = element(compact)
    }
    XCTAssertNotEqual(
      regularElement.exists,
      compactElement.exists,
      "Exactly one current responsive label must be rendered"
    )
    return compactElement.exists ? compact : regular
  }
  private func allowCameraIfPrompted() {
    for _ in 0..<50 {
      if app.alerts["Synthetic key access"].exists { return }
      if allowOwnedCameraPromptIfPresent() { return }
      RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
  }
  private func denyOwnedCameraPrompt() {
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let alert = springboard.alerts.firstMatch
    XCTAssertTrue(alert.waitForExistence(timeout: 10))
    XCTAssertTrue(alert.label.contains("Vizor Vault"))
    let deny = alert.buttons.matching(NSPredicate(
      format: "label == %@ OR label == %@ OR label == %@ OR label == %@",
      "Don't Allow", "Don’t Allow", "허용 안 함", "허용하지 않음")).firstMatch
    XCTAssertTrue(deny.exists)
    deny.tap()
  }
  @discardableResult
  private func allowOwnedCameraPromptIfPresent() -> Bool {
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let alert = springboard.alerts.firstMatch
    guard alert.exists, alert.label.contains("Vizor Vault"),
          alert.label.localizedCaseInsensitiveContains("camera") || alert.label.contains("카메라") else { return false }
    let allow = alert.buttons.matching(NSPredicate(format: "label == %@ OR label == %@", "Allow", "허용")).firstMatch
    XCTAssertTrue(allow.exists)
    allow.tap()
    return true
  }
  private func element(_ label: String) -> XCUIElement {
    let predicate = NSPredicate(
      format: "label == %@ OR label BEGINSWITH %@ OR label BEGINSWITH %@ OR label ENDSWITH %@ OR label CONTAINS %@",
      label, label + "\n", label + ", ", "\n" + label, "\n" + label + "\n"
    )
    let button = app.buttons.matching(predicate).firstMatch
    if button.exists { return button }
    return app.descendants(matching: .any).matching(predicate).firstMatch
  }
  private func wait(_ label: String) {
    guard element(label).waitForExistence(timeout: 15) else {
      let screenshot = XCTAttachment(screenshot: app.screenshot())
      screenshot.name = "missing-public-ui-label.png"
      screenshot.lifetime = .keepAlways
      add(screenshot)
      let hierarchy = XCTAttachment(string: app.debugDescription)
      hierarchy.name = "missing-public-ui-label.txt"
      hierarchy.lifetime = .keepAlways
      add(hierarchy)
      XCTFail("Missing public UI label: \(label)")
      return
    }
  }
  @discardableResult
  private func captureExpandedResponse(profile: String) -> Int {
    let prefix = "Signed response QR frame "
    let frame = app.images
      .matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    XCTAssertTrue(frame.waitForExistence(timeout: 15), "Missing expanded response QR")
    func position() -> (Int, Int)? {
      let expression = try! NSRegularExpression(
        pattern: #"^Signed response QR frame ([1-9][0-9]?) of ([1-9][0-9]?)\. Scan with your wallet app\.$"#)
      let label = frame.label
      let range = NSRange(label.startIndex..<label.endIndex, in: label)
      guard let match = expression.firstMatch(in: label, range: range), match.numberOfRanges == 3,
            let first = Range(match.range(at: 1), in: label),
            let second = Range(match.range(at: 2), in: label) else { return nil }
      return (Int(label[first])!, Int(label[second])!)
    }
    guard let initial = position(), (1...6).contains(initial.1) else {
      let observation = XCTAttachment(string: String(frame.label.prefix(1024)))
      observation.name = "expanded-response-frame-label.txt"
      observation.lifetime = .keepAlways
      add(observation)
      XCTFail("Invalid expanded response frame position: \(String(frame.label.prefix(1024)))")
      return 0
    }
    let count = initial.1
    if count > 1 {
      tap("Pause QR")
      for _ in 0..<count where position()?.0 != 1 { tap("Next frame") }
      XCTAssertEqual(position()?.0, 1)
    }
    for index in 1...count {
      wait("Signed response QR frame \(index) of \(count). Scan with your wallet app.")
      Thread.sleep(forTimeInterval: 0.1)
      let screenshot = XCTAttachment(screenshot: app.screenshot())
      screenshot.name = String(format: "%@-signed-response-frame-%03d.png", profile, index)
      screenshot.lifetime = .keepAlways
      add(screenshot)
      if index < count { tap("Next frame") }
    }
    return count
  }
  @discardableResult
  private func revealHeadingForCapture(_ label: String) -> XCUIElement {
    let heading = app.staticTexts
      .matching(NSPredicate(format: "label == %@", label)).firstMatch
    let viewport = app.frame
    let bandTop = viewport.minY + viewport.height * 0.16
    let bandBottom = viewport.minY + viewport.height * 0.34

    for reverseSearch in [false, true] {
      for _ in 0..<16 {
        if heading.exists {
          let frame = heading.frame
          if frame.isEmpty {
            if reverseSearch { app.swipeDown(velocity: .slow) }
            else { app.swipeUp(velocity: .slow) }
            continue
          }
          if heading.isHittable &&
              frame.minY >= bandTop &&
              frame.maxY <= bandBottom {
            return heading
          }
          let distance = frame.midY - ((bandTop + bandBottom) / 2)
          let travel = min(max(abs(distance) / viewport.height, 0.12), 0.45)
          let startY: CGFloat = distance > 0 ? 0.72 : 0.28
          let endY = distance > 0 ? startY - travel : startY + travel
          app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: startY))
            .press(
              forDuration: 0.01,
              thenDragTo: app.coordinate(
                withNormalizedOffset: CGVector(dx: 0.5, dy: endY)
              )
            )
        } else {
          if reverseSearch { app.swipeDown(velocity: .slow) }
          else { app.swipeUp(velocity: .slow) }
        }
      }
    }

    XCTFail("Exact section heading did not enter the capture band: \(label)")
    return heading
  }

  private func reveal(_ label: String) {
    func isVisible() -> Bool {
      let field = element(label)
      guard field.exists else { return false }
      let frame = field.frame
      // Flutter keeps clipped semantics with empty frames during scrolling.
      // XCTest cannot calculate an activation point for those elements.
      guard !frame.isEmpty, !frame.isNull, !frame.isInfinite,
            app.frame.intersects(frame) else { return false }
      return field.isHittable
    }
    for _ in 0..<16 {
      if isVisible() { return }
      app.swipeUp(velocity: .slow)
    }
    // Expanding a recipient changes the scroll geometry. A later exact field
    // can be above the viewport after a swipe; keep the same bounded search
    // in the reverse direction instead of treating that position as absence.
    for _ in 0..<16 {
      if isVisible() { return }
      app.swipeDown(velocity: .slow)
    }
    let screenshot = XCTAttachment(screenshot: app.screenshot())
    screenshot.lifetime = .keepAlways
    add(screenshot)
    let labels = ["Device protection", "Vault setup cancelled.", "Vault storage needs attention",
                  "Vault setup did not complete. Inspect storage before trying again.", "Create wallet", "Use a recovery phrase instead"]
      .map { "\($0):exists=\(element($0).exists),visible=\(element($0).exists && element($0).isHittable)" }
    let tree = app.debugDescription.split(separator: "\n").filter { $0.contains("Vault") || $0.contains("cancelled") || $0.contains("recovery") }
    let state = XCTAttachment(string: labels.joined(separator: "\n") + "\n" + tree.joined(separator: "\n"))
    state.lifetime = .keepAlways
    add(state)
    XCTFail("Public UI field is not visible: \(label)")
  }
  private func waitForLockedHome() {
    reveal("Account\u{00A0}0")
    XCTAssertTrue(element("Account\u{00A0}0").isHittable)
    reveal("Scan request")
    XCTAssertFalse(app.alerts["Synthetic key access"].exists)
  }

  private func holdApproval(capture name: String? = nil) {
    let label = "Hold to sign"
    reveal(label)
    XCTAssertTrue(element(label).isEnabled && waitForStableAction(label))
    if let name { recordDesignScreen(name) }
    element(label).press(forDuration: 1.3)
  }

  private func tap(_ label: String) {
    var scrolled = false
    for _ in 0..<16 {
      let value = element(label)
      if value.exists && value.isHittable && value.isEnabled {
        if !scrolled || waitForStableAction(label) { element(label).tap(); return }
      }
      app.swipeUp()
      scrolled = true
    }
    for _ in 0..<16 {
      let value = element(label)
      if value.exists && value.isHittable && value.isEnabled {
        if waitForStableAction(label) { element(label).tap(); return }
      }
      app.swipeDown()
    }
    XCTFail("Public UI action is not available: \(label)")
  }

  private func waitForStableAction(_ label: String) -> Bool {
    let deadline = Date().addingTimeInterval(5)
    var previous: CGRect?
    var unchanged = 0
    var samples: [String] = []
    while Date() < deadline {
      let current = element(label)
      guard current.exists && current.isHittable && current.isEnabled else { return false }
      let frame = current.frame
      samples.append("type=\(current.elementType.rawValue) " +
        [frame.origin.x, frame.origin.y, frame.width, frame.height]
          .map { String(format: "%.17g", Double($0)) }.joined(separator: ","))
      unchanged = frame == previous ? unchanged + 1 : 0
      if unchanged >= 3 { return true }
      previous = frame
      RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    }
    let geometry = XCTAttachment(string: "Action: \(label)\n" + samples.joined(separator: "\n"))
    geometry.name = "public-ui-action-stability"
    geometry.lifetime = .keepAlways
    add(geometry)
    return false
  }
}

final class MotionProbeUITests: XCTestCase {
  private let bundleIdentifier = "com.chainapsis.seal.motionprobe"
  private var expectedRevision = ""
  private var app: XCUIApplication!
  private var originalSystemReduceMotion: Bool?

  override func setUpWithError() throws {
    continueAfterFailure = false
    expectedRevision = try XCTUnwrap(
      ProcessInfo.processInfo.environment["SEAL_EXPECTED_SOURCE_REVISION"]
    )
    XCTAssertNotNil(
      expectedRevision.range(of: "^[0-9a-f]{40}$", options: .regularExpression)
    )
    if ProcessInfo.processInfo.environment["SEAL_MOTION_RESTORE_ONLY"] == "1" {
      return
    }
    if let setting = ProcessInfo.processInfo.environment["SEAL_MOTION_OS_SETTING"] {
      guard ["on", "off"].contains(setting) else {
        throw NSError(domain: "MotionProbeUITests", code: 101)
      }
      try configureSystemReduceMotion(setting == "on", restoring: false)
    }
    app = XCUIApplication(bundleIdentifier: bundleIdentifier)
    XCTAssertTrue(app.launchArguments.isEmpty)
    XCTAssertTrue(app.launchEnvironment.isEmpty)
    app.launch()
    XCTAssertTrue(exactElement("Public rendering fixture · no wallet").waitForExistence(timeout: 20))
    makeHittable(app.buttons["Run paper reveal"], label: "Run paper reveal")
  }

  override func tearDownWithError() throws {
    if ProcessInfo.processInfo.environment["SEAL_MOTION_RESTORE_ONLY"] == "1" { return }
    app?.terminate()
    if let originalSystemReduceMotion {
      try configureSystemReduceMotion(originalSystemReduceMotion, restoring: true)
    }
  }

  private func configureSystemReduceMotion(_ enabled: Bool, restoring: Bool) throws {
    let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
    settings.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    settings.launch()
    let motion = settings.switches["Reduce Motion"].firstMatch
    for _ in 0..<8 {
      if motion.exists && motion.isHittable { break }
      if settings.navigationBars["Accessibility"].exists {
        try tapSettingsLabel("Motion", in: settings)
      } else if settings.navigationBars["Settings"].exists {
        try tapSettingsLabel("Accessibility", in: settings)
      } else {
        let back = settings.navigationBars.buttons.firstMatch
        guard back.exists && back.isHittable else {
          throw NSError(domain: "MotionProbeUITests", code: 102)
        }
        back.tap()
      }
    }
    guard motion.exists && motion.isHittable && motion.isEnabled else {
      throw NSError(domain: "MotionProbeUITests", code: 103)
    }
    // The native OS API decides the state. The switch's raw value and selected
    // trait are observations, not assumed boolean encodings.
    let before = UIAccessibility.isReduceMotionEnabled
    if originalSystemReduceMotion == nil { originalSystemReduceMotion = before }
    let rawBefore = String(describing: motion.value ?? NSNull())
    let selectedBefore = motion.isSelected
    if !restoring { try persistSystemMotionJournal(phase: "pending") }
    let switchFrame = motion.frame
    if before != enabled {
      // Settings can expose the whole row as the switch. Hit its trailing
      // control rather than the row's label or unused center.
      motion.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
    }
    let deadline = Date().addingTimeInterval(5)
    while UIAccessibility.isReduceMotionEnabled != enabled && Date() < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    addJSON([
      "schema": "haze.system-motion-setting-attempt.v1",
      "sourceRevision": expectedRevision, "restoring": restoring,
      "requested": enabled, "nativeBefore": before,
      "nativeAfter": UIAccessibility.isReduceMotionEnabled,
      "switchValueBefore": rawBefore,
      "switchValueAfter": motion.exists ? String(describing: motion.value ?? NSNull()) : "missing",
      "switchFrame": [switchFrame.minX, switchFrame.minY, switchFrame.width, switchFrame.height],
    ], name: restoring ? "motion-os-restore-attempt.json" : "motion-os-setting-attempt.json")
    guard motion.exists && UIAccessibility.isReduceMotionEnabled == enabled else {
      throw NSError(domain: "MotionProbeUITests", code: 104)
    }
    if restoring { try persistSystemMotionJournal(phase: "restored") }
    addJSON([
      "schema": "haze.system-reduce-motion.v1",
      "sourceRevision": expectedRevision,
      "phase": restoring ? "restored" : "configured",
      "nativeBefore": before,
      "nativeAfter": UIAccessibility.isReduceMotionEnabled,
      "requested": enabled,
      "original": originalSystemReduceMotion!,
      "switchLabel": motion.label,
      "switchValueBefore": rawBefore,
      "switchValueAfter": String(describing: motion.value ?? NSNull()),
      "switchSelectedBefore": selectedBefore,
      "switchSelectedAfter": motion.isSelected,
    ], name: restoring ? "motion-os-restored.json" : "motion-os-configured.json")
  }

  private func persistSystemMotionJournal(phase: String) throws {
    let original = try XCTUnwrap(originalSystemReduceMotion)
    let operation = try XCTUnwrap(ProcessInfo.processInfo.environment["SEAL_MOTION_RUN_ID"])
    let directory = try XCTUnwrap(
      FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    )
    let data = try JSONSerialization.data(withJSONObject: [
      "schema": "haze.system-motion-journal.v1", "sourceRevision": expectedRevision,
      "operationId": operation, "original": original, "phase": phase,
    ], options: [.sortedKeys])
    try data.write(to: directory.appendingPathComponent("haze-motion-os-journal.json"), options: .atomic)
  }

  func testRestoreSystemReduceMotion() throws {
    XCTAssertEqual(ProcessInfo.processInfo.environment["SEAL_MOTION_RESTORE_ONLY"], "1")
    let setting = try XCTUnwrap(ProcessInfo.processInfo.environment["SEAL_MOTION_OS_SETTING"])
    XCTAssertTrue(["on", "off"].contains(setting))
    originalSystemReduceMotion = setting == "on"
    try configureSystemReduceMotion(setting == "on", restoring: true)
    XCTAssertEqual(UIAccessibility.isReduceMotionEnabled, setting == "on")
  }

  private func tapSettingsLabel(_ label: String, in settings: XCUIApplication) throws {
    let target = settings.descendants(matching: .any)
      .matching(NSPredicate(format: "label == %@", label)).firstMatch
    for reverse in [false, true] {
      for _ in 0..<12 {
        if target.exists && target.isHittable {
          target.tap()
          return
        }
        if reverse { settings.swipeDown() } else { settings.swipeUp() }
      }
    }
    throw NSError(domain: "MotionProbeUITests", code: 105)
  }

  func testMotionProbeDiagnostics() throws {
    var reports: [[String: Any]] = []
    for (serial, name) in [(1, "warmup"), (2, "repeat-1"), (3, "repeat-2")] {
      let report = try collect(serial: serial, name: name)
      XCTAssertEqual(report["reducedMotion"] as? Bool, false)
      XCTAssertEqual(report["diagnosticReduceMotionOverride"] as? Bool, false)
      XCTAssertEqual(report["engineDisableAnimations"] as? Bool, false)
      XCTAssertEqual(report["mediaDisableAnimations"] as? Bool, false)
      reports.append(report)
    }

    let reduceMotion = exactElement("Reduce motion for diagnostic")
    XCTAssertTrue(reduceMotion.exists && reduceMotion.isHittable && reduceMotion.isEnabled)
    reduceMotion.tap()
    let reduced = try collect(serial: 4, name: "reduced-motion")
    XCTAssertEqual(reduced["reducedMotion"] as? Bool, true)
    XCTAssertEqual(reduced["revealObserved"] as? Bool, false)
    XCTAssertEqual(reduced["outcome"] as? String, "no-reveal")
    let released = app.buttons["Run paper reveal"]
    XCTAssertTrue(released.exists && released.isHittable && released.isEnabled,
                  "Reduced motion must release public input")
    XCTAssertTrue(reduceMotion.isHittable && reduceMotion.isEnabled)
    reduceMotion.tap()
    reports.append(reduced)

    let assessment: [String: Any] = [
      "schema": "haze.motion-interruption-assessment.v1",
      "measurement": "unmeasured",
      "reason": "XCUIElement.tap may return only after the 760 ms reveal is idle; a later Home press would not establish an in-flight interruption.",
      "backgroundInterruptionClaimed": false,
      "sourceRevision": expectedRevision,
    ]
    addJSON(assessment, name: "motion-interruption-unmeasured.json")

    XCTAssertEqual(reports.count, 4)
  }

  func testScheduledNativeInterruption() throws {
    XCTAssertEqual(ProcessInfo.processInfo.environment["SEAL_MOTION_OS_SETTING"], "off")
    XCTAssertFalse(UIAccessibility.isReduceMotionEnabled)
    let schedule = app.descendants(matching: .any)
      .matching(identifier: "motion-schedule").firstMatch
    makeHittable(schedule, label: "Schedule interruption run")
    schedule.tap()
    let raw = try XCTUnwrap(schedule.value as? String)
    let data = try XCTUnwrap(raw.data(using: .utf8))
    let plan = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    XCTAssertEqual(plan["schema"] as? String, "haze.motion-schedule.v1")
    XCTAssertEqual(plan["state"] as? String, "pending")
    XCTAssertEqual(plan["runSerial"] as? Int, 1)
    XCTAssertEqual(plan["delayMs"] as? Int, 4000)
    addJSON(plan, name: "motion-interruption-schedule.json")
    let start = try XCTUnwrap(plan["scheduledStartEpochMs"] as? NSNumber).doubleValue / 1000
    let remaining = start - Date().timeIntervalSince1970
    guard remaining > 0.3 && remaining <= 4 else {
      XCTFail("The scheduled reveal is too close or already elapsed; no in-flight claim")
      throw NSError(domain: "MotionProbeUITests", code: 100)
    }
    // No app query during the reveal: XCUI may wait for animation idleness.
    // The wall-clock plan only aims the device action; engine evidence below
    // decides whether an actual in-flight lifecycle interruption occurred.
    Thread.sleep(forTimeInterval: remaining + 0.2)
    let homeIssuedEpochMs = Int64((Date().timeIntervalSince1970 * 1000).rounded(.down))
    XCUIDevice.shared.press(.home)
    addJSON([
      "schema": "haze.motion-home-command.v1",
      "sourceRevision": expectedRevision,
      "runSerial": 1,
      "homeIssuedEpochMs": homeIssuedEpochMs,
      "homeReturnedEpochMs": Int64((Date().timeIntervalSince1970 * 1000).rounded(.down)),
    ], name: "motion-interruption-home-command.json")
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5) ||
                  app.state == .runningBackgroundSuspended)
    app.activate()
    let report = try awaitReport(serial: 1, name: "native-interruption")
    XCTAssertEqual(report["outcome"] as? String, "interrupted")
    XCTAssertEqual(report["revealObserved"] as? Bool, true)
    XCTAssertEqual(report["reducedMotion"] as? Bool, false)
    XCTAssertEqual(report["diagnosticReduceMotionOverride"] as? Bool, false)
    XCTAssertEqual(report["engineDisableAnimations"] as? Bool, false)
    XCTAssertEqual(report["mediaDisableAnimations"] as? Bool, false)
    XCTAssertEqual(report["engineReduceMotion"] as? Bool, false)
    XCTAssertEqual(report["status"] as? String, "timings-recorded")
    XCTAssertEqual(report["timingCoverage"] as? String, "complete-observed-window")
    XCTAssertEqual(report["windowCorrelationKey"] as? String, "engineFrameNumber")
    let measuredPlan = try XCTUnwrap(report["schedule"] as? [String: Any])
    XCTAssertEqual(measuredPlan["runSerial"] as? Int, plan["runSerial"] as? Int)
    XCTAssertEqual(measuredPlan["scheduledStartEpochMs"] as? NSNumber,
                   plan["scheduledStartEpochMs"] as? NSNumber)
    let observed = try XCTUnwrap(report["observedFrameCount"] as? Int)
    XCTAssertGreaterThan(observed, 0)
    XCTAssertEqual(report["matchedObservedFrameCount"] as? Int, observed)
    XCTAssertEqual(report["sampleCount"] as? Int, observed)
    let interruption = try XCTUnwrap(report["interruption"] as? [String: Any])
    XCTAssertEqual(interruption["runSerial"] as? Int, 1)
    XCTAssertTrue(["inactive", "hidden", "paused"].contains(interruption["state"] as? String ?? ""))
    XCTAssertEqual(interruption["revealPresentAtLifecycle"] as? Bool, true)
    XCTAssertEqual(interruption["revealObservedBeforeLifecycle"] as? Bool, true)
    let eventEpochMs = try XCTUnwrap(interruption["eventEpochMs"] as? NSNumber).int64Value
    XCTAssertGreaterThanOrEqual(eventEpochMs, homeIssuedEpochMs)
    XCTAssertLessThanOrEqual(eventEpochMs, homeIssuedEpochMs + 2000)
    XCTAssertGreaterThan(try XCTUnwrap(interruption["observedFrameCount"] as? Int), 0)
    let elapsed = try XCTUnwrap(interruption["elapsedSinceStartUs"] as? Int)
    XCTAssertGreaterThan(elapsed, 0)
    XCTAssertLessThan(elapsed, 760_000)
    XCTAssertEqual(interruption["revealPresentOnFirstResumeFrame"] as? Bool, false)
    XCTAssertEqual(interruption["lifecycleAtPublication"] as? String, "resumed")
    XCTAssertFalse(exactElement("Wallet ready").exists)
    XCTAssertFalse(app.buttons["Continue"].exists)
    makeHittable(app.buttons["Run paper reveal"], label: "Run paper reveal")
    let reduceMotion = exactElement("Reduce motion for diagnostic")
    makeHittable(reduceMotion, label: "Reduce motion for diagnostic")
    reduceMotion.tap()
    let reduced = try collect(serial: 2, name: "input-after-native-interruption")
    XCTAssertEqual(reduced["reducedMotion"] as? Bool, true)
    XCTAssertEqual(reduced["outcome"] as? String, "no-reveal")
    XCTAssertEqual(reduced["revealObserved"] as? Bool, false)
  }

  func testNativeOSReducedMotion() throws {
    XCTAssertEqual(ProcessInfo.processInfo.environment["SEAL_MOTION_OS_SETTING"], "on")
    XCTAssertTrue(UIAccessibility.isReduceMotionEnabled)
    // Settings UI configures the OS before launch. This case never toggles the
    // probe override or treats an expected setting as observation.
    for serial in 1...2 {
      let report = try collect(serial: serial, name: "native-os-reduced-motion-\(serial)")
      XCTAssertEqual(report["diagnosticReduceMotionOverride"] as? Bool, false)
      XCTAssertEqual(report["engineReduceMotion"] as? Bool, true)
      XCTAssertEqual(report["reducedMotion"] as? Bool, true)
      XCTAssertEqual(report["revealObserved"] as? Bool, false)
      XCTAssertEqual(report["outcome"] as? String, "no-reveal")
      let run = app.buttons["Run paper reveal"]
      makeHittable(run, label: "Run paper reveal")
      XCTAssertTrue(run.isHittable && run.isEnabled)
    }
  }

  private func collect(serial: Int, name: String) throws -> [String: Any] {
    let run = app.buttons["Run paper reveal"]
    makeHittable(run, label: "Run paper reveal")
    run.tap()
    return try awaitReport(serial: serial, name: name)
  }

  private func awaitReport(serial: Int, name: String) throws -> [String: Any] {
    let deadline = Date().addingTimeInterval(12)
    var report: [String: Any]?
    var reveals = 0
    while Date() < deadline {
      let metrics = app.descendants(matching: .any)
        .matching(identifier: "motion-metrics").firstMatch
      if metrics.exists, let raw = metrics.value as? String,
         let data = raw.data(using: .utf8),
         let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
         value["runSerial"] as? Int == serial {
        report = value
        break
      }
      // The report is below the triggering control in a lazy ListView. Wait for
      // the exact idle label before bounded scrolling, and never accept a stale
      // report from the previous serial.
      if app.buttons["Run paper reveal"].exists && reveals < 12 {
        app.swipeUp()
        reveals += 1
      } else {
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
      }
    }
    guard let report else {
      XCTFail("Missing actual probe metrics for \(name)")
      throw NSError(domain: "MotionProbeUITests", code: serial)
    }
    validate(report, serial: serial)
    addJSON(report, name: "motion-metrics-\(name).json")
    let capture = XCTAttachment(screenshot: app.screenshot())
    capture.name = "motion-\(name).png"
    capture.lifetime = .keepAlways
    add(capture)
    return report
  }

  private func validate(_ report: [String: Any], serial: Int) {
    XCTAssertEqual(report["schema"] as? String, "haze.motion-diagnostic.v1")
    XCTAssertEqual(report["syntheticOnly"] as? Bool, true)
    XCTAssertEqual(report["realPersistedSetupExecuted"] as? Bool, false)
    XCTAssertEqual(report["sourceRevision"] as? String, expectedRevision)
    XCTAssertEqual(report["sourceRevisionProvided"] as? Bool, true)
    XCTAssertEqual(report["runSerial"] as? Int, serial)
    XCTAssertEqual(report["platform"] as? String, "iOS")
    XCTAssertEqual(report["rendererMode"] as? String, "debug")
    XCTAssertTrue(["light", "dark"].contains(report["brightness"] as? String ?? ""))
    XCTAssertNotNil(report["textScaleAt16"] as? NSNumber)
    XCTAssertTrue(["timings-recorded", "partial-frame-evidence", "missing-frame-evidence"]
      .contains(report["status"] as? String ?? ""))
    XCTAssertTrue(["complete-observed-window", "partial-or-missing"]
      .contains(report["timingCoverage"] as? String ?? ""))
    XCTAssertNotNil(report["sampleCount"] as? NSNumber)
    XCTAssertNotNil(report["observedFrameCount"] as? NSNumber)
  }

  private func makeHittable(_ element: XCUIElement, label: String) {
    for _ in 0..<12 {
      if element.exists && element.isHittable && element.isEnabled { return }
      app.swipeUp()
    }
    XCTFail("Exact probe control is not available: \(label)")
  }

  private func exactElement(_ label: String) -> XCUIElement {
    app.descendants(matching: .any)
      .matching(NSPredicate(format: "label == %@", label)).firstMatch
  }

  private func addJSON(_ value: [String: Any], name: String) {
    let data = try! JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
    let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
