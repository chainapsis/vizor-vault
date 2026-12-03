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
  var captureState = IOSBiometricSettingsOperation.CaptureState.safe
  var enabled = false
  var providerRead: (() -> Void)?
  var configureStarted: ((Bool, @escaping () -> Bool) -> Void)?
  var configureCompletion: ((Result<Void, IOSVaultFailure>) -> Void)?
  var retireStarted: ((IOSWalletCredentialIdentity) -> Void)?
  var retireRelease: DispatchSemaphore?
  var retiredIdentities: [IOSWalletCredentialIdentity] = []
  var releasedAuthorizations: [Data] = []
  var operation: IOSBiometricSettingsOperation!

  init() throws {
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
      selectionIsCurrent: { [weak self] in self != nil },
      foregroundAdmission: { [weak self] in self?.foreground == true },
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
