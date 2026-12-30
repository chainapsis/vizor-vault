import Flutter
import Foundation
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var qrCameraRegistration: IOSQrCameraRegistration?
  private var keyboardToolbarHandler: VaultKeyboardToolbarHandler?
  #if DEBUG
  /// Unit tests host RunnerTests in this process; they drive their own
  /// NativeBridge fixtures, so the host app must not configure or report on
  /// the process-global Rust privacy/lifecycle owner.
  static let isUnitTestHost = NSClassFromString("XCTestCase") != nil
  #endif

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    // UI tests that type through the system keyboard run as an installation
    // that explicitly turned the Vault password keyboard off, before Flutter
    // reads the preference. Fresh installations default it on.
    if ProcessInfo.processInfo.arguments.contains("--vault-system-password-keyboard-e2e") {
      precondition((try? IOSVaultPresentationStore.forApp().vaultKeyboard(writing: false)) == false,
        "The system-keyboard UI test preference must be stored")
    }
    #endif
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  /// Vault restores no UI state. Saving it would make iOS relaunch into the last
  /// app snapshot, which the screenshot shield leaves blank, instead of the
  /// launch screen.
  override func application(
    _ application: UIApplication,
    shouldSaveSecureApplicationState coder: NSCoder
  ) -> Bool {
    false
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    #if DEBUG
    if Self.isUnitTestHost { return }
    #endif
    precondition(VaultTextExportGuard.installed, "Flutter text input must not export to the pasteboard")
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let homeRegistrar = engineBridge.pluginRegistry.registrar(forPlugin: "HomePresentationEffects") {
      HomePresentationEffects.register(with: homeRegistrar)
    }
    let registrar = engineBridge.applicationRegistrar
    let messenger = registrar.messenger()
    AppThemePreferences.shared.bind(messenger: messenger)
    let presentationRegistrar = engineBridge.pluginRegistry.registrar(forPlugin: "VaultNativeRecovery")
    keyboardToolbarHandler = VaultKeyboardToolbarHandler(
      messenger: messenger, hostViewProvider: { [weak presentationRegistrar] in
        VaultKeyboardToolbarHandler.flutterHostView(presentationRegistrar?.viewController)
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
    #if DEBUG
    if Self.isUnitTestHost {
      super.applicationWillResignActive(application)
      return
    }
    #endif
    NativeBridge.shared.willResignActive()
    super.applicationWillResignActive(application)
  }

  override func applicationDidEnterBackground(_ application: UIApplication) {
    #if DEBUG
    if Self.isUnitTestHost {
      super.applicationDidEnterBackground(application)
      return
    }
    #endif
    NativeBridge.shared.didEnterBackground()
    super.applicationDidEnterBackground(application)
  }

  override func application(
    _ application: UIApplication,
    shouldAllowExtensionPointIdentifier extensionPointIdentifier: UIApplication.ExtensionPointIdentifier
  ) -> Bool {
    extensionPointIdentifier != .keyboard
  }
}
