import Foundation
import XCTest
@testable import Runner
#if canImport(UIKit)
import UIKit
#endif

final class WalletEntryPresentationTests: XCTestCase {
  private let epoch = Int64(17)

  private func onMain(_ body: () -> Void) {
    if Thread.isMainThread { body() }
    else { DispatchQueue.main.sync(execute: body) }
  }

  private func reply(epoch: Int64 = 17, surface: Any) -> [String: Any] {
    ["version": 1, "epoch": epoch, "surface": surface]
  }

  private func lease(current: @escaping (IOSWalletEntryPresentationLease.Surface) -> Bool = { _ in true },
                     released: @escaping () -> Void) -> IOSWalletEntryPresentationLease {
    IOSWalletEntryPresentationLease(epoch: epoch, isCurrent: current, release: released)
  }

  func testEventAndReplySchemaAreExactPositiveInt64Maps() {
    onMain {
      let value = lease(released: { XCTFail("Event inspection must not release") })
      XCTAssertEqual(Set(value.event.keys), ["version", "epoch"])
      XCTAssertEqual(value.event["version"] as? Int, 1)
      XCTAssertEqual(value.event["epoch"] as? Int64, epoch)

      for invalid: Any in [
        NSNull(),
        ["version": true, "epoch": epoch, "surface": "home"],
        ["version": 1.0, "epoch": epoch, "surface": "home"],
        ["version": 1, "epoch": true, "surface": "home"],
        ["version": 1, "epoch": 17.0, "surface": "home"],
        ["version": 1, "epoch": NSNumber(value: UInt64.max), "surface": "home"],
        ["version": 1, "epoch": Int64(0), "surface": "home"],
        ["version": 1, "epoch": Int64(-1), "surface": "home"],
        ["version": 1, "epoch": epoch + 1, "surface": "home"],
        ["version": 1, "epoch": epoch, "surface": "loading"],
        ["version": 1, "epoch": epoch, "surface": true],
        ["version": 1, "epoch": epoch, "surface": "home", "extra": 1],
      ] {
        var releases = 0
        let invalidLease = lease(released: { releases += 1 })
        XCTAssertFalse(invalidLease.receive(invalid))
        invalidLease.markNativeSettled(opened: true, cleanupSafe: true)
        invalidLease.markSecretChildDetached()
        XCTAssertFalse(invalidLease.receive(reply(surface: "home")))
        XCTAssertEqual(releases, 0)
      }
      let nullLease = lease(released: { XCTFail("Null is a NACK") })
      XCTAssertTrue(nullLease.receive(reply(surface: NSNull())))
      XCTAssertTrue(nullLease.receive(reply(surface: NSNull())))

      let failedChannel = lease(released: { XCTFail("Channel failure must not release") })
      XCTAssertFalse(failedChannel.receive(nil))
      failedChannel.markNativeSettled(opened: true, cleanupSafe: true)
      failedChannel.markSecretChildDetached()
      XCTAssertFalse(failedChannel.receive(reply(surface: "home")))
    }
  }

  func testEveryCompletionOrderReleasesOnlyAfterAllThreeProofs() {
    onMain {
      enum Step: CaseIterable { case reply, native, child }
      let orders: [[Step]] = [
        [.reply, .native, .child], [.reply, .child, .native],
        [.native, .reply, .child], [.native, .child, .reply],
        [.child, .reply, .native], [.child, .native, .reply],
      ]
      for order in orders {
        var releases = 0
        let value = lease(released: { releases += 1 })
        for (index, step) in order.enumerated() {
          switch step {
          case .reply: XCTAssertTrue(value.receive(reply(surface: "home")))
          case .native: value.markNativeSettled(opened: true, cleanupSafe: true)
          case .child: value.markSecretChildDetached()
          }
          XCTAssertEqual(releases, index == 2 ? 1 : 0, "Unexpected release for order \(order)")
        }
      }
    }
  }

  func testNativeFailureRejectsHomeAndContradictoryReplyCannotUpgradeIt() {
    onMain {
      var releases = 0
      let value = lease(released: { releases += 1 })
      XCTAssertTrue(value.receive(reply(surface: "home")))
      value.markSecretChildDetached()
      value.markNativeSettled(opened: false, cleanupSafe: true)
      XCTAssertEqual(releases, 0)
      XCTAssertFalse(value.receive(reply(surface: "entryFailure")))
      value.markNativeSettled(opened: true, cleanupSafe: true)
      XCTAssertEqual(releases, 0)
    }
  }

  func testEntryFailureMayReleaseAfterAnOpenedAttempt() {
    onMain {
      var surfaces: [IOSWalletEntryPresentationLease.Surface] = []
      var releases = 0
      let value = lease(current: { surfaces.append($0); return true }, released: { releases += 1 })
      value.markNativeSettled(opened: true, cleanupSafe: true)
      value.markSecretChildDetached()
      XCTAssertTrue(value.receive(reply(surface: "entryFailure")))
      XCTAssertEqual(surfaces, [.entryFailure])
      XCTAssertEqual(releases, 1)
    }
  }

  func testLostNullAndStaleIdentityNeverRelease() {
    onMain {
      var lostReleases = 0
      let lost = lease(released: { lostReleases += 1 })
      lost.markNativeSettled(opened: true, cleanupSafe: true)
      lost.markSecretChildDetached()
      XCTAssertEqual(lostReleases, 0)

      var nullReleases = 0
      let null = lease(released: { nullReleases += 1 })
      XCTAssertTrue(null.receive(reply(surface: NSNull())))
      null.markNativeSettled(opened: true, cleanupSafe: true)
      null.markSecretChildDetached()
      XCTAssertFalse(null.receive(reply(surface: "home")))
      XCTAssertEqual(nullReleases, 0)

      var identityChecks = 0
      var staleReleases = 0
      let stale = lease(current: { _ in identityChecks += 1; return false },
                        released: { staleReleases += 1 })
      XCTAssertTrue(stale.receive(reply(surface: "home")))
      stale.markNativeSettled(opened: true, cleanupSafe: true)
      stale.markSecretChildDetached()
      XCTAssertEqual(identityChecks, 1)
      XCTAssertEqual(staleReleases, 0)
      XCTAssertFalse(stale.receive(reply(surface: "home")))
    }
  }

  func testDuplicateReplyAndCompletionSignalsReleaseOnce() {
    onMain {
      var releases = 0
      let value = lease(released: { releases += 1 })
      XCTAssertTrue(value.receive(reply(surface: "entryFailure")))
      XCTAssertTrue(value.receive(reply(surface: "entryFailure")))
      value.markSecretChildDetached()
      value.markSecretChildDetached()
      value.markNativeSettled(opened: false, cleanupSafe: true)
      value.markNativeSettled(opened: false, cleanupSafe: true)
      XCTAssertEqual(releases, 1)
      XCTAssertTrue(value.receive(reply(surface: "entryFailure")))
      XCTAssertEqual(releases, 1)
    }
  }

  func testOpaqueRetirementAndReplacementLeaseAreIndependent() {
    onMain {
      var released: [String] = []
      let old = lease(released: { released.append("old") })
      let replacement = IOSWalletEntryPresentationLease(
        epoch: epoch + 1, isCurrent: { $0 == .home }, release: { released.append("new") })

      replacement.markSecretChildDetached()
      replacement.markNativeSettled(opened: true, cleanupSafe: true)
      XCTAssertTrue(replacement.receive(reply(epoch: epoch + 1, surface: "home")))
      XCTAssertEqual(released, ["new"])

      old.retireUnderOpaqueSuccessor()
      old.retireUnderOpaqueSuccessor()
      old.markSecretChildDetached()
      old.markNativeSettled(opened: true, cleanupSafe: true)
      XCTAssertFalse(old.receive(reply(surface: "home")))
      XCTAssertEqual(released, ["new", "old"])
    }
  }

  func testCleanupUncertaintyKeepsCoverUntilExplicitOpaqueRetirement() {
    onMain {
      var releases = 0
      let value = lease(released: { releases += 1 })
      XCTAssertTrue(value.receive(reply(surface: "entryFailure")))
      value.markSecretChildDetached()
      value.markNativeSettled(opened: false, cleanupSafe: false)
      XCTAssertEqual(releases, 0)
      value.markNativeSettled(opened: false, cleanupSafe: true)
      XCTAssertEqual(releases, 0)
      value.retireUnderOpaqueSuccessor()
      XCTAssertEqual(releases, 1)
    }
  }
}

#if canImport(UIKit)
extension WalletEntryPresentationTests {
  func testPINWaitingSurfaceRelayoutsForRotationAndCompactWindow() {
    checkWaitingSurfaceRelayout(method: .pin)
  }

  func testPasswordWaitingSurfaceRelayoutsForRotationAndCompactWindow() {
    checkWaitingSurfaceRelayout(method: .password)
  }

  private func checkWaitingSurfaceRelayout(method: IOSWalletCredentialMethod) {
    var window: UIWindow?, previous: UIWindow?, child: IOSWalletPINViewController?, waiting: UIView?
    let shown = expectation(description: "credential presents before public handoff")
    let detached = expectation(description: "private controller detaches before waiting resize")
    onMain {
      guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
        .first(where: { $0.activationState == .foregroundActive }) else {
        XCTFail("An active scene is required"); shown.fulfill(); detached.fulfill(); return
      }
      previous = scene.windows.first { $0.isKeyWindow }
      let presenter = UIViewController()
      let ownedWindow = UIWindow(windowScene: scene)
      ownedWindow.rootViewController = presenter
      ownedWindow.makeKeyAndVisible()
      window = ownedWindow
      let controller = IOSWalletPINViewController(
        purpose: .unlock, credentialMethod: method, allowsMethodSelection: true,
        completion: { result in
          if case .failure(.cancelled) = result {} else { XCTFail("Original cancellation changed") }
        })
      child = controller
      controller.configureEntryPresentationHandoff { child in
        guard let surface = child.makeEntryWaitingSurface() else { return false }
        waiting = surface
        ownedWindow.addSubview(surface)
        child.dismissUnderEntryWaitingSurface()
        return true
      }
      controller.afterCredentialDismissal { detached.fulfill() }
      presenter.present(controller, animated: false) { shown.fulfill() }
    }
    wait(for: [shown], timeout: 2)
    onMain { child?.interrupt() }
    wait(for: [detached], timeout: 2)
    onMain {
      guard let surface = waiting else { XCTFail("Missing public surface"); return }
      let nodes = NativeRecoveryTestUI.descendants(surface)
      let scroll = nodes.compactMap { $0 as? UIScrollView }.first!
      let title = nodes.first { $0.accessibilityIdentifier == "native.wallet.entry.waiting.title" }!
      let mark = nodes.first { $0.accessibilityIdentifier == "native.wallet.entry.waiting.mark" }!
      let detailText = method == .password ? "Passwords are case-sensitive." : IOSWalletPINPurpose.unlock.detail
      let detail = nodes.compactMap { $0 as? UILabel }.first { $0.text == detailText }!
      XCTAssertFalse(nodes.contains { $0 is UITextField || $0 is UIButton })
      let identifiers = Set(nodes.compactMap(\.accessibilityIdentifier))
      let chrome: [UIView]
      if method == .pin {
        XCTAssertTrue(identifiers.isSuperset(of: [
          "native.wallet.entry.waiting.dots", "native.wallet.entry.waiting.keypad",
          "native.wallet.entry.waiting.switch_method",
        ]))
        XCTAssertFalse(nodes.contains { $0 is UIActivityIndicatorView })
        chrome = ["native.wallet.entry.waiting.dots", "native.wallet.entry.waiting.keypad",
          "native.wallet.entry.waiting.switch_method"].map { id in
            nodes.first { $0.accessibilityIdentifier == id }!
          }
      } else {
        XCTAssertTrue(identifiers.isSuperset(of: [
          "native.wallet.entry.waiting.password", "native.wallet.entry.waiting.unlock",
          "native.wallet.entry.waiting.switch_method",
        ]))
        let unlock = nodes.first {
          $0.accessibilityIdentifier == "native.wallet.entry.waiting.unlock"
        }!
        let busy = NativeRecoveryTestUI.descendants(unlock).compactMap { $0 as? UIActivityIndicatorView }
        XCTAssertEqual(busy.count, 1)
        XCTAssertTrue(busy[0].isAnimating)
        chrome = ["native.wallet.entry.waiting.password", "native.wallet.entry.waiting.unlock",
          "native.wallet.entry.waiting.switch_method"].map { id in
            nodes.first { $0.accessibilityIdentifier == id }!
          }
      }
      surface.layoutIfNeeded()
      let original = surface.bounds.size
      let publicNodes = [mark, title, detail] + chrome
      let originalFrames = publicNodes.map { $0.convert($0.bounds, to: surface) }
      // Pure UIKit geometry under an actual scene; these sizes do not claim
      // an iPad hardware run or a changed credential interaction contract.
      for size in [CGSize(width: 1024, height: 768), CGSize(width: 568, height: 320),
                   CGSize(width: 320, height: 480), original] {
        surface.frame = CGRect(origin: .zero, size: size)
        surface.setNeedsLayout()
        surface.layoutIfNeeded()
        let safe = surface.bounds.inset(by: surface.safeAreaInsets)
        for publicNode in publicNodes {
          let rect = publicNode.convert(publicNode.bounds, to: surface)
          XCTAssertTrue(rect.width > 0 && rect.height > 0 && !rect.isNull && !rect.isInfinite,
            "\(publicNode.accessibilityIdentifier ?? String(describing: type(of: publicNode))) frame=\(rect) window=\(size)")
          XCTAssertGreaterThanOrEqual(rect.minX, safe.minX - 0.5)
          XCTAssertLessThanOrEqual(rect.maxX, safe.maxX + 0.5)
          let contentRect = publicNode.convert(publicNode.bounds, to: scroll)
          XCTAssertGreaterThanOrEqual(contentRect.minY, -0.5)
          XCTAssertLessThanOrEqual(contentRect.maxY, scroll.contentSize.height + 0.5,
            "Compact waiting content may overflow only inside its public scroll content")
        }
        let ordered = [title, detail] + chrome
        for pair in zip(ordered, ordered.dropFirst()) {
          XCTAssertLessThanOrEqual(pair.0.convert(pair.0.bounds, to: scroll).maxY,
            pair.1.convert(pair.1.bounds, to: scroll).minY + 0.5)
        }
        if size.height == 320 {
          XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height,
            "A physically short window must retain every public control through scrolling")
          XCTAssertTrue(scroll.isScrollEnabled)
        }
      }
      for (publicNode, originalFrame) in zip(publicNodes, originalFrames) {
        let restored = publicNode.convert(publicNode.bounds, to: surface)
        XCTAssertEqual(restored.minX, originalFrame.minX, accuracy: 0.5)
        XCTAssertEqual(restored.minY, originalFrame.minY, accuracy: 0.5)
        XCTAssertEqual(restored.width, originalFrame.width, accuracy: 0.5)
        XCTAssertEqual(restored.height, originalFrame.height, accuracy: 0.5)
      }
    }
    onMain { window?.isHidden = true; window?.rootViewController = nil; previous?.makeKey() }
  }

  func testTerminalDuringRetryDelayRetainsOnlyFixedPublicUnlockCopy() {
    var window: UIWindow?, previous: UIWindow?, child: IOSWalletPINViewController?
    let shown = expectation(description: "delayed credential is presented")
    let detached = expectation(description: "exact credential detaches below public waiting")
    onMain {
      guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
        .first(where: { $0.activationState == .foregroundActive }) else {
        XCTFail("An active scene is required"); shown.fulfill(); detached.fulfill(); return
      }
      previous = scene.windows.first { $0.isKeyWindow }
      let presenter = UIViewController()
      let ownedWindow = UIWindow(windowScene: scene)
      ownedWindow.rootViewController = presenter
      ownedWindow.makeKeyAndVisible()
      window = ownedWindow
      let controller = IOSWalletPINViewController(
        purpose: .unlock, feedback: .delayed(milliseconds: 65_000),
        allowsMethodSelection: true, completion: { result in
          if case .failure(.cancelled) = result {} else { XCTFail("Original cancellation changed") }
        })
      child = controller
      controller.configureEntryPresentationHandoff { child in
        let originalTitle = NativeRecoveryTestUI.descendants(child.view).compactMap { $0 as? UILabel }
          .first { $0.text == IOSWalletPINPurpose.unlock.prompt }!
        originalTitle.layoutIfNeeded()
        let originalFrame = originalTitle.convert(originalTitle.bounds, to: ownedWindow)
        let originalStyle = originalTitle.attributedText!.attributes(at: 0, effectiveRange: nil)
        guard let publicView = child.makeEntryWaitingSurface() else { XCTFail("Missing public surface"); return false }
        ownedWindow.addSubview(publicView)
        publicView.layoutIfNeeded()
        let labels = NativeRecoveryTestUI.descendants(publicView).compactMap { $0 as? UILabel }
        let title = labels.first { $0.text == IOSWalletPINPurpose.unlock.prompt }!
        XCTAssertEqual(title.frame, originalFrame)
        let style = title.attributedText!.attributes(at: 0, effectiveRange: nil)
        XCTAssertEqual(style[.paragraphStyle] as? NSParagraphStyle, originalStyle[.paragraphStyle] as? NSParagraphStyle)
        XCTAssertEqual(style[.kern] as? NSNumber, originalStyle[.kern] as? NSNumber)
        XCTAssertEqual(style[.font] as? UIFont, originalStyle[.font] as? UIFont)
        XCTAssertFalse(labels.contains { $0.text?.contains(":") == true })
        XCTAssertFalse(NativeRecoveryTestUI.descendants(publicView).contains { $0 is UITextField || $0 is UIButton })
        XCTAssertTrue(publicView.layer.animationKeys()?.isEmpty ?? true)
        child.dismissUnderEntryWaitingSurface()
        return true
      }
      controller.afterCredentialDismissal { detached.fulfill() }
      presenter.present(controller, animated: false) { shown.fulfill() }
    }
    wait(for: [shown], timeout: 2)
    onMain {
      if let child {
        XCTAssertTrue(NativeRecoveryTestUI.descendants(child.view).compactMap { $0 as? UILabel }
          .contains { $0.text?.contains(":") == true })
        child.interrupt()
      }
    }
    wait(for: [detached], timeout: 2)
    onMain { window?.isHidden = true; window?.rootViewController = nil; previous?.makeKey() }
  }
}
#endif
