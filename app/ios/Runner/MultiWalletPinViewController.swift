import UIKit

enum IOSWalletPINPurpose: Equatable {
  case unlock
  case set
  case confirm
  case delete
  case authorize

  var title: String {
    switch self {
    case .unlock, .set, .confirm, .authorize: return ""
    case .delete: return IOSNativeCopy.walletPINDeleteTitle
    }
  }
  var prompt: String {
    switch self {
    case .unlock: return IOSNativeCopy.walletPINUnlockPrompt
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

  var immediateMessage: String? {
    switch self {
    case .none, .confirmationMismatch: return nil
    case .mismatch: return IOSNativeCopy.walletPINMismatch
    case .duplicate: return IOSNativeCopy.walletPINDuplicate
    case .delayed: return nil
    }
  }
}

/// Native-only six-digit entry. Digits live only in IOSWalletPIN and never in a
/// text field, String, MethodChannel payload, restoration state or diagnostic.
final class IOSWalletPINViewController: UIViewController {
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
  private var completion: Completion?
  private var inFlightCancellation: Completion?
  private var phaseBackAction: (() -> Void)?
  private var pin = IOSWalletPIN()
  // Presentation-only count. It never contains digit values and may outlive
  // the secret PIN just long enough to render the accepted sixth dot.
  private var presentedPINCount = 0
  private let shield = UIView()
  private let indicators = UIStackView()
  private let phaseCopySlot = UIView()
  private var phaseCopySlotHeightConstraint: NSLayoutConstraint!
  private var phaseMeasurementStacks: [UIStackView] = []
  private var measuringPhaseCopy = false
  private let indicatorContainer = UIView()
  private let header = UIStackView()
  private let promptMark = UIImageView(image: UIImage(named: "VaultPromptMark"))
  private var promptMarkHeight: NSLayoutConstraint!
  private let setupProgress: IOSNativeSetupProgress?
  private let back = UIButton(type: .custom)
  private lazy var titleLabel = IOSNativeTextLabel(role: IOSVaultFoundation.footnote)
  private lazy var promptLabel = IOSNativeTextLabel(role: IOSVaultFoundation.title)
  private lazy var detailLabel = IOSNativeTextLabel(role: IOSVaultFoundation.body)
  private let scroll = IOSNativeOverflowScrollView()
  private let keypadArea = UIStackView()
  private let keypad = UIStackView()
  private var keypadWidth: NSLayoutConstraint!
  private var keypadBottom: NSLayoutConstraint!
  private var keyHeights: [NSLayoutConstraint] = []
  private var centerMarks: NSLayoutConstraint!
  private var topMarks: NSLayoutConstraint!
  private var keySize: CGFloat = 76
  private var keypadEnabled = true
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
  var testConfirmationMismatchSignaled: (() -> Void)?
  var testShieldVisible: Bool { !shield.isHidden }
  #endif

  init(
    purpose: IOSWalletPINPurpose,
    walletName: String? = nil,
    feedback: IOSWalletPINFeedback = .none,
    phaseBackAction: (() -> Void)? = nil,
    showsSetupProgress: Bool = false,
    restoringSetup: Bool = false,
    authorizationDetail: String? = nil,
    completion: @escaping Completion
  ) {
    self.purpose = purpose
    self.walletName = walletName
    self.feedback = feedback
    setupProgress = showsSetupProgress ? IOSNativeSetupProgress(step: .lock, restoring: restoringSetup) : nil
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

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Self.padCanvas
    do { try IOSRecoveryStyle.registerFonts() }
    catch {
      DispatchQueue.main.async { [weak self] in self?.finish(.failure(.unavailable)) }
      return
    }
    view.accessibilityViewIsModal = true
    header.axis = .horizontal
    header.alignment = .center
    header.translatesAutoresizingMaskIntoConstraints = false
    back.setImage(IOSVaultIcon.back.image, for: .normal)
    back.imageView?.contentMode = .scaleAspectFit
    back.imageView?.widthAnchor.constraint(equalToConstant: 20).isActive = true
    back.imageView?.heightAnchor.constraint(equalToConstant: 20).isActive = true
    back.tintColor = IOSRecoveryStyle.buttonFill
    back.accessibilityLabel = IOSNativeCopy.walletPINBack
    back.accessibilityIdentifier = "native.wallet.pin.back"
    back.addAction(
      UIAction { [weak self] _ in self?.requestBack() },
      for: .touchUpInside)
    back.widthAnchor.constraint(equalToConstant: 44).isActive = true
    back.heightAnchor.constraint(equalToConstant: 44).isActive = true
    titleLabel.textAlignment = .center
    titleLabel.textColor = IOSRecoveryStyle.secondary
    titleLabel.numberOfLines = 2
    titleLabel.lineBreakMode = .byWordWrapping
    titleLabel.setContentCompressionResistancePriority(.required, for: .vertical)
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
    header.addArrangedSubview(leading)
    header.addArrangedSubview(setupProgress as UIView? ?? titleLabel)
    header.addArrangedSubview(balance)
    view.addSubview(header)

    scroll.alwaysBounceVertical = false
    scroll.clipsToBounds = true
    scroll.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scroll)
    let column = UIStackView()
    column.axis = .vertical
    column.alignment = .center
    column.spacing = 0
    column.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(column)

    promptMark.contentMode = .scaleAspectFit
    promptMark.tintColor = IOSRecoveryStyle.secondary
    promptMark.isAccessibilityElement = false
    column.addArrangedSubview(promptMark)
    promptMarkHeight = promptMark.heightAnchor.constraint(equalToConstant: 56)
    NSLayoutConstraint.activate([
      promptMarkHeight,
      promptMark.widthAnchor.constraint(equalTo: promptMark.heightAnchor),
    ])
    column.setCustomSpacing(12, after: promptMark)

    stylePrompt(promptLabel)
    detailLabel.textAlignment = .center
    detailLabel.textColor = IOSRecoveryStyle.secondary
    detailLabel.numberOfLines = 0
    detailLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 330).isActive = true
    detailLabel.setContentCompressionResistancePriority(.required, for: .vertical)
    detailLabel.setContentHuggingPriority(.required, for: .vertical)
    let phaseCopy = UIStackView(arrangedSubviews: [promptLabel, detailLabel])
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
    for _ in 0..<IOSWalletPIN.count {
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
    feedbackLabel.text = feedback.immediateMessage
    feedbackLabel.textAlignment = .center
    feedbackLabel.textColor = Self.danger
    feedbackLabel.reservesLine = true
    feedbackLabel.setContentCompressionResistancePriority(.required, for: .vertical)
    feedbackLabel.setContentHuggingPriority(.required, for: .vertical)
    indicatorContainer.translatesAutoresizingMaskIntoConstraints = false
    indicatorContainer.addSubview(indicators)
    indicatorContainer.addSubview(feedbackLabel)
    column.addArrangedSubview(indicatorContainer)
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
    view.addSubview(keypadArea)

    shield.translatesAutoresizingMaskIntoConstraints = false
    shield.backgroundColor = Self.padCanvas
    shield.accessibilityElementsHidden = true
    view.addSubview(shield)
    let fitViewport = column.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor, constant: -16)
    fitViewport.priority = .defaultHigh
    keypadWidth = keypadArea.widthAnchor.constraint(equalToConstant: 276)
    keypadBottom = keypadArea.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -24)
    NSLayoutConstraint.activate([
      fitViewport,
      header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      header.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 10),
      header.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -10),
      header.heightAnchor.constraint(greaterThanOrEqualToConstant: setupProgress == nil ? 44 : 52),
      scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: keypadArea.topAnchor),
      column.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
      column.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
      column.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
      column.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32),
      column.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
      column.heightAnchor.constraint(greaterThanOrEqualTo: scroll.frameLayoutGuide.heightAnchor, constant: -16),
      keypadArea.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
      keypadWidth,
      keypadBottom,
      shield.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      shield.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      shield.topAnchor.constraint(equalTo: view.topAnchor),
      shield.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    applyPhaseCopy()
    entryAppearance.prepare([header, scroll, keypadArea], over: view)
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
      refreshIndicators()
    }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let compact = view.bounds.width < 360 &&
      traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    let size: CGFloat = compact ? 48 : 76
    if keySize != size {
      keySize = size
      promptMarkHeight.constant = compact ? 36 : 56
      keypadWidth.constant = 3 * size + 48
      keypad.spacing = compact ? 4 : 16
      keypadBottom.constant = compact ? -12 : -24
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
    entryAppearance.reveal([header, scroll, keypadArea])
    UIAccessibility.post(notification: .screenChanged, argument: indicators)
  }

  override func viewWillDisappear(_ animated: Bool) {
    shield.isHidden = false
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
    return promptHeight + 12 +
      detail.sizeThatFits(CGSize(width: min(330, width), height: .greatestFiniteMagnitude)).height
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
    button.addAction(UIAction { [weak self] _ in self?.append(UInt8(value)) }, for: .touchUpInside)
    keypadControls.append(button)
    return button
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
    if purpose == .unlock {
      detailLabel.text = text
      detailLabel.textColor = Self.danger
      feedbackLabel.text = IOSNativeCopy.walletPINWaitNote
      feedbackLabel.textColor = IOSRecoveryStyle.secondary
    } else {
      feedbackLabel.text = text
      feedbackLabel.textColor = Self.danger
    }
  }
  private func setKeypadEnabled(_ enabled: Bool) {
    keypadEnabled = enabled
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
    if let testDisplaySafety { return testDisplaySafety() ? nil : .screenCaptureActive }
    #endif
    guard UIApplication.shared.applicationState == .active,
          let scene = attachedScene ?? view.window?.windowScene,
          scene.activationState == .foregroundActive else { return .inactive }
    return scene.screen.isCaptured ? .screenCaptureActive : nil
  }
  private func captureChanged() {
    guard !closed, let refusal = displayRefusal() else { return }
    finish(.failure(refusal))
  }
  private func requestBack() {
    precondition(Thread.isMainThread)
    guard !closed, acceptingInput, back.isEnabled else { return }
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
    let submitted = pin
    pin = IOSWalletPIN()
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
    entryAppearance.conceal()
    phaseAnimator?.stopAnimation(true)
    phaseAnimator = nil
    observers.forEach(NotificationCenter.default.removeObserver)
    observers.removeAll()
    let callback = completion ?? inFlightCancellation
    completion = nil
    inFlightCancellation = nil
    phaseBackAction = nil
    if case .failure = result { pin.erase() }
    callback?(result)
    dismissWithGroundCover()
  }

  func replace(
    purpose: IOSWalletPINPurpose,
    walletName: String? = nil,
    feedback: IOSWalletPINFeedback,
    phaseBackAction: (() -> Void)? = nil,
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
    pin = IOSWalletPIN()
    self.purpose = purpose
    self.walletName = walletName
    self.feedback = feedback
    self.phaseBackAction = purpose == .confirm ? phaseBackAction : nil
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
      UIAccessibility.post(notification: .screenChanged, argument: indicators)
      scroll.setContentOffset(contentOffset, animated: false)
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
      UIAccessibility.post(notification: .screenChanged, argument: self?.indicators)
      self?.scroll.setContentOffset(contentOffset, animated: false)
    }
    animator.startAnimation()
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
    entryAppearance.conceal()
    phaseAnimator?.stopAnimation(true)
    phaseAnimator = nil
    observers.forEach(NotificationCenter.default.removeObserver)
    observers.removeAll()
    completion = nil
    inFlightCancellation = nil
    phaseBackAction = nil
    // A closing recovery parent owns the one dismissal/reveal of its entire
    // native stack. Private input is already erased and concealed above.
    if revealing { dismissWithGroundCover() }
  }

  private func applyPhaseCopy() {
    setupProgress?.update(fraction: purpose == .confirm ? 0.75 : 0.5)
    refreshIndicators()
    titleLabel.text = purpose.title
    titleLabel.isAccessibilityElement = !purpose.title.isEmpty
    promptLabel.text = purpose.prompt
    indicators.accessibilityLabel = purpose.prompt
    let detail = purpose == .delete
      ? IOSNativeCopy.walletPINDeleteDetail(
        walletName: walletName.flatMap { $0.isEmpty ? nil : $0 }
          ?? IOSNativeCopy.walletPINDefaultWalletName)
      : authorizationDetail ?? purpose.detail
    detailLabel.text = detail
    detailLabel.textColor = IOSRecoveryStyle.secondary
    detailLabel.isHidden = detail == nil
    back.isHidden = purpose == .unlock
    back.isEnabled = true
    back.isAccessibilityElement = purpose != .unlock
    feedbackLabel.text = feedback.immediateMessage
      ?? (purpose == .unlock ? IOSNativeCopy.walletPINUnlockNote : nil)
    feedbackLabel.textColor = feedback.immediateMessage == nil
      ? IOSRecoveryStyle.secondary : Self.danger
    setKeypadEnabled(countdownDeadline == nil)
    view.setNeedsLayout()
    view.layoutIfNeeded()
  }

  private func dismissWithGroundCover() {
    guard presentingViewController != nil else { return }
    let cover = IOSNativeReturnMotion.install(over: self)
    dismiss(animated: false) { IOSNativeReturnMotion.revealFlutter(behind: cover) }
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
    worker: DispatchQueue,
    presenter: @escaping Presenter,
    attempt: @escaping Attempt,
    revokedSuccessCleanup: (() throws -> Void)? = nil
  ) {
    self.purpose = purpose
    self.walletName = walletName
    self.authorizationDetail = authorizationDetail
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
        completion: handler)
      return
    }
    let controller = IOSWalletPINViewController(
      purpose: purpose, walletName: walletName, feedback: feedback,
      authorizationDetail: authorizationDetail, completion: handler)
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
    case .success(let value) where value.outcome == .mismatch:
      present(feedback: value.delayMilliseconds > 0
        ? .delayed(milliseconds: value.delayMilliseconds) : .mismatch)
    case .success(let value) where value.outcome == .duplicate && purpose == .set:
      present(feedback: .duplicate)
    case .success(let value) where value.outcome == .delayed:
      present(feedback: .delayed(milliseconds: value.delayMilliseconds))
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
  private let lock = NSLock()
  private var generation: UInt64 = 1
  private var running = false
  private var closed = false
  private var firstNewPIN: IOSWalletPIN?
  private var authorization = Data()
  private weak var controller: IOSWalletPINViewController?
  private var terminal: ((Result<Void, IOSVaultFailure>) -> Void)?
  private var cleanupWaiters: [() -> Void] = []
  private var cancellationResultWaiters: [(Result<Void, IOSVaultFailure>) -> Void] = []
  private var presentedPINFailure: IOSVaultFailure?

  init(
    store: IOSMultiWalletStore,
    worker: DispatchQueue,
    presenter: @escaping Presenter
  ) {
    self.worker = worker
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
    presenter: @escaping Presenter,
    oldAttempt: @escaping Attempt,
    newAttempt: @escaping Attempt,
    release: @escaping (Data) throws -> Void
  ) {
    self.worker = worker; self.presenter = presenter
    self.oldAttempt = oldAttempt; self.newAttempt = newAttempt; self.release = release
  }
  #endif

  func start(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard terminal == nil, !closed else { completion(.failure(.busy)); return }
    terminal = completion
    present(.unlock, feedback: .none, handler: receivedOldPIN)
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
    handler: @escaping (Result<IOSWalletPIN, IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard !closed else { cleanupAndFinish(.failure(.cancelled)); return }
    if let controller {
      controller.replace(
        purpose: purpose, feedback: feedback,
        phaseBackAction: phaseBackAction, completion: handler)
      return
    }
    let controller = IOSWalletPINViewController(
      purpose: purpose, feedback: feedback,
      phaseBackAction: phaseBackAction, completion: handler)
    self.controller = controller
    do { try presenter(controller) }
    catch { cleanupAndFinish(.failure((error as? IOSVaultFailure) ?? .inactive)) }
  }

  private func receivedOldPIN(_ result: Result<IOSWalletPIN, IOSVaultFailure>) {
    switch result {
    case .failure(let failure): cancelFromPresentedPIN(failure)
    case .success(let pin): run(
      pin, authorization: Data(), attempt: oldAttempt, commitsChange: false
    ) { [weak self] result in
      guard let self else { return }
      switch result {
      case .success(let value) where value.outcome == .ok && value.continuation.count == 32:
        self.authorization = value.continuation
        self.presentNewPIN()
      case .success(let value) where value.outcome == .mismatch:
        self.present(
          .unlock,
          feedback: value.delayMilliseconds > 0
            ? .delayed(milliseconds: value.delayMilliseconds) : .mismatch,
          handler: self.receivedOldPIN)
      case .success(let value) where value.outcome == .delayed:
        self.present(
          .unlock, feedback: .delayed(milliseconds: value.delayMilliseconds),
          handler: self.receivedOldPIN)
      case .success(let value):
        self.cleanupAndFinish(.failure(IOSMultiWalletStore.failure(for: value.outcome)))
      case .failure(let failure): self.cleanupAndFinish(.failure(failure))
      }
    }
    }
  }

  private func presentNewPIN(feedback: IOSWalletPINFeedback = .none) {
    firstNewPIN?.erase(); firstNewPIN = nil
    present(.set, feedback: feedback) { [weak self] result in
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
      }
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
          attempt: self.newAttempt, commitsChange: true
        ) { result in
          switch result {
          case .success(let value) where value.outcome == .ok:
            self.authorization.removeAll(keepingCapacity: false)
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
      do { result = .success(try attempt(pin, authorization) { self.isCurrent(ticket) }) }
      catch { result = .failure((error as? IOSVaultFailure) ?? .storage) }
      pin.erase()
      DispatchQueue.main.async {
        self.lock.lock(); self.running = false
        let current = !self.closed && self.generation == ticket
        self.lock.unlock()
        if current { completion(result) }
        else if case .success(let value) = result,
                value.outcome == .ok, commitsChange {
          self.authorization.removeAll(keepingCapacity: false)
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
