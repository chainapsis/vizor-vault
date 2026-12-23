import CoreFoundation
import UIKit

struct IOSScanPresentationCommand {
  let id: String
  let handle: String
  let selection: String

  static func parse(_ arguments: Any?) -> IOSScanPresentationCommand? {
    guard let map = arguments as? [String: Any],
          Set(map.keys) == ["version", "id", "handle", "selection"],
          let version = map["version"] as? NSNumber,
          CFGetTypeID(version) != CFBooleanGetTypeID(),
          !CFNumberIsFloatType(version), version.int64Value == 1,
          let id = IOSUnifiedScanCommand.identity(map["id"]),
          let handle = IOSUnifiedScanCommand.identity(map["handle"]),
          let selection = map["selection"] as? String,
          selection == "request" || selection == "address" else { return nil }
    return IOSScanPresentationCommand(id: id, handle: handle, selection: selection)
  }
}

protocol IOSPrivacyCoverAnimating: AnyObject {
  func addCompletion(_ completion: @escaping (UIViewAnimatingPosition) -> Void)
  func startAnimation()
  func stopAnimation(_ withoutFinishing: Bool)
}

extension UIViewPropertyAnimator: IOSPrivacyCoverAnimating {}

/// Owns only the appearance transition for the already-authorized privacy cover.
final class IOSPrivacyCoverAppearance {
  static let removalDuration: TimeInterval = 0.14

  typealias AnimatorFactory = (TimeInterval, @escaping () -> Void) -> IOSPrivacyCoverAnimating

  private struct Removal {
    let generation: UInt64
    let cover: UIView
    let animator: IOSPrivacyCoverAnimating
    let completion: (Bool) -> Void
  }

  private let reduceMotionEnabled: () -> Bool
  private let makeAnimator: AnimatorFactory
  private var nextGeneration: UInt64 = 0
  private var removals: [ObjectIdentifier: Removal] = [:]

  init(
    reduceMotionEnabled: @escaping () -> Bool = { UIAccessibility.isReduceMotionEnabled },
    makeAnimator: @escaping AnimatorFactory = { duration, animations in
      UIViewPropertyAnimator(duration: duration, curve: .linear, animations: animations)
    }
  ) {
    self.reduceMotionEnabled = reduceMotionEnabled
    self.makeAnimator = makeAnimator
  }

  func install(in window: UIWindow, tag: Int) {
    precondition(Thread.isMainThread)
    cancelRemoval(in: window)
    let cover: UIView
    if let existing = window.viewWithTag(tag), existing.superview === window {
      cover = existing
    } else {
      cover = Self.makeGround(frame: window.bounds)
      cover.tag = tag
      window.addSubview(cover)
      // Conceal synchronously before loading the public decoration.
      restoreOpaque(cover, in: window)
      Self.installMark(in: cover)
    }
    restoreOpaque(cover, in: window)
  }

  private static func makeGround(frame: CGRect) -> UIView {
    let cover = UIView(frame: frame)
    cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    cover.isUserInteractionEnabled = true
    cover.accessibilityElementsHidden = true
    cover.backgroundColor = IOSRecoveryStyle.ground
    cover.isOpaque = true
    return cover
  }

  private static func installMark(in cover: UIView) {
    let stack = UIStackView()
    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = 24
    stack.translatesAutoresizingMaskIntoConstraints = false
    cover.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(equalTo: cover.centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: cover.centerYAnchor),
      stack.heightAnchor.constraint(lessThanOrEqualTo: cover.safeAreaLayoutGuide.heightAnchor),
      stack.widthAnchor.constraint(equalTo: cover.safeAreaLayoutGuide.widthAnchor, constant: -48),
    ])
    // This bundled public mark contains no captured or private content.
    if let frameworks = Bundle.main.privateFrameworksURL,
         let mark = UIImage(contentsOfFile: frameworks.appendingPathComponent(
          "App.framework/flutter_assets/assets/marks/vault-lock.webp").path) {
        let markView = UIImageView(image: mark)
        markView.contentMode = .scaleAspectFit
        markView.layer.cornerRadius = 20; markView.clipsToBounds = true
        markView.translatesAutoresizingMaskIntoConstraints = false
        markView.isAccessibilityElement = false
        stack.addArrangedSubview(markView)
        NSLayoutConstraint.activate([
          markView.widthAnchor.constraint(equalToConstant: 88),
          markView.heightAnchor.constraint(equalToConstant: 88),
        ])
    }
  }

  func removeIfSafe(
    in window: UIWindow,
    tag: Int,
    foregroundActive: Bool,
    captureSafe: Bool,
    cleanupRequiresCover: Bool,
    stillSafe: @escaping () -> Bool = { true },
    completion: @escaping (Bool) -> Void = { _ in }
  ) {
    precondition(Thread.isMainThread)
    guard foregroundActive, captureSafe, !cleanupRequiresCover, stillSafe() else {
      cancelRemoval(in: window)
      if let cover = window.viewWithTag(tag), cover.superview === window {
        restoreOpaque(cover, in: window)
      }
      completion(false); return
    }
    guard let cover = window.viewWithTag(tag), cover.superview === window else {
      cancelRemoval(in: window)
      completion(true); return
    }
    if reduceMotionEnabled() {
      cancelRemoval(in: window)
      if cover.superview === window, window.viewWithTag(tag) === cover {
        cover.removeFromSuperview()
      }
      completion(window.viewWithTag(tag) == nil); return
    }

    let key = ObjectIdentifier(window)
    if let removal = removals[key], removal.cover === cover {
      completion(false); return
    }
    cancelRemoval(in: window)
    guard nextGeneration < UInt64.max else {
      restoreOpaque(cover, in: window)
      completion(false); return
    }
    nextGeneration += 1
    let generation = nextGeneration
    let animator = makeAnimator(Self.removalDuration) { cover.alpha = 0 }
    removals[key] = Removal(generation: generation, cover: cover, animator: animator,
      completion: completion)
    animator.addCompletion { [weak self, weak window, weak cover, weak animator] position in
      guard let self, let animator else { return }
      guard let current = self.removals[key], current.generation == generation,
            current.animator === animator else { return }
      self.removals.removeValue(forKey: key)
      guard let window, let cover, current.cover === cover else {
        current.completion(false); return
      }
      guard position == .end, stillSafe(), cover.superview === window,
            window.viewWithTag(tag) === cover else {
        if cover.superview === window {
          self.restoreOpaque(cover, in: window)
        }
        current.completion(false); return
      }
      cover.removeFromSuperview()
      current.completion(true)
    }
    animator.startAnimation()
  }

  private func cancelRemoval(in window: UIWindow) {
    guard let removal = removals.removeValue(forKey: ObjectIdentifier(window)) else { return }
    removal.animator.stopAnimation(true)
    removal.cover.layer.removeAllAnimations()
    removal.completion(false)
  }

  private func restoreOpaque(_ cover: UIView, in window: UIWindow) {
    UIView.performWithoutAnimation {
      cover.layer.removeAllAnimations()
      cover.backgroundColor = IOSRecoveryStyle.ground
      cover.alpha = 1
      cover.isOpaque = true
      window.bringSubviewToFront(cover)
    }
  }
}

/// App-window layers sit outside Flutter's managed platform-view subviews.
final class IOSScanPreviewHost: UIView {
  static let privacyCoverTag = 0x5345414C
  private static let privacyCoverAppearance = IOSPrivacyCoverAppearance()

  static let privacyCoverInstalled = Notification.Name("vault.privacy-cover-installed")
  static func installPrivacyCover(in window: UIWindow) {
    privacyCoverAppearance.install(in: window, tag: privacyCoverTag)
    NotificationCenter.default.post(name: privacyCoverInstalled, object: window)
  }

  // Decoration never owns installation, opacity or release of the cover.
  static func setCaptureNotice(in window: UIWindow, detected: Bool) {
    guard let cover = window.viewWithTag(privacyCoverTag), cover.superview === window,
          let stack = cover.subviews.first as? UIStackView else { return }
    let notice = stack.arrangedSubviews.compactMap { $0 as? UILabel }.first
    cover.accessibilityElementsHidden = !detected
    cover.accessibilityViewIsModal = detected
    guard detected else {
      notice?.removeFromSuperview()
      return
    }
    guard notice == nil else { return }
    let label = UILabel()
    label.text = "Screen recording or mirroring detected. Stop recording or mirroring to continue."
    label.textColor = IOSRecoveryStyle.body
    label.font = .preferredFont(forTextStyle: .body)
    label.adjustsFontForContentSizeCategory = true
    label.adjustsFontSizeToFitWidth = true
    label.minimumScaleFactor = 0.5
    label.textAlignment = .center
    label.numberOfLines = 0
    label.isAccessibilityElement = true
    stack.addArrangedSubview(label)
    label.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    UIAccessibility.post(notification: .screenChanged, argument: label)
  }

  static func removePrivacyCoverIfSafe(in window: UIWindow, captureSafe: Bool,
                                       cleanupRequiresCover: Bool,
                                       stillSafe: @escaping () -> Bool = { true },
                                       completion: @escaping (Bool) -> Void = { _ in }) {
    privacyCoverAppearance.removeIfSafe(in: window, tag: privacyCoverTag,
      foregroundActive: window.windowScene?.activationState == .foregroundActive,
      captureSafe: captureSafe, cleanupRequiresCover: cleanupRequiresCover,
      stillSafe: stillSafe, completion: completion)
  }

}
