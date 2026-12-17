import AVFoundation
import Foundation
import UIKit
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
    seed: UInt8 = 2
  ) -> VaultNativeLeaseResult {
    VaultNativeLeaseResult(status: 0, lease: token(seed))
  }

  private final class Rig {
    var awake = false
    lazy var idle = IOSIdlePreferenceController(read: { self.awake }, write: { self.awake = $0 })
    let gate = IOSVaultStorageGate()
    let work = IOSTestPrivateWork()
    lazy var workEffects = IOSPrivateWorkEffects { _ in self.work }
    var begin: VaultNativeLeaseResult
    var events: [[String: Any]] = []
    var neutralCancels = 0
    var selectedCancels = 0
    var selectedCancelUsers: [Bool] = []
    var cancelStatus: UInt32 = 0
    var adoptedOwner: IOSVaultStorageGate.Owner?
    var roundAdoptedOwner: IOSVaultStorageGate.Owner?
    var addressNative: ((VaultNativeLeaseResult?) -> Void)?
    var roundNative: VaultRoundScanResult?
    var roundSelected: (session: [String: Any], requestState: String)?
    var prepareRoundCalls = 0
    var roundAdoptCalls = 0
    var roundAdoptFailure: IOSVaultFailure?
    var selectedHints: [[String: Any]] = []
    var cameraRegistered = true
    var closeCameraCalls = 0
    var transferredCamera: (IOSCameraAdmission, String)?
    var captureClose: ((IOSCaptureCleanupRecord) -> Void)?
    var releaseCaptureSucceeds = true
    var releaseCaptureCalls = 0
    var classifications: [IOSAddressClassification] = []
    var requestMessageType = VAULT_UR_ROUND_REQUEST.rawValue
    let captureRegistry = IOSCaptureCleanupRegistry()
    let captureRoot = NSObject()
    let captureSession = NSObject()
    let capturePreview = NSObject()
    var captureRecord: IOSCaptureCleanupRecord?
    let addressValidator: ([UInt8]) -> Bool
    lazy var coordinator: IOSUnifiedScanCoordinator = IOSUnifiedScanCoordinator(workEffects: workEffects,
      retireRoot: { [unowned self] _ in self.coordinator.interrupt() },
      storageGate: gate,
      beginNative: { self.begin },
      adoptAddressNative: { _, _, completion in
        if self.addressNative != nil { self.addressNative = completion }
        else {
          completion(VaultNativeLeaseResult(status: 0, lease: self.token(3)))
        }
      },
      adoptRoundNative: { _, _, completion in completion(self.roundNative) },
      prepareRoundHandle: {
        self.prepareRoundCalls += 1
        return String(repeating: "3", count: 64)
      },
      cancelNeutral: { _ in self.neutralCancels += 1; return self.cancelStatus },
      classifyAddress: { bytes in
        if !self.classifications.isEmpty { return self.classifications.removeFirst() }
        let valid = self.addressValidator(bytes)
        return IOSAddressClassification.accept(
          status: 0, category: valid ? 1 : 4,
          detectedNetwork: valid ? 2 : 0,
          addressKind: valid ? 1 : 0,
          receiverMask: valid ? 1 : 0)
      },
      classifyRequestType: { bytes in
        if String(bytes: bytes, encoding: .utf8)?.hasPrefix("fixture-request:") == true {
          return self.requestMessageType
        }
        return bytes.withUnsafeBufferPointer { vault_ur_message_type($0.baseAddress, $0.count) }
      },
      selectedNetwork: { .testnet },
      registerCamera: { _ in self.cameraRegistered },
      clearCamera: { _ in },
      closeCamera: { admission, completion in
        self.closeCameraCalls += 1
        guard let record = self.captureRecord else { return false }
        record.closeAndJoin(consumer: record.currentConsumer) { result in
          completion((try? result.get()).map {
            IOSUnifiedCaptureStop(handle: admission.handle, admission: admission)
          })
        }
        return true
      },
      transferCamera: { admission, selected in
        self.transferredCamera = (admission, selected)
        return true
      },
      captureRegistry: captureRegistry,
      releaseCaptureRoot: { record in
        self.releaseCaptureCalls += 1
        return self.releaseCaptureSucceeds && self.captureRecord === record
      },
      adoptAddress: { _, _, owner, _, _, _, bindCapture in
        self.adoptedOwner = owner
        guard bindCapture(String(repeating: "3", count: 64)) else {
          return .failure(.storage)
        }
        return .success([
          "version": 1, "id": String(repeating: "1", count: 64),
          "handle": String(repeating: "3", count: 64),
        ])
      },
      adoptRound: { _, _, owner, selectedHandle, _ in
        self.roundAdoptCalls += 1
        if let failure = self.roundAdoptFailure { return .failure(failure) }
        guard selectedHandle == String(repeating: "3", count: 64) else {
          return .failure(.storage)
        }
        guard let selected = self.roundSelected else { return .failure(.native) }
        self.roundAdoptedOwner = owner
        return .success(selected)
      },
      cancelSelected: { _, _, _, userCancelled, completion in
        self.selectedCancels += 1
        self.selectedCancelUsers.append(userCancelled)
        self.adoptedOwner?.close()
        completion(.success(()))
      },
      selectedStateChanged: { self.selectedHints.append($0) },
      event: { self.events.append($0) },
      keepAwake: { id, visible in
        if visible { _ = self.idle.begin(owner: "scan:\(id)") }
        else { _ = self.idle.end(owner: "scan:\(id)") }
      })

    init(
      begin: VaultNativeLeaseResult,
      validateAddress: @escaping ([UInt8]) -> Bool = { _ in true }
    ) {
      self.begin = begin
      addressValidator = validateAddress
    }

    func installCapture(_ response: [String: Any]) -> IOSCameraAdmission {
      let alias = response["handle"] as! String
      let admission = IOSCameraAdmission(
        token: 1, viewId: 2, handle: alias, generation: 1, purpose: .unified)
      if captureRecord == nil {
        let source = coordinator.captureSource(for: admission)!
        let record = IOSCaptureCleanupRecord(
          identity: .init(
            root: ObjectIdentifier(captureRoot),
            session: ObjectIdentifier(captureSession),
            preview: ObjectIdentifier(capturePreview),
            token: admission.token, viewId: admission.viewId,
            generation: admission.generation),
          source: source,
          stop: { [weak self] record in
            if let custom = self?.captureClose { custom(record) }
            else { self?.completeClose(record) }
          })
        XCTAssertTrue(coordinator.installCapture(record, admission: admission))
        captureRecord = record
      }
      return admission
    }

    func fence(_ admission: IOSCameraAdmission) -> Bool {
      guard let record = captureRecord,
            record.fenceSource(record.source),
            record.sourceQueueDrained(record.source) else { return false }
      return coordinator.cameraFenced(admission)
    }

    func closeAddress(_ admission: IOSCameraAdmission) -> Bool {
      guard coordinator.prepareTerminalAddressCapture(admission),
            let record = captureRecord,
            record.fenceSource(record.source),
            record.sourceQueueDrained(record.source) else { return false }
      var closed = false
      record.closeAndJoin(consumer: record.currentConsumer) { result in
        closed = (try? result.get()) != nil
      }
      return closed && coordinator.cameraStopped(admission)
    }

    private func completeClose(_ record: IOSCaptureCleanupRecord) {
      for fact in IOSCaptureCleanupRecord.Fact.allCases {
        XCTAssertTrue(record.mark(fact, capture: record.identity))
      }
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

  private func roundScan(unique: UInt32, expected: UInt32) -> VaultRoundScanResult {
    var value = VaultRoundScanResult()
    value.status = 4; value.scan = token(4)
    value.unique_fragments = unique; value.expected_fragments = expected
    value.frame_state = 1
    return value
  }

  private func roundFailure(_ status: UInt32, scanSeed: UInt8? = nil) -> VaultRoundScanResult {
    var value = VaultRoundScanResult()
    value.status = status
    if let scanSeed { value.scan = token(scanSeed) }
    return value
  }

  private func enterPassiveAddress(
    _ rig: Rig, response: [String: Any]
  ) throws -> [String: Any] {
    let alias = response["handle"] as! String
    let admission = rig.installCapture(response)
    XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: "u1example"), .candidate)
    XCTAssertTrue(rig.closeAddress(admission))
    let hidden = startedCommand(response, method: "adoptUnifiedScan")
    var selected: Result<[String: Any], IOSVaultFailure>?
    rig.coordinator.acknowledgeHidden(hidden) { selected = $0 }
    return try XCTUnwrap(selected).get()
  }

  private func retireNewAdmission(_ rig: Rig, response: [String: Any]) {
    _ = rig.coordinator.cancel(startedCommand(response, method: "cancelUnifiedScan"))
    let close = startedCommand(response, method: "acknowledgeUnifiedScanCancelledHidden")
    rig.coordinator.acknowledgeCancelledHidden(close) { _ in }
  }

  func testRetiredRequestHeadersUseUnsupportedQrForEveryAsciiCaseAndPurpose() throws {
    for kind in ["vv-sign-request", "vv-batch-request"] {
      let header = "ur:" + kind
      let variants = Set([header, header.uppercased()] + header.indices.compactMap { index in
        guard header[index].isLetter else { return nil }
        var value = header
        value.replaceSubrange(index...index, with: String(header[index]).uppercased())
        return value
      })
      for purpose in [IOSUnifiedScanCommand.Purpose.any, .address] {
        for variant in variants.sorted() {
          let rig = Rig(begin: begin())
          let started = try rig.coordinator.start(id: id, purpose: purpose).get()
          let alias = try XCTUnwrap(started["handle"] as? String)
          _ = rig.installCapture(started)
          XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: variant + "/PuBlIc"), .inactive)
          XCTAssertEqual(rig.events.last?["phase"] as? String, "error", variant)
          XCTAssertEqual((rig.events.last?["result"] as? [String: Any])?["code"] as? String,
                         "unsupported_qr", variant)
          XCTAssertEqual(rig.neutralCancels, 1)
          XCTAssertEqual(rig.prepareRoundCalls, 0)
          XCTAssertEqual(rig.roundAdoptCalls, 0)
          retireNewAdmission(rig, response: started)
        }
      }
    }
  }

  func testRetiredHeaderRecognitionKeepsNonUrPrefixesAsGuidance() throws {
    for fragment in ["/ur:vv-sign-request/public", "//ur:vv-batch-request/public", " ur:vv-sign-request/public"] {
      let rig = Rig(begin: begin(), validateAddress: { _ in false })
      let started = try rig.coordinator.start(id: id, purpose: .any).get()
      let alias = try XCTUnwrap(started["handle"] as? String)
      _ = rig.installCapture(started)
      XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: fragment), .unsupported)
      XCTAssertEqual(rig.events.last?["phase"] as? String, "unsupported")
      XCTAssertEqual((rig.events.last?["result"] as? [String: Any])?["code"] as? String, "unsupported_qr")
      XCTAssertEqual(rig.neutralCancels, 0)
      XCTAssertEqual(rig.prepareRoundCalls, 0)
      retireNewAdmission(rig, response: started)
    }
  }

  func testTypedSingleAndBatchAreRefusedBeforeSpendAdoption() throws {
    for family in [VAULT_UR_SIGN_REQUEST.rawValue, VAULT_UR_BATCH_REQUEST.rawValue] {
      let rig = Rig(begin: begin())
      rig.requestMessageType = family
      let started = try rig.coordinator.start(id: id, purpose: .any).get()
      let alias = started["handle"] as! String
      _ = rig.installCapture(started)
      XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: "fixture-request:a"), .inactive)
      XCTAssertEqual((rig.events.last?["result"] as? [String: Any])?["code"] as? String,
                     "unsupported_qr")
      XCTAssertEqual(rig.neutralCancels, 1)
      XCTAssertEqual(rig.prepareRoundCalls, 0)
      XCTAssertEqual(rig.roundAdoptCalls, 0)
      retireNewAdmission(rig, response: started)
    }
  }

  func testTypedAccountResponsesAndUnknownUrNeverPrepareSigningReview() throws {
    for family in [VAULT_UR_ACCOUNT.rawValue, VAULT_UR_SIGN_RESPONSE.rawValue,
                   VAULT_UR_ROUND_RESPONSE.rawValue, VAULT_UR_BATCH_RESPONSE.rawValue,
                   VAULT_UR_UNKNOWN.rawValue] {
      let rig = Rig(begin: begin())
      rig.requestMessageType = family
      let started = try rig.coordinator.start(id: id, purpose: .any).get()
      let alias = started["handle"] as! String
      _ = rig.installCapture(started)
      let fragment = family == VAULT_UR_UNKNOWN.rawValue ? "ur:bytes/unsupported" : "fixture-request:a"
      XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: fragment), .inactive)
      XCTAssertEqual(rig.prepareRoundCalls, 0)
      XCTAssertEqual(rig.roundAdoptCalls, 0)
      XCTAssertEqual((rig.events.last?["result"] as? [String: Any])?["code"] as? String,
                     "unsupported_request")
      retireNewAdmission(rig, response: started)
    }
  }

  func testUnknownProtocolKindUsesUpdateGuidanceBeforePreparingReview() throws {
    let bytes = Array("ur:vv-future-request/public".utf8)
    let classification = bytes.withUnsafeBufferPointer {
      vault_ur_message_type($0.baseAddress, $0.count)
    }
    XCTAssertEqual(classification, VAULT_UR_UNSUPPORTED_PROTOCOL.rawValue)
    let rig = Rig(begin: begin())
    let started = try rig.coordinator.start(id: id, purpose: .any).get()
    _ = rig.installCapture(started)
    XCTAssertEqual(rig.coordinator.receive(
      handle: started["handle"] as! String, fragment: "ur:vv-future-request/public"), .inactive)
    XCTAssertEqual(rig.prepareRoundCalls, 0)
    XCTAssertEqual(rig.roundAdoptCalls, 0)
    XCTAssertEqual((rig.events.last?["result"] as? [String: Any])?["code"] as? String,
                   "unsupported_version")
    retireNewAdmission(rig, response: started)
  }

  func testUnifiedPacketStatusesFailClosedOutsideTheScanVocabulary() {
    for status: UInt32 in [12, 17, 18, 24, 25, 32, 33, .max] {
      XCTAssertFalse(VaultNativeStatusTable.unifiedPacketStatuses.contains(status))
      XCTAssertNil(VaultNativeStatusTable.vaultBeginRejectionFailure(status))
    }
    for status: UInt32 in [2, 6] {
      XCTAssertEqual(VaultNativeStatusTable.unifiedFailure(status), .cancelled)
      XCTAssertEqual(VaultNativeStatusTable.vaultBeginRejectionFailure(status), .cancelled)
    }
  }

  func testTypedRequestRefusalAtFirstRoundFrameFailsBeforeSelectedCapture() throws {
    for status: UInt32 in [1, 3, 8, 11, 13, 19, 20, 21, 22, 23, 26, 27, 28, 29, 30, 31, 34] {
      let rig = Rig(begin: begin())
      rig.roundNative = roundFailure(status)
      let started = try rig.coordinator.start(id: id, purpose: .any).get()
      let alias = started["handle"] as! String
      let admission = rig.installCapture(started)
      XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: "fixture-request:a"), .candidate)
      XCTAssertTrue(rig.fence(admission))
      var result: Result<[String: Any], IOSVaultFailure>?
      rig.coordinator.acknowledgeHidden(
        startedCommand(started, method: "adoptUnifiedScan")) { result = $0 }
      XCTAssertEqual(result?.failure, .rustStatus(status))
      XCTAssertEqual(rig.prepareRoundCalls, 0)
      XCTAssertEqual(rig.roundAdoptCalls, 0)
      XCTAssertFalse(rig.coordinator.ownsSelectedCapture(handle: selected))
      retireNewAdmission(rig, response: started)
      XCTAssertTrue(rig.events.contains {
        guard $0["phase"] as? String == "error",
              let error = $0["result"] as? [String: Any] else { return false }
        return error["nativeStatus"] as? UInt32 == status && error["code"] == nil
      })
    }
  }

  func testAdoptionHasNoHiddenMeaningAndRejectsLegacyWireMethod() {
    XCTAssertNotNil(IOSUnifiedScanCommand.parse(method: "adoptUnifiedScan", arguments: command()))
    XCTAssertNil(IOSUnifiedScanCommand.parse(method: "acknowledgeUnifiedScanHidden", arguments: command()))
    for invalid: [String: Any] in [command(["generation": true]), command(["generation": 7.0]),
                                 command(["extra": 1]), command(["handle": String(repeating: "0", count: 64)])] {
      XCTAssertNil(IOSUnifiedScanCommand.parse(method: "adoptUnifiedScan", arguments: invalid))
    }
  }

  func testCanonicalAdoptionResourceLimitRetiresNeutralBeforeSelectedPreparation() throws {
    let rig = Rig(begin: begin())
    rig.roundNative = roundFailure(13)
    let started = try rig.coordinator.start(id: id, purpose: .any).get()
    let alias = started["handle"] as! String
    let admission = rig.installCapture(started)
    XCTAssertEqual(
      rig.coordinator.receive(handle: alias, fragment: "fixture-request:a"), .candidate)
    XCTAssertTrue(rig.fence(admission))

    var adoption: Result<[String: Any], IOSVaultFailure>?
    rig.coordinator.acknowledgeHidden(
      startedCommand(started, method: "adoptUnifiedScan")
    ) { adoption = $0 }
    XCTAssertEqual(adoption?.failure, .rustStatus(13))
    XCTAssertEqual(rig.prepareRoundCalls, 0)
    XCTAssertEqual(rig.roundAdoptCalls, 0)
    XCTAssertEqual(rig.selectedCancels, 0)
    XCTAssertEqual(rig.closeCameraCalls, 0)
    XCTAssertNil(rig.transferredCamera)
    XCTAssertFalse(rig.coordinator.ownsSelectedCapture(handle: selected))
    XCTAssertTrue(rig.selectedHints.isEmpty)
    XCTAssertEqual(rig.neutralCancels, 1)
    XCTAssertEqual(rig.events.last?["phase"] as? String, "error")
    XCTAssertEqual(
      (rig.events.last?["result"] as? [String: Any])?["nativeStatus"] as? UInt32,
      13)
    XCTAssertNil((rig.events.last?["result"] as? [String: Any])?["code"])
    let record = try XCTUnwrap(rig.captureRecord)
    XCTAssertTrue(record.captureClosedAppDrained)
    XCTAssertFalse(record.hiddenAndRootReleased)

    var closed: Result<[String: Any], IOSVaultFailure>?
    rig.coordinator.acknowledgeCancelledHidden(
      startedCommand(started, method: "acknowledgeUnifiedScanCancelledHidden")
    ) { closed = $0 }
    _ = try XCTUnwrap(closed).get()
    XCTAssertTrue(record.hiddenAndRootReleased)
    XCTAssertEqual(rig.releaseCaptureCalls, 1)
    XCTAssertFalse(rig.coordinator.hasOwner)
    XCTAssertFalse(rig.gate.hasForeignOwner(nil))

    let fresh = try rig.coordinator.start(id: String(repeating: "4", count: 64), purpose: .any).get()
    XCTAssertTrue(rig.coordinator.hasOwner)
    retireNewAdmission(rig, response: fresh)
    XCTAssertFalse(rig.coordinator.hasOwner)
    XCTAssertFalse(rig.gate.hasForeignOwner(nil))
  }

  func testMalformedNonzeroAdoptionResourceLimitKeepsExistingFailClosedPath() throws {
    let rig = Rig(begin: begin())
    rig.roundNative = roundFailure(13, scanSeed: 4)
    rig.roundAdoptFailure = .native
    let started = try rig.coordinator.start(id: id, purpose: .any).get()
    let alias = started["handle"] as! String
    let admission = rig.installCapture(started)
    XCTAssertEqual(
      rig.coordinator.receive(handle: alias, fragment: "fixture-request:a"), .candidate)
    XCTAssertTrue(rig.fence(admission))

    var adoption: Result<[String: Any], IOSVaultFailure>?
    rig.coordinator.acknowledgeHidden(
      startedCommand(started, method: "adoptUnifiedScan")
    ) { adoption = $0 }
    XCTAssertEqual(adoption?.failure, .native)
    XCTAssertEqual(rig.prepareRoundCalls, 1)
    XCTAssertEqual(rig.roundAdoptCalls, 1)
    XCTAssertEqual(rig.neutralCancels, 1)
    XCTAssertEqual(rig.events.last?["phase"] as? String, "error")
    XCTAssertEqual(
      (rig.events.last?["result"] as? [String: Any])?["code"] as? String,
      "native")

    var closed: Result<[String: Any], IOSVaultFailure>?
    rig.coordinator.acknowledgeCancelledHidden(
      startedCommand(started, method: "acknowledgeUnifiedScanCancelledHidden")
    ) { closed = $0 }
    _ = try XCTUnwrap(closed).get()
    XCTAssertEqual(rig.releaseCaptureCalls, 1)
    XCTAssertFalse(rig.coordinator.hasOwner)
    XCTAssertFalse(rig.gate.hasForeignOwner(nil))
  }

  func testSelectedMailboxPreservesOnlyKnownOneTimeRefusal() throws {
    let known = ["one_time_address_verification_disabled"]
    for code in known + ["unknown-provider-code"] {
      let rig = Rig(begin: begin())
      rig.roundNative = roundScan(unique: 1, expected: 3)
      rig.roundSelected = (session: [
        "version": 1, "id": id, "handle": selected, "phase": "scanning",
        "replacementCandidate": false, "signingRound": true,
      ], requestState: "scanning")
      let started = try rig.coordinator.start(id: id, purpose: .any).get()
      let admission = rig.installCapture(started)
      XCTAssertEqual(
        rig.coordinator.receive(handle: started["handle"] as! String, fragment: "fixture-request:a"),
        .candidate)
      XCTAssertTrue(rig.fence(admission))
      var adopted: Result<[String: Any], IOSVaultFailure>?
      rig.coordinator.acknowledgeHidden(startedCommand(started, method: "adoptUnifiedScan")) {
        adopted = $0
      }
      _ = try XCTUnwrap(adopted).get()
      let acknowledgement = IOSUnifiedScanCommand.parse(
        method: "acknowledgeUnifiedScanSelection", arguments: [
          "version": 1, "id": id, "handle": started["handle"]!,
          "generation": started["generation"]!, "selection": "request",
          "selectedHandle": selected,
        ])!
      _ = try rig.coordinator.acknowledgeSelection(acknowledgement).get()
      rig.coordinator.observeSelectedEvent([
        "version": 1, "kind": "sharedSpend", "id": id, "phase": "error",
        "result": ["code": code],
      ], readyProgress: { _, _ in XCTFail(); return nil }, captureClosed: { false })
      let read = IOSSelectedScanCommand.parse(method: "readSelectedScanState", arguments: [
        "version": 1, "id": id, "handle": selected,
      ])!
      XCTAssertEqual(rig.coordinator.readSelected(read)["phase"] as? String, "error")
      XCTAssertEqual(
        rig.coordinator.readSelected(read)["code"] as? String,
        known.contains(code) ? code : "native")
      let cleanup = expectation(description: "selected refusal cleanup")
      rig.coordinator.finishSelectedCaptureCleanup(.request, id: id) {
        XCTAssertTrue($0)
        cleanup.fulfill()
      }
      wait(for: [cleanup], timeout: 1)
      let presentation = IOSScanPresentationCommand.parse([
        "version": 1, "id": id, "handle": selected, "selection": "request",
      ])!
      XCTAssertTrue(rig.coordinator.acknowledgePresentation(presentation))
      // Capture presentation closure does not terminate the adopted logical signer.
      let owner = try XCTUnwrap(rig.roundAdoptedOwner)
      XCTAssertTrue(owner.isCurrent)
      XCTAssertTrue(rig.gate.hasForeignOwner(nil))
      owner.close()
      XCTAssertFalse(owner.isCurrent)
      XCTAssertFalse(rig.gate.hasForeignOwner(nil))
    }
  }

  func testRetiringUnifiedRequestCannotRestoreSelectedScannerBeforeHiddenAck() throws {
    let rig = Rig(begin: begin())
    rig.roundNative = roundScan(unique: 1, expected: 3)
    rig.roundSelected = (session: [
      "version": 1, "id": id, "handle": selected, "phase": "scanning",
      "replacementCandidate": false, "signingRound": true,
    ], requestState: "scanning")
    let started = try rig.coordinator.start(id: id, purpose: .any).get()
    let alias = started["handle"] as! String
    let admission = rig.installCapture(started)
    XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: "fixture-request:a"), .candidate)
    XCTAssertTrue(rig.fence(admission))
    var adopted: Result<[String: Any], IOSVaultFailure>?
    rig.coordinator.acknowledgeHidden(startedCommand(started, method: "adoptUnifiedScan")) {
      adopted = $0
    }
    _ = try XCTUnwrap(adopted).get()
    var restores = 0
    rig.coordinator.restoreSelectedRequestKeepAwake { restores += 1 }
    XCTAssertEqual(restores, 1)
    let work = try XCTUnwrap(rig.roundAdoptedOwner?.privateWork)
    XCTAssertEqual(work.kind, VAULT_WORK_UNIFIED_SCAN)
    XCTAssertEqual(rig.work.pending, [work.ticket], "Selection keeps the original work identity")
    rig.work.retirements[work.ticket] = .background
    rig.workEffects.applyRetirements()
    XCTAssertTrue(rig.coordinator.hasOwner, "Retirement still awaits hidden acknowledgement")
    XCTAssertEqual(rig.work.pending, [work.ticket])
    XCTAssertTrue(try XCTUnwrap(rig.roundAdoptedOwner).isCurrent)
    rig.coordinator.restoreSelectedRequestKeepAwake { restores += 1 }
    XCTAssertEqual(restores, 1, "A retained child is not an eligible visible scanner")
    let closed = expectation(description: "retired request joined")
    rig.coordinator.acknowledgeCancelledHidden(
      startedCommand(started, method: "acknowledgeUnifiedScanCancelledHidden")
    ) { _ in closed.fulfill() }
    wait(for: [closed], timeout: 1)
    rig.roundAdoptedOwner?.close()
    XCTAssertTrue(rig.work.pending.isEmpty)
  }

  func testRequestMailboxAndCaptureRootRemainUntilPresentationHiddenAck() throws {
    let rig = Rig(begin: begin())
    rig.roundNative = roundScan(unique: 1, expected: 3)
    rig.roundSelected = (session: [
      "version": 1, "id": id, "handle": selected, "phase": "scanning",
      "replacementCandidate": false, "signingRound": true,
    ], requestState: "scanning")
    let started = try rig.coordinator.start(id: id, purpose: .any).get()
    let alias = started["handle"] as! String
    let admission = rig.installCapture(started)
    XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: "fixture-request:a"), .candidate)
    XCTAssertTrue(rig.fence(admission))
    var adopted: Result<[String: Any], IOSVaultFailure>?
    rig.coordinator.acknowledgeHidden(startedCommand(started, method: "adoptUnifiedScan")) {
      adopted = $0
    }
    _ = try XCTUnwrap(adopted).get()

    let read = IOSSelectedScanCommand.parse(method: "readSelectedScanState", arguments: [
      "version": 1, "id": id, "handle": selected,
    ])!
    XCTAssertEqual(rig.coordinator.readSelected(read)["phase"] as? String, "scanning")
    rig.coordinator.observeSelectedEvent([
      "version": 1, "kind": "sharedSpend", "id": id, "phase": "scanProgress",
      "result": [
        "uniqueFragments": UInt32(2), "expectedFragments": UInt32(3),
      ],
    ], readyProgress: { _, _ in XCTFail(); return nil }, captureClosed: { false })
    XCTAssertFalse(rig.selectedHints.isEmpty)

    let acknowledgement = IOSUnifiedScanCommand.parse(
      method: "acknowledgeUnifiedScanSelection", arguments: [
        "version": 1, "id": id, "handle": alias,
        "generation": started["generation"]!, "selection": "request",
        "selectedHandle": selected,
      ])!
    _ = try rig.coordinator.acknowledgeSelection(acknowledgement).get()
    XCTAssertEqual(rig.coordinator.readSelected(read)["status"] as? String, "snapshot")
    rig.coordinator.observeSelectedEvent([
      "version": 1, "kind": "sharedSpend", "id": id, "phase": "scanReady",
      "result": ["handle": selected],
    ], readyProgress: { requestID, handle in
      XCTAssertEqual(requestID, self.id)
      XCTAssertEqual(handle, self.selected)
      return .init(unique: 3, expected: 3)
    }, captureClosed: { true })
    let ready = rig.coordinator.readSelected(read)
    XCTAssertEqual(ready["phase"] as? String, "scanReady")
    XCTAssertEqual(ready["progress"] as? [String: UInt32], ["uniqueFragments": 3, "expectedFragments": 3])
    var cleanupResults: [Bool] = []
    let cleanup = expectation(description: "overlapping selected capture cleanup completed")
    cleanup.expectedFulfillmentCount = 2
    rig.coordinator.finishSelectedCaptureCleanup(.request, id: id) {
      cleanupResults.append($0)
      cleanup.fulfill()
    }
    rig.coordinator.finishSelectedCaptureCleanup(.request, id: id) {
      cleanupResults.append($0)
      cleanup.fulfill()
    }
    wait(for: [cleanup], timeout: 1)
    XCTAssertEqual(cleanupResults, [true, true])
    XCTAssertEqual(rig.releaseCaptureCalls, 0)
    XCTAssertTrue(rig.coordinator.ownsSelectedCapture(handle: selected))
    XCTAssertEqual(rig.coordinator.readSelected(read)["status"] as? String, "snapshot")

    let wrongPresentation = IOSScanPresentationCommand.parse([
      "version": 1, "id": id, "handle": String(repeating: "f", count: 64),
      "selection": "request",
    ])!
    XCTAssertFalse(rig.coordinator.hasRetainedPresentationCleanup(wrongPresentation))
    XCTAssertFalse(rig.coordinator.acknowledgePresentation(wrongPresentation))
    XCTAssertEqual(rig.releaseCaptureCalls, 0)

    let presentation = IOSScanPresentationCommand.parse([
      "version": 1, "id": id, "handle": selected, "selection": "request",
    ])!
    XCTAssertTrue(rig.coordinator.hasRetainedPresentationCleanup(presentation))
    XCTAssertTrue(rig.coordinator.acknowledgePresentation(presentation))
    XCTAssertFalse(rig.coordinator.hasRetainedPresentationCleanup(presentation))
    XCTAssertFalse(rig.coordinator.acknowledgePresentation(presentation))
    XCTAssertEqual(rig.releaseCaptureCalls, 1)
    XCTAssertEqual(rig.coordinator.readSelected(read)["status"] as? String, "retired")
  }

  func testSelectedRootReleaseFailureLatchesFaultAndRetainsCleanupAuthority() throws {
    let rig = Rig(begin: begin())
    rig.releaseCaptureSucceeds = false
    rig.roundNative = roundScan(unique: 1, expected: 3)
    rig.roundSelected = (session: [
      "version": 1, "id": id, "handle": selected, "phase": "scanning",
      "replacementCandidate": false, "signingRound": true,
    ], requestState: "scanning")
    let started = try rig.coordinator.start(id: id, purpose: .any).get()
    let alias = started["handle"] as! String
    let admission = rig.installCapture(started)
    XCTAssertEqual(
      rig.coordinator.receive(handle: alias, fragment: "fixture-request:a"), .candidate)
    XCTAssertTrue(rig.fence(admission))
    var adopted: Result<[String: Any], IOSVaultFailure>?
    rig.coordinator.acknowledgeHidden(
      startedCommand(started, method: "adoptUnifiedScan")
    ) { adopted = $0 }
    _ = try XCTUnwrap(adopted).get()
    let acknowledgement = IOSUnifiedScanCommand.parse(
      method: "acknowledgeUnifiedScanSelection", arguments: [
        "version": 1, "id": id, "handle": alias,
        "generation": started["generation"]!, "selection": "request",
        "selectedHandle": selected,
      ])!
    _ = try rig.coordinator.acknowledgeSelection(acknowledgement).get()

    var closed = false
    let cleanup = expectation(description: "selected capture cleanup completed")
    rig.coordinator.finishSelectedCaptureCleanup(.request, id: id) {
      closed = $0
      cleanup.fulfill()
    }
    wait(for: [cleanup], timeout: 1)
    XCTAssertTrue(closed)
    XCTAssertFalse(rig.coordinator.hasCleanupFault)
    XCTAssertTrue(rig.coordinator.ownsSelectedCapture(handle: selected))
    XCTAssertTrue(rig.gate.hasForeignOwner(nil))

    let presentation = IOSScanPresentationCommand.parse([
      "version": 1, "id": id, "handle": selected, "selection": "request",
    ])!
    XCTAssertTrue(rig.coordinator.hasRetainedPresentationCleanup(presentation))
    XCTAssertFalse(rig.coordinator.acknowledgePresentation(presentation))
    XCTAssertTrue(rig.coordinator.hasCleanupFault)
    XCTAssertTrue(rig.coordinator.ownsSelectedCapture(handle: selected))
    XCTAssertTrue(rig.gate.hasForeignOwner(nil))
  }

  func testPartialRequestFencesSourceAndTransfersExactCameraOnlyAtSelectionAck() throws {
    let rig = Rig(begin: begin())
    rig.roundNative = roundScan(unique: 1, expected: 3)
    rig.roundSelected = (session: [
      "version": 1, "id": id, "handle": selected, "phase": "scanning",
      "replacementCandidate": false, "signingRound": true,
    ], requestState: "scanning")
    let started = try rig.coordinator.start(id: id, purpose: .any).get()
    let alias = started["handle"] as! String
    let admission = rig.installCapture(started)
    XCTAssertEqual(
      rig.coordinator.receive(handle: alias, fragment: "fixture-request:a"), .candidate)
    XCTAssertFalse(rig.coordinator.candidateRequiresTerminalClose(admission))
    XCTAssertTrue(rig.fence(admission))

    var adopted: Result<[String: Any], IOSVaultFailure>?
    rig.coordinator.acknowledgeHidden(
      startedCommand(started, method: "adoptUnifiedScan")
    ) { adopted = $0 }
    let value = try XCTUnwrap(adopted).get()
    XCTAssertEqual(value["requestState"] as? String, "scanning")
    XCTAssertNil(rig.transferredCamera)
    XCTAssertEqual(rig.closeCameraCalls, 0)

    let acknowledgement = IOSUnifiedScanCommand.parse(
      method: "acknowledgeUnifiedScanSelection", arguments: [
        "version": 1, "id": id, "handle": alias,
        "generation": started["generation"]!, "selection": "request",
        "selectedHandle": selected,
      ])!
    _ = try rig.coordinator.acknowledgeSelection(acknowledgement).get()
    XCTAssertEqual(rig.transferredCamera?.0, admission)
    XCTAssertEqual(rig.transferredCamera?.1, selected)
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
      arguments: command(["selection": "request", "selectedHandle": selected])))
    XCTAssertNil(IOSUnifiedScanCommand.parse(
      method: "acknowledgeUnifiedScanSelection",
      arguments: command(["selection": "request", "selectedHandle": handle])))
    XCTAssertNil(IOSUnifiedScanCommand.parse(
      method: "acknowledgeUnifiedScanSelection",
      arguments: command(["selection": "other", "selectedHandle": selected])))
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
        arguments: ["version": version, "id": id, "purpose": "address"]))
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

  func testAddressPurposeRejectsEveryRequestFamilyBeforeAdoptionAndAllowsFreshScanAfterAck() throws {
    for family in [VAULT_UR_SIGN_REQUEST.rawValue, VAULT_UR_ROUND_REQUEST.rawValue,
                   VAULT_UR_BATCH_REQUEST.rawValue] {
      let rig = Rig(begin: begin())
      rig.requestMessageType = family
      let response = try rig.coordinator.start(id: id, purpose: .address).get()
      XCTAssertEqual(response["version"] as? Int, 1)
      let alias = try XCTUnwrap(response["handle"] as? String)
      _ = rig.installCapture(response)
      XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: "fixture-request:a"), .inactive)
      XCTAssertEqual(rig.neutralCancels, 1)
      XCTAssertEqual(rig.prepareRoundCalls, 0)
      XCTAssertEqual(rig.roundAdoptCalls, 0)
      XCTAssertNil(rig.adoptedOwner)
      XCTAssertNil(rig.roundAdoptedOwner)
      XCTAssertTrue(rig.selectedHints.isEmpty)
      XCTAssertEqual(rig.events.last?["version"] as? Int, 1)
      XCTAssertEqual(rig.events.last?["phase"] as? String, "error")
      XCTAssertEqual((rig.events.last?["result"] as? [String: Any])?["code"] as? String,
        family == VAULT_UR_ROUND_REQUEST.rawValue
          ? "scan_purpose_request_not_allowed" : "unsupported_qr")
      XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: "fixture-request:late"), .inactive)
      XCTAssertEqual(rig.neutralCancels, 1)
      XCTAssertEqual(rig.events.count, 1)
      XCTAssertEqual(rig.coordinator.start(id: String(repeating: "4", count: 64), purpose: .any).failure, .busy)
      let record = try XCTUnwrap(rig.captureRecord)
      XCTAssertTrue(record.captureClosedAppDrained)
      XCTAssertFalse(record.hiddenAndRootReleased)
      retireNewAdmission(rig, response: response)
      XCTAssertTrue(record.hiddenAndRootReleased)
      XCTAssertFalse(rig.gate.hasForeignOwner(nil))
      rig.begin = begin(seed: 4)
      let fresh = try rig.coordinator.start(id: String(repeating: "4", count: 64), purpose: .any).get()
      XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: "fixture-request:late"), .inactive)
      retireNewAdmission(rig, response: fresh)
    }
  }

  func testAddressPurposeStillVerifiesAnAddressThroughTheExistingAdoption() throws {
    let rig = Rig(begin: begin())
    let response = try rig.coordinator.start(id: id, purpose: .address).get()
    let selected = try enterPassiveAddress(rig, response: response)
    XCTAssertEqual(selected["version"] as? Int, 1)
    XCTAssertNotNil(rig.adoptedOwner)
    XCTAssertEqual(rig.prepareRoundCalls, 0)
    retireNewAdmission(rig, response: response)
    XCTAssertFalse(rig.gate.hasForeignOwner(nil))
  }

  func testAddressPurposeCleanupFailureStaysBlockedInsteadOfReportingOrdinaryRefusal() throws {
    let rig = Rig(begin: begin())
    rig.cancelStatus = 9
    let response = try rig.coordinator.start(id: id, purpose: .address).get()
    let alias = try XCTUnwrap(response["handle"] as? String)
    _ = rig.installCapture(response)
    XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: "fixture-request:a"), .inactive)
    XCTAssertTrue(rig.coordinator.hasCleanupFault)
    XCTAssertEqual((rig.events.last?["result"] as? [String: Any])?["code"] as? String, "storage")
    var closed: Result<[String: Any], IOSVaultFailure>?
    rig.coordinator.acknowledgeCancelledHidden(
      startedCommand(response, method: "acknowledgeUnifiedScanCancelledHidden")) { closed = $0 }
    XCTAssertEqual(closed?.failure, .storage)
    XCTAssertTrue(rig.gate.hasCleanupFault)
    XCTAssertEqual(rig.coordinator.start(id: String(repeating: "4", count: 64), purpose: .any).failure, .busy)
    XCTAssertEqual(rig.prepareRoundCalls, 0)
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

  func testMissingPreclassificationRecordFaultsOwnerWithoutReleasingAdmission() throws {
    let rig = Rig(begin: begin())
    let response = try rig.coordinator.start(id: id, purpose: .any).get()
    let admission = IOSCameraAdmission(
      token: 1, viewId: 2, handle: response["handle"] as! String,
      generation: 1, purpose: .unified)
    XCTAssertTrue(rig.coordinator.captureInstallationFailed(admission))
    XCTAssertTrue(rig.coordinator.hasCleanupFault)
    XCTAssertTrue(rig.coordinator.hasOwner)
    XCTAssertTrue(rig.gate.hasForeignOwner(nil))
  }

  func testQuarantinedAdmissionRequiresExactCaptureRootRelease() {
    let registry = IOSCameraAdmissionRegistry()
    XCTAssertTrue(registry.beginScan(handle, purpose: .unified))
    let admission = registry.reserve(viewId: 9, handle: handle)!
    let root = NSObject(), session = NSObject(), preview = NSObject()
    let identity = IOSStableCaptureIdentity(
      root: ObjectIdentifier(root), session: ObjectIdentifier(session),
      preview: ObjectIdentifier(preview), token: admission.token,
      viewId: admission.viewId, generation: admission.generation)
    var released: IOSStableCaptureIdentity?
    XCTAssertTrue(registry.attach(
      admission, close: {}, releaseCaptureRoot: {
        released = $0
        return $0 == identity
      }))
    XCTAssertTrue(registry.quarantine(admission))
    XCTAssertNil(registry.invalidate())
    XCTAssertFalse(registry.release(admission))
    XCTAssertTrue(registry.releaseCapture(identity))
    XCTAssertEqual(released, identity)
    XCTAssertFalse(registry.hasOwner)
  }

  func testUntimedUnifiedScanHasNoWallClockExpiryAcrossInactiveInterval() throws {
    let rig = Rig(begin: begin())
    let response = try rig.coordinator.start(id: id, purpose: .any).get()
    XCTAssertTrue(rig.awake, "Scanner admission acquires wake before any frame selects a request")

    XCTAssertTrue(rig.awake)
    rig.coordinator.didBecomeInactive()
    XCTAssertFalse(rig.awake)
    XCTAssertTrue(rig.coordinator.allowsCamera(response["handle"] as! String))
    XCTAssertEqual(rig.neutralCancels, 0)
    rig.coordinator.didBecomeActive()
    XCTAssertTrue(rig.awake, "Only the surviving exact scanner reacquires wake")

    let cancel = startedCommand(response, method: "cancelUnifiedScan")
    _ = rig.coordinator.cancel(cancel)
    XCTAssertFalse(rig.awake, "Cancel releases wake before hidden/cleanup acknowledgement")
    rig.coordinator.didBecomeActive()
    XCTAssertFalse(rig.awake, "A revoked scanner cannot reacquire on foreground return")
    let closed = expectation(description: "untimed owner closed")
    let acknowledge = startedCommand(response, method: "acknowledgeUnifiedScanCancelledHidden")
    rig.coordinator.acknowledgeCancelledHidden(acknowledge) { result in
      if case .failure(let failure) = result { XCTFail("Unexpected cleanup failure: \(failure)") }
      closed.fulfill()
    }
    wait(for: [closed], timeout: 1)
    XCTAssertEqual(rig.neutralCancels, 1)
  }

  func testRetainedScannerRestoresWakeOnForegroundReturn() throws {
    let rig = Rig(begin: begin())
    let response = try rig.coordinator.start(id: id, purpose: .any).get()
    rig.coordinator.didBecomeInactive(); XCTAssertFalse(rig.awake)
    rig.coordinator.didBecomeActive(); XCTAssertTrue(rig.awake)
    retireNewAdmission(rig, response: response)
  }

  func testUnifiedAdoptionRetainsExactOwnerUntilExplicitCleanup() throws {
    let rig = Rig(begin: begin())
    let response = try rig.coordinator.start(id: id, purpose: .any).get()
    let alias = response["handle"] as! String
    let admission = rig.installCapture(response)
    XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: "u1example"), .candidate)
    XCTAssertTrue(rig.closeAddress(admission))

    let hidden = startedCommand(response, method: "adoptUnifiedScan")
    let transferred = expectation(description: "selected owner adopted")
    rig.coordinator.acknowledgeHidden(hidden) { result in
      if case .failure(let failure) = result { XCTFail("Unexpected adoption failure: \(failure)") }
      transferred.fulfill()
    }
    wait(for: [transferred], timeout: 1)

    let cancel = startedCommand(response, method: "cancelUnifiedScan")
    _ = rig.coordinator.cancel(cancel)
    let acknowledged = expectation(description: "selected owner cleaned")
    let close = startedCommand(response, method: "acknowledgeUnifiedScanCancelledHidden")
    rig.coordinator.acknowledgeCancelledHidden(close) { _ in acknowledged.fulfill() }
    wait(for: [acknowledged], timeout: 1)
    XCTAssertEqual(rig.selectedCancels, 1)
  }

  func testUnifiedScannerRetainsIntakeUntilExplicitCancellation() throws {
    let rig = Rig(begin: begin())
    let response = try rig.coordinator.start(id: id, purpose: .any).get()
    XCTAssertTrue(rig.coordinator.hasOwner)
    XCTAssertEqual(rig.neutralCancels, 0)
    retireNewAdmission(rig, response: response)
    XCTAssertEqual(rig.neutralCancels, 1)
  }

  func testUntimedTransferWaitsForNativeCompletionWithoutDisplayExpiry() throws {
    let rig = Rig(begin: begin())
    rig.addressNative = { _ in }
    let response = try rig.coordinator.start(id: id, purpose: .any).get()
    let alias = response["handle"] as! String
    let admission = rig.installCapture(response)
    XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: "u1example"), .candidate)
    XCTAssertTrue(rig.closeAddress(admission))
    let hidden = startedCommand(response, method: "adoptUnifiedScan")
    let adopted = expectation(description: "untimed transfer completes")
    var completed = false
    rig.coordinator.acknowledgeHidden(hidden) { result in
      XCTAssertNil(result.failure)
      completed = true
      adopted.fulfill()
    }
    let elapsed = expectation(description: "native transfer remains pending")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { elapsed.fulfill() }
    wait(for: [elapsed], timeout: 1)
    XCTAssertFalse(completed)
    XCTAssertEqual(rig.neutralCancels, 0)
    rig.addressNative?(VaultNativeLeaseResult(status: 0, lease: token(3)))
    wait(for: [adopted], timeout: 1)
    XCTAssertEqual(rig.events.last?["phase"] as? String, "candidate")

    _ = rig.coordinator.cancel(startedCommand(response, method: "cancelUnifiedScan"))
    let cleaned = expectation(description: "selected owner cleaned")
    rig.coordinator.acknowledgeCancelledHidden(
      startedCommand(response, method: "acknowledgeUnifiedScanCancelledHidden")
    ) { _ in cleaned.fulfill() }
    wait(for: [cleaned], timeout: 1)
    XCTAssertEqual(rig.selectedCancels, 1)
  }

  func testUnsupportedResultIsPublishedOnceAndInactiveDoesNotRetireOwner() throws {
    let rig = Rig(begin: begin(), validateAddress: { _ in false })
    let response = try rig.coordinator.start(id: id, purpose: .any).get()
    let alias = response["handle"] as! String
    XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: "not supported"), .unsupported)
    XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: "still unsupported"), .unsupported)
    rig.coordinator.didBecomeInactive()
    XCTAssertTrue(rig.coordinator.hasOwner)
    XCTAssertEqual(rig.events.count, 1)
    XCTAssertEqual(rig.events.first?["phase"] as? String, "unsupported")
    let result = rig.events.first?["result"] as? [String: Any]
    XCTAssertEqual(Set(result?.keys.map { $0 } ?? []), ["code", "detectedNetwork"])
    XCTAssertEqual(result?["code"] as? String, "unsupported_qr")
    XCTAssertTrue(result?["detectedNetwork"] is NSNull)
  }

  func testPaymentLinkGuidanceNeverSelectsAnAddressOrStartsSigning() throws {
    let cases: [(String, String)] = [
      ("zcash:u1publicfixture?amount=1", "payment_link"),
      ("zcash:t1publicfixture", "payment_link"),
      ("ZCASH:u1publicfixture", "unsupported_qr"),
      ("zcash :u1publicfixture", "unsupported_qr"),
      ("zcash%3Au1publicfixture", "unsupported_qr"),
      ("https://example.invalid/zcash:u1publicfixture", "unsupported_qr"),
      ("zcash:", "unsupported_qr"),
      ("zcash:u1publicfixture\n", "unsupported_qr"),
      ("zcash:\u{0000}publicfixture", "unsupported_qr"),
      ("zcash:é", "unsupported_qr"),
    ]
    for purpose in [IOSUnifiedScanCommand.Purpose.any, .address] {
      for (fragment, expected) in cases {
        let rig = Rig(begin: begin(), validateAddress: { _ in false })
        let started = try rig.coordinator.start(id: id, purpose: purpose).get()
        let alias = started["handle"] as! String
        XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: fragment), .unsupported)
        XCTAssertEqual(rig.events.count, 1)
        XCTAssertEqual(rig.events.first?["phase"] as? String, "unsupported")
        let result = try XCTUnwrap(rig.events.first?["result"] as? [String: Any])
        XCTAssertEqual(Set(result.keys), ["code", "detectedNetwork"])
        XCTAssertEqual(result["code"] as? String, expected)
        XCTAssertTrue(result["detectedNetwork"] is NSNull)
        XCTAssertEqual(rig.prepareRoundCalls, 0)
        XCTAssertEqual(rig.roundAdoptCalls, 0)
        XCTAssertNil(rig.adoptedOwner)
        XCTAssertNil(rig.roundAdoptedOwner)
        XCTAssertTrue(rig.coordinator.hasOwner)
        retireNewAdmission(rig, response: started)
      }
    }
  }

  func testGuidanceReplacesOnlyDifferentConsecutiveKeysAndKeepsNetworkCause() throws {
    let rig = Rig(begin: begin(), validateAddress: { _ in false })
    let response = try rig.coordinator.start(id: id, purpose: .any).get()
    let alias = response["handle"] as! String
    XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: "unrelated"), .unsupported)
    rig.classifications.append(IOSAddressClassification.accept(
      status: 0, category: 3, detectedNetwork: 0, addressKind: 0, receiverMask: 0)!)
    XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: " malformed "), .unsupported)
    rig.classifications.append(IOSAddressClassification.accept(
      status: 0, category: 2, detectedNetwork: 1, addressKind: 1, receiverMask: 1)!)
    XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: String(repeating: "a", count: 513)), .unsupported)
    rig.classifications.append(IOSAddressClassification.accept(
      status: 0, category: 2, detectedNetwork: 2, addressKind: 1, receiverMask: 1)!)
    XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: String(repeating: "b", count: 513)), .unsupported)
    rig.classifications.append(IOSAddressClassification.accept(
      status: 0, category: 2, detectedNetwork: 2, addressKind: 1, receiverMask: 1)!)
    XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: String(repeating: "c", count: 513)), .unsupported)
    let results = rig.events.compactMap { $0["result"] as? [String: Any] }
    XCTAssertEqual(results.compactMap { $0["code"] as? String }, [
      "unsupported_qr", "address_malformed", "address_too_long_wrong_network", "address_too_long",
    ])
    XCTAssertTrue(results[0]["detectedNetwork"] is NSNull)
    XCTAssertTrue(results[1]["detectedNetwork"] is NSNull)
    XCTAssertEqual(results[2]["detectedNetwork"] as? String, "mainnet")
    XCTAssertEqual(results[3]["detectedNetwork"] as? String, "testnet")
  }

  func testTransparentOnlyUnifiedAddressPacketsPreserveSupportAndNetworkChecks() throws {
    try Array("tutest1synthetic".utf8).withUnsafeBufferPointer { candidate in
      for mask in [UInt32(2), 8] {
        for network in [UInt32(1), 2] {
          XCTAssertNotNil(IOSAddressClassification.accept(
            status: 0, category: 1, detectedNetwork: network, addressKind: 1, receiverMask: mask))
          let wrong = network != 2
          var result = VaultAddressVerificationResult()
          result.address_kind = 1
          result.active_network = 2
          result.detected_network = network
          result.receiver_mask = mask
          result.verdict = wrong ? 9 : (mask == 2 ? 1 : 8)
          result.unsupported_mask = mask & 8
          result.transparent_state = mask == 8 ? 0 : (wrong ? 5 : 1)
          result.search_limit = mask == 2 && !wrong ? 256 : 0
          result.address_len = UInt32(candidate.count)
          withUnsafeMutableBytes(of: &result.original_address) { $0.copyBytes(from: candidate) }
          try IOSAddressVerificationResult.accept(
            &result, expected: candidate, expectedNetwork: 2).get().close()
          result.verdict = wrong || mask == 8 ? 1 : 8
          XCTAssertThrowsError(try IOSAddressVerificationResult.accept(
            &result, expected: candidate, expectedNetwork: 2).get())
        }
      }
    }
    for mask in [UInt32(0), 10, 11, 32] {
      XCTAssertNil(IOSAddressClassification.accept(
        status: 0, category: 1, detectedNetwork: 2, addressKind: 1, receiverMask: mask))
    }
  }

  func testInternalAddressClassificationFaultBlocksUnifiedScan() throws {
    let rig = Rig(begin: begin())
    let started = try rig.coordinator.start(id: id, purpose: .any).get()
    rig.classifications.append(try XCTUnwrap(IOSAddressClassification.accept(
      status: 9, category: 0, detectedNetwork: 0, addressKind: 0, receiverMask: 0)))
    XCTAssertEqual(rig.coordinator.receive(
      handle: started["handle"] as! String, fragment: "candidate"), .inactive)
    XCTAssertTrue(rig.coordinator.hasCleanupFault)
    XCTAssertTrue(rig.gate.hasCleanupFault)
  }

  func testAddressVerificationDistinguishesInternalAndRecoverableFailures() {
    Array("candidate".utf8).withUnsafeBufferPointer { candidate in
      let cases: [(UInt32, IOSVaultFailure)] = [
        (1, .native), (4, .busy), (5, .expired), (7, .unavailable),
        (9, .storage), (14, .unavailable), (15, .unavailable),
      ]
      for (status, failure) in cases {
        var result = VaultAddressVerificationResult()
        result.status = status
        switch IOSAddressVerificationResult.accept(&result, expected: candidate, expectedNetwork: 2) {
        case .success: XCTFail("Unexpected verification success for status \(status)")
        case .failure(let observed): XCTAssertEqual(observed, failure)
        }
      }
    }
  }

  func testClassifierCategoryMustMatchCandidateLength() throws {
    let short = Rig(begin: begin())
    let shortResponse = try short.coordinator.start(id: id, purpose: .any).get()
    short.classifications.append(IOSAddressClassification.accept(
      status: 0, category: 2, detectedNetwork: 2, addressKind: 1, receiverMask: 1)!)
    XCTAssertEqual(short.coordinator.receive(
      handle: shortResponse["handle"] as! String, fragment: "too short"), .inactive)
    XCTAssertTrue(short.coordinator.hasCleanupFault)

    let long = Rig(begin: begin())
    let longResponse = try long.coordinator.start(id: id, purpose: .any).get()
    long.classifications.append(IOSAddressClassification.accept(
      status: 0, category: 1, detectedNetwork: 2, addressKind: 1, receiverMask: 1)!)
    XCTAssertEqual(long.coordinator.receive(
      handle: longResponse["handle"] as! String,
      fragment: String(repeating: "a", count: 513)), .inactive)
    XCTAssertTrue(long.coordinator.hasCleanupFault)
  }

  func testLostSelectionReplyCanStillBeInterruptedAndJoined() throws {
    let rig = Rig(begin: begin())
    let response = try rig.coordinator.start(id: id, purpose: .any).get()
    let alias = response["handle"] as! String
    let admission = rig.installCapture(response)
    XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: "u1example"), .candidate)
    XCTAssertTrue(rig.closeAddress(admission))
    let hidden = startedCommand(response, method: "adoptUnifiedScan")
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

  func testOnlyUnifiedUserCancelAsksSelectedAddressCleanupToOmitThePlate() throws {
    enum Exit { case user, lifecycle, previewFailure }
    for exit in [Exit.user, .lifecycle, .previewFailure] {
      let rig = Rig(begin: begin())
      let response = try rig.coordinator.start(id: id, purpose: .any).get()
      _ = try enterPassiveAddress(rig, response: response)
      switch exit {
      case .user:
        XCTAssertEqual(rig.coordinator.cancel(
          startedCommand(response, method: "cancelUnifiedScan"))["status"] as? String, "revoked")
      case .lifecycle: rig.coordinator.interrupt()
      case .previewFailure: rig.coordinator.previewFailed(response["handle"] as! String)
      }
      let joined = expectation(description: "selected address cleanup joined")
      let close = startedCommand(response, method: "acknowledgeUnifiedScanCancelledHidden")
      rig.coordinator.acknowledgeCancelledHidden(close) { result in
        if case .failure(let failure) = result { XCTFail("Unexpected cleanup failure: \(failure)") }
        joined.fulfill()
      }
      wait(for: [joined], timeout: 1)
      XCTAssertEqual(rig.selectedCancelUsers, [exit == .user],
        "Only cancelUnifiedScan may ask the selected address owner to omit its plate (\(exit))")
      XCTAssertFalse(rig.coordinator.hasOwner)
    }
  }

  func testPassiveCleanupUsesExactRecordWithoutLegacyPresentationAssociation() throws {
    let rig = Rig(begin: begin())
    let response = try rig.coordinator.start(id: id, purpose: .any).get()
    let selectedSession = try enterPassiveAddress(rig, response: response)
    let selectedHandle = try XCTUnwrap(
      (selectedSession["session"] as? [String: Any])?["handle"] as? String)
    rig.adoptedOwner?.close()
    var closed = false
    let cleanup = expectation(description: "passive exact record cleanup completed")
    rig.coordinator.finishSelectedCaptureCleanup(.address, id: id) {
      closed = $0
      cleanup.fulfill()
    }
    wait(for: [cleanup], timeout: 1)
    XCTAssertTrue(closed)
    XCTAssertTrue(rig.coordinator.hasOwner)
    XCTAssertTrue(rig.gate.hasForeignOwner(nil))
    let presentation = IOSScanPresentationCommand.parse([
      "version": 1, "id": id, "handle": selectedHandle, "selection": "address",
    ])!
    XCTAssertTrue(rig.coordinator.hasRetainedPresentationCleanup(presentation))
    XCTAssertTrue(rig.coordinator.acknowledgePresentation(presentation))
    XCTAssertFalse(rig.coordinator.hasOwner)
    XCTAssertFalse(rig.gate.hasForeignOwner(nil))
    XCTAssertFalse(rig.coordinator.acknowledgePresentation(presentation))
  }

  func testNeutralRetirementJoinsCaptureDrainAndHiddenBeforeReleasingRoot() throws {
    let rig = Rig(begin: begin())
    let response = try rig.coordinator.start(id: id, purpose: .any).get()
    _ = rig.installCapture(response)
    var pendingRecord: IOSCaptureCleanupRecord?
    rig.captureClose = { pendingRecord = $0 }
    rig.coordinator.interrupt()
    var closed = false
    rig.coordinator.acknowledgeCancelledHidden(
      startedCommand(response, method: "acknowledgeUnifiedScanCancelledHidden")
    ) { result in closed = (try? result.get()) != nil }
    XCTAssertTrue(rig.coordinator.hasOwner)
    XCTAssertTrue(rig.gate.hasForeignOwner(nil))
    let record = try XCTUnwrap(pendingRecord)
    for fact in IOSCaptureCleanupRecord.Fact.allCases {
      XCTAssertTrue(record.mark(fact, capture: record.identity))
    }
    XCTAssertTrue(closed)
    XCTAssertFalse(rig.gate.hasForeignOwner(nil))
  }

  func testSelectedCleanupClosesPassiveWrapperWhenSelectionAckNeverArrived() throws {
    let rig = Rig(begin: begin())
    let response = try rig.coordinator.start(id: id, purpose: .any).get()
    let selectedSession = try enterPassiveAddress(rig, response: response)
    let selectedHandle = try XCTUnwrap(
      (selectedSession["session"] as? [String: Any])?["handle"] as? String)
    XCTAssertTrue(rig.coordinator.hasOwner)

    // This is the selected controller's successful terminal cleanup, not a
    // synthetic unified hidden acknowledgement.
    rig.adoptedOwner?.close()
    var closed = false
    let cleanup = expectation(description: "unacknowledged selection cleanup completed")
    rig.coordinator.finishSelectedCaptureCleanup(.address, id: id) {
      closed = $0
      cleanup.fulfill()
    }
    wait(for: [cleanup], timeout: 1)
    XCTAssertTrue(closed)
    XCTAssertTrue(rig.coordinator.hasOwner)

    XCTAssertThrowsError(
      try rig.coordinator.start(id: String(repeating: "4", count: 64), purpose: .any).get())
    let presentation = IOSScanPresentationCommand.parse([
      "version": 1, "id": id, "handle": selectedHandle, "selection": "address",
    ])!
    XCTAssertTrue(rig.coordinator.hasRetainedPresentationCleanup(presentation))
    XCTAssertTrue(rig.coordinator.acknowledgePresentation(presentation))
    XCTAssertFalse(rig.coordinator.hasOwner)

    let replacement = try rig.coordinator.start(id: String(repeating: "4", count: 64), purpose: .any).get()
    XCTAssertTrue(rig.coordinator.hasOwner)
    retireNewAdmission(rig, response: replacement)
  }

  func testSelectedCleanupIsIdempotentAfterSelectionAckReplyWasLost() throws {
    let rig = Rig(begin: begin())
    let response = try rig.coordinator.start(id: id, purpose: .any).get()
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
    var closed = false
    let cleanup = expectation(description: "lost selection reply cleanup completed")
    rig.coordinator.finishSelectedCaptureCleanup(.address, id: id) {
      closed = $0
      cleanup.fulfill()
    }
    wait(for: [cleanup], timeout: 1)
    XCTAssertTrue(closed)
    XCTAssertFalse(rig.coordinator.hasOwner)
    XCTAssertTrue(rig.gate.hasForeignOwner(nil))
    let presentation = IOSScanPresentationCommand.parse([
      "version": 1, "id": id, "handle": selectedHandle, "selection": "address",
    ])!
    XCTAssertTrue(rig.coordinator.hasRetainedPresentationCleanup(presentation))
    XCTAssertTrue(rig.coordinator.acknowledgePresentation(presentation))
    XCTAssertFalse(rig.coordinator.hasOwner)
    XCTAssertFalse(rig.gate.hasForeignOwner(nil))
    let replacement = try rig.coordinator.start(id: String(repeating: "4", count: 64), purpose: .any).get()
    retireNewAdmission(rig, response: replacement)
  }

  func testPresentationHiddenReleasesCaptureButNotLogicalAddressStorage() throws {
    let rig = Rig(begin: begin())
    let response = try rig.coordinator.start(id: id, purpose: .any).get()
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
    _ = try rig.coordinator.acknowledgeSelection(selection).get()
    XCTAssertTrue(rig.gate.hasForeignOwner(nil))

    let presentation = IOSScanPresentationCommand.parse([
      "version": 1, "id": id, "handle": selectedHandle, "selection": "address",
    ])!
    XCTAssertTrue(rig.coordinator.acknowledgePresentation(presentation))
    XCTAssertFalse(rig.coordinator.acknowledgePresentation(presentation))
    XCTAssertTrue(rig.gate.hasForeignOwner(nil))

    rig.adoptedOwner?.close()
    XCTAssertFalse(rig.gate.hasForeignOwner(nil))
  }

  func testUncertainAdoptionReplyLatchesCleanupFault() throws {
    let rig = Rig(begin: begin())
    rig.addressNative = { _ in }
    let response = try rig.coordinator.start(id: id, purpose: .any).get()
    let alias = response["handle"] as! String
    let admission = rig.installCapture(response)
    XCTAssertEqual(rig.coordinator.receive(handle: alias, fragment: "u1example"), .candidate)
    XCTAssertTrue(rig.closeAddress(admission))
    let hidden = startedCommand(response, method: "adoptUnifiedScan")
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

  func testNeutralAliasHidesLeaseAndStaysBoundUntilHiddenCleanup() throws {
    let rig = Rig(begin: begin(seed: 2))
    let response = try rig.coordinator.start(id: id, purpose: .any).get()
    let alias = response["handle"] as! String
    let leaseHex = String(repeating: "02", count: 32)
    XCTAssertNotEqual(alias, leaseHex)
    XCTAssertTrue(IOSSharedSpendBytes.isDigest(alias))
    XCTAssertFalse(rig.coordinator.ownsHandle(leaseHex))
    rig.coordinator.cancelHandle(leaseHex)
    XCTAssertTrue(rig.coordinator.allowsCamera(alias))
    _ = rig.coordinator.cancel(startedCommand(response, method: "cancelUnifiedScan"))
    XCTAssertTrue(rig.coordinator.ownsHandle(alias))
    rig.coordinator.acknowledgeCancelledHidden(
      startedCommand(response, method: "acknowledgeUnifiedScanCancelledHidden")) { result in
        XCTAssertNil(result.failure)
      }
    XCTAssertFalse(rig.coordinator.ownsHandle(alias))
    XCTAssertFalse(rig.coordinator.allowsCamera(alias))
  }

  func testFailedUnpublishedStartDoesNotLeaveAnOwner() {
    let rig = Rig(begin: begin())
    rig.cameraRegistered = false
    XCTAssertEqual(rig.coordinator.start(id: id, purpose: .any).failure, .native)
    XCTAssertFalse(rig.coordinator.hasOwner)
    XCTAssertEqual(rig.neutralCancels, 1)
  }

  func testFencedCameraCanTransferWhilePausedButCannotReceiveUntilResume() {
    let capture = IOSQrCaptureLifecycle()
    XCTAssertFalse(capture.canTransfer(sessionRunning: false))
    XCTAssertTrue(capture.pause())
    XCTAssertTrue(capture.canTransfer(sessionRunning: false))
    XCTAssertFalse(capture.canReceive())
    XCTAssertTrue(capture.resume())
    XCTAssertTrue(capture.canReceive())
    capture.close()
    XCTAssertFalse(capture.canTransfer(sessionRunning: true))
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

  func testImageBoundsAreAppliedBeforeAllocation() {
    XCTAssertEqual(IOSScanPreviewPresentation.boundedSize(CGSize(width: 4000, height: 2000), scale: 3),
                   CGSize(width: 1024, height: 512))
    XCTAssertNil(IOSScanPreviewPresentation.boundedSize(CGSize(width: CGFloat.infinity, height: 2), scale: 1))
    XCTAssertNil(IOSScanPreviewPresentation.boundedSize(.zero, scale: 1))
    XCTAssertNil(IOSScanPreviewPresentation.boundedSize(CGSize(width: 2, height: 2), scale: .nan))
  }

  func testPendingImageWorkHoldsRootUntilCancellationHasDrained() throws {
    let gate = IOSVaultStorageGate(), lease = IOSScanPreviewPresentation()
    let root = try gate.reserveOwner()
    let admission = IOSCameraAdmission(token: 1, viewId: 4, handle: handle, generation: 2, purpose: .unified)
    var cancelled = 0, acknowledged = false
    let source = try XCTUnwrap(lease.begin(id: id, admission: admission, view: UIView(), root: root,
      cancelWork: { cancelled += 1 }, expired: { _, _ in XCTFail("Unexpected deadline") }))
    root.close()
    lease.clear(id: id) { acknowledged = true }
    XCTAssertEqual(cancelled, 1)
    XCTAssertFalse(acknowledged)
    XCTAssertTrue(gate.hasForeignOwner(nil))
    lease.finishedWork(source)
    XCTAssertTrue(acknowledged)
    XCTAssertFalse(gate.hasForeignOwner(nil))
    XCTAssertTrue(lease.isAbsent(id: id))
    lease.finishedWork(source)
    XCTAssertFalse(lease.hasWork)
  }

  func testTerminalAbsenceJoinsTheExactCameraVideoDrain() {
    let lease = IOSScanPreviewPresentation()
    let camera = IOSCameraAdmission(token: 1, viewId: 4, handle: selected, generation: 2, purpose: .requestReview)
    let stale = IOSCameraAdmission(token: 2, viewId: 4, handle: selected, generation: 1, purpose: .requestReview)
    XCTAssertTrue(lease.registerCameraWork(id: id, admission: camera))
    var hidden = false
    lease.clearAndDrain(id: id) { hidden = true }
    XCTAssertFalse(hidden)
    XCTAssertFalse(lease.isAbsent(id: id))
    lease.cameraDrained(stale)
    XCTAssertFalse(hidden)
    lease.cameraDrained(camera)
    XCTAssertTrue(hidden)
    XCTAssertTrue(lease.isAbsent(id: id))
  }

  func testUnifiedMetadataPreviewRetainsDrainedSourceForExactSelectionAssociation() {
    let lease = IOSScanPreviewPresentation()
    let camera = IOSCameraAdmission(
      token: 1, viewId: 4, handle: handle, generation: 2, purpose: .unified)
    XCTAssertTrue(lease.registerCameraWork(id: id, admission: camera))
    XCTAssertTrue(lease.retainCameraWorkForSelection(camera))
    lease.cameraClosing(camera)
    lease.cameraDrained(camera)
    XCTAssertTrue(lease.hasWork)
    XCTAssertTrue(lease.associateCameraWork(
      id: id, sourceHandle: handle, selectedHandle: selected, selection: "request"))
    XCTAssertTrue(lease.matches(id: id, handle: selected, selection: "request"))
    var hidden = false
    lease.clearAndDrain(id: id, handle: selected) { hidden = true }
    XCTAssertTrue(hidden)
    XCTAssertTrue(lease.isAbsent(id: id))
  }

  func testUnifiedMetadataPreviewTransfersOneLiveCameraWorkIdentity() {
    let lease = IOSScanPreviewPresentation()
    let source = IOSCameraAdmission(
      token: 1, viewId: 4, handle: handle, generation: 2, purpose: .unified)
    let target = IOSCameraAdmission(
      token: 1, viewId: 4, handle: selected, generation: 2, purpose: .requestReview)
    XCTAssertTrue(lease.registerCameraWork(id: id, admission: source))
    XCTAssertTrue(lease.transferCameraWork(source, to: target))
    XCTAssertTrue(lease.matches(id: id, handle: selected, selection: "request"))
    XCTAssertFalse(lease.transferCameraWork(source, to: target))
    lease.cameraClosing(source)
    XCTAssertTrue(lease.hasWork, "Stale source cannot close transferred camera work")
    lease.cameraClosing(target)
    var drained = false
    lease.clearAndDrain(id: id, handle: selected) { drained = true }
    XCTAssertFalse(drained)
    lease.cameraDrained(target)
    XCTAssertTrue(drained)
    XCTAssertTrue(lease.isAbsent(id: id))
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

  func testPublicImageUsesExactViewAndStaysBelowWindowPrivacyCover() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive })
    let prior = scene.windows.first { $0.isKeyWindow }
    let window = UIWindow(windowScene: scene)
    let host = UIViewController(); window.rootViewController = host
    window.makeKeyAndVisible(); host.view.frame = window.bounds
    let preview = UIView(frame: CGRect(x: 20, y: 80, width: 120, height: 120))
    host.view.addSubview(preview)
    IOSScanPreviewHost.installPrivacyCover(in: window)
    let cover = try XCTUnwrap(window.viewWithTag(IOSScanPreviewHost.privacyCoverTag))
    let gate = IOSVaultStorageGate(), lease = IOSScanPreviewPresentation()
    let root = try gate.reserveOwner()
    let admission = IOSCameraAdmission(token: 1, viewId: 4, handle: handle, generation: 2, purpose: .unified)
    let source = try XCTUnwrap(lease.begin(id: id, admission: admission, view: preview, root: root,
      cancelWork: {}, expired: { _, _ in }))
    defer {
      lease.clearAll(); lease.finishedWork(source); root.close()
      window.isHidden = true; prior?.makeKey()
    }
    let format = UIGraphicsImageRendererFormat(); format.scale = 1
    let publicRaster = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8), format: format).image { context in
      UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    }.cgImage!
    XCTAssertFalse(lease.install(publicRaster, source: source, preview: host.view))
    XCTAssertTrue(lease.install(publicRaster, source: source, preview: preview))
    XCTAssertFalse(lease.install(publicRaster, source: source, preview: preview))
    lease.finishedWork(source)
    XCTAssertTrue(lease.associate(id: id, sourceHandle: handle, selectedHandle: selected, selection: "request"))
    XCTAssertTrue(lease.ownsRequestAssociation(id: id, selectedHandle: selected))
    XCTAssertFalse(lease.ownsRequestAssociation(id: id, selectedHandle: handle))
    XCTAssertFalse(lease.ownsRequestAssociation(id: selected, selectedHandle: selected))
    XCTAssertTrue(window.subviews.last === cover)
    let nativeHost = try XCTUnwrap(window.subviews.compactMap { $0 as? IOSScanPreviewHost }.first)
    let still = try XCTUnwrap(nativeHost.subviews.last as? UIImageView)
    XCTAssertTrue(nativeHost.superview === window)
    XCTAssertFalse(nativeHost.isOpaque)
    XCTAssertFalse(nativeHost.isUserInteractionEnabled)
    XCTAssertTrue(nativeHost.accessibilityElementsHidden)
    let opaqueSelectedPreview = UIView(frame: host.view.bounds)
    opaqueSelectedPreview.backgroundColor = .black
    host.view.addSubview(opaqueSelectedPreview)
    host.view.bringSubviewToFront(opaqueSelectedPreview)
    let compositorRoot = try XCTUnwrap(window.subviews.first {
      host.view === $0 || host.view.isDescendant(of: $0)
    })
    XCTAssertLessThan(window.subviews.firstIndex(of: compositorRoot)!, window.subviews.firstIndex(of: nativeHost)!)
    XCTAssertLessThan(window.subviews.firstIndex(of: nativeHost)!, window.subviews.firstIndex(of: cover)!)
    IOSScanPreviewHost.installPrivacyCover(in: window)
    XCTAssertTrue(window.subviews.last === cover)
    XCTAssertEqual(still.frame, preview.convert(preview.bounds, to: window))
    XCTAssertFalse(still.isUserInteractionEnabled)
    XCTAssertTrue(still.accessibilityElementsHidden)
    lease.clear(id: id, handle: selected, retainAssociation: true) {}
    XCTAssertNil(still.superview); XCTAssertNil(still.image)
    XCTAssertTrue(lease.matches(id: id, handle: selected, selection: "request"))
    root.close()
    XCTAssertTrue(lease.ownsRequestAssociation(id: id, selectedHandle: selected), "Cleanup identity survives root retirement")
    lease.clear(id: id, handle: selected) {}
    XCTAssertFalse(lease.ownsRequestAssociation(id: id, selectedHandle: selected))
    XCTAssertFalse(lease.matches(id: id, handle: selected, selection: "request"))
  }

  func testLateCopyCannotOwnOrDrainAReusedLogicalId() throws {
    let gate = IOSVaultStorageGate(), lease = IOSScanPreviewPresentation()
    let firstRoot = try gate.reserveOwner()
    let firstAdmission = IOSCameraAdmission(token: 1, viewId: 4, handle: handle, generation: 2, purpose: .unified)
    let first = try XCTUnwrap(lease.begin(id: id, admission: firstAdmission, view: UIView(), root: firstRoot,
      cancelWork: {}, expired: { _, _ in }))
    lease.clear(id: id) {}; lease.finishedWork(first); firstRoot.close()
    let nextRoot = try gate.reserveOwner()
    let nextAdmission = IOSCameraAdmission(token: 2, viewId: 5, handle: handle, generation: 3, purpose: .unified)
    let next = try XCTUnwrap(lease.begin(id: id, admission: nextAdmission, view: UIView(), root: nextRoot,
      cancelWork: {}, expired: { _, _ in }))
    XCTAssertFalse(lease.owns(first)); XCTAssertTrue(lease.owns(next))
    lease.finishedWork(first)
    XCTAssertTrue(lease.hasWork)
    lease.clear(id: id) {}; lease.finishedWork(next); nextRoot.close()
    XCTAssertFalse(gate.hasForeignOwner(nil))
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

  func testNoAssociationBeforeAnImageExistsOrAfterCancellation() throws {
    let gate = IOSVaultStorageGate(), lease = IOSScanPreviewPresentation()
    let root = try gate.reserveOwner()
    let admission = IOSCameraAdmission(token: 1, viewId: 4, handle: handle, generation: 2, purpose: .unified)
    let source = try XCTUnwrap(lease.begin(id: id, admission: admission, view: UIView(), root: root,
      cancelWork: {}, expired: { _, _ in }))
    XCTAssertFalse(lease.associate(id: id, sourceHandle: handle, selectedHandle: selected, selection: "request"))
    lease.clear(id: id) {}
    XCTAssertFalse(lease.isCurrent(source))
    XCTAssertFalse(lease.matches(id: id, handle: selected, selection: "request"))
    lease.finishedWork(source); root.close()
  }
}
