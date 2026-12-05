import XCTest
import Flutter
import UIKit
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

  func testRetirementRejectsExpandedAndMalformedIdentityPackets() throws {
    let harness = CredentialPresentationHarness()
    _ = harness.call("attach", ["version": 1])
    _ = try harness.admit()
    let frame = try XCTUnwrap(harness.calls.last)
    let identity = harness.identity(for: frame)
    var malformed: [[String: Any]] = []
    for key in ["version", "id", "generation", "revision"] {
      var missing = identity; missing.removeValue(forKey: key); malformed.append(missing)
      let invalidValues: [Any] = [true, 1.0, "1", NSNull(), 0, -1]
      for value in invalidValues {
        var fields = identity; fields[key] = value; malformed.append(fields)
      }
    }
    for key in ["action", "reason", "primary", "confirmation", "unknown"] {
      var fields = identity; fields[key] = NSNull(); malformed.append(fields)
    }
    let covers = harness.covers
    for fields in malformed {
      XCTAssertEqual(harness.call("retireCredential", fields), .invalidRequest)
    }
    XCTAssertEqual(harness.rawCall("retireCredential", [1: "not-a-string-key"]), .invalidRequest)
    XCTAssertEqual(harness.rawCall("retireCredential", [identity]), .invalidRequest)
    XCTAssertEqual(harness.covers, covers)
    XCTAssertTrue(harness.revocations.isEmpty)
    XCTAssertEqual(harness.submissions, 0)
  }

  func testRetirementCoversAndRevokesOnlyTheExactLiveOwnerWithoutAdmission() throws {
    for unavailable in [false, true] {
      let harness = CredentialPresentationHarness()
      _ = harness.call("attach", ["version": 1])
      _ = try harness.admit(deadline: 160)
      let frame = try XCTUnwrap(harness.calls.last)
      harness.render(frame, "pin"); harness.activate(try XCTUnwrap(harness.calls.last))
      let identity = harness.identity(for: frame)
      for key in ["id", "generation", "revision"] {
        var stale = identity; stale[key] = (identity[key] as! Int64) + 1
        XCTAssertEqual(harness.call("retireCredential", stale), .staleRoute)
      }
      if unavailable { harness.safe = false; harness.clock = 161 }
      let covers = harness.covers
      XCTAssertEqual(harness.call("retireCredential", identity), .accepted)
      XCTAssertGreaterThan(harness.covers, covers, "Native cover precedes the control reply")
      XCTAssertEqual(harness.revocations, [.inactive])
      XCTAssertTrue(harness.coordinator.requiresCover)
      XCTAssertEqual(harness.call("retireCredential", identity), .staleRoute)
      XCTAssertEqual(harness.revocations.count, 1)
      XCTAssertEqual(harness.call("submitCredential", harness.input(for: frame)), .staleRoute)
      XCTAssertEqual(harness.submissions, 0)
      XCTAssertEqual(harness.actions, 0)
    }
  }

  func testRetirementCannotStandInForAcceptedWorkerDrainOrRearmOnAttach() throws {
    let harness = CredentialPresentationHarness()
    _ = harness.call("attach", ["version": 1])
    let entry = try harness.admit()
    let frame = try XCTUnwrap(harness.calls.last)
    harness.render(frame, "pin"); harness.activate(try XCTUnwrap(harness.calls.last))
    XCTAssertEqual(harness.call("submitCredential", harness.input(for: frame)), .accepted)
    XCTAssertEqual(harness.submissions, 1)
    XCTAssertEqual(harness.call("retireCredential", harness.identity(for: frame)), .accepted)
    let hidden = try XCTUnwrap(harness.calls.last)
    XCTAssertEqual(hidden.method, "concealCredential")
    harness.render(hidden, "hidden")
    XCTAssertTrue(harness.coordinator.hasPresentation, "A hidden editor cannot settle its native worker")
    var finished = 0
    harness.coordinator.finish(entry, handoff: { $0(true) }) {
      XCTAssertTrue($0); finished += 1
    }
    let release = try XCTUnwrap(harness.calls.last)
    XCTAssertEqual(release.method, "releaseCredential")
    XCTAssertEqual(harness.call("retireCredential", harness.identity(for: release)), .staleRoute)
    _ = harness.call("attach", ["version": 1]); harness.drainAcknowledgementQueue()
    XCTAssertEqual(harness.calls.last?.method, "releaseCredential")
    harness.render(release, "released")
    XCTAssertEqual(finished, 1)
    XCTAssertFalse(harness.coordinator.hasPresentation)
    XCTAssertEqual(harness.call("retireCredential", harness.identity(for: release)), .staleRoute)
    XCTAssertEqual(harness.submissions, 1)
    XCTAssertEqual(harness.revocations, [.inactive])
    XCTAssertEqual(harness.faults, 0)
  }

  func testOldInputRetirementCannotCancelAHigherRevisionBiometricHiddenProof() throws {
    let harness = CredentialPresentationHarness()
    _ = harness.call("attach", ["version": 1])
    let entry = try harness.admit()
    let frame = try XCTUnwrap(harness.calls.last)
    harness.render(frame, "pin"); harness.activate(try XCTUnwrap(harness.calls.last))
    var concealed = false
    harness.coordinator.concealForBiometrics(entry) { concealed = $0 }
    let hidden = try XCTUnwrap(harness.calls.last)
    harness.render(hidden, "hidden")
    XCTAssertTrue(concealed)
    let covers = harness.covers
    XCTAssertEqual(harness.call("retireCredential", harness.identity(for: frame)), .staleRoute)
    XCTAssertEqual(harness.covers, covers)
    XCTAssertTrue(harness.revocations.isEmpty)
    XCTAssertTrue(harness.coordinator.hasPresentation)
    _ = harness.call("attach", ["version": 1]); harness.drainAcknowledgementQueue()
    XCTAssertTrue(harness.revocations.isEmpty)
    XCTAssertEqual(harness.calls.last?.method, "concealCredential")
  }

  func testExactHiddenRetirementRevokesButClosedBindingReturnsUnavailable() throws {
    let harness = CredentialPresentationHarness()
    _ = harness.call("attach", ["version": 1])
    let entry = try harness.admit()
    let frame = try XCTUnwrap(harness.calls.last)
    harness.render(frame, "pin"); harness.activate(try XCTUnwrap(harness.calls.last))
    harness.coordinator.concealForBiometrics(entry) { XCTAssertTrue($0) }
    let hidden = try XCTUnwrap(harness.calls.last)
    harness.render(hidden, "hidden")
    XCTAssertEqual(harness.call("retireCredential", harness.identity(for: hidden)), .accepted)
    XCTAssertEqual(harness.revocations, [.inactive])
    XCTAssertTrue(harness.coordinator.retireBindingUnderNativeCover { true })
    XCTAssertEqual(harness.call("retireCredential", harness.identity(for: hidden)), .unavailable)
    XCTAssertEqual(harness.revocations.count, 1)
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

  func testResumedReadinessRearmsVisibleAndDelayedFramesWithoutReplayingNativeWork() throws {
    for delayed in [false, true] {
      let harness = CredentialPresentationHarness()
      _ = harness.call("attach", ["version": 1])
      _ = try harness.admit(feedback: delayed ? .delayed(milliseconds: 60_000) : .none)
      let original = try XCTUnwrap(harness.calls.last)
      harness.render(original, "pin")
      if !delayed { harness.activate(try XCTUnwrap(harness.calls.last)) }
      let sent = harness.calls.count
      harness.coordinator.willResignActive()
      harness.coordinator.didBecomeActive()
      XCTAssertEqual(harness.calls.count, sent, "Native foreground cannot precede actual Dart readiness")
      harness.clock = 110
      XCTAssertEqual(harness.call("attach", ["version": 1]), .accepted)
      XCTAssertTrue(harness.coordinator.requiresCover)
      XCTAssertEqual(harness.call("submitCredential", harness.input(for: original)), .busy,
        "Readiness alone cannot accept input on the pre-inactive frame")
      harness.drainAcknowledgementQueue()
      let concealed = try XCTUnwrap(harness.calls.last)
      XCTAssertEqual(concealed.method, "concealCredential")
      XCTAssertTrue(harness.coordinator.requiresCover)
      harness.render(concealed, "hidden")
      let resumed = try XCTUnwrap(harness.calls.last)
      XCTAssertEqual(resumed.method, "presentCredential")
      XCTAssertGreaterThan(resumed.fields["revision"] as? Int64 ?? 0,
        original.fields["revision"] as? Int64 ?? 0)
      XCTAssertEqual(harness.call("submitCredential", harness.input(for: original)), .staleRoute)
      harness.render(resumed, "pin")
      if delayed {
        XCTAssertEqual(resumed.fields["remainingMs"] as? Int, 50_000)
        XCTAssertEqual(harness.calls.last?.method, "presentCredential", "Cooldown cannot activate input")
        XCTAssertEqual(harness.call("submitCredential", harness.input(for: resumed)), .busy)
      } else { harness.activate(try XCTUnwrap(harness.calls.last)) }
      let stable = harness.calls.count
      _ = harness.call("attach", ["version": 1]); harness.drainAcknowledgementQueue()
      XCTAssertEqual(harness.calls.count, stable, "Already-ready attach is idempotent")
      XCTAssertEqual(harness.submissions, 0)
      XCTAssertEqual(harness.actions, 0)
      XCTAssertEqual(harness.faults, 0)
    }
  }

  func testRevocationBetweenAttachAndItsAsyncResumeStillConcealsAndDrainsExactlyOnce() throws {
    for settledBeforeResume in [false, true] {
      for captureSafe in [false, true] {
        let harness = CredentialPresentationHarness()
        _ = harness.call("attach", ["version": 1])
        let entry = try harness.admit()
        harness.render(try XCTUnwrap(harness.calls.last), "pin")
        harness.activate(try XCTUnwrap(harness.calls.last))
        let originalCalls = harness.calls.count
        harness.coordinator.willResignActive()
        _ = harness.call("attach", ["version": 1])
        harness.safe = captureSafe
        harness.coordinator.revoke(.cancelled, reason: "capture")
        var finished = 0
        let finish = {
          harness.coordinator.finish(entry, handoff: { $0(true) }) {
            XCTAssertTrue($0); finished += 1
          }
        }
        if settledBeforeResume { finish() }
        harness.drainAcknowledgementQueue()
        let conceal = try XCTUnwrap(harness.calls.last)
        XCTAssertEqual(conceal.method, "concealCredential")
        XCTAssertTrue(harness.coordinator.requiresCover)
        harness.render(conceal, "hidden")
        if !settledBeforeResume {
          XCTAssertEqual(finished, 0, "Hidden input cannot pretend accepted native work drained")
          XCTAssertTrue(harness.coordinator.hasPresentation)
          finish()
        }
        let release = try XCTUnwrap(harness.calls.last)
        XCTAssertEqual(release.method, "releaseCredential")
        harness.render(release, "released")
        XCTAssertEqual(finished, 1)
        XCTAssertFalse(harness.coordinator.hasPresentation)
        XCTAssertEqual(harness.calls.dropFirst(originalCalls).map(\.method), ["concealCredential", "releaseCredential"])
        XCTAssertEqual(harness.submissions, 0)
        XCTAssertEqual(harness.actions, 0)
        XCTAssertEqual(harness.faults, 0)
      }
    }
  }

  func testInactivePresentationAndActivationACKsCannotRearmAnOldRevision() throws {
    for activating in [false, true] {
      for accepted in [false, true] {
        for replyWhileInactive in [false, true] {
          let harness = CredentialPresentationHarness()
          _ = harness.call("attach", ["version": 1])
          let entry = try harness.admit()
          let oldPresent = try XCTUnwrap(harness.calls.last)
          if activating { harness.render(oldPresent, "pin") }
          let old = try XCTUnwrap(harness.calls.last)
          let lateReply = {
            if activating { harness.activate(old, accepted: accepted) }
            else { harness.render(old, "pin", rendered: accepted) }
          }
          let oldCount = harness.calls.count
          harness.coordinator.willResignActive()
          if replyWhileInactive { lateReply() }
          harness.coordinator.didBecomeActive()
          XCTAssertEqual(harness.calls.count, oldCount)
          XCTAssertTrue(harness.coordinator.requiresCover)
          _ = harness.call("attach", ["version": 1])
          harness.drainAcknowledgementQueue()
          let hidden = try XCTUnwrap(harness.calls.last)
          XCTAssertEqual(hidden.method, "concealCredential")
          harness.render(hidden, "hidden")
          let fresh = try XCTUnwrap(harness.calls.last)
          XCTAssertEqual(fresh.method, "presentCredential")
          if !activating && !replyWhileInactive { lateReply() }
          XCTAssertEqual(harness.calls.last?.method, "presentCredential")
          harness.render(fresh, "pin")
          let activation = try XCTUnwrap(harness.calls.last)
          XCTAssertEqual(activation.method, "activateCredential")
          if activating && !replyWhileInactive { lateReply() }
          XCTAssertTrue(harness.coordinator.requiresCover,
            "An old ACK cannot enable the fresh revision, including an equal phase")
          XCTAssertEqual(harness.submissions, 0)
          XCTAssertEqual(harness.faults, 0)
          harness.activate(activation)
          XCTAssertEqual(harness.call("submitCredential", harness.input(for: oldPresent)), .staleRoute)
          XCTAssertEqual(harness.call("submitCredential", harness.input(for: fresh)), .accepted)
          XCTAssertEqual(harness.submissions, 1)
          harness.coordinator.finish(entry, handoff: { $0(true) }, completion: { XCTAssertTrue($0) })
          harness.render(try XCTUnwrap(harness.calls.last), "hidden")
          harness.render(try XCTUnwrap(harness.calls.last), "released")
          XCTAssertFalse(harness.coordinator.hasPresentation)
        }
      }
    }
  }

  func testPendingACKInterruptionMatrixPreservesRearmAndTerminalDrain() throws {
    enum Pending: CaseIterable { case present, activate, conceal, release }
    enum Interruption: CaseIterable { case inactive, repeated, resumed, background }
    var exercised = 0
    for pending in Pending.allCases {
      for interruption in Interruption.allCases {
        for accepted in [false, true] {
          let harness = CredentialPresentationHarness()
          _ = harness.call("attach", ["version": 1])
          let entry = try harness.admit(deadline: 160)
          var replied = Set<Int>()
          func reply(_ index: Int, accepted: Bool) {
            guard replied.insert(index).inserted else { return }
            let call = harness.calls[index]
            switch call.method {
            case "presentCredential": harness.render(call, "pin", rendered: accepted)
            case "activateCredential": harness.activate(call, accepted: accepted)
            case "concealCredential": harness.render(call, "hidden", rendered: accepted)
            case "releaseCredential": harness.render(call, "released", rendered: accepted)
            default: XCTFail("Unexpected matrix method")
            }
          }
          func resume() {
            harness.safe = true
            harness.coordinator.didBecomeActive()
            _ = harness.call("attach", ["version": 1])
            harness.drainAcknowledgementQueue()
          }
          if pending != .present { reply(0, accepted: true) }
          if pending == .conceal || pending == .release { reply(1, accepted: true) }
          var completions = 0
          let finish = {
            harness.coordinator.finish(entry, handoff: { $0(true) }) {
              XCTAssertTrue($0); completions += 1
            }
          }
          if pending == .conceal { harness.coordinator.replace(entry, frame: harness.frame(feedback: .mismatch)) }
          if pending == .release {
            XCTAssertEqual(harness.call("submitCredential", harness.input(for: harness.calls[0])), .accepted)
            finish()
            reply(harness.calls.count - 1, accepted: true)
          }
          let old = harness.calls.count - 1
          let originalWork = harness.submissions
          harness.clock = 110
          harness.safe = false
          harness.coordinator.willResignActive()
          if interruption == .background {
            harness.coordinator.revoke(.cancelled, reason: "background")
            if pending != .release { finish() }
          }
          if interruption == .resumed { resume() }
          reply(old, accepted: accepted)
          if interruption == .repeated {
            resume()
            let fresh = harness.calls.indices.first { !replied.contains($0) }
            harness.safe = false
            harness.coordinator.willResignActive()
            if let fresh { reply(fresh, accepted: accepted) }
          }
          XCTAssertEqual(harness.submissions, originalWork, "Interruption cannot replay native work")
          resume()
          for _ in 0..<12 {
            guard let index = harness.calls.indices.first(where: { !replied.contains($0) }) else { break }
            if harness.calls[index].method == "activateCredential" {
              XCTAssertTrue(harness.coordinator.requiresCover, "Fresh activation still needs its own ACK")
            }
            reply(index, accepted: true)
          }
          let terminal = pending == .release || interruption == .background
          XCTAssertEqual(harness.submissions, originalWork)
          XCTAssertEqual(harness.actions, 0)
          XCTAssertEqual(harness.faults, 0)
          if terminal {
            XCTAssertFalse(harness.coordinator.hasPresentation)
            XCTAssertEqual(completions, 1)
            XCTAssertFalse(harness.calls.dropFirst(old + 1).contains {
              $0.method == "presentCredential" || $0.method == "activateCredential"
            }, "Terminal cleanup cannot rearm the revoked operation")
            harness.clock = 161
            XCTAssertEqual(harness.call("submitCredential", harness.input(for: harness.calls[0])), .staleRoute)
          } else {
            XCTAssertTrue(harness.coordinator.hasPresentation)
            XCTAssertFalse(harness.coordinator.requiresCover)
            let current = try XCTUnwrap(harness.calls.last(where: { $0.method == "presentCredential" }))
            harness.clock = 161
            XCTAssertEqual(harness.call("submitCredential", harness.input(for: current)), .inactive,
              "Repeated presentation cannot renew the original native deadline")
            XCTAssertEqual(harness.submissions, originalWork)
            finish()
            for _ in 0..<4 {
              guard let index = harness.calls.indices.first(where: { !replied.contains($0) }) else { break }
              reply(index, accepted: true)
            }
            XCTAssertEqual(completions, 1)
            XCTAssertFalse(harness.coordinator.hasPresentation)
          }
          exercised += 1
        }
      }
    }
    XCTAssertEqual(exercised, 32, "Every ACK/interruption cell requires both exact true and false replies")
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

  func testCoveredEngineRetirementIgnoresPendingACKAndWaitsForNativeDrain() throws {
    let harness = CredentialPresentationHarness()
    _ = harness.call("attach", ["version": 1])
    let entry = try harness.admit()
    let pending = try XCTUnwrap(harness.calls.last)
    XCTAssertFalse(harness.coordinator.retireBindingUnderNativeCover { false })
    XCTAssertTrue(harness.coordinator.hasPresentation)
    let sent = harness.calls.count
    XCTAssertTrue(harness.coordinator.retireBindingUnderNativeCover { true })
    XCTAssertEqual(harness.calls.count, sent, "A permanently hidden engine needs no new Dart conceal ACK")
    XCTAssertTrue(harness.coordinator.hasPresentation, "Visual proof cannot abandon accepted native work")
    pending.reply(nil)
    harness.drainAcknowledgementQueue()
    XCTAssertEqual(harness.faults, 0)
    XCTAssertTrue(harness.coordinator.requiresCover)
    var completions = 0
    harness.coordinator.finish(entry, handoff: { _ in XCTFail("Retired engine has a native opaque successor") }) {
      XCTAssertTrue($0); completions += 1
    }
    XCTAssertEqual(completions, 1)
    XCTAssertFalse(harness.coordinator.hasPresentation)
    harness.render(pending, "pin")
    XCTAssertEqual(completions, 1)
    XCTAssertEqual(harness.calls.count, sent)
    XCTAssertThrowsError(try harness.admit(), "A retired binding cannot admit another credential")
  }

  func testCoveredEngineRetirementCanDrainAfterAnEarlierVisualFault() throws {
    let harness = CredentialPresentationHarness()
    _ = harness.call("attach", ["version": 1])
    let entry = try harness.admit()
    harness.render(try XCTUnwrap(harness.calls.last), "hidden")
    XCTAssertEqual(harness.faults, 1)
    XCTAssertTrue(harness.coordinator.hasPresentation)
    XCTAssertTrue(harness.coordinator.retireBindingUnderNativeCover { true })
    var released: Bool?
    harness.coordinator.finish(entry, handoff: { _ in XCTFail("Old Dart protocol stays retired") }) { released = $0 }
    XCTAssertEqual(released, true)
    XCTAssertFalse(harness.coordinator.hasPresentation)
    XCTAssertEqual(harness.faults, 1, "Native retirement must not reactivate or forgive the old renderer")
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

  func testExactNACKWaitsForReadinessThenUsesFreshConcealAndEmptyFrame() throws {
    let harness = CredentialPresentationHarness()
    _ = harness.call("attach", ["version": 1])
    _ = try harness.admit()
    let first = try XCTUnwrap(harness.calls.last)
    harness.render(first, "pin", rendered: false)
    XCTAssertEqual(harness.faults, 0)
    XCTAssertTrue(harness.coordinator.requiresCover)
    let count = harness.calls.count
    XCTAssertEqual(harness.call("attach", ["version": 1]), .accepted)
    XCTAssertEqual(harness.calls.count, count)
    harness.drainAcknowledgementQueue()
    let conceal = try XCTUnwrap(harness.calls.last)
    XCTAssertEqual(conceal.method, "concealCredential")
    harness.render(conceal, "hidden")
    let replacement = try XCTUnwrap(harness.calls.last)
    XCTAssertEqual(replacement.method, "presentCredential")
    XCTAssertEqual(harness.call("submitCredential", harness.input(for: first)), .staleRoute)
    harness.render(replacement, "pin")
    harness.activate(try XCTUnwrap(harness.calls.last))
    XCTAssertFalse(harness.coordinator.requiresCover)
    XCTAssertEqual(harness.call("submitCredential", harness.input(for: replacement)), .accepted)
    XCTAssertEqual(harness.submissions, 1)
  }

  func testReadinessCannotRearmAnActuallyRevokedNACKedOwner() throws {
    let harness = CredentialPresentationHarness()
    _ = harness.call("attach", ["version": 1])
    _ = try harness.admit()
    harness.render(try XCTUnwrap(harness.calls.last), "pin", rendered: false)
    harness.coordinator.revoke(.cancelled, reason: "background")
    _ = harness.call("attach", ["version": 1])
    harness.drainAcknowledgementQueue()
    harness.render(try XCTUnwrap(harness.calls.last), "hidden")
    XCTAssertEqual(harness.calls.last?.method, "concealCredential")
    XCTAssertEqual(harness.submissions, 0)
    XCTAssertEqual(harness.faults, 0)
    XCTAssertTrue(harness.coordinator.requiresCover)
  }

  func testReleaseNACKReprovesHiddenAndPublicSuccessorBeforeRelease() throws {
    let harness = CredentialPresentationHarness()
    _ = harness.call("attach", ["version": 1])
    let entry = try harness.admit()
    var handoffs = 0
    var finished: Bool?
    harness.coordinator.finish(entry, handoff: { handoffs += 1; $0(true) }, completion: { finished = $0 })
    harness.render(try XCTUnwrap(harness.calls.last), "hidden")
    XCTAssertEqual(handoffs, 1)
    harness.render(try XCTUnwrap(harness.calls.last), "released", rendered: false)
    XCTAssertNil(finished)
    XCTAssertEqual(harness.faults, 0)
    _ = harness.call("attach", ["version": 1])
    harness.drainAcknowledgementQueue()
    XCTAssertEqual(harness.calls.last?.method, "concealCredential")
    harness.render(try XCTUnwrap(harness.calls.last), "hidden")
    XCTAssertEqual(handoffs, 2)
    XCTAssertEqual(harness.calls.last?.method, "releaseCredential")
    harness.render(try XCTUnwrap(harness.calls.last), "released")
    XCTAssertEqual(finished, true)
    XCTAssertEqual(harness.submissions, 0)
  }
}

extension CredentialChannelTests {
  func testNativeWordParentAdmissionUsesTheCompletedExactUIKitPresentation() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive })
    let previous = scene.windows.first { $0.isKeyWindow }
    let window = UIWindow(windowScene: scene), root = UIViewController()
    let parent = CredentialNativeParentFixture()
    window.rootViewController = root; window.makeKeyAndVisible()
    defer {
      root.dismiss(animated: false)
      window.isHidden = true; window.rootViewController = nil; previous?.makeKey()
    }
    var duringAppearance = false
    parent.appeared = { [weak parent] in duringAppearance = parent?.isBeingPresented == true }
    let completed = expectation(description: "exact native modal presentation completed")
    var surface: IOSCredentialNativeSurface?
    root.present(parent, animated: false) {
      let container = parent.presentationController?.containerView
      print("Native credential UIKit admission: duringAppearance=\(duringAppearance), completedTransition=\(!parent.isBeingPresented), rootInsideContainer=\(container.map { root.view.isDescendant(of: $0) } ?? false)")
      do {
        surface = try IOSCredentialNativeSurface(root: root, parent: parent,
          rootIsCurrent: { true }, cover: { IOSScanPreviewHost.installPrivacyCover(in: window) })
        try surface?.suspend()
        XCTAssertTrue(parent.view.isHidden)
        XCTAssertFalse(root.view.isHidden)
        XCTAssertFalse(parent.view.isUserInteractionEnabled)
        XCTAssertTrue(surface?.restoreOpaqueSuccessor() == true)
        surface?.completeRelease()
      } catch { XCTFail("Completed exact native parent must support credential handoff: \(error)") }
      completed.fulfill()
    }
    wait(for: [completed], timeout: 2)
    XCTAssertNotNil(surface)
  }

  func testNativeWordSuccessorRevalidatesRepeatedReleaseNACKWithoutResumingPrivateContent() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive })
    let previous = scene.windows.first { $0.isKeyWindow }
    let window = UIWindow(windowScene: scene), root = UIViewController()
    let parent = CredentialNativeParentFixture()
    window.rootViewController = root; window.makeKeyAndVisible()
    defer {
      root.dismiss(animated: false)
      window.isHidden = true; window.rootViewController = nil; previous?.makeKey()
    }
    let completed = expectation(description: "native opaque successor survives repeated release NACK")
    root.present(parent, animated: false) { completed.fulfill() }
    wait(for: [completed], timeout: 3)
      do {
        var currentRoot = true
        let surface = try IOSCredentialNativeSurface(root: root, parent: parent,
          rootIsCurrent: { currentRoot }, cover: { IOSScanPreviewHost.installPrivacyCover(in: window) })
        try surface.suspend()
        let container = try XCTUnwrap(parent.presentationController?.containerView)
        let harness = CredentialPresentationHarness()
        _ = harness.call("attach", ["version": 1])
        let entry = try harness.admit()
        harness.render(try XCTUnwrap(harness.calls.last), "pin")
        harness.activate(try XCTUnwrap(harness.calls.last))
        var handoffs = 0, completions = 0
        harness.coordinator.finish(entry, handoff: { ready in
          handoffs += 1; ready(surface.restoreOpaqueSuccessor())
        }) { success in
          XCTAssertTrue(success); completions += 1
          if success { surface.completeRelease() }
        }
        harness.render(try XCTUnwrap(harness.calls.last), "hidden")
        XCTAssertEqual(handoffs, 1)
        currentRoot = false; XCTAssertFalse(surface.restoreOpaqueSuccessor()); currentRoot = true
        parent.current = false; XCTAssertFalse(surface.restoreOpaqueSuccessor()); parent.current = true
        parent.allowsSuccessor = false; XCTAssertFalse(surface.restoreOpaqueSuccessor()); parent.allowsSuccessor = true
        container.isUserInteractionEnabled = true
        XCTAssertFalse(surface.restoreOpaqueSuccessor()); container.isUserInteractionEnabled = false
        let firstRelease = try XCTUnwrap(harness.calls.last)
        for retry in 1...2 {
          let release = try XCTUnwrap(harness.calls.last)
          XCTAssertEqual(release.method, "releaseCredential")
          harness.safe = false; harness.coordinator.willResignActive()
          harness.render(release, "released", rendered: false)
          XCTAssertEqual(completions, 0)
          XCTAssertEqual(parent.resumes, 0)
          XCTAssertFalse(parent.shield.isHidden)
          XCTAssertFalse(parent.view.isUserInteractionEnabled)
          XCTAssertFalse(container.isUserInteractionEnabled)
          XCTAssertTrue(container.accessibilityElementsHidden)
          harness.safe = true
          _ = harness.call("attach", ["version": 1]); harness.drainAcknowledgementQueue()
          harness.render(try XCTUnwrap(harness.calls.last), "hidden")
          XCTAssertEqual(handoffs, retry + 1)
          XCTAssertEqual(harness.calls.last?.method, "releaseCredential")
          XCTAssertTrue(harness.coordinator.requiresCover)
          XCTAssertEqual(parent.resumes, 0, "Opaque revalidation cannot reveal native private content")
        }
        harness.render(try XCTUnwrap(harness.calls.last), "released")
        XCTAssertEqual(completions, 1)
        XCTAssertEqual(parent.resumes, 1)
        XCTAssertTrue(parent.view.isUserInteractionEnabled)
        XCTAssertTrue(container.isUserInteractionEnabled)
        XCTAssertFalse(harness.coordinator.hasPresentation)
        XCTAssertEqual(harness.submissions, 0)
        XCTAssertEqual(harness.faults, 0)
        harness.render(firstRelease, "released", rendered: false)
        XCTAssertEqual(completions, 1)
        XCTAssertEqual(parent.resumes, 1)
      } catch { XCTFail("Native successor retry must retain its exact parent: \(error)") }
  }

  func testUnlockHasOnlyTheNativeMethodSwitchAndNoInventoryOrSetupAction() throws {
    let peer = CredentialProtocolTestClient()
    var submissions = 0
    let prompt = IOSCredentialPrompt(purpose: .unlock, allowsMethodSelection: true) { result in
      if case .success(let input) = result { submissions += 1; input.erase() }
    }
    try peer.present(prompt, flow: .unlock)
    waitForProtocol { peer.active }
    XCTAssertEqual(peer.lastFrame?["method"] as? String, "pin")
    XCTAssertEqual(peer.lastFrame?["actions"] as? [String], ["switchToPassword"])
    XCTAssertTrue(peer.lastFrame?["vault"] is NSNull)
    XCTAssertTrue(peer.lastFrame?["signing"] is NSNull)
    XCTAssertEqual(peer.action(.cancel), .denied)
    XCTAssertEqual(peer.action(.back), .denied)
    XCTAssertEqual(peer.action(.switchToPassword), .accepted)
    waitForProtocol { peer.active && peer.lastFrame?["method"] as? String == "password" }
    XCTAssertEqual(peer.lastFrame?["actions"] as? [String], ["switchToPin"])
    XCTAssertEqual(submissions, 0)
    peer.close()
  }

  func testNativeCooldownRejectsMethodSwitchWithoutRenewingTheOriginalDeadline() throws {
    let peer = CredentialProtocolTestClient()
    peer.clock = 100
    var submissions = 0
    let prompt = IOSCredentialPrompt(purpose: .unlock,
      feedback: .delayed(milliseconds: 60_000), allowsMethodSelection: true) { result in
      if case .success(let input) = result { submissions += 1; input.erase() }
    }
    try peer.present(prompt, flow: .unlock)
    waitForProtocol { peer.active }
    peer.clock = 110
    XCTAssertEqual(peer.action(.switchToPassword), .denied)
    XCTAssertEqual(peer.lastFrame?["method"] as? String, "pin")
    XCTAssertEqual(peer.lastFrame?["feedback"] as? String, "delayed")
    XCTAssertEqual(peer.submit(Array(repeating: 0x30, count: 6)), .busy)
    peer.clock = 161
    peer.registry.didBecomeActive()
    waitForProtocol { peer.active && peer.lastFrame?["feedback"] as? String == "none" }
    XCTAssertEqual(peer.lastFrame?["remainingMs"] as? Int, 0)
    XCTAssertEqual(submissions, 0)
    peer.close()
  }

  func testRemovalFramePreservesOnlyTheExactSelectedVaultContextAndCancel() throws {
    let peer = CredentialProtocolTestClient()
    let prompt = IOSCredentialPrompt(purpose: .delete) { _ in }
    try peer.present(prompt, flow: .removal, vault: .init(name: "Public fixture", number: 2))
    waitForProtocol { peer.active }
    XCTAssertEqual(peer.lastFrame?["flow"] as? String, "removal")
    XCTAssertEqual(peer.lastFrame?["purpose"] as? String, "delete")
    let vault = try XCTUnwrap(peer.lastFrame?["vault"] as? [String: Any])
    XCTAssertEqual(Set(vault.keys), ["name", "number"])
    XCTAssertEqual(vault["name"] as? String, "Public fixture")
    XCTAssertEqual(vault["number"] as? Int, 2)
    XCTAssertEqual(peer.lastFrame?["actions"] as? [String], ["cancel"])
    XCTAssertTrue(peer.lastFrame?["signing"] is NSNull)
    XCTAssertEqual(peer.action(.switchToPassword), .denied)
    peer.close()
  }

  func testCooldownCancelRequiresTheExactRenderedDisabledFrame() throws {
    let harness = CredentialPresentationHarness()
    _ = harness.call("attach", ["version": 1])
    let frame = IOSCredentialFrame(flow: .removal, purpose: .delete, method: .pin,
      feedback: .delayed(milliseconds: 60_000), actions: [.cancel], signing: nil)
    _ = try harness.coordinator.admit(frame: frame, current: { true }, submit: { _ in
      XCTFail("Cooldown cannot submit")
    }, action: { action in
      XCTAssertEqual(action, .cancel); harness.actions += 1
    }, revoke: { _ in })
    let present = try XCTUnwrap(harness.calls.last)
    var action = harness.identity(for: present); action["action"] = "cancel"
    XCTAssertEqual(harness.call("credentialAction", action), .denied)
    harness.render(present, "pin")
    XCTAssertEqual(harness.calls.last?.method, "presentCredential", "Cooldown never activates input")
    XCTAssertEqual(harness.call("submitCredential", harness.input(for: present)), .busy)
    XCTAssertEqual(harness.call("credentialAction", action), .accepted)
    XCTAssertEqual(harness.actions, 0)
    harness.render(try XCTUnwrap(harness.calls.last), "hidden")
    XCTAssertEqual(harness.actions, 1)
  }

  func testNativeSubmitIsAdoptedOnceAndSubmittedActionsCannotReplayIt() throws {
    let peer = CredentialProtocolTestClient()
    var submissions = 0
    let prompt = IOSCredentialPrompt(purpose: .authorize) { result in
      if case .success(let input) = result { submissions += 1; input.erase() }
    }
    try peer.present(prompt, flow: .signingPolicy)
    waitForProtocol { peer.active }
    XCTAssertEqual(peer.submit(Array(repeating: 0x30, count: 6)), .accepted)
    XCTAssertEqual(peer.submit(Array(repeating: 0x30, count: 6)), .busy)
    XCTAssertEqual(peer.action(.cancel), .denied)
    XCTAssertEqual(submissions, 1)
    peer.close()
  }

  func testCombinedPasswordMismatchNeverStartsTheNativeAttemptAndRequiresFreshInput() throws {
    let peer = CredentialProtocolTestClient()
    var submissions = 0
    let prompt = IOSCredentialPrompt(purpose: .set, credentialMethod: .password) { result in
      if case .success(let input) = result { submissions += 1; input.erase() }
    }
    try peer.present(prompt, flow: .setupCreate)
    waitForProtocol { peer.active }
    XCTAssertEqual(peer.submit(Array("Public1!".utf8), confirmation: Array("Public2!".utf8)), .accepted)
    waitForProtocol { peer.active && peer.lastFrame?["feedback"] as? String == "confirmationMismatch" }
    XCTAssertEqual(submissions, 0)
    XCTAssertEqual(peer.submit(Array("Public1!".utf8), confirmation: Array("Public1!".utf8)), .accepted)
    XCTAssertEqual(submissions, 1)
    peer.close()
  }

  func testNativePhaseProducedDuringOSInactivityIsNotDroppedOrReauthorized() throws {
    let peer = CredentialProtocolTestClient()
    var submissions = 0
    let prompt = IOSCredentialPrompt(purpose: .current) { result in
      if case .success(let input) = result { submissions += 1; input.erase() }
    }
    try peer.present(prompt, flow: .change)
    waitForProtocol { peer.active }
    peer.resignActive()
    prompt.replace(purpose: .set, feedback: .none, completion: { _ in })
    XCTAssertEqual(peer.lastFrame?["purpose"] as? String, "current")
    XCTAssertTrue(peer.registry.requiresCover)
    peer.resume()
    waitForProtocol { peer.active && peer.lastFrame?["purpose"] as? String == "set" }
    XCTAssertEqual(submissions, 0)
    XCTAssertEqual(peer.faults, 0)
    peer.close()
  }

  func testWorkerCannotStartBiometricsBeforeTheExactHiddenACK() throws {
    let peer = CredentialProtocolTestClient()
    peer.holdConceal = true
    let prompt = IOSCredentialPrompt(purpose: .authorize) { _ in }
    try peer.present(prompt, flow: .signingPolicy)
    waitForProtocol { peer.active }
    let permitted = expectation(description: "worker receives exact hidden proof")
    permitted.assertForOverFulfill = true
    DispatchQueue(label: "credential.hidden-proof.worker").async {
      do {
        try prompt.awaitBiometricConcealment(deadline: IOSMonotonicClock.now() + 2, current: { true })
        permitted.fulfill()
      } catch { XCTFail("Exact current hidden proof should permit the original OS call") }
    }
    waitForProtocol { peer.concealedReply != nil }
    XCTAssertTrue(peer.registry.requiresCover)
    let reply = try XCTUnwrap(peer.concealedReply)
    peer.concealedReply = nil; peer.holdConceal = false; reply()
    wait(for: [permitted], timeout: 2)
    peer.close()
  }

  private func waitForProtocol(_ condition: @escaping () -> Bool) {
    let ready = expectation(for: NSPredicate { _, _ in condition() }, evaluatedWith: nil)
    wait(for: [ready], timeout: 2)
  }
}

private final class CredentialNativeParentFixture: UIViewController, IOSCredentialNativeParent {
  var appeared: (() -> Void)?
  var current = true
  var allowsSuccessor = true
  var resumes = 0
  let shield = UIView()
  init() { super.init(nibName: nil, bundle: nil); modalPresentationStyle = .overFullScreen }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  override func viewDidLoad() {
    super.viewDidLoad()
    shield.backgroundColor = .black; shield.frame = view.bounds
    shield.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.addSubview(shield)
  }
  override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); appeared?() }
  var credentialSuccessorIsCurrent: Bool { current }
  func suspendForCredential() throws { shield.isHidden = false; view.accessibilityElementsHidden = true }
  func prepareCredentialSuccessor() -> Bool {
    guard current, allowsSuccessor else { return false }
    shield.isHidden = false; view.accessibilityElementsHidden = true
    return shield.frame.contains(view.bounds) && !view.bounds.isEmpty
  }
  func resumeAfterCredential() { resumes += 1; shield.isHidden = true; view.accessibilityElementsHidden = false }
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
  var covers = 0
  var revocations: [IOSVaultFailure] = []
  var safe = true
  lazy var coordinator = IOSCredentialPresentationCoordinator(generation: 1,
    safe: { [weak self] in self?.safe == true }, cover: { [weak self] in self?.covers += 1 }, coverChanged: {}, fault: { [weak self] in self?.faults += 1 },
    now: { [weak self] in self?.clock ?? 100 },
    send: { [weak self] method, fields, reply in self?.calls.append(.init(method: method, fields: fields, reply: reply)) })

  func frame(feedback: IOSWalletPINFeedback = .none) -> IOSCredentialFrame {
    .init(flow: .unlock, purpose: .unlock, method: .pin, feedback: feedback,
          actions: [.switchToPassword], signing: nil)
  }

  func admit(feedback: IOSWalletPINFeedback = .none, deadline: TimeInterval? = nil) throws -> IOSCredentialPresentationCoordinator.Entry {
    try coordinator.admit(frame: frame(feedback: feedback), current: { [weak self] in
      guard let self else { return false }
      return deadline.map { self.clock < $0 } ?? true
    },
      submit: { [weak self] owned in self?.submissions += 1; owned.erase() },
      action: { [weak self] _ in self?.actions += 1 }, revoke: { [weak self] failure in self?.revocations.append(failure) })
  }

  func call(_ method: String, _ fields: [String: Any]) -> IOSCredentialControlStatus {
    rawCall(method, fields)
  }

  func rawCall(_ method: String, _ arguments: Any) -> IOSCredentialControlStatus {
    let bytes = FlutterStandardMethodCodec.sharedInstance().encode(FlutterMethodCall(methodName: method, arguments: arguments))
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

  func render(_ call: Call, _ surface: String, rendered: Bool = true) {
    var fields = identity(for: call)
    fields["surface"] = surface; fields["rendered"] = rendered
    call.reply(FlutterStandardMethodCodec.sharedInstance().encodeSuccessEnvelope(fields))
    drainAcknowledgementQueue()
  }

  func activate(_ call: Call, accepted: Bool = true) {
    var fields = identity(for: call); fields["accepted"] = accepted
    call.reply(FlutterStandardMethodCodec.sharedInstance().encodeSuccessEnvelope(fields))
    drainAcknowledgementQueue()
  }

  func drainAcknowledgementQueue() {
    let drained = XCTestExpectation(description: "Native acknowledgement queue drained")
    DispatchQueue.main.async { drained.fulfill() }
    XCTAssertEqual(XCTWaiter.wait(for: [drained], timeout: 2), .completed)
  }
}
