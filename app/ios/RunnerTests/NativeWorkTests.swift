import Foundation
import XCTest
@testable import Runner

final class NativeWorkTests: XCTestCase {
  func testPublicPackageVersionMetadata() {
    let value = IOSAppVersionMetadata.payload(name: "0.1.0", build: "2026101909")
    XCTAssertEqual(value["version"] as? Int, 1)
    XCTAssertEqual(value["name"] as? String, "0.1.0")
    XCTAssertEqual(value["build"] as? String, "2026101909")
    let unavailable = IOSAppVersionMetadata.payload(name: nil, build: nil)
    XCTAssertTrue(unavailable["name"] is NSNull)
    XCTAssertTrue(unavailable["build"] is NSNull)
    XCTAssertTrue(IOSAppVersionMetadata.payload(name: "0.1.0\n", build: "2")["name"] is NSNull)
  }
  private func onMain(_ body: () throws -> Void) {
    if Thread.isMainThread {
      do { try body() } catch { XCTFail("Unexpected admission failure: \(error)") }
    } else { DispatchQueue.main.sync {
      do { try body() } catch { XCTFail("Unexpected admission failure: \(error)") }
    } }
  }
  private func fails(_ expected: IOSVaultFailure, _ body: () throws -> Void) {
    do { try body(); XCTFail("Unexpected admission") }
    catch { XCTAssertEqual(error as? IOSVaultFailure, expected) }
  }
  func testGenericSerializationIncludesPublicReplyAndRetainsSessionRoot() {
    onMain {
      let gate = IOSVaultStorageGate(), work = IOSGenericNativeWork(gate: gate)
      let call = try work.reserve(), handle = String(repeating: "a", count: 64)
      fails(.busy) { _ = try work.reserve() }
      fails(.busy) { _ = try gate.reserveRemoval() }
      work.finish(call, outcome: .retain(handle)) {
        fails(.busy) { _ = try work.reserve() }
        fails(.busy) { _ = try gate.reserveRemoval() }
      }
      XCTAssertTrue(work.hasOwner); XCTAssertFalse(work.hasPendingCall)
      let next = try work.reserve()
      XCTAssertEqual(next.priorHandle, handle)
      work.finish(next, outcome: .release) { fails(.busy) { _ = try gate.reserveRemoval() } }
      let removal = try gate.reserveRemoval(); removal.close()
    }
  }
  func testGenericInterruptedCallRetainsAcceptedWorkUntilMainFinalization() {
    onMain {
      let gate = IOSVaultStorageGate(), work = IOSGenericNativeWork(gate: gate)
      let call = try work.reserve()
      work.interrupt(verified: true)
      XCTAssertFalse(call.isCurrent)
      fails(.busy) { _ = try gate.reserveRemoval() }
      work.finish(call, outcome: .retain(String(repeating: "a", count: 64))) {}
      XCTAssertFalse(work.hasOwner)
      let removal = try gate.reserveRemoval(); removal.close()
    }
  }
  func testGenericUnknownCleanupBlocksBeforeTerminalReply() {
    onMain {
      let gate = IOSVaultStorageGate(), work = IOSGenericNativeWork(gate: gate)
      let call = try work.reserve()
      work.interrupt(verified: false)
      XCTAssertTrue(gate.hasCleanupFault)
      work.finish(call, outcome: .release) {
        fails(.storage) { _ = try call.owner.acquireUse() }
        fails(.storage) { _ = try gate.reserveRemoval() }
      }
      fails(.storage) { _ = try work.reserve() }
    }
  }
  func testGenericLifecycleReentryDuringReplyCannotRetainResetSession() {
    onMain {
      let gate = IOSVaultStorageGate(), work = IOSGenericNativeWork(gate: gate)
      let call = try work.reserve()
      work.finish(call, outcome: .retain(String(repeating: "a", count: 64))) { work.interrupt(verified: true) }
      XCTAssertFalse(work.hasOwner)
      let removal = try gate.reserveRemoval(); removal.close()
    }
  }
  func testGenericDuplicateFinishCannotReleaseOwnerInsideOriginalReply() {
    onMain {
      let gate = IOSVaultStorageGate(), work = IOSGenericNativeWork(gate: gate)
      let call = try work.reserve()
      work.finish(call, outcome: .release) {
        work.finish(call, outcome: .release) { XCTFail("Duplicate terminal reply") }
        fails(.busy) { _ = try gate.reserveRemoval() }
      }
      let removal = try gate.reserveRemoval(); removal.close()
    }
  }
  func testPermissionBackgroundRepliesOnceButKeepsExclusionUntilOsCallback() {
    onMain {
      let gate = IOSVaultStorageGate(), permission = IOSCameraPermissionOwner(gate: gate)
      var callback: ((Bool) -> Void)?, results: [Bool] = []
      try permission.request({ callback = $0 }, reply: { results.append($0) })
      permission.interrupt(); permission.interrupt()
      XCTAssertEqual(results, [false])
      XCTAssertTrue(permission.isPending)
      fails(.busy) { _ = try gate.reserveRemoval() }
      fails(.busy) { try permission.request({ _ in XCTFail("Duplicate OS prompt") }, reply: { _ in }) }
      callback?(true)
      XCTAssertEqual(results, [false]); XCTAssertFalse(permission.isPending)
      let removal = try gate.reserveRemoval(); removal.close()
    }
  }
  func testPermissionLateOldCallbackCannotReleaseReplacement() {
    onMain {
      let gate = IOSVaultStorageGate(), permission = IOSCameraPermissionOwner(gate: gate)
      var old: ((Bool) -> Void)?, current: ((Bool) -> Void)?
      try permission.request({ old = $0 }, reply: { XCTAssertTrue($0) })
      old?(true)
      try permission.request({ current = $0 }, reply: { XCTAssertFalse($0) })
      old?(true)
      XCTAssertTrue(permission.isPending)
      fails(.busy) { _ = try gate.reserveRemoval() }
      current?(false)
      XCTAssertFalse(permission.isPending)
      let removal = try gate.reserveRemoval(); removal.close()
    }
  }
  func testFirstPermissionCallbackBeforeInactivityWaitsForForegroundReturn() {
    onMain {
      let gate = IOSVaultStorageGate(), permission = IOSCameraPermissionOwner(gate: gate)
      var callback: ((Bool) -> Void)?, results: [Bool] = []
      try permission.request({ callback = $0 }, waitForForegroundReturn: true,
        reply: { results.append($0) })
      callback?(true)
      XCTAssertTrue(results.isEmpty)
      XCTAssertTrue(permission.isPending)
      fails(.busy) { _ = try gate.reserveOwner() }
      permission.didBecomeActive()
      XCTAssertTrue(results.isEmpty)
      permission.willResignActive()
      XCTAssertTrue(results.isEmpty)
      permission.didBecomeActive()
      XCTAssertEqual(results, [true]); XCTAssertFalse(permission.isPending)
      callback?(false); permission.didBecomeActive()
      XCTAssertEqual(results, [true])
      let removal = try gate.reserveRemoval(); removal.close()
    }
  }
  func testFirstPermissionForegroundReturnBeforeCallbackStillWaitsForOs() {
    onMain {
      for granted in [false, true] {
        let gate = IOSVaultStorageGate(), permission = IOSCameraPermissionOwner(gate: gate)
        var callback: ((Bool) -> Void)?, results: [Bool] = []
        try permission.request({ callback = $0 }, waitForForegroundReturn: true,
          reply: { results.append($0) })
        permission.willResignActive(); permission.didBecomeActive()
        XCTAssertTrue(results.isEmpty); XCTAssertTrue(permission.isPending)
        fails(.busy) { _ = try gate.reserveRemoval() }
        callback?(granted)
        XCTAssertEqual(results, [granted]); XCTAssertFalse(permission.isPending)
        let removal = try gate.reserveRemoval(); removal.close()
      }
    }
  }
  func testFirstPermissionCallbackDuringInactivityWaitsForActive() {
    onMain {
      let gate = IOSVaultStorageGate(), permission = IOSCameraPermissionOwner(gate: gate)
      var callback: ((Bool) -> Void)?, results: [Bool] = []
      try permission.request({ callback = $0 }, waitForForegroundReturn: true,
        reply: { results.append($0) })
      permission.willResignActive(); callback?(true)
      XCTAssertTrue(results.isEmpty); XCTAssertTrue(permission.isPending)
      fails(.busy) { _ = try gate.reserveRemoval() }
      permission.didBecomeActive()
      XCTAssertEqual(results, [true]); XCTAssertFalse(permission.isPending)
      let removal = try gate.reserveRemoval(); removal.close()
    }
  }
  func testFirstPermissionBackgroundAfterCallbackNeverPublishesGrant() {
    onMain {
      let gate = IOSVaultStorageGate(), permission = IOSCameraPermissionOwner(gate: gate)
      var callback: ((Bool) -> Void)?, results: [Bool] = []
      try permission.request({ callback = $0 }, waitForForegroundReturn: true,
        reply: { results.append($0) })
      callback?(true); permission.willResignActive()
      permission.interrupt()
      XCTAssertEqual(results, [false]); XCTAssertFalse(permission.isPending)
      permission.didBecomeActive(); callback?(true)
      XCTAssertEqual(results, [false])
      let removal = try gate.reserveRemoval(); removal.close()
    }
  }
  func testFirstPermissionBackgroundBeforeCallbackRetainsExclusionUntilDrain() {
    onMain {
      let gate = IOSVaultStorageGate(), permission = IOSCameraPermissionOwner(gate: gate)
      var callback: ((Bool) -> Void)?, results: [Bool] = []
      try permission.request({ callback = $0 }, waitForForegroundReturn: true,
        reply: { results.append($0) })
      permission.willResignActive(); permission.interrupt()
      permission.didBecomeActive()
      XCTAssertEqual(results, [false]); XCTAssertTrue(permission.isPending)
      fails(.busy) { _ = try gate.reserveRemoval() }
      callback?(true)
      XCTAssertEqual(results, [false]); XCTAssertFalse(permission.isPending)
      let removal = try gate.reserveRemoval(); removal.close()
    }
  }
  func testPermissionSynchronousAndDuplicateCallbackCannotReleaseDuringReply() {
    onMain {
      let gate = IOSVaultStorageGate(), permission = IOSCameraPermissionOwner(gate: gate)
      var callback: ((Bool) -> Void)?, replies = 0
      try permission.request({ callback = $0; $0(true) }, reply: { granted in
        XCTAssertTrue(granted); replies += 1
        callback?(true)
        self.fails(.busy) { _ = try gate.reserveRemoval() }
        self.fails(.busy) { try permission.request({ _ in XCTFail("Reentrant OS request") }, reply: { _ in }) }
      })
      XCTAssertEqual(replies, 1)
      let removal = try gate.reserveRemoval(); removal.close()
    }
  }
  func testPermissionCannotInvokeOsDuringForeignCustodyOrRemoval() {
    onMain {
      let gate = IOSVaultStorageGate(), permission = IOSCameraPermissionOwner(gate: gate)
      let owner = try gate.reserveOwner()
      fails(.busy) { try permission.request({ _ in XCTFail("Unexpected OS request") }, reply: { _ in }) }
      owner.close()
      let removal = try gate.reserveRemoval()
      fails(.busy) { try permission.request({ _ in XCTFail("Unexpected OS request") }, reply: { _ in }) }
      removal.close()
    }
  }
  func testDetachedCameraStopRetainsExclusionThroughActualQueueDrain() throws {
    let gate = IOSVaultStorageGate(), owner = try gate.reserveOwner(), use = try owner.acquireUse()
    let entered = expectation(description: "camera stop entered"), finished = expectation(description: "camera stop drained")
    let release = DispatchSemaphore(value: 0)
    var running = true
    owner.close()
    IOSCameraShutdown.stop(on: DispatchQueue(label: "test.camera.stop"), use: use,
      isRunning: { running }, stopRunning: {
        entered.fulfill(); XCTAssertEqual(release.wait(timeout: .now() + 8), .success); running = false
      }, completion: { finished.fulfill() })
    wait(for: [entered], timeout: 8)
    fails(.busy) { _ = try gate.reserveRemoval() }
    release.signal()
    wait(for: [finished], timeout: 8)
    let removal = try gate.reserveRemoval(); removal.close()
  }
  func testUnconfirmedCameraStopPoisonsCustodyBeforeCompletion() throws {
    let gate = IOSVaultStorageGate(), owner = try gate.reserveOwner(), use = try owner.acquireUse()
    let finished = expectation(description: "unconfirmed stop blocked")
    owner.close()
    IOSCameraShutdown.stop(on: DispatchQueue(label: "test.camera.stop"), use: use,
      isRunning: { true }, stopRunning: {}, completion: {
        XCTAssertTrue(gate.hasCleanupFault); finished.fulfill()
      })
    wait(for: [finished], timeout: 8)
    fails(.storage) { _ = try gate.reserveRemoval() }
  }
}
