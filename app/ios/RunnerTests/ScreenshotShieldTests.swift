import QuartzCore
import UIKit
import XCTest
@testable import Runner

private final class TextFieldWithoutSecureCanvas: UITextField {
  override var subviews: [UIView] { [] }
}

/// Shield lifecycle uses injected window/canvas/notification boundaries; no
/// test captures the screen or depends on the simulator's secure renderer.
@MainActor
final class ScreenshotShieldTests: XCTestCase {
  private func hostedWindow(width: CGFloat = 393, height: CGFloat = 852) -> (CALayer, UIWindow) {
    let host = CALayer()
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: height))
    host.addSublayer(window.layer)
    return (host, window)
  }

  func testWaitsForWindowSizeAndKeepsSecureContainerFullSized() async throws {
    let notifications = NotificationCenter()
    let (host, window) = hostedWindow(width: 0, height: 0)
    let canvas = CALayer()
    var field: UITextField?
    let shield = IOSScreenshotShield(
      windowProvider: { window },
      canvasProvider: { secure in
        field = secure
        secure.layer.addSublayer(canvas)
        return canvas
      },
      notificationCenter: notifications)
    shield.setEnabled(true)
    XCTAssertEqual(shield.state, .pending("no_window_size"))
    XCTAssertTrue(window.layer.superlayer === host)
    XCTAssertNil(field, "A sizeless window must not enter the secure canvas")

    let full = CGRect(x: 0, y: 0, width: 375, height: 812)
    window.frame = full
    XCTAssertNil(field)
    await withCheckedContinuation { next in DispatchQueue.main.async { next.resume() } }
    let secure = try XCTUnwrap(field)
    secure.layoutIfNeeded()
    window.layoutIfNeeded()
    XCTAssertTrue(shield.isConfirmedAttached(to: window))
    XCTAssertEqual(window.bounds.size, full.size)
    XCTAssertEqual(secure.bounds.size, full.size)
    XCTAssertEqual(canvas.frame, full)

    let landscape = CGRect(x: 0, y: 0, width: 812, height: 375)
    window.frame = landscape
    await withCheckedContinuation { next in DispatchQueue.main.async { next.resume() } }
    secure.layoutIfNeeded()
    XCTAssertEqual(window.bounds.size, landscape.size)
    XCTAssertEqual(secure.bounds.size, landscape.size)
    XCTAssertEqual(canvas.frame, landscape)
  }

  func testRetriesPendingAttachOnActivationAndDisables() {
    let notifications = NotificationCenter()
    var activeWindow: UIWindow?
    let canvas = CALayer()
    let shield = IOSScreenshotShield(
      windowProvider: { activeWindow },
      canvasProvider: { field in field.layer.addSublayer(canvas); return canvas },
      notificationCenter: notifications)
    var states: [IOSScreenshotShield.State] = []
    shield.onStateChanged = { states.append($0) }
    shield.setEnabled(true)
    XCTAssertEqual(shield.state, .pending("no_window"))
    let (_, window) = hostedWindow()
    XCTAssertFalse(shield.isConfirmedAttached(to: window))
    activeWindow = window
    notifications.post(name: UIScene.didActivateNotification, object: nil)
    XCTAssertEqual(shield.state, .applied)
    XCTAssertTrue(window.layer.superlayer === canvas)
    XCTAssertEqual(canvas.frame.size, window.bounds.size)
    XCTAssertTrue(shield.isConfirmedAttached(to: window))
    shield.setEnabled(false)
    XCTAssertEqual(shield.state, .disabled)
    XCTAssertFalse(shield.isConfirmedAttached(to: window), "A disabled shield cannot be confirmed")
    XCTAssertEqual(states, [.pending("no_window"), .applied, .disabled])
  }

  func testSceneReassertRetriesPendingAttachWithoutNotification() {
    var activeWindow: UIWindow?
    let canvas = CALayer()
    let shield = IOSScreenshotShield(
      windowProvider: { activeWindow },
      canvasProvider: { field in field.layer.addSublayer(canvas); return canvas },
      notificationCenter: NotificationCenter())
    shield.setEnabled(true)
    XCTAssertEqual(shield.state, .pending("no_window"))
    let (_, window) = hostedWindow()
    activeWindow = window
    shield.reassert()
    XCTAssertEqual(shield.state, .applied)
    XCTAssertTrue(shield.isConfirmedAttached(to: window))
  }

  func testDoesNotAttachAfterPendingRequestIsDisabled() {
    let notifications = NotificationCenter()
    var resolutions = 0
    let shield = IOSScreenshotShield(
      windowProvider: { resolutions += 1; return nil },
      notificationCenter: notifications)
    shield.setEnabled(true)
    shield.setEnabled(false)
    notifications.post(name: UIScene.didActivateNotification, object: nil)
    XCTAssertEqual(resolutions, 1)
    XCTAssertEqual(shield.state, .disabled)
  }

  func testRepeatedEnableAndActivationGraftOnce() {
    let notifications = NotificationCenter()
    let (host, window) = hostedWindow()
    let canvas = CALayer()
    var canvasRequests = 0
    let shield = IOSScreenshotShield(
      windowProvider: { window },
      canvasProvider: { field in
        canvasRequests += 1
        field.layer.addSublayer(canvas)
        return canvas
      },
      notificationCenter: notifications)
    var states: [IOSScreenshotShield.State] = []
    shield.onStateChanged = { states.append($0) }
    shield.setEnabled(true)
    shield.setEnabled(true)
    shield.reassert()
    notifications.post(name: UIScene.didActivateNotification, object: nil)
    notifications.post(name: UIApplication.didBecomeActiveNotification, object: nil)
    XCTAssertEqual(canvasRequests, 1)
    XCTAssertEqual(states, [.applied])
    XCTAssertTrue(window.layer.superlayer === canvas)
    XCTAssertEqual(host.sublayers?.count, 1, "Only the secure field layer replaces the window layer")
    XCTAssertTrue(shield.isConfirmedAttached(to: window))
  }

  func testKillSwitchFailsWithoutTouchingWindow() {
    let (host, window) = hostedWindow()
    var resolutions = 0
    let shield = IOSScreenshotShield(
      windowProvider: { resolutions += 1; return window },
      canvasProvider: { field in let canvas = CALayer(); field.layer.addSublayer(canvas); return canvas },
      notificationCenter: NotificationCenter(), blankingEnabled: false)
    shield.setEnabled(true)
    shield.reassert()
    XCTAssertEqual(shield.state, .failed("native_blanking_disabled"))
    XCTAssertEqual(resolutions, 0)
    XCTAssertTrue(window.layer.superlayer === host)
    XCTAssertFalse(shield.isConfirmedAttached(to: window))
  }

  func testRejectsUnknownCanvasWithoutChangingWindow() {
    let (host, window) = hostedWindow()
    let shield = IOSScreenshotShield(
      windowProvider: { window }, canvasProvider: { _ in nil },
      notificationCenter: NotificationCenter())
    shield.setEnabled(true)
    XCTAssertTrue(window.layer.superlayer === host)
    XCTAssertEqual(shield.state, .failed("secure_canvas_unavailable"))
    XCTAssertFalse(shield.isConfirmedAttached(to: window))
    let plainField = TextFieldWithoutSecureCanvas()
    plainField.layer.addSublayer(CALayer())
    XCTAssertNil(IOSScreenshotShield.secureCanvasLayer(of: plainField))
  }

  func testRestoresOldWindowOnReplacementAndConfirmsOnlyCurrentWindow() {
    let host = CALayer()
    let first = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
    let second = UIWindow(frame: CGRect(x: 0, y: 0, width: 852, height: 393))
    host.addSublayer(first.layer)
    host.addSublayer(second.layer)
    var active = first
    let canvas = CALayer()
    let notifications = NotificationCenter()
    let shield = IOSScreenshotShield(
      windowProvider: { active },
      canvasProvider: { field in field.layer.addSublayer(canvas); return canvas },
      notificationCenter: notifications)
    shield.setEnabled(true)
    XCTAssertTrue(shield.isConfirmedAttached(to: first))
    active = second
    notifications.post(name: UIScene.didActivateNotification, object: nil)
    XCTAssertTrue(first.layer.superlayer === host)
    XCTAssertTrue(second.layer.superlayer === canvas)
    XCTAssertEqual(canvas.frame.size, second.bounds.size)
    XCTAssertEqual(shield.state, .applied)
    XCTAssertFalse(shield.isConfirmedAttached(to: first))
    XCTAssertTrue(shield.isConfirmedAttached(to: second))
  }

  func testDetachedGraftIsNotConfirmed() {
    let (host, window) = hostedWindow()
    let canvas = CALayer()
    let shield = IOSScreenshotShield(
      windowProvider: { window },
      canvasProvider: { field in field.layer.addSublayer(canvas); return canvas },
      notificationCenter: NotificationCenter())
    shield.setEnabled(true)
    XCTAssertTrue(shield.isConfirmedAttached(to: window))
    host.addSublayer(window.layer)
    XCTAssertFalse(shield.isConfirmedAttached(to: window), "A window layer moved off the canvas fails closed")
    XCTAssertFalse(shield.isConfirmedAttached(to: nil))
    shield.reassert()
    XCTAssertTrue(shield.isConfirmedAttached(to: window))
    shield.detach()
    shield.reassert()
    XCTAssertTrue(window.layer.superlayer === host)
    XCTAssertFalse(shield.isConfirmedAttached(to: window))
    XCTAssertEqual(host.sublayers?.count, 1)
    shield.setEnabled(true)
    XCTAssertTrue(shield.isConfirmedAttached(to: window))
    shield.detach()
  }

  func testAppliesInlineOnMainThread() {
    var didApply = false
    IOSScreenshotShield.performOnMain { didApply = true }
    XCTAssertTrue(didApply)
  }

  func testRestoresWindowLayerBeforeRegrafting() {
    let hostLayer = CALayer()
    let secureLayer = CALayer()
    let canvasLayer = CALayer()
    let windowLayer = CALayer()
    hostLayer.addSublayer(secureLayer)
    secureLayer.addSublayer(canvasLayer)
    canvasLayer.addSublayer(windowLayer)
    IOSScreenshotShield.restoreLayerHierarchy(windowLayer: windowLayer, secureLayer: secureLayer)
    XCTAssertTrue(windowLayer.superlayer === hostLayer)
    XCTAssertNil(secureLayer.superlayer)
    XCTAssertFalse(canvasLayer.sublayers?.contains(windowLayer) ?? false)
  }

  func testRouteInformsForEveryConfirmedSurfaceAndOtherwiseKeepsTermination() {
    typealias Route = IOSScreenshotRoute
    XCTAssertEqual(Route.decide(shieldConfirmed: true, privatePresentation: true), .inform)
    XCTAssertEqual(Route.decide(shieldConfirmed: true, privatePresentation: false), .inform)
    // Without a confirmed shield the pre-shield policy is unchanged.
    XCTAssertEqual(Route.decide(shieldConfirmed: false, privatePresentation: true), .terminate)
    XCTAssertEqual(Route.decide(shieldConfirmed: false, privatePresentation: false), .ignore)
  }

  func testUnsafeCaptureCoversIdleWindowWithoutPrivatePresentation() {
    let admission = IOSRustAdmission()
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() },
      testVault: IOSVaultCoordinator(admission: admission), admission: admission, testPresentationSafe: { false })
    XCTAssertFalse(bridge.hasPrivatePresentation)
    let scene = SceneDelegate()
    let window = UIWindow(frame: UIScreen.main.bounds)
    scene.window = window
    scene.testNativeBridge = bridge
    scene.reconcileCapture(.unknown)
    guard let cover = window.viewWithTag(IOSScanPreviewHost.privacyCoverTag),
          let mark = cover.subviews.first as? UIImageView else { return XCTFail("Missing cover") }
    XCTAssertTrue(cover.accessibilityElementsHidden)
    XCTAssertEqual(cover.subviews, [mark])
    scene.reconcileCapture(.detected)
    scene.reconcileCapture(.detected)
    window.layoutIfNeeded()
    XCTAssertEqual(cover.subviews.count, 2)
    guard let notice = cover.subviews.last as? UIStackView else { return XCTFail("Missing capture notice") }
    let labels = notice.arrangedSubviews.compactMap { $0 as? UILabel }
    XCTAssertEqual(labels.map(\.text), ["Screen hidden", "Stop screen recording or mirroring to continue."])
    XCTAssertTrue(notice.isAccessibilityElement)
    XCTAssertEqual(notice.accessibilityLabel, "Screen hidden. Stop screen recording or mirroring to continue.")
    XCTAssertTrue(cover.accessibilityViewIsModal)
    XCTAssertFalse(cover.accessibilityElementsHidden)
    XCTAssertTrue(cover.bounds.contains(notice.frame))
    XCTAssertGreaterThan(notice.frame.minY, mark.frame.maxY)
    XCTAssertEqual((mark.frame.minY + notice.frame.maxY) / 2, cover.safeAreaLayoutGuide.layoutFrame.midY, accuracy: 1)
    XCTAssertTrue(labels.allSatisfy { $0.bounds.height > 0 })
    XCTAssertTrue(cover.isOpaque)
    XCTAssertEqual(cover.alpha, 1)
    scene.reconcileCapture(.unknown)
    window.layoutIfNeeded()
    XCTAssertEqual(mark.frame.midY, cover.bounds.midY, accuracy: 0.5)
    XCTAssertTrue(cover.accessibilityElementsHidden)
    XCTAssertEqual(cover.subviews, [mark])
    XCTAssertTrue(window.subviews.last === cover)
    XCTAssertTrue(bridge.requiresPrivacyCover)
  }

  func testSceneInformsWithConfirmedShieldAndIgnoresWithoutOne() {
    let admission = IOSRustAdmission()
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: IOSVaultCoordinator(admission: admission), admission: admission)
    var blocked = 0
    bridge.testScreenshotBlocked = { blocked += 1 }
    XCTAssertFalse(bridge.hasPrivatePresentation)
    let coverBefore = bridge.requiresPrivacyCover
    let scene = SceneDelegate()
    scene.testNativeBridge = bridge
    var confirmed = false
    scene.testScreenshotShieldConfirmed = { confirmed }
    scene.testScreenshotTaken()
    XCTAssertEqual(blocked, 0, "Without a confirmed shield an idle screen keeps today's no-op")
    confirmed = true
    scene.testScreenshotTaken()
    XCTAssertEqual(blocked, 1)
    XCTAssertEqual(bridge.requiresPrivacyCover, coverBefore, "Informing changes no cover requirement")
  }
}
