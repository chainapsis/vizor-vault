import UIKit
import XCTest
import Flutter
@testable import Runner

@MainActor
final class AppThemePreferencesTests: XCTestCase {
  func testDedicatedChannelValidatesOnlyThePublicEnum() throws {
    let suite = "vault-theme-test-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preference = AppThemePreferences(defaults: defaults)
    let messenger = ThemeTestMessenger()
    preference.bind(messenger: messenger)
    for arguments: Any in [
      ["version": true], ["version": 1.0], ["version": 2, "theme": "dark"],
      ["version": 1, "theme": "Dark"], ["version": 1, "theme": "dark", "session": "extra"],
    ] {
      XCTAssertEqual(messenger.call("appAppearanceWrite", arguments: arguments)?.first, 1)
      XCTAssertEqual(preference.read(), .system)
    }
    XCTAssertEqual(messenger.call("appAppearanceWrite", arguments: ["version": 1, "theme": "dark"])?.first, 0)
    XCTAssertEqual(preference.read(), .dark)
    XCTAssertEqual(messenger.call("appAppearanceRead", arguments: ["version": 1])?.first, 0)
  }

  func testPreferencePersistsOutsideVaultSelectionAndReachesEveryRegisteredWindow() throws {
    let suite = "vault-theme-test-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preference = AppThemePreferences(defaults: defaults)
    let first = UIWindow()
    let second = UIWindow()
    preference.register(first)
    preference.register(second)
    XCTAssertEqual(preference.read(), .system)
    XCTAssertEqual(first.overrideUserInterfaceStyle, .unspecified)

    for mode in AppTheme.allCases {
      XCTAssertEqual(preference.write(mode), mode)
      XCTAssertEqual(first.overrideUserInterfaceStyle, mode.interfaceStyle)
      XCTAssertEqual(second.overrideUserInterfaceStyle, mode.interfaceStyle)
      let freshOwner = AppThemePreferences(defaults: defaults)
      XCTAssertEqual(freshOwner.read(), mode)
      let nextWindow = UIWindow()
      freshOwner.register(nextWindow)
      XCTAssertEqual(nextWindow.overrideUserInterfaceStyle, mode.interfaceStyle)
    }
  }

  func testSystemRemovesTheWindowOverrideAndTheExistingCoverInheritsIt() throws {
    let suite = "vault-theme-test-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preference = AppThemePreferences(defaults: defaults)
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.rootViewController = UIViewController()
    window.makeKeyAndVisible()
    defer { window.isHidden = true }
    preference.register(window)
    let cover = IOSPrivacyCoverAppearance.makeCover(frame: window.bounds)
    window.addSubview(cover)

    preference.write(.dark)
    window.layoutIfNeeded()
    XCTAssertEqual(window.overrideUserInterfaceStyle, .dark)
    XCTAssertEqual(cover.traitCollection.userInterfaceStyle, .dark)
    preference.write(.light)
    window.layoutIfNeeded()
    XCTAssertEqual(cover.traitCollection.userInterfaceStyle, .light)
    preference.write(.system)
    XCTAssertEqual(window.overrideUserInterfaceStyle, .unspecified)
  }

  func testUnknownPublicPreferenceUsesTheSystemDefault() throws {
    let suite = "vault-theme-test-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("unsupported", forKey: AppThemePreferences.key)
    XCTAssertEqual(AppThemePreferences(defaults: defaults).read(), .system)
  }
}

private final class ThemeTestMessenger: NSObject, FlutterBinaryMessenger {
  private var handler: FlutterBinaryMessageHandler?
  func send(onChannel channel: String, message: Data?) {}
  func send(onChannel channel: String, message: Data?, binaryReply callback: FlutterBinaryReply?) { callback?(nil) }
  func setMessageHandlerOnChannel(_ channel: String, binaryMessageHandler handler: FlutterBinaryMessageHandler?) -> Int64 {
    XCTAssertEqual(channel, "com.keplr.vizor.vault/app_appearance")
    self.handler = handler
    return 1
  }
  func cleanUpConnection(_ connection: Int64) { handler = nil }
  func call(_ method: String, arguments: Any) -> Data? {
    let codec = FlutterStandardMethodCodec.sharedInstance()
    var response: Data?
    handler?(codec.encode(FlutterMethodCall(methodName: method, arguments: arguments))) { response = $0 }
    return response
  }
}
