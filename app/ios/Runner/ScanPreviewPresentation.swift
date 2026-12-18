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
    // This bundled public mark contains no captured or private content.
    if let frameworks = Bundle.main.privateFrameworksURL,
         let mark = UIImage(contentsOfFile: frameworks.appendingPathComponent(
          "App.framework/flutter_assets/assets/marks/vault-lock.webp").path) {
        let markView = UIImageView(image: mark)
        markView.contentMode = .scaleAspectFit
        markView.layer.cornerRadius = 20; markView.clipsToBounds = true
        markView.translatesAutoresizingMaskIntoConstraints = false
        markView.isAccessibilityElement = false
        cover.addSubview(markView)
        NSLayoutConstraint.activate([
          markView.centerXAnchor.constraint(equalTo: cover.centerXAnchor),
          markView.centerYAnchor.constraint(equalTo: cover.centerYAnchor),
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

/// Camera drain waiters for one scan; it never grants input or key access.
final class IOSScanPreviewPresentation {
  private final class CameraWork {
    let id: String
    var admission: IOSCameraAdmission
    var waiters: [() -> Void] = []
    var closing = false
    var retainAfterDrain = false
    var drained = false
    var selectedHandle: String?
    var selection: String?
    init(id: String, admission: IOSCameraAdmission) { self.id = id; self.admission = admission }
  }
  private var cameraWork: CameraWork?

  func registerCameraWork(id: String, admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard cameraWork == nil else { return false }
    cameraWork = CameraWork(id: id, admission: admission)
    return true
  }

  func cameraClosing(_ admission: IOSCameraAdmission) {
    precondition(Thread.isMainThread)
    guard let work = cameraWork, work.admission == admission else { return }
    work.closing = true
  }

  func retainCameraWorkForSelection(_ admission: IOSCameraAdmission) -> Bool {
    precondition(Thread.isMainThread)
    guard let work = cameraWork, work.admission == admission,
          admission.purpose == .unified, !work.drained else { return false }
    work.retainAfterDrain = true
    return true
  }

  func transferCameraWork(
    _ source: IOSCameraAdmission,
    to selected: IOSCameraAdmission
  ) -> Bool {
    precondition(Thread.isMainThread)
    guard let work = cameraWork,
          work.admission == source,
          source.purpose == .unified,
          selected.purpose == .requestReview,
          selected.token == source.token,
          selected.viewId == source.viewId,
          selected.generation == source.generation,
          selected.handle != source.handle,
          work.selectedHandle == nil else { return false }
    work.admission = selected
    work.selectedHandle = selected.handle
    work.selection = "request"
    return true
  }

  func canTransferCameraWork(
    _ source: IOSCameraAdmission,
    to selected: IOSCameraAdmission
  ) -> Bool {
    precondition(Thread.isMainThread)
    guard let work = cameraWork else { return false }
    return work.admission == source && source.purpose == .unified &&
      selected.purpose == .requestReview && selected.token == source.token &&
      selected.viewId == source.viewId && selected.generation == source.generation &&
      selected.handle != source.handle && work.selectedHandle == nil && !work.closing && !work.drained
  }

  func associateCameraWork(
    id: String,
    sourceHandle: String,
    selectedHandle: String,
    selection: String
  ) -> Bool {
    precondition(Thread.isMainThread)
    guard let work = cameraWork, work.id == id,
          work.admission.purpose == .unified,
          work.admission.handle == sourceHandle,
          work.retainAfterDrain,
          work.selectedHandle == nil,
          selectedHandle != sourceHandle,
          IOSQrFrameValidator.isValidHandle(selectedHandle),
          selection == "request" || selection == "address" else { return false }
    work.selectedHandle = selectedHandle
    work.selection = selection
    return true
  }

  func cameraDrained(_ admission: IOSCameraAdmission) {
    precondition(Thread.isMainThread)
    guard let work = cameraWork, work.admission == admission else { return }
    work.drained = true
    if !work.retainAfterDrain || !work.waiters.isEmpty {
      cameraWork = nil
      work.waiters.forEach { $0() }
    }
  }

  func clearAndDrain(id: String, handle: String? = nil, completion: @escaping () -> Void) {
    precondition(Thread.isMainThread)
    guard let work = cameraWork, work.id == id,
          handle == nil || work.admission.handle == handle || work.selectedHandle == handle
    else { completion(); return }
    if work.drained {
      cameraWork = nil
      completion()
      return
    }
    work.waiters.append(completion)
  }

  var hasWork: Bool { cameraWork != nil }
  var requiresPrivacyCover: Bool { cameraWork?.closing == true }

  func matches(id: String, handle: String, selection: String) -> Bool {
    guard let work = cameraWork, work.id == id, work.selectedHandle == handle,
          work.selection == selection else { return false }
    return true
  }

  /// Exact native identity remains cleanup authority after the signing stage retires.
  func ownsRequestAssociation(id: String, selectedHandle: String) -> Bool {
    precondition(Thread.isMainThread)
    guard let work = cameraWork else { return false }
    return work.id == id && (
      (work.selectedHandle == selectedHandle && work.selection == "request") ||
      (work.admission.handle == selectedHandle && work.admission.purpose == .requestReview)
    )
  }

  func isAbsent(id: String) -> Bool { cameraWork?.id != id }
}
