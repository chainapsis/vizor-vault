import XCTest
import LocalAuthentication
import Security
import UIKit
import Vision
import Flutter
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
  weak var returnedRoot: NSData?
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
      let bytes = protectedReadPrefixLength.map { Data(record.prefix($0)) } ?? record
      let returned = NSData(data: bytes)
      returnedRoot = returned
      metadata[kSecValueData as String] = returned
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
  func testDisplayProjectionDecodesOnlyCanonicalIdAndBoundedAvatar() throws {
    let valid = Array("3BBB E910".utf8) + [UInt8(15)] + Array("Calm Owl".utf8)
    let value = try valid.withUnsafeBufferPointer(IOSMultiWalletStore.decodeDisplayIdentity)
    XCTAssertEqual(value.shortId, "3BBB E910")
    XCTAssertEqual(value.avatar, 15)
    XCTAssertEqual(value.name, "Calm Owl")
    var malformed = [Array(valid.prefix(10)), Array(valid.prefix(10)) + [0xff], Array(valid.prefix(10)) + Array(repeating: 97, count: 129)]
    let invalidBytes: [(Int, UInt8)] = [(4, 0), (0, 103), (0, 98), (9, 0), (9, 16)]
    for (index, byte) in invalidBytes {
      var bytes = valid
      bytes[index] = byte
      malformed.append(bytes)
    }
    for bytes in malformed {
      XCTAssertThrowsError(try bytes.withUnsafeBufferPointer(IOSMultiWalletStore.decodeDisplayIdentity))
    }
  }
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
  private func files(
    _ directory: URL, actualFullSync: Bool = false, unprotected: String? = nil
  ) -> IOSWalletFiles {
    let files = IOSWalletFiles(directory: directory, testProtectionVerification: { location in
      if location.lastPathComponent == unprotected { throw IOSVaultFailure.corrupt }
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

  func testRootBorrowReleasesKeychainResultAndErasesNativeInputOnReturnAndThrow() throws {
    let keychain = MultiWalletRoot64Keychain()
    let roots = IOSWalletRootStore(keychain: keychain)
    let generated = try IOSWalletNative.call(0)
    defer { generated.close() }
    _ = try roots.add(generated)

    for cancel in [false, true] {
      var retainedInput: IOSWalletBytes?
      do {
        try roots.withFreshRoot { root in
          let source = try XCTUnwrap(keychain.returnedRoot)
          XCTAssertEqual(root.baseAddress, CFDataGetBytePtr(source))
          var fields = Array(repeating: UnsafeBufferPointer<UInt8>(start: nil, count: 0), count: 8)
          fields[0] = root
          try IOSWalletNative.withEncodedInput(fields) { input in
            retainedInput = input
            XCTAssertTrue(input.withBytes { $0[4..<68].elementsEqual(root) })
            if cancel { throw IOSVaultFailure.cancelled }
            return
          }
        }
        XCTAssertFalse(cancel)
      } catch IOSVaultFailure.cancelled {
        XCTAssertTrue(cancel)
      }
      XCTAssertNil(keychain.returnedRoot)
      let input = try XCTUnwrap(retainedInput)
      XCTAssertTrue(input.withBytes { $0.allSatisfy { $0 == 0 } })
    }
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

  private func submitPassword(_ value: String, in controller: IOSCredentialPrompt) {
    attachIfNeeded(controller)
    do {
      let peer = try CredentialProtocolTestClient.forPrompt(controller)
      let bytes = Array(value.utf8)
      XCTAssertEqual(peer.submit(bytes,
        confirmation: controller.testPurpose == .set ? bytes : nil), .accepted)
    } catch { XCTFail("Credential protocol peer could not attach") }
  }

  private func onMain<T>(_ body: () -> T) -> T {
    if Thread.isMainThread { return body() }
    return DispatchQueue.main.sync(execute: body)
  }

  private func attachIfNeeded(_ controller: IOSCredentialPrompt) {
    precondition(Thread.isMainThread)
    do {
      let peer = try CredentialProtocolTestClient.forPrompt(controller)
      let ready = expectation(for: NSPredicate { _, _ in peer.hasInputOffer }, evaluatedWith: nil)
      wait(for: [ready], timeout: 2)
    } catch { XCTFail("Credential protocol peer could not attach") }
  }

  private func enter(_ digits: [Int], in controller: IOSCredentialPrompt) {
    attachIfNeeded(controller)
    // Partial PIN is Dart-owned and never sent across the whole-submit channel.
    guard digits.count == 6 else { return }
    do {
      let peer = try CredentialProtocolTestClient.forPrompt(controller)
      let expected: CredentialProtocolTestClient.Submission
      if !peer.active { expected = .busy }
      else { expected = .accepted }
      XCTAssertEqual(peer.submit(digits.map { UInt8($0) + 0x30 }), expected)
    } catch { XCTFail("Credential protocol peer could not submit") }
  }

  @discardableResult
  private func requestCredentialBack(_ controller: IOSCredentialPrompt) -> CredentialProtocolTestClient.Submission {
    do {
      let peer = try CredentialProtocolTestClient.forPrompt(controller)
      return peer.action(.cancel)
    } catch { XCTFail("Credential protocol peer could not act"); return .unavailable }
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
    try IOSWalletAdditionMetadata(origin: origin, setupMonth: "2026-11").bytes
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
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission, testMultiWallet: store)
    let session = try store.selectionSession()
    let generation = vault_passphrase_context_status().generation
    let display = try store.selectedDisplayIdentity(session: session, generation: generation)
    XCTAssertNotNil(display.shortId.range(of: "^[0-9A-F]{4} [0-9A-F]{4}$", options: .regularExpression))
    XCTAssertTrue((1...15).contains(display.avatar))
    XCTAssertEqual(try store.selectedDisplayIdentity(session: session, generation: generation).shortId, display.shortId)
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
    XCTAssertThrowsError(try store.selectedDisplayIdentity(session: session, generation: generation))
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

  func testRetiredPurposeFiveRejectsBeforeAuthorizationOrRootRead() throws {
    let (store, _, directory) = try selectedReauthorizationStore(pins: [[1, 2, 3, 4, 5, 6]])
    defer { try? FileManager.default.removeItem(at: directory) }
    XCTAssertNil(IOSSelectedReauthorizationPurpose(rawValue: 5))
    let intent = Data([5]) + Data(repeating: 0x75, count: 32)
    XCTAssertThrowsError(try store.reauthorizeSelected(
      pin: pin([1, 2, 3, 4, 5, 6]), intent: intent,
      selectedSession: try store.selectionSession(), policy: .credential,
      deadline: IOSMonotonicClock.now() + 120, current: { true })) {
      XCTAssertEqual($0 as? IOSVaultFailure, .cancelled)
    }
    XCTAssertThrowsError(try store.withSelectedPayload(current: { true },
      authorizationIntent: intent, authorizationGrant: Data(repeating: 0x76, count: 32)) { _ in
        XCTFail("Retired purpose 5 cannot read a selected payload")
    }) { XCTAssertEqual($0 as? IOSVaultFailure, .invalidInput) }
    try store.lockUntilSettled()
  }

  func testQuantumStorageAccountGrantFollowsSigningPolicyAndIsBoundToPurposeSix() throws {
    try assertSeedReadGrantFollowsSigningPolicy(.pqAccountQr, byte: 0x76)
  }

  /// A Quantum-Safe read grant opens only its own purpose and operation once, under
  /// the signing policy rather than the phrase's biometric rule.
  private func assertSeedReadGrantFollowsSigningPolicy(
    _ purpose: IOSSelectedReauthorizationPurpose,
    byte: UInt8,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    var token = VaultNativeToken()
    withUnsafeMutableBytes(of: &token) { _ = $0.initializeMemory(as: UInt8.self, repeating: byte) }
    let intent = purpose.intent(token: token)
    XCTAssertEqual(intent, Data([purpose.rawValue]) + Data(repeating: byte, count: 32),
      file: file, line: line)
    var signing = intent
    signing[0] = IOSSelectedReauthorizationPurpose.ordinarySign.rawValue
    let otherSeedRead = Data([5]) + Data(repeating: byte, count: 32)
    for policy in IOSSigningAuthorizationPolicy.allCases {
      var biometricChecks = 0
      let (store, _, directory) = try selectedReauthorizationStore(
        pins: [[1, 2, 3, 4, 5, 6]], authenticate: { _, current in
          XCTAssertTrue(current())
          biometricChecks += 1
          return false
        }, policyReader: { _ in policy })
      defer { try? FileManager.default.removeItem(at: directory) }
      let authorized = try store.reauthorizeSelected(
        pin: pin([1, 2, 3, 4, 5, 6]), intent: intent,
        selectedSession: try store.selectionSession(), policy: policy,
        deadline: IOSMonotonicClock.now() + 120, current: { true })
      assertOK(authorized)
      XCTAssertEqual(authorized.continuation.count, 32, file: file, line: line)
      // The signing policy decides; the phrase-only biometric rule does not apply.
      XCTAssertEqual(biometricChecks, policy == .credentialThenBiometrics ? 1 : 0, file: file, line: line)
      var reads = 0
      XCTAssertThrowsError(try store.withSelectedPayload(
        current: { true }, authorizationIntent: signing,
        authorizationGrant: authorized.continuation
      ) { _ in reads += 1 }, "A purpose \(purpose.rawValue) grant must not open a signing read",
        file: file, line: line)
      XCTAssertThrowsError(try store.withSelectedPayload(
        current: { true }, authorizationIntent: otherSeedRead,
        authorizationGrant: authorized.continuation
      ) { _ in reads += 1 },
        "A purpose \(purpose.rawValue) grant must not open retired purpose 5",
        file: file, line: line)
      XCTAssertNoThrow(try store.withSelectedPayload(
        current: { true }, authorizationIntent: intent,
        authorizationGrant: authorized.continuation
      ) { payload in
        reads += 1
        XCTAssertEqual(payload.count, IOSVaultQueries.payloadBytes)
      }, file: file, line: line)
      XCTAssertThrowsError(try store.withSelectedPayload(
        current: { true }, authorizationIntent: intent,
        authorizationGrant: authorized.continuation
      ) { _ in reads += 1 }, file: file, line: line) {
        XCTAssertEqual($0 as? IOSVaultFailure, .cancelled, file: file, line: line)
      }
      XCTAssertEqual(reads, 1, file: file, line: line)
      try store.lockUntilSettled()
    }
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
      let authorized = try store.verifySelectedOperation(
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
    XCTAssertThrowsError(try store.verifySelectedOperation(
      pin: pin([1, 2, 3, 4, 5, 6]), lease: lease, selectedSession: session,
      policy: .credential, deadline: IOSMonotonicClock.now() + 120, current: { false })) {
      XCTAssertEqual($0 as? IOSVaultFailure, .cancelled)
    }
    XCTAssertEqual(try walletFiles.snapshot(), before)
    var observedCheckpoint = false
    XCTAssertThrowsError(try store.verifySelectedOperation(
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
    let cancelled = try store.verifySelectedOperation(
      pin: pin([1, 2, 3, 4, 5, 6]), lease: lease, selectedSession: session,
      policy: .credential, deadline: IOSMonotonicClock.now() + 120, current: { true })
    XCTAssertNotEqual(cancelled.outcome, .ok)
    XCTAssertTrue(cancelled.continuation.isEmpty)
  }

  func testPresentationWireRequires149BytesAndPreservesSessionByteOrder() throws {
    var bytes = Data(repeating: 0, count: 149)
    let name = Data("Account 0".utf8)
    bytes[0] = 0
    bytes[1] = UInt8(name.count)
    bytes.replaceSubrange(2..<(2 + name.count), with: name)
    bytes[130] = 4
    bytes[131] = 1
    bytes[132] = 2
    bytes[133] = 1
    bytes.replaceSubrange(134..<141, with: Data("2026-11".utf8))
    bytes.replaceSubrange(141..<149, with: Data([1, 2, 3, 4, 5, 6, 7, 8]))

    let presentation = try bytes.withUnsafeBytes {
      try IOSWalletPresentation($0.bindMemory(to: UInt8.self))
    }
    XCTAssertEqual(presentation.name, "Account 0")
    XCTAssertEqual(presentation.avatar, 4)
    XCTAssertEqual(presentation.month, "2026-11")
    XCTAssertEqual(presentation.session.wire, "0102030405060708")
    XCTAssertEqual(IOSWalletSelectionSession(wire: presentation.session.wire), presentation.session)
    XCTAssertNil(IOSWalletSelectionSession(wire: "010203040506070A"))

    XCTAssertThrowsError(try (bytes + Data(repeating: 0, count: 5)).withUnsafeBytes {
      try IOSWalletPresentation($0.bindMemory(to: UInt8.self))
    }) { XCTAssertEqual($0 as? IOSVaultFailure, .corrupt) }
  }

  func testPresentationRequiresKnownOriginAndCanonicalOrEmptyMonth() throws {
    func decode(origin: UInt8, setupMonth: String?, lastMonthByte: UInt8? = nil) throws {
      var bytes = Data(repeating: 0, count: 149)
      bytes[132] = origin
      if let setupMonth {
        bytes[133] = 1
        bytes.replaceSubrange(134..<141, with: Data(setupMonth.utf8))
      }
      if let lastMonthByte { bytes[140] = lastMonthByte }
      bytes.replaceSubrange(141..<149, with: Data([1, 2, 3, 4, 5, 6, 7, 8]))
      _ = try bytes.withUnsafeBytes {
        try IOSWalletPresentation($0.bindMemory(to: UInt8.self))
      }
    }
    for (origin, month) in [(UInt8(0), nil), (1, "2026-11"), (2, "2026-11"), (2, nil)] as [(UInt8, String?)] {
      XCTAssertNoThrow(try decode(origin: origin, setupMonth: month))
    }
    XCTAssertThrowsError(try decode(origin: 3, setupMonth: "2026-11"))
    XCTAssertThrowsError(try decode(origin: 2, setupMonth: "2026-13"))
    XCTAssertThrowsError(try decode(origin: 2, setupMonth: nil, lastMonthByte: 1))
  }

  func testAdditionMetadataUsesFixedEightByteContract() throws {
    for origin in [UInt8(1), 2] {
      let metadata = try IOSWalletAdditionMetadata(origin: origin, setupMonth: "2026-11")
      XCTAssertEqual(metadata.bytes, Data([origin]) + Data("2026-11".utf8))
      XCTAssertEqual(try IOSWalletAdditionMetadata(metadata.bytes), metadata)
      XCTAssertThrowsError(try IOSWalletAdditionMetadata(metadata.bytes + Data(repeating: 0, count: 5)))
    }
    XCTAssertThrowsError(try IOSWalletAdditionMetadata(origin: 0, setupMonth: "2026-11"))
    XCTAssertThrowsError(try IOSWalletAdditionMetadata(origin: 3, setupMonth: "2026-11"))
    XCTAssertThrowsError(try IOSWalletAdditionMetadata(origin: 2, setupMonth: "2026-13"))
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

  func testTransportCopySurvivesSourceErasureAndWipesOnRelease() {
    let source = IOSWalletBytes(count: 32)
    source.pointer[0] = 0x42
    source.pointer[31] = 0x24
    var copy: Data? = source.transportCopy()
    source.erase()
    XCTAssertEqual(copy?.count, 32)
    XCTAssertEqual(copy?.first, 0x42)
    XCTAssertEqual(copy?.last, 0x24)
    XCTAssertTrue(observedWipes { copy = nil }.contains(32))
  }

  func testIntentKeepsItsBytesUntilTheLastAliasAndThenErasesThem() {
    var token = VaultNativeToken()
    withUnsafeMutableBytes(of: &token) { $0[0] = 0x42; $0[31] = 0x24 }
    for purpose: IOSSelectedReauthorizationPurpose in [.phrase, .signingRoundFinish] {
      let wipes = observedWipes {
        autoreleasepool {
          var intent: Data? = purpose.intent(token: token)
          let alias = intent!
          intent = nil
          XCTAssertEqual(alias.count, 33)
          XCTAssertEqual(alias.first, purpose.rawValue)
          XCTAssertEqual(alias[1], 0x42)
          XCTAssertEqual(alias.last, 0x24)
        }
      }
      XCTAssertTrue(wipes.contains(33))
    }
  }

  func testNativeTokenAllocationErasesWhenItsLastDataAliasEnds() {
    let storage = IOSWalletBytes(count: 32)
    for index in 0..<storage.count { storage.pointer[index] = 0x42 }
    autoreleasepool {
      var first: Data? = storage.erasingData()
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
      var consumer: Data? = storage.erasingData()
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
    var presented: IOSCredentialPrompt?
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
    var presented: IOSCredentialPrompt?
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
    var controller: IOSCredentialPrompt?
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
    let peer = try CredentialProtocolTestClient.forPrompt(presented)
    let hasSetup = { peer.lastChallenge?["actions"] != nil || peer.lastChallenge?["vault"] != nil }
    XCTAssertFalse(hasSetup())
    enter([1, 2, 3, 4, 5, 6], in: presented)
    wait(for: [started], timeout: 1)
    XCTAssertFalse(hasSetup())
    flow.cancel()
    XCTAssertFalse(peer.prompt?.isCurrent == true)
    XCTAssertTrue(peer.owner.hasPrivateWork)
    allowReturn.signal()
    wait(for: [cancelled], timeout: 3)
  }

  func testPINAttemptCancellationReportsLateDurableMutationAsSuccess() {
    let started = expectation(description: "worker started")
    let delivered = expectation(description: "cancelled result")
    let cancellationReported = expectation(description: "cancellation reports durable result")
    let allowReturn = DispatchSemaphore(value: 0)
    var presented: IOSCredentialPrompt?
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
    var presented: IOSCredentialPrompt?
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
    var presented: IOSCredentialPrompt?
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
      revokedSuccessCleanup: { _ in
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
    var presented: [IOSCredentialPrompt] = []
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
    XCTAssertEqual(presented[0].testFeedback, .mismatch)
    enter([1, 2, 3, 4, 5, 6], in: presented[0])
    wait(for: [delivered], timeout: 2)
    XCTAssertEqual(copiedPINs, [Array("987654".utf8), Array("123456".utf8)])
  }

  func testUnlockBiometricCancellationReturnsToFreshCredentialsWithoutCompletingFlow() {
    checkUnlockBiometricRetry(.cancelled)
  }

  func testUnlockBiometricUnavailabilityReturnsToFreshCredentialsWithoutCompletingFlow() {
    checkUnlockBiometricRetry(.unavailable)
    for (type, availability, feedback): (LABiometryType, IOSVaultBiometrics.SetupAvailability, IOSWalletPINFeedback) in [
      (.faceID, .unavailable, .faceIDUnavailable),
      (.touchID, .unavailable, .touchIDUnavailable),
      (.none, .unavailable, .biometricsUnavailable),
      (.faceID, .lockedOut, .biometricsLockedOut),
    ] {
      var presentation = IOSVaultBiometrics.presentation(for: type)
      presentation.availability = availability
      checkUnlockBiometricRetry(.unavailable, presentation: presentation, feedback: feedback)
    }
  }

  private func checkUnlockBiometricRetry(_ failure: IOSVaultFailure,
    presentation: IOSVaultBiometrics.Presentation? = nil,
    feedback: IOSWalletPINFeedback = .biometricCancelled) {
    let retried = expectation(description: "biometric cancellation restores entry")
    let delivered = expectation(description: "only a fresh authenticated attempt completes")
    var controller: IOSCredentialPrompt!
    var attempts = 0
    var completions = 0
    let flow = IOSWalletPINAttemptFlow(
      purpose: .unlock, allowsMethodSelection: true,
      worker: DispatchQueue(label: "multi-wallet-test-biometric-cancel-retry"),
      presenter: { controller = $0 },
      attempt: { _, current in
        attempts += 1
        XCTAssertTrue(current())
        if attempts == 1 {
          try DispatchQueue.main.sync {
            controller.testPhaseChanged = { _, actualFeedback in
              XCTAssertEqual(actualFeedback, feedback)
              retried.fulfill()
            }
          }
          try DispatchQueue.main.sync { try controller.beginBiometrics(presentation) }
          throw failure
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
    XCTAssertFalse(controller.isAwaitingUnlockBiometrics)
    XCTAssertEqual(attempts, 1)
    XCTAssertEqual(completions, 0)
    let peer = try! CredentialProtocolTestClient.forPrompt(controller)
    XCTAssertEqual(peer.lastChallenge?["feedback"] as? String, String(describing: feedback))
    controller.testPhaseChanged = nil
    enter([1, 2, 3, 4, 5, 6], in: controller)
    wait(for: [delivered], timeout: 2)
    XCTAssertEqual(attempts, 2)
    XCTAssertEqual(completions, 1)
  }

  func testCorrectUnlockCredentialDoesNotSpendMismatchBudgetWhenBiometricsAreUnavailable() throws {
    var unavailable = false
    var checks = 0
    let (store, walletFiles, directory) = try selectedReauthorizationStore(
      pins: [[1, 2, 3, 4, 5, 6]], authenticate: { _, current in
        XCTAssertTrue(current())
        checks += 1
        if unavailable { throw IOSVaultFailure.unavailable }
        return false
      })
    defer { try? store.lock(); try? FileManager.default.removeItem(at: directory) }
    try store.lock()
    checks = 0
    unavailable = true
    let document = try walletFiles.snapshot().document
    for _ in 0..<8 {
      XCTAssertThrowsError(try store.perform(kind: .unlock,
        pin: pin([1, 2, 3, 4, 5, 6]), current: { true })) {
          XCTAssertEqual($0 as? IOSVaultFailure, .unavailable)
        }
      XCTAssertEqual(try walletFiles.snapshot().document, document)
    }
    XCTAssertEqual(checks, 8, "Correct credentials must reach the second factor without a mismatch delay")
    unavailable = false
    let result = try store.perform(kind: .unlock,
      pin: pin([1, 2, 3, 4, 5, 6]), current: { true })
    assertOK(result)
    XCTAssertEqual(result.delayMilliseconds, 0)
    XCTAssertEqual(checks, 9)
  }

  func testPINAttemptKeepsUnavailableAuthenticationTerminal() {
    let delivered = expectation(description: "authentication unavailable delivered")
    var presented: [IOSCredentialPrompt] = []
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

  func testNonUnlockBiometricUnavailabilityDoesNotOfferCredentialRetry() {
    for purpose: IOSWalletPINPurpose in [.authorize, .current, .delete] {
      let delivered = expectation(description: "non-unlock unavailability remains terminal")
      var prompt: IOSCredentialPrompt!
      let flow = IOSWalletPINAttemptFlow(
        purpose: purpose, worker: DispatchQueue(label: "multi-wallet-test-non-unlock-unavailable"),
        presenter: { prompt = $0 },
        attempt: { _, _ in
          try DispatchQueue.main.sync { try prompt.beginBiometrics() }
          throw IOSVaultFailure.unavailable
        })
      flow.start { result in
        guard case .failure(.unavailable) = result else { return XCTFail("Only unlock may retry") }
        delivered.fulfill()
      }
      enter([1, 2, 3, 4, 5, 6], in: prompt)
      wait(for: [delivered], timeout: 2)
    }
  }

  func testPINAttemptDelayDisablesKeypadWithoutRetryingKDF() {
    let waitPresented = expectation(description: "wait presented")
    let waitElapsed = expectation(description: "wait elapsed")
    let delivered = expectation(description: "success delivered")
    var presented: [IOSCredentialPrompt] = []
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
    let peer = try! CredentialProtocolTestClient.forPrompt(presented[0])
    peer.clock = 100
    enter([1, 1, 1, 1, 1, 1], in: presented[0])
    wait(for: [waitPresented], timeout: 2)
    XCTAssertEqual(presented.count, 1)
    attachIfNeeded(presented[0])
    XCTAssertEqual(peer.lastChallenge?["feedback"] as? String, "mismatch")
    XCTAssertEqual(peer.submit(Array(repeating: 0x31, count: 6)), .busy)
    XCTAssertEqual(attempts, 1)
    peer.clock = 101.1
    peer.resume()
    let ready = expectation(for: NSPredicate { _, _ in
      peer.active && peer.active
    }, evaluatedWith: nil)
    wait(for: [ready], timeout: 2)
    XCTAssertEqual(attempts, 1, "A native ready revision cannot run a comparison")
    waitElapsed.fulfill()
    wait(for: [waitElapsed], timeout: 1)
    enter([2, 2, 2, 2, 2, 2], in: presented[0])
    wait(for: [delivered], timeout: 2)
    XCTAssertEqual(attempts, 2)
  }

  func testMismatchResponseShowsItsNewDelayImmediately() {
    let waitPresented = expectation(description: "mismatch delay presented")
    var presented: [IOSCredentialPrompt] = []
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
    let peer = try! CredentialProtocolTestClient.forPrompt(presented[0])
    peer.clock = 100
    enter([1, 1, 1, 1, 1, 1], in: presented[0])
    wait(for: [waitPresented], timeout: 2)
    XCTAssertEqual(presented.count, 1)
    attachIfNeeded(presented[0])
    XCTAssertEqual(peer.lastChallenge?["feedback"] as? String, "mismatch")
    let remaining = peer.lastChallenge?["remainingDelayMs"] as? Int ?? 0
    XCTAssertGreaterThan(remaining, 0)
    XCTAssertLessThanOrEqual(remaining, 1_000)
    XCTAssertEqual(peer.submit(Array(repeating: 0x31, count: 6)), .busy)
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
    var controller: IOSCredentialPrompt?
    onMain {
      XCTAssertTrue(bridge.testBeginRestoredMultiWalletRecovery(
        token: draft,
        presentPIN: { purpose, feedback, method, completion in
          XCTAssertEqual(purpose, .set)
          XCTAssertEqual(feedback, .none)
          let pad = IOSCredentialPrompt(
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
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission, testMultiWallet: store)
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
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission, testMultiWallet: store)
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

  func testMalformedAttemptRecordKeepsInventoryLockedAndUnlockWaitsAtMostOneHour() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let counter = Data(repeating: 0x5A, count: IOSWalletFiles.counterBytes)
    let shapes: [(String, (URL) throws -> Void)] = [
      ("size", { try Data([0xA5]).write(to: $0, options: .atomic) }),
      ("permissions", { location in
        try counter.write(to: location, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: location.path)
      }),
      ("protection", { location in
        try counter.write(to: location, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: location.path)
      }),
    ]
    for (shape, damage) in shapes {
      XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
      let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("multi-wallet-observed-counter-\(shape)-\(UUID().uuidString)",
                                isDirectory: true)
      defer { try? FileManager.default.removeItem(at: directory) }
      let keychain = MultiWalletRoot64Keychain()
      let initial = IOSMultiWalletStore(
        files: files(directory), roots: IOSWalletRootStore(keychain: keychain),
        clock: { self.walletClock(boot: 1, milliseconds: 10) })
      try initial.prepareEmptyStore()
      let walletPIN = pin([1, 2, 3, 4, 5, 6])
      assertOK(try addPublicWallet(to: initial, pin: walletPIN, origin: 2))
      try initial.lock()
      try damage(directory.appendingPathComponent("attempts.bin"))

      let observer = IOSMultiWalletStore(
        files: files(directory, unprotected: shape == "protection" ? "attempts.bin" : nil),
        roots: IOSWalletRootStore(keychain: keychain))
      let observed = observer.observation()
      XCTAssertEqual(observed.state, .locked,
        "An unusable attempt record (\(shape)) must not make inventory corrupt")
      XCTAssertTrue(observed.recoveryEligible, shape)
      XCTAssertTrue(FileManager.default.fileExists(
        atPath: directory.appendingPathComponent("attempts.bin").path),
        "Observation must not repair or remove the attempt record")
      // The protected action uses an ordinary writer, which can re-protect
      // its replacement checkpoint.
      let restarted = IOSMultiWalletStore(
        files: files(directory), roots: IOSWalletRootStore(keychain: keychain),
        clock: { self.walletClock(boot: 2, milliseconds: 20) })
      let delayed = try restarted.perform(kind: .unlock, pin: walletPIN, current: { true })
      XCTAssertEqual(delayed.outcome, .delayed, shape)
      XCTAssertEqual(delayed.delayMilliseconds, 3_600_000, shape)

      try Data([0x01]).write(
        to: directory.appendingPathComponent("wallets.bin"), options: .atomic)
      XCTAssertEqual(restarted.observation().state, .corrupt,
        "A malformed custody document beside a present root still reports corrupt")
    }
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

  func testRustVaultNameRuleIsTheOnlyJudgeAndRefusesAsInput() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-name-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = IOSMultiWalletStore(
      files: files(directory),
      roots: IOSWalletRootStore(keychain: MultiWalletRoot64Keychain()))
    try store.prepareEmptyStore()
    assertOK(try addPublicWallet(to: store, pin: pin([1, 2, 3, 4, 5, 6]), origin: 2))
    for rejected in ["line\nbreak", " padded", "e\u{0301}", "left\u{202E}right"] {
      XCTAssertThrowsError(try store.updateSelectedPresentation(
        name: rejected, avatar: 3, expectedSession: try store.selectionSession(),
        current: { true }), rejected) { XCTAssertEqual($0 as? IOSVaultFailure, .invalidInput) }
    }
    for accepted in ["\u{2764}\u{FE0F}", "\u{1F600}", "\u{0E2A}\u{0E27}\u{0E31}\u{0E2A}\u{0E14}\u{0E35}"] {
      let saved = try store.updateSelectedPresentation(
        name: accepted, avatar: 3, expectedSession: try store.selectionSession(),
        current: { true })
      XCTAssertEqual(saved.name, accepted)
      XCTAssertEqual(try store.selectedPresentation().name, accepted)
    }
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

  /// Shape each wrapped line without a vertical drawing limit so the expected
  /// glyph bounds do not depend on the label's chosen height or clipping.
  private func unclippedTitleInk(in label: UILabel) throws -> [CGRect] {
    let attributed = try XCTUnwrap(label.attributedText)
    let storage = NSTextStorage(attributedString: attributed)
    let manager = NSLayoutManager()
    let textWidth = label.bounds.width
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


  func testInitialCaptureRefusalNeverAttemptsWalletAndKeepsChannelCode() {
    let refused = expectation(description: "initial native capture refusal delivered once")
    var attempts = 0
    var callbacks = 0
    let flow = IOSWalletPINAttemptFlow(purpose: .unlock,
      worker: DispatchQueue(label: "credential.capture-refusal.no-worker"),
      presenter: { _ in throw IOSVaultFailure.screenCaptureActive },
      attempt: { _, _ in attempts += 1; throw IOSVaultFailure.storage })
    flow.start { result in
      callbacks += 1
      guard case .failure(let failure) = result else { XCTFail("Capture must refuse admission"); return }
      XCTAssertEqual(failure, .screenCaptureActive)
      XCTAssertEqual(failure.channelCode, "vault_screen_capture_active")
      refused.fulfill()
    }
    wait(for: [refused], timeout: 1)
    flow.cancel()
    XCTAssertEqual(callbacks, 1)
    XCTAssertEqual(attempts, 0)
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

  func testExplicitRevokeDuringNativeAttemptWaitsForActualWorkerDrain() throws {
    let started = expectation(description: "PIN worker started")
    let drained = expectation(description: "PIN worker drained")
    let delivered = expectation(description: "cancellation delivered after drain")
    let allowReturn = DispatchSemaphore(value: 0)
    var controller: IOSCredentialPrompt!
    var phaseChanges = 0
    var workerReturned = false
    let flow = IOSWalletPINAttemptFlow(
      purpose: .authorize,
      worker: DispatchQueue(label: "multi-wallet-motion-cancel-drain"),
      presenter: {
        controller = $0
        controller.testPhaseChanged = { _, _ in phaseChanges += 1 }
      },
      attempt: { _, current in
        started.fulfill()
        _ = allowReturn.wait(timeout: .now() + 2)
        XCTAssertFalse(current())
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
    XCTAssertEqual(requestCredentialBack(controller), .accepted)
    XCTAssertTrue(try CredentialProtocolTestClient.forPrompt(controller).owner.hasPrivateWork)
    allowReturn.signal()
    wait(for: [drained], timeout: 2)
    wait(for: [delivered], timeout: 2)
    XCTAssertEqual(phaseChanges, 0)
  }

  func testPasscodeChangeCancellationReleasesOldAuthorizationAfterWorkerDrain() {
    let oldPrompt = expectation(description: "old PIN")
    let newPrompt = expectation(description: "new PIN")
    let terminal = expectation(description: "terminal cancellation")
    let drained = expectation(description: "authorization released")
    let authorization = Data(repeating: 0xA7, count: 32)
    var controllers: [IOSCredentialPrompt] = []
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

  func testPasscodeChangeDeadlineTimerExpiresIdleNewCredentialPhase() {
    for purpose in [IOSWalletPINPurpose.set, .confirm] {
      var now: TimeInterval = 10
      var scheduled: [(TimeInterval, () -> Void)] = []
      var cancelledTimers = 0
      var prompt: IOSCredentialPrompt!
      var released: [Data] = []
      let grant = Data(repeating: 0x3c, count: 32)
      let reached = expectation(description: "\(purpose) phase")
      let finished = expectation(description: "\(purpose) expiry")
      let flow = IOSWalletPasscodeChangeFlow(
        worker: DispatchQueue(label: "credential.change.deadline-timer"),
        monotonicNow: { now },
        schedule: { delay, fire in
          scheduled.append((delay, fire))
          return { cancelledTimers += 1 }
        },
        presenter: { value in
          prompt = value
          value.testPhaseChanged = { phase, _ in if phase == purpose { reached.fulfill() } }
        },
        oldAttempt: { _, _, _ in
          IOSWalletAttemptResult(outcome: .ok, delayMilliseconds: 0, continuation: grant)
        },
        newAttempt: { _, _, _ in
          XCTFail("An expired grant must not submit the new credential")
          throw IOSVaultFailure.storage
        },
        release: { released.append($0) })
      var outcome: Result<Void, IOSVaultFailure>?
      flow.start { outcome = $0; finished.fulfill() }
      enter([1, 2, 3, 4, 5, 6], in: prompt)
      if purpose == .confirm {
        wait(for: [expectation(for: NSPredicate { _, _ in prompt.testPurpose == .set }, evaluatedWith: nil)],
             timeout: 2)
        enter([6, 5, 4, 3, 2, 1], in: prompt)
      }
      wait(for: [reached], timeout: 2)
      XCTAssertEqual(scheduled.count, 1, "The grant arms exactly one parent timer")
      XCTAssertEqual(scheduled.first?.0, 120)
      now = 129
      scheduled[0].1()
      XCTAssertEqual(scheduled.count, 2, "An early fire re-arms for the remaining time")
      XCTAssertEqual(scheduled.last?.0, 1)
      XCTAssertNil(outcome)
      now = 130
      scheduled[1].1()
      wait(for: [finished], timeout: 2)
      guard case .failure(.expired)? = outcome else {
        XCTFail("\(purpose) expiry must report expired, got \(String(describing: outcome))")
        continue
      }
      XCTAssertEqual(released, [grant])
      XCTAssertFalse(prompt.isCurrent)
    }
  }

  func testPasscodeChangeDeadlineReleasesGrantAfterConfirmBackWithoutResume() throws {
    var now: TimeInterval = 10
    var timers: [(TimeInterval, () -> Void)] = []
    var prompt: IOSCredentialPrompt!
    var released: [Data] = []
    var outcome: Result<Void, IOSVaultFailure>?
    let grant = Data(repeating: 0x5e, count: 32)
    let set = expectation(description: "Set")
    let confirm = expectation(description: "Confirm")
    let finished = expectation(description: "idle rewound parent expires")
    let flow = IOSWalletPasscodeChangeFlow(
      worker: DispatchQueue(label: "credential.rewind.deadline"),
      monotonicNow: { now },
      schedule: { delay, fire in timers.append((delay, fire)); return {} },
      presenter: { value in
        prompt = value
        value.testPhaseChanged = { purpose, _ in
          if purpose == .set { set.fulfill() } else if purpose == .confirm { confirm.fulfill() }
        }
      },
      oldAttempt: { _, _, _ in
        IOSWalletAttemptResult(outcome: .ok, delayMilliseconds: 0, continuation: grant)
      },
      newAttempt: { _, _, _ in XCTFail("No new credential is submitted"); throw IOSVaultFailure.storage },
      release: { released.append($0) })
    flow.start { outcome = $0; finished.fulfill() }
    enter([1, 2, 3, 4, 5, 6], in: prompt)
    wait(for: [set], timeout: 2)
    enter([6, 5, 4, 3, 2, 1], in: prompt)
    wait(for: [confirm], timeout: 2)
    XCTAssertTrue(flow.rewindConfirmation())
    XCTAssertTrue(flow.awaitsSetAdvance)
    XCTAssertEqual(timers.count, 1)
    now = 130
    timers[0].1()
    wait(for: [finished], timeout: 2)
    guard case .failure(.expired)? = outcome else {
      return XCTFail("The rewound parent must expire, got \(String(describing: outcome))")
    }
    XCTAssertEqual(released, [grant], "Expiry releases the retained grant without a resume")
    XCTAssertFalse(flow.awaitsSetAdvance)
    XCTAssertThrowsError(try flow.resumeSetAdvance()) {
      XCTAssertEqual($0 as? IOSVaultFailure, .expired)
    }
  }

  func testPasscodeConfirmBackKeepsOriginalAuthorizationDeadlineAndErasesOldCandidate() throws {
    var now: TimeInterval = 10
    let grant = Data(repeating: 0x4a, count: 32)
    var prompt: IOSCredentialPrompt!
    var presentations = 0
    var released: [Data] = []
    let current = expectation(description: "old credential")
    let set = expectation(description: "first Set")
    let confirm = expectation(description: "first Confirm")
    let resumed = expectation(description: "new child Set")
    let finalConfirm = expectation(description: "second Confirm")
    let finished = expectation(description: "original deadline expires without commit")
    let flow = IOSWalletPasscodeChangeFlow(worker: DispatchQueue(label: "credential.rewind.original-deadline"),
      monotonicNow: { now },
      presenter: { value in
        prompt = value; presentations += 1
        if presentations == 1 { current.fulfill() } else { resumed.fulfill() }
        value.testPhaseChanged = { purpose, _ in
          if purpose == .set { set.fulfill() }
          else if purpose == .confirm { if presentations == 1 { confirm.fulfill() } else { finalConfirm.fulfill() } }
        }
      }, oldAttempt: { _, _, isCurrent in
        XCTAssertTrue(isCurrent())
        return IOSWalletAttemptResult(outcome: .ok, delayMilliseconds: 0, continuation: grant)
      }, newAttempt: { _, authorization, isCurrent in
        XCTAssertEqual(authorization, grant)
        XCTAssertFalse(isCurrent(), "Back cannot renew the original grant deadline")
        throw IOSVaultFailure.cancelled
      }, release: { released.append($0) })
    flow.start {
      if case .failure(.expired) = $0 {} else { XCTFail("Expected expiry cleanup") }
      finished.fulfill()
    }
    wait(for: [current], timeout: 1)
    enter([1, 2, 3, 4, 5, 6], in: prompt)
    wait(for: [set], timeout: 2)
    enter([6, 5, 4, 3, 2, 1], in: prompt)
    wait(for: [confirm], timeout: 1)
    let old = prompt!
    XCTAssertTrue(flow.rewindConfirmation())
    XCTAssertFalse(old.isCurrent)
    XCTAssertTrue(flow.awaitsSetAdvance)
    now = 100
    try flow.resumeSetAdvance()
    wait(for: [resumed], timeout: 1)
    XCTAssertFalse(prompt === old)
    XCTAssertTrue(released.isEmpty)
    enter([2, 3, 4, 5, 6, 7], in: prompt)
    wait(for: [finalConfirm], timeout: 1)
    now = 131
    enter([2, 3, 4, 5, 6, 7], in: prompt)
    wait(for: [finished], timeout: 2)
    XCTAssertEqual(released, [grant])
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
    var controller: IOSCredentialPrompt!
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
      guard case .failure(.expired) = result else {
        XCTFail("Expiry must release the retained authorization and report expiry")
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
    var controllers: [IOSCredentialPrompt] = []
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
    var controllers: [IOSCredentialPrompt] = []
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
    var controllers: [IOSCredentialPrompt] = []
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
    var controller: IOSCredentialPrompt!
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
    let peer = try! CredentialProtocolTestClient.forPrompt(controller)
    peer.revoke(.screenCaptureActive, reason: "capture")
    XCTAssertFalse(peer.prompt?.isCurrent == true)
    XCTAssertTrue(peer.owner.hasPrivateWork)
    allowReturn.signal()
    wait(for: [terminal], timeout: 2)
  }

  func testActualBackgroundInvokesMultiWalletLockToClearSelection() {
    let locked = expectation(description: "multi-wallet selected cache locked")
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(admission: admission)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission)
    bridge.testMultiWalletBackgroundLock = { locked.fulfill() }

    bridge.resetSensitiveState()

    wait(for: [locked], timeout: 2)
  }

  private func backgroundTaskBridge(
    _ label: String
  ) throws -> (NativeBridge, URL) {
    let admission = IOSRustAdmission()
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: IOSVaultCoordinator(admission: admission), admission: admission)
    let path = FileManager.default.temporaryDirectory
      .appendingPathComponent("background-task-\(label)-\(UUID().uuidString)", isDirectory: true)
    let store = IOSVaultPresentationStore(directory: path)
    try store.writeAutoLockDelay(0)
    bridge.testAutoLockStore = store
    bridge.testProtectedDataAvailable = { true }
    bridge.testAllScenesBackground = { true }
    return (bridge, path)
  }

  func testBackgroundRetirementHoldsOneBackgroundTaskUntilLockDrains() throws {
    let (bridge, path) = try backgroundTaskBridge("drain")
    defer { try? FileManager.default.removeItem(at: path) }
    var begins = 0
    var ended: [UIBackgroundTaskIdentifier] = []
    let lockStarted = expectation(description: "background lock started")
    let taskEnded = expectation(description: "background task ended")
    let allowLock = DispatchSemaphore(value: 0)
    bridge.testBeginBackgroundTask = { _ in begins += 1; return UIBackgroundTaskIdentifier(rawValue: 41) }
    bridge.testEndBackgroundTask = { ended.append($0); taskEnded.fulfill() }
    bridge.testMultiWalletBackgroundLock = {
      lockStarted.fulfill()
      _ = allowLock.wait(timeout: .now() + 2)
    }

    bridge.didBecomeActive()
    bridge.didEnterBackground()
    bridge.didEnterBackground()
    wait(for: [lockStarted], timeout: 1)
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    XCTAssertEqual(begins, 1, "AppDelegate and SceneDelegate callbacks share one task")
    XCTAssertTrue(ended.isEmpty, "The task stays open while Lock is still draining")

    allowLock.signal()
    wait(for: [taskEnded], timeout: 2)
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    XCTAssertEqual(ended, [UIBackgroundTaskIdentifier(rawValue: 41)])
    XCTAssertFalse(bridge.testMultiWalletBackgroundLockIsPending)
    bridge.didBecomeActive()
  }

  func testBackgroundTaskExpirationEndsOnceBeforeLateLockDrain() throws {
    let (bridge, path) = try backgroundTaskBridge("expiry")
    defer { try? FileManager.default.removeItem(at: path) }
    var expire: (() -> Void)?
    var ended: [UIBackgroundTaskIdentifier] = []
    let lockStarted = expectation(description: "background lock started")
    let lockFinished = expectation(description: "late background lock finished")
    let allowLock = DispatchSemaphore(value: 0)
    bridge.testBeginBackgroundTask = { handler in
      expire = handler
      return UIBackgroundTaskIdentifier(rawValue: 42)
    }
    bridge.testEndBackgroundTask = { ended.append($0) }
    bridge.testMultiWalletBackgroundLockDidFinish = { lockFinished.fulfill() }
    bridge.testMultiWalletBackgroundLock = {
      lockStarted.fulfill()
      _ = allowLock.wait(timeout: .now() + 2)
    }

    bridge.didBecomeActive()
    bridge.didEnterBackground()
    wait(for: [lockStarted], timeout: 1)
    try XCTUnwrap(expire)()
    XCTAssertEqual(ended, [UIBackgroundTaskIdentifier(rawValue: 42)])
    allowLock.signal()
    wait(for: [lockFinished], timeout: 2)
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    XCTAssertEqual(ended, [UIBackgroundTaskIdentifier(rawValue: 42)],
      "A late drain must not end the expired task again")
    bridge.didBecomeActive()
  }

  func testExpiredUserLockRequiresAnExplicitRetryAfterForegroundAndBackground() {
    checkUserLockRetryPolicy(lifecycleFirst: false)
  }

  func testUserLockOverridesAnAlreadyQueuedLifecycleRetry() {
    checkUserLockRetryPolicy(lifecycleFirst: true)
  }

  func testUserLockCompletionBeforeLifecycleFenceDoesNotStrandTheNewRequest() {
    let admission = IOSRustAdmission()
    let gate = IOSVaultStorageGate()
    let coordinator = IOSVaultCoordinator(admission: admission, storageGate: gate)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() },
      testVault: coordinator, admission: admission, testPresentationSafe: { true })
    let messenger = NativeBridgeTestMessenger()
    let release = DispatchSemaphore(value: 0)
    let stepped = DispatchSemaphore(value: 0)
    let blocked = expectation(description: "Rust queue held before explicit Lock completion")
    let replied = expectation(description: "original explicit Lock callback delivered")
    let lifecycleFinished = expectation(description: "new lifecycle Lock completed on main")
    let startupDrained = expectation(description: "startup worker and main callbacks drained")
    var backgroundAttempts = 0
    onMain {
      bridge.testProtectedDataAvailable = { true }
      messenger.configure(bridge, presenter: nil)
      bridge.didBecomeActive()
      NativeBridgeTestMessenger.resumeReadiness(for: bridge)
      bridge.testEnqueueRustWork { DispatchQueue.main.async { startupDrained.fulfill() } }
    }
    wait(for: [startupDrained], timeout: 2)
    let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      var idle = false
      self.onMain {
        idle = !coordinator.isBusy && !gate.hasObservations && gate.currentOwner == nil &&
          !gate.removalPending && !gate.hasCleanupFault &&
          !bridge.testMultiWalletBackgroundLockIsPending && !bridge.testBackgroundLockIsInFlight
      }
      return idle
    }, object: nil)
    wait(for: [ready], timeout: 3)
    onMain {
      bridge.testMultiWalletBackgroundLock = { backgroundAttempts += 1 }
      bridge.testMultiWalletBackgroundLockDidFinish = { lifecycleFinished.fulfill() }
      bridge.testSessionLockDidStep = { closed in
        XCTAssertEqual(closed.status, 0)
        stepped.signal()
      }
      bridge.testEnqueueRustWork {
        blocked.fulfill()
        XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
      }
    }
    defer { release.signal() }
    wait(for: [blocked], timeout: 1)
    var originalReply: Any?
    var admitted = false
    onMain {
      messenger.call("lockVaultWallet", arguments: ["version": 1]) {
        originalReply = $0
        replied.fulfill()
      }
      guard originalReply == nil else {
        XCTFail("Initial explicit Lock rejected before the ordering exercise: \((originalReply as? FlutterError)?.code ?? "unexpected reply")")
        return
      }
      guard bridge.testMultiWalletBackgroundLockIsPending else {
        XCTFail("Initial explicit Lock did not install its Rust admission fence")
        return
      }
      admitted = true
      bridge.testBeforeLifecycleLockFence = {
        bridge.testBeforeLifecycleLockFence = nil
        // Force the real Rust completion into the old read/fence gap. Its main
        // callback stays queued until this lifecycle transition returns.
        release.signal()
        XCTAssertEqual(stepped.wait(timeout: .now() + 2), .success)
        XCTAssertFalse(bridge.testMultiWalletBackgroundLockIsPending)
      }
      bridge.resetSensitiveState()
    }
    guard admitted else { return }
    wait(for: [replied, lifecycleFinished], timeout: 2)
    onMain {
      XCTAssertEqual(backgroundAttempts, 1,
        "The new lifecycle request must not inherit a completed explicit Lock's retry policy")
      XCTAssertFalse(bridge.testMultiWalletBackgroundLockIsPending,
        "A completed explicit Lock must not strand a fresh lifecycle fence")
    }
    // Always settle the process's real admission owner, including on RED.
    let retried = expectation(description: "fresh explicit Lock remains available")
    onMain {
      bridge.didBecomeActive()
      messenger.call("lockVaultWallet", arguments: ["version": 1]) { result in
        XCTAssertEqual((result as? [String: Any])?["status"] as? String, "locked")
        retried.fulfill()
      }
    }
    wait(for: [retried], timeout: 2)
  }

  func testDeferredLifecycleFenceKeepsAdmissionAndPrivacyCoverUntilItsContinuation() {
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(admission: admission)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() },
      testVault: coordinator, admission: admission, testPresentationSafe: { true })
    let messenger = NativeBridgeTestMessenger()
    let releaseWorker = DispatchSemaphore(value: 0)
    let releaseFence = DispatchSemaphore(value: 0)
    defer { releaseWorker.signal(); releaseFence.signal() }
    let blocked = expectation(description: "Rust worker held before lifecycle fencing")
    let fenced = expectation(description: "real Rust fence installed before its main continuation")
    let finished = expectation(description: "lifecycle executor drained")
    onMain {
      messenger.configure(bridge, presenter: nil)
      bridge.didBecomeActive()
      NativeBridgeTestMessenger.resumeReadiness(for: bridge)
      bridge.testLifecycleLockDidFence = {
        fenced.fulfill()
        XCTAssertEqual(releaseFence.wait(timeout: .now() + 5), .success)
      }
      bridge.testMultiWalletBackgroundLockDidFinish = { finished.fulfill() }
      bridge.testEnqueueRustWork {
        blocked.fulfill()
        XCTAssertEqual(releaseWorker.wait(timeout: .now() + 5), .success)
      }
    }
    wait(for: [blocked], timeout: 1)
    let rejected = expectation(description: "inventory admission rejected while fence is deferred")
    onMain {
      bridge.testRequestLifecycleLock()
      bridge.didBecomeActive()
      XCTAssertFalse(bridge.testMultiWalletBackgroundLockIsPending,
        "The main thread must return without waiting for the held Rust worker")
      XCTAssertTrue(bridge.requiresPrivacyCover)
      messenger.call("vaultInventory", arguments: nil) { result in
        XCTAssertEqual((result as? FlutterError)?.code, "vault_busy")
        rejected.fulfill()
      }
    }
    // A missing native scheduling gate queues this read behind the held worker.
    wait(for: [rejected], timeout: 1)
    releaseWorker.signal()
    wait(for: [fenced], timeout: 2)
    onMain {
      XCTAssertTrue(bridge.testMultiWalletBackgroundLockIsPending)
      XCTAssertTrue(bridge.requiresPrivacyCover)
    }
    releaseFence.signal()
    wait(for: [finished], timeout: 2)
    onMain { XCTAssertFalse(bridge.testMultiWalletBackgroundLockIsPending) }
  }

  func testDeferredLifecycleFenceCannotClearANewerExpiredUserLockRetry() {
    let admission = IOSRustAdmission()
    let clock = NSLock()
    var now: TimeInterval = 100
    let coordinator = IOSVaultCoordinator(admission: admission, now: {
      clock.lock(); defer { clock.unlock() }; return now
    })
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() },
      testVault: coordinator, admission: admission, testPresentationSafe: { true })
    let messenger = NativeBridgeTestMessenger()
    let releaseFence = DispatchSemaphore(value: 0)
    let stepped = DispatchSemaphore(value: 0)
    defer { releaseFence.signal() }
    let fenced = expectation(description: "lifecycle fence awaits main reconciliation")
    let replied = expectation(description: "newer explicit Lock reports its own expiry")
    var backgroundAttempts = 0
    var reply: Any?
    onMain {
      messenger.configure(bridge, presenter: nil)
      bridge.didBecomeActive()
      NativeBridgeTestMessenger.resumeReadiness(for: bridge)
      bridge.testLifecycleLockDidFence = {
        fenced.fulfill()
        XCTAssertEqual(releaseFence.wait(timeout: .now() + 5), .success)
      }
      bridge.testMultiWalletBackgroundLock = { backgroundAttempts += 1 }
      bridge.testSessionLockDidStep = { _ in stepped.signal() }
      bridge.testRequestLifecycleLock()
    }
    wait(for: [fenced], timeout: 2)
    onMain {
      messenger.call("lockVaultWallet", arguments: ["version": 1]) { reply = $0; replied.fulfill() }
      XCTAssertNil(reply, "The newer explicit request must own a real Rust executor")
      clock.lock(); now = 221; clock.unlock()
      releaseFence.signal()
      // The lifecycle continuation is queued on main while the newer user
      // executor expires on Rust. Neither outcome relies on scheduler timing.
      XCTAssertEqual(stepped.wait(timeout: .now() + 2), .success)
    }
    wait(for: [replied], timeout: 2)
    let drained = expectation(description: "all previously queued Rust work replied")
    onMain { bridge.testEnqueueRustWork { DispatchQueue.main.async { drained.fulfill() } } }
    wait(for: [drained], timeout: 2)
    onMain {
      XCTAssertEqual((reply as? FlutterError)?.code, "vault_busy")
      XCTAssertEqual(backgroundAttempts, 0, "A lifecycle continuation cannot retry a newer user request")
      XCTAssertTrue(bridge.testMultiWalletBackgroundLockIsPending)
    }
    let retried = expectation(description: "a deliberate user retry completes")
    onMain {
      messenger.call("lockVaultWallet", arguments: ["version": 1]) { result in
        XCTAssertEqual((result as? [String: Any])?["status"] as? String, "locked")
        retried.fulfill()
      }
    }
    wait(for: [retried], timeout: 2)
  }

  func testDeferredLifecycleFenceStillRunsAfterANewerUserLockIsRefusedBeforeAdmission() throws {
    let admission = IOSRustAdmission()
    let gate = IOSVaultStorageGate()
    let coordinator = IOSVaultCoordinator(admission: admission, storageGate: gate)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() },
      testVault: coordinator, admission: admission, testPresentationSafe: { true })
    let messenger = NativeBridgeTestMessenger()
    let startupDrained = expectation(description: "startup worker and main callbacks drained")
    onMain {
      bridge.testProtectedDataAvailable = { true }
      messenger.configure(bridge, presenter: nil)
      bridge.didBecomeActive()
      NativeBridgeTestMessenger.resumeReadiness(for: bridge)
      bridge.testEnqueueRustWork { DispatchQueue.main.async { startupDrained.fulfill() } }
    }
    wait(for: [startupDrained], timeout: 2)
    let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      var idle = false
      self.onMain {
        idle = !coordinator.isBusy && !gate.hasObservations && gate.currentOwner == nil &&
          !gate.removalPending && !gate.hasCleanupFault &&
          !bridge.testMultiWalletBackgroundLockIsPending && !bridge.testBackgroundLockIsInFlight
      }
      return idle
    }, object: nil)
    wait(for: [ready], timeout: 3)
    let releaseFence = DispatchSemaphore(value: 0)
    defer { releaseFence.signal() }
    let fenced = expectation(description: "lifecycle fence awaits its main continuation")
    let finished = expectation(description: "lifecycle executor completes despite the refused user request")
    var backgroundAttempts = 0
    onMain {
      bridge.testLifecycleLockDidFence = {
        fenced.fulfill()
        XCTAssertEqual(releaseFence.wait(timeout: .now() + 5), .success)
      }
      bridge.testMultiWalletBackgroundLock = { backgroundAttempts += 1 }
      bridge.testMultiWalletBackgroundLockDidFinish = { finished.fulfill() }
      bridge.testRequestLifecycleLock()
    }
    wait(for: [fenced], timeout: 2)
    let observation = try gate.acquireObservation()
    defer { observation.close() }
    var refused: Any?
    onMain {
      messenger.call("lockVaultWallet", arguments: ["version": 1]) { refused = $0 }
      XCTAssertEqual((refused as? FlutterError)?.code, "vault_busy")
      XCTAssertFalse(bridge.testBackgroundLockIsInFlight,
        "The refused user request must never claim a Rust executor")
      observation.close()
      releaseFence.signal()
    }
    wait(for: [finished], timeout: 2)
    onMain {
      XCTAssertEqual(backgroundAttempts, 1,
        "A never-admitted user request cannot suppress the deferred lifecycle executor")
      XCTAssertFalse(bridge.testMultiWalletBackgroundLockIsPending)
    }
    let retried = expectation(description: "explicit Lock still works after the ordering exercise")
    onMain {
      messenger.call("lockVaultWallet", arguments: ["version": 1]) { result in
        XCTAssertEqual((result as? [String: Any])?["status"] as? String, "locked")
        retried.fulfill()
      }
    }
    wait(for: [retried], timeout: 2)
  }

  private func checkUserLockRetryPolicy(lifecycleFirst: Bool) {
    let admission = IOSRustAdmission()
    let state = NSLock()
    var now: TimeInterval = 100
    let coordinator = IOSVaultCoordinator(admission: admission, now: {
      state.lock(); defer { state.unlock() }; return now
    })
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() },
      testVault: coordinator, admission: admission, testPresentationSafe: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain {
      messenger.configure(bridge, presenter: nil)
      bridge.didBecomeActive()
      NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    let blocked = expectation(description: "executor queue held before its real Rust step")
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    let initialLifecycleFinished = lifecycleFirst
      ? expectation(description: "initial lifecycle executor completed on main") : nil
    var backgroundAttempts = 0
    onMain {
      bridge.testMultiWalletBackgroundLockDidFinish = { initialLifecycleFinished?.fulfill() }
      bridge.testMultiWalletBackgroundLock = {
        backgroundAttempts += 1
        if lifecycleFirst, backgroundAttempts == 1 {
          blocked.fulfill()
          XCTAssertEqual(release.wait(timeout: .now() + 3), .success)
        }
      }
      if lifecycleFirst {
        // Wait for the actual lifecycle executor, after its asynchronous
        // fence, so the user request joins that same already claimed lease.
        bridge.resetSensitiveState()
      } else {
        bridge.testEnqueueRustWork {
          blocked.fulfill()
          XCTAssertEqual(release.wait(timeout: .now() + 3), .success)
        }
      }
    }
    wait(for: [blocked], timeout: 1)
    let failed = expectation(description: "user Lock reports its exact expired receipt")
    var first: Any?
    onMain {
      if lifecycleFirst {
        bridge.didBecomeActive()
      }
      messenger.call("lockVaultWallet", arguments: ["version": 1]) { first = $0; failed.fulfill() }
      if !lifecycleFirst { bridge.didBecomeActive() }
      state.lock(); now = 221; state.unlock()
    }
    release.signal()
    wait(for: [failed], timeout: 2)
    if let initialLifecycleFinished { wait(for: [initialLifecycleFinished], timeout: 2) }
    func drain() {
      let drained = expectation(description: "all previously queued Rust work replied")
      onMain { bridge.testEnqueueRustWork { DispatchQueue.main.async { drained.fulfill() } } }
      wait(for: [drained], timeout: 2)
    }
    drain()
    onMain {
      XCTAssertEqual((first as? FlutterError)?.code, "vault_busy")
      XCTAssertTrue(bridge.testMultiWalletBackgroundLockIsPending)
      bridge.didBecomeActive()
      bridge.resetSensitiveState()
    }
    drain()
    onMain {
      XCTAssertTrue(bridge.testMultiWalletBackgroundLockIsPending,
        "Foreground and background cannot retry the failed user request")
      XCTAssertFalse(bridge.testMultiWalletBackgroundLockHasCleanupFault)
      XCTAssertEqual(backgroundAttempts, lifecycleFirst ? 1 : 0,
        "A user request takes precedence over the queued lifecycle request")
    }
    let retried = expectation(description: "a fresh user request completes Lock")
    var second: Any?
    onMain {
      bridge.didBecomeActive()
      messenger.call("lockVaultWallet", arguments: ["version": 1]) { second = $0; retried.fulfill() }
    }
    wait(for: [retried], timeout: 2)
    let laterLifecycleFinished = expectation(description: "later lifecycle Lock completed on main")
    onMain {
      XCTAssertEqual((second as? [String: Any])?["status"] as? String, "locked")
      XCTAssertFalse(bridge.testMultiWalletBackgroundLockIsPending)
      bridge.testMultiWalletBackgroundLockDidFinish = { laterLifecycleFinished.fulfill() }
      bridge.resetSensitiveState()
    }
    wait(for: [laterLifecycleFinished], timeout: 2)
    onMain {
      XCTAssertEqual(backgroundAttempts, lifecycleFirst ? 2 : 1,
        "A completed user Lock cannot suppress a later lifecycle Lock")
      XCTAssertFalse(bridge.testMultiWalletBackgroundLockIsPending)
    }
  }

  func testForegroundCannotAdmitMultiWalletWorkUntilBackgroundLockDrains() {
    let lockStarted = expectation(description: "background multi-wallet lock started")
    let lockFinished = expectation(description: "background multi-wallet lock finished")
    let allowLockToFinish = DispatchSemaphore(value: 0)
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(admission: admission)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission)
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
    let allowRetry = DispatchSemaphore(value: 0)
    defer { allowTimeout.signal(); allowRetry.signal() }
    let timeLock = NSLock()
    var now: TimeInterval = 100
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(admission: admission,
      now: { timeLock.lock(); defer { timeLock.unlock() }; return now })
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission)
    var attempts = 0
    bridge.testMultiWalletBackgroundLockDidFinish = {
      if attempts == 1 { firstAttemptFinished.fulfill() }
      else { retryFinished.fulfill() }
    }
    bridge.testMultiWalletBackgroundLock = {
      attempts += 1
      if attempts == 1 {
        firstAttemptStarted.fulfill()
        _ = allowTimeout.wait(timeout: .now() + 1)
        timeLock.lock(); now = 221; timeLock.unlock()
      } else {
        _ = allowRetry.wait(timeout: .now() + 1)
      }
    }

    onMain { bridge.resetSensitiveState() }
    wait(for: [firstAttemptStarted], timeout: 1)
    onMain { bridge.didBecomeActive() }
    allowTimeout.signal()
    wait(for: [firstAttemptFinished], timeout: 1)
    onMain {
      XCTAssertTrue(bridge.testMultiWalletBackgroundLockIsPending,
        "A timed-out keyless drain must retain its Rust admission fence")
      XCTAssertFalse(bridge.testMultiWalletBackgroundLockHasCleanupFault,
        "Rust attempt expiry cannot latch a global custody storage fault")
    }
    allowRetry.signal()
    wait(for: [retryFinished], timeout: 1)
    onMain {
      XCTAssertFalse(bridge.testMultiWalletBackgroundLockIsPending)
      XCTAssertFalse(bridge.testMultiWalletBackgroundLockHasCleanupFault)
      XCTAssertEqual(attempts, 2)
    }
  }

  func testQueuedForegroundLockRetryIsConsumedOnceBeforeAnotherForegroundRequest() {
    let firstStarted = expectation(description: "first executor started")
    let twoExpired = expectation(description: "two requested attempts expired")
    twoExpired.expectedFulfillmentCount = 2
    let thirdFinished = expectation(description: "fresh foreground executor finished")
    let unrequestedAttempt = expectation(description: "expiry cannot request another executor")
    unrequestedAttempt.isInverted = true
    let releaseFirst = DispatchSemaphore(value: 0)
    defer { releaseFirst.signal() }
    let state = NSLock()
    var now: TimeInterval = 100
    var attempts = 0
    var allowThird = false
    var completions = 0
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(admission: admission, now: {
      state.lock(); defer { state.unlock() }; return now
    })
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() },
      testVault: coordinator, admission: admission)
    bridge.testMultiWalletBackgroundLock = {
      state.lock()
      attempts += 1
      let attempt = attempts
      let requested = allowThird
      state.unlock()
      if attempt == 1 {
        firstStarted.fulfill()
        _ = releaseFirst.wait(timeout: .now() + 2)
        state.lock(); now = 221; state.unlock()
      } else if attempt == 2 {
        state.lock(); now = 342; state.unlock()
      } else if !requested {
        unrequestedAttempt.fulfill()
      }
    }
    bridge.testMultiWalletBackgroundLockDidFinish = {
      completions += 1
      if completions <= 2 { twoExpired.fulfill() }
      else { thirdFinished.fulfill() }
    }

    onMain { bridge.resetSensitiveState() }
    wait(for: [firstStarted], timeout: 1)
    onMain { bridge.didBecomeActive() }
    releaseFirst.signal()
    wait(for: [twoExpired], timeout: 2)
    wait(for: [unrequestedAttempt], timeout: 0.1)
    onMain {
      state.lock(); let count = attempts; allowThird = true; state.unlock()
      XCTAssertEqual(count, 2)
      XCTAssertTrue(bridge.testMultiWalletBackgroundLockIsPending,
        "Expiry retains the Rust fence until a fresh request completes retirement")
      XCTAssertFalse(bridge.testMultiWalletBackgroundLockHasCleanupFault)
      bridge.didBecomeActive()
    }
    wait(for: [thirdFinished], timeout: 1)
    onMain {
      state.lock(); let count = attempts; state.unlock()
      XCTAssertEqual(count, 3)
      XCTAssertFalse(bridge.testMultiWalletBackgroundLockIsPending)
      XCTAssertFalse(bridge.testMultiWalletBackgroundLockHasCleanupFault)
    }
  }

  func testInactivityDiscardsQueuedLockRetryUntilAnotherForegroundReturn() {
    let started = expectation(description: "background executor started")
    let expired = expectation(description: "inactive executor expired")
    let finished = expectation(description: "next foreground executor finished")
    let unexpected = expectation(description: "inactive completion cannot retry")
    unexpected.isInverted = true
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    let state = NSLock()
    var now: TimeInterval = 100
    var attempts = 0
    var returned = false
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(admission: admission, now: {
      state.lock(); defer { state.unlock() }; return now
    })
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() },
      testVault: coordinator, admission: admission)
    bridge.testMultiWalletBackgroundLock = {
      state.lock(); attempts += 1; let attempt = attempts; let active = returned; state.unlock()
      if attempt == 1 {
        started.fulfill()
        _ = release.wait(timeout: .now() + 2)
        state.lock(); now = 221; state.unlock()
      } else if !active { unexpected.fulfill() }
    }
    bridge.testMultiWalletBackgroundLockDidFinish = {
      state.lock(); let count = attempts; state.unlock()
      if count == 1 { expired.fulfill() } else { finished.fulfill() }
    }
    onMain { bridge.resetSensitiveState() }
    wait(for: [started], timeout: 1)
    onMain { bridge.didBecomeActive(); bridge.willResignActive() }
    release.signal()
    wait(for: [expired], timeout: 1)
    wait(for: [unexpected], timeout: 0.1)
    onMain {
      state.lock(); let count = attempts; returned = true; state.unlock()
      XCTAssertEqual(count, 1)
      XCTAssertTrue(bridge.testMultiWalletBackgroundLockIsPending)
      bridge.didBecomeActive()
    }
    wait(for: [finished], timeout: 1)
    onMain {
      state.lock(); let count = attempts; state.unlock()
      XCTAssertEqual(count, 2)
      XCTAssertFalse(bridge.testMultiWalletBackgroundLockIsPending)
      XCTAssertFalse(bridge.testMultiWalletBackgroundLockHasCleanupFault)
    }
  }

  func testRecoveryDuplicateRetriesBeforeDurableDraftAddition() {
    let gate = IOSVaultStorageGate()
    let owner = try! gate.reserveOwner()
    defer { owner.close() }
    let prompts = (0..<4).map { expectation(description: "PIN prompt \($0)") }
    let completed = expectation(description: "recovery completed")
    var controllers: [IOSCredentialPrompt] = []
    var checks = 0
    var finishes = 0
    let committer = IOSMultiWalletRecoveryCommitter(
      storageOwner: owner,
      worker: DispatchQueue(label: "multi-wallet-recovery-retry"),
      presentPIN: { purpose, feedback, method, completion in
        XCTAssertEqual(purpose, .set)
        let controller = IOSCredentialPrompt(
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
    XCTAssertEqual(controllers[0].testFeedback, .duplicate)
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
    var controller: IOSCredentialPrompt?
    var attempts = 0
    let committer = IOSMultiWalletRecoveryCommitter(
      storageOwner: owner,
      worker: DispatchQueue(label: "multi-wallet-password-setup-retry"),
      presentPIN: { purpose, feedback, method, completion in
        XCTAssertEqual(purpose, .set)
        let presented = IOSCredentialPrompt(
          purpose: purpose, feedback: feedback, credentialMethod: .password, completion: completion)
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
      controller.testPhaseChanged = { _, feedback in
        XCTAssertEqual(controller.testMethod, .password)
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
      XCTAssertEqual(controller?.testMethod, .password)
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
    var controllers: [IOSCredentialPrompt] = []
    var additions = 0
    var aborts = 0
    var terminals = 0
    var committer: IOSMultiWalletRecoveryCommitter!
    committer = IOSMultiWalletRecoveryCommitter(
      storageOwner: owner, worker: DispatchQueue(label: "recovery-method-back"),
      presentPIN: { purpose, feedback, method, completion in
        let controller = IOSCredentialPrompt(
          purpose: purpose, feedback: feedback, credentialMethod: method,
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
      returnedToChoice.fulfill()
    }
    beginCheckedRecovery(committer) { result in
      terminals += 1
      if case .failure(let failure) = result { XCTFail("Unexpected failure: \(failure)") }
      completed.fulfill()
    }
    wait(for: [prompts[0]], timeout: 1)
    attachIfNeeded(controllers[0])
    XCTAssertTrue(committer.returnToSetupChoice())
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

  func testRestoredCredentialBackResumesAdmission() throws {
    let gate = IOSVaultStorageGate()
    let owner = try gate.reserveOwner()
    defer { owner.close() }
    let prompts = (0..<3).map { expectation(description: "PIN prompt \($0)") }
    let returnedToChoice = expectation(description: "Restore Set Back returns to method choice")
    let completed = expectation(description: "resumed restore completed")
    var controllers: [IOSCredentialPrompt] = []
    var storedMetadata: IOSWalletAdditionMetadata?
    var aborts = 0
    var committer: IOSMultiWalletRecoveryCommitter!
    committer = IOSMultiWalletRecoveryCommitter(
      storageOwner: owner, worker: DispatchQueue(label: "restore-method-back"),
      presentPIN: { purpose, feedback, method, completion in
        let controller = IOSCredentialPrompt(
          purpose: purpose, feedback: feedback, credentialMethod: method,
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
        storedMetadata = try IOSWalletAdditionMetadata(proof.additionMetadata)
        return IOSWalletAttemptResult(outcome: .ok, delayMilliseconds: 0, continuation: Data())
      }, cleanupLock: {}, abortDraft: { _ in aborts += 1; return 0 })
    try committer.chooseSetupCredential(.pin, useBiometrics: false) {
      returnedToChoice.fulfill()
    }
    beginCheckedRecovery(committer, restored: true) { result in
      if case .failure(let failure) = result { XCTFail("Unexpected failure: \(failure)") }
      completed.fulfill()
    }
    wait(for: [prompts[0]], timeout: 1)
    attachIfNeeded(controllers[0])
    XCTAssertTrue(committer.returnToSetupChoice())
    wait(for: [returnedToChoice], timeout: 1)
    XCTAssertNil(storedMetadata)
    XCTAssertEqual(aborts, 0)
    try committer.resumeSetupCredential()
    wait(for: [prompts[1]], timeout: 1)
    enter([1, 2, 3, 4, 5, 6], in: controllers[1])
    wait(for: [prompts[2]], timeout: 1)
    enter([1, 2, 3, 4, 5, 6], in: controllers[1])
    wait(for: [completed], timeout: 2)
    XCTAssertEqual(storedMetadata?.origin, 2)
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
    var controller: IOSCredentialPrompt!
    var mismatchSignals = 0
    let committer = IOSMultiWalletRecoveryCommitter(
      storageOwner: owner,
      worker: DispatchQueue(label: "multi-wallet-recovery-confirm-mismatch"),
      presentPIN: { purpose, feedback, method, completion in
        controller = IOSCredentialPrompt(
          purpose: purpose, feedback: feedback, completion: completion)
        controller.testPhaseChanged = { purpose, feedback in
          if purpose == .confirm { confirmation.fulfill() }
          if feedback == .confirmationMismatch {
            mismatchSignals += 1; mismatch.fulfill()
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
    XCTAssertEqual(controller.testPurpose, .set)
    XCTAssertEqual(controller.testFeedback, .confirmationMismatch)
    attachIfNeeded(controller)
    let mismatchPeer = try CredentialProtocolTestClient.forPrompt(controller)
    XCTAssertEqual(mismatchPeer.lastChallenge?["purpose"] as? String, "set")
    XCTAssertEqual(mismatchPeer.lastChallenge?["feedback"] as? String, "confirmationMismatch")

    committer.cancelRecovery { _ in cleanup.fulfill() }
    wait(for: [cleanup], timeout: 2)
  }

  func testRecoveryConfirmBackResumesFreshChildWithoutConsumingDraft() throws {
    let gate = IOSVaultStorageGate()
    let owner = try gate.reserveOwner()
    defer { owner.close() }
    let presented = expectation(description: "first PIN child presented")
    let confirmOne = expectation(description: "first confirmation phase")
    let returnedToSet = expectation(description: "confirmation Back returned to Set")
    let confirmTwo = expectation(description: "second confirmation phase")
    let completed = expectation(description: "recovery completed after phase reversal")
    var controller: IOSCredentialPrompt!
    var phaseEvents: [IOSWalletPINPurpose] = []
    var additions = 0
    let committer = IOSMultiWalletRecoveryCommitter(
      storageOwner: owner,
      worker: DispatchQueue(label: "multi-wallet-recovery-confirm-back"),
      presentPIN: { purpose, feedback, method, completion in
        controller = IOSCredentialPrompt(
          purpose: purpose, feedback: feedback, completion: completion)
        controller.testPhaseChanged = { purpose, _ in
          phaseEvents.append(purpose)
          switch phaseEvents.count {
          case 1: confirmOne.fulfill()
          case 2: confirmTwo.fulfill()
          default: XCTFail("Unexpected PIN phase: \(purpose)")
          }
        }
        if phaseEvents.isEmpty { presented.fulfill() } else { returnedToSet.fulfill() }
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
    XCTAssertEqual(controller.testPurpose, .confirm)
    let exactController = ObjectIdentifier(controller)
    XCTAssertTrue(committer.rewindCredentialConfirmation())
    try committer.resumeSetupCredential()
    wait(for: [returnedToSet], timeout: 1)
    XCTAssertNotEqual(ObjectIdentifier(controller), exactController)
    XCTAssertEqual(controller.testPurpose, .set)
    XCTAssertEqual(phaseEvents, [.confirm])
    XCTAssertEqual(additions, 0)
    XCTAssertThrowsError(try gate.reserveRemoval()) { XCTAssertEqual($0 as? IOSVaultFailure, .busy) }

    enter([6, 5, 4, 3, 2, 1], in: controller)
    wait(for: [confirmTwo], timeout: 1)
    enter([6, 5, 4, 3, 2, 1], in: controller)
    wait(for: [completed], timeout: 2)
    XCTAssertEqual(additions, 1)
  }

  func testRecoveryCredentialReleaseDoesNotCloseNativeParentDuringDraftCleanup() throws {
    let gate = IOSVaultStorageGate()
    let owner = try gate.reserveOwner()
    defer { owner.close() }
    let ready = expectation(description: "recovery PIN ready")
    let confirm = expectation(description: "recovery confirm ready")
    let accepted = expectation(description: "accepted draft result scheduled")
    let held = expectation(description: "parent owns the still-concealed child during cleanup")
    let finished = expectation(description: "parent closes the entire native presentation")
    let worker = DispatchQueue(label: "recovery-one-return-cover")
    var paused = false
    defer { if paused { worker.resume() } }
    var pin: IOSCredentialPrompt!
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
        pin = IOSCredentialPrompt(purpose: purpose, feedback: feedback, completion: completion)
        pin.testPhaseChanged = { next, _ in if next == .confirm { confirm.fulfill() } }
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
    attachIfNeeded(pin)
    let peer = try CredentialProtocolTestClient.forPrompt(pin)
    XCTAssertTrue(peer.active)
    enter([1, 2, 3, 4, 5, 6], in: pin)
    wait(for: [confirm], timeout: 1)
    enter([1, 2, 3, 4, 5, 6], in: pin)
    wait(for: [accepted], timeout: 1)
    XCTAssertFalse(pin.isCurrent, "Settled input cannot be reused while the native parent retains cleanup")
    XCTAssertNil(parent.presentedViewController, "Shared credentials create no UIKit editor child")
    XCTAssertThrowsError(try gate.reserveRemoval()) { XCTAssertEqual($0 as? IOSVaultFailure, .busy) }
    XCTAssertTrue(root.presentedViewController === parent)
    held.fulfill()
    wait(for: [held], timeout: 1)
    worker.resume()
    paused = false
    wait(for: [finished], timeout: 2)
    XCTAssertFalse(peer.owner.hasPrivateWork)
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
    var controller: IOSCredentialPrompt!
    var phaseEvents: [IOSWalletPINPurpose] = []
    var aborts = 0
    let committer = IOSMultiWalletRecoveryCommitter(
      storageOwner: owner,
      worker: DispatchQueue(label: "multi-wallet-recovery-worker-back"),
      presentPIN: { purpose, feedback, method, completion in
        controller = IOSCredentialPrompt(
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
    let peer = try CredentialProtocolTestClient.forPrompt(controller)
    XCTAssertEqual(peer.action(.back), .denied)
    XCTAssertThrowsError(try gate.reserveRemoval()) { XCTAssertEqual($0 as? IOSVaultFailure, .busy) }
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
    var controller: IOSCredentialPrompt!
    var aborts = 0
    var locks = 0
    var token = VaultNativeToken()
    withUnsafeMutableBytes(of: &token) { $0[0] = 1 }
    let expectedToken = withUnsafeBytes(of: token) { Data($0) }
    let committer = IOSMultiWalletRecoveryCommitter(
      storageOwner: owner, worker: DispatchQueue(label: "recovery-current-cancel"),
      presentPIN: { purpose, feedback, method, completion in
        controller = IOSCredentialPrompt(purpose: purpose, feedback: feedback, completion: completion)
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
    var controller: IOSCredentialPrompt!
    var presentations = 0, commits = 0, aborts = 0, locks = 0
    let committer = IOSMultiWalletRecoveryCommitter(
      storageOwner: owner, worker: DispatchQueue(label: "recovery-current-precommit"),
      presentPIN: { purpose, feedback, _, completion in
        presentations += 1
        controller = IOSCredentialPrompt(purpose: purpose, feedback: feedback, completion: completion)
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
    XCTAssertFalse(try CredentialProtocolTestClient.forPrompt(controller).owner.hasPrivateWork)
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
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: coordinator, admission: admission, testMultiWallet: store)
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
      name: "Stale editor", avatar: 4,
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
      name: "Uncertain rename", avatar: 2, expectedSession: session,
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

  func testSigningPolicyUpdateFencesStaleReadAndAcknowledgesVerifiedWrite() throws {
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
    try biometrics.setSigningPolicy(.credentialThenBiometrics, identity: identity, current: { current })
    XCTAssertFalse(current)
    XCTAssertEqual(updates, 1)
    XCTAssertEqual(try IOSVaultBiometrics.BindingRecord.decode(stored).signingPolicy, .credentialThenBiometrics,
      "The acknowledgement must match the completed Keychain update")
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
    var authorization = Data()
    defer { authorization.resetBytes(in: authorization.startIndex..<authorization.endIndex) }
    if target == 2 {
      var challenge = binding.withBytes { vault_network_authorization_begin($0.baseAddress, $0.count) }
      defer { withUnsafeMutableBytes(of: &challenge.token) { IOSSharedSpendBytes.erase($0) } }
      XCTAssertEqual(challenge.status, 0)
      authorization = withUnsafeBytes(of: challenge.token) { Data($0) }
      let credential = IOSWalletPIN()
      defer { credential.erase() }
      [UInt8(1), 2, 3, 4, 5, 6].forEach { _ = credential.append($0) }
      let verified = try store.verifySelectedOperation(pin: credential, lease: authorization, purpose: .networkSwitch,
        selectedSession: store.selectionSession(), policy: .credential,
        deadline: IOSMonotonicClock.now() + 120, current: { true })
      XCTAssertEqual(verified.outcome, .ok)
    }
    let pending = binding.withBytes { generation in
      authorization.withUnsafeBytes { proof in
        vault_network_switch_begin(target, generation.baseAddress, generation.count,
          proof.isEmpty ? nil : proof.bindMemory(to: UInt8.self).baseAddress, proof.count)
      }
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

  #endif
}
