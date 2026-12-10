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

  /// The same public appearance can be retained by an exact entry lease without
  /// taking ownership of the scene's separately managed lifecycle cover.
  static func makeCover(frame: CGRect) -> UIView {
    let cover = makeGround(frame: frame)
    installMark(in: cover)
    return cover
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

  /// An exact native opaque successor already covers this same window. Retire
  /// only our directly adjacent cover, including its pending fade generation.
  /// Unknown intervening/top layers and unsafe callers cannot remove anything.
  func retireUnderOpaqueSuccessor(in window: UIWindow, tag: Int, successor: UIView,
    foregroundActive: Bool, captureSafe: Bool, cleanupRequiresCover: Bool) -> Bool {
    precondition(Thread.isMainThread)
    guard foregroundActive, captureSafe, !cleanupRequiresCover,
          successor.superview === window, !successor.isHidden, successor.isOpaque,
          successor.alpha == 1, !window.bounds.isEmpty,
          successor.convert(successor.bounds, to: window).contains(window.bounds) else { return false }
    guard let cover = window.viewWithTag(tag) else { return window.subviews.last === successor }
    guard cover !== successor, cover.superview === window, window.subviews.last === cover,
          let index = window.subviews.firstIndex(where: { $0 === successor }),
          index + 1 < window.subviews.count, window.subviews[index + 1] === cover else { return false }
    cancelRemoval(in: window)
    guard window.viewWithTag(tag) === cover, cover.superview === window else { return false }
    cover.removeFromSuperview()
    return window.subviews.last === successor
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

  static func acquire(in window: UIWindow) -> IOSScanPreviewHost? {
    guard let root = window.rootViewController?.view, root.window === window else { return nil }
    var rootChild = root
    while let parent = rootChild.superview, parent !== window { rootChild = parent }
    guard rootChild.superview === window else { return nil }
    let host = window.subviews.compactMap { $0 as? IOSScanPreviewHost }.first
      ?? IOSScanPreviewHost(frame: window.bounds)
    host.frame = window.bounds
    host.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    host.isUserInteractionEnabled = false
    host.isAccessibilityElement = false; host.accessibilityElementsHidden = true
    host.clipsToBounds = true; host.backgroundColor = .clear; host.isOpaque = false
    if let cover = window.viewWithTag(privacyCoverTag), cover.superview === window {
      window.insertSubview(host, belowSubview: cover)
    } else { window.insertSubview(host, aboveSubview: rootChild) }
    return host
  }

  static let privacyCoverInstalled = Notification.Name("vault.privacy-cover-installed")
  static func installPrivacyCover(in window: UIWindow) {
    privacyCoverAppearance.install(in: window, tag: privacyCoverTag)
    NotificationCenter.default.post(name: privacyCoverInstalled, object: window)
  }

  static func makePrivacyCover(frame: CGRect) -> UIView {
    IOSPrivacyCoverAppearance.makeCover(frame: frame)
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

  static func retirePrivacyCover(in window: UIWindow, under successor: UIView,
                                captureSafe: Bool, cleanupRequiresCover: Bool) -> Bool {
    privacyCoverAppearance.retireUnderOpaqueSuccessor(in: window, tag: privacyCoverTag,
      successor: successor, foregroundActive: window.windowScene?.activationState == .foregroundActive,
      captureSafe: captureSafe, cleanupRequiresCover: cleanupRequiresCover)
  }
}

/// Native presentation state for one scan; it never grants input or key access.
final class IOSScanPreviewPresentation {
  static let maximumSide = 1024
  static let maximumPixels = 1024 * 1024
  static let maximumImageBytes = maximumPixels * 4
  static let startupBudget: TimeInterval = 10

  struct Source: Equatable {
    let id: String
    let admission: IOSCameraAdmission
    let epoch: UInt64
  }

  private final class Pending {
    let source: Source
    let sourceView: ObjectIdentifier
    let root: IOSVaultStorageGate.Owner
    let use: IOSVaultStorageGate.Use
    let deadline: TimeInterval
    var selectedHandle: String?
    var selection: String?
    var imageView: UIImageView?
    var work = 1
    var revoked = false
    var retainAssociation = false
    var cancelWork: (() -> Void)?
    var expiry: DispatchWorkItem?
    var drain: [() -> Void] = []

    init(source: Source, view: UIView, root: IOSVaultStorageGate.Owner,
         use: IOSVaultStorageGate.Use, deadline: TimeInterval) {
      self.source = source; self.sourceView = ObjectIdentifier(view)
      self.root = root; self.use = use; self.deadline = deadline
    }
  }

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
    clear(id: id, handle: handle) {
      guard let work = self.cameraWork, work.id == id,
            handle == nil || work.admission.handle == handle || work.selectedHandle == handle
      else { completion(); return }
      if work.drained {
        self.cameraWork = nil
        completion()
        return
      }
      work.waiters.append(completion)
    }
  }

  private let now: () -> TimeInterval
  private var epoch: UInt64 = 0
  private var pending: Pending?
  private var completed: Pending?

  init(now: @escaping () -> TimeInterval = IOSMonotonicClock.now) { self.now = now }

  var hasPresentation: Bool { pending?.imageView != nil }
  var hasWork: Bool { pending != nil || cameraWork != nil }
  var requiresPrivacyCover: Bool { pending?.revoked == true || cameraWork?.closing == true }

  /// Reserves bounded image work before any native pixel allocation.
  func begin(id: String, admission: IOSCameraAdmission, view: UIView,
             root: IOSVaultStorageGate.Owner, cancelWork: @escaping () -> Void,
             expired: @escaping (Source, String?) -> Void) -> Source? {
    precondition(Thread.isMainThread)
    guard pending == nil, completed == nil, root.isCurrent, epoch < UInt64.max,
          let use = try? root.acquireUse() else { return nil }
    epoch += 1
    let source = Source(id: id, admission: admission, epoch: epoch)
    pending = Pending(source: source, view: view, root: root, use: use,
                      deadline: now() + Self.startupBudget)
    pending?.cancelWork = cancelWork
    let item = DispatchWorkItem { [weak self, weak current = pending] in
      guard let self, let current, self.pending === current else { return }
      let selected = current.selectedHandle
      self.clear(id: source.id) { expired(source, selected) }
    }
    pending?.expiry = item
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.startupBudget, execute: item)
    return source
  }

  func owns(_ source: Source) -> Bool { pending?.source == source }

  func isCurrent(_ source: Source) -> Bool {
    guard let current = pending else { return false }
    return current.source == source && !current.revoked && current.root.isCurrent &&
      now() < current.deadline
  }

  static func boundedSize(_ size: CGSize, scale: CGFloat) -> CGSize? {
    guard size.width.isFinite, size.height.isFinite, scale.isFinite,
          size.width > 0, size.height > 0, scale > 0 else { return nil }
    let requested = CGSize(width: ceil(size.width * scale), height: ceil(size.height * scale))
    guard requested.width.isFinite, requested.height.isFinite else { return nil }
    let factor = min(1, CGFloat(maximumSide) / max(requested.width, requested.height))
    let output = CGSize(width: max(1, floor(requested.width * factor)),
                        height: max(1, floor(requested.height * factor)))
    guard output.width * output.height <= CGFloat(maximumPixels) else { return nil }
    return output
  }

  /// A view-scoped image only: the separate UIWindow privacy cover stays above it.
  func install(_ image: CGImage, source: Source, preview: UIView) -> Bool {
    precondition(Thread.isMainThread)
    guard isCurrent(source), let current = pending, current.imageView == nil,
          current.sourceView == ObjectIdentifier(preview), image.width > 0, image.height > 0,
          image.width <= Self.maximumSide, image.height <= Self.maximumSide,
          image.width <= Self.maximumPixels / image.height,
          image.bytesPerRow <= Self.maximumImageBytes / image.height,
          let window = preview.window,
          window.windowScene?.activationState == .foregroundActive,
          let root = window.rootViewController?.view,
          preview.isDescendant(of: root), !preview.isHidden, preview.alpha == 1 else { return false }
    let rect = preview.convert(preview.bounds, to: window)
    guard rect.width.isFinite, rect.height.isFinite, !rect.isEmpty,
          window.bounds.contains(rect), let host = IOSScanPreviewHost.acquire(in: window),
          host.subviews.isEmpty else { return false }
    let view = UIImageView(image: UIImage(cgImage: image))
    view.frame = rect
    view.contentMode = .scaleAspectFill
    view.isOpaque = false
    view.clipsToBounds = true
    view.layer.cornerRadius = IOSRecoveryStyle.surfaceRadius
    view.isUserInteractionEnabled = false
    view.accessibilityElementsHidden = true
    view.isAccessibilityElement = false
    host.addSubview(view)
    current.imageView = view
    return true
  }

  /// The stop receipt is unchanged; this associates only the inert presentation.
  func associate(id: String, sourceHandle: String, selectedHandle: String,
                 selection: String) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = pending, isCurrent(current.source),
          current.source.id == id, current.source.admission.handle == sourceHandle,
          current.imageView != nil, current.work == 0, current.selectedHandle == nil, selectedHandle != sourceHandle,
          IOSQrFrameValidator.isValidHandle(selectedHandle),
          selection == "request" || selection == "address" else { return false }
    current.selectedHandle = selectedHandle; current.selection = selection
    return true
  }

  func matches(id: String, handle: String, selection: String) -> Bool {
    if let work = cameraWork, work.id == id, work.selectedHandle == handle,
       work.selection == selection { return true }
    guard let current = pending ?? completed else { return false }
    return current.source.id == id && current.selectedHandle == handle &&
      current.selection == selection && current.root.isCurrent &&
      (current === completed || (!current.revoked && now() < current.deadline))
  }

  /// Exact native identity remains cleanup authority after the signing stage retires.
  func ownsRequestAssociation(id: String, selectedHandle: String) -> Bool {
    precondition(Thread.isMainThread)
    for current in [pending, completed].compactMap({ $0 }) {
      if current.source.id == id, current.selectedHandle == selectedHandle,
         current.selection == "request" { return true }
    }
    guard let work = cameraWork else { return false }
    return work.id == id && (
      (work.selectedHandle == selectedHandle && work.selection == "request") ||
      (work.admission.handle == selectedHandle && work.admission.purpose == .requestReview)
    )
  }

  func finishedWork(_ source: Source) {
    precondition(Thread.isMainThread)
    guard let current = pending, current.source == source, current.work > 0 else { return }
    current.work -= 1
    if current.work == 0 { current.cancelWork = nil }
    finishDrain(current)
  }

  /// Revoke pixels synchronously; completion additionally joins native image work.
  func clear(id: String, handle: String? = nil, retainAssociation: Bool = false,
             completion: @escaping () -> Void) {
    precondition(Thread.isMainThread)
    if let old = completed, old.source.id == id,
       handle == nil || old.selectedHandle == handle || old.source.admission.handle == handle {
      if !retainAssociation { completed = nil }
    }
    guard let current = pending, current.source.id == id,
          handle == nil || current.selectedHandle == handle || current.source.admission.handle == handle
    else { completion(); return }
    current.revoked = true
    current.retainAssociation = retainAssociation
    let cancel = current.cancelWork; current.cancelWork = nil
    let host = current.imageView?.superview as? IOSScanPreviewHost
    current.imageView?.image = nil
    current.imageView?.removeFromSuperview()
    current.imageView = nil
    if host?.subviews.isEmpty == true { host?.removeFromSuperview() }
    current.drain.append(completion)
    cancel?()
    finishDrain(current)
  }

  func clearAll(completion: @escaping () -> Void = {}) {
    precondition(Thread.isMainThread)
    completed = nil
    guard let current = pending else { completion(); return }
    clear(id: current.source.id, completion: completion)
  }

  func isAbsent(id: String) -> Bool { pending?.source.id != id && cameraWork?.id != id }

  private func finishDrain(_ current: Pending) {
    guard pending === current, current.revoked, current.work == 0,
          current.imageView == nil else { return }
    current.expiry?.cancel(); current.expiry = nil
    pending = nil
    if current.retainAssociation { completed = current }
    current.use.close()
    current.drain.forEach { $0() }
    current.drain.removeAll()
  }
}
