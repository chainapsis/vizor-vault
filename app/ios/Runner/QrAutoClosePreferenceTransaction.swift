import Foundation
import LocalAuthentication
import Security

let iosQrAutoCloseAuthenticationTimeout: TimeInterval = 120
var iosQrAutoClosePromptReason: String { IOSNativeCopy.qrAutoCloseAuthenticationReason }

enum IOSQrAutoCloseCredentialPolicy {
  static var accessibility: CFString { kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly }
  static let flags = SecAccessControlCreateFlags.devicePasscode
  static let operation = LAAccessControlOperation.useItem
}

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

enum IOSQrAutoCloseCredentialResult: Equatable {
  case succeeded, cancelled, denied, locked, timedOut, unavailable
}

protocol IOSQrAutoCloseCancellable: AnyObject {
  func cancel()
}

final class IOSQrAutoCloseCancellation: IOSQrAutoCloseCancellable {
  private var body: (() -> Void)?
  init(_ body: @escaping () -> Void) { self.body = body }
  func cancel() { body?(); body = nil }
  deinit { cancel() }
}

protocol IOSQrAutoCloseCredentialAuthenticating {
  func authenticate(
    intent: IOSQrAutoCloseDisableIntent,
    completion: @escaping (IOSQrAutoCloseDisableIntent, IOSQrAutoCloseCredentialResult) -> Void
  ) -> IOSQrAutoCloseCancellable
}

final class IOSQrAutoCloseCredentialAuthenticator: IOSQrAutoCloseCredentialAuthenticating {
  func authenticate(
    intent: IOSQrAutoCloseDisableIntent,
    completion: @escaping (IOSQrAutoCloseDisableIntent, IOSQrAutoCloseCredentialResult) -> Void
  ) -> IOSQrAutoCloseCancellable {
    let cancel = IOSDeviceCredentialPrompt.authenticate(reason: iosQrAutoClosePromptReason) { result in
      completion(intent, result)
    }
    return IOSQrAutoCloseCancellation(cancel)
  }

  static func classify(_ error: Error?) -> IOSQrAutoCloseCredentialResult {
    guard let error = error as? LAError else { return .unavailable }
    switch error.code {
    case .userCancel:
      return .cancelled
    case .authenticationFailed:
      return .denied
    case .biometryLockout:
      return .locked
    case .appCancel, .systemCancel, .invalidContext, .passcodeNotSet, .notInteractive, .biometryNotAvailable:
      return .unavailable
    default:
      return .unavailable
    }
  }
}

/// Fresh passcode-only prompt. Clients retain their own intent and commit boundary.
enum IOSDeviceCredentialPrompt {
  static func authenticate(reason: String,
    completion: @escaping (IOSQrAutoCloseCredentialResult) -> Void) -> () -> Void {
    let context = LAContext()
    var creationError: Unmanaged<CFError>?
    guard let accessControl = SecAccessControlCreateWithFlags(nil,
      IOSQrAutoCloseCredentialPolicy.accessibility, IOSQrAutoCloseCredentialPolicy.flags, &creationError) else {
      if let creationError { _ = creationError.takeRetainedValue() }
      completion(.unavailable)
      return { context.invalidate() }
    }
    context.evaluateAccessControl(accessControl, operation: IOSQrAutoCloseCredentialPolicy.operation,
      localizedReason: reason) { succeeded, error in
      completion(succeeded ? .succeeded : IOSQrAutoCloseCredentialAuthenticator.classify(error))
    }
    return { context.invalidate() }
  }
}

protocol IOSQrAutoCloseMainExecuting {
  func requireMain()
  func main(_ body: @escaping () -> Void)
  func timeout(after seconds: TimeInterval, _ body: @escaping () -> Void) -> IOSQrAutoCloseCancellable
}

final class IOSQrAutoCloseMainExecutor: IOSQrAutoCloseMainExecuting {
  func requireMain() { dispatchPrecondition(condition: .onQueue(.main)) }
  func main(_ body: @escaping () -> Void) {
    if Thread.isMainThread { body() } else { DispatchQueue.main.async(execute: body) }
  }
  func timeout(
    after seconds: TimeInterval,
    _ body: @escaping () -> Void
  ) -> IOSQrAutoCloseCancellable {
    let item = DispatchWorkItem(block: body)
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    return IOSQrAutoCloseCancellation { item.cancel() }
  }
}

enum IOSQrAutoCloseTransactionOutcome: Equatable {
  case committed, unchanged, unresolved, cancelled, denied, unavailable
}

struct IOSQrAutoCloseTransactionResult: Equatable {
  let outcome: IOSQrAutoCloseTransactionOutcome
  let publication: IOSQrAutoClosePolicyPublication
}

enum IOSQrAutoCloseCancelResult: Equatable { case closed, absent }

protocol IOSQrAutoCloseCredentialHandoffSession: AnyObject {
  func complete(_ delivery: @escaping () -> Void)
  func revoke()
}

final class IOSQrAutoClosePreferenceTransactionCoordinator {
  typealias Completion = (IOSQrAutoCloseTransactionResult) -> Void

  private final class Pending {
    let intent: IOSQrAutoCloseDisableIntent
    var completions: [Completion]
    var prompt: IOSQrAutoCloseCancellable?
    var timeout: IOSQrAutoCloseCancellable?
    var handoffSession: IOSQrAutoCloseCredentialHandoffSession?
    var earlyHandoffAcknowledgement: Bool?
    var beginResolved = false
    var handoffAccepted = false
    var handoffEnded = false
    var handoffCompletionRequested = false
    var authenticationTerminal = false
    init(intent: IOSQrAutoCloseDisableIntent, completion: @escaping Completion) {
      self.intent = intent
      self.completions = [completion]
    }
  }

  private let store: IOSQrAutoClosePreferenceStoring
  private let authenticator: IOSQrAutoCloseCredentialAuthenticating
  private let mainExecutor: IOSQrAutoCloseMainExecuting
  private let isIntentCurrent: (IOSQrAutoCloseDisableIntent) -> Bool
  private let publish: (IOSQrAutoClosePolicyPublication) -> Void
  private let beginCredentialHandoff: (
    IOSQrAutoCloseDisableIntent,
    @escaping (Bool) -> Void
  ) -> IOSQrAutoCloseCredentialHandoffSession
  private var current: IOSQrAutoClosePolicyPublication?
  private var pending: Pending?

  init(
    store: IOSQrAutoClosePreferenceStoring,
    authenticator: IOSQrAutoCloseCredentialAuthenticating,
    mainExecutor: IOSQrAutoCloseMainExecuting,
    isIntentCurrent: @escaping (IOSQrAutoCloseDisableIntent) -> Bool,
    publish: @escaping (IOSQrAutoClosePolicyPublication) -> Void,
    beginCredentialHandoff: @escaping (
      IOSQrAutoCloseDisableIntent,
      @escaping (Bool) -> Void
    ) -> IOSQrAutoCloseCredentialHandoffSession
  ) {
    self.store = store
    self.authenticator = authenticator
    self.mainExecutor = mainExecutor
    self.isIntentCurrent = isIntentCurrent
    self.publish = publish
    self.beginCredentialHandoff = beginCredentialHandoff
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
    if enabled {
      cancelPending(outcome: .cancelled)
      guard !publication.enabled || publication.retryRequired else {
        completion(IOSQrAutoCloseTransactionResult(outcome: .unchanged, publication: publication))
        return
      }
      finish(store.enableQrAutoClose(), completions: [completion])
      return
    }
    guard publication.enabled else {
      completion(IOSQrAutoCloseTransactionResult(outcome: .unchanged, publication: publication))
      return
    }

    let intent = try IOSQrAutoCloseDisableIntent(
      id: id,
      expectedRevision: expectedRevision,
      foregroundEpoch: foregroundEpoch
    )
    if let active = pending {
      if active.intent == intent { active.completions.append(completion) }
      else { completion(IOSQrAutoCloseTransactionResult(outcome: .unchanged, publication: publication)) }
      return
    }

    let request = Pending(intent: intent, completion: completion)
    pending = request
    request.timeout = mainExecutor.timeout(after: iosQrAutoCloseAuthenticationTimeout) { [weak self, weak request] in
      guard let self, let request else { return }
      self.mainExecutor.requireMain()
      if self.pending === request { self.settle(request, outcome: .cancelled) }
    }
    let session = beginCredentialHandoff(intent) { [weak self, weak request] accepted in
      guard let request else { return }
      guard let self else { return }
      self.receiveHandoffAcknowledgement(request, accepted: accepted)
    }
    if pending === request {
      request.handoffSession = session
      if let accepted = request.earlyHandoffAcknowledgement {
        request.earlyHandoffAcknowledgement = nil
        receiveHandoffAcknowledgement(request, accepted: accepted)
      }
    } else {
      session.revoke()
    }
  }

  func cancel(id: String) -> IOSQrAutoCloseCancelResult {
    mainExecutor.requireMain()
    guard let active = pending, active.intent.id == id else { return .absent }
    settle(active, outcome: .cancelled)
    return .closed
  }

  func cancelAll() {
    mainExecutor.requireMain()
    cancelPending(outcome: .cancelled)
  }

  private func receiveCredential(
    request: Pending,
    intent: IOSQrAutoCloseDisableIntent,
    result: IOSQrAutoCloseCredentialResult
  ) {
    mainExecutor.main { [weak self] in
      guard let self else { return }
      self.mainExecutor.requireMain()
      guard let active = self.pending,
            active === request,
            active.intent == intent else { return }
      guard !active.authenticationTerminal else { return }
      active.authenticationTerminal = true
      active.prompt?.cancel()
      active.prompt = nil
      switch result {
      case .succeeded:
        guard self.isIntentCurrent(intent), self.current?.revision == intent.expectedRevision else {
          self.settle(active, outcome: .cancelled)
          return
        }
        self.completeHandoff(active) { [weak self, weak active] in
          guard let self, let active else { return }
          guard self.pending === active,
                self.isIntentCurrent(intent),
                self.current?.revision == intent.expectedRevision else {
            if self.pending === active { self.settle(active, outcome: .cancelled) }
            return
          }
          let completions = active.completions
          self.close(active, revokeHandoff: false)
          self.finish(self.store.disableQrAutoClose(), completions: completions)
        }
      case .cancelled:
        self.completeHandoff(active) { [weak self, weak active] in
          guard let self, let active, self.pending === active else { return }
          self.settle(active, outcome: .cancelled, revokeHandoff: false)
        }
      case .denied, .locked:
        self.completeHandoff(active) { [weak self, weak active] in
          guard let self, let active, self.pending === active else { return }
          self.settle(active, outcome: .denied, revokeHandoff: false)
        }
      case .unavailable, .timedOut:
        self.completeHandoff(active) { [weak self, weak active] in
          guard let self, let active, self.pending === active else { return }
          self.settle(active, outcome: .unavailable, revokeHandoff: false)
        }
      }
    }
  }

  private func receiveHandoffAcknowledgement(_ request: Pending, accepted: Bool) {
    mainExecutor.main { [weak self] in
      guard let self else { return }
      self.mainExecutor.requireMain()
      guard let session = request.handoffSession else {
        if request.earlyHandoffAcknowledgement == nil {
          request.earlyHandoffAcknowledgement = accepted
        }
        return
      }
      guard !request.beginResolved else { return }
      request.beginResolved = true
      guard accepted else {
        if self.pending === request { self.settle(request, outcome: .cancelled) }
        return
      }
      request.handoffAccepted = true
      guard self.pending === request else {
        session.revoke()
        request.handoffEnded = true
        return
      }
      guard self.isIntentCurrent(request.intent),
            self.current?.revision == request.intent.expectedRevision else {
        self.settle(request, outcome: .cancelled)
        return
      }
      let prompt = self.authenticator.authenticate(intent: request.intent) { [weak self, weak request] intent, result in
        guard let request else { return }
        self?.receiveCredential(request: request, intent: intent, result: result)
      }
      if self.pending === request { request.prompt = prompt } else { prompt.cancel() }
    }
  }

  private func finish(
    _ commit: IOSQrAutoClosePreferenceCommit,
    completions: [Completion]
  ) {
    mainExecutor.requireMain()
    let publication = reconcile(commit.observation)
    let outcome: IOSQrAutoCloseTransactionOutcome
    switch commit {
    case .committed: outcome = .committed
    case .unchanged: outcome = .unchanged
    case .unresolved: outcome = .unresolved
    }
    let result = IOSQrAutoCloseTransactionResult(outcome: outcome, publication: publication)
    completions.forEach { $0(result) }
  }

  private func settle(
    _ active: Pending,
    outcome: IOSQrAutoCloseTransactionOutcome,
    revokeHandoff: Bool = true
  ) {
    mainExecutor.requireMain()
    let completions = active.completions
    close(active, revokeHandoff: revokeHandoff)
    let publication = current ?? read()
    let result = IOSQrAutoCloseTransactionResult(outcome: outcome, publication: publication)
    completions.forEach { $0(result) }
  }

  private func close(
    _ active: Pending,
    revokeHandoff: Bool
  ) {
    guard pending === active else { return }
    pending = nil
    active.timeout?.cancel()
    active.prompt?.cancel()
    if revokeHandoff { self.revokeHandoff(active) }
  }

  private func completeHandoff(
    _ active: Pending,
    delivery: @escaping () -> Void
  ) {
    guard active.handoffAccepted,
          !active.handoffEnded,
          !active.handoffCompletionRequested else { return }
    active.handoffCompletionRequested = true
    guard let session = active.handoffSession else { return }
    session.complete { [weak self, weak active] in
      guard let self, let active else { return }
      self.mainExecutor.main {
        self.mainExecutor.requireMain()
        guard !active.handoffEnded else { return }
        active.handoffEnded = true
        delivery()
      }
    }
  }

  private func revokeHandoff(_ active: Pending) {
    guard !active.handoffEnded else { return }
    active.handoffEnded = true
    active.handoffSession?.revoke()
  }

  private func cancelPending(outcome: IOSQrAutoCloseTransactionOutcome) {
    if let pending { settle(pending, outcome: outcome) }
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
