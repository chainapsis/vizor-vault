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
}

/// Owns the one native PIN/password presentation that can produce a selected-
/// wallet continuation grant. It never consumes the grant or reads custody.
final class IOSSelectedWalletAuthorizationPresenter {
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
    precondition(Thread.isMainThread)
    guard flow == nil, request.intent.count == 33,
          let host, host.selectedAuthorizationCanStart() else {
      completion(.failure(.busy)); return
    }
    let selectedSession: IOSWalletSelectionSession
    let credentialMethod: IOSWalletCredentialMethod
    do {
      selectedSession = try store.selectionSession()
      credentialMethod = try store.selectedCredentialIdentity().method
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
            host.selectedAuthorizationIsCurrent(
              mutationTicket, selectedSession: selectedSession) else {
        return false
      }
      return true
    }
    let detail: String
    if request.purpose == .phrase {
      detail = host.selectedAuthorizationPhrasePresenter()?.pinWalletName(for: selectedSession)
        .map(IOSNativeCopy.walletPINNamedPhraseDetail) ?? IOSNativeCopy.walletPINPhraseDetail
    } else {
      detail = request.displayDetail ?? IOSNativeCopy.walletPINSignDetail
    }
    let cleanup = GrantCleanup()
    let next = IOSWalletPINAttemptFlow(
      purpose: .authorize,
      authorizationDetail: detail,
      credentialMethod: credentialMethod,
      worker: worker,
      presenter: { controller in
        guard current(), presenter.viewIfLoaded?.window != nil,
              presenter.presentedViewController == nil,
              !presenter.isBeingDismissed else {
          throw IOSVaultFailure.inactive
        }
        presenter.present(controller, animated: false)
      },
      attempt: { [store] pin, attemptCurrent in
        let result = try store.reauthorizeSelected(
          pin: pin, intent: request.intent,
          selectedSession: selectedSession,
          current: { current() && attemptCurrent() })
        return cleanup.retainGrant(from: result)
      },
      revokedSuccessCleanup: { [store] in
        try cleanup.release(using: { try store.releasePending($0) })
      })
    flow = next
    next.start { [weak self, weak next, weak host] result in
      guard let self else { completion(.failure(.cancelled)); return }
      if self.flow === next { self.flow = nil }
      switch result {
      case .success(let value) where value.outcome == .ok:
        var grant = cleanup.transfer()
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
    flow?.cancel()
  }
}
