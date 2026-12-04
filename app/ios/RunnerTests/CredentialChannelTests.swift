import XCTest
import Flutter
@testable import Runner

final class CredentialChannelTests: XCTestCase {
  private let codec = FlutterStandardMethodCodec.sharedInstance()

  func testStandardCodecIntegersAreUnalignedAndIdentityIsExact() throws {
    let identity = IOSCredentialRouteIdentity(id: Int64.max, generation: 2, revision: 3)
    let bytes = codec.encode(FlutterMethodCall(methodName: "activateCredential", arguments: identity.fields))
    let packet = try XCTUnwrap(IOSCredentialWirePacket(bytes))
    let (method, fields) = try XCTUnwrap(packet.methodCall())
    XCTAssertEqual(method, "activateCredential")
    XCTAssertEqual(IOSCredentialRouteIdentity(fields: fields), identity)
    var boolIdentity = identity.fields
    boolIdentity["id"] = true
    let invalid = codec.encode(FlutterMethodCall(methodName: "activateCredential", arguments: boolIdentity))
    let invalidPacket = try XCTUnwrap(IOSCredentialWirePacket(invalid))
    XCTAssertNil(IOSCredentialRouteIdentity(fields: try XCTUnwrap(invalidPacket.methodCall()).1))
  }

  func testInputIsBorrowedOnlyThenAdoptedByIndependentNativeOwner() throws {
    let source = Data(repeating: 0x30, count: 6)
    var fields = IOSCredentialRouteIdentity(id: 1, generation: 1, revision: 1).fields
    fields["primary"] = FlutterStandardTypedData(bytes: source)
    fields["confirmation"] = NSNull()
    let bytes = codec.encode(FlutterMethodCall(methodName: "submitCredential", arguments: fields))
    var owned: IOSWalletPIN?
    do {
      let packet = try XCTUnwrap(IOSCredentialWirePacket(bytes))
      let (_, decoded) = try XCTUnwrap(packet.methodCall())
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
    let bytes = codec.encode(FlutterMethodCall(methodName: "submitCredential", arguments: [
      "primary": FlutterStandardTypedData(bytes: Data(repeating: 0x30, count: 6)),
    ]))
    let retained = try XCTUnwrap(IOSCredentialWirePacket(bytes))
    let fields = try XCTUnwrap(retained.methodCall()).1
    XCTAssertNotNil(retained.withInput(fields["primary"]) { $0.count })
    retained.finish()
    retained.finish()
    XCTAssertNil(retained.withInput(fields["primary"]) { $0.count })
    XCTAssertNil(retained.methodCall())
  }

  func testBoundsMalformedPacketsAndErrorEnvelopesFailClosed() throws {
    XCTAssertNil(IOSCredentialWirePacket(Data(repeating: 0, count: 4097)))
    XCTAssertNil(IOSCredentialWirePacket(nil))
    XCTAssertNil(IOSCredentialWirePacket(Data()))
    for malformed in [Data([7]), Data([7, 255, 255, 255, 255, 127]), Data([13, 17]), Data([6])] {
      XCTAssertNil(IOSCredentialWirePacket(malformed)?.methodCall())
    }
    let error = codec.encodeErrorEnvelope(FlutterError(code: "fixed", message: "fixed", details: nil))
    XCTAssertNil(IOSCredentialWirePacket(error)?.successMap())
    var fields = IOSCredentialRouteIdentity(id: 1, generation: 1, revision: 1).fields
    fields["primary"] = FlutterStandardTypedData(bytes: Data(repeating: 0x31, count: 65))
    let oversized = codec.encode(FlutterMethodCall(methodName: "submitCredential", arguments: fields))
    XCTAssertNil(IOSCredentialWirePacket(oversized)?.methodCall())
  }

  func testRenderedAndActivationRepliesCannotSubstituteForEachOtherOrSuccessor() {
    let identity = IOSCredentialRouteIdentity(id: 1, generation: 1, revision: 1)
    var fields = identity.fields
    fields["surface"] = "hidden"
    fields["rendered"] = true
    let hidden = codec.encodeSuccessEnvelope(fields)
    XCTAssertTrue(identity.renderedReply(hidden, surface: "hidden"))
    XCTAssertFalse(identity.renderedReply(hidden, surface: "released"))
    XCTAssertFalse(identity.activationReply(hidden))
    XCTAssertFalse(IOSCredentialRouteIdentity(id: 1, generation: 1, revision: 2).renderedReply(hidden, surface: "hidden"))
    fields["extra"] = true
    XCTAssertFalse(identity.renderedReply(codec.encodeSuccessEnvelope(fields), surface: "hidden"))
    var activation = identity.fields
    activation["accepted"] = true
    XCTAssertTrue(identity.activationReply(codec.encodeSuccessEnvelope(activation)))
    activation["accepted"] = 1
    XCTAssertFalse(identity.activationReply(codec.encodeSuccessEnvelope(activation)))
  }

  func testControlRepliesAreOnlyTheClosedTwoByteSuccessPacket() {
    for status in UInt8(0)...UInt8(8) {
      XCTAssertEqual(IOSCredentialControlStatus(rawValue: status)?.reply, Data([0, 8, 2, 1, status]))
    }
    XCTAssertNil(IOSCredentialControlStatus(rawValue: 9))
  }

  func testNativeAdoptionRejectsWrongPINAlphabetAndPasswordRulesWithoutRepair() {
    for bytes in [Data([0, 1, 2, 3, 4, 5]), Data(repeating: 0x30, count: 5)] {
      XCTAssertNil(bytes.withUnsafeBytes { IOSWalletPIN.adoptingASCII($0.bindMemory(to: UInt8.self), method: .pin) })
    }
    for bytes in [Data(repeating: 0x41, count: 8), Data(repeating: 0x31, count: 65)] {
      XCTAssertNil(bytes.withUnsafeBytes { IOSWalletPIN.adoptingASCII($0.bindMemory(to: UInt8.self), method: .password) })
    }
    let candidate = Data([0x41, 0x62, 0x63, 0x64, 0x65, 0x66, 0x31, 0x21])
    let owned = candidate.withUnsafeBytes { IOSWalletPIN.adoptingASCII($0.bindMemory(to: UInt8.self), method: .password) }
    XCTAssertTrue(owned?.isComplete == true)
    owned?.erase()
  }

  func testInputNeedsBothExactFrameAndActivationAndCannotSubmitTwice() throws {
    let harness = CredentialPresentationHarness()
    let owner = harness.coordinator
    XCTAssertEqual(harness.call("attach", ["version": 1]), .accepted)
    _ = try harness.admit()
    let present = try XCTUnwrap(harness.calls.last)
    let input = harness.input(for: present)
    XCTAssertEqual(harness.call("submitCredential", input), .busy)
    harness.render(present, "pin")
    let activation = try XCTUnwrap(harness.calls.last)
    XCTAssertEqual(activation.method, "activateCredential")
    XCTAssertTrue(owner.requiresCover)
    XCTAssertEqual(harness.call("submitCredential", input), .busy)
    harness.activate(activation)
    XCTAssertFalse(owner.requiresCover)
    XCTAssertEqual(harness.call("submitCredential", input), .accepted)
    XCTAssertEqual(harness.submissions, 1)
    XCTAssertEqual(harness.call("submitCredential", input), .busy)
    XCTAssertEqual(harness.submissions, 1)
  }

  func testReplacementIgnoresOldFrameACKAndOldSubmission() throws {
    let harness = CredentialPresentationHarness()
    _ = harness.call("attach", ["version": 1])
    let entry = try harness.admit()
    let old = try XCTUnwrap(harness.calls.last)
    harness.coordinator.replace(entry, frame: harness.frame(feedback: .mismatch))
    let conceal = try XCTUnwrap(harness.calls.last)
    XCTAssertEqual(conceal.method, "concealCredential")
    let count = harness.calls.count
    harness.render(old, "pin")
    XCTAssertEqual(harness.calls.count, count)
    harness.render(conceal, "hidden")
    let replacement = try XCTUnwrap(harness.calls.last)
    XCTAssertEqual(replacement.method, "presentCredential")
    XCTAssertEqual(replacement.fields["feedback"] as? String, "mismatch")
    XCTAssertEqual(harness.call("submitCredential", harness.input(for: old)), .staleRoute)
    XCTAssertEqual(harness.submissions, 0)
  }

  func testHiddenAndSuccessorACKPrecedeReleaseAndWrongReleaseKeepsCover() throws {
    let harness = CredentialPresentationHarness()
    _ = harness.call("attach", ["version": 1])
    let entry = try harness.admit()
    harness.render(try XCTUnwrap(harness.calls.last), "pin")
    harness.activate(try XCTUnwrap(harness.calls.last))
    var successor: ((Bool) -> Void)?
    var finished: Bool?
    harness.coordinator.finish(entry, handoff: { successor = $0 }, completion: { finished = $0 })
    XCTAssertNil(successor)
    XCTAssertNil(finished)
    harness.render(try XCTUnwrap(harness.calls.last), "hidden")
    XCTAssertNotNil(successor)
    XCTAssertNotEqual(harness.calls.last?.method, "releaseCredential")
    successor?(true)
    let release = try XCTUnwrap(harness.calls.last)
    XCTAssertEqual(release.method, "releaseCredential")
    XCTAssertTrue(harness.coordinator.requiresCover)
    XCTAssertNil(finished)
    harness.render(release, "hidden")
    XCTAssertEqual(finished, false)
    XCTAssertEqual(harness.faults, 1)
    XCTAssertTrue(harness.coordinator.requiresCover)
    XCTAssertTrue(harness.coordinator.hasPresentation)
  }

  func testExactReleasedACKRetiresOnlyTheVisualOwner() throws {
    let harness = CredentialPresentationHarness()
    _ = harness.call("attach", ["version": 1])
    let entry = try harness.admit()
    var finished: Bool?
    harness.coordinator.finish(entry, handoff: { $0(true) }, completion: { finished = $0 })
    harness.render(try XCTUnwrap(harness.calls.last), "hidden")
    XCTAssertNil(finished)
    harness.render(try XCTUnwrap(harness.calls.last), "released")
    XCTAssertEqual(finished, true)
    XCTAssertFalse(harness.coordinator.hasPresentation)
    XCTAssertEqual(harness.submissions, 0)
    XCTAssertEqual(harness.faults, 0)
  }

  func testDelayReadyRevisionUsesTheOriginalNativeClockNotACKTime() throws {
    let harness = CredentialPresentationHarness()
    _ = harness.call("attach", ["version": 1])
    _ = try harness.admit(feedback: .delayed(milliseconds: 1000))
    let delayed = try XCTUnwrap(harness.calls.last)
    harness.clock = 100.8
    harness.render(delayed, "pin")
    XCTAssertEqual(harness.calls.last?.method, "presentCredential")
    XCTAssertFalse(harness.coordinator.requiresCover)
    harness.clock = 101.01
    harness.coordinator.didBecomeActive()
    harness.render(try XCTUnwrap(harness.calls.last), "hidden")
    let ready = try XCTUnwrap(harness.calls.last)
    XCTAssertEqual(ready.fields["feedback"] as? String, "none")
    XCTAssertEqual(ready.fields["remainingMs"] as? UInt64, 0)
  }

  func testDetachFencesAReplacementAlreadyWaitingForHiddenACK() throws {
    let harness = CredentialPresentationHarness()
    _ = harness.call("attach", ["version": 1])
    let entry = try harness.admit()
    harness.coordinator.replace(entry, frame: harness.frame(feedback: .mismatch))
    let conceal = try XCTUnwrap(harness.calls.last)
    let count = harness.calls.count
    XCTAssertEqual(harness.call("detach", ["version": 1]), .accepted)
    harness.render(conceal, "hidden")
    XCTAssertEqual(harness.calls.count, count)
    XCTAssertEqual(harness.call("attach", ["version": 1]), .accepted)
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    XCTAssertEqual(harness.calls.count, count)
    XCTAssertTrue(harness.coordinator.requiresCover)
    XCTAssertEqual(harness.call("submitCredential", harness.input(for: conceal)), .staleRoute)
    XCTAssertEqual(harness.submissions, 0)
  }

  func testRevocationFencesAnAdmittedActionWaitingForHiddenACK() throws {
    let harness = CredentialPresentationHarness()
    _ = harness.call("attach", ["version": 1])
    _ = try harness.admit()
    harness.render(try XCTUnwrap(harness.calls.last), "pin")
    XCTAssertEqual(harness.calls.last?.method, "activateCredential")
    harness.activate(try XCTUnwrap(harness.calls.last))
    XCTAssertFalse(harness.coordinator.requiresCover)
    var fields = harness.identity(for: try XCTUnwrap(harness.calls.last))
    fields["action"] = "switchToPassword"
    XCTAssertEqual(harness.call("credentialAction", fields), .accepted)
    let conceal = try XCTUnwrap(harness.calls.last)
    harness.coordinator.revoke(.cancelled, reason: "background")
    harness.render(conceal, "hidden")
    XCTAssertEqual(harness.actions, 0)
    XCTAssertTrue(harness.coordinator.requiresCover)
  }

  func testFrameCombinationAndSelectedContextAreClosed() {
    XCTAssertFalse(IOSCredentialFrame(flow: .signing, purpose: .set, method: .pin,
      feedback: .none, actions: [], signing: ["kind": "request"]).isValid)
    XCTAssertFalse(IOSCredentialFrame(flow: .unlock, purpose: .delete, method: .pin,
      feedback: .none, actions: [], signing: nil).isValid)
    XCTAssertFalse(IOSCredentialFrame(flow: .change, purpose: .confirm, method: .password,
      feedback: .none, actions: [], signing: nil).isValid)
    let context = IOSCredentialVaultContext(name: "Public fixture", number: 1)
    let selected = IOSCredentialFrame(flow: .phrase, purpose: .authorize, method: .password,
      feedback: .none, actions: [.back], signing: nil, vault: context)
    XCTAssertTrue(selected.isValid)
    XCTAssertEqual((selected.fields["vault"] as? [String: Any])?["number"] as? Int, 1)
    XCTAssertFalse(IOSCredentialFrame(flow: .unlock, purpose: .unlock, method: .pin,
      feedback: .none, actions: [], signing: nil, vault: context).isValid)
    XCTAssertFalse(IOSCredentialVaultContext(name: "Public\nfixture", number: 1).isValid)
    XCTAssertFalse(IOSCredentialVaultContext(name: "Public fixture", number: 6).isValid)
  }
}

private final class CredentialPresentationHarness {
  struct Call {
    let method: String
    let fields: [String: Any]
    let reply: (Data?) -> Void
  }
  var calls: [Call] = []
  var clock: TimeInterval = 100
  var submissions = 0
  var actions = 0
  var faults = 0
  lazy var coordinator = IOSCredentialPresentationCoordinator(generation: 1,
    safe: { true }, cover: {}, coverChanged: {}, fault: { [weak self] in self?.faults += 1 },
    now: { [weak self] in self?.clock ?? 100 },
    send: { [weak self] method, fields, reply in self?.calls.append(.init(method: method, fields: fields, reply: reply)) })

  func frame(feedback: IOSWalletPINFeedback = .none) -> IOSCredentialFrame {
    .init(flow: .unlock, purpose: .unlock, method: .pin, feedback: feedback,
          actions: [.switchToPassword], signing: nil)
  }

  func admit(feedback: IOSWalletPINFeedback = .none) throws -> IOSCredentialPresentationCoordinator.Entry {
    try coordinator.admit(frame: frame(feedback: feedback), current: { true },
      submit: { [weak self] owned in self?.submissions += 1; owned.erase() },
      action: { [weak self] _ in self?.actions += 1 }, revoke: { _ in })
  }

  func call(_ method: String, _ fields: [String: Any]) -> IOSCredentialControlStatus {
    let bytes = FlutterStandardMethodCodec.sharedInstance().encode(FlutterMethodCall(methodName: method, arguments: fields))
    guard let packet = IOSCredentialWirePacket(bytes), let (_, decoded) = packet.methodCall() else { return .invalidRequest }
    defer { packet.finish() }
    return coordinator.handle(method, fields: decoded, packet: packet)
  }

  func input(for call: Call) -> [String: Any] {
    var fields = identity(for: call)
    fields["primary"] = FlutterStandardTypedData(bytes: Data(repeating: 0x30, count: 6))
    fields["confirmation"] = NSNull()
    return fields
  }

  func identity(for call: Call) -> [String: Any] {
    var fields: [String: Any] = [:]
    for key in ["version", "id", "generation", "revision"] { fields[key] = call.fields[key] }
    return fields
  }

  func render(_ call: Call, _ surface: String) {
    var fields = identity(for: call)
    fields["surface"] = surface; fields["rendered"] = true
    call.reply(FlutterStandardMethodCodec.sharedInstance().encodeSuccessEnvelope(fields))
    drainAcknowledgementQueue()
  }

  func activate(_ call: Call) {
    var fields = identity(for: call); fields["accepted"] = true
    call.reply(FlutterStandardMethodCodec.sharedInstance().encodeSuccessEnvelope(fields))
    drainAcknowledgementQueue()
  }

  private func drainAcknowledgementQueue() {
    let drained = XCTestExpectation(description: "Native acknowledgement queue drained")
    DispatchQueue.main.async { drained.fulfill() }
    XCTAssertEqual(XCTWaiter.wait(for: [drained], timeout: 2), .completed)
  }
}
