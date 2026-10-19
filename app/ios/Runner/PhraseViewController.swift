import UIKit

/// Native secret UI. No UITextInput, IME, clipboard, state restoration or
/// complete-phrase String is used. Screen capture prevention is not promised.
final class IOSPhraseViewController: UIViewController {
  enum CaptureState { case safe, captured, unknown }
  let id: String
  private let coordinator: IOSVaultCoordinator
  private let storageOwner: IOSVaultStorageGate.Owner
  private let deadline: TimeInterval
  private var completion: ((Result<Void, IOSVaultFailure>) -> Void)?
  private var words: IOSPhraseWords?
  private var dictionary: [String] = []
  private var cleanupResult: Result<Void, IOSVaultFailure>?
  private var closeWaiters: [(Result<Void, IOSVaultFailure>) -> Void] = []
  private var closed = false
  private var started = false
  private var protectedHandoffObserved = false
  private var hasShownWords = false
  private var disappearanceStarted = false
  private var disappeared = false
  private var dismissalScheduled = false
  private var finishResult: Result<Void, IOSVaultFailure>?
  private var page = 0
  private let diagnostics = IOSPhraseDiagnosticTrace()
  var supportDiagnostic: [String: Any]? { diagnostics.wire }
  private var observers: [NSObjectProtocol] = []
  private var expiry: Timer?
  private weak var attachedWindow: UIWindow?
  private weak var attachedScene: UIWindowScene?
  private let shield = UIView()
  private let scroll = UIScrollView()
  private let column = UIStackView()
  #if DEBUG
  private var testCapture: (() -> CaptureState)?
  var testScreenFocus: ((UIView) -> Void)?
  func testCaptureChanged() { captureChanged() }
  var testShieldVisible: Bool { !shield.isHidden }
  func setTestCapture(_ capture: @escaping () -> CaptureState) { testCapture = capture }
  #endif

  init(id: String, coordinator: IOSVaultCoordinator, storageOwner: IOSVaultStorageGate.Owner,
       completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    self.id = id; self.coordinator = coordinator; self.completion = completion
    self.storageOwner = storageOwner
    deadline = IOSMonotonicClock.now() + 120
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .fullScreen
    isModalInPresentation = true
    restorationIdentifier = nil
  }
  required init?(coder: NSCoder) { nil }
  deinit {
    observers.forEach(NotificationCenter.default.removeObserver); expiry?.invalidate()
    if completion != nil { storageOwner.abandon() }
  }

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
    for name in [UIApplication.didEnterBackgroundNotification,
                 UIApplication.userDidTakeScreenshotNotification] {
      observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        self?.finish(.failure(.cancelled))
      })
    }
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
      finish(.failure(.unavailable)); return
    }
    guard UIApplication.shared.applicationState == .active,
          attachedScene?.activationState == .foregroundActive else { finish(.failure(.inactive)); return }
    do {
      try IOSRecoveryStyle.registerFonts()
      dictionary = try IOSRecoveryDictionary.load()
      started = true
      coordinator.withStorageOwner(storageOwner) { coordinator.revealPhrase(id: id, deadline: deadline, conceal: { [weak self] failure in
        self?.finish(.failure(failure))
      }, diagnostics: diagnostics) { [weak self] result in
        guard let self, !self.closed else { if case .success(let words) = result { words.close() }; return }
        switch result {
        case .failure(let failure): self.finish(.failure(failure))
        case .success(let words):
          guard IOSMonotonicClock.now() < self.deadline else { words.close(); self.finish(.failure(.expired)); return }
          self.words = words
          self.resumeWhenSafe()
        }
      } }
      guard !closed else { return }
      let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
        guard let self else { return }
        if IOSMonotonicClock.now() >= self.deadline { self.finish(.failure(.expired)) }
        else if !self.hasShownWords { self.resumeWhenSafe() }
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
  func close(afterCleanup: ((Result<Void, IOSVaultFailure>) -> Void)? = nil) {
    precondition(Thread.isMainThread)
    if completion == nil, let cleanupResult { afterCleanup?(cleanupResult); return }
    if let afterCleanup { closeWaiters.append(afterCleanup) }
    finish(.failure(.cancelled))
  }
  func willResignActive(protectedReadHandoff: Bool) {
    precondition(Thread.isMainThread)
    guard !closed else { return }
    // A native protected read may hand off to the OS prompt before any words
    // exist. Visible words never survive inactivity, even with a stale handoff.
    shield.isHidden = false
    column.accessibilityElementsHidden = true
    if words != nil || hasShownWords {
      finish(.failure(.cancelled))
    } else if !protectedReadHandoff {
      diagnostics.mark("phrase-auth-handoff")
      diagnostics.fail("handoff-missing")
      finish(.failure(.cancelled))
    } else if coordinator.phrasePresentationState(id: id).current {
      protectedHandoffObserved = true
    } else { finish(.failure(.cancelled)) }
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
    finish(.failure(.unavailable))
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
      column.accessibilityElementsHidden = true
      if canDeferPresentation {
        diagnostics.mark("phrase-waiting-display")
      } else { failPresentation(phase: "phrase-presentation") }
      return
    }
    if words != nil, !hasShownWords { render() }
  }

  private func captureChanged() {
    guard !closed, viewIfLoaded?.window != nil else { return }
    resumeWhenSafe()
  }
  private func displayIsSafe() -> Bool {
    captureState() == .safe && UIApplication.shared.applicationState == .active &&
      attachedScene?.activationState == .foregroundActive &&
      attachedWindow === view.window && attachedScene === view.window?.windowScene
  }

  private func render() {
    shield.isHidden = false
    column.accessibilityElementsHidden = true
    guard !closed else { return }
    guard coordinator.phrasePresentationState(id: id).current else {
      finish(.failure(.cancelled)); return
    }
    guard displayIsSafe() else { failPresentation(phase: "phrase-render"); return }
    guard IOSMonotonicClock.now() < deadline, let words, words.wordIndex(at: page * 6) != nil else { finish(.failure(.expired)); return }
    clearColumn()
    addButton("Hide recovery words", filled: false) { self.finish(.success(())) }
    let heading = addText("Your recovery words", size: 28, weight: "SemiBold")
    addText("Anyone with these words can spend your funds. Keep them private and in order.")
    addText("Words \(page * 6 + 1)–\(page * 6 + 6) of 24", size: 14)
    let group = UIStackView()
    group.axis = .vertical; group.spacing = 0
    group.backgroundColor = IOSRecoveryStyle.base; group.layer.cornerRadius = 12
    for position in page * 6..<(page * 6 + 6) { group.addArrangedSubview(IOSPhraseWordView(words, dictionary, position)) }
    column.addArrangedSubview(group)
    if page > 0 { addButton("Previous words", filled: false) { self.page -= 1; self.render(); self.scroll.setContentOffset(.zero, animated: false) } }
    if page < 3 { addButton("Next words", filled: true) { self.page += 1; self.render(); self.scroll.setContentOffset(.zero, animated: false) } }
    else { addButton("Done viewing", filled: true) { self.finish(.success(())) } }
    addText("Do not photograph or share this screen. It closes within two minutes of starting authentication.", size: 14)
    guard displayIsSafe() else { failPresentation(phase: "phrase-render"); return }
    guard IOSMonotonicClock.now() < deadline, words.wordIndex(at: page * 6 + 5) != nil else { finish(.failure(.expired)); return }
    guard !closed, coordinator.phrasePresentationState(id: id).current else {
      finish(.failure(.cancelled)); return
    }
    column.accessibilityElementsHidden = false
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
    column.accessibilityElementsHidden = true
    clearColumn()
    expiry?.invalidate(); expiry = nil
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
      else { self.dismiss(animated: false) { self.disappeared = true; self.completeIfReady() } }
    }
  }
  private func clearColumn() { column.arrangedSubviews.forEach { column.removeArrangedSubview($0); $0.removeFromSuperview() } }
  private func postScreenFocus(_ target: UIView) {
    DispatchQueue.main.async { [weak self, weak target] in
      guard let self, let target, !self.closed, self.words != nil,
            IOSMonotonicClock.now() < self.deadline, self.viewIfLoaded?.window != nil,
            target.isDescendant(of: self.view), self.displayIsSafe()
      else { return }
      #if DEBUG
      if let testScreenFocus = self.testScreenFocus { testScreenFocus(target); return }
      #endif
      UIAccessibility.post(notification: .screenChanged, argument: target)
    }
  }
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
  private func button(_ title: String, filled: Bool, action: @escaping () -> Void) -> UIButton {
    let button = IOSRecoveryButton(title: title, filled: filled)
    button.heightAnchor.constraint(greaterThanOrEqualToConstant: filled ? 56 : 48).isActive = true
    button.addAction(UIAction { [weak self] _ in if self?.closed == false { action() } }, for: .touchUpInside)
    return button
  }
}
private final class IOSPhraseWordView: UIView {
  private let words: IOSPhraseWords
  private let dictionary: [String]
  private let position: Int
  private var measuredWidth: CGFloat = 0
  init(_ words: IOSPhraseWords, _ dictionary: [String], _ position: Int) {
    self.words = words; self.dictionary = dictionary; self.position = position; super.init(frame: .zero)
    backgroundColor = .clear; isAccessibilityElement = true; accessibilityLabel = "Recovery word \(position + 1)"
  }
  required init?(coder: NSCoder) { nil }
  override var intrinsicContentSize: CGSize {
    let font = IOSRecoveryStyle.font(18, "Medium")
    guard let index = words.wordIndex(at: position) else {
      return CGSize(width: UIView.noIntrinsicMetric, height: ceil(font.lineHeight) + 32)
    }
    return CGSize(width: UIView.noIntrinsicMetric,
      height: IOSRecoveryWordLayout.height(dictionary[index], font: font, width: bounds.width))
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
    get { guard let index = words.wordIndex(at: position) else { return nil }; return dictionary[index] }
    set { }
  }
  override func draw(_ rect: CGRect) {
    guard let index = words.wordIndex(at: position) else { return }
    let font = IOSRecoveryStyle.font(18, "Medium")
    IOSRecoveryWordLayout.draw(dictionary[index], position: position, font: font, bounds: bounds)
  }
}
