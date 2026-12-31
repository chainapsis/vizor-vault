import Flutter
import Foundation
import LocalAuthentication
import Security
import UIKit
import XCTest
@testable import Runner

/// End-to-end iOS unlock tests against the REAL Rust `vault_credential_*` owner.
/// Only OS effects (Keychain, window/messenger) are faked; no Rust answers are faked.
final class RustCredentialUnlockTests: XCTestCase {
  func testFinalAuthenticationAttemptDistinguishesLockoutFromCancellation() {
    let code = LAError.biometryLockout.rawValue
    XCTAssertEqual(IOSVaultBiometrics.authenticationFailure(NSError(domain: LAError.errorDomain, code: code)),
                   VAULT_CREDENTIAL_BIOMETRIC_LOCKED_OUT)
    XCTAssertEqual(IOSVaultBiometrics.authenticationFailure(nil), VAULT_CREDENTIAL_BIOMETRIC_CANCELLED)
    XCTAssertEqual(IOSVaultBiometrics.authenticationFailure(NSError(domain: "test", code: code)),
                   VAULT_CREDENTIAL_BIOMETRIC_CANCELLED)
  }

  private final class FakeRootKeychain: IOSVaultKeychain {
    private let lock = NSLock()
    private var record: Data?
    private var metadata: [String: Any]?
    var onCopy: (() -> Void)?
    var copyFailure: OSStatus?
    private(set) var protectedReads = 0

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
      lock.lock()
      let returnsData = values[kSecReturnData as String] as? Bool == true
      if returnsData { protectedReads += 1 }
      guard let record, var metadata,
            values[kSecAttrService as String] as? String == metadata[kSecAttrService as String] as? String,
            values[kSecAttrAccount as String] as? String == metadata[kSecAttrAccount as String] as? String else {
        lock.unlock()
        return (errSecItemNotFound, nil)
      }
      if returnsData { metadata[kSecValueData as String] = record as CFData }
      let hook = returnsData ? onCopy : nil
      let failure = returnsData ? copyFailure : nil
      lock.unlock()
      hook?()
      if let failure { return (failure, nil) }
      return (errSecSuccess, metadata as CFDictionary)
    }

    func delete(_ query: CFDictionary) -> OSStatus {
      lock.lock(); defer { lock.unlock() }
      guard record != nil else { return errSecItemNotFound }
      record = nil; metadata = nil
      return errSecSuccess
    }
  }

  private struct Fixture {
    let bridge: NativeBridge
    let coordinator: IOSVaultCoordinator
    let store: IOSMultiWalletStore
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
    biometricPolicy: @escaping (IOSWalletCredentialIdentity) throws -> IOSSigningAuthorizationPolicy = { _ in .credential },
    biometricAuth: @escaping (IOSWalletCredentialIdentity, @escaping () -> Bool) throws -> Bool = { _, _ in false },
    retireBiometric: @escaping (IOSWalletCredentialIdentity) throws -> Void = {
      try IOSVaultBiometrics.shared.retire($0)
    }
  ) throws -> Fixture {
    XCTAssertEqual(IOSWalletNative.lock(), IOSWalletOutcome.ok.rawValue)
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("rust-cred-unlock-\(UUID().uuidString)", isDirectory: true)
    let files = TestWalletFiles(directory: directory)
    let keychain = FakeRootKeychain()
    let store = IOSMultiWalletStore(
      files: files,
      roots: IOSWalletRootStore(keychain: keychain),
      authenticateBiometricEnrollment: biometricAuth,
      signingPolicyReader: biometricPolicy,
      retireBiometricEnrollment: retireBiometric)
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
    try store.lock()
    XCTAssertEqual(vault_viewing_invalidate(), 0)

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
      bridge: bridge, coordinator: coordinator, store: store, keychain: keychain,
      messenger: messenger, window: window, previousWindow: previous,
      presenter: presenter, directory: directory)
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

  /// Probes the real Rust credential owner by attempting a competing begin with
  /// no ROOT fact. If Rust owns an active credential flow, it MUST reply BUSY.
  /// If it unexpectedly succeeds, cancels and ends the competing flow cleanly.
  private func competingRustBeginOutcome() throws -> UInt32 {
    let ticket = vault_work_begin(VAULT_WORK_CREDENTIAL)
    guard ticket != 0 else { return VAULT_CREDENTIAL_OUTCOME_BUSY }
    let clock = try IOSWalletNative.clock()
    let nowMs = IOSMonotonicClock.milliseconds()
    let result = clock.withUnsafeBytes { raw -> VaultLifecycleResult in
      let buf = raw.bindMemory(to: UInt8.self)
      return vault_credential_begin(
        ticket, VAULT_CREDENTIAL_KIND_UNLOCK, VAULT_CREDENTIAL_PURPOSE_UNLOCK, 0,
        VAULT_CREDENTIAL_METHOD_PIN, nil, 0, nil, 0,
        nowMs, VAULT_FACT_FOREGROUND, 0, buf.baseAddress, buf.count)
    }
    let outcome = result.reply
    if outcome == VAULT_CREDENTIAL_OUTCOME_NONE {
      _ = vault_credential_cancel(ticket, VAULT_CREDENTIAL_REASON_USER, IOSMonotonicClock.milliseconds())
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
        "version": 1,
        "operation": operation,
        "token": token,
        "method": "pin",
        "primary": primary,
        "confirmation": NSNull(),
      ])
    }
    XCTAssertEqual(reply, .accepted)
  }

  func testSettingsClaimsBindAndRetireAndRejectsConcurrentVerify() throws {
    let fixture = try makeFixture()
    defer { tearDownFixture(fixture) }
    let opened = expectation(description: "unlock before settings")
    onMain {
      fixture.messenger.call("vaultInspect", arguments: ["version": 2]) { value in
        XCTAssertEqual((value as? [String: Any])?["status"] as? String, "opened")
        opened.fulfill()
      }
    }
    let challenge = try XCTUnwrap(waitForChallenge(in: fixture.messenger))
    try submitPIN([1, 2, 3, 4, 5, 6], challenge: challenge, in: fixture.messenger)
    wait(for: [opened], timeout: 5)
    let session = try fixture.store.selectionSession().bytes
    let queue = DispatchQueue(label: "settings.regression")
    var enrolled = false
    var events: [String] = []
    let relay = IOSRustSettingsRelay(
      worker: queue, workEffects: IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) },
      storageGate: fixture.coordinator.storageGate, effects: .init(
        readPolicy: { _ in events.append("read"); return (enrolled, VAULT_SETTINGS_POLICY_CREDENTIAL) },
        writePolicy: { _, _, _ in XCTFail("Unexpected policy write") },
        evaluateBiometric: { _, _, _ in (VAULT_SETTINGS_BIOMETRIC_SUCCESS, Data([1])) },
        bindEnrollment: { _, _ in events.append("bind"); enrolled = true },
        retireEnrollment: { _ in events.append("retire"); enrolled = false },
        readRoot: { _ in XCTFail("Unexpected root read") }, clock: { try IOSWalletNative.clock() },
        safe: { true }, sendRevoked: { _, _ in XCTFail("Unexpected revocation") },
        applyResult: { _ in }, wake: {}, onCompleted: { _ in }))
    for (index, op) in [VAULT_SETTINGS_OPERATION_ENABLE, VAULT_SETTINGS_OPERATION_DISABLE].enumerated() {
      let id = String(repeating: index == 0 ? "a" : "b", count: 64)
      let done = expectation(description: "settings readback")
      try onMain {
        relay.begin(id: id, operation: op, target: 0, session: session, facts: VAULT_FACT_FOREGROUND,
          reply: { value in XCTAssertEqual((value as? [String: Any])?["next"] as? String, "done") }) { result in
            if case .failure(let failure) = result { XCTFail("Settings failed: \(failure)") }
            done.fulfill()
          }
        let packet = try XCTUnwrap(IOSCredentialWirePacket(FlutterStandardMethodCodec.sharedInstance().encode(
          FlutterMethodCall(methodName: "verify", arguments: ["version": 1, "operation": id,
            "method": "pin", "primary": FlutterStandardTypedData(bytes: Data()),
            "confirmation": NSNull(), "token": FlutterStandardTypedData(bytes: Data(count: 32))]))))
        defer { packet.finish() }
        let fields = try XCTUnwrap(packet.methodCall()).1
        var duplicate: String?
        relay.handleChannel("verify", fields: fields, packet: packet) { duplicate = ($0 as? [String: Any])?["code"] as? String }
        XCTAssertEqual(duplicate, "busy")
      }
      wait(for: [done], timeout: 5)
    }
    XCTAssertEqual(events, ["read", "bind", "read", "read", "retire", "read"])
    XCTAssertFalse(fixture.coordinator.hasCleanupFault)
  }

  func testUnlockWithRightPINUsesRustOwnerAndCompletesFast() throws {
    let fixture = try makeFixture()
    defer { tearDownFixture(fixture) }

    let done = expectation(description: "unlock completed")
    var response: Any?
    onMain {
      fixture.messenger.call("vaultInspect", arguments: ["version": 2]) {
        response = $0
        done.fulfill()
      }
    }
    let challenge = try XCTUnwrap(waitForChallenge(in: fixture.messenger))
    XCTAssertEqual(challenge["purpose"] as? String, "unlock")
    XCTAssertEqual(
      try competingRustBeginOutcome(),
      VAULT_CREDENTIAL_OUTCOME_BUSY,
      "Unlock must be owned by the real Rust credential owner while the keypad is open")

    let started = IOSMonotonicClock.now()
    try submitPIN([1, 2, 3, 4, 5, 6], challenge: challenge, in: fixture.messenger)
    wait(for: [done], timeout: 5)
    let elapsed = IOSMonotonicClock.now() - started

    let opened = try XCTUnwrap(response as? [String: Any])
    XCTAssertEqual(opened["status"] as? String, "opened")
    let inventory = try XCTUnwrap(opened["inventory"] as? [String: Any])
    XCTAssertEqual(inventory["state"] as? String, "locked")
    XCTAssertEqual(inventory["recoveryEligible"] as? Bool, true)
    XCTAssertLessThan(elapsed, 5.0, "Unlock must not stall behind a 120s deadline")
    XCTAssertTrue(try XCTUnwrap(fixture.bridge.testRustCredentialRelay.testLastObservedPIN).testBackingBytesAllZero,
      "PIN backing memory must be overwritten after unlock completes")
    XCTAssertFalse(fixture.coordinator.hasCleanupFault)
    XCTAssertEqual(try competingRustBeginOutcome(), VAULT_CREDENTIAL_OUTCOME_NONE)
  }

  func testUnlockWrongPINThenRightPINUsesRustOwner() throws {
    let fixture = try makeFixture()
    defer { tearDownFixture(fixture) }

    let done = expectation(description: "unlock completed after mismatch")
    var response: Any?
    onMain {
      fixture.messenger.call("vaultInspect", arguments: ["version": 2]) {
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
    let retryToken = (retry["token"] as? FlutterStandardTypedData)?.data
    XCTAssertNotEqual(retryToken, firstToken, "Rust must issue a fresh one-use token on retry")
    let delayMs = retry["remainingDelayMs"] as? Int ?? 0
    if delayMs > 0 {
      Thread.sleep(forTimeInterval: Double(delayMs) / 1000.0 + 0.05)
    }

    let started = IOSMonotonicClock.now()
    try submitPIN([1, 2, 3, 4, 5, 6], challenge: retry, in: fixture.messenger)
    wait(for: [done], timeout: 5)
    let elapsed = IOSMonotonicClock.now() - started

    let opened = try XCTUnwrap(response as? [String: Any])
    XCTAssertEqual(opened["status"] as? String, "opened")
    XCTAssertLessThan(elapsed, 5.0)
    XCTAssertFalse(fixture.coordinator.hasCleanupFault)
    XCTAssertEqual(try competingRustBeginOutcome(), VAULT_CREDENTIAL_OUTCOME_NONE)
  }

  func testUnlockCancelAtKeypadRevokesRustOwner() throws {
    let fixture = try makeFixture()
    defer { tearDownFixture(fixture) }

    let done = expectation(description: "unlock cancelled")
    var response: Any?
    onMain {
      fixture.messenger.call("vaultInspect", arguments: ["version": 2]) {
        response = $0
        done.fulfill()
      }
    }
    let challenge = try XCTUnwrap(waitForChallenge(in: fixture.messenger))
    XCTAssertEqual(try competingRustBeginOutcome(), VAULT_CREDENTIAL_OUTCOME_BUSY)

    let operation = try XCTUnwrap(challenge["operation"] as? String)
    let reply = onMain {
      fixture.messenger.secretCall("revoke", arguments: ["version": 1, "operation": operation])
    }
    XCTAssertEqual(reply, .accepted)
    wait(for: [done], timeout: 5)

    let cancelled = try XCTUnwrap(response as? [String: Any])
    XCTAssertEqual(cancelled["status"] as? String, "cancelled")
    XCTAssertFalse(fixture.coordinator.hasCleanupFault)
    XCTAssertEqual(try competingRustBeginOutcome(), VAULT_CREDENTIAL_OUTCOME_NONE)
  }

  func testUnlockLockDuringCheckSettlesCleanlyWithoutFault() throws {
    let fixture = try makeFixture()
    defer { tearDownFixture(fixture) }

    let lockTriggered = expectation(description: "lock triggered during root read")
    let lockAnswered = expectation(description: "lock answered")
    let unlockDone = expectation(description: "unlock settled")
    var unlockResponse: Any?
    var lockResponse: Any?

    onMain {
      fixture.messenger.call("vaultInspect", arguments: ["version": 2]) {
        unlockResponse = $0
        unlockDone.fulfill()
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
        lockTriggered.fulfill()
      }
    }

    try submitPIN([1, 2, 3, 4, 5, 6], challenge: challenge, in: fixture.messenger)
    wait(for: [lockTriggered, unlockDone, lockAnswered], timeout: 5)

    XCTAssertNotNil(unlockResponse)
    XCTAssertEqual((lockResponse as? [String: Any])?["status"] as? String, "locked")
    XCTAssertThrowsError(try fixture.store.selectedPresentation(),
      "Lock during check must leave the wallet closed")
    if let pin = fixture.bridge.testRustCredentialRelay.testLastObservedPIN {
      XCTAssertTrue(pin.testBackingBytesAllZero, "PIN backing memory must be overwritten on Lock")
    }
    XCTAssertFalse(fixture.coordinator.hasCleanupFault)
    XCTAssertEqual(try competingRustBeginOutcome(), VAULT_CREDENTIAL_OUTCOME_NONE)
  }

  func testUnlockBackgroundDuringCheckSettlesCleanlyWithoutFault() throws {
    let fixture = try makeFixture()
    defer { tearDownFixture(fixture) }

    let bgTriggered = expectation(description: "background triggered during root read")
    let unlockDone = expectation(description: "unlock settled")
    var unlockResponse: Any?

    onMain {
      fixture.messenger.call("vaultInspect", arguments: ["version": 2]) {
        unlockResponse = $0
        unlockDone.fulfill()
      }
    }
    let challenge = try XCTUnwrap(waitForChallenge(in: fixture.messenger))
    XCTAssertEqual(try competingRustBeginOutcome(), VAULT_CREDENTIAL_OUTCOME_BUSY)

    fixture.keychain.onCopy = { [weak keychain = fixture.keychain, weak bridge = fixture.bridge] in
      keychain?.onCopy = nil
      DispatchQueue.main.async {
        bridge?.didEnterBackground()
        bgTriggered.fulfill()
      }
    }

    try submitPIN([1, 2, 3, 4, 5, 6], challenge: challenge, in: fixture.messenger)
    wait(for: [bgTriggered, unlockDone], timeout: 5)

    XCTAssertNotNil(unlockResponse)
    XCTAssertThrowsError(try fixture.store.selectedPresentation(),
      "Background during check must leave the wallet closed")
    XCTAssertFalse(fixture.coordinator.hasCleanupFault)

    // Return to foreground and wait for the background lock drain before checking idle.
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

  func testUnlockTwiceInARowInSameProcess() throws {
    let fixture = try makeFixture()
    defer { tearDownFixture(fixture) }

    var previousToken: Data?
    for attempt in 1...2 {
      let done = expectation(description: "unlock \(attempt) completed")
      var response: Any?
      onMain {
        fixture.messenger.call("vaultInspect", arguments: ["version": 2]) {
          response = $0
          done.fulfill()
        }
      }
      let challenge = try XCTUnwrap(waitForChallenge(in: fixture.messenger, excludingToken: previousToken))
      previousToken = (challenge["token"] as? FlutterStandardTypedData)?.data
      XCTAssertEqual(try competingRustBeginOutcome(), VAULT_CREDENTIAL_OUTCOME_BUSY)

      let started = IOSMonotonicClock.now()
      try submitPIN([1, 2, 3, 4, 5, 6], challenge: challenge, in: fixture.messenger)
      wait(for: [done], timeout: 5)
      let elapsed = IOSMonotonicClock.now() - started

      let opened = try XCTUnwrap(response as? [String: Any])
      XCTAssertEqual(opened["status"] as? String, "opened", "attempt \(attempt)")
      XCTAssertLessThan(elapsed, 5.0)
      XCTAssertFalse(fixture.coordinator.hasCleanupFault)
      XCTAssertEqual(try competingRustBeginOutcome(), VAULT_CREDENTIAL_OUTCOME_NONE)

      if attempt == 1 {
        let locked = expectation(description: "lock between unlocks")
        var lockResponse: Any?
        onMain {
          fixture.messenger.call("lockVaultWallet", arguments: ["version": 1, "publicFramePainted": false]) {
            lockResponse = $0
            locked.fulfill()
          }
        }
        wait(for: [locked], timeout: 5)
        XCTAssertEqual((lockResponse as? [String: Any])?["status"] as? String, "locked")
        onMain {
          fixture.bridge.didBecomeActive()
          NativeBridgeTestMessenger.resumeReadiness(for: fixture.bridge)
        }
      }
    }
  }

  func testOldAndNewOwnersRefuseEachOtherInBothDirections() throws {
    let fixture = try makeFixture()
    defer { tearDownFixture(fixture) }

    // 1. Old owner holds storageGate -> new Rust unlock must refuse with busy.
    let heldOwner = try fixture.bridge.storageGate.reserveOwner()
    let busyReply = expectation(description: "unlock refused while old owner holds root")
    var busyValue: Any?
    onMain {
      fixture.messenger.call("vaultInspect", arguments: ["version": 2]) {
        busyValue = $0
        busyReply.fulfill()
      }
    }
    wait(for: [busyReply], timeout: 3)
    XCTAssertEqual((busyValue as? FlutterError)?.code, "vault_busy")
    heldOwner.close()

    // 2. New Rust unlock is active -> old owner cannot reserve storageGate.
    let unlockDone = expectation(description: "unlock cancelled")
    onMain {
      fixture.messenger.call("vaultInspect", arguments: ["version": 2]) { _ in unlockDone.fulfill() }
    }
    let challenge = try XCTUnwrap(waitForChallenge(in: fixture.messenger))
    XCTAssertEqual(try competingRustBeginOutcome(), VAULT_CREDENTIAL_OUTCOME_BUSY)
    XCTAssertThrowsError(try fixture.bridge.storageGate.reserveOwner()) { error in
      XCTAssertEqual(error as? IOSVaultFailure, .busy)
    }

    let operation = try XCTUnwrap(challenge["operation"] as? String)
    XCTAssertEqual(
      onMain { fixture.messenger.secretCall("revoke", arguments: ["version": 1, "operation": operation]) },
      .accepted)
    wait(for: [unlockDone], timeout: 5)
  }

  func testUnlockWithPasswordUsesRustOwner() throws {
    let fixture = try makeFixture(password: "Test-1234")
    defer { tearDownFixture(fixture) }

    let done = expectation(description: "password unlock completed")
    var response: Any?
    onMain {
      fixture.messenger.call("vaultInspect", arguments: ["version": 2]) {
        response = $0
        done.fulfill()
      }
    }
    let challenge = try XCTUnwrap(waitForChallenge(in: fixture.messenger))
    XCTAssertEqual(try competingRustBeginOutcome(), VAULT_CREDENTIAL_OUTCOME_BUSY)

    let operation = try XCTUnwrap(challenge["operation"] as? String)
    let token = try XCTUnwrap(challenge["token"] as? FlutterStandardTypedData)
    let primary = FlutterStandardTypedData(bytes: Data("Test-1234".utf8))
    let reply = onMain {
      fixture.messenger.secretCall("verify", arguments: [
        "version": 1,
        "operation": operation,
        "token": token,
        "method": "password",
        "primary": primary,
        "confirmation": NSNull(),
      ])
    }
    XCTAssertEqual(reply, .accepted)
    wait(for: [done], timeout: 5)

    XCTAssertEqual((response as? [String: Any])?["status"] as? String, "opened")
    XCTAssertFalse(fixture.coordinator.hasCleanupFault)
  }

  func testUnlockOrdinaryStorageFailureDoesNotLatchCleanupFault() throws {
    let fixture = try makeFixture()
    defer { tearDownFixture(fixture) }

    fixture.keychain.copyFailure = errSecAuthFailed
    let firstDone = expectation(description: "first unlock failed with storage")
    var firstResponse: Any?
    onMain {
      fixture.messenger.call("vaultInspect", arguments: ["version": 2]) {
        firstResponse = $0
        firstDone.fulfill()
      }
    }
    let first = try XCTUnwrap(waitForChallenge(in: fixture.messenger))
    try submitPIN([1, 2, 3, 4, 5, 6], challenge: first, in: fixture.messenger)
    wait(for: [firstDone], timeout: 5)

    XCTAssertNotNil(firstResponse as? FlutterError)
    XCTAssertNotEqual((firstResponse as? FlutterError)?.code, "vault_storage",
      "An ordinary Keychain read failure must not become cleanupUncertain")
    XCTAssertFalse(fixture.coordinator.hasCleanupFault)
    XCTAssertFalse(fixture.bridge.storageGate.hasCleanupFault)

    // Subsequent unlock in the same process must still succeed.
    fixture.keychain.copyFailure = nil
    let secondDone = expectation(description: "second unlock succeeded")
    var secondResponse: Any?
    let firstToken = (first["token"] as? FlutterStandardTypedData)?.data
    onMain {
      fixture.messenger.call("vaultInspect", arguments: ["version": 2]) {
        secondResponse = $0
        secondDone.fulfill()
      }
    }
    let second = try XCTUnwrap(waitForChallenge(in: fixture.messenger, excludingToken: firstToken))
    try submitPIN([1, 2, 3, 4, 5, 6], challenge: second, in: fixture.messenger)
    wait(for: [secondDone], timeout: 5)

    XCTAssertEqual((secondResponse as? [String: Any])?["status"] as? String, "opened")
    XCTAssertFalse(fixture.coordinator.hasCleanupFault)
  }

  func testUnlockOperationRevokedSentWhenLockFiresAtKeypad() throws {
    let fixture = try makeFixture()
    defer { tearDownFixture(fixture) }

    var revokedReason: String?
    let revoked = expectation(description: "operationRevoked sent")
    onMain {
      fixture.messenger.outbound = { call in
        if call.method == "operationRevoked",
           let args = call.arguments as? [String: Any] {
          revokedReason = args["reason"] as? String
          revoked.fulfill()
        }
      }
    }
    let unlockDone = expectation(description: "unlock settled after lock")
    var unlockResponse: Any?
    onMain {
      fixture.messenger.call("vaultInspect", arguments: ["version": 2]) {
        unlockResponse = $0
        unlockDone.fulfill()
      }
    }
    _ = try XCTUnwrap(waitForChallenge(in: fixture.messenger))

    let lockDone = expectation(description: "lock completed")
    onMain {
      fixture.messenger.call("lockVaultWallet", arguments: ["version": 1, "publicFramePainted": false]) { _ in
        lockDone.fulfill()
      }
    }
    wait(for: [revoked, unlockDone, lockDone], timeout: 5)

    XCTAssertEqual(revokedReason, "lock")
    XCTAssertNotNil(unlockResponse)
    XCTAssertThrowsError(try fixture.store.selectedPresentation(),
      "Background during check must leave the wallet closed")
    XCTAssertFalse(fixture.coordinator.hasCleanupFault)
  }

  func testUnlockBiometricLifecyclePairDoesNotReRunAndCancelReturnsToPrompt() throws {
    let fixture = try makeFixture()
    defer { tearDownFixture(fixture) }

    let biometricEntered = expectation(description: "biometric entered")
    let allowBiometricFinish = DispatchSemaphore(value: 0)
    var biometricCalls = 0
    fixture.store.testReadPolicyForRust = { _ in
      (enrolled: true, policy: VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL)
    }
    fixture.store.testEvaluateBiometricForRust = { _, _ in
      biometricCalls += 1
      if biometricCalls == 1 {
        biometricEntered.fulfill()
        _ = allowBiometricFinish.wait(timeout: .now() + 3)
        return VAULT_CREDENTIAL_BIOMETRIC_CANCELLED
      }
      return VAULT_CREDENTIAL_BIOMETRIC_SUCCESS
    }

    let done = expectation(description: "unlock succeeded after biometric retry")
    var response: Any?
    onMain {
      fixture.messenger.call("vaultInspect", arguments: ["version": 2]) {
        response = $0
        done.fulfill()
      }
    }
    let first = try XCTUnwrap(waitForChallenge(in: fixture.messenger))
    let firstToken = (first["token"] as? FlutterStandardTypedData)?.data
    try submitPIN([1, 2, 3, 4, 5, 6], challenge: first, in: fixture.messenger)

    wait(for: [biometricEntered], timeout: 5)
    // Simulate Face ID sheet sending INACTIVE then ACTIVE while BIOMETRIC is running.
    onMain {
      fixture.bridge.willResignActive()
      fixture.bridge.didBecomeActive()
      NativeBridgeTestMessenger.resumeReadiness(for: fixture.bridge)
    }
    Thread.sleep(forTimeInterval: 0.1)
    XCTAssertEqual(biometricCalls, 1, "Repeated lifecycle effect must not re-run the same BIOMETRIC revision")
    allowBiometricFinish.signal()

    let retry = try XCTUnwrap(waitForChallenge(in: fixture.messenger, excludingToken: firstToken, timeout: 5))
    XCTAssertEqual(retry["feedback"] as? String, "biometricCancelled")
    let retryToken = try XCTUnwrap(retry["token"] as? FlutterStandardTypedData)
    XCTAssertNotEqual(retryToken.data, firstToken)
    let operation = try XCTUnwrap(retry["operation"] as? String)
    onMain {
      _ = fixture.messenger.secretCall("retryBiometric", arguments: [
        "version": 1, "operation": operation, "token": retryToken,
      ])
    }
    wait(for: [done], timeout: 5)

    XCTAssertEqual((response as? [String: Any])?["status"] as? String, "opened")
    XCTAssertEqual(biometricCalls, 2)
    XCTAssertFalse(fixture.coordinator.hasCleanupFault)
  }

  func testUnlockBiometricInvalidatedRetiresAndCompletes() throws {
    var retired = false
    let fixture = try makeFixture(retireBiometric: { _ in retired = true })
    defer { tearDownFixture(fixture) }

    fixture.store.testReadPolicyForRust = { _ in
      (enrolled: true, policy: VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL)
    }
    fixture.store.testEvaluateBiometricForRust = { _, _ in
      VAULT_CREDENTIAL_BIOMETRIC_INVALIDATED
    }

    let done = expectation(description: "unlock completed after biometric invalidation")
    var response: Any?
    onMain {
      fixture.messenger.call("vaultInspect", arguments: ["version": 2]) {
        response = $0
        done.fulfill()
      }
    }
    let challenge = try XCTUnwrap(waitForChallenge(in: fixture.messenger))
    try submitPIN([1, 2, 3, 4, 5, 6], challenge: challenge, in: fixture.messenger)
    wait(for: [done], timeout: 5)

    XCTAssertTrue(retired, "Rust must issue RETIRE_BIOMETRIC after BIOMETRIC_INVALIDATED")
    XCTAssertEqual((response as? [String: Any])?["status"] as? String, "opened")
    XCTAssertFalse(fixture.coordinator.hasCleanupFault)
  }

  func testUnlockWrongTokenSubmitFailsImmediately() throws {
    let fixture = try makeFixture()
    defer { tearDownFixture(fixture) }

    let done = expectation(description: "unlock rejected wrong token")
    var response: Any?
    onMain {
      fixture.messenger.call("vaultInspect", arguments: ["version": 2]) {
        response = $0
        done.fulfill()
      }
    }
    let challenge = try XCTUnwrap(waitForChallenge(in: fixture.messenger))
    let operation = try XCTUnwrap(challenge["operation"] as? String)
    let wrongToken = FlutterStandardTypedData(bytes: Data(repeating: 0xAA, count: 32))
    let primary = FlutterStandardTypedData(bytes: Data([49, 50, 51, 52, 53, 54]))
    let started = IOSMonotonicClock.now()
    _ = onMain {
      fixture.messenger.secretCall("verify", arguments: [
        "version": 1,
        "operation": operation,
        "token": wrongToken,
        "method": "pin",
        "primary": primary,
        "confirmation": NSNull(),
      ])
    }
    wait(for: [done], timeout: 5)
    let elapsed = IOSMonotonicClock.now() - started
    XCTAssertLessThan(elapsed, 2.0, "Wrong token must end immediately without waiting for deadline")
    XCTAssertEqual((response as? [String: Any])?["status"] as? String, "cancelled")

    // Without any manual revoke, a second unlock must start immediately.
    let secondDone = expectation(description: "second unlock after wrong token")
    var secondResponse: Any?
    onMain {
      fixture.messenger.call("vaultInspect", arguments: ["version": 2]) {
        secondResponse = $0
        secondDone.fulfill()
      }
    }
    let secondChallenge = try XCTUnwrap(waitForChallenge(in: fixture.messenger, excludingToken: wrongToken.data))
    try submitPIN([1, 2, 3, 4, 5, 6], challenge: secondChallenge, in: fixture.messenger)
    wait(for: [secondDone], timeout: 5)
    XCTAssertEqual((secondResponse as? [String: Any])?["status"] as? String, "opened")
  }

  func testUnlockInactiveDuringSubmitResumesWithFreshChallenge() throws {
    let fixture = try makeFixture()
    defer { tearDownFixture(fixture) }

    let done = expectation(description: "unlock completed after inactive submit")
    var response: Any?
    onMain {
      fixture.messenger.call("vaultInspect", arguments: ["version": 2]) {
        response = $0
        done.fulfill()
      }
    }
    let first = try XCTUnwrap(waitForChallenge(in: fixture.messenger))
    let firstToken = (first["token"] as? FlutterStandardTypedData)?.data

    // App turns inactive right as user submits the last digit; then returns active.
    onMain { fixture.bridge.willResignActive() }
    try submitPIN([1, 2, 3, 4, 5, 6], challenge: first, in: fixture.messenger)
    onMain {
      fixture.bridge.didBecomeActive()
      NativeBridgeTestMessenger.resumeReadiness(for: fixture.bridge)
    }

    let resumed = try XCTUnwrap(waitForChallenge(in: fixture.messenger, excludingToken: firstToken, timeout: 5))
    XCTAssertEqual(resumed["purpose"] as? String, "unlock")
    try submitPIN([1, 2, 3, 4, 5, 6], challenge: resumed, in: fixture.messenger)
    wait(for: [done], timeout: 5)

    XCTAssertEqual((response as? [String: Any])?["status"] as? String, "opened")
    XCTAssertFalse(fixture.coordinator.hasCleanupFault)
  }

  func testUnlockInvalidInputCancelsFlowSoNextUnlockStartsWithoutRevoke() throws {
    let fixture = try makeFixture()
    defer { tearDownFixture(fixture) }

    let done = expectation(description: "invalid input settled")
    var response: Any?
    onMain {
      fixture.messenger.call("vaultInspect", arguments: ["version": 2]) {
        response = $0
        done.fulfill()
      }
    }
    let first = try XCTUnwrap(waitForChallenge(in: fixture.messenger))
    let firstToken = (first["token"] as? FlutterStandardTypedData)?.data
    let operation = try XCTUnwrap(first["operation"] as? String)
    let token = try XCTUnwrap(first["token"] as? FlutterStandardTypedData)
    _ = onMain {
      fixture.messenger.secretCall("verify", arguments: [
        "version": 1, "operation": operation, "token": token,
        "method": "pin", "primary": FlutterStandardTypedData(bytes: Data("abc".utf8)),
        "confirmation": NSNull(),
      ])
    }
    wait(for: [done], timeout: 5)
    XCTAssertEqual((response as? [String: Any])?["status"] as? String, "cancelled")

    // Next unlock must NOT get vault_busy.
    let secondDone = expectation(description: "second unlock succeeded")
    var secondResponse: Any?
    onMain {
      fixture.messenger.call("vaultInspect", arguments: ["version": 2]) {
        secondResponse = $0
        secondDone.fulfill()
      }
    }
    let second = try XCTUnwrap(waitForChallenge(in: fixture.messenger, excludingToken: firstToken))
    try submitPIN([1, 2, 3, 4, 5, 6], challenge: second, in: fixture.messenger)
    wait(for: [secondDone], timeout: 5)
    XCTAssertEqual((secondResponse as? [String: Any])?["status"] as? String, "opened")
  }

  func testPendingProbeRestoresPINAndAllowsCancellation() throws {
    let fixture = try makeFixture()
    defer { tearDownFixture(fixture) }
    let relay = fixture.bridge.testRustCredentialRelay
    let restored = expectation(description: "worker restored pending probe")
    let done = expectation(description: "cancel settled")
    var held: IOSWalletPIN?
    relay.testRetryProbe = { true }
    relay.testProbeRestored = { pin in held = pin; restored.fulfill() }
    onMain {
      fixture.messenger.call("vaultInspect", arguments: ["version": 2]) { _ in done.fulfill() }
    }
    let challenge = try XCTUnwrap(waitForChallenge(in: fixture.messenger))
    try submitPIN([1, 2, 3, 4, 5, 6], challenge: challenge, in: fixture.messenger)
    wait(for: [restored], timeout: 5)
    XCTAssertTrue(held?.isComplete == true)
    onMain { relay.cancel(reason: VAULT_CREDENTIAL_REASON_USER) }
    wait(for: [done], timeout: 5)
    XCTAssertTrue(held?.testBackingBytesAllZero == true)
  }

  func testUnlockProbeTakesSoleOwnershipOfPINBeforeMainCanErase() throws {
    let fixture = try makeFixture()
    defer { tearDownFixture(fixture) }

    let probeHolding = expectation(description: "probe took sole ownership of PIN")
    let releaseProbe = DispatchSemaphore(value: 0)
    var takenPIN: IOSWalletPIN?
    fixture.bridge.testRustCredentialRelay.testBeforeProbeCall = { pin in
      takenPIN = pin
      probeHolding.fulfill()
      _ = releaseProbe.wait(timeout: .now() + 3)
    }
    defer {
      fixture.bridge.testRustCredentialRelay.testBeforeProbeCall = nil
      releaseProbe.signal()
    }

    let done = expectation(description: "unlock settled after cancel during probe")
    var response: Any?
    onMain {
      fixture.messenger.call("vaultInspect", arguments: ["version": 2]) {
        response = $0
        done.fulfill()
      }
    }
    let challenge = try XCTUnwrap(waitForChallenge(in: fixture.messenger))
    try submitPIN([1, 2, 3, 4, 5, 6], challenge: challenge, in: fixture.messenger)

    wait(for: [probeHolding], timeout: 5)
    // Cancel on main while PROBE holds the PIN: must NOT zero takenPIN before probe reads it.
    onMain { fixture.bridge.testRustCredentialRelay.cancel(reason: VAULT_CREDENTIAL_REASON_USER) }
    XCTAssertTrue(takenPIN?.isComplete == true, "Main cancel must not erase PIN already taken by PROBE")
    XCTAssertFalse(takenPIN?.testBackingBytesAllZero ?? true)
    releaseProbe.signal()
    wait(for: [done], timeout: 5)

    XCTAssertNotNil(response)
    XCTAssertTrue(takenPIN?.testBackingBytesAllZero == true, "PROBE must erase PIN after finishing")
    XCTAssertFalse(fixture.coordinator.hasCleanupFault)
  }

  func testRelayHoldsOnExplicitRetryDelayUntilTimerFires() throws {
    let gate = IOSVaultStorageGate()
    let owner = try gate.reserveOwner()
    let use = try owner.acquireUse()
    let mockWork = IsolatedPrivateWork(ticket: 50)
    let workEffects = IOSPrivateWorkEffects { _ in mockWork }
    let work = try XCTUnwrap(workEffects.begin(VAULT_WORK_CREDENTIAL) { _ in })

    var scheduledCallback: (() -> Void)?
    var scheduledDelay: TimeInterval?
    var wakes = 0
    var current = VaultCredentialSnapshot(
      ticket: 50, action: VAULT_CREDENTIAL_ACTION_STEP, revision: 2,
      outcome: VAULT_CREDENTIAL_OUTCOME_NONE, flags: 0, retry_delay_ms: 50
    )
    let relay = IOSRustCredentialRelay(
      worker: DispatchQueue(label: "rust-cred-retry-delay-test"),
      workEffects: workEffects,
      storageGate: gate,
      schedule: { delay, callback in
        scheduledDelay = delay
        scheduledCallback = callback
        return {}
      },
      effects: .init(
        readRoot: { _ in },
        readPolicy: { _ in (false, VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL) },
        evaluateBiometric: { _, _ in VAULT_CREDENTIAL_BIOMETRIC_NOT_CONFIGURED },
        retireBiometric: { _ in },
        ensureSecurityLog: { true },
        onDeleteCompleted: {},
        biometryDisplayName: { "Face ID" },
        lockAfterCancelledUnlock: {},
        unlockCompletedPayload: { nil },
        selectedSession: { nil },
        clock: { Data(repeating: 1, count: 24) },
        safe: { true },
        sendRevoked: { _, _ in },
        applyResult: { _ in },
        wake: { wakes += 1 }
      ),
      readSnapshot: { _ in current }
    )
    let done = expectation(description: "settled after retry timer")
    onMain {
      relay.testSyncSynthetic(id: String(repeating: "e", count: 64), ticket: 50,
                              work: work, storageOwner: owner, storageUse: use) { _ in done.fulfill() }
      XCTAssertEqual(scheduledDelay ?? 0, 0.05, accuracy: 0.001)
      XCTAssertEqual(wakes, 0, "Timer must not fire synchronously")
      XCTAssertTrue(relay.hasActiveFlow)

      current = VaultCredentialSnapshot(ticket: 50, action: 0, revision: 3,
                                        outcome: VAULT_CREDENTIAL_OUTCOME_CANCELLED,
                                        flags: 0, retry_delay_ms: 0)
      scheduledCallback?()
    }
    wait(for: [done], timeout: 3)
    XCTAssertEqual(wakes, 1, "Relay timer must send WAKE and re-read snapshot")
  }

  func testRelaySendsOperationRevokedExpiredAtKeypad() throws {
    let gate = IOSVaultStorageGate()
    let owner = try gate.reserveOwner()
    let use = try owner.acquireUse()
    let mockWork = IsolatedPrivateWork(ticket: 51)
    let workEffects = IOSPrivateWorkEffects { _ in mockWork }
    let work = try XCTUnwrap(workEffects.begin(VAULT_WORK_CREDENTIAL) { _ in })

    var revokedReason: String?
    let revoked = expectation(description: "operationRevoked expired sent")
    let relay = IOSRustCredentialRelay(
      worker: DispatchQueue(label: "rust-cred-expiry-test"),
      workEffects: workEffects,
      storageGate: gate,
      effects: .init(
        readRoot: { _ in },
        readPolicy: { _ in (false, VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL) },
        evaluateBiometric: { _, _ in VAULT_CREDENTIAL_BIOMETRIC_NOT_CONFIGURED },
        retireBiometric: { _ in },
        ensureSecurityLog: { true },
        onDeleteCompleted: {},
        biometryDisplayName: { "Face ID" },
        lockAfterCancelledUnlock: {},
        unlockCompletedPayload: { nil },
        selectedSession: { nil },
        clock: { Data(repeating: 1, count: 24) },
        safe: { true },
        sendRevoked: { _, reason in revokedReason = reason; revoked.fulfill() },
        applyResult: { _ in },
        wake: {}
      ),
      readSnapshot: { _ in
        VaultCredentialSnapshot(ticket: 51, action: 0, revision: 4,
                                outcome: VAULT_CREDENTIAL_OUTCOME_EXPIRED,
                                flags: 0, retry_delay_ms: 0)
      }
    )
    onMain {
      relay.testSyncSynthetic(id: String(repeating: "f", count: 64), ticket: 51,
                              work: work, storageOwner: owner, storageUse: use, reply: nil)
    }
    wait(for: [revoked], timeout: 3)
    XCTAssertFalse(mockWork.faulted)
    XCTAssertEqual(revokedReason, "expired")
  }

  func testRelayMapsGenericBiometricsUnavailableToOSKindText() throws {
    for (osName, expected): (String, String) in [
      ("Face ID", "faceIDUnavailable"),
      ("Touch ID", "touchIDUnavailable"),
      ("Biometrics", "biometricsUnavailable"),
    ] {
      let gate = IOSVaultStorageGate()
      let mockWork = IsolatedPrivateWork(ticket: 52)
      let workEffects = IOSPrivateWorkEffects { _ in mockWork }
      let relay = IOSRustCredentialRelay(
        worker: DispatchQueue(label: "rust-cred-biometry-text-test"),
        workEffects: workEffects,
        storageGate: gate,
        effects: .init(
          readRoot: { _ in },
          readPolicy: { _ in (false, VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL) },
          evaluateBiometric: { _, _ in VAULT_CREDENTIAL_BIOMETRIC_NOT_CONFIGURED },
          retireBiometric: { _ in },
          ensureSecurityLog: { true },
          onDeleteCompleted: {},
          biometryDisplayName: { osName },
          lockAfterCancelledUnlock: {},
          unlockCompletedPayload: { nil },
          selectedSession: { nil },
          clock: { Data(repeating: 1, count: 24) },
          safe: { true },
          sendRevoked: { _, _ in },
          applyResult: { _ in },
          wake: {}
        )
      )
      XCTAssertEqual(relay.testFeedbackWire(VAULT_CREDENTIAL_FEEDBACK_BIOMETRICS_UNAVAILABLE), expected)
      XCTAssertNil(relay.testFeedbackWire(999))
    }
  }

  private final class IsolatedPrivateWork: IOSPrivateWork {
    let ticket: UInt64
    private(set) var faulted = false
    private(set) var ended = false
    init(ticket: UInt64) { self.ticket = ticket }
    func begin() -> UInt64? { ticket }
    func phase(_ ticket: UInt64, _ phase: UInt32) -> Bool { true }
    func retirement(_ ticket: UInt64) -> IOSPrivateWorkRetirement { .live }
    func retained(_ ticket: UInt64, facts: UInt32) -> Bool { false }
    func end(_ ticket: UInt64) { ended = true }
    func fault() { faulted = true }
  }

  private func makeIsolatedRelay(
    gate: IOSVaultStorageGate,
    workEffects: IOSPrivateWorkEffects,
    snapshot: @escaping (UInt64) -> VaultCredentialSnapshot
  ) -> IOSRustCredentialRelay {
    IOSRustCredentialRelay(
      worker: DispatchQueue(label: "rust-cred-relay-release-pending-test"),
      workEffects: workEffects,
      storageGate: gate,
      effects: .init(
        readRoot: { _ in },
        readPolicy: { _ in (false, VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL) },
        evaluateBiometric: { _, _ in VAULT_CREDENTIAL_BIOMETRIC_NOT_CONFIGURED },
        retireBiometric: { _ in },
        ensureSecurityLog: { true },
        onDeleteCompleted: {},
        biometryDisplayName: { "Face ID" },
        lockAfterCancelledUnlock: {},
        unlockCompletedPayload: { nil },
        selectedSession: { nil },
        clock: { Data(repeating: 1, count: 24) },
        safe: { true },
        sendRevoked: { _, _ in },
        applyResult: { _ in },
        wake: {}
      ),
      readSnapshot: snapshot
    )
  }

  func testReleasePendingCleanupUncertainThenCancelledDoesNotLatchFault() throws {
    let gate = IOSVaultStorageGate()
    let owner = try gate.reserveOwner()
    let use = try owner.acquireUse()
    let mockWork = IsolatedPrivateWork(ticket: 42)
    let workEffects = IOSPrivateWorkEffects { _ in mockWork }
    let work = try XCTUnwrap(workEffects.begin(VAULT_WORK_CREDENTIAL) { _ in })

    var current = VaultCredentialSnapshot(
      ticket: 42, action: 0, revision: 0,
      outcome: VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN,
      flags: VAULT_CREDENTIAL_FLAG_RELEASE_PENDING, retry_delay_ms: 0
    )
    let relay = makeIsolatedRelay(gate: gate, workEffects: workEffects, snapshot: { _ in current })

    let settled = expectation(description: "cancelled after release pending clears")
    var terminal: [String: Any]?
    onMain {
      relay.testSyncSynthetic(
        id: String(repeating: "a", count: 64),
        ticket: 42,
        work: work,
        storageOwner: owner,
        storageUse: use
      ) { value in
        terminal = value as? [String: Any]
        settled.fulfill()
      }
      XCTAssertTrue(relay.hasActiveFlow, "RELEASE_PENDING must keep flow live even on CLEANUP_UNCERTAIN")
      XCTAssertFalse(mockWork.faulted)
      XCTAssertFalse(mockWork.ended)
      XCTAssertFalse(gate.hasCleanupFault)
      XCTAssertNil(terminal)

      current = VaultCredentialSnapshot(
        ticket: 42, action: 0, revision: 0,
        outcome: VAULT_CREDENTIAL_OUTCOME_CANCELLED, flags: 0, retry_delay_ms: 0
      )
      relay.sync()
    }
    wait(for: [settled], timeout: 3)

    XCTAssertFalse(onMain { relay.hasActiveFlow })
    XCTAssertTrue(mockWork.ended)
    XCTAssertFalse(mockWork.faulted)
    XCTAssertFalse(gate.hasCleanupFault)
    XCTAssertEqual(terminal?["next"] as? String, "done")
    XCTAssertEqual((terminal?["result"] as? [String: Any])?["outcome"] as? String, "cancelled")
  }

  func testCleanupUncertainWithReleasePendingClearLatchesPermanentFault() throws {
    try assertTerminalFault(VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN)
  }

  func testTerminalStorageBlocksSubsequentOwners() throws {
    try assertTerminalFault(VAULT_CREDENTIAL_OUTCOME_STORAGE)
  }

  private func assertTerminalFault(_ outcome: UInt32) throws {
    let gate = IOSVaultStorageGate()
    let owner = try gate.reserveOwner()
    let use = try owner.acquireUse()
    let mockWork = IsolatedPrivateWork(ticket: 43)
    let workEffects = IOSPrivateWorkEffects { _ in mockWork }
    let work = try XCTUnwrap(workEffects.begin(VAULT_WORK_CREDENTIAL) { _ in })

    let relay = makeIsolatedRelay(
      gate: gate,
      workEffects: workEffects,
      snapshot: { _ in
        VaultCredentialSnapshot(
          ticket: 43, action: 0, revision: 0,
          outcome: outcome, flags: 0, retry_delay_ms: 0
        )
      }
    )

    let settled = expectation(description: "cleanup uncertain latched")
    var terminal: [String: Any]?
    onMain {
      relay.testSyncSynthetic(
        id: String(repeating: "b", count: 64),
        ticket: 43,
        work: work,
        storageOwner: owner,
        storageUse: use
      ) { value in
        terminal = value as? [String: Any]
        settled.fulfill()
      }
    }
    wait(for: [settled], timeout: 3)

    XCTAssertFalse(onMain { relay.hasActiveFlow })
    XCTAssertTrue(mockWork.ended)
    XCTAssertTrue(mockWork.faulted)
    XCTAssertTrue(gate.hasCleanupFault)
    XCTAssertEqual(terminal?["next"] as? String, "failed")
    XCTAssertEqual(terminal?["code"] as? String, "cleanupUncertain")
  }

  func testUnlockWithOffset12CorruptedDocumentReportsCustodyCorruptWithoutBlockingStorageGate() throws {
    let fixture = try makeFixture()
    defer { tearDownFixture(fixture) }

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

    let done = expectation(description: "corrupt unlock failed cleanly")
    var response: Any?
    onMain {
      fixture.messenger.call("vaultInspect", arguments: ["version": 2]) {
        response = $0
        done.fulfill()
      }
    }
    let challenge = try XCTUnwrap(waitForChallenge(in: fixture.messenger))
    try submitPIN([1, 2, 3, 4, 5, 6], challenge: challenge, in: fixture.messenger)
    wait(for: [done], timeout: 5)

    let error = try XCTUnwrap(response as? FlutterError)
    XCTAssertEqual(error.code, "vault_custody_corrupt")
    XCTAssertEqual(try Data(contentsOf: documentURL), corrupted)
    XCTAssertFalse(fixture.coordinator.hasCleanupFault)
    XCTAssertFalse(fixture.bridge.storageGate.hasCleanupFault)
    XCTAssertEqual(try competingRustBeginOutcome(), VAULT_CREDENTIAL_OUTCOME_NONE)
  }
}
