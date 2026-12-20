import Foundation
import UIKit

protocol IOSRecoveryCommitter {
  func beginSetup(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void)
  func cancelSetup(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void)
  func resumeSetupCredential() throws
  func returnToSetupChoice() -> Bool
  func rewindCredentialConfirmation() -> Bool
  func protectRecovery(token: VaultNativeToken, answers: UnsafeRawBufferPointer, deadline: TimeInterval,
                       completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) -> Bool
  func completeRestoredDraft(token: VaultNativeToken,
                             deadline: TimeInterval,
                             completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) -> Bool
  func cancelRecovery(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void)
}

extension IOSRecoveryCommitter {
  func beginSetup(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    completion(.success(()))
  }

  func cancelSetup(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    completion(.success(()))
  }

  func resumeSetupCredential() throws { throw IOSVaultFailure.invalidInput }
  func returnToSetupChoice() -> Bool { false }
  func rewindCredentialConfirmation() -> Bool { false }
}

/// Credentials are checked before recovery entry. Duplicate credentials can be
/// retried during setup; every terminal result drains the same exact owner.
/// A checked authorization stages the draft once, with durable readback before
/// success and exact draft cleanup on every unsuccessful terminal result.
final class IOSMultiWalletRecoveryCommitter: IOSRecoveryCommitter {
  private final class Lifetime {
    private let lock = NSLock()
    private var current = true
    func revoke() { lock.lock(); current = false; lock.unlock() }
    var isCurrent: Bool { lock.lock(); defer { lock.unlock() }; return current }
  }

  private let store: IOSMultiWalletStore?
  private let authorizeSetup: ((IOSWalletCredentialMethod, @escaping (Result<Data, IOSVaultFailure>) -> Void) -> Void)?
  private let commitAuthorized: (Data, IOSVaultAnswers, VaultNativeToken,
    IOSVaultBiometrics.PendingEnrollment?, @escaping () -> Bool) throws -> IOSWalletAttemptResult
  private var setupReady: ((Result<Void, IOSVaultFailure>) -> Void)?
  private var authorization: Data?
  private let storageOwner: IOSVaultStorageGate.Owner
  private let worker: DispatchQueue
  private let prepareStore: () throws -> Void
  private let cleanupLock: (Data?) throws -> Void
  private let abortDraft: (VaultNativeToken) -> UInt32
  private let retireBiometricEnrollment: (IOSWalletCredentialIdentity) throws -> Void
  private let lifetime = Lifetime()
  private var use: IOSVaultStorageGate.Use?
  private var proof: IOSVaultAnswers?
  private var token: IOSNativeHandle<VaultNativeToken>?
  private var consumed = false
  private var firstPIN: IOSWalletPIN?
  private var terminal: ((Result<Void, IOSVaultFailure>) -> Void)?
  private var cleanupWaiters: [(Result<Void, IOSVaultFailure>) -> Void] = []
  private var started = false
  private var running = false
  private var closed = false
  private var cleanupResult: Result<Void, IOSVaultFailure>?
  private var deferredPINFailure: IOSVaultFailure?
  private var pendingBiometricEnrollment: IOSVaultBiometrics.PendingEnrollment?
  private var stagedBiometricIdentity: IOSWalletCredentialIdentity?
  private var setupWantsBiometrics = false
  private var setupMethod: IOSWalletCredentialMethod = .pin
  private var setupMethodBack: (() -> Void)?
  private var setupAttemptGeneration: UInt64 = 0
  private var waitingOnRustSetup = false

  #if DEBUG
  var testPrepareBiometricEnrollment: ((
    @escaping () -> Bool,
    @escaping (Result<IOSVaultBiometrics.PendingEnrollment, IOSVaultFailure>) -> Void
  ) -> Void)?
  #endif

  init(
    store: IOSMultiWalletStore,
    storageOwner: IOSVaultStorageGate.Owner,
    worker: DispatchQueue,
    preserveLockedAddition: Bool = false,
    authorizeSetup: ((IOSWalletCredentialMethod, @escaping (Result<Data, IOSVaultFailure>) -> Void) -> Void)? = nil
  ) {
    self.store = store
    self.authorizeSetup = authorizeSetup
    commitAuthorized = { authorization, proof, token, enrollment, current in
      try store.commitAuthorizedDraft(
        authorization: authorization, draftToken: token, answers: proof,
        metadata: proof.additionMetadata, biometricEnrollment: enrollment,
        current: current)
    }
    self.storageOwner = storageOwner
    self.worker = worker
    prepareStore = store.prepareEmptyStoreForRecoveryEntry
    cleanupLock = { authorization in
      if preserveLockedAddition {
        if let authorization { try store.release(authorization) }
      } else { try store.lockUntilSettled() }
    }
    abortDraft = vault_custody_abort
    retireBiometricEnrollment = { try IOSVaultBiometrics.shared.retire($0) }
  }

  func beginSetup(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard setupReady == nil, !started, !closed, use == nil else {
      completion(.failure(.cancelled)); return
    }
    setupReady = completion
    do { use = try storageOwner.acquireUse() }
    catch { finish(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    if let authorizeSetup {
      runRustSetupAuthorization(authorizeSetup)
    } else {
      finish(.failure(.unavailable))
    }
  }

  private func runRustSetupAuthorization(
    _ authorizeSetup: (IOSWalletCredentialMethod, @escaping (Result<Data, IOSVaultFailure>) -> Void) -> Void
  ) {
    setupAttemptGeneration &+= 1
    let attempt = setupAttemptGeneration
    running = true
    waitingOnRustSetup = true
    authorizeSetup(setupMethod) { [weak self] result in
      DispatchQueue.main.async {
        guard let self, self.setupAttemptGeneration == attempt else { return }
        self.waitingOnRustSetup = false
        self.running = false
        switch result {
        case .success(let grant):
          self.authorization = grant.isEmpty ? nil : grant
          guard self.lifetime.isCurrent, self.use?.isCurrent == true else {
            self.finish(.failure(self.deferredPINFailure ?? .cancelled)); return
          }
          guard (grant.isEmpty || (grant.count == 32 && grant.contains(where: { $0 != 0 }))),
                let ready = self.setupReady else {
            self.finish(.failure(.storage)); return
          }
          if self.setupWantsBiometrics { self.prepareSetupBiometrics(ready: ready) }
          else { self.finishBiometricChoice(ready: ready) }
        case .failure(let failure):
          guard self.lifetime.isCurrent, self.use?.isCurrent == true else {
            self.finish(.failure(self.deferredPINFailure ?? failure)); return
          }
          self.finish(.failure(failure))
        }
      }
    }
  }

  func chooseSetupCredential(_ method: IOSWalletCredentialMethod, useBiometrics: Bool,
                             back: @escaping () -> Void) throws {
    precondition(Thread.isMainThread)
    guard !closed, !running, !started, authorization == nil,
          lifetime.isCurrent else { throw IOSVaultFailure.busy }
    setupMethod = method
    setupWantsBiometrics = useBiometrics
    setupMethodBack = back
  }

  func resumeSetupCredential() throws {
    precondition(Thread.isMainThread)
    guard setupReady != nil, use?.isCurrent == true,
          !running, !closed, lifetime.isCurrent else { throw IOSVaultFailure.cancelled }
    if let authorizeSetup {
      runRustSetupAuthorization(authorizeSetup)
    } else {
      throw IOSVaultFailure.unavailable
    }
  }

  @discardableResult
  func returnToSetupChoice() -> Bool {
    precondition(Thread.isMainThread)
    guard !closed, !started, authorization == nil,
          setupReady != nil, lifetime.isCurrent, use?.isCurrent == true,
          let setupMethodBack else { return false }
    if running && authorizeSetup == nil { return false }
    setupAttemptGeneration &+= 1
    waitingOnRustSetup = false
    running = false
    firstPIN?.erase(); firstPIN = nil
    setupMethodBack()
    return true
  }

  func rewindCredentialConfirmation() -> Bool {
    precondition(Thread.isMainThread)
    guard !closed, !started, authorization == nil,
          setupReady != nil, lifetime.isCurrent, use?.isCurrent == true,
          authorizeSetup != nil else { return false }
    setupAttemptGeneration &+= 1
    waitingOnRustSetup = false
    running = false
    firstPIN?.erase(); firstPIN = nil
    return true
  }

  func protectRecovery(
    token: VaultNativeToken,
    answers: UnsafeRawBufferPointer,
    deadline: TimeInterval,
    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) -> Bool {
    guard let proof = IOSVaultAnswers(answers) else { completion(.failure(.corrupt)); return false }
    return begin(token: token, proof: proof, deadline: deadline, completion: completion)
  }

  func completeRestoredDraft(
    token: VaultNativeToken,
    deadline: TimeInterval,
    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) -> Bool {
    begin(token: token, proof: .restoredDraft(),
          deadline: deadline, completion: completion)
  }

  /// Rust setup flow drives `VAULT_SETUP_WORK_SAVE_*` when it owns the grant.
  var rustOwnsSaveGrant: Bool { authorization == nil && authorizeSetup != nil }
  var currentBiometricEnrollment: IOSVaultBiometrics.PendingEnrollment? { pendingBiometricEnrollment }

  func executeRustSetupWork(
    work: UInt32,
    input: Data,
    answers: IOSVaultAnswers?,
    completion: @escaping (UInt32, Data) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard let store else { completion(VAULT_SETUP_WORK_RESULT_FAILED, Data()); return }
    let enrollment = pendingBiometricEnrollment
    let effectiveAnswers = answers ?? .restoredDraft()
    let isCurrent = { [weak self] in
      guard let self else { return false }
      return !self.closed && self.lifetime.isCurrent && self.use?.isCurrent == true
    }
    worker.async {
      var workInput = input
      defer { if !workInput.isEmpty { workInput.resetBytes(in: workInput.startIndex..<workInput.endIndex) } }
      let result = store.executeSetupSaveWork(
        work: work, input: workInput, answers: effectiveAnswers,
        biometricEnrollment: enrollment, current: isCurrent)
      DispatchQueue.main.async {
        if work == VAULT_SETUP_WORK_BIOMETRIC_BIND && result.status == VAULT_SETUP_WORK_RESULT_OK {
          self.pendingBiometricEnrollment = nil
        }
        if work == VAULT_SETUP_WORK_SAVE_ACK && result.status == VAULT_SETUP_WORK_RESULT_OK {
          self.consumed = true
        }
        completion(result.status, result.bytes)
      }
    }
  }

  private func begin(
    token: VaultNativeToken,
    proof: IOSVaultAnswers,
    deadline: TimeInterval,
    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) -> Bool {
    precondition(Thread.isMainThread)
    guard !started, !closed, deadline.isFinite, deadline > IOSMonotonicClock.now() else {
      proof.erase(); completion(.failure(.expired)); return false
    }
    if authorization == nil, authorizeSetup != nil {
      // Rust `setup_flow.rs` already owns the 32-byte grant and drives `SAVE_*`.
      started = true
      self.proof = proof
      self.token = IOSNativeHandle(token)
      terminal = completion
      return true
    }
    guard let authorization, use?.isCurrent == true, lifetime.isCurrent else {
      proof.erase(); completion(.failure(.cancelled)); return false
    }
    started = true
    self.proof = proof
    let draft = IOSNativeHandle(token)
    self.token = draft
    terminal = completion
    running = true
    worker.async { [commitAuthorized] in
      let result: Result<Void, IOSVaultFailure>
      do {
        let value = try commitAuthorized(
          authorization, proof, draft.value, self.pendingBiometricEnrollment
        ) {
          self.lifetime.isCurrent && self.use?.isCurrent == true &&
            IOSMonotonicClock.now() < deadline
        }
        if value.outcome == .ok {
          self.stagedBiometricIdentity = value.credentialIdentity
          result = .success(())
        } else {
          result = .failure(IOSMultiWalletStore.failure(for: value.outcome))
        }
      } catch IOSWalletDraftAdditionError.retryablePrecommitStorage {
        result = .failure(.unavailable)
      } catch {
        result = .failure((error as? IOSVaultFailure) ?? .storage)
      }
      DispatchQueue.main.async {
        self.running = false
        if case .success = result { self.consumed = true }
        self.finish(result)
      }
    }
    return true
  }

  private func prepareSetupBiometrics(
    ready: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) {
    guard authorizeSetup != nil, lifetime.isCurrent, !closed else {
      finish(.failure(.cancelled)); return
    }
    // Enrollment is accepted native work. Revocation invalidates its context,
    // but cleanup must still join the OS reply before releasing this owner.
    running = true
    let current = { self.lifetime.isCurrent && !self.closed }
    let completion: (Result<IOSVaultBiometrics.PendingEnrollment, IOSVaultFailure>) -> Void = { result in
      DispatchQueue.main.async {
        guard self.lifetime.isCurrent, self.use?.isCurrent == true, !self.closed else {
          self.running = false
          self.finish(.failure(self.deferredPINFailure ?? .cancelled)); return
        }
        switch result {
        case .success(let enrollment):
          self.pendingBiometricEnrollment = enrollment
          self.finishBiometricChoice(ready: ready)
        case .failure(.cancelled), .failure(.unavailable):
          self.setupWantsBiometrics = false
          self.finishBiometricChoice(ready: ready)
        case .failure(let failure):
          self.running = false
          self.finish(.failure(failure))
        }
      }
    }
    do {
      guard current(), self.use?.isCurrent == true else { throw IOSVaultFailure.cancelled }
      #if DEBUG
      if let prepare = self.testPrepareBiometricEnrollment {
        prepare(current, completion)
        return
      }
      #endif
      IOSVaultBiometrics.shared.prepareEnrollment(current: current, completion: completion)
    } catch {
      running = false
      finish(.failure((error as? IOSVaultFailure) ?? .cancelled))
    }
  }

  private func finishBiometricChoice(
    ready: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) {
    guard authorizeSetup != nil, lifetime.isCurrent, !closed else {
      running = false
      finish(.failure(.cancelled)); return
    }
    running = false
    setupReady = nil
    ready(.success(()))
  }

  private func deferPINFailureOrFinish(_ failure: IOSVaultFailure) {
    precondition(Thread.isMainThread)
    guard running else { finish(.failure(failure)); return }
    deferredPINFailure = failure
    lifetime.revoke()
  }

  func cancelSetup(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    cancelRecovery(completion: completion)
  }

  func cancelRecovery(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    if let cleanupResult { completion(cleanupResult); return }
    cleanupWaiters.append(completion)
    if closed { return }
    lifetime.revoke()
    if !running || waitingOnRustSetup {
      setupAttemptGeneration &+= 1
      waitingOnRustSetup = false
      running = false
      finish(.failure(.cancelled))
    }
  }

  private func finish(_ result: Result<Void, IOSVaultFailure>) {
    precondition(Thread.isMainThread)
    guard !closed else { return }
    closed = true
    lifetime.revoke()
    setupMethodBack = nil
    firstPIN?.erase(); firstPIN = nil
    proof?.erase()
    let draft = token
    token = nil
    let consumed = consumed
    let stagedBiometricIdentity = stagedBiometricIdentity
    self.stagedBiometricIdentity = nil
    pendingBiometricEnrollment = nil
    let use = use
    self.use = nil
    let authorization = authorization
    self.authorization = nil
    let callback = terminal ?? setupReady
    terminal = nil
    setupReady = nil
    worker.async { [self, cleanupLock, abortDraft] in
      var cleanupOK = true
      if !consumed, let draft {
        let status = abortDraft(draft.value)
        cleanupOK = VaultNativeStatusTable.recoveryCancelStatuses.contains(status)
      }
      if case .failure = result, !consumed {
        do { try cleanupLock(authorization) } catch { cleanupOK = false }
        if let stagedBiometricIdentity {
          do { try retireBiometricEnrollment(stagedBiometricIdentity) }
          catch { cleanupOK = false }
        }
      }
      draft?.close()
      DispatchQueue.main.async {
        let storageFailed: Bool
        if case .failure(.storage) = result { storageFailed = true }
        else { storageFailed = !cleanupOK }
        if storageFailed { use?.block() }
        use?.close()
        let final: Result<Void, IOSVaultFailure> = storageFailed ? .failure(.storage) : result
        let cleanupResult: Result<Void, IOSVaultFailure> = storageFailed
          ? .failure(.storage) : .success(())
        self.cleanupResult = cleanupResult
        let waiters = self.cleanupWaiters
        self.cleanupWaiters.removeAll()
        callback?(final)
        waiters.forEach { $0(cleanupResult) }
      }
    }
  }
}

/// Records accepted native ownership before any synchronous rejection callback
/// can close the editor. Rejected recovery cannot cancel another vault read.
final class IOSRecoverySubmission {
  private static let workBudget = IOSProtectedAction.setupSeconds
  private let session: IOSRecoverySession
  private let committer: IOSRecoveryCommitter
  private let now: () -> TimeInterval
  private var ownsCustody = false
  private var acceptedWork = false
  private(set) var completedPublication = false
  private var closing = false
  private var delivered = false
  private var closed: Result<Void, IOSVaultFailure>?
  private var closeWaiters: [(Result<Void, IOSVaultFailure>) -> Void] = []

  init(session: IOSRecoverySession, committer: IOSRecoveryCommitter,
       now: @escaping () -> TimeInterval = IOSMonotonicClock.now) {
    self.session = session
    self.committer = committer
    self.now = now
  }

  var ownsAcceptedWork: Bool { ownsCustody && !closing && !delivered }

  func submit(accepted onAcceptedWork: (() -> Void)? = nil,
              completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) throws {
    guard !closing, !delivered, !ownsCustody else { throw IOSVaultFailure.cancelled }
    var admissionKnown = false
    var early: Result<Void, IOSVaultFailure>?
    func deliver(_ result: Result<Void, IOSVaultFailure>) {
      guard !delivered else { return }
      delivered = true
      ownsCustody = false
      if acceptedWork, case .success = result { completedPublication = true }
      // Cancellation still joins the accepted worker. Preserve its actual
      // publication receipt for the closing controller instead of discarding it.
      guard !closing else { return }
      completion(result)
    }
    func callback(_ result: Result<Void, IOSVaultFailure>) {
      if admissionKnown { deliver(result) } else { early = result }
    }
    let workDeadline = now() + Self.workBudget
    let accepted = try session.commit(confirmed: { token, answers in
      committer.protectRecovery(token: token, answers: answers, deadline: workDeadline) { result in
        callback(result)
      }
    }, restored: { token in
      committer.completeRestoredDraft(
        token: token,
        deadline: workDeadline, completion: callback)
    })
    ownsCustody = accepted
    acceptedWork = accepted
    admissionKnown = true
    if accepted { onAcceptedWork?() }
    if let early { deliver(early) }
  }

  func cancel(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    if let closed { completion(closed); return }
    closeWaiters.append(completion)
    guard !closing else { return }
    closing = true
    if ownsCustody {
      ownsCustody = false
      committer.cancelRecovery { self.finishClose($0) }
    } else {
      // Retire the draft first. Setup retirement calls Lock, which may
      // invalidate its token before the native session can abort it.
      session.close()
      committer.cancelSetup { self.finishClose($0) }
    }
  }

  private func finishClose(_ cleanup: Result<Void, IOSVaultFailure>) {
    let erased = session.close()
    let result: Result<Void, IOSVaultFailure>
    if case .success = cleanup, case .success = erased { result = .success(()) }
    else { result = .failure(.storage) }
    closed = result
    let callbacks = closeWaiters
    closeWaiters.removeAll()
    callbacks.forEach { $0(result) }
  }
}
