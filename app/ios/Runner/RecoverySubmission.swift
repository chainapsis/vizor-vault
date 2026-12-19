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
  typealias PINPresenter = (
    IOSWalletPINPurpose,
    IOSWalletPINFeedback,
    IOSWalletCredentialMethod,
    @escaping IOSCredentialPrompt.Completion
  ) throws -> IOSCredentialPrompt

  private final class Lifetime {
    private let lock = NSLock()
    private var current = true
    func revoke() { lock.lock(); current = false; lock.unlock() }
    var isCurrent: Bool { lock.lock(); defer { lock.unlock() }; return current }
  }

  private let authorizeSetup: ((IOSWalletCredentialMethod, @escaping (Result<Data, IOSVaultFailure>) -> Void) -> Void)?
  private let authorizePIN: (IOSWalletPIN, @escaping () -> Bool) throws -> IOSWalletAttemptResult
  private let commitAuthorized: (Data, IOSVaultAnswers, VaultNativeToken,
    IOSVaultBiometrics.PendingEnrollment?, @escaping () -> Bool) throws -> IOSWalletAttemptResult
  private var setupReady: ((Result<Void, IOSVaultFailure>) -> Void)?
  private var authorization: Data?
  private let storageOwner: IOSVaultStorageGate.Owner
  private let worker: DispatchQueue
  private let presentPIN: PINPresenter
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
  private var pinController: IOSCredentialPrompt?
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
    authorizeSetup: ((IOSWalletCredentialMethod, @escaping (Result<Data, IOSVaultFailure>) -> Void) -> Void)? = nil,
    presentPIN: @escaping PINPresenter
  ) {
    self.authorizeSetup = authorizeSetup
    authorizePIN = { pin, current in
      try store.authorizeDraftPIN(pin, interactiveSetup: true, current: current)
    }
    commitAuthorized = { authorization, proof, token, enrollment, current in
      try store.commitAuthorizedDraft(
        authorization: authorization, draftToken: token, answers: proof,
        metadata: proof.additionMetadata, biometricEnrollment: enrollment,
        current: current)
    }
    self.storageOwner = storageOwner
    self.worker = worker
    self.presentPIN = presentPIN
    prepareStore = store.prepareEmptyStoreForRecoveryEntry
    cleanupLock = { authorization in
      if preserveLockedAddition {
        if let authorization { try store.release(authorization) }
      } else { try store.lockUntilSettled() }
    }
    abortDraft = vault_custody_abort
    retireBiometricEnrollment = { try IOSVaultBiometrics.shared.retire($0) }
  }

  #if DEBUG
  init(
    storageOwner: IOSVaultStorageGate.Owner,
    worker: DispatchQueue,
    presentPIN: @escaping PINPresenter,
    authorizePIN: @escaping (
      IOSWalletPIN, @escaping () -> Bool
    ) throws -> IOSWalletAttemptResult,
    prepareStore: @escaping () throws -> Void,
    commitAuthorized: @escaping (
      Data, IOSVaultAnswers, VaultNativeToken,
      IOSVaultBiometrics.PendingEnrollment?, @escaping () -> Bool
    ) throws -> IOSWalletAttemptResult,
    cleanupLock: @escaping () throws -> Void,
    abortDraft: @escaping (VaultNativeToken) -> UInt32 = { _ in 0 },
    stagedBiometricIdentity: IOSWalletCredentialIdentity? = nil,
    retireBiometricEnrollment: @escaping (
      IOSWalletCredentialIdentity
    ) throws -> Void = { try IOSVaultBiometrics.shared.retire($0) }
  ) {
    self.authorizeSetup = nil
    self.authorizePIN = authorizePIN
    self.commitAuthorized = commitAuthorized
    self.storageOwner = storageOwner
    self.worker = worker
    self.presentPIN = presentPIN
    self.prepareStore = prepareStore
    self.cleanupLock = { _ in try cleanupLock() }
    self.abortDraft = abortDraft
    self.stagedBiometricIdentity = stagedBiometricIdentity
    self.retireBiometricEnrollment = retireBiometricEnrollment
  }
  #endif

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
      presentSetPIN(credentialMethod: setupMethod)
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
          self.authorization = grant
          guard self.lifetime.isCurrent, self.use?.isCurrent == true else {
            self.finish(.failure(self.deferredPINFailure ?? .cancelled)); return
          }
          guard grant.count == 32, grant.contains(where: { $0 != 0 }),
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
    guard !closed, !running, !started, authorization == nil, pinController == nil,
          lifetime.isCurrent else { throw IOSVaultFailure.busy }
    setupMethod = method
    setupWantsBiometrics = useBiometrics
    setupMethodBack = back
  }

  func resumeSetupCredential() throws {
    precondition(Thread.isMainThread)
    guard setupReady != nil, use?.isCurrent == true, pinController == nil,
          !running, !closed, lifetime.isCurrent else { throw IOSVaultFailure.cancelled }
    if let authorizeSetup {
      runRustSetupAuthorization(authorizeSetup)
    } else {
      presentSetPIN(credentialMethod: setupMethod)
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
    let prompt = pinController
    pinController = nil
    setupMethodBack()
    prompt?.settle()
    return true
  }

  func rewindCredentialConfirmation() -> Bool {
    precondition(Thread.isMainThread)
    guard !closed, !started, authorization == nil,
          setupReady != nil, lifetime.isCurrent, use?.isCurrent == true else { return false }
    if authorizeSetup == nil {
      guard !running, firstPIN != nil, pinController?.purpose == .confirm else { return false }
    } else {
      setupAttemptGeneration &+= 1
      waitingOnRustSetup = false
      running = false
    }
    firstPIN?.erase(); firstPIN = nil
    let prompt = pinController; pinController = nil
    prompt?.settle()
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

  private func presentSetPIN(
    feedback: IOSWalletPINFeedback = .none,
    credentialMethod: IOSWalletCredentialMethod = .pin
  ) {
    precondition(Thread.isMainThread)
    guard lifetime.isCurrent, use?.isCurrent == true else { finish(.failure(.cancelled)); return }
    firstPIN?.erase(); firstPIN = nil
    do {
      let controller = try presentPINPhase(
        .set, feedback, credentialMethod: credentialMethod
      ) { [weak self] result in
        guard let self else { return }
        switch result {
        case .failure(let failure): self.deferPINFailureOrFinish(failure)
        case .success(let pin):
          guard self.pinController != nil else {
            pin.erase()
            self.finish(.failure(.cancelled))
            return
          }
          if pin.method == .password { self.runAvailabilityCheck(pin: pin) }
          else { self.firstPIN = pin; self.presentConfirmation() }
        }
      }
      pinController = controller
    } catch { finish(.failure((error as? IOSVaultFailure) ?? .inactive)) }
  }

  private func presentConfirmation() {
    precondition(Thread.isMainThread)
    guard lifetime.isCurrent, let firstPIN else { finish(.failure(.cancelled)); return }
    do {
      let controller = try presentPINPhase(
        .confirm, .none, credentialMethod: firstPIN.method
      ) { [weak self, weak firstPIN] result in
        guard let self else { return }
        switch result {
        case .failure(let failure): self.deferPINFailureOrFinish(failure)
        case .success(let confirmation):
          guard let firstPIN, firstPIN.matches(confirmation) else {
            confirmation.erase()
            self.presentSetPIN(feedback: .confirmationMismatch)
            return
          }
          confirmation.erase()
          self.runAvailabilityCheck(pin: firstPIN)
        }
      }
      pinController = controller
    } catch { finish(.failure((error as? IOSVaultFailure) ?? .inactive)) }
  }

  private func runAvailabilityCheck(pin: IOSWalletPIN) {
    precondition(Thread.isMainThread)
    guard !running, lifetime.isCurrent else { pin.erase(); finish(.failure(.cancelled)); return }
    running = true
    let credentialMethod = pin.method
    worker.async { [weak self] in
      guard let self else { pin.erase(); return }
      let outcome: Result<IOSWalletAttemptResult, IOSVaultFailure>
      do {
        guard self.use?.isCurrent == true, self.lifetime.isCurrent else { throw IOSVaultFailure.cancelled }
        let current = { [weak self] in
          self?.lifetime.isCurrent == true && self?.use?.isCurrent == true
        }
        try self.prepareStore()
        outcome = .success(try self.authorizePIN(pin, current))
      } catch IOSWalletDraftAdditionError.retryablePrecommitStorage {
        outcome = .failure(.unavailable)
      } catch {
        outcome = .failure((error as? IOSVaultFailure) ?? .storage)
      }
      pin.erase()
      DispatchQueue.main.async {
        self.running = false
        switch outcome {
        case .success(let value): self.checkedSetupPIN(value, credentialMethod: credentialMethod)
        case .failure(let failure): self.finish(.failure(failure))
        }
      }
    }
  }

  private func checkedSetupPIN(
    _ result: IOSWalletAttemptResult,
    credentialMethod: IOSWalletCredentialMethod
  ) {
    running = false
    // A successful worker result owns cleanup even when cancellation won delivery.
    if result.outcome == .ok { authorization = result.continuation }
    guard lifetime.isCurrent, use?.isCurrent == true else {
      finish(.failure(deferredPINFailure ?? .cancelled)); return
    }
    firstPIN = nil
    switch result.outcome {
    case .duplicate:
      presentSetPIN(feedback: .duplicate, credentialMethod: credentialMethod)
    case .delayed:
      presentSetPIN(
        feedback: .delayed(milliseconds: result.delayMilliseconds),
        credentialMethod: credentialMethod)
    case .ok:
      guard result.continuation.count == 32, result.continuation.contains(where: { $0 != 0 }),
            let ready = setupReady else {
        finish(.failure(.storage)); return
      }
      if setupWantsBiometrics { prepareSetupBiometrics(ready: ready) }
      else { finishBiometricChoice(ready: ready) }
    default:
      finish(.failure(IOSMultiWalletStore.failure(for: result.outcome)))
    }
  }

  private func prepareSetupBiometrics(
    ready: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) {
    guard (pinController != nil || authorizeSetup != nil), lifetime.isCurrent, !closed else {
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
      if let pinController { try pinController.beginBiometrics() }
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
    guard (pinController != nil || authorizeSetup != nil), lifetime.isCurrent, !closed else {
      running = false
      finish(.failure(.cancelled)); return
    }
    // Native phase settlement is independent of Flutter presentation.
    running = false
    let settledPrompt = pinController
    self.pinController = nil
    setupReady = nil
    ready(.success(()))
    settledPrompt?.settle()
  }

  private func presentPINPhase(
    _ purpose: IOSWalletPINPurpose,
    _ feedback: IOSWalletPINFeedback,
    credentialMethod: IOSWalletCredentialMethod = .pin,
    completion: @escaping IOSCredentialPrompt.Completion
  ) throws -> IOSCredentialPrompt {
    if let pinController {
      pinController.replace(
        purpose: purpose, feedback: feedback,
        credentialMethod: credentialMethod,
        completion: completion)
      return pinController
    }
    let controller = try presentPIN(purpose, feedback, credentialMethod, completion)
    return controller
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
    pinController?.interrupt()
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
    let departingPrompt = pinController
    pinController = nil
    worker.async { [self, cleanupLock, abortDraft] in
      var cleanupOK = true
      if !consumed, let draft {
        let status = abortDraft(draft.value)
        cleanupOK = VaultNativeStatusTable.recoveryCancelStatuses.contains(status)
      }
      if case .failure = result {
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
        departingPrompt?.settle()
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
