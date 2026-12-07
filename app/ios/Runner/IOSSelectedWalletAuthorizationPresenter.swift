import Foundation
import UIKit

/// Supplies only the activity, mutation and presentation authority needed by
/// the selected-wallet credential owner. Custody and read-grant consumption
/// remain inside IOSVaultCoordinator and IOSMultiWalletStore.
protocol IOSSelectedWalletAuthorizationHost: AnyObject {
  func selectedAuthorizationCanStart() -> Bool
  func selectedAuthorizationMutationTicket() -> UInt64
  func selectedAuthorizationIsCurrent(
    _ ticket: UInt64,
    selectedSession: IOSWalletSelectionSession
  ) -> Bool
  func selectedAuthorizationPresentationSource() -> UIViewController?
  func selectedAuthorizationPhrasePresenter() -> IOSPhraseViewController?
  func selectedAuthorizationDidCancelPhrase(from presenter: UIViewController)
  func selectedAuthorizationPresentCredential(_ prompt: IOSCredentialPrompt,
    flow: IOSCredentialFlow, from presenter: UIViewController,
    signing: [String: Any]?, current: @escaping () -> Bool) throws
  func awaitCredentialBiometrics(deadline: TimeInterval,
    current: @escaping () -> Bool) throws
}

/// Owns the one native PIN/password presentation that can produce a selected-
/// wallet continuation grant. It never consumes the grant or reads custody.
final class IOSSelectedWalletAuthorizationPresenter {
  private enum Request {
    case protectedRead(IOSSelectedReauthorizationRequest)
    case accountReveal(IOSAccountRevealAuthorizationRequest)

    var material: Data {
      switch self {
      case .protectedRead(let request): return request.intent
      case .accountReveal(let request): return request.lease
      }
    }
    var deadline: TimeInterval? {
      switch self {
      case .protectedRead(let request): return request.deadline
      case .accountReveal(let request): return request.deadline
      }
    }
    var isReveal: Bool {
      if case .accountReveal = self { return true }
      return false
    }
    var isPhrase: Bool {
      if case .protectedRead(let request) = self { return request.purpose == .phrase }
      return false
    }
    var isCurrent: Bool {
      if case .accountReveal(let request) = self { return request.isCurrent() }
      return true
    }
  }

  final class GrantCleanup {
    private let lock = NSLock()
    private var token = Data()
    #if DEBUG
    var afterEraseForTesting: ((Data) -> Void)?
    #endif

    deinit { token.resetBytes(in: token.startIndex..<token.endIndex) }

    func retainGrant(from result: IOSWalletAttemptResult) -> IOSWalletAttemptResult {
      guard result.outcome == .ok else { return result }
      lock.lock(); token = result.continuation; lock.unlock()
      // The flow retains its result through revoked-success cleanup. Keeping
      // its Data alias would make cleanup erase a copy-on-write allocation.
      return IOSWalletAttemptResult(
        outcome: result.outcome, delayMilliseconds: result.delayMilliseconds,
        continuation: Data(), credentialIdentity: result.credentialIdentity,
        biometricEnrollmentRetired: result.biometricEnrollmentRetired)
    }

    func transfer() -> Data {
      lock.lock(); defer { lock.unlock() }
      var owned = Data()
      swap(&owned, &token)
      return owned
    }

    func release(using releasePending: (Data) throws -> Void) throws {
      var owned = transfer()
      guard !owned.isEmpty else { return }
      defer {
        owned.resetBytes(in: owned.startIndex..<owned.endIndex)
        #if DEBUG
        afterEraseForTesting?(owned)
        #endif
      }
      try releasePending(owned)
    }
  }

  private weak var host: IOSSelectedWalletAuthorizationHost?
  private let store: IOSMultiWalletStore
  private let worker: DispatchQueue
  private var flow: IOSWalletPINAttemptFlow?
  private var currentnessWatch: DispatchSourceTimer?

  deinit { currentnessWatch?.cancel() }

  init(host: IOSSelectedWalletAuthorizationHost,
       store: IOSMultiWalletStore,
       worker: DispatchQueue) {
    self.host = host
    self.store = store
    self.worker = worker
  }

  func authorize(
    _ request: IOSSelectedReauthorizationRequest,
    completion: @escaping (Result<Data, IOSVaultFailure>) -> Void
  ) {
    authorize(.protectedRead(request), completion: completion)
  }

  func authorizeAccountReveal(
    _ request: IOSAccountRevealAuthorizationRequest,
    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) {
    authorize(.accountReveal(request)) { result in
      switch result {
      case .success(let value) where value.isEmpty: completion(.success(()))
      case .success: completion(.failure(.storage))
      case .failure(let failure): completion(.failure(failure))
      }
    }
  }

  private func authorize(
    _ request: Request,
    completion: @escaping (Result<Data, IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard flow == nil, request.material.count == (request.isReveal ? 32 : 33),
          let host, host.selectedAuthorizationCanStart() else {
      completion(.failure(.busy)); return
    }
    guard let deadline = request.deadline, deadline.isFinite,
          IOSMonotonicClock.now() < deadline else {
      completion(.failure(.expired)); return
    }
    guard request.isCurrent else { completion(.failure(.cancelled)); return }
    let selectedSession: IOSWalletSelectionSession
    let credentialMethod: IOSWalletCredentialMethod
    let policy: IOSSigningAuthorizationPolicy
    do {
      selectedSession = try store.selectionSession()
      let identity = try store.selectedCredentialIdentity()
      credentialMethod = identity.method
      policy = request.isPhrase ? .credential :
        try store.signingPolicy(for: identity, selectedSession: selectedSession)
    } catch {
      completion(.failure((error as? IOSVaultFailure) ?? .storage)); return
    }
    var presenter = host.selectedAuthorizationPresentationSource()
    while let next = presenter?.presentedViewController { presenter = next }
    guard let presenter, presenter.viewIfLoaded?.window != nil,
          presenter.presentedViewController == nil,
          !presenter.isBeingDismissed, !presenter.isBeingPresented else {
      completion(.failure(.inactive)); return
    }
    let mutationTicket = host.selectedAuthorizationMutationTicket()
    let current = { [weak host] in
      guard let host,
            request.isCurrent,
            IOSMonotonicClock.now() < deadline,
            host.selectedAuthorizationIsCurrent(
              mutationTicket, selectedSession: selectedSession) else {
        return false
      }
      return true
    }
    let signing: [String: Any]?
    if case .protectedRead(let read) = request, !request.isPhrase {
      signing = read.displayDetail ?? ["kind": "request"]
    } else { signing = nil }
    let cleanup = GrantCleanup()
    let next = IOSWalletPINAttemptFlow(
      purpose: .authorize,
      credentialMethod: credentialMethod,
      worker: worker,
      presenter: { controller in
        guard current(), presenter.viewIfLoaded?.window != nil,
              presenter.presentedViewController == nil,
              !presenter.isBeingDismissed else {
          throw IOSVaultFailure.inactive
        }
        try host.selectedAuthorizationPresentCredential(controller,
          flow: request.isPhrase ? .phrase : request.isReveal ? .account : .signing,
          from: presenter, signing: signing, current: current)
      },
      attempt: { [store] pin, attemptCurrent in
        let result: IOSWalletAttemptResult
        if request.isReveal {
          result = try store.verifyAccountReveal(
            pin: pin, lease: request.material, selectedSession: selectedSession,
            policy: policy, deadline: deadline,
            willPromptBiometrics: { _ in
              try host.awaitCredentialBiometrics(deadline: deadline,
                current: { current() && attemptCurrent() })
            },
            current: { current() && attemptCurrent() })
        } else {
          result = try store.reauthorizeSelected(
            pin: pin, intent: request.material, selectedSession: selectedSession,
            policy: policy, deadline: deadline,
            willPromptBiometrics: { _ in
              try host.awaitCredentialBiometrics(deadline: deadline,
                current: { current() && attemptCurrent() })
            },
            current: { current() && attemptCurrent() })
        }
        return cleanup.retainGrant(from: result)
      },
      revokedSuccessCleanup: { [store] in
        // ACCOUNT has no read grant. Its custodian retains the original export
        // lease until this flow settles, then verifies exact export cancellation.
        try cleanup.release(using: { try store.releasePending($0) })
      })
    flow = next
    // The parent can expire or revoke while the credential UI is waiting for
    // input, before any worker can observe the supplied currentness closure.
    let watch = DispatchSource.makeTimerSource(queue: .main)
    currentnessWatch = watch
    watch.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100))
    watch.setEventHandler { [weak self, weak next] in
      guard let self, let next, self.flow === next else { return }
      if !current() {
        self.currentnessWatch?.cancel(); self.currentnessWatch = nil
        next.cancel()
      }
    }
    watch.resume()
    next.start { [weak self, weak next, weak host] result in
      guard let self else { completion(.failure(.cancelled)); return }
      if self.flow === next {
        self.currentnessWatch?.cancel(); self.currentnessWatch = nil
        self.flow = nil
      }
      switch result {
      case .success(let value) where value.outcome == .ok:
        var grant = cleanup.transfer()
        if request.isReveal {
          guard grant.isEmpty else {
            grant.resetBytes(in: grant.startIndex..<grant.endIndex)
            completion(.failure(.storage)); return
          }
          completion(.success(Data()))
          return
        }
        guard grant.count == 32, grant.contains(where: { $0 != 0 }) else {
          grant.resetBytes(in: grant.startIndex..<grant.endIndex)
          completion(.failure(.storage)); return
        }
        completion(.success(grant))
      case .success(let value):
        completion(.failure(IOSMultiWalletStore.failure(for: value.outcome)))
      case .failure(let failure):
        if failure == .cancelled, current(),
           let host, let phrase = presenter as? IOSPhraseViewController,
           host.selectedAuthorizationPhrasePresenter() === phrase {
          host.selectedAuthorizationDidCancelPhrase(from: presenter)
        }
        completion(.failure(failure))
      }
    }
  }

  func cancel() {
    precondition(Thread.isMainThread)
    currentnessWatch?.cancel(); currentnessWatch = nil
    flow?.cancel()
  }
}
