import CoreText
import UIKit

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

/// Native secret UI. No UITextInput, IME, clipboard, state restoration or
/// complete-phrase String is used. Screen capture prevention is not promised.
final class IOSRecoveryViewController: UIViewController {
  enum CaptureState { case safe, captured, unknown }
  private let mode: IOSRecoverySession.Mode
  private let native: IOSRecoveryNative
  private let committer: IOSRecoveryCommitter
  private let cleanupFailure: () -> Void
  private var completion: ((Result<Void, IOSVaultFailure>) -> Void)?
  private var session: IOSRecoverySession?
  private var submission: IOSRecoverySubmission?
  private var closed = false
  private var started = false
  private var disappearanceStarted = false
  private var disappeared = false
  private var dismissalScheduled = false
  private var finishResult: Result<Void, IOSVaultFailure>?
  private var page = 0
  private var observers: [NSObjectProtocol] = []
  private var expiry: Timer?
  private weak var attachedWindow: UIWindow?
  private weak var attachedScene: UIWindowScene?
  private let shield = UIView()
  private let scroll = UIScrollView()
  private let column = UIStackView()
  private var inputTitle: UILabel?
  private var prefixView: IOSRecoveryPrefixView?
  private var matches: UIStackView?
  private var selectedWords: UIStackView?
  private var primary: UIButton?
  private var closeControl: UIButton?
  private var diceCountLabel: UILabel?
  private var diceMessageLabel: UILabel?
  private var diceFaceControls: [UIButton] = []
  private var diceUndoControl: UIButton?
  private var diceFinishControl: UIButton?

  #if DEBUG
  private var testCapture: (() -> CaptureState)?
  var testReviewFocus: ((UIView) -> Void)?
  var testScreenFocus: ((UIView) -> Void)?
  convenience init(testMode: IOSRecoverySession.Mode, native: IOSRecoveryNative = IOSDirectRecoveryNative(),
                   committer: IOSRecoveryCommitter, capture: @escaping () -> CaptureState,
                   completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    self.init(mode: testMode, native: native, committer: committer, cleanupFailure: {}, completion: completion)
    testCapture = capture
  }
  func testCaptureChanged() { captureChanged() }
  var testShieldVisible: Bool { !shield.isHidden }
  #endif

  init(mode: IOSRecoverySession.Mode, native: IOSRecoveryNative, committer: IOSRecoveryCommitter,
       cleanupFailure: @escaping () -> Void, completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    self.mode = mode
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
  deinit { observers.forEach(NotificationCenter.default.removeObserver); expiry?.invalidate() }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = IOSRecoveryStyle.ground
    view.accessibilityViewIsModal = true
    column.axis = .vertical
    column.spacing = 12
    column.translatesAutoresizingMaskIntoConstraints = false
    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.alwaysBounceVertical = true
    view.addSubview(scroll)
    scroll.addSubview(column)
    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
      column.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 24),
      column.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -24),
      column.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
      column.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -32),
      column.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -48),
    ])
    shield.backgroundColor = .black
    shield.translatesAutoresizingMaskIntoConstraints = false
    shield.isUserInteractionEnabled = true
    shield.accessibilityElementsHidden = true
    view.addSubview(shield)
    NSLayoutConstraint.activate([
      shield.leadingAnchor.constraint(equalTo: view.leadingAnchor), shield.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      shield.topAnchor.constraint(equalTo: view.topAnchor), shield.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    column.accessibilityElementsHidden = true
    for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification,
                 UIApplication.userDidTakeScreenshotNotification] {
      observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        self?.finish(.failure(.cancelled))
      })
    }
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
    guard captureState() == .safe else { finish(.failure(.unavailable)); return }
    guard UIApplication.shared.applicationState == .active else { finish(.failure(.inactive)); return }
    do {
      try IOSRecoveryStyle.registerFonts()
      let session = try IOSRecoverySession(mode: mode, native: native, cleanupFailure: cleanupFailure)
      self.session = session
      submission = IOSRecoverySubmission(session: session, committer: committer)
      started = true
      try render()
      guard displayIsSafe() else { finish(.failure(.unavailable)); return }
      column.accessibilityElementsHidden = false
      closeControl?.accessibilityElementsHidden = false
      shield.isHidden = true
      let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
        guard let self, let session = self.session else { return }
        if IOSMonotonicClock.now() >= session.deadline { self.finish(.failure(.expired)) }
      }
      expiry = timer
      RunLoop.main.add(timer, forMode: .common)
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
  func close() { precondition(Thread.isMainThread); finish(.failure(.cancelled)) }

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
    guard !closed, viewIfLoaded?.window != nil else { return }
    if !displayIsSafe() { finish(.failure(.unavailable)) }
  }
  private func displayIsSafe() -> Bool {
    captureState() == .safe && UIApplication.shared.applicationState == .active &&
      attachedWindow === view.window && attachedScene === view.window?.windowScene
  }

  private func render(postFocus: Bool = true) throws {
    clearColumn()
    guard let session else { return }
    addCloseControl()
    let focusTarget: UIView?
    switch session.phase {
    case .diceBase: focusTarget = try renderDiceBase(session)
    case .diceEntry: focusTarget = renderDiceEntry(session)
    case .revealing:
      focusTarget = addText("Write down your recovery words", size: 28, weight: "SemiBold")
      addText("Keep all 24 words in order on paper. Anyone with them can spend your funds.")
      addText("Words \(page * 6 + 1)–\(page * 6 + 6) of 24", size: 14)
      let words = stack()
      words.spacing = 0
      words.backgroundColor = IOSRecoveryStyle.base
      words.layer.cornerRadius = 12
      for position in page * 6..<(page * 6 + 6) { words.addArrangedSubview(IOSRecoveryWordView(session, position)) }
      column.addArrangedSubview(words)
      if page > 0 { addButton("Previous words", filled: false) { self.mutate { self.page -= 1; try self.render() } } }
      addButton(page < 3 ? "Next words" : "I've written all 24 words", filled: true) {
        self.mutate {
          if self.page < 3 { self.page += 1 } else { try session.beginConfirmation() }
          try self.render(); self.scroll.setContentOffset(.zero, animated: false)
        }
      }
      addText("Do not photograph or share this screen.", size: 14)
    case .entering, .confirming: focusTarget = try renderInput(session)
    case .committing:
      focusTarget = addText("Protecting vault", size: 28, weight: "SemiBold")
      addText("Keep this app open while your recovery words are protected on this device.")
    case .closed: focusTarget = nil
    }
    if postFocus, let focusTarget { postScreenFocus(focusTarget) }
  }

  private func renderDiceBase(_ session: IOSRecoverySession) throws -> UIView {
    let heading = addText("Write down the recomputation base", size: 28, weight: "SemiBold")
    addText("These 24 words are input for independently recomputing the dice mix. They are not your wallet backup.")
    addText("Base words \(page * 6 + 1)–\(page * 6 + 6) of 24", size: 14)
    let words = stack()
    words.spacing = 0
    words.backgroundColor = IOSRecoveryStyle.base
    words.layer.cornerRadius = 12
    for position in page * 6..<(page * 6 + 6) {
      words.addArrangedSubview(IOSRecoveryWordView(session, position))
    }
    column.addArrangedSubview(words)
    if page > 0 {
      addButton("Previous base words", filled: false) {
        self.mutate { self.page -= 1; try self.render(); self.scroll.setContentOffset(.zero, animated: false) }
      }
    }
    addButton(page < 3 ? "Next base words" : "I've written all 24 base words", filled: true) {
      self.mutate {
        if self.page < 3 { self.page += 1 }
        else { try session.finishDiceBasePreview() }
        try self.render()
        self.scroll.setContentOffset(.zero, animated: false)
      }
    }
    addText("Keep the base and the ordered physical rolls on paper until you have independently checked the final wallet words.", size: 14)
    return heading
  }

  private func renderDiceEntry(_ session: IOSRecoverySession) -> UIView {
    let heading = addText("Enter physical dice rolls", size: 28, weight: "SemiBold")
    addText("Roll a physical six-sided die and tap the matching face for every roll. Record the same ordered digits on paper for recomputation.")
    diceCountLabel = addText("", size: 18, weight: "SemiBold")
    diceCountLabel?.accessibilityTraits.insert(.updatesFrequently)
    let message = addText("", size: 15, weight: "Medium")
    message.isHidden = true
    diceMessageLabel = message
    for faces in [[1, 2, 3], [4, 5, 6]] {
      let row = stack()
      row.axis = .horizontal
      row.distribution = .fillEqually
      row.spacing = 8
      for face in faces {
        let control = button(String(face), filled: false) {
          self.mutate {
            self.diceMessageLabel?.text = nil
            _ = try session.appendDice(UInt32(face))
            self.updateDiceEntryState(session)
          }
        }
        control.accessibilityLabel = "Dice face \(face)"
        diceFaceControls.append(control)
        row.addArrangedSubview(control)
      }
      column.addArrangedSubview(row)
    }
    diceUndoControl = addButton("Undo last roll", filled: false) {
      self.mutate {
        self.diceMessageLabel?.text = nil
        _ = try session.undoDice()
        self.updateDiceEntryState(session)
      }
    }
    diceFinishControl = addButton("Mix and show wallet backup", filled: true) {
      self.mutate {
        switch try session.finishDice() {
        case .ready:
          self.page = 0
          try self.render()
          self.scroll.setContentOffset(.zero, animated: false)
        case .tooFew:
          self.diceMessageLabel?.text = "Enter at least \(IOSRecoverySession.minimumDiceRolls) physical rolls."
          self.updateDiceEntryState(session)
        case .biased:
          self.diceMessageLabel?.text = session.diceRestartRequired
            ? "The 256-roll sequence is still too uneven. Cancel and restart with new rolls."
            : "One face appears too often. Add more physical rolls, then check again."
          self.updateDiceEntryState(session)
        }
      }
    }
    addText("This check rejects only an obvious imbalance. It does not certify that the rolls are random.", size: 14)
    updateDiceEntryState(session)
    return heading
  }

  private func updateDiceEntryState(_ session: IOSRecoverySession) {
    guard !closed, session.phase == .diceEntry else { return }
    diceCountLabel?.text = "\(session.diceCount) of at least \(IOSRecoverySession.minimumDiceRolls) rolls"
    diceMessageLabel?.isHidden = diceMessageLabel?.text?.isEmpty != false
    let restart = session.diceRestartRequired
    for control in diceFaceControls {
      control.isEnabled = !restart && session.diceCount < IOSRecoverySession.maximumDiceRolls
    }
    diceUndoControl?.isEnabled = !restart && session.diceCount > 0
    diceFinishControl?.isEnabled = !restart && session.diceCount >= IOSRecoverySession.minimumDiceRolls
  }

  private func renderInput(_ session: IOSRecoverySession) throws -> UIView {
    let restoring = session.phase == .entering
    if restoring, session.reviewingWords { return try renderRestoreReview(session) }
    if !restoring, session.answerCount == 3 {
      let heading = addText("Backup confirmed", size: 28, weight: "SemiBold")
      addText("Protect your vault on this device to finish setup. Keep your written backup somewhere safe.")
      addButton("Protect vault", filled: true) { self.mutate { try self.submitRecovery() } }
      addShowWordsAgain(session)
      return heading
    }
    let heading = addText(
      restoring ? "Restore your vault" : "Confirm your backup", size: 28, weight: "SemiBold")
    addText(restoring
      ? (session.editingPosition == nil
          ? "Enter your 24 English recovery words in their original order."
          : "Choose a replacement below, or keep the current word unchanged.")
      : "Use your written backup to confirm the three requested words.")
    selectedWords = stack()
    if restoring { column.addArrangedSubview(selectedWords!) }
    inputTitle = addText("", size: 16, weight: "SemiBold")
    let prefix = IOSRecoveryPrefixView(session)
    prefixView = prefix
    column.addArrangedSubview(prefix)
    matches = stack()
    column.addArrangedSubview(matches!)
    for letters in ["abcdef", "ghijkl", "mnopqr", "stuvwx", "yz"] {
      let row = stack(); row.axis = .horizontal; row.distribution = .fillEqually; row.spacing = 0
      for letter in letters.utf8 {
        row.addArrangedSubview(button(IOSRecoveryStyle.alphabet[Int(letter - 97)], filled: false) {
          self.mutate { try session.type(letter); try self.refreshInput() }
        })
      }
      column.addArrangedSubview(row)
    }
    addButton("Delete", filled: false) { self.mutate { try session.eraseLast(); try self.refreshInput() } }
    if restoring, session.editingPosition != nil {
      addButton("Keep current word", filled: false) {
        self.mutate {
          let position = session.editingPosition
          try session.keepCurrentWord()
          try self.render(postFocus: false)
          self.scroll.setContentOffset(.zero, animated: false)
          if let position, let target = self.inputTitle {
            target.text = "Word \(position + 1) kept. Review all 24 words."
            target.accessibilityLabel = "Word \(position + 1) kept"
            self.postReviewFocus(target)
          }
        }
      }
    } else if !restoring {
      primary = addButton("Protect vault", filled: true) {
        self.mutate { try self.submitRecovery() }
      }
      addShowWordsAgain(session)
    }
    try refreshInput()
    return heading
  }

  private func renderRestoreReview(_ session: IOSRecoverySession) throws -> UIView {
    let heading = addText("Review your recovery words", size: 28, weight: "SemiBold")
    addText("Check all 24 numbered words and their order. Select a word to replace only that position.")
    inputTitle = addText(session.lastEditedPosition.map {
      "Word \($0 + 1) replaced. Review all 24 words."
    } ?? "All 24 words entered. Review them before continuing.", size: 16, weight: "SemiBold")
    selectedWords = stack()
    column.addArrangedSubview(selectedWords!)
    for position in 0..<session.selectedCount {
      selectedWords?.addArrangedSubview(IOSRecoveryWordView(session, position) {
        self.mutate {
          try session.beginEditing(at: position)
          try self.render(postFocus: false)
          self.scroll.setContentOffset(.zero, animated: false)
          UIAccessibility.post(notification: .layoutChanged, argument: self.prefixView)
          UIAccessibility.post(notification: .announcement, argument: "Replacing word \(position + 1)")
        }
      })
    }
    primary = addButton("Confirm recovery words", filled: true) {
      self.mutate {
        do {
          try session.beginConfirmation()
          try self.render()
          self.scroll.setContentOffset(.zero, animated: false)
        } catch IOSVaultFailure.corrupt where session.phase == .entering {
          let guidance = "Check all 24 words and their order. Select a numbered word to replace it."
          self.inputTitle?.text = guidance
          UIAccessibility.post(notification: .announcement, argument: guidance)
        }
      }
    }
    primary?.isEnabled = session.readyForConfirmation
    return heading
  }
  private func submitRecovery() throws {
    try submission?.submit { self.finish($0) }
    if !closed { try render() }
  }
  private func addShowWordsAgain(_ session: IOSRecoverySession) {
    addButton("Show words again", filled: false) {
      self.mutate { try session.showWordsAgain(); self.page = 0; try self.render(); self.scroll.setContentOffset(.zero, animated: false) }
    }
  }

  private func refreshInput(postFocus: Bool = true) throws {
    guard let session, !closed else { return }
    let restoring = session.phase == .entering
    if restoring, session.reviewingWords {
      try render(postFocus: postFocus)
      scroll.setContentOffset(.zero, animated: false)
      return
    }
    if !restoring, session.answerCount == 3 {
      try render(postFocus: postFocus); scroll.setContentOffset(.zero, animated: false); return
    }
    if restoring {
      if let position = session.editingPosition {
        inputTitle?.text = "Replace word \(position + 1) of 24"
      } else {
        inputTitle?.text = "Enter word \(session.selectedCount + 1) of 24"
      }
    } else {
      inputTitle?.text = try session.confirmationPosition().map { "Enter word \($0 + 1)" } ?? "Three words entered"
    }
    prefixView?.invalidateIntrinsicContentSize()
    prefixView?.setNeedsDisplay()
    prefixView?.refreshAccessibility()
    clear(matches); clear(selectedWords)
    for index in try session.candidates() {
      matches?.addArrangedSubview(button(session.dictionary[index], filled: false) {
        self.mutate {
          let replaced = session.editingPosition
          let acceptedPosition = try session.inputPosition() ?? 0
          try session.select(index)
          try self.refreshInput(postFocus: replaced == nil)
          if let replaced, let target = self.inputTitle {
            target.accessibilityLabel = "Word \(replaced + 1) replaced"
            self.postReviewFocus(target)
          } else {
            UIAccessibility.post(notification: .announcement,
              argument: "Word \(acceptedPosition + 1) accepted")
          }
        }
      })
    }
    if restoring {
      let positions = session.editingPosition.map { [$0] }
        ?? Array(max(0, session.selectedCount - 3)..<session.selectedCount)
      for position in positions {
        selectedWords?.addArrangedSubview(IOSRecoveryWordView(session, position))
      }
    }
    primary?.isEnabled = !restoring && session.answerCount == 3
  }

  private func finish(_ result: Result<Void, IOSVaultFailure>) {
    guard !closed else { return }
    closed = true
    shield.isHidden = false
    column.accessibilityElementsHidden = true
    clearColumn()
    expiry?.invalidate(); expiry = nil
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
      else { self.dismiss(animated: false) { self.disappeared = true; self.completeIfReady() } }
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
            session.phase == .entering, IOSMonotonicClock.now() < session.deadline,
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
            session.phase != .closed, IOSMonotonicClock.now() < session.deadline,
            self.viewIfLoaded?.window != nil, target.isDescendant(of: self.view), self.displayIsSafe()
      else { return }
      #if DEBUG
      if let testScreenFocus = self.testScreenFocus { testScreenFocus(target); return }
      #endif
      UIAccessibility.post(notification: .screenChanged, argument: target)
    }
  }
  private func clearColumn() {
    closeControl?.removeFromSuperview(); closeControl = nil
    scroll.accessibilityElements = nil
    clear(column); inputTitle = nil; prefixView = nil; matches = nil; selectedWords = nil; primary = nil
    diceCountLabel = nil; diceMessageLabel = nil; diceFaceControls.removeAll()
    diceUndoControl = nil; diceFinishControl = nil
  }
  private func clear(_ stack: UIStackView?) { stack?.arrangedSubviews.forEach { stack?.removeArrangedSubview($0); $0.removeFromSuperview() } }
  private func stack() -> UIStackView { let stack = UIStackView(); stack.axis = .vertical; stack.spacing = 4; return stack }
  @discardableResult
  private func addText(_ text: String, size: CGFloat = 16, weight: String = "Regular") -> UILabel {
    let label = UILabel(); label.text = text; label.numberOfLines = 0
    label.font = IOSRecoveryStyle.font(size, weight)
    label.textColor = size == 28 ? IOSRecoveryStyle.heading : IOSRecoveryStyle.body
    label.adjustsFontForContentSizeCategory = true
    if size == 28 { label.accessibilityTraits.insert(.header) }
    column.addArrangedSubview(label)
    return label
  }
  @discardableResult
  private func addButton(_ title: String, filled: Bool, action: @escaping () -> Void) -> UIButton {
    let value = button(title, filled: filled, action: action); column.addArrangedSubview(value); return value
  }
  private func addCloseControl() {
    let row = UIView()
    let close = UIButton(type: .custom)
    close.translatesAutoresizingMaskIntoConstraints = false
    close.setImage(UIImage(systemName: "xmark", withConfiguration:
      UIImage.SymbolConfiguration(pointSize: 20, weight: .medium)), for: .normal)
    close.tintColor = IOSRecoveryStyle.heading
    close.accessibilityLabel = "Cancel"
    close.accessibilityHint = "Closes setup and clears the recovery input."
    close.addAction(UIAction { [weak self] _ in self?.close() }, for: .touchUpInside)
    column.addArrangedSubview(row)
    // Use the full-width scroll parent so the 44-point target stays hittable.
    scroll.addSubview(close)
    closeControl = close
    close.accessibilityElementsHidden = column.accessibilityElementsHidden
    scroll.accessibilityElements = [close, column]
    NSLayoutConstraint.activate([
      row.heightAnchor.constraint(equalToConstant: 48),
      close.widthAnchor.constraint(equalToConstant: 44),
      close.heightAnchor.constraint(equalToConstant: 44),
      // Align the glyph center with the 24-point trailing task-header inset.
      close.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -2),
      close.centerYAnchor.constraint(equalTo: row.centerYAnchor),
    ])
  }
  private func button(_ title: String, filled: Bool, action: @escaping () -> Void) -> UIButton {
    let button = IOSRecoveryButton(title: title, filled: filled)
    button.heightAnchor.constraint(greaterThanOrEqualToConstant: filled ? 56 : 48).isActive = true
    button.addAction(UIAction { [weak self] _ in if self?.closed == false { action() } }, for: .touchUpInside)
    return button
  }
}

enum IOSRecoveryStyle {
  static let alphabet = Array("abcdefghijklmnopqrstuvwxyz").map(String.init)
  static func role(_ light: UInt32, _ dark: UInt32) -> UIColor {
    UIColor { traits in let rgb = traits.userInterfaceStyle == .dark ? dark : light
      return UIColor(red: CGFloat(rgb >> 16 & 255) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                     blue: CGFloat(rgb & 255) / 255, alpha: 1) }
  }
  static let ground = role(0xF8F7F3, 0x151B1D), base = role(0xF0F1ED, 0x1D2527)
  static let heading = role(0x1F2B2D, 0xF2F1EA), body = role(0x425457, 0xC5CDCD)
  static let secondary = role(0x5E6C6F, 0x98A5A5), buttonFill = role(0x283334, 0xE7ECE8)
  static let buttonInk = role(0xF8F7F3, 0x151B1D)
  static let disabledFill = role(0xE7ECE8, 0x283235)
  static func registerFonts() throws {
    for weight in ["Regular", "Medium", "SemiBold"] {
      if UIFont(name: "Geist-\(weight)", size: 16) != nil { continue }
      guard let frameworks = Bundle.main.privateFrameworksURL,
            let bundle = Bundle(url: frameworks.appendingPathComponent("App.framework")),
            let url = bundle.url(forResource: "Geist-\(weight)", withExtension: "ttf", subdirectory: "flutter_assets/assets/fonts")
      else { throw IOSVaultFailure.unavailable }
      CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
      guard UIFont(name: "Geist-\(weight)", size: 16) != nil else { throw IOSVaultFailure.unavailable }
    }
  }
  static func font(_ size: CGFloat, _ weight: String) -> UIFont {
    UIFontMetrics(forTextStyle: size == 28 ? .title1 : .body).scaledFont(for: UIFont(name: "Geist-\(weight)", size: size)!)
  }
  static func font(_ size: CGFloat, _ weight: String, compatibleWith traits: UITraitCollection) -> UIFont {
    UIFontMetrics(forTextStyle: size == 28 ? .title1 : .body).scaledFont(
      for: UIFont(name: "Geist-\(weight)", size: size)!, compatibleWith: traits)
  }
}

final class IOSRecoveryButton: UIButton {
  private let filled: Bool

  init(title: String, filled: Bool) {
    self.filled = filled
    super.init(frame: .zero)
    var configuration = UIButton.Configuration.plain()
    configuration.title = title
    configuration.background.cornerRadius = 14
    configuration.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 0, bottom: 12, trailing: 0)
    self.configuration = configuration
    titleLabel?.adjustsFontForContentSizeCategory = true
    titleLabel?.numberOfLines = 0
    titleLabel?.textAlignment = .center
    configurationUpdateHandler = { [weak self] _ in self?.refreshConfiguration() }
    refreshConfiguration()
  }

  required init?(coder: NSCoder) { nil }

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
      : .clear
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
  static func prefix(_ bytes: UnsafeBufferPointer<UInt8>, font: UIFont, width: CGFloat,
                     drawing: Bool) -> CGFloat {
    guard width > 0 else { return ceil(font.lineHeight) + 32 }
    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: IOSRecoveryStyle.heading]
    var x: CGFloat = 16
    var y: CGFloat = 16
    for byte in bytes {
      let letter = IOSRecoveryStyle.alphabet[Int(byte - 97)]
      let letterWidth = letter.size(withAttributes: attributes).width
      if x > 16 && x + letterWidth > width - 16 { x = 16; y += font.lineHeight }
      if drawing { letter.draw(at: CGPoint(x: x, y: y), withAttributes: attributes) }
      x += letterWidth
    }
    return ceil(y + font.lineHeight) + 16
  }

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

private final class IOSRecoveryWordView: UIControl {
  private let session: IOSRecoverySession
  private let position: Int
  private let activation: (() -> Void)?
  private var measuredWidth: CGFloat = 0
  init(_ session: IOSRecoverySession, _ position: Int, activation: (() -> Void)? = nil) {
    self.session = session; self.position = position; self.activation = activation
    super.init(frame: .zero)
    backgroundColor = .clear
    isAccessibilityElement = true
    accessibilityLabel = session.phase == .diceBase
      ? "Recomputation base word \(position + 1)"
      : "Recovery word \(position + 1)"
    if activation != nil {
      accessibilityTraits.insert(.button)
      accessibilityHint = "Replaces only word \(position + 1)."
      addAction(UIAction { [weak self] _ in self?.activation?() }, for: .touchUpInside)
    }
  }
  required init?(coder: NSCoder) { nil }
  override var intrinsicContentSize: CGSize {
    let font = IOSRecoveryStyle.font(18, "Medium")
    guard let index = try? session.wordIndex(at: position) else {
      return CGSize(width: UIView.noIntrinsicMetric, height: ceil(font.lineHeight) + 32)
    }
    return CGSize(width: UIView.noIntrinsicMetric,
      height: IOSRecoveryWordLayout.height(session.dictionary[index], font: font, width: bounds.width))
  }
  override func layoutSubviews() {
    super.layoutSubviews()
    if abs(measuredWidth - bounds.width) > 0.5 {
      measuredWidth = bounds.width; invalidateIntrinsicContentSize(); setNeedsDisplay()
    }
  }
  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    invalidateIntrinsicContentSize(); setNeedsDisplay()
  }
  override var accessibilityValue: String? {
    get { guard let index = try? session.wordIndex(at: position) else { return nil }; return session.dictionary[index] }
    set { }
  }
  override func accessibilityActivate() -> Bool {
    guard let activation else { return false }
    activation()
    return true
  }
  override func draw(_ rect: CGRect) {
    guard let index = try? session.wordIndex(at: position) else { return }
    let font = IOSRecoveryStyle.font(18, "Medium")
    IOSRecoveryWordLayout.draw(session.dictionary[index], position: position, font: font, bounds: bounds)
  }
}

private final class IOSRecoveryPrefixView: UIView {
  private let session: IOSRecoverySession
  private var measuredWidth: CGFloat = 0
  init(_ session: IOSRecoverySession) {
    self.session = session; super.init(frame: .zero)
    backgroundColor = IOSRecoveryStyle.base; layer.cornerRadius = 12
    isAccessibilityElement = true
    refreshAccessibility()
  }
  required init?(coder: NSCoder) { nil }
  override var intrinsicContentSize: CGSize {
    CGSize(width: UIView.noIntrinsicMetric, height: contentHeight(drawing: false))
  }
  override func layoutSubviews() {
    super.layoutSubviews()
    if abs(measuredWidth - bounds.width) > 0.5 {
      measuredWidth = bounds.width; invalidateIntrinsicContentSize(); setNeedsDisplay()
    }
  }
  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    invalidateIntrinsicContentSize(); setNeedsDisplay()
  }
  private func contentHeight(drawing: Bool) -> CGFloat {
    let font = IOSRecoveryStyle.font(20, "Medium")
    var height = ceil(font.lineHeight) + 32
    try? session.drawPrefix { bytes in
      height = IOSRecoveryWordLayout.prefix(bytes, font: font, width: bounds.width, drawing: drawing)
    }
    return height
  }
  func refreshAccessibility() {
    let position: Int?
    do { position = try session.inputPosition() } catch { position = nil }
    accessibilityLabel = position.map { "Recovery word input, word \($0 + 1) of 24" }
      ?? "Recovery word input"
    let value = (try? session.prefixText()) ?? ""
    accessibilityValue = value.isEmpty ? "No letters entered" : "Prefix \(value)"
    accessibilityHint = session.editingPosition == nil
      ? "Use the alphabet and candidate controls to enter this word."
      : "Use the alphabet and candidate controls to replace only this word."
  }
  override func draw(_ rect: CGRect) { _ = contentHeight(drawing: true) }
}
