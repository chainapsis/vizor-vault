import Foundation
import XCTest
@testable import Runner

final class SelectedScanStateTests: XCTestCase {
  private let id = String(repeating: "1", count: 64)
  private let handle = String(repeating: "3", count: 64)
  private func command(_ method: String, revision: Int64? = nil) -> IOSSelectedScanCommand {
    var map: [String: Any] = ["version": 1, "id": id, "handle": handle]
    if let revision { map["revision"] = revision }
    return IOSSelectedScanCommand.parse(method: method, arguments: map)!
  }
  private func mailbox(now: @escaping () -> TimeInterval = { 100 },
                       changed: @escaping ([String: Any]) -> Void = { _ in }) -> IOSSelectedScanMailbox {
    IOSSelectedScanMailbox(id: id, handle: handle, generation: 7, lifetime: .timed(deadline: 200), signingRound: true,
      progress: .init(unique: 1, expected: 3), now: now, changed: changed)!
  }

  func testNativeCapturedFamilyBoundsMailboxBeforePublication() {
    for signingRound in [false, true] {
      let expected: UInt32 = signingRound ? 180 : 128
      let maximumUnique: UInt32 = signingRound ? 512 : 256
      let state = IOSSelectedScanMailbox(
        id: id, handle: handle, generation: 7, lifetime: .untimed,
        signingRound: signingRound, progress: .init(unique: 1, expected: expected),
        changed: { _ in })!
      XCTAssertTrue(state.publishProgress(.init(unique: maximumUnique, expected: expected)))
      XCTAssertFalse(state.publishProgress(.init(unique: maximumUnique + 1, expected: expected)))
      var captureProofsConsumed = 0
      XCTAssertFalse(state.publishReady(
        .init(unique: maximumUnique, expected: expected + 1),
        captureClosed: { captureProofsConsumed += 1; return true }))
      XCTAssertEqual(captureProofsConsumed, 0)
      XCTAssertNil(IOSSelectedScanMailbox(
        id: id, handle: handle, generation: 7, lifetime: .untimed,
        signingRound: signingRound, progress: .init(unique: 1, expected: expected + 1),
        changed: { _ in }))
    }
  }

  func testCommandsAreExactLocalObservationMaps() {
    for method in ["readSelectedScanState", "consumeSelectedScanState"] {
      var valid: [String: Any] = ["version": 1, "id": id, "handle": handle]
      if method == "consumeSelectedScanState" { valid["revision"] = Int64(1) }
      XCTAssertNotNil(IOSSelectedScanCommand.parse(method: method, arguments: valid))
      for addition in [["extra": 1], ["generation": 7], ["version": true], ["version": 1.0],
                       ["handle": String(repeating: "0", count: 64)]] as [[String: Any]] {
        XCTAssertNil(IOSSelectedScanCommand.parse(method: method,
          arguments: valid.merging(addition) { _, new in new }))
      }
    }
    for value: Any in [true, 1.0, Int64(0), Int64(-1)] {
      XCTAssertNil(IOSSelectedScanCommand.parse(method: "consumeSelectedScanState",
        arguments: ["version": 1, "id": id, "handle": handle, "revision": value]))
    }
  }

  func testDroppedHintsAndConsumeReplyRetainExactSnapshot() {
    let state = mailbox() // Deliberately no hint listener.
    XCTAssertTrue(state.publishProgress(.init(unique: 2, expected: 3)))
    let first = state.read(command("readSelectedScanState"))!
    XCTAssertEqual(Set(first.keys), ["version", "id", "handle", "status", "revision", "phase", "consumed", "progress", "lifetime"])
    XCTAssertEqual(first["revision"] as? Int64, 2)
    XCTAssertEqual(state.consume(command("consumeSelectedScanState", revision: 1))?["status"] as? String, "changed")
    _ = state.consume(command("consumeSelectedScanState", revision: 2)) // Lost reply.
    XCTAssertEqual(state.read(command("readSelectedScanState"))?["consumed"] as? Bool, true)
    XCTAssertEqual(state.consume(command("consumeSelectedScanState", revision: 2))?["status"] as? String, "consumed")
  }

  func testReadyRequiresActualClosedReceiptAndDuplicateIsIdempotent() {
    let state = mailbox()
    XCTAssertFalse(state.publishReady(.init(unique: 3, expected: 3), captureClosed: { false }))
    XCTAssertEqual(state.phase, .scanning)
    XCTAssertTrue(state.publishReady(.init(unique: 3, expected: 3), captureClosed: { true }))
    let revision = state.revision
    var closeChecks = 0
    XCTAssertTrue(state.publishReady(.init(unique: 3, expected: 3), captureClosed: {
      closeChecks += 1
      return false
    }))
    XCTAssertEqual(closeChecks, 0)
    XCTAssertEqual(state.revision, revision)
  }

  func testFirstFailureSupersedesUnconsumedReadyButCannotBeReplaced() {
    let state = mailbox()
    XCTAssertTrue(state.publishReady(.init(unique: 3, expected: 3), captureClosed: { true }))
    XCTAssertTrue(state.publishFailure(code: "scan_native"))
    XCTAssertTrue(state.publishFailure(code: "scan_native"))
    XCTAssertFalse(state.publishFailure(code: "scan_cancelled", revoked: true))
    XCTAssertTrue(state.contractFault)
    XCTAssertFalse(state.publishProgress(.init(unique: 3, expected: 3)))
    let snapshot = state.read(command("readSelectedScanState"))!
    XCTAssertEqual(Set(snapshot.keys), ["version", "id", "handle", "status", "revision", "phase", "consumed", "code"])
    XCTAssertEqual(snapshot["code"] as? String, "scan_native")
    _ = state.consume(command("consumeSelectedScanState", revision: state.revision))
    XCTAssertEqual(state.read(command("readSelectedScanState"))?["code"] as? String, "scan_native")
    state.retire()
    XCTAssertEqual(Set(state.read(command("readSelectedScanState"))!.keys), ["version", "id", "handle", "status"])
    XCTAssertEqual(state.read(command("readSelectedScanState"))?["status"] as? String, "retired")
  }

  func testConsumedReadyRejectsConflictingFailureAsContractFaultBeforeDeadline() {
    let state = mailbox()
    XCTAssertTrue(state.publishReady(.init(unique: 3, expected: 3), captureClosed: { true }))
    XCTAssertEqual(state.consume(command("consumeSelectedScanState", revision: state.revision))?["status"] as? String,
                   "consumed")
    XCTAssertFalse(state.publishFailure(code: "scan_native"))
    XCTAssertTrue(state.contractFault)
    XCTAssertEqual(state.phase, .scanReady)
  }

  func testSelectedObservationNeverExtendsCapturedLifetime() {
    var time: TimeInterval = 100
    let state = mailbox(now: { time })
    time = 150
    let snapshot = state.read(command("readSelectedScanState"))!
    let lifetime = snapshot["lifetime"] as! [String: Any]
    XCTAssertEqual(lifetime["remainingMs"] as? UInt32, 50_000)
    XCTAssertFalse(state.publishProgress(.init(unique: 3, expected: 2)))
    XCTAssertFalse(state.publishProgress(.init(unique: 0, expected: 3)))
    let wrong = IOSSelectedScanCommand.parse(method: "readSelectedScanState",
      arguments: ["version": 1, "id": id, "handle": String(repeating: "4", count: 64)])!
    XCTAssertNil(state.read(wrong))
  }

  func testProgressCountsUseIndependentPositiveCappedDomains() throws {
    func state(unique: UInt32, expected: UInt32) -> IOSSelectedScanMailbox? {
      IOSSelectedScanMailbox(
        id: id, handle: handle, generation: 7, lifetime: .timed(deadline: 200), signingRound: true,
        progress: .init(unique: unique, expected: expected), now: { 100 }, changed: { _ in })
    }

    XCTAssertNil(state(unique: 0, expected: 1))
    XCTAssertNil(state(unique: 1, expected: 0))
    XCTAssertNil(state(unique: 0, expected: 0))
    XCTAssertNil(state(unique: 513, expected: 180))
    XCTAssertNil(state(unique: 512, expected: 181))

    let beyondSourceCount = try XCTUnwrap(state(unique: 181, expected: 180))
    XCTAssertTrue(beyondSourceCount.publishProgress(.init(unique: 512, expected: 180)))
    XCTAssertEqual(beyondSourceCount.currentProgress, .init(unique: 512, expected: 180))
    let revision = beyondSourceCount.revision
    XCTAssertTrue(beyondSourceCount.publishProgress(.init(unique: 512, expected: 180)))
    XCTAssertEqual(beyondSourceCount.revision, revision)
    XCTAssertFalse(beyondSourceCount.publishProgress(.init(unique: 511, expected: 180)))
  }

  func testConsumedReadyReconcilesExpiredBeforeReadOrConsume() {
    var time: TimeInterval = 100
    var hints: [Int64] = []
    let state = mailbox(now: { time }, changed: { hints.append($0["revision"] as! Int64) })
    XCTAssertTrue(state.publishReady(.init(unique: 3, expected: 3), captureClosed: { true }))
    let readyRevision = state.revision
    XCTAssertEqual(state.consume(command("consumeSelectedScanState", revision: readyRevision))?["status"] as? String,
                   "consumed")
    time = 200
    XCTAssertEqual(state.consume(command("consumeSelectedScanState", revision: readyRevision))?["status"] as? String,
                   "changed")
    let expired = state.read(command("readSelectedScanState"))!
    XCTAssertEqual(expired["revision"] as? Int64, readyRevision + 1)
    XCTAssertEqual(expired["phase"] as? String, "error")
    XCTAssertEqual(expired["code"] as? String, "expired")
    XCTAssertNil(expired["lifetime"])
    XCTAssertEqual(hints.last, readyRevision + 1)
  }

  func testDeadlineShorteningAdvancesRevisionButElapsedTimeDoesNot() {
    var time: TimeInterval = 100
    let state = mailbox(now: { time })
    let initial = state.revision
    time = 110
    XCTAssertTrue(state.publishProgress(.init(unique: 1, expected: 3)))
    XCTAssertEqual(state.revision, initial)
    XCTAssertTrue(state.publishProgress(
      .init(unique: 1, expected: 3), lifetime: .timed(deadline: 150)))
    XCTAssertEqual(state.revision, initial + 1)
    let remaining = (state.read(command("readSelectedScanState"))!["lifetime"] as! [String: Any])["remainingMs"] as? UInt32
    XCTAssertEqual(remaining, 40_000)
    XCTAssertFalse(state.publishProgress(
      .init(unique: 1, expected: 3), lifetime: .untimed))
  }

  func testElapsedScanningDeadlineWinsAtProgressPublicationBoundary() {
    var time: TimeInterval = 100
    let state = mailbox(now: { time })
    time = 200
    XCTAssertTrue(state.publishProgress(.init(unique: 2, expected: 3)))
    XCTAssertEqual(state.phase, .error)
    XCTAssertEqual(state.revision, 2)
    XCTAssertEqual(state.read(command("readSelectedScanState"))?["code"] as? String, "expired")
  }

  func testAlreadyElapsedShortenedDeadlinePublishesOnlyExpiryRevision() {
    var time: TimeInterval = 100
    var hints: [Int64] = []
    let state = mailbox(now: { time }, changed: { hints.append($0["revision"] as! Int64) })
    time = 120
    XCTAssertTrue(state.publishProgress(
      .init(unique: 2, expected: 3), lifetime: .timed(deadline: 110)))
    XCTAssertEqual(state.phase, .error)
    XCTAssertEqual(state.revision, 2)
    XCTAssertEqual(hints, [2])
    XCTAssertEqual(state.consume(command("consumeSelectedScanState", revision: 1))?["status"] as? String,
                   "changed")
  }

  func testEarlierFailurePrecedesLaterDeadlineExpiry() {
    var time: TimeInterval = 100
    let state = mailbox(now: { time })
    XCTAssertTrue(state.publishFailure(code: "scan_native"))
    let failureRevision = state.revision
    time = 250
    let snapshot = state.read(command("readSelectedScanState"))!
    XCTAssertEqual(snapshot["revision"] as? Int64, failureRevision)
    XCTAssertEqual(snapshot["code"] as? String, "scan_native")
    XCTAssertFalse(state.contractFault)
  }

  func testUntimedMailboxIsUnchangedByTimeAndAcceptsOnlyUntimedTightening() {
    var time: TimeInterval = 100
    let state = IOSSelectedScanMailbox(
      id: id, handle: handle, generation: 7, lifetime: .untimed, signingRound: true,
      progress: .init(unique: 1, expected: 3), now: { time }, changed: { _ in })!
    time = 10_000
    XCTAssertEqual(state.read(command("readSelectedScanState"))?["revision"] as? Int64, 1)
    XCTAssertTrue(state.publishProgress(.init(unique: 1, expected: 3), lifetime: .untimed))
    XCTAssertEqual(state.revision, 1)
    XCTAssertFalse(state.publishProgress(
      .init(unique: 1, expected: 3), lifetime: .timed(deadline: 20_000)))
  }

  func testRetiredMailboxDoesNotCreateLateExpiryRevision() {
    var time: TimeInterval = 100
    let state = mailbox(now: { time })
    state.retire()
    time = 250
    XCTAssertFalse(state.publishProgress(.init(unique: 2, expected: 3)))
    XCTAssertEqual(state.revision, 1)
    XCTAssertEqual(state.read(command("readSelectedScanState"))?["status"] as? String, "retired")
  }
}
