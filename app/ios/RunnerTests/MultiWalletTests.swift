import XCTest
import LocalAuthentication
import MetalKit
import Security
import UIKit
import Vision
#if VAULT_NATIVE_POLISH_CAPTURE
import Flutter
#endif
@testable import Runner

private final class PINStatusBarTestPresenter: UIViewController {
  override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
}

private func freshNoninteractiveContext() -> LAContext {
  let context = LAContext()
  context.interactionNotAllowed = true
  return context
}

/// Test-only Keychain substitute. It retains only the generated multi-wallet
/// Root64 so this suite can exercise the actual C ABI and filesystem protocol
/// without claiming Simulator Keychain enforcement.
private final class MultiWalletRoot64Keychain: IOSVaultKeychain {
  private var record: Data?
  private var metadata: [String: Any]?
  var onCopy: (() -> Void)?
  var preflightCopyFailure: OSStatus?
  var copyFailure: OSStatus?
  var protectedCopyFailure: OSStatus?
  var protectedReadPrefixLength: Int?
  private(set) var copyCount = 0
  private(set) var protectedCopyCount = 0
  private(set) var deleteCount = 0
  private(set) var allCopiesForbidAuthenticationUI = true

  private func forbidsAuthenticationUI(_ values: [String: Any]) -> Bool {
    values[kSecUseAuthenticationUI as String] == nil
      && (values[kSecUseAuthenticationContext as String] as? LAContext)?.interactionNotAllowed == true
  }

  var root: Data? { record }

  func resetMetrics() {
    copyCount = 0
    protectedCopyCount = 0
    deleteCount = 0
    allCopiesForbidAuthenticationUI = true
  }

  func add(_ query: CFDictionary) -> OSStatus {
    var values = query as! [String: Any]
    guard record == nil else { return errSecDuplicateItem }
    guard let raw = values.removeValue(forKey: kSecValueData as String) else { return errSecParam }
    let value = raw as! CFData
    guard CFDataGetLength(value) == IOSWalletRootQueries.recordBytes,
          let pointer = CFDataGetBytePtr(value) else {
      return errSecParam
    }
    record = Data(bytes: pointer, count: CFDataGetLength(value))
    metadata = values
    return errSecSuccess
  }

  func copy(_ query: CFDictionary) -> (OSStatus, CFTypeRef?) {
    let values = query as! [String: Any]
    copyCount += 1
    allCopiesForbidAuthenticationUI = allCopiesForbidAuthenticationUI
      && forbidsAuthenticationUI(values)
    if let preflightCopyFailure { return (preflightCopyFailure, nil) }
    guard let record, var metadata,
          values[kSecAttrService as String] as? String == metadata[kSecAttrService as String] as? String,
          values[kSecAttrAccount as String] as? String == metadata[kSecAttrAccount as String] as? String else {
      return (errSecItemNotFound, nil)
    }
    if let copyFailure { return (copyFailure, nil) }
    if values[kSecReturnData as String] as? Bool == true {
      protectedCopyCount += 1
      onCopy?()
      if let protectedCopyFailure { return (protectedCopyFailure, nil) }
      metadata[kSecValueData as String] = (protectedReadPrefixLength.map { Data(record.prefix($0)) } ?? record) as CFData
    }
    return (errSecSuccess, metadata as CFDictionary)
  }

  func delete(_ query: CFDictionary) -> OSStatus {
    let values = query as! [String: Any]
    deleteCount += 1
    allCopiesForbidAuthenticationUI = allCopiesForbidAuthenticationUI
      && forbidsAuthenticationUI(values)
    guard record != nil else { return errSecItemNotFound }
    record = nil
    metadata = nil
    return errSecSuccess
  }
}

/// A real, uniquely named Security.framework item owned only by one test.
/// Every operation explicitly forbids authentication UI so these probes can
/// never display or wait on a device-passcode prompt.
private struct MultiWalletSystemKeychainFixture {
  let identity: [String: Any]

  init(label: String) {
    let nonce = UUID().uuidString
    identity = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "com.keplr.vizor.vault.tests.multi-wallet-root.\(label).\(nonce)",
      kSecAttrAccount as String: "multi-wallet-root-\(nonce)",
      kSecAttrSynchronizable as String: false,
      kSecUseDataProtectionKeychain as String: true,
    ]
  }

  func replacingIdentity(in query: CFDictionary) -> [String: Any] {
    var values = query as! [String: Any]
    values[kSecAttrService as String] = identity[kSecAttrService as String]
    values[kSecAttrAccount as String] = identity[kSecAttrAccount as String]
    return values
  }

  func delete() -> OSStatus {
    var query = identity
    query[kSecUseAuthenticationContext as String] = freshNoninteractiveContext()
    return SecItemDelete(query as CFDictionary)
  }

  func existsWithoutReadingData() -> Bool {
    var query = identity
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    query[kSecReturnAttributes as String] = true
    query[kSecUseAuthenticationContext as String] = freshNoninteractiveContext()
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    return status == errSecSuccess || status == errSecInteractionNotAllowed
  }
}

/// Identity-only adapter from production Root64 queries to one real,
/// test-owned Security.framework item. Returned accessibility, synchronizable,
/// access-control and CFData values stay exactly as Security.framework emitted
/// them; only service/account are normalized back for production validation.
private final class MultiWalletSystemRootKeychain: IOSVaultKeychain {
  let fixture: MultiWalletSystemKeychainFixture
  private(set) var allOperationsForbidAuthenticationUI = true

  init(_ fixture: MultiWalletSystemKeychainFixture) {
    self.fixture = fixture
  }

  private func mapped(_ query: CFDictionary) -> [String: Any] {
    let values = fixture.replacingIdentity(in: query)
    allOperationsForbidAuthenticationUI = allOperationsForbidAuthenticationUI
      && values[kSecUseAuthenticationUI as String] == nil
      && (values[kSecUseAuthenticationContext as String] as? LAContext)?.interactionNotAllowed == true
    return values
  }

  func add(_ query: CFDictionary) -> OSStatus {
    SecItemAdd(mapped(query) as CFDictionary, nil)
  }

  func copy(_ query: CFDictionary) -> (OSStatus, CFTypeRef?) {
    var result: CFTypeRef?
    let status = SecItemCopyMatching(mapped(query) as CFDictionary, &result)
    guard status == errSecSuccess, let result,
          CFGetTypeID(result) == CFDictionaryGetTypeID() else {
      return (status, result)
    }
    var attributes = unsafeBitCast(result, to: CFDictionary.self) as! [String: Any]
    attributes[kSecAttrService as String] = IOSWalletRootIdentity.bound.service
    attributes[kSecAttrAccount as String] = IOSWalletRootIdentity.bound.account
    return (status, attributes as CFDictionary)
  }

  func delete(_ query: CFDictionary) -> OSStatus {
    SecItemDelete(mapped(query) as CFDictionary)
  }
}

final class MultiWalletTests: XCTestCase {
  func testSuccessfulCredentialResultRequiresItsAuthenticatedIdentity() {
    XCTAssertFalse(IOSMultiWalletStore.resultHasRequiredCredentialIdentity(
      outcome: .ok, identity: nil, identityRequired: true))
    XCTAssertTrue(IOSMultiWalletStore.resultHasRequiredCredentialIdentity(
      outcome: .mismatch, identity: nil, identityRequired: true))
    XCTAssertTrue(IOSMultiWalletStore.resultHasRequiredCredentialIdentity(
      outcome: .ok, identity: nil, identityRequired: false))
  }

  private var testWindows: [UIWindow] = []

  override func tearDown() {
    testWindows.forEach {
      $0.isHidden = true
      $0.rootViewController = nil
    }
    testWindows.removeAll()
    super.tearDown()
  }

  /// The Simulator does not expose NSFileProtectionKey. Keep production
  /// verification unchanged while still exercising real modes and backup flags.
  private func files(_ directory: URL, actualFullSync: Bool = false) -> IOSWalletFiles {
    let files = IOSWalletFiles(directory: directory, testProtectionVerification: { location in
      let attributes = try FileManager.default.attributesOfItem(atPath: location.path)
      var isDirectory: ObjCBool = false
      guard FileManager.default.fileExists(atPath: location.path, isDirectory: &isDirectory),
            (attributes[.posixPermissions] as? NSNumber)?.intValue == (isDirectory.boolValue ? 0o700 : 0o600),
            try location.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true else {
        throw IOSVaultFailure.corrupt
      }
    })
    if !actualFullSync { files.testFullSync = { _ in 0 } }
    return files
  }

  @discardableResult
  private func installSyntheticRoot(_ store: IOSMultiWalletStore) throws -> Data {
    let generated = try IOSWalletNative.call(0)
    defer { generated.close() }
    return try store.roots.add(generated)
  }

  private func writeProtectedFixture(_ bytes: Data, to location: URL) throws {
    try bytes.write(to: location)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o600], ofItemAtPath: location.path)
    var protected = location
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try protected.setResourceValues(values)
  }

  private func assertBoundedNoninteractiveCopies(
    _ keychain: MultiWalletRoot64Keychain,
    copies: Int,
    deletes: Int,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertTrue(keychain.allCopiesForbidAuthenticationUI,
      "Every inventory copy must explicitly forbid authentication UI", file: file, line: line)
    XCTAssertEqual(keychain.copyCount, copies,
      "Inventory must not retry a terminal Keychain decision", file: file, line: line)
    XCTAssertEqual(keychain.deleteCount, deletes,
      "Root cleanup must be attempted at most once", file: file, line: line)
  }

  private func walletClock(boot: UInt8, milliseconds: UInt64) -> Data {
    var bytes = Data(repeating: boot, count: 16)
    var value = milliseconds.bigEndian
    withUnsafeBytes(of: &value) { bytes.append(contentsOf: $0) }
    return bytes
  }

  func testRootQueriesUseUnlockedDeviceOnlyAccessibilityWithoutOSAuthentication() {
    let value = Data(repeating: 7, count: IOSWalletRootQueries.recordBytes) as CFData
    let addition = IOSWalletRootQueries.addition(value) as! [String: Any]
    XCTAssertEqual(
      addition[kSecAttrAccessible as String] as? String,
      kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
    XCTAssertNil(addition[kSecAttrAccessControl as String])
    XCTAssertNil(addition[kSecUseAuthenticationUI as String])
    XCTAssertTrue(
      (addition[kSecUseAuthenticationContext as String] as? LAContext)?.interactionNotAllowed == true)
    XCTAssertEqual(
      CFGetTypeID(addition[kSecClass as String] as CFTypeRef),
      CFGetTypeID(kSecClassGenericPassword))
    XCTAssertTrue(CFEqual(
      addition[kSecClass as String] as CFTypeRef, kSecClassGenericPassword))

    for query in [
      IOSWalletRootQueries.retrieval(returnData: false),
      IOSWalletRootQueries.retrieval(returnData: true),
      IOSWalletRootQueries.removal(),
    ] {
      let values = query as! [String: Any]
      XCTAssertNil(values[kSecAttrAccessControl as String])
      XCTAssertNil(values[kSecUseAuthenticationUI as String])
      XCTAssertTrue(
        (values[kSecUseAuthenticationContext as String] as? LAContext)?.interactionNotAllowed == true)
      XCTAssertTrue(CFEqual(
        values[kSecClass as String] as CFTypeRef, kSecClassGenericPassword))
    }
  }

  func testRootQueriesUseFreshNoninteractiveContextWithoutDeprecatedUIKey() throws {
    let value = Data(repeating: 7, count: IOSWalletRootQueries.recordBytes) as CFData
    let queries = [
      IOSWalletRootQueries.addition(value),
      IOSWalletRootQueries.retrieval(returnData: false),
      IOSWalletRootQueries.retrieval(returnData: true),
      IOSWalletRootQueries.removal(),
    ]
    let contexts = try queries.map { query -> LAContext in
      let values = query as! [String: Any]
      XCTAssertNil(values[kSecUseAuthenticationUI as String])
      let context = try XCTUnwrap(values[kSecUseAuthenticationContext as String] as? LAContext)
      XCTAssertTrue(context.interactionNotAllowed)
      return context
    }
    XCTAssertEqual(Set(contexts.map(ObjectIdentifier.init)).count, contexts.count,
      "Each Keychain operation must receive a fresh noninteractive context")
  }

  func testRootValidationAcceptsOnlyFalseSynchronizableRepresentations() throws {
    let publicRoot = Data(repeating: 0x6C, count: IOSWalletRootQueries.recordBytes)
    func attributes(_ synchronizable: CFTypeRef) -> CFDictionary {
      [
        kSecAttrService as String: IOSWalletRootIdentity.bound.service,
        kSecAttrAccount as String: IOSWalletRootIdentity.bound.account,
        kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        kSecAttrGeneric as String: IOSWalletRootIdentity.bound.marker,
        kSecAttrSynchronizable as String: synchronizable,
        kSecValueData as String: publicRoot,
      ] as CFDictionary
    }
    func number(_ value: Int32) -> CFNumber {
      var value = value
      return CFNumberCreate(nil, .sInt32Type, &value)!
    }

    let falseBoolean: CFBoolean = kCFBooleanFalse
    let zeroNumber = number(0)
    XCTAssertEqual(CFGetTypeID(falseBoolean), CFBooleanGetTypeID())
    XCTAssertEqual(CFGetTypeID(zeroNumber), CFNumberGetTypeID())
    XCTAssertEqual(
      try IOSWalletRootQueries.validate(
        attributes(falseBoolean), requireData: true) as Data?, publicRoot)
    XCTAssertEqual(
      try IOSWalletRootQueries.validate(
        attributes(zeroNumber), requireData: true) as Data?, publicRoot)

    XCTAssertThrowsError(try IOSWalletRootQueries.validate(
      attributes(number(1)), requireData: true))
    XCTAssertThrowsError(try IOSWalletRootQueries.validate(
      attributes("0" as CFString), requireData: true))
  }

  func testRootReadsMapAuthenticationStatusesToTerminalCustodyFailure() throws {
    for status in [errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled] {
      let keychain = MultiWalletRoot64Keychain()
      let roots = IOSWalletRootStore(keychain: keychain)
      let generated = try IOSWalletNative.call(0)
      defer { generated.close() }
      _ = try roots.add(generated)
      keychain.copyFailure = status

      XCTAssertThrowsError(try roots.present()) {
        XCTAssertEqual($0 as? IOSVaultFailure, .custodyCorrupt)
      }
      XCTAssertThrowsError(try roots.withFreshRoot { _ in
        XCTFail("An authentication-required item must never reach the root body")
      }) {
        XCTAssertEqual($0 as? IOSVaultFailure, .custodyCorrupt)
      }
      XCTAssertTrue(keychain.allCopiesForbidAuthenticationUI)
    }

    let keychain = MultiWalletRoot64Keychain()
    let roots = IOSWalletRootStore(keychain: keychain)
    let generated = try IOSWalletNative.call(0)
    defer { generated.close() }
    _ = try roots.add(generated)
    keychain.copyFailure = errSecNotAvailable
    XCTAssertThrowsError(try roots.present()) {
      XCTAssertEqual($0 as? IOSVaultFailure, .unavailable)
    }
    XCTAssertThrowsError(try roots.withFreshRoot { _ in }) {
      XCTAssertEqual($0 as? IOSVaultFailure, .unavailable)
    }
    XCTAssertTrue(keychain.allCopiesForbidAuthenticationUI)
  }

  func testActualCurrentWhenUnlockedRootPassesProductionValidation() throws {
    let fixture = MultiWalletSystemKeychainFixture(label: "current-production-validation")
    defer { XCTAssertTrue([errSecSuccess, errSecItemNotFound].contains(fixture.delete())) }

    let publicRoot = Data(repeating: 0xD4, count: IOSWalletRootQueries.recordBytes)
    let addition = fixture.replacingIdentity(
      in: IOSWalletRootQueries.addition(publicRoot as CFData))
    XCTAssertEqual(SecItemAdd(addition as CFDictionary, nil), errSecSuccess)

    let read = fixture.replacingIdentity(
      in: IOSWalletRootQueries.retrieval(returnData: true))
    var result: CFTypeRef?
    XCTAssertEqual(SecItemCopyMatching(read as CFDictionary, &result), errSecSuccess)
    var attributes = try XCTUnwrap(result as? [String: Any])
    attributes[kSecAttrService as String] = IOSWalletRootIdentity.bound.service
    attributes[kSecAttrAccount as String] = IOSWalletRootIdentity.bound.account

    let validated = try IOSWalletRootQueries.validate(
      attributes as CFDictionary, requireData: true)
    XCTAssertEqual(validated as Data?, publicRoot)
  }

  func testActualCurrentAccessibilityDevicePasscodeACLRemainsOpaqueToValidation() throws {
    let fixture = MultiWalletSystemKeychainFixture(label: "current-accessible-device-passcode")
    defer { XCTAssertTrue([errSecSuccess, errSecItemNotFound].contains(fixture.delete())) }

    let publicRoot = Data(repeating: 0xE5, count: IOSWalletRootQueries.recordBytes)
    let context = LAContext()
    context.interactionNotAllowed = true
    let passcodeAccess = try XCTUnwrap(SecAccessControlCreateWithFlags(
      nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .devicePasscode, nil))
    var addition = fixture.identity
    addition[kSecAttrAccessControl as String] = passcodeAccess
    addition[kSecAttrGeneric as String] = IOSWalletRootIdentity.bound.marker
    addition[kSecValueData as String] = publicRoot
    addition[kSecUseAuthenticationContext as String] = context
    XCTAssertEqual(SecItemAdd(addition as CFDictionary, nil), errSecSuccess)

    var read = fixture.identity
    read[kSecMatchLimit as String] = kSecMatchLimitOne
    read[kSecReturnAttributes as String] = true
    read[kSecReturnData as String] = true
    read[kSecUseAuthenticationContext as String] = freshNoninteractiveContext()
    var result: CFTypeRef?
    XCTAssertEqual(SecItemCopyMatching(read as CFDictionary, &result), errSecSuccess,
      "Simulator ACL enforcement is a separate capability limitation")
    var attributes = try XCTUnwrap(result as? [String: Any])
    XCTAssertEqual(
      attributes[kSecAttrAccessible as String] as? String,
      kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
    let actualAccess = try XCTUnwrap(attributes[kSecAttrAccessControl as String] as CFTypeRef?)
    XCTAssertEqual(CFGetTypeID(actualAccess), SecAccessControlGetTypeID())

    attributes[kSecAttrService as String] = IOSWalletRootIdentity.bound.service
    attributes[kSecAttrAccount as String] = IOSWalletRootIdentity.bound.account
    let validated = try IOSWalletRootQueries.validate(
      attributes as CFDictionary, requireData: true)
    XCTAssertEqual(validated as Data?, publicRoot,
      "Public Security APIs cannot distinguish opaque auth flags at this accessibility")
  }

  func testActualCurrentWhenUnlockedRootDirectNoninteractiveContextCapability() throws {
    let fixture = MultiWalletSystemKeychainFixture(label: "current-direct-uifail")
    defer { XCTAssertTrue([errSecSuccess, errSecItemNotFound].contains(fixture.delete())) }

    let publicRoot = Data(repeating: 0xC3, count: IOSWalletRootQueries.recordBytes)
    var addition = fixture.identity
    addition[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    addition[kSecAttrGeneric as String] = IOSWalletRootIdentity.bound.marker
    addition[kSecValueData as String] = publicRoot
    addition[kSecUseAuthenticationContext as String] = freshNoninteractiveContext()
    XCTAssertEqual(SecItemAdd(addition as CFDictionary, nil), errSecSuccess)

    var read = fixture.identity
    read[kSecMatchLimit as String] = kSecMatchLimitOne
    read[kSecReturnAttributes as String] = true
    read[kSecReturnData as String] = true
    read[kSecUseAuthenticationContext as String] = freshNoninteractiveContext()
    var result: CFTypeRef?
    XCTAssertEqual(SecItemCopyMatching(read as CFDictionary, &result), errSecSuccess)

    let attributes = try XCTUnwrap(result as? [String: Any])
    XCTAssertEqual(attributes[kSecValueData as String] as? Data, publicRoot)
    XCTAssertEqual(
      attributes[kSecAttrAccessible as String] as? String,
      kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
    let actualAccess = try XCTUnwrap(attributes[kSecAttrAccessControl as String] as CFTypeRef?)
    XCTAssertEqual(CFGetTypeID(actualAccess), SecAccessControlGetTypeID())
  }

  func testActualCurrentRootStoreBorrowsRealKeychainDataThroughRustValidation() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let fixture = MultiWalletSystemKeychainFixture(label: "current-root-store-rust")
    defer { XCTAssertTrue([errSecSuccess, errSecItemNotFound].contains(fixture.delete())) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-actual-current-root-\(UUID().uuidString)",
                              isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = MultiWalletSystemRootKeychain(fixture)
    let roots = IOSWalletRootStore(keychain: keychain)
    let store = IOSMultiWalletStore(files: files(directory), roots: roots)
    let generated = try IOSWalletNative.call(0)
    defer { generated.close() }
    _ = try roots.add(generated)

    XCTAssertTrue(try roots.present())
    let checked = try roots.withFreshRoot { root in
      try IOSWalletNative.call(8, root: root)
    }
    defer { checked.close() }
    XCTAssertEqual(checked.outcome, IOSWalletOutcome.ok.rawValue)
    XCTAssertEqual(store.observation().state, .empty)
    XCTAssertTrue(fixture.existsWithoutReadingData())
    XCTAssertTrue(keychain.allOperationsForbidAuthenticationUI)

    XCTAssertEqual(fixture.delete(), errSecSuccess)
    XCTAssertFalse(fixture.existsWithoutReadingData())
  }

  private func descendants(_ view: UIView) -> [UIView] {
    [view] + view.subviews.flatMap(descendants)
  }

  private func recognizedPublicText(in view: UIView) throws -> String {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 3
    let image = UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { _ in
      view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
    }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: try XCTUnwrap(image.cgImage)).perform([request])
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
      .joined(separator: " ")
  }

  func testCompactAccessibilityPINHeaderRendersNoExtraTitle() {
    onMain {
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }!
      let previous = scene.windows.first { $0.isKeyWindow }
      defer { previous?.makeKey() }

      for style in [UIUserInterfaceStyle.light, .dark] {
        for purpose in [IOSWalletPINPurpose.unlock, .current, .set, .delete] {
          let window = UIWindow(windowScene: scene)
          window.overrideUserInterfaceStyle = style
          let presenter = UIViewController()
          presenter.view.backgroundColor = IOSRecoveryStyle.ground
          window.rootViewController = presenter
          window.makeKeyAndVisible()

          let controller = IOSWalletPINViewController(
            purpose: purpose, walletName: "Public fixture wallet", completion: { _ in })
          controller.overrideUserInterfaceStyle = style
          controller.testDisplaySafety = { true }
          if #available(iOS 17.0, *) {
            controller.traitOverrides.preferredContentSizeCategory =
              .accessibilityExtraExtraExtraLarge
          }
          presenter.present(controller, animated: false)
          RunLoop.main.run(until: Date().addingTimeInterval(
            IOSNativeEntryAppearance.duration + 0.12))
          controller.view.frame = CGRect(x: 0, y: 0, width: 320, height: 568)
          controller.view.setNeedsLayout()
          controller.view.layoutIfNeeded()

          let header = controller.testStationaryPhaseChrome[0]
          XCTAssertFalse(descendants(header).compactMap { ($0 as? UILabel)?.text }
            .contains { !$0.isEmpty })
          do {
            XCTAssertTrue(try recognizedPublicText(in: header).isEmpty)
          } catch {
            XCTFail("Could not OCR the rendered compact header: \(error)")
          }

          controller.interrupt()
          RunLoop.main.run(until: Date().addingTimeInterval(0.02))
          window.isHidden = true
          window.rootViewController = nil
        }
      }
    }
  }

  func testColdUnlockControllerRegistersFontsBeforeConstructingLabels() {
    let controller = IOSWalletPINViewController(purpose: .unlock) { _ in }

    XCTAssertNoThrow(controller.loadViewIfNeeded())
    XCTAssertTrue(
      descendants(controller.view).contains { $0 is IOSNativeTextLabel },
      "Cold unlock must construct the native label after registering bundled fonts")
  }

  func testPINPurposesNeverExposeASetupEntry() {
    for purpose in [IOSWalletPINPurpose.unlock, .current, .set, .confirm, .delete, .authorize] {
      let controller = IOSWalletPINViewController(purpose: purpose) { _ in }
      controller.loadViewIfNeeded()
      XCTAssertFalse(descendants(controller.view).contains {
        $0.accessibilityIdentifier == "native.wallet.pin.setup"
          || ($0 as? UIButton)?.title(for: .normal) == "Create or restore a wallet"
      }, "No native PIN purpose may offer setup, including a hidden control")
    }
  }

  func testUnlockHasNoCloseControlAndPINProgressUsesApprovedAccessibilityCopy() {
    let controller = IOSWalletPINViewController(purpose: .unlock) { _ in }
    controller.loadViewIfNeeded()
    let controls = descendants(controller.view).compactMap { $0 as? UIControl }
    XCTAssertFalse(controls.contains {
      $0.accessibilityIdentifier == "native.wallet.pin.cancel"
    })
    let progress = descendants(controller.view).first {
      $0.accessibilityValue == "0 of 6 digits entered"
    }
    XCTAssertNotNil(progress)
    let labels = descendants(controller.view).compactMap { ($0 as? UILabel)?.text }
    XCTAssertEqual(labels.filter { $0 == "Vizor Vault" }.count, 1)
    XCTAssertTrue(labels.contains("Enter a vault’s PIN"))
    XCTAssertFalse(labels.contains("Each PIN opens its own vault (up to 5)."))
    XCTAssertNil(controller.testFeedbackLabel.text)
  }

  func testColdStandalonePINMarkStartsAfterTheDeferredVisibleBoundaryWithoutKeyboard() {
    let controller = IOSWalletPINViewController(purpose: .unlock,
      allowsMethodSelection: true) { _ in }
    controller.testDisplaySafety = { true }
    onMain { enter([], in: controller) }
    defer { onMain { controller.finishPresentation() } }
    let drawing = expectation(for: NSPredicate { _, _ in
      self.onMain {
        let nodes = self.descendants(controller.view)
        guard let mark = nodes.compactMap({ $0 as? IOSVaultLiquidMetalMarkView }).first,
              let metal = self.descendants(mark).compactMap({ $0 as? MTKView }).first else { return false }
        return mark.bounds.size == CGSize(width: 56, height: 56) && !metal.isPaused
      }
    }, evaluatedWith: nil)
    wait(for: [drawing], timeout: 5)
    onMain {
      XCTAssertEqual(controller.testPresentedPINCount, 0)
      XCTAssertFalse(descendants(controller.view).compactMap { $0 as? UITextField }.contains(where: \.isFirstResponder),
        "The initial PIN mark must wake without a password keyboard relayout")
    }
  }

  func testColdUnlockFitsAt320PointsAbove130PercentType() {
    onMain {
      let controller = IOSWalletPINViewController(purpose: .unlock,
        allowsMethodSelection: true) { _ in }
      if #available(iOS 17.0, *) {
        controller.traitOverrides.preferredContentSizeCategory = .extraExtraExtraLarge
      }
      self.enter([], in: controller)
      controller.view.frame = CGRect(x: 0, y: 0, width: 320, height: 740)
      controller.view.layoutIfNeeded()
      XCTAssertGreaterThanOrEqual(UIFont.preferredFont(forTextStyle: .body,
        compatibleWith: controller.traitCollection).pointSize / 17, 1.3)
      let keypad = controller.testKeypadArea.convert(controller.testKeypadArea.bounds, to: controller.view)
      let dots = controller.testIndicators.convert(controller.testIndicators.bounds, to: controller.view)
      XCTAssertLessThanOrEqual(dots.maxY, keypad.minY)
      XCTAssertLessThanOrEqual(keypad.maxY, controller.view.safeAreaLayoutGuide.layoutFrame.maxY)
      XCTAssertNil(controller.testFeedbackLabel.text)
      controller.finishPresentation()
    }
  }

  func testStandaloneUnlockStartsWithPINAndSwitchesWithoutRememberingMethod() {
    onMain {
      var submissions = 0
      let controller = IOSWalletPINViewController(purpose: .unlock,
        allowsMethodSelection: true) { _ in submissions += 1 }
      self.enter([1, 2], in: controller)
      guard let toggle = self.descendants(controller.view).compactMap({ $0 as? UIButton }).first(where: {
        $0.accessibilityIdentifier == "native.wallet.unlock.switch_method" }),
        let field = self.descendants(controller.view).compactMap({ $0 as? UITextField }).first(where: {
          $0.accessibilityIdentifier == "native.wallet.password.input" }) else {
        XCTFail("Cold unlock controls are missing"); return
      }
      XCTAssertEqual(controller.testCredentialMethod, .pin)
      XCTAssertEqual(controller.testPresentedPINCount, 2)
      XCTAssertEqual(toggle.configuration?.title ?? toggle.currentTitle, "Use a password")
      XCTAssertNotNil(toggle.configuration?.image)
      XCTAssertEqual(toggle.configuration?.image?.size, CGSize(width: 16, height: 16))
      XCTAssertEqual(toggle.configuration?.imagePlacement, .leading)
      XCTAssertEqual(toggle.configuration?.imagePadding, 4)
      XCTAssertEqual(toggle.configuration?.contentInsets,
        NSDirectionalEdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 16))
      XCTAssertEqual(toggle.titleLabel?.numberOfLines, 0)
      XCTAssertEqual(toggle.titleLabel?.lineBreakMode, .byWordWrapping)
      XCTAssertEqual(toggle.titleLabel?.font.pointSize,
        IOSWalletPINViewController.methodSwitchTypography.font(compatibleWith: controller.traitCollection).pointSize)
      XCTAssertTrue(toggle.constraints.contains {
        $0.firstAttribute == .height && $0.relation == .greaterThanOrEqual && $0.constant == 44
      })
      XCTAssertFalse(controller.testKeypadArea.isHidden)
      controller.view.layoutIfNeeded()
      XCTAssertGreaterThanOrEqual(toggle.bounds.height, 44)
      XCTAssertGreaterThanOrEqual(toggle.bounds.width, 96)
      XCTAssertLessThan(toggle.bounds.width, controller.view.bounds.width - 48)
      XCTAssertEqual(toggle.convert(toggle.bounds, to: controller.view).midX,
        controller.view.bounds.midX, accuracy: 0.5)
      XCTAssertEqual(toggle.configuration?.background.backgroundColor, UIColor.clear)
      XCTAssertLessThanOrEqual(controller.testKeypadArea.convert(
        controller.testKeypadArea.bounds, to: controller.view).maxY,
        toggle.convert(toggle.bounds, to: controller.view).minY)
      let keypadTop = controller.testKeypadArea.convert(
        controller.testKeypadArea.bounds, to: controller.view).minY
      for visible in [controller.testIndicators, controller.testFeedbackLabel] {
        XCTAssertLessThanOrEqual(visible.convert(visible.bounds, to: controller.view).maxY,
          keypadTop, "Cold PIN progress and guidance must fit above the keypad")
      }
      if let scroll = controller.testPhaseContent.first as? UIScrollView {
        XCTAssertLessThanOrEqual(scroll.contentSize.height, scroll.bounds.height + 0.5,
          "Cold PIN guidance must not sit beneath the overflow fade")
      }
      XCTAssertTrue(self.descendants(controller.view).compactMap { $0 as? UISegmentedControl }
        .allSatisfy(\.isHidden))
      toggle.sendActions(for: .touchUpInside)
      XCTAssertEqual(controller.testCredentialMethod, .password)
      XCTAssertEqual(controller.testPresentedPINCount, 0)
      XCTAssertEqual(toggle.configuration?.title ?? toggle.currentTitle, "Use a 6-digit PIN")
      XCTAssertNotNil(toggle.configuration?.image)
      controller.view.layoutIfNeeded()
      let passwordContinue = self.descendants(controller.view).first {
        $0.accessibilityIdentifier == "native.wallet.password.continue"
      }!
      XCTAssertLessThanOrEqual(passwordContinue.convert(passwordContinue.bounds, to: controller.view).maxY,
        toggle.convert(toggle.bounds, to: controller.view).minY)
      field.text = "PublicFixture1!"
      field.sendActions(for: .editingChanged)
      toggle.sendActions(for: .touchUpInside)
      XCTAssertEqual(controller.testCredentialMethod, .pin)
      XCTAssertTrue(field.text?.isEmpty ?? true)
      XCTAssertTrue(field.isSecureTextEntry)
      XCTAssertEqual(controller.testPresentedPINCount, 0)
      XCTAssertEqual(submissions, 0)
      toggle.sendActions(for: .touchUpInside)
      XCTAssertEqual(controller.testCredentialMethod, .password)
      controller.finishPresentation()
      let fresh = IOSWalletPINViewController(purpose: .unlock,
        allowsMethodSelection: true) { _ in }
      fresh.loadViewIfNeeded()
      XCTAssertEqual(fresh.testCredentialMethod, .pin)
      XCTAssertFalse(fresh.testKeypadArea.isHidden)
      fresh.finishPresentation()
    }
  }

  func testCompactMethodSwitchFitsBothMethodsAtLargeText() {
    onMain {
      for category in [UIContentSizeCategory.large, .accessibilityExtraLarge] {
        let controller = IOSWalletPINViewController(purpose: .unlock,
          allowsMethodSelection: true) { _ in }
        if #available(iOS 17.0, *) {
          controller.traitOverrides.preferredContentSizeCategory = category
        }
        enter([], in: controller)
        defer { controller.finishPresentation() }
        controller.view.frame = CGRect(x: 0, y: 0, width: 320, height: 812)
        guard let toggle = descendants(controller.view).compactMap({ $0 as? UIButton }).first(where: {
          $0.accessibilityIdentifier == "native.wallet.unlock.switch_method"
        }) else { XCTFail("Missing method switch"); return }
        for _ in 0..<2 {
          for _ in 0..<3 { controller.view.setNeedsLayout(); controller.view.layoutIfNeeded() }
          toggle.layoutIfNeeded()
          let frame = toggle.convert(toggle.bounds, to: controller.view)
          XCTAssertGreaterThanOrEqual(frame.width, 96)
          XCTAssertLessThanOrEqual(frame.width, 272.5)
          XCTAssertGreaterThanOrEqual(frame.height, 44)
          XCTAssertEqual(frame.midX, 160, accuracy: 0.5)
          guard let label = toggle.titleLabel else { XCTFail("Missing switch label"); return }
          XCTAssertGreaterThanOrEqual(label.bounds.height + 0.5,
            label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude)).height)
          XCTAssertEqual(toggle.configuration?.background.backgroundColor, UIColor.clear)
          if category == .accessibilityExtraLarge {
            XCTAssertGreaterThanOrEqual(label.font.pointSize / 14, 2)
          } else {
            XCTAssertLessThan(frame.width, 272)
          }
          toggle.sendActions(for: .touchUpInside)
        }
      }
    }
  }

  func testStandaloneMethodSwitchKeepsTheOriginalDelay() {
    let switched = expectation(description: "switch during the existing delay")
    let elapsed = expectation(description: "original delay elapsed")
    var controller: IOSWalletPINViewController!
    var toggle: UIButton!
    var submissions = 0
    onMain {
      controller = IOSWalletPINViewController(purpose: .unlock,
        feedback: .delayed(milliseconds: 1_000), allowsMethodSelection: true) { _ in submissions += 1 }
      controller.loadViewIfNeeded()
      toggle = self.descendants(controller.view).compactMap { $0 as? UIButton }.first {
        $0.accessibilityIdentifier == "native.wallet.unlock.switch_method" }
      XCTAssertNotNil(toggle)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
      toggle?.sendActions(for: .touchUpInside)
      XCTAssertEqual(controller.testCredentialMethod, .password)
      XCTAssertEqual(controller.testDetailLabel.text, "Try again in 0:01")
      let field = self.descendants(controller.view).compactMap { $0 as? UITextField }
        .first { $0.accessibilityIdentifier == "native.wallet.password.input" }
      let reveal = field.flatMap { field in
        self.descendants(field).compactMap { $0 as? UIButton }.first
      }
      XCTAssertFalse(field?.isEnabled ?? true)
      XCTAssertTrue(field?.isSecureTextEntry ?? false)
      XCTAssertFalse(reveal?.isEnabled ?? true)
      reveal?.sendActions(for: .touchUpInside)
      XCTAssertTrue(field?.isSecureTextEntry ?? false,
        "A delayed password field must not reveal through its disabled rightView")
      switched.fulfill()
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
      toggle?.sendActions(for: .touchUpInside)
      XCTAssertEqual(controller.testCredentialMethod, .pin)
      XCTAssertEqual(controller.testPhaseFeedback, .none)
      XCTAssertTrue(self.descendants(controller.view).compactMap { $0 as? UIButton }
        .first { $0.currentTitle == "1" }?.isEnabled ?? false)
      XCTAssertEqual(submissions, 0)
      controller.finishPresentation()
      elapsed.fulfill()
    }
    wait(for: [switched, elapsed], timeout: 3)
  }

  func testPasswordFeedbackIsFullyVisibleWithTheKeyboardVisible() {
    for purpose in [IOSWalletPINPurpose.unlock, .current] {
      var controller: IOSWalletPINViewController!
      onMain {
        controller = IOSWalletPINViewController(purpose: purpose,
          credentialMethod: .password) { _ in }
        self.attachIfNeeded(controller)
      }
      let keyboard = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
        self.onMain {
          controller.view.layoutIfNeeded()
          return controller.view.keyboardLayoutGuide.layoutFrame.height
            > controller.view.safeAreaInsets.bottom + 1
        }
      }, object: nil)
      XCTAssertEqual(XCTWaiter.wait(for: [keyboard], timeout: 4), .completed,
        "Exercise the shortened viewport with the actual software keyboard")
      onMain {
        controller.replace(purpose: purpose, feedback: .mismatch,
          completion: { _ in }, reduceMotion: true)
        controller.view.layoutIfNeeded()
        guard let label = self.descendants(controller.view).compactMap({ $0 as? UILabel }).first(where: {
          $0.accessibilityIdentifier == "native.wallet.password.feedback" }) else {
          XCTFail("Password feedback is missing"); controller.finishPresentation(); return
        }
        XCTAssertEqual(label.text, "That password didn’t open a vault.")
        XCTAssertFalse(label.isHidden)
        XCTAssertGreaterThan(label.bounds.height, 0)
        XCTAssertGreaterThanOrEqual(label.bounds.height, label.intrinsicContentSize.height - 0.5,
          "The scroll content must grow instead of compressing the feedback")
        if let scroll = controller.testPhaseContent.first as? UIScrollView {
          scroll.layoutIfNeeded()
          let rect = label.convert(label.bounds, to: scroll)
          let viewport = scroll.bounds.inset(by: scroll.adjustedContentInset)
          XCTAssertGreaterThanOrEqual(rect.minY, viewport.minY)
          XCTAssertLessThanOrEqual(rect.maxY, viewport.maxY)
          for edge in scroll.subviews where edge.layer is CAGradientLayer && !edge.isHidden {
            XCTAssertFalse(rect.intersects(edge.frame), "Feedback must clear the visible scroll fade")
          }
        } else { XCTFail("Password scroll viewport is missing") }
        controller.finishPresentation()
      }
    }
  }

  func testPasswordPurposeTitlesMatchAndroidAndKeepSelectedMethods() {
    onMain {
      for (purpose, title) in [(IOSWalletPINPurpose.unlock, "Enter your password"),
        (.current, "Enter your current password"), (.set, "Set a password"),
        (.confirm, "Confirm password"), (.authorize, "Enter your password"),
        (.delete, "Enter this vault’s password")] {
        let controller = IOSWalletPINViewController(purpose: purpose,
          credentialMethod: .password) { _ in }
        controller.loadViewIfNeeded()
        XCTAssertEqual(controller.testPromptLabel.text, title)
        XCTAssertEqual(controller.testCredentialMethod, .password)
        XCTAssertTrue(self.descendants(controller.view).first {
          $0.accessibilityIdentifier == "native.wallet.unlock.switch_method" }?.isHidden ?? false)
        controller.finishPresentation()
      }
    }
  }

  func testPINHeaderStaysCenteredWithAndWithoutABackControl() throws {
    for style in [UIUserInterfaceStyle.light, .dark] {
      for purpose in [IOSWalletPINPurpose.unlock, .current, .set, .confirm, .delete, .authorize] {
        let controller = IOSWalletPINViewController(purpose: purpose) { _ in }
        controller.overrideUserInterfaceStyle = style
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        controller.view.layoutIfNeeded()
        let label = try XCTUnwrap(descendants(controller.view)
          .compactMap { $0 as? UILabel }.first { $0.text == purpose.prompt && !$0.isHidden })
        let titleFrame = label.convert(label.bounds, to: controller.view)
        XCTAssertEqual(titleFrame.midX, controller.view.bounds.midX, accuracy: 0.5,
          "The hidden unlock Back must retain a balanced 44pt leading slot")
        let back = try XCTUnwrap(descendants(controller.view).first {
          $0.accessibilityIdentifier == "native.wallet.pin.back"
        })
        XCTAssertEqual(back.isHidden, purpose == .unlock)
      }
    }
  }

  func testNativeSetupContainsCredentialControlsWithoutPublicChoices() throws {
    for method in [IOSWalletCredentialMethod.pin, .password] {
      let controller = IOSWalletPINViewController(purpose: .set,
        showsSetupProgress: true, credentialMethod: method) { _ in }
      controller.loadViewIfNeeded()
      let views = descendants(controller.view)
      XCTAssertFalse(views.contains { $0 is UISwitch })
      XCTAssertFalse(views.contains { $0.accessibilityIdentifier?.hasPrefix("native.wallet.setup.method.") == true })
      XCTAssertFalse(views.compactMap { $0 as? UIButton }.contains {
        $0.currentTitle == "Open Settings" || $0.currentTitle == "Set up" })
      XCTAssertEqual(controller.testCredentialMethod, method)
      controller.finishPresentation(revealing: false)
    }
  }

  func testNativePasswordActionKeepsReadableWidthOnIPad() throws {
    try IOSRecoveryStyle.registerFonts()
    let controller = IOSWalletPINViewController(purpose: .set,
      showsSetupProgress: true, credentialMethod: .password) { _ in }
    controller.loadViewIfNeeded()
    controller.view.frame = CGRect(x: 0, y: 0, width: 1024, height: 1366)
    controller.view.layoutIfNeeded()
    let action = try XCTUnwrap(descendants(controller.view).compactMap { $0 as? UIButton }.first {
      $0.accessibilityIdentifier == "native.wallet.password.continue" })
    XCTAssertEqual(action.bounds.width, 420, accuracy: 1)
    XCTAssertEqual(action.convert(action.bounds, to: controller.view).midX, 512, accuracy: 1)
    controller.finishPresentation(revealing: false)
  }

  func testSetupBiometricPromptDisablesBackWithoutAnotherChoice() throws {
    var terminalResults = 0
    let controller = IOSWalletPINViewController(purpose: .set) { _ in terminalResults += 1 }
    controller.loadViewIfNeeded()
    let back = try XCTUnwrap(descendants(controller.view).compactMap { $0 as? UIButton }
      .first { $0.accessibilityIdentifier == "native.wallet.pin.back" })
    controller.beginSetupBiometricPrompt()
    XCTAssertTrue(back.isHidden)
    XCTAssertFalse(back.isEnabled)
    controller.testRequestBack()
    XCTAssertEqual(terminalResults, 0)
    XCTAssertFalse(descendants(controller.view).contains {
      $0.accessibilityIdentifier == "native.wallet.setup.biometrics.use" ||
      $0.accessibilityIdentifier == "native.wallet.setup.biometrics.not_now"
    })
    controller.replace(purpose: .confirm, feedback: .none, completion: { _ in }, reduceMotion: true)
    XCTAssertFalse(back.isHidden)
    XCTAssertTrue(back.isEnabled)
    controller.finishPresentation()
  }

  func testPasswordSetupEntrySubmitsBoundedCredentialAndRejectsPaste() throws {
    onMain {
      var submitted: IOSWalletPIN?
      let controller = IOSWalletPINViewController(
        purpose: .set, credentialMethod: .password
      ) { result in submitted = try? result.get() }
      controller.loadViewIfNeeded()
      let field = descendants(controller.view).first {
        $0.accessibilityIdentifier == "native.wallet.password.input"
      } as? UITextField
      guard let field else { XCTFail("Password field is missing"); return }
      XCTAssertTrue(field.isSecureTextEntry)
      XCTAssertEqual(field.autocapitalizationType, .none)
      XCTAssertEqual(field.autocorrectionType, .no)
      XCTAssertEqual(field.spellCheckingType, .no)
      XCTAssertEqual(field.smartDashesType, .no)
      XCTAssertEqual(field.smartQuotesType, .no)
      XCTAssertEqual(field.smartInsertDeleteType, .no)
      let reveal = descendants(controller.view).first {
        ($0 as? UIButton)?.accessibilityLabel == "Show password"
      } as? UIButton
      guard let reveal else { XCTFail("Password reveal control is missing"); return }
      if #available(iOS 17.0, *) { XCTAssertEqual(field.inlinePredictionType, .no) }
      reveal.sendActions(for: .touchUpInside)
      XCTAssertFalse(field.isSecureTextEntry)
      if #available(iOS 17.0, *) { XCTAssertEqual(field.inlinePredictionType, .no) }
      reveal.sendActions(for: .touchUpInside)
      XCTAssertTrue(field.isSecureTextEntry)
      XCTAssertFalse(controller.textField(
        field, shouldChangeCharactersIn: NSRange(location: 0, length: 0),
        replacementString: "Password1!"))
      field.text = "Password1!"
      field.sendActions(for: .editingChanged)
      let button = descendants(controller.view).first {
        $0.accessibilityIdentifier == "native.wallet.password.continue"
      } as? UIButton
      guard let button else { XCTFail("Password Continue is missing"); return }
      XCTAssertTrue(button.isEnabled)
      button.sendActions(for: .touchUpInside)
      guard let credential = submitted else { XCTFail("Password was not submitted"); return }
      XCTAssertEqual(credential.method, .password)
      let actual = credential.withBytes { Data(buffer: $0) }
      XCTAssertEqual(actual, Data("Password1!".utf8))
      credential.erase()
    }
  }

  func testLabeledPasswordFieldsKeepLabelsWithoutDuplicatePlaceholders() {
    onMain {
      for purpose in [IOSWalletPINPurpose.set, .confirm, .unlock, .current, .authorize, .delete] {
        let controller = IOSWalletPINViewController(purpose: purpose,
          credentialMethod: .password) { _ in }
        controller.loadViewIfNeeded()
        let fields = self.descendants(controller.view).compactMap { $0 as? UITextField }
        XCTAssertEqual(fields.count, 2)
        for field in fields {
          XCTAssertNil(field.placeholder)
          XCTAssertNil(field.attributedPlaceholder)
          XCTAssertFalse(field.accessibilityLabel?.isEmpty ?? true)
          XCTAssertTrue(self.descendants(field).compactMap { $0 as? UILabel }.contains {
            $0.text == field.accessibilityLabel })
        }
        controller.finishPresentation()
      }
      let setup = IOSWalletPINViewController(purpose: .set, showsSetupProgress: true,
        credentialMethod: .password) { _ in }
      setup.loadViewIfNeeded()
      XCTAssertTrue(self.descendants(setup.view).compactMap { $0 as? UILabel }.contains {
        $0.text == IOSNativeCopy.passwordRequirements && !$0.isHidden })
      XCTAssertEqual(IOSNativeCopy.passwordRequirements,
        "Use 8–64 characters with a letter, number and symbol.")
      setup.finishPresentation()
    }
  }

  func testSetupBiometricGlyphMatchesPresentationSnapshot() {
    for (type, displayName, systemImageName) in [
      (LABiometryType.faceID, "Face ID", "faceid"),
      (LABiometryType.touchID, "Touch ID", "touchid"),
    ] {
      let presentation = IOSVaultBiometrics.presentation(for: type)
      XCTAssertEqual(presentation.displayName, displayName)
      XCTAssertEqual(presentation.systemImageName, systemImageName)
      XCTAssertNotNil(UIImage(systemName: systemImageName))

    }
  }

  private func submitPassword(_ value: String, in controller: IOSWalletPINViewController) {
    let field = descendants(controller.view).first {
      $0.accessibilityIdentifier == "native.wallet.password.input"
    } as? UITextField
    guard let field else { XCTFail("Password field is missing"); return }
    field.text = value
    field.sendActions(for: .editingChanged)
    if let confirmation = descendants(controller.view).first(where: {
      $0.accessibilityIdentifier == "native.wallet.password.confirmation"
    }) as? UITextField, !confirmation.isHidden {
      confirmation.text = value
      confirmation.sendActions(for: .editingChanged)
    }
    let button = descendants(controller.view).first {
      $0.accessibilityIdentifier == "native.wallet.password.continue"
    } as? UIButton
    guard let button else { XCTFail("Password Continue is missing"); return }
    XCTAssertTrue(button.isEnabled)
    button.sendActions(for: .touchUpInside)
  }

  private func onMain<T>(_ body: () -> T) -> T {
    if Thread.isMainThread { return body() }
    return DispatchQueue.main.sync(execute: body)
  }

  private func attachIfNeeded(_ controller: IOSWalletPINViewController) {
    guard controller.viewIfLoaded?.window == nil else { return }
    precondition(Thread.isMainThread)
    guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
      .first(where: { $0.activationState == .foregroundActive }) else {
      XCTFail("An active UIWindowScene is required for native PIN input")
      return
    }
    let window = UIWindow(windowScene: scene)
    let presenter = UIViewController()
    window.rootViewController = presenter
    window.windowLevel = .normal + 1
    window.makeKeyAndVisible()
    var presentationCompleted = false
    presenter.present(controller, animated: false) { presentationCompleted = true }
    let deadline = Date().addingTimeInterval(1)
    while (!presentationCompleted || controller.viewIfLoaded?.window == nil), Date() < deadline {
      _ = RunLoop.main.run(mode: .default, before: min(deadline, Date().addingTimeInterval(0.01)))
    }
    XCTAssertTrue(presentationCompleted)
    XCTAssertNotNil(controller.viewIfLoaded?.window)
    testWindows.append(window)
  }

  private func enter(_ digits: [Int], in controller: IOSWalletPINViewController) {
    attachIfNeeded(controller)
    controller.loadViewIfNeeded()
    for digit in digits {
      let button = descendants(controller.view).compactMap { $0 as? UIButton }
        .first { $0.title(for: .normal) == String(digit) }!
      button.sendActions(for: .touchUpInside)
    }
  }

  private func pin(_ digits: [UInt8]) -> IOSWalletPIN {
    precondition(digits.count == IOSWalletPIN.count)
    let pin = IOSWalletPIN()
    digits.forEach { XCTAssertTrue(pin.append($0)) }
    return pin
  }

  private func checkedRecoveryCredential(
    _ credential: IOSWalletPIN, current: @escaping () -> Bool
  ) throws -> IOSWalletAttemptResult {
    XCTAssertTrue(current())
    XCTAssertEqual(credential.method, .pin)
    try credential.withBytes { XCTAssertEqual($0.count, 6) }
    return IOSWalletAttemptResult(outcome: .ok, delayMilliseconds: 0,
      continuation: Data(repeating: 7, count: 32))
  }

  private func beginCheckedRecovery(
    _ committer: IOSMultiWalletRecoveryCommitter,
    restored: Bool = false,
    token: VaultNativeToken = VaultNativeToken(),
    ready: (() -> Void)? = nil,
    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) {
    committer.beginSetup { result in
      guard case .success = result else { completion(result); return }
      ready?()
      let accepted: Bool
      if restored {
        accepted = committer.completeRestoredDraft(token: token,
          deadline: IOSMonotonicClock.now() + 30, completion: completion)
      } else {
        let answers: [UInt8] = []
        accepted = answers.withUnsafeBytes {
          committer.protectRecovery(token: token, answers: $0,
            deadline: IOSMonotonicClock.now() + 30, completion: completion)
        }
      }
      XCTAssertTrue(accepted, "Only the checked credential may admit the draft")
    }
  }

  private func walletAdditionMetadata(origin: UInt8) throws -> Data {
    try IOSWalletAdditionMetadata(
      origin: origin, setupMonth: "2026-11", walletStart: .none).bytes
  }

  private struct PublicAdditionDraft {
    let token: VaultNativeToken
    let answers: IOSVaultAnswers
  }

  /// Public BIP39 test vector: 23 x abandon, then art. Rust retains the exact
  /// restore draft until production command 14 durably stages it.
  private func publicRestoredDraft() throws -> PublicAdditionDraft {
    var indices = Data(repeating: 0, count: 48)
    indices[47] = 102
    let draft = indices.withUnsafeBytes { vault_custody_restore($0.baseAddress, $0.count) }
    XCTAssertEqual(draft.status, 0)
    return PublicAdditionDraft(token: draft.lease, answers: .restoredDraft())
  }

  /// The normal addition command consumes only the exact all-24 quiz proof.
  private func publicCreatedDraft() throws -> PublicAdditionDraft {
    let draft = vault_custody_create()
    XCTAssertEqual(draft.status, 0)
    try finishCreatedQuiz(draft.lease)
    return PublicAdditionDraft(token: draft.lease, answers: .createdDraft())
  }

  private func publicAdditionDraft(origin: UInt8) throws -> PublicAdditionDraft {
    switch origin {
    case 1: return try publicCreatedDraft()
    case 2: return try publicRestoredDraft()
    default: throw IOSVaultFailure.invalidInput
    }
  }

  private func addPublicWallet(
    to store: IOSMultiWalletStore,
    pin: IOSWalletPIN,
    origin: UInt8,
    current: @escaping () -> Bool = { true }
  ) throws -> IOSWalletAttemptResult {
    let draft = try publicAdditionDraft(origin: origin)
    return try store.addDraft(
      pin: pin, draftToken: draft.token, answers: draft.answers,
      metadata: walletAdditionMetadata(origin: origin), current: current)
  }

  private func selectedReauthorizationStore(
    pins: [[UInt8]],
    authenticate: @escaping (IOSWalletCredentialIdentity, @escaping () -> Bool) throws -> Bool = {
      try IOSVaultBiometrics.shared.authenticateIfEnabled($0, current: $1)
    },
    policyReader: @escaping (IOSWalletCredentialIdentity) throws -> IOSSigningAuthorizationPolicy = {
      try IOSVaultBiometrics.shared.signingPolicy($0)
    }
  ) throws -> (IOSMultiWalletStore, IOSWalletFiles, URL) {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-selected-auth-\(UUID().uuidString)", isDirectory: true)
    let walletFiles = files(directory)
    let store = IOSMultiWalletStore(
      files: walletFiles,
      roots: IOSWalletRootStore(keychain: MultiWalletRoot64Keychain()),
      authenticateBiometricEnrollment: authenticate, signingPolicyReader: policyReader)
    try store.prepareEmptyStore()
    for (index, digits) in pins.enumerated() {
      if index > 0 {
        try store.beginAdditionTransfer(current: { true })
        try store.claimAdditionRecovery()
      }
      assertOK(try addPublicWallet(
        to: store, pin: pin(digits), origin: UInt8(index + 1)))
    }
    return (store, walletFiles, directory)
  }

  private func phraseReauthorizationIntent() -> Data {
    let begun = vault_phrase_reveal_begin()
    XCTAssertEqual(begun.status, 0)
    return IOSSelectedReauthorizationPurpose.phrase.intent(token: begun.handle)
  }

  private func assertOK(_ result: IOSWalletAttemptResult, file: StaticString = #filePath,
                        line: UInt = #line) {
    XCTAssertEqual(result.outcome, .ok, file: file, line: line)
    XCTAssertEqual(result.delayMilliseconds, 0, file: file, line: line)
  }

  func testSelectedAuthorizationSurvivesTemporaryInactivityButNotSelectionLock() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let (store, _, directory) = try selectedReauthorizationStore(
      pins: [[1, 2, 3, 4, 5, 6]])
    defer { try? FileManager.default.removeItem(at: directory) }
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(admission: admission)
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission, testMultiWallet: store)
    let session = try store.selectionSession()
    var ticket: UInt64 = 0
    onMain {
      bridge.didBecomeActive()
      ticket = bridge.selectedAuthorizationMutationTicket()
      XCTAssertTrue(bridge.selectedAuthorizationCanStart())
      XCTAssertTrue(bridge.selectedAuthorizationIsCurrent(ticket, selectedSession: session))
      bridge.willResignActive()
      XCTAssertFalse(bridge.selectedAuthorizationCanStart(),
        "Temporary inactivity must not admit a new protected action")
    }
    XCTAssertEqual(try store.selectionSession(), session)
    XCTAssertTrue(bridge.selectedAuthorizationIsCurrent(ticket, selectedSession: session),
      "A captured authorization must survive authentication-owned inactivity")
    onMain { bridge.didBecomeActive() }
    try store.lockUntilSettled()
    XCTAssertFalse(bridge.selectedAuthorizationIsCurrent(ticket, selectedSession: session),
      "Lock must still revoke the exact captured selection")
  }

  func testSelectedReauthorizationRejectsIncompletePINAndMissingGrantWithoutRead() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let (store, walletFiles, directory) = try selectedReauthorizationStore(
      pins: [[1, 2, 3, 4, 5, 6]])
    defer { try? FileManager.default.removeItem(at: directory) }
    let intent = phraseReauthorizationIntent()
    let session = try store.selectionSession()
    let before = try walletFiles.snapshot()
    let incomplete = IOSWalletPIN()
    [UInt8(1), 2, 3, 4, 5].forEach { XCTAssertTrue(incomplete.append($0)) }

    XCTAssertThrowsError(try store.reauthorizeSelected(
      pin: incomplete, intent: intent, selectedSession: session,
      policy: .credential, deadline: IOSMonotonicClock.now() + 120, current: { true }
    )) { XCTAssertEqual($0 as? IOSVaultFailure, .cancelled) }
    XCTAssertEqual(try walletFiles.snapshot(), before)
    var reads = 0
    XCTAssertThrowsError(try store.withSelectedPayload(
      current: { true }, authorizationIntent: intent, authorizationGrant: Data()
    ) { _ in reads += 1 }) {
      XCTAssertEqual($0 as? IOSVaultFailure, .invalidInput)
    }
    XCTAssertEqual(reads, 0)
  }

  func testSelectedReauthorizationOtherWalletPINMismatchChargesAttempt() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let first = [UInt8(1), 2, 3, 4, 5, 6]
    let second = [UInt8(6), 5, 4, 3, 2, 1]
    let (store, walletFiles, directory) = try selectedReauthorizationStore(
      pins: [first, second])
    defer { try? FileManager.default.removeItem(at: directory) }
    let before = try walletFiles.snapshot().counter
    let result = try store.reauthorizeSelected(
      pin: pin(first), intent: phraseReauthorizationIntent(),
      selectedSession: try store.selectionSession(),
      policy: .credential, deadline: IOSMonotonicClock.now() + 120, current: { true })

    XCTAssertEqual(result.outcome, .mismatch)
    XCTAssertNotEqual(try walletFiles.snapshot().counter, before,
      "A different wallet's PIN must consume the selected vault attempt budget")
  }

  func testSelectedReauthorizationPersistsExactReservationBeforePINProbe() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let (store, walletFiles, directory) = try selectedReauthorizationStore(
      pins: [[1, 2, 3, 4, 5, 6]])
    defer { try? FileManager.default.removeItem(at: directory) }
    let before = try walletFiles.snapshot().counter
    var observedDurableReservation = false

    XCTAssertThrowsError(try store.reauthorizeSelected(
      pin: pin([9, 9, 9, 9, 9, 9]), intent: phraseReauthorizationIntent(),
      selectedSession: try store.selectionSession(),
      policy: .credential, deadline: IOSMonotonicClock.now() + 120, current: {
        if (try? walletFiles.snapshot().counter) != before {
          observedDurableReservation = true
          return false
        }
        return true
      }
    )) { XCTAssertEqual($0 as? IOSVaultFailure, .cancelled) }
    XCTAssertTrue(observedDurableReservation)
    XCTAssertNotEqual(try walletFiles.snapshot().counter, before)
  }

  func testSelectedReauthorizationMatchingGrantIsScopedAndOneUse() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let (store, _, directory) = try selectedReauthorizationStore(
      pins: [[1, 2, 3, 4, 5, 6]])
    defer { try? FileManager.default.removeItem(at: directory) }
    let intent = phraseReauthorizationIntent()
    let authorized = try store.reauthorizeSelected(
      pin: pin([1, 2, 3, 4, 5, 6]), intent: intent,
      selectedSession: try store.selectionSession(),
      policy: .credential, deadline: IOSMonotonicClock.now() + 120, current: { true })
    assertOK(authorized)
    XCTAssertEqual(authorized.continuation.count, 32)
    var reads = 0
    XCTAssertNoThrow(try store.withSelectedPayload(
      current: { true }, authorizationIntent: intent,
      authorizationGrant: authorized.continuation
    ) { payload in
      reads += 1
      XCTAssertEqual(payload.count, IOSVaultQueries.payloadBytes)
    })
    XCTAssertThrowsError(try store.withSelectedPayload(
      current: { true }, authorizationIntent: intent,
      authorizationGrant: authorized.continuation
    ) { _ in reads += 1 }) {
      XCTAssertEqual($0 as? IOSVaultFailure, .cancelled)
    }
    XCTAssertEqual(reads, 1)
  }

  func testSelectedPresentationReadUsesBaseOnlyAndPreservesHiddenAndUnavailable() throws {
    let lifecycle = IOSLifecycleGate()
    let admission = IOSRustAdmission()
    lifecycle.didBecomeActive()
    let foreground = try XCTUnwrap(lifecycle.ticketIfActive())
    func context(_ kind: IOSAvatarContext.Kind) -> IOSAvatarContext {
      IOSAvatarContext(
        network: .mainnet, networkEpoch: 1, kind: kind,
        foreground: foreground, admission: admission.ticket(), session: nil)
    }
    var baseReads = 0

    let base: String? = try IOSSelectedWalletPresentationRead.resolve(context: context(.base)) {
      baseReads += 1
      return "Public base account"
    }
    XCTAssertEqual(base, "Public base account")
    XCTAssertEqual(baseReads, 1)

    let hidden: String? = try IOSSelectedWalletPresentationRead.resolve(context: context(.hidden)) {
      baseReads += 1
      return "must not be read"
    }
    XCTAssertNil(hidden)
    XCTAssertEqual(baseReads, 1, "Hidden presentation reads must not consult the base wallet slot")

    XCTAssertThrowsError(
      try IOSSelectedWalletPresentationRead.resolve(context: nil) {
        baseReads += 1
        return "must not be read"
      } as String?
    ) { error in
      XCTAssertEqual(error as? IOSVaultFailure, .unavailable)
    }
    XCTAssertEqual(baseReads, 1, "Unavailable reads must fail before consulting the base wallet slot")
  }

  func testAccountRevealActualCABIUsesCapturedPolicyWithoutReadGrantAndConsumesExactLease() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    for policy in IOSSigningAuthorizationPolicy.allCases {
      var biometricChecks = 0
      let (store, _, directory) = try selectedReauthorizationStore(
        pins: [[1, 2, 3, 4, 5, 6]], authenticate: { _, current in
          XCTAssertTrue(current())
          biometricChecks += 1
          return false
        }, policyReader: { _ in policy })
      defer { try? FileManager.default.removeItem(at: directory) }
      let intent = Data(repeating: 0x71, count: 32)
      let begun = intent.withUnsafeBytes {
        vault_custody_export_begin(IOSAccountExportKind.account.rawValue, $0.baseAddress, $0.count)
      }
      XCTAssertEqual(begun.status, 0)
      defer { _ = vault_custody_export_cancel(begun.lease) }
      let lease = withUnsafeBytes(of: begun.lease) { Data($0) }
      let premature = vault_custody_export_finish(begun.lease)
      XCTAssertNotEqual(premature.status, 0)
      XCTAssertNil(premature.response.data)
      vault_mobile_free(premature.response)
      let authorized = try store.verifyAccountReveal(
        pin: pin([1, 2, 3, 4, 5, 6]), lease: lease,
        selectedSession: try store.selectionSession(), policy: policy,
        deadline: IOSMonotonicClock.now() + 120, current: { true })
      assertOK(authorized)
      XCTAssertTrue(authorized.continuation.isEmpty)
      XCTAssertNotNil(authorized.credentialIdentity)
      XCTAssertEqual(biometricChecks, policy == .credentialThenBiometrics ? 1 : 0)
      var secretReads = 0
      XCTAssertThrowsError(try store.withSelectedPayload(current: { true }) { _ in secretReads += 1 })
      XCTAssertEqual(secretReads, 0, "Account verification must not authorize command 5 secret access")
      let finished = vault_custody_export_finish(begun.lease)
      XCTAssertEqual(finished.status, 0)
      XCTAssertNotNil(finished.response.data)
      XCTAssertGreaterThan(finished.response.len, 0)
      vault_mobile_free(finished.response)
      let replay = vault_custody_export_finish(begun.lease)
      XCTAssertNotEqual(replay.status, 0)
      XCTAssertNil(replay.response.data)
      vault_mobile_free(replay.response)
      try store.lockUntilSettled()
    }
  }

  func testAccountRevealActualCABIRejectsCancelledLeaseAndStaleAdmissionWithoutBudgetRefund() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let (store, walletFiles, directory) = try selectedReauthorizationStore(pins: [[1, 2, 3, 4, 5, 6]])
    defer { try? FileManager.default.removeItem(at: directory) }
    let session = try store.selectionSession()
    let intent = Data(repeating: 0x72, count: 32)
    let begun = intent.withUnsafeBytes {
      vault_custody_export_begin(IOSAccountExportKind.account.rawValue, $0.baseAddress, $0.count)
    }
    XCTAssertEqual(begun.status, 0)
    defer { _ = vault_custody_export_cancel(begun.lease) }
    let lease = withUnsafeBytes(of: begun.lease) { Data($0) }
    let before = try walletFiles.snapshot()
    XCTAssertThrowsError(try store.verifyAccountReveal(
      pin: pin([1, 2, 3, 4, 5, 6]), lease: lease, selectedSession: session,
      policy: .credential, deadline: IOSMonotonicClock.now() + 120, current: { false })) {
      XCTAssertEqual($0 as? IOSVaultFailure, .cancelled)
    }
    XCTAssertEqual(try walletFiles.snapshot(), before)
    var observedCheckpoint = false
    XCTAssertThrowsError(try store.verifyAccountReveal(
      pin: pin([1, 2, 3, 4, 5, 6]), lease: lease, selectedSession: session,
      policy: .credential, deadline: IOSMonotonicClock.now() + 120, current: {
        if (try? walletFiles.snapshot().counter) != before.counter {
          observedCheckpoint = true
          return false
        }
        return true
      })) {
      XCTAssertEqual($0 as? IOSVaultFailure, .cancelled)
    }
    XCTAssertTrue(observedCheckpoint)
    XCTAssertNotEqual(try walletFiles.snapshot().counter, before.counter)
    XCTAssertEqual(try walletFiles.snapshot().document, before.document)
    let denied = vault_custody_export_finish(begun.lease)
    XCTAssertNotEqual(denied.status, 0)
    XCTAssertNil(denied.response.data)
    vault_mobile_free(denied.response)
    XCTAssertEqual(vault_custody_export_cancel(begun.lease), 0)
    let cancelled = try store.verifyAccountReveal(
      pin: pin([1, 2, 3, 4, 5, 6]), lease: lease, selectedSession: session,
      policy: .credential, deadline: IOSMonotonicClock.now() + 120, current: { true })
    XCTAssertNotEqual(cancelled.outcome, .ok)
    XCTAssertTrue(cancelled.continuation.isEmpty)
  }

  func testPresentationWireRequires154BytesAndPreservesWalletStartAndSessionByteOrder() throws {
    var bytes = Data(repeating: 0, count: 154)
    let name = Data("Account 0".utf8)
    bytes[0] = 0
    bytes[1] = UInt8(name.count)
    bytes.replaceSubrange(2..<(2 + name.count), with: name)
    bytes[130] = 4
    bytes[131] = 1
    bytes[132] = 2
    bytes[133] = 1
    bytes.replaceSubrange(134..<141, with: Data("2026-11".utf8))
    bytes[141] = 1
    bytes.replaceSubrange(142..<146, with: withUnsafeBytes(of: UInt32(202303).bigEndian) { Data($0) })
    bytes.replaceSubrange(146..<154, with: Data([1, 2, 3, 4, 5, 6, 7, 8]))

    let presentation = try bytes.withUnsafeBytes {
      try IOSWalletPresentation($0.bindMemory(to: UInt8.self))
    }
    XCTAssertEqual(presentation.name, "Account 0")
    XCTAssertEqual(presentation.avatar, 4)
    XCTAssertEqual(presentation.month, "2026-11")
    XCTAssertEqual(presentation.walletStart, .month(202303))
    XCTAssertEqual(presentation.session.wire, "0102030405060708")
    XCTAssertEqual(IOSWalletSelectionSession(wire: presentation.session.wire), presentation.session)
    XCTAssertNil(IOSWalletSelectionSession(wire: "010203040506070A"))

    XCTAssertThrowsError(try bytes.prefix(149).withUnsafeBytes {
      try IOSWalletPresentation($0.bindMemory(to: UInt8.self))
    }) { XCTAssertEqual($0 as? IOSVaultFailure, .corrupt) }
  }

  func testPresentationRejectsMonthOutsideSetupMonthButAllowsHeightWithoutHistory() throws {
    func presentation(
      setupMonth: String?, walletStart: IOSWalletStartChoice
    ) -> Data {
      var bytes = Data(repeating: 0, count: 154)
      bytes[132] = 2
      if let setupMonth {
        bytes[133] = 1
        bytes.replaceSubrange(134..<141, with: Data(setupMonth.utf8))
      }
      let wire = walletStart.wire
      bytes[141] = wire.kind
      bytes.replaceSubrange(142..<146,
        with: withUnsafeBytes(of: wire.value.bigEndian) { Data($0) })
      bytes.replaceSubrange(146..<154, with: Data([1, 2, 3, 4, 5, 6, 7, 8]))
      return bytes
    }

    for bytes in [
      presentation(setupMonth: nil, walletStart: .month(202303)),
      presentation(setupMonth: "2023-02", walletStart: .month(202303)),
    ] {
      XCTAssertThrowsError(try bytes.withUnsafeBytes {
        try IOSWalletPresentation($0.bindMemory(to: UInt8.self))
      }) { XCTAssertEqual($0 as? IOSVaultFailure, .corrupt) }
    }

    let height = presentation(setupMonth: nil, walletStart: .height(419200))
    XCTAssertEqual(try height.withUnsafeBytes {
      try IOSWalletPresentation($0.bindMemory(to: UInt8.self))
    }.walletStart, .height(419200))
  }

  func testEffectiveHeightReplyRejectsUnexpectedPublicFieldsAndMalformedExtra() throws {
    let zeroToken = Data(repeating: 0, count: 32)
    let validHeight = withUnsafeBytes(of: UInt32(419200).bigEndian) { Data($0) }
    XCTAssertNil(try IOSMultiWalletStore.decodeSelectedEffectiveHeightReply(
      outcome: IOSWalletOutcome.ok.rawValue,
      token: zeroToken,
      counter: Data(),
      document: Data(),
      extra: Data()))
    XCTAssertEqual(try IOSMultiWalletStore.decodeSelectedEffectiveHeightReply(
      outcome: IOSWalletOutcome.ok.rawValue,
      token: zeroToken,
      counter: Data(),
      document: Data(),
      extra: validHeight), 419200)

    var nonzeroToken = zeroToken
    nonzeroToken[0] = 1
    let invalidReplies = [
      (nonzeroToken, Data(), Data(), Data()),
      (zeroToken, Data([1]), Data(), Data()),
      (zeroToken, Data(), Data([1]), Data()),
      (zeroToken, Data(), Data(), Data([1])),
      (zeroToken, Data(), Data(), Data(repeating: 0, count: 5)),
      (zeroToken, Data(), Data(),
        withUnsafeBytes(of: UInt32(419199).bigEndian) { Data($0) }),
    ]
    for (token, counter, document, extra) in invalidReplies {
      XCTAssertThrowsError(try IOSMultiWalletStore.decodeSelectedEffectiveHeightReply(
        outcome: IOSWalletOutcome.ok.rawValue,
        token: token,
        counter: counter,
        document: document,
        extra: extra
      )) { XCTAssertEqual($0 as? IOSVaultFailure, .storage) }
    }
  }

  func testWalletStartChoiceRejectsNonCanonicalKindValuePairs() throws {
    XCTAssertEqual(try IOSWalletStartChoice(kind: 0, value: 0), .none)
    XCTAssertEqual(try IOSWalletStartChoice(kind: 1, value: 201810), .month(201810))
    XCTAssertEqual(try IOSWalletStartChoice(kind: 2, value: 419200), .height(419200))

    for (kind, value) in [(UInt8(0), UInt32(1)), (1, 201809), (1, 202313),
                          (2, 0), (2, 419199), (3, 0)] {
      XCTAssertThrowsError(try IOSWalletStartChoice(kind: kind, value: value)) {
        XCTAssertEqual($0 as? IOSVaultFailure, .corrupt)
      }
    }
  }

  func testAdditionMetadataUsesFixedThirteenByteWalletStartContract() throws {
    let none = try IOSWalletAdditionMetadata(
      origin: 1, setupMonth: "2026-11", walletStart: .none)
    XCTAssertEqual(none.bytes, Data([1]) + Data("2026-11".utf8) + Data(repeating: 0, count: 5))

    let month = try IOSWalletAdditionMetadata(
      origin: 2, setupMonth: "2026-11", walletStart: .month(202303))
    XCTAssertEqual(month.bytes.count, 13)
    XCTAssertEqual(month.bytes[8], 1)
    XCTAssertEqual(Array(month.bytes[9..<13]), Array(withUnsafeBytes(of: UInt32(202303).bigEndian) { Data($0) }))

    let height = try IOSWalletAdditionMetadata(
      origin: 2, setupMonth: "2026-11", walletStart: .height(UInt32.max))
    XCTAssertEqual(height.bytes[8], 2)
    XCTAssertEqual(Array(height.bytes[9..<13]), [255, 255, 255, 255])

    XCTAssertThrowsError(try IOSWalletAdditionMetadata(
      origin: 1, setupMonth: "2026-11", walletStart: .height(419200)))
    XCTAssertThrowsError(try IOSWalletAdditionMetadata(
      origin: 2, setupMonth: "2026-11", walletStart: .month(202703)))
  }

  func testSetupMetadataChannelV2HidesBaseFieldsAndPublishesResolvedHeight() throws {
    var bytes = Data(repeating: 0, count: 154)
    bytes[132] = 2
    bytes[133] = 1
    bytes.replaceSubrange(134..<141, with: Data("2026-11".utf8))
    bytes[141] = 2
    bytes.replaceSubrange(142..<146,
      with: withUnsafeBytes(of: UInt32(2_041_000).bigEndian) { Data($0) })
    bytes.replaceSubrange(146..<154, with: Data([1, 2, 3, 4, 5, 6, 7, 8]))
    let presentation = try bytes.withUnsafeBytes {
      try IOSWalletPresentation($0.bindMemory(to: UInt8.self))
    }

    let visible = IOSSetupMetadataChannelValue.encode(
      network: .mainnet, presentation: presentation, effectiveHeight: 2_041_000)
    XCTAssertEqual(Set(visible.keys), [
      "version", "network", "origin", "month", "startKind", "startValue",
      "effectiveHeight", "session",
    ])
    XCTAssertEqual(visible["version"] as? Int, 2)
    XCTAssertEqual(visible["origin"] as? String, "restored")
    XCTAssertEqual(visible["startKind"] as? Int, 2)
    XCTAssertEqual(visible["startValue"] as? Int64, 2_041_000)
    XCTAssertEqual(visible["effectiveHeight"] as? Int64, 2_041_000)
    XCTAssertEqual(visible["session"] as? String, "0102030405060708")

    let hidden = IOSSetupMetadataChannelValue.encode(
      network: .mainnet, presentation: nil, effectiveHeight: nil)
    for key in ["origin", "month", "startKind", "startValue", "effectiveHeight", "session"] {
      XCTAssertTrue(hidden[key] is NSNull, "Hidden context exposed \(key)")
    }
  }

  func testNumberedNativePINNameUsesVault() {
    XCTAssertEqual(IOSNativeCopy.walletPINNumberedWalletName(1), "Vault 1")
    XCTAssertEqual(IOSNativeCopy.walletPINNumberedWalletName(5), "Vault 5")
  }

  func testAccountNameChannelValueUsesNullForDefaultReadAndClearWrite() {
    XCTAssertTrue(IOSAccountNameChannelValue.encode(nil) is NSNull)
    XCTAssertTrue(IOSAccountNameChannelValue.encode("") is NSNull)
    XCTAssertEqual(IOSAccountNameChannelValue.encode("Public base account") as? String,
                   "Public base account")
  }

  func testNativeTokenAllocationErasesWhenItsLastDataAliasEnds() {
    let storage = IOSWalletBytes(count: 32)
    for index in 0..<storage.count { storage.pointer[index] = 0x42 }
    autoreleasepool {
      var first: Data? = IOSWalletReply.testOwnedTokenData(storage)
      var second = first
      first!.withUnsafeBytes {
        XCTAssertEqual($0.baseAddress, UnsafeRawPointer(storage.pointer))
        XCTAssertTrue($0.allSatisfy { $0 == 0x42 })
      }
      first = nil
      XCTAssertTrue(storage.withBytes { $0.allSatisfy { $0 == 0x42 } },
                    "A live consumer must keep the original token available")
      second!.withUnsafeBytes {
        XCTAssertEqual($0.baseAddress, UnsafeRawPointer(storage.pointer))
      }
      second = nil
    }
    // The test retains the native owner, so the observed allocation is live.
    XCTAssertTrue(storage.withBytes { $0.allSatisfy { $0 == 0 } })
  }

  func testNativeTokenZeroingCopyDoesNotEraseAnotherLiveConsumer() {
    let storage = IOSWalletBytes(count: 32)
    for index in 0..<storage.count { storage.pointer[index] = 0x24 }
    autoreleasepool {
      var consumer: Data? = IOSWalletReply.testOwnedTokenData(storage)
      var zeroingCopy = consumer!
      zeroingCopy.resetBytes(in: zeroingCopy.startIndex..<zeroingCopy.endIndex)
      XCTAssertTrue(zeroingCopy.allSatisfy { $0 == 0 })
      XCTAssertTrue(consumer!.allSatisfy { $0 == 0x24 })
      XCTAssertTrue(storage.withBytes { $0.allSatisfy { $0 == 0x24 } })
      consumer = nil
    }
    XCTAssertTrue(storage.withBytes { $0.allSatisfy { $0 == 0 } })
  }

  func testSelectedGrantReleaseErasesTheOriginalBufferOnSuccessAndError() throws {
    for fails in [false, true] {
      let cleanup = IOSSelectedWalletAuthorizationPresenter.GrantCleanup()
      let flowResult = cleanup.retainGrant(from: IOSWalletAttemptResult(
        outcome: .ok, delayMilliseconds: 42,
        continuation: Data(repeating: 0x42, count: 32),
        biometricEnrollmentRetired: true))
      XCTAssertTrue(flowResult.continuation.isEmpty,
                    "The retained flow result must not alias the grant during cleanup")
      XCTAssertEqual(flowResult.delayMilliseconds, 42)
      XCTAssertTrue(flowResult.biometricEnrollmentRetired)
      var releaseAddress: UInt = 0
      var releaseCalls = 0
      var erased = false
      cleanup.afterEraseForTesting = { bytes in
        XCTAssertEqual(bytes.count, 32)
        XCTAssertTrue(bytes.allSatisfy { $0 == 0 })
        bytes.withUnsafeBytes {
          XCTAssertEqual(UInt(bitPattern: $0.baseAddress!), releaseAddress,
                         "Cleanup must overwrite the original allocation, not a COW copy")
        }
        erased = true
      }
      let release = {
        try cleanup.release { bytes in
          releaseCalls += 1
          XCTAssertEqual(bytes, Data(repeating: 0x42, count: 32))
          bytes.withUnsafeBytes { releaseAddress = UInt(bitPattern: $0.baseAddress!) }
          if fails { throw IOSVaultFailure.storage }
        }
      }
      if fails { XCTAssertThrowsError(try release()) }
      else { try release() }
      XCTAssertTrue(erased)
      XCTAssertEqual(releaseCalls, 1)
      XCTAssertTrue(cleanup.transfer().isEmpty)
      try cleanup.release { _ in XCTFail("The grant can be released only once") }
    }
  }

  func testSelectedGrantSuccessTransfersOwnershipWithoutErasingTheConsumerCopy() throws {
    let cleanup = IOSSelectedWalletAuthorizationPresenter.GrantCleanup()
    let flowResult = cleanup.retainGrant(from: IOSWalletAttemptResult(
      outcome: .ok, delayMilliseconds: 0, continuation: Data(repeating: 0x24, count: 32)))
    XCTAssertTrue(flowResult.continuation.isEmpty)
    var grant = cleanup.transfer()
    defer { grant.resetBytes(in: grant.startIndex..<grant.endIndex) }
    XCTAssertEqual(grant, Data(repeating: 0x24, count: 32))
    XCTAssertTrue(cleanup.transfer().isEmpty)
    try cleanup.release { _ in XCTFail("Transferred ownership must not be released again") }
  }

  func testPINAttemptCancellationBeforeEntryNeverStartsWorker() {
    let delivered = expectation(description: "cancelled result")
    let drained = expectation(description: "cleanup drained")
    var presented: IOSWalletPINViewController?
    var attempts = 0
    let flow = IOSWalletPINAttemptFlow(
      purpose: .unlock,
      worker: DispatchQueue(label: "multi-wallet-test-never-runs"),
      presenter: { presented = $0 },
      attempt: { _, _ in attempts += 1; throw IOSVaultFailure.storage })

    flow.start { result in
      if case .failure(.cancelled) = result { delivered.fulfill() }
      else { XCTFail("Expected cancellation") }
    }
    XCTAssertNotNil(presented)
    flow.cancel { drained.fulfill() }
    wait(for: [delivered, drained], timeout: 1)
    XCTAssertEqual(attempts, 0)
  }

  func testSelectedAuthorizationCloseBeforeSixDigitsConsumesNoAttemptOrSign() throws {
    let delivered = expectation(description: "selected authorization cancelled")
    let drained = expectation(description: "selected authorization drained")
    var presented: IOSWalletPINViewController?
    var attempts = 0
    var signs = 0
    let flow = IOSWalletPINAttemptFlow(
      purpose: .authorize,
      worker: DispatchQueue(label: "multi-wallet-test-selected-close"),
      presenter: { presented = $0 },
      attempt: { _, _ in
        attempts += 1
        signs += 1
        throw IOSVaultFailure.storage
      })
    flow.start { result in
      if case .failure(.cancelled) = result { delivered.fulfill() }
      else { XCTFail("Expected selected authorization cancellation") }
    }
    let controller = try XCTUnwrap(presented)
    enter([1, 2, 3, 4, 5], in: controller)
    flow.cancel { drained.fulfill() }
    wait(for: [delivered, drained], timeout: 2)
    XCTAssertEqual(attempts, 0)
    XCTAssertEqual(signs, 0)
  }

  func testUnlockHasNoSetupRouteWhileIdleOrWaitingForAnAttempt() throws {
    let started = expectation(description: "unlock attempt started")
    let cancelled = expectation(description: "unlock owner drained")
    let allowReturn = DispatchSemaphore(value: 0)
    var controller: IOSWalletPINViewController?
    let flow = IOSWalletPINAttemptFlow(
      purpose: .unlock,
      worker: DispatchQueue(label: "multi-wallet-test-no-setup"),
      presenter: { controller = $0 },
      attempt: { _, current in
        started.fulfill()
        _ = allowReturn.wait(timeout: .now() + 3)
        XCTAssertFalse(current())
        throw IOSVaultFailure.cancelled
      })
    flow.start { result in
      if case .failure(.cancelled) = result { cancelled.fulfill() }
      else { XCTFail("Expected exact cancellation") }
    }
    let presented = try XCTUnwrap(controller)
    attachIfNeeded(presented)
    let hasSetup = { self.descendants(presented.view).contains {
      $0.accessibilityIdentifier == "native.wallet.pin.setup"
        || ($0 as? UIButton)?.title(for: .normal) == "Create or restore a wallet"
    } }
    XCTAssertFalse(hasSetup())
    enter([1, 2, 3, 4, 5, 6], in: presented)
    wait(for: [started], timeout: 1)
    XCTAssertFalse(hasSetup())
    flow.cancel()
    XCTAssertTrue(presented.testShieldVisible)
    allowReturn.signal()
    wait(for: [cancelled], timeout: 3)
  }

  func testPINAttemptCancellationReportsLateDurableMutationAsSuccess() {
    let started = expectation(description: "worker started")
    let delivered = expectation(description: "cancelled result")
    let cancellationReported = expectation(description: "cancellation reports durable result")
    let allowReturn = DispatchSemaphore(value: 0)
    var presented: IOSWalletPINViewController?
    var cleanupReturned = false
    let flow = IOSWalletPINAttemptFlow(
      purpose: .delete,
      worker: DispatchQueue(label: "multi-wallet-test-in-flight"),
      presenter: { presented = $0 },
      attempt: { _, current in
        started.fulfill()
        _ = allowReturn.wait(timeout: .now() + 2)
        XCTAssertFalse(current())
        return IOSWalletAttemptResult(outcome: .ok, delayMilliseconds: 0, continuation: Data())
      })

    flow.start { result in
      XCTAssertEqual(try? result.get().outcome, .ok)
      delivered.fulfill()
    }
    enter([1, 2, 3, 4, 5, 6], in: presented!)
    wait(for: [started], timeout: 1)
    flow.cancelReporting { result in
      cleanupReturned = true
      XCTAssertEqual(try? result.get().outcome, .ok)
      cancellationReported.fulfill()
    }
    XCTAssertFalse(cleanupReturned)
    allowReturn.signal()
    wait(for: [delivered, cancellationReported], timeout: 2)
    XCTAssertTrue(cleanupReturned)
  }

  func testPINAttemptCancellationPreservesDurableStorageFailure() {
    let started = expectation(description: "worker started")
    let delivered = expectation(description: "storage result")
    let drained = expectation(description: "cleanup drained")
    let allowReturn = DispatchSemaphore(value: 0)
    var presented: IOSWalletPINViewController?
    let flow = IOSWalletPINAttemptFlow(
      purpose: .delete,
      worker: DispatchQueue(label: "multi-wallet-test-durable-failure"),
      presenter: { presented = $0 },
      attempt: { _, current in
        started.fulfill()
        _ = allowReturn.wait(timeout: .now() + 2)
        XCTAssertFalse(current())
        throw IOSVaultFailure.storage
      })

    flow.start { result in
      if case .failure(.storage) = result { delivered.fulfill() }
      else { XCTFail("Durable uncertainty must not be rewritten as cancellation") }
    }
    enter([1, 2, 3, 4, 5, 6], in: presented!)
    wait(for: [started], timeout: 1)
    flow.cancel { drained.fulfill() }
    allowReturn.signal()
    wait(for: [delivered, drained], timeout: 2)
  }

  func testCancelledSuccessfulUnlockLocksLateSelectionBeforeCleanupCompletes() {
    let started = expectation(description: "worker started")
    let locked = expectation(description: "late selection locked")
    let delivered = expectation(description: "cancelled result")
    let drained = expectation(description: "cleanup drained")
    let allowReturn = DispatchSemaphore(value: 0)
    var presented: IOSWalletPINViewController?
    var cleanupCalls = 0
    let flow = IOSWalletPINAttemptFlow(
      purpose: .unlock,
      worker: DispatchQueue(label: "multi-wallet-test-late-unlock"),
      presenter: { presented = $0 },
      attempt: { _, current in
        started.fulfill()
        _ = allowReturn.wait(timeout: .now() + 2)
        XCTAssertFalse(current())
        return IOSWalletAttemptResult(outcome: .ok, delayMilliseconds: 0, continuation: Data())
      },
      revokedSuccessCleanup: {
        cleanupCalls += 1
        locked.fulfill()
      })

    flow.start { result in
      XCTAssertEqual(cleanupCalls, 1)
      if case .failure(.cancelled) = result { delivered.fulfill() }
      else { XCTFail("A revoked successful unlock must report cancellation after relocking") }
    }
    enter([1, 2, 3, 4, 5, 6], in: presented!)
    wait(for: [started], timeout: 1)
    flow.cancel {
      XCTAssertEqual(cleanupCalls, 1)
      drained.fulfill()
    }
    allowReturn.signal()
    wait(for: [locked, delivered, drained], timeout: 2)
  }

  func testPINAttemptRetriesMismatchInsideNativeUI() {
    let retried = expectation(description: "retry presented")
    let delivered = expectation(description: "success delivered")
    var presented: [IOSWalletPINViewController] = []
    var copiedPINs: [[UInt8]] = []
    var attempts = 0
    let flow = IOSWalletPINAttemptFlow(
      purpose: .unlock,
      worker: DispatchQueue(label: "multi-wallet-test-mismatch-retry"),
      presenter: {
        presented.append($0)
        $0.testPhaseChanged = { _, feedback in
          if feedback == .mismatch { retried.fulfill() }
        }
      },
      attempt: { pin, current in
        XCTAssertTrue(current())
        copiedPINs.append(pin.withBytes(Array.init))
        attempts += 1
        return IOSWalletAttemptResult(
          outcome: attempts == 1 ? .mismatch : .ok,
          delayMilliseconds: 0, continuation: Data())
      })
    flow.start { result in
      XCTAssertEqual(try? result.get().outcome, .ok)
      delivered.fulfill()
    }
    enter([9, 8, 7, 6, 5, 4], in: presented[0])
    wait(for: [retried], timeout: 2)
    XCTAssertEqual(presented.count, 1)
    presented[0].loadViewIfNeeded()
    let labels = descendants(presented[0].view).compactMap { ($0 as? UILabel)?.text }
    XCTAssertTrue(labels.contains("That passcode didn’t open a vault."))
    enter([1, 2, 3, 4, 5, 6], in: presented[0])
    wait(for: [delivered], timeout: 2)
    XCTAssertEqual(copiedPINs, [Array("987654".utf8), Array("123456".utf8)])
  }

  func testUnlockBiometricCancellationReturnsToFreshCredentialsWithoutCompletingFlow() {
    let retried = expectation(description: "biometric cancellation restores entry")
    let delivered = expectation(description: "only a fresh authenticated attempt completes")
    var controller: IOSWalletPINViewController!
    var attempts = 0
    var completions = 0
    var oldCover: UIView?
    let flow = IOSWalletPINAttemptFlow(
      purpose: .unlock, allowsMethodSelection: true,
      worker: DispatchQueue(label: "multi-wallet-test-biometric-cancel-retry"),
      presenter: { controller = $0; $0.testDisplaySafety = { true } },
      attempt: { _, current in
        attempts += 1
        XCTAssertTrue(current())
        if attempts == 1 {
          try DispatchQueue.main.sync {
            try controller.beginUnlockBiometricPrompt()
            oldCover = controller.view.subviews.last {
              $0.accessibilityIdentifier == "native.wallet.entry.waiting"
            }
            controller.testPhaseChanged = { _, feedback in
              XCTAssertEqual(feedback, .none)
              retried.fulfill()
            }
          }
          throw IOSVaultFailure.cancelled
        }
        return IOSWalletAttemptResult(outcome: .ok, delayMilliseconds: 0, continuation: Data())
      })
    flow.start { result in
      completions += 1
      XCTAssertEqual(try? result.get().outcome, .ok)
      delivered.fulfill()
    }
    enter([1, 2, 3, 4, 5, 6], in: controller)
    wait(for: [retried], timeout: 2)
    XCTAssertNotNil(oldCover)
    XCTAssertNil(oldCover?.superview)
    XCTAssertFalse(controller.isAwaitingUnlockBiometrics)
    XCTAssertEqual(controller.testPresentedPINCount, 0)
    XCTAssertEqual(attempts, 1)
    XCTAssertEqual(completions, 0)
    controller.testPhaseChanged = nil
    enter([1, 2, 3, 4, 5, 6], in: controller)
    wait(for: [delivered], timeout: 2)
    XCTAssertEqual(attempts, 2)
    XCTAssertEqual(completions, 1)
  }

  func testPINAttemptKeepsUnavailableAuthenticationTerminal() {
    let delivered = expectation(description: "authentication unavailable delivered")
    var presented: [IOSWalletPINViewController] = []
    let flow = IOSWalletPINAttemptFlow(
      purpose: .unlock,
      worker: DispatchQueue(label: "multi-wallet-test-authentication-unavailable"),
      presenter: { presented.append($0) },
      attempt: { _, _ in throw IOSVaultFailure.unavailable })
    flow.start { result in
      if case .failure(.unavailable) = result { delivered.fulfill() }
      else { XCTFail("Unavailable storage must keep the non-keypad fallback") }
    }
    enter([1, 2, 3, 4, 5, 6], in: presented[0])
    wait(for: [delivered], timeout: 2)
    XCTAssertEqual(presented.count, 1)
  }

  func testPINAttemptDelayDisablesKeypadWithoutRetryingKDF() {
    let waitPresented = expectation(description: "wait presented")
    let waitElapsed = expectation(description: "wait elapsed")
    let delivered = expectation(description: "success delivered")
    var presented: [IOSWalletPINViewController] = []
    var attempts = 0
    let flow = IOSWalletPINAttemptFlow(
      purpose: .unlock,
      worker: DispatchQueue(label: "multi-wallet-test-delay-retry"),
      presenter: {
        presented.append($0)
        $0.testPhaseChanged = { _, feedback in
          if case .delayed = feedback { waitPresented.fulfill() }
        }
      },
      attempt: { _, _ in
        attempts += 1
        return IOSWalletAttemptResult(
          outcome: attempts == 1 ? .delayed : .ok,
          delayMilliseconds: attempts == 1 ? 1_000 : 0, continuation: Data())
      })
    flow.start { result in
      XCTAssertEqual(try? result.get().outcome, .ok)
      delivered.fulfill()
    }
    enter([1, 1, 1, 1, 1, 1], in: presented[0])
    wait(for: [waitPresented], timeout: 2)
    XCTAssertEqual(presented.count, 1)
    presented[0].loadViewIfNeeded()
    var digit = descendants(presented[0].view).compactMap { $0 as? UIButton }
      .first { $0.title(for: .normal) == "1" }
    XCTAssertEqual(attempts, 1)
    XCTAssertEqual(digit?.isEnabled, false)
    let labels = descendants(presented[0].view).compactMap { ($0 as? UILabel)?.text }
    XCTAssertTrue(labels.contains("Try again in 0:01"))
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
      digit = self.descendants(presented[0].view).compactMap { $0 as? UIButton }
        .first { $0.title(for: .normal) == "1" }
      XCTAssertEqual(digit?.isEnabled, true)
      XCTAssertEqual(attempts, 1, "The timer must not perform a KDF attempt")
      waitElapsed.fulfill()
    }
    wait(for: [waitElapsed], timeout: 2)
    enter([2, 2, 2, 2, 2, 2], in: presented[0])
    wait(for: [delivered], timeout: 2)
    XCTAssertEqual(attempts, 2)
  }

  func testMismatchResponseShowsItsNewDelayImmediately() {
    let waitPresented = expectation(description: "mismatch delay presented")
    var presented: [IOSWalletPINViewController] = []
    let flow = IOSWalletPINAttemptFlow(
      purpose: .unlock,
      worker: DispatchQueue(label: "multi-wallet-test-mismatch-delay"),
      presenter: {
        presented.append($0)
        $0.testPhaseChanged = { _, feedback in
          if case .delayed = feedback { waitPresented.fulfill() }
        }
      },
      attempt: { _, _ in
        IOSWalletAttemptResult(
          outcome: .mismatch, delayMilliseconds: 1_000, continuation: Data())
      })
    flow.start { result in
      if case .failure(.cancelled) = result {} else {
        XCTFail("A delayed mismatch must remain in native PIN UI")
      }
    }
    enter([1, 1, 1, 1, 1, 1], in: presented[0])
    wait(for: [waitPresented], timeout: 2)
    XCTAssertEqual(presented.count, 1)
    presented[0].loadViewIfNeeded()
    let labels = descendants(presented[0].view).compactMap { ($0 as? UILabel)?.text }
    XCTAssertTrue(labels.contains("Try again in 0:01"))
    let digit = descendants(presented[0].view).compactMap { $0 as? UIButton }
      .first { $0.title(for: .normal) == "1" }
    XCTAssertEqual(digit?.isEnabled, false)
    XCTAssertLessThan(digit?.alpha ?? 1, 0.6)
    XCTAssertEqual(presented[0].testDetailLabel.textColor?.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)),
      IOSVaultFoundation.color(light: IOSVaultFoundation.Light.danger, dark: IOSVaultFoundation.Dark.danger)
        .resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)))
    flow.cancel()
  }

  func testOutcomeMappingNeverTreatsAStorageOrPendingStateAsPINMismatch() {
    XCTAssertEqual(IOSMultiWalletStore.failure(for: .mismatch), .denied)
    XCTAssertEqual(IOSMultiWalletStore.failure(for: .duplicate), .alreadyExists)
    XCTAssertEqual(IOSMultiWalletStore.failure(for: .full), .resourceLimit)
    XCTAssertEqual(NativeBridge.multiWalletChannelCode(.resourceLimit), "vault_wallet_full")
    XCTAssertEqual(IOSVaultFailure.resourceLimit.channelCode, "vault_resource_limit")
    XCTAssertEqual(IOSMultiWalletStore.failure(for: .storage), .storage)
    XCTAssertEqual(IOSMultiWalletStore.failure(for: .stale), .cancelled)
    XCTAssertEqual(IOSMultiWalletStore.failure(for: .pending), .busy)
  }

  func testPublicCapacityReadsNoRootAndNeverMutatesTheStore() throws {
    for count in 0...5 {
      let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("multi-wallet-capacity-\(UUID().uuidString)", isDirectory: true)
      defer { try? FileManager.default.removeItem(at: directory) }
      let walletFiles = files(directory)
      let keychain = MultiWalletRoot64Keychain()
      let store = IOSMultiWalletStore(files: walletFiles,
        roots: IOSWalletRootStore(keychain: keychain))
      XCTAssertFalse(try store.capacityReached())
      var document = Data(repeating: 0, count: IOSWalletFiles.documentBytes)
      document.replaceSubrange(0..<8, with: Data("VVMSTORE".utf8))
      document[9] = 1
      let storeID = Data(repeating: 0x51, count: 16)
      document.replaceSubrange(12..<28, with: storeID)
      for slot in 0..<count { document[64 + slot * 40] = 1 }
      try walletFiles.createDocument(document, storeId: storeID)
      XCTAssertEqual(try store.capacityReached(), count == 5)
      XCTAssertEqual(try walletFiles.snapshot().document, document)
      XCTAssertEqual(keychain.copyCount, 0)
      XCTAssertEqual(keychain.deleteCount, 0)
      document[64] = 2
      try writeProtectedFixture(document, to: directory.appendingPathComponent("wallets.bin"))
      XCTAssertThrowsError(try store.capacityReached())
      XCTAssertEqual(try walletFiles.snapshot().document, document)
      XCTAssertEqual(keychain.copyCount, 0)
      XCTAssertEqual(keychain.deleteCount, 0)
    }
  }

  func testStartupRemovesOnlyAbandonedWalletTemporariesWithoutChangingCurrentState() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-abandoned-temporary-\(UUID().uuidString)",
                              isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = MultiWalletRoot64Keychain()
    let walletFiles = files(directory)
    let store = IOSMultiWalletStore(
      files: walletFiles, roots: IOSWalletRootStore(keychain: keychain))
    try store.prepareEmptyStore()
    let authorization = try store.authorizeDraftPIN(
      pin([1, 2, 3, 4, 5, 6]), interactiveSetup: false, current: { true })
    assertOK(authorization)
    try store.releasePending(authorization.continuation)
    let before = try walletFiles.snapshot()
    let document = try XCTUnwrap(before.document)
    XCTAssertNotNil(before.counter)
    let journal = Data("VVMINIT1".utf8) + Data([1]) + document.subdata(in: 12..<28)
    let journalURL = directory.appendingPathComponent("root.prepare")
    try writeProtectedFixture(journal, to: journalURL)
    let root = keychain.root
    let temporary = directory.appendingPathComponent(
      ".wallet-12345678-1234-1234-1234-123456789abc.tmp")
    let unrelated = directory.appendingPathComponent(".wallet-not-a-uuid.tmp")
    try writeProtectedFixture(Data([0x56]), to: unrelated)

    for size in [0, 1, 128, IOSWalletFiles.documentBytes] {
      try writeProtectedFixture(Data(repeating: 0x5A, count: size), to: temporary)
      XCTAssertEqual(store.observation().state, .empty, "size \(size)")
      XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path), "size \(size)")
      XCTAssertEqual(try walletFiles.snapshot(), before, "size \(size)")
      XCTAssertEqual(try Data(contentsOf: journalURL), journal, "size \(size)")
      XCTAssertEqual(keychain.root, root, "size \(size)")
      XCTAssertEqual(try Data(contentsOf: unrelated), Data([0x56]), "size \(size)")
    }
  }

  func testAbandonedWalletTemporaryLinksNeverRemoveCurrentDocument() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-abandoned-link-\(UUID().uuidString)",
                              isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let walletFiles = files(directory)
    let store = IOSMultiWalletStore(
      files: walletFiles,
      roots: IOSWalletRootStore(keychain: MultiWalletRoot64Keychain()))
    try store.prepareEmptyStore()
    let current = directory.appendingPathComponent("wallets.bin")
    let document = try Data(contentsOf: current)
    let temporary = directory.appendingPathComponent(
      ".wallet-12345678-1234-1234-1234-123456789abc.tmp")

    try FileManager.default.createSymbolicLink(at: temporary, withDestinationURL: current)
    XCTAssertEqual(store.observation().state, .unavailable)
    XCTAssertTrue(try temporary.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true)
    XCTAssertEqual(try Data(contentsOf: current), document)
    try FileManager.default.removeItem(at: temporary)

    try FileManager.default.linkItem(at: current, to: temporary)
    XCTAssertEqual(store.observation().state, .unavailable)
    XCTAssertTrue(FileManager.default.fileExists(atPath: temporary.path))
    XCTAssertEqual(try Data(contentsOf: current), document)
    try FileManager.default.removeItem(at: temporary)
    XCTAssertEqual(store.observation().state, .empty)
  }

  func testAbandonedWalletTemporaryWithoutProtectionDoesNotBlockCurrentDocument() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-abandoned-protection-\(UUID().uuidString)",
                              isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = MultiWalletRoot64Keychain()
    let preparedFiles = files(directory)
    let preparedStore = IOSMultiWalletStore(
      files: preparedFiles, roots: IOSWalletRootStore(keychain: keychain))
    try preparedStore.prepareEmptyStore()
    let before = try preparedFiles.snapshot()
    let temporary = directory.appendingPathComponent(
      ".wallet-12345678-1234-1234-1234-123456789abc.tmp")
    try Data([0x56]).write(to: temporary)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o600], ofItemAtPath: temporary.path)

    let reopenedFiles = IOSWalletFiles(
      directory: directory,
      testProtectionVerification: { location in
        if location.lastPathComponent == temporary.lastPathComponent {
          throw IOSVaultFailure.corrupt
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: location.path)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: location.path, isDirectory: &isDirectory),
              (attributes[.posixPermissions] as? NSNumber)?.intValue ==
                (isDirectory.boolValue ? 0o700 : 0o600),
              try location.resourceValues(forKeys: [.isExcludedFromBackupKey])
                .isExcludedFromBackup == true else {
          throw IOSVaultFailure.corrupt
        }
      })
    reopenedFiles.testFullSync = { _ in 0 }
    let reopenedStore = IOSMultiWalletStore(
      files: reopenedFiles, roots: IOSWalletRootStore(keychain: keychain))

    XCTAssertEqual(reopenedStore.observation().state, .empty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
    XCTAssertEqual(try reopenedFiles.snapshot(), before)
  }

  func testAbandonedWalletTemporaryValidationAndDeletionFailuresRetryWithoutStateChanges() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-abandoned-retry-\(UUID().uuidString)",
                              isDirectory: true)
    defer {
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o700], ofItemAtPath: directory.path)
      try? FileManager.default.removeItem(at: directory)
    }
    let keychain = MultiWalletRoot64Keychain()
    let walletFiles = files(directory)
    let store = IOSMultiWalletStore(
      files: walletFiles, roots: IOSWalletRootStore(keychain: keychain))
    try store.prepareEmptyStore()
    let before = try walletFiles.snapshot()
    let root = keychain.root
    let temporary = directory.appendingPathComponent(
      ".wallet-12345678-1234-1234-1234-123456789abc.tmp")
    try writeProtectedFixture(
      Data(repeating: 0x56, count: IOSWalletFiles.documentBytes + 1), to: temporary)
    XCTAssertEqual(store.observation().state, .unavailable)
    XCTAssertTrue(FileManager.default.fileExists(atPath: temporary.path))
    XCTAssertEqual(try walletFiles.snapshot(), before)
    XCTAssertEqual(keychain.root, root)

    try writeProtectedFixture(Data([0x56]), to: temporary)
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: temporary.path)
    XCTAssertEqual(store.observation().state, .unavailable)
    XCTAssertTrue(FileManager.default.fileExists(atPath: temporary.path))
    XCTAssertEqual(try walletFiles.snapshot(), before)
    XCTAssertEqual(keychain.root, root)

    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
    XCTAssertEqual(store.observation().state, .unavailable)
    XCTAssertTrue(FileManager.default.fileExists(atPath: temporary.path))
    XCTAssertEqual(try walletFiles.snapshot(), before)
    XCTAssertEqual(keychain.root, root)

    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    XCTAssertEqual(store.observation().state, .empty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
    XCTAssertEqual(try walletFiles.snapshot(), before)
    XCTAssertEqual(keychain.root, root)
  }

  func testActualFullSyncPersistsOneCustodyFileWithoutInjectedSuccess() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-real-full-sync-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let walletFiles = files(directory, actualFullSync: true)
    let storeID = Data(repeating: 0x51, count: 16)
    var document = Data(repeating: 0x73, count: IOSWalletFiles.documentBytes)
    document.replaceSubrange(12..<28, with: storeID)

    XCTAssertNoThrow(try walletFiles.createDocument(document, storeId: storeID))
    XCTAssertEqual(try walletFiles.snapshot().document, document)
  }

  func testDocumentReplacementLatchesOnlyAfterRenameAttempt() throws {
    for failedStage in 0..<5 {
      let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("multi-wallet-writer-\(UUID().uuidString)", isDirectory: true)
      defer { try? FileManager.default.removeItem(at: directory) }
      let files = self.files(directory)
      var document = Data(repeating: 0x5A, count: IOSWalletFiles.documentBytes)
      let storeID = Data(repeating: UInt8(failedStage + 1), count: 16)
      document.replaceSubrange(12..<28, with: storeID)
      var stage = 0
      files.testStage = { _ in
        defer { stage += 1 }
        if stage == failedStage { throw IOSVaultFailure.storage }
      }
      XCTAssertThrowsError(try files.createDocument(document, storeId: storeID))
      files.testStage = nil
      let reopened = self.files(directory)
      if failedStage < 2 {
        XCTAssertNoThrow(try reopened.createDocument(document, storeId: storeID),
          "A temp-only failure must not latch document uncertainty")
      } else {
        XCTAssertThrowsError(try reopened.createDocument(document, storeId: storeID),
          "A document rename attempt must block writers from another store instance")
      }
    }
  }

  func testFullSyncFailureFailsClosedWithoutFsyncFallback() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-full-sync-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let files = self.files(directory)
    var calls = 0
    files.testFullSync = { _ in calls += 1; return -1 }
    var document = Data(repeating: 0x71, count: IOSWalletFiles.documentBytes)
    let storeID = Data(repeating: 0x17, count: 16)
    document.replaceSubrange(12..<28, with: storeID)

    XCTAssertThrowsError(try files.createDocument(document, storeId: storeID)) {
      XCTAssertEqual($0 as? IOSVaultFailure, .storage)
    }
    XCTAssertEqual(calls, 1)
    XCTAssertNil(try files.snapshot().document)
  }

  func testClassifiesAllFiveRootAndDocumentOrphanStates() throws {
    func directory() -> URL {
      FileManager.default.temporaryDirectory
        .appendingPathComponent("multi-wallet-orphan-\(UUID().uuidString)", isDirectory: true)
    }
    let absent = directory()
    defer { try? FileManager.default.removeItem(at: absent) }
    XCTAssertEqual(try files(absent).classify(rootPresent: false), .absent)

    let rootOnly = directory()
    defer { try? FileManager.default.removeItem(at: rootOnly) }
    XCTAssertEqual(try files(rootOnly).classify(rootPresent: true), .rootOnly)

    let prepareOnly = directory()
    defer { try? FileManager.default.removeItem(at: prepareOnly) }
    let prepared = files(prepareOnly)
    try prepared.prepareRoot(storeId: Data(repeating: 3, count: 16))
    XCTAssertEqual(try prepared.classify(rootPresent: false), .prepareOnly)

    func writeDocument(_ location: URL, byte: UInt8) throws -> IOSWalletFiles {
      let files = self.files(location)
      var document = Data(repeating: byte, count: IOSWalletFiles.documentBytes)
      document.replaceSubrange(12..<28, with: Data(repeating: byte, count: 16))
      try files.createDocument(document, storeId: Data(repeating: byte, count: 16))
      return files
    }
    let documentOnly = directory()
    defer { try? FileManager.default.removeItem(at: documentOnly) }
    XCTAssertEqual(try writeDocument(documentOnly, byte: 4).classify(rootPresent: false), .documentOnly)

    let both = directory()
    defer { try? FileManager.default.removeItem(at: both) }
    XCTAssertEqual(try writeDocument(both, byte: 5).classify(rootPresent: true), .both)
  }

  func testOrphanObservationsAllowOnlySafeSetupConvergence() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }

    func directory(_ state: String) -> URL {
      FileManager.default.temporaryDirectory
        .appendingPathComponent("multi-wallet-observation-\(state)-\(UUID().uuidString)",
                                isDirectory: true)
    }

    let rootOnlyDirectory = directory("root-only")
    defer { try? FileManager.default.removeItem(at: rootOnlyDirectory) }
    let rootOnlyStore = IOSMultiWalletStore(
      files: files(rootOnlyDirectory),
      roots: IOSWalletRootStore(keychain: MultiWalletRoot64Keychain()))
    let orphanRoot = try IOSWalletNative.call(0)
    defer { orphanRoot.close() }
    let orphanStoreId = try orphanRoot.withExtra { root -> Data in
      Data(bytes: try XCTUnwrap(root.baseAddress).advanced(by: 16), count: 16)
    }
    try rootOnlyStore.files.prepareRoot(storeId: orphanStoreId)
    XCTAssertEqual(try rootOnlyStore.roots.add(orphanRoot), orphanStoreId)
    XCTAssertEqual(try rootOnlyStore.state(), .rootOnly)
    XCTAssertEqual(rootOnlyStore.observation().state, .empty)
    XCTAssertEqual(try rootOnlyStore.state(), .rootOnly,
                   "Observation must not reap the leftover root")
    try rootOnlyStore.prepareEmptyStore()
    XCTAssertEqual(try rootOnlyStore.state(), .both)

    let preservedRoot = try XCTUnwrap((rootOnlyStore.roots.keychain as? MultiWalletRoot64Keychain)?.root)
    let firstProbe = try rootOnlyStore.authorizeDraftPIN(
      pin([1, 2, 3, 4, 5, 6]), interactiveSetup: false, current: { true })
    XCTAssertEqual(firstProbe.outcome, .ok)
    XCTAssertEqual(firstProbe.continuation.count, 32)
    try rootOnlyStore.releasePending(firstProbe.continuation)
    let checkpoint = try XCTUnwrap(rootOnlyStore.files.snapshot().counter)
    try FileManager.default.removeItem(
      at: rootOnlyDirectory.appendingPathComponent("wallets.bin"))
    XCTAssertEqual(try rootOnlyStore.state(), .rootOnly)
    XCTAssertEqual(rootOnlyStore.observation().state, .empty)
    try rootOnlyStore.prepareEmptyStore()
    XCTAssertEqual(try rootOnlyStore.state(), .both)
    XCTAssertEqual((rootOnlyStore.roots.keychain as? MultiWalletRoot64Keychain)?.root,
                   preservedRoot)
    XCTAssertEqual(try rootOnlyStore.files.snapshot().counter, checkpoint)
    let preservedProbe = try rootOnlyStore.authorizeDraftPIN(
      pin([6, 5, 4, 3, 2, 1]), interactiveSetup: false, current: { true })
    XCTAssertEqual(preservedProbe.outcome, .ok)
    XCTAssertEqual(preservedProbe.continuation.count, 32)
    try rootOnlyStore.releasePending(preservedProbe.continuation)

    let prepareOnlyDirectory = directory("prepare-only")
    defer { try? FileManager.default.removeItem(at: prepareOnlyDirectory) }
    let prepareOnlyFiles = files(prepareOnlyDirectory)
    try prepareOnlyFiles.prepareRoot(storeId: Data(repeating: 0x31, count: 16))
    let prepareOnlyStore = IOSMultiWalletStore(
      files: prepareOnlyFiles,
      roots: IOSWalletRootStore(keychain: MultiWalletRoot64Keychain()))
    XCTAssertEqual(try prepareOnlyStore.state(), .prepareOnly)
    XCTAssertEqual(prepareOnlyStore.observation().state, .empty)
    XCTAssertEqual(try prepareOnlyStore.state(), .prepareOnly,
                   "Observation must not clear the preparation journal")
    try prepareOnlyStore.prepareEmptyStore()
    XCTAssertEqual(try prepareOnlyStore.state(), .both)

    let documentOnlyDirectory = directory("document-only")
    defer { try? FileManager.default.removeItem(at: documentOnlyDirectory) }
    let documentOnlyFiles = files(documentOnlyDirectory)
    let documentRoot = try IOSWalletNative.call(0)
    defer { documentRoot.close() }
    let storeId = try documentRoot.withExtra { root -> Data in
      Data(bytes: try XCTUnwrap(root.baseAddress).advanced(by: 16), count: 16)
    }
    let emptyDocument = try documentRoot.withExtra { root in
      try IOSWalletNative.call(1, root: root)
    }
    defer { emptyDocument.close() }
    XCTAssertEqual(emptyDocument.outcome, IOSWalletOutcome.ok.rawValue)
    try documentOnlyFiles.createDocument(emptyDocument.document, storeId: storeId)
    let documentOnlyStore = IOSMultiWalletStore(
      files: documentOnlyFiles,
      roots: IOSWalletRootStore(keychain: MultiWalletRoot64Keychain()))
    XCTAssertEqual(try documentOnlyFiles.classify(rootPresent: false), .documentOnly)
    let before = try documentOnlyFiles.snapshot()
    XCTAssertEqual(try documentOnlyStore.state(), .documentOnly)
    XCTAssertEqual(documentOnlyStore.observation().state, .missing)
    XCTAssertThrowsError(try documentOnlyStore.prepareEmptyStore()) {
      XCTAssertEqual($0 as? IOSVaultFailure, .custodyMissing)
    }
    XCTAssertEqual(try documentOnlyFiles.snapshot(), before)

    let malformedDirectory = directory("malformed")
    defer { try? FileManager.default.removeItem(at: malformedDirectory) }
    try FileManager.default.createDirectory(
      at: malformedDirectory, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    try Data([0x01]).write(to: malformedDirectory.appendingPathComponent("wallets.bin"))
    let malformedStore = IOSMultiWalletStore(
      files: files(malformedDirectory),
      roots: IOSWalletRootStore(keychain: MultiWalletRoot64Keychain()))
    XCTAssertEqual(malformedStore.observation().state, .corrupt)
  }

  func testTransientProtectedRootQueryFailurePreservesEmptyDocumentAndRetries() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-empty-data-refusal-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = MultiWalletRoot64Keychain()
    let walletFiles = files(directory)
    let store = IOSMultiWalletStore(files: walletFiles, roots: IOSWalletRootStore(keychain: keychain))
    try store.prepareEmptyStore()
    keychain.protectedCopyFailure = errSecInteractionNotAllowed
    keychain.resetMetrics()

    let root = keychain.root
    let before = try walletFiles.snapshot()
    let failed = store.observation()
    XCTAssertEqual(failed.state, .unavailable)
    XCTAssertEqual(failed.issue, .interactionRequired)
    XCTAssertEqual(keychain.root, root)
    XCTAssertEqual(try walletFiles.snapshot(), before)
    XCTAssertEqual(keychain.protectedCopyCount, 1)
    XCTAssertEqual(keychain.deleteCount, 0)
    XCTAssertTrue(keychain.allCopiesForbidAuthenticationUI)

    keychain.protectedCopyFailure = nil
    XCTAssertEqual(store.observation().state, .empty)
    XCTAssertEqual(keychain.root, root)
    XCTAssertEqual(try walletFiles.snapshot(), before)
    XCTAssertEqual(keychain.deleteCount, 0)
  }

  func testTransientRootQueryFailuresPreserveAllEmptyStoreShapesAndRetry() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let failures: [(OSStatus, IOSVaultInspectionIssue)] = [
      (errSecInteractionNotAllowed, .interactionRequired),
      (errSecAuthFailed, .keychainFailure),
      (errSecUserCanceled, .keychainFailure),
      (errSecNotAvailable, .keychainUnavailable),
      (errSecDecode, .keychainCorrupt),
    ]

    func contents(_ directory: URL) throws -> [String: Data] {
      guard FileManager.default.fileExists(atPath: directory.path) else { return [:] }
      return try Dictionary(uniqueKeysWithValues: FileManager.default
        .contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        .map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
    }

    for shape in ["absent", "root-only", "zero-slot"] {
      for (status, issue) in failures {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
          "multi-wallet-query-failure-\(shape)-\(status)-\(UUID().uuidString)",
          isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let keychain = MultiWalletRoot64Keychain()
        let walletFiles = files(directory)
        let store = IOSMultiWalletStore(
          files: walletFiles, roots: IOSWalletRootStore(keychain: keychain))
        switch shape {
        case "root-only":
          try installSyntheticRoot(store)
        case "zero-slot":
          try store.prepareEmptyStore()
        default:
          break
        }
        let rootBefore = keychain.root
        let filesBefore = try contents(directory)
        keychain.resetMetrics()
        if shape == "absent" {
          keychain.preflightCopyFailure = status
        } else {
          keychain.copyFailure = status
        }

        let failed = store.observation()
        XCTAssertEqual(failed.state, .unavailable, "\(shape) status \(status)")
        XCTAssertEqual(failed.issue, issue, "\(shape) status \(status)")
        XCTAssertEqual(keychain.root, rootBefore, "\(shape) status \(status)")
        XCTAssertEqual(try contents(directory), filesBefore, "\(shape) status \(status)")
        XCTAssertEqual(keychain.deleteCount, 0, "\(shape) status \(status)")

        keychain.preflightCopyFailure = nil
        keychain.copyFailure = nil
        let recovered = store.observation()
        XCTAssertEqual(recovered.state, .empty, "\(shape) status \(status)")
        XCTAssertNil(recovered.issue, "\(shape) status \(status)")
        XCTAssertEqual(keychain.root, rootBefore, "\(shape) status \(status)")
        XCTAssertEqual(try contents(directory), filesBefore, "\(shape) status \(status)")
        XCTAssertEqual(keychain.deleteCount, 0, "\(shape) status \(status)")
      }
    }
  }

  func testCurrentAttributesWithShortRootPreserveEmptyDocumentDuringObservation() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-empty-short-root-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = MultiWalletRoot64Keychain()
    let walletFiles = files(directory)
    let store = IOSMultiWalletStore(files: walletFiles, roots: IOSWalletRootStore(keychain: keychain))
    try store.prepareEmptyStore()
    keychain.protectedReadPrefixLength = 63
    keychain.resetMetrics()

    let before = try walletFiles.snapshot()
    let root = keychain.root
    let observed = store.observation()
    XCTAssertEqual(observed.state, .unavailable)
    XCTAssertEqual(observed.issue, .keychainCorrupt)
    XCTAssertEqual(keychain.protectedCopyCount, 1)
    XCTAssertEqual(keychain.deleteCount, 0)
    XCTAssertEqual(keychain.root, root)
    XCTAssertEqual(try walletFiles.snapshot(), before)
    XCTAssertTrue(keychain.allCopiesForbidAuthenticationUI)
  }

  func testTransientOccupiedInspectionFailureRetriesToLockedWithoutDeletion() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-occupied-inspection-retry-\(UUID().uuidString)",
                              isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = MultiWalletRoot64Keychain()
    let walletFiles = files(directory)
    let store = IOSMultiWalletStore(
      files: walletFiles, roots: IOSWalletRootStore(keychain: keychain))
    try store.prepareEmptyStore()
    assertOK(try addPublicWallet(
      to: store, pin: pin([1, 2, 3, 4, 5, 6]), origin: 1))
    let before = try walletFiles.snapshot()
    let root = keychain.root

    keychain.copyFailure = errSecNotAvailable
    XCTAssertEqual(store.observation().state, .unavailable)
    keychain.copyFailure = nil
    XCTAssertEqual(store.observation().state, .locked)
    XCTAssertEqual(try walletFiles.snapshot(), before)
    XCTAssertEqual(keychain.root, root)
    XCTAssertEqual(keychain.deleteCount, 0)
  }

  func testDocumentOnlyOccupiedStorageIsNeverReconciledAsEmpty() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-document-only-occupied-\(UUID().uuidString)",
                              isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = MultiWalletRoot64Keychain()
    let walletFiles = files(directory)
    let store = IOSMultiWalletStore(
      files: walletFiles, roots: IOSWalletRootStore(keychain: keychain))
    try store.prepareEmptyStore()
    assertOK(try addPublicWallet(
      to: store, pin: pin([1, 2, 3, 4, 5, 6]), origin: 1))
    let before = try walletFiles.snapshot()
    XCTAssertEqual(keychain.delete(IOSWalletRootQueries.removal()), errSecSuccess)

    for _ in 0..<3 {
      XCTAssertEqual(store.observation().state, .missing)
    }
    XCTAssertEqual(try walletFiles.snapshot(), before)
    XCTAssertNil(keychain.root)
    XCTAssertEqual(keychain.deleteCount, 1, "Only the fixture removed its root")
  }

  func testUnusableRootPreservesOccupiedDocumentAcrossInspectionRetries() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-unusable-occupied-\(UUID().uuidString)",
                              isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = MultiWalletRoot64Keychain()
    let walletFiles = files(directory)
    let store = IOSMultiWalletStore(
      files: walletFiles, roots: IOSWalletRootStore(keychain: keychain))
    try store.prepareEmptyStore()
    assertOK(try addPublicWallet(
      to: store, pin: pin([1, 2, 3, 4, 5, 6]), origin: 1))
    let before = try walletFiles.snapshot()
    let root = keychain.root

    keychain.copyFailure = errSecInteractionNotAllowed
    keychain.resetMetrics()
    for _ in 0..<3 {
      XCTAssertThrowsError(try store.state())
      XCTAssertEqual(store.observation().state, .unavailable)
    }
    XCTAssertEqual(try walletFiles.snapshot(), before)
    XCTAssertEqual(keychain.root, root)
    XCTAssertEqual(keychain.copyCount, 6)
    XCTAssertEqual(keychain.deleteCount, 0,
      "An occupied document must never admit unusable-root retirement")
    XCTAssertTrue(keychain.allCopiesForbidAuthenticationUI)
  }

  func testUnreadableRootPreservesOccupiedDocumentAndFailsProtectedOpenWithoutUi() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-occupied-data-refusal-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = MultiWalletRoot64Keychain()
    let walletFiles = files(directory)
    let store = IOSMultiWalletStore(files: walletFiles, roots: IOSWalletRootStore(keychain: keychain))
    try store.prepareEmptyStore()
    assertOK(try addPublicWallet(
      to: store, pin: pin([1, 2, 3, 4, 5, 6]), origin: 1))
    let before = try walletFiles.snapshot()
    let root = keychain.root
    keychain.protectedCopyFailure = errSecInteractionNotAllowed
    keychain.resetMetrics()

    XCTAssertEqual(store.observation().state, .locked)
    XCTAssertEqual(keychain.protectedCopyCount, 0,
      "Occupied passive observation must not add a protected Root64 read")
    XCTAssertThrowsError(try store.perform(kind: .unlock, pin: pin([1, 2, 3, 4, 5, 6]), current: { true })) {
      XCTAssertEqual($0 as? IOSVaultFailure, .custodyCorrupt)
    }
    XCTAssertEqual(try walletFiles.snapshot(), before)
    XCTAssertEqual(keychain.root, root)
    XCTAssertEqual(keychain.protectedCopyCount, 1)
    assertBoundedNoninteractiveCopies(keychain, copies: 2, deletes: 0)
  }

  func testUnusableRootPreservesMalformedStorageAcrossInspectionRetries() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-unusable-malformed-\(UUID().uuidString)",
                              isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = MultiWalletRoot64Keychain()
    let store = IOSMultiWalletStore(
      files: files(directory), roots: IOSWalletRootStore(keychain: keychain))
    try installSyntheticRoot(store)
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let documentURL = directory.appendingPathComponent("wallets.bin")
    try writeProtectedFixture(Data([0xA5]), to: documentURL)
    let root = keychain.root

    keychain.copyFailure = errSecInteractionNotAllowed
    keychain.resetMetrics()
    for _ in 0..<3 {
      XCTAssertThrowsError(try store.state())
      let observation = store.observation()
      XCTAssertEqual(observation.state, .unavailable)
      XCTAssertEqual(observation.issue, .interactionRequired)
    }
    XCTAssertEqual(try Data(contentsOf: documentURL), Data([0xA5]))
    XCTAssertEqual(keychain.root, root)
    XCTAssertEqual(keychain.copyCount, 6)
    XCTAssertEqual(keychain.deleteCount, 0)
    XCTAssertTrue(keychain.allCopiesForbidAuthenticationUI)
  }

  func testNormalRootInventoryNeverDeletesAndKeepsCopiesBounded() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-normal-root-inventory-\(UUID().uuidString)",
                              isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = MultiWalletRoot64Keychain()
    let store = IOSMultiWalletStore(
      files: files(directory), roots: IOSWalletRootStore(keychain: keychain))
    try installSyntheticRoot(store)
    let root = keychain.root
    keychain.resetMetrics()

    for _ in 0..<3 {
      XCTAssertEqual(try store.state(), .rootOnly)
      XCTAssertEqual(store.observation().state, .empty)
    }
    XCTAssertEqual(keychain.root, root)
    assertBoundedNoninteractiveCopies(keychain, copies: 12, deletes: 0)
    XCTAssertEqual(keychain.protectedCopyCount, 6,
      "Each observation performs one bounded data-bearing Root64 validation")
  }

  func testFailedFirstDocumentWriteRetriesWithAuthenticatedExactRootRead() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-first-write-retry-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = MultiWalletRoot64Keychain()
    let files = self.files(directory)
    let store = IOSMultiWalletStore(files: files, roots: IOSWalletRootStore(keychain: keychain))
    var writes = 0
    files.testStage = { stage in
      guard case .written = stage else { return }
      writes += 1
      if writes == 3 { throw IOSVaultFailure.storage }
    }
    XCTAssertThrowsError(try store.prepareEmptyStore())
    let retainedRoot = try XCTUnwrap(keychain.root)
    files.testStage = nil

    XCTAssertNoThrow(try store.prepareEmptyStore())
    XCTAssertEqual(try store.state(), .both)
    XCTAssertEqual(keychain.root, retainedRoot)
  }

  func testFailedAbsentAndPrepareOnlyFirstWritesRetryInProcess() throws {
    for startsPrepared in [false, true] {
      let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent(
          "multi-wallet-setup-first-write-\(startsPrepared)-\(UUID().uuidString)",
          isDirectory: true)
      defer { try? FileManager.default.removeItem(at: directory) }
      let keychain = MultiWalletRoot64Keychain()
      let walletFiles = files(directory)
      if startsPrepared {
        try walletFiles.prepareRoot(storeId: Data(repeating: 0x31, count: 16))
      }
      let store = IOSMultiWalletStore(
        files: walletFiles, roots: IOSWalletRootStore(keychain: keychain))
      var failed = false
      walletFiles.testStage = { stage in
        guard case .written = stage, !failed else { return }
        failed = true
        throw IOSVaultFailure.storage
      }

      XCTAssertThrowsError(try store.prepareEmptyStore())
      XCTAssertTrue(failed)
      XCTAssertNil(keychain.root)
      walletFiles.testStage = nil
      XCTAssertNoThrow(try store.prepareEmptyStore())
      XCTAssertEqual(try store.state(), .both)
    }
  }

  private func driveRecoveryEntryPIN(
    _ bridge: NativeBridge, draft: @escaping () -> VaultNativeToken,
    finish: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) throws {
    let presented = expectation(description: "native entry PIN")
    let confirm = expectation(description: "native entry confirmation")
    var controller: IOSWalletPINViewController?
    onMain {
      XCTAssertTrue(bridge.testBeginRestoredMultiWalletRecovery(
        token: draft,
        presentPIN: { purpose, feedback, method, completion in
          XCTAssertEqual(purpose, .set)
          XCTAssertEqual(feedback, .none)
          let pad = IOSWalletPINViewController(
            purpose: purpose, feedback: feedback, completion: completion)
          pad.testPhaseChanged = { nextPurpose, _ in
            if nextPurpose == .confirm { confirm.fulfill() }
          }
          controller = pad
          presented.fulfill()
          return pad
        }, completion: finish))
    }
    wait(for: [presented], timeout: 2)
    let pad = try XCTUnwrap(controller)
    enter([1, 2, 3, 4, 5, 6], in: pad)
    wait(for: [confirm], timeout: 2)
    enter([1, 2, 3, 4, 5, 6], in: pad)
  }

  func testActualRecoveryEntryRetriesAfterUnclaimedSetupTempFailure() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-entry-retry-\(UUID().uuidString)",
                              isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = MultiWalletRoot64Keychain()
    let walletFiles = files(directory)
    let store = IOSMultiWalletStore(
      files: walletFiles, roots: IOSWalletRootStore(keychain: keychain))
    let admission = IOSRustAdmission()
    let gate = IOSVaultStorageGate()
    let coordinator = IOSVaultCoordinator(admission: admission, storageGate: gate)
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission, testMultiWallet: store)
    var failed = false
    walletFiles.testStage = { stage in
      guard case .written = stage, !failed else { return }
      failed = true
      throw IOSVaultFailure.storage
    }

    func restoredDraft() -> VaultNativeToken {
      var indices = Data(repeating: 0, count: 48)
      indices[47] = 102
      let draft = indices.withUnsafeBytes {
        vault_custody_restore($0.baseAddress, $0.count)
      }
      XCTAssertEqual(draft.status, 0)
      return draft.lease
    }

    let first = expectation(description: "unclaimed setup temp failure returned")
    try driveRecoveryEntryPIN(bridge, draft: {
      XCTFail("Setup storage failure must happen before draft creation")
      return VaultNativeToken()
    }) { result in
      if case .failure(.unavailable) = result {} else {
        XCTFail("Expected retryable unavailable result, got \(result)")
      }
      first.fulfill()
    }
    wait(for: [first], timeout: 4)
    XCTAssertTrue(failed)
    XCTAssertNil(keychain.root)
    XCTAssertNil(try walletFiles.snapshot().document)
    XCTAssertNil(try walletFiles.snapshot().counter)
    XCTAssertFalse(bridge.testRecoveryAdmissionHasFault)
    XCTAssertFalse(gate.hasCleanupFault)
    XCTAssertNoThrow(try gate.reserveOwner().close())

    walletFiles.testStage = nil
    let completed = expectation(description: "new recovery committer completed")
    try driveRecoveryEntryPIN(bridge, draft: restoredDraft) { result in
      if case .failure(let failure) = result {
        XCTFail("Expected whole-app recovery retry to succeed: \(failure)")
      }
      completed.fulfill()
    }
    wait(for: [completed], timeout: 6)
    XCTAssertTrue(try walletFiles.startupHint())
    XCTAssertFalse(bridge.testRecoveryAdmissionHasFault)
    XCTAssertFalse(gate.hasCleanupFault)
    XCTAssertNoThrow(try gate.reserveOwner().close())
  }

  func testActualRecoveryEntryDocumentMayWriteFailureBlocksStorageGate() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-entry-may-write-\(UUID().uuidString)",
                              isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let walletFiles = files(directory)
    let store = IOSMultiWalletStore(
      files: walletFiles,
      roots: IOSWalletRootStore(keychain: MultiWalletRoot64Keychain()))
    let admission = IOSRustAdmission()
    let gate = IOSVaultStorageGate()
    let coordinator = IOSVaultCoordinator(admission: admission, storageGate: gate)
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission, testMultiWallet: store)
    var replacements = 0
    walletFiles.testStage = { stage in
      guard case .replaced = stage else { return }
      replacements += 1
      if replacements == 3 { throw IOSVaultFailure.storage }
    }
    let completed = expectation(description: "document may-write setup failure returned")
    try driveRecoveryEntryPIN(bridge, draft: {
      XCTFail("Uncertain initial document write must not construct a restore draft")
      return VaultNativeToken()
    }) { result in
      if case .failure(.storage) = result {} else {
        XCTFail("Expected terminal storage result, got \(result)")
      }
      completed.fulfill()
    }
    wait(for: [completed], timeout: 4)
    XCTAssertEqual(replacements, 3)
    XCTAssertNotNil(try walletFiles.snapshot().document)
    XCTAssertTrue(bridge.testRecoveryAdmissionHasFault)
    XCTAssertTrue(gate.hasCleanupFault)
    XCTAssertThrowsError(try gate.reserveOwner()) {
      XCTAssertEqual($0 as? IOSVaultFailure, .storage)
    }
  }

  func testEmptySetupReconciliationRejectsAnExistingAttemptRecord() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-empty-counter-\(UUID().uuidString)",
                              isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let counter = directory.appendingPathComponent("attempts.bin")
    try Data([0xA5]).write(to: counter)
    let keychain = MultiWalletRoot64Keychain()
    let store = IOSMultiWalletStore(
      files: files(directory), roots: IOSWalletRootStore(keychain: keychain))

    XCTAssertThrowsError(try store.prepareEmptyStore())
    XCTAssertNil(keychain.root,
      "An orphan attempt record must not be overwritten as a fresh empty setup")
    XCTAssertFalse(FileManager.default.fileExists(atPath: directory
      .appendingPathComponent("wallets.bin").path))

    try FileManager.default.removeItem(at: counter)
    XCTAssertNoThrow(try store.prepareEmptyStore())
    XCTAssertEqual(try store.state(), .both)
  }

  func testCorruptAuxiliaryCounterIsDurablyNormalizedBeforeWaitAndSurvivesStoreRestart() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-corrupt-counter-restart-\(UUID().uuidString)",
                              isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = MultiWalletRoot64Keychain()
    let walletFiles = files(directory)
    let initial = IOSMultiWalletStore(
      files: walletFiles, roots: IOSWalletRootStore(keychain: keychain),
      clock: { self.walletClock(boot: 1, milliseconds: 10) })
    try initial.prepareEmptyStore()
    var indices = Data(repeating: 0, count: 48)
    indices[47] = 102
    let draft = indices.withUnsafeBytes { vault_custody_restore($0.baseAddress, $0.count) }
    XCTAssertEqual(draft.status, 0)
    let walletPIN = pin([1, 2, 3, 4, 5, 6])
    assertOK(try initial.addDraft(
      pin: walletPIN, draftToken: draft.lease, answers: .restoredDraft(),
      metadata: try walletAdditionMetadata(origin: 2), current: { true }))
    try initial.lock()

    try Data([0xA5]).write(
      to: directory.appendingPathComponent("attempts.bin"), options: .atomic)
    let restarted = IOSMultiWalletStore(
      files: files(directory), roots: IOSWalletRootStore(keychain: keychain),
      clock: { self.walletClock(boot: 2, milliseconds: 20) })
    let delayed = try restarted.perform(
      kind: .unlock, pin: walletPIN, current: { true })
    XCTAssertEqual(delayed.outcome, .delayed)
    XCTAssertEqual(delayed.delayMilliseconds, 3_600_000)
    XCTAssertEqual(try restarted.files.snapshot().counter?.count, IOSWalletFiles.counterBytes,
      "The repaired maximum-delay counter must be durable before wait is returned")

    let elapsed = IOSMultiWalletStore(
      files: files(directory), roots: IOSWalletRootStore(keychain: keychain),
      clock: { self.walletClock(boot: 2, milliseconds: 3_600_020) })
    assertOK(try elapsed.perform(
      kind: .unlock, pin: walletPIN, current: { true }))
  }

  func testCorruptAttemptRecordDoesNotBlockAdditionPresentationOrSelectedRead() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    var directories: [URL] = []
    defer { directories.forEach { try? FileManager.default.removeItem(at: $0) } }

    func freshStore(_ label: String) throws -> (IOSMultiWalletStore, IOSWalletFiles) {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("multi-wallet-corrupt-\(label)-\(UUID().uuidString)",
                                isDirectory: true)
      directories.append(directory)
      let walletFiles = files(directory)
      let store = IOSMultiWalletStore(
        files: walletFiles,
        roots: IOSWalletRootStore(keychain: MultiWalletRoot64Keychain()))
      try store.prepareEmptyStore()
      return (store, walletFiles)
    }

    func corrupt(_ files: IOSWalletFiles) throws {
      try Data([0xA5]).write(
        to: files.directory.appendingPathComponent("attempts.bin"), options: .atomic)
    }

    let walletPIN = pin([1, 2, 3, 4, 5, 6])

    let (addition, additionFiles) = try freshStore("addition")
    try corrupt(additionFiles)
    assertOK(try addPublicWallet(
      to: addition, pin: walletPIN, origin: 2))
    XCTAssertEqual(try additionFiles.snapshot().counter?.count, IOSWalletFiles.counterBytes)

    let (opened, openedFiles) = try freshStore("selected")
    assertOK(try addPublicWallet(
      to: opened, pin: walletPIN, origin: 2))
    let session = try opened.selectionSession()
    try corrupt(openedFiles)
    XCTAssertNoThrow(try opened.updateSelectedPresentation(
      name: "Recovered counter", avatar: 3, expectedSession: session,
      current: { true }))
    XCTAssertEqual(try openedFiles.snapshot().counter?.count, IOSWalletFiles.counterBytes,
      "A missing presentation counter must be replaced with command 12's conservative checkpoint")
    try corrupt(openedFiles)
    var payloadReads = 0
    XCTAssertThrowsError(try opened.withSelectedPayload(current: { true }) { _ in
      payloadReads += 1
    }) { XCTAssertEqual($0 as? IOSVaultFailure, .cancelled) }
    XCTAssertEqual(payloadReads, 0)
    XCTAssertNil(try openedFiles.snapshot().counter,
      "A protected read may normalize an unreadable counter but must not invent a checkpoint")
  }

  func testCounterTempFailureDoesNotLatchSharedWriterUncertainty() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-reconcile-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let first = files(directory)
    var document = Data(repeating: 7, count: IOSWalletFiles.documentBytes)
    document.replaceSubrange(12..<28, with: Data(repeating: 7, count: 16))
    try first.createDocument(document, storeId: Data(repeating: 7, count: 16))
    let expected = try first.snapshot()
    first.testStage = { stage in
      if case .written = stage { throw IOSVaultFailure.storage }
    }
    XCTAssertThrowsError(try first.checkpoint(
      expected, bytes: Data(repeating: 8, count: IOSWalletFiles.counterBytes), current: { true }))

    let reopened = files(directory)
    XCTAssertNoThrow(try reopened.checkpoint(
      expected, bytes: Data(repeating: 8, count: IOSWalletFiles.counterBytes), current: { true }))
  }

  func testDocumentCommitCancellationLatchesUncertaintyUntilAuthenticatedReread() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-document-cancel-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let files = self.files(directory)
    let storeID = Data(repeating: 9, count: 16)
    var original = Data(repeating: 0x21, count: IOSWalletFiles.documentBytes)
    original.replaceSubrange(12..<28, with: storeID)
    try files.createDocument(original, storeId: storeID)
    let emptyCounter = try files.snapshot()
    let settled = try files.checkpoint(
      emptyCounter, bytes: Data(repeating: 0x31, count: IOSWalletFiles.counterBytes), current: { true })
    var replacement = original
    replacement[40] = 0x7A
    var readbacks = 0
    var current = true
    files.testStage = { stage in
      if case .readBack = stage {
        readbacks += 1
        if readbacks == 2 { current = false }
      }
    }

    XCTAssertThrowsError(try files.commit(
      settled, document: replacement,
      counter: Data(repeating: 0x32, count: IOSWalletFiles.counterBytes),
      current: { current })) { XCTAssertEqual($0 as? IOSVaultFailure, .storage) }
    files.testStage = nil
    let committed = try files.snapshot()
    XCTAssertEqual(committed.document, replacement)
    XCTAssertThrowsError(try files.checkpoint(
      committed, bytes: Data(repeating: 0x33, count: IOSWalletFiles.counterBytes), current: { true }))
    XCTAssertNoThrow(try files.reconcileAuthenticated(committed, authenticated: true))
    XCTAssertNoThrow(try files.checkpoint(
      committed, bytes: Data(repeating: 0x33, count: IOSWalletFiles.counterBytes), current: { true }))
  }

  func testCounterOnlyCommitCancellationRemainsCancelledAndDoesNotLatchWriter() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-counter-cancel-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let files = self.files(directory)
    let storeID = Data(repeating: 10, count: 16)
    var document = Data(repeating: 0x41, count: IOSWalletFiles.documentBytes)
    document.replaceSubrange(12..<28, with: storeID)
    try files.createDocument(document, storeId: storeID)
    let initial = try files.snapshot()
    let settled = try files.checkpoint(
      initial, bytes: Data(repeating: 0x42, count: IOSWalletFiles.counterBytes), current: { true })
    var current = true
    files.testStage = { stage in if case .readBack = stage { current = false } }

    XCTAssertThrowsError(try files.commit(
      settled, document: document,
      counter: Data(repeating: 0x43, count: IOSWalletFiles.counterBytes),
      current: { current })) { XCTAssertEqual($0 as? IOSVaultFailure, .cancelled) }
    files.testStage = nil
    let after = try files.snapshot()
    XCTAssertNoThrow(try files.checkpoint(
      after, bytes: Data(repeating: 0x44, count: IOSWalletFiles.counterBytes), current: { true }))
  }

  func testEveryPINPurposeFitsItsFullPromptAndDetail() {
    onMain {
      for (width, height, category) in [
        (393.0, 852.0, UIContentSizeCategory.large),
        (320.0, 740.0, UIContentSizeCategory.accessibilityLarge),
      ] {
        for purpose in [IOSWalletPINPurpose.unlock, .current, .set, .confirm, .delete, .authorize] {
          let controller = IOSWalletPINViewController(purpose: purpose,
            walletName: "A long public fixture wallet name for this display test") { _ in }
          if #available(iOS 17.0, *) {
            controller.traitOverrides.preferredContentSizeCategory = category
          }
          controller.loadViewIfNeeded()
          controller.view.frame = CGRect(x: 0, y: 0, width: width, height: height)
          for _ in 0..<3 {
            controller.view.setNeedsLayout()
            controller.view.layoutIfNeeded()
          }
          for label in [controller.testPromptLabel, controller.testDetailLabel] where !label.isHidden {
            XCTAssertGreaterThan(label.bounds.width, 0)
            let required = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
            XCTAssertGreaterThanOrEqual(label.bounds.height + 0.5, required.height,
              "The full \(purpose) copy must fit its frame at \(width) pt")
          }
          let prompt = controller.testPromptLabel
          if width == 320 {
            let padTop = controller.testKeypadArea.frame.minY
            let scroll = controller.testPhaseContent[0] as! UIScrollView
            XCTAssertEqual(scroll.frame.maxY, padTop, accuracy: 0.5)
            XCTAssertTrue(scroll.clipsToBounds)
            if purpose == .delete {
              // Arbitrarily long wallet names remain readable by scrolling.
              scroll.contentOffset.y = max(0, scroll.contentSize.height - scroll.bounds.height)
            }
            for item in [controller.testIndicators, controller.testFeedbackLabel] {
              let bodyFrame = item.convert(item.bounds, to: controller.view)
              XCTAssertLessThanOrEqual(bodyFrame.maxY, padTop,
                "The compact keypad must leave all PIN status visible for \(purpose)")
            }
          }
          if width == 320, let attributed = prompt.attributedText {
            let storage = NSTextStorage(attributedString: attributed)
            let manager = NSLayoutManager()
            let container = NSTextContainer(size: CGSize(width: prompt.bounds.width, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            container.lineBreakMode = .byWordWrapping
            manager.addTextContainer(container)
            storage.addLayoutManager(manager)
            manager.ensureLayout(for: container)
            let copy = attributed.string as NSString
            manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: container)) { _, _, _, glyphs, _ in
              let offset = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil).location
              if offset > 0 {
                let before = copy.character(at: offset - 1)
                XCTAssertTrue(UnicodeScalar(before).map(CharacterSet.whitespacesAndNewlines.contains) ?? false,
                  "The \(purpose) prompt breaks inside a word at 320 pt")
              }
            }
            XCTAssertGreaterThanOrEqual(prompt.font.pointSize, 16)
          }
          controller.finishPresentation()
        }
      }
    }
  }

  /// Shape each wrapped line without a vertical drawing limit so the expected
  /// glyph bounds do not depend on the label's chosen height or clipping.
  private func unclippedTitleInk(in label: UILabel) throws -> [CGRect] {
    let attributed = try XCTUnwrap(label.attributedText)
    let storage = NSTextStorage(attributedString: attributed)
    let manager = NSLayoutManager()
    let textWidth = (label as? IOSNativeTitleLabel)?.balancedTextRect(in: label.bounds).width ?? label.bounds.width
    let container = NSTextContainer(size: CGSize(width: textWidth, height: .greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    container.lineBreakMode = .byWordWrapping
    manager.addTextContainer(container)
    storage.addLayoutManager(manager)
    var ink: [CGRect] = []
    manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: container)) { _, _, _, range, _ in
      let characters = manager.characterRange(forGlyphRange: range, actualGlyphRange: nil)
      let line = CTLineCreateWithAttributedString(attributed.attributedSubstring(from: characters))
      ink.append(CTLineGetBoundsWithOptions(line, .useGlyphPathBounds))
    }
    return ink
  }

  private func renderedTitleInk(in label: UILabel) throws -> [CGRect] {
    let scale: CGFloat = 3
    let format = UIGraphicsImageRendererFormat()
    format.scale = scale
    let image = UIGraphicsImageRenderer(bounds: label.bounds, format: format).image { renderer in
      renderer.cgContext.clip(to: label.bounds)
      label.drawText(in: label.bounds)
    }
    let bitmap = try XCTUnwrap(image.cgImage)
    let samples = try XCTUnwrap(CGContext(data: nil, width: bitmap.width, height: bitmap.height,
      bitsPerComponent: 8, bytesPerRow: bitmap.width * 4, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
    samples.draw(bitmap, in: CGRect(x: 0, y: 0, width: bitmap.width, height: bitmap.height))
    let pixels = try XCTUnwrap(samples.data).assumingMemoryBound(to: UInt8.self)
    var lines: [CGRect] = []
    var line = CGRect.null
    var lastInkY: Int?
    // A dot or accent can be disconnected from its glyph body. Bridge those
    // short gaps, preserving the larger whitespace between typographic lines.
    let glyphGap = Int(ceil(label.font.pointSize * scale / 8))
    for y in 0..<bitmap.height {
      var row = CGRect.null
      for x in 0..<bitmap.width where pixels[y * samples.bytesPerRow + 4 * x + 3] >= 32 {
        row = row.union(CGRect(x: CGFloat(x) / scale, y: CGFloat(y) / scale,
          width: 1 / scale, height: 1 / scale))
      }
      guard !row.isNull else { continue }
      if let lastInkY, y - lastInkY > glyphGap {
        lines.append(line)
        line = .null
      }
      line = line.union(row)
      lastInkY = y
    }
    if !line.isNull { lines.append(line) }
    return lines
  }

  func testEveryPINPurposeRendersFullGlyphsWithHeaderClearance() {
    onMain {
      var metrics: [[String: Any]] = []
      for (width, height, category) in [
        (393.0, 852.0, UIContentSizeCategory.large),
        (375.0, 812.0, UIContentSizeCategory.extraLarge),
        (320.0, 740.0, UIContentSizeCategory.accessibilityLarge),
      ] {
        for purpose in [IOSWalletPINPurpose.unlock, .current, .set, .confirm, .delete, .authorize] {
          let context = "\(purpose) at \(width) pt (\(category.rawValue))"
          let controller = IOSWalletPINViewController(purpose: purpose, walletName: "Public fixture wallet") { _ in }
          if #available(iOS 17.0, *) {
            controller.traitOverrides.preferredContentSizeCategory = category
          }
          controller.loadViewIfNeeded()
          defer { controller.finishPresentation() }
          controller.view.frame = CGRect(x: 0, y: 0, width: width, height: height)
          for part in controller.testPhaseContent + controller.testStationaryPhaseChrome {
            part.layer.removeAllAnimations()
            part.transform = .identity
          }
          for _ in 0..<3 {
            controller.view.setNeedsLayout()
            controller.view.layoutIfNeeded()
          }
          do {
            let prompt = controller.testPromptLabel
            XCTAssertEqual(prompt.font.pointSize,
              IOSVaultFoundation.title.font(compatibleWith: prompt.traitCollection).pointSize, accuracy: 0.01,
              "\(context): the font size follows the system title role")
            let expected = try unclippedTitleInk(in: prompt)
            let painted = try renderedTitleInk(in: prompt)
            XCTAssertFalse(expected.isEmpty, context)
            XCTAssertEqual(painted.count, expected.count, context)
            for (visible, glyphs) in zip(painted, expected) {
              XCTAssertEqual(visible.height, glyphs.height, accuracy: 1,
                "\(context): raster must include the entire height of the shaped glyphs")
              XCTAssertEqual(visible.width, glyphs.width, accuracy: 1,
                "\(context): raster must include the entire width of the shaped glyphs")
            }
            let ink = painted.reduce(CGRect.null, { $0.union($1) })
            let header = controller.testStationaryPhaseChrome[0]
            let headerBottom = header.convert(header.bounds, to: controller.view).maxY
            let inkTop = prompt.convert(ink, to: controller.view).minY
            XCTAssertGreaterThanOrEqual(inkTop - headerBottom, 16, context)
            let attributes = try XCTUnwrap(prompt.attributedText)
            let box = try XCTUnwrap(attributes.attribute(.paragraphStyle, at: 0,
              effectiveRange: nil) as? NSParagraphStyle)
            XCTAssertGreaterThanOrEqual(box.minimumLineHeight, prompt.font.ascender - prompt.font.descender,
              "\(context): the line box must contain ascent and descent")
            metrics.append([
              "purpose": String(describing: purpose), "width": width, "height": height,
              "bodyScale": UIFont.preferredFont(forTextStyle: .body,
                compatibleWith: prompt.traitCollection).pointSize / 17,
              "pointSize": prompt.font.pointSize, "lineHeight": box.minimumLineHeight,
              "ascentPlusDescent": prompt.font.ascender - prompt.font.descender,
              "headerToInk": inkTop - headerBottom, "inkLineHeights": painted.map(\.height),
              "expectedLineHeights": expected.map(\.height),
            ])
          } catch {
            XCTFail("\(context): \(error)")
          }
        }
      }
      XCTAssertEqual(metrics.count, 18)
      do {
        let data = try JSONSerialization.data(withJSONObject: metrics, options: [.prettyPrinted, .sortedKeys])
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = "passcode-glyph-geometry.json"
        attachment.lifetime = .keepAlways
        add(attachment)
      } catch {
        XCTFail("Could not record public PIN geometry: \(error)")
      }
    }
  }

  func testOtherNativeSerifTitleRolesKeepTheirGlyphBounds() {
    onMain {
      do {
        try IOSRecoveryStyle.registerFonts()
        for (width, category) in [
          (361.0, UIContentSizeCategory.large),
          (343.0, UIContentSizeCategory.extraLarge),
          (288.0, UIContentSizeCategory.accessibilityLarge),
        ] {
          let host = UIViewController()
          if #available(iOS 17.0, *) {
            host.traitOverrides.preferredContentSizeCategory = category
          }
          // Public backup result titles are Flutter-owned and covered by
          // setup_backup_result_layout_test.dart on both platform themes.
          for (copy, size) in [
            (IOSNativeCopy.phraseTitle, 24.0),
            (IOSNativeCopy.passphraseTitle, 28.0),
          ] {
            let label = IOSNativeTitleLabel(size: size)
            label.text = copy
            host.view.addSubview(label)
            defer { label.removeFromSuperview() }
            label.frame = CGRect(x: 0, y: 0, width: width, height: 300)
            label.setNeedsLayout(); label.layoutIfNeeded()
            label.frame.size.height = label.sizeThatFits(
              CGSize(width: width, height: .greatestFiniteMagnitude)).height
            label.layoutIfNeeded()
            let expected = try unclippedTitleInk(in: label)
            let painted = try renderedTitleInk(in: label)
            XCTAssertFalse(expected.isEmpty, copy)
            XCTAssertEqual(painted.count, expected.count, "\(copy) at \(width) pt")
            for (visible, glyphs) in zip(painted, expected) {
              XCTAssertEqual(visible.height, glyphs.height, accuracy: 1,
                "\(copy) keeps the full glyph height at \(width) pt")
            }
          }
        }
      } catch {
        XCTFail("Could not measure public native titles: \(error)")
      }
    }
  }

  func testPINFeedbackKeepsTheMarksStationaryAndWrapsAtLargeText() {
    onMain {
      for (width, height, category) in [
        (393.0, 852.0, UIContentSizeCategory.large),
        (320.0, 740.0, UIContentSizeCategory.accessibilityLarge),
      ] {
        let controller = IOSWalletPINViewController(purpose: .unlock) { _ in }
        if #available(iOS 17.0, *) {
          controller.traitOverrides.preferredContentSizeCategory = category
        }
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        func settle() {
          for _ in 0..<3 { controller.view.setNeedsLayout(); controller.view.layoutIfNeeded() }
        }
        // Compare the settled pad to its next state, beyond the initial
        // native entry translation prepared for the first presentation.
        controller.testPhaseContent.forEach {
          $0.layer.removeAllAnimations()
          $0.alpha = 1
          $0.transform = .identity
        }
        settle()
        let marksY = controller.testIndicators.convert(controller.testIndicators.bounds, to: controller.view).midY
        controller.replace(purpose: .unlock, feedback: .mismatch, completion: { _ in }, reduceMotion: true)
        settle()
        let feedback = controller.testFeedbackLabel
        XCTAssertEqual(feedback.text, IOSNativeCopy.walletPINMismatch)
        let required = feedback.sizeThatFits(CGSize(width: feedback.bounds.width, height: .greatestFiniteMagnitude))
        XCTAssertGreaterThanOrEqual(feedback.bounds.height + 0.5, required.height)
        if category == .large {
          XCTAssertEqual(controller.testIndicators.convert(controller.testIndicators.bounds, to: controller.view).midY,
            marksY, accuracy: 0.5)
        } else {
          XCTAssertGreaterThan(feedback.bounds.height, feedback.font.pointSize * 20 / 16 + 1)
        }
        controller.finishPresentation()
      }
    }
  }

  func testDeletePINUsesSelectedWalletNameAndApprovedHierarchy() {
    let controller = IOSWalletPINViewController(purpose: .delete, walletName: "Account 0") { _ in }
    controller.loadViewIfNeeded()
    let labels = descendants(controller.view).compactMap { $0 as? UILabel }
    XCTAssertFalse(labels.contains { $0.text == "Remove vault" })
    XCTAssertTrue(labels.contains { $0.text == "Enter this vault’s PIN" && $0 is IOSNativeTextLabel })
    XCTAssertTrue(labels.contains { $0.text == "This removes Account 0 from this phone." })
    XCTAssertFalse(labels.contains { $0.text?.contains("Daily spending") == true })
    let buttons = descendants(controller.view).compactMap { $0 as? UIButton }
    XCTAssertTrue(buttons.contains { $0.accessibilityLabel == "Back" })
    XCTAssertFalse(buttons.contains { $0.title(for: .normal) == "Cancel" })
    let digit = buttons.first { $0.title(for: .normal) == "1" }
    let light = UITraitCollection(userInterfaceStyle: .light)
    XCTAssertNotNil(digit)
    XCTAssertNotEqual(digit?.backgroundColor?.resolvedColor(with: light),
      controller.view.backgroundColor?.resolvedColor(with: light))
    XCTAssertEqual(digit?.titleLabel?.font.pointSize,
      IOSVaultFoundation.keypad.font(compatibleWith: controller.traitCollection).pointSize)
    XCTAssertTrue(digit?.constraints.contains {
      $0.firstAttribute == .height && $0.constant == 76
    } == true)
    let dots = descendants(controller.view).filter {
      $0.layer.cornerRadius == 7 && $0.layer.borderWidth == 0
        && $0.backgroundColor == IOSWalletPINViewController.emptyDotFill && $0.transform == .identity
    }
    XCTAssertEqual(dots.count, 6)

    for missingName in [String?.none, ""] {
      let unnamed = IOSWalletPINViewController(purpose: .delete, walletName: missingName) { _ in }
      unnamed.loadViewIfNeeded()
      let copy = descendants(unnamed.view).compactMap { ($0 as? UILabel)?.text }
      XCTAssertTrue(copy.contains("This removes Account 0 from this phone."))
    }
  }

  func testCaptureTraitChangeConcealsAndRetiresPINKeypad() {
    let retired = expectation(description: "capture retires PIN keypad")
    let controller = IOSWalletPINViewController(purpose: .unlock) { result in
      if case .failure(.screenCaptureActive) = result { retired.fulfill() }
      else { XCTFail("Capture must retire the PIN keypad") }
    }
    controller.loadViewIfNeeded()
    controller.testDisplaySafety = { false }
    controller.testCaptureTraitChanged()
    wait(for: [retired], timeout: 1)
    XCTAssertTrue(controller.view.subviews.last?.accessibilityElementsHidden == true)
  }

  func testMissingForegroundSceneRefusalDoesNotReportScreenCapture() {
    let refused = expectation(description: "unattached PIN presentation reports the lifecycle refusal")
    onMain {
      let controller = IOSWalletPINViewController(purpose: .unlock) { result in
        if case .failure(let failure) = result {
          XCTAssertEqual(failure, .inactive)
          XCTAssertEqual(failure.channelCode, "vault_inactive")
        } else {
          XCTFail("An unattached presentation must fail closed")
        }
        refused.fulfill()
      }
      controller.loadViewIfNeeded()
      XCTAssertNil(controller.view.window)
      controller.viewDidAppear(false)
    }
    wait(for: [refused], timeout: 1)
  }

  func testInitialCaptureRefusalNeverAttemptsWalletAndKeepsChannelCode() {
    let refused = expectation(description: "initial capture refusal is delivered once")
    onMain {
      var attempts = 0
      var callbacks = 0
      var presented: IOSWalletPINViewController?
      let flow = IOSWalletPINAttemptFlow(
        purpose: .unlock,
        worker: DispatchQueue(label: "test.capture-refusal.no-wallet-work"),
        presenter: { controller in
          presented = controller
          controller.loadViewIfNeeded()
          #if targetEnvironment(simulator)
          let screen = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first?.screen ?? UIScreen.main
          print("PIN_CAPTURE_OBSERVATION simulator=1 captured=\(screen.isCaptured) appActive=\(UIApplication.shared.applicationState == .active)")
          #endif
          controller.testDisplaySafety = { false }
          controller.viewDidAppear(false)
        },
        attempt: { _, _ in
          attempts += 1
          XCTFail("A refused pad must never attempt to unlock or use wallet material")
          throw IOSVaultFailure.storage
        })
      flow.start { result in
        callbacks += 1
        guard case .failure(let failure) = result else {
          XCTFail("Capture must refuse the initial pad"); return
        }
        XCTAssertEqual(failure, .screenCaptureActive)
        XCTAssertEqual(failure.channelCode, "vault_screen_capture_active")
        refused.fulfill()
      }
      presented?.testCaptureTraitChanged()
      presented?.interrupt()
      XCTAssertEqual(attempts, 0)
      XCTAssertEqual(callbacks, 1)
      XCTAssertTrue(presented?.view.subviews.last?.accessibilityElementsHidden == true)
    }
    wait(for: [refused], timeout: 1)
  }

  func testPINOwnsStatusBarOverDarkPresenterAndTracksAppearance() {
    let done = expectation(description: "PIN status bar follows its own background")
    onMain {
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }!
      let previous = scene.windows.first { $0.isKeyWindow }
      let window = UIWindow(windowScene: scene)
      let presenter = PINStatusBarTestPresenter()
      presenter.overrideUserInterfaceStyle = .dark
      presenter.view.backgroundColor = .black
      window.rootViewController = presenter
      window.makeKeyAndVisible()
      let pin = IOSWalletPINViewController(purpose: .unlock) { _ in }
      pin.overrideUserInterfaceStyle = .light
      pin.testDisplaySafety = { true }
      presenter.present(pin, animated: false)
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
        XCTAssertTrue(pin.modalPresentationCapturesStatusBarAppearance)
        XCTAssertEqual(pin.preferredStatusBarStyle, .darkContent)
        XCTAssertEqual(scene.statusBarManager?.statusBarStyle, .darkContent)
        print("PIN_STATUS_BAR light observed=\(scene.statusBarManager?.statusBarStyle.rawValue ?? -1)")
        pin.overrideUserInterfaceStyle = .dark
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
          XCTAssertEqual(pin.preferredStatusBarStyle, .lightContent)
          XCTAssertEqual(scene.statusBarManager?.statusBarStyle, .lightContent)
          print("PIN_STATUS_BAR dark observed=\(scene.statusBarManager?.statusBarStyle.rawValue ?? -1)")
          pin.finishPresentation()
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            XCTAssertNil(presenter.presentedViewController)
            XCTAssertEqual(scene.statusBarManager?.statusBarStyle, .lightContent)
            window.isHidden = true
            previous?.makeKey()
            done.fulfill()
          }
        }
      }
    }
    wait(for: [done], timeout: 5)
  }

  func testEveryPINPurposeUsesItsOwnStatusBarAppearance() {
    onMain {
      for purpose in [IOSWalletPINPurpose.unlock, .current, .set, .confirm, .authorize, .delete] {
        let pin = IOSWalletPINViewController(purpose: purpose) { _ in }
        pin.loadViewIfNeeded()
        XCTAssertEqual(pin.modalPresentationStyle, .overFullScreen)
        XCTAssertTrue(pin.modalPresentationCapturesStatusBarAppearance)
        for style in [UIUserInterfaceStyle.light, .dark] {
          pin.overrideUserInterfaceStyle = style
          XCTAssertEqual(pin.preferredStatusBarStyle, style == .dark ? .lightContent : .darkContent)
        }
      }
    }
  }

  func testLaunchStoryboardUsesNativeGroundInBothAppearances() {
    onMain {
      let launch = UIStoryboard(name: "LaunchScreen", bundle: .main)
        .instantiateInitialViewController()!
      launch.loadViewIfNeeded()
      for style in [UIUserInterfaceStyle.light, .dark] {
        let traits = UITraitCollection(userInterfaceStyle: style)
        let actual = launch.view.backgroundColor!.resolvedColor(with: traits)
        let expected = IOSRecoveryStyle.ground.resolvedColor(with: traits)
        var ar: CGFloat = 0, ag: CGFloat = 0, ab: CGFloat = 0, aa: CGFloat = 0
        var er: CGFloat = 0, eg: CGFloat = 0, eb: CGFloat = 0, ea: CGFloat = 0
        XCTAssertTrue(actual.getRed(&ar, green: &ag, blue: &ab, alpha: &aa))
        XCTAssertTrue(expected.getRed(&er, green: &eg, blue: &eb, alpha: &ea))
        for (a, e) in zip([ar, ag, ab, aa], [er, eg, eb, ea]) {
          XCTAssertEqual(a, e, accuracy: 1 / 255, "Launch background: \(style)")
        }
      }
    }
  }

  func testPINEntryWaitsForCoveredDrawAndThenSettles() {
    let controller = IOSWalletPINViewController(purpose: .unlock) { _ in }
    controller.loadViewIfNeeded()
    XCTAssertTrue(controller.testShieldVisible)
    XCTAssertTrue(controller.testPhaseContent.allSatisfy { $0.alpha == 0 })
    XCTAssertTrue(controller.testPhaseContent.allSatisfy {
      $0.transform.ty == IOSNativeEntryAppearance.rise
    })

    attachIfNeeded(controller)
    let settled = expectation(description: "PIN entry settled after covered draw")
    DispatchQueue.main.asyncAfter(
      deadline: .now() + IOSNativeEntryAppearance.duration + 0.12
    ) {
      XCTAssertFalse(controller.testShieldVisible)
      XCTAssertTrue(controller.testPhaseContent.allSatisfy {
        $0.alpha == 1 && $0.transform == .identity
      })
      controller.interrupt()
      settled.fulfill()
    }
    wait(for: [settled], timeout: 1)
  }

  func testPINNativeCallbackPrecedesSameControllerPhaseMotion() {
    let phaseVisible = expectation(description: "confirmation phase visible after completed PIN frame")
    var events: [String] = []
    var submitted: IOSWalletPIN?
    var controller: IOSWalletPINViewController!
    controller = IOSWalletPINViewController(purpose: .set) { result in
      events.append("callback")
      submitted = try? result.get()
      controller.replace(
        purpose: .confirm, feedback: .none,
        completion: { _ in }, reduceMotion: false)
    }
    attachIfNeeded(controller)
    RunLoop.main.run(until: Date().addingTimeInterval(
      IOSNativeEntryAppearance.duration + 0.1))
    let stationaryChrome = controller.testStationaryPhaseChrome
    let stationaryDots = controller.testIndicators.convert(controller.testIndicators.bounds, to: controller.view)
    let stationaryFrames = stationaryChrome.map {
      $0.convert($0.bounds, to: controller.view)
    }
    stationaryChrome.forEach { view in
      XCTAssertEqual(view.alpha, 1)
      XCTAssertEqual(view.transform, .identity)
    }
    controller.testPhaseChanged = { purpose, _ in
      if purpose == .confirm {
        events.append("phase")
        phaseVisible.fulfill()
      }
    }
    enter([1, 2, 3, 4, 5, 6], in: controller)

    XCTAssertEqual(events, ["callback"],
      "The accepted PIN callback must not wait for presentation")
    XCTAssertNotNil(submitted, "The secret PIN must transfer immediately")
    XCTAssertEqual(controller.testPresentedPINCount, 6,
      "The non-secret presentation count keeps the accepted sixth dot visible")
    XCTAssertEqual(controller.testPhasePurpose, .confirm)
    wait(for: [phaseVisible], timeout: 1)
    XCTAssertEqual(events, ["callback", "phase"])
    XCTAssertEqual(controller.testPresentedPINCount, 0)
    XCTAssertEqual(controller.testIndicators.convert(controller.testIndicators.bounds, to: controller.view),
      stationaryDots, "Entering the complete PIN must not move the dot row")
    XCTAssertNotNil(controller.viewIfLoaded?.window,
      "PIN phase replacement must keep the exact presented controller")
    for (index, view) in stationaryChrome.enumerated() {
      XCTAssertEqual(view.alpha, 1)
      XCTAssertEqual(view.transform, .identity)
      XCTAssertEqual(view.convert(view.bounds, to: controller.view), stationaryFrames[index],
        "Header and keypad must stay fixed during same-window phase feedback")
    }
    submitted?.erase()
    controller.finishPresentation()
  }

  func testSixFilledPINDotsPersistUntilTheAttemptResultIsApplied() throws {
    for purpose in [IOSWalletPINPurpose.set, .confirm, .authorize] {
      var submissions = 0
      let controller = IOSWalletPINViewController(purpose: purpose) { result in
        if case .success(let pin) = result { submissions += 1; pin.erase() }
      }
      enter([1, 2, 3, 4, 5, 6], in: controller)
      let dots = try XCTUnwrap(controller.testIndicators as? UIStackView)
      XCTAssertEqual(submissions, 1, "Native ownership moves before another draw")
      RunLoop.main.run(until: Date().addingTimeInterval(0.15))
      let marks = dots.arrangedSubviews.compactMap { $0.subviews.first }
      XCTAssertEqual(marks.count, 6)
      for dot in marks {
        XCTAssertEqual(dot.backgroundColor, IOSRecoveryStyle.heading)
        XCTAssertEqual(dot.layer.borderWidth, 0)
      }
      let applied = expectation(description: "attempt result clears the same visible dots")
      controller.testPhaseChanged = { _, _ in applied.fulfill() }
      controller.replace(purpose: purpose, feedback: .mismatch,
        completion: { _ in }, reduceMotion: true)
      wait(for: [applied], timeout: 1)
      for dot in marks {
        XCTAssertEqual(dot.backgroundColor, IOSWalletPINViewController.emptyDotFill)
        XCTAssertEqual(dot.layer.borderWidth, 0)
      }
      XCTAssertEqual(submissions, 1)
      controller.finishPresentation()
    }
  }

  func testSubmittedUnlockPINStaysDisabledAndBiometricWaitingCannotReturnToCredentials() throws {
    var submitted: IOSWalletPIN?
    let controller = IOSWalletPINViewController(
      purpose: .unlock, allowsMethodSelection: true
    ) { result in submitted = try? result.get() }
    controller.testDisplaySafety = { true }
    enter([1, 2, 3, 4, 5, 6], in: controller)
    defer {
      submitted?.erase()
      controller.finishPresentation()
    }

    let dots = try XCTUnwrap(controller.testIndicators as? UIStackView)
    XCTAssertEqual(controller.testPresentedPINCount, 6)
    XCTAssertEqual(dots.arrangedSubviews.compactMap { $0.subviews.first }.filter {
      $0.backgroundColor == IOSRecoveryStyle.heading
    }.count, 6)
    let digits = descendants(controller.view).compactMap { $0 as? UIButton }.filter {
      Int($0.configuration?.title ?? $0.currentTitle ?? "") != nil
    }
    XCTAssertEqual(digits.count, 10)
    XCTAssertTrue(digits.allSatisfy { !$0.isEnabled })

    try controller.beginUnlockBiometricPrompt()
    let waiting = try XCTUnwrap(controller.view.subviews.last {
      $0.accessibilityIdentifier == "native.wallet.entry.waiting"
    })
    let waitingNodes = descendants(waiting)
    XCTAssertTrue(waiting.isOpaque)
    XCTAssertEqual(waiting.backgroundColor, IOSRecoveryStyle.ground)
    XCTAssertTrue(waiting.accessibilityElementsHidden)
    XCTAssertTrue(waitingNodes.compactMap { ($0 as? UILabel)?.text }.isEmpty)
    let mark = try XCTUnwrap(waitingNodes.compactMap { $0 as? UIImageView }.first)
    waiting.layoutIfNeeded()
    XCTAssertNotNil(mark.image)
    XCTAssertEqual(mark.bounds.size, CGSize(width: 88, height: 88))
    XCTAssertEqual(mark.center.x, waiting.bounds.midX, accuracy: 0.5)
    XCTAssertEqual(mark.center.y, waiting.bounds.midY, accuracy: 0.5)
    XCTAssertFalse(waitingNodes.contains { $0 is UITextField || $0 is UIButton })
    XCTAssertFalse(waitingNodes.contains {
      ["native.wallet.entry.waiting.dots", "native.wallet.entry.waiting.keypad",
       "native.wallet.entry.waiting.password", "native.wallet.entry.waiting.unlock",
       "native.wallet.entry.waiting.switch_method"].contains($0.accessibilityIdentifier)
    })

    try controller.beginUnlockBiometricPrompt()
    let waitingAfterRepeat = controller.view.subviews.filter {
      $0.accessibilityIdentifier == "native.wallet.entry.waiting"
    }
    XCTAssertEqual(waitingAfterRepeat.count, 1)
    XCTAssertTrue(waitingAfterRepeat[0] === waiting)
    XCTAssertTrue(descendants(waitingAfterRepeat[0]).compactMap { ($0 as? UILabel)?.text }.isEmpty)
    XCTAssertTrue(digits.allSatisfy { !$0.isEnabled },
      "Repeated prompt notification must not restore credential input")

    // A cancelled/failed biometric returns to normal input, never a retained cover.
    submitted?.erase()
    submitted = nil
    let restored = expectation(description: "completed PIN frame commits the restored entry phase")
    controller.testPhaseChanged = { _, _ in restored.fulfill() }
    controller.replace(purpose: .unlock, feedback: .mismatch,
      completion: { result in submitted = try? result.get() }, reduceMotion: true)
    wait(for: [restored], timeout: 1)
    controller.testPhaseChanged = nil
    XCTAssertNil(waiting.superview)
    XCTAssertTrue(digits.allSatisfy(\.isEnabled))
    enter([1, 2, 3, 4, 5, 6], in: controller)
    try controller.beginUnlockBiometricPrompt()
    let successCover = controller.view.subviews.last {
      $0.accessibilityIdentifier == "native.wallet.entry.waiting"
    }
    var successor: UIView?
    controller.configureEntryPresentationHandoff { child in
      successor = child.makeEntryWaitingSurface()
      return successor != nil
    }
    controller.finishPresentation()
    let publicCover = try XCTUnwrap(successor)
    XCTAssertTrue(publicCover === successCover,
      "The existing cover must transfer to the entry lease without replacement")
    XCTAssertTrue(publicCover.isOpaque)
    XCTAssertTrue(descendants(publicCover).compactMap { ($0 as? UILabel)?.text }.isEmpty)
    XCTAssertEqual(descendants(publicCover).compactMap { $0 as? UIImageView }.count, 1,
      "The same privacy appearance persists through native completion and loading")
  }

  func testSubmittedStandalonePasswordConcealsAndDisablesRevealWhileBusy() throws {
    var submitted: IOSWalletPIN?
    let controller = IOSWalletPINViewController(
      purpose: .unlock, allowsMethodSelection: true
    ) { result in submitted = try? result.get() }
    controller.testDisplaySafety = { true }
    enter([], in: controller)
    defer {
      submitted?.erase()
      controller.finishPresentation()
    }
    let toggle = try XCTUnwrap(descendants(controller.view).compactMap { $0 as? UIButton }.first {
      $0.accessibilityIdentifier == "native.wallet.unlock.switch_method"
    })
    toggle.sendActions(for: .touchUpInside)
    let field = try XCTUnwrap(descendants(controller.view).compactMap { $0 as? UITextField }.first {
      $0.accessibilityIdentifier == "native.wallet.password.input"
    })
    let reveal = try XCTUnwrap(descendants(field).compactMap { $0 as? UIButton }.first)
    let unlock = try XCTUnwrap(descendants(controller.view).compactMap { $0 as? UIButton }.first {
      $0.accessibilityIdentifier == "native.wallet.password.continue"
    })
    field.text = "PublicFixture1!"
    field.sendActions(for: .editingChanged)
    XCTAssertTrue(unlock.isEnabled)
    reveal.sendActions(for: .touchUpInside)
    XCTAssertFalse(field.isSecureTextEntry)
    unlock.sendActions(for: .touchUpInside)
    XCTAssertNotNil(submitted)
    XCTAssertFalse(field.isEnabled)
    XCTAssertTrue(field.isSecureTextEntry)
    XCTAssertFalse(reveal.isEnabled)
    reveal.sendActions(for: .touchUpInside)
    XCTAssertTrue(field.isSecureTextEntry)
    XCTAssertFalse(unlock.isEnabled)
    XCTAssertEqual(unlock.configuration?.showsActivityIndicator, true)
    XCTAssertFalse(toggle.isEnabled)
    XCTAssertEqual(toggle.alpha, 1, accuracy: 0.001)
    toggle.setNeedsUpdateConfiguration()
    let disabledInk = expectation(for: NSPredicate { _, _ in
      toggle.configuration?.baseForegroundColor?.resolvedColor(with: toggle.traitCollection) ==
        IOSWalletPINViewController.methodSwitchDisabledInk.resolvedColor(with: toggle.traitCollection)
    }, evaluatedWith: nil)
    wait(for: [disabledInk], timeout: 1)
    XCTAssertEqual(toggle.configuration?.baseForegroundColor?.resolvedColor(with: toggle.traitCollection),
      IOSWalletPINViewController.methodSwitchDisabledInk.resolvedColor(with: toggle.traitCollection))
  }

  func testWrongUnlockPINShakesOnlyTheDotsUnlessMotionIsReduced() {
    let controller = IOSWalletPINViewController(purpose: .unlock) { _ in }
    attachIfNeeded(controller)
    let keypad = controller.testKeypadArea
    controller.replace(purpose: .unlock, feedback: .mismatch,
      completion: { _ in }, reduceMotion: false)
    XCTAssertNotNil(controller.testIndicators.layer.animation(forKey: "retry-mismatch"))
    XCTAssertNil(keypad.layer.animation(forKey: "retry-mismatch"))
    XCTAssertEqual(controller.testPresentedPINCount, 0)

    controller.replace(purpose: .unlock, feedback: .mismatch,
      completion: { _ in }, reduceMotion: true)
    XCTAssertNil(controller.testIndicators.layer.animation(forKey: "retry-mismatch"))
    XCTAssertEqual(controller.testIndicators.transform, .identity)
    XCTAssertEqual(controller.testPresentedPINCount, 0)
    controller.finishPresentation()
  }

  func testPINSetAndConfirmUseOneStationaryCopySlot() {
    func settle(_ controller: IOSWalletPINViewController) {
      for _ in 0..<3 {
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
      }
    }
    func assertCopyFits(_ controller: IOSWalletPINViewController) {
      for label in [controller.testPromptLabel, controller.testDetailLabel]
          where !label.isHidden {
        let required = label.sizeThatFits(CGSize(
          width: label.bounds.width, height: .greatestFiniteMagnitude))
        XCTAssertGreaterThanOrEqual(label.bounds.height + 0.5, required.height,
          "PIN phase copy must not be clipped")
      }
    }
    func assertStationary(_ controller: IOSWalletPINViewController) {
      controller.testPhaseContent.forEach {
        $0.layer.removeAllAnimations()
        $0.alpha = 1
        $0.transform = .identity
      }
      settle(controller)
      assertCopyFits(controller)
      let indicatorFrame = controller.testIndicators.convert(
        controller.testIndicators.bounds, to: controller.view)
      let keypadFrame = controller.testKeypadArea.convert(
        controller.testKeypadArea.bounds, to: controller.view)

      controller.replace(
        purpose: .confirm, feedback: .none,
        phaseBackAction: {
          controller.replace(purpose: .set, feedback: .none,
            completion: { _ in }, reduceMotion: true)
        },
        completion: { _ in }, reduceMotion: true)
      settle(controller)
      assertCopyFits(controller)
      XCTAssertEqual(controller.testIndicators.convert(
        controller.testIndicators.bounds, to: controller.view), indicatorFrame)
      XCTAssertEqual(controller.testKeypadArea.convert(
        controller.testKeypadArea.bounds, to: controller.view), keypadFrame)
      let back = descendants(controller.view).compactMap { $0 as? UIButton }
        .first { $0.accessibilityIdentifier == "native.wallet.pin.back" }!
      back.sendActions(for: .touchUpInside)
      settle(controller)
      XCTAssertEqual(controller.testPhasePurpose, .set)
      XCTAssertEqual(controller.testIndicators.convert(
        controller.testIndicators.bounds, to: controller.view), indicatorFrame)
      XCTAssertEqual(controller.testKeypadArea.convert(
        controller.testKeypadArea.bounds, to: controller.view), keypadFrame)
    }

    let controller = IOSWalletPINViewController(purpose: .set) { _ in }
    attachIfNeeded(controller)
    assertStationary(controller)
    controller.finishPresentation()

    let host = UIViewController()
    host.view.frame = CGRect(x: 0, y: 0, width: 320, height: 568)
    let accessibility = IOSWalletPINViewController(purpose: .set) { _ in }
    host.addChild(accessibility)
    host.setOverrideTraitCollection(
      UITraitCollection(preferredContentSizeCategory: .accessibilityLarge),
      forChild: accessibility)
    host.view.addSubview(accessibility.view)
    accessibility.view.frame = host.view.bounds
    accessibility.didMove(toParent: host)
    XCTAssertEqual(
      accessibility.traitCollection.preferredContentSizeCategory,
      .accessibilityLarge)
    XCTAssertGreaterThan(accessibility.testDetailLabel.font.pointSize, 16)
    assertStationary(accessibility)
    accessibility.finishPresentation()
  }

  func testPINReducedMotionPhaseIsStaticAndCancellationCannotResurrectIt() {
    let cancelled = expectation(description: "PIN cancelled before dismissal motion")
    let controller = IOSWalletPINViewController(purpose: .set) { result in
      if case .failure(.cancelled) = result { cancelled.fulfill() }
      else { XCTFail("Expected cancellation") }
    }
    attachIfNeeded(controller)
    controller.replace(
      purpose: .confirm, feedback: .none,
      completion: { result in
        if case .failure(.cancelled) = result { cancelled.fulfill() }
        else { XCTFail("Expected cancellation") }
      }, reduceMotion: true)
    XCTAssertTrue(controller.testPhaseContent.allSatisfy {
      $0.alpha == 1 && $0.transform == .identity &&
        ($0.layer.animationKeys()?.isEmpty ?? true)
    })

    controller.interrupt()
    wait(for: [cancelled], timeout: 1)
    XCTAssertTrue(controller.testShieldVisible)
    var late: IOSVaultFailure?
    controller.replace(
      purpose: .set, feedback: .none,
      completion: { result in
        if case .failure(let failure) = result { late = failure }
      }, reduceMotion: false)
    XCTAssertEqual(late, .inactive)
    XCTAssertEqual(controller.testPhasePurpose, .confirm)
  }

  func testPINBackgroundConcealsBeforeCallbackAndRejectsLatePhase() {
    let retired = expectation(description: "background retired PIN")
    var callbackSawShield = false
    var controller: IOSWalletPINViewController!
    controller = IOSWalletPINViewController(purpose: .unlock) { result in
      callbackSawShield = controller.testShieldVisible
      if case .failure(.cancelled) = result { retired.fulfill() }
      else { XCTFail("Expected background cancellation") }
    }
    attachIfNeeded(controller)
    NotificationCenter.default.post(
      name: UIApplication.didEnterBackgroundNotification, object: nil)
    wait(for: [retired], timeout: 1)
    XCTAssertTrue(callbackSawShield)
    var late: IOSVaultFailure?
    controller.replace(
      purpose: .confirm, feedback: .none,
      completion: { result in
        if case .failure(let failure) = result { late = failure }
      })
    XCTAssertEqual(late, .inactive)
    XCTAssertEqual(controller.testPhasePurpose, .unlock)
  }

  func testPINNavigationStaysDisabledUntilTheNextPhaseIsApplied() throws {
    for purpose in [IOSWalletPINPurpose.confirm, .authorize] {
      var submissions = 0, cancellations = 0, navigation = 0
      let controller = IOSWalletPINViewController(
        purpose: purpose
      ) { result in
        switch result {
        case .success(let pin): submissions += 1; pin.erase()
        case .failure: cancellations += 1
        }
      }
      enter([1, 2, 3, 4, 5, 6], in: controller)
      let button = try XCTUnwrap(descendants(controller.view).compactMap { $0 as? UIButton }
        .first { $0.accessibilityIdentifier == "native.wallet.pin.back" })
      XCTAssertFalse(button.isEnabled)
      button.sendActions(for: .touchUpInside)
      XCTAssertEqual(submissions, 1)
      XCTAssertEqual(cancellations, 0)
      XCTAssertEqual(navigation, 0)
      controller.replace(purpose: purpose, feedback: .mismatch,
        phaseBackAction: { navigation += 1 },
        completion: { _ in }, reduceMotion: true)
      RunLoop.main.run(until: Date().addingTimeInterval(0.05))
      XCTAssertTrue(button.isEnabled)
      button.sendActions(for: .touchUpInside)
      XCTAssertEqual(navigation, purpose == .confirm ? 1 : 0)
      controller.finishPresentation()
    }
  }

  func testPINBackDuringNativeAttemptCannotCancelUntilItsResultArrives() throws {
    let started = expectation(description: "PIN worker started")
    let drained = expectation(description: "PIN worker drained")
    let delivered = expectation(description: "cancellation delivered after drain")
    let retry = expectation(description: "result makes the same PIN interactive again")
    let allowReturn = DispatchSemaphore(value: 0)
    var controller: IOSWalletPINViewController!
    var phaseChanges = 0
    var workerReturned = false
    let flow = IOSWalletPINAttemptFlow(
      purpose: .authorize,
      worker: DispatchQueue(label: "multi-wallet-motion-cancel-drain"),
      presenter: {
        controller = $0
        controller.testPhaseChanged = { _, _ in phaseChanges += 1; retry.fulfill() }
      },
      attempt: { _, current in
        started.fulfill()
        _ = allowReturn.wait(timeout: .now() + 2)
        XCTAssertTrue(current())
        workerReturned = true
        drained.fulfill()
        return IOSWalletAttemptResult(
          outcome: .mismatch, delayMilliseconds: 0, continuation: Data())
      })
    flow.start { result in
      XCTAssertTrue(workerReturned, "Terminal callback must not outrun accepted worker cleanup")
      if case .failure(.cancelled) = result { delivered.fulfill() }
      else { XCTFail("Expected cancellation after drain") }
    }

    enter([1, 2, 3, 4, 5, 6], in: controller)
    wait(for: [started], timeout: 1)
    let back = try XCTUnwrap(descendants(controller.view).compactMap { $0 as? UIButton }
      .first { $0.accessibilityIdentifier == "native.wallet.pin.back" })
    XCTAssertFalse(back.isEnabled)
    back.sendActions(for: .touchUpInside)
    XCTAssertFalse(controller.testShieldVisible)
    allowReturn.signal()
    wait(for: [drained, retry], timeout: 2)
    XCTAssertTrue(back.isEnabled)
    back.sendActions(for: .touchUpInside)
    wait(for: [delivered], timeout: 2)
    XCTAssertEqual(phaseChanges, 1)
  }

  func testPasscodeChangeCancellationReleasesOldAuthorizationAfterWorkerDrain() {
    let oldPrompt = expectation(description: "old PIN")
    let newPrompt = expectation(description: "new PIN")
    let terminal = expectation(description: "terminal cancellation")
    let drained = expectation(description: "authorization released")
    let authorization = Data(repeating: 0xA7, count: 32)
    var controllers: [IOSWalletPINViewController] = []
    var released = Data()
    let flow = IOSWalletPasscodeChangeFlow(
      worker: DispatchQueue(label: "multi-wallet-change-cancel"),
      presenter: { controller in
        controllers.append(controller)
        oldPrompt.fulfill()
        controller.testPhaseChanged = { purpose, _ in
          if purpose == .set { newPrompt.fulfill() }
        }
      },
      oldAttempt: { _, _, current in
        XCTAssertTrue(current())
        return IOSWalletAttemptResult(outcome: .ok, delayMilliseconds: 0, continuation: authorization)
      },
      newAttempt: { _, _, _ in XCTFail("Cancelled new PIN must not run"); throw IOSVaultFailure.storage },
      release: { released = $0 })
    flow.start { outcome in
      if case .failure(.cancelled) = outcome { terminal.fulfill() }
      else { XCTFail("Expected cancellation") }
    }
    wait(for: [oldPrompt], timeout: 1)
    enter([1, 2, 3, 4, 5, 6], in: controllers[0])
    wait(for: [newPrompt], timeout: 2)
    flow.cancel { drained.fulfill() }
    wait(for: [terminal, drained], timeout: 2)
    XCTAssertEqual(released, authorization)
  }

  func testPasscodeChangeOriginalDeadlinePreventsNewCredentialDocumentCommit() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-change-original-deadline-\(UUID().uuidString)",
                              isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let walletFiles = files(directory)
    var now: TimeInterval = 10
    let store = IOSMultiWalletStore(
      files: walletFiles,
      roots: IOSWalletRootStore(keychain: MultiWalletRoot64Keychain()),
      monotonicNow: { now })
    try store.prepareEmptyStore()
    let oldPIN = pin([1, 2, 3, 4, 5, 6])
    assertOK(try addPublicWallet(to: store, pin: oldPIN, origin: 2))
    let before = try walletFiles.snapshot()
    let oldPrompt = expectation(description: "old PIN")
    let setPrompt = expectation(description: "set PIN")
    let confirmPrompt = expectation(description: "confirm PIN")
    let terminal = expectation(description: "expired original authorization")
    var controller: IOSWalletPINViewController!
    var newAttemptSyncs = 0
    let flow = IOSWalletPasscodeChangeFlow(
      store: store,
      worker: DispatchQueue(label: "multi-wallet-change-original-deadline"),
      monotonicNow: { now },
      presenter: { value in
        controller = value
        oldPrompt.fulfill()
        controller.testPhaseChanged = { purpose, _ in
          if purpose == .set {
            walletFiles.testFullSync = { _ in
              newAttemptSyncs += 1
              if newAttemptSyncs == 2 { now = 131 }
              return 0
            }
            setPrompt.fulfill()
          }
          if purpose == .confirm { confirmPrompt.fulfill() }
        }
      })
    flow.start { result in
      guard case .failure(.cancelled) = result else {
        XCTFail("Expiry must release the retained authorization and cancel cleanly")
        terminal.fulfill()
        return
      }
      terminal.fulfill()
    }

    wait(for: [oldPrompt], timeout: 1)
    enter([1, 2, 3, 4, 5, 6], in: controller)
    wait(for: [setPrompt], timeout: 2)
    enter([6, 5, 4, 3, 2, 1], in: controller)
    wait(for: [confirmPrompt], timeout: 1)
    enter([6, 5, 4, 3, 2, 1], in: controller)
    wait(for: [terminal], timeout: 2)

    XCTAssertEqual(newAttemptSyncs, 2)
    XCTAssertEqual(try walletFiles.snapshot().document, before.document)
  }

  func testPasscodeChangeCancellationDuringOldAuthenticationReleasesLateAuthorization() {
    let oldPrompt = expectation(description: "old PIN")
    let workerStarted = expectation(description: "old authentication started")
    let terminal = expectation(description: "terminal cancellation")
    let cancellationReported = expectation(description: "cancel reports cancellation")
    let released = expectation(description: "late old authorization released")
    let allowReturn = DispatchSemaphore(value: 0)
    let authorization = Data(repeating: 0xD7, count: 32)
    var controllers: [IOSWalletPINViewController] = []
    var releaseCalls = 0
    let flow = IOSWalletPasscodeChangeFlow(
      worker: DispatchQueue(label: "multi-wallet-change-old-auth-cancel"),
      presenter: { controller in
        controllers.append(controller)
        oldPrompt.fulfill()
      },
      oldAttempt: { _, _, current in
        workerStarted.fulfill()
        _ = allowReturn.wait(timeout: .now() + 2)
        XCTAssertFalse(current())
        return IOSWalletAttemptResult(
          outcome: .ok, delayMilliseconds: 0, continuation: authorization)
      },
      newAttempt: { _, _, _ in
        XCTFail("A cancelled old-PIN authentication must not start the new-PIN worker")
        throw IOSVaultFailure.storage
      },
      release: { token in
        releaseCalls += 1
        XCTAssertEqual(token, authorization)
        released.fulfill()
      })
    flow.start { outcome in
      if case .failure(.cancelled) = outcome { terminal.fulfill() }
      else { XCTFail("Old-PIN authentication alone must never report a changed passcode") }
    }
    wait(for: [oldPrompt], timeout: 1)
    enter([1, 2, 3, 4, 5, 6], in: controllers[0])
    wait(for: [workerStarted], timeout: 1)
    flow.cancelReporting { outcome in
      if case .failure(.cancelled) = outcome { cancellationReported.fulfill() }
      else { XCTFail("Cancellation must not report a change before the new-PIN commit") }
    }
    allowReturn.signal()
    wait(for: [terminal, cancellationReported, released], timeout: 2)
    XCTAssertEqual(releaseCalls, 1)
    XCTAssertEqual(controllers.count, 1)
  }

  func testPasscodeChangeCancellationDoesNotHideDurableStorageFailure() {
    let oldPrompt = expectation(description: "old PIN")
    let setPrompt = expectation(description: "set PIN")
    let confirmPrompt = expectation(description: "confirm PIN")
    let workerStarted = expectation(description: "change worker started")
    let terminal = expectation(description: "terminal storage")
    let drained = expectation(description: "cleanup drained")
    let allowReturn = DispatchSemaphore(value: 0)
    let authorization = Data(repeating: 0xB7, count: 32)
    var controllers: [IOSWalletPINViewController] = []
    let flow = IOSWalletPasscodeChangeFlow(
      worker: DispatchQueue(label: "multi-wallet-change-storage"),
      presenter: { controller in
        controllers.append(controller)
        oldPrompt.fulfill()
        controller.testPhaseChanged = { purpose, _ in
          if purpose == .set { setPrompt.fulfill() }
          if purpose == .confirm { confirmPrompt.fulfill() }
        }
      },
      oldAttempt: { _, _, _ in
        IOSWalletAttemptResult(outcome: .ok, delayMilliseconds: 0, continuation: authorization)
      },
      newAttempt: { _, _, current in
        workerStarted.fulfill()
        _ = allowReturn.wait(timeout: .now() + 2)
        XCTAssertFalse(current())
        throw IOSVaultFailure.storage
      },
      release: { XCTAssertEqual($0, authorization) })
    flow.start { outcome in
      if case .failure(.storage) = outcome { terminal.fulfill() }
      else { XCTFail("Durable uncertainty must survive generation revocation") }
    }
    wait(for: [oldPrompt], timeout: 1)
    enter([1, 2, 3, 4, 5, 6], in: controllers[0])
    wait(for: [setPrompt], timeout: 2)
    enter([6, 5, 4, 3, 2, 1], in: controllers[0])
    wait(for: [confirmPrompt], timeout: 1)
    enter([6, 5, 4, 3, 2, 1], in: controllers[0])
    wait(for: [workerStarted], timeout: 1)
    flow.cancel { drained.fulfill() }
    allowReturn.signal()
    wait(for: [terminal, drained], timeout: 2)
  }

  func testPasscodeChangeCancellationReportsLateDurableSuccess() {
    let oldPrompt = expectation(description: "old PIN")
    let setPrompt = expectation(description: "set PIN")
    let confirmPrompt = expectation(description: "confirm PIN")
    let workerStarted = expectation(description: "change worker started")
    let terminal = expectation(description: "terminal success")
    let cancellationReported = expectation(description: "cancel reports success")
    let allowReturn = DispatchSemaphore(value: 0)
    let authorization = Data(repeating: 0xC7, count: 32)
    var controllers: [IOSWalletPINViewController] = []
    let flow = IOSWalletPasscodeChangeFlow(
      worker: DispatchQueue(label: "multi-wallet-change-late-success"),
      presenter: { controller in
        controllers.append(controller)
        oldPrompt.fulfill()
        controller.testPhaseChanged = { purpose, _ in
          if purpose == .set { setPrompt.fulfill() }
          if purpose == .confirm { confirmPrompt.fulfill() }
        }
      },
      oldAttempt: { _, _, _ in
        IOSWalletAttemptResult(outcome: .ok, delayMilliseconds: 0, continuation: authorization)
      },
      newAttempt: { _, _, current in
        workerStarted.fulfill()
        _ = allowReturn.wait(timeout: .now() + 2)
        XCTAssertFalse(current())
        return IOSWalletAttemptResult(outcome: .ok, delayMilliseconds: 0, continuation: Data())
      },
      release: { _ in XCTFail("Committed authorization must not be cancelled") })
    flow.start { outcome in
      if case .success = outcome { terminal.fulfill() }
      else { XCTFail("Durable passcode change must report success") }
    }
    wait(for: [oldPrompt], timeout: 1)
    enter([1, 2, 3, 4, 5, 6], in: controllers[0])
    wait(for: [setPrompt], timeout: 2)
    enter([6, 5, 4, 3, 2, 1], in: controllers[0])
    wait(for: [confirmPrompt], timeout: 1)
    enter([6, 5, 4, 3, 2, 1], in: controllers[0])
    wait(for: [workerStarted], timeout: 1)
    flow.cancelReporting { outcome in
      if case .success = outcome { cancellationReported.fulfill() }
      else { XCTFail("Cancellation callback must report the durable change") }
    }
    allowReturn.signal()
    wait(for: [terminal, cancellationReported], timeout: 2)
  }

  func testPasscodeChangeCaptureDuringAcceptedWorkerRevokesGenerationAndReportsLateSuccess() {
    let oldPrompt = expectation(description: "old PIN")
    let setPrompt = expectation(description: "set PIN")
    let confirmPrompt = expectation(description: "confirm PIN")
    let workerStarted = expectation(description: "change worker started")
    let terminal = expectation(description: "terminal durable success")
    let allowReturn = DispatchSemaphore(value: 0)
    let authorization = Data(repeating: 0xC8, count: 32)
    var controller: IOSWalletPINViewController!
    let flow = IOSWalletPasscodeChangeFlow(
      worker: DispatchQueue(label: "multi-wallet-change-capture-success"),
      presenter: { value in
        controller = value
        oldPrompt.fulfill()
        controller.testPhaseChanged = { purpose, _ in
          if purpose == .set { setPrompt.fulfill() }
          if purpose == .confirm { confirmPrompt.fulfill() }
        }
      },
      oldAttempt: { _, _, _ in
        IOSWalletAttemptResult(outcome: .ok, delayMilliseconds: 0, continuation: authorization)
      },
      newAttempt: { _, _, current in
        workerStarted.fulfill()
        _ = allowReturn.wait(timeout: .now() + 2)
        XCTAssertFalse(current())
        return IOSWalletAttemptResult(outcome: .ok, delayMilliseconds: 0, continuation: Data())
      },
      release: { _ in XCTFail("A committed passcode change must not release authorization") })
    flow.start { outcome in
      if case .success = outcome { terminal.fulfill() }
      else { XCTFail("Durable change must win after capture revokes its presentation") }
    }

    wait(for: [oldPrompt], timeout: 1)
    enter([1, 2, 3, 4, 5, 6], in: controller)
    wait(for: [setPrompt], timeout: 2)
    enter([6, 5, 4, 3, 2, 1], in: controller)
    wait(for: [confirmPrompt], timeout: 1)
    enter([6, 5, 4, 3, 2, 1], in: controller)
    wait(for: [workerStarted], timeout: 1)
    controller.testDisplaySafety = { false }
    controller.testCaptureTraitChanged()
    XCTAssertTrue(controller.testShieldVisible)
    allowReturn.signal()
    wait(for: [terminal], timeout: 2)
  }

  func testActualBackgroundInvokesMultiWalletLockToClearSelection() {
    let locked = expectation(description: "multi-wallet selected cache locked")
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(admission: admission)
    let bridge = NativeBridge(testVault: coordinator, admission: admission)
    bridge.testMultiWalletBackgroundLock = { locked.fulfill() }

    bridge.resetSensitiveState()

    wait(for: [locked], timeout: 2)
  }

  func testForegroundCannotAdmitMultiWalletWorkUntilBackgroundLockDrains() {
    let lockStarted = expectation(description: "background multi-wallet lock started")
    let lockFinished = expectation(description: "background multi-wallet lock finished")
    let allowLockToFinish = DispatchSemaphore(value: 0)
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(admission: admission)
    let bridge = NativeBridge(testVault: coordinator, admission: admission)
    var resumeNotifications = 0
    let resumeObserver = NotificationCenter.default.addObserver(
      forName: NativeBridge.custodyResumed, object: nil, queue: .main
    ) { _ in resumeNotifications += 1 }
    defer { NotificationCenter.default.removeObserver(resumeObserver) }
    bridge.testMultiWalletBackgroundLockDidFinish = { lockFinished.fulfill() }
    bridge.testMultiWalletBackgroundLock = {
      lockStarted.fulfill()
      _ = allowLockToFinish.wait(timeout: .now() + 2)
    }

    onMain { bridge.resetSensitiveState() }
    wait(for: [lockStarted], timeout: 1)
    onMain {
      bridge.didBecomeActive()
      XCTAssertTrue(bridge.testMultiWalletBackgroundLockIsPending,
        "Foreground must not reopen native wallet admission before the old Root64 lock drains")
      XCTAssertEqual(resumeNotifications, 0,
        "Existing custody owners must not resume before the old Root64 lock drains")
    }

    allowLockToFinish.signal()
    wait(for: [lockFinished], timeout: 1)
    onMain {
      XCTAssertFalse(bridge.testMultiWalletBackgroundLockIsPending)
      XCTAssertEqual(resumeNotifications, 1)
    }
  }

  func testTimedOutBackgroundLockKeepsLocalFenceAndRetriesOnForeground() {
    let firstAttemptStarted = expectation(description: "background lock started")
    let firstAttemptFinished = expectation(description: "timed-out background lock finished")
    let retryFinished = expectation(description: "foreground background-lock retry finished")
    let allowTimeout = DispatchSemaphore(value: 0)
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(admission: admission)
    let bridge = NativeBridge(testVault: coordinator, admission: admission)
    var attempts = 0
    bridge.testMultiWalletBackgroundLockDeadline = { IOSMonotonicClock.now() - 1 }
    bridge.testMultiWalletBackgroundLockDidFinish = {
      if attempts == 1 { firstAttemptFinished.fulfill() }
      else { retryFinished.fulfill() }
    }
    bridge.testMultiWalletBackgroundLock = {
      attempts += 1
      if attempts == 1 {
        firstAttemptStarted.fulfill()
        _ = allowTimeout.wait(timeout: .now() + 1)
        throw IOSVaultFailure.busy
      }
    }

    onMain { bridge.resetSensitiveState() }
    wait(for: [firstAttemptStarted], timeout: 1)
    onMain { bridge.didBecomeActive() }
    allowTimeout.signal()
    wait(for: [firstAttemptFinished], timeout: 1)
    onMain {
      XCTAssertTrue(bridge.testMultiWalletBackgroundLockIsPending,
        "A timed-out keyless drain must retain its local admission fence")
      XCTAssertFalse(bridge.testMultiWalletBackgroundLockHasCleanupFault,
        "A command-6 timeout cannot latch a global custody storage fault")
    }
    wait(for: [retryFinished], timeout: 1)
    onMain {
      XCTAssertFalse(bridge.testMultiWalletBackgroundLockIsPending)
      XCTAssertFalse(bridge.testMultiWalletBackgroundLockHasCleanupFault)
      XCTAssertEqual(attempts, 2)
    }
  }

  func testRecoveryDuplicateRetriesBeforeDurableDraftAddition() {
    let gate = IOSVaultStorageGate()
    let owner = try! gate.reserveOwner()
    defer { owner.close() }
    let prompts = (0..<4).map { expectation(description: "PIN prompt \($0)") }
    let completed = expectation(description: "recovery completed")
    var controllers: [IOSWalletPINViewController] = []
    var checks = 0
    var finishes = 0
    let committer = IOSMultiWalletRecoveryCommitter(
      storageOwner: owner,
      worker: DispatchQueue(label: "multi-wallet-recovery-retry"),
      presentPIN: { purpose, feedback, method, completion in
        XCTAssertEqual(purpose, .set)
        let controller = IOSWalletPINViewController(
          purpose: purpose, feedback: feedback, completion: completion)
        var phase = 1
        controller.testPhaseChanged = { _, _ in prompts[phase].fulfill(); phase += 1 }
        controllers.append(controller)
        prompts[0].fulfill()
        return controller
      },
      authorizePIN: { pin, current in
        checks += 1
        XCTAssertEqual(finishes, 0, "Duplicate checking precedes any draft publication")
        if checks == 1 {
          return IOSWalletAttemptResult(outcome: .duplicate, delayMilliseconds: 0, continuation: Data())
        }
        return try self.checkedRecoveryCredential(pin, current: current)
      },
      prepareStore: {},
      commitAuthorized: { authorization, _, _, _, current in
        XCTAssertTrue(current())
        XCTAssertEqual(authorization, Data(repeating: 7, count: 32))
        XCTAssertEqual(checks, 2)
        finishes += 1
        return IOSWalletAttemptResult(outcome: .ok, delayMilliseconds: 0, continuation: Data())
      },
      cleanupLock: {})
    beginCheckedRecovery(committer) { result in
      if case .failure(let failure) = result { XCTFail("Unexpected failure: \(failure)") }
      completed.fulfill()
    }
    wait(for: [prompts[0]], timeout: 1)
    enter([1, 2, 3, 4, 5, 6], in: controllers[0])
    wait(for: [prompts[1]], timeout: 1)
    enter([1, 2, 3, 4, 5, 6], in: controllers[0])
    wait(for: [prompts[2]], timeout: 2)
    XCTAssertEqual(finishes, 0)
    XCTAssertEqual(controllers.count, 1)
    let retryLabels = descendants(controllers[0].view).compactMap { ($0 as? UILabel)?.text }
    XCTAssertTrue(retryLabels.contains("Another vault on this phone opens with this PIN. Choose different digits."))
    enter([6, 5, 4, 3, 2, 1], in: controllers[0])
    wait(for: [prompts[3]], timeout: 1)
    enter([6, 5, 4, 3, 2, 1], in: controllers[0])
    wait(for: [completed], timeout: 2)
    XCTAssertEqual(checks, 2)
    XCTAssertEqual(finishes, 1)
  }

  func testPasswordSetupDuplicateAndDelayedRetriesPreserveCredentialMethod() throws {
    let gate = IOSVaultStorageGate()
    let owner = try gate.reserveOwner()
    defer { owner.close() }
    let duplicatePresented = expectation(description: "password duplicate presented")
    let delayedPresented = expectation(description: "password delay presented")
    let setupCancelled = expectation(description: "setup reports cancellation")
    let cancelled = expectation(description: "setup cancelled")
    var controller: IOSWalletPINViewController?
    var attempts = 0
    let committer = IOSMultiWalletRecoveryCommitter(
      storageOwner: owner,
      worker: DispatchQueue(label: "multi-wallet-password-setup-retry"),
      presentPIN: { purpose, feedback, method, completion in
        XCTAssertEqual(purpose, .set)
        let presented = IOSWalletPINViewController(
          purpose: purpose, feedback: feedback, showsSetupProgress: true,
          credentialMethod: .password, completion: completion)
        controller = presented
        return presented
      },
      authorizePIN: { pin, current in
        XCTAssertTrue(current())
        XCTAssertEqual(pin.method, .password)
        attempts += 1
        return IOSWalletAttemptResult(
          outcome: attempts == 1 ? .duplicate : .delayed,
          delayMilliseconds: attempts == 1 ? 0 : 30_000,
          continuation: Data())
      },
      prepareStore: {},
      commitAuthorized: { _, _, _, _, _ in throw IOSVaultFailure.invalidInput },
      cleanupLock: {})

    onMain {
      committer.beginSetup { result in
        switch result {
        case .failure(.cancelled): setupCancelled.fulfill()
        case .failure(let failure): XCTFail("Unexpected setup failure: \(failure)")
        case .success: XCTFail("Cancelled setup unexpectedly succeeded")
        }
      }
      guard let controller else { XCTFail("Password setup was not presented"); return }
      controller.loadViewIfNeeded()
      controller.testPhaseChanged = { _, feedback in
        XCTAssertEqual(controller.testCredentialMethod, .password)
        if feedback == .duplicate { duplicatePresented.fulfill() }
        if case .delayed = feedback { delayedPresented.fulfill() }
      }
      submitPassword("Password1!", in: controller)
    }
    wait(for: [duplicatePresented], timeout: 2)
    onMain {
      guard let controller else { XCTFail("Password setup was released"); return }
      submitPassword("Different2@", in: controller)
    }
    wait(for: [delayedPresented], timeout: 2)
    onMain {
      XCTAssertEqual(controller?.testCredentialMethod, .password)
      committer.cancelSetup { result in
        if case .failure(let failure) = result, failure != .cancelled {
          XCTFail("Unexpected cleanup failure: \(failure)")
        }
        cancelled.fulfill()
      }
    }
    wait(for: [setupCancelled, cancelled], timeout: 2)
    XCTAssertEqual(attempts, 2)
  }

  func testRecoverySetBackRetainsAdmissionAndResumesCredentialBeforeDraft() throws {
    let gate = IOSVaultStorageGate()
    let owner = try gate.reserveOwner()
    defer { owner.close() }
    let prompts = (0..<3).map { expectation(description: "PIN prompt \($0)") }
    let returnedToChoice = expectation(description: "Set Back returns to method choice")
    let completed = expectation(description: "resumed recovery completed")
    var controllers: [IOSWalletPINViewController] = []
    var additions = 0
    var aborts = 0
    var terminals = 0
    var committer: IOSMultiWalletRecoveryCommitter!
    committer = IOSMultiWalletRecoveryCommitter(
      storageOwner: owner, worker: DispatchQueue(label: "recovery-method-back"),
      presentPIN: { purpose, feedback, method, completion in
        let controller = IOSWalletPINViewController(
          purpose: purpose, feedback: feedback, showsSetupProgress: true,
          credentialMethod: method, setupMethodBackAction: { committer.returnToSetupChoice() },
          completion: completion)
        if controllers.count == 1 {
          controller.testPhaseChanged = { next, _ in if next == .confirm { prompts[2].fulfill() } }
        }
        controllers.append(controller); prompts[controllers.count - 1].fulfill()
        return controller
      },
      authorizePIN: checkedRecoveryCredential, prepareStore: {},
      commitAuthorized: { authorization, _, _, _, current in
        XCTAssertTrue(current())
        XCTAssertEqual(authorization, Data(repeating: 7, count: 32))
        additions += 1
        return IOSWalletAttemptResult(outcome: .ok, delayMilliseconds: 0, continuation: Data())
      }, cleanupLock: {}, abortDraft: { _ in aborts += 1; return 0 })
    try committer.chooseSetupCredential(.pin, useBiometrics: false) {
      controllers[0].dismiss(animated: false) { returnedToChoice.fulfill() }
    }
    beginCheckedRecovery(committer) { result in
      terminals += 1
      if case .failure(let failure) = result { XCTFail("Unexpected failure: \(failure)") }
      completed.fulfill()
    }
    wait(for: [prompts[0]], timeout: 1)
    attachIfNeeded(controllers[0])
    let back = try XCTUnwrap(descendants(controllers[0].view).compactMap { $0 as? UIButton }
      .first { $0.accessibilityIdentifier == "native.wallet.pin.back" })
    back.sendActions(for: .touchUpInside)
    wait(for: [returnedToChoice], timeout: 1)
    XCTAssertEqual(terminals, 0)
    XCTAssertEqual(additions, 0)
    XCTAssertEqual(aborts, 0, "No word draft is admitted before the checked credential")
    XCTAssertThrowsError(try gate.reserveRemoval()) { XCTAssertEqual($0 as? IOSVaultFailure, .busy) }
    try committer.resumeSetupCredential()
    wait(for: [prompts[1]], timeout: 1)
    enter([1, 2, 3, 4, 5, 6], in: controllers[1])
    wait(for: [prompts[2]], timeout: 1)
    XCTAssertEqual(controllers.count, 2)
    enter([1, 2, 3, 4, 5, 6], in: controllers[1])
    wait(for: [completed], timeout: 2)
    XCTAssertEqual(terminals, 1)
    XCTAssertEqual(additions, 1)
    XCTAssertEqual(aborts, 0)
  }

  func testRestoredCredentialBackResumesAdmissionWithoutAWalletStart() throws {
    let gate = IOSVaultStorageGate()
    let owner = try gate.reserveOwner()
    defer { owner.close() }
    let prompts = (0..<3).map { expectation(description: "PIN prompt \($0)") }
    let returnedToChoice = expectation(description: "Restore Set Back returns to method choice")
    let completed = expectation(description: "resumed restore completed")
    var controllers: [IOSWalletPINViewController] = []
    var storedChoice: IOSWalletStartChoice?
    var aborts = 0
    var committer: IOSMultiWalletRecoveryCommitter!
    committer = IOSMultiWalletRecoveryCommitter(
      storageOwner: owner, worker: DispatchQueue(label: "restore-method-back"),
      presentPIN: { purpose, feedback, method, completion in
        let controller = IOSWalletPINViewController(
          purpose: purpose, feedback: feedback, showsSetupProgress: true,
          credentialMethod: method, setupMethodBackAction: { committer.returnToSetupChoice() },
          completion: completion)
        if controllers.count == 1 {
          controller.testPhaseChanged = { next, _ in if next == .confirm { prompts[2].fulfill() } }
        }
        controllers.append(controller); prompts[controllers.count - 1].fulfill()
        return controller
      },
      authorizePIN: checkedRecoveryCredential, prepareStore: {},
      commitAuthorized: { authorization, proof, _, _, current in
        XCTAssertTrue(current())
        XCTAssertEqual(authorization, Data(repeating: 7, count: 32))
        storedChoice = try IOSWalletAdditionMetadata(proof.additionMetadata).walletStart
        return IOSWalletAttemptResult(outcome: .ok, delayMilliseconds: 0, continuation: Data())
      }, cleanupLock: {}, abortDraft: { _ in aborts += 1; return 0 })
    try committer.chooseSetupCredential(.pin, useBiometrics: false) {
      controllers[0].dismiss(animated: false) { returnedToChoice.fulfill() }
    }
    beginCheckedRecovery(committer, restored: true) { result in
      if case .failure(let failure) = result { XCTFail("Unexpected failure: \(failure)") }
      completed.fulfill()
    }
    wait(for: [prompts[0]], timeout: 1)
    attachIfNeeded(controllers[0])
    let back = try XCTUnwrap(descendants(controllers[0].view).compactMap { $0 as? UIButton }
      .first { $0.accessibilityIdentifier == "native.wallet.pin.back" })
    back.sendActions(for: .touchUpInside)
    wait(for: [returnedToChoice], timeout: 1)
    XCTAssertNil(storedChoice)
    XCTAssertEqual(aborts, 0)
    try committer.resumeSetupCredential()
    wait(for: [prompts[1]], timeout: 1)
    enter([1, 2, 3, 4, 5, 6], in: controllers[1])
    wait(for: [prompts[2]], timeout: 1)
    enter([1, 2, 3, 4, 5, 6], in: controllers[1])
    wait(for: [completed], timeout: 2)
    XCTAssertEqual(storedChoice, IOSWalletStartChoice.none)
    XCTAssertEqual(aborts, 0)
  }

  func testRecoveryConfirmationMismatchReturnsToSetWithNonverbalSignal() throws {
    let gate = IOSVaultStorageGate()
    let owner = try gate.reserveOwner()
    defer { owner.close() }
    let presented = expectation(description: "PIN controller presented")
    let confirmation = expectation(description: "confirmation phase")
    let mismatch = expectation(description: "nonverbal confirmation mismatch")
    let cleanup = expectation(description: "mismatch fixture cleaned up")
    var controller: IOSWalletPINViewController!
    var mismatchSignals = 0
    let committer = IOSMultiWalletRecoveryCommitter(
      storageOwner: owner,
      worker: DispatchQueue(label: "multi-wallet-recovery-confirm-mismatch"),
      presentPIN: { purpose, feedback, method, completion in
        controller = IOSWalletPINViewController(
          purpose: purpose, feedback: feedback, completion: completion)
        controller.testConfirmationMismatchSignaled = {
          mismatchSignals += 1
          mismatch.fulfill()
        }
        controller.testPhaseChanged = { purpose, feedback in
          if purpose == .confirm { confirmation.fulfill() }
          if feedback == .confirmationMismatch {
            XCTAssertEqual(purpose, .set)
          }
        }
        presented.fulfill()
        return controller
      },
      authorizePIN: { _, _ in
        XCTFail("A mismatched confirmation must not authorize setup")
        throw IOSVaultFailure.storage
      },
      prepareStore: {},
      commitAuthorized: { _, _, _, _, _ in
        XCTFail("A mismatched confirmation must not reach Rust storage")
        throw IOSVaultFailure.storage
      },
      cleanupLock: {},
      abortDraft: { _ in 0 })

    beginCheckedRecovery(committer) { result in
      if case .failure(.cancelled) = result { return }
      XCTFail("Expected fixture cancellation, got \(result)")
    }

    wait(for: [presented], timeout: 1)
    enter([1, 2, 3, 4, 5, 6], in: controller)
    wait(for: [confirmation], timeout: 1)
    enter([6, 5, 4, 3, 2, 1], in: controller)
    wait(for: [mismatch], timeout: 1)
    XCTAssertEqual(mismatchSignals, 1)
    XCTAssertEqual(controller.testPhasePurpose, .set)
    XCTAssertEqual(controller.testPhaseFeedback, .confirmationMismatch)
    XCTAssertNotNil(controller.testIndicators.layer.animation(
      forKey: "confirmation-mismatch"))
    XCTAssertFalse(descendants(controller.view).compactMap { ($0 as? UILabel)?.text }
      .contains(IOSNativeCopy.walletPINMismatch),
      "Confirmation mismatch must not borrow the unlock-error copy")

    committer.cancelRecovery { _ in cleanup.fulfill() }
    wait(for: [cleanup], timeout: 2)
  }

  func testRecoveryConfirmBackReturnsToSetInSameControllerWithoutConsumingDraft() throws {
    let gate = IOSVaultStorageGate()
    let owner = try gate.reserveOwner()
    defer { owner.close() }
    let presented = expectation(description: "one PIN controller presented")
    let confirmOne = expectation(description: "first confirmation phase")
    let returnedToSet = expectation(description: "confirmation Back returned to Set")
    let confirmTwo = expectation(description: "second confirmation phase")
    let completed = expectation(description: "recovery completed after phase reversal")
    var controller: IOSWalletPINViewController!
    var phaseEvents: [IOSWalletPINPurpose] = []
    var additions = 0
    let committer = IOSMultiWalletRecoveryCommitter(
      storageOwner: owner,
      worker: DispatchQueue(label: "multi-wallet-recovery-confirm-back"),
      presentPIN: { purpose, feedback, method, completion in
        XCTAssertNil(controller, "Set and Confirm must share one controller")
        controller = IOSWalletPINViewController(
          purpose: purpose, feedback: feedback, completion: completion)
        controller.testPhaseChanged = { purpose, _ in
          phaseEvents.append(purpose)
          switch phaseEvents.count {
          case 1: confirmOne.fulfill()
          case 2: returnedToSet.fulfill()
          case 3: confirmTwo.fulfill()
          default: XCTFail("Unexpected PIN phase: \(purpose)")
          }
        }
        presented.fulfill()
        return controller
      },
      authorizePIN: checkedRecoveryCredential,
      prepareStore: {},
      commitAuthorized: { _, _, _, _, current in
        XCTAssertTrue(current())
        additions += 1
        return IOSWalletAttemptResult(
          outcome: .ok, delayMilliseconds: 0, continuation: Data())
      },
      cleanupLock: {},
      abortDraft: { _ in XCTFail("Confirm Back must not abort the draft"); return 0 })

    beginCheckedRecovery(committer) { result in
      if case .failure(let failure) = result { XCTFail("Unexpected failure: \(failure)") }
      completed.fulfill()
    }

    wait(for: [presented], timeout: 1)
    enter([1, 2, 3, 4, 5, 6], in: controller)
    wait(for: [confirmOne], timeout: 1)
    XCTAssertEqual(controller.testPhasePurpose, .confirm)
    let exactController = ObjectIdentifier(controller)
    let back = try XCTUnwrap(descendants(controller.view).compactMap { $0 as? UIButton }
      .first { $0.accessibilityIdentifier == "native.wallet.pin.back" })
    back.sendActions(for: .touchUpInside)
    wait(for: [returnedToSet], timeout: 1)
    XCTAssertEqual(ObjectIdentifier(controller), exactController)
    XCTAssertEqual(controller.testPhasePurpose, .set)
    XCTAssertEqual(phaseEvents, [.confirm, .set])
    XCTAssertEqual(additions, 0)
    XCTAssertThrowsError(try gate.reserveRemoval()) { XCTAssertEqual($0 as? IOSVaultFailure, .busy) }

    enter([6, 5, 4, 3, 2, 1], in: controller)
    wait(for: [confirmTwo], timeout: 1)
    enter([6, 5, 4, 3, 2, 1], in: controller)
    wait(for: [completed], timeout: 2)
    XCTAssertEqual(additions, 1)
  }

  func testRecoveryCompletionConcealsPINUntilItsParentCloses() throws {
    let owner = try IOSVaultStorageGate().reserveOwner()
    defer { owner.close() }
    let ready = expectation(description: "recovery PIN ready")
    let confirm = expectation(description: "recovery confirm ready")
    let accepted = expectation(description: "accepted draft result scheduled")
    let held = expectation(description: "parent owns the still-concealed child during cleanup")
    let finished = expectation(description: "parent closes the entire native presentation")
    let worker = DispatchQueue(label: "recovery-one-return-cover")
    var paused = false
    defer { if paused { worker.resume() } }
    var pin: IOSWalletPINViewController!
    let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive }!
    let previous = scene.windows.first { $0.isKeyWindow }
    let window = UIWindow(windowScene: scene)
    let root = UIViewController(), parent = UIViewController()
    window.rootViewController = root
    window.makeKeyAndVisible()
    defer { window.isHidden = true; previous?.makeKey() }
    root.present(parent, animated: false)
    let committer = IOSMultiWalletRecoveryCommitter(
      storageOwner: owner, worker: worker,
      presentPIN: { purpose, feedback, method, completion in
        pin = IOSWalletPINViewController(purpose: purpose, feedback: feedback, completion: completion)
        pin.testDisplaySafety = { true }
        pin.testPhaseChanged = { next, _ in if next == .confirm { confirm.fulfill() } }
        parent.present(pin, animated: false)
        ready.fulfill()
        return pin
      }, authorizePIN: checkedRecoveryCredential, prepareStore: {},
      commitAuthorized: { _, _, _, _, current in
        XCTAssertTrue(current())
        worker.suspend()
        paused = true
        accepted.fulfill()
        return IOSWalletAttemptResult(outcome: .ok, delayMilliseconds: 0, continuation: Data())
      }, cleanupLock: {}, abortDraft: { _ in XCTFail("Successful draft was already consumed"); return 0 })
    beginCheckedRecovery(committer) { result in
      if case .failure = result { XCTFail("Expected successful recovery") }
      root.dismiss(animated: false) { finished.fulfill() }
    }

    wait(for: [ready], timeout: 1)
    let visibleDeadline = Date().addingTimeInterval(1)
    while pin.testShieldVisible && Date() < visibleDeadline {
      RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
    XCTAssertFalse(pin.testShieldVisible, "Start with the actually visible PIN, not its entry cover")
    XCTAssertTrue(pin.presentingViewController === parent)
    enter([1, 2, 3, 4, 5, 6], in: pin)
    wait(for: [confirm], timeout: 1)
    enter([1, 2, 3, 4, 5, 6], in: pin)
    wait(for: [accepted], timeout: 1)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
      XCTAssertTrue(pin.testShieldVisible, "Private content conceals before accepted cleanup")
      XCTAssertNil(parent.presentedViewController,
        "Credential-first setup detaches its erased child before draft publication")
      XCTAssertNil(pin.viewIfLoaded?.window)
      XCTAssertTrue(root.presentedViewController === parent)
      held.fulfill()
    }
    wait(for: [held], timeout: 1)
    worker.resume()
    paused = false
    wait(for: [finished], timeout: 2)
    XCTAssertNil(root.presentedViewController)
  }

  func testRecoveryBackDuringAcceptedDraftWorkerKeepsTheDraftAndCompletes() throws {
    let gate = IOSVaultStorageGate()
    let owner = try gate.reserveOwner()
    defer { owner.close() }
    let presented = expectation(description: "PIN controller presented")
    let confirm = expectation(description: "confirmation phase")
    let workerStarted = expectation(description: "draft worker started")
    let terminal = expectation(description: "successful draft addition after ignored Back")
    let allowReturn = DispatchSemaphore(value: 0)
    var controller: IOSWalletPINViewController!
    var phaseEvents: [IOSWalletPINPurpose] = []
    var aborts = 0
    let committer = IOSMultiWalletRecoveryCommitter(
      storageOwner: owner,
      worker: DispatchQueue(label: "multi-wallet-recovery-worker-back"),
      presentPIN: { purpose, feedback, method, completion in
        controller = IOSWalletPINViewController(
          purpose: purpose, feedback: feedback, completion: completion)
        controller.testPhaseChanged = { purpose, _ in
          phaseEvents.append(purpose)
          if purpose == .confirm { confirm.fulfill() }
        }
        presented.fulfill()
        return controller
      },
      authorizePIN: checkedRecoveryCredential,
      prepareStore: {},
      commitAuthorized: { _, _, _, _, current in
        workerStarted.fulfill()
        _ = allowReturn.wait(timeout: .now() + 2)
        XCTAssertTrue(current())
        return IOSWalletAttemptResult(
          outcome: .ok, delayMilliseconds: 0, continuation: Data())
      },
      cleanupLock: {},
      abortDraft: { _ in aborts += 1; return 0 })

    beginCheckedRecovery(committer) { result in
      if case .success = result { terminal.fulfill() }
      else { XCTFail("Back must not discard the accepted recovery addition") }
    }

    wait(for: [presented], timeout: 1)
    enter([1, 2, 3, 4, 5, 6], in: controller)
    wait(for: [confirm], timeout: 1)
    enter([1, 2, 3, 4, 5, 6], in: controller)
    wait(for: [workerStarted], timeout: 1)
    let back = try XCTUnwrap(descendants(controller.view).compactMap { $0 as? UIButton }
      .first { $0.accessibilityIdentifier == "native.wallet.pin.back" })
    XCTAssertFalse(back.isEnabled)
    back.sendActions(for: .touchUpInside)
    XCTAssertTrue(controller.testShieldVisible)
    XCTAssertNil(controller.viewIfLoaded?.window)
    allowReturn.signal()
    wait(for: [terminal], timeout: 2)
    XCTAssertEqual(phaseEvents, [.confirm])
    XCTAssertEqual(aborts, 0)
  }

  func testRecoveryCancellationAbortsDraftLocksSelectionAndDrainsOwnerUse() throws {
    let gate = IOSVaultStorageGate()
    let owner = try gate.reserveOwner()
    let prompt = expectation(description: "Set PIN")
    let confirm = expectation(description: "Confirm PIN")
    let entered = expectation(description: "checked draft worker entered")
    let terminal = expectation(description: "terminal cancellation")
    let cleanup = expectation(description: "cleanup")
    let release = DispatchSemaphore(value: 0)
    var controller: IOSWalletPINViewController!
    var aborts = 0
    var locks = 0
    var token = VaultNativeToken()
    withUnsafeMutableBytes(of: &token) { $0[0] = 1 }
    let expectedToken = withUnsafeBytes(of: token) { Data($0) }
    let committer = IOSMultiWalletRecoveryCommitter(
      storageOwner: owner, worker: DispatchQueue(label: "recovery-current-cancel"),
      presentPIN: { purpose, feedback, method, completion in
        controller = IOSWalletPINViewController(purpose: purpose, feedback: feedback, completion: completion)
        controller.testPhaseChanged = { next, _ in if next == .confirm { confirm.fulfill() } }
        prompt.fulfill()
        return controller
      },
      authorizePIN: checkedRecoveryCredential, prepareStore: {},
      commitAuthorized: { authorization, _, draft, _, current in
        XCTAssertEqual(authorization, Data(repeating: 7, count: 32))
        XCTAssertEqual(withUnsafeBytes(of: draft) { Data($0) }, expectedToken)
        entered.fulfill()
        XCTAssertEqual(release.wait(timeout: .now() + 3), .success)
        XCTAssertFalse(current())
        throw IOSVaultFailure.cancelled
      },
      cleanupLock: { locks += 1 },
      abortDraft: { draft in
        XCTAssertEqual(withUnsafeBytes(of: draft) { Data($0) }, expectedToken)
        aborts += 1; return 0
      })
    beginCheckedRecovery(committer, token: token) { result in
      if case .failure(.cancelled) = result { terminal.fulfill() }
      else { XCTFail("Expected cancellation") }
    }
    wait(for: [prompt], timeout: 1)
    enter([1, 2, 3, 4, 5, 6], in: controller)
    wait(for: [confirm], timeout: 1)
    enter([1, 2, 3, 4, 5, 6], in: controller)
    wait(for: [entered], timeout: 2)
    committer.cancelRecovery { result in
      if case .failure(let failure) = result { XCTFail("Unexpected cleanup failure: \(failure)") }
      cleanup.fulfill()
    }
    release.signal()
    wait(for: [terminal, cleanup], timeout: 3)
    XCTAssertEqual(aborts, 1)
    XCTAssertEqual(locks, 1)
    owner.close()
    XCTAssertNoThrow(try gate.reserveOwner().close())
  }

  func testRecoverySafePrecommitStorageFailureRetriesSameExactDraftOwner() throws {
    try assertRecoverySafePrecommitStorageFailureRetriesSameExactDraftOwner(
      fault: .written(1))
    try assertRecoverySafePrecommitStorageFailureRetriesSameExactDraftOwner(
      fault: .written(4))
  }

  func testRecoveryCounterPostRenameAndDocumentTempFailureRemainRetryable() throws {
    try assertRecoverySafePrecommitStorageFailureRetriesSameExactDraftOwner(
      fault: .replaced(1))
    try assertRecoverySafePrecommitStorageFailureRetriesSameExactDraftOwner(
      fault: .written(3))
  }

  func testRecoveryDocumentPostRenameFailureRemainsStorageAndBlocksGate() throws {
    try assertRecoverySafePrecommitStorageFailureRetriesSameExactDraftOwner(
      fault: .replaced(4), expectStorage: true)
  }

  private enum RecoveryWriteFault: CustomStringConvertible {
    case written(Int)
    case replaced(Int)

    var description: String {
      switch self {
      case .written(let occurrence): return "written-\(occurrence)"
      case .replaced(let occurrence): return "replaced-\(occurrence)"
      }
    }
  }

  private func assertRecoverySafePrecommitStorageFailureRetriesSameExactDraftOwner(
    fault: RecoveryWriteFault,
    expectStorage: Bool = false
  ) throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-recovery-precommit-retry-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let walletFiles = files(directory)
    let store = IOSMultiWalletStore(files: walletFiles,
      roots: IOSWalletRootStore(keychain: MultiWalletRoot64Keychain()))
    try store.prepareEmptyStore()
    var indices = Data(repeating: 0, count: 48)
    indices[47] = 102
    let draft = indices.withUnsafeBytes { vault_custody_restore($0.baseAddress, $0.count) }
    XCTAssertEqual(draft.status, 0)
    let exactDraft = withUnsafeBytes(of: draft.lease) { Data($0) }
    let gate = IOSVaultStorageGate()
    let owner = try gate.reserveOwner()
    let use = try owner.acquireUse()
    defer { use.close(); owner.close() }
    var writes = 0, replacements = 0, aborts = 0
    var failedPrecommit = false, consumed = false, retired = false
    var seenDrafts: [Data] = []
    func retireDraft() {
      XCTAssertFalse(retired, "Retire only the exact unpublished draft once")
      guard !retired else { return }
      retired = true; aborts += 1
      XCTAssertEqual(vault_custody_abort(draft.lease), 0)
    }
    defer { if !consumed && !retired { retireDraft() } }
    walletFiles.testStage = { stage in
      switch stage {
      case .written: writes += 1
      case .replaced: replacements += 1
      default: break
      }
      let shouldFail: Bool
      switch fault {
      case .written(let occurrence):
        shouldFail = writes == occurrence && { if case .written = stage { return true }; return false }()
      case .replaced(let occurrence):
        shouldFail = replacements == occurrence && { if case .replaced = stage { return true }; return false }()
      }
      if shouldFail && !failedPrecommit {
        failedPrecommit = true
        throw IOSVaultFailure.storage
      }
    }
    func addCheckedDraft() throws -> IOSWalletAttemptResult {
      seenDrafts.append(withUnsafeBytes(of: draft.lease) { Data($0) })
      let credential = pin([1, 2, 3, 4, 5, 6])
      defer { credential.erase() }
      // Each retry obtains a fresh real Rust authorization. The removed
      // post-word credential UI is not used to manufacture retry authority.
      let checked = try store.authorizeDraftPIN(credential,
        interactiveSetup: false, current: { use.isCurrent })
      guard checked.outcome == .ok else {
        XCTFail("Expected an acknowledged credential check")
        throw IOSVaultFailure.storage
      }
      let proof = IOSVaultAnswers.restoredDraft()
      defer { proof.erase() }
      return try store.commitAuthorizedDraft(authorization: checked.continuation,
        draftToken: draft.lease, answers: proof, metadata: proof.additionMetadata,
        current: { use.isCurrent })
    }
    do {
      _ = try addCheckedDraft()
      XCTFail("The injected storage stage must fail")
    } catch {
      XCTAssertTrue(failedPrecommit)
      XCTAssertEqual(seenDrafts, [exactDraft])
      if expectStorage {
        XCTAssertEqual(error as? IOSVaultFailure, .storage)
        owner.block()
        retireDraft()
        try store.lock()
        XCTAssertEqual(aborts, 1)
        use.close(); owner.close()
        XCTAssertThrowsError(try gate.reserveOwner()) {
          XCTAssertEqual($0 as? IOSVaultFailure, .storage)
        }
        return
      }
      guard case IOSWalletDraftAdditionError.retryablePrecommitStorage = error else {
        XCTFail("Only authenticated no-document-write proof permits a retry")
        throw error
      }
    }
    XCTAssertEqual(aborts, 0)
    // Prove the original native lease actually remains live; a counter alone
    // would not detect an accidental abort or replacement inside storage.
    let retained = IOSDirectRecoveryNative().words(draft.lease)
    XCTAssertEqual(retained.status, 0)
    XCTAssertEqual(retained.response.len, 48)
    vault_mobile_free(retained.response)
    let added = try addCheckedDraft()
    assertOK(added)
    consumed = added.outcome == .ok
    XCTAssertEqual(seenDrafts, [exactDraft, exactDraft])
    XCTAssertEqual(aborts, 0)
    XCTAssertTrue(try walletFiles.startupHint())
    XCTAssertEqual(try store.selectedBinding().count, 32)
    try store.lock()
    use.close(); owner.close()
    XCTAssertNoThrow(try gate.reserveOwner().close())
  }

  func testCheckedRecoveryPrecommitFailureEndsUnavailableWithoutCredentialRetry() throws {
    let gate = IOSVaultStorageGate()
    let owner = try gate.reserveOwner()
    defer { owner.close() }
    let prompt = expectation(description: "Set PIN")
    let confirm = expectation(description: "Confirm PIN")
    let terminal = expectation(description: "unavailable after proven precommit failure")
    var controller: IOSWalletPINViewController!
    var presentations = 0, commits = 0, aborts = 0, locks = 0
    let committer = IOSMultiWalletRecoveryCommitter(
      storageOwner: owner, worker: DispatchQueue(label: "recovery-current-precommit"),
      presentPIN: { purpose, feedback, _, completion in
        presentations += 1
        controller = IOSWalletPINViewController(purpose: purpose, feedback: feedback, completion: completion)
        controller.testPhaseChanged = { next, _ in if next == .confirm { confirm.fulfill() } }
        prompt.fulfill(); return controller
      },
      authorizePIN: checkedRecoveryCredential, prepareStore: {},
      commitAuthorized: { authorization, _, _, _, current in
        XCTAssertTrue(current())
        XCTAssertEqual(authorization, Data(repeating: 7, count: 32))
        commits += 1
        throw IOSWalletDraftAdditionError.retryablePrecommitStorage
      }, cleanupLock: { locks += 1 }, abortDraft: { _ in aborts += 1; return 0 })
    beginCheckedRecovery(committer) { result in
      if case .failure(.unavailable) = result { terminal.fulfill() }
      else { XCTFail("Current setup must settle unavailable rather than reopen credentials") }
    }
    wait(for: [prompt], timeout: 1)
    enter([1, 2, 3, 4, 5, 6], in: controller)
    wait(for: [confirm], timeout: 1)
    enter([1, 2, 3, 4, 5, 6], in: controller)
    wait(for: [terminal], timeout: 3)
    XCTAssertEqual(presentations, 1)
    XCTAssertEqual(commits, 1)
    XCTAssertEqual(aborts, 1)
    XCTAssertEqual(locks, 1)
    XCTAssertNil(controller.viewIfLoaded?.window)
    owner.close()
    XCTAssertNoThrow(try gate.reserveOwner().close())
  }

  func testPresentationTempFailureRemainsRetryableAndDoesNotBlockStorageGate() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-presentation-retry-\(UUID().uuidString)",
                              isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let walletFiles = files(directory)
    let keychain = MultiWalletRoot64Keychain()
    let store = IOSMultiWalletStore(
      files: walletFiles, roots: IOSWalletRootStore(keychain: keychain))
    try store.prepareEmptyStore()

    var indices = Data(repeating: 0, count: 48)
    indices[47] = 102
    let draft = indices.withUnsafeBytes { vault_custody_restore($0.baseAddress, $0.count) }
    XCTAssertEqual(draft.status, 0)
    assertOK(try store.addDraft(
      pin: pin([1, 2, 3, 4, 5, 6]), draftToken: draft.lease,
      answers: .restoredDraft(), metadata: try walletAdditionMetadata(origin: 2),
      current: { true }))
    let originalPresentation = try store.selectedPresentation()
    let originalBinding = try store.selectedBinding()

    let admission = IOSRustAdmission()
    let gate = IOSVaultStorageGate()
    let coordinator = IOSVaultCoordinator(admission: admission, storageGate: gate)
    XCTAssertFalse(gate.hasCleanupFault)
    let bridge = NativeBridge(
      testVault: coordinator, admission: admission, testMultiWallet: store)
    var writes = 0
    walletFiles.testStage = { stage in
      guard case .written = stage else { return }
      writes += 1
      if writes == 2 { throw IOSVaultFailure.storage }
    }
    let failed = expectation(description: "temp-only presentation failure returned")
    onMain {
      bridge.testUpdateSelectedWalletPresentation(
        name: "Public retry fixture", avatar: 4
      ) { result in
        if case .failure(.unavailable) = result {} else {
          XCTFail("Expected retryable unavailable result, got \(result)")
        }
        failed.fulfill()
      }
    }
    wait(for: [failed], timeout: 4)

    XCTAssertEqual(try store.selectedPresentation(), originalPresentation)
    XCTAssertTrue(try store.selectedBinding().withBytes { actual in
      originalBinding.withBytes { $0.elementsEqual(actual) }
    })
    XCTAssertFalse(gate.hasCleanupFault)
    XCTAssertNoThrow(try gate.reserveOwner().close())

    walletFiles.testStage = nil
    let retried = expectation(description: "presentation retry committed")
    var savedPresentation: IOSWalletPresentation?
    onMain {
      bridge.testUpdateSelectedWalletPresentation(
        name: "Public retry fixture", avatar: 4
      ) { result in
        do {
          let presentation = try result.get()
          savedPresentation = presentation
          XCTAssertEqual(presentation.name, "Public retry fixture")
          XCTAssertEqual(presentation.avatar, 4)
        } catch {
          XCTFail("Expected presentation retry to succeed: \(error)")
        }
        retried.fulfill()
      }
    }
    wait(for: [retried], timeout: 4)
    XCTAssertNotEqual(savedPresentation?.session, originalPresentation.session)
    XCTAssertThrowsError(try store.updateSelectedPresentation(
      name: "Stale editor must fail", avatar: 4,
      expectedSession: originalPresentation.session,
      current: { true }
    )) { XCTAssertEqual($0 as? IOSVaultFailure, .cancelled) }
    XCTAssertEqual(try store.selectedPresentation(), savedPresentation)
    XCTAssertFalse(gate.hasCleanupFault)
    XCTAssertNoThrow(try gate.reserveOwner().close())
  }

  func testUncertainPresentationCommitLocksSelectedPlaintextBeforeReturningStorage() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-presentation-uncertain-\(UUID().uuidString)",
                              isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let walletFiles = files(directory)
    let store = IOSMultiWalletStore(
      files: walletFiles,
      roots: IOSWalletRootStore(keychain: MultiWalletRoot64Keychain()))
    try store.prepareEmptyStore()
    var indices = Data(repeating: 0, count: 48)
    indices[47] = 102
    let draft = indices.withUnsafeBytes { vault_custody_restore($0.baseAddress, $0.count) }
    assertOK(try store.addDraft(
      pin: pin([1, 2, 3, 4, 5, 6]), draftToken: draft.lease,
      answers: .restoredDraft(), metadata: try walletAdditionMetadata(origin: 2),
      current: { true }))
    let session = try store.selectionSession()
    var replacements = 0
    walletFiles.testStage = { stage in
      guard case .replaced = stage else { return }
      replacements += 1
      if replacements == 2 { throw IOSVaultFailure.storage }
    }

    XCTAssertThrowsError(try store.updateSelectedPresentation(
      name: "Uncertain replacement", avatar: 2, expectedSession: session,
      current: { true }
    )) { XCTAssertEqual($0 as? IOSVaultFailure, .storage) }
    walletFiles.testStage = nil
    XCTAssertEqual(replacements, 2)
    XCTAssertThrowsError(try store.selectedPresentation()) {
      XCTAssertEqual($0 as? IOSVaultFailure, .cancelled)
    }
    XCTAssertThrowsError(try store.selectionSession()) {
      XCTAssertEqual($0 as? IOSVaultFailure, .cancelled)
    }
  }

  func testNonRecoveryCommitTempFailuresMapToUnavailableAfterExactCleanup() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-non-recovery-retry-\(UUID().uuidString)",
                              isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let walletFiles = files(directory)
    let store = IOSMultiWalletStore(
      files: walletFiles,
      roots: IOSWalletRootStore(keychain: MultiWalletRoot64Keychain()))
    try store.prepareEmptyStore()

    var indices = Data(repeating: 0, count: 48)
    indices[47] = 102
    let draft = indices.withUnsafeBytes { vault_custody_restore($0.baseAddress, $0.count) }
    XCTAssertEqual(draft.status, 0)
    let walletPIN = pin([1, 2, 3, 4, 5, 6])
    assertOK(try store.addDraft(
      pin: walletPIN, draftToken: draft.lease, answers: .restoredDraft(),
      metadata: try walletAdditionMetadata(origin: 2),
      current: { true }))
    let originalBinding = try store.selectedBinding()

    try store.lock()
    let originalDocument = try walletFiles.snapshot().document
    var writes = 0
    walletFiles.testStage = { stage in
      guard case .written = stage else { return }
      writes += 1
      // Reservation and pre-biometric checkpoints precede the commit counter.
      // Fail that commit's temp write to exercise its no-document-write proof.
      if writes == 3 { throw IOSVaultFailure.storage }
    }
    XCTAssertThrowsError(try store.perform(
      kind: .unlock, pin: walletPIN, current: { true })) {
        XCTAssertEqual($0 as? IOSVaultFailure, .unavailable)
      }
    XCTAssertEqual(writes, 3)
    XCTAssertEqual(try walletFiles.snapshot().document, originalDocument)
    walletFiles.testStage = nil
    assertOK(try store.perform(
      kind: .unlock, pin: walletPIN, current: { true }))
    XCTAssertTrue(try store.selectedBinding().withBytes { actual in
      originalBinding.withBytes { $0.elementsEqual(actual) }
    })
    try store.lock()

    let additionDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-finish-addition-retry-\(UUID().uuidString)",
                              isDirectory: true)
    defer { try? FileManager.default.removeItem(at: additionDirectory) }
    let additionFiles = files(additionDirectory)
    let additionStore = IOSMultiWalletStore(
      files: additionFiles,
      roots: IOSWalletRootStore(keychain: MultiWalletRoot64Keychain()))
    try additionStore.prepareEmptyStore()
    let additionPIN = pin([6, 5, 4, 3, 2, 1])
    let additionDraft = try publicRestoredDraft()
    writes = 0
    additionFiles.testStage = { stage in
      guard case .written = stage else { return }
      writes += 1
      // addDraft owns reservation and PIN authorization too. The fourth temp
      // write is command 14's document publication, matching the second
      // post-authorization write targeted by the former command-9 fixture.
      if writes == 4 { throw IOSVaultFailure.storage }
    }
    XCTAssertThrowsError(try additionStore.addDraft(
      pin: additionPIN, draftToken: additionDraft.token, answers: additionDraft.answers,
      metadata: walletAdditionMetadata(origin: 2), current: { true }
    )) {
      XCTAssertEqual($0 as? IOSWalletDraftAdditionError, .retryablePrecommitStorage)
    }
    XCTAssertEqual(writes, 4)
    XCTAssertFalse(try additionFiles.startupHint())
    additionFiles.testStage = nil
    assertOK(try additionStore.addDraft(
      pin: additionPIN, draftToken: additionDraft.token, answers: additionDraft.answers,
      metadata: walletAdditionMetadata(origin: 2), current: { true }
    ))
    XCTAssertTrue(try additionFiles.startupHint())
  }

  private func signingPolicyTestIdentity() throws -> IOSWalletCredentialIdentity {
    var bytes = Data([IOSWalletCredentialMethod.pin.rawValue])
    bytes.append(contentsOf: (0..<16).map(UInt8.init))
    return try bytes.withUnsafeBytes {
      try IOSWalletCredentialIdentity($0.bindMemory(to: UInt8.self))
    }
  }

  func testBiometricMarkerRequiresCurrentVersionExactLengthAndClosedPolicy() throws {
    let domain = Data([0x11, 0x22, 0x33])
    for policy in IOSSigningAuthorizationPolicy.allCases {
      let record = IOSVaultBiometrics.BindingRecord(domainState: domain, signingPolicy: policy)
      let encoded = try record.encoded()
      XCTAssertEqual(encoded, Data([0x56, 0x56, 0x42, 0x4d, 1, policy.rawValue, 0, 0, 0, 3, 0x11, 0x22, 0x33]))
      XCTAssertEqual(try IOSVaultBiometrics.BindingRecord.decode(encoded), record)
    }
    var unknownPolicy = try IOSVaultBiometrics.BindingRecord(
      domainState: domain, signingPolicy: .credential).encoded()
    unknownPolicy[5] = 2
    var unknownVersion = unknownPolicy
    unknownVersion[4] = 2
    unknownVersion[5] = 0
    var wrongLength = unknownPolicy
    wrongLength[5] = 0
    wrongLength[9] = 4
    let valid = try IOSVaultBiometrics.BindingRecord(domainState: domain, signingPolicy: .credential).encoded()
    var wrongMagic = valid
    wrongMagic[0] ^= 1
    for malformed in [Data(), domain, wrongMagic, Data(valid.prefix(10)), Data(valid.dropLast()),
                      valid + Data([0]), unknownPolicy, unknownVersion, wrongLength] {
      XCTAssertThrowsError(try IOSVaultBiometrics.BindingRecord.decode(malformed)) {
        XCTAssertEqual($0 as? IOSVaultFailure, .storage)
      }
    }
    XCTAssertThrowsError(try IOSVaultBiometrics.BindingRecord(
      domainState: Data(), signingPolicy: .credential).encoded())
  }

  func testSigningPolicyDefaultsOnlyOnVerifiedMarkerAbsence() throws {
    let identity = try signingPolicyTestIdentity()
    var updates = 0
    let absent = IOSVaultBiometrics(
      copyItem: { _, _ in errSecItemNotFound },
      updateItem: { _, _ in updates += 1; return errSecSuccess })
    XCTAssertEqual(try absent.signingPolicy(identity), .credential)
    XCTAssertNoThrow(try absent.setSigningPolicy(.credential, identity: identity, current: { true }))
    XCTAssertThrowsError(try absent.setSigningPolicy(.credentialThenBiometrics, identity: identity, current: { true })) {
      XCTAssertEqual($0 as? IOSVaultFailure, .unavailable)
    }
    XCTAssertEqual(updates, 0)
    for bytes in [Data(), Data(repeating: 0xA5, count: 32), Data([0x56, 0x56, 0x42, 0x4d, 1, 99, 0, 0, 0, 1, 1])] {
      let corrupt = IOSVaultBiometrics(copyItem: { _, result in
        result?.pointee = bytes as CFData
        return errSecSuccess
      })
      XCTAssertThrowsError(try corrupt.signingPolicy(identity)) {
        XCTAssertEqual($0 as? IOSVaultFailure, .storage)
      }
    }
    let unreadable = IOSVaultBiometrics(copyItem: { _, _ in errSecInteractionNotAllowed })
    XCTAssertThrowsError(try unreadable.signingPolicy(identity)) {
      XCTAssertEqual($0 as? IOSVaultFailure, .storage)
    }
  }

  func testSigningPolicyUpdatePreservesBindingAndRequiresExactReadback() throws {
    let identity = try signingPolicyTestIdentity()
    let original = IOSVaultBiometrics.BindingRecord(domainState: Data([4, 5, 6]), signingPolicy: .credential)
    var stored = try original.encoded()
    var updates = 0
    var acknowledgeWithoutWriting = false
    let biometrics = IOSVaultBiometrics(
      copyItem: { query, result in
        let values = query as! [String: Any]
        XCTAssertEqual(values[kSecAttrAccount as String] as? String, "000102030405060708090a0b0c0d0e0f")
        XCTAssertTrue((values[kSecUseAuthenticationContext as String] as? LAContext)?.interactionNotAllowed == true)
        result?.pointee = stored as CFData
        return errSecSuccess
      },
      updateItem: { query, attributes in
        let values = query as! [String: Any]
        XCTAssertEqual(values[kSecAttrService as String] as? String, "com.keplr.vizor.vault.biometric.marker.v1")
        let changed = attributes as! [String: Any]
        XCTAssertEqual(Set(changed.keys), [kSecValueData as String])
        updates += 1
        if !acknowledgeWithoutWriting { stored = changed[kSecValueData as String] as! Data }
        return errSecSuccess
      })
    try biometrics.setSigningPolicy(.credentialThenBiometrics, identity: identity, current: { true })
    let changed = try IOSVaultBiometrics.BindingRecord.decode(stored)
    XCTAssertEqual(changed.domainState, original.domainState)
    XCTAssertEqual(changed.signingPolicy, .credentialThenBiometrics)
    XCTAssertEqual(updates, 1)
    acknowledgeWithoutWriting = true
    XCTAssertThrowsError(try biometrics.setSigningPolicy(.credential, identity: identity, current: { true })) {
      XCTAssertEqual($0 as? IOSVaultFailure, .storage)
    }
    XCTAssertEqual(try biometrics.signingPolicy(identity), .credentialThenBiometrics)
  }

  func testSigningPolicyUpdateFencesStaleReadAndDetectsPostwriteCancellation() throws {
    let identity = try signingPolicyTestIdentity()
    var stored = try IOSVaultBiometrics.BindingRecord(domainState: Data([7]), signingPolicy: .credential).encoded()
    var current = false
    var updates = 0
    var cancelDuringRead = false
    let biometrics = IOSVaultBiometrics(
      copyItem: { _, result in
        result?.pointee = stored as CFData
        if cancelDuringRead { current = false }
        return errSecSuccess
      },
      updateItem: { _, attributes in
        updates += 1
        stored = (attributes as! [String: Any])[kSecValueData as String] as! Data
        current = false
        return errSecSuccess
      })
    XCTAssertThrowsError(try biometrics.setSigningPolicy(.credentialThenBiometrics, identity: identity, current: { current })) {
      XCTAssertEqual($0 as? IOSVaultFailure, .cancelled)
    }
    current = true; cancelDuringRead = true
    XCTAssertThrowsError(try biometrics.setSigningPolicy(.credentialThenBiometrics, identity: identity, current: { current })) {
      XCTAssertEqual($0 as? IOSVaultFailure, .cancelled)
    }
    XCTAssertEqual(updates, 0)
    current = true; cancelDuringRead = false
    XCTAssertThrowsError(try biometrics.setSigningPolicy(.credentialThenBiometrics, identity: identity, current: { current })) {
      XCTAssertEqual($0 as? IOSVaultFailure, .cancelled)
    }
    XCTAssertEqual(updates, 1)
    XCTAssertEqual(try IOSVaultBiometrics.BindingRecord.decode(stored).signingPolicy, .credentialThenBiometrics,
      "A cancelled acknowledgement must not invent rollback of a completed Keychain update")
  }

  func testBiometricRetirementRequiresVerifiedMarkerAbsence() throws {
    let identity = try signingPolicyTestIdentity()
    let record = try IOSVaultBiometrics.BindingRecord(
      domainState: Data([8]), signingPolicy: .credentialThenBiometrics).encoded()
    var stillPresent = true
    var deletes = 0
    let biometrics = IOSVaultBiometrics(
      copyItem: { _, result in
        guard stillPresent else { return errSecItemNotFound }
        result?.pointee = record as CFData
        return errSecSuccess
      },
      deleteItem: { _ in deletes += 1; return errSecSuccess })
    XCTAssertThrowsError(try biometrics.retire(identity)) {
      XCTAssertEqual($0 as? IOSVaultFailure, .storage)
    }
    XCTAssertEqual(try biometrics.signingPolicy(identity), .credentialThenBiometrics)
    stillPresent = false
    try biometrics.retire(identity)
    XCTAssertEqual(try biometrics.signingPolicy(identity), .credential)
    XCTAssertEqual(deletes, 4)
  }

  func testBiometricRetirementFailsClosedAndRetriesAfterPartialKeychainDeletion() throws {
    var identityBytes = Data([IOSWalletCredentialMethod.password.rawValue])
    identityBytes.append(contentsOf: (0..<16).map(UInt8.init))
    let identity = try identityBytes.withUnsafeBytes {
      try IOSWalletCredentialIdentity($0.bindMemory(to: UInt8.self))
    }
    var statuses: [OSStatus] = [
      errSecSuccess, errSecNotAvailable,
      errSecItemNotFound, errSecSuccess,
    ]
    var deletedServices: [String] = []
    var deletedAccounts: [String] = []
    let biometrics = IOSVaultBiometrics(
      copyItem: { _, _ in errSecItemNotFound },
      deleteItem: { query in
        let values = query as! [String: Any]
        deletedServices.append(values[kSecAttrService as String] as! String)
        deletedAccounts.append(values[kSecAttrAccount as String] as! String)
        return statuses.removeFirst()
      })

    XCTAssertThrowsError(try biometrics.retire(identity)) {
      XCTAssertEqual($0 as? IOSVaultFailure, .storage)
    }
    XCTAssertEqual(deletedServices, [
      "com.keplr.vizor.vault.biometric.v1",
      "com.keplr.vizor.vault.biometric.marker.v1",
    ])

    XCTAssertNoThrow(try biometrics.retire(identity))
    XCTAssertEqual(deletedServices, [
      "com.keplr.vizor.vault.biometric.v1",
      "com.keplr.vizor.vault.biometric.marker.v1",
      "com.keplr.vizor.vault.biometric.v1",
      "com.keplr.vizor.vault.biometric.marker.v1",
    ])
    XCTAssertEqual(Set(deletedAccounts), ["000102030405060708090a0b0c0d0e0f"])
    XCTAssertTrue(statuses.isEmpty)
  }

  func testBiometricEnrollmentMarkerWriteFailureRequiresProtectedItemCleanup() throws {
    var identityBytes = Data([IOSWalletCredentialMethod.pin.rawValue])
    identityBytes.append(contentsOf: (16..<32).map(UInt8.init))
    let identity = try identityBytes.withUnsafeBytes {
      try IOSWalletCredentialIdentity($0.bindMemory(to: UInt8.self))
    }
    var addStatuses: [OSStatus] = [errSecSuccess, errSecNotAvailable]
    var deleteStatuses: [OSStatus] = [
      errSecItemNotFound, errSecItemNotFound, errSecNotAvailable,
    ]
    var deletedServices: [String] = []
    let biometrics = IOSVaultBiometrics(
      addItem: { _ in addStatuses.removeFirst() },
      deleteItem: { query in
        let values = query as! [String: Any]
        deletedServices.append(values[kSecAttrService as String] as! String)
        return deleteStatuses.removeFirst()
      })

    XCTAssertThrowsError(try biometrics.storeEnrollment(
      identity, domainState: Data(repeating: 0xA5, count: 32))) {
        XCTAssertEqual($0 as? IOSVaultFailure, .storage)
      }
    XCTAssertEqual(deletedServices, [
      "com.keplr.vizor.vault.biometric.v1",
      "com.keplr.vizor.vault.biometric.marker.v1",
      "com.keplr.vizor.vault.biometric.v1",
    ], "Rollback must stop before deleting the marker when the protected item remains")
    XCTAssertTrue(addStatuses.isEmpty)
    XCTAssertTrue(deleteStatuses.isEmpty)
  }

  func testSetupBindCancellationWithFailedRetirementPropagatesStorage() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-bind-cleanup-\(UUID().uuidString)",
                              isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    var bound: [IOSWalletCredentialIdentity] = []
    var retired: [IOSWalletCredentialIdentity] = []
    let store = IOSMultiWalletStore(
      files: files(directory),
      roots: IOSWalletRootStore(keychain: MultiWalletRoot64Keychain()),
      bindBiometricEnrollment: { _, identity, _ in
        bound.append(identity)
        throw IOSVaultFailure.cancelled
      },
      retireBiometricEnrollment: { identity in
        retired.append(identity)
        throw IOSVaultFailure.storage
      })
    try store.prepareEmptyStore()
    let passcode = pin([1, 2, 3, 4, 5, 6])
    let checked = try store.authorizeDraftPIN(
      passcode, interactiveSetup: true, current: { true })
    assertOK(checked)
    let draft = try publicRestoredDraft()

    XCTAssertThrowsError(try store.commitAuthorizedDraft(
      authorization: checked.continuation, draftToken: draft.token, answers: draft.answers,
      metadata: try walletAdditionMetadata(origin: 2),
      biometricEnrollment: IOSVaultBiometrics.PendingEnrollment(domainState: Data([1])),
      current: { true })) {
        XCTAssertEqual($0 as? IOSVaultFailure, .storage)
      }
    XCTAssertEqual(bound.count, 1)
    XCTAssertEqual(retired, bound)
  }

  func testSetupBindsBiometricBeforeStartingDocumentPublication() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-bind-before-document-\(UUID().uuidString)",
                              isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let walletFiles = files(directory)
    var events: [String] = []
    var retired: [IOSWalletCredentialIdentity] = []
    let store = IOSMultiWalletStore(
      files: walletFiles,
      roots: IOSWalletRootStore(keychain: MultiWalletRoot64Keychain()),
      bindBiometricEnrollment: { _, _, current in
        XCTAssertTrue(current())
        events.append("bind")
      },
      retireBiometricEnrollment: { retired.append($0) })
    try store.prepareEmptyStore()
    let checked = try store.authorizeDraftPIN(
      pin([1, 2, 3, 4, 5, 6]), interactiveSetup: true, current: { true })
    assertOK(checked)
    let draft = try publicRestoredDraft()
    walletFiles.testStage = { stage in
      if case .written = stage, !events.contains("write") { events.append("write") }
    }

    assertOK(try store.commitAuthorizedDraft(
      authorization: checked.continuation, draftToken: draft.token, answers: draft.answers,
      metadata: try walletAdditionMetadata(origin: 2),
      biometricEnrollment: IOSVaultBiometrics.PendingEnrollment(domainState: Data([3])),
      current: { true }))

    XCTAssertEqual(events, ["bind", "write"])
    XCTAssertTrue(retired.isEmpty)
    XCTAssertTrue(try walletFiles.startupHint())
  }

  func testSetupPrecommitFailureRetiresBoundBiometricAfterNoWriteProof() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-bind-precommit-failure-\(UUID().uuidString)",
                              isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let walletFiles = files(directory)
    var bound: [IOSWalletCredentialIdentity] = []
    var retired: [IOSWalletCredentialIdentity] = []
    let store = IOSMultiWalletStore(
      files: walletFiles,
      roots: IOSWalletRootStore(keychain: MultiWalletRoot64Keychain()),
      bindBiometricEnrollment: { _, identity, _ in bound.append(identity) },
      retireBiometricEnrollment: { retired.append($0) })
    try store.prepareEmptyStore()
    let checked = try store.authorizeDraftPIN(
      pin([1, 2, 3, 4, 5, 6]), interactiveSetup: true, current: { true })
    assertOK(checked)
    let draft = try publicRestoredDraft()
    walletFiles.testStage = { stage in
      if case .written = stage { throw IOSVaultFailure.storage }
    }

    XCTAssertThrowsError(try store.commitAuthorizedDraft(
      authorization: checked.continuation, draftToken: draft.token, answers: draft.answers,
      metadata: try walletAdditionMetadata(origin: 2),
      biometricEnrollment: IOSVaultBiometrics.PendingEnrollment(domainState: Data([4])),
      current: { true })) {
        XCTAssertEqual($0 as? IOSWalletDraftAdditionError, .retryablePrecommitStorage)
      }
    XCTAssertEqual(bound.count, 1)
    XCTAssertEqual(retired, bound)
    XCTAssertFalse(try walletFiles.startupHint())
  }

  func testSetupAmbiguousDocumentCommitPreservesBoundBiometric() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-bind-ambiguous-commit-\(UUID().uuidString)",
                              isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let walletFiles = files(directory)
    var bound: [IOSWalletCredentialIdentity] = []
    var retired: [IOSWalletCredentialIdentity] = []
    let store = IOSMultiWalletStore(
      files: walletFiles,
      roots: IOSWalletRootStore(keychain: MultiWalletRoot64Keychain()),
      bindBiometricEnrollment: { _, identity, _ in bound.append(identity) },
      retireBiometricEnrollment: { retired.append($0) })
    try store.prepareEmptyStore()
    let checked = try store.authorizeDraftPIN(
      pin([1, 2, 3, 4, 5, 6]), interactiveSetup: true, current: { true })
    assertOK(checked)
    let draft = try publicRestoredDraft()
    let original = try walletFiles.snapshot().document
    var replacements = 0
    walletFiles.testStage = { stage in
      guard case .replaced = stage else { return }
      replacements += 1
      if replacements == 2 { throw IOSVaultFailure.storage }
    }

    XCTAssertThrowsError(try store.commitAuthorizedDraft(
      authorization: checked.continuation, draftToken: draft.token, answers: draft.answers,
      metadata: try walletAdditionMetadata(origin: 2),
      biometricEnrollment: IOSVaultBiometrics.PendingEnrollment(domainState: Data([5])),
      current: { true })) {
        XCTAssertEqual($0 as? IOSVaultFailure, .storage)
      }
    XCTAssertEqual(replacements, 2)
    XCTAssertEqual(bound.count, 1)
    XCTAssertTrue(retired.isEmpty)
    XCTAssertNotEqual(try walletFiles.snapshot().document, original)
  }

  func testSetupFailedACKPreservesBoundBiometricForPublishedDocument() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-ack-cleanup-\(UUID().uuidString)",
                              isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    var operationCurrent = true
    var bound: [IOSWalletCredentialIdentity] = []
    var retired: [IOSWalletCredentialIdentity] = []
    let store = IOSMultiWalletStore(
      files: files(directory),
      roots: IOSWalletRootStore(keychain: MultiWalletRoot64Keychain()),
      bindBiometricEnrollment: { _, identity, _ in
        bound.append(identity)
      },
      retireBiometricEnrollment: { retired.append($0) })
    try store.prepareEmptyStore()
    let passcode = pin([6, 5, 4, 3, 2, 1])
    let checked = try store.authorizeDraftPIN(
      passcode, interactiveSetup: true, current: { true })
    assertOK(checked)
    let draft = try publicRestoredDraft()
    store.testAfterSetupDocumentCommit = { operationCurrent = false }

    XCTAssertThrowsError(try store.commitAuthorizedDraft(
      authorization: checked.continuation, draftToken: draft.token, answers: draft.answers,
      metadata: try walletAdditionMetadata(origin: 2),
      biometricEnrollment: IOSVaultBiometrics.PendingEnrollment(domainState: Data([2])),
      current: { operationCurrent })) {
        XCTAssertEqual($0 as? IOSVaultFailure, .storage)
      }
    XCTAssertEqual(bound.count, 1)
    XCTAssertTrue(retired.isEmpty)
    XCTAssertTrue(try store.files.startupHint())
    XCTAssertThrowsError(try store.selectedCredentialIdentity()) {
      // The failed cleanup already surfaced as storage above. The store then
      // remains locked, so a direct identity read has no selected credential.
      XCTAssertEqual($0 as? IOSVaultFailure, .cancelled)
    }
  }

  func testSelectedDeletionPropagatesExactBiometricRetirementFailureBeforeACK() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-retire-failure-\(UUID().uuidString)",
                              isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let walletFiles = files(directory)
    var authenticatedIdentities: [IOSWalletCredentialIdentity] = []
    var retiredIdentities: [IOSWalletCredentialIdentity] = []
    let store = IOSMultiWalletStore(
      files: walletFiles,
      roots: IOSWalletRootStore(keychain: MultiWalletRoot64Keychain()),
      authenticateBiometricEnrollment: { identity, current in
        XCTAssertTrue(current())
        authenticatedIdentities.append(identity)
        return false
      },
      retireBiometricEnrollment: { identity in
        retiredIdentities.append(identity)
        throw NSError(domain: "BiometricRetirementFailure", code: Int(errSecNotAvailable))
      })
    try store.prepareEmptyStore()
    let walletPIN = pin([1, 2, 3, 4, 5, 6])
    assertOK(try addPublicWallet(to: store, pin: walletPIN, origin: 2))
    let authenticatedIdentity = try store.selectedCredentialIdentity()

    XCTAssertThrowsError(try store.perform(
      kind: .delete, pin: walletPIN, current: { true })) {
        XCTAssertEqual($0 as? IOSVaultFailure, .storage)
      }
    XCTAssertEqual(authenticatedIdentities, [authenticatedIdentity])
    XCTAssertEqual(retiredIdentities, [authenticatedIdentity])
    XCTAssertFalse(try walletFiles.startupHint(),
      "The committed last-wallet deletion stays durable when cleanup fails before ACK")
    XCTAssertThrowsError(try store.selectedCredentialIdentity()) {
      XCTAssertEqual($0 as? IOSVaultFailure, .cancelled)
    }
  }

  func testSelectedDeletionExpiryDuringBiometricsCannotCommitTheDocument() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-biometric-expiry-delete-\(UUID().uuidString)",
                              isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let walletFiles = files(directory)
    var now: TimeInterval = 10
    var biometricCurrentValues: [Bool] = []
    let store = IOSMultiWalletStore(
      files: walletFiles,
      roots: IOSWalletRootStore(keychain: MultiWalletRoot64Keychain()),
      monotonicNow: { now },
      authenticateBiometricEnrollment: { _, current in
        biometricCurrentValues.append(current())
        now = 131
        biometricCurrentValues.append(current())
        return false
      })
    try store.prepareEmptyStore()
    let walletPIN = pin([1, 2, 3, 4, 5, 6])
    assertOK(try addPublicWallet(to: store, pin: walletPIN, origin: 2))
    let selected = try store.selectedCredentialIdentity()
    let before = try walletFiles.snapshot()

    XCTAssertThrowsError(try store.perform(
      kind: .delete, pin: walletPIN, current: { true })) {
        XCTAssertEqual($0 as? IOSVaultFailure, .cancelled)
      }

    XCTAssertEqual(biometricCurrentValues, [true, false])
    XCTAssertEqual(try walletFiles.snapshot().document, before.document)
    XCTAssertEqual(try store.selectedCredentialIdentity(), selected)
  }

  func testSelectedReauthorizationExpiryDuringBiometricsCannotPublishGrant() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-biometric-expiry-reauthorize-\(UUID().uuidString)",
                              isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let walletFiles = files(directory)
    var now: TimeInterval = 20
    var biometricCurrentValues: [Bool] = []
    let store = IOSMultiWalletStore(
      files: walletFiles,
      roots: IOSWalletRootStore(keychain: MultiWalletRoot64Keychain()),
      monotonicNow: { now },
      authenticateBiometricEnrollment: { _, current in
        biometricCurrentValues.append(current())
        now = 141
        biometricCurrentValues.append(current())
        return false
      })
    try store.prepareEmptyStore()
    let walletPIN = pin([6, 5, 4, 3, 2, 1])
    assertOK(try addPublicWallet(to: store, pin: walletPIN, origin: 2))
    let before = try walletFiles.snapshot()

    XCTAssertThrowsError(try store.reauthorizeSelected(
      pin: walletPIN, intent: phraseReauthorizationIntent(),
      selectedSession: try store.selectionSession(),
      policy: .credential, deadline: 140, current: { true })) {
        XCTAssertEqual($0 as? IOSVaultFailure, .cancelled)
      }

    XCTAssertEqual(biometricCurrentValues, [true, false])
    XCTAssertEqual(try walletFiles.snapshot().document, before.document)
  }

  func testActualCABIAndIOSWalletFilesPreserveOtherWalletAfterSelectedDeletion() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }

    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-actual-cabi-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = MultiWalletRoot64Keychain()
    let walletFiles = files(directory)
    let store = IOSMultiWalletStore(
      files: walletFiles,
      roots: IOSWalletRootStore(keychain: keychain))

    try store.prepareEmptyStore()
    let originalRoot = try XCTUnwrap(keychain.root)
    XCTAssertEqual(originalRoot.count, IOSWalletRootQueries.recordBytes)
    XCTAssertEqual(try store.state(), .both)

    let firstPIN = pin([1, 2, 3, 4, 5, 6])
    let secondPIN = pin([6, 5, 4, 3, 2, 1])
    let changedFirstPIN = pin([2, 4, 6, 8, 0, 2])

    func addWallet(using pin: IOSWalletPIN) throws {
      assertOK(try addPublicWallet(to: store, pin: pin, origin: 2))
    }

    try addWallet(using: firstPIN)
    try store.beginAdditionTransfer(current: { true })
    try store.claimAdditionRecovery()
    try addWallet(using: secondPIN)
    try store.lock()

    let openedFirst = try store.perform(
      kind: .unlock, pin: firstPIN, current: { true })
    assertOK(openedFirst)

    let oldAuthorization = try store.perform(
      kind: .oldPasscode, pin: firstPIN, current: { true })
    assertOK(oldAuthorization)
    XCTAssertEqual(oldAuthorization.continuation.count, 32)
    let changed = try store.perform(
      kind: .newPasscode,
      pin: changedFirstPIN,
      continuation: oldAuthorization.continuation,
      current: { true })
    assertOK(changed)

    let beforeWrongDeletion = try walletFiles.snapshot().document
    let wrongOtherWalletPIN = try store.perform(
      kind: .delete, pin: secondPIN, current: { true })
    XCTAssertEqual(wrongOtherWalletPIN.outcome, .mismatch)
    XCTAssertEqual(try walletFiles.snapshot().document, beforeWrongDeletion)

    let removedSelected = try store.perform(
      kind: .delete, pin: changedFirstPIN, current: { true })
    assertOK(removedSelected)
    XCTAssertEqual(keychain.root, originalRoot)
    XCTAssertEqual(try store.state(), .both)
    XCTAssertEqual(try walletFiles.snapshot().document?.count, IOSWalletFiles.documentBytes)
    XCTAssertTrue(try walletFiles.startupHint())

    let openedRemaining = try store.perform(
      kind: .unlock, pin: secondPIN, current: { true })
    assertOK(openedRemaining)
    XCTAssertEqual(keychain.root, originalRoot)
    try store.beginAdditionTransfer(current: { true })
    try store.claimAdditionRecovery()
    XCTAssertThrowsError(try store.selectedPresentation(),
      "Transferred setup authority must clear the selected Root64 wallet")

    var recoveryIndices = Data(repeating: 0, count: 48)
    recoveryIndices[47] = 102
    let recoveryDraft = recoveryIndices.withUnsafeBytes {
      vault_custody_restore($0.baseAddress, $0.count)
    }
    XCTAssertEqual(recoveryDraft.status, 0)
    let addedAfterEntry = try store.addDraft(
      pin: pin([3, 1, 4, 1, 5, 9]), draftToken: recoveryDraft.lease,
      answers: IOSVaultAnswers.restoredDraft(),
      metadata: walletAdditionMetadata(origin: 2),
      current: { true })
    assertOK(addedAfterEntry)
    XCTAssertTrue(try walletFiles.startupHint(),
      "Transferred setup authority must allow the actual draft addition")
  }

  func testActualDraftAdditionUsesFreshRootReadsAndRetriesAfterKeychainUnavailability() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-draft-add-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = MultiWalletRoot64Keychain()
    let store = IOSMultiWalletStore(
      files: files(directory), roots: IOSWalletRootStore(keychain: keychain))
    try store.prepareEmptyStore()
    var indices = Data(repeating: 0, count: 48)
    indices[47] = 102
    let draft = indices.withUnsafeBytes { vault_custody_restore($0.baseAddress, $0.count) }
    XCTAssertEqual(draft.status, 0)
    let answers = IOSVaultAnswers.restoredDraft()
    let passcode = pin([1, 2, 3, 4, 5, 6])
    keychain.protectedCopyFailure = errSecNotAvailable

    XCTAssertThrowsError(try store.addDraft(
      pin: passcode, draftToken: draft.lease, answers: answers,
      metadata: try walletAdditionMetadata(origin: 2), current: { true })) { error in
        XCTAssertEqual(error as? IOSVaultFailure, .unavailable)
      }
    XCTAssertEqual(keychain.protectedCopyCount, 1)
    keychain.protectedCopyFailure = nil

    let checked = try store.authorizeDraftPIN(passcode, interactiveSetup: true, current: { true })
    assertOK(checked)
    XCTAssertEqual(keychain.protectedCopyCount, 2,
      "The checked PIN must finish its single root read before words")
    let added = try store.commitAuthorizedDraft(
      authorization: checked.continuation, draftToken: draft.lease, answers: answers,
      metadata: try walletAdditionMetadata(origin: 2), current: { true })
    assertOK(added)
    XCTAssertEqual(keychain.protectedCopyCount, 3,
      "The separate stage must read the protected root fresh exactly once")
    XCTAssertTrue(try store.files.startupHint())
    let presentation = try store.selectedPresentation()
    let words = presentation.name.split(separator: " ", omittingEmptySubsequences: false)
    XCTAssertEqual(words.count, 2)
    XCTAssertTrue(Set([
      "Windborne", "Steadfast", "Dutiful", "Valiant", "Clever", "Radiant", "Resolute",
      "Gentle", "Stalwart", "Vigilant", "Dawnlit", "Moonlit", "Trailwise", "Silver",
      "Emerald", "Amber", "Ivory", "Mistbound", "Loyal", "Kindred",
    ]).contains(String(words.first ?? "")))
    XCTAssertTrue(Set([
      "Protector", "Wardbearer", "Defender", "Banneret", "Wayfinder", "Pathfinder",
      "Steward", "Herald", "Falconer", "Castellan", "Observer", "Envoy", "Voyager",
      "Scholar", "Artificer", "Caretaker", "Captain", "Smith", "Trailguard", "Pioneer",
    ]).contains(String(words.last ?? "")))
    XCTAssertTrue((1...15).contains(presentation.avatar))
    XCTAssertEqual(try store.selectedPresentation(), presentation,
      "The generated persona must be part of the committed wallet presentation")
  }

  func testReleasePendingUsesExactOldDocumentProofForVerifiedNoWrite() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-release-proof-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = MultiWalletRoot64Keychain()
    let store = IOSMultiWalletStore(
      files: files(directory), roots: IOSWalletRootStore(keychain: keychain))
    try store.prepareEmptyStore()
    var indices = Data(repeating: 0, count: 48)
    indices[47] = 102
    let draft = indices.withUnsafeBytes { vault_custody_restore($0.baseAddress, $0.count) }
    assertOK(try store.addDraft(
      pin: pin([1, 2, 3, 4, 5, 6]), draftToken: draft.lease,
      answers: .restoredDraft(), metadata: try walletAdditionMetadata(origin: 2),
      current: { true }))
    let original = try XCTUnwrap(store.files.snapshot().document)

    func stagedName(_ name: String) throws -> IOSWalletReply {
      let snapshot = try store.files.snapshot()
      let root = try XCTUnwrap(keychain.root)
      let session = try store.selectionSession()
      let nameBytes = Array(name.utf8)
      return try root.withUnsafeBytes { rootBytes in
        try nameBytes.withUnsafeBufferPointer { nameBuffer in
          try IOSWalletNative.call(
            12, root: rootBytes.bindMemory(to: UInt8.self),
            document: try XCTUnwrap(snapshot.document),
            counter: try XCTUnwrap(snapshot.counter), material: nameBuffer,
            token: session.bytes, kind: Data([2]))
        }
      }
    }

    let safelyCancelled = try stagedName("Public proof fixture")
    defer { safelyCancelled.close() }
    XCTAssertEqual(safelyCancelled.outcome, IOSWalletOutcome.pending.rawValue)
    XCTAssertNoThrow(try store.releasePending(
      safelyCancelled.token, expectedUnchangedDocument: original))
    XCTAssertNoThrow(try store.selectedPresentation(),
      "An exact unchanged-document proof must avoid locking the old selection")
  }

  func testPendingOrCancelledNetworkReadNeverBecomesCustodyCorruption() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-network-read-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = IOSMultiWalletStore(
      files: files(directory), roots: IOSWalletRootStore(keychain: MultiWalletRoot64Keychain()))
    try store.prepareEmptyStore()
    var indices = Data(repeating: 0, count: 48)
    indices[47] = 102
    let draft = indices.withUnsafeBytes { vault_custody_restore($0.baseAddress, $0.count) }
    assertOK(try store.addDraft(
      pin: pin([1, 2, 3, 4, 5, 6]), draftToken: draft.lease,
      answers: .restoredDraft(), metadata: try walletAdditionMetadata(origin: 2),
      current: { true }))
    let binding = try store.selectedBinding()
    XCTAssertEqual(binding.withBytes {
      vault_network_bind_current($0.baseAddress, $0.count)
    }, 0)
    let target: UInt32 = vault_network_state().network == 1 ? 2 : 1
    let pending = binding.withBytes {
      vault_network_switch_begin(target, $0.baseAddress, $0.count)
    }
    XCTAssertEqual(pending.status, 0)
    let token = withUnsafeBytes(of: pending.token) { Data($0) }
    var bodies = 0
    XCTAssertThrowsError(try store.withSelectedPayload(current: { true }) { _ in
      bodies += 1
    }) { XCTAssertEqual($0 as? IOSVaultFailure, .cancelled) }
    XCTAssertNoThrow(try store.withSelectedPayload(
      current: { true }, readIntent: token) { _ in bodies += 1 })
    XCTAssertEqual(vault_network_switch_cancel(pending.token), 0)
    XCTAssertThrowsError(try store.withSelectedPayload(
      current: { true }, readIntent: token) { _ in bodies += 1
    }) { XCTAssertEqual($0 as? IOSVaultFailure, .cancelled) }
    XCTAssertThrowsError(try store.withSelectedPayload(current: { true }) { _ in
      bodies += 1
    }) { XCTAssertEqual($0 as? IOSVaultFailure, .cancelled) }
    XCTAssertEqual(bodies, 1)
    XCTAssertTrue(try store.selectedBinding().withBytes { actual in
      binding.withBytes { $0.elementsEqual(actual) }
    }, "A definitely-unwritten stale read must leave the selected vault usable")
  }

  #if VAULT_NATIVE_POLISH_CAPTURE
  func testPINUnlockAfterWithoutMultiVaultDisclosure() throws {
    for profile in [
      NativePolishCapture.Profile(name: "375-light", width: 375, height: 812, style: .light, category: .large),
      NativePolishCapture.Profile(name: "320-135-light", width: 320, height: 740, style: .light, category: .extraExtraExtraLarge),
    ] {
      var controller: IOSWalletPINViewController!
      onMain {
        controller = IOSWalletPINViewController(purpose: .unlock, allowsMethodSelection: true) { _ in }
        if #available(iOS 17.0, *) { controller.traitOverrides.preferredContentSizeCategory = profile.category }
        self.enter([], in: controller)
      }
      NativePolishCapture.awaitEntryEndpoint(controller: controller, test: self)
      try NativePolishCapture.main {
        NativePolishCapture.apply(profile, to: controller)
        XCTAssertNil(controller.testFeedbackLabel.text)
        let dots = controller.testIndicators.convert(controller.testIndicators.bounds, to: controller.view)
        let keypad = controller.testKeypadArea.convert(controller.testKeypadArea.bounds, to: controller.view)
        XCTAssertLessThanOrEqual(dots.maxY, keypad.minY)
        try NativePolishCapture.record("pin-unlock", profile: profile, controller: controller, test: self)
        controller.finishPresentation()
      }
    }
  }

  func testNativeCredentialAfterGalleryAt375Points() throws {
    let profile = NativePolishCapture.Profile(
      name: "375-light", width: 375, height: 812, style: .light, category: .large)
    let scene = try NativePolishCapture.main {
      try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive })
    }
    let states: [(String, IOSWalletPINPurpose, IOSWalletCredentialMethod, Bool, IOSWalletPINFeedback)] = [
      ("pin-set", .set, .pin, false, .none),
      ("pin-confirm", .confirm, .pin, false, .none),
      ("pin-unlock", .unlock, .pin, false, .none),
      ("pin-current", .current, .pin, false, .none),
      ("pin-delete", .delete, .pin, false, .none),
      ("pin-delay", .unlock, .pin, false, .delayed(milliseconds: 60_000)),
      ("password-set", .set, .password, true, .none),
      ("password-confirm", .confirm, .password, false, .none),
      ("password-unlock", .unlock, .password, false, .none),
      ("password-current", .current, .password, false, .none),
      ("password-authorize", .authorize, .password, false, .none),
      ("password-delete", .delete, .password, false, .none),
      ("password-mismatch", .unlock, .password, false, .mismatch),
    ]
    for (name, purpose, method, setup, feedback) in states {
      let shown = expectation(description: "\(name) shown")
      var window: UIWindow!, previous: UIWindow?, controller: IOSWalletPINViewController!
      try NativePolishCapture.main {
        previous = scene.windows.first { $0.isKeyWindow }
        window = UIWindow(windowScene: scene); window.overrideUserInterfaceStyle = .light
        let presenter = UIViewController(); window.rootViewController = presenter; window.makeKeyAndVisible()
        controller = IOSWalletPINViewController(purpose: purpose,
          walletName: purpose == .delete ? "Public fixture vault" : nil, feedback: feedback,
          showsSetupProgress: setup || purpose == .set || purpose == .confirm,
          credentialMethod: method
        ) { result in try? result.get().erase() }
        if #available(iOS 17.0, *) { controller.traitOverrides.preferredContentSizeCategory = .large }
        presenter.present(controller, animated: false) { shown.fulfill() }
      }
      wait(for: [shown], timeout: 8)
      NativePolishCapture.awaitEntryEndpoint(controller: controller, test: self)
      if name.hasPrefix("password-") {
        XCTAssertTrue(NativePolishCapture.keyboardVisible(controller, true),
          "Password captures wait for the software keyboard layout")
      }
      try NativePolishCapture.main {
        let views = self.descendants(controller.view)
        controller.view.layoutIfNeeded()
        let scroll = try XCTUnwrap(controller.testPhaseContent.first as? UIScrollView)
        if name == "password-set" {
          let requirement = try XCTUnwrap(views.compactMap { $0 as? UILabel }.first {
            $0.text == IOSNativeCopy.passwordRequirements })
          let field = try XCTUnwrap(views.compactMap { $0 as? UITextField }.first {
            $0.accessibilityIdentifier == "native.wallet.password.input" })
          XCTAssertFalse(requirement.isHidden)
          XCTAssertLessThanOrEqual(requirement.convert(requirement.bounds, to: controller.view).maxY,
            field.convert(field.bounds, to: controller.view).minY)
          XCTAssertLessThanOrEqual(requirement.convert(requirement.bounds, to: controller.view).maxY,
            scroll.convert(scroll.bounds, to: controller.view).maxY - 32)
        }
        if name == "pin-delay" {
          let explanation = try XCTUnwrap(views.compactMap { $0 as? UILabel }.first {
            $0.text == IOSNativeCopy.walletPINWaitNote })
          XCTAssertLessThanOrEqual(explanation.convert(explanation.bounds, to: controller.view).maxY,
            scroll.convert(scroll.bounds, to: controller.view).maxY - 32)
          XCTAssertGreaterThan(explanation.bounds.height, 0)
        }
        if name == "password-mismatch" {
          let feedback = try XCTUnwrap(views.compactMap { $0 as? UILabel }.first {
            $0.accessibilityIdentifier == "native.wallet.password.feedback" })
          XCTAssertEqual(feedback.text, "That password didn’t open a vault.")
          XCTAssertGreaterThan(feedback.bounds.height, 0)
          XCTAssertLessThanOrEqual(feedback.convert(feedback.bounds, to: controller.view).maxY,
            scroll.convert(scroll.bounds, to: controller.view).maxY - 32)
        }
        if name.hasPrefix("password-") {
          let action = try XCTUnwrap(views.compactMap { $0 as? UIButton }.first {
            $0.accessibilityIdentifier == "native.wallet.password.continue" })
          let keyboard = controller.view.keyboardLayoutGuide.layoutFrame
          let gap: CGFloat = keyboard.height > controller.view.safeAreaInsets.bottom + 1
            ? 16 : max(16 - controller.view.safeAreaInsets.bottom, 0)
          XCTAssertLessThanOrEqual(action.convert(action.bounds, to: controller.view).maxY,
            keyboard.minY - gap + 0.5)
        }
        try NativePolishCapture.record("credential-\(name)", profile: profile,
          controller: controller, test: self)
        controller.finishPresentation()
      }
      onMain { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
    }
  }

  private func awaitCaptureRecorder(
    run: String?, stamp: (String) -> Void
  ) throws {
    guard let run else { return }
    let directory = FileManager.default.urls(
      for: .documentDirectory, in: .userDomainMask).first!
      .appendingPathComponent("native-pin-motion", isDirectory: true)
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true)
    let ready = directory.appendingPathComponent("\(run).start-ready")
    let go = directory.appendingPathComponent("\(run).start-go")
    XCTAssertFalse(FileManager.default.fileExists(atPath: ready.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: go.path))
    try Data(run.utf8).write(to: ready, options: .atomic)
    stamp("capture-start-ready")
    let deadline = Date().addingTimeInterval(30)
    while !FileManager.default.fileExists(atPath: go.path), Date() < deadline {
      _ = RunLoop.main.run(
        mode: .default, before: min(deadline, Date().addingTimeInterval(0.02)))
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: go.path),
      "Host compositor recorder must acknowledge start before the first entry")
    try? FileManager.default.removeItem(at: ready)
    try? FileManager.default.removeItem(at: go)
    stamp("capture-start-go")
  }

  func testCaptureOnlyNativePINMotionTimeline() throws {
    try IOSRecoveryStyle.registerFonts()
    guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
      .first(where: { $0.activationState == .foregroundActive }) else {
      throw XCTSkip("An active UIWindowScene is required for native PIN motion evidence")
    }
    let reduced = UIAccessibility.isReduceMotionEnabled
    let profile = ProcessInfo.processInfo.environment["VAULT_PIN_MOTION_PROFILE"]
      ?? (reduced ? "reduced-dark" : "normal-light")
    let allowedProfiles = ["normal-light", "normal-dark", "reduced-light", "reduced-dark"]
    guard allowedProfiles.contains(profile), profile.hasPrefix(reduced ? "reduced-" : "normal-") else {
      XCTFail("Capture profile must match the simulator Reduce Motion setting")
      return
    }
    let style: UIUserInterfaceStyle = profile.hasSuffix("-dark") ? .dark : .light
    let stamp: (String, IOSWalletPINViewController?) -> Void = { event, controller in
      let identity = controller.map { String(describing: ObjectIdentifier($0)) } ?? "none"
      print(String(format: "VAULT_PIN_MOTION_EVENT|%@|%@|%.6f|%@",
        profile, event, ProcessInfo.processInfo.systemUptime, identity))
      fflush(stdout)
    }
    let pause: (TimeInterval) -> Void = { duration in
      RunLoop.main.run(until: Date().addingTimeInterval(duration))
    }

    let previous = scene.windows.first(where: { $0.isKeyWindow })
    let window = UIWindow(windowScene: scene)
    window.overrideUserInterfaceStyle = style
    let presenter = UIViewController()
    presenter.overrideUserInterfaceStyle = style
    presenter.view.backgroundColor = IOSRecoveryStyle.ground
    let fixture = IOSNativeTextLabel(size: 18, weight: "Medium", lineHeight: 24)
    fixture.text = "Public fixture home"
    fixture.textAlignment = .center
    fixture.textColor = IOSRecoveryStyle.heading
    fixture.translatesAutoresizingMaskIntoConstraints = false
    presenter.view.addSubview(fixture)
    NSLayoutConstraint.activate([
      fixture.centerXAnchor.constraint(equalTo: presenter.view.centerXAnchor),
      fixture.centerYAnchor.constraint(equalTo: presenter.view.centerYAnchor),
    ])
    window.rootViewController = presenter
    window.windowLevel = .normal + 2
    window.makeKeyAndVisible()
    defer {
      window.isHidden = true
      previous?.makeKeyAndVisible()
    }

    stamp("public-ground", nil)
    pause(0.45)
    try awaitCaptureRecorder(
      run: ProcessInfo.processInfo.environment["VAULT_PIN_MOTION_CAPTURE_RUN"],
      stamp: { stamp($0, nil) })
    func finishPause() { pause(reduced ? 0.18 : IOSNativeReturnMotion.duration + 0.24) }
    func captureSinglePIN(_ label: String, purpose: IOSWalletPINPurpose, walletName: String? = nil) {
      var controller: IOSWalletPINViewController!
      controller = IOSWalletPINViewController(
        purpose: purpose, walletName: walletName
      ) { _ in stamp("\(label)-callback", controller) }
      controller.overrideUserInterfaceStyle = style
      stamp("\(label)-entry-begin", controller)
      presenter.present(controller, animated: false) {
        stamp("\(label)-entry-presented-covered", controller)
      }
      pause(0.48)
      stamp("\(label)-entry-end", controller)
      stamp("\(label)-exit-begin", controller)
      controller.interrupt()
      finishPause()
      stamp("\(label)-exit-end", controller)
      XCTAssertNil(presenter.presentedViewController)
    }

    captureSinglePIN("unlock", purpose: .unlock)

    var submitted: IOSWalletPIN?
    var controller: IOSWalletPINViewController!
    controller = IOSWalletPINViewController(purpose: .set) { result in
      stamp("native-callback", controller)
      submitted = try? result.get()
      controller.replace(
        purpose: .confirm, feedback: .none,
        completion: { _ in }, reduceMotion: reduced)
    }
    controller.overrideUserInterfaceStyle = style
    controller.testPhaseChanged = { purpose, _ in
      stamp("phase-\(purpose)", controller)
    }
    stamp("set-confirm-entry-begin", controller)
    presenter.present(controller, animated: false) {
      stamp("set-confirm-entry-presented-covered", controller)
    }
    pause(0.48)
    stamp("set-confirm-entry-end", controller)

    stamp("submit-begin", controller)
    enter([1, 2, 3, 4, 5, 6], in: controller)
    pause(reduced ? 0.18 : 0.32)
    stamp("confirm-end", controller)
    submitted?.erase()
    submitted = nil

    stamp("retry-begin", controller)
    controller.replace(
      purpose: .set, feedback: .mismatch,
      completion: { result in
        if case .failure(.cancelled) = result {
          stamp("cancel-callback", controller)
        }
      }, reduceMotion: reduced)
    pause(reduced ? 0.18 : 0.32)
    stamp("retry-end", controller)

    stamp("cancel-begin", controller)
    controller.interrupt()
    finishPause()
    stamp("cancel-end", controller)
    XCTAssertNil(presenter.presentedViewController)

    // Signing and phrase authorization use the same production .authorize PIN
    // surface, but exercise distinct presentations so the compositor evidence
    // covers both owning flows rather than inferring one from a static image.
    captureSinglePIN("signing-pin", purpose: .authorize)
    captureSinglePIN("phrase-pin", purpose: .authorize)
    captureSinglePIN(
      "delete-pin", purpose: .delete, walletName: "Public fixture wallet")

    func captureRecovery(_ label: String, mode: IOSRecoverySession.Mode) {
      let native = RecoveryFaultNative()
      native.publicDisplay = true
      let controller = IOSRecoveryViewController(
        testMode: mode, native: native, committer: ManualRecoveryCommitter(),
        capture: { .safe }
      ) { _ in stamp("\(label)-callback", nil) }
      controller.overrideUserInterfaceStyle = style
      if mode == .create {
        controller.configurePublicBackup(from: presenter, accepted: {
          XCTFail("The motion fixture must not save a vault")
        }, transition: { [weak controller] phase, _ in
          guard let controller else { XCTFail("The native motion owner disappeared"); return }
          XCTAssertEqual(phase, .backupIntroduction)
          stamp("\(label)-public-introduction-detached", nil)
          XCTAssertTrue(controller.testPublicBackupDetached)
          guard controller.acknowledgeSetupChoiceFrame() else {
            XCTFail("The actual introduction cover must acknowledge before reveal"); return
          }
          do { try controller.continuePublicBackup(.revealWords) }
          catch { XCTFail("The actual public handoff refused reveal: \(error)"); return }
          presenter.present(controller, animated: false) {
            stamp("\(label)-native-words-reattached", nil)
          }
        })
      }
      stamp("\(label)-entry-begin", nil)
      presenter.present(controller, animated: false) {
        stamp("\(label)-entry-presented-covered", nil)
      }
      pause(0.55)
      stamp("\(label)-entry-end", nil)
      stamp("\(label)-exit-begin", nil)
      controller.close()
      finishPause()
      stamp("\(label)-exit-end", nil)
      XCTAssertNil(presenter.presentedViewController)
      controller.finishSetupFrameCover()
    }
    captureRecovery("create", mode: .create)
    captureRecovery("restore", mode: .restore)

    // Keep the public fixture window composited until the host recorder has
    // stopped. This prevents XCTest teardown or SpringBoard frames from being
    // appended to the raw evidence video.
    if let run = ProcessInfo.processInfo.environment["VAULT_PIN_MOTION_CAPTURE_RUN"] {
      let directory = FileManager.default.urls(
        for: .documentDirectory, in: .userDomainMask).first!
        .appendingPathComponent("native-pin-motion", isDirectory: true)
      try FileManager.default.createDirectory(
        at: directory, withIntermediateDirectories: true)
      let ready = directory.appendingPathComponent("\(run).ready")
      let stopped = directory.appendingPathComponent("\(run).stopped")
      try Data(run.utf8).write(to: ready, options: .atomic)
      stamp("capture-ready-for-stop", nil)
      let deadline = Date().addingTimeInterval(30)
      while !FileManager.default.fileExists(atPath: stopped.path), Date() < deadline {
        _ = RunLoop.main.run(
          mode: .default, before: min(deadline, Date().addingTimeInterval(0.02)))
      }
      XCTAssertTrue(FileManager.default.fileExists(atPath: stopped.path),
        "Host compositor recorder must acknowledge stop before XCTest teardown")
      try? FileManager.default.removeItem(at: ready)
      try? FileManager.default.removeItem(at: stopped)
    }
  }

  func testCaptureOnlyNativePINFlutterReturnSupplement() throws {
    try IOSRecoveryStyle.registerFonts()
    guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
      .first(where: { $0.activationState == .foregroundActive }),
      let window = scene.windows.first(where: { $0.isKeyWindow }),
      let root = window.rootViewController else {
      throw XCTSkip("The active test-host Flutter window is required")
    }
    func findFlutter(_ candidate: UIViewController) -> UIViewController? {
      if String(describing: type(of: candidate)).contains("FlutterViewController") {
        return candidate
      }
      for child in candidate.children {
        if let found = findFlutter(child) { return found }
      }
      return nil
    }
    guard let presenter = findFlutter(root) as? FlutterViewController,
          presenter.viewIfLoaded?.window === window,
          presenter.presentedViewController == nil else {
      throw XCTSkip("The key window is not displaying an available Flutter presenter")
    }
    let actualStyle = presenter.traitCollection.userInterfaceStyle
    guard actualStyle == .light || actualStyle == .dark else {
      throw XCTSkip("The actual Flutter root has no resolved light or dark appearance")
    }
    let appearanceName = actualStyle == .dark ? "dark" : "light"
    let profile = ProcessInfo.processInfo.environment["VAULT_PIN_MOTION_PROFILE"]
      ?? "actual-flutter-\(appearanceName)"
    let stamp: (String, IOSWalletPINViewController?) -> Void = { event, controller in
      let identity = controller.map { String(describing: ObjectIdentifier($0)) } ?? "none"
      print(String(format: "VAULT_PIN_MOTION_EVENT|%@|%@|%.6f|%@",
        profile, event, ProcessInfo.processInfo.systemUptime, identity))
      fflush(stdout)
    }
    let pause: (TimeInterval) -> Void = {
      RunLoop.main.run(until: Date().addingTimeInterval($0))
    }
    let firstFrameDeadline = Date().addingTimeInterval(5)
    while !presenter.isDisplayingFlutterUI, Date() < firstFrameDeadline {
      _ = RunLoop.main.run(
        mode: .default, before: min(firstFrameDeadline, Date().addingTimeInterval(0.02)))
    }
    guard presenter.isDisplayingFlutterUI else {
      XCTFail("The actual Flutter first frame must be displayed before capture starts")
      return
    }
    stamp("flutter-host-ready-class=\(String(describing: type(of: presenter)))"
      + ";first-frame-displayed=\(presenter.isDisplayingFlutterUI)"
      + ";resolved-appearance=\(appearanceName)", nil)
    pause(0.35)
    try awaitCaptureRecorder(
      run: ProcessInfo.processInfo.environment["VAULT_PIN_MOTION_CAPTURE_RUN"],
      stamp: { stamp($0, nil) })
    var controller: IOSWalletPINViewController!
    controller = IOSWalletPINViewController(purpose: .unlock) { _ in
      stamp("flutter-return-callback", controller)
    }
    controller.overrideUserInterfaceStyle = actualStyle
    stamp("flutter-return-entry-begin", controller)
    presenter.present(controller, animated: false) {
      XCTAssertEqual(controller.traitCollection.userInterfaceStyle, actualStyle)
      stamp("flutter-return-entry-presented-covered", controller)
    }
    pause(0.52)
    stamp("flutter-return-entry-end", controller)
    stamp("flutter-return-exit-begin", controller)
    controller.interrupt()
    pause(UIAccessibility.isReduceMotionEnabled ? 0.18 : IOSNativeReturnMotion.duration + 0.24)
    stamp("flutter-return-exit-end", controller)
    XCTAssertNil(presenter.presentedViewController)

    if let run = ProcessInfo.processInfo.environment["VAULT_PIN_MOTION_CAPTURE_RUN"] {
      let directory = FileManager.default.urls(
        for: .documentDirectory, in: .userDomainMask).first!
        .appendingPathComponent("native-pin-motion", isDirectory: true)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let ready = directory.appendingPathComponent("\(run).ready")
      let stopped = directory.appendingPathComponent("\(run).stopped")
      try Data(run.utf8).write(to: ready, options: .atomic)
      stamp("capture-ready-for-stop", nil)
      let deadline = Date().addingTimeInterval(30)
      while !FileManager.default.fileExists(atPath: stopped.path), Date() < deadline {
        _ = RunLoop.main.run(
          mode: .default, before: min(deadline, Date().addingTimeInterval(0.02)))
      }
      XCTAssertTrue(FileManager.default.fileExists(atPath: stopped.path))
      try? FileManager.default.removeItem(at: ready)
      try? FileManager.default.removeItem(at: stopped)
    }
  }

  func testCaptureOnlyNativePINPublicGallery() throws {
    struct Profile {
      let name: String
      let size: CGSize
      let style: UIUserInterfaceStyle
      let category: UIContentSizeCategory
    }
    struct State {
      let name: String
      let purpose: IOSWalletPINPurpose
      let walletName: String?
      let feedback: IOSWalletPINFeedback
      var digits: Int = 0
    }
    let remainingBoards = ProcessInfo.processInfo.environment["VAULT_CAPTURE_REMAINING_BOARDS"] == "1"
    let profiles = remainingBoards ? [
      Profile(name: "393-light", size: CGSize(width: 393, height: 852), style: .light, category: .large),
      Profile(name: "393-dark", size: CGSize(width: 393, height: 852), style: .dark, category: .large),
      Profile(name: "375-105-light", size: CGSize(width: 375, height: 812), style: .light, category: .extraLarge),
      Profile(name: "375-105-dark", size: CGSize(width: 375, height: 812), style: .dark, category: .extraLarge),
      Profile(name: "320-200-light", size: CGSize(width: 320, height: 740), style: .light, category: .accessibilityLarge),
      Profile(name: "320-200-dark", size: CGSize(width: 320, height: 740), style: .dark, category: .accessibilityLarge),
    ] : [
      Profile(name: "light", size: CGSize(width: 390, height: 844),
              style: .light, category: .large),
      Profile(name: "dark", size: CGSize(width: 390, height: 844),
              style: .dark, category: .large),
      Profile(name: "compact200", size: CGSize(width: 320, height: 568),
              style: .light, category: .accessibilityExtraExtraExtraLarge),
      Profile(name: "compact200-dark", size: CGSize(width: 320, height: 568),
              style: .dark, category: .accessibilityExtraExtraExtraLarge),
    ]
    var states = [
      State(name: "set", purpose: .set, walletName: nil, feedback: .none),
      State(name: "confirm", purpose: .confirm, walletName: nil, feedback: .none),
      State(name: "unlock", purpose: .unlock, walletName: nil, feedback: .none),
      State(name: "no-match", purpose: .unlock, walletName: nil, feedback: .mismatch),
      State(name: "wait", purpose: .unlock, walletName: nil,
            feedback: .delayed(milliseconds: 30_000)),
      State(name: "delete", purpose: .delete, walletName: "Public fixture wallet",
            feedback: .none),
    ]
    if remainingBoards {
      states += [
        State(name: "duplicate", purpose: .set, walletName: nil, feedback: .duplicate),
        State(name: "unlock-input-one", purpose: .unlock, walletName: nil, feedback: .none, digits: 1),
        State(name: "unlock-input-five", purpose: .unlock, walletName: nil, feedback: .none, digits: 5),
        State(name: "authorize-signing", purpose: .authorize, walletName: nil, feedback: .none),
        State(name: "authorize-phrase", purpose: .authorize, walletName: nil, feedback: .none),
        State(name: "authorize-submitting", purpose: .authorize, walletName: nil, feedback: .none, digits: 6),
      ]
    }
    guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
      .first(where: { $0.activationState == .foregroundActive }) else {
      throw XCTSkip("An active UIWindowScene is required for capture-only native PIN evidence")
    }
    let previous = scene.windows.first(where: { $0.isKeyWindow })
    var attachmentNames: [String] = []

    for profile in profiles {
      for state in states {
        let controller = IOSWalletPINViewController(
          purpose: state.purpose,
          walletName: state.walletName,
          feedback: state.feedback,
          showsSetupProgress: state.purpose == .set || state.purpose == .confirm,
          authorizationDetail: state.purpose != .authorize ? nil : state.name == "authorize-phrase"
            ? IOSNativeCopy.walletPINNamedPhraseDetail("Vault 1")
            : IOSNativeCopy.walletPINSignPaymentDetail(amount: "1.25 ZEC", address: "u1qz7f3…kc2m9p8"),
          completion: { result in try? result.get().erase() })
        controller.overrideUserInterfaceStyle = profile.style
        if #available(iOS 17.0, *) {
          controller.traitOverrides.preferredContentSizeCategory = profile.category
        }
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = profile.style
        let presenter = UIViewController()
        presenter.view.backgroundColor = IOSRecoveryStyle.ground
        window.rootViewController = presenter
        window.windowLevel = .normal + 1
        window.makeKeyAndVisible()
        presenter.present(controller, animated: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertNotNil(controller.viewIfLoaded?.window)
        let enteringViews = controller.view.subviews.filter {
          $0 is UIStackView || $0 is UIScrollView
        }
        let settled = {
          enteringViews.allSatisfy { view in
            let presentation = view.layer.presentation()
            return view.alpha >= 0.999 && view.transform == .identity
              && (presentation?.opacity ?? view.layer.opacity) >= 0.999
              && CATransform3DIsIdentity(presentation?.transform ?? view.layer.transform)
          }
        }
        let appearanceDeadline = Date().addingTimeInterval(2)
        while !settled(), Date() < appearanceDeadline {
          _ = RunLoop.main.run(mode: .default,
            before: min(appearanceDeadline, Date().addingTimeInterval(0.02)))
        }
        XCTAssertFalse(enteringViews.isEmpty)
        XCTAssertTrue(settled(), "Capture must wait for the native entry fade and rise to finish")
        controller.view.frame = CGRect(origin: .zero, size: profile.size)
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()

        if state.digits > 0 {
          let one = try XCTUnwrap(descendants(controller.view).compactMap { $0 as? UIButton }
            .first { $0.title(for: .normal) == "1" })
          for _ in 0..<state.digits {
            XCTAssertTrue(one.isEnabled)
            one.sendActions(for: .touchUpInside)
          }
          XCTAssertEqual(controller.testPresentedPINCount, state.digits)
          if state.digits == 6 { XCTAssertFalse(one.isEnabled) }
        }
        let scroll = try XCTUnwrap(controller.testPhaseContent.first as? UIScrollView)
        let bottom = max(0, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        let offsets = remainingBoards && bottom > 1 ? [CGFloat.zero, bottom] : [.zero]
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        for (page, offset) in offsets.enumerated() {
          scroll.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
          controller.view.layoutIfNeeded()
          let image = UIGraphicsImageRenderer(
            bounds: CGRect(origin: .zero, size: profile.size), format: format
          ).image { _ in
            controller.view.drawHierarchy(
              in: CGRect(origin: .zero, size: profile.size), afterScreenUpdates: true)
          }
          let suffix = remainingBoards ? "-s\(page + 1)" : ""
          let name = "multi-wallet-pin-\(state.name)-\(profile.name)\(suffix).png"
          let attachment = XCTAttachment(image: image)
          attachment.name = name
          attachment.lifetime = .keepAlways
          add(attachment)
          attachmentNames.append(name)
        }

        controller.interrupt()
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        window.isHidden = true
        window.rootViewController = nil
      }
    }
    previous?.makeKey()
    let manifest: [String: Any] = [
      "schema_version": 1,
      "test": "MultiWalletTests/testCaptureOnlyNativePINPublicGallery",
      "public_fixture_only": true,
      "entered_public_fixture_digits": remainingBoards,
      "unlock_setup_entry_present": false,
      "profiles": profiles.map(\.name),
      "states": states.map(\.name),
      "images": attachmentNames,
    ]
    let manifestAttachment = XCTAttachment(
      data: try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys]),
      uniformTypeIdentifier: "public.json")
    manifestAttachment.name = "multi-wallet-pin-gallery-manifest.json"
    manifestAttachment.lifetime = .keepAlways
    add(manifestAttachment)
  }
  #endif
}
