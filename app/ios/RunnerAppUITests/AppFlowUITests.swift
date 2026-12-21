import XCTest
import UIKit
import CryptoKit
import Darwin

// Structural resolution for the current flattened native accessibility tree.
private enum NativeButtonPeerPolicy {
  struct Facts {
    let frame: CGRect
    var exists = true
    var enabled = true
    var hittable = true
    var isButton = true
  }

  static func index(role: Facts, owner: CGRect, viewport: CGRect, peers: [Facts]) -> Int? {
    guard role.exists, role.enabled, role.hittable,
          !role.frame.isEmpty, !role.frame.isNull, !role.frame.isInfinite,
          !owner.isEmpty, !owner.isNull, !owner.isInfinite,
          !viewport.isEmpty, !viewport.isNull, !viewport.isInfinite,
          owner.contains(role.frame), viewport.contains(role.frame) else { return nil }
    let matches = peers.indices.filter {
      peers[$0].exists && peers[$0].isButton && peers[$0].frame == role.frame
    }
    guard matches.count == 1 else { return nil }
    let index = matches[0], peer = peers[index]
    guard peer.enabled, peer.hittable, owner.contains(peer.frame),
          viewport.contains(peer.frame) else { return nil }
    return index
  }
}

private final class DarwinSignal {
  let expectation: XCTestExpectation
  private let name: CFString
  private let oneShot: Bool

  init(test: XCTestCase, name: String, oneShot: Bool = false) {
    expectation = test.expectation(description: name)
    self.name = name as CFString
    self.oneShot = oneShot
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
      Unmanaged.passUnretained(self).toOpaque(), { _, observer, _, _, _ in
        guard let observer else { return }
        let signal = Unmanaged<DarwinSignal>.fromOpaque(observer).takeUnretainedValue()
        if signal.oneShot {
          CFNotificationCenterRemoveObserver(CFNotificationCenterGetDarwinNotifyCenter(),
            observer, CFNotificationName(signal.name), nil)
        }
        signal.expectation.fulfill()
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
  private static let generatedNameAdjectives = Set([
    "Windborne", "Steadfast", "Dutiful", "Valiant", "Clever", "Radiant", "Resolute",
    "Gentle", "Stalwart", "Vigilant", "Dawnlit", "Moonlit", "Trailwise", "Silver",
    "Emerald", "Amber", "Ivory", "Mistbound", "Loyal", "Kindred",
  ])
  private static let generatedNameArchetypes = Set([
    "Protector", "Wardbearer", "Defender", "Banneret", "Wayfinder", "Pathfinder",
    "Steward", "Herald", "Falconer", "Castellan", "Observer", "Envoy", "Voyager",
    "Scholar", "Artificer", "Caretaker", "Captain", "Smith", "Trailguard", "Pioneer",
  ])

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

  private var welcomeFlow: Bool {
    ["testWelcomeEntryCopy", "testSuccessfulCreationModeRestartAndRestore",
     "testFlutterRecoveryInputRestoresPublicFixtureWithoutCaptures",
     "testVaultEntryBackgroundWithoutCaptures",
     "testBasicRecoveryAccountAddressPhraseAndRetirementWithoutSigning",
     "testAccountRevealCancelBeforeCredentialKeepsQrHiddenUntilFreshApproval",
     "testAccountNameAndQrPresentationLifetime",
     "testUnifiedScanAddressOwnershipAndUnknownCancellation",
     "testPublicCreatedSeedPhraseGrid", "testPublicCreationProgressLight", "testPublicCreationProgressDark",
     "testPublicPINSetupSegments", "testPublicPasswordSetupChoiceAndConfirmation",
     "testPublicBiometricOptInSetup",
     "testPublicPasswordRestoreAndReauthorization", "testPublicPasswordFeedbackWithKeyboard",
     "testPublicPasswordSigningPolicyAfterFaceID",
     "testTestnetSwitchRequiresCredentialAndCancelRetainsMainnet",
     "testPublicStandaloneUnlockMethodSwitch",
     "testPublicRecoveryDesign", "testReceiveAddressQRAndRotation",
     "testPublicSetupHomeThenConnectQR"]
      .contains { name.contains($0) }
  }

  private var r3CreatedCase: String? {
    let selections = [
      "testR3CreatedMismatchThenSave": "mismatch-save",
      "testR3CreatedExhaustionThenNewDraft": "exhaust-restart",
      "testR3CreatedExhaustionThenClose": "exhaust-close",
      "testR3CreatedShowWordsKeepsBudget": "show-again",
      "testR3CreatedWordsHomeReleasesWake": "words-home",
    ]
    return selections.first(where: { name.contains($0.key) })?.value
  }

  // Validate the actual selected manifest before launching the sensitive app.
  // The external runner must execute this same manifest, with diagnostics never;
  // these checks cannot attest what an unrelated xcodebuild command executes.
  private func prepareR3CreatedSelection() throws {
    guard let selected = r3CreatedCase else { return }
    let env = ProcessInfo.processInfo.environment
    guard let path = env["VAULT_R3_EFFECTIVE_XCTESTRUN"], path.hasPrefix("/"),
          let nonce = env["VAULT_IOS_R3_NONCE"],
          nonce.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
          let revision = env["VAULT_EXPECTED_SOURCE_REVISION"],
          revision.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil else {
      throw NSError(domain: "R3CapturePolicyUnconfirmed", code: 1)
    }
    let bytes = try Data(contentsOf: URL(fileURLWithPath: path))
    guard bytes.count <= 2 * 1024 * 1024,
          let document = try PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any] else {
      throw NSError(domain: "R3CapturePolicyUnconfirmed", code: 2)
    }
    let targets: [[String: Any]]
    if let configurations = document["TestConfigurations"] as? [[String: Any]] {
      targets = configurations.flatMap { $0["TestTargets"] as? [[String: Any]] ?? [] }
    } else {
      targets = document.filter { !$0.key.hasPrefix("__") }.compactMap { $0.value as? [String: Any] }
    }
    let method = ["mismatch-save": "testR3CreatedMismatchThenSave",
                  "exhaust-restart": "testR3CreatedExhaustionThenNewDraft",
                  "exhaust-close": "testR3CreatedExhaustionThenClose",
                  "show-again": "testR3CreatedShowWordsKeepsBudget",
                  "words-home": "testR3CreatedWordsHomeReleasesWake"][selected]!
    guard targets.count == 1, let target = targets.first,
          target["SystemAttachmentLifetime"] as? String == "keepNever",
          target["UserAttachmentLifetime"] as? String == "keepAlways",
          target["PreferredScreenCaptureFormat"] as? String == "screenshot",
          target["OnlyTestIdentifiers"] as? [String] == ["AppFlowUITests/" + method],
          (target["BlueprintName"] as? String == "RunnerAppUITests" || document["RunnerAppUITests"] != nil),
          (target["SkipTestIdentifiers"] as? [String] ?? []).isEmpty else {
      throw NSError(domain: "R3CapturePolicyUnconfirmed", code: 3)
    }
    app.launchArguments += ["--vault-r3-created-relay-e2e", selected]
    app.launchEnvironment["VAULT_IOS_R3_NONCE"] = nonce
    app.launchEnvironment["VAULT_R3_CAPTURE_POLICY_CHECKED"] = "1"
    app.launchEnvironment["VAULT_EXPECTED_SOURCE_REVISION"] = revision
  }

  func testR3CreatedMismatchThenSave() throws { try runR3CreatedScenario() }
  func testR3CreatedExhaustionThenNewDraft() throws { try runR3CreatedScenario() }
  func testR3CreatedExhaustionThenClose() throws { try runR3CreatedScenario() }
  func testR3CreatedShowWordsKeepsBudget() throws { try runR3CreatedScenario() }
  func testR3CreatedWordsHomeReleasesWake() throws { try runR3CreatedScenario() }

  private func runR3CreatedScenario() throws {
    guard let selected = r3CreatedCase,
          let nonce = ProcessInfo.processInfo.environment["VAULT_IOS_R3_NONCE"] else {
      throw NSError(domain: "R3SelectionMissing", code: 1)
    }
    fixtureNetworkActivationPending = false
    let prefix = "com.keplr.vizor.vault.r3-recovery.\(nonce)."
    let ready = DarwinSignal(test: self, name: prefix + "words-ready", oneShot: true)
    let closed = DarwinSignal(test: self, name: prefix + "closed", oneShot: true)
    let passed = DarwinSignal(test: self, name: prefix + "passed", oneShot: true)
    let homeReady = selected == "words-home"
      ? DarwinSignal(test: self, name: prefix + "home-ready", oneShot: true) : nil

    // The last tap transitions into random word display. Never query the app's
    // accessibility hierarchy after it until the native CLOSED barrier arrives.
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")
    launchRecoveryFromWelcome(
      entryIdentifier: "vault.setup.create",
      expectedAction: "Create Wallet"
    )
    guard XCTWaiter.wait(for: [ready.expectation], timeout: 20) == .completed else {
      DarwinSignal.post(prefix + "contain")
      _ = XCTWaiter.wait(for: [closed.expectation], timeout: 20)
      XCUIDevice.shared.press(.home)
      throw NSError(domain: "R3NativeReadinessUnconfirmedNoCapture", code: 1)
    }
    DarwinSignal.post(prefix + "continue")
    if let homeReady {
      guard XCTWaiter.wait(for: [homeReady.expectation], timeout: 10) == .completed else {
        DarwinSignal.post(prefix + "contain")
        _ = XCTWaiter.wait(for: [closed.expectation], timeout: 20)
        XCUIDevice.shared.press(.home)
        throw NSError(domain: "R3NativeHomeReadinessUnconfirmedNoCapture", code: 1)
      }
      XCUIDevice.shared.press(.home)
      // Process state is not an accessibility/word query. Resume without any
      // UI inspection so native cleanup may finish before its CLOSED barrier.
      let background = app.wait(for: .runningBackground, timeout: 5)
        || app.wait(for: .runningBackgroundSuspended, timeout: 5)
      guard background else {
        DarwinSignal.post(prefix + "contain")
        _ = XCTWaiter.wait(for: [closed.expectation], timeout: 20)
        throw NSError(domain: "R3ActualBackgroundUnconfirmedNoCapture", code: 1)
      }
      app.activate()
    }
    guard XCTWaiter.wait(for: [closed.expectation], timeout: 35) == .completed else {
      DarwinSignal.post(prefix + "contain")
      // A timeout is not CLOSED. No screenshot, app query or diagnostic helper.
      XCUIDevice.shared.press(.home)
      throw NSError(domain: "R3NativeCleanupUnconfirmedNoCapture", code: 1)
    }
    guard XCTWaiter.wait(for: [passed.expectation], timeout: 1) == .completed else {
      throw NSError(domain: "R3NativeScenarioFailedAfterConcealment", code: 1)
    }
    // All app assertions below occur after concealment and exact native cleanup.
    if selected == "mismatch-save" {
      waitForLockedHome()
    } else if selected == "exhaust-restart" || selected == "show-again" {
      // Cancelling the fresh draft returns to its usable readiness page.
      wait("This phone is ready for Vizor Vault")
      XCTAssertTrue(waitForStableAction(identifier: "vault.setup.create"))
      let create = uniqueAction(identifier: "vault.setup.create")
      XCTAssertEqual(create?.label, "Continue")
      XCTAssertTrue(create?.isEnabled == true && create?.isHittable == true)
      XCTAssertFalse(element("Vault setup cancelled.").exists)
    } else {
      waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")
      if selected == "exhaust-close" {
        XCTAssertFalse(element("Vault setup stopped when Vizor Vault left the screen. Nothing was saved. Start setup again.").exists)
        XCTAssertFalse(element("Vault setup cancelled.").exists)
      }
      if selected == "words-home" {
        XCTAssertTrue(element("Vault setup stopped when Vizor Vault left the screen. Nothing was saved. Start setup again.").exists)
      }
    }
    let receipt = try JSONSerialization.data(withJSONObject: [
      "schema": "vault.ios-r3-created-ui.v1", "case": selected,
      "expectedSourceRevision": ProcessInfo.processInfo.environment["VAULT_EXPECTED_SOURCE_REVISION"] ?? "",
      "nativeClosedObserved": true, "syntheticCustodyOnly": true,
      "systemAuthenticationEstablished": false, "wordExported": false,
      "explicitScreenshots": 0, "randomWordAccessibilityQueries": 0,
    ], options: [.sortedKeys])
    let attachment = XCTAttachment(data: receipt, uniformTypeIdentifier: "public.json")
    attachment.name = "r3-created-generic-result.json"; attachment.lifetime = .keepAlways
    add(attachment)
  }

  private var app: XCUIApplication!
  private var selectedPINPromptCount = 0
  private var flowMotionEventIndex = 0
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
    let value = ProcessInfo.processInfo.environment["VAULT_SHARED_ROUTE_CASE"]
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
  private var isSystemKeychainRestoreSignTest: Bool {
    name.contains("testSystemKeychainRestoreLockOpenSignAndVerifyOriginalPCZT")
      || name.contains("testSystemKeychainLastWalletRemovalStartsAtWelcome")
      || name.contains("testSystemKeychainCreatedQuizAndColdPINOpen")
      || name.contains("testS7bStorageCreateWalletForReinstall")
      || name.contains("testS7bStorageAfterReinstallSetupAndUnlock")
      || name.contains("testS7bStorageCreateWalletForLostDocument")
      || name.contains("testS7bStorageLostDocumentShowsMissingNoSetup")
      || name.contains("testS7bStorageStopDuringSetupPhase1")
      || name.contains("testS7bStorageStopDuringSetupPhase2")
      || restoreProgressCaptureTheme != nil || mainnetSurfaceTheme != nil
  }
  private var restoreProgressCaptureTheme: String? {
    if name.contains("testRestoreProgressAndAccountLight") { return "light" }
    if name.contains("testRestoreProgressAndAccountDark") { return "dark" }
    if name.contains("testSecurityLogLight") { return "light" }
    if name.contains("testSecurityLogDark") { return "dark" }
    return nil
  }

  private var mainnetSurfaceTheme: String? {
    if name.contains("testMainnetSurfacesLight") { return "light" }
    if name.contains("testMainnetSurfacesDark") { return "dark" }
    return nil
  }

  private var publicCreationProgressTheme: String? {
    if name.contains("testPublicCreationProgressLight") { return "light" }
    if name.contains("testPublicCreationProgressDark") { return "dark" }
    return nil
  }

  private var randomVaultPersonaTheme: String? {
    if name.contains("testPublicSetupHomeThenConnectQRDark") { return "dark" }
    if name.contains("testPublicSetupHomeThenConnectQR") { return "light" }
    return nil
  }

  private var foundationIconTheme: String? {
    if name.contains("testFoundationIconsLight") { return "light" }
    if name.contains("testFoundationIconsDark") { return "dark" }
    return nil
  }

  private var preseededSigningWallet: Bool {
    ProcessInfo.processInfo.environment["VAULT_SIGNING_UI_PRESEEDED"] == "1"
  }

  private var signingRoundProfile: String? {
    if name.contains("testCanonicalSigningRoundPq16Done") { return "pq16" }
    if name.contains("testCanonicalSigningRoundVotingSingle") { return "voting-single" }
    if name.contains("testCanonicalSigningRoundVotingMulti") { return "voting-multi" }
    if name.contains("testCanonicalSigningRoundOrdinaryDone") ||
        name.contains("testPublicOrdinaryTransactionDetailsDesign") ||
        name.contains("testPublicPhrasePINIncludesSelectedWalletName") ||
        name.contains("testPassphraseOverlayVisualOnly") ||
        foundationIconTheme != nil ||
        isSystemKeychainRestoreSignTest ||
        name.contains("testSigningRoundPartialCancelRescan") ||
        name.contains("testCanonicalSigningRoundReviewBackgroundDrain") ||
        name.contains("testCanonicalSigningRoundRetainedResponseBackgroundDrain") {
      return "ordinary"
    }
    if name.contains("testCanonicalSigningRoundIndependentRequests") { return "two-round" }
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
    guard let text = ProcessInfo.processInfo.environment["VAULT_NATIVE_CORPUS_UI_DESCRIPTOR"] else { return nil }
    let data = Data(text.utf8)
    precondition((1...(96 * 1024)).contains(data.count))
    let descriptor = try! JSONDecoder().decode(NativeCorpusDescriptor.self, from: data)
    let cases: [String]
    switch (descriptor.schema, descriptor.network) {
    case ("vault.ios-native-corpus-ui.v1", "mainnet"):
      cases = ["mainnet-ordinary", "mainnet-self-payment", "mainnet-maximum-no-change"]
    case ("vault.ios-native-corpus-ui.v1", "testnet"):
      cases = ["testnet-ordinary", "testnet-self-payment", "testnet-maximum-no-change"]
    case ("vault.ios-native-immediate-ui.v1", "mainnet"):
      cases = ["main-immediate-3", "main-immediate-17"]
    case ("vault.ios-native-immediate-ui.v1", "testnet"):
      cases = ["test-immediate-3", "test-immediate-17"]
    default: preconditionFailure("Invalid native corpus family or network")
    }
    let index = descriptor.schema == "vault.ios-native-immediate-ui.v1"
      ? "4138c8c78fcf503587eb33f86f3a621c71c5451b6f202d4338543cd675a48dd3"
      : "75a7498c65098e034ee3d8e4781f9183647ccb4df4ee009ac3835a31d6f8432f"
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
    guard let value = ProcessInfo.processInfo.environment["VAULT_TWO_APP_NAMESPACE"] else { return nil }
    precondition(value.count == 16 &&
      value.allSatisfy({ ("0"..."9").contains(String($0)) || ("a"..."f").contains(String($0)) }),
      "Invalid VAULT_TWO_APP_NAMESPACE")
    return value
  }
  private var multipleRecipient: Bool {
    ProcessInfo.processInfo.environment["VAULT_SIGNING_PROFILE"] == "multiple_recipient_v1"
  }
  private var independentBatch: Bool {
    ProcessInfo.processInfo.environment["VAULT_SIGNING_PROFILE"] == "independent_transaction_batch_v1"
  }

  private var isFlowMotionCapture: Bool {
    name.contains("testFlowMotionReview")
  }

  private var flowMotionCaptureRunId: String {
    let value = ProcessInfo.processInfo.environment["VAULT_FLOW_CAPTURE_RUN_ID"] ?? ""
    precondition(value.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil)
    return value
  }

  private var flowMotionCaptureTheme: String {
    let value = ProcessInfo.processInfo.environment["VAULT_FLOW_CAPTURE_THEME"] ?? ""
    precondition(["light", "dark"].contains(value))
    return value
  }

  private var flowMotionCaptureFlow: String {
    let value = ProcessInfo.processInfo.environment["VAULT_FLOW_CAPTURE_FLOW"] ?? ""
    precondition((1...11).map(String.init).contains(value))
    return value
  }

  private var isWalkthroughFlowMotionCapture: Bool {
    let value = ProcessInfo.processInfo.environment["VAULT_FLOW_CAPTURE_VARIANT"]
    precondition(value == nil || value == "walkthrough" || value == "walkthrough-password" ||
                 value == "group1" || value == "group1-after")
    return value == "walkthrough" || value == "walkthrough-password"
  }

  private var isPasswordPhraseMotionCapture: Bool {
    flowMotionCaptureFlow == "7" &&
      ProcessInfo.processInfo.environment["VAULT_FLOW_CAPTURE_VARIANT"] == "walkthrough-password"
  }

  private var isGroup1FlowMotionCapture: Bool {
    let value = ProcessInfo.processInfo.environment["VAULT_FLOW_CAPTURE_VARIANT"]
    return value == "group1" || value == "group1-after"
  }

  private var isGroup1AfterCapture: Bool {
    ProcessInfo.processInfo.environment["VAULT_FLOW_CAPTURE_VARIANT"] == "group1-after"
  }

  private func amount(_ value: Int64) -> String {
    String(format: "%lld.%08lld ZEC", value / 100_000_000, value % 100_000_000)
  }

  private func spokenAddress(_ raw: String) -> String {
    "Full address, " + raw.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func reviewBlockHeight(_ height: Int) -> String {
    String(height).replacingOccurrences(
      of: #"\B(?=(\d{3})+(?!\d))"#, with: ",", options: .regularExpression)
  }

  private func semanticAmount(_ value: Int64) -> String {
    let whole = value / 100_000_000
    let remainder = value % 100_000_000
    if remainder == 0 { return "\(whole) \(fixtureCurrencyUnit)" }
    var fraction = String(format: "%08lld", remainder)
    while fraction.last == "0" { fraction.removeLast() }
    return "\(whole).\(fraction) \(fixtureCurrencyUnit)"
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
      let role = expected.recipients.count == 1 ? "To recipient" : "Recipient \(index + 1) of \(expected.recipients.count)"
      let summary = "\(role), \(semanticAmount(recipient.amount))"
      let summaryIdentifier = "vault.review.output.\(index).summary"
      reveal(identifier: summaryIdentifier)
      XCTAssertEqual(element(identifier: summaryIdentifier).label, summary)
      if sharedFields && index == 0 { reveal("Recipient output, Ironwood") }
      reveal(spokenAddress(recipient.address))
      if index == 0, let capturePrefix {
        recordDesignScreen("\(capturePrefix)-recipient-detail.png")
      }
    }
    if sharedFields { reveal("Network fee, \(semanticAmount(expected.fee))") }
    reveal("Change retained, \(semanticAmount(expected.change))")
    reveal("Back to Account 0 · verified by this phone")
    reveal("Change output, Ironwood")
    reveal(spokenAddress(expected.changeAddress))
    if sharedFields {
      tap(identifier: "vault.review.support_details")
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
  private var firstScanProbeFile: URL?
  private var firstScanStartedNs: UInt64?
  private var firstScanProbeAttached = false

  private func attachFirstScanProbe(reviewVisible: Bool) {
    guard let file = firstScanProbeFile, let start = firstScanStartedNs,
          !firstScanProbeAttached else { return }
    firstScanProbeAttached = true
    let observed = DispatchTime.now().uptimeNanoseconds
    DarwinSignal.post("com.keplr.vizor.vault.first-scan-probe.flush")
    let deadline = ProcessInfo.processInfo.systemUptime + 2
    var nativeEvents: [[String: Any]]?
    repeat {
      if let data = try? Data(contentsOf: file), data.count <= 128 * 1024 {
        nativeEvents = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]
        if nativeEvents != nil { break }
      }
      RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    } while ProcessInfo.processInfo.systemUptime < deadline
    try? FileManager.default.removeItem(at: file)

    var codes: [String] = []
    var supportOpened = false
    if !reviewVisible && app.state == .runningForeground &&
        element(identifier: "vault.screen.home").exists {
      let details = element(identifier: "vault.review.support_details")
      if details.exists && details.isHittable {
        details.tap()
        supportOpened = true
        let predicate = NSPredicate(format: "label BEGINSWITH %@", "Code: ")
        let labels = app.descendants(matching: .any).matching(predicate)
        _ = labels.firstMatch.waitForExistence(timeout: 3)
        codes = Array(Set(labels.allElementsBoundByIndex.compactMap { element in
          let label = element.label
          guard label.range(of: "^Code: [a-z0-9_]{1,96}$", options: .regularExpression)
            != nil else { return nil }
          return String(label.dropFirst("Code: ".count))
        })).sorted()
      }
    }
    let data = try! JSONSerialization.data(withJSONObject: [
      "schema": "vault.ios-first-scan-probe.v1",
      "tapUptimeNs": start, "observedUptimeNs": observed,
      "reviewVisible": reviewVisible, "supportOpened": supportOpened,
      "supportCodes": codes, "nativeTraceAvailable": nativeEvents != nil,
      "nativeEvents": nativeEvents ?? [],
    ], options: [.prettyPrinted, .sortedKeys])
    let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
    attachment.name = "first-scan-trace.json"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  override func setUpWithError() throws {
    selectedPINPromptCount = 0
    if isFlowMotionCapture {
      try XCTSkipUnless(
        ProcessInfo.processInfo.environment["VAULT_FLOW_CAPTURE_RUN_ID"] != nil,
        "Requires the explicitly selected public flow-review recording harness")
    }
    if (name.contains("testPassphraseWalletNativeFlowAccessibilityBaseline") ||
        name.contains("testFlutterRecoveryInputRestoresPublicFixtureWithoutCaptures") ||
        name.contains("testVaultEntryBackgroundWithoutCaptures")),
       ProcessInfo.processInfo.environment["VAULT_SENSITIVE_AX_AUDIT"] != "1" {
      throw NSError(domain: "SensitiveAccessibilityAudit", code: 1, userInfo: [
        NSLocalizedDescriptionKey: "Prepare the capture-disabled audit xctestrun before launching this test",
      ])
    }
    continueAfterFailure = false
    app = XCUIApplication(bundleIdentifier: "com.keplr.vizor.vault.e2e")
    // Password helpers below type through the actual system keyboard. Since the
    // Vault password keyboard became the fresh-install default, run as an
    // installation that explicitly turned it off; host tests cover the default.
    app.launchArguments = ["--vault-app-e2e", "--vault-system-password-keyboard-e2e"]
    if name.contains("testWalletJourney") {
      app.launchArguments.append("--wallet-journey")
      if name.contains("PasswordChange") || name.contains("QuizExposure") {
        app.launchArguments += ["--vault-presentation-preferences-e2e", "--vault-presentation-fresh"]
      } else {
        app.launchArguments.append("--wallet-fresh")
      }
      if name.contains("DurableLock") { app.launchArguments.append("--interrupt-change") }
      if name.contains("PolicyReadback") { app.launchArguments.append("--interrupt-policy") }
    }
    if ProcessInfo.processInfo.environment["VAULT_IOS_FIRST_SCAN_DIAGNOSIS"] == "1",
       signingRoundProfile == "voting-single" ||
         name.contains("testCanonicalSigningRoundOrdinaryDone") {
      let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(UUID().uuidString + ".first-scan.json")
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                              withIntermediateDirectories: true)
      firstScanProbeFile = file
      app.launchEnvironment["VAULT_IOS_FIRST_SCAN_PROBE"] = file.path
    }
    if let theme = foundationIconTheme ?? restoreProgressCaptureTheme ?? publicCreationProgressTheme
      ?? mainnetSurfaceTheme ?? randomVaultPersonaTheme {
      app.launchArguments += ["-AppleInterfaceStyle", theme == "dark" ? "Dark" : "Light"]
    }
    if welcomeFlow { app.launchArguments += ["--vault-welcome-flow-e2e", "--vault-unified-scan-supplement"] }
    if name.contains("testTestnetSwitchRequiresCredentialAndCancelRetainsMainnet") {
      app.launchArguments += ["--vault-flow-motion-capture-e2e"]
    }
    if name.contains("testPublicPasswordSigningPolicyAfterFaceID") {
      app.launchArguments += ["--vault-presentation-preferences-e2e", "--vault-presentation-fresh"]
    }
    if isFlowMotionCapture {
      app.launchArguments += [
        "--vault-flow-motion-capture-e2e", "-AppleInterfaceStyle",
        flowMotionCaptureTheme == "dark" ? "Dark" : "Light",
      ]
      app.launchEnvironment["VAULT_FLOW_CAPTURE_RUN_ID"] = flowMotionCaptureRunId
      if flowMotionCaptureFlow == "10" {
        app.launchArguments += [
          "--vault-presentation-preferences-e2e", "--vault-presentation-fresh",
        ]
      }
      if flowMotionCaptureFlow == "6" {
        app.launchArguments += ["--vault-signing-round-e2e", "ordinary"]
        if isWalkthroughFlowMotionCapture {
          app.launchEnvironment["VAULT_FLOW_CAPTURE_VARIANT"] = "walkthrough"
        }
      }
    }
    if name.contains("testPublicCreatedSeedPhraseGrid") ||
        publicCreationProgressTheme != nil ||
        name.contains("testPublicPINSetupSegments") ||
        name.contains("testPublicPasswordSetupChoiceAndConfirmation") ||
        name.contains("testPublicBiometricOptInSetup") ||
        name.contains("testPublicPasswordRestoreAndReauthorization") ||
        name.contains("testPublicPasswordSigningPolicyAfterFaceID") ||
        name.contains("testPublicPasswordFeedbackWithKeyboard") ||
        name.contains("testPublicStandaloneUnlockMethodSwitch") ||
        name.contains("testVaultEntryBackgroundWithoutCaptures") {
      app.launchArguments += ["--vault-flow-motion-capture-e2e"]
    }
    if name.contains("testPublicBiometricOptInSetup") {
      app.launchArguments += ["--vault-setup-biometrics-available-e2e"]
    }
    if let busyRun = ProcessInfo.processInfo.environment["VAULT_SETUP_BUSY_CAPTURE_RUN_ID"] {
      guard name.contains("testPublicCreationProgressLight"),
            busyRun.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil else {
        throw NSError(domain: "SetupBusyCaptureSelection", code: 1)
      }
      app.launchArguments += ["--vault-setup-busy-capture-e2e"]
      app.launchEnvironment["VAULT_SETUP_BUSY_CAPTURE_RUN_ID"] = busyRun
    }
    try prepareR3CreatedSelection()
    if name.contains("testSystemKeychainCreatedQuizAndColdPINOpen") {
      app.launchArguments += ["--vault-system-keychain-created-quiz-e2e"]
    }
    if name.contains("testSharedSpendV2SigningFlow") ||
        name.contains("testSharedSpendPartialCancelRescan") {
      app.launchArguments += ["--vault-ordinary-viewing-e2e"]
    }
    if preseededSigningWallet {
      precondition(["two-round", "pq16", "voting-single", "voting-multi"].contains(signingRoundProfile ?? ""))
      app.launchArguments.append("--vault-signing-round-preseeded")
    }
    if let signingRoundProfile {
      app.launchArguments += ["--vault-signing-round-e2e", signingRoundProfile]
      if ProcessInfo.processInfo.environment["VAULT_SIGNING_UI_SAPLING_CYCLE"] == "1" {
        precondition(name.contains("testCanonicalSigningRoundOrdinaryDone"))
        app.launchArguments += ["--vault-signing-round-sapling-cycle"]
      }
    }
    if isSystemKeychainRestoreSignTest {
      let runId = try XCTUnwrap(
        ProcessInfo.processInfo.environment["VAULT_IOS_SYSTEM_KEYCHAIN_RUN_ID"])
      guard runId.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
        throw NSError(domain: "SystemKeychainE2ESelection", code: 1)
      }
      app.launchArguments += ["--vault-system-keychain-e2e"]
      if name.contains("testS7bStorageAfterReinstallSetupAndUnlock") {
        app.launchArguments += ["--vault-system-keychain-resume-reinstalled-e2e"]
      }
      if name.contains("testS7bStorageLostDocumentShowsMissingNoSetup") {
        app.launchArguments += ["--vault-system-keychain-resume-lost-document-e2e"]
      }
      if name.contains("testS7bStorageStopDuringSetupPhase2") {
        app.launchArguments += ["--vault-system-keychain-resume-stopped-setup-e2e"]
      }
      app.launchEnvironment["VAULT_IOS_SYSTEM_KEYCHAIN_RUN_ID"] = runId
    }
    if name.contains("testSharedSpendPartialCancelRescan") {
      app.launchArguments += ["--vault-unified-partial-cancel-rescan-e2e"]
    }
    if name.contains("testSigningRoundPartialCancelRescan") {
      app.launchArguments += ["--vault-unified-partial-cancel-rescan-round-e2e"]
    }
    if let signingRoundLifecycleCase {
      app.launchArguments += ["--vault-signing-round-lifecycle-e2e", signingRoundLifecycleCase]
    }
    if name.contains("testPassphraseWalletNativeFlow") {
      app.launchArguments += ["--vault-passphrase-e2e"]
    }
    if name.contains("testSuccessfulCreationModeRestartAndRestore") {
      app.launchArguments += ["--vault-create-mode-e2e"]
      for key in ["VAULT_IOS_CREATION_RUN_ID", "VAULT_IOS_CREATION_NONCE"] {
        let value = try XCTUnwrap(ProcessInfo.processInfo.environment[key])
        guard value.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
          throw NSError(domain: "CreationModeTestSelection", code: 1)
        }
        app.launchEnvironment[key] = value
      }
    }
    if let iosIntakeFaultCase {
      app.launchArguments += ["--vault-ios-intake-fault-e2e", iosIntakeFaultCase]
    }
    if let sharedRouteCase {
      app.launchArguments += ["--vault-shared-route-e2e", sharedRouteCase]
    }
    if isIOSSourcePartBoundaryTest {
      app.launchArguments += ["--vault-ios-source-parts-e2e"]
    }
    if isIOSIntakeBudgetTest {
      app.launchArguments += ["--vault-ios-intake-budget-e2e"]
    }
    if isIOSByteBoundaryTest {
      app.launchArguments += ["--vault-ios-byte-boundaries-e2e"]
    }
    if let iosSigningFaultCase {
      let valid = [
        "camera_permission_denied", "review_auth_denied", "sign_auth_denied",
        "background_held_sign_completion", "expired_held_sign_completion",
        "custody_missing_at_sign", "custody_corrupt_at_sign",
        "response_render_rejected", "consumed_lease_replay",
      ]
      guard valid.contains(iosSigningFaultCase),
            let runId = ProcessInfo.processInfo.environment["VAULT_IOS_SIGNING_FAULT_RUN_ID"],
            let nonce = ProcessInfo.processInfo.environment["VAULT_IOS_SIGNING_FAULT_NONCE"],
            runId.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
            nonce.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
        throw NSError(domain: "IOSSigningFaultSelection", code: 1)
      }
      app.launchArguments += ["--vault-ios-signing-fault-e2e", iosSigningFaultCase]
      app.launchEnvironment["VAULT_IOS_SIGNING_FAULT_RUN_ID"] = runId
      app.launchEnvironment["VAULT_IOS_SIGNING_FAULT_NONCE"] = nonce
    }
    if name.contains("testBasicRecoveryAccountAddressPhraseAndRetirementWithoutSigning") {
      app.launchArguments.append("--vault-basic-recovery-e2e")
    }
    if name.contains("testBasicRecoveryAccountAddressPhraseAndRetirementWithoutSigning") ||
       name.contains("testAccountRevealCancelBeforeCredentialKeepsQrHiddenUntilFreshApproval") ||
       name.contains("testAccountNameAndQrPresentationLifetime") ||
       name.contains("testColdLaunchViewingLifetime") ||
       name.contains("testProtectedViewingRestartsAfterDeniedAuthentication") {
      app.launchArguments += ["--vault-presentation-preferences-e2e", "--vault-presentation-fresh"]
    }
    if isNativeProducerTest {
      let selectedSchema = name.contains("testNativeImmediateSigningProfiles")
        ? "vault.ios-native-immediate-ui.v1"
        : name.contains("testNativeCorpusSigningProfiles") ? "vault.ios-native-corpus-ui.v1" : nil
      guard Self.nativeCorpusDescriptor?.schema == selectedSchema else {
        throw NSError(domain: "NativeCorpusTestSelection", code: 1)
      }
      let runId = try XCTUnwrap(ProcessInfo.processInfo.environment["VAULT_NATIVE_PRODUCER_RUN_ID"])
      let nonce = try XCTUnwrap(ProcessInfo.processInfo.environment["VAULT_NATIVE_PRODUCER_RUNTIME_NONCE"])
      guard nonce.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
        throw NSError(domain: "NativeProducerRuntimeNonce", code: 1)
      }
      app.launchEnvironment["VAULT_NATIVE_PRODUCER_RUN_ID"] = runId
      app.launchEnvironment["VAULT_NATIVE_PRODUCER_RUNTIME_NONCE"] = nonce
      app.launchArguments += ["--vault-native-producer-profile", Self.nativeProducerProfiles[0]]
      try awaitNativeProducerHostVerification(runId)
      nativeProducerLaunchAuthorized = true
    }
    if isCurrentSharedPairingTest {
      let namespace = try XCTUnwrap(ProcessInfo.processInfo.environment["VAULT_CURRENT_SHARED_NAMESPACE"])
      let runId = try XCTUnwrap(ProcessInfo.processInfo.environment["VAULT_CURRENT_SHARED_RUN_ID"])
      let network = try XCTUnwrap(ProcessInfo.processInfo.environment["VAULT_CURRENT_SHARED_NETWORK"])
      let profile = try currentSharedProfile()
      let sources = try currentSharedSourceEnvironment()
      guard namespace.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil,
            runId.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
            ["mainnet", "testnet"].contains(network) else {
        throw NSError(domain: "CurrentSharedPairing", code: 1)
      }
      app.launchArguments += ["--vault-current-shared-pairing", namespace]
      app.launchEnvironment["VAULT_CURRENT_SHARED_RUN_ID"] = runId
      app.launchEnvironment["VAULT_CURRENT_SHARED_PROFILE"] = profile
      try prepareCurrentSharedUIBridge(namespace: namespace, runId: runId,
                                       network: network, profile: profile, sources: sources)
      try awaitNativeProducerHostVerification(runId)
    }
    if isCanonicalPairedTest {
      let environment = ProcessInfo.processInfo.environment
      let namespace = try XCTUnwrap(environment["VAULT_CANONICAL_PAIRED_NAMESPACE"])
      let containers = try XCTUnwrap(environment["VAULT_CANONICAL_PAIRED_CONTAINER_PARENT"])
      let runId = try XCTUnwrap(environment["VAULT_CANONICAL_PAIRED_RUN_ID"])
      let network = try XCTUnwrap(environment["VAULT_CANONICAL_PAIRED_NETWORK"])
      guard namespace.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil,
            runId.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
            network == "testnet", containers.hasSuffix("/Containers/Data/Application"),
            ["ordinary-ironwood", "sapling-own-ironwood", "sapling-external-ironwood",
             "sapling-p2pkh", "sapling-external-refusal"].contains(
               environment["VAULT_CANONICAL_PAIRED_SCENARIO"] ?? "")
      else { throw NSError(domain: "CanonicalPairedSelection", code: 1) }
      app.launchArguments += ["--vault-canonical-paired", namespace]
      for name in ["RUN_ID", "NETWORK", "VAULT_COMMIT", "VAULT_TREE",
                   "COMPANION_COMMIT", "COMPANION_TREE", "SCENARIO"] {
        app.launchEnvironment["VAULT_CANONICAL_PAIRED_\(name)"] = try XCTUnwrap(
          environment["VAULT_CANONICAL_PAIRED_\(name)"])
      }
      app.launchEnvironment["VAULT_CANONICAL_PAIRED_CONSUMER"] =
        environment["VAULT_CANONICAL_PAIRED_CONSUMER"]
    }
    if let twoAppNamespace {
      app.launchArguments += ["--vault-two-app-e2e", twoAppNamespace]
    } else if multipleRecipient {
      app.launchArguments += ["--vault-multiple-recipient-e2e"]
    } else if independentBatch {
      app.launchArguments += ["--vault-independent-batch-e2e"]
    }
    if isIOSSigningFaultBatch { return }
    allowOwnedCameraPromptIfPresent()
    launchOnFixtureNetwork()
    if isCurrentSharedPairingTest {
      let runId = try XCTUnwrap(ProcessInfo.processInfo.environment["VAULT_CURRENT_SHARED_RUN_ID"])
      try awaitNativeProducerHostVerification(
        currentSharedSha256(Data(("current-shared-runtime:" + runId).utf8)))
    }
  }

  private var fixtureNetworkActivationPending = false

  private func launchOnFixtureNetwork() {
    app.launch()
    fixtureNetworkActivationPending = !name.contains("testProtectedViewingRestartsAfterDeniedAuthentication")
  }

  private func identifiedSettingsSwitch(identifier: String) -> XCUIElement? {
    let role = element(identifier: identifier)
    guard role.exists, role.isEnabled, role.isHittable,
          !role.frame.isEmpty, !role.frame.isNull, !role.frame.isInfinite,
          app.frame.contains(role.frame) else { return nil }
    let windows = app.windows.allElementsBoundByIndex.filter { window in
      window.exists && window.descendants(matching: .any).matching(
        NSPredicate(format: "identifier == %@", identifier)).count == 1 &&
        window.descendants(matching: .any).matching(
          NSPredicate(format: "identifier == %@", "vault.screen.settings")).count == 1
    }
    XCTAssertLessThanOrEqual(windows.count, 1, "The switch must have one Settings window owner")
    guard windows.count == 1, windows[0].frame.contains(role.frame) else { return nil }
    let peers = windows[0].switches.allElementsBoundByIndex.filter { candidate in
      candidate.exists && role.frame.insetBy(dx: -1, dy: -1).contains(candidate.frame)
    }
    XCTAssertLessThanOrEqual(peers.count, 1, "The typed role must have a unique native switch peer")
    guard peers.count == 1 else { return nil }
    let peer = peers[0]
    guard peer.elementType == .switch, peer.isEnabled, peer.isHittable,
          windows[0].frame.contains(peer.frame), app.frame.contains(peer.frame) else { return nil }
    return peer
  }

  private var fixtureNetworkForAssertions: String {
    let selected = Self.nativeCorpusDescriptor?.network
      ?? ProcessInfo.processInfo.environment["VAULT_CANONICAL_PAIRED_NETWORK"]
      ?? ProcessInfo.processInfo.environment["VAULT_CURRENT_SHARED_NETWORK"] ?? "testnet"
    precondition(["mainnet", "testnet"].contains(selected), "Invalid fixture network")
    // The existing packaged signing-round contract requires testnet for every
    // canonical case. Do not infer the expected currency from displayed copy.
    if signingRoundProfile != nil { precondition(selected == "testnet") }
    return selected
  }

  private var fixtureCurrencyUnit: String {
    switch fixtureNetworkForAssertions {
    case "mainnet": return "ZEC"
    case "testnet": return "TAZ"
    default: preconditionFailure("Invalid fixture network")
    }
  }

  private func selectFixtureNetworkAfterWalletReady(pin: String = "123456") {
    guard fixtureNetworkActivationPending else { return }
    fixtureNetworkActivationPending = false
    guard fixtureNetworkForAssertions == "testnet" else { return }
    activateFixtureNetwork("testnet", pin: pin)
  }

  private func activateFixtureNetwork(_ network: String, pin: String = "123456") {
    let request = "com.keplr.vizor.vault.fixture-network.\(network)"
    let ready = DarwinSignal(test: self, name: request + ".ready", oneShot: true)
    DarwinSignal.post(request)
    if network == "testnet" {
      enterSelectedWalletPIN(pin, expectedPrompt: nil)
    }
    wait(for: [ready.expectation], timeout: 15)
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
  }

  private func runTwoAppDynamicOrdinarySigningRoundTrip(namespace: String) throws {
    let signalPrefix = "com.keplr.vizor.vault.two-app.\(namespace)."
    restoreFixture()

    let ready = DarwinSignal(test: self, name: signalPrefix + "ready-written")
    DarwinSignal.post(signalPrefix + "ready")
    wait(for: [ready.expectation], timeout: 10)

    for _ in 0..<6 { app.swipeDown() }
    recordDesignScreen("two-app-home-before-signing.png")
    tap(identifier: "vault.action.scan_request")
    allowCameraIfPrompted()
    waitForScreen(identifier: "vault.screen.review", expectedText: "Review payment")
    recordDesignScreen("two-app-dynamic-review-top.png")
    for label in ["From Account 0", "To recipient", "Network fee", "Change retained",
                  "Expiry height", "Technical bindings", "Total leaving Account 0"] {
      reveal(label)
    }
    tap(identifier: "vault.review.memo.expand")
    reveal("Memo contents")
    let reviewScreenshot = XCTAttachment(screenshot: app.screenshot())
    reviewScreenshot.name = "two-app-dynamic-review.png"
    reviewScreenshot.lifetime = .keepAlways
    add(reviewScreenshot)

    let handoff = DarwinSignal(test: self, name: signalPrefix + "handoff-accepted")
    holdApproval()
    authenticate("Allow")
    waitForScreen(identifier: "vault.screen.response", expectedText: "Signed response")
    let qr = "Signed response QR frame 1 of 1. Scan with Vizor Wallet."
    waitForQrFrame(identifierPrefix: "vault.qr.response.frame.")
    XCTAssertEqual(qrFrame(identifierPrefix: "vault.qr.response.frame.").label, qr)
    let screenshot = XCTAttachment(screenshot: app.screenshot())
    screenshot.name = "two-app-signed-response.png"
    screenshot.lifetime = .keepAlways
    add(screenshot)

    let visible = DarwinSignal(test: self, name: signalPrefix + "response-visible-written")
    DarwinSignal.post(signalPrefix + "response-visible")
    wait(for: [visible.expectation], timeout: 10)
    wait(for: [handoff.expectation], timeout: 118)

    tap(identifier: "vault.response.done")
    waitForScreen(identifier: "vault.screen.response", expectedText: "Signed locally")
    recordDesignScreen("two-app-signed-locally.png")
    XCTAssertFalse(qrFrame(identifierPrefix: "vault.qr.response.frame.").exists)
    tap(identifier: "vault.action.close")
    assertCleanUsableHomeAfterDone()
    waitForLockedHome()
    recordDesignScreen("two-app-home-after-signing.png")

    let completed = DarwinSignal(test: self, name: signalPrefix + "complete-written")
    DarwinSignal.post(signalPrefix + "complete")
    wait(for: [completed.expectation], timeout: 10)
  }

  private var hiddenCloseCaptureDisabled: Bool {
    // Lifecycle evidence uses public role facts, including around empty editors.
    name.contains("testPassphraseWalletNativeFlowLockAndBackgroundWithoutCaptures") ||
      name.contains("testVaultEntryBackgroundWithoutCaptures")
  }

  private func recordDesignScreen(_ name: String, fullDisplay: Bool = false) {
    guard !hiddenCloseCaptureDisabled else { return }
    let screenshot = XCTAttachment(screenshot: fullDisplay
      ? XCUIScreen.main.screenshot() : app.screenshot())
    screenshot.name = name
    screenshot.lifetime = .keepAlways
    add(screenshot)
  }

  override func record(_ issue: XCTIssue) {
    if name.contains("testVaultEntryBackgroundWithoutCaptures") {
      super.record(issue)
      return
    }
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
    restoreFixture()

    // First owner: review uses the process viewing identity. The fresh read is
    // denied only after the deliberate signing gesture.
    tap(identifier: "vault.action.scan_request")
    allowCameraIfPrompted()
    waitForScreen(identifier: "vault.screen.review", expectedText: "Review payment")
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
    slideToApprove(identifier: "vault.review.approve")
    authenticate("Deny")
    wait("Scan a new request when you are ready.")
    tap(identifier: "vault.action.retry")

    // Second owner: background cancellation wins while a delayed synthetic
    // authorization is still pending. Its later success must be ignored.
    waitForScreen(identifier: "vault.screen.review", expectedText: "Review payment")
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
    slideToApprove(identifier: "vault.review.approve")
    authenticate("Allow after delay")
    XCUIDevice.shared.press(.home)
    Thread.sleep(forTimeInterval: 2.2)
    app.activate()
    waitForLockedHome()

    // Third owner: review remains viewing-only. One fresh protected read after
    // Slide revalidates and signs the exact request.
    tap(identifier: "vault.action.scan_request")
    waitForScreen(identifier: "vault.screen.review", expectedText: "Review payment")
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
    verifySharedSpendValueFlow(ExpectedFlow(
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
    slideToApprove(identifier: "vault.review.approve")
    authenticate("Allow")
    waitForScreen(identifier: "vault.screen.response", expectedText: "Signed")
    waitForQrFrame(identifierPrefix: "vault.qr.response.frame.")
    let screenshot = XCTAttachment(screenshot: app.screenshot())
    screenshot.name = "shared-spend-v2-response.png"
    screenshot.lifetime = .keepAlways
    add(screenshot)
    finishResponseToHome()
    waitForLockedHome()
  }

  private func verifySharedSpendValueFlow(_ expected: ExpectedFlow) {
    reveal("From Account 0, spending from \(semanticAmount(expected.input)), input pool Ironwood")
    for (index, recipient) in expected.recipients.enumerated() {
      let role = expected.recipients.count == 1 ? "To recipient" : "Recipient \(index + 1) of \(expected.recipients.count)"
      reveal("\(role), \(semanticAmount(recipient.amount))")
      reveal("Recipient pool, Ironwood")
      reveal(spokenAddress(recipient.address))
    }
    reveal("Network fee, \(semanticAmount(expected.fee))")
    reveal("Total leaving Account 0\n\(semanticAmount(expected.recipients.reduce(expected.fee) { $0 + $1.amount }))")
    tap(identifier: "vault.review.transaction_details")
    reveal("Back to you, \(semanticAmount(expected.change))")
    reveal("Back to Account 0 · verified by this phone")
    reveal("Change pool, Ironwood")
    reveal(spokenAddress(expected.changeAddress))
    reveal("Expires at block\n\(expected.expiryHeight)")
    tap(identifier: "vault.action.close")
  }

  private func currentSharedSigningAction() -> String {
    let action = element(identifier: "vault.review.approve")
    let expression = try! NSRegularExpression(
      pattern: #"^Slide to (send|protect|move|delegate) [0-9]+(?:\.[0-9]{1,8})? \#(fixtureCurrencyUnit)$"#
    )
    let label = action.label
    let range = NSRange(label.startIndex..<label.endIndex, in: label)
    XCTAssertNotNil(
      expression.firstMatch(in: label, range: range),
      "Missing bound result-labelled approval"
    )
    return label
  }

  func testFoundationIconsLight() throws { try captureFoundationIcons() }

  func testFoundationIconsDark() throws { try captureFoundationIcons() }

  private func captureFoundationIcons() throws {
    let theme = try XCTUnwrap(foundationIconTheme)
    let prefix = "foundation-icons-\(theme)"
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")
    recordDesignScreen("\(prefix)-welcome.png")

    restoreFixture(readinessCaptureName: "\(prefix)-readiness-result.png")
    waitForScreen(identifier: "vault.screen.home", expectedText: "Scan request")
    recordDesignScreen("\(prefix)-home.png")

    openSettings()
    showSettingsTopForCapture()
    recordDesignScreen("\(prefix)-settings.png")
    reveal(identifier: "vault.settings.protection")
    tap(identifier: "vault.settings.protection")
    XCTAssertTrue(element("Vizor Vault checks").waitForExistence(timeout: 10))
    XCTAssertTrue(element("You confirm").exists)
    XCTAssertFalse(element("This phone is offline").exists)
    recordDesignScreen("\(prefix)-offline-check.png")
    tap(identifier: "vault.action.back")
    tap(identifier: "vault.action.back")
    waitForScreen(identifier: "vault.screen.home", expectedText: "Scan request")

    tap(identifier: "vault.action.scan_request")
    allowCameraIfPrompted()
    waitForScreen(identifier: "vault.screen.review", expectedText: "Review payment")
    recordDesignScreen("\(prefix)-review.png")
    tap(identifier: "vault.request.cancel")
    waitForScreen(identifier: "vault.screen.home", expectedText: "Scan request")
  }

  func testPublicOrdinaryTransactionDetailsDesign() throws {
    prepareCanonicalSigningRoundWallet()
    tap(identifier: "vault.action.scan_request")
    allowCameraIfPrompted()
    waitForScreen(identifier: "vault.screen.review", expectedText: "Review payment")
    XCTAssertFalse(element("Review send").exists)
    reveal(identifier: "vault.review.transaction_details")
    tap(identifier: "vault.review.transaction_details")
    wait("Transaction details")
    XCTAssertTrue(element("Inputs").exists)
    XCTAssertTrue(element("Outputs").exists)
    XCTAssertFalse(uniqueAction(identifier: "vault.review.approve")?.isHittable == true)
    recordDesignScreen("ordinary-actual-app-transaction-details.png")
    let backToReview = element("Back to review")
    XCTAssertTrue(backToReview.isHittable)
    backToReview.tap()
    wait(identifier: "vault.screen.review")
    let details = element(identifier: "vault.review.transaction_details")
    XCTAssertTrue(details.isHittable, "Returning to review restores the details row's scroll position")
    XCTAssertTrue(uniqueAction(identifier: "vault.review.approve")?.isHittable == true)
    app.swipeDown(velocity: .fast)
    waitForScreen(identifier: "vault.screen.review", expectedText: "Review payment")
    tap(identifier: "vault.request.cancel")
    waitForLockedHome()
  }

  func testPublicPhrasePINIncludesSelectedWalletName() throws {
    prepareCanonicalSigningRoundWallet()
    waitForLockedHome()
    let walletName = selectedWalletName()
    openSettings()
    tap(identifier: "vault.phrase.entry")
    waitForScreen(identifier: "vault.screen.credential", expectedText: "To show the secret passphrase for \(walletName).")
    waitForCredentialCopy(walletName)
    recordDesignScreen("phrase-pin-selected-wallet.png")
    exitCredential()
    wait(identifier: "vault.phrase.entry")
    tap(identifier: "vault.phrase.entry")
    enterSelectedWalletPIN(expectedPrompt: 1)
    waitForScreen(identifier: "vault.native.phrase.screen", expectedText: "Your Secret Passphrase")
    XCTAssertTrue(element(walletName).exists)
    let words = readNativeWordGrid(identifierNamespace: "vault.native.phrase.word", expectedPublic: true)
    XCTAssertEqual(words.count, 24)
    guard words.count == 24 else { return }
    recordDesignScreen("fidelity-seed-phrase-reshow.png")
    tap(identifier: "vault.native.phrase.done")
    wait(identifier: "vault.phrase.entry")
    XCTAssertFalse(element(identifier: "vault.native.phrase.screen").exists)
  }

  func testCanonicalSigningRoundOrdinaryDone() throws {
    // Keep the real key-by-key system keyboard path covered in one gate case.
    prepareCanonicalSigningRoundWallet(useSystemKeyboardKeys: true)

    if firstScanProbeFile != nil { firstScanStartedNs = DispatchTime.now().uptimeNanoseconds }
    tap(identifier: "vault.action.scan_request")
    allowCameraIfPrompted()
    waitForScreen(identifier: "vault.screen.review", expectedText: "Review payment")
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
    recordDesignScreen("signing-round-w15-review.png")
    slideToApprove(identifier: "vault.review.approve")
    enterSigningPIN(expectedPrompt: 1, headline: signingHeadline(totalLeaving: 210_000, fee: 10_000))
    captureCanonicalSigningRoundResponse(
      profile: "signing-round-ordinary", suffix: "signed-response")

    tap(identifier: "vault.response.done")
    assertCleanUsableHomeAfterDone()
    waitForLockedHome()
    if ProcessInfo.processInfo.environment["VAULT_SIGNING_UI_SAPLING_CYCLE"] == "1" {
      tap(identifier: "vault.action.scan_request")
      allowCameraIfPrompted()
      waitForScreen(identifier: "vault.screen.review", expectedText: "Move to Ironwood")
      tap(identifier: "vault.review.transaction_details")
      reveal("2 notes · Sapling")
      reveal("Ironwood")
      tap(identifier: "vault.action.back")
      waitForScreen(identifier: "vault.screen.review", expectedText: "Move to Ironwood")
      reveal("Tx fee")
      reveal("0.0002 TAZ")
      slideToApprove(identifier: "vault.review.approve", expectedLabel: "move 0.0198 TAZ")
      enterSigningPIN(expectedPrompt: 2, headline: "To sign \(semanticAmount(20_000))")
      captureCanonicalSigningRoundResponse(profile: "signing-round-ordinary", suffix: "sapling-response")
      reveal("Scan only with your Vizor Wallet. Anyone who scans this can see this vault's Sapling activity.")
      tap(identifier: "vault.response.done")
      assertCleanUsableHomeAfterDone()
      waitForLockedHome()
      tap(identifier: "vault.action.scan_request")
      allowCameraIfPrompted()
      waitForScreen(identifier: "vault.screen.review", expectedText: "Review payment")
      tap(identifier: "vault.review.transaction_details")
      reveal("2 notes · Sapling")
      reveal("Ironwood")
      tap(identifier: "vault.action.back")
      waitForScreen(identifier: "vault.screen.review", expectedText: "Review payment")
      reveal("Total leaving")
      reveal("0.02 TAZ")
      slideToApprove(identifier: "vault.review.approve", expectedLabel: "send 0.0198 TAZ")
      enterSigningPIN(expectedPrompt: 3, headline: signingHeadline(totalLeaving: 2_000_000, fee: 20_000))
      captureCanonicalSigningRoundResponse(profile: "signing-round-ordinary", suffix: "sapling-payment-response")
      reveal("Scan only with your Vizor Wallet. Anyone who scans this can see this vault's Sapling activity.")
      tap(identifier: "vault.response.done")
      assertCleanUsableHomeAfterDone()
      waitForLockedHome()
    }
    assertFinalSigningHomeHasNoResponseCard()
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
  }

  /// U2 regression: restoring the known public phrase creates the real Root64
  /// record through Security.framework, commit locks it, the native PIN flow opens the exact
  /// selected wallet, and the real Rust grant signs the accepted request.
  /// The focused host runner must decode these QR attachments and pass them to
  /// verify_signing_round_app_response against the original PCZT fixture.
  func testSystemKeychainRestoreLockOpenSignAndVerifyOriginalPCZT() throws {
    XCTAssertTrue(isSystemKeychainRestoreSignTest)
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")

    // This public 24-word vector goes through IOSDirectRecoveryNative and the
    // product recovery UI. No Root64 bytes or ciphertext are injected.
    restoreFixture()
    waitForLockedHome()
    tap(identifier: "vault.action.scan_request")
    allowCameraIfPrompted()
    waitForScreen(identifier: "vault.screen.review", expectedText: "Review payment")
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
    slideToApprove(identifier: "vault.review.approve")
    enterSigningPIN(expectedPrompt: 1, headline: signingHeadline(totalLeaving: 210_000, fee: 10_000))
    let responseFrames = captureCanonicalSigningRoundResponse(
      profile: "signing-round-system-keychain", suffix: "signed-response")
    XCTAssertGreaterThan(responseFrames, 0)

    finishResponseToHome()
    waitForLockedHome()
    assertFinalSigningHomeHasNoResponseCard()
    recordDesignScreen("system-keychain-home-after-signing")
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)

    let receipt = try JSONSerialization.data(withJSONObject: [
      "schema": "vault.ios-system-keychain-restore-sign-ui.v1",
      "systemKeychainRequired": true,
      "syntheticStorageAllowed": false,
      "syntheticAuthenticationAllowed": false,
      "nativeRecoveryRequired": true,
      "generatedCreateRouteExercised": false,
      "walletCreationRoute": "restore-known-public-recovery-phrase",
      "rustPINGrantRequired": true,
      "responseFrames": responseFrames,
      "originalPCZTVerificationRequiredByHost": true,
    ], options: [.sortedKeys])
    let attachment = XCTAttachment(data: receipt, uniformTypeIdentifier: "public.json")
    attachment.name = "system-keychain-restore-lock-open-sign.json"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  func testSystemKeychainLastWalletRemovalStartsAtWelcome() throws {
    XCTAssertTrue(isSystemKeychainRestoreSignTest)
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")
    // Public words, real Security.framework root, files, Rust and PIN flow.
    restoreFixture()
    waitForLockedHome()
    assertDuplicateSetupPINBeforeWords()
    openSettings()
    tap(identifier: "vault.retirement.entry")
    recordDesignScreen("fidelity-removal-start.png")
    slideToApprove(identifier: "vault.retirement.approve")
    enterSelectedWalletPIN(expectedPrompt: 1, title: "Enter this vault’s PIN")
    wait("Vault removed")
    recordDesignScreen("fidelity-wallet-removed.png")

    app.terminate()
    app.launchArguments += ["--vault-system-keychain-resume-empty-e2e"]
    app.launch()
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")
    let create = element(identifier: "vault.setup.create")
    XCTAssertTrue(create.exists && create.isHittable)
    XCTAssertFalse(element(identifier: "vault.screen.credential").exists)
    XCTAssertFalse(element("Storage could not be checked").exists)
    let image = XCTAttachment(screenshot: app.screenshot())
    image.name = "actual-keychain-last-wallet-removed-cold-welcome"
    image.lifetime = .keepAlways
    add(image)

    // Complete the journey that the invalid empty map had blocked, through
    // ordinary Welcome restore, public words and native PIN UI.
    restoreFixture()
    waitForLockedHome()
    openSettings()
    tap(identifier: "vault.settings.lock_wallet")
    waitForStandalonePIN()
    enterFlowMotionPIN("123456")
    waitForLockedHome()

    // A third process must recover that newly restored slot without resetting
    // its retained real Keychain root, then open Home with the actual PIN.
    app.terminate()
    app.launchArguments.removeAll { $0 == "--vault-system-keychain-resume-empty-e2e" }
    app.launchArguments += ["--vault-system-keychain-resume-stored-e2e"]
    app.launch()
    waitForStandalonePIN()
    XCTAssertFalse(element(identifier: "vault.setup.create").exists)
    enterFlowMotionPIN("123456")
    waitForLockedHome()
    XCTAssertFalse(element("Storage could not be checked").exists)
    let home = XCTAttachment(screenshot: app.screenshot())
    home.name = "actual-keychain-post-removal-restored-cold-pin-open-home"
    home.lifetime = .keepAlways
    add(home)
  }

  func testSystemKeychainCreatedQuizAndColdPINOpen() throws {
    let runId = try XCTUnwrap(ProcessInfo.processInfo.environment["VAULT_IOS_SYSTEM_KEYCHAIN_RUN_ID"])
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")
    try createAndCompleteQuiz(runId: runId, method: "testSystemKeychainCreatedQuizAndColdPINOpen")
    wait("Backup confirmed")
    tap(identifier: "vault.setup.backup.save")
    waitForLockedHome()
    app.terminate()
    app.launchArguments += ["--vault-system-keychain-resume-stored-e2e"]
    app.launch()
    waitForStandalonePIN()
    enterFlowMotionPIN("123456")
    waitForLockedHome()
    XCTAssertFalse(element("Storage could not be checked").exists)
  }

  // S7b storage gate case (a), phase 1: populate a wallet before host simctl uninstall/reinstall.
  func testS7bStorageCreateWalletForReinstall() throws {
    XCTAssertTrue(isSystemKeychainRestoreSignTest)
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")
    restoreFixture()
    waitForLockedHome()
  }

  // S7b storage gate case (a), phase 2: after host simctl uninstall/reinstall the
  // wallet folder is absent and the Keychain root is whatever the OS retained;
  // setup works and opens with PIN.
  func testS7bStorageAfterReinstallSetupAndUnlock() throws {
    XCTAssertTrue(isSystemKeychainRestoreSignTest)
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")
    restoreFixture()
    waitForLockedHome()
    openSettings()
    tap(identifier: "vault.settings.lock_wallet")
    waitForStandalonePIN()
    enterFlowMotionPIN("123456")
    waitForLockedHome()
    refreshSystemKeychainEvidence()
    XCTAssertFalse(element("Storage could not be checked").exists)
    XCTAssertFalse(element("Protected storage is missing").exists)
  }

  // S7b storage gate case (b), phase 1: populate a wallet before host removes only wallets.bin.
  func testS7bStorageCreateWalletForLostDocument() throws {
    XCTAssertTrue(isSystemKeychainRestoreSignTest)
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")
    restoreFixture()
    waitForLockedHome()
  }

  // S7b storage gate case (b), phase 2: host removed only wallets.bin while the
  // wallet folder, attempts.bin and Keychain root remain intact; verify
  // "Protected storage is missing" is shown and setup is not offered.
  func testS7bStorageLostDocumentShowsMissingNoSetup() throws {
    XCTAssertTrue(isSystemKeychainRestoreSignTest)
    wait("Protected storage is missing")
    refreshSystemKeychainEvidence()
    XCTAssertFalse(element(identifier: "vault.setup.create").exists)
    XCTAssertFalse(element(identifier: "vault.screen.welcome").exists)
  }

  // S7b storage gate case (c), phase 1: advance setup past PIN to backup introduction.
  // The root journal has already finished and been removed; the Keychain root, empty
  // wallets.bin and attempts.bin remain, proving a process stopped during setup leaves
  // resumable setup state rather than losing custody.
  func testS7bStorageStopDuringSetupPhase1() throws {
    XCTAssertTrue(isSystemKeychainRestoreSignTest)
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")
    launchRecoveryFromWelcome(entryIdentifier: "vault.setup.create", expectedAction: "Create Wallet")
    waitForPublicBackupIntroduction()
    refreshSystemKeychainEvidence()
  }

  // S7b storage gate case (c), phase 2: relaunch over those exact stopped-setup files
  // (Keychain root, attempts.bin, wallets.bin; no root.prepare) and complete setup.
  func testS7bStorageStopDuringSetupPhase2() throws {
    XCTAssertTrue(isSystemKeychainRestoreSignTest)
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")
    restoreFixture()
    waitForLockedHome()
    refreshSystemKeychainEvidence()
    XCTAssertFalse(element("Storage could not be checked").exists)
    XCTAssertFalse(element("Protected storage is missing").exists)
  }

  private func refreshSystemKeychainEvidence() {
    let request = "com.keplr.vizor.vault.system-keychain-e2e.refresh-evidence"
    let written = DarwinSignal(test: self, name: request + "-written", oneShot: true)
    DarwinSignal.post(request)
    wait(for: [written.expectation], timeout: 10)
  }

  private func createAndCompleteQuiz(runId: String, method: String) throws {
    let env = ProcessInfo.processInfo.environment
    let manifestPath = try XCTUnwrap(env["VAULT_CREATED_QUIZ_EFFECTIVE_XCTESTRUN"])
    let data = try Data(contentsOf: URL(fileURLWithPath: manifestPath))
    let manifest = try XCTUnwrap(
      PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    let target = try XCTUnwrap(manifest["RunnerAppUITests"] as? [String: Any])
    guard runId.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
          target["SystemAttachmentLifetime"] as? String == "keepNever",
          target["OnlyTestIdentifiers"] as? [String] == ["AppFlowUITests/" + method],
          (target["SkipTestIdentifiers"] as? [String] ?? []).isEmpty else {
      throw NSError(domain: "CreatedQuizCapturePolicyUnconfirmed", code: 1)
    }
    let complete = DarwinSignal(test: self, name: "com.keplr.vizor.vault.created-quiz.\(runId)", oneShot: true)
    launchRecoveryFromWelcome(entryIdentifier: "vault.setup.create", expectedAction: "Create Wallet")
    waitForPublicBackupIntroduction()
    tap(identifier: "vault.setup.backup.reveal_words")
    // Native test code owns the quiz while there are generated word options.
    // Do not query app accessibility or take a capture before completion.
    guard XCTWaiter.wait(for: [complete.expectation], timeout: 28) == .completed else {
      XCUIDevice.shared.press(.home)
      throw NSError(domain: "NativeCreatedQuizDidNotComplete", code: 1)
    }
  }

  func testSharedSpendPartialCancelRescan() throws {
    try runPartialCancelRescan(expectedProgress: "Receiving request… 16% estimated")
  }

  func testSigningRoundPartialCancelRescan() throws {
    try runPartialCancelRescan(expectedProgress: "Receiving request… 11% estimated")
  }

  private func runPartialCancelRescan(expectedProgress: String) throws {
    prepareCanonicalSigningRoundWallet()

    tap(identifier: "vault.action.scan_request")
    allowCameraIfPrompted()
    waitForScreen(identifier: "vault.screen.request_scan", expectedText: expectedProgress)
    XCTAssertTrue(element(identifier: "vault.request.cancel").isEnabled)
    tap(identifier: "vault.request.cancel")
    waitForLockedHome()
    observeUnifiedExit()

    tap(identifier: "vault.action.scan_request")
    waitForScreen(identifier: "vault.screen.review", expectedText: "Review payment")
    XCTAssertTrue(element(identifier: "vault.request.cancel").isEnabled)
    tap(identifier: "vault.request.cancel")
    waitForLockedHome()
    observeUnifiedExit()
  }

  func testCanonicalSigningRoundPq16Done() throws {
    prepareCanonicalSigningRoundWallet()
    tap(identifier: "vault.action.scan_request")
    allowCameraIfPrompted()
    waitForScreen(identifier: "vault.screen.review", expectedText: "Send from Quantum-Safe funds")
    reveal("Your recipient and amount are public.")
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
    slideToApprove(identifier: "vault.review.approve")
    // The second output pays our own external address. Neither output is verified return.
    enterSigningPIN(expectedPrompt: 1, headline: signingHeadline(totalLeaving: 16 * 1_500_000, fee: 795_000))
    XCTAssertEqual(captureCanonicalSigningRoundResponse(profile: "pq16", suffix: "signed-response"), 142)
    tap(identifier: "vault.response.done")
    assertCleanUsableHomeAfterDone()
    waitForLockedHome()
    assertFinalSigningHomeHasNoResponseCard()
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
  }

  func testCanonicalSigningRoundVotingSingle() throws {
    try runCanonicalVotingReview("voting-single")
  }

  func testCanonicalSigningRoundVotingMulti() throws {
    try runCanonicalVotingReview("voting-multi")
  }

  private func runCanonicalVotingReview(_ profile: String) throws {
    let data = Data(try XCTUnwrap(
      ProcessInfo.processInfo.environment["VAULT_VOTING_REVIEWS_JSON"]).utf8)
    let cases = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: [String: Any]])
    let expected = try XCTUnwrap(cases[profile])
    XCTAssertEqual(expected["schema"] as? String, "vault.recoverable-voting-app-review.v1")
    XCTAssertEqual(expected["sourceIndexSha256"] as? String,
      "bf32bfd31141802155377beb1131bb9c96580aeb1642b6d70c4d5a0ca955a58a")
    let delegated = try XCTUnwrap(expected["delegatedAmountZat"] as? Int64)
    let raw = try XCTUnwrap(expected["rawAmountZat"] as? Int64)
    let members = try XCTUnwrap(expected["memberCount"] as? Int)
    XCTAssertEqual(expected["feeZat"] as? Int, 0)
    XCTAssertEqual(expected["totalLeavingZat"] as? Int, 0)
    prepareCanonicalSigningRoundWallet()
    let walletName = selectedWalletName()
    if firstScanProbeFile != nil { firstScanStartedNs = DispatchTime.now().uptimeNanoseconds }
    tap(identifier: "vault.action.scan_request")
    allowCameraIfPrompted()
    waitForScreen(identifier: "vault.screen.review", expectedText: "Sign vote")
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
    reveal("Voting power")
    reveal("Voting power \(semanticAmount(delegated))")
    let hotkey = try XCTUnwrap(expected["hotkeyAddress"] as? String)
    let hotkeyLabel = spokenAddress(hotkey)
      .replacingOccurrences(of: "Full address, ", with: "Delegation recipient, ")
    reveal(hotkeyLabel)
    reveal("No funds are sent")
    reveal("Account\n\(walletName)", leadingLines: true)
    reveal("Sign vote")
    reveal("Network\nZcash testnet")
    let roundName = try XCTUnwrap(expected["roundName"] as? String)
    let snapshotHeight = try XCTUnwrap(expected["snapshotHeight"] as? Int)
    reveal("Voting round\n\(roundName)")
    reveal("Snapshot height\n\(reviewBlockHeight(snapshotHeight))")
    reveal("Round name and snapshot are from Vizor Wallet.")
    recordDesignScreen("\(profile)-review.png")
    reveal(identifier: "vault.review.delegation_details")
    tap(identifier: "vault.review.delegation_details")
    var detailFields = [
      (label: "Voting power", value: semanticAmount(delegated)),
      (label: "Amount before rounding", value: semanticAmount(raw)),
    ]
    if members > 1 {
      let amounts = try XCTUnwrap(expected["memberDelegatedAmountsZat"] as? [Int64])
      XCTAssertEqual(amounts.count, members)
      for (index, value) in amounts.enumerated() {
        detailFields.append((label: "Part \(index + 1) of \(members)", value: semanticAmount(value)))
      }
    }
    detailFields.append((label: "Voting round", value: roundName))
    detailFields.append((label: "Snapshot height", value: reviewBlockHeight(snapshotHeight)))
    func visibleDetailText(_ element: XCUIElement) -> Bool {
      guard element.exists && element.isEnabled && element.isHittable else { return false }
      let frame = element.frame
      return !frame.isEmpty && !frame.isNull && !frame.isInfinite && app.frame.contains(frame)
    }
    for field in detailFields {
      // Current DetailRow merges the exact field and value into one AX row.
      let expectedRow = "\(field.label)\n\(field.value)"
      let rowQuery = app.staticTexts.matching(NSPredicate(format: "label == %@", expectedRow))
      func visibleRows() -> [XCUIElement] {
        rowQuery.allElementsBoundByIndex.filter(visibleDetailText)
      }
      for _ in 0..<16 {
        if !visibleRows().isEmpty { break }
        app.swipeUp(velocity: .slow)
      }
      for _ in 0..<16 {
        if !visibleRows().isEmpty { break }
        app.swipeDown(velocity: .slow)
      }
      let rows = visibleRows()
      guard rows.count == 1, let row = rows.first else {
        let geometry = XCTAttachment(string:
          "expectedRow=\(expectedRow)\n" + rowQuery.allElementsBoundByIndex.map {
            "row=\($0.label) frame=\($0.frame) visible=\(visibleDetailText($0))"
          }.joined(separator: "\n"))
        geometry.name = "voting-details-row-\(field.label)-geometry.txt"
        geometry.lifetime = .keepAlways
        add(geometry)
        XCTFail("Delegation details must expose one visible exact field/value row: \(expectedRow)")
        return
      }
      let rowFrame = row.frame
      // Flutter exposes the page content as flat AX peers. Prove the
      // Details page is active with its button, not the static row's path.
      let pageAction = "Back to review"
      let windows = app.windows.allElementsBoundByIndex.filter { window in
        window.exists && window.frame.contains(rowFrame) &&
          window.buttons.matching(NSPredicate(format: "label == %@", pageAction))
            .allElementsBoundByIndex.contains {
              $0.exists && $0.isEnabled && $0.isHittable && window.frame.contains($0.frame)
            }
      }
      guard windows.count == 1 else {
        XCTFail("Delegation details must have one active app-owned window: \(field.label)")
        return
      }
    }
    reveal("Round name and snapshot are from Vizor Wallet.")
    reveal(hotkeyLabel)
    recordDesignScreen("\(profile)-details.png")
    let backToSummary = element("Back to review")
    XCTAssertTrue(backToSummary.isHittable)
    backToSummary.tap()
    waitForScreen(identifier: "vault.screen.review", expectedText: "Sign vote")
    slideToApprove(identifier: "vault.review.approve", expectedLabel: "Slide to delegate")
    enterSigningPIN(expectedPrompt: 1, headline: "To sign the vote")
    captureCanonicalSigningRoundResponse(profile: profile, suffix: "signed-response")
    reveal("Screen stays awake. Scan this with Vizor Wallet to finish this request.")
    tap(identifier: "vault.response.done")
    assertCleanUsableHomeAfterDone()
    waitForLockedHome()
    assertFinalSigningHomeHasNoResponseCard()
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
  }

  private func prepareImmediateSigningLock() {
    prepareCanonicalSigningRoundWallet()
    openSettings()
    tap(identifier: "vault.settings.auto_lock")
    tap(identifier: "vault.settings.auto_lock.immediately")
    tap(identifier: "vault.action.back")
    tap(identifier: "vault.action.back")
    waitForLockedHome(selectFixtureNetwork: false)
  }

  func testCanonicalSigningRoundReviewBackgroundDrain() throws {
    prepareImmediateSigningLock()

    tap(identifier: "vault.action.scan_request")
    allowCameraIfPrompted()
    waitForScreen(identifier: "vault.screen.review", expectedText: "Review payment")
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)

    let drained = DarwinSignal(test: self,
      name: "com.keplr.vizor.vault.signing-round-e2e.background-drain-complete", oneShot: true)
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) ||
      app.state == .runningBackgroundSuspended)
    wait(for: [drained.expectation], timeout: 15)
    app.activate()
    waitForStandalonePIN()
    journeyHome()
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
  }

  func testCanonicalSigningRoundRetainedResponseBackgroundDrain() throws {
    prepareImmediateSigningLock()

    tap(identifier: "vault.action.scan_request")
    allowCameraIfPrompted()
    waitForScreen(identifier: "vault.screen.review", expectedText: "Review payment")
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
    slideToApprove(identifier: "vault.review.approve")
    enterSigningPIN(expectedPrompt: 1, headline: signingHeadline(totalLeaving: 210_000, fee: 10_000))
    captureCanonicalSigningRoundResponse(
      profile: "signing-round-ordinary", suffix: "lifecycle-signed-response")
    finishResponseToHome()
    waitForLockedHome()

    let drained = DarwinSignal(test: self,
      name: "com.keplr.vizor.vault.signing-round-e2e.background-drain-complete", oneShot: true)
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) ||
      app.state == .runningBackgroundSuspended)
    wait(for: [drained.expectation], timeout: 15)
    app.activate()
    waitForStandalonePIN()
    journeyHome()
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
  }

  func testCanonicalSigningRoundIndependentRequests() throws {
    prepareCanonicalSigningRoundWallet()

    tap(identifier: "vault.action.scan_request")
    allowCameraIfPrompted()
    waitForScreen(identifier: "vault.screen.review", expectedText: "Review internal move")
    XCTAssertFalse(element("Request 1 of 2").exists)
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
    slideToApprove(identifier: "vault.review.approve")
    enterSigningPIN(expectedPrompt: 1, headline: "To sign \(semanticAmount(15_000))")
    captureCanonicalSigningRoundResponse(
      profile: "signing-round-two-round", suffix: "round-0-response")

    tap(identifier: "vault.response.done")
    assertCleanUsableHomeAfterDone()
    waitForLockedHome()
    tap(identifier: "vault.action.scan_request")
    allowCameraIfPrompted()
    waitForScreen(identifier: "vault.screen.review", expectedText: "Review payment")
    XCTAssertFalse(element("Request 2 of 2").exists)
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
    slideToApprove(identifier: "vault.review.approve")
    enterSigningPIN(expectedPrompt: 2, headline: signingHeadline(totalLeaving: 85_000, fee: 10_000))
    captureCanonicalSigningRoundResponse(
      profile: "signing-round-two-round", suffix: "round-1-response")
    tap(identifier: "vault.response.done")
    assertCleanUsableHomeAfterDone()
    waitForLockedHome()
    assertFinalSigningHomeHasNoResponseCard()
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
  }

  func testCanonicalSigningRoundHiddenContextLifecycle() throws {
    prepareCanonicalSigningRoundWallet()
    let baseWalletName = selectedWalletName()
    let baseVaultID = selectedVaultID()

    openSettings()
    tap(identifier: "vault.passphrase.entry")
    wait(identifier: "vault.screen.extra_word")
    // The page compares the raw entries. Rust normalizes the word they share.
    rejectMismatchedExtraWords(nfkd: true)
    fillFlutterExtraWordFixture(nfkd: true)
    wait(identifier: "vault.extraWord.submit", requireEnabled: true)
    let opened = journeySignal("hidden-opened")
    tap(identifier: "vault.extraWord.submit")
    wait(for: [opened.expectation], timeout: 15)
    waitForExtraWordVaultSettings()
    wait(identifier: "vault.passphrase.entry", requireEnabled: true)

    tap(identifier: "vault.action.back")
    waitForPassphraseHome(baseVaultID: baseVaultID)
    tap(identifier: "vault.home.connect_wallet")
    tapAccountExportButton(credential: .pin("123456"))
    let accountFrames = captureAccountQrFrames(
      attachmentPrefix: "signing-round-hidden-account")
    XCTAssertTrue((1...6).contains(accountFrames))
    tap(identifier: "vault.account_export.hide")
    waitForPassphraseHome(baseVaultID: baseVaultID)

    tap(identifier: "vault.action.scan_request")
    allowCameraIfPrompted()
    for round in 0..<2 {
      waitForScreen(
        identifier: "vault.screen.review",
        expectedText: round == 0 ? "Review internal move" : "Review payment"
      )
      XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
      slideToApprove(identifier: "vault.review.approve")
      enterSigningPIN(expectedPrompt: round + 1, headline: round == 0
        ? signingHeadline(totalLeaving: 15_000, fee: 15_000)
        : signingHeadline(totalLeaving: 85_000, fee: 10_000))
      captureCanonicalSigningRoundResponse(
        profile: "signing-round-hidden", suffix: "round-\(round)-response")
      finishResponseToHome()
      waitForPassphraseHome(baseVaultID: baseVaultID)
      if round == 0 {
        tap(identifier: "vault.action.scan_request")
        allowCameraIfPrompted()
      }
    }

    let backgroundDrain = DarwinSignal(
      test: self,
      name: "com.keplr.vizor.vault.signing-round-e2e.background-drain-complete")
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) ||
      app.state == .runningBackgroundSuspended)
    wait(for: [backgroundDrain.expectation], timeout: 20)
    app.activate()
    // The hidden vault closed on background; grace keeps the base one open.
    waitForLockedHome()
    XCTAssertFalse(element(identifier: "vault.screen.account_qr").exists)
    XCTAssertEqual(selectedWalletName(), baseWalletName)
    XCTAssertEqual(selectedVaultID(), baseVaultID)
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
  }

  private func assertFinalSigningHomeHasNoResponseCard() {
    let scan = element(identifier: "vault.action.scan_request")
    XCTAssertTrue(scan.isHittable && scan.isEnabled)
    XCTAssertFalse(app.descendants(matching: .any).matching(
      NSPredicate(format: "label BEGINSWITH %@", "Response shown")).firstMatch.exists)
    XCTAssertFalse(element("Show response again").exists)
    let ownerZero = DarwinSignal(
      test: self, name: "com.keplr.vizor.vault.signing-round-e2e.final-home-owner-zero")
    DarwinSignal.post("com.keplr.vizor.vault.signing-round-e2e.final-home")
    wait(for: [ownerZero.expectation], timeout: 10)
  }

  private func prepareCanonicalSigningRoundWallet(useSystemKeyboardKeys: Bool = false) {
    if preseededSigningWallet {
      precondition(!useSystemKeyboardKeys)
      unlockPublicFixtureWithPIN("123456")
      waitForLockedHome()
      return
    }
    // Restore through the current welcome action. The 23-abandon + art public
    // vector is shared by the signing-round corpus and Android isolated lane.
    restoreFixture(useSystemKeyboardKeys: useSystemKeyboardKeys)
  }

  @discardableResult
  private func captureCanonicalSigningRoundResponse(profile: String, suffix: String) -> Int {
    waitForScreen(
      identifier: "vault.screen.response",
      expectedText: "Show to Vizor Wallet"
    )
    reveal("Signed")
    XCTAssertFalse(element(identifier: "vault.action.scan_next_request").exists)
    return captureNativeProducerQr(
      profile: profile,
      label: "Signed response QR",
      frameIdentifierPrefix: "vault.qr.response.frame.",
      suffix: suffix
    )
  }

  func testIOSSigningFaultCameraPermissionDenied() throws {
    XCTAssertEqual(iosSigningFaultCase, "camera_permission_denied")
    prepareSigningFaultWallet()
    tap(identifier: "vault.action.scan_request")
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
    let runId = try XCTUnwrap(ProcessInfo.processInfo.environment["VAULT_IOS_SIGNING_FAULT_RUN_ID"])
    let baseNonce = try XCTUnwrap(ProcessInfo.processInfo.environment["VAULT_IOS_SIGNING_FAULT_NONCE"])
    guard runId.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
          baseNonce.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
      throw NSError(domain: "IOSSigningFaultSelection", code: 2)
    }
    app.terminate()
    app.launchArguments = ["--vault-app-e2e", "--vault-ios-signing-fault-e2e", scenario]
    app.launchEnvironment["VAULT_IOS_SIGNING_FAULT_RUN_ID"] = runId
    app.launchEnvironment["VAULT_IOS_SIGNING_FAULT_NONCE"] = signingFaultNonce(baseNonce, scenario)
    launchOnFixtureNetwork()
    prepareSigningFaultWallet()
    tap(identifier: "vault.action.scan_request")
    allowCameraIfPrompted()
    if scenario == "review_auth_denied" {
      authenticate("Deny")
      wait("Request closed")
      try proveSigningFaultReplacement()
      return
    }
    authenticate("Allow")
    waitForScreen(identifier: "vault.screen.review", expectedText: "Review payment")
    if scenario == "custody_missing_at_sign" {
      slideToApprove(identifier: "vault.review.approve")
      wait("Protected storage is missing")
      XCTAssertFalse(element(identifier: "vault.action.scan_request").exists)
      XCTAssertFalse(element(identifier: "vault.action.retry").exists)
      try captureSigningFaultDrain()
      return
    }
    slideToApprove(identifier: "vault.review.approve")
    if scenario == "sign_auth_denied" {
      authenticate("Deny")
      wait("Request closed")
      try proveSigningFaultReplacement()
      return
    }
    let nonce = app.launchEnvironment["VAULT_IOS_SIGNING_FAULT_NONCE"]!
    let held = scenario.contains("held_sign_completion")
      ? DarwinSignal(test: self, name: "com.keplr.vizor.vault.signing-fault.\(runId).\(nonce).held")
      : nil
    authenticate("Allow")
    if let held { wait(for: [held.expectation], timeout: 15) }
    let release = "com.keplr.vizor.vault.signing-fault.\(runId).\(nonce).release"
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
      Thread.sleep(forTimeInterval: 300.25)
      DarwinSignal.post(release)
      wait("Request expired. Scan it again to start a new review.")
      try proveSigningFaultReplacement(expired: true)
      return
    }
    if scenario == "custody_corrupt_at_sign" {
      wait("Your wallet data didn't pass its check")
      XCTAssertFalse(element(identifier: "vault.action.scan_request").exists)
      XCTAssertFalse(element(identifier: "vault.action.retry").exists)
      try captureSigningFaultDrain()
      return
    }
    if scenario == "response_render_rejected" {
      wait("Signed response unavailable. Check Vizor Wallet before signing again.")
      try proveSigningFaultReplacement()
      return
    }
    XCTAssertEqual(scenario, "consumed_lease_replay")
    waitForScreen(identifier: "vault.screen.response", expectedText: "Signed")
    let responseQr = waitForQrFrame(identifierPrefix: "vault.qr.response.frame.")
    XCTAssertTrue(responseQr.label.hasPrefix("Signed response QR frame "))
    try captureSigningFaultObservation("response-visible")
    finishResponseToHome()
    waitForLockedHome()
    try captureSigningFaultObservation("response-closed")
    try proveSigningFaultReplacement(fromHome: true)
  }

  private func proveSigningFaultReplacement(fromHome: Bool = false, expired: Bool = false) throws {
    tap(identifier: fromHome
      ? "vault.action.scan_request"
      : expired
        ? "vault.action.scan_new_request"
        : "vault.action.retry")
    waitForScreen(identifier: "vault.screen.request_scan", expectedText: "Receiving request… 20% estimated")
    tap(identifier: "vault.request.cancel")
    waitForLockedHome()
    try captureSigningFaultDrain()
  }

  private func captureSigningFaultDrain() throws {
    try captureSigningFaultObservation("snapshot")
  }

  private func captureSigningFaultObservation(_ action: String) throws {
    let runId = try XCTUnwrap(app.launchEnvironment["VAULT_IOS_SIGNING_FAULT_RUN_ID"])
    let nonce = try XCTUnwrap(app.launchEnvironment["VAULT_IOS_SIGNING_FAULT_NONCE"])
    let prefix = "com.keplr.vizor.vault.signing-fault.\(runId).\(nonce)."
    let written = DarwinSignal(test: self, name: prefix + action + "-written")
    DarwinSignal.post(prefix + action)
    wait(for: [written.expectation], timeout: 10)
  }

  private func signingFaultNonce(_ base: String, _ scenario: String) -> String {
    SHA256.hash(data: Data((base + ":" + scenario).utf8))
      .map { String(format: "%02x", $0) }.joined()
  }

  private func prepareSigningFaultWallet() {
    restoreFixture()
  }

  private func openSetupPreparation(entryIdentifier: String, additionalVault: Bool = false) {
    tap(identifier: entryIdentifier)
    continueSetupPreparationAfterEntry(additionalVault: additionalVault)
  }

  private func continueSetupPreparationAfterEntry(additionalVault: Bool = false) {
    if !additionalVault {
      wait("Two phones, one wallet")
      tap(identifier: "vault.setup.how_continue")
    }
    wait("Prepare this phone")
  }

  private func openAdditionWelcome() {
    tap(identifier: "vault.settings.add_wallet")
    wait("Add more vaults")
    tap(identifier: "vault.setup.how_continue")
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")
  }

  private func runSetupReadinessCheck(expectedAction: String) {
    let prepareID = "vault.setup.check_protection"
    let checks = [
      "vault.setup.confirm_phone_passcode", "vault.setup.confirm_offline",
      "vault.setup.confirm_airplane", "vault.setup.confirm_wifi",
      "vault.setup.confirm_bluetooth", "vault.setup.confirm_location",
      "vault.setup.confirm_update", "vault.setup.confirm_paper",
    ]
    let required: Set<String> = ["vault.setup.confirm_update", "vault.setup.confirm_paper"]
    var witnessed = Set<String>()
    let deadline = Date().addingTimeInterval(45)
    var scrolls = 0
    var started = false
    XCTAssertFalse(element(identifier: prepareID).isEnabled)
    while Date() < deadline {
      var tapped = false
      for id in checks {
        guard let control = uniqueAction(identifier: id) else { continue }
        // Flutter 3.50 SemanticsObject maps checked to the native 0/1 value,
        // independently of the selected trait. Read the real exported state.
        guard let value = control.value as? String, value == "0" || value == "1" else {
          XCTFail("Prepare checkbox lacks an exact checked value: \(id), \(String(describing: control.value))")
          return
        }
        if value == "1" { witnessed.insert(id) }
        else {
          control.tap()
          let settled = min(deadline, Date().addingTimeInterval(3))
          while Date() < settled && element(identifier: id).exists &&
              (element(identifier: id).value as? String) == "0" {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
          }
          XCTAssertTrue(!element(identifier: id).exists || (element(identifier: id).value as? String) == "1")
          tapped = true
          break
        }
      }
      if !tapped && witnessed.isSuperset(of: required),
          let prepare = uniqueAction(identifier: prepareID) {
        XCTAssertEqual(prepare.label, "Check this phone")
        prepare.tap()
        started = true
        break
      }
      if !tapped {
        if scrolls < 12 { app.swipeUp(velocity: .slow) }
        else { app.swipeDown(velocity: .slow) }
        scrolls += 1
      }
    }
    XCTAssertTrue(started, "Actual manual Prepare checks did not enable Check this phone within the action budget")
    guard started else { return }
    let id = expectedAction == "Import Wallet" ? "vault.setup.restore" : "vault.setup.create"
    // The disabled Continue already has this identifier while the checks run.
    // Wait for the final action (which may become Continue anyway) before sampling its frame.
    wait(identifier: id, requireEnabled: true)
    XCTAssertTrue(waitForStableAction(identifier: id))
    XCTAssertTrue(["Continue", "Continue anyway"].contains(element(identifier: id).label))
  }

  private func launchRecoveryFromWelcome(
    entryIdentifier: String, expectedAction: String, pin: String = "123456",
    additionalVault: Bool = false
  ) {
    openSetupPreparation(entryIdentifier: entryIdentifier, additionalVault: additionalVault)
    runSetupReadinessCheck(expectedAction: expectedAction)
    tap(identifier: entryIdentifier)
    enterSetupPIN(pin)
  }

  private func assertDuplicateSetupPINBeforeWords() {
    openSettings()
    openAdditionWelcome()
    openSetupPreparation(entryIdentifier: "vault.setup.create", additionalVault: true)
    runSetupReadinessCheck(expectedAction: "Create Wallet")
    tap(identifier: "vault.setup.create")
    enterSetupPIN("123456")
    wait("Another vault uses this PIN. Choose a different PIN.")
    XCTAssertTrue(element("Set a PIN").exists)
    XCTAssertFalse(element(identifier: "vault.native.recovery.show_words").exists)
    XCTAssertFalse(element(identifier: "vault.native.recovery.word.1").exists)
    exitCredential()
    leaveSetupLock()
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")
    tap(identifier: "vault.action.back")
    waitForStandalonePIN()
    enterFlowMotionPIN("123456")
    waitForLockedHome()
  }

  private func enterSetupPIN(_ pin: String, capture: Bool = false) {
    waitForScreen(identifier: "vault.screen.setup_lock", expectedText: "How do you want to unlock Vizor Vault?")
    if capture {
      assertSetupLockProgress()
      recordDesignScreen("pilot-pin-method")
    }
    tap(identifier: "vault.setup.lock.method.pin")
    tap(identifier: "vault.setup.lock.continue")
    wait("Set a PIN")
    XCTAssertFalse(element(identifier: "vault.native.recovery.word_input").exists)
    XCTAssertFalse(element(identifier: "vault.native.recovery.show_words").exists)
    XCTAssertFalse(element(identifier: "vault.native.recovery.word.1").exists)
    if capture {
      assertSetupLockProgress(native: true)
      recordDesignScreen("pilot-pin-set")
    }
    enterFlowMotionPIN(pin)
    wait("Confirm PIN")
    XCTAssertFalse(element(identifier: "vault.native.recovery.word_input").exists)
    XCTAssertFalse(element(identifier: "vault.native.recovery.show_words").exists)
    if capture {
      assertSetupLockProgress(native: true)
      recordDesignScreen("pilot-pin-confirm")
    }
    enterFlowMotionPIN(pin)
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
  }

  private enum AccountExportCredential {
    case pin(String)
    case password(String)
  }

  private func tapAccountExportButton(credential: AccountExportCredential) {
    waitForScreen(
      identifier: "vault.screen.account_export",
      expectedText: "Connect Vizor Wallet"
    )
    let action = element(identifier: "vault.account_export.shielded_only")
    XCTAssertEqual(action.label, "Shielded only. You can add Quantum-Safe keys later.")
    XCTAssertTrue(action.isEnabled && waitForStableAction(identifier: action.identifier))
    XCTAssertFalse(element(identifier: "vault.screen.account_qr").exists)
    tap(identifier: action.identifier)
    XCTAssertFalse(element(identifier: "vault.screen.account_qr").exists)
    let show = element(identifier: "vault.account_export.approve")
    XCTAssertEqual(show.label, "Show QR")
    XCTAssertTrue(waitForStableAction(identifier: show.identifier))
    tap(identifier: show.identifier)
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
    XCTAssertFalse(element(identifier: "vault.screen.account_qr").exists,
      "The account QR must stay hidden until this selected vault's credential succeeds")
    switch credential {
    case .pin(let pin):
      wait("Enter your PIN")
      XCTAssertFalse(element(identifier: "vault.screen.account_qr").exists)
      // Account verification grants no signing read; keep its prompt out of signing evidence.
      enterSelectedWalletPIN(pin, expectedPrompt: nil)
    case .password(let password):
      wait("Enter your password")
      XCTAssertFalse(element(identifier: "vault.screen.account_qr").exists)
      let field = element(identifier: "vault.credential.password.primary")
      XCTAssertTrue(field.waitForExistence(timeout: 10) && field.isEnabled && field.isHittable)
      enterVaultPassword(password)
    }
    waitForScreen(identifier: "vault.screen.account_qr", expectedText: "Scan with Vizor Wallet")
  }

  private func assertCleanUsableHomeAfterDone() {
    waitForScreen(identifier: "vault.screen.home", expectedText: "Scan request")
    let scan = resolvedAction(
      identifier: "vault.action.scan_request",
      ownerScreen: "vault.screen.home",
      requireButton: true
    )
    XCTAssertEqual(scan?.elementType, .button)
    XCTAssertEqual(scan?.label, "Scan request")
    XCTAssertTrue(scan?.isEnabled == true && scan?.isHittable == true)
    XCTAssertFalse(element(
      "The response QR was closed. Check Vizor Wallet before signing this request again."
    ).exists)
    XCTAssertFalse(element(identifier: "vault.action.close").exists)
  }

  private func finishResponseToHome() {
    tap(identifier: "vault.response.done")
    assertCleanUsableHomeAfterDone()
  }

  private func slideToApprove(identifier: String, expectedLabel: String? = nil) {
    let slide = element(identifier: identifier)
    let copy: String
    if let expectedLabel {
      copy = expectedLabel
    } else {
      switch identifier {
      case "vault.review.approve": copy = currentSharedSigningAction()
      case "vault.retirement.approve": copy = "Slide to remove"
      default:
        XCTFail("Unknown approval identifier: \(identifier)")
        return
      }
    }
    XCTAssertTrue(
      slide.label.contains(copy),
      "Approval identifier \(identifier) did not preserve expected copy: \(copy)"
    )
    XCTAssertTrue(slide.isEnabled && waitForStableAction(identifier: identifier))
    // The knob has a fixed width even when the track expands on iPad.
    let knobX = min(0.1, 28 / max(1, slide.frame.width))
    slide.coordinate(withNormalizedOffset: CGVector(dx: knobX, dy: 0.5))
      .press(forDuration: 0.15, thenDragTo:
        slide.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)))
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
    restoreFixture()

    tap(identifier: "vault.action.scan_request")
    allowCameraIfPrompted()
    waitForScreen(identifier: "vault.screen.review", expectedText: "Review transactions")
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
    tap(identifier: "vault.request.cancel")
    waitForLockedHome()
    observeUnifiedExit()

    tap(identifier: "vault.action.scan_request")
    wait("This request exceeds the supported limits. Return to Vizor Wallet to prepare a new request.")
    waitForLockedHome()
    XCTAssertTrue(element(identifier: "vault.action.scan_request").isEnabled)
    XCTAssertFalse(element(identifier: "vault.action.close_request").exists)
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
    tap(identifier: "vault.review.support_details")
    wait("Code: resource_limit")
    tap(identifier: "vault.action.close")
    waitForLockedHome()
    observeUnifiedExit()

    tap(identifier: "vault.action.scan_request")
    waitForScreen(identifier: "vault.screen.review", expectedText: "Review transactions")
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
    tap(identifier: "vault.request.cancel")
    waitForLockedHome()
    observeUnifiedExit()
  }

  func testIOSIntakeBudgetRecovery() throws {
    XCTAssertTrue(isIOSIntakeBudgetTest)
    restoreFixture()

    for index in 0..<4 {
      tap(identifier: "vault.action.scan_request")
      if index == 0 { allowCameraIfPrompted() }
      if index == 2 {
        wait("Couldn't verify this request")
        tap(identifier: "vault.action.retry")
      } else {
        wait("Return to Vizor Wallet to prepare a new request.")
        tap(identifier: "vault.action.close_request")
        waitForLockedHome()
        tap(identifier: "vault.action.scan_request")
      }
      authenticate("Allow", timeout: 30)
      waitForScreen(identifier: "vault.screen.review", expectedText: "Review migration")
      tap(identifier: "vault.request.cancel")
      waitForLockedHome()
    }
  }

  func testIOSByteBoundaryRecovery() throws {
    XCTAssertTrue(isIOSByteBoundaryTest)
    restoreFixture()

    tap(identifier: "vault.action.scan_request")
    allowCameraIfPrompted()
    authenticate("Allow", timeout: 30)
    waitForScreen(identifier: "vault.screen.review", expectedText: "Review migration")
    tap(identifier: "vault.request.cancel")
    waitForLockedHome()

    let failureMessages = [
      "Return to Vizor Wallet to prepare a new request.",
      "Couldn't verify this request",
      "Return to Vizor Wallet to prepare a new request.",
    ]
    for message in failureMessages {
      tap(identifier: "vault.action.scan_request")
      wait(message)
      if message == "Return to Vizor Wallet to prepare a new request." {
        tap(identifier: "vault.action.close_request")
        waitForLockedHome()
        tap(identifier: "vault.action.scan_request")
      } else {
        tap(identifier: "vault.action.retry")
      }
      authenticate("Allow", timeout: 30)
      waitForScreen(identifier: "vault.screen.review", expectedText: "Review migration")
      tap(identifier: "vault.request.cancel")
      waitForLockedHome()
    }
  }

  private func runIOSIntakeFault(caseName: String) {
    XCTAssertEqual(iosIntakeFaultCase, caseName)
    restoreFixture()

    tap(identifier: "vault.action.scan_request")
    allowCameraIfPrompted()
    if caseName == "wrong-account" || caseName == "valid-review-cancel" {
      authenticate("Allow")
    }

    if caseName == "valid-review-cancel" {
      waitForScreen(identifier: "vault.screen.review", expectedText: "Review payment")
      tap(identifier: "vault.request.cancel")
      waitForLockedHome()
      tap(identifier: "vault.action.scan_request")
    } else {
      wait("Couldn't verify this request")
      tap(identifier: "vault.action.retry")
    }

    waitForScreen(identifier: "vault.screen.request_scan", expectedText: "Receiving request… 20% estimated")
    tap(identifier: "vault.request.cancel")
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

    restoreFixture()

    tap(identifier: "vault.action.scan_request")
    allowCameraIfPrompted()
    waitForScreen(
      identifier: "vault.screen.review",
      expectedText: shielding ? "Review shielding" : "Review payment"
    )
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
      reveal(spokenAddress(recipient))
      reveal("Change retained, \(retained)")
    }
    reveal("Total leaving Account 0\n\(debit)")
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
    reveal(identifier: "vault.review.approve")
    let slide = element(identifier: "vault.review.approve")
    XCTAssertTrue(slide.label.contains(currentSharedSigningAction()))
    XCTAssertTrue(slide.isEnabled && waitForStableAction(identifier: "vault.review.approve"))
    slide.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
      .press(forDuration: 0.15, thenDragTo:
        slide.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)))
    authenticate("Allow")
    waitForScreen(identifier: "vault.screen.response", expectedText: "Signed")
    waitForQrFrame(identifierPrefix: "vault.qr.response.frame.")
    let responseCapture = XCTAttachment(screenshot: app.screenshot())
    responseCapture.name = "shared-route-\(fixture)-response.png"
    responseCapture.lifetime = .keepAlways
    add(responseCapture)
    finishResponseToHome()
    waitForLockedHome()
    XCTAssertFalse(element("Signed").exists)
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
    let namespace = try XCTUnwrap(environment["VAULT_CANONICAL_PAIRED_NAMESPACE"])
    let prefix = "com.keplr.vizor.vault.canonical-paired.\(namespace)."
    let scenario = try XCTUnwrap(environment["VAULT_CANONICAL_PAIRED_SCENARIO"])
    prepareCanonicalSigningRoundWallet()
    let root = try canonicalPairedRoot(namespace: namespace)

    tap(identifier: "vault.home.connect_wallet")
    tapAccountExportButton(credential: .pin("123456"))
    let pairingVisible = DarwinSignal(test: self, name: prefix + "pairing-visible-written")
    let pairingConsumed = DarwinSignal(test: self, name: prefix + "pairing-consumed")
    _ = try captureCanonicalPairedQr(
      root: root, namespace: namespace, label: "Account QR", phase: "account")
    DarwinSignal.post(prefix + "pairing-visible")
    wait(for: [pairingVisible.expectation], timeout: 10)
    wait(for: [pairingConsumed.expectation], timeout: 125)
    tap(identifier: "vault.account_export.hide")
    waitForLockedHome()

    tap(identifier: "vault.action.scan_request")
    allowCameraIfPrompted()
    if scenario == "sapling-external-refusal" {
      wait("Vault can't send Sapling funds to a Sapling address")
      reveal("Nothing was signed.")
      XCTAssertFalse(element(identifier: "vault.review.approve").exists)
      XCTAssertFalse(element(identifier: "vault.screen.response").exists)
      XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
      XCTAssertEqual(selectedPINPromptCount, 0)
      let png = app.screenshot().pngRepresentation
      try writeCurrentSharedExclusive(png, to: root.appendingPathComponent("refusal.png"))
      let refused = DarwinSignal(test: self, name: prefix + "refusal-written")
      DarwinSignal.post(prefix + "refusal-visible")
      wait(for: [refused.expectation], timeout: 10)
      return
    }

    let own = scenario == "sapling-own-ironwood"
    waitForScreen(identifier: "vault.screen.review",
                  expectedText: own ? "Move to Ironwood" : "Review payment")
    let request = try XCTUnwrap(JSONSerialization.jsonObject(
      with: Data(contentsOf: root.appendingPathComponent("request.json"))) as? [String: Any])
    let expected = try XCTUnwrap(request["expectedReview"] as? [String: Any])
    let destination = try XCTUnwrap(expected["destinationAddress"] as? String)
    let amount = try XCTUnwrap(expected["destinationZat"] as? Int64)
    let fee = try XCTUnwrap(expected["feeZat"] as? Int64)
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
    XCTAssertEqual(selectedPINPromptCount, 0)
    if !own {
      reveal(spokenAddress(destination))
      reveal(scenario == "sapling-p2pkh" ? "Transparent address" : "Shielded address")
    }
    reveal(identifier: "vault.review.transaction_details")
    tap(identifier: "vault.review.transaction_details")
    reveal(scenario == "sapling-p2pkh" ? "Transparent" : "Ironwood")
    if scenario != "ordinary-ironwood" { reveal("Sapling") }
    reveal(semanticAmount(amount))
    tap(identifier: "vault.action.back")
    if own {
      reveal("Tx fee")
      reveal(semanticAmount(fee))
    }
    slideToApprove(identifier: "vault.review.approve",
                   expectedLabel: "\(own ? "move" : "send") \(semanticAmount(amount))")
    enterSigningPIN(expectedPrompt: 1,
      headline: signingHeadline(totalLeaving: own ? fee : amount + fee, fee: fee))
    waitForScreen(identifier: "vault.screen.response", expectedText: "Show to Vizor Wallet")
    let responseConsumed = DarwinSignal(test: self, name: prefix + "response-consumed")
    _ = try captureCanonicalPairedQr(
      root: root, namespace: namespace, label: "Signed response QR", phase: "response")
    DarwinSignal.post(prefix + "response-visible")
    wait(for: [responseConsumed.expectation], timeout: 125)

    finishResponseToHome()
    waitForLockedHome()
    XCTAssertFalse(element("Show response again").exists)
    XCTAssertFalse(element(identifier: "vault.screen.response").exists)
    let completed = DarwinSignal(test: self, name: prefix + "complete-written")
    DarwinSignal.post(prefix + "complete")
    wait(for: [completed.expectation], timeout: 10)
  }

  private func runCurrentCorePairingRoundTrip() throws {
    let namespace = try XCTUnwrap(ProcessInfo.processInfo.environment["VAULT_CURRENT_SHARED_NAMESPACE"])
    let profile = try currentSharedProfile()
    let prefix = "com.keplr.vizor.vault.current-shared.\(namespace)."
    restoreFixture()

    tap(identifier: "vault.home.connect_wallet")
    tapAccountExportButton(credential: .pin("123456"))
    let pairingFrames = captureCurrentSharedQr(
      namespace: namespace,
      label: "Account QR",
      frameIdentifierPrefix: "vault.qr.account.frame.",
      suffix: "pairing"
    )
    captureCurrentShared(prefix: prefix, label: "pairing")
    tap(identifier: "vault.account_export.hide")
    waitForLockedHome()

    let oracle = try awaitCurrentSharedUIOracle(namespace: namespace)
    tap(identifier: "vault.action.scan_request")
    allowCameraIfPrompted()
    authenticate("Allow", timeout: 100)
    wait(profile == "immediate" ? "Review migration" : "Review payment")
    verifyCurrentSharedReview(oracle.expected)
    captureCurrentShared(prefix: prefix, label: "review")
    reveal(identifier: "vault.review.approve")
    let slide = element(identifier: "vault.review.approve")
    XCTAssertTrue(slide.label.contains(currentSharedSigningAction()))
    XCTAssertTrue(slide.isEnabled && waitForStableAction(identifier: "vault.review.approve"))
    slide.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
      .press(forDuration: 0.15, thenDragTo:
        slide.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)))
    authenticate("Allow")
    waitForScreen(identifier: "vault.screen.response", expectedText: "Signed")
    let responseFrames = captureCurrentSharedQr(
      namespace: namespace,
      label: "Signed response QR",
      frameIdentifierPrefix: "vault.qr.response.frame.",
      suffix: "response"
    )
    let consumed = DarwinSignal(test: self, name: prefix + "response-consumed")
    captureCurrentShared(prefix: prefix, label: "response")
    wait(for: [consumed.expectation], timeout: 118)
    finishResponseToHome()
    waitForLockedHome()
    captureCurrentShared(prefix: prefix, label: "complete")
    try recordPublicDesignReceipt([
      "schema": "vault.ios-current-shared-pairing-ui.v1", "syntheticOnly": true,
      "namespace": namespace,
      "runId": app.launchEnvironment["VAULT_CURRENT_SHARED_RUN_ID"]!,
      "profile": profile, "pairingQrFrames": pairingFrames,
      "responseQrFrames": responseFrames, "terminalRoute": "locked-home",
      "requestSha256": oracle.requestSha256, "handoffSha256": oracle.handoffSha256,
    ], name: "vault-ios-current-shared-pairing-ui.json")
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
      "schema": "vault.current-shared-ui-runner.v1", "syntheticOnly": true,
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
          handoff["schema"] as? String == "vault.current-shared-app-handoff.v1",
          handoff["syntheticOnly"] as? Bool == true,
          handoff["namespace"] as? String == namespace,
          handoff["runId"] as? String == app.launchEnvironment["VAULT_CURRENT_SHARED_RUN_ID"],
          let markerData = try? readCurrentSharedBounded(
            handoff: root.appendingPathComponent("runner-launch.json"), maximum: 4096),
          let marker = try? JSONSerialization.jsonObject(with: markerData) as? [String: Any],
          Set(marker.keys) == Set(["schema", "syntheticOnly", "namespace", "runId", "network", "profile",
                                  "pocCommit", "pocTree", "companionCommit", "companionTree"]),
          marker["schema"] as? String == "vault.current-shared-ui-runner.v1",
          marker["syntheticOnly"] as? Bool == true,
          marker["namespace"] as? String == namespace,
          marker["runId"] as? String == app.launchEnvironment["VAULT_CURRENT_SHARED_RUN_ID"],
          marker["profile"] as? String == app.launchEnvironment["VAULT_CURRENT_SHARED_PROFILE"],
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
          ready["schema"] as? String == "vault.current-shared-request-ready.v1",
          ready["namespace"] as? String == namespace,
          ready["runId"] as? String == app.launchEnvironment["VAULT_CURRENT_SHARED_RUN_ID"],
          ready["handoffSha256"] as? String == currentSharedSha256(handoffData)
    else { throw NSError(domain: "CurrentSharedPairingUIOracle", code: 1) }
    let decoded = try JSONDecoder().decode(CurrentSharedExpectedReview.self, from: expectedData)
    guard decoded.schema == "vault.current-core-expected-review.v1",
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
      .appendingPathComponent("vault-current-shared-ui", isDirectory: true)
      .appendingPathComponent(namespace, isDirectory: true)
  }

  private func currentSharedSourceEnvironment() throws -> [String: String] {
    let names = [
      "pocCommit": "VAULT_CURRENT_SHARED_POC_COMMIT",
      "pocTree": "VAULT_CURRENT_SHARED_POC_TREE",
      "companionCommit": "VAULT_CURRENT_SHARED_COMPANION_COMMIT",
      "companionTree": "VAULT_CURRENT_SHARED_COMPANION_TREE",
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
    let value = ProcessInfo.processInfo.environment["VAULT_CURRENT_SHARED_PROFILE"]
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
    XCTAssertEqual(expected.caseName, app.launchEnvironment["VAULT_CURRENT_SHARED_PROFILE"])
    XCTAssertEqual(display.accountIndex, 0)
    XCTAssertEqual(display.accountName, "Account 0")
    if expected.caseName == "ordinary-four-change" {
      XCTAssertTrue(isExactCurrentSharedFourChange(expected))
    }
    if ["self", "immediate"].contains(expected.caseName) {
      let outputs = display.payments + display.ownedOutputs
      XCTAssertFalse(outputs.isEmpty)
      XCTAssertTrue(outputs.allSatisfy {
        ["owned_external_payment", "owned_internal"].contains($0.role)
      })
      revealCurrentSharedReview("Stays in\n\(display.accountName)")
      verifyCurrentSharedReviewField(label: "Tx fee", value: corpusZec(display.feeZat))
      verifyCurrentSharedReviewField(label: "Total leaving", value: corpusZec(display.externalDebitZat))
      tap(identifier: "vault.review.transaction_details")
      for output in outputs where output.amountZat > 0 {
        reveal(spokenAddress(output.address))
        XCTAssertTrue(app.descendants(matching: .any).matching(
          NSPredicate(format: "label CONTAINS %@", spokenAddress(output.address)))
          .firstMatch.isHittable, "Owned address must be visible after one Details tap")
      }
      reveal("Signing with")
      reveal(display.accountName)
      reveal(expected.network == "testnet" ? "Zcash testnet" : "Zcash mainnet")
      reveal("Back to review")
      element("Back to review").tap()
      revealCurrentSharedReview("Stays in")
      return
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
      let fullAddressIdentifier = "vault.review.output.\(display.payments.count).address"
      reveal(identifier: fullAddressIdentifier)
      let fullAddress = element(identifier: fullAddressIdentifier)
      XCTAssertTrue(fullAddress.label.contains("Full address"))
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
          outputIndex: display.payments.count + index,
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
    revealCurrentSharedReview("Signing with\n\(display.accountName)")
    revealCurrentSharedReview("Network\nZcash \(expected.network)")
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
        .matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", label, label + "\n"))
        .allElementsBoundByIndex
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

  private func canonicalPairedRoot(namespace: String) throws -> URL {
    // Xcode may reinstall the E2E app while preparing XCTest. A fresh
    // namespace and runId identify the directory the app actually created.
    let environment = ProcessInfo.processInfo.environment
    let parent = URL(fileURLWithPath: try XCTUnwrap(
      environment["VAULT_CANONICAL_PAIRED_CONTAINER_PARENT"]), isDirectory: true)
    let runId = try XCTUnwrap(environment["VAULT_CANONICAL_PAIRED_RUN_ID"])
    let containers = try FileManager.default.contentsOfDirectory(
      at: parent, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    let candidates = containers.compactMap { container -> URL? in
      guard let properties = try? container.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
            properties.isDirectory == true, properties.isSymbolicLink == false else { return nil }
      let root = container.appendingPathComponent("Documents/vault-canonical-paired/\(namespace)")
      guard let data = try? Data(contentsOf: root.appendingPathComponent("run-binding.json")),
            let binding = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            binding["schema"] as? String == "vault.canonical-paired-ios-run-binding.v2",
            binding["namespace"] as? String == namespace,
            binding["runId"] as? String == runId else { return nil }
      return root
    }
    XCTAssertEqual(candidates.count, 1, "Expected a single app-owned paired run directory")
    return try XCTUnwrap(candidates.first)
  }

  private func captureCanonicalPairedQr(
    root: URL, namespace: String, label: String, phase: String
  ) throws -> Int {
    guard ["account", "response"].contains(phase) else {
      throw NSError(domain: "CanonicalPairedCapturePhase", code: 1)
    }
    let phaseRoot = root.appendingPathComponent("captures", isDirectory: true)
      .appendingPathComponent(phase, isDirectory: true)
    try FileManager.default.createDirectory(
      at: phaseRoot, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    let frameIdentifierPrefix = phase == "account"
      ? "vault.qr.account.frame."
      : "vault.qr.response.frame."
    waitForQrFrame(identifierPrefix: frameIdentifierPrefix)
    func position() -> (Int, Int)? {
      let pattern = "^" + NSRegularExpression.escapedPattern(for: label)
        + #" frame ([1-9][0-9]?) of ([1-9][0-9]?)\. Scan with Vizor Wallet\.$"#
      let expression = try! NSRegularExpression(pattern: pattern)
      let text = qrFrame(identifierPrefix: frameIdentifierPrefix).label
      guard let match = expression.firstMatch(
        in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
        let first = Range(match.range(at: 1), in: text),
        let second = Range(match.range(at: 2), in: text) else { return nil }
      return (Int(text[first])!, Int(text[second])!)
    }
    guard let initial = position(), (1...(phase == "account" ? 12 : IOSSigningRoundLimits.maximumFrames)).contains(initial.1) else {
      throw NSError(domain: "CanonicalPairedCaptureFrames", code: 1)
    }
    let count = initial.1
    if count > 1 {
      XCTAssertTrue(waitForStableAction(identifier: "vault.qr.pause"))
      tapQrPlaybackButton(identifier: "vault.qr.pause")
      XCTAssertTrue(waitForStableAction(identifier: "vault.qr.play"))
      XCTAssertEqual(app.buttons["vault.qr.play"].label, "Play QR")
      rewindQrToFirstFrame(count: count, position: position)
    }
    var captured: [[String: Any]] = []
    for index in 1...count {
      waitForQrFrame(identifierPrefix: frameIdentifierPrefix)
      XCTAssertEqual(
        qrFrame(identifierPrefix: frameIdentifierPrefix).label,
        "\(label) frame \(index) of \(count). Scan with Vizor Wallet."
      )
      XCTAssertEqual(position()?.0, index)
      XCTAssertEqual(position()?.1, count)
      let screenshot = app.screenshot(), png = screenshot.pngRepresentation
      XCTAssertEqual(position()?.0, index)
      XCTAssertEqual(position()?.1, count)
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
      if index < count { tapQrPlaybackButton(identifier: "vault.qr.next_frame") }
    }
    let receipt: [String: Any] = [
      "schema": "vault.canonical-paired-ios-capture.v1", "syntheticOnly": true,
      "namespace": namespace, "phase": phase, "frameCount": count, "frames": captured,
    ]
    let data = try JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys])
    try writeCurrentSharedExclusive(
      data, to: root.appendingPathComponent("\(phase)-capture.json"))
    return count
  }

  private func captureCurrentSharedQr(
    namespace: String,
    label: String,
    frameIdentifierPrefix: String,
    suffix: String
  ) -> Int {
    waitForQrFrame(identifierPrefix: frameIdentifierPrefix)
    func position() -> (Int, Int)? {
      let pattern = "^" + NSRegularExpression.escapedPattern(for: label)
        + #" frame ([1-9][0-9]?) of ([1-9][0-9]?)\. Scan with Vizor Wallet\.$"#
      let expression = try! NSRegularExpression(pattern: pattern)
      let text = qrFrame(identifierPrefix: frameIdentifierPrefix).label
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
      XCTAssertTrue(waitForStableAction(identifier: "vault.qr.pause"))
      tapQrPlaybackButton(identifier: "vault.qr.pause")
      waitForQrPlaybackButton(identifier: "vault.qr.play")
      XCTAssertEqual(app.buttons["vault.qr.play"].label, "Play QR")
      rewindQrToFirstFrame(count: count, position: position)
    }
    var captured: [[String: Any]] = []
    for index in 1...count {
      waitForQrFrame(identifierPrefix: frameIdentifierPrefix)
      XCTAssertEqual(
        qrFrame(identifierPrefix: frameIdentifierPrefix).label,
        "\(label) frame \(index) of \(count). Scan with Vizor Wallet."
      )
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
      if index < count { tapQrPlaybackButton(identifier: "vault.qr.next_frame") }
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
      "schema": "vault.current-shared-ui-capture.v1", "syntheticOnly": true,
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
      "schema": "vault.current-shared-ui-capture-ready.v1", "syntheticOnly": true,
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
        app.launchArguments = ["--vault-app-e2e", "--vault-native-producer-profile", profile]
        launchOnFixtureNetwork()
      }
      var actions: [[String: Any]] = []
      func observed(_ label: String) {
        actions.append(["sequence": actions.count + 1, "kind": "ui", "label": label])
      }
      restoreFixture()
      observed("restored-public-vault")

      // The native ACCOUNT scope belongs to this actual reveal flow.
      tap(identifier: "vault.home.connect_wallet")
      observed("account-consent")
      tapAccountExportButton(credential: .pin("123456"))
      observed("account-viewing-ready")
      let accountFrames = captureNativeProducerQr(
        profile: profile,
        label: "Account QR",
        frameIdentifierPrefix: "vault.qr.account.frame.",
        suffix: "account"
      )
      observed("account-qr-visible")
      captureNativeProducer(profile, "account")
      tap(identifier: "vault.account_export.hide")
      waitForLockedHome()
      observed("account-hidden-home")

      tap(identifier: "vault.action.scan_request")
      observed("request-scanned")
      allowCameraIfPrompted()
      wait(Self.nativeCorpusDescriptor?.schema == "vault.ios-native-immediate-ui.v1"
        ? "Review migration" : "Review payment")
      verifyNativeProducerReview(profile)
      observed("review-visible-without-key-access")
      captureNativeProducer(profile, "review")
      reveal(identifier: "vault.review.approve")
      let slide = element(identifier: "vault.review.approve")
      XCTAssertTrue(slide.label.contains(currentSharedSigningAction()))
      XCTAssertTrue(slide.isEnabled && waitForStableAction(identifier: "vault.review.approve"))
      slide.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
        .press(forDuration: 0.15, thenDragTo:
          slide.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)))
      observed("slide-approved")
      authenticate("Allow")
      observed("finish-authenticated")
      waitForScreen(identifier: "vault.screen.response", expectedText: "Signed")
      if Self.nativeCorpusDescriptor?.schema == "vault.ios-native-immediate-ui.v1",
         let expected = Self.nativeCorpusDescriptor?.cases.first(where: { $0.profile == profile }) {
        verifyNativeImmediateResponse(expected)
      }
      let responseFrames = captureNativeProducerQr(
        profile: profile,
        label: "Signed response QR",
        frameIdentifierPrefix: "vault.qr.response.frame.",
        suffix: "signed-response"
      )
      observed("response-visible")
      captureNativeProducer(profile, "response")
      finishResponseToHome()
      waitForLockedHome()
      XCTAssertFalse(element("Signed").exists)
      observed("response-hidden-home")
      captureNativeProducer(profile, "complete")
      observed("native-cleanup-captured")
      try recordPublicDesignReceipt([
        "schema": "vault.ios-native-producer-ui.v1", "syntheticOnly": true,
        "runId": app.launchEnvironment["VAULT_NATIVE_PRODUCER_RUN_ID"]!,
        "runtimeNonce": app.launchEnvironment["VAULT_NATIVE_PRODUCER_RUNTIME_NONCE"]!,
        "profile": profile, "actions": actions, "accountQrFrames": accountFrames,
        "responseQrFrames": responseFrames, "terminalRoute": "locked-home",
      ], name: "vault-ios-native-producer-ui-\(profile).json")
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
    let ready = documents.appendingPathComponent("vault-native-producer-\(runId)-ready.json")
    let ack = documents.appendingPathComponent("vault-native-producer-\(runId)-ack.json")
    guard (try? manager.attributesOfItem(atPath: ready.path)) == nil,
          (try? manager.attributesOfItem(atPath: ack.path)) == nil else { throw invalid(2) }
    let data = try JSONSerialization.data(withJSONObject: [
      "schema": "vault.ios-native-producer-ready.v1", "runId": runId,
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
              value == ["schema": "vault.ios-native-producer-ack.v1", "runId": runId] else { throw invalid(4) }
        return
      }
      RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    throw NSError(domain: "NativeProducerPrelaunch", code: 5,
      userInfo: [NSLocalizedDescriptionKey: "Host did not verify deployed artifacts before app launch"])
  }

  private func captureNativeProducer(_ profile: String, _ label: String) {
    let prefix = "com.keplr.vizor.vault.native-producer-e2e.\(profile)."
    let written = DarwinSignal(test: self, name: prefix + label + "-written")
    DarwinSignal.post(prefix + "capture-" + label)
    wait(for: [written.expectation], timeout: 10)
  }

  private func captureNativeProducerQr(
    profile: String,
    label: String,
    frameIdentifierPrefix: String,
    suffix: String
  ) -> Int {
    waitForQrFrame(identifierPrefix: frameIdentifierPrefix)
    func position() -> (Int, Int)? {
      let expression = try! NSRegularExpression(pattern:
        "^" + NSRegularExpression.escapedPattern(for: label) +
        #" frame ([1-9][0-9]{0,2}) of ([1-9][0-9]{0,2})\. Scan with Vizor Wallet\.$"#)
      let text = qrFrame(identifierPrefix: frameIdentifierPrefix).label
      guard let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
            let first = Range(match.range(at: 1), in: text),
            let second = Range(match.range(at: 2), in: text) else { return nil }
      return (Int(text[first])!, Int(text[second])!)
    }
    guard let initial = position(),
          (profile == "pq16" ? initial.1 == 142 : (1...12).contains(initial.1)) else {
      XCTFail("Missing bounded native-producer QR frame position")
      return 0
    }
    let count = initial.1
    if count > 1 {
      if profile == "pq16" {
        let help = element("Scan not working?")
        XCTAssertTrue((help.exists || help.waitForExistence(timeout: 5)) && help.isHittable)
        help.tap()
        XCTAssertEqual(position()?.1, count)
      }
      XCTAssertTrue(
        waitForStableAction(identifier: "vault.qr.pause"),
        "Pause QR did not settle before capture"
      )
      tapQrPlaybackButton(identifier: "vault.qr.pause")
      waitForQrPlaybackButton(identifier: "vault.qr.play")
      XCTAssertEqual(app.buttons["vault.qr.play"].label, "Play QR")
      rewindQrToFirstFrame(count: count, position: position)
    }
    for index in 1...count {
      let frame = waitForQrFrame(identifierPrefix: frameIdentifierPrefix)
      XCTAssertEqual(
        frame.label,
        "\(label) frame \(index) of \(count). Scan with Vizor Wallet."
      )
      recordDesignScreen(String(format: "native-producer-%@-%@-frame-%03d.png", profile, suffix, index))
      if index < count { tapQrPlaybackButton(identifier: "vault.qr.next_frame") }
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

  private func corpusZec(_ zats: Int64) -> String {
    precondition(zats >= 0)
    var fraction = String(format: "%08lld", zats % 100_000_000)
    while fraction.last == "0" { fraction.removeLast() }
    return "\(zats / 100_000_000)" + (fraction.isEmpty ? "" : ".\(fraction)") + " ZEC"
  }

  private func verifyNativeCorpusReview(_ expected: NativeCorpusCase) {
    let review = expected.review
    let payments = review.outputs.filter { $0.role != "owned_internal" }
    let retained = review.outputs.filter { $0.role == "owned_internal" }
    XCTAssertEqual(payments.reduce(Int64(0)) { $0 + $1.amountZat }, review.externalPaymentZat)
    XCTAssertEqual(payments.filter { $0.role == "external_payment" }.reduce(review.feeZat) { $0 + $1.amountZat }, review.externalDebitZat)
    verifyNativeCorpusSource(review)
    for (index, output) in payments.enumerated() {
      let role = payments.count == 1 ? "To recipient" : "Recipient \(index + 1) of \(payments.count)"
      reveal("\(role), \(corpusZec(output.amountZat))")
      reveal("Recipient pool, \(output.pool.capitalized)")
      reveal(spokenAddress(output.address))
      if output.role == "owned_external_payment" { reveal("This address belongs to \(nativeCorpusAccountLabel)") }
      XCTAssertEqual(output.memoKind, "empty")
      reveal("Memo, Empty memo")
    }
    verifyNativeCorpusGlobalFact("Network fee, \(corpusZec(review.feeZat))")
    if retained.isEmpty { reveal("Back to you\n0 ZEC") }
    verifyNativeCorpusGlobalFact("Total leaving \(nativeCorpusAccountLabel)\n\(corpusZec(review.externalDebitZat))")
    verifyNativeCorpusGlobalFact("Signing with\n\(nativeCorpusAccountLabel)")
    verifyNativeCorpusGlobalFact("Network\nZcash \(expected.network)")
    XCTAssertFalse(element("Expires at block\n\(review.expiryHeight)").exists)
    guard let details = nativeCorpusSupportControl() else { return }
    details.tap()
    for output in retained {
      reveal("Back to you, \(corpusZec(output.amountZat))")
      reveal("Change pool, \(output.pool.capitalized)")
      reveal(spokenAddress(output.address))
    }
    for output in review.outputs {
      XCTAssertEqual(output.memoKind, "empty")
      XCTAssertEqual(output.memoHex.count, 1024)
      reveal("Raw memo bytes, \(output.memoHex)")
    }
    reveal("Expires at block\n\(review.expiryHeight)")
    tap(identifier: "vault.action.close")
    XCTAssertFalse(element("Expires at block\n\(review.expiryHeight)").exists)
    _ = revealNativeProducerOutputForCapture(nativeCorpusSourceLabel(review))
    recordDesignScreen("native-producer-\(expected.profile)-review.png")
  }

  private var passphraseWalletName: String?

  private var nativeCorpusAccountLabel: String {
    passphraseWalletName ?? "Account 0"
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
    return "From \(nativeCorpusAccountLabel), spending from \(corpusZec(selectedInput)), input pool \(pools)"
  }

  private func verifyNativeCorpusSource(_ review: NativeCorpusReview) {
    verifyNativeCorpusGlobalFact(nativeCorpusSourceLabel(review))
  }

  private func nativeCorpusSupportControl() -> XCUIElement? {
    let label = "Transaction details"
    reveal(identifier: "vault.review.transaction_details")
    let control = element(identifier: "vault.review.transaction_details")
    XCTAssertEqual(control.label, label)
    let scroll = app.scrollViews.firstMatch
    XCTAssertTrue(scroll.exists)
    // The collapsed disclosure ends the scroll content and cannot be moved
    // into the upper capture band. Require a stable usable target in view.
    for _ in 0..<8 {
      let viewport = scroll.frame
      let frame = control.frame
      if control.isHittable && frame.height >= 44 && viewport.contains(frame) {
        guard waitForStableAction(identifier: "vault.review.transaction_details") else {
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
      .matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", label, label + "\n"))
    XCTAssertEqual(query.count, 1, "Expected one native corpus fact with leading lines: \(label)")
    XCTAssertTrue(query.firstMatch.isHittable, "Native corpus fact is not visible: \(label)")
    return query.firstMatch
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
    reveal("Details")
    XCTAssertTrue(element("Details").isHittable)
    tap(identifier: "vault.review.details")
    reveal("Fees")
    tap(identifier: "vault.action.close")

    let viewport = app.frame
    for _ in 0..<16 {
      let qr = qrFrame(identifierPrefix: "vault.qr.response.frame.")
      let frame = qr.frame
      if qr.exists && !frame.isEmpty && frame.minY >= viewport.minY && frame.maxY <= viewport.maxY { return }
      app.swipeDown(velocity: .slow)
    }
    XCTFail("Immediate signed-response QR did not return fully into the capture viewport")
  }

  private func verifyNativeProducerInternalOutput(
    outputIndex: Int,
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
      let expand = element(identifier: "vault.review.output.\(outputIndex).address")
      let expandFrame = expand.frame
      guard expand.exists, expand.isHittable,
            !expandFrame.isEmpty, expandFrame.minY >= titleFrame.maxY else {
        if title.frame != titleFrame {
          observations.append("attempt=\(attempt) heading moved while locating its button")
          continue
        }
        XCTFail("Missing identified Full address control under native-producer internal output")
        return
      }
      XCTAssertTrue(expand.label.contains("Full address"))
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
    restoreFixture()
    recordDesignScreen("basic-home.png")
    tap(identifier: "vault.settings.entry")
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
    recordDesignScreen("basic-settings.png")
    tap(identifier: "vault.settings.protection")
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
    recordDesignScreen("basic-protection-details.png")
    tap(identifier: "vault.action.close")
    waitForScreen(identifier: "vault.screen.settings", expectedText: "Settings")
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
    recordDesignScreen("basic-settings-after-back.png")
    tap(identifier: "vault.action.back")
    waitForLockedHome()
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
    recordDesignScreen("basic-home-after-back.png")
  }

  private func changeJourney(password: Bool) {
    let initial = ["alpha", "pass", "1"].joined(separator: "-")
    let replacement = ["beta", "pass", "2"].joined(separator: "-")
    let newDigits = (1...6).reversed().map(String.init).joined()
    if password {
      restoreFixture(deferFixtureNetworkSelection: true, setupPassword: initial, useSystemKeyboardKeys: true)
    } else { journeyHome() }
    openSettings()
    tap(identifier: "vault.settings.unlock_method")
    tap(identifier: "vault.settings.change_passcode")
    let changed = journeySignal("changed")
    if password {
      wait("Enter your current password")
      enterVaultPassword(initial)
      wait("Set a password")
      element(identifier: "vault.credential.password.primary").tap()
      tapPublicFixtureKeyboardText(replacement)
      element(identifier: "vault.credential.password.confirmation").tap()
      tapPublicFixtureKeyboardText(replacement + "\n")
    } else {
      enterSelectedWalletPIN(expectedPrompt: nil, title: "Enter your current PIN")
      wait("Set a PIN")
      enterFlowMotionPIN(newDigits)
      wait("Confirm PIN")
      enterFlowMotionPIN(newDigits)
    }
    wait(for: [changed.expectation], timeout: 15)
    wait(identifier: "vault.settings.change_passcode", requireEnabled: true)
    app.terminate()
    app.launchArguments.removeAll { $0 == "--wallet-fresh" || $0 == "--vault-presentation-fresh" }
    app.launchArguments.append(password ? "--vault-presentation-resume" : "--wallet-reopen")
    app.launch()
    waitForStandalonePIN()
    if password {
      switchCredentialMethod()
      enterVaultPassword(initial)
      wait("That password didn’t open a vault.")
      XCTAssertFalse(element(identifier: "vault.screen.home").exists)
      enterVaultPassword(replacement)
    } else {
      enterFlowMotionPIN((1...6).map(String.init).joined())
      wait("That PIN didn’t open a vault.")
      XCTAssertFalse(element(identifier: "vault.screen.home").exists)
      enterFlowMotionPIN(newDigits)
    }
    waitForLockedHome(selectFixtureNetwork: false)
  }

  func testWalletJourneyPasscodeChange() { changeJourney(password: false) }
  func testWalletJourneyPasswordChange() { changeJourney(password: true) }
  func testWalletJourneyDurableLock() { changeJourney(password: false) }

  private func decodeVisibleQR(_ element: XCUIElement) throws -> CIQRCodeFeature {
    let image = try XCTUnwrap(CIImage(image: element.screenshot().image))
    let detector = try XCTUnwrap(CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
      options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
    let features = detector.features(in: image).compactMap { $0 as? CIQRCodeFeature }
    XCTAssertEqual(features.count, 1)
    return try XCTUnwrap(features.first)
  }

  private func journeyNetworkSwitch(_ expected: String) throws -> XCUIElement {
    let id = "vault.settings.testnet"
    wait(identifier: "vault.screen.settings")
    reveal(identifier: id)
    // A tap during scroll deceleration only stops the Settings list.
    var previous: CGRect?
    var settled: XCUIElement?
    let ready = expectation(for: NSPredicate { _, _ in
      guard let control = self.identifiedSettingsSwitch(identifier: id),
            control.value as? String == expected else { previous = nil; return false }
      let frame = control.frame
      defer { previous = frame }
      guard frame == previous else { return false }
      settled = control
      return true
    }, evaluatedWith: app)
    wait(for: [ready], timeout: 15)
    return try XCTUnwrap(settled)
  }

  private func toggleJourneyNetwork(from expected: String = "0") throws {
    let control = try journeyNetworkSwitch(expected)
    control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
  }

  func testWalletJourneyProtectedRevealSwitch() throws {
    journeyHome()
    tap(identifier: "vault.home.connect_wallet")
    tap(identifier: "vault.account_export.shielded_only")
    tap(identifier: "vault.account_export.approve")
    wait("Enter your PIN")
    waitForCredentialExit()
    XCTAssertFalse(element(identifier: "vault.screen.account_qr").exists)
    exitCredential()
    wait(identifier: "vault.screen.account_export")
    XCTAssertFalse(element(identifier: "vault.screen.account_qr").exists)
    let account = journeySignal("reveal-acked")
    tapAccountExportButton(credential: .pin((1...6).map(String.init).joined()))
    tap(identifier: "vault.account_export.hide")
    waitForLockedHome(selectFixtureNetwork: false)
    wait(for: [account.expectation], timeout: 10)
    openSettings()
    let id = "vault.settings.testnet"
    func assertNetwork(_ expected: String) {
      wait(identifier: "vault.screen.settings")
      reveal(identifier: id)
      let settled = expectation(for: NSPredicate { _, _ in
        self.identifiedSettingsSwitch(identifier: id)?.value as? String == expected
      }, evaluatedWith: app)
      wait(for: [settled], timeout: 10)
    }
    assertNetwork("0")
    try toggleJourneyNetwork()
    wait("Enter your PIN")
    exitCredential()
    assertNetwork("0")
    tap(identifier: "vault.action.back")
    waitForLockedHome(selectFixtureNetwork: false)
    openSettings()
    assertNetwork("0")
    let network = journeySignal("switch-acked")
    try toggleJourneyNetwork()
    enterSelectedWalletPIN(expectedPrompt: nil)
    wait(for: [network.expectation], timeout: 10)
    assertNetwork("1")
    try toggleJourneyNetwork(from: "1")
    assertNetwork("0")
    XCTAssertFalse(element(identifier: "vault.screen.credential").exists)
  }

  private func addJourneyVault(_ offset: Int) -> String {
    let digits = (1...6).map { String(($0 + offset) % 10) }.joined()
    openSettings()
    reveal(identifier: "vault.settings.add_wallet")
    openAdditionWelcome()
    restoreFlowMotionWallet(pin: digits, selectTestnet: false, additionalVault: true)
    return digits
  }

  func testWalletJourneyCapacity() {
    journeyHome()
    for offset in 1...4 { _ = addJourneyVault(offset) }
    openSettings()
    reveal(identifier: "vault.settings.add_wallet")
    let row = element(identifier: "vault.settings.add_wallet")
    XCTAssertTrue(row.label.contains("5 of 5"))
    journeyReadback("full")
    row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    XCTAssertTrue(element(identifier: "vault.screen.settings").exists)
    XCTAssertFalse(element(identifier: "vault.setup.how_continue").exists)
  }

  func testWalletJourneyMultiWallet() {
    journeyHome()
    // Both slots restore the same public words, so compare slot number and count.
    let digits = addJourneyVault(1)
    journeyReadback("second")
    lockFlowMotionWallet()
    journeyHome()
    journeyReadback("first")
    lockFlowMotionWallet()
    unlockPublicFixtureWithPIN(digits)
    waitForLockedHome(selectFixtureNetwork: false)
    journeyReadback("second")
    openSettings()
    openRemoval()
    slideToApprove(identifier: "vault.retirement.approve")
    wait("Enter this vault’s PIN")
    enterFlowMotionPIN(digits)
    wait("Vault removed")
    app.terminate()
    app.launchArguments.removeAll { $0 == "--wallet-fresh" }
    app.launchArguments.append("--wallet-reopen")
    app.launch()
    journeyHome()
    journeyReadback("survivor")
    openSettings()
    reveal(identifier: "vault.settings.add_wallet")
    XCTAssertTrue(element(identifier: "vault.settings.add_wallet").label.contains("1 of 5"))
  }

  func testWalletJourneyPhraseAndPQ() throws {
    journeyHome()
    openSettings()
    journeyToggle(true)
    journeyPolicy(true)
    // Exercise the persisted policy on a newly unlocked selection. Consume
    // the unlock factor before observing the separate disclosure challenge.
    tap(identifier: "vault.settings.lock_wallet")
    let unlock = journeySignal("factor")
    journeyHome()
    wait(for: [unlock.expectation], timeout: 10)
    openSettings()
    journeyReadback("double")
    reveal(identifier: "vault.phrase.entry")
    XCTAssertTrue(waitForStableAction(identifier: "vault.phrase.entry"))
    let factor = journeySignal("factor")
    let authorized = journeySignal("phrase-authorized")
    let published = journeySignal("phrase-published")
    tap(identifier: "vault.phrase.entry")
    enterSelectedWalletPIN(expectedPrompt: nil)
    // Darwin observers are unretained. Keep all registered until the
    // credential and private-display callbacks have arrived in order.
    withExtendedLifetime((factor, authorized, published)) {
      wait(for: [factor.expectation, authorized.expectation, published.expectation],
           timeout: 30, enforceOrder: true)
    }
    wait(identifier: "vault.wordDisplay.position.1")
    wait(identifier: "vault.wordDisplay.done", requireEnabled: true)
    assertJourneyWordDisplay()
    tap(identifier: "vault.wordDisplay.done")
    wait(identifier: "vault.screen.settings")
    journeyToggle(false)
    journeyReadback("disabled")
  }

  func testWalletJourneyPQ() throws { try verifyPQ(testnet: false) }
  func testWalletJourneyPQTestnet() throws { try verifyPQ(testnet: true) }

  private func verifyPQ(testnet: Bool) throws {
    journeyHome()
    if testnet {
      openSettings()
      XCTAssertEqual(try journeyNetworkSwitch("0").value as? String, "0")
      let network = journeySignal("switch-acked")
      try toggleJourneyNetwork()
      enterSelectedWalletPIN(expectedPrompt: nil)
      wait(for: [network.expectation], timeout: 10)
      wait(identifier: "vault.screen.settings")
      XCTAssertEqual(try journeyNetworkSwitch("1").value as? String, "1")
      tap(identifier: "vault.action.back")
    }
    tap(identifier: "vault.home.show_my_address")
    tap(identifier: "vault.receive.address.kind.quantum_safe")
    wait(identifier: "vault.receive_address.qr")
    XCTAssertFalse(element(identifier: "vault.screen.credential").exists)
    let decoded = try XCTUnwrap(decodeVisibleQR(element(identifier: "vault.receive_address.qr")).messageString)
    XCTAssertTrue(!decoded.isEmpty && element(identifier: "vault.receive_address.value").label.contains(decoded))
    try receiveAddressDockFrames().doneButton.tap()
    tap(identifier: "vault.home.connect_wallet")
    tap(identifier: "vault.account_export.quantum_safe")
    tap(identifier: "vault.account_export.approve")
    wait("Enter your PIN")
    XCTAssertFalse(element(identifier: "vault.screen.account_qr").exists)
    enterSelectedWalletPIN(expectedPrompt: nil)
    wait(identifier: "vault.screen.account_qr")
    let prefix = "vault.qr.account.frame."
    let frame = waitForQrFrame(identifierPrefix: prefix)
    let count = try XCTUnwrap(Int(frame.label.split(separator: " ")[5].dropLast()))
    XCTAssertTrue((1...12).contains(count))
    var frames = Set<Data>()
    let deadline = Date().addingTimeInterval(30)
    while frames.count < count && Date() < deadline {
      let qr = try decodeVisibleQR(waitForQrFrame(identifierPrefix: prefix))
      let descriptor = try XCTUnwrap(qr.symbolDescriptor)
      let payload = descriptor.errorCorrectedPayload
      let start = descriptor.symbolVersion <= 9 ? 1 : 2
      guard payload.count >= start + 5, payload[0] >> 4 == 4 else {
        return XCTFail("Expected QR byte mode")
      }
      // The version-dependent length field ends halfway through a codeword.
      let header = (start..<(start + 4)).map { (payload[$0] << 4) | (payload[$0 + 1] >> 4) }
      XCTAssertTrue(header == [8, 1, 16, 1])
      frames.insert(payload)
    }
    XCTAssertEqual(frames.count, count)
    tap(identifier: "vault.account_export.hide")
    waitForLockedHome(selectFixtureNetwork: false)
  }

  private func backgroundJourney(seconds: TimeInterval) {
    let cover = journeySignal("covered")
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
    wait(for: [cover.expectation], timeout: 10)
    if seconds > 0 { Thread.sleep(forTimeInterval: seconds) }
    app.activate()
  }

  // Resolve all public position labels from one accessibility snapshot. Do
  // not spend the finite display window polling 24 separate hierarchy trees.
  private func assertJourneyWordDisplay() {
    let prefix = "vault.wordDisplay.position."
    let positions = app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier BEGINSWITH %@", prefix))
    let ready = expectation(for: NSPredicate { _, _ in positions.count == 24 }, evaluatedWith: app)
    wait(for: [ready], timeout: 10)
    guard let root = try? app.snapshot() else { XCTFail("Word display unavailable"); return }
    var seen = Set<Int>()
    func visit(_ node: XCUIElementSnapshot) {
      if node.identifier.hasPrefix(prefix) {
        guard let index = Int(node.identifier.dropFirst(prefix.count)),
              (1...24).contains(index), node.identifier == prefix + String(index),
              seen.insert(index).inserted else { XCTFail("Invalid word position"); return }
        XCTAssertTrue(node.label == "Word \(index)")
        XCTAssertTrue(node.value == nil || node.value as? String == "")
        XCTAssertTrue(!node.frame.isEmpty && root.frame.intersects(node.frame))
      }
      XCTAssertFalse(node.identifier == "vault.native.recovery.screen")
      node.children.forEach(visit)
    }
    visit(root)
    XCTAssertEqual(seen.count, 24)
  }

  private func showJourneyPhrase() {
    tap(identifier: "vault.phrase.entry")
    enterSelectedWalletPIN(expectedPrompt: nil)
    wait(identifier: "vault.wordDisplay.done")
    assertJourneyWordDisplay()
  }

  private func simulateExposure(identifier: String) {
    let exposed = journeySignal("exposed")
    DarwinSignal.post("com.keplr.vizor.vault.coverage.screenshot")
    wait(for: [exposed.expectation], timeout: 10)
    let retired = app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier == %@", identifier)).firstMatch
    XCTAssertTrue(retired.waitForNonExistence(timeout: 10))
    XCTAssertFalse(element(identifier: "vault.wordDisplay.position.1").exists)
    XCTAssertFalse(element(identifier: "vault.quizDisplay.option.1").exists)
  }

  func testWalletJourneyPhraseExposure() {
    journeyHome()
    openSettings()
    showJourneyPhrase()
    simulateExposure(identifier: "vault.wordDisplay.done")
  }

  func testWalletJourneyQuizExposure() {
    launchRecoveryFromWelcome(entryIdentifier: "vault.setup.create", expectedAction: "Create Wallet")
    tap(identifier: "vault.setup.backup.reveal_words")
    wait(identifier: "vault.wordDisplay.continue")
    assertJourneyWordDisplay()
    XCTAssertTrue(waitForStableAction(identifier: "vault.wordDisplay.continue"))
    tap(identifier: "vault.wordDisplay.continue")
    XCTAssertTrue(element("Select word 1").waitForExistence(timeout: 15))
    wait(identifier: "vault.quizDisplay.setup")
    wait(identifier: "vault.quizDisplay.ready")
    wait(identifier: "vault.quizDisplay.option.1", requireEnabled: true)
    simulateExposure(identifier: "vault.quizDisplay.setup")
    XCTAssertFalse(element(identifier: "vault.setup.backup.save").exists)
  }

  func testWalletJourneyLifecycle() {
    journeyHome()
    openSettings()
    tap(identifier: "vault.settings.auto_lock")
    tap(identifier: "vault.settings.auto_lock.immediately")
    tap(identifier: "vault.action.back")
    backgroundJourney(seconds: 0)
    waitForStandalonePIN()
    journeyHome()
    openSettings()
    tap(identifier: "vault.settings.auto_lock")
    tap(identifier: "vault.settings.auto_lock.thirtySeconds")
    tap(identifier: "vault.action.back")
    showJourneyPhrase()
    backgroundJourney(seconds: 31)
    waitForStandalonePIN()
    XCTAssertFalse(element(identifier: "vault.wordDisplay.position.1").exists)
    journeyHome()
  }

  private func journeyHome() {
    unlockPublicFixtureWithPIN(String((1...6).map(String.init).joined()))
    waitForLockedHome(selectFixtureNetwork: false)
  }

  private func journeySignal(_ event: String) -> DarwinSignal {
    DarwinSignal(test: self, name: "com.keplr.vizor.vault.coverage." + event, oneShot: true)
  }

  private func journeyToggle(_ enabled: Bool) {
    tap(identifier: "vault.settings.unlock_method")
    tap(identifier: "vault.settings.biometrics")
    let changed = expectation(for: NSPredicate { _, _ in
      let row = self.element(identifier: "vault.settings.biometrics")
      return row.exists && row.isEnabled && (row.value as? String) == (enabled ? "1" : "0")
    }, evaluatedWith: app)
    wait(for: [changed], timeout: 15)
    tap(identifier: "vault.action.back")
    wait(identifier: "vault.screen.settings")
  }

  private func journeyPolicy(_ enabled: Bool, cancel: Bool = false, interrupt: Bool = false) {
    tap(identifier: "vault.settings.signing")
    tap(identifier: enabled ? "vault.settings.signing.biometrics" : "vault.settings.signing.credential")
    tap(identifier: "vault.settings.signing.save")
    let receipt = interrupt ? journeySignal("interrupted") : nil
    if cancel {
      waitForCredentialExit()
      exitCredential()
    } else {
      enterSelectedWalletPIN(expectedPrompt: nil)
    }
    if let receipt { wait(for: [receipt.expectation], timeout: 15) }
    wait(identifier: "vault.settings.signing.save")
    tap(identifier: "vault.action.back")
    wait(identifier: "vault.settings.signing")
    journeyReadback(enabled && !cancel ? "double" : "single")
  }

  private func journeyReadback(_ value: String) {
    let receipt = journeySignal("readback")
    DarwinSignal.post("com.keplr.vizor.vault.coverage." + value)
    wait(for: [receipt.expectation], timeout: 10)
  }

  func testWalletJourneyBiometricEnrollment() {
    journeyHome()
    openSettings()
    journeyToggle(true)
    tap(identifier: "vault.settings.lock_wallet")
    let receipt = journeySignal("factor")
    journeyHome()
    wait(for: [receipt.expectation], timeout: 10)
    openSettings()
    journeyPolicy(true)
    journeyPolicy(false)
    journeyToggle(false)
    journeyReadback("disabled")
  }

  func testWalletJourneyPolicyReadback() {
    journeyHome()
    openSettings()
    journeyToggle(true)
    journeyPolicy(true, cancel: true)
    journeyPolicy(true, interrupt: true)
    journeyToggle(false)
    journeyReadback("disabled")
  }

  func testWalletJourneyAccountAlias() throws {
    journeyHome()
    openSettings()
    tap(identifier: "vault.settings.name")
    let input = textField(identifier: "vault.settings.name.input")
    XCTAssertTrue(input.waitForExistence(timeout: 10))
    let count = try XCTUnwrap(input.value as? String).utf16.count
    input.tap()
    input.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
    input.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: count))
    input.typeText("Field signer")
    tap(identifier: "vault.settings.name.save")
    wait(identifier: "vault.screen.settings")
    XCTAssertTrue(element(identifier: "vault.settings.name").label.contains("Field signer"))
    let receipt = journeySignal("alias-ok")
    DarwinSignal.post("com.keplr.vizor.vault.coverage.alias")
    wait(for: [receipt.expectation], timeout: 15)
  }

  func testAccountRevealCancelBeforeCredentialKeepsQrHiddenUntilFreshApproval() throws {
    restoreFixture()
    tap(identifier: "vault.home.connect_wallet")
    waitForScreen(identifier: "vault.screen.account_export", expectedText: "Connect Vizor Wallet")
    tap(identifier: "vault.account_export.approve")
    wait("Enter your PIN")
    waitForCredentialExit()
    XCTAssertFalse(element(identifier: "vault.screen.account_qr").exists)
    exitCredential()
    waitForScreen(identifier: "vault.screen.account_export", expectedText: "Connect Vizor Wallet")
    XCTAssertFalse(element(identifier: "vault.screen.account_qr").exists)
    tapAccountExportButton(credential: .pin("123456"))
    tap(identifier: "vault.account_export.hide")
    waitForLockedHome()
    XCTAssertFalse(element(identifier: "vault.screen.account_qr").exists)
  }

  func testAccountNameAndQrPresentationLifetime() throws {
    XCTAssertNil(twoAppNamespace)
    XCTAssertFalse(multipleRecipient || independentBatch)
    restoreFixture()

    tap(identifier: "vault.settings.entry")
    tap(identifier: "vault.settings.name")
    let input = textField(identifier: "vault.settings.name.input")
    XCTAssertTrue(input.waitForExistence(timeout: 10))
    let originalName = try XCTUnwrap(input.value as? String)
    XCTAssertFalse(originalName.isEmpty)
    input.tap()
    input.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
    input.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue,
                          count: originalName.utf16.count))
    let oversizedName = String(repeating: "n", count: 21)
    input.typeText(oversizedName)
    XCTAssertEqual(input.value as? String, oversizedName)
    tap(identifier: "vault.settings.name.save")
    wait("This name is too long. Try a shorter name.")
    tap(identifier: "vault.action.back")
    waitForScreen(identifier: "vault.screen.settings", expectedText: "Settings")
    XCTAssertTrue(element(identifier: "vault.settings.name").label.contains(originalName))

    tap(identifier: "vault.settings.name")
    let validInput = textField(identifier: "vault.settings.name.input")
    XCTAssertTrue(validInput.waitForExistence(timeout: 10))
    XCTAssertEqual(validInput.value as? String, originalName)
    validInput.tap()
    validInput.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
    validInput.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue,
                               count: originalName.utf16.count))
    validInput.typeText("Field signer")
    tap(identifier: "vault.settings.name.save")
    waitForScreen(identifier: "vault.screen.settings", expectedText: "Settings")
    tap(identifier: "vault.action.back")
    waitForNamedHome()

    app.terminate()
    app.launchArguments = [
      "--vault-app-e2e", "--vault-welcome-flow-e2e", "--vault-presentation-preferences-e2e", "--vault-presentation-resume",
    ]
    launchOnFixtureNetwork()
    authenticate("Allow")
    waitForNamedHome()

    revealAccountQr(credential: .pin("123456"))
    let brightnessApplied = DarwinSignal(
      test: self,
      name: "com.keplr.vizor.vault.presentation-e2e.manual-brightness-applied"
    )
    DarwinSignal.post("com.keplr.vizor.vault.presentation-e2e.manual-brightness")
    wait(for: [brightnessApplied.expectation], timeout: 10)
    tap(identifier: "vault.account_export.hide")
    waitForNamedHome()

    revealAccountQr(credential: .pin("123456"))
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) ||
                  app.state == .runningBackgroundSuspended)
    app.activate()
    waitForNamedHome()
    XCTAssertFalse(element("Scan with Vizor Wallet").exists)
  }

  func testColdLaunchViewingLifetime() throws {
    XCTAssertNil(twoAppNamespace)
    XCTAssertFalse(multipleRecipient || independentBatch)
    restoreFixture()

    app.terminate()
    app.launchArguments = [
      "--vault-app-e2e", "--vault-presentation-preferences-e2e",
      "--vault-presentation-resume", "--vault-cold-entry-e2e",
    ]
    launchOnFixtureNetwork()
    XCTAssertTrue(app.alerts["vault.test.auth.dialog"].waitForExistence(timeout: 15))
    captureColdEntrySnapshot("cold-pending")
    authenticate("Allow")
    waitForLockedHome()
    captureColdEntrySnapshot("cold-ready")

    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) ||
                  app.state == .runningBackgroundSuspended)
    app.activate()
    waitForLockedHome()
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
    captureColdEntrySnapshot("resume-ready")
  }

  private func captureColdEntrySnapshot(_ action: String) {
    let prefix = "com.keplr.vizor.vault.presentation-e2e.custody-\(action)"
    let written = DarwinSignal(test: self, name: prefix + "-written")
    DarwinSignal.post(prefix)
    wait(for: [written.expectation], timeout: 10)
  }

  private func waitForNamedHome() {
    waitForLockedHome()
    XCTAssertEqual(element(identifier: "vault.home.wallet_name").label, "Field signer")
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
  }

  private func revealAccountQr(credential: AccountExportCredential) {
    tap(identifier: "vault.home.connect_wallet")
    tapAccountExportButton(credential: credential)
  }

  func testWelcomeEntryCopy() {
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")
    XCTAssertTrue(element("Set up new vault").exists)
    XCTAssertTrue(element("Restore from secret passphrase").exists)
  }

  func testProtectedViewingRestartsAfterDeniedAuthentication() throws {
    XCTAssertNil(twoAppNamespace)
    XCTAssertFalse(multipleRecipient || independentBatch)
    restoreFixture()
    verifyProtectedViewingRestartAfterDenial()

    // Reopen the same current-format public record, without restoring again.
    app.terminate()
    app.launchArguments = [
      "--vault-app-e2e", "--vault-presentation-preferences-e2e",
      "--vault-presentation-resume", "--vault-cold-entry-e2e",
    ]
    launchOnFixtureNetwork()
    authenticate("Allow")
    waitForLockedHome()
    verifyProtectedViewingRestartAfterDenial()
  }

  private func verifyProtectedViewingRestartAfterDenial() {
    tap(identifier: "vault.home.connect_wallet")
    tapAccountExportButton(credential: .pin("123456"))
    tap(identifier: "vault.account_export.hide")
    waitForLockedHome()

    openSettings()
    tap(identifier: "vault.phrase.entry")
    authenticate("Deny")
    assertPhraseViewingStopped("Secret passphrase viewing did not complete. Try again while this app is active.")
    tap(identifier: "vault.phrase.close")
    waitForScreen(identifier: "vault.screen.settings", expectedText: "Settings")
    tap(identifier: "vault.phrase.entry")
    authenticate("Deny")
    assertPhraseViewingStopped("Secret passphrase viewing did not complete. Try again while this app is active.")
    XCTAssertFalse(element("Secret passphrase").exists)
    tap(identifier: "vault.phrase.close")
    waitForScreen(identifier: "vault.screen.settings", expectedText: "Settings")
    tap(identifier: "vault.action.back")
    waitForLockedHome()
  }

  private func assertPhraseViewingStopped(_ guidance: String) {
    waitForScreen(identifier: "vault.screen.phrase", expectedText: "Viewing stopped")
    wait(guidance)
    XCTAssertFalse(element("Phrase viewing cancelled.").exists)
    XCTAssertFalse(element(identifier: "vault.wordDisplay.done").exists)
    XCTAssertEqual(app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier BEGINSWITH %@", "vault.wordDisplay.position.")).count, 0)
    XCTAssertFalse(element(identifier: "vault.native.phrase.screen").exists)
    XCTAssertEqual(app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier BEGINSWITH %@", "vault.native.phrase.word.")).count, 0)
    reveal(identifier: "vault.phrase.close")
    XCTAssertTrue(waitForStableAction(identifier: "vault.phrase.close"))
    let close = resolvedAction(identifier: "vault.phrase.close",
                               ownerScreen: "vault.screen.phrase", requireButton: true)
    XCTAssertNotNil(close)
    XCTAssertEqual(close?.label, "Close")
  }

  private func restorePublicFixtureForDesign() throws -> String {
    XCTAssertNil(twoAppNamespace)
    XCTAssertFalse(multipleRecipient || independentBatch)
    let revision = try XCTUnwrap(
      ProcessInfo.processInfo.environment["VAULT_EXPECTED_SOURCE_REVISION"]
    )
    XCTAssertNotNil(revision.range(of: "^[0-9a-f]{40}$", options: .regularExpression))
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")
    // Restore the known public mnemonic without entering create preparation.
    restoreFixture(captureDesign: true)
    return revision
  }

  func testPublicPersistedEntryDesign() throws {
    let revision = try restorePublicFixtureForDesign()
    assertPublicHomeAfterEntry()
    tap(identifier: "vault.settings.entry")
    recordDesignScreen("vault-entry-settings.png")
    tap(identifier: "vault.action.back")
    assertPublicHomeAfterEntry()
    recordDesignScreen("vault-entry-home-after-back.png")
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) ||
                  app.state == .runningBackgroundSuspended)
    app.activate()
    assertPublicHomeAfterEntry()
    recordDesignScreen("vault-entry-home-after-resume.png")
    try recordPublicDesignReceipt([
      "schema": "vault.public-persisted-entry.v1",
      "sourceRevision": revision,
      "syntheticOnly": true,
      "nativeGenerationInvoked": false,
      "lockedHomeObservedAfter": ["restore", "settings-back", "background-return"],
      "normalSpeedMotionReviewed": false,
      "continuousNoReplayObservation": false,
      "realOSAuthenticationEstablished": false,
    ], name: "vault-public-persisted-entry.json")
  }

  func testPublicRecoveryDesign() throws {
    let revision = try restorePublicFixtureForDesign()
    assertPublicHomeAfterEntry()
    openSettings()
    showSettingsTopForCapture()
    XCTAssertFalse(element(identifier: "vault.settings.protection_details").exists,
                   "Protection details is no longer a Settings route")
    reveal(identifier: "vault.phrase.entry")
    XCTAssertEqual(element(identifier: "vault.phrase.entry").label, "Show secret passphrase")
    recordDesignScreen("vault-recovery-settings.png")
    XCTAssertTrue(waitForStableAction(identifier: "vault.phrase.entry"))
    tap(identifier: "vault.phrase.entry")
    authenticate("Allow")
    waitForScreen(identifier: "vault.native.phrase.screen", expectedText: "Your Secret Passphrase")
    _ = readNativeWordGrid(
      identifierNamespace: "vault.native.phrase.word",
      expectedPublic: true
    )
    recordDesignScreen("vault-recovery-grid.png")
    reveal(identifier: "vault.native.phrase.done"); XCTAssertEqual(element(identifier: "vault.native.phrase.done").label, "Hide")
    XCTAssertTrue(element(identifier: "vault.native.phrase.done").isHittable && element(identifier: "vault.native.phrase.done").isEnabled)
    tap(identifier: "vault.native.phrase.done")
    XCTAssertTrue(element(identifier: "vault.native.phrase.screen")
      .waitForNonExistence(timeout: 10))
    wait(identifier: "vault.screen.settings")
    XCTAssertFalse(element(identifier: "vault.native.phrase.word.1").exists)
    reveal(identifier: "vault.phrase.entry")
    XCTAssertEqual(element(identifier: "vault.phrase.entry").label, "Show secret passphrase")
    recordDesignScreen("vault-recovery-hidden.png")
    tap(identifier: "vault.action.back")
    assertPublicHomeAfterEntry()

    try recordPublicDesignReceipt([
      "schema": "vault.public-recovery-design.v1",
      "sourceRevision": revision,
      "syntheticOnly": true,
      "nativeGenerationInvoked": false,
      "lockedHomeObservedAfter": ["restore", "phrase-done"],
      "publicWordCounts": [24],
      "normalSpeedMotionReviewed": false,
      "continuousNoReplayObservation": false,
      "realOSAuthenticationEstablished": false,
    ], name: "vault-public-recovery-design.json")
  }

  func testPublicCreationProgressLight() throws { try runPublicCreatedSeedPhrase(finishSetup: true, exhaustFirst: true) }
  func testPublicCreationProgressDark() throws { try runPublicCreatedSeedPhrase(finishSetup: true) }

  func testPublicCreatedSeedPhraseGrid() throws { try runPublicCreatedSeedPhrase(finishSetup: false) }

  private func waitForPublicBackupIntroduction() {
    waitForScreen(identifier: "vault.screen.setup_backup_introduction", expectedText: "Your secret passphrase")
    XCTAssertFalse(element(identifier: "vault.native.recovery.screen").exists)
    XCTAssertFalse(element(identifier: "vault.native.recovery.word_input").exists)
    XCTAssertFalse(element(identifier: "vault.native.recovery.backup_written").exists)
  }

  private func runPublicCreatedSeedPhrase(finishSetup: Bool, exhaustFirst: Bool = false) throws {
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")
    openSetupPreparation(entryIdentifier: "vault.setup.create")
    if finishSetup { recordDesignScreen("create-prepare") }
    runSetupReadinessCheck(expectedAction: "Create Wallet")
    if finishSetup { recordDesignScreen("create-readiness") }
    tap(identifier: "vault.setup.create")
    enterSetupPIN("123456", capture: true)
    waitForPublicBackupIntroduction()
    XCTAssertTrue(element("Never type these words into another phone or app.").isHittable)
    XCTAssertFalse(element(identifier: "vault.native.recovery.screen").exists)
    XCTAssertEqual(app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier BEGINSWITH %@", "vault.native.recovery.word.")).count, 0,
      "No detached native word cell may remain in public accessibility")
    let maskedHierarchy = app.debugDescription
    XCTAssertNil(maskedHierarchy.range(of: "\\b(?:abandon|art)\\b",
                                        options: [.regularExpression, .caseInsensitive]),
                   "The covered recovery hierarchy must not publish a public fixture word")
    XCTAssertFalse(element(identifier: "vault.native.recovery.backup_written").exists)
    recordDesignScreen("pilot-create-words-hidden")
    tap(identifier: "vault.setup.backup.reveal_words")
    XCTAssertTrue(element("Your secret passphrase").isHittable)
    XCTAssertEqual((1...24).filter {
      element(identifier: "vault.wordDisplay.position.\($0)").exists
    }.count, 24)
    XCTAssertTrue(element(identifier: "vault.wordDisplay.continue").isHittable)
    assertFlutterWordDisplay()
    XCTAssertEqual(element(identifier: "vault.wordDisplay.continue").label, "I wrote them down")
    tap(identifier: "vault.wordDisplay.continue")
    wait("Select word 1")
    XCTAssertTrue(element(identifier: "vault.quizDisplay.setup").exists)
    XCTAssertFalse(element(identifier: "vault.native.recovery.screen").exists)
    XCTAssertEqual((1...5).filter {
      element(identifier: "vault.quizDisplay.option.\($0)").exists
    }.count, 5)
    if exhaustFirst {
      for remaining in stride(from: 2, through: 0, by: -1) { chooseQuizOption(2, remainingWrongPicks: remaining) }
      waitForScreen(identifier: "vault.screen.setup_backup_exhausted", expectedText: "Check your paper")
      XCTAssertFalse(element(identifier: "vault.native.recovery.screen").exists)
      XCTAssertFalse(element(identifier: "vault.action.back").exists)
      recordDesignScreen("create-backup-exhausted")
      tap(identifier: "vault.setup.backup.show_words_again")
      assertFlutterWordDisplay()
      tap(identifier: "vault.wordDisplay.continue")
      wait("Select word 1")
    }
    if finishSetup {
      for position in 1...24 {
        reveal("Select word \(position)")
        chooseQuizOption(1, expectedRound: position)
      }
      waitForScreen(identifier: "vault.screen.setup_backup_confirmed", expectedText: "Backup confirmed")
      recordDesignScreen("create-backup-confirmed")
      let busyPrefix = app.launchEnvironment["VAULT_SETUP_BUSY_CAPTURE_RUN_ID"].map {
        "com.keplr.vizor.vault.setup-busy.\($0)."
      }
      let held = busyPrefix.map { DarwinSignal(test: self, name: $0 + "held", oneShot: true) }
      let delivered = busyPrefix.map { DarwinSignal(test: self, name: $0 + "delivered", oneShot: true) }
      let expired = busyPrefix.map { DarwinSignal(test: self, name: $0 + "timed-out", oneShot: true) }
      expired?.expectation.isInverted = true
      defer { if let busyPrefix { DarwinSignal.post(busyPrefix + "release") } }
      tap(identifier: "vault.setup.backup.save")
      if let busyPrefix, let held, let delivered, let expired {
        wait(for: [held.expectation], timeout: 15)
        wait(identifier: "vault.setup.commit.busy")
        waitForScreen(identifier: "vault.screen.setup_backup_confirmed", expectedText: "Backup confirmed")
        let busy = element(identifier: "vault.setup.commit.busy")
        XCTAssertEqual(busy.label, "Save vault")
        XCTAssertFalse(busy.isEnabled)
        XCTAssertTrue(element(identifier: "vault.screen.setup_backup_confirmed").frame.contains(busy.frame))
        XCTAssertFalse(element(identifier: "vault.setup.backup.save").exists)
        XCTAssertFalse(element(identifier: "vault.action.back").exists)
        XCTAssertFalse(element(identifier: "vault.native.recovery.screen").exists)
        // Settle the public ground's existing 220ms fade for this static After.
        // This wait neither acknowledges a frame nor authorizes native work.
        RunLoop.current.run(until: Date().addingTimeInterval(0.35))
        recordDesignScreen("create-backup-saving")
        DarwinSignal.post(busyPrefix + "release")
        wait(for: [delivered.expectation, expired.expectation], timeout: 1)
      }
      wait(identifier: "vault.screen.home")
      XCTAssertFalse(element("Name your vault").exists)
      XCTAssertFalse(element(identifier: "vault.screen.account_export").exists)
      recordDesignScreen("create-first-home")
      waitForLockedHome(selectFixtureNetwork: false)
      XCTAssertNotEqual(selectedWalletName(), "Vault 1")
      recordDesignScreen("create-home")
      return
    }
    tap(identifier: "vault.native.recovery.cancel")
    XCTAssertTrue(element(identifier: "vault.native.recovery.screen")
      .waitForNonExistence(timeout: 10))
    XCTAssertFalse(element(identifier: "vault.native.recovery.word.1").exists)
    XCTAssertFalse(element(identifier: "vault.native.recovery.word.24").exists)
  }

  func testPublicPINSetupSegments() {
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")
    openSetupPreparation(entryIdentifier: "vault.setup.create")
    runSetupReadinessCheck(expectedAction: "Create Wallet")
    tap(identifier: "vault.setup.create")
    enterSetupPIN("123456", capture: true)
    waitForPublicBackupIntroduction()
    recordDesignScreen("pilot-pin-backup")
    tap(identifier: "vault.action.back")
  }

  func testPublicPasswordSetupChoiceAndConfirmation() throws {
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")
    openSetupPreparation(entryIdentifier: "vault.setup.create")
    runSetupReadinessCheck(expectedAction: "Create Wallet")
    tap(identifier: "vault.setup.create")
    enterSetupPassword("Password1!", restoring: false)
    waitForPublicBackupIntroduction()
    recordDesignScreen("vault-password-backup")
    tap(identifier: "vault.action.back")
  }

  func testPublicBiometricOptInSetup() {
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")
    openSetupPreparation(entryIdentifier: "vault.setup.create")
    runSetupReadinessCheck(expectedAction: "Create Wallet")
    tap(identifier: "vault.setup.create")
    wait("How do you want to unlock Vizor Vault?")
    let toggle = element(identifier: "vault.setup.lock.biometrics.switch")
    XCTAssertTrue(toggle.isEnabled)
    recordDesignScreen("vault-biometric-method-available")
    toggle.tap()
    recordDesignScreen("vault-biometric-method-opt-in")
    tap(identifier: "vault.setup.lock.continue")
    wait("Set a PIN")
    enterFlowMotionPIN("123456")
    wait("Confirm PIN")
    enterFlowMotionPIN("123456")
    let faceID = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
    if faceID.waitForExistence(timeout: 3) {
      let cancel = faceID.buttons["Cancel"]
      if cancel.exists { cancel.tap() }
    }
    XCTAssertFalse(element(identifier: "native.wallet.setup.biometrics.use").exists)
    waitForPublicBackupIntroduction()
    tap(identifier: "vault.action.back")
  }

  func testPublicStandaloneUnlockMethodSwitch() {
    restoreFixture(deferFixtureNetworkSelection: true, setupPassword: "Password1!")
    openSettings()
    tap(identifier: "vault.settings.lock_wallet")
    assertStandaloneUnlockMethodSwitch()
    switchCredentialMethod()
    waitForStandalonePassword()
    assertStandalonePasswordKeyboardEditing()
    enterVaultPassword("Password1!")
    waitForLockedHome(selectFixtureNetwork: false)
  }

  func testVaultEntryBackgroundWithoutCaptures() {
    // Public fixture only; no captures or AX dumps during recovery/PIN input.
    restoreFlowMotionWallet(pin: "123456", selectTestnet: false)
    lockFlowMotionWallet()
    XCUIDevice.shared.press(.home)
    let background = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      self.app.state == .runningBackground || self.app.state == .runningBackgroundSuspended
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [background], timeout: 10), .completed)
    app.activate()
    waitForStandalonePIN()
    XCTAssertFalse(element(identifier: "vault.settings.recheck").exists,
      "Interrupted entry must retire before a fresh foreground entry")
    enterFlowMotionPIN("123456")
    waitForFlowMotionHome()

    XCTAssertFalse(element("View secret passphrase").exists)
  }

  private func assertStandalonePasswordKeyboardEditing() {
    let field = element(identifier: "vault.credential.password.primary")
    let submit = element(identifier: "vault.credential.submit")
    let keyboard = app.keyboards.firstMatch
    let delete = keyboard.keys.matching(NSPredicate(
      format: "label IN %@ OR identifier IN %@",
      ["delete", "Delete", "삭제"], ["delete", "Delete", "삭제"])).firstMatch
    func assertSubmissionEnabled(_ enabled: Bool) {
      let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
        submit.exists && submit.isEnabled == enabled
      }, object: nil)
      XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed,
        "Actual keyboard edits must update the public submission threshold")
    }
    func deleteLastCharacter() {
      XCTAssertTrue(delete.exists && delete.isEnabled && delete.isHittable,
        "Use the actual software keyboard Delete key")
      delete.tap()
      assertSubmissionEnabled(false)
    }
    field.tap()
    XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
    let show = app.buttons["Show password"]
    let revealed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      field.exists && show.exists && submit.exists &&
        self.app.frame.contains(field.frame) && self.app.frame.contains(show.frame) &&
        field.frame.maxY <= submit.frame.minY - 12 &&
        show.frame.maxY <= submit.frame.minY - 12
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [revealed], timeout: 5), .completed,
      "The whole password field and Show must clear Open without manual scrolling")
    recordDesignScreen("vault-cold-unlock-password-editing-empty", fullDisplay: true)
    XCTAssertFalse(submit.isEnabled)
    // A public throwaway value tests length only. Never read the field value,
    // attach a hierarchy, or capture pixels while any entered text is present.
    tapPublicFixtureKeyboardText("Pub1!abc")
    assertSubmissionEnabled(true)
    deleteLastCharacter()
    tapPublicFixtureKeyboardText("c")
    assertSubmissionEnabled(true)
    XCTAssertTrue(show.isEnabled && show.isHittable)
    show.tap()
    XCTAssertTrue(app.buttons["Hide password"].exists)
    deleteLastCharacter()
    tapPublicFixtureKeyboardText("c")
    assertSubmissionEnabled(true)
    let hide = app.buttons["Hide password"]
    XCTAssertTrue(hide.isEnabled && hide.isHittable)
    hide.tap()
    XCTAssertTrue(app.buttons["Show password"].exists)
    deleteLastCharacter()
    field.tap()
    tapPublicFixtureKeyboardText("c")
    assertSubmissionEnabled(true)
    deleteLastCharacter()
    for _ in 0..<7 { delete.tap() }
    assertSubmissionEnabled(false)
  }

  func testPublicPasswordFeedbackWithKeyboard() {
    restoreFixture(deferFixtureNetworkSelection: true, setupPassword: "Password1!")
    openSettings()
    tap(identifier: "vault.settings.lock_wallet")
    assertStandaloneUnlockMethodSwitch()
    switchCredentialMethod()
    waitForStandalonePassword()
    assertWrongPasswordFeedback()
  }

  private func assertWrongPasswordFeedback() {
    enterVaultPassword("WrongFixture2!")
    wait("That password didn’t open a vault.")
    XCTAssertTrue(app.keyboards.firstMatch.exists)
    let feedback = element("That password didn’t open a vault.")
    let action = element(identifier: "vault.credential.submit")
    XCTAssertGreaterThan(feedback.frame.height, 0)
    XCTAssertLessThanOrEqual(feedback.frame.maxY, action.frame.minY - 8,
      "The full error line must be visible above the fixed footer")
    recordDesignScreen("vault-password-unlock-mismatch", fullDisplay: true)
  }

  private func waitForStandalonePIN() {
    waitForScreen(identifier: "vault.screen.credential", expectedText: "Vizor Vault")
    wait("Enter a vault's PIN")
    let key = element(identifier: "vault.credential.pin.key.1")
    let active = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      key.exists && key.isEnabled && key.isHittable
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [active], timeout: 10), .completed)
    XCTAssertFalse(element(identifier: "vault.credential.password.primary").exists)
  }

  private func waitForStandalonePassword() {
    waitForScreen(identifier: "vault.screen.credential", expectedText: "Vizor Vault")
    wait("Enter a vault's password")
    let field = element(identifier: "vault.credential.password.primary")
    let active = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      field.exists && field.isEnabled && field.isHittable
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [active], timeout: 10), .completed)
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    XCTAssertFalse(element(identifier: "vault.credential.password.confirmation").exists)
    XCTAssertFalse(element(identifier: "vault.credential.pin.key.1").exists)
    XCTAssertEqual(element(identifier: "vault.credential.submit").label, "Unlock")
  }

  private func assertStandaloneUnlockMethodSwitch() {
    waitForStandalonePIN()
    XCTAssertFalse(element(identifier: "vault.setup.lock.continue").exists)
    recordDesignScreen("vault-cold-unlock-pin", fullDisplay: true)
    switchCredentialMethod()
    waitForStandalonePassword()
    recordDesignScreen("vault-cold-unlock-password", fullDisplay: true)
    switchCredentialMethod()
    waitForStandalonePIN()
    recordDesignScreen("vault-cold-unlock-pin-return", fullDisplay: true)
  }

  func testPublicPasswordRestoreAndReauthorization() {
    let password = "Password1!"
    restoreFixture(captureDesign: true, deferFixtureNetworkSelection: true, setupPassword: password)
    XCTAssertFalse(element("Name your vault").exists)
    XCTAssertFalse(element(identifier: "vault.screen.account_export").exists)
    openSettings()
    wait("Unlock method, Password")
    recordDesignScreen("vault-password-settings")
    tap(identifier: "vault.settings.unlock_method")
    wait("Change password")
    recordDesignScreen("vault-password-settings-unlock-method")
    tap(identifier: "vault.action.back")
    wait(identifier: "vault.screen.settings")
    tap(identifier: "vault.settings.lock_wallet")
    assertStandaloneUnlockMethodSwitch()
    switchCredentialMethod()
    waitForStandalonePassword()
    assertWrongPasswordFeedback()
    enterVaultPassword(password)
    waitForLockedHome(selectFixtureNetwork: false)
    tap(identifier: "vault.home.connect_wallet")
    tapAccountExportButton(credential: .password(password))
    tap(identifier: "vault.account_export.hide")
    waitForLockedHome(selectFixtureNetwork: false)
    openSettings()
    tap(identifier: "vault.phrase.entry")
    wait("Enter your password")
    recordDesignScreen("vault-password-reauthorize")
    enterVaultPassword(password)
    waitForScreen(identifier: "vault.native.phrase.screen", expectedText: "Your Secret Passphrase")
    tap(identifier: "vault.native.phrase.close")
    wait(identifier: "vault.screen.settings")
    tap(identifier: "vault.retirement.entry")
    slideToApprove(identifier: "vault.retirement.approve")
    wait("Enter this vault’s password")
    XCTAssertFalse(credentialMethodSwitch().exists)
    recordDesignScreen("vault-password-delete", fullDisplay: true)
    exitCredential()
    wait(identifier: "vault.retirement.keep")
    XCTAssertFalse(element("Check vault removal").exists)
    XCTAssertFalse(element(identifier: "vault.retirement.recheck").exists)
    recordDesignScreen("vault-password-removal-cancelled")
    tap(identifier: "vault.retirement.keep")
    wait(identifier: "vault.screen.settings")
  }

  func testPublicPasswordSigningPolicyAfterFaceID() throws {
    let password = "Password1!"
    restoreFixture(deferFixtureNetworkSelection: true, setupPassword: password)
    openSettings()
    tap(identifier: "vault.settings.unlock_method")
    tap(identifier: "vault.settings.biometrics")
    enterVaultPassword(password)
    let turnOn = app.alerts.buttons["Turn on"]
    XCTAssertTrue(turnOn.waitForExistence(timeout: 8))
    turnOn.tap()
    let permission = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
    if permission.waitForExistence(timeout: 3) {
      let allow = permission.buttons.matching(NSPredicate(format: "label IN %@", ["Allow", "허용", "OK", "확인"])).firstMatch
      if allow.exists { allow.tap() }
    }
    let match = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
    match.schedule(deadline: .now() + 1, repeating: .milliseconds(300))
    match.setEventHandler {
      DarwinSignal.post("com.apple.BiometricKit_Sim.pearl.match")
      DarwinSignal.post("com.apple.BiometricKit_Sim.fingerTouch.match")
    }
    match.resume()
    defer { match.cancel() }
    let enabled = expectation(for: NSPredicate { _, _ in
      let toggle = self.element(identifier: "vault.settings.biometrics")
      return toggle.exists && (toggle.value as? String == "1" || toggle.label.contains("On"))
    }, evaluatedWith: app)
    wait(for: [enabled], timeout: 15)
    tap(identifier: "vault.action.back")
    tap(identifier: "vault.settings.signing")
    tap(identifier: "vault.settings.signing.biometrics")
    tap(identifier: "vault.settings.signing.save")
    enterVaultPassword(password)
    let saved = expectation(for: NSPredicate { _, _ in
      self.element(identifier: "vault.settings.signing.save").exists &&
        !self.element(identifier: "vault.credential.password.primary").exists &&
        self.element(identifier: "vault.settings.signing.save").isEnabled
    }, evaluatedWith: app)
    wait(for: [saved], timeout: 15)
    tap(identifier: "vault.action.back")
    let row = element(identifier: "vault.settings.signing")
    XCTAssertTrue(row.label.contains("Password, then Face ID"), row.label)
    XCTAssertFalse(row.label.contains("Loading"))
    let capture = XCTAttachment(screenshot: app.screenshot())
    capture.name = "password-signing-policy-face-id.png"
    capture.lifetime = .keepAlways
    add(capture)
    app.terminate()
    app.launchArguments.removeAll { $0 == "--vault-presentation-fresh" }
    app.launchArguments.append("--vault-presentation-resume")
    app.launch()
    waitForStandalonePIN()
    switchCredentialMethod()
    enterVaultPassword(password)
    waitForLockedHome(selectFixtureNetwork: false)
    openSettings()
    let persisted = element(identifier: "vault.settings.signing")
    XCTAssertTrue(persisted.label.contains("Password, then Face ID"), persisted.label)
    XCTAssertFalse(persisted.label.contains("Loading"))
  }

  private func enterSetupPassword(_ password: String, restoring: Bool) {
    let name = restoring ? "vault-restore-password" : "vault-password"
    wait("How do you want to unlock Vizor Vault?")
    assertSetupLockProgress()
    recordDesignScreen("\(name)-method")
    tap(identifier: "vault.setup.lock.method.password")
    tap(identifier: "vault.setup.lock.continue")
    wait("Set a password")
    assertSetupLockProgress(native: true)
    let first = element(identifier: "vault.credential.password.primary")
    let confirmation = element(identifier: "vault.credential.password.confirmation")
    first.tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    recordDesignScreen("\(name)-set", fullDisplay: true)
    tapPublicFixtureKeyboardText(password)
    // The fixed footer stays behind the keyboard. The actual system Done
    // action keeps the existing admitted submit; the floating check only unfocuses.
    confirmation.tap(); tapPublicFixtureKeyboardText(password + "\n")
  }

  private func assertSetupLockProgress(native: Bool = false) {
    let identifier = native ? "vault.screen.credential" : "vault.screen.setup_lock"
    let screen = element(identifier: identifier)
    XCTAssertTrue(screen.exists)
    let windows = app.windows.allElementsBoundByIndex.filter { window in
      window.exists && window.descendants(matching: .any).matching(
        NSPredicate(format: "identifier == %@", identifier)).count == 1
    }
    XCTAssertEqual(windows.count, 1)
    guard let window = windows.first else { return }
    if !native {
      XCTAssertNotNil(resolvedAction(identifier: "vault.setup.lock.continue",
        ownerScreen: "vault.screen.setup_lock", requireButton: true))
    }
    let progress = window.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", "Step 2 of 3: Lock"))
      .allElementsBoundByIndex.filter { item in
        guard item.exists else { return false }
        let frame = item.frame
        return !frame.isEmpty && !frame.isNull && !frame.isInfinite &&
          screen.frame.contains(frame) && window.frame.contains(frame) && app.frame.contains(frame)
      }
    XCTAssertEqual(progress.count, 1)
  }

  private var credentialExitIsAvailable: Bool {
    guard element(identifier: "vault.screen.credential").exists else { return false }
    return element(identifier: "vault.action.back").exists || element(identifier: "vault.action.cancel").exists
  }

  private func waitForCredentialExit() {
    let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      self.credentialExitIsAvailable
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
  }

  private func exitCredential() {
    waitForCredentialExit()
    let back = element(identifier: "vault.action.back")
    let control = back.exists ? back : element(identifier: "vault.action.cancel")
    XCTAssertTrue(control.isEnabled && control.isHittable)
    control.tap()
  }

  private func credentialMethodSwitch() -> XCUIElement {
    let password = app.buttons["Use a password"]
    return password.exists ? password : app.buttons["Use a 6-digit PIN"]
  }

  private func switchCredentialMethod() {
    XCTAssertTrue(element(identifier: "vault.screen.credential").exists)
    dismissKeyboardThroughHeader("Vizor Vault")
    let control = credentialMethodSwitch()
    XCTAssertTrue(control.exists && control.isEnabled && control.isHittable)
    control.tap()
  }

  private func dismissKeyboardThroughHeader(_ title: String) {
    let keyboard = app.keyboards.firstMatch
    guard keyboard.exists else { return }
    let header = app.staticTexts.matching(NSPredicate(format: "label == %@", title)).firstMatch
    XCTAssertTrue(header.exists && header.isHittable)
    header.tap()
    XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5),
      "An outside header tap must dismiss input before a fixed footer action")
  }

  private func leaveSetupLock() {
    wait(identifier: "vault.screen.setup_lock")
    // The screen marker is an accessibility peer of its controls, not their parent.
    let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      let back = self.element(identifier: "vault.action.back")
      return !self.element(identifier: "vault.screen.credential").exists &&
        back.exists && back.isEnabled && back.isHittable
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed)
    XCTAssertNotNil(resolvedAction(identifier: "vault.action.back",
      ownerScreen: "vault.screen.setup_lock", requireButton: true))
    element(identifier: "vault.action.back").tap()
  }

  private func enterVaultPassword(_ password: String) {
    func ready(_ value: XCUIElement, timeout: TimeInterval) -> Bool {
      let deadline = Date().addingTimeInterval(timeout)
      while Date() < deadline {
        if value.exists && value.isEnabled && value.isHittable { return true }
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
      }
      return false
    }
    let field = element(identifier: "vault.credential.password.primary")
    guard ready(field, timeout: 10) else {
      XCTFail("Native password input must be ready before entry")
      return
    }
    field.tap()
    let keyboard = app.keyboards.firstMatch
    guard keyboard.waitForExistence(timeout: 5) else {
      XCTFail("Native password entry must show its actual keyboard")
      return
    }
    // A system Return/Done still calls the route's native submit. The fixed
    // screen footer is intentionally behind the keyboard, without narrowing.
    tapPublicFixtureKeyboardText(password + "\n")
  }

  private func failAfterConcealingUnverifiedPhrase() {
    XCUIDevice.shared.press(.home)
    let backgrounded = app.wait(for: .runningBackground, timeout: 10) ||
      app.state == .runningBackgroundSuspended
    if backgrounded {
      app.activate()
      let interrupted = element("Your secret passphrase was hidden because the screen locked or you left Vizor Vault. View it again in a private place.")
        .waitForExistence(timeout: 10)
      let concealed = !element("Secret passphrase").exists &&
        !element(identifier: "vault.native.phrase.screen").exists &&
        app.descendants(matching: .any).matching(
          NSPredicate(format: "identifier BEGINSWITH %@", "vault.native.phrase.word.")).count == 0
      if interrupted && concealed,
         resolvedAction(identifier: "vault.phrase.close",
                        ownerScreen: "vault.screen.phrase", requireButton: true) != nil {
        XCTFail("Public fixture validation failed; native viewing was concealed and interruption guidance is actionable")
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
    let settings = element(identifier: "vault.settings.entry")
    XCTAssertTrue(settings.isHittable)
    settings.tap()
    wait(identifier: "vault.screen.settings")
    tap(identifier: "vault.action.back")
    wait(identifier: "vault.screen.home")
  }

  private func assertPhraseViewClosesToHome() {
    openSettings()
    tap(identifier: "vault.phrase.entry")
    authenticate("Allow")
    waitForScreen(identifier: "vault.native.phrase.screen", expectedText: "Your Secret Passphrase")
    tap(identifier: "vault.native.phrase.close")
    XCTAssertTrue(element(identifier: "vault.native.phrase.screen").waitForNonExistence(timeout: 10))
    waitForScreen(identifier: "vault.screen.settings", expectedText: "Settings")
    XCTAssertFalse(element(identifier: "vault.native.phrase.screen").exists)
    wait(identifier: "vault.phrase.entry"); XCTAssertEqual(element(identifier: "vault.phrase.entry").label, "Show secret passphrase")
    XCTAssertTrue(element(identifier: "vault.phrase.entry").isHittable)
    tap(identifier: "vault.action.back")
    waitForLockedHome()
    XCTAssertFalse(element("Vault storage needs attention").exists)
    XCTAssertFalse(element("Check again").exists)
  }

  func testRestoredVaultPhraseCloseReturnsToHome() {
    XCTAssertNil(twoAppNamespace)
    XCTAssertFalse(multipleRecipient || independentBatch)
    restoreFixture()
    assertPhraseViewClosesToHome()
  }

  func testPublicSetupHomeThenConnectQR() throws {
    try captureRandomVaultPersona()
  }

  func testPublicSetupHomeThenConnectQRDark() throws {
    try captureRandomVaultPersona()
  }

  private func captureRandomVaultPersona() throws {
    let theme = try XCTUnwrap(randomVaultPersonaTheme)
    restoreFixture(captureDesign: true)
    XCTAssertFalse(element("Name your vault").exists)
    XCTAssertFalse(element("Your Vault is Ready").exists)
    XCTAssertFalse(element(identifier: "vault.screen.account_export").exists)
    let generatedName = element(identifier: "vault.home.wallet_name").label
    XCTAssertNotEqual(generatedName, "Vault 1")
    assertGeneratedWalletName(generatedName)
    tap(identifier: "vault.home.connect_wallet")
    XCTAssertTrue(waitForStableAction(identifier: "vault.account_export.approve"))
    recordDesignScreen("connect-vizor-wallet-\(theme)")
    tapAccountExportButton(credential: .pin("123456"))
    wait(identifier: "vault.screen.account_qr")
    XCTAssertFalse(element(identifier: "vault.screen.credential").exists)
    let done = element(identifier: "vault.account_export.hide")
    XCTAssertTrue(done.isHittable && done.isEnabled)
    XCTAssertEqual(done.label, "Done")
    tap(identifier: "vault.account_export.hide")
    waitForLockedHome()
    XCTAssertTrue(element("Connect Vizor Wallet").exists)
    XCTAssertTrue(element("My address").exists)
    XCTAssertFalse(element("Zcash mainnet").exists)
    XCTAssertEqual(element(identifier: "vault.home.wallet_name").label, generatedName)
    recordDesignScreen("random-vault-home-\(theme).png")
    openSettings()
    wait(identifier: "vault.screen.settings")
    let profile = element(identifier: "vault.settings.name")
    XCTAssertTrue(profile.exists)
    XCTAssertTrue(profile.label.contains("Name and picture"))
    XCTAssertTrue(profile.label.contains(generatedName))
    let avatarRange = try XCTUnwrap(profile.label.range(
      of: #"Profile (0[1-9]|1[0-5])"#, options: .regularExpression))
    let avatar = String(profile.label[avatarRange])
    XCTAssertFalse(element("Appearance").exists)
    XCTAssertFalse(element(identifier: "vault.settings.change_passcode").exists)
    tap(identifier: "vault.settings.name")
    let input = textField(identifier: "vault.settings.name.input")
    XCTAssertTrue(input.waitForExistence(timeout: 10))
    XCTAssertEqual(input.value as? String, generatedName)
    let avatarID = String(avatar.suffix(2))
    XCTAssertTrue(element(identifier: "vault.settings.profile_image.option.\(avatarID)").isSelected)
    recordDesignScreen("random-vault-name-picture-\(theme).png")

    input.tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
    // This field disables selection; delete from its actual trailing caret.
    input.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
    input.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue,
                          count: generatedName.utf16.count))
    input.typeText("Public signer")
    XCTAssertEqual(input.value as? String, "Public signer")
    tap(identifier: "vault.settings.name.save")
    waitForScreen(identifier: "vault.screen.settings", expectedText: "Settings")
    tap(identifier: "vault.action.back")
    waitForLockedHome(selectFixtureNetwork: false)
    XCTAssertEqual(element(identifier: "vault.home.wallet_name").label, "Public signer")
  }

  func testReceiveAddressQRAndRotation() throws {
    restoreFixture()
    let walletName = selectedWalletName()
    tap(identifier: "vault.home.show_my_address")
    wait(identifier: "vault.screen.receive_address")
    func receiveAddress() -> String {
      wait(identifier: "vault.receive_address.qr")
      wait(identifier: "vault.receive_address.value")
      let address = element(identifier: "vault.receive_address.value").label
      XCTAssertNotNil(address.range(of: #"^(u|utest)1[023456789acdefghjklmnpqrstuvwxyz]+$"#,
                                   options: .regularExpression))
      XCTAssertFalse(element(identifier: "vault.screen.credential").exists)
      return address
    }
    let original = receiveAddress()
    let originalDock = try receiveAddressDockFrames()
    recordDesignScreen("receive-original")
    tap(identifier: "vault.receive_address.rotate")
    let rotated = receiveAddress()
    XCTAssertNotEqual(rotated, original)
    let rotatedDock = try receiveAddressDockFrames()
    XCTAssertEqual(rotatedDock.check, originalDock.check)
    XCTAssertEqual(rotatedDock.done, originalDock.done)
    recordDesignScreen("receive-rotated")
    tap(identifier: "vault.home.check_receive_address")
    allowCameraIfPrompted()
    wait("This address belongs to \(walletName)")
    recordDesignScreen("receive-check-confirmed")
    tap(identifier: "vault.response.hide_home")
    waitForLockedHome()
    observeUnifiedExit()
    // Keep the check-address roundtrip above, then exercise the actual Done action.
    tap(identifier: "vault.home.show_my_address")
    wait(identifier: "vault.screen.receive_address")
    _ = receiveAddress()
    let finalDock = try receiveAddressDockFrames()
    finalDock.doneButton.tap()
    waitForLockedHome(selectFixtureNetwork: false)
    assertCurrentUsableHomeAfterEntry()
    let receipt = XCTAttachment(data: try JSONEncoder().encode([original, rotated]),
                                uniformTypeIdentifier: "public.json")
    receipt.name = "receive-visible-public-values"
    receipt.lifetime = .keepAlways
    add(receipt)
  }

  func testUnifiedScanAddressOwnershipAndUnknownCancellation() throws {
    restoreFixture()
    let walletName = selectedWalletName()
    let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "receive-addresses", withExtension: "json"))
    let source = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    let cases = source["cases"] as! [[String: String]]
    for name in ["rotated_external", "internal_change", "other_account"] {
      tap(identifier: "vault.action.scan_request")
      allowCameraIfPrompted()
      let title = name == "rotated_external" ? "This address belongs to \(walletName)" :
        name == "internal_change" ? "This is a change address" : "Address not confirmed"
      wait(title)
      let address = spokenAddress(cases.first { $0["name"] == name }!["address"]!)
      reveal(address)
      XCTAssertEqual(element(address).label, address)
      if name != "rotated_external" {
        XCTAssertFalse(element("This address belongs to \(walletName)").exists)
      }
      tap(identifier: "vault.response.hide_home")
      waitForLockedHome()
      observeUnifiedExit()
    }
    let unknown = DarwinSignal(test: self,
      name: "com.keplr.vizor.vault.unified-scan-e2e.unknown-observed", oneShot: true)
    tap(identifier: "vault.action.scan_request")
    wait(for: [unknown.expectation], timeout: 15)
    // Unsupported input remains in the current camera screen. Cancellation is
    // its bottom Cancel pill, not a pre-scan action or a signed response.
    wait(identifier: "vault.screen.request_scan")
    let screen = element(identifier: "vault.screen.request_scan")
    let unsupportedText = "This QR isn't a request or address from Vizor Wallet."
    // The passive viewport combines the camera and status in one AX node;
    // its center hits the platform camera, so it is not an action witness.
    let statusPublished = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      self.app.descendants(matching: .any).matching(
        NSPredicate(format: "label == %@", unsupportedText)
      ).count == 1
    }, object: nil)
    wait(for: [statusPublished], timeout: 10)
    let messages = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", unsupportedText)
    ).allElementsBoundByIndex
    XCTAssertEqual(messages.count, 1)
    for message in messages {
      XCTAssertFalse(message.frame.isEmpty || message.frame.isNull || message.frame.isInfinite)
      XCTAssertTrue(screen.frame.contains(message.frame) && app.frame.contains(message.frame))
    }
    let heading = element(identifier: "vault.scan.viewfinder_heading")
    XCTAssertTrue(heading.exists)
    XCTAssertEqual(heading.label, "Scan a request")
    XCTAssertNotEqual(heading.elementType, .button)
    XCTAssertFalse(heading.frame.isEmpty)
    XCTAssertTrue(screen.frame.contains(heading.frame) && app.frame.contains(heading.frame))
    let cancel = try XCTUnwrap(uniqueAction(identifier: "vault.request.cancel"))
    XCTAssertEqual(cancel.label, "Cancel scan")
    XCTAssertTrue(cancel.isEnabled && cancel.isHittable)
    XCTAssertFalse(qrFrame(identifierPrefix: "vault.qr.response.frame.").exists)
    tap(identifier: "vault.request.cancel")
    waitForLockedHome()
    observeUnifiedExit()
    openSettings()
    wait(identifier: "vault.screen.settings")
    tap(identifier: "vault.action.back")
    waitForLockedHome(selectFixtureNetwork: false)
    observeUnifiedExit()
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
  }

  private func observeUnifiedExit() {
    let zero = DarwinSignal(test: self,
      name: "com.keplr.vizor.vault.unified-scan-e2e.exit-zero", oneShot: true)
    DarwinSignal.post("com.keplr.vizor.vault.unified-scan-e2e.observe-exit")
    wait(for: [zero.expectation], timeout: 10)
  }

  func testBasicRecoveryAccountAddressPhraseAndRetirementWithoutSigning() throws {
    XCTAssertNil(twoAppNamespace)
    XCTAssertFalse(multipleRecipient || independentBatch)
    try runNativeRecoveryAccountAddressPhraseAndRetirement(includeExpandedSigning: false)
  }

  func testFlutterRecoveryInputRestoresPublicFixtureWithoutCaptures() throws {
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")
    launchRecoveryFromWelcome(entryIdentifier: "vault.setup.restore", expectedAction: "Import Wallet")
    let input = element(identifier: "vault.recovery.input.word")
    XCTAssertTrue(input.waitForExistence(timeout: 10))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
    input.tap(); tapPublicFixtureKeyboardText("aban")
    XCTAssertFalse((input.value as? String)?.contains("aban") == true)
    tapPublicFixtureKeyboardText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4))
    for position in 1...24 {
      wait("Word \(position) of 24")
      enterRecoveryWord(position == 24 ? "art" : "abandon")
    }
    wait("All 24 words entered.")
    let keyboardHidden = expectation(for: NSPredicate { _, _ in
      !self.app.keyboards.firstMatch.exists
    }, evaluatedWith: nil)
    wait(for: [keyboardHidden], timeout: 10)
    XCTAssertFalse(element(identifier: "vault.native.recovery.word.24").exists)
    XCTAssertTrue(element(identifier: "vault.recovery.input.continue").isEnabled)
    tap(identifier: "vault.recovery.input.continue")
    waitForLockedHome()
    XCTAssertFalse(element(identifier: "vault.recovery.input.screen").exists)
  }

  // Public-fixture semantic audit only. Do not call restoreFixture: that helper
  // deliberately retains a word-grid screenshot, which this lane forbids.
  private func fillFlutterExtraWordFixture(mismatch: Bool = false, nfkd: Bool = false) {
    let prefix = nfkd ? "com.keplr.vizor.vault.signing-round-e2e.fill-nfkd-passphrase"
      : "com.keplr.vizor.vault.passphrase-e2e.fill-public-fixture"
    for (role, suffix) in [
      ("vault.extraWord.primary", "primary"),
      ("vault.extraWord.confirmation", mismatch ? "mismatch-confirmation" : "confirmation"),
    ] {
      tap(identifier: role)
      let name = prefix + "-" + suffix
      let written = DarwinSignal(test: self, name: name + "-written")
      DarwinSignal.post(name)
      wait(for: [written.expectation], timeout: 10)
    }
  }

  /// Differing entries keep Open disabled. Leaves and reopens the page, so the
  /// next fill starts from empty fields.
  private func rejectMismatchedExtraWords(nfkd: Bool = false) {
    fillFlutterExtraWordFixture(mismatch: true, nfkd: nfkd)
    let open = element(identifier: "vault.extraWord.submit")
    XCTAssertTrue(open.exists)
    XCTAssertFalse(open.isEnabled, "Differing entries must not open a vault")
    tap(identifier: "vault.action.back")
    wait(identifier: "vault.screen.settings")
    tap(identifier: "vault.passphrase.entry")
    wait(identifier: "vault.screen.extra_word")
  }

  func testPassphraseWalletNativeFlowAccessibilityBaseline() throws {
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")
    launchRecoveryFromWelcome(
      entryIdentifier: "vault.setup.restore",
      expectedAction: "Import Wallet"
    )
    let input = element(identifier: "vault.recovery.input.word")
    XCTAssertTrue(input.waitForExistence(timeout: 10))
    input.tap()
    tapPublicFixtureKeyboardText("aban")
    let prefixIsPlain = (input.value as? String)?.contains("aban") == true
    XCTAssertFalse(prefixIsPlain, "Secure recovery input must not publish its typed prefix as its value")
    tapPublicFixtureKeyboardText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4))
    for position in 0..<24 { enterRecoveryWord(position == 23 ? "art" : "abandon") }
    wait("All 24 words entered.")
    let exposed = (1...24).filter {
      element(identifier: "vault.native.recovery.word.\($0)").exists
    }
    XCTAssertTrue(exposed.isEmpty)
    XCTAssertFalse(element(identifier: "vault.recovery.input.word").exists)
    tap(identifier: "vault.recovery.input.continue")
    waitForLockedHome()
    openSettings()
    tap(identifier: "vault.passphrase.entry")
    let first = element(identifier: "vault.extraWord.primary")
    let confirmation = element(identifier: "vault.extraWord.confirmation")
    XCTAssertTrue(first.waitForExistence(timeout: 10) && confirmation.exists)
    fillFlutterExtraWordFixture()
    let literal = " public café passphrase "
    let fieldsPublishPlain = [first, confirmation].contains { ($0.value as? String)?.contains(literal) == true }
    XCTAssertFalse(fieldsPublishPlain, "Neither secure passphrase field may publish the public probe as its value")
    // Never retain a snapshot, debugDescription, label/value dump or screenshot.
    let receipt: [String: Any] = [
      "schema": "vault.ios-sensitive-accessibility-baseline.v1", "syntheticOnly": true,
      "secureRecoveryPrefixPlaintext": prefixIsPlain, "wordValuesPublished": exposed.count,
      "securePassphrasePlaintext": fieldsPublishPlain, "rawValuesRetained": false,
      "screenshotsTaken": false, "productPolicyChanged": false,
    ]
    tap(identifier: "vault.action.back")
    wait(identifier: "vault.screen.settings")
    XCTAssertFalse(first.exists || confirmation.exists)
    let attachment = XCTAttachment(data: try JSONSerialization.data(withJSONObject: receipt),
                                   uniformTypeIdentifier: "public.json")
    attachment.name = "sensitive-accessibility-baseline.json"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  func testPassphraseWalletNativeFlowLockAndBackgroundWithoutCaptures() throws {
    restorePublicFixtureForPassphraseTest()
    waitForLockedHome()
    let baseName = selectedWalletName()
    let baseVaultID = selectedVaultID()
    func unlockAfterBackground() {
      let credential = element(identifier: "vault.screen.credential")
      if !credential.waitForExistence(timeout: 3) {
        let recheck = element(identifier: "vault.settings.recheck")
        let lockFailure = element(identifier: "vault.screen.wallet_lock_failure")
        print("VAULT_HIDDEN_CLOSE_RESUME credential=\(credential.exists) recheck=\(recheck.exists) lockFailure=\(lockFailure.exists) waiting=\(element(identifier: "vault.screen.wallet_entry_waiting").exists) home=\(element(identifier: "vault.screen.home").exists)")
        XCTAssertFalse(lockFailure.exists, "Confirmed Lock must not latch a permanent cleanup fault")
        if recheck.exists { tap(identifier: "vault.settings.recheck") }
      }
      unlockPublicFixtureWithPIN("123456")
    }
    func openHidden(returnHome: Bool = true) {
      openSettings()
      tap(identifier: "vault.passphrase.entry")
      wait(identifier: "vault.screen.extra_word")
      fillFlutterExtraWordFixture()
      tap(identifier: "vault.extraWord.submit")
      waitForExtraWordVaultSettings()
      guard returnHome else { return }
      tap(identifier: "vault.action.back")
      waitForPassphraseHome(baseVaultID: baseVaultID)
    }
    openHidden(returnHome: false)
    tap(identifier: "vault.settings.lock_wallet")
    waitForStandalonePIN()
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
    app.activate()
    unlockAfterBackground()
    waitForLockedHome()
    XCTAssertEqual(selectedWalletName(), baseName)
    XCTAssertEqual(selectedVaultID(), baseVaultID)
    openHidden()
    openSettings()
    tap(identifier: "vault.settings.lock_wallet")
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
    app.activate()
    unlockAfterBackground()
    waitForLockedHome()
    openHidden()
    openSettings()
    tap(identifier: "vault.settings.auto_lock")
    tap(identifier: "vault.settings.auto_lock.immediately")
    tap(identifier: "vault.action.back")
    tap(identifier: "vault.action.back")
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
    app.activate()
    unlockAfterBackground()
    waitForLockedHome()
    openHidden()
  }

  func testPassphraseWalletNativeFlowAccountViewingOnly() throws {
    XCTAssertNil(twoAppNamespace)
    XCTAssertFalse(multipleRecipient || independentBatch)
    restorePublicFixtureForPassphraseTest()
    waitForLockedHome()
    let baseWalletName = selectedWalletName()
    let baseVaultID = selectedVaultID()

    tap(identifier: "vault.home.connect_wallet")
    tapAccountExportButton(credential: .pin("123456"))
    XCTAssertTrue((1...6).contains(captureAccountQrFrames(attachmentPrefix: "viewing-only-base")))
    recordDesignScreen("account-metadata-public-base")
    tap(identifier: "vault.account_export.hide")
    waitForLockedHome()

    openSettings()
    tap(identifier: "vault.passphrase.entry")
    wait(identifier: "vault.screen.extra_word")
    fillFlutterExtraWordFixture()
    tap(identifier: "vault.extraWord.submit")
    waitForExtraWordVaultSettings()
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
    tap(identifier: "vault.action.back")
    waitForPassphraseHome(baseVaultID: baseVaultID)

    tap(identifier: "vault.home.connect_wallet")
    tapAccountExportButton(credential: .pin("123456"))
    XCTAssertTrue((1...6).contains(captureAccountQrFrames(attachmentPrefix: "viewing-only-hidden")))
    recordDesignScreen("account-metadata-public-hidden")
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) ||
                  app.state == .runningBackgroundSuspended)
    app.activate()
    // A short background closes the hidden vault and its account QR at once.
    // Auto-lock grace keeps only the base vault, so Home needs no PIN.
    waitForLockedHome()
    XCTAssertFalse(element(identifier: "vault.screen.account_qr").exists)
    XCTAssertEqual(selectedWalletName(), baseWalletName, "Home must show the base vault")
    XCTAssertEqual(selectedVaultID(), baseVaultID, "Home must show the base vault")
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)

    tap(identifier: "vault.home.connect_wallet")
    waitForScreen(identifier: "vault.screen.account_export", expectedText: "Connect Vizor Wallet")
    XCTAssertFalse(element("To Vizor Wallet").exists)
    tapAccountExportButton(credential: .pin("123456"))
    tap(identifier: "vault.account_export.hide")
    waitForLockedHome()
  }

  func testPassphraseWalletNativeFlow() throws {
    XCTAssertNil(twoAppNamespace)
    XCTAssertFalse(multipleRecipient || independentBatch)
    restorePublicFixtureForPassphraseTest()
    let baseWalletName = selectedWalletName()
    let baseVaultID = selectedVaultID()
    capturePassphraseEvidence("restored")

    openSettings()
    tap(identifier: "vault.passphrase.entry")
    wait(identifier: "vault.screen.extra_word")
    recordDesignScreen("passphrase-overlay-light.png")

    let first = element(identifier: "vault.extraWord.primary")
    let confirmation = element(identifier: "vault.extraWord.confirmation")
    XCTAssertTrue(first.waitForExistence(timeout: 10))
    XCTAssertTrue(confirmation.exists)
    rejectMismatchedExtraWords()
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
    capturePassphraseEvidence("mismatch")

    XCTAssertTrue(first.waitForExistence(timeout: 10))
    fillFlutterExtraWordFixture()
    tap(identifier: "vault.extraWord.submit")
    waitForExtraWordVaultSettings()
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
    capturePassphraseEvidence("opened")

    tap(identifier: "vault.action.back")
    waitForPassphraseHome(baseVaultID: baseVaultID)
    passphraseWalletName = selectedWalletName()
    tap(identifier: "vault.home.connect_wallet")
    tapAccountExportButton(credential: .pin("123456"))
    let accountQrFrames = captureAccountQrFrames(attachmentPrefix: "passphrase-account")
    XCTAssertTrue((1...6).contains(accountQrFrames))
    capturePassphraseEvidence("account")
    tap(identifier: "vault.account_export.hide")
    waitForPassphraseHome(baseVaultID: baseVaultID)

    openSettings()
    tap(identifier: "vault.passphrase.entry")
    wait("Return to \(baseWalletName)?")
    let returnAction = app.buttons["Return"]
    XCTAssertTrue(returnAction.waitForExistence(timeout: 5) && returnAction.isHittable)
    returnAction.tap()
    XCTAssertTrue(returnAction.waitForNonExistence(timeout: 15))
    waitForScreen(identifier: "vault.screen.settings", expectedText: "Settings")
    XCTAssertTrue(waitForStableAction(identifier: "vault.passphrase.entry"))
    let openHidden = element(identifier: "vault.passphrase.entry")
    XCTAssertTrue(openHidden.isEnabled && openHidden.isHittable)
    XCTAssertTrue(element(identifier: "vault.screen.settings").frame.contains(openHidden.frame))
    capturePassphraseEvidence("closed")
    tap(identifier: "vault.action.back")
    waitForLockedHome()
    XCTAssertEqual(selectedWalletName(), baseWalletName)
    XCTAssertEqual(selectedVaultID(), baseVaultID)
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)

    try recordPublicDesignReceipt([
      "schema": "vault.ios-passphrase-ui.v1",
      "syntheticOnly": true,
      "systemAuthenticationExercised": false,
      "passphraseFixture": "public Unicode fixture with preserved surrounding spaces",
      "passphraseInput": "committed through the actual focused Flutter UIKit input responder by the excluded public-fixture actor",
      "accountQrFrames": accountQrFrames,
      "viewportPoints": ["width": Double(app.frame.width), "height": Double(app.frame.height)],
      "cases": [
        "mismatchBeforeAuthentication", "flutterInputConnectionPublicFixture",
        "openWithoutAuthentication", "selectedAccountQr", "freshCorrelationClose",
        "baseWarmReturn",
      ],
    ], name: "passphrase-ui.json")
  }

  func testPassphraseOverlayVisualOnly() {
    prepareCanonicalSigningRoundWallet()
    openSettings()
    tap(identifier: "vault.passphrase.entry")
    wait("Open with extra word")
    XCTAssertTrue(element("Your 24 words and an extra word open another vault. The extra word isn't saved, and a typo opens an empty vault. It closes when you leave the app.").exists)
    XCTAssertFalse(element("Any extra word opens a vault. A typo opens an empty one.").exists)
    let first = element(identifier: "vault.extraWord.primary")
    XCTAssertTrue(first.waitForExistence(timeout: 10))
    let open = element(identifier: "vault.extraWord.submit")
    XCTAssertFalse(open.isEnabled)
    recordDesignScreen("fidelity-passphrase-form.png")
    first.tap()
    tapPublicFixtureKeyboardText("public probe")
    XCTAssertFalse(open.isEnabled)
    let confirmation = element(identifier: "vault.extraWord.confirmation")
    confirmation.tap()
    tapPublicFixtureKeyboardText("public probe")
    XCTAssertTrue(open.isEnabled)
    for _ in 0..<4 where !open.isHittable { app.swipeUp() }
    XCTAssertTrue(open.isHittable)
    XCTAssertTrue(element(identifier: "vault.action.back").exists)
    recordDesignScreen("passphrase-overlay-visual.png")
    if !element(identifier: "vault.action.back").isHittable { app.swipeUp() }
    XCTAssertTrue(element(identifier: "vault.action.back").isHittable)
    element(identifier: "vault.action.back").tap()
    // Ordinary Flutter Back restores the retained Settings page.
    wait(identifier: "vault.screen.settings")
    let entry = element(identifier: "vault.passphrase.entry")
    XCTAssertTrue(entry.waitForExistence(timeout: 10))
    XCTAssertTrue(entry.isHittable)
    XCTAssertFalse(element(identifier: "vault.extraWord.primary").exists)
    XCTAssertFalse(element("Hidden vault opened.").exists)
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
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
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")
    recordDesignScreen("vault-welcome.png")
    restoreFixture(captureDesign: true)
    if !includeExpandedSigning {
      basicRecoveryCheckpoint("initialRestore")
      app.terminate()
      app.launchArguments = [
        "--vault-app-e2e", "--vault-welcome-flow-e2e", "--vault-basic-recovery-e2e",
        "--vault-presentation-preferences-e2e", "--vault-presentation-resume",
      ]
      launchOnFixtureNetwork()
      waitForStandalonePIN()
      basicRecoveryCheckpoint("coldPending")
      authenticate("Allow")
      waitForLockedHome()
      basicRecoveryCheckpoint("coldHome")
    }
    tap(identifier: "vault.home.connect_wallet")
    tapAccountExportButton(credential: .pin("123456"))
    if !includeExpandedSigning {
      captureAccountQrFrames(attachmentPrefix: "app-account")
    }
    tap(identifier: "vault.account_export.hide")
    waitForLockedHome()
    if !includeExpandedSigning { basicRecoveryCheckpoint("accountHidden") }
    if includeExpandedSigning {
      for _ in 0..<6 { app.swipeDown() }
      tap(identifier: "vault.action.scan_request")
      allowCameraIfPrompted()
      if independentBatch {
        waitForScreen(identifier: "vault.screen.review", expectedText: "Review transactions")
        recordDesignScreen("vault-independent-review-top.png")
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
            capturePrefix: "vault-independent-transaction-\(index + 1)"
          )
        }
        holdApproval(capture: "vault-independent-review-approval.png")
        authenticate("Allow")
        waitForScreen(identifier: "vault.screen.response", expectedText: "Signed response")
        captureExpandedResponse(profile: "independent-transaction-batch")
        tap(identifier: "vault.response.done")
        waitForScreen(identifier: "vault.screen.response", expectedText: "Signed locally")
        tap(identifier: "vault.action.close")
        assertCleanUsableHomeAfterDone()
        waitForLockedHome()
        return
      }
      waitForScreen(identifier: "vault.screen.review", expectedText: "Review recipients")
      recordDesignScreen("vault-multiple-review-top.png")
      verifyTransactionValueFlow(
        multipleRecipientFlow(), capturePrefix: "vault-multiple"
      )
      holdApproval(capture: "vault-multiple-review-approval.png")
      authenticate("Allow")
      waitForScreen(identifier: "vault.screen.response", expectedText: "Signed response")
      captureExpandedResponse(profile: "multiple-recipient")
      tap(identifier: "vault.response.done")
      waitForScreen(identifier: "vault.screen.response", expectedText: "Signed locally")
      tap(identifier: "vault.action.close")
      assertCleanUsableHomeAfterDone()
      waitForLockedHome()
      return
    }
    let walletName = selectedWalletName()
    let addressesURL = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "receive-addresses", withExtension: "json"))
    let fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: addressesURL)) as! [String: Any]
    let cases = fixture["cases"] as! [[String: String]]
    for (index, name) in ["rotated_external", "rotated_external", "internal_change", "other_account"].enumerated() {
      tap(identifier: "vault.action.scan_request")
      allowCameraIfPrompted()
      let title = name == "rotated_external" ? "This address belongs to \(walletName)" :
        name == "internal_change" ? "This is a change address" : "Address not confirmed"
      wait(title)
      let address = spokenAddress(cases.first { $0["name"] == name }!["address"]!)
      reveal(address)
      XCTAssertEqual(element(address).label, address)
      if name == "rotated_external" { reveal(walletName) }
      reveal("Shielded")
      XCTAssertFalse(element("\(walletName) · Zcash testnet").exists)
      if name != "rotated_external" {
        XCTAssertFalse(element("This address belongs to \(walletName)").exists)
      }
      // The public adapter intentionally repeats the external case. Capture
      // its second presentation so attachment names remain unique.
      if index > 0 {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "app-address-\(name).png"
        screenshot.lifetime = .keepAlways
        add(screenshot)
      }
      tap(identifier: "vault.response.hide_home")
      waitForLockedHome()
      observeUnifiedExit()
      XCTAssertFalse(element("Checked address").exists)
    }
    basicRecoveryCheckpoint("addresses")
    openSettings()
    tap(identifier: "vault.phrase.entry")
    authenticate("Deny")
    waitForScreen(identifier: "vault.screen.settings", expectedText: "Settings")
    assertBasicPrivateDisclosureAbsent()
    basicRecoveryCheckpoint("phraseCancelled")
    var pageCounts: [Int] = []
    tap(identifier: "vault.phrase.entry")
    wait("Enter your PIN")
    wait(identifier: "vault.credential.pin.key.1")
    enterFlowMotionPIN("654321")
    wait("That PIN didn’t open a vault.")
    assertBasicPrivateDisclosureAbsent()
    basicRecoveryCheckpoint("phraseWrong")
    authenticate("Allow")
    wait("Your secret passphrase")
    assertFlutterWordDisplay()
    let positions = app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier BEGINSWITH %@", "vault.wordDisplay.position."))
    XCTAssertEqual(positions.count, 24)
    pageCounts.append(positions.count)
    let bounds = app.frame
    let cells = (1...24).map { index -> [CGFloat] in
      let cell = element(identifier: "vault.wordDisplay.position.\(index)").frame
      XCTAssertTrue(bounds.contains(cell) && !cell.isEmpty)
      return [(cell.minX - bounds.minX) / bounds.width, (cell.minY - bounds.minY) / bounds.height,
              cell.width / bounds.width, cell.height / bounds.height]
    }
    let grid = XCTAttachment(data: try JSONEncoder().encode(cells), uniformTypeIdentifier: "public.json")
    grid.name = "app-phrase-cells.json"; grid.lifetime = .keepAlways; add(grid)
    XCTAssertEqual(app.textFields.count, 0); XCTAssertEqual(app.textViews.count, 0)
    let screenshot = XCTAttachment(screenshot: app.screenshot())
    screenshot.name = "app-phrase-view.png"; screenshot.lifetime = .keepAlways; add(screenshot)
    tap(identifier: "vault.wordDisplay.done")
    XCTAssertTrue(element(identifier: "vault.wordDisplay.position.1").waitForNonExistence(timeout: 10))
    waitForScreen(identifier: "vault.screen.settings", expectedText: "Settings")
    XCTAssertFalse(element("Secret passphrase").exists)
    XCTAssertFalse(element(identifier: "vault.wordDisplay.position.1").exists)
    assertBasicPrivateDisclosureAbsent()
    basicRecoveryCheckpoint("phraseDone")
    tap(identifier: "vault.phrase.entry")
    authenticate("Allow")
    wait("Your secret passphrase"); tap(identifier: "vault.wordDisplay.close")
    XCTAssertTrue(element(identifier: "vault.wordDisplay.position.1").waitForNonExistence(timeout: 10))
    waitForScreen(identifier: "vault.screen.settings", expectedText: "Settings")
    XCTAssertFalse(element(identifier: "vault.wordDisplay.position.1").exists)
    assertBasicPrivateDisclosureAbsent()
    basicRecoveryCheckpoint("phraseClosed")
    tap(identifier: "vault.phrase.entry")
    authenticate("Allow")
    wait("Your secret passphrase")
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
    app.activate()
    waitForScreen(identifier: "vault.screen.settings", expectedText: "Settings")
    assertBasicPrivateDisclosureAbsent()
    XCTAssertFalse(element("Secret passphrase").exists)
    basicRecoveryCheckpoint("phraseInterrupted")
    let phraseCases = try JSONSerialization.data(withJSONObject: ["syntheticOnly": true,
      "cases": ["credentialBack", "wrongPIN", "allWords", "hide", "background"], "wordCounts": pageCounts], options: [.sortedKeys])
    let record = XCTAttachment(data: phraseCases, uniformTypeIdentifier: "public.json")
    record.name = "app-phrase-cases.json"; record.lifetime = .keepAlways; add(record)
    reveal(identifier: "vault.phrase.entry"); XCTAssertEqual(element(identifier: "vault.phrase.entry").label, "Show secret passphrase")
    openRemoval()
    XCTAssertTrue(element(identifier: "vault.retirement.approve").isEnabled)
    let removalScreenshot = XCTAttachment(screenshot: app.screenshot())
    removalScreenshot.name = "app-retirement-confirm.png"; removalScreenshot.lifetime = .keepAlways; add(removalScreenshot)
    // Public consent belongs to Flutter; keeping the vault never launches auth.
    tap(identifier: "vault.retirement.keep")
    basicRecoveryCheckpoint("keep")
    reveal(identifier: "vault.phrase.entry"); XCTAssertEqual(element(identifier: "vault.phrase.entry").label, "Show secret passphrase")
    openRemoval()
    slideToApprove(identifier: "vault.retirement.approve")
    waitForCredentialExit()
    XCTAssertFalse(element(identifier: "vault.screen.retirement").isHittable)
    exitCredential()
    wait(identifier: "vault.screen.retirement")
    wait(identifier: "vault.retirement.approve")
    XCTAssertTrue(waitForStableAction(identifier: "vault.retirement.approve"))
    XCTAssertTrue(element(identifier: "vault.retirement.approve").isEnabled &&
                  element(identifier: "vault.retirement.approve").isHittable)
    XCTAssertTrue(element(identifier: "vault.screen.retirement").frame.contains(
      element(identifier: "vault.retirement.approve").frame))
    XCTAssertFalse(credentialExitIsAvailable)
    XCTAssertFalse(element("Removal cancelled. This vault is still on this phone.").exists)
    basicRecoveryCheckpoint("removeBack")
    // Retrying consent creates a fresh credential operation; Back must settle
    // its own cancelled receipt without a protected read or removal.
    slideToApprove(identifier: "vault.retirement.approve")
    waitForCredentialExit()
    exitCredential()
    wait(identifier: "vault.screen.retirement")
    wait(identifier: "vault.retirement.approve")
    XCTAssertTrue(waitForStableAction(identifier: "vault.retirement.approve"))
    XCTAssertTrue(element(identifier: "vault.retirement.approve").isEnabled &&
                  element(identifier: "vault.retirement.approve").isHittable)
    XCTAssertTrue(element(identifier: "vault.screen.retirement").frame.contains(
      element(identifier: "vault.retirement.approve").frame))
    XCTAssertFalse(credentialExitIsAvailable)
    XCTAssertFalse(element("Removal cancelled. This vault is still on this phone.").exists)
    basicRecoveryCheckpoint("removeBackRetry")
    tap(identifier: "vault.retirement.keep")
    reveal(identifier: "vault.phrase.entry")
    // Complete healthy retirement and a genuine cold empty entry first.
    openRemoval()
    slideToApprove(identifier: "vault.retirement.approve")
    authenticate("Allow")
    wait("Vault removed")
    wait("Close Vizor Vault and open it again.")
    basicRecoveryCheckpoint("removed")
    app.terminate()
    launchOnFixtureNetwork()
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")
    basicRecoveryCheckpoint("emptyPending")
    restoreFixture()
    basicRecoveryCheckpoint("restored")
    openSettings()
    basicRecoveryCheckpoint("faultInjected")
    tap(identifier: "vault.phrase.entry")
    wait("Enter your PIN")
    wait(identifier: "vault.credential.pin.key.1")
    basicRecoveryCheckpoint("faultPending")
    authenticate("Allow")
    assertBasicCustodyCorruptSurface()
    basicRecoveryCheckpoint("fault")
    XCTAssertFalse(element("Secret passphrase").exists)
    XCTAssertFalse(element("Check again").exists)
    XCTAssertFalse(element("Set up new vault").exists)
    XCTAssertFalse(element("Restore from secret passphrase").exists)
    let faultScreenshot = XCTAttachment(screenshot: app.screenshot())
    faultScreenshot.name = "app-custody-fault-view.png"; faultScreenshot.lifetime = .keepAlways; add(faultScreenshot)
    tap(identifier: "vault.recovery.steps"); wait("2. Restore on another offline phone")
    assertBasicPrivateDisclosureAbsent()
    tap(identifier: "vault.recovery.exposure"); wait("1. Create a fresh wallet")
    assertBasicPrivateDisclosureAbsent()
    basicRecoveryCheckpoint("guide")
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
    app.activate(); wait("1. Create a fresh wallet")
    assertBasicPrivateDisclosureAbsent()
    basicRecoveryCheckpoint("guideBackground")
    tap(identifier: "vault.setup.back_to_check"); assertBasicCustodyCorruptSurface()
    basicRecoveryCheckpoint("faultBack")
    XCTAssertFalse(element("Check again").exists)
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
    app.activate(); assertBasicCustodyCorruptSurface()
    basicRecoveryCheckpoint("faultBackground")
    app.terminate()
    launchOnFixtureNetwork()
    waitForStandalonePIN()
    basicRecoveryCheckpoint("coldFaultPending")
    authenticate("Allow")
    assertBasicCustodyCorruptSurface()
    basicRecoveryCheckpoint("coldFault")
    let faultCases = try JSONSerialization.data(withJSONObject: ["schema": "vault.ios-custody-fault-ui.v2",
      "expectedNativeCode": "vault_custody_corrupt", "classificationSource": "flutterCorruptSurface",
      "syntheticOnly": true, "fault": "corrupt", "custodyRetained": true,
      "cases": ["protectedRead", "blocked", "noPublicRetry", "deviceFaultGuide", "exposureGuide", "background", "back", "coldRelaunch"]], options: [.sortedKeys])
    let faultRecord = XCTAttachment(data: faultCases, uniformTypeIdentifier: "public.json")
    faultRecord.name = "app-custody-fault-cases.json"; faultRecord.lifetime = .keepAlways; add(faultRecord)
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
    let retirementCases = try JSONSerialization.data(withJSONObject: ["schema": "vault.ios-retirement-app.v2", "syntheticOnly": true,
      "cases": ["flutterConsent", "keepBeforeApproval", "credentialBack", "credentialBackRetry",
        "healthyVault", "freshEmptyAfterRemoval", "freshRestore", "corruptDocumentPreserved"]], options: [.sortedKeys])
    let retirementRecord = XCTAttachment(data: retirementCases, uniformTypeIdentifier: "public.json")
    retirementRecord.name = "app-retirement-cases.json"; retirementRecord.lifetime = .keepAlways; add(retirementRecord)
  }

  private func basicRecoveryCheckpoint(_ step: String) {
    let name = "com.keplr.vizor.vault.basic-recovery-e2e." + step
    let written = DarwinSignal(test: self, name: name + ".written")
    DarwinSignal.post(name)
    wait(for: [written.expectation], timeout: 10)
  }

  private func assertBasicPrivateDisclosureAbsent() {
    XCTAssertEqual(app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier BEGINSWITH %@", "vault.wordDisplay.position.")).count, 0)
    XCTAssertEqual(app.descendants(matching: .any).matching(
      NSPredicate(format: "label BEGINSWITH %@", "Account QR frame ")).count, 0)
    XCTAssertFalse(element(identifier: "vault.wordDisplay.done").exists)
    XCTAssertFalse(element(identifier: "vault.wordDisplay.close").exists)
    XCTAssertFalse(element("To Vizor Wallet").exists)
    XCTAssertEqual(app.textFields.count, 0)
    XCTAssertEqual(app.secureTextFields.count, 0)
    XCTAssertEqual(app.textViews.count, 0)
  }

  private func assertBasicCustodyCorruptSurface() {
    // This is the real Flutter classification surface. No native reply or
    // public failure receipt is injected by the adapter.
    let title = "Your wallet data didn't pass its check"
    let headings = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title))
    guard headings.firstMatch.waitForExistence(timeout: 15) else {
      if element("Enter a vault's PIN").exists {
        XCTFail("Document authentication returned to standalone unlock instead of the corrupt wallet result")
      } else {
        XCTFail("Missing exact corrupt wallet accessibility heading")
      }
      return
    }
    XCTAssertEqual(headings.count, 1)
    wait("Keep your secret passphrase before continuing.")
    assertBasicPrivateDisclosureAbsent()
    XCTAssertFalse(element(identifier: "vault.screen.credential").exists)
    let steps = element(identifier: "vault.recovery.steps")
    XCTAssertTrue(steps.exists && steps.isEnabled && steps.isHittable)
    XCTAssertEqual(steps.label, "Review recovery steps")
    for identifier in ["vault.wordDisplay.position.1", "vault.wordDisplay.done",
                       "vault.wordDisplay.close", "vault.recovery.input.word",
                       "vault.account_export.hide", "vault.qr.frame"] {
      XCTAssertFalse(element(identifier: identifier).exists)
    }
    XCTAssertEqual(app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier BEGINSWITH %@", "vault.wordDisplay.position.")).count, 0)
    XCTAssertEqual(app.textFields.count, 0)
    XCTAssertEqual(app.secureTextFields.count, 0)
    XCTAssertEqual(app.textViews.count, 0)
    XCTAssertFalse(element("To Vizor Wallet").exists)
    XCTAssertFalse(element("Check again").exists)
    XCTAssertFalse(element("Set up new vault").exists)
    XCTAssertFalse(element("Restore from secret passphrase").exists)
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
  }

  private func openSettings() {
    tap(identifier: "vault.settings.entry")
  }

  func testFlowMotionReview() throws {
    let flow = flowMotionCaptureFlow
    if isPasswordPhraseMotionCapture {
      restoreFixture(deferFixtureNetworkSelection: true, setupPassword: "Password1!")
    } else if flow != "1" {
      restoreFlowMotionWallet(pin: "123456", selectTestnet: flow == "6")
    }
    switch flow {
    case "1": try runFlowMotionCreation(flow: flow)
    case "2": runFlowMotionCorrectUnlock(flow: flow)
    case "3": runFlowMotionIncorrectUnlock(flow: flow)
    case "4": runFlowMotionLockAndReopen(flow: flow)
    case "5": runFlowMotionAddWallet(flow: flow)
    case "6": runFlowMotionSigning(flow: flow)
    case "7": runFlowMotionRecoveryWords(flow: flow)
    case "8": runFlowMotionRemoval(flow: flow)
    case "9": runFlowMotionWalletCapacity(flow: flow)
    case "10": runFlowMotionCustomHome(flow: flow)
    case "11": runFlowMotionAdditionAuthority(flow: flow)
    default: preconditionFailure("Invalid flow-motion selection")
    }
  }

  private func runFlowMotionCreation(flow: String) throws {
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")
    awaitFlowMotionRecorder(flow: flow)
    flowMotionEvent("welcome-ready")
    flowMotionEvent("create-action-start")
    openSetupPreparation(entryIdentifier: "vault.setup.create")
    flowMotionEvent("create-entered")
    flowMotionEvent("prepare-actions-start")
    runSetupReadinessCheck(expectedAction: "Create Wallet")
    if isGroup1FlowMotionCapture {
      if isGroup1AfterCapture {
        wait("This phone is ready to be a Vault")
        flowMotionCaptureCheckpoint("protection-assessed")
      } else {
        wait("Readiness check result")
        flowMotionCaptureCheckpoint("protection-unassessed")
      }
      awaitFlowMotionRecorderStop(flow: flow)
      return
    }
    flowMotionEvent("native-create-action-start")
    tap(identifier: "vault.setup.create")
    waitForScreen(identifier: "vault.screen.setup_lock", expectedText: "How do you want to unlock Vizor Vault?")
    tap(identifier: "vault.setup.lock.method.pin")
    tap(identifier: "vault.setup.lock.continue")
    wait("Set a PIN")
    flowMotionEvent("set-pin-ready")
    flowMotionEvent("set-pin-action-start")
    enterFlowMotionPIN("123456")
    wait("Confirm PIN")
    flowMotionEvent("repeat-pin-ready")
    if isWalkthroughFlowMotionCapture {
      flowMotionEvent("confirmation-back-action-start")
      exitCredential()
      wait("Set a PIN")
      flowMotionEvent("confirmation-back-to-set")
      enterFlowMotionPIN("123456")
      wait("Confirm PIN")
      flowMotionEvent("repeat-pin-wrong-action-start")
      enterFlowMotionPIN("654321")
      wait("Set a PIN")
      flowMotionEvent("confirmation-mismatch-returned-to-set")
      flowMotionEvent("set-pin-retry-action-start")
      enterFlowMotionPIN("123456")
      wait("Confirm PIN")
      flowMotionEvent("repeat-pin-retry-ready")
    }
    flowMotionEvent("repeat-pin-action-start")
    enterFlowMotionPIN("123456")
    waitForPublicBackupIntroduction()
    tap(identifier: "vault.setup.backup.reveal_words")
    assertFlutterWordDisplay()
    flowMotionEvent("public-words-ready")
    flowMotionEvent("backup-written-action-start")
    tap(identifier: "vault.wordDisplay.continue")
    for position in 1...24 {
      reveal("Select word \(position)")
      chooseQuizOption(1, expectedRound: position)
    }
    flowMotionEvent("confirmation-action-start")
    wait("Backup confirmed")
    flowMotionEvent("synthetic-public-backup-confirmed")
    flowMotionEvent("save-action-start")
    tap(identifier: "vault.setup.backup.save")
    waitForFlowMotionHome()
    flowMotionEvent("home-ready")
    awaitFlowMotionRecorderStop(flow: flow)
  }

  private func receiveAddressDockFrames() throws -> (check: CGRect, done: CGRect, doneButton: XCUIElement) {
    XCTAssertTrue(waitForStableAction(identifier: "vault.home.check_receive_address"))
    let check = try XCTUnwrap(resolvedAction(
      identifier: "vault.home.check_receive_address",
      ownerScreen: "vault.screen.receive_address", requireButton: true))
    let bounds = element(identifier: "vault.screen.receive_address").frame
    let candidates = app.buttons.matching(NSPredicate(format: "label == %@", "Done"))
      .allElementsBoundByIndex.filter { button in
        guard button.exists && button.isEnabled else { return false }
        let frame = button.frame
        return !frame.isEmpty && !frame.isNull && !frame.isInfinite &&
          bounds.contains(frame) && app.frame.contains(frame) && button.isHittable
      }
    XCTAssertEqual(candidates.count, 1, "Receive must have exactly one usable Done button")
    let done = try XCTUnwrap(candidates.count == 1 ? candidates.first : nil)
    XCTAssertLessThanOrEqual(check.frame.maxY, done.frame.minY,
      "Check an address must stay above Done")
    return (check.frame, done.frame, done)
  }

  private func assertNativeEntryPresentationRetired() {
    for identifier in ["vault.screen.wallet_entry_waiting", "vault.screen.credential",
                       "vault.credential.password.primary"] {
      XCTAssertFalse(element(identifier: identifier).exists, "Entry surface remains: \(identifier)")
    }
    XCTAssertFalse(app.staticTexts.matching(
      NSPredicate(format: "label BEGINSWITH %@", "Finishing on this phone…")).firstMatch.exists)
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
  }

  private func assertCurrentUsableHomeAfterEntry() {
    XCTAssertTrue(waitForStableAction(identifier: "vault.action.scan_request"))
    assertCleanUsableHomeAfterDone()
    assertNativeEntryPresentationRetired()
  }

  private func exerciseSlowSettingsEdgeBack() {
    reveal(identifier: "vault.settings.lock_wallet")
    let width = app.frame.width
    XCTAssertGreaterThan(width, 160)
    let edgeX: CGFloat = 8
    let start = app.coordinate(withNormalizedOffset: CGVector(dx: edgeX / width, dy: 0.5))
    let shortEnd = app.coordinate(withNormalizedOffset:
      CGVector(dx: (edgeX + 32) / width, dy: 0.5))
    start.press(forDuration: 0.05, thenDragTo: shortEnd,
      withVelocity: .slow, thenHoldForDuration: 0.2)
    waitForScreen(identifier: "vault.screen.settings", expectedText: "Settings")
    XCTAssertTrue(element(identifier: "vault.settings.lock_wallet").isHittable)
    let longEnd = app.coordinate(withNormalizedOffset:
      CGVector(dx: (edgeX + 96) / width, dy: 0.5))
    start.press(forDuration: 0.05, thenDragTo: longEnd,
      withVelocity: .slow, thenHoldForDuration: 0.2)
    waitForFlowMotionHome()
    assertCurrentUsableHomeAfterEntry()
    // Preserve the original Settings -> Lock -> real PIN continuation.
    openSettings()
    waitForScreen(identifier: "vault.screen.settings", expectedText: "Settings")
  }

  private func runFlowMotionCorrectUnlock(flow: String) {
    lockFlowMotionWallet()
    awaitFlowMotionRecorder(flow: flow)
    flowMotionEvent("unlock-ready")
    flowMotionEvent("unlock-pin-action-start")
    enterFlowMotionPIN("123456")
    waitForFlowMotionHome()
    assertCurrentUsableHomeAfterEntry()
    flowMotionEvent("home-ready")
    awaitFlowMotionRecorderStop(flow: flow)
  }

  private func runFlowMotionIncorrectUnlock(flow: String) {
    lockFlowMotionWallet()
    awaitFlowMotionRecorder(flow: flow)
    flowMotionEvent("unlock-ready")
    for attempt in 1...6 {
      flowMotionEvent("incorrect-pin-\(attempt)-action-start")
      enterFlowMotionPIN("000000")
      if attempt == 6 {
        XCTAssertTrue(waitForFlowMotionPinDisabled())
        flowMotionEvent("incorrect-pin-6-delay")
        break
      }
      if !waitForFlowMotionPinReady() {
        flowMotionEvent("incorrect-pin-\(attempt)-delay-stalled")
        break
      }
      flowMotionEvent("incorrect-pin-\(attempt)")
    }
    awaitFlowMotionRecorderStop(flow: flow)
  }

  private func runFlowMotionLockAndReopen(flow: String) {
    awaitFlowMotionRecorder(flow: flow)
    assertCurrentUsableHomeAfterEntry()
    flowMotionEvent("home-ready")
    flowMotionEvent("open-settings-action-start")
    openSettings()
    let settings = "vault.screen.settings"
    waitForScreen(identifier: settings, expectedText: "Settings")
    exerciseSlowSettingsEdgeBack()
    reveal(identifier: "vault.settings.lock_wallet")
    XCTAssertTrue(element(identifier: "vault.settings.lock_wallet").isHittable)
    flowMotionEvent("settings-ready")
    flowMotionEvent("lock-wallet-action-start")
    tap(identifier: "vault.settings.lock_wallet")
    waitForStandalonePIN()
    flowMotionEvent("locked")
    flowMotionEvent("reopen-pin-action-start")
    enterFlowMotionPIN("123456")
    waitForFlowMotionHome()
    assertCurrentUsableHomeAfterEntry()
    flowMotionEvent("home-reopened")
    awaitFlowMotionRecorderStop(flow: flow)
  }

  private func runFlowMotionAddWallet(flow: String) {
    awaitFlowMotionRecorder(flow: flow)
    flowMotionEvent("home-ready")
    flowMotionEvent("first-add-action-start")
    openSettings()
    tap(identifier: "vault.settings.add_wallet")
    wait("Add more vaults")
    flowMotionEvent("add-wallet-ready")
    let back = app.buttons["Back"]
    XCTAssertTrue(back.waitForExistence(timeout: 10) && back.isHittable)
    flowMotionEvent("add-back-action-start")
    back.tap()
    waitForScreen(identifier: "vault.screen.settings", expectedText: "Settings")
    XCTAssertFalse(element(identifier: "native.wallet.pin.back").exists)
    flowMotionEvent("add-wallet-back-settings")
    flowMotionEvent("second-add-action-start")
    openAdditionWelcome()
    flowMotionEvent("second-add-ready")
    restoreFlowMotionWallet(pin: "654321", selectTestnet: false, recordEvents: true, additionalVault: true)
    flowMotionEvent("second-wallet-home")
    awaitFlowMotionRecorderStop(flow: flow)
  }

  private func runFlowMotionSigning(flow: String) {
    awaitFlowMotionRecorder(flow: flow)
    flowMotionEvent("home-ready")
    let captureDensity = ProcessInfo.processInfo.environment["VAULT_FLOW_CAPTURE_QR_DENSITY"] == "1"
    if captureDensity {
      tap(identifier: "vault.home.connect_wallet")
      tapAccountExportButton(credential: .pin("123456"))
      captureFlowMotionQrDensities(surface: "account", counts: [1, 2, 4])
      tap(identifier: "vault.account_export.hide")
      waitForFlowMotionHome()
    }
    flowMotionEvent("scan-request-action-start")
    tap(identifier: "vault.action.scan_request")
    allowCameraIfPrompted()
    waitForScreen(identifier: "vault.screen.review", expectedText: "Review payment")
    flowMotionEvent("review-ready")
    flowMotionEvent("approve-slide-action-start")
    slideToApprove(identifier: "vault.review.approve")
    flowMotionEvent("signing-pin-action-start")
    enterSigningPIN(
      isWalkthroughFlowMotionCapture ? "000000" : "123456",
      expectedPrompt: 1, headline: signingHeadline(totalLeaving: 210_000, fee: 10_000))
    if isWalkthroughFlowMotionCapture {
      XCTAssertTrue(waitForFlowMotionPinReady())
      flowMotionEvent("signing-pin-wrong")
      flowMotionEvent("signing-pin-retry-action-start")
      enterFlowMotionPIN("123456")
    }
    flowMotionEvent("signing-pin-entered")
    waitForScreen(identifier: "vault.screen.response", expectedText: "Show to Vizor Wallet")
    waitForQrFrame(identifierPrefix: "vault.qr.response.frame.")
    flowMotionEvent("response-qr-ready")
    if captureDensity {
      captureFlowMotionQrDensities(surface: "response", counts: [1, 2, 3])
    }
    flowMotionEvent("done-action-start")
    finishResponseToHome()
    waitForFlowMotionHome()
    flowMotionEvent("done-home")
    awaitFlowMotionRecorderStop(flow: flow)
  }

  private func runFlowMotionRecoveryWords(flow: String) {
    awaitFlowMotionRecorder(flow: flow)
    flowMotionEvent("home-ready")
    flowMotionEvent("open-settings-action-start")
    openSettings()
    var walkthroughReturn: (profile: String, phraseFrame: CGRect)?
    flowMotionEvent("view-phrase-action-start")
    if isWalkthroughFlowMotionCapture {
      waitForScreen(identifier: "vault.screen.settings", expectedText: "Settings")
      let profile = element(identifier: "vault.settings.name").label
      XCTAssertFalse(profile.contains("Couldn't load"))
      XCTAssertFalse(profile.contains("Image unavailable"))
      reveal(identifier: "vault.phrase.entry")
      let phraseEntry = element(identifier: "vault.phrase.entry")
      walkthroughReturn = (profile, phraseEntry.frame)
      flowMotionCaptureCheckpoint("settings-before-credential")
      phraseEntry.tap()
    } else {
      tap(identifier: "vault.phrase.entry")
    }
    waitForScreen(identifier: "vault.screen.credential",
                  expectedText: isPasswordPhraseMotionCapture ? "Enter your password" : "Enter your PIN")
    flowMotionEvent("phrase-pin-action-start")
    if isWalkthroughFlowMotionCapture {
      if !isPasswordPhraseMotionCapture { prepareSelectedWalletPIN(expectedPrompt: 1) }
      flowMotionCaptureCheckpoint("phrase-credential-ready")
      flowMotionEvent("phrase-pin-back-action-start")
      exitCredential()
      waitForScreen(identifier: "vault.screen.settings", expectedText: "Settings")
      guard let expected = walkthroughReturn else {
        XCTFail("Walkthrough Settings baseline was not recorded")
        return
      }
      let returnedPhraseEntry = element(identifier: "vault.phrase.entry")
      XCTAssertTrue(returnedPhraseEntry.exists && returnedPhraseEntry.isHittable)
      XCTAssertEqual(
        returnedPhraseEntry.frame.minY, expected.phraseFrame.minY, accuracy: 1)
      flowMotionEvent("phrase-pin-cancelled-to-settings")
      reveal(identifier: "vault.settings.name")
      XCTAssertEqual(element(identifier: "vault.settings.name").label, expected.profile)
      XCTAssertFalse(element("Viewing stopped").exists)
      awaitFlowMotionRecorderStop(flow: flow)
      return
    }
    enterSelectedWalletPIN(expectedPrompt: 1)
    waitForScreen(identifier: "vault.native.phrase.screen", expectedText: "Your Secret Passphrase")
    XCTAssertEqual(
      readNativeWordGrid(identifierNamespace: "vault.native.phrase.word", expectedPublic: true),
      [String](repeating: "abandon", count: 23) + ["art"])
    flowMotionEvent("public-recovery-words-ready")
    flowMotionEvent("phrase-close-action-start")
    tap(identifier: "vault.native.phrase.close")
    waitForScreen(identifier: "vault.screen.settings", expectedText: "Settings")
    flowMotionEvent("phrase-closed")
    awaitFlowMotionRecorderStop(flow: flow)
  }

  private func runFlowMotionRemoval(flow: String) {
    awaitFlowMotionRecorder(flow: flow)
    assertCurrentUsableHomeAfterEntry()
    flowMotionEvent("home-ready")
    flowMotionEvent("open-settings-action-start")
    openSettings()
    flowMotionEvent("remove-wallet-action-start")
    tap(identifier: "vault.retirement.entry")
    flowMotionEvent("remove-slide-action-start")
    slideToApprove(identifier: "vault.retirement.approve")
    flowMotionEvent("remove-pin-action-start")
    enterSelectedWalletPIN(expectedPrompt: 1, title: "Enter this vault’s PIN")
    wait("Vault removed")
    assertNativeEntryPresentationRetired()
    flowMotionEvent("wallet-removed")
    awaitFlowMotionRecorderStop(flow: flow)
  }

  private func runFlowMotionWalletCapacity(flow: String) {
    precondition(isGroup1FlowMotionCapture)
    for pin in ["234567", "345678", "456789", "567890"] {
      openSettings()
      openAdditionWelcome()
      restoreFlowMotionWallet(pin: pin, selectTestnet: false, additionalVault: true)
    }

    awaitFlowMotionRecorder(flow: flow)
    flowMotionEvent("five-wallet-home-ready")
    openSettings()
    openAdditionWelcome()
    flowMotionEvent("full-welcome-ready")

    flowMotionEvent("full-create-action-start")
    tap(identifier: "vault.setup.create")
    if isGroup1AfterCapture {
      wait("Can’t add a vault")
      flowMotionCaptureCheckpoint("full-create-refused")
      let done = app.buttons["Done"]
      XCTAssertTrue(done.waitForExistence(timeout: 10) && done.isHittable)
      done.tap()
      waitForScreen(identifier: "vault.screen.settings", expectedText: "Settings")
      openAdditionWelcome()
      flowMotionEvent("full-restore-action-start")
      tap(identifier: "vault.setup.restore")
      wait("Can’t add a vault")
      flowMotionCaptureCheckpoint("full-restore-refused")
      awaitFlowMotionRecorderStop(flow: flow)
      return
    }
    continueSetupPreparationAfterEntry(additionalVault: true)
    flowMotionCaptureCheckpoint("full-create-prepare")
    tap(identifier: "vault.action.back")
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")

    flowMotionEvent("full-restore-action-start")
    launchRecoveryFromWelcome(
      entryIdentifier: "vault.setup.restore",
      expectedAction: "Import Wallet", additionalVault: true
    )
    wait("Enter your secret passphrase")
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
    flowMotionCaptureCheckpoint("full-restore-word-entry")
    awaitFlowMotionRecorderStop(flow: flow)
  }

  private func runFlowMotionAdditionAuthority(flow: String) {
    awaitFlowMotionRecorder(flow: flow)
    flowMotionEvent("home-ready")
    openSettings()
    waitForScreen(identifier: "vault.screen.settings", expectedText: "Settings")
    flowMotionEvent("addition-welcome-action-start")
    openAdditionWelcome()
    flowMotionEvent("addition-welcome-open")
    // Welcome exposes its existing public Back button without a task-row ID.
    let welcomeBack = app.buttons.matching(NSPredicate(format: "label == %@", "Back"))
    XCTAssertEqual(welcomeBack.count, 1)
    XCTAssertTrue(welcomeBack.firstMatch.isHittable)
    welcomeBack.firstMatch.tap()
    wait("Add more vaults")
    tap(identifier: "vault.action.back")
    waitForScreen(identifier: "vault.screen.settings", expectedText: "Settings")
    XCTAssertFalse(element(identifier: "native.wallet.pin.back").exists)
    flowMotionEvent("addition-back-settings")
    openAdditionWelcome()
    flowMotionEvent("addition-create-transfer-start")
    openSetupPreparation(entryIdentifier: "vault.setup.create", additionalVault: true)
    flowMotionEvent("addition-prepare-ready")
    runSetupReadinessCheck(expectedAction: "Create Wallet")
    wait("This phone is ready to be a Vault")
    flowMotionEvent("addition-native-create-start")
    tap(identifier: "vault.setup.create")
    enterSetupPIN("234567")
    wait("Your secret passphrase")
    flowMotionEvent("addition-native-create-ready")
    tap(identifier: "vault.native.recovery.cancel")
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")
    XCTAssertFalse(element(identifier: "native.wallet.pin.back").exists)
    flowMotionEvent("addition-create-cancel-welcome")
    tap(identifier: "vault.action.back")
    waitForStandalonePIN()
    flowMotionEvent("addition-create-cancel-pin")
    enterFlowMotionPIN("123456")
    waitForFlowMotionHome()
    openSettings()
    openAdditionWelcome()
    flowMotionEvent("addition-restore-transfer-start")
    launchRecoveryFromWelcome(
      entryIdentifier: "vault.setup.restore",
      expectedAction: "Import Wallet", pin: "234567", additionalVault: true
    )
    wait("Enter your secret passphrase")
    flowMotionEvent("addition-native-restore-ready")
    tap(identifier: "vault.action.back")
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")
    XCTAssertFalse(element(identifier: "native.wallet.pin.back").exists)
    flowMotionEvent("addition-restore-cancel-welcome")
    tap(identifier: "vault.action.back")
    waitForStandalonePIN()
    flowMotionEvent("addition-restore-cancel-pin")
    awaitFlowMotionRecorderStop(flow: flow)
  }

  private func runFlowMotionCustomHome(flow: String) {
    precondition(isGroup1FlowMotionCapture)
    openSettings()
    tap(identifier: "vault.settings.name")
    let input = textField(identifier: "vault.settings.name.input")
    XCTAssertTrue(input.waitForExistence(timeout: 10))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
    input.tap()
    input.typeText("Public signer")
    tap(identifier: "vault.settings.name.save")
    wait("Public signer")

    tap(identifier: "vault.settings.profile_image")
    tap(identifier: "vault.settings.profile_image.option.02")
    tap(identifier: "vault.settings.profile_image.save")
    waitForScreen(identifier: "vault.screen.settings", expectedText: "Settings")
    XCTAssertEqual(
      element(identifier: "vault.settings.profile_image").value as? String,
      "Profile 02")

    tap(identifier: "vault.settings.lock_wallet")
    waitForStandalonePIN()
    awaitFlowMotionRecorder(flow: flow)
    flowMotionEvent("custom-home-unlock-ready")
    flowMotionEvent("custom-home-pin-action-start")
    enterFlowMotionPIN("123456")
    flowMotionEvent("custom-home-pin-entered")
    waitForFlowMotionHome()
    wait("Public signer")
    flowMotionCaptureCheckpoint("custom-home-settled")
    awaitFlowMotionRecorderStop(flow: flow)
  }

  private func restoreFlowMotionWallet(
    pin: String,
    selectTestnet: Bool,
    recordEvents: Bool = false,
    additionalVault: Bool = false
  ) {
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")
    if recordEvents { flowMotionEvent("second-restore-action-start") }
    launchRecoveryFromWelcome(
      entryIdentifier: "vault.setup.restore",
      expectedAction: "Import Wallet", pin: pin, additionalVault: additionalVault
    )
    wait("Enter your secret passphrase")
    for position in 0..<24 { enterRecoveryWord(position == 23 ? "art" : "abandon") }
    wait("All 24 words entered.")
    XCTAssertFalse(element(identifier: "vault.recovery.input.word").exists)
    if recordEvents { flowMotionEvent("second-restore-confirm-action-start") }
    tap(identifier: "vault.recovery.input.continue")
    waitForFlowMotionHome()
    if selectTestnet { selectFixtureNetworkAfterWalletReady(pin: pin) }
  }

  private func lockFlowMotionWallet() {
    openSettings()
    tap(identifier: "vault.settings.lock_wallet")
    waitForStandalonePIN()
  }

  private func waitForFlowMotionHome() {
    wait(identifier: "vault.screen.home")
    dismissHomeIntroduction()
    reveal(identifier: "vault.action.scan_request")
    XCTAssertTrue(element(identifier: "vault.action.scan_request").isHittable)
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
  }

  private func waitForFlowMotionLabelPrefix(_ prefix: String) {
    let item = app.descendants(matching: .any).matching(
      NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    XCTAssertTrue(item.waitForExistence(timeout: 15), "Missing flow-motion label prefix: \(prefix)")
  }

  private func waitForFlowMotionPinReady() -> Bool {
    let deadline = Date().addingTimeInterval(120)
    while Date() < deadline {
      let zero = self.element(identifier: "vault.credential.pin.key.0")
      if zero.exists && zero.isEnabled && zero.isHittable { return true }
      RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    return false
  }

  private func waitForFlowMotionPinDisabled() -> Bool {
    let deadline = Date().addingTimeInterval(5)
    var disabledSince: Date?
    while Date() < deadline {
      let now = Date()
      let zero = self.element(identifier: "vault.credential.pin.key.0")
      if zero.exists && !zero.isEnabled {
        disabledSince = disabledSince ?? now
        if now.timeIntervalSince(disabledSince!) >= 2 { return true }
      } else {
        disabledSince = nil
      }
      RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    let zero = self.element(identifier: "vault.credential.pin.key.0")
    print("VAULT_FLOW_PIN_DIAGNOSTIC " +
      "zero=\(zero.exists)/\(zero.isEnabled)/\(zero.isHittable)")
    return false
  }

  private func captureFlowMotionQrDensities(surface: String, counts: [Int]) {
    let fallback = app.buttons["Scan not working?"]
    for (level, count) in counts.enumerated() {
      if level > 0 {
        XCTAssertTrue(fallback.waitForExistence(timeout: 5))
        fallback.tap()
      }
      waitForQrFrame(identifierPrefix: "vault.qr.\(surface).frame.")
      if count > 1 {
        let part = app.staticTexts.matching(
          NSPredicate(format: "label BEGINSWITH 'Part ' AND label ENDSWITH %@", " of \(count)"))
        XCTAssertTrue(part.firstMatch.waitForExistence(timeout: 5))
      }
      flowMotionCaptureCheckpoint("density-\(surface)-\(level)")
    }
    XCTAssertFalse(fallback.exists)
  }

  private func awaitFlowMotionRecorder(flow: String) {
    publishFlowMotionControl("ready", values: ["flow": flow])
    print("VAULT_FLOW_CAPTURE_READY flow=\(flow) run=\(flowMotionCaptureRunId) " +
      "uptime=\(ProcessInfo.processInfo.systemUptime)")
    XCTAssertTrue(waitForFlowMotionControl("go"))
  }

  private func flowMotionEvent(_ name: String) {
    flowMotionEventIndex += 1
    publishFlowMotionControl(
      String(format: "event-%03d", flowMotionEventIndex), values: ["name": name])
    print("VAULT_FLOW_CAPTURE_EVENT name=\(name) " +
      "uptime=\(ProcessInfo.processInfo.systemUptime)")
  }

  private func flowMotionCaptureCheckpoint(_ name: String) {
    flowMotionEvent(name)
    XCTAssertTrue(waitForFlowMotionControl("captured-" + name))
  }

  private func awaitFlowMotionRecorderStop(flow: String) {
    publishFlowMotionControl("stop-ready", values: ["flow": flow])
    print("VAULT_FLOW_CAPTURE_STOP_READY flow=\(flow) " +
      "uptime=\(ProcessInfo.processInfo.systemUptime)")
    XCTAssertTrue(waitForFlowMotionControl("stopped"))
  }

  private var flowMotionControlDirectory: URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("flow-motion", isDirectory: true)
      .appendingPathComponent(flowMotionCaptureRunId, isDirectory: true)
  }

  private func publishFlowMotionControl(
    _ name: String,
    values: [String: String]
  ) {
    let manager = FileManager.default
    try! manager.createDirectory(
      at: flowMotionControlDirectory, withIntermediateDirectories: true)
    var record = values
    record["runId"] = flowMotionCaptureRunId
    record["theme"] = flowMotionCaptureTheme
    record["simulatorUptime"] = String(ProcessInfo.processInfo.systemUptime)
    let data = try! JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
    try! data.write(
      to: flowMotionControlDirectory.appendingPathComponent(name + ".json"),
      options: [.atomic])
  }

  private func waitForFlowMotionControl(_ name: String) -> Bool {
    let path = flowMotionControlDirectory.appendingPathComponent(name + ".json").path
    let deadline = Date().addingTimeInterval(60)
    while Date() < deadline {
      if FileManager.default.fileExists(atPath: path) { return true }
      RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    return false
  }

  private func enterFlowMotionPIN(_ pin: String) {
    for digit in pin {
      let key = element(identifier: "vault.credential.pin.key.\(digit)")
      XCTAssertTrue(key.exists && key.isEnabled && key.isHittable)
      key.tap()
    }
  }

  private func unlockPublicFixtureWithPIN(_ pin: String) {
    waitForStandalonePIN()
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
    enterFlowMotionPIN(pin)
  }

  /// Generated provenance, the native editor, backup challenge, commit,
  /// restart and account export are all exercised through the real paths.
  func testSuccessfulCreationModeRestartAndRestore() throws {
    XCTAssertNil(twoAppNamespace)
    XCTAssertFalse(multipleRecipient || independentBatch)
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")
    let env = ProcessInfo.processInfo.environment
    try createAndCompleteQuiz(
      runId: try XCTUnwrap(env["VAULT_IOS_CREATION_RUN_ID"]),
      method: "testSuccessfulCreationModeRestartAndRestore"
    )
    wait("Backup confirmed"); tap(identifier: "vault.setup.backup.save")
    waitForLockedHome()
    XCTAssertFalse(element("Secret passphrase").exists)
    let createdQrFrames = captureCreationModeAccount("created", credential: .pin("123456"))

    app.terminate()
    app.launchArguments = ["--vault-app-e2e", "--vault-welcome-flow-e2e", "--vault-unified-scan-supplement", "--vault-create-mode-e2e", "--vault-create-mode-resume"]
    launchOnFixtureNetwork()
    authenticate("Allow")
    waitForLockedHome()
    XCTAssertFalse(element("Vizor Vault").exists)
    let restartedQrFrames = captureCreationModeAccount("restarted", credential: .pin("123456"))

    // Remove the generated fixture, then restore the accepted public account
    // through the actual recovery text field and single completion action.
    openSettings(); removeFixture()
    restoreFixture()
    let restoredWalletName = selectedWalletName()
    let restoredQrFrames = captureCreationModeAccount("restored", credential: .pin("123456"))
    tap(identifier: "vault.home.show_my_address")
    tap(identifier: "vault.home.check_receive_address")
    allowCameraIfPrompted()
    wait("This address belongs to \(restoredWalletName)")
    let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "receive-addresses", withExtension: "json"))
    let fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: source)) as! [String: Any]
    let cases = fixture["cases"] as! [[String: String]]
    reveal(spokenAddress(try XCTUnwrap(cases.first { $0["name"] == "rotated_external" }?["address"])))
    tap(identifier: "vault.response.hide_home"); waitForLockedHome()
    let receipt = try JSONSerialization.data(withJSONObject: [
      "schema": "vault.ios-create-mode-ui.v1", "syntheticCustodyOnly": true,
      "productionCreateExercised": true, "wordCounts": [24],
      "challengePositions": Array(1...24),
      "accountQrFrameCounts": [createdQrFrames, restartedQrFrames, restoredQrFrames],
      "cases": ["createModeReveal", "allRecoveryWords", "backupConfirmation", "protectedCommit", "accountQr",
        "processRestart", "protectedAccountQrAfterRestart", "removePublicFixture",
        "restoreEditReturn", "restorePublicAccount", "rotatedAddressOwnership"],
    ], options: [.sortedKeys])
    let attachment = XCTAttachment(data: receipt, uniformTypeIdentifier: "public.json")
    attachment.name = "creation-mode-ui.json"; attachment.lifetime = .keepAlways; add(attachment)
  }

  @discardableResult
  private func captureCreationModeAccount(
    _ stage: String, credential: AccountExportCredential
  ) -> Int {
    tap(identifier: "vault.home.connect_wallet")
    tapAccountExportButton(credential: credential)
    let frames = captureAccountQrFrames(attachmentPrefix: "creation-\(stage)-account", indexed: true)
    tap(identifier: "vault.account_export.hide"); waitForLockedHome()
    return frames
  }

  @discardableResult
  private func captureAccountQrFrames(attachmentPrefix: String, indexed: Bool = false) -> Int {
    waitForQrFrame(identifierPrefix: "vault.qr.account.frame.")
    func position() -> (Int, Int)? {
      let expression = try! NSRegularExpression(
        pattern: #"^Account QR frame ([1-9][0-9]?) of ([1-9][0-9]?)\. Scan with Vizor Wallet\.$"#
      )
      let label = qrFrame(identifierPrefix: "vault.qr.account.frame.").label
      let range = NSRange(label.startIndex..<label.endIndex, in: label)
      guard let match = expression.firstMatch(in: label, range: range),
            let first = Range(match.range(at: 1), in: label),
            let second = Range(match.range(at: 2), in: label) else { return nil }
      return (Int(label[first])!, Int(label[second])!)
    }
    guard let initial = position(), (1...6).contains(initial.1),
          (1...initial.1).contains(initial.0) else {
      XCTFail("Missing bounded account QR frame position")
      return 0
    }
    let count = initial.1
    // Opening help changes density. Sample the original cycle without touching
    // playback; the host decoder indexes pixels and verifies every fragment.
    XCTAssertTrue(element("Scan not working?").exists)
    XCTAssertFalse(element(identifier: "vault.qr.pause").exists)
    let window = Double(count) * 0.5 * 2 + 2
    let deadline = Date().addingTimeInterval(window)
    var samples = 0
    if indexed {
      // Creation compares one raster per index across independent launches.
      // Accept a sample only while the same label brackets the screenshot.
      var captured = Set<Int>()
      while captured.count < count && Date() < deadline && samples < 80 {
        samples += 1
        guard let (index, total) = position(), total == count, (1...count).contains(index) else {
          XCTFail("Invalid creation account QR position")
          return 0
        }
        if captured.contains(index) {
          RunLoop.current.run(until: Date().addingTimeInterval(0.05))
          continue
        }
        let screenshot = app.screenshot()
        guard let after = position(), after.0 == index, after.1 == count else { continue }
        let capture = XCTAttachment(screenshot: screenshot)
        capture.name = "\(attachmentPrefix)-sample-\(index).png"
        capture.lifetime = .keepAlways
        add(capture)
        captured.insert(index)
      }
      XCTAssertEqual(captured, Set(1...count))
      return count
    }
    var observed = Set([initial.0])
    repeat {
      guard let (index, total) = position(), total == count, (1...count).contains(index) else {
        XCTFail("Account autoplay exposed an invalid frame label")
        return 0
      }
      observed.insert(index)
      let capture = XCTAttachment(screenshot: app.screenshot())
      samples += 1
      capture.name = "\(attachmentPrefix)-sample-\(samples).png"
      capture.lifetime = .keepAlways
      add(capture)
      if count == 1 { break }
      RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    } while Date() < deadline && samples < 80
    XCTAssertEqual(observed, Set(1...count))
    XCTAssertTrue(count == 1 ? samples == 1 : samples > 1)
    let receipt = try! JSONSerialization.data(withJSONObject: [
      "schema": "vault.ios-account-qr-captures.v1",
      "frameCount": count, "sampleCount": samples,
    ], options: [.sortedKeys])
    let captureRecord = XCTAttachment(data: receipt, uniformTypeIdentifier: "public.json")
    captureRecord.name = "\(attachmentPrefix)-capture.json"
    captureRecord.lifetime = .keepAlways
    add(captureRecord)
    return count
  }

  private func capturePassphraseEvidence(_ phase: String) {
    let prefix = "com.keplr.vizor.vault.passphrase-e2e.capture-\(phase)"
    let written = DarwinSignal(test: self, name: prefix + "-written")
    DarwinSignal.post(prefix)
    wait(for: [written.expectation], timeout: 10)
  }

  private func restorePublicFixtureForPassphraseTest() {
    let identifier = "vault.screen.welcome"
    wait(identifier: identifier)
    let screen = element(identifier: identifier)
    XCTAssertTrue(screen.isEnabled)
    let windows = app.windows.allElementsBoundByIndex.filter { window in
      window.exists && window.descendants(matching: .any).matching(
        NSPredicate(format: "identifier == %@", identifier)).count == 1
    }
    XCTAssertEqual(windows.count, 1)
    guard let window = windows.first else { return }
    let titles = window.staticTexts.matching(NSPredicate(format: "label == %@", "Vizor Vault"))
      .allElementsBoundByIndex.filter { title in
        let frame = title.frame
        return title.exists && !frame.isEmpty && !frame.isNull && !frame.isInfinite &&
          screen.frame.contains(frame) && window.frame.contains(frame) && app.frame.contains(frame)
      }
    XCTAssertEqual(titles.count, 1, "Welcome needs one visible title in its owned window")
    guard let restore = resolvedAction(identifier: "vault.setup.restore", ownerScreen: identifier,
                                       requireButton: true) else {
      XCTFail("The active Welcome screen needs its actionable Restore button"); return
    }
    XCTAssertEqual(restore.label, "Restore from secret passphrase")
    restoreFixture()
  }

  private func waitForExtraWordVaultSettings() {
    let submit = app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier == %@", "vault.extraWord.submit")).firstMatch
    XCTAssertTrue(submit.waitForNonExistence(timeout: 15))
    wait(identifier: "vault.screen.settings")
  }

  /// Home names no mode: an extra-word vault shows its own derived name and ID.
  private func waitForPassphraseHome(baseVaultID: String) {
    wait(identifier: "vault.screen.home")
    XCTAssertTrue(element(identifier: "vault.action.scan_request").isHittable)
    assertGeneratedWalletName(selectedWalletName())
    let switched = expectation(for: NSPredicate { _, _ in
      self.selectedVaultID() != baseVaultID
    }, evaluatedWith: app)
    wait(for: [switched], timeout: 10)
    XCTAssertNotEqual(selectedVaultID(), baseVaultID)
    XCTAssertFalse(element("Hidden vault").exists)
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
  }

  func testMainnetSurfacesLight() { captureMainnetSurfaces() }
  func testMainnetSurfacesDark() { captureMainnetSurfaces() }

  func testTestnetSwitchRequiresCredentialAndCancelRetainsMainnet() {
    func toggleTestnet() {
      reveal(identifier: "vault.settings.testnet")
      // Hittable semantics can be published while the preceding swipe is still
      // decelerating. A tap then only stops scrolling instead of toggling.
      RunLoop.current.run(until: Date().addingTimeInterval(1))
      let deadline = Date().addingTimeInterval(10)
      var resolved = identifiedSettingsSwitch(identifier: "vault.settings.testnet")
      while resolved == nil && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        resolved = identifiedSettingsSwitch(identifier: "vault.settings.testnet")
      }
      guard let control = resolved else {
        let role = element(identifier: "vault.settings.testnet")
        print("Testnet role: exists=\(role.exists), enabled=\(role.isEnabled), hittable=\(role.isHittable), frame=\(role.frame), app=\(app.frame)")
        recordDesignScreen("testnet-switch-unavailable.png")
        XCTFail("Testnet must have one enabled Settings switch"); return
      }
      // The merged switch spans the row. Use its row tap, which reaches the
      // same callback without entering the track's directional drag recognizer.
      print("Testnet value before row tap: \(control.value as? String ?? "unknown")")
      control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }
    // The excluded capture adapter supplies the fixed public restored seed and
    // quiz. Network authorization itself uses the production credential owner.
    openSetupPreparation(entryIdentifier: "vault.setup.create")
    runSetupReadinessCheck(expectedAction: "Create Wallet")
    tap(identifier: "vault.setup.create")
    enterSetupPIN("123456")
    waitForPublicBackupIntroduction()
    tap(identifier: "vault.setup.backup.reveal_words")
    assertFlutterWordDisplay()
    tap(identifier: "vault.wordDisplay.continue")
    for position in 1...24 {
      reveal("Select word \(position)")
      chooseQuizOption(1, expectedRound: position)
    }
    wait("Backup confirmed")
    tap(identifier: "vault.setup.backup.save")
    waitForLockedHome(selectFixtureNetwork: false)
    openSettings()
    reveal(identifier: "vault.settings.testnet")
    toggleTestnet()
    wait("Enter your PIN")
    recordDesignScreen("testnet-enable-authorization-empty-pin.png")
    exitCredential()
    waitForScreen(identifier: "vault.screen.settings", expectedText: "Settings")
    reveal(identifier: "vault.settings.testnet")
    XCTAssertEqual(identifiedSettingsSwitch(identifier: "vault.settings.testnet")?.value as? String, "0")

    toggleTestnet()
    enterSelectedWalletPIN("123456", expectedPrompt: nil)
    waitForScreen(identifier: "vault.screen.settings", expectedText: "Settings")
    reveal(identifier: "vault.settings.testnet")
    XCTAssertEqual(identifiedSettingsSwitch(identifier: "vault.settings.testnet")?.value as? String, "1")

    recordDesignScreen("testnet-mainnet-before.png")
    print("VAULT_TESTNET_OFF_RECORDING_BEGIN")
    Thread.sleep(forTimeInterval: 1)
    toggleTestnet()
    XCTAssertFalse(element(identifier: "vault.credential.pin.key.1").exists)
    waitForScreen(identifier: "vault.screen.settings", expectedText: "Settings")
    reveal(identifier: "vault.settings.testnet")
    XCTAssertEqual(identifiedSettingsSwitch(identifier: "vault.settings.testnet")?.value as? String, "0")
    Thread.sleep(forTimeInterval: 1)
    print("VAULT_TESTNET_OFF_RECORDING_END")
    recordDesignScreen("testnet-mainnet-after.png")
  }

  private func captureMainnetSurfaces() {
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")
    XCTAssertFalse(element("Zcash testnet").exists)
    recordDesignScreen("mainnet-welcome.png")
    restoreFixture(deferFixtureNetworkSelection: true)
    XCTAssertFalse(element("Testnet").exists)
    recordDesignScreen("mainnet-home.png")

    openSettings()
    showSettingsTopForCapture()
    XCTAssertFalse(element("Network").exists)
    XCTAssertFalse(element("Testnet").exists)
    recordDesignScreen("mainnet-settings.png")
    tap(identifier: "vault.action.back")
    waitForLockedHome(selectFixtureNetwork: false)

    activateFixtureNetwork("testnet")
    XCTAssertFalse(element("Testnet").exists)
    tap(identifier: "vault.home.connect_wallet")
    tapAccountExportButton(credential: .pin("123456"))
    wait("Scan with Vizor Wallet")
    reveal("Zcash testnet")
    tap(identifier: "vault.account_export.hide")
    waitForLockedHome(selectFixtureNetwork: false)
  }

  func testSecurityLogLight() throws { try captureSecurityLog() }
  func testSecurityLogDark() throws { try captureSecurityLog() }

  private func captureSecurityLog() throws {
    let theme = try XCTUnwrap(restoreProgressCaptureTheme)
    restoreFixture(deferFixtureNetworkSelection: true)
    tap(identifier: "vault.settings.entry")
    wait(identifier: "vault.screen.settings")
    reveal("Security log")
    let row = element(identifier: "vault.settings.security_log")
    XCTAssertTrue(row.isHittable && row.isEnabled)
    recordDesignScreen("settings-ios-\(theme).png")
    tap(identifier: "vault.settings.security_log")
    wait(identifier: "vault.screen.security_log")
    wait("Vault restored")
    XCTAssertTrue(element("Local events only. No amounts or addresses stored.").exists)
    XCTAssertFalse(element("Vault removed").exists)
    XCTAssertFalse(element("Hidden vault opened").exists)
    recordDesignScreen("security-log-ios-\(theme).png")
  }

  func testRestoreProgressAndAccountLight() throws { try captureRestoreProgressAndAccount() }
  func testRestoreProgressAndAccountDark() throws { try captureRestoreProgressAndAccount() }

  private func captureRestoreProgressAndAccount() throws {
    let theme = try XCTUnwrap(restoreProgressCaptureTheme)
    restoreFixture(captureDesign: true, exerciseChecksumRestart: true, deferFixtureNetworkSelection: true)
    // Keep Mainnet selected so the start omission is due to origin.
    tap(identifier: "vault.home.connect_wallet")
    tapAccountExportButton(credential: .pin("123456"))
    wait("Scan with Vizor Wallet")
    XCTAssertFalse(app.staticTexts.matching(NSPredicate(
      format: "label BEGINSWITH %@", "Shared as block")).firstMatch.exists)
    recordDesignScreen("restored-account-\(theme).png")
    captureAccountQrFrames(attachmentPrefix: "restored-account-\(theme)-qr")
    tap(identifier: "vault.account_export.hide")
    waitForLockedHome(selectFixtureNetwork: false)
  }

  private func restoreFixture(
    captureDesign: Bool = false,
    exerciseChecksumRestart: Bool = false,
    deferFixtureNetworkSelection: Bool = false,
    readinessCaptureName: String? = nil,
    setupPassword: String? = nil,
    useSystemKeyboardKeys: Bool = false
  ) {
    openSetupPreparation(entryIdentifier: "vault.setup.restore")
    if captureDesign { recordDesignScreen("restore-prepare") }
    runSetupReadinessCheck(expectedAction: "Import Wallet")
    if let readinessCaptureName { recordDesignScreen(readinessCaptureName) }
    if captureDesign { recordDesignScreen("restore-readiness") }
    tap(identifier: "vault.setup.restore")
    if let setupPassword { enterSetupPassword(setupPassword, restoring: true) }
    else { enterSetupPIN("123456", capture: captureDesign) }
    wait("Enter your secret passphrase")
    if captureDesign { recordDesignScreen("vault-flutter-restore.png") }
    let keyboard = app.keyboards.firstMatch
    XCTAssertTrue(keyboard.exists || keyboard.waitForExistence(timeout: 10), "Restore must show the actual system keyboard")
    if exerciseChecksumRestart {
      for _ in 0..<24 { enterRecoveryWord("abandon", useSystemKeyboardKeys: useSystemKeyboardKeys) }
      wait("All 24 words entered.")
      tap(identifier: "vault.recovery.input.continue")
      wait("These words don't form a valid secret passphrase.")
      XCTAssertFalse(app.keyboards.firstMatch.exists)
      XCTAssertFalse(element(identifier: "vault.recovery.input.word").exists)
      if captureDesign { recordDesignScreen("restore-checksum-error") }
      XCTAssertEqual(element(identifier: "vault.recovery.input.restart").label, "Start over")
      tap(identifier: "vault.recovery.input.restart")
      XCTAssertTrue(keyboard.exists || keyboard.waitForExistence(timeout: 10))
      wait("Word 1 of 24")
      XCTAssertTrue(element(identifier: "vault.recovery.input.word").exists)
    }
    for position in 0..<24 {
      if position == 23 { XCTAssertTrue(app.keyboards.firstMatch.exists, "The actual keyboard was visible before word 24") }
      enterRecoveryWord(position == 23 ? "art" : "abandon", useSystemKeyboardKeys: useSystemKeyboardKeys)
    }
    wait("All 24 words entered.")
    XCTAssertFalse(element(identifier: "vault.recovery.input.word").exists)
    let keyboardHidden = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      !self.app.keyboards.firstMatch.exists
    }, object: nil)
    wait(for: [keyboardHidden], timeout: 10)
    XCTAssertFalse(element(identifier: "vault.native.recovery.word_input").exists)
    let restore = element(identifier: "vault.recovery.input.continue")
    XCTAssertTrue(restore.isHittable && restore.isEnabled)
    XCTAssertEqual(restore.label, "Continue")
    if captureDesign { recordDesignScreen("restore-all-entered") }
    tap(identifier: "vault.recovery.input.continue")
    if captureDesign {
      wait(identifier: "vault.screen.home")
      recordDesignScreen("restore-first-home")
    }
    waitForLockedHome(selectFixtureNetwork: !deferFixtureNetworkSelection)
    if captureDesign { recordDesignScreen("vault-persisted-home.png") }
  }

  private func openRemoval() {
    tap(identifier: "vault.retirement.entry")
    waitForScreen(identifier: "vault.screen.retirement", expectedText: "Remove this vault?")
    wait(identifier: "vault.retirement.approve")
    XCTAssertTrue(element(identifier: "vault.retirement.keep").isHittable)
  }
  private func removeFixture() {
    openRemoval()
    slideToApprove(identifier: "vault.retirement.approve")
    waitForCredentialExit()
    authenticate("Allow")
    wait("Vault removed")
    wait("Close Vizor Vault and open it again.")
    app.terminate()
    // A confirmed removal reaches the same terminal regardless of occupancy.
    // Only a cold relaunch may inspect the now-empty current document.
    launchOnFixtureNetwork()
    waitForScreen(identifier: "vault.screen.welcome", expectedText: "Vizor Vault")
  }

  private func assertFlutterWordDisplay() {
    for position in 1...24 {
      let item = element(identifier: "vault.wordDisplay.position.\(position)")
      XCTAssertTrue(item.waitForExistence(timeout: 10))
      XCTAssertEqual(item.label, "Word \(position)")
      XCTAssertTrue(item.value == nil || item.value as? String == "",
        "Flutter W exposes positions, never a word-bearing accessibility value")
    }
    XCTAssertFalse(element(identifier: "vault.native.recovery.screen").exists)
  }

  private func chooseQuizOption(_ slot: Int, expectedRound: Int? = nil, remainingWrongPicks: Int? = nil) {
    let ready = element(identifier: "vault.quizDisplay.ready")
    XCTAssertTrue(ready.waitForExistence(timeout: 10))
    tap(identifier: "vault.quizDisplay.option.\(slot)")
    if let expectedRound {
      if expectedRound == 24 { wait("Backup confirmed") }
      else { wait("Select word \(expectedRound + 1)") }
    } else if let remainingWrongPicks {
      if remainingWrongPicks == 0 { wait("Check your paper"); return }
      wait(remainingWrongPicks == 1 ? "1 wrong pick left" : "\(remainingWrongPicks) wrong picks left")
    }
    if expectedRound != 24 { XCTAssertTrue(ready.waitForExistence(timeout: 10)) }
  }

  private func readNativeWordGrid(
    labelPrefix: String = "Word",
    identifierNamespace: String = "vault.native.recovery.word",
    expectedPublic: Bool = false
  ) -> [String] {
    var result: [String] = []
    for position in 1...24 {
      let item = app.descendants(matching: .any)["\(identifierNamespace).\(position)"]
      guard item.exists,
            item.label == "\(labelPrefix) \(position)",
            let value = item.value as? String, !value.isEmpty,
            !expectedPublic || value == (position == 24 ? "art" : "abandon") else {
        failAfterConcealingUnverifiedPhrase(); return []
      }
      result.append(value)
    }
    return result
  }

  // Protected editors expose a public purpose, not an editable AX value.
  // Use actual OS keys without requiring XCTest text-field focus or reading input.
  private func tapPublicFixtureKeyboardText(_ text: String) {
    let keyboard = app.keyboards.firstMatch
    XCTAssertTrue(keyboard.exists || keyboard.waitForExistence(timeout: 10),
      "Protected fixture input must use the actual system keyboard")
    func press(_ key: XCUIElement) {
      XCTAssertTrue((key.exists || key.waitForExistence(timeout: 10)) && key.isEnabled && key.isHittable,
        "The actual system keyboard key must be ready")
      key.tap()
    }
    for character in text {
      let token = String(character)
      switch token {
      case XCUIKeyboardKey.delete.rawValue:
        press(keyboard.keys["delete"])
      case "\n":
        press(keyboard.buttons.matching(NSPredicate(
          format: "label ==[c] %@ OR label ==[c] %@", "next", "done")).firstMatch)
      case " ":
        press(keyboard.keys["space"])
      default:
        let key = keyboard.keys[token]
        if !key.exists {
          let letter = character.isLetter
          let lower = keyboard.keys[token.lowercased()]
          let upper = keyboard.keys[token.uppercased()]
          if !letter || (!lower.exists && !upper.exists) {
            press(keyboard.keys["more"])
          }
          if letter && !key.exists { press(keyboard.buttons["shift"]) }
        }
        press(key)
      }
    }
  }

  private func enterRecoveryWord(_ word: String, useSystemKeyboardKeys: Bool = false) {
    let position = app.descendants(matching: .any).matching(NSPredicate(
      format: "label MATCHES %@", "Word [0-9]+ of 24")).firstMatch
    XCTAssertTrue(position.exists || position.waitForExistence(timeout: 10))
    guard let ordinal = position.label.split(separator: " ").dropFirst().first.flatMap({ Int($0) }),
          (1...24).contains(ordinal) else {
      XCTFail("Recovery entry must expose only its current public word position")
      return
    }
    let keyboard = app.keyboards.firstMatch
    if ordinal == 1 || !keyboard.exists {
      let input = element(identifier: "vault.recovery.input.word")
      XCTAssertTrue(input.exists || input.waitForExistence(timeout: 10))
      input.tap()
      XCTAssertTrue(keyboard.exists || keyboard.waitForExistence(timeout: 10),
        "Protected fixture input must use the actual system keyboard")
    }
    // Use the real suggestion path for non-final "abandon" words outside the
    // full key-by-key ordinary gate case; word 24 keeps keys + Next everywhere.
    if !useSystemKeyboardKeys && word == "abandon" && ordinal < 24 {
      let suggestion = app.buttons["vault.recovery.input.suggestion.0"]
      // _accept clears _prefix before advancing, so slot 0 must be absent before "a".
      XCTAssertFalse(
        suggestion.exists,
        "Suggestion slot 0 must clear before typing the next word prefix"
      )
      tapPublicFixtureKeyboardText("a")
      XCTAssertTrue(
        (suggestion.exists || suggestion.waitForExistence(timeout: 10))
          && suggestion.isEnabled && suggestion.isHittable,
        "Suggestion slot 0 for 'a' (abandon) must be enabled and hittable"
      )
      suggestion.tap()
    } else {
      tapPublicFixtureKeyboardText(word + "\n")
    }
    wait(ordinal == 24 ? "All 24 words entered." : "Word \(ordinal + 1) of 24")
  }
  private func authenticate(_ action: String, timeout: TimeInterval = 15) {
    if welcomeFlow {
      XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
      let pin = element(identifier: "vault.credential.pin.key.1")
      XCTAssertTrue(pin.waitForExistence(timeout: timeout))
      if action == "Deny" { exitCredential(); return }
      XCTAssertEqual(action, "Allow", "Fault injection must use an explicit current-store test seam")
      enterFlowMotionPIN("123456")
      return
    }
    let alert = app.alerts["vault.test.auth.dialog"]
    XCTAssertTrue(alert.waitForExistence(timeout: timeout))
    alert.buttons[action].tap()
  }

  private func signingHeadline(totalLeaving: Int64, fee: Int64) -> String {
    XCTAssertGreaterThanOrEqual(totalLeaving, fee)
    return "To sign \(semanticAmount(totalLeaving))"
  }

  private func prepareSigningPIN(expectedPrompt: Int, headline: String) {
    prepareSelectedWalletPIN(expectedPrompt: expectedPrompt)
    XCTAssertTrue(element(identifier: "vault.screen.credential").exists)
    wait(headline)
    let evidence: [String: Any] = [
      "schema": "vault.ios-signing-credential-heading.v1",
      "promptOrdinal": expectedPrompt, "headline": headline,
      "currency": fixtureCurrencyUnit, "matchedActualPublicHeading": true,
      "observedBeforeInput": true,
    ]
    do {
      let data = try JSONSerialization.data(withJSONObject: evidence, options: [.sortedKeys])
      let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
      attachment.name = "credential-signing-heading-\(expectedPrompt).json"
      attachment.lifetime = .keepAlways
      add(attachment)
    } catch { XCTFail("Could not record public signing heading evidence") }
    // Only the public purpose/amount and an empty PIN form precede input.
    recordDesignScreen("credential-signing-heading-\(expectedPrompt).png")
  }

  private func enterSigningPIN(_ pin: String = "123456", expectedPrompt: Int, headline: String) {
    prepareSigningPIN(expectedPrompt: expectedPrompt, headline: headline)
    enterFlowMotionPIN(pin)
  }

  private func prepareSelectedWalletPIN(expectedPrompt: Int?, title: String = "Enter your PIN") {
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists,
      "Selected-wallet authorization must not use the synthetic OS-authentication alert")
    wait(title)
    guard let expectedPrompt else { return }
    selectedPINPromptCount += 1
    XCTAssertEqual(selectedPINPromptCount, expectedPrompt,
      "Each protected signing or phrase action must present exactly one fresh PIN prompt")
    if isCanonicalPairedTest,
       let namespace = ProcessInfo.processInfo.environment["VAULT_CANONICAL_PAIRED_NAMESPACE"] {
      DarwinSignal.post("com.keplr.vizor.vault.canonical-paired.\(namespace).selected-pin-presented")
    } else {
      DarwinSignal.post("com.keplr.vizor.vault.signing-round-e2e.selected-pin-presented")
    }
  }

  private func enterSelectedWalletPIN(
    _ pin: String = "123456",
    expectedPrompt: Int?,
    title: String = "Enter your PIN"
  ) {
    prepareSelectedWalletPIN(expectedPrompt: expectedPrompt, title: title)
    for digit in pin {
      let key = element(identifier: "vault.credential.pin.key.\(digit)")
      XCTAssertTrue(key.exists && key.isEnabled && key.isHittable)
      key.tap()
    }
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
      if app.alerts["vault.test.auth.dialog"].exists { return }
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

  private func qrFrame(identifierPrefix: String) -> XCUIElement {
    XCTAssertTrue(
      identifierPrefix == "vault.qr.account.frame." ||
        identifierPrefix == "vault.qr.response.frame.",
      "QR frame lookup requires a closed app-owned identifier prefix"
    )
    let candidates = app.images.matching(
      NSPredicate(format: "identifier BEGINSWITH %@", identifierPrefix)
    ).allElementsBoundByIndex.filter { candidate in
      guard candidate.exists else { return false }
      let frame = candidate.frame
      return !frame.isEmpty && !frame.isNull && !frame.isInfinite && app.frame.intersects(frame)
    }
    XCTAssertLessThanOrEqual(
      candidates.count, 1,
      "QR frame prefix must resolve to at most one visible frame: \(identifierPrefix)"
    )
    return candidates.first ?? app.images.matching(
      NSPredicate(format: "identifier BEGINSWITH %@", identifierPrefix)
    ).firstMatch
  }

  @discardableResult
  private func waitForQrFrame(identifierPrefix: String) -> XCUIElement {
    let deadline = Date().addingTimeInterval(15)
    while Date() < deadline {
      let frame = qrFrame(identifierPrefix: identifierPrefix)
      if frame.exists {
        let bounds = frame.frame
        if !bounds.isEmpty && !bounds.isNull && !bounds.isInfinite && app.frame.intersects(bounds) {
          return frame
        }
      }
      RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    XCTFail("Missing visible QR frame identifier prefix: \(identifierPrefix)")
    return qrFrame(identifierPrefix: identifierPrefix)
  }

  private func element(identifier: String) -> XCUIElement {
    let query = app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier == %@", identifier)
    )
    let visible = query.allElementsBoundByIndex.filter { candidate in
      guard candidate.exists else { return false }
      let frame = candidate.frame
      return !frame.isEmpty && !frame.isNull && !frame.isInfinite && app.frame.intersects(frame)
    }
    XCTAssertLessThanOrEqual(
      visible.count, 1,
      "Identifier must resolve to at most one visible app-owned element: \(identifier)"
    )
    return visible.first ?? query.firstMatch
  }
  // The fixed identifier names the unmodified Flutter input container. Select
  // its unique editable descendant without replacing EditableText semantics.
  private func textField(identifier: String) -> XCUIElement {
    wait(identifier: identifier)
    let owner = element(identifier: identifier)
    let fields = owner.elementType == .textField
      ? [owner]
      : owner.descendants(matching: .textField).allElementsBoundByIndex
    let visible = fields.filter { candidate in
      guard candidate.exists else { return false }
      let frame = candidate.frame
      return !frame.isEmpty && !frame.isNull && !frame.isInfinite && app.frame.intersects(frame)
    }
    XCTAssertEqual(visible.count, 1, "Input identifier must contain one visible text field: \(identifier)")
    guard visible.count == 1 else { return owner }
    XCTAssertTrue(visible[0].isEnabled && visible[0].isHittable,
      "Identified text field must remain editable: \(identifier)")
    return visible[0]
  }
  private func wait(_ label: String) {
    let target = element(label)
    guard target.exists || target.waitForExistence(timeout: 15) else {
      guard !hiddenCloseCaptureDisabled else { XCTFail("Missing public UI label: \(label)"); return }
      let screenshot = XCTAttachment(screenshot: app.screenshot())
      screenshot.name = "missing-public-ui-label.png"
      screenshot.lifetime = .keepAlways
      add(screenshot)
      let hierarchy = XCTAttachment(string: app.debugDescription)
      hierarchy.name = "missing-public-ui-label.txt"
      hierarchy.lifetime = .keepAlways
      add(hierarchy)
      if app.state == .runningForeground {
        let home = element(identifier: "vault.screen.home")
        let supportDetails = element(identifier: "vault.review.support_details")
        if home.exists, supportDetails.exists, supportDetails.isHittable {
          let homeLabel = home.label
          supportDetails.tap()
          RunLoop.current.run(until: Date().addingTimeInterval(0.5))
          let codes = app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Code: ")
          ).allElementsBoundByIndex.filter { $0.exists }.map(\.label)
          let supportLog = XCTAttachment(string: [
            "Missing label: \(label)",
            "Unexpected Home label: \(homeLabel)",
            "Support labels: \(codes.isEmpty ? "<missing>" : codes.joined(separator: ", "))",
          ].joined(separator: "\n"))
          supportLog.name = "unexpected-home-scan-failure-support.log"
          supportLog.lifetime = .keepAlways
          add(supportLog)
          let supportScreenshot = XCTAttachment(screenshot: app.screenshot())
          supportScreenshot.name = "unexpected-home-scan-failure-support.png"
          supportScreenshot.lifetime = .keepAlways
          add(supportScreenshot)
          let supportHierarchy = XCTAttachment(string: app.debugDescription)
          supportHierarchy.name = "unexpected-home-scan-failure-support.txt"
          supportHierarchy.lifetime = .keepAlways
          add(supportHierarchy)
        }
      }
      XCTFail("Missing public UI label: \(label)")
      return
    }
  }
  private func wait(identifier: String, requireEnabled: Bool = false) {
    let deadline = Date().addingTimeInterval(15)
    while Date() < deadline {
      let field = element(identifier: identifier)
      if field.exists {
        let frame = field.frame
        let inViewport = identifier.hasPrefix("vault.screen.")
          ? app.frame.contains(frame) : app.frame.intersects(frame)
        if !frame.isEmpty && !frame.isNull && !frame.isInfinite && inViewport &&
            (!requireEnabled || field.isEnabled) {
          return
        }
      }
      RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    if identifier == "vault.screen.review" { attachFirstScanProbe(reviewVisible: false) }
    if identifier == "vault.screen.review", name.contains("testCanonicalSigningRound") {
      // These tests restore the fixed public signing corpus. Keep the actual
      // stalled surface without inferring a scan, policy or accessibility fault.
      let screenshot = XCTAttachment(screenshot: app.screenshot())
      screenshot.name = "missing-public-signing-review.png"
      screenshot.lifetime = .keepAlways
      add(screenshot)
      let hierarchy = XCTAttachment(string: app.debugDescription)
      hierarchy.name = "missing-public-signing-review.txt"
      hierarchy.lifetime = .keepAlways
      add(hierarchy)
    }
    XCTFail(requireEnabled ? "Action never became enabled: \(identifier)" : "Missing UI identifier: \(identifier)")
  }
  private func showSettingsTopForCapture() {
    let identifier = "vault.screen.settings"
    wait(identifier: identifier)
    let title = app.staticTexts.matching(NSPredicate(format: "label == %@", "Settings")).firstMatch
    for _ in 0..<8 {
      if title.exists, !title.frame.isEmpty, app.frame.contains(title.frame), title.isHittable { break }
      app.swipeDown(velocity: .slow)
    }
    waitForScreen(identifier: identifier, expectedText: "Settings")
    XCTAssertNotNil(resolvedAction(identifier: "vault.action.back", ownerScreen: identifier),
                    "The active Settings screen must have its own enabled Back action")
  }

  private func waitForCredentialCopy(_ expectedText: String) {
    let screen = element(identifier: "vault.screen.credential")
    func ownedWindow() -> XCUIElement? {
      let windows = app.windows.allElementsBoundByIndex.filter { window in
        window.exists && window.descendants(matching: .any).matching(
          NSPredicate(format: "identifier == %@", "vault.screen.credential")).count == 1
      }
      guard windows.count == 1, let window = windows.first,
            window.frame.contains(screen.frame), app.frame.contains(screen.frame) else { return nil }
      return window
    }
    func activeInputs(in window: XCUIElement) -> [XCUIElement] {
      ["vault.credential.pin.key.1", "vault.credential.password.primary"].flatMap { identifier in
        window.descendants(matching: .any).matching(
          NSPredicate(format: "identifier == %@", identifier)).allElementsBoundByIndex
      }.filter { input in
        input.exists && input.isEnabled && input.isHittable &&
          !input.frame.isEmpty && window.frame.contains(input.frame) && app.frame.intersects(input.frame)
      }
    }
    let inputReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      ownedWindow().map { activeInputs(in: $0).count == 1 } == true
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [inputReady], timeout: 10), .completed,
      "A credential copy witness requires one real active input method")
    if expectedText == "Vizor Vault", let window = ownedWindow(), activeInputs(in: window).count == 1 {
      // These callers have not entered any input; capture only this public form.
      let password = element(identifier: "vault.credential.password.primary").exists
      recordDesignScreen(password ? "credential-window-password-empty" : "credential-window-pin-empty")
    }
    func copyWitnesses() -> [XCUIElement] {
      guard let window = ownedWindow(), activeInputs(in: window).count == 1 else { return [] }
      // As with review headings, a static Flutter header may be a flat peer
      // with no native hit point. The input, not the title, proves interaction.
      return window.descendants(matching: .any).matching(
        NSPredicate(format: "label == %@", expectedText)).allElementsBoundByIndex.filter { copy in
          copy.exists && !copy.frame.isEmpty && !copy.frame.isNull && !copy.frame.isInfinite &&
            window.frame.contains(copy.frame) && app.frame.contains(copy.frame)
        }
    }
    let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      copyWitnesses().count == 1
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 10), .completed,
      "The current credential window must have one visible exact copy witness")
  }

  private func waitForScreen(identifier: String, expectedText: String) {
    wait(identifier: identifier)
    if identifier == "vault.screen.credential" {
      waitForCredentialCopy(expectedText)
      return
    }
    if identifier == "vault.screen.review" { attachFirstScanProbe(reviewVisible: true) }
    let screen = element(identifier: identifier)
    if identifier == "vault.screen.review",
       ["Review payment", "Review internal move", "Review one-time payment", "Sign vote", "Shield funds", "Move to Ironwood"].contains(expectedText) {
      // Flutter may expose this static heading as a peer of the screen body
      // and give it no native hit point. Check the copy's window and visible
      // frame, then prove that the approval action belongs to the live review.
      let action = "vault.review.approve"
      wait(identifier: action)
      let windows = app.windows.allElementsBoundByIndex.filter { window in
        window.exists && window.descendants(matching: .any).matching(
          NSPredicate(format: "identifier == %@", identifier)).count == 1
      }
      XCTAssertEqual(windows.count, 1)
      guard let window = windows.first else { return }
      let titles = window.staticTexts.matching(NSPredicate(format: "label == %@", expectedText))
        .allElementsBoundByIndex.filter {
          $0.exists && !$0.frame.isEmpty && window.frame.intersects($0.frame) &&
            app.frame.intersects($0.frame)
        }
      XCTAssertEqual(titles.count, 1, "The active review window has one visible \(expectedText) heading")
      XCTAssertNotNil(uniqueAction(identifier: action), "The active review has one approval action")
      return
    }
    if identifier == "vault.screen.home" {
      dismissHomeIntroduction()
      guard let witness = resolvedAction(identifier: "vault.action.scan_request",
                                         ownerScreen: identifier, requireButton: true) else {
        XCTFail("Home requires its unique actionable native Scan Request button"); return
      }
      XCTAssertEqual(witness.elementType, .button)
      XCTAssertEqual(witness.label, expectedText)
      XCTAssertTrue(screen.isEnabled)
      XCTAssertTrue(screen.frame.contains(witness.frame) && app.frame.contains(witness.frame))
      return
    }
    let predicate = NSPredicate(
      format: "label == %@ OR label BEGINSWITH %@ OR label BEGINSWITH %@ OR label ENDSWITH %@ OR label CONTAINS %@",
      expectedText, expectedText + "\n", expectedText + ", ", "\n" + expectedText,
      "\n" + expectedText + "\n"
    )
    var active = [XCUIElement]()
    let resolveCopyWitnesses = { [self] in
      var candidates = screen.descendants(matching: .any).matching(predicate).allElementsBoundByIndex
      let screenLabel = screen.label
      if screenLabel == expectedText || screenLabel.hasPrefix(expectedText + "\n") ||
          screenLabel.hasPrefix(expectedText + ", ") || screenLabel.hasSuffix("\n" + expectedText) ||
          screenLabel.contains("\n" + expectedText + "\n") {
        candidates.append(screen)
      }
      active = candidates.filter { candidate in
        guard candidate.exists, candidate.isHittable else { return false }
        let frame = candidate.frame
        return !frame.isEmpty && !frame.isNull && !frame.isInfinite && app.frame.intersects(frame)
      }
      // Shared task IDs belong to the body; the Scaffold AppBar is a sibling.
      // A public header is a copy witness only, never an action target.
      if active.isEmpty {
        let windows = app.windows.allElementsBoundByIndex.filter { window in
          window.exists && window.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@", identifier)).count == 1
        }
        XCTAssertLessThanOrEqual(windows.count, 1, "A screen must have one native window owner")
        if windows.count == 1, windows[0].frame.contains(screen.frame),
           app.frame.contains(screen.frame) {
          // This one diagnostic surface exposes its live region as a flat AX
          // peer inside the screen, not as a header above the screen.
          let partialStatusIsInActiveScan =
            name.contains("testSigningRoundPartialCancelRescan") &&
            identifier == "vault.screen.request_scan" &&
            expectedText == "Receiving request… 11% estimated" &&
            !element(identifier: "vault.native.recovery.screen").exists &&
            resolvedAction(identifier: "vault.request.cancel", ownerScreen: identifier,
                           requireButton: true) != nil
          // Welcome's public heading is in its body, rather than an AppBar.
          // Flutter may expose it as a peer of the screen's identifier container.
          let welcomeTitleIsInActiveScreen =
            identifier == "vault.screen.welcome" && expectedText == "Vizor Vault" &&
            screen.isEnabled &&
            resolvedAction(identifier: "vault.setup.create", ownerScreen: identifier,
                           requireButton: true) != nil
          let accountHeaderIsInActiveScreen =
            identifier == "vault.screen.account_qr" && expectedText == "Scan with Vizor Wallet" &&
            screen.isEnabled &&
            resolvedAction(identifier: "vault.account_export.hide", ownerScreen: identifier,
                           requireButton: true) != nil
          // The Connect title can be a flat peer of the owned screen.
          let connectHeaderIsInActiveScreen =
            identifier == "vault.screen.account_export" &&
            expectedText == "Connect Vizor Wallet" &&
            screen.isEnabled &&
            resolvedAction(identifier: "vault.account_export.approve", ownerScreen: identifier,
                           requireButton: true) != nil
          // The response heading now belongs to the scroll body. Match its AX
          // peer only within the active response's frame and native window.
          let responseTitleIsInActiveScreen =
            identifier == "vault.screen.response" && expectedText == "Show to Vizor Wallet" &&
            screen.isEnabled
          let settingsTitleIsInActiveScreen =
            identifier == "vault.screen.settings" && expectedText == "Settings" && screen.isEnabled
          // Flutter may flatten the retirement heading beside its container.
          // Bind that visible copy to both current, owned consent actions.
          let retirementTitleIsInActiveScreen =
            identifier == "vault.screen.retirement" && expectedText == "Remove this vault?" && screen.isEnabled &&
            resolvedAction(identifier: "vault.retirement.approve", ownerScreen: identifier,
                           requireButton: true) != nil &&
            resolvedAction(identifier: "vault.retirement.keep", ownerScreen: identifier,
                           requireButton: true) != nil
          // Lock's Flutter heading can also be a peer of its screen container.
          // Require the exact active Continue button before accepting that copy.
          let setupLockTitleIsInActiveScreen =
            identifier == "vault.screen.setup_lock" &&
            expectedText == "How do you want to unlock Vizor Vault?" && screen.isEnabled &&
            resolvedAction(identifier: "vault.setup.lock.continue", ownerScreen: identifier,
                           requireButton: true) != nil
          let backupTitleAction: String? = switch (identifier, expectedText) {
          case ("vault.screen.setup_backup_introduction", "Your secret passphrase"):
            "vault.setup.backup.reveal_words"
          case ("vault.screen.setup_backup_exhausted", "Check your paper"):
            "vault.setup.backup.show_words_again"
          case ("vault.screen.setup_backup_confirmed", "Backup confirmed"):
            "vault.setup.backup.save"
          default: nil
          }
          let confirmedBusyRoles = windows[0].descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@", "vault.setup.commit.busy")).allElementsBoundByIndex
          let backupTitleIsInActiveScreen = screen.isEnabled && {
            if identifier == "vault.screen.setup_backup_confirmed", expectedText == "Backup confirmed",
               !confirmedBusyRoles.isEmpty {
              // This disabled state is copy evidence, never an enabled action fallback.
              guard confirmedBusyRoles.count == 1 else { return false }
              let busy = confirmedBusyRoles[0]
              let frame = busy.frame
              return busy.exists && busy.elementType == .button && !busy.isEnabled &&
                busy.label == "Save vault" &&
                !frame.isEmpty && !frame.isNull && !frame.isInfinite &&
                screen.frame.contains(frame) && windows[0].frame.contains(frame) &&
                app.frame.contains(frame) &&
                !element(identifier: "vault.setup.backup.save").exists
            }
            return backupTitleAction.map {
              resolvedAction(identifier: $0, ownerScreen: identifier, requireButton: true) != nil
            } == true
          }()
          active = windows[0].descendants(matching: .any).matching(
            NSPredicate(format: "label == %@", expectedText)).allElementsBoundByIndex.filter { candidate in
              guard candidate.exists, candidate.isEnabled, candidate.isHittable,
                    candidate.elementType == .staticText || candidate.elementType == .other ||
                      (welcomeTitleIsInActiveScreen && candidate.elementType == .image) else { return false }
              let frame = candidate.frame
              return !frame.isEmpty && !frame.isNull && !frame.isInfinite &&
                (frame.maxY <= screen.frame.minY ||
                  ((partialStatusIsInActiveScan || welcomeTitleIsInActiveScreen || accountHeaderIsInActiveScreen ||
                      connectHeaderIsInActiveScreen || responseTitleIsInActiveScreen || settingsTitleIsInActiveScreen ||
                      retirementTitleIsInActiveScreen ||
                      setupLockTitleIsInActiveScreen || backupTitleIsInActiveScreen) &&
                    screen.frame.contains(frame))) &&
                windows[0].frame.contains(frame) && app.frame.contains(frame)
            }
        }
      }
      return active.count == 1
    }
    if identifier == "vault.screen.welcome", expectedText == "Vizor Vault" {
      // The screen role may precede its existing title's actionable AX frame.
      // Await the same owned-copy predicate; retain the assertion below.
      let titleReady = XCTNSPredicateExpectation(
        predicate: NSPredicate { _, _ in resolveCopyWitnesses() }, object: nil)
      _ = XCTWaiter.wait(for: [titleReady], timeout: 5)
    } else {
      _ = resolveCopyWitnesses()
    }
    var publicWelcomeFacts = ""
    if active.count != 1, identifier == "vault.screen.welcome" {
      // Record only fixed public role geometry on a failed Welcome witness.
      // Never query a private hierarchy, input value or recovery-word contents.
      func geometry(_ candidate: XCUIElement) -> [String: Any] {
        guard candidate.exists else { return ["exists": false] }
        let frame = candidate.frame
        return ["exists": true, "type": candidate.elementType.rawValue,
          "enabled": candidate.isEnabled, "hittable": candidate.isHittable,
          "frame": [frame.minX, frame.minY, frame.width, frame.height]]
      }
      let facts: [String: Any] = [
        "screen": geometry(screen),
        "title": app.descendants(matching: .any).matching(
          NSPredicate(format: "label == %@", "Vizor Vault"))
          .allElementsBoundByIndex.prefix(4).map(geometry),
        "createRole": geometry(element(identifier: "vault.setup.create")),
        "createButtons": app.buttons.matching(
          NSPredicate(format: "label == %@", "Set up new vault"))
          .allElementsBoundByIndex.prefix(4).map(geometry),
        "app": geometry(app),
      ]
      if let data = try? JSONSerialization.data(withJSONObject: facts, options: [.sortedKeys]),
         let text = String(data: data, encoding: .utf8) { publicWelcomeFacts = " Public geometry: " + text }
    }
    XCTAssertEqual(
      active.count, 1,
      "Active screen \(identifier) must contain one hittable copy witness: \(expectedText)" + publicWelcomeFacts
    )
  }
  @discardableResult
  private func captureExpandedResponse(profile: String) -> Int {
    waitForQrFrame(identifierPrefix: "vault.qr.response.frame.")
    func position() -> (Int, Int)? {
      let expression = try! NSRegularExpression(
        pattern: #"^Signed response QR frame ([1-9][0-9]?) of ([1-9][0-9]?)\. Scan with Vizor Wallet\.$"#)
      let label = qrFrame(identifierPrefix: "vault.qr.response.frame.").label
      let range = NSRange(label.startIndex..<label.endIndex, in: label)
      guard let match = expression.firstMatch(in: label, range: range), match.numberOfRanges == 3,
            let first = Range(match.range(at: 1), in: label),
            let second = Range(match.range(at: 2), in: label) else { return nil }
      return (Int(label[first])!, Int(label[second])!)
    }
    guard let initial = position(), (1...6).contains(initial.1) else {
      let label = qrFrame(identifierPrefix: "vault.qr.response.frame.").label
      let observation = XCTAttachment(string: String(label.prefix(1024)))
      observation.name = "expanded-response-frame-label.txt"
      observation.lifetime = .keepAlways
      add(observation)
      XCTFail("Invalid expanded response frame position: \(String(label.prefix(1024)))")
      return 0
    }
    let count = initial.1
    if count > 1 {
      tapQrPlaybackButton(identifier: "vault.qr.pause")
      rewindQrToFirstFrame(count: count, position: position)
      XCTAssertEqual(position()?.0, 1)
    }
    for index in 1...count {
      waitForQrFrame(identifierPrefix: "vault.qr.response.frame.")
      XCTAssertEqual(
        qrFrame(identifierPrefix: "vault.qr.response.frame.").label,
        "Signed response QR frame \(index) of \(count). Scan with Vizor Wallet."
      )
      Thread.sleep(forTimeInterval: 0.1)
      let screenshot = XCTAttachment(screenshot: app.screenshot())
      screenshot.name = String(format: "%@-signed-response-frame-%03d.png", profile, index)
      screenshot.lifetime = .keepAlways
      add(screenshot)
      if index < count { tapQrPlaybackButton(identifier: "vault.qr.next_frame") }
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

  private func reveal(_ label: String, leadingLines: Bool = false) {
    func isVisible() -> Bool {
      let field = leadingLines
        ? app.descendants(matching: .any).matching(NSPredicate(
          format: "label == %@ OR label BEGINSWITH %@", label, label + "\n")).firstMatch
        : element(label)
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
    guard !hiddenCloseCaptureDisabled else { XCTFail("Public UI field is not visible: \(label)"); return }
    let screenshot = XCTAttachment(screenshot: app.screenshot())
    screenshot.lifetime = .keepAlways
    add(screenshot)
    let labels = ["Device protection", "Vault setup cancelled.", "Vault storage needs attention",
                  "Vault setup did not complete. Inspect storage before trying again.", "Create wallet", "Other options"]
      .map { "\($0):exists=\(element($0).exists),visible=\(element($0).exists && element($0).isHittable)" }
    let tree = app.debugDescription.split(separator: "\n").filter { $0.contains("Vault") || $0.contains("cancelled") || $0.contains("recovery") }
    let state = XCTAttachment(string: labels.joined(separator: "\n") + "\n" + tree.joined(separator: "\n"))
    state.lifetime = .keepAlways
    add(state)
    XCTFail("Public UI field is not visible: \(label)")
  }
  private func reveal(identifier: String) {
    func isVisible() -> Bool {
      let field = element(identifier: identifier)
      guard field.exists else { return false }
      let frame = field.frame
      guard !frame.isEmpty, !frame.isNull, !frame.isInfinite,
            app.frame.intersects(frame) else { return false }
      return field.isHittable
    }
    for _ in 0..<16 {
      if isVisible() { return }
      app.swipeUp(velocity: .slow)
    }
    for _ in 0..<16 {
      if isVisible() { return }
      app.swipeDown(velocity: .slow)
    }
    XCTFail("UI field is not visible: \(identifier)")
  }
  private func dismissHomeIntroduction() {
    let deadline = Date().addingTimeInterval(15)
    while Date() < deadline {
      let intro = element(identifier: "vault.home.dismiss_introduction")
      if intro.exists && intro.isHittable {
        XCTAssertEqual(intro.label, "Close")
        XCTAssertNil(resolvedAction(identifier: "vault.action.scan_request", requireButton: true))
        if !hiddenCloseCaptureDisabled {
          let shot = XCTAttachment(screenshot: app.screenshot())
          shot.name = "post-setup-introduction-with-status.png"
          shot.lifetime = .keepAlways; add(shot)
        }
        intro.tap()
        XCTAssertTrue(intro.waitForNonExistence(timeout: 5))
        return
      }
      if handleHomeConnectionWarningIfPresent(deadline: deadline) { continue }
      if resolvedAction(identifier: "vault.action.scan_request", requireButton: true) != nil { return }
      RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    XCTFail("Home has neither its dismissible introduction nor the Scan Request action")
  }

  private func waitForLockedHome(selectFixtureNetwork: Bool = true) {
    wait(identifier: "vault.screen.home")
    dismissHomeIntroduction()
    reveal(identifier: "vault.home.wallet_name")
    let wallet = element(identifier: "vault.home.wallet_name")
    XCTAssertTrue(wallet.isHittable)
    XCTAssertFalse(wallet.label.isEmpty)
    XCTAssertNotEqual(wallet.label, "Account 0")
    reveal(identifier: "vault.action.scan_request")
    XCTAssertFalse(app.alerts["vault.test.auth.dialog"].exists)
    if selectFixtureNetwork { selectFixtureNetworkAfterWalletReady() }
  }

  private func selectedWalletName() -> String {
    reveal(identifier: "vault.home.wallet_name")
    let name = element(identifier: "vault.home.wallet_name").label
    XCTAssertFalse(name.isEmpty)
    XCTAssertNotEqual(name, "Account 0")
    return name
  }

  private func selectedVaultID() -> String {
    let field = app.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS %@", "Vault ID ")).firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 10))
    guard let range = field.label.range(
      of: "Vault ID( [0-9A-Z]){8}", options: .regularExpression) else {
      XCTFail("Home must show the short vault ID")
      return ""
    }
    return String(field.label[range])
  }

  private func assertGeneratedWalletName(_ name: String) {
    let words = name.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
    XCTAssertEqual(words.count, 2)
    guard words.count == 2 else { return }
    XCTAssertTrue(Self.generatedNameAdjectives.contains(words[0]))
    XCTAssertTrue(Self.generatedNameArchetypes.contains(words[1]))
  }

  private func holdApproval(capture name: String? = nil) {
    let label = "Hold to sign"
    reveal(identifier: "vault.review.approve")
    let approval = element(identifier: "vault.review.approve")
    XCTAssertTrue(approval.label.contains(label))
    XCTAssertTrue(approval.isEnabled && waitForStableAction(identifier: "vault.review.approve"))
    if let name { recordDesignScreen(name) }
    approval.press(forDuration: 1.3)
  }

  private func homeConnectionRemediationIsVisible() -> Bool {
    if element(identifier: "vault.home.ignore_connection_warning").exists { return true }
    let headings = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", "Set this phone offline")
    ).allElementsBoundByIndex.filter { item in
      guard item.exists else { return false }
      let frame = item.frame
      return !frame.isEmpty && !frame.isNull && !frame.isInfinite && app.frame.intersects(frame)
    }
    XCTAssertLessThanOrEqual(headings.count, 1, "The connection remediation heading must be unique")
    return headings.count == 1
  }

  @discardableResult
  private func handleHomeConnectionWarningIfPresent(deadline: Date? = nil) -> Bool {
    if homeConnectionRemediationIsVisible() {
      // Arrival may already have opened the sheet with Ignore below its
      // viewport. The normal tap actor scrolls that action into view.
      tap(identifier: "vault.home.ignore_connection_warning")
      return true
    }
    let warning = element(identifier: "vault.home.connection_warning")
    guard warning.exists else { return false }
    // Arrival can replace the strip with its automatic sheet between AX
    // snapshots. Observe that handoff within the existing action budget
    // before resolving a button that may no longer be in the current tree.
    let remaining = deadline?.timeIntervalSinceNow ?? 5
    let handoffBudget = min(5, max(0, remaining))
    if handoffBudget > 0 { _ = warning.waitForNonExistence(timeout: handoffBudget) }
    if homeConnectionRemediationIsVisible() {
      tap(identifier: "vault.home.ignore_connection_warning")
      return true
    }
    guard warning.exists, deadline.map({ Date() < $0 }) ?? true else { return false }
    // A Simulator can report both a path and Location Services. Drive the
    // strict manual reopen if the already-offered sheet was put away.
    tap(identifier: "vault.home.connection_warning")
    tap(identifier: "vault.home.ignore_connection_warning")
    return true
  }

  private func tap(identifier: String) {
    if identifier == "vault.settings.name.save" {
      dismissKeyboardThroughHeader("Name and picture")
    }
    if ["vault.action.scan_request", "vault.home.connect_wallet",
        "vault.home.show_my_address"].contains(identifier),
       handleHomeConnectionWarningIfPresent() {
      dismissHomeIntroduction()
    }
    var scrolled = false
    func warningSheetAlreadyOpened() -> Bool {
      // First-Home arrival can open this same sheet during action resolution.
      // The caller still drives Ignore through the strict identified actor.
      identifier == "vault.home.connection_warning" && homeConnectionRemediationIsVisible()
    }
    func readyAction() -> XCUIElement? {
      if !scrolled { return uniqueAction(identifier: identifier) }
      let role = element(identifier: identifier)
      guard role.exists else { return nil }
      let frame = role.frame
      guard !frame.isEmpty, !frame.isNull, !frame.isInfinite,
            app.frame.intersects(frame) else { return nil }
      // A swipe can leave Flutter's native AX peers at successive subpixel
      // positions. Let it settle instead of restarting the bounce on nil.
      guard waitForStableAction(identifier: identifier) else { return nil }
      return uniqueAction(identifier: identifier)
    }
    for _ in 0..<16 {
      if warningSheetAlreadyOpened() { return }
      if let value = readyAction() {
        value.tap()
        if identifier == "vault.action.scan_request" { completeHomeUnlockIfPresented() }
        return
      }
      if warningSheetAlreadyOpened() { return }
      app.swipeUp()
      scrolled = true
    }
    for _ in 0..<16 {
      if warningSheetAlreadyOpened() { return }
      if let value = readyAction() {
        value.tap()
        if identifier == "vault.action.scan_request" { completeHomeUnlockIfPresented() }
        return
      }
      if warningSheetAlreadyOpened() { return }
      app.swipeDown()
    }
    XCTFail("UI action is not available: \(identifier)")
  }

  private func completeHomeUnlockIfPresented() {
    let deadline = Date().addingTimeInterval(15)
    while Date() < deadline {
      // A renderer-load failure leaves the existing direct scanner action.
      let scanner = element(identifier: "vault.screen.request_scan")
      if scanner.exists && !scanner.frame.isEmpty && app.frame.intersects(scanner.frame) { return }
      let unlock = element(identifier: "vault.home.unlock")
      if unlock.exists && unlock.isEnabled && unlock.isHittable {
        XCTAssertEqual(unlock.label, "Unlock Vizor Vault")
        XCTAssertEqual(unlock.elementType, .button)
        // XCUI tap synthesizes a touch; drive the actual full-screen slide
        // gesture rather than assuming it invokes a Semantics-only onTap.
        let start = unlock.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        let end = unlock.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        start.press(forDuration: 0.1, thenDragTo: end)
        XCTAssertTrue(unlock.waitForNonExistence(timeout: 5), "The visible key must leave its locked stage")
        return
      }
      RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    XCTFail("Scan Request showed neither its Home unlock action nor the scanner")
  }

  private static let qrPlaybackButtonIdentifiers: Set<String> = [
    "vault.qr.previous_frame",
    "vault.qr.pause",
    "vault.qr.play",
    "vault.qr.next_frame",
  ]

  private func rewindQrToFirstFrame(count: Int, position: () -> (Int, Int)?) {
    var rewindIndex = position()?.0
    guard let start = rewindIndex, start != 1 else { return }
    let backwardSteps = start - 1
    let forwardSteps = count - start + 1
    let rewindButton = backwardSteps < forwardSteps && app.buttons["vault.qr.previous_frame"].exists
      ? "vault.qr.previous_frame"
      : "vault.qr.next_frame"
    for _ in 0..<count where rewindIndex != 1 {
      tapQrPlaybackButton(identifier: rewindButton)
      rewindIndex = position()?.0
    }
  }

  private func tapQrPlaybackButton(identifier: String) {
    precondition(Self.qrPlaybackButtonIdentifiers.contains(identifier))
    let button = app.buttons[identifier]
    XCTAssertTrue(
      button.isEnabled && button.isHittable,
      "QR playback button must be enabled and hittable: \(identifier)"
    )
    button.tap()
  }

  private func waitForQrPlaybackButton(identifier: String) {
    precondition(Self.qrPlaybackButtonIdentifiers.contains(identifier))
    let deadline = Date().addingTimeInterval(15)
    while Date() < deadline {
      let button = app.buttons[identifier]
      if button.exists && button.isEnabled && button.isHittable { return }
      RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    XCTFail("QR playback button did not become enabled and hittable: \(identifier)")
  }

  private func uniqueAction(identifier: String) -> XCUIElement? {
    if Self.qrPlaybackButtonIdentifiers.contains(identifier) {
      let button = app.buttons[identifier]
      return button.exists && button.isEnabled && button.isHittable ? button : nil
    }
    return resolvedAction(identifier: identifier)
  }

  private func resolvedAction(identifier: String, ownerScreen: String? = nil,
                              requireButton: Bool = false) -> XCUIElement? {
    func visible(_ candidate: XCUIElement) -> Bool {
      guard candidate.exists else { return false }
      let frame = candidate.frame
      return !frame.isEmpty && !frame.isNull && !frame.isInfinite && app.frame.contains(frame)
    }
    let roles = app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier == %@", identifier)
    ).allElementsBoundByIndex.filter(visible)
    XCTAssertLessThanOrEqual(roles.count, 1,
      "Identifier must resolve to at most one visible app-owned role: \(identifier)")
    guard roles.count == 1 else { return nil }
    let role = roles[0]
    guard role.isEnabled else { return nil }
    // The role and peer must be in the same app-owned native window. Flutter
    // identifier containers and their original controls can be native AX peers.
    let windows = app.windows.allElementsBoundByIndex.filter { window in
      guard window.exists else { return false }
      let ownsRole = window.descendants(matching: .any).matching(
        NSPredicate(format: "identifier == %@", identifier)).count == 1
      guard ownsRole else { return false }
      guard let ownerScreen else { return true }
      return window.descendants(matching: .any).matching(
        NSPredicate(format: "identifier == %@", ownerScreen)).count == 1
    }
    XCTAssertLessThanOrEqual(windows.count, 1, "A role must have one native window owner")
    guard windows.count == 1 else { return nil }
    let window = windows[0]
    let owner = ownerScreen.map { element(identifier: $0) }
    // A semantic screen container has no hit target of its own. Its actual
    // action and button peer must still be enabled, hittable and inside it.
    if let owner, !(visible(owner) && owner.isEnabled) { return nil }
    let bounds = owner?.frame ?? window.frame
    let buttons = window.descendants(matching: .button).allElementsBoundByIndex
    let facts = buttons.map { item -> NativeButtonPeerPolicy.Facts in
      guard item.exists else {
        return NativeButtonPeerPolicy.Facts(frame: .null, exists: false,
          enabled: false, hittable: false, isButton: true)
      }
      let frame = item.frame
      let enabled = item.isEnabled
      // XCTest cannot always compute activation points for disabled or clipped
      // controls. The strict policy already rejects them without a hit probe.
      let canProbe = enabled && !frame.isEmpty && !frame.isNull && !frame.isInfinite &&
        bounds.contains(frame) && app.frame.contains(frame)
      return NativeButtonPeerPolicy.Facts(frame: frame, exists: true,
        enabled: enabled, hittable: canProbe && item.isHittable,
        isButton: item.elementType == .button)
    }
    guard visible(role), bounds.contains(role.frame), role.isEnabled else { return nil }
    let anchor = NativeButtonPeerPolicy.Facts(frame: role.frame, exists: role.exists,
      enabled: role.isEnabled, hittable: role.isEnabled && role.isHittable, isButton: false)
    let viewport = app.frame
    let peerIndex = NativeButtonPeerPolicy.index(role: anchor, owner: bounds,
                                                 viewport: viewport, peers: facts)
    if identifier == "vault.review.details", peerIndex == nil {
      // This public Connect action trace contains geometry and flags only.
      // Keep the exact policy inputs so a failed actor cannot hide the cause.
      func frameValues(_ frame: CGRect) -> [String] {
        [frame.minX, frame.minY, frame.width, frame.height].map { String(format: "%.17g", Double($0)) }
      }
      func factsValues(_ value: NativeButtonPeerPolicy.Facts) -> [String: Any] {
        ["frame": frameValues(value.frame), "exists": value.exists,
         "enabled": value.enabled, "hittable": value.hittable,
         "isButton": value.isButton]
      }
      let diagnostic: [String: Any] = [
        "identifier": identifier,
        "role": factsValues(anchor), "owner": frameValues(bounds),
        "viewport": frameValues(viewport), "peers": facts.map(factsValues),
        "matchingFrameCount": facts.filter { $0.exists && $0.isButton && $0.frame == anchor.frame }.count,
      ]
      if let bytes = try? JSONSerialization.data(withJSONObject: diagnostic, options: [.sortedKeys]),
         let value = String(data: bytes, encoding: .utf8) {
        print("PUBLIC_CONNECT_ACTION_FACTS " + value)
      }
    }
    if let index = peerIndex {
      return buttons[index]
    }
    // Label-bearing Ink roles already own their action. Empty identifier-only
    // wrappers may not stand in for a missing, ambiguous or disabled button.
    let hasButtonGeometry = facts.contains { $0.exists && $0.frame == role.frame }
    guard !requireButton, role.elementType != .button, !role.label.isEmpty,
          !hasButtonGeometry, role.isHittable, role.isEnabled,
          bounds.contains(role.frame) else { return nil }
    return role
  }

  /// Waits until the action holds one frame, so a tap cannot land on a moving
  /// target. Time decides, not a reading count: one reading takes several
  /// accessibility queries, which can each be slow on a loaded host.
  private func waitForStableAction(identifier: String) -> Bool {
    let requiredStillness: TimeInterval = 0.6
    let requiredReadings = 3
    let unavailableLimit: TimeInterval = 5
    func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
    let started = now()
    let deadline = started + 20
    var lastAvailable = started
    var still: (frame: CGRect, since: TimeInterval, readings: Int)?
    var samples: [String] = []
    while now() < deadline {
      guard let current = uniqueAction(identifier: identifier) else {
        still = nil
        samples.append(String(format: "%.3f unavailable", now() - started))
        // Callers scroll again when the action stays out of reach.
        if now() - lastAvailable >= unavailableLimit { break }
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        continue
      }
      let readStarted = now()
      let frame = current.frame
      let readEnded = now()
      lastAvailable = readEnded
      samples.append(String(format: "%.3f-%.3f ", readStarted - started, readEnded - started) +
        "type=\(current.elementType.rawValue) " +
        [frame.origin.x, frame.origin.y, frame.width, frame.height]
          .map { String(format: "%.17g", Double($0)) }.joined(separator: ","))
      if let run = still, run.frame == frame {
        still = (frame, run.since, run.readings + 1)
        // Count only the time between the first and latest reads. The length of
        // a slow read says nothing about when its frame was sampled.
        if run.readings + 1 >= requiredReadings,
           readStarted - run.since >= requiredStillness { return true }
      } else {
        still = (frame, readEnded, 1)
      }
      RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    }
    let geometry = XCTAttachment(
      string: "Action identifier: \(identifier)\n" + samples.joined(separator: "\n")
    )
    geometry.name = "ui-action-stability"
    geometry.lifetime = .keepAlways
    add(geometry)
    return false
  }
}
