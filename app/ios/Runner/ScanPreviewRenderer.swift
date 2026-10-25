import AVFoundation
import CoreImage
import Metal
import QuartzCore
import UIKit

/// A bounded native video preview with a real device presentation witness.
/// Simulator command completion is deliberately not a presentation witness.
final class IOSQrPreviewView: UIView {
  static let maximumVideoPixels = 1280 * 720
  override class var layerClass: AnyClass { CAMetalLayer.self }
  private var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
  private let lock = NSLock()
  private let device = MTLCreateSystemDefaultDevice()
  private lazy var commandQueue = device?.makeCommandQueue()
  private var context: CIContext?
  private let inFlight = DispatchSemaphore(value: 1)
  private var generation: UInt64 = 1
  private var sequence: UInt64 = 0
  private var closed = false
  private var size = CGSize.zero
  private var freeze: ((CGImage?) -> Void)?
  private var freezeClaimed = false
  private var freezeOrdinal: UInt64?
  private var freezeImage: CGImage?
  private var diagnosticFirstSampleEmitted = false
  private var diagnosticLastFailure: IOSScanPreviewDiagnostic.FreezeStatus?
  private var diagnosticWitnessEmitted = false
  var onPresented: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    metalLayer.device = device
    metalLayer.pixelFormat = .bgra8Unorm
    metalLayer.framebufferOnly = false
    metalLayer.maximumDrawableCount = 2
    isOpaque = true
    backgroundColor = .black
    accessibilityElementsHidden = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard let bounded = IOSScanPreviewPresentation.boundedSize(bounds.size, scale: window?.screen.scale ?? 1) else { return }
    lock.lock(); size = bounded; lock.unlock()
    metalLayer.drawableSize = bounded
  }

  func requestFreeze(_ completion: @escaping (CGImage?) -> Void) {
    precondition(Thread.isMainThread)
    lock.lock()
    guard !closed, freeze == nil else {
      lock.unlock()
      IOSScanPreviewDiagnostic.freeze(.rendererUnavailable)
      completion(nil)
      return
    }
    freeze = completion; freezeClaimed = false; freezeOrdinal = nil
    diagnosticFirstSampleEmitted = false
    diagnosticLastFailure = nil
    diagnosticWitnessEmitted = false
    lock.unlock()
  }

  /// Called only by the serial video delegate; the sample is not retained.
  func render(_ sample: CMSampleBuffer) {
    guard let buffer = CMSampleBufferGetImageBuffer(sample),
          CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA else {
      recordFreezeFailure(.invalidSample)
      return
    }
    recordFirstPendingSample()
    let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
    guard width > 0, height > 0, width <= Self.maximumVideoPixels / height,
          inFlight.wait(timeout: .now()) == .success else {
      recordFreezeFailure(.invalidSample)
      return
    }
    defer { inFlight.signal() }
    lock.lock()
    let ticket = generation, outputSize = size
    let valid = !closed && sequence < UInt64.max
    sequence += valid ? 1 : 0
    let ordinal = sequence
    let copy = valid && freeze != nil && !freezeClaimed
    lock.unlock()
    if context == nil, let device {
      context = CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
    }
    guard valid, outputSize.width > 0, outputSize.height > 0,
          let command = commandQueue?.makeCommandBuffer(), let context,
          let drawable = metalLayer.nextDrawable(),
          drawable.texture.width * drawable.texture.height <= IOSScanPreviewPresentation.maximumPixels else {
      recordFreezeFailure(.rendererUnavailable)
      return
    }

    if copy {
      lock.lock()
      guard !closed && generation == ticket else { lock.unlock(); return }
      freezeClaimed = true; freezeOrdinal = ordinal
      lock.unlock()
    }
    let source = CIImage(cvPixelBuffer: buffer)
    let factor = max(outputSize.width / source.extent.width, outputSize.height / source.extent.height)
    let scaled = source.transformed(by: CGAffineTransform(scaleX: factor, y: factor))
    let translated = scaled.transformed(by: CGAffineTransform(
      translationX: (outputSize.width - scaled.extent.width) / 2,
      y: (outputSize.height - scaled.extent.height) / 2))
    let rect = CGRect(origin: .zero, size: outputSize)
    let image = translated.cropped(to: rect)
    if copy {
      // Immediate rendering prevents the still from borrowing a camera buffer
      // after this delegate callback returns (CIContext's documented contract).
      let copied = context.createCGImage(image, from: rect, format: .BGRA8,
                                        colorSpace: CGColorSpaceCreateDeviceRGB(), deferred: false)
      if copied == nil { recordFreezeFailure(.copyFailed) }
      lock.lock()
      if !closed && generation == ticket { freezeImage = copied }
      lock.unlock()
    }
    context.render(image, to: drawable.texture, commandBuffer: command,
                   bounds: rect, colorSpace: CGColorSpaceCreateDeviceRGB())
    #if !targetEnvironment(simulator)
    drawable.addPresentedHandler { [weak self] presented in
      let time = presented.presentedTime
      guard time.isFinite, time > 0 else {
        if copy {
          self?.recordFreezeFailure(.invalidPresentationTime)
          self?.skippedCopy(generation: ticket, ordinal: ordinal)
        }
        return
      }
      DispatchQueue.main.async { [weak self] in
        self?.presented(generation: ticket, ordinal: ordinal, copied: copy)
      }
    }
    #endif
    command.present(drawable)
    command.commit()
    // Keep the callback's CVPixelBuffer alive only until its GPU use finishes.
    // This is rendering lifetime, never a retained still-image buffer.
    command.waitUntilCompleted()
  }

  private func skippedCopy(generation ticket: UInt64, ordinal: UInt64) {
    lock.lock(); defer { lock.unlock() }
    guard !closed, generation == ticket, freezeOrdinal == ordinal else { return }
    // A skipped drawable proves no visible frame. Retry one bounded copy,
    // without extending the native presentation's original startup budget.
    freezeImage = nil; freezeOrdinal = nil; freezeClaimed = false
  }

  private func presented(generation ticket: UInt64, ordinal: UInt64, copied: Bool) {
    precondition(Thread.isMainThread)
    lock.lock()
    guard !closed, generation == ticket, ordinal > 0, ordinal <= sequence else { lock.unlock(); return }
    let exactCopy = copied && freezeOrdinal == ordinal
    let callback = exactCopy ? freeze : nil
    let image = exactCopy ? freezeImage : nil
    let emitWitness = exactCopy && !diagnosticWitnessEmitted
    if emitWitness { diagnosticWitnessEmitted = true }
    if exactCopy { freeze = nil; freezeImage = nil; freezeOrdinal = nil }
    lock.unlock()
    if emitWitness { IOSScanPreviewDiagnostic.freeze(.presented) }
    onPresented?()
    callback?(image)
  }

  private func recordFirstPendingSample() {
    lock.lock()
    let emit = freeze != nil && !diagnosticFirstSampleEmitted
    if emit { diagnosticFirstSampleEmitted = true }
    lock.unlock()
    if emit { IOSScanPreviewDiagnostic.freeze(.firstSample) }
  }

  private func recordFreezeFailure(_ status: IOSScanPreviewDiagnostic.FreezeStatus) {
    lock.lock()
    let emit = freeze != nil && diagnosticLastFailure != status
    if emit { diagnosticLastFailure = status }
    lock.unlock()
    if emit { IOSScanPreviewDiagnostic.freeze(status) }
  }

  /// Must run before the serial video queue drain and its final callback.
  func revoke() {
    precondition(Thread.isMainThread)
    lock.lock(); closed = true; generation &+= 1
    freezeImage = nil; freezeOrdinal = nil
    lock.unlock()
    onPresented = nil
  }

  /// Called on main only after the video queue has drained all image work.
  func drained() {
    precondition(Thread.isMainThread)
    lock.lock(); let callback = freeze; freeze = nil; freezeImage = nil; freezeOrdinal = nil; lock.unlock()
    callback?(nil)
    context?.clearCaches()
  }
}
