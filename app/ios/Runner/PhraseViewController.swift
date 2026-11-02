import UIKit

/// Native secret UI. No UITextInput, IME, clipboard, state restoration or
/// complete-phrase String is used. Screen capture prevention is not promised.
final class IOSPhraseViewController: UIViewController {
  enum CaptureState { case safe, captured, unknown }
  let id: String
  private let idle: IOSIdlePreferenceController
  private let secretWakeOwner = "phrase:\(UUID().uuidString)"
  private let coordinator: IOSVaultCoordinator
  private let storageOwner: IOSVaultStorageGate.Owner
  private var completion: ((Result<Void, IOSVaultFailure>) -> Void)?
  private var words: IOSPhraseWords?
  private var dictionary: [String] = []
  private var cleanupResult: Result<Void, IOSVaultFailure>?
  private var closeWaiters: [(Result<Void, IOSVaultFailure>) -> Void] = []
  private var closed = false
  private var started = false
  private var protectedHandoffObserved = false
  private var hasShownWords = false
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
       idle: IOSIdlePreferenceController = .shared, completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    self.id = id; self.coordinator = coordinator; self.completion = completion
    self.storageOwner = storageOwner
    self.idle = idle
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .fullScreen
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
    column.spacing = 20
    column.translatesAutoresizingMaskIntoConstraints = false
    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.alwaysBounceVertical = false
    for stack in [header, dock] { stack.axis = .vertical; stack.translatesAutoresizingMaskIntoConstraints = false }
    view.addSubview(header); view.addSubview(scroll); view.addSubview(dock)
    scroll.addSubview(column)
    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      header.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
      header.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
      scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 4),
      scroll.bottomAnchor.constraint(equalTo: dock.topAnchor, constant: -16),
      dock.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
      dock.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
      dock.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
      column.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
      column.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
      column.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
      column.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -32),
      column.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32),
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
        self.resumeWhenSafe()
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
    guard !started else { return }
    attachedWindow = view.window
    attachedScene = view.window?.windowScene
    if #unavailable(iOS 17.0), let screen = view.window?.windowScene?.screen {
      observers.append(NotificationCenter.default.addObserver(forName: UIScreen.capturedDidChangeNotification,
        object: screen, queue: .main) { [weak self] _ in self?.captureChanged() })
    }
    guard captureState() == .safe else {
      diagnostics.fail("capture-unsafe")
      finish(.failure(captureState() == .captured ? .screenCaptureActive : .unavailable)); return
    }
    guard UIApplication.shared.applicationState == .active,
          attachedScene?.activationState == .foregroundActive else { finish(.failure(.inactive)); return }
    do {
      try IOSRecoveryStyle.registerFonts()
      configureUnlockStatus()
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
  func interrupt() { precondition(Thread.isMainThread); finish(.failure(.phraseInterrupted)) }
  func willResignActive(protectedReadHandoff: Bool) {
    precondition(Thread.isMainThread)
    guard !closed else { return }
    // A native protected read may hand off to the OS prompt before any words
    // exist. Visible words never survive inactivity, even with a stale handoff.
    shield.isHidden = false
    setPrivateAccessibilityHidden(true)
    if words != nil || hasShownWords {
      finish(.failure(.phraseInterrupted))
    } else if !protectedReadHandoff {
      diagnostics.mark("phrase-auth-handoff")
      diagnostics.fail("handoff-missing")
      finish(.failure(.phraseInterrupted))
    } else if coordinator.phrasePresentationState(id: id).current {
      protectedHandoffObserved = true
    } else { finish(.failure(.phraseInterrupted)) }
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
    let state = coordinator.phrasePresentationState(id: id)
    return state.current && (state.protectedRead || protectedHandoffObserved || words != nil)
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
    guard coordinator.phrasePresentationState(id: id).current else {
      finish(.failure(.cancelled)); return
    }
    guard attachedWindow === view.window, attachedScene === view.window?.windowScene else {
      failPresentation(phase: "phrase-presentation"); return
    }
    if captureState() == .captured { failPresentation(phase: "phrase-presentation"); return }
    guard displayIsSafe() else {
      shield.isHidden = false
      setPrivateAccessibilityHidden(true)
      if canDeferPresentation {
        diagnostics.mark("phrase-waiting-display")
      } else { failPresentation(phase: "phrase-presentation") }
      return
    }
    if words != nil, !hasShownWords { render() }
  }

  private func screenshotTaken() {
    guard !closed, hasShownWords, !shield.isHidden else { return }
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
    guard !closed else { return }
    guard coordinator.phrasePresentationState(id: id).current else {
      finish(.failure(.cancelled)); return
    }
    guard displayIsSafe() else { failPresentation(phase: "phrase-render"); return }
    guard let words, words.wordIndex(at: 0) != nil else { finish(.failure(.cancelled)); return }
    clearColumn()
    let header = IOSSecretWordHeader(title: IOSNativeCopy.phraseTitle, closeLabel: IOSNativeCopy.hideRecoveryWords) { [weak self] in
      self?.finish(.success(()))
    }
    header.closeButton.accessibilityIdentifier = IOSNativeAccessibilityID.phraseClose
    self.header.addArrangedSubview(header)
    let heading = header.titleLabel
    heading.accessibilityIdentifier = IOSNativeAccessibilityID.phraseScreen
    column.addArrangedSubview(IOSNativeNoticeRow(text: IOSNativeCopy.phraseWarning,
      icon: .warning))
    column.addArrangedSubview(IOSSecretWordGrid((0..<24).map { IOSPhraseWordView(words, dictionary, $0) }))
    let done = button(IOSNativeCopy.doneViewing, filled: true) { self.finish(.success(())) }
    dock.addArrangedSubview(done)
    done.accessibilityIdentifier = IOSNativeAccessibilityID.phraseDone
    guard displayIsSafe() else { failPresentation(phase: "phrase-render"); return }
    guard words.wordIndex(at: 23) != nil else { finish(.failure(.cancelled)); return }
    guard !closed, coordinator.phrasePresentationState(id: id).current else {
      finish(.failure(.cancelled)); return
    }
    idle.beginSecret(owner: secretWakeOwner)
    voiceOverNotice.announceIfNeeded()
    setPrivateAccessibilityHidden(false)
    shield.isHidden = true
    hasShownWords = true
    protectedHandoffObserved = false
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
      callback?(result)
      callbacks.forEach { $0(cleanupResult ?? .failure(.storage)) }
      storageOwner.close()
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
  private func configureUnlockStatus() {
    let status = IOSNativeStatusContent(title: IOSNativeCopy.phraseUnlockTitle,
      body: IOSNativeCopy.phraseUnlockBody)
    status.translatesAutoresizingMaskIntoConstraints = false
    shield.addSubview(status)
    NSLayoutConstraint.activate([
      status.leadingAnchor.constraint(equalTo: shield.leadingAnchor),
      status.trailingAnchor.constraint(equalTo: shield.trailingAnchor),
      status.topAnchor.constraint(equalTo: shield.topAnchor),
      status.bottomAnchor.constraint(equalTo: shield.bottomAnchor),
    ])
  }
  private func postScreenFocus(_ target: UIView) {
    DispatchQueue.main.async { [weak self, weak target] in
      guard let self, let target, !self.closed, self.words != nil,
            self.coordinator.phrasePresentationState(id: self.id).current,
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
    button.heightAnchor.constraint(greaterThanOrEqualToConstant: filled ? 56 : 48).isActive = true
    button.addAction(UIAction { [weak self] _ in if self?.closed == false { action() } }, for: .touchUpInside)
    return button
  }
}
private final class IOSPhraseWordView: IOSSecretWordCell {
  init(_ words: IOSPhraseWords, _ dictionary: [String], _ position: Int) {
    super.init(position: position, label: IOSNativeCopy.recoveryWord(position + 1), readWord: {
      guard let index = words.wordIndex(at: position) else { return nil }; return dictionary[index]
    })
    accessibilityIdentifier = IOSNativeAccessibilityID.phraseWord(position + 1)
  }
  required init?(coder: NSCoder) { nil }
}
