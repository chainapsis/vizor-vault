import XCTest
import UIKit
@testable import Runner

private final class CredentialBiometricLockedBox<Value> {
  private let lock = NSLock()
  private var value: Value

  init(_ value: Value) { self.value = value }

  func read() -> Value {
    lock.lock()
    defer { lock.unlock() }
    return value
  }

  func update(_ body: (inout Value) -> Void) {
    lock.lock()
    body(&value)
    lock.unlock()
  }
}

private final class CredentialBiometricWindowHost {
  let presenter = UIViewController()
  let window: UIWindow
  private weak var previous: UIWindow?

  init() throws {
    precondition(Thread.isMainThread)
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive })
    previous = scene.windows.first { $0.isKeyWindow }
    window = UIWindow(windowScene: scene)
    window.rootViewController = presenter
    presenter.loadViewIfNeeded()
    window.makeKeyAndVisible()
  }

  func present(_ controller: UIViewController) {
    precondition(Thread.isMainThread)
    presenter.present(controller, animated: false)
  }

  func close() {
    precondition(Thread.isMainThread)
    presenter.dismiss(animated: false)
    window.isHidden = true
    window.rootViewController = nil
    previous?.makeKeyAndVisible()
  }
}

final class CredentialBiometricLifecycleTests: XCTestCase {
  private enum Interruption: CaseIterable {
    case capture
    case background

    var expectedPasscodeFailure: IOSVaultFailure {
      switch self {
      case .capture: return .screenCaptureActive
      case .background: return .cancelled
      }
    }
  }

  func testSettingsAuthorizationSurvivesBiometricOwnedInactiveInterval() throws {
    let workerStarted = expectation(description: "settings authorization worker started")
    let terminal = expectation(description: "settings authorization completed")
    let allowWorker = DispatchSemaphore(value: 0)
    let current = CredentialBiometricLockedBox<(() -> Bool)?>(nil)
    let outcome = CredentialBiometricLockedBox<Result<IOSWalletAttemptResult, IOSVaultFailure>?>(nil)
    let cleanupCount = CredentialBiometricLockedBox(0)
    var controller: IOSWalletPINViewController!
    var flow: IOSWalletPINAttemptFlow!
    var host: CredentialBiometricWindowHost!

    try onMain {
      host = try CredentialBiometricWindowHost()
      flow = IOSWalletPINAttemptFlow(
        purpose: .authorize,
        worker: DispatchQueue(label: "credential-biometric.settings.inactive"),
        presenter: {
          controller = $0
          host.present($0)
        },
        attempt: { _, attemptCurrent in
          current.update { $0 = attemptCurrent }
          workerStarted.fulfill()
          XCTAssertEqual(allowWorker.wait(timeout: .now() + 8), .success)
          return IOSWalletAttemptResult(
            outcome: .ok, delayMilliseconds: 0,
            continuation: Data(repeating: 0x51, count: 32))
        },
        revokedSuccessCleanup: { cleanupCount.update { $0 += 1 } })
      flow.start { result in
        outcome.update { $0 = result }
        terminal.fulfill()
      }
    }
    defer { onMain { host.close() }; _ = flow }

    waitUntilReadyAndEnterPIN(controller, in: host)

    wait(for: [workerStarted], timeout: 1)
    onMain {
      controller.testDisplayRefusal = { .inactive }
      controller.testCaptureTraitChanged()
    }
    XCTAssertTrue(try XCTUnwrap(current.read())(),
      "The accepted credential check must remain current during its OS biometric prompt")
    XCTAssertNil(outcome.read())

    allowWorker.signal()
    wait(for: [terminal], timeout: 2)
    guard let finished = outcome.read(), case .success(let result) = finished else {
      return XCTFail("Temporary biometric-owned inactivity must preserve authorization")
    }
    XCTAssertEqual(result.outcome, .ok)
    XCTAssertEqual(result.continuation, Data(repeating: 0x51, count: 32))
    XCTAssertEqual(cleanupCount.read(), 0)
  }

  func testSettingsAuthorizationCaptureAndBackgroundRevokeBeforeWorkerDrain() throws {
    for interruption in Interruption.allCases {
      try checkSettingsAuthorizationRevocation(interruption)
    }
  }

  func testCredentialChangeSurvivesBiometricOwnedInactiveAndAdvancesToNewCredential() throws {
    let workerStarted = expectation(description: "old credential worker started")
    let setPresented = expectation(description: "new credential phase presented")
    let terminal = expectation(description: "credential change cancelled after regression boundary")
    let allowWorker = DispatchSemaphore(value: 0)
    let current = CredentialBiometricLockedBox<(() -> Bool)?>(nil)
    let releaseCount = CredentialBiometricLockedBox(0)
    let outcome = CredentialBiometricLockedBox<Result<Void, IOSVaultFailure>?>(nil)
    let authorization = Data(repeating: 0x62, count: 32)
    var controller: IOSWalletPINViewController!
    var flow: IOSWalletPasscodeChangeFlow!
    var host: CredentialBiometricWindowHost!

    try onMain {
      host = try CredentialBiometricWindowHost()
      flow = IOSWalletPasscodeChangeFlow(
        worker: DispatchQueue(label: "credential-biometric.change.inactive"),
        presenter: {
          controller = $0
          controller.testPhaseChanged = { purpose, _ in
            if purpose == .set { setPresented.fulfill() }
          }
          host.present($0)
        },
        oldAttempt: { _, _, attemptCurrent in
          current.update { $0 = attemptCurrent }
          workerStarted.fulfill()
          XCTAssertEqual(allowWorker.wait(timeout: .now() + 8), .success)
          return IOSWalletAttemptResult(
            outcome: .ok, delayMilliseconds: 0, continuation: authorization)
        },
        newAttempt: { _, _, _ in
          XCTFail("The regression stops before submitting the new credential")
          throw IOSVaultFailure.storage
        },
        release: {
          XCTAssertEqual($0, authorization)
          releaseCount.update { $0 += 1 }
        })
      flow.start { result in
        outcome.update { $0 = result }
        terminal.fulfill()
      }
    }
    defer { onMain { host.close() } }

    waitUntilReadyAndEnterPIN(controller, in: host)

    wait(for: [workerStarted], timeout: 1)
    onMain {
      controller.testDisplayRefusal = { .inactive }
      controller.testCaptureTraitChanged()
    }
    XCTAssertTrue(try XCTUnwrap(current.read())(),
      "The old-credential biometric check must remain current during transient inactivity")
    XCTAssertNil(outcome.read())

    allowWorker.signal()
    wait(for: [setPresented], timeout: 2)
    onMain { flow.cancel() }
    wait(for: [terminal], timeout: 2)
    XCTAssertEqual(outcome.read()?.credentialBiometricFailure, .cancelled)
    XCTAssertEqual(releaseCount.read(), 1)
  }

  func testCredentialChangeCaptureAndBackgroundRevokeBeforeWorkerDrain() throws {
    for interruption in Interruption.allCases {
      try checkCredentialChangeRevocation(interruption)
    }
  }

  func testCancelledPINFlowPreservesAllFixedBiometricPolicyChangeFailuresAfterWorkerDrain() throws {
    for failure: IOSVaultFailure in [
      .biometricPolicyChangedFaceID, .biometricPolicyChangedTouchID,
      .biometricPolicyChangedOpticID, .biometricPolicyChangedBiometrics,
    ] {
      try checkCancelledAuthorizationWorkerOutcome(failure, expected: failure)
    }
  }

  func testCancelledPINFlowKeepsGenericFailuresCancelledAndStorageTerminal() throws {
    try checkCancelledAuthorizationWorkerOutcome(.denied, expected: .cancelled)
    try checkCancelledAuthorizationWorkerOutcome(.unavailable, expected: .cancelled)
    try checkCancelledAuthorizationWorkerOutcome(.storage, expected: .storage)
  }

  func testCancelledPINFlowCleanupFailureOverridesSuccessfulWorkerWithoutPublishingGrant() throws {
    try checkCancelledAuthorizationWorkerOutcome(nil, cleanupFails: true, expected: .storage)
  }

  private func checkCancelledAuthorizationWorkerOutcome(
    _ workerFailure: IOSVaultFailure?, cleanupFails: Bool = false,
    expected: IOSVaultFailure
  ) throws {
    let workerStarted = expectation(description: "authorization worker held before terminal outcome")
    let terminal = expectation(description: "authorization completion after cancelled worker drains")
    let cancellation = expectation(description: "exact cancellation result after worker drains")
    terminal.assertForOverFulfill = true
    cancellation.assertForOverFulfill = true
    let releaseWorker = DispatchSemaphore(value: 0)
    let current = CredentialBiometricLockedBox<(() -> Bool)?>(nil)
    let outcome = CredentialBiometricLockedBox<Result<IOSWalletAttemptResult, IOSVaultFailure>?>(nil)
    let cancellationOutcome = CredentialBiometricLockedBox<Result<IOSWalletAttemptResult, IOSVaultFailure>?>(nil)
    let completionCount = CredentialBiometricLockedBox(0)
    let cancellationCount = CredentialBiometricLockedBox(0)
    let cleanupCount = CredentialBiometricLockedBox(0)
    var controller: IOSWalletPINViewController!
    var flow: IOSWalletPINAttemptFlow!
    var host: CredentialBiometricWindowHost!

    try onMain {
      host = try CredentialBiometricWindowHost()
      flow = IOSWalletPINAttemptFlow(
        purpose: .authorize,
        worker: DispatchQueue(label: "credential-biometric.cancelled-terminal"),
        presenter: {
          controller = $0
          host.present($0)
        },
        attempt: { _, attemptCurrent in
          current.update { $0 = attemptCurrent }
          workerStarted.fulfill()
          XCTAssertEqual(releaseWorker.wait(timeout: .now() + 8), .success)
          if let workerFailure { throw workerFailure }
          return IOSWalletAttemptResult(
            outcome: .ok, delayMilliseconds: 0,
            continuation: Data(repeating: 0x95, count: 32))
        },
        revokedSuccessCleanup: {
          cleanupCount.update { $0 += 1 }
          if cleanupFails { throw IOSVaultFailure.storage }
        })
      flow.start { result in
        if case .success = result { XCTFail("A cancelled flow must not publish a successful grant or result") }
        outcome.update { $0 = result }
        completionCount.update { $0 += 1 }
        terminal.fulfill()
      }
    }
    defer { releaseWorker.signal(); onMain { host.close() }; _ = flow }

    waitUntilReadyAndEnterPIN(controller, in: host)
    wait(for: [workerStarted], timeout: 1)
    onMain {
      flow.cancelReporting { result in
        if case .success = result { XCTFail("Cancellation acknowledgement must not return authorization") }
        cancellationOutcome.update { $0 = result }
        cancellationCount.update { $0 += 1 }
        cancellation.fulfill()
      }
    }
    XCTAssertFalse(try XCTUnwrap(current.read())())
    XCTAssertNil(outcome.read(), "Cancellation cannot complete before the accepted worker drains")
    XCTAssertNil(cancellationOutcome.read())
    XCTAssertEqual(cleanupCount.read(), 0)

    releaseWorker.signal()
    wait(for: [terminal, cancellation], timeout: 2)
    XCTAssertEqual(outcome.read()?.credentialBiometricFailure, expected)
    XCTAssertEqual(cancellationOutcome.read()?.credentialBiometricFailure, expected)
    XCTAssertEqual(completionCount.read(), 1)
    XCTAssertEqual(cancellationCount.read(), 1)
    XCTAssertEqual(cleanupCount.read(), workerFailure == nil ? 1 : 0)
    onMain { flow.cancel() }
    XCTAssertEqual(completionCount.read(), 1, "Repeated cancellation must not republish the terminal result")
    XCTAssertEqual(cancellationCount.read(), 1)
    XCTAssertEqual(outcome.read()?.credentialBiometricFailure, expected)
  }

  private func checkSettingsAuthorizationRevocation(_ interruption: Interruption) throws {
    let workerStarted = expectation(description: "settings worker started for \(interruption)")
    let terminal = expectation(description: "settings authorization retired for \(interruption)")
    let allowWorker = DispatchSemaphore(value: 0)
    let current = CredentialBiometricLockedBox<(() -> Bool)?>(nil)
    let outcome = CredentialBiometricLockedBox<Result<IOSWalletAttemptResult, IOSVaultFailure>?>(nil)
    let cleanupCount = CredentialBiometricLockedBox(0)
    var controller: IOSWalletPINViewController!
    var flow: IOSWalletPINAttemptFlow!
    var host: CredentialBiometricWindowHost!

    try onMain {
      host = try CredentialBiometricWindowHost()
      flow = IOSWalletPINAttemptFlow(
        purpose: .authorize,
        worker: DispatchQueue(label: "credential-biometric.settings.revoke"),
        presenter: {
          controller = $0
          host.present($0)
        },
        attempt: { _, attemptCurrent in
          current.update { $0 = attemptCurrent }
          workerStarted.fulfill()
          XCTAssertEqual(allowWorker.wait(timeout: .now() + 8), .success)
          return IOSWalletAttemptResult(
            outcome: .ok, delayMilliseconds: 0,
            continuation: Data(repeating: 0x73, count: 32))
        },
        revokedSuccessCleanup: { cleanupCount.update { $0 += 1 } })
      flow.start { result in
        outcome.update { $0 = result }
        terminal.fulfill()
      }
    }
    defer { onMain { host.close() }; _ = flow }

    waitUntilReadyAndEnterPIN(controller, in: host)

    wait(for: [workerStarted], timeout: 1)
    onMain { interrupt(controller, with: interruption) }
    XCTAssertFalse(try XCTUnwrap(current.read())(),
      "Capture and background must revoke the accepted credential check")
    XCTAssertNil(outcome.read(), "Revocation must wait for accepted worker cleanup")
    XCTAssertEqual(cleanupCount.read(), 0)

    allowWorker.signal()
    wait(for: [terminal], timeout: 2)
    XCTAssertEqual(outcome.read()?.credentialBiometricFailure, .cancelled)
    XCTAssertEqual(cleanupCount.read(), 1)
  }

  private func checkCredentialChangeRevocation(_ interruption: Interruption) throws {
    let workerStarted = expectation(description: "old credential worker started for \(interruption)")
    let terminal = expectation(description: "credential change retired for \(interruption)")
    let allowWorker = DispatchSemaphore(value: 0)
    let current = CredentialBiometricLockedBox<(() -> Bool)?>(nil)
    let outcome = CredentialBiometricLockedBox<Result<Void, IOSVaultFailure>?>(nil)
    let setTransitions = CredentialBiometricLockedBox(0)
    let releaseCount = CredentialBiometricLockedBox(0)
    let authorization = Data(repeating: 0x84, count: 32)
    var controller: IOSWalletPINViewController!
    var flow: IOSWalletPasscodeChangeFlow!
    var host: CredentialBiometricWindowHost!

    try onMain {
      host = try CredentialBiometricWindowHost()
      flow = IOSWalletPasscodeChangeFlow(
        worker: DispatchQueue(label: "credential-biometric.change.revoke"),
        presenter: {
          controller = $0
          controller.testPhaseChanged = { purpose, _ in
            if purpose == .set { setTransitions.update { $0 += 1 } }
          }
          host.present($0)
        },
        oldAttempt: { _, _, attemptCurrent in
          current.update { $0 = attemptCurrent }
          workerStarted.fulfill()
          XCTAssertEqual(allowWorker.wait(timeout: .now() + 8), .success)
          return IOSWalletAttemptResult(
            outcome: .ok, delayMilliseconds: 0, continuation: authorization)
        },
        newAttempt: { _, _, _ in
          XCTFail("A revoked old credential must not advance to a new credential attempt")
          throw IOSVaultFailure.storage
        },
        release: {
          XCTAssertEqual($0, authorization)
          releaseCount.update { $0 += 1 }
        })
      flow.start { result in
        outcome.update { $0 = result }
        terminal.fulfill()
      }
    }
    defer { onMain { host.close() }; _ = flow }

    waitUntilReadyAndEnterPIN(controller, in: host)

    wait(for: [workerStarted], timeout: 1)
    onMain { interrupt(controller, with: interruption) }
    XCTAssertFalse(try XCTUnwrap(current.read())(),
      "Capture and background must revoke the accepted old-credential check")
    XCTAssertNil(outcome.read(), "Revocation must wait for accepted worker cleanup")
    XCTAssertEqual(setTransitions.read(), 0)
    XCTAssertEqual(releaseCount.read(), 0)

    allowWorker.signal()
    wait(for: [terminal], timeout: 2)
    XCTAssertEqual(
      outcome.read()?.credentialBiometricFailure, interruption.expectedPasscodeFailure)
    XCTAssertEqual(setTransitions.read(), 0)
    XCTAssertEqual(releaseCount.read(), 1)
  }

  private func interrupt(
    _ controller: IOSWalletPINViewController,
    with interruption: Interruption
  ) {
    precondition(Thread.isMainThread)
    switch interruption {
    case .capture:
      controller.testDisplayRefusal = { .screenCaptureActive }
      controller.testCaptureTraitChanged()
    case .background:
      NotificationCenter.default.post(
        name: UIApplication.didEnterBackgroundNotification, object: nil)
    }
  }

  private func enterPIN(in controller: IOSWalletPINViewController) {
    precondition(Thread.isMainThread)
    let buttons = NativeRecoveryTestUI.descendants(controller.view).compactMap { $0 as? UIButton }
    for digit in ["1", "2", "3", "4", "5", "6"] {
      let button = buttons.first { $0.title(for: .normal) == digit }
      XCTAssertNotNil(button)
      XCTAssertEqual(button?.isEnabled, true)
      button?.sendActions(for: .touchUpInside)
    }
  }

  private func waitUntilReadyAndEnterPIN(
    _ controller: IOSWalletPINViewController,
    in host: CredentialBiometricWindowHost
  ) {
    let ready = expectation(for: NSPredicate { _, _ in
      self.onMain {
        let digit = NativeRecoveryTestUI.descendants(controller.view)
          .compactMap { $0 as? UIButton }
          .first { $0.title(for: .normal) == "1" }
        return host.presenter.presentedViewController === controller &&
          controller.view.window === host.window &&
          controller.view.window?.windowScene === host.window.windowScene &&
          controller.view.window?.windowScene?.activationState == .foregroundActive &&
          !controller.testShieldVisible && digit?.isEnabled == true
      }
    }, evaluatedWith: controller)
    wait(for: [ready], timeout: 8)
    onMain {
      XCTAssertTrue(host.presenter.presentedViewController === controller)
      XCTAssertTrue(controller.view.window === host.window)
      XCTAssertTrue(controller.view.window?.windowScene === host.window.windowScene)
      XCTAssertEqual(controller.view.window?.windowScene?.activationState, .foregroundActive)
      XCTAssertFalse(controller.testShieldVisible)
      enterPIN(in: controller)
    }
  }

  @discardableResult
  private func onMain<Value>(_ body: () throws -> Value) rethrows -> Value {
    if Thread.isMainThread { return try body() }
    return try DispatchQueue.main.sync(execute: body)
  }
}

private extension Result {
  var credentialBiometricFailure: Failure? {
    if case .failure(let failure) = self { return failure }
    return nil
  }
}
