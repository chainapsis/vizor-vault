import Foundation

/// User-visible copy owned by the native iOS surfaces.
///
/// Keep secret values, protocol identifiers, diagnostics, and channel errors
/// out of this catalog. Template arguments are bounded public presentation
/// values only.
enum IOSNativeCopy {
  private static func text(_ key: String) -> String {
    text(key, in: AppLanguageChoice.shown)
  }

  /// The main bundle alone would answer in iOS's choice, not the app's.
  static func text(_ key: String, in language: AppLanguage) -> String {
    let localized = Bundle.main.path(forResource: language.rawValue, ofType: "lproj").flatMap(Bundle.init(path:))
    return (localized ?? .main).localizedString(forKey: key, value: nil, table: "Localizable")
  }

  private static func format(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: text(key), arguments: arguments)
  }

  static func walletPINNumberedWalletName(_ number: Int) -> String {
    format("native_multi_wallet_numbered_wallet", number)
  }

  static var biometricReason: String { text("native_biometric_reason") }
  static var biometricEnableReason: String { text("native_biometric_enable_reason") }
  static var biometricDisableReason: String { text("native_biometric_disable_reason") }
  static var screenHiddenTitle: String { text("native_screen_hidden_title") }
  static var screenHiddenDetail: String { text("native_screen_hidden_detail") }

  /// `name` is IOSVaultBiometrics' English wire value, never shown as it is.
  static func biometricEnableNamed(_ name: String) -> String {
    let shown: String
    switch name {
    case "Face ID": shown = text("native_biometric_face_id")
    case "Touch ID": shown = text("native_biometric_touch_id")
    case "Biometrics": shown = text("native_biometric_generic")
    default: shown = name
    }
    return format("native_biometric_enable_named", shown)
  }

  static var wroteAllRecoveryWords: String { text("native_recovery_write_done") }
  static var protectingVault: String { text("native_recovery_protecting_title") }
}
