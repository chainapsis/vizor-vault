import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var qrCameraRegistration: IOSQrCameraRegistration?
  private var keyboardToolbarHandler: VaultKeyboardToolbarHandler?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let homeRegistrar = engineBridge.pluginRegistry.registrar(forPlugin: "HomePresentationEffects") {
      HomePresentationEffects.register(with: homeRegistrar)
    }
    let registrar = engineBridge.applicationRegistrar
    let messenger = registrar.messenger()
    let presentationRegistrar = engineBridge.pluginRegistry.registrar(forPlugin: "VaultNativeRecovery")
    keyboardToolbarHandler = VaultKeyboardToolbarHandler(
      messenger: messenger, hostViewProvider: { [weak presentationRegistrar] in
        guard let controller = presentationRegistrar?.viewController,
              controller.presentedViewController == nil,
              let view = controller.viewIfLoaded,
              view.window?.windowScene?.activationState == .foregroundActive else { return nil }
        return view
      })
    NativeBridge.shared.configure(messenger: messenger, presenter: { [weak presentationRegistrar] in
      presentationRegistrar?.viewController
    })
    let registration = IOSQrCameraRegistration(
      messenger: messenger,
      bridge: NativeBridge.shared
    )
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    let factory = IOSAppE2EQrFactory(messenger: messenger, bridge: NativeBridge.shared)
    #else
    let factory = registration.viewFactory
    #endif
    registrar.register(
      factory,
      withId: IOSQrCameraRegistration.viewType
    )
    qrCameraRegistration = registration
  }

  override func applicationWillResignActive(_ application: UIApplication) {
    NativeBridge.shared.willResignActive()
    super.applicationWillResignActive(application)
  }

  override func applicationDidEnterBackground(_ application: UIApplication) {
    NativeBridge.shared.resetSensitiveState()
    super.applicationDidEnterBackground(application)
  }

  override func application(
    _ application: UIApplication,
    shouldAllowExtensionPointIdentifier extensionPointIdentifier: UIApplication.ExtensionPointIdentifier
  ) -> Bool {
    extensionPointIdentifier != .keyboard
  }
}
