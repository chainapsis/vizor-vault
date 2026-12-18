import Foundation

enum IOSWalletPINPurpose: Equatable {
  case unlock
  case current
  case set
  case confirm
  case delete
  case authorize

}

enum IOSWalletPINFeedback: Equatable {
  case none
  case mismatch
  case confirmationMismatch
  case duplicate
  case biometricCancelled
  case faceIDUnavailable, touchIDUnavailable, biometricsUnavailable, biometricsLockedOut
  case delayed(milliseconds: UInt64)

}

/// Owns one visible PIN prompt and its exact asynchronous native attempt. A
/// cancellation revokes the attempt generation first, then waits for any
/// accepted worker to return before reporting that cleanup is complete.
final class IOSWalletPINAttemptFlow {
  typealias Attempt = (IOSWalletPIN, @escaping () -> Bool) throws -> IOSWalletAttemptResult
  typealias Presenter = (IOSCredentialPrompt) throws -> Void
  typealias Completion = (Result<IOSWalletAttemptResult, IOSVaultFailure>) -> Void

  private let purpose: IOSWalletPINPurpose
  private var credentialMethod: IOSWalletCredentialMethod
  private let allowsMethodSelection: Bool
  private let worker: DispatchQueue
  private let presenter: Presenter
  private let attempt: Attempt
  private let revokedSuccessCleanup: ((Data) throws -> Void)?
  private let lock = NSLock()
  private var generation: UInt64 = 0
  private var running = false
  private var closed = false
  private var completion: Completion?
  private var cleanupWaiters: [() -> Void] = []
  private var cancellationResultWaiters: [Completion] = []
  private var controller: IOSCredentialPrompt?

  init(
    purpose: IOSWalletPINPurpose,
    credentialMethod: IOSWalletCredentialMethod = .pin,
    allowsMethodSelection: Bool = false,
    worker: DispatchQueue,
    presenter: @escaping Presenter,
    attempt: @escaping Attempt,
    revokedSuccessCleanup: ((Data) throws -> Void)? = nil
  ) {
    self.purpose = purpose
    self.credentialMethod = credentialMethod
    self.allowsMethodSelection = allowsMethodSelection
    self.worker = worker
    self.presenter = presenter
    self.attempt = attempt
    self.revokedSuccessCleanup = revokedSuccessCleanup
  }

  func start(
    completion: @escaping Completion
  ) {
    precondition(Thread.isMainThread)
    lock.lock()
    guard !closed, self.completion == nil else {
      lock.unlock(); completion(.failure(.busy)); return
    }
    self.completion = completion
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
    let handler: IOSCredentialPrompt.Completion = { [weak self] result in
      self?.received(result, ticket: ticket)
    }
    if let controller {
      controller.replace(
        purpose: purpose, feedback: feedback,
        credentialMethod: credentialMethod,
        completion: handler)
      return
    }
    let controller = IOSCredentialPrompt(
      purpose: purpose, feedback: feedback,
      credentialMethod: credentialMethod,
      allowsMethodSelection: allowsMethodSelection, completion: handler)
    self.controller = controller
    do { try presenter(controller) }
    catch { finish(.failure((error as? IOSVaultFailure) ?? .inactive), ticket: ticket) }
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

  func expireSigningApproval() {
    controller?.interrupt(.expired)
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
    case .failure(let failure):
      lock.lock()
      let draining = !closed && generation == ticket && running
      if draining { closed = true; generation &+= 1 }
      lock.unlock()
      if !draining { finish(.failure(failure), ticket: ticket) }
    case .success(let pin):
      credentialMethod = pin.method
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
    if case .success(let value) = result, value.biometricEnrollmentRetired {
      controller?.noteBiometricEnrollmentRetired()
    }
    switch result {
    case .failure(let failure) where (failure == .cancelled || failure == .unavailable) && purpose == .unlock &&
      controller?.isAwaitingUnlockBiometrics == true:
      // The exact worker has returned after draining its pending attempt.
      // A revoked/background operation never reaches this current-ticket path.
      // Retry requires a fresh user credential and the same enrolled factor.
      present(feedback: controller?.biometricRetryFeedback ?? .biometricCancelled)
    case .success(let value) where value.outcome == .mismatch:
      present(feedback: value.delayMilliseconds > 0
        ? .delayed(milliseconds: value.delayMilliseconds) : .mismatch)
    case .success(let value) where value.outcome == .duplicate && purpose == .set:
      present(feedback: .duplicate)
    case .success(let value) where value.outcome == .delayed:
      present(feedback: .delayed(milliseconds: value.delayMilliseconds))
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
    let waiters = cleanupWaiters
    cleanupWaiters.removeAll()
    let resultWaiters = cancellationResultWaiters
    cancellationResultWaiters.removeAll()
    lock.unlock()
    controller?.settle()
    callback?(result)
    resultWaiters.forEach { $0(result) }
    waiters.forEach { $0() }
  }

  private func finishCancelledCleanup() {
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
    let result: Result<IOSWalletAttemptResult, IOSVaultFailure> = .failure(.cancelled)
    controller?.settle()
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
    if case .success(let value) = outcome,
       value.outcome == .ok,
       let revokedSuccessCleanup {
      running = true
      lock.unlock()
      worker.async { [weak self] in
        guard let self else { return }
        var cleanupFailed = false
        do { try revokedSuccessCleanup(value.continuation) }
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
    else if case .failure(let failure) = outcome, failure.isBiometricPolicyChange {
      result = .failure(failure)
    }
    else if case .success(let value) = outcome,
            value.outcome == .ok, revokedSuccessCleanup == nil { result = .success(value) }
    else { result = .failure(.cancelled) }
    controller?.settle()
    callback?(result)
    resultWaiters.forEach { $0(result) }
    waiters.forEach { $0() }
  }

}

/// Native-only old PIN -> new PIN -> confirmation transaction. The old-PIN
/// authorization is the only value retained between screens; wallet material
/// is reopened by Rust only after the confirmed new PIN is submitted.
final class IOSWalletPasscodeChangeFlow {
  typealias Presenter = (IOSCredentialPrompt) throws -> Void
  typealias Attempt = (IOSWalletPIN, Data, @escaping () -> Bool) throws -> IOSWalletAttemptResult
  typealias Schedule = (TimeInterval, @escaping () -> Void) -> () -> Void
  static let mainSchedule: Schedule = { delay, callback in
    let work = DispatchWorkItem(block: callback)
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    return { work.cancel() }
  }

  private let worker: DispatchQueue
  private let presenter: Presenter
  private let oldAttempt: Attempt
  private let newAttempt: Attempt
  private let release: (Data) throws -> Void
  private let oldMethod: IOSWalletCredentialMethod
  private let monotonicNow: () -> TimeInterval
  private let schedule: Schedule
  private var cancelExpiry: (() -> Void)?
  private let lock = NSLock()
  private var generation: UInt64 = 1
  private var running = false
  private var closed = false
  private var firstNewPIN: IOSWalletPIN?
  private var authorization = Data()
  private var authorizationDeadline: TimeInterval?
  private var controller: IOSCredentialPrompt?
  private var terminal: ((Result<Void, IOSVaultFailure>) -> Void)?
  private var cleanupWaiters: [() -> Void] = []
  private var cancellationResultWaiters: [(Result<Void, IOSVaultFailure>) -> Void] = []
  private var presentedPINFailure: IOSVaultFailure?
  private(set) var awaitsSetAdvance = false
  /// Set by the owner before start; called on main when the grant deadline passes.
  var deadlineReached: (() -> Void)?

  init(
    store: IOSMultiWalletStore,
    oldMethod: IOSWalletCredentialMethod = .pin,
    worker: DispatchQueue,
    monotonicNow: @escaping () -> TimeInterval = IOSMonotonicClock.now,
    schedule: @escaping Schedule = IOSWalletPasscodeChangeFlow.mainSchedule,
    willPromptBiometrics: ((@escaping () -> Bool) throws -> Void)? = nil,
    presenter: @escaping Presenter
  ) {
    self.worker = worker
    self.oldMethod = oldMethod
    self.monotonicNow = monotonicNow
    self.schedule = schedule
    self.presenter = presenter
    oldAttempt = { pin, _, current in
      try store.perform(kind: .oldPasscode, pin: pin,
        willPromptBiometrics: willPromptBiometrics.map { hook in { _ in try hook(current) } },
        current: current)
    }
    newAttempt = { pin, authorization, current in
      return try store.perform(
        kind: .newPasscode, pin: pin, continuation: authorization,
        current: current)
    }
    release = { try store.releasePending($0) }
  }

  #if DEBUG
  init(
    worker: DispatchQueue,
    monotonicNow: @escaping () -> TimeInterval = IOSMonotonicClock.now,
    schedule: @escaping Schedule = IOSWalletPasscodeChangeFlow.mainSchedule,
    presenter: @escaping Presenter,
    oldAttempt: @escaping Attempt,
    newAttempt: @escaping Attempt,
    release: @escaping (Data) throws -> Void
  ) {
    self.worker = worker; self.presenter = presenter
    self.monotonicNow = monotonicNow; self.schedule = schedule
    self.oldMethod = .pin
    self.oldAttempt = oldAttempt; self.newAttempt = newAttempt; self.release = release
  }
  #endif

  func start(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard terminal == nil, !closed else { completion(.failure(.busy)); return }
    terminal = completion
    present(.current, feedback: .none, credentialMethod: oldMethod, handler: receivedOldPIN)
  }

  /// Discard only the candidate; the accepted old-credential grant and deadline stay native.
  func rewindConfirmation() -> Bool {
    precondition(Thread.isMainThread)
    guard !closed, !running, !awaitsSetAdvance, controller?.purpose == .confirm,
          firstNewPIN != nil, authorization.count == 32,
          authorizationDeadline.map({ monotonicNow() < $0 }) == true else { return false }
    generation &+= 1
    firstNewPIN?.erase(); firstNewPIN = nil
    awaitsSetAdvance = true
    let prompt = controller; controller = nil
    prompt?.settle()
    return true
  }

  func resumeSetAdvance() throws {
    precondition(Thread.isMainThread)
    guard !closed, !running, awaitsSetAdvance, controller == nil,
          authorization.count == 32,
          authorizationDeadline.map({ monotonicNow() < $0 }) == true else {
      throw IOSVaultFailure.expired
    }
    awaitsSetAdvance = false
    presentNewPIN()
  }

  func failSetAdvance(_ failure: IOSVaultFailure) {
    precondition(Thread.isMainThread)
    guard awaitsSetAdvance, !running, !closed else { return }
    cleanupAndFinish(.failure(failure))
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
    credentialMethod: IOSWalletCredentialMethod = .pin,
    allowsMethodSelection: Bool = false,
    handler: @escaping (Result<IOSWalletPIN, IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard !closed else { cleanupAndFinish(.failure(.cancelled)); return }
    if let controller {
      controller.replace(
        purpose: purpose, feedback: feedback,
        credentialMethod: credentialMethod,
        completion: handler)
      return
    }
    let controller = IOSCredentialPrompt(
      purpose: purpose, feedback: feedback,
      credentialMethod: credentialMethod,
      allowsMethodSelection: allowsMethodSelection, completion: handler)
    self.controller = controller
    do { try presenter(controller) }
    catch { cleanupAndFinish(.failure((error as? IOSVaultFailure) ?? .inactive)) }
  }

  private func receivedOldPIN(_ result: Result<IOSWalletPIN, IOSVaultFailure>) {
    switch result {
    case .failure(let failure): cancelFromPresentedPIN(failure)
    case .success(let pin):
      let candidateDeadline = monotonicNow() + IOSProtectedAction.seconds
      run(
        pin, authorization: Data(), deadline: candidateDeadline,
        attempt: oldAttempt, commitsChange: false
      ) { [weak self] result in
        guard let self else { return }
        switch result {
        case .success(let value) where value.outcome == .ok && value.continuation.count == 32:
          self.authorization = value.continuation
          self.authorizationDeadline = candidateDeadline
          self.armExpiry(candidateDeadline)
          self.presentNewPIN()
        case .success(let value) where value.outcome == .mismatch:
          self.present(
            .current,
            feedback: value.delayMilliseconds > 0
              ? .delayed(milliseconds: value.delayMilliseconds) : .mismatch,
            credentialMethod: self.oldMethod,
            handler: self.receivedOldPIN)
        case .success(let value) where value.outcome == .delayed:
          self.present(
            .current, feedback: .delayed(milliseconds: value.delayMilliseconds),
            credentialMethod: self.oldMethod, handler: self.receivedOldPIN)
        case .success(let value):
          self.cleanupAndFinish(.failure(IOSMultiWalletStore.failure(for: value.outcome)))
        case .failure(let failure): self.cleanupAndFinish(.failure(failure))
        }
      }
    }
  }

  private func presentNewPIN(feedback: IOSWalletPINFeedback = .none) {
    firstNewPIN?.erase(); firstNewPIN = nil
    present(.set, feedback: feedback, credentialMethod: oldMethod) { [weak self] result in
      guard let self else { return }
      switch result {
      case .failure(let failure): self.cancelFromPresentedPIN(failure)
      case .success(let pin):
        // The shared password set frame already collected both fields and the
        // operation owner compared them. PIN keeps its separate
        // native candidate and Confirm phase.
        if pin.method == .password { self.commitNewCredential(pin) }
        else { self.firstNewPIN = pin; self.presentConfirmation() }
      }
    }
  }

  private func presentConfirmation() {
    guard let firstNewPIN else { cleanupAndFinish(.failure(.cancelled)); return }
    present(
      .confirm, feedback: .none,
      credentialMethod: firstNewPIN.method
    ) { [weak self, weak firstNewPIN] result in
      guard let self else { return }
      switch result {
      case .failure(let failure): self.cancelFromPresentedPIN(failure)
      case .success(let confirmation):
        guard let firstNewPIN, firstNewPIN.matches(confirmation) else {
          confirmation.erase()
          self.presentNewPIN(feedback: .confirmationMismatch)
          return
        }
        confirmation.erase()
        self.firstNewPIN = nil
        self.commitNewCredential(firstNewPIN)
      }
    }
  }

  private func commitNewCredential(_ credential: IOSWalletPIN) {
    run(credential, authorization: authorization, deadline: authorizationDeadline,
        attempt: newAttempt, commitsChange: true) { result in
      switch result {
      case .success(let value) where value.outcome == .ok:
        self.authorization.removeAll(keepingCapacity: false)
        self.authorizationDeadline = nil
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

  private func run(
    _ pin: IOSWalletPIN,
    authorization: Data,
    deadline: TimeInterval?,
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
      let current = {
        self.isCurrent(ticket) && deadline.map { self.monotonicNow() < $0 } == true
      }
      do { result = .success(try attempt(pin, authorization, current)) }
      catch { result = .failure((error as? IOSVaultFailure) ?? .storage) }
      pin.erase()
      DispatchQueue.main.async {
        if case .success(let value) = result, value.biometricEnrollmentRetired {
          self.controller?.noteBiometricEnrollmentRetired()
        }
        self.lock.lock(); self.running = false
        let live = !self.closed && self.generation == ticket
        let current = live && (deadline.map { self.monotonicNow() < $0 } == true)
        self.lock.unlock()
        // A live submission that missed only its deadline is an expiry.
        let stopped = self.presentedPINFailure ?? (live ? .expired : .cancelled)
        if current { completion(result) }
        else if case .success(let value) = result,
                value.outcome == .ok, commitsChange {
          self.authorization.removeAll(keepingCapacity: false)
          self.authorizationDeadline = nil
          self.cleanupAndFinish(.success(()))
        } else if case .success(let value) = result,
                  value.outcome == .ok {
          // Revocation after old-PIN authentication did not mutate the wallet.
          // Retain the exact late authorization only long enough for the common
          // cleanup path to release it, then report cancellation.
          self.authorization = value.continuation
          self.cleanupAndFinish(.failure(stopped))
        } else if case .failure(.storage) = result {
          self.cleanupAndFinish(.failure(.storage))
        } else {
          self.cleanupAndFinish(.failure(stopped))
        }
      }
    }
  }

  /// The retained old-credential grant expires on its own clock, like
  /// Android's parent deadline; typing on the Set or Confirm phase cannot extend it.
  private func armExpiry(_ deadline: TimeInterval) {
    cancelExpiry?()
    cancelExpiry = schedule(max(0, deadline - monotonicNow())) { [weak self] in
      self?.expire(deadline)
    }
  }

  private func expire(_ deadline: TimeInterval) {
    precondition(Thread.isMainThread)
    cancelExpiry = nil
    guard !closed, terminal != nil, authorizationDeadline == deadline else { return }
    guard monotonicNow() >= deadline else { armExpiry(deadline); return }
    if let deadlineReached { deadlineReached() } else { expireAtDeadline() }
  }

  var grantExpired: Bool {
    precondition(Thread.isMainThread)
    return authorizationDeadline.map { monotonicNow() >= $0 } == true
  }

  /// Closes the change as expired in any phase. The owner routes the deadline
  /// through its credential revocation so Flutter learns of it without input.
  func expireAtDeadline() {
    precondition(Thread.isMainThread)
    guard !closed, terminal != nil, grantExpired else { return }
    // After Confirm Back no prompt exists; release the retained grant now,
    // like Android's parent expiry without an overlay.
    if awaitsSetAdvance, controller == nil, !running {
      awaitsSetAdvance = false
      cleanupAndFinish(.failure(.expired))
      return
    }
    guard let controller else { return }
    controller.interrupt(.expired)
    if !closed { cancelFromPresentedPIN(.expired) }
  }

  private func cancelFromPresentedPIN(_ failure: IOSVaultFailure) {
    precondition(Thread.isMainThread)
    lock.lock()
    if !closed {
      closed = true
      generation &+= 1
      presentedPINFailure = failure
    }
    let running = running
    lock.unlock()
    firstNewPIN?.erase()
    firstNewPIN = nil
    if !running { cleanupAndFinish(.failure(failure)) }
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
    authorizationDeadline = nil
    lock.unlock()
    cancelExpiry?(); cancelExpiry = nil
    firstNewPIN?.erase(); firstNewPIN = nil
    worker.async {
      var cleanupOK = true
      if !token.isEmpty { do { try self.release(token) } catch { cleanupOK = false } }
      DispatchQueue.main.async {
        self.controller?.settle()
        callback?(cleanupOK ? result : .failure(.storage))
        let final: Result<Void, IOSVaultFailure> = cleanupOK ? result : .failure(.storage)
        resultWaiters.forEach { $0(final) }
        waiters.forEach { $0() }
      }
    }
  }
}
