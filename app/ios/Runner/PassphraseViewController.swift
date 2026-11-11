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
final class IOSPassphraseViewController: UIViewController, UITextFieldDelegate {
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
  private var retryOnly = false
  private var returnCover: UIView?
  private var observers: [NSObjectProtocol] = []
  private weak var attachedWindow: UIWindow?
  private weak var attachedScene: UIWindowScene?
  private let shield = UIView()
  private let entryAppearance = IOSNativeEntryAppearance()
  private let scroll = IOSNativeOverflowScrollView()
  private let column = UIStackView()
  private let dock = UIStackView()
  private let first = IOSPrivateTextField()
  private let confirmation = IOSPrivateTextField()
  private lazy var firstLabel = inputLabel(IOSNativeCopy.passphrase)
  private lazy var confirmationLabel = inputLabel(IOSNativeCopy.confirmPassphrase)
  private lazy var firstGroup = inputGroup(label: firstLabel, field: first)
  private lazy var confirmationGroup = inputGroup(label: confirmationLabel, field: confirmation)
  private lazy var errorLabel = IOSNativeTextLabel(size: 14, weight: "Medium", lineHeight: 20)
  private let errorGroup = UIStackView()
  private let spaceWarningGroup = UIStackView()
  private lazy var spaceWarningLabel = IOSNativeTextLabel(size: 14, weight: "Medium", lineHeight: 20)
  private lazy var submitButton = IOSRecoveryButton(title: IOSNativeCopy.openWallet, filled: true)
  private let cancelButton = UIButton(type: .system)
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
  var testError: String? { errorLabel.text }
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
    column.spacing = 16
    column.translatesAutoresizingMaskIntoConstraints = false
    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.alwaysBounceVertical = true
    dock.axis = .vertical
    dock.spacing = column.spacing
    dock.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scroll)
    view.addSubview(dock)
    view.addSubview(cancelButton)
    cancelButton.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(column)
    let restingBottom = dock.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16)
    restingBottom.priority = .defaultHigh
    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 56),
      cancelButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 6),
      cancelButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
      cancelButton.widthAnchor.constraint(equalToConstant: 44),
      cancelButton.heightAnchor.constraint(equalToConstant: 44),
      scroll.bottomAnchor.constraint(equalTo: dock.topAnchor, constant: -16),
      dock.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
      dock.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
      dock.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor, constant: -16),
      restingBottom,
      column.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
      column.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
      column.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20),
      column.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -16),
      column.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32),
    ])
    let heading = IOSNativeTitleLabel(size: 28)
    heading.text = IOSNativeCopy.passphraseTitle
    heading.accessibilityIdentifier = IOSNativeAccessibilityID.passphraseScreen
    heading.accessibilityTraits.insert(.header)
    column.addArrangedSubview(heading)
    column.addArrangedSubview(label(IOSNativeCopy.passphraseExplanation))
    configure(first, label: IOSNativeCopy.passphrase, placeholder: IOSNativeCopy.enterPassphrase)
    configure(confirmation, label: IOSNativeCopy.confirmPassphrase, placeholder: IOSNativeCopy.enterPassphraseAgain)
    first.accessibilityIdentifier = IOSNativeAccessibilityID.passphraseInput
    confirmation.accessibilityIdentifier = IOSNativeAccessibilityID.passphraseConfirmation
    column.addArrangedSubview(firstGroup)
    column.addArrangedSubview(confirmationGroup)
    errorLabel.numberOfLines = 0
    errorLabel.textColor = IOSRecoveryStyle.role(0x963E49, 0xED9FA7)
    errorLabel.font = IOSRecoveryStyle.font(14, "Medium")
    errorLabel.adjustsFontForContentSizeCategory = true
    errorLabel.isHidden = true
    errorGroup.isHidden = true
    errorGroup.axis = .horizontal; errorGroup.spacing = 8; errorGroup.alignment = .top
    let errorIcon = UIImageView(image: IOSVaultIcon.warning.image)
    errorIcon.tintColor = IOSRecoveryStyle.error; errorIcon.contentMode = .scaleAspectFit
    errorIcon.isAccessibilityElement = false
    errorIcon.widthAnchor.constraint(equalToConstant: 18).isActive = true
    errorIcon.heightAnchor.constraint(equalToConstant: 20).isActive = true
    errorGroup.addArrangedSubview(errorIcon); errorGroup.addArrangedSubview(errorLabel)
    errorGroup.isHidden = true; column.addArrangedSubview(errorGroup)
    spaceWarningGroup.axis = .horizontal; spaceWarningGroup.spacing = 10; spaceWarningGroup.alignment = .top
    spaceWarningGroup.isLayoutMarginsRelativeArrangement = true
    spaceWarningGroup.layoutMargins = UIEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
    let spaceIcon = UIImageView(image: IOSVaultIcon.warning.image)
    spaceIcon.tintColor = IOSRecoveryStyle.warning; spaceIcon.contentMode = .scaleAspectFit
    spaceIcon.isAccessibilityElement = false
    spaceIcon.widthAnchor.constraint(equalToConstant: 18).isActive = true
    spaceIcon.heightAnchor.constraint(equalToConstant: 18).isActive = true
    spaceWarningLabel.text = IOSNativeCopy.passphraseSpaceWarning
    spaceWarningLabel.numberOfLines = 0; spaceWarningLabel.adjustsFontForContentSizeCategory = true
    spaceWarningLabel.font = IOSRecoveryStyle.font(14, "Medium"); spaceWarningLabel.textColor = IOSRecoveryStyle.heading
    spaceWarningGroup.addArrangedSubview(spaceIcon); spaceWarningGroup.addArrangedSubview(spaceWarningLabel)
    spaceWarningGroup.isHidden = true; column.addArrangedSubview(spaceWarningGroup)
    submitButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 56).isActive = true
    IOSRecoveryStyle.configureCloseButton(cancelButton)
    cancelButton.accessibilityLabel = IOSNativeCopy.cancel
    submitButton.accessibilityIdentifier = IOSNativeAccessibilityID.passphraseOpen
    cancelButton.accessibilityIdentifier = IOSNativeAccessibilityID.passphraseCancel
    submitButton.addAction(UIAction { [weak self] _ in
      guard let self else { return }
      self.retryOnly ? self.retryAuthentication() : self.submit()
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
    if started, !closed, attachedWindow !== view.window || attachedScene !== view.window?.windowScene { cancel() }
  }

  override func viewWillDisappear(_ animated: Bool) {
    if !closed { cancel() }
    super.viewWillDisappear(animated)
  }

  func willResignActive(protectedReadHandoff: Bool) {
    precondition(Thread.isMainThread)
    shield.isHidden = false
    setContentAccessibilityHidden(true)
    if !authenticating || !protectedReadHandoff { cancel() }
  }

  func close(afterCleanup: ((Result<Void, IOSVaultFailure>) -> Void)? = nil) {
    if let afterCleanup { closeWaiters.append(afterCleanup) }
    cancel()
  }

  private func configure(_ field: UITextField, label: String, placeholder: String) {
    field.delegate = self
    field.isSecureTextEntry = true
    field.textContentType = nil
    field.autocorrectionType = .no
    field.spellCheckingType = .no
    field.smartQuotesType = .no
    field.smartDashesType = .no
    field.smartInsertDeleteType = .no
    field.autocapitalizationType = .none
    field.clearButtonMode = .never
    field.isAccessibilityElement = true
    field.accessibilityLabel = label
    field.accessibilityValue = nil
    field.restorationIdentifier = nil
    field.borderStyle = .none
    field.backgroundColor = IOSRecoveryStyle.base
    field.layer.cornerRadius = IOSRecoveryStyle.inputRadius
    field.layer.borderWidth = 1
    field.layer.borderColor = IOSRecoveryStyle.divider.resolvedColor(with: traitCollection).cgColor
    field.clipsToBounds = true
    field.attributedPlaceholder = NSAttributedString(
      string: placeholder,
      attributes: [.foregroundColor: IOSRecoveryStyle.secondary]
    )
    field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 1))
    field.leftViewMode = .always
    field.rightView = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 1))
    field.rightViewMode = .always
    field.font = IOSRecoveryStyle.font(18, "Regular")
    field.adjustsFontForContentSizeCategory = true
    field.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
    field.addTarget(self, action: #selector(inputChanged), for: .editingChanged)
  }

  @objc private func inputChanged() {
    guard !retryOnly else { return }
    updateSpaceWarning()
    updateSubmitAvailability()
  }

  private func updateSpaceWarning() {
    let show = !firstGroup.isHidden && (first.text.map(IOSPassphraseSpaceWarning.matches) ?? false)
    let announce = show && spaceWarningGroup.isHidden
    spaceWarningGroup.isHidden = !show
    if announce {
      let message = IOSNativeCopy.passphraseSpaceWarning
      #if DEBUG
      testSpaceWarningAnnouncement?(message)
      #endif
      UIAccessibility.post(notification: .announcement, argument: message)
    }
  }

  private var hasInitialInput: Bool {
    guard let firstValue = first.text, let confirmationValue = confirmation.text else { return false }
    return !firstValue.isEmpty && !confirmationValue.isEmpty
  }

  private func updateSubmitAvailability() {
    submitButton.isEnabled = !closed && !authenticating
  }

  private func inputLabel(_ text: String) -> UILabel {
    let value = label(text, size: 14, weight: "Medium")
    // The secure field retains the spoken label. Keep this visible label out
    // of the accessibility tree so VoiceOver does not announce it twice.
    value.isAccessibilityElement = false
    value.accessibilityElementsHidden = true
    return value
  }

  private func inputGroup(label: UILabel, field: UITextField) -> UIStackView {
    let group = UIStackView(arrangedSubviews: [label, field])
    group.axis = .vertical
    group.spacing = 8
    return group
  }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    if textField === first { confirmation.becomeFirstResponder() }
    else { submit() }
    return false
  }

  private func submit() {
    guard !closed, !authenticating, !retryOnly else { return }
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

  private func retryAuthentication() {
    guard !closed, !authenticating else { return }
    beginAuthentication()
    coordinator.retryPassphraseAuthentication(id: id) { [weak self] result in self?.attemptFinished(result) }
  }

  private func beginAuthentication() {
    authenticating = true
    updateSubmitAvailability()
    errorLabel.isHidden = true
    errorGroup.isHidden = true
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
      showInputError(IOSNativeCopy.passphrasesDoNotMatch)
    case .failure(.invalidInput):
      showInputError(IOSNativeCopy.passphraseInvalid)
    case .failure(.resourceLimit):
      showInputError(IOSNativeCopy.passphraseTooLongRetry)
    case .failure(.cancelled), .failure(.authenticationCancelled):
      showAuthenticationOutcome(IOSNativeCopy.passphraseUnlockCancelled, retryAllowed: true)
    case .failure(.denied), .failure(.authenticationFailed), .failure(.authenticationTimeout):
      showAuthenticationOutcome(IOSNativeCopy.passphraseUnlockDeniedRetry, retryAllowed: true)
    case .failure(.unavailable), .failure(.authenticationUnavailable), .failure(.authenticationLocked):
      showAuthenticationOutcome(IOSNativeCopy.passphraseUnlockUnavailable, retryAllowed: false)
    case .failure(let failure):
      complete(.failure(failure))
    }
  }

  private func showInputError(_ message: String) {
    retryOnly = false
    setInputFieldsHidden(false)
    submitButton.isHidden = false
    setCancelTitle(IOSNativeCopy.cancel)
    setSubmitTitle(IOSNativeCopy.openWallet)
    updateSubmitAvailability()
    revealInput(restoreKeyboard: true)
    showError(message)
  }

  private func showAuthenticationOutcome(_ message: String, retryAllowed: Bool) {
    retryOnly = true
    setInputFieldsHidden(true)
    submitButton.isHidden = !retryAllowed
    setSubmitTitle(IOSNativeCopy.tryPasscodeAgain)
    setCancelTitle(retryAllowed ? IOSNativeCopy.cancel : IOSNativeCopy.close)
    submitButton.isEnabled = retryAllowed
    revealInput(focus: retryAllowed ? submitButton : cancelButton)
    showError(message)
  }

  private func setInputFieldsHidden(_ hidden: Bool) {
    let fields: [UIView] = [firstLabel, first, confirmationLabel, confirmation]
    fields.forEach { $0.isHidden = hidden }
    firstGroup.isHidden = hidden
    confirmationGroup.isHidden = hidden
    if hidden { spaceWarningGroup.isHidden = true }
  }

  func textFieldDidBeginEditing(_ textField: UITextField) { updateInputBorders() }
  func textFieldDidEndEditing(_ textField: UITextField) { updateInputBorders() }
  private func updateInputBorders() {
    for field in [first, confirmation] {
      field.layer.borderWidth = field.isFirstResponder ? 2 : 1
      field.layer.borderColor = (field.isFirstResponder ? IOSRecoveryStyle.heading : IOSRecoveryStyle.divider)
        .resolvedColor(with: traitCollection).cgColor
    }
  }
  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    updateInputBorders()
  }
  private func setCancelTitle(_ title: String) {
    cancelButton.accessibilityLabel = title
  }

  private func setSubmitTitle(_ title: String) {
    guard var configuration = submitButton.configuration else { return }
    configuration.title = title
    submitButton.configuration = configuration
  }

  private func setContentAccessibilityHidden(_ hidden: Bool) {
    if hidden { entryAppearance.conceal() }
    column.accessibilityElementsHidden = hidden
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
              !self.authenticating, !self.retryOnly,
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

  private func showError(_ message: String) {
    errorLabel.text = message
    errorLabel.isHidden = false
    errorGroup.isHidden = false
    UIAccessibility.post(notification: .announcement, argument: message)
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

  private func label(_ text: String, size: CGFloat = 15, weight: String = "Regular") -> UILabel {
    let value = IOSNativeTextLabel(size: size, weight: weight, lineHeight: size == 14 ? 21 : 22)
    value.text = text
    value.font = IOSRecoveryStyle.font(size, weight)
    value.adjustsFontForContentSizeCategory = true
    value.textColor = size == 28 ? IOSRecoveryStyle.heading : IOSRecoveryStyle.body
    return value
  }
}
