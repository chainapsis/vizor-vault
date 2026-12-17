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
  private func mailbox(changed: @escaping ([String: Any]) -> Void = { _ in }) -> IOSSelectedScanMailbox {
    IOSSelectedScanMailbox(id: id, handle: handle, generation: 7, signingRound: true, progress: .init(unique: 1, expected: 3), changed: changed)!
  }

  func testNativeCapturedFamilyBoundsMailboxBeforePublication() {
    for signingRound in [false, true] {
      // This mailbox carries both ordinary and PQ progress. Rust enforces
      // the smaller ordinary limit before publishing to the shared mailbox.
      let expected: UInt32 = signingRound ? 256 : 128
      let maximumUnique: UInt32 = signingRound ? 512 : 256
      let state = IOSSelectedScanMailbox(id: id, handle: handle, generation: 7, signingRound: signingRound, progress: .init(unique: 1, expected: expected), changed: { _ in })!
      XCTAssertTrue(state.publishProgress(.init(unique: maximumUnique, expected: expected)))
      XCTAssertFalse(state.publishProgress(.init(unique: maximumUnique + 1, expected: expected)))
      var captureProofsConsumed = 0
      XCTAssertFalse(state.publishReady(
        .init(unique: maximumUnique, expected: expected + 1),
        captureClosed: { captureProofsConsumed += 1; return true }))
      XCTAssertEqual(captureProofsConsumed, 0)
      XCTAssertNil(IOSSelectedScanMailbox(id: id, handle: handle, generation: 7, signingRound: signingRound, progress: .init(unique: 1, expected: expected + 1), changed: { _ in }))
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
    XCTAssertEqual(Set(first.keys), ["version", "id", "handle", "status", "revision", "phase", "consumed", "progress"])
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

  func testConsumedReadyRejectsConflictingFailureAsContractFault() {
    let state = mailbox()
    XCTAssertTrue(state.publishReady(.init(unique: 3, expected: 3), captureClosed: { true }))
    XCTAssertEqual(state.consume(command("consumeSelectedScanState", revision: state.revision))?["status"] as? String,
                   "consumed")
    XCTAssertFalse(state.publishFailure(code: "scan_native"))
    XCTAssertTrue(state.contractFault)
    XCTAssertEqual(state.phase, .scanReady)
  }

  func testSelectedObservationPreservesProgressAndExactBinding() {
    let state = mailbox()
    XCTAssertFalse(state.publishProgress(.init(unique: 3, expected: 2)))
    XCTAssertFalse(state.publishProgress(.init(unique: 0, expected: 3)))
    let wrong = IOSSelectedScanCommand.parse(method: "readSelectedScanState",
      arguments: ["version": 1, "id": id, "handle": String(repeating: "4", count: 64)])!
    XCTAssertNil(state.read(wrong))
  }

  func testProgressCountsUseIndependentPositiveCappedDomains() throws {
    func state(unique: UInt32, expected: UInt32) -> IOSSelectedScanMailbox? {
      IOSSelectedScanMailbox(id: id, handle: handle, generation: 7, signingRound: true, progress: .init(unique: unique, expected: expected), changed: { _ in })
    }

    XCTAssertNil(state(unique: 0, expected: 1))
    XCTAssertNil(state(unique: 1, expected: 0))
    XCTAssertNil(state(unique: 0, expected: 0))
    XCTAssertNil(state(unique: 513, expected: 180))
    XCTAssertNotNil(state(unique: 512, expected: 181))
    XCTAssertNotNil(state(unique: 512, expected: 256))
    XCTAssertNil(state(unique: 513, expected: 256))
    XCTAssertNil(state(unique: 512, expected: 257))

    let beyondSourceCount = try XCTUnwrap(state(unique: 181, expected: 180))
    XCTAssertTrue(beyondSourceCount.publishProgress(.init(unique: 512, expected: 180)))
    XCTAssertEqual(beyondSourceCount.currentProgress, .init(unique: 512, expected: 180))
    let revision = beyondSourceCount.revision
    XCTAssertTrue(beyondSourceCount.publishProgress(.init(unique: 512, expected: 180)))
    XCTAssertEqual(beyondSourceCount.revision, revision)
    XCTAssertFalse(beyondSourceCount.publishProgress(.init(unique: 511, expected: 180)))
  }

  func testConsumedReadyRemainsStableUntilItsOwnerRetires() {
    var hints: [Int64] = []
    let state = mailbox(changed: { hints.append($0["revision"] as! Int64) })
    XCTAssertTrue(state.publishReady(.init(unique: 3, expected: 3), captureClosed: { true }))
    let readyRevision = state.revision
    for _ in 0..<3 {
      XCTAssertEqual(state.consume(command("consumeSelectedScanState", revision: readyRevision))?["status"] as? String, "consumed")
      let snapshot = state.read(command("readSelectedScanState"))!
      XCTAssertEqual(snapshot["revision"] as? Int64, readyRevision)
      XCTAssertEqual(snapshot["phase"] as? String, "scanReady")
      XCTAssertNil(snapshot["lifetime"])
    }
    XCTAssertEqual(hints, [readyRevision])
    state.retire()
    XCTAssertEqual(state.read(command("readSelectedScanState"))?["status"] as? String, "retired")
  }



  func testProgressPublicationAdvancesOnlyForNewProgress() {
    let state = mailbox()
    XCTAssertTrue(state.publishProgress(.init(unique: 2, expected: 3)))
    XCTAssertEqual(state.phase, .scanning)
    XCTAssertEqual(state.revision, 2)
    XCTAssertTrue(state.publishProgress(.init(unique: 2, expected: 3)))
    XCTAssertEqual(state.revision, 2)
  }



  func testFirstFailureRemainsStable() {
    let state = mailbox()
    XCTAssertTrue(state.publishFailure(code: "scan_native"))
    let failureRevision = state.revision
    let snapshot = state.read(command("readSelectedScanState"))!
    XCTAssertEqual(snapshot["revision"] as? Int64, failureRevision)
    XCTAssertEqual(snapshot["code"] as? String, "scan_native")
    XCTAssertFalse(state.contractFault)
  }

  func testOnlyUnifiedRefusalsCanStartANumericFailure() {
    for status: UInt32 in [12, 17, 18, 32, 33, 35] {
      let state = mailbox()
      XCTAssertFalse(state.publishFailure(code: "native", nativeStatus: status))
      XCTAssertTrue(state.contractFault)
      XCTAssertNil(state.read(command("readSelectedScanState"))?["nativeStatus"])
    }
  }

  func testNumericFailureRetainsTheFirstTerminalCauseAndRevision() {
    let state = mailbox()
    XCTAssertTrue(state.publishFailure(code: "native", nativeStatus: 21))
    let revision = state.revision
    XCTAssertTrue(state.publishFailure(code: "native", nativeStatus: 21))
    XCTAssertEqual(state.revision, revision)
    XCTAssertFalse(state.publishFailure(code: "native", nativeStatus: 32))
    XCTAssertTrue(state.contractFault)
    let snapshot = state.read(command("readSelectedScanState"))!
    XCTAssertEqual(Set(snapshot.keys), ["version", "id", "handle", "status", "revision", "phase", "consumed", "nativeStatus"])
    XCTAssertEqual(snapshot["nativeStatus"] as? UInt32, 21)
    XCTAssertNil(snapshot["code"])
    _ = state.consume(command("consumeSelectedScanState", revision: revision))
    XCTAssertEqual(state.read(command("readSelectedScanState"))?["nativeStatus"] as? UInt32, 21)
    XCTAssertEqual(state.revision, revision)
  }



  func testRetiredMailboxRejectsLateProgress() {
    let state = mailbox()
    state.retire()
    XCTAssertFalse(state.publishProgress(.init(unique: 2, expected: 3)))
    XCTAssertEqual(state.revision, 1)
    XCTAssertEqual(state.read(command("readSelectedScanState"))?["status"] as? String, "retired")
  }
}
