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
  // Native queue resources only: Rust may finish close before its queued main
  // callback delivers the OS cleanup continuation. No session authority lives here.
  private let closeCallbackLock = NSLock()
  private var closeCallbackWork = 0
  private var operation: Operation?
  private var phraseDisplay: PhraseDisplay?
  private var cleanupWaiters: [(Result<Void, IOSVaultFailure>) -> Void] = []
  private var inactiveResetAttempted = false
  // Coalesces duplicate OS background callbacks only. Rust's opaque close id
  // owns admission, deadline, currentness and the actual close receipt.
  private var backgroundCloseAttempted = false
  private var retiringPhraseId: String?
  private var retiringPassphraseId: String?
  private var viewingBootstrap: ViewingBootstrapState = .unattempted
  private var networkActivation: NetworkActivation?
  private var selectedReauthorization: SelectedReauthorizationHandler?
  private var selectedVerification: SelectedVerificationHandler?

  // Only the protected request entry points can obtain this view. Never cache it:
  // the coordinator owns the queue and the current operation throughout retirement.
  struct RequestContext {
    fileprivate let owner: IOSVaultCoordinator

    var lifetime: IOSVaultLifetime { owner.lifetime }
    var now: () -> TimeInterval { owner.now }
    var admission: IOSRustAdmission { owner.admission }
    var store: IOSVaultStore { owner.store }
    var sessions: IOSVaultNativeSessions { owner.sessions }
    var worker: DispatchQueue { owner.worker }
    var operation: Operation? { owner.operation }
    var selectedVerification: SelectedVerificationHandler? { owner.selectedVerification }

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
    func displayCompletion(_ completion: @escaping Completion) -> NativeCompletion {
      owner.displayCompletion(completion)
    }
    func notifyCleanupWaiters() { owner.notifyCleanupWaiters() }
    #endif

    func captureCustody() throws -> Custody { try owner.captureCustody() }
    func latchCleanupFault(_ custody: Custody? = nil) { owner.latchCleanupFault(custody) }
    func start(_ operation: Operation) { owner.start(operation) }

    func deliver(_ operation: Operation, _ result: Result<IOSVaultReadResult, IOSVaultFailure>,
                 passphraseAttempt: PassphraseAttempt? = nil) {
      owner.deliver(operation, result, passphraseAttempt: passphraseAttempt)
    }

    func retire(_ operation: Operation, failure: IOSVaultFailure?, invalidateViewing: Bool = false) {
      owner.retire(operation, failure: failure, invalidateViewing: invalidateViewing)
    }

    func protectedCustodyFault(_ intent: Intent, _ failure: IOSVaultFailure) -> Bool {
      owner.protectedCustodyFault(intent, failure)
    }

    func finishPassphraseAttempt(_ operation: Operation, attempt: PassphraseAttempt,
                                 result: Result<Void, IOSVaultFailure>) {
      owner.finishPassphraseAttempt(operation, attempt: attempt, result: result)
    }

    func read(ticket: IOSVaultLifetime.Ticket, intent: IOSVaultReadIntent, custody: Custody,
              admissionTicket: IOSRustAdmission.Ticket, diagnostics: IOSPhraseDiagnosticTrace? = nil,
              protectedStore: IOSVaultStore? = nil, phraseReadAuthorized: (() -> Void)? = nil,
              completion: @escaping NativeCompletion) {
      owner.read(ticket: ticket, intent: intent, custody: custody, admissionTicket: admissionTicket,
                 diagnostics: diagnostics, protectedStore: protectedStore,
                 phraseReadAuthorized: phraseReadAuthorized, completion: completion)
    }
  }

  func contextForRequests(_: RequestAccess) -> RequestContext { RequestContext(owner: self) }
  static func requestStoreAccess(_: RequestAccess) -> StoreAccess { StoreAccess() }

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
    IOSSessionTransitions(report: { self.sessions.sessionTransition($0, nowMs: $1, ticket: $2) }, now: now)
  }
  var isBusy: Bool {
    lifetime.isBusy || hasCloseCallbackWork ||
      sessionTransitions.state().flags & IOSSessionTransitions.Flag.closePending != 0 ||
      networkActivation != nil
  }
  private var hasCloseCallbackWork: Bool {
    closeCallbackLock.lock(); defer { closeCallbackLock.unlock() }
    return closeCallbackWork != 0
  }
  private func retainCloseCallback() {
    closeCallbackLock.lock(); defer { closeCallbackLock.unlock() }
    closeCallbackWork += 1
  }
  private func releaseCloseCallback() {
    closeCallbackLock.lock(); defer { closeCallbackLock.unlock() }
    precondition(closeCallbackWork > 0)
    closeCallbackWork -= 1
  }
  var hasCleanupFault: Bool {
    let state = sessionTransitions.state()
    return lifetime.hasCleanupFault || storageGate.hasCleanupFault || state.status != 0 ||
      state.flags & IOSSessionTransitions.Flag.cleanupFault != 0
  }

  func installSelectedReauthorization(_ handler: @escaping SelectedReauthorizationHandler) {
    precondition(Thread.isMainThread)
    selectedReauthorization = handler
  }

  func installSelectedVerification(_ handler: @escaping SelectedVerificationHandler) {
    precondition(Thread.isMainThread)
    selectedVerification = handler
  }

  private func selectedReauthorizationRequest(
    for intent: IOSVaultReadIntent,
    deadline: TimeInterval?
  ) -> IOSSelectedReauthorizationRequest? {
    func request(_ purpose: IOSSelectedReauthorizationPurpose, _ token: VaultNativeToken,
                 detail: [String: Any]? = nil) -> IOSSelectedReauthorizationRequest? {
      guard withUnsafeBytes(of: token, { $0.contains { $0 != 0 } }) else { return nil }
      return IOSSelectedReauthorizationRequest(
        purpose: purpose, intent: purpose.intent(token: token),
        displayDetail: detail, deadline: deadline)
    }
    let purpose: IOSSelectedReauthorizationPurpose
    let selected: IOSSelectedReauthorizationRequest?
    switch intent {
    case .signingRoundFinish(let owner):
      purpose = .signingRoundFinish
      selected = owner.withToken { request(purpose, $0, detail: owner.pinDisplayDetail) } ?? nil
    case .phrase(let owner):
      purpose = .phrase
      selected = owner.withHandle { request(purpose, $0) } ?? nil
    case .pqAccountQr(let owner):
      purpose = .pqAccountQr
      selected = owner.withValue { request(purpose, $0) } ?? nil
    default: return nil
    }
    return selected ?? IOSSelectedReauthorizationRequest(
      purpose: purpose, intent: Data(), displayDetail: nil, deadline: deadline)
  }

  /// Returns whether this exact phrase read or display is still owned.
  func phrasePresentationIsCurrent(id: String) -> Bool {
    precondition(Thread.isMainThread)
    if let display = phraseDisplay, display.owner.id == id,
       display.custody.isCurrent, lifetime.isCurrent(display.ticket) {
      return true
    }
    guard let operation, case .read(.phrase(let owner)) = operation.intent,
          owner.id == id, operation.custody.isCurrent,
          lifetime.isCurrent(operation.ticket) else { return false }
    return true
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
    operation?.custody.use.block()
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
      selectionSession: expectedSelectionSession, current: current, deadline: now() + 120)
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
          guard begun.status == 0 else { finish(.failure(begun.status == 4 ? .busy : .native)); return }
          scope.clearToken()
          scope.token = begun.token
          if begun.requires_read == 0 { finish(.success(())); return }
          guard observation.state == .locked, let ticket = self.lifetime.reserve(deadline: scope.deadline) else {
            finish(.failure(.busy)); return
          }
          let custody: Custody
          do { custody = Custody(owner: root, use: try root.acquireUse(), ownsRoot: false) }
          catch { self.lifetime.cancel(ticket); finish(.failure(.busy)); return }
          self.read(ticket: ticket, intent: .networkEntry(IOSNativeHandle(begun.token)), custody: custody,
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
        guard challenge.status == 0 else { finish(.failure(challenge.status == 4 ? .busy : .native)); return }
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
              vault_network_state().epoch == scope.sourceEpoch, var token = scope.token,
              let generation = scope.generation else { throw IOSVaultFailure.cancelled }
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
        guard status == 0 else { throw status == 4 ? IOSVaultFailure.busy : IOSVaultFailure.native }
        scope.clearToken()
        viewingBootstrap = .ready
      } catch { outcome = .failure((error as? IOSVaultFailure) ?? .storage) }
    }
    if var token = scope.token {
      defer { withUnsafeMutableBytes(of: &token) { IOSSharedSpendBytes.erase($0) } }
      let status = admission.transition { vault_network_switch_cancel(token) }
      if ![UInt32(0), 2, 6].contains(status) { scope.owner.block(); outcome = .failure(.storage) }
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
    completion(outcome)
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

  func didBecomeActive() {
    precondition(Thread.isMainThread)
    inactiveResetAttempted = false
    backgroundCloseAttempted = false
    lifetime.didBecomeActive()
    if let operation, let result = operation.ready {
      deliver(operation, result, passphraseAttempt: operation.passphraseAttempt)
    }
  }

  func willResignActive(allowIdleReset: Bool = true, preserveAdmittedOperation: Bool) {
    precondition(Thread.isMainThread)
    lifetime.willResignActive(
      preserveAdmittedOperation: preserveAdmittedOperation)
    guard !preserveAdmittedOperation else { return }
    if let display = phraseDisplay {
      retirePhraseDisplay(display, failure: .phraseInterrupted)
    }
    cancelAndResetOwner(
      allowIdleReset: allowIdleReset, closeSelectedContext: false)
  }

  func didEnterBackground(allowIdleReset: Bool = true) {
    precondition(Thread.isMainThread)
    lifetime.didEnterBackground()
    if let display = phraseDisplay { retirePhraseDisplay(display, failure: .phraseInterrupted) }
    cancelAndResetOwner(allowIdleReset: allowIdleReset, closeSelectedContext: true)
  }

  private func cancelAndResetOwner(allowIdleReset: Bool, closeSelectedContext: Bool) {
    let resetOwner = !inactiveResetAttempted
    let closeContext = closeSelectedContext && !backgroundCloseAttempted
    guard resetOwner || closeContext else { return }
    inactiveResetAttempted = true
    if closeContext { backgroundCloseAttempted = true }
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
    if let operation {
      // A public status read is informational and may itself be unavailable.
      // The native close-begin result is the authority for hidden ownership.
      cleanupWaiters.append { _ in finishInterruption() }
      let failure: IOSVaultFailure
      if case .read(.phrase) = operation.intent { failure = .phraseInterrupted }
      else { failure = .cancelled }
      retire(operation, failure: failure)
    }
    else { finishInterruption() }
  }

  func cancel(completion: ((Result<Void, IOSVaultFailure>) -> Void)? = nil) {
    precondition(Thread.isMainThread)
    if let completion { cleanupWaiters.append(completion) }
    if let operation { retire(operation, failure: .cancelled) }
    else { notifyCleanupWaiters() }
  }

  @discardableResult
  private func resetNativeOwner() -> Bool {
    precondition(Thread.isMainThread)
    precondition(!isBusy)
    let custody: Custody
    do { custody = try captureCustody() } catch { return false }
    let released = admission.transition { custody.isCurrent && sessions.reset() }
    if !released { latchCleanupFault() }
    custody.close(released: released)
    return released && !hasCleanupFault
  }

  private func finishPassphraseAttempt(
    _ operation: Operation, attempt: PassphraseAttempt,
    result: Result<Void, IOSVaultFailure>
  ) {
    guard self.operation === operation, operation.passphraseAttempt === attempt else { return }
    attempt.cancel()
    operation.passphraseAttempt = nil
    let callback = attempt.completion
    attempt.completion = nil
    callback?(result)
  }

  func cancelPassphrase(id: String, completion: @escaping (Result<Bool, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard let operation, case .read(.passphrase(let owner)) = operation.intent, owner.id == id else {
      if retiringPassphraseId == id { cleanupWaiters.append { completion($0.map { true }) } }
      else { completion(hasCleanupFault ? .failure(.storage) : .success(false)) }
      return
    }
    cleanupWaiters.append { completion($0.map { true }) }
    retire(operation, failure: .cancelled)
  }

  func walletContext() -> IOSWalletContext? {
    precondition(Thread.isMainThread)
    guard !hasCleanupFault else { return nil }
    let ticket = admission.ticket()
    guard var state = admission.dispatch(ticket, { sessions.passphraseContextStatus() }) else { return nil }
    defer { withUnsafeMutableBytes(of: &state) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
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

  func closePassphraseContext(completion: ((Result<Bool, IOSVaultFailure>) -> Void)?) {
    precondition(Thread.isMainThread)
    guard !hasCleanupFault else { completion?(.failure(.storage)); return }
    if let operation, case .read(.passphrase) = operation.intent {
      cleanupWaiters.append { completion?($0.map { true }) }
      retire(operation, failure: .cancelled)
      return
    }
    guard operation == nil else { completion?(.failure(.busy)); return }
    let transitions = sessionTransitions
    let begun = admission.transition { transitions.call(.closeRequest) }
    guard begun.status == 0, begun.ticket != 0 else {
      _ = transitions.call(.cleanupFailed, ticket: begun.ticket)
      latchCleanupFault()
      completion?(.failure(.storage))
      return
    }
    retainCloseCallback()
    worker.async {
      var result = transitions.call(.closeStep, ticket: begun.ticket)
      while result.status == 4 {
        Thread.sleep(forTimeInterval: 0.01)
        result = transitions.call(.closeStep, ticket: begun.ticket)
      }
      let terminal = result
      DispatchQueue.main.async {
        self.releaseCloseCallback()
        // Re-read the exact terminal receipt after the queue hop. A successor
        // selection must never receive this retired caller's completion.
        let current = terminal.status == 0
          ? transitions.call(.closeStep, ticket: begun.ticket) : terminal
        switch current.status {
        case 0: completion?(.success(current.changed != 0))
        case 15: completion?(.failure(.cancelled))
        default:
          _ = transitions.call(.cleanupFailed, ticket: begun.ticket)
          self.latchCleanupFault()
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
    guard let operation, case .read(.phrase(let owner)) = operation.intent,
          owner.id == id, operation.custody.isCurrent,
          lifetime.isCurrent(operation.ticket), let read = operation.phraseRead else { return false }
    operation.phraseRead = nil
    operation.cancelPhraseRead = nil
    read()
    return true
  }

  func closePhrase(id: String, completion: @escaping (Result<Bool, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    if let display = phraseDisplay, display.owner.id == id {
      cleanupWaiters.append { completion($0.map { true }) }
      retirePhraseDisplay(display, failure: nil)
    } else if let operation, case .read(.phrase(let owner)) = operation.intent, owner.id == id {
      cleanupWaiters.append { completion($0.map { true }) }
      retire(operation, failure: .cancelled)
    } else if retiringPhraseId == id {
      cleanupWaiters.append { completion($0.map { true }) }
    } else { completion(hasCleanupFault ? .failure(.storage) : .success(false)) }
  }

  private func retirePhraseDisplay(_ display: PhraseDisplay, failure: IOSVaultFailure?) {
    guard phraseDisplay === display else { return }
    lifetime.beginCleanup(display.ticket)
    phraseDisplay = nil
    retiringPhraseId = display.owner.id
    if let failure { display.owner.conceal(failure) }
    display.words.close()
    worker.async {
      let released = display.owner.withHandle {
        [UInt32(0), 2, 5].contains(self.sessions.cancelHandle($0))
      } ?? false
      display.owner.close()
      DispatchQueue.main.async {
        self.lifetime.finishCleanup(released: released)
        display.custody.close(released: released && !self.hasCleanupFault)
        if self.retiringPhraseId == display.owner.id { self.retiringPhraseId = nil }
        self.notifyCleanupWaiters()
      }
    }
  }

  func discardResponse(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard let operation, operation.delivered, operation.response != nil else {
      completion(.failure(.cancelled)); return
    }
    cleanupWaiters.append(completion)
    retire(operation, failure: nil)
  }

  private func read(ticket: IOSVaultLifetime.Ticket, intent: IOSVaultReadIntent, custody: Custody,
                    admissionTicket: IOSRustAdmission.Ticket,
                    diagnostics: IOSPhraseDiagnosticTrace? = nil,
                    protectedStore: IOSVaultStore? = nil,
                    phraseReadAuthorized: (() -> Void)? = nil,
                    completion: @escaping NativeCompletion) {
    let operation = Operation(
      ticket: ticket, intent: .read(intent), custody: custody,
      diagnostics: diagnostics, completion: completion)
    start(operation)
    let capturedStore = protectedStore ?? store
    let dispatchRead: (Data, Data) -> Void = { authorizationIntent, authorizationGrant in
      if !authorizationGrant.isEmpty {
        operation.selectedGrantCleanupPending = true
      }
      self.worker.async {
        let result = capturedStore.useProtected(intent: intent,
          admission: self.admission, admissionTicket: admissionTicket,
          isCurrent: { self.lifetime.isCurrent(ticket) && custody.isCurrent },
          now: self.now,
          diagnostics: diagnostics, authorizationIntent: authorizationIntent,
          authorizationGrant: authorizationGrant)
        let grantReleased = authorizationGrant.isEmpty || self.releaseSelectedGrant(
          authorizationGrant, allowConsumed: true)
        #if DEBUG
        if case .addressVerify = intent { self.beforeAddressDelivery?() }
        #endif
        DispatchQueue.main.async {
          self.finishSelectedRead(
            operation, result: result, grantReleased: grantReleased)
        }
      }
    }
    guard let request = selectedReauthorizationRequest(for: intent, deadline: ticket.deadline) else {
      dispatchRead(Data(), Data())
      return
    }
    guard request.intent.count == 33, let selectedReauthorization else {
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
              self.finishTerminalSelectedReauthorization(operation, result: .success(grant)); return
            }
            // Keep the unconsumed grant under this operation's cancellation
            // and original deadline, without blocking the serial worker.
            operation.phraseRead = { dispatchRead(request.intent, grant) }
            operation.cancelPhraseRead = { [weak self, weak operation] in
              guard let self, let operation else { return }
              self.finishTerminalSelectedReauthorization(operation, result: .success(grant))
            }
            phraseReadAuthorized()
          } else { dispatchRead(request.intent, grant) }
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
      try store.multiWallet.releasePending(grant)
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
    worker.async {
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
    _ operation: Operation,
    result: Result<Data, IOSVaultFailure>
  ) {
    switch result {
    case .failure(let failure):
      if failure == .storage { latchCleanupFault(operation.custody) }
      retire(operation, failure: failure.isBiometricPolicyChange ? failure :
        (lifetime.currentFailure(operation.ticket) ?? .cancelled))
    case .success(let grant):
      guard grant.count == 32, grant.contains(where: { $0 != 0 }) else {
        latchCleanupFault(operation.custody)
        retire(operation, failure: .storage)
        return
      }
      operation.selectedGrantCleanupPending = true
      operation.timer?.cancel()
      worker.async {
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
              ? (deferred?.failure ?? self.lifetime.currentFailure(operation.ticket) ?? .cancelled)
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
    guard self.operation === operation else {
      (try? result.get())?.closePresentation(StoreAccess())
      if !grantReleased { latchCleanupFault() }
      return
    }
    if !grantReleased { latchCleanupFault(operation.custody) }
    if let deferred = operation.deferredRetirement {
      operation.deferredRetirement = nil
      (try? result.get())?.closePresentation(StoreAccess())
      retire(
        operation,
        failure: grantReleased ? deferred.failure : .storage,
        invalidateViewing: deferred.invalidateViewing)
      return
    }
    let delivered = grantReleased ? result : .failure(IOSVaultFailure.storage)
    if !grantReleased { (try? result.get())?.closePresentation(StoreAccess()) }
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
    guard self.operation === operation else { return }
    let released = admission.transition { rollbackSelectedAuthorization(intent) }
    if !released { latchCleanupFault(operation.custody) }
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
      return owner.rollback(sessions.rollbackRound)
    default:
      return true
    }
  }

  private func start(_ operation: Operation) {
    self.operation = operation
    guard let deadline = operation.ticket.deadline else { return }
    let timer = DispatchWorkItem { [weak self, weak operation] in
      guard let self, let operation, self.operation === operation else { return }
      self.retire(operation, failure: .expired)
    }
    operation.timer = timer
    DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline - now()), execute: timer)
  }

  private func deliver(
    _ operation: Operation, _ result: Result<IOSVaultReadResult, IOSVaultFailure>,
    passphraseAttempt: PassphraseAttempt? = nil
  ) {
    precondition(Thread.isMainThread)
    guard self.operation === operation, !operation.delivered else { return }
    if case .read(.passphrase) = operation.intent {
      guard let current = operation.passphraseAttempt, current === passphraseAttempt else { return }
      guard current.isCurrent(now: now) else {
        retire(operation, failure: .expired)
        return
      }
    }
    guard operation.custody.isCurrent else { retire(operation, failure: .cancelled); return }
    if let failure = lifetime.currentFailure(operation.ticket) { retire(operation, failure: failure); return }
    // Secret results publish only while the exact operation remains active.
    guard lifetime.commitIfActive(operation.ticket, { true }) == true else { return }
    switch result {
    case .failure(let failure):
      operation.diagnostics?.fail(failure.diagnosticReason)
      if case .read(.passphrase(let owner)) = operation.intent,
         owner.canRetryAuthentication,
         [.cancelled, .denied, .unavailable].contains(failure) {
        operation.ready = nil
        if let attempt = operation.passphraseAttempt {
          finishPassphraseAttempt(operation, attempt: attempt, result: .failure(failure))
        }
        return
      }
      let invalidateViewing = protectedCustodyFault(operation.intent, failure)
      if invalidateViewing { viewingBootstrap = .invalidated }
      if case .read(.viewingInstall) = operation.intent {
        viewingBootstrap = [.cancelled, .denied, .expired].contains(failure)
          ? .retryRequired(failure) : .invalidated
      }
      if failure == .storage { latchCleanupFault() }
      retire(operation, failure: failure, invalidateViewing: invalidateViewing)
    case .success(.viewingPrepared(let owner, let observation)):
      // Rust has consumed and erased its seed copy. End the protected read and
      // release the platform custody owner before publishing the process view.
      self.operation = nil
      operation.ready = nil
      operation.timer?.cancel()
      lifetime.beginCleanup(operation.ticket)
      operation.custody.close(released: !hasCleanupFault)
      operation.diagnostics?.mark("viewing-install")
      let committed = admission.transition {
        owner.commit { sessions.viewingInstallCommit($0) }
      }
      lifetime.finishCleanup(released: committed)
      viewingBootstrap = committed ? .ready : .invalidated
      if !committed {
        operation.diagnostics?.fail(IOSVaultFailure.storage.diagnosticReason)
        latchCleanupFault()
      }
      let callback = operation.completion
      operation.completion = nil
      callback?(committed ? .success(.inventory(observation)) : .failure(.storage))
      notifyCleanupWaiters()
    case .success(.creationViewingPrepared(let owner)):
      self.operation = nil
      operation.ready = nil
      operation.timer?.cancel()
      lifetime.beginCleanup(operation.ticket)
      operation.custody.close(released: !hasCleanupFault)
      let committed = admission.transition {
        owner.commit { sessions.viewingInstallCommit($0) }
      }
      lifetime.finishCleanup(released: committed)
      viewingBootstrap = committed ? .ready : .invalidated
      if !committed { latchCleanupFault() }
      let callback = operation.completion
      operation.completion = nil
      callback?(committed ? .success(.created) : .failure(.storage))
      notifyCleanupWaiters()
    case .success(.passphrasePrepared(let owner)):
      // The protected query's autorelease scope and borrowed CFData have ended.
      // Release platform custody before publishing the selected process view.
      self.operation = nil
      operation.ready = nil
      operation.timer?.cancel()
      operation.passphraseAttempt?.cancel()
      operation.passphraseAttempt?.completion = nil
      operation.passphraseAttempt = nil
      lifetime.beginCleanup(operation.ticket)
      operation.custody.close(released: !hasCleanupFault)
      let committed = admission.transition {
        owner.commit { sessions.commitPassphraseContext($0) }
      }
      lifetime.finishCleanup(released: committed)
      if !committed { latchCleanupFault() }
      let callback = operation.completion
      operation.completion = nil
      callback?(committed ? .success(.passphraseOpened) : .failure(.storage))
      notifyCleanupWaiters()
    case .success(.phrase(let words)):
      guard case .read(.phrase(let owner)) = operation.intent,
            let displayTicket = lifetime.transferToUntimed(operation.ticket) else {
        words.close()
        retire(operation, failure: .cancelled)
        return
      }
      self.operation = nil
      operation.ready = nil
      operation.timer?.cancel()
      let callback = operation.completion
      operation.completion = nil
      phraseDisplay = PhraseDisplay(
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
        if case .read(let intent) = operation.intent { intent.closeHandle(StoreAccess()) }
        self.operation = nil
        lifetime.cancel(operation.ticket)
        operation.timer?.cancel()
        operation.custody.close(released: !hasCleanupFault)
      } else {
        operation.delivered = true
        operation.response = response
      }
      callback?(.success(response))
    }
  }

  private func protectedCustodyFault(_ intent: Intent, _ failure: IOSVaultFailure) -> Bool {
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
    return [.custodyMissing, .custodyCorrupt, .networkMismatch].contains(failure)
  }

  private func retire(
    _ operation: Operation,
    failure: IOSVaultFailure?,
    invalidateViewing: Bool = false
  ) {
    guard self.operation === operation else { return }
    if let cancel = operation.cancelPhraseRead {
      operation.phraseRead = nil; operation.cancelPhraseRead = nil
      operation.deferredRetirement = (failure, invalidateViewing)
      cancel()
      return
    }
    if operation.selectedGrantCleanupPending || operation.accountAuthorizationPending {
      if operation.accountAuthorizationPending { lifetime.cancel(operation.ticket) }
      if let deferred = operation.deferredRetirement {
        operation.deferredRetirement = (
          failure: deferred.failure ?? failure,
          invalidateViewing: deferred.invalidateViewing || invalidateViewing)
      } else {
        operation.deferredRetirement = (failure, invalidateViewing)
      }
      operation.timer?.cancel()
      return
    }
    if let failure { operation.diagnostics?.fail(failure.diagnosticReason) }
    if case .read(.viewingInstall) = operation.intent {
      let outcome = failure ?? .cancelled
      viewingBootstrap = [.cancelled, .denied, .expired].contains(outcome)
        ? .retryRequired(outcome) : .invalidated
    }
    lifetime.beginCleanup(operation.ticket)
    if case .read(let intent) = operation.intent { intent.closeHandle(StoreAccess()) }
    self.operation = nil
    operation.timer?.cancel()
    operation.passphraseAttempt?.cancel()
    operation.passphraseAttempt?.completion = nil
    operation.passphraseAttempt = nil
    if case .read(.phrase(let owner)) = operation.intent {
      retiringPhraseId = owner.id
      owner.conceal(failure ?? .cancelled)
    }
    if case .read(.passphrase(let owner)) = operation.intent { retiringPassphraseId = owner.id }
    operation.response?.closePresentation(StoreAccess())
    operation.response = nil
    if case .success(let ready)? = operation.ready { ready.closePresentation(StoreAccess()) }
    operation.ready = nil
    let released = admission.transition { releaseNative(operation.intent) }
    // A fresh custody fault invalidates the process view only after the exact
    // request/install owner has been retired. Invalidating first can collide
    // with that live native owner and turn a classified custody fault into an
    // unrelated cleanup failure.
    let viewingReleased = !invalidateViewing || (released && admission.transition {
      sessions.viewingInvalidate() == 0
    })
    if invalidateViewing, released, !viewingReleased { latchCleanupFault(operation.custody) }
    let callback = operation.completion
    operation.completion = nil
    // Never wait for the C-ABI confirmation lock on the lifecycle/main thread.
    // The serial worker erases borrowed answers after in-flight derivation.
    worker.async {
      if case .create(_, let answers, _) = operation.intent { answers.erase() }
      let rollbackReleased = true
      if case .read(.signingRoundFinish(let owner)) = operation.intent {
        owner.close()
      }
      if case .read(.addressVerify(let input)) = operation.intent { input.close() }
      if case .read(.phrase(let owner)) = operation.intent { owner.close() }
      if case .read(.viewingInstall(let owner)) = operation.intent {
        _ = owner.cancel()
      }
      let exactReleased: Bool
      if case .exportAccount(let owner) = operation.intent { exactReleased = owner.close() }
      else if case .read(.passphrase(let owner)) = operation.intent { exactReleased = owner.cancel() }
      else { exactReleased = true }
      let verifiedRelease = exactReleased && released && rollbackReleased && viewingReleased
      DispatchQueue.main.async {
        self.lifetime.finishCleanup(released: verifiedRelease)
        operation.custody.close(released: verifiedRelease && !self.hasCleanupFault)
        if case .read(.phrase(let owner)) = operation.intent, self.retiringPhraseId == owner.id { self.retiringPhraseId = nil }
        if case .read(.passphrase(let owner)) = operation.intent, self.retiringPassphraseId == owner.id {
          self.retiringPassphraseId = nil
        }
        self.notifyCleanupWaiters()
        if let failure {
          callback?(.failure(self.hasCleanupFault ? .storage : failure))
        }
      }
    }
  }

  private func releaseNative(_ intent: Intent) -> Bool {
    switch intent {
    case .inspect: return true
    case .create(let token, _, let viewing):
      _ = sessions.abortDraft(token)
      return viewing.cancel()
    case .read(.signingRoundReview):
      return true
    case .read(.signingRoundFinish(let owner)):
      owner.close(); return true
    case .read(.phrase(let owner)):
      return owner.withHandle { [UInt32(0), 2, 5].contains(sessions.cancelHandle($0)) } ?? false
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
      return input.withToken { [UInt32(0), 2, 5].contains(sessions.cancelHandle($0)) } ?? false
    }
  }

  private func displayCompletion(_ completion: @escaping Completion) -> NativeCompletion {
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
        self.latchCleanupFault()
        completion(.failure(.storage))
      }
    }
  }

  private func notifyCleanupWaiters() {
    if isBusy || cleanupWaiters.isEmpty { return }
    let callbacks = cleanupWaiters
    cleanupWaiters.removeAll()
    let result: Result<Void, IOSVaultFailure> = hasCleanupFault ? .failure(.storage) : .success(())
    callbacks.forEach { $0(result) }
  }
}
