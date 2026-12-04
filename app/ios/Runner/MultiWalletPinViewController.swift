import CoreText
import UIKit

/// A newly built public control appearance, with no UIControl or action owner.
private final class IOSWalletPublicControl: UIView {
  private let label = UILabel()
  private let image = UIImageView()
  private let activity: UIActivityIndicatorView?
  private let minimumHeight: CGFloat
  private let compact: Bool
  init(_ source: UIButton, busy: Bool = false) {
    compact = source.accessibilityIdentifier == "native.wallet.unlock.switch_method"
    minimumHeight = max(compact ? 44 : 54, source.bounds.height)
    activity = busy ? UIActivityIndicatorView(style: .medium) : nil
    super.init(frame: .zero)
    label.text = source.configuration?.title ?? source.currentTitle
    label.font = source.titleLabel?.font
    label.textColor = source.configuration?.baseForegroundColor ?? source.currentTitleColor
    label.numberOfLines = 0
    label.textAlignment = .center
    label.adjustsFontForContentSizeCategory = true
    image.image = source.configuration?.image ?? source.currentImage
    image.tintColor = source.configuration?.baseForegroundColor ?? source.tintColor
    image.contentMode = .scaleAspectFit
    backgroundColor = source.configuration?.background.backgroundColor ?? source.backgroundColor
    if compact {
      label.textColor = IOSWalletPINViewController.methodSwitchDisabledInk
      image.tintColor = label.textColor
    }
    alpha = compact ? 1 : source.alpha
    layer.cornerRadius = source.layer.cornerRadius > 0 ? source.layer.cornerRadius : source.bounds.height / 2
    addSubview(label); addSubview(image)
    if let activity {
      addSubview(activity)
      activity.color = label.textColor
      activity.startAnimating()
    }
    isAccessibilityElement = true
    accessibilityLabel = source.accessibilityLabel ?? label.text
    accessibilityTraits = [.button, .notEnabled]
    isUserInteractionEnabled = false
  }
  required init?(coder: NSCoder) { nil }
  override func sizeThatFits(_ size: CGSize) -> CGSize {
    let decoration: CGFloat = image.image != nil || activity != nil ? (compact ? 20 : 28) : 0
    let text = label.sizeThatFits(CGSize(width: max(1, size.width - (compact ? 28 : 44) - decoration), height: .greatestFiniteMagnitude))
    return CGSize(width: size.width, height: max(minimumHeight, text.height + (compact ? 20 : 24)))
  }
  override func layoutSubviews() {
    super.layoutSubviews()
    let decorated = image.image != nil || activity != nil
    let iconSize: CGFloat = compact ? 16 : 20
    let decoration: CGFloat = decorated ? (compact ? 20 : 28) : 0
    let width = max(1, bounds.width - (compact ? 28 : 44) - decoration)
    let text = label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
    let total = min(width, text.width) + decoration
    let x = (bounds.width - total) / 2 - (compact ? 2 : 0)
    image.frame = CGRect(x: x, y: bounds.midY - iconSize / 2, width: iconSize, height: iconSize)
    activity?.center = CGPoint(x: x + 10, y: bounds.midY)
    image.isHidden = activity != nil
    label.frame = CGRect(x: x + decoration, y: (bounds.height - text.height) / 2,
      width: min(width, text.width), height: text.height)
  }
}

/// Owns only newly created public chrome after the credential controller exits.
private final class IOSWalletEntryWaitingSurface: UIView {
  private let scroll = IOSNativeOverflowScrollView(frame: .zero)
  private var publicViews: [UIView] = []
  private var originalFrames: [CGRect] = []
  private let originalSize: CGSize
  private let originalInsets: UIEdgeInsets
  private var originalFonts: [UIFont] = []

  init(frame: CGRect, safeAreaInsets: UIEdgeInsets) {
    originalSize = frame.size
    originalInsets = safeAreaInsets
    super.init(frame: frame)
    autoresizingMask = [.flexibleWidth, .flexibleHeight]
    scroll.contentInsetAdjustmentBehavior = .never
    addSubview(scroll)
  }
  required init?(coder: NSCoder) { nil }

  func install(mark: UIView, title: UILabel, detail: UILabel?, chrome: [UIView]) {
    publicViews = [mark, title] + (detail.map { [$0] } ?? []) + chrome
    originalFrames = publicViews.map(\.frame)
    originalFonts = publicViews.compactMap { ($0 as? UILabel)?.font }
    for view in publicViews {
      view.autoresizingMask = []
      scroll.addSubview(view)
    }
    setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    scroll.frame = bounds
    guard publicViews.count >= 3 else { return }
    let fonts = publicViews.compactMap { ($0 as? UILabel)?.font }
    if bounds.size == originalSize, safeAreaInsets == originalInsets, fonts == originalFonts {
      // The first portrait frame must match the outgoing public heading exactly.
      for (view, frame) in zip(publicViews, originalFrames) { view.frame = frame }
      scroll.contentSize = bounds.size
      scroll.isScrollEnabled = false
      scroll.contentOffset = .zero
      return
    }
    let safe = bounds.inset(by: safeAreaInsets)
    let labelWidth = max(1, min(max(0, safe.width - 48), originalFrames[1].width))
    let sizes = zip(publicViews, originalFrames).map { view, original -> CGSize in
      guard let label = view as? UILabel else {
        let width = min(labelWidth, original.width)
        if let control = view as? IOSWalletPublicControl {
          return control.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        }
        if let stack = view as? UIStackView {
          let fitted = stack.systemLayoutSizeFitting(CGSize(width: width, height: 0),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
          // Dot slots and keypad rows retain their copied public metrics even
          // when a frame-positioned stack has no intrinsic fitting height.
          return CGSize(width: width, height: max(original.height, fitted.height))
        }
        return CGSize(width: width, height: original.height)
      }
      label.layoutIfNeeded()
      return CGSize(width: labelWidth,
        height: ceil(label.sizeThatFits(CGSize(width: labelWidth, height: .greatestFiniteMagnitude)).height))
    }
    // Retain the original rhythm where it fits, compressing only public gaps.
    let gaps = (1..<publicViews.count).map { index -> CGFloat in
      let original = max(0, originalFrames[index].minY - originalFrames[index - 1].maxY)
      return min(original, index == 1 ? 28 : (index == publicViews.count - 1 ? 24 : 12))
    }
    let contentHeight = sizes.reduce(0) { $0 + $1.height } + gaps.reduce(0, +)
    let originalTop = max(0, originalFrames[0].minY - originalInsets.top)
    var y = safe.minY + min(originalTop, max(0, (safe.height - contentHeight) / 3))
    for index in publicViews.indices {
      if index > 0 { y += gaps[index - 1] }
      let size = sizes[index]
      publicViews[index].frame = CGRect(x: safe.midX - size.width / 2, y: y,
        width: size.width, height: size.height)
      y += size.height
    }
    // Enlarged text or very short windows retain readable public content.
    scroll.contentSize = CGSize(width: bounds.width, height: max(bounds.height, y + safeAreaInsets.bottom))
    scroll.isScrollEnabled = scroll.contentSize.height > bounds.height
    if !scroll.isScrollEnabled { scroll.contentOffset = .zero }
  }

  override func safeAreaInsetsDidChange() {
    super.safeAreaInsetsDidChange()
    setNeedsLayout()
  }

  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    setNeedsLayout()
  }
}

private final class IOSWalletPasswordField: IOSPrivateTextField {
  private weak var revealControl: UIButton?
  private var credentialLabel = "password"
  private let persistentLabel = IOSNativeTextLabel(role: IOSVaultFoundation.footnote)
  private var showsPersistentLabel = false

  override var isEnabled: Bool {
    didSet {
      revealControl?.isEnabled = isEnabled
      if !isEnabled { concealCredential() }
    }
  }

  override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
    false
  }

  override var accessibilityValue: String? {
    get { text?.isEmpty == false ? "Hidden" : nil }
    set {}
  }

  func installRevealControl(_ control: UIButton, credentialLabel: String) {
    revealControl = control
    self.credentialLabel = credentialLabel
    concealCredential()
  }

  func setCredentialRevealed(_ revealed: Bool) {
    isSecureTextEntry = !revealed
    if #available(iOS 17.0, *) { inlinePredictionType = .no }
    revealControl?.setImage(IOSVaultIcon.eye.image, for: .normal)
    revealControl?.accessibilityLabel = "\(revealed ? "Hide" : "Show") \(credentialLabel)"
  }

  func concealCredential() { setCredentialRevealed(false) }

  func installPersistentLabel(_ text: String) {
    showsPersistentLabel = true
    persistentLabel.text = text
    persistentLabel.textColor = IOSRecoveryStyle.secondary
    persistentLabel.isAccessibilityElement = false
    persistentLabel.translatesAutoresizingMaskIntoConstraints = false
    addSubview(persistentLabel)
    NSLayoutConstraint.activate([
      persistentLabel.topAnchor.constraint(equalTo: topAnchor, constant: 10),
      persistentLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
      persistentLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -56),
    ])
  }

  override func textRect(forBounds bounds: CGRect) -> CGRect {
    guard showsPersistentLabel else { return super.textRect(forBounds: bounds) }
    return bounds.inset(by: UIEdgeInsets(top: 29, left: 16, bottom: 8, right: 56))
  }

  override func editingRect(forBounds bounds: CGRect) -> CGRect {
    guard showsPersistentLabel else { return super.editingRect(forBounds: bounds) }
    return bounds.inset(by: UIEdgeInsets(top: 29, left: 16, bottom: 8, right: 56))
  }

  override func placeholderRect(forBounds bounds: CGRect) -> CGRect {
    guard showsPersistentLabel else { return super.placeholderRect(forBounds: bounds) }
    return editingRect(forBounds: bounds)
  }

  override func rightViewRect(forBounds bounds: CGRect) -> CGRect {
    guard showsPersistentLabel else { return super.rightViewRect(forBounds: bounds) }
    return CGRect(x: bounds.maxX - 56, y: (bounds.height - 48) / 2, width: 48, height: 48)
  }
}

enum IOSWalletPINPurpose: Equatable {
  case unlock
  case current
  case set
  case confirm
  case delete
  case authorize

  var prompt: String {
    switch self {
    case .unlock: return IOSNativeCopy.walletPINUnlockPrompt
    case .current: return "Enter your current PIN"
    case .set: return IOSNativeCopy.walletPINSetPrompt
    case .confirm: return IOSNativeCopy.walletPINConfirmPrompt
    case .delete: return IOSNativeCopy.walletPINDeletePrompt
    case .authorize: return IOSNativeCopy.walletPINAuthorizePrompt
    }
  }
  var detail: String? {
    switch self {
    case .set: return IOSNativeCopy.walletPINSetDetail
    case .confirm: return IOSNativeCopy.walletPINConfirmDetail
    case .unlock: return IOSNativeCopy.walletPINUnlockDetail
    case .current: return "To change how this vault unlocks."
    case .delete, .authorize: return nil
    }
  }
}

enum IOSWalletPINFeedback: Equatable {
  case none
  case mismatch
  case confirmationMismatch
  case duplicate
  case delayed(milliseconds: UInt64)

  func immediateMessage(for method: IOSWalletCredentialMethod) -> String? {
    switch (self, method) {
    case (.mismatch, .password): return "That password didn’t open a vault."
    case (.confirmationMismatch, .password): return "Passwords didn’t match. Try again."
    case (.duplicate, .password): return "Another vault uses this password. Choose a different password."
    case (.mismatch, .pin): return IOSNativeCopy.walletPINMismatch
    case (.duplicate, .pin): return IOSNativeCopy.walletPINDuplicate
    case (.none, _), (.confirmationMismatch, .pin), (.delayed, _): return nil
    }
  }
}

/// Native-only credential entry. PIN digits use the in-memory pad buffer.
/// Password text stays in the secure field until a bounded native submission.
final class IOSWalletPINViewController: UIViewController, UITextFieldDelegate {
  typealias Completion = (Result<IOSWalletPIN, IOSVaultFailure>) -> Void
  static let phaseDuration: TimeInterval = 0.14
  private static let padCanvas = IOSVaultFoundation.color(
    light: IOSVaultFoundation.Light.canvas, dark: IOSVaultFoundation.Dark.canvas)
  static let emptyDotFill = IOSVaultFoundation.color(
    light: IOSVaultFoundation.Light.surfacePressed, dark: IOSVaultFoundation.Dark.surfacePressed)
  override var preferredStatusBarStyle: UIStatusBarStyle {
    traitCollection.userInterfaceStyle == .dark ? .lightContent : .darkContent
  }
  override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .none }
  private var purpose: IOSWalletPINPurpose
  private var walletName: String?
  private let authorizationDetail: String?
  private var feedback: IOSWalletPINFeedback
  private var credentialMethod: IOSWalletCredentialMethod
  private let allowsMethodSelection: Bool
  private var completion: Completion?
  private var inFlightCancellation: Completion?
  private var entryPresentationHandoff: ((IOSWalletPINViewController) -> Bool)?
  private var phaseBackAction: (() -> Void)?
  private var pin: IOSWalletPIN
  // Presentation-only count. It never contains digit values and may outlive
  // the secret PIN just long enough to render the accepted sixth dot.
  private var presentedPINCount = 0
  private let shield = UIView()
  private let indicators = UIStackView()
  private let column = UIStackView()
  private let phaseCopySlot = UIView()
  private var phaseCopySlotHeightConstraint: NSLayoutConstraint!
  private var phaseMeasurementStacks: [UIStackView] = []
  private var measuringPhaseCopy = false
  private let indicatorContainer = UIView()
  private let header = UIStackView()
  private let staticPromptMark = UIImageView(image: UIImage(named: "VaultPromptMark"))
  private lazy var unlockMark = IOSVaultLiquidMetalMarkView()
  private var promptMark: UIView { isStandaloneUnlock ? unlockMark : staticPromptMark }
  private var promptMarkHeight: NSLayoutConstraint!
  private let setupProgress: IOSNativeSetupProgress?
  private let back = UIButton(type: .custom)
  private lazy var promptLabel = IOSNativeTextLabel(role: IOSVaultFoundation.title)
  private lazy var detailLabel = IOSNativeTextLabel(role: IOSVaultFoundation.body)
  private let delayExplanation = IOSNativeTextLabel(role: IOSVaultFoundation.callout)
  private let scroll = IOSNativeOverflowScrollView()
  private let keypadArea = UIStackView()
  private let keypad = UIStackView()
  private let methodControl = UISegmentedControl(items: ["6-digit PIN", "Password"])
  private let unlockMethodSwitch = UIButton(type: .system)
  static let methodSwitchDisabledInk = IOSVaultFoundation.color(light: 0xFF9A9A9A, dark: 0xFF626767)
  static let methodSwitchTypography = IOSVaultFoundation.TypeRole(
    size: 14, lineHeight: 16, weight: .medium, tracking: -0.06, tabular: false)
  private let unlockActions = UIStackView()
  private var unlockBiometricSurface: UIView?
  private let passwordArea = UIStackView()
  private let passwordField = IOSWalletPasswordField()
  private let passwordConfirmationField = IOSWalletPasswordField()
  private let passwordRules = UIStackView()
  private let passwordFeedback = IOSNativeTextLabel(role: IOSVaultFoundation.callout)
  private let passwordMinimumRule = IOSNativeTextLabel(role: IOSVaultFoundation.callout)
  private let passwordMixedRule = IOSNativeTextLabel(role: IOSVaultFoundation.callout)
  private lazy var passwordContinue = IOSRecoveryButton(title: "Continue", filled: true)
  private let credentialSpacer = UIView()
  private var scrollToKeypadBottom: NSLayoutConstraint!
  private var scrollToKeyboardBottom: NSLayoutConstraint!
  private var scrollToPasswordContinue: NSLayoutConstraint?
  private var passwordContinueBottom: NSLayoutConstraint!
  private var passwordContinueRestingBottom: NSLayoutConstraint!
  private var keypadWidth: NSLayoutConstraint!
  private var keypadBottom: NSLayoutConstraint!
  private var keyHeights: [NSLayoutConstraint] = []
  private var centerMarks: NSLayoutConstraint!
  private var topMarks: NSLayoutConstraint!
  private var keySize: CGFloat = 76
  private var keypadEnabled = true
  private let setupMethodFlow: Bool
  private var setupMethodBackAction: (() -> Void)?
  private var presentingSetupBiometrics = false
  private var credentialDismissalWaiters: [() -> Void] = []
  private static let danger = IOSVaultFoundation.color(
    light: IOSVaultFoundation.Light.danger, dark: IOSVaultFoundation.Dark.danger)
  private let entryAppearance = IOSNativeEntryAppearance()
  private var phaseAnimator: UIViewPropertyAnimator?
  private var completedPINDisplayLink: CADisplayLink?
  private var completedPINDisplayTicksRemaining = 0
  private var pendingPhaseReduceMotion: Bool?
  private var pendingPhaseContentOffset: CGPoint?
  // Construct font-bearing views only after viewDidLoad registers the bundled
  // UIKit fonts. Cold unlock can be the first native controller in the process.
  private lazy var feedbackLabel = IOSNativeTextLabel(role: IOSVaultFoundation.callout)
  private var keypadControls: [UIButton] = []
  private weak var eraseControl: UIButton?
  private var countdownTimer: Timer?
  private var countdownDeadline: TimeInterval?
  private var observers: [NSObjectProtocol] = []
  private var closed = false
  private var acceptingInput = true
  private weak var attachedScene: UIWindowScene?
  #if DEBUG
  var testDisplaySafety: (() -> Bool)?
  var testDisplayRefusal: (() -> IOSVaultFailure?)?
  var testPhaseChanged: ((IOSWalletPINPurpose, IOSWalletPINFeedback) -> Void)?
  var testPhasePurpose: IOSWalletPINPurpose { purpose }
  var testPhaseFeedback: IOSWalletPINFeedback { feedback }
  var testPhaseContent: [UIView] { [scroll] }
  var testStationaryPhaseChrome: [UIView] { [header, keypadArea] }
  var testPresentedPINCount: Int { presentedPINCount }
  var testIndicators: UIView { indicators }
  var testKeypadArea: UIView { keypadArea }
  var testPromptLabel: UILabel { promptLabel }
  var testDetailLabel: UILabel { detailLabel }
  var testFeedbackLabel: UILabel { feedbackLabel }
  var testCredentialMethod: IOSWalletCredentialMethod { credentialMethod }
  func testRequestBack() { requestBack() }
  var testConfirmationMismatchSignaled: (() -> Void)?
  var testShieldVisible: Bool { !shield.isHidden }
  #endif

  init(
    purpose: IOSWalletPINPurpose,
    walletName: String? = nil,
    feedback: IOSWalletPINFeedback = .none,
    phaseBackAction: (() -> Void)? = nil,
    showsSetupProgress: Bool = false,
    authorizationDetail: String? = nil,
    credentialMethod: IOSWalletCredentialMethod = .pin,
    allowsMethodSelection: Bool = false,
    setupMethodBackAction: (() -> Void)? = nil,
    completion: @escaping Completion
  ) {
    self.purpose = purpose
    self.walletName = walletName
    self.feedback = feedback
    self.credentialMethod = credentialMethod
    self.allowsMethodSelection = allowsMethodSelection
    setupMethodFlow = showsSetupProgress && purpose == .set
    self.setupMethodBackAction = setupMethodBackAction
    pin = IOSWalletPIN(method: credentialMethod)
    setupProgress = showsSetupProgress ? IOSNativeSetupProgress(step: .lock) : nil
    self.authorizationDetail = authorizationDetail
    self.phaseBackAction = purpose == .confirm ? phaseBackAction : nil
    self.completion = completion
    super.init(nibName: nil, bundle: nil)
    // A PIN covers its owning recovery/removal controller without dismissing it.
    // Actual background and capture still revoke through the existing observers.
    modalPresentationStyle = .overFullScreen
    modalPresentationCapturesStatusBarAppearance = true
    isModalInPresentation = true
  }
  required init?(coder: NSCoder) { nil }

  private var isSetupMethodFlow: Bool { setupMethodFlow }
  private var isStandaloneUnlock: Bool { purpose == .unlock && allowsMethodSelection }

  func configureEntryPresentationHandoff(_ handoff: @escaping (IOSWalletPINViewController) -> Bool) {
    precondition(Thread.isMainThread && isStandaloneUnlock && !closed)
    entryPresentationHandoff = handoff
  }

  /// Rebuild public geometry only. No credential view, buffer or callback is copied.
  func makeEntryWaitingSurface() -> UIView? {
    precondition(Thread.isMainThread)
    guard closed, isStandaloneUnlock, let window = viewIfLoaded?.window else { return nil }
    view.accessibilityElementsHidden = true
    if let cover = unlockBiometricSurface {
      // The native entry lease moves this exact cover into the window before
      // detaching the credential controller; do not replay or replace its mark.
      cover.frame = window.bounds
      return cover
    }
    return makeUnlockPublicSurface(in: window)
  }

  func beginUnlockBiometricPrompt() throws {
    precondition(Thread.isMainThread)
    guard isStandaloneUnlock, !closed, !acceptingInput,
          let window = viewIfLoaded?.window else { throw IOSVaultFailure.cancelled }
    if let refusal = displayRefusal() { throw refusal }
    guard unlockBiometricSurface == nil else { return }
    passwordField.text = nil
    passwordConfirmationField.text = nil
    concealPasswordFields()
    passwordField.resignFirstResponder()
    passwordConfirmationField.resignFirstResponder()
    view.layoutIfNeeded()
    let surface = IOSScanPreviewHost.makePrivacyCover(frame: view.bounds)
    surface.accessibilityIdentifier = "native.wallet.entry.waiting"
    surface.frame = view.bounds
    surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.addSubview(surface)
    unlockBiometricSurface = surface
    unlockMark.isPrivacyCovered = true
    [header, scroll, keypadArea, unlockActions].forEach { $0.accessibilityElementsHidden = true }
    UIAccessibility.post(notification: .screenChanged, argument: surface)
  }

  var isAwaitingUnlockBiometrics: Bool { isStandaloneUnlock && unlockBiometricSurface != nil }

  private func makeUnlockPublicSurface(in window: UIWindow) -> UIView {
    let surface = IOSWalletEntryWaitingSurface(frame: window.bounds, safeAreaInsets: window.safeAreaInsets)
    surface.backgroundColor = Self.padCanvas
    surface.isOpaque = true
    surface.isUserInteractionEnabled = true
    surface.accessibilityViewIsModal = true
    surface.accessibilityIdentifier = "native.wallet.entry.waiting"
    let mark = unlockMark.makeReplica()
    mark.accessibilityIdentifier = "native.wallet.entry.waiting.mark"
    mark.isPrivacyCovered = false
    mark.frame = promptMark.convert(promptMark.bounds, to: window)
    mark.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin]
    mark.isAccessibilityElement = false
    surface.addSubview(mark)
    func copy(_ original: UILabel, role: IOSVaultFoundation.TypeRole, text: String) -> UILabel {
      let label = IOSNativeTextLabel(role: role)
      label.frame = original.convert(original.bounds, to: window)
      label.autoresizingMask = [.flexibleWidth]
      label.text = text
      label.font = original.font
      label.textColor = original.textColor
      label.textAlignment = original.textAlignment
      label.numberOfLines = original.numberOfLines
      label.adjustsFontForContentSizeCategory = original.adjustsFontForContentSizeCategory
      surface.addSubview(label)
      label.layoutIfNeeded()
      return label
    }
    let title = copy(promptLabel, role: IOSVaultFoundation.title,
      text: credentialMethod == .password ? IOSNativeCopy.passwordEnterTitle : IOSWalletPINPurpose.unlock.prompt)
    title.accessibilityTraits.insert(.header)
    title.accessibilityIdentifier = "native.wallet.entry.waiting.title"
    // Retry feedback can temporarily occupy detailLabel. Retain only the
    // selected method's fixed public unlock copy after stopping its countdown.
    let publicDetail = credentialMethod == .password ? "Passwords are case-sensitive." : IOSWalletPINPurpose.unlock.detail
    let detail = publicDetail.map { copy(detailLabel, role: IOSVaultFoundation.body, text: $0) }
    detail?.textColor = IOSRecoveryStyle.secondary
    var chrome: [UIView] = []
    func append(_ replica: UIView, matching original: UIView, id: String) {
      replica.frame = original.convert(original.bounds, to: window)
      replica.accessibilityIdentifier = id
      chrome.append(replica)
    }
    if credentialMethod == .pin {
      let dots = publicReplica(indicators)
      dots.isAccessibilityElement = true
      dots.accessibilityLabel = indicators.accessibilityLabel
      dots.accessibilityValue = IOSNativeCopy.walletPINProgress(presentedPINCount)
      append(dots, matching: indicators, id: "native.wallet.entry.waiting.dots")
      append(publicReplica(keypad), matching: keypad, id: "native.wallet.entry.waiting.keypad")
    } else {
      let card = UIView()
      card.backgroundColor = passwordField.backgroundColor
      card.layer.cornerRadius = passwordField.layer.cornerRadius
      card.layer.borderWidth = 1
      card.layer.borderColor = IOSRecoveryStyle.controlOutline.resolvedColor(with: traitCollection).cgColor
      let label = IOSNativeTextLabel(role: IOSVaultFoundation.footnote)
      label.text = "Password"
      label.textColor = IOSRecoveryStyle.secondary
      label.frame = CGRect(x: 16, y: 10, width: max(1, passwordField.bounds.width - 72), height: 22)
      card.addSubview(label)
      let eye = UIImageView(image: IOSVaultIcon.eye.image)
      eye.tintColor = IOSRecoveryStyle.secondary
      eye.frame = CGRect(x: passwordField.bounds.width - 42, y: passwordField.bounds.midY - 10, width: 20, height: 20)
      eye.autoresizingMask = [.flexibleLeftMargin]
      card.addSubview(eye)
      append(card, matching: passwordField, id: "native.wallet.entry.waiting.password")
      append(IOSWalletPublicControl(passwordContinue, busy: true), matching: passwordContinue,
        id: "native.wallet.entry.waiting.unlock")
    }
    append(IOSWalletPublicControl(unlockMethodSwitch), matching: unlockMethodSwitch,
      id: "native.wallet.entry.waiting.switch_method")
    surface.install(mark: mark, title: title, detail: detail, chrome: chrome)
    return surface
  }

  private func publicReplica(_ source: UIView) -> UIView {
    if let button = source as? UIButton {
      let control = IOSWalletPublicControl(button)
      control.alpha = min(button.alpha, 0.45)
      return control
    }
    if let stack = source as? UIStackView {
      let result = UIStackView()
      result.axis = stack.axis; result.alignment = stack.alignment
      result.distribution = stack.distribution; result.spacing = stack.spacing
      for child in stack.arrangedSubviews {
        let replica = publicReplica(child)
        result.addArrangedSubview(replica)
        if stack.axis == .vertical {
          replica.heightAnchor.constraint(equalToConstant: child.bounds.height).isActive = true
        } else if stack.distribution != .fillEqually {
          replica.widthAnchor.constraint(equalToConstant: child.bounds.width).isActive = true
          replica.heightAnchor.constraint(equalToConstant: child.bounds.height).isActive = true
        }
      }
      result.isUserInteractionEnabled = false
      return result
    }
    let result = UIView()
    result.backgroundColor = source.backgroundColor
    result.layer.cornerRadius = source.layer.cornerRadius
    result.alpha = source.alpha
    for child in source.subviews {
      let replica = publicReplica(child)
      replica.frame = child.frame
      result.addSubview(replica)
    }
    result.isUserInteractionEnabled = false
    return result
  }

  func dismissUnderEntryWaitingSurface() {
    precondition(Thread.isMainThread && closed)
    guard presentingViewController != nil else { credentialDidDismiss(); return }
    dismiss(animated: false) { self.credentialDidDismiss() }
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Self.padCanvas
    do { try IOSRecoveryStyle.registerFonts() }
    catch {
      DispatchQueue.main.async { [weak self] in self?.finish(.failure(.unavailable)) }
      return
    }
    view.accessibilityViewIsModal = true
    view.keyboardLayoutGuide.followsUndockedKeyboard = true
    header.axis = .horizontal
    header.alignment = .center
    header.translatesAutoresizingMaskIntoConstraints = false
    back.setImage(IOSVaultIcon.back.image, for: .normal)
    back.imageView?.contentMode = .scaleAspectFit
    back.imageView?.widthAnchor.constraint(equalToConstant: 20).isActive = true
    back.imageView?.heightAnchor.constraint(equalToConstant: 20).isActive = true
    back.tintColor = IOSRecoveryStyle.buttonFill
    back.backgroundColor = IOSRecoveryStyle.base
    back.layer.cornerRadius = 22
    back.layer.shadowColor = UIColor.black.cgColor
    back.layer.shadowOpacity = traitCollection.userInterfaceStyle == .dark ? 0 : 0.05
    back.layer.shadowRadius = 4
    back.layer.shadowOffset = CGSize(width: 0, height: 2)
    back.accessibilityLabel = IOSNativeCopy.walletPINBack
    back.accessibilityIdentifier = "native.wallet.pin.back"
    back.addAction(
      UIAction { [weak self] _ in self?.requestBack() },
      for: .touchUpInside)
    back.widthAnchor.constraint(equalToConstant: 44).isActive = true
    back.heightAnchor.constraint(equalToConstant: 44).isActive = true
    let leading = UIView()
    leading.widthAnchor.constraint(equalToConstant: 44).isActive = true
    leading.heightAnchor.constraint(equalToConstant: 44).isActive = true
    back.translatesAutoresizingMaskIntoConstraints = false
    leading.addSubview(back)
    NSLayoutConstraint.activate([
      back.centerXAnchor.constraint(equalTo: leading.centerXAnchor),
      back.centerYAnchor.constraint(equalTo: leading.centerYAnchor),
    ])
    let balance = UIView()
    balance.widthAnchor.constraint(equalToConstant: 44).isActive = true
    let center = setupProgress as UIView? ?? UIView()
    if setupProgress == nil { center.heightAnchor.constraint(equalToConstant: 0).isActive = true }
    header.addArrangedSubview(leading)
    header.addArrangedSubview(center)
    header.addArrangedSubview(balance)
    view.addSubview(header)

    scroll.alwaysBounceVertical = false
    scroll.clipsToBounds = true
    scroll.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scroll)
    column.axis = .vertical
    column.alignment = .center
    column.spacing = 0
    column.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(column)

    staticPromptMark.contentMode = .scaleAspectFit
    staticPromptMark.tintColor = IOSRecoveryStyle.secondary
    promptMark.isAccessibilityElement = false
    column.addArrangedSubview(promptMark)
    promptMarkHeight = promptMark.heightAnchor.constraint(equalToConstant: 56)
    NSLayoutConstraint.activate([
      promptMarkHeight,
      promptMark.widthAnchor.constraint(equalTo: promptMark.heightAnchor),
    ])
    column.setCustomSpacing(28, after: promptMark)

    stylePrompt(promptLabel)
    detailLabel.textAlignment = .center
    detailLabel.textColor = IOSRecoveryStyle.secondary
    detailLabel.numberOfLines = 0
    detailLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 330).isActive = true
    detailLabel.setContentCompressionResistancePriority(.required, for: .vertical)
    detailLabel.setContentHuggingPriority(.required, for: .vertical)
    delayExplanation.text = IOSNativeCopy.walletPINWaitNote
    delayExplanation.textColor = IOSRecoveryStyle.secondary
    delayExplanation.textAlignment = .center
    delayExplanation.isHidden = true
    delayExplanation.widthAnchor.constraint(lessThanOrEqualToConstant: 420).isActive = true
    delayExplanation.setContentCompressionResistancePriority(.required, for: .vertical)
    let phaseCopy = UIStackView(arrangedSubviews: [promptLabel, detailLabel, delayExplanation])
    phaseCopy.axis = .vertical
    phaseCopy.alignment = .center
    phaseCopy.spacing = 12
    phaseCopy.translatesAutoresizingMaskIntoConstraints = false
    phaseCopySlot.translatesAutoresizingMaskIntoConstraints = false
    phaseCopySlot.addSubview(phaseCopy)
    column.addArrangedSubview(phaseCopySlot)
    phaseCopySlotHeightConstraint = phaseCopySlot.heightAnchor.constraint(greaterThanOrEqualToConstant: 0)
    phaseMeasurementStacks = [IOSWalletPINPurpose.set, .confirm].map {
      makePhaseMeasurement(for: $0)
    }
    phaseMeasurementStacks.forEach { measurement in
      phaseCopySlot.addSubview(measurement)
      NSLayoutConstraint.activate([
        measurement.topAnchor.constraint(equalTo: phaseCopySlot.topAnchor),
        measurement.leadingAnchor.constraint(equalTo: phaseCopySlot.leadingAnchor),
        measurement.trailingAnchor.constraint(equalTo: phaseCopySlot.trailingAnchor),
      ])
    }
    let fitCopy = phaseCopy.bottomAnchor.constraint(equalTo: phaseCopySlot.bottomAnchor)
    fitCopy.priority = .defaultLow
    NSLayoutConstraint.activate([
      phaseCopySlot.widthAnchor.constraint(equalTo: column.widthAnchor),
      promptLabel.widthAnchor.constraint(equalTo: phaseCopy.widthAnchor),
      detailLabel.widthAnchor.constraint(lessThanOrEqualTo: phaseCopy.widthAnchor),
      fitCopy,
      phaseCopySlotHeightConstraint,
      phaseCopy.topAnchor.constraint(equalTo: phaseCopySlot.topAnchor),
      phaseCopy.leadingAnchor.constraint(equalTo: phaseCopySlot.leadingAnchor),
      phaseCopy.trailingAnchor.constraint(equalTo: phaseCopySlot.trailingAnchor),
      phaseCopy.bottomAnchor.constraint(lessThanOrEqualTo: phaseCopySlot.bottomAnchor),
    ])

    indicators.axis = .horizontal
    indicators.alignment = .center
    indicators.distribution = .fillEqually
    indicators.spacing = 2
    indicators.accessibilityLabel = purpose.prompt
    indicators.accessibilityValue = IOSNativeCopy.walletPINProgress(0)
    indicators.isAccessibilityElement = true
    for _ in 0..<IOSWalletPIN.pinCount {
      let slot = UIView()
      let mark = UIView()
      mark.translatesAutoresizingMaskIntoConstraints = false
      mark.layer.cornerRadius = 7
      slot.addSubview(mark)
      NSLayoutConstraint.activate([
        slot.widthAnchor.constraint(equalToConstant: 30),
        slot.heightAnchor.constraint(equalToConstant: 30),
        mark.widthAnchor.constraint(equalToConstant: 14),
        mark.heightAnchor.constraint(equalToConstant: 14),
        mark.centerXAnchor.constraint(equalTo: slot.centerXAnchor),
        mark.centerYAnchor.constraint(equalTo: slot.centerYAnchor),
      ])
      indicators.addArrangedSubview(slot)
    }
    refreshIndicators()
    feedbackLabel.text = feedback.immediateMessage(for: credentialMethod)
    feedbackLabel.textAlignment = .center
    feedbackLabel.textColor = Self.danger
    feedbackLabel.reservesLine = true
    feedbackLabel.setContentCompressionResistancePriority(.required, for: .vertical)
    feedbackLabel.setContentHuggingPriority(.required, for: .vertical)
    indicatorContainer.translatesAutoresizingMaskIntoConstraints = false
    indicatorContainer.addSubview(indicators)
    indicatorContainer.addSubview(feedbackLabel)
    column.addArrangedSubview(indicatorContainer)

    methodControl.selectedSegmentIndex = allowsMethodSelection
      ? UISegmentedControl.noSegment : (credentialMethod == .pin ? 0 : 1)
    methodControl.isHidden = !allowsMethodSelection || isSetupMethodFlow
    methodControl.accessibilityIdentifier = "native.wallet.credential.method"
    methodControl.addAction(UIAction { [weak self] _ in self?.changeCredentialMethod() }, for: .valueChanged)
    column.insertArrangedSubview(methodControl, at: max(0, column.arrangedSubviews.count - 1))
    methodControl.widthAnchor.constraint(lessThanOrEqualToConstant: 330).isActive = true
    column.setCustomSpacing(20, after: methodControl)

    unlockMethodSwitch.accessibilityIdentifier = "native.wallet.unlock.switch_method"
    var switchConfiguration = UIButton.Configuration.plain()
    // The 36-point visual content sits inside an invisible 44-point tap target.
    // The extra trailing four points match the label's second reference gap.
    switchConfiguration.contentInsets = .init(top: 10, leading: 12, bottom: 10, trailing: 16)
    switchConfiguration.imagePlacement = .leading
    switchConfiguration.imagePadding = 4
    switchConfiguration.titleAlignment = .center
    unlockMethodSwitch.configuration = switchConfiguration
    unlockMethodSwitch.titleLabel?.numberOfLines = 0
    unlockMethodSwitch.titleLabel?.lineBreakMode = .byWordWrapping
    unlockMethodSwitch.titleLabel?.adjustsFontForContentSizeCategory = true
    unlockMethodSwitch.configurationUpdateHandler = { button in
      guard var configuration = button.configuration else { return }
      let ink = button.isEnabled
        ? IOSVaultFoundation.color(light: 0xFF2E3232, dark: 0xFFC2C3C3)
        : Self.methodSwitchDisabledInk
      configuration.baseForegroundColor = ink
      configuration.background.backgroundColor = .clear
      configuration.background.strokeColor = .clear
      configuration.background.backgroundColorTransformer = UIConfigurationColorTransformer { _ in .clear }
      configuration.imageColorTransformer = UIConfigurationColorTransformer { _ in ink }
      let traits = button.traitCollection
      configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
        var result = attributes
        let role = Self.methodSwitchTypography
        let font = role.font(compatibleWith: traits)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let height = max(font.ascender - font.descender,
          UIFontMetrics(forTextStyle: .body).scaledValue(for: role.lineHeight, compatibleWith: traits))
        paragraph.minimumLineHeight = height
        paragraph.maximumLineHeight = height
        result.font = font
        result.kern = role.tracking
        result.paragraphStyle = paragraph
        result.foregroundColor = ink
        return result
      }
      button.alpha = 1
      button.configuration = configuration
    }
    NSLayoutConstraint.activate([
      unlockMethodSwitch.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      unlockMethodSwitch.widthAnchor.constraint(greaterThanOrEqualToConstant: 96),
    ])
    unlockMethodSwitch.addAction(UIAction { [weak self] _ in
      guard let self, self.isStandaloneUnlock, self.acceptingInput else { return }
      self.methodControl.selectedSegmentIndex = self.credentialMethod == .pin ? 1 : 0
      self.changeCredentialMethod()
      self.refreshCountdown()
    }, for: .touchUpInside)
    if isStandaloneUnlock {
      unlockActions.axis = .vertical
      unlockActions.alignment = .center
      unlockActions.spacing = 12
      unlockActions.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(unlockActions)
    } else {
      column.insertArrangedSubview(unlockMethodSwitch, at: max(0, column.arrangedSubviews.count - 1))
    }

    indicators.translatesAutoresizingMaskIntoConstraints = false
    feedbackLabel.translatesAutoresizingMaskIntoConstraints = false
    centerMarks = indicators.centerYAnchor.constraint(equalTo: indicatorContainer.centerYAnchor)
    topMarks = indicators.topAnchor.constraint(equalTo: indicatorContainer.topAnchor, constant: 12)
    NSLayoutConstraint.activate([
      indicatorContainer.widthAnchor.constraint(equalTo: column.widthAnchor),
      indicators.centerXAnchor.constraint(equalTo: indicatorContainer.centerXAnchor),
      indicators.topAnchor.constraint(greaterThanOrEqualTo: indicatorContainer.topAnchor, constant: 12),
      centerMarks,
      feedbackLabel.topAnchor.constraint(equalTo: indicators.bottomAnchor, constant: 6),
      feedbackLabel.leadingAnchor.constraint(equalTo: indicatorContainer.leadingAnchor, constant: 8),
      feedbackLabel.trailingAnchor.constraint(equalTo: indicatorContainer.trailingAnchor, constant: -8),
      feedbackLabel.bottomAnchor.constraint(lessThanOrEqualTo: indicatorContainer.bottomAnchor, constant: -12),
    ])

    keypad.axis = .vertical
    keypad.spacing = 16
    keypad.translatesAutoresizingMaskIntoConstraints = false
    for row in [[1, 2, 3], [4, 5, 6], [7, 8, 9]] {
      keypad.addArrangedSubview(keypadRow(row.map(digitButton)))
    }
    let zeroRow = UIStackView()
    zeroRow.axis = .horizontal
    zeroRow.distribution = .fillEqually
    zeroRow.spacing = 24
    zeroRow.addArrangedSubview(UIView())
    zeroRow.addArrangedSubview(digitButton(0))
    let erase = UIButton(type: .system)
    erase.setImage(UIImage(systemName: "delete.backward.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 28)), for: .normal)
    erase.tintColor = IOSRecoveryStyle.heading
    eraseControl = erase
    erase.accessibilityLabel = IOSNativeCopy.walletPINDelete
    constrainKeyHeight(erase)
    erase.addAction(UIAction { [weak self] _ in self?.removeDigit() }, for: .touchUpInside)
    zeroRow.addArrangedSubview(erase)
    keypad.addArrangedSubview(zeroRow)
    keypadArea.addArrangedSubview(keypad)
    keypadArea.axis = .vertical
    keypadArea.spacing = 0
    keypadArea.translatesAutoresizingMaskIntoConstraints = false
    if isStandaloneUnlock { unlockActions.addArrangedSubview(keypadArea) }
    else { view.addSubview(keypadArea) }

    passwordArea.axis = .vertical
    passwordArea.spacing = 10
    passwordArea.isLayoutMarginsRelativeArrangement = true
    passwordArea.directionalLayoutMargins = NSDirectionalEdgeInsets(
      top: 24, leading: 0, bottom: 0, trailing: 0)
    passwordArea.translatesAutoresizingMaskIntoConstraints = false
    configurePasswordField(passwordField, label: "Password",
      identifier: "native.wallet.password.input", returnKey: isSetupMethodFlow ? .next : .continue)
    configurePasswordField(passwordConfirmationField, label: "Enter it again",
      identifier: "native.wallet.password.confirmation", returnKey: .done)
    passwordField.addTarget(self, action: #selector(passwordChanged), for: .editingChanged)
    passwordConfirmationField.addTarget(self, action: #selector(passwordChanged), for: .editingChanged)
    passwordContinue.accessibilityIdentifier = "native.wallet.password.continue"
    passwordContinue.addAction(UIAction { [weak self] _ in self?.submitPassword() }, for: .touchUpInside)
    passwordArea.addArrangedSubview(passwordField)
    passwordArea.addArrangedSubview(passwordConfirmationField)
    passwordArea.setCustomSpacing(16, after: passwordConfirmationField)
    passwordRules.axis = .vertical
    passwordRules.spacing = 10
    [passwordMinimumRule, passwordMixedRule].forEach {
      $0.numberOfLines = 0
      $0.reservesLine = true
      $0.setContentCompressionResistancePriority(.required, for: .vertical)
      passwordRules.addArrangedSubview($0)
    }
    passwordArea.addArrangedSubview(passwordRules)
    passwordFeedback.accessibilityIdentifier = "native.wallet.password.feedback"
    passwordFeedback.setContentCompressionResistancePriority(.required, for: .vertical)
    passwordFeedback.setContentHuggingPriority(.required, for: .vertical)
    passwordArea.addArrangedSubview(passwordFeedback)
    column.insertArrangedSubview(passwordArea, at: column.arrangedSubviews.count - 1)
    column.addArrangedSubview(credentialSpacer)
    column.setCustomSpacing(24, after: credentialSpacer)
    passwordContinue.useTypography(IOSVaultFoundation.headline)
    do {
      passwordContinue.translatesAutoresizingMaskIntoConstraints = false
      if isStandaloneUnlock {
        unlockActions.addArrangedSubview(passwordContinue)
        unlockActions.addArrangedSubview(unlockMethodSwitch)
        NSLayoutConstraint.activate([
          unlockActions.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
          unlockActions.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
          unlockMethodSwitch.widthAnchor.constraint(lessThanOrEqualTo: unlockActions.widthAnchor),
        ])
      } else { view.addSubview(passwordContinue) }
      let preferredWidth = passwordContinue.widthAnchor.constraint(equalTo: column.widthAnchor)
      preferredWidth.priority = .defaultHigh
      let bottomActions: UIView = isStandaloneUnlock ? unlockActions : passwordContinue
      passwordContinueBottom = bottomActions.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
      passwordContinueRestingBottom = bottomActions.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
      NSLayoutConstraint.activate([
        preferredWidth,
        passwordContinue.centerXAnchor.constraint(equalTo: column.centerXAnchor),
        passwordContinue.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor),
        passwordContinue.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
        passwordContinue.heightAnchor.constraint(greaterThanOrEqualToConstant: 54),
      ])
      view.keyboardLayoutGuide.setConstraints([passwordContinueBottom], activeWhenAwayFrom: .top)
      view.keyboardLayoutGuide.setConstraints([passwordContinueRestingBottom], activeWhenNearEdge: .top)
      scrollToPasswordContinue = scroll.bottomAnchor.constraint(equalTo: bottomActions.topAnchor, constant: -12)
    }
    let fillPasswordWidth = passwordArea.widthAnchor.constraint(equalTo: column.widthAnchor)
    fillPasswordWidth.priority = .defaultHigh
    let collapseSpacer = credentialSpacer.heightAnchor.constraint(equalToConstant: 0)
    collapseSpacer.priority = .fittingSizeLevel
    NSLayoutConstraint.activate([
      fillPasswordWidth,
      collapseSpacer,
      passwordArea.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor),
      passwordArea.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
      passwordField.heightAnchor.constraint(
        greaterThanOrEqualToConstant: 72),
      passwordConfirmationField.heightAnchor.constraint(
        greaterThanOrEqualToConstant: 72),
    ])
    column.setCustomSpacing(24, after: passwordArea)

    shield.translatesAutoresizingMaskIntoConstraints = false
    shield.backgroundColor = Self.padCanvas
    shield.accessibilityElementsHidden = true
    view.addSubview(shield)
    let fitViewport = column.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor, constant: -16)
    fitViewport.priority = .defaultHigh
    keypadWidth = keypadArea.widthAnchor.constraint(equalToConstant: 276)
    keypadBottom = keypadArea.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -36)
    scrollToKeypadBottom = scroll.bottomAnchor.constraint(equalTo: keypadArea.topAnchor)
    scrollToKeyboardBottom = scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
    NSLayoutConstraint.activate([
      fitViewport,
      header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      header.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 10),
      header.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -10),
      header.heightAnchor.constraint(greaterThanOrEqualToConstant: setupProgress == nil ? 44 : 52),
      scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      column.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
      column.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 24),
      column.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -24),
      column.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -48),
      column.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
      column.heightAnchor.constraint(greaterThanOrEqualTo: scroll.frameLayoutGuide.heightAnchor, constant: -16),
      keypadArea.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
      keypadWidth,
      shield.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      shield.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      shield.topAnchor.constraint(equalTo: view.topAnchor),
      shield.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    keypadBottom.isActive = !isStandaloneUnlock
    applyPhaseCopy()
    entryAppearance.prepare([header, scroll, isStandaloneUnlock ? unlockActions : keypadArea], over: view)
    observers.append(NotificationCenter.default.addObserver(
      forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.finish(.failure(.cancelled)) })
    if #unavailable(iOS 17.0) {
      observers.append(NotificationCenter.default.addObserver(
        forName: UIScreen.capturedDidChangeNotification, object: nil, queue: .main
      ) { [weak self] _ in self?.captureChanged() })
    } else {
      registerForTraitChanges([UITraitSceneCaptureState.self]) {
        (owner: IOSWalletPINViewController, _: UITraitCollection) in
        owner.captureChanged()
      }
    }
    beginCountdownIfNeeded()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    setNeedsStatusBarAppearanceUpdate()
  }

  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
      setNeedsStatusBarAppearanceUpdate()
      updatePasswordFieldOutlines()
      refreshIndicators()
    }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let compact = view.bounds.width < 360 &&
      traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    let availableKeyWidth = max(44, (view.safeAreaLayoutGuide.layoutFrame.width - 96) / 3)
    let spacing: CGFloat = compact ? 4 : 16
    let actionWidth = max(1, view.safeAreaLayoutGuide.layoutFrame.width - 48)
    let switchHeight = max(44, unlockMethodSwitch.systemLayoutSizeFitting(
      CGSize(width: actionWidth, height: 0), withHorizontalFittingPriority: .required,
      verticalFittingPriority: .fittingSizeLevel).height)
    let heroHeight = 56 + 28 + copyHeight(prompt: promptLabel, detail: detailLabel, width: actionWidth) + 54 + 32
    let availableKeyHeight = max(44, (view.safeAreaLayoutGuide.layoutFrame.height - header.bounds.height
      - heroHeight - switchHeight - 12 - 16 - 3 * spacing) / 4)
    let size: CGFloat = isStandaloneUnlock
      ? min(compact ? 48 : 76, availableKeyWidth, availableKeyHeight) : (compact ? 48 : 76)
    let keyboardVisible = view.keyboardLayoutGuide.layoutFrame.height > view.safeAreaInsets.bottom + 1
    passwordContinueBottom.constant = keyboardVisible ? -16 : -max(16 - view.safeAreaInsets.bottom, 0)
    passwordContinueRestingBottom.constant = -max(16 - view.safeAreaInsets.bottom, 0)
    let compactHeading = !isStandaloneUnlock && (compact || countdownDeadline != nil ||
      (credentialMethod == .password && keyboardVisible))
    promptMarkHeight.constant = compactHeading ? 36 : 56
    let markGap: CGFloat = compactHeading ? 12 : 28
    if column.customSpacing(after: promptMark) != markGap { column.setCustomSpacing(markGap, after: promptMark) }
    if keySize != size {
      keySize = size
      keypadWidth.constant = 3 * size + 48
      keypad.spacing = spacing
      keypadBottom.constant = compact ? -12 : -36
      keyHeights.forEach { $0.constant = size }
      centerMarks.isActive = !compact
      topMarks.isActive = compact
    }
    updatePhaseCopySlotHeight()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    attachedScene = view.window?.windowScene
    if let refusal = displayRefusal() { finish(.failure(refusal)); return }
    shield.isHidden = true
    if isStandaloneUnlock { unlockMark.isPrivacyCovered = unlockBiometricSurface != nil }
    if unlockBiometricSurface != nil { return }
    entryAppearance.reveal([header, scroll, isStandaloneUnlock ? unlockActions : keypadArea]) { [weak self] in
      guard let self, self.isStandaloneUnlock, !self.closed else { return }
      // Reveal is deferred until a covered display boundary. Wake the mark
      // after the ancestor's model alpha actually changes, rather than earlier.
      self.unlockMark.setNeedsLayout()
      self.unlockMark.layoutIfNeeded()
    }
    if credentialMethod == .password, keypadEnabled {
      passwordField.becomeFirstResponder()
    }
    UIAccessibility.post(notification: .screenChanged, argument: credentialAccessibilityFocus)
  }

  override func viewWillDisappear(_ animated: Bool) {
    shield.isHidden = false
    view.bringSubviewToFront(shield)
    if isStandaloneUnlock { unlockMark.isPrivacyCovered = true }
    super.viewWillDisappear(animated)
  }

  private func stylePrompt(_ label: UILabel) {
    label.textAlignment = .center
    label.textColor = IOSRecoveryStyle.heading
    label.accessibilityTraits.insert(.header)
    label.setContentCompressionResistancePriority(.required, for: .vertical)
    label.setContentHuggingPriority(.required, for: .vertical)
  }

  private func makePhaseMeasurement(for purpose: IOSWalletPINPurpose) -> UIStackView {
    let prompt = IOSNativeTextLabel(role: IOSVaultFoundation.title)
    prompt.text = purpose.prompt
    stylePrompt(prompt)
    let detail = IOSNativeTextLabel(role: IOSVaultFoundation.body)
    detail.text = purpose.detail
    detail.textAlignment = .center
    let stack = UIStackView(arrangedSubviews: [prompt, detail])
    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = 12
    stack.alpha = 0
    stack.isUserInteractionEnabled = false
    stack.accessibilityElementsHidden = true
    stack.translatesAutoresizingMaskIntoConstraints = false
    return stack
  }

  private func copyHeight(prompt: UILabel, detail: UILabel, width: CGFloat) -> CGFloat {
    let promptHeight = prompt.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
    guard detail.text?.isEmpty == false else { return promptHeight }
    let waitHeight = delayExplanation.isHidden ? 0 : 12 +
      delayExplanation.sizeThatFits(CGSize(width: min(420, width), height: .greatestFiniteMagnitude)).height
    return promptHeight + 12 +
      detail.sizeThatFits(CGSize(width: min(330, width), height: .greatestFiniteMagnitude)).height + waitHeight
  }

  private func updatePhaseCopySlotHeight() {
    let width = phaseCopySlot.bounds.width
    guard !measuringPhaseCopy, width > 0 else { return }
    measuringPhaseCopy = true
    defer { measuringPhaseCopy = false }
    var height = copyHeight(prompt: promptLabel, detail: detailLabel, width: width)
    if purpose == .set || purpose == .confirm {
      for stack in phaseMeasurementStacks {
        guard let prompt = stack.arrangedSubviews.first as? UILabel,
              let detail = stack.arrangedSubviews.last as? UILabel else { continue }
        height = max(height, copyHeight(prompt: prompt, detail: detail, width: width))
      }
    }
    let rounded = ceil(height)
    guard abs(phaseCopySlotHeightConstraint.constant - rounded) > 0.5 else { return }
    phaseCopySlotHeightConstraint.constant = rounded
    view.setNeedsLayout()
  }

  private func keypadRow(_ buttons: [UIButton]) -> UIStackView {
    let row = UIStackView(arrangedSubviews: buttons)
    row.axis = .horizontal
    row.distribution = .fillEqually
    row.spacing = 24
    return row
  }
  private func constrainKeyHeight(_ button: UIButton) {
    let height = button.heightAnchor.constraint(equalToConstant: keySize)
    height.isActive = true
    keyHeights.append(height)
  }

  private func digitButton(_ value: Int) -> UIButton {
    let button = IOSWalletPINDigitButton(type: .custom)
    button.setTitle(String(value), for: .normal)
    button.titleLabel?.font = IOSWalletPINDigitButton.digitFont(for: traitCollection)
    button.setTitleColor(IOSRecoveryStyle.heading, for: .normal)
    button.setTitleColor(IOSRecoveryStyle.secondary, for: .disabled)
    constrainKeyHeight(button)
    button.backgroundColor = IOSWalletPINDigitButton.surface
    button.layer.cornerRadius = 38
    button.layer.shadowColor = UIColor.black.cgColor
    button.layer.shadowOpacity = traitCollection.userInterfaceStyle == .dark ? 0 : 0.05
    button.layer.shadowRadius = 4
    button.layer.shadowOffset = CGSize(width: 0, height: 2)
    button.addAction(UIAction { [weak self] _ in self?.append(UInt8(value)) }, for: .touchUpInside)
    keypadControls.append(button)
    return button
  }

  private func configurePasswordField(
    _ field: IOSWalletPasswordField,
    label: String,
    identifier: String,
    returnKey: UIReturnKeyType
  ) {
    field.delegate = self
    field.isSecureTextEntry = true
    field.textContentType = UITextContentType(rawValue: "com.keplr.vizor.vault.credential")
    field.inputAssistantItem.leadingBarButtonGroups = []
    field.inputAssistantItem.trailingBarButtonGroups = []
    field.autocapitalizationType = .none
    field.autocorrectionType = .no
    field.spellCheckingType = .no
    field.smartDashesType = .no
    field.smartQuotesType = .no
    field.smartInsertDeleteType = .no
    field.keyboardType = .asciiCapable
    field.returnKeyType = returnKey
    field.clearButtonMode = .never
    field.accessibilityLabel = label
    field.accessibilityIdentifier = identifier
    field.borderStyle = .none
    field.backgroundColor = IOSRecoveryStyle.base
    field.textColor = IOSRecoveryStyle.heading
    field.layer.cornerRadius = IOSVaultFoundation.rowRadius
    field.layer.borderWidth = 1
    field.layer.borderColor = IOSRecoveryStyle.controlOutline.resolvedColor(with: traitCollection).cgColor
    do {
      field.installPersistentLabel(label)
      field.attributedPlaceholder = nil
      field.layer.shadowColor = UIColor.black.cgColor
      field.layer.shadowOpacity = 0.08
      field.layer.shadowRadius = 8
      field.layer.shadowOffset = CGSize(width: 0, height: 3)
    }
    field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 16, height: 1))
    field.leftViewMode = .always
    let reveal = UIButton(type: .system)
    reveal.setImage(IOSVaultIcon.eye.image, for: .normal)
    reveal.tintColor = IOSRecoveryStyle.secondary
    reveal.accessibilityLabel = "Show \(label.lowercased())"
    reveal.addAction(UIAction { [weak field] _ in
      guard let field, field.isEnabled else { return }
      field.setCredentialRevealed(field.isSecureTextEntry)
    }, for: .touchUpInside)
    reveal.frame = CGRect(x: 0, y: 0, width: 48, height: 48)
    field.rightView = reveal
    field.rightViewMode = .always
    field.installRevealControl(reveal, credentialLabel: label.lowercased())
    field.font = IOSVaultFoundation.body.font(compatibleWith: traitCollection)
    field.adjustsFontForContentSizeCategory = true
  }

  private func concealPasswordFields() {
    passwordField.concealCredential()
    passwordConfirmationField.concealCredential()
  }

  private func passwordRuleState() -> (
    longEnough: Bool, mixed: Bool, matches: Bool, mismatch: Bool
  ) {
    var first = Array((passwordField.text ?? "").utf8)
    var second = Array((passwordConfirmationField.text ?? "").utf8)
    defer {
      first.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
      second.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    }
    let visible = first.allSatisfy { (0x21...0x7e).contains($0) }
    let mixed = visible && first.contains { (65...90).contains($0) || (97...122).contains($0) }
      && first.contains { (48...57).contains($0) }
      && first.contains { !((48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)) }
    let matches = !second.isEmpty && first == second
    return (first.count >= IOSWalletPIN.passwordMinimum, mixed, matches,
      !second.isEmpty && second.count >= first.count && !matches)
  }

  private func updatePasswordRules() {
    let state = passwordRuleState()
    func update(_ label: UILabel, _ text: String, _ valid: Bool) {
      label.text = "\(valid ? "✓" : "○")  \(text)"
      label.textColor = valid ? IOSVaultFoundation.color(
        light: IOSVaultFoundation.Light.ok, dark: IOSVaultFoundation.Dark.ok)
        : IOSRecoveryStyle.secondary
    }
    update(passwordMinimumRule, "At least 8 characters", state.longEnough)
    update(passwordMixedRule, "English letters, numbers and symbols", state.mixed)
    updatePasswordFieldOutlines(state: state)
    passwordContinue.isEnabled = keypadEnabled && state.longEnough && state.mixed && state.matches
  }

  private func updatePasswordFieldOutlines(
    state: (longEnough: Bool, mixed: Bool, matches: Bool, mismatch: Bool)? = nil
  ) {
    guard isSetupMethodFlow else {
      passwordField.layer.borderWidth = passwordField.isFirstResponder ? 3 : 1
      passwordField.layer.borderColor = (passwordField.isFirstResponder ? IOSRecoveryStyle.heading : IOSRecoveryStyle.controlOutline)
        .resolvedColor(with: traitCollection).cgColor
      passwordConfirmationField.layer.borderWidth = 1
      passwordConfirmationField.layer.borderColor = IOSRecoveryStyle.controlOutline
        .resolvedColor(with: traitCollection).cgColor
      return
    }
    let current = state ?? passwordRuleState()
    let inactive = UIColor.clear.cgColor
    let focused = IOSRecoveryStyle.heading.resolvedColor(with: traitCollection).cgColor
    passwordField.layer.borderWidth = passwordField.isFirstResponder ? 2 : 1
    passwordField.layer.borderColor = passwordField.isFirstResponder ? focused : inactive
    if current.mismatch {
      passwordConfirmationField.layer.borderWidth = 2
      passwordConfirmationField.layer.borderColor = Self.danger
        .resolvedColor(with: traitCollection).cgColor
    } else {
      passwordConfirmationField.layer.borderWidth = passwordConfirmationField.isFirstResponder ? 2 : 1
      passwordConfirmationField.layer.borderColor = passwordConfirmationField.isFirstResponder
        ? focused : inactive
    }
  }

  private func changeCredentialMethod() {
    guard allowsMethodSelection, acceptingInput else { return }
    credentialMethod = methodControl.selectedSegmentIndex == 0 ? .pin : .password
    pin.erase()
    pin = IOSWalletPIN(method: credentialMethod)
    passwordField.text = nil
    passwordConfirmationField.text = nil
    concealPasswordFields()
    presentedPINCount = 0
    applyPhaseCopy()
  }

  @objc private func passwordChanged() {
    guard credentialMethod == .password else { return }
    if isSetupMethodFlow { updatePasswordRules() }
    else { passwordContinue.isEnabled = keypadEnabled && passwordCandidateIsValid }
  }

  func textFieldDidBeginEditing(_ textField: UITextField) {
    guard textField === passwordField || textField === passwordConfirmationField else { return }
    updatePasswordFieldOutlines()
  }

  func textFieldDidEndEditing(_ textField: UITextField) {
    guard textField === passwordField || textField === passwordConfirmationField else { return }
    updatePasswordFieldOutlines()
  }

  private var passwordCandidateIsValid: Bool {
    guard let text = passwordField.text else { return false }
    var bytes = Array(text.utf8)
    defer {
      bytes.withUnsafeMutableBytes {
        _ = memset_s($0.baseAddress, $0.count, 0, $0.count)
      }
    }
    return bytes.count >= IOSWalletPIN.passwordMinimum && bytes.count <= IOSWalletPIN.passwordMaximum &&
      bytes.allSatisfy { (0x21...0x7e).contains($0) } &&
      bytes.contains { (65...90).contains($0) || (97...122).contains($0) } &&
      bytes.contains { (48...57).contains($0) } &&
      bytes.contains { !((48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)) }
  }

  private func submitPassword() {
    guard !closed, acceptingInput, keypadEnabled, credentialMethod == .password,
          let text = passwordField.text else { return }
    if isSetupMethodFlow {
      let state = passwordRuleState()
      guard state.longEnough, state.mixed, state.matches else {
        updatePasswordRules(); return
      }
    }
    let submitted = IOSWalletPIN(method: .password)
    guard submitted.setPassword(text) else { return }
    passwordField.text = nil
    passwordConfirmationField.text = nil
    concealPasswordFields()
    passwordField.resignFirstResponder()
    passwordConfirmationField.resignFirstResponder()
    pin.erase()
    pin = submitted
    submitPIN()
  }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    if isSetupMethodFlow, textField === passwordField {
      passwordConfirmationField.becomeFirstResponder()
    } else if isSetupMethodFlow {
      submitPassword()
    } else if passwordCandidateIsValid { submitPassword() }
    return false
  }

  func textField(
    _ textField: UITextField,
    editMenuForCharactersIn range: NSRange,
    suggestedActions: [UIMenuElement]
  ) -> UIMenu? {
    UIMenu(children: [])
  }

  @available(iOS 26.0, *)
  func textField(
    _ textField: UITextField,
    editMenuForCharactersInRanges ranges: [NSValue],
    suggestedActions: [UIMenuElement]
  ) -> UIMenu? {
    UIMenu(children: [])
  }

  func textField(
    _ textField: UITextField,
    shouldChangeCharactersIn range: NSRange,
    replacementString string: String
  ) -> Bool {
    guard textField === passwordField || textField === passwordConfirmationField else { return false }
    // Permit only individual hardware/software keyboard edits. This rejects
    // paste, drag/drop, Contacts insertion and replacement suggestions.
    guard string.isEmpty || (range.length == 0 && string.unicodeScalars.count == 1) else { return false }
    guard string.isEmpty || string.utf8.allSatisfy({ (0x21...0x7e).contains($0) }) else {
      return false
    }
    let currentCount = textField.text?.utf8.count ?? 0
    return string.isEmpty || currentCount - range.length + string.utf8.count <= IOSWalletPIN.passwordMaximum
  }
  private func append(_ digit: UInt8) {
    guard !closed, acceptingInput, displayRefusal() == nil, pin.append(digit) else { return }
    if feedback == .duplicate {
      feedback = .none
      feedbackLabel.text = nil
    }
    presentedPINCount = pin.length
    refreshIndicators()
    if pin.isComplete {
      beginCompletedPINPresentation()
      submitPIN()
    }
  }
  private func removeDigit() {
    guard !closed, acceptingInput else { return }
    pin.removeLast()
    presentedPINCount = pin.length
    refreshIndicators()
  }
  private func refreshIndicators() {
    for (index, slot) in indicators.arrangedSubviews.enumerated() {
      guard let mark = slot.subviews.first else { continue }
      let filled = index < presentedPINCount
      mark.backgroundColor = feedback == .duplicate
        ? Self.danger : (filled ? IOSRecoveryStyle.heading : Self.emptyDotFill)
    }
    indicators.accessibilityValue = IOSNativeCopy.walletPINProgress(presentedPINCount)
    updateEraseControl()
  }
  private func beginCompletedPINPresentation() {
    completedPINDisplayLink?.invalidate()
    completedPINDisplayTicksRemaining = 2
    let link = CADisplayLink(target: self, selector: #selector(completedPINDisplayTick))
    completedPINDisplayLink = link
    link.add(to: .main, forMode: .common)
  }
  @objc private func completedPINDisplayTick() {
    guard completedPINDisplayTicksRemaining > 1 else {
      completedPINDisplayLink?.invalidate()
      completedPINDisplayLink = nil
      completedPINDisplayTicksRemaining = 0
      if let reduceMotion = pendingPhaseReduceMotion {
        let contentOffset = pendingPhaseContentOffset ?? scroll.contentOffset
        pendingPhaseReduceMotion = nil
        pendingPhaseContentOffset = nil
        commitPhasePresentation(
          reduceMotion: reduceMotion, preserving: contentOffset)
      }
      return
    }
    completedPINDisplayTicksRemaining -= 1
  }
  private func cancelCompletedPINPresentation() {
    completedPINDisplayLink?.invalidate()
    completedPINDisplayLink = nil
    completedPINDisplayTicksRemaining = 0
    pendingPhaseReduceMotion = nil
    pendingPhaseContentOffset = nil
  }
  private func prepareCountdownDeadlineIfNeeded() {
    guard case .delayed(let milliseconds) = feedback else { return }
    countdownDeadline = IOSMonotonicClock.now() + TimeInterval(milliseconds) / 1_000
  }
  private func beginCountdownIfNeeded() {
    guard case .delayed = feedback else { return }
    if countdownDeadline == nil { prepareCountdownDeadlineIfNeeded() }
    setKeypadEnabled(false)
    refreshCountdown()
    guard countdownDeadline != nil else { return }
    let timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
      self?.refreshCountdown()
    }
    timer.tolerance = 0.025
    countdownTimer = timer
  }
  private func refreshCountdown() {
    guard let countdownDeadline else { return }
    let remaining = max(0, countdownDeadline - IOSMonotonicClock.now())
    if remaining <= 0 {
      countdownTimer?.invalidate()
      countdownTimer = nil
      self.countdownDeadline = nil
      feedback = .none
      applyPhaseCopy()
      return
    }
    let seconds = Int(ceil(remaining))
    let text = IOSNativeCopy.walletPINRetryCountdown(minutes: seconds / 60, seconds: seconds % 60)
    detailLabel.text = text
    detailLabel.textColor = Self.danger
    detailLabel.isHidden = false
    delayExplanation.isHidden = false
    feedbackLabel.text = nil
    updatePhaseCopySlotHeight()
    updatePasswordFeedback()
  }

  private func updatePasswordFeedback() {
    passwordFeedback.text = feedbackLabel.text
    passwordFeedback.textColor = feedbackLabel.textColor
    passwordFeedback.isHidden = passwordFeedback.text?.isEmpty != false
  }
  private func setKeypadEnabled(_ enabled: Bool) {
    keypadEnabled = enabled
    unlockMethodSwitch.isEnabled = acceptingInput
    unlockMethodSwitch.alpha = 1
    passwordField.isEnabled = enabled
    passwordConfirmationField.isEnabled = enabled
    if isSetupMethodFlow { updatePasswordRules() }
    else { passwordContinue.isEnabled = enabled && passwordCandidateIsValid }
    if isStandaloneUnlock, var configuration = passwordContinue.configuration {
      configuration.showsActivityIndicator = !acceptingInput && credentialMethod == .password
      configuration.imagePlacement = .leading
      configuration.imagePadding = 8
      passwordContinue.configuration = configuration
    }
    for button in keypadControls {
      button.isEnabled = enabled
      button.alpha = enabled ? 1 : 0.45
    }
    updateEraseControl()
  }

  private func updateEraseControl() {
    let visible = presentedPINCount > 0
    eraseControl?.alpha = visible ? (keypadEnabled ? 1 : 0.45) : 0
    eraseControl?.isEnabled = visible && keypadEnabled
    eraseControl?.isAccessibilityElement = visible
  }
  private func displayRefusal() -> IOSVaultFailure? {
    #if DEBUG
    if let testDisplayRefusal { return testDisplayRefusal() }
    if let testDisplaySafety { return testDisplaySafety() ? nil : .screenCaptureActive }
    #endif
    guard UIApplication.shared.applicationState == .active,
          let scene = attachedScene ?? view.window?.windowScene,
          scene.activationState == .foregroundActive else { return .inactive }
    return scene.screen.isCaptured ? .screenCaptureActive : nil
  }
  private func captureChanged() {
    guard !closed, let refusal = displayRefusal() else { return }
    if refusal == .inactive, (presentingSetupBiometrics || inFlightCancellation != nil),
       let scene = attachedScene, scene === view.window?.windowScene,
       !scene.screen.isCaptured {
      // The scene privacy cover owns temporary OS-prompt inactivity. The
      // background observer still retires this exact credential presentation.
      return
    }
    finish(.failure(refusal))
  }
  private func requestBack() {
    precondition(Thread.isMainThread)
    guard !closed, acceptingInput, !presentingSetupBiometrics, back.isEnabled else { return }
    if isSetupMethodFlow, purpose == .set, let setupMethodBackAction {
      acceptingInput = false
      setKeypadEnabled(false)
      pin.erase()
      passwordField.text = nil
      passwordConfirmationField.text = nil
      concealPasswordFields()
      passwordField.resignFirstResponder()
      passwordConfirmationField.resignFirstResponder()
      presentedPINCount = 0
      refreshIndicators()
      setupMethodBackAction()
      return
    }
    guard purpose == .confirm, acceptingInput, let phaseBackAction else {
      finish(.failure(.cancelled))
      return
    }
    // Confirmation Back is a phase reversal inside the same native window,
    // not a terminal dismissal. Erase the partial secret and stop admission
    // before notifying the owner; it either replaces this controller with Set
    // immediately or finishes the presentation under its existing lifecycle.
    acceptingInput = false
    setKeypadEnabled(false)
    pin.erase()
    passwordField.text = nil
    passwordConfirmationField.text = nil
    concealPasswordFields()
    passwordField.resignFirstResponder()
    passwordConfirmationField.resignFirstResponder()
    presentedPINCount = 0
    refreshIndicators()
    self.phaseBackAction = nil
    phaseBackAction()
  }
  private func submitPIN() {
    guard !closed, acceptingInput else { return }
    acceptingInput = false
    setKeypadEnabled(false)
    back.isEnabled = false
    if isStandaloneUnlock { UIAccessibility.post(notification: .announcement, argument: "Please wait") }
    let submitted = pin
    pin = IOSWalletPIN(method: credentialMethod)
    let callback = completion
    completion = nil
    inFlightCancellation = callback
    callback?(.success(submitted))
  }
  private func finish(_ result: Result<IOSWalletPIN, IOSVaultFailure>) {
    guard !closed else { return }
    closed = true
    countdownTimer?.invalidate()
    countdownTimer = nil
    countdownDeadline = nil
    cancelCompletedPINPresentation()
    shield.isHidden = false
    view.bringSubviewToFront(shield)
    if isStandaloneUnlock { unlockMark.isPrivacyCovered = true }
    entryAppearance.conceal()
    passwordField.text = nil
    passwordConfirmationField.text = nil
    concealPasswordFields()
    passwordField.resignFirstResponder()
    passwordConfirmationField.resignFirstResponder()
    phaseAnimator?.stopAnimation(true)
    phaseAnimator = nil
    observers.forEach(NotificationCenter.default.removeObserver)
    observers.removeAll()
    let callback = completion ?? inFlightCancellation
    completion = nil
    inFlightCancellation = nil
    phaseBackAction = nil
    setupMethodBackAction = nil
    let handoff = entryPresentationHandoff
    entryPresentationHandoff = nil
    if case .failure = result { pin.erase() }
    let retained = handoff?(self) == true
    callback?(result)
    if !retained { dismissWithGroundCover() }
  }

  func replace(
    purpose: IOSWalletPINPurpose,
    walletName: String? = nil,
    feedback: IOSWalletPINFeedback,
    phaseBackAction: (() -> Void)? = nil,
    credentialMethod: IOSWalletCredentialMethod? = nil,
    completion: @escaping Completion,
    reduceMotion: Bool = UIAccessibility.isReduceMotionEnabled
  ) {
    precondition(Thread.isMainThread)
    guard !closed else {
      completion(.failure(.inactive)); return
    }
    let contentOffset = scroll.contentOffset
    phaseAnimator?.stopAnimation(true)
    phaseAnimator = nil
    countdownTimer?.invalidate()
    countdownTimer = nil
    countdownDeadline = nil
    pin.erase()
    if let credentialMethod {
      self.credentialMethod = credentialMethod
      methodControl.selectedSegmentIndex = credentialMethod == .pin ? 0 : 1
    }
    pin = IOSWalletPIN(method: self.credentialMethod)
    passwordField.text = nil
    passwordConfirmationField.text = nil
    concealPasswordFields()
    self.purpose = purpose
    self.walletName = walletName
    self.feedback = feedback
    self.phaseBackAction = purpose == .confirm ? phaseBackAction : nil
    presentingSetupBiometrics = false
    unlockBiometricSurface?.removeFromSuperview()
    unlockBiometricSurface = nil
    if isStandaloneUnlock {
      unlockMark.symbol = .vault
      unlockMark.isPrivacyCovered = false
    }
    [header, scroll, keypadArea, unlockActions].forEach { $0.accessibilityElementsHidden = false }
    self.completion = completion
    inFlightCancellation = nil
    acceptingInput = true
    prepareCountdownDeadlineIfNeeded()
    if completedPINDisplayLink != nil {
      pendingPhaseReduceMotion = reduceMotion
      pendingPhaseContentOffset = contentOffset
      return
    }
    commitPhasePresentation(reduceMotion: reduceMotion, preserving: contentOffset)
  }

  private func commitPhasePresentation(
    reduceMotion: Bool,
    preserving contentOffset: CGPoint
  ) {
    presentedPINCount = pin.length
    applyPhaseCopy()
    refreshIndicators()
    beginCountdownIfNeeded()
    presentMismatchSignal(reduceMotion: reduceMotion)
    #if DEBUG
    testPhaseChanged?(purpose, feedback)
    #endif
    // A set/confirm or retry step is feedback inside one already-presented
    // keypad. Keep its navigation and input chrome physically stationary;
    // only the phase body (prompt, detail, dots, and feedback) changes.
    let content = [scroll]
    content.forEach { $0.layer.removeAllAnimations() }
    guard !reduceMotion else {
      content.forEach { $0.alpha = 1; $0.transform = .identity }
      UIAccessibility.post(notification: .screenChanged, argument: credentialAccessibilityFocus)
      restorePhaseContentOffset(contentOffset)
      return
    }
    content.forEach {
      $0.alpha = 0
      $0.transform = CGAffineTransform(translationX: 0, y: 12)
    }
    let animator = UIViewPropertyAnimator(duration: Self.phaseDuration, curve: .easeOut) {
      content.forEach { $0.alpha = 1; $0.transform = .identity }
    }
    phaseAnimator = animator
    animator.addCompletion { [weak self] _ in
      self?.phaseAnimator = nil
      UIAccessibility.post(notification: .screenChanged, argument: self?.credentialAccessibilityFocus)
      self?.restorePhaseContentOffset(contentOffset)
    }
    animator.startAnimation()
  }

  private func restorePhaseContentOffset(_ contentOffset: CGPoint) {
    scroll.setContentOffset(contentOffset, animated: false)
    guard credentialMethod == .password, !passwordFeedback.isHidden else { return }
    view.layoutIfNeeded()
    // Keep the complete line clear of the scroll view's 32pt bottom fade.
    let rect = passwordFeedback.convert(passwordFeedback.bounds, to: scroll)
      .insetBy(dx: 0, dy: -32)
    scroll.scrollRectToVisible(rect, animated: false)
  }

  private func presentMismatchSignal(reduceMotion: Bool) {
    indicators.layer.removeAnimation(forKey: "confirmation-mismatch")
    indicators.layer.removeAnimation(forKey: "retry-mismatch")
    let confirmation = feedback == .confirmationMismatch
    guard confirmation || feedback == .mismatch else { return }
    UINotificationFeedbackGenerator().notificationOccurred(.error)
    #if DEBUG
    if confirmation { testConfirmationMismatchSignaled?() }
    #endif
    guard !reduceMotion else { return }
    let animation = CAKeyframeAnimation(keyPath: "transform.translation.x")
    animation.values = [0, -8, 8, -6, 6, -3, 3, 0]
    animation.duration = 0.32
    animation.calculationMode = .cubic
    indicators.layer.add(animation,
      forKey: confirmation ? "confirmation-mismatch" : "retry-mismatch")
  }

  func finishPresentation(revealing: Bool = true) {
    precondition(Thread.isMainThread)
    guard !closed else { return }
    closed = true
    acceptingInput = false
    countdownTimer?.invalidate()
    countdownTimer = nil
    countdownDeadline = nil
    cancelCompletedPINPresentation()
    pin.erase()
    shield.isHidden = false
    view.bringSubviewToFront(shield)
    if isStandaloneUnlock { unlockMark.isPrivacyCovered = true }
    entryAppearance.conceal()
    passwordField.text = nil
    passwordConfirmationField.text = nil
    concealPasswordFields()
    passwordField.resignFirstResponder()
    passwordConfirmationField.resignFirstResponder()
    phaseAnimator?.stopAnimation(true)
    phaseAnimator = nil
    observers.forEach(NotificationCenter.default.removeObserver)
    observers.removeAll()
    completion = nil
    inFlightCancellation = nil
    phaseBackAction = nil
    setupMethodBackAction = nil
    let handoff = entryPresentationHandoff
    entryPresentationHandoff = nil
    // A closing recovery parent owns the one dismissal/reveal of its entire
    // native stack. Private input is already erased and concealed above.
    if revealing, handoff?(self) != true { dismissWithGroundCover() }
  }

  func beginSetupBiometricPrompt() {
    precondition(Thread.isMainThread)
    // This admitted phase must span both the LA callback and foreground handoff.
    presentingSetupBiometrics = true
    acceptingInput = false
    back.isHidden = true
    back.isEnabled = false
    back.isAccessibilityElement = false
    pin.erase()
    passwordField.text = nil
    passwordConfirmationField.text = nil
    concealPasswordFields()
    passwordField.resignFirstResponder()
    passwordConfirmationField.resignFirstResponder()
    setKeypadEnabled(false)
    setupProgress?.update(fraction: SetupProgressModel.biometrics)
  }

  func presentBiometricEnrollmentRetiredNotice(completion: @escaping () -> Void) {
    precondition(Thread.isMainThread)
    let alert = UIAlertController(
      title: "Biometrics need to be turned on again",
      message: "Your biometric enrollment changed. This action was completed using your PIN or password. You can turn biometrics on again in Settings.",
      preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completion() })
    present(alert, animated: true)
  }

  private func applyPhaseCopy() {
    if let setupProgress {
      let fraction: CGFloat
      switch (credentialMethod, purpose) {
      case (.pin, .confirm): fraction = SetupProgressModel.confirmPin
      case (.password, .confirm): fraction = SetupProgressModel.setPassword
      case (.pin, _): fraction = SetupProgressModel.setPin
      case (.password, _): fraction = SetupProgressModel.setPassword
      }
      setupProgress.update(fraction: fraction)
    }
    refreshIndicators()
    let credentialPrompt: String
    if credentialMethod == .password {
      switch purpose {
      case .unlock, .authorize: credentialPrompt = IOSNativeCopy.passwordEnterTitle
      case .current: credentialPrompt = IOSNativeCopy.passwordCurrentTitle
      case .set: credentialPrompt = IOSNativeCopy.passwordSetTitle
      case .confirm: credentialPrompt = IOSNativeCopy.passwordConfirmTitle
      case .delete: credentialPrompt = IOSNativeCopy.passwordDeleteTitle
      }
    } else {
      credentialPrompt = purpose.prompt
    }
    promptLabel.text = credentialPrompt
    promptLabel.accessibilityLabel = nil
    indicators.accessibilityLabel = credentialPrompt
    let detail: String?
    if purpose == .delete {
      detail = IOSNativeCopy.walletPINDeleteDetail(
        walletName: walletName.flatMap { $0.isEmpty ? nil : $0 }
          ?? IOSNativeCopy.walletPINDefaultWalletName)
    } else if credentialMethod == .password {
      switch purpose {
      case .set: detail = IOSNativeCopy.passwordRequirements
      case .confirm: detail = "Enter the same password again."
      case .unlock: detail = "Passwords are case-sensitive."
      case .current: detail = "To change how this vault unlocks."
      case .authorize, .delete: detail = authorizationDetail
      }
    } else {
      detail = authorizationDetail ?? purpose.detail
    }
    detailLabel.text = detail
    detailLabel.textColor = IOSRecoveryStyle.secondary
    detailLabel.isHidden = detail == nil
    delayExplanation.isHidden = countdownDeadline == nil
    back.isHidden = purpose == .unlock
    back.isEnabled = true
    back.isAccessibilityElement = purpose != .unlock
    let message = feedback.immediateMessage(for: credentialMethod)
    feedbackLabel.reservesLine = purpose != .unlock || feedback != .none
    feedbackLabel.text = message
    feedbackLabel.textColor = message == nil
      ? IOSRecoveryStyle.secondary : Self.danger
    setKeypadEnabled(countdownDeadline == nil)
    applyCredentialMethod()
    updatePasswordFeedback()
    column.setCustomSpacing(0, after: phaseCopySlot)
    view.setNeedsLayout()
    view.layoutIfNeeded()
  }

  private func applyCredentialMethod() {
    scrollToPasswordContinue?.isActive = false
    if presentingSetupBiometrics { return }
    let usesKeypad = credentialMethod == .pin
    if isStandaloneUnlock {
      // Keep inactive views in the same hierarchy, but outside stack sizing.
      // Hidden arranged subviews otherwise conflict with fixed keypad rows.
      for child in [keypadArea as UIView, passwordContinue as UIView]
        where unlockActions.arrangedSubviews.contains(child) {
        unlockActions.removeArrangedSubview(child)
      }
      unlockActions.insertArrangedSubview(usesKeypad ? keypadArea : passwordContinue, at: 0)
    }
    scrollToKeyboardBottom.isActive = false
    scrollToKeypadBottom.isActive = usesKeypad && !isStandaloneUnlock
    scrollToPasswordContinue?.isActive = !usesKeypad || isStandaloneUnlock
    credentialSpacer.isHidden = usesKeypad
    methodControl.isHidden = !allowsMethodSelection || isSetupMethodFlow || isStandaloneUnlock
    unlockMethodSwitch.isHidden = !isStandaloneUnlock
    if var configuration = unlockMethodSwitch.configuration {
      configuration.title = credentialMethod == .pin ? IOSNativeCopy.usePassword : IOSNativeCopy.usePIN
      if isStandaloneUnlock {
        do { configuration.image = try Self.methodSwitchImage(password: credentialMethod == .pin) }
        catch { DispatchQueue.main.async { [weak self] in self?.finish(.failure(.unavailable)) } }
      }
      unlockMethodSwitch.configuration = configuration
    }
    promptMark.isHidden = isSetupMethodFlow && credentialMethod == .password
    indicatorContainer.isHidden = credentialMethod == .password
    let password = credentialMethod == .password
    indicators.isHidden = password
    keypadArea.isHidden = password
    passwordArea.isHidden = !password
    passwordContinue.isHidden = !password
    passwordConfirmationField.isHidden = !isSetupMethodFlow
    passwordRules.isHidden = !isSetupMethodFlow
    if isSetupMethodFlow { updatePasswordRules() }
    else { passwordContinue.isEnabled = keypadEnabled && passwordCandidateIsValid }
    if password, keypadEnabled, viewIfLoaded?.window != nil { passwordField.becomeFirstResponder() }
    else { passwordField.resignFirstResponder() }
  }

  private static func methodSwitchImage(password: Bool) throws -> UIImage {
    guard let frameworks = Bundle.main.privateFrameworksURL,
          let bundle = Bundle(url: frameworks.appendingPathComponent("App.framework")),
          let url = bundle.url(forResource: "MaterialSymbolsRounded", withExtension: "ttf",
            subdirectory: "flutter_assets/assets/fonts/material-symbols"),
          let provider = CGDataProvider(url: url as CFURL), let graphicsFont = CGFont(provider),
          let name = graphicsFont.postScriptName else { throw IOSVaultFailure.unavailable }
    if UIFont(name: name as String, size: 16) == nil {
      CTFontManagerRegisterGraphicsFont(graphicsFont, nil)
    }
    guard let font = UIFont(name: name as String, size: 16) else { throw IOSVaultFailure.unavailable }
    return UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16)).image { _ in
      let glyph = password ? "\u{F042}" : "\u{E0BC}"
      let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.black]
      let size = (glyph as NSString).size(withAttributes: attributes)
      (glyph as NSString).draw(at: CGPoint(x: (16 - size.width) / 2, y: (16 - size.height) / 2),
        withAttributes: attributes)
    }.withRenderingMode(.alwaysTemplate)
  }

  private var credentialAccessibilityFocus: UIView {
    if presentingSetupBiometrics { return promptLabel }
    return credentialMethod == .password ? passwordField : indicators
  }

  func afterCredentialDismissal(_ completion: @escaping () -> Void) {
    precondition(Thread.isMainThread)
    if closed, presentingViewController == nil { completion() }
    else { credentialDismissalWaiters.append(completion) }
  }

  private func credentialDidDismiss() {
    let waiters = credentialDismissalWaiters
    credentialDismissalWaiters.removeAll()
    waiters.forEach { $0() }
  }

  private func dismissWithGroundCover() {
    guard presentingViewController != nil else { credentialDidDismiss(); return }
    let cover = IOSNativeReturnMotion.install(over: self)
    dismiss(animated: false) {
      IOSNativeReturnMotion.revealFlutter(behind: cover)
      self.credentialDidDismiss()
    }
  }

  func interrupt() {
    precondition(Thread.isMainThread)
    finish(.failure(.cancelled))
  }

  #if DEBUG
  func testCaptureTraitChanged() { captureChanged() }
  #endif
}

private final class IOSWalletPINDigitButton: UIButton {
  static let surface = IOSVaultFoundation.color(
    light: IOSVaultFoundation.Light.surface, dark: IOSVaultFoundation.Dark.surface)
  private static let pressedSurface = IOSVaultFoundation.color(
    light: IOSVaultFoundation.Light.surfacePressed, dark: IOSVaultFoundation.Dark.surfacePressed)

  static func digitFont(for traits: UITraitCollection) -> UIFont {
    let keypad = IOSVaultFoundation.keypad
    let base = UIFont.monospacedDigitSystemFont(ofSize: keypad.size, weight: keypad.weight)
    return UIFontMetrics(forTextStyle: .title2).scaledFont(for: base, compatibleWith: traits)
  }

  override func layoutSubviews() {
    let preferred = Self.digitFont(for: traitCollection)
    let size = preferred.pointSize * min(1, max(1, bounds.height - 8) / preferred.lineHeight)
    layer.cornerRadius = bounds.height / 2
    if let titleLabel, abs(titleLabel.font.pointSize - size) > 0.01 {
      titleLabel.font = preferred.withSize(size)
    }
    super.layoutSubviews()
  }

  override var isHighlighted: Bool {
    didSet {
      backgroundColor = isHighlighted ? Self.pressedSurface : Self.surface
    }
  }
}

/// Owns one visible PIN prompt and its exact asynchronous native attempt. A
/// cancellation revokes the attempt generation first, then waits for any
/// accepted worker to return before reporting that cleanup is complete.
final class IOSWalletPINAttemptFlow {
  typealias Attempt = (IOSWalletPIN, @escaping () -> Bool) throws -> IOSWalletAttemptResult
  typealias Presenter = (IOSWalletPINViewController) throws -> Void
  typealias Completion = (Result<IOSWalletAttemptResult, IOSVaultFailure>) -> Void

  private let purpose: IOSWalletPINPurpose
  private let walletName: String?
  private let authorizationDetail: String?
  private var credentialMethod: IOSWalletCredentialMethod
  private let allowsMethodSelection: Bool
  private let worker: DispatchQueue
  private let presenter: Presenter
  private let attempt: Attempt
  private let revokedSuccessCleanup: (() throws -> Void)?
  private let lock = NSLock()
  private var generation: UInt64 = 0
  private var running = false
  private var closed = false
  private var completion: Completion?
  private var cleanupWaiters: [() -> Void] = []
  private var cancellationResultWaiters: [Completion] = []
  private weak var controller: IOSWalletPINViewController?

  init(
    purpose: IOSWalletPINPurpose,
    walletName: String? = nil,
    authorizationDetail: String? = nil,
    credentialMethod: IOSWalletCredentialMethod = .pin,
    allowsMethodSelection: Bool = false,
    worker: DispatchQueue,
    presenter: @escaping Presenter,
    attempt: @escaping Attempt,
    revokedSuccessCleanup: (() throws -> Void)? = nil
  ) {
    self.purpose = purpose
    self.walletName = walletName
    self.authorizationDetail = authorizationDetail
    self.credentialMethod = credentialMethod
    self.allowsMethodSelection = allowsMethodSelection
    self.worker = worker
    self.presenter = presenter
    self.attempt = attempt
    self.revokedSuccessCleanup = revokedSuccessCleanup
  }

  func start(
    completion: @escaping Completion
  ) {
    precondition(Thread.isMainThread)
    lock.lock()
    guard !closed, self.completion == nil else {
      lock.unlock(); completion(.failure(.busy)); return
    }
    self.completion = completion
    lock.unlock()
    present(feedback: .none)
  }

  private func present(feedback: IOSWalletPINFeedback) {
    precondition(Thread.isMainThread)
    lock.lock()
    guard !closed, !running, completion != nil else { lock.unlock(); finishCancelledCleanup(); return }
    generation &+= 1
    let ticket = generation
    lock.unlock()
    let handler: IOSWalletPINViewController.Completion = { [weak self] result in
      self?.received(result, ticket: ticket)
    }
    if let controller {
      controller.replace(
        purpose: purpose, walletName: walletName, feedback: feedback,
        credentialMethod: credentialMethod,
        completion: handler)
      return
    }
    let controller = IOSWalletPINViewController(
      purpose: purpose, walletName: walletName, feedback: feedback,
      authorizationDetail: authorizationDetail, credentialMethod: credentialMethod,
      allowsMethodSelection: allowsMethodSelection, completion: handler)
    self.controller = controller
    do { try presenter(controller) }
    catch { finish(.failure((error as? IOSVaultFailure) ?? .inactive), ticket: ticket) }
  }

  func cancel(completion: (() -> Void)? = nil) {
    precondition(Thread.isMainThread)
    lock.lock()
    if let completion { cleanupWaiters.append(completion) }
    generation &+= 1
    closed = true
    let running = running
    lock.unlock()
    controller?.interrupt()
    if !running { finishCancelledCleanup() }
  }


  func cancelReporting(completion: @escaping Completion) {
    precondition(Thread.isMainThread)
    lock.lock()
    cancellationResultWaiters.append(completion)
    generation &+= 1
    closed = true
    let running = running
    lock.unlock()
    controller?.interrupt()
    if !running { finishCancelledCleanup() }
  }

  private func received(_ result: Result<IOSWalletPIN, IOSVaultFailure>, ticket: UInt64) {
    precondition(Thread.isMainThread)
    switch result {
    case .failure(let failure):
      lock.lock()
      let draining = !closed && generation == ticket && running
      if draining { closed = true; generation &+= 1 }
      lock.unlock()
      if !draining { finish(.failure(failure), ticket: ticket) }
    case .success(let pin):
      credentialMethod = pin.method
      lock.lock()
      let accepted = !closed && generation == ticket && !running
      if accepted { running = true }
      lock.unlock()
      guard accepted else { pin.erase(); finishCancelledCleanup(); return }
      worker.async { [weak self] in
        guard let self else { pin.erase(); return }
        let outcome: Result<IOSWalletAttemptResult, IOSVaultFailure>
        do {
          let value = try self.attempt(pin) { [weak self] in self?.isCurrent(ticket) == true }
          outcome = .success(value)
        } catch {
          outcome = .failure((error as? IOSVaultFailure) ?? .storage)
        }
        pin.erase()
        DispatchQueue.main.async {
          self.lock.lock(); self.running = false; let current = !self.closed && self.generation == ticket; self.lock.unlock()
          if current { self.receivedAttempt(outcome, ticket: ticket) }
          else { self.finishRevokedCleanup(outcome) }
        }
      }
    }
  }

  private func isCurrent(_ ticket: UInt64) -> Bool {
    lock.lock(); defer { lock.unlock() }
    return !closed && generation == ticket
  }

  private func receivedAttempt(
    _ result: Result<IOSWalletAttemptResult, IOSVaultFailure>,
    ticket: UInt64
  ) {
    precondition(Thread.isMainThread)
    switch result {
    case .failure(.cancelled) where purpose == .unlock &&
      controller?.isAwaitingUnlockBiometrics == true:
      // The exact worker has returned after draining its pending attempt.
      // A revoked/background operation never reaches this current-ticket path.
      // Retry requires a fresh user credential and the same enrolled factor.
      present(feedback: .none)
    case .success(let value) where value.outcome == .mismatch:
      present(feedback: value.delayMilliseconds > 0
        ? .delayed(milliseconds: value.delayMilliseconds) : .mismatch)
    case .success(let value) where value.outcome == .duplicate && purpose == .set:
      present(feedback: .duplicate)
    case .success(let value) where value.outcome == .delayed:
      present(feedback: .delayed(milliseconds: value.delayMilliseconds))
    case .success(let value) where value.biometricEnrollmentRetired:
      guard let controller else { finish(result, ticket: ticket); return }
      controller.presentBiometricEnrollmentRetiredNotice { [weak self] in
        self?.finish(result, ticket: ticket)
      }
    default:
      finish(result, ticket: ticket)
    }
  }

  private func finish(_ result: Result<IOSWalletAttemptResult, IOSVaultFailure>, ticket: UInt64) {
    precondition(Thread.isMainThread)
    lock.lock()
    guard !closed, generation == ticket else { lock.unlock(); finishCancelledCleanup(); return }
    closed = true
    generation &+= 1
    let callback = completion
    completion = nil
    let waiters = cleanupWaiters
    cleanupWaiters.removeAll()
    let resultWaiters = cancellationResultWaiters
    cancellationResultWaiters.removeAll()
    lock.unlock()
    controller?.finishPresentation()
    callback?(result)
    resultWaiters.forEach { $0(result) }
    waiters.forEach { $0() }
  }

  private func finishCancelledCleanup() {
    precondition(Thread.isMainThread)
    lock.lock()
    guard !running else { lock.unlock(); return }
    let callback = completion
    completion = nil
    let waiters = cleanupWaiters
    cleanupWaiters.removeAll()
    let resultWaiters = cancellationResultWaiters
    cancellationResultWaiters.removeAll()
    lock.unlock()
    let result: Result<IOSWalletAttemptResult, IOSVaultFailure> = .failure(.cancelled)
    controller?.finishPresentation()
    callback?(result)
    resultWaiters.forEach { $0(result) }
    waiters.forEach { $0() }
  }

  private func finishRevokedCleanup(
    _ outcome: Result<IOSWalletAttemptResult, IOSVaultFailure>
  ) {
    precondition(Thread.isMainThread)
    lock.lock()
    guard !running else { lock.unlock(); return }
    if case .success(let value) = outcome,
       value.outcome == .ok,
       let revokedSuccessCleanup {
      running = true
      lock.unlock()
      worker.async { [weak self] in
        guard let self else { return }
        var cleanupFailed = false
        do { try revokedSuccessCleanup() }
        catch { cleanupFailed = true }
        DispatchQueue.main.async {
          self.lock.lock(); self.running = false; self.lock.unlock()
          self.finishRevokedCleanupAfterDrain(outcome, cleanupFailed: cleanupFailed)
        }
      }
      return
    }
    lock.unlock()
    finishRevokedCleanupAfterDrain(outcome, cleanupFailed: false)
  }

  private func finishRevokedCleanupAfterDrain(
    _ outcome: Result<IOSWalletAttemptResult, IOSVaultFailure>,
    cleanupFailed: Bool
  ) {
    precondition(Thread.isMainThread)
    lock.lock()
    guard !running else { lock.unlock(); return }
    let callback = completion
    completion = nil
    let waiters = cleanupWaiters
    cleanupWaiters.removeAll()
    let resultWaiters = cancellationResultWaiters
    cancellationResultWaiters.removeAll()
    lock.unlock()
    let result: Result<IOSWalletAttemptResult, IOSVaultFailure>
    if cleanupFailed { result = .failure(.storage) }
    else if case .failure(.storage) = outcome { result = .failure(.storage) }
    else if case .failure(let failure) = outcome, failure.isBiometricPolicyChange {
      result = .failure(failure)
    }
    else if case .success(let value) = outcome,
            value.outcome == .ok, revokedSuccessCleanup == nil { result = .success(value) }
    else { result = .failure(.cancelled) }
    controller?.finishPresentation()
    callback?(result)
    resultWaiters.forEach { $0(result) }
    waiters.forEach { $0() }
  }

}

/// Native-only old PIN -> new PIN -> confirmation transaction. The old-PIN
/// authorization is the only value retained between screens; wallet material
/// is reopened by Rust only after the confirmed new PIN is submitted.
final class IOSWalletPasscodeChangeFlow {
  typealias Presenter = (IOSWalletPINViewController) throws -> Void
  typealias Attempt = (IOSWalletPIN, Data, @escaping () -> Bool) throws -> IOSWalletAttemptResult

  private let worker: DispatchQueue
  private let presenter: Presenter
  private let oldAttempt: Attempt
  private let newAttempt: Attempt
  private let release: (Data) throws -> Void
  private let oldMethod: IOSWalletCredentialMethod
  private let monotonicNow: () -> TimeInterval
  private let lock = NSLock()
  private var generation: UInt64 = 1
  private var running = false
  private var closed = false
  private var firstNewPIN: IOSWalletPIN?
  private var authorization = Data()
  private var authorizationDeadline: TimeInterval?
  private weak var controller: IOSWalletPINViewController?
  private var terminal: ((Result<Void, IOSVaultFailure>) -> Void)?
  private var cleanupWaiters: [() -> Void] = []
  private var cancellationResultWaiters: [(Result<Void, IOSVaultFailure>) -> Void] = []
  private var presentedPINFailure: IOSVaultFailure?

  init(
    store: IOSMultiWalletStore,
    oldMethod: IOSWalletCredentialMethod = .pin,
    worker: DispatchQueue,
    monotonicNow: @escaping () -> TimeInterval = IOSMonotonicClock.now,
    presenter: @escaping Presenter
  ) {
    self.worker = worker
    self.oldMethod = oldMethod
    self.monotonicNow = monotonicNow
    self.presenter = presenter
    oldAttempt = { pin, _, current in
      try store.perform(kind: .oldPasscode, pin: pin, current: current)
    }
    newAttempt = { pin, authorization, current in
      return try store.perform(
        kind: .newPasscode, pin: pin, continuation: authorization,
        current: current)
    }
    release = { try store.releasePending($0) }
  }

  #if DEBUG
  init(
    worker: DispatchQueue,
    monotonicNow: @escaping () -> TimeInterval = IOSMonotonicClock.now,
    presenter: @escaping Presenter,
    oldAttempt: @escaping Attempt,
    newAttempt: @escaping Attempt,
    release: @escaping (Data) throws -> Void
  ) {
    self.worker = worker; self.presenter = presenter
    self.monotonicNow = monotonicNow
    self.oldMethod = .pin
    self.oldAttempt = oldAttempt; self.newAttempt = newAttempt; self.release = release
  }
  #endif

  func start(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard terminal == nil, !closed else { completion(.failure(.busy)); return }
    terminal = completion
    present(.current, feedback: .none, credentialMethod: oldMethod, handler: receivedOldPIN)
  }

  func cancel(completion: (() -> Void)? = nil) {
    precondition(Thread.isMainThread)
    lock.lock()
    if let completion { cleanupWaiters.append(completion) }
    closed = true; generation &+= 1
    let running = running
    lock.unlock()
    firstNewPIN?.erase(); firstNewPIN = nil
    controller?.interrupt()
    if !running { cleanupAndFinish(.failure(.cancelled)) }
  }

  func cancelReporting(
    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    lock.lock()
    cancellationResultWaiters.append(completion)
    closed = true
    generation &+= 1
    let running = running
    lock.unlock()
    firstNewPIN?.erase()
    firstNewPIN = nil
    controller?.interrupt()
    if !running { cleanupAndFinish(.failure(.cancelled)) }
  }

  private func present(
    _ purpose: IOSWalletPINPurpose,
    feedback: IOSWalletPINFeedback,
    phaseBackAction: (() -> Void)? = nil,
    credentialMethod: IOSWalletCredentialMethod = .pin,
    allowsMethodSelection: Bool = false,
    handler: @escaping (Result<IOSWalletPIN, IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard !closed else { cleanupAndFinish(.failure(.cancelled)); return }
    if let controller {
      controller.replace(
        purpose: purpose, feedback: feedback,
        phaseBackAction: phaseBackAction, credentialMethod: credentialMethod,
        completion: handler)
      return
    }
    let controller = IOSWalletPINViewController(
      purpose: purpose, feedback: feedback,
      phaseBackAction: phaseBackAction, credentialMethod: credentialMethod,
      allowsMethodSelection: allowsMethodSelection, completion: handler)
    self.controller = controller
    do { try presenter(controller) }
    catch { cleanupAndFinish(.failure((error as? IOSVaultFailure) ?? .inactive)) }
  }

  private func receivedOldPIN(_ result: Result<IOSWalletPIN, IOSVaultFailure>) {
    switch result {
    case .failure(let failure): cancelFromPresentedPIN(failure)
    case .success(let pin):
      let candidateDeadline = monotonicNow() + 120
      run(
        pin, authorization: Data(), deadline: candidateDeadline,
        attempt: oldAttempt, commitsChange: false
      ) { [weak self] result in
        guard let self else { return }
        switch result {
        case .success(let value) where value.outcome == .ok && value.continuation.count == 32:
          self.authorization = value.continuation
          self.authorizationDeadline = candidateDeadline
          self.presentNewPIN()
        case .success(let value) where value.outcome == .mismatch:
          self.present(
            .current,
            feedback: value.delayMilliseconds > 0
              ? .delayed(milliseconds: value.delayMilliseconds) : .mismatch,
            credentialMethod: self.oldMethod,
            handler: self.receivedOldPIN)
        case .success(let value) where value.outcome == .delayed:
          self.present(
            .current, feedback: .delayed(milliseconds: value.delayMilliseconds),
            credentialMethod: self.oldMethod, handler: self.receivedOldPIN)
        case .success(let value):
          self.cleanupAndFinish(.failure(IOSMultiWalletStore.failure(for: value.outcome)))
        case .failure(let failure): self.cleanupAndFinish(.failure(failure))
        }
      }
    }
  }

  private func presentNewPIN(feedback: IOSWalletPINFeedback = .none) {
    firstNewPIN?.erase(); firstNewPIN = nil
    present(.set, feedback: feedback, credentialMethod: oldMethod) { [weak self] result in
      guard let self else { return }
      switch result {
      case .failure(let failure): self.cancelFromPresentedPIN(failure)
      case .success(let pin): self.firstNewPIN = pin; self.presentConfirmation()
      }
    }
  }

  private func presentConfirmation() {
    guard let firstNewPIN else { cleanupAndFinish(.failure(.cancelled)); return }
    present(
      .confirm, feedback: .none,
      phaseBackAction: { [weak self] in
        guard let self else { return }
        self.firstNewPIN?.erase()
        self.firstNewPIN = nil
        self.presentNewPIN()
      }, credentialMethod: firstNewPIN.method
    ) { [weak self, weak firstNewPIN] result in
      guard let self else { return }
      switch result {
      case .failure(let failure): self.cancelFromPresentedPIN(failure)
      case .success(let confirmation):
        guard let firstNewPIN, firstNewPIN.matches(confirmation) else {
          confirmation.erase()
          self.presentNewPIN(feedback: .confirmationMismatch)
          return
        }
        confirmation.erase()
        self.firstNewPIN = nil
        self.run(
          firstNewPIN, authorization: self.authorization,
          deadline: self.authorizationDeadline,
          attempt: self.newAttempt, commitsChange: true
        ) { result in
          switch result {
          case .success(let value) where value.outcome == .ok:
            self.authorization.removeAll(keepingCapacity: false)
            self.authorizationDeadline = nil
            self.cleanupAndFinish(.success(()))
          case .success(let value) where value.outcome == .duplicate && value.continuation.count == 32:
            self.authorization = value.continuation
            self.presentNewPIN(feedback: .duplicate)
          case .success(let value) where value.outcome == .delayed:
            self.presentNewPIN(feedback: .delayed(milliseconds: value.delayMilliseconds))
          case .success(let value):
            self.cleanupAndFinish(.failure(IOSMultiWalletStore.failure(for: value.outcome)))
          case .failure(let failure): self.cleanupAndFinish(.failure(failure))
          }
        }
      }
    }
  }

  private func run(
    _ pin: IOSWalletPIN,
    authorization: Data,
    deadline: TimeInterval?,
    attempt: @escaping Attempt,
    commitsChange: Bool,
    completion: @escaping (Result<IOSWalletAttemptResult, IOSVaultFailure>) -> Void
  ) {
    lock.lock()
    guard !closed, !running else { lock.unlock(); pin.erase(); cleanupAndFinish(.failure(.cancelled)); return }
    running = true
    let ticket = generation
    lock.unlock()
    worker.async { [weak self] in
      guard let self else { pin.erase(); return }
      let result: Result<IOSWalletAttemptResult, IOSVaultFailure>
      let current = {
        self.isCurrent(ticket) && deadline.map { self.monotonicNow() < $0 } == true
      }
      do { result = .success(try attempt(pin, authorization, current)) }
      catch { result = .failure((error as? IOSVaultFailure) ?? .storage) }
      pin.erase()
      DispatchQueue.main.async {
        self.lock.lock(); self.running = false
        let current = !self.closed && self.generation == ticket &&
          (deadline.map { self.monotonicNow() < $0 } == true)
        self.lock.unlock()
        if current { completion(result) }
        else if case .success(let value) = result,
                value.outcome == .ok, commitsChange {
          self.authorization.removeAll(keepingCapacity: false)
          self.authorizationDeadline = nil
          self.cleanupAndFinish(.success(()))
        } else if case .success(let value) = result,
                  value.outcome == .ok {
          // Revocation after old-PIN authentication did not mutate the wallet.
          // Retain the exact late authorization only long enough for the common
          // cleanup path to release it, then report cancellation.
          self.authorization = value.continuation
          self.cleanupAndFinish(.failure(self.presentedPINFailure ?? .cancelled))
        } else if case .failure(.storage) = result {
          self.cleanupAndFinish(.failure(.storage))
        } else {
          self.cleanupAndFinish(.failure(self.presentedPINFailure ?? .cancelled))
        }
      }
    }
  }

  private func cancelFromPresentedPIN(_ failure: IOSVaultFailure) {
    precondition(Thread.isMainThread)
    lock.lock()
    if !closed {
      closed = true
      generation &+= 1
      presentedPINFailure = failure
    }
    let running = running
    lock.unlock()
    firstNewPIN?.erase()
    firstNewPIN = nil
    if !running { cleanupAndFinish(.failure(failure)) }
  }

  private func isCurrent(_ ticket: UInt64) -> Bool {
    lock.lock(); defer { lock.unlock() }
    return !closed && generation == ticket
  }

  private func cleanupAndFinish(_ result: Result<Void, IOSVaultFailure>) {
    precondition(Thread.isMainThread)
    lock.lock()
    guard !running, terminal != nil else { lock.unlock(); return }
    closed = true; generation &+= 1
    let callback = terminal; terminal = nil
    let waiters = cleanupWaiters; cleanupWaiters.removeAll()
    let resultWaiters = cancellationResultWaiters
    cancellationResultWaiters.removeAll()
    let token = authorization; authorization.removeAll(keepingCapacity: false)
    authorizationDeadline = nil
    lock.unlock()
    firstNewPIN?.erase(); firstNewPIN = nil
    controller?.finishPresentation()
    worker.async {
      var cleanupOK = true
      if !token.isEmpty { do { try self.release(token) } catch { cleanupOK = false } }
      DispatchQueue.main.async {
        callback?(cleanupOK ? result : .failure(.storage))
        let final: Result<Void, IOSVaultFailure> = cleanupOK ? result : .failure(.storage)
        resultWaiters.forEach { $0(final) }
        waiters.forEach { $0() }
      }
    }
  }
}
