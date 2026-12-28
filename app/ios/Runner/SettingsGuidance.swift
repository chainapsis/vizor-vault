import Flutter
import Foundation
import LocalAuthentication
import UIKit

/// Configuration advice only. No credential prompt or custody grant is created.
enum IOSScreenLockAdvice {
  static func response(available: Bool, error: NSError?) -> [String: Any] {
    let state: String
    if available { state = "set" }
    else if error?.domain == LAError.errorDomain && error?.code == LAError.passcodeNotSet.rawValue {
      state = "notSet"
    } else { state = "unknown" }
    return ["version": 1, "state": state]
  }

  static func read() -> [String: Any] {
    let context = LAContext()
    defer { context.invalidate() }
    var error: NSError?
    let available = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    return response(available: available, error: error)
  }
}

/// UI-only launcher. It accepts no caller URL, package, permission or custody command.
enum IOSApplicationSettingsLauncher {
  static let failureCode = "application_settings_unavailable"

  @discardableResult
  static func route(_ call: FlutterMethodCall,
                    open: (URL, @escaping (Bool) -> Void) -> Void,
                    result: @escaping FlutterResult) -> Bool {
    guard call.method == "openApplicationSettings" else { return false }
    precondition(Thread.isMainThread)
    func unavailable() {
      result(FlutterError(code: failureCode, message: "App settings could not be opened.", details: nil))
    }
    guard IOSPresentationRequest.read(call.arguments),
          let url = URL(string: UIApplication.openSettingsURLString) else {
      unavailable(); return true
    }
    open(url) { opened in
      if opened { result(nil) } else { unavailable() }
    }
    return true
  }
}
