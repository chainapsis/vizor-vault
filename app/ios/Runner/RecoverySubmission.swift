import Foundation
import LocalAuthentication
import UIKit

protocol IOSRecoveryCommitter {
  func protectRecovery(token: VaultNativeToken, answers: UnsafeRawBufferPointer, deadline: TimeInterval,
                       completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) -> Bool
  func completeRestoredDraft(token: VaultNativeToken, deadline: TimeInterval,
                             completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) -> Bool
  func cancelRecovery(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void)
}

struct IOSRecoveryVaultCommitter: IOSRecoveryCommitter {
  let coordinator: IOSVaultCoordinator
  let storageOwner: IOSVaultStorageGate.Owner
  func protectRecovery(token: VaultNativeToken, answers: UnsafeRawBufferPointer, deadline: TimeInterval,
                       completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) -> Bool {
    coordinator.withStorageOwner(storageOwner) { coordinator.createConfirmedDraft(token: token, answers: answers, deadline: deadline) { result in
      switch result {
      case .success(nil): completion(.success(()))
      case .success:
        coordinator.cancel { _ in completion(.failure(.storage)) }
      case .failure(let failure): completion(.failure(failure))
      }
    } }
  }
  func completeRestoredDraft(token: VaultNativeToken, deadline: TimeInterval,
                             completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) -> Bool {
    coordinator.withStorageOwner(storageOwner) {
      coordinator.completeRestoredDraft(token: token, deadline: deadline) { result in
        switch result {
        case .success(nil): completion(.success(()))
        case .success: coordinator.cancel { _ in completion(.failure(.storage)) }
        case .failure(let failure): completion(.failure(failure))
        }
      }
    }
  }
  func cancelRecovery(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    coordinator.cancel(completion: completion)
  }
}

/// Recovery remains live for a duplicate-PIN retry. Every terminal result,
/// including a full store, proceeds through the same exact draft cleanup.
/// Root reads are fresh for the check and final cmd-9 write; neither root nor
/// material survives across a PIN screen.
final class IOSMultiWalletRecoveryCommitter: IOSRecoveryCommitter {
  typealias PINPresenter = (
    IOSWalletPINPurpose,
    IOSWalletPINFeedback,
    @escaping IOSWalletPINViewController.Completion
  ) throws -> IOSWalletPINViewController

  private final class Lifetime {
    private let lock = NSLock()
    private var current = true
    func revoke() { lock.lock(); current = false; lock.unlock() }
    var isCurrent: Bool { lock.lock(); defer { lock.unlock() }; return current }
  }

  private let store: IOSMultiWalletStore
  private let storageOwner: IOSVaultStorageGate.Owner
  private let worker: DispatchQueue
  private let presentPIN: PINPresenter
  private let prepareStore: () throws -> Void
  private let checkPIN: (IOSWalletPIN, @escaping () -> Bool) throws -> IOSWalletAttemptResult
  private let finishDraft: (IOSVaultAnswers, VaultNativeToken, Data, @escaping () -> Bool) throws -> IOSWalletAttemptResult
  private let cleanupLock: () throws -> Void
  private let abortDraft: (VaultNativeToken) -> UInt32
  private let lifetime = Lifetime()
  private var use: IOSVaultStorageGate.Use?
  private var proof: IOSVaultAnswers?
  private var token: VaultNativeToken?
  private var consumed = false
  private var firstPIN: IOSWalletPIN?
  private weak var pinController: IOSWalletPINViewController?
  private var terminal: ((Result<Void, IOSVaultFailure>) -> Void)?
  private var cleanupWaiters: [(Result<Void, IOSVaultFailure>) -> Void] = []
  private var started = false
  private var running = false
  private var closed = false

  init(
    store: IOSMultiWalletStore,
    storageOwner: IOSVaultStorageGate.Owner,
    worker: DispatchQueue,
    presentPIN: @escaping PINPresenter
  ) {
    self.store = store
    self.storageOwner = storageOwner
    self.worker = worker
    self.presentPIN = presentPIN
    prepareStore = store.prepareEmptyStore
    checkPIN = { pin, current in
      let context = LAContext()
      defer { context.invalidate() }
      context.touchIDAuthenticationAllowableReuseDuration = 0
      return try store.perform(kind: .add, pin: pin, context: context, current: current)
    }
    finishDraft = { proof, token, authorization, current in
      let material = proof.confirm(token)
      defer { material.close() }
      guard material.status == 0 else { throw IOSVaultFailure.native }
      guard let outcome = material.withBytes({ bytes -> Result<IOSWalletAttemptResult, IOSVaultFailure> in
        do {
          let context = LAContext()
          defer { context.invalidate() }
          context.touchIDAuthenticationAllowableReuseDuration = 0
          return .success(try store.finishAddition(
            authorization: authorization, material: bytes,
            metadata: proof.additionMetadata, context: context,
            current: current))
        } catch { return .failure((error as? IOSVaultFailure) ?? .storage) }
      }) else { throw IOSVaultFailure.native }
      return try outcome.get()
    }
    cleanupLock = store.lock
    abortDraft = vault_custody_abort
  }

  #if DEBUG
  init(
    storageOwner: IOSVaultStorageGate.Owner,
    worker: DispatchQueue,
    presentPIN: @escaping PINPresenter,
    prepareStore: @escaping () throws -> Void,
    checkPIN: @escaping (IOSWalletPIN, @escaping () -> Bool) throws -> IOSWalletAttemptResult,
    finishDraft: @escaping (IOSVaultAnswers, VaultNativeToken, Data, @escaping () -> Bool) throws -> IOSWalletAttemptResult,
    cleanupLock: @escaping () throws -> Void,
    abortDraft: @escaping (VaultNativeToken) -> UInt32 = { _ in 0 }
  ) {
    store = IOSMultiWalletStore()
    self.storageOwner = storageOwner
    self.worker = worker
    self.presentPIN = presentPIN
    self.prepareStore = prepareStore
    self.checkPIN = checkPIN
    self.finishDraft = finishDraft
    self.cleanupLock = cleanupLock
    self.abortDraft = abortDraft
  }
  #endif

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
    begin(token: token, proof: .restoredDraft(), deadline: deadline, completion: completion)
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

  private func presentSetPIN(feedback: IOSWalletPINFeedback = .none) {
    precondition(Thread.isMainThread)
    guard lifetime.isCurrent, use?.isCurrent == true else { finish(.failure(.cancelled)); return }
    firstPIN?.erase(); firstPIN = nil
    do {
      let controller = try presentPIN(.set, feedback) { [weak self] result in
        guard let self else { return }
        switch result {
        case .failure(let failure): self.finish(.failure(failure))
        case .success(let pin): self.firstPIN = pin; self.presentConfirmation()
        }
      }
      pinController = controller
    } catch { finish(.failure((error as? IOSVaultFailure) ?? .inactive)) }
  }

  private func presentConfirmation() {
    precondition(Thread.isMainThread)
    guard lifetime.isCurrent, let firstPIN else { finish(.failure(.cancelled)); return }
    do {
      let controller = try presentPIN(.confirm, .none) { [weak self, weak firstPIN] result in
        guard let self else { return }
        switch result {
        case .failure(let failure): self.finish(.failure(failure))
        case .success(let confirmation):
          guard let firstPIN, firstPIN.matches(confirmation) else {
            confirmation.erase(); self.presentSetPIN(); return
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
    worker.async { [weak self] in
      guard let self else { pin.erase(); return }
      let outcome: Result<IOSWalletAttemptResult, IOSVaultFailure>
      do {
        guard self.use?.isCurrent == true, self.lifetime.isCurrent else { throw IOSVaultFailure.cancelled }
        let current = { [weak self] in
          self?.lifetime.isCurrent == true && self?.use?.isCurrent == true
        }
        let checked = try self.checkPIN(pin, current)
        guard checked.outcome == .ok, checked.continuation.count == 32,
              checked.continuation.contains(where: { $0 != 0 }) else {
          outcome = .success(checked); pin.erase()
          DispatchQueue.main.async { self.checkedAvailability(outcome) }
          return
        }
        pin.erase()
        guard self.lifetime.isCurrent, self.use?.isCurrent == true,
              let proof = self.proof, let token = self.token else {
          throw IOSVaultFailure.cancelled
        }
        self.consumed = true
        self.proof = nil
        self.token = nil
        outcome = .success(try self.finishDraft(
          proof, token, checked.continuation,
          { [weak self] in self?.lifetime.isCurrent == true && self?.use?.isCurrent == true }))
      } catch { outcome = .failure((error as? IOSVaultFailure) ?? .storage) }
      DispatchQueue.main.async { self.checkedAvailability(outcome) }
    }
  }

  private func checkedAvailability(_ result: Result<IOSWalletAttemptResult, IOSVaultFailure>) {
    precondition(Thread.isMainThread)
    running = false
    switch result {
    case .success(let value) where value.outcome == .ok:
      finish(.success(()))
    case .success(let value) where value.outcome == .duplicate:
      presentSetPIN(feedback: .duplicate)
    case .success(let value) where value.outcome == .delayed:
      presentSetPIN(feedback: .delayed(milliseconds: value.delayMilliseconds))
    case .success(let value):
      finish(.failure(IOSMultiWalletStore.failure(for: value.outcome)))
    case .failure(let failure): finish(.failure(failure))
    }
  }

  func cancelRecovery(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    if closed { completion(.success(())); return }
    cleanupWaiters.append(completion)
    lifetime.revoke()
    pinController?.interrupt()
    if !running { finish(.failure(.cancelled)) }
  }

  private func finish(_ result: Result<Void, IOSVaultFailure>) {
    precondition(Thread.isMainThread)
    guard !closed else { return }
    closed = true
    lifetime.revoke()
    firstPIN?.erase(); firstPIN = nil
    proof?.erase()
    var token = token
    self.token = nil
    let consumed = consumed
    let use = use
    self.use = nil
    let callback = terminal
    terminal = nil
    let waiters = cleanupWaiters
    cleanupWaiters.removeAll()
    worker.async { [cleanupLock, abortDraft] in
      var cleanupOK = true
      if !consumed, let current = token {
        let status = abortDraft(current)
        cleanupOK = [UInt32(0), 2, 15].contains(status)
      }
      if case .failure = result {
        do { try cleanupLock() } catch { cleanupOK = false }
      }
      withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
      DispatchQueue.main.async {
        if cleanupOK { use?.close() } else { use?.block(); use?.close() }
        let final: Result<Void, IOSVaultFailure> = cleanupOK ? result : .failure(.storage)
        callback?(final)
        waiters.forEach { $0(cleanupOK ? .success(()) : .failure(.storage)) }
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

  func submit(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) throws {
    guard !closing, !delivered, !ownsCustody else { throw IOSVaultFailure.cancelled }
    var admissionKnown = false
    var early: Result<Void, IOSVaultFailure>?
    func deliver(_ result: Result<Void, IOSVaultFailure>) {
      guard !closing, !delivered else { return }
      delivered = true
      ownsCustody = false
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
      committer.completeRestoredDraft(token: token, deadline: workDeadline, completion: callback)
    })
    ownsCustody = accepted
    admissionKnown = true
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
    } else { finishClose(.success(())) }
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
