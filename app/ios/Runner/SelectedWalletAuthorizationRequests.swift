import Foundation

enum IOSSelectedReauthorizationPurpose: UInt8 {
  case ordinarySign = 1
  case sharedSpendFinish = 2
  case signingRoundFinish = 3
  case phrase = 4
  /// The Quantum storage keys of the account QR require a fresh protected read.
  case pqAccountQr = 6

  func intent(token: VaultNativeToken) -> Data {
    IOSWalletBytes.tokenData(token, prefix: rawValue)
  }
}

struct IOSSelectedReauthorizationRequest {
  let purpose: IOSSelectedReauthorizationPurpose
  let intent: Data
  let displayDetail: [String: Any]?
  let deadline: TimeInterval?
}

enum IOSSelectedWalletVerificationPurpose: UInt8 { case account = 8, networkSwitch = 9 }

struct IOSSelectedWalletVerificationRequest {
  let lease: Data
  let deadline: TimeInterval
  let isCurrent: () -> Bool
  let purpose: IOSSelectedWalletVerificationPurpose
  init(lease: Data, deadline: TimeInterval, isCurrent: @escaping () -> Bool,
       purpose: IOSSelectedWalletVerificationPurpose = .account) {
    self.lease = lease; self.deadline = deadline; self.isCurrent = isCurrent; self.purpose = purpose
  }
}
