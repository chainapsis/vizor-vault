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

/// Test-only observer of one installed temporary Rust vault area.
final class TestWalletFiles {
  struct Snapshot: Equatable {
    let document: Data?
    let counter: Data?
  }
  static let documentBytes = Int(VAULT_LIMIT_WALLET_DOCUMENT_BYTES)
  static let counterBytes = Int(VAULT_LIMIT_WALLET_COUNTER_BYTES)
  let directory: URL

  init(directory: URL) {
    self.directory = directory
    _ = vault_test_reset_vault_storage()
    var path = Array(directory.path.utf8)
    var protection = VaultStorageProtection(
      context: nil, apply: iosPolicyProtectionApply, verify: iosPolicyProtectionVerify)
    let status = path.withUnsafeBufferPointer { buffer in
      withUnsafePointer(to: &protection) {
        vault_storage_install(VAULT_STORAGE_AREA_VAULT, buffer.baseAddress, buffer.count, $0)
      }
    }
    precondition(status == 0 || status == UInt32(VAULT_STATUS_PENDING), "vault test install \(status)")
    IOSWalletStorage.shared.testMarkInstalled()
  }

  static func snapshot(in directory: URL) throws -> Snapshot {
    func read(_ name: String) throws -> Data? {
      let url = directory.appendingPathComponent(name)
      return FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
    }
    return Snapshot(document: try read("wallets.bin"), counter: try read("attempts.bin"))
  }

  func snapshot() throws -> Snapshot { try Self.snapshot(in: directory) }

  func startupHint() throws -> Bool {
    let reply = try IOSWalletNative.documentHint()
    defer { reply.close() }
    guard reply.outcome == IOSWalletOutcome.ok.rawValue, reply.extraCount == 1 else {
      if reply.outcome == IOSWalletOutcome.storage.rawValue { throw IOSVaultFailure.storage }
      throw IOSVaultFailure.corrupt
    }
    return try reply.withExtra { bytes in
      guard bytes[0] <= 1 else { throw IOSVaultFailure.corrupt }
      return bytes[0] == 1
    }
  }
}

private final class TestWalletStorageMap {
  static let lock = NSLock()
  static var files: [ObjectIdentifier: TestWalletFiles] = [:]
  static func set(_ store: IOSMultiWalletStore, _ value: TestWalletFiles) {
    lock.lock(); files[ObjectIdentifier(store)] = value; lock.unlock()
  }
  static func get(_ store: IOSMultiWalletStore) -> TestWalletFiles? {
    lock.lock(); defer { lock.unlock() }; return files[ObjectIdentifier(store)]
  }
}

extension IOSMultiWalletStore {
  var files: TestWalletFiles {
    guard let files = TestWalletStorageMap.get(self) else {
      preconditionFailure("Test store must be constructed with TestWalletFiles")
    }
    return files
  }

  convenience init(
    files: TestWalletFiles,
    roots: IOSWalletRootStore = IOSWalletRootStore(),
    clock: @escaping () throws -> Data = IOSWalletNative.clock,
    monotonicNow: @escaping () -> TimeInterval = IOSMonotonicClock.now,
    authenticateBiometricEnrollment: ((
      IOSWalletCredentialIdentity, @escaping () -> Bool
    ) throws -> Bool)? = nil,
    signingPolicyReader: @escaping (IOSWalletCredentialIdentity) throws -> IOSSigningAuthorizationPolicy = {
      try IOSVaultBiometrics.shared.signingPolicy($0)
    },
    bindBiometricEnrollment: @escaping (
      IOSVaultBiometrics.PendingEnrollment, IOSWalletCredentialIdentity, () -> Bool
    ) throws -> Void = {
      try IOSVaultBiometrics.shared.bind($0, to: $1, current: $2)
    },
    retireBiometricEnrollment: @escaping (IOSWalletCredentialIdentity) throws -> Void = {
      try IOSVaultBiometrics.shared.retire($0)
    },
    ensureSecurityLog: @escaping () -> Bool = {
      IOSWalletSecurityLog.shared.ensureInstalled()
    }
  ) {
    self.init(
      roots: roots, clock: clock, monotonicNow: monotonicNow,
      authenticateBiometricEnrollment: authenticateBiometricEnrollment,
      signingPolicyReader: signingPolicyReader,
      bindBiometricEnrollment: bindBiometricEnrollment,
      retireBiometricEnrollment: retireBiometricEnrollment,
      ensureSecurityLog: ensureSecurityLog)
    TestWalletStorageMap.set(self, files)
  }
}

final class MultiWalletTests: XCTestCase {
  func testDisplayProjectionDecodesTheFieldsRustValidated() throws {
    let valid = Array("3BBB E910".utf8) + [UInt8(15)] + Array("Calm Owl".utf8)
    let value = try valid.withUnsafeBufferPointer(IOSMultiWalletStore.decodeDisplayIdentity)
    XCTAssertEqual(value.shortId, "3BBB E910")
    XCTAssertEqual(value.avatar, 15)
    XCTAssertEqual(value.name, "Calm Owl")
    for bytes in [Array(valid.prefix(10)), Array(valid.prefix(10)) + [0xff]] {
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
  private var defaultStorageDirectory: URL?

  override func setUp() {
    super.setUp()
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-default-\(UUID().uuidString)", isDirectory: true)
    defaultStorageDirectory = directory
    resetTestAutoLock()
    _ = files(directory)
  }

  override func tearDown() {
    testWindows.forEach {
      $0.isHidden = true
      $0.rootViewController = nil
    }
    testWindows.removeAll()
    IOSWalletNative.testReplyHook = nil
    if let directory = defaultStorageDirectory {
      try? FileManager.default.removeItem(at: directory)
    }
    defaultStorageDirectory = nil
    super.tearDown()
  }

  /// The Simulator does not expose NSFileProtectionKey. Keep production
  /// verification unchanged while still exercising real modes and backup flags.
  private func files(
    _ directory: URL, actualFullSync: Bool = false, unprotected: String? = nil
  ) -> TestWalletFiles {
    TestWalletFiles(directory: directory)
  }

  @discardableResult
  private func installSyntheticRoot(_ store: IOSMultiWalletStore) throws -> Data {
    let generated = try IOSWalletNative.generateRoot()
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
    let generated = try IOSWalletNative.generateRoot()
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
      let generated = try IOSWalletNative.generateRoot()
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
    let generated = try IOSWalletNative.generateRoot()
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
    let generated = try IOSWalletNative.generateRoot()
    defer { generated.close() }
    _ = try roots.add(generated)

    XCTAssertTrue(try roots.present())
    let checked = try roots.withFreshRoot { root in
      try IOSWalletNative.validate(root: root, clock: Data())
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


  private func onMain<T>(_ body: () -> T) -> T {
    if Thread.isMainThread { return body() }
    return DispatchQueue.main.sync(execute: body)
  }



  @discardableResult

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
    Data([origin]) + Data("2026-11".utf8)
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
  ) throws -> (IOSMultiWalletStore, TestWalletFiles, URL) {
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
      XCTAssertTrue(bridge.selectedAuthorizationIsCurrent(ticket, selectedSession: session))
      bridge.willResignActive()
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

  func testNumberedNativePINNameUsesVault() {
    AppLanguageChoice.current = .english
    defer { AppLanguageChoice.current = .system }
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
    for purpose: IOSSelectedReauthorizationPurpose in [.pqAccountQr, .signingRoundFinish] {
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








  // Removed testUnlockBiometricCancellationReturnsToFreshCredentialsWithoutCompletingFlow
  // and testUnlockBiometricUnavailabilityReturnsToFreshCredentialsWithoutCompletingFlow:
  // unlock biometric retry feedback is now owned by Rust (`operation.rs:biometric_done_inner`).
  // Equivalent proofs: RustCredentialUnlockTests.testUnlockBiometricLifecyclePairDoesNotReRunAndCancelReturnsToPrompt
  // and Rust `crates/vizor-vault-mobile/src/wallet_api/tests/credential.rs`.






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

  /// With state saving on, iOS relaunches into the last app snapshot, which the
  /// screenshot shield leaves blank, instead of the launch screen.
  func testRelaunchUsesTheLaunchScreenInsteadOfASavedSnapshot() {
    onMain {
      let app = UIApplication.shared
      XCTAssertEqual(app.delegate?.application?(app,
        shouldSaveSecureApplicationState: NSKeyedArchiver(requiringSecureCoding: true)), false)
    }
  }

  /// The launch screen hands over to the privacy cover. A different size or
  /// place would make the mark jump or dim while one fades over the other.
  func testLaunchStoryboardShowsTheCoverMark() {
    onMain {
      let launch = UIStoryboard(name: "LaunchScreen", bundle: .main)
        .instantiateInitialViewController()!
      launch.loadViewIfNeeded()
      let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 812))
      launch.view.frame = window.bounds
      launch.view.layoutIfNeeded()
      IOSScanPreviewHost.installPrivacyCover(in: window)
      let cover = window.viewWithTag(IOSScanPreviewHost.privacyCoverTag)
      cover?.layoutIfNeeded()
      guard let launchMark = launch.view.subviews.compactMap({ $0 as? UIImageView }).first,
            let coverMark = cover?.subviews.compactMap({ $0 as? UIImageView }).first else {
        XCTFail("The launch screen and the cover must both show the mark"); return
      }
      XCTAssertEqual(launchMark.image?.size, CGSize(width: 88, height: 88))
      XCTAssertEqual(launchMark.frame, coverMark.frame)
    }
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
    let previousDelay = bridge.testAutoLockDelay()
    bridge.testSetAutoLockDelay(0)
    addTeardownBlock { bridge.testSetAutoLockDelay(previousDelay) }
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

  func testLifecycleLockClosesAdmissionAndCoverWithoutWaitingForAHeldRustWorker() {
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(admission: admission)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() },
      testVault: coordinator, admission: admission, testPresentationSafe: { true })
    let messenger = NativeBridgeTestMessenger()
    let releaseWorker = DispatchSemaphore(value: 0)
    defer { releaseWorker.signal() }
    let blocked = expectation(description: "Rust worker held before the lifecycle Lock")
    let finished = expectation(description: "lifecycle executor drained")
    onMain {
      messenger.configure(bridge, presenter: nil)
      bridge.didBecomeActive()
      NativeBridgeTestMessenger.resumeReadiness(for: bridge)
      bridge.testMultiWalletBackgroundLockDidFinish = { finished.fulfill() }
      bridge.testEnqueueRustWork {
        blocked.fulfill()
        XCTAssertEqual(releaseWorker.wait(timeout: .now() + 5), .success)
      }
    }
    wait(for: [blocked], timeout: 1)
    let rejected = expectation(description: "inventory admission rejected before the drain starts")
    onMain {
      bridge.testRequestLifecycleLock()
      bridge.didBecomeActive()
      XCTAssertTrue(bridge.testMultiWalletBackgroundLockIsPending,
        "Rust must fence in the report, not behind the held worker")
      XCTAssertTrue(bridge.requiresPrivacyCover)
      messenger.call("vaultInventory", arguments: nil) { result in
        XCTAssertEqual((result as? FlutterError)?.code, "vault_inactive")
        rejected.fulfill()
      }
    }
    wait(for: [rejected], timeout: 1)
    releaseWorker.signal()
    wait(for: [finished], timeout: 2)
    onMain { XCTAssertFalse(bridge.testMultiWalletBackgroundLockIsPending) }
  }

  func testQueuedLifecycleLockStillRunsAfterANewerUserLockIsRefusedBeforeAdmission() throws {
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
    waitForVaultCondition(timeout: 3) {
      var idle = false
      self.onMain {
        idle = !coordinator.isBusy && !gate.hasObservations && gate.currentOwner == nil &&
          !gate.removalPending && !gate.hasCleanupFault &&
          !bridge.testMultiWalletBackgroundLockIsPending && !bridge.testBackgroundLockIsInFlight
      }
      return idle
    }
    let finished = expectation(description: "lifecycle executor completes despite the refused user request")
    var backgroundAttempts = 0
    let observation = try gate.acquireObservation()
    defer { observation.close() }
    var refused: Any?
    onMain {
      bridge.testMultiWalletBackgroundLock = { backgroundAttempts += 1 }
      bridge.testMultiWalletBackgroundLockDidFinish = { finished.fulfill() }
      bridge.testRequestLifecycleLock()
      messenger.call("lockVaultWallet", arguments: ["version": 1]) { refused = $0 }
      XCTAssertEqual((refused as? FlutterError)?.code, "vault_busy")
      observation.close()
    }
    wait(for: [finished], timeout: 2)
    onMain {
      // The user's own Lock below settles too. This hook counts only the first.
      bridge.testMultiWalletBackgroundLockDidFinish = nil
      XCTAssertEqual(backgroundAttempts, 1,
        "A never-admitted user request cannot suppress the queued lifecycle executor")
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
      let verified = try VaultTests.rustAuthorizeSelected(
        store: store, kind: VAULT_CREDENTIAL_KIND_NETWORK_SWITCH,
        material: authorization, pin: credential, policy: .credential,
        verificationOnly: true)
      XCTAssertTrue(verified.isEmpty)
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

  // MARK: Approved lost-wallet rule and native settlement bytes

  private func makePersistenceDirectory(_ label: String) -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-wallet-\(label)-\(UUID().uuidString)", isDirectory: true)
  }

  func testInterruptedFirstSetupWithoutCounterResumesExistingKeychainRoot() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = makePersistenceDirectory("interrupted-first-setup")
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = MultiWalletRoot64Keychain()
    let store = IOSMultiWalletStore(
      files: files(directory), roots: IOSWalletRootStore(keychain: keychain))
    let generated = try IOSWalletNative.generateRoot()
    defer { generated.close() }
    XCTAssertEqual(generated.outcome, IOSWalletOutcome.ok.rawValue)
    _ = try store.roots.add(generated)
    let preservedRoot = try XCTUnwrap(keychain.root)
    XCTAssertNil(try TestWalletFiles.snapshot(in: directory).counter)
    XCTAssertNil(try TestWalletFiles.snapshot(in: directory).document)
    XCTAssertEqual(try store.state(), .rootOnly)
    XCTAssertEqual(store.observation().state, .empty)
    XCTAssertNoThrow(try store.prepareEmptyStore())
    XCTAssertEqual(try store.state(), .both)
    XCTAssertEqual(keychain.root, preservedRoot)
    XCTAssertNotNil(try TestWalletFiles.snapshot(in: directory).document)
  }

  func testLostDocumentWithRootAndCounterIsMissingAndRefusesSetupWithoutMutation() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = makePersistenceDirectory("lost-document")
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = MultiWalletRoot64Keychain()
    let store = IOSMultiWalletStore(
      files: files(directory), roots: IOSWalletRootStore(keychain: keychain))
    try store.prepareEmptyStore()
    assertOK(try addPublicWallet(to: store, pin: pin([1, 2, 3, 4, 5, 6]), origin: 2))
    try store.lock()
    let preservedRoot = try XCTUnwrap(keychain.root)
    let before = try TestWalletFiles.snapshot(in: directory)
    let counter = try XCTUnwrap(before.counter)
    try FileManager.default.removeItem(at: directory.appendingPathComponent("wallets.bin"))
    XCTAssertEqual(try store.state(), .custodyMissing)
    let observation = store.observation()
    XCTAssertEqual(observation.state, .missing)
    XCTAssertEqual(observation.issue, .keychainMissing)
    XCTAssertEqual(observation.recoveryEligible, false)
    XCTAssertThrowsError(try store.prepareEmptyStore()) {
      XCTAssertEqual($0 as? IOSVaultFailure, .custodyMissing)
    }
    let generated = try IOSWalletNative.generateRoot()
    defer { generated.close() }
    XCTAssertNotEqual(generated.outcome, IOSWalletOutcome.ok.rawValue,
      "Command 0 must refuse setup while the lost document's counter survives")
    XCTAssertEqual(keychain.root, preservedRoot)
    XCTAssertEqual(try TestWalletFiles.snapshot(in: directory).counter, counter)
    XCTAssertNil(try TestWalletFiles.snapshot(in: directory).document)
    XCTAssertEqual(store.observation().state, .missing)
    XCTAssertEqual(keychain.deleteCount, 0)
  }

  func testKeychainRootWithoutDocumentOrJournalReinstallContinuesSetup() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = makePersistenceDirectory("reinstall-root")
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = MultiWalletRoot64Keychain()
    let oldStore = IOSMultiWalletStore(
      files: files(directory), roots: IOSWalletRootStore(keychain: keychain))
    try oldStore.prepareEmptyStore()
    assertOK(try addPublicWallet(to: oldStore, pin: pin([1, 2, 3, 4, 5, 6]), origin: 2))
    let oldIdentity = try oldStore.selectedCredentialIdentity()
    let preservedRoot = try XCTUnwrap(keychain.root)

    // Simulate an old biometric record surviving the app reinstall alongside
    // the external Keychain root. The new setup uses a new wallet identity and
    // must neither need nor delete the old record.
    let markerService = "com.keplr.vizor.vault.biometric.marker.v1"
    let oldAccount = oldIdentity.walletID.map { String(format: "%02x", $0) }.joined()
    let markerQuery: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: markerService,
      kSecAttrAccount as String: oldAccount,
      kSecAttrSynchronizable as String: false,
    ]
    var marker = markerQuery
    marker[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    marker[kSecValueData as String] = try IOSVaultBiometrics.BindingRecord(
      domainState: Data(repeating: 0xA5, count: 32),
      signingPolicy: .credentialThenBiometrics).encoded()
    let markerAdded = SecItemAdd(marker as CFDictionary, nil)
    XCTAssertEqual(markerAdded, errSecSuccess)
    defer { _ = SecItemDelete(markerQuery as CFDictionary) }
    XCTAssertTrue(try IOSVaultBiometrics.shared.isEnabled(oldIdentity))

    // A real reinstall starts a fresh process with no selected wallet; lock the
    // old process before removing the whole vault directory.
    try oldStore.lockUntilSettled()
    try FileManager.default.removeItem(at: directory)
    let reinstalled = IOSMultiWalletStore(
      files: files(directory), roots: IOSWalletRootStore(keychain: keychain))
    XCTAssertNil(try TestWalletFiles.snapshot(in: directory).document)
    XCTAssertNil(try TestWalletFiles.snapshot(in: directory).counter)
    XCTAssertEqual(try reinstalled.state(), .rootOnly)
    XCTAssertEqual(reinstalled.observation().state, .empty)
    XCTAssertNoThrow(try reinstalled.prepareEmptyStore())
    XCTAssertEqual(keychain.root, preservedRoot)
    XCTAssertEqual(try reinstalled.state(), .both)
    assertOK(try addPublicWallet(to: reinstalled, pin: pin([6, 5, 4, 3, 2, 1]), origin: 2))
    XCTAssertNotEqual(try reinstalled.selectedCredentialIdentity(), oldIdentity)
    XCTAssertEqual(keychain.root, preservedRoot)
    XCTAssertEqual(keychain.deleteCount, 0)
    XCTAssertTrue(try IOSVaultBiometrics.shared.isEnabled(oldIdentity),
      "Reinstall setup must not delete the unrelated surviving biometric record")
  }

  func testShortKeychainRootPreservesEmptyDocumentDuringObservation() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = makePersistenceDirectory("short-root")
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = MultiWalletRoot64Keychain()
    let store = IOSMultiWalletStore(
      files: files(directory), roots: IOSWalletRootStore(keychain: keychain))
    try store.prepareEmptyStore()
    keychain.protectedReadPrefixLength = 63
    keychain.resetMetrics()
    let before = try TestWalletFiles.snapshot(in: directory)
    let root = keychain.root
    let observed = store.observation()
    XCTAssertEqual(observed.state, .unavailable)
    XCTAssertEqual(observed.issue, .keychainCorrupt)
    XCTAssertEqual(keychain.protectedCopyCount, 1)
    XCTAssertEqual(keychain.deleteCount, 0)
    XCTAssertEqual(keychain.root, root)
    XCTAssertEqual(try TestWalletFiles.snapshot(in: directory), before)
    XCTAssertTrue(keychain.allCopiesForbidAuthenticationUI)
  }



  func testReleaseAcceptsOnlyProvenSettlementsAndLocksOnUncertainOrMissingByte() throws {
    let token = Data(repeating: 0x5A, count: 32)
    let store = IOSMultiWalletStore()
    for byte: UInt8 in [0, 1, 3] {
      var locks = 0
      IOSWalletNative.testReplyHook = { command, real in
        if command == 6 { locks += 1 }
        if command == 10 {
          return try IOSWalletReply(
            outcome: IOSWalletOutcome.ok.rawValue, extra: Data([byte]))
        }
        return try real()
      }
      defer { IOSWalletNative.testReplyHook = nil }
      XCTAssertNoThrow(try store.release(token), "settlement byte \(byte)")
      XCTAssertEqual(locks, 0, "release byte \(byte) must not lock")
    }
    for byte: UInt8? in [2, nil] {
      var locks = 0
      IOSWalletNative.testReplyHook = { command, real in
        if command == 6 { locks += 1 }
        if command == 10 {
          return try IOSWalletReply(
            outcome: IOSWalletOutcome.ok.rawValue,
            extra: byte.map { Data([$0]) } ?? Data())
        }
        return try real()
      }
      defer { IOSWalletNative.testReplyHook = nil }
      XCTAssertThrowsError(try store.release(token)) {
        XCTAssertEqual($0 as? IOSVaultFailure, .storage, "settlement byte \(String(describing: byte))")
      }
      XCTAssertGreaterThan(locks, 0)
    }
  }

  func testCancelChangeReturnsExactByteOrNilAndNeverTreatsOutcomeFailureAsProof() throws {
    let token = Data(repeating: 0x6B, count: 32)
    let store = IOSMultiWalletStore()
    let cases: [(String, IOSWalletOutcome, Data, IOSWalletSettlement?)] = [
      ("unchanged", .ok, Data([0]), .unchanged),
      ("changed", .ok, Data([1]), .committedChanged),
      ("uncertain", .ok, Data([2]), .uncertain),
      ("unknown", .ok, Data([3]), .unknown),
      ("missing", .ok, Data(), nil),
      ("stale-with-changed", .stale, Data([1]), nil),
      ("storage-with-unchanged", .storage, Data([0]), nil),
    ]
    for (label, outcome, extra, expected) in cases {
      IOSWalletNative.testReplyHook = { command, real in
        if command == 10 {
          return try IOSWalletReply(outcome: outcome.rawValue, extra: extra)
        }
        return try real()
      }
      defer { IOSWalletNative.testReplyHook = nil }
      XCTAssertEqual(store.cancelChange(token), expected, label)
    }
  }




  func testKeychainObservationErrorsNeverCountAsAbsentAndRecover() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    for status: OSStatus in [errSecNotAvailable, errSecInteractionNotAllowed] {
      let expectedIssue: IOSVaultInspectionIssue =
        status == errSecInteractionNotAllowed ? .interactionRequired : .keychainUnavailable
      for state in ["absent", "rootOnly", "empty", "occupied"] {
      let directory = makePersistenceDirectory("keychain-error-\(state)-\(status)")
      defer { try? FileManager.default.removeItem(at: directory) }
      let keychain = MultiWalletRoot64Keychain()
      let store = IOSMultiWalletStore(
        files: files(directory), roots: IOSWalletRootStore(keychain: keychain),
        authenticateBiometricEnrollment: { _, _ in false },
        retireBiometricEnrollment: { _ in })
      switch state {
      case "absent": break
      case "rootOnly":
        let generated = try IOSWalletNative.generateRoot()
        defer { generated.close() }
        _ = try store.roots.add(generated)
      case "empty":
        try store.prepareEmptyStore()
      case "occupied":
        try store.prepareEmptyStore()
        assertOK(try addPublicWallet(to: store, pin: pin([1, 2, 3, 4, 5, 6]), origin: 2))
      default: XCTFail("unknown state")
      }
      let before = try TestWalletFiles.snapshot(in: directory)
      let root = keychain.root
      keychain.resetMetrics()
      if root == nil { keychain.preflightCopyFailure = status }
      else { keychain.copyFailure = status }
      XCTAssertThrowsError(try store.state(), "\(state) status \(status)")
      let observed = store.observation()
      XCTAssertEqual(observed.state, .unavailable, "\(state) status \(status)")
      XCTAssertEqual(observed.issue, expectedIssue, "\(state) status \(status)")
      XCTAssertEqual(keychain.deleteCount, 0, "\(state) status \(status)")
      XCTAssertEqual(keychain.root, root, "\(state) status \(status)")
      XCTAssertEqual(try TestWalletFiles.snapshot(in: directory), before, "\(state) status \(status)")
      XCTAssertTrue(keychain.allCopiesForbidAuthenticationUI, "\(state) status \(status)")
      keychain.preflightCopyFailure = nil
      keychain.copyFailure = nil
      switch state {
      case "occupied": XCTAssertEqual(store.observation().state, .locked)
      default: XCTAssertEqual(store.observation().state, .empty)
      }
      try? store.lockUntilSettled()
      }
    }
  }

  func testOccupiedInventoryReadsNoRootBytes() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = makePersistenceDirectory("occupied-inventory")
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = MultiWalletRoot64Keychain()
    let store = IOSMultiWalletStore(
      files: files(directory), roots: IOSWalletRootStore(keychain: keychain),
      authenticateBiometricEnrollment: { _, _ in false },
      retireBiometricEnrollment: { _ in })
    try store.prepareEmptyStore()
    assertOK(try addPublicWallet(to: store, pin: pin([1, 2, 3, 4, 5, 6]), origin: 2))
    keychain.resetMetrics()
    keychain.protectedCopyFailure = errSecNotAvailable
    XCTAssertEqual(store.observation().state, .locked)
    XCTAssertEqual(keychain.protectedCopyCount, 0)
    XCTAssertEqual(keychain.deleteCount, 0)
    XCTAssertTrue(keychain.allCopiesForbidAuthenticationUI)
  }

  func testPublicCapacityReadsNoRootBytesChangesNothingAndFailsClosed() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = makePersistenceDirectory("public-capacity")
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = MultiWalletRoot64Keychain()
    let store = IOSMultiWalletStore(
      files: files(directory), roots: IOSWalletRootStore(keychain: keychain),
      authenticateBiometricEnrollment: { _, _ in false },
      retireBiometricEnrollment: { _ in })
    // Empty process storage and prepared empty document.
    keychain.resetMetrics()
    XCTAssertFalse(try store.capacityReached())
    XCTAssertEqual(keychain.protectedCopyCount, 0)
    try store.prepareEmptyStore()
    keychain.resetMetrics()
    let beforeEmpty = try TestWalletFiles.snapshot(in: directory)
    let root = keychain.root
    XCTAssertFalse(try store.capacityReached())
    XCTAssertEqual(keychain.protectedCopyCount, 0)
    XCTAssertEqual(keychain.deleteCount, 0)
    XCTAssertEqual(keychain.root, root)
    XCTAssertEqual(try TestWalletFiles.snapshot(in: directory), beforeEmpty)
    // Fill all five slots through the real store; capacity changes nothing and
    // never reads root bytes.
    let pins: [[UInt8]] = [
      [1, 2, 3, 4, 5, 6], [2, 3, 4, 5, 6, 7], [3, 4, 5, 6, 7, 8],
      [4, 5, 6, 7, 8, 9], [5, 6, 7, 8, 9, 0],
    ]
    for (index, digits) in pins.enumerated() {
      if index > 0 {
        try store.beginAdditionTransfer(current: { true })
        try store.claimAdditionRecovery()
      }
      assertOK(try addPublicWallet(to: store, pin: pin(digits), origin: 2))
    }
    keychain.resetMetrics()
    let beforeFull = try TestWalletFiles.snapshot(in: directory)
    let rootBeforeFull = keychain.root
    XCTAssertTrue(try store.capacityReached())
    XCTAssertEqual(keychain.protectedCopyCount, 0)
    XCTAssertEqual(keychain.deleteCount, 0)
    XCTAssertEqual(keychain.root, rootBeforeFull)
    XCTAssertEqual(try TestWalletFiles.snapshot(in: directory), beforeFull)
    // Unavailable Keychain and corrupt observation fail closed.
    keychain.copyFailure = errSecNotAvailable
    XCTAssertThrowsError(try store.capacityReached()) {
      XCTAssertEqual($0 as? IOSVaultFailure, .unavailable)
    }
    keychain.copyFailure = nil
    try Data([0x01]).write(to: directory.appendingPathComponent("root.prepare"), options: .atomic)
    XCTAssertThrowsError(try store.capacityReached()) {
      XCTAssertEqual($0 as? IOSVaultFailure, .custodyCorrupt)
    }
  }

  func testFailedFullSyncFailsClosedWithoutFallback() throws {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    defer { XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue) }
    let directory = makePersistenceDirectory("full-sync-failure")
    defer { try? FileManager.default.removeItem(at: directory) }
    let keychain = MultiWalletRoot64Keychain()
    let store = IOSMultiWalletStore(
      files: files(directory), roots: IOSWalletRootStore(keychain: keychain))
    XCTAssertEqual(vault_test_fail_next_file_sync(), 0)
    XCTAssertThrowsError(try store.prepareEmptyStore()) {
      XCTAssertEqual($0 as? IOSVaultFailure, .storage)
    }
    // The first synced write is command 0's root journal, so the failed sync
    // leaves no Keychain root, journal, document or counter, and a retry starts
    // setup from absent without falling back to fsync.
    XCTAssertNil(keychain.root)
    XCTAssertFalse(FileManager.default.fileExists(
      atPath: directory.appendingPathComponent("root.prepare").path))
    XCTAssertNil(try TestWalletFiles.snapshot(in: directory).document)
    XCTAssertNil(try TestWalletFiles.snapshot(in: directory).counter)
    XCTAssertEqual(try store.state(), .absent)
    XCTAssertNoThrow(try store.prepareEmptyStore())
    XCTAssertEqual(try store.state(), .both)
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

extension IOSMultiWalletStore {
  func addDraft(
    pin: IOSWalletPIN, draftToken: VaultNativeToken, answers: IOSVaultAnswers,
    metadata: Data, current: @escaping () -> Bool
  ) throws -> IOSWalletAttemptResult {
    let checked = try authorizeDraftPIN(pin, interactiveSetup: false, current: current)
    guard checked.outcome == .ok else { return checked }
    var stagedToken = Data()
    var identity: IOSWalletCredentialIdentity?
    try readRootRecordForRust { root in
      guard current() else { throw IOSVaultFailure.cancelled }
      let staged = try answers.withDraftAnswers { answerBytes in
        try withUnsafeBytes(of: draftToken) { raw in
          let draftPtr = UnsafeBufferPointer(rebasing: raw.bindMemory(to: UInt8.self).prefix(32))
          return try IOSWalletNative.stageDraft(
            root: root, answers: answerBytes, draft: draftPtr,
            checked: checked.continuation, metadata: metadata)
        }
      }
      defer { staged.close() }
      guard staged.outcome == IOSWalletOutcome.pending.rawValue, staged.hasToken else {
        throw IOSVaultFailure.storage
      }
      stagedToken = staged.token
      if staged.extraCount == 17 {
        identity = try staged.withExtra { try IOSWalletCredentialIdentity($0) }
      }
    }
    for call in [IOSWalletNative.commit, IOSWalletNative.acknowledge] {
      while true {
        let reply = try call(stagedToken)
        let outcome = reply.outcome
        reply.close()
        if outcome == IOSWalletOutcome.pending.rawValue {
          Thread.sleep(forTimeInterval: 0.01)
          continue
        }
        if outcome == IOSWalletOutcome.ok.rawValue { break }
        _ = try? IOSWalletNative.cancel(token: stagedToken).close()
        throw IOSVaultFailure.storage
      }
    }
    return IOSWalletAttemptResult(
      outcome: .ok, delayMilliseconds: 0, continuation: Data(), credentialIdentity: identity)
  }
}
