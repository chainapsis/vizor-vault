import Foundation

extension IOSSelectedReauthorizationPurpose {
  func intent(token: VaultNativeToken) -> Data {
    IOSWalletBytes.tokenData(token, prefix: rawValue)
  }
}

struct IOSSelectedReauthorizationRequest {
  let purpose: IOSSelectedReauthorizationPurpose
  let intent: Data
  let deadline: TimeInterval?
}

enum IOSSelectedWalletVerificationPurpose: UInt8 { case account = 8, networkSwitch = 9 }

struct IOSSelectedWalletVerificationRequest {
  let lease: Data
  let deadline: TimeInterval?
  let isCurrent: () -> Bool
  let purpose: IOSSelectedWalletVerificationPurpose
  init(lease: Data, deadline: TimeInterval?, isCurrent: @escaping () -> Bool,
       purpose: IOSSelectedWalletVerificationPurpose = .account) {
    self.lease = lease; self.deadline = deadline; self.isCurrent = isCurrent; self.purpose = purpose
  }
}
