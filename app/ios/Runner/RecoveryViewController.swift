import CoreText
import UIKit

enum IOSVaultIcon: String, CaseIterable {
  case back, check, close, info, lock, trash, warning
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
  static let recoveryKeepCurrent = "vault.native.recovery.keep_current"
  static let recoveryConfirm = "vault.native.recovery.confirm"
  static let recoveryConfirmationMismatch = "vault.native.recovery.confirmation_mismatch"
  static let recoveryConfirmationExhausted = "vault.native.recovery.confirmation_exhausted"
  static let recoveryCreateNewWallet = "vault.native.recovery.create_new_wallet"
  static let recoveryRestore = "vault.native.recovery.restore"
  static let recoverySave = "vault.native.recovery.save"
  static let recoveryBackupWritten = "vault.native.recovery.backup_written"
  static let recoveryStartingWordsWritten = "vault.native.recovery.starting_words_written"
  static let recoveryCancel = "vault.native.recovery.cancel"
  static let recoveryDiceUndo = "vault.native.recovery.dice_undo"
  static let recoveryDiceFinish = "vault.native.recovery.dice_finish"
  static let recoveryShowWords = "vault.native.recovery.show_words"
  static let recoveryWalletStartBack = "vault.native.recovery.wallet_start.back"
  static let recoveryWalletStartUnknown = "vault.native.recovery.wallet_start.unknown"
  static let recoveryWalletStartMonth = "vault.native.recovery.wallet_start.month"
  static let recoveryWalletStartHeight = "vault.native.recovery.wallet_start.height"
  static let recoveryWalletStartMonthPicker = "vault.native.recovery.wallet_start.month_picker"
  static let recoveryWalletStartHeightInput = "vault.native.recovery.wallet_start.height_input"
  static let recoveryWalletStartContinue = "vault.native.recovery.wallet_start.continue"
  static let phraseScreen = "vault.native.phrase.screen"
  static let phraseDone = "vault.native.phrase.done"
  static let phraseClose = "vault.native.phrase.close"
  static let retirementScreen = "vault.native.retirement.screen"
  static let retirementAcknowledge = "vault.native.retirement.acknowledge"
  static let retirementConfirm = "vault.native.retirement.confirm"
  static let retirementKeep = "vault.native.retirement.keep"

  static func recoveryWord(_ position: Int) -> String {
    "vault.native.recovery.word.\(position)"
  }

  static func recoveryDiceFace(_ face: Int) -> String {
    "vault.native.recovery.dice_face.\(face)"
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
  private let currentMonth: () -> UInt32
  private let cleanupFailure: () -> Void
  private var completion: ((Result<Void, IOSVaultFailure>) -> Void)?
  private var session: IOSRecoverySession?
  private var submission: IOSRecoverySubmission?
  private var showingPasscodeDraftWords = false
  private var showingPasscodeWalletStart = false
  private var seedPhrasePage = 0
  private var closed = false
  private var started = false
  private var disappearanceStarted = false
  private var disappeared = false
  private var dismissalScheduled = false
  private var returnCover: UIView?
  private var finishResult: Result<Void, IOSVaultFailure>?
  private var observers: [NSObjectProtocol] = []
  private weak var attachedWindow: UIWindow?
  private weak var attachedScene: UIWindowScene?
  private let shield = UIView()
  private let scroll = IOSNativeOverflowScrollView()
  private let column = UIStackView()
  private var inputTitle: UILabel?
  private weak var wordInputCard: UIStackView?
  private var prefixInput: UITextField?
  private var inputError: IOSRecoveryInputErrorView?
  private var updatingPrefixInput = false
  private var matches: UIStackView?
  private var positionChips: IOSRecoveryPositionChips?
  private weak var entryProgress: UILabel?
  private weak var suggestionRow: UIScrollView?
  private var entryHeader: UIStackView?
  private var scrollTop: NSLayoutConstraint!
  private var columnBottom: NSLayoutConstraint!
  private var scrollBottom: NSLayoutConstraint!
  private var restoreError: String?
  private var primary: UIButton?
  private var primaryBottom: NSLayoutConstraint?
  private var closeControl: UIButton?
  private var diceCountLabel: UILabel?
  private var diceMessageLabel: UILabel?
  private var diceMessageContainer: UIStackView?
  private var centeredStatus: IOSNativeStatusContent?
  private var diceFaceControls: [UIButton] = []
  private var diceUndoControl: UIButton?
  private var diceFinishControl: UIButton?
  private var walletStartMonthPicker: IOSWalletStartMonthPicker?
  private weak var walletStartHeightInput: IOSWalletStartHeightField?
  private var keyboardTopInView: CGFloat?
  private let entryAppearance = IOSNativeEntryAppearance()
  private let voiceOverNotice = IOSRecoveryVoiceOverNotice()

  #if DEBUG
  private var testCapture: (() -> CaptureState)?
  var testReviewFocus: ((UIView) -> Void)?
  var testScreenFocus: ((UIView) -> Void)?
  var testVoiceOverNotice: IOSRecoveryVoiceOverNotice { voiceOverNotice }
  convenience init(testMode: IOSRecoverySession.Mode, native: IOSRecoveryNative = IOSDirectRecoveryNative(),
                   committer: IOSRecoveryCommitter, capture: @escaping () -> CaptureState,
                   idle: IOSIdlePreferenceController = .shared,
                   currentMonth: @escaping () -> UInt32 = { IOSWalletStartSelection.localMonth() },
                   completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    self.init(mode: testMode, native: native, committer: committer, cleanupFailure: {},
      idle: idle, currentMonth: currentMonth, completion: completion)
    testCapture = capture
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
       currentMonth: @escaping () -> UInt32 = { IOSWalletStartSelection.localMonth() },
       completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    self.mode = mode
    self.idle = idle
    self.native = native
    self.committer = committer
    self.currentMonth = currentMonth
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
    columnBottom = column.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -32)
    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      scrollTop,
      scrollBottom,
      column.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
      column.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
      column.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
      columnBottom,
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
    if #available(iOS 17.0, *) {
      registerForTraitChanges([UITraitSceneCaptureState.self]) { (owner: IOSRecoveryViewController, _: UITraitCollection) in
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
    guard captureState() == .safe else { finish(.failure(captureFailure)); return }
    guard UIApplication.shared.applicationState == .active else { finish(.failure(.inactive)); return }
    do {
      try IOSRecoveryStyle.registerFonts()
      idle.beginSecret(owner: secretWakeOwner)
      let session = try IOSRecoverySession(
        mode: mode, native: native, currentMonth: currentMonth, cleanupFailure: cleanupFailure)
      self.session = session
      let submission = IOSRecoverySubmission(session: session, committer: committer)
      self.submission = submission
      configurePasscodeBack(for: submission)
      started = true
      try render()
      let entryContent = [scroll, entryHeader, primary].compactMap { $0 }
      entryAppearance.prepare(entryContent, over: view)
      guard displayIsSafe() else { finish(.failure(captureFailure)); return }
      column.accessibilityElementsHidden = false
      entryHeader?.accessibilityElementsHidden = false
      closeControl?.accessibilityElementsHidden = false
      primary?.accessibilityElementsHidden = false
      shield.isHidden = true
      entryAppearance.reveal(entryContent)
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
    if !closed { finish(.failure(closeFailure)) }
    super.viewWillDisappear(animated)
  }
  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    disappeared = true
    completeIfReady()
  }
  private var closeFailure: IOSVaultFailure {
    session?.phase == .confirmationExhausted ? .backupExhausted : .cancelled
  }
  func close() { precondition(Thread.isMainThread); finish(.failure(closeFailure)) }
  func interrupt() { precondition(Thread.isMainThread); interruptSetup() }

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
    case .revealing, .diceBase, .reviewingRestoredDraft: visibleWords = true
    case .entering: visibleWords = session.selectedCount > 0 || session.prefixLength > 0
    case .confirming: visibleWords = session.answerCount > 0 || session.prefixLength > 0
    case .committing: visibleWords = showingPasscodeDraftWords
    default: visibleWords = false
    }
    if visibleWords && shield.isHidden { finish(.failure(.recoveryScreenshotExposure)) }
  }
  private func displayIsSafe() -> Bool {
    captureState() == .safe && UIApplication.shared.applicationState == .active &&
      attachedScene?.activationState == .foregroundActive && attachedWindow === view.window && attachedScene === view.window?.windowScene
  }

  private func render(postFocus: Bool = true) throws {
    clearColumn()
    guard let session else { return }
    let focusTarget: UIView?
    switch session.phase {
    case .diceBase: focusTarget = try renderDiceBase(session)
    case .diceEntry: focusTarget = renderDiceEntry(session)
    case .revealing:
      focusTarget = addRecoveryBar(IOSNativeCopy.writeDownRecoveryWords, backLabel: IOSNativeCopy.cancel) { [weak self] in self?.close() }
      addSeedPhrasePage(session, notice: IOSNativeNoticeRow(text: IOSNativeCopy.writeDownRecoveryWordsWarning,
        icon: .warning, ink: IOSRecoveryStyle.warning, large: false))
      let written = addPinnedPrimary(
        seedPhrasePage == 0 ? IOSNativeCopy.nextSeedPhrasePage : IOSNativeCopy.wroteAllRecoveryWords,
        minimumHeight: 50) {
          self.mutate {
            if self.seedPhrasePage == 0 {
              self.seedPhrasePage = 1
            } else {
              self.seedPhrasePage = 0
              try session.beginConfirmation()
            }
            try self.render(); self.scroll.setContentOffset(.zero, animated: false)
          }
        }
      written.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryBackupWritten
    case .entering, .confirming: focusTarget = try renderInput(session)
    case .reviewingRestoredDraft: focusTarget = renderRestoredDraftReview(session)
    case .walletStart: focusTarget = renderWalletStart(session)
    case .backupConfirmed:
      focusTarget = addCenteredStatus(IOSNativeCopy.backupConfirmed, body: IOSNativeCopy.backupConfirmedDetail, icon: .check)
      let save = addPinnedPrimary(IOSNativeCopy.saveWallet) { self.mutate { try self.submitRecovery() } }
      save.accessibilityIdentifier = IOSNativeAccessibilityID.recoverySave
      addShowWordsAgain(session)
    case .confirmationExhausted:
      focusTarget = addCenteredStatus(IOSNativeCopy.backupNotConfirmed, body: IOSNativeCopy.confirmationExhausted, icon: .warning)
      centeredStatus?.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryConfirmationExhausted
      let restart = addPinnedPrimary(IOSNativeCopy.createNewWallet) { self.createNewWalletAfterExhaustion() }
      restart.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryCreateNewWallet
    case .readyToProtect:
      // The single Restore wallet action consumes this transient phase
      // synchronously. If rendering reaches it, fail closed instead of
      // exposing a second confirmation page.
      focusTarget = nil
      finish(.failure(.native))
    case .committing:
      if showingPasscodeWalletStart {
        focusTarget = renderWalletStart(session, resumesPasscode: true)
      } else if showingPasscodeDraftWords {
        focusTarget = addSetupHeading(
          mode == .restore ? IOSNativeCopy.checkRecoveryWords : IOSNativeCopy.writeDownRecoveryWords)
        addText(
          mode == .restore
            ? IOSNativeCopy.checkRecoveryWordsDetail
            : IOSNativeCopy.writeDownRecoveryWordsDetail)
        column.addArrangedSubview(wordGrid((0..<24).map {
          IOSRecoveryWordView(session, $0, passcodeBackDraft: true)
        }))
        let actionTitle = mode == .restore ? IOSNativeCopy.restoreWallet : IOSNativeCopy.saveWallet
        let action = addPinnedPrimary(actionTitle) { [weak self] in
          guard let self else { return }
          if self.mode == .restore {
            self.showingPasscodeDraftWords = false
            self.showingPasscodeWalletStart = true
            self.idle.endSecret(owner: self.secretWakeOwner)
            self.mutate { try self.render() }
          } else {
            guard self.submission?.resumePasscodeEntry() == true else { return }
            self.showingPasscodeDraftWords = false
            self.idle.endSecret(owner: self.secretWakeOwner)
            self.mutate { try self.render() }
          }
        }
        action.accessibilityIdentifier = mode == .restore
          ? IOSNativeAccessibilityID.recoveryRestore
          : IOSNativeAccessibilityID.recoverySave
      } else {
        focusTarget = addCenteredStatus(
          IOSNativeCopy.protectingVault, body: IOSNativeCopy.protectingVaultDetail)
      }
    case .closed: focusTarget = nil
    }
    if postFocus, let focusTarget { postScreenFocus(focusTarget) }
  }

  private func renderDiceBase(_ session: IOSRecoverySession) throws -> UIView {
    let heading = addRecoveryBar(IOSNativeCopy.wordsBeforeMixing, backLabel: IOSNativeCopy.cancel) { [weak self] in self?.close() }
    let body = IOSNativeTextLabel(size: 16, lineHeight: 24)
    body.text = IOSNativeCopy.wordsBeforeMixingDetail; body.textColor = IOSRecoveryStyle.body
    column.addArrangedSubview(body)
    addWordCard(session, notice: IOSNativeNoticeRow(text: IOSNativeCopy.wordsBeforeMixingRecordDetail,
      icon: .info, ink: IOSRecoveryStyle.secondary, large: true), title: nil)
    let written = addPinnedPrimary(IOSNativeCopy.wroteAllStartingWords, minimumHeight: 50) {
      self.mutate {
        try session.finishDiceBasePreview()
        try self.render()
        self.scroll.setContentOffset(.zero, animated: false)
      }
    }
    written.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryStartingWordsWritten
    return heading
  }

  private func renderDiceEntry(_ session: IOSRecoverySession) -> UIView {
    let heading = addSetupHeading(IOSNativeCopy.enterPhysicalDiceRolls)
    addText(IOSNativeCopy.enterPhysicalDiceRollsDetail)
    let countRow = stack(); countRow.axis = .horizontal; countRow.spacing = 12; countRow.alignment = .center
    let count = makeText("", size: 18, weight: "SemiBold"); count.textColor = IOSRecoveryStyle.body
    count.setContentHuggingPriority(.defaultLow, for: .horizontal)
    count.accessibilityTraits.insert(.updatesFrequently); diceCountLabel = count
    countRow.addArrangedSubview(count); column.addArrangedSubview(countRow)
    let message = makeText("", size: 16, weight: "Medium")
    let warning = UIStackView(); warning.axis = .horizontal; warning.spacing = 8; warning.alignment = .top
    let icon = UIImageView(image: IOSVaultIcon.warning.image)
    icon.tintColor = IOSRecoveryStyle.heading; icon.contentMode = .scaleAspectFit
    icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
    icon.heightAnchor.constraint(equalToConstant: 20).isActive = true; icon.isAccessibilityElement = false
    warning.addArrangedSubview(icon); warning.addArrangedSubview(message); warning.isHidden = true
    column.addArrangedSubview(warning); diceMessageLabel = message; diceMessageContainer = warning
    for (rowIndex, faces) in [[1, 2, 3], [4, 5, 6]].enumerated() {
      let row = stack()
      row.axis = .horizontal
      row.distribution = .fillEqually
      row.spacing = 8
      for face in faces {
        let control = IOSRecoveryDiceButton(face: face)
        control.addAction(UIAction { [weak self] _ in
          guard let self, !self.closed else { return }
          self.mutate {
            self.diceMessageLabel?.text = nil
            _ = try session.appendDice(UInt32(face))
            self.updateDiceEntryState(session)
          }
        }, for: .touchUpInside)
        control.accessibilityLabel = IOSNativeCopy.diceFace(face)
        control.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryDiceFace(face)
        diceFaceControls.append(control)
        row.addArrangedSubview(control)
      }
      column.addArrangedSubview(row)
      if rowIndex == 0 { column.setCustomSpacing(8, after: row) }
    }
    diceUndoControl = button(IOSNativeCopy.undoLastRoll, filled: false) {
      self.mutate {
        self.diceMessageLabel?.text = nil
        _ = try session.undoDice()
        self.updateDiceEntryState(session)
      }
    }
    diceUndoControl?.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryDiceUndo
    if let undo = diceUndoControl {
      undo.setContentHuggingPriority(.required, for: .horizontal)
      countRow.addArrangedSubview(undo)
    }
    diceFinishControl = addPinnedPrimary(IOSNativeCopy.mixAndShowWalletBackup) {
      self.mutate {
        switch try session.finishDice() {
        case .ready:
          try self.render()
          self.scroll.setContentOffset(.zero, animated: false)
        case .tooFew:
          self.diceMessageLabel?.text = IOSNativeCopy.enterMinimumDiceRolls(IOSRecoverySession.minimumDiceRolls)
          self.updateDiceEntryState(session)
        case .biased:
          self.diceMessageLabel?.text = session.diceRestartRequired
            ? IOSNativeCopy.diceSequenceUneven
            : IOSNativeCopy.diceFaceOverrepresented
          self.updateDiceEntryState(session)
        }
      }
    }
    diceFinishControl?.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryDiceFinish
    addText(IOSNativeCopy.diceCheckLimit)
    updateDiceEntryState(session)
    return heading
  }

  private func updateDiceEntryState(_ session: IOSRecoverySession) {
    guard !closed, session.phase == .diceEntry else { return }
    diceCountLabel?.text = IOSNativeCopy.diceRollCount(session.diceCount, minimum: IOSRecoverySession.minimumDiceRolls)
    diceMessageLabel?.isHidden = diceMessageLabel?.text?.isEmpty != false
    diceMessageContainer?.isHidden = diceMessageLabel?.isHidden != false
    let restart = session.diceRestartRequired
    for control in diceFaceControls {
      control.isEnabled = !restart && session.diceCount < IOSRecoverySession.maximumDiceRolls
    }
    diceUndoControl?.isEnabled = !restart && session.diceCount > 0
    diceFinishControl?.isEnabled = !restart && session.diceCount >= IOSRecoverySession.minimumDiceRolls
  }

  private func renderInput(_ session: IOSRecoverySession) throws -> UIView {
    let restoring = session.phase == .entering
    if restoring, session.selectedCount == 24, session.editingPosition == nil {
      return renderRestoreReview(session)
    }
    let heading: UILabel
    if !restoring {
      heading = addRecoveryBar(IOSNativeCopy.confirmBackup, backLabel: IOSNativeCopy.showWordsAgain,
                               identifier: IOSNativeAccessibilityID.recoveryShowWords) { [weak self] in
        self?.showWordsAgain(session)
      }
      let prompt = IOSNativeTextLabel(size: 17, weight: "SemiBold", lineHeight: 24)
      prompt.text = IOSNativeCopy.confirmBackupHeading
      prompt.textColor = IOSRecoveryStyle.heading; prompt.textAlignment = .center
      column.addArrangedSubview(prompt)
      let chips = IOSRecoveryPositionChips()
      positionChips = chips
      column.addArrangedSubview(chips)
      column.setCustomSpacing(16, after: chips)
      let draft = IOSNativeTextLabel(size: 17, weight: "SemiBold", lineHeight: 24)
      draft.text = IOSNativeCopy.confirmBackupSaved
      draft.textColor = IOSRecoveryStyle.heading; draft.textAlignment = .center
      let draftRow = UIStackView(arrangedSubviews: [draft])
      draftRow.isLayoutMarginsRelativeArrangement = true
      draftRow.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 38, bottom: 0, trailing: 38)
      column.addArrangedSubview(draftRow)
      column.setCustomSpacing(24, after: draftRow)
      if session.confirmationMismatch {
        let warning = IOSNativeNoticeRow(text: IOSNativeCopy.confirmationMismatch,
          icon: .warning, ink: IOSRecoveryStyle.error, large: true)
        warning.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryConfirmationMismatch
        column.addArrangedSubview(warning)
      }
    } else {
      heading = addRecoveryBar(IOSNativeCopy.restoreWallet) { [weak self] in self?.close() }
      let chips = IOSRecoveryPositionChips()
      positionChips = chips
      column.addArrangedSubview(chips)
      let editing = session.editingPosition
      let progress = IOSNativeTextLabel(size: editing == nil ? 16 : 17,
        weight: editing == nil ? "Medium" : "SemiBold", lineHeight: 24)
      progress.textAlignment = .center
      progress.textColor = editing == nil ? IOSRecoveryStyle.secondary : IOSRecoveryStyle.heading
      column.addArrangedSubview(progress)
      entryProgress = progress
      if let editing {
        let hint = IOSNativeTextLabel(size: 16, lineHeight: 24)
        hint.text = IOSNativeCopy.replaceWordHint(editing + 1)
        hint.textAlignment = .center; hint.textColor = IOSRecoveryStyle.secondary
        column.setCustomSpacing(4, after: progress)
        column.addArrangedSubview(hint)
        column.setCustomSpacing(20, after: hint)
      } else {
        column.setCustomSpacing(20, after: progress)
      }
    }
    heading.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryScreen
    let input = IOSRecoveryTextField()
    input.borderStyle = .none
    input.font = IOSRecoveryStyle.valueFont(24, compatibleWith: traitCollection)
    input.textAlignment = .center
    input.backgroundColor = IOSRecoveryStyle.base
    input.layer.cornerRadius = IOSRecoveryStyle.wordInputRadius
    input.layer.borderWidth = 2
    input.layer.borderColor = IOSRecoveryStyle.heading.resolvedColor(with: traitCollection).cgColor
    input.heightAnchor.constraint(greaterThanOrEqualToConstant: max(60, input.font!.lineHeight + 16)).isActive = true
    input.textColor = .clear
    input.tintColor = .clear
    input.preview = { [weak self] in
      guard let session = self?.session, let prefix = try? session.prefixText(), !prefix.isEmpty else { return ("", nil, 0) }
      let candidates = (try? session.candidates()) ?? []
      let cursor = self?.prefixInput.flatMap { input in
        input.selectedTextRange.map { input.offset(from: input.beginningOfDocument, to: $0.start) }
      } ?? prefix.count
      return (prefix, candidates.count == 1 ? session.dictionary[candidates[0]] : nil, cursor)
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
    // Keep secure entry while suppressing credential AutoFill heuristics.
    input.textContentType = .oneTimeCode
    input.restorationIdentifier = nil
    input.accessibilityLabel = IOSNativeCopy.recoveryWordInput
    input.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryWordInput
    input.returnKeyType = .next
    input.submitWord = { [weak self] in self?.acceptTypedWord() }
    input.addTarget(self, action: #selector(prefixChanged(_:)), for: .editingChanged)
    prefixInput = input
    addWordInputCard(input)
    let inputError = IOSRecoveryInputErrorView(restore: restoring)
    self.inputError = inputError
    column.addArrangedSubview(inputError)
    matches = stack()
    matches?.axis = .horizontal; matches?.spacing = 4
    installWordSuggestions()
    if restoring {
      if session.editingPosition != nil {
        let keep = button(IOSNativeCopy.keepCurrentWord, filled: false, outlined: true) {
          self.mutate {
            let position = session.editingPosition
            try session.keepCurrentWord()
            try self.refreshInput(postFocus: false)
            if let position {
              UIAccessibility.post(notification: .announcement, argument: IOSNativeCopy.wordKept(position + 1))
            }
          }
        }
        keep.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryKeepCurrent
        column.addArrangedSubview(keep)
      } else {
        let control = button(IOSNativeCopy.checkRecoveryWords, filled: true, minimumHeight: 50) {
          self.acceptTypedWord()
        }
        control.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryConfirm
        primary = control
        column.addArrangedSubview(control)
      }
    } else {
      let control = IOSRecoveryButton(title: IOSNativeCopy.confirmBackupAction, filled: true)
      control.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryConfirm
      control.heightAnchor.constraint(greaterThanOrEqualToConstant: 50).isActive = true
      control.addAction(UIAction { [weak self, weak control] _ in
        guard let self, let control, !self.closed, self.primary === control, control.isEnabled else { return }
        if session.answerCount < 3 { self.acceptTypedWord() }
        guard !self.closed, session.answerCount == 3 else { return }
        self.mutate {
          _ = try session.checkConfirmation()
          try self.render()
          self.scroll.setContentOffset(.zero, animated: false)
        }
      }, for: .touchUpInside)
      primary = control
      column.addArrangedSubview(control)
    }
    try refreshInput()
    if input.isEnabled { input.becomeFirstResponder() }
    return heading
  }

  private func addWordInputCard(_ input: IOSRecoveryTextField) {
    let row = UIStackView()
    row.axis = .horizontal; row.alignment = .center; row.spacing = 16
    row.isLayoutMarginsRelativeArrangement = true
    row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 8, leading: 24, bottom: 8, trailing: 24)
    row.backgroundColor = IOSRecoveryStyle.base
    row.layer.cornerRadius = 16
    row.layer.shadowColor = UIColor.black.cgColor
    row.layer.shadowRadius = 8
    row.layer.shadowOpacity = 0.08
    row.layer.shadowOffset = CGSize(width: 0, height: 2)
    row.heightAnchor.constraint(greaterThanOrEqualToConstant: 72).isActive = true
    let number = IOSNativeTextLabel(size: 17, lineHeight: 24)
    number.textColor = IOSRecoveryStyle.secondary
    number.setContentHuggingPriority(.required, for: .horizontal)
    number.setContentCompressionResistancePriority(.required, for: .horizontal)
    number.isAccessibilityElement = false
    inputTitle = number
    input.usesWordCard = true
    input.backgroundColor = .clear; input.layer.borderWidth = 0
    wordInputCard = row
    row.addArrangedSubview(number)
    row.addArrangedSubview(input)
    column.addArrangedSubview(row)
    column.setCustomSpacing(8, after: row)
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
    column.addArrangedSubview(bar)
    suggestionRow = bar
    column.setCustomSpacing(16, after: bar)
  }

  private func renderRestoreReview(_ session: IOSRecoverySession) -> UIView {
    let heading = addRecoveryBar(IOSNativeCopy.restoreWallet) { [weak self] in self?.close() }
    addRestoreReviewCard(session)
    primary = addPinnedPrimary(restoreError == nil ? IOSNativeCopy.restoreWallet : IOSNativeCopy.fixWordToContinue) {
      self.mutate {
        do {
          try session.beginConfirmation()
          try self.render()
          self.scroll.setContentOffset(.zero, animated: false)
        } catch IOSVaultFailure.corrupt where session.phase == .entering {
          self.restoreError = IOSNativeCopy.invalidRecoveryPhrase
          try self.render()
        }
      }
    }
    primary?.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryRestore
    primary?.isEnabled = restoreError == nil
    return heading
  }

  private func renderRestoredDraftReview(_ session: IOSRecoverySession) -> UIView {
    let heading = addRecoveryBar(IOSNativeCopy.restoreWallet) { [weak self] in self?.close() }
    addRestoreReviewCard(session)
    let restore = addPinnedPrimary(IOSNativeCopy.restoreWallet) {
      self.mutate {
        try session.returnToWalletStart()
        try self.render()
        self.scroll.setContentOffset(.zero, animated: false)
      }
    }
    restore.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryRestore
    return heading
  }

  private func addRestoreReviewCard(_ session: IOSRecoverySession) {
    if let restoreError {
      column.addArrangedSubview(IOSNativeNoticeRow(text: restoreError, icon: .warning,
        ink: IOSRecoveryStyle.error, large: true))
    } else {
      let detail = IOSNativeTextLabel(size: 16, lineHeight: 24)
      detail.text = IOSNativeCopy.checkRecoveryWordsDetail
      detail.textColor = IOSRecoveryStyle.body
      column.addArrangedSubview(detail)
    }
    let cells = (0..<24).map { position in
      IOSRecoveryWordView(session, position, inPhraseCard: true) {
        self.mutate {
          try session.beginEditing(at: position)
          try self.render()
        }
      }
    }
    column.addArrangedSubview(IOSSeedPhraseCard(title: IOSNativeCopy.checkRecoveryWords, cells: cells))
    if displayIsSafe() { voiceOverNotice.announceIfNeeded() }
  }

  private func renderWalletStart(
    _ session: IOSRecoverySession,
    resumesPasscode: Bool = false
  ) -> UIView {
    idle.beginSecret(owner: secretWakeOwner)
    let heading = addBackTaskHeading(IOSNativeCopy.restoreWallet) {
      if resumesPasscode {
        self.showingPasscodeWalletStart = false
        self.showingPasscodeDraftWords = true
        self.idle.beginSecret(owner: self.secretWakeOwner)
        self.mutate {
          try self.render()
          self.scroll.setContentOffset(.zero, animated: false)
        }
      } else {
        self.mutate {
          try session.showRestoredWords()
          self.idle.beginSecret(owner: self.secretWakeOwner)
          try self.render()
          self.scroll.setContentOffset(.zero, animated: false)
        }
      }
    }
    let title = IOSNativeTitleLabel(size: 28)
    title.text = IOSNativeCopy.walletStartTitle
    title.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryScreen
    column.addArrangedSubview(title)
    column.setCustomSpacing(10, after: title)
    let body = addText(IOSNativeCopy.walletStartBody)
    body.textColor = IOSRecoveryStyle.secondary
    column.setCustomSpacing(24, after: body)

    let choices = IOSWalletStartChoiceGroup()
    let unknown = IOSWalletStartChoiceControl(
      title: IOSNativeCopy.walletStartUnknown,
      identifier: IOSNativeAccessibilityID.recoveryWalletStartUnknown)
    let month = IOSWalletStartChoiceControl(
      title: IOSNativeCopy.walletStartMonthAndYear,
      identifier: IOSNativeAccessibilityID.recoveryWalletStartMonth)
    let localMonth = currentMonth()
    month.isEnabled = IOSWalletStartChoice.isCanonicalMonth(localMonth)
      && localMonth >= IOSWalletStartChoice.minimumMonth
    let height = IOSWalletStartChoiceControl(
      title: IOSNativeCopy.walletStartBlockHeight,
      identifier: IOSNativeAccessibilityID.recoveryWalletStartHeight)
    choices.addChoice(unknown); choices.addChoice(month); choices.addChoice(height, separator: false)
    column.addArrangedSubview(choices)

    let continueButton = addPinnedPrimary(IOSNativeCopy.walletStartContinue) {
      self.mutate {
        guard (try? session.walletStartSelection.validatedChoice()) != nil else {
          self.primary?.isEnabled = false
          return
        }
        if resumesPasscode {
          let choice = try session.walletStartSelection.validatedChoice()
          self.idle.endSecret(owner: self.secretWakeOwner)
          guard self.submission?.resumeRestoredPasscodeEntry(walletStart: choice) == true else {
            throw IOSVaultFailure.cancelled
          }
          self.showingPasscodeWalletStart = false
          try self.render()
        } else {
          try self.submitRecovery()
        }
      }
    }
    continueButton.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryWalletStartContinue

    func updateContinue() {
      continueButton.isEnabled = (try? session.walletStartSelection.validatedChoice()) != nil
    }
    func updateChoices() {
      unknown.isSelected = session.walletStartSelection.mode == .unknown
      month.isSelected = session.walletStartSelection.mode == .month
      height.isSelected = session.walletStartSelection.mode == .height
      updateContinue()
    }
    unknown.addAction(UIAction { [weak self] _ in
      guard let self else { return }
      self.mutate { session.walletStartSelection.selectUnknown(); try self.render() }
    }, for: .touchUpInside)
    month.addAction(UIAction { [weak self] _ in
      guard let self else { return }
      self.mutate { session.walletStartSelection.selectMonth(); try self.render() }
    }, for: .touchUpInside)
    height.addAction(UIAction { [weak self] _ in
      guard let self else { return }
      self.mutate { session.walletStartSelection.selectHeight(); try self.render() }
    }, for: .touchUpInside)

    switch session.walletStartSelection.mode {
    case .unknown: break
    case .month:
      let current = currentMonth()
      if IOSWalletStartChoice.isCanonicalMonth(current), current >= IOSWalletStartChoice.minimumMonth {
        let pickerRow = IOSWalletStartMonthRow(
          month: session.walletStartSelection.month,
          initialMonth: session.walletStartSelection.month ?? current,
          minimum: IOSWalletStartChoice.minimumMonth,
          maximum: current)
        pickerRow.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryWalletStartMonthPicker
        column.addArrangedSubview(pickerRow)
        let picker = pickerRow.picker
        walletStartMonthPicker = picker
        pickerRow.confirmed = { [weak self, weak continueButton, weak pickerRow] value in
          guard let self, let continueButton, let pickerRow, !self.closed else { return }
          guard session.walletStartSelection.setMonth(value) else { return }
          pickerRow.update(month: value)
          continueButton.isEnabled = (try? session.walletStartSelection.validatedChoice()) != nil
        }
        pickerRow.expandedChanged = { [weak self, weak continueButton, weak pickerRow] expanded in
          guard let self, let continueButton, let pickerRow, !self.closed else { return }
          continueButton.isEnabled = !expanded
            && (try? session.walletStartSelection.validatedChoice()) != nil
          guard expanded else { return }
          self.view.layoutIfNeeded()
          var rect = pickerRow.confirmationFrame(in: self.scroll)
          rect = rect.inset(by: UIEdgeInsets(top: -16, left: 0, bottom: -40, right: 0))
          self.scroll.scrollRectToVisible(
            rect, animated: !UIAccessibility.isReduceMotionEnabled)
        }
        let help = addText(IOSNativeCopy.walletStartMonthHelp)
        help.textColor = IOSRecoveryStyle.secondary
      }
    case .height:
      let input = IOSWalletStartHeightField(text: session.walletStartSelection.heightText)
      walletStartHeightInput = input
      input.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryWalletStartHeightInput
      input.changed = { [weak self, weak continueButton] text in
        guard let self, let continueButton, !self.closed else { return false }
        let accepted = session.walletStartSelection.replaceHeightText(text)
        if accepted {
          continueButton.isEnabled = (try? session.walletStartSelection.validatedChoice()) != nil
        }
        return accepted
      }
      column.addArrangedSubview(input)
      let help = addText(IOSNativeCopy.walletStartHeightHelp)
      help.textColor = IOSRecoveryStyle.secondary
      _ = input.becomeFirstResponder()
    }
    updateChoices()
    return heading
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
    let replaced = session.editingPosition
    let acceptedPosition = try session.inputPosition() ?? 0
    try session.select(index)
    inputError?.hide()
    restoreError = nil
    updatingPrefixInput = true
    prefixInput?.text = ""
    updatingPrefixInput = false
    try refreshInput(postFocus: replaced == nil)
    if let replaced {
      if let target = column.arrangedSubviews.compactMap({ $0 as? IOSSeedPhraseCard }).first {
        postReviewFocus(target)
      }
      UIAccessibility.post(notification: .announcement, argument: IOSNativeCopy.wordReplaced(replaced + 1))
    } else if announceEntry {
      UIAccessibility.post(notification: .announcement, argument: IOSNativeCopy.wordAccepted(acceptedPosition + 1))
    }
  }

  private func createNewWalletAfterExhaustion() {
    guard !closed, let old = session, old.phase == .confirmationExhausted else { return }
    guard displayIsSafe() else { finish(.failure(captureFailure)); return }
    do {
      // The creation flow still owns its original empty-storage admission.
      // No Save was admitted: retire UI buffers, then request a fresh Rust draft.
      if case .failure(let failure) = old.close() { throw failure }
      let fresh = try IOSRecoverySession(
        mode: mode, native: native, currentMonth: currentMonth, cleanupFailure: cleanupFailure)
      session = fresh
      let submission = IOSRecoverySubmission(session: fresh, committer: committer)
      self.submission = submission
      configurePasscodeBack(for: submission)
      try render()
      scroll.setContentOffset(.zero, animated: false)
    } catch { finish(.failure(error as? IOSVaultFailure ?? .native)) }
  }

  private func submitRecovery() throws {
    showingPasscodeDraftWords = false
    showingPasscodeWalletStart = false
    idle.endSecret(owner: secretWakeOwner)
    try submission?.submit { self.finish($0) }
    if !closed { try render() }
  }
  private func addWordCard(_ session: IOSRecoverySession, notice: UIView, title: String?) {
    columnBottom.constant = -16
    column.addArrangedSubview(notice)
    column.setCustomSpacing(20, after: notice)
    if displayIsSafe() { voiceOverNotice.announceIfNeeded() }
    column.addArrangedSubview(IOSSeedPhraseCard(title: title,
      cells: (0..<24).map { IOSRecoveryWordView(session, $0, inPhraseCard: true) }))
  }

  private func addSeedPhrasePage(_ session: IOSRecoverySession, notice: UIView) {
    columnBottom.constant = -16
    column.addArrangedSubview(IOSSeedPhraseIntro(body: IOSNativeCopy.writeDownRecoveryWordsPaper))
    column.setCustomSpacing(20, after: column.arrangedSubviews.last!)
    if displayIsSafe() { voiceOverNotice.announceIfNeeded() }
    let start = seedPhrasePage * 12
    let card = IOSSeedPhraseCard(
      page: seedPhrasePage,
      cells: (start..<(start + 12)).map {
        IOSRecoveryWordView(session, $0, inPhraseCard: true, compactPhrasePage: true)
      },
      pageChanged: { [weak self] page in
        guard let self, page != self.seedPhrasePage else { return }
        self.seedPhrasePage = page
        self.mutate {
          try self.render()
          self.scroll.setContentOffset(.zero, animated: false)
        }
      })
    column.addArrangedSubview(card)
    column.setCustomSpacing(20, after: card)
    column.addArrangedSubview(notice)
  }

  private func wordGrid(_ cells: [UIView]) -> IOSSecretWordGrid {
    if !cells.isEmpty, displayIsSafe() { voiceOverNotice.announceIfNeeded() }
    return IOSSecretWordGrid(cells)
  }

  private func showWordsAgain(_ session: IOSRecoverySession) {
    seedPhrasePage = 0
    mutate { try session.showWordsAgain(); try render(); scroll.setContentOffset(.zero, animated: false) }
  }

  private func addShowWordsAgain(_ session: IOSRecoverySession) {
    let action = button(IOSNativeCopy.showWordsAgain, filled: false) {
      self.showWordsAgain(session)
    }
    action.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryShowWords
    if let centeredStatus { centeredStatus.addSecondaryAction(action) } else { column.addArrangedSubview(action) }
  }

  private func refreshInput(postFocus: Bool = true) throws {
    guard let session, !closed else { return }
    let restoring = session.phase == .entering
    if restoring, session.selectedCount == 24, session.editingPosition == nil {
      try render(postFocus: postFocus); scroll.setContentOffset(.zero, animated: false); return
    }
    suggestionRow?.isHidden = false
    if restoring, let position = try session.inputPosition() {
      let editing = session.editingPosition != nil
      let start = min(21, max(0, position - 1))
      let positions = editing ? [position] : Array(start..<(start + 3))
      positionChips?.update(positions, current: position - (editing ? position : start))
      inputTitle?.text = String(format: "%02d", position + 1)
      entryProgress?.text = editing
        ? IOSNativeCopy.replaceWord(position + 1)
        : IOSNativeCopy.wordEntryProgress(count: session.selectedCount, next: position + 1)
      (primary as? IOSRecoveryButton)?.updateTitle(
        position == 23 ? IOSNativeCopy.checkRecoveryWords : IOSNativeCopy.nextWord(position + 2),
        chevron: position != 23)
    } else if let chips = positionChips {
      let positions = try (0..<3).compactMap { try session.confirmationRequestedPosition(at: $0) }
      chips.update(positions, current: session.answerCount)
      let position = try session.confirmationPosition()
      inputTitle?.text = position.map { String(format: "%02d", $0 + 1) }
      prefixInput?.accessibilityLabel = position.map { IOSNativeCopy.enterWord($0 + 1) } ?? IOSNativeCopy.threeWordsEntered
      (primary as? IOSRecoveryButton)?.updateTitle(
        session.answerCount < 2 && positions.count == 3
          ? IOSNativeCopy.nextWord(positions[session.answerCount + 1] + 1)
          : IOSNativeCopy.confirmBackupAction,
        chevron: session.answerCount < 2)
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
    prefixInput?.isEnabled = restoring
      ? session.editingPosition != nil || session.selectedCount < 24
      : session.answerCount < 3
    let confirmationComplete = !restoring && session.answerCount == 3
    prefixInput?.isHidden = confirmationComplete
    wordInputCard?.isHidden = confirmationComplete
    primary?.accessibilityHint = confirmationComplete ? IOSNativeCopy.threeWordsEntered : nil
    matches?.isHidden = false
    if confirmationComplete { prefixInput?.resignFirstResponder() }
    let exact = prefixInput?.text.map { session.dictionary.contains($0) } ?? false
    primary?.isEnabled = confirmationComplete || candidates.count == 1 || exact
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
    let updates = {
      // Unlike recovery words, a numeric height has no Return key to dismiss
      // its keyboard. Keep its primary action reachable throughout editing.
      let dockOverlap = self.walletStartHeightInput == nil ? 0 :
        keyboard.map { max(0, self.view.safeAreaLayoutGuide.layoutFrame.maxY - $0.minY) } ?? 0
      self.primaryBottom?.constant = -16 - dockOverlap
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
    if let height = walletStartHeightInput { target = height }
    else if session?.phase == .confirming, primary?.isEnabled == true { target = primary }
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
    showingPasscodeDraftWords = false
    showingPasscodeWalletStart = false
    shield.isHidden = false
    column.accessibilityElementsHidden = true
    clearColumn()
    idle.endSecret(owner: secretWakeOwner)
    observers.forEach(NotificationCenter.default.removeObserver); observers.removeAll()
    let complete: (Result<Void, IOSVaultFailure>) -> Void = { cleanup in
      self.session = nil; self.submission = nil
      if case .success = cleanup { self.finishResult = result }
      else { self.cleanupFailure(); self.finishResult = .failure(.storage) }
      self.completeIfReady()
    }
    if let submission { submission.cancel(completion: complete) }
    else { complete(session?.close() ?? .success(())) }
  }

  private func configurePasscodeBack(for submission: IOSRecoverySubmission) {
    submission.setPasscodeBackHandler { [weak self, weak submission] in
      guard let self, self.submission === submission, !self.closed,
            self.session?.phase == .committing else { return }
      guard self.displayIsSafe() else {
        self.finish(.failure(self.captureFailure))
        return
      }
      if self.mode == .restore {
        self.showingPasscodeWalletStart = true
      } else {
        self.showingPasscodeDraftWords = true
        self.idle.beginSecret(owner: self.secretWakeOwner)
      }
      self.mutate {
        try self.render()
        self.scroll.setContentOffset(.zero, animated: false)
      }
    }
  }
  private func completeIfReady() {
    guard let result = finishResult, completion != nil else { return }
    if disappearanceStarted && !disappeared { return }
    if disappeared || presentingViewController == nil {
      let callback = completion; completion = nil
      callback?(result)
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
    guard !closed else { return }
    do { try session?.requireLive(); try action() }
    catch { finish(.failure(error as? IOSVaultFailure ?? .native)) }
  }
  private func postReviewFocus(_ target: UIView) {
    DispatchQueue.main.async { [weak self, weak target] in
      guard let self, let target, !self.closed, let session = self.session,
            session.phase == .entering,
            self.viewIfLoaded?.window != nil, target.isDescendant(of: self.view), self.displayIsSafe()
      else { return }
      #if DEBUG
      if let testReviewFocus = self.testReviewFocus { testReviewFocus(target); return }
      #endif
      UIAccessibility.post(notification: .layoutChanged, argument: target)
    }
  }
  private func postScreenFocus(_ target: UIView) {
    DispatchQueue.main.async { [weak self, weak target] in
      guard let self, let target, !self.closed, let session = self.session,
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
    entryAppearance.conceal()
    columnBottom.constant = -32
    centeredStatus = nil
    diceMessageContainer = nil
    updatingPrefixInput = true
    clear(matches)
    (prefixInput as? IOSRecoveryTextField)?.concealPreview()
    prefixInput?.text = ""
    prefixInput?.resignFirstResponder()
    prefixInput = nil
    walletStartHeightInput?.resignFirstResponder()
    walletStartHeightInput = nil
    keyboardTopInView = nil
    scroll.contentInset.bottom = 0
    scroll.verticalScrollIndicatorInsets.bottom = 0
    updatingPrefixInput = false
    closeControl?.removeFromSuperview(); closeControl = nil
    primary?.removeFromSuperview()
    primaryBottom?.isActive = false
    primaryBottom = nil
    scrollBottom.isActive = false
    scrollBottom = scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
    scrollBottom.isActive = true
    entryHeader?.accessibilityElementsHidden = true
    entryHeader?.removeFromSuperview(); entryHeader = nil
    scrollTop.isActive = false
    scrollTop = scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor)
    scrollTop.isActive = true
    scroll.accessibilityElements = nil
    column.arrangedSubviews.compactMap { $0 as? IOSWalletStartMonthRow }.forEach { $0.retire() }
    clear(column); inputTitle = nil; entryProgress = nil; inputError = nil; matches = nil
    positionChips = nil; suggestionRow = nil; primary = nil
    diceCountLabel = nil; diceMessageLabel = nil; diceMessageContainer = nil; diceFaceControls.removeAll()
    diceUndoControl = nil; diceFinishControl = nil
    walletStartMonthPicker = nil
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
  private func addCenteredStatus(_ title: String, body: String, icon: IOSVaultIcon = .lock) -> UILabel {
    _ = addTaskHeading("")
    let status = IOSNativeStatusContent(title: title, body: body, icon: icon)
    centeredStatus = status
    column.addArrangedSubview(status)
    let height = status.heightAnchor.constraint(greaterThanOrEqualTo: scroll.frameLayoutGuide.heightAnchor, constant: -48)
    height.priority = .defaultHigh; height.isActive = true
    status.titleLabel.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryScreen
    return status.titleLabel
  }
  private func addTaskHeading(_ title: String) -> UILabel {
    let row = IOSSecretWordHeader(title: title, closeLabel: IOSNativeCopy.cancel) { [weak self] in self?.close() }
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
  private func addRecoveryBar(_ title: String, backLabel: String? = nil,
                              identifier: String = IOSNativeAccessibilityID.recoveryCancel,
                              action: @escaping () -> Void) -> UILabel {
    let bar = IOSRecoveryTitleBar(title: title, actionLabel: backLabel ?? IOSNativeCopy.cancel,
                                  leading: backLabel != nil, action: action)
    bar.translatesAutoresizingMaskIntoConstraints = false
    bar.accessibilityElementsHidden = column.accessibilityElementsHidden
    bar.control.accessibilityIdentifier = identifier
    bar.titleLabel.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryScreen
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

  private func addBackTaskHeading(_ title: String, action: @escaping () -> Void) -> UILabel {
    let row = IOSRecoveryTitleBar(title: title, actionLabel: IOSNativeCopy.walletPINBack,
                                  leading: true, action: action)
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
    closeControl = row.control
    row.control.accessibilityIdentifier = IOSNativeAccessibilityID.recoveryWalletStartBack
    return row.titleLabel
  }
  private func addPinnedPrimary(_ title: String, minimumHeight: CGFloat = 56, action: @escaping () -> Void) -> UIButton {
    let value = IOSRecoveryButton(title: title, filled: true)
    value.heightAnchor.constraint(greaterThanOrEqualToConstant: minimumHeight).isActive = true
    value.addAction(UIAction { [weak self, weak value] _ in
      guard let self, let value, !self.closed, self.primary === value else { return }
      action()
    }, for: .touchUpInside)
    value.translatesAutoresizingMaskIntoConstraints = false
    value.accessibilityElementsHidden = column.accessibilityElementsHidden
    view.insertSubview(value, belowSubview: shield)
    primary = value
    scrollBottom.isActive = false
    scrollBottom = scroll.bottomAnchor.constraint(equalTo: value.topAnchor, constant: -16)
    let bottom = value.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16)
    primaryBottom = bottom
    NSLayoutConstraint.activate([
      value.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
      value.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
      bottom, scrollBottom,
    ])
    return value
  }
  private func button(_ title: String, filled: Bool, outlined: Bool = false, minimumHeight: CGFloat? = nil,
                      action: @escaping () -> Void) -> UIButton {
    let button = IOSRecoveryButton(title: title, filled: filled, outlined: outlined)
    button.heightAnchor.constraint(greaterThanOrEqualToConstant: minimumHeight ?? (filled ? 56 : outlined ? 50 : 48)).isActive = true
    button.addAction(UIAction { [weak self, weak button] _ in
      guard let self, let button, !self.closed, button.isEnabled, button.isDescendant(of: self.view) else { return }
      action()
    }, for: .touchUpInside)
    return button
  }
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

    let errorColor = IOSRecoveryStyle.error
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

  init(title: String, actionLabel: String, leading: Bool, action: @escaping () -> Void) {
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
    balance.widthAnchor.constraint(equalToConstant: 44).isActive = true
    control.widthAnchor.constraint(equalToConstant: 44).isActive = true
    control.heightAnchor.constraint(equalToConstant: 50).isActive = true
    heightAnchor.constraint(greaterThanOrEqualToConstant: 74).isActive = true
    [leading ? control : balance, titleLabel, leading ? balance : control].forEach(addArrangedSubview)
    heightAnchor.constraint(greaterThanOrEqualTo: titleLabel.heightAnchor, constant: 24).isActive = true
  }

  required init(coder: NSCoder) { fatalError("State restoration is unavailable") }
}

final class IOSSeedPhraseCard: UIStackView {
  init(title: String?, cells: [UIView]) {
    super.init(frame: .zero)
    configureCard(title: title, cells: cells, maxColumns: 3)
  }

  init(page: Int, cells: [UIView], pageChanged: @escaping (Int) -> Void) {
    super.init(frame: .zero)
    precondition((0...1).contains(page) && cells.count == 12)
    let heading = IOSNativeTextLabel(size: 18, weight: "SemiBold", lineHeight: 26, tracking: -0.24)
    heading.text = IOSNativeCopy.seedPhrasePage(page)
    heading.textColor = IOSRecoveryStyle.phraseWord
    heading.accessibilityTraits.insert(.header)
    let pages = IOSSeedPhrasePageIndicator(page: page, changed: pageChanged)
    let pageHeader = UIStackView(arrangedSubviews: [heading, pages])
    pageHeader.axis = .horizontal
    pageHeader.alignment = .center
    pageHeader.spacing = 16
    heading.setContentHuggingPriority(.defaultLow, for: .horizontal)
    pages.setContentHuggingPriority(.required, for: .horizontal)
    configureCard(title: nil, cells: cells, maxColumns: 2, pageHeader: pageHeader,
                  columnMajor: true)
  }

  private func configureCard(
    title: String?, cells: [UIView], maxColumns: Int, pageHeader: UIView? = nil,
    columnMajor: Bool = false
  ) {
    axis = .vertical; spacing = columnMajor ? 16 : 24
    isLayoutMarginsRelativeArrangement = true
    directionalLayoutMargins = NSDirectionalEdgeInsets(
      top: columnMajor ? 24 : 32, leading: 24, bottom: columnMajor ? 24 : 32, trailing: 24)
    backgroundColor = IOSRecoveryStyle.phraseCard
    layer.cornerRadius = 32
    layer.shadowColor = UIColor.black.cgColor
    layer.shadowOpacity = 0.10
    layer.shadowRadius = 8
    layer.shadowOffset = CGSize(width: 0, height: 2)
    if let pageHeader {
      addArrangedSubview(pageHeader)
    } else if let title {
      let heading = IOSNativeTextLabel(size: 18, weight: "SemiBold", lineHeight: 26, tracking: -0.24)
      heading.text = title; heading.textColor = IOSRecoveryStyle.phraseWord
      heading.accessibilityTraits.insert(.header)
      addArrangedSubview(heading)
      heightAnchor.constraint(greaterThanOrEqualToConstant: 488).isActive = true
    }
    addArrangedSubview(IOSSecretWordGrid(cells, inPhraseCard: true,
      maxColumns: maxColumns, columnMajor: columnMajor))
  }

  required init(coder: NSCoder) { fatalError("State restoration is unavailable") }
}

final class IOSSeedPhraseIntro: UIStackView {
  init(body: String) {
    super.init(frame: .zero)
    axis = .vertical
    alignment = .fill
    spacing = 12
    let title = IOSNativeTitleLabel(size: 28)
    title.text = IOSNativeCopy.phraseTitle
    title.textAlignment = .center
    title.accessibilityTraits.insert(.header)
    let detail = IOSNativeTextLabel(size: 14, lineHeight: 20)
    detail.text = body
    detail.textColor = IOSRecoveryStyle.body
    detail.textAlignment = .center
    detail.numberOfLines = 0
    addArrangedSubview(title)
    addArrangedSubview(detail)
  }
  required init(coder: NSCoder) { fatalError("State restoration is unavailable") }
}

final class IOSSeedPhrasePageIndicator: UIControl {
  private let track = CAShapeLayer()
  private let progress = CAShapeLayer()
  private let changed: (Int) -> Void
  private(set) var page: Int

  init(page: Int, changed: @escaping (Int) -> Void) {
    precondition((0...1).contains(page))
    self.page = page
    self.changed = changed
    super.init(frame: .zero)
    isAccessibilityElement = true
    accessibilityLabel = IOSNativeCopy.phraseTitle
    accessibilityTraits = [.adjustable, .button]
    widthAnchor.constraint(equalToConstant: 44).isActive = true
    heightAnchor.constraint(equalToConstant: 44).isActive = true
    [track, progress].forEach {
      $0.fillColor = UIColor.clear.cgColor
      $0.lineWidth = 5
      $0.lineCap = .round
      layer.addSublayer($0)
    }
    track.strokeColor = IOSRecoveryStyle.phraseNumber.withAlphaComponent(0.35).cgColor
    progress.strokeColor = IOSRecoveryStyle.success.cgColor
    addAction(UIAction { [weak self] _ in
      guard let self else { return }
      self.changed(self.page == 0 ? 1 : 0)
    }, for: .touchUpInside)
    updateAccessibility()
  }
  required init?(coder: NSCoder) { nil }
  override func layoutSubviews() {
    super.layoutSubviews()
    let ring = bounds.insetBy(dx: 4, dy: 4)
    let path = UIBezierPath(ovalIn: ring).cgPath
    track.path = path
    progress.path = path
    progress.strokeEnd = page == 0 ? 0.5 : 1
  }
  override func accessibilityIncrement() {
    guard page == 0 else { return }
    changed(1)
  }
  override func accessibilityDecrement() {
    guard page == 1 else { return }
    changed(0)
  }
  private func updateAccessibility() {
    accessibilityValue = IOSNativeCopy.seedPhrasePage(page)
    accessibilityHint = page == 0 ? IOSNativeCopy.nextSeedPhrasePage : IOSNativeCopy.walletPINBack
  }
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

final class IOSWalletStartChoiceGroup: UIStackView {
  override init(frame: CGRect) {
    super.init(frame: frame)
    axis = .vertical; spacing = 0
    backgroundColor = IOSRecoveryStyle.base
    layer.cornerRadius = IOSRecoveryStyle.surfaceRadius
    isLayoutMarginsRelativeArrangement = true
    directionalLayoutMargins = NSDirectionalEdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16)
  }
  required init(coder: NSCoder) { fatalError("State restoration is unavailable") }
  func addChoice(_ choice: IOSWalletStartChoiceControl, separator: Bool = true) {
    addArrangedSubview(choice)
    guard separator else { return }
    let divider = UIView(); divider.backgroundColor = IOSRecoveryStyle.divider
    divider.heightAnchor.constraint(equalToConstant: 1).isActive = true
    addArrangedSubview(divider)
  }
}

final class IOSWalletStartChoiceControl: UIControl {
  private let titleLabel = IOSNativeTextLabel(size: 16, lineHeight: 22)
  private let indicator = UIView()
  private let check = UIImageView(image: IOSVaultIcon.check.image)

  override var isSelected: Bool {
    didSet {
      indicator.backgroundColor = isSelected ? IOSRecoveryStyle.heading : .clear
      indicator.layer.borderColor = (isSelected ? UIColor.clear : IOSRecoveryStyle.secondary)
        .resolvedColor(with: traitCollection).cgColor
      check.isHidden = !isSelected
      updateAccessibilityState()
    }
  }
  override var isEnabled: Bool {
    didSet {
      titleLabel.textColor = isEnabled ? IOSRecoveryStyle.heading : IOSRecoveryStyle.secondary
      updateAccessibilityState()
    }
  }

  init(title: String, identifier: String) {
    super.init(frame: .zero)
    accessibilityIdentifier = identifier
    isAccessibilityElement = true
    accessibilityLabel = title
    titleLabel.text = title; titleLabel.textColor = IOSRecoveryStyle.heading
    titleLabel.isUserInteractionEnabled = false
    indicator.layer.borderWidth = 1.5; indicator.layer.cornerRadius = 11
    indicator.isUserInteractionEnabled = false
    check.tintColor = IOSRecoveryStyle.ground; check.contentMode = .scaleAspectFit
    check.isHidden = true; check.isAccessibilityElement = false
    [titleLabel, indicator].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; addSubview($0) }
    check.translatesAutoresizingMaskIntoConstraints = false; indicator.addSubview(check)
    NSLayoutConstraint.activate([
      heightAnchor.constraint(greaterThanOrEqualToConstant: 52),
      titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
      titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
      titleLabel.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 8),
      titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -8),
      indicator.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 12),
      indicator.trailingAnchor.constraint(equalTo: trailingAnchor), indicator.centerYAnchor.constraint(equalTo: centerYAnchor),
      indicator.widthAnchor.constraint(equalToConstant: 22), indicator.heightAnchor.constraint(equalToConstant: 22),
      check.centerXAnchor.constraint(equalTo: indicator.centerXAnchor), check.centerYAnchor.constraint(equalTo: indicator.centerYAnchor),
      check.widthAnchor.constraint(equalToConstant: 14), check.heightAnchor.constraint(equalToConstant: 14),
    ])
    isSelected = false
  }
  required init?(coder: NSCoder) { nil }
  private func updateAccessibilityState() {
    var traits: UIAccessibilityTraits = [.button]
    if isSelected { traits.insert(.selected) }
    if !isEnabled { traits.insert(.notEnabled) }
    accessibilityTraits = traits
    accessibilityValue = isSelected ? IOSNativeCopy.checked : IOSNativeCopy.unchecked
  }
  override func accessibilityActivate() -> Bool {
    guard isEnabled else { return false }
    sendActions(for: .touchUpInside)
    return true
  }
  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    isSelected = isSelected
  }
}

final class IOSWalletStartMonthRow: UIStackView {
  private let value = IOSNativeTextLabel(size: 16, lineHeight: 22)
  private var confirmedMonth: UInt32?
  private let latestAllowedMonth: UInt32
  let picker: IOSWalletStartMonthPicker
  private let pickerToolbar = UIToolbar()
  private var tapTarget: IOSWalletStartMonthTapTarget?
  var confirmed: ((UInt32) -> Void)?
  var expandedChanged: ((Bool) -> Void)?

  init(month: UInt32?, initialMonth: UInt32, minimum: UInt32, maximum: UInt32) {
    confirmedMonth = month
    latestAllowedMonth = maximum
    picker = IOSWalletStartMonthPicker(minimum: minimum, maximum: maximum, selected: initialMonth)
    super.init(frame: .zero)
    axis = .vertical; spacing = 0
    backgroundColor = IOSRecoveryStyle.base; layer.cornerRadius = IOSRecoveryStyle.surfaceRadius
    let row = UIStackView(); row.axis = .horizontal; row.spacing = 12; row.alignment = .center
    row.isLayoutMarginsRelativeArrangement = true
    row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16)
    let label = IOSNativeTextLabel(size: 16, lineHeight: 22)
    label.text = IOSNativeCopy.walletStartMonth; label.textColor = IOSRecoveryStyle.heading
    value.textColor = IOSRecoveryStyle.secondary; value.textAlignment = .right
    let chevron = UIImageView(image: IOSVaultIcon.chevronRight.image)
    chevron.tintColor = IOSRecoveryStyle.secondary; chevron.contentMode = .scaleAspectFit
    chevron.widthAnchor.constraint(equalToConstant: 16).isActive = true
    chevron.heightAnchor.constraint(equalToConstant: 16).isActive = true
    row.addArrangedSubview(label); row.addArrangedSubview(value); row.addArrangedSubview(chevron)
    row.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
    pickerToolbar.items = [
      UIBarButtonItem(systemItem: .flexibleSpace),
      UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.confirmSelection() }),
    ]
    addArrangedSubview(row); addArrangedSubview(picker); addArrangedSubview(pickerToolbar)
    picker.isHidden = true; pickerToolbar.isHidden = true
    let target = IOSWalletStartMonthTapTarget(owner: self)
    tapTarget = target
    let tap = UITapGestureRecognizer(target: target, action: #selector(IOSWalletStartMonthTapTarget.activate))
    row.addGestureRecognizer(tap); row.isUserInteractionEnabled = true
    row.isAccessibilityElement = true; row.accessibilityTraits = .button
    row.accessibilityLabel = IOSNativeCopy.walletStartMonth
    update(month: month)
  }
  required init(coder: NSCoder) { fatalError("State restoration is unavailable") }
  @objc func togglePicker() {
    if picker.isHidden {
      picker.select(month: confirmedMonth ?? latestAllowedMonth)
    }
    picker.isHidden.toggle()
    pickerToolbar.isHidden = picker.isHidden
    picker.superview?.setNeedsLayout()
    expandedChanged?(!picker.isHidden)
    UIAccessibility.post(notification: .layoutChanged, argument: picker.isHidden ? self : picker)
  }
  func confirmSelection() {
    guard let month = picker.stopMotionForConfirmation() else { return }
    picker.isHidden = true; pickerToolbar.isHidden = true
    picker.superview?.setNeedsLayout()
    confirmed?(month)
    expandedChanged?(false)
    UIAccessibility.post(notification: .layoutChanged, argument: self)
  }
  func confirmationFrame(in view: UIView) -> CGRect {
    picker.convert(picker.bounds, to: view).union(pickerToolbar.convert(pickerToolbar.bounds, to: view))
  }
  func update(month: UInt32?) {
    confirmedMonth = month
    value.text = month.map { Self.formatted($0) } ?? ""
    arrangedSubviews.first?.accessibilityValue = value.text
  }
  func retire() {
    confirmed = nil
    expandedChanged = nil
    picker.dataSource = nil
    picker.delegate = nil
    pickerToolbar.items = nil
    gestureRecognizers?.forEach(removeGestureRecognizer)
    tapTarget = nil
  }
  static func formatted(_ month: UInt32, locale: Locale = .current) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    var components = DateComponents(); components.calendar = calendar; components.timeZone = calendar.timeZone
    components.year = Int(month / 100); components.month = Int(month % 100); components.day = 1
    guard let date = components.date else { return String(month) }
    let formatter = DateFormatter()
    formatter.locale = locale
    formatter.calendar = calendar
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.setLocalizedDateFormatFromTemplate("MMMM yyyy")
    return formatter.string(from: date)
  }
}

private final class IOSWalletStartMonthTapTarget: NSObject {
  weak var owner: IOSWalletStartMonthRow?
  init(owner: IOSWalletStartMonthRow) { self.owner = owner }
  @objc func activate() { owner?.togglePicker() }
}

final class IOSWalletStartMonthPicker: UIPickerView, UIPickerViewDataSource, UIPickerViewDelegate {
  private let months: [UInt32]
  var selectedMonth: UInt32 {
    let row = selectedRow(inComponent: 0)
    return months.indices.contains(row) ? months[row] : months.last!
  }
  func select(month: UInt32) {
    guard let row = months.firstIndex(of: month) else { return }
    selectRow(row, inComponent: 0, animated: false)
  }
  func stopMotionForConfirmation() -> UInt32? {
    let row = selectedRow(inComponent: 0)
    guard months.indices.contains(row) else { return nil }
    selectRow(row, inComponent: 0, animated: false)
    layoutIfNeeded()
    return months[row]
  }
  init(minimum: UInt32, maximum: UInt32, selected: UInt32) {
    var values: [UInt32] = []
    var value = minimum
    while value <= maximum {
      values.append(value)
      let year = value / 100, month = value % 100
      value = month == 12 ? (year + 1) * 100 + 1 : year * 100 + month + 1
    }
    months = values
    super.init(frame: .zero)
    dataSource = self; delegate = self
    accessibilityIdentifier = IOSNativeAccessibilityID.recoveryWalletStartMonthPicker
    if let row = months.firstIndex(of: selected) { selectRow(row, inComponent: 0, animated: false) }
  }
  required init?(coder: NSCoder) { nil }
  func numberOfComponents(in pickerView: UIPickerView) -> Int { 1 }
  func pickerView(_ pickerView: UIPickerView, numberOfRowsInComponent component: Int) -> Int { months.count }
  func pickerView(_ pickerView: UIPickerView, titleForRow row: Int, forComponent component: Int) -> String? {
    IOSWalletStartMonthRow.formatted(months[row])
  }
  func pickerView(_ pickerView: UIPickerView, didSelectRow row: Int, inComponent component: Int) {
    precondition(months.indices.contains(row))
  }
}

final class IOSWalletStartHeightField: UIStackView, UITextFieldDelegate {
  private let field = IOSWalletStartHeightTextField()
  var changed: ((String) -> Bool)?
  override var canBecomeFirstResponder: Bool { field.canBecomeFirstResponder }
  override var isFirstResponder: Bool { field.isFirstResponder }
  override func becomeFirstResponder() -> Bool { field.becomeFirstResponder() }
  override func resignFirstResponder() -> Bool { field.resignFirstResponder() }

  init(text: String) {
    super.init(frame: .zero)
    axis = .vertical; spacing = 2
    backgroundColor = IOSRecoveryStyle.base; layer.cornerRadius = IOSRecoveryStyle.inputRadius
    layer.borderWidth = 1.5; layer.borderColor = IOSRecoveryStyle.heading.cgColor
    isLayoutMarginsRelativeArrangement = true
    directionalLayoutMargins = NSDirectionalEdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16)
    let label = IOSNativeTextLabel(size: 16, lineHeight: 22)
    label.text = IOSNativeCopy.walletStartBlockHeight; label.textColor = IOSRecoveryStyle.secondary
    field.text = text; field.delegate = self; field.keyboardType = .numberPad
    field.accessibilityLabel = IOSNativeCopy.walletStartBlockHeight
    field.font = IOSRecoveryStyle.valueFont(22, compatibleWith: traitCollection)
    field.textColor = IOSRecoveryStyle.heading; field.tintColor = IOSRecoveryStyle.heading
    field.adjustsFontForContentSizeCategory = true
    field.textContentType = nil; field.autocorrectionType = .no
    field.textDragInteraction?.isEnabled = false
    field.addTarget(self, action: #selector(valueChanged), for: .editingChanged)
    addArrangedSubview(label); addArrangedSubview(field)
  }
  required init(coder: NSCoder) { fatalError("State restoration is unavailable") }
  @objc private func valueChanged() { _ = changed?(field.text ?? "") }
  func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange,
                 replacementString string: String) -> Bool {
    guard let source = textField.text, let target = Range(range, in: source) else { return false }
    let candidate = source.replacingCharacters(in: target, with: string)
    return changed?(candidate) ?? false
  }
  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    layer.borderColor = IOSRecoveryStyle.heading.resolvedColor(with: traitCollection).cgColor
    field.font = IOSRecoveryStyle.valueFont(22, compatibleWith: traitCollection)
  }
}

final class IOSWalletStartHeightTextField: IOSPrivateTextField {
  override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
    let allowed = [#selector(paste(_:)), #selector(select(_:)), #selector(selectAll(_:)),
      #selector(delete(_:))]
    return allowed.contains(action) && super.canPerformAction(action, withSender: sender)
  }
}

class IOSPrivateTextField: UITextField {
  // UIKit delivers this callback after recognition. Dropping the result only
  // prevents recognized text from being inserted; it does not stop recording.
  override func insertDictationResult(_ dictationResult: [UIDictationPhrase]) {}
}

private final class IOSRecoveryTextField: IOSPrivateTextField, UITextFieldDelegate {
  var submitWord: (() -> Void)?
  var usesWordCard = false { didSet { previewView.usesWordCard = usesWordCard } }
  var preview: (() -> (String, String?, Int))? { didSet { previewView.read = preview } }
  private let previewView = IOSRecoveryCompletionView()
  func refreshPreview() { previewView.setNeedsDisplay() }
  func concealPreview() { preview = nil; previewView.isHidden = true }
  override func caretRect(for position: UITextPosition) -> CGRect { .zero }
  override func placeholderRect(forBounds bounds: CGRect) -> CGRect {
    usesWordCard ? bounds : bounds.insetBy(dx: 20, dy: 0)
  }
  override func layoutSubviews() {
    super.layoutSubviews()
    if usesWordCard {
      font = IOSRecoveryStyle.serif(28, compatibleWith: traitCollection)
      textAlignment = .left
      let placeholderFace = IOSRecoveryStyle.font(16, "Regular", compatibleWith: traitCollection)
      if attributedPlaceholder?.attribute(.font, at: 0, effectiveRange: nil) as? UIFont != placeholderFace {
        attributedPlaceholder = NSAttributedString(string: IOSNativeCopy.typeAWord, attributes: [.font: placeholderFace, .foregroundColor: IOSRecoveryStyle.secondary])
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
  var placeholderFont: UIFont?
  var usesWordCard = false
  var read: (() -> (String, String?, Int))?
  override func draw(_ rect: CGRect) {
    let (prefix, complete, cursor) = read?() ?? ("", nil, 0)
    let font = usesWordCard ? IOSRecoveryStyle.serif(28, compatibleWith: traitCollection)
      : IOSRecoveryStyle.valueFont(24, compatibleWith: traitCollection)
    let top = max(0, (bounds.height - font.lineHeight) / 2)
    let ink: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: IOSRecoveryStyle.heading]
    let full = complete.flatMap { $0.hasPrefix(prefix) ? $0 : nil } ?? prefix
    let displayed = prefix.isEmpty ? IOSNativeCopy.typeAWord : full
    let measuredFont = prefix.isEmpty ? (placeholderFont ?? font) : font
    let origin = usesWordCard ? 0 : max(0, (bounds.width - (displayed as NSString).size(withAttributes: [.font: measuredFont]).width) / 2)
    prefix.draw(at: CGPoint(x: origin, y: top), withAttributes: ink)
    let x = origin + ceil((prefix as NSString).size(withAttributes: ink).width)
    if let complete, complete.hasPrefix(prefix) {
      String(complete.dropFirst(prefix.count)).draw(at: CGPoint(x: x, y: top),
        withAttributes: [.font: font, .foregroundColor: IOSRecoveryStyle.secondary])
    }
    IOSRecoveryStyle.heading.setFill()
    let caret = origin + (String(prefix.prefix(max(0, min(prefix.count, cursor)))) as NSString).size(withAttributes: ink).width
    if !usesWordCard || !prefix.isEmpty {
      UIRectFill(CGRect(x: caret, y: top + 2, width: 1, height: font.lineHeight - 4))
    }

  }
}

enum IOSRecoveryStyle {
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
  static let crimson = role(0xA83861, 0xD9718F)
  static let inputRadius: CGFloat = 12
  static let wordInputRadius: CGFloat = 14
  static let error = role(0x963E49, 0xED9FA7)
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
    for name in ["Geist-Regular", "Geist-Medium", "Geist-SemiBold", "GeistMono-Regular", "YoungSerif-Regular"] {
      if UIFont(name: name, size: 16) != nil { continue }
      guard let frameworks = Bundle.main.privateFrameworksURL,
            let bundle = Bundle(url: frameworks.appendingPathComponent("App.framework")),
            let url = bundle.url(forResource: name, withExtension: "ttf", subdirectory: "flutter_assets/assets/fonts")
      else { throw IOSVaultFailure.unavailable }
      CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
      guard UIFont(name: name, size: 16) != nil else { throw IOSVaultFailure.unavailable }
    }
  }
  static func serif(_ size: CGFloat, compatibleWith traits: UITraitCollection? = nil) -> UIFont {
    let font = UIFont(name: "YoungSerif-Regular", size: size)!
    let descriptor = font.fontDescriptor.addingAttributes([.featureSettings: [
      [UIFontDescriptor.FeatureKey.type: kNumberCaseType,
       UIFontDescriptor.FeatureKey.selector: kUpperCaseNumbersSelector]
    ]])
    return UIFontMetrics(forTextStyle: size == 24 ? .title2 : .title1).scaledFont(
      for: UIFont(descriptor: descriptor, size: size), compatibleWith: traits)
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

/// Public body copy with a scaled fixed line height; never stores secret words.
final class IOSNativeTextLabel: UILabel {
  private let baseSize: CGFloat
  private let baseLineHeight: CGFloat
  private let tracking: CGFloat
  private let serif: Bool
  var reservesLine = false
  init(size: CGFloat = 15, weight: String = "Regular", lineHeight: CGFloat = 22,
       tracking: CGFloat = 0, serif: Bool = false) {
    baseSize = size; baseLineHeight = lineHeight; self.tracking = tracking; self.serif = serif
    super.init(frame: .zero)
    numberOfLines = 0
    font = serif ? IOSRecoveryStyle.serif(size) : IOSRecoveryStyle.font(size, weight)
    adjustsFontForContentSizeCategory = true
  }
  required init?(coder: NSCoder) { nil }
  private var effectiveLineHeight: CGFloat {
    let requested = font.pointSize * baseLineHeight / baseSize
    // The nominal display line can be shorter than Young Serif's ascent and descent.
    return serif ? ceil(max(requested, font.ascender - font.descender)) : requested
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
  override func layoutSubviews() { applyLineHeight(); super.layoutSubviews() }
  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    setNeedsLayout(); invalidateIntrinsicContentSize()
  }
}

/// Titles honor Dynamic Type until a complete word would exceed their width.
/// Body copy and secret-word cells keep their own scaling rules.
final class IOSNativeTitleLabel: UILabel {
  private let baseSize: CGFloat
  private let maximumScaleFactor: CGFloat?
  init(size: CGFloat, maximumScaleFactor: CGFloat? = nil) {
    baseSize = size; self.maximumScaleFactor = maximumScaleFactor
    super.init(frame: .zero)
    numberOfLines = 0; lineBreakMode = .byWordWrapping
    let preferred = IOSRecoveryStyle.serif(size)
    font = maximumScaleFactor.map { preferred.withSize(min(preferred.pointSize, size * $0)) } ?? preferred
    textColor = IOSRecoveryStyle.heading
    accessibilityTraits.insert(.header)
  }
  required init?(coder: NSCoder) { nil }
  static func statusTitle() -> IOSNativeTitleLabel {
    IOSNativeTitleLabel(size: 28, maximumScaleFactor: 1.5)
  }
  private func applyLineHeight() {
    guard let text, !text.isEmpty else { return }
    let height = font.pointSize * (baseSize == 24 ? 28 / 24 : 32 / 28)
    let current = attributedText?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
    let currentFont = attributedText?.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
    guard current?.maximumLineHeight != height || current?.alignment != textAlignment || currentFont != font else { return }
    let paragraph = NSMutableParagraphStyle()
    paragraph.minimumLineHeight = height; paragraph.maximumLineHeight = height
    paragraph.alignment = textAlignment; paragraph.lineBreakMode = .byWordWrapping
    attributedText = NSAttributedString(string: text, attributes: [.font: font!, .paragraphStyle: paragraph])
  }
  override var intrinsicContentSize: CGSize { applyLineHeight(); return super.intrinsicContentSize }
  override func sizeThatFits(_ size: CGSize) -> CGSize { applyLineHeight(); return super.sizeThatFits(size) }
  override func layoutSubviews() {
    guard bounds.width > 0 else { super.layoutSubviews(); return }
    var preferred = IOSRecoveryStyle.serif(baseSize, compatibleWith: traitCollection)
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
  let titleLabel = IOSNativeTitleLabel.statusTitle()
  init(title: String, body: String, icon: IOSVaultIcon = .lock) {
    super.init(frame: .zero)
    backgroundColor = IOSRecoveryStyle.ground; isOpaque = true
    let scroll = IOSNativeOverflowScrollView(); scroll.translatesAutoresizingMaskIntoConstraints = false
    let wrapper = UIView(); wrapper.translatesAutoresizingMaskIntoConstraints = false
    content.axis = .vertical; content.spacing = 24; content.alignment = .center
    content.translatesAutoresizingMaskIntoConstraints = false
    badge.backgroundColor = IOSRecoveryStyle.base; badge.layer.cornerRadius = 32
    badge.layer.shadowOpacity = 0.08
    badge.layer.shadowRadius = 4
    badge.layer.shadowOffset = CGSize(width: 0, height: 2)
    badge.widthAnchor.constraint(equalToConstant: 64).isActive = true
    badge.heightAnchor.constraint(equalToConstant: 64).isActive = true
    let iconView = UIImageView(image: icon.image)
    iconView.tintColor = icon == .check ? IOSRecoveryStyle.success
      : icon == .warning ? IOSRecoveryStyle.error : IOSRecoveryStyle.heading
    iconView.contentMode = .scaleAspectFit
    iconView.translatesAutoresizingMaskIntoConstraints = false
    badge.addSubview(iconView)
    NSLayoutConstraint.activate([iconView.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
      iconView.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
      iconView.widthAnchor.constraint(equalToConstant: 28),
      iconView.heightAnchor.constraint(equalToConstant: 28)])
    titleLabel.text = title; titleLabel.textAlignment = .center
    let detail = IOSNativeTextLabel(size: 16, lineHeight: 22); detail.text = body; detail.textAlignment = .center
    detail.textColor = IOSRecoveryStyle.secondary
    content.addArrangedSubview(badge); content.addArrangedSubview(titleLabel)
    content.setCustomSpacing(10, after: titleLabel); content.addArrangedSubview(detail)
    addSubview(scroll); scroll.addSubview(wrapper); wrapper.addSubview(content)
    let centered = content.centerYAnchor.constraint(equalTo: wrapper.centerYAnchor, constant: -20)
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
      content.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: 24),
      content.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: -24),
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

  func reveal(_ views: [UIView], reduceMotion: Bool = UIAccessibility.isReduceMotionEnabled) {
    precondition(Thread.isMainThread)
    guard !hasRevealed else { return }
    hasRevealed = true
    guard !reduceMotion else {
      views.forEach { $0.alpha = 1; $0.transform = .identity }
      cancelFrameBoundary()
      content.removeAll()
      return
    }
    guard !content.isEmpty else { return }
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

/// The private controller is already concealed and its exact native cleanup has
/// completed before this public cover is installed. Dismissal and owner replies
/// keep their existing timing; only the independent ground cover fades away.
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

final class IOSRecoveryDiceButton: UIButton {
  private let face: Int
  init(face: Int) {
    self.face = face; super.init(frame: .zero)
    heightAnchor.constraint(greaterThanOrEqualToConstant: 64).isActive = true
    configurationUpdateHandler = { [weak self] _ in self?.refreshAppearance() }
    refreshAppearance()
  }
  required init?(coder: NSCoder) { nil }
  private func refreshAppearance() {
    var configuration = UIButton.Configuration.plain()
    configuration.title = String(face); configuration.cornerStyle = .fixed
    configuration.background.cornerRadius = IOSRecoveryStyle.surfaceRadius
    configuration.background.backgroundColor = IOSRecoveryStyle.base
    configuration.background.strokeWidth = 1; configuration.background.strokeColor = IOSRecoveryStyle.divider
    configuration.baseForegroundColor = isEnabled ? IOSRecoveryStyle.heading : IOSRecoveryStyle.secondary
    let environment = traitCollection
    configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
      var result = attributes; result.font = IOSRecoveryStyle.serif(28, compatibleWith: environment); return result
    }
    self.configuration = configuration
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

  init(title: String, filled: Bool, outlined: Bool = false) {
    self.filled = filled
    self.outlined = outlined
    super.init(frame: .zero)
    var configuration = UIButton.Configuration.plain()
    configuration.title = title
    configuration.cornerStyle = .capsule
    configuration.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 0, bottom: 12, trailing: 0)
    self.configuration = configuration
    titleLabel?.adjustsFontForContentSizeCategory = true
    titleLabel?.numberOfLines = 0
    titleLabel?.textAlignment = .center
    configurationUpdateHandler = { [weak self] _ in self?.refreshConfiguration() }
    refreshConfiguration()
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
    guard previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory else { return }
    refreshConfiguration()
    invalidateIntrinsicContentSize()
  }

  private func refreshConfiguration(compatibleWith traits: UITraitCollection? = nil) {
    guard var configuration else { return }
    let environment = traits ?? traitCollection
    let ink = isEnabled
      ? (filled ? IOSRecoveryStyle.buttonInk : IOSRecoveryStyle.heading)
      : IOSRecoveryStyle.secondary
    configuration.baseForegroundColor = ink
    configuration.background.backgroundColor = filled
      ? (isEnabled ? IOSRecoveryStyle.buttonFill : IOSRecoveryStyle.disabledFill)
      : (outlined ? IOSRecoveryStyle.base : .clear)
    if outlined {
      configuration.background.strokeWidth = 1.5
      configuration.background.strokeColor = IOSRecoveryStyle.controlOutline
    }
    configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
      var result = attributes
      result.font = IOSRecoveryStyle.font(16, "Medium", compatibleWith: environment)
      result.foregroundColor = ink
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
  private let activation: (() -> Void)?
  private var measuredWidth: CGFloat = 0
  private var currentInput = false
  private let inPhraseCard: Bool
  private let compactPhrasePage: Bool
  func setCurrentInput(_ active: Bool) {
    currentInput = active
    layer.borderWidth = inPhraseCard ? (isFocused && activation != nil ? 2 : 0) : (active ? 2 : 1)
    layer.borderColor = (inPhraseCard ? IOSRecoveryStyle.phraseWord : active ? IOSRecoveryStyle.heading : IOSRecoveryStyle.divider)
      .resolvedColor(with: traitCollection).cgColor
  }
  init(position: Int, label: String, inPhraseCard: Bool = false,
       compactPhrasePage: Bool = false, readWord: @escaping () -> String?,
       activation: (() -> Void)? = nil) {
    self.inPhraseCard = inPhraseCard
    self.compactPhrasePage = compactPhrasePage
    self.position = position; self.readWord = readWord; self.activation = activation
    super.init(frame: .zero)
    backgroundColor = inPhraseCard ? .clear : IOSRecoveryStyle.base
    layer.cornerRadius = 10
    setCurrentInput(false)
    isAccessibilityElement = true
    accessibilityLabel = label
    accessibilityIdentifier = IOSNativeAccessibilityID.recoveryWord(position + 1)
    if activation != nil {
      accessibilityTraits.insert(.button)
      accessibilityHint = IOSNativeCopy.replaceWordHint(position + 1)
      addAction(UIAction { [weak self] _ in self?.activation?() }, for: .touchUpInside)
    }
  }
  required init?(coder: NSCoder) { nil }
  private var wordFont: UIFont {
    inPhraseCard ? IOSRecoveryStyle.font(16, "Medium", compatibleWith: traitCollection)
      : IOSRecoveryStyle.valueFont(15, compatibleWith: traitCollection)
  }
  private var numberFont: UIFont {
    guard inPhraseCard else {
      return IOSRecoveryStyle.valueFont(12, compatibleWith: traitCollection)
    }
    let font = IOSRecoveryStyle.font(14, "Regular", compatibleWith: traitCollection)
    let descriptor = font.fontDescriptor.addingAttributes([.featureSettings: [
      [UIFontDescriptor.FeatureKey.type: kNumberSpacingType,
       UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector]
    ]])
    return UIFont(descriptor: descriptor, size: font.pointSize)
  }
  private var sideInset: CGFloat { inPhraseCard ? 0 : 8 }
  private var wordX: CGFloat {
    let font = numberFont
    let gap = inPhraseCard ? max(4, 4 * font.pointSize / 14) : 6
    return sideInset + ceil(("24" as NSString).size(withAttributes: [.font: font]).width) + gap
  }
  private var wordAttributes: [NSAttributedString.Key: Any] {
    var attributes = IOSRecoveryWordLayout.attributes(wordFont)
    if inPhraseCard { attributes[.foregroundColor] = IOSRecoveryStyle.phraseWord }
    return attributes
  }
  override var intrinsicContentSize: CGSize {
    let minimum: CGFloat = inPhraseCard ? (compactPhrasePage ? 32 : 46.75) : (activation == nil ? 40 : 44)
    guard bounds.width > 0 else { return CGSize(width: UIView.noIntrinsicMetric, height: inPhraseCard ? minimum : 44) }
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
  override var isHighlighted: Bool {
    didSet {
      if inPhraseCard, activation != nil {
        backgroundColor = isHighlighted ? IOSRecoveryStyle.phraseWord.withAlphaComponent(0.12) : .clear
      }
    }
  }
  override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
    super.didUpdateFocus(in: context, with: coordinator)
    if inPhraseCard, activation != nil {
      layer.borderColor = IOSRecoveryStyle.phraseWord.cgColor
      layer.borderWidth = isFocused ? 2 : 0
    }
  }
  override var accessibilityValue: String? { get { readWord() } set { } }
  override func accessibilityActivate() -> Bool {
    guard let activation else { return false }
    activation(); return true
  }
  override func draw(_ rect: CGRect) {
    let word = readWord() ?? ""
    let width = max(1, bounds.width - wordX - sideInset)
    let height = (word as NSString).boundingRect(
      with: CGSize(width: width, height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: wordAttributes, context: nil).height
    let top = max(8, (bounds.height - max(wordFont.lineHeight, height)) / 2)
    String(format: "%02d", position + 1).draw(at: CGPoint(x: sideInset, y: top + wordFont.ascender - numberFont.ascender),
      withAttributes: [.font: numberFont, .foregroundColor: inPhraseCard ? IOSRecoveryStyle.phraseNumber : IOSRecoveryStyle.secondary])
    word.draw(in: CGRect(x: wordX, y: top, width: width,
      height: max(wordFont.lineHeight, bounds.height - top - 8)), withAttributes: wordAttributes)
    if inPhraseCard {
      let divider = UIBezierPath()
      divider.move(to: CGPoint(x: wordX, y: bounds.height - 0.5))
      divider.addLine(to: CGPoint(x: bounds.width, y: bounds.height - 0.5))
      IOSRecoveryStyle.phraseNumber.withAlphaComponent(0.35).setStroke()
      divider.lineWidth = 1
      divider.stroke()
    }
  }

}

final class IOSSecretWordGrid: UIStackView {
  private let cells: [UIView]
  private let inPhraseCard: Bool
  private let maxColumns: Int
  private let columnMajor: Bool
  private(set) var columns = 0
  init(_ cells: [UIView], inPhraseCard: Bool = false, maxColumns: Int = 3,
       columnMajor: Bool = false) {
    self.cells = cells
    self.inPhraseCard = inPhraseCard
    self.maxColumns = max(1, min(3, maxColumns))
    self.columnMajor = columnMajor
    super.init(frame: .zero)
    axis = .vertical; spacing = inPhraseCard ? 0 : 8
    rebuild(columns: self.maxColumns)
  }
  required init(coder: NSCoder) { fatalError("State restoration is unavailable") }
  static func columnCount(width: CGFloat, fontScale: CGFloat) -> Int {
    max(1, min(3, Int((max(0, width) + 8) / (96 * max(1, fontScale) + 8))))
  }
  override func layoutSubviews() {
    let scale = IOSRecoveryStyle.font(15, "Medium", compatibleWith: traitCollection).pointSize / 15
    let count = min(maxColumns, Self.columnCount(width: bounds.width, fontScale: scale))
    if bounds.width > 0, count != columns { rebuild(columns: count) }
    super.layoutSubviews()
  }
  private func rebuild(columns: Int) {
    self.columns = columns
    cells.forEach { $0.removeFromSuperview() }
    arrangedSubviews.forEach { removeArrangedSubview($0); $0.removeFromSuperview() }
    let rows = Int(ceil(Double(cells.count) / Double(columns)))
    for rowIndex in 0..<rows {
      let row = UIStackView(); row.axis = .horizontal; row.spacing = inPhraseCard ? 4 : 8; row.distribution = .fillEqually
      for columnIndex in 0..<columns {
        let position = columnMajor ? columnIndex * rows + rowIndex : rowIndex * columns + columnIndex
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
       compactPhrasePage: Bool = false, activation: (() -> Void)? = nil) {
    super.init(position: position,
      label: session.phase == .diceBase ? IOSNativeCopy.startingWord(position + 1) : IOSNativeCopy.recoveryWord(position + 1),
      inPhraseCard: inPhraseCard, compactPhrasePage: compactPhrasePage, readWord: {
        let index = passcodeBackDraft
          ? try? session.passcodeBackWordIndex(at: position)
          : try? session.wordIndex(at: position)
        guard let index else { return nil }
        return session.dictionary[index]
      },
      activation: activation)
  }
  required init?(coder: NSCoder) { nil }
}
