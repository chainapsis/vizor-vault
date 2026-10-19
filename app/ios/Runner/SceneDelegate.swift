import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  private static let privacyCoverTag = 0x5345414C
  private var captureObserver: AccountCaptureObserver?
  private var displayClosedObserver: NSObjectProtocol?
  private var displayRevokedObserver: NSObjectProtocol?

  deinit {
    if let displayClosedObserver { NotificationCenter.default.removeObserver(displayClosedObserver) }
    if let displayRevokedObserver { NotificationCenter.default.removeObserver(displayRevokedObserver) }
  }

  override func sceneWillResignActive(_ scene: UIScene) {
    installPrivacyCover()
    NativeBridge.shared.willResignActive()
    super.sceneWillResignActive(scene)
  }

  override func sceneDidEnterBackground(_ scene: UIScene) {
    installPrivacyCover()
    NativeBridge.shared.resetSensitiveState()
    super.sceneDidEnterBackground(scene)
  }

  override func sceneDidBecomeActive(_ scene: UIScene) {
    super.sceneDidBecomeActive(scene)
    installCaptureObserver()
    NativeBridge.shared.didBecomeActive()
    if captureObserver?.isSafe != true, NativeBridge.shared.hasPrivatePresentation {
      NativeBridge.shared.captureProtectionChanged()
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
        guard NativeBridge.shared.hasPrivatePresentation else { return }
        self?.installPrivacyCover()
        NativeBridge.shared.revokePrivatePresentation()
      }
      observer.onCaptureChange = { [weak self, weak observer] in
        guard let self, let observer else { return }
        if !observer.isSafe, NativeBridge.shared.hasPrivatePresentation {
          self.installPrivacyCover()
          NativeBridge.shared.captureProtectionChanged()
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
    guard window?.windowScene?.activationState == .foregroundActive,
          captureObserver?.isSafe == true, !NativeBridge.shared.requiresPrivacyCover else { return }
    window?.viewWithTag(Self.privacyCoverTag)?.removeFromSuperview()
  }

  private func installPrivacyCover() {
    guard let window, window.viewWithTag(Self.privacyCoverTag) == nil else { return }
    let cover = UIView(frame: window.bounds)
    cover.tag = Self.privacyCoverTag
    cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    cover.backgroundColor = .black
    cover.isUserInteractionEnabled = true
    window.addSubview(cover)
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
