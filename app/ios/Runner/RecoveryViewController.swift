import CoreText
import UIKit

enum IOSVaultIcon: String, CaseIterable {
  case back, check, close, eye, lock, shield, warning
  case priorityHigh = "priority_high"
  case chevronRight = "chevron_right"

  var image: UIImage {
    guard let image = UIImage(named: "VaultIcon_\(rawValue)") else {
      preconditionFailure("Missing Vault icon asset: \(rawValue)")
    }
    return image.withRenderingMode(.alwaysTemplate)
  }
}

enum IOSNativeAccessibilityID {
  static let passphraseScreen = "vault.native.passphrase.screen"
  static let passphraseInput = "vault.native.passphrase.input"
  static let passphraseConfirmation = "vault.native.passphrase.confirmation"
  static let passphraseOpen = "vault.native.passphrase.open"
  static let passphraseCancel = "vault.native.passphrase.cancel"
  static let recoveryScreen = "vault.native.recovery.screen"
  static let recoveryWordInput = "vault.native.recovery.word_input"
  static let recoveryConfirm = "vault.native.recovery.confirm"
  static let recoveryConfirmationMismatch = "vault.native.recovery.confirmation_mismatch"
  static let recoveryConfirmationExhausted = "vault.native.recovery.confirmation_exhausted"
  static let recoveryCreateNewWallet = "vault.native.recovery.create_new_wallet"
  static let recoverySave = "vault.native.recovery.save"
  static let recoveryBackupWritten = "vault.native.recovery.backup_written"
  static let recoveryCancel = "vault.native.recovery.cancel"
  static let recoveryShowWords = "vault.native.recovery.show_words"
  static let phraseScreen = "vault.native.phrase.screen"
  static let phraseDone = "vault.native.phrase.done"
  static let phraseClose = "vault.native.phrase.close"

  static func recoveryWord(_ position: Int) -> String {
    "vault.native.recovery.word.\(position)"
  }

  static func phraseWord(_ position: Int) -> String {
    "vault.native.phrase.word.\(position)"
  }
}

/// The bridge reads this gate from both the main and Rust dispatch queues.
final class IOSRecoveryAdmission {
  private let lock = NSLock()
  private var busy = false
  private var fault = false
  var unavailable: Bool { lock.lock(); defer { lock.unlock() }; return busy || fault }
  var hasFault: Bool { lock.lock(); defer { lock.unlock() }; return fault }
  func reserve() -> IOSVaultFailure? {
    lock.lock(); defer { lock.unlock() }
    if fault { return .storage }
    if busy { return .busy }
    busy = true
    return nil
  }
  func latchFault() { lock.lock(); fault = true; lock.unlock() }
  func finish(_ result: Result<Void, IOSVaultFailure>) {
    lock.lock(); defer { lock.unlock() }
    if case .failure(.storage) = result { fault = true }
    busy = false
  }
}

/// Native secret UI. Word input stays in this controller and is never sent to
/// Flutter. State restoration, correction, smart punctuation and third-party
/// keyboards are disabled. Screen capture prevention is not promised.
final class IOSRecoveryViewController: UIViewController {
  enum CaptureState { case safe, captured, unknown }
  private let mode: IOSRecoverySession.Mode
  private let idle: IOSIdlePreferenceController
  private let secretWakeOwner = "recovery:\(UUID().uuidString)"
  private let native: IOSRecoveryNative
  private let committer: IOSRecoveryCommitter
  private let cleanupFailure: () -> Void
  private var completion: ((Result<Void, IOSVaultFailure>) -> Void)?
  private var session: IOSRecoverySession?
  private var submission: IOSRecoverySubmission?
  private var showingPasscodeDraftWords = false
  private var closed = false
  private var setupWordsRevealed = false
  private var started = false
  private var setupReadyForRecovery = false
  private var disappearanceStarted = false
  private var disappeared = false
  private var dismissalScheduled = false
  private var returnCover: UIView?
  private var initialSetupCover: IOSSetupFrameCover?
  private weak var publicSetupPresenter: UIViewController?
  private var publicSetupTransition: ((IOSSetupBackupPhase, Bool) -> Void)?
  private var publicSaveAccepted: (() -> Void)?
  private var publicBackupSuspended = false
  private var publicBackupResume: IOSSetupBackupAction?
  private var setupChoiceSuspended = false
  private var setupChoiceHandoff = false
  private var finishResult: Result<Void, IOSVaultFailure>?
  private var observers: [NSObjectProtocol] = []
  private weak var attachedWindow: UIWindow?
  private weak var attachedScene: UIWindowScene?
  private let shield = UIView()
  private let scroll = IOSNativeOverflowScrollView()
  private let column = UIStackView()
  private var inputTitle: UILabel?
  private weak var wordInputCard: UIStackView?
  private weak var wordInputRing: UIView?
  private var departingWord: UIView?
  private var departingPosition: Int?
  private var stackPosition = 0.0
  private var stackVelocity = 0.0
  private var restoreMotion: DispatchSourceTimer?
  private weak var wordStack: UIView?
  private weak var previousWord: UIButton?
  private weak var viewEntered: UIButton?
  private var enteredWords: UIView?
  private var enteredAccessibility: [(UIView, Bool)] = []
  private var enteredPanelHeight: NSLayoutConstraint?
  private var enteredDragHeight: CGFloat = 0
  private var presentationGeneration = 0
  private var quizFeedback: DispatchWorkItem?
  private var quizBusy = false
  private var quizSwap: UIViewPropertyAnimator?
  private var prefixInput: UITextField?
  private var inputError: IOSRecoveryInputErrorView?
  private var updatingPrefixInput = false
  private var matches: UIStackView?
  private weak var restoreProgress: IOSNativeSetupProgress?
  private weak var suggestionRow: UIScrollView?
  private var entryHeader: UIStackView?
  private var scrollTop: NSLayoutConstraint!
  private var columnBottom: NSLayoutConstraint!
  private var columnTop: NSLayoutConstraint!
  private var columnLeading: NSLayoutConstraint!
  private var columnTrailing: NSLayoutConstraint!
  private var columnWidth: NSLayoutConstraint!
  private var backupColumnWidth: [NSLayoutConstraint] = []
  private var backupStatusPresentation = false
  private var scrollBottom: NSLayoutConstraint!
  private var restoreError: String?
  private var commitBusy = false
  private var commitResultLayout = false
  private var usesNativeResultLayout: Bool {
    if commitBusy { return commitResultLayout }
    guard let session else { return false }
    switch session.phase {
    case .backupConfirmed: return !quizBusy
    case .committing: return true
    case .entering: return restoreError != nil
    default: return false
    }
  }
  private var primary: UIButton?
  private var primaryBottom: NSLayoutConstraint?
  private var primaryLeading: NSLayoutConstraint?
  private var closeControl: UIButton?
  private var centeredStatus: IOSNativeStatusContent?
  private var keyboardTopInView: CGFloat?
  private let entryAppearance = IOSNativeEntryAppearance()
  private let voiceOverNotice = IOSRecoveryVoiceOverNotice()

  #if DEBUG
  private var testCapture: (() -> CaptureState)?
  var testForeground: (() -> Bool)?
  var testScreenFocus: ((UIView) -> Void)?
  var testVoiceOverNotice: IOSRecoveryVoiceOverNotice { voiceOverNotice }
  convenience init(testMode: IOSRecoverySession.Mode, native: IOSRecoveryNative = IOSDirectRecoveryNative(),
                   committer: IOSRecoveryCommitter, capture: @escaping () -> CaptureState,
                   idle: IOSIdlePreferenceController = .shared,
                   completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    self.init(mode: testMode, native: native, committer: committer, cleanupFailure: {},
      idle: idle, completion: completion)
    testCapture = capture
  }
  var testRestorePresentation: (position: Double, velocity: Double, departingCount: Int, clockActive: Bool) {
    (stackPosition, stackVelocity, departingWord == nil ? 0 : 1, restoreMotion != nil)
  }
  func testCaptureChanged() { captureChanged() }
  func testScreenshotTaken() { screenshotTaken() }
  var testShieldVisible: Bool { !shield.isHidden }
  func testApplyKeyboardFrame(_ frame: CGRect?) {
    view.layoutIfNeeded()
    applyKeyboardFrame(frame, duration: 0, options: [])
    view.layoutIfNeeded()
    keepRecoveryControlVisible(animated: false)
    view.layoutIfNeeded()
  }
  var testRecoveryInputFrame: CGRect? {
    prefixInput.map { $0.convert($0.bounds, to: view) }
  }
  var testRestoreActionFrame: CGRect? {
    primary.map { $0.convert($0.bounds, to: view) }
  }
  var testKeyboardTop: CGFloat? { keyboardTopInView }
  var testRecoveryInputIsFirstResponder: Bool { prefixInput?.isFirstResponder == true }
  #endif

  init(mode: IOSRecoverySession.Mode, native: IOSRecoveryNative, committer: IOSRecoveryCommitter,
       cleanupFailure: @escaping () -> Void, idle: IOSIdlePreferenceController = .shared,
       completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    self.mode = mode
    self.idle = idle
    self.native = native
    self.committer = committer
    self.cleanupFailure = cleanupFailure
    self.completion = completion
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .fullScreen
    isModalInPresentation = true
    restorationIdentifier = nil
  }
  required init?(coder: NSCoder) { nil }
  deinit { observers.forEach(NotificationCenter.default.removeObserver) }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = IOSRecoveryStyle.ground
    view.accessibilityViewIsModal = true
    column.axis = .vertical
    column.spacing = 12
    column.translatesAutoresizingMaskIntoConstraints = false
    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.alwaysBounceVertical = false
    scrollTop = scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor)
    scrollBottom = scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
    view.addSubview(scroll)
    scroll.addSubview(column)
    columnTop = column.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16)
    columnBottom = column.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -32)
    columnLeading = column.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 24)
    columnTrailing = column.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -24)
    columnWidth = column.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -48)
    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      scrollTop,
      scrollBottom,
      columnLeading,
      columnTrailing,
      columnTop,
      columnBottom,
      columnWidth,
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
    column.accessibilityElementsHidden = true
    observers.append(NotificationCenter.default.addObserver(
      forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.interruptSetup() })
    observers.append(NotificationCenter.default.addObserver(forName: UIApplication.userDidTakeScreenshotNotification,
      object: nil, queue: .main) { [weak self] _ in self?.screenshotTaken() })
    observers.append(NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification,
      object: nil, queue: .main) { [weak self] notification in
        self?.keyboardFrameChanged(notification)
      })
    observers.append(NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillHideNotification,
      object: nil, queue: .main) { [weak self] notification in
        self?.keyboardFrameChanged(notification, hiding: true)
      })
    for name in [UIApplication.didBecomeActiveNotification, UIScene.didActivateNotification] {
      observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
        guard let self else { return }
        if let scene = note.object as? UIWindowScene, scene !== self.attachedScene { return }
        self.resumeSetupWhenForeground()
      })
    }
    if #available(iOS 17.0, *) {
      registerForTraitChanges([UITraitSceneCaptureState.self]) { (owner: IOSRecoveryViewController, _: UITraitCollection) in
        owner.captureChanged()
      }
    }
  }

  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    previousWord?.layer.shadowOpacity = traitCollection.userInterfaceStyle == .dark ? 0 : 0.08
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    guard !closed else {
      // UIKit may cancel an external disappearance without calling didDisappear.
      disappearanceStarted = false
      completeIfReady()
      return
    }
    if publicBackupSuspended {
      guard attachedWindow === view.window, attachedScene === view.window?.windowScene,
            captureState() == .safe, foregroundIsActive,
            publicBackupResume != nil else { finish(.failure(.inactive)); return }
      publicBackupSuspended = false; publicBackupResume = nil
      disappearanceStarted = false; disappeared = false
      revealRecoveryContent(continuingPublicBackup: true)
      return
    }
    if setupChoiceSuspended {
      guard attachedWindow === view.window, attachedScene === view.window?.windowScene,
            captureState() == .safe, foregroundIsActive else {
        finish(.failure(.inactive)); return
      }
      setupChoiceSuspended = false
      view.accessibilityElementsHidden = false
      disappearanceStarted = false; disappeared = false
      do { try committer.resumeSetupCredential() }
      catch { finish(.failure((error as? IOSVaultFailure) ?? .native)) }
      return
    }
    guard !started else { return }
    attachedWindow = view.window
    attachedScene = view.window?.windowScene
    if #unavailable(iOS 17.0), let screen = view.window?.windowScene?.screen {
      observers.append(NotificationCenter.default.addObserver(forName: UIScreen.capturedDidChangeNotification,
        object: screen, queue: .main) { [weak self] _ in self?.captureChanged() })
    }
    guard captureState() == .safe else { finish(.failure(captureFailure)); return }
    guard UIApplication.shared.applicationState == .active else { finish(.failure(.inactive)); return }
    started = true
    committer.beginSetup { [weak self] result in
      guard let self, !self.closed else { return }
      switch result {
      case .success:
        self.setupReadyForRecovery = true
        self.resumeSetupWhenForeground()
      case .failure(let failure): self.finish(.failure(failure))
      }
    }
  }

  private var foregroundIsActive: Bool {
    #if DEBUG
    if let testForeground { return testForeground() }
    #endif
    return UIApplication.shared.applicationState == .active &&
      attachedScene?.activationState == .foregroundActive
  }

  private func resumeSetupWhenForeground() {
    guard setupReadyForRecovery, !closed else { return }
    guard let window = attachedWindow, let scene = attachedScene,
          window === view.window, scene === view.window?.windowScene else {
      finish(.failure(.unavailable)); return
    }
    // OS authentication can complete before its scene becomes active. Keep
    // the admitted setup concealed until the same foreground scene returns.
    guard foregroundIsActive else { shield.isHidden = false; return }
    setupReadyForRecovery = false
    showRecoveryAfterPIN()
  }

  private func showRecoveryAfterPIN() {
    guard displayIsSafe() else { finish(.failure(captureFailure)); return }
    do {
      try IOSRecoveryStyle.registerFonts()
      idle.beginSecret(owner: secretWakeOwner)
      let session = try IOSRecoverySession(
        mode: mode, native: native, cleanupFailure: cleanupFailure)
      self.session = session
      let submission = IOSRecoverySubmission(session: session, committer: committer)
      self.submission = submission
      configurePasscodeBack(for: submission)
      if mode == .create, publicSetupTransition != nil {
        handoffBackup(.backupIntroduction)
        return
      }
      revealRecoveryContent()
    } catch { finish(.failure(error as? IOSVaultFailure ?? .native)) }
  }

  private func revealRecoveryContent(continuingPublicBackup: Bool = false) {
    do {
      view.accessibilityElementsHidden = false
      idle.beginSecret(owner: secretWakeOwner)
      try render()
      guard !closed, !setupChoiceHandoff, !publicBackupSuspended else { return }
      let entryContent = [scroll, entryHeader, primary].compactMap { $0 }
      if !continuingPublicBackup { entryAppearance.prepare(entryContent, over: view) }
      guard displayIsSafe() else { finish(.failure(captureFailure)); return }
      column.accessibilityElementsHidden = false
      entryHeader?.accessibilityElementsHidden = false
      closeControl?.accessibilityElementsHidden = false
      primary?.accessibilityElementsHidden = false
      shield.isHidden = true
      if continuingPublicBackup {
        // The matching public card was already visible. Only native words
        // unmask here; do not make the page enter for a second time.
        entryContent.forEach { $0.alpha = 1; $0.transform = .identity }
      } else {
        entryAppearance.reveal(entryContent)
      }
    } catch { finish(.failure(error as? IOSVaultFailure ?? .native)) }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    updatePrimaryBottom()
    if started, !closed, !setupChoiceSuspended, !publicBackupSuspended,
       attachedWindow !== view.window || attachedScene !== view.window?.windowScene {
      finish(.failure(.unavailable))
    }
  }
  override func viewWillDisappear(_ animated: Bool) {
    if setupChoiceHandoff {
      super.viewWillDisappear(animated)
      return
    }
    disappearanceStarted = true
    if !closed { finish(.failure(closeFailure)) }
    super.viewWillDisappear(animated)
  }
  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    if setupChoiceSuspended || publicBackupSuspended { return }
    disappeared = true
    completeIfReady()
  }
  private var closeFailure: IOSVaultFailure {
    session?.phase == .confirmationExhausted ? .backupExhausted : .cancelled
  }
  func close() { precondition(Thread.isMainThread); finish(.failure(closeFailure)) }
  func interrupt() { precondition(Thread.isMainThread); interruptSetup() }

  /// Credential Set Back erases its child, then detaches only this presentation.
  /// Admission, checked setup state and the committer remain owned natively.
  func returnToSetupChoice(completion: @escaping () -> Void) {
    precondition(Thread.isMainThread)
    guard !closed, started, session == nil, !setupChoiceHandoff,
          let presenter = presentingViewController, displayIsSafe(), foregroundIsActive,
          let cover = IOSNativeReturnMotion.install(over: self) else {
      finish(.failure(.unavailable)); return
    }
    shield.isHidden = false
    view.accessibilityElementsHidden = true
    entryAppearance.conceal()
    returnCover = cover
    setupChoiceSuspended = true
    setupChoiceHandoff = true
    presenter.dismiss(animated: false) {
      self.setupChoiceHandoff = false
      if self.closed {
        self.disappeared = true
        self.completeIfReady()
        return
      }
      guard !self.closed, self.presentingViewController == nil, self.view.window == nil,
            cover.window === self.attachedWindow else {
        self.finish(.failure(.unavailable)); return
      }
      completion()
    }
  }

  func acknowledgeSetupChoiceFrame() -> Bool {
    precondition(Thread.isMainThread)
    guard !closed, !setupChoiceHandoff, presentingViewController == nil,
          viewIfLoaded?.window == nil, !started || setupChoiceSuspended || publicBackupSuspended else { return false }
    if let initialSetupCover {
      guard initialSetupCover.acknowledge() else { return false }
      self.initialSetupCover = nil
      return true
    }
    guard started else { return false }
    guard let cover = returnCover, cover.window === attachedWindow,
          cover.superview === attachedWindow, !cover.isHidden, cover.alpha == 1 else { return false }
    returnCover = nil
    IOSNativeReturnMotion.revealFlutter(behind: cover)
    return true
  }

  func retainInitialSetupCover(_ cover: IOSSetupFrameCover) {
    precondition(Thread.isMainThread && !started && initialSetupCover == nil && !isViewLoaded)
    initialSetupCover = cover
  }

  func configurePublicBackup(from presenter: UIViewController,
                             accepted: @escaping () -> Void,
                             transition: @escaping (IOSSetupBackupPhase, Bool) -> Void) {
    precondition(Thread.isMainThread && !started)
    publicSetupPresenter = presenter
    publicSaveAccepted = accepted
    publicSetupTransition = transition
  }

  func finishSetupFrameCover() {
    initialSetupCover?.finish(); initialSetupCover = nil
  }

  func continuePublicBackup(_ action: IOSSetupBackupAction) throws {
    precondition(Thread.isMainThread)
    guard mode == .create, !closed, publicBackupSuspended, !setupChoiceHandoff,
          initialSetupCover == nil, let session, publicSetupTransition != nil,
          presentingViewController == nil, viewIfLoaded?.window == nil else { throw IOSVaultFailure.invalidInput }
    switch action {
    case .revealWords:
      guard session.phase == .revealing, !setupWordsRevealed else { throw IOSVaultFailure.invalidInput }
      setupWordsRevealed = true
      publicBackupResume = action
    case .showWordsAgain:
      guard session.phase == .confirmationExhausted else { throw IOSVaultFailure.invalidInput }
      try session.returnToQuizWords()
      setupWordsRevealed = true
      publicBackupResume = action
    case .save:
      guard session.phase == .backupConfirmed else { throw IOSVaultFailure.invalidInput }
      try submitRecovery()
    }
  }

  /// Retain the draft/proof/root while removing only the exact secret child.
  /// No word-bearing retry or restore form is eligible for this public handoff.
  private func handoffBackup(_ phase: IOSSetupBackupPhase) {
    guard mode == .create, !closed, let session, let publicSetupTransition,
          let source = publicSetupPresenter, !setupChoiceHandoff,
          !showingPasscodeDraftWords else { return }
    let valid: Bool
    switch phase {
    case .backupIntroduction: valid = session.phase == .revealing && !setupWordsRevealed
    case .backupExhausted: valid = session.phase == .confirmationExhausted
    case .backupConfirmed: valid = session.phase == .backupConfirmed
    case .saving: valid = session.phase == .committing && submission?.ownsAcceptedWork == true
    }
    guard valid else { finish(.failure(.native)); return }
    let detached = presentingViewController == nil && viewIfLoaded?.window == nil
    guard (detached && publicBackupSuspended) || (presentingViewController === source && displayIsSafe()),
          presentedViewController == nil,
          let cover = IOSSetupFrameCover.install(over: source, detaching: detached ? nil : self) else {
      // A failed visual handoff cannot revoke an already accepted save. Keep
      // its pending command until the actual worker and cleanup settle.
      if phase == .saving { return }
      finish(.failure(.unavailable)); return
    }
    initialSetupCover = cover
    shield.isHidden = false
    view.accessibilityElementsHidden = true
    view.endEditing(true)
    idle.endSecret(owner: secretWakeOwner)
    clearColumn()
    publicBackupSuspended = true
    setupChoiceHandoff = true
    let complete = {
      self.setupChoiceHandoff = false
      if self.closed {
        self.disappeared = true; self.completeIfReady(); return
      }
      guard self.presentingViewController == nil, self.viewIfLoaded?.window == nil,
            source.viewIfLoaded?.window === self.attachedWindow,
            source.viewIfLoaded?.window?.windowScene === self.attachedScene else {
        if phase == .saving { return }
        self.finish(.failure(.unavailable)); return
      }
      publicSetupTransition(phase, self.committer.setupBiometricNotice != nil)
    }
    if detached { complete() } else { source.dismiss(animated: false, completion: complete) }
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
  private var captureFailure: IOSVaultFailure {
    captureState() == .captured ? .screenCaptureActive : .unavailable
  }
  private func captureChanged() {
    // Before attachment/start, the initial shield is still authoritative.
    // viewDidAppear performs the first complete scene/capture admission check.
    guard started, !closed, viewIfLoaded?.window != nil else { return }
    if captureState() == .captured { finish(.failure(.screenCaptureActive)); return }
    if setupReadyForRecovery { resumeSetupWhenForeground(); return }
    if UIApplication.shared.applicationState != .active || attachedScene?.activationState != .foregroundActive {
      interruptSetup(); return
    }
    if !displayIsSafe() { finish(.failure(.unavailable)) }
  }
  private func interruptSetup() {
    // Once persistence has started, retain its existing uncertainty handling.
    let knownDraft = session != nil &&
      (session?.phase != .committing || showingPasscodeDraftWords)
    finish(.failure(knownDraft ? .recoveryInterrupted : .inactive))
  }
  private func screenshotTaken() {
    guard let session, !closed else { return }
    let visibleWords: Bool
    switch session.phase {
    case .revealing: visibleWords = setupWordsRevealed
    case .entering: visibleWords = session.selectedCount > 0 || session.prefixLength > 0
    case .confirming: visibleWords = session.quizIndex != nil
    case .committing: visibleWords = showingPasscodeDraftWords
    default: visibleWords = false
    }
    if visibleWords && shield.isHidden { finish(.failure(.recoveryScreenshotExposure)) }
  }
  private func displayIsSafe() -> Bool {
    captureState() == .safe && foregroundIsActive &&
      attachedWindow === view.window && attachedScene === view.window?.windowScene
  }

  private func render(postFocus: Bool = true) throws {
    guard let session else { return }
    if mode == .create, publicSetupTransition != nil {
      if session.phase == .backupConfirmed { handoffBackup(.backupConfirmed); return }
      if session.phase == .confirmationExhausted { handoffBackup(.backupExhausted); return }
    }
    if session.phase == .committing && !showingPasscodeDraftWords {
      showCommitBusy()
      return
    }
    clearColumn()
    let side: CGFloat = usesNativeResultLayout ? 16 : 24
    columnLeading.constant = side
    columnTrailing.constant = -side
    columnWidth.constant = -2 * side
    configureBackupColumnWidth(mode == .create && session.phase == .revealing)
    let focusTarget: UIView?
    switch session.phase {
    case .revealing:
      _ = addBackupProgressBar(fraction: 0.08)
      focusTarget = addSeedPhraseReveal(session)
      let revealed = setupWordsRevealed
      let action = addPinnedPrimary(revealed ? IOSNativeCopy.wroteAllRecoveryWords : IOSNativeCopy.showSetupWords) {
        self.mutate {
          if revealed {
            try session.beginQuiz()
            self.setupWordsRevealed = false
          } else {
            self.setupWordsRevealed = true
          }
          try self.render()
          self.scroll.setContentOffset(.zero, animated: false)
        }
      }
      action.accessibilityIdentifier = revealed ? IOSNativeAccessibilityID.recoveryBackupWritten
        : IOSNativeAccessibilityID.recoveryShowWords
    case .entering:
      focusTarget = try renderInput(session)
      if let notice = committer.setupBiometricNotice { addText(notice) }
    case .confirming:
      guard let index = session.quizIndex else { throw IOSVaultFailure.native }
      focusTarget = try renderQuiz(session, index: index)
    case .backupConfirmed:
      focusTarget = addCenteredStatus(IOSNativeCopy.backupConfirmed, body: IOSNativeCopy.backupConfirmedDetail,
        icon: IOSVaultIcon.check, backupPresentation: true, backupProgress: 1)
      let save = addPinnedPrimary(IOSNativeCopy.saveWallet) { self.mutate { try self.submitRecovery() } }
      save.accessibilityIdentifier = IOSNativeAccessibilityID.recoverySave
    case .confirmationExhausted:
      focusTarget = addCenteredStatus(IOSNativeCopy.backupQuizCheckPaper, body: IOSNativeCopy.backupQuizCheckPaperBody,
        icon: IOSVaultIcon.priorityHigh, backupPresentation: true, backupProgress: 0.08)
      closeControl?.isHidden = true
      centeredStatus?.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryConfirmationExhausted
      let restart = addPinnedPrimary(IOSNativeCopy.backupQuizShowWords) {
        self.mutate {
          try session.returnToQuizWords()
          self.setupWordsRevealed = true
          try self.render()
          self.scroll.setContentOffset(.zero, animated: false)
        }
      }
      restart.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryBackupWritten
    case .readyToProtect:
      // The single Restore wallet action consumes this transient phase
      // synchronously. If rendering reaches it, fail closed instead of
      // exposing a second confirmation page.
      focusTarget = nil
      finish(.failure(.native))
    case .committing:
      if showingPasscodeDraftWords {
        if mode == .restore {
          _ = addBackupProgressBar(fraction: 1)
          focusTarget = addRestoreIntro().titleLabel
          column.addArrangedSubview(IOSRecoveryWordView(session, 23, passcodeBackDraft: true))
          _ = addCompletedRestoreStatus()
        } else {
          focusTarget = addSetupHeading(IOSNativeCopy.writeDownRecoveryWords)
          addText(IOSNativeCopy.writeDownRecoveryWordsDetail)
          column.addArrangedSubview(wordGrid((0..<24).map {
            IOSRecoveryWordView(session, $0, passcodeBackDraft: true)
          }))
        }
        let actionTitle = mode == .restore ? IOSNativeCopy.recoveryContinue : IOSNativeCopy.saveWallet
        let action = addPinnedPrimary(actionTitle) { [weak self] in
          guard let self else { return }
          guard self.submission?.resumePasscodeEntry() == true else { return }
          self.showingPasscodeDraftWords = false
          self.idle.endSecret(owner: self.secretWakeOwner)
          self.mutate { try self.render() }
        }
        action.accessibilityIdentifier = mode == .restore
          ? IOSNativeAccessibilityID.recoveryConfirm
          : IOSNativeAccessibilityID.recoverySave
      } else { focusTarget = nil }
    case .closed: focusTarget = nil
    }
    if postFocus, let focusTarget { postScreenFocus(focusTarget) }
  }

  private func updatePrimaryBottom() {
    if usesNativeResultLayout { primaryBottom?.constant = -16; return }
    let resting = max(16 - view.safeAreaInsets.bottom, 0)
    let keyboard = keyboardTopInView.map { max(0, view.safeAreaLayoutGuide.layoutFrame.maxY - $0) + 16 }
    primaryBottom?.constant = -(keyboard ?? resting)
  }

  private func showQuizFeedback(position: Int, sourceGeneration: UInt64) {
    guard let session, !closed else { return }
    quizBusy = true
    let correct = !session.quizWrong && session.phase != .confirmationExhausted
    let choices = column.arrangedSubviews.compactMap { $0 as? IOSRecoveryButton }
    choices.forEach { $0.isUserInteractionEnabled = false }
    if choices.indices.contains(position) {
      let selected = choices[position]
      selected.showQuizResult(correct)
      if correct { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
      else {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        if !UIAccessibility.isReduceMotionEnabled {
          let shake = CAKeyframeAnimation(keyPath: "transform.translation.x")
          shake.values = (0...60).map { step -> CGFloat in
            let t = Double(step) / 60
            return CGFloat(sin(t * .pi * 6) * 10 * (1 - t))
          }
          shake.duration = 0.420; shake.calculationMode = .linear
          for row in choices { row.layer.add(shake, forKey: "quiz-error") }
        }
      }
    }
    if let tries = column.arrangedSubviews.first(where: { $0.accessibilityIdentifier == "vault.native.recovery.quiz_tries" }) as? UILabel {
      tries.text = IOSNativeCopy.backupQuizTries(session.quizTriesLeft)
      if !correct { tries.textColor = IOSRecoveryStyle.recoveryDanger }
    }
    let fence = presentationGeneration, nextGeneration = session.quizGeneration, nextPhase = session.phase
    let work = DispatchWorkItem { [weak self, weak session] in
      guard let self, let session, !self.closed, self.presentationGeneration == fence,
            session.quizGeneration == nextGeneration, session.phase == nextPhase,
            nextGeneration > sourceGeneration else { return }
      self.quizFeedback = nil
      self.mutate {
        try self.render(); self.scroll.setContentOffset(.zero, animated: false)
        guard !self.setupChoiceHandoff, !self.publicBackupSuspended, !self.closed else { return }
        self.column.alpha = 0
        self.column.transform = UIAccessibility.isReduceMotionEnabled ? .identity : CGAffineTransform(translationX: 0, y: 8)
        self.quizSwap = UIViewPropertyAnimator(duration: 0.280,
          controlPoint1: CGPoint(x: 0.23, y: 1), controlPoint2: CGPoint(x: 0.32, y: 1)) {
            self.column.alpha = 1; self.column.transform = .identity
          }
        self.quizSwap?.startAnimation()
      }
    }
    quizFeedback = work
    DispatchQueue.main.asyncAfter(deadline: .now() + (correct ? 0.260 : 0.520), execute: work)
  }

  private func addRestoreNavigation() {
    let back = UIButton(type: .custom)
    back.setImage(IOSVaultIcon.back.image, for: .normal); back.tintColor = IOSRecoveryStyle.heading
    back.backgroundColor = IOSRecoveryStyle.base; back.layer.cornerRadius = 27
    back.layer.shadowOpacity = traitCollection.userInterfaceStyle == .dark ? 0 : 0.08; back.layer.shadowRadius = 3; back.layer.shadowOffset = CGSize(width: 0, height: 2)
    back.accessibilityLabel = IOSNativeCopy.previousRecoveryWord
    back.addAction(UIAction { [weak self] _ in self?.previousRestoreWord() }, for: .touchUpInside)
    back.translatesAutoresizingMaskIntoConstraints = false
    view.insertSubview(back, belowSubview: shield)
    if let primary {
      NSLayoutConstraint.activate([
        back.widthAnchor.constraint(equalToConstant: 54), back.heightAnchor.constraint(equalToConstant: 54),
        back.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
        back.bottomAnchor.constraint(equalTo: primary.bottomAnchor),
      ])
    }
    let entered = button(IOSNativeCopy.viewEnteredRecoveryWords, filled: false) { [weak self] in self?.showEnteredWords() }
    (entered as? IOSRecoveryButton)?.useTypography(IOSVaultFoundation.TypeRole(size: 17, lineHeight: 24, weight: .semibold, tracking: -0.41, tabular: false))
    entered.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    previousWord = back; viewEntered = entered
    back.isHidden = session?.selectedCount == 0; entered.isHidden = session?.selectedCount == 0
    column.addArrangedSubview(entered)
  }

  private func cancelRestoreMotion() {
    restoreMotion?.setEventHandler {}; restoreMotion?.cancel(); restoreMotion = nil
    departingWord?.removeFromSuperview(); departingWord = nil; departingPosition = nil
    stackPosition = Double(session?.selectedCount ?? 0); stackVelocity = 0
    wordInputCard?.alpha = 1; wordInputCard?.transform = .identity
    wordInputCard?.arrangedSubviews.forEach { $0.alpha = 1 }
    updateRestorePlates()
  }
  private func restorePlateColor(_ place: CGFloat) -> UIColor {
    let first = IOSRecoveryStyle.base.resolvedColor(with: traitCollection)
    let last = IOSVaultFoundation.color(light: IOSVaultFoundation.Light.surfacePressed, dark: IOSVaultFoundation.Dark.surfacePressed).resolvedColor(with: traitCollection)
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    var x: CGFloat = 0, y: CGFloat = 0, z: CGFloat = 0, w: CGFloat = 0
    first.getRed(&r, green: &g, blue: &b, alpha: &a); last.getRed(&x, green: &y, blue: &z, alpha: &w)
    let t = min(1, max(0, place / 2))
    return UIColor(red: r + (x-r)*t, green: g + (y-g)*t, blue: b + (z-b)*t, alpha: 1)
  }
  private func updateRestorePlates() {
    wordStack?.subviews.filter { (100...103).contains($0.tag) }.forEach { plate in
      let d = CGFloat(floor(stackPosition) + Double(plate.tag - 100) - stackPosition)
      let scale = d < 0 ? 1 + 0.04 * d : 1 - 0.05 * d
      plate.transform = CGAffineTransform(translationX: 0, y: (d < 0 ? 28 : 15) * d).scaledBy(x: scale, y: scale)
      plate.alpha = max(0, min(1, d < 0 ? 1 + d / 0.45 : 3-d))
      plate.backgroundColor = restorePlateColor(d)
    }
  }
  private func animateWordAdvance() {
    restoreMotion?.setEventHandler {}; restoreMotion?.cancel(); restoreMotion = nil
    guard let card = wordInputCard else { return }
    guard !closed, let session, !session.readyForConfirmation, !UIAccessibility.isReduceMotionEnabled,
          let stack = wordStack, let ring = wordInputRing else { cancelRestoreMotion(); return }
    let generation = presentationGeneration
    let target = Double(session.selectedCount), displacement = stackPosition - Double(session.selectedCount)
    let velocity = stackVelocity, start = CACurrentMediaTime(), omega = 2 * Double.pi / 0.5
    let coefficient = velocity + omega * displacement
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.schedule(deadline: .now(), repeating: 1.0 / 60)
    timer.setEventHandler { [weak self, weak card, weak stack, weak ring] in
      guard let self, !self.closed, self.presentationGeneration == generation, let card, let stack, let ring else { return }
      let elapsed = CACurrentMediaTime() - start, decay = exp(-omega * elapsed)
      self.stackPosition = target + (displacement + coefficient * elapsed) * decay
      self.stackVelocity = (velocity - omega * coefficient * elapsed) * decay
      let d = CGFloat(target - self.stackPosition)
      let scale = d < 0 ? 1 + 0.04 * d : 1 - 0.05 * d
      card.transform = CGAffineTransform(translationX: 0, y: (d < 0 ? 28 : 15) * d).scaledBy(x: scale, y: scale)
      card.alpha = 1; card.arrangedSubviews.forEach { $0.alpha = max(0, min(1, (0.45-abs(d))/0.45)) }
      self.updateRestorePlates()
      let index = Int(self.stackPosition.rounded()), delta = CGFloat(Double(index) - self.stackPosition)
      let visible = index >= 0 && index < session.selectedCount && abs(delta) < 0.45
      if !visible || self.departingPosition != index {
        self.departingWord?.removeFromSuperview(); self.departingWord = nil; self.departingPosition = nil
      }
      if visible {
        if self.departingWord == nil {
          let old = IOSRecoveryWordView(session, index, enteredReview: true, restoreCard: true)
          old.frame = card.bounds; old.isAccessibilityElement = false; old.accessibilityElementsHidden = true
          stack.insertSubview(old, belowSubview: ring); self.departingWord = old; self.departingPosition = index
        }
        let oldScale = delta < 0 ? 1 + 0.04 * delta : 1 - 0.05 * delta
        self.departingWord?.transform = CGAffineTransform(translationX: 0, y: (delta < 0 ? 28 : 15) * delta).scaledBy(x: oldScale, y: oldScale)
        let opacity = max(0, min(1, delta < 0 ? 1 + delta/0.45 : 3-delta))
        self.departingWord?.alpha = max(0, min(1, (0.45-abs(delta))/0.45)) * opacity
      }
      if elapsed >= 0.8 { self.cancelRestoreMotion() }
    }
    restoreMotion = timer; timer.resume()
  }

  private func previousRestoreWord() {
    guard !closed, let session, session.phase == .entering, session.selectedCount > 0 else { return }
    mutate {
      self.updatingPrefixInput = true; self.prefixInput?.text = ""; self.updatingPrefixInput = false
      try session.replacePrefix(""); try session.eraseLast(); self.restoreError = nil
      UIImpactFeedbackGenerator(style: .medium).impactOccurred()
      self.cancelRestoreMotion()
      try self.refreshInput(); self.prefixInput?.becomeFirstResponder()
    }
  }

  private func showEnteredWords() {
    cancelRestoreMotion()
    guard !closed, enteredWords == nil, let session, session.phase == .entering, displayIsSafe() else { return }
    prefixInput?.resignFirstResponder()
    let panel = UIView(); panel.backgroundColor = IOSRecoveryStyle.ground
    panel.layer.cornerRadius = 28; panel.layer.cornerCurve = .continuous; panel.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]; panel.translatesAutoresizingMaskIntoConstraints = false
    let title = IOSNativeTextLabel(role: IOSVaultFoundation.title2)
    title.text = IOSNativeCopy.enteredRecoveryWords; title.textColor = IOSRecoveryStyle.heading
    title.textAlignment = .center; title.accessibilityTraits.insert(.header)
    let count = IOSNativeTextLabel(role: IOSVaultFoundation.callout)
    count.text = IOSNativeCopy.enteredRecoveryCount(session.selectedCount)
    count.textColor = IOSRecoveryStyle.secondary; count.textAlignment = .center
    let list = IOSNativeOverflowScrollView(), rows = UIStackView()
    rows.axis = .vertical; rows.spacing = 0
    for rowIndex in 0..<12 {
      let row = UIStackView(); row.axis = .horizontal; row.spacing = 20; row.distribution = .fillEqually
      for position in [rowIndex, rowIndex + 12] {
        let cell = IOSRecoveryWordView(session, position, enteredReview: true)
        cell.setCurrentInput(position == session.selectedCount)
        cell.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        row.addArrangedSubview(cell)
      }
      rows.addArrangedSubview(row)
    }
    [title, count, list].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; panel.addSubview($0) }
    rows.translatesAutoresizingMaskIntoConstraints = false; list.addSubview(rows)
    let cover = IOSRecoveryEnteredCover(); cover.translatesAutoresizingMaskIntoConstraints = false
    cover.dismissAction = { [weak self] in self?.hideEnteredWords() }
    let dismiss = UIButton(type: .custom); dismiss.backgroundColor = UIColor.black.withAlphaComponent(0.2)
    dismiss.setTitle(IOSNativeCopy.close, for: .normal); dismiss.setTitleColor(.clear, for: .normal)
    dismiss.accessibilityLabel = IOSNativeCopy.close
    dismiss.addAction(UIAction { [weak self] _ in self?.hideEnteredWords() }, for: .touchUpInside)
    dismiss.translatesAutoresizingMaskIntoConstraints = false
    cover.addSubview(dismiss); cover.addSubview(panel); cover.accessibilityViewIsModal = true
    view.insertSubview(cover, belowSubview: shield)
    let height = panel.heightAnchor.constraint(equalToConstant: view.bounds.height * 0.5)
    enteredPanelHeight = height
    let gripRegion = UIView(); gripRegion.translatesAutoresizingMaskIntoConstraints = false; panel.addSubview(gripRegion)
    let grip = UIView(); grip.translatesAutoresizingMaskIntoConstraints = false
    grip.backgroundColor = IOSRecoveryStyle.heading.withAlphaComponent(0.4); grip.layer.cornerRadius = 2
    grip.isAccessibilityElement = false; gripRegion.addSubview(grip)
    for area in [gripRegion, title] {
      area.isUserInteractionEnabled = true
      area.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(dragEnteredWords(_:))))
    }
    NSLayoutConstraint.activate([
      cover.leadingAnchor.constraint(equalTo: view.leadingAnchor), cover.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      cover.topAnchor.constraint(equalTo: view.topAnchor), cover.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      dismiss.leadingAnchor.constraint(equalTo: cover.leadingAnchor), dismiss.trailingAnchor.constraint(equalTo: cover.trailingAnchor),
      dismiss.topAnchor.constraint(equalTo: cover.topAnchor), dismiss.bottomAnchor.constraint(equalTo: cover.bottomAnchor),
      panel.leadingAnchor.constraint(equalTo: cover.leadingAnchor), panel.trailingAnchor.constraint(equalTo: cover.trailingAnchor),
      panel.bottomAnchor.constraint(equalTo: view.bottomAnchor), height,
      gripRegion.topAnchor.constraint(equalTo: panel.topAnchor), gripRegion.heightAnchor.constraint(equalToConstant: 48),
      gripRegion.leadingAnchor.constraint(equalTo: panel.leadingAnchor), gripRegion.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
      grip.centerYAnchor.constraint(equalTo: gripRegion.centerYAnchor), grip.centerXAnchor.constraint(equalTo: gripRegion.centerXAnchor),
      grip.widthAnchor.constraint(equalToConstant: 32), grip.heightAnchor.constraint(equalToConstant: 4),
      title.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 24), title.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -24),
      title.topAnchor.constraint(equalTo: gripRegion.bottomAnchor),
      count.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4), count.leadingAnchor.constraint(equalTo: title.leadingAnchor), count.trailingAnchor.constraint(equalTo: title.trailingAnchor),
      list.topAnchor.constraint(equalTo: count.bottomAnchor, constant: 8), list.bottomAnchor.constraint(equalTo: panel.safeAreaLayoutGuide.bottomAnchor),
      list.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 24), list.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -24),
      rows.leadingAnchor.constraint(equalTo: list.contentLayoutGuide.leadingAnchor), rows.trailingAnchor.constraint(equalTo: list.contentLayoutGuide.trailingAnchor),
      rows.topAnchor.constraint(equalTo: list.contentLayoutGuide.topAnchor, constant: 16), rows.bottomAnchor.constraint(equalTo: list.contentLayoutGuide.bottomAnchor, constant: -32),
      rows.widthAnchor.constraint(equalTo: list.frameLayoutGuide.widthAnchor),
    ])
    enteredWords = cover
    enteredAccessibility = [column, entryHeader, primary, previousWord, suggestionRow].compactMap { $0 }.map { ($0, $0.accessibilityElementsHidden) }
    enteredAccessibility.forEach { $0.0.accessibilityElementsHidden = true }
    postScreenFocus(title)
  }

  @objc private func dragEnteredWords(_ gesture: UIPanGestureRecognizer) {
    guard !closed, let height = enteredPanelHeight else { return }
    if gesture.state == .began { enteredDragHeight = height.constant }
    let proposed = enteredDragHeight - gesture.translation(in: view).y
    if gesture.state == .changed {
      height.constant = min(view.bounds.height * 0.92, max(view.bounds.height * 0.25, proposed))
    } else if gesture.state == .ended || gesture.state == .cancelled {
      if proposed < view.bounds.height * 0.375 { hideEnteredWords(); return }
      let fraction: CGFloat = proposed > view.bounds.height * 0.71 ? 0.92 : 0.5
      height.constant = view.bounds.height * fraction
      UIView.animate(withDuration: 0.260) { self.view.layoutIfNeeded() }
    }
  }

  private func hideEnteredWords() {
    enteredWords?.accessibilityElementsHidden = true; enteredWords?.removeFromSuperview(); enteredWords = nil
    enteredPanelHeight = nil
    guard !closed, displayIsSafe() else { return }
    enteredAccessibility.forEach { $0.0.accessibilityElementsHidden = $0.1 }; enteredAccessibility.removeAll()
    prefixInput?.becomeFirstResponder()
  }

  private func renderInput(_ session: IOSRecoverySession) throws -> UIView {
    restoreProgress = addBackupProgressBar(fraction: IOSNativeSetupProgress.backupFraction(session.selectedCount))
    let intro = addRestoreIntro()
    if session.readyForConfirmation {
      renderCompletedRestore(session)
      return intro.titleLabel
    }
    column.setCustomSpacing(44, after: intro)
    let input = IOSRecoveryTextField()
    input.borderStyle = .none
    input.font = IOSVaultFoundation.title2.font(compatibleWith: traitCollection)
    input.usesRestoreTypography = true
    input.textAlignment = .center
    input.backgroundColor = IOSRecoveryStyle.base
    input.layer.cornerRadius = IOSRecoveryStyle.wordInputRadius
    input.layer.borderWidth = 2
    input.layer.borderColor = IOSRecoveryStyle.heading.resolvedColor(with: traitCollection).cgColor
    input.heightAnchor.constraint(greaterThanOrEqualToConstant: max(44, input.font!.lineHeight + 8)).isActive = true
    input.textColor = .clear
    input.tintColor = .clear
    input.preview = { [weak self] in
      guard let session = self?.session, let prefix = try? session.prefixText(), !prefix.isEmpty else { return ("", 0) }
      let cursor = self?.prefixInput.flatMap { input in
        input.selectedTextRange.map { input.offset(from: input.beginningOfDocument, to: $0.start) }
      } ?? prefix.count
      return (prefix, cursor)
    }
    input.attributedPlaceholder = NSAttributedString(string: IOSNativeCopy.typeAWord,
      attributes: [.foregroundColor: IOSRecoveryStyle.secondary])
    input.adjustsFontForContentSizeCategory = true
    input.isSecureTextEntry = true
    input.keyboardType = .asciiCapable
    input.autocapitalizationType = .none
    input.autocorrectionType = .no
    input.spellCheckingType = .no
    input.smartQuotesType = .no
    input.smartDashesType = .no
    input.smartInsertDeleteType = .no
    if #available(iOS 17.0, *) { input.inlinePredictionType = .no }
    // Keep secure entry while suppressing credential AutoFill heuristics.
    input.textContentType = .oneTimeCode
    input.restorationIdentifier = nil
    input.accessibilityLabel = IOSNativeCopy.recoveryWordInput
    input.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryWordInput
    input.returnKeyType = .next
    input.submitWord = { [weak self] in self?.acceptTypedWord() }
    input.emptyDelete = { [weak self] in self?.previousRestoreWord() }
    input.addTarget(self, action: #selector(prefixChanged(_:)), for: .editingChanged)
    prefixInput = input
    addWordInputCard(input)
    let inputError = IOSRecoveryInputErrorView(restore: true)
    self.inputError = inputError
    column.addArrangedSubview(inputError)
    matches = stack()
    matches?.axis = .horizontal; matches?.spacing = 4
    let control = addPinnedPrimary(IOSNativeCopy.recoveryContinue) {
      self.acceptTypedWord()
    }
    control.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryConfirm
    primary = control
    addRestoreNavigation()
    installWordSuggestions()
    try refreshInput()
    if input.isEnabled { input.becomeFirstResponder() }
    return intro.titleLabel
  }

  private func addWordInputCard(_ input: IOSRecoveryTextField) {
    let row = UIStackView()
    row.axis = .horizontal; row.alignment = .center; row.spacing = 8
    row.isLayoutMarginsRelativeArrangement = true
    row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 18)
    row.backgroundColor = .clear
    row.layer.cornerRadius = 16
    row.heightAnchor.constraint(greaterThanOrEqualToConstant: 68).isActive = true
    let number = input.usesRestoreTypography ? IOSNativeTextLabel(role: IOSVaultFoundation.TypeRole(size: 18, lineHeight: 22, weight: .bold, tracking: -0.41, tabular: true))
      : IOSNativeTextLabel(size: 17, lineHeight: 24)
    if input.usesRestoreTypography {
      row.backgroundColor = .clear
      row.layer.cornerRadius = 20
      row.layer.cornerCurve = .continuous

    }
    number.textColor = input.usesRestoreTypography ? IOSVaultFoundation.color(light: IOSVaultFoundation.Light.inkTertiary, dark: IOSVaultFoundation.Dark.inkTertiary) : IOSRecoveryStyle.secondary
    number.widthAnchor.constraint(greaterThanOrEqualToConstant: 30).isActive = true
    number.setContentHuggingPriority(.required, for: .horizontal)
    number.setContentCompressionResistancePriority(.required, for: .horizontal)
    number.isAccessibilityElement = false
    inputTitle = number
    input.usesWordCard = true
    input.backgroundColor = .clear; input.layer.borderWidth = 0
    wordInputCard = row
    row.addArrangedSubview(number)
    row.addArrangedSubview(input)
    let stack = UIView()
    row.translatesAutoresizingMaskIntoConstraints = false; stack.addSubview(row)
    for depth in stride(from: 3, through: 0, by: -1) {
      let peek = UIView(); peek.translatesAutoresizingMaskIntoConstraints = false; peek.tag = 100 + depth
      peek.backgroundColor = depth == 2 ? IOSVaultFoundation.color(light: IOSVaultFoundation.Light.surfacePressed, dark: IOSVaultFoundation.Dark.surfacePressed)
        : IOSRecoveryStyle.role(0xF0F0F0, 0x2E3333)
      peek.layer.cornerRadius = 20; peek.layer.cornerCurve = .continuous
      peek.isAccessibilityElement = false
      stack.addSubview(peek)
      NSLayoutConstraint.activate([
        peek.topAnchor.constraint(equalTo: stack.topAnchor),
        peek.centerXAnchor.constraint(equalTo: stack.centerXAnchor),
        peek.widthAnchor.constraint(equalTo: stack.widthAnchor),
        peek.heightAnchor.constraint(equalTo: row.heightAnchor),
      ])
    }
    row.translatesAutoresizingMaskIntoConstraints = false; stack.addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: stack.leadingAnchor), row.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
      row.topAnchor.constraint(equalTo: stack.topAnchor), stack.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: 30),
    ])
    let ring = UIView(); ring.translatesAutoresizingMaskIntoConstraints = false
    ring.layer.cornerRadius = 20; ring.layer.cornerCurve = .continuous
    ring.layer.borderWidth = 3; ring.layer.borderColor = IOSRecoveryStyle.heading.resolvedColor(with: traitCollection).cgColor
    ring.isUserInteractionEnabled = false; ring.isAccessibilityElement = false
    stack.addSubview(ring)
    NSLayoutConstraint.activate([ring.leadingAnchor.constraint(equalTo: row.leadingAnchor), ring.trailingAnchor.constraint(equalTo: row.trailingAnchor),
      ring.topAnchor.constraint(equalTo: row.topAnchor), ring.bottomAnchor.constraint(equalTo: row.bottomAnchor)])
    wordInputRing = ring
    wordStack = stack; stackPosition = Double(session?.selectedCount ?? 0); stackVelocity = 0
    updateRestorePlates()
    column.addArrangedSubview(stack)
    column.setCustomSpacing(8, after: stack)
  }

  private func installWordSuggestions() {
    let bar = UIScrollView()
    bar.showsHorizontalScrollIndicator = false
    bar.showsVerticalScrollIndicator = false
    guard let matches else { return }
    bar.addSubview(matches)
    matches.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      bar.heightAnchor.constraint(greaterThanOrEqualToConstant: max(44, IOSRecoveryStyle.font(16, "Medium", compatibleWith: traitCollection).lineHeight + 20)),
      matches.leadingAnchor.constraint(equalTo: bar.contentLayoutGuide.leadingAnchor),
      matches.trailingAnchor.constraint(equalTo: bar.contentLayoutGuide.trailingAnchor),
      matches.topAnchor.constraint(equalTo: bar.contentLayoutGuide.topAnchor),
      matches.bottomAnchor.constraint(equalTo: bar.contentLayoutGuide.bottomAnchor),
      matches.heightAnchor.constraint(equalTo: bar.frameLayoutGuide.heightAnchor),
    ])
    bar.translatesAutoresizingMaskIntoConstraints = false
    view.insertSubview(bar, belowSubview: shield)
    if let primary {
      NSLayoutConstraint.activate([
        bar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
        bar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
        bar.bottomAnchor.constraint(equalTo: primary.bottomAnchor),
        bar.heightAnchor.constraint(greaterThanOrEqualToConstant: 54),
      ])
    }
    suggestionRow = bar
  }

  private func addRestoreIntro() -> IOSSeedPhraseIntro {
    let intro = IOSSeedPhraseIntro(title: IOSNativeCopy.restorePhraseTitle,
      body: IOSNativeCopy.restorePhraseInstruction)
    intro.titleLabel.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryScreen
    column.addArrangedSubview(intro)
    return intro
  }

  private func addCompletedRestoreStatus() -> String {
    let status = IOSNativeTextLabel(role: IOSVaultFoundation.callout)
    let message = restoreError ?? IOSNativeCopy.allWordsEntered
    status.text = message
    status.textAlignment = .center
    status.textColor = restoreError == nil ? IOSRecoveryStyle.body : IOSRecoveryStyle.error
    column.addArrangedSubview(status)
    UIAccessibility.post(notification: .announcement, argument: message)
    return message
  }

  private func renderCompletedRestore(_ session: IOSRecoverySession) {
    column.addArrangedSubview(IOSRecoveryWordView(session, 23, alignsNumberToWord: usesNativeResultLayout))
    restoreProgress?.update(fraction: 1, detail: addCompletedRestoreStatus())
    let action = restoreError == nil ? IOSNativeCopy.recoveryContinue : IOSNativeCopy.restartRestore
    let proceed = addPinnedPrimary(action) {
      self.mutate {
        if self.restoreError != nil {
          try session.restartRestore()
          self.restoreError = nil
          try self.render()
          self.scroll.setContentOffset(.zero, animated: false)
          return
        }
        do {
          try session.beginConfirmation()
        } catch IOSVaultFailure.corrupt where session.readyForConfirmation {
          self.restoreError = IOSNativeCopy.invalidRecoveryPhrase
          try self.render()
          return
        }
        try self.submitRecovery()
      }
    }
    proceed.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryConfirm
  }

  @objc private func prefixChanged(_ sender: UITextField) {
    guard !updatingPrefixInput else { return }
    mutate {
      inputError?.hide()
      try session?.replacePrefix(sender.text ?? "")
      try refreshInput()
    }
  }

  private func acceptTypedWord() {
    mutate {
      guard let session, let word = prefixInput?.text else { return }
      let candidates = try session.candidates()
      let exact = session.dictionary.firstIndex(of: word).flatMap { candidates.contains($0) ? $0 : nil }
      guard let index = exact ?? (candidates.count == 1 ? candidates[0] : nil) else {
        inputError?.show()
        wordInputRing?.layer.borderColor = IOSVaultFoundation.color(light: IOSVaultFoundation.Light.danger, dark: IOSVaultFoundation.Dark.danger).resolvedColor(with: traitCollection).cgColor
        if session.phase == .entering {
          suggestionRow?.isHidden = true
          primary?.isEnabled = false
        }
        keepRecoveryControlVisible(animated: false)
        return
      }
      try acceptWord(index, in: session, announceEntry: false)
    }
  }

  private func acceptWord(_ index: Int, in session: IOSRecoverySession, announceEntry: Bool) throws {
    let acceptedPosition = try session.inputPosition() ?? 0
    try session.select(index)
    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    inputError?.hide()
    restoreError = nil
    updatingPrefixInput = true
    prefixInput?.text = ""
    updatingPrefixInput = false
    try refreshInput()
    animateWordAdvance()
    if announceEntry {
      UIAccessibility.post(notification: .announcement, argument: IOSNativeCopy.wordAccepted(acceptedPosition + 1))
    }
  }

  private func renderQuiz(_ session: IOSRecoverySession, index: Int) throws -> UILabel {
    _ = addBackupProgressBar(fraction: IOSNativeSetupProgress.backupFraction(index))
    let title = IOSNativeTitleLabel(role: IOSVaultFoundation.title)
    title.text = IOSNativeCopy.backupQuizSelectWord(index + 1)
    title.textAlignment = .center
    title.accessibilityTraits.insert(.header)
    column.addArrangedSubview(title)
    let instructions = IOSNativeTextLabel(role: IOSVaultFoundation.body)
    instructions.text = IOSNativeCopy.backupQuizInstructions
    instructions.textAlignment = .center
    instructions.textColor = IOSRecoveryStyle.body
    column.addArrangedSubview(instructions)
    column.setCustomSpacing(44, after: instructions)

    let generation = session.quizGeneration
    for position in 0..<5 {
      guard let word = session.quizOption(position) else { throw IOSVaultFailure.native }
      let choice = button(word, filled: false, minimumHeight: 58, quizChoice: true) {
        self.mutate {
          guard !self.quizBusy else { return }
          // Verification and attempt accounting precede presentation feedback.
          try session.chooseQuiz(generation: generation, position: position)
          self.showQuizFeedback(position: position, sourceGeneration: generation)
        }
      }
      choice.accessibilityIdentifier = "vault.native.recovery.quiz_option_\(position + 1)"
      column.addArrangedSubview(choice)
      column.setCustomSpacing(position == 4 ? 20 : 8, after: choice)
    }
    let tries = IOSNativeTextLabel(role: IOSVaultFoundation.headline)
    tries.accessibilityIdentifier = "vault.native.recovery.quiz_tries"
    tries.text = IOSNativeCopy.backupQuizTries(session.quizTriesLeft)
    tries.textAlignment = .center
    tries.textColor = IOSRecoveryStyle.secondary
    column.addArrangedSubview(tries)
    if session.quizWrong {
      UIAccessibility.post(notification: .announcement, argument: tries.text)
    }
    return title
  }

  private func submitRecovery() throws {
    guard !commitBusy else { return }
    showingPasscodeDraftWords = false
    showCommitBusy()
    idle.endSecret(owner: secretWakeOwner)
    try submission?.submit(accepted: { [weak self] in
      guard let self, self.mode == .create else { return }
      self.publicSaveAccepted?()
    }) { self.finish($0) }
    if !closed, mode == .create, publicSetupTransition != nil,
       submission?.ownsAcceptedWork == true, !showingPasscodeDraftWords {
      handoffBackup(.saving)
    } else if !closed { try render() }
  }

  private func showCommitBusy() {
    guard !commitBusy else { return }
    commitResultLayout = usesNativeResultLayout
    commitBusy = true
    func disable(_ node: UIView) {
      if let word = node as? IOSSecretWordCell {
        word.cover()
        word.layer.displayIfNeeded()
      }
      (node as? UIControl)?.isEnabled = false
      (node as? UIScrollView)?.isScrollEnabled = false
      node.subviews.forEach(disable)
    }
    disable(view)
    (primary as? IOSRecoveryButton)?.showCommitActivity()
    UIAccessibility.post(notification: .announcement, argument: IOSNativeCopy.protectingVault)
  }
  private func addWordCard(_ session: IOSRecoverySession, notice: UIView, title: String?) {
    columnBottom.constant = -16
    column.addArrangedSubview(notice)
    column.setCustomSpacing(20, after: notice)
    if displayIsSafe() { voiceOverNotice.announceIfNeeded() }
    column.addArrangedSubview(IOSSeedPhraseCard(title: title,
      cells: (0..<24).map { IOSRecoveryWordView(session, $0, inPhraseCard: true) }))
  }

  private func addSeedPhraseReveal(_ session: IOSRecoverySession) -> UILabel {
    columnBottom.constant = -16
    let intro = IOSSeedPhraseIntro(title: IOSNativeCopy.setupPhraseTitle,
      body: IOSNativeCopy.setupPhrasePaper, setupBackup: true)
    intro.titleLabel.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryScreen
    column.addArrangedSubview(intro)
    column.setCustomSpacing(20, after: intro)
    if committer.setupBiometricNotice != nil {
      let reminder = IOSNativeDashedNotice(text: IOSNativeCopy.backupBiometricReminder, icon: .warning)
      column.addArrangedSubview(reminder)
      column.setCustomSpacing(16, after: reminder)
    }
    if setupWordsRevealed && displayIsSafe() { voiceOverNotice.announceIfNeeded() }
    let cells: [UIView] = (0..<24).map { position in
      let cell = IOSRecoveryWordView(session, position, inPhraseCard: true, readOnlyPhrase: true)
      cell.cover()
      if setupWordsRevealed { cell.revealWhenAttached() }
      return cell
    }
    let card = IOSSeedPhraseCard(title: nil, cells: cells, readOnlyPhrase: true)
    column.addArrangedSubview(card)
    column.setCustomSpacing(16, after: card)
    column.addArrangedSubview(IOSNativeDashedNotice())
    return intro.titleLabel
  }

  private func configureBackupColumnWidth(_ enabled: Bool) {
    if enabled {
      NSLayoutConstraint.deactivate([columnLeading, columnTrailing, columnWidth])
      if backupColumnWidth.isEmpty {
        let preferred = column.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -48)
        preferred.priority = .defaultHigh
        backupColumnWidth = [
          scroll.contentLayoutGuide.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
          column.centerXAnchor.constraint(equalTo: scroll.contentLayoutGuide.centerXAnchor),
          column.widthAnchor.constraint(lessThanOrEqualToConstant: 520),
          column.widthAnchor.constraint(lessThanOrEqualTo: scroll.frameLayoutGuide.widthAnchor, constant: -48),
          preferred,
        ]
      }
      NSLayoutConstraint.activate(backupColumnWidth)
    } else {
      NSLayoutConstraint.deactivate(backupColumnWidth)
      NSLayoutConstraint.activate([columnLeading, columnTrailing, columnWidth])
    }
  }

  private func wordGrid(_ cells: [UIView]) -> IOSSecretWordGrid {
    if !cells.isEmpty, displayIsSafe() { voiceOverNotice.announceIfNeeded() }
    return IOSSecretWordGrid(cells)
  }

  private func refreshInput(postFocus: Bool = true) throws {
    guard let session, !closed else { return }
    if session.readyForConfirmation {
      try render(postFocus: postFocus); scroll.setContentOffset(.zero, animated: false); return
    }
    suggestionRow?.isHidden = false
    wordInputRing?.layer.borderColor = IOSRecoveryStyle.heading.resolvedColor(with: traitCollection).cgColor
    if let position = try session.inputPosition() {
      inputTitle?.text = String(position + 1)
      (prefixInput as? IOSRecoveryTextField)?.wordPosition = position + 1
      prefixInput?.accessibilityHint = IOSNativeCopy.restoreWordPosition(position + 1)
      previousWord?.isHidden = session.selectedCount == 0
      viewEntered?.isHidden = session.selectedCount == 0
      restoreProgress?.update(fraction: IOSNativeSetupProgress.backupFraction(session.selectedCount),
        detail: IOSNativeCopy.wordEntryProgress(count: session.selectedCount, next: position + 1))
      (primary as? IOSRecoveryButton)?.updateTitle(IOSNativeCopy.recoveryContinue, chevron: false)
    }
    clear(matches)
    (prefixInput as? IOSRecoveryTextField)?.refreshPreview()
    let candidates = try session.candidates()
    for index in candidates.prefix(5) {
      let suggestion = IOSRecoverySuggestionButton(title: session.dictionary[index], unique: candidates.count == 1, inWordCard: true)
      suggestion.addAction(UIAction { [weak self, weak suggestion] _ in
        guard let self, let suggestion, !self.closed, let matches = self.matches,
              suggestion.isDescendant(of: matches) else { return }
        self.mutate { try self.acceptWord(index, in: session, announceEntry: true) }
      }, for: .touchUpInside)
      matches?.addArrangedSubview(suggestion)
    }
    suggestionRow?.isHidden = candidates.isEmpty
    primary?.isHidden = !candidates.isEmpty
    previousWord?.isHidden = !candidates.isEmpty || session.selectedCount == 0
    primaryLeading?.constant = session.selectedCount > 0 ? 86 : 24
    let exact = prefixInput?.text.map { session.dictionary.contains($0) } ?? false
    primary?.isEnabled = candidates.count == 1 || exact
    keepRecoveryControlVisible(animated: false)
  }

  private func keyboardFrameChanged(_ notification: Notification, hiding: Bool = false) {
    let userInfo = notification.userInfo ?? [:]
    let frame = hiding ? nil : (userInfo[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
    let duration = (userInfo[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? 0
    let curve = (userInfo[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.uintValue ?? 0
    applyKeyboardFrame(frame, duration: duration,
      options: UIView.AnimationOptions(rawValue: curve << 16))
  }

  private func applyKeyboardFrame(_ frame: CGRect?, duration: TimeInterval,
                                  options: UIView.AnimationOptions) {
    guard !closed else { return }
    view.layoutIfNeeded()
    let keyboard = frame.map { view.convert($0, from: nil) }
    keyboardTopInView = keyboard.flatMap { $0.minY < view.bounds.maxY ? $0.minY : nil }
    updatePrimaryBottom()
    let updates = {
      self.view.layoutIfNeeded()
      let overlap = keyboard.map { max(0, self.scroll.frame.maxY - $0.minY) } ?? 0
      self.scroll.contentInset.bottom = overlap
      self.scroll.verticalScrollIndicatorInsets.bottom = overlap
      self.keepRecoveryControlVisible(animated: false)
      self.view.layoutIfNeeded()
    }
    if duration > 0 {
      UIView.animate(withDuration: duration, delay: 0, options: options, animations: updates)
    } else {
      updates()
    }
  }

  private func keepRecoveryControlVisible(animated: Bool) {
    guard !closed else { return }
    let target: UIView?
    if session?.phase == .confirming, primary?.isEnabled == true { target = primary }
    else if prefixInput?.isEnabled == true { target = prefixInput }
    else if primary?.isEnabled == true { target = primary }
    else { target = prefixInput ?? primary }
    guard let target else { return }
    view.layoutIfNeeded()
    // A pinned dock action is outside this scroll view; scrolling to its
    // converted rect moves unrelated content without exposing the action.
    guard target.isDescendant(of: scroll) else { return }
    var rect = target.convert(target.bounds, to: scroll)
    rect = rect.insetBy(dx: 0, dy: -16)
    scroll.scrollRectToVisible(rect, animated: animated)
  }

  private func finish(_ result: Result<Void, IOSVaultFailure>) {
    guard !closed else { return }
    closed = true
    commitBusy = false
    setupReadyForRecovery = false
    showingPasscodeDraftWords = false
    shield.isHidden = false
    column.accessibilityElementsHidden = true
    // Public Lock can retire the admitted owner before any native view loads.
    // In that state no view bindings exist; custody cleanup still runs below.
    if isViewLoaded { clearColumn() }
    idle.endSecret(owner: secretWakeOwner)
    observers.forEach(NotificationCenter.default.removeObserver); observers.removeAll()
    let complete: (Result<Void, IOSVaultFailure>) -> Void = { cleanup in
      let published = self.submission?.completedPublication == true
      self.session = nil; self.submission = nil
      if case .success = cleanup { self.finishResult = published ? .success(()) : result }
      else { self.cleanupFailure(); self.finishResult = .failure(.storage) }
      self.completeIfReady()
    }
    if let submission { submission.cancel(completion: complete) }
    else {
      committer.cancelSetup { cleanup in
        let erased = self.session?.close() ?? .success(())
        if case .success = erased { complete(cleanup) }
        else { complete(.failure(.storage)) }
      }
    }
  }

  private func configurePasscodeBack(for submission: IOSRecoverySubmission) {
    submission.setPasscodeBackHandler { [weak self, weak submission] in
      guard let self, self.submission === submission, !self.closed,
            self.session?.phase == .committing else { return }
      guard self.displayIsSafe() else {
        self.finish(.failure(self.captureFailure))
        return
      }
      self.showingPasscodeDraftWords = true
      self.commitBusy = false
      self.idle.beginSecret(owner: self.secretWakeOwner)
      self.mutate {
        try self.render()
        self.scroll.setContentOffset(.zero, animated: false)
      }
    }
  }
  private func completeIfReady() {
    guard let result = finishResult, completion != nil else { return }
    if setupChoiceHandoff { return }
    if disappearanceStarted && !disappeared { return }
    if disappeared || presentingViewController == nil {
      let callback = completion; completion = nil
      let cover = returnCover; returnCover = nil
      callback?(result)
      IOSNativeReturnMotion.revealFlutter(behind: cover)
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
      else if let presenter = self.presentingViewController {
        if self.returnCover == nil { self.returnCover = IOSNativeReturnMotion.install(over: self) }
        // Dismiss recovery and its already-concealed PIN child together. A
        // child-only dismissal would reveal the intermediate recovery view.
        presenter.dismiss(animated: false) {
          IOSNativeReturnMotion.revealFlutter(behind: self.returnCover)
          self.returnCover = nil
          self.disappeared = true
          self.completeIfReady()
        }
      } else { self.completeIfReady() }
    }
  }
  private func mutate(_ action: () throws -> Void) {
    guard !closed, !commitBusy else { return }
    do { try session?.requireLive(); try action() }
    catch { finish(.failure(error as? IOSVaultFailure ?? .native)) }
  }
  private func postScreenFocus(_ target: UIView) {
    DispatchQueue.main.async { [weak self, weak target] in
      guard let self, let target, !self.closed, !self.commitBusy, let session = self.session,
            session.phase != .closed,
            self.viewIfLoaded?.window != nil, target.isDescendant(of: self.view), self.displayIsSafe()
      else { return }
      #if DEBUG
      if let testScreenFocus = self.testScreenFocus { testScreenFocus(target); return }
      #endif
      UIAccessibility.post(notification: .screenChanged, argument: target)
    }
  }
  private func clearColumn() {
    scroll.isScrollEnabled = true
    let enteredAccessibilityToRestore = enteredAccessibility
    enteredAccessibility.removeAll()
    presentationGeneration += 1
    quizFeedback?.cancel(); quizFeedback = nil; quizBusy = false
    quizSwap?.stopAnimation(true); quizSwap = nil
    enteredWords?.accessibilityElementsHidden = true
    enteredWords?.removeFromSuperview(); enteredWords = nil
    enteredPanelHeight = nil
    cancelRestoreMotion()
    wordInputRing = nil
    wordStack = nil; previousWord?.removeFromSuperview(); previousWord = nil; viewEntered = nil
    entryAppearance.conceal()
    column.layer.removeAllAnimations(); column.alpha = 1; column.transform = .identity
    columnBottom.constant = -32
    columnTop.constant = 16; backupStatusPresentation = false
    centeredStatus = nil
    updatingPrefixInput = true
    clear(matches)
    (prefixInput as? IOSRecoveryTextField)?.concealPreview()
    prefixInput?.text = ""
    prefixInput?.resignFirstResponder()
    prefixInput = nil
    keyboardTopInView = nil
    scroll.contentInset.bottom = 0
    scroll.verticalScrollIndicatorInsets.bottom = 0
    updatingPrefixInput = false
    closeControl?.removeFromSuperview(); closeControl = nil
    primary?.removeFromSuperview()
    primaryBottom?.isActive = false
    primaryBottom = nil
    primaryLeading?.isActive = false; primaryLeading = nil
    scrollBottom.isActive = false
    scrollBottom = scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
    scrollBottom.isActive = true
    entryHeader?.accessibilityElementsHidden = true
    entryHeader?.removeFromSuperview(); entryHeader = nil
    scrollTop.isActive = false
    scrollTop = scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor)
    scrollTop.isActive = true
    scroll.accessibilityElements = nil
    clear(column)
    enteredAccessibilityToRestore.forEach { $0.0.accessibilityElementsHidden = $0.1 }
    inputTitle = nil; restoreProgress = nil; inputError = nil; matches = nil
    suggestionRow?.removeFromSuperview(); suggestionRow = nil; primary = nil
  }
  private func clear(_ stack: UIStackView?) { stack?.arrangedSubviews.forEach { stack?.removeArrangedSubview($0); $0.removeFromSuperview() } }
  private func stack() -> UIStackView { let stack = UIStackView(); stack.axis = .vertical; stack.spacing = 4; return stack }
  @discardableResult
  private func addText(_ text: String, size: CGFloat = 16, weight: String = "Regular") -> UILabel {
    let label = makeText(text, size: size, weight: weight)
    column.addArrangedSubview(label)
    return label
  }
  private func makeText(_ text: String, size: CGFloat, weight: String) -> UILabel {
    let label = IOSNativeTextLabel(size: size, weight: weight,
      lineHeight: size == 28 ? 32 : 22)
    label.text = text
    label.font = IOSRecoveryStyle.font(size, weight)
    label.textColor = size == 28 ? IOSRecoveryStyle.heading : IOSRecoveryStyle.body
    label.adjustsFontForContentSizeCategory = true
    if size == 28 { label.accessibilityTraits.insert(.header) }
    return label
  }
  @discardableResult
  private func addButton(
    _ title: String,
    filled: Bool,
    identifier: String? = nil,
    action: @escaping () -> Void
  ) -> UIButton {
    let value = button(title, filled: filled, action: action)
    value.accessibilityIdentifier = identifier
    column.addArrangedSubview(value)
    return value
  }
  private func addSetupHeading(_ title: String) -> UILabel {
    _ = addTaskHeading("")
    let label = IOSNativeTitleLabel(size: 28); label.text = title
    label.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryScreen
    column.addArrangedSubview(label)
    return label
  }
  private func addCenteredStatus(_ title: String, body: String, icon: IOSVaultIcon = IOSVaultIcon.lock,
                                 backupPresentation: Bool = false, backupProgress: CGFloat? = nil) -> UILabel {
    if let backupProgress { _ = addBackupProgressBar(fraction: backupProgress) }
    else { _ = addTaskHeading("") }
    let separatesBadgeFromText = backupPresentation && !usesNativeResultLayout
    backupStatusPresentation = separatesBadgeFromText
    if separatesBadgeFromText { columnTop.constant = 0; columnBottom.constant = 0 }
    let status = IOSNativeStatusContent(title: title, body: body, icon: icon,
      backupPresentation: backupPresentation, separatesBadgeFromText: separatesBadgeFromText)
    centeredStatus = status
    column.addArrangedSubview(status)
    let height = status.heightAnchor.constraint(greaterThanOrEqualTo: scroll.frameLayoutGuide.heightAnchor, constant: separatesBadgeFromText ? 0 : -48)
    height.priority = .defaultHigh; height.isActive = true
    status.titleLabel.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryScreen
    return status.titleLabel
  }
  private func addTaskHeading(_ title: String) -> UILabel {
    let row = IOSSecretWordHeader(title: title, closeLabel: IOSNativeCopy.cancel) { [weak self] in
      guard let self, !self.commitBusy else { return }
      self.close()
    }
    let header = stack(); header.translatesAutoresizingMaskIntoConstraints = false
    header.addArrangedSubview(row)
    header.accessibilityElementsHidden = column.accessibilityElementsHidden
    entryHeader = header
    view.insertSubview(header, belowSubview: shield)
    scrollTop.isActive = false
    scrollTop = scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 4)
    NSLayoutConstraint.activate([
      header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      header.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
      header.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16), scrollTop,
    ])
    closeControl = row.closeButton
    row.closeButton.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryCancel
    row.titleLabel.accessibilityIdentifier = title.isEmpty ? nil : IOSNativeAccessibilityID.recoveryScreen
    row.titleLabel.isAccessibilityElement = !title.isEmpty
    return row.titleLabel
  }
  private func addBackupProgressBar(fraction: CGFloat = 0.08) -> IOSNativeSetupProgress {
    addRecoveryProgressBar(step: .backup, fraction: fraction)
  }

  private func addRecoveryProgressBar(step: IOSNativeSetupProgress.Step, fraction: CGFloat) -> IOSNativeSetupProgress {
    let progress = IOSNativeSetupProgress(step: step)
    progress.update(fraction: fraction)
    _ = addRecoveryBar("", backLabel: IOSNativeCopy.walletPINBack, progress: progress) {
      [weak self] in self?.close()
    }
    return progress
  }

  private func addRecoveryBar(_ title: String, backLabel: String? = nil,
                              progress: IOSNativeSetupProgress? = nil,
                              identifier: String = IOSNativeAccessibilityID.recoveryCancel,
                              action: @escaping () -> Void) -> UILabel {
    let bar = IOSRecoveryTitleBar(title: title, actionLabel: backLabel ?? IOSNativeCopy.cancel,
      leading: backLabel != nil, progress: progress) { [weak self] in
        guard let self, !self.commitBusy else { return }
        action()
      }
    bar.translatesAutoresizingMaskIntoConstraints = false
    bar.accessibilityElementsHidden = column.accessibilityElementsHidden
    bar.control.accessibilityIdentifier = identifier
    bar.titleLabel.accessibilityIdentifier = title.isEmpty ? nil : IOSNativeAccessibilityID.recoveryScreen
    view.insertSubview(bar, belowSubview: shield)
    entryHeader = bar
    closeControl = bar.control
    scrollTop.isActive = false
    scrollTop = scroll.topAnchor.constraint(equalTo: bar.bottomAnchor)
    NSLayoutConstraint.activate([
      bar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      bar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
      bar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
      scrollTop,
    ])
    return bar.titleLabel
  }

  private func addPinnedPrimary(_ title: String, minimumHeight: CGFloat? = nil, action: @escaping () -> Void) -> UIButton {
    let value = IOSRecoveryButton(title: title, filled: true)
    if !usesNativeResultLayout { value.useTypography(IOSVaultFoundation.headline) }
    value.heightAnchor.constraint(greaterThanOrEqualToConstant: minimumHeight ?? (usesNativeResultLayout ? 56 : 54)).isActive = true
    value.addAction(UIAction { [weak self, weak value] _ in
      guard let self, let value, !self.closed, !self.commitBusy, value.isEnabled,
            self.primary === value else { return }
      action()
    }, for: .touchUpInside)
    value.translatesAutoresizingMaskIntoConstraints = false
    value.accessibilityElementsHidden = column.accessibilityElementsHidden
    view.insertSubview(value, belowSubview: shield)
    primary = value
    scrollBottom.isActive = false
    let contentGap: CGFloat = session?.phase == .revealing ? 0 : backupStatusPresentation ? -4 : -16
    scrollBottom = scroll.bottomAnchor.constraint(equalTo: value.topAnchor, constant: contentGap)
    let bottomInset: CGFloat = usesNativeResultLayout ? 16 : max(16 - view.safeAreaInsets.bottom, 0)
    let bottom = value.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -bottomInset)
    primaryBottom = bottom
    let side: CGFloat = usesNativeResultLayout ? 16 : 24
    let cappedBackup = mode == .create && session?.phase == .revealing
    let leading = cappedBackup
      ? value.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: side)
      : value.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: side)
    primaryLeading = leading
    if cappedBackup {
      let preferred = value.widthAnchor.constraint(equalTo: view.safeAreaLayoutGuide.widthAnchor, constant: -48)
      preferred.priority = .defaultHigh
      NSLayoutConstraint.activate([leading,
        value.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -side),
        value.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
        value.widthAnchor.constraint(lessThanOrEqualToConstant: 520), preferred, bottom, scrollBottom])
    } else {
      NSLayoutConstraint.activate([leading,
        value.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -side),
        bottom, scrollBottom])
    }
    return value
  }
  private func button(_ title: String, filled: Bool, outlined: Bool = false, minimumHeight: CGFloat? = nil, quizChoice: Bool = false,
                      action: @escaping () -> Void) -> UIButton {
    let button = IOSRecoveryButton(title: title, filled: filled, outlined: outlined, quizChoice: quizChoice)
    if !usesNativeResultLayout {
      button.useTypography(quizChoice ? IOSVaultFoundation.TypeRole(size: 19, lineHeight: 24, weight: .semibold, tracking: -0.2, tabular: false)
        : filled ? IOSVaultFoundation.headline : IOSVaultFoundation.word)
    }
    button.heightAnchor.constraint(greaterThanOrEqualToConstant: minimumHeight ?? (filled ? (usesNativeResultLayout ? 56 : 54) : outlined ? 50 : 48)).isActive = true
    button.addAction(UIAction { [weak self, weak button] _ in
      guard let self, let button, !self.closed, button.isEnabled, button.isDescendant(of: self.view) else { return }
      action()
    }, for: .touchUpInside)
    return button
  }
}

private final class IOSRecoveryEnteredCover: UIView {
  var dismissAction: (() -> Void)?
  override func accessibilityPerformEscape() -> Bool { dismissAction?(); return true }
}

final class IOSRecoveryInputErrorView: UIStackView {
  static var message: String { IOSNativeCopy.fullWordOrSuggestion }
  let iconView = UIImageView()
  let messageLabel: IOSNativeTextLabel

  init(restore: Bool = false) {
    messageLabel = IOSNativeTextLabel(size: restore ? 16 : 14, weight: "Medium", lineHeight: restore ? 24 : 20)
    super.init(frame: .zero)
    axis = .horizontal
    alignment = .firstBaseline
    spacing = 6
    isHidden = true
    isAccessibilityElement = true
    accessibilityLabel = Self.message
    accessibilityTraits = .staticText
    accessibilityIdentifier = "recovery-word-input-error"

    let errorColor = restore ? IOSRecoveryStyle.recoveryDanger : IOSRecoveryStyle.error
    iconView.image = IOSVaultIcon.warning.image
    iconView.tintColor = errorColor
    iconView.contentMode = .scaleAspectFit
    iconView.isAccessibilityElement = false
    iconView.accessibilityElementsHidden = true
    iconView.setContentHuggingPriority(.required, for: .horizontal)
    iconView.widthAnchor.constraint(equalToConstant: 16).isActive = true
    iconView.heightAnchor.constraint(equalToConstant: 16).isActive = true

    messageLabel.text = Self.message
    messageLabel.numberOfLines = 0
    messageLabel.textColor = errorColor
    messageLabel.adjustsFontForContentSizeCategory = true
    messageLabel.isAccessibilityElement = false

    addArrangedSubview(iconView)
    addArrangedSubview(messageLabel)
  }

  required init(coder: NSCoder) { fatalError("State restoration is unavailable") }

  func show() {
    isHidden = false
    UIAccessibility.post(notification: .announcement, argument: Self.message)
  }

  func hide() { isHidden = true }
}

final class IOSRecoveryTitleBar: UIStackView {
  let titleLabel = IOSNativeTextLabel(size: 18, weight: "SemiBold", lineHeight: 26, tracking: -0.24)
  let control = UIButton(type: .custom)

  init(title: String, actionLabel: String, leading: Bool,
       progress: IOSNativeSetupProgress? = nil, action: @escaping () -> Void) {
    super.init(frame: .zero)
    axis = .horizontal; spacing = 8; alignment = .center
    titleLabel.text = title
    titleLabel.textColor = IOSRecoveryStyle.heading
    titleLabel.textAlignment = .center
    titleLabel.numberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping
    titleLabel.accessibilityTraits.insert(.header)
    titleLabel.accessibilityLabel = title
    control.setImage((leading ? IOSVaultIcon.back : .close).image, for: .normal)
    control.tintColor = IOSRecoveryStyle.heading
    control.imageView?.contentMode = .scaleAspectFit
    control.imageView?.widthAnchor.constraint(equalToConstant: leading ? 24 : 20).isActive = true
    control.imageView?.heightAnchor.constraint(equalToConstant: leading ? 24 : 20).isActive = true
    control.accessibilityLabel = actionLabel
    control.addAction(UIAction { [weak self] _ in
      guard self?.superview != nil else { return }
      action()
    }, for: .touchUpInside)
    let balance = UIView()
    balance.widthAnchor.constraint(equalToConstant: 48).isActive = true
    control.widthAnchor.constraint(equalToConstant: 48).isActive = true
    control.heightAnchor.constraint(equalToConstant: 48).isActive = true
    control.transform = CGAffineTransform(translationX: leading ? -2 : 2, y: 0)
    var chrome = UIButton.Configuration.plain()
    chrome.background.backgroundColor = IOSRecoveryStyle.base
    chrome.background.cornerRadius = 20
    chrome.background.backgroundInsets = NSDirectionalEdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4)
    chrome.image = (leading ? IOSVaultIcon.back : .close).image
    chrome.baseForegroundColor = IOSRecoveryStyle.heading
    control.configuration = chrome
    control.layer.shadowColor = UIColor.black.cgColor; control.layer.shadowOpacity = traitCollection.userInterfaceStyle == .dark ? 0 : 0.08
    control.layer.shadowRadius = 2; control.layer.shadowOffset = CGSize(width: 0, height: 1)
    control.configurationUpdateHandler = { button in
      var value = button.configuration
      value?.background.backgroundColor = button.isHighlighted ? IOSRecoveryStyle.disabledFill : IOSRecoveryStyle.base
      button.configuration = value
    }
    heightAnchor.constraint(greaterThanOrEqualToConstant: progress == nil ? 74 : 52).isActive = true
    [leading ? control : balance, progress as UIView? ?? titleLabel,
     leading ? balance : control].forEach(addArrangedSubview)
    if progress == nil {
      heightAnchor.constraint(greaterThanOrEqualTo: titleLabel.heightAnchor, constant: 24).isActive = true
    }
  }

  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    control.layer.shadowOpacity = traitCollection.userInterfaceStyle == .dark ? 0 : 0.08
  }

  required init(coder: NSCoder) { fatalError("State restoration is unavailable") }
}

// BEGIN generated setup progress
enum SetupProgressModel {
  static let segmentCount = 3
  static let lockIndex = 1
  static let backupIndex = 2
  static let unlockMethod: CGFloat = 0.25
  static let setPin: CGFloat = 0.5
  static let confirmPin: CGFloat = 0.75
  static let setPassword: CGFloat = 0.6
  static let biometrics: CGFloat = 1.0
}
// END generated setup progress

final class IOSNativeSetupProgress: UIView {
  enum Step {
    case lock, backup

    var index: Int {
      switch self {
      case .lock: return SetupProgressModel.lockIndex
      case .backup: return SetupProgressModel.backupIndex
      }
    }

    var name: String {
      switch self {
      case .lock: return IOSNativeCopy.setupLockStep
      case .backup: return IOSNativeCopy.setupBackupStep
      }
    }
  }

  private let count: Int
  private static let track = IOSVaultFoundation.color(
    light: IOSVaultFoundation.Light.hairline, dark: IOSVaultFoundation.Dark.hairline)
  private static let ink = IOSVaultFoundation.color(
    light: IOSVaultFoundation.Light.ink, dark: IOSVaultFoundation.Dark.ink)
  private let step: Step
  private(set) var fraction: CGFloat = 0

  override var intrinsicContentSize: CGSize { CGSize(width: 148, height: 44) }

  init(step: Step) {
    self.step = step
    count = SetupProgressModel.segmentCount
    super.init(frame: .zero)
    backgroundColor = .clear
    contentMode = .redraw
    isAccessibilityElement = true
    accessibilityIdentifier = "vault.native.setup.progress"
    accessibilityLabel = IOSNativeCopy.setupProgress(step: step.index + 1, count: count, name: step.name)
  }

  required init?(coder: NSCoder) { nil }

  static func backupFraction(_ count: Int) -> CGFloat { 0.08 + 0.92 * CGFloat(count) / 24 }

  func update(fraction: CGFloat, detail: String? = nil) {
    if accessibilityValue != detail { accessibilityValue = detail }
    let clamped = max(0, min(fraction, 1))
    guard self.fraction != clamped else { return }
    self.fraction = clamped
    setNeedsDisplay()
  }

  override func draw(_ rect: CGRect) {
    let width = min(bounds.width, 148)
    let segment = (width - 4 * CGFloat(count - 1)) / CGFloat(count)
    guard let context = UIGraphicsGetCurrentContext(), segment > 0 else { return }
    let start = bounds.midX - width / 2
    for index in 0..<count {
      let frame = CGRect(x: start + CGFloat(index) * (segment + 4),
                         y: bounds.midY - 2, width: segment, height: 4)
      let pill = UIBezierPath(roundedRect: frame, cornerRadius: 2)
      Self.track.resolvedColor(with: traitCollection).setFill()
      pill.fill()
      let fill = index < step.index ? 1 : (index == step.index ? fraction : 0)
      if fill > 0 {
        context.saveGState()
        pill.addClip()
        Self.ink.resolvedColor(with: traitCollection).setFill()
        context.fill(CGRect(x: frame.minX, y: frame.minY, width: segment * fill, height: frame.height))
        context.restoreGState()
      }
    }
  }
}

final class IOSNativeDashedNotice: UIView {
  private let outline = IOSVaultFoundation.color(
    light: IOSVaultFoundation.Light.surfacePressed, dark: IOSVaultFoundation.Dark.surfacePressed)

  init(text: String = IOSNativeCopy.setupPhraseNotice, icon: IOSVaultIcon = IOSVaultIcon.shield,
       tint: UIColor? = nil, identifier: String? = "vault.native.setup.phrase_notice",
       compact: Bool = false) {
    super.init(frame: .zero)
    backgroundColor = .clear
    contentMode = .redraw
    accessibilityIdentifier = identifier
    let callout = IOSVaultFoundation.callout
    let label = IOSNativeTextLabel(role: IOSVaultFoundation.TypeRole(
      size: callout.size, lineHeight: callout.lineHeight, weight: .semibold,
      tracking: callout.tracking, tabular: callout.tabular))
    label.text = text
    label.textColor = IOSRecoveryStyle.secondary
    label.textAlignment = .center
    let shield = UIImageView(image: icon.image)
    shield.tintColor = tint ?? IOSVaultFoundation.color(
      light: IOSVaultFoundation.Light.accent, dark: IOSVaultFoundation.Dark.accent)
    shield.contentMode = .scaleAspectFit
    let badge = UIView()
    badge.backgroundColor = IOSRecoveryStyle.ground
    badge.accessibilityElementsHidden = true
    badge.addSubview(shield)
    addSubview(label)
    addSubview(badge)
    [label, badge, shield].forEach { $0.translatesAutoresizingMaskIntoConstraints = false }
    NSLayoutConstraint.activate([
      label.topAnchor.constraint(equalTo: topAnchor, constant: compact ? 20 : 36),
      label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 22),
      label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -22),
      label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: compact ? -8 : -16),
      badge.centerXAnchor.constraint(equalTo: centerXAnchor),
      badge.topAnchor.constraint(equalTo: topAnchor),
      badge.widthAnchor.constraint(equalToConstant: 44),
      badge.heightAnchor.constraint(equalToConstant: compact ? 20 : 28),
      shield.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
      shield.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
      shield.widthAnchor.constraint(equalToConstant: compact ? 20 : 28),
      shield.heightAnchor.constraint(equalToConstant: compact ? 20 : 28),
    ])
  }

  required init?(coder: NSCoder) { nil }

  override func draw(_ rect: CGRect) {
    let frame = bounds.insetBy(dx: 1, dy: 1)
    let card = UIBezierPath(
      roundedRect: CGRect(x: frame.minX, y: 14, width: frame.width, height: frame.maxY - 14),
      cornerRadius: 24)
    card.lineWidth = 2
    card.setLineDash([5, 7], count: 2, phase: 0)
    outline.resolvedColor(with: traitCollection).setStroke()
    card.stroke()
  }
}

final class IOSSeedPhraseCard: UIStackView {

  init(title: String?, cells: [UIView], readOnlyPhrase: Bool = false) {
    super.init(frame: .zero)
    let usesFoundation = readOnlyPhrase
    axis = .vertical; spacing = usesFoundation ? 8 : 24
    isLayoutMarginsRelativeArrangement = true
    directionalLayoutMargins = NSDirectionalEdgeInsets(
      top: usesFoundation ? 12 : 32, leading: usesFoundation ? 12 : 24,
      bottom: usesFoundation ? 8 : 32, trailing: usesFoundation ? 12 : 24)
    backgroundColor = usesFoundation ? IOSVaultFoundation.color(
      light: IOSVaultFoundation.Light.darkCard, dark: IOSVaultFoundation.Dark.darkCard) : IOSRecoveryStyle.phraseCard
    layer.cornerRadius = usesFoundation ? 28 : 32
    layer.cornerCurve = .continuous
    if title != nil || readOnlyPhrase {
      let heading = usesFoundation ? IOSNativeTextLabel(role: IOSVaultFoundation.TypeRole(size: 16, lineHeight: 21, weight: .semibold, tracking: -0.31, tabular: true))
        : IOSNativeTextLabel(size: 18, weight: "SemiBold", lineHeight: 26, tracking: -0.24)
      heading.text = title ?? IOSNativeCopy.recoveryCardRange
      let onCard = IOSVaultFoundation.color(light: IOSVaultFoundation.Light.onDarkCard, dark: IOSVaultFoundation.Dark.onDarkCard)
      heading.textColor = usesFoundation ? onCard.withAlphaComponent(0.6) : IOSRecoveryStyle.phraseWord
      heading.numberOfLines = 0; heading.lineBreakMode = .byWordWrapping
      heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      heading.accessibilityTraits.insert(.header)
      let row = UIStackView(arrangedSubviews: [heading]); row.axis = .horizontal; row.spacing = 12
      row.alignment = .center
      row.isLayoutMarginsRelativeArrangement = true
      row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: usesFoundation ? 5 : 0, bottom: 0, trailing: 0)
      addArrangedSubview(row)
      if !readOnlyPhrase { heightAnchor.constraint(greaterThanOrEqualToConstant: 488).isActive = true }
    }
    addArrangedSubview(IOSSecretWordGrid(cells, inPhraseCard: true, readOnlyPhrase: readOnlyPhrase))
  }

  required init(coder: NSCoder) { fatalError("State restoration is unavailable") }

}

final class IOSSeedPhraseIntro: UIStackView {
  let titleLabel: IOSNativeTitleLabel

  init(title heading: String = IOSNativeCopy.phraseTitle, body: String?, setupBackup: Bool = false) {
    titleLabel = IOSNativeTitleLabel(role: setupBackup ? IOSVaultFoundation.title : IOSVaultFoundation.title2)
    super.init(frame: .zero)
    axis = .vertical
    alignment = .fill
    spacing = setupBackup ? 10 : 8
    titleLabel.text = heading
    titleLabel.textAlignment = .center
    addArrangedSubview(titleLabel)
    guard let body else { return }
    let detail = IOSNativeTextLabel(role: IOSVaultFoundation.body)
    detail.text = body
    detail.textColor = IOSRecoveryStyle.body
    detail.textAlignment = .center
    detail.numberOfLines = 0
    addArrangedSubview(detail)
  }

  required init(coder: NSCoder) { fatalError("State restoration is unavailable") }
}

final class IOSSecretWordHeader: UIStackView {
  let titleLabel = IOSNativeTitleLabel(size: 24)
  let closeButton = UIButton(type: .custom)
  init(title: String, closeLabel: String, close: @escaping () -> Void) {
    super.init(frame: .zero)
    axis = .horizontal; spacing = 8; alignment = .center
    titleLabel.text = title; titleLabel.numberOfLines = 0
    titleLabel.font = IOSRecoveryStyle.serif(24)
    titleLabel.textAlignment = .center
    titleLabel.textColor = IOSRecoveryStyle.heading
    titleLabel.accessibilityTraits.insert(.header)
    IOSRecoveryStyle.configureCloseButton(closeButton)
    closeButton.accessibilityLabel = closeLabel
    closeButton.addAction(UIAction { _ in close() }, for: .touchUpInside)
    closeButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
    closeButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
    let balance = UIView()
    balance.widthAnchor.constraint(equalToConstant: 44).isActive = true
    addArrangedSubview(balance); addArrangedSubview(titleLabel); addArrangedSubview(closeButton)
    heightAnchor.constraint(greaterThanOrEqualToConstant: 56).isActive = true
  }
  required init(coder: NSCoder) { fatalError("State restoration is unavailable") }

  override func layoutSubviews() {
    super.layoutSubviews()
    closeButton.layer.cornerRadius = closeButton.bounds.height / 2
  }
}

class IOSPrivateTextField: UITextField {
  // UIKit delivers this callback after recognition. Dropping the result only
  // prevents recognized text from being inserted; it does not stop recording.
  override func insertDictationResult(_ dictationResult: [UIDictationPhrase]) {}
}

private final class IOSRecoveryTextField: IOSPrivateTextField, UITextFieldDelegate {
  var submitWord: (() -> Void)?
  var emptyDelete: (() -> Void)?
  override func deleteBackward() {
    if text?.isEmpty != false { emptyDelete?() } else { super.deleteBackward() }
  }
  var usesWordCard = false { didSet { previewView.usesWordCard = usesWordCard } }
  var usesRestoreTypography = false { didSet { previewView.usesRestoreTypography = usesRestoreTypography } }
  var wordPosition = 1 { didSet { previewView.wordPosition = wordPosition; setNeedsLayout() } }
  var preview: (() -> (String, Int))? { didSet { previewView.read = preview } }
  private let previewView = IOSRecoveryCompletionView()
  func refreshPreview() { previewView.inputIsFirstResponder = isFirstResponder; previewView.setNeedsDisplay() }
  override func becomeFirstResponder() -> Bool {
    let accepted = super.becomeFirstResponder(); refreshPreview(); return accepted
  }
  override func resignFirstResponder() -> Bool {
    let accepted = super.resignFirstResponder(); refreshPreview(); return accepted
  }
  func concealPreview() { preview = nil; previewView.isHidden = true }
  override func caretRect(for position: UITextPosition) -> CGRect { .zero }
  override func placeholderRect(forBounds bounds: CGRect) -> CGRect {
    usesWordCard ? bounds : bounds.insetBy(dx: 20, dy: 0)
  }
  override func layoutSubviews() {
    super.layoutSubviews()
    if usesWordCard {
      font = previewView.wordFont
      textAlignment = .left
      let placeholderFace = usesRestoreTypography ? IOSVaultFoundation.title2.font(compatibleWith: traitCollection)
        : IOSRecoveryStyle.font(16, "Regular", compatibleWith: traitCollection)
      let placeholder = usesRestoreTypography ? IOSNativeCopy.restoreWordPlaceholder(wordPosition) : IOSNativeCopy.typeAWord
      if attributedPlaceholder?.string != placeholder || attributedPlaceholder?.attribute(.font, at: 0, effectiveRange: nil) as? UIFont != placeholderFace {
        attributedPlaceholder = NSAttributedString(string: placeholder, attributes: [.font: placeholderFace, .kern: usesRestoreTypography ? -0.3 : 0, .foregroundColor: usesRestoreTypography ? IOSVaultFoundation.color(light: IOSVaultFoundation.Light.inkTertiary, dark: IOSVaultFoundation.Dark.inkTertiary) : IOSRecoveryStyle.secondary])
      }
      previewView.frame = bounds
      previewView.setNeedsDisplay()
      return
    }
    let preferred = IOSRecoveryStyle.valueFont(24, compatibleWith: traitCollection)
    let label = (text?.isEmpty != false) ? (placeholder ?? "") : ""
    let width = (label as NSString).size(withAttributes: [.font: preferred]).width
    let available = max(1, bounds.width - 40)
    let fitted = width > available ? preferred.withSize(preferred.pointSize * available / width) : preferred
    if font?.fontName != fitted.fontName || font?.pointSize != fitted.pointSize { font = fitted }
    previewView.placeholderFont = fitted
    previewView.frame = bounds.insetBy(dx: 4, dy: 0)
    previewView.setNeedsDisplay()
  }
  override init(frame: CGRect) {
    super.init(frame: frame)
    delegate = self
    previewView.backgroundColor = .clear
    previewView.isOpaque = false
    previewView.isUserInteractionEnabled = false
    previewView.isAccessibilityElement = false
    previewView.accessibilityElementsHidden = true
    addSubview(previewView)
  }
  required init?(coder: NSCoder) { nil }
  func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange,
                 replacementString string: String) -> Bool {
    if string == " " || string == "\n" { submitWord?(); return false }
    guard let value = textField.text, let target = Range(range, in: value) else { return false }
    let updated = value.replacingCharacters(in: target, with: string)
    if updated.last == " " {
      let word = String(updated.dropLast())
      guard !word.isEmpty, word.utf8.count <= 8,
            word.utf8.allSatisfy({ (97...122).contains($0) }) else { return false }
      textField.text = word
      textField.sendActions(for: .editingChanged)
      submitWord?()
      return false
    }
    return updated.utf8.count <= 8 && updated.utf8.allSatisfy { (97...122).contains($0) }
  }
  func textFieldShouldReturn(_ textField: UITextField) -> Bool { submitWord?(); return false }
  func textFieldDidChangeSelection(_ textField: UITextField) { refreshPreview() }
  override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool { false }
}

private final class IOSRecoveryCompletionView: UIView {
  var inputIsFirstResponder = false
  var wordPosition = 1
  var placeholderFont: UIFont?
  var usesWordCard = false
  var usesRestoreTypography = false
  var read: (() -> (String, Int))?
  var wordFont: UIFont {
    if usesRestoreTypography { return IOSVaultFoundation.title2.font(compatibleWith: traitCollection) }
    return usesWordCard ? IOSRecoveryStyle.confirmationWordFont(compatibleWith: traitCollection)
      : IOSRecoveryStyle.valueFont(24, compatibleWith: traitCollection)
  }
  override func draw(_ rect: CGRect) {
    let (prefix, cursor) = read?() ?? ("", 0)
    let font = wordFont
    let top = max(0, (bounds.height - font.lineHeight) / 2)
    let ink: [NSAttributedString.Key: Any] = [.font: font, .kern: usesRestoreTypography ? -0.3 : 0, .foregroundColor: IOSRecoveryStyle.heading]
    let displayed = prefix.isEmpty ? (usesRestoreTypography ? IOSNativeCopy.restoreWordPlaceholder(wordPosition) : IOSNativeCopy.typeAWord) : prefix
    let measuredFont = prefix.isEmpty ? (placeholderFont ?? font) : font
    let origin = usesWordCard ? 0 : max(0, (bounds.width - (displayed as NSString).size(withAttributes: [.font: measuredFont]).width) / 2)
    prefix.draw(at: CGPoint(x: origin, y: top), withAttributes: ink)
    IOSRecoveryStyle.heading.setFill()
    let caret = origin + (String(prefix.prefix(max(0, min(prefix.count, cursor)))) as NSString).size(withAttributes: ink).width
    if inputIsFirstResponder && (!usesWordCard || usesRestoreTypography || !prefix.isEmpty) {
      let height = usesRestoreTypography ? font.pointSize * 28 / 22 + 2 : font.lineHeight - 4
      let width: CGFloat = usesRestoreTypography ? 2 : 1
      UIBezierPath(roundedRect: CGRect(x: caret, y: (bounds.height - height) / 2, width: width, height: height),
        cornerRadius: usesRestoreTypography ? 1 : 0).fill()
    }

  }
}

enum IOSRecoveryStyle {
  static let serifPostScriptName = "YoungSerif-Medium"
  static let surfaceRadius: CGFloat = 16
  static func role(_ light: UInt32, _ dark: UInt32) -> UIColor {
    UIColor { traits in let rgb = traits.userInterfaceStyle == .dark ? dark : light
      return UIColor(red: CGFloat(rgb >> 16 & 255) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                     blue: CGFloat(rgb & 255) / 255, alpha: 1) }
  }
  static let ground = role(0xF7F7F7, 0x1B1F1F), base = role(0xFFFFFF, 0x232828)
  static let heading = role(0x141818, 0xFFFFFF), body = role(0x4D5252, 0xC2C3C3)
  static let success = role(0x007F49, 0x83D9AC)
  static let warning = role(0x825B29, 0xD7B481)
  static let secondary = role(0x626767, 0xA3A4A4), buttonFill = role(0x2E3232, 0xF7F7F7)
  static let buttonInk = role(0xF7F7F7, 0x1B1F1F)
  static let disabledFill = role(0xEBEBEB, 0x2D3232)
  static let divider = role(0xEBEBEB, 0x2D3232)
  static let phraseCard = role(0x2E3232, 0x2E3232)
  static let phraseWord = UIColor.white
  static let phraseNumber = UIColor.white.withAlphaComponent(0.6)
  static let controlOutline = role(0x858686, 0x858686)
  static let primaryPressedFill = UIColor(
    red: 0x86 / 255, green: 0x2D / 255, blue: 0x4E / 255, alpha: 1)
  static let crimson = role(0xA83861, 0xD9718F)
  static let inputRadius: CGFloat = 12
  static let wordInputRadius: CGFloat = 14
  static let error = role(0x963E49, 0xED9FA7)
  static let recoveryDanger = role(0xAB40BF, 0xC06ECE)
  static let plumFill = role(0x772E89, 0x772E89)
  static let plumForeground = role(0x772E89, 0xC48AD4)
  static func configureCloseButton(_ button: UIButton) {
    button.setImage(IOSVaultIcon.close.image, for: .normal)
    button.imageView?.contentMode = .scaleAspectFit
    button.imageView?.widthAnchor.constraint(equalToConstant: 20).isActive = true
    button.imageView?.heightAnchor.constraint(equalToConstant: 20).isActive = true
    button.tintColor = buttonFill
    button.backgroundColor = .clear
    button.layer.cornerRadius = 22
  }

  static func registerFonts() throws {
    for name in ["Geist-Regular", "Geist-Medium", "Geist-SemiBold", "GeistMono-Regular",
                 serifPostScriptName] {
      if UIFont(name: name, size: 16) != nil { continue }
      guard let frameworks = Bundle.main.privateFrameworksURL,
            let bundle = Bundle(url: frameworks.appendingPathComponent("App.framework")),
            let url = bundle.url(forResource: name, withExtension: "ttf", subdirectory: "flutter_assets/assets/fonts")
      else { throw IOSVaultFailure.unavailable }
      CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
      guard UIFont(name: name, size: 16) != nil else { throw IOSVaultFailure.unavailable }
    }
  }
  static func serif(
    _ size: CGFloat,
    compatibleWith traits: UITraitCollection? = nil
  ) -> UIFont {
    let font = UIFont(name: serifPostScriptName, size: size)!
    let descriptor = font.fontDescriptor.addingAttributes([.featureSettings: [
      [UIFontDescriptor.FeatureKey.type: kNumberCaseType,
       UIFontDescriptor.FeatureKey.selector: kUpperCaseNumbersSelector]
    ]])
    return UIFontMetrics(forTextStyle: size == 24 ? .title2 : .title1).scaledFont(
      for: UIFont(descriptor: descriptor, size: size), compatibleWith: traits)
  }
  static func confirmationWordFont(compatibleWith traits: UITraitCollection? = nil) -> UIFont {
    serif(28, compatibleWith: traits)
  }
  static func valueFont(_ size: CGFloat, compatibleWith traits: UITraitCollection) -> UIFont {
    UIFontMetrics(forTextStyle: .body).scaledFont(
      for: UIFont(name: "GeistMono-Regular", size: size)!, compatibleWith: traits)
  }
  static func font(_ size: CGFloat, _ weight: String) -> UIFont {
    UIFontMetrics(forTextStyle: size == 28 ? .title1 : .body).scaledFont(for: UIFont(name: "Geist-\(weight)", size: size)!)
  }
  static func font(_ size: CGFloat, _ weight: String, compatibleWith traits: UITraitCollection) -> UIFont {
    UIFontMetrics(forTextStyle: size == 28 ? .title1 : .body).scaledFont(
      for: UIFont(name: "Geist-\(weight)", size: size)!, compatibleWith: traits)
  }
}

/// Source BalancedText shaping for fixed public copy only; never recovery words or typed prefixes.
private enum IOSRecoveryPublicBalance {
  struct Shape { let text: String; let width: CGFloat? }
  struct Metrics { var lines = 0; var widest: CGFloat = 0; var total: CGFloat = 0 }
  static func shape(_ text: String, font: UIFont, tracking: CGFloat, width: CGFloat) -> Shape {
    func measure(_ value: String, _ available: CGFloat) -> Metrics {
      let paragraph = NSMutableParagraphStyle(); paragraph.lineBreakMode = .byWordWrapping
      let storage = NSTextStorage(string: value, attributes: [.font: font, .kern: tracking, .paragraphStyle: paragraph])
      let manager = NSLayoutManager(), box = NSTextContainer(size: CGSize(width: max(1, available), height: .greatestFiniteMagnitude))
      box.lineFragmentPadding = 0; box.lineBreakMode = .byWordWrapping
      manager.addTextContainer(box); storage.addLayoutManager(manager); manager.ensureLayout(for: box)
      var result = Metrics()
      manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: box)) { _, used, _, _, _ in
        result.lines += 1; result.widest = max(result.widest, used.width); result.total += used.width
      }
      return result
    }
    guard width > 0, !text.contains("\n"), measure(text, width).lines > 1 else { return Shape(text: text, width: nil) }
    var bound = text
    for name in ["Vizor Wallet", "Vizor Vault"] { bound = bound.replacingOccurrences(of: name, with: name.replacingOccurrences(of: " ", with: "\u{00a0}")) }
    bound = bound.replacingOccurrences(of: " · ", with: "\u{00a0}· ")
    let natural = measure(bound, width)
    guard natural.lines > 1, natural.lines <= 4 else { return Shape(text: bound, width: nil) }
    let matcher = try! NSRegularExpression(pattern: "(?<=[.!?…])\\s+")
    let ns = bound as NSString
    var sentences: [String] = [], start = 0
    for split in matcher.matches(in: bound, range: NSRange(location: 0, length: ns.length)) {
      sentences.append(ns.substring(with: NSRange(location: start, length: split.range.location - start)))
      start = NSMaxRange(split.range)
    }
    sentences.append(ns.substring(from: start)); sentences.removeAll { $0.isEmpty }
    var best: String?, bestWidth = CGFloat.greatestFiniteMagnitude
    func deal(_ starts: [Int]) {
      if starts.count == natural.lines - 1 {
        let cuts = [0] + starts + [sentences.count]
        var out: [String] = [], widest: CGFloat = 0
        for i in 0..<natural.lines {
          let line = sentences[cuts[i]..<cuts[i + 1]].joined(separator: " ")
          let measured = measure(line, 1_000_000).widest
          if measured > width { return }; widest = max(widest, measured); out.append(line)
        }
        if widest < bestWidth { bestWidth = widest; best = out.joined(separator: "\n") }
        return
      }
      let from = (starts.last ?? 0) + 1
      guard from < sentences.count else { return }
      for next in from..<sentences.count { deal(starts + [next]) }
    }
    if sentences.count >= natural.lines { deal([]) }
    if let best { return Shape(text: best, width: nil) }
    let wordFloor = min(width, ceil(bound.split(separator: " ").map { measure(String($0), 1_000_000).widest }.max() ?? 0) + 1)
    var low = max(wordFloor, natural.total / CGFloat(natural.lines) - 1)
    var high = max(low, min(width, ceil(natural.widest) + 1))
    for _ in 0..<12 {
      if high - low <= 1 { break }; let middle = (low + high) / 2
      if measure(bound, middle).lines <= natural.lines { high = middle } else { low = middle }
    }
    return Shape(text: bound, width: ceil(high))
  }
}

/// Public body copy with a scaled fixed line height; never stores secret words.
final class IOSNativeTextLabel: UILabel {
  private var balancedPublicCopy: String?
  private var balancedWidth: CGFloat?
  #if DEBUG
  func testBalancedPublicLines() -> [String] {
    guard balancedPublicCopy != nil, let attributedText else { return [] }
    let storage = NSTextStorage(attributedString: attributedText), manager = NSLayoutManager()
    let box = NSTextContainer(size: CGSize(width: balancedWidth ?? bounds.width, height: .greatestFiniteMagnitude))
    box.lineFragmentPadding = 0; box.lineBreakMode = .byWordWrapping
    manager.addTextContainer(box); storage.addLayoutManager(manager); manager.ensureLayout(for: box)
    var lines: [String] = []
    manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: box)) { _, _, _, glyphs, _ in
      let range = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
      lines.append((attributedText.string as NSString).substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines))
    }
    return lines
  }
  #endif
  func balancePublicCopy(_ copy: String) {
    balancedPublicCopy = copy; accessibilityLabel = copy; text = copy
    setNeedsLayout()
  }
  private let baseSize: CGFloat
  private let baseLineHeight: CGFloat
  private let tracking: CGFloat
  private let serif: Bool
  private let foundationRole: IOSVaultFoundation.TypeRole?
  var reservesLine = false
  init(size: CGFloat = 15, weight: String = "Regular", lineHeight: CGFloat = 22,
       tracking: CGFloat = 0, serif: Bool = false, foundationRole: IOSVaultFoundation.TypeRole? = nil) {
    baseSize = size; baseLineHeight = lineHeight; self.tracking = tracking; self.serif = serif
    self.foundationRole = foundationRole
    super.init(frame: .zero)
    numberOfLines = 0
    font = foundationRole?.font(compatibleWith: traitCollection)
      ?? (serif ? IOSRecoveryStyle.serif(size) : IOSRecoveryStyle.font(size, weight))
    adjustsFontForContentSizeCategory = foundationRole == nil
  }
  convenience init(role: IOSVaultFoundation.TypeRole) {
    self.init(size: role.size, lineHeight: role.lineHeight, tracking: role.tracking, foundationRole: role)
  }
  required init?(coder: NSCoder) { nil }
  private var effectiveLineHeight: CGFloat {
    let requested = font.pointSize * baseLineHeight / baseSize
    // The nominal display line can be shorter than Young Serif's ascent and descent.
    return serif || foundationRole != nil
      ? ceil(max(requested, font.ascender - font.descender)) : requested
  }
  private func applyLineHeight() {
    guard let text, !text.isEmpty else { return }
    let height = effectiveLineHeight
    let current = attributedText?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
    let currentFont = attributedText?.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
    guard current?.maximumLineHeight != height || current?.alignment != textAlignment || currentFont != font else { return }
    let paragraph = NSMutableParagraphStyle()
    paragraph.minimumLineHeight = height; paragraph.maximumLineHeight = height
    paragraph.alignment = textAlignment
    paragraph.lineBreakMode = numberOfLines == 1 ? lineBreakMode : .byWordWrapping
    attributedText = NSAttributedString(string: text, attributes: [.font: font!, .paragraphStyle: paragraph, .kern: tracking])
  }
  override var intrinsicContentSize: CGSize {
    applyLineHeight()
    let natural = super.intrinsicContentSize
    guard reservesLine else { return natural }
    return CGSize(width: natural.width, height: max(natural.height, ceil(effectiveLineHeight)))
  }
  override func sizeThatFits(_ size: CGSize) -> CGSize { applyLineHeight(); return super.sizeThatFits(size) }
  override func layoutSubviews() {
    if let copy = balancedPublicCopy, bounds.width > 0 {
      let shape = IOSRecoveryPublicBalance.shape(copy, font: font, tracking: tracking, width: bounds.width)
      balancedWidth = shape.width
      if text != shape.text { super.text = shape.text }
    }
    applyLineHeight(); super.layoutSubviews()
  }
  override func drawText(in rect: CGRect) {
    let width = min(rect.width, balancedWidth ?? rect.width)
    let offset = textAlignment == .center ? (rect.width - width) / 2 : 0
    super.drawText(in: CGRect(x: rect.minX + offset, y: rect.minY, width: width, height: rect.height))
  }
  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    if let foundationRole { font = foundationRole.font(compatibleWith: traitCollection) }
    setNeedsLayout(); invalidateIntrinsicContentSize()
  }
}

/// Titles honor Dynamic Type until a complete word would exceed their width.
/// Body copy and secret-word cells keep their own scaling rules.
final class IOSNativeTitleLabel: UILabel {
  var usesSourcePublicBalance = false
  private let baseSize: CGFloat
  private let maximumScaleFactor: CGFloat?
  private let foundationRole: IOSVaultFoundation.TypeRole?
  init(size: CGFloat, maximumScaleFactor: CGFloat? = nil, foundationRole: IOSVaultFoundation.TypeRole? = nil) {
    baseSize = size; self.maximumScaleFactor = maximumScaleFactor
    self.foundationRole = foundationRole
    super.init(frame: .zero)
    numberOfLines = 0; lineBreakMode = .byWordWrapping
    let preferred = foundationRole?.font(compatibleWith: traitCollection) ?? IOSRecoveryStyle.serif(size)
    font = maximumScaleFactor.map { preferred.withSize(min(preferred.pointSize, size * $0)) } ?? preferred
    textColor = IOSRecoveryStyle.heading
    accessibilityTraits.insert(.header)
  }
  convenience init(role: IOSVaultFoundation.TypeRole) {
    self.init(size: role.size, foundationRole: role)
  }
  required init?(coder: NSCoder) { nil }
  static func statusTitle() -> IOSNativeTitleLabel {
    IOSNativeTitleLabel(size: 28, maximumScaleFactor: 1.5)
  }
  private func applyLineHeight() {
    guard let text, !text.isEmpty else { return }
    let height = foundationRole.map {
      ceil(max(font.pointSize * $0.lineHeight / baseSize, font.ascender - font.descender))
    } ?? font.pointSize * (baseSize == 24 ? 28 / 24 : 32 / 28)
    let current = attributedText?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
    let currentFont = attributedText?.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
    guard current?.maximumLineHeight != height || current?.alignment != textAlignment || currentFont != font else { return }
    let paragraph = NSMutableParagraphStyle()
    paragraph.minimumLineHeight = height; paragraph.maximumLineHeight = height
    paragraph.alignment = textAlignment; paragraph.lineBreakMode = .byWordWrapping
    var attributes: [NSAttributedString.Key: Any] = [.font: font!, .paragraphStyle: paragraph]
    if let foundationRole { attributes[.kern] = foundationRole.tracking }
    attributedText = NSAttributedString(string: text, attributes: attributes)
  }
  override var intrinsicContentSize: CGSize { applyLineHeight(); return super.intrinsicContentSize }
  override func sizeThatFits(_ size: CGSize) -> CGSize { applyLineHeight(); return super.sizeThatFits(size) }
  override func layoutSubviews() {
    guard bounds.width > 0 else { super.layoutSubviews(); return }
    var preferred = foundationRole?.font(compatibleWith: traitCollection)
      ?? IOSRecoveryStyle.serif(baseSize, compatibleWith: traitCollection)
    if let maximumScaleFactor {
      preferred = preferred.withSize(min(preferred.pointSize, baseSize * maximumScaleFactor))
    }
    let width = max(1, bounds.width)
    let longest = (text ?? "").split(whereSeparator: { $0.isWhitespace }).map {
      (String($0) as NSString).size(withAttributes: [.font: preferred]).width
    }.max() ?? 0
    let size = longest > width ? preferred.pointSize * max(1, width - 1) / longest : preferred.pointSize
    if abs(font.pointSize - size) > 0.01 { font = preferred.withSize(size); invalidateIntrinsicContentSize() }
    applyLineHeight()
    super.layoutSubviews()
  }
  func lineCount(at width: CGFloat) -> Int {
    guard width > 0, let attributedText, attributedText.length > 0 else { return 0 }
    let storage = NSTextStorage(attributedString: attributedText)
    let manager = NSLayoutManager()
    let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
    container.lineFragmentPadding = 0; container.lineBreakMode = .byWordWrapping
    manager.addTextContainer(container); storage.addLayoutManager(manager)
    manager.ensureLayout(for: container)
    var count = 0
    manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: container)) { _, _, _, _, _ in count += 1 }
    return count
  }
  func balancedTextRect(in rect: CGRect) -> CGRect {
    applyLineHeight()
    if usesSourcePublicBalance {
      let shape = IOSRecoveryPublicBalance.shape(text ?? "", font: font, tracking: foundationRole?.tracking ?? 0, width: rect.width)
      let width = min(rect.width, shape.width ?? rect.width)
      return CGRect(x: rect.minX + (rect.width - width) / 2, y: rect.minY, width: width, height: rect.height)
    }
    let count = lineCount(at: rect.width)
    guard count > 1 else { return rect }
    let longest = (text ?? "").split(whereSeparator: { $0.isWhitespace }).map {
      (String($0) as NSString).size(withAttributes: [.font: font!]).width
    }.max() ?? rect.width
    var lower = min(rect.width, ceil(longest) + 1), upper = rect.width
    while upper - lower > 0.25 {
      let middle = (lower + upper) / 2
      if lineCount(at: middle) <= count { upper = middle } else { lower = middle }
    }
    let offset: CGFloat = textAlignment == .center ? (rect.width - upper) / 2
      : (textAlignment == .right ? rect.width - upper : 0)
    return CGRect(x: rect.minX + offset, y: rect.minY, width: upper, height: rect.height)
  }
  override func drawText(in rect: CGRect) { super.drawText(in: balancedTextRect(in: rect)) }
  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    setNeedsLayout(); invalidateIntrinsicContentSize()
  }
}

/// Passive viewport paint only: never reads, masks or copies scroll content.
final class IOSNativeOverflowScrollView: UIScrollView {
  private let topEdge = IOSNativeScrollEdge()
  private let bottomEdge = IOSNativeScrollEdge()

  override init(frame: CGRect) {
    super.init(frame: frame)
    showsVerticalScrollIndicator = false
    showsHorizontalScrollIndicator = false
    addSubview(topEdge); addSubview(bottomEdge)
  }
  required init?(coder: NSCoder) { nil }

  override func layoutSubviews() {
    super.layoutSubviews()
    let inset = adjustedContentInset
    let viewport = bounds.inset(by: inset)
    let minimum = -inset.top
    let maximum = max(minimum, contentSize.height - bounds.height + inset.bottom)
    let overflow = maximum - minimum > 0.5 && viewport.height > 0.5
    let color = IOSRecoveryStyle.ground.resolvedColor(with: traitCollection)
    CATransaction.begin(); CATransaction.setDisableActions(true)
    topEdge.frame = CGRect(x: viewport.minX, y: viewport.minY, width: max(0, viewport.width),
      height: max(0, min(24, viewport.height / 2)))
    bottomEdge.frame = CGRect(x: viewport.minX, y: viewport.maxY - max(0, min(32, viewport.height / 2)),
      width: max(0, viewport.width), height: max(0, min(32, viewport.height / 2)))
    topEdge.gradient.colors = [color.cgColor, color.withAlphaComponent(0).cgColor]
    bottomEdge.gradient.colors = [color.withAlphaComponent(0).cgColor, color.cgColor]
    topEdge.isHidden = !overflow || contentOffset.y <= minimum + 0.5
    let focused = firstResponder(in: self)
    let coversInput = focused.map { $0.convert($0.bounds, to: self).intersects(bottomEdge.frame) } ?? false
    bottomEdge.isHidden = !overflow || contentOffset.y >= maximum - 0.5 || coversInput
    CATransaction.commit()
    bringSubviewToFront(topEdge); bringSubviewToFront(bottomEdge)
  }
  private func firstResponder(in view: UIView) -> UIView? {
    if view.isFirstResponder { return view }
    for child in view.subviews { if let focused = firstResponder(in: child) { return focused } }
    return nil
  }
  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    setNeedsLayout()
  }
}

private final class IOSNativeScrollEdge: UIView {
  override class var layerClass: AnyClass { CAGradientLayer.self }
  var gradient: CAGradientLayer { layer as! CAGradientLayer }
  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    isAccessibilityElement = false; accessibilityElementsHidden = true
    isOpaque = false
    gradient.startPoint = CGPoint(x: 0.5, y: 0)
    gradient.endPoint = CGPoint(x: 0.5, y: 1)
    gradient.locations = [0, 1]
  }
  required init?(coder: NSCoder) { nil }
}

/// One public, assistive-only notice for a native word-display session.
final class IOSRecoveryVoiceOverNotice {
  private var announced = false
  #if DEBUG
  var testIsVoiceOverRunning: (() -> Bool)?
  var testAnnouncement: ((String) -> Void)?
  #endif

  func announceIfNeeded() {
    let active: Bool
    #if DEBUG
    active = testIsVoiceOverRunning?() ?? UIAccessibility.isVoiceOverRunning
    #else
    active = UIAccessibility.isVoiceOverRunning
    #endif
    guard active, !announced else { return }
    announced = true
    let message = IOSNativeCopy.phraseVoiceOverWarning
    #if DEBUG
    testAnnouncement?(message)
    #endif
    let announcement = NSAttributedString(string: message,
      attributes: [.accessibilitySpeechQueueAnnouncement: NSNumber(value: true)])
    UIAccessibility.post(notification: .announcement, argument: announcement)
  }
}

/// A scrollable public status on an opaque theme ground; no secret content.
final class IOSNativeStatusContent: UIView {
  private let content = UIStackView()
  private let badge = UIView()
  let titleLabel: IOSNativeTitleLabel
  init(title: String, body: String, icon: IOSVaultIcon = IOSVaultIcon.lock,
       backupPresentation: Bool = false, separatesBadgeFromText: Bool = true) {
    let separatedBadge = backupPresentation && separatesBadgeFromText
    titleLabel = backupPresentation ? IOSNativeTitleLabel(role: IOSVaultFoundation.title)
      : IOSNativeTitleLabel.statusTitle()
    super.init(frame: .zero)
    backgroundColor = IOSRecoveryStyle.ground; isOpaque = true
    let scroll = IOSNativeOverflowScrollView(); scroll.translatesAutoresizingMaskIntoConstraints = false
    let wrapper = UIView(); wrapper.translatesAutoresizingMaskIntoConstraints = false
    content.axis = .vertical; content.spacing = 24; content.alignment = .center
    content.translatesAutoresizingMaskIntoConstraints = false
    let badgeSize: CGFloat = backupPresentation ? 72 : 64
    let iconSize: CGFloat = backupPresentation ? 36 : 28
    badge.backgroundColor = backupPresentation
      ? (icon == .check
          ? IOSVaultFoundation.color(light: IOSVaultFoundation.Light.okSoft, dark: IOSVaultFoundation.Dark.okSoft)
          : IOSVaultFoundation.color(light: IOSVaultFoundation.Light.warn, dark: IOSVaultFoundation.Dark.warn))
      : IOSRecoveryStyle.base
    badge.layer.cornerRadius = badgeSize / 2
    badge.widthAnchor.constraint(equalToConstant: badgeSize).isActive = true
    badge.heightAnchor.constraint(equalToConstant: badgeSize).isActive = true
    let iconView = UIImageView(image: icon.image)
    iconView.tintColor = icon == .check ? IOSRecoveryStyle.success
      : (icon == .warning || icon == .priorityHigh) ? (backupPresentation ? IOSVaultFoundation.color(light: IOSVaultFoundation.Light.onWarn, dark: IOSVaultFoundation.Dark.onWarn) : IOSRecoveryStyle.error)
      : IOSRecoveryStyle.heading
    iconView.contentMode = .scaleAspectFit
    iconView.translatesAutoresizingMaskIntoConstraints = false
    badge.addSubview(iconView)
    NSLayoutConstraint.activate([iconView.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
      iconView.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
      iconView.widthAnchor.constraint(equalToConstant: iconSize),
      iconView.heightAnchor.constraint(equalToConstant: iconSize)])
    titleLabel.text = title; titleLabel.textAlignment = .center
    titleLabel.usesSourcePublicBalance = separatedBadge
    let detail = separatedBadge ? IOSNativeTextLabel(role: IOSVaultFoundation.TypeRole(size: 20, lineHeight: 26, weight: .medium, tracking: -0.3, tabular: false))
      : backupPresentation ? IOSNativeTextLabel(role: IOSVaultFoundation.body)
      : IOSNativeTextLabel(size: 16, lineHeight: 22)
    detail.text = body; detail.textAlignment = .center
    if separatedBadge { detail.balancePublicCopy(body) }
    detail.textColor = IOSRecoveryStyle.secondary
    if !separatedBadge { content.addArrangedSubview(badge) }
    content.addArrangedSubview(titleLabel)
    if backupPresentation {
      // Fitting must use the viewport instead of a width derived from the previous font.
      titleLabel.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
    }
    content.setCustomSpacing(separatedBadge ? 20 : 10, after: titleLabel); content.addArrangedSubview(detail)
    addSubview(scroll); scroll.addSubview(wrapper); wrapper.addSubview(content)
    if separatedBadge {
      badge.translatesAutoresizingMaskIntoConstraints = false; wrapper.addSubview(badge)
      NSLayoutConstraint.activate([
        badge.topAnchor.constraint(equalTo: wrapper.topAnchor, constant: 24),
        badge.centerXAnchor.constraint(equalTo: wrapper.centerXAnchor),
        badge.bottomAnchor.constraint(lessThanOrEqualTo: content.topAnchor, constant: -24),
      ])
      detail.textColor = IOSRecoveryStyle.heading
    }
    let centered = content.centerYAnchor.constraint(equalTo: wrapper.centerYAnchor, constant: separatedBadge ? 0 : -20)
    centered.priority = .defaultHigh
    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
      scroll.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor),
      wrapper.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
      wrapper.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
      wrapper.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
      wrapper.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
      wrapper.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
      wrapper.heightAnchor.constraint(greaterThanOrEqualTo: scroll.frameLayoutGuide.heightAnchor),
      content.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: separatedBadge ? 0 : 24),
      content.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: separatedBadge ? 0 : -24),
      content.topAnchor.constraint(greaterThanOrEqualTo: wrapper.topAnchor, constant: 24),
      content.bottomAnchor.constraint(lessThanOrEqualTo: wrapper.bottomAnchor, constant: -24), centered,
    ])
  }
  func addSecondaryAction(_ action: UIView) { content.addArrangedSubview(action) }
  required init?(coder: NSCoder) { nil }
}

/// Public catalog copy only. Secret words keep the native word-cell renderer.
final class IOSNativeNoticeRow: UIStackView {
  init(text: String, icon: IOSVaultIcon, emphasis: Bool = true, ink: UIColor? = nil, large: Bool = false) {
    super.init(frame: .zero)
    axis = .horizontal; spacing = large ? 8 : 10; alignment = .top
    let iconView = UIImageView(image: icon.image)
    iconView.tintColor = ink ?? (icon == .warning ? IOSRecoveryStyle.warning : (emphasis ? IOSRecoveryStyle.heading : IOSRecoveryStyle.secondary))
    iconView.contentMode = .scaleAspectFit
    iconView.isAccessibilityElement = false
    iconView.widthAnchor.constraint(equalToConstant: large ? 20 : 18).isActive = true
    iconView.heightAnchor.constraint(equalToConstant: 20).isActive = true
    let label = IOSNativeTextLabel(size: 16, weight: large ? "Regular" : (emphasis ? "Medium" : "Regular"), lineHeight: large ? 24 : 22)
    label.text = text
    label.adjustsFontForContentSizeCategory = true
    label.textColor = ink ?? (emphasis ? IOSRecoveryStyle.heading : IOSRecoveryStyle.secondary)
    addArrangedSubview(iconView); addArrangedSubview(label)
  }
  required init(coder: NSCoder) { fatalError("State restoration is unavailable") }
}

/// Reveals only this controller's current content over its opaque ground.
/// Concealment and terminal cleanup never wait for an appearance animation.
private final class IOSNativeCoveredFrameProbe: UIView {
  private let observed: () -> Void

  init(observed: @escaping () -> Void) {
    self.observed = observed
    super.init(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    isOpaque = false
    backgroundColor = .clear
    isUserInteractionEnabled = false
    isAccessibilityElement = false
    accessibilityElementsHidden = true
  }
  required init?(coder: NSCoder) { nil }
  override func draw(_ rect: CGRect) {
    super.draw(rect)
    observed()
  }
}

final class IOSNativeEntryAppearance: NSObject {
  static let duration: TimeInterval = 0.2
  static let rise: CGFloat = 24
  private var animator: UIViewPropertyAnimator?
  private var displayLink: CADisplayLink?
  private var displayGeneration: UInt = 0
  private var coveredFrameProbe: IOSNativeCoveredFrameProbe?
  private var content: [UIView] = []
  private var hasRevealed = false
  private var revealRequested = false
  private var coveredFrameDrawn = false
  private var revealGeneration: UInt = 0
  private var onVisible: (() -> Void)?
  private var observer: NSObjectProtocol?

  override init() {
    super.init()
    observer = NotificationCenter.default.addObserver(
      forName: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      if UIAccessibility.isReduceMotionEnabled { self?.conceal() }
    }
  }
  deinit {
    displayLink?.invalidate()
    if let observer { NotificationCenter.default.removeObserver(observer) }
  }

  func prepare(_ views: [UIView], over opaqueGround: UIView,
               reduceMotion: Bool = UIAccessibility.isReduceMotionEnabled) {
    precondition(Thread.isMainThread)
    guard !hasRevealed, content.isEmpty else { return }
    content = views
    guard !reduceMotion else { return }
    revealGeneration &+= 1
    let generation = revealGeneration
    content.forEach {
      $0.alpha = 0
      $0.transform = CGAffineTransform(translationX: 0, y: Self.rise)
    }
    let probe = IOSNativeCoveredFrameProbe { [weak self] in
      self?.coveredFrameDidDraw(generation: generation)
    }
    coveredFrameProbe = probe
    opaqueGround.addSubview(probe)
    probe.setNeedsDisplay()
  }

  func reveal(_ views: [UIView], reduceMotion: Bool = UIAccessibility.isReduceMotionEnabled,
              onVisible: (() -> Void)? = nil) {
    precondition(Thread.isMainThread)
    guard !hasRevealed else { return }
    hasRevealed = true
    guard !reduceMotion else {
      views.forEach { $0.alpha = 1; $0.transform = .identity }
      onVisible?()
      cancelFrameBoundary()
      content.removeAll()
      return
    }
    guard !content.isEmpty else { return }
    self.onVisible = onVisible
    revealRequested = true
    armDisplayBoundaryIfReady()
  }

  private func coveredFrameDidDraw(generation: UInt) {
    precondition(Thread.isMainThread)
    guard revealGeneration == generation, coveredFrameProbe != nil else { return }
    coveredFrameDrawn = true
    armDisplayBoundaryIfReady()
  }

  private func armDisplayBoundaryIfReady() {
    guard revealRequested, coveredFrameDrawn, displayLink == nil else { return }
    displayGeneration = revealGeneration
    let link = CADisplayLink(target: self, selector: #selector(displayBoundaryReached))
    displayLink = link
    link.add(to: .main, forMode: .common)
  }

  @objc private func displayBoundaryReached() {
    precondition(Thread.isMainThread)
    let generation = displayGeneration
    displayLink?.invalidate()
    displayLink = nil
    guard hasRevealed, revealRequested, coveredFrameDrawn,
          revealGeneration == generation, !content.isEmpty else { return }
    coveredFrameProbe?.removeFromSuperview()
    coveredFrameProbe = nil
    let animator = UIViewPropertyAnimator(duration: Self.duration, curve: .easeOut) {
      self.content.forEach { $0.alpha = 1; $0.transform = .identity }
      let callback = self.onVisible
      self.onVisible = nil
      callback?()
    }
    self.animator = animator
    animator.addCompletion { [weak self] _ in
      guard let self, self.revealGeneration == generation else { return }
      self.animator = nil
      self.content.removeAll()
    }
    animator.startAnimation()
  }

  private func cancelFrameBoundary() {
    displayLink?.invalidate()
    displayLink = nil
    coveredFrameProbe?.removeFromSuperview()
    coveredFrameProbe = nil
    revealRequested = false
    coveredFrameDrawn = false
    onVisible = nil
  }

  func conceal() {
    precondition(Thread.isMainThread)
    revealGeneration &+= 1
    cancelFrameBoundary()
    animator?.stopAnimation(true)
    animator = nil
    content.forEach {
      $0.layer.removeAllAnimations()
      $0.alpha = 1
      $0.transform = .identity
    }
    content.removeAll()
  }
}

/// Keep each public setup frame covered and its source accessibility excluded
/// until the exact rendered frame or the admitted owner's terminal cleanup.
final class IOSSetupFrameCover {
  private weak var presenter: UIViewController?
  private weak var sourceView: UIView?
  private weak var window: UIWindow?
  private weak var scene: UIWindowScene?
  private let previouslyHidden: Bool
  private let cover: UIView
  private var released = false

  static func install(over presenter: UIViewController,
                      detaching child: UIViewController? = nil) -> IOSSetupFrameCover? {
    precondition(Thread.isMainThread)
    guard let view = presenter.viewIfLoaded,
          (child == nil && presenter.presentedViewController == nil)
            || (child != nil && presenter.presentedViewController === child && child?.presentedViewController == nil),
          let window = child?.viewIfLoaded?.window ?? view.window,
          let scene = window.windowScene,
          !presenter.isBeingPresented, !presenter.isBeingDismissed,
          let cover = IOSNativeReturnMotion.install(over: child ?? presenter) else { return nil }
    cover.isOpaque = true
    cover.accessibilityIdentifier = "vault.native.setup_frame_cover"
    let owner = IOSSetupFrameCover(presenter: presenter, view: view,
      window: window, scene: scene, cover: cover)
    view.accessibilityElementsHidden = true
    view.endEditing(true)
    return owner
  }

  private init(presenter: UIViewController, view: UIView, window: UIWindow,
               scene: UIWindowScene, cover: UIView) {
    self.presenter = presenter; sourceView = view; self.window = window; self.scene = scene
    self.cover = cover; previouslyHidden = view.accessibilityElementsHidden
  }

  func acknowledge() -> Bool {
    precondition(Thread.isMainThread)
    guard !released, let presenter, let sourceView, let window, let scene,
          presenter.viewIfLoaded === sourceView, sourceView.window === window,
          window.windowScene === scene, presenter.presentedViewController == nil,
          !presenter.isBeingPresented, !presenter.isBeingDismissed,
          cover.superview === window, cover.window === window, window.subviews.last === cover,
          !cover.isHidden, cover.isOpaque, cover.alpha == 1 else { return false }
    released = true
    sourceView.accessibilityElementsHidden = previouslyHidden
    IOSNativeReturnMotion.revealFlutter(behind: cover)
    return true
  }

  /// The caller has drained the exact admitted root before publishing a terminal
  /// receipt. Remove only this cover, even if it was displaced to another window.
  func finish() {
    precondition(Thread.isMainThread)
    cover.removeFromSuperview()
    guard !released else { return }
    released = true
    sourceView?.accessibilityElementsHidden = previouslyHidden
  }
}

/// Dismissal and owner replies keep their existing timing; only the independent
/// ground cover fades away after concealment and its exact handoff boundary.
enum IOSNativeReturnMotion {
  static let duration: TimeInterval = 0.22

  static func install(over controller: UIViewController) -> UIView? {
    precondition(Thread.isMainThread)
    guard let window = controller.viewIfLoaded?.window else { return nil }
    let cover = UIView(frame: .zero)
    cover.translatesAutoresizingMaskIntoConstraints = false
    cover.backgroundColor = IOSRecoveryStyle.ground
    cover.isUserInteractionEnabled = true
    cover.accessibilityElementsHidden = true
    window.addSubview(cover)
    NSLayoutConstraint.activate([
      cover.leadingAnchor.constraint(equalTo: window.leadingAnchor),
      cover.trailingAnchor.constraint(equalTo: window.trailingAnchor),
      cover.topAnchor.constraint(equalTo: window.topAnchor),
      cover.bottomAnchor.constraint(equalTo: window.bottomAnchor),
    ])
    window.layoutIfNeeded()
    return cover
  }

  static func revealFlutter(behind cover: UIView?) {
    precondition(Thread.isMainThread)
    guard let cover else { return }
    guard !UIAccessibility.isReduceMotionEnabled else {
      cover.removeFromSuperview()
      return
    }
    let animator = UIViewPropertyAnimator(duration: duration, curve: .easeOut) { cover.alpha = 0 }
    animator.addCompletion { _ in cover.removeFromSuperview() }
    animator.startAnimation()
  }
}

final class IOSRecoveryPositionChips: UIStackView {
  init() {
    super.init(frame: .zero)
    axis = .horizontal; spacing = 4; alignment = .center
    accessibilityElementsHidden = true
    let leading = UIView(); let trailing = UIView()
    addArrangedSubview(leading); addArrangedSubview(trailing)
    leading.widthAnchor.constraint(equalTo: trailing.widthAnchor).isActive = true
  }
  required init(coder: NSCoder) { fatalError("State restoration is unavailable") }

  func update(_ positions: [Int], current: Int) {
    for view in arrangedSubviews.dropFirst().dropLast() {
      removeArrangedSubview(view); view.removeFromSuperview()
    }
    for (slot, position) in positions.enumerated() {
      let chip = IOSNativeTextLabel(size: 17, weight: "SemiBold", lineHeight: 24)
      chip.text = String(format: "%02d", position + 1)
      chip.textAlignment = .center
      chip.backgroundColor = slot == current ? IOSRecoveryStyle.buttonFill
        : slot < current ? IOSRecoveryStyle.disabledFill : IOSRecoveryStyle.ground
      chip.textColor = slot == current ? IOSRecoveryStyle.buttonInk
        : slot < current ? IOSRecoveryStyle.secondary : IOSRecoveryStyle.heading
      chip.layer.cornerRadius = 8; chip.clipsToBounds = true
      if slot > current {
        chip.layer.borderWidth = 1.5
        chip.layer.borderColor = IOSRecoveryStyle.buttonFill.resolvedColor(with: traitCollection).cgColor
      }
      chip.widthAnchor.constraint(greaterThanOrEqualToConstant: 64).isActive = true
      // Equal flexible gutters keep the chips centered without fixing text height.
      chip.heightAnchor.constraint(greaterThanOrEqualToConstant: 30).isActive = true
      chip.setContentHuggingPriority(.required, for: .horizontal)
      insertArrangedSubview(chip, at: arrangedSubviews.count - 1)
    }
  }
}

final class IOSRecoverySuggestionButton: UIButton {
  init(title: String, unique: Bool, inWordCard: Bool = false) {
    super.init(frame: .zero)
    var configuration = UIButton.Configuration.plain()
    configuration.title = title
    configuration.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14)
    configuration.background.backgroundColor = unique ? (inWordCard ? IOSRecoveryStyle.buttonFill : IOSRecoveryStyle.heading) : IOSRecoveryStyle.base
    configuration.background.cornerRadius = inWordCard ? 22 : 10
    configuration.baseForegroundColor = unique ? (inWordCard ? IOSRecoveryStyle.buttonInk : IOSRecoveryStyle.ground) : IOSRecoveryStyle.heading
    configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { [weak self] attributes in
      guard let self else { return attributes }
      var attributes = attributes
      attributes.font = inWordCard ? IOSRecoveryStyle.font(16, "Medium", compatibleWith: self.traitCollection)
        : IOSRecoveryStyle.valueFont(16, compatibleWith: self.traitCollection)
      return attributes
    }
    self.configuration = configuration
    heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
  }
  required init?(coder: NSCoder) { nil }
}

final class IOSRecoveryButton: UIButton {
  private let filled: Bool
  private let outlined: Bool
  private let quizChoice: Bool
  private var quizResult: Bool?
  private var presentationRole: IOSVaultFoundation.TypeRole?

  init(title: String, filled: Bool, outlined: Bool = false, quizChoice: Bool = false) {
    self.filled = filled
    self.outlined = outlined
    self.quizChoice = quizChoice
    super.init(frame: .zero)
    var configuration = UIButton.Configuration.plain()
    configuration.title = title
    configuration.cornerStyle = quizChoice ? .fixed : .capsule
    configuration.contentInsets = NSDirectionalEdgeInsets(
      top: 12, leading: quizChoice ? 18 : 0, bottom: 12, trailing: quizChoice ? 18 : 0)
    if quizChoice {
      configuration.background.cornerRadius = 18
      configuration.titleAlignment = .leading
      configuration.imagePlacement = .trailing
      configuration.image = IOSVaultIcon.chevronRight.image.withTintColor(IOSRecoveryStyle.secondary, renderingMode: .alwaysOriginal)
      contentHorizontalAlignment = .fill
    }
    self.configuration = configuration
    titleLabel?.adjustsFontForContentSizeCategory = true
    titleLabel?.numberOfLines = 0
    titleLabel?.textAlignment = quizChoice ? .natural : .center
    configurationUpdateHandler = { [weak self] _ in self?.refreshConfiguration() }
    if quizChoice {
      layer.shadowColor = UIColor.black.cgColor; layer.shadowOpacity = traitCollection.userInterfaceStyle == .dark ? 0 : 0.08
      layer.shadowRadius = 3; layer.shadowOffset = CGSize(width: 0, height: 2)
    }
    refreshConfiguration()
  }

  func useTypography(_ role: IOSVaultFoundation.TypeRole) { presentationRole = role; refreshConfiguration() }

  func showCommitActivity() {
    guard var configuration else { return }
    configuration.showsActivityIndicator = true
    configuration.imagePlacement = .leading
    configuration.imagePadding = 8
    self.configuration = configuration
    isEnabled = false
    accessibilityLabel = IOSNativeCopy.protectingVault
  }

  func showQuizResult(_ correct: Bool) {
    quizResult = correct; refreshConfiguration()
  }

  required init?(coder: NSCoder) { nil }

  func updateTitle(_ title: String, chevron: Bool) {
    guard var configuration else { return }
    configuration.title = title
    configuration.image = chevron
      ? IOSVaultIcon.chevronRight.image.withConfiguration(UIImage.SymbolConfiguration(pointSize: 18))
      : nil
    configuration.imagePlacement = .trailing
    configuration.imagePadding = 8
    self.configuration = configuration
  }

  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    guard previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory || previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle else { return }
    refreshConfiguration()
    invalidateIntrinsicContentSize()
  }

  private func refreshConfiguration(compatibleWith traits: UITraitCollection? = nil) {
    guard var configuration else { return }
    let environment = traits ?? traitCollection
    if quizChoice { layer.shadowOpacity = environment.userInterfaceStyle == .dark ? 0 : 0.08 }
    let isPressedPrimary = filled && isEnabled && isHighlighted
    let ink = quizResult.map { $0 ? IOSVaultFoundation.color(light: IOSVaultFoundation.Light.ok, dark: IOSVaultFoundation.Dark.ok) : IOSVaultFoundation.color(light: IOSVaultFoundation.Light.danger, dark: IOSVaultFoundation.Dark.danger) } ?? (isPressedPrimary ? UIColor.white : isEnabled
      ? (filled ? IOSRecoveryStyle.buttonInk : IOSRecoveryStyle.heading)
      : IOSRecoveryStyle.secondary)
    configuration.baseForegroundColor = ink
    configuration.background.backgroundColor = filled
      ? (isEnabled
          ? (isPressedPrimary ? IOSRecoveryStyle.primaryPressedFill : IOSRecoveryStyle.buttonFill)
          : IOSRecoveryStyle.disabledFill)
      : (quizChoice && isHighlighted ? IOSRecoveryStyle.disabledFill : outlined || quizChoice ? IOSRecoveryStyle.base : .clear)
    if let quizResult {
      configuration.background.backgroundColor = quizResult
        ? IOSVaultFoundation.color(light: IOSVaultFoundation.Light.okSoft, dark: IOSVaultFoundation.Dark.okSoft)
        : IOSVaultFoundation.color(light: IOSVaultFoundation.Light.dangerSoft, dark: IOSVaultFoundation.Dark.dangerSoft)
      configuration.image = (quizResult ? IOSVaultIcon.check : .close).image.withTintColor(ink, renderingMode: .alwaysOriginal)
    }
    if outlined {
      configuration.background.strokeWidth = 1.5
      configuration.background.strokeColor = IOSRecoveryStyle.controlOutline
    }
    configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { [quizChoice, presentationRole] attributes in
      var result = attributes
      result.font = presentationRole?.font(compatibleWith: environment) ?? (quizChoice ? IOSVaultFoundation.TypeRole(size: 19, lineHeight: 24, weight: .semibold, tracking: -0.2, tabular: false).font(compatibleWith: environment) : IOSRecoveryStyle.font(16, "Medium", compatibleWith: environment))
      result.foregroundColor = ink
      result.kern = presentationRole?.tracking ?? (quizChoice ? -0.2 : 0)
      return result
    }
    self.configuration = configuration
    setNeedsLayout()
  }

}

enum IOSRecoveryWordLayout {
  static func origin(_ font: UIFont) -> CGFloat {
    16 + max(48, ("24" as NSString).size(withAttributes: [.font: font]).width + 16)
  }
  static func attributes(_ font: UIFont) -> [NSAttributedString.Key: Any] {
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byCharWrapping
    return [.font: font, .paragraphStyle: paragraph, .foregroundColor: IOSRecoveryStyle.heading]
  }
  static func height(_ word: String, font: UIFont, width: CGFloat) -> CGFloat {
    guard width > 0 else { return ceil(font.lineHeight) + 32 }
    let measured = (word as NSString).boundingRect(
      with: CGSize(width: max(1, width - origin(font) - 16), height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes(font), context: nil)
    return ceil(max(font.lineHeight, measured.height)) + 32
  }
  static func draw(_ word: String, position: Int, font: UIFont, bounds: CGRect) {
    String(position + 1).draw(at: CGPoint(x: 16, y: 16),
      withAttributes: [.font: font, .foregroundColor: IOSRecoveryStyle.secondary])
    let x = origin(font)
    word.draw(in: CGRect(x: x, y: 16, width: max(1, bounds.width - x - 16),
      height: max(font.lineHeight, bounds.height - 32)), withAttributes: attributes(font))
  }
}

/// Native-only cells read a single bounded dictionary word on demand. The grid
/// owns views, never a second phrase buffer, text selection or restoration state.
class IOSSecretWordCell: UIControl {
  private let position: Int
  private let readWord: () -> String?
  private var measuredWidth: CGFloat = 0
  private var currentInput = false
  private var revealed = true
  private var revealFraction: CGFloat = 1
  private var revealOnAttach = false
  private var revealStart: CFTimeInterval = 0
  private var reducedReveal = false
  private var revealClock: DispatchSourceTimer?
  private var revealGeneration = 0
  func cover() { revealed = false; revealFraction = 0; setNeedsDisplay() }
  func revealWhenAttached() { revealOnAttach = true }
  override func didMoveToWindow() {
    super.didMoveToWindow()
    revealGeneration += 1
    revealClock?.cancel(); revealClock = nil
    guard window != nil, revealOnAttach, !revealed else { return }
    reducedReveal = UIAccessibility.isReduceMotionEnabled
    revealStart = CACurrentMediaTime()
    let generation = revealGeneration
    let clock = DispatchSource.makeTimerSource(queue: .main)
    clock.schedule(deadline: .now(), repeating: 1.0 / 60)
    clock.setEventHandler { [weak self] in
      guard let self, self.revealGeneration == generation else { return }
      self.revealFrame()
    }
    revealClock = clock; clock.resume()
  }
  private func revealFrame() {
    guard window != nil else { revealClock?.cancel(); revealClock = nil; return }
    // Preserve the prototype's 280/140 nominal word timing on its 420 ms card clock.
    let scale = 0.420 / Double(140 * 23 + 280)
    let elapsed = CACurrentMediaTime() - revealStart
    revealFraction = reducedReveal ? CGFloat(min(1, elapsed / 0.260))
      : CGFloat(min(1, max(0, (elapsed - Double(position * 140) * scale) / (280 * scale))))
    revealed = revealFraction >= 0.5
    setNeedsDisplay()
    if revealFraction == 1 {
      revealClock?.cancel(); revealClock = nil
      if !reducedReveal || position == 0 { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
    }
  }
  private let inPhraseCard: Bool
  private let readOnlyPhrase: Bool
  private let enteredReview: Bool
  private let restoreCard: Bool
  private let alignsNumberToWord: Bool
  func setCurrentInput(_ active: Bool) {
    currentInput = active
    layer.borderWidth = inPhraseCard || enteredReview ? 0 : (active ? 2 : 1)
    layer.borderColor = (inPhraseCard ? IOSRecoveryStyle.phraseWord : active ? IOSRecoveryStyle.heading : IOSRecoveryStyle.divider)
      .resolvedColor(with: traitCollection).cgColor
  }
  init(position: Int, label: String, inPhraseCard: Bool = false,
       readOnlyPhrase: Bool = false, enteredReview: Bool = false, restoreCard: Bool = false,
       alignsNumberToWord: Bool = false, readWord: @escaping () -> String?) {
    self.inPhraseCard = inPhraseCard
    self.readOnlyPhrase = readOnlyPhrase
    self.enteredReview = enteredReview
    self.restoreCard = restoreCard
    self.alignsNumberToWord = alignsNumberToWord
    self.position = position; self.readWord = readWord
    super.init(frame: .zero)
    backgroundColor = inPhraseCard || enteredReview ? .clear : IOSRecoveryStyle.base
    layer.cornerRadius = 10
    setCurrentInput(false)
    isAccessibilityElement = true
    accessibilityLabel = label
    accessibilityIdentifier = IOSNativeAccessibilityID.recoveryWord(position + 1)

  }
  required init?(coder: NSCoder) { nil }
  private var wordFont: UIFont {
    if enteredReview { return IOSVaultFoundation.title2.font(compatibleWith: traitCollection) }
    if readOnlyPhrase {
      return IOSVaultFoundation.word.font(compatibleWith: traitCollection)
    }
    return inPhraseCard ? IOSRecoveryStyle.font(16, "Medium", compatibleWith: traitCollection)
      : IOSRecoveryStyle.valueFont(15, compatibleWith: traitCollection)
  }
  private var numberFont: UIFont {
    if enteredReview { return UIFontMetrics(forTextStyle: .body).scaledFont(for: UIFont.monospacedDigitSystemFont(ofSize: 18, weight: .bold), compatibleWith: traitCollection) }
    guard inPhraseCard else {
      return IOSRecoveryStyle.valueFont(12, compatibleWith: traitCollection)
    }
    let font = readOnlyPhrase ? IOSVaultFoundation.TypeRole(size: 16, lineHeight: 21, weight: .semibold, tracking: -0.31, tabular: true).font(compatibleWith: traitCollection)
      : IOSRecoveryStyle.font(14, "Regular", compatibleWith: traitCollection)
    let descriptor = font.fontDescriptor.addingAttributes([.featureSettings: [
      [UIFontDescriptor.FeatureKey.type: kNumberSpacingType,
       UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector]
    ]])
    return UIFont(descriptor: descriptor, size: font.pointSize)
  }
  private var sideInset: CGFloat { restoreCard ? 20 : inPhraseCard || enteredReview ? 0 : 8 }
  private var wordX: CGFloat {
    if readOnlyPhrase { return 0 }
    let font = numberFont
    if enteredReview { return sideInset + max(30, ceil(("24" as NSString).size(withAttributes: [.font: font, .kern: numberTracking]).width)) + (restoreCard ? 8 : 6) }
    let gap: CGFloat = inPhraseCard ? 10 : 6
    let well = max(inPhraseCard ? 22 : 0, ceil(("24" as NSString).size(withAttributes: [.font: font, .kern: numberTracking]).width))
    return sideInset + well + gap
  }
  private var wordTracking: CGFloat { enteredReview ? -0.3 : readOnlyPhrase ? -0.2 : 0 }
  private var numberTracking: CGFloat { enteredReview ? -0.41 : readOnlyPhrase ? -0.31 : 0 }
  private var wordAttributes: [NSAttributedString.Key: Any] {
    var attributes = IOSRecoveryWordLayout.attributes(wordFont)
    if enteredReview || readOnlyPhrase { attributes[.kern] = wordTracking }
    if inPhraseCard {
      let onCard = readOnlyPhrase ? IOSVaultFoundation.color(light: IOSVaultFoundation.Light.onDarkCard, dark: IOSVaultFoundation.Dark.onDarkCard) : IOSRecoveryStyle.phraseWord
      attributes[.foregroundColor] = onCard.withAlphaComponent(abs(2 * revealFraction - 1) * (revealed ? 1 : 0.4))
    }
    return attributes
  }
  override var intrinsicContentSize: CGSize {
    let minimum: CGFloat = enteredReview ? 48 : inPhraseCard ? (readOnlyPhrase ? 44 : 46.75) : 40
    guard bounds.width > 0 else { return CGSize(width: UIView.noIntrinsicMetric, height: inPhraseCard ? minimum : 44) }
    if readOnlyPhrase {
      return CGSize(width: UIView.noIntrinsicMetric,
        height: max(minimum, ceil(numberFont.pointSize * 21 / 16 + wordFont.pointSize * 22 / 17 + 1)))
    }
    if enteredReview {
      return CGSize(width: UIView.noIntrinsicMetric, height: max(minimum, ceil(wordFont.lineHeight) + 16))
    }
    let measured = ((readWord() ?? "") as NSString).boundingRect(
      with: CGSize(width: max(1, bounds.width - wordX - sideInset), height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: wordAttributes, context: nil)
    return CGSize(width: UIView.noIntrinsicMetric,
      height: max(minimum, ceil(max(wordFont.lineHeight, measured.height)) + 16))
  }
  override func layoutSubviews() {
    super.layoutSubviews()
    if abs(measuredWidth - bounds.width) > 0.5 {
      measuredWidth = bounds.width; invalidateIntrinsicContentSize(); setNeedsDisplay()
    }
  }
  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    setCurrentInput(currentInput)
    invalidateIntrinsicContentSize(); setNeedsDisplay()
  }
  override var accessibilityValue: String? { get { revealed ? readWord() : nil } set { } }
  override func draw(_ rect: CGRect) {
    let word = revealed ? (readWord() ?? "") : "******"
    let width = max(1, bounds.width - wordX - (restoreCard ? 44 : sideInset))
    let height = readOnlyPhrase || enteredReview ? wordFont.lineHeight : (word as NSString).boundingRect(
      with: CGSize(width: width, height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: wordAttributes, context: nil).height
    let top = readOnlyPhrase ? ceil(numberFont.pointSize * 21 / 16) + 1
      : max(8, (bounds.height - max(wordFont.lineHeight, height)) / 2)
    let ordinal = String(position + 1)
    let ordinalWidth = (ordinal as NSString).size(withAttributes: [.font: numberFont, .kern: numberTracking]).width
    let ordinalX = readOnlyPhrase ? 0 : inPhraseCard ? wordX - 10 - ordinalWidth : sideInset
    let onCard = IOSVaultFoundation.color(light: IOSVaultFoundation.Light.onDarkCard, dark: IOSVaultFoundation.Dark.onDarkCard)
    if alignsNumberToWord {
      String(format: "%02d", position + 1).draw(
        at: CGPoint(x: sideInset, y: top + wordFont.ascender - numberFont.ascender),
        withAttributes: [.font: numberFont, .foregroundColor: IOSRecoveryStyle.secondary])
    } else {
      ordinal.draw(at: CGPoint(x: ordinalX, y: readOnlyPhrase ? 0 : max(8, (bounds.height - numberFont.lineHeight) / 2)),
        withAttributes: [.font: numberFont, .kern: numberTracking, .foregroundColor: enteredReview && currentInput ? IOSVaultFoundation.color(light: IOSVaultFoundation.Light.accent, dark: IOSVaultFoundation.Dark.accentInk) : inPhraseCard ? onCard.withAlphaComponent(0.6) : enteredReview ? IOSVaultFoundation.color(light: IOSVaultFoundation.Light.inkTertiary, dark: IOSVaultFoundation.Dark.inkTertiary) : IOSRecoveryStyle.secondary])
    }
    if readOnlyPhrase || enteredReview, let graphics = UIGraphicsGetCurrentContext() {
      let onCard = readOnlyPhrase ? IOSVaultFoundation.color(light: IOSVaultFoundation.Light.onDarkCard, dark: IOSVaultFoundation.Dark.onDarkCard) : IOSRecoveryStyle.heading
      graphics.saveGState()
      graphics.translateBy(x: wordX, y: top)
      if reducedReveal {
        let attributes = wordAttributes
        let advance = (word as NSString).size(withAttributes: attributes).width
        graphics.scaleBy(x: advance > width ? width / advance : 1, y: 1)
        (word as NSString).draw(at: CGPoint(x: 0, y: revealed ? 0 : 3), withAttributes: attributes)
      } else {
        // Each temporary native run is at most one BIP39 word; no phrase/cache is assembled.
        let actual = revealFraction > 0 ? (readWord() ?? "") : ""
        let shown = Int((revealFraction * CGFloat(actual.count)).rounded(.down))
        let maskLength = Int((6 + CGFloat(actual.count - 6) * revealFraction).rounded())
        let prefix = (actual as NSString).substring(to: shown)
        let stars = ("********" as NSString).substring(to: max(0, min(8, maskLength - shown)))
        let solid: [NSAttributedString.Key: Any] = [.font: wordFont, .kern: wordTracking, .foregroundColor: onCard]
        let faint: [NSAttributedString.Key: Any] = [.font: wordFont, .kern: wordTracking, .foregroundColor: onCard.withAlphaComponent(0.4)]
        let prefixWidth = (prefix as NSString).size(withAttributes: solid).width
        let runWidth = prefixWidth + (stars as NSString).size(withAttributes: faint).width
        graphics.scaleBy(x: runWidth > width ? width / runWidth : 1, y: 1)
        prefix.draw(at: .zero, withAttributes: solid)
        stars.draw(at: CGPoint(x: prefixWidth, y: 3), withAttributes: faint)
      }
      graphics.restoreGState()
    } else {
      word.draw(in: CGRect(x: wordX, y: top, width: width,
        height: max(wordFont.lineHeight, bounds.height - top - 8)), withAttributes: wordAttributes)
    }
    if (inPhraseCard || enteredReview) && !restoreCard {
      let divider = UIBezierPath()
      divider.move(to: CGPoint(x: wordX, y: bounds.height - 0.5))
      divider.addLine(to: CGPoint(x: bounds.width, y: bounds.height - 0.5))
      (enteredReview ? (currentInput ? IOSRecoveryStyle.crimson : IOSRecoveryStyle.divider) : onCard.withAlphaComponent(0.2)).setStroke()
      divider.lineWidth = enteredReview && currentInput ? 2 : 1
      divider.stroke()
    }
    if restoreCard {
      IOSVaultIcon.check.image.withTintColor(IOSRecoveryStyle.success.resolvedColor(with: traitCollection), renderingMode: .alwaysOriginal)
        .draw(in: CGRect(x: bounds.width - 18 - 26, y: (bounds.height - 26) / 2, width: 26, height: 26))
    }
  }

}

final class IOSSecretWordGrid: UIStackView {
  private let cells: [UIView]
  private let inPhraseCard: Bool
  private let readOnlyPhrase: Bool
  private(set) var columns = 0
  init(_ cells: [UIView], inPhraseCard: Bool = false, readOnlyPhrase: Bool = false) {
    self.cells = cells
    self.inPhraseCard = inPhraseCard
    self.readOnlyPhrase = readOnlyPhrase
    super.init(frame: .zero)
    axis = .vertical; spacing = inPhraseCard ? 0 : 8
    rebuild(columns: 3)
  }
  required init(coder: NSCoder) { fatalError("State restoration is unavailable") }
  static func columnCount(width: CGFloat, fontScale: CGFloat) -> Int {
    max(1, min(3, Int((max(0, width) + 8) / (96 * max(1, fontScale) + 8))))
  }
  override func layoutSubviews() {
    let scale = IOSRecoveryStyle.font(15, "Medium", compatibleWith: traitCollection).pointSize / 15
    let count = readOnlyPhrase
      ? max(1, min(3, Int((max(0, bounds.width) + 8) / (80 * max(1, scale) + 8))))
      : Self.columnCount(width: bounds.width, fontScale: scale)
    if bounds.width > 0, count != columns { rebuild(columns: count) }
    super.layoutSubviews()
  }
  private func rebuild(columns: Int) {
    self.columns = columns
    cells.forEach { $0.removeFromSuperview() }
    arrangedSubviews.forEach { removeArrangedSubview($0); $0.removeFromSuperview() }
    let rows = Int(ceil(Double(cells.count) / Double(columns)))
    for rowIndex in 0..<rows {
      let row = UIStackView(); row.axis = .horizontal; row.spacing = readOnlyPhrase ? 8 : inPhraseCard ? 16 : 8; row.distribution = .fillEqually
      for columnIndex in 0..<columns {
        let position = rowIndex * columns + columnIndex
        row.addArrangedSubview(position < cells.count ? cells[position] : UIView())
      }
      addArrangedSubview(row)
    }
    accessibilityElements = cells
  }
}

private final class IOSRecoveryWordView: IOSSecretWordCell {
  init(_ session: IOSRecoverySession, _ position: Int,
       passcodeBackDraft: Bool = false, inPhraseCard: Bool = false,
       readOnlyPhrase: Bool = false, enteredReview: Bool = false, restoreCard: Bool = false,
       alignsNumberToWord: Bool = false) {
    super.init(position: position,
      label: IOSNativeCopy.recoveryWord(position + 1),
      inPhraseCard: inPhraseCard, readOnlyPhrase: readOnlyPhrase, enteredReview: enteredReview, restoreCard: restoreCard,
      alignsNumberToWord: alignsNumberToWord || passcodeBackDraft, readWord: {
        let index = passcodeBackDraft
          ? try? session.passcodeBackWordIndex(at: position)
          : try? session.wordIndex(at: position)
        guard let index else { return nil }
        return session.dictionary[index]
      })
  }
  required init?(coder: NSCoder) { nil }
}
