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

enum IOSWalletSettingsChange {
  case biometrics
  case signing(IOSSigningAuthorizationPolicy)

  var policy: IOSSigningAuthorizationPolicy? {
    if case .signing(let policy) = self { return policy }
    return nil
  }

  init?(_ call: FlutterMethodCall, result: FlutterResult) {
    switch call.method {
    case "configureVaultSigningSettings":
      guard let policy = IOSSigningAuthorizationPolicy.request(call.arguments) else {
        result(NativeBridge.flutterError(code: "invalid_argument", message: "Invalid signing setting."))
        return nil
      }
      self = .signing(policy)
    case "configureVaultBiometrics":
      guard call.arguments == nil else {
        result(NativeBridge.flutterError(code: "invalid_argument", message: "Biometric settings take no arguments."))
        return nil
      }
      self = .biometrics
    default:
      result(FlutterMethodNotImplemented)
      return nil
    }
  }

  struct Admission {
    let identity: IOSWalletCredentialIdentity
    let session: IOSWalletSelectionSession
    let lifetime: NativeBridge.WalletAuthorizationDeadline
    let direct: (owner: IOSVaultStorageGate.Owner, use: IOSVaultStorageGate.Use)?
  }

  /// A toggle starts its deadline at admission. Signing changes acquire ownership
  /// and start the credential deadline later in the existing wallet attempt.
  func prepare(
    gate: IOSVaultStorageGate,
    selection: IOSWalletSettingsSelection,
    bind: (IOSVaultStorageGate.Owner) -> Bool,
    admitted: () -> Void,
    result: FlutterResult
  ) -> Admission? {
    let lifetime = NativeBridge.WalletAuthorizationDeadline()
    var direct: (owner: IOSVaultStorageGate.Owner, use: IOSVaultStorageGate.Use)?
    if case .biometrics = self {
      do {
        let owner = try gate.reserveOwner()
        do {
          let use = try owner.acquireUse()
          guard bind(owner) else { use.close(); throw IOSVaultFailure.busy }
          direct = (owner, use)
        } catch {
          owner.close()
          throw error
        }
        lifetime.beginBiometricSettings()
        admitted()
      } catch {
        result(NativeBridge.flutterError(failure: (error as? IOSVaultFailure) ?? .storage,
          message: "Biometric settings are unavailable now."))
        return nil
      }
    }
    do {
      let identity = try selection.selectedCredentialIdentity()
      let session = try selection.selectionSession()
      return Admission(identity: identity, session: session, lifetime: lifetime, direct: direct)
    } catch {
      direct?.use.close()
      direct?.owner.close()
      result(NativeBridge.flutterError(code: "vault_storage", message: "The selected vault is unavailable."))
      return nil
    }
  }
}
