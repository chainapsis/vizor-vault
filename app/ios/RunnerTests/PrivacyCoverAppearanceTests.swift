import UIKit
import XCTest

@testable import Runner

final class PrivacyCoverAppearanceTests: XCTestCase {
  func testActualUIKitRemovalAnswersForHiddenReplacedAndUnsafeWindows() throws {
    for scenario in ["visible", "hidden-before", "hidden-during", "no-scene",
                     "no-cover", "replaced", "detached", "unsafe-before", "unsafe-during"] {
      let replied = expectation(description: "actual UIKit removal settles: \(scenario)")
      var window: UIWindow!, previous: UIWindow?, result: Bool?, replies = 0
      var safe = scenario != "unsafe-before"
      try onMain {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
          .first { $0.activationState == .foregroundActive })
        previous = scene.windows.first { $0.isKeyWindow }
        window = scenario == "no-scene"
          ? UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 812))
          : UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        if scenario != "hidden-before" && scenario != "no-scene" { window.makeKeyAndVisible() }
        if scenario != "no-cover" { IOSScanPreviewHost.installPrivacyCover(in: window) }
        IOSScanPreviewHost.removePrivacyCoverIfSafe(in: window,
          captureSafe: true, cleanupRequiresCover: false, stillSafe: { safe }) { removed in
            result = removed
            replies += 1
            replied.fulfill()
          }
        switch scenario {
        case "hidden-during": window.isHidden = true
        case "replaced": IOSScanPreviewHost.installPrivacyCover(in: window)
        case "detached": window.viewWithTag(self.tag)?.removeFromSuperview()
        case "unsafe-during": safe = false
        default: break
        }
      }
      wait(for: [replied], timeout: 3)
      onMain {
        XCTAssertEqual(replies, 1, scenario)
        let cover = window.viewWithTag(self.tag)
        if ["visible", "hidden-before", "hidden-during", "no-cover"].contains(scenario) {
          XCTAssertEqual(result, true, scenario)
          XCTAssertNil(cover, scenario)
        } else {
          XCTAssertEqual(result, false, scenario)
          if scenario != "detached" {
            XCTAssertNotNil(cover, scenario)
            XCTAssertEqual(cover?.alpha, 1, scenario)
          }
        }
        window.isHidden = true
        window.rootViewController = nil
        previous?.makeKey()
      }
    }
  }

  func testRemovalAcknowledgesOnlyDetachmentAndCancelledFadeStaysCovered() throws {
    try onMain {
      let rig = Rig(), window = window()
      rig.appearance.install(in: window, tag: tag)
      var removed: Bool?
      rig.appearance.removeIfSafe(in: window, tag: tag, foregroundActive: true,
        captureSafe: true, cleanupRequiresCover: false) { removed = $0 }
      XCTAssertNil(removed)
      XCTAssertNotNil(window.viewWithTag(tag))
      try XCTUnwrap(rig.animators.last).complete()
      XCTAssertEqual(removed, true)
      XCTAssertNil(window.viewWithTag(tag))

      rig.appearance.install(in: window, tag: tag)
      removed = nil
      rig.appearance.removeIfSafe(in: window, tag: tag, foregroundActive: true,
        captureSafe: true, cleanupRequiresCover: false) { removed = $0 }
      let stale = try XCTUnwrap(rig.animators.last)
      rig.appearance.install(in: window, tag: tag)
      XCTAssertEqual(removed, false)
      stale.complete()
      XCTAssertEqual(window.viewWithTag(tag)?.alpha, 1)
      XCTAssertNotNil(window.viewWithTag(tag))
    }
  }

  func testFreshUnsafeStateAtFadeCompletionRestoresOpaqueCover() throws {
    try onMain {
      let rig = Rig(), window = window()
      rig.appearance.install(in: window, tag: tag)
      var safe = true, removed: Bool?
      rig.appearance.removeIfSafe(in: window, tag: tag, foregroundActive: true,
        captureSafe: true, cleanupRequiresCover: false, stillSafe: { safe },
        completion: { removed = $0 })
      safe = false
      try XCTUnwrap(rig.animators.last).complete()
      XCTAssertEqual(removed, false)
      XCTAssertEqual(window.viewWithTag(tag)?.alpha, 1)
    }
  }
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

  func testCoverKeepsTheCenteredAppTileWithoutChangingProtection() throws {
    try onMain {
      let rig = Rig(), window = window()
      rig.appearance.install(in: window, tag: tag)
      window.layoutIfNeeded()
      let cover = try XCTUnwrap(window.viewWithTag(tag))
      cover.layoutIfNeeded()
      let mark = try XCTUnwrap(cover.subviews.first as? UIImageView)
      XCTAssertNotNil(mark.image?.cgImage)
      XCTAssertEqual(cover.subviews.count, 1)
      XCTAssertEqual(mark.frame.size, CGSize(width: 88, height: 88))
      XCTAssertEqual(mark.frame.midX, cover.bounds.midX, accuracy: 0.5)
      XCTAssertEqual(mark.frame.midY, cover.bounds.midY, accuracy: 0.5)
      XCTAssertEqual(mark.layer.cornerRadius, 20)
      XCTAssertFalse(mark.isAccessibilityElement)
      XCTAssertTrue(cover.isOpaque)
      XCTAssertEqual(cover.alpha, 1)
      rig.appearance.removeIfSafe(in: window, tag: tag, foregroundActive: false,
        captureSafe: true, cleanupRequiresCover: false)
      XCTAssertTrue(window.viewWithTag(tag) === cover)
      rig.appearance.removeIfSafe(in: window, tag: tag, foregroundActive: true,
        captureSafe: false, cleanupRequiresCover: false)
      XCTAssertTrue(window.viewWithTag(tag) === cover)
    }
  }

  func testOpaqueSuccessorRetiresTheAdjacentCoverAndCancelsItsExactFadeGeneration() throws {
    try onMain {
      for fading in [false, true] {
        let rig = Rig(), window = window()
        let successor = UIView(frame: window.bounds)
        successor.isOpaque = true; successor.backgroundColor = IOSRecoveryStyle.ground
        window.addSubview(successor)
        rig.appearance.install(in: window, tag: tag)
        let original = try XCTUnwrap(window.viewWithTag(tag))
        if fading {
          rig.appearance.removeIfSafe(in: window, tag: tag, foregroundActive: true,
            captureSafe: true, cleanupRequiresCover: false)
        }
        let stale = rig.animators.first
        XCTAssertTrue(rig.appearance.retireUnderOpaqueSuccessor(in: window, tag: tag,
          successor: successor, foregroundActive: true, captureSafe: true, cleanupRequiresCover: false))
        XCTAssertNil(original.superview)
        XCTAssertTrue(window.subviews.last === successor)
        if fading { XCTAssertEqual(stale?.stoppedWithoutFinishing, true) }
        rig.appearance.install(in: window, tag: tag)
        let replacement = try XCTUnwrap(window.viewWithTag(tag))
        stale?.complete()
        XCTAssertTrue(window.viewWithTag(tag) === replacement,
          "A late fade completion cannot remove a newly installed background cover")
        XCTAssertEqual(replacement.alpha, 1)
        XCTAssertTrue(replacement.isOpaque)
      }
    }
  }

  func testOpaqueSuccessorRefusesUnsafeIncompleteAndUnknownOverlayProofs() throws {
    try onMain {
      for invalid in 0..<9 {
        let rig = Rig(), window = window()
        let successor = UIView(frame: window.bounds)
        successor.isOpaque = true; successor.backgroundColor = IOSRecoveryStyle.ground
        window.addSubview(successor)
        rig.appearance.install(in: window, tag: tag)
        let cover = try XCTUnwrap(window.viewWithTag(tag))
        switch invalid {
        case 3: successor.isHidden = true
        case 4: successor.isOpaque = false
        case 5: successor.alpha = 0.5
        case 6: successor.frame.size.height /= 2
        case 7: window.addSubview(UIView(frame: .zero))
        case 8: window.insertSubview(UIView(frame: .zero), aboveSubview: successor)
        default: break
        }
        XCTAssertFalse(rig.appearance.retireUnderOpaqueSuccessor(in: window, tag: tag,
          successor: successor, foregroundActive: invalid != 0, captureSafe: invalid != 1,
          cleanupRequiresCover: invalid == 2))
        XCTAssertTrue(window.viewWithTag(tag) === cover)
        XCTAssertTrue(cover.superview === window)
        XCTAssertEqual(cover.alpha, 1)
        XCTAssertTrue(rig.animators.isEmpty)
      }
    }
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
