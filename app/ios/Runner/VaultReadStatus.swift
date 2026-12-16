/// Status meanings depend on which native operation produced them.
/// Only an explicit zero succeeds for preparation. A missing result fails closed.
enum IOSVaultReadStatus {
  static func networkEntry(_ status: UInt32) -> IOSVaultFailure? {
    switch status {
    case 0: return nil
    case 2, 6, 15: return .cancelled
    case 4: return .busy
    case 5: return .expired
    case 11: return .networkMismatch
    case 9: return .storage
    case 1: return .custodyCorrupt
    default: return .native
    }
  }

  static func viewingInstall(_ status: UInt32?) -> IOSVaultFailure? {
    switch status {
    case 0?: return nil
    case 2?: return .cancelled
    case 5?: return .expired
    case 11?: return .networkMismatch
    case 9?: return .storage
    case 14?, 15?: return .unavailable
    default: return .native
    }
  }

  static func passphrase(_ status: UInt32?) -> IOSVaultFailure? {
    switch status {
    case 0?: return nil
    case 2?: return .cancelled
    case 3?: return .custodyCorrupt
    case 5?: return .expired
    case 7?, 14?, 15?: return .unavailable
    case 11?: return .networkMismatch
    default: return .native
    }
  }

  static func signingFailure(_ status: UInt32) -> IOSVaultFailure {
    switch status {
    case 3: return .custodyCorrupt
    case 5: return .expired
    case 11: return .networkMismatch
    case 21: return .oneTimeAddressVerificationDisabled
    case 22: return .unsupportedRequest
    case 23: return .unsupportedVersion
    default: return IOSVaultFailure.ownerFailure(status) ?? .native
    }
  }

  static func accountDisplayFailure(_ status: UInt32) -> IOSVaultFailure {
    // 3 is another vault's record or a changed selection, never corrupt custody.
    switch status {
    case 4: return .busy
    case 7, 14, 15: return .unavailable
    case 11: return .networkMismatch
    default: return IOSVaultFailure.ownerFailure(status) ?? .native
    }
  }
}
