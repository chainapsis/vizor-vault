import Foundation
import XCTest
import UIKit
@testable import Runner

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

  var foreground = true
  var selectionCurrent = true
  var captureState = IOSBiometricSettingsOperation.CaptureState.safe
  var enabled = false
  var providerRead: (() -> Void)?
  var configureStarted: ((Bool, @escaping () -> Bool) -> Void)?
  var configureCompletion: ((Result<Void, IOSVaultFailure>) -> Void)?
  var retireStarted: ((IOSWalletCredentialIdentity) -> Void)?
  var retireRelease: DispatchSemaphore?
  var retiredIdentities: [IOSWalletCredentialIdentity] = []
  var releasedAuthorizations: [Data] = []
  var presentConfirmation: ((Bool, @escaping () -> Void, @escaping () -> Void) -> Void)?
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
        return self.enabled
      },
      configure: { [weak self] identity, enable, current, completion in
        guard let self else { completion(.failure(.cancelled)); return }
        XCTAssertEqual(identity, self.identity)
        self.configureCompletion = completion
        self.configureStarted?(enable, current)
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
      })
    operation = IOSBiometricSettingsOperation(
      owner: owner, use: use, identity: identity,
      lifetime: lifetime, deadline: deadline,
      presenter: presenter, worker: worker, provider: provider,
      selectionIsCurrent: { [weak self] in self?.selectionCurrent == true },
      foregroundAdmission: { [weak self] in self?.foreground == true },
      signingPolicyUpdate: signingPolicyUpdate,
      presentConfirmation: { [weak self] enabled, confirm, cancel in
        if let present = self?.presentConfirmation { present(enabled, confirm, cancel) }
        else { cancel() }
      },
      authorization: Data(repeating: 0xA5, count: 32),
      releaseAuthorization: { [weak self] authorization in
        self?.releasedAuthorizations.append(authorization)
      })
    operation.testCaptureState = { [weak self] in self?.captureState ?? .unknown }
  }

  func closeWindow() {
    window.isHidden = true
    window.rootViewController = nil
    previousWindow?.makeKeyAndVisible()
  }
}

final class BiometricSettingsTests: XCTestCase {
  func testPublicConfirmationReplyRequiresExactCallerAndBoolean() {
    let id = String(repeating: "a", count: 64)
    XCTAssertTrue(IOSBiometricConfirmationReply.accepted([
      "version": 1, "id": id, "confirmed": true], id: id))
    let invalid: [Any?] = [
      nil, [String: Any](),
      ["version": true, "id": id, "confirmed": true],
      ["version": 1.0, "id": id, "confirmed": true],
      ["version": 2, "id": id, "confirmed": true],
      ["version": 1, "id": String(repeating: "b", count: 64), "confirmed": true],
      ["version": 1, "id": id, "confirmed": 1],
      ["version": 1, "id": id, "confirmed": "true"],
      ["version": 1, "id": id, "confirmed": false],
      ["version": 1, "id": id, "confirmed": true, "enable": true],
    ]
    for reply in invalid {
      XCTAssertFalse(IOSBiometricConfirmationReply.accepted(reply, id: id))
    }
  }

  func testPublicConfirmationKeepsNativeChoiceAndReleasesAuthorizationBeforeUI() throws {
    for enabled in [false, true] {
      let harness = try onMain { try BiometricSettingsHarness() }
      defer { onMain { harness.closeWindow() } }
      harness.enabled = enabled
      let configured = expectation(description: "native choice configured \(enabled)")
      let completed = expectation(description: "public confirmation completed \(enabled)")
      var presentations = 0
      harness.presentConfirmation = { wasEnabled, confirm, _ in
        XCTAssertEqual(wasEnabled, enabled)
        XCTAssertEqual(harness.releasedAuthorizations, [Data(repeating: 0xA5, count: 32)])
        presentations += 1
        confirm()
      }
      harness.configureStarted = { enable, current in
        XCTAssertEqual(enable, !enabled)
        XCTAssertTrue(current())
        configured.fulfill()
        harness.configureCompletion?(.success(()))
      }
      var result: Result<Void, IOSVaultFailure>?
      onMain { harness.operation.start { result = $0; completed.fulfill() } }
      wait(for: [configured, completed], timeout: 8)
      guard case .success? = result else { return XCTFail("Expected native configuration") }
      XCTAssertEqual(presentations, 1)
      let successor = try harness.gate.reserveOwner(); successor.close()
    }
  }

  func testLatePublicConfirmationCannotConfigureOrReleaseSuccessor() throws {
    for interruption in Interruption.allCases {
      let harness = try onMain { try BiometricSettingsHarness() }
      defer { onMain { harness.closeWindow() } }
      let shown = expectation(description: "public confirmation shown \(interruption)")
      let completed = expectation(description: "public confirmation retired \(interruption)")
      var accept: (() -> Void)?, reject: (() -> Void)?
      var configurations = 0
      harness.presentConfirmation = { _, confirm, cancel in
        accept = confirm; reject = cancel; shown.fulfill()
      }
      harness.configureStarted = { _, _ in configurations += 1 }
      var result: Result<Void, IOSVaultFailure>?
      onMain { harness.operation.start { result = $0; completed.fulfill() } }
      wait(for: [shown], timeout: 8)
      onMain {
        switch interruption {
        case .background: harness.foreground = false; harness.operation.revoke()
        case .capture: harness.captureState = .captured; harness.operation.captureProtectionChanged()
        case .cancel: harness.operation.revoke()
        case .expiry: harness.clock.now = harness.deadline; harness.operation.resume()
        }
      }
      wait(for: [completed], timeout: 8)
      assertCancelled(result)
      let successor = try harness.gate.reserveOwner()
      let use = try successor.acquireUse()
      onMain { accept?(); reject?() }
      XCTAssertEqual(configurations, 0)
      XCTAssertTrue(use.isCurrent)
      assertBusy(harness.gate)
      use.close(); successor.close()
    }
  }

  func testPublicConfirmationReplyWhileInactiveCannotConfigure() throws {
    let harness = try onMain { try BiometricSettingsHarness() }
    defer { onMain { harness.closeWindow() } }
    let shown = expectation(description: "public confirmation shown")
    let completed = expectation(description: "inactive confirmation cancelled")
    var accept: (() -> Void)?
    harness.presentConfirmation = { _, confirm, _ in accept = confirm; shown.fulfill() }
    harness.configureStarted = { _, _ in XCTFail("Inactive reply cannot configure") }
    var result: Result<Void, IOSVaultFailure>?
    onMain { harness.operation.start { result = $0; completed.fulfill() } }
    wait(for: [shown], timeout: 8)
    onMain { harness.foreground = false; accept?() }
    wait(for: [completed], timeout: 8)
    assertCancelled(result)
  }

  func testPublicConfirmationResumesOnOriginalOwnerApplicationActivation() throws {
    let harness = try onMain { try BiometricSettingsHarness() }
    defer { onMain { harness.closeWindow() } }
    harness.foreground = false
    let prepared = expectation(description: "public confirmation prepared while inactive")
    let shown = expectation(description: "original owner presents after application activation")
    let completed = expectation(description: "public confirmation cancelled")
    var presentations = 0
    var reject: (() -> Void)?
    harness.presentConfirmation = { _, _, cancel in
      presentations += 1; reject = cancel; shown.fulfill()
    }
    onMain {
      harness.operation.start { result in
        self.assertCancelled(result); completed.fulfill()
      }
      harness.worker.async { DispatchQueue.main.async { prepared.fulfill() } }
    }
    wait(for: [prepared], timeout: 8)
    XCTAssertEqual(presentations, 0)
    assertBusy(harness.gate)
    onMain {
      harness.operation.resume()
      XCTAssertEqual(presentations, 0)
      harness.foreground = true
      NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification,
                                      object: UIApplication.shared)
      harness.operation.resume()
    }
    wait(for: [shown], timeout: 8)
    XCTAssertEqual(presentations, 1)
    onMain { reject?() }
    wait(for: [completed], timeout: 8)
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
    harness.operation.testConfirmation = { _, _, _ in XCTFail("Save must not open another confirmation") }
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
    harness.operation.testConfirmation = { _, _, _ in XCTFail("Unexpected enrollment confirmation") }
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

  func testHeldSigningPolicyLateCompletionCannotAcknowledgeAfterInterruptionOrRetireEnrollment() throws {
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
        // The operation must check authority again after the writer returns.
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
      assertCancelled(result)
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
      let confirmed = expectation(description: "confirmation shown \(suffix)")
      let configuring = expectation(description: "configure accepted \(suffix)")
      let retireEntered = expectation(description: "retirement entered \(suffix)")
      let completed = expectation(description: "operation completed \(suffix)")
      let retireRelease = DispatchSemaphore(value: 0)
      var confirm: (() -> Void)?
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
      harness.operation.testConfirmation = { enabled, accept, _ in
        XCTAssertFalse(enabled)
        confirm = accept
        confirmed.fulfill()
      }
      onMain {
        harness.operation.start { value in result = value; completed.fulfill() }
      }
      wait(for: [confirmed], timeout: 8)
      onMain { confirm?() }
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
      XCTAssertEqual(harness.releasedAuthorizations,
                     [Data(repeating: 0xA5, count: 32)])
      let successor = try harness.gate.reserveOwner()
      successor.close()
    }
  }

  func testConfirmationWaitsWhileInactiveAndAppearsOnceAfterForegroundReturn() throws {
    let harness = try onMain { try BiometricSettingsHarness() }
    defer { onMain { harness.closeWindow() } }
    harness.foreground = false
    let providerRead = expectation(description: "provider state read")
    let preparationDrained = expectation(description: "preparation callback drained")
    let confirmationShown = expectation(description: "confirmation shown after foreground")
    let completed = expectation(description: "inactive confirmation cancelled")
    var confirmations = 0
    var cancel: (() -> Void)?
    var result: Result<Void, IOSVaultFailure>?
    harness.providerRead = { providerRead.fulfill() }
    harness.operation.testConfirmation = { _, _, reject in
      confirmations += 1
      cancel = reject
      confirmationShown.fulfill()
    }

    onMain {
      harness.operation.start { value in result = value; completed.fulfill() }
    }
    harness.worker.async {
      DispatchQueue.main.async { preparationDrained.fulfill() }
    }
    wait(for: [providerRead, preparationDrained], timeout: 8)
    XCTAssertEqual(confirmations, 0)
    XCTAssertTrue(harness.operation.isCurrent)
    assertBusy(harness.gate)

    onMain {
      harness.foreground = true
      harness.operation.resume()
      harness.operation.resume()
    }
    wait(for: [confirmationShown], timeout: 8)
    XCTAssertEqual(confirmations, 1)
    onMain { cancel?() }
    wait(for: [completed], timeout: 8)
    assertCancelled(result)
    XCTAssertTrue(harness.retiredIdentities.isEmpty)
    let successor = try harness.gate.reserveOwner()
    successor.close()
  }

  func testInterruptedDisablePublishesSuccessfulProviderTruthWithoutRetirement() throws {
    let harness = try onMain { try BiometricSettingsHarness() }
    defer { onMain { harness.closeWindow() } }
    harness.enabled = true
    let confirmed = expectation(description: "disable confirmation shown")
    let configuring = expectation(description: "disable accepted")
    let completed = expectation(description: "disable result published")
    var confirm: (() -> Void)?
    var current: (() -> Bool)?
    var result: Result<Void, IOSVaultFailure>?
    harness.configureStarted = { enable, providerCurrent in
      XCTAssertFalse(enable)
      current = providerCurrent
      configuring.fulfill()
    }
    harness.operation.testConfirmation = { enabled, accept, _ in
      XCTAssertTrue(enabled)
      confirm = accept
      confirmed.fulfill()
    }

    onMain {
      harness.operation.start { value in result = value; completed.fulfill() }
    }
    wait(for: [confirmed], timeout: 8)
    onMain { confirm?() }
    wait(for: [configuring], timeout: 8)
    XCTAssertTrue(current?() == true)
    onMain {
      harness.foreground = false
      harness.operation.revoke()
    }
    XCTAssertFalse(current?() == true)
    assertBusy(harness.gate)
    harness.configureCompletion?(.success(()))
    wait(for: [completed], timeout: 8)

    guard case .success? = result else {
      XCTFail("A completed disable must report the provider's successful truth")
      return
    }
    XCTAssertTrue(harness.retiredIdentities.isEmpty)
    let successor = try harness.gate.reserveOwner()
    successor.close()
  }
}
