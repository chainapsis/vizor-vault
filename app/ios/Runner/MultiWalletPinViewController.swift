import UIKit

enum IOSWalletPINPurpose: Equatable {
  case unlock
  case set
  case confirm
  case delete
  case authorize

  var title: String {
    switch self {
    case .unlock: return IOSNativeCopy.walletPINUnlockTitle
    case .set, .confirm: return IOSNativeCopy.walletPINNewWalletTitle
    case .delete: return IOSNativeCopy.walletPINDeleteTitle
    case .authorize: return IOSNativeCopy.walletPINUnlockTitle
    }
  }
  var prompt: String {
    switch self {
    case .unlock: return IOSNativeCopy.walletPINUnlockPrompt
    case .set: return IOSNativeCopy.walletPINSetPrompt
    case .confirm: return IOSNativeCopy.walletPINConfirmPrompt
    case .delete: return IOSNativeCopy.walletPINDeletePrompt
    case .authorize: return IOSNativeCopy.walletPINDeletePrompt
    }
  }
  var detail: String? {
    switch self {
    case .set: return IOSNativeCopy.walletPINSetDetail
    case .confirm: return IOSNativeCopy.walletPINConfirmDetail
    case .delete, .authorize, .unlock: return nil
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
  override var preferredStatusBarStyle: UIStatusBarStyle {
    traitCollection.userInterfaceStyle == .dark ? .lightContent : .darkContent
  }
  override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .none }
  private var purpose: IOSWalletPINPurpose
  private var walletName: String?
  private var feedback: IOSWalletPINFeedback
  private var completion: Completion?
  private var inFlightCancellation: Completion?
  private var phaseBackAction: (() -> Void)?
  private var setupAction: (() -> Void)?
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
  private let back = UIButton(type: .custom)
  private lazy var titleLabel = IOSNativeTextLabel(size: 15, weight: "Medium", lineHeight: 20)
  private lazy var promptLabel = IOSNativeTitleLabel(size: 28)
  private lazy var detailLabel = IOSNativeTextLabel(size: 16, weight: "Regular", lineHeight: 24)
  private let setup = UIButton(type: .system)
  private let scroll = UIScrollView()
  private let keypadArea = UIStackView()
  private let entryAppearance = IOSNativeEntryAppearance()
  private var phaseAnimator: UIViewPropertyAnimator?
  private var completedPINDisplayLink: CADisplayLink?
  private var completedPINDisplayTicksRemaining = 0
  private var pendingPhaseReduceMotion: Bool?
  private var pendingPhaseContentOffset: CGPoint?
  // Construct font-bearing views only after viewDidLoad registers the bundled
  // UIKit fonts. Cold unlock can be the first native controller in the process.
  private lazy var feedbackLabel = IOSNativeTextLabel(
    size: 14, weight: "Regular", lineHeight: 20)
  private var keypadControls: [UIButton] = []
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
  var testConfirmationMismatchSignaled: (() -> Void)?
  var testShieldVisible: Bool { !shield.isHidden }
  #endif

  init(
    purpose: IOSWalletPINPurpose,
    walletName: String? = nil,
    feedback: IOSWalletPINFeedback = .none,
    setupAction: (() -> Void)? = nil,
    phaseBackAction: (() -> Void)? = nil,
    completion: @escaping Completion
  ) {
    self.purpose = purpose
    self.walletName = walletName
    self.feedback = feedback
    self.setupAction = purpose == .unlock ? setupAction : nil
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
    view.backgroundColor = IOSRecoveryStyle.ground
    do { try IOSRecoveryStyle.registerFonts() }
    catch {
      DispatchQueue.main.async { [weak self] in self?.finish(.failure(.unavailable)) }
      return
    }
    view.accessibilityViewIsModal = true
    header.axis = .horizontal
    header.alignment = .bottom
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
    let balance = UIView()
    balance.widthAnchor.constraint(equalToConstant: 44).isActive = true
    header.addArrangedSubview(back)
    header.addArrangedSubview(titleLabel)
    header.addArrangedSubview(balance)
    view.addSubview(header)

    scroll.alwaysBounceVertical = false
    scroll.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scroll)
    let column = UIStackView()
    column.axis = .vertical
    column.alignment = .center
    column.spacing = 0
    column.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(column)

    promptLabel.textAlignment = .center
    detailLabel.textAlignment = .center
    detailLabel.textColor = IOSRecoveryStyle.secondary
    detailLabel.numberOfLines = 0
    detailLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 310).isActive = true
    let phaseCopy = UIStackView(arrangedSubviews: [promptLabel, detailLabel])
    phaseCopy.axis = .vertical
    phaseCopy.alignment = .center
    phaseCopy.spacing = 12
    phaseCopy.translatesAutoresizingMaskIntoConstraints = false
    phaseCopySlot.translatesAutoresizingMaskIntoConstraints = false
    phaseCopySlot.addSubview(phaseCopy)
    column.addArrangedSubview(phaseCopySlot)
    phaseCopySlotHeightConstraint = phaseCopySlot.heightAnchor.constraint(equalToConstant: 1)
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
    NSLayoutConstraint.activate([
      phaseCopySlot.widthAnchor.constraint(equalTo: column.widthAnchor),
      phaseCopySlotHeightConstraint,
      phaseCopy.topAnchor.constraint(equalTo: phaseCopySlot.topAnchor),
      phaseCopy.leadingAnchor.constraint(equalTo: phaseCopySlot.leadingAnchor),
      phaseCopy.trailingAnchor.constraint(equalTo: phaseCopySlot.trailingAnchor),
      phaseCopy.bottomAnchor.constraint(lessThanOrEqualTo: phaseCopySlot.bottomAnchor),
    ])

    indicators.axis = .horizontal
    indicators.alignment = .center
    indicators.distribution = .equalCentering
    indicators.spacing = 18
    indicators.accessibilityLabel = purpose.prompt
    indicators.accessibilityValue = IOSNativeCopy.walletPINProgress(0)
    indicators.isAccessibilityElement = true
    for _ in 0..<IOSWalletPIN.count {
      let dot = UIView()
      dot.backgroundColor = .clear
      dot.layer.borderWidth = 1.5
      dot.layer.borderColor = IOSRecoveryStyle.role(0xA9ABAB, 0x626767).resolvedColor(with: traitCollection).cgColor
      dot.layer.cornerRadius = 7
      dot.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        dot.widthAnchor.constraint(equalToConstant: 14),
        dot.heightAnchor.constraint(equalToConstant: 14),
      ])
      indicators.addArrangedSubview(dot)
    }
    feedbackLabel.text = feedback.immediateMessage
    feedbackLabel.textAlignment = .center
    feedbackLabel.textColor = IOSRecoveryStyle.warning
    feedbackLabel.numberOfLines = 1
    feedbackLabel.heightAnchor.constraint(equalToConstant: 20).isActive = true
    let indicatorStatus = UIStackView(arrangedSubviews: [indicators, feedbackLabel])
    indicatorStatus.axis = .vertical
    indicatorStatus.alignment = .center
    indicatorStatus.spacing = 16
    indicatorContainer.translatesAutoresizingMaskIntoConstraints = false
    indicatorStatus.translatesAutoresizingMaskIntoConstraints = false
    indicatorContainer.addSubview(indicatorStatus)
    NSLayoutConstraint.activate([
      indicatorStatus.centerXAnchor.constraint(equalTo: indicatorContainer.centerXAnchor),
      indicatorStatus.centerYAnchor.constraint(equalTo: indicatorContainer.centerYAnchor),
      indicatorContainer.heightAnchor.constraint(equalToConstant: 66),
    ])
    let phaseSpacing = UIView()
    phaseSpacing.heightAnchor.constraint(equalToConstant: 24).isActive = true
    column.addArrangedSubview(phaseSpacing)
    column.addArrangedSubview(indicatorContainer)

    let keypad = UIStackView()
    keypad.axis = .vertical
    keypad.spacing = 0
    keypad.translatesAutoresizingMaskIntoConstraints = false
    for row in [[1, 2, 3], [4, 5, 6], [7, 8, 9]] {
      keypad.addArrangedSubview(keypadRow(row.map(digitButton)))
    }
    let zeroRow = UIStackView()
    zeroRow.axis = .horizontal
    zeroRow.distribution = .fillEqually
    zeroRow.spacing = 0
    zeroRow.addArrangedSubview(UIView())
    zeroRow.addArrangedSubview(digitButton(0))
    let erase = UIButton(type: .system)
    erase.setImage(UIImage(systemName: "delete.backward"), for: .normal)
    erase.tintColor = IOSRecoveryStyle.buttonFill
    erase.accessibilityLabel = IOSNativeCopy.walletPINDelete
    erase.heightAnchor.constraint(equalToConstant: 72).isActive = true
    erase.addAction(UIAction { [weak self] _ in self?.removeDigit() }, for: .touchUpInside)
    keypadControls.append(erase)
    zeroRow.addArrangedSubview(erase)
    keypad.addArrangedSubview(zeroRow)
    let keypadFooter = UIView()
    keypadFooter.heightAnchor.constraint(equalToConstant: 52).isActive = true
    setup.translatesAutoresizingMaskIntoConstraints = false
    setup.setTitle(IOSNativeCopy.walletPINSetup, for: .normal)
    setup.titleLabel?.font = IOSRecoveryStyle.font(15, "Medium")
    setup.setTitleColor(IOSRecoveryStyle.secondary, for: .normal)
    setup.accessibilityLabel = IOSNativeCopy.walletPINSetup
    setup.accessibilityIdentifier = "native.wallet.pin.setup"
    setup.addAction(UIAction { [weak self] _ in self?.requestSetup() }, for: .touchUpInside)
    keypadFooter.addSubview(setup)
    NSLayoutConstraint.activate([
      setup.centerXAnchor.constraint(equalTo: keypadFooter.centerXAnchor),
      setup.centerYAnchor.constraint(equalTo: keypadFooter.centerYAnchor),
      setup.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])
    keypadArea.addArrangedSubview(keypad)
    keypadArea.addArrangedSubview(keypadFooter)
    keypadArea.axis = .vertical
    keypadArea.spacing = 0
    keypadArea.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(keypadArea)

    shield.translatesAutoresizingMaskIntoConstraints = false
    shield.backgroundColor = IOSRecoveryStyle.ground
    shield.accessibilityElementsHidden = true
    view.addSubview(shield)
    NSLayoutConstraint.activate([
      header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      header.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 10),
      header.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -10),
      header.heightAnchor.constraint(equalToConstant: 64),
      scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: keypadArea.topAnchor),
      column.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 56),
      column.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 24),
      column.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -24),
      column.bottomAnchor.constraint(lessThanOrEqualTo: scroll.contentLayoutGuide.bottomAnchor),
      keypadArea.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 28),
      keypadArea.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -28),
      keypadArea.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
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
    }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    updatePhaseCopySlotHeight()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    attachedScene = view.window?.windowScene
    guard displayIsSafe() else { finish(.failure(.screenCaptureActive)); return }
    shield.isHidden = true
    entryAppearance.reveal([header, scroll, keypadArea])
    UIAccessibility.post(notification: .screenChanged, argument: indicators)
  }

  override func viewWillDisappear(_ animated: Bool) {
    shield.isHidden = false
    super.viewWillDisappear(animated)
  }

  private func makePhaseMeasurement(for purpose: IOSWalletPINPurpose) -> UIStackView {
    let prompt = IOSNativeTitleLabel(size: 28)
    prompt.text = purpose.prompt
    prompt.textAlignment = .center
    let detail = IOSNativeTextLabel(size: 16, weight: "Regular", lineHeight: 24)
    detail.text = purpose.detail
    detail.textAlignment = .center
    detail.textColor = IOSRecoveryStyle.secondary
    detail.widthAnchor.constraint(lessThanOrEqualToConstant: 310).isActive = true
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

  private func updatePhaseCopySlotHeight() {
    guard !measuringPhaseCopy, phaseCopySlot.bounds.width > 0 else { return }
    measuringPhaseCopy = true
    defer { measuringPhaseCopy = false }
    let target = CGSize(
      width: phaseCopySlot.bounds.width,
      height: UIView.layoutFittingCompressedSize.height)
    let height = phaseMeasurementStacks.map { measurement -> CGFloat in
      measurement.bounds.size.width = target.width
      measurement.setNeedsLayout()
      measurement.layoutIfNeeded()
      return measurement.systemLayoutSizeFitting(
        target,
        withHorizontalFittingPriority: .required,
        verticalFittingPriority: .fittingSizeLevel).height
    }.max() ?? 0
    let rounded = ceil(height)
    guard rounded > 0, abs(phaseCopySlotHeightConstraint.constant - rounded) > 0.5 else {
      return
    }
    phaseCopySlotHeightConstraint.constant = rounded
    view.setNeedsLayout()
  }

  private func keypadRow(_ buttons: [UIButton]) -> UIStackView {
    let row = UIStackView(arrangedSubviews: buttons)
    row.axis = .horizontal
    row.distribution = .fillEqually
    row.spacing = 0
    return row
  }
  private func digitButton(_ value: Int) -> UIButton {
    let button = UIButton(type: .system)
    button.setTitle(String(value), for: .normal)
    button.titleLabel?.font = IOSRecoveryStyle.font(30, "Regular")
    button.setTitleColor(IOSRecoveryStyle.heading, for: .normal)
    button.heightAnchor.constraint(equalToConstant: 72).isActive = true
    button.backgroundColor = .clear
    button.addAction(UIAction { [weak self] _ in self?.append(UInt8(value)) }, for: .touchUpInside)
    keypadControls.append(button)
    return button
  }
  private func append(_ digit: UInt8) {
    guard !closed, acceptingInput, displayIsSafe(), pin.append(digit) else { return }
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
    for (index, view) in indicators.arrangedSubviews.enumerated() {
      let filled = index < presentedPINCount
      view.backgroundColor = filled ? IOSRecoveryStyle.heading : .clear
      view.layer.borderWidth = filled ? 0 : 1.5
    }
    indicators.accessibilityValue = IOSNativeCopy.walletPINProgress(presentedPINCount)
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
      feedbackLabel.text = nil
      setKeypadEnabled(true)
      return
    }
    let seconds = Int(ceil(remaining))
    feedbackLabel.text = IOSNativeCopy.walletPINRetryCountdown(
      minutes: seconds / 60, seconds: seconds % 60)
  }
  private func setKeypadEnabled(_ enabled: Bool) {
    keypadControls.forEach { $0.isEnabled = enabled }
    keypadControls.forEach { $0.alpha = enabled ? 1 : 0.32 }
  }
  private func displayIsSafe() -> Bool {
    #if DEBUG
    if let testDisplaySafety { return testDisplaySafety() }
    #endif
    guard UIApplication.shared.applicationState == .active,
          let scene = attachedScene ?? view.window?.windowScene,
          scene.activationState == .foregroundActive else { return false }
    return !scene.screen.isCaptured
  }
  private func captureChanged() {
    guard !closed, !displayIsSafe() else { return }
    finish(.failure(.screenCaptureActive))
  }
  private func requestSetup() {
    guard !closed, acceptingInput, setup.isEnabled, let action = setupAction else { return }
    closed = true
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
    setupAction = nil
    phaseBackAction = nil
    completion = nil
    inFlightCancellation = nil
    action()
    dismissWithGroundCover()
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
    setup.isEnabled = false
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
    setupAction = nil
    phaseBackAction = nil
    if case .failure = result { pin.erase() }
    callback?(result)
    dismissWithGroundCover()
  }

  func replace(
    purpose: IOSWalletPINPurpose,
    walletName: String? = nil,
    feedback: IOSWalletPINFeedback,
    setupAction: (() -> Void)? = nil,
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
    self.setupAction = purpose == .unlock ? setupAction : nil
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
    presentConfirmationMismatchSignal(reduceMotion: reduceMotion)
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

  private func presentConfirmationMismatchSignal(reduceMotion: Bool) {
    guard feedback == .confirmationMismatch else { return }
    UINotificationFeedbackGenerator().notificationOccurred(.error)
    #if DEBUG
    testConfirmationMismatchSignaled?()
    #endif
    guard !reduceMotion else { return }
    let animation = CAKeyframeAnimation(keyPath: "transform.translation.x")
    animation.values = [0, -8, 8, -6, 6, -3, 3, 0]
    animation.duration = 0.32
    animation.calculationMode = .cubic
    indicators.layer.add(animation, forKey: "confirmation-mismatch")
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
    setupAction = nil
    phaseBackAction = nil
    // A closing recovery parent owns the one dismissal/reveal of its entire
    // native stack. Private input is already erased and concealed above.
    if revealing { dismissWithGroundCover() }
  }

  private func applyPhaseCopy() {
    titleLabel.text = purpose.title
    promptLabel.text = purpose.prompt
    indicators.accessibilityLabel = purpose.prompt
    let detail = purpose == .delete
      ? IOSNativeCopy.walletPINDeleteDetail(
        walletName: walletName.flatMap { $0.isEmpty ? nil : $0 }
          ?? IOSNativeCopy.walletPINDefaultWalletName)
      : purpose.detail
    detailLabel.text = detail
    detailLabel.isHidden = detail == nil
    back.isHidden = purpose == .unlock
    back.isEnabled = true
    back.isAccessibilityElement = purpose != .unlock
    setup.isHidden = purpose != .unlock || setupAction == nil
    setup.isEnabled = true
    setup.isAccessibilityElement = !setup.isHidden
    feedbackLabel.text = feedback.immediateMessage
    setKeypadEnabled(true)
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

/// Owns one visible PIN prompt and its exact asynchronous native attempt. A
/// cancellation revokes the attempt generation first, then waits for any
/// accepted worker to return before reporting that cleanup is complete.
final class IOSWalletPINAttemptFlow {
  typealias Attempt = (IOSWalletPIN, @escaping () -> Bool) throws -> IOSWalletAttemptResult
  typealias Presenter = (IOSWalletPINViewController) throws -> Void
  typealias Completion = (Result<IOSWalletAttemptResult, IOSVaultFailure>) -> Void
  typealias SetupCompletion = (Result<Void, IOSVaultFailure>) -> Void

  private let purpose: IOSWalletPINPurpose
  private let walletName: String?
  private let worker: DispatchQueue
  private let presenter: Presenter
  private let attempt: Attempt
  private let revokedSuccessCleanup: (() throws -> Void)?
  private let setupCleanup: (() throws -> Void)?
  private let lock = NSLock()
  private var generation: UInt64 = 0
  private var running = false
  private var closed = false
  private var completion: Completion?
  private var setupCompletion: SetupCompletion?
  private var setupRequested = false
  private var setupCleanupRunning = false
  private var cleanupWaiters: [() -> Void] = []
  private var cancellationResultWaiters: [Completion] = []
  private weak var controller: IOSWalletPINViewController?

  init(
    purpose: IOSWalletPINPurpose,
    walletName: String? = nil,
    worker: DispatchQueue,
    presenter: @escaping Presenter,
    attempt: @escaping Attempt,
    revokedSuccessCleanup: (() throws -> Void)? = nil,
    setupCleanup: (() throws -> Void)? = nil
  ) {
    self.purpose = purpose
    self.walletName = walletName
    self.worker = worker
    self.presenter = presenter
    self.attempt = attempt
    self.revokedSuccessCleanup = revokedSuccessCleanup
    self.setupCleanup = purpose == .unlock ? setupCleanup : nil
  }

  func start(
    setupCompletion: SetupCompletion? = nil,
    completion: @escaping Completion
  ) {
    precondition(Thread.isMainThread)
    lock.lock()
    guard !closed, self.completion == nil,
          setupCompletion == nil || setupCleanup != nil else {
      lock.unlock(); completion(.failure(.busy)); return
    }
    self.completion = completion
    self.setupCompletion = setupCompletion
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
    let setupAction: (() -> Void)? = setupCleanup == nil ? nil : { [weak self] in
      guard let self else { return }
      self.requestSetup(ticket: ticket)
    }
    let handler: IOSWalletPINViewController.Completion = { [weak self] result in
      self?.received(result, ticket: ticket)
    }
    if let controller {
      controller.replace(
        purpose: purpose, walletName: walletName, feedback: feedback,
        setupAction: setupAction, completion: handler)
      return
    }
    let controller = IOSWalletPINViewController(
      purpose: purpose, walletName: walletName, feedback: feedback,
      setupAction: setupAction, completion: handler)
    self.controller = controller
    do { try presenter(controller) }
    catch { finish(.failure((error as? IOSVaultFailure) ?? .inactive), ticket: ticket) }
  }

  private func requestSetup(ticket: UInt64) {
    precondition(Thread.isMainThread)
    lock.lock()
    guard !closed, generation == ticket, setupCleanup != nil else {
      lock.unlock(); return
    }
    setupRequested = true
    closed = true
    generation &+= 1
    let running = running
    lock.unlock()
    if !running { beginSetupCleanup(after: nil) }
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
    setupCompletion = nil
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
    if setupRequested {
      lock.unlock()
      beginSetupCleanup(after: nil)
      return
    }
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
    if setupRequested {
      lock.unlock()
      beginSetupCleanup(after: outcome)
      return
    }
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

  private func beginSetupCleanup(
    after outcome: Result<IOSWalletAttemptResult, IOSVaultFailure>?
  ) {
    precondition(Thread.isMainThread)
    lock.lock()
    guard setupRequested, !running, !setupCleanupRunning,
          let setupCleanup else { lock.unlock(); return }
    setupCleanupRunning = true
    lock.unlock()
    worker.async { [weak self] in
      guard let self else { return }
      let result: Result<Void, IOSVaultFailure>
      do {
        try setupCleanup()
        if case .failure(.storage)? = outcome { result = .failure(.storage) }
        else { result = .success(()) }
      } catch {
        result = .failure((error as? IOSVaultFailure) ?? .storage)
      }
      DispatchQueue.main.async { self.finishSetupCleanup(result) }
    }
  }

  private func finishSetupCleanup(_ result: Result<Void, IOSVaultFailure>) {
    precondition(Thread.isMainThread)
    lock.lock()
    guard setupCleanupRunning else { lock.unlock(); return }
    setupCleanupRunning = false
    let callback = setupCompletion
    setupCompletion = nil
    completion = nil
    let waiters = cleanupWaiters
    cleanupWaiters.removeAll()
    let resultWaiters = cancellationResultWaiters
    cancellationResultWaiters.removeAll()
    lock.unlock()
    callback?(result)
    let cancellation: Result<IOSWalletAttemptResult, IOSVaultFailure>
    switch result {
    case .success: cancellation = .failure(.cancelled)
    case .failure(let failure): cancellation = .failure(failure)
    }
    controller?.finishPresentation()
    resultWaiters.forEach { $0(cancellation) }
    waiters.forEach { $0() }
  }

  #if DEBUG
  func testRequestSetup() {
    precondition(Thread.isMainThread)
    lock.lock()
    let ticket = generation
    lock.unlock()
    requestSetup(ticket: ticket)
  }
  #endif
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
