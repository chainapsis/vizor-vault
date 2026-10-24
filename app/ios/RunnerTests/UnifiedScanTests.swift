import Foundation
import XCTest
@testable import Runner

final class UnifiedScanTests: XCTestCase {
  private let id = String(repeating: "1", count: 64)
  private let handle = String(repeating: "2", count: 64)
  private let selected = String(repeating: "3", count: 64)

  private func command(_ extra: [String: Any] = [:]) -> [String: Any] {
    ["version": 1, "id": id, "handle": handle, "generation": Int64(7)]
      .merging(extra) { _, new in new }
  }

  private func token(_ seed: UInt8) -> VaultNativeToken {
    var value = VaultNativeToken()
    _ = withUnsafeMutableBytes(of: &value) {
      $0.initializeMemory(as: UInt8.self, repeating: seed)
    }
    return value
  }

  private func begin(
    seed: UInt8 = 2,
    kind: UInt32 = IOSQrLifetime.untimedTag,
    remainingMs: UInt32 = 0
  ) -> VaultQrLifetimeLeaseResult {
    VaultQrLifetimeLeaseResult(
      status: 0, lease: token(seed), lifetime_kind: kind, remaining_ms: remainingMs)
  }

  private final class Rig {
    var now: TimeInterval = 100
    let gate = IOSVaultStorageGate()
    var begin: VaultQrLifetimeLeaseResult
    var events: [[String: Any]] = []
    var neutralCancels = 0
    var selectedCancels = 0
    var cancelStatus: UInt32 = 0
    var adoptedLifetime: IOSQrLifetime?
    var adoptedOwner: IOSVaultStorageGate.Owner?
    var addressNative: ((VaultQrLifetimeLeaseResult?) -> Void)?
    var cameraRegistered = true
    let addressValidator: ([UInt8]) -> Bool
    lazy var coordinator = IOSUnifiedScanCoordinator(
      now: { self.now },
      storageGate: gate,
      beginNative: { self.begin },
      adoptAddressNative: { _, _, completion in
        if self.addressNative != nil { self.addressNative = completion }
        else {
          completion(VaultQrLifetimeLeaseResult(
            status: 0, lease: self.token(3),
            lifetime_kind: IOSQrLifetime.timedTag, remaining_ms: 300_000))
        }
      },
      adoptRoundNative: { _, _, completion in completion(nil) },
      cancelNeutral: { _ in self.neutralCancels += 1; return self.cancelStatus },
      validateAddress: { self.addressValidator($0) },
      registerCamera: { _ in self.cameraRegistered },
      clearCamera: { _ in },
      completeCamera: { _ in true },
      adoptAddress: { _, _, lifetime, owner, _, _ in
        self.adoptedLifetime = lifetime
        self.adoptedOwner = owner
        return .success([
          "version": 1, "id": String(repeating: "1", count: 64),
          "handle": String(repeating: "3", count: 64),
          "lifetime": ["kind": "untimed"],
        ])
      },
      adoptRound: { _, _, _, _, _ in .failure(.native) },
      cancelSelected: { _, _, _, completion in
        self.selectedCancels += 1
        self.adoptedOwner?.close()
        completion(.success(()))
      },
      event: { self.events.append($0) })

    init(
      begin: VaultQrLifetimeLeaseResult,
      validateAddress: @escaping ([UInt8]) -> Bool = { _ in true }
    ) {
      self.begin = begin
      addressValidator = validateAddress
    }

    private func token(_ seed: UInt8) -> VaultNativeToken {
      var value = VaultNativeToken()
      _ = withUnsafeMutableBytes(of: &value) {
        $0.initializeMemory(as: UInt8.self, repeating: seed)
      }
      return value
    }
  }

  private func startedCommand(_ response: [String: Any], method: String) -> IOSUnifiedScanCommand {
    let parsed = IOSUnifiedScanCommand.parse(method: method, arguments: [
      "version": 1,
      "id": response["id"]!,
      "handle": response["handle"]!,
      "generation": response["generation"]!,
    ])
    return try! XCTUnwrap(parsed)
  }

  private func enterPassiveAddress(
    _ rig: Rig, response: [String: Any]
  ) throws -> [String: Any] {
    let alias = response["handle"] as! String
    XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: "u1example"), .candidate)
    XCTAssertTrue(rig.coordinator.cameraStopped(IOSCameraAdmission(
      token: 1, viewId: 2, handle: alias, generation: 1, purpose: .unified)))
    let hidden = startedCommand(response, method: "acknowledgeUnifiedScanHidden")
    var selected: Result<[String: Any], IOSVaultFailure>?
    rig.coordinator.acknowledgeHidden(hidden) { selected = $0 }
    return try XCTUnwrap(selected).get()
  }

  private func retireNewAdmission(_ rig: Rig, response: [String: Any]) {
    _ = rig.coordinator.cancel(startedCommand(response, method: "cancelUnifiedScan"))
    let close = startedCommand(response, method: "acknowledgeUnifiedScanCancelledHidden")
    rig.coordinator.acknowledgeCancelledHidden(close) { _ in }
  }

  func testUnifiedCommandsUseExactClosedMapsAndStrictPositiveGeneration() {
    XCTAssertNotNil(IOSUnifiedScanCommand.parse(
      method: "startUnifiedScan", arguments: ["version": 1, "id": id]))
    for method in [
      "acknowledgeUnifiedScanHidden", "cancelUnifiedScan",
      "acknowledgeUnifiedScanCancelledHidden",
    ] {
      XCTAssertNotNil(IOSUnifiedScanCommand.parse(method: method, arguments: command()))
      for invalid: Any in [0, -1, 1.0, true, "7"] {
        XCTAssertNil(IOSUnifiedScanCommand.parse(
          method: method, arguments: command(["generation": invalid])))
      }
      XCTAssertNil(IOSUnifiedScanCommand.parse(
        method: method, arguments: command(["payload": "forbidden"])))
    }
    XCTAssertNotNil(IOSUnifiedScanCommand.parse(
      method: "acknowledgeUnifiedScanSelection",
      arguments: command(["selection": "request", "selectedHandle": selected])))
    XCTAssertNil(IOSUnifiedScanCommand.parse(
      method: "acknowledgeUnifiedScanSelection",
      arguments: command(["selection": "request", "selectedHandle": handle])))
    XCTAssertNil(IOSUnifiedScanCommand.parse(
      method: "acknowledgeUnifiedScanSelection",
      arguments: command(["selection": "other", "selectedHandle": selected])))
    XCTAssertNil(IOSUnifiedScanCommand.parse(
      method: "startUnifiedScan", arguments: ["version": true, "id": id]))
    XCTAssertNil(IOSUnifiedScanCommand.parse(
      method: "startUnifiedScan", arguments: ["version": 1, "id": String(repeating: "0", count: 64)]))
  }

  func testUnifiedStoppedReceiptTransfersOnceToFreshSelectedHandle() {
    let admission = IOSCameraAdmission(
      token: 7, viewId: 9, handle: handle, generation: 3, purpose: .unified)
    let receipt = IOSUnifiedCaptureStop(handle: handle, admission: admission)
    XCTAssertTrue(receipt.claim(selectedHandle: selected))
    XCTAssertFalse(receipt.claim(selectedHandle: String(repeating: "4", count: 64)))
    XCTAssertFalse(IOSUnifiedCaptureStop(handle: handle, admission: admission)
      .claim(selectedHandle: handle))
  }

  func testUntimedUnifiedScanHasNoWallClockExpiryAcrossInactiveInterval() throws {
    let rig = Rig(begin: begin())
    let response = try rig.coordinator.start(id: id).get()
    XCTAssertEqual((response["lifetime"] as? [String: Any])?["kind"] as? String, "untimed")

    rig.now += 121
    rig.coordinator.didBecomeInactive()
    XCTAssertTrue(rig.coordinator.allowsCamera(response["handle"] as! String))
    XCTAssertEqual(rig.neutralCancels, 0)

    let cancel = startedCommand(response, method: "cancelUnifiedScan")
    _ = rig.coordinator.cancel(cancel)
    let closed = expectation(description: "untimed owner closed")
    let acknowledge = startedCommand(response, method: "acknowledgeUnifiedScanCancelledHidden")
    rig.coordinator.acknowledgeCancelledHidden(acknowledge) { result in
      if case .failure(let failure) = result { XCTFail("Unexpected cleanup failure: \(failure)") }
      closed.fulfill()
    }
    wait(for: [closed], timeout: 1)
    XCTAssertEqual(rig.neutralCancels, 1)
  }

  func testTimedUnifiedAdoptionKeepsOriginalDeadlineWithoutRenewal() throws {
    let rig = Rig(begin: begin(kind: IOSQrLifetime.timedTag, remainingMs: 120_000))
    let response = try rig.coordinator.start(id: id).get()
    let alias = response["handle"] as! String
    rig.now = 150
    XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: "u1example"), .candidate)
    let admission = IOSCameraAdmission(
      token: 1, viewId: 2, handle: alias, generation: 1, purpose: .unified)
    XCTAssertTrue(rig.coordinator.cameraStopped(admission))

    let hidden = startedCommand(response, method: "acknowledgeUnifiedScanHidden")
    let transferred = expectation(description: "selected owner adopted")
    rig.coordinator.acknowledgeHidden(hidden) { result in
      if case .failure(let failure) = result { XCTFail("Unexpected adoption failure: \(failure)") }
      transferred.fulfill()
    }
    wait(for: [transferred], timeout: 1)
    XCTAssertEqual(rig.adoptedLifetime, .timed(deadline: 220))

    let cancel = startedCommand(response, method: "cancelUnifiedScan")
    _ = rig.coordinator.cancel(cancel)
    let acknowledged = expectation(description: "selected owner cleaned")
    let close = startedCommand(response, method: "acknowledgeUnifiedScanCancelledHidden")
    rig.coordinator.acknowledgeCancelledHidden(close) { _ in acknowledged.fulfill() }
    wait(for: [acknowledged], timeout: 1)
    XCTAssertEqual(rig.selectedCancels, 1)
  }

  func testTimedUnifiedScanExpiresAtItsCapturedDeadline() throws {
    let rig = Rig(begin: begin(kind: IOSQrLifetime.timedTag, remainingMs: 120_000))
    let response = try rig.coordinator.start(id: id).get()
    let alias = response["handle"] as! String
    rig.now = 220
    XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: "u1example"), .inactive)
    XCTAssertEqual(rig.neutralCancels, 1)
    XCTAssertEqual(rig.events.last?["phase"] as? String, "error")
    XCTAssertEqual((rig.events.last?["result"] as? [String: Any])?["code"] as? String, "expired")

    let close = startedCommand(response, method: "acknowledgeUnifiedScanCancelledHidden")
    let joined = expectation(description: "expired cleanup joined")
    rig.coordinator.acknowledgeCancelledHidden(close) { _ in joined.fulfill() }
    wait(for: [joined], timeout: 1)
  }

  func testExpiryDuringTransferKeepsExpiredTerminalReason() throws {
    let rig = Rig(begin: begin(kind: IOSQrLifetime.timedTag, remainingMs: 20))
    rig.addressNative = { _ in }
    let response = try rig.coordinator.start(id: id).get()
    let alias = response["handle"] as! String
    XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: "u1example"), .candidate)
    XCTAssertTrue(rig.coordinator.cameraStopped(IOSCameraAdmission(
      token: 1, viewId: 2, handle: alias, generation: 1, purpose: .unified)))
    let hidden = startedCommand(response, method: "acknowledgeUnifiedScanHidden")
    let expired = expectation(description: "transfer reports expiry")
    rig.coordinator.acknowledgeHidden(hidden) { result in
      XCTAssertEqual(result.failure, .expired)
      expired.fulfill()
    }
    let timerFired = expectation(description: "deadline elapsed")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { timerFired.fulfill() }
    wait(for: [timerFired], timeout: 1)
    rig.addressNative?(VaultQrLifetimeLeaseResult(
      status: 0, lease: token(3),
      lifetime_kind: IOSQrLifetime.timedTag, remaining_ms: 20))
    wait(for: [expired], timeout: 1)
    XCTAssertEqual(rig.events.last?["phase"] as? String, "error")
    XCTAssertEqual((rig.events.last?["result"] as? [String: Any])?["code"] as? String, "expired")
  }

  func testUnsupportedResultIsPublishedOnceAndInactiveDoesNotRetireOwner() throws {
    let rig = Rig(begin: begin(), validateAddress: { _ in false })
    let response = try rig.coordinator.start(id: id).get()
    let alias = response["handle"] as! String
    XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: "not supported"), .unsupported)
    XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: "still unsupported"), .unsupported)
    rig.coordinator.didBecomeInactive()
    XCTAssertTrue(rig.coordinator.hasOwner)
    XCTAssertEqual(rig.events.count, 1)
    XCTAssertEqual(rig.events.first?["phase"] as? String, "unsupported")
  }

  func testLostSelectionReplyCanStillBeInterruptedAndJoined() throws {
    let rig = Rig(begin: begin())
    let response = try rig.coordinator.start(id: id).get()
    let alias = response["handle"] as! String
    XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: "u1example"), .candidate)
    XCTAssertTrue(rig.coordinator.cameraStopped(IOSCameraAdmission(
      token: 1, viewId: 2, handle: alias, generation: 1, purpose: .unified)))
    let hidden = startedCommand(response, method: "acknowledgeUnifiedScanHidden")
    let reply = expectation(description: "reply produced but not acknowledged")
    rig.coordinator.acknowledgeHidden(hidden) { _ in reply.fulfill() }
    wait(for: [reply], timeout: 1)

    rig.coordinator.interrupt()
    let joined = expectation(description: "cleanup joined")
    let close = startedCommand(response, method: "acknowledgeUnifiedScanCancelledHidden")
    rig.coordinator.acknowledgeCancelledHidden(close) { result in
      if case .failure(let failure) = result { XCTFail("Unexpected cleanup failure: \(failure)") }
      joined.fulfill()
    }
    wait(for: [joined], timeout: 1)
    XCTAssertEqual(rig.selectedCancels, 1)
    XCTAssertFalse(rig.coordinator.hasOwner)
  }

  func testSelectedCleanupClosesPassiveWrapperWhenSelectionAckNeverArrived() throws {
    let rig = Rig(begin: begin())
    let response = try rig.coordinator.start(id: id).get()
    _ = try enterPassiveAddress(rig, response: response)
    XCTAssertTrue(rig.coordinator.hasOwner)

    // This is the selected controller's successful terminal cleanup, not a
    // synthetic unified hidden acknowledgement.
    rig.adoptedOwner?.close()
    XCTAssertTrue(rig.coordinator.selectedCleanupCompleted(.address, id: id))
    XCTAssertFalse(rig.coordinator.hasOwner)

    let replacement = try rig.coordinator.start(id: String(repeating: "4", count: 64)).get()
    XCTAssertTrue(rig.coordinator.hasOwner)
    retireNewAdmission(rig, response: replacement)
  }

  func testSelectedCleanupIsIdempotentAfterSelectionAckReplyWasLost() throws {
    let rig = Rig(begin: begin())
    let response = try rig.coordinator.start(id: id).get()
    let selectedSession = try enterPassiveAddress(rig, response: response)
    let selectedHandle = try XCTUnwrap(
      (selectedSession["session"] as? [String: Any])?["handle"] as? String)
    let selection = IOSUnifiedScanCommand.parse(
      method: "acknowledgeUnifiedScanSelection",
      arguments: [
        "version": 1, "id": id, "handle": response["handle"]!,
        "generation": response["generation"]!, "selection": "address",
        "selectedHandle": selectedHandle,
      ])!
    let nativeAck = try rig.coordinator.acknowledgeSelection(selection).get()
    XCTAssertEqual(Set(nativeAck.keys), ["version", "id", "handle", "generation", "status"])
    XCTAssertEqual(nativeAck["status"] as? String, "adopted")
    XCTAssertFalse(rig.coordinator.hasOwner)

    // Dart did not receive the reply and executes only selected cleanup.
    rig.adoptedOwner?.close()
    XCTAssertFalse(rig.coordinator.selectedCleanupCompleted(.address, id: id))
    XCTAssertFalse(rig.coordinator.hasOwner)
    let replacement = try rig.coordinator.start(id: String(repeating: "4", count: 64)).get()
    retireNewAdmission(rig, response: replacement)
  }

  func testUncertainAdoptionReplyLatchesCleanupFault() throws {
    let rig = Rig(begin: begin())
    rig.addressNative = { _ in }
    let response = try rig.coordinator.start(id: id).get()
    let alias = response["handle"] as! String
    XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: "u1example"), .candidate)
    XCTAssertTrue(rig.coordinator.cameraStopped(IOSCameraAdmission(
      token: 1, viewId: 2, handle: alias, generation: 1, purpose: .unified)))
    let hidden = startedCommand(response, method: "acknowledgeUnifiedScanHidden")
    let failed = expectation(description: "uncertain native reply rejected")
    rig.coordinator.acknowledgeHidden(hidden) { _ in failed.fulfill() }
    rig.addressNative?(nil)
    wait(for: [failed], timeout: 1)
    XCTAssertTrue(rig.coordinator.hasCleanupFault)

    let close = startedCommand(response, method: "acknowledgeUnifiedScanCancelledHidden")
    let joined = expectation(description: "faulted cleanup reported")
    rig.coordinator.acknowledgeCancelledHidden(close) { result in
      XCTAssertEqual(result.failure, .storage)
      joined.fulfill()
    }
    wait(for: [joined], timeout: 1)
  }

  func testFailedUnpublishedStartDoesNotLeaveAnOwner() {
    let rig = Rig(begin: begin())
    rig.cameraRegistered = false
    XCTAssertEqual(rig.coordinator.start(id: id).failure, .native)
    XCTAssertFalse(rig.coordinator.hasOwner)
    XCTAssertEqual(rig.neutralCancels, 1)
  }

  func testCaptureLifecyclePauseAndResumeDoNotCloseTheSession() {
    let lifecycle = IOSQrCaptureLifecycle()
    XCTAssertTrue(lifecycle.canReceive())
    XCTAssertTrue(lifecycle.pause())
    XCTAssertFalse(lifecycle.canReceive())
    XCTAssertTrue(lifecycle.resume())
    XCTAssertTrue(lifecycle.canReceive())
    XCTAssertTrue(lifecycle.close())
    XCTAssertFalse(lifecycle.resume())
    XCTAssertFalse(lifecycle.canReceive())
  }


  func testUnifiedPausedCameraResponseIsNonterminalAndExact() {
    let paused = IOSQrCameraResponse.unifiedPaused(handle: handle)
    XCTAssertTrue(IOSQrCameraResponse.isUnifiedPaused(paused))
    XCTAssertEqual(IOSQrCameraResponse.classify(paused), .progress)
    XCTAssertTrue(IOSQrCameraResponse.isError(
      IOSQrCameraResponse.error("camera_inactive"), code: "camera_inactive"))
    XCTAssertFalse(IOSQrCameraResponse.isError(
      IOSQrCameraResponse.error("camera_native"), code: "camera_inactive"))
  }
}

private extension Result {
  var failure: Failure? {
    if case .failure(let failure) = self { return failure }
    return nil
  }
}
