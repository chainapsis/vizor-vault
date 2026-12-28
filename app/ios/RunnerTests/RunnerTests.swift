import Flutter
import CoreImage
import LocalAuthentication
import Security
import UIKit
import XCTest
@testable import Runner

class RunnerTests: XCTestCase {
  func testByteSegmentsPreserveBinaryWithoutReadingText() throws {
    func encodeByteSegment(_ bytes: [UInt8], version: Int) -> [UInt8] {
      var raw: [UInt8]
      if version < 10 {
        raw = [0x40 | UInt8(bytes.count >> 4), UInt8((bytes.count & 0x0f) << 4)]
      } else {
        raw = [
          0x40 | UInt8((bytes.count >> 12) & 0x0f),
          UInt8((bytes.count >> 4) & 0xff),
          UInt8((bytes.count & 0x0f) << 4),
        ]
      }
      for value in bytes {
        raw[raw.count - 1] |= value >> 4
        raw.append((value & 0x0f) << 4)
      }
      return raw
    }

    for (version, expected) in [
      (1, [UInt8]([8])),
      (40, [UInt8]([8]) + (1..<1200).map { UInt8(truncatingIfNeeded: $0) }),
      (4, [UInt8]([8, 1, 16, 4, 0, 255, 128])),
      (10, [UInt8]([8, 1, 16, 4, 0, 255, 128])),
      (12, [UInt8]([8, 1, 16, 4]) + (0..<254).map { UInt8(($0 * 37 + 255) & 0xff) }),
    ] {
      var payload = encodeByteSegment(expected, version: version)
      var textReads = 0
      func read(_ data: [UInt8], fallback: String? = "u1unexpected") throws -> IOSQrPayload? {
        let descriptor = try XCTUnwrap(CIQRCodeDescriptor(
          payload: Data(data), symbolVersion: version, maskPattern: 0, errorCorrectionLevel: .levelM))
        return IOSQrPayload.read(descriptor, text: {
          textReads += 1
          return fallback
        }())
      }
      let frame = try XCTUnwrap(read(payload))
      XCTAssertEqual(frame.withBytes { Array($0) }, expected)
      XCTAssertEqual(textReads, 0, "Binary frame at version \(version) must not evaluate text")

      XCTAssertNil(try read(Array(payload.dropLast())))
      XCTAssertEqual(textReads, 0, "Truncated binary frame at version \(version) must not evaluate text")

      payload[payload.count - 1] |= 4
      XCTAssertNil(try read(payload))
      XCTAssertEqual(textReads, 0, "Bad binary terminator at version \(version) must not evaluate text")
    }

    // Non-0x08 byte segment and nil descriptor fall through to lazy text exactly once.
    let addressBytes = Array("u1test".utf8)
    let addressDescriptor = try XCTUnwrap(CIQRCodeDescriptor(
      payload: Data(encodeByteSegment(addressBytes, version: 4)),
      symbolVersion: 4, maskPattern: 0, errorCorrectionLevel: .levelM))
    var addressReads = 0
    let descriptorAddress = try XCTUnwrap(IOSQrPayload.read(addressDescriptor, text: {
      addressReads += 1
      return "u1test"
    }()))
    XCTAssertEqual(addressReads, 1)
    XCTAssertEqual(descriptorAddress.withBytes { Array($0) }, addressBytes)

    var plainReads = 0
    let plainAddress = try XCTUnwrap(IOSQrPayload.read(nil, text: {
      plainReads += 1
      return "u1test"
    }()))
    XCTAssertEqual(plainReads, 1)
    XCTAssertEqual(plainAddress.withBytes { Array($0) }, addressBytes)

    var binaryPrefixTextReads = 0
    XCTAssertNil(IOSQrPayload.read(nil, text: {
      binaryPrefixTextReads += 1
      return "\u{8}not-a-byte-segment"
    }()))
    XCTAssertEqual(binaryPrefixTextReads, 1)
  }

  func testCleanPassphraseAccountRetirementDoesNotReportStorageFailure() {
    XCTAssertEqual(IOSPassphraseAccountInputOwner.outcomeFailure(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_CLOSED), .cancelled)
    XCTAssertEqual(IOSPassphraseAccountInputOwner.outcomeFailure(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_ABSENT), .cancelled)
    XCTAssertEqual(IOSPassphraseAccountInputOwner.outcomeFailure(VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STORAGE), .storage)
  }

  func testScreenLockAdviceIsConfigurationOnlyAndUnknownOnOtherFailures() {
    XCTAssertEqual(IOSScreenLockAdvice.response(available: true, error: nil)["state"] as? String, "set")
    let absent = NSError(domain: LAError.errorDomain, code: LAError.passcodeNotSet.rawValue)
    XCTAssertEqual(IOSScreenLockAdvice.response(available: false, error: absent)["state"] as? String, "notSet")
    for error in [nil, NSError(domain: LAError.errorDomain, code: LAError.biometryNotAvailable.rawValue),
                  NSError(domain: "other", code: LAError.passcodeNotSet.rawValue)] {
      let reply = IOSScreenLockAdvice.response(available: false, error: error)
      XCTAssertEqual(reply["state"] as? String, "unknown")
      XCTAssertEqual(reply["version"] as? Int, 1)
      XCTAssertEqual(Set(reply.keys), ["version", "state"])
    }
  }

  func testQrFrameValidationAcceptsOnlyLowercaseHandle() {
    XCTAssertTrue(IOSQrFrameValidator.isValidHandle(String(repeating: "a", count: 64)))
    XCTAssertFalse(IOSQrFrameValidator.isValidHandle(String(repeating: "A", count: 64)))
    XCTAssertFalse(IOSQrFrameValidator.isValidHandle(String(repeating: "a", count: 63)))
  }

  func testUnifiedStatusRequiresExactKeysBooleanAndValidHandle() throws {
    let handle = String(repeating: "a", count: 64)
    for status in ["unifiedCandidate", "unifiedUnsupported", "unifiedPaused"] {
      let value: [String: Any] = ["ok": true, "handle": handle, "status": status]
      let data = try JSONSerialization.data(withJSONObject: value)
      XCTAssertEqual(IOSQrCameraResponse.classify(data), status == "unifiedCandidate" ? .terminal : .progress)
      XCTAssertEqual(IOSQrCameraResponse.platformPublication(data, unifiedCaptureOrigin: false), .suppress)
      for (key, replacement) in [("ok", 1 as Any), ("extra", 0), ("handle", handle.uppercased())] {
        var malformed = value
        malformed[key] = replacement
        let bytes = try JSONSerialization.data(withJSONObject: malformed)
        XCTAssertEqual(IOSQrCameraResponse.classify(bytes), .invalid)
        XCTAssertEqual(IOSQrCameraResponse.platformPublication(bytes, unifiedCaptureOrigin: true), .publish)
      }
    }
  }

  func testUnifiedOriginPublishesOnlyPlatformErrors() throws {
    let handle = String(repeating: "a", count: 64)
    let progress = try JSONSerialization.data(withJSONObject: [
      "ok": true, "handle": handle, "status": "incomplete",
      "uniqueFragments": 1, "expectedFragments": 2,
    ])
    let ready = try JSONSerialization.data(withJSONObject: [
      "ok": true, "handle": handle, "status": "sharedSpendAccepted",
    ])

    XCTAssertEqual(
      IOSQrCameraResponse.platformPublication(progress, unifiedCaptureOrigin: true),
      .suppress)
    XCTAssertEqual(
      IOSQrCameraResponse.platformPublication(ready, unifiedCaptureOrigin: true),
      .suppress)
    XCTAssertEqual(
      IOSQrCameraResponse.platformPublication(
        IOSQrCameraResponse.error("camera_resource_limit"), unifiedCaptureOrigin: true),
      .publish)
    XCTAssertEqual(
      IOSQrCameraResponse.platformPublication(
        IOSQrCameraResponse.error("camera_inactive"), unifiedCaptureOrigin: true),
      .publish)
  }

  func testDirectOriginPublishesResponsesAndMalformedDataIsNeverSuppressed() throws {
    let handle = String(repeating: "b", count: 64)
    let progress = try JSONSerialization.data(withJSONObject: [
      "ok": true, "handle": handle, "status": "duplicate",
      "uniqueFragments": 1, "expectedFragments": 2,
    ])
    let ready = try JSONSerialization.data(withJSONObject: [
      "ok": true, "handle": handle, "status": "sharedSpendAccepted",
    ])
    let error = IOSQrCameraResponse.error("camera_native")

    for response in [progress, ready, error] {
      XCTAssertEqual(
        IOSQrCameraResponse.platformPublication(response, unifiedCaptureOrigin: false),
        .publish)
    }
    for malformed in [Data(), Data(#"{"ok":true}"#.utf8), Data(#"{"ok":1}"#.utf8)] {
      XCTAssertEqual(
        IOSQrCameraResponse.platformPublication(malformed, unifiedCaptureOrigin: true),
        .publish)
    }
  }

  func testPlatformPublicationRoutesAndAcknowledgesEveryResponseExactlyOnce() throws {
    let progress = try JSONSerialization.data(withJSONObject: [
      "ok": true,
      "handle": String(repeating: "c", count: 64),
      "status": "incomplete",
      "uniqueFragments": 1,
      "expectedFragments": 2,
    ])
    let responses: [(Data, Bool, Int)] = [
      (progress, true, 0),
      (IOSQrCameraResponse.error("camera_resource_limit"), true, 1),
      (IOSQrCameraResponse.error("camera_inactive"), true, 1),
      (progress, false, 1),
      (Data(#"{"ok":true}"#.utf8), true, 1),
    ]

    for (response, unifiedCaptureOrigin, expectedPlatformResults) in responses {
      var platformResults = 0
      var deliveries = 0
      IOSQrCameraResponse.routePlatformPublication(
        response, unifiedCaptureOrigin: unifiedCaptureOrigin,
        delivered: { deliveries += 1 }
      ) { delivered in
        platformResults += 1
        delivered()
      }
      XCTAssertEqual(platformResults, expectedPlatformResults)
      XCTAssertEqual(deliveries, 1)
    }
  }

  func testQrCoordinatorDropsConcurrentFrameAndContinuesAfterProgress() {
    var submitted: [String] = []
    var completions: [(Data, UInt64) -> Void] = []
    var deliveryCompletions: [() -> Void] = []
    var deliveredClaims: [(UInt64, Bool)] = []
    var emitted: [Data] = []
    var releases = 0
    var stops = 0
    let coordinator = IOSQrFrameCoordinator(
      submit: { fragment, completion in
        submitted.append(fragment.withBytes { String(decoding: $0, as: UTF8.self) })
        completions.append(completion)
      },
      deliver: { claim, delivered in
        deliveredClaims.append((claim, delivered))
      },
      emit: { response, delivered in
        emitted.append(response)
        deliveryCompletions.append(delivered)
      },
      stop: { stops += 1 },
      stopAddress: { $0() }
    )

    coordinator.receive(IOSQrPayload(bytes: Array("first".utf8))) { releases += 1 }
    coordinator.receive(IOSQrPayload(bytes: Array("dropped".utf8))) { releases += 1 }
    XCTAssertEqual(submitted, ["first"])
    XCTAssertEqual(releases, 1)
    completions.removeFirst()(Data(#"{"ok":true,"handle":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","status":"incomplete","uniqueFragments":1,"expectedFragments":2}"#.utf8), 7)
    XCTAssertEqual(emitted.count, 1)
    XCTAssertTrue(deliveredClaims.isEmpty)

    XCTAssertTrue(coordinator.resumeTransferred(), "Foreground resume preserves an outstanding frame acknowledgment")
    coordinator.receive(IOSQrPayload(bytes: Array("dropped-before-delivery-ack".utf8))) { releases += 1 }
    XCTAssertEqual(submitted, ["first"])
    XCTAssertEqual(releases, 2)
    deliveryCompletions.removeFirst()()
    XCTAssertEqual(deliveredClaims.count, 1)
    XCTAssertEqual(deliveredClaims[0].0, 7)
    XCTAssertEqual(deliveredClaims[0].1, true)
    XCTAssertEqual(releases, 3)

    coordinator.receive(IOSQrPayload(bytes: Array("second".utf8))) { releases += 1 }
    XCTAssertEqual(submitted, ["first", "second"])
    XCTAssertEqual(stops, 0)
  }

  func testQrCoordinatorStopsAfterFinalReviewAndSuppressesLateCallback() {
    let finalResponse = Data(#"{"ok":true,"handle":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","review":{}}"#.utf8)
    var completions: [(Data, UInt64) -> Void] = []
    var emitted: [Data] = []
    var stops = 0
    let coordinator = IOSQrFrameCoordinator(
      submit: { _, completion in completions.append(completion) },
      emit: { response, delivered in
        emitted.append(response)
        delivered()
      },
      stop: { stops += 1 },
      stopAddress: { $0() }
    )

    coordinator.receive(IOSQrPayload(bytes: Array("final".utf8)))
    completions.removeFirst()(finalResponse, 1)
    coordinator.receive(IOSQrPayload(bytes: Array("ignored".utf8)))
    XCTAssertEqual(emitted.count, 1)
    XCTAssertEqual(emitted[0], finalResponse)
    XCTAssertEqual(stops, 1)

    let lateCoordinator = IOSQrFrameCoordinator(
      submit: { _, completion in completions.append(completion) },
      emit: { response, delivered in
        emitted.append(response)
        delivered()
      },
      stop: { stops += 1 },
      stopAddress: { $0() }
    )
    var lateReleases = 0
    lateCoordinator.receive(IOSQrPayload(bytes: Array("late".utf8))) { lateReleases += 1 }
    lateCoordinator.invalidate()
    XCTAssertEqual(lateReleases, 1)
    completions.removeFirst()(finalResponse, 2)
    XCTAssertEqual(lateReleases, 1)
    XCTAssertEqual(emitted.count, 1)
    XCTAssertEqual(stops, 1)
  }

  func testAddressAcceptanceReleasesFrameAndWaitsForActualStopBeforeDelivery() {
    let handle = String(repeating: "a", count: 64)
    let accepted = try! JSONSerialization.data(withJSONObject: ["ok": true, "handle": handle, "status": "addressAccepted"])
    var finishStop: (() -> Void)?
    var releases = 0, deliveries = 0
    let coordinator = IOSQrFrameCoordinator(submit: { _, done in done(accepted, 1) },
      emit: { _, done in deliveries += 1; done() }, stop: { XCTFail("Address needs acknowledged stop") },
      stopAddress: { finishStop = $0 })
    coordinator.receive(IOSQrPayload(bytes: Array("plain-public-address".utf8))) { releases += 1 }
    XCTAssertEqual(releases, 1)
    XCTAssertEqual(deliveries, 0)
    finishStop?()
    XCTAssertEqual(deliveries, 1)
    finishStop?()
    XCTAssertEqual(deliveries, 1)
  }

  func testAddressStopCompletionAfterLifecycleInvalidationCannotDeliverAcceptance() {
    let accepted = try! JSONSerialization.data(withJSONObject: ["ok": true, "handle": String(repeating: "a", count: 64), "status": "addressAccepted"])
    var finishStop: (() -> Void)?
    var deliveries = 0, releases = 0
    let coordinator = IOSQrFrameCoordinator(submit: { _, done in done(accepted, 1) },
      emit: { _, _ in deliveries += 1 }, stop: {}, stopAddress: { finishStop = $0 })
    coordinator.receive(IOSQrPayload(bytes: Array("plain-public-address".utf8))) { releases += 1 }
    coordinator.invalidate()
    finishStop?()
    XCTAssertEqual(releases, 1)
    XCTAssertEqual(deliveries, 0)
  }

  func testAcceptedAddressResultDroppedWhenPhysicalCloseFails() throws {
    let accepted = try JSONSerialization.data(withJSONObject: [
      "ok": true, "handle": String(repeating: "a", count: 64), "status": "addressAccepted",
    ])
    var finishStop: (() -> Void)?
    var deliveries = 0, releases = 0
    let coordinator = IOSQrFrameCoordinator(
      submit: { _, done in done(accepted, 1) },
      emit: { _, _ in deliveries += 1 },
      stop: { XCTFail("Address needs acknowledged physical stop") },
      stopAddress: { finishStop = $0 })
    coordinator.receive(IOSQrPayload(bytes: Array("plain-public-address".utf8))) { releases += 1 }
    XCTAssertEqual(releases, 1)
    XCTAssertEqual(deliveries, 0)
    // A failed physical close invalidates the coordinator instead of completing
    // the address stop, so the pending acceptance is dropped.
    coordinator.invalidate()
    finishStop?()
    XCTAssertEqual(deliveries, 0)
  }

  func testAcceptedAddressResultSurvivesCancelDuringClose() throws {
    let accepted = try JSONSerialization.data(withJSONObject: [
      "ok": true, "handle": String(repeating: "a", count: 64), "status": "addressAccepted",
    ])
    var finishStop: (() -> Void)?
    var deliveries = 0, releases = 0
    let coordinator = IOSQrFrameCoordinator(
      submit: { _, done in done(accepted, 1) },
      emit: { _, done in deliveries += 1; done() },
      stop: { XCTFail("Address needs acknowledged physical stop") },
      stopAddress: { finishStop = $0 })
    coordinator.receive(IOSQrPayload(bytes: Array("plain-public-address".utf8))) { releases += 1 }
    XCTAssertEqual(releases, 1)
    // The native cancel path does not invalidate the frame coordinator while
    // the terminal physical close is still pending.
    XCTAssertEqual(deliveries, 0)
    finishStop?()
    finishStop?()
    XCTAssertEqual(deliveries, 1)
  }

  func testSharedSpendAcceptanceWaitsForPhysicalStopBeforeDelivery() {
    let handle = String(repeating: "b", count: 64)
    let accepted = try! JSONSerialization.data(withJSONObject: [
      "ok": true, "handle": handle, "status": "sharedSpendAccepted",
    ])
    var finishStop: (() -> Void)?
    var releases = 0, deliveries = 0
    let coordinator = IOSQrFrameCoordinator(
      submit: { _, done in done(accepted, 1) },
      emit: { _, done in deliveries += 1; done() },
      stop: { XCTFail("Shared spend needs acknowledged physical stop") },
      stopAddress: { _ in XCTFail("Shared spend must not use address stop") },
      stopSharedSpend: { finishStop = $0 }
    )
    coordinator.receive(IOSQrPayload(bytes: Array("shared-spend".utf8))) { releases += 1 }
    XCTAssertEqual(releases, 1)
    XCTAssertEqual(deliveries, 0)
    finishStop?()
    XCTAssertEqual(deliveries, 1)
    finishStop?()
    XCTAssertEqual(deliveries, 1)
  }

  func testUnifiedTransferCannotResumeBeforeSourceFenceCompletion() {
    let accepted = try! JSONSerialization.data(withJSONObject: [
      "ok": true, "handle": String(repeating: "b", count: 64),
      "status": "unifiedCandidate",
    ])
    var finishFence: (() -> Void)?
    let coordinator = IOSQrFrameCoordinator(
      submit: { _, done in done(accepted, 1) },
      emit: { _, done in done() },
      stop: {},
      stopAddress: { _ in },
      stopUnified: { finishFence = $0 }
    )
    coordinator.receive(IOSQrPayload(bytes: Array("unified".utf8)))
    XCTAssertFalse(coordinator.canResumeTransferred)
    XCTAssertFalse(coordinator.resumeTransferred())
    finishFence?()
    XCTAssertTrue(coordinator.canResumeTransferred)
    XCTAssertTrue(coordinator.resumeTransferred())
    XCTAssertFalse(coordinator.canResumeTransferred)
  }

  func testSharedSpendPhysicalStopRetainsOwnerUntilConfirmationAndReleasesOnlyOnFailure() {
    var ownerCurrent = true
    var finishPhysicalStop: (() -> Void)?
    var events: [String] = []
    IOSQrTerminalCameraStop.sharedSpend(
      stopPhysical: { completion in
        events.append("stop-requested")
        finishPhysicalStop = completion
      },
      confirmStopped: {
        XCTAssertTrue(ownerCurrent)
        events.append("confirmed")
        ownerCurrent = false
        return true
      },
      releaseOnFailure: { XCTFail("Confirmed owner must be consumed, not released") },
      completion: { XCTAssertTrue($0); events.append("completed") }
    )
    XCTAssertTrue(ownerCurrent)
    XCTAssertEqual(events, ["stop-requested"])
    finishPhysicalStop?()
    XCTAssertEqual(events, ["stop-requested", "confirmed", "completed"])

    ownerCurrent = true
    IOSQrTerminalCameraStop.sharedSpend(
      stopPhysical: { $0() },
      confirmStopped: { events.append("rejected"); return false },
      releaseOnFailure: { ownerCurrent = false; events.append("released") },
      completion: { XCTAssertFalse($0); events.append("failed") }
    )
    XCTAssertFalse(ownerCurrent)
    XCTAssertEqual(events.suffix(3), ["rejected", "released", "failed"])
  }

  func testQrFrameAdmissionAllowsOnlyOneFrameUntilReleaseAndNeverReopensAfterClose() {
    let admission = IOSQrFrameAdmission()
    XCTAssertTrue(admission.acquire())
    XCTAssertFalse(admission.acquire())

    admission.release()
    XCTAssertTrue(admission.acquire())

    admission.close()
    admission.release()
    XCTAssertFalse(admission.acquire())
  }

  func testQrCaptureLifecycleSkipsStartWhenAlreadyClosed() {
    let lifecycle = IOSQrCaptureLifecycle()
    var events: [String] = []
    XCTAssertTrue(lifecycle.close())

    lifecycle.start(
      startRunning: { events.append("start") },
      isRunning: { true },
      stopRunning: { events.append("stop") }
    )

    XCTAssertEqual(events, [])
  }

  func testQrCaptureLifecycleStopsInlineWhenClosedDuringBlockingStart() {
    let lifecycle = IOSQrCaptureLifecycle()
    var events: [String] = []

    lifecycle.start(
      startRunning: {
        events.append("start")
        XCTAssertTrue(lifecycle.close())
        events.append("start-returned")
      },
      isRunning: { true },
      stopRunning: { events.append("stop") }
    )
    events.append("lifecycle-returned")

    XCTAssertEqual(events, ["start", "start-returned", "stop", "lifecycle-returned"])
  }

  #if targetEnvironment(simulator)
    func testCapabilityProbeReturnsUnverifiedSimulatorProfile() throws {
      let response = IOSCapabilityProbe.run().asDictionary
      XCTAssertEqual(response["platform"] as? String, "ios")
      XCTAssertEqual(response["status"] as? String, "unverified")
      XCTAssertEqual(response["physicalValidation"] as? Bool, false)
      let profiles = try XCTUnwrap(response["profiles"] as? [[String: Any]])
      XCTAssertEqual(profiles.count, 1)
      XCTAssertEqual(profiles.first?["id"] as? String, "ios-keychain-device-passcode")
      XCTAssertEqual(profiles.first?["status"] as? String, "unverified")
    }
  #endif

  func testSimulatorResultIsAlwaysUnverified() {
    let report = IOSCapabilityClassifier.classify(
      isSimulator: true,
      randomStatus: errSecSuccess,
      preflightCleanupStatus: errSecSuccess,
      addStatus: errSecSuccess,
      cleanupStatus: errSecSuccess
    )

    XCTAssertEqual(report.status, .unverified)
    XCTAssertEqual(report.profileStatus, .unverified)
  }

  func testPhysicalRuntimeNeedsEveryKeychainProbeStep() {
    let report = IOSCapabilityClassifier.classify(
      isSimulator: false,
      randomStatus: errSecSuccess,
      preflightCleanupStatus: errSecSuccess,
      addStatus: errSecSuccess,
      cleanupStatus: errSecSuccess
    )

    XCTAssertEqual(report.status, .available)
    XCTAssertFalse(report.asDictionary["physicalValidation"] as? Bool ?? true)
    let profiles = report.asDictionary["profiles"] as? [[String: Any]]
    XCTAssertEqual(profiles?.first?["id"] as? String, "ios-keychain-device-passcode")
  }

  func testCleanupFailureIsUnverifiedAndDoesNotClaimRemoval() {
    let report = IOSCapabilityClassifier.classify(
      isSimulator: false,
      randomStatus: errSecSuccess,
      preflightCleanupStatus: errSecSuccess,
      addStatus: errSecSuccess,
      cleanupStatus: errSecInteractionNotAllowed
    )

    XCTAssertEqual(report.status, .unverified)
    XCTAssertEqual(report.profileStatus, .unverified)
    XCTAssertTrue(report.profileReason.contains("remove"))
    XCTAssertTrue(report.details[0].contains("not confirmed"))
  }

  func testRandomFailureIsReportedAtRandomStage() {
    let report = IOSCapabilityClassifier.classify(
      isSimulator: false,
      randomStatus: errSecNotAvailable,
      preflightCleanupStatus: errSecSuccess,
      addStatus: errSecSuccess,
      cleanupStatus: errSecSuccess
    )

    XCTAssertEqual(report.status, .unverified)
    XCTAssertTrue(report.profileReason.contains("synthetic probe bytes"))
  }

  func testAddFailureIsUnverifiedAndReportedAtAddStage() {
    let report = IOSCapabilityClassifier.classify(
      isSimulator: false,
      randomStatus: errSecSuccess,
      preflightCleanupStatus: errSecSuccess,
      addStatus: errSecInteractionNotAllowed,
      cleanupStatus: errSecSuccess
    )

    XCTAssertEqual(report.status, .unverified)
    XCTAssertTrue(report.profileReason.contains("protected Keychain item"))
  }

  func testKeychainUnavailableAddFailureIsUnsupported() {
    let report = IOSCapabilityClassifier.classify(
      isSimulator: false,
      randomStatus: errSecSuccess,
      preflightCleanupStatus: errSecSuccess,
      addStatus: errSecAuthFailed,
      cleanupStatus: errSecSuccess
    )

    XCTAssertEqual(report.status, .unsupported)
    XCTAssertTrue(report.profileReason.contains("Keychain item"))
  }

  func testPreviousProbeCleanupFailureIsUnverifiedAndReported() {
    let report = IOSCapabilityClassifier.classify(
      isSimulator: false,
      randomStatus: errSecSuccess,
      preflightCleanupStatus: errSecInteractionNotAllowed,
      addStatus: errSecSuccess,
      cleanupStatus: errSecSuccess
    )

    XCTAssertEqual(report.status, .unverified)
    XCTAssertTrue(report.profileReason.contains("earlier probe"))
  }

  func testLifecycleTicketsAreInvalidatedBeforeResetAndAcrossReactivation() {
    let gate = IOSLifecycleGate()

    XCTAssertNil(gate.ticketIfActive())
    gate.didBecomeActive()
    let firstTicket = try! XCTUnwrap(gate.ticketIfActive())
    XCTAssertTrue(gate.isCurrent(firstTicket))

    gate.didBecomeInactive()
    XCTAssertFalse(gate.isCurrent(firstTicket))
    XCTAssertNil(gate.ticketIfActive())

    gate.didBecomeActive()
    let secondTicket = try! XCTUnwrap(gate.ticketIfActive())
    XCTAssertFalse(gate.isCurrent(firstTicket))
    XCTAssertTrue(gate.isCurrent(secondTicket))
  }
}
