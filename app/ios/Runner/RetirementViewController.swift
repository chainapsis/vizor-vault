import UIKit

/// Public native final intent. No recovery words or protected read are needed.
final class IOSRetirementViewController: UIViewController {
  private static let destructiveBorder = IOSRecoveryStyle.role(0x963E49, 0xED9FA7)
  private let scroll = UIScrollView()
  private let column = UIStackView()
  private let acknowledgment = UIButton(type: .system)
  private let primary = UIButton(type: .system)
  private let keep = UIButton(type: .system)
  private let status = UILabel()
  private var confirm: (() -> Void)?
  private var cancel: (() -> Void)?
  private var observers: [NSObjectProtocol] = []
  private weak var attachedWindow: UIWindow?
  private weak var attachedScene: UIWindowScene?
  private var disabled = false
  private var authenticating = false
  private var finishing = false
  private var disappearanceStarted = false
  private var disappeared = false
  private var dismissalScheduled = false
  private var busyFocusScheduled = false
  private var closeWaiters: [(Result<Void, IOSVaultFailure>) -> Void] = []
  private let diagnostics: IOSRetirementDiagnosticTrace?

  #if DEBUG
  var testBusyFocus: ((UIView) -> Void)?
  #endif

  init(diagnostics: IOSRetirementDiagnosticTrace? = nil) {
    self.diagnostics = diagnostics
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .fullScreen
    isModalInPresentation = true
    restorationIdentifier = nil
  }
  required init?(coder: NSCoder) { nil }
  deinit { observers.forEach(NotificationCenter.default.removeObserver) }

  func present(from presenter: UIViewController, confirm: @escaping () -> Void,
               cancel: @escaping () -> Void) throws {
    precondition(Thread.isMainThread)
    guard presenter.presentedViewController == nil, presenter.viewIfLoaded?.window != nil,
          !presenter.isBeingPresented, !presenter.isBeingDismissed,
          UIApplication.shared.applicationState == .active else {
      throw IOSVaultFailure.inactive
    }
    try IOSRecoveryStyle.registerFonts()
    self.confirm = confirm; self.cancel = cancel
    presenter.present(self, animated: false) {
      if self.presentingViewController !== presenter || self.view.window == nil {
        self.diagnostics?.fail(.cancelAttachment); self.cancel?()
      }
    }
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = IOSRecoveryStyle.ground
    view.accessibilityViewIsModal = true
    column.axis = .vertical; column.spacing = 16
    column.translatesAutoresizingMaskIntoConstraints = false
    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.alwaysBounceVertical = true
    view.addSubview(scroll); scroll.addSubview(column)
    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
      column.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 24),
      column.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -24),
      column.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 24),
      column.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -32),
      column.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -48),
    ])
    let heading = addText(IOSNativeCopy.retirementTitle, size: 28, weight: "SemiBold")
    heading.accessibilityIdentifier = IOSNativeAccessibilityID.retirementScreen
    addText(IOSNativeCopy.retirementDetail)
    addText(IOSNativeCopy.retirementExposureWarning)
    addText(IOSNativeCopy.retirementCopiesDetail, size: 14)
    configureAcknowledgment()
    acknowledgment.accessibilityIdentifier = IOSNativeAccessibilityID.retirementAcknowledge
    acknowledgment.accessibilityValue = IOSNativeCopy.unchecked
    acknowledgment.addTarget(self, action: #selector(toggleAcknowledgment), for: .touchUpInside)
    configure(primary, title: IOSNativeCopy.removeWallet, filled: false)
    primary.accessibilityIdentifier = IOSNativeAccessibilityID.retirementConfirm
    // Destructive meaning remains readable without color; Keep wallet is filled.
    primary.addTarget(self, action: #selector(confirmRemoval), for: .touchUpInside)
    primary.isEnabled = false; primary.alpha = 0.5
    configure(keep, title: IOSNativeCopy.keepWallet, filled: true)
    keep.accessibilityIdentifier = IOSNativeAccessibilityID.retirementKeep
    keep.addTarget(self, action: #selector(keepWallet), for: .touchUpInside)
    status.numberOfLines = 0; status.font = IOSRecoveryStyle.font(14, "Regular")
    status.adjustsFontForContentSizeCategory = true; status.textColor = IOSRecoveryStyle.body
    column.addArrangedSubview(status)
    refreshBorderColors()
    for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification,
                 UIApplication.userDidTakeScreenshotNotification] {
      observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        guard let self else { return }
        if name == UIApplication.willResignActiveNotification && self.authenticating { return }
        let reason: IOSRetirementDiagnosticPhase = name == UIApplication.willResignActiveNotification
          ? .cancelInactive : (name == UIApplication.didEnterBackgroundNotification ? .cancelBackground : .cancelCapture)
        self.diagnostics?.fail(reason)
        self.cancel?()
      })
    }
    if #available(iOS 17.0, *) {
      registerForTraitChanges([UITraitSceneCaptureState.self]) { (owner: IOSRetirementViewController, _: UITraitCollection) in
        if owner.authenticating && owner.traitCollection.sceneCaptureState != .active { return }
        if !owner.presentationIsCurrent { owner.diagnostics?.fail(.cancelCapture); owner.cancel?() }
      }
    }
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    disappearanceStarted = false; disappeared = false
    if finishing { completeDismissal(); return }
    if attachedWindow == nil && attachedScene == nil {
      attachedWindow = view.window; attachedScene = view.window?.windowScene
    }
    if #unavailable(iOS 17.0), let screen = attachedScene?.screen {
      observers.append(NotificationCenter.default.addObserver(forName: UIScreen.capturedDidChangeNotification,
        object: screen, queue: .main) { [weak self] _ in
          guard let self else { return }
          if self.authenticating && !screen.isCaptured { return }
          if !self.presentationIsCurrent { self.diagnostics?.fail(.cancelCapture); self.cancel?() }
        })
    }
    // The credential sheet may uncover this controller before UIKit reports
    // the application active. Keep the original attachment; resume rechecks it.
    let waitingForCredential = authenticating && attachmentIsCurrent && !captureIsActive
    if !presentationIsCurrent && !waitingForCredential {
      diagnostics?.fail(.cancelAttachment); cancel?()
    }
  }
  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    primary.layer.cornerRadius = primary.bounds.height / 2
    keep.layer.cornerRadius = keep.bounds.height / 2
    if attachedWindow != nil, !finishing,
       attachedWindow !== view.window || attachedScene !== view.window?.windowScene {
      diagnostics?.fail(.cancelWindow); cancel?()
    }
  }
  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    let appearanceChanged = previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle
    let contentSizeChanged = previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory
    if appearanceChanged {
      refreshBorderColors()
    }
    if appearanceChanged || contentSizeChanged {
      refreshAcknowledgmentConfiguration()
      acknowledgment.invalidateIntrinsicContentSize()
    }
  }
  override func viewWillDisappear(_ animated: Bool) {
    disappearanceStarted = true
    if !finishing { diagnostics?.fail(.cancelDisappearance); cancel?() }
    super.viewWillDisappear(animated)
  }
  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    disappeared = true; completeDismissal()
  }

  var presentationIsCurrent: Bool {
    precondition(Thread.isMainThread)
    guard attachmentIsCurrent, UIApplication.shared.applicationState == .active,
          let scene = attachedScene, scene.activationState == .foregroundActive else { return false }
    if #available(iOS 17.0, *) { return traitCollection.sceneCaptureState == .inactive }
    return !scene.screen.isCaptured
  }

  private var attachmentIsCurrent: Bool {
    guard !disabled, !finishing,
          let window = viewIfLoaded?.window, attachedWindow === window,
          let scene = window.windowScene, attachedScene === scene else { return false }
    return true
  }

  private var captureIsActive: Bool {
    if #available(iOS 17.0, *) { return traitCollection.sceneCaptureState == .active }
    return attachedScene?.screen.isCaptured == true
  }

  func setAuthenticating(_ pending: Bool) {
    precondition(Thread.isMainThread)
    guard !disabled, !finishing else { return }
    authenticating = pending
    acknowledgment.isEnabled = !pending
    primary.isEnabled = !pending && acknowledgment.isSelected
    primary.alpha = primary.isEnabled ? 1 : 0.5
    keep.isEnabled = !pending
    status.text = pending ? IOSNativeCopy.retirementUnlock : ""
  }

  func disable() {
    precondition(Thread.isMainThread)
    guard !disabled else { return }
    disabled = true
    acknowledgment.isEnabled = false; primary.isEnabled = false; primary.alpha = 0.5; keep.isEnabled = false
    acknowledgment.updateConfiguration()
    confirm = nil; cancel = nil
    status.text = IOSNativeCopy.finishingOnPhone
    postBusyFocus()
  }
  func dismissVerified(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    closeWaiters.append(completion)
    finishing = true; disable()
    observers.forEach(NotificationCenter.default.removeObserver); observers.removeAll()
    completeDismissal()
  }
  private func completeDismissal() {
    guard finishing, !closeWaiters.isEmpty else { return }
    if disappearanceStarted && !disappeared { return }
    if disappeared || presentingViewController == nil {
      let result: Result<Void, IOSVaultFailure> = viewIfLoaded?.window == nil ? .success(()) : .failure(.storage)
      let callbacks = closeWaiters; closeWaiters.removeAll()
      callbacks.forEach { $0(result) }
      return
    }
    guard !dismissalScheduled else { return }
    dismissalScheduled = true
    DispatchQueue.main.async {
      self.dismissalScheduled = false
      if self.isBeingPresented, let transition = self.transitionCoordinator {
        self.dismissalScheduled = true
        transition.animate(alongsideTransition: nil) { _ in self.dismissalScheduled = false; self.completeDismissal() }
      } else if self.disappearanceStarted { self.completeDismissal() }
      else { self.dismiss(animated: false) { self.disappeared = true; self.completeDismissal() } }
    }
  }

  @objc private func toggleAcknowledgment() {
    guard presentationIsCurrent else { diagnostics?.fail(.cancelPresentation); cancel?(); return }
    acknowledgment.isSelected.toggle()
    acknowledgment.updateConfiguration()
    acknowledgment.accessibilityValue = acknowledgment.isSelected ? IOSNativeCopy.checked : IOSNativeCopy.unchecked
    primary.isEnabled = acknowledgment.isSelected
    primary.alpha = primary.isEnabled ? 1 : 0.5
  }
  @objc private func confirmRemoval() {
    guard acknowledgment.isSelected, presentationIsCurrent else {
      diagnostics?.fail(.cancelPresentation); cancel?(); return
    }
    confirm?()
  }
  @objc private func keepWallet() { cancel?() }
  @discardableResult
  private func addText(_ text: String, size: CGFloat = 16, weight: String = "Regular") -> UILabel {
    let label = UILabel(); label.text = text; label.numberOfLines = 0
    label.font = IOSRecoveryStyle.font(size, weight); label.adjustsFontForContentSizeCategory = true
    label.textColor = size == 28 ? IOSRecoveryStyle.heading : IOSRecoveryStyle.body
    if size == 28 { label.accessibilityTraits.insert(.header) }
    column.addArrangedSubview(label)
    return label
  }
  private func refreshBorderColors() {
    guard isViewLoaded else { return }
    acknowledgment.layer.borderColor = IOSRecoveryStyle.secondary.resolvedColor(with: traitCollection).cgColor
    primary.layer.borderColor = Self.destructiveBorder.resolvedColor(with: traitCollection).cgColor
  }
  private func configureAcknowledgment() {
    var configuration = UIButton.Configuration.plain()
    configuration.title = IOSNativeCopy.retirementAcknowledgment
    configuration.imagePlacement = .leading
    configuration.imagePadding = 12
    configuration.cornerStyle = .fixed
    configuration.background.cornerRadius = IOSRecoveryStyle.surfaceRadius
    configuration.background.backgroundColor = .clear
    configuration.contentInsets = NSDirectionalEdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)
    acknowledgment.configuration = configuration
    acknowledgment.configurationUpdateHandler = { [weak self] _ in self?.refreshAcknowledgmentConfiguration() }
    acknowledgment.titleLabel?.adjustsFontForContentSizeCategory = true
    acknowledgment.titleLabel?.numberOfLines = 0
    acknowledgment.titleLabel?.textAlignment = .center
    acknowledgment.layer.cornerRadius = IOSRecoveryStyle.surfaceRadius
    acknowledgment.layer.borderWidth = 1
    acknowledgment.heightAnchor.constraint(greaterThanOrEqualToConstant: 56).isActive = true
    column.addArrangedSubview(acknowledgment)
    refreshAcknowledgmentConfiguration()
  }
  private func refreshAcknowledgmentConfiguration() {
    guard var configuration = acknowledgment.configuration else { return }
    let ink = acknowledgment.isEnabled ? IOSRecoveryStyle.heading : IOSRecoveryStyle.secondary
    let symbol = acknowledgment.isSelected ? "checkmark.square.fill" : "square"
    let environment = traitCollection
    configuration.image = UIImage(systemName: symbol,
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .medium))
    configuration.baseForegroundColor = ink
    configuration.imageColorTransformer = UIConfigurationColorTransformer { _ in ink }
    configuration.background.backgroundColor = .clear
    configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
      var result = attributes
      result.font = IOSRecoveryStyle.font(16, "Medium", compatibleWith: environment)
      result.foregroundColor = ink
      return result
    }
    acknowledgment.configuration = configuration
    acknowledgment.backgroundColor = .clear
    acknowledgment.titleLabel?.invalidateIntrinsicContentSize()
    acknowledgment.invalidateIntrinsicContentSize()
    acknowledgment.setNeedsLayout()
    column.setNeedsLayout()
  }
  private func postBusyFocus() {
    guard !busyFocusScheduled else { return }
    busyFocusScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self, self.disabled, !self.finishing, !self.disappearanceStarted, !self.disappeared,
            self.viewIfLoaded?.window != nil, self.status.isDescendant(of: self.view),
            self.status.text == IOSNativeCopy.finishingOnPhone
      else { return }
      #if DEBUG
      if let testBusyFocus = self.testBusyFocus { testBusyFocus(self.status); return }
      #endif
      UIAccessibility.post(notification: .layoutChanged, argument: self.status)
    }
  }
  private func configure(_ button: UIButton, title: String, filled: Bool) {
    button.setTitle(title, for: .normal)
    button.titleLabel?.font = IOSRecoveryStyle.font(16, "Medium")
    button.titleLabel?.adjustsFontForContentSizeCategory = true; button.titleLabel?.numberOfLines = 0
    button.titleLabel?.textAlignment = .center
    button.backgroundColor = filled ? IOSRecoveryStyle.buttonFill : .clear
    button.setTitleColor(filled ? IOSRecoveryStyle.buttonInk : IOSRecoveryStyle.heading, for: .normal)
    button.tintColor = IOSRecoveryStyle.heading
    button.layer.borderWidth = filled ? 0 : 1
    button.layer.borderColor = IOSRecoveryStyle.secondary.resolvedColor(with: traitCollection).cgColor
    button.contentEdgeInsets = UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
    button.heightAnchor.constraint(greaterThanOrEqualToConstant: 56).isActive = true
    column.addArrangedSubview(button)
  }
}
