import CoreFoundation
import Flutter
import UIKit

enum AppTheme: String, CaseIterable {
  case system, light, dark

  var storedValue: UInt8 {
    switch self {
    case .system: return 0
    case .light: return 1
    case .dark: return 2
    }
  }

  init?(storedValue: UInt8) {
    switch storedValue {
    case 0: self = .system
    case 1: self = .light
    case 2: self = .dark
    default: return nil
    }
  }

  var interfaceStyle: UIUserInterfaceStyle {
    switch self {
    case .system: return .unspecified
    case .light: return .light
    case .dark: return .dark
    }
  }
}

/// Public installation preferences; no wallet, session, log or Rust dependency.
final class AppThemePreferences {
  static let shared = AppThemePreferences()
  /// The longest the first window may wait for the stored theme. Cosmetic
  /// storage must not hold the launch frame, so a slower read starts in System.
  static let launchReadBudget = DispatchTimeInterval.milliseconds(50)
  private let storage = DispatchQueue(label: "com.keplr.vizor.vault.app-appearance")
  private let makeStore: () -> IOSVaultPresentationStore
  private let windows = NSHashTable<UIWindow>.weakObjects()
  /// Nil until a read or a confirmed selection supplies the theme.
  private var snapshot: AppTheme?
  private var channel: FlutterMethodChannel?

  init(makeStore: @escaping () -> IOSVaultPresentationStore = IOSVaultPresentationStore.forApp) {
    self.makeStore = makeStore
  }

  func register(_ window: UIWindow) {
    precondition(Thread.isMainThread)
    windows.add(window)
    if snapshot == nil { snapshot = launchTheme() }
    window.overrideUserInterfaceStyle = (snapshot ?? .system).interfaceStyle
  }

  /// Reads the stored theme before the window's first frame. Waiting for
  /// Flutter to ask would paint the privacy cover in the system palette and
  /// flip it while it is on screen. Only the palette depends on this read: the
  /// ticketed channel read still reports the theme to Flutter.
  private func launchTheme() -> AppTheme? {
    var stored: AppTheme?
    let read = DispatchWorkItem(qos: .userInteractive, flags: .enforceQoS) { [makeStore] in
      let store = makeStore()
      stored = try? store.readAppTheme()
      // The capture notice can be drawn before Flutter asks for anything.
      if let language = try? store.appLanguage() { AppLanguageChoice.current = language }
    }
    storage.async(execute: read)
    guard read.wait(timeout: .now() + Self.launchReadBudget) == .success else {
      read.cancel()
      return nil
    }
    return stored
  }

  func unregister(_ window: UIWindow) {
    precondition(Thread.isMainThread)
    windows.remove(window)
  }

  private static func unavailable() -> FlutterError {
    FlutterError(code: "app_appearance_unavailable", message: "Theme is unavailable.", details: nil)
  }

  private static func access(_ store: IOSVaultPresentationStore, writing theme: AppTheme?)
    -> (observed: AppTheme?, succeeded: Bool) {
    do {
      guard let theme else { return (try store.readAppTheme(), true) }
      // writeAppTheme verifies the bytes by reading them back.
      try store.writeAppTheme(theme)
      return (theme, true)
    } catch {
      // A rename may have committed even though sync or readback failed.
      return (theme == nil ? nil : try? store.readAppTheme(), false)
    }
  }

  func bind(messenger: FlutterBinaryMessenger) {
    precondition(Thread.isMainThread)
    channel?.setMethodCallHandler(nil)
    let methods = FlutterMethodChannel(
      name: "com.keplr.vizor.vault/app_appearance", binaryMessenger: messenger)
    channel = methods
    methods.setMethodCallHandler { [weak self, weak methods] call, result in
      guard let self, let methods, self.channel === methods else {
        result(AppThemePreferences.unavailable()); return
      }
      if call.method == "appLanguageRead" || call.method == "appLanguageWrite" {
        self.languagePreference(call, channel: methods, result: result)
        return
      }
      let marker = call.method == "pinShuffleSetupRead" || call.method == "pinShuffleSetupComplete"
      if marker || call.method == "pinShuffleRead" || call.method == "pinShuffleWrite" {
        let write = call.method == "pinShuffleWrite"
        guard let map = call.arguments as? [String: Any],
              Set(map.keys) == (write ? ["version", "enabled"] : ["version"]),
              let version = map["version"] as? NSNumber,
              CFGetTypeID(version) != CFBooleanGetTypeID(), !CFNumberIsFloatType(version),
              version.intValue == 1,
              !write || (map["enabled"] as? NSNumber).map({ CFGetTypeID($0) == CFBooleanGetTypeID() }) == true
        else {
          result(FlutterError(code: "invalid_argument", message: "Invalid keypad preference.", details: nil))
          return
        }
        let value = call.method == "pinShuffleSetupComplete" ? true : map["enabled"] as? Bool
        self.storage.async { [weak self, weak methods] in
          let observed = try? self?.makeStore().pinShuffle(writing: value, setupMarker: marker)
          DispatchQueue.main.async { [weak self, weak methods] in
            guard let self, let methods, self.channel === methods, let observed else {
              result(AppThemePreferences.unavailable()); return
            }
            result(["version": 1, "enabled": observed])
          }
        }
        return
      }
      let bootstrap = call.method == "bootstrapPublicState"
      guard bootstrap || call.method == "appAppearanceRead" || call.method == "appAppearanceWrite" else {
        if call.method == "vaultKeyboardRead" || call.method == "vaultKeyboardWrite" {
          self.keyboardPreference(call, channel: methods, result: result)
        } else {
          result(FlutterMethodNotImplemented)
        }
        return
      }
      let write = call.method == "appAppearanceWrite"
      guard let map = call.arguments as? [String: Any],
            Set(map.keys) == (write ? ["version", "theme"] : ["version"]),
            let version = map["version"] as? NSNumber,
            CFGetTypeID(version) != CFBooleanGetTypeID(),
            !CFNumberIsFloatType(version), version.intValue == 1 else {
        result(FlutterError(code: "invalid_argument", message: "Invalid theme request.", details: nil)); return
      }
      let theme = (map["theme"] as? String).flatMap(AppTheme.init(rawValue:))
      guard !write || theme != nil else {
        result(FlutterError(code: "invalid_argument", message: "Invalid theme request.", details: nil)); return
      }
      self.perform(theme, channel: methods, bootstrap: bootstrap, result: result)
    }
  }

  private func keyboardPreference(_ call: FlutterMethodCall, channel methods: FlutterMethodChannel,
                                  result: @escaping FlutterResult) {
    let write = call.method == "vaultKeyboardWrite"
    guard let map = call.arguments as? [String: Any],
          Set(map.keys) == (write ? ["version", "enabled"] : ["version"]),
          let version = map["version"] as? NSNumber,
          CFGetTypeID(version) != CFBooleanGetTypeID(), !CFNumberIsFloatType(version),
          version.int64Value == 1,
          !write || (map["enabled"] as? NSNumber).map({ CFGetTypeID($0) == CFBooleanGetTypeID() }) == true
    else {
      result(FlutterError(code: "invalid_argument", message: "Invalid keyboard preference.", details: nil))
      return
    }
    let value = map["enabled"] as? Bool
    self.storage.async { [weak self, weak methods, makeStore] in
      let observed = try? makeStore().vaultKeyboard(writing: value)
      DispatchQueue.main.async { [weak self, weak methods] in
        guard let self, let methods, self.channel === methods, let observed else {
          result(AppThemePreferences.unavailable()); return
        }
        result(["version": 1, "enabled": observed])
      }
    }
  }

  private func languagePreference(_ call: FlutterMethodCall, channel methods: FlutterMethodChannel,
                                  result: @escaping FlutterResult) {
    let write = call.method == "appLanguageWrite"
    let map = call.arguments as? [String: Any]
    let choice = (map?["language"] as? String).flatMap(AppLanguageChoice.init(rawValue:))
    guard let map, Set(map.keys) == (write ? ["version", "language"] : ["version"]),
          let version = map["version"] as? NSNumber,
          CFGetTypeID(version) != CFBooleanGetTypeID(), !CFNumberIsFloatType(version),
          version.int64Value == 1, !write || choice != nil
    else {
      result(FlutterError(code: "invalid_argument", message: "Invalid language request.", details: nil))
      return
    }
    storage.async { [weak self, weak methods, makeStore] in
      let observed = try? makeStore().appLanguage(writing: choice)
      if let observed { AppLanguageChoice.current = observed }
      DispatchQueue.main.async { [weak self, weak methods] in
        guard let self, let methods, self.channel === methods, let observed else {
          result(AppThemePreferences.unavailable()); return
        }
        result(["version": 1, "language": observed.rawValue])
      }
    }
  }

  private func perform(_ theme: AppTheme?, channel methods: FlutterMethodChannel, bootstrap: Bool,
                       result: @escaping FlutterResult) {
    let ticket = vault_appearance_begin(IOSMonotonicClock.milliseconds())
    guard ticket.status == 0, ticket.ticket != 0 else {
      result(AppThemePreferences.unavailable())
      return
    }
    let requestTicket = ticket.ticket
    storage.async { [weak self, weak methods, makeStore] in
      let store = makeStore()
      let outcome = AppThemePreferences.access(store, writing: theme)
      let shuffle = bootstrap ? try? store.pinShuffle(writing: nil, setupMarker: false) : nil
      let marker = bootstrap ? try? store.pinShuffle(writing: nil, setupMarker: true) : nil
      let keyboard = bootstrap ? try? store.vaultKeyboard(writing: nil) : nil
      let language = bootstrap ? try? store.appLanguage() : nil
      if let language { AppLanguageChoice.current = language }
      let workStatus = outcome.succeeded ? VAULT_APPEARANCE_WORK_OK : VAULT_APPEARANCE_WORK_FAILED
      let themeValue = outcome.observed.map { UInt32($0.storedValue) } ?? UInt32.max
      DispatchQueue.main.async { [weak self, weak methods] in
        guard let self, let methods, self.channel === methods else {
          _ = vault_appearance_finish(requestTicket, VAULT_APPEARANCE_WORK_UNAVAILABLE, UInt32.max,
                                      IOSMonotonicClock.milliseconds())
          result(AppThemePreferences.unavailable())
          return
        }
        let verdict = vault_appearance_finish(requestTicket, workStatus, themeValue,
                                              IOSMonotonicClock.milliseconds())
        guard verdict.status == 0, verdict.apply == 1,
              let observed = AppTheme(storedValue: UInt8(verdict.theme)) else {
          result(AppThemePreferences.unavailable())
          return
        }
        self.snapshot = observed
        for window in self.windows.allObjects {
          window.overrideUserInterfaceStyle = observed.interfaceStyle
        }
        var reply: [String: Any] = ["version": 1, "theme": observed.rawValue]
        if let shuffle { reply["pinShuffle"] = shuffle }
        if let marker { reply["setupComplete"] = marker }
        if let keyboard { reply["vaultKeyboard"] = keyboard }
        if let language { reply["language"] = language.rawValue }
        result(reply)
      }
    }
  }
}
