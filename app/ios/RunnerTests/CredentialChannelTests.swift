import XCTest
import Flutter
import UIKit
@testable import Runner

@MainActor
final class CredentialChannelTests: XCTestCase {
  private let codec = FlutterStandardMethodCodec.sharedInstance()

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

  func testPhraseTerminalLateObserverConsumesOneTypedPurposeReceipt() {
    let engine = ObjectIdentifier(NSObject())
    let observation = IOSPhraseTerminalObservation(id: "public-id", engine: engine)
    let value: [String: Any] = ["version": 1, "id": "public-id", "status": "closed"]
    observation.finish(value)
    var first: Any?, repeated: Any?
    observation.observe(id: "public-id", engine: engine) { first = $0 }
    observation.observe(id: "public-id", engine: engine) { repeated = $0 }
    XCTAssertEqual((first as? [String: Any])?["status"] as? String, "closed")
    XCTAssertEqual((repeated as? FlutterError)?.code, "vault_cancelled")
  }

  func testPhraseTerminalPreservesExposureAndDoesNotReleaseObserverBeforeCleanup() {
    let object = NSObject(), other = NSObject()
    let engine = ObjectIdentifier(object)
    let observation = IOSPhraseTerminalObservation(id: "public-id", engine: engine)
    var wrong: Any?, duplicate: Any?, terminal: Any?
    observation.observe(id: "public-id", engine: ObjectIdentifier(other)) { wrong = $0 }
    XCTAssertEqual((wrong as? FlutterError)?.code, "vault_cancelled")
    observation.observe(id: "public-id", engine: engine) { terminal = $0 }
    observation.observe(id: "public-id", engine: engine) { duplicate = $0 }
    XCTAssertEqual((duplicate as? FlutterError)?.code, "vault_busy")
    observation.retire()
    XCTAssertNil(terminal, "Engine retirement is not actual cleanup")
    observation.finish(FlutterError(code: "vault_recovery_screenshot_exposure",
      message: "Phrase viewing did not complete.", details: ["version": 1, "phase": "phrase-presentation", "reason": "recovery-screenshot-exposure"]))
    XCTAssertEqual((terminal as? FlutterError)?.code, "vault_recovery_screenshot_exposure")
    XCTAssertEqual(((terminal as? FlutterError)?.details as? [String: Any])?["reason"] as? String, "recovery-screenshot-exposure")
  }

  func testRetiredPhraseTerminalCannotReplayIntoSameIdOnAnotherEngine() {
    let object = NSObject()
    let observation = IOSPhraseTerminalObservation(id: "public-id", engine: ObjectIdentifier(object))
    observation.finish(["version": 1, "id": "public-id", "status": "cancelled"])
    observation.retire()
    var reply: Any?
    observation.observe(id: "public-id", engine: ObjectIdentifier(object)) { reply = $0 }
    XCTAssertEqual((reply as? FlutterError)?.code, "vault_cancelled")
  }

  private func fixture() throws -> [String: Any] {
    let bundle = Bundle(for: CredentialChannelTests.self)
    let url = try XCTUnwrap(bundle.url(forResource: "credential_operation_v1", withExtension: "json"))
    return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
  }
}

private final class OperationHarness {
  let id = String(repeating: "1", count: 64)
  var safe = true
  var clock: TimeInterval = 100
  var completeCancellation = true
  var comparisons = 0
  var cancellations = 0
  var settled = 0
  var lastMethod: IOSWalletCredentialMethod?
  var revocations: [String] = []
  var replies: [[String: Any]] = []
  var prompt: IOSCredentialPrompt!
  lazy var owner = IOSCredentialOperationOwner(safe: { [unowned self] in safe },
    selectedSession: { "0200000000000000" }, now: { [unowned self] in clock },
    sendRevoked: { [unowned self] _, reason in revocations.append(reason) })

  func start(purpose: IOSWalletPINPurpose = .unlock, method: IOSWalletCredentialMethod = .pin,
             feedback: IOSWalletPINFeedback = .none, allowsMethodSelection: Bool = false) throws {
    XCTAssertTrue(owner.begin(id: id, current: { true }, cancel: { [unowned self] _, _ in
      cancellations += 1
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
