import Darwin
import Foundation
import LocalAuthentication
import Security

extension IOSVaultCoordinator {
  struct LifecycleAccess { fileprivate init() {} }

  // One per coordinator. Only this file mutates the in-flight operation and its cleanup state.
  final class OperationLifecycle {
    /// Hidden closes whose OS cleanup continuation has not run yet.
    fileprivate(set) var closeReplies = 0
    fileprivate(set) var operation: Operation?
    fileprivate var phraseDisplay: PhraseDisplay?
    fileprivate var cleanupWaiters: [(Result<Void, IOSVaultFailure>) -> Void] = []
    fileprivate(set) var retiringPhraseId: String?
    func detach(_ current: Operation, _: LifecycleAccess) {
      precondition(operation === current)
      operation = nil
    }
    func install(_ display: PhraseDisplay, _: LifecycleAccess) { phraseDisplay = display }
    func retiring(_ id: String?, _: LifecycleAccess) { retiringPhraseId = id }
  }

  private var delivery: OperationDelivery { OperationDelivery(resources: resources, access: LifecycleAccess()) }
  private var resources: RequestContext { contextForLifecycle(LifecycleAccess()) }
  private var operationState: OperationLifecycle { resources.lifecycle }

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

  // AUTHORIZED can succeed while Face ID still covers the scene. Rust assigns
  // the render worker only on ACTIVE, before the coordinator is resumed.
  func resumeAccountExport(_ operation: Operation) {
    precondition(Thread.isMainThread)
    guard operationState.operation === operation, let pending = operation.pendingAccountExport else { return }
    if let failure = resources.lifetime.currentFailure(operation.ticket) {
      delivery.retire(operation, failure: failure)
      return
    }
    guard operation.custody.isCurrent, operation.custody.owner.privateWork?.ticket == pending.slot else {
      delivery.retire(operation, failure: .cancelled)
      return
    }
    let snapshot = vault_protected_reveal_snapshot(pending.slot)
    guard snapshot.ticket == pending.slot, snapshot.phase == VAULT_REVEAL_PHASE_RENDERING,
          snapshot.outcome == VAULT_PROTECTED_OUTCOME_NONE else {
      let failure: IOSVaultFailure = snapshot.outcome == VAULT_PROTECTED_OUTCOME_EXPIRED
        ? .expired : IOSRustProtectedRelay.revealFailure(status: 0, outcome: snapshot.outcome)
      delivery.retire(operation, failure: failure)
      return
    }
    guard snapshot.flags & VAULT_REVEAL_FLAG_RELEASE_PENDING != 0,
          resources.lifetime.commitIfActive(operation.ticket, { true }) == true else { return }
    operation.pendingAccountExport = nil
    pending.dispatch()
  }

  #if DEBUG
  var testAccountExportParked: Bool { operationState.operation?.pendingAccountExport != nil }
  #endif

  func didBecomeActive() {
    precondition(Thread.isMainThread)
    resources.lifetime.didBecomeActive()
    resumeNetworkActivation(active: true)
    if let operation = operationState.operation { resumeAccountExport(operation) }
    if let operation = operationState.operation, let result = operation.ready {
      delivery.deliver(operation, result)
    }
  }

  /// Leaves an admitted operation alone, but starts no new one.
  func suspend() { resources.lifetime.suspend() }

  func stop() {
    precondition(Thread.isMainThread)
    resources.lifetime.stop()
    resumeNetworkActivation(active: false)
    if let display = operationState.phraseDisplay {
      retirePhraseDisplay(display, failure: .phraseInterrupted)
    }
    guard let operation = operationState.operation else { return }
    if case .read(.phrase) = operation.intent { delivery.retire(operation, failure: .phraseInterrupted) }
    else { delivery.retire(operation, failure: .cancelled) }
  }

  func cancel(completion: ((Result<Void, IOSVaultFailure>) -> Void)? = nil) {
    precondition(Thread.isMainThread)
    if let completion { operationState.cleanupWaiters.append(completion) }
    if let operation = operationState.operation {
      delivery.retire(operation, failure: .cancelled)
    } else {
      notifyCleanupWaiters()
    }
  }

  /// Rust found nothing that owns the session. The root still proves it.
  func resetIdleSession() {
    precondition(Thread.isMainThread)
    guard let custody = try? resources.captureCustody() else { return }
    let released = resources.admission.transition {
      custody.isCurrent && resources.sessions.reset()
    }
    if !released { resources.latchCleanupFault() }
    custody.close(released: released)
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
      delivery.retire(operation, failure: .cancelled)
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
    delivery.retire(operation, failure: nil)
  }

  /// Rust closed the approval. Only its credential work ends here.
  func endSigningApproval(_ failure: IOSVaultFailure) {
    precondition(Thread.isMainThread)
    guard let operation = operationState.operation,
      case .read(.signingRoundFinish) = operation.intent
    else { return }
    delivery.retire(operation, failure: failure)
  }

  func protectedFailed(_ ticket: UInt64, _ failure: IOSVaultFailure) {
    guard let operation = operationState.operation,
          operation.custody.owner.privateWork?.ticket == ticket else { return }
    delivery.retire(operation, failure: failure)
  }

  fileprivate func start(_ operation: Operation) {
    self.operationState.operation = operation
    // Rust schedules S6d expiry. Retain the watchdog for standalone OS work.
    guard operation.custody.owner.privateWork?.ticket != protectedRelay.activeTicket,
          let deadline = operation.ticket.deadline else { return }
    let timer = DispatchWorkItem { [weak self, weak operation] in
      guard let self, let operation, self.operationState.operation === operation else { return }
      self.delivery.retire(operation, failure: .expired)
    }
    operation.timer = timer
    DispatchQueue.main.asyncAfter(
      deadline: .now() + max(0, deadline - resources.now()),
      execute: timer)
  }

  fileprivate func notifyCleanupWaiters() {
    if isBusy || operationState.cleanupWaiters.isEmpty { return }
    let callbacks = operationState.cleanupWaiters
    operationState.cleanupWaiters.removeAll()
    let result: Result<Void, IOSVaultFailure> = hasCleanupFault ? .failure(.storage) : .success(())
    callbacks.forEach { $0(result) }
  }

  func lifecycleDrainApplied() {
    precondition(Thread.isMainThread)
    notifyCleanupWaiters()
  }
}

extension IOSVaultCoordinator.RequestContext {
  #if DEBUG
    func displayCompletion(
      _ completion: @escaping IOSVaultCoordinator.Completion
    ) -> IOSVaultCoordinator.NativeCompletion {
      owner.delivery.displayCompletion(completion)
    }
    func notifyCleanupWaiters() { owner.notifyCleanupWaiters() }
  #endif

  var lifecycleAccess: IOSVaultCoordinator.LifecycleAccess { .init() }

  func finishDrain(_: IOSVaultCoordinator.LifecycleAccess) { owner.notifyCleanupWaiters() }

  func start(_ operation: IOSVaultCoordinator.Operation) { owner.start(operation) }

  func deliver(
    _ operation: IOSVaultCoordinator.Operation,
    _ result: Result<IOSVaultReadResult, IOSVaultFailure>
  ) {
    owner.delivery.deliver(operation, result)
  }

  func retire(
    _ operation: IOSVaultCoordinator.Operation,
    failure: IOSVaultFailure?, invalidateViewing: Bool = false
  ) {
    owner.delivery.retire(operation, failure: failure, invalidateViewing: invalidateViewing)
  }

  func protectedCustodyFault(
    _ intent: IOSVaultCoordinator.Intent,
    _ failure: IOSVaultFailure
  ) -> Bool {
    owner.delivery.protectedCustodyFault(intent, failure)
  }


}
