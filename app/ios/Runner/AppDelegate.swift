import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var qrCameraRegistration: IOSQrCameraRegistration?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let registrar = engineBridge.applicationRegistrar
    let messenger = registrar.messenger()
    NativeBridge.shared.configure(messenger: messenger)
    let registration = IOSQrCameraRegistration(
      messenger: messenger,
      bridge: NativeBridge.shared
    )
    registrar.register(
      registration.viewFactory,
      withId: IOSQrCameraRegistration.viewType
    )
    qrCameraRegistration = registration
  }

  override func applicationWillResignActive(_ application: UIApplication) {
    NativeBridge.shared.resetSensitiveState()
    super.applicationWillResignActive(application)
  }

  override func applicationDidEnterBackground(_ application: UIApplication) {
    NativeBridge.shared.resetSensitiveState()
    super.applicationDidEnterBackground(application)
  }
}
