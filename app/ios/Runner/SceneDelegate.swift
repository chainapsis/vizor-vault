import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  private var captureObserver: AccountCaptureObserver?
  private var displayClosedObserver: NSObjectProtocol?
  private var displayRevokedObserver: NSObjectProtocol?

  #if DEBUG
  var testNativeBridge: NativeBridge?
  @discardableResult func testInstallCaptureObserver() -> Bool {
    installCaptureObserver()
    return captureObserver != nil
  }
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
    window?.backgroundColor = IOSRecoveryStyle.ground
  }

  override func sceneWillResignActive(_ scene: UIScene) {
    installPrivacyCover()
    nativeBridge.willResignActive()
    super.sceneWillResignActive(scene)
  }

  override func sceneDidEnterBackground(_ scene: UIScene) {
    installPrivacyCover()
    nativeBridge.didEnterBackground()
    super.sceneDidEnterBackground(scene)
  }

  override func sceneDidBecomeActive(_ scene: UIScene) {
    super.sceneDidBecomeActive(scene)
    installCaptureObserver()
    nativeBridge.didBecomeActive()
    if captureObserver?.isSafe != true, nativeBridge.hasPrivatePresentation {
      nativeBridge.captureProtectionChanged()
    }
    removePrivacyCoverIfSafe()
  }

  private func installCaptureObserver() {
    guard let window else { return }
    if captureObserver == nil {
      let observer = AccountCaptureObserver(frame: .zero)
      observer.isUserInteractionEnabled = false
      observer.accessibilityElementsHidden = true
      observer.onUnsafe = { [weak self] in
        guard let self, self.nativeBridge.hasPrivatePresentation else { return }
        if self.nativeBridge.hasRecoveryInput {
          self.installPrivacyCover()
          self.nativeBridge.recoveryInputScreenshotTaken()
          return
        }
        if self.nativeBridge.hasDeliveredWordDisplay {
          self.nativeBridge.wordDisplayWillCover(reason: "exposure")
          self.installPrivacyCover()
          self.nativeBridge.wordDisplayDidCover()
          return
        }
        // The phrase observer knows whether words were visible. Do not replace
        // its screenshot exposure result with a generic cancellation first.
        guard !self.nativeBridge.hasPhrasePresentation else { return }
        self.installPrivacyCover()
        self.nativeBridge.revokePrivatePresentation()
      }
      observer.onCaptureChange = { [weak self, weak observer] in
        guard let self, let observer else { return }
        if !observer.isSafe, self.nativeBridge.hasPrivatePresentation {
          self.nativeBridge.wordDisplayWillCover(reason: "capture")
          self.installPrivacyCover()
          self.nativeBridge.captureProtectionChanged()
          self.nativeBridge.wordDisplayDidCover()
        } else if observer.isSafe {
          self.nativeBridge.resumeCredentialVisualProtectionIfSafe()
        }
        self.removePrivacyCoverIfSafe()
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

  private func removePrivacyCoverIfSafe() {
    nativeBridge.retryPrivacyCoverIfSafe()
    guard let window, !nativeBridge.requiresPrivacyCover else { return }
    IOSScanPreviewHost.removePrivacyCoverIfSafe(in: window,
      captureSafe: captureObserver?.isSafe == true,
      cleanupRequiresCover: nativeBridge.requiresPrivacyCover)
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
  var isSafe: Bool {
    guard let scene = window?.windowScene, scene.activationState == .foregroundActive else { return false }
    if #available(iOS 17.0, *) { return traitCollection.sceneCaptureState == .inactive }
    return !scene.screen.isCaptured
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
