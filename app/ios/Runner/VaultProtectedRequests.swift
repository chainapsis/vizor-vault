import Darwin
import Foundation
import LocalAuthentication
import Security

// Admit purpose-specific requests and dispatch their work on the coordinator's existing queue.
extension IOSVaultCoordinator {
  struct RequestAccess { fileprivate init() {} }

  private var requests: RequestContext { contextForRequests(RequestAccess()) }
  private static var storeAccess: StoreAccess { requestStoreAccess(RequestAccess()) }
  private static let passphraseActionBudget: TimeInterval = 120

  #if DEBUG
  func removeConfirmedVault(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    if let failure = requests.lifetime.admissionFailure { completion(.failure(failure)); return }
    let removal: IOSVaultStorageGate.Removal
    do { removal = try storageGate.reserveRemoval() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    let cleared = requests.admission.transition { requests.sessions.reset() }
    guard cleared, let ticket = requests.lifetime.reserve() else {
      if !cleared { requests.lifetime.latchCleanupFault(); removal.block() }
      removal.close()
      completion(.failure(hasCleanupFault ? .storage : .inactive)); return
    }
    requests.lifetime.beginCleanup(ticket)
    requests.worker.async {
      let result: Result<Void, IOSVaultFailure>
      do { result = .success(try removal.commit { try self.requests.store.removeConfirmed().get() }) }
      catch { result = .failure(.storage) }
      DispatchQueue.main.async {
        let released: Bool
        if case .success = result {
          released = self.requests.admission.transition { self.requests.sessions.viewingInvalidate() == 0 && self.requests.sessions.networkWalletRemoved() == 0 }
          self.requests.viewingBootstrap = released ? .unattempted : .invalidated
        } else { released = false }
        self.requests.lifetime.finishCleanup(released: released)
        if !released { removal.block() }
        self.requests.notifyCleanupWaiters()
        completion(self.hasCleanupFault ? .failure(.storage) : result)
        removal.close()
      }
    }
  }

  /// Isolated single-record fixture support for strict native primitive tests.
  /// Product recovery is owned exclusively by IOSMultiWalletRecoveryCommitter.
  @discardableResult
  func completeRestoredDraft(token: VaultNativeToken, deadline: TimeInterval,
                             completion: @escaping Completion) -> Bool {
    commitRestoredDraft(token: token, deadline: deadline, completion: completion)
  }

  private func commitRestoredDraft(token: VaultNativeToken, deadline: TimeInterval,
                                   completion: @escaping Completion) -> Bool {
    precondition(Thread.isMainThread)
    let answers = IOSVaultAnswers.restoredDraft()
    if let failure = requests.lifetime.admissionFailure { completion(.failure(failure)); return false }
    guard deadline.isFinite, deadline > requests.now(), deadline - requests.now() <= 300 else {
      completion(.failure(.expired)); return false
    }
    let custody: Custody
    do { custody = try requests.captureCustody() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return false }
    var retained = false
    defer { if !retained { custody.close(released: !hasCleanupFault) } }
    let accepted: Operation? = requests.admission.transition {
      guard let ticket = requests.lifetime.reserve(deadline: deadline) else { return nil }
      var begun = requests.sessions.viewingInstallBegin()
      defer { withUnsafeMutableBytes(of: &begun.install) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
      let nonzero = withUnsafeBytes(of: begun.install) { $0.contains { $0 != 0 } }
      guard begun.status == 0, nonzero else { requests.lifetime.cancel(ticket); return nil }
      let viewing = IOSViewingInstallOwner(&begun.install, cancel: requests.sessions.viewingInstallCancel)
      let operation = Operation(ticket: ticket, intent: .create(token, answers, viewing), custody: custody,
                                completion: requests.displayCompletion(completion))
      requests.start(operation)
      return operation
    }
    guard let operation = accepted else { answers.erase(); completion(.failure(.inactive)); return false }
    retained = true
    let ticket = operation.ticket
    requests.worker.async {
      let buffer = self.requests.lifetime.isCurrent(ticket) && custody.isCurrent ? answers.confirm(token) : nil
      #if DEBUG
      self.requests.beforeCreateCommit?()
      #endif
      DispatchQueue.main.async {
        guard self.requests.operation === operation else { return }
        guard let buffer else {
          self.requests.retire(operation, failure: self.requests.lifetime.currentFailure(ticket) ?? .cancelled)
          return
        }
        let result = self.requests.lifetime.commitIfActive(ticket) { () -> Result<IOSVaultReadResult, IOSVaultFailure> in
          guard custody.isCurrent else { return .failure(.cancelled) }
          self.requests.creationReconciled = false
          guard case .create(_, _, let viewing) = operation.intent else { return .failure(.storage) }
          let committed = self.requests.store.addConfirmed(buffer, viewing: viewing)
          buffer.close()
          if case .success = committed { self.requests.creationReconciled = true }
          return committed
        }
          ?? .failure(self.requests.lifetime.currentFailure(ticket) ?? .cancelled)
        self.requests.deliver(operation, result)
      }
    }
    return true
  }
  #endif

  func reviewSigningRound(token: VaultNativeToken, deadline: TimeInterval,
                          completion: @escaping SigningRoundReviewCompletion,
                          prepared: IOSPreparedRoundSnapshot? = nil) {
    precondition(Thread.isMainThread)
    if let failure = requests.lifetime.admissionFailure { completion(.failure(failure)); return }
    guard deadline.isFinite, deadline > requests.now(), deadline - requests.now() <= 300 else {
      completion(.failure(.expired)); return
    }
    let custody: Custody
    do { custody = try requests.captureCustody() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    var retained = false
    defer { if !retained { custody.close(released: !hasCleanupFault) } }
    let accepted = requests.admission.transitionWithTicket { admissionTicket in
      guard let ticket = requests.lifetime.reserve(deadline: deadline) else { return false }
      let handle = IOSNativeHandle(token)
      let operation = Operation(ticket: ticket, intent: .read(.signingRoundReview(handle)),
                                custody: custody) { result in
        switch result {
        case .failure(let failure): completion(.failure(failure))
        case .success(.signingRoundReview(let review)):
          completion(.success(review))
        case .success:
          self.requests.latchCleanupFault(); completion(.failure(.storage))
        }
      }
      requests.start(operation)
      requests.worker.async {
        let result = handle.withValue { token in
          self.requests.store.reviewSigningRound(
            token: token, admission: self.requests.admission, admissionTicket: admissionTicket,
            isCurrent: { self.requests.lifetime.isCurrent(ticket) && custody.isCurrent }, prepared: prepared)
        } ?? .failure(.cancelled)
        DispatchQueue.main.async {
          guard self.requests.operation === operation else { (try? result.get())?.closePresentation(Self.storeAccess); return }
          operation.ready = result
          self.requests.deliver(operation, result)
        }
      }
      retained = true
      return true
    }
    if !accepted { completion(.failure(.inactive)) }
  }

  /// Validate the returned approval lease before credential admission and the
  /// one and only protected read, all on main.
  func finishSigningRound(review: VaultNativeToken, binding: [UInt8], pinDisplayDetail: [String: Any]?,
                          admitted: () -> Void,
                          diagnostics: IOSPhraseDiagnosticTrace,
                          completion: @escaping SigningRoundFinishCompletion) {
    precondition(Thread.isMainThread)
    if let failure = requests.lifetime.admissionFailure {
      diagnostics.mark("signing-admission")
      diagnostics.fail(failure.diagnosticReason)
      completion(.failure(failure)); return
    }
    guard binding.count == 32 else {
      diagnostics.mark("signing-admission")
      diagnostics.fail("invalid-input")
      completion(.failure(.invalidInput)); return
    }
    let custody: Custody
    do { custody = try requests.captureCustody() }
    catch {
      let failure = (error as? IOSVaultFailure) ?? .storage
      diagnostics.mark("signing-admission")
      diagnostics.fail(failure.diagnosticReason)
      completion(.failure(failure)); return
    }
    var retained = false
    defer { if !retained { custody.close(released: !hasCleanupFault) } }
    var approvalLeaseExpired = false
    let failure: IOSVaultFailure? = requests.admission.transitionWithTicket { admissionTicket in
      diagnostics.mark("signing-round-approve")
      var begun = binding.withUnsafeBufferPointer { requests.sessions.approveRound(review, $0) }
      defer { withUnsafeMutableBytes(of: &begun.lease) { IOSSharedSpendBytes.erase($0) } }
      let nonzero = withUnsafeBytes(of: begun.lease) { $0.contains { $0 != 0 } }
      guard begun.status == 0, nonzero else {
        if begun.status != 0, nonzero || begun.action_remaining_ms != 0 {
          diagnostics.fail("storage", nativeStatus: begun.status)
          requests.latchCleanupFault(custody); return .storage
        }
        let mapped: IOSVaultFailure
        switch begun.status {
        case 4: mapped = .busy
        case 5: mapped = .expired
        case 7, 14, 15: mapped = .unavailable
        case 9: requests.latchCleanupFault(custody); mapped = .storage
        case 13: mapped = .resourceLimit
        case 21: mapped = .oneTimeAddressVerificationDisabled
        default: mapped = IOSVaultFailure.ownerFailure(begun.status) ?? .native
        }
        diagnostics.fail(mapped.diagnosticReason, nativeStatus: begun.status)
        return mapped
      }
      diagnostics.mark("signing-lifetime")
      guard let actionDeadline = IOSProtectedAction.deadline(
        now: requests.now(), budget: TimeInterval(begun.action_remaining_ms) / 1_000) else {
        diagnostics.fail("storage", nativeStatus: 0)
        requests.latchCleanupFault(custody); return .storage
      }
      guard requests.now() < actionDeadline else {
        diagnostics.fail("expired", nativeStatus: 0)
        guard requests.sessions.rollbackRound(begun.lease) == 0 else { return .native }
        approvalLeaseExpired = true
        return .expired
      }
      guard let ticket = requests.lifetime.reserve(deadline: actionDeadline) else {
        // The terminal owner retained by IOSSigningRoundCoordinator performs
        // exact cleanup; this lease is never exposed or reused here.
        diagnostics.mark("signing-lifetime")
        diagnostics.fail("inactive", nativeStatus: 0)
        return .inactive
      }
      admitted()
      let owner = IOSSigningRoundLeaseOwner(taking: &begun.lease, pinDisplayDetail: pinDisplayDetail)
      requests.read(ticket: ticket, intent: .signingRoundFinish(owner), custody: custody,
           admissionTicket: admissionTicket,
           diagnostics: diagnostics) { result in
        switch result {
        case .failure(let failure): completion(.failure(failure))
        case .success(.signingRoundResponse(let response)):
          defer { response.close() }
          completion(.success(response.value))
        case .success:
          self.requests.latchCleanupFault(); completion(.failure(.storage))
        }
      }
      retained = true
      return nil
    }
    if let failure {
      diagnostics.fail(failure.diagnosticReason)
      completion(approvalLeaseExpired ? .approvalLeaseExpired : .failure(failure))
    }
  }

  /// Acquires the original counted use before enqueueing on the existing
  /// custody queue. Disposal and the originating Main callback precede release.
  func signingRoundFrame(response: VaultRoundResponseHandle, index: Int,
                         metadata: IOSSigningRoundMetadata.Identity,
                         fence: IOSSigningRoundFrameFence,
                         diagnostics: IOSPhraseDiagnosticTrace,
                         completion: @escaping (Result<IOSSharedSpendFrame, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    diagnostics.mark("signing-response-frame-0")
    guard fence.isCurrent, metadata.countForSlot(index) != nil else {
      diagnostics.fail("cancelled")
      completion(.failure(.cancelled)); return
    }
    let custody: Custody
    do { custody = try requests.captureCustody() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    let ticket = requests.admission.ticket()
    let handle = IOSNativeHandle(response)
    requests.worker.async {
      defer { handle.close() }
      let parsed: Result<IOSSharedSpendFrame, IOSVaultFailure>
      if custody.isCurrent, fence.isCurrent, self.requests.admission.isCurrent(ticket) {
        diagnostics.mark("signing-response-frame-0")
        let buffer = IOSSigningRoundFrameBuffer(self.requests.sessions.responseFrameRound(handle.value, UInt32(index)))
        parsed = buffer.copy(index: index, metadata: metadata)
        if case .failure(let failure) = parsed {
          diagnostics.fail(failure.diagnosticReason, nativeStatus: buffer.nativeStatus)
        }
        buffer.close()
      } else {
        diagnostics.mark("signing-admission")
        diagnostics.fail("cancelled")
        parsed = .failure(.cancelled)
      }
      DispatchQueue.main.async {
        defer { custody.close(released: !self.hasCleanupFault) }
        guard custody.isCurrent, fence.isCurrent, self.requests.admission.isCurrent(ticket) else {
          if case .success(let frame) = parsed { frame.close() }
          completion(.failure(.cancelled)); return
        }
        completion(parsed)
      }
    }
  }

  func redisplaySigningRound(response: VaultRoundResponseHandle, deadline: TimeInterval,
                             diagnostics: IOSPhraseDiagnosticTrace,
                             completion: @escaping SigningRoundRedisplayCompletion) {
    precondition(Thread.isMainThread)
    diagnostics.mark("signing-round-redisplay")
    guard deadline.isFinite, deadline > requests.now(), deadline - requests.now() <= 300 else {
      diagnostics.fail("expired")
      completion(.failure(.expired)); return
    }
    let custody: Custody
    do { custody = try requests.captureCustody() }
    catch {
      let failure = (error as? IOSVaultFailure) ?? .storage
      diagnostics.fail(failure.diagnosticReason)
      completion(.failure(failure)); return
    }
    let ticket = requests.admission.ticket()
    let handle = IOSNativeHandle(response)
    requests.worker.async {
      defer { handle.close() }
      guard custody.isCurrent, self.requests.now() < deadline, self.requests.admission.isCurrent(ticket) else {
        diagnostics.fail("cancelled")
        DispatchQueue.main.async { custody.close(released: !self.hasCleanupFault); completion(.failure(.cancelled)) }
        return
      }
      let native = self.requests.sessions.redisplayRound(handle.value)
      diagnostics.mark("signing-round-redisplay")
      let buffer = IOSNativeVaultBuffer(native)
      let parsed: Result<IOSSigningRoundMetadata, IOSVaultFailure>
      if native.status == 0,
         let frames = buffer.withBytes({ IOSSigningRoundMetadata(bytes: $0) }) ?? nil {
        parsed = .success(frames)
      } else if native.status != 0 && !buffer.isEmptyAllocation {
        diagnostics.fail("native", nativeStatus: native.status)
        parsed = .failure(.native)
      } else {
        let failure: IOSVaultFailure
        switch native.status {
        case 5: failure = .expired
        case 9: self.requests.latchCleanupFault(); failure = .storage
        default: failure = IOSVaultFailure.ownerFailure(native.status) ?? .native
        }
        diagnostics.fail(failure.diagnosticReason, nativeStatus: native.status)
        parsed = .failure(failure)
      }
      buffer.close()
      DispatchQueue.main.async {
        defer { custody.close(released: !self.hasCleanupFault) }
        if case .failure(.storage) = parsed { completion(parsed); return }
        guard custody.isCurrent, self.requests.admission.isCurrent(ticket), self.requests.now() < deadline else {
          if case .success(let value) = parsed { value.close() }
          completion(.failure(.cancelled)); return
        }
        completion(parsed)
      }
    }
  }

  func exportAccount(id: String, kind: IOSAccountExportKind = .account, completion: @escaping AccountExportCompletion) {
    precondition(Thread.isMainThread)
    if let failure = requests.lifetime.admissionFailure { completion(.failure(failure)); return }
    guard var intent = IOSAccountReveal.intentBytes(id) else { completion(.failure(.native)); return }
    defer { intent.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    let custody: Custody
    do { custody = try requests.captureCustody() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    var retained = false
    defer { if !retained { custody.close(released: !hasCleanupFault) } }
    let failure: IOSVaultFailure? = requests.admission.transitionWithTicket { admissionTicket in
      var begin = intent.withUnsafeBufferPointer {
        requests.sessions.beginAccountExport(kind, $0)
      }
      defer { withUnsafeMutableBytes(of: &begin.lease) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
      let nonzero = withUnsafeBytes(of: begin.lease) { $0.contains { $0 != 0 } }
      guard begin.status == 0, nonzero else {
        if nonzero {
          _ = requests.sessions.cancelAccountExport(begin.lease)
          requests.latchCleanupFault(custody)
          return .storage
        }
        guard [UInt32(4), 7, 14, 15].contains(begin.status) else {
          requests.latchCleanupFault(custody)
          return .storage
        }
        switch begin.status {
        case 4: return .busy
        case 7, 14, 15: return .unavailable
        default: return .storage
        }
      }
      guard let actionDeadline = IOSProtectedAction.deadline(now: requests.now()),
        let ticket = requests.lifetime.reserve(deadline: actionDeadline)
      else {
        _ = requests.sessions.cancelAccountExport(begin.lease)
        return .expired
      }
      let owner = IOSAccountExportOwner(
        Self.storeAccess,
        id: id, kind: kind, deadline: actionDeadline, token: &begin.lease,
        cancel: requests.sessions.cancelAccountExport
      )
      discloseAccount(ticket: ticket, owner: owner, custody: custody,
        admissionTicket: admissionTicket) { result in
          switch result {
          case .failure(let failure): completion(.failure(failure))
          case .success(.display(let buffer)): completion(.success(buffer))
          case .success:
            self.requests.latchCleanupFault(custody)
            completion(.failure(.storage))
          }
        }
      retained = true
      return nil
    }
    if let failure { completion(.failure(failure)) }
  }

  /// Displays the prepared viewing address without a credential or protected
  /// read. The display remains scoped to the existing export owner.
  func revealQuantumSafeAddress(id: String, completion: @escaping AccountExportCompletion) {
    exportAccount(id: id, kind: .pqReceiveAddress, completion: completion)
  }

  /// The account QR with Quantum-Safe keys: the same account export as
  /// `exportAccount(kind: .account)`, plus public keys only the seed can derive,
  /// so each reveal is one fresh protected read with purpose 6 under the same
  /// credential policy. The display remains scoped to its owner. Nothing is stored.
  func revealQuantumSafeAccount(id: String, completion: @escaping AccountExportCompletion) {
    revealFromSeed(id: id, intent: { .pqAccountQr(IOSNativeHandle($0)) }, completion: completion)
  }

  private func revealFromSeed(
    id: String, intent makeIntent: (VaultNativeToken) -> IOSVaultReadIntent,
    completion: @escaping AccountExportCompletion
  ) {
    precondition(Thread.isMainThread)
    if let failure = requests.lifetime.admissionFailure { completion(.failure(failure)); return }
    guard let intent = IOSAccountReveal.intentBytes(id) else {
      completion(.failure(.native)); return
    }
    var token = VaultNativeToken()
    defer { withUnsafeMutableBytes(of: &token) { IOSSharedSpendBytes.erase($0) } }
    withUnsafeMutableBytes(of: &token) { $0.copyBytes(from: intent) }
    guard let actionDeadline = IOSProtectedAction.deadline(now: requests.now()) else {
      completion(.failure(.native)); return
    }
    let custody: Custody
    do { custody = try requests.captureCustody() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    var retained = false
    defer { if !retained { custody.close(released: !hasCleanupFault) } }
    let failure: IOSVaultFailure? = requests.admission.transitionWithTicket { admissionTicket in
      guard let ticket = requests.lifetime.reserve(deadline: actionDeadline) else { return .inactive }
      requests.read(ticket: ticket, intent: makeIntent(token), custody: custody,
           admissionTicket: admissionTicket) { result in
        switch result {
        case .failure(let failure): completion(.failure(failure))
        case .success(.display(let buffer)): completion(.success(buffer))
        case .success:
          self.requests.latchCleanupFault(); completion(.failure(.storage))
        }
      }
      retained = true
      return nil
    }
    if let failure { completion(.failure(failure)) }
  }

  private func discloseAccount(
    ticket: IOSVaultLifetime.Ticket, owner: IOSAccountExportOwner, custody: Custody,
    admissionTicket: IOSRustAdmission.Ticket, completion: @escaping NativeCompletion
  ) {
    let operation = Operation(ticket: ticket, intent: .exportAccount(owner),
      custody: custody, completion: completion)
    requests.start(operation)
    let dispatchExport: () -> Void = {
      self.requests.worker.async {
        let result: Result<IOSVaultReadResult, IOSVaultFailure> = {
          guard self.requests.lifetime.isCurrent(ticket), custody.isCurrent,
                self.requests.admission.isCurrent(admissionTicket), self.requests.now() < owner.deadline
          else { return .failure(.cancelled) }
          guard let finished = owner.finish({ self.requests.sessions.finishAccountExport($0) })
          else { return .failure(.cancelled) }
          let pairing = IOSNativeVaultBuffer(finished.result)
          guard finished.publish else { return .failure(.cancelled) }
          guard pairing.status == 0 else { return pairing.publicResult(Self.storeAccess) }
          if owner.kind != .account {
            guard self.requests.lifetime.isCurrent(ticket), custody.isCurrent,
                  self.requests.admission.isCurrent(admissionTicket), self.requests.now() < owner.deadline
            else { return .failure(.cancelled) }
            return pairing.publicResult(Self.storeAccess, maximumBytes: 96 * 1024)
          }
          defer { pairing.close() }
          return pairing.withBytes { bytes in
            guard self.requests.lifetime.isCurrent(ticket), custody.isCurrent,
                  self.requests.admission.isCurrent(admissionTicket), self.requests.now() < owner.deadline
            else { return .failure(.cancelled) }
            let display = IOSNativeVaultBuffer(self.requests.sessions.renderAccount(bytes))
            guard self.requests.lifetime.isCurrent(ticket), custody.isCurrent,
                  self.requests.admission.isCurrent(admissionTicket), self.requests.now() < owner.deadline
            else { display.close(); return .failure(.cancelled) }
            return display.publicResult(Self.storeAccess, maximumBytes: 96 * 1024)
          } ?? .failure(.native)
        }()
        DispatchQueue.main.async {
          guard self.requests.operation === operation else {
            (try? result.get())?.closePresentation(Self.storeAccess); return
          }
          operation.ready = result
          self.requests.deliver(operation, result)
        }
      }
    }
    guard owner.kind == .account else { dispatchExport(); return }

    operation.accountAuthorizationPending = true
    let completed: (Result<Void, IOSVaultFailure>) -> Void = { result in
      // Admission still owns its transition lock when a synchronous handler
      // returns. Retire the single export owner only after leaving that lock.
      DispatchQueue.main.async {
        guard self.requests.operation === operation, operation.accountAuthorizationPending else { return }
        operation.accountAuthorizationPending = false
        var authorizationFailure: IOSVaultFailure?
        if case .failure(let failure) = result {
          authorizationFailure = failure.custodyReadFailure
          if failure == .storage { self.requests.latchCleanupFault(custody) }
        }
        if let deferred = operation.deferredRetirement {
          operation.deferredRetirement = nil
          let failure = authorizationFailure?.isBiometricPolicyChange == true && deferred.failure != .storage
            ? authorizationFailure : (deferred.failure ?? .cancelled)
          let invalidate = authorizationFailure.map {
            self.requests.protectedCustodyFault(operation.intent, $0)
          } ?? false
          self.requests.retire(operation, failure: failure,
            invalidateViewing: deferred.invalidateViewing || invalidate)
          return
        }
        guard self.requests.lifetime.isCurrent(ticket), custody.isCurrent,
              self.requests.admission.isCurrent(admissionTicket), owner.permitsAuthorization,
              self.requests.now() < owner.deadline else {
          self.requests.retire(operation, failure: .cancelled)
          return
        }
        switch result {
        case .success: dispatchExport()
        case .failure(let failure):
          let failed: Result<IOSVaultReadResult, IOSVaultFailure> = .failure(failure.custodyReadFailure)
          operation.ready = failed
          self.requests.deliver(operation, failed)
        }
      }
    }
    guard let lease = owner.authorizationLease(), lease.count == 32,
          lease.contains(where: { $0 != 0 }), let selectedVerification = requests.selectedVerification else {
      completed(.failure(.unavailable))
      return
    }
    let request = IOSSelectedWalletVerificationRequest(
      lease: lease, deadline: min(owner.deadline, ticket.deadline ?? owner.deadline),
      isCurrent: { [lifetime = self.requests.lifetime, admission = self.requests.admission] in
        lifetime.isCurrent(ticket) && custody.isCurrent &&
          admission.isCurrent(admissionTicket) && owner.permitsAuthorization
      })
    // The handler may inspect its exact admission ticket before showing UI.
    // Leave the current transition's nonrecursive mutex before invoking it.
    DispatchQueue.main.async {
      guard self.requests.operation === operation, operation.accountAuthorizationPending,
            request.isCurrent() else {
        completed(.failure(.cancelled))
        return
      }
      selectedVerification(request, completed)
    }
  }

  /// Reserves the sole pending native context before the modal accepts input.
  /// The completion is terminal for this id; attempt-level credential failures
  /// are returned by `submitPassphrase`/`retryPassphraseAuthentication`.
  func beginPassphrase(
    id: String,
    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) -> IOSVaultFailure? {
    precondition(Thread.isMainThread)
    if let failure = requests.lifetime.admissionFailure { return failure }
    let custody: Custody
    do { custody = try requests.captureCustody() }
    catch { return (error as? IOSVaultFailure) ?? .storage }
    var retained = false
    defer { if !retained { custody.close(released: !hasCleanupFault) } }
    let failure: IOSVaultFailure? = requests.admission.transitionWithTicket { _ in
      guard let ticket = requests.lifetime.reserve() else { return .inactive }
      var begun = requests.sessions.beginPassphraseContext()
      defer { withUnsafeMutableBytes(of: &begun.context) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
      let nonzero = withUnsafeBytes(of: begun.context) { $0.contains { $0 != 0 } }
      guard begun.status == 0, nonzero else {
        requests.lifetime.cancel(ticket)
        if nonzero {
          _ = requests.sessions.cancelPassphraseContext(begun.context)
          requests.latchCleanupFault(custody)
          return .storage
        }
        switch begun.status {
        case 4: return .busy
        case 5: return .expired
        case 7, 14, 15: return .unavailable
        default: return .native
        }
      }
      let owner = IOSPassphraseContextOwner(
        id: id, token: &begun.context,
        cancel: requests.sessions.cancelPassphraseContext)
      let operation = Operation(
        ticket: ticket, intent: .read(.passphrase(owner)), custody: custody
      ) { result in
        switch result {
        case .success(.passphraseOpened): completion(.success(()))
        case .failure(let failure): completion(.failure(failure))
        case .success: completion(.failure(.storage))
        }
      }
      requests.start(operation)
      retained = true
      return nil
    }
    return failure
  }

  func submitPassphrase(
    id: String, first: IOSPassphraseUTF8, confirmation: IOSPassphraseUTF8,
    submitted: (() -> Void)? = nil,
    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard let operation = requests.operation, case .read(.passphrase(let owner)) = operation.intent,
          owner.id == id, operation.passphraseAttempt == nil else {
      completion(.failure(.cancelled)); return
    }
    guard requests.lifetime.currentFailure(operation.ticket) == nil else {
      requests.retire(operation, failure: .cancelled); return
    }
    let attempt = beginPassphraseAttempt(operation, completion: completion)
    var status: UInt32?
    requests.admission.transition {
      _ = first.withBytes { firstBytes in
        _ = confirmation.withBytes { confirmationBytes in
          status = owner.submit(first: firstBytes, confirmation: confirmationBytes) {
            requests.sessions.submitPassphraseContext($0, $1, $2)
          }
        }
      }
    }
    switch status {
    case 0?:
      submitted?()
      startPassphraseAuthentication(operation, attempt: attempt)
    case 5?: requests.retire(operation, failure: .expired)
    case 13?: requests.finishPassphraseAttempt(operation, attempt: attempt, result: .failure(.resourceLimit))
    case 16?: requests.finishPassphraseAttempt(operation, attempt: attempt, result: .failure(.passphraseMismatch))
    case 1?: requests.finishPassphraseAttempt(operation, attempt: attempt, result: .failure(.invalidInput))
    case nil: requests.finishPassphraseAttempt(operation, attempt: attempt, result: .failure(.cancelled))
    default:
      requests.retire(operation, failure: .native)
    }
  }

  func retryPassphraseAuthentication(
    id: String, completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard let operation = requests.operation, case .read(.passphrase(let owner)) = operation.intent,
          owner.id == id, owner.canRetryAuthentication,
          operation.passphraseAttempt == nil else {
      completion(.failure(.cancelled)); return
    }
    guard requests.lifetime.currentFailure(operation.ticket) == nil else {
      requests.retire(operation, failure: .cancelled); return
    }
    let attempt = beginPassphraseAttempt(operation, completion: completion)
    startPassphraseAuthentication(operation, attempt: attempt)
  }

  private func beginPassphraseAttempt(
    _ operation: Operation, completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) -> PassphraseAttempt {
    let attempt = PassphraseAttempt(deadline: requests.now() + Self.passphraseActionBudget, completion: completion)
    operation.passphraseAttempt = attempt
    let timer = DispatchWorkItem { [weak self, weak operation, weak attempt] in
      guard let self, let operation, let attempt, self.requests.operation === operation,
            operation.passphraseAttempt === attempt else { return }
      attempt.cancel()
      self.requests.retire(operation, failure: .expired)
    }
    attempt.timer = timer
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.passphraseActionBudget, execute: timer)
    return attempt
  }

  private func startPassphraseAuthentication(
    _ operation: Operation, attempt: PassphraseAttempt
  ) {
    guard case .read(.passphrase(let owner)) = operation.intent,
          operation.passphraseAttempt === attempt else {
      requests.finishPassphraseAttempt(operation, attempt: attempt, result: .failure(.busy)); return
    }
    let admissionTicket = requests.admission.ticket()
    requests.worker.async {
      let result = self.requests.store.useProtected(
        intent: .passphrase(owner), admission: self.requests.admission,
        admissionTicket: admissionTicket,
        isCurrent: {
          attempt.isCurrent(now: self.requests.now) && self.requests.lifetime.isCurrent(operation.ticket) && operation.custody.isCurrent
        },
        now: self.requests.now)
      let delivery = {
        guard self.requests.operation === operation, operation.passphraseAttempt === attempt else {
          (try? result.get())?.closePresentation(Self.storeAccess); return
        }
        guard attempt.isCurrent(now: self.requests.now) else {
          (try? result.get())?.closePresentation(Self.storeAccess)
          self.requests.retire(operation, failure: .expired)
          return
        }
        operation.ready = result
        self.requests.deliver(operation, result, passphraseAttempt: attempt)
      }
      DispatchQueue.main.async {
        #if DEBUG
        self.requests.capturePassphraseAttemptDelivery?(delivery)
        #endif
        delivery()
      }
    }
  }

  func revealPhrase(id: String, conceal: @escaping (IOSVaultFailure) -> Void,
                    diagnostics: IOSPhraseDiagnosticTrace? = nil,
                    readAuthorized: @escaping () -> Void,
                    completion: @escaping PhraseCompletion) {
    precondition(Thread.isMainThread)
    if let failure = requests.lifetime.admissionFailure {
      diagnostics?.fail(failure.diagnosticReason); completion(.failure(failure)); return
    }
    let deadline = requests.now() + 120
    let custody: Custody
    do { custody = try requests.captureCustody() }
    catch {
      let failure = (error as? IOSVaultFailure) ?? .storage
      diagnostics?.fail(failure.diagnosticReason); completion(.failure(failure)); return
    }
    var retained = false
    defer { if !retained { custody.close(released: !hasCleanupFault) } }
    let failure: IOSVaultFailure? = requests.admission.transitionWithTicket { admissionTicket in
      guard let ticket = requests.lifetime.reserve(deadline: deadline) else {
        diagnostics?.fail(IOSVaultFailure.inactive.diagnosticReason); return .inactive
      }
      var begin = requests.sessions.beginPhrase()
      defer { withUnsafeMutableBytes(of: &begin) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
      let nonzero = withUnsafeBytes(of: begin.handle) { $0.contains(where: { $0 != 0 }) }
      guard begin.status == 0, nonzero else {
        requests.lifetime.cancel(ticket)
        // Only documented keyless rejection is safe to classify as not admitted.
        // An ambiguous result never permits a global reset of another owner.
        guard !nonzero, [UInt32(4), 7].contains(begin.status) else {
          diagnostics?.fail(IOSVaultFailure.storage.diagnosticReason)
          requests.latchCleanupFault(custody); return .storage
        }
        let failure: IOSVaultFailure = begin.status == 4 ? .busy : .unavailable
        diagnostics?.fail(failure.diagnosticReason)
        return failure
      }
      let owner = IOSPhraseOwner(id: id, deadline: deadline, handle: &begin.handle, conceal: conceal)
      requests.read(ticket: ticket, intent: .phrase(owner), custody: custody, admissionTicket: admissionTicket,
           diagnostics: diagnostics, phraseReadAuthorized: readAuthorized) { result in
        switch result {
        case .failure(let failure): completion(.failure(failure))
        case .success(.phrase(let words)): completion(.success(words))
        case .success:
          diagnostics?.fail(IOSVaultFailure.storage.diagnosticReason)
          self.requests.latchCleanupFault(); completion(.failure(.storage))
        }
      }
      retained = true
      return nil
    }
    if let failure {
      diagnostics?.fail(failure.diagnosticReason)
      completion(.failure(failure))
    }
  }

  func verifyAddress(handle: VaultNativeToken, candidate: IOSAddressBytes, network: IOSVaultNetwork,
                     deadline: TimeInterval, completion: @escaping AddressCompletion) {
    precondition(Thread.isMainThread)
    if let failure = requests.lifetime.admissionFailure { completion(.failure(failure)); return }
    guard deadline.isFinite, deadline > requests.now(), deadline - requests.now() <= 120 else { completion(.failure(.expired)); return }
    let custody: Custody
    do { custody = try requests.captureCustody() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    var retained = false
    defer { if !retained { custody.close(released: !hasCleanupFault) } }
    guard withUnsafeBytes(of: handle, { $0.contains(where: { $0 != 0 }) }),
          let input = candidate.withBytes({ bytes -> IOSAddressVerificationInput? in
            guard (1...512).contains(bytes.count),
                  let classified = IOSAddressClassification.classify(bytes),
                  classified.status == 0, classified.category == 1 else { return nil }
            return IOSAddressVerificationInput(handle, bytes, expectedNetwork: network.rawValue)
          }) ?? nil else { completion(.failure(.native)); return }
    let accepted = requests.admission.transitionWithTicket { admissionTicket in
      guard let ticket = requests.lifetime.reserve(deadline: deadline) else { return false }
      let operation = Operation(ticket: ticket, intent: .read(.addressVerify(input)), custody: custody) { result in
        switch result {
        case .failure(let failure): completion(.failure(failure))
        case .success(.address(let verified)): completion(.success(verified))
        case .success:
          self.requests.latchCleanupFault(); completion(.failure(.storage))
        }
      }
      requests.start(operation)
      requests.worker.async {
        let result = self.requests.store.verifyAddress(
          input: input, admission: self.requests.admission, admissionTicket: admissionTicket,
          isCurrent: { self.requests.lifetime.isCurrent(ticket) && custody.isCurrent })
        #if DEBUG
        self.requests.beforeAddressDelivery?()
        #endif
        DispatchQueue.main.async {
          guard self.requests.operation === operation else { (try? result.get())?.closePresentation(Self.storeAccess); return }
          operation.ready = result
          self.requests.deliver(operation, result)
        }
      }
      retained = true
      return true
    }
    if !accepted { input.close(); completion(.failure(.inactive)) }
  }
}
