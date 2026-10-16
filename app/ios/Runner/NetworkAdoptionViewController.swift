import UIKit

/// Native final consent for bounded network adoption. Shows no recovery words,
/// account data or payload; its only authority is one redemption of the
/// coordinator's one-use consent evidence.
final class IOSNetworkAdoptionViewController: UIViewController {
  private let scroll = UIScrollView()
  private let column = UIStackView()
  private let primary = UIButton(type: .system)
  private let dismissButton = UIButton(type: .system)
  private let status = UILabel()
  private var disclosure = IOSAdoptionDisclosure.useOnMainnet
  private var confirm: (() -> Void)?
  private var cancel: (() -> Void)?
  private var observers: [NSObjectProtocol] = []
  private weak var attachedWindow: UIWindow?
  private weak var attachedScene: UIWindowScene?
  private var disabled = false
  private var finishing = false
  private var disappearanceStarted = false
  private var disappeared = false
  private var dismissalScheduled = false
  private var closeWaiters: [(Result<Void, IOSVaultFailure>) -> Void] = []

  init() {
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .fullScreen
    isModalInPresentation = true
    restorationIdentifier = nil
  }
  required init?(coder: NSCoder) { nil }
  deinit { observers.forEach(NotificationCenter.default.removeObserver) }

  func present(from presenter: UIViewController, disclosure: IOSAdoptionDisclosure,
               confirm: @escaping () -> Void, cancel: @escaping () -> Void) throws {
    precondition(Thread.isMainThread)
    guard !disabled, presenter.presentedViewController == nil, presenter.viewIfLoaded?.window != nil,
          !presenter.isBeingPresented, !presenter.isBeingDismissed,
          UIApplication.shared.applicationState == .active else {
      throw IOSVaultFailure.inactive
    }
    try IOSRecoveryStyle.registerFonts()
    self.disclosure = disclosure
    self.confirm = confirm; self.cancel = cancel
    presenter.present(self, animated: false) {
      if self.presentingViewController !== presenter || self.view.window == nil { self.cancel?() }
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
    let copy = Self.copy(for: disclosure)
    addText(copy.title, size: 28, weight: "SemiBold")
    copy.body.forEach { addText($0) }
    addText(copy.note, size: 14)
    configure(primary, title: copy.action, filled: true)
    primary.accessibilityIdentifier = "networkAdoption.confirm"
    primary.addTarget(self, action: #selector(confirmAdoption), for: .touchUpInside)
    configure(dismissButton, title: "Cancel", filled: false)
    dismissButton.accessibilityIdentifier = "networkAdoption.cancel"
    dismissButton.addTarget(self, action: #selector(cancelAdoption), for: .touchUpInside)
    status.numberOfLines = 0; status.font = IOSRecoveryStyle.font(14, "Regular")
    status.adjustsFontForContentSizeCategory = true; status.textColor = IOSRecoveryStyle.body
    column.addArrangedSubview(status)
    // Before consent any interruption cancels; afterwards these callbacks are
    // cleared and the coordinator's lifetime alone decides.
    for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification,
                 UIApplication.userDidTakeScreenshotNotification] {
      observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        self?.cancel?()
      })
    }
    if #available(iOS 17.0, *) {
      registerForTraitChanges([UITraitSceneCaptureState.self]) { (owner: IOSNetworkAdoptionViewController, _: UITraitCollection) in
        if !owner.presentationIsCurrent { owner.cancel?() }
      }
    }
  }

  /// Fixed English copy per disclosure. Reconciliation never claims a pending
  /// network change; neither form shows words, account data or a target choice.
  static func copy(for disclosure: IOSAdoptionDisclosure)
    -> (title: String, body: [String], note: String, action: String) {
    switch disclosure {
    case .useOnMainnet:
      return ("Use this wallet on Zcash Mainnet", [
        "This phone keeps this wallet in the format of an earlier Zcash testnet version of this app. To sign on Zcash Mainnet, this phone saves a Mainnet copy of the same wallet and then removes the earlier copy.",
        "Your recovery words stay the same. No new words are created and none are shown.",
        "The Mainnet account Vizor already paired with this phone stays the same, so you do not need to pair again.",
        "Next, this phone asks you to authenticate. The earlier copy stays in place until the Mainnet copy is saved and checked.",
      ], "Keep your recovery backup available while this update finishes. This screen does not show recovery words.", "Use on Mainnet")
    case .finishUpdate:
      return ("Finish this phone's Mainnet update", [
        "This wallet's Mainnet copy is already saved on this phone. An older testnet-format copy of the same wallet remains and blocks signing until it is removed.",
        "Your recovery words and the Mainnet account Vizor paired with stay the same. Nothing about the network changes.",
        "Next, this phone asks you to authenticate, checks the Mainnet copy, and only then removes the older copy.",
      ], "Only the older copy on this phone is removed. Any other copies are unchanged.", "Finish update")
    }
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    disappearanceStarted = false; disappeared = false
    if finishing { completeDismissal(); return }
    attachedWindow = view.window; attachedScene = view.window?.windowScene
    if #unavailable(iOS 17.0), let screen = attachedScene?.screen {
      observers.append(NotificationCenter.default.addObserver(forName: UIScreen.capturedDidChangeNotification,
        object: screen, queue: .main) { [weak self] _ in if self?.presentationIsCurrent != true { self?.cancel?() } })
    }
    if !presentationIsCurrent { cancel?() }
  }
  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    if attachedWindow != nil, !finishing,
       attachedWindow !== view.window || attachedScene !== view.window?.windowScene { cancel?() }
  }
  override func viewWillDisappear(_ animated: Bool) {
    disappearanceStarted = true
    if !finishing { cancel?() }
    super.viewWillDisappear(animated)
  }
  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    disappeared = true; completeDismissal()
  }

  var presentationIsCurrent: Bool {
    precondition(Thread.isMainThread)
    guard !disabled, !finishing, UIApplication.shared.applicationState == .active,
          let window = viewIfLoaded?.window, attachedWindow === window,
          let scene = window.windowScene, attachedScene === scene,
          scene.activationState == .foregroundActive else { return false }
    if #available(iOS 17.0, *) { return traitCollection.sceneCaptureState == .inactive }
    return !scene.screen.isCaptured
  }

  /// Called once consent is redeemed or the owner finishes. The sheet stays
  /// visible and inert while the coordinator authenticates and commits.
  func disable() {
    precondition(Thread.isMainThread)
    disabled = true
    primary.isEnabled = false; primary.alpha = 0.5; dismissButton.isEnabled = false
    confirm = nil; cancel = nil
    status.text = "Finishing on this phone. Keep this app open."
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

  @objc private func confirmAdoption() {
    guard presentationIsCurrent else { cancel?(); return }
    confirm?()
  }
  @objc private func cancelAdoption() { cancel?() }
  private func addText(_ text: String, size: CGFloat = 16, weight: String = "Regular") {
    let label = UILabel(); label.text = text; label.numberOfLines = 0
    label.font = IOSRecoveryStyle.font(size, weight); label.adjustsFontForContentSizeCategory = true
    label.textColor = size == 28 ? IOSRecoveryStyle.heading : IOSRecoveryStyle.body
    column.addArrangedSubview(label)
  }
  private func configure(_ button: UIButton, title: String, filled: Bool) {
    button.setTitle(title, for: .normal)
    button.titleLabel?.font = IOSRecoveryStyle.font(16, "Medium")
    button.titleLabel?.adjustsFontForContentSizeCategory = true; button.titleLabel?.numberOfLines = 0
    button.titleLabel?.textAlignment = .center
    button.backgroundColor = filled ? IOSRecoveryStyle.buttonFill : .clear
    button.setTitleColor(filled ? IOSRecoveryStyle.buttonInk : IOSRecoveryStyle.heading, for: .normal)
    button.tintColor = IOSRecoveryStyle.heading
    button.layer.cornerRadius = 14; button.layer.borderWidth = filled ? 0 : 1
    button.layer.borderColor = IOSRecoveryStyle.secondary.resolvedColor(with: traitCollection).cgColor
    button.contentEdgeInsets = UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
    button.heightAnchor.constraint(greaterThanOrEqualToConstant: 56).isActive = true
    column.addArrangedSubview(button)
  }
}

/// Main-thread owner of one adoption intent: coordinator owners first, then the
/// native sheet, then exactly one consent redemption. Dismissal precedes the
/// terminal reply; a committed outcome is never reported as cancelled.
final class IOSVaultAdoptionFlow {
  typealias Completion = (Result<Void, IOSVaultFailure>) -> Void
  typealias Begin = (_ awaitConsent: @escaping (IOSAdoptionConsent) -> Void,
                     _ completion: @escaping Completion) -> Void
  private enum Phase { case new, preparing, confirming, consented, closing, closed }
  let id: String
  private var begin: Begin?
  private var redeem: ((IOSAdoptionConsent) -> Bool)?
  private var cancelOwner: ((String) -> Bool)?
  private var foreground: (() -> Bool)?
  private var presentationCurrent: (() -> Bool)?
  private var present: ((IOSAdoptionDisclosure, @escaping () -> Void, @escaping () -> Void) throws -> Void)?
  private var disable: (() -> Void)?
  private var dismiss: ((@escaping (Result<Void, IOSVaultFailure>) -> Void) -> Void)?
  private var consent: IOSAdoptionConsent?
  private var phase = Phase.new
  private var terminal: Result<Void, IOSVaultFailure>?
  private var launchReply: Completion?
  var isClosed: Bool { phase == .closed }
  var hasTerminal: Bool { terminal != nil }

  init(id: String, begin: @escaping Begin, redeem: @escaping (IOSAdoptionConsent) -> Bool,
       cancelOwner: @escaping (String) -> Bool,
       foreground: @escaping () -> Bool, presentationCurrent: @escaping () -> Bool,
       present: @escaping (IOSAdoptionDisclosure, @escaping () -> Void, @escaping () -> Void) throws -> Void,
       disable: @escaping () -> Void,
       dismiss: @escaping (@escaping (Result<Void, IOSVaultFailure>) -> Void) -> Void) {
    self.id = id; self.begin = begin; self.redeem = redeem; self.cancelOwner = cancelOwner
    self.foreground = foreground; self.presentationCurrent = presentationCurrent
    self.present = present; self.disable = disable; self.dismiss = dismiss
  }

  func start(completion: @escaping Completion) {
    precondition(Thread.isMainThread && phase == .new)
    launchReply = completion
    phase = .preparing
    let begin = self.begin; self.begin = nil
    begin?({ consent in self.awaitConsent(consent) }, { outcome in self.finish(outcome) })
  }

  private func awaitConsent(_ consent: IOSAdoptionConsent) {
    precondition(Thread.isMainThread)
    guard phase == .preparing, consent.id == id, foreground?() == true else { _ = cancelOwner?(id); return }
    self.consent = consent
    phase = .confirming
    do { try present?(consent.disclosure, { self.confirm() }, { self.cancel() }) }
    catch { cancel() }
  }

  /// Only the native controller's explicit action reaches this method.
  func confirm() {
    precondition(Thread.isMainThread)
    guard phase == .confirming, let consent else { return }
    guard foreground?() == true, presentationCurrent?() == true else { cancel(); return }
    // Commit the UI decision before callbacks so reentry cannot reuse it.
    self.consent = nil
    phase = .consented
    disable?()
    if redeem?(consent) != true { _ = cancelOwner?(id) }
  }

  /// Sheet Cancel, presentation loss or the exact channel cancellation. After
  /// consent only the coordinator decides whether the commit point passed.
  func cancel() {
    precondition(Thread.isMainThread)
    switch phase {
    case .preparing, .confirming:
      consent = nil
      if phase == .confirming { disable?() }
      _ = cancelOwner?(id)
    case .consented: _ = cancelOwner?(id)
    case .new, .closing, .closed: break
    }
  }

  /// Lifecycle interruption cancels only before consent. Afterwards an expected
  /// OS authentication prompt may deactivate the scene; the coordinator's
  /// lifetime still cancels on background, expiry or a non-handoff resign.
  func interruptBeforeConsent() {
    precondition(Thread.isMainThread)
    if phase == .preparing || phase == .confirming { cancel() }
  }

  func replay(completion: Completion) {
    precondition(Thread.isMainThread)
    completion(terminal ?? .failure(.busy))
  }

  private static func isCommitted(_ outcome: Result<Void, IOSVaultFailure>) -> Bool {
    switch outcome {
    case .success, .failure(.adoptionIncomplete), .failure(.adoptionUncertain): return true
    case .failure: return false
    }
  }

  private func finish(_ outcome: Result<Void, IOSVaultFailure>) {
    precondition(Thread.isMainThread)
    guard phase != .closing, phase != .closed else { return }
    phase = .closing
    consent = nil
    disable?()
    var dismissed = false
    let closed: (Result<Void, IOSVaultFailure>) -> Void = { cleanup in
      precondition(Thread.isMainThread)
      guard !dismissed else { return }
      dismissed = true
      var result = outcome
      if case .failure = cleanup, !Self.isCommitted(outcome) { result = .failure(.storage) }
      self.terminal = result
      let launch = self.launchReply; self.launchReply = nil
      // Retain only the immutable outcome, never UIKit, coordinator or Flutter closures.
      self.redeem = nil; self.cancelOwner = nil; self.foreground = nil; self.presentationCurrent = nil
      self.present = nil; self.disable = nil; self.dismiss = nil
      self.phase = .closed
      launch?(result)
    }
    if let dismiss { dismiss(closed) } else { closed(.success(())) }
  }
}

/// One adoption flow per process bridge. Exact-id replay returns the immutable
/// outcome; a different id never cancels or replaces the current flow.
final class IOSVaultAdoptionRegistry {
  private var current: IOSVaultAdoptionFlow?
  var hasOwner: Bool { precondition(Thread.isMainThread); return current.map { !$0.isClosed } ?? false }

  func launch(id: String, create: () throws -> IOSVaultAdoptionFlow,
              completion: @escaping IOSVaultAdoptionFlow.Completion) {
    precondition(Thread.isMainThread)
    if let current, current.id == id, current.hasTerminal { current.replay(completion: completion); return }
    guard current == nil || current!.isClosed else { completion(.failure(.busy)); return }
    do {
      let flow = try create()
      precondition(flow.id == id)
      current = flow; flow.start(completion: completion)
    } catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)) }
  }

  /// The terminal outcome, including a committed one, arrives on the launch reply.
  func cancel(id: String) -> Bool {
    precondition(Thread.isMainThread)
    guard let current, current.id == id, !current.isClosed else { return false }
    current.cancel()
    return true
  }

  func interrupt() {
    precondition(Thread.isMainThread)
    current?.interruptBeforeConsent()
  }
}
