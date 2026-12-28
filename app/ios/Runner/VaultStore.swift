import Darwin
import Foundation
import LocalAuthentication
import Security

/// Native UI calls only these purpose-specific methods. No channel exposes this
/// coordinator, a Keychain context, confirmed plaintext or recovery answers.
final class IOSVaultCoordinator {
  // Only this file issues access to the protected store and export leases.
  struct StoreAccess { fileprivate init() {} }

  typealias SelectedReauthorizationHandler = (
    IOSSelectedReauthorizationRequest,
    @escaping (Result<Data, IOSVaultFailure>) -> Void
  ) -> Void
  typealias SelectedVerificationHandler = (
    IOSSelectedWalletVerificationRequest,
    @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) -> Void
  typealias Completion = (Result<IOSVaultDisplayBuffer?, IOSVaultFailure>) -> Void
  typealias SigningRoundReviewCompletion = (Result<IOSSigningRoundReview, IOSVaultFailure>) -> Void
  typealias SigningRoundFinishCompletion = (IOSSigningRoundFinishOutcome) -> Void
  typealias SigningRoundRedisplayCompletion = (Result<IOSSigningRoundMetadata, IOSVaultFailure>) -> Void
  typealias AccountExportCompletion = Completion

  private let lifetime: IOSVaultLifetime
  private let now: () -> TimeInterval
  private let admission: IOSRustAdmission
  let storageGate: IOSVaultStorageGate
  private var boundStorageOwner: IOSVaultStorageGate.Owner?
  private let store: IOSVaultStore
  private let sessions: IOSVaultNativeSessions
  private let worker = DispatchQueue(label: "com.keplr.vizor.vault.protected-vault")
  private let lifecycle = OperationLifecycle()
  private var viewingBootstrap: ViewingBootstrapState = .unattempted
  private(set) lazy var protectedRelay = IOSRustProtectedRelay(
    effects: .init(
      applyResult: { [weak self] result in self?.lifecycleDriver.apply(result) },
      wake: { [weak self] in _ = self?.lifecycleDriver.send(VAULT_LIFECYCLE_WAKE) },
      blockStorage: { [weak self] in self?.storageGate.block() },
      observeOutcome: { [weak self] ticket, outcome in
        let fault = RustOwnerRelay.Outcomes.protected.failed(outcome)
        guard fault || outcome == VAULT_PROTECTED_OUTCOME_EXPIRED else { return }
        if fault { self?.storageGate.block() }
        DispatchQueue.main.async { self?.protectedFailed(ticket, fault ? .storage : .expired) }
      }
    ))
  private var networkActivation: NetworkActivation?

  func resumeNetworkActivation(active: Bool) {
    let pending = networkActivation?.resume
    networkActivation?.resume = nil
    pending?(active)
  }
  private var selectedReauthorization: SelectedReauthorizationHandler?
  private var selectedVerification: SelectedVerificationHandler?

  // Only request admission and operation lifecycle code can obtain this live view.
  struct RequestContext {
    let owner: IOSVaultCoordinator
    fileprivate init(owner: IOSVaultCoordinator) { self.owner = owner }

    var lifecycle: OperationLifecycle { owner.lifecycle }
    var lifetime: IOSVaultLifetime { owner.lifetime }
    var now: () -> TimeInterval { owner.now }
    var admission: IOSRustAdmission { owner.admission }
    var store: IOSVaultStore { owner.store }
    var sessions: IOSVaultNativeSessions { owner.sessions }
    var worker: DispatchQueue { owner.worker }
    var operation: Operation? { lifecycle.operation }
    var selectedVerification: SelectedVerificationHandler? { owner.selectedVerification }

    func selectedReauthorization(_: LifecycleAccess) -> SelectedReauthorizationHandler? {
      owner.selectedReauthorization
    }
    func setViewingBootstrap(_ state: ViewingBootstrapState, _: LifecycleAccess) {
      owner.viewingBootstrap = state
    }

    #if DEBUG
    var capturePassphraseAttemptDelivery: ((@escaping () -> Void) -> Void)? {
      owner.capturePassphraseAttemptDelivery
    }
    #endif

    func captureCustody() throws -> Custody { try owner.captureCustody() }
    func latchCleanupFault(_ custody: Custody? = nil) { owner.latchCleanupFault(custody) }
  }

  func contextForRequests(_: RequestAccess) -> RequestContext { RequestContext(owner: self) }
  static func requestStoreAccess(_: RequestAccess) -> StoreAccess { StoreAccess() }
  func contextForLifecycle(_: LifecycleAccess) -> RequestContext { RequestContext(owner: self) }
  static func lifecycleStoreAccess(_: LifecycleAccess) -> StoreAccess { StoreAccess() }

  init(admission: IOSRustAdmission, storageGate: IOSVaultStorageGate = .process,
       now: @escaping () -> TimeInterval = IOSMonotonicClock.now) {
    self.admission = admission
    self.storageGate = storageGate
    self.now = now
    lifetime = IOSVaultLifetime(now: now)
    store = IOSVaultStore(StoreAccess())
    sessions = IOSVaultStore.directSessions(StoreAccess())
  }

  #if DEBUG
  var testAfterNetworkCommit: (() -> Void)?
  private var capturePassphraseAttemptDelivery: ((@escaping () -> Void) -> Void)?

  init(admission: IOSRustAdmission = IOSRustAdmission(),
       storageGate: IOSVaultStorageGate = IOSVaultStorageGate(),
       now: @escaping () -> TimeInterval = IOSMonotonicClock.now,
       sessions: IOSVaultNativeSessions? = nil,
       capturePassphraseAttemptDelivery: ((@escaping () -> Void) -> Void)? = nil,
       testMultiWallet: IOSMultiWalletStore) {
    self.admission = admission
    self.storageGate = storageGate
    self.now = now
    lifetime = IOSVaultLifetime(now: now)
    let nativeSessions = sessions ?? IOSVaultStore.directSessions(StoreAccess())
    self.sessions = nativeSessions
    self.capturePassphraseAttemptDelivery = capturePassphraseAttemptDelivery
    store = IOSVaultStore(
      StoreAccess(),
      sessions: nativeSessions, testMultiWallet: testMultiWallet)
  }

  #endif

  var sessionTransitions: IOSSessionTransitions {
    IOSSessionTransitions(report: { self.sessions.sessionTransition($0, ticket: $1) })
  }
  /// One per coordinator; the bridge supplies its facts and effects.
  private(set) lazy var lifecycleDriver: IOSLifecycleDriver = {
    let driver = IOSLifecycleDriver(
      worker: worker, now: { [now] in UInt64(now() * 1_000) },
      report: { [sessions] in sessions.lifecycleEvent($0, nowMs: $1, facts: $2, arg: $3) })
    driver.drainApplied = { [weak self] in self?.lifecycleDrainApplied() }
    return driver
  }()
  var isBusy: Bool {
    lifetime.isBusy || lifecycle.closeReplies != 0 ||
      sessionTransitions.state().flags & VAULT_SESSION_CLOSE_PENDING != 0 ||
      networkActivation != nil
  }
  var hasCleanupFault: Bool {
    let state = sessionTransitions.state()
    return lifetime.hasCleanupFault || storageGate.hasCleanupFault || state.status != 0 ||
      state.flags & VAULT_SESSION_CLEANUP_FAULT != 0
  }

  func installSelectedReauthorization(_ handler: @escaping SelectedReauthorizationHandler) {
    precondition(Thread.isMainThread)
    selectedReauthorization = handler
  }

  func installSelectedVerification(_ handler: @escaping SelectedVerificationHandler) {
    precondition(Thread.isMainThread)
    selectedVerification = handler
  }

  /// Presentation owners lend their exact root only during synchronous admission.
  /// Accepted operations capture a counted use before native begin or enqueue.
  func withStorageOwner<T>(_ owner: IOSVaultStorageGate.Owner, _ body: () -> T) -> T {
    precondition(Thread.isMainThread)
    let previous = boundStorageOwner
    boundStorageOwner = owner
    defer { boundStorageOwner = previous }
    return body()
  }

  private func captureCustody() throws -> Custody {
    precondition(Thread.isMainThread)
    let custody: Custody
    if let owner = boundStorageOwner {
      guard owner.belongs(to: storageGate) else { throw IOSVaultFailure.cancelled }
      custody = Custody(owner: owner, use: try owner.acquireUse(), ownsRoot: false)
    } else {
      let owner = try storageGate.reserveOwner()
      do { custody = Custody(owner: owner, use: try owner.acquireUse(), ownsRoot: true) }
      catch { owner.close(); throw error }
    }
    return custody
  }

  private func latchCleanupFault(_ custody: Custody? = nil) {
    viewingBootstrap = .invalidated
    _ = sessions.viewingInvalidate()
    lifetime.latchCleanupFault()
    custody?.use.block()
    lifecycle.operation?.custody.use.block()
    boundStorageOwner?.block()
  }

  func invalidateViewingForCustodyFault() -> Bool {
    precondition(Thread.isMainThread)
    viewingBootstrap = .invalidated
    return admission.transition { sessions.viewingInvalidate() == 0 }
  }

  /// Stage a target namespace under the existing custody root. The old network
  /// and its viewing identity remain selected until the final native commit.
  func switchNetwork(
    _ target: IOSVaultNetwork,
    expectedSelectionSession: IOSWalletSelectionSession,
    current: @escaping () -> Bool,
    diagnostics: IOSPhraseDiagnosticTrace? = nil,
    workEffects: IOSPrivateWorkEffects = IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) },
    facts: UInt32? = nil,
    shareWork: @escaping (IOSPrivateWorkRegistration) -> Void = { _ in },
    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard target != .selected else { completion(.failure(.invalidInput)); return }
    do {
      guard current(), try store.multiWallet.selectionSession() == expectedSelectionSession else {
        throw IOSVaultFailure.cancelled
      }
    } catch {
      completion(.failure((error as? IOSVaultFailure) ?? .storage)); return
    }
    guard !isBusy, !hasCleanupFault, lifetime.admissionFailure == nil else { completion(.failure(.busy)); return }
    let root: IOSVaultStorageGate.Owner
    do { root = try storageGate.reserveOwner() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .busy)); return }
    let admissionFacts = facts ?? (lifetime.admissionFailure == nil ? VAULT_FACT_FOREGROUND : 0)
    diagnostics?.mark("inventory")
    guard let deadline = IOSProtectedAction.deadline(now: now()) else {
      root.close(); completion(.failure(.expired)); return
    }
    let scope = NetworkActivation(
      target: target, owner: root, epoch: vault_network_state().epoch,
      selectionSession: expectedSelectionSession, current: current, deadline: deadline)
    networkActivation = scope
    let use: IOSVaultStorageGate.Use
    do { use = try root.acquireUse() }
    catch { networkActivation = nil; root.close(); completion(.failure(.busy)); return }
    let currentStore = store
    let targetStore = store
    worker.async {
      let staged: Result<(IOSVaultInventoryObservation, IOSWalletBytes), IOSVaultFailure>
      do {
        if !use.isCurrent || !scope.current() { throw IOSVaultFailure.cancelled }
        // Bind the current base cache to metadata read by native code only.
        let source = currentStore.multiWallet.observation()
        if source.state == .locked && self.sessions.viewingStatus() == 0 {
          guard try currentStore.multiWallet.selectionSession() == scope.selectionSession else {
            throw IOSVaultFailure.cancelled
          }
          let binding = try currentStore.multiWallet.selectedBinding()
          let status = binding.withBytes {
            vault_network_bind_current($0.baseAddress, $0.count)
          }
          guard status == 0 else { throw IOSVaultFailure.unavailable }
        }
        guard source.state == .locked, self.sessions.viewingStatus() == 0 else { throw IOSVaultFailure.custodyCorrupt }
        guard try currentStore.multiWallet.selectionSession() == scope.selectionSession else {
          throw IOSVaultFailure.cancelled
        }
        staged = .success((source, try currentStore.multiWallet.selectedBinding()))
      } catch { staged = .failure((error as? IOSVaultFailure) ?? .storage) }
      DispatchQueue.main.async {
        use.close()
        guard self.networkActivation === scope else { return }
        let finish: (Result<Void, IOSVaultFailure>) -> Void = { outcome in
          self.finishNetworkActivation(scope, outcome: outcome, diagnostics: diagnostics, completion: completion)
        }
        guard scope.owner.isCurrent, scope.current(), self.lifetime.admissionFailure == nil,
              self.now() < scope.deadline, vault_network_state().epoch == scope.sourceEpoch else {
          finish(.failure(.cancelled)); return
        }
        let observation: IOSVaultInventoryObservation
        do { let value = try staged.get(); observation = value.0; scope.generation = value.1 }
        catch { finish(.failure((error as? IOSVaultFailure) ?? .storage)); return }
        guard let generation = scope.generation else { finish(.failure(.storage)); return }
        // Bind the source above before Rust captures its generation. Only
        // this exact work ticket may authorize, prepare or commit the target.
        guard let work = workEffects.begin(VAULT_WORK_CREDENTIAL, retire: { [weak self, weak scope] _ in
          guard let self, let scope, self.networkActivation === scope,
                let ticket = scope.owner.privateWork?.ticket else { return }
          _ = self.protectedRelay.cancelSwitch(ticket: ticket, reason: VAULT_PROTECTED_REASON_BACKGROUND)
        }) else { finish(.failure(.busy)); return }
        let begun = self.protectedRelay.beginSwitch(ticket: work.ticket, target: target.rawValue, facts: admissionFacts) {
          [weak self, weak scope] snap in
          if snap.phase == VAULT_SWITCH_PHASE_TERMINAL, let scope, self?.networkActivation === scope {
            self?.resumeNetworkActivation(active: false)
          }
        }
        guard begun.status == 0, begun.ticket == work.ticket, begun.reply == VAULT_PROTECTED_OUTCOME_NONE else {
          let fault = RustOwnerRelay.Outcomes.protected.failed(begun.ownerReply(storage: VAULT_PROTECTED_OUTCOME_STORAGE))
          if fault { root.block() }
          if !work.end(confirmed: !fault) { root.block() }
          finish(.failure(fault ? .storage : .busy)); return
        }
        root.privateWork = work
        shareWork(work)
        func beginTarget() {
          guard self.networkActivation === scope, scope.current(), scope.owner.isCurrent,
                self.now() < scope.deadline else { finish(.failure(.cancelled)); return }
          // LocalAuthentication may finish before the scene's active callback.
          // Keep the original owner/deadline; target custody starts on return.
          if self.lifetime.admissionFailure == .inactive {
            scope.resume = { active in
              if active { beginTarget() } else { finish(.failure(.cancelled)) }
            }
            return
          }
          var authorization = scope.token.map { token in withUnsafeBytes(of: token) { Data($0) } } ?? Data()
          defer { authorization.resetBytes(in: authorization.startIndex..<authorization.endIndex) }
          var begun = generation.withBytes { binding in
            authorization.withUnsafeBytes { proof in
              vault_network_switch_begin(target.rawValue, binding.baseAddress, binding.count,
                proof.isEmpty ? nil : proof.bindMemory(to: UInt8.self).baseAddress, proof.count)
            }
          }
          defer { withUnsafeMutableBytes(of: &begun.token) { IOSSharedSpendBytes.erase($0) } }
          guard begun.status == 0 else { finish(.failure(begun.status == VaultStatusCode.pending ? .busy : .native)); return }
          scope.clearToken()
          scope.token = begun.token
          let stage = begun.requires_read == 0 ? VAULT_SWITCH_STEP_STAGED_CACHED : VAULT_SWITCH_STEP_STAGED_READ
          guard self.advanceSwitch(scope, stage) else { finish(.failure(.cancelled)); return }
          if begun.requires_read == 0 { finish(.success(())); return }
          guard observation.state == .locked, let ticket = self.lifetime.reserve(deadline: scope.deadline) else {
            finish(.failure(.busy)); return
          }
          let custody: Custody
          do { custody = Custody(owner: root, use: try root.acquireUse(), ownsRoot: false) }
          catch { self.lifetime.cancel(ticket); finish(.failure(.busy)); return }
          RequestContext(owner: self).read(
            ticket: ticket, intent: .networkEntry(IOSNativeHandle(begun.token)), custody: custody,
            admissionTicket: self.admission.ticket(), diagnostics: diagnostics, protectedStore: targetStore) { result in
            switch result {
            case .success(.inventory): finish(.success(()))
            case .failure(let failure): finish(.failure(failure))
            default: finish(.failure(.native))
            }
          }
        }
        guard target == .testnet else { beginTarget(); return }
        guard let authorize = self.selectedVerification else { finish(.failure(.unavailable)); return }
        var challenge = generation.withBytes { vault_network_authorization_begin($0.baseAddress, $0.count) }
        defer { withUnsafeMutableBytes(of: &challenge.token) { IOSSharedSpendBytes.erase($0) } }
        guard challenge.status == 0 else { finish(.failure(challenge.status == VaultStatusCode.pending ? .busy : .native)); return }
        scope.token = challenge.token
        let request = IOSSelectedWalletVerificationRequest(
          lease: IOSWalletBytes.tokenData(challenge.token), deadline: nil,
          isCurrent: { [weak self] in
            guard let self else { return false }
            return self.networkActivation === scope && scope.current() && scope.owner.isCurrent
          }, purpose: .networkSwitch)
        authorize(request) { outcome in
          guard self.networkActivation === scope else { return }
          switch outcome {
          case .success:
            guard self.advanceSwitch(scope, VAULT_SWITCH_STEP_AUTHORIZED) else {
              finish(.failure(.native)); return
            }
            guard let submitted = IOSProtectedAction.submittedDeadline(ticket: work.ticket, now: self.now()) else {
              finish(.failure(.expired)); return
            }
            scope.deadline = submitted
            beginTarget()
          case .failure(let failure): finish(.failure(failure))
          }
        }
      }
    }
  }

  private func advanceSwitch(_ scope: NetworkActivation, _ step: UInt32,
                             status: UInt32 = VAULT_SWITCH_STEP_STATUS_OK) -> Bool {
    guard let ticket = scope.owner.privateWork?.ticket else { return false }
    let result = protectedRelay.switchStep(ticket: ticket, step: step, status: status)
    return result.status == 0 && result.ticket == ticket &&
      (result.reply == VAULT_PROTECTED_OUTCOME_NONE || result.reply == VAULT_PROTECTED_OUTCOME_COMPLETED)
  }

  private func finishNetworkActivation(_ scope: NetworkActivation, outcome: Result<Void, IOSVaultFailure>,
                                       diagnostics: IOSPhraseDiagnosticTrace?, completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard networkActivation === scope else { return }
    scope.resume = nil
    var outcome = outcome
    let work = scope.owner.privateWork
    if let work {
      let snap = vault_protected_switch_snapshot(work.ticket)
      if snap.phase == VAULT_SWITCH_PHASE_PREPARING || snap.phase == VAULT_SWITCH_PHASE_CANCELLING {
        let ok: Bool
        if case .success = outcome { ok = true } else { ok = false }
        if !advanceSwitch(scope, VAULT_SWITCH_STEP_PREPARED,
                          status: ok ? VAULT_SWITCH_STEP_STATUS_OK : VAULT_SWITCH_STEP_STATUS_FAILED), ok {
          outcome = .failure(.cancelled)
        }
      }
    }
    if case .success = outcome {
      do {
        guard scope.owner.isCurrent, scope.current(), lifetime.admissionFailure == nil,
              now() < scope.deadline,
              vault_network_state().epoch == scope.sourceEpoch, let generation = scope.generation,
              var token = scope.token else { throw IOSVaultFailure.cancelled }
        defer { withUnsafeMutableBytes(of: &token) { IOSSharedSpendBytes.erase($0) } }
        let targetStore = store
        let observed = targetStore.multiWallet.observation()
        guard observed.state == .locked else { throw IOSVaultFailure.custodyCorrupt }
        var tokenBytes = withUnsafeBytes(of: &token) { Data($0) }
        defer { tokenBytes.resetBytes(in: 0..<tokenBytes.count) }
        let binding = try targetStore.multiWallet.selectedBinding(networkToken: tokenBytes)
        guard binding.withBytes({ proposed in
          generation.withBytes { $0.elementsEqual(proposed) }
        }) else { throw IOSVaultFailure.custodyCorrupt }
        guard advanceSwitch(scope, VAULT_SWITCH_STEP_COMMIT_BEGIN) else { throw IOSVaultFailure.cancelled }
        let status = admission.transition { vault_network_switch_commit(token) }
        #if DEBUG
        if status == 0 { testAfterNetworkCommit?() }
        #endif
        let reported = advanceSwitch(scope, VAULT_SWITCH_STEP_COMMITTED,
          status: status == 0 ? VAULT_SWITCH_STEP_STATUS_OK : VAULT_SWITCH_STEP_STATUS_FAILED)
        if status == 0 && !reported { scope.owner.block(); throw IOSVaultFailure.storage }
        guard status == 0 else { throw status == VaultStatusCode.pending ? IOSVaultFailure.busy : IOSVaultFailure.native }
        scope.clearToken()
        viewingBootstrap = .ready
      } catch { outcome = .failure((error as? IOSVaultFailure) ?? .storage) }
    }
    if var token = scope.token {
      defer { withUnsafeMutableBytes(of: &token) { IOSSharedSpendBytes.erase($0) } }
      let status = admission.transition { vault_network_switch_cancel(token) }
      if !VaultNativeStatusTable.networkCancelStatuses.contains(status) { scope.owner.block(); outcome = .failure(.storage) }
    }
    scope.clearToken()
    scope.generation?.erase()
    scope.generation = nil
    if case .failure(let failure) = outcome, [.custodyMissing, .custodyCorrupt, .storage, .networkMismatch].contains(failure) {
      viewingBootstrap = .invalidated
      if sessions.viewingInvalidate() != 0 { scope.owner.block(); outcome = .failure(.storage) }
    }
    if case .failure(let failure) = outcome, diagnostics?.wire == nil { diagnostics?.fail(failure.diagnosticReason) }
    if let work, case .failure = outcome {
      _ = protectedRelay.cancelSwitch(ticket: work.ticket, reason: VAULT_PROTECTED_REASON_USER)
    }
    networkActivation = nil
    scope.owner.close()
    lifecycleDriver.answer(lifecycleDriver.send(VAULT_LIFECYCLE_SETTLE)) { reply in
      guard let work else {
        if reply != VAULT_LIFECYCLE_REPLY_SETTLED { self.storageGate.block(); completion(.failure(.storage)) }
        else { completion(outcome) }
        return
      }
      self.protectedRelay.settleSwitch(ticket: work.ticket, lifecycleReply: reply) { settled in
        if !settled { self.storageGate.block(); outcome = .failure(.storage) }
        let final = vault_protected_switch_snapshot(work.ticket)
        let clean = final.ticket == work.ticket && final.phase == VAULT_SWITCH_PHASE_TERMINAL &&
          final.outcome != VAULT_PROTECTED_OUTCOME_STORAGE && final.outcome != VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN
        if !work.end(confirmed: clean && !self.storageGate.hasCleanupFault) {
          self.storageGate.block(); completion(.failure(.storage)); return
        }
        if case .success = outcome, final.outcome != VAULT_PROTECTED_OUTCOME_COMPLETED {
          completion(.failure(.cancelled)); return
        }
        completion(outcome)
      }
    }
  }

  /// Metadata inventory never prompts. A supported stored vault is published
  /// as locked only after this process owns a complete native viewing context.
  func classifyInventory(
    _ observation: IOSVaultInventoryObservation,
    diagnostics: IOSPhraseDiagnosticTrace? = nil
  ) -> Result<IOSVaultInventoryObservation, IOSVaultFailure> {
    precondition(Thread.isMainThread)
    guard observation.state == .locked else { return .success(observation) }
    diagnostics?.mark("inventory")
    let viewingStatus = sessions.viewingStatus()
    if viewingStatus == 0 {
      viewingBootstrap = .ready
      return .success(observation)
    }
    switch viewingStatus {
    case 14, 15: diagnostics?.fail("viewing-absent")
    case 4: diagnostics?.fail("viewing-pending")
    default: diagnostics?.fail("viewing-internal")
    }
    switch viewingBootstrap {
    case .unattempted: return .failure(.unavailable)
    case .retryRequired(let failure): return .failure(failure)
    case .ready, .invalidated: return .failure(.unavailable)
    }
  }
}
