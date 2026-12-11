import CoreText
import UIKit

enum IOSVaultIcon: String, CaseIterable {
  case close
  case chevronRight = "chevron_right"

  var image: UIImage {
    guard let image = UIImage(named: "VaultIcon_\(rawValue)") else {
      preconditionFailure("Missing Vault icon asset: \(rawValue)")
    }
    return image.withRenderingMode(.alwaysTemplate)
  }
}

/// The bridge reads this gate from both the main and Rust dispatch queues.
final class IOSRecoveryAdmission {
  private let lock = NSLock()
  private var busy = false
  private var fault = false
  var unavailable: Bool { lock.lock(); defer { lock.unlock() }; return busy || fault }
  var hasFault: Bool { lock.lock(); defer { lock.unlock() }; return fault }
  var isBusy: Bool { lock.lock(); defer { lock.unlock() }; return busy }
  func reserve() -> IOSVaultFailure? {
    lock.lock(); defer { lock.unlock() }
    if fault { return .storage }
    if busy { return .busy }
    busy = true
    return nil
  }
  func latchFault() { lock.lock(); fault = true; lock.unlock() }
  func finish(_ result: Result<Void, IOSVaultFailure>) {
    lock.lock(); defer { lock.unlock() }
    if case .failure(.storage) = result { fault = true }
    busy = false
  }
}

enum IOSRecoveryStyle {
  static let serifPostScriptName = "YoungSerif-Medium"
  static let surfaceRadius: CGFloat = 16
  static func role(_ light: UInt32, _ dark: UInt32) -> UIColor {
    UIColor { traits in let rgb = traits.userInterfaceStyle == .dark ? dark : light
      return UIColor(red: CGFloat(rgb >> 16 & 255) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                     blue: CGFloat(rgb & 255) / 255, alpha: 1) }
  }
  static let ground = role(0xF7F7F7, 0x1B1F1F), base = role(0xFFFFFF, 0x232828)
  static let heading = role(0x141818, 0xFFFFFF), body = role(0x4D5252, 0xC2C3C3)
  static let success = role(0x007F49, 0x83D9AC)
  static let warning = role(0x825B29, 0xD7B481)
  static let secondary = role(0x626767, 0xA3A4A4), buttonFill = role(0x2E3232, 0xF7F7F7)
  static let buttonInk = role(0xF7F7F7, 0x1B1F1F)
  static let disabledFill = role(0xEBEBEB, 0x2D3232)
  static let divider = role(0xEBEBEB, 0x2D3232)
  static let phraseCard = role(0x2E3232, 0x2E3232)
  static let phraseWord = UIColor.white
  static let phraseNumber = UIColor.white.withAlphaComponent(0.6)
  static let controlOutline = role(0x858686, 0x858686)
  static let primaryPressedFill = UIColor(
    red: 0x86 / 255, green: 0x2D / 255, blue: 0x4E / 255, alpha: 1)
  static let crimson = role(0xA83861, 0xD9718F)
  static let inputRadius: CGFloat = 12
  static let wordInputRadius: CGFloat = 14
  static let recoveryDanger = role(0xAB40BF, 0xC06ECE)
  static let plumFill = role(0x772E89, 0x772E89)
  static let plumForeground = role(0x772E89, 0xC48AD4)
  static func configureCloseButton(_ button: UIButton) {
    button.setImage(IOSVaultIcon.close.image, for: .normal)
    button.imageView?.contentMode = .scaleAspectFit
    button.imageView?.widthAnchor.constraint(equalToConstant: 20).isActive = true
    button.imageView?.heightAnchor.constraint(equalToConstant: 20).isActive = true
    button.tintColor = buttonFill
    button.backgroundColor = .clear
    button.layer.cornerRadius = 22
  }

  static func serif(
    _ size: CGFloat,
    compatibleWith traits: UITraitCollection? = nil
  ) -> UIFont {
    let font = UIFont(name: serifPostScriptName, size: size)!
    let descriptor = font.fontDescriptor.addingAttributes([.featureSettings: [
      [UIFontDescriptor.FeatureKey.type: kNumberCaseType,
       UIFontDescriptor.FeatureKey.selector: kUpperCaseNumbersSelector]
    ]])
    return UIFontMetrics(forTextStyle: size == 24 ? .title2 : .title1).scaledFont(
      for: UIFont(descriptor: descriptor, size: size), compatibleWith: traits)
  }
  static func confirmationWordFont(compatibleWith traits: UITraitCollection? = nil) -> UIFont {
    serif(28, compatibleWith: traits)
  }
  static func valueFont(_ size: CGFloat, compatibleWith traits: UITraitCollection) -> UIFont {
    UIFontMetrics(forTextStyle: .body).scaledFont(
      for: UIFont(name: "GeistMono-Regular", size: size)!, compatibleWith: traits)
  }
  static func font(_ size: CGFloat, _ weight: String) -> UIFont {
    UIFontMetrics(forTextStyle: size == 28 ? .title1 : .body).scaledFont(for: UIFont(name: "Geist-\(weight)", size: size)!)
  }
  static func font(_ size: CGFloat, _ weight: String, compatibleWith traits: UITraitCollection) -> UIFont {
    UIFontMetrics(forTextStyle: size == 28 ? .title1 : .body).scaledFont(
      for: UIFont(name: "Geist-\(weight)", size: size)!, compatibleWith: traits)
  }
}

/// Reveals only this controller's current content over its opaque ground.
/// Concealment and terminal cleanup never wait for an appearance animation.
private final class IOSNativeCoveredFrameProbe: UIView {
  private let observed: () -> Void

  init(observed: @escaping () -> Void) {
    self.observed = observed
    super.init(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    isOpaque = false
    backgroundColor = .clear
    isUserInteractionEnabled = false
    isAccessibilityElement = false
    accessibilityElementsHidden = true
  }
  required init?(coder: NSCoder) { nil }
  override func draw(_ rect: CGRect) {
    super.draw(rect)
    observed()
  }
}

final class IOSNativeEntryAppearance: NSObject {
  static let duration: TimeInterval = 0.2
  static let rise: CGFloat = 24
  private var animator: UIViewPropertyAnimator?
  private var displayLink: CADisplayLink?
  private var displayGeneration: UInt = 0
  private var coveredFrameProbe: IOSNativeCoveredFrameProbe?
  private var content: [UIView] = []
  private var hasRevealed = false
  private var revealRequested = false
  private var coveredFrameDrawn = false
  private var revealGeneration: UInt = 0
  private var onVisible: (() -> Void)?
  private var observer: NSObjectProtocol?

  override init() {
    super.init()
    observer = NotificationCenter.default.addObserver(
      forName: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      if UIAccessibility.isReduceMotionEnabled { self?.conceal() }
    }
  }
  deinit {
    displayLink?.invalidate()
    if let observer { NotificationCenter.default.removeObserver(observer) }
  }

  func prepare(_ views: [UIView], over opaqueGround: UIView,
               reduceMotion: Bool = UIAccessibility.isReduceMotionEnabled) {
    precondition(Thread.isMainThread)
    guard !hasRevealed, content.isEmpty else { return }
    content = views
    guard !reduceMotion else { return }
    revealGeneration &+= 1
    let generation = revealGeneration
    content.forEach {
      $0.alpha = 0
      $0.transform = CGAffineTransform(translationX: 0, y: Self.rise)
    }
    let probe = IOSNativeCoveredFrameProbe { [weak self] in
      self?.coveredFrameDidDraw(generation: generation)
    }
    coveredFrameProbe = probe
    opaqueGround.addSubview(probe)
    probe.setNeedsDisplay()
  }

  func reveal(_ views: [UIView], reduceMotion: Bool = UIAccessibility.isReduceMotionEnabled,
              onVisible: (() -> Void)? = nil) {
    precondition(Thread.isMainThread)
    guard !hasRevealed else { return }
    hasRevealed = true
    guard !reduceMotion else {
      views.forEach { $0.alpha = 1; $0.transform = .identity }
      onVisible?()
      cancelFrameBoundary()
      content.removeAll()
      return
    }
    guard !content.isEmpty else { return }
    self.onVisible = onVisible
    revealRequested = true
    armDisplayBoundaryIfReady()
  }

  private func coveredFrameDidDraw(generation: UInt) {
    precondition(Thread.isMainThread)
    guard revealGeneration == generation, coveredFrameProbe != nil else { return }
    coveredFrameDrawn = true
    armDisplayBoundaryIfReady()
  }

  private func armDisplayBoundaryIfReady() {
    guard revealRequested, coveredFrameDrawn, displayLink == nil else { return }
    displayGeneration = revealGeneration
    let link = CADisplayLink(target: self, selector: #selector(displayBoundaryReached))
    displayLink = link
    link.add(to: .main, forMode: .common)
  }

  @objc private func displayBoundaryReached() {
    precondition(Thread.isMainThread)
    let generation = displayGeneration
    displayLink?.invalidate()
    displayLink = nil
    guard hasRevealed, revealRequested, coveredFrameDrawn,
          revealGeneration == generation, !content.isEmpty else { return }
    coveredFrameProbe?.removeFromSuperview()
    coveredFrameProbe = nil
    let animator = UIViewPropertyAnimator(duration: Self.duration, curve: .easeOut) {
      self.content.forEach { $0.alpha = 1; $0.transform = .identity }
      let callback = self.onVisible
      self.onVisible = nil
      callback?()
    }
    self.animator = animator
    animator.addCompletion { [weak self] _ in
      guard let self, self.revealGeneration == generation else { return }
      self.animator = nil
      self.content.removeAll()
    }
    animator.startAnimation()
  }

  private func cancelFrameBoundary() {
    displayLink?.invalidate()
    displayLink = nil
    coveredFrameProbe?.removeFromSuperview()
    coveredFrameProbe = nil
    revealRequested = false
    coveredFrameDrawn = false
    onVisible = nil
  }

  func conceal() {
    precondition(Thread.isMainThread)
    revealGeneration &+= 1
    cancelFrameBoundary()
    animator?.stopAnimation(true)
    animator = nil
    content.forEach {
      $0.layer.removeAllAnimations()
      $0.alpha = 1
      $0.transform = .identity
    }
    content.removeAll()
  }
}
