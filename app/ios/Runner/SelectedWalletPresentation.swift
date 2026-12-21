import Foundation

/// Resolves display-only selected-wallet reads without consulting the base
/// multi-wallet store while a passphrase-derived wallet is active. A missing
/// current context remains an explicit failure rather than an empty value.
enum IOSSelectedWalletPresentationRead {
  static func resolve<Value>(
    context: IOSAvatarContext?,
    loadBase: () throws -> Value
  ) throws -> Value? {
    guard let context else { throw IOSVaultFailure.unavailable }
    switch context.kind {
    case .base: return try loadBase()
    case .hidden: return nil
    }
  }
}

/// The Flutter contract represents the default account name as null. The
/// native wallet document stores that same state as an empty string.
enum IOSAccountNameChannelValue {
  static func encode(_ value: String?) -> Any {
    guard let value, !value.isEmpty else { return NSNull() }
    return value
  }
}
