import Flutter
import LocalAuthentication
import Security
import UIKit
import XCTest
@testable import Runner

class RunnerTests: XCTestCase {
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

  func testQrFrameValidationAcceptsOnlyBoundedAsciiAndLowercaseHandle() {
    XCTAssertTrue(IOSQrFrameValidator.isValidHandle(String(repeating: "a", count: 64)))
    XCTAssertFalse(IOSQrFrameValidator.isValidHandle(String(repeating: "A", count: 64)))
    XCTAssertFalse(IOSQrFrameValidator.isValidHandle(String(repeating: "a", count: 63)))
    XCTAssertTrue(IOSQrFrameValidator.isValidFragment("ur:bytes/example"))
    XCTAssertFalse(IOSQrFrameValidator.isValidFragment("ur:bytes/café"))
    XCTAssertFalse(IOSQrFrameValidator.isValidFragment(String(repeating: "a", count: 4097)))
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
    var completions: [(Data) -> Void] = []
    var deliveryCompletions: [() -> Void] = []
    var emitted: [Data] = []
    var releases = 0
    var stops = 0
    let coordinator = IOSQrFrameCoordinator(
      submit: { fragment, completion in
        submitted.append(fragment)
        completions.append(completion)
      },
      emit: { response, delivered in
        emitted.append(response)
        deliveryCompletions.append(delivered)
      },
      stop: { stops += 1 },
      stopAddress: { $0() }
    )

    coordinator.receive("ur:bytes/first") { releases += 1 }
    coordinator.receive("ur:bytes/dropped") { releases += 1 }
    XCTAssertEqual(submitted, ["ur:bytes/first"])
    XCTAssertEqual(releases, 1)
    completions.removeFirst()(Data(#"{"ok":true,"handle":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","status":"incomplete","uniqueFragments":1,"expectedFragments":2}"#.utf8))
    XCTAssertEqual(emitted.count, 1)

    coordinator.receive("ur:bytes/dropped-before-delivery-ack") { releases += 1 }
    XCTAssertEqual(submitted, ["ur:bytes/first"])
    XCTAssertEqual(releases, 2)
    deliveryCompletions.removeFirst()()
    XCTAssertEqual(releases, 3)

    coordinator.receive("ur:bytes/second") { releases += 1 }
    XCTAssertEqual(submitted, ["ur:bytes/first", "ur:bytes/second"])
    XCTAssertEqual(stops, 0)
  }

  func testQrCoordinatorRereadsTheSameFragmentAfterAPausedFrame() {
    let handle = String(repeating: "a", count: 64)
    var submitted: [String] = []
    var completions: [(Data) -> Void] = []
    var deliveries: [() -> Void] = []
    var releases = 0
    var stops = 0
    let coordinator = IOSQrFrameCoordinator(
      submit: { fragment, completion in
        submitted.append(fragment)
        completions.append(completion)
      },
      emit: { _, delivered in deliveries.append(delivered) },
      stop: { stops += 1 },
      stopAddress: { $0() }
    )

    coordinator.receive("ur:bytes/static") { releases += 1 }
    completions.removeFirst()(IOSQrCameraResponse.unifiedPaused(handle: handle))
    deliveries.removeFirst()()
    coordinator.receive("ur:bytes/static") { releases += 1 }
    XCTAssertEqual(submitted, ["ur:bytes/static", "ur:bytes/static"])

    // A consumed (progress) frame still drops its consecutive duplicate.
    completions.removeFirst()(Data(#"{"ok":true,"handle":"\#(handle)","status":"incomplete","uniqueFragments":1,"expectedFragments":2}"#.utf8))
    deliveries.removeFirst()()
    coordinator.receive("ur:bytes/static") { releases += 1 }
    XCTAssertEqual(submitted, ["ur:bytes/static", "ur:bytes/static"])
    XCTAssertEqual(releases, 3)
    XCTAssertEqual(stops, 0)
  }

  func testQrCoordinatorDropsOnlyConsecutiveDuplicatesAndReleasesEveryCapture() {
    let progress = Data(#"{"ok":true,"handle":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","status":"incomplete","uniqueFragments":1,"expectedFragments":2}"#.utf8)
    let admission = IOSQrFrameAdmission()
    var submitted: [String] = []
    var deliveries = 0, releases = 0
    let coordinator = IOSQrFrameCoordinator(
      submit: { fragment, done in submitted.append(fragment); done(progress) },
      emit: { _, done in deliveries += 1; done() },
      stop: { XCTFail("Duplicates do not end capture") }, stopAddress: { $0() }
    )
    func capture(_ fragment: String) {
      XCTAssertTrue(admission.acquire(), "Every duplicate must release the camera slot")
      coordinator.receive(fragment) { releases += 1; admission.release() }
    }
    capture("ur:bytes/first")
    for _ in 0..<512 { capture("ur:bytes/first") }
    XCTAssertEqual(submitted, ["ur:bytes/first"])
    XCTAssertEqual(deliveries, 1)
    XCTAssertEqual(releases, 513)
    capture("ur:bytes/second")
    // Either case is the same UR.
    capture("UR:BYTES/SECOND")
    capture("UR:BYTES/FIRST")
    XCTAssertEqual(submitted, ["ur:bytes/first", "ur:bytes/second", "ur:bytes/first"])
    XCTAssertEqual(deliveries, 3, "Nonconsecutive repeats still reach native admission")
    XCTAssertEqual(releases, 516)
    coordinator.invalidate()
    admission.close()
  }

  func testQrDuplicateFilterPreservesNativeAndDeliveryBackpressure() {
    let progress = Data(#"{"ok":true,"handle":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","status":"incomplete","uniqueFragments":1,"expectedFragments":2}"#.utf8)
    var submitted: [String] = []
    var nativeCallbacks: [(Data) -> Void] = []
    var deliveryCallbacks: [() -> Void] = []
    var releases = 0
    let coordinator = IOSQrFrameCoordinator(
      submit: { fragment, done in submitted.append(fragment); nativeCallbacks.append(done) },
      emit: { _, done in deliveryCallbacks.append(done) },
      stop: { XCTFail("Busy and duplicate frames do not stop capture") }, stopAddress: { $0() }
    )
    coordinator.receive("ur:bytes/first") { releases += 1 }
    coordinator.receive("ur:bytes/second") { releases += 1 }
    XCTAssertEqual(releases, 1)
    XCTAssertEqual(submitted, ["ur:bytes/first"])
    nativeCallbacks.removeFirst()(progress)
    coordinator.receive("ur:bytes/second") { releases += 1 }
    XCTAssertEqual(releases, 2, "Native completion alone does not release delivery backpressure")
    XCTAssertEqual(submitted.count, 1)
    let delivered = deliveryCallbacks.removeFirst()
    delivered()
    delivered()
    XCTAssertEqual(releases, 3, "An acknowledged frame releases exactly once")
    coordinator.receive("ur:bytes/first") { releases += 1 }
    XCTAssertEqual(releases, 4)
    XCTAssertEqual(submitted.count, 1, "Busy frames cannot overwrite duplicate history")
    coordinator.receive("ur:bytes/second") { releases += 1 }
    XCTAssertEqual(submitted, ["ur:bytes/first", "ur:bytes/second"])
    XCTAssertEqual(releases, 4)
    coordinator.invalidate()
    XCTAssertEqual(releases, 5)
    nativeCallbacks.removeFirst()(progress)
    XCTAssertEqual(releases, 5, "A late callback cannot release an invalidated frame twice")
    XCTAssertTrue(deliveryCallbacks.isEmpty)
  }

  func testQrDuplicateHistoryIsScopedToCaptureAndCannotCrossInvalidation() {
    let progress = Data(#"{"ok":true,"handle":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","status":"incomplete","uniqueFragments":1,"expectedFragments":2}"#.utf8)
    var oldCallback: ((Data) -> Void)?
    var oldReleases = 0, newReleases = 0, newSubmissions = 0
    var old: IOSQrFrameCoordinator? = IOSQrFrameCoordinator(
      submit: { _, done in oldCallback = done },
      emit: { _, _ in XCTFail("Invalidated capture cannot deliver a late response") },
      stop: {}, stopAddress: { $0() }
    )
    weak var releasedCapture: IOSQrFrameCoordinator?
    releasedCapture = old
    old!.receive("ur:bytes/same") { oldReleases += 1 }
    old!.invalidate()
    XCTAssertEqual(oldReleases, 1)
    old!.receive("ur:bytes/same") { oldReleases += 1 }
    XCTAssertEqual(oldReleases, 2, "Invalidation never reopens an old capture")
    old = nil
    XCTAssertNil(releasedCapture, "Duplicate history cannot retain its capture")
    let replacement = IOSQrFrameCoordinator(
      submit: { _, done in newSubmissions += 1; done(progress) },
      emit: { _, done in done() }, stop: {}, stopAddress: { $0() }
    )
    replacement.receive("ur:bytes/same") { newReleases += 1 }
    XCTAssertEqual(newSubmissions, 1, "A fresh capture accepts the previous capture's last fragment")
    oldCallback?(progress)
    replacement.receive("ur:bytes/same") { newReleases += 1 }
    XCTAssertEqual(newSubmissions, 1)
    XCTAssertEqual(newReleases, 2)
    XCTAssertEqual(oldReleases, 2)
    replacement.invalidate()
  }

  func testQrCoordinatorStopsAfterFinalReviewAndSuppressesLateCallback() {
    let finalResponse = Data(#"{"ok":true,"handle":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","review":{}}"#.utf8)
    var completions: [(Data) -> Void] = []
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

    coordinator.receive("ur:bytes/final")
    completions.removeFirst()(finalResponse)
    coordinator.receive("ur:bytes/ignored")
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
    lateCoordinator.receive("ur:bytes/late") { lateReleases += 1 }
    lateCoordinator.invalidate()
    XCTAssertEqual(lateReleases, 1)
    completions.removeFirst()(finalResponse)
    XCTAssertEqual(lateReleases, 1)
    XCTAssertEqual(emitted.count, 1)
    XCTAssertEqual(stops, 1)
  }

  func testQrCoordinatorRejectsInvalidFrameWithoutSubmittingPayload() {
    var submissions = 0
    var emitted: [Data] = []
    var stops = 0
    let coordinator = IOSQrFrameCoordinator(
      submit: { _, _ in submissions += 1 },
      emit: { response, delivered in
        emitted.append(response)
        delivered()
      },
      stop: { stops += 1 },
      stopAddress: { $0() }
    )

    coordinator.receive("ur:bytes/café")
    XCTAssertEqual(submissions, 0)
    XCTAssertEqual(stops, 1)
    let object = try! XCTUnwrap(
      try! JSONSerialization.jsonObject(with: emitted[0]) as? [String: Any]
    )
    XCTAssertEqual(object["error"] as? String, "camera_invalid_frame")
  }

  func testQrCoordinatorKeepsUnifiedAndAddressScansAliveAfterNonASCIIFrame() {
    let handle = String(repeating: "b", count: 64)
    let unsupported = try! JSONSerialization.data(
      withJSONObject: ["ok": true, "handle": handle, "status": "unifiedUnsupported"])
    var submitted: [String] = []
    var emitted: [Data] = []
    var stops = 0
    var releases = 0
    let unified = IOSQrFrameCoordinator(
      submit: { fragment, done in submitted.append(fragment); done(unsupported) },
      emit: { response, delivered in emitted.append(response); delivered() },
      stop: { stops += 1 }, stopAddress: { $0() },
      nonASCIIFrame: { .submit })
    unified.receive("한글 QR", release: { releases += 1 })
    unified.receive("ur:bytes/next", release: { releases += 1 })
    XCTAssertEqual(submitted, ["한글 QR", "ur:bytes/next"],
      "Unified intake owns the unsupported-QR guidance and keeps scanning")
    XCTAssertEqual(stops, 0)
    XCTAssertEqual(releases, 2)
    XCTAssertEqual(emitted.map(IOSQrCameraResponse.classify), [.progress, .progress])

    var addressSubmissions: [String] = []
    var addressEmits = 0
    var addressReleases = 0
    let address = IOSQrFrameCoordinator(
      submit: { fragment, done in
        addressSubmissions.append(fragment)
        done(try! JSONSerialization.data(
          withJSONObject: ["ok": true, "handle": handle, "status": "addressInvalid"]))
      },
      emit: { _, delivered in addressEmits += 1; delivered() },
      stop: { XCTFail("A non-ASCII address frame must not stop scanning") },
      stopAddress: { $0() },
      nonASCIIFrame: { .ignore })
    address.receive("zs1é", release: { addressReleases += 1 })
    XCTAssertTrue(addressSubmissions.isEmpty)
    XCTAssertEqual(addressEmits, 0, "The ignored frame publishes nothing")
    XCTAssertEqual(addressReleases, 1)
    address.receive("zs1next", release: { addressReleases += 1 })
    XCTAssertEqual(addressSubmissions, ["zs1next"])
    XCTAssertEqual(addressReleases, 2)
  }

  func testQrCoordinatorTypesOversizedDecodedFrameAsResourceLimit() {
    var submissions = 0
    var emitted: [Data] = []
    var stops = 0
    var events: [String] = []
    let coordinator = IOSQrFrameCoordinator(
      submit: { _, _ in submissions += 1 },
      emit: { response, delivered in events.append("emit"); emitted.append(response); delivered() },
      onResourceLimit: { events.append("resource") },
      stop: { events.append("stop"); stops += 1 }, stopAddress: { $0() }
    )

    coordinator.receive(String(repeating: "a", count: IOSQrFrameValidator.maximumFragmentBytes + 1))
    XCTAssertEqual(submissions, 0)
    XCTAssertEqual(stops, 1)
    let object = try! XCTUnwrap(
      try! JSONSerialization.jsonObject(with: emitted[0]) as? [String: Any]
    )
    XCTAssertEqual(object as NSDictionary, ["ok": false, "error": "camera_resource_limit"] as NSDictionary)
    XCTAssertEqual(IOSQrCameraResponse.classify(emitted[0]), .terminal)
    XCTAssertEqual(events, ["resource", "stop", "emit"])
  }

  func testQrCoordinatorKeepsOversizedNonASCIIFrameInvalid() {
    var submissions = 0
    var emitted: [Data] = []
    var resourceRejections = 0
    let coordinator = IOSQrFrameCoordinator(
      submit: { _, _ in submissions += 1 },
      emit: { response, delivered in emitted.append(response); delivered() },
      onResourceLimit: { resourceRejections += 1 },
      stop: {}, stopAddress: { $0() }
    )

    coordinator.receive(String(repeating: "a", count: IOSQrFrameValidator.maximumFragmentBytes) + "é")
    XCTAssertEqual(submissions, 0)
    let object = try! XCTUnwrap(
      try! JSONSerialization.jsonObject(with: emitted[0]) as? [String: Any]
    )
    XCTAssertEqual(object["error"] as? String, "camera_invalid_frame")
    XCTAssertEqual(resourceRejections, 0)
  }

  func testAddressAcceptanceReleasesFrameAndWaitsForActualStopBeforeDelivery() {
    let handle = String(repeating: "a", count: 64)
    let accepted = try! JSONSerialization.data(withJSONObject: ["ok": true, "handle": handle, "status": "addressAccepted"])
    var finishStop: (() -> Void)?
    var releases = 0, deliveries = 0
    let coordinator = IOSQrFrameCoordinator(submit: { _, done in done(accepted) },
      emit: { _, done in deliveries += 1; done() }, stop: { XCTFail("Address needs acknowledged stop") },
      stopAddress: { finishStop = $0 })
    coordinator.receive("plain-public-address") { releases += 1 }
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
    let coordinator = IOSQrFrameCoordinator(submit: { _, done in done(accepted) },
      emit: { _, _ in deliveries += 1 }, stop: {}, stopAddress: { finishStop = $0 })
    coordinator.receive("plain-public-address") { releases += 1 }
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
      submit: { _, done in done(accepted) },
      emit: { _, _ in deliveries += 1 },
      stop: { XCTFail("Address needs acknowledged physical stop") },
      stopAddress: { finishStop = $0 })
    coordinator.receive("plain-public-address") { releases += 1 }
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
      submit: { _, done in done(accepted) },
      emit: { _, done in deliveries += 1; done() },
      stop: { XCTFail("Address needs acknowledged physical stop") },
      stopAddress: { finishStop = $0 })
    coordinator.receive("plain-public-address") { releases += 1 }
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
      submit: { _, done in done(accepted) },
      emit: { _, done in deliveries += 1; done() },
      stop: { XCTFail("Shared spend needs acknowledged physical stop") },
      stopAddress: { _ in XCTFail("Shared spend must not use address stop") },
      stopSharedSpend: { finishStop = $0 }
    )
    coordinator.receive("ur:bytes/shared-spend") { releases += 1 }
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
      submit: { _, done in done(accepted) },
      emit: { _, done in done() },
      stop: {},
      stopAddress: { _ in },
      stopUnified: { finishFence = $0 }
    )
    coordinator.receive("ur:bytes/unified")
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
