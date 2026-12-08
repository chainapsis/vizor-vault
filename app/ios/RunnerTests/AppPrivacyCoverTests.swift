import Flutter
import XCTest
@testable import Runner

@MainActor
final class AppPrivacyCoverTests: XCTestCase {
  func testReadyWaitsForActualRemovalAndCannotReleaseANewerCover() throws {
    let h = PrivacyHarness()
    h.deferRemoval = true
    h.owner.attach()
    var response: [String: Any]?
    try h.submitReady(h.owner.fields) { response = $0 }
    XCTAssertNil(response)
    XCTAssertTrue(h.owner.requiresCover)
    h.finishRemoval(true)
    XCTAssertEqual(response?["status"] as? String, "released")
    XCTAssertFalse(h.owner.requiresCover)

    h.owner.require()
    response = nil
    try h.submitReady(h.owner.fields) { response = $0 }
    h.owner.require(selectionChanged: true)
    h.finishRemoval(false)
    XCTAssertEqual(response?["status"] as? String, "stale")
    XCTAssertTrue(h.owner.requiresCover)
  }

  func testLastNativeBlockerRepublishesOnceWithoutPollingOrReleasing() throws {
    let h = PrivacyHarness()
    h.owner.attach()
    h.safe = false
    XCTAssertEqual(try h.ready(h.owner.fields)["status"] as? String, "unsafe")
    let events = h.events.count
    h.owner.retryIfSafe()
    XCTAssertEqual(h.events.count, events)
    h.safe = true
    h.owner.retryIfSafe()
    h.owner.retryIfSafe()
    XCTAssertEqual(h.events.count, events + 1)
    XCTAssertTrue(h.owner.requiresCover)
    XCTAssertEqual(h.releases, 0)
    XCTAssertEqual(try h.ready(h.owner.fields)["status"] as? String, "released")
  }

  func testBlockedFrameBecomesFreshFaultGuidanceBeforeRetry() throws {
    let h = PrivacyHarness()
    h.state = .open
    h.owner.attach()
    h.safe = false
    let old = h.owner.fields
    XCTAssertEqual(try h.ready(old)["status"] as? String, "unsafe")
    h.state = .unavailable
    h.owner.retryIfSafe()
    XCTAssertTrue(h.owner.requiresCover)
    XCTAssertTrue(h.owner.isPublicGuidance)
    XCTAssertEqual(try h.ready(old)["status"] as? String, "stale")
    XCTAssertEqual(h.releases, 0)
  }

  func testReadyCannotClaimReleaseWhileTheNativeWindowStillNeedsItsCover() throws {
    let h = PrivacyHarness()
    h.state = .open
    h.nativeRemovalBlocked = true
    h.owner.attach()
    let reply = try h.ready(h.owner.fields)
    XCTAssertEqual(reply["status"] as? String, "unsafe")
    XCTAssertTrue(h.owner.requiresCover)
    XCTAssertTrue(h.nativeCoverPresent)
  }

  func testLockBehindPublicPinUpdatesFactButNeverReleasesLaterOsProtection() throws {
    let h = PrivacyHarness()
    h.state = .open
    h.owner.attach()
    _ = try h.ready(h.owner.fields)
    let installs = h.installs
    h.state = .locked
    h.owner.observeOperationSettlement()
    XCTAssertFalse(h.owner.requiresCover)
    XCTAssertEqual(h.installs, installs)
    h.owner.require()
    let old = h.owner.fields
    h.owner.observeOperationSettlement()
    XCTAssertTrue(h.owner.requiresCover)
    XCTAssertEqual(try h.ready(old)["status"] as? String, "stale")
    h.safe = false
    XCTAssertEqual(try h.ready(h.owner.fields)["status"] as? String, "unsafe")
  }
  func testAttachPublishesOneAppTupleAndOnlyMatchingReadyReleases() throws {
    let h = PrivacyHarness()
    h.owner.attach()
    XCTAssertTrue(h.owner.requiresCover)
    XCTAssertEqual(h.events.count, 1)
    let tuple = h.owner.fields
    let reply = try h.ready(tuple)
    XCTAssertEqual(reply["status"] as? String, "released")
    XCTAssertFalse(h.owner.requiresCover)
    XCTAssertEqual(h.releases, 1)
  }

  func testUnsafeReadyCannotReleaseAndSafeResumeRepublishesANewTuple() throws {
    let h = PrivacyHarness()
    h.owner.attach()
    let old = h.owner.fields
    h.safe = false
    XCTAssertEqual(try h.ready(old)["status"] as? String, "unsafe")
    XCTAssertEqual(h.releases, 0)
    h.safe = true
    h.owner.require(republish: true)
    XCTAssertEqual(h.events.count, 2)
    XCTAssertEqual(try h.ready(old)["status"] as? String, "stale")
    XCTAssertEqual(try h.ready(h.owner.fields)["status"] as? String, "released")
  }

  func testSelectionRetirementFencesOldOpenFrameAndFaultGuidanceNeverChangesCustody() throws {
    let h = PrivacyHarness()
    h.state = .open
    h.owner.attach()
    let open = h.owner.fields
    h.state = .lockUnconfirmed
    h.owner.require(selectionChanged: true)
    XCTAssertEqual(try h.ready(open)["status"] as? String, "stale")
    XCTAssertTrue(h.owner.requiresCover)
    XCTAssertEqual(try h.ready(h.owner.fields)["status"] as? String, "released")
    XCTAssertTrue(h.owner.publicGuidanceReleased)
    XCTAssertEqual(h.state, .lockUnconfirmed)
    h.safe = false
    h.owner.require()
    XCTAssertEqual(try h.ready(h.owner.fields)["status"] as? String, "unsafe")
  }

  func testFreshNativeFaultCannotBeReleasedByAnEarlierLockedReady() throws {
    let h = PrivacyHarness()
    h.owner.attach()
    let before = h.owner.fields
    h.state = .unavailable
    XCTAssertEqual(try h.ready(before)["status"] as? String, "stale")
    XCTAssertTrue(h.owner.requiresCover)
    XCTAssertEqual(try h.ready(h.owner.fields)["status"] as? String, "released")
    XCTAssertTrue(h.owner.publicGuidanceReleased)
  }

  func testUnlockAndSameVaultCredentialSettlementCreateNoCoverOrAckDependency() throws {
    let h = PrivacyHarness()
    h.owner.attach()
    _ = try h.ready(h.owner.fields)
    let events = h.events.count, installs = h.installs
    h.state = .open
    h.owner.observeOperationSettlement()
    h.owner.observeOperationSettlement()
    XCTAssertFalse(h.owner.requiresCover)
    XCTAssertEqual(h.events.count, events)
    XCTAssertEqual(h.installs, installs)
    XCTAssertEqual(h.owner.fields["state"] as? String, "open")
  }

  func testDuplicateProtectionCoalescesAndDetachedReadyCannotRelease() throws {
    let h = PrivacyHarness()
    h.owner.attach()
    let events = h.events.count
    h.owner.require()
    h.owner.require()
    XCTAssertEqual(h.events.count, events)
    h.owner.detach()
    XCTAssertEqual(try h.ready(h.owner.fields)["status"] as? String, "unsafe")
    XCTAssertTrue(h.owner.requiresCover)
  }

  func testExpandedMalformedAndBooleanEpochPacketsNeverRelease() throws {
    let h = PrivacyHarness()
    h.owner.attach()
    for key in ["version", "coverEpoch", "selectionEpoch", "state", "extra"] {
      var fields = h.owner.fields
      fields[key] = key == "state" ? "home" : true
      XCTAssertEqual(try h.ready(fields)["status"] as? String, "unsafe")
    }
    XCTAssertEqual(h.releases, 0)
  }

  func testActualOperationCompletionDoesNotWaitForThePrivacyFrame() throws {
    let h = PrivacyHarness()
    h.owner.attach()
    let id = String(repeating: "3", count: 64)
    var reply: Any?
    let operation = IOSCredentialOperationOwner(safe: { true }, selectedSession: { nil }, sendRevoked: { _, _ in })
    XCTAssertTrue(operation.begin(id: id, current: { true }, cancel: { _, _ in false }, reply: { reply = $0 }))
    operation.didAdmitSecurityOwner()
    operation.complete(id: id, value: ["status": "changed"])
    XCTAssertEqual((reply as? [String: Any])?["next"] as? String, "done")
    XCTAssertTrue(h.owner.requiresCover)
    XCTAssertEqual(h.releases, 0)
  }

  func testPendingCommitKeepsPrivacyResponsiveAndRevokesBeforeExactWorkerCleanup() throws {
    for reason in ["background", "lock", "capture", "detached"] {
      let h = PrivacyHarness()
      let gate = IOSVaultStorageGate()
      let root = try gate.reserveOwner(), use = try root.acquireUse()
      let entered = expectation(description: "accepted commit worker \(reason)")
      let settled = expectation(description: "exact commit cleanup \(reason)")
      let release = DispatchSemaphore(value: 0)
      defer { release.signal(); use.close(); root.close() }
      let id = String(repeating: "4", count: 64)
      var challenge: [String: Any]?
      var submission: [String: Any]?
      var revoked: [String: Any]?
      var cancellations = 0
      var revocations: [String] = []
      let operation = IOSCredentialOperationOwner(safe: { h.safe }, selectedSession: { nil },
        sendRevoked: { _, reason in revocations.append(reason) })
      XCTAssertTrue(operation.begin(id: id, current: { root.isCurrent }, cancel: { _, _ in
        cancellations += 1
        return true // Accepted work still owns its exact cleanup.
      }, reply: { challenge = $0 as? [String: Any] }))
      let code = reason == "capture" ? "vault_screen_capture_active" : "vault_recovery_interrupted"
      let failed: [String: Any] = ["version": 1, "id": String(repeating: "5", count: 64),
        "generation": 1, "revision": 3, "phase": "failed", "code": code]
      let prompt = IOSCredentialPrompt(purpose: .confirm, completion: { result in
        guard case .success(let input) = result else { XCTFail("Commit was not accepted"); return }
        input.erase()
        DispatchQueue(label: "privacy-pending-commit").async {
          entered.fulfill()
          XCTAssertEqual(release.wait(timeout: .now() + 8), .success)
          DispatchQueue.main.async {
            use.close(); root.close()
            operation.complete(id: id, value: failed)
            settled.fulfill()
          }
        }
      })
      try operation.bind(prompt, current: { root.isCurrent }, settled: {})
      func call(_ method: String, _ fields: [String: Any], reply: @escaping (Any?) -> Void) throws {
        let packet = try XCTUnwrap(IOSCredentialWirePacket(FlutterStandardMethodCodec.sharedInstance().encode(
          FlutterMethodCall(methodName: method, arguments: fields))))
        defer { packet.finish() }
        let decoded = try XCTUnwrap(packet.methodCall()).1
        operation.handle(method, fields: decoded, packet: packet, reply: reply)
      }
      let fields: [String: Any] = ["version": 1, "operation": id,
        "token": try XCTUnwrap(challenge?["token"]), "method": "pin",
        "primary": FlutterStandardTypedData(bytes: Data("012345".utf8)), "confirmation": NSNull()]
      try call("commit", fields) { submission = $0 as? [String: Any] }
      wait(for: [entered], timeout: 3)
      h.owner.attach()
      XCTAssertEqual(try h.ready(h.owner.fields)["status"] as? String, "released")
      XCTAssertNil(submission, "Privacy readiness is independent of the blocked commit")
      h.safe = false
      h.owner.require()
      if reason == "detached" { h.owner.detach() }
      operation.revoke(reason: reason)
      try call("revoke", ["version": 1, "operation": id]) { revoked = $0 as? [String: Any] }
      XCTAssertTrue(operation.isRevoked)
      XCTAssertEqual(cancellations, 1)
      XCTAssertEqual(revocations, [reason])
      XCTAssertEqual(try h.ready(h.owner.fields)["status"] as? String, "unsafe")
      var stale: [String: Any]?
      try call("commit", fields) { stale = $0 as? [String: Any] }
      XCTAssertEqual(stale?["code"] as? String, "staleOperation")
      XCTAssertNil(submission); XCTAssertNil(revoked)
      XCTAssertThrowsError(try gate.reserveRemoval()) { XCTAssertEqual($0 as? IOSVaultFailure, .busy) }
      release.signal()
      wait(for: [settled], timeout: 3)
      XCTAssertEqual(submission?["next"] as? String, "done")
      let value = (submission?["result"] as? [String: Any])?["value"] as? [String: Any]
      XCTAssertEqual(value?["phase"] as? String, "failed")
      XCTAssertEqual(value?["code"] as? String, code)
      XCTAssertEqual((revoked?["result"] as? [String: Any])?["outcome"] as? String, "completed")
      XCTAssertNoThrow(try gate.reserveRemoval().close())
      if reason == "detached" {
        h.safe = true
        XCTAssertEqual(try h.ready(h.owner.fields)["status"] as? String, "unsafe")
      }
    }
  }
}

private final class PrivacyHarness {
  var safe = true
  var state = IOSAppPrivacyCover.State.locked
  var installs = 0
  var releases = 0
  var nativeRemovalBlocked = false
  var nativeCoverPresent = true
  var deferRemoval = false
  var finishRemoval: (Bool) -> Void = { _ in }
  var events: [[String: Any]] = []
  lazy var owner = IOSAppPrivacyCover(safe: { [unowned self] in safe }, state: { [unowned self] in state },
    install: { [unowned self] in installs += 1; nativeCoverPresent = true }, release: { [unowned self] done in
      releases += 1
      if deferRemoval { finishRemoval = done; return }
      if !nativeRemovalBlocked { nativeCoverPresent = false }
      done(!nativeCoverPresent)
    },
    send: { [unowned self] fields in events.append(fields) })

  func ready(_ fields: [String: Any]) throws -> [String: Any] {
    var reply: [String: Any]?
    try submitReady(fields) { reply = $0 }
    return try XCTUnwrap(reply)
  }

  func submitReady(_ fields: [String: Any], reply: @escaping ([String: Any]) -> Void) throws {
    let codec = FlutterStandardMethodCodec.sharedInstance()
    let packet = try XCTUnwrap(IOSCredentialWirePacket(codec.encode(
      FlutterMethodCall(methodName: "privacyReady", arguments: fields))))
    defer { packet.finish() }
    let decoded = try XCTUnwrap(packet.methodCall()).1
    owner.ready(fields: decoded, packet: packet, reply: reply)
  }
}
