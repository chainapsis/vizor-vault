import AVFoundation
import QuartzCore
import UIKit

/// One opaque host backed by the exact capture session's preview layer.
/// Camera frames never enter app-owned sample buffers or copied images.
final class IOSQrPreviewView: UIView {
  private let previewLayer = AVCaptureVideoPreviewLayer()

  override init(frame: CGRect) {
    super.init(frame: frame)
    isOpaque = true
    backgroundColor = .black
    accessibilityElementsHidden = true
    previewLayer.videoGravity = .resizeAspectFill
    layer.addSublayer(previewLayer)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  override func layoutSubviews() {
    super.layoutSubviews()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    previewLayer.frame = bounds
    CATransaction.commit()
  }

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

  func concealForCaptureClose(_ session: AVCaptureSession) -> Bool {
    precondition(Thread.isMainThread)
    guard previewLayer.session === session,
          previewLayer.superlayer === layer,
          !isHidden, isOpaque, alpha == 1,
          bounds.contains(previewLayer.frame) else { return false }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    previewLayer.isHidden = true
    CATransaction.commit()
    return previewLayer.isHidden
  }

  func reveal(session: AVCaptureSession) -> Bool {
    precondition(Thread.isMainThread)
    guard previewLayer.session === session else { return false }
    previewLayer.isHidden = false
    return true
  }

  func detach(_ session: AVCaptureSession) -> Bool {
    precondition(Thread.isMainThread)
    guard previewLayer.session === session,
          previewLayer.superlayer === layer else {
      return previewLayer.session == nil && previewLayer.superlayer == nil
    }
    previewLayer.isHidden = true
    previewLayer.session = nil
    previewLayer.removeFromSuperlayer()
    return previewLayer.session == nil && previewLayer.superlayer == nil
  }

  func releaseOpaqueHost() -> Bool {
    precondition(Thread.isMainThread)
    guard previewLayer.session == nil, previewLayer.superlayer == nil,
          isOpaque, alpha == 1 else { return false }
    removeFromSuperview()
    return superview == nil && window == nil
  }

  #if DEBUG
  var testSession: AVCaptureSession? { previewLayer.session }
  var testPreviewHidden: Bool { previewLayer.isHidden }
  var testPreviewLayer: AVCaptureVideoPreviewLayer { previewLayer }
  #endif
}
