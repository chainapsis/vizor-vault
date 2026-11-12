import XCTest
@testable import Runner

final class QrAutoClosePreferenceTransactionTests: XCTestCase {
  func testPreferenceDefaultsOffAndPersistsCanonicalOn() throws {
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
    XCTAssertEqual(store.readQrAutoClosePreference(), .on)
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

  func testEnableCommitsSynchronously() throws {
    let fixture = Fixture(initial: .off)
    let initial = fixture.coordinator.read()
    var result: IOSQrAutoCloseTransactionResult? = nil

    try fixture.coordinator.set(
      id: Self.idA,
      enabled: true,
      expectedRevision: initial.revision,
      foregroundEpoch: 4
    ) { result = $0 }

    XCTAssertEqual(result?.outcome, .committed)
    XCTAssertEqual(result?.publication.enabled, true)
    XCTAssertEqual(result?.publication.revision, 1)
    XCTAssertEqual(fixture.store.enableCalls, 1)
  }

  func testDisableCommitsSynchronouslyWithExactIntentGuard() throws {
    let fixture = Fixture(initial: .on)
    let initial = fixture.coordinator.read()
    var guardedIntent: IOSQrAutoCloseDisableIntent? = nil
    fixture.intentGuard = {
      guardedIntent = $0
      return true
    }
    var result: IOSQrAutoCloseTransactionResult? = nil

    try fixture.coordinator.set(
      id: Self.idA,
      enabled: false,
      expectedRevision: initial.revision,
      foregroundEpoch: 9
    ) { result = $0 }

    XCTAssertEqual(
      guardedIntent,
      try IOSQrAutoCloseDisableIntent(
        id: Self.idA,
        expectedRevision: initial.revision,
        foregroundEpoch: 9
      )
    )
    XCTAssertEqual(result?.outcome, .committed)
    XCTAssertEqual(result?.publication.enabled, false)
    XCTAssertEqual(result?.publication.revision, 1)
    XCTAssertEqual(fixture.store.disableCalls, 1)
  }

  func testStaleDisableIntentCannotCommit() throws {
    let fixture = Fixture(initial: .on)
    fixture.intentGuard = { _ in false }
    let initial = fixture.coordinator.read()
    var result: IOSQrAutoCloseTransactionResult? = nil

    try fixture.coordinator.set(
      id: Self.idA,
      enabled: false,
      expectedRevision: initial.revision,
      foregroundEpoch: 3
    ) { result = $0 }

    XCTAssertEqual(result?.outcome, .cancelled)
    XCTAssertEqual(result?.publication, initial)
    XCTAssertEqual(fixture.store.disableCalls, 0)
    XCTAssertEqual(fixture.store.observation, .on)
  }

  func testInvalidDisableIntentThrowsBeforeStoreMutation() {
    let fixture = Fixture(initial: .on)
    let initial = fixture.coordinator.read()

    XCTAssertThrowsError(try fixture.coordinator.set(
      id: "not-an-intent-id",
      enabled: false,
      expectedRevision: initial.revision,
      foregroundEpoch: 3,
      completion: { _ in XCTFail("Invalid intent must not complete") }
    ))
    XCTAssertEqual(fixture.store.disableCalls, 0)
  }

  func testStaleRevisionAndMatchingStableValueRemainUnchanged() throws {
    let fixture = Fixture(initial: .on)
    let initial = fixture.coordinator.read()
    var outcomes: [IOSQrAutoCloseTransactionOutcome] = []

    try fixture.coordinator.set(
      id: Self.idA,
      enabled: false,
      expectedRevision: initial.revision + 1,
      foregroundEpoch: 1
    ) { outcomes.append($0.outcome) }
    try fixture.coordinator.set(
      id: Self.idA,
      enabled: true,
      expectedRevision: initial.revision,
      foregroundEpoch: 1
    ) { outcomes.append($0.outcome) }

    XCTAssertEqual(outcomes, [.unchanged, .unchanged])
    XCTAssertEqual(fixture.store.enableCalls, 0)
    XCTAssertEqual(fixture.store.disableCalls, 0)
  }

  func testRetryableMatchingValueStillAttemptsStoreCommit() throws {
    let fixture = Fixture(initial: .unavailable)
    let initial = fixture.coordinator.read()
    var result: IOSQrAutoCloseTransactionResult? = nil

    try fixture.coordinator.set(
      id: Self.idA,
      enabled: true,
      expectedRevision: initial.revision,
      foregroundEpoch: 2
    ) { result = $0 }

    XCTAssertEqual(result?.outcome, .committed)
    XCTAssertEqual(fixture.store.enableCalls, 1)
    XCTAssertEqual(result?.publication.retryRequired, false)
  }

  func testCancelAPIsHaveNoPendingTransaction() {
    let fixture = Fixture(initial: .on)
    _ = fixture.coordinator.read()

    XCTAssertEqual(fixture.coordinator.cancel(id: Self.idA), .absent)
    fixture.coordinator.cancelAll()
    XCTAssertEqual(fixture.store.enableCalls, 0)
    XCTAssertEqual(fixture.store.disableCalls, 0)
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
}

private final class QrAutoCloseFakeStore: IOSQrAutoClosePreferenceStoring {
  var observation: IOSQrAutoClosePreferenceObservation
  var enableCalls = 0
  var disableCalls = 0

  init(_ observation: IOSQrAutoClosePreferenceObservation) {
    self.observation = observation
  }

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

private final class QrAutoCloseFakeMainExecutor: IOSQrAutoCloseMainExecuting {
  func requireMain() {}
}

private final class Fixture {
  let store: QrAutoCloseFakeStore
  let mainExecutor = QrAutoCloseFakeMainExecutor()
  var publications: [IOSQrAutoClosePolicyPublication] = []
  var intentGuard: (IOSQrAutoCloseDisableIntent) -> Bool = { _ in true }

  lazy var coordinator = IOSQrAutoClosePreferenceTransactionCoordinator(
    store: store,
    mainExecutor: mainExecutor,
    isIntentCurrent: { [weak self] in self?.intentGuard($0) == true },
    publish: { [weak self] in self?.publications.append($0) }
  )

  init(initial: IOSQrAutoClosePreferenceObservation) {
    store = QrAutoCloseFakeStore(initial)
  }
}
