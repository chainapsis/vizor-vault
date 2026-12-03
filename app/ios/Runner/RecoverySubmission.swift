import Foundation
import UIKit

protocol IOSRecoveryCommitter {
  var setupBiometricNotice: String? { get }
  func beginSetup(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void)
  func cancelSetup(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void)
  func resumeSetupCredential() throws
  func protectRecovery(token: VaultNativeToken, answers: UnsafeRawBufferPointer, deadline: TimeInterval,
                       completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) -> Bool
  func completeRestoredDraft(token: VaultNativeToken,
                             deadline: TimeInterval,
                             completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) -> Bool
  func cancelRecovery(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void)
  func setPasscodeBackHandler(_ handler: @escaping () -> Void)
  @discardableResult func resumePasscodeEntry() -> Bool
}

extension IOSRecoveryCommitter {
  var setupBiometricNotice: String? { nil }
  func beginSetup(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    completion(.success(()))
  }

  func cancelSetup(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    completion(.success(()))
  }

  func resumeSetupCredential() throws { throw IOSVaultFailure.invalidInput }
}

/// Recovery remains live for a duplicate-PIN retry. Every terminal result,
/// including a full store, proceeds through the same exact draft cleanup.
/// PIN authorization and draft staging share one fresh Root64 read. The draft
/// remains retryable until durable document readback receives its exact ACK.
final class IOSMultiWalletRecoveryCommitter: IOSRecoveryCommitter {
  typealias PINPresenter = (
    IOSWalletPINPurpose,
    IOSWalletPINFeedback,
    IOSWalletCredentialMethod,
    @escaping IOSWalletPINViewController.Completion
  ) throws -> IOSWalletPINViewController

  private final class Lifetime {
    private let lock = NSLock()
    private var current = true
    func revoke() { lock.lock(); current = false; lock.unlock() }
    var isCurrent: Bool { lock.lock(); defer { lock.unlock() }; return current }
  }

  private enum AdditionCheck {
    case completed(IOSWalletAttemptResult)
    case failed(IOSVaultFailure)
    case retryablePrecommitStorage
  }

  private let authorizePIN: ((IOSWalletPIN, @escaping () -> Bool) throws -> IOSWalletAttemptResult)?
  private let commitAuthorized: ((Data, IOSVaultAnswers, VaultNativeToken,
    IOSVaultBiometrics.PendingEnrollment?, @escaping () -> Bool) throws -> IOSWalletAttemptResult)?
  private var setupReady: ((Result<Void, IOSVaultFailure>) -> Void)?
  private var authorization: Data?
  private let storageOwner: IOSVaultStorageGate.Owner
  private let worker: DispatchQueue
  private let presentPIN: PINPresenter
  private let prepareStore: () throws -> Void
  private let addDraft: (
    IOSWalletPIN, IOSVaultAnswers, VaultNativeToken, @escaping () -> Bool
  ) throws -> IOSWalletAttemptResult
  private let cleanupLock: () throws -> Void
  private let abortDraft: (VaultNativeToken) -> UInt32
  private let retireBiometricEnrollment: (IOSWalletCredentialIdentity) throws -> Void
  private let lifetime = Lifetime()
  private var use: IOSVaultStorageGate.Use?
  private var proof: IOSVaultAnswers?
  private var token: VaultNativeToken?
  private var consumed = false
  private var firstPIN: IOSWalletPIN?
  private weak var pinController: IOSWalletPINViewController?
  private var terminal: ((Result<Void, IOSVaultFailure>) -> Void)?
  private var cleanupWaiters: [(Result<Void, IOSVaultFailure>) -> Void] = []
  private var passcodeBackHandler: (() -> Void)?
  private var waitingForPasscodeResume = false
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
  private(set) var setupBiometricNotice: String?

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
    presentPIN: @escaping PINPresenter
  ) {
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
    addDraft = { _, _, _, _ in throw IOSVaultFailure.invalidInput }
    cleanupLock = { try store.lockUntilSettled() }
    abortDraft = vault_custody_abort
    retireBiometricEnrollment = { try IOSVaultBiometrics.shared.retire($0) }
  }

  #if DEBUG
  init(
    storageOwner: IOSVaultStorageGate.Owner,
    worker: DispatchQueue,
    presentPIN: @escaping PINPresenter,
    authorizePIN: ((
      IOSWalletPIN, @escaping () -> Bool
    ) throws -> IOSWalletAttemptResult)? = nil,
    prepareStore: @escaping () throws -> Void,
    addDraft: @escaping (
      IOSWalletPIN, IOSVaultAnswers, VaultNativeToken, @escaping () -> Bool
    ) throws -> IOSWalletAttemptResult,
    cleanupLock: @escaping () throws -> Void,
    abortDraft: @escaping (VaultNativeToken) -> UInt32 = { _ in 0 },
    stagedBiometricIdentity: IOSWalletCredentialIdentity? = nil,
    retireBiometricEnrollment: @escaping (
      IOSWalletCredentialIdentity
    ) throws -> Void = { try IOSVaultBiometrics.shared.retire($0) }
  ) {
    self.authorizePIN = authorizePIN
    commitAuthorized = nil
    self.storageOwner = storageOwner
    self.worker = worker
    self.presentPIN = presentPIN
    self.prepareStore = prepareStore
    self.addDraft = addDraft
    self.cleanupLock = cleanupLock
    self.abortDraft = abortDraft
    self.stagedBiometricIdentity = stagedBiometricIdentity
    self.retireBiometricEnrollment = retireBiometricEnrollment
  }
  #endif

  func beginSetup(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard authorizePIN != nil else { completion(.success(())); return }
    guard setupReady == nil, !started, !closed, use == nil else {
      completion(.failure(.cancelled)); return
    }
    setupReady = completion
    do { use = try storageOwner.acquireUse() }
    catch { finish(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    presentSetPIN(credentialMethod: setupMethod)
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
    presentSetPIN(credentialMethod: setupMethod)
  }

  func returnToSetupChoice() {
    precondition(Thread.isMainThread)
    guard !closed, !running, !started, authorization == nil,
          setupReady != nil, lifetime.isCurrent, use?.isCurrent == true,
          let setupMethodBack else { return }
    firstPIN?.erase(); firstPIN = nil
    pinController?.finishPresentation(revealing: false)
    pinController = nil
    setupMethodBack()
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
    if let commitAuthorized {
      guard let authorization, use?.isCurrent == true, lifetime.isCurrent else {
        proof.erase(); completion(.failure(.cancelled)); return false
      }
      started = true
      self.proof = proof
      self.token = token
      terminal = completion
      running = true
      worker.async {
        let result: Result<Void, IOSVaultFailure>
        do {
          let value = try commitAuthorized(
            authorization, proof, token, self.pendingBiometricEnrollment
          ) {
            self.lifetime.isCurrent && self.use?.isCurrent == true &&
              IOSMonotonicClock.now() < deadline
          }
          if value.outcome == .ok {
            self.stagedBiometricIdentity = value.credentialIdentity
            result = .success(())
          }
          else { result = .failure(IOSMultiWalletStore.failure(for: value.outcome)) }
        } catch IOSWalletDraftAdditionError.retryablePrecommitStorage {
          result = .failure(.unavailable)
        } catch { result = .failure((error as? IOSVaultFailure) ?? .storage) }
        DispatchQueue.main.async {
          self.running = false
          if case .success = result { self.consumed = true }
          self.finish(result)
        }
      }
      return true
    }
    do { use = try storageOwner.acquireUse() }
    catch { proof.erase(); completion(.failure((error as? IOSVaultFailure) ?? .storage)); return false }
    started = true
    self.proof = proof
    self.token = token
    terminal = completion
    running = true
    worker.async { [weak self] in
      guard let self else { return }
      let outcome: Result<Void, IOSVaultFailure>
      do {
        guard self.lifetime.isCurrent, self.use?.isCurrent == true else { throw IOSVaultFailure.cancelled }
        try self.prepareStore()
        guard self.lifetime.isCurrent, self.use?.isCurrent == true else { throw IOSVaultFailure.cancelled }
        outcome = .success(())
      } catch { outcome = .failure((error as? IOSVaultFailure) ?? .storage) }
      DispatchQueue.main.async {
        self.running = false
        switch outcome {
        case .success: self.presentSetPIN()
        case .failure(let failure): self.finish(.failure(failure))
        }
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
    waitingForPasscodeResume = false
    firstPIN?.erase(); firstPIN = nil
    do {
      let controller = try presentPINPhase(
        .set, feedback, credentialMethod: credentialMethod
      ) { [weak self] result in
        guard let self else { return }
        switch result {
        case .failure(.cancelled) where self.lifetime.isCurrent && self.authorizePIN == nil:
          self.pinController = nil
          self.waitingForPasscodeResume = true
          self.passcodeBackHandler?()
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
        .confirm, .none, credentialMethod: firstPIN.method,
        phaseBackAction: { [weak self] in
          guard let self, self.lifetime.isCurrent, !self.running else { return }
          self.firstPIN?.erase()
          self.firstPIN = nil
          self.presentSetPIN()
        }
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
      let outcome: AdditionCheck
      do {
        guard self.use?.isCurrent == true, self.lifetime.isCurrent else { throw IOSVaultFailure.cancelled }
        let current = { [weak self] in
          self?.lifetime.isCurrent == true && self?.use?.isCurrent == true
        }
        if let authorizePIN = self.authorizePIN {
          try self.prepareStore()
          let value = try authorizePIN(pin, current)
          pin.erase()
          DispatchQueue.main.async {
            self.checkedSetupPIN(value, credentialMethod: credentialMethod)
          }
          return
        }
        guard let proof = self.proof, let token = self.token else {
          throw IOSVaultFailure.cancelled
        }
        let added = try self.addDraft(pin, proof, token, current)
        if added.outcome == .ok {
          self.consumed = true
          self.proof = nil
          self.token = nil
        }
        outcome = .completed(added)
      } catch IOSWalletDraftAdditionError.retryablePrecommitStorage {
        outcome = .retryablePrecommitStorage
      } catch {
        outcome = .failed((error as? IOSVaultFailure) ?? .storage)
      }
      pin.erase()
      DispatchQueue.main.async {
        self.checkedAvailability(outcome, credentialMethod: credentialMethod)
      }
    }
  }

  private func checkedSetupPIN(
    _ result: IOSWalletAttemptResult,
    credentialMethod: IOSWalletCredentialMethod
  ) {
    running = false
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
      authorization = result.continuation
      if setupWantsBiometrics { prepareSetupBiometrics(ready: ready) }
      else { finishBiometricChoice(ready: ready) }
    default:
      finish(.failure(IOSMultiWalletStore.failure(for: result.outcome)))
    }
  }

  private func prepareSetupBiometrics(
    ready: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) {
    guard let pinController, lifetime.isCurrent, !closed else {
      finish(.failure(.cancelled)); return
    }
    setupBiometricNotice = nil
    // Enrollment is accepted native work. Revocation invalidates its context,
    // but cleanup must still join the OS reply before releasing this owner.
    running = true
    pinController.beginSetupBiometricPrompt()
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
          self.setupBiometricNotice = IOSNativeCopy.biometricSetupLater
          self.finishBiometricChoice(ready: ready)
        case .failure(let failure):
          self.running = false
          self.finish(.failure(failure))
        }
      }
    }
    #if DEBUG
    if let prepare = self.testPrepareBiometricEnrollment {
      prepare(current, completion)
      return
    }
    #endif
    IOSVaultBiometrics.shared.prepareEnrollment(
      current: current, completion: completion)
  }

  private func finishBiometricChoice(
    ready: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) {
    guard let pinController, lifetime.isCurrent, !closed else {
      running = false
      finish(.failure(.cancelled)); return
    }
    // Keep accepted presentation work joined through the real child detach,
    // including the credential-only path that skips enrollment.
    running = true
    pinController.finishPresentation(revealing: false)
    pinController.dismiss(animated: false) {
      self.running = false
      self.pinController = nil
      guard pinController.presentingViewController == nil, pinController.viewIfLoaded?.window == nil else {
        self.finish(.failure(.storage)); return
      }
      guard self.lifetime.isCurrent, !self.closed else {
        self.finish(.failure(self.deferredPINFailure ?? .cancelled)); return
      }
      self.setupReady = nil
      ready(.success(()))
    }
  }

  private func presentPINPhase(
    _ purpose: IOSWalletPINPurpose,
    _ feedback: IOSWalletPINFeedback,
    credentialMethod: IOSWalletCredentialMethod = .pin,
    phaseBackAction: (() -> Void)? = nil,
    completion: @escaping IOSWalletPINViewController.Completion
  ) throws -> IOSWalletPINViewController {
    if let pinController {
      pinController.replace(
        purpose: purpose, feedback: feedback,
        phaseBackAction: phaseBackAction, credentialMethod: credentialMethod,
        completion: completion)
      return pinController
    }
    let controller = try presentPIN(purpose, feedback, credentialMethod, completion)
    if phaseBackAction != nil {
      controller.replace(
        purpose: purpose, feedback: feedback,
        phaseBackAction: phaseBackAction, credentialMethod: credentialMethod,
        completion: completion)
    }
    return controller
  }

  private func deferPINFailureOrFinish(_ failure: IOSVaultFailure) {
    precondition(Thread.isMainThread)
    guard running else { finish(.failure(failure)); return }
    deferredPINFailure = failure
    lifetime.revoke()
  }

  private func checkedAvailability(
    _ result: AdditionCheck,
    credentialMethod: IOSWalletCredentialMethod
  ) {
    precondition(Thread.isMainThread)
    running = false
    if authorizePIN != nil {
      switch result {
      case .retryablePrecommitStorage: finish(.failure(.unavailable))
      case .failed(let failure): finish(.failure(failure))
      case .completed: finish(.failure(.storage))
      }
      return
    }
    if !lifetime.isCurrent, let deferredPINFailure {
      self.deferredPINFailure = nil
      switch result {
      case .completed(let value) where value.outcome == .ok:
        finish(.success(()))
      case .failed(.storage):
        finish(.failure(.storage))
      default:
        finish(.failure(deferredPINFailure))
      }
      return
    }
    switch result {
    case .completed(let value) where value.outcome == .ok:
      finish(.success(()))
    case .completed(let value) where value.outcome == .duplicate:
      presentSetPIN(feedback: .duplicate, credentialMethod: credentialMethod)
    case .completed(let value) where value.outcome == .delayed:
      presentSetPIN(
        feedback: .delayed(milliseconds: value.delayMilliseconds),
        credentialMethod: credentialMethod)
    case .completed(let value):
      finish(.failure(IOSMultiWalletStore.failure(for: value.outcome)))
    case .retryablePrecommitStorage:
      // Exact authenticated readback proved that the candidate document was not
      // published. Keep the same recovery owner and original Rust draft.
      presentSetPIN(credentialMethod: credentialMethod)
    case .failed(let failure): finish(.failure(failure))
    }
  }

  func cancelSetup(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    if authorizePIN != nil { cancelRecovery(completion: completion) }
    else { completion(.success(())) }
  }

  func cancelRecovery(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    if let cleanupResult { completion(cleanupResult); return }
    cleanupWaiters.append(completion)
    if closed { return }
    lifetime.revoke()
    pinController?.interrupt()
    if !running { finish(.failure(.cancelled)) }
  }

  func setPasscodeBackHandler(_ handler: @escaping () -> Void) {
    precondition(Thread.isMainThread)
    passcodeBackHandler = handler
  }

  @discardableResult
  func resumePasscodeEntry() -> Bool {
    precondition(Thread.isMainThread)
    guard waitingForPasscodeResume, lifetime.isCurrent, !closed, !running else {
      return false
    }
    presentSetPIN()
    return true
  }

  private func finish(_ result: Result<Void, IOSVaultFailure>) {
    precondition(Thread.isMainThread)
    guard !closed else { return }
    closed = true
    lifetime.revoke()
    waitingForPasscodeResume = false
    passcodeBackHandler = nil
    setupMethodBack = nil
    firstPIN?.erase(); firstPIN = nil
    proof?.erase()
    var token = token
    self.token = nil
    let consumed = consumed
    let stagedBiometricIdentity = stagedBiometricIdentity
    self.stagedBiometricIdentity = nil
    pendingBiometricEnrollment = nil
    let use = use
    self.use = nil
    authorization = nil
    let callback = terminal ?? setupReady
    terminal = nil
    setupReady = nil
    pinController?.finishPresentation(revealing: false)
    pinController = nil
    worker.async { [self, cleanupLock, abortDraft] in
      var cleanupOK = true
      if !consumed, let current = token {
        let status = abortDraft(current)
        cleanupOK = [UInt32(0), 2, 15].contains(status)
      }
      if case .failure = result {
        do { try cleanupLock() } catch { cleanupOK = false }
        if let stagedBiometricIdentity {
          do { try retireBiometricEnrollment(stagedBiometricIdentity) }
          catch { cleanupOK = false }
        }
      }
      withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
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
  private static let workBudget: TimeInterval = 300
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

  func setPasscodeBackHandler(_ handler: @escaping () -> Void) {
    committer.setPasscodeBackHandler(handler)
  }

  @discardableResult
  func resumePasscodeEntry() -> Bool {
    ownsCustody && !closing && !delivered && committer.resumePasscodeEntry()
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
