import Foundation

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
