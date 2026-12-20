import Foundation

// A selected grant stays owned through authorization, the worker and exact release.
extension IOSVaultCoordinator.RequestContext {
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

  func read(
    ticket: IOSVaultLifetime.Ticket, intent: IOSVaultReadIntent, custody: IOSVaultCoordinator.Custody,
    admissionTicket: IOSRustAdmission.Ticket,
    diagnostics: IOSPhraseDiagnosticTrace? = nil,
    protectedStore: IOSVaultStore? = nil,
    phraseReadAuthorized: (() -> Void)? = nil,
    completion: @escaping IOSVaultCoordinator.NativeCompletion
  ) {
    let operation = IOSVaultCoordinator.Operation(
      ticket: ticket, intent: .read(intent), custody: custody,
      diagnostics: diagnostics, completion: completion)
    start(operation)
    let capturedStore = protectedStore ?? self.store
    let revealTicket = custody.owner.privateWork?.ticket
    let relay = owner.protectedRelay
    let dispatchRead: (Data, Data) -> Void = { authorizationIntent, authorizationGrant in
      if !authorizationGrant.isEmpty {
        operation.selectedGrantCleanupPending = true
      }
      self.worker.async {
        let result = capturedStore.useProtected(
          intent: intent,
          admission: self.admission, admissionTicket: admissionTicket,
          isCurrent: { self.lifetime.isCurrent(ticket) && custody.isCurrent },
          now: self.now,
          diagnostics: diagnostics, authorizationIntent: authorizationIntent,
          authorizationGrant: authorizationGrant,
          authorizeQuantumDisplay: {
            guard let slot = revealTicket else { return true }
            let auth = relay.revealStep(ticket: slot, step: VAULT_REVEAL_STEP_AUTHORIZED)
            return auth.status == 0 && auth.ticket == slot && auth.reply == VAULT_PROTECTED_OUTCOME_NONE
          })
        let grantReleased =
          authorizationGrant.isEmpty
          || self.releaseSelectedGrant(
            authorizationGrant, allowConsumed: true)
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
      let selectedReauthorization = self.selectedReauthorization(lifecycleAccess)
    else {
      // read() is entered while the admission transition still owns its mutex.
      // Retiring synchronously would re-enter admission and deadlock.
      DispatchQueue.main.async { [self, weak operation] in
        guard let operation, self.operation === operation else { return }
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
        guard self.operation === operation else {
          self.drainDetachedSelectedGrant(result)
          return
        }
        guard self.lifetime.isCurrent(ticket), custody.isCurrent else {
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
            operation.cancelPhraseRead = { [weak owner = self.owner, access = lifecycleAccess, weak operation] in
              guard let owner, let operation else { return }
              owner.contextForLifecycle(access).finishTerminalSelectedReauthorization(operation, result: .success(grant))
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
      try self.store.multiWallet.release(grant)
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
    self.worker.async {
      let released = self.releaseSelectedGrant(grant, allowConsumed: false)
      DispatchQueue.main.async {
        if !released { self.latchCleanupFault() }
      }
    }
  }

  /// Expiry, lifecycle cancellation, or stale custody after C2 still owns an
  /// admitted native lease. Drain the unconsumed grant first, then retire the
  /// exact operation and reply only after its native cleanup completes.
  private func finishTerminalSelectedReauthorization(
    _ operation: IOSVaultCoordinator.Operation,
    result: Result<Data, IOSVaultFailure>
  ) {
    switch result {
    case .failure(let failure):
      if failure == .storage { self.latchCleanupFault(operation.custody) }
      retire(
        operation,
        failure: failure.isBiometricPolicyChange
          ? failure : (self.lifetime.currentFailure(operation.ticket) ?? .cancelled))
    case .success(let grant):
      guard grant.count == 32, grant.contains(where: { $0 != 0 }) else {
        self.latchCleanupFault(operation.custody)
        retire(operation, failure: .storage)
        return
      }
      operation.selectedGrantCleanupPending = true
      operation.timer?.cancel()
      self.worker.async {
        let released = self.releaseSelectedGrant(grant, allowConsumed: false)
        DispatchQueue.main.async {
          operation.selectedGrantCleanupPending = false
          guard self.operation === operation else {
            if !released { self.latchCleanupFault() }
            return
          }
          if !released { self.latchCleanupFault(operation.custody) }
          let deferred = operation.deferredRetirement
          operation.deferredRetirement = nil
          self.retire(
            operation,
            failure: released
              ? (deferred?.failure ?? self.lifetime.currentFailure(operation.ticket)
                ?? .cancelled)
              : .storage,
            invalidateViewing: deferred?.invalidateViewing ?? false)
        }
      }
    }
  }

  private func finishSelectedRead(
    _ operation: IOSVaultCoordinator.Operation,
    result: Result<IOSVaultReadResult, IOSVaultFailure>,
    grantReleased: Bool
  ) {
    operation.selectedGrantCleanupPending = false
    guard self.operation === operation else {
      (try? result.get())?.closePresentation(IOSVaultCoordinator.lifecycleStoreAccess(lifecycleAccess))
      if !grantReleased { self.latchCleanupFault() }
      return
    }
    if !grantReleased { self.latchCleanupFault(operation.custody) }
    if let deferred = operation.deferredRetirement {
      operation.deferredRetirement = nil
      (try? result.get())?.closePresentation(IOSVaultCoordinator.lifecycleStoreAccess(lifecycleAccess))
      retire(
        operation,
        failure: grantReleased ? deferred.failure : .storage,
        invalidateViewing: deferred.invalidateViewing)
      return
    }
    let delivered = grantReleased ? result : .failure(IOSVaultFailure.storage)
    if !grantReleased { (try? result.get())?.closePresentation(IOSVaultCoordinator.lifecycleStoreAccess(lifecycleAccess)) }
    operation.ready = delivered
    deliver(operation, delivered)
  }

  /// A failed selected-PIN handoff restores the admitted native review before
  /// the terminal callback. The owner remains exact and cannot be reused as a
  /// signing lease after rollback.
  private func completeSelectedReauthorization(
    _ operation: IOSVaultCoordinator.Operation, intent: IOSVaultReadIntent,
    result: Result<IOSVaultReadResult, IOSVaultFailure>
  ) {
    guard self.operation === operation else { return }
    operation.ready = result
    deliver(operation, result)
  }
}
