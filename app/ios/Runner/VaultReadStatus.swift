/// Only an explicit zero succeeds. A missing protected result fails closed.
enum IOSVaultReadStatus {
  static func networkEntry(_ status: UInt32) -> IOSVaultFailure? {
    status == 0 ? nil : VaultNativeStatusTable.networkEntryFailure(status)
  }

  static func viewingInstall(_ status: UInt32?) -> IOSVaultFailure? {
    guard let status else { return .native }
    return status == 0 ? nil : VaultNativeStatusTable.viewingInstallFailure(status)
  }

  static func passphrase(_ status: UInt32?) -> IOSVaultFailure? {
    guard let status else { return .native }
    return status == 0 ? nil : VaultNativeStatusTable.passphrasePrepareFailure(status)
  }

  static func signingFailure(_ status: UInt32) -> IOSVaultFailure {
    VaultNativeStatusTable.roundFinishFailure(status)
  }

  static func accountDisplayFailure(_ status: UInt32) -> IOSVaultFailure {
    VaultNativeStatusTable.pqDisplayFailure(status)
  }
}
