import Flutter
import Foundation
import LocalAuthentication
import Security
import UIKit
import XCTest
@testable import Runner

/// End-to-end iOS delete (kind 2) tests against the REAL Rust `vault_credential_*` owner.
/// Only OS effects (Keychain, security-log install, biometrics, window/messenger) are faked.
final class RustCredentialDeleteTests: XCTestCase {
  private final class FakeRootKeychain: IOSVaultKeychain {
    private let lock = NSLock()
    private var record: Data?
    private var metadata: [String: Any]?
    private(set) var mainThreadCopyCount = 0
    var onCopy: (() -> Void)?

    func add(_ query: CFDictionary) -> OSStatus {
      var values = query as! [String: Any]
      guard let context = values.removeValue(forKey: kSecUseAuthenticationContext as String) as? LAContext,
            context.interactionNotAllowed else { return errSecInteractionNotAllowed }
      guard let raw = values.removeValue(forKey: kSecValueData as String) else { return errSecParam }
      let value = raw as! CFData
      guard CFDataGetLength(value) == IOSWalletRootQueries.recordBytes,
            let pointer = CFDataGetBytePtr(value) else { return errSecParam }
      lock.lock(); defer { lock.unlock() }
      guard record == nil else { return errSecDuplicateItem }
      record = Data(bytes: pointer, count: CFDataGetLength(value))
      metadata = values
      return errSecSuccess
    }

    func copy(_ query: CFDictionary) -> (OSStatus, CFTypeRef?) {
      let values = query as! [String: Any]
      guard let context = values[kSecUseAuthenticationContext as String] as? LAContext,
            context.interactionNotAllowed else { return (errSecInteractionNotAllowed, nil) }
      let onMainThread = Thread.isMainThread
      lock.lock()
      if onMainThread { mainThreadCopyCount += 1 }
      let returnsData = values[kSecReturnData as String] as? Bool == true
      guard let record, var metadata,
            values[kSecAttrService as String] as? String == metadata[kSecAttrService as String] as? String,
            values[kSecAttrAccount as String] as? String == metadata[kSecAttrAccount as String] as? String else {
        lock.unlock()
        return (errSecItemNotFound, nil)
      }
      if returnsData { metadata[kSecValueData as String] = record as CFData }
      let hook = returnsData ? onCopy : nil
      lock.unlock()
      hook?()
      return (errSecSuccess, metadata as CFDictionary)
    }

    func delete(_ query: CFDictionary) -> OSStatus {
      lock.lock(); defer { lock.unlock() }
      guard record != nil else { return errSecItemNotFound }
      record = nil; metadata = nil
      return errSecSuccess
    }

    func resetMainThreadCopyCount() {
      lock.lock(); mainThreadCopyCount = 0; lock.unlock()
    }
  }

  private struct Fixture {
    let bridge: NativeBridge
    let coordinator: IOSVaultCoordinator
    let store: IOSMultiWalletStore
    let files: TestWalletFiles
    let keychain: FakeRootKeychain
    let messenger: NativeBridgeTestMessenger
    let window: UIWindow
    let previousWindow: UIWindow?
    let presenter: UIViewController
    let directory: URL
  }

  private func onMain<T>(_ body: () throws -> T) rethrows -> T {
    if Thread.isMainThread { return try body() }
    var result: Result<T, Error>!
    DispatchQueue.main.sync { result = Result { try body() } }
    return try! result.get()
  }

  private func makeFixture(
    password: String? = nil,
    ensureSecurityLog: @escaping () -> Bool = { true },
    retireBiometric: @escaping (IOSWalletCredentialIdentity) throws -> Void = { _ in }
  ) throws -> Fixture {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("rust-cred-delete-\(UUID().uuidString)", isDirectory: true)
    let files = TestWalletFiles(directory: directory)
    let keychain = FakeRootKeychain()
    let store = IOSMultiWalletStore(
      files: files,
      roots: IOSWalletRootStore(keychain: keychain),
      retireBiometricEnrollment: retireBiometric,
      ensureSecurityLog: ensureSecurityLog)
    try store.prepareEmptyStore()

    // Public synthetic BIP-39 test vector (all zeros + word 102) and synthetic credential.
    let pin: IOSWalletPIN
    if let password {
      let bytes = Array(password.utf8)
      pin = try XCTUnwrap(bytes.withUnsafeBufferPointer {
        IOSWalletPIN.adoptingASCII($0, method: .password)
      })
    } else {
      pin = IOSWalletPIN()
      [UInt8(1), 2, 3, 4, 5, 6].forEach { XCTAssertTrue(pin.append($0)) }
    }
    var indices = Data(repeating: 0, count: 48)
    indices[47] = 102
    let draft = indices.withUnsafeBytes { vault_custody_restore($0.baseAddress, $0.count) }
    XCTAssertEqual(draft.status, 0)
    let metadata = Data([2]) + Data("2026-11".utf8)
    let added = try store.addDraft(
      pin: pin, draftToken: draft.lease, answers: .restoredDraft(),
      metadata: metadata, current: { true })
    XCTAssertEqual(added.outcome, .ok)

    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(admission: admission, testMultiWallet: store)
    let bridge = NativeBridge(
      testPrivateWorkEffects: IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) },
      testVault: coordinator,
      admission: admission,
      testMultiWallet: store)
    let messenger = NativeBridgeTestMessenger()
    var window: UIWindow!, previous: UIWindow?, presenter: UIViewController!
    try onMain {
      let scene = try XCTUnwrap(
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
          .first { $0.activationState == .foregroundActive })
      previous = scene.windows.first { $0.isKeyWindow }
      presenter = UIViewController()
      window = UIWindow(windowScene: scene)
      window.rootViewController = presenter
      window.makeKeyAndVisible()
      messenger.configure(bridge, presenter: presenter)
      bridge.testAllScenesBackground = { true }
      bridge.didBecomeActive()
      NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    return Fixture(
      bridge: bridge, coordinator: coordinator, store: store, files: files,
      keychain: keychain, messenger: messenger, window: window,
      previousWindow: previous, presenter: presenter, directory: directory)
  }

  private func tearDownFixture(_ fixture: Fixture) {
    onMain {
      fixture.bridge.resetSensitiveState()
      fixture.window.isHidden = true
      fixture.window.rootViewController = nil
      fixture.previousWindow?.makeKey()
    }
    let store = fixture.store
    let settled = expectation(description: "fixture lock settled")
    DispatchQueue.global(qos: .userInitiated).async {
      try? store.lockUntilSettled()
      settled.fulfill()
    }
    wait(for: [settled], timeout: 5)
    try? FileManager.default.removeItem(at: fixture.directory)
  }

  private func competingRustBeginOutcome() throws -> UInt32 {
    let ticket = vault_work_begin(VAULT_WORK_CREDENTIAL)
    guard ticket != 0 else { return VAULT_CREDENTIAL_OUTCOME_BUSY }
    let clock = try IOSWalletNative.clock()
    let nowMs = IOSMonotonicClock.milliseconds()
    let result = clock.withUnsafeBytes { raw -> VaultLifecycleResult in
      let buf = raw.bindMemory(to: UInt8.self)
      return vault_credential_begin(
        ticket, VAULT_CREDENTIAL_KIND_DELETE, VAULT_CREDENTIAL_PURPOSE_DELETE, 0,
        VAULT_CREDENTIAL_METHOD_PIN, nil, 0, nil, 0,
        nowMs, VAULT_FACT_FOREGROUND, 0, buf.baseAddress, buf.count)
    }
    let outcome = result.reply
    if outcome == VAULT_CREDENTIAL_OUTCOME_NONE {
      _ = vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, IOSMonotonicClock.milliseconds())
      let snap = vault_credential_snapshot(ticket)
      if snap.ticket == ticket, snap.revision != 0 {
        _ = vault_credential_ack_action(ticket, snap.revision, IOSMonotonicClock.milliseconds())
      }
    }
    _ = vault_work_end(ticket)
    return outcome
  }

  private func waitForChallenge(
    in messenger: NativeBridgeTestMessenger,
    excludingToken: Data? = nil,
    timeout: TimeInterval = 3
  ) -> [String: Any]? {
    waitForVaultCondition(timeout: timeout) {
      var ready = false
      self.onMain {
        guard let current = messenger.credentialChallenge else { return }
        if let excludingToken {
          ready = (current["token"] as? FlutterStandardTypedData)?.data != excludingToken
        } else {
          ready = true
        }
      }
      return ready
    }
    return onMain { messenger.credentialChallenge }
  }

  private func submitPIN(
    _ digits: [UInt8],
    challenge: [String: Any],
    in messenger: NativeBridgeTestMessenger
  ) throws {
    let operation = try XCTUnwrap(challenge["operation"] as? String)
    let token = try XCTUnwrap(challenge["token"] as? FlutterStandardTypedData)
    let primary = FlutterStandardTypedData(bytes: Data(digits.map { 48 + $0 }))
    let reply = onMain {
      messenger.secretCall("verify", arguments: [
        "version": 1, "operation": operation, "token": token,
        "method": "pin", "primary": primary, "confirmation": NSNull(),
      ])
    }
    XCTAssertEqual(reply, .accepted)
  }

  func testDeleteWithRightPINUsesRustOwner() throws {
    let fixture = try makeFixture()
    defer { tearDownFixture(fixture) }
    let id = String(repeating: "1", count: 64)

    let done = expectation(description: "delete completed")
    var response: Any?
    onMain {
      fixture.messenger.call("launchVaultRetirement", arguments: ["version": 1, "id": id]) {
        response = $0
        done.fulfill()
      }
    }
    let challenge = try XCTUnwrap(waitForChallenge(in: fixture.messenger))
    XCTAssertEqual(challenge["purpose"] as? String, "delete")
    XCTAssertEqual(challenge["method"] as? String, "pin")
    XCTAssertEqual(
      try competingRustBeginOutcome(),
      VAULT_CREDENTIAL_OUTCOME_BUSY,
      "Delete must be owned by the real Rust credential owner while the keypad is open")

    try submitPIN([1, 2, 3, 4, 5, 6], challenge: challenge, in: fixture.messenger)
    wait(for: [done], timeout: 5)

    let removed = try XCTUnwrap(response as? [String: Any])
    XCTAssertEqual(removed["status"] as? String, "removed")
    XCTAssertEqual(removed["id"] as? String, id)
    XCTAssertEqual(fixture.store.observation().state, .empty)
    XCTAssertFalse(fixture.coordinator.hasCleanupFault)
    XCTAssertEqual(try competingRustBeginOutcome(), VAULT_CREDENTIAL_OUTCOME_NONE)
  }

  func testDeleteWrongPINThenRightPINUsesRustOwner() throws {
    let fixture = try makeFixture()
    defer { tearDownFixture(fixture) }
    let id = String(repeating: "2", count: 64)

    let done = expectation(description: "delete completed after mismatch")
    var response: Any?
    onMain {
      fixture.messenger.call("launchVaultRetirement", arguments: ["version": 1, "id": id]) {
        response = $0
        done.fulfill()
      }
    }
    let first = try XCTUnwrap(waitForChallenge(in: fixture.messenger))
    XCTAssertEqual(try competingRustBeginOutcome(), VAULT_CREDENTIAL_OUTCOME_BUSY)

    let firstToken = (first["token"] as? FlutterStandardTypedData)?.data
    try submitPIN([0, 0, 0, 0, 0, 0], challenge: first, in: fixture.messenger)

    let retry = try XCTUnwrap(waitForChallenge(in: fixture.messenger, excludingToken: firstToken, timeout: 5))
    XCTAssertEqual(retry["feedback"] as? String, "mismatch")
    let delayMs = retry["remainingDelayMs"] as? Int ?? 0
    if delayMs > 0 { Thread.sleep(forTimeInterval: Double(delayMs) / 1000.0 + 0.05) }

    try submitPIN([1, 2, 3, 4, 5, 6], challenge: retry, in: fixture.messenger)
    wait(for: [done], timeout: 5)

    XCTAssertEqual((response as? [String: Any])?["status"] as? String, "removed")
    XCTAssertEqual(fixture.store.observation().state, .empty)
    XCTAssertFalse(fixture.coordinator.hasCleanupFault)
  }

  func testDeleteCancelAtKeypadAndWrongIdAbsent() throws {
    let fixture = try makeFixture()
    defer { tearDownFixture(fixture) }
    let id = String(repeating: "3", count: 64)
    let wrongId = String(repeating: "4", count: 64)

    let done = expectation(description: "delete cancelled")
    var response: Any?
    onMain {
      fixture.messenger.call("launchVaultRetirement", arguments: ["version": 1, "id": id]) {
        response = $0
        done.fulfill()
      }
    }
    _ = try XCTUnwrap(waitForChallenge(in: fixture.messenger))
    XCTAssertEqual(try competingRustBeginOutcome(), VAULT_CREDENTIAL_OUTCOME_BUSY)

    let absentDone = expectation(description: "wrong id returned absent")
    var absentResponse: Any?
    onMain {
      fixture.messenger.call("cancelVaultRetirement", arguments: ["version": 1, "id": wrongId]) {
        absentResponse = $0
        absentDone.fulfill()
      }
    }
    wait(for: [absentDone], timeout: 3)
    XCTAssertEqual((absentResponse as? [String: Any])?["status"] as? String, "absent")
    XCTAssertEqual(try competingRustBeginOutcome(), VAULT_CREDENTIAL_OUTCOME_BUSY)

    let cancelDone = expectation(description: "matching id cancelled")
    var cancelResponse: Any?
    onMain {
      fixture.messenger.call("cancelVaultRetirement", arguments: ["version": 1, "id": id]) {
        cancelResponse = $0
        cancelDone.fulfill()
      }
    }
    wait(for: [done, cancelDone], timeout: 5)

    XCTAssertEqual((response as? [String: Any])?["status"] as? String, "cancelled")
    XCTAssertEqual((cancelResponse as? [String: Any])?["status"] as? String, "cancelled")
    XCTAssertEqual(fixture.store.observation().state, .locked)
    XCTAssertFalse(fixture.coordinator.hasCleanupFault)
    XCTAssertEqual(try competingRustBeginOutcome(), VAULT_CREDENTIAL_OUTCOME_NONE)
  }

  func testDeleteLockDuringCheckKeepsWalletAndNoFault() throws {
    let fixture = try makeFixture()
    defer { tearDownFixture(fixture) }
    let id = String(repeating: "5", count: 64)

    let lockAnswered = expectation(description: "lock answered")
    let deleteDone = expectation(description: "delete settled")
    var deleteResponse: Any?
    var lockResponse: Any?

    onMain {
      fixture.messenger.call("launchVaultRetirement", arguments: ["version": 1, "id": id]) {
        deleteResponse = $0
        deleteDone.fulfill()
      }
    }
    let challenge = try XCTUnwrap(waitForChallenge(in: fixture.messenger))
    XCTAssertEqual(try competingRustBeginOutcome(), VAULT_CREDENTIAL_OUTCOME_BUSY)

    fixture.keychain.onCopy = { [weak keychain = fixture.keychain, weak messenger = fixture.messenger] in
      keychain?.onCopy = nil
      DispatchQueue.main.async {
        messenger?.call("lockVaultWallet", arguments: ["version": 1, "publicFramePainted": false]) {
          lockResponse = $0
          lockAnswered.fulfill()
        }
      }
    }
    try submitPIN([1, 2, 3, 4, 5, 6], challenge: challenge, in: fixture.messenger)
    wait(for: [deleteDone, lockAnswered], timeout: 5)

    XCTAssertNotNil(deleteResponse)
    XCTAssertEqual((lockResponse as? [String: Any])?["status"] as? String, "locked")
    XCTAssertEqual(fixture.store.observation().state, .locked)
    XCTAssertFalse(fixture.coordinator.hasCleanupFault)
    XCTAssertEqual(try competingRustBeginOutcome(), VAULT_CREDENTIAL_OUTCOME_NONE)
  }

  func testDeleteBackgroundDuringCheckKeepsWalletAndNoFault() throws {
    let fixture = try makeFixture()
    defer { tearDownFixture(fixture) }
    let id = String(repeating: "6", count: 64)

    let bgDone = expectation(description: "background triggered")
    let deleteDone = expectation(description: "delete settled")
    var deleteResponse: Any?

    onMain {
      fixture.messenger.call("launchVaultRetirement", arguments: ["version": 1, "id": id]) {
        deleteResponse = $0
        deleteDone.fulfill()
      }
    }
    let challenge = try XCTUnwrap(waitForChallenge(in: fixture.messenger))
    XCTAssertEqual(try competingRustBeginOutcome(), VAULT_CREDENTIAL_OUTCOME_BUSY)

    fixture.keychain.onCopy = { [weak keychain = fixture.keychain, weak bridge = fixture.bridge] in
      keychain?.onCopy = nil
      DispatchQueue.main.async {
        bridge?.didEnterBackground()
        bgDone.fulfill()
      }
    }
    try submitPIN([1, 2, 3, 4, 5, 6], challenge: challenge, in: fixture.messenger)
    wait(for: [bgDone, deleteDone], timeout: 5)

    XCTAssertNotNil(deleteResponse)
    XCTAssertEqual(fixture.store.observation().state, .locked)
    XCTAssertFalse(fixture.coordinator.hasCleanupFault)

    onMain {
      fixture.bridge.didBecomeActive()
      NativeBridgeTestMessenger.resumeReadiness(for: fixture.bridge)
    }
    waitForVaultCondition(timeout: 5) {
      var ready = false
      self.onMain { ready = !fixture.bridge.testBackgroundLockIsInFlight }
      return ready
    }
    XCTAssertEqual(try competingRustBeginOutcome(), VAULT_CREDENTIAL_OUTCOME_NONE)
  }

  func testDeleteRefusedLogAreaReturnsRefusedWithoutDocumentWrite() throws {
    let fixture = try makeFixture(ensureSecurityLog: { false })
    defer { tearDownFixture(fixture) }
    let id = String(repeating: "7", count: 64)
    let before = try fixture.files.snapshot()

    let done = expectation(description: "delete refused")
    var response: Any?
    onMain {
      fixture.messenger.call("launchVaultRetirement", arguments: ["version": 1, "id": id]) {
        response = $0
        done.fulfill()
      }
    }
    let challenge = try XCTUnwrap(waitForChallenge(in: fixture.messenger))
    XCTAssertEqual(try competingRustBeginOutcome(), VAULT_CREDENTIAL_OUTCOME_BUSY)

    try submitPIN([1, 2, 3, 4, 5, 6], challenge: challenge, in: fixture.messenger)
    wait(for: [done], timeout: 5)

    let payload = try XCTUnwrap(response as? [String: Any])
    XCTAssertEqual(payload["status"] as? String, "refused",
      "Refused log-area install must report refused, not user cancel")
    XCTAssertEqual(try fixture.files.snapshot().document, before.document,
      "Refused delete must not write the wallet document")
    XCTAssertEqual(fixture.store.observation().state, .locked)
    XCTAssertFalse(fixture.coordinator.hasCleanupFault)
    XCTAssertEqual(try competingRustBeginOutcome(), VAULT_CREDENTIAL_OUTCOME_NONE)
  }

  func testDeleteBiometricEnrollmentRemovedAfterCommit() throws {
    var removed = false
    let fixture = try makeFixture(retireBiometric: { _ in removed = true })
    defer { tearDownFixture(fixture) }
    fixture.store.testReadPolicyForRust = { _ in
      (enrolled: true, policy: VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL)
    }
    fixture.store.testEvaluateBiometricForRust = { _, _ in
      VAULT_CREDENTIAL_BIOMETRIC_SUCCESS
    }
    let id = String(repeating: "8", count: 64)

    let done = expectation(description: "delete with biometric removed enrollment")
    var response: Any?
    onMain {
      fixture.messenger.call("launchVaultRetirement", arguments: ["version": 1, "id": id]) {
        response = $0
        done.fulfill()
      }
    }
    let challenge = try XCTUnwrap(waitForChallenge(in: fixture.messenger))
    XCTAssertEqual(try competingRustBeginOutcome(), VAULT_CREDENTIAL_OUTCOME_BUSY)
    try submitPIN([1, 2, 3, 4, 5, 6], challenge: challenge, in: fixture.messenger)
    wait(for: [done], timeout: 5)

    XCTAssertEqual((response as? [String: Any])?["status"] as? String, "removed")
    XCTAssertTrue(removed, "Rust must issue REMOVE_ENROLLMENT after delete commit")
    XCTAssertEqual(fixture.store.observation().state, .empty)
    XCTAssertFalse(fixture.coordinator.hasCleanupFault)
  }

  func testDeleteLastWalletThenSetupAgainInSameProcess() throws {
    let fixture = try makeFixture()
    defer { tearDownFixture(fixture) }
    let id = String(repeating: "9", count: 64)

    let done = expectation(description: "last wallet deleted")
    var response: Any?
    onMain {
      fixture.messenger.call("launchVaultRetirement", arguments: ["version": 1, "id": id]) {
        response = $0
        done.fulfill()
      }
    }
    let challenge = try XCTUnwrap(waitForChallenge(in: fixture.messenger))
    XCTAssertEqual(try competingRustBeginOutcome(), VAULT_CREDENTIAL_OUTCOME_BUSY)
    try submitPIN([1, 2, 3, 4, 5, 6], challenge: challenge, in: fixture.messenger)
    wait(for: [done], timeout: 5)

    XCTAssertEqual((response as? [String: Any])?["status"] as? String, "removed")
    XCTAssertEqual(fixture.store.observation().state, .empty)

    // Set up a fresh wallet in the same process using the same root.
    let pin = IOSWalletPIN()
    [UInt8(1), 2, 3, 4, 5, 6].forEach { XCTAssertTrue(pin.append($0)) }
    var indices = Data(repeating: 0, count: 48)
    indices[47] = 102
    let draft = indices.withUnsafeBytes { vault_custody_restore($0.baseAddress, $0.count) }
    XCTAssertEqual(draft.status, 0)
    let added = try fixture.store.addDraft(
      pin: pin, draftToken: draft.lease, answers: .restoredDraft(),
      metadata: Data([2]) + Data("2026-11".utf8), current: { true })
    XCTAssertEqual(added.outcome, .ok)
    XCTAssertEqual(fixture.store.observation().state, .locked)
    XCTAssertFalse(fixture.coordinator.hasCleanupFault)
  }

  func testDeletePasswordWalletShowsPasswordPrompt() throws {
    let fixture = try makeFixture(password: "Test-1234")
    defer { tearDownFixture(fixture) }
    let id = String(repeating: "a", count: 64)

    let done = expectation(description: "password wallet deleted")
    var response: Any?
    onMain {
      fixture.messenger.call("launchVaultRetirement", arguments: ["version": 1, "id": id]) {
        response = $0
        done.fulfill()
      }
    }
    let challenge = try XCTUnwrap(waitForChallenge(in: fixture.messenger))
    XCTAssertEqual(challenge["method"] as? String, "password")
    XCTAssertEqual(try competingRustBeginOutcome(), VAULT_CREDENTIAL_OUTCOME_BUSY)

    let operation = try XCTUnwrap(challenge["operation"] as? String)
    let token = try XCTUnwrap(challenge["token"] as? FlutterStandardTypedData)
    let primary = FlutterStandardTypedData(bytes: Data("Test-1234".utf8))
    let reply = onMain {
      fixture.messenger.secretCall("verify", arguments: [
        "version": 1, "operation": operation, "token": token,
        "method": "password", "primary": primary, "confirmation": NSNull(),
      ])
    }
    XCTAssertEqual(reply, .accepted)
    wait(for: [done], timeout: 5)

    XCTAssertEqual((response as? [String: Any])?["status"] as? String, "removed")
    XCTAssertEqual(fixture.store.observation().state, .empty)
    XCTAssertFalse(fixture.coordinator.hasCleanupFault)
  }

  func testDeleteWithOffset12CorruptedDocumentReportsCustodyCorruptAndSettlesWithoutCleanupFault() throws {
    let fixture = try makeFixture()
    defer { tearDownFixture(fixture) }
    let id = String(repeating: "b", count: 64)

    XCTAssertEqual(
      onMain { try? fixture.coordinator.classifyInventory(IOSVaultInventoryObservation(.locked)).get().state },
      .locked)

    let documentURL = fixture.directory.appendingPathComponent("wallets.bin")
    let original = try Data(contentsOf: documentURL)
    XCTAssertEqual(original.count, Int(VAULT_LIMIT_WALLET_DOCUMENT_BYTES))
    let fd = Darwin.open(documentURL.path, O_WRONLY | O_NOFOLLOW)
    XCTAssertGreaterThanOrEqual(fd, 0)
    var flipped = original[12] ^ 1
    XCTAssertEqual(Darwin.pwrite(fd, &flipped, 1, 12), 1)
    XCTAssertEqual(Darwin.fsync(fd), 0)
    XCTAssertEqual(Darwin.close(fd), 0)
    let corrupted = try Data(contentsOf: documentURL)
    XCTAssertNotEqual(corrupted, original)

    let done = expectation(description: "corrupt delete failed cleanly")
    var response: Any?
    onMain {
      fixture.messenger.call("launchVaultRetirement", arguments: ["version": 1, "id": id]) {
        response = $0
        done.fulfill()
      }
    }
    let challenge = try XCTUnwrap(waitForChallenge(in: fixture.messenger))
    XCTAssertEqual(challenge["purpose"] as? String, "delete")
    try submitPIN([1, 2, 3, 4, 5, 6], challenge: challenge, in: fixture.messenger)
    wait(for: [done], timeout: 5)

    let error = try XCTUnwrap(response as? FlutterError)
    XCTAssertEqual(error.code, "vault_custody_corrupt")
    XCTAssertEqual(try Data(contentsOf: documentURL), corrupted,
      "Corrupt custody document must never be deleted or overwritten")
    XCTAssertFalse(fixture.coordinator.hasCleanupFault)
    XCTAssertFalse(fixture.bridge.storageGate.hasCleanupFault)
    switch onMain({ fixture.coordinator.classifyInventory(IOSVaultInventoryObservation(.locked)) }) {
    case .failure(.unavailable):
      break
    case let other:
      XCTFail("Viewing context must be invalidated after a proven custody fault, got \(other)")
    }
    XCTAssertEqual(try competingRustBeginOutcome(), VAULT_CREDENTIAL_OUTCOME_NONE)
  }

  func testDeletingLastWalletUpdatesPrivacyCoverInventoryToEmptyOffMainThread() throws {
    let fixture = try makeFixture()
    defer { tearDownFixture(fixture) }
    fixture.keychain.resetMainThreadCopyCount()
    let id = String(repeating: "b", count: 64)

    let done = expectation(description: "last wallet deleted")
    var response: Any?
    onMain {
      fixture.messenger.automaticPrivacyReady = false
      fixture.messenger.call("launchVaultRetirement", arguments: ["version": 1, "id": id]) {
        response = $0
        done.fulfill()
      }
    }
    let challenge = try XCTUnwrap(waitForChallenge(in: fixture.messenger))
    try submitPIN([1, 2, 3, 4, 5, 6], challenge: challenge, in: fixture.messenger)
    wait(for: [done], timeout: 5)

    XCTAssertEqual((response as? [String: Any])?["status"] as? String, "removed")
    onMain {
      fixture.bridge.willResignActive()
      fixture.bridge.didBecomeActive()
      XCTAssertEqual(fixture.messenger.privacyTuple?["state"] as? String, "empty")
    }
    XCTAssertEqual(fixture.keychain.mainThreadCopyCount, 0,
      "Delete post-commit observation and cover transitions must never query Keychain on the main thread")
  }
}
