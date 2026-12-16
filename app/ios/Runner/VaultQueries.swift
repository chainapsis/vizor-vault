import Foundation
import LocalAuthentication
import Security

enum IOSVaultQueries {
  static let payloadBytes = 80

  #if DEBUG
  /// The bound policy marker for this namespace’s network.
  static var policyMarker: Data { IOSVaultIdentity.bound.marker }

  /// The bound identity for this namespace’s network.
  static func identity() -> [String: Any] { identity(.bound) }

  static func identity(_ value: IOSVaultIdentity) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: value.service,
      kSecAttrAccount as String: value.account,
      kSecAttrSynchronizable as String: false,
      kSecUseDataProtectionKeychain as String: true,
    ]
  }

  /// Current custody is usable only through the device passcode.
  static func addition(_ value: CFData, context: LAContext,
                       identity target: IOSVaultIdentity = .bound) -> CFDictionary? {
    guard let access = SecAccessControlCreateWithFlags(
      nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .devicePasscode, nil
    ) else { return nil }
    var query = identity(target)
    query[kSecAttrAccessControl as String] = access
    query[kSecAttrGeneric as String] = target.marker
    query[kSecValueData as String] = value
    query[kSecUseAuthenticationContext as String] = context
    return query as CFDictionary
  }

  static func retrieval(context: LAContext, identity target: IOSVaultIdentity = .bound) -> CFDictionary {
    var query = identity(target)
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    query[kSecReturnData as String] = true
    query[kSecReturnAttributes as String] = true
    query[kSecUseAuthenticationContext as String] = context
    return query as CFDictionary
  }

  static func inventory(context: LAContext, identity target: IOSVaultIdentity = .bound) -> CFDictionary {
    var query = identity(target)
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    query[kSecReturnAttributes as String] = true
    query[kSecUseAuthenticationContext as String] = context
    return query as CFDictionary
  }

  static func removal(context: LAContext, identity target: IOSVaultIdentity = .bound) -> CFDictionary {
    var query = identity(target)
    query[kSecUseAuthenticationContext as String] = context
    return query as CFDictionary
  }

  /// Noninteractive existence only. An item that needs authentication for
  /// attributes still exists; unknown provider results are never absence.
  static func exists(_ keychain: IOSVaultKeychain, _ target: IOSVaultIdentity) throws -> Bool {
    let context = LAContext()
    context.interactionNotAllowed = true
    context.touchIDAuthenticationAllowableReuseDuration = 0
    defer { context.invalidate() }
    switch keychain.copy(inventory(context: context, identity: target)).0 {
    case errSecItemNotFound: return false
    case errSecSuccess, errSecInteractionNotAllowed: return true
    default: throw IOSVaultFailure.unavailable
    }
  }

  /// Public presence only. Authentication-required attributes still prove the
  /// fixed identity exists; an unknown provider result is never absence.
  static func presentIdentities(_ keychain: IOSVaultKeychain, network: IOSVaultNetwork = .mainnet,
                                diagnostics: IOSRetirementDiagnosticTrace? = nil) throws -> Set<IOSVaultIdentity> {
    var present: Set<IOSVaultIdentity> = []
    for identity in IOSVaultIdentity.known {
      let context = LAContext()
      context.interactionNotAllowed = true
      context.touchIDAuthenticationAllowableReuseDuration = 0
      defer { context.invalidate() }
      let status = keychain.copy(inventory(context: context, identity: identity)).0
      switch status {
      case errSecItemNotFound: continue
      case errSecSuccess, errSecInteractionNotAllowed: present.insert(identity)
      default: diagnostics?.fail(.keychainPresence, osStatus: status); throw IOSVaultFailure.unavailable
      }
    }
    return present
  }
  #endif
}
