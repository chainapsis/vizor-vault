import UIKit

enum IOSPassphraseSpaceWarning {
  static func matches(_ value: String) -> Bool {
    var first = true, previousSpace = false
    for scalar in value.unicodeScalars {
      let space = scalar.properties.generalCategory == .spaceSeparator
      if space && (first || previousSpace) { return true }
      first = false; previousSpace = space
    }
    return previousSpace
  }
}

/// Native-only passphrase input. Flutter receives only the operation id and a
/// terminal status; text never leaves this controller through a channel.
final class IOSPassphraseViewController: UIViewController, UITextFieldDelegate, UIGestureRecognizerDelegate {
  enum CaptureState { case safe, captured, unknown }
  let id: String
  private let coordinator: IOSVaultCoordinator
  private let storageOwner: IOSVaultStorageGate.Owner
  private var completion: ((Result<Void, IOSVaultFailure>) -> Void)?
  private var closeWaiters: [(Result<Void, IOSVaultFailure>) -> Void] = []
  private var cleanupResult: Result<Void, IOSVaultFailure>?
  private var terminalResult: Result<Void, IOSVaultFailure>?
  private var started = false
  private var closed = false
  private var authenticating = false
  private var returnCover: UIView?
  private var observers: [NSObjectProtocol] = []
  private weak var attachedWindow: UIWindow?
  private weak var attachedScene: UIWindowScene?
  private let shield = UIView()
  private let entryAppearance = IOSNativeEntryAppearance()
  private let scroll = IOSNativeOverflowScrollView()
  private let column = UIStackView()
  private let dock = UIStackView()
  private let navigationBar = UIView()
  private let navigationTitle = IOSNativeTextLabel(role: IOSVaultFoundation.headline)
  private var dockRestingBottom: NSLayoutConstraint?
  private var dockKeyboardBottom: NSLayoutConstraint?
  private var lastVisibleViewport = CGRect.null
  private lazy var edgeBack = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(edgeBackChanged))
  private var pendingViewportReveal = false
  private let first = IOSPrivateTextField()
  private let confirmation = IOSPrivateTextField()
  private var fieldHeights: [(UITextField, NSLayoutConstraint)] = []
  private lazy var firstLabel = inputLabel(IOSNativeCopy.passphrase)
  private lazy var confirmationLabel = inputLabel(IOSNativeCopy.confirmPassphrase)
  private lazy var firstGroup = inputGroup(label: firstLabel, field: first)
  private lazy var confirmationGroup = inputGroup(label: confirmationLabel, field: confirmation)
  private lazy var errorLabel = IOSNativeTextLabel(role: IOSVaultFoundation.TypeRole(
    size: 16, lineHeight: 22, weight: .medium, tracking: -0.31, tabular: false))
  private lazy var currentErrorLabel = IOSNativeTextLabel(size: 16, weight: "Medium", lineHeight: 22)
  private let errorGroup = UIStackView()
  private var errorLeading: NSLayoutConstraint?
  private let errorReserve = UIView()
  private let spaceWarningGroup = UIStackView()
  private lazy var spaceWarningLabel = IOSNativeTextLabel(size: 16, weight: "Medium", lineHeight: 22)
  private lazy var submitButton = IOSRecoveryButton(title: IOSNativeCopy.openWallet, filled: true)
  private let cancelButton = IOSHiddenBackButton()
  #if DEBUG
  private var testCapture: (() -> CaptureState)?
  var testMarkedText: (() -> Bool)?
  var testFocus: ((UIView) -> Void)?
  var testSpaceWarningAnnouncement: ((String) -> Void)?
  var testSpaceWarningVisible: Bool { !spaceWarningGroup.isHidden }
  var testSpaceWarningView: UIView { spaceWarningGroup }
  func setTestCapture(_ value: @escaping () -> CaptureState) { testCapture = value }
  func testSubmit() { submit() }
  func testFillPublicFixture() {
    first.text = " public café passphrase "
    confirmation.text = " public café passphrase "
    first.sendActions(for: .editingChanged)
  }
  func testCaptureChanged() { captureChanged() }
  var testFirstField: UITextField { first }
  var testConfirmationField: UITextField { confirmation }
  var testFirstLabel: UILabel { firstLabel }
  var testConfirmationLabel: UILabel { confirmationLabel }
  var testScrollView: UIScrollView { scroll }
  var testSubmitButton: UIButton { submitButton }
  var testCancelButton: UIButton { cancelButton }
  var testNavigationTitle: UILabel { navigationTitle }
  var testFirstGroup: UIView { firstGroup }
  var testConfirmationGroup: UIView { confirmationGroup }
  var testError: String? { errorLabel.text ?? currentErrorLabel.text }
  var testErrorLabel: UILabel { errorLabel.isHidden ? currentErrorLabel : errorLabel }
  func testEdgeBack() { finishEdgeBack(translation: view.bounds.width, velocity: 0) }
  #if VAULT_NATIVE_POLISH_CAPTURE
  func testPresentUnreadableInput() {
    clearFields()
    showInputError(IOSNativeCopy.passphraseUnreadable)
  }
  #endif
  #endif

  init(
    id: String, coordinator: IOSVaultCoordinator, storageOwner: IOSVaultStorageGate.Owner,
    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) {
    self.id = id
    self.coordinator = coordinator
    self.storageOwner = storageOwner
    self.completion = completion
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .fullScreen
    isModalInPresentation = true
    restorationIdentifier = nil
  }
  required init?(coder: NSCoder) { nil }

  deinit {
    observers.forEach(NotificationCenter.default.removeObserver)
    clearFields()
    if completion != nil { storageOwner.abandon() }
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = IOSRecoveryStyle.ground
    do { try IOSRecoveryStyle.registerFonts() }
    catch {
      DispatchQueue.main.async { [weak self] in self?.complete(.failure(.unavailable)) }
      return
    }
    view.accessibilityViewIsModal = true
    column.axis = .vertical
    column.spacing = 10
    column.translatesAutoresizingMaskIntoConstraints = false
    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.alwaysBounceVertical = false
    scroll.bounces = false
    edgeBack.edges = .left
    edgeBack.delegate = self
    view.addGestureRecognizer(edgeBack)
    dock.axis = .vertical
    dock.spacing = column.spacing
    dock.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scroll)
    view.addSubview(dock)
    view.addSubview(navigationBar)
    view.addSubview(cancelButton)
    navigationBar.translatesAutoresizingMaskIntoConstraints = false
    navigationTitle.translatesAutoresizingMaskIntoConstraints = false
    navigationTitle.text = IOSNativeCopy.passphraseTitle
    navigationTitle.textColor = IOSRecoveryStyle.heading
    navigationTitle.textAlignment = .center
    navigationTitle.numberOfLines = 0
    navigationTitle.lineBreakMode = .byWordWrapping
    navigationTitle.accessibilityIdentifier = IOSNativeAccessibilityID.passphraseScreen
    navigationTitle.accessibilityTraits.insert(.header)
    navigationBar.addSubview(navigationTitle)
    cancelButton.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(column)
    let restingBottom = dock.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
    let keyboardBottom = dock.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor)
    dockRestingBottom = restingBottom
    dockKeyboardBottom = keyboardBottom
    restingBottom.priority = .defaultHigh
    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      navigationBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      navigationBar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 10),
      navigationBar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -10),
      navigationBar.heightAnchor.constraint(greaterThanOrEqualToConstant: 52),
      navigationTitle.topAnchor.constraint(equalTo: navigationBar.topAnchor, constant: 8),
      navigationTitle.bottomAnchor.constraint(equalTo: navigationBar.bottomAnchor, constant: -8),
      navigationTitle.leadingAnchor.constraint(equalTo: navigationBar.leadingAnchor, constant: 48),
      navigationTitle.trailingAnchor.constraint(equalTo: navigationBar.trailingAnchor, constant: -48),
      scroll.topAnchor.constraint(equalTo: navigationBar.bottomAnchor),
      cancelButton.centerYAnchor.constraint(equalTo: navigationBar.centerYAnchor),
      cancelButton.leadingAnchor.constraint(equalTo: navigationBar.leadingAnchor),
      cancelButton.widthAnchor.constraint(equalToConstant: 48),
      cancelButton.heightAnchor.constraint(equalToConstant: 48),
      scroll.bottomAnchor.constraint(equalTo: dock.topAnchor, constant: -4),
      dock.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
      dock.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
      keyboardBottom,
      restingBottom,
      column.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 24),
      column.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -24),
      column.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
      column.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -40),
      column.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -48),
    ])
    let explanation = IOSNativeTextLabel(role: IOSVaultFoundation.body)
    explanation.text = IOSNativeCopy.passphraseExplanation
    explanation.textColor = IOSRecoveryStyle.secondary
    explanation.textAlignment = .center
    column.addArrangedSubview(explanation)
    column.setCustomSpacing(28, after: explanation)
    configure(first, label: IOSNativeCopy.enterPassphrase)
    configure(confirmation, label: IOSNativeCopy.enterPassphraseAgain)
    confirmation.accessibilityLabel = IOSNativeCopy.confirmPassphrase
    first.returnKeyType = .next
    confirmation.returnKeyType = .done
    first.accessibilityIdentifier = IOSNativeAccessibilityID.passphraseInput
    confirmation.accessibilityIdentifier = IOSNativeAccessibilityID.passphraseConfirmation
    column.addArrangedSubview(firstGroup)
    column.addArrangedSubview(confirmationGroup)
    column.setCustomSpacing(12, after: firstGroup)
    column.setCustomSpacing(0, after: confirmationGroup)
    errorLabel.numberOfLines = 0
    errorLabel.textColor = IOSRecoveryStyle.role(0x963E49, 0xED9FA7)
    errorLabel.isHidden = true
    errorGroup.isHidden = true
    errorGroup.axis = .horizontal; errorGroup.alignment = .top
    errorGroup.addArrangedSubview(errorLabel)
    currentErrorLabel.numberOfLines = 0
    currentErrorLabel.textColor = IOSRecoveryStyle.role(0x963E49, 0xED9FA7)
    currentErrorLabel.adjustsFontForContentSizeCategory = true
    currentErrorLabel.setContentCompressionResistancePriority(.required, for: .vertical)
    currentErrorLabel.setContentHuggingPriority(.required, for: .vertical)
    currentErrorLabel.isHidden = true
    errorGroup.addArrangedSubview(currentErrorLabel)
    errorGroup.isHidden = true
    errorGroup.translatesAutoresizingMaskIntoConstraints = false
    errorReserve.addSubview(errorGroup)
    let errorReserveHeight = errorReserve.heightAnchor.constraint(greaterThanOrEqualToConstant: 0)
    let errorLeading = errorGroup.leadingAnchor.constraint(equalTo: errorReserve.leadingAnchor, constant: 4)
    self.errorLeading = errorLeading
    NSLayoutConstraint.activate([
      errorReserveHeight,
      errorGroup.topAnchor.constraint(equalTo: errorReserve.topAnchor),
      errorLeading,
      errorGroup.trailingAnchor.constraint(equalTo: errorReserve.trailingAnchor),
      errorGroup.bottomAnchor.constraint(lessThanOrEqualTo: errorReserve.bottomAnchor),
    ])
    column.addArrangedSubview(errorReserve)
    errorReserve.isHidden = true
    column.setCustomSpacing(8, after: errorReserve)
    spaceWarningGroup.axis = .horizontal; spaceWarningGroup.alignment = .top
    spaceWarningLabel.text = IOSNativeCopy.passphraseSpaceWarning
    spaceWarningLabel.numberOfLines = 0
    spaceWarningLabel.adjustsFontForContentSizeCategory = true
    spaceWarningLabel.textColor = IOSRecoveryStyle.heading
    spaceWarningLabel.setContentCompressionResistancePriority(.required, for: .vertical)
    spaceWarningLabel.setContentHuggingPriority(.required, for: .vertical)
    spaceWarningGroup.addArrangedSubview(spaceWarningLabel)
    spaceWarningGroup.isHidden = true; column.addArrangedSubview(spaceWarningGroup)
    submitButton.useTypography(IOSVaultFoundation.headline)
    submitButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 54).isActive = true
    cancelButton.accessibilityLabel = IOSNativeCopy.cancel
    submitButton.accessibilityIdentifier = IOSNativeAccessibilityID.passphraseOpen
    cancelButton.accessibilityIdentifier = IOSNativeAccessibilityID.passphraseCancel
    submitButton.addAction(UIAction { [weak self] _ in
      self?.submit()
    }, for: .touchUpInside)
    cancelButton.addAction(UIAction { [weak self] _ in self?.cancel() }, for: .touchUpInside)
    dock.addArrangedSubview(submitButton)
    updateSubmitAvailability()
    shield.backgroundColor = IOSRecoveryStyle.ground
    shield.translatesAutoresizingMaskIntoConstraints = false
    shield.isUserInteractionEnabled = true
    shield.accessibilityElementsHidden = true
    view.addSubview(shield)
    NSLayoutConstraint.activate([
      shield.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      shield.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      shield.topAnchor.constraint(equalTo: view.topAnchor),
      shield.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    setContentAccessibilityHidden(true)
    entryAppearance.prepare([scroll, dock, cancelButton], over: view)
    observers.append(NotificationCenter.default.addObserver(
      forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main
    ) { [weak self] notification in self?.keyboardFrameWillChange(notification) })
    observers.append(NotificationCenter.default.addObserver(
      forName: UIResponder.keyboardDidChangeFrameNotification, object: nil, queue: .main
    ) { [weak self] _ in
      DispatchQueue.main.async { [weak self] in self?.revealCurrentFeedback() }
    })
    observers.append(NotificationCenter.default.addObserver(
      forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.cancel() })
    observers.append(NotificationCenter.default.addObserver(
      forName: UIApplication.userDidTakeScreenshotNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.cancel() })
    if #available(iOS 17.0, *) {
      registerForTraitChanges([UITraitSceneCaptureState.self]) {
        (owner: IOSPassphraseViewController, _: UITraitCollection) in owner.captureChanged()
      }
    }
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    guard !closed, !started else { return }
    attachedWindow = view.window
    attachedScene = view.window?.windowScene
    guard displayIsSafe() else { complete(.failure(.unavailable)); return }
    started = true
    let failure = coordinator.withStorageOwner(storageOwner) {
      coordinator.beginPassphrase(id: id) { [weak self] result in
        self?.complete(result)
      }
    }
    if let failure { complete(.failure(failure)); return }
    revealInput()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    edgeBack.edges = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? .right : .left
    let resting = max(16 - view.safeAreaInsets.bottom, 0)
    let keyboardHeight = max(0, view.bounds.maxY - view.keyboardLayoutGuide.layoutFrame.minY)
    dockRestingBottom?.constant = -resting
    dockKeyboardBottom?.constant = keyboardHeight > view.safeAreaInsets.bottom + 1 ? -16 : -resting
    if started, !closed, attachedWindow !== view.window || attachedScene !== view.window?.windowScene { cancel() }
    let viewport = scroll.convert(scroll.bounds.inset(by: scroll.adjustedContentInset), to: view)
    let overflows = scroll.contentSize.height > scroll.bounds.inset(by: scroll.adjustedContentInset).height + 0.5
    scroll.bounces = overflows
    if viewport != lastVisibleViewport {
      lastVisibleViewport = viewport
      scheduleViewportReveal()
    }
  }

  override func viewWillDisappear(_ animated: Bool) {
    if !closed { cancel() }
    super.viewWillDisappear(animated)
  }

  func willResignActive() {
    precondition(Thread.isMainThread)
    shield.isHidden = false
    setContentAccessibilityHidden(true)
  }

  func close(afterCleanup: ((Result<Void, IOSVaultFailure>) -> Void)? = nil) {
    if let afterCleanup { closeWaiters.append(afterCleanup) }
    cancel()
  }

  private func configure(_ field: UITextField, label: String) {
    field.delegate = self
    field.isSecureTextEntry = true
    // Keep secure entry while suppressing credential AutoFill heuristics.
    field.textContentType = .oneTimeCode
    field.autocorrectionType = .no
    field.spellCheckingType = .no
    field.smartQuotesType = .no
    field.smartDashesType = .no
    field.smartInsertDeleteType = .no
    field.autocapitalizationType = .none
    if #available(iOS 17.0, *) { field.inlinePredictionType = .no }
    field.clearButtonMode = .never
    field.isAccessibilityElement = true
    field.accessibilityLabel = label
    field.accessibilityValue = nil
    field.placeholder = label
    field.restorationIdentifier = nil
    field.borderStyle = .none
    field.backgroundColor = .clear
    field.layer.cornerRadius = 0
    field.layer.borderWidth = 0
    field.clipsToBounds = true
    field.contentVerticalAlignment = .center
    field.font = IOSVaultFoundation.body.font(compatibleWith: traitCollection)
    updateFieldTypography(field)
    let height = field.heightAnchor.constraint(equalToConstant: ceil(field.font!.pointSize * 24 / 17) + 8)
    fieldHeights.append((field, height))
    height.isActive = true
    field.addTarget(self, action: #selector(inputChanged), for: .editingChanged)
  }

  @objc private func inputChanged() {
    updateSpaceWarning()
    updateSubmitAvailability()
  }

  private func updateSpaceWarning() {
    let show = !firstGroup.isHidden && (first.text.map(IOSPassphraseSpaceWarning.matches) ?? false)
    let announce = show && spaceWarningGroup.isHidden
    spaceWarningGroup.isHidden = !show
    updateFeedbackSpacing()
    if announce {
      let message = IOSNativeCopy.passphraseSpaceWarning
      #if DEBUG
      testSpaceWarningAnnouncement?(message)
      #endif
      UIAccessibility.post(notification: .announcement, argument: message)
      DispatchQueue.main.async { [weak self] in self?.revealCurrentFeedback() }
    }
  }

  private var hasInitialInput: Bool {
    guard let firstValue = first.text, let confirmationValue = confirmation.text else { return false }
    return !firstValue.isEmpty && !confirmationValue.isEmpty
  }

  private func updateSubmitAvailability() {
    let matches = first.text.map { value in
      confirmation.text.map { IOSPassphraseConfirmation.matches(value, $0) } ?? false
    } ?? false
    submitButton.isEnabled = !closed && !authenticating && hasInitialInput && matches
  }

  private func inputLabel(_ text: String) -> UILabel {
    let value = IOSNativeTextLabel(role: IOSVaultFoundation.footnote)
    value.text = text
    value.textColor = IOSRecoveryStyle.secondary
    // The secure field retains the spoken label. Keep this visible label out
    // of the accessibility tree so VoiceOver does not announce it twice.
    value.isAccessibilityElement = false
    value.accessibilityElementsHidden = true
    return value
  }

  private func inputGroup(label: UILabel, field: UITextField) -> UIStackView {
    let group = IOSHiddenInputCard(arrangedSubviews: [label, field])
    group.axis = .vertical
    group.spacing = 0
    group.isLayoutMarginsRelativeArrangement = true
    group.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 10, leading: 16, bottom: 8, trailing: 8)
    group.backgroundColor = IOSRecoveryStyle.base
    group.layer.cornerRadius = 16
    group.layer.cornerCurve = .continuous
    group.layer.borderWidth = 3
    group.layer.borderColor = UIColor.clear.cgColor
    group.layer.shadowColor = IOSRecoveryStyle.role(0x141818, 0x141818).cgColor
    group.layer.shadowOpacity = traitCollection.userInterfaceStyle == .dark ? 0 : 0.08
    group.layer.shadowRadius = 2
    group.layer.shadowOffset = CGSize(width: 0, height: 1)
    group.heightAnchor.constraint(greaterThanOrEqualToConstant: 72).isActive = true
    return group
  }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    if textField === first { confirmation.becomeFirstResponder() }
    else if submitButton.isEnabled { submit() }
    return false
  }

  private func submit() {
    guard !closed, !authenticating else { return }
    guard hasInitialInput else {
      showInputError(IOSNativeCopy.passphraseRequired)
      return
    }
    let hasMarkedText: Bool
    #if DEBUG
    hasMarkedText = testMarkedText?() ?? (first.markedTextRange != nil || confirmation.markedTextRange != nil)
    #else
    hasMarkedText = first.markedTextRange != nil || confirmation.markedTextRange != nil
    #endif
    guard !hasMarkedText else {
      showError(IOSNativeCopy.passphraseFinishBoth)
      return
    }
    autoreleasepool {
      guard let firstValue = first.text, let confirmationValue = confirmation.text else {
        clearFields(); showInputError(IOSNativeCopy.passphraseUnreadable); return
      }
      guard CFStringGetLength(firstValue as CFString) <= IOSPassphraseUTF8.maximumUTF16Units,
            CFStringGetLength(confirmationValue as CFString) <= IOSPassphraseUTF8.maximumUTF16Units else {
        clearFields()
        showInputError(IOSNativeCopy.passphraseTooLongRetry)
        return
      }
      guard let firstBytes = IOSPassphraseUTF8(firstValue),
            let confirmationBytes = IOSPassphraseUTF8(confirmationValue) else {
        clearFields(); showInputError(IOSNativeCopy.passphraseUnreadable); return
      }
      defer {
        firstBytes.close(); confirmationBytes.close(); clearFields()
      }
      beginAuthentication()
      coordinator.submitPassphrase(
        id: id, first: firstBytes, confirmation: confirmationBytes
      ) { [weak self] result in self?.attemptFinished(result) }
    }
  }

  private func beginAuthentication() {
    authenticating = true
    updateSubmitAvailability()
    errorLabel.isHidden = true
    errorGroup.isHidden = true
    errorReserve.isHidden = true
    first.resignFirstResponder(); confirmation.resignFirstResponder()
    shield.isHidden = false
    setContentAccessibilityHidden(true)
  }

  private func attemptFinished(_ result: Result<Void, IOSVaultFailure>) {
    guard !closed else { return }
    authenticating = false
    switch result {
    case .success:
      break // The terminal begin callback owns successful publication.
    case .failure(.passphraseMismatch):
      showInputError(IOSNativeCopy.passphrasesDoNotMatch, prototypeMismatch: true)
    case .failure(.invalidInput):
      showInputError(IOSNativeCopy.passphraseInvalid)
    case .failure(.resourceLimit):
      showInputError(IOSNativeCopy.passphraseTooLongRetry)
    case .failure(.cancelled):
      complete(.failure(.cancelled))
    case .failure(.denied):
      complete(.failure(.denied))
    case .failure(.expired):
      complete(.failure(.expired))
    case .failure(.unavailable):
      complete(.failure(.unavailable))
    case .failure(let failure):
      complete(.failure(failure))
    }
  }

  private func showInputError(_ message: String, prototypeMismatch: Bool = false) {
    updateSubmitAvailability()
    revealInput(restoreKeyboard: true)
    showError(message, prototypeMismatch: prototypeMismatch)
  }

  func textFieldDidBeginEditing(_ textField: UITextField) {
    updateInputBorders()
    // Run after UIKit's caret scrolling so the label and card padding also fit.
    DispatchQueue.main.async { [weak self] in self?.revealFocusedCard() }
  }
  func textFieldDidEndEditing(_ textField: UITextField) { updateInputBorders() }
  private func updateInputBorders() {
    for (field, group) in [(first, firstGroup), (confirmation, confirmationGroup)] {
      let target = (field.isFirstResponder ? IOSRecoveryStyle.heading : .clear)
        .resolvedColor(with: traitCollection).cgColor
      let current = group.layer.presentation()?.borderColor ?? group.layer.borderColor
      group.layer.removeAnimation(forKey: IOSHiddenInputCard.focusAnimationKey)
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      group.layer.borderColor = target
      CATransaction.commit()
      if !UIAccessibility.isReduceMotionEnabled, group.window != nil, !group.isHidden,
         let current, current != target {
        let animation = CABasicAnimation(keyPath: "borderColor")
        animation.fromValue = current
        animation.toValue = target
        animation.duration = Double(IOSVaultFoundation.quickMillis) / 1000
        animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
        group.layer.add(animation, forKey: IOSHiddenInputCard.focusAnimationKey)
      }
      group.layer.shadowOpacity = traitCollection.userInterfaceStyle == .dark ? 0 : 0.08
    }
  }
  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    for (field, height) in fieldHeights {
      updateFieldTypography(field)
      height.constant = ceil(field.font!.pointSize * 24 / 17) + 8
    }
    updateInputBorders()
    DispatchQueue.main.async { [weak self] in self?.revealFocusedCard() }
  }

  private func updateFieldTypography(_ field: UITextField) {
    let font = IOSVaultFoundation.body.font(compatibleWith: traitCollection)
    field.font = font
    field.defaultTextAttributes = [.font: font, .kern: -0.41, .foregroundColor: IOSRecoveryStyle.heading]
    if let hint = field.placeholder {
      field.attributedPlaceholder = NSAttributedString(string: hint, attributes: [
        .font: font, .kern: IOSVaultFoundation.body.tracking,
        .foregroundColor: IOSVaultFoundation.color(
          light: IOSVaultFoundation.Light.inkTertiary, dark: IOSVaultFoundation.Dark.inkTertiary),
      ])
    }
  }
  private func setContentAccessibilityHidden(_ hidden: Bool) {
    if hidden {
      entryAppearance.conceal()
      for group in [firstGroup, confirmationGroup] {
        group.layer.removeAnimation(forKey: IOSHiddenInputCard.focusAnimationKey)
      }
    }
    column.accessibilityElementsHidden = hidden
    navigationBar.accessibilityElementsHidden = hidden
    dock.accessibilityElementsHidden = hidden
    cancelButton.accessibilityElementsHidden = hidden
    cancelButton.isAccessibilityElement = !hidden
  }

  private func revealInput(focus: UIView? = nil, restoreKeyboard: Bool = false) {
    guard !closed, displayIsSafe() else { cancel(); return }
    setContentAccessibilityHidden(false)
    shield.isHidden = true
    entryAppearance.reveal([scroll, dock, cancelButton])
    DispatchQueue.main.async { [weak self] in
      guard let self, !self.closed, self.displayIsSafe() else { return }
      if restoreKeyboard {
        guard self.started, self.storageOwner.isCurrent,
              !self.authenticating,
              self.viewIfLoaded?.window != nil,
              !self.firstGroup.isHidden, !self.confirmationGroup.isHidden,
              !self.first.isHidden, !self.confirmation.isHidden,
              self.first.isDescendant(of: self.view),
              self.first.window === self.attachedWindow else { return }
        self.first.becomeFirstResponder()
      }
      #if DEBUG
      if let testFocus { testFocus(focus ?? first); return }
      #endif
      UIAccessibility.post(notification: .screenChanged, argument: focus ?? first)
    }
  }

  private func showError(_ message: String, prototypeMismatch: Bool = false) {
    errorLabel.text = prototypeMismatch ? message : nil
    currentErrorLabel.text = prototypeMismatch ? nil : message
    errorLabel.isHidden = !prototypeMismatch
    currentErrorLabel.isHidden = prototypeMismatch
    errorLeading?.constant = prototypeMismatch ? 4 : 0
    errorGroup.isHidden = false
    updateFeedbackSpacing()
    DispatchQueue.main.async { [weak self] in self?.revealCurrentFeedback() }
    UIAccessibility.post(notification: .announcement, argument: message)
  }

  private func updateFeedbackSpacing() {
    errorReserve.isHidden = errorGroup.isHidden
    let mismatch = !errorGroup.isHidden && !errorLabel.isHidden
    let gap: CGFloat = mismatch ? 0 : !errorGroup.isHidden ? 12 : !spaceWarningGroup.isHidden ? 18 : 0
    column.setCustomSpacing(gap, after: confirmationGroup)
    column.setCustomSpacing(mismatch ? 8 : spaceWarningGroup.isHidden ? 0 : 18, after: errorReserve)
  }

  private var currentFeedback: UIView? {
    if !spaceWarningGroup.isHidden { return spaceWarningGroup }
    if !errorGroup.isHidden && !currentErrorLabel.isHidden { return currentErrorLabel }
    return nil
  }

  private func keyboardFrameWillChange(_ notification: Notification) {
    // The keyboard guide owns keyboard travel. Re-scrolling inside a second
    // animation races its intermediate viewport and UIKit's caret reveal.
    scheduleViewportReveal()
  }

  private func scheduleViewportReveal() {
    guard !pendingViewportReveal else { return }
    pendingViewportReveal = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.pendingViewportReveal = false
      UIView.performWithoutAnimation { self.revealCurrentFeedback() }
    }
  }

  @objc private func edgeBackChanged(_ gesture: UIScreenEdgePanGestureRecognizer) {
    guard gesture.state == .ended else { return }
    let direction: CGFloat = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
    finishEdgeBack(translation: direction * gesture.translation(in: view).x,
      velocity: direction * gesture.velocity(in: view).x)
  }

  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
    guard gestureRecognizer === edgeBack else { return true }
    let x = touch.location(in: view).x
    let leading = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? view.bounds.width - x : x
    return !closed && leading >= 0 && leading <= 20
  }

  static func shouldCommitEdgeBack(translation: CGFloat, velocity: CGFloat) -> Bool {
    velocity >= -100 && (translation >= 64 || (translation >= 16 && velocity >= 500))
  }

  private func finishEdgeBack(translation: CGFloat, velocity: CGFloat) {
    guard !closed, Self.shouldCommitEdgeBack(translation: translation, velocity: velocity) else { return }
    // Keep the same conceal, cancellation and native drain as the Back button.
    // No interactive dismissal can expose Flutter before cleanup completes.
    cancel()
  }

  private func revealFocusedCard() {
    guard started, !closed, !authenticating, shield.isHidden, viewIfLoaded?.window != nil else { return }
    let field: UITextField, group: UIView
    if first.isFirstResponder { field = first; group = firstGroup }
    else if confirmation.isFirstResponder { field = confirmation; group = confirmationGroup }
    else { return }
    guard !group.isHidden else { return }
    view.layoutIfNeeded()
    let viewport = scroll.bounds.inset(by: scroll.adjustedContentInset)
    let topClearance = min(24, viewport.height / 2)
    let dockTop = dock.convert(dock.bounds, to: scroll).minY
    let bottomClearance = max(min(32, viewport.height / 2), viewport.maxY - dockTop + 12)
    let availableHeight = max(0, viewport.height - topClearance - bottomClearance)
    var rect = group.convert(group.bounds, to: scroll)
    // An oversized card stays manually scrollable; keep its secure entry usable.
    // This does not satisfy whole-card visibility in a physically short viewport.
    if rect.height > availableHeight { rect = field.convert(field.bounds, to: scroll) }
    if let feedback = currentFeedback {
      let combined = rect.union(feedback.convert(feedback.bounds, to: scroll))
      if combined.height <= availableHeight { rect = combined }
    }
    rect.origin.y -= topClearance
    rect.size.height += topClearance + bottomClearance
    scroll.scrollRectToVisible(rect, animated: false)
  }

  private func revealCurrentFeedback() {
    if first.isFirstResponder || confirmation.isFirstResponder { revealFocusedCard(); return }
    guard started, !closed, !authenticating, shield.isHidden, viewIfLoaded?.window != nil,
          let target = currentFeedback else { return }
    view.layoutIfNeeded()
    // Leave the current feedback clear of the scroll view's bottom fade.
    let rect = target.convert(target.bounds, to: scroll).insetBy(dx: 0, dy: -32)
    scroll.scrollRectToVisible(rect, animated: false)
  }

  private func cancel() {
    guard !closed else { return }
    closed = true
    authenticating = false
    shield.isHidden = false
    setContentAccessibilityHidden(true)
    clearFields()
    observers.forEach(NotificationCenter.default.removeObserver); observers.removeAll()
    coordinator.cancelPassphrase(id: id) { [weak self] cleanup in
      guard let self else { return }
      self.cleanupResult = cleanup.map { _ in () }
      // The terminal coordinator callback supplies the user-visible result.
      if case .failure = cleanup { self.complete(.failure(.storage)) }
      self.flushCloseWaiters()
    }
  }

  private func complete(_ result: Result<Void, IOSVaultFailure>) {
    if terminalResult != nil { return }
    terminalResult = result
    closed = true
    authenticating = false
    shield.isHidden = false
    setContentAccessibilityHidden(true)
    clearFields()
    observers.forEach(NotificationCenter.default.removeObserver); observers.removeAll()
    let callback = completion
    completion = nil
    let finished = {
      if case .failure(.storage) = result { self.storageOwner.block() }
      callback?(result)
      self.flushCloseWaiters()
      self.storageOwner.close()
    }
    if presentingViewController == nil { finished() }
    else {
      returnCover = IOSNativeReturnMotion.install(over: self)
      dismiss(animated: false) {
        IOSNativeReturnMotion.revealFlutter(behind: self.returnCover)
        self.returnCover = nil
        finished()
      }
    }
  }

  private func flushCloseWaiters() {
    guard terminalResult != nil, let cleanupResult else { return }
    let waiters = closeWaiters
    closeWaiters.removeAll()
    waiters.forEach { $0(cleanupResult) }
  }

  private func clearFields() {
    first.text = nil
    confirmation.text = nil
    spaceWarningGroup.isHidden = true
    if isViewLoaded { updateSubmitAvailability() }
  }

  private func captureState() -> CaptureState {
    #if DEBUG
    if let testCapture { return testCapture() }
    #endif
    guard let scene = view.window?.windowScene, scene.activationState == .foregroundActive else { return .unknown }
    if #available(iOS 17.0, *) {
      switch traitCollection.sceneCaptureState {
      case .inactive: return .safe
      case .active: return .captured
      case .unspecified: return .unknown
      @unknown default: return .unknown
      }
    }
    return scene.screen.isCaptured ? .captured : .safe
  }

  private func captureChanged() {
    guard !closed, viewIfLoaded?.window != nil, !displayIsSafe() else { return }
    cancel()
  }

  private func displayIsSafe() -> Bool {
    captureState() == .safe && UIApplication.shared.applicationState == .active &&
      attachedWindow === view.window && attachedScene === view.window?.windowScene
  }

}

private final class IOSHiddenInputCard: UIStackView {
  static let focusAnimationKey = "hidden.input.focus"

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil { layer.removeAnimation(forKey: Self.focusAnimationKey) }
  }

  override var isHidden: Bool {
    didSet { if isHidden { layer.removeAnimation(forKey: Self.focusAnimationKey) } }
  }
}

// Public Back artwork follows native highlighted state; its 48-point control stays fixed.
private final class IOSHiddenBackButton: UIButton {
  private let surface = UIView()
  private var pressAnimator: UIViewPropertyAnimator?

  init() {
    super.init(frame: .zero)
    surface.isUserInteractionEnabled = false
    surface.backgroundColor = IOSRecoveryStyle.base
    surface.layer.cornerRadius = 20
    surface.layer.shadowColor = UIColor.black.cgColor
    surface.layer.shadowRadius = 2
    surface.layer.shadowOffset = CGSize(width: 0, height: 1)
    surface.translatesAutoresizingMaskIntoConstraints = false
    addSubview(surface)
    let icon = UIImageView(image: IOSVaultIcon.back.image)
    icon.tintColor = IOSRecoveryStyle.heading
    icon.contentMode = .scaleAspectFit
    icon.translatesAutoresizingMaskIntoConstraints = false
    surface.addSubview(icon)
    NSLayoutConstraint.activate([
      surface.centerXAnchor.constraint(equalTo: centerXAnchor),
      surface.centerYAnchor.constraint(equalTo: centerYAnchor),
      surface.widthAnchor.constraint(equalToConstant: 40),
      surface.heightAnchor.constraint(equalToConstant: 40),
      icon.centerXAnchor.constraint(equalTo: surface.centerXAnchor),
      icon.centerYAnchor.constraint(equalTo: surface.centerYAnchor),
      icon.widthAnchor.constraint(equalToConstant: 20),
      icon.heightAnchor.constraint(equalToConstant: 20),
    ])
    updateShadow()
  }

  override var isHighlighted: Bool {
    didSet {
      guard isHighlighted != oldValue else { return }
      let reduceMotion = UIAccessibility.isReduceMotionEnabled
      let currentTransform = surface.layer.presentation()?.affineTransform() ?? surface.transform
      let currentFill = surface.layer.presentation()?.backgroundColor.map { UIColor(cgColor: $0) } ?? surface.backgroundColor
      if pressAnimator?.state == .active { pressAnimator?.stopAnimation(true) }
      pressAnimator = nil
      surface.transform = currentTransform
      surface.backgroundColor = currentFill
      let highlighted = isHighlighted
      let update = { [weak self] in
        guard let self else { return }
        self.surface.transform = highlighted && !reduceMotion ? CGAffineTransform(scaleX: 0.92, y: 0.92) : .identity
        self.surface.backgroundColor = highlighted ? IOSRecoveryStyle.disabledFill : IOSRecoveryStyle.base
      }
      if reduceMotion { UIView.performWithoutAnimation(update); return }
      let timing = UICubicTimingParameters(controlPoint1: CGPoint(x: 0.23, y: 1),
        controlPoint2: CGPoint(x: 0.32, y: 1))
      let animator = UIViewPropertyAnimator(duration: Double(IOSVaultFoundation.pressMillis) / 1000,
        timingParameters: timing)
      animator.addAnimations(update)
      pressAnimator = animator
      animator.startAnimation()
    }
  }

  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    updateShadow()
  }
  private func updateShadow() { surface.layer.shadowOpacity = traitCollection.userInterfaceStyle == .dark ? 0 : 0.08 }
  required init?(coder: NSCoder) { nil }
}
