import Foundation

protocol IOSQrAutoClosePreferenceStoring {
  func readQrAutoClosePreference() -> IOSQrAutoClosePreferenceObservation
  func enableQrAutoClose() -> IOSQrAutoClosePreferenceCommit
  func disableQrAutoClose() -> IOSQrAutoClosePreferenceCommit
}

struct IOSQrAutoClosePolicyPublication: Equatable {
  let policy: IOSQrAutoClosePolicy
  let revision: UInt64
  let retryRequired: Bool
  var enabled: Bool { policy == .timed }
}

struct IOSQrAutoCloseDisableIntent: Equatable {
  let id: String
  let expectedRevision: UInt64
  let foregroundEpoch: UInt64

  init(id: String, expectedRevision: UInt64, foregroundEpoch: UInt64) throws {
    guard id.utf8.count == 64,
          id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
      throw IOSPresentationFailure.invalid
    }
    self.id = id
    self.expectedRevision = expectedRevision
    self.foregroundEpoch = foregroundEpoch
  }
}

protocol IOSQrAutoCloseMainExecuting {
  func requireMain()
}

final class IOSQrAutoCloseMainExecutor: IOSQrAutoCloseMainExecuting {
  func requireMain() { dispatchPrecondition(condition: .onQueue(.main)) }
}

enum IOSQrAutoCloseTransactionOutcome: Equatable {
  case committed, unchanged, unresolved, cancelled, denied, unavailable
}

struct IOSQrAutoCloseTransactionResult: Equatable {
  let outcome: IOSQrAutoCloseTransactionOutcome
  let publication: IOSQrAutoClosePolicyPublication
}

enum IOSQrAutoCloseCancelResult: Equatable { case closed, absent }

/// QR lifetime is a local preference. Reads and writes complete synchronously and never
/// open an operating-system authentication surface.
final class IOSQrAutoClosePreferenceTransactionCoordinator {
  typealias Completion = (IOSQrAutoCloseTransactionResult) -> Void

  private let store: IOSQrAutoClosePreferenceStoring
  private let mainExecutor: IOSQrAutoCloseMainExecuting
  private let isIntentCurrent: (IOSQrAutoCloseDisableIntent) -> Bool
  private let publish: (IOSQrAutoClosePolicyPublication) -> Void
  private var current: IOSQrAutoClosePolicyPublication?

  init(
    store: IOSQrAutoClosePreferenceStoring,
    mainExecutor: IOSQrAutoCloseMainExecuting,
    isIntentCurrent: @escaping (IOSQrAutoCloseDisableIntent) -> Bool,
    publish: @escaping (IOSQrAutoClosePolicyPublication) -> Void
  ) {
    self.store = store
    self.mainExecutor = mainExecutor
    self.isIntentCurrent = isIntentCurrent
    self.publish = publish
  }

  func read() -> IOSQrAutoClosePolicyPublication {
    mainExecutor.requireMain()
    return reconcile(store.readQrAutoClosePreference())
  }

  func set(
    id: String,
    enabled: Bool,
    expectedRevision: UInt64,
    foregroundEpoch: UInt64,
    completion: @escaping Completion
  ) throws {
    mainExecutor.requireMain()
    let publication = read()
    guard expectedRevision == publication.revision else {
      completion(IOSQrAutoCloseTransactionResult(outcome: .unchanged, publication: publication))
      return
    }
    if !enabled {
      let intent = try IOSQrAutoCloseDisableIntent(
        id: id,
        expectedRevision: expectedRevision,
        foregroundEpoch: foregroundEpoch
      )
      guard isIntentCurrent(intent) else {
        completion(IOSQrAutoCloseTransactionResult(outcome: .cancelled, publication: publication))
        return
      }
    }
    guard enabled != publication.enabled || publication.retryRequired else {
      completion(IOSQrAutoCloseTransactionResult(outcome: .unchanged, publication: publication))
      return
    }
    finish(
      enabled ? store.enableQrAutoClose() : store.disableQrAutoClose(),
      completion: completion
    )
  }

  func cancel(id _: String) -> IOSQrAutoCloseCancelResult {
    mainExecutor.requireMain()
    return .absent
  }

  func cancelAll() {
    mainExecutor.requireMain()
  }

  private func finish(
    _ commit: IOSQrAutoClosePreferenceCommit,
    completion: Completion
  ) {
    mainExecutor.requireMain()
    let publication = reconcile(commit.observation)
    let outcome: IOSQrAutoCloseTransactionOutcome
    switch commit {
    case .committed: outcome = .committed
    case .unchanged: outcome = .unchanged
    case .unresolved: outcome = .unresolved
    }
    completion(IOSQrAutoCloseTransactionResult(outcome: outcome, publication: publication))
  }

  private func reconcile(
    _ observation: IOSQrAutoClosePreferenceObservation
  ) -> IOSQrAutoClosePolicyPublication {
    if let current,
       current.policy == observation.policy,
       current.retryRequired == observation.retryRequired { return current }
    let revision = current.map { $0.revision + 1 } ?? 0
    let publication = IOSQrAutoClosePolicyPublication(
      policy: observation.policy,
      revision: revision,
      retryRequired: observation.retryRequired
    )
    current = publication
    publish(publication)
    return publication
  }
}
