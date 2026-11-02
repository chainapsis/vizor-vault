import LocalAuthentication
import Security
import XCTest
@testable import Runner

final class QrAutoClosePreferenceTransactionTests: XCTestCase {
  func testCredentialPolicyUsesDevicePasscodeOnlyRAMAccessControl() {
    XCTAssertEqual(IOSQrAutoCloseCredentialPolicy.flags, .devicePasscode)
    XCTAssertEqual(IOSQrAutoCloseCredentialPolicy.operation, .useItem)
    XCTAssertTrue(CFEqual(
      IOSQrAutoCloseCredentialPolicy.accessibility,
      kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
    ))
  }

  func testPreferenceDefaultsOffPersistsCanonicalOnAndSurvivesWalletClear() throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = IOSVaultPresentationStore(directory: directory)
    XCTAssertEqual(store.readQrAutoClosePreference(), .off)

    guard case let .committed(observation, durability) = store.enableQrAutoClose() else {
      return XCTFail("Expected committed preference")
    }
    XCTAssertEqual(observation, .on)
    XCTAssertEqual(durability, .confirmed)
    XCTAssertEqual(
      try Data(contentsOf: directory.appendingPathComponent("qr-auto-close.v1")),
      Data("VZQRAUTO1".utf8)
    )
    _ = try store.bindFresh()
    try store.clear()

    XCTAssertEqual(store.readQrAutoClosePreference(), .on)
    XCTAssertFalse(FileManager.default.fileExists(
      atPath: directory.appendingPathComponent("identity.v1").path))
  }

  func testMalformedOrNonRegularRecordIsConservativeTimedAndRetryable() throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let record = directory.appendingPathComponent("qr-auto-close.v1")
    try Data("wrong".utf8).write(to: record)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: record.path)
    let store = IOSVaultPresentationStore(directory: directory)
    XCTAssertEqual(store.readQrAutoClosePreference(), .unavailable)
    XCTAssertEqual(store.disableQrAutoClose(), .unresolved(.unavailable))

    try FileManager.default.removeItem(at: record)
    try FileManager.default.createDirectory(at: record, withIntermediateDirectories: false)
    XCTAssertEqual(store.readQrAutoClosePreference(), .unavailable)
    XCTAssertEqual(store.enableQrAutoClose(), .unresolved(.unavailable))
  }

  func testDisableFaultBeforeUnlinkLeavesCanonicalOnUnchanged() {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    var fault = false
    let store = IOSVaultPresentationStore(directory: directory, qrFault: { point in
      if fault, point == .beforeUnlink { throw IOSPresentationFailure.storage }
    })
    XCTAssertEqual(store.enableQrAutoClose(), .committed(.on, .confirmed))
    fault = true

    XCTAssertEqual(store.disableQrAutoClose(), .unchanged(.on))
    XCTAssertEqual(store.readQrAutoClosePreference(), .on)
  }

  func testDisableFaultAfterUnlinkReportsCommittedUncertainOffWithRetry() {
    for cut in [IOSQrAutoCloseStoreFaultPoint.afterUnlink, .beforeDirectorySync] {
      let directory = temporaryDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      var fault = false
      let store = IOSVaultPresentationStore(directory: directory, qrFault: { point in
        if fault, point == cut { throw IOSPresentationFailure.storage }
      })
      XCTAssertEqual(store.enableQrAutoClose(), .committed(.on, .confirmed))
      fault = true

      XCTAssertEqual(
        store.disableQrAutoClose(),
        .committed(
          IOSQrAutoClosePreferenceObservation(policy: .untimed, retryRequired: true),
          .uncertain
        )
      )
      XCTAssertEqual(store.readQrAutoClosePreference(), .off)
    }
  }

  func testEnableCommitsImmediatelyWithoutCredentialPrompt() throws {
    let fixture = Fixture(initial: .off)
    let initial = fixture.coordinator.read()
    var result: IOSQrAutoCloseTransactionResult? = nil

    try fixture.coordinator.set(
      id: Self.idA,
      enabled: true,
      expectedRevision: initial.revision,
      foregroundEpoch: 4
    ) { result = $0 }

    XCTAssertTrue(fixture.authenticator.requests.isEmpty)
    XCTAssertEqual(result?.outcome, .committed)
    XCTAssertEqual(result?.publication.enabled, true)
    XCTAssertEqual(result?.publication.revision, 1)
  }

  func testDisableKeepsOnWhilePendingAndExactDuplicatesShareOnePromptAndResult() throws {
    let fixture = Fixture(initial: .on)
    let initial = fixture.coordinator.read()
    var results: [IOSQrAutoCloseTransactionResult] = []
    for _ in 0..<2 {
      try fixture.coordinator.set(
        id: Self.idA,
        enabled: false,
        expectedRevision: initial.revision,
        foregroundEpoch: 9
      ) { results.append($0) }
    }

    XCTAssertEqual(fixture.authenticator.requests.count, 1)
    XCTAssertEqual(fixture.store.observation, .on)
    XCTAssertEqual(fixture.handoff.begins.count, 1)
    XCTAssertTrue(fixture.handoff.ends.isEmpty)
    fixture.authenticator.complete(at: 0, result: .succeeded)

    XCTAssertEqual(results.count, 2)
    XCTAssertTrue(results.allSatisfy { $0.outcome == .committed })
    XCTAssertTrue(results.allSatisfy { !$0.publication.enabled && $0.publication.revision == 1 })
    XCTAssertEqual(fixture.handoff.ends.map { $0.1 }, [.completed])
  }

  func testForeignAndLateCredentialCallbacksCannotCommitReplacement() throws {
    let fixture = Fixture(initial: .on)
    let initial = fixture.coordinator.read()
    var results: [IOSQrAutoCloseTransactionResult] = []
    try fixture.coordinator.set(
      id: Self.idA,
      enabled: false,
      expectedRevision: initial.revision,
      foregroundEpoch: 3
    ) { results.append($0) }
    let request = try XCTUnwrap(fixture.authenticator.requests.first)
    request.completion(
      try IOSQrAutoCloseDisableIntent(
        id: Self.idB,
        expectedRevision: initial.revision,
        foregroundEpoch: 3
      ),
      .succeeded
    )
    XCTAssertTrue(results.isEmpty)
    XCTAssertEqual(fixture.store.observation, .on)

    XCTAssertEqual(fixture.coordinator.cancel(id: Self.idA), .closed)
    request.completion(request.intent, .succeeded)
    XCTAssertEqual(results.map(\.outcome), [.cancelled])
    XCTAssertEqual(fixture.store.observation, .on)
  }

  func testLateCallbackCannotCommitAnIdenticalReplacementIntent() throws {
    let fixture = Fixture(initial: .on)
    let initial = fixture.coordinator.read()
    var oldOutcomes: [IOSQrAutoCloseTransactionOutcome] = []
    var newOutcomes: [IOSQrAutoCloseTransactionOutcome] = []
    try fixture.coordinator.set(
      id: Self.idA,
      enabled: false,
      expectedRevision: initial.revision,
      foregroundEpoch: 5
    ) { oldOutcomes.append($0.outcome) }
    let old = try XCTUnwrap(fixture.authenticator.requests.first)
    _ = fixture.coordinator.cancel(id: Self.idA)
    try fixture.coordinator.set(
      id: Self.idA,
      enabled: false,
      expectedRevision: initial.revision,
      foregroundEpoch: 5
    ) { newOutcomes.append($0.outcome) }

    old.completion(old.intent, .succeeded)
    XCTAssertEqual(oldOutcomes, [.cancelled])
    XCTAssertTrue(newOutcomes.isEmpty)
    XCTAssertEqual(fixture.store.disableCalls, 0)

    fixture.authenticator.complete(at: 1, result: .succeeded)
    XCTAssertEqual(newOutcomes, [.committed])
    XCTAssertEqual(fixture.store.disableCalls, 1)
  }

  func testStaleLifecycleSuccessAndTimeoutCloseHandoffWithoutStoreMutation() throws {
    let fixture = Fixture(initial: .on)
    let initial = fixture.coordinator.read()
    var outcomes: [IOSQrAutoCloseTransactionOutcome] = []
    try fixture.coordinator.set(
      id: Self.idA,
      enabled: false,
      expectedRevision: initial.revision,
      foregroundEpoch: 1
    ) { outcomes.append($0.outcome) }
    fixture.intentCurrent = false
    fixture.authenticator.complete(at: 0, result: .succeeded)
    XCTAssertEqual(outcomes, [.cancelled])
    XCTAssertEqual(fixture.store.disableCalls, 0)

    fixture.intentCurrent = true
    try fixture.coordinator.set(
      id: Self.idB,
      enabled: false,
      expectedRevision: initial.revision,
      foregroundEpoch: 2
    ) { outcomes.append($0.outcome) }
    fixture.mainExecutor.fireTimeout()
    XCTAssertEqual(outcomes, [.cancelled, .cancelled])
    XCTAssertEqual(fixture.store.observation, .on)
    XCTAssertEqual(fixture.handoff.ends.map { $0.1 }, [.revoked, .revoked])
  }

  func testPromptWaitsForAcceptedHandoffAcknowledgement() throws {
    let fixture = Fixture(initial: .on)
    fixture.handoff.acceptImmediately = false
    let initial = fixture.coordinator.read()
    var result: IOSQrAutoCloseTransactionResult? = nil

    try fixture.coordinator.set(
      id: Self.idA,
      enabled: false,
      expectedRevision: initial.revision,
      foregroundEpoch: 6
    ) { result = $0 }
    XCTAssertEqual(fixture.handoff.begins.count, 1)
    XCTAssertTrue(fixture.authenticator.requests.isEmpty)
    XCTAssertNil(result)
    XCTAssertEqual(fixture.store.observation, .on)

    fixture.handoff.reply(at: 0, accepted: true)
    XCTAssertEqual(fixture.authenticator.requests.count, 1)
    XCTAssertNil(result)
  }

  func testReentrantCancelBeforeBeginReturnsRevokesReturnedSessionWithoutPrompt() throws {
    let fixture = Fixture(initial: .on)
    let initial = fixture.coordinator.read()
    fixture.handoff.duringBegin = { _ = fixture.coordinator.cancel(id: Self.idA) }
    var result: IOSQrAutoCloseTransactionResult? = nil

    try fixture.coordinator.set(
      id: Self.idA,
      enabled: false,
      expectedRevision: initial.revision,
      foregroundEpoch: 13
    ) { result = $0 }

    XCTAssertEqual(result?.outcome, .cancelled)
    XCTAssertTrue(fixture.authenticator.requests.isEmpty)
    XCTAssertEqual(fixture.handoff.ends.map { $0.1 }, [.revoked])
    XCTAssertEqual(fixture.store.observation, .on)
  }

  func testRejectedHandoffAcknowledgementCancelsAndRevokesExactSession() throws {
    let fixture = Fixture(initial: .on)
    fixture.handoff.acceptImmediately = false
    let initial = fixture.coordinator.read()
    var result: IOSQrAutoCloseTransactionResult? = nil
    try fixture.coordinator.set(
      id: Self.idA,
      enabled: false,
      expectedRevision: initial.revision,
      foregroundEpoch: 7
    ) { result = $0 }

    fixture.handoff.reply(at: 0, accepted: false)

    XCTAssertEqual(result?.outcome, .cancelled)
    XCTAssertTrue(fixture.authenticator.requests.isEmpty)
    XCTAssertEqual(fixture.handoff.ends.map { $0.1 }, [.revoked])
    XCTAssertEqual(fixture.store.observation, .on)
  }

  func testAcceptedAcknowledgementAfterCancelOnlyRevokesHandoff() throws {
    let fixture = Fixture(initial: .on)
    fixture.handoff.acceptImmediately = false
    let initial = fixture.coordinator.read()
    var outcomes: [IOSQrAutoCloseTransactionOutcome] = []
    try fixture.coordinator.set(
      id: Self.idA,
      enabled: false,
      expectedRevision: initial.revision,
      foregroundEpoch: 8
    ) { outcomes.append($0.outcome) }

    XCTAssertEqual(fixture.coordinator.cancel(id: Self.idA), .closed)
    fixture.handoff.reply(at: 0, accepted: true)

    XCTAssertEqual(outcomes, [.cancelled])
    XCTAssertTrue(fixture.authenticator.requests.isEmpty)
    XCTAssertEqual(fixture.handoff.ends.map { $0.1 }, [.revoked])
    XCTAssertEqual(fixture.store.observation, .on)
  }

  func testLostHandoffAcknowledgementStillTimesOutFromOriginalStart() throws {
    let fixture = Fixture(initial: .on)
    fixture.handoff.acceptImmediately = false
    let initial = fixture.coordinator.read()
    var result: IOSQrAutoCloseTransactionResult? = nil
    try fixture.coordinator.set(
      id: Self.idA,
      enabled: false,
      expectedRevision: initial.revision,
      foregroundEpoch: 10
    ) { result = $0 }

    fixture.mainExecutor.fireTimeout()

    XCTAssertEqual(result?.outcome, .cancelled)
    XCTAssertTrue(fixture.authenticator.requests.isEmpty)
    XCTAssertEqual(fixture.handoff.ends.map { $0.1 }, [.revoked])
    XCTAssertEqual(fixture.store.observation, .on)
  }

  func testAuthenticatedDisableWaitsForCompletedHandoffDelivery() throws {
    let fixture = Fixture(initial: .on)
    fixture.handoff.deliverCompletedImmediately = false
    let initial = fixture.coordinator.read()
    var result: IOSQrAutoCloseTransactionResult? = nil
    try fixture.coordinator.set(
      id: Self.idA,
      enabled: false,
      expectedRevision: initial.revision,
      foregroundEpoch: 11
    ) { result = $0 }

    fixture.authenticator.complete(at: 0, result: .succeeded)
    XCTAssertNil(result)
    XCTAssertEqual(fixture.store.disableCalls, 0)
    XCTAssertEqual(fixture.store.observation, .on)
    XCTAssertEqual(fixture.handoff.ends.map { $0.1 }, [.completed])

    fixture.handoff.deliver(at: 0)
    XCTAssertEqual(result?.outcome, .committed)
    XCTAssertEqual(fixture.store.disableCalls, 1)
    XCTAssertEqual(fixture.store.observation, .off)
  }

  func testCancellationWhileCompletedDeliveryIsDeferredRevokesAndFencesLateDelivery() throws {
    let fixture = Fixture(initial: .on)
    fixture.handoff.deliverCompletedImmediately = false
    let initial = fixture.coordinator.read()
    var outcomes: [IOSQrAutoCloseTransactionOutcome] = []
    try fixture.coordinator.set(
      id: Self.idA,
      enabled: false,
      expectedRevision: initial.revision,
      foregroundEpoch: 12
    ) { outcomes.append($0.outcome) }
    fixture.authenticator.complete(at: 0, result: .succeeded)

    fixture.coordinator.cancelAll()
    fixture.handoff.deliver(at: 0)

    XCTAssertEqual(outcomes, [.cancelled])
    XCTAssertEqual(fixture.store.disableCalls, 0)
    XCTAssertEqual(fixture.store.observation, .on)
    XCTAssertEqual(fixture.handoff.ends.map { $0.1 }, [.completed, .revoked])
  }

  func testDeniedUnavailableAndCancellationLeaveAuthoritativePolicyOn() throws {
    let terminalResults: [(IOSQrAutoCloseCredentialResult, IOSQrAutoCloseTransactionOutcome)] = [
      (.denied, .denied), (.locked, .denied), (.timedOut, .unavailable),
      (.unavailable, .unavailable), (.cancelled, .cancelled),
    ]
    for (terminal, expected) in terminalResults {
      let fixture = Fixture(initial: .on)
      let initial = fixture.coordinator.read()
      var result: IOSQrAutoCloseTransactionResult? = nil
      try fixture.coordinator.set(
        id: Self.idA,
        enabled: false,
        expectedRevision: initial.revision,
        foregroundEpoch: 0
      ) { result = $0 }
      fixture.authenticator.complete(at: 0, result: terminal)
      XCTAssertEqual(result?.outcome, expected)
      XCTAssertEqual(result?.publication.enabled, true)
      XCTAssertEqual(fixture.store.disableCalls, 0)
    }
  }

  func testRevisionChangesOnlyWhenEffectiveObservationChanges() {
    let fixture = Fixture(initial: .on)
    let first = fixture.coordinator.read()
    XCTAssertEqual(first, fixture.coordinator.read())
    fixture.store.observation = .unavailable
    let unavailable = fixture.coordinator.read()
    XCTAssertEqual(unavailable.revision, first.revision + 1)
    XCTAssertTrue(unavailable.enabled)
    XCTAssertTrue(unavailable.retryRequired)
    XCTAssertEqual(fixture.publications.count, 2)
  }

  private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  }

  private static let idA = String(repeating: "a", count: 64)
  private static let idB = String(repeating: "b", count: 64)
}

private final class QrAutoCloseFakeStore: IOSQrAutoClosePreferenceStoring {
  var observation: IOSQrAutoClosePreferenceObservation
  var enableCalls = 0
  var disableCalls = 0
  init(_ observation: IOSQrAutoClosePreferenceObservation) { self.observation = observation }
  func readQrAutoClosePreference() -> IOSQrAutoClosePreferenceObservation { observation }
  func enableQrAutoClose() -> IOSQrAutoClosePreferenceCommit {
    enableCalls += 1
    observation = .on
    return .committed(observation, .confirmed)
  }
  func disableQrAutoClose() -> IOSQrAutoClosePreferenceCommit {
    disableCalls += 1
    observation = .off
    return .committed(observation, .confirmed)
  }
}

private final class QrAutoCloseFakeAuthenticator: IOSQrAutoCloseCredentialAuthenticating {
  final class Request {
    let intent: IOSQrAutoCloseDisableIntent
    let completion: (IOSQrAutoCloseDisableIntent, IOSQrAutoCloseCredentialResult) -> Void
    var cancelled = false
    init(
      intent: IOSQrAutoCloseDisableIntent,
      completion: @escaping (IOSQrAutoCloseDisableIntent, IOSQrAutoCloseCredentialResult) -> Void
    ) {
      self.intent = intent
      self.completion = completion
    }
  }
  var requests: [Request] = []
  func authenticate(
    intent: IOSQrAutoCloseDisableIntent,
    completion: @escaping (IOSQrAutoCloseDisableIntent, IOSQrAutoCloseCredentialResult) -> Void
  ) -> IOSQrAutoCloseCancellable {
    let request = Request(intent: intent, completion: completion)
    requests.append(request)
    return IOSQrAutoCloseCancellation { request.cancelled = true }
  }
  func complete(at index: Int, result: IOSQrAutoCloseCredentialResult) {
    let request = requests[index]
    request.completion(request.intent, result)
  }
}

private final class QrAutoCloseFakeMainExecutor: IOSQrAutoCloseMainExecuting {
  final class Task {
    let body: () -> Void
    var cancelled = false
    init(_ body: @escaping () -> Void) { self.body = body }
  }
  var tasks: [Task] = []
  func requireMain() {}
  func main(_ body: @escaping () -> Void) { body() }
  func timeout(
    after seconds: TimeInterval,
    _ body: @escaping () -> Void
  ) -> IOSQrAutoCloseCancellable {
    XCTAssertEqual(seconds, iosQrAutoCloseAuthenticationTimeout)
    let task = Task(body)
    tasks.append(task)
    return IOSQrAutoCloseCancellation { task.cancelled = true }
  }
  func fireTimeout() { tasks.last(where: { !$0.cancelled })?.body() }
}

private final class QrAutoCloseFakeHandoff {
  enum EndReason: Equatable { case completed, revoked }
  final class Begin {
    let intent: IOSQrAutoCloseDisableIntent
    let acknowledgement: (Bool) -> Void
    let session: Session
    init(
      intent: IOSQrAutoCloseDisableIntent,
      acknowledgement: @escaping (Bool) -> Void,
      session: Session
    ) {
      self.intent = intent
      self.acknowledgement = acknowledgement
      self.session = session
    }
  }
  final class Session: IOSQrAutoCloseCredentialHandoffSession {
    weak var owner: QrAutoCloseFakeHandoff?
    let intent: IOSQrAutoCloseDisableIntent
    var ended = false
    init(owner: QrAutoCloseFakeHandoff, intent: IOSQrAutoCloseDisableIntent) {
      self.owner = owner
      self.intent = intent
    }
    func complete(_ delivery: @escaping () -> Void) {
      guard !ended, let owner else { return }
      owner.ends.append((intent, .completed, delivery))
      if owner.deliverCompletedImmediately { delivery() }
    }
    func revoke() {
      guard !ended, let owner else { return }
      ended = true
      owner.ends.append((intent, .revoked, {}))
    }
  }
  var acceptImmediately = true
  var deliverCompletedImmediately = true
  var duringBegin: (() -> Void)?
  var begins: [Begin] = []
  var ends: [(
    IOSQrAutoCloseDisableIntent,
    EndReason,
    () -> Void
  )] = []
  func begin(
    intent: IOSQrAutoCloseDisableIntent,
    acknowledgement: @escaping (Bool) -> Void
  ) -> IOSQrAutoCloseCredentialHandoffSession {
    let session = Session(owner: self, intent: intent)
    begins.append(Begin(
      intent: intent,
      acknowledgement: acknowledgement,
      session: session
    ))
    if acceptImmediately { acknowledgement(true) }
    duringBegin?()
    return session
  }
  func reply(at index: Int, accepted: Bool) { begins[index].acknowledgement(accepted) }
  func deliver(at index: Int) { ends[index].2() }
}

private final class Fixture {
  let store: QrAutoCloseFakeStore
  let authenticator = QrAutoCloseFakeAuthenticator()
  let mainExecutor = QrAutoCloseFakeMainExecutor()
  let handoff = QrAutoCloseFakeHandoff()
  var publications: [IOSQrAutoClosePolicyPublication] = []
  var intentCurrent = true
  lazy var coordinator = IOSQrAutoClosePreferenceTransactionCoordinator(
    store: store,
    authenticator: authenticator,
    mainExecutor: mainExecutor,
    isIntentCurrent: { [weak self] _ in self?.intentCurrent == true },
    publish: { [weak self] in self?.publications.append($0) },
    beginCredentialHandoff: { [weak self] intent, acknowledgement in
      guard let self else { fatalError("Fixture released") }
      return self.handoff.begin(intent: intent, acknowledgement: acknowledgement)
    }
  )
  init(initial: IOSQrAutoClosePreferenceObservation) {
    store = QrAutoCloseFakeStore(initial)
  }
}


extension QrAutoClosePreferenceTransactionTests {
  func testDeviceCredentialClassifierOnlyCallsExplicitUserCancellationCancelled() {
    let cases: [(LAError.Code, IOSQrAutoCloseCredentialResult)] = [
      (.userCancel, .cancelled), (.authenticationFailed, .denied),
      (.biometryLockout, .locked), (.appCancel, .unavailable),
      (.systemCancel, .unavailable), (.passcodeNotSet, .unavailable),
      (.invalidContext, .unavailable), (.notInteractive, .unavailable), (.userFallback, .unavailable),
    ]
    for (code, expected) in cases {
      XCTAssertEqual(IOSQrAutoCloseCredentialAuthenticator.classify(
        NSError(domain: LAError.errorDomain, code: code.rawValue)), expected)
    }
    XCTAssertEqual(IOSQrAutoCloseCredentialAuthenticator.classify(nil), .unavailable)
  }
}
