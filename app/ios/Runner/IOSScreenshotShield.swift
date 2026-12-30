import UIKit

/// Attempts to exclude the app window from screenshots and screen recordings
/// for the whole app lifetime, mirroring Android `FLAG_SECURE`.
///
/// Uses the private `isSecureTextEntry` layer technique: the scene window's
/// layer is re-parented into a hidden secure `UITextField`'s canvas layer, which
/// is normally excluded from capture. This is not a documented whole-window
/// protection API: an applied graft still needs device/OS capture validation.
///
/// Missing windows/hosts report pending; an unknown canvas reports failure
/// without grafting a guessed layer. A pending, failed or detached shield keeps
/// the existing screenshot termination policy; it is not a substitute for
/// capture exclusion, especially during recording, and recording/mirroring
/// policy does not depend on it.
///
/// Ported from Vizor Wallet's `SecureScreenshotShield`. Vault applies it from
/// scene connection instead of per sensitive screen, binds it to the scene's own
/// window and keeps no logging or Dart status channel.
final class IOSScreenshotShield {
  enum State: Equatable {
    case disabled
    case pending(String)
    case applied
    case failed(String)
  }

  // Ported from no_screenshot's open-source iOS-26 technique. The secure-canvas
  // capture exclusion already worked (stills came out black); only geometry was
  // broken on iOS 26.5. Two fixes vs the old code: (1) find the canvas by the
  // secure field's private CANVAS SUBVIEW class name instead of sublayer index
  // (index `.last` grabbed a small offset aux layer on iOS 26.5), and (2) re-pin
  // the reparented window layer to full window bounds so it no longer collapses
  // into a corner. The flag stays as the single kill switch, and the existing
  // screenshot termination remains the permanent fallback if a future iOS breaks
  // the private-layer layout this relies on.
  static let isNativeBlankingEnabled = true

  private let secureField = UITextField()
  private var isLayerAttached = false
  private weak var shieldedWindow: UIWindow?
  private weak var shieldedWindowLayer: CALayer?
  private weak var canvasLayer: CALayer?
  private var geometryObservers: [NSObjectProtocol] = []
  private weak var observedWindowLayer: CALayer?
  private var windowBoundsObservation: NSKeyValueObservation?
  private let windowProvider: () -> UIWindow?
  private let canvasProvider: (UITextField) -> CALayer?
  private let notificationCenter: NotificationCenter
  private let blankingEnabled: Bool
  private(set) var state: State = .disabled
  var onStateChanged: ((State) -> Void)?

  // Injectable UIKit boundaries allow lifecycle tests without capturing secrets
  // or depending on the simulator's private secure-text renderer.
  init(
    windowProvider: @escaping () -> UIWindow?,
    canvasProvider: @escaping (UITextField) -> CALayer? = IOSScreenshotShield.secureCanvasLayer,
    notificationCenter: NotificationCenter = .default,
    blankingEnabled: Bool = IOSScreenshotShield.isNativeBlankingEnabled
  ) {
    self.windowProvider = windowProvider
    self.canvasProvider = canvasProvider
    self.notificationCenter = notificationCenter
    self.blankingEnabled = blankingEnabled
  }

  deinit {
    geometryObservers.forEach { notificationCenter.removeObserver($0) }
  }

  /// Disconnect only the scene's host. Keep secure entry enabled until the
  /// next connection, and ignore any outstanding geometry callbacks.
  func detach() {
    precondition(Thread.isMainThread)
    guard !geometryObservers.isEmpty else { return }
    stopObserving()
    detachLayer()
    report(.pending("no_window"))
  }

  private func stopObserving() {
    windowBoundsObservation?.invalidate()
    windowBoundsObservation = nil
    observedWindowLayer = nil
    geometryObservers.forEach { notificationCenter.removeObserver($0) }
    geometryObservers.removeAll()
  }

  private func detachLayer() {
    guard isLayerAttached else { return }
    // UIKit may already have moved the window to a new host.
    if let canvas = canvasLayer, shieldedWindowLayer?.superlayer === canvas {
      Self.restoreLayerHierarchy(windowLayer: shieldedWindowLayer, secureLayer: secureField.layer)
    } else {
      secureField.layer.removeFromSuperlayer()
    }
    isLayerAttached = false
    shieldedWindow = nil
    shieldedWindowLayer = nil
    canvasLayer = nil
  }

  private func report(_ next: State) {
    guard next != state else { return }
    state = next
    onStateChanged?(next)
  }

  /// Whether the graft is intact for `window` right now. Screenshot routing
  /// reads this live structure at notification time instead of a latched
  /// status, so a detached, replaced or disabled graft fails closed.
  func isConfirmedAttached(to window: UIWindow?) -> Bool {
    guard blankingEnabled, isLayerAttached, secureField.isSecureTextEntry,
          let window, let attached = shieldedWindow, attached === window,
          let canvas = canvasLayer, window.layer.superlayer === canvas,
          secureField.layer.superlayer != nil else { return false }
    var ancestor = canvas.superlayer
    while let layer = ancestor, layer !== secureField.layer { ancestor = layer.superlayer }
    return ancestor === secureField.layer
  }

  /// Idempotent: repeated calls with the same value only toggle the flag, and
  /// the one-time layer setup runs at most once across scene reactivation.
  func setEnabled(_ enabled: Bool) {
    guard blankingEnabled else {
      report(.failed("native_blanking_disabled"))
      return
    }
    Self.performOnMain { [weak self] in
      guard let self else { return }
      // Retain the desired protection even before UIKit has a hosted window,
      // so activation can retry the attachment without another request.
      if !enabled {
        self.stopObserving()
        self.detachLayer()
        self.secureField.isSecureTextEntry = false
        self.report(.disabled)
        return
      }
      self.secureField.isSecureTextEntry = true
      self.installGeometryObservers()
      self.attachLayerIfNeeded()
      guard self.isLayerAttached else { return }
      self.reassertWindowGeometry()
    }
  }

  /// Retries a pending attachment and re-pins geometry. Scene activation calls
  /// this directly so protection does not depend on notification ordering.
  func reassert() {
    guard blankingEnabled, !geometryObservers.isEmpty else { return }
    attachLayerIfNeeded()
    reassertWindowGeometry()
  }

  /// Scene callbacks use the main thread. Apply inline there so capture
  /// exclusion is enabled before the caller returns; retain a safe fallback
  /// for any future caller that reaches this API off-main.
  static func performOnMain(_ operation: @escaping () -> Void) {
    if Thread.isMainThread {
      operation()
    } else {
      DispatchQueue.main.async(execute: operation)
    }
  }

  private func attachLayerIfNeeded() {
    // Keep the existing graft intact while UIKit temporarily has no window.
    // If the same window returns, the identity check below reuses it instead
    // of trying to insert the secure field beneath its own descendant.
    guard secureField.isSecureTextEntry else { return }
    guard let window = windowProvider() else {
      report(.pending("no_window"))
      return
    }
    observeWindowSize(window.layer)
    guard !window.bounds.isEmpty else {
      report(.pending("no_window_size"))
      return
    }

    // Re-graft if not attached, or if the window we grafted into is gone or
    // replaced — a UIScene can reconnect and hand us a fresh UIWindow. Without
    // this, `isLayerAttached` would latch to a dead window and silently stop
    // blanking.
    if isConfirmedAttached(to: window) {
      report(.applied)
      return
    }
    detachLayer()

    secureField.isUserInteractionEnabled = false
    secureField.translatesAutoresizingMaskIntoConstraints = false
    secureField.accessibilityElementsHidden = true
    // Stop a rightward shift under RTL device languages.
    secureField.semanticContentAttribute = .forceLeftToRight
    secureField.textAlignment = .left

    // Build the field's internal (canvas) layer tree, then detach the field as a
    // SUBVIEW so we never create a circular view hierarchy (an iOS 26 crash
    // trap); only the LAYERS are grafted below.
    window.addSubview(secureField)
    secureField.layoutIfNeeded()
    secureField.removeFromSuperview()

    // Only re-parent once every dependency is present, so a partial failure
    // leaves the window untouched.
    guard let superlayer = window.layer.superlayer else {
      report(.pending("no_window_host"))
      return
    }
    guard let canvas = canvasProvider(secureField) else {
      report(.failed("secure_canvas_unavailable"))
      return
    }

    // Keep the secure container at the window's real size. A zero-sized field
    // lets UIKit's canvas layout collapse the grafted window to zero as well.
    // Only the origin is zero; the bounds must remain non-empty.
    secureField.layer.frame = CGRect(origin: .zero, size: window.bounds.size)
    secureField.layer.masksToBounds = false
    canvas.masksToBounds = false

    superlayer.addSublayer(secureField.layer)
    canvas.addSublayer(window.layer)

    shieldedWindow = window
    shieldedWindowLayer = window.layer
    canvasLayer = canvas
    isLayerAttached = true
    report(.applied)

    reassertWindowGeometry()
    installGeometryObservers()
  }

  /// Reverses the secure-canvas graft before moving the field to a different
  /// window. The field layer occupies the window layer's former host position,
  /// so restore the window there before attempting another UIKit attachment.
  static func restoreLayerHierarchy(
    windowLayer: CALayer?,
    secureLayer: CALayer
  ) {
    let originalSuperlayer = secureLayer.superlayer
    windowLayer?.removeFromSuperlayer()
    secureLayer.removeFromSuperlayer()
    if let originalSuperlayer, let windowLayer {
      originalSuperlayer.addSublayer(windowLayer)
    }
  }

  /// Do not guess by layer size/index: an arbitrary layer does not establish
  /// capture exclusion. This private canvas still needs real-device validation.
  static func secureCanvasLayer(of field: UITextField) -> CALayer? {
    if let byName = field.subviews.first(where: {
      String(describing: type(of: $0)).contains("CanvasView")
    }) {
      return byName.layer
    }
    return nil
  }

  /// Force the reparented window layer (and the canvas above it) back to full
  /// window bounds at origin zero. UIKit re-lays the window layer on
  /// rotation/scene changes, so this is re-run from the observers and on
  /// scene activation.
  private func reassertWindowGeometry() {
    guard let window = shieldedWindow, let canvas = canvasLayer,
          !window.bounds.isEmpty else { return }
    let full = CGRect(origin: .zero, size: window.bounds.size)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    secureField.layer.frame = full
    canvas.frame = full
    canvas.masksToBounds = false
    window.layer.frame = full
    CATransaction.commit()
  }

  private func observeWindowSize(_ layer: CALayer) {
    guard observedWindowLayer !== layer else { return }
    windowBoundsObservation?.invalidate()
    observedWindowLayer = layer
    windowBoundsObservation = layer.observe(\.bounds, options: [.old, .new]) { [weak self] _, change in
      // Ignore the same-size frame writes made by reassertion itself. Observe
      // bounds directly so first layout and iPad resizing need no rotation.
      guard change.oldValue?.size != change.newValue?.size else { return }
      DispatchQueue.main.async { [weak self] in self?.reassert() }
    }
  }

  private func installGeometryObservers() {
    guard geometryObservers.isEmpty else { return }
    let nc = notificationCenter
    let reassert: (Notification) -> Void = { [weak self] _ in
      guard let self, !self.geometryObservers.isEmpty else { return }
      // These observers deliver on the main queue. Re-graft synchronously so a
      // newly active window is protected before UIKit presents its first frame.
      self.attachLayerIfNeeded()
      self.reassertWindowGeometry()

      // Rotation can settle the final window bounds after its notification.
      // Re-pin geometry once more without delaying the security attachment.
      DispatchQueue.main.async { [weak self] in
        self?.reassertWindowGeometry()
      }
    }
    geometryObservers = [
      nc.addObserver(
        forName: UIWindow.didBecomeVisibleNotification,
        object: nil, queue: .main, using: reassert
      ),
      nc.addObserver(
        forName: UIDevice.orientationDidChangeNotification,
        object: nil, queue: .main, using: reassert
      ),
      nc.addObserver(
        forName: UIScene.didActivateNotification,
        object: nil, queue: .main, using: reassert
      ),
      nc.addObserver(
        forName: UIApplication.didBecomeActiveNotification,
        object: nil, queue: .main, using: reassert
      ),
    ]
  }
}

/// What one `userDidTakeScreenshotNotification` does. iOS reports a screenshot
/// only after it was taken, so this decides the response, not prevention.
enum IOSScreenshotRoute: Equatable {
  /// Keep the current flow and tell the user the image is blank.
  case inform
  /// Retire private work under the existing screenshot termination policy.
  case terminate
  /// Nothing private is presented and no shield is confirmed: unchanged no-op.
  case ignore

  /// A confirmed shield keeps every flow, including secret surfaces, like
  /// Vizor Wallet's warning-only seed screens. Without a confirmed shield the
  /// pre-shield termination policy applies unchanged.
  static func decide(shieldConfirmed: Bool, privatePresentation: Bool) -> IOSScreenshotRoute {
    if shieldConfirmed { return .inform }
    return privatePresentation ? .terminate : .ignore
  }
}
