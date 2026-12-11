import UIKit
import XCTest
import Flutter
@testable import Runner

@MainActor
final class AppThemePreferencesTests: XCTestCase {
  func testSuccessfulChannelReadReconcilesWindowsAfterTheSceneReadFailed() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("theme-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: path) }
    try Data([0]).write(to: path)
    let store = IOSVaultPresentationStore(directory: path)
    let preference = AppThemePreferences(store: store)
    let window = UIWindow()
    preference.register(window)
    XCTAssertEqual(window.overrideUserInterfaceStyle, .unspecified)

    try FileManager.default.removeItem(at: path)
    try store.writeAppTheme(.dark)
    let messenger = ThemeTestMessenger()
    preference.bind(messenger: messenger)
    XCTAssertEqual(messenger.call("appAppearanceRead", arguments: ["version": 1])?.first, 0)
    XCTAssertEqual(window.overrideUserInterfaceStyle, .dark)
  }

  func testFailedWriteAfterRenameReconcilesTheCommittedValueBeforeReplying() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("theme-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: path) }
    let store = IOSVaultPresentationStore(directory: path, themeAfterRename: {
      throw IOSPresentationFailure.storage
    })
    let preference = AppThemePreferences(store: store)
    let window = UIWindow()
    preference.register(window)
    let messenger = ThemeTestMessenger()
    preference.bind(messenger: messenger)
    XCTAssertEqual(messenger.call("appAppearanceWrite", arguments: ["version": 1, "theme": "dark"])?.first, 1)
    XCTAssertEqual(try store.readAppTheme(), .dark)
    XCTAssertEqual(window.overrideUserInterfaceStyle, .dark)
  }

  func testDedicatedChannelValidatesOnlyThePublicEnum() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("theme-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: path) }
    let store = IOSVaultPresentationStore(directory: path)
    let preference = AppThemePreferences(store: store)
    let messenger = ThemeTestMessenger()
    preference.bind(messenger: messenger)
    for arguments: Any in [
      ["version": true], ["version": 1.0], ["version": 2, "theme": "dark"],
      ["version": 1, "theme": "Dark"], ["version": 1, "theme": "dark", "session": "extra"],
    ] {
      XCTAssertEqual(messenger.call("appAppearanceWrite", arguments: arguments)?.first, 1)
      XCTAssertEqual(try preference.read(), .system)
    }
    XCTAssertEqual(messenger.call("appAppearanceWrite", arguments: ["version": 1, "theme": "dark"])?.first, 0)
    XCTAssertEqual(try preference.read(), .dark)
    XCTAssertEqual(messenger.call("appAppearanceRead", arguments: ["version": 1])?.first, 0)
  }

  func testPreferencePersistsOutsideVaultSelectionAndReachesEveryRegisteredWindow() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("theme-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: path) }
    let store = IOSVaultPresentationStore(directory: path)
    let preference = AppThemePreferences(store: store)
    let first = UIWindow()
    let second = UIWindow()
    preference.register(first)
    preference.register(second)
    XCTAssertEqual(try preference.read(), .system)
    XCTAssertEqual(first.overrideUserInterfaceStyle, .unspecified)

    for mode in AppTheme.allCases {
      XCTAssertEqual(try preference.write(mode), mode)
      XCTAssertEqual(first.overrideUserInterfaceStyle, mode.interfaceStyle)
      XCTAssertEqual(second.overrideUserInterfaceStyle, mode.interfaceStyle)
      let freshOwner = AppThemePreferences(store: store)
      XCTAssertEqual(try freshOwner.read(), mode)
      let nextWindow = UIWindow()
      freshOwner.register(nextWindow)
      XCTAssertEqual(nextWindow.overrideUserInterfaceStyle, mode.interfaceStyle)
    }
  }

  func testSystemRemovesTheWindowOverrideAndTheExistingCoverInheritsIt() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("theme-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: path) }
    let store = IOSVaultPresentationStore(directory: path)
    let preference = AppThemePreferences(store: store)
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.rootViewController = UIViewController()
    window.makeKeyAndVisible()
    defer { window.isHidden = true }
    preference.register(window)
    let cover = IOSPrivacyCoverAppearance.makeCover(frame: window.bounds)
    window.addSubview(cover)

    try preference.write(.dark)
    window.layoutIfNeeded()
    XCTAssertEqual(window.overrideUserInterfaceStyle, .dark)
    XCTAssertEqual(cover.traitCollection.userInterfaceStyle, .dark)
    try preference.write(.light)
    window.layoutIfNeeded()
    XCTAssertEqual(cover.traitCollection.userInterfaceStyle, .light)
    try preference.write(.system)
    XCTAssertEqual(window.overrideUserInterfaceStyle, .unspecified)
  }

  func testThemeFileUsesTheAutoLockProtectionAndBackupExclusion() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("theme-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: path) }
    let store = IOSVaultPresentationStore(directory: path)
    let preference = AppThemePreferences(store: store)
    try store.writeAutoLockDelay(30)
    XCTAssertEqual(try preference.write(.dark), .dark)
    let file = path.appendingPathComponent("app-theme.v1")
    XCTAssertEqual(try Data(contentsOf: file), Data([1, 2]))
    let autoLockAttributes = try FileManager.default.attributesOfItem(atPath: path.appendingPathComponent("auto-lock.v1").path)
    let referenceProtection = (autoLockAttributes[.protectionKey] as? FileProtectionType)?.rawValue
      ?? (autoLockAttributes[.protectionKey] as? String)
    #if targetEnvironment(simulator)
    // Like the existing storage measurement, report what this runtime exposes;
    // the Simulator cannot establish physical file-protection enforcement.
    print("THEME_PROTECTION_MEASUREMENT protection=\(String(describing: referenceProtection))")
    #else
    XCTAssertEqual(referenceProtection, FileProtectionType.complete.rawValue)
    #endif
    for target in [path, path.appendingPathComponent("auto-lock.v1"), file] {
      XCTAssertEqual(try target.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
      let attributes = try FileManager.default.attributesOfItem(atPath: target.path)
      let protection = (attributes[.protectionKey] as? FileProtectionType)?.rawValue
        ?? (attributes[.protectionKey] as? String)
      XCTAssertEqual(protection, referenceProtection)
      if let protection { XCTAssertEqual(protection, FileProtectionType.complete.rawValue) }
      let permissions = try XCTUnwrap(attributes[.posixPermissions] as? NSNumber).intValue
      XCTAssertEqual(permissions & 0o777, target == path ? 0o700 : 0o600)
    }
    XCTAssertEqual(try store.readAutoLockDelay(), 30)
  }

  func testCorruptStorageIsReportedWhileANewWindowUsesSystem() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("theme-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: path) }
    let preference = AppThemePreferences(store: IOSVaultPresentationStore(directory: path))
    try preference.write(.dark)
    let messenger = ThemeTestMessenger()
    preference.bind(messenger: messenger)
    for bad in [Data(), Data([1]), Data([2, 0]), Data([1, 3]), Data([1, 0, 0])] {
      try bad.write(to: path.appendingPathComponent("app-theme.v1"))
      XCTAssertThrowsError(try preference.read())
      let window = UIWindow()
      preference.register(window)
      XCTAssertEqual(window.overrideUserInterfaceStyle, .unspecified)
      XCTAssertEqual(messenger.call("appAppearanceRead", arguments: ["version": 1])?.first, 1)
    }
  }

  func testFailedStorageWriteDoesNotChangeRegisteredWindows() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("theme-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: path) }
    try Data([0]).write(to: path)
    let preference = AppThemePreferences(store: IOSVaultPresentationStore(directory: path))
    let window = UIWindow()
    preference.register(window)
    XCTAssertThrowsError(try preference.write(.dark))
    XCTAssertEqual(window.overrideUserInterfaceStyle, .unspecified)
    let messenger = ThemeTestMessenger()
    preference.bind(messenger: messenger)
    XCTAssertEqual(messenger.call("appAppearanceWrite", arguments: ["version": 1, "theme": "dark"])?.first, 1)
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
