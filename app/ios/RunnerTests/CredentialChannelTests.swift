import XCTest
import Flutter
import UIKit
@testable import Runner

@MainActor
final class CredentialChannelTests: XCTestCase {
  private let codec = FlutterStandardMethodCodec.sharedInstance()

  func testAdmittedSigningRefusalsKeepPurposeAndCleanupPolicy() throws {
    for failure in [IOSVaultFailure.bindingMismatch, .rustStatus(11), .storage, .denied, .unavailable] {
      let work = IOSTestPrivateWork()
      let owner = IOSCredentialOperationOwner(workEffects: IOSPrivateWorkEffects { _ in work },
        safe: { true }, selectedSession: { nil }, sendRevoked: { _, _ in })
      let id = String(repeating: "a", count: 64)
      var reply: [String: Any]?
      XCTAssertTrue(owner.begin(id: id, current: { true }, cancel: { _, _ in false },
        reply: { reply = $0 as? [String: Any] }))
      owner.didAdmitSecurityOwner()
      var result = failure.signingErrorResult
      result["diagnostic"] = ["version": 1]
      let payload: [String: Any] = ["version": 1, "kind": "sharedSpend", "id": "request",
        "phase": "error", "result": result]
      owner.complete(id: id, value: payload)
      let step = try XCTUnwrap(reply)
      XCTAssertTrue(work.pending.isEmpty)
      switch failure {
      case .storage: XCTAssertEqual(step["code"] as? String, "cleanupUncertain")
      case .denied: XCTAssertEqual(step["code"] as? String, "denied")
      case .unavailable: XCTAssertEqual(step["code"] as? String, "unavailable")
      default:
        XCTAssertEqual(step["next"] as? String, "done")
        let receipt = try XCTUnwrap(step["result"] as? [String: Any])
        XCTAssertEqual(receipt["outcome"] as? String, "completed")
        XCTAssertEqual(receipt["value"] as? NSDictionary, payload as NSDictionary)
      }
    }
  }

  func testSessionProjectionRejectsInvalidAbiWithoutInventingState() throws {
    XCTAssertEqual(MemoryLayout<VaultSessionSnapshotResult>.size, 40)
    XCTAssertEqual(MemoryLayout<VaultWalletContextCheckResult>.size, 24)
    let valid = VaultSessionSnapshotResult(status: 0, selection: 2, hidden: 1, fault: 0,
      revision: UInt64(Int64.max), generation: 0, kind: 0, flags: 3)
    let fields = try XCTUnwrap(IOSSessionSnapshot.decode(valid))
    XCTAssertEqual(fields["selection"] as? String, "open")
    XCTAssertEqual(fields["revision"] as? String, String(Int64.max))
    XCTAssertEqual((fields["context"] as? [String: Any])?["kind"] as? String, "unavailable")
    XCTAssertEqual(fields["lockFailed"] as? Bool, true)
    XCTAssertEqual(fields["addition"] as? Bool, true)
    for edit: (inout VaultSessionSnapshotResult) -> Void in [
      { $0.status = 9 }, { $0.revision = 0 }, { $0.revision = UInt64(Int64.max) + 1 },
      { $0.selection = 0 }, { $0.selection = 5 }, { $0.hidden = 4 },
      { $0.fault = 2 }, { $0.flags = 4 }, { $0.kind = 3 }, { $0.generation = 1 }
    ] {
      var invalid = valid; edit(&invalid)
      XCTAssertNil(IOSSessionSnapshot.decode(invalid))
    }
  }

  func testContextMetadataCopiesOnlyBoundedRawRoutingScalars() throws {
    let data = try XCTUnwrap(IOSSessionSnapshot.metadata(method: "publicGuidance",
      arguments: ["id": String(repeating: "x", count: 129), "contextKind": 1,
        "contextGeneration": "9", "primary": Data(repeating: 1, count: 4096),
        "memo": String(repeating: "private", count: 1000)],
      reply: ["version": true, "id": "raw-id", "ownerId": ["nested": true],
        "phase": "raw-phase", "outcome": "é", "value": ["secret": true]]))
    let fields = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    XCTAssertEqual(Set(fields.keys), ["method", "contextGeneration", "reply"])
    let reply = try XCTUnwrap(fields["reply"] as? [String: Any])
    XCTAssertEqual(Set(reply.keys), ["id", "phase"])
    XCTAssertEqual(reply["id"] as? String, "raw-id")
    XCTAssertLessThanOrEqual(data.count, 1024)
    XCTAssertNil(IOSSessionSnapshot.metadata(method: String(repeating: "x", count: 129), arguments: nil))
  }

  func testContextAbiValidationAndStagesHaveNoNativeMethodPolicy() throws {
    var result = VaultWalletContextCheckResult(status: 0, required: 1, kind: 2,
      reserved: 0, generation: UInt64.max)
    var stages: [UInt32] = []
    let snapshot = IOSSessionSnapshot(check: { stage, _ in stages.append(stage); return result })
    let accepted = try snapshot.contextCheck(stage: 1, method: "arbitraryMethod", arguments: nil).get()
    XCTAssertTrue(accepted.required)
    XCTAssertEqual(accepted.context?.generation, UInt64.max)
    result.required = 0; result.kind = 0; result.generation = 0
    XCTAssertFalse(try snapshot.contextCheck(stage: 2, method: "arbitraryMethod", arguments: nil).get().required)
    XCTAssertEqual(stages, [1, 2])
    for edit: (inout VaultWalletContextCheckResult) -> Void in [
      { $0.reserved = 1 }, { $0.required = 2 }, { $0.kind = 1 }, { $0.generation = 1 },
      { $0.status = 15 }, { $0.status = 999 }
    ] {
      result = VaultWalletContextCheckResult(status: 0, required: 0, kind: 0, reserved: 0, generation: 0)
      edit(&result)
      if case .success = snapshot.contextCheck(stage: 1, method: "anything", arguments: nil) {
        XCTFail("Malformed ABI response must not authorize a call")
      }
    }
  }

  func testSnapshotPublishesBeforeOutboundEventAndSecretReplyWithoutRecursion() {
    let messenger = WordDisplayTestMessenger()
    var trace: [String] = []
    var channel: IOSCredentialChannel!
    messenger.sent = { trace.append($0.method) }
    channel = IOSCredentialChannel(messenger: messenger, publishSessionState: {
      channel.invoke("sessionState", fields: ["version": 1]) { _ in }
    }, handler: { _, _, _, reply in reply(["version": 1]) }, didDetach: {})
    XCTAssertTrue(channel.invoke("privacyCover", fields: ["version": 1]) { _ in })
    XCTAssertEqual(trace, ["sessionState", "privacyCover"])
    trace.removeAll()
    messenger.handler?(codec.encode(FlutterMethodCall(methodName: "fixture", arguments: ["version": 1]))) { _ in trace.append("reply") }
    XCTAssertEqual(trace, ["sessionState", "reply"])
    channel.detach()
  }

  func testExtraWordSubmitAloneAdmits256ByteInputBeforeOwnerValidation() throws {
    for (method, count, accepted) in [("extraWord.submit", 256, true),
                                     ("extraWord.submit", 257, false),
                                     ("extraWord.begin", 65, false),
                                     ("verify", 65, false)] {
      let packet = try XCTUnwrap(IOSCredentialWirePacket(codec.encode(
        FlutterMethodCall(methodName: method, arguments: ["version": 1,
          "id": String(repeating: "a", count: 64),
          "token": FlutterStandardTypedData(bytes: Data(repeating: 1, count: 32)),
          "primary": FlutterStandardTypedData(bytes: Data(repeating: 65, count: count)),
          "confirmation": FlutterStandardTypedData(bytes: Data(repeating: 66, count: count))]))))
      defer { packet.finish() }
      XCTAssertEqual(packet.methodCall() != nil, accepted)
    }
    XCTAssertEqual(IOSCredentialWirePacket.maximumBytes, 4096)
  }

  func testStandardCodecIntegersAreUnalignedAndBooleansAreNotIntegers() throws {
    let fields: [String: Any] = ["version": 1, "coverEpoch": Int64.max, "selectionEpoch": 2, "state": "locked"]
    let packet = try XCTUnwrap(IOSCredentialWirePacket(codec.encode(FlutterMethodCall(methodName: "privacyReady", arguments: fields))))
    let (method, decoded) = try XCTUnwrap(packet.methodCall())
    XCTAssertEqual(method, "privacyReady")
    guard case .integer(Int64.max)? = decoded["coverEpoch"] else { return XCTFail("Exact int64 required") }
    let bad = try XCTUnwrap(IOSCredentialWirePacket(codec.encode(FlutterMethodCall(methodName: "privacyReady",
      arguments: ["version": true, "coverEpoch": 1, "selectionEpoch": 1, "state": "locked"]))))
    guard case .boolean(true)? = try XCTUnwrap(bad.methodCall()).1["version"] else { return XCTFail("Boolean must retain its type") }
  }

  func testInputIsBorrowedOnlyThenAdoptedByIndependentNativeOwner() throws {
    let bytes = codec.encode(FlutterMethodCall(methodName: "verify", arguments: [
      "primary": FlutterStandardTypedData(bytes: Data(repeating: 0x30, count: 6))]))
    var owned: IOSWalletPIN?
    do {
      let packet = try XCTUnwrap(IOSCredentialWirePacket(bytes))
      let decoded = try XCTUnwrap(packet.methodCall()).1
      XCTAssertNil(packet.string(decoded["primary"], maximum: 64))
      owned = packet.withInput(decoded["primary"]) { IOSWalletPIN.adoptingASCII($0, method: .pin) }
    }
    let pin = try XCTUnwrap(owned)
    XCTAssertTrue(pin.isComplete)
    XCTAssertTrue(pin.withBytes { $0.allSatisfy { $0 == 0x30 } })
    pin.erase()
    XCTAssertEqual(pin.length, 0)
  }

  func testFinishedPacketCannotExtendItsBorrowThroughRetention() throws {
    let bytes = codec.encode(FlutterMethodCall(methodName: "verify", arguments: [
      "primary": FlutterStandardTypedData(bytes: Data(repeating: 0x30, count: 6))]))
    let packet = try XCTUnwrap(IOSCredentialWirePacket(bytes))
    let fields = try XCTUnwrap(packet.methodCall()).1
    XCTAssertNotNil(packet.withInput(fields["primary"]) { $0.count })
    packet.finish(); packet.finish()
    XCTAssertNil(packet.withInput(fields["primary"]) { $0.count })
    XCTAssertNil(packet.methodCall())
  }

  func testBoundsMalformedPacketsAndErrorEnvelopesFailClosed() {
    XCTAssertNil(IOSCredentialWirePacket(Data(repeating: 0, count: 4097)))
    XCTAssertNil(IOSCredentialWirePacket(nil))
    XCTAssertNil(IOSCredentialWirePacket(Data()))
    for malformed in [Data([7]), Data([7, 255, 255, 255, 255, 127]), Data([13, 17]), Data([6])] {
      XCTAssertNil(IOSCredentialWirePacket(malformed)?.methodCall())
    }
    XCTAssertNil(IOSCredentialWirePacket(codec.encodeErrorEnvelope(FlutterError(code: "fixed", message: nil, details: nil)))?.successMap())
    XCTAssertNil(IOSCredentialWirePacket(codec.encode(FlutterMethodCall(methodName: "verify", arguments: [
      "primary": FlutterStandardTypedData(bytes: Data(repeating: 0x31, count: 65))])))?.methodCall())
  }

  func testNativeAdoptionRejectsWrongPINAlphabetAndPasswordRulesWithoutRepair() {
    for bytes in [Data([0, 1, 2, 3, 4, 5]), Data(repeating: 0x30, count: 5)] {
      XCTAssertNil(bytes.withUnsafeBytes { IOSWalletPIN.adoptingASCII($0.bindMemory(to: UInt8.self), method: .pin) })
    }
    for bytes in [Data(repeating: 0x41, count: 8), Data(repeating: 0x31, count: 65)] {
      XCTAssertNil(bytes.withUnsafeBytes { IOSWalletPIN.adoptingASCII($0.bindMemory(to: UInt8.self), method: .password) })
    }
  }

  func testCanonicalFixtureChallengeSubmissionAndTerminalRoundTrip() throws {
    let fixture = try fixture()
    let valid = try XCTUnwrap(fixture["validSteps"] as? [[String: Any]])
    let h = OperationHarness()
    try h.start()
    var actual = try XCTUnwrap(h.replies.last)
    var expected = valid[0]
    let token = try XCTUnwrap(actual.removeValue(forKey: "token") as? FlutterStandardTypedData)
    expected.removeValue(forKey: "token")
    XCTAssertTrue(NSDictionary(dictionary: actual).isEqual(to: expected))
    XCTAssertEqual(token.data.count, 32)
    XCTAssertTrue(token.data.contains { $0 != 0 })
    var verify = try XCTUnwrap(fixture["verify"] as? [String: Any])
    verify["token"] = token
    verify["primary"] = FlutterStandardTypedData(bytes: Data(try XCTUnwrap(verify["primary"] as? [UInt8])))
    try h.call("verify", verify)
    XCTAssertEqual(h.comparisons, 1)
    h.owner.complete(id: h.id, value: nil)
    XCTAssertTrue(NSDictionary(dictionary: try XCTUnwrap(h.replies.last)).isEqual(to: valid[3]))
    XCTAssertEqual(h.settled, 1)
  }

  func testOneTokenCannotCompareTwiceAndOldTokenCannotSubmitToSuccessor() throws {
    let h = OperationHarness()
    try h.start()
    let old = try h.packet()
    try h.call("verify", old)
    XCTAssertEqual(h.comparisons, 1)
    try h.call("verify", old)
    XCTAssertEqual(h.replies.last?["code"] as? String, "staleOperation")
    XCTAssertEqual(h.comparisons, 1)
    h.prompt.replace(purpose: .unlock, feedback: .mismatch, completion: h.receive)
    try h.call("verify", old)
    XCTAssertEqual(h.replies.last?["code"] as? String, "staleOperation")
    XCTAssertEqual(h.comparisons, 1)
  }

  func testCredentialTransportErasesItsCopyWhileTheChallengeStaysActive() throws {
    let h = OperationHarness()
    let wipes = try observedWipes {
      try autoreleasepool {
        try h.start()
        let transport = try XCTUnwrap(h.replies.last?["token"] as? FlutterStandardTypedData)
        h.replies.removeAll()
        XCTAssertEqual(transport.data.count, 32)
        XCTAssertTrue(transport.data.contains { $0 != 0 })
      }
    }
    XCTAssertTrue(h.owner.hasPrivateWork)
    XCTAssertTrue(wipes.contains(32))
  }

  func testWrongOperationAndTokenDoNotCancelOrCompareTheCurrentOwner() throws {
    let h = OperationHarness()
    try h.start()
    var fields = try h.packet()
    fields["operation"] = String(repeating: "2", count: 64)
    try h.call("verify", fields)
    fields = try h.packet()
    fields["token"] = FlutterStandardTypedData(bytes: Data(repeating: 3, count: 32))
    try h.call("verify", fields)
    XCTAssertEqual(h.comparisons, 0)
    XCTAssertEqual(h.cancellations, 0)
    XCTAssertTrue(h.owner.hasPrivateWork)
  }

  func testExtraFieldsBooleanVersionAndListTokenNeverCompare() throws {
    for change in ["extra", "version", "token"] {
      let h = OperationHarness()
      try h.start()
      var fields = try h.packet()
      if change == "extra" { fields["extra"] = 1 }
      if change == "version" { fields["version"] = true }
      if change == "token" { fields["token"] = [UInt8](repeating: 1, count: 32) }
      try h.call("verify", fields)
      XCTAssertEqual(h.comparisons, 0)
      XCTAssertEqual(h.replies.last?["next"] as? String, "failed")
    }
  }

  func testWrongCommitPhaseAndStoredMethodNeverReachComparison() throws {
    for wrong in ["phase", "method"] {
      let h = OperationHarness()
      try h.start()
      var fields = try h.packet()
      if wrong == "method" {
        fields["method"] = "password"
        fields["primary"] = FlutterStandardTypedData(bytes: Data("PublicFixture1!".utf8))
      }
      try h.call(wrong == "phase" ? "commit" : "verify", fields)
      XCTAssertEqual(h.comparisons, 0)
      XCTAssertEqual(h.cancellations, 1)
    }
  }

  func testStandaloneMethodChoiceDoesNotRenewTokenOrRequireANativeAction() throws {
    let h = OperationHarness()
    try h.start(allowsMethodSelection: true)
    var fields = try h.packet()
    fields["method"] = "password"
    fields["primary"] = FlutterStandardTypedData(bytes: Data("PublicFixture1!".utf8))
    try h.call("verify", fields)
    XCTAssertEqual(h.comparisons, 1)
    XCTAssertEqual(h.lastMethod, .password)
  }

  func testCombinedPasswordMismatchErasesInputAndReturnsFreshChallengeWithoutAttempt() throws {
    let h = OperationHarness()
    try h.start(purpose: .set, method: .password)
    let first = try XCTUnwrap(h.replies.last?["token"] as? FlutterStandardTypedData)
    var fields = try h.packet()
    fields["primary"] = FlutterStandardTypedData(bytes: Data("PublicFixture1!".utf8))
    fields["confirmation"] = FlutterStandardTypedData(bytes: Data("OtherFixture2!".utf8))
    try h.call("commit", fields)
    XCTAssertEqual(h.comparisons, 0)
    XCTAssertEqual(h.replies.last?["feedback"] as? String, "confirmationMismatch")
    XCTAssertNotEqual((h.replies.last?["token"] as? FlutterStandardTypedData)?.data, first.data)
  }

  func testEarlyRetryKeepsOriginalNativeDelayWithoutATimerOrRenewal() throws {
    let h = OperationHarness()
    try h.start(feedback: .delayed(milliseconds: 1_000))
    h.clock = 100.5
    try h.call("verify", h.packet())
    XCTAssertEqual(h.comparisons, 0)
    XCTAssertEqual(h.replies.last?["remainingDelayMs"] as? Int, 500)
    h.clock = 101
    try h.call("verify", h.packet())
    XCTAssertEqual(h.comparisons, 1)
  }

  func testCoveredSubmitDiscardsInputAndReturnsFreshChallengeWithoutRenewingDelay() throws {
    let h = OperationHarness()
    try h.start(feedback: .delayed(milliseconds: 1000))
    let old = try h.packet()
    h.clock = 100.4
    h.owner.suspend()
    h.safe = false
    try h.call("verify", old)
    XCTAssertEqual(h.replies.count, 1)
    XCTAssertEqual(h.comparisons, 0)
    XCTAssertEqual(h.cancellations, 0)
    h.clock = 100.5
    h.safe = true
    h.owner.resume()
    XCTAssertEqual(h.replies.last?["remainingDelayMs"] as? Int, 500)
    let fresh = try h.packet()
    h.clock = 101
    try h.call("verify", old)
    XCTAssertEqual(h.comparisons, 0)
    try h.call("verify", fresh)
    XCTAssertEqual(h.comparisons, 1)
  }

  func testCaptureDuringCoveredSubmitCannotResumeCredential() throws {
    let h = OperationHarness()
    try h.start()
    h.owner.suspend()
    h.safe = false
    try h.call("verify", h.packet())
    h.owner.revoke(reason: "capture")
    let count = h.replies.count
    h.safe = true
    h.owner.resume()
    XCTAssertEqual(h.replies.count, count)
    XCTAssertEqual(h.comparisons, 0)
    XCTAssertEqual(h.revocations, ["capture"])
  }

  func testTemporaryInactiveDoesNotRevokeAnUnusedToken() throws {
    let h = OperationHarness()
    try h.start()
    let fields = try h.packet()
    h.safe = false
    h.safe = true
    try h.call("verify", fields)
    XCTAssertEqual(h.comparisons, 1)
    XCTAssertEqual(h.cancellations, 0)
  }

  func testCaptureRevokeFencesTokenImmediatelyAndWaitsForActualWorkerSettlement() throws {
    let h = OperationHarness()
    h.completeCancellation = false
    try h.start()
    try h.call("verify", h.packet())
    h.owner.revoke(reason: "capture")
    XCTAssertEqual(h.revocations, ["capture"])
    XCTAssertTrue(h.owner.hasPrivateWork)
    try h.call("revoke", ["version": 1, "operation": h.id])
    XCTAssertTrue(h.owner.hasPrivateWork)
    h.owner.complete(id: h.id, value: ["status": "changed"])
    XCTAssertFalse(h.owner.hasPrivateWork)
    XCTAssertEqual((h.replies.last?["result"] as? [String: Any])?["outcome"] as? String, "completed")
    XCTAssertEqual(h.settled, 1)
  }

  func testTerminalResultRemainsObservableWhenListenerAttachesAfterSettlement() throws {
    let h = OperationHarness()
    try h.start()
    h.prompt.noteBiometricEnrollmentRetired()
    h.prompt.settle()
    h.owner.complete(id: h.id, value: nil)
    try h.call("revoke", ["version": 1, "operation": h.id])
    XCTAssertEqual((h.replies.last?["result"] as? [String: Any])?["biometricEnrollmentRetired"] as? Bool, true)
    XCTAssertEqual(h.settled, 1)
  }

  func testParentCancellationNotifiesPeerBeforeSynchronousPurposeSettlement() throws {
    let h = OperationHarness()
    try h.start()
    h.prompt.interrupt(.cancelled)
    XCTAssertEqual(h.events, ["revoked", "cancel"],
      "The peer must learn to join before the parent can synchronously settle")
    XCTAssertNil(h.owner.operationID)
    guard h.cancellationReasons.count == 1 else {
      XCTFail("The exact parent must receive one cancellation"); return
    }
    XCTAssertNil(h.cancellationReasons[0])
    try h.call("revoke", ["version": 1, "operation": h.id])
    XCTAssertEqual((h.replies.last?["result"] as? [String: Any])?["outcome"] as? String, "cancelled")
    XCTAssertEqual(h.settled, 1)
  }

  func testDeliberateParentCancellationPreservesCauseAndStillAllowsExactLifecycleNotification() throws {
    let h = OperationHarness()
    h.completeCancellation = false
    try h.start()
    let unused = try h.packet()
    h.prompt.interrupt(.cancelled)
    XCTAssertTrue(h.owner.isRevoked)
    XCTAssertEqual(h.revocations, ["selectionReplaced"])
    guard h.cancellationReasons.count == 1 else {
      XCTFail("The exact parent must receive one cancellation"); return
    }
    XCTAssertNil(h.cancellationReasons[0], "Deliberate cancellation is not selection replacement")
    h.owner.revoke(reason: "background")
    h.owner.revoke(reason: "lock")
    XCTAssertEqual(h.revocations, ["selectionReplaced"])
    XCTAssertEqual(h.cancellations, 1)
    try h.call("verify", unused)
    XCTAssertEqual(h.comparisons, 0)
    try h.call("revoke", ["version": 1, "operation": h.id])
    XCTAssertEqual(h.owner.operationID, h.id, "The exact child still waits for actual cleanup")
    h.owner.complete(id: h.id, value: ["status": "cancelled"])
    XCTAssertNil(h.owner.operationID)
    XCTAssertEqual((h.replies.last?["result"] as? [String: Any])?["outcome"] as? String, "cancelled")
    XCTAssertEqual(h.settled, 1)
  }

  func testParentPromptInterruptionStillPublishesExactRevocationBeforeCleanupSettles() throws {
    let h = OperationHarness()
    h.completeCancellation = false
    try h.start()
    let unused = try h.packet()
    h.prompt.interrupt(.recoveryInterrupted)
    XCTAssertTrue(h.owner.isRevoked)
    XCTAssertEqual(h.revocations, ["selectionReplaced"])
    h.owner.revoke(reason: "background")
    h.owner.revoke(reason: "lock")
    XCTAssertEqual(h.revocations, ["selectionReplaced"])
    XCTAssertEqual(h.cancellations, 1, "The exact parent cancellation is idempotent")
    try h.call("verify", unused)
    XCTAssertEqual(h.comparisons, 0)
    try h.call("revoke", ["version": 1, "operation": h.id])
    XCTAssertEqual(h.owner.operationID, h.id, "Revocation joins actual cleanup")
    h.owner.complete(id: h.id, value: ["phase": "failed", "code": "vault_recovery_interrupted"])
    XCTAssertNil(h.owner.operationID)
    XCTAssertEqual(h.replies.last?["next"] as? String, "done")
    XCTAssertEqual(((h.replies.last?["result"] as? [String: Any])?["value"] as? [String: Any])?["code"] as? String,
      "vault_recovery_interrupted")
    XCTAssertEqual(h.settled, 1)
  }

  func testPreAdmissionPurposeErrorPreservesCodeAndFixedDetailsOnlyOnStart() throws {
    let h = OperationHarness()
    var first: Any?
    XCTAssertTrue(h.owner.begin(id: h.id, current: { true }, cancel: { _, _ in false }, reply: { first = $0 }))
    let original = FlutterError(code: "vault_custody_missing", message: nil, details: ["protectedReadReason": "missing"])
    h.owner.complete(id: h.id, value: original)
    XCTAssertEqual((first as? FlutterError)?.code, original.code)
    XCTAssertTrue(NSDictionary(dictionary: try XCTUnwrap((first as? FlutterError)?.details as? [String: Any]))
      .isEqual(to: ["protectedReadReason": "missing"]))
    try h.call("revoke", ["version": 1, "operation": h.id])
    XCTAssertEqual(h.replies.last?["next"] as? String, "failed")
  }

  func testPostAdmissionFailureHasOnlyTheClosedCode() throws {
    let h = OperationHarness()
    try h.start()
    try h.call("verify", h.packet())
    h.owner.complete(id: h.id, value: FlutterError(code: "vault_storage", message: nil,
      details: ["protectedReadReason": "missing"]))
    XCTAssertEqual(Set(try XCTUnwrap(h.replies.last).keys), ["version", "operation", "next", "code"])
    XCTAssertEqual(h.replies.last?["code"] as? String, "cleanupUncertain")
  }

  func testAdmittedCredentialPreservesOnlyExactCustodyFaults() throws {
    for (native, expected) in [
      ("vault_custody_missing", "custodyMissing"),
      ("vault_custody_corrupt", "custodyCorrupt"),
      ("vault_corrupt", "unavailable"),
      ("vault_custody_corrupt_extra", "unavailable"),
    ] {
      let error = FlutterError(code: native, message: "Provider text", details: ["ignored": true])
      let purpose: [String: Any] = [
        "phase": "error", "result": ["code": String(native.dropFirst("vault_".count))],
      ]
      for value in [error, purpose] as [Any] {
        let h = OperationHarness()
        try h.start()
        try h.call("verify", h.packet())
        h.owner.complete(id: h.id, value: value)
        let terminal = try XCTUnwrap(h.replies.last)
        XCTAssertEqual(Set(terminal.keys), ["version", "operation", "next", "code"])
        XCTAssertEqual(terminal["operation"] as? String, h.id)
        XCTAssertEqual(terminal["next"] as? String, "failed")
        XCTAssertEqual(terminal["code"] as? String, expected, native)
        XCTAssertEqual(h.settled, 1)
      }
    }
  }

  func testInactiveWorkerSuccessorWaitsForResumeWithoutRenewingNativeDelay() throws {
    let h = OperationHarness()
    try h.start()
    try h.call("verify", h.packet())
    h.safe = false
    h.prompt.replace(purpose: .unlock, feedback: .delayed(milliseconds: 1000), completion: h.receive)
    XCTAssertEqual(h.replies.count, 1)
    h.clock = 100.7
    h.safe = true
    h.owner.resume()
    XCTAssertEqual(h.replies.last?["next"] as? String, "needCredential")
    XCTAssertEqual(h.replies.last?["remainingDelayMs"] as? Int, 300)
    XCTAssertEqual(h.cancellations, 0)
    h.clock = 101.1
    try h.call("verify", h.packet())
    XCTAssertEqual(h.comparisons, 2)
  }

  func testOversizedTerminalCannotEscapeThroughGeneralStartReply() throws {
    let h = OperationHarness()
    try h.start()
    try h.call("verify", h.packet())
    h.owner.complete(id: h.id, value: ["payload": Data(repeating: 1, count: 4096)])
    XCTAssertEqual(h.replies.last?["next"] as? String, "failed")
    XCTAssertEqual(h.replies.last?["code"] as? String, "unavailable")
    XCTAssertFalse(h.owner.hasPrivateWork)
  }

  private func fixture() throws -> [String: Any] {
    let bundle = Bundle(for: CredentialChannelTests.self)
    let url = try XCTUnwrap(bundle.url(forResource: "credential_operation_v1", withExtension: "json"))
    return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
  }
}

@MainActor
final class WordDisplayTests: XCTestCase {
  private let codec = FlutterStandardMethodCodec.sharedInstance()
  private let request = IOSWordDisplayRequest(id: String(repeating: "a", count: 64), generation: nil, revision: nil)

  func testExactPurposeSchemaRejectsExtraFieldsWrongTypesAndOversizeBeforeDecode() throws {
    func parse(_ method: String, _ fields: [String: Any]) -> IOSWordDisplayRequest? {
      guard let packet = IOSCredentialWirePacket(codec.encode(FlutterMethodCall(methodName: method, arguments: fields))),
            let (name, fields) = packet.methodCall() else { return nil }
      return IOSWordDisplayRequest.parse(name, fields: fields, packet: packet)
    }
    XCTAssertEqual(parse("wordDisplay.phrase.consume", request.fields), request)
    let setup = IOSWordDisplayRequest(id: request.id, generation: Int64.max, revision: Int64.max)
    XCTAssertEqual(parse("wordDisplay.setup.awaitTerminal", setup.fields), setup)
    for fields in [["version": true], ["version": 1.0], ["id": "wrong"], ["generation": 1], ["words": []]] as [[String: Any]] {
      XCTAssertNil(parse("wordDisplay.phrase.consume", request.fields.merging(fields) { _, new in new }))
    }
    for fields in [["generation": true], ["revision": 0], ["revision": -1], ["revision": 1.0]] as [[String: Any]] {
      XCTAssertNil(parse("wordDisplay.setup.consume", setup.fields.merging(fields) { _, new in new }))
    }
    XCTAssertNil(parse("wordDisplay.phrase.unknown", request.fields))
    XCTAssertNil(IOSCredentialWirePacket(Data(repeating: 0, count: 4097)))
  }

  func testIndependentTransportCopySurvivesFullOwnedAllocationWipe() throws {
    let dictionary = try IOSRecoveryDictionary.load()
    let packet = try IOSWordDisplayPacket(request: request, dictionary: dictionary, index: { _ in 0 })
    var erased = 0
    packet.afterErase = { bytes in
      XCTAssertEqual(bytes.count, 4096); XCTAssertTrue(bytes.allSatisfy { $0 == 0 }); erased += 1
    }
    let transport = try XCTUnwrap(packet.transportCopy())
    XCTAssertLessThanOrEqual(transport.count, 4096)
    packet.close(); packet.close()
    XCTAssertEqual(erased, 1)
    XCTAssertNil(packet.transportCopy())
    // Inspect only sanitized structure; retain no ordered fixture word list.
    var decoded = try XCTUnwrap(codec.decodeEnvelope(transport) as? [String: Any])
    XCTAssertEqual(decoded["status"] as? String, "words")
    XCTAssertEqual((decoded["words"] as? [String])?.count, 24)
    decoded.removeAll()
  }

  func testLastTransportReleaseErasesTheBridgedWordAndQuizBytes() throws {
    let quiz = IOSWordDisplayRequest(id: request.id, generation: 7, revision: 10, round: 1)
    var dictionary = Array(repeating: "fixture", count: 2048)
    for (index, word) in ["fixture", "sample", "canary", "public", "marker"].enumerated() {
      dictionary[index] = word
    }
    for frame in [request, quiz] {
      let packet = try IOSWordDisplayPacket(request: frame, dictionary: dictionary,
        triesLeft: frame.round == nil ? nil : 3, index: { $0 })
      let count = packet.count
      var address: UInt?
      var erasures = 0
      packet.afterTransportErase = { bytes in
        XCTAssertTrue(UInt(bitPattern: bytes.baseAddress) == address)
        XCTAssertEqual(bytes.count, count)
        XCTAssertTrue(bytes.allSatisfy { $0 == 0 })
        erasures += 1
      }
      try autoreleasepool {
        var data = packet.transportCopy()
        let retained = try XCTUnwrap(data) as NSData
        address = UInt(bitPattern: retained.bytes)
        data = nil
        packet.close()
        XCTAssertEqual(retained.length, count)
        XCTAssertEqual(erasures, 0)
        withExtendedLifetime(retained) {
          let bytes = UnsafeRawBufferPointer(start: retained.bytes, count: retained.length)
          XCTAssertTrue(bytes.contains { $0 != 0 })
        }
      }
      XCTAssertEqual(erasures, 1)
    }
  }

  func testPartialEncodeFailureWipesAll4096Bytes() throws {
    var checks = 0
    IOSWordDisplayPacket.testAfterErase = { bytes in
      XCTAssertEqual(bytes.count, 4096); XCTAssertTrue(bytes.allSatisfy { $0 == 0 }); checks += 1
    }
    defer { IOSWordDisplayPacket.testAfterErase = nil }
    let dictionary = try IOSRecoveryDictionary.load()
    XCTAssertThrowsError(try IOSWordDisplayPacket(request: request, dictionary: dictionary,
      index: { $0 == 23 ? nil : 0 }))
    XCTAssertEqual(checks, 1)
  }

  func testChannelCopyOutlivesReplyCallbackAndDetachWipesLatePacket() throws {
    let dictionary = try IOSRecoveryDictionary.load()
    for detach in [false, true] {
      let messenger = WordDisplayTestMessenger()
      var finish: ((Any?) -> Void)?
      let channel = IOSCredentialChannel(messenger: messenger, publishSessionState: { true }, handler: { _, _, _, reply in finish = reply }, didDetach: {})
      var transport: Data?, replied = false
      messenger.handler?(codec.encode(FlutterMethodCall(methodName: "wordDisplay.phrase.consume", arguments: request.fields))) {
        transport = $0; replied = true
      }
      if detach { channel.detach() }
      let packet = try IOSWordDisplayPacket(request: request, dictionary: dictionary, index: { _ in 0 })
      var publications = 0
      packet.didPublish = { publications += 1 }
      var wiped = false
      packet.afterErase = { wiped = $0.count == 4096 && $0.allSatisfy { $0 == 0 } }
      finish?(packet); finish = nil
      XCTAssertTrue(wiped); XCTAssertTrue(replied)
      XCTAssertEqual(publications, detach ? 0 : 1)
      if detach { XCTAssertNil(transport) }
      else {
        var value = try XCTUnwrap(codec.decodeEnvelope(try XCTUnwrap(transport)) as? [String: Any])
        XCTAssertEqual((value["words"] as? [String])?.count, 24)
        value.removeAll()
      }
      channel.detach()
    }
  }

  func testSnapshotFailureErasesWordPacketBeforeFailureReply() throws {
    let messenger = WordDisplayTestMessenger()
    var finish: ((Any?) -> Void)?
    let channel = IOSCredentialChannel(messenger: messenger, publishSessionState: { false },
      handler: { _, _, _, reply in finish = reply }, didDetach: {})
    var wiped = false
    var received: [String: Any]?
    messenger.handler?(codec.encode(FlutterMethodCall(methodName: "wordDisplay.phrase.consume", arguments: request.fields))) { bytes in
      XCTAssertTrue(wiped, "Erase precedes any failed delivery")
      received = bytes.flatMap { self.codec.decodeEnvelope($0) as? [String: Any] }
    }
    let packet = try IOSWordDisplayPacket(request: request,
      dictionary: IOSRecoveryDictionary.load(), index: { _ in 0 })
    packet.didPublish = { XCTFail("A refused word packet was not published") }
    packet.afterErase = { wiped = $0.allSatisfy { $0 == 0 } }
    finish?(packet)
    XCTAssertTrue(wiped)
    XCTAssertNil(packet.transportCopy())
    XCTAssertEqual(received?["code"] as? String, "cleanupUncertain")
    XCTAssertNil(received?["words"])
    channel.detach()
  }

  func testFailedOrCancelledPhraseReadNeverPublishesWords() throws {
    for cancelled in [false, true] {
      var finish: ((Result<IOSWordDisplayPacket, IOSVaultFailure>) -> Void)?
      let borrow = try XCTUnwrap(IOSWordDisplayBorrow(
        workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, request: request, safe: { nil },
        read: { finish = $0 }, cleanup: { _, done in done(true) }, settled: { _ in }))
      let messenger = WordDisplayTestMessenger()
      let channel = IOSCredentialChannel(messenger: messenger, publishSessionState: { true },
        handler: { method, _, _, reply in
          if method.hasSuffix(".consume") { borrow.consume(reply) } else { borrow.observe(reply) }
        }, didDetach: {})
      defer { borrow.cancel(); channel.detach() }
      messenger.handler?(codec.encode(FlutterMethodCall(
        methodName: "wordDisplay.phrase.awaitTerminal", arguments: request.fields))) { _ in }
      var response: [String: Any]?
      messenger.handler?(codec.encode(FlutterMethodCall(
        methodName: "wordDisplay.phrase.consume", arguments: request.fields))) {
        response = $0.flatMap { self.codec.decodeEnvelope($0) as? [String: Any] }
      }
      XCTAssertNil(response)
      if cancelled {
        borrow.cancel()
        let packet = try IOSWordDisplayPacket(request: request,
          dictionary: IOSRecoveryDictionary.load(), index: { _ in 0 })
        packet.didPublish = { XCTFail("A cancelled read cannot record a phrase view") }
        finish?(.success(packet))
        XCTAssertNil(packet.transportCopy())
      } else { finish?(.failure(.unavailable)) }
      XCTAssertEqual(response?["status"] as? String, "failed")
      XCTAssertNil(response?["words"])
    }
  }

  func testObserverDoesNotReadOrBlockChannelAndConsumeIsOneUse() throws {
    let dictionary = try IOSRecoveryDictionary.load()
    var reads = 0, ended = 0
    let borrow = try XCTUnwrap(IOSWordDisplayBorrow(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, request: request, safe: { nil }, read: { completion in
      reads += 1
      completion(Result { try IOSWordDisplayPacket(request: self.request, dictionary: dictionary, index: { _ in 0 }) }
        .mapError { _ in .native })
    }, cleanup: { _, done in done(true) }, settled: { _ in }))
    defer { borrow.cancel() }
    var rejected: Any?
    borrow.consume { rejected = $0 }
    XCTAssertEqual((rejected as? [String: Any])?["code"] as? String, "staleRead")
    borrow.observe { _ in ended += 1 }
    XCTAssertEqual(reads, 0)
    // Unrelated credential work can settle while this reply is parked.
    let credentials = IOSCredentialOperationOwner(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, safe: { true }, selectedSession: { nil }, sendRevoked: { _, _ in })
    var credentialDone = false
    XCTAssertTrue(credentials.begin(id: String(repeating: "b", count: 64), current: { true }, cancel: { _, _ in false }) { _ in credentialDone = true })
    credentials.complete(id: String(repeating: "b", count: 64), value: nil)
    XCTAssertTrue(credentialDone)
    borrow.consume { value in
      XCTAssertNotNil(value as? IOSWordDisplayPacket)
      (value as? IOSWordDisplayPacket)?.close()
    }
    borrow.consume { rejected = $0 }
    XCTAssertEqual(reads, 1); XCTAssertEqual(ended, 0)
    XCTAssertEqual((rejected as? [String: Any])?["code"] as? String, "staleRead")
    borrow.cancel(); XCTAssertEqual(ended, 1)
  }

  func testLateReadIsWipedAfterNativeInterruptionAndTerminalWaitsForDrain() throws {
    let dictionary = try IOSRecoveryDictionary.load()
    var deliver: ((Result<IOSWordDisplayPacket, IOSVaultFailure>) -> Void)?
    var drain: ((Bool) -> Void)?
    var terminal: [String: Any]?, result: [String: Any]?
    let borrow = try XCTUnwrap(IOSWordDisplayBorrow(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, request: request, safe: { nil },
      read: { deliver = $0 }, cleanup: { _, done in drain = done }, settled: { _ in }))
    borrow.observe { terminal = $0 as? [String: Any] }
    borrow.consume { result = $0 as? [String: Any] }
    borrow.end("exposure"); borrow.end("interrupted")
    XCTAssertNil(terminal)
    let packet = try IOSWordDisplayPacket(request: request, dictionary: dictionary, index: { _ in 0 })
    var wiped = false
    packet.afterErase = { wiped = $0.allSatisfy { $0 == 0 } }
    deliver?(.success(packet)); deliver = nil
    XCTAssertTrue(wiped)
    XCTAssertEqual(result?["code"] as? String, "staleRead")
    drain?(true); drain = nil
    XCTAssertEqual(terminal?["reason"] as? String, "exposure")
    XCTAssertEqual(terminal?["cleanup"] as? String, "settled")
  }

  func testRustWordRetirementWaitsForLatePacketErasureAndUnknownEndReceipt() throws {
    for failEnd in [false, true] {
      let work = IOSTestPrivateWork(), effects = IOSPrivateWorkEffects { _ in work }
      var deliver: ((Result<IOSWordDisplayPacket, IOSVaultFailure>) -> Void)?
      var drain: ((Bool) -> Void)?
      var terminal: [String: Any]?
      let borrow = try XCTUnwrap(IOSWordDisplayBorrow(workEffects: effects, request: request, safe: { nil },
        read: { deliver = $0 }, cleanup: { _, done in drain = done }, settled: { _ in }))
      borrow.observe { terminal = $0 as? [String: Any] }
      borrow.consume { XCTAssertNil($0 as? IOSWordDisplayPacket) }
      let ticket = try XCTUnwrap(work.pending.first)
      work.failEnd = failEnd; work.retirements[ticket] = .inactive
      effects.applyRetirements()
      drain?(true); drain = nil
      XCTAssertEqual(work.pending, [ticket]); XCTAssertNil(terminal)
      let packet = try IOSWordDisplayPacket(request: request, dictionary: IOSRecoveryDictionary.load(), index: { _ in 0 })
      var wiped = false
      packet.afterErase = { wiped = $0.allSatisfy { $0 == 0 } }
      deliver?(.success(packet)); deliver = nil
      XCTAssertTrue(wiped); XCTAssertTrue(work.pending.isEmpty)
      XCTAssertEqual(terminal?["cleanup"] as? String, failEnd ? "uncertain" : "settled")
    }
  }

  func testDuplicateObserverAndProcessWideReplacementStayFencedUntilDrain() throws {
    var drain: ((Bool) -> Void)?
    let first = try XCTUnwrap(IOSWordDisplayBorrow(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, request: request, safe: { nil }, read: { _ in XCTFail() },
      cleanup: { _, done in drain = done }, settled: { _ in }))
    var repeated: Any?
    first.observe { _ in }; first.observe { repeated = $0 }
    XCTAssertEqual((repeated as? [String: Any])?["code"] as? String, "busy")
    first.cancel()
    XCTAssertNil(IOSWordDisplayBorrow(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, request: request, safe: { nil }, read: { _ in XCTFail() },
      cleanup: { _, done in done(true) }, settled: { _ in }))
    drain?(true); drain = nil
    let next = try XCTUnwrap(IOSWordDisplayBorrow(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, request: request, safe: { nil }, read: { _ in XCTFail() },
      cleanup: { _, done in done(true) }, settled: { _ in }))
    next.cancel()
  }

  func testCleanupUncertaintyRetainsExposureCauseAndDoesNotAdmitReplacement() throws {
    var uncertain = false, terminal: [String: Any]?
    var releases = 0
    var borrow: IOSWordDisplayBorrow?
    defer { borrow = nil }
    let privacy = IOSAppPrivacyCover(
      safe: { borrow?.isOpen != true && !uncertain },
      facts: { 3 | 4 | (borrow?.isOpen == true ? 16 : 0) | (uncertain ? 32 : 0) },
      install: {}, release: { current, done in releases += 1; done(current()) }, send: { _ in })
    func ready() -> String? {
      guard let packet = IOSCredentialWirePacket(codec.encode(FlutterMethodCall(
        methodName: "privacyReady", arguments: privacy.fields))) else {
        XCTFail("Missing bounded Ready packet"); return nil
      }
      defer { packet.finish() }
      guard let (_, fields) = packet.methodCall() else {
        XCTFail("Malformed Ready packet"); return nil
      }
      var result: [String: Any]?
      privacy.ready(fields: fields, packet: packet) { result = $0 }
      return result?["status"] as? String
    }
    privacy.attach()
    borrow = try XCTUnwrap(IOSWordDisplayBorrow(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, request: request, safe: { nil }, read: { _ in XCTFail() },
      cleanup: { _, done in done(false) }, settled: { confirmed in
        uncertain = !confirmed
        privacy.observeWordSettlement()
      }))
    borrow?.observe {
      terminal = $0 as? [String: Any]
      XCTAssertTrue(uncertain, "Native cleanup fault must be latched before publishing its terminal")
      XCTAssertEqual(ready(), "unsafe", "A reentrant Ready cannot release unavailable guidance during uncertain W cleanup")
      XCTAssertTrue(privacy.requiresCover)
      XCTAssertFalse(privacy.publicGuidanceReleased)
      XCTAssertEqual(releases, 0)
    }
    borrow?.end("exposure")
    XCTAssertTrue(uncertain)
    XCTAssertEqual(terminal?["reason"] as? String, "exposure")
    XCTAssertEqual(terminal?["cleanup"] as? String, "uncertain")
    XCTAssertEqual(ready(), "unsafe")
    XCTAssertTrue(privacy.requiresCover)
    XCTAssertEqual(releases, 0)
    XCTAssertNil(IOSWordDisplayBorrow(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, request: request, safe: { nil }, read: { _ in XCTFail() },
      cleanup: { _, done in done(true) }, settled: { _ in }))
  }
}

@MainActor
final class QuizDisplayTests: XCTestCase {
  private let codec = FlutterStandardMethodCodec.sharedInstance()
  private let request = IOSWordDisplayRequest(id: String(repeating: "b", count: 64), generation: 7, revision: 10, round: 1)

  func testClosedQuizAndWordsAdvanceSchemasRetainBoundedInt64Identity() throws {
    func parse(_ name: String, _ value: [String: Any]) -> IOSWordDisplayRequest? {
      guard let packet = IOSCredentialWirePacket(codec.encode(FlutterMethodCall(methodName: name, arguments: value))) else { return nil }
      defer { packet.finish() }
      guard let (method, fields) = packet.methodCall() else { return nil }
      return IOSWordDisplayRequest.parseSetupDisplay(method, fields: fields, packet: packet)
    }
    XCTAssertEqual(parse("wordDisplay.setup.advance", request.fields), request)
    XCTAssertEqual(parse("quizDisplay.setup.choose", request.fields.merging(["slot": 5]) { _, new in new }), request)
    var words = request; words.round = nil
    XCTAssertEqual(parse("wordDisplay.setup.advance", words.fields), words)
    for patch in [["round": 0], ["round": 25], ["round": true], ["round": 1.0],
                  ["revision": 0], ["generation": true], ["choices": []], ["correctSlot": 1]] as [[String: Any]] {
      XCTAssertNil(parse("wordDisplay.setup.advance", request.fields.merging(patch) { _, new in new }))
    }
    XCTAssertNil(parse("quizDisplay.setup.choose", request.fields))
    XCTAssertNil(parse("quizDisplay.setup.consume", request.fields))
    XCTAssertNil(IOSCredentialWirePacket(Data(repeating: 0, count: 4097)))
  }

  func testFiveChoicePacketCopiesBeforeFullWipeAndContainsOnlyExactPublicFrame() throws {
    var dictionary = Array(repeating: "fixture", count: 2048)
    for (index, value) in ["fixture", "sample", "canary", "public", "marker"].enumerated() { dictionary[index] = value }
    let packet = try IOSWordDisplayPacket(request: request, dictionary: dictionary, triesLeft: 3, index: { $0 })
    var wiped = false
    packet.afterErase = { wiped = $0.count == 4096 && $0.allSatisfy { $0 == 0 } }
    let transport = try XCTUnwrap(packet.transportCopy())
    packet.close(); packet.close()
    XCTAssertTrue(wiped); XCTAssertNil(packet.transportCopy())
    XCTAssertLessThanOrEqual(transport.count, 4096)
    var value = try XCTUnwrap(codec.decodeEnvelope(transport) as? [String: Any])
    defer { value.removeAll() }
    XCTAssertEqual(Set(value.keys), ["version", "id", "generation", "revision", "round", "phase", "triesLeft", "status", "choices"])
    XCTAssertEqual(value["phase"] as? String, "quizReady")
    XCTAssertEqual(value["status"] as? String, "choices")
    XCTAssertEqual((value["choices"] as? [String])?.count, 5)
    XCTAssertEqual(value["triesLeft"] as? Int, 3)
    var rejectedErases = 0
    IOSWordDisplayPacket.testAfterErase = { bytes in
      XCTAssertEqual(bytes.count, 4096); XCTAssertTrue(bytes.allSatisfy { $0 == 0 }); rejectedErases += 1
    }
    defer { IOSWordDisplayPacket.testAfterErase = nil }
    XCTAssertThrowsError(try IOSWordDisplayPacket(request: request, dictionary: dictionary, triesLeft: 0, index: { $0 }))
    XCTAssertThrowsError(try IOSWordDisplayPacket(request: request, dictionary: dictionary, triesLeft: 3, index: { _ in 0 }))
    var firstReads = 0
    XCTAssertThrowsError(try IOSWordDisplayPacket(request: request, dictionary: dictionary, triesLeft: 3, index: { position in
      if position == 0 { firstReads += 1; if firstReads > 1 { return nil } }
      return position
    }))
    XCTAssertEqual(rejectedErases, 3)
    dictionary.removeAll()
  }

  func testAdvanceWaitsForActualReadDrainBeforeInstallingSuccessor() throws {
    var drain: ((Bool) -> Void)?, events: [String] = []
    let old = try XCTUnwrap(IOSWordDisplayBorrow(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, request: request, safe: { nil }, read: { _ in },
      cleanup: { _, done in drain = done }, settled: { _ in events.append("settled") }))
    old.observe { _ in events.append("observed") }
    old.end("continued") { confirmed in XCTAssertTrue(confirmed); events.append("advance") }
    XCTAssertTrue(events.isEmpty)
    XCTAssertNil(IOSWordDisplayBorrow(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, request: request, safe: { nil }, read: { _ in }, cleanup: { _, done in done(true) }, settled: { _ in }))
    drain?(true); drain = nil
    XCTAssertEqual(events, ["settled", "observed", "advance"])
    let next = try XCTUnwrap(IOSWordDisplayBorrow(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, request: request, safe: { nil }, read: { _ in }, cleanup: { _, done in done(true) }, settled: { _ in }))
    next.cancel()
  }
}

private final class WordDisplayTestMessenger: NSObject, FlutterBinaryMessenger {
  var handler: FlutterBinaryMessageHandler?
  var sent: ((FlutterMethodCall) -> Void)?
  func send(onChannel channel: String, message: Data?) { send(onChannel: channel, message: message, binaryReply: nil) }
  func send(onChannel channel: String, message: Data?, binaryReply callback: FlutterBinaryReply?) {
    let codec = FlutterStandardMethodCodec.sharedInstance()
    if let message { sent?(codec.decodeMethodCall(message)) }
    callback?(codec.encodeSuccessEnvelope(nil))
  }
  func setMessageHandlerOnChannel(_ channel: String, binaryMessageHandler handler: FlutterBinaryMessageHandler?) -> Int64 {
    self.handler = handler; return 1
  }
  func cleanUpConnection(_ connection: Int64) { handler = nil }
}

private final class OperationHarness {
  let id = String(repeating: "1", count: 64)
  var safe = true
  var clock: TimeInterval = 100
  var completeCancellation = true
  var comparisons = 0
  var cancellations = 0
  var cancellationReasons: [String?] = []
  var events: [String] = []
  var settled = 0
  var lastMethod: IOSWalletCredentialMethod?
  var revocations: [String] = []
  var replies: [[String: Any]] = []
  var prompt: IOSCredentialPrompt!
  lazy var owner = IOSCredentialOperationOwner(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, safe: { [unowned self] in safe },
    selectedSession: { "0200000000000000" }, now: { [unowned self] in clock },
    sendRevoked: { [unowned self] _, reason in
      events.append("revoked"); revocations.append(reason)
    })

  func start(purpose: IOSWalletPINPurpose = .unlock, method: IOSWalletCredentialMethod = .pin,
             feedback: IOSWalletPINFeedback = .none, allowsMethodSelection: Bool = false) throws {
    XCTAssertTrue(owner.begin(id: id, current: { true }, cancel: { [unowned self] _, reason in
      cancellations += 1
      cancellationReasons.append(reason)
      events.append("cancel")
      if completeCancellation { owner.complete(id: id, value: FlutterError(code: "vault_cancelled", message: nil, details: nil)) }
      return false
    }, reply: { [unowned self] value in if let value = value as? [String: Any] { replies.append(value) } }))
    prompt = IOSCredentialPrompt(purpose: purpose, feedback: feedback, credentialMethod: method,
      allowsMethodSelection: allowsMethodSelection, completion: receive)
    try owner.bind(prompt, current: { true }, settled: { [unowned self] in settled += 1 })
  }

  func receive(_ result: Result<IOSWalletPIN, IOSVaultFailure>) {
    if case .success(let input) = result { comparisons += 1; lastMethod = input.method; input.erase() }
  }

  func packet() throws -> [String: Any] {
    let challenge = try XCTUnwrap(replies.last(where: { $0["next"] as? String == "needCredential" }))
    return ["version": 1, "operation": id, "token": try XCTUnwrap(challenge["token"]),
      "method": challenge["method"]!, "primary": FlutterStandardTypedData(bytes: Data("012345".utf8)),
      "confirmation": NSNull()]
  }

  func call(_ method: String, _ fields: [String: Any]) throws {
    let packet = try XCTUnwrap(IOSCredentialWirePacket(FlutterStandardMethodCodec.sharedInstance().encode(
      FlutterMethodCall(methodName: method, arguments: fields))))
    defer { packet.finish() }
    guard let (_, parsed) = packet.methodCall() else {
      replies.append(IOSCredentialOperationOwner.failure(id, "invalidRequest")); return
    }
    owner.handle(method, fields: parsed, packet: packet) { [unowned self] value in
      if let value = value as? [String: Any] { replies.append(value) }
    }
  }
}
