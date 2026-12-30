import UIKit
import XCTest
import Flutter
@testable import Runner

@MainActor
final class AppThemePreferencesTests: XCTestCase {
  func testPinShuffleDefaultsOnAndPersistsIndependentlyOfTheme() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: path) }
    let store = IOSVaultPresentationStore(directory: path)
    XCTAssertTrue(try store.pinShuffle())
    XCTAssertFalse(try store.pinShuffle(setupMarker: true))
    let preference = AppThemePreferences { store }
    let messenger = ThemeTestMessenger()
    preference.bind(messenger: messenger)
    XCTAssertEqual(messenger.call("pinShuffleWrite", arguments: ["version": 1, "enabled": 1])?.first, 1)
    XCTAssertEqual(messenger.call("pinShuffleWrite", arguments: ["version": 1, "enabled": true])?.first, 0)
    XCTAssertFalse(try store.pinShuffle(setupMarker: true))
    XCTAssertEqual(messenger.call("pinShuffleSetupComplete", arguments: ["version": 1])?.first, 0)
    try store.writeAppTheme(.dark)
    XCTAssertTrue(try IOSVaultPresentationStore(directory: path).pinShuffle())
    XCTAssertFalse(try store.pinShuffle(writing: false))
    XCTAssertFalse(try IOSVaultPresentationStore(directory: path).pinShuffle())
    XCTAssertTrue(try IOSVaultPresentationStore(directory: path).pinShuffle(setupMarker: true))
    XCTAssertEqual(try store.readAppTheme(), .dark)
  }

  func testDeviceLanguagesResolveLikeFlutter() throws {
    struct Case: Decodable { let preferred: [String]; let language: String }
    let fixture = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("fixtures/app/language-resolution.json")
    let cases = try JSONDecoder().decode([Case].self, from: Data(contentsOf: fixture))
    XCTAssertFalse(cases.isEmpty)
    for item in cases {
      XCTAssertEqual(AppLanguage.resolve(item.preferred).rawValue, item.language, "\(item.preferred)")
    }
  }

  func testLanguagePersistsBesideOtherPreferencesAndRefusesUnknownValues() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: path); AppLanguageChoice.current = .system }
    let store = IOSVaultPresentationStore(directory: path)
    XCTAssertEqual(try store.appLanguage(), .system)
    let messenger = ThemeTestMessenger()
    let preference = AppThemePreferences { store }
    preference.bind(messenger: messenger)
    XCTAssertEqual(messenger.call("appLanguageWrite", arguments: ["version": 1, "language": "zh-Hant"])?.first, 1)
    XCTAssertEqual(messenger.call("appLanguageWrite", arguments: ["version": 1])?.first, 1)
    XCTAssertEqual(messenger.call("appLanguageRead", arguments: ["version": 1, "language": "ko"])?.first, 1)
    XCTAssertEqual(messenger.call("appLanguageWrite", arguments: ["version": 1, "language": "zh-Hans"])?.first, 0)
    try store.writeAppTheme(.dark)
    XCTAssertEqual(try IOSVaultPresentationStore(directory: path).appLanguage(), .simplifiedChinese)
    XCTAssertEqual(try store.readAppTheme(), .dark)
    try Data([1, 9]).write(to: path.appendingPathComponent("app-language.v1"))
    XCTAssertThrowsError(try store.appLanguage())
  }

  func testNativeCopyFollowsTheAppsLanguageNotTheDevices() {
    defer { AppLanguageChoice.current = .system }
    AppLanguageChoice.current = .korean
    XCTAssertEqual(IOSNativeCopy.screenHiddenTitle, "화면을 숨겼어요")
    XCTAssertEqual(IOSNativeCopy.biometricEnableNamed("Biometrics"), "이 금고에서 생체 인식 기능을 켜려면 인증해 주세요")
    AppLanguageChoice.current = .simplifiedChinese
    XCTAssertEqual(IOSNativeCopy.screenHiddenTitle, "屏幕已隐藏")
    XCTAssertEqual(IOSNativeCopy.biometricEnableNamed("Face ID"), "请验证身份，以便为此保险库开启面容 ID")
    AppLanguageChoice.current = .english
    XCTAssertEqual(IOSNativeCopy.biometricReason, "Confirm this Vizor Vault action")
    XCTAssertEqual(IOSNativeCopy.biometricEnableNamed("Face ID"), "Enable Face ID for this wallet")
  }

  func testFirstWindowUsesTheStoredThemeBeforeTheChannelRead() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("theme-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: path) }
    let store = IOSVaultPresentationStore(directory: path)
    try store.writeAppTheme(.dark)
    var reads = 0
    let preference = AppThemePreferences {
      XCTAssertFalse(Thread.isMainThread)
      reads += 1
      return store
    }
    let window = UIWindow()
    preference.register(window)
    XCTAssertEqual(window.overrideUserInterfaceStyle, .dark)
    preference.register(UIWindow())
    XCTAssertEqual(reads, 1, "Only the launch window reads storage")
    let messenger = ThemeTestMessenger()
    preference.bind(messenger: messenger)
    XCTAssertEqual(messenger.call("appAppearanceRead", arguments: ["version": 1])?.first, 0)
    XCTAssertEqual(window.overrideUserInterfaceStyle, .dark)
  }

  func testSlowLaunchReadStartsInSystemAndTheChannelReadStillApplies() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("theme-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: path) }
    let store = IOSVaultPresentationStore(directory: path)
    try store.writeAppTheme(.dark)
    let release = DispatchSemaphore(value: 0)
    var reads = 0
    let preference = AppThemePreferences {
      reads += 1
      if reads == 1 { XCTAssertEqual(release.wait(timeout: .now() + 5), .success) }
      return store
    }
    let window = UIWindow()
    preference.register(window)
    // The read is still blocked here, so registration gave up on its budget.
    XCTAssertEqual(window.overrideUserInterfaceStyle, .unspecified)
    release.signal()
    let messenger = ThemeTestMessenger()
    preference.bind(messenger: messenger)
    XCTAssertEqual(messenger.call("appAppearanceRead", arguments: ["version": 1])?.first, 0)
    XCTAssertEqual(window.overrideUserInterfaceStyle, .dark)
  }

  func testFreshInstallDefaultsHoldWhileOnlyOtherPreferencesExist() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: path) }
    let store = IOSVaultPresentationStore(directory: path)
    try store.writeAppTheme(.dark)
    XCTAssertTrue(try store.pinShuffle())
    XCTAssertTrue(try store.vaultKeyboard())
    XCTAssertFalse(try store.pinShuffle(setupMarker: true))
    XCTAssertFalse(try store.pinShuffle(writing: false))
    XCTAssertFalse(try store.pinShuffle())
    XCTAssertTrue(try store.vaultKeyboard())
  }

  func testVaultKeyboardDefaultsOnAndPersistsIndependentlyOfTheme() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: path) }
    let store = IOSVaultPresentationStore(directory: path)
    XCTAssertTrue(try store.vaultKeyboard())
    let preference = AppThemePreferences { store }
    let messenger = ThemeTestMessenger()
    preference.bind(messenger: messenger)
    XCTAssertEqual(messenger.call("vaultKeyboardWrite", arguments: ["version": 1, "enabled": 1])?.first, 1)
    XCTAssertEqual(messenger.call("vaultKeyboardWrite", arguments: ["version": 1, "enabled": true])?.first, 0)
    try store.writeAppTheme(.dark)
    XCTAssertTrue(try IOSVaultPresentationStore(directory: path).vaultKeyboard())
    XCTAssertFalse(try store.vaultKeyboard(writing: false))
    XCTAssertFalse(try IOSVaultPresentationStore(directory: path).vaultKeyboard())
    XCTAssertEqual(try store.readAppTheme(), .dark)
  }

  func testColdReadPastTheBudgetCannotRepaintTheSystemFallback() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("theme-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: path) }
    let store = IOSVaultPresentationStore(directory: path)
    try store.writeAppTheme(.dark)
    let release = DispatchSemaphore(value: 0)
    let started = expectation(description: "storage started")
    started.assertForOverFulfill = false
    let preference = AppThemePreferences {
      XCTAssertFalse(Thread.isMainThread)
      started.fulfill()
      XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
      return store
    }
    let window = UIWindow()
    preference.register(window)
    let messenger = ThemeTestMessenger()
    preference.bind(messenger: messenger)
    let reply = expectation(description: "expired read")
    messenger.send("appAppearanceRead", arguments: ["version": 1]) { data in
      XCTAssertEqual(data?.first, 1)
      reply.fulfill()
    }
    wait(for: [started], timeout: 2)
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(1500)) {
      XCTAssertEqual(window.overrideUserInterfaceStyle, .unspecified)
      // One for the abandoned launch read, one for the channel read.
      release.signal()
      release.signal()
    }
    wait(for: [reply], timeout: 4)
    XCTAssertEqual(window.overrideUserInterfaceStyle, .unspecified)
    XCTAssertEqual(try store.readAppTheme(), .dark)
  }

  func testNewSelectionSupersedesPendingReadAndSkipsDisconnectedWindows() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("theme-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: path) }
    let store = IOSVaultPresentationStore(directory: path)
    let preference = AppThemePreferences { store }
    let window = UIWindow()
    let disconnected = UIWindow()
    preference.register(window)
    preference.register(disconnected)
    try store.writeAppTheme(.dark)
    let messenger = ThemeTestMessenger()
    preference.bind(messenger: messenger)
    let stale = expectation(description: "superseded reply")
    messenger.send("appAppearanceRead", arguments: ["version": 1]) { data in
      XCTAssertEqual(data?.first, 1)
      XCTAssertEqual(window.overrideUserInterfaceStyle, .unspecified)
      stale.fulfill()
    }
    preference.unregister(disconnected)
    XCTAssertEqual(messenger.write(.light)?.first, 0)
    wait(for: [stale], timeout: 2)
    XCTAssertEqual(window.overrideUserInterfaceStyle, .light)
    XCTAssertEqual(disconnected.overrideUserInterfaceStyle, .unspecified)
    XCTAssertEqual(try store.readAppTheme(), .light)
  }

  func testDelayedCommitLeavesMainResponsiveAndRetiredOwnerCannotRepaint() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("theme-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: path) }
    let committed = expectation(description: "renamed")
    let release = DispatchSemaphore(value: 0)
    let store = IOSVaultPresentationStore(directory: path, themeAfterRename: {
      committed.fulfill()
      guard !Thread.isMainThread else {
        XCTFail("Theme storage blocked the UI thread")
        return
      }
      XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
    })
    let preference = AppThemePreferences { store }
    let window = UIWindow()
    preference.register(window)
    let messenger = ThemeTestMessenger()
    preference.bind(messenger: messenger)
    let retired = expectation(description: "retired reply")
    messenger.send("appAppearanceWrite", arguments: ["version": 1, "theme": "dark"]) { data in
      XCTAssertTrue(Thread.isMainThread)
      XCTAssertEqual(data?.first, 1)
      retired.fulfill()
    }
    wait(for: [committed], timeout: 3)
    let current = ThemeTestMessenger()
    preference.bind(messenger: current)
    let responsive = expectation(description: "main can paint during storage")
    DispatchQueue.main.async {
      XCTAssertEqual(window.overrideUserInterfaceStyle, .unspecified)
      responsive.fulfill()
    }
    wait(for: [responsive], timeout: 1)
    release.signal()
    wait(for: [retired], timeout: 3)
    XCTAssertEqual(window.overrideUserInterfaceStyle, .unspecified)
    XCTAssertEqual(current.call("appAppearanceRead", arguments: ["version": 1])?.first, 0)
    XCTAssertEqual(window.overrideUserInterfaceStyle, .dark)
  }

  func testSuccessfulChannelReadReconcilesWindowsAfterAnEarlierReadFailed() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("theme-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: path) }
    try Data([0]).write(to: path)
    let store = IOSVaultPresentationStore(directory: path)
    let preference = AppThemePreferences { store }
    let window = UIWindow()
    preference.register(window)
    XCTAssertEqual(window.overrideUserInterfaceStyle, .unspecified)

    let messenger = ThemeTestMessenger()
    preference.bind(messenger: messenger)
    XCTAssertEqual(messenger.call("appAppearanceRead", arguments: ["version": 1])?.first, 1)
    try FileManager.default.removeItem(at: path)
    try store.writeAppTheme(.dark)
    XCTAssertEqual(messenger.call("appAppearanceRead", arguments: ["version": 1])?.first, 0)
    XCTAssertEqual(window.overrideUserInterfaceStyle, .dark)
  }

  func testFailedWriteAfterRenameReconcilesTheCommittedValueBeforeReplying() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("theme-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: path) }
    let store = IOSVaultPresentationStore(directory: path, themeAfterRename: {
      throw IOSPresentationFailure.storage
    })
    let preference = AppThemePreferences { store }
    let window = UIWindow()
    preference.register(window)
    let messenger = ThemeTestMessenger()
    preference.bind(messenger: messenger)
    XCTAssertEqual(messenger.call("appAppearanceWrite", arguments: ["version": 1, "theme": "dark"])?.first, 1)
    XCTAssertEqual(try store.readAppTheme(), .dark)
    // Rust vault_appearance_finish returns apply = 0 on a failed write, so the
    // visible window palette is never replaced from an unconfirmed write.
    XCTAssertEqual(window.overrideUserInterfaceStyle, .unspecified)
  }

  func testDedicatedChannelValidatesOnlyThePublicEnum() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("theme-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: path) }
    let store = IOSVaultPresentationStore(directory: path)
    let preference = AppThemePreferences { store }
    let messenger = ThemeTestMessenger()
    preference.bind(messenger: messenger)
    for arguments: Any in [
      ["version": true], ["version": 1.0], ["version": 2, "theme": "dark"],
      ["version": 1, "theme": "Dark"], ["version": 1, "theme": "dark", "session": "extra"],
    ] {
      XCTAssertEqual(messenger.call("appAppearanceWrite", arguments: arguments)?.first, 1)
      XCTAssertEqual(try store.readAppTheme(), .system)
    }
    XCTAssertEqual(messenger.call("appAppearanceWrite", arguments: ["version": 1, "theme": "dark"])?.first, 0)
    XCTAssertEqual(try store.readAppTheme(), .dark)
    XCTAssertEqual(messenger.call("appAppearanceRead", arguments: ["version": 1])?.first, 0)
  }

  func testPreferencePersistsOutsideVaultSelectionAndReachesEveryRegisteredWindow() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("theme-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: path) }
    let store = IOSVaultPresentationStore(directory: path)
    let preference = AppThemePreferences { store }
    let first = UIWindow()
    let second = UIWindow()
    preference.register(first)
    preference.register(second)
    XCTAssertEqual(try store.readAppTheme(), .system)
    XCTAssertEqual(first.overrideUserInterfaceStyle, .unspecified)

    let messenger = ThemeTestMessenger()
    preference.bind(messenger: messenger)
    for mode in AppTheme.allCases {
      XCTAssertEqual(messenger.write(mode)?.first, 0)
      XCTAssertEqual(try store.readAppTheme(), mode)
      XCTAssertEqual(first.overrideUserInterfaceStyle, mode.interfaceStyle)
      XCTAssertEqual(second.overrideUserInterfaceStyle, mode.interfaceStyle)
      let freshOwner = AppThemePreferences { store }
      let reader = ThemeTestMessenger()
      freshOwner.bind(messenger: reader)
      XCTAssertEqual(reader.call("appAppearanceRead", arguments: ["version": 1])?.first, 0)
      let nextWindow = UIWindow()
      freshOwner.register(nextWindow)
      XCTAssertEqual(nextWindow.overrideUserInterfaceStyle, mode.interfaceStyle)
    }
  }

  func testSystemRemovesTheWindowOverrideAndTheExistingCoverInheritsIt() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("theme-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: path) }
    let store = IOSVaultPresentationStore(directory: path)
    let preference = AppThemePreferences { store }
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.rootViewController = UIViewController()
    window.makeKeyAndVisible()
    defer { window.isHidden = true }
    preference.register(window)
    let appearance = IOSPrivacyCoverAppearance()
    appearance.install(in: window, tag: IOSScanPreviewHost.privacyCoverTag)
    let cover = try XCTUnwrap(window.viewWithTag(IOSScanPreviewHost.privacyCoverTag))

    let messenger = ThemeTestMessenger()
    preference.bind(messenger: messenger)
    XCTAssertEqual(messenger.write(.dark)?.first, 0)
    window.layoutIfNeeded()
    XCTAssertEqual(window.overrideUserInterfaceStyle, .dark)
    XCTAssertEqual(cover.traitCollection.userInterfaceStyle, .dark)
    XCTAssertEqual(messenger.write(.light)?.first, 0)
    window.layoutIfNeeded()
    XCTAssertEqual(cover.traitCollection.userInterfaceStyle, .light)
    XCTAssertEqual(messenger.write(.system)?.first, 0)
    XCTAssertEqual(window.overrideUserInterfaceStyle, .unspecified)
  }

  func testThemeFileUsesCompleteProtectionAndBackupExclusion() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("theme-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: path) }
    let store = IOSVaultPresentationStore(directory: path)
    let preference = AppThemePreferences { store }
    let messenger = ThemeTestMessenger()
    preference.bind(messenger: messenger)
    XCTAssertEqual(messenger.write(.dark)?.first, 0)
    XCTAssertEqual(try store.readAppTheme(), .dark)
    let file = path.appendingPathComponent("app-theme.v1")
    XCTAssertEqual(try Data(contentsOf: file), Data([1, 2]))
    #if targetEnvironment(simulator)
    let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
    let referenceProtection = (attributes[.protectionKey] as? FileProtectionType)?.rawValue
      ?? (attributes[.protectionKey] as? String)
    print("THEME_PROTECTION_MEASUREMENT protection=\(String(describing: referenceProtection))")
    #endif
    for target in [path, file] {
      XCTAssertEqual(try target.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
      let attributes = try FileManager.default.attributesOfItem(atPath: target.path)
      let protection = (attributes[.protectionKey] as? FileProtectionType)?.rawValue
        ?? (attributes[.protectionKey] as? String)
      #if targetEnvironment(simulator)
      #else
      XCTAssertEqual(protection, FileProtectionType.complete.rawValue)
      #endif
      let permissions = try XCTUnwrap(attributes[.posixPermissions] as? NSNumber).intValue
      XCTAssertEqual(permissions & 0o777, target == path ? 0o700 : 0o600)
    }
  }

  func testCorruptStorageIsReportedWhileANewWindowUsesSystem() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("theme-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: path) }
    let store = IOSVaultPresentationStore(directory: path)
    try store.writeAppTheme(.dark)
    let preference = AppThemePreferences { store }
    let messenger = ThemeTestMessenger()
    preference.bind(messenger: messenger)
    for bad in [Data(), Data([1]), Data([2, 0]), Data([1, 3]), Data([1, 0, 0])] {
      try bad.write(to: path.appendingPathComponent("app-theme.v1"))
      XCTAssertThrowsError(try store.readAppTheme())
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
    let preference = AppThemePreferences { IOSVaultPresentationStore(directory: path) }
    let window = UIWindow()
    preference.register(window)
    let messenger = ThemeTestMessenger()
    preference.bind(messenger: messenger)
    XCTAssertEqual(messenger.call("appAppearanceWrite", arguments: ["version": 1, "theme": "dark"])?.first, 1)
    XCTAssertEqual(window.overrideUserInterfaceStyle, .unspecified)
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
  func send(_ method: String, arguments: Any, reply: @escaping FlutterBinaryReply) {
    let codec = FlutterStandardMethodCodec.sharedInstance()
    handler?(codec.encode(FlutterMethodCall(methodName: method, arguments: arguments)), reply)
  }
  func write(_ theme: AppTheme) -> Data? {
    call("appAppearanceWrite", arguments: ["version": 1, "theme": theme.rawValue])
  }
  func call(_ method: String, arguments: Any) -> Data? {
    let done = XCTestExpectation(description: method)
    var response: Data?
    send(method, arguments: arguments) {
      XCTAssertTrue(Thread.isMainThread)
      response = $0
      done.fulfill()
    }
    XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: 3), .completed)
    return response
  }
}
