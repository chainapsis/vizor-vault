import UIKit
import XCTest

@testable import Runner

final class PrivacyCoverAppearanceTests: XCTestCase {
  private final class ControlledAnimator: IOSPrivacyCoverAnimating {
    let animations: () -> Void
    private var completions: [(UIViewAnimatingPosition) -> Void] = []
    var started = false
    var stoppedWithoutFinishing: Bool?

    init(animations: @escaping () -> Void) { self.animations = animations }

    func addCompletion(_ completion: @escaping (UIViewAnimatingPosition) -> Void) {
      completions.append(completion)
    }

    func startAnimation() {
      started = true
      animations()
    }

    func stopAnimation(_ withoutFinishing: Bool) {
      stoppedWithoutFinishing = withoutFinishing
    }

    func complete(at position: UIViewAnimatingPosition = .end) {
      for completion in completions { completion(position) }
    }
  }

  private final class Rig {
    var reduceMotion = false
    var durations: [TimeInterval] = []
    var animators: [ControlledAnimator] = []

    lazy var appearance = IOSPrivacyCoverAppearance(
      reduceMotionEnabled: { [weak self] in self?.reduceMotion == true },
      makeAnimator: { [weak self] duration, animations in
        let animator = ControlledAnimator(animations: animations)
        self?.durations.append(duration)
        self?.animators.append(animator)
        return animator
      })
  }

  private let tag = IOSScanPreviewHost.privacyCoverTag

  private func onMain<T>(_ body: () throws -> T) rethrows -> T {
    if Thread.isMainThread { return try body() }
    return try DispatchQueue.main.sync(execute: body)
  }

  private func window() -> UIWindow {
    UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 812))
  }

  func testInstallUsesVaultGroundAndIsSynchronouslyOpaqueAndTopmost() throws {
    try onMain {
      for style in [UIUserInterfaceStyle.light, .dark] {
        let rig = Rig()
        let window = window()
        window.overrideUserInterfaceStyle = style
        window.addSubview(UIView(frame: window.bounds))

        rig.appearance.install(in: window, tag: tag)

        let cover = try XCTUnwrap(window.viewWithTag(tag))
        let traits = UITraitCollection(userInterfaceStyle: style)
        XCTAssertEqual(
          cover.backgroundColor?.resolvedColor(with: traits),
          IOSRecoveryStyle.ground.resolvedColor(with: traits))
        XCTAssertEqual(cover.alpha, 1)
        XCTAssertTrue(cover.isOpaque)
        XCTAssertTrue(cover.isUserInteractionEnabled)
        XCTAssertEqual(cover.frame, window.bounds)
        XCTAssertEqual(cover.autoresizingMask, [.flexibleWidth, .flexibleHeight])
        XCTAssertTrue(window.subviews.last === cover)
      }
    }
  }

  func testUnsafePredicatesNeverStartFadeAndRestoreOpaqueTopmostCover() throws {
    try onMain {
      let cases = [
        (foreground: false, captureSafe: true, cleanup: false),
        (foreground: true, captureSafe: false, cleanup: false),
        (foreground: true, captureSafe: true, cleanup: true),
      ]
      for value in cases {
        let rig = Rig()
        let window = window()
        rig.appearance.install(in: window, tag: tag)
        let cover = try XCTUnwrap(window.viewWithTag(tag))
        cover.alpha = 0.35
        window.addSubview(UIView(frame: window.bounds))

        rig.appearance.removeIfSafe(
          in: window, tag: tag,
          foregroundActive: value.foreground, captureSafe: value.captureSafe,
          cleanupRequiresCover: value.cleanup)

        XCTAssertTrue(window.viewWithTag(tag) === cover)
        XCTAssertEqual(cover.alpha, 1)
        XCTAssertTrue(cover.isOpaque)
        XCTAssertTrue(window.subviews.last === cover)
        XCTAssertTrue(rig.animators.isEmpty)
      }
    }
  }

  func testSafeRemovalFadesFor140MillisecondsAndOnlyCurrentCompletionRemoves() throws {
    try onMain {
      let rig = Rig()
      let window = window()
      rig.appearance.install(in: window, tag: tag)
      let cover = try XCTUnwrap(window.viewWithTag(tag))

      rig.appearance.removeIfSafe(
        in: window, tag: tag, foregroundActive: true,
        captureSafe: true, cleanupRequiresCover: false)

      let animator = try XCTUnwrap(rig.animators.first)
      XCTAssertEqual(rig.durations, [0.14])
      XCTAssertTrue(animator.started)
      XCTAssertTrue(window.viewWithTag(tag) === cover)
      XCTAssertEqual(cover.alpha, 0)
      rig.appearance.removeIfSafe(
        in: window, tag: tag, foregroundActive: true,
        captureSafe: true, cleanupRequiresCover: false)
      XCTAssertEqual(rig.animators.count, 1)
      animator.complete()
      XCTAssertNil(window.viewWithTag(tag))
    }
  }

  func testReinstallAtMultipleFadeFractionsCancelsAndDefeatsStaleCompletion() throws {
    try onMain {
      for fraction in [CGFloat(0), 0.5, 0.99] {
        let rig = Rig()
        let window = window()
        rig.appearance.install(in: window, tag: tag)
        let cover = try XCTUnwrap(window.viewWithTag(tag))
        rig.appearance.removeIfSafe(
          in: window, tag: tag, foregroundActive: true,
          captureSafe: true, cleanupRequiresCover: false)
        let stale = try XCTUnwrap(rig.animators.first)
        cover.alpha = 1 - fraction
        cover.backgroundColor = .clear
        cover.isOpaque = false

        rig.appearance.install(in: window, tag: tag)

        XCTAssertEqual(stale.stoppedWithoutFinishing, true)
        XCTAssertTrue(window.viewWithTag(tag) === cover)
        XCTAssertEqual(cover.alpha, 1)
        XCTAssertEqual(cover.backgroundColor, IOSRecoveryStyle.ground)
        XCTAssertTrue(cover.isOpaque)
        XCTAssertTrue(window.subviews.last === cover)
        stale.complete()
        XCTAssertTrue(window.viewWithTag(tag) === cover)
      }
    }
  }

  func testUnsafeEventDuringFadeRestoresOpacityAndInvalidatesCompletionGeneration() throws {
    try onMain {
      let rig = Rig()
      let window = window()
      rig.appearance.install(in: window, tag: tag)
      let cover = try XCTUnwrap(window.viewWithTag(tag))
      rig.appearance.removeIfSafe(
        in: window, tag: tag, foregroundActive: true,
        captureSafe: true, cleanupRequiresCover: false)
      let stale = try XCTUnwrap(rig.animators.first)
      cover.alpha = 0.4

      rig.appearance.removeIfSafe(
        in: window, tag: tag, foregroundActive: true,
        captureSafe: false, cleanupRequiresCover: false)

      XCTAssertEqual(stale.stoppedWithoutFinishing, true)
      XCTAssertEqual(cover.alpha, 1)
      XCTAssertTrue(window.subviews.last === cover)
      stale.complete()
      XCTAssertTrue(window.viewWithTag(tag) === cover)

      rig.appearance.removeIfSafe(
        in: window, tag: tag, foregroundActive: true,
        captureSafe: true, cleanupRequiresCover: false)
      let current = try XCTUnwrap(rig.animators.last)
      XCTAssertFalse(current === stale)
      stale.complete()
      XCTAssertTrue(window.viewWithTag(tag) === cover)
      current.complete()
      XCTAssertNil(window.viewWithTag(tag))
    }
  }

  func testWalletLockGuidanceStaysOpaqueReadableAndUniqueUntilSafeRemoval() throws {
    try onMain {
      for style in [UIUserInterfaceStyle.light, .dark] {
        let rig = Rig()
        let window = window()
        window.overrideUserInterfaceStyle = style
        rig.appearance.install(in: window, tag: tag)
        let cover = try XCTUnwrap(window.viewWithTag(tag))
        rig.appearance.removeIfSafe(in: window, tag: tag, foregroundActive: true,
          captureSafe: true, cleanupRequiresCover: false)
        let staleFade = try XCTUnwrap(rig.animators.first)

        rig.appearance.setWalletLockFailureGuidance(true, in: window, tag: tag)
        rig.appearance.install(in: window, tag: tag)
        rig.appearance.setWalletLockFailureGuidance(true, in: window, tag: tag)
        staleFade.complete()

        let labels = cover.subviews.compactMap { $0 as? UILabel }
        XCTAssertEqual(labels.count, 1)
        let guidance = try XCTUnwrap(labels.first)
        XCTAssertEqual(guidance.text, "Close and reopen this app before another protected action.")
        XCTAssertEqual(guidance.textColor?.resolvedColor(with: window.traitCollection),
          IOSRecoveryStyle.heading.resolvedColor(with: window.traitCollection))
        XCTAssertTrue(guidance.isAccessibilityElement)
        XCTAssertFalse(cover.accessibilityElementsHidden)
        XCTAssertTrue(cover.accessibilityViewIsModal)
        XCTAssertTrue(window.viewWithTag(tag) === cover)
        XCTAssertEqual(cover.alpha, 1)
        XCTAssertTrue(cover.isOpaque)
        XCTAssertEqual(staleFade.stoppedWithoutFinishing, true)

        rig.appearance.removeIfSafe(in: window, tag: tag, foregroundActive: true,
          captureSafe: true, cleanupRequiresCover: true)
        XCTAssertEqual(rig.animators.count, 1)
        XCTAssertTrue(window.viewWithTag(tag) === cover)
      }
    }
  }

  func testClearingWalletLockGuidanceRestoresTheCoveredDecorationAndAccessibility() throws {
    try onMain {
      let rig = Rig()
      let window = window()
      rig.appearance.install(in: window, tag: tag)
      let cover = try XCTUnwrap(window.viewWithTag(tag))
      let decoration = UIImageView()
      cover.addSubview(decoration)
      rig.appearance.setWalletLockFailureGuidance(true, in: window, tag: tag)
      XCTAssertTrue(decoration.isHidden)

      rig.appearance.setWalletLockFailureGuidance(false, in: window, tag: tag)

      XCTAssertTrue(cover.subviews.compactMap { $0 as? UILabel }.isEmpty)
      XCTAssertFalse(decoration.isHidden)
      XCTAssertTrue(cover.accessibilityElementsHidden)
      XCTAssertFalse(cover.accessibilityViewIsModal)
      XCTAssertEqual(cover.alpha, 1)
      XCTAssertTrue(window.viewWithTag(tag) === cover)
    }
  }

  func testReduceMotionRemovesImmediatelyOnlyAfterSameSafeGate() throws {
    try onMain {
      let rig = Rig()
      let window = window()
      rig.reduceMotion = true
      rig.appearance.install(in: window, tag: tag)
      let cover = try XCTUnwrap(window.viewWithTag(tag))

      rig.appearance.removeIfSafe(
        in: window, tag: tag, foregroundActive: true,
        captureSafe: false, cleanupRequiresCover: false)
      XCTAssertTrue(window.viewWithTag(tag) === cover)
      XCTAssertEqual(cover.alpha, 1)
      XCTAssertTrue(rig.animators.isEmpty)

      rig.appearance.removeIfSafe(
        in: window, tag: tag, foregroundActive: true,
        captureSafe: true, cleanupRequiresCover: false)
      XCTAssertNil(window.viewWithTag(tag))
      XCTAssertTrue(rig.animators.isEmpty)
    }
  }
}
