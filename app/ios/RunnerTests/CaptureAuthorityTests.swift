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
    let first = try XCTUnwrap(registry.sourceCancellation(source))
    let duplicate = try XCTUnwrap(registry.sourceCancellation(source))
    XCTAssertTrue(first === record)
    XCTAssertTrue(duplicate === record)
    XCTAssertFalse(registry.acknowledgeSelection(selected, activate: true))
    XCTAssertFalse(registry.retire(record))

    record.closeAndJoin(consumer: selected) { _ in }
    for fact in IOSCaptureCleanupRecord.Fact.allCases {
      XCTAssertTrue(record.mark(fact, capture: capture))
    }
    XCTAssertTrue(record.acknowledgeHidden(consumer: selected))
    XCTAssertTrue(try XCTUnwrap(registry.sourceCancellation(source)) === record)
    XCTAssertTrue(registry.retire(record))
    XCTAssertFalse(registry.hasOwner)
  }

  func testSelectionAckWinsAgainstLateSourceCancellation() throws {
    let registry = IOSCaptureCleanupRegistry()
    let (record, _, source) = quiescentRecord()
    let selected = selected()
    let transfer = try XCTUnwrap(record.select(selected))
    XCTAssertTrue(registry.install(record))
    XCTAssertTrue(registry.bindSelected(selected, transfer: transfer))
    XCTAssertTrue(registry.acknowledgeSelection(selected, activate: true))
    XCTAssertNil(registry.sourceCancellation(source))
    XCTAssertTrue(registry.selectedRecord(selected) === record)
  }
}
