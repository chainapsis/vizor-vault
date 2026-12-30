import Foundation

extension IOSVaultCoordinator {
  /// The lifecycle alone can hand off its capability for delivery or physical drain.
  struct OperationDelivery {
    let resources: RequestContext
    let access: LifecycleAccess
    private var operationState: OperationLifecycle { resources.lifecycle }
    private var hasCleanupFault: Bool { resources.owner.hasCleanupFault }

    func deliver(
      _ operation: Operation, _ result: Result<IOSVaultReadResult, IOSVaultFailure>
    ) {
      precondition(Thread.isMainThread)
      guard self.operationState.operation === operation, !operation.delivered else { return }
      guard operation.custody.isCurrent else {
        retire(operation, failure: .cancelled)
        return
      }
      if let failure = resources.lifetime.currentFailure(operation.ticket) {
        retire(operation, failure: failure)
        return
      }
      // Face ID may still cover the scene. Only successful results need to
      // wait for activation. Failures can retire their exact owner now.
      if case .success = result,
         resources.lifetime.commitIfActive(operation.ticket, { true }) != true { return }
      switch result {
      case .failure(let failure):
        operation.diagnostics?.fail(failure.diagnosticReason)
        let invalidateViewing = protectedCustodyFault(operation.intent, failure)
        if invalidateViewing { resources.setViewingBootstrap(.invalidated, access) }
        if case .read(.viewingInstall) = operation.intent {
          resources.setViewingBootstrap(
            [.cancelled, .denied, .expired].contains(failure)
              ? .retryRequired(failure) : .invalidated, access)
        }
        if failure == .storage { resources.latchCleanupFault() }
        retire(operation, failure: failure, invalidateViewing: invalidateViewing)
      case .success(.viewingPrepared(let owner, let observation)):
        // Rust has consumed and erased its seed copy. End the protected read and
        // release the platform custody owner before publishing the process view.
        operationState.detach(operation, access)
        operation.ready = nil
        operation.timer?.cancel()
        resources.lifetime.beginCleanup(operation.ticket)
        operation.custody.close(released: !hasCleanupFault)
        operation.diagnostics?.mark("viewing-install")
        let committed = resources.admission.transition {
          owner.commit { resources.sessions.viewingInstallCommit($0) }
        }
        resources.lifetime.finishCleanup(released: committed)
        resources.setViewingBootstrap(committed ? .ready : .invalidated, access)
        if !committed {
          operation.diagnostics?.fail(IOSVaultFailure.storage.diagnosticReason)
          resources.latchCleanupFault()
        }
        let callback = operation.completion
        operation.completion = nil
        callback?(committed ? .success(.inventory(observation)) : .failure(.storage))
        resources.finishDrain(access)
      case .success(let response):
        operation.ready = nil
        let callback = operation.completion
        operation.completion = nil
        let releaseImmediately: Bool
        switch response {
        case .inventory, .signingRoundReview, .signingRoundResponse:
          releaseImmediately = true
        default: releaseImmediately = false
        }
        if releaseImmediately {
          if case .read(let intent) = operation.intent {
            intent.closeHandle(IOSVaultCoordinator.lifecycleStoreAccess(access))
          }
          operationState.detach(operation, access)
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

    func protectedCustodyFault(_ intent: Intent, _ failure: IOSVaultFailure) -> Bool {
      let performsFreshProtectedRead: Bool
      switch intent {
      case .read(.signingRoundFinish),
           .read(.viewingInstall),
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

    func retire(
      _ operation: Operation,
      failure: IOSVaultFailure?,
      invalidateViewing: Bool = false
    ) {
      guard self.operationState.operation === operation else { return }
      operation.pendingAccountExport = nil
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
            ? .retryRequired(outcome) : .invalidated, access)
      }
      resources.lifetime.beginCleanup(operation.ticket)
      if case .read(let intent) = operation.intent { intent.closeHandle(IOSVaultCoordinator.lifecycleStoreAccess(access)) }
      operationState.detach(operation, access)
      operation.timer?.cancel()
      operation.response?.closePresentation(IOSVaultCoordinator.lifecycleStoreAccess(access))
      operation.response = nil
      if case .success(let ready)? = operation.ready {
        ready.closePresentation(IOSVaultCoordinator.lifecycleStoreAccess(access))
      }
      operation.ready = nil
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
      operation.completion = nil
      // Never wait for the C-ABI confirmation lock on the lifecycle/main thread.
      resources.worker.async {
        if case .read(.signingRoundFinish(let owner)) = operation.intent {
          owner.close()
        }
        if case .read(.viewingInstall(let owner)) = operation.intent {
          _ = owner.cancel()
        }
        let exactReleased: Bool
        if case .exportAccount(let owner) = operation.intent {
          exactReleased = owner.close()
        } else {
          exactReleased = true
        }
        let verifiedRelease = exactReleased && released && viewingReleased
        DispatchQueue.main.async {
          self.resources.lifetime.finishCleanup(released: verifiedRelease)
          operation.custody.close(released: verifiedRelease && !self.hasCleanupFault)
          self.resources.finishDrain(self.access)
          if let failure {
            callback?(.failure(self.hasCleanupFault ? .storage : failure))
          }
        }
      }
    }

    private func releaseNative(_ intent: Intent) -> Bool {
      switch intent {
      case .inspect: return true
      case .read(.signingRoundReview):
        return true
      case .read(.signingRoundFinish(let owner)):
        owner.close()
        return true
      case .read(.networkEntry), .read(.pqAccountQr): return true
      case .read(.viewingInstall(let owner)):
        return owner.cancel()
      case .exportAccount(let owner):
        return owner.requestCancellation()
      }
    }

    #if DEBUG
    func displayCompletion(_ completion: @escaping Completion) -> NativeCompletion {
      { result in
        switch result {
        case .failure(let failure): completion(.failure(failure))
        case .success(.display(let buffer)): completion(.success(buffer))
        case .success(.inventory),
          .success(.signingRoundReview), .success(.signingRoundResponse),
          .success(.viewingPrepared):
          self.resources.latchCleanupFault()
          completion(.failure(.storage))
        }
      }
    }

    #endif
  }
}
