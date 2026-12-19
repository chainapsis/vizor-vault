import Flutter
import Foundation

protocol IOSWalletSettingsSelection {
  func selectedCredentialIdentity() throws -> IOSWalletCredentialIdentity
  func selectionSession() throws -> IOSWalletSelectionSession
}

extension IOSMultiWalletStore: IOSWalletSettingsSelection {}

enum IOSWalletSettingsChannel {
  static func read(
    _ call: FlutterMethodCall,
    selection: IOSWalletSettingsSelection,
    available: () -> Bool,
    enabled: (IOSWalletCredentialIdentity) throws -> Bool = { try IOSVaultBiometrics.shared.isEnabled($0) },
    signing: (IOSWalletCredentialIdentity) throws -> (policy: IOSSigningAuthorizationPolicy, biometricEnabled: Bool)
      = { try IOSVaultBiometrics.shared.signingSettings($0) },
    result: FlutterResult
  ) {
    let isSigning = call.method == "readVaultSigningSettings"
    guard isSigning || call.method == "readVaultUnlockSettings" else {
      result(FlutterMethodNotImplemented)
      return
    }
    guard call.arguments == nil, available() else {
      result(NativeBridge.flutterError(code: "vault_busy", message: isSigning
        ? "Signing settings are unavailable now." : "Unlock settings are unavailable now."))
      return
    }
    do {
      // Signing also pins the selection session. Unlock only pins credential identity.
      let session = isSigning ? try selection.selectionSession() : nil
      let identity = try selection.selectedCredentialIdentity()
      let biometricEnabled: Bool
      let policy: IOSSigningAuthorizationPolicy?
      if let session {
        let settings = try signing(identity)
        guard try selection.selectionSession() == session else { throw IOSVaultFailure.cancelled }
        biometricEnabled = settings.biometricEnabled
        policy = settings.policy
      } else {
        biometricEnabled = try enabled(identity)
        policy = nil
      }
      guard try selection.selectedCredentialIdentity() == identity else { throw IOSVaultFailure.cancelled }
      var reply: [String: Any] = [
        "version": 1,
        "method": identity.method == .pin ? "pin" : "password",
        "biometricName": IOSVaultBiometrics.displayName(),
        "biometricEnabled": biometricEnabled,
        "biometricAvailable": IOSVaultBiometrics.isAvailable()
      ]
      if let policy { reply["policy"] = policy.wireValue }
      result(reply)
    } catch {
      if isSigning {
        result(NativeBridge.flutterError(failure: (error as? IOSVaultFailure) ?? .storage,
          message: "Signing settings could not be read."))
      } else {
        result(NativeBridge.flutterError(code: "vault_unavailable", message: "The selected vault is unavailable."))
      }
    }
  }
}
