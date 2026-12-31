import Flutter
import UIKit

enum SceneCaptureObservation { case unknown, detected, clear }

class SceneDelegate: FlutterSceneDelegate {
  private var captureObserver: AccountCaptureObserver?
  private var displayClosedObserver: NSObjectProtocol?
  private var displayRevokedObserver: NSObjectProtocol?
  private lazy var screenshotShield = IOSScreenshotShield(windowProvider: { [weak self] in self?.window })

  #if DEBUG
  var testNativeBridge: NativeBridge?
  /// Overrides the live shield check so screenshot tests do not depend on
  /// whether the simulator host window happened to accept the graft.
  var testScreenshotShieldConfirmed: (() -> Bool)?
  @discardableResult func testInstallCaptureObserver() -> Bool {
    installCaptureObserver()
    return captureObserver != nil
  }
  func testScreenshotTaken() { screenshotTaken() }
  #endif

  private var nativeBridge: NativeBridge {
    #if DEBUG
    if let testNativeBridge { return testNativeBridge }
    #endif
    return NativeBridge.shared
  }

  deinit {
    if let displayClosedObserver { NotificationCenter.default.removeObserver(displayClosedObserver) }
    if let displayRevokedObserver { NotificationCenter.default.removeObserver(displayRevokedObserver) }
  }

  override func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
                      options connectionOptions: UIScene.ConnectionOptions) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    if let window { AppThemePreferences.shared.register(window) }
    window?.backgroundColor = IOSRecoveryStyle.ground
    // App-wide from launch, like Android FLAG_SECURE. Until the window is
    // hosted this reports pending and activation retries it. The simulator
    // E2E build never attaches it: the signing UI gate reads response QRs
    // from screenshots, and screenshots then take the unconfirmed route.
    #if !(DEBUG && VAULT_APP_E2E && targetEnvironment(simulator))
    screenshotShield.setEnabled(true)
    #endif
  }

  override func sceneDidDisconnect(_ scene: UIScene) {
    screenshotShield.detach()
    if let window { AppThemePreferences.shared.unregister(window) }
    super.sceneDidDisconnect(scene)
  }

  override func sceneWillResignActive(_ scene: UIScene) {
    #if DEBUG
    if AppDelegate.isUnitTestHost {
      super.sceneWillResignActive(scene)
      return
    }
    #endif
    nativeBridge.wordDisplayWillCover(reason: "suspended")
    installPrivacyCover()
    setCaptureNotice(false)
    nativeBridge.willResignActive()
    nativeBridge.wordDisplayDidCover()
    super.sceneWillResignActive(scene)
  }

  override func sceneDidEnterBackground(_ scene: UIScene) {
    #if DEBUG
    if AppDelegate.isUnitTestHost {
      super.sceneDidEnterBackground(scene)
      return
    }
    #endif
    installPrivacyCover()
    setCaptureNotice(false)
    nativeBridge.didEnterBackground()
    super.sceneDidEnterBackground(scene)
  }

  override func sceneDidBecomeActive(_ scene: UIScene) {
    super.sceneDidBecomeActive(scene)
    #if DEBUG
    if AppDelegate.isUnitTestHost { return }
    #endif
    #if !(DEBUG && VAULT_APP_E2E && targetEnvironment(simulator))
    screenshotShield.reassert()
    #endif
    installCaptureObserver()
    let published = nativeBridge.didBecomeActive()
    reconcileCapture(captureObserver?.observation ?? .unknown, alreadyProtected: published, activating: true)
  }

  func reconcileCapture(_ observation: SceneCaptureObservation, alreadyProtected: Bool = false, activating: Bool = false) {
    guard observation == .clear else {
      nativeBridge.wordDisplayWillCover(reason: "capture")
      installPrivacyCover()
      nativeBridge.captureProtectionChanged()
      nativeBridge.wordDisplayDidCover()
      setCaptureNotice(observation == .detected)
      return
    }
    setCaptureNotice(false)
    Self.ensureProtection(alreadyProtected, needed: activating || nativeBridge.privacyCoverHeld,
                          protect: nativeBridge.resumeCredentialVisualProtectionIfSafe)
    nativeBridge.resumeCredentialPromptsIfSafe()
    removePrivacyCoverIfSafe()
  }

  static func ensureProtection(_ alreadyProtected: Bool, needed: Bool = true, protect: () -> Void) {
    if needed && !alreadyProtected { protect() }
  }

  private func installCaptureObserver() {
    guard let window else { return }
    if captureObserver == nil {
      let observer = AccountCaptureObserver(frame: .zero)
      observer.isUserInteractionEnabled = false
      observer.accessibilityElementsHidden = true
      observer.onUnsafe = { [weak self] in self?.screenshotTaken() }
      nativeBridge.screenshotShieldConfirmed = { [weak self] in self?.screenshotShieldConfirmed == true }
      observer.onCaptureChange = { [weak self, weak observer] in
        guard let self, let observer else { return }
        self.reconcileCapture(observer.observation)
      }
      window.addSubview(observer)
      observer.attach()
      captureObserver = observer
      displayClosedObserver = NotificationCenter.default.addObserver(forName: NativeBridge.accountDisplayClosed,
        object: nil, queue: .main) { [weak self] _ in self?.removePrivacyCoverIfSafe() }
      displayRevokedObserver = NotificationCenter.default.addObserver(forName: NativeBridge.accountDisplayRevoked,
        object: nil, queue: .main) { [weak self] _ in self?.installPrivacyCover() }
    }
  }

  private var screenshotShieldConfirmed: Bool {
    #if DEBUG
    if let testScreenshotShieldConfirmed { return testScreenshotShieldConfirmed() }
    #endif
    return screenshotShield.isConfirmedAttached(to: window)
  }

  /// Screenshot notifications arrive after capture. A confirmed shield keeps
  /// every flow and informs; an unconfirmed shield keeps the existing
  /// termination. Recording/mirroring is handled separately.
  private func screenshotTaken() {
    let bridge = nativeBridge
    switch IOSScreenshotRoute.decide(shieldConfirmed: screenshotShieldConfirmed,
                                     privatePresentation: bridge.hasPrivatePresentation) {
    case .ignore: return
    case .inform: bridge.screenshotBlocked()
    case .terminate: terminateForScreenshot()
    }
  }

  private func terminateForScreenshot() {
    if nativeBridge.hasRecoveryInput {
      installPrivacyCover()
      nativeBridge.recoveryInputScreenshotTaken()
      return
    }
    if nativeBridge.hasDeliveredWordDisplay {
      nativeBridge.wordDisplayWillCover(reason: "exposure")
      installPrivacyCover()
      nativeBridge.wordDisplayDidCover()
      return
    }
    installPrivacyCover()
    nativeBridge.revokePrivatePresentation(cause: .screenshot)
  }

  private func removePrivacyCoverIfSafe() {
    nativeBridge.retryPrivacyCoverIfSafe()
    guard let window, !nativeBridge.requiresPrivacyCover else { return }
    IOSScanPreviewHost.removePrivacyCoverIfSafe(in: window,
      captureSafe: captureObserver?.observation == .clear,
      cleanupRequiresCover: nativeBridge.requiresPrivacyCover)
  }

  private func setCaptureNotice(_ detected: Bool) {
    guard let window else { return }
    IOSScanPreviewHost.setCaptureNotice(in: window, detected: detected)
  }

  private func installPrivacyCover() {
    guard let window else { return }
    IOSScanPreviewHost.installPrivacyCover(in: window)
  }

}

/// A scene-bound capture signal. It cannot prevent an ordinary screenshot.
private final class AccountCaptureObserver: UIView {
  var onUnsafe: (() -> Void)?
  var onCaptureChange: (() -> Void)?
  private var notifications: [NSObjectProtocol] = []
  var observation: SceneCaptureObservation {
    guard let scene = window?.windowScene, scene.activationState == .foregroundActive else { return .unknown }
    if #available(iOS 17.0, *) {
      switch traitCollection.sceneCaptureState {
      case .inactive: return .clear
      case .active: return .detected
      default: return .unknown
      }
    }
    return scene.screen.isCaptured ? .detected : .clear
  }
  func attach() {
    if #available(iOS 17.0, *) {
      registerForTraitChanges([UITraitSceneCaptureState.self]) { (owner: AccountCaptureObserver, _: UITraitCollection) in
        owner.onCaptureChange?()
      }
    } else if let screen = window?.windowScene?.screen {
      notifications.append(NotificationCenter.default.addObserver(forName: UIScreen.capturedDidChangeNotification,
        object: screen, queue: .main) { [weak self] _ in
          self?.onCaptureChange?()
        })
    }
    notifications.append(NotificationCenter.default.addObserver(forName: UIApplication.userDidTakeScreenshotNotification,
      object: nil, queue: .main) { [weak self] _ in self?.onUnsafe?() })
  }
  deinit { notifications.forEach(NotificationCenter.default.removeObserver) }
}
