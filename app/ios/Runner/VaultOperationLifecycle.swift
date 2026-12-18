import Darwin
import Foundation
import LocalAuthentication
import Security

extension IOSVaultCoordinator {
  struct LifecycleAccess { fileprivate init() {} }

  // One per coordinator. Only this file mutates the in-flight operation and its cleanup state.
  final class OperationLifecycle {
    // Native queue resources only: Rust may finish close before its queued main
    // callback delivers the OS cleanup continuation. No session authority lives here.
    private let closeCallbackLock = NSLock()
    private var closeCallbackWork = 0
    fileprivate(set) var operation: Operation?
    fileprivate var phraseDisplay: PhraseDisplay?
    fileprivate var cleanupWaiters: [(Result<Void, IOSVaultFailure>) -> Void] = []
    fileprivate var inactiveResetAttempted = false
    // Coalesces duplicate OS background callbacks only. Rust's opaque close id
    // owns admission, deadline, currentness and the actual close receipt.
    fileprivate var backgroundCloseAttempted = false
    fileprivate var retiringPhraseId: String?
    fileprivate var retiringPassphraseId: String?

    var hasCloseCallbackWork: Bool {
      closeCallbackLock.lock()
      defer { closeCallbackLock.unlock() }
      return closeCallbackWork != 0
    }
    fileprivate func retainCloseCallback() {
      closeCallbackLock.lock()
      defer { closeCallbackLock.unlock() }
      closeCallbackWork += 1
    }
    fileprivate func releaseCloseCallback() {
      closeCallbackLock.lock()
      defer { closeCallbackLock.unlock() }
      precondition(closeCallbackWork > 0)
      closeCallbackWork -= 1
    }
  }

  private static var operationStoreAccess: StoreAccess { lifecycleStoreAccess(LifecycleAccess()) }
  private var resources: RequestContext { contextForLifecycle(LifecycleAccess()) }
  private var operationState: OperationLifecycle { resources.lifecycle }

  private func selectedReauthorizationRequest(
    for intent: IOSVaultReadIntent,
    deadline: TimeInterval?
  ) -> IOSSelectedReauthorizationRequest? {
    func request(
      _ purpose: IOSSelectedReauthorizationPurpose, _ token: VaultNativeToken
    ) -> IOSSelectedReauthorizationRequest? {
      guard withUnsafeBytes(of: token, { $0.contains { $0 != 0 } }) else { return nil }
      return IOSSelectedReauthorizationRequest(
        purpose: purpose, intent: purpose.intent(token: token), deadline: deadline)
    }
    let purpose: IOSSelectedReauthorizationPurpose
    let selected: IOSSelectedReauthorizationRequest?
    switch intent {
    case .signingRoundFinish(let owner):
      purpose = .signingRoundFinish
      selected = owner.withToken { request(purpose, $0) } ?? nil
    case .phrase(let owner):
      purpose = .phrase
      selected = owner.withHandle { request(purpose, $0) } ?? nil
    case .pqAccountQr(let owner):
      purpose = .pqAccountQr
      selected = owner.withValue { request(purpose, $0) } ?? nil
    default: return nil
    }
    return selected
      ?? IOSSelectedReauthorizationRequest(
        purpose: purpose, intent: Data(), deadline: deadline)
  }

  /// Returns whether this exact phrase read or display is still owned.
  func phrasePresentationIsCurrent(id: String) -> Bool {
    precondition(Thread.isMainThread)
    if let display = operationState.phraseDisplay, display.owner.id == id,
      display.custody.isCurrent, resources.lifetime.isCurrent(display.ticket)
    {
      return true
    }
    guard let operation = operationState.operation,
      case .read(.phrase(let owner)) = operation.intent,
      owner.id == id, operation.custody.isCurrent,
      resources.lifetime.isCurrent(operation.ticket)
    else { return false }
    return true
  }

  func didBecomeActive() {
    precondition(Thread.isMainThread)
    operationState.inactiveResetAttempted = false
    operationState.backgroundCloseAttempted = false
    resources.lifetime.didBecomeActive()
    if let operation = operationState.operation, let result = operation.ready {
      deliver(operation, result, passphraseAttempt: operation.passphraseAttempt)
    }
  }

  func willResignActive(allowIdleReset: Bool = true, preserveAdmittedOperation: Bool) {
    precondition(Thread.isMainThread)
    resources.lifetime.willResignActive(
      preserveAdmittedOperation: preserveAdmittedOperation)
    guard !preserveAdmittedOperation else { return }
    if let display = operationState.phraseDisplay {
      retirePhraseDisplay(display, failure: .phraseInterrupted)
    }
    cancelAndResetOwner(
      allowIdleReset: allowIdleReset, closeSelectedContext: false)
  }

  func didEnterBackground(allowIdleReset: Bool = true) {
    precondition(Thread.isMainThread)
    resources.lifetime.didEnterBackground()
    if let display = operationState.phraseDisplay {
      retirePhraseDisplay(display, failure: .phraseInterrupted)
    }
    cancelAndResetOwner(allowIdleReset: allowIdleReset, closeSelectedContext: true)
  }

  private func cancelAndResetOwner(allowIdleReset: Bool, closeSelectedContext: Bool) {
    let resetOwner = !operationState.inactiveResetAttempted
    let closeContext = closeSelectedContext && !operationState.backgroundCloseAttempted
    guard resetOwner || closeContext else { return }
    operationState.inactiveResetAttempted = true
    if closeContext { operationState.backgroundCloseAttempted = true }
    let finishInterruption = { [weak self] in
      guard let self else { return }
      // A permission prompt can make the scene inactive without backgrounding
      // it. Retire the request, but keep the selected viewing-only identity.
      guard closeContext else {
        if resetOwner, allowIdleReset, !self.isBusy { _ = self.resetNativeOwner() }
        return
      }
      self.closePassphraseContext { result in
        if case .success(false) = result, resetOwner, allowIdleReset, !self.isBusy {
          _ = self.resetNativeOwner()
        }
      }
    }
    if let operation = operationState.operation {
      // A public status read is informational and may itself be unavailable.
      // The native close-begin result is the authority for hidden ownership.
      operationState.cleanupWaiters.append { _ in finishInterruption() }
      let failure: IOSVaultFailure
      if case .read(.phrase) = operation.intent {
        failure = .phraseInterrupted
      } else {
        failure = .cancelled
      }
      retire(operation, failure: failure)
    } else {
      finishInterruption()
    }
  }

  func cancel(completion: ((Result<Void, IOSVaultFailure>) -> Void)? = nil) {
    precondition(Thread.isMainThread)
    if let completion { operationState.cleanupWaiters.append(completion) }
    if let operation = operationState.operation {
      retire(operation, failure: .cancelled)
    } else {
      notifyCleanupWaiters()
    }
  }

  @discardableResult
  private func resetNativeOwner() -> Bool {
    precondition(Thread.isMainThread)
    precondition(!isBusy)
    let custody: Custody
    do { custody = try resources.captureCustody() } catch { return false }
    let released = resources.admission.transition {
      custody.isCurrent && resources.sessions.reset()
    }
    if !released { resources.latchCleanupFault() }
    custody.close(released: released)
    return released && !hasCleanupFault
  }

  fileprivate func finishPassphraseAttempt(
    _ operation: Operation, attempt: PassphraseAttempt,
    result: Result<Void, IOSVaultFailure>
  ) {
    guard self.operationState.operation === operation,
      operation.passphraseAttempt === attempt
    else { return }
    attempt.cancel()
    operation.passphraseAttempt = nil
    let callback = attempt.completion
    attempt.completion = nil
    callback?(result)
  }

  func cancelPassphrase(id: String, completion: @escaping (Result<Bool, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard let operation = operationState.operation,
      case .read(.passphrase(let owner)) = operation.intent, owner.id == id
    else {
      if operationState.retiringPassphraseId == id {
        operationState.cleanupWaiters.append { completion($0.map { true }) }
      } else {
        completion(hasCleanupFault ? .failure(.storage) : .success(false))
      }
      return
    }
    operationState.cleanupWaiters.append { completion($0.map { true }) }
    retire(operation, failure: .cancelled)
  }

  func walletContext() -> IOSWalletContext? {
    precondition(Thread.isMainThread)
    guard !hasCleanupFault else { return nil }
    let ticket = resources.admission.ticket()
    guard
      var state = resources.admission.dispatch(
        ticket,
        {
          resources.sessions.passphraseContextStatus()
        })
    else { return nil }
    defer {
      withUnsafeMutableBytes(of: &state) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    }
    guard state.status == 0, state.generation != 0 else { return nil }
    switch state.kind {
    case 1:
      return IOSWalletContext(kind: .base, generation: state.generation)
    case 2:
      return IOSWalletContext(kind: .passphrase, generation: state.generation)
    default: return nil
    }
  }

  func passphraseContextKind() -> IOSPassphraseContextKind { walletContext()?.kind ?? .unavailable }

  /// An extra-word open still in progress owns its own custody root.
  var passphraseOpenInProgress: Bool {
    guard let operation = operationState.operation, case .read(.passphrase) = operation.intent else { return false }
    return true
  }

  func closePassphraseContext(completion: ((Result<Bool, IOSVaultFailure>) -> Void)?) {
    precondition(Thread.isMainThread)
    guard !hasCleanupFault else {
      completion?(.failure(.storage))
      return
    }
    if let operation = operationState.operation, case .read(.passphrase) = operation.intent {
      operationState.cleanupWaiters.append { completion?($0.map { true }) }
      retire(operation, failure: .cancelled)
      return
    }
    guard operationState.operation == nil else {
      completion?(.failure(.busy))
      return
    }
    let transitions = sessionTransitions
    let begun = resources.admission.transition { transitions.call(VAULT_SESSION_CLOSE_REQUEST) }
    guard begun.status == 0, begun.ticket != 0 else {
      _ = transitions.call(VAULT_SESSION_CLEANUP_FAILED, ticket: begun.ticket)
      resources.latchCleanupFault()
      completion?(.failure(.storage))
      return
    }
    operationState.retainCloseCallback()
    resources.worker.async {
      var result = transitions.call(VAULT_SESSION_CLOSE_STEP, ticket: begun.ticket)
      while result.status == VaultStatusCode.pending {
        Thread.sleep(forTimeInterval: 0.01)
        result = transitions.call(VAULT_SESSION_CLOSE_STEP, ticket: begun.ticket)
      }
      let terminal = result
      DispatchQueue.main.async {
        self.operationState.releaseCloseCallback()
        // Re-read the exact terminal receipt after the queue hop. A successor
        // selection must never receive this retired caller's completion.
        let current =
          terminal.status == 0
          ? transitions.call(VAULT_SESSION_CLOSE_STEP, ticket: begun.ticket) : terminal
        switch current.status {
        case 0: completion?(.success(current.changed != 0))
        case VaultStatusCode.viewingStale: completion?(.failure(.cancelled))
        default:
          _ = transitions.call(VAULT_SESSION_CLEANUP_FAILED, ticket: begun.ticket)
          self.resources.latchCleanupFault()
          completion?(.failure(.storage))
        }
        self.notifyCleanupWaiters()
      }
    }
  }

  /// Releases only the already authenticated, exact one-use phrase read.
  /// The original lifetime, custody and grant are rechecked by the worker.
  func consumePhrase(id: String) -> Bool {
    precondition(Thread.isMainThread)
    guard let operation = operationState.operation,
      case .read(.phrase(let owner)) = operation.intent,
      owner.id == id, operation.custody.isCurrent,
      resources.lifetime.isCurrent(operation.ticket),
      let read = operation.phraseRead
    else { return false }
    operation.phraseRead = nil
    operation.cancelPhraseRead = nil
    read()
    return true
  }

  func closePhrase(id: String, completion: @escaping (Result<Bool, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    if let display = operationState.phraseDisplay, display.owner.id == id {
      operationState.cleanupWaiters.append { completion($0.map { true }) }
      retirePhraseDisplay(display, failure: nil)
    } else if let operation = operationState.operation,
      case .read(.phrase(let owner)) = operation.intent, owner.id == id
    {
      operationState.cleanupWaiters.append { completion($0.map { true }) }
      retire(operation, failure: .cancelled)
    } else if operationState.retiringPhraseId == id {
      operationState.cleanupWaiters.append { completion($0.map { true }) }
    } else {
      completion(hasCleanupFault ? .failure(.storage) : .success(false))
    }
  }

  private func retirePhraseDisplay(_ display: PhraseDisplay, failure: IOSVaultFailure?) {
    guard operationState.phraseDisplay === display else { return }
    resources.lifetime.beginCleanup(display.ticket)
    operationState.phraseDisplay = nil
    operationState.retiringPhraseId = display.owner.id
    if let failure { display.owner.conceal(failure) }
    display.words.close()
    resources.worker.async {
      let released =
        display.owner.withHandle {
          VaultNativeStatusTable.releasedStatuses.contains(self.resources.sessions.cancelHandle($0))
        } ?? false
      display.owner.close()
      DispatchQueue.main.async {
        self.resources.lifetime.finishCleanup(released: released)
        display.custody.close(released: released && !self.hasCleanupFault)
        if self.operationState.retiringPhraseId == display.owner.id {
          self.operationState.retiringPhraseId = nil
        }
        self.notifyCleanupWaiters()
      }
    }
  }

  func discardResponse(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard let operation = operationState.operation,
      operation.delivered, operation.response != nil
    else {
      completion(.failure(.cancelled))
      return
    }
    operationState.cleanupWaiters.append(completion)
    retire(operation, failure: nil)
  }

  fileprivate func read(
    ticket: IOSVaultLifetime.Ticket, intent: IOSVaultReadIntent, custody: Custody,
    admissionTicket: IOSRustAdmission.Ticket,
    diagnostics: IOSPhraseDiagnosticTrace? = nil,
    protectedStore: IOSVaultStore? = nil,
    phraseReadAuthorized: (() -> Void)? = nil,
    completion: @escaping NativeCompletion
  ) {
    let operation = Operation(
      ticket: ticket, intent: .read(intent), custody: custody,
      diagnostics: diagnostics, completion: completion)
    start(operation)
    let capturedStore = protectedStore ?? resources.store
    let dispatchRead: (Data, Data) -> Void = { authorizationIntent, authorizationGrant in
      if !authorizationGrant.isEmpty {
        operation.selectedGrantCleanupPending = true
      }
      self.resources.worker.async {
        let result = capturedStore.useProtected(
          intent: intent,
          admission: self.resources.admission, admissionTicket: admissionTicket,
          isCurrent: { self.resources.lifetime.isCurrent(ticket) && custody.isCurrent },
          now: self.resources.now,
          diagnostics: diagnostics, authorizationIntent: authorizationIntent,
          authorizationGrant: authorizationGrant)
        let grantReleased =
          authorizationGrant.isEmpty
          || self.releaseSelectedGrant(
            authorizationGrant, allowConsumed: true)
        #if DEBUG
          if case .addressVerify = intent { self.resources.beforeAddressDelivery?() }
        #endif
        DispatchQueue.main.async {
          self.finishSelectedRead(
            operation, result: result, grantReleased: grantReleased)
        }
      }
    }
    guard let request = selectedReauthorizationRequest(for: intent, deadline: ticket.deadline)
    else {
      dispatchRead(Data(), Data())
      return
    }
    guard request.intent.count == 33,
      let selectedReauthorization = resources.selectedReauthorization(LifecycleAccess())
    else {
      // read() is entered while the admission transition still owns its mutex.
      // Retiring synchronously would re-enter admission and deadlock.
      DispatchQueue.main.async { [self, weak operation] in
        guard let operation, self.operationState.operation === operation else { return }
        completeSelectedReauthorization(
          operation, intent: intent, result: .failure(.unavailable))
      }
      return
    }
    selectedReauthorization(request) { [self, weak operation] result in
      // A handler may complete synchronously. Leave the admission transition
      // before delivery can retire the operation and enter admission again.
      DispatchQueue.main.async {
        guard let operation else {
          self.drainDetachedSelectedGrant(result)
          return
        }
        guard self.operationState.operation === operation else {
          self.drainDetachedSelectedGrant(result)
          return
        }
        guard self.resources.lifetime.isCurrent(ticket), custody.isCurrent else {
          self.finishTerminalSelectedReauthorization(
            operation, result: result)
          return
        }
        switch result {
        case .success(let grant):
          guard grant.count == 32, grant.contains(where: { $0 != 0 }) else {
            self.completeSelectedReauthorization(
              operation, intent: intent, result: .failure(.storage))
            return
          }
          if case .phrase = intent {
            guard let phraseReadAuthorized else {
              self.finishTerminalSelectedReauthorization(operation, result: .success(grant))
              return
            }
            // Keep the unconsumed grant under this operation's cancellation
            // and original deadline, without blocking the serial worker.
            operation.phraseRead = { dispatchRead(request.intent, grant) }
            operation.cancelPhraseRead = { [weak self, weak operation] in
              guard let self, let operation else { return }
              self.finishTerminalSelectedReauthorization(operation, result: .success(grant))
            }
            phraseReadAuthorized()
          } else {
            dispatchRead(request.intent, grant)
          }
        case .failure(let failure):
          // Selected reauthorization authenticates the same fixed Root64 and
          // wallet document as useProtected. Preserve its custody taxonomy so
          // corrupt or missing storage invalidates the process viewing state.
          let deliveredFailure = failure == .cancelled ? failure : failure.custodyReadFailure
          self.completeSelectedReauthorization(
            operation, intent: intent, result: .failure(deliveredFailure))
        }
      }
    }
  }

  /// C5 consumes a successful selected grant. A stale release after C5 is
  /// therefore exact proof that no pending grant remains; before C5, stale is
  /// an unverified cleanup and must fail closed.
  private func releaseSelectedGrant(_ grant: Data, allowConsumed: Bool) -> Bool {
    guard grant.count == 32, grant.contains(where: { $0 != 0 }) else { return false }
    do {
      try resources.store.multiWallet.releasePending(grant)
      return true
    } catch IOSVaultFailure.cancelled {
      return allowConsumed
    } catch {
      return false
    }
  }

  /// A callback for an operation already retired can only drain its exact
  /// grant. It never completes or retires a replacement operation.
  private func drainDetachedSelectedGrant(
    _ result: Result<Data, IOSVaultFailure>
  ) {
    guard case .success(let grant) = result else { return }
    resources.worker.async {
      let released = self.releaseSelectedGrant(grant, allowConsumed: false)
      DispatchQueue.main.async {
        if !released { self.resources.latchCleanupFault() }
      }
    }
  }

  /// Expiry, lifecycle cancellation, or stale custody after C2 still owns an
  /// admitted native lease. Drain the unconsumed grant first, then retire the
  /// exact operation and reply only after its native cleanup completes.
  private func finishTerminalSelectedReauthorization(
    _ operation: Operation,
    result: Result<Data, IOSVaultFailure>
  ) {
    switch result {
    case .failure(let failure):
      if failure == .storage { resources.latchCleanupFault(operation.custody) }
      retire(
        operation,
        failure: failure.isBiometricPolicyChange
          ? failure : (resources.lifetime.currentFailure(operation.ticket) ?? .cancelled))
    case .success(let grant):
      guard grant.count == 32, grant.contains(where: { $0 != 0 }) else {
        resources.latchCleanupFault(operation.custody)
        retire(operation, failure: .storage)
        return
      }
      operation.selectedGrantCleanupPending = true
      operation.timer?.cancel()
      resources.worker.async {
        let released = self.releaseSelectedGrant(grant, allowConsumed: false)
        DispatchQueue.main.async {
          operation.selectedGrantCleanupPending = false
          guard self.operationState.operation === operation else {
            if !released { self.resources.latchCleanupFault() }
            return
          }
          if !released { self.resources.latchCleanupFault(operation.custody) }
          let deferred = operation.deferredRetirement
          operation.deferredRetirement = nil
          self.retire(
            operation,
            failure: released
              ? (deferred?.failure ?? self.resources.lifetime.currentFailure(operation.ticket)
                ?? .cancelled)
              : .storage,
            invalidateViewing: deferred?.invalidateViewing ?? false)
        }
      }
    }
  }

  private func finishSelectedRead(
    _ operation: Operation,
    result: Result<IOSVaultReadResult, IOSVaultFailure>,
    grantReleased: Bool
  ) {
    operation.selectedGrantCleanupPending = false
    guard self.operationState.operation === operation else {
      (try? result.get())?.closePresentation(Self.operationStoreAccess)
      if !grantReleased { resources.latchCleanupFault() }
      return
    }
    if !grantReleased { resources.latchCleanupFault(operation.custody) }
    if let deferred = operation.deferredRetirement {
      operation.deferredRetirement = nil
      (try? result.get())?.closePresentation(Self.operationStoreAccess)
      retire(
        operation,
        failure: grantReleased ? deferred.failure : .storage,
        invalidateViewing: deferred.invalidateViewing)
      return
    }
    let delivered = grantReleased ? result : .failure(IOSVaultFailure.storage)
    if !grantReleased { (try? result.get())?.closePresentation(Self.operationStoreAccess) }
    operation.ready = delivered
    deliver(operation, delivered)
  }

  /// A failed selected-PIN handoff restores the admitted native review before
  /// the terminal callback. The owner remains exact and cannot be reused as a
  /// signing lease after rollback.
  private func completeSelectedReauthorization(
    _ operation: Operation, intent: IOSVaultReadIntent,
    result: Result<IOSVaultReadResult, IOSVaultFailure>
  ) {
    guard self.operationState.operation === operation else { return }
    let released = resources.admission.transition { rollbackSelectedAuthorization(intent) }
    if !released { resources.latchCleanupFault(operation.custody) }
    let delivered = released ? result : .failure(IOSVaultFailure.storage)
    operation.ready = delivered
    deliver(operation, delivered)
  }

  /// Closing the selected-wallet PIN keypad leaves the immutable review live.
  /// This runs only after the exact operation, lifetime and storage owner were
  /// revalidated on main; lifecycle retirement takes the normal abort path.
  private func rollbackSelectedAuthorization(_ intent: IOSVaultReadIntent) -> Bool {
    switch intent {
    case .signingRoundFinish(let owner):
      return owner.rollback(resources.sessions.rollbackRound)
    default:
      return true
    }
  }

  fileprivate func start(_ operation: Operation) {
    self.operationState.operation = operation
    guard let deadline = operation.ticket.deadline else { return }
    let timer = DispatchWorkItem { [weak self, weak operation] in
      guard let self, let operation, self.operationState.operation === operation else { return }
      self.retire(operation, failure: .expired)
    }
    operation.timer = timer
    DispatchQueue.main.asyncAfter(
      deadline: .now() + max(0, deadline - resources.now()),
      execute: timer)
  }

  fileprivate func deliver(
    _ operation: Operation, _ result: Result<IOSVaultReadResult, IOSVaultFailure>,
    passphraseAttempt: PassphraseAttempt? = nil
  ) {
    precondition(Thread.isMainThread)
    guard self.operationState.operation === operation, !operation.delivered else { return }
    if case .read(.passphrase) = operation.intent {
      guard let current = operation.passphraseAttempt, current === passphraseAttempt else { return }
      guard current.isCurrent(now: resources.now) else {
        retire(operation, failure: .expired)
        return
      }
    }
    guard operation.custody.isCurrent else {
      retire(operation, failure: .cancelled)
      return
    }
    if let failure = resources.lifetime.currentFailure(operation.ticket) {
      retire(operation, failure: failure)
      return
    }
    // Secret results publish only while the exact operation remains active.
    guard resources.lifetime.commitIfActive(operation.ticket, { true }) == true else { return }
    switch result {
    case .failure(let failure):
      operation.diagnostics?.fail(failure.diagnosticReason)
      if case .read(.passphrase(let owner)) = operation.intent,
        owner.canRetryAuthentication,
        [.cancelled, .denied, .unavailable].contains(failure)
      {
        operation.ready = nil
        if let attempt = operation.passphraseAttempt {
          finishPassphraseAttempt(operation, attempt: attempt, result: .failure(failure))
        }
        return
      }
      let invalidateViewing = protectedCustodyFault(operation.intent, failure)
      if invalidateViewing { resources.setViewingBootstrap(.invalidated, LifecycleAccess()) }
      if case .read(.viewingInstall) = operation.intent {
        resources.setViewingBootstrap(
          [.cancelled, .denied, .expired].contains(failure)
            ? .retryRequired(failure) : .invalidated, LifecycleAccess())
      }
      if failure == .storage { resources.latchCleanupFault() }
      retire(operation, failure: failure, invalidateViewing: invalidateViewing)
    case .success(.viewingPrepared(let owner, let observation)):
      // Rust has consumed and erased its seed copy. End the protected read and
      // release the platform custody owner before publishing the process view.
      self.operationState.operation = nil
      operation.ready = nil
      operation.timer?.cancel()
      resources.lifetime.beginCleanup(operation.ticket)
      operation.custody.close(released: !hasCleanupFault)
      operation.diagnostics?.mark("viewing-install")
      let committed = resources.admission.transition {
        owner.commit { resources.sessions.viewingInstallCommit($0) }
      }
      resources.lifetime.finishCleanup(released: committed)
      resources.setViewingBootstrap(committed ? .ready : .invalidated, LifecycleAccess())
      if !committed {
        operation.diagnostics?.fail(IOSVaultFailure.storage.diagnosticReason)
        resources.latchCleanupFault()
      }
      let callback = operation.completion
      operation.completion = nil
      callback?(committed ? .success(.inventory(observation)) : .failure(.storage))
      notifyCleanupWaiters()
    case .success(.creationViewingPrepared(let owner)):
      self.operationState.operation = nil
      operation.ready = nil
      operation.timer?.cancel()
      resources.lifetime.beginCleanup(operation.ticket)
      operation.custody.close(released: !hasCleanupFault)
      let committed = resources.admission.transition {
        owner.commit { resources.sessions.viewingInstallCommit($0) }
      }
      resources.lifetime.finishCleanup(released: committed)
      resources.setViewingBootstrap(committed ? .ready : .invalidated, LifecycleAccess())
      if !committed { resources.latchCleanupFault() }
      let callback = operation.completion
      operation.completion = nil
      callback?(committed ? .success(.created) : .failure(.storage))
      notifyCleanupWaiters()
    case .success(.passphrasePrepared(let owner)):
      // The protected query's autorelease scope and borrowed CFData have ended.
      // Release platform custody before publishing the selected process view.
      self.operationState.operation = nil
      operation.ready = nil
      operation.timer?.cancel()
      operation.passphraseAttempt?.cancel()
      operation.passphraseAttempt?.completion = nil
      operation.passphraseAttempt = nil
      resources.lifetime.beginCleanup(operation.ticket)
      operation.custody.close(released: !hasCleanupFault)
      let committed = resources.admission.transition {
        owner.commit { resources.sessions.commitPassphraseContext($0) }
      }
      resources.lifetime.finishCleanup(released: committed)
      if !committed { resources.latchCleanupFault() }
      let callback = operation.completion
      operation.completion = nil
      callback?(committed ? .success(.passphraseOpened) : .failure(.storage))
      notifyCleanupWaiters()
    case .success(.phrase(let words)):
      guard case .read(.phrase(let owner)) = operation.intent,
        let displayTicket = resources.lifetime.transferToUntimed(operation.ticket)
      else {
        words.close()
        retire(operation, failure: .cancelled)
        return
      }
      self.operationState.operation = nil
      operation.ready = nil
      operation.timer?.cancel()
      let callback = operation.completion
      operation.completion = nil
      operationState.phraseDisplay = PhraseDisplay(
        ticket: displayTicket, owner: owner, words: words, custody: operation.custody)
      callback?(.success(.phrase(words)))
    case .success(let response):
      operation.ready = nil
      let callback = operation.completion
      operation.completion = nil
      let releaseImmediately: Bool
      switch response {
      case .created, .inventory, .signingRoundReview, .signingRoundResponse, .passphraseOpened:
        releaseImmediately = true
      default: releaseImmediately = false
      }
      if releaseImmediately {
        if case .read(let intent) = operation.intent {
          intent.closeHandle(Self.operationStoreAccess)
        }
        self.operationState.operation = nil
        resources.lifetime.cancel(operation.ticket)
        operation.timer?.cancel()
        operation.custody.close(released: !hasCleanupFault)
      } else {
        operation.delivered = true
        operation.response = response
      }
      callback?(.success(response))
    }
  }

  fileprivate func protectedCustodyFault(_ intent: Intent, _ failure: IOSVaultFailure) -> Bool {
    let performsFreshProtectedRead: Bool
    switch intent {
    case .read(.signingRoundFinish),
      .read(.phrase), .read(.viewingInstall), .read(.passphrase),
      .read(.pqAccountQr):
      performsFreshProtectedRead = true
    case .exportAccount(let owner):
      performsFreshProtectedRead = owner.kind == .account
    default:
      performsFreshProtectedRead = false
    }
    guard performsFreshProtectedRead else { return false }
    if case .read(.signingRoundFinish) = intent, let status = failure.nativeStatus {
      return VaultNativeStatusTable.roundInvalidatingRefusals.contains(status)
    }
    return [.custodyMissing, .custodyCorrupt, .networkMismatch].contains(failure)
  }

  fileprivate func retire(
    _ operation: Operation,
    failure: IOSVaultFailure?,
    invalidateViewing: Bool = false
  ) {
    guard self.operationState.operation === operation else { return }
    if let cancel = operation.cancelPhraseRead {
      operation.phraseRead = nil
      operation.cancelPhraseRead = nil
      operation.deferredRetirement = (failure, invalidateViewing)
      cancel()
      return
    }
    if operation.selectedGrantCleanupPending || operation.accountAuthorizationPending {
      if operation.accountAuthorizationPending { resources.lifetime.cancel(operation.ticket) }
      if let deferred = operation.deferredRetirement {
        operation.deferredRetirement = (
          failure: deferred.failure ?? failure,
          invalidateViewing: deferred.invalidateViewing || invalidateViewing
        )
      } else {
        operation.deferredRetirement = (failure, invalidateViewing)
      }
      operation.timer?.cancel()
      return
    }
    if let failure { operation.diagnostics?.fail(failure.diagnosticReason) }
    if case .read(.viewingInstall) = operation.intent {
      let outcome = failure ?? .cancelled
      resources.setViewingBootstrap(
        [.cancelled, .denied, .expired].contains(outcome)
          ? .retryRequired(outcome) : .invalidated, LifecycleAccess())
    }
    resources.lifetime.beginCleanup(operation.ticket)
    if case .read(let intent) = operation.intent { intent.closeHandle(Self.operationStoreAccess) }
    self.operationState.operation = nil
    operation.timer?.cancel()
    operation.passphraseAttempt?.cancel()
    operation.passphraseAttempt?.completion = nil
    operation.passphraseAttempt = nil
    if case .read(.phrase(let owner)) = operation.intent {
      operationState.retiringPhraseId = owner.id
      owner.conceal(failure ?? .cancelled)
    }
    if case .read(.passphrase(let owner)) = operation.intent {
      operationState.retiringPassphraseId = owner.id
    }
    operation.response?.closePresentation(Self.operationStoreAccess)
    operation.response = nil
    if case .success(let ready)? = operation.ready {
      ready.closePresentation(Self.operationStoreAccess)
    }
    operation.ready = nil
    // Restore only a still-authorizing lease. A consumed signing operation
    // cannot be retried, even if its result crossed the deadline in flight.
    var terminalFailure = failure
    if failure == .expired, case .read(.signingRoundFinish(let owner)) = operation.intent {
      if !resources.admission.transition({ owner.rollback(resources.sessions.rollbackRound) }) {
        terminalFailure = .signingFailed
      }
    }
    let released = resources.admission.transition { releaseNative(operation.intent) }
    // A fresh custody fault invalidates the process view only after the exact
    // request/install owner has been retired. Invalidating first can collide
    // with that live native owner and turn a classified custody fault into an
    // unrelated cleanup failure.
    let viewingReleased =
      !invalidateViewing
      || (released
        && resources.admission.transition {
          resources.sessions.viewingInvalidate() == 0
        })
    if invalidateViewing, released, !viewingReleased {
      resources.latchCleanupFault(operation.custody)
    }
    let callback = operation.completion
    let settledFailure = terminalFailure
    operation.completion = nil
    // Never wait for the C-ABI confirmation lock on the lifecycle/main thread.
    // The serial worker erases borrowed answers after in-flight derivation.
    resources.worker.async {
      if case .create(_, let answers, _) = operation.intent { answers.erase() }
      if case .read(.signingRoundFinish(let owner)) = operation.intent {
        owner.close()
      }
      if case .read(.addressVerify(let input)) = operation.intent { input.close() }
      if case .read(.phrase(let owner)) = operation.intent { owner.close() }
      if case .read(.viewingInstall(let owner)) = operation.intent {
        _ = owner.cancel()
      }
      let exactReleased: Bool
      if case .exportAccount(let owner) = operation.intent {
        exactReleased = owner.close()
      } else if case .read(.passphrase(let owner)) = operation.intent {
        exactReleased = owner.cancel()
      } else {
        exactReleased = true
      }
      let verifiedRelease = exactReleased && released && viewingReleased
      DispatchQueue.main.async {
        self.resources.lifetime.finishCleanup(released: verifiedRelease)
        operation.custody.close(released: verifiedRelease && !self.hasCleanupFault)
        if case .read(.phrase(let owner)) = operation.intent,
          self.operationState.retiringPhraseId == owner.id
        {
          self.operationState.retiringPhraseId = nil
        }
        if case .read(.passphrase(let owner)) = operation.intent,
          self.operationState.retiringPassphraseId == owner.id
        {
          self.operationState.retiringPassphraseId = nil
        }
        self.notifyCleanupWaiters()
        if let failure = settledFailure {
          callback?(.failure(self.hasCleanupFault ? .storage : failure))
        }
      }
    }
  }

  private func releaseNative(_ intent: Intent) -> Bool {
    switch intent {
    case .inspect: return true
    case .create(let token, _, let viewing):
      _ = resources.sessions.abortDraft(token)
      return viewing.cancel()
    case .read(.signingRoundReview):
      return true
    case .read(.signingRoundFinish(let owner)):
      owner.close()
      return true
    case .read(.phrase(let owner)):
      return owner.withHandle {
        VaultNativeStatusTable.releasedStatuses.contains(resources.sessions.cancelHandle($0))
      } ?? false
    case .read(.networkEntry), .read(.pqAccountQr): return true
    case .read(.viewingInstall(let owner)):
      return owner.cancel()
    case .read(.passphrase):
      // The exact token may need bounded Pending/Expired polling while a
      // prepare claim drains. The serial cleanup worker owns that wait.
      return true
    case .exportAccount(let owner):
      return owner.requestCancellation()
    case .read(.addressVerify(let input)):
      return input.withToken {
        VaultNativeStatusTable.releasedStatuses.contains(resources.sessions.cancelHandle($0))
      } ?? false
    }
  }

  fileprivate func displayCompletion(_ completion: @escaping Completion) -> NativeCompletion {
    { result in
      switch result {
      case .failure(let failure): completion(.failure(failure))
      case .success(.created): completion(.success(nil))
      case .success(.display(let buffer)): completion(.success(buffer))
      case .success(.address), .success(.phrase), .success(.inventory),
        .success(.signingRoundReview), .success(.signingRoundResponse),
        .success(.viewingPrepared),
        .success(.creationViewingPrepared),
        .success(.passphrasePrepared), .success(.passphraseOpened):
        self.resources.latchCleanupFault()
        completion(.failure(.storage))
      }
    }
  }

  fileprivate func notifyCleanupWaiters() {
    if isBusy || operationState.cleanupWaiters.isEmpty { return }
    let callbacks = operationState.cleanupWaiters
    operationState.cleanupWaiters.removeAll()
    let result: Result<Void, IOSVaultFailure> = hasCleanupFault ? .failure(.storage) : .success(())
    callbacks.forEach { $0(result) }
  }
}

extension IOSVaultCoordinator.RequestContext {
  #if DEBUG
    func displayCompletion(
      _ completion: @escaping IOSVaultCoordinator.Completion
    ) -> IOSVaultCoordinator.NativeCompletion {
      owner.displayCompletion(completion)
    }
    func notifyCleanupWaiters() { owner.notifyCleanupWaiters() }
  #endif

  func start(_ operation: IOSVaultCoordinator.Operation) { owner.start(operation) }

  func deliver(
    _ operation: IOSVaultCoordinator.Operation,
    _ result: Result<IOSVaultReadResult, IOSVaultFailure>,
    passphraseAttempt: IOSVaultCoordinator.PassphraseAttempt? = nil
  ) {
    owner.deliver(operation, result, passphraseAttempt: passphraseAttempt)
  }

  func retire(
    _ operation: IOSVaultCoordinator.Operation,
    failure: IOSVaultFailure?, invalidateViewing: Bool = false
  ) {
    owner.retire(operation, failure: failure, invalidateViewing: invalidateViewing)
  }

  func protectedCustodyFault(
    _ intent: IOSVaultCoordinator.Intent,
    _ failure: IOSVaultFailure
  ) -> Bool {
    owner.protectedCustodyFault(intent, failure)
  }

  func finishPassphraseAttempt(
    _ operation: IOSVaultCoordinator.Operation,
    attempt: IOSVaultCoordinator.PassphraseAttempt,
    result: Result<Void, IOSVaultFailure>
  ) {
    owner.finishPassphraseAttempt(operation, attempt: attempt, result: result)
  }

  func read(
    ticket: IOSVaultLifetime.Ticket, intent: IOSVaultReadIntent,
    custody: IOSVaultCoordinator.Custody,
    admissionTicket: IOSRustAdmission.Ticket, diagnostics: IOSPhraseDiagnosticTrace? = nil,
    protectedStore: IOSVaultStore? = nil, phraseReadAuthorized: (() -> Void)? = nil,
    completion: @escaping IOSVaultCoordinator.NativeCompletion
  ) {
    owner.read(
      ticket: ticket, intent: intent, custody: custody, admissionTicket: admissionTicket,
      diagnostics: diagnostics, protectedStore: protectedStore,
      phraseReadAuthorized: phraseReadAuthorized, completion: completion)
  }
}
