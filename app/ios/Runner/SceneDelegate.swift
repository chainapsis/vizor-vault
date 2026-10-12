import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  private static let privacyCoverTag = 0x5345414C

  override func sceneWillResignActive(_ scene: UIScene) {
    installPrivacyCover()
    NativeBridge.shared.resetSensitiveState()
    super.sceneWillResignActive(scene)
  }

  override func sceneDidEnterBackground(_ scene: UIScene) {
    installPrivacyCover()
    NativeBridge.shared.resetSensitiveState()
    super.sceneDidEnterBackground(scene)
  }

  override func sceneDidBecomeActive(_ scene: UIScene) {
    super.sceneDidBecomeActive(scene)
    NativeBridge.shared.didBecomeActive()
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
