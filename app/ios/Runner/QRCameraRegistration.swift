import Flutter
import UIKit

final class IOSQrCameraRegistration {
  static let permissionChannelName = "com.keplr.vizor.vault/camera"
  static let viewType = "com.keplr.vizor.vault/qr-camera"

  let viewFactory: IOSQrCameraViewFactory
  private let permissionChannel: FlutterMethodChannel

  init(messenger: FlutterBinaryMessenger, bridge: NativeBridge) {
    viewFactory = IOSQrCameraViewFactory(messenger: messenger, bridge: bridge)
    permissionChannel = FlutterMethodChannel(
      name: Self.permissionChannelName,
      binaryMessenger: messenger
    )
    permissionChannel.setMethodCallHandler { call, result in
      guard call.method == "permission" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard call.arguments == nil || call.arguments is NSNull else {
        result(FlutterError(code: "invalid_argument", message: "Invalid camera permission request.", details: nil))
        return
      }
      bridge.requestCameraPermission { code in
        switch code {
        case VAULT_LIFECYCLE_REPLY_PERMISSION_GRANTED: result(true)
        case VAULT_LIFECYCLE_REPLY_PERMISSION_DENIED: result(false)
        case VAULT_LIFECYCLE_REPLY_BUSY:
          result(FlutterError(code: "vault_busy", message: "Camera access could not be checked.", details: nil))
        case VAULT_LIFECYCLE_REPLY_INTERRUPTED:
          result(FlutterError(code: "camera_inactive", message: "Camera access could not be checked.", details: nil))
        default:
          result(FlutterError(code: "vault_unavailable", message: "Camera access could not be checked.", details: nil))
        }
      }
    }
  }
}

final class IOSQrCameraViewFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger
  private let bridge: NativeBridge

  init(messenger: FlutterBinaryMessenger, bridge: NativeBridge) {
    self.messenger = messenger
    self.bridge = bridge
    super.init()
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }

  func create(
    withFrame frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> FlutterPlatformView {
    IOSQrCameraPlatformView(
      frame: frame,
      viewId: viewId,
      arguments: args,
      messenger: messenger,
      bridge: bridge
    )
  }
}
