import Darwin
import Foundation
import LocalAuthentication
import Security

// Admit purpose-specific requests and dispatch their work on the coordinator's existing queue.
extension IOSVaultCoordinator {
  struct RequestAccess { fileprivate init() {} }

  private var requests: RequestContext { contextForRequests(RequestAccess()) }
  private static var storeAccess: StoreAccess { requestStoreAccess(RequestAccess()) }
  private static let passphraseActionBudget = IOSProtectedAction.seconds

  func reviewSigningRound(token: VaultNativeToken, deadline: TimeInterval,
                          completion: @escaping SigningRoundReviewCompletion,
                          prepared: IOSPreparedRoundSnapshot? = nil) {
    precondition(Thread.isMainThread)
    if let failure = requests.lifetime.admissionFailure { completion(.failure(failure)); return }
    guard deadline.isFinite, deadline > requests.now(), deadline - requests.now() <= IOSProtectedAction.setupSeconds else {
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
  /// one and only protected read, all on main. Rust owns its window.
  func finishSigningRound(review: VaultNativeToken, binding: [UInt8],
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
    let failure: IOSVaultFailure? = requests.admission.transitionWithTicket { admissionTicket in
      diagnostics.mark("signing-round-approve")
      var begun = binding.withUnsafeBufferPointer { requests.sessions.approveRound(review, $0) }
      defer { withUnsafeMutableBytes(of: &begun.lease) { IOSSharedSpendBytes.erase($0) } }
      let nonzero = withUnsafeBytes(of: begun.lease) { $0.contains { $0 != 0 } }
      guard begun.status == 0, nonzero else {
        if begun.status != 0, nonzero {
          diagnostics.fail("storage", nativeStatus: begun.status)
          requests.latchCleanupFault(custody); return .storage
        }
        let mapped = VaultNativeStatusTable.signingBeginFailure(begun.status)
        if mapped == .storage { requests.latchCleanupFault(custody) }
        diagnostics.fail(mapped.diagnosticReason, nativeStatus: begun.status)
        return mapped
      }
      diagnostics.mark("signing-lifetime")
      guard let ticket = requests.lifetime.reserve() else {
        // The terminal owner retained by IOSSigningRoundCoordinator performs
        // exact cleanup; this lease is never exposed or reused here.
        diagnostics.mark("signing-lifetime")
        diagnostics.fail("inactive", nativeStatus: 0)
        return .inactive
      }
      admitted()
      let owner = IOSSigningRoundLeaseOwner(taking: &begun.lease)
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
      completion(.failure(failure))
    }
    lifecycleDriver.send(VAULT_LIFECYCLE_WAKE)
  }

  /// Acquires the original counted use before enqueueing on the existing
  /// custody queue. Disposal and the originating Main callback precede release.
  func signingRoundFrame(response: VaultRoundResponseHandle, index: Int,
                         fence: IOSSigningRoundFrameFence,
                         diagnostics: IOSPhraseDiagnosticTrace,
                         completion: @escaping (Result<IOSSharedSpendFrame, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    diagnostics.mark("signing-response-frame-0")
    guard fence.isCurrent else {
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
        parsed = buffer.copy()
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

  func redisplaySigningRound(response: VaultRoundResponseHandle,
                             diagnostics: IOSPhraseDiagnosticTrace,
                             completion: @escaping SigningRoundRedisplayCompletion) {
    precondition(Thread.isMainThread)
    diagnostics.mark("signing-round-redisplay")
    guard let deadline = IOSProtectedAction.deadline(now: requests.now()) else {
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
        let failure = VaultNativeStatusTable.roundHiddenFailure(native.status)
        if failure == .storage { self.requests.latchCleanupFault() }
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
    let relay = protectedRelay
    // A bridge presentation already owns its work. A direct export must
    // register its own ticket and use the same proof and one-use buffer.
    let localWork: IOSPrivateWorkRegistration?
    if kind == .account && custody.owner.privateWork == nil {
      let registry = IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) }
      guard let work = registry.begin(VAULT_WORK_CREDENTIAL, retire: { _ in }) else {
        completion(.failure(.busy)); return
      }
      let started = relay.beginReveal(ticket: work.ticket, intent: VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL,
        facts: requests.lifetime.admissionFailure == nil ? VAULT_FACT_FOREGROUND : 0) { _ in }
      guard started.status == 0, started.reply == VAULT_PROTECTED_OUTCOME_NONE else {
        let fault = IOSRustProtectedRelay.revealFailure(status: started.status, outcome: started.reply) == .storage
        if !work.end(confirmed: !fault) { custody.use.block() }
        completion(.failure(fault ? .storage : .busy)); return
      }
      localWork = work
      custody.owner.privateWork = work
    } else { localWork = nil }
    let finish: AccountExportCompletion = { result in
      if case .failure(.storage) = result { custody.owner.block() }
      if let work = localWork {
        if case .failure = result { _ = relay.cancelReveal(ticket: work.ticket, reason: VAULT_PROTECTED_REASON_USER) }
        relay.sync()
        if custody.owner.privateWork === work { custody.owner.privateWork = nil }
        if !work.end(confirmed: !self.hasCleanupFault) { custody.use.block() }
      }
      completion(result)
    }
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
        let failure = VaultNativeStatusTable.accountBeginFailure(begin.status)
        if failure == .storage { requests.latchCleanupFault(custody) }
        return failure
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
      discloseAccount(ticket: ticket, owner: owner, custody: custody, relay: relay,
        admissionTicket: admissionTicket) { result in
          switch result {
          case .failure(let failure): finish(.failure(failure))
          case .success(.display(let buffer)): finish(.success(buffer))
          case .success:
            self.requests.latchCleanupFault(custody)
            finish(.failure(.storage))
          }
        }
      retained = true
      return nil
    }
    if let failure { finish(.failure(failure)) }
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
    ticket: IOSVaultLifetime.Ticket, owner: IOSAccountExportOwner, custody: Custody, relay: IOSRustProtectedRelay,
    admissionTicket: IOSRustAdmission.Ticket, completion: @escaping NativeCompletion
  ) {
    let slotTicket = custody.owner.privateWork?.ticket ?? 0
    let operation = Operation(ticket: ticket, intent: .exportAccount(owner),
      custody: custody, completion: completion)
    requests.start(operation)
    let dispatchExport: () -> Void = { [weak self, weak operation] in
      guard let self, let operation else { return }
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
            // S6d rule (b): store raw canonical account QR UR payload bytes
            // (<= 1,536 bytes) in reveal_store, read once via reveal_read, and
            // render display output only from those returned bytes while
            // zeroizing raw buffers on every exit.
            let display: IOSNativeVaultBuffer
            let cap = IOSRustProtectedRelay.plainAccountRevealMaxBytes
            guard !bytes.isEmpty, bytes.count <= cap else { return .failure(.native) }
            let stored = relay.storeReveal(ticket: slotTicket, bytes: bytes)
            guard stored.status == 0, stored.reply == VAULT_PROTECTED_OUTCOME_NONE else {
              return .failure(IOSRustProtectedRelay.revealFailure(status: stored.status, outcome: stored.reply))
            }
            let read = relay.readRevealOnce(ticket: slotTicket, maxBytes: cap)
            guard let raw = read.payload else {
              return .failure(IOSRustProtectedRelay.revealFailure(status: read.status, outcome: read.outcome))
            }
            defer { raw.erase() }
            display = raw.withBytes { IOSNativeVaultBuffer(self.requests.sessions.renderAccount($0)) }
            guard self.requests.lifetime.isCurrent(ticket), custody.isCurrent,
                  self.requests.admission.isCurrent(admissionTicket), self.requests.now() < owner.deadline
            else { display.close(); return .failure(.cancelled) }
            return display.publicResult(Self.storeAccess, maximumBytes: 96 * 1024)
          } ?? .failure(.native)
        }()
        DispatchQueue.main.async {
          if owner.kind == .account {
            if case .failure(let failure) = result {
              let snap = vault_protected_reveal_snapshot(slotTicket)
              if snap.phase == VAULT_REVEAL_PHASE_RENDERING || snap.phase == VAULT_REVEAL_PHASE_CANCELLING {
                _ = relay.revealStep(ticket: slotTicket, step: failure == .storage
                  ? VAULT_REVEAL_STEP_RENDER_UNCERTAIN : VAULT_REVEAL_STEP_RENDER_FAILED)
              }
            }
            relay.sync()
          }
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
        case .success:
          if let failure = relay.authorizeReveal(ticket: slotTicket) {
            self.requests.retire(operation, failure: failure); return
          }
          guard self.requests.operation === operation else { return }
          operation.pendingAccountExport = (slotTicket, dispatchExport)
          self.resumeAccountExport(operation)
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

  func revealPhrase(id: String, conceal: @escaping (IOSVaultFailure) -> Void,
                    diagnostics: IOSPhraseDiagnosticTrace? = nil,
                    readAuthorized: @escaping () -> Void,
                    completion: @escaping PhraseCompletion) {
    precondition(Thread.isMainThread)
    if let failure = requests.lifetime.admissionFailure {
      diagnostics?.fail(failure.diagnosticReason); completion(.failure(failure)); return
    }
    guard let deadline = IOSProtectedAction.deadline(now: requests.now()) else {
      diagnostics?.fail(IOSVaultFailure.expired.diagnosticReason)
      completion(.failure(.expired)); return
    }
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
        let failure = VaultNativeStatusTable.scanBeginFailure(begin.status)
        guard !nonzero, failure != .storage else {
          diagnostics?.fail(IOSVaultFailure.storage.diagnosticReason)
          requests.latchCleanupFault(custody); return .storage
        }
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
}
