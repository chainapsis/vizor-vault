import UIKit
import LocalAuthentication

enum IOSWalletPINPurpose: Equatable {
  case unlock
  case set
  case confirm
  case delete

  var title: String {
    switch self {
    case .unlock: return IOSNativeCopy.walletPINUnlockTitle
    case .set, .confirm: return IOSNativeCopy.walletPINNewWalletTitle
    case .delete: return IOSNativeCopy.walletPINDeleteTitle
    }
  }
  var prompt: String {
    switch self {
    case .unlock: return IOSNativeCopy.walletPINUnlockPrompt
    case .set: return IOSNativeCopy.walletPINSetPrompt
    case .confirm: return IOSNativeCopy.walletPINConfirmPrompt
    case .delete: return IOSNativeCopy.walletPINDeletePrompt
    }
  }
  var detail: String? {
    switch self {
    case .set: return IOSNativeCopy.walletPINSetDetail
    case .confirm: return IOSNativeCopy.walletPINConfirmDetail
    case .delete: return nil
    case .unlock: return nil
    }
  }
}

enum IOSWalletPINFeedback: Equatable {
  case none
  case mismatch
  case duplicate
  case delayed(milliseconds: UInt64)

  var immediateMessage: String? {
    switch self {
    case .none: return nil
    case .mismatch: return IOSNativeCopy.walletPINMismatch
    case .duplicate: return IOSNativeCopy.walletPINDuplicate
    case .delayed: return nil
    }
  }
}

/// Native-only six-digit entry. Digits live only in IOSWalletPIN and never in a
/// text field, String, MethodChannel payload, restoration state or diagnostic.
final class IOSWalletPINViewController: UIViewController {
  typealias Completion = (Result<IOSWalletPIN, IOSVaultFailure>) -> Void
  private let purpose: IOSWalletPINPurpose
  private let walletName: String?
  private let feedback: IOSWalletPINFeedback
  private var completion: Completion?
  private var setupAction: (() -> Void)?
  private let pin = IOSWalletPIN()
  private let shield = UIView()
  private let indicators = UIStackView()
  // Construct font-bearing views only after viewDidLoad registers the bundled
  // UIKit fonts. Cold unlock can be the first native controller in the process.
  private lazy var feedbackLabel = IOSNativeTextLabel(
    size: 14, weight: "Regular", lineHeight: 20)
  private var keypadControls: [UIButton] = []
  private var countdownTimer: Timer?
  private var countdownDeadline: TimeInterval?
  private var observers: [NSObjectProtocol] = []
  private var closed = false
  private weak var attachedScene: UIWindowScene?
  #if DEBUG
  var testDisplaySafety: (() -> Bool)?
  #endif

  init(
    purpose: IOSWalletPINPurpose,
    walletName: String? = nil,
    feedback: IOSWalletPINFeedback = .none,
    setupAction: (() -> Void)? = nil,
    completion: @escaping Completion
  ) {
    self.purpose = purpose
    self.walletName = walletName
    self.feedback = feedback
    self.setupAction = purpose == .unlock ? setupAction : nil
    self.completion = completion
    super.init(nibName: nil, bundle: nil)
    // A PIN covers its owning recovery/removal controller without dismissing it.
    // Actual background and capture still revoke through the existing observers.
    modalPresentationStyle = .overFullScreen
    isModalInPresentation = true
  }
  required init?(coder: NSCoder) { nil }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = IOSRecoveryStyle.ground
    do { try IOSRecoveryStyle.registerFonts() }
    catch {
      DispatchQueue.main.async { [weak self] in self?.finish(.failure(.unavailable)) }
      return
    }
    view.accessibilityViewIsModal = true
    let header = UIStackView()
    header.axis = .horizontal
    header.alignment = .bottom
    header.translatesAutoresizingMaskIntoConstraints = false
    let leading: UIView
    if purpose == .unlock {
      let spacer = UIView()
      spacer.isAccessibilityElement = false
      spacer.widthAnchor.constraint(equalToConstant: 44).isActive = true
      leading = spacer
    } else {
      let back = UIButton(type: .custom)
      back.setImage(IOSVaultIcon.back.image, for: .normal)
      back.imageView?.contentMode = .scaleAspectFit
      back.imageView?.widthAnchor.constraint(equalToConstant: 20).isActive = true
      back.imageView?.heightAnchor.constraint(equalToConstant: 20).isActive = true
      back.tintColor = IOSRecoveryStyle.buttonFill
      back.accessibilityLabel = IOSNativeCopy.walletPINBack
      back.accessibilityIdentifier = "native.wallet.pin.back"
      back.addAction(
        UIAction { [weak self] _ in self?.finish(.failure(.cancelled)) },
        for: .touchUpInside)
      back.widthAnchor.constraint(equalToConstant: 44).isActive = true
      back.heightAnchor.constraint(equalToConstant: 44).isActive = true
      leading = back
    }
    let title = IOSNativeTextLabel(size: 15, weight: "Medium", lineHeight: 20)
    title.text = purpose.title
    title.textAlignment = .center
    title.textColor = IOSRecoveryStyle.secondary
    let balance = UIView()
    balance.widthAnchor.constraint(equalToConstant: 44).isActive = true
    header.addArrangedSubview(leading)
    header.addArrangedSubview(title)
    header.addArrangedSubview(balance)
    view.addSubview(header)

    let scroll = UIScrollView()
    scroll.alwaysBounceVertical = false
    scroll.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scroll)
    let column = UIStackView()
    column.axis = .vertical
    column.alignment = .center
    column.spacing = 12
    column.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(column)

    let prompt = IOSNativeTitleLabel(size: 28)
    prompt.text = purpose.prompt
    prompt.textAlignment = .center
    column.addArrangedSubview(prompt)
    let detailText = purpose == .delete
      ? IOSNativeCopy.walletPINDeleteDetail(
        walletName: walletName.flatMap { $0.isEmpty ? nil : $0 }
          ?? IOSNativeCopy.walletPINDefaultWalletName)
      : purpose.detail
    if let detailText {
      let detail = IOSNativeTextLabel(size: 16, weight: "Regular", lineHeight: 24)
      detail.text = detailText
      detail.textAlignment = .center
      detail.textColor = IOSRecoveryStyle.secondary
      detail.numberOfLines = 0
      detail.widthAnchor.constraint(lessThanOrEqualToConstant: 310).isActive = true
      column.addArrangedSubview(detail)
    }

    indicators.axis = .horizontal
    indicators.alignment = .center
    indicators.distribution = .equalCentering
    indicators.spacing = 18
    indicators.accessibilityLabel = purpose.prompt
    indicators.accessibilityValue = IOSNativeCopy.walletPINProgress(0)
    indicators.isAccessibilityElement = true
    for _ in 0..<IOSWalletPIN.count {
      let dot = UIView()
      dot.backgroundColor = .clear
      dot.layer.borderWidth = 1.5
      dot.layer.borderColor = IOSRecoveryStyle.role(0xA9ABAB, 0x626767).resolvedColor(with: traitCollection).cgColor
      dot.layer.cornerRadius = 7
      dot.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        dot.widthAnchor.constraint(equalToConstant: 14),
        dot.heightAnchor.constraint(equalToConstant: 14),
      ])
      indicators.addArrangedSubview(dot)
    }
    feedbackLabel.text = feedback.immediateMessage
    feedbackLabel.textAlignment = .center
    feedbackLabel.textColor = IOSRecoveryStyle.warning
    feedbackLabel.numberOfLines = 1
    feedbackLabel.heightAnchor.constraint(equalToConstant: 20).isActive = true
    let indicatorStatus = UIStackView(arrangedSubviews: [indicators, feedbackLabel])
    indicatorStatus.axis = .vertical
    indicatorStatus.alignment = .center
    indicatorStatus.spacing = 16
    let indicatorContainer = UIView()
    indicatorContainer.translatesAutoresizingMaskIntoConstraints = false
    indicatorStatus.translatesAutoresizingMaskIntoConstraints = false
    indicatorContainer.addSubview(indicatorStatus)
    NSLayoutConstraint.activate([
      indicatorStatus.centerXAnchor.constraint(equalTo: indicatorContainer.centerXAnchor),
      indicatorStatus.centerYAnchor.constraint(equalTo: indicatorContainer.centerYAnchor),
      indicatorContainer.heightAnchor.constraint(equalToConstant: 66),
    ])
    column.setCustomSpacing(24, after: column.arrangedSubviews.last!)
    column.addArrangedSubview(indicatorContainer)

    let keypad = UIStackView()
    keypad.axis = .vertical
    keypad.spacing = 0
    keypad.translatesAutoresizingMaskIntoConstraints = false
    for row in [[1, 2, 3], [4, 5, 6], [7, 8, 9]] {
      keypad.addArrangedSubview(keypadRow(row.map(digitButton)))
    }
    let zeroRow = UIStackView()
    zeroRow.axis = .horizontal
    zeroRow.distribution = .fillEqually
    zeroRow.spacing = 0
    zeroRow.addArrangedSubview(UIView())
    zeroRow.addArrangedSubview(digitButton(0))
    let erase = UIButton(type: .system)
    erase.setImage(UIImage(systemName: "delete.backward"), for: .normal)
    erase.tintColor = IOSRecoveryStyle.buttonFill
    erase.accessibilityLabel = IOSNativeCopy.walletPINDelete
    erase.heightAnchor.constraint(equalToConstant: 72).isActive = true
    erase.addAction(UIAction { [weak self] _ in self?.removeDigit() }, for: .touchUpInside)
    keypadControls.append(erase)
    zeroRow.addArrangedSubview(erase)
    keypad.addArrangedSubview(zeroRow)
    let keypadFooter = UIView()
    keypadFooter.heightAnchor.constraint(equalToConstant: 52).isActive = true
    if purpose == .unlock, setupAction != nil {
      let setup = UIButton(type: .system)
      setup.translatesAutoresizingMaskIntoConstraints = false
      setup.setTitle(IOSNativeCopy.walletPINSetup, for: .normal)
      setup.titleLabel?.font = IOSRecoveryStyle.font(15, "Medium")
      setup.setTitleColor(IOSRecoveryStyle.secondary, for: .normal)
      setup.accessibilityLabel = IOSNativeCopy.walletPINSetup
      setup.accessibilityIdentifier = "native.wallet.pin.setup"
      setup.addAction(UIAction { [weak self] _ in self?.requestSetup() }, for: .touchUpInside)
      keypadFooter.addSubview(setup)
      NSLayoutConstraint.activate([
        setup.centerXAnchor.constraint(equalTo: keypadFooter.centerXAnchor),
        setup.centerYAnchor.constraint(equalTo: keypadFooter.centerYAnchor),
        setup.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      ])
    }
    let keypadArea = UIStackView(arrangedSubviews: [keypad, keypadFooter])
    keypadArea.axis = .vertical
    keypadArea.spacing = 0
    keypadArea.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(keypadArea)

    shield.translatesAutoresizingMaskIntoConstraints = false
    shield.backgroundColor = IOSRecoveryStyle.ground
    shield.accessibilityElementsHidden = true
    view.addSubview(shield)
    NSLayoutConstraint.activate([
      header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      header.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 10),
      header.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -10),
      header.heightAnchor.constraint(equalToConstant: 64),
      scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: keypadArea.topAnchor),
      column.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 56),
      column.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 24),
      column.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -24),
      column.bottomAnchor.constraint(lessThanOrEqualTo: scroll.contentLayoutGuide.bottomAnchor),
      keypadArea.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 28),
      keypadArea.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -28),
      keypadArea.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
      shield.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      shield.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      shield.topAnchor.constraint(equalTo: view.topAnchor),
      shield.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    observers.append(NotificationCenter.default.addObserver(
      forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.finish(.failure(.cancelled)) })
    if #unavailable(iOS 17.0) {
      observers.append(NotificationCenter.default.addObserver(
        forName: UIScreen.capturedDidChangeNotification, object: nil, queue: .main
      ) { [weak self] _ in self?.captureChanged() })
    } else {
      registerForTraitChanges([UITraitSceneCaptureState.self]) {
        (owner: IOSWalletPINViewController, _: UITraitCollection) in
        owner.captureChanged()
      }
    }
    beginCountdownIfNeeded()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    attachedScene = view.window?.windowScene
    guard displayIsSafe() else { finish(.failure(.screenCaptureActive)); return }
    shield.isHidden = true
    UIAccessibility.post(notification: .screenChanged, argument: indicators)
  }

  override func viewWillDisappear(_ animated: Bool) {
    shield.isHidden = false
    super.viewWillDisappear(animated)
  }

  private func keypadRow(_ buttons: [UIButton]) -> UIStackView {
    let row = UIStackView(arrangedSubviews: buttons)
    row.axis = .horizontal
    row.distribution = .fillEqually
    row.spacing = 0
    return row
  }
  private func digitButton(_ value: Int) -> UIButton {
    let button = UIButton(type: .system)
    button.setTitle(String(value), for: .normal)
    button.titleLabel?.font = IOSRecoveryStyle.font(30, "Regular")
    button.setTitleColor(IOSRecoveryStyle.heading, for: .normal)
    button.heightAnchor.constraint(equalToConstant: 72).isActive = true
    button.backgroundColor = .clear
    button.addAction(UIAction { [weak self] _ in self?.append(UInt8(value)) }, for: .touchUpInside)
    keypadControls.append(button)
    return button
  }
  private func append(_ digit: UInt8) {
    guard !closed, displayIsSafe(), pin.append(digit) else { return }
    refreshIndicators()
    if pin.isComplete { finish(.success(pin)) }
  }
  private func removeDigit() {
    guard !closed else { return }
    pin.removeLast()
    refreshIndicators()
  }
  private func refreshIndicators() {
    for (index, view) in indicators.arrangedSubviews.enumerated() {
      let filled = index < pin.length
      view.backgroundColor = filled ? IOSRecoveryStyle.heading : .clear
      view.layer.borderWidth = filled ? 0 : 1.5
    }
    indicators.accessibilityValue = IOSNativeCopy.walletPINProgress(pin.length)
  }
  private func beginCountdownIfNeeded() {
    guard case .delayed(let milliseconds) = feedback else { return }
    countdownDeadline = IOSMonotonicClock.now() + TimeInterval(milliseconds) / 1_000
    setKeypadEnabled(false)
    refreshCountdown()
    guard countdownDeadline != nil else { return }
    let timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
      self?.refreshCountdown()
    }
    timer.tolerance = 0.025
    countdownTimer = timer
  }
  private func refreshCountdown() {
    guard let countdownDeadline else { return }
    let remaining = max(0, countdownDeadline - IOSMonotonicClock.now())
    if remaining <= 0 {
      countdownTimer?.invalidate()
      countdownTimer = nil
      self.countdownDeadline = nil
      feedbackLabel.text = nil
      setKeypadEnabled(true)
      return
    }
    let seconds = Int(ceil(remaining))
    feedbackLabel.text = IOSNativeCopy.walletPINRetryCountdown(
      minutes: seconds / 60, seconds: seconds % 60)
  }
  private func setKeypadEnabled(_ enabled: Bool) {
    keypadControls.forEach { $0.isEnabled = enabled }
    keypadControls.forEach { $0.alpha = enabled ? 1 : 0.32 }
  }
  private func displayIsSafe() -> Bool {
    #if DEBUG
    if let testDisplaySafety { return testDisplaySafety() }
    #endif
    guard UIApplication.shared.applicationState == .active,
          let scene = attachedScene ?? view.window?.windowScene,
          scene.activationState == .foregroundActive else { return false }
    return !scene.screen.isCaptured
  }
  private func captureChanged() {
    guard !closed, !displayIsSafe() else { return }
    finish(.failure(.screenCaptureActive))
  }
  private func requestSetup() {
    guard !closed, let action = setupAction else { return }
    closed = true
    countdownTimer?.invalidate()
    countdownTimer = nil
    countdownDeadline = nil
    pin.erase()
    shield.isHidden = false
    observers.forEach(NotificationCenter.default.removeObserver)
    observers.removeAll()
    setupAction = nil
    completion = nil
    dismiss(animated: false, completion: action)
  }
  private func finish(_ result: Result<IOSWalletPIN, IOSVaultFailure>) {
    guard !closed else { return }
    closed = true
    countdownTimer?.invalidate()
    countdownTimer = nil
    countdownDeadline = nil
    shield.isHidden = false
    observers.forEach(NotificationCenter.default.removeObserver)
    observers.removeAll()
    let callback = completion
    completion = nil
    setupAction = nil
    if case .failure = result { pin.erase() }
    dismiss(animated: false) { callback?(result) }
  }

  func interrupt() {
    precondition(Thread.isMainThread)
    finish(.failure(.cancelled))
  }

  #if DEBUG
  func testCaptureTraitChanged() { captureChanged() }
  #endif
}

/// Owns one visible PIN prompt and its exact asynchronous native attempt. A
/// cancellation revokes the attempt generation first, then waits for any
/// accepted worker to return before reporting that cleanup is complete.
final class IOSWalletPINAttemptFlow {
  typealias Attempt = (IOSWalletPIN, @escaping () -> Bool) throws -> IOSWalletAttemptResult
  typealias Presenter = (IOSWalletPINViewController) throws -> Void
  typealias Completion = (Result<IOSWalletAttemptResult, IOSVaultFailure>) -> Void
  typealias SetupCompletion = (Result<Void, IOSVaultFailure>) -> Void

  private let purpose: IOSWalletPINPurpose
  private let walletName: String?
  private let worker: DispatchQueue
  private let presenter: Presenter
  private let attempt: Attempt
  private let revokedSuccessCleanup: (() throws -> Void)?
  private let setupCleanup: (() throws -> Void)?
  private let lock = NSLock()
  private var generation: UInt64 = 0
  private var running = false
  private var closed = false
  private var completion: Completion?
  private var setupCompletion: SetupCompletion?
  private var setupRequested = false
  private var setupCleanupRunning = false
  private var cleanupWaiters: [() -> Void] = []
  private var cancellationResultWaiters: [Completion] = []
  private weak var controller: IOSWalletPINViewController?

  init(
    purpose: IOSWalletPINPurpose,
    walletName: String? = nil,
    worker: DispatchQueue,
    presenter: @escaping Presenter,
    attempt: @escaping Attempt,
    revokedSuccessCleanup: (() throws -> Void)? = nil,
    setupCleanup: (() throws -> Void)? = nil
  ) {
    self.purpose = purpose
    self.walletName = walletName
    self.worker = worker
    self.presenter = presenter
    self.attempt = attempt
    self.revokedSuccessCleanup = revokedSuccessCleanup
    self.setupCleanup = purpose == .unlock ? setupCleanup : nil
  }

  func start(
    setupCompletion: SetupCompletion? = nil,
    completion: @escaping Completion
  ) {
    precondition(Thread.isMainThread)
    lock.lock()
    guard !closed, self.completion == nil,
          setupCompletion == nil || setupCleanup != nil else {
      lock.unlock(); completion(.failure(.busy)); return
    }
    self.completion = completion
    self.setupCompletion = setupCompletion
    lock.unlock()
    present(feedback: .none)
  }

  private func present(feedback: IOSWalletPINFeedback) {
    precondition(Thread.isMainThread)
    lock.lock()
    guard !closed, !running, completion != nil else { lock.unlock(); finishCancelledCleanup(); return }
    generation &+= 1
    let ticket = generation
    lock.unlock()
    let controller = IOSWalletPINViewController(
      purpose: purpose, walletName: walletName, feedback: feedback,
      setupAction: setupCleanup == nil ? nil : { [weak self] in
        self?.requestSetup(ticket: ticket)
      }
    ) { [weak self] result in
      self?.received(result, ticket: ticket)
    }
    self.controller = controller
    do { try presenter(controller) }
    catch { finish(.failure((error as? IOSVaultFailure) ?? .inactive), ticket: ticket) }
  }

  private func requestSetup(ticket: UInt64) {
    precondition(Thread.isMainThread)
    lock.lock()
    guard !closed, generation == ticket, setupCleanup != nil else {
      lock.unlock(); return
    }
    setupRequested = true
    closed = true
    generation &+= 1
    let running = running
    lock.unlock()
    if !running { beginSetupCleanup(after: nil) }
  }

  func cancel(completion: (() -> Void)? = nil) {
    precondition(Thread.isMainThread)
    lock.lock()
    if let completion { cleanupWaiters.append(completion) }
    generation &+= 1
    closed = true
    let running = running
    lock.unlock()
    controller?.interrupt()
    if !running { finishCancelledCleanup() }
  }


  func cancelReporting(completion: @escaping Completion) {
    precondition(Thread.isMainThread)
    lock.lock()
    cancellationResultWaiters.append(completion)
    generation &+= 1
    closed = true
    let running = running
    lock.unlock()
    controller?.interrupt()
    if !running { finishCancelledCleanup() }
  }

  private func received(_ result: Result<IOSWalletPIN, IOSVaultFailure>, ticket: UInt64) {
    precondition(Thread.isMainThread)
    switch result {
    case .failure(let failure): finish(.failure(failure), ticket: ticket)
    case .success(let pin):
      lock.lock()
      let accepted = !closed && generation == ticket && !running
      if accepted { running = true }
      lock.unlock()
      guard accepted else { pin.erase(); finishCancelledCleanup(); return }
      worker.async { [weak self] in
        guard let self else { pin.erase(); return }
        let outcome: Result<IOSWalletAttemptResult, IOSVaultFailure>
        do {
          let value = try self.attempt(pin) { [weak self] in self?.isCurrent(ticket) == true }
          outcome = .success(value)
        } catch {
          outcome = .failure((error as? IOSVaultFailure) ?? .storage)
        }
        pin.erase()
        DispatchQueue.main.async {
          self.lock.lock(); self.running = false; let current = !self.closed && self.generation == ticket; self.lock.unlock()
          if current { self.receivedAttempt(outcome, ticket: ticket) }
          else { self.finishRevokedCleanup(outcome) }
        }
      }
    }
  }

  private func isCurrent(_ ticket: UInt64) -> Bool {
    lock.lock(); defer { lock.unlock() }
    return !closed && generation == ticket
  }

  private func receivedAttempt(
    _ result: Result<IOSWalletAttemptResult, IOSVaultFailure>,
    ticket: UInt64
  ) {
    precondition(Thread.isMainThread)
    switch result {
    case .success(let value) where value.outcome == .mismatch:
      present(feedback: value.delayMilliseconds > 0
        ? .delayed(milliseconds: value.delayMilliseconds) : .mismatch)
    case .success(let value) where value.outcome == .duplicate && purpose == .set:
      present(feedback: .duplicate)
    case .success(let value) where value.outcome == .delayed:
      present(feedback: .delayed(milliseconds: value.delayMilliseconds))
    case .failure(.authenticationCancelled), .failure(.authenticationFailed),
         .failure(.authenticationLocked), .failure(.authenticationTimeout):
      present(feedback: .none)
    default:
      finish(result, ticket: ticket)
    }
  }

  private func finish(_ result: Result<IOSWalletAttemptResult, IOSVaultFailure>, ticket: UInt64) {
    precondition(Thread.isMainThread)
    lock.lock()
    guard !closed, generation == ticket else { lock.unlock(); finishCancelledCleanup(); return }
    closed = true
    generation &+= 1
    let callback = completion
    completion = nil
    setupCompletion = nil
    let waiters = cleanupWaiters
    cleanupWaiters.removeAll()
    let resultWaiters = cancellationResultWaiters
    cancellationResultWaiters.removeAll()
    lock.unlock()
    callback?(result)
    resultWaiters.forEach { $0(result) }
    waiters.forEach { $0() }
  }

  private func finishCancelledCleanup() {
    precondition(Thread.isMainThread)
    lock.lock()
    guard !running else { lock.unlock(); return }
    if setupRequested {
      lock.unlock()
      beginSetupCleanup(after: nil)
      return
    }
    let callback = completion
    completion = nil
    let waiters = cleanupWaiters
    cleanupWaiters.removeAll()
    let resultWaiters = cancellationResultWaiters
    cancellationResultWaiters.removeAll()
    lock.unlock()
    let result: Result<IOSWalletAttemptResult, IOSVaultFailure> = .failure(.cancelled)
    callback?(result)
    resultWaiters.forEach { $0(result) }
    waiters.forEach { $0() }
  }

  private func finishRevokedCleanup(
    _ outcome: Result<IOSWalletAttemptResult, IOSVaultFailure>
  ) {
    precondition(Thread.isMainThread)
    lock.lock()
    guard !running else { lock.unlock(); return }
    if setupRequested {
      lock.unlock()
      beginSetupCleanup(after: outcome)
      return
    }
    if case .success(let value) = outcome,
       value.outcome == .ok,
       let revokedSuccessCleanup {
      running = true
      lock.unlock()
      worker.async { [weak self] in
        guard let self else { return }
        var cleanupFailed = false
        do { try revokedSuccessCleanup() }
        catch { cleanupFailed = true }
        DispatchQueue.main.async {
          self.lock.lock(); self.running = false; self.lock.unlock()
          self.finishRevokedCleanupAfterDrain(outcome, cleanupFailed: cleanupFailed)
        }
      }
      return
    }
    lock.unlock()
    finishRevokedCleanupAfterDrain(outcome, cleanupFailed: false)
  }

  private func finishRevokedCleanupAfterDrain(
    _ outcome: Result<IOSWalletAttemptResult, IOSVaultFailure>,
    cleanupFailed: Bool
  ) {
    precondition(Thread.isMainThread)
    lock.lock()
    guard !running else { lock.unlock(); return }
    let callback = completion
    completion = nil
    let waiters = cleanupWaiters
    cleanupWaiters.removeAll()
    let resultWaiters = cancellationResultWaiters
    cancellationResultWaiters.removeAll()
    lock.unlock()
    let result: Result<IOSWalletAttemptResult, IOSVaultFailure>
    if cleanupFailed { result = .failure(.storage) }
    else if case .failure(.storage) = outcome { result = .failure(.storage) }
    else if case .success(let value) = outcome,
            value.outcome == .ok, revokedSuccessCleanup == nil { result = .success(value) }
    else { result = .failure(.cancelled) }
    callback?(result)
    resultWaiters.forEach { $0(result) }
    waiters.forEach { $0() }
  }

  private func beginSetupCleanup(
    after outcome: Result<IOSWalletAttemptResult, IOSVaultFailure>?
  ) {
    precondition(Thread.isMainThread)
    lock.lock()
    guard setupRequested, !running, !setupCleanupRunning,
          let setupCleanup else { lock.unlock(); return }
    setupCleanupRunning = true
    lock.unlock()
    worker.async { [weak self] in
      guard let self else { return }
      let result: Result<Void, IOSVaultFailure>
      do {
        try setupCleanup()
        if case .failure(.storage)? = outcome { result = .failure(.storage) }
        else { result = .success(()) }
      } catch {
        result = .failure((error as? IOSVaultFailure) ?? .storage)
      }
      DispatchQueue.main.async { self.finishSetupCleanup(result) }
    }
  }

  private func finishSetupCleanup(_ result: Result<Void, IOSVaultFailure>) {
    precondition(Thread.isMainThread)
    lock.lock()
    guard setupCleanupRunning else { lock.unlock(); return }
    setupCleanupRunning = false
    let callback = setupCompletion
    setupCompletion = nil
    completion = nil
    let waiters = cleanupWaiters
    cleanupWaiters.removeAll()
    let resultWaiters = cancellationResultWaiters
    cancellationResultWaiters.removeAll()
    lock.unlock()
    callback?(result)
    let cancellation: Result<IOSWalletAttemptResult, IOSVaultFailure>
    switch result {
    case .success: cancellation = .failure(.cancelled)
    case .failure(let failure): cancellation = .failure(failure)
    }
    resultWaiters.forEach { $0(cancellation) }
    waiters.forEach { $0() }
  }

  #if DEBUG
  func testRequestSetup() {
    precondition(Thread.isMainThread)
    lock.lock()
    let ticket = generation
    lock.unlock()
    requestSetup(ticket: ticket)
  }
  #endif
}

/// Native-only old PIN -> new PIN -> confirmation transaction. The old-PIN
/// authorization is the only value retained between screens; wallet material
/// is reopened by Rust only after the confirmed new PIN is submitted.
final class IOSWalletPasscodeChangeFlow {
  typealias Presenter = (IOSWalletPINViewController) throws -> Void
  typealias Attempt = (IOSWalletPIN, Data, @escaping () -> Bool) throws -> IOSWalletAttemptResult

  private let worker: DispatchQueue
  private let presenter: Presenter
  private let oldAttempt: Attempt
  private let newAttempt: Attempt
  private let release: (Data) throws -> Void
  private let lock = NSLock()
  private var generation: UInt64 = 1
  private var running = false
  private var closed = false
  private var firstNewPIN: IOSWalletPIN?
  private var authorization = Data()
  private weak var controller: IOSWalletPINViewController?
  private var terminal: ((Result<Void, IOSVaultFailure>) -> Void)?
  private var cleanupWaiters: [() -> Void] = []
  private var cancellationResultWaiters: [(Result<Void, IOSVaultFailure>) -> Void] = []

  init(
    store: IOSMultiWalletStore,
    worker: DispatchQueue,
    presenter: @escaping Presenter
  ) {
    self.worker = worker
    self.presenter = presenter
    oldAttempt = { pin, _, current in
      let context = LAContext()
      defer { context.invalidate() }
      context.touchIDAuthenticationAllowableReuseDuration = 0
      context.localizedReason = IOSNativeCopy.unlockWalletAuthenticationReason
      return try store.perform(kind: .oldPasscode, pin: pin, context: context, current: current)
    }
    newAttempt = { pin, authorization, current in
      let context = LAContext()
      defer { context.invalidate() }
      context.touchIDAuthenticationAllowableReuseDuration = 0
      context.localizedReason = IOSNativeCopy.unlockWalletAuthenticationReason
      return try store.perform(
        kind: .newPasscode, pin: pin, continuation: authorization,
        context: context, current: current)
    }
    release = { try store.releasePending($0) }
  }

  #if DEBUG
  init(
    worker: DispatchQueue,
    presenter: @escaping Presenter,
    oldAttempt: @escaping Attempt,
    newAttempt: @escaping Attempt,
    release: @escaping (Data) throws -> Void
  ) {
    self.worker = worker; self.presenter = presenter
    self.oldAttempt = oldAttempt; self.newAttempt = newAttempt; self.release = release
  }
  #endif

  func start(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard terminal == nil, !closed else { completion(.failure(.busy)); return }
    terminal = completion
    present(.unlock, feedback: .none, handler: receivedOldPIN)
  }

  func cancel(completion: (() -> Void)? = nil) {
    precondition(Thread.isMainThread)
    lock.lock()
    if let completion { cleanupWaiters.append(completion) }
    closed = true; generation &+= 1
    let running = running
    lock.unlock()
    firstNewPIN?.erase(); firstNewPIN = nil
    controller?.interrupt()
    if !running { cleanupAndFinish(.failure(.cancelled)) }
  }

  func cancelReporting(
    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    lock.lock()
    cancellationResultWaiters.append(completion)
    closed = true
    generation &+= 1
    let running = running
    lock.unlock()
    firstNewPIN?.erase()
    firstNewPIN = nil
    controller?.interrupt()
    if !running { cleanupAndFinish(.failure(.cancelled)) }
  }

  private func present(
    _ purpose: IOSWalletPINPurpose,
    feedback: IOSWalletPINFeedback,
    handler: @escaping (Result<IOSWalletPIN, IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard !closed else { cleanupAndFinish(.failure(.cancelled)); return }
    let controller = IOSWalletPINViewController(
      purpose: purpose, feedback: feedback, completion: handler)
    self.controller = controller
    do { try presenter(controller) }
    catch { cleanupAndFinish(.failure((error as? IOSVaultFailure) ?? .inactive)) }
  }

  private func receivedOldPIN(_ result: Result<IOSWalletPIN, IOSVaultFailure>) {
    switch result {
    case .failure(let failure): cleanupAndFinish(.failure(failure))
    case .success(let pin): run(
      pin, authorization: Data(), attempt: oldAttempt, commitsChange: false
    ) { [weak self] result in
      guard let self else { return }
      switch result {
      case .success(let value) where value.outcome == .ok && value.continuation.count == 32:
        self.authorization = value.continuation
        self.presentNewPIN()
      case .success(let value) where value.outcome == .mismatch:
        self.present(
          .unlock,
          feedback: value.delayMilliseconds > 0
            ? .delayed(milliseconds: value.delayMilliseconds) : .mismatch,
          handler: self.receivedOldPIN)
      case .success(let value) where value.outcome == .delayed:
        self.present(
          .unlock, feedback: .delayed(milliseconds: value.delayMilliseconds),
          handler: self.receivedOldPIN)
      case .success(let value):
        self.cleanupAndFinish(.failure(IOSMultiWalletStore.failure(for: value.outcome)))
      case .failure(let failure): self.cleanupAndFinish(.failure(failure))
      }
    }
    }
  }

  private func presentNewPIN(feedback: IOSWalletPINFeedback = .none) {
    firstNewPIN?.erase(); firstNewPIN = nil
    present(.set, feedback: feedback) { [weak self] result in
      guard let self else { return }
      switch result {
      case .failure(let failure): self.cleanupAndFinish(.failure(failure))
      case .success(let pin): self.firstNewPIN = pin; self.presentConfirmation()
      }
    }
  }

  private func presentConfirmation() {
    guard let firstNewPIN else { cleanupAndFinish(.failure(.cancelled)); return }
    present(.confirm, feedback: .none) { [weak self, weak firstNewPIN] result in
      guard let self else { return }
      switch result {
      case .failure(let failure): self.cleanupAndFinish(.failure(failure))
      case .success(let confirmation):
        guard let firstNewPIN, firstNewPIN.matches(confirmation) else {
          confirmation.erase(); self.presentNewPIN(); return
        }
        confirmation.erase()
        self.firstNewPIN = nil
        self.run(
          firstNewPIN, authorization: self.authorization,
          attempt: self.newAttempt, commitsChange: true
        ) { result in
          switch result {
          case .success(let value) where value.outcome == .ok:
            self.authorization.removeAll(keepingCapacity: false)
            self.cleanupAndFinish(.success(()))
          case .success(let value) where value.outcome == .duplicate && value.continuation.count == 32:
            self.authorization = value.continuation
            self.presentNewPIN(feedback: .duplicate)
          case .success(let value) where value.outcome == .delayed:
            self.presentNewPIN(feedback: .delayed(milliseconds: value.delayMilliseconds))
          case .success(let value):
            self.cleanupAndFinish(.failure(IOSMultiWalletStore.failure(for: value.outcome)))
          case .failure(let failure): self.cleanupAndFinish(.failure(failure))
          }
        }
      }
    }
  }

  private func run(
    _ pin: IOSWalletPIN,
    authorization: Data,
    attempt: @escaping Attempt,
    commitsChange: Bool,
    completion: @escaping (Result<IOSWalletAttemptResult, IOSVaultFailure>) -> Void
  ) {
    lock.lock()
    guard !closed, !running else { lock.unlock(); pin.erase(); cleanupAndFinish(.failure(.cancelled)); return }
    running = true
    let ticket = generation
    lock.unlock()
    worker.async { [weak self] in
      guard let self else { pin.erase(); return }
      let result: Result<IOSWalletAttemptResult, IOSVaultFailure>
      do { result = .success(try attempt(pin, authorization) { self.isCurrent(ticket) }) }
      catch { result = .failure((error as? IOSVaultFailure) ?? .storage) }
      pin.erase()
      DispatchQueue.main.async {
        self.lock.lock(); self.running = false
        let current = !self.closed && self.generation == ticket
        self.lock.unlock()
        if current { completion(result) }
        else if case .success(let value) = result,
                value.outcome == .ok, commitsChange {
          self.authorization.removeAll(keepingCapacity: false)
          self.cleanupAndFinish(.success(()))
        } else if case .success(let value) = result,
                  value.outcome == .ok {
          // Revocation after old-PIN authentication did not mutate the wallet.
          // Retain the exact late authorization only long enough for the common
          // cleanup path to release it, then report cancellation.
          self.authorization = value.continuation
          self.cleanupAndFinish(.failure(.cancelled))
        } else if case .failure(.storage) = result {
          self.cleanupAndFinish(.failure(.storage))
        } else {
          self.cleanupAndFinish(.failure(.cancelled))
        }
      }
    }
  }

  private func isCurrent(_ ticket: UInt64) -> Bool {
    lock.lock(); defer { lock.unlock() }
    return !closed && generation == ticket
  }

  private func cleanupAndFinish(_ result: Result<Void, IOSVaultFailure>) {
    precondition(Thread.isMainThread)
    lock.lock()
    guard !running, terminal != nil else { lock.unlock(); return }
    closed = true; generation &+= 1
    let callback = terminal; terminal = nil
    let waiters = cleanupWaiters; cleanupWaiters.removeAll()
    let resultWaiters = cancellationResultWaiters
    cancellationResultWaiters.removeAll()
    let token = authorization; authorization.removeAll(keepingCapacity: false)
    lock.unlock()
    firstNewPIN?.erase(); firstNewPIN = nil
    worker.async {
      var cleanupOK = true
      if !token.isEmpty { do { try self.release(token) } catch { cleanupOK = false } }
      DispatchQueue.main.async {
        callback?(cleanupOK ? result : .failure(.storage))
        let final: Result<Void, IOSVaultFailure> = cleanupOK ? result : .failure(.storage)
        resultWaiters.forEach { $0(final) }
        waiters.forEach { $0() }
      }
    }
  }
}
