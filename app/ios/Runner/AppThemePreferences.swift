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
  private let store: IOSVaultPresentationStore
  private let windows = NSHashTable<UIWindow>.weakObjects()
  private var channel: FlutterMethodChannel?

  init(store: IOSVaultPresentationStore = .forApp()) { self.store = store }

  func read() throws -> AppTheme {
    precondition(Thread.isMainThread)
    let observed = try store.readAppTheme()
    for window in windows.allObjects { window.overrideUserInterfaceStyle = observed.interfaceStyle }
    return observed
  }

  @discardableResult
  func write(_ theme: AppTheme) throws -> AppTheme {
    precondition(Thread.isMainThread)
    do {
      try store.writeAppTheme(theme)
      return try read()
    } catch {
      // Rename can commit before sync/readback fails. Apply only an observed
      // stored value, while preserving the original unsuccessful-write reply.
      _ = try? read()
      throw error
    }
  }

  func register(_ window: UIWindow) {
    precondition(Thread.isMainThread)
    windows.add(window)
    window.overrideUserInterfaceStyle = ((try? read()) ?? .system).interfaceStyle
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
      do {
        let observed: AppTheme
        if write {
          guard let value = map["theme"] as? String, let theme = AppTheme(rawValue: value) else {
            result(FlutterError(code: "invalid_argument", message: "Invalid theme request.", details: nil)); return
          }
          observed = try self.write(theme)
        } else { observed = try self.read() }
        result(["version": 1, "theme": observed.rawValue])
      } catch {
        result(FlutterError(code: "app_appearance_unavailable", message: "Theme is unavailable.", details: nil))
      }
    }
  }
}
