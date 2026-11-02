import UIKit

/// Public native final intent. No recovery words or protected read are needed.
final class IOSRetirementViewController: UIViewController {
  private let scroll = IOSNativeOverflowScrollView()
  private let column = UIStackView()
  private let dock = UIStackView()
  private let badge = UIView()
  private let acknowledgment = UIButton(type: .system)
  private let primary = UIButton(type: .system)
  private let keep = UIButton(type: .system)
  private lazy var status = IOSNativeTextLabel(size: 14, lineHeight: 21)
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
  private var returnCover: UIView?
  private var busyFocusScheduled = false
  private var closeWaiters: [(Result<Void, IOSVaultFailure>) -> Void] = []
  private let diagnostics: IOSRetirementDiagnosticTrace?
  private let entryAppearance = IOSNativeEntryAppearance()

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
    column.axis = .vertical; column.spacing = 20
    column.translatesAutoresizingMaskIntoConstraints = false
    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.alwaysBounceVertical = true
    dock.axis = .vertical; dock.spacing = 8; dock.translatesAutoresizingMaskIntoConstraints = false
    keep.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(keep); view.addSubview(scroll); view.addSubview(dock); scroll.addSubview(column)
    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      keep.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 6),
      keep.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
      keep.widthAnchor.constraint(equalToConstant: 44), keep.heightAnchor.constraint(equalToConstant: 44),
      scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 56),
      scroll.bottomAnchor.constraint(equalTo: dock.topAnchor, constant: -16),
      dock.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
      dock.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
      dock.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
      column.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
      column.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
      column.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20),
      column.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
      column.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32),
    ])
    let hero = UIStackView(); hero.axis = .vertical; hero.spacing = 16; hero.alignment = .center
    badge.backgroundColor = IOSRecoveryStyle.base; badge.layer.cornerRadius = 32; badge.layer.borderWidth = 1
    badge.widthAnchor.constraint(equalToConstant: 64).isActive = true
    badge.heightAnchor.constraint(equalToConstant: 64).isActive = true
    let trash = UIImageView(image: IOSVaultIcon.trash.image)
    trash.tintColor = IOSRecoveryStyle.plumForeground; trash.contentMode = .scaleAspectFit
    trash.translatesAutoresizingMaskIntoConstraints = false
    trash.isAccessibilityElement = false; badge.addSubview(trash)
    NSLayoutConstraint.activate([trash.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
      trash.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
      trash.widthAnchor.constraint(equalToConstant: 28), trash.heightAnchor.constraint(equalToConstant: 28)])
    let heading = IOSNativeTitleLabel.statusTitle()
    heading.text = IOSNativeCopy.retirementTitle; heading.textAlignment = .center
    heading.accessibilityIdentifier = IOSNativeAccessibilityID.retirementScreen
    let detail = makeText(IOSNativeCopy.retirementDetail); detail.textAlignment = .center
    detail.textColor = IOSRecoveryStyle.secondary
    hero.addArrangedSubview(badge); hero.addArrangedSubview(heading); hero.addArrangedSubview(detail)
    column.addArrangedSubview(hero)
    let notices = UIStackView(); notices.axis = .vertical; notices.spacing = 14
    notices.isLayoutMarginsRelativeArrangement = true
    notices.layoutMargins = UIEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
    notices.backgroundColor = IOSRecoveryStyle.base; notices.layer.cornerRadius = IOSRecoveryStyle.surfaceRadius
    notices.addArrangedSubview(IOSNativeNoticeRow(text: IOSNativeCopy.retirementExposureWarning,
      icon: .warning))
    let divider = UIView(); divider.backgroundColor = IOSRecoveryStyle.divider
    divider.heightAnchor.constraint(equalToConstant: 1).isActive = true; notices.addArrangedSubview(divider)
    notices.addArrangedSubview(IOSNativeNoticeRow(text: IOSNativeCopy.retirementCopiesDetail,
      icon: .info, emphasis: false))
    column.addArrangedSubview(notices)
    configureAcknowledgment()
    acknowledgment.accessibilityIdentifier = IOSNativeAccessibilityID.retirementAcknowledge
    acknowledgment.accessibilityValue = IOSNativeCopy.unchecked
    acknowledgment.addTarget(self, action: #selector(toggleAcknowledgment), for: .touchUpInside)
    configurePrimary()
    primary.accessibilityIdentifier = IOSNativeAccessibilityID.retirementConfirm
    primary.addTarget(self, action: #selector(confirmRemoval), for: .touchUpInside)
    primary.isEnabled = false; primary.alpha = 0.4
    IOSRecoveryStyle.configureCloseButton(keep)
    keep.accessibilityLabel = IOSNativeCopy.keepWallet
    keep.accessibilityIdentifier = IOSNativeAccessibilityID.retirementKeep
    keep.addTarget(self, action: #selector(keepWallet), for: .touchUpInside)
    status.numberOfLines = 0; status.font = IOSRecoveryStyle.font(14, "Regular")
    status.adjustsFontForContentSizeCategory = true; status.textColor = IOSRecoveryStyle.body
    status.textAlignment = .center; status.textColor = IOSRecoveryStyle.secondary; status.isHidden = true
    dock.addArrangedSubview(status)
    refreshBorderColors()
    entryAppearance.prepare([scroll, dock, keep], over: view)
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
    entryAppearance.reveal([scroll, dock, keep])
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
    primary.alpha = pending ? 0.85 : (primary.isEnabled ? 1 : 0.4)
    keep.isEnabled = !pending
    status.text = pending ? IOSNativeCopy.retirementUnlock : ""
    status.isHidden = !pending
    acknowledgment.alpha = pending ? 0.55 : 1
    refreshPrimaryConfiguration()
  }

  func setAuthenticationFailure(_ outcome: IOSQrAutoCloseCredentialResult) {
    precondition(Thread.isMainThread)
    guard !disabled, !finishing, !authenticating else { return }
    switch outcome {
    case .succeeded: return
    case .cancelled: status.text = IOSNativeCopy.retirementAuthenticationCancelled
    case .denied: status.text = IOSNativeCopy.retirementAuthenticationFailed
    case .locked: status.text = IOSNativeCopy.retirementAuthenticationLocked
    case .timedOut: status.text = IOSNativeCopy.retirementAuthenticationTimeout
    case .unavailable: status.text = IOSNativeCopy.retirementAuthenticationUnavailable
    }
    status.isHidden = false
  }

  func disable() {
    precondition(Thread.isMainThread)
    guard !disabled else { return }
    disabled = true
    acknowledgment.isEnabled = false; primary.isEnabled = false; primary.alpha = 0.85; keep.isEnabled = false
    acknowledgment.updateConfiguration()
    confirm = nil; cancel = nil
    status.text = IOSNativeCopy.finishingOnPhone; status.isHidden = false
    refreshPrimaryConfiguration()
    postBusyFocus()
  }
  func dismissVerified(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    closeWaiters.append(completion)
    finishing = true; disable()
    entryAppearance.conceal()
    [scroll, dock, keep].forEach { $0.accessibilityElementsHidden = true; $0.alpha = 0 }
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
      else {
        if self.returnCover == nil { self.returnCover = IOSNativeReturnMotion.install(over: self) }
        self.dismiss(animated: false) {
          IOSNativeReturnMotion.revealFlutter(behind: self.returnCover)
          self.returnCover = nil
          self.disappeared = true
          self.completeDismissal()
        }
      }
    }
  }

  @objc private func toggleAcknowledgment() {
    guard presentationIsCurrent else { diagnostics?.fail(.cancelPresentation); cancel?(); return }
    acknowledgment.isSelected.toggle()
    acknowledgment.updateConfiguration()
    acknowledgment.accessibilityValue = acknowledgment.isSelected ? IOSNativeCopy.checked : IOSNativeCopy.unchecked
    primary.isEnabled = acknowledgment.isSelected
    primary.alpha = primary.isEnabled ? 1 : 0.4
  }
  @objc private func confirmRemoval() {
    guard acknowledgment.isSelected, presentationIsCurrent else {
      diagnostics?.fail(.cancelPresentation); cancel?(); return
    }
    confirm?()
  }
  @objc private func keepWallet() { cancel?() }
  @discardableResult
  private func makeText(_ text: String, size: CGFloat = 15, weight: String = "Regular") -> UILabel {
    let label = IOSNativeTextLabel(size: size, weight: weight, lineHeight: size == 14 ? 21 : 22)
    label.text = text
    label.font = IOSRecoveryStyle.font(size, weight); label.adjustsFontForContentSizeCategory = true
    label.textColor = size == 28 ? IOSRecoveryStyle.heading : IOSRecoveryStyle.body
    if size == 28 { label.accessibilityTraits.insert(.header) }
    return label
  }
  private func refreshBorderColors() {
    guard isViewLoaded else { return }
    badge.layer.borderColor = IOSRecoveryStyle.divider.resolvedColor(with: traitCollection).cgColor
  }
  private func configureAcknowledgment() {
    var configuration = UIButton.Configuration.plain()
    configuration.title = IOSNativeCopy.retirementAcknowledgment
    configuration.imagePlacement = .leading
    configuration.imagePadding = 12
    configuration.cornerStyle = .fixed
    configuration.background.cornerRadius = IOSRecoveryStyle.surfaceRadius
    configuration.background.backgroundColor = IOSRecoveryStyle.base
    configuration.contentInsets = NSDirectionalEdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)
    acknowledgment.configuration = configuration
    acknowledgment.configurationUpdateHandler = { [weak self] _ in self?.refreshAcknowledgmentConfiguration() }
    acknowledgment.titleLabel?.adjustsFontForContentSizeCategory = true
    acknowledgment.titleLabel?.numberOfLines = 0
    acknowledgment.titleLabel?.textAlignment = .left
    acknowledgment.layer.cornerRadius = IOSRecoveryStyle.surfaceRadius
    acknowledgment.layer.borderWidth = 0
    acknowledgment.heightAnchor.constraint(greaterThanOrEqualToConstant: 56).isActive = true
    column.addArrangedSubview(acknowledgment)
    refreshAcknowledgmentConfiguration()
  }
  private func refreshAcknowledgmentConfiguration() {
    guard var configuration = acknowledgment.configuration else { return }
    let ink = acknowledgment.isEnabled ? IOSRecoveryStyle.heading : IOSRecoveryStyle.secondary
    let environment = traitCollection
    configuration.image = confirmationImage(selected: acknowledgment.isSelected)
    configuration.baseForegroundColor = ink
    configuration.imageColorTransformer = nil
    configuration.background.backgroundColor = IOSRecoveryStyle.base
    configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
      var result = attributes
      let font = IOSRecoveryStyle.font(15, "Regular", compatibleWith: environment)
      result.font = font
      let paragraph = NSMutableParagraphStyle()
      paragraph.minimumLineHeight = font.pointSize * 22 / 15
      paragraph.maximumLineHeight = paragraph.minimumLineHeight
      result.paragraphStyle = paragraph
      result.foregroundColor = ink
      return result
    }
    acknowledgment.configuration = configuration
    acknowledgment.backgroundColor = IOSRecoveryStyle.base
    acknowledgment.titleLabel?.invalidateIntrinsicContentSize()
    acknowledgment.invalidateIntrinsicContentSize()
    acknowledgment.setNeedsLayout()
    column.setNeedsLayout()
  }
  private func confirmationImage(selected: Bool) -> UIImage {
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: 22, height: 22))
    return renderer.image { _ in
      let rect = CGRect(x: 0, y: 0, width: 22, height: 22)
      (selected ? IOSRecoveryStyle.plumForeground : IOSRecoveryStyle.base).resolvedColor(with: traitCollection).setFill()
      UIBezierPath(roundedRect: rect, cornerRadius: 6).fill()
      if selected {
        IOSRecoveryStyle.role(0xFFFFFF, 0x1B1F1F).resolvedColor(with: traitCollection).setStroke()
        let check = UIBezierPath(); check.lineWidth = 2.3; check.lineCapStyle = .round; check.lineJoinStyle = .round
        check.move(to: CGPoint(x: 6, y: 11)); check.addLine(to: CGPoint(x: 9.5, y: 14.5)); check.addLine(to: CGPoint(x: 16, y: 7.5)); check.stroke()
      } else {
        IOSRecoveryStyle.heading.resolvedColor(with: traitCollection).setStroke()
        let edge = UIBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), cornerRadius: 5)
        edge.lineWidth = 2; edge.stroke()
      }
    }.withRenderingMode(.alwaysOriginal)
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
  private func configurePrimary() {
    primary.setTitle(IOSNativeCopy.removeWallet, for: .normal)
    primary.titleLabel?.adjustsFontForContentSizeCategory = true
    primary.titleLabel?.numberOfLines = 0
    primary.configurationUpdateHandler = { [weak self] _ in self?.refreshPrimaryConfiguration() }
    primary.heightAnchor.constraint(greaterThanOrEqualToConstant: 56).isActive = true
    dock.addArrangedSubview(primary)
    refreshPrimaryConfiguration()
  }
  private func refreshPrimaryConfiguration() {
    var configuration = UIButton.Configuration.filled()
    configuration.title = IOSNativeCopy.removeWallet
    configuration.cornerStyle = .capsule
    configuration.contentInsets = NSDirectionalEdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)
    configuration.baseBackgroundColor = IOSRecoveryStyle.plumFill
    configuration.background.backgroundColor = IOSRecoveryStyle.plumFill
    configuration.background.backgroundColorTransformer = UIConfigurationColorTransformer { _ in IOSRecoveryStyle.plumFill }
    let ink = IOSRecoveryStyle.role(0xF7F7F7, 0xF7F7F7)
    configuration.baseForegroundColor = ink
    configuration.showsActivityIndicator = authenticating || disabled
    let environment = traitCollection
    configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
      var result = attributes
      result.font = IOSRecoveryStyle.font(16, "Medium", compatibleWith: environment)
      result.foregroundColor = ink
      return result
    }
    primary.configuration = configuration
  }
}
