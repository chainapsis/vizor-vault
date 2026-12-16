import Flutter
import Foundation

extension NativeBridge {
  static func multiWalletChannelCode(_ failure: IOSVaultFailure) -> String {
    failure == .resourceLimit ? "vault_wallet_full" : failure.channelCode
  }

  static func biometricSettingsResponse(
    _ configured: Result<Void, IOSVaultFailure>,
    settingsUse: IOSVaultStorageGate.Use? = nil
  ) -> Any {
    switch configured {
    case .success:
      return ["version": 1, "status": "configured"]
    case .failure(.cancelled):
      return ["version": 1, "status": "cancelled"]
    case .failure(.storage):
      settingsUse?.block()
      return flutterError(
        code: "vault_storage", message: "Biometric settings could not be changed.")
    case .failure(let failure):
      return flutterError(
        failure: failure, message: "Biometric settings could not be changed.")
    }
  }

  static func experimentalResponse(
    _ value: Result<Bool, IOSPresentationFailure>, _ preference: IOSExperimentalPreference
  ) -> Any {
    switch value {
    case .success(let enabled): return ["version": 1, "enabled": enabled]
    case .failure(.busy):
      return flutterError(code: "vault_busy", message: "Finish the current task before changing this setting.")
    case .failure:
      return flutterError(code: preference.unavailableCode,
                          message: "The experimental setting could not be saved or checked.")
    }
  }

  static func wordDisplayFailure(_ reason: String) -> IOSVaultFailure {
    switch reason {
    case "exposure": .recoveryScreenshotExposure
    case "capture": .screenCaptureActive
    case "expired": .expired
    case "cancelled": .cancelled
    default: .recoveryInterrupted
    }
  }

  static func flutterError(code: String, message: String,
                                   diagnostic: [String: Any]? = nil) -> FlutterError {
    FlutterError(code: code, message: message, details: diagnostic)
  }

  static func flutterError(failure: IOSVaultFailure, message: String,
                                   diagnostic: [String: Any]? = nil) -> FlutterError {
    guard let status = failure.nativeStatus else {
      return flutterError(code: failure.channelCode, message: message, diagnostic: diagnostic)
    }
    var details: [String: Any] = ["nativeStatus": status]
    if let diagnostic { details["diagnostic"] = diagnostic }
    return FlutterError(code: "vault_native_status", message: message, details: details)
  }

  static func sharedSpendError(
    id: String, code: String, diagnostic: [String: Any]? = nil
  ) -> [String: Any] {
    var value: [String: Any] = [
      "version": 1, "kind": "sharedSpend", "id": id,
      "phase": "error", "result": ["code": code],
    ]
    if let diagnostic {
      value["result"] = ["code": code, "diagnostic": diagnostic]
    }
    return value
  }

  static func sharedSpendError(
    id: String, failure: IOSVaultFailure, diagnostic: [String: Any]? = nil
  ) -> [String: Any] {
    if failure.nativeStatus != nil {
      var result = failure.signingErrorResult
      if let diagnostic { result["diagnostic"] = diagnostic }
      return ["version": 1, "kind": "sharedSpend", "id": id, "phase": "error", "result": result]
    }
    let channelCode = failure.channelCode
    return sharedSpendError(
      id: id,
      code: channelCode.hasPrefix("vault_") ? String(channelCode.dropFirst(6)) : channelCode,
      diagnostic: diagnostic
    )
  }

  static func inactiveFlutterError() -> FlutterError {
    flutterError(
      code: "app_inactive",
      message: "Native calls are unavailable while the app is inactive."
    )
  }
}
