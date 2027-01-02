import AVFoundation
import Foundation
import UIKit
import XCTest
@testable import Runner

final class UnifiedScanTests: XCTestCase {
  private let id = String(repeating: "a", count: 64)
  private let commandHandle = String(repeating: "2", count: 64)
  private let commandSelected = String(repeating: "3", count: 64)
  // Classification accepts this hand-written shape, but round intake refuses it.
  private let malformedSinglePartRequest: [UInt8] = [8, 1, 16, 4, 24, 2, 37, 255, 18, 217, 65, 40, 1, 48, 0, 58, 2, 0, 0, 69, 139, 222, 173, 133]

  private func command(_ extra: [String: Any] = [:]) -> [String: Any] {
    ["version": 1, "id": id, "handle": commandHandle, "generation": Int64(7)]
      .merging(extra) { _, new in new }
  }

  func testUnifiedCommandsUseExactClosedMapsAndStrictPositiveGeneration() {
    XCTAssertNotNil(IOSUnifiedScanCommand.parse(
      method: "startUnifiedScan", arguments: ["version": 2, "id": id, "purpose": "any"]))
    for method in [
      "adoptUnifiedScan", "cancelUnifiedScan",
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
      arguments: command(["selection": "request", "selectedHandle": commandSelected])))
    XCTAssertNil(IOSUnifiedScanCommand.parse(
      method: "acknowledgeUnifiedScanSelection",
      arguments: command(["selection": "request", "selectedHandle": commandHandle])))
    XCTAssertNil(IOSUnifiedScanCommand.parse(
      method: "acknowledgeUnifiedScanSelection",
      arguments: command(["selection": "other", "selectedHandle": commandSelected])))
    XCTAssertNil(IOSUnifiedScanCommand.parse(
      method: "startUnifiedScan", arguments: ["version": true, "id": id, "purpose": "any"]))
    XCTAssertNil(IOSUnifiedScanCommand.parse(
      method: "startUnifiedScan", arguments: ["version": 2, "id": String(repeating: "0", count: 64), "purpose": "any"]))
  }

  func testOnlyStartUsesVersionTwoWithRequiredClosedPurpose() {
    for purpose in ["any", "address"] {
      let parsed = IOSUnifiedScanCommand.parse(method: "startUnifiedScan",
        arguments: ["version": 2, "id": id, "purpose": purpose])
      XCTAssertEqual(parsed?.purpose?.rawValue, purpose)
    }
    for version: Any in [1, 2.0, true, "2", NSNull()] {
      XCTAssertNil(IOSUnifiedScanCommand.parse(method: "startUnifiedScan",
        arguments: ["version": version, "purpose": "address"]))
    }
    for purpose: Any in ["request", "ADDRESS", "", true, 1, NSNull()] {
      XCTAssertNil(IOSUnifiedScanCommand.parse(method: "startUnifiedScan",
        arguments: ["version": 2, "id": id, "purpose": purpose]))
    }
    for arguments: [String: Any] in [
      ["version": 1, "id": id],
      ["version": 2, "id": id],
      ["version": 2, "id": id, "purpose": "address", "extra": 1],
    ] {
      XCTAssertNil(IOSUnifiedScanCommand.parse(method: "startUnifiedScan", arguments: arguments))
    }
    for method in ["adoptUnifiedScan", "cancelUnifiedScan", "acknowledgeUnifiedScanCancelledHidden"] {
      XCTAssertNil(IOSUnifiedScanCommand.parse(method: method, arguments: command(["version": 2])))
      XCTAssertNil(IOSUnifiedScanCommand.parse(method: method, arguments: command(["purpose": "address"])))
      XCTAssertNil(IOSUnifiedScanCommand.parse(method: method, arguments: command())?.purpose)
    }
  }

  func testScanFlowFixtureMatchesNativeRelayContract() throws {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("../../../fixtures/app/scan_flow_v1.json")
    let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    let singlePart = try XCTUnwrap(root["singlePartRequest"] as? [UInt8])
    XCTAssertTrue(singlePart.starts(with: [8, 1, 16, 4]))
    let events = try XCTUnwrap(root["events"] as? [String: Int])
    XCTAssertEqual(events["unifiedScanStart"], Int(VAULT_LIFECYCLE_UNIFIED_SCAN_START))
    XCTAssertEqual(events["cameraQuiet"], Int(VAULT_LIFECYCLE_UNIFIED_CAMERA_QUIET))
    XCTAssertEqual(events["cameraClosed"], Int(VAULT_LIFECYCLE_UNIFIED_CAMERA_CLOSED))
    XCTAssertEqual(events["selected"], Int(VAULT_LIFECYCLE_UNIFIED_SELECTED))
    XCTAssertEqual(events["workFailed"], Int(VAULT_LIFECYCLE_UNIFIED_WORK_FAILED))
    XCTAssertEqual(events["selectionSeen"], Int(VAULT_LIFECYCLE_UNIFIED_SELECTION_SEEN))
    XCTAssertEqual(events["cancel"], Int(VAULT_LIFECYCLE_UNIFIED_CANCEL))
    XCTAssertEqual(events["cancelledHidden"], Int(VAULT_LIFECYCLE_UNIFIED_CANCELLED_HIDDEN))
    XCTAssertEqual(events["selectedRetired"], Int(VAULT_LIFECYCLE_UNIFIED_SELECTED_RETIRED))
    XCTAssertEqual(events["effectsDone"], Int(VAULT_LIFECYCLE_UNIFIED_EFFECTS_DONE))
    let effects = try XCTUnwrap(root["effects"] as? [String: Int])
    XCTAssertEqual(effects["cameraClose"], Int(VAULT_LIFECYCLE_EFFECT_CAMERA_CLOSE))
    XCTAssertEqual(effects["cameraChanged"], Int(VAULT_SCAN_SIGNAL_CAMERA_CHANGED))
    XCTAssertEqual(effects["cover"], Int(VAULT_LIFECYCLE_EFFECT_UNIFIED_COVER))
    XCTAssertEqual(effects["retire"], Int(VAULT_LIFECYCLE_EFFECT_UNIFIED_RETIRE))
    XCTAssertEqual(effects["changed"], Int(VAULT_SCAN_SIGNAL_UNIFIED_CHANGED))
    let facts = try XCTUnwrap(root["facts"] as? [String: Int])
    XCTAssertEqual(facts["foreground"], Int(VAULT_FACT_FOREGROUND))
    XCTAssertEqual(facts["addressOnly"], Int(VAULT_FACT_ADDRESS_ONLY))
    XCTAssertEqual(facts["deliberate"], Int(VAULT_FACT_DELIBERATE))
    let phases = try XCTUnwrap(root["phases"] as? [String: Int])
    XCTAssertEqual(phases["candidate"], Int(VAULT_UNIFIED_PHASE_CANDIDATE))
    XCTAssertEqual(phases["handoff"], Int(VAULT_UNIFIED_PHASE_HANDOFF))
    XCTAssertEqual(phases["closed"], Int(VAULT_UNIFIED_PHASE_CLOSED))
    let codes = try XCTUnwrap(root["codes"] as? [String: Int])
    XCTAssertEqual(codes["unsupportedQr"], Int(VAULT_FLOW_CODE_UNSUPPORTED_QR))
    XCTAssertEqual(codes["paymentLink"], Int(VAULT_FLOW_CODE_PAYMENT_LINK))
    XCTAssertEqual(codes["scanPurposeRequestNotAllowed"], Int(VAULT_FLOW_CODE_SCAN_PURPOSE_REQUEST_NOT_ALLOWED))
    let flags = try XCTUnwrap(root["flags"] as? [String: Int])
    XCTAssertEqual(flags["mailboxReady"], Int(VAULT_FLOW_FLAG_MAILBOX_READY))
    XCTAssertEqual(flags["mailboxRetired"], Int(VAULT_FLOW_FLAG_MAILBOX_RETIRED))
    XCTAssertEqual((root["cases"] as? [[String: Any]])?.count ?? 0, 6)
  }

  private func addressFixture() throws -> String {
    let name = IOSVaultNetwork.selected == .mainnet
      ? "mainnet-receive-addresses" : "receive-addresses"
    let source = try XCTUnwrap(Bundle(for: SharedSpendTests.self).url(
      forResource: name, withExtension: "json"))
    let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: source)) as? [String: Any])
    let cases = try XCTUnwrap(root["cases"] as? [[String: Any]])
    return try XCTUnwrap(cases[1]["address"] as? String)
  }

  private final class UnifiedBridgeFixture {
    let bridge: NativeBridge
    let vault: IOSVaultCoordinator
    let messenger: NativeBridgeTestMessenger
    let store: IOSMultiWalletStore
    let directory: URL
    var ticket: UInt64?
    var privacyWindow: VaultTests.PrivacyWindowContext?

    init(bridge: NativeBridge, vault: IOSVaultCoordinator, messenger: NativeBridgeTestMessenger,
         store: IOSMultiWalletStore, directory: URL) {
      self.bridge = bridge; self.vault = vault; self.messenger = messenger
      self.store = store; self.directory = directory
    }
  }

  private func makeUnifiedBridgeFixture(
    sessionSnapshot: IOSSessionSnapshot? = nil, bindWindow: Bool = false
  ) throws -> UnifiedBridgeFixture {
    let admission = IOSRustAdmission(), storageGate = IOSVaultStorageGate()
    let fixture = try VaultTests.realUnifiedBridgeFixture(
      admission: admission, storageGate: storageGate, sessionSnapshot: sessionSnapshot)
    let messenger = NativeBridgeTestMessenger()
    let result = UnifiedBridgeFixture(bridge: fixture.bridge, vault: fixture.vault, messenger: messenger,
      store: fixture.store, directory: fixture.directory)
    if bindWindow {
      result.privacyWindow = try VaultTests().privacyWindow(fixture.bridge, messenger)
    } else {
      onMain {
        messenger.configure(fixture.bridge, presenter: nil)
        fixture.bridge.didBecomeActive()
      }
    }
    onMain { NativeBridgeTestMessenger.resumeReadiness(for: fixture.bridge) }
    return result
  }

  private func tearDownUnifiedBridgeFixture(_ fixture: UnifiedBridgeFixture) {
    defer { onMain { fixture.privacyWindow?.close() } }
    endLiveUnifiedTickets(fixture.bridge, extra: fixture.ticket)
    onMain { fixture.vault.stop() }
    let cleaned = expectation(description: "native cleanup")
    onMain { fixture.vault.cancel { _ in cleaned.fulfill() } }
    wait(for: [cleaned], timeout: 8)
    withExtendedLifetime(fixture.bridge) {}
    onMain { try? fixture.store.lockUntilSettled() }
    try? FileManager.default.removeItem(at: fixture.directory)
  }

  private func endLiveUnifiedTickets(_ bridge: NativeBridge, extra: UInt64? = nil) {
    let tickets = onMain { [bridge.unifiedScans.operation?.ticket,
                            bridge.unifiedScans.selectedRequest?.ticket, extra] }
    for ticket in Set(tickets.compactMap { $0 }) where ticket != 0 &&
        vault_work_retirement(ticket) != UInt32.max {
      XCTAssertEqual(vault_work_end(ticket), 0)
    }
  }

  private func unifiedCommand(id: String, handle: String, generation: Int64) -> [String: Any] {
    ["version": 1, "id": id, "handle": handle, "generation": generation]
  }

  private func startUnifiedAddressCandidate(
    _ bridge: NativeBridge, _ messenger: NativeBridgeTestMessenger, frame: String
  ) throws -> (handle: String, generation: Int64, lease: IOSRustCameraLease) {
    let started = try XCTUnwrap(channelCall(messenger, "startUnifiedScan",
      ["version": 2, "id": id, "purpose": "any"]) as? [String: Any])
    let sourceHandle = try XCTUnwrap(started["handle"] as? String)
    let generation = try XCTUnwrap(started["generation"] as? Int64)
    var lease: IOSRustCameraLease?
    onMain {
      guard let reserved = reserveTestCamera(bridge, viewId: 901, handle: sourceHandle) else {
        XCTFail("reserve unified source camera"); return
      }
      lease = reserved.lease
      XCTAssertEqual(startTestCamera(bridge, cameraId: reserved.lease.cameraId), 0)
    }
    let camera = try XCTUnwrap(lease)
    var response: [String: Any] = [:]
    let replied = expectation(description: "unified address frame")
    onMain {
      bridge.submitScanFrame(cameraId: camera.cameraId, consumerEpoch: camera.consumerEpoch, handle: sourceHandle, fragment: IOSQrPayload(bytes: Array(frame.utf8))) { data, claim in
        bridge.finishScanFrame(cameraId: camera.cameraId, claim: claim, delivered: true)
        response = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        replied.fulfill()
      }
    }
    wait(for: [replied], timeout: 8)
    XCTAssertEqual(response["ok"] as? Bool, true, "\(response)")
    XCTAssertEqual(response["status"] as? String, "unifiedCandidate", "\(response)")
    return (sourceHandle, generation, camera)
  }

  private func startOpenUnifiedScan(
    _ fixture: UnifiedBridgeFixture, scanId: String, viewId: Int64 = 903
  ) throws -> (handle: String, generation: Int64, lease: IOSRustCameraLease,
               host: IOSTestRustCameraHost) {
    let started = try XCTUnwrap(channelCall(fixture.messenger, "startUnifiedScan",
      ["version": 2, "id": scanId, "purpose": "any"]) as? [String: Any])
    fixture.ticket = onMain { fixture.bridge.unifiedScans.operation?.ticket }
    let handle = try XCTUnwrap(started["handle"] as? String)
    let generation = try XCTUnwrap(started["generation"] as? Int64)
    var lease: IOSRustCameraLease?
    var host: IOSTestRustCameraHost?
    onMain {
      guard let reserved = reserveTestCamera(fixture.bridge, viewId: viewId, handle: handle) else {
        XCTFail("reserve open unified camera"); return
      }
      lease = reserved.lease
      host = reserved.host
      XCTAssertEqual(startTestCamera(fixture.bridge, cameraId: reserved.lease.cameraId), 0)
    }
    return (handle, generation, try XCTUnwrap(lease), try XCTUnwrap(host))
  }

  func testCancelledUnifiedAddressAdoptionReleasesAddressOwner() throws {
    let admission = IOSRustAdmission(), storageGate = IOSVaultStorageGate()
    let fixture = try VaultTests.realUnifiedBridgeFixture(admission: admission, storageGate: storageGate)
    let bridge = fixture.bridge, vault = fixture.vault
    let messenger = NativeBridgeTestMessenger()
    onMain {
      messenger.configure(bridge, presenter: nil)
      bridge.didBecomeActive()
      NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    defer {
      onMain { vault.stop() }
      let cleaned = expectation(description: "native cleanup")
      onMain { vault.cancel { _ in cleaned.fulfill() } }
      wait(for: [cleaned], timeout: 8)
      withExtendedLifetime(bridge) {}
      onMain { try? fixture.store.lockUntilSettled() }
      try? FileManager.default.removeItem(at: fixture.directory)
    }
    defer { endLiveUnifiedTickets(bridge) }
    let candidate = try startUnifiedAddressCandidate(bridge, messenger, frame: try addressFixture())
    let command = try XCTUnwrap(IOSUnifiedScanCommand.parse(method: "adoptUnifiedScan",
      arguments: ["version": 1, "id": id, "handle": candidate.handle,
                  "generation": candidate.generation]))
    var held: (() -> Void)?
    let nativeReplied = expectation(description: "address adoption native status")
    let original = bridge.unifiedScans.adoptAddressNative
    bridge.unifiedScans.adoptAddressNative = { ticket, completion in
      original(ticket) { status in
        held = { completion(status) }
        nativeReplied.fulfill()
      }
    }
    var adoptReply: Result<[String: Any], IOSVaultFailure>?
    onMain {
      bridge.unifiedScans.acknowledgeHidden(command) { adoptReply = $0 }
      XCTAssertNil(adoptReply)
    }
    wait(for: [nativeReplied], timeout: 8)
    var hiddenReply: Result<[String: Any], IOSVaultFailure>?
    let hiddenDone = expectation(description: "cancelled hidden closes")
    onMain {
      XCTAssertEqual(bridge.unifiedScans.cancel(command)["status"] as? String, "revoked")
      bridge.unifiedScans.acknowledgeCancelledHidden(command) {
        hiddenReply = $0; hiddenDone.fulfill()
      }
      held?()
      held = nil
    }
    wait(for: [hiddenDone], timeout: 8)
    XCTAssertEqual((try? hiddenReply?.get())?["status"] as? String, "closed")
    XCTAssertEqual(adoptReply?.failure, .cancelled)
    XCTAssertFalse(bridge.addressScans.hasOwner, "Address adoption owner must be acknowledged after cancel")
    XCTAssertFalse(bridge.unifiedScans.hasOwner)
    XCTAssertFalse(bridge.cameraAdapter.hasCamera)
  }

  func testLostAdoptReplyAfterScanClosedStillAnswersCancelled() throws {
    let admission = IOSRustAdmission(), storageGate = IOSVaultStorageGate()
    let fixture = try VaultTests.realUnifiedBridgeFixture(admission: admission, storageGate: storageGate)
    let bridge = fixture.bridge, vault = fixture.vault
    let messenger = NativeBridgeTestMessenger()
    onMain {
      messenger.configure(bridge, presenter: nil)
      bridge.didBecomeActive()
      NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    defer {
      onMain { vault.stop() }
      let cleaned = expectation(description: "native cleanup")
      onMain { vault.cancel { _ in cleaned.fulfill() } }
      wait(for: [cleaned], timeout: 8)
      withExtendedLifetime(bridge) {}
      onMain { try? fixture.store.lockUntilSettled() }
      try? FileManager.default.removeItem(at: fixture.directory)
    }
    defer { endLiveUnifiedTickets(bridge) }
    let candidate = try startUnifiedAddressCandidate(bridge, messenger, frame: try addressFixture())
    let command = try XCTUnwrap(IOSUnifiedScanCommand.parse(method: "adoptUnifiedScan",
      arguments: ["version": 1, "id": id, "handle": candidate.handle,
                  "generation": candidate.generation]))
    var pending: ((UInt32?) -> Void)?
    var adoptReply: Result<[String: Any], IOSVaultFailure>?
    onMain {
      bridge.unifiedScans.adoptAddressNative = { _, completion in pending = completion }
      bridge.unifiedScans.acknowledgeHidden(command) { adoptReply = $0 }
      XCTAssertNil(adoptReply)
    }
    let saved = try XCTUnwrap(bridge.unifiedScans.operation)
    onMain {
      bridge.unifiedScans.operation = nil
      pending?(nil)
      XCTAssertEqual(adoptReply?.failure, .cancelled)
      bridge.unifiedScans.operation = saved
    }
    var hiddenReply: Result<[String: Any], IOSVaultFailure>?
    let hiddenDone = expectation(description: "cancelled address closes cleanly")
    onMain {
      _ = bridge.unifiedScans.cancel(command)
      bridge.unifiedScans.acknowledgeCancelledHidden(command) {
        hiddenReply = $0; hiddenDone.fulfill()
      }
    }
    wait(for: [hiddenDone], timeout: 8)
    XCTAssertEqual((try? hiddenReply?.get())?["status"] as? String, "closed")
    XCTAssertFalse(bridge.unifiedScans.hasOwner)
    XCTAssertFalse(bridge.cameraAdapter.hasCamera)
  }

  func testUnifiedSinglePartRequestThroughBridgeReachesCameraStop() throws {
    let single = try singlePartRequestFixture()
    try assertUnifiedRequestThroughBridge(frames: [single])
  }

  func testUnifiedMalformedSinglePartRequestRefusalAllowsNextScan() throws {
    let fixture = try makeUnifiedBridgeFixture(bindWindow: true)
    defer { tearDownUnifiedBridgeFixture(fixture) }
    onMain { XCTAssertFalse(fixture.bridge.requiresPrivacyCover) }
    let started = try startOpenUnifiedScan(fixture, scanId: id)
    var response: [String: Any] = [:]
    let replied = expectation(description: "malformed request classified as candidate")
    onMain {
      fixture.bridge.submitScanFrame(cameraId: started.lease.cameraId, consumerEpoch: started.lease.consumerEpoch, handle: started.handle,
        fragment: IOSQrPayload(bytes: malformedSinglePartRequest)) { data, claim in
        fixture.bridge.finishScanFrame(cameraId: started.lease.cameraId, claim: claim, delivered: true)
        response = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        replied.fulfill()
      }
    }
    wait(for: [replied], timeout: 8)
    XCTAssertEqual(response["ok"] as? Bool, true, "\(response)")
    XCTAssertEqual(response["status"] as? String, "unifiedCandidate", "\(response)")
    let command = unifiedCommand(id: id, handle: started.handle, generation: started.generation)
    let observer = NotificationCenter.default.addObserver(forName: NativeBridge.accountDisplayRevoked,
      object: nil, queue: .main) { _ in XCTFail("A request refusal must not cover the app") }
    defer { NotificationCenter.default.removeObserver(observer) }
    let refused = channelCall(fixture.messenger, "adoptUnifiedScan", command)
    let error = try XCTUnwrap(refused as? FlutterError)
    XCTAssertEqual(error.code, "vault_native_status")
    let details = try XCTUnwrap(error.details as? [String: Any])
    XCTAssertEqual(details["nativeStatus"] as? UInt32, 1)
    XCTAssertNotEqual(error.code, "vault_storage")
    onMain { XCTAssertFalse(fixture.bridge.privacyCoverHeld) }
    XCTAssertFalse(fixture.bridge.unifiedScans.hasCleanupFault)
    XCTAssertEqual((channelCall(fixture.messenger, "cancelUnifiedScan", command) as? [String: Any])?["status"] as? String, "revoked")
    let hidden = channelCall(fixture.messenger, "acknowledgeUnifiedScanCancelledHidden", command)
    XCTAssertEqual((hidden as? [String: Any])?["status"] as? String, "closed")
    XCTAssertFalse(fixture.bridge.unifiedScans.hasOwner)
    XCTAssertFalse(fixture.bridge.cameraAdapter.hasCamera)
    onMain { XCTAssertFalse(fixture.bridge.requiresPrivacyCover) }
    let nextId = String(repeating: "b", count: 64)
    let next = try startOpenUnifiedScan(fixture, scanId: nextId)
    XCTAssertEqual(next.handle.count, 64)
    XCTAssertTrue(fixture.bridge.cameraAdapter.hasCamera)
    let nextCommand = unifiedCommand(id: nextId, handle: next.handle, generation: next.generation)
    XCTAssertEqual((channelCall(fixture.messenger, "cancelUnifiedScan", nextCommand) as? [String: Any])?["status"] as? String, "revoked")
    let nextHidden = channelCall(fixture.messenger, "acknowledgeUnifiedScanCancelledHidden", nextCommand)
    XCTAssertEqual((nextHidden as? [String: Any])?["status"] as? String, "closed")
    XCTAssertFalse(fixture.bridge.cameraAdapter.hasCamera)
  }

  func testUnifiedMultiPartRequestThroughBridgeReachesCameraStop() throws {
    let source = try XCTUnwrap(Bundle(for: SharedSpendTests.self).url(
      forResource: "prepared-round-frames", withExtension: "json"))
    let corpus = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: source)) as? [String: Any])
    let frames = try XCTUnwrap((corpus["frames"] as? [String: [[UInt8]]])?["ordinary"])
    XCTAssertGreaterThan(frames.count, 1)
    try assertUnifiedRequestThroughBridge(frames: frames)
  }

  func testUnifiedSelectedCleanupWithoutSelectionAcknowledgementReleasesCapture() throws {
    let single = try singlePartRequestFixture()
    try assertUnifiedRequestThroughBridge(frames: [single], acknowledgeSelection: false)
  }

  func testSelectedRequestCleanupReleasesCoverAcrossSelectionBoundary() throws {
    let single = try singlePartRequestFixture()
    for acknowledged in [false, true] {
      for method in ["cancelSigningScan", "cancelSigningScanById", "terminateSigningOperation"] {
        try assertUnifiedRequestThroughBridge(frames: [single], acknowledgeSelection: acknowledged,
                                              cleanupMethod: method)
      }
    }
  }

  func testUnifiedScanTransientInactivityKeepsOwnerAndRestoresWake() throws {
    let fixture = try makeUnifiedBridgeFixture()
    defer { tearDownUnifiedBridgeFixture(fixture) }
    let started = try XCTUnwrap(channelCall(fixture.messenger, "startUnifiedScan",
      ["version": 2, "id": id, "purpose": "any"]) as? [String: Any])
    let handle = try XCTUnwrap(started["handle"] as? String)
    let generation = try XCTUnwrap(started["generation"] as? Int64)
    onMain { XCTAssertTrue(UIApplication.shared.isIdleTimerDisabled) }
    onMain { fixture.bridge.willResignActive() }
    XCTAssertTrue(fixture.bridge.unifiedScans.hasOwner)
    onMain { XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled) }
    let ticket = try XCTUnwrap(onMain { fixture.bridge.unifiedScans.operation?.ticket })
    XCTAssertEqual(vault_unified_flow_snapshot(ticket).phase, UInt32(VAULT_UNIFIED_PHASE_SCANNING))
    onMain {
      fixture.bridge.didBecomeActive()
      NativeBridgeTestMessenger.resumeReadiness(for: fixture.bridge)
      XCTAssertTrue(UIApplication.shared.isIdleTimerDisabled)
    }
    XCTAssertTrue(fixture.bridge.unifiedScans.hasOwner)
    let command = unifiedCommand(id: id, handle: handle, generation: generation)
    XCTAssertEqual((channelCall(fixture.messenger, "cancelUnifiedScan", command) as? [String: Any])?["status"] as? String, "revoked")
    XCTAssertEqual((channelCall(fixture.messenger, "acknowledgeUnifiedScanCancelledHidden", command) as? [String: Any])?["status"] as? String, "closed")
    XCTAssertFalse(fixture.bridge.unifiedScans.hasOwner)
    onMain { XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled) }
  }

  func testUnifiedNilWorkerReplyAfterLockAnswersCancelledWithoutStorageFault() throws {
    let fixture = try makeUnifiedBridgeFixture()
    defer { tearDownUnifiedBridgeFixture(fixture) }
    let candidate = try startUnifiedAddressCandidate(fixture.bridge, fixture.messenger, frame: try addressFixture())
    let command = try XCTUnwrap(IOSUnifiedScanCommand.parse(method: "adoptUnifiedScan",
      arguments: unifiedCommand(id: id, handle: candidate.handle, generation: candidate.generation)))
    var held: ((UInt32?) -> Void)?
    var adoptReply: Result<[String: Any], IOSVaultFailure>?
    let replied = expectation(description: "nil worker reply answers cancelled")
    onMain {
      fixture.bridge.unifiedScans.adoptAddressNative = { _, completion in held = completion }
      fixture.bridge.unifiedScans.acknowledgeHidden(command) {
        adoptReply = $0; replied.fulfill()
      }
    }
    XCTAssertNotNil(held)
    onMain { fixture.vault.lifecycleDriver.lockImmediately() }
    let ticket = try XCTUnwrap(onMain { fixture.bridge.unifiedScans.operation?.ticket })
    let drained = expectation(for: NSPredicate { _, _ in
      vault_unified_flow_snapshot(ticket).phase >= UInt32(VAULT_UNIFIED_PHASE_DRAINED)
    }, evaluatedWith: nil, handler: nil)
    wait(for: [drained], timeout: 8)
    onMain { held?(nil); held = nil }
    wait(for: [replied], timeout: 8)
    XCTAssertEqual(adoptReply?.failure, .cancelled)
    XCTAssertFalse(fixture.bridge.unifiedScans.hasCleanupFault)
    var hiddenReply: Result<[String: Any], IOSVaultFailure>?
    let hiddenDone = expectation(description: "nil worker reply cleanup closes")
    onMain {
      fixture.bridge.unifiedScans.acknowledgeCancelledHidden(command) {
        hiddenReply = $0; hiddenDone.fulfill()
      }
    }
    wait(for: [hiddenDone], timeout: 8)
    XCTAssertEqual((try? hiddenReply?.get())?["status"] as? String, "closed")
    XCTAssertFalse(fixture.bridge.unifiedScans.hasOwner)
    XCTAssertFalse(fixture.bridge.cameraAdapter.hasCamera)
  }

  func testSelectedRequestMailboxHintSuppressesDirectSharedSpendUntilPresentationRetired() throws {
    let frames = try ordinaryMultipartFrames()
    let testId = id
    try assertUnifiedRequestThroughBridge(frames: frames, selectedHook: { bridge, messenger, selectedHandle, expected in
      XCTAssertGreaterThan(expected, 1)
      var outbound: [FlutterMethodCall] = []
      self.onMain { messenger.outbound = { outbound.append($0) } }
      let progress: [String: Any] = [
        "version": 1, "kind": "sharedSpend", "id": testId, "phase": "scanProgress",
        "result": ["uniqueFragments": 4, "expectedFragments": expected],
      ]
      self.onMain { bridge.handleSigningRoundEvent(progress) }
      XCTAssertEqual(outbound.map(\.method), ["selectedScanStateChanged"])
      let hint = try XCTUnwrap(outbound.first?.arguments as? [String: Any])
      XCTAssertEqual(hint["id"] as? String, testId)
      XCTAssertEqual(hint["handle"] as? String, selectedHandle)
      let revision = ((hint["revision"] as? NSNumber)?.intValue ?? (hint["revision"] as? Int)) ?? -1
      XCTAssertEqual(revision, 2)
      outbound.removeAll()
      self.onMain { XCTAssertTrue(bridge.unifiedScans.retireSelectedMailbox(testId)) }
      self.onMain { bridge.handleSigningRoundEvent(progress) }
      XCTAssertTrue(outbound.contains { $0.method == "sharedSpendEvent" },
        "Retired selected requests release the direct sharedSpend path")
      XCTAssertFalse(outbound.contains { $0.method == "selectedScanStateChanged" })
      self.onMain { messenger.outbound = nil }
    })
  }

  private func singlePartRequestFixture() throws -> [UInt8] {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("../../../fixtures/app/scan_flow_v1.json")
    let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    let value = try XCTUnwrap(root["singlePartRequest"] as? [UInt8])
    XCTAssertTrue(value.starts(with: [8, 1, 16, 4]))
    return value
  }

  private func ordinaryMultipartFrames() throws -> [[UInt8]] {
    let source = try XCTUnwrap(Bundle(for: SharedSpendTests.self).url(
      forResource: "prepared-round-frames", withExtension: "json"))
    let corpus = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: source)) as? [String: Any])
    let frames = try XCTUnwrap((corpus["frames"] as? [String: [[UInt8]]])?["ordinary"])
    XCTAssertGreaterThan(frames.count, 1)
    return frames
  }

  private func onMain<T>(_ body: () throws -> T) rethrows -> T {
    if Thread.isMainThread { return try body() }
    return try DispatchQueue.main.sync(execute: body)
  }

  private func channelCall(_ messenger: NativeBridgeTestMessenger, _ method: String, _ arguments: Any?) -> Any? {
    let done = expectation(description: "native MethodChannel replies to \(method)")
    var value: Any?
    onMain { messenger.call(method, arguments: arguments) { value = $0; done.fulfill() } }
    wait(for: [done], timeout: 8)
    return value
  }

  func testSameIdContinuationScanDeliversDirectEventsAfterRetirement() throws {
    let single = try singlePartRequestFixture()
    let testId = id
    try assertUnifiedRequestThroughBridge(frames: [single], afterHidden: { bridge, messenger in
      var outbound: [FlutterMethodCall] = []
      self.onMain { messenger.outbound = { outbound.append($0) } }
      let started = try XCTUnwrap(self.channelCall(messenger, "startUnifiedScan",
        ["version": 2, "id": testId, "purpose": "any"]) as? [String: Any])
      let handle = try XCTUnwrap(started["handle"] as? String)
      let generation = try XCTUnwrap(started["generation"] as? Int64)
      XCTAssertTrue(self.onMain { bridge.unifiedScans.hasOwner })
      let event: [String: Any] = [
        "version": 1, "kind": "sharedSpend", "id": testId, "phase": "scanProgress",
        "result": ["uniqueFragments": 2, "expectedFragments": 3],
      ]
      self.onMain { bridge.handleSigningRoundEvent(event) }
      XCTAssertTrue(outbound.contains { call in
        guard call.method == "sharedSpendEvent",
              let value = call.arguments as? [String: Any] else { return false }
        return value["id"] as? String == testId && value["phase"] as? String == "scanProgress"
      }, "A same-id continuation scan has no live selected mailbox and must deliver directly")
      let command = self.unifiedCommand(id: testId, handle: handle, generation: generation)
      _ = self.channelCall(messenger, "cancelUnifiedScan", command)
      _ = self.channelCall(messenger, "acknowledgeUnifiedScanCancelledHidden", command)
      self.onMain { messenger.outbound = nil }
    })
  }

  func testRevokedAndErrorBetweenScanReadyAndReviewAckAreDeliveredAndEndTheScope() throws {
    let frames = try ordinaryMultipartFrames()
    let testId = id
    for phase in ["revoked", "error"] {
      try assertUnifiedRequestThroughBridge(frames: frames, readyHook: { bridge, messenger, selectedHandle, _ in
        var outbound: [FlutterMethodCall] = []
        self.onMain { messenger.outbound = { outbound.append($0) } }
        if phase == "revoked" {
          self.onMain { bridge.captureProtectionChanged() }
        } else {
          self.onMain { bridge.signingRounds.previewFailed(id: testId, handle: selectedHandle) }
        }
        let delivered = outbound.contains { call in
          guard call.method == "sharedSpendEvent",
                let value = call.arguments as? [String: Any] else { return false }
          return value["id"] as? String == testId && value["phase"] as? String == phase
        }
        XCTAssertTrue(delivered, "\(phase) must take the direct sharedSpend path while the mailbox is live")
        if phase == "revoked" {
          // Native notified the exact owner; product Dart terminates that round.
          _ = self.channelCall(messenger, "terminateSigningOperation", ["version": 1, "id": testId])
        }
        let scopeEnded = self.expectation(description: "\(phase) ends signing scope")
        func pollScope(_ remaining: Int) {
          self.onMain {
            if !bridge.signingRounds.hasOwner || remaining == 0 {
              scopeEnded.fulfill()
            } else {
              DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { pollScope(remaining - 1) }
            }
          }
        }
        pollScope(150)
        self.wait(for: [scopeEnded], timeout: 4)
        self.onMain { XCTAssertFalse(bridge.signingRounds.hasOwner, "\(phase) must end the signing scope") }
        self.onMain { messenger.outbound = nil }
      })
    }
  }

  private func assertUnifiedRequestThroughBridge(
    frames: [[UInt8]], acknowledgeSelection: Bool = true, cleanupMethod: String? = nil,
    selectedHook: ((NativeBridge, NativeBridgeTestMessenger, String, Int) throws -> Void)? = nil,
    readyHook: ((NativeBridge, NativeBridgeTestMessenger, String, Int) throws -> Void)? = nil,
    afterHidden: ((NativeBridge, NativeBridgeTestMessenger) throws -> Void)? = nil
  ) throws {
    let admission = IOSRustAdmission(), storageGate = IOSVaultStorageGate()
    var cancelledHidden: [UInt64] = []
    var unifiedCovers = 0
    let fixture = try VaultTests.realUnifiedBridgeFixture(admission: admission, storageGate: storageGate,
      lifecycleEvent: { event, now, facts, ticket in
        let result = vault_lifecycle_event(event, now, facts, ticket)
        if event == VAULT_LIFECYCLE_UNIFIED_CANCELLED_HIDDEN && result.status == 0 {
          cancelledHidden.append(ticket)
        }
        if result.effects & VAULT_LIFECYCLE_EFFECT_UNIFIED_COVER != 0 { unifiedCovers += 1 }
        return result
      })
    let bridge = fixture.bridge, vault = fixture.vault
    let messenger = NativeBridgeTestMessenger()
    let context = cleanupMethod == nil ? nil : try VaultTests().privacyWindow(bridge, messenger)
    defer { onMain { context?.close() } }
    onMain {
      if context == nil {
        messenger.configure(bridge, presenter: nil)
        bridge.didBecomeActive()
      }
      NativeBridgeTestMessenger.resumeReadiness(for: bridge)
      if context != nil { XCTAssertFalse(bridge.requiresPrivacyCover) }
    }
    defer {
      onMain { vault.stop() }
      let cleaned = expectation(description: "native cleanup")
      onMain { vault.cancel { _ in cleaned.fulfill() } }
      wait(for: [cleaned], timeout: 8)
      withExtendedLifetime(bridge) {}
      onMain { try? fixture.store.lockUntilSettled() }
      try? FileManager.default.removeItem(at: fixture.directory)
    }

    let startedResponse = channelCall(messenger, "startUnifiedScan",
      ["version": 2, "id": id, "purpose": "any"])
    let ticket = onMain { bridge.unifiedScans.operation?.ticket }
    defer { endLiveUnifiedTickets(bridge, extra: ticket) }
    let started = try XCTUnwrap(startedResponse as? [String: Any])
    let sourceHandle = try XCTUnwrap(started["handle"] as? String)
    let generation = try XCTUnwrap(started["generation"] as? Int64)

    var lease: IOSRustCameraLease?
    onMain {
      guard let reserved = reserveTestCamera(bridge, viewId: 901, handle: sourceHandle) else {
        XCTFail("reserve source camera"); return
      }
      lease = reserved.lease
      XCTAssertEqual(startTestCamera(bridge, cameraId: reserved.lease.cameraId), 0)
    }
    let camera = try XCTUnwrap(lease)

    var firstResponse: [String: Any] = [:]
    let firstReplied = expectation(description: "first unified frame")
    onMain {
      bridge.submitScanFrame(cameraId: camera.cameraId, consumerEpoch: camera.consumerEpoch, handle: sourceHandle, fragment: IOSQrPayload(bytes: frames[0])) { data, claim in
        bridge.finishScanFrame(cameraId: camera.cameraId, claim: claim, delivered: true)
        firstResponse = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        firstReplied.fulfill()
      }
    }
    wait(for: [firstReplied], timeout: 8)
    XCTAssertEqual(firstResponse["ok"] as? Bool, true, "\(firstResponse)")
    XCTAssertEqual(firstResponse["status"] as? String, "unifiedCandidate", "\(firstResponse)")

    let adopted = try XCTUnwrap(channelCall(messenger, "adoptUnifiedScan",
      ["version": 1, "id": id, "handle": sourceHandle, "generation": generation]) as? [String: Any])
    let session = try XCTUnwrap(adopted["session"] as? [String: Any])
    let selectedHandle = try XCTUnwrap(session["handle"] as? String)
    XCTAssertNotEqual(selectedHandle, sourceHandle)
    let singlePart = frames.count == 1
    XCTAssertEqual(adopted["requestState"] as? String, singlePart ? "scanReady" : "scanning")
    let adoptedProgress = adopted["progress"] as? [String: Any]
    let expectedFragments = (adoptedProgress?["expectedFragments"] as? NSNumber)?.intValue ?? 0

    if acknowledgeSelection {
      let selection = try XCTUnwrap(channelCall(messenger, "acknowledgeUnifiedScanSelection", [
        "version": 1, "id": id, "handle": sourceHandle, "generation": generation,
        "selection": "request", "selectedHandle": selectedHandle,
      ]) as? [String: Any])
      XCTAssertEqual(selection["status"] as? String, "adopted")
      XCTAssertFalse(bridge.unifiedScans.hasOwner)
      if !singlePart {
        onMain { XCTAssertFalse(bridge.idlePreferences.end(owner: "scan:\(id)")) }
      }
    } else {
      XCTAssertTrue(singlePart, "Only a ready request finishes without an acknowledged selection")
      XCTAssertTrue(bridge.unifiedScans.hasOwner)
    }
    try selectedHook?(bridge, messenger, selectedHandle, expectedFragments)

    if !singlePart {
      for index in 1..<frames.count {
        let isLast = index == frames.count - 1
        var response: [String: Any] = [:]
        let replied = expectation(description: "request frame \(index)")
        onMain {
          bridge.submitScanFrame(cameraId: camera.cameraId, consumerEpoch: camera.consumerEpoch, handle: selectedHandle,
            fragment: IOSQrPayload(bytes: frames[index])) { data, claim in
            bridge.finishScanFrame(cameraId: camera.cameraId, claim: claim, delivered: true)
            response = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            replied.fulfill()
          }
        }
        wait(for: [replied], timeout: 8)
        XCTAssertEqual(response["ok"] as? Bool, true, "frame \(index): \(response)")
        XCTAssertEqual(response["status"] as? String,
          isLast ? "sharedSpendAccepted" : "incomplete", "frame \(index): \(response)")
      }
      var stopped = false
      onMain {
        XCTAssertTrue(closeTestTerminalCamera(bridge) { stopped = $0 })
      }
      XCTAssertTrue(stopped)
    }

    try readyHook?(bridge, messenger, selectedHandle, expectedFragments)

    let tag = IOSScanPreviewHost.privacyCoverTag
    let observer = NotificationCenter.default.addObserver(
      forName: NativeBridge.accountDisplayClosed, object: nil, queue: .main
    ) { _ in
      guard let window = context?.window else { return }
      IOSScanPreviewHost.removePrivacyCoverIfSafe(in: window, captureSafe: true,
        cleanupRequiresCover: bridge.requiresPrivacyCover, stillSafe: { !bridge.requiresPrivacyCover })
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    var arguments: [String: Any] = ["version": 1, "id": id]
    if cleanupMethod == "cancelSigningScan" { arguments["handle"] = selectedHandle }
    let method = cleanupMethod == "cancelSigningScanById" ? "cancelSigningScan" : cleanupMethod
    let terminated = channelCall(messenger, method ?? "terminateSigningOperation", arguments)
    XCTAssertNil(terminated as? FlutterError)
    if let window = context?.window {
      // Simulate an installed scene cover while Flutter still owes the hidden frame.
      onMain {
        IOSScanPreviewHost.installPrivacyCover(in: window)
        XCTAssertNotNil(window.viewWithTag(tag))
        XCTAssertEqual(bridge.unifiedScans.hasOwner, !acknowledgeSelection)
        XCTAssertTrue(cancelledHidden.isEmpty, "Cancellation is not a hidden-frame receipt")
        if !acknowledgeSelection { XCTAssertTrue(bridge.unifiedScans.requiresPrivacyCover) }
      }
    }
    let hidden = channelCall(messenger, "acknowledgeScanPresentation", [
      "version": 1, "id": id, "handle": selectedHandle, "selection": "request",
    ])
    XCTAssertEqual((hidden as? [String: Any])?["status"] as? String, "hidden")
    XCTAssertFalse(bridge.cameraAdapter.hasCamera)
    XCTAssertFalse(bridge.unifiedScans.hasOwner)
    if let window = context?.window {
      waitForVaultCondition(timeout: 1) { self.onMain { window.viewWithTag(tag) == nil } }
      onMain {
        XCTAssertEqual(unifiedCovers, 0)
        XCTAssertEqual(cancelledHidden, acknowledgeSelection ? [] : [camera.ownerTicket])
        XCTAssertNil(bridge.unifiedScans.operation)
        XCTAssertFalse(bridge.unifiedScans.requiresPrivacyCover)
        XCTAssertFalse(bridge.requiresPrivacyCover)
        XCTAssertNil(window.viewWithTag(tag))
      }
    }
    try afterHidden?(bridge, messenger)
  }


  private func finishAdapterCamera(
    _ fixture: UnifiedBridgeFixture, _ host: IOSTestRustCameraHost,
    handle: String, generation: Int64
  ) {
    let command = unifiedCommand(id: id, handle: handle, generation: generation)
    onMain {
      host.holdActions = false
      let pending = host.pendingActions
      host.pendingActions.removeAll()
      pending.forEach { $0() }
    }
    if fixture.bridge.unifiedScans.hasOwner {
      _ = channelCall(fixture.messenger, "cancelUnifiedScan", command)
      _ = channelCall(fixture.messenger, "acknowledgeUnifiedScanCancelledHidden", command)
    }
  }

  func testRustCameraAdapterAcksPauseAndResumeOnlyAfterBothActionsComplete() throws {
    let fixture = try makeUnifiedBridgeFixture()
    let opened = try startOpenUnifiedScan(fixture, scanId: id)
    defer {
      finishAdapterCamera(fixture, opened.host, handle: opened.handle,
                           generation: opened.generation)
      tearDownUnifiedBridgeFixture(fixture)
    }
    let bridge = fixture.bridge
    onMain {
      XCTAssertEqual(bridge.cameraAdapter.snapshot(0).actions, 0)
      opened.host.holdActions = true
      _ = bridge.cameraSendEvent(VAULT_LIFECYCLE_INACTIVE, camera: 0)
    }
    onMain {
      let snap = bridge.cameraAdapter.snapshot(0)
      XCTAssertEqual(snap.phase, VAULT_CAMERA_PHASE_PAUSED)
      XCTAssertEqual(snap.actions & (VAULT_CAMERA_ACTION_PAUSE | VAULT_CAMERA_ACTION_TORCH),
                     VAULT_CAMERA_ACTION_PAUSE | VAULT_CAMERA_ACTION_TORCH)
      XCTAssertEqual(Array(opened.host.actions.suffix(2)),
                     [VAULT_CAMERA_ACTION_PAUSE, VAULT_CAMERA_ACTION_TORCH])
      XCTAssertEqual(opened.host.pendingActions.count, 2)
      let pause = opened.host.pendingActions[0], torch = opened.host.pendingActions[1]
      opened.host.pendingActions.removeAll()
      torch()
      XCTAssertNotEqual(bridge.cameraAdapter.snapshot(0).actions, 0,
                        "Torch completion alone cannot acknowledge the revision")
      pause()
      XCTAssertEqual(bridge.cameraAdapter.snapshot(0).actions, 0)
      _ = bridge.cameraSendEvent(VAULT_LIFECYCLE_ACTIVE, camera: 0)
    }
    onMain {
      let snap = bridge.cameraAdapter.snapshot(0)
      XCTAssertEqual(snap.phase, VAULT_CAMERA_PHASE_STREAMING)
      XCTAssertEqual(snap.actions & (VAULT_CAMERA_ACTION_RESUME | VAULT_CAMERA_ACTION_TORCH),
                     VAULT_CAMERA_ACTION_RESUME | VAULT_CAMERA_ACTION_TORCH)
      XCTAssertEqual(Array(opened.host.actions.suffix(2)),
                     [VAULT_CAMERA_ACTION_RESUME, VAULT_CAMERA_ACTION_TORCH])
      XCTAssertEqual(opened.host.pendingActions.count, 2)
      let resume = opened.host.pendingActions[0], torch = opened.host.pendingActions[1]
      opened.host.pendingActions.removeAll()
      torch()
      XCTAssertNotEqual(bridge.cameraAdapter.snapshot(0).actions, 0,
                        "Torch completion alone cannot acknowledge the resume revision")
      resume()
      XCTAssertEqual(bridge.cameraAdapter.snapshot(0).actions, 0)
    }
  }

  func testRustCameraAdapterJoinsConcurrentCloseWaitersAndDisposeDuringClose() throws {
    let fixture = try makeUnifiedBridgeFixture()
    let opened = try startOpenUnifiedScan(fixture, scanId: id)
    defer {
      finishAdapterCamera(fixture, opened.host, handle: opened.handle,
                           generation: opened.generation)
      tearDownUnifiedBridgeFixture(fixture)
    }
    let bridge = fixture.bridge, host = opened.host
    onMain {
      host.holdClose = true
      var first: Bool?, second: Bool?
      bridge.cameraAdapter.closeAfterTerminalFrame { first = $0 }
      bridge.cameraAdapter.closeAfterTerminalFrame { second = $0 }
      XCTAssertEqual(host.closeCount, 1)
      XCTAssertNil(first); XCTAssertNil(second)
      bridge.cameraAdapter.hostDisposed(cameraId: opened.lease.cameraId)
      host.finishHeldClose(true)
      XCTAssertEqual(first, true)
      XCTAssertEqual(second, true)
      XCTAssertEqual(host.closeCount, 1)
      XCTAssertFalse(bridge.cameraAdapter.hasCamera)
    }
  }

  func testRustCameraAdapterRefusesSecondReservationWhileSlotIsHeld() throws {
    let fixture = try makeUnifiedBridgeFixture()
    let opened = try startOpenUnifiedScan(fixture, scanId: id)
    defer {
      finishAdapterCamera(fixture, opened.host, handle: opened.handle,
                           generation: opened.generation)
      tearDownUnifiedBridgeFixture(fixture)
    }
    let bridge = fixture.bridge
    onMain {
      let second = bridge.cameraAdapter.reserve(
        bridge: bridge, viewId: 999, handle: opened.handle,
        preview: IOSQrPreviewView(frame: .zero), messenger: NativeBridgeTestMessenger())
      XCTAssertNil(second)
      XCTAssertEqual(bridge.cameraAdapter.lease?.cameraId, opened.lease.cameraId)
      XCTAssertEqual(opened.host.closeCount, 0)
    }
  }

  func testRustCameraAdapterOpensIngressOnlyAtActiveDuringHandoff() throws {
    let source = try XCTUnwrap(Bundle(for: SharedSpendTests.self).url(
      forResource: "prepared-round-frames", withExtension: "json"))
    let corpus = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: source)) as? [String: Any])
    let frames = try XCTUnwrap((corpus["frames"] as? [String: [[UInt8]]])?["ordinary"])
    XCTAssertGreaterThan(frames.count, 1)
    let fixture = try makeUnifiedBridgeFixture()
    let opened = try startOpenUnifiedScan(fixture, scanId: id)
    defer {
      finishAdapterCamera(fixture, opened.host, handle: opened.handle,
                           generation: opened.generation)
      tearDownUnifiedBridgeFixture(fixture)
    }
    let bridge = fixture.bridge, messenger = fixture.messenger
    var response: [String: Any] = [:]
    let replied = expectation(description: "unified partial request candidate")
    onMain {
      bridge.submitScanFrame(cameraId: opened.lease.cameraId, consumerEpoch: opened.lease.consumerEpoch, handle: opened.handle,
        fragment: IOSQrPayload(bytes: frames[0])) { data, claim in
        bridge.finishScanFrame(cameraId: opened.lease.cameraId, claim: claim, delivered: true)
        response = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        replied.fulfill()
      }
    }
    wait(for: [replied], timeout: 8)
    XCTAssertEqual(response["status"] as? String, "unifiedCandidate", "\(response)")
    let command = unifiedCommand(id: id, handle: opened.handle, generation: opened.generation)
    let adopted = try XCTUnwrap(channelCall(messenger, "adoptUnifiedScan", command) as? [String: Any])
    let session = try XCTUnwrap(adopted["session"] as? [String: Any])
    let selectedHandle = try XCTUnwrap(session["handle"] as? String)
    onMain {
      let snap = bridge.cameraAdapter.snapshot(0)
      XCTAssertEqual(snap.phase, VAULT_CAMERA_PHASE_HANDOFF)
      XCTAssertEqual(snap.actions, 0)
      XCTAssertEqual(opened.host.ingressOpened, 0)
      bridge.cameraAdapter.openIngress(ownerTicket: opened.lease.ownerTicket)
      XCTAssertEqual(opened.host.ingressOpened, 0,
                     "HANDOFF must not open camera ingress before Rust ACTIVE")
    }
    let selected = try XCTUnwrap(channelCall(messenger, "acknowledgeUnifiedScanSelection", [
      "version": 1, "id": id, "handle": opened.handle, "generation": opened.generation,
      "selection": "request", "selectedHandle": selectedHandle,
    ]) as? [String: Any])
    XCTAssertEqual(selected["status"] as? String, "adopted", "\(selected)")
    onMain {
      XCTAssertEqual(bridge.cameraAdapter.snapshot(0).phase, VAULT_CAMERA_PHASE_ACTIVE)
      XCTAssertEqual(opened.host.ingressOpened, 1,
                     "ACTIVE must open camera ingress exactly once")
      bridge.cameraAdapter.openIngress(ownerTicket: opened.lease.ownerTicket)
      XCTAssertEqual(opened.host.ingressOpened, 1)
    }
    let terminated = channelCall(messenger, "terminateSigningOperation", ["version": 1, "id": id])
    XCTAssertNil(terminated as? FlutterError)
    let hidden = channelCall(messenger, "acknowledgeScanPresentation", [
      "version": 1, "id": id, "handle": selectedHandle, "selection": "request",
    ])
    XCTAssertEqual((hidden as? [String: Any])?["status"] as? String, "hidden")
    XCTAssertFalse(bridge.cameraAdapter.hasCamera)
    XCTAssertFalse(bridge.unifiedScans.hasOwner)
    waitForVaultCondition(timeout: 4) {
      self.onMain { !bridge.signingRounds.hasOwner && vault_work_pending() == 0 }
    }
  }

  func testFailedPhysicalCloseRetriesOnceWithActiveSigningScan() throws {
    let admission = IOSRustAdmission(), storageGate = IOSVaultStorageGate()
    var armed = false
    var cameraId: UInt64 = 0
    var downgradedFaults = 0
    var isolatedWorkFaults = 0
    var isolatedSnapshotFaults = 0
    let isolatedSnapshot = IOSSessionSnapshot(read: { flag in
      if armed && flag != 0 { isolatedSnapshotFaults += 1 }
      return vault_session_snapshot(armed ? 0 : flag)
    })
    let fixture = try VaultTests.realUnifiedBridgeFixture(
      admission: admission, storageGate: storageGate,
      sessionSnapshot: isolatedSnapshot,
      lifecycleEvent: { event, now, facts, arg in
        if armed, event == VAULT_LIFECYCLE_CAMERA_WORK_FAILED, arg == cameraId,
           facts & VAULT_FACT_CLEANUP_FAULT != 0 {
          // Keep Rust's ordinary close effect for this isolated case so the
          // process-wide cleanup latch does not poison later test fixtures.
          downgradedFaults += 1
          return vault_lifecycle_event(event, now, facts & ~VAULT_FACT_CLEANUP_FAULT, arg)
        }
        return vault_lifecycle_event(event, now, facts, arg)
      },
      privateWorkFactory: { kind in
        FaultIsolatedRustPrivateWork(kind: kind) { isolatedWorkFaults += 1 }
      })
    let bridge = fixture.bridge, vault = fixture.vault, messenger = NativeBridgeTestMessenger()
    onMain {
      messenger.configure(bridge, presenter: nil)
      bridge.didBecomeActive()
      NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
    defer {
      onMain {
        armed = false
        bridge.cameraAdapter.testMakeHost = nil
      }
      onMain { vault.stop() }
      let cleaned = expectation(description: "native cleanup")
      onMain { vault.cancel { _ in cleaned.fulfill() } }
      _ = XCTWaiter.wait(for: [cleaned], timeout: 4)
      onMain { try? fixture.store.lockUntilSettled() }
      try? FileManager.default.removeItem(at: fixture.directory)
    }
    let scanId = String(repeating: "c", count: 64)
    let started = try XCTUnwrap(channelCall(messenger, "startSigningScan", [
      "version": 1, "id": scanId,
    ]) as? [String: Any])
    let handle = try XCTUnwrap(started["handle"] as? String)
    var lease: IOSRustCameraLease?
    var createdHost: CloseRetryCameraHost?
    onMain {
      let previous = bridge.cameraAdapter.testMakeHost
      bridge.cameraAdapter.testMakeHost = { [weak bridge] lease, use, _ in
        let created = CloseRetryCameraHost(bridge: bridge!, adapter: bridge!.cameraAdapter,
                                           lease: lease, use: use)
        createdHost = created
        return created
      }
      lease = bridge.cameraAdapter.reserve(
        bridge: bridge, viewId: 901, handle: handle,
        preview: IOSQrPreviewView(frame: .zero), messenger: NativeBridgeTestMessenger())
      bridge.cameraAdapter.testMakeHost = previous
      cameraId = lease?.cameraId ?? 0
      XCTAssertEqual(startTestCamera(bridge, cameraId: cameraId), 0)
      XCTAssertTrue(bridge.signingRounds.hasOwner,
                    "the signing scan must be active for the interrupt to report ROUND_END")
    }
    let opened = try XCTUnwrap(lease)
    let host = try XCTUnwrap(createdHost)
    onMain {
      XCTAssertEqual(bridge.cameraAdapter.snapshot(0).phase, VAULT_CAMERA_PHASE_STREAMING)
      armed = true
      host.autoClose = false
      bridge.cameraAdapter.closeWithoutSnapshot()
      XCTAssertEqual(downgradedFaults, 1)
      XCTAssertEqual(host.closeCount, 1,
                     "after a failed close only the scheduled retry may own the next attempt")
    }
    // A lifecycle close effect while the retry is pending starts no attempt.
    onMain { bridge.cameraAdapter.effect(VAULT_LIFECYCLE_EFFECT_CAMERA_CLOSE) }
    onMain { XCTAssertEqual(host.closeCount, 1) }
    // The retry is the single owner and arrives on its scheduled turn.
    let beforeRetry = expectation(description: "no early retry")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [self] in
      onMain {
        XCTAssertEqual(host.closeCount, 1)
        host.autoClose = true
        beforeRetry.fulfill()
      }
    }
    wait(for: [beforeRetry], timeout: 2)
    let retried = expectation(description: "scheduled retry closes")
    let deadline = Date().addingTimeInterval(3)
    func pollRetry() {
      DispatchQueue.main.async {
        if host.closeCount >= 2 && host.closed {
          retried.fulfill()
        } else if Date() >= deadline {
          retried.fulfill()
        } else {
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { pollRetry() }
        }
      }
    }
    pollRetry()
    wait(for: [retried], timeout: 4)
    onMain {
      XCTAssertEqual(host.closeCount, 2, "the failed close retried more than the scheduled attempt")
      XCTAssertTrue(host.closed)
      XCTAssertEqual(bridge.cameraAdapter.testCloseFailureReports, 1)
      XCTAssertTrue(bridge.cameraAdapter.hasCamera)
      // Destroying the view after the receipt still releases the exact lease.
      bridge.cameraAdapter.hostDisposed(cameraId: opened.cameraId)
    }
    let released = expectation(description: "destroy releases the lease")
    let releaseDeadline = Date().addingTimeInterval(2)
    func pollRelease() {
      DispatchQueue.main.async {
        if !bridge.cameraAdapter.hasCamera && bridge.cameraAdapter.snapshot(0).ticket == 0 {
          released.fulfill()
        } else if Date() >= releaseDeadline {
          released.fulfill()
        } else {
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { pollRelease() }
        }
      }
    }
    pollRelease()
    wait(for: [released], timeout: 3)
    onMain {
      XCTAssertFalse(bridge.cameraAdapter.hasCamera, "destroy must still release the replaced/current lease")
      XCTAssertEqual(bridge.cameraAdapter.snapshot(0).ticket, 0)
      XCTAssertGreaterThanOrEqual(host.releaseCount, 1)
      XCTAssertEqual(isolatedWorkFaults, 1,
                     "failed close still reports the work fault to the owner")
      XCTAssertGreaterThanOrEqual(isolatedSnapshotFaults, 1,
                                  "failed close still publishes nativeFault to the session snapshot")
      XCTAssertEqual(vault_work_faults(), 0,
                     "isolated test must not latch the process-wide work fault")
    }
  }

}

private final class FaultIsolatedRustPrivateWork: IOSPrivateWork {
  private let inner: IOSRustPrivateWork
  private let onFault: () -> Void
  private var localFaulted = false
  init(kind: UInt32, onFault: @escaping () -> Void) {
    self.inner = IOSRustPrivateWork(kind: kind)
    self.onFault = onFault
  }
  func begin() -> UInt64? { inner.begin() }
  func phase(_ ticket: UInt64, _ phase: UInt32) -> Bool { inner.phase(ticket, phase) }
  func retirement(_ ticket: UInt64) -> IOSPrivateWorkRetirement { inner.retirement(ticket) }
  func retained(_ ticket: UInt64, facts: UInt32) -> Bool { inner.retained(ticket, facts: facts) }
  func end(_ ticket: UInt64) { inner.end(ticket) }
  func fault() { localFaulted = true; onFault() }
  var faulted: Bool { localFaulted || inner.faulted }
}

private final class CloseRetryCameraHost: IOSRustCameraHost {
  weak var bridge: NativeBridge?
  let adapter: IOSRustCameraAdapter
  let hostCameraId: UInt64
  var use: IOSVaultStorageGate.Use?
  var autoClose = false
  var closed = false
  var closeCount = 0
  var releaseCount = 0

  init(bridge: NativeBridge, adapter: IOSRustCameraAdapter, lease: IOSRustCameraLease,
       use: IOSVaultStorageGate.Use) {
    self.bridge = bridge
    self.adapter = adapter
    self.hostCameraId = lease.cameraId
    self.use = use
  }

  func executeCameraAction(_ action: UInt32, snapshot: VaultCameraSnapshot,
                           selectedHandle: String?, completion: @escaping () -> Void) {
    precondition(Thread.isMainThread)
    switch action {
    case VAULT_CAMERA_ACTION_RUN:
      adapter.hostDidOpen(cameraId: hostCameraId)
      adapter.hostDidStream(cameraId: hostCameraId)
    case VAULT_CAMERA_ACTION_PAUSE, VAULT_CAMERA_ACTION_RESUME,
         VAULT_CAMERA_ACTION_FIRST_FRAME, VAULT_CAMERA_ACTION_TORCH:
      break
    case VAULT_CAMERA_ACTION_FENCE:
      adapter.hostDidFence(cameraId: hostCameraId, true)
    case VAULT_CAMERA_ACTION_REBIND:
      if selectedHandle != nil { adapter.hostDidRebind(cameraId: hostCameraId, true) }
    case VAULT_CAMERA_ACTION_RELEASE_HOST:
      let ok = releaseCameraHost()
      adapter.hostDidRelease(cameraId: hostCameraId, ok: ok)
    default:
      break
    }
    completion()
  }

  func closeCameraPhysically(completion: @escaping (Bool) -> Void) {
    precondition(Thread.isMainThread)
    closeCount += 1
    if closed { completion(true); return }
    closed = autoClose
    completion(autoClose)
  }

  func releaseCameraHost() -> Bool {
    precondition(Thread.isMainThread)
    releaseCount += 1
    use?.close()
    use = nil
    return true
  }

  func cameraIngressOpened() {}
  func cameraRefused(cameraId: UInt64, refusal: UInt32) {}
  func cameraHostDisposed() {}
}

final class ScanPreviewPresentationTests: XCTestCase {
  private let id = String(repeating: "1", count: 64)
  private let handle = String(repeating: "2", count: 64)
  private let selected = String(repeating: "3", count: 64)

  func testPresentationCommandHasExactIdentityAndNoPixelPayload() {
    let valid: [String: Any] = ["version": 1, "id": id, "handle": selected, "selection": "request"]
    XCTAssertNotNil(IOSScanPresentationCommand.parse(valid))
    for invalid in [
      valid.merging(["version": true]) { _, rhs in rhs },
      valid.merging(["version": 1.0]) { _, rhs in rhs },
      valid.merging(["selection": "other"]) { _, rhs in rhs },
      valid.merging(["image": "forbidden"]) { _, rhs in rhs },
      valid.merging(["id": String(repeating: "0", count: 64)]) { _, rhs in rhs },
    ] { XCTAssertNil(IOSScanPresentationCommand.parse(invalid)) }
  }

  func testPrivacyCoverUsesDynamicGroundAndIsImmediatelyOpaque() throws {
    for style in [UIUserInterfaceStyle.light, .dark] {
      let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 812))
      window.overrideUserInterfaceStyle = style
      IOSScanPreviewHost.installPrivacyCover(in: window)
      let cover = try XCTUnwrap(window.viewWithTag(IOSScanPreviewHost.privacyCoverTag))
      XCTAssertEqual(cover.backgroundColor?.resolvedColor(with: UITraitCollection(userInterfaceStyle: style)),
                     IOSRecoveryStyle.ground.resolvedColor(with: UITraitCollection(userInterfaceStyle: style)))
      XCTAssertEqual(cover.alpha, 1); XCTAssertTrue(cover.isOpaque)
      XCTAssertTrue(cover.isUserInteractionEnabled); XCTAssertEqual(cover.frame, window.bounds)
      XCTAssertEqual(cover.autoresizingMask, [.flexibleWidth, .flexibleHeight])
      XCTAssertTrue(window.subviews.last === cover)
    }
  }

  func testPrivacyCoverReinstallRestoresOpacityAndTopmostWithoutAnimation() throws {
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 568))
    IOSScanPreviewHost.installPrivacyCover(in: window)
    let cover = try XCTUnwrap(window.viewWithTag(IOSScanPreviewHost.privacyCoverTag))
    cover.alpha = 0.2; cover.isOpaque = false; cover.backgroundColor = .clear
    window.addSubview(UIView(frame: window.bounds))
    IOSScanPreviewHost.installPrivacyCover(in: window)
    XCTAssertTrue(window.viewWithTag(IOSScanPreviewHost.privacyCoverTag) === cover)
    XCTAssertEqual(window.subviews.filter { $0.tag == IOSScanPreviewHost.privacyCoverTag }.count, 1)
    XCTAssertEqual(cover.alpha, 1); XCTAssertTrue(cover.isOpaque)
    XCTAssertEqual(cover.backgroundColor, IOSRecoveryStyle.ground)
    XCTAssertTrue(window.subviews.last === cover)
    XCTAssertTrue(cover.layer.animationKeys()?.isEmpty ?? true)
  }

  private final class RenderingPreviewLayer: AVCaptureVideoPreviewLayer {
    private var rendering = false
    override var isPreviewing: Bool { rendering }
    // AVFoundation's KVC backing getter does not use the Swift readonly override.
    // Keep the synthetic KVO new-value packet consistent with the public test flag.
    override func value(forKey key: String) -> Any? {
      if key == #keyPath(AVCaptureVideoPreviewLayer.isPreviewing) { return NSNumber(value: rendering) }
      return super.value(forKey: key)
    }
    func setRendering(_ value: Bool) {
      willChangeValue(forKey: #keyPath(AVCaptureVideoPreviewLayer.isPreviewing))
      rendering = value
      didChangeValue(forKey: #keyPath(AVCaptureVideoPreviewLayer.isPreviewing))
    }
  }

  func testCaptureCloseRepinsFractionalPreviewBeforeNextLayout() {
    let layer = RenderingPreviewLayer()
    let preview = IOSQrPreviewView(testPreviewLayer: layer)
    preview.contentScaleFactor = 3
    preview.bounds = CGRect(x: 0, y: 0, width: 375, height: 812)
    let session = AVCaptureSession()
    XCTAssertTrue(preview.attach(session))
    layer.frame = preview.bounds.insetBy(dx: -1.0 / 3, dy: -1.0 / 3)
    XCTAssertFalse(preview.concealForCaptureClose(AVCaptureSession()))
    XCTAssertTrue(preview.concealForCaptureClose(session))
    XCTAssertTrue(layer.isHidden)
    XCTAssertEqual(layer.frame, preview.bounds)
    XCTAssertTrue(preview.reveal(session: session))
    preview.bounds.size.width = 320
    XCTAssertTrue(preview.concealForCaptureClose(session))
    XCTAssertTrue(layer.isHidden)
    XCTAssertEqual(layer.frame, preview.bounds)
  }

  func testFirstVideoFrameObservesRealLayerPropertyAndConcealRetiresObservation() {
    let layer = RenderingPreviewLayer()
    let preview = IOSQrPreviewView(testPreviewLayer: layer)
    let session = AVCaptureSession()
    XCTAssertTrue(preview.attach(session))
    var publications = 0
    preview.observeFirstVideoFrame(session: session) {
      XCTAssertTrue(Thread.isMainThread)
      publications += 1
    }
    XCTAssertEqual(publications, 0, "Attaching a view/session is not rendering evidence")
    XCTAssertFalse(preview.isRendering(session: session))
    layer.setRendering(true)
    XCTAssertEqual(publications, 1)
    XCTAssertTrue(preview.isRendering(session: session))
    XCTAssertFalse(preview.isRendering(session: AVCaptureSession()))
    preview.conceal()
    layer.setRendering(false); layer.setRendering(true)
    XCTAssertEqual(publications, 1, "A concealed preview cannot notify late frames")
    XCTAssertFalse(preview.isRendering(session: session))
    XCTAssertEqual(preview.alpha, 1)
    XCTAssertTrue(preview.isOpaque)
    XCTAssertTrue(preview.detach(session))
  }

  func testFirstVideoFrameDropsQueuedOffMainObservationAfterConceal() {
    let layer = RenderingPreviewLayer()
    let preview = IOSQrPreviewView(testPreviewLayer: layer)
    let session = AVCaptureSession()
    XCTAssertTrue(preview.attach(session))
    var publications = 0
    preview.observeFirstVideoFrame(session: session) { publications += 1 }
    let observedOffMain = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      XCTAssertFalse(Thread.isMainThread)
      layer.setRendering(true)
      observedOffMain.signal()
    }
    XCTAssertEqual(observedOffMain.wait(timeout: .now() + 2), .success)
    preview.conceal()
    let drained = expectation(description: "queued rendering callback drained")
    DispatchQueue.main.async { drained.fulfill() }
    wait(for: [drained], timeout: 2)
    XCTAssertEqual(publications, 0)
    XCTAssertTrue(preview.detach(session))
  }

  func testPreviewUsesOneSessionAndConcealsBeforeDetach() {
    let preview = IOSQrPreviewView(frame: CGRect(x: 0, y: 0, width: 32, height: 32))
    let session = AVCaptureSession()
    XCTAssertTrue(preview.attach(session))
    XCTAssertTrue(preview.testSession === session)
    XCTAssertFalse(preview.testPreviewHidden)
    XCTAssertFalse(preview.layer === preview.testPreviewLayer)
    XCTAssertTrue(preview.testPreviewLayer.superlayer === preview.layer)
    XCTAssertTrue(preview.isOpaque)
    XCTAssertEqual(preview.backgroundColor?.resolvedColor(with: .init(userInterfaceStyle: .dark)),
      UIColor(red: 35/255, green: 40/255, blue: 40/255, alpha: 1))
    XCTAssertFalse(preview.isHidden)
    XCTAssertFalse(preview.layer.isHidden)
    XCTAssertFalse(preview.attach(AVCaptureSession()))
    preview.conceal()
    XCTAssertTrue(preview.testPreviewHidden)
    XCTAssertFalse(preview.isHidden)
    XCTAssertFalse(preview.layer.isHidden)
    XCTAssertTrue(preview.detach(session))
    XCTAssertNil(preview.testSession)
    XCTAssertTrue(preview.testPreviewHidden)
    XCTAssertNil(preview.testPreviewLayer.superlayer)
    XCTAssertFalse(preview.isHidden)
    XCTAssertFalse(preview.layer.isHidden)
    XCTAssertTrue(preview.detach(session))
  }

}

// MARK: - Production IOSQrCameraHost device cases

private func cameraOnMain<T>(_ body: () throws -> T) rethrows -> T {
  if Thread.isMainThread { return try body() }
  return try DispatchQueue.main.sync(execute: body)
}

private final class CameraHostPreviewLayer: AVCaptureVideoPreviewLayer {
  private var rendering = false
  override var isPreviewing: Bool { rendering }
  override func value(forKey key: String) -> Any? {
    if key == #keyPath(AVCaptureVideoPreviewLayer.isPreviewing) { return NSNumber(value: rendering) }
    return super.value(forKey: key)
  }
  func setRendering(_ value: Bool) {
    willChangeValue(forKey: #keyPath(AVCaptureVideoPreviewLayer.isPreviewing))
    rendering = value
    didChangeValue(forKey: #keyPath(AVCaptureVideoPreviewLayer.isPreviewing))
  }
}

private final class CameraHostMessenger: NSObject, FlutterBinaryMessenger {
  private let lock = NSLock()
  private var handlers: [String: FlutterBinaryMessageHandler] = [:]
  private var connections: [Int64: String] = [:]
  private var nextConnection: Int64 = 1
  private var recorded: [FlutterMethodCall] = []

  func send(onChannel channel: String, message: Data?) {
    send(onChannel: channel, message: message, binaryReply: nil)
  }

  func send(onChannel channel: String, message: Data?, binaryReply callback: FlutterBinaryReply?) {
    let codec = FlutterStandardMethodCodec.sharedInstance()
    guard let message else {
      callback?(codec.encodeSuccessEnvelope(nil)); return
    }
    let call = codec.decodeMethodCall(message)
    lock.lock(); recorded.append(call); lock.unlock()
    callback?(codec.encodeSuccessEnvelope(nil))
  }

  func setMessageHandlerOnChannel(_ channel: String,
                                  binaryMessageHandler handler: FlutterBinaryMessageHandler?) -> Int64 {
    lock.lock(); defer { lock.unlock() }
    handlers[channel] = handler
    let connection = nextConnection; nextConnection += 1
    connections[connection] = channel
    return connection
  }

  func cleanUpConnection(_ connection: Int64) {
    lock.lock(); defer { lock.unlock() }
    if let channel = connections.removeValue(forKey: connection) { handlers[channel] = nil }
  }

  func invoke(_ channel: String, _ method: String, _ arguments: Any?, completion: @escaping (Any?) -> Void) {
    let codec = FlutterStandardMethodCodec.sharedInstance()
    lock.lock(); let handler = handlers[channel]; lock.unlock()
    guard let handler else {
      completion(FlutterError(code: "missing_handler", message: channel, details: nil)); return
    }
    handler(codec.encode(FlutterMethodCall(methodName: method, arguments: arguments))) { reply in
      completion(reply.flatMap { codec.decodeEnvelope($0) })
    }
  }

  func snapshotCalls() -> [FlutterMethodCall] {
    lock.lock(); defer { lock.unlock() }
    return recorded
  }
}

private final class CameraHostFixture {
  let admission: IOSRustAdmission
  let storageGate: IOSVaultStorageGate
  let bridge: NativeBridge
  let vault: IOSVaultCoordinator
  let store: IOSMultiWalletStore
  let directory: URL
  let messenger: NativeBridgeTestMessenger
  private let outboundLock = NSLock()
  private var outboundCalls: [FlutterMethodCall] = []
  private var nextViewId: Int64 = 940

  init(lifecycleEvent: IOSLifecycleDriver.Report? = nil) throws {
    admission = IOSRustAdmission()
    storageGate = IOSVaultStorageGate()
    let fixture = try VaultTests.realUnifiedBridgeFixture(
      admission: admission, storageGate: storageGate, lifecycleEvent: lifecycleEvent)
    bridge = fixture.bridge
    vault = fixture.vault
    store = fixture.store
    directory = fixture.directory
    messenger = NativeBridgeTestMessenger()
    IOSQrCameraHost.testSimulateHardware = true
    cameraOnMain {
      messenger.configure(bridge, presenter: nil)
      messenger.outbound = { [weak self] call in self?.record(call) }
      bridge.didBecomeActive()
      NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    }
  }

  private func record(_ call: FlutterMethodCall) {
    outboundLock.lock(); outboundCalls.append(call); outboundLock.unlock()
  }

  func outbound() -> [FlutterMethodCall] {
    outboundLock.lock(); defer { outboundLock.unlock() }
    return outboundCalls
  }

  func allocateViewId() -> Int64 {
    let value = nextViewId; nextViewId += 1; return value
  }

  func cleanup(assertSuccess: Bool = true, file: StaticString = #filePath, line: UInt = #line) {
    cameraOnMain {
      bridge.cameraAdapter.testMakeHost = nil
      messenger.outbound = nil
    }
    cameraOnMain { vault.stop() }
    let cleaned = XCTestExpectation(description: "native camera cleanup")
    cameraOnMain { vault.cancel { _ in cleaned.fulfill() } }
    let result = XCTWaiter.wait(for: [cleaned], timeout: 8)
    if assertSuccess { XCTAssertEqual(result, .completed, "cleanup timed out", file: file, line: line) }
    withExtendedLifetime(bridge) {}
    cameraOnMain { try? store.lockUntilSettled() }
    try? FileManager.default.removeItem(at: directory)
    IOSQrCameraHost.testSimulateHardware = false
  }
}

private final class CameraHostHandle {
  let lease: IOSRustCameraLease
  let host: IOSQrCameraHost
  let preview: IOSQrPreviewView
  let layer: CameraHostPreviewLayer
  let messenger: CameraHostMessenger
  let viewId: Int64
  var channel: String { "com.keplr.vizor.vault/qr-camera/\(viewId)" }

  init(lease: IOSRustCameraLease, host: IOSQrCameraHost, preview: IOSQrPreviewView,
       layer: CameraHostPreviewLayer, messenger: CameraHostMessenger, viewId: Int64) {
    self.lease = lease; self.host = host; self.preview = preview; self.layer = layer
    self.messenger = messenger; self.viewId = viewId
  }
}

final class CameraHostDeviceTests: XCTestCase {
  private func onMain<T>(_ body: () throws -> T) rethrows -> T { try cameraOnMain(body) }

  private func randomId() -> String {
    var bytes = [UInt8](repeating: 0, count: 32)
    for index in bytes.indices { bytes[index] = UInt8.random(in: 0...255) }
    return bytes.map { String(format: "%02x", $0) }.joined()
  }

  private func scanFlow() throws -> [String: Any] {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("../../../fixtures/app/scan_flow_v1.json")
    return try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
  }

  private func singlePartRequest() throws -> [UInt8] {
    try XCTUnwrap(try scanFlow()["singlePartRequest"] as? [UInt8])
  }

  private func ordinaryFrames() throws -> [[UInt8]] {
    let source = try XCTUnwrap(Bundle(for: SharedSpendTests.self).url(
      forResource: "prepared-round-frames", withExtension: "json"))
    let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: source)) as? [String: Any])
    let frames = try XCTUnwrap((root["frames"] as? [String: [[UInt8]]])?["ordinary"])
    XCTAssertEqual(frames.count, 8)
    return frames
  }

  private func addressFixture() throws -> String {
    let name = IOSVaultNetwork.selected == .mainnet
      ? "mainnet-receive-addresses" : "receive-addresses"
    let source = try XCTUnwrap(Bundle(for: SharedSpendTests.self).url(
      forResource: name, withExtension: "json"))
    let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: source)) as? [String: Any])
    let cases = try XCTUnwrap(root["cases"] as? [[String: Any]])
    return try XCTUnwrap(cases[1]["address"] as? String)
  }

  private func waitFor(_ description: String, timeout: TimeInterval = 12,
                       file: StaticString = #filePath, line: UInt = #line,
                       _ condition: @escaping () -> Bool) {
    let exp = expectation(description: description)
    let deadline = Date().addingTimeInterval(timeout)
    func poll() {
      cameraOnMain {
        if condition() { exp.fulfill() }
        else if Date() >= deadline { exp.fulfill() }
        else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { poll() } }
      }
    }
    poll()
    wait(for: [exp], timeout: timeout + 2)
    XCTAssertTrue(cameraOnMain(condition), "Timed out waiting for \(description)", file: file, line: line)
  }

  private func accountCall(_ f: CameraHostFixture, _ method: String, _ arguments: Any?,
                           file: StaticString = #filePath, line: UInt = #line) -> Any? {
    let done = expectation(description: "native reply \(method)")
    var value: Any?
    cameraOnMain {
      f.messenger.call(method, arguments: arguments) { reply in
        value = reply; done.fulfill()
      }
    }
    wait(for: [done], timeout: 15)
    if let error = value as? FlutterError {
      XCTFail("\(method) failed: \(error.code) \(error.message ?? "")", file: file, line: line)
    }
    return value
  }

  private func accountMap(_ f: CameraHostFixture, _ method: String, _ arguments: Any?,
                          file: StaticString = #filePath, line: UInt = #line) -> [String: Any] {
    let value = accountCall(f, method, arguments, file: file, line: line)
    return value as? [String: Any] ?? {
      XCTFail("\(method) returned non-map \(String(describing: value))", file: file, line: line)
      return [:]
    }()
  }

  private func reserveHost(_ f: CameraHostFixture, handle: String) throws -> CameraHostHandle {
    let viewId = f.allocateViewId()
    let layer = CameraHostPreviewLayer()
    let preview = IOSQrPreviewView(testPreviewLayer: layer)
    let messenger = CameraHostMessenger()
    var lease: IOSRustCameraLease?
    var host: IOSQrCameraHost?
    cameraOnMain {
      lease = f.bridge.cameraAdapter.reserve(
        bridge: f.bridge, viewId: viewId, handle: handle, preview: preview, messenger: messenger)
      host = f.bridge.cameraAdapter.testHost as? IOSQrCameraHost
    }
    let resolvedLease = try XCTUnwrap(lease, "production camera reserve for \(handle)")
    let resolvedHost = try XCTUnwrap(host as? IOSQrCameraHost, "production IOSQrCameraHost")
    return CameraHostHandle(lease: resolvedLease, host: resolvedHost, preview: preview,
                            layer: layer, messenger: messenger, viewId: viewId)
  }

  private func viewCall(_ h: CameraHostHandle, _ method: String, _ arguments: Any? = nil,
                        file: StaticString = #filePath, line: UInt = #line) -> Any? {
    var value: Any?
    var replied = false
    cameraOnMain {
      h.messenger.invoke(h.channel, method, arguments) { reply in
        value = reply; replied = true
      }
    }
    XCTAssertTrue(replied, "camera view channel did not reply to \(method)", file: file, line: line)
    if let error = value as? FlutterError {
      XCTFail("camera view \(method) failed: \(error.code) \(error.message ?? "")", file: file, line: line)
    }
    return value
  }

  private func startHost(_ f: CameraHostFixture, _ h: CameraHostHandle,
                         file: StaticString = #filePath, line: UInt = #line) {
    _ = viewCall(h, "start", nil, file: file, line: line)
    cameraOnMain { h.layer.setRendering(true) }
    waitFor("first video frame", file: file, line: line) { [self] in
      cameraCalls(f, h).contains { $0.method == "firstVideoFrame" }
    }
  }

  private func cameraCalls(_ f: CameraHostFixture, _ h: CameraHostHandle) -> [FlutterMethodCall] {
    h.messenger.snapshotCalls()
  }

  private func cameraResult(_ call: FlutterMethodCall) -> [String: Any]? {
    let data: Data
    if let typed = call.arguments as? FlutterStandardTypedData { data = typed.data }
    else if let bytes = call.arguments as? Data { data = bytes }
    else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
  }

  private func waitForCameraResult(_ f: CameraHostFixture, _ h: CameraHostHandle,
                                   index: Int = 0, timeout: TimeInterval = 15,
                                   file: StaticString = #filePath, line: UInt = #line) -> [String: Any] {
    waitFor("camera result \(index + 1)", timeout: timeout, file: file, line: line) { [self] in
      cameraCalls(f, h).filter { $0.method == "result" }.count > index
    }
    let calls = cameraCalls(f, h).filter { $0.method == "result" }
    guard calls.count > index else {
      XCTFail("Missing camera result \(index + 1)", file: file, line: line)
      return [:]
    }
    return cameraResult(calls[index]) ?? [:]
  }

  private func waitForOutbound(_ f: CameraHostFixture, _ description: String, timeout: TimeInterval = 15,
                               file: StaticString = #filePath, line: UInt = #line,
                               _ predicate: @escaping (FlutterMethodCall) -> Bool) {
    waitFor(description, timeout: timeout, file: file, line: line) {
      f.outbound().contains { predicate($0) }
    }
  }

  private func inject(_ h: CameraHostHandle, _ fragment: [UInt8]) {
    cameraOnMain { h.host.testInjectMetadataFragment(fragment) }
  }

  private func assertClean(_ f: CameraHostFixture, file: StaticString = #filePath, line: UInt = #line) {
    cameraOnMain {
      XCTAssertFalse(f.bridge.cameraAdapter.hasCamera, "camera lease remains", file: file, line: line)
      XCTAssertFalse(f.bridge.cameraAdapter.hasCleanupFault(), "camera cleanup fault", file: file, line: line)
      XCTAssertFalse(f.storageGate.hasCleanupFault, "storage cleanup fault", file: file, line: line)
      XCTAssertFalse(f.bridge.unifiedScans.hasOwner, "unified owner remains", file: file, line: line)
      XCTAssertFalse(f.bridge.addressScans.hasOwner, "address owner remains", file: file, line: line)
      XCTAssertFalse(f.bridge.signingRounds.hasOwner, "signing owner remains", file: file, line: line)
    }
  }

  private func waitCameraReleased(_ f: CameraHostFixture, timeout: TimeInterval = 15,
                                  file: StaticString = #filePath, line: UInt = #line) {
    waitFor("camera release", timeout: timeout, file: file, line: line) {
      !f.bridge.cameraAdapter.hasCamera && f.bridge.cameraAdapter.snapshot(0).ticket == 0
    }
  }

  private func finishUnifiedAddress(_ f: CameraHostFixture, id: String, sourceHandle: String,
                                    generation: Int64, selectedHandle: String, address: String,
                                    file: StaticString = #filePath, line: UInt = #line) {
    let selected = accountMap(f, "acknowledgeUnifiedScanSelection", [
      "version": 1, "id": id, "handle": sourceHandle, "generation": generation,
      "selection": "address", "selectedHandle": selectedHandle,
    ], file: file, line: line)
    XCTAssertEqual(selected["status"] as? String, "adopted", file: file, line: line)
    let verified = accountMap(f, "verifyVaultAddress", ["version": 1, "id": id],
                              file: file, line: line)
    let verification = verified["verification"] as? [String: Any]
    XCTAssertEqual(verification?["address"] as? String, address, file: file, line: line)
    let hidden = accountMap(f, "acknowledgeScanPresentation", [
      "version": 1, "id": id, "handle": selectedHandle, "selection": "address",
    ], file: file, line: line)
    XCTAssertEqual(hidden["status"] as? String, "hidden", file: file, line: line)
    let cancelled = accountMap(f, "cancelVaultAddressScan", ["version": 1, "id": id],
                               file: file, line: line)
    XCTAssertTrue(["revoked", "absent"].contains(cancelled["status"] as? String ?? ""),
                  "\(cancelled)", file: file, line: line)
    let addressHidden = accountMap(f, "acknowledgeVaultAddressScanHidden", ["version": 1, "id": id],
                                   file: file, line: line)
    XCTAssertTrue(["closed", "absent"].contains(addressHidden["status"] as? String ?? ""),
                  "\(addressHidden)", file: file, line: line)
    waitCameraReleased(f, file: file, line: line)
  }

  private func unifiedAddressFlow(_ f: CameraHostFixture, id: String) throws {
    let started = accountMap(f, "startUnifiedScan", ["version": 2, "id": id, "purpose": "any"])
    let sourceHandle = try XCTUnwrap(started["handle"] as? String)
    let generation = try XCTUnwrap(started["generation"] as? Int64)
    let h = try reserveHost(f, handle: sourceHandle)
    startHost(f, h)
    let address = try addressFixture()
    inject(h, Array(address.utf8))
    waitForOutbound(f, "unified address candidate") { call in
      call.method == "unifiedScanEvent" &&
        (call.arguments as? [String: Any])?["id"] as? String == id &&
        (call.arguments as? [String: Any])?["phase"] as? String == "candidate"
    }
    let adopted = accountMap(f, "adoptUnifiedScan", [
      "version": 1, "id": id, "handle": sourceHandle, "generation": generation,
    ])
    XCTAssertEqual(adopted["selection"] as? String, "address", "\(adopted)")
    let session = try XCTUnwrap(adopted["session"] as? [String: Any])
    let selectedHandle = try XCTUnwrap(session["handle"] as? String)
    XCTAssertNotEqual(selectedHandle, sourceHandle)
    finishUnifiedAddress(f, id: id, sourceHandle: sourceHandle, generation: generation,
                         selectedHandle: selectedHandle, address: address)
  }

  @discardableResult
  private func directAddressFlow(_ f: CameraHostFixture, id: String,
                                 candidate: String? = nil) throws -> [String: Any] {
    let started = accountMap(f, "startVaultAddressScan", ["version": 1, "id": id])
    let handle = try XCTUnwrap(started["handle"] as? String)
    let h = try reserveHost(f, handle: handle)
    startHost(f, h)
    let address = try candidate ?? addressFixture()
    inject(h, Array(address.utf8))
    let accepted = waitForCameraResult(f, h)
    XCTAssertEqual(accepted["ok"] as? Bool, true, "\(accepted)")
    XCTAssertEqual(accepted["status"] as? String, "addressAccepted", "\(accepted)")
    let verified = accountMap(f, "verifyVaultAddress", ["version": 1, "id": id])
    XCTAssertEqual(verified["version"] as? Int, 3)
    XCTAssertEqual(verified["id"] as? String, id)
    let verification = try XCTUnwrap(verified["verification"] as? [String: Any])
    XCTAssertEqual(verification.count, 14)
    XCTAssertEqual(verification["address"] as? String, address)
    let cancelled = accountMap(f, "cancelVaultAddressScan", ["version": 1, "id": id])
    XCTAssertTrue(["revoked", "absent"].contains(cancelled["status"] as? String ?? ""), "\(cancelled)")
    let hidden = accountMap(f, "acknowledgeVaultAddressScanHidden", ["version": 1, "id": id])
    XCTAssertTrue(["closed", "absent"].contains(hidden["status"] as? String ?? ""), "\(hidden)")
    waitCameraReleased(f)
    return verification
  }

  private func directSigningFlow(_ f: CameraHostFixture, id: String) throws {
    let started = accountMap(f, "startSigningScan", ["version": 1, "id": id])
    let handle = try XCTUnwrap(started["handle"] as? String)
    let h = try reserveHost(f, handle: handle)
    startHost(f, h)
    let frames = try ordinaryFrames()
    for (index, frame) in frames.enumerated() {
      inject(h, frame)
      let reply = waitForCameraResult(f, h, index: index)
      XCTAssertEqual(reply["ok"] as? Bool, true, "\(reply)")
      XCTAssertEqual(reply["status"] as? String,
                     index == frames.count - 1 ? "sharedSpendAccepted" : "incomplete",
                     "frame \(index + 1): \(reply)")
    }
    waitForOutbound(f, "direct signing scanReady") { call in
      call.method == "sharedSpendEvent" &&
        (call.arguments as? [String: Any])?["id"] as? String == id &&
        (call.arguments as? [String: Any])?["phase"] as? String == "scanReady"
    }
    let acknowledged = accountMap(f, "acknowledgeSigningScanHidden", [
      "version": 1, "id": id, "handle": handle,
    ])
    XCTAssertEqual(acknowledged["outcome"] as? String, "reviewed", "\(acknowledged)")
    let ownerId = try XCTUnwrap(acknowledged["ownerId"] as? String)
    let terminated = accountMap(f, "terminateSigningOperation", ["version": 1, "id": ownerId])
    XCTAssertTrue(["closed", "absent"].contains(terminated["status"] as? String ?? ""), "\(terminated)")
    waitCameraReleased(f)
  }

  func testCameraUnifiedAddressStartToResult() throws {
    let f = try CameraHostFixture()
    defer { f.cleanup() }
    try unifiedAddressFlow(f, id: randomId())
    assertClean(f)
  }

  func testCameraDirectAddressCheck() throws {
    let f = try CameraHostFixture()
    defer { f.cleanup() }
    try directAddressFlow(f, id: randomId())
    assertClean(f)
  }

  private func hybridFixture(_ path: String) throws -> [String: Any] {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("../../../fixtures/\(path)")
    return try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
  }

  func testHybridAddressResultPreservesFullTestnetAddressAndKeyEvidence() throws {
    XCTAssertEqual(MemoryLayout<VaultAddressVerificationResult>.size, 2680)
    let owned = try XCTUnwrap(hybridFixture("native-vault/hybrid-receive-addresses.json")["testnet"] as? String)
    let content = try XCTUnwrap(hybridFixture("app/nu9/hybrid_payment.json")["content"] as? [String: Any])
    let payment = try XCTUnwrap(content["payment"] as? [String: Any])
    let foreign = try XCTUnwrap(payment["address"] as? String)

    func check(_ address: String, verdict: UInt32, state: UInt32, keys: UInt32,
               expectedVerdict: String, expectedKeys: String) throws {
      XCTAssertEqual(address.utf8.count, 2625)
      var result = VaultAddressVerificationResult()
      result.verdict = verdict
      result.address_kind = 1
      result.active_network = 2
      result.detected_network = 2
      result.receiver_mask = 0x40
      result.orchard_state = state
      result.orchard_keys = keys
      result.address_len = UInt32(address.utf8.count)
      withUnsafeMutableBytes(of: &result.original_address) { $0.copyBytes(from: address.utf8) }
      let accepted = try IOSAddressVerificationResult.accept(&result).get()
      defer { accepted.close() }
      result = VaultAddressVerificationResult()
      let fields = try XCTUnwrap(accepted.presentation(handle: randomId()))
      XCTAssertEqual(fields["address"] as? String, address)
      XCTAssertEqual(fields["receiverMask"] as? Int, 0x40)
      XCTAssertEqual(fields["verdict"] as? String, expectedVerdict)
      XCTAssertEqual(fields["orchardState"] as? String, expectedVerdict)
      XCTAssertEqual(fields["orchardKeys"] as? String, expectedKeys)
    }
    try check(owned, verdict: 1, state: 1, keys: 2, expectedVerdict: "ownedReceive", expectedKeys: "switched")
    try check(foreign, verdict: 4, state: 3, keys: 0, expectedVerdict: "foreign", expectedKeys: "absent")
  }

  func testCameraDirectHybridAddressCheck() throws {
    let f = try CameraHostFixture()
    defer { f.cleanup() }
    let network = IOSVaultNetwork.selected == .mainnet ? "mainnet" : "testnet"
    let address = try XCTUnwrap(hybridFixture("native-vault/hybrid-receive-addresses.json")[network] as? String)
    let fields = try directAddressFlow(f, id: randomId(), candidate: address)
    XCTAssertEqual(fields["verdict"] as? String, "ownedReceive")
    XCTAssertEqual(fields["receiverMask"] as? Int, 0x40)
    XCTAssertEqual(fields["orchardState"] as? String, "ownedReceive")
    XCTAssertEqual(fields["orchardKeys"] as? String, "switched")
    assertClean(f)
  }

  func testCameraDirectSigningScanHiddenAck() throws {
    let f = try CameraHostFixture()
    defer { f.cleanup() }
    try directSigningFlow(f, id: randomId())
    assertClean(f)
  }

  func testSigningRoundDelayedCloseNotifiesOnceWithoutCompletingBeforeDrain() throws {
    let drain = DispatchSemaphore(value: 0)
    let waiting = expectation(description: "native drain queued")
    var closeTicket: UInt64 = 0
    var startedAt: UInt64 = 0
    let f = try CameraHostFixture { event, now, facts, arg in
      if event == VAULT_LIFECYCLE_DRAIN {
        waiting.fulfill()
        _ = drain.wait(timeout: .now() + 10)
      }
      let result = vault_lifecycle_event(event, now, facts, arg)
      if event == VAULT_LIFECYCLE_ROUND_END {
        closeTicket = result.ticket
        startedAt = now
      }
      return result
    }
    defer { drain.signal(); f.cleanup() }
    let id = randomId()
    let started = accountMap(f, "startSigningScan", ["version": 1, "id": id])
    XCTAssertNotNil(started["handle"])
    XCTAssertEqual(vault_round_phase(), VAULT_ROUND_PHASE_SCANNING)
    let closed = expectation(description: "one terminal close after cleanup")
    closed.assertForOverFulfill = true
    var replies = 0
    cameraOnMain {
      f.messenger.call("terminateSigningOperation", arguments: ["version": 1, "id": id]) { response in
        replies += 1
        XCTAssertEqual((response as? [String: Any])?["status"] as? String, "closed")
        closed.fulfill()
      }
    }
    wait(for: [waiting], timeout: 4)
    cameraOnMain {
      XCTAssertNotEqual(closeTicket, 0)
      let deadline = startedAt + 120_000
      for now in [deadline - 1, deadline, deadline + 1] {
        let wake = vault_lifecycle_event(VAULT_LIFECYCLE_WAKE, now,
          VAULT_FACT_FOREGROUND | VAULT_FACT_DEVICE_SAFE, closeTicket)
        XCTAssertEqual(wake.reply, 0)
        XCTAssertEqual(wake.effects & VAULT_LIFECYCLE_EFFECT_CLEANUP_DELAYED != 0, now == deadline)
        f.vault.lifecycleDriver.apply(wake, closeTicket)
        XCTAssertEqual(replies, 0)
        XCTAssertTrue(f.bridge.signingRounds.hasOwner)
      }
    }
    let notices = f.outbound().filter {
      $0.method == "sharedSpendEvent" && ($0.arguments as? [String: Any])?["phase"] as? String == "cleanupDelayed"
    }
    XCTAssertEqual(notices.count, 1)
    let notice = notices.first?.arguments as? [String: Any]
    XCTAssertEqual(notice?["id"] as? String, id)
    XCTAssertEqual((notice?["result"] as? [String: Any])?.count, 0)
    drain.signal()
    cameraOnMain { _ = f.vault.lifecycleDriver.send(VAULT_LIFECYCLE_WAKE, closeTicket) }
    wait(for: [closed], timeout: 5)
    XCTAssertEqual(vault_round_phase(), VAULT_ROUND_PHASE_NONE)
    assertClean(f)
  }

  func testCameraFirstFrameDuringPausePublishedAfterResume() throws {
    let f = try CameraHostFixture()
    defer { f.cleanup() }
    let id = randomId()
    let started = accountMap(f, "startUnifiedScan", ["version": 2, "id": id, "purpose": "any"])
    let handle = try XCTUnwrap(started["handle"] as? String)
    let generation = try XCTUnwrap(started["generation"] as? Int64)
    let h = try reserveHost(f, handle: handle)
    _ = viewCall(h, "start", nil)
    waitFor("camera opened") {
      let snap = f.bridge.cameraAdapter.snapshot(0)
      return snap.phase == VAULT_CAMERA_PHASE_OPENED || snap.phase == VAULT_CAMERA_PHASE_STARTING
    }
    cameraOnMain { f.bridge.willResignActive() }
    waitFor("camera paused") {
      let snap = f.bridge.cameraAdapter.snapshot(0)
      return snap.phase == VAULT_CAMERA_PHASE_PAUSED && snap.actions == 0
    }
    waitFor("paused session stopped") { !h.host.testSessionRunning }
    let paused = vault_camera_snapshot(h.lease.cameraId)
    XCTAssertEqual(paused.ticket, h.lease.cameraId)
    XCTAssertEqual(paused.phase, VAULT_CAMERA_PHASE_PAUSED)
    // Render during the pause, then stop rendering before the resume turn so
    // neither the RESUME action nor Rust's FIRST_FRAME action can publish.
    cameraOnMain { h.layer.setRendering(true) }
    Thread.sleep(forTimeInterval: 0.25)
    XCTAssertFalse(cameraCalls(f, h).contains { $0.method == "firstVideoFrame" },
                   "first frame published during pause")
    cameraOnMain { h.layer.setRendering(false) }
    cameraOnMain {
      f.bridge.didBecomeActive()
      NativeBridgeTestMessenger.resumeReadiness(for: f.bridge)
    }
    waitFor("camera resume actions settled") {
      let snap = f.bridge.cameraAdapter.snapshot(0)
      return snap.phase == VAULT_CAMERA_PHASE_STREAMING && snap.actions == 0 &&
        h.host.testSessionRunning
    }
    XCTAssertFalse(cameraCalls(f, h).contains { $0.method == "firstVideoFrame" },
                   "resume actions published while the preview was not rendering")
    // Only a later real render, observed by previewDidRender, may publish.
    cameraOnMain { h.layer.setRendering(true) }
    waitFor("first frame published after rendering resumes") { [self] in
      cameraCalls(f, h).filter { $0.method == "firstVideoFrame" }.count == 1
    }
    let command = ["version": 1, "id": id, "handle": handle, "generation": generation] as [String: Any]
    XCTAssertEqual(vault_camera_snapshot(h.lease.cameraId).phase, VAULT_CAMERA_PHASE_STREAMING)
    let cancellation = expectation(description: "one cancellation through the native channel")
    cancellation.assertForOverFulfill = true
    var cancelled: [String: Any] = [:]
    cameraOnMain {
      f.messenger.call("cancelUnifiedScan", arguments: command) { reply in
        cancelled = reply as? [String: Any] ?? [:]
        cancellation.fulfill()
      }
    }
    wait(for: [cancellation], timeout: 12)
    XCTAssertTrue(["revoked", "absent"].contains(cancelled["status"] as? String ?? ""), "\(cancelled)")
    let hidden = accountMap(f, "acknowledgeUnifiedScanCancelledHidden", command)
    XCTAssertTrue(["closed", "absent"].contains(hidden["status"] as? String ?? ""), "\(hidden)")
    waitCameraReleased(f)
    assertClean(f)
  }

  func testCameraRebindThenIngressOpensAtActive() throws {
    let f = try CameraHostFixture()
    defer { f.cleanup() }
    let id = randomId()
    let frames = try ordinaryFrames()
    let started = accountMap(f, "startUnifiedScan", ["version": 2, "id": id, "purpose": "any"])
    let sourceHandle = try XCTUnwrap(started["handle"] as? String)
    let generation = try XCTUnwrap(started["generation"] as? Int64)
    let h = try reserveHost(f, handle: sourceHandle)
    startHost(f, h)
    inject(h, frames[0])
    waitForOutbound(f, "unified request candidate") { call in
      call.method == "unifiedScanEvent" &&
        (call.arguments as? [String: Any])?["id"] as? String == id &&
        (call.arguments as? [String: Any])?["phase"] as? String == "candidate"
    }
    let adopted = accountMap(f, "adoptUnifiedScan", [
      "version": 1, "id": id, "handle": sourceHandle, "generation": generation,
    ])
    XCTAssertEqual(adopted["selection"] as? String, "request", "\(adopted)")
    let session = try XCTUnwrap(adopted["session"] as? [String: Any])
    let selectedHandle = try XCTUnwrap(session["handle"] as? String)
    XCTAssertEqual(adopted["requestState"] as? String, "scanning", "\(adopted)")
    waitFor("camera handoff after REBIND") {
      let snap = f.bridge.cameraAdapter.snapshot(0)
      return snap.phase == VAULT_CAMERA_PHASE_HANDOFF && snap.actions == 0
    }
    let hintsBefore = f.outbound().filter { $0.method == "selectedScanStateChanged" }.count
    // REBIND has run but selection is not acknowledged; ingress stays closed.
    inject(h, frames[1])
    Thread.sleep(forTimeInterval: 0.3)
    XCTAssertEqual(f.outbound().filter { $0.method == "selectedScanStateChanged" }.count, hintsBefore,
                   "ingress accepted a frame before Rust ACTIVE")
    XCTAssertNotEqual(cameraOnMain { f.bridge.cameraAdapter.snapshot(0).phase },
                      VAULT_CAMERA_PHASE_ACTIVE)
    let selected = accountMap(f, "acknowledgeUnifiedScanSelection", [
      "version": 1, "id": id, "handle": sourceHandle, "generation": generation,
      "selection": "request", "selectedHandle": selectedHandle,
    ])
    XCTAssertEqual(selected["status"] as? String, "adopted", "\(selected)")
    waitFor("camera ACTIVE after selection") {
      let snap = f.bridge.cameraAdapter.snapshot(0)
      return snap.phase == VAULT_CAMERA_PHASE_ACTIVE
    }
    inject(h, frames[1])
    waitForOutbound(f, "first selected frame after ACTIVE") { call in
      call.method == "selectedScanStateChanged"
    }
    // Finish the request to scanReady and acknowledge its presentation.
    for index in 2..<frames.count {
      let hints = f.outbound().filter { $0.method == "selectedScanStateChanged" }.count
      inject(h, frames[index])
      waitFor("selected frame \(index) hint") {
        f.outbound().filter { $0.method == "selectedScanStateChanged" }.count > hints
      }
    }
    let state = accountMap(f, "readSelectedScanState", [
      "version": 1, "id": id, "handle": selectedHandle,
    ])
    XCTAssertEqual(state["phase"] as? String, "scanReady", "\(state)")
    let revision = try XCTUnwrap(state["revision"] as? Int)
    let consumed = accountMap(f, "consumeSelectedScanState", [
      "version": 1, "id": id, "handle": selectedHandle, "revision": revision,
    ])
    XCTAssertEqual(consumed["status"] as? String, "consumed", "\(consumed)")
    let acknowledged = accountMap(f, "acknowledgeSigningScanHidden", [
      "version": 1, "id": id, "handle": selectedHandle,
    ])
    XCTAssertEqual(acknowledged["outcome"] as? String, "reviewed", "\(acknowledged)")
    let ownerId = try XCTUnwrap(acknowledged["ownerId"] as? String)
    let hidden = accountMap(f, "acknowledgeScanPresentation", [
      "version": 1, "id": id, "handle": selectedHandle, "selection": "request",
    ])
    XCTAssertEqual(hidden["status"] as? String, "hidden", "\(hidden)")
    let terminated = accountMap(f, "terminateSigningOperation", ["version": 1, "id": ownerId])
    XCTAssertTrue(["closed", "absent"].contains(terminated["status"] as? String ?? ""), "\(terminated)")
    waitCameraReleased(f)
    assertClean(f)
  }

  func testCameraFullRequestFlow() throws {
    let f = try CameraHostFixture()
    defer { f.cleanup() }
    let id = randomId()
    let frames = try ordinaryFrames()
    let started = accountMap(f, "startUnifiedScan", ["version": 2, "id": id, "purpose": "any"])
    let sourceHandle = try XCTUnwrap(started["handle"] as? String)
    let generation = try XCTUnwrap(started["generation"] as? Int64)
    let h = try reserveHost(f, handle: sourceHandle)
    startHost(f, h)
    inject(h, frames[0])
    waitForOutbound(f, "unified request candidate") { call in
      call.method == "unifiedScanEvent" &&
        (call.arguments as? [String: Any])?["id"] as? String == id &&
        (call.arguments as? [String: Any])?["phase"] as? String == "candidate"
    }
    let adopted = accountMap(f, "adoptUnifiedScan", [
      "version": 1, "id": id, "handle": sourceHandle, "generation": generation,
    ])
    XCTAssertEqual(adopted["selection"] as? String, "request", "\(adopted)")
    let selectedHandle = try XCTUnwrap((adopted["session"] as? [String: Any])?["handle"] as? String)
    XCTAssertEqual(adopted["requestState"] as? String, "scanning", "\(adopted)")
    let selected = accountMap(f, "acknowledgeUnifiedScanSelection", [
      "version": 1, "id": id, "handle": sourceHandle, "generation": generation,
      "selection": "request", "selectedHandle": selectedHandle,
    ])
    XCTAssertEqual(selected["status"] as? String, "adopted", "\(selected)")
    waitFor("camera ACTIVE for selected request") {
      f.bridge.cameraAdapter.snapshot(0).phase == VAULT_CAMERA_PHASE_ACTIVE
    }
    for index in 1..<frames.count {
      let hints = f.outbound().filter { $0.method == "selectedScanStateChanged" }.count
      inject(h, frames[index])
      waitFor("request frame \(index + 1) hint") {
        f.outbound().filter { $0.method == "selectedScanStateChanged" }.count > hints
      }
    }
    let state = accountMap(f, "readSelectedScanState", [
      "version": 1, "id": id, "handle": selectedHandle,
    ])
    XCTAssertEqual(state["phase"] as? String, "scanReady", "\(state)")
    let progress = state["progress"] as? [String: Any]
    XCTAssertEqual((progress?["uniqueFragments"] as? NSNumber)?.intValue, frames.count * 2)
    XCTAssertEqual((progress?["expectedFragments"] as? NSNumber)?.intValue, frames.count * 2)
    let revision = try XCTUnwrap(state["revision"] as? NSNumber)
    let consumed = accountMap(f, "consumeSelectedScanState", [
      "version": 1, "id": id, "handle": selectedHandle, "revision": revision.intValue,
    ])
    XCTAssertEqual(consumed["status"] as? String, "consumed", "\(consumed)")
    let acknowledged = accountMap(f, "acknowledgeSigningScanHidden", [
      "version": 1, "id": id, "handle": selectedHandle,
    ])
    XCTAssertEqual(acknowledged["outcome"] as? String, "reviewed", "\(acknowledged)")
    let ownerId = try XCTUnwrap(acknowledged["ownerId"] as? String)
    let hidden = accountMap(f, "acknowledgeScanPresentation", [
      "version": 1, "id": id, "handle": selectedHandle, "selection": "request",
    ])
    XCTAssertEqual(hidden["status"] as? String, "hidden", "\(hidden)")
    let terminated = accountMap(f, "terminateSigningOperation", ["version": 1, "id": ownerId])
    XCTAssertTrue(["closed", "absent"].contains(terminated["status"] as? String ?? ""), "\(terminated)")
    waitCameraReleased(f)
    assertClean(f)
  }

  func testCameraNonAsciiThenGoodScan() throws {
    try refusedUnicodeThenGoodScan("vizor-non-ascii-é")
  }

  func testCameraUnicodeFoldThenGoodScan() throws {
    for text in ["\u{212A}", "\u{0130}"] { try refusedUnicodeThenGoodScan(text) }
  }

  private func refusedUnicodeThenGoodScan(_ text: String) throws {
    let f = try CameraHostFixture()
    defer { f.cleanup() }
    let id = randomId()
    let started = accountMap(f, "startSigningScan", ["version": 1, "id": id])
    let handle = try XCTUnwrap(started["handle"] as? String)
    let h = try reserveHost(f, handle: handle)
    startHost(f, h)
    inject(h, Array(text.utf8))
    let refused = waitForCameraResult(f, h)
    XCTAssertEqual(refused["ok"] as? Bool, false, "\(refused)")
    XCTAssertEqual(refused["error"] as? String, "camera_invalid_frame", "\(refused)")
    waitCameraReleased(f)
    let cancelled = accountMap(f, "cancelSigningScan", [
      "version": 1, "id": id, "handle": handle,
    ])
    XCTAssertTrue(["revoked", "absent"].contains(cancelled["status"] as? String ?? ""), "\(cancelled)")
    assertClean(f)
    // A good address scan still works in the same process after the bad QR.
    try directAddressFlow(f, id: randomId())
    assertClean(f)
  }

  func testCameraSecondScanSameProcess() throws {
    let f = try CameraHostFixture()
    defer { f.cleanup() }
    try unifiedAddressFlow(f, id: randomId())
    assertClean(f)
    try directAddressFlow(f, id: randomId())
    assertClean(f)
    try unifiedAddressFlow(f, id: randomId())
    assertClean(f)
  }

  func testCameraFailedCloseWithoutRecursion() throws {
    guard ProcessInfo.processInfo.environment["VIZOR_CAMERA_UI_CASE"] == "failed_close_without_recursion" else {
      throw XCTSkip("Run in its own fresh process through scripts/camera-ui-ios.py")
    }
    let f = try CameraHostFixture()
    defer { f.cleanup(assertSuccess: false) }
    let id = randomId()
    let started = accountMap(f, "startUnifiedScan", ["version": 2, "id": id, "purpose": "any"])
    let handle = try XCTUnwrap(started["handle"] as? String)
    let generation = try XCTUnwrap(started["generation"] as? Int64)
    let h = try reserveHost(f, handle: handle)
    startHost(f, h)
    // Break the real physical close by blocking the storage root the camera use
    // must consume. The unified preview detaches on the failed attempt, and a
    // delayed retry must conceal that already detached preview without recursing
    // into the same close call.
    cameraOnMain {
      XCTAssertNotNil(f.bridge.cameraStorageOwner(handle))
      f.bridge.cameraStorageOwner(handle)?.block()
    }
    let command = ["version": 1, "id": id, "handle": handle, "generation": generation] as [String: Any]
    let cancelled = accountMap(f, "cancelUnifiedScan", command)
    XCTAssertTrue(["revoked", "absent"].contains(cancelled["status"] as? String ?? ""), "\(cancelled)")
    waitFor("covered cleanup fault") {
      let snap = f.bridge.cameraAdapter.snapshot(0)
      return snap.fault == VAULT_CAMERA_FAULT_CLEANUP &&
        snap.phase == VAULT_CAMERA_PHASE_CLEANUP_FAULT
    }
    XCTAssertEqual(cameraOnMain { f.bridge.cameraAdapter.testCloseFailureReports }, 1,
                   "cleanup fault report repeated on the first failed close")
    waitFor("detached unified preview close retry", timeout: 5) {
      h.host.testCloseAttemptCount >= 2 &&
        h.preview.testDetachedConcealCount >= 1 &&
        !h.host.testSessionRunning && h.host.testPreviewHidden &&
        h.preview.testSession == nil
    }
    Thread.sleep(forTimeInterval: 0.5)
    let attempts = cameraOnMain { h.host.testCloseAttemptCount }
    XCTAssertEqual(attempts, 2, "failed close recursed or retried without bound")
    XCTAssertEqual(cameraOnMain { f.bridge.cameraAdapter.testCloseFailureReports }, 1,
                   "cleanup fault report repeated across retries")
    let snap = cameraOnMain { f.bridge.cameraAdapter.snapshot(0) }
    XCTAssertEqual(snap.fault, VAULT_CAMERA_FAULT_CLEANUP)
    XCTAssertEqual(snap.phase, VAULT_CAMERA_PHASE_CLEANUP_FAULT)
    XCTAssertFalse(h.host.testSessionRunning)
    XCTAssertTrue(h.host.testPreviewHidden)
  }
}


private extension Result where Failure == IOSVaultFailure {
  var failure: IOSVaultFailure? {
    if case .failure(let value) = self { return value }
    return nil
  }
}
