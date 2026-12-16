import Flutter
import Foundation
import LocalAuthentication
import Security
import XCTest
import UIKit
@testable import Runner

private final class BiometricAvailabilityContext: LAContext {
  let failure: LAError.Code?
  let sensor: LABiometryType
  init(_ failure: LAError.Code?, sensor: LABiometryType = .faceID) {
    self.failure = failure; self.sensor = sensor
    super.init()
  }
  override var biometryType: LABiometryType { sensor }
  override var evaluatedPolicyDomainState: Data? { Data([1]) }
  override func canEvaluatePolicy(_ policy: LAPolicy,
                                 error: NSErrorPointer) -> Bool {
    error?.pointee = failure.map { NSError(domain: LAError.errorDomain, code: $0.rawValue) }
    return failure == nil
  }
}

private final class BiometricSettingsClock {
  var now: TimeInterval = IOSMonotonicClock.now()
}

private final class BiometricSettingsHarness {
  let gate = IOSVaultStorageGate()
  let identity: IOSWalletCredentialIdentity
  let lifetime: NativeBridge.WalletAuthorizationDeadline
  let deadline: TimeInterval
  let presenter = UIViewController()
  let window: UIWindow
  let previousWindow: UIWindow?
  let worker = DispatchQueue(label: "test.biometric.settings.\(UUID().uuidString)")
  let clock = BiometricSettingsClock()
  let credentials = CredentialProtocolTestClient()

  var foreground = true
  var selectionCurrent = true
  var captureState = IOSBiometricSettingsOperation.CaptureState.safe
  var enabled = false
  var providerRead: (() -> Void)?
  var readFailure: IOSVaultFailure?
  var releaseFailure: IOSVaultFailure?
  var configureStarted: ((Bool, @escaping () -> Bool) -> Void)?
  var configureCompletion: ((Result<Void, IOSVaultFailure>) -> Void)?
  var removalAuthorization: IOSVaultBiometrics.RemovalAuthorization = .authorized
  var removalFailure: IOSVaultFailure?
  var removalStarted: ((@escaping () -> Bool) -> Void)?
  var removalRelease: DispatchSemaphore?
  var fallbackAttempt: IOSWalletPINAttemptFlow.Attempt?
  var fallbackCalls = 0
  var retireFailure: IOSVaultFailure?
  var retireStarted: ((IOSWalletCredentialIdentity) -> Void)?
  var retireRelease: DispatchSemaphore?
  var retiredIdentities: [IOSWalletCredentialIdentity] = []
  var releasedAuthorizations: [Data] = []
  var operation: IOSBiometricSettingsOperation!

  init(signingPolicyUpdate: ((@escaping () -> Bool) throws -> Void)? = nil) throws {
    var bytes = [UInt8](repeating: 0x42, count: 17)
    bytes[0] = IOSWalletCredentialMethod.pin.rawValue
    identity = try bytes.withUnsafeBufferPointer { try IOSWalletCredentialIdentity($0) }

    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive })
    previousWindow = scene.windows.first { $0.isKeyWindow }
    window = UIWindow(windowScene: scene)
    window.rootViewController = presenter
    window.makeKeyAndVisible()
    presenter.loadViewIfNeeded()

    lifetime = NativeBridge.WalletAuthorizationDeadline(now: { [clock] in clock.now })
    lifetime.beginCredentialAttempt()
    deadline = try XCTUnwrap(lifetime.successfulAttemptDeadline)

    let owner = try gate.reserveOwner()
    let use = try owner.acquireUse()
    let provider = IOSBiometricSettingsProvider(
      isEnabled: { [weak self] identity in
        guard let self else { throw IOSVaultFailure.cancelled }
        XCTAssertEqual(identity, self.identity)
        self.providerRead?()
        if let failure = self.readFailure { throw failure }
        return self.enabled
      },
      configure: { [weak self] identity, enable, current, completion in
        guard let self else { completion(.failure(.cancelled)); return }
        XCTAssertEqual(identity, self.identity)
        self.configureCompletion = { [weak self] result in
          if case .success = result { self?.enabled = enable }
          completion(result)
        }
        self.configureStarted?(enable, current)
      },
      authorizeRemoval: { [weak self] identity, current in
        guard let self else { throw IOSVaultFailure.storage }
        XCTAssertEqual(identity, self.identity)
        self.removalStarted?(current)
        if let release = self.removalRelease,
           release.wait(timeout: .now() + 8) != .success { throw IOSVaultFailure.storage }
        if let failure = self.removalFailure { throw failure }
        return self.removalAuthorization
      },
      retire: { [weak self] identity in
        guard let self else { throw IOSVaultFailure.storage }
        self.retiredIdentities.append(identity)
        self.retireStarted?(identity)
        if let retireRelease = self.retireRelease {
          guard retireRelease.wait(timeout: .now() + 8) == .success else {
            throw IOSVaultFailure.storage
          }
        }
        if let failure = self.retireFailure { throw failure }
        self.enabled = false
      })
    operation = IOSBiometricSettingsOperation(
      owner: owner, use: use, identity: identity,
      lifetime: lifetime, deadline: deadline,
      presenter: presenter, worker: worker, provider: provider,
      selectionIsCurrent: { [weak self] in self?.selectionCurrent == true },
      foregroundAdmission: { [weak self] in self?.foreground == true },
      signingPolicyUpdate: signingPolicyUpdate,
      authorization: signingPolicyUpdate == nil ? nil : Data(repeating: 0xA5, count: 32),
      releaseAuthorization: { [weak self] authorization in
        self?.releasedAuthorizations.append(authorization)
        if let failure = self?.releaseFailure { throw failure }
      }, presentCredential: { [weak self] prompt, _ in
        guard let self else { throw IOSVaultFailure.cancelled }
        try self.credentials.present(prompt)
      }, fallbackAttempt: { [weak self] pin, current in
        guard let self else { throw IOSVaultFailure.storage }
        self.fallbackCalls += 1
        guard let attempt = self.fallbackAttempt else {
          XCTFail("No credential fallback was expected"); throw IOSVaultFailure.storage
        }
        return try attempt(pin, current)
      })
    operation.testCaptureState = { [weak self] in self?.captureState ?? .unknown }
  }

  func closeWindow() {
    credentials.close()
    window.isHidden = true
    window.rootViewController = nil
    previousWindow?.makeKeyAndVisible()
  }
}

final class BiometricSettingsTests: XCTestCase {
  func testUnavailableAuthenticationRetainsEnrollmentAndRequiresItAgainAfterAccessReturns() throws {
    let bytes = [IOSWalletCredentialMethod.pin.rawValue] + [UInt8](repeating: 0x42, count: 16)
    let identity = try bytes.withUnsafeBufferPointer { try IOSWalletCredentialIdentity($0) }
    let record = try IOSVaultBiometrics.BindingRecord(
      domainState: Data([1]), signingPolicy: .credentialThenBiometrics).encoded()
    for sensor: LABiometryType in [.faceID, .touchID] {
      var failure: LAError.Code? = .biometryNotAvailable
      var contexts = 0
      var presentations: [IOSVaultBiometrics.Presentation] = []
      let provider = IOSVaultBiometrics(
        copyItem: { _, result in result?.pointee = record as CFData; return errSecSuccess },
        deleteItem: { _ in XCTFail("Temporary unavailability must not retire enrollment"); return errSecSuccess },
        authenticationContext: {
          contexts += 1
          return BiometricAvailabilityContext(failure, sensor: sensor)
        })
      for code: LAError.Code in [.biometryNotAvailable, .biometryLockout] {
        failure = code
        XCTAssertThrowsError(try provider.authenticateIfEnabled(identity, current: { true }) {
          presentations.append($0)
        }) { XCTAssertEqual($0 as? IOSVaultFailure, .unavailable) }
        XCTAssertTrue(try provider.isEnabled(identity))
        XCTAssertEqual(try provider.signingPolicy(identity), .credentialThenBiometrics)
      }
      XCTAssertEqual(presentations.map(\.availability), [.unavailable, .lockedOut])
      XCTAssertEqual(Set(presentations.map(\.displayName)), [sensor == .faceID ? "Face ID" : "Touch ID"])
      failure = nil
      XCTAssertThrowsError(try provider.authenticateIfEnabled(identity, current: { true }) {
        XCTAssertEqual($0.availability, .available)
        // Access has returned: the enrolled second factor is still required.
        throw IOSVaultFailure.cancelled
      }) { XCTAssertEqual($0 as? IOSVaultFailure, .cancelled) }
      XCTAssertEqual(contexts, 3, "Every attempt must use a fresh OS context")
    }
  }

  func testProtectedItemReadsRequireExactly32BytesAndLeaveTheReturnedItemUntouched() throws {
    let bytes = [IOSWalletCredentialMethod.pin.rawValue] + [UInt8](repeating: 0x42, count: 16)
    let identity = try bytes.withUnsafeBufferPointer { try IOSWalletCredentialIdentity($0) }
    let record = try IOSVaultBiometrics.BindingRecord(
      domainState: Data([1]), signingPolicy: .credentialThenBiometrics).encoded()
    enum Exit: Equatable { case accepted, length(Int), notData, superseded }
    for removal in [false, true] {
      for exit in [Exit.accepted, .length(0), .length(31), .length(33), .notData, .superseded] {
        let length: Int
        if case .length(let count) = exit { length = count } else { length = 32 }
        let original = [UInt8](repeating: 0xA5, count: length)
        let item = NSMutableData(bytes: original, length: length)
        let lock = NSLock()
        var current = true
        let isCurrent: () -> Bool = { lock.lock(); defer { lock.unlock() }; return current }
        var protectedReads = 0
        let provider = IOSVaultBiometrics(
          copyItem: { query, result in
            let service = (query as! [String: Any])[kSecAttrService as String] as? String
            guard service == "com.keplr.vizor.vault.biometric.v1" else {
              result?.pointee = record as CFData; return errSecSuccess
            }
            protectedReads += 1
            if exit == .superseded { lock.lock(); current = false; lock.unlock() }
            result?.pointee = exit == .notData ? ("not a data item" as CFString) as CFTypeRef : item as CFTypeRef
            return errSecSuccess
          },
          deleteItem: { _ in XCTFail("A protected read must not retire enrollment"); return errSecSuccess },
          authenticationContext: { BiometricAvailabilityContext(nil) })
        let read: () throws -> Void = {
          if removal {
            let authorization = try provider.authorizeRemoval(identity, current: isCurrent)
            XCTAssertEqual(authorization, .authorized)
          } else {
            let retired = try provider.authenticateIfEnabled(identity, current: isCurrent)
            XCTAssertFalse(retired)
          }
        }
        switch exit {
        case .accepted: XCTAssertNoThrow(try read())
        case .length, .notData:
          XCTAssertThrowsError(try read()) { XCTAssertEqual($0 as? IOSVaultFailure, .storage) }
        case .superseded:
          XCTAssertThrowsError(try read()) { XCTAssertEqual($0 as? IOSVaultFailure, .cancelled) }
        }
        XCTAssertEqual(protectedReads, 1)
        XCTAssertEqual(item as Data, Data(original),
          "The OS-returned item is released, never written, after \(exit)")
      }
    }
  }

  func testRemovedDevicePasscodeRetiresEnrollmentOnlyAfterVerifiedKeychainCleanup() throws {
    let bytes = [IOSWalletCredentialMethod.pin.rawValue] + [UInt8](repeating: 0x42, count: 16)
    let identity = try bytes.withUnsafeBufferPointer { try IOSWalletCredentialIdentity($0) }
    let record = try IOSVaultBiometrics.BindingRecord(
      domainState: Data([1]), signingPolicy: .credentialThenBiometrics).encoded()
    for cleanupFails in [false, true] {
      var markerExists = true
      var deletes = 0
      let provider = IOSVaultBiometrics(
        copyItem: { _, result in
          guard markerExists else { return errSecItemNotFound }
          result?.pointee = record as CFData; return errSecSuccess
        }, deleteItem: { _ in
          deletes += 1
          if cleanupFails { return errSecNotAvailable }
          if deletes == 2 { markerExists = false }
          return errSecSuccess
        }, authenticationContext: { BiometricAvailabilityContext(.passcodeNotSet) })
      if cleanupFails {
        XCTAssertThrowsError(try provider.authenticateIfEnabled(identity, current: { true })) {
          XCTAssertEqual($0 as? IOSVaultFailure, .storage)
        }
        XCTAssertTrue(try provider.isEnabled(identity))
      } else {
        XCTAssertTrue(try provider.authenticateIfEnabled(identity, current: { true }))
        XCTAssertFalse(try provider.isEnabled(identity))
        XCTAssertEqual(try provider.signingPolicy(identity), .credential)
        XCTAssertEqual(deletes, 2)
      }
    }
  }

  func testRemovalFallbackRequiresConfirmedBiometricUnavailability() throws {
    for code in [LAError.Code.biometryNotAvailable, .biometryNotEnrolled, .biometryLockout, .passcodeNotSet] {
      let error = NSError(domain: LAError.errorDomain, code: code.rawValue)
      XCTAssertEqual(try IOSVaultBiometrics.removalAvailability(error, current: true), .credentialRequired)
      XCTAssertThrowsError(try IOSVaultBiometrics.removalAvailability(error, current: false)) {
        XCTAssertEqual($0 as? IOSVaultFailure, .cancelled)
      }
    }
    for code in [LAError.Code.userCancel, .appCancel, .systemCancel, .authenticationFailed, .userFallback, .notInteractive] {
      XCTAssertThrowsError(try IOSVaultBiometrics.removalAvailability(
        NSError(domain: LAError.errorDomain, code: code.rawValue), current: true)) {
        XCTAssertEqual($0 as? IOSVaultFailure, .cancelled)
      }
    }
    XCTAssertThrowsError(try IOSVaultBiometrics.removalAvailability(nil, current: true)) {
      XCTAssertEqual($0 as? IOSVaultFailure, .storage)
    }
    XCTAssertEqual(try IOSVaultBiometrics.removalStatus(errSecItemNotFound, policyError: nil, current: true), .credentialRequired)
    XCTAssertEqual(try IOSVaultBiometrics.removalStatus(errSecAuthFailed,
      policyError: NSError(domain: LAError.errorDomain, code: LAError.biometryLockout.rawValue), current: true), .credentialRequired)
    for status in [errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed] {
      XCTAssertThrowsError(try IOSVaultBiometrics.removalStatus(status, policyError: nil, current: true)) {
        XCTAssertEqual($0 as? IOSVaultFailure, .cancelled)
      }
    }
    XCTAssertThrowsError(try IOSVaultBiometrics.removalStatus(errSecNotAvailable, policyError: nil, current: true)) {
      XCTAssertEqual($0 as? IOSVaultFailure, .storage)
    }
  }

  func testSigningPolicyChannelRequestRejectsSubstitutedFieldsAndTypes() {
    XCTAssertEqual(IOSSigningAuthorizationPolicy.request([
      "version": 1, "policy": "credential"]), .credential)
    XCTAssertEqual(IOSSigningAuthorizationPolicy.request([
      "version": 1, "policy": "credentialThenBiometrics"]), .credentialThenBiometrics)
    let invalid: [Any?] = [
      nil, [String: Any](),
      ["version": true, "policy": "credential"],
      ["version": 1.0, "policy": "credential"],
      ["version": "1", "policy": "credential"],
      ["version": 2, "policy": "credential"],
      ["version": 1, "policy": "pin"],
      ["version": 1, "policy": NSNull()],
      ["version": 1, "policy": "credential", "skipBiometrics": true],
    ]
    for arguments in invalid {
      XCTAssertNil(IOSSigningAuthorizationPolicy.request(arguments))
    }
  }

  private enum Interruption: CaseIterable {
    case background, capture, cancel, expiry
  }

  private func onMain<T>(_ body: () throws -> T) rethrows -> T {
    if Thread.isMainThread { return try body() }
    return try DispatchQueue.main.sync(execute: body)
  }

  private func assertBusy(_ gate: IOSVaultStorageGate, file: StaticString = #filePath,
                          line: UInt = #line) {
    XCTAssertThrowsError(try gate.reserveOwner(), file: file, line: line) {
      XCTAssertEqual($0 as? IOSVaultFailure, .busy, file: file, line: line)
    }
  }

  private func assertCancelled(_ result: Result<Void, IOSVaultFailure>?,
                               file: StaticString = #filePath, line: UInt = #line) {
    guard case .failure(let failure)? = result else {
      XCTFail("Expected cancellation", file: file, line: line)
      return
    }
    XCTAssertEqual(failure, .cancelled, file: file, line: line)
  }

  func testSigningPolicyUpdateBypassesEnrollmentConfirmationAndPreservesEnrollment() throws {
    let updated = expectation(description: "policy writer called")
    let completed = expectation(description: "policy update completed")
    var writes = 0
    let harness = try onMain { try BiometricSettingsHarness(signingPolicyUpdate: { current in
      XCTAssertTrue(current())
      writes += 1
      updated.fulfill()
    }) }
    defer { onMain { harness.closeWindow() } }
    harness.enabled = true
    harness.providerRead = { XCTFail("A policy update must not read or toggle enrollment") }
    harness.configureStarted = { _, _ in XCTFail("A policy update must not configure enrollment") }
    var result: Result<Void, IOSVaultFailure>?
    onMain { harness.operation.start { result = $0; completed.fulfill() } }
    wait(for: [updated, completed], timeout: 8)
    guard case .success? = result else { return XCTFail("Expected policy update success") }
    XCTAssertEqual(writes, 1)
    XCTAssertTrue(harness.enabled)
    XCTAssertTrue(harness.retiredIdentities.isEmpty)
    XCTAssertEqual(harness.releasedAuthorizations, [Data(repeating: 0xA5, count: 32)])
    let successor = try harness.gate.reserveOwner()
    successor.close()
  }

  func testSigningPolicyWaitsForForegroundAndPublishesOnlyOnce() throws {
    let prepared = expectation(description: "policy preparation drained")
    let completed = expectation(description: "foreground policy completed")
    var writes = 0
    let harness = try onMain { try BiometricSettingsHarness(signingPolicyUpdate: { current in
      XCTAssertTrue(current()); writes += 1
    }) }
    defer { onMain { harness.closeWindow() } }
    harness.foreground = false
    onMain {
      harness.operation.start { result in
        guard case .success = result else { return XCTFail("Expected foreground success") }
        completed.fulfill()
      }
      harness.worker.async { DispatchQueue.main.async { prepared.fulfill() } }
    }
    wait(for: [prepared], timeout: 8)
    XCTAssertEqual(writes, 0)
    assertBusy(harness.gate)
    onMain {
      harness.foreground = true
      harness.operation.resume()
      harness.operation.resume()
    }
    wait(for: [completed], timeout: 8)
    XCTAssertEqual(writes, 1)
    XCTAssertTrue(harness.retiredIdentities.isEmpty)
  }

  func testSigningPolicyResumesWhenApplicationActivatesAfterSceneReturn() throws {
    let prepared = expectation(description: "policy preparation drained before activation")
    let completed = expectation(description: "application activation completes policy save")
    var writes = 0
    let harness = try onMain { try BiometricSettingsHarness(signingPolicyUpdate: { current in
      XCTAssertTrue(current())
      writes += 1
    }) }
    defer { onMain { harness.operation.revoke(); harness.closeWindow() } }
    harness.foreground = false
    var result: Result<Void, IOSVaultFailure>?
    onMain {
      harness.operation.start { result = $0; completed.fulfill() }
      harness.worker.async { DispatchQueue.main.async { prepared.fulfill() } }
    }
    wait(for: [prepared], timeout: 8)
    onMain {
      // A scene callback can arrive while UIApplication is still inactive.
      harness.operation.resume()
      XCTAssertEqual(writes, 0)
      XCTAssertTrue(harness.operation.isCurrent)
      harness.foreground = true
      NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification,
                                      object: UIApplication.shared)
    }
    wait(for: [completed], timeout: 2)
    guard case .success? = result else { return XCTFail("Expected policy save after application activation") }
    XCTAssertEqual(writes, 1)
    XCTAssertTrue(harness.retiredIdentities.isEmpty)
    let successor = try harness.gate.reserveOwner()
    successor.close()
  }

  func testWaitingSigningPolicyRevocationCannotWriteOrRetireEnrollment() throws {
    for interruption in Interruption.allCases {
      let prepared = expectation(description: "policy preparation drained \(interruption)")
      let completed = expectation(description: "waiting policy cancelled \(interruption)")
      var writes = 0
      let harness = try onMain { try BiometricSettingsHarness(signingPolicyUpdate: { _ in writes += 1 }) }
      defer { onMain { harness.closeWindow() } }
      harness.enabled = true
      harness.foreground = false
      var result: Result<Void, IOSVaultFailure>?
      onMain {
        harness.operation.start { result = $0; completed.fulfill() }
        harness.worker.async { DispatchQueue.main.async { prepared.fulfill() } }
      }
      wait(for: [prepared], timeout: 8)
      assertBusy(harness.gate)
      onMain {
        switch interruption {
        case .background, .cancel: harness.operation.revoke()
        case .capture:
          harness.captureState = .captured
          harness.operation.captureProtectionChanged()
        case .expiry:
          harness.clock.now = harness.deadline
          harness.operation.resume()
        }
      }
      wait(for: [completed], timeout: 8)
      assertCancelled(result)
      XCTAssertEqual(writes, 0)
      XCTAssertTrue(harness.enabled)
      XCTAssertTrue(harness.retiredIdentities.isEmpty)
      let successor = try harness.gate.reserveOwner()
      successor.close()
    }
  }

  func testQueuedSigningPolicyRetainsOwnerUntilWorkerDrainsAfterRevocation() throws {
    for interruption in Interruption.allCases {
      let workerHeld = expectation(description: "policy worker held \(interruption)")
      let prepared = expectation(description: "policy work admitted \(interruption)")
      let completed = expectation(description: "queued policy cancelled \(interruption)")
      let release = DispatchSemaphore(value: 0)
      var writes = 0
      let harness = try onMain { try BiometricSettingsHarness(signingPolicyUpdate: { _ in writes += 1 }) }
      defer { onMain { harness.closeWindow() } }
      harness.enabled = true
      var result: Result<Void, IOSVaultFailure>?
      onMain {
        harness.operation.start { result = $0; completed.fulfill() }
        // Preparation queues its main callback before this serial blocker;
        // the callback admits policy work behind the blocker.
        harness.worker.async {
          workerHeld.fulfill()
          DispatchQueue.main.async { prepared.fulfill() }
          if release.wait(timeout: .now() + 8) != .success { XCTFail("Policy worker was not released") }
        }
      }
      wait(for: [workerHeld, prepared], timeout: 8)
      onMain {
        switch interruption {
        case .background:
          harness.foreground = false
          harness.operation.revoke()
        case .capture:
          harness.captureState = .captured
          harness.operation.captureProtectionChanged()
        case .cancel: harness.operation.revoke()
        case .expiry:
          harness.clock.now = harness.deadline
          harness.operation.resume()
        }
      }
      assertBusy(harness.gate)
      XCTAssertNil(result)
      release.signal()
      wait(for: [completed], timeout: 8)
      assertCancelled(result)
      XCTAssertEqual(writes, 0)
      XCTAssertTrue(harness.enabled)
      XCTAssertTrue(harness.retiredIdentities.isEmpty)
      XCTAssertEqual(harness.releasedAuthorizations, [Data(repeating: 0xA5, count: 32)])
      let successor = try harness.gate.reserveOwner()
      successor.close()
    }
  }

  func testHeldSigningPolicySelectionChangePreventsWriteAndRetainsOwnerUntilDrain() throws {
    let entered = expectation(description: "policy writer entered")
    let completed = expectation(description: "held policy cancelled")
    let release = DispatchSemaphore(value: 0)
    var writes = 0
    let harness = try onMain { try BiometricSettingsHarness(signingPolicyUpdate: { current in
      XCTAssertTrue(current())
      entered.fulfill()
      guard release.wait(timeout: .now() + 8) == .success else { throw IOSVaultFailure.storage }
      guard current() else { throw IOSVaultFailure.cancelled }
      writes += 1
    }) }
    defer { onMain { harness.closeWindow() } }
    harness.enabled = true
    var result: Result<Void, IOSVaultFailure>?
    onMain { harness.operation.start { result = $0; completed.fulfill() } }
    wait(for: [entered], timeout: 8)
    assertBusy(harness.gate)
    XCTAssertNil(result)
    // Do not close the deadline while the serial commit owns its lock.
    // Changing selection invalidates the writer's supplied currentness check.
    onMain { harness.selectionCurrent = false }
    release.signal()
    wait(for: [completed], timeout: 8)
    assertCancelled(result)
    XCTAssertEqual(writes, 0)
    XCTAssertTrue(harness.enabled)
    XCTAssertTrue(harness.retiredIdentities.isEmpty)
    let successor = try harness.gate.reserveOwner()
    successor.close()
  }

  func testHeldSigningPolicyAcknowledgesVerifiedWriteAfterInterruptionWithoutRetiringEnrollment() throws {
    for interruption in Interruption.allCases {
      let entered = expectation(description: "policy write held \(interruption)")
      let completed = expectation(description: "late policy completion drained \(interruption)")
      let release = DispatchSemaphore(value: 0)
      let interruptionStarted = DispatchSemaphore(value: 0)
      var writes = 0
      let harness = try onMain { try BiometricSettingsHarness(signingPolicyUpdate: { current in
        XCTAssertTrue(current())
        entered.fulfill()
        guard release.wait(timeout: .now() + 8) == .success else { throw IOSVaultFailure.storage }
        // Model an already accepted noninteractive publication returning late.
        // The writer has already verified the stored choice.
        writes += 1
      }) }
      defer { onMain { harness.closeWindow() } }
      harness.enabled = true
      var result: Result<Void, IOSVaultFailure>?
      onMain { harness.operation.start { result = $0; completed.fulfill() } }
      wait(for: [entered], timeout: 8)
      assertBusy(harness.gate)
      XCTAssertNil(result)
      DispatchQueue.global().async {
        if interruptionStarted.wait(timeout: .now() + 8) != .success {
          XCTFail("Interruption was not admitted")
        }
        release.signal()
      }
      onMain {
        switch interruption {
        case .background: harness.foreground = false
        case .capture: harness.captureState = .captured
        case .cancel: break
        case .expiry: harness.clock.now = harness.deadline
        }
        // close() serializes against the writer's recursive deadline commit.
        // A worker releases the publication so main never waits on itself.
        interruptionStarted.signal()
        if interruption == .capture { harness.operation.captureProtectionChanged() }
        else if interruption == .expiry { harness.operation.resume() }
        else { harness.operation.revoke() }
      }
      wait(for: [completed], timeout: 8)
      guard case .success? = result else { return XCTFail("Verified policy write was lost") }
      XCTAssertEqual(writes, 1)
      XCTAssertTrue(harness.enabled)
      XCTAssertTrue(harness.retiredIdentities.isEmpty)
      XCTAssertEqual(harness.releasedAuthorizations, [Data(repeating: 0xA5, count: 32)])
      let successor = try harness.gate.reserveOwner()
      successor.close()
    }
  }

  func testInterruptedEnableRetainsOwnerThroughLateSuccessAndExactRetirement() throws {
    for interruption in Interruption.allCases {
      let harness = try onMain { try BiometricSettingsHarness() }
      defer { onMain { harness.closeWindow() } }
      let suffix = String(describing: interruption)
      let configuring = expectation(description: "configure accepted \(suffix)")
      let retireEntered = expectation(description: "retirement entered \(suffix)")
      let completed = expectation(description: "operation completed \(suffix)")
      let retireRelease = DispatchSemaphore(value: 0)
      var current: (() -> Bool)?
      var result: Result<Void, IOSVaultFailure>?

      harness.retireRelease = retireRelease
      harness.retireStarted = { identity in
        XCTAssertEqual(identity, harness.identity)
        retireEntered.fulfill()
      }
      harness.configureStarted = { enable, providerCurrent in
        XCTAssertTrue(enable)
        current = providerCurrent
        configuring.fulfill()
      }
      onMain {
        harness.operation.start { value in result = value; completed.fulfill() }
      }
      wait(for: [configuring], timeout: 8)
      XCTAssertTrue(current?() == true)

      onMain {
        switch interruption {
        case .background:
          harness.foreground = false
          harness.operation.revoke()
        case .capture:
          harness.captureState = .captured
          harness.operation.captureProtectionChanged()
        case .cancel:
          harness.operation.revoke()
        case .expiry:
          harness.clock.now = harness.deadline
          harness.operation.resume()
        }
      }
      XCTAssertFalse(current?() == true)
      assertBusy(harness.gate)
      XCTAssertNil(result)

      harness.configureCompletion?(.success(()))
      wait(for: [retireEntered], timeout: 8)
      XCTAssertEqual(harness.retiredIdentities, [harness.identity])
      assertBusy(harness.gate)
      XCTAssertNil(result)
      retireRelease.signal()
      wait(for: [completed], timeout: 8)

      assertCancelled(result)
      XCTAssertEqual(harness.retiredIdentities, [harness.identity])
      XCTAssertTrue(harness.releasedAuthorizations.isEmpty)
      let successor = try harness.gate.reserveOwner()
      successor.close()
    }
  }

  func testEnableWaitsForForegroundThenStartsOSPromptOnceWithoutAnotherPresentation() throws {
    let harness = try onMain { try BiometricSettingsHarness() }
    defer { onMain { harness.closeWindow() } }
    harness.foreground = false
    let prepared = expectation(description: "native state preparation")
    let prompted = expectation(description: "direct OS enrollment")
    let completed = expectation(description: "enrollment cancellation")
    var prompts = 0
    var result: Result<Void, IOSVaultFailure>?
    harness.configureStarted = { enable, _ in
      XCTAssertTrue(enable)
      XCTAssertNil(harness.presenter.presentedViewController)
      prompts += 1
      prompted.fulfill()
    }
    onMain {
      harness.operation.start { result = $0; completed.fulfill() }
      harness.worker.async { DispatchQueue.main.async { prepared.fulfill() } }
    }
    wait(for: [prepared], timeout: 8)
    XCTAssertEqual(prompts, 0)
    assertBusy(harness.gate)
    onMain {
      harness.foreground = true
      harness.operation.resume()
      harness.operation.resume()
    }
    wait(for: [prompted], timeout: 8)
    XCTAssertEqual(prompts, 1)
    harness.configureCompletion?(.failure(.cancelled))
    wait(for: [completed], timeout: 8)
    assertCancelled(result)
    XCTAssertEqual(harness.fallbackCalls, 0)
    XCTAssertTrue(harness.releasedAuthorizations.isEmpty)
  }

  func testEnablePublishesOnlyAfterNativeReadbackWithoutPINOrConfirmation() throws {
    let harness = try onMain { try BiometricSettingsHarness() }
    defer { onMain { harness.closeWindow() } }
    let prompted = expectation(description: "enable OS prompt")
    let completed = expectation(description: "native enabled readback")
    var reads = 0
    harness.providerRead = { reads += 1 }
    harness.configureStarted = { enable, current in
      XCTAssertTrue(enable)
      XCTAssertTrue(current())
      XCTAssertNil(harness.presenter.presentedViewController)
      prompted.fulfill()
    }
    onMain {
      harness.operation.start { result in
        guard case .success = result else { return XCTFail("Expected native enable") }
        completed.fulfill()
      }
    }
    wait(for: [prompted], timeout: 8)
    harness.configureCompletion?(.success(()))
    wait(for: [completed], timeout: 8)
    XCTAssertTrue(harness.enabled)
    XCTAssertGreaterThanOrEqual(reads, 2)
    XCTAssertEqual(harness.fallbackCalls, 0)
    XCTAssertTrue(harness.releasedAuthorizations.isEmpty)
    XCTAssertNil(harness.presenter.presentedViewController)
    let next = try harness.gate.reserveOwner(); next.close()
  }

  func testDisableUsesEnrolledOSFactorAndReadbackWithoutCredentialOrConfirmation() throws {
    let harness = try onMain { try BiometricSettingsHarness() }
    defer { onMain { harness.closeWindow() } }
    harness.enabled = true
    let prompted = expectation(description: "enrolled factor removal authorization")
    let completed = expectation(description: "disabled native readback")
    harness.removalStarted = { current in
      XCTAssertTrue(current())
      self.onMain { XCTAssertNil(harness.presenter.presentedViewController) }
      prompted.fulfill()
    }
    harness.configureStarted = { _, _ in XCTFail("Disable must not enroll another factor") }
    onMain {
      harness.operation.start { result in
        guard case .success = result else { return XCTFail("Expected disable") }
        completed.fulfill()
      }
    }
    wait(for: [prompted, completed], timeout: 8)
    XCTAssertFalse(harness.enabled)
    XCTAssertEqual(harness.retiredIdentities, [harness.identity])
    XCTAssertEqual(harness.fallbackCalls, 0)
    XCTAssertTrue(harness.releasedAuthorizations.isEmpty)
    XCTAssertNil(harness.presenter.presentedViewController)
  }

  func testVerifiedDisableSurvivesDeadlinePassingDuringRemoval() throws {
    let harness = try onMain { try BiometricSettingsHarness() }
    defer { onMain { harness.closeWindow() } }
    harness.enabled = true
    harness.retireStarted = { [unowned harness] _ in harness.clock.now = harness.deadline }
    let completed = expectation(description: "verified removal acknowledged")
    onMain {
      harness.operation.start { result in
        defer { completed.fulfill() }
        guard case .success = result else { return XCTFail("Verified removal was lost") }
      }
    }
    wait(for: [completed], timeout: 8)
    XCTAssertFalse(harness.enabled)
    XCTAssertEqual(harness.retiredIdentities, [harness.identity])
  }

  func testRemovalCancellationNeverFallsBackToCredentialsOrChangesEnrollment() throws {
    let harness = try onMain { try BiometricSettingsHarness() }
    defer { onMain { harness.closeWindow() } }
    harness.enabled = true
    harness.removalFailure = .cancelled
    let completed = expectation(description: "OS cancellation stays terminal")
    var result: Result<Void, IOSVaultFailure>?
    onMain { harness.operation.start { result = $0; completed.fulfill() } }
    wait(for: [completed], timeout: 8)
    assertCancelled(result)
    XCTAssertTrue(harness.enabled)
    XCTAssertEqual(harness.fallbackCalls, 0)
    XCTAssertTrue(harness.retiredIdentities.isEmpty)
    XCTAssertNil(harness.presenter.presentedViewController)
  }

  private func enterFallback(_ harness: BiometricSettingsHarness) throws {
    let ready = expectation(for: NSPredicate { _, _ in
      self.onMain {
        harness.credentials.active
      }
    }, evaluatedWith: nil)
    wait(for: [ready], timeout: 8)
    try onMain {
      XCTAssertNotNil(harness.credentials.prompt)
      XCTAssertEqual(harness.credentials.submit(Array("123456".utf8)), .accepted)
    }
  }

  func testUnavailableRemovalUsesFreshCredentialWithoutRenewingDeadlineAndReleasesBeforeRetiring() throws {
    let harness = try onMain { try BiometricSettingsHarness() }
    defer { onMain { harness.closeWindow() } }
    harness.enabled = true
    harness.removalAuthorization = .credentialRequired
    let completed = expectation(description: "credential-only fallback completed")
    let original = harness.deadline
    let token = Data(repeating: 0xB5, count: 32)
    harness.fallbackAttempt = { _, current in
      XCTAssertTrue(current())
      XCTAssertEqual(harness.lifetime.successfulAttemptDeadline, original)
      return IOSWalletAttemptResult(outcome: .ok, delayMilliseconds: 0, continuation: token)
    }
    harness.retireStarted = { _ in XCTAssertEqual(harness.releasedAuthorizations, [token]) }
    onMain {
      harness.operation.start { result in
        guard case .success = result else { return XCTFail("Expected authorized fallback disable") }
        completed.fulfill()
      }
      harness.clock.now += 60
    }
    try enterFallback(harness)
    wait(for: [completed], timeout: 8)
    XCTAssertFalse(harness.enabled)
    XCTAssertEqual(harness.fallbackCalls, 1)
    XCTAssertEqual(harness.releasedAuthorizations, [token])
    XCTAssertEqual(harness.retiredIdentities, [harness.identity])
  }

  func testExpiredFallbackDrainsItsLateSuccessTokenWithoutRemovingEnrollment() throws {
    let harness = try onMain { try BiometricSettingsHarness() }
    defer { onMain { harness.closeWindow() } }
    harness.enabled = true
    harness.removalAuthorization = .credentialRequired
    let started = expectation(description: "fallback worker held")
    let completed = expectation(description: "expired worker and token drained")
    let release = DispatchSemaphore(value: 0)
    let token = Data(repeating: 0xB6, count: 32)
    harness.fallbackAttempt = { _, _ in
      started.fulfill()
      guard release.wait(timeout: .now() + 8) == .success else { throw IOSVaultFailure.storage }
      return IOSWalletAttemptResult(outcome: .ok, delayMilliseconds: 0, continuation: token)
    }
    var result: Result<Void, IOSVaultFailure>?
    onMain { harness.operation.start { result = $0; completed.fulfill() } }
    try enterFallback(harness)
    wait(for: [started], timeout: 8)
    onMain {
      harness.clock.now = harness.deadline
      harness.operation.resume()
    }
    assertBusy(harness.gate)
    XCTAssertNil(result)
    release.signal()
    wait(for: [completed], timeout: 8)
    assertCancelled(result)
    XCTAssertEqual(harness.releasedAuthorizations, [token])
    XCTAssertTrue(harness.enabled)
    XCTAssertTrue(harness.retiredIdentities.isEmpty)
    let next = try harness.gate.reserveOwner(); next.close()
  }

  func testRemovalTokenReleaseFailureBlocksStorageBeforeFactorRemoval() throws {
    let harness = try onMain { try BiometricSettingsHarness() }
    defer { onMain { harness.closeWindow() } }
    harness.enabled = true
    harness.removalAuthorization = .credentialRequired
    harness.releaseFailure = .cancelled
    harness.fallbackAttempt = { _, _ in
      IOSWalletAttemptResult(outcome: .ok, delayMilliseconds: 0,
        continuation: Data(repeating: 0xC1, count: 32))
    }
    let completed = expectation(description: "uncertain token release blocks storage")
    onMain {
      harness.operation.start { result in
        guard case .failure(.storage) = result else { return XCTFail("Cleanup uncertainty must block storage") }
        completed.fulfill()
      }
    }
    try enterFallback(harness)
    wait(for: [completed], timeout: 8)
    XCTAssertTrue(harness.gate.hasCleanupFault)
    XCTAssertTrue(harness.retiredIdentities.isEmpty)
    XCTAssertTrue(harness.enabled)
  }

  func testRemovalRetireAndReadbackFailuresBlockStorage() throws {
    for readback in [false, true] {
      let harness = try onMain { try BiometricSettingsHarness() }
      defer { onMain { harness.closeWindow() } }
      harness.enabled = true
      if readback { harness.retireStarted = { _ in harness.readFailure = .cancelled } }
      else { harness.retireFailure = .cancelled }
      let completed = expectation(description: "retirement or readback uncertainty \(readback)")
      onMain {
        harness.operation.start { result in
          guard case .failure(.storage) = result else { return XCTFail("Uncertain deletion/readback must block") }
          completed.fulfill()
        }
      }
      wait(for: [completed], timeout: 8)
      XCTAssertTrue(harness.gate.hasCleanupFault)
      XCTAssertEqual(harness.fallbackCalls, 0)
    }
  }

  func testRemovalStorageFailureStillBlocksAfterRevocation() throws {
    let harness = try onMain { try BiometricSettingsHarness() }
    defer { onMain { harness.closeWindow() } }
    harness.enabled = true
    harness.removalFailure = .storage
    let started = expectation(description: "OS authorization held before storage failure")
    let completed = expectation(description: "late storage uncertainty retained")
    let release = DispatchSemaphore(value: 0)
    harness.removalRelease = release
    harness.removalStarted = { _ in started.fulfill() }
    onMain {
      harness.operation.start { result in
        guard case .failure(.storage) = result else { return XCTFail("Revocation must not hide storage uncertainty") }
        completed.fulfill()
      }
    }
    wait(for: [started], timeout: 8)
    onMain { harness.operation.revoke() }
    assertBusy(harness.gate)
    release.signal()
    wait(for: [completed], timeout: 8)
    XCTAssertTrue(harness.gate.hasCleanupFault)
    XCTAssertTrue(harness.enabled)
    XCTAssertTrue(harness.retiredIdentities.isEmpty)
  }

  func testInterruptedDisableCannotRetireAfterOSAuthorizationReturnsLate() throws {
    let harness = try onMain { try BiometricSettingsHarness() }
    defer { onMain { harness.closeWindow() } }
    harness.enabled = true
    let prompted = expectation(description: "OS removal authorization held")
    let completed = expectation(description: "late removal authorization cancelled")
    let release = DispatchSemaphore(value: 0)
    harness.removalRelease = release
    harness.removalStarted = { _ in prompted.fulfill() }
    var result: Result<Void, IOSVaultFailure>?
    onMain { harness.operation.start { result = $0; completed.fulfill() } }
    wait(for: [prompted], timeout: 8)
    onMain { harness.foreground = false; harness.operation.revoke() }
    assertBusy(harness.gate)
    XCTAssertNil(result)
    release.signal()
    wait(for: [completed], timeout: 8)
    assertCancelled(result)
    XCTAssertTrue(harness.enabled)
    XCTAssertTrue(harness.retiredIdentities.isEmpty)
    XCTAssertEqual(harness.fallbackCalls, 0)
  }
}

private final class SettingsSelectionFixture: IOSWalletSettingsSelection {
  var events = [String]()
  var identityByte: UInt8 = 1
  var sessionByte: UInt8 = 2
  var failSession = false

  func selectedCredentialIdentity() throws -> IOSWalletCredentialIdentity {
    events.append("identity")
    let bytes = [UInt8(1)] + [UInt8](repeating: identityByte, count: 16)
    return try bytes.withUnsafeBufferPointer(IOSWalletCredentialIdentity.init)
  }

  func selectionSession() throws -> IOSWalletSelectionSession {
    events.append("session")
    if failSession { throw IOSVaultFailure.cancelled }
    return try IOSWalletSelectionSession(Data(repeating: sessionByte, count: 8))
  }
}

final class WalletSettingsChannelTests: XCTestCase {
  private let selection = SettingsSelectionFixture()
  private let gate = IOSVaultStorageGate()

  private func read(_ method: String, arguments: Any? = nil, available: Bool = true,
                    change: () -> Void = {}) -> Any? {
    var reply: Any?
    IOSWalletSettingsChannel.read(
      FlutterMethodCall(methodName: method, arguments: arguments), selection: selection,
      available: { available },
      enabled: { _ in self.selection.events.append("enabled"); change(); return true },
      signing: { _ in self.selection.events.append("signing"); change(); return (.credential, true) },
      result: { reply = $0 })
    return reply
  }

  func testUnlockAndSigningKeepDifferentSelectionChecksAndReplyFields() throws {
    let unlock = try XCTUnwrap(read("readVaultUnlockSettings") as? [String: Any])
    XCTAssertEqual(selection.events, ["identity", "enabled", "identity"])
    XCTAssertEqual(unlock["method"] as? String, "pin")
    XCTAssertEqual(unlock["biometricEnabled"] as? Bool, true)
    XCTAssertNil(unlock["policy"])
    selection.events.removeAll()
    let signing = try XCTUnwrap(read("readVaultSigningSettings") as? [String: Any])
    XCTAssertEqual(selection.events, ["session", "identity", "signing", "session", "identity"])
    XCTAssertEqual(signing["policy"] as? String, "credential")
    XCTAssertEqual(signing["biometricEnabled"] as? Bool, true)
  }

  func testSelectionChangesRefusePublicationWithOperationSpecificErrors() {
    let unlock = read("readVaultUnlockSettings") { self.selection.identityByte = 3 }
    XCTAssertEqual((unlock as? FlutterError)?.code, "vault_unavailable")
    selection.events.removeAll()
    let signing = read("readVaultSigningSettings") { self.selection.sessionByte = 4 }
    XCTAssertEqual((signing as? FlutterError)?.code, "vault_cancelled")
    XCTAssertEqual(selection.events, ["session", "identity", "signing", "session"])
    let swapped = read("readVaultSigningSettings") { self.selection.identityByte = 5 }
    XCTAssertEqual((swapped as? FlutterError)?.code, "vault_cancelled")
  }

  func testBusyAndUnexpectedArgumentsStopBeforeSelection() {
    for method in ["readVaultUnlockSettings", "readVaultSigningSettings"] {
      XCTAssertEqual((read(method, arguments: NSNull()) as? FlutterError)?.code, "vault_busy")
      XCTAssertEqual((read(method, available: false) as? FlutterError)?.code, "vault_busy")
    }
    XCTAssertTrue(selection.events.isEmpty)
  }

  func testMalformedChangeCannotBecomeAToggle() {
    for method in ["configureVaultSigningSettings", "configureVaultBiometrics"] {
      var code: String?
      let call = FlutterMethodCall(methodName: method, arguments: ["version": 1])
      XCTAssertNil(IOSWalletSettingsChange(call) { code = ($0 as? FlutterError)?.code })
      XCTAssertEqual(code, "invalid_argument")
    }
  }

  func testOnlyToggleAcquiresStorageAndStartsTheDeadlineBeforeSelection() throws {
    let toggle = try XCTUnwrap(IOSWalletSettingsChange.biometrics.prepare(
      gate: gate, selection: selection, bind: { _ in self.selection.events.append("bind"); return true },
      admitted: { self.selection.events.append("admit") }, result: { _ in XCTFail() }))
    XCTAssertEqual(selection.events, ["bind", "admit", "identity", "session"])
    XCTAssertNotNil(toggle.lifetime.successfulAttemptDeadline)
    XCTAssertThrowsError(try gate.reserveOwner())
    toggle.direct?.use.close()
    toggle.direct?.owner.close()
    selection.events.removeAll()
    let signing = try XCTUnwrap(IOSWalletSettingsChange.signing(.credential).prepare(
      gate: gate, selection: selection, bind: { _ in XCTFail(); return false },
      admitted: { XCTFail() }, result: { _ in XCTFail() }))
    XCTAssertEqual(selection.events, ["identity", "session"])
    XCTAssertNil(signing.direct)
    XCTAssertNil(signing.lifetime.successfulAttemptDeadline)
    try gate.reserveOwner().close()
  }

  func testFailedBindingAndSelectionBothDrainTheToggleOwner() throws {
    for bound in [false, true] {
      selection.failSession = true
      var errors = [String]()
      let admission = IOSWalletSettingsChange.biometrics.prepare(
        gate: gate, selection: selection, bind: { _ in bound },
        admitted: { XCTAssertTrue(bound) },
        result: { if let error = $0 as? FlutterError { errors.append(error.code) } })
      XCTAssertNil(admission)
      XCTAssertEqual(errors, [bound ? "vault_storage" : "vault_busy"])
      try gate.reserveOwner().close()
    }
  }
}
