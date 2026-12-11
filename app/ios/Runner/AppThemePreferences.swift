import CoreFoundation
import Flutter
import UIKit

enum AppTheme: String, CaseIterable {
  case system, light, dark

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
  static let key = "vizor.app.appearance"
  private let defaults: UserDefaults
  private let windows = NSHashTable<UIWindow>.weakObjects()
  private var channel: FlutterMethodChannel?

  init(defaults: UserDefaults = .standard) { self.defaults = defaults }

  func read() -> AppTheme {
    defaults.string(forKey: Self.key).flatMap(AppTheme.init(rawValue:)) ?? .system
  }

  @discardableResult
  func write(_ theme: AppTheme) -> AppTheme {
    precondition(Thread.isMainThread)
    defaults.set(theme.rawValue, forKey: Self.key)
    let observed = read()
    for window in windows.allObjects { window.overrideUserInterfaceStyle = observed.interfaceStyle }
    return observed
  }

  func register(_ window: UIWindow) {
    precondition(Thread.isMainThread)
    windows.add(window)
    window.overrideUserInterfaceStyle = read().interfaceStyle
  }

  func bind(messenger: FlutterBinaryMessenger) {
    precondition(Thread.isMainThread)
    channel?.setMethodCallHandler(nil)
    let methods = FlutterMethodChannel(
      name: "com.keplr.vizor.vault/app_appearance", binaryMessenger: messenger)
    channel = methods
    methods.setMethodCallHandler { [weak self, weak methods] call, result in
      guard let self, let methods, self.channel === methods else {
        result(FlutterError(code: "app_appearance_unavailable", message: "Theme is unavailable.", details: nil)); return
      }
      guard call.method == "appAppearanceRead" || call.method == "appAppearanceWrite" else {
        result(FlutterMethodNotImplemented); return
      }
      let write = call.method == "appAppearanceWrite"
      guard let map = call.arguments as? [String: Any],
            Set(map.keys) == (write ? ["version", "theme"] : ["version"]),
            let version = map["version"] as? NSNumber,
            CFGetTypeID(version) != CFBooleanGetTypeID(),
            !CFNumberIsFloatType(version), version.intValue == 1 else {
        result(FlutterError(code: "invalid_argument", message: "Invalid theme request.", details: nil)); return
      }
      let observed: AppTheme
      if write {
        guard let value = map["theme"] as? String, let theme = AppTheme(rawValue: value) else {
          result(FlutterError(code: "invalid_argument", message: "Invalid theme request.", details: nil)); return
        }
        observed = self.write(theme)
      } else { observed = self.read() }
      result(["version": 1, "theme": observed.rawValue])
    }
  }
}
