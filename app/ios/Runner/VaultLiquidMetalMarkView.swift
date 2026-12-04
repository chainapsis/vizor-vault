import Foundation
import MetalKit
import QuartzCore
import simd
#if canImport(UIKit)
import ImageIO
import UIKit
#endif

enum IOSVaultLiquidMetalSymbol: String, CaseIterable {
  case vault, faceID, fingerprint

  var textureName: String {
    switch self {
    case .vault: return "vault_mark_metal"
    case .faceID: return "face_id_metal"
    case .fingerprint: return "fingerprint_metal"
    }
  }
}

/// Public presentation time only. Pausing never retains an authentication owner.
struct IOSVaultLiquidMetalClock {
  private(set) var elapsed: TimeInterval
  private var started: TimeInterval?

  init(elapsed: TimeInterval = 0) { self.elapsed = elapsed }

  func time(at now: TimeInterval, reducedMotion: Bool = false) -> TimeInterval {
    reducedMotion ? 0 : elapsed + (started.map { max(0, now - $0) } ?? 0)
  }

  mutating func setRunning(_ running: Bool, at now: TimeInterval) {
    if running, started == nil { started = now }
    else if !running, let started {
      elapsed += max(0, now - started)
      self.started = nil
    }
  }
}

/// Measures callback delivery independently of the number of frames encoded.
struct IOSVaultLiquidMetalMotionPolicy {
  private(set) var tier = 0
  private(set) var isRunning = false
  private var probeStart: TimeInterval = 0
  private var previousFrame: TimeInterval = 0
  private var probeFrames = 0
  private var encodeNext = true

  mutating func setRunning(_ running: Bool) {
    guard running != isRunning else { return }
    isRunning = running
    if running {
      probeFrames = 0
      encodeNext = true
    }
  }

  mutating func observeFrame(at now: TimeInterval) {
    guard isRunning, tier < 2 else { return }
    defer { previousFrame = now }
    if probeFrames == 0 || now - previousFrame > 0.25 {
      probeStart = now; probeFrames = 1; return
    }
    probeFrames += 1
    let duration = now - probeStart
    guard duration >= 1.5 else { return }
    let fps = Double(probeFrames - 1) / duration
    probeFrames = 0
    if fps < 45 { tier += 1 }
  }

  mutating func shouldEncodeFrame() -> Bool {
    guard isRunning, tier < 2 else { return false }
    guard tier == 1 else { return true }
    defer { encodeNext.toggle() }
    return encodeNext
  }
}

/// Only a presented frame for the current material may retire its poster.
struct IOSVaultLiquidMetalPresentation {
  private(set) var generation: UInt64 = 0
  private(set) var awaitingFirstFrame = true

  mutating func invalidate() {
    generation &+= 1
    awaitingFirstFrame = true
  }

  @discardableResult
  mutating func didPresent(generation: UInt64) -> Bool {
    guard generation == self.generation else { return false }
    awaitingFirstFrame = false
    return true
  }
}

/// The same image material as Flutter LiquidMetal, independent of UIKit and Home.
final class IOSVaultLiquidMetalRenderer {
  enum Failure: Error { case unavailable, missingResource, invalidGeometry }

  struct Uniforms {
    var size: SIMD2<Float>
    var imageBox: SIMD2<Float>
    var texel: SIMD2<Float>
    var pixel: SIMD2<Float>
    var colorBack = SIMD4<Float>(repeating: 0)
    var colorTint = SIMD4<Float>(repeating: 1)
    var minResolution: Float
    var time: Float
    var softness: Float = 1
    var repetition: Float = 2
    var shiftRed: Float = 0.3
    var shiftBlue: Float = 0.3
    var distortion: Float = 0.07
    var contour: Float = 0.4
    var angle: Float = 70
    var tone: Float
    var pixelRatio: Float

    init(size: CGSize, pixelRatio: Float, time: Float, dark: Bool) {
      let side = Float(min(size.width, size.height))
      self.size = SIMD2(Float(size.width), Float(size.height))
      imageBox = SIMD2(repeating: side)
      // All three baked data masks are 1024 square. Flutter normalizes the
      // edge blur to Paper's 4096-pixel source regardless of decoded size.
      texel = SIMD2(repeating: 1 / 4096)
      pixel = SIMD2(repeating: 1 / (pixelRatio * side))
      minResolution = side * max(pixelRatio, 2)
      self.time = time
      tone = dark ? 1 : 0
      self.pixelRatio = pixelRatio
    }
  }

  let device: MTLDevice
  let queue: MTLCommandQueue
  private let pipeline: MTLRenderPipelineState
  private let textures: [IOSVaultLiquidMetalSymbol: MTLTexture]

  static func makeLibrary(device: MTLDevice, sourceURL: URL) throws -> MTLLibrary {
    let source = try String(contentsOf: sourceURL, encoding: .utf8)
    let options = MTLCompileOptions()
    if #available(iOS 18, macOS 15, *) { options.mathMode = .safe }
    else { options.fastMathEnabled = false }
    return try device.makeLibrary(source: source, options: options)
  }

  init(device: MTLDevice, library: MTLLibrary, textureURLs: [IOSVaultLiquidMetalSymbol: URL]) throws {
    guard let queue = device.makeCommandQueue(),
          let vertex = library.makeFunction(name: "vaultLiquidMetalVertex"),
          let fragment = library.makeFunction(name: "vaultLiquidMetalFragment") else {
      throw Failure.unavailable
    }
    self.device = device
    self.queue = queue
    let descriptor = MTLRenderPipelineDescriptor()
    descriptor.vertexFunction = vertex
    descriptor.fragmentFunction = fragment
    descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
    pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    let loader = MTKTextureLoader(device: device)
    var loaded: [IOSVaultLiquidMetalSymbol: MTLTexture] = [:]
    for symbol in IOSVaultLiquidMetalSymbol.allCases {
      guard let url = textureURLs[symbol] else { throw Failure.missingResource }
      let texture = try loader.newTexture(URL: url, options: [
        .SRGB: false, .origin: MTKTextureLoader.Origin.topLeft.rawValue,
        .allocateMipmaps: false, .generateMipmaps: false,
        .textureStorageMode: NSNumber(value: MTLStorageMode.shared.rawValue),
        .textureUsage: NSNumber(value: MTLTextureUsage.shaderRead.rawValue),
      ])
      guard texture.width == 1024, texture.height == 1024,
            texture.pixelFormat == .rgba8Unorm || texture.pixelFormat == .bgra8Unorm else {
        throw Failure.missingResource
      }
      loaded[symbol] = texture
    }
    textures = loaded
  }

  func encode(command: MTLCommandBuffer, pass: MTLRenderPassDescriptor,
              size: CGSize, drawableSize: CGSize, symbol: IOSVaultLiquidMetalSymbol,
              time: Float, dark: Bool) throws {
    guard size.width > 0, size.height > 0, drawableSize.width > 0,
          drawableSize.height > 0, time.isFinite,
          let texture = textures[symbol], let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
      throw Failure.invalidGeometry
    }
    var uniforms = Uniforms(size: size, pixelRatio: Float(drawableSize.width / size.width),
                            time: time, dark: dark)
    encoder.setRenderPipelineState(pipeline)
    encoder.setViewport(MTLViewport(originX: 0, originY: 0,
      width: drawableSize.width, height: drawableSize.height, znear: 0, zfar: 1))
    encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
    encoder.setFragmentTexture(texture, index: 0)
    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    encoder.endEncoding()
  }
}

#if canImport(UIKit)
/// Decorative native chrome. Its parent supplies the public 56-point square.
final class IOSVaultLiquidMetalMarkView: UIView, MTKViewDelegate {
  typealias Symbol = IOSVaultLiquidMetalSymbol

  var symbol: Symbol {
    didSet {
      if symbol != oldValue {
        presentation.invalidate()
        refreshDrawing()
      }
    }
  }
  /// An opaque privacy overlay does not detach this view from its window.
  var isPrivacyCovered = false { didSet { refreshDrawing() } }

  private let metalView = MTKView(frame: .zero, device: nil)
  private let posterView = UIImageView()
  private var presentation = IOSVaultLiquidMetalPresentation()
  private var posterDark: Bool?
  private var renderer: IOSVaultLiquidMetalRenderer?
  private var clock: IOSVaultLiquidMetalClock
  private var applicationActive = UIApplication.shared.applicationState == .active
  private var observers: [NSObjectProtocol] = []
  private var motion = IOSVaultLiquidMetalMotionPolicy()
  private var reducedMotion: Bool { UIAccessibility.isReduceMotionEnabled }

  private enum Resources {
    static let lightPoster = poster(named: "vault_mark_frame0_light")
    static let darkPoster = poster(named: "vault_mark_frame0_dark")

    private static func poster(named name: String) -> UIImage? {
      guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "LiquidMetal"),
            let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0,
              [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
      return UIImage(cgImage: image, scale: 3, orientation: .up)
    }

    // Swift initializes this once across requests. No UI or credential owner
    // enters the background resource job, and callers never await it for Home.
    static let shared: Result<IOSVaultLiquidMetalRenderer, Error> = Result {
      guard let device = MTLCreateSystemDefaultDevice() else {
        throw IOSVaultLiquidMetalRenderer.Failure.unavailable
      }
      let bundle = Bundle.main
      guard let source = bundle.url(forResource: "VaultLiquidMetalMark", withExtension: "metal", subdirectory: "LiquidMetal") else {
        throw IOSVaultLiquidMetalRenderer.Failure.missingResource
      }
      let library = try IOSVaultLiquidMetalRenderer.makeLibrary(device: device, sourceURL: source)
      var urls: [Symbol: URL] = [:]
      for symbol in Symbol.allCases {
        guard let url = bundle.url(forResource: symbol.textureName, withExtension: "png", subdirectory: "LiquidMetal") else {
          throw IOSVaultLiquidMetalRenderer.Failure.missingResource
        }
        urls[symbol] = url
      }
      return try IOSVaultLiquidMetalRenderer(device: device, library: library, textureURLs: urls)
    }
  }

  init(symbol: Symbol = .vault) {
    self.symbol = symbol
    clock = IOSVaultLiquidMetalClock()
    super.init(frame: .zero)
    configure()
  }

  private init(symbol: Symbol, elapsed: TimeInterval) {
    self.symbol = symbol
    clock = IOSVaultLiquidMetalClock(elapsed: elapsed)
    super.init(frame: .zero)
    configure()
  }

  required init?(coder: NSCoder) { nil }

  func makeReplica() -> IOSVaultLiquidMetalMarkView {
    IOSVaultLiquidMetalMarkView(symbol: symbol,
      elapsed: clock.time(at: CACurrentMediaTime(), reducedMotion: reducedMotion))
  }

  private func configure() {
    isUserInteractionEnabled = false
    isAccessibilityElement = false
    accessibilityElementsHidden = true
    isOpaque = false
    backgroundColor = .clear
    metalView.isOpaque = false
    metalView.backgroundColor = .clear
    metalView.clearColor = MTLClearColorMake(0, 0, 0, 0)
    metalView.colorPixelFormat = .bgra8Unorm
    (metalView.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
    metalView.isPaused = true
    metalView.enableSetNeedsDisplay = true
    metalView.preferredFramesPerSecond = 60
    metalView.delegate = self
    addSubview(metalView)
    posterView.contentMode = .scaleAspectFit
    posterView.isUserInteractionEnabled = false
    posterView.isAccessibilityElement = false
    posterView.backgroundColor = .clear
    addSubview(posterView)
    // Decode the exact original frame synchronously, before async Metal work.
    refreshPoster()
    let center = NotificationCenter.default
    observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification,
      object: nil, queue: .main) { [weak self] _ in
        self?.applicationActive = false; self?.refreshDrawing()
      })
    observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification,
      object: nil, queue: .main) { [weak self] _ in
        self?.applicationActive = true; self?.refreshDrawing()
      })
    observers.append(center.addObserver(forName: UIAccessibility.reduceMotionStatusDidChangeNotification,
      object: nil, queue: .main) { [weak self] _ in self?.refreshDrawing() })
    for notification in [UIScene.didActivateNotification, UIScene.willDeactivateNotification,
                         UIScene.didEnterBackgroundNotification] {
      observers.append(center.addObserver(forName: notification, object: nil, queue: .main) {
        [weak self] _ in self?.refreshDrawing()
      })
    }
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let resources = Resources.shared
      DispatchQueue.main.async { [weak self] in
        guard let self, case .success(let renderer) = resources else { return }
        self.renderer = renderer
        self.metalView.device = renderer.device
        self.refreshDrawing()
      }
    }
  }

  deinit {
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    metalView.isPaused = true
    metalView.delegate = nil
  }

  override var isHidden: Bool { didSet { refreshDrawing() } }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    refreshDrawing()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    metalView.frame = bounds
    posterView.frame = bounds
    refreshDrawing()
  }

  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    refreshDrawing()
  }

  private var canPresent: Bool {
    guard applicationActive, !isPrivacyCovered, !bounds.isEmpty,
          let window, !window.isHidden else { return false }
    if let scene = window.windowScene, scene.activationState != .foregroundActive { return false }
    var ancestor: UIView? = self
    while let view = ancestor {
      if view.isHidden || view.alpha == 0 { return false }
      ancestor = view.superview
    }
    return true
  }

  private func refreshDrawing() {
    refreshPoster()
    let visible = canPresent && renderer != nil
    let animate = visible && !reducedMotion && motion.tier < 2
    clock.setRunning(animate, at: CACurrentMediaTime())
    motion.setRunning(animate)
    metalView.isPaused = !animate
    metalView.enableSetNeedsDisplay = !animate
    if visible && !animate { metalView.setNeedsDisplay() }
  }

  private func refreshPoster() {
    let dark = traitCollection.userInterfaceStyle == .dark
    if posterDark != dark {
      presentation.invalidate()
      posterDark = dark
      posterView.image = dark ? Resources.darkPoster : Resources.lightPoster
    }
    posterView.isHidden = symbol != .vault || !presentation.awaitingFirstFrame
  }

  func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
    refreshDrawing()
  }

  func draw(in view: MTKView) {
    guard canPresent else { refreshDrawing(); return }
    guard let renderer else { return }
    let now = CACurrentMediaTime()
    #if !DEBUG
    // Keep callbacks at 60 Hz even at half encode rate: measuring the encoded
    // 30 fps would incorrectly degrade a healthy device to a still frame.
    if motion.isRunning {
      motion.observeFrame(at: now)
      if motion.tier >= 2 { refreshDrawing(); return }
      guard motion.shouldEncodeFrame() else { return }
    }
    #endif
    guard let pass = view.currentRenderPassDescriptor,
          let drawable = view.currentDrawable, let command = renderer.queue.makeCommandBuffer() else { return }
    do {
      try renderer.encode(command: command, pass: pass, size: bounds.size,
        drawableSize: view.drawableSize, symbol: symbol,
        time: Float(clock.time(at: now, reducedMotion: reducedMotion)),
        dark: traitCollection.userInterfaceStyle == .dark)
      #if !targetEnvironment(simulator)
      if presentation.awaitingFirstFrame {
        let generation = presentation.generation
        drawable.addPresentedHandler { [weak self] _ in
          DispatchQueue.main.async { [weak self] in
            guard let self, self.presentation.didPresent(generation: generation) else { return }
            self.refreshPoster()
          }
        }
      }
      #else
      // Simulator Metal has no presentation callback. Keep the exact poster;
      // command completion alone does not certify an onscreen drawable.
      #endif
      command.present(drawable)
      command.commit()
    } catch {
      // Rendering is decorative: failure must never own an entry/readiness gate.
      metalView.isPaused = true
      motion.setRunning(false)
      clock.setRunning(false, at: CACurrentMediaTime())
    }
  }
}
#endif
