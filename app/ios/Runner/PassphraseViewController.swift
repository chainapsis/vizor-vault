import UIKit

/// Native-only passphrase input. Flutter receives only the operation id and a
/// terminal status; text never leaves this controller through a channel.
final class IOSPassphraseViewController: UIViewController, UITextFieldDelegate {
  enum CaptureState { case safe, captured, unknown }
  let id: String
  private let coordinator: IOSVaultCoordinator
  private let storageOwner: IOSVaultStorageGate.Owner
  private let deadline: TimeInterval
  private var completion: ((Result<Void, IOSVaultFailure>) -> Void)?
  private var closeWaiters: [(Result<Void, IOSVaultFailure>) -> Void] = []
  private var cleanupResult: Result<Void, IOSVaultFailure>?
  private var terminalResult: Result<Void, IOSVaultFailure>?
  private var started = false
  private var closed = false
  private var authenticating = false
  private var retryOnly = false
  private var observers: [NSObjectProtocol] = []
  private var expiry: Timer?
  private weak var attachedWindow: UIWindow?
  private weak var attachedScene: UIWindowScene?
  private let shield = UIView()
  private let scroll = UIScrollView()
  private let column = UIStackView()
  private let first = IOSPrivateTextField()
  private let confirmation = IOSPrivateTextField()
  private lazy var firstLabel = inputLabel("Passphrase")
  private lazy var confirmationLabel = inputLabel("Confirm passphrase")
  private lazy var firstGroup = inputGroup(label: firstLabel, field: first)
  private lazy var confirmationGroup = inputGroup(label: confirmationLabel, field: confirmation)
  private let errorLabel = UILabel()
  private lazy var submitButton = IOSRecoveryButton(title: "Open wallet", filled: true)
  private lazy var cancelButton = IOSRecoveryButton(title: "Cancel", filled: false)
  #if DEBUG
  private var testCapture: (() -> CaptureState)?
  var testMarkedText: (() -> Bool)?
  var testFocus: ((UIView) -> Void)?
  func setTestCapture(_ value: @escaping () -> CaptureState) { testCapture = value }
  func testSubmit() { submit() }
  func testFillPublicFixture() {
    first.text = " public café passphrase "
    confirmation.text = " public café passphrase "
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
    deadline = IOSMonotonicClock.now() + 120
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .fullScreen
    isModalInPresentation = true
    restorationIdentifier = nil
  }
  required init?(coder: NSCoder) { nil }

  deinit {
    observers.forEach(NotificationCenter.default.removeObserver)
    expiry?.invalidate()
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
    view.addSubview(scroll)
    scroll.addSubview(column)
    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
      column.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 24),
      column.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -24),
      column.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 24),
      column.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
      column.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -48),
    ])
    let heading = label("Open a passphrase wallet", size: 28, weight: "SemiBold")
    heading.accessibilityTraits.insert(.header)
    column.addArrangedSubview(heading)
    column.addArrangedSubview(label("A different passphrase opens a different valid wallet.\n\nTo recover it, you need both your recovery words and this exact passphrase, which is not saved."))
    configure(first, label: "Passphrase", placeholder: "Enter passphrase")
    configure(confirmation, label: "Confirm passphrase", placeholder: "Enter it again")
    column.addArrangedSubview(firstGroup)
    column.addArrangedSubview(confirmationGroup)
    errorLabel.numberOfLines = 0
    errorLabel.textColor = IOSRecoveryStyle.role(0x963E49, 0xED9FA7)
    errorLabel.font = IOSRecoveryStyle.font(14, "Medium")
    errorLabel.adjustsFontForContentSizeCategory = true
    errorLabel.isHidden = true
    column.addArrangedSubview(errorLabel)
    submitButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 56).isActive = true
    cancelButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
    submitButton.addAction(UIAction { [weak self] _ in
      guard let self else { return }
      self.retryOnly ? self.retryAuthentication() : self.submit()
    }, for: .touchUpInside)
    cancelButton.addAction(UIAction { [weak self] _ in self?.cancel() }, for: .touchUpInside)
    column.addArrangedSubview(submitButton)
    column.addArrangedSubview(cancelButton)
    shield.backgroundColor = .black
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
    column.accessibilityElementsHidden = true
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
      coordinator.beginPassphrase(id: id, deadline: deadline) { [weak self] result in
        self?.complete(result)
      }
    }
    if let failure { complete(.failure(failure)); return }
    let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
      guard let self else { return }
      if IOSMonotonicClock.now() >= self.deadline { self.cancel() }
    }
    expiry = timer
    RunLoop.main.add(timer, forMode: .common)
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
    column.accessibilityElementsHidden = true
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
    field.layer.cornerRadius = 12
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
    guard !closed, !authenticating, IOSMonotonicClock.now() < deadline else { return }
    let hasMarkedText: Bool
    #if DEBUG
    hasMarkedText = testMarkedText?() ?? (first.markedTextRange != nil || confirmation.markedTextRange != nil)
    #else
    hasMarkedText = first.markedTextRange != nil || confirmation.markedTextRange != nil
    #endif
    guard !hasMarkedText else {
      showError("Finish entering both passphrases before continuing.")
      return
    }
    autoreleasepool {
      guard let firstValue = first.text, let confirmationValue = confirmation.text else {
        clearFields(); showInputError("The passphrase could not be read."); return
      }
      guard CFStringGetLength(firstValue as CFString) <= IOSPassphraseUTF8.maximumUTF16Units,
            CFStringGetLength(confirmationValue as CFString) <= IOSPassphraseUTF8.maximumUTF16Units else {
        clearFields()
        showInputError("This passphrase is too long. Enter a shorter passphrase.")
        return
      }
      guard let firstBytes = IOSPassphraseUTF8(firstValue),
            let confirmationBytes = IOSPassphraseUTF8(confirmationValue) else {
        clearFields(); showInputError("The passphrase could not be read."); return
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
    guard !closed, !authenticating, IOSMonotonicClock.now() < deadline else { return }
    beginAuthentication()
    coordinator.retryPassphraseAuthentication(id: id) { [weak self] result in self?.attemptFinished(result) }
  }

  private func beginAuthentication() {
    authenticating = true
    errorLabel.isHidden = true
    first.resignFirstResponder(); confirmation.resignFirstResponder()
    shield.isHidden = false
    column.accessibilityElementsHidden = true
  }

  private func attemptFinished(_ result: Result<Void, IOSVaultFailure>) {
    guard !closed else { return }
    authenticating = false
    switch result {
    case .success:
      break // The terminal begin callback owns successful publication.
    case .failure(.passphraseMismatch):
      showInputError("The passphrases do not match.")
    case .failure(.invalidInput):
      showInputError("Enter a valid passphrase.")
    case .failure(.resourceLimit):
      showInputError("This passphrase is too long. Enter a shorter passphrase.")
    case .failure(.cancelled):
      showAuthenticationOutcome("Unlock was cancelled. Try again to open this wallet.", retryAllowed: true)
    case .failure(.denied):
      showAuthenticationOutcome("Your phone did not unlock this wallet. Try your passcode again.", retryAllowed: true)
    case .failure(.unavailable):
      showAuthenticationOutcome("Passcode access is unavailable. Close this screen and try again.", retryAllowed: false)
    case .failure(let failure):
      complete(.failure(failure))
    }
  }

  private func showInputError(_ message: String) {
    retryOnly = false
    setInputFieldsHidden(false)
    submitButton.isHidden = false
    setCancelTitle("Cancel")
    setSubmitTitle("Open wallet")
    revealInput()
    showError(message)
  }

  private func showAuthenticationOutcome(_ message: String, retryAllowed: Bool) {
    retryOnly = true
    setInputFieldsHidden(true)
    submitButton.isHidden = !retryAllowed
    setSubmitTitle("Try passcode again")
    setCancelTitle(retryAllowed ? "Cancel" : "Close")
    revealInput(focus: retryAllowed ? submitButton : cancelButton)
    showError(message)
  }

  private func setInputFieldsHidden(_ hidden: Bool) {
    let fields: [UIView] = [firstLabel, first, confirmationLabel, confirmation]
    fields.forEach { $0.isHidden = hidden }
    firstGroup.isHidden = hidden
    confirmationGroup.isHidden = hidden
  }

  private func setCancelTitle(_ title: String) {
    guard var configuration = cancelButton.configuration else { return }
    configuration.title = title
    cancelButton.configuration = configuration
  }

  private func setSubmitTitle(_ title: String) {
    guard var configuration = submitButton.configuration else { return }
    configuration.title = title
    submitButton.configuration = configuration
  }

  private func revealInput(focus: UIView? = nil) {
    guard !closed, displayIsSafe() else { cancel(); return }
    column.accessibilityElementsHidden = false
    shield.isHidden = true
    DispatchQueue.main.async { [weak self] in
      guard let self, !self.closed, self.displayIsSafe() else { return }
      #if DEBUG
      if let testFocus { testFocus(focus ?? first); return }
      #endif
      UIAccessibility.post(notification: .screenChanged, argument: focus ?? first)
    }
  }

  private func showError(_ message: String) {
    errorLabel.text = message
    errorLabel.isHidden = false
    UIAccessibility.post(notification: .announcement, argument: message)
  }

  private func cancel() {
    guard !closed else { return }
    closed = true
    authenticating = false
    shield.isHidden = false
    column.accessibilityElementsHidden = true
    clearFields()
    expiry?.invalidate(); expiry = nil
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
    column.accessibilityElementsHidden = true
    clearFields()
    expiry?.invalidate(); expiry = nil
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
    else { dismiss(animated: false, completion: finished) }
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

  private func label(_ text: String, size: CGFloat = 16, weight: String = "Regular") -> UILabel {
    let value = UILabel()
    value.text = text
    value.numberOfLines = 0
    value.font = IOSRecoveryStyle.font(size, weight)
    value.adjustsFontForContentSizeCategory = true
    value.textColor = size == 28 ? IOSRecoveryStyle.heading : IOSRecoveryStyle.body
    return value
  }
}
