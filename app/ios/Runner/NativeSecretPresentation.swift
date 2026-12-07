import CoreText
import UIKit

enum IOSVaultIcon: String, CaseIterable {
  case back, check, close, shield, warning
  case chevronRight = "chevron_right"

  var image: UIImage {
    guard let image = UIImage(named: "VaultIcon_\(rawValue)") else {
      preconditionFailure("Missing Vault icon asset: \(rawValue)")
    }
    return image.withRenderingMode(.alwaysTemplate)
  }
}

enum IOSNativeAccessibilityID {
  static let passphraseScreen = "vault.native.passphrase.screen"
  static let passphraseInput = "vault.native.passphrase.input"
  static let passphraseConfirmation = "vault.native.passphrase.confirmation"
  static let passphraseOpen = "vault.native.passphrase.open"
  static let passphraseCancel = "vault.native.passphrase.cancel"
}

/// The bridge reads this gate from both the main and Rust dispatch queues.
final class IOSRecoveryAdmission {
  private let lock = NSLock()
  private var busy = false
  private var fault = false
  var unavailable: Bool { lock.lock(); defer { lock.unlock() }; return busy || fault }
  var hasFault: Bool { lock.lock(); defer { lock.unlock() }; return fault }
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

class IOSPrivateTextField: UITextField {
  // UIKit delivers this callback after recognition. Dropping the result only
  // prevents recognized text from being inserted; it does not stop recording.
  override func insertDictationResult(_ dictationResult: [UIDictationPhrase]) {}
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
  static let error = role(0x963E49, 0xED9FA7)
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

  static func registerFonts() throws {
    for name in ["Geist-Regular", "Geist-Medium", "Geist-SemiBold", "GeistMono-Regular",
                 serifPostScriptName] {
      if UIFont(name: name, size: 16) != nil { continue }
      guard let frameworks = Bundle.main.privateFrameworksURL,
            let bundle = Bundle(url: frameworks.appendingPathComponent("App.framework")),
            let url = bundle.url(forResource: name, withExtension: "ttf", subdirectory: "flutter_assets/assets/fonts")
      else { throw IOSVaultFailure.unavailable }
      CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
      guard UIFont(name: name, size: 16) != nil else { throw IOSVaultFailure.unavailable }
    }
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

/// Source BalancedText shaping for fixed public copy only; never recovery words or typed prefixes.
private enum IOSRecoveryPublicBalance {
  struct Shape { let text: String; let width: CGFloat? }
  struct Metrics { var lines = 0; var widest: CGFloat = 0; var total: CGFloat = 0 }
  static func shape(_ text: String, font: UIFont, tracking: CGFloat, width: CGFloat) -> Shape {
    func measure(_ value: String, _ available: CGFloat) -> Metrics {
      let paragraph = NSMutableParagraphStyle(); paragraph.lineBreakMode = .byWordWrapping
      let storage = NSTextStorage(string: value, attributes: [.font: font, .kern: tracking, .paragraphStyle: paragraph])
      let manager = NSLayoutManager(), box = NSTextContainer(size: CGSize(width: max(1, available), height: .greatestFiniteMagnitude))
      box.lineFragmentPadding = 0; box.lineBreakMode = .byWordWrapping
      manager.addTextContainer(box); storage.addLayoutManager(manager); manager.ensureLayout(for: box)
      var result = Metrics()
      manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: box)) { _, used, _, _, _ in
        result.lines += 1; result.widest = max(result.widest, used.width); result.total += used.width
      }
      return result
    }
    guard width > 0, !text.contains("\n"), measure(text, width).lines > 1 else { return Shape(text: text, width: nil) }
    var bound = text
    for name in ["Vizor Wallet", "Vizor Vault"] { bound = bound.replacingOccurrences(of: name, with: name.replacingOccurrences(of: " ", with: "\u{00a0}")) }
    bound = bound.replacingOccurrences(of: " · ", with: "\u{00a0}· ")
    let natural = measure(bound, width)
    guard natural.lines > 1, natural.lines <= 4 else { return Shape(text: bound, width: nil) }
    let matcher = try! NSRegularExpression(pattern: "(?<=[.!?…])\\s+")
    let ns = bound as NSString
    var sentences: [String] = [], start = 0
    for split in matcher.matches(in: bound, range: NSRange(location: 0, length: ns.length)) {
      sentences.append(ns.substring(with: NSRange(location: start, length: split.range.location - start)))
      start = NSMaxRange(split.range)
    }
    sentences.append(ns.substring(from: start)); sentences.removeAll { $0.isEmpty }
    var best: String?, bestWidth = CGFloat.greatestFiniteMagnitude
    func deal(_ starts: [Int]) {
      if starts.count == natural.lines - 1 {
        let cuts = [0] + starts + [sentences.count]
        var out: [String] = [], widest: CGFloat = 0
        for i in 0..<natural.lines {
          let line = sentences[cuts[i]..<cuts[i + 1]].joined(separator: " ")
          let measured = measure(line, 1_000_000).widest
          if measured > width { return }; widest = max(widest, measured); out.append(line)
        }
        if widest < bestWidth { bestWidth = widest; best = out.joined(separator: "\n") }
        return
      }
      let from = (starts.last ?? 0) + 1
      guard from < sentences.count else { return }
      for next in from..<sentences.count { deal(starts + [next]) }
    }
    if sentences.count >= natural.lines { deal([]) }
    if let best { return Shape(text: best, width: nil) }
    let wordFloor = min(width, ceil(bound.split(separator: " ").map { measure(String($0), 1_000_000).widest }.max() ?? 0) + 1)
    var low = max(wordFloor, natural.total / CGFloat(natural.lines) - 1)
    var high = max(low, min(width, ceil(natural.widest) + 1))
    for _ in 0..<12 {
      if high - low <= 1 { break }; let middle = (low + high) / 2
      if measure(bound, middle).lines <= natural.lines { high = middle } else { low = middle }
    }
    return Shape(text: bound, width: ceil(high))
  }
}

/// Public body copy with a scaled fixed line height; never stores secret words.
final class IOSNativeTextLabel: UILabel {
  private var balancedPublicCopy: String?
  private var balancedWidth: CGFloat?
  #if DEBUG
  func testBalancedPublicLines() -> [String] {
    guard balancedPublicCopy != nil, let attributedText else { return [] }
    let storage = NSTextStorage(attributedString: attributedText), manager = NSLayoutManager()
    let box = NSTextContainer(size: CGSize(width: balancedWidth ?? bounds.width, height: .greatestFiniteMagnitude))
    box.lineFragmentPadding = 0; box.lineBreakMode = .byWordWrapping
    manager.addTextContainer(box); storage.addLayoutManager(manager); manager.ensureLayout(for: box)
    var lines: [String] = []
    manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: box)) { _, _, _, glyphs, _ in
      let range = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
      lines.append((attributedText.string as NSString).substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines))
    }
    return lines
  }
  #endif
  func balancePublicCopy(_ copy: String) {
    balancedPublicCopy = copy; accessibilityLabel = copy; text = copy
    setNeedsLayout()
  }
  private let baseSize: CGFloat
  private let baseLineHeight: CGFloat
  private let tracking: CGFloat
  private let serif: Bool
  private let foundationRole: IOSVaultFoundation.TypeRole?
  var reservesLine = false
  init(size: CGFloat = 15, weight: String = "Regular", lineHeight: CGFloat = 22,
       tracking: CGFloat = 0, serif: Bool = false, foundationRole: IOSVaultFoundation.TypeRole? = nil) {
    baseSize = size; baseLineHeight = lineHeight; self.tracking = tracking; self.serif = serif
    self.foundationRole = foundationRole
    super.init(frame: .zero)
    numberOfLines = 0
    font = foundationRole?.font(compatibleWith: traitCollection)
      ?? (serif ? IOSRecoveryStyle.serif(size) : IOSRecoveryStyle.font(size, weight))
    adjustsFontForContentSizeCategory = foundationRole == nil
  }
  convenience init(role: IOSVaultFoundation.TypeRole) {
    self.init(size: role.size, lineHeight: role.lineHeight, tracking: role.tracking, foundationRole: role)
  }
  required init?(coder: NSCoder) { nil }
  private var effectiveLineHeight: CGFloat {
    let requested = font.pointSize * baseLineHeight / baseSize
    // The nominal display line can be shorter than Young Serif's ascent and descent.
    return serif || foundationRole != nil
      ? ceil(max(requested, font.ascender - font.descender)) : requested
  }
  private func applyLineHeight() {
    guard let text, !text.isEmpty else { return }
    let height = effectiveLineHeight
    let current = attributedText?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
    let currentFont = attributedText?.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
    guard current?.maximumLineHeight != height || current?.alignment != textAlignment || currentFont != font else { return }
    let paragraph = NSMutableParagraphStyle()
    paragraph.minimumLineHeight = height; paragraph.maximumLineHeight = height
    paragraph.alignment = textAlignment
    paragraph.lineBreakMode = numberOfLines == 1 ? lineBreakMode : .byWordWrapping
    attributedText = NSAttributedString(string: text, attributes: [.font: font!, .paragraphStyle: paragraph, .kern: tracking])
  }
  override var intrinsicContentSize: CGSize {
    applyLineHeight()
    let natural = super.intrinsicContentSize
    guard reservesLine else { return natural }
    return CGSize(width: natural.width, height: max(natural.height, ceil(effectiveLineHeight)))
  }
  override func sizeThatFits(_ size: CGSize) -> CGSize { applyLineHeight(); return super.sizeThatFits(size) }
  override func layoutSubviews() {
    if let copy = balancedPublicCopy, bounds.width > 0 {
      let shape = IOSRecoveryPublicBalance.shape(copy, font: font, tracking: tracking, width: bounds.width)
      balancedWidth = shape.width
      if text != shape.text { super.text = shape.text }
    }
    applyLineHeight(); super.layoutSubviews()
  }
  override func drawText(in rect: CGRect) {
    let width = min(rect.width, balancedWidth ?? rect.width)
    let offset = textAlignment == .center ? (rect.width - width) / 2 : 0
    super.drawText(in: CGRect(x: rect.minX + offset, y: rect.minY, width: width, height: rect.height))
  }
  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    if let foundationRole { font = foundationRole.font(compatibleWith: traitCollection) }
    setNeedsLayout(); invalidateIntrinsicContentSize()
  }
}

/// Titles honor Dynamic Type until a complete word would exceed their width.
/// Body copy and secret-word cells keep their own scaling rules.

/// Passive viewport paint only: never reads, masks or copies scroll content.
final class IOSNativeOverflowScrollView: UIScrollView {
  private let topEdge = IOSNativeScrollEdge()
  private let bottomEdge = IOSNativeScrollEdge()

  override init(frame: CGRect) {
    super.init(frame: frame)
    showsVerticalScrollIndicator = false
    showsHorizontalScrollIndicator = false
    addSubview(topEdge); addSubview(bottomEdge)
  }
  required init?(coder: NSCoder) { nil }

  override func layoutSubviews() {
    super.layoutSubviews()
    let inset = adjustedContentInset
    let viewport = bounds.inset(by: inset)
    let minimum = -inset.top
    let maximum = max(minimum, contentSize.height - bounds.height + inset.bottom)
    let overflow = maximum - minimum > 0.5 && viewport.height > 0.5
    let color = IOSRecoveryStyle.ground.resolvedColor(with: traitCollection)
    CATransaction.begin(); CATransaction.setDisableActions(true)
    topEdge.frame = CGRect(x: viewport.minX, y: viewport.minY, width: max(0, viewport.width),
      height: max(0, min(24, viewport.height / 2)))
    bottomEdge.frame = CGRect(x: viewport.minX, y: viewport.maxY - max(0, min(32, viewport.height / 2)),
      width: max(0, viewport.width), height: max(0, min(32, viewport.height / 2)))
    topEdge.gradient.colors = [color.cgColor, color.withAlphaComponent(0).cgColor]
    bottomEdge.gradient.colors = [color.withAlphaComponent(0).cgColor, color.cgColor]
    topEdge.isHidden = !overflow || contentOffset.y <= minimum + 0.5
    let focused = firstResponder(in: self)
    let coversInput = focused.map { $0.convert($0.bounds, to: self).intersects(bottomEdge.frame) } ?? false
    bottomEdge.isHidden = !overflow || contentOffset.y >= maximum - 0.5 || coversInput
    CATransaction.commit()
    bringSubviewToFront(topEdge); bringSubviewToFront(bottomEdge)
  }
  private func firstResponder(in view: UIView) -> UIView? {
    if view.isFirstResponder { return view }
    for child in view.subviews { if let focused = firstResponder(in: child) { return focused } }
    return nil
  }
  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    setNeedsLayout()
  }
}

private final class IOSNativeScrollEdge: UIView {
  override class var layerClass: AnyClass { CAGradientLayer.self }
  var gradient: CAGradientLayer { layer as! CAGradientLayer }
  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    isAccessibilityElement = false; accessibilityElementsHidden = true
    isOpaque = false
    gradient.startPoint = CGPoint(x: 0.5, y: 0)
    gradient.endPoint = CGPoint(x: 0.5, y: 1)
    gradient.locations = [0, 1]
  }
  required init?(coder: NSCoder) { nil }
}

/// One public, assistive-only notice for a native word-display session.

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

/// Dismissal and owner replies keep their existing timing; only the independent
/// ground cover fades away after concealment and its exact handoff boundary.
enum IOSNativeReturnMotion {
  static let duration: TimeInterval = 0.22

  static func install(over controller: UIViewController) -> UIView? {
    precondition(Thread.isMainThread)
    guard let window = controller.viewIfLoaded?.window else { return nil }
    let cover = UIView(frame: .zero)
    cover.translatesAutoresizingMaskIntoConstraints = false
    cover.backgroundColor = IOSRecoveryStyle.ground
    cover.isOpaque = true
    cover.isUserInteractionEnabled = true
    cover.accessibilityElementsHidden = true
    window.addSubview(cover)
    NSLayoutConstraint.activate([
      cover.leadingAnchor.constraint(equalTo: window.leadingAnchor),
      cover.trailingAnchor.constraint(equalTo: window.trailingAnchor),
      cover.topAnchor.constraint(equalTo: window.topAnchor),
      cover.bottomAnchor.constraint(equalTo: window.bottomAnchor),
    ])
    window.layoutIfNeeded()
    return cover
  }

  static func revealFlutter(behind cover: UIView?) {
    precondition(Thread.isMainThread)
    guard let cover else { return }
    guard !UIAccessibility.isReduceMotionEnabled else {
      cover.removeFromSuperview()
      return
    }
    let animator = UIViewPropertyAnimator(duration: duration, curve: .easeOut) { cover.alpha = 0 }
    animator.addCompletion { _ in cover.removeFromSuperview() }
    animator.startAnimation()
  }
}

final class IOSRecoveryButton: UIButton {
  private let filled: Bool
  private let outlined: Bool
  private var presentationRole: IOSVaultFoundation.TypeRole?

  init(title: String, filled: Bool, outlined: Bool = false) {
    self.filled = filled
    self.outlined = outlined
    super.init(frame: .zero)
    var configuration = UIButton.Configuration.plain()
    configuration.title = title
    configuration.cornerStyle = .capsule
    configuration.contentInsets = NSDirectionalEdgeInsets(
      top: 12, leading: 0, bottom: 12, trailing: 0)
    self.configuration = configuration
    titleLabel?.adjustsFontForContentSizeCategory = true
    titleLabel?.numberOfLines = 0
    titleLabel?.textAlignment = .center
    configurationUpdateHandler = { [weak self] _ in self?.refreshConfiguration() }
    refreshConfiguration()
  }

  func useTypography(_ role: IOSVaultFoundation.TypeRole) { presentationRole = role; refreshConfiguration() }

  func showCommitActivity() {
    guard var configuration else { return }
    configuration.showsActivityIndicator = true
    configuration.imagePlacement = .leading
    configuration.imagePadding = 8
    self.configuration = configuration
    isEnabled = false
    accessibilityLabel = IOSNativeCopy.protectingVault
  }

  required init?(coder: NSCoder) { nil }

  func updateTitle(_ title: String, chevron: Bool) {
    guard var configuration else { return }
    configuration.title = title
    configuration.image = chevron
      ? IOSVaultIcon.chevronRight.image.withConfiguration(UIImage.SymbolConfiguration(pointSize: 18))
      : nil
    configuration.imagePlacement = .trailing
    configuration.imagePadding = 8
    self.configuration = configuration
  }

  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    guard previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory || previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle else { return }
    refreshConfiguration()
    invalidateIntrinsicContentSize()
  }

  private func refreshConfiguration(compatibleWith traits: UITraitCollection? = nil) {
    guard var configuration else { return }
    let environment = traits ?? traitCollection
    let isPressedPrimary = filled && isEnabled && isHighlighted
    let ink = isPressedPrimary ? UIColor.white : isEnabled
      ? (filled ? IOSRecoveryStyle.buttonInk : IOSRecoveryStyle.heading)
      : IOSRecoveryStyle.secondary
    configuration.baseForegroundColor = ink
    configuration.background.backgroundColor = filled
      ? (isEnabled
          ? (isPressedPrimary ? IOSRecoveryStyle.primaryPressedFill : IOSRecoveryStyle.buttonFill)
          : IOSRecoveryStyle.disabledFill)
      : (outlined ? IOSRecoveryStyle.base : .clear)
    if outlined {
      configuration.background.strokeWidth = 1.5
      configuration.background.strokeColor = IOSRecoveryStyle.controlOutline
    }
    configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { [presentationRole] attributes in
      var result = attributes
      result.font = presentationRole?.font(compatibleWith: environment) ?? IOSRecoveryStyle.font(16, "Medium", compatibleWith: environment)
      result.foregroundColor = ink
      result.kern = presentationRole?.tracking ?? 0
      return result
    }
    self.configuration = configuration
    setNeedsLayout()
  }

}
