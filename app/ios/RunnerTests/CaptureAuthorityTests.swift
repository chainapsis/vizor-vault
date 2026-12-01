import Foundation
import XCTest
@testable import Runner

final class CaptureAuthorityTests: XCTestCase {
  private let id = String(repeating: "1", count: 64)
  private let sourceHandle = String(repeating: "2", count: 64)
  private let selectedHandle = String(repeating: "3", count: 64)

  private func identity() -> IOSStableCaptureIdentity {
    IOSStableCaptureIdentity(
      root: ObjectIdentifier(NSObject()), session: ObjectIdentifier(NSObject()),
      preview: ObjectIdentifier(NSObject()), token: 7, viewId: 11, generation: 13)
  }

  private func source() -> IOSCaptureConsumer {
    IOSCaptureConsumer(id: id, handle: sourceHandle, purpose: .unifiedRequestCandidate, epoch: 17)
  }

  private func selected(_ purpose: IOSCaptureConsumer.Purpose = .requestReview) -> IOSCaptureConsumer {
    IOSCaptureConsumer(id: id, handle: selectedHandle, purpose: purpose, epoch: 18)
  }

  private func completeCapture(
    _ record: IOSCaptureCleanupRecord,
    capture: IOSStableCaptureIdentity,
    owner: IOSCaptureConsumer
  ) {
    record.closeAndJoin(consumer: owner) { _ in }
    for fact in IOSCaptureCleanupRecord.Fact.allCases {
      XCTAssertTrue(record.mark(fact, capture: capture))
    }
  }

  private func liveRecord(
    from resolution: IOSCaptureCleanupResolution?,
    file: StaticString = #filePath,
    line: UInt = #line
  ) -> IOSCaptureCleanupRecord? {
    guard case .record(let record) = resolution else {
      XCTFail("expected live cleanup record", file: file, line: line)
      return nil
    }
    return record
  }

  private func quiescentRecord(stop: @escaping (IOSCaptureCleanupRecord) -> Void = { _ in })
    -> (IOSCaptureCleanupRecord, IOSStableCaptureIdentity, IOSCaptureConsumer) {
    let capture = identity()
    let source = source()
    let record = IOSCaptureCleanupRecord(identity: capture, source: source, stop: stop)
    XCTAssertTrue(record.fenceSource(source))
    XCTAssertTrue(record.sourceQueueDrained(source))
    XCTAssertTrue(record.consumedFirstFragment(source))
    return (record, capture, source)
  }

  func testFenceWaitsForExactSourceTicketsAndConsumesFirstFragmentOnce() throws {
    let capture = identity()
    let source = source()
    let record = IOSCaptureCleanupRecord(identity: capture, source: source, stop: { _ in })
    let callback = try XCTUnwrap(record.admit(.metadataCallback, consumer: source))
    XCTAssertTrue(record.fenceSource(source))
    XCTAssertNil(record.admit(.metadataCallback, consumer: source))
    XCTAssertTrue(record.sourceQueueDrained(source))
    XCTAssertFalse(record.sourceQuiescent)
    XCTAssertFalse(record.consumedFirstFragment(source))
    record.release(callback)
    XCTAssertTrue(record.sourceQuiescent)
    XCTAssertTrue(record.consumedFirstFragment(source))
    XCTAssertFalse(record.consumedFirstFragment(source))
  }

  func testTransferPreservesCaptureAndActivatesSelectedMetadataOnlyAfterAck() throws {
    let (record, _, _) = quiescentRecord()
    let selected = selected()
    let transfer = try XCTUnwrap(record.select(selected))
    XCTAssertNil(record.admit(.metadataCallback, consumer: selected))
    XCTAssertNotNil(record.admit(.nativeWork, consumer: selected))
    XCTAssertTrue(record.activate(transfer, selected: selected))
    XCTAssertNotNil(record.admit(.metadataCallback, consumer: selected))
    XCTAssertFalse(record.activate(transfer, selected: selected))
  }

  func testReceiveAddressCannotBecomeALiveSelectedCameraConsumer() throws {
    let (record, _, _) = quiescentRecord()
    let address = selected(.receiveAddress)
    XCTAssertNil(record.select(address))
    XCTAssertEqual(record.currentConsumer, source())
  }

  func testOnlyUnifiedRequestCandidateSourceCanMintLiveTransfer() throws {
    for purpose in [
      IOSCaptureConsumer.Purpose.unifiedAddress,
      .receiveAddress,
      .requestReview,
    ] {
      let capture = identity()
      let invalidSource = IOSCaptureConsumer(
        id: id, handle: sourceHandle, purpose: purpose, epoch: 17)
      let record = IOSCaptureCleanupRecord(
        identity: capture, source: invalidSource, stop: { _ in })
      XCTAssertTrue(record.fenceSource(invalidSource))
      XCTAssertTrue(record.sourceQueueDrained(invalidSource))
      XCTAssertTrue(record.consumedFirstFragment(invalidSource))
      XCTAssertNil(record.select(selected()))
      XCTAssertEqual(record.currentConsumer, invalidSource)
    }
  }

  func testCloseIsOneShotAndRequiresAllPhysicalAndAppDrainFacts() {
    var stopCalls = 0
    let capture = identity()
    let source = source()
    let record = IOSCaptureCleanupRecord(identity: capture, source: source, stop: { _ in stopCalls += 1 })
    var results: [Result<Void, IOSVaultFailure>] = []
    record.closeAndJoin(consumer: source) { results.append($0) }
    record.closeAndJoin(consumer: source) { results.append($0) }
    XCTAssertEqual(stopCalls, 1)
    XCTAssertFalse(record.mark(.sessionStopped, capture: capture))
    XCTAssertTrue(record.mark(.mainConcealed, capture: capture))
    XCTAssertTrue(record.mark(.configurationSealed, capture: capture))
    XCTAssertTrue(record.mark(.sessionStopped, capture: capture))
    XCTAssertTrue(record.mark(.metadataSentinel, capture: capture))
    XCTAssertTrue(record.mark(.previewDetachedOnMain, capture: capture))
    XCTAssertTrue(record.mark(.channelRetired, capture: capture))
    XCTAssertTrue(record.canCloseCaptureUse)
    XCTAssertTrue(record.mark(.captureUseClosed, capture: capture))
    XCTAssertEqual(results.count, 2)
    XCTAssertTrue(record.captureClosedAppDrained)
    XCTAssertFalse(record.hiddenAndRootReleased)
    XCTAssertTrue(record.acknowledgeHidden(consumer: source))
    XCTAssertFalse(record.hiddenAndRootReleased)
    XCTAssertTrue(record.markRootReleased(capture: capture))
    XCTAssertTrue(record.hiddenAndRootReleased)
  }

  func testCleanupFailureIsImmutableAndDrainsJoiners() {
    let capture = identity()
    let source = source()
    let record = IOSCaptureCleanupRecord(identity: capture, source: source, stop: { _ in })
    record.latchRequestFailure("scan_native")
    record.latchRequestFailure("capture_cleanup")
    var failed = false
    record.closeAndJoin(consumer: source) { if case .failure = $0 { failed = true } }
    record.failCleanup()
    XCTAssertTrue(failed)
    XCTAssertTrue(record.hasFault)
    XCTAssertEqual(record.firstFailure, "scan_native")
    XCTAssertFalse(record.mark(.mainConcealed, capture: capture))
  }

  func testRegistryHasOneCASWinnerAndRetiresOnlyAfterHidden() throws {
    let registry = IOSCaptureCleanupRegistry()
    let (record, capture, source) = quiescentRecord()
    let selected = selected()
    let transfer = try XCTUnwrap(record.select(selected))
    XCTAssertTrue(registry.install(record))
    XCTAssertTrue(registry.bindSelected(selected, transfer: transfer))
    let first = try XCTUnwrap(liveRecord(from: registry.sourceCancellation(source, capture: capture)))
    let duplicate = try XCTUnwrap(liveRecord(from: registry.sourceCancellation(
      source, capture: capture, failure: "late_duplicate")))
    XCTAssertTrue(first === record)
    XCTAssertTrue(duplicate === record)
    XCTAssertNil(record.firstFailure)
    var activationCalled = false
    XCTAssertFalse(registry.acknowledgeSelection(selected, capture: capture) { _ in
      activationCalled = true
      return true
    })
    XCTAssertFalse(activationCalled)
    XCTAssertFalse(registry.retire(record))

    record.closeAndJoin(consumer: selected) { _ in }
    for fact in IOSCaptureCleanupRecord.Fact.allCases {
      XCTAssertTrue(record.mark(fact, capture: capture))
    }
    XCTAssertFalse(record.acknowledgeHidden(consumer: selected))
    XCTAssertTrue(record.acknowledgeHidden(consumer: source))
    XCTAssertFalse(registry.retire(record))
    XCTAssertTrue(record.markRootReleased(capture: capture))
    XCTAssertTrue(try XCTUnwrap(liveRecord(
      from: registry.sourceCancellation(source, capture: capture))) === record)
    XCTAssertTrue(registry.retire(record))
    XCTAssertFalse(registry.hasOwner)
    let wrongCapture = IOSStableCaptureIdentity(
      root: capture.root, session: capture.session, preview: capture.preview,
      token: capture.token, viewId: capture.viewId, generation: capture.generation + 1)
    XCTAssertNil(registry.sourceCancellation(source, capture: wrongCapture))
    guard case .completed(.success) = registry.sourceCancellation(source, capture: capture) else {
      return XCTFail("duplicate source cancellation must retain the completed result")
    }
  }

  func testSelectionAckWinsAgainstLateSourceCancellation() throws {
    let registry = IOSCaptureCleanupRegistry()
    let (record, capture, source) = quiescentRecord()
    let selected = selected()
    let transfer = try XCTUnwrap(record.select(selected))
    XCTAssertTrue(registry.install(record))
    XCTAssertTrue(registry.bindSelected(selected, transfer: transfer))
    let wrongCapture = IOSStableCaptureIdentity(
      root: capture.root, session: capture.session, preview: capture.preview,
      token: capture.token, viewId: capture.viewId, generation: capture.generation + 1)
    var wrongActivationCalled = false
    XCTAssertFalse(registry.acknowledgeSelection(selected, capture: wrongCapture) { _ in
      wrongActivationCalled = true
      return true
    })
    XCTAssertFalse(wrongActivationCalled)
    XCTAssertNil(registry.selectedRecord(selected, capture: wrongCapture))
    var activated = false
    XCTAssertTrue(registry.acknowledgeSelection(selected, capture: capture) { value in
      XCTAssertTrue(value === transfer)
      activated = true
      return true
    })
    XCTAssertTrue(activated)
    XCTAssertNil(registry.sourceCancellation(
      source, capture: capture, failure: "late_source_cancel"))
    XCTAssertNil(record.firstFailure)
    XCTAssertTrue(registry.selectedRecord(selected, capture: capture) === record)
    XCTAssertFalse(record.acknowledgeHidden(consumer: source))
  }

  func testFailedTransactionalActivationLeavesSourceCancellationJoinable() throws {
    let registry = IOSCaptureCleanupRegistry()
    let (record, capture, source) = quiescentRecord()
    let selected = selected()
    let transfer = try XCTUnwrap(record.select(selected))
    XCTAssertTrue(registry.install(record))
    XCTAssertTrue(registry.bindSelected(selected, transfer: transfer))

    XCTAssertFalse(registry.acknowledgeSelection(selected, capture: capture) { value in
      XCTAssertTrue(value === transfer)
      return false
    })
    XCTAssertEqual(record.firstFailure, "capture_activation")
    XCTAssertNil(record.admit(.metadataCallback, consumer: selected))
    XCTAssertFalse(registry.acknowledgeSelection(selected, capture: capture) { _ in
      XCTFail("failed activation receipt must be one-use")
      return true
    })
    XCTAssertTrue(try XCTUnwrap(liveRecord(
      from: registry.sourceCancellation(source, capture: capture))) === record)
  }

  func testCancelDuringActivationWinsAndDuplicateCallsJoinSameRecord() throws {
    let registry = IOSCaptureCleanupRegistry()
    let (record, capture, source) = quiescentRecord()
    let selected = selected()
    let transfer = try XCTUnwrap(record.select(selected))
    XCTAssertTrue(registry.install(record))
    XCTAssertTrue(registry.bindSelected(selected, transfer: transfer))
    var cancelled: IOSCaptureCleanupRecord?
    XCTAssertFalse(registry.acknowledgeSelection(selected, capture: capture) { _ in
      cancelled = self.liveRecord(from: registry.sourceCancellation(
        source, capture: capture, failure: "scan_cancelled"))
      return true
    })
    XCTAssertTrue(cancelled === record)
    XCTAssertEqual(record.firstFailure, "scan_cancelled")
    XCTAssertTrue(try XCTUnwrap(liveRecord(
      from: registry.sourceCancellation(source, capture: capture))) === record)
    XCTAssertNil(record.admit(.metadataCallback, consumer: selected))
  }

  func testTerminalAddressBindingPromotesSourceWithoutLiveIngressAndNeedsRootRelease() throws {
    let capture = identity()
    let source = source()
    let addressSource = IOSCaptureConsumer(
      id: id, handle: sourceHandle, purpose: .unifiedAddress, epoch: source.epoch)
    let address = selected(.receiveAddress)
    let record = IOSCaptureCleanupRecord(identity: capture, source: source, stop: { _ in })
    let registry = IOSCaptureCleanupRegistry()
    XCTAssertTrue(registry.install(record))
    XCTAssertTrue(registry.promoteTerminalSource(addressSource, capture: capture))
    XCTAssertEqual(record.source, source)
    XCTAssertEqual(record.terminalSource, addressSource)
    XCTAssertNil(record.admit(.metadataCallback, consumer: address))

    completeCapture(record, capture: capture, owner: addressSource)
    XCTAssertFalse(registry.bindTerminalSelection(
      source: addressSource, selected: address, capture: capture))
    XCTAssertTrue(record.sourceQueueDrained(source))
    XCTAssertTrue(record.consumedFirstFragment(source))
    XCTAssertFalse(record.consumedFirstFragment(source))
    XCTAssertTrue(registry.bindTerminalSelection(
      source: addressSource, selected: address, capture: capture))
    XCTAssertTrue(registry.acknowledgeSelection(address, capture: capture))
    XCTAssertNil(registry.sourceCancellation(source, capture: capture))
    XCTAssertTrue(registry.selectedRecord(address, capture: capture) === record)
    XCTAssertFalse(record.acknowledgeHidden(consumer: source))
    XCTAssertTrue(record.acknowledgeHidden(consumer: address))
    XCTAssertFalse(registry.retire(record))
    XCTAssertTrue(record.markRootReleased(capture: capture))
    XCTAssertTrue(registry.retire(record))
  }

  func testReadyRequestTerminalBindingHasNoTransferOrActivationCapability() {
    let capture = identity()
    let source = source()
    let record = IOSCaptureCleanupRecord(identity: capture, source: source, stop: { _ in })
    let ready = selected()
    let registry = IOSCaptureCleanupRegistry()
    XCTAssertTrue(registry.install(record))
    XCTAssertFalse(registry.bindTerminalSelection(
      source: source, selected: ready, capture: capture))
    XCTAssertTrue(record.fenceSource(source))
    XCTAssertTrue(record.sourceQueueDrained(source))
    XCTAssertTrue(record.consumedFirstFragment(source))
    XCTAssertFalse(record.consumedFirstFragment(source))
    XCTAssertTrue(registry.bindTerminalSelection(
      source: source, selected: ready, capture: capture))
    XCTAssertNil(record.admit(.metadataCallback, consumer: ready))
    completeCapture(record, capture: capture, owner: ready)
    var activationCalled = false
    XCTAssertFalse(registry.acknowledgeSelection(ready, capture: capture) { _ in
      activationCalled = true
      return true
    })
    XCTAssertFalse(activationCalled)
    XCTAssertTrue(registry.acknowledgeSelection(ready, capture: capture))
  }

  func testTerminalBindingRejectsWrongRouteIdentity() {
    let (record, capture, source) = quiescentRecord()
    let registry = IOSCaptureCleanupRegistry()
    XCTAssertTrue(registry.install(record))
    let wrongPurpose = IOSCaptureConsumer(
      id: id, handle: sourceHandle, purpose: .receiveAddress, epoch: source.epoch)
    XCTAssertFalse(registry.promoteTerminalSource(wrongPurpose, capture: capture))
    let wrongEpoch = IOSCaptureConsumer(
      id: id, handle: sourceHandle, purpose: .unifiedAddress, epoch: source.epoch + 1)
    XCTAssertFalse(registry.promoteTerminalSource(wrongEpoch, capture: capture))
    XCTAssertFalse(registry.bindTerminalSelection(
      source: source, selected: selected(.receiveAddress), capture: capture))
  }
}
