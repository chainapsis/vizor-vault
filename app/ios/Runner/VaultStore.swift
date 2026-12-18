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
  typealias PhraseCompletion = (Result<IOSPhraseWords, IOSVaultFailure>) -> Void
  typealias AddressCompletion = (Result<IOSAddressVerificationResult, IOSVaultFailure>) -> Void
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
  private var networkActivation: NetworkActivation?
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
    var viewingBootstrap: ViewingBootstrapState {
      get { owner.viewingBootstrap }
      nonmutating set { owner.viewingBootstrap = newValue }
    }
    var creationReconciled: Bool {
      get { owner.creationReconciled }
      nonmutating set { owner.creationReconciled = newValue }
    }
    var beforeCreateCommit: (() -> Void)? { owner.beforeCreateCommit }
    var beforeAddressDelivery: (() -> Void)? { owner.beforeAddressDelivery }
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
  private var creationReconciled = true
  private var beforeCreateCommit: (() -> Void)?
  private var beforeReviewScanAdoption: (() -> Void)?
  private var beforeAddressDelivery: (() -> Void)?
  private var capturePassphraseAttemptDelivery: ((@escaping () -> Void) -> Void)?

  init(testKeychain: IOSVaultKeychain, testExpectations: IOSVaultExpectations,
       admission: IOSRustAdmission = IOSRustAdmission(),
       storageGate: IOSVaultStorageGate = IOSVaultStorageGate(),
       now: @escaping () -> TimeInterval = IOSMonotonicClock.now,
       sessions: IOSVaultNativeSessions? = nil, beforeCreateCommit: (() -> Void)? = nil,
       beforeReviewScanAdoption: (() -> Void)? = nil,
       beforeAddressDelivery: (() -> Void)? = nil,
       capturePassphraseAttemptDelivery: ((@escaping () -> Void) -> Void)? = nil,
       testMultiWallet: IOSMultiWalletStore? = nil) {
    self.admission = admission
    self.storageGate = storageGate
    self.now = now
    lifetime = IOSVaultLifetime(now: now)
    let nativeSessions = sessions ?? IOSVaultStore.directSessions(StoreAccess())
    self.sessions = nativeSessions
    self.beforeCreateCommit = beforeCreateCommit
    self.beforeReviewScanAdoption = beforeReviewScanAdoption
    self.beforeAddressDelivery = beforeAddressDelivery
    self.capturePassphraseAttemptDelivery = capturePassphraseAttemptDelivery
    store = IOSVaultStore(
      StoreAccess(),
      testKeychain: testKeychain, sessions: nativeSessions,
      expectations: testExpectations, testMultiWallet: testMultiWallet)
    creationReconciled = reconcileFixtureCreationAtStartup()
  }

  @discardableResult
  private func reconcileFixtureCreationAtStartup() -> Bool {
    let owner: IOSVaultStorageGate.Owner
    do { owner = try storageGate.reserveOwner() }
    catch { return false }
    do {
      let use = try owner.acquireUse()
      defer { use.close(); owner.close() }
      do { try store.reconcilePendingCreation(); return true }
      catch { use.block(); return false }
    } catch {
      owner.block(); owner.close()
      return false
    }
  }

  #endif

  var sessionTransitions: IOSSessionTransitions {
    IOSSessionTransitions(report: { self.sessions.sessionTransition($0, ticket: $1) })
  }
  /// One per coordinator; the bridge supplies its facts and effects.
  private(set) lazy var lifecycleDriver = IOSLifecycleDriver(
    worker: worker, now: { [now] in UInt64(now() * 1_000) },
    report: { [sessions] in sessions.lifecycleEvent($0, nowMs: $1, facts: $2, arg: $3) })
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
    #if DEBUG
    guard !creationReconciled else { return custody }
    do {
      try store.reconcilePendingCreation()
      creationReconciled = true
    } catch {
      custody.close(released: false)
      throw IOSVaultFailure.storage
    }
    #endif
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

  /// Stage a target namespace under the existing custody root. The old network
  /// and its viewing identity remain selected until the final native commit.
  func switchNetwork(
    _ target: IOSVaultNetwork,
    expectedSelectionSession: IOSWalletSelectionSession,
    current: @escaping () -> Bool,
    diagnostics: IOSPhraseDiagnosticTrace? = nil,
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
    diagnostics?.mark("inventory")
    let scope = NetworkActivation(
      target: target, owner: root, epoch: vault_network_state().epoch,
      selectionSession: expectedSelectionSession, current: current, deadline: now() + IOSProtectedAction.seconds)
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
        func beginTarget() {
          guard self.networkActivation === scope, scope.current(), scope.owner.isCurrent,
                self.now() < scope.deadline else { finish(.failure(.cancelled)); return }
          // LocalAuthentication may finish before the scene's active callback.
          // Keep the original owner/deadline; target custody starts on return.
          if self.lifetime.admissionFailure == .inactive {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(50), execute: beginTarget)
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
          lease: IOSWalletBytes.tokenData(challenge.token), deadline: scope.deadline,
          isCurrent: { [weak self] in
            guard let self else { return false }
            return self.networkActivation === scope && scope.current() && scope.owner.isCurrent &&
              self.now() < scope.deadline
          }, purpose: .networkSwitch)
        authorize(request) { outcome in
          guard self.networkActivation === scope else { return }
          switch outcome {
          case .success: beginTarget()
          case .failure(let failure): finish(.failure(failure))
          }
        }
      }
    }
  }

  private func finishNetworkActivation(_ scope: NetworkActivation, outcome: Result<Void, IOSVaultFailure>,
                                       diagnostics: IOSPhraseDiagnosticTrace?, completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard networkActivation === scope else { return }
    var outcome = outcome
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
        let status = admission.transition { vault_network_switch_commit(token) }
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
    networkActivation = nil
    scope.owner.close()
    lifecycleDriver.answer(lifecycleDriver.send(VAULT_LIFECYCLE_SETTLE)) { _ in completion(outcome) }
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
