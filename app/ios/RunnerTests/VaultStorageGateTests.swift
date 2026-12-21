import Foundation
import XCTest
@testable import Runner

final class VaultStorageGateTests: XCTestCase {
  func testOwnerRelayReportsBorrowedRootOnlyOnceEvenIfCleanupThrows() {
    var reports = 0
    RustOwnerRelay.withRoot({ consume in
      try [UInt8(1)].withUnsafeBufferPointer { bytes in
        try consume(bytes)
        try consume(bytes)
      }
      throw IOSVaultFailure.storage
    }, report: { _ in reports += 1 }, failed: { _ in XCTFail("second receipt") })
    XCTAssertEqual(reports, 1)
  }

  func testOwnerRelayLatchesAckFaultBeforeLifecycleDelivery() {
    for reply in [VAULT_SETTINGS_OUTCOME_STORAGE, VAULT_SETTINGS_OUTCOME_CLEANUP_UNCERTAIN] {
      let gate = IOSVaultStorageGate()
      let relay = RustOwnerRelay(.settings)
      var receipts = 0
      let confirmed = relay.retire(VAULT_SETTINGS_OUTCOME_CANCELLED, revision: 7, gate: gate,
        ack: {
          var result = VaultLifecycleResult()
          result.reply = reply
          return result
        }, apply: { result in
          XCTAssertTrue(gate.hasCleanupFault)
          XCTAssertEqual(result.reply, reply)
          receipts += 1
        })
      XCTAssertFalse(confirmed)
      XCTAssertEqual(receipts, 1)
    }
  }

  func testOwnerRelayCoalescesReentrantDirtyBitsAfterCurrentRevision() {
    let relay = RustOwnerRelay(.protected)
    var dispatched: [UInt32] = []
    relay.drain(VAULT_DIRTY_SWITCH) { owners in
      dispatched.append(owners)
      if dispatched.count == 1 {
        for bit in [VAULT_DIRTY_REVEAL, VAULT_DIRTY_PROTECTED, VAULT_DIRTY_REVEAL] {
          XCTAssertFalse(relay.drain(bit) { _ in XCTFail("nested dispatch") })
        }
      }
    }
    XCTAssertEqual(dispatched, [VAULT_DIRTY_SWITCH, VAULT_DIRTY_REVEAL | VAULT_DIRTY_PROTECTED])
  }

  private func fails(_ expected: IOSVaultFailure, _ body: () throws -> Void,
                     file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertThrowsError(try body(), file: file, line: line) {
      XCTAssertEqual($0 as? IOSVaultFailure, expected, file: file, line: line)
    }
  }

  func testExactOwnerDrainsEveryAcceptedChildBeforeRemoval() throws {
    let gate = IOSVaultStorageGate()
    let owner = try gate.reserveOwner()
    let queued = try owner.acquireUse(), active = try owner.acquireUse()
    fails(.busy) { _ = try gate.reserveRemoval() }
    owner.close()
    XCTAssertFalse(owner.isCurrent)
    fails(.cancelled) { _ = try owner.acquireUse() }
    queued.close(); queued.close()
    fails(.busy) { _ = try gate.reserveOwner() }
    fails(.busy) { _ = try gate.acquireObservation() }
    fails(.busy) { _ = try gate.reserveRemoval() }
    active.close()
    let removal = try gate.reserveRemoval()
    removal.close()
    XCTAssertFalse(gate.hasCleanupFault)
  }

  func testDrainedCameraUseCanCloseAfterLogicalOwnerWithoutAuthorizingWork() throws {
    let gate = IOSVaultStorageGate()
    let owner = try gate.reserveOwner()
    let camera = try owner.acquireUse(), presentation = try owner.acquireUse()
    owner.close()
    XCTAssertFalse(owner.isCurrent)
    XCTAssertFalse(camera.isCurrent)
    fails(.cancelled) { _ = try owner.acquireUse() }
    XCTAssertTrue(camera.closeAfterDrain())
    XCTAssertFalse(camera.isCurrent)
    XCTAssertFalse(camera.closeAfterDrain())
    fails(.busy) { _ = try gate.reserveOwner() }
    fails(.busy) { _ = try gate.reserveRemoval() }
    presentation.close()
    let replacement = try gate.reserveOwner()
    XCTAssertFalse(camera.closeAfterDrain())
    XCTAssertTrue(replacement.isCurrent)
    XCTAssertFalse(gate.hasCleanupFault)
    replacement.close()
  }

  func testDrainedUseClosePreservesRealCleanupFaults() throws {
    let gate = IOSVaultStorageGate()
    let owner = try gate.reserveOwner(), camera = try owner.acquireUse()
    owner.block()
    owner.close()
    XCTAssertFalse(camera.closeAfterDrain())
    XCTAssertTrue(gate.hasCleanupFault)
    camera.close()
    fails(.storage) { _ = try gate.reserveOwner() }
    fails(.storage) { _ = try gate.reserveRemoval() }
  }

  func testStaleOwnersUsesAndRemovalsCannotReleaseOrPoisonReplacement() throws {
    let gate = IOSVaultStorageGate()
    let oldOwner = try gate.reserveOwner(), use = try oldOwner.acquireUse()
    oldOwner.close(); use.close()
    let oldRemoval = try gate.reserveRemoval()
    oldRemoval.close()
    let current = try gate.reserveOwner()
    oldOwner.close(); oldOwner.block(); oldOwner.abandon(); use.close(); use.block()
    oldRemoval.close(); oldRemoval.block()
    fails(.cancelled) { _ = try oldOwner.acquireUse() }
    fails(.cancelled) { try oldRemoval.commit { XCTFail("A stale removal cannot run") } }
    XCTAssertTrue(current.isCurrent)
    XCTAssertFalse(gate.hasForeignOwner(current))
    XCTAssertTrue(gate.hasForeignOwner(oldOwner))
    XCTAssertFalse(gate.hasCleanupFault)
    fails(.busy) { _ = try gate.reserveRemoval() }
    current.close()
    let removal = try gate.reserveRemoval(); removal.close()
  }

  func testQueuedObservationsExcludeCustodyAndRemovalUntilActualClose() throws {
    let gate = IOSVaultStorageGate()
    let first = try gate.acquireObservation(), second = try gate.acquireObservation()
    fails(.busy) { _ = try gate.reserveOwner() }
    fails(.busy) { _ = try gate.reserveRemoval() }
    first.close()
    fails(.busy) { _ = try gate.reserveRemoval() }
    second.close()
    let owner = try gate.reserveOwner(); owner.close()
    let removal = try gate.reserveRemoval(); removal.close()
    XCTAssertFalse(gate.hasCleanupFault)
  }

  func testObservationTicketCannotSurviveCancelledRemovalOrOwnerAba() throws {
    let gate = IOSVaultStorageGate()
    let observation = try gate.acquireObservation()
    XCTAssertTrue(observation.isCurrent)
    fails(.busy) { _ = try gate.reserveRemoval() }
    observation.close()
    let removal = try gate.reserveRemoval()
    fails(.busy) { _ = try gate.acquireObservation() }
    XCTAssertFalse(observation.isCurrent)
    removal.close()
    XCTAssertFalse(observation.isCurrent)
    let next = try gate.acquireObservation()
    next.close()
    let owner = try gate.reserveOwner()
    XCTAssertFalse(next.isCurrent)
    owner.close()
    XCTAssertFalse(next.isCurrent)
    let current = try gate.acquireObservation()
    XCTAssertTrue(current.isCurrent)
    current.close()
    XCTAssertFalse(current.isCurrent)
  }

  func testClosedObservationCannotAuthorizeWorkDuringCommittedRemoval() throws {
    let gate = IOSVaultStorageGate()
    let observation = try gate.acquireObservation()
    observation.close()
    let removal = try gate.reserveRemoval()
    try removal.commit {
      XCTAssertFalse(observation.isCurrent)
      observation.close(); observation.block()
      XCTAssertTrue(gate.removalPending)
      XCTAssertFalse(gate.hasCleanupFault)
    }
    removal.close()
    XCTAssertFalse(observation.isCurrent)
  }

  func testRemovalCommitIsOneUseAndCallsOutsideGateLock() throws {
    let gate = IOSVaultStorageGate()
    let removal = try gate.reserveRemoval()
    XCTAssertTrue(removal.belongs(to: gate))
    XCTAssertFalse(removal.belongs(to: IOSVaultStorageGate()))
    let value = try removal.commit { () -> Int in
      XCTAssertTrue(gate.removalPending)
      fails(.busy) { _ = try gate.reserveOwner() }
      fails(.cancelled) { try removal.requireUncommitted() }
      fails(.cancelled) { try removal.commit { XCTFail("Cannot commit twice") } }
      return 42
    }
    XCTAssertEqual(value, 42)
    fails(.busy) { _ = try gate.reserveRemoval() }
    fails(.cancelled) { try removal.requireUncommitted() }
    removal.close()
    XCTAssertFalse(gate.removalPending)
  }

  func testCommittedRemovalIgnoresLifecycleCloseUntilWorkerDrain() throws {
    let gate = IOSVaultStorageGate()
    let removal = try gate.reserveRemoval()
    let entered = expectation(description: "committed worker entered")
    let finished = expectation(description: "committed worker drained")
    let release = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      do {
        try removal.commit {
          entered.fulfill()
          XCTAssertEqual(release.wait(timeout: .now() + 8), .success)
        }
      } catch { XCTFail("Committed worker failed: \(error)") }
      finished.fulfill()
    }
    wait(for: [entered], timeout: 8)
    removal.close()
    XCTAssertTrue(gate.removalPending)
    fails(.busy) { _ = try gate.reserveOwner() }
    fails(.busy) { _ = try gate.acquireObservation() }
    release.signal()
    wait(for: [finished], timeout: 8)
    XCTAssertFalse(gate.removalPending)
    let replacement = try gate.reserveOwner(); replacement.close()
  }

  func testUnknownRemovalFailurePermanentlyBlocksCustodyAfterClose() throws {
    let gate = IOSVaultStorageGate()
    let removal = try gate.reserveRemoval()
    fails(.storage) { try removal.commit { throw IOSVaultFailure.storage } }
    removal.close()
    XCTAssertTrue(gate.hasCleanupFault)
    fails(.storage) { _ = try gate.reserveOwner() }
    fails(.storage) { _ = try gate.acquireObservation() }
    fails(.storage) { _ = try gate.reserveRemoval() }
  }

  func testAbandonedOwnerFaultPersistsThroughOutstandingChildDrain() throws {
    let gate = IOSVaultStorageGate()
    let owner = try gate.reserveOwner(), child = try owner.acquireUse()
    owner.abandon()
    XCTAssertTrue(gate.hasCleanupFault)
    fails(.storage) { _ = try gate.reserveOwner() }
    child.close(); owner.close()
    fails(.storage) { _ = try gate.reserveRemoval() }
  }

  func testForgottenUnclosedUsesPoisonCustodyWithoutPretendingToDrain() throws {
    for observation in [false, true] {
      let gate = IOSVaultStorageGate()
      let owner: IOSVaultStorageGate.Owner?
      if observation { owner = nil } else { owner = try gate.reserveOwner() }
      if let owner {
        var use: IOSVaultStorageGate.Use? = try owner.acquireUse()
        XCTAssertNotNil(use); use = nil
      } else {
        var use: IOSVaultStorageGate.Observation? = try gate.acquireObservation()
        XCTAssertNotNil(use); use = nil
      }
      owner?.close()
      XCTAssertTrue(gate.hasCleanupFault)
      fails(.storage) { _ = try gate.reserveRemoval() }
    }
  }

  func testConcurrentAdmissionHasOnlyOneRootAndNoUncountedGap() throws {
    let gate = IOSVaultStorageGate(), resultLock = NSLock()
    var accepted: [IOSVaultStorageGate.Owner] = []
    DispatchQueue.concurrentPerform(iterations: 32) { _ in
      do {
        let owner = try gate.reserveOwner()
        resultLock.lock(); accepted.append(owner); resultLock.unlock()
      } catch { XCTAssertEqual(error as? IOSVaultFailure, .busy) }
    }
    XCTAssertEqual(accepted.count, 1)
    fails(.busy) { _ = try gate.reserveRemoval() }
    accepted[0].close()
    let removal = try gate.reserveRemoval(); removal.close()
  }
}
