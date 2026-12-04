import UIKit

/// Native secret UI. No UITextInput, IME, clipboard, state restoration or
/// complete-phrase String is used. Screen capture prevention is not promised.
final class IOSPhraseViewController: UIViewController, IOSCredentialNativeParent {
  enum CaptureState { case safe, captured, unknown }
  let id: String
  private let idle: IOSIdlePreferenceController
  private let secretWakeOwner = "phrase:\(UUID().uuidString)"
  private let coordinator: IOSVaultCoordinator
  private let storageOwner: IOSVaultStorageGate.Owner
  private let pinWallet: (session: IOSWalletSelectionSession, name: String)?

  func pinWalletName(for session: IOSWalletSelectionSession) -> String? {
    guard let pinWallet, pinWallet.session == session else { return nil }
    return pinWallet.name
  }
  private var completion: ((Result<Void, IOSVaultFailure>) -> Void)?
  private var words: IOSPhraseWords?
  private var dictionary: [String] = []
  private var cleanupResult: Result<Void, IOSVaultFailure>?
  private var closeWaiters: [(Result<Void, IOSVaultFailure>) -> Void] = []
  private var closed = false
  private var credentialOverlaySuspended = false
  private var startScheduled = false
  private var started = false
  private var hasShownWords = false
  private(set) var cancelledByUser = false
  private let voiceOverNotice = IOSRecoveryVoiceOverNotice()
  private var disappearanceStarted = false
  private var disappeared = false
  private var dismissalScheduled = false
  private var returnCover: UIView?
  private var finishResult: Result<Void, IOSVaultFailure>?
  private let diagnostics = IOSPhraseDiagnosticTrace()
  var supportDiagnostic: [String: Any]? { diagnostics.wire }
  private var observers: [NSObjectProtocol] = []
  private weak var attachedWindow: UIWindow?
  private weak var attachedScene: UIWindowScene?
  private let shield = UIView()
  private let entryAppearance = IOSNativeEntryAppearance()
  private let scroll = IOSNativeOverflowScrollView()
  private let column = UIStackView()
  private let header = UIStackView()
  private let dock = UIStackView()
  private var dockBottom: NSLayoutConstraint?
  #if DEBUG
  private var testCapture: (() -> CaptureState)?
  var testScreenFocus: ((UIView) -> Void)?
  var testVoiceOverNotice: IOSRecoveryVoiceOverNotice { voiceOverNotice }
  func testCaptureChanged() { captureChanged() }
  func testScreenshotTaken() { screenshotTaken() }
  var testShieldVisible: Bool { !shield.isHidden }
  func setTestCapture(_ capture: @escaping () -> CaptureState) { testCapture = capture }
  #endif

  init(id: String, coordinator: IOSVaultCoordinator, storageOwner: IOSVaultStorageGate.Owner,
       pinWallet: (session: IOSWalletSelectionSession, name: String)? = nil,
       idle: IOSIdlePreferenceController = .shared, completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    self.id = id; self.coordinator = coordinator; self.completion = completion
    self.storageOwner = storageOwner
    self.pinWallet = pinWallet
    self.idle = idle
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .overFullScreen
    isModalInPresentation = true
    restorationIdentifier = nil
  }
  required init?(coder: NSCoder) { nil }
  deinit {
    observers.forEach(NotificationCenter.default.removeObserver)
    if completion != nil { storageOwner.abandon() }
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = IOSRecoveryStyle.ground
    view.accessibilityViewIsModal = true
    column.axis = .vertical
    column.spacing = 16
    column.translatesAutoresizingMaskIntoConstraints = false
    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.alwaysBounceVertical = false
    for stack in [header, dock] { stack.axis = .vertical; stack.translatesAutoresizingMaskIntoConstraints = false }
    view.addSubview(header); view.addSubview(scroll); view.addSubview(dock)
    scroll.addSubview(column)
    let dockBottom = dock.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
    self.dockBottom = dockBottom
    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      header.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 10),
      header.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -10),
      scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
      scroll.bottomAnchor.constraint(equalTo: dock.topAnchor, constant: -4),
      dock.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
      dock.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
      dockBottom,
      column.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 24),
      column.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -24),
      column.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
      column.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -40),
      column.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -48),
    ])
    shield.backgroundColor = IOSRecoveryStyle.ground
    shield.translatesAutoresizingMaskIntoConstraints = false
    shield.isUserInteractionEnabled = true
    shield.accessibilityElementsHidden = true
    view.addSubview(shield)
    NSLayoutConstraint.activate([
      shield.leadingAnchor.constraint(equalTo: view.leadingAnchor), shield.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      shield.topAnchor.constraint(equalTo: view.topAnchor), shield.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    setPrivateAccessibilityHidden(true)
    observers.append(NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
      object: nil, queue: .main) { [weak self] _ in self?.finish(.failure(.phraseInterrupted)) })
    observers.append(NotificationCenter.default.addObserver(forName: UIApplication.userDidTakeScreenshotNotification,
      object: nil, queue: .main) { [weak self] _ in self?.screenshotTaken() })
    for name in [UIApplication.didBecomeActiveNotification, UIScene.didActivateNotification] {
      observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
        guard let self else { return }
        if let scene = note.object as? UIWindowScene, scene !== self.attachedScene { return }
        self.didBecomeActive()
      })
    }
    if #available(iOS 17.0, *) {
      registerForTraitChanges([UITraitSceneCaptureState.self]) { (owner: IOSPhraseViewController, _: UITraitCollection) in
        owner.captureChanged()
      }
    }
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    guard !closed else {
      // UIKit may cancel an external disappearance without calling didDisappear.
      disappearanceStarted = false
      completeIfReady()
      return
    }
    guard !started else { resumeWhenSafe(); return }
    attachedWindow = view.window
    attachedScene = view.window?.windowScene
    if #unavailable(iOS 17.0), let screen = view.window?.windowScene?.screen {
      observers.append(NotificationCenter.default.addObserver(forName: UIScreen.capturedDidChangeNotification,
        object: screen, queue: .main) { [weak self] _ in self?.captureChanged() })
    }
    scheduleStart()
  }

  private func scheduleStart() {
    guard !closed, !started, !startScheduled else { return }
    startScheduled = true
    // viewDidAppear can still be inside UIKit's presentation transition. The
    // selected-wallet PIN must be presented from the stable phrase owner.
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.startScheduled = false
      self.startIfReady()
    }
  }

  private func startIfReady() {
    guard !closed, !started else { return }
    guard attachedWindow === view.window, attachedScene === view.window?.windowScene,
          storageOwner.isCurrent else {
      finish(.failure(.cancelled)); return
    }
    let capture = captureState()
    guard capture == .safe else {
      diagnostics.fail("capture-unsafe")
      finish(.failure(capture == .captured ? .screenCaptureActive : .unavailable)); return
    }
    guard UIApplication.shared.applicationState == .active,
          attachedScene?.activationState == .foregroundActive else {
      shield.isHidden = false
      setPrivateAccessibilityHidden(true)
      diagnostics.mark("phrase-waiting-display")
      return
    }
    do {
      try IOSRecoveryStyle.registerFonts()
      let entryContent = shield.subviews
      entryAppearance.prepare(entryContent, over: shield)
      entryAppearance.reveal(entryContent)
      dictionary = try IOSRecoveryDictionary.load()
      started = true
      coordinator.withStorageOwner(storageOwner) { coordinator.revealPhrase(id: id, conceal: { [weak self] failure in
        self?.finish(.failure(failure))
      }, diagnostics: diagnostics) { [weak self] result in
        guard let self, !self.closed else { if case .success(let words) = result { words.close() }; return }
        switch result {
        case .failure(let failure): self.finish(.failure(failure))
        case .success(let words):
          self.words = words
          self.resumeWhenSafe()
        }
      } }
      guard !closed else { return }
    } catch { finish(.failure(error as? IOSVaultFailure ?? .native)) }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    dockBottom?.constant = -max(16 - view.safeAreaInsets.bottom, 0)
    if started, !closed, attachedWindow !== view.window || attachedScene !== view.window?.windowScene {
      finish(.failure(.unavailable))
    }
  }
  override func viewWillDisappear(_ animated: Bool) {
    disappearanceStarted = true
    if !closed { finish(.failure(.cancelled)) }
    super.viewWillDisappear(animated)
  }
  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    disappeared = true
    completeIfReady()
  }
  func close(afterCleanup: ((Result<Void, IOSVaultFailure>) -> Void)? = nil) {
    precondition(Thread.isMainThread)
    if completion == nil, let cleanupResult { afterCleanup?(cleanupResult); return }
    if let afterCleanup { closeWaiters.append(afterCleanup) }
    finish(.failure(.cancelled))
  }
  func selectedPINCancelledByUser() {
    precondition(Thread.isMainThread)
    guard !closed else { return }
    cancelledByUser = true
  }
  func interrupt() { precondition(Thread.isMainThread); finish(.failure(.phraseInterrupted)) }
  func willResignActive() {
    precondition(Thread.isMainThread)
    guard !closed else { return }
    // Temporary inactivity is concealed by the shield. Actual background
    // retires the phrase owner through NativeBridge.resetSensitiveState().
    shield.isHidden = false
    setPrivateAccessibilityHidden(true)
  }
  func didBecomeActive() {
    precondition(Thread.isMainThread)
    guard !closed else { return }
    if !started { scheduleStart() }
    else { resumeWhenSafe() }
  }

  private func captureState() -> CaptureState {
    #if DEBUG
    if let testCapture { return testCapture() }
    #endif
    guard let scene = view.window?.windowScene else { return .unknown }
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
  func captureProtectionChanged() { captureChanged() }

  private var canDeferPresentation: Bool {
    guard started, !hasShownWords else { return false }
    return coordinator.phrasePresentationIsCurrent(id: id)
  }

  private func presentationFailureReason() -> String {
    guard attachedWindow === view.window, attachedScene === view.window?.windowScene else { return "view-detached" }
    switch captureState() {
    case .captured: return "capture-detected"
    case .unknown: return "capture-unknown"
    case .safe: break
    }
    if UIApplication.shared.applicationState != .active { return "app-inactive" }
    if attachedScene?.activationState != .foregroundActive { return "scene-inactive" }
    return "view-detached"
  }

  private func failPresentation(phase: String) {
    diagnostics.mark(phase)
    diagnostics.fail(presentationFailureReason())
    finish(.failure(captureState() == .captured ? .screenCaptureActive : .unavailable))
  }

  private func resumeWhenSafe() {
    guard started, !closed else { return }
    guard coordinator.phrasePresentationIsCurrent(id: id) else {
      finish(.failure(.cancelled)); return
    }
    guard attachedWindow === view.window, attachedScene === view.window?.windowScene else {
      failPresentation(phase: "phrase-presentation"); return
    }
    if captureState() == .captured { failPresentation(phase: "phrase-presentation"); return }
    if credentialOverlaySuspended {
      shield.isHidden = false
      setPrivateAccessibilityHidden(true)
      return
    }
    guard displayIsSafe() else {
      shield.isHidden = false
      setPrivateAccessibilityHidden(true)
      if canDeferPresentation {
        diagnostics.mark("phrase-waiting-display")
      } else { failPresentation(phase: "phrase-presentation") }
      return
    }
    if words != nil {
      if hasShownWords {
        setPrivateAccessibilityHidden(false)
        shield.isHidden = true
      } else {
        render()
      }
    }
  }

  var credentialSuccessorIsCurrent: Bool {
    !closed && started && coordinator.phrasePresentationIsCurrent(id: id) &&
      attachedWindow === viewIfLoaded?.window &&
      attachedScene === viewIfLoaded?.window?.windowScene
  }

  func suspendForCredential() throws {
    precondition(Thread.isMainThread)
    guard credentialSuccessorIsCurrent, !credentialOverlaySuspended else { throw IOSVaultFailure.inactive }
    credentialOverlaySuspended = true
    view.endEditing(true)
    shield.isHidden = false
    setPrivateAccessibilityHidden(true)
    entryAppearance.conceal()
  }

  func prepareCredentialSuccessor() -> Bool {
    precondition(Thread.isMainThread)
    guard credentialOverlaySuspended, credentialSuccessorIsCurrent else { return false }
    shield.isHidden = false
    setPrivateAccessibilityHidden(true)
    view.layoutIfNeeded()
    return shield.superview === view && shield.frame.contains(view.bounds) && !view.bounds.isEmpty
  }

  func resumeAfterCredential() {
    precondition(Thread.isMainThread)
    guard credentialOverlaySuspended else { return }
    credentialOverlaySuspended = false
    resumeWhenSafe()
  }

  private func screenshotTaken() {
    guard !closed, hasShownWords, shield.isHidden else { return }
    finish(.failure(.recoveryScreenshotExposure))
  }

  private func captureChanged() {
    // Before attachment/start, the initial shield is still authoritative.
    // viewDidAppear performs the first complete scene/capture admission check.
    guard started, !closed, viewIfLoaded?.window != nil else { return }
    if captureState() == .captured {
      diagnostics.mark("phrase-presentation"); diagnostics.fail("capture-detected")
      finish(.failure(.screenCaptureActive)); return
    }
    if UIApplication.shared.applicationState != .active || attachedScene?.activationState != .foregroundActive {
      shield.isHidden = false
      setPrivateAccessibilityHidden(true)
      if !canDeferPresentation { finish(.failure(.phraseInterrupted)) }
      return
    }
    resumeWhenSafe()
  }
  private func displayIsSafe() -> Bool {
    captureState() == .safe && UIApplication.shared.applicationState == .active &&
      attachedScene?.activationState == .foregroundActive &&
      attachedWindow === view.window && attachedScene === view.window?.windowScene
  }

  private func render() {
    shield.isHidden = false
    setPrivateAccessibilityHidden(true)
    entryAppearance.conceal()
    guard !closed, !credentialOverlaySuspended else { return }
    guard coordinator.phrasePresentationIsCurrent(id: id) else {
      finish(.failure(.cancelled)); return
    }
    guard displayIsSafe() else { failPresentation(phase: "phrase-render"); return }
    guard let words, words.wordIndex(at: 0) != nil else { finish(.failure(.cancelled)); return }
    clearColumn()
    let header = IOSPhraseTitleBar { [weak self] in
      self?.finish(.success(()))
    }
    header.control.accessibilityIdentifier = IOSNativeAccessibilityID.phraseClose
    self.header.addArrangedSubview(header)
    let heading = header.titleLabel
    heading.accessibilityIdentifier = IOSNativeAccessibilityID.phraseScreen
    if let name = pinWallet?.name {
      let eyebrow = IOSNativeTextLabel(role: IOSVaultFoundation.TypeRole(
        size: 16, lineHeight: 21, weight: .semibold, tracking: -0.31, tabular: true))
      eyebrow.text = name
      eyebrow.textAlignment = .center
      eyebrow.textColor = IOSRecoveryStyle.secondary
      column.addArrangedSubview(eyebrow)
      column.setCustomSpacing(34, after: eyebrow)
    }
    column.addArrangedSubview(IOSSeedPhraseCard(title: nil, cells: (0..<24).map {
      IOSPhraseWordView(words, dictionary, $0)
    }, readOnlyPhrase: true))
    column.addArrangedSubview(IOSNativeDashedNotice(text: IOSNativeCopy.phraseWarning,
      identifier: nil))
    let done = button(IOSNativeCopy.doneViewing, filled: true) { [weak self] in
      self?.finish(.success(()))
    }
    dock.addArrangedSubview(done)
    done.accessibilityIdentifier = IOSNativeAccessibilityID.phraseDone
    guard displayIsSafe() else { failPresentation(phase: "phrase-render"); return }
    guard words.wordIndex(at: 23) != nil else { finish(.failure(.cancelled)); return }
    guard !closed, coordinator.phrasePresentationIsCurrent(id: id) else {
      finish(.failure(.cancelled)); return
    }
    idle.beginSecret(owner: secretWakeOwner)
    voiceOverNotice.announceIfNeeded()
    setPrivateAccessibilityHidden(false)
    shield.isHidden = true
    hasShownWords = true
    postScreenFocus(heading)
  }

  private func finish(_ result: Result<Void, IOSVaultFailure>) {
    guard !closed else { return }
    if case .failure(let failure) = result {
      diagnostics.mark("phrase-presentation")
      diagnostics.fail(failure.diagnosticReason)
    }
    closed = true
    shield.isHidden = false
    setPrivateAccessibilityHidden(true)
    clearColumn()
    idle.endSecret(owner: secretWakeOwner)
    observers.forEach(NotificationCenter.default.removeObserver); observers.removeAll()
    words?.close(); words = nil
    coordinator.closePhrase(id: id) { cleanup in
      self.cleanupResult = cleanup.map { _ in () }
      switch cleanup { case .success: self.finishResult = result; case .failure: self.finishResult = .failure(.storage) }
      self.completeIfReady()
    }
  }

  private func completeIfReady() {
    guard let result = finishResult, completion != nil else { return }
    if disappearanceStarted && !disappeared { return }
    if disappeared || presentingViewController == nil {
      if case .failure(.storage) = result { storageOwner.block() }
      let callback = completion; completion = nil
      let callbacks = closeWaiters; closeWaiters.removeAll()
      storageOwner.close()
      callback?(result)
      callbacks.forEach { $0(cleanupResult ?? .failure(.storage)) }
      return
    }
    guard !dismissalScheduled else { return }
    dismissalScheduled = true
    // A failure in viewDidAppear must not reenter UIKit's presentation transition.
    DispatchQueue.main.async {
      self.dismissalScheduled = false
      if self.isBeingPresented, let transition = self.transitionCoordinator {
        self.dismissalScheduled = true
        transition.animate(alongsideTransition: nil) { _ in
          self.dismissalScheduled = false
          self.completeIfReady()
        }
      } else if self.disappearanceStarted { self.completeIfReady() }
      else {
        if self.returnCover == nil { self.returnCover = IOSNativeReturnMotion.install(over: self) }
        self.dismiss(animated: false) {
          IOSNativeReturnMotion.revealFlutter(behind: self.returnCover)
          self.returnCover = nil
          self.disappeared = true
          self.completeIfReady()
        }
      }
    }
  }
  private func setPrivateAccessibilityHidden(_ hidden: Bool) {
    for stack in [column, header, dock] { stack.accessibilityElementsHidden = hidden }
  }
  private func clearColumn() {
    for stack in [column, header, dock] {
      stack.arrangedSubviews.forEach { stack.removeArrangedSubview($0); $0.removeFromSuperview() }
    }
  }
  private func postScreenFocus(_ target: UIView) {
    DispatchQueue.main.async { [weak self, weak target] in
      guard let self, let target, !self.closed, self.words != nil,
            self.coordinator.phrasePresentationIsCurrent(id: self.id),
            self.viewIfLoaded?.window != nil,
            target.isDescendant(of: self.view), self.displayIsSafe()
      else { return }
      #if DEBUG
      if let testScreenFocus = self.testScreenFocus { testScreenFocus(target); return }
      #endif
      UIAccessibility.post(notification: .screenChanged, argument: target)
    }
  }
  private func button(_ title: String, filled: Bool, action: @escaping () -> Void) -> UIButton {
    let button = IOSRecoveryButton(title: title, filled: filled)
    button.useTypography(IOSVaultFoundation.headline)
    button.heightAnchor.constraint(greaterThanOrEqualToConstant: filled ? 54 : 48).isActive = true
    button.addAction(UIAction { [weak self] _ in if self?.closed == false { action() } }, for: .touchUpInside)
    return button
  }
}

private final class IOSPhraseTitleBar: UIView {
  let titleLabel = IOSNativeTextLabel(role: IOSVaultFoundation.headline)
  let control = IOSPhraseCloseButton()

  init(action: @escaping () -> Void) {
    super.init(frame: .zero)
    titleLabel.text = IOSNativeCopy.phraseTitle
    titleLabel.textColor = IOSRecoveryStyle.heading
    titleLabel.textAlignment = .center
    titleLabel.numberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping
    titleLabel.accessibilityTraits.insert(.header)
    titleLabel.accessibilityLabel = IOSNativeCopy.phraseTitle
    control.accessibilityLabel = IOSNativeCopy.hideRecoveryWords
    control.addAction(UIAction { [weak self] _ in
      guard self?.superview != nil else { return }
      action()
    }, for: .touchUpInside)
    for child in [titleLabel, control] { child.translatesAutoresizingMaskIntoConstraints = false; addSubview(child) }
    NSLayoutConstraint.activate([
      heightAnchor.constraint(greaterThanOrEqualToConstant: 52),
      heightAnchor.constraint(greaterThanOrEqualTo: titleLabel.heightAnchor, constant: 16),
      titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
      titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 48),
      titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -48),
      control.leadingAnchor.constraint(equalTo: leadingAnchor),
      control.centerYAnchor.constraint(equalTo: centerYAnchor),
      control.widthAnchor.constraint(equalToConstant: 48),
      control.heightAnchor.constraint(equalToConstant: 48),
    ])
  }
  required init?(coder: NSCoder) { nil }
}

/// The visual responds to UIKit's normal button state; the 48-point control
/// and its existing click/cancellation behavior never scale or intercept touches.
private final class IOSPhraseCloseButton: UIButton {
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
    let icon = UIImageView(image: IOSVaultIcon.close.image)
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
private final class IOSPhraseWordView: IOSSecretWordCell {
  init(_ words: IOSPhraseWords, _ dictionary: [String], _ position: Int) {
    super.init(position: position, label: IOSNativeCopy.recoveryWord(position + 1),
      inPhraseCard: true, readOnlyPhrase: true, readWord: {
      guard let index = words.wordIndex(at: position) else { return nil }; return dictionary[index]
    })
    accessibilityIdentifier = IOSNativeAccessibilityID.phraseWord(position + 1)
  }
  required init?(coder: NSCoder) { nil }
}
