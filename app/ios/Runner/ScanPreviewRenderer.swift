import AVFoundation
import QuartzCore
import UIKit

/// One opaque host backed by the exact capture session's preview layer.
/// Camera frames never enter app-owned sample buffers or copied images.
final class IOSQrPreviewView: UIView {
  private let previewLayer: AVCaptureVideoPreviewLayer
  private var renderingObservation: NSKeyValueObservation?
  private var renderingObservationLifetime: NSObject?

  override convenience init(frame: CGRect) {
    self.init(frame: frame, previewLayer: AVCaptureVideoPreviewLayer())
  }

  private init(frame: CGRect, previewLayer: AVCaptureVideoPreviewLayer) {
    self.previewLayer = previewLayer
    super.init(frame: frame)
    isOpaque = true
    backgroundColor = IOSRecoveryStyle.role(0x232828, 0x232828)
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

  /// Observe actual source rendering; session startup is not frame evidence.
  func observeFirstVideoFrame(session: AVCaptureSession, rendering: @escaping () -> Void) {
    precondition(Thread.isMainThread)
    guard previewLayer.session === session else { return }
    stopObservingFirstVideoFrame()
    let lifetime = NSObject()
    renderingObservationLifetime = lifetime
    renderingObservation = previewLayer.observe(\.isPreviewing, options: [.new]) {
      [weak self, weak session] layer, change in
      guard change.newValue == true else { return }
      let publish = { [weak self, weak session, weak layer] in
        guard let self, let session, let layer,
              self.renderingObservationLifetime === lifetime,
              self.previewLayer === layer, layer.session === session, layer.isPreviewing else { return }
        rendering()
      }
      if Thread.isMainThread { publish() }
      else { DispatchQueue.main.async(execute: publish) }
    }
  }

  func stopObservingFirstVideoFrame() {
    precondition(Thread.isMainThread)
    renderingObservationLifetime = nil
    renderingObservation?.invalidate()
    renderingObservation = nil
  }

  func isRendering(session: AVCaptureSession) -> Bool {
    precondition(Thread.isMainThread)
    return previewLayer.session === session && previewLayer.superlayer === layer &&
      !previewLayer.isHidden && previewLayer.isPreviewing && !isHidden && isOpaque && alpha == 1
  }

  /// The opaque host remains mounted while its child preview is concealed.
  func conceal() {
    precondition(Thread.isMainThread)
    stopObservingFirstVideoFrame()
    previewLayer.isHidden = true
  }

  func concealForCaptureClose(_ session: AVCaptureSession) -> Bool {
    precondition(Thread.isMainThread)
    // A failed close already detached this preview. A retry proves the cover
    // again instead of treating the detached state as an endless failure.
    if previewLayer.session == nil && previewLayer.superlayer == nil {
      stopObservingFirstVideoFrame()
      previewLayer.isHidden = true
      let concealed = !isHidden && isOpaque && alpha == 1
      #if DEBUG
      if concealed { _testDetachedConcealCount += 1 }
      #endif
      return concealed
    }
    guard previewLayer.session === session,
          previewLayer.superlayer === layer,
          !isHidden, isOpaque, alpha == 1 else { return false }
    stopObservingFirstVideoFrame()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    // Recognition can finish between a bounds change and layoutSubviews.
    // Pin and conceal in the same transaction, even at fractional pixel scales.
    previewLayer.frame = bounds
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
    stopObservingFirstVideoFrame()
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
  private var _testDetachedConcealCount = 0
  convenience init(testPreviewLayer: AVCaptureVideoPreviewLayer) {
    self.init(frame: CGRect(x: 0, y: 0, width: 32, height: 32), previewLayer: testPreviewLayer)
  }
  var testSession: AVCaptureSession? { previewLayer.session }
  var testPreviewHidden: Bool { previewLayer.isHidden }
  var testDetachedConcealCount: Int { _testDetachedConcealCount }
  var testPreviewLayer: AVCaptureVideoPreviewLayer { previewLayer }
  #endif
}
