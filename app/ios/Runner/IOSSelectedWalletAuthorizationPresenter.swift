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
  private final class GrantCleanup {
    private let lock = NSLock()
    private var token = Data()

    func retain(_ value: Data) {
      lock.lock(); token = value; lock.unlock()
    }

    func transfer() -> Data {
      lock.lock(); defer { lock.unlock() }
      let value = token
      token.removeAll(keepingCapacity: false)
      return value
    }

    func release(using store: IOSMultiWalletStore) throws {
      let value = transfer()
      if !value.isEmpty { try store.releasePending(value) }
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
        if result.outcome == .ok { cleanup.retain(result.continuation) }
        return result
      },
      revokedSuccessCleanup: { [store] in try cleanup.release(using: store) })
    flow = next
    next.start { [weak self, weak next, weak host] result in
      guard let self else { completion(.failure(.cancelled)); return }
      if self.flow === next { self.flow = nil }
      switch result {
      case .success(let value) where value.outcome == .ok:
        let grant = cleanup.transfer()
        guard grant.count == 32, grant.contains(where: { $0 != 0 }) else {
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
