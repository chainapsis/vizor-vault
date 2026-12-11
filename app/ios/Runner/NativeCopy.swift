import Foundation

/// User-visible copy owned by the native iOS surfaces.
///
/// Keep secret values, protocol identifiers, diagnostics, and channel errors
/// out of this catalog. Template arguments are bounded public presentation
/// values only.
enum IOSNativeCopy {
  private static func text(_ key: String) -> String {
    Bundle.main.localizedString(forKey: key, value: nil, table: "Localizable")
  }

  private static func format(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: text(key), arguments: arguments)
  }

  static func walletPINNumberedWalletName(_ number: Int) -> String {
    format("native_multi_wallet_numbered_wallet", number)
  }

  static var wroteAllRecoveryWords: String { text("native_recovery_write_done") }
  static var protectingVault: String { text("native_recovery_protecting_title") }
}
