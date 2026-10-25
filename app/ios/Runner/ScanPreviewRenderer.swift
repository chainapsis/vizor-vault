import AVFoundation
import UIKit

/// One opaque host backed by the exact capture session's preview layer.
/// Camera frames never enter app-owned sample buffers or copied images.
final class IOSQrPreviewView: UIView {
  override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

  private var previewLayer: AVCaptureVideoPreviewLayer {
    layer as! AVCaptureVideoPreviewLayer
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    isOpaque = true
    backgroundColor = .black
    accessibilityElementsHidden = true
    previewLayer.videoGravity = .resizeAspectFill
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func attach(_ session: AVCaptureSession) -> Bool {
    precondition(Thread.isMainThread)
    guard previewLayer.session == nil || previewLayer.session === session else { return false }
    previewLayer.session = session
    previewLayer.isHidden = false
    return true
  }

  /// The opaque host remains mounted while its child preview is concealed.
  func conceal() {
    precondition(Thread.isMainThread)
    previewLayer.isHidden = true
  }

  func reveal(session: AVCaptureSession) -> Bool {
    precondition(Thread.isMainThread)
    guard previewLayer.session === session else { return false }
    previewLayer.isHidden = false
    return true
  }

  func detach(_ session: AVCaptureSession) -> Bool {
    precondition(Thread.isMainThread)
    guard previewLayer.session === session else { return previewLayer.session == nil }
    previewLayer.isHidden = true
    previewLayer.session = nil
    return true
  }

  #if DEBUG
  var testSession: AVCaptureSession? { previewLayer.session }
  var testPreviewHidden: Bool { previewLayer.isHidden }
  #endif
}
