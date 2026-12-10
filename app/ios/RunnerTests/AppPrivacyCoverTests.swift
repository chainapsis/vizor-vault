import Flutter
import XCTest
@testable import Runner

@MainActor
final class AppPrivacyCoverTests: XCTestCase {

  func testReadyWaitsForActualRemovalAndCannotReleaseANewerCover() throws {
    let h = PrivacyHarness(); h.bind(); h.deferRemoval = true
    h.enqueue(7, reply: 1, flags: 19)
    var response: [String: Any]?
    try h.submitReady(h.owner.fields) { response = $0 }
    XCTAssertNil(response); XCTAssertTrue(h.owner.requiresCover)
    XCTAssertTrue(h.removalPermission())
    h.enqueue(8, reply: 2, flags: 18); h.finishRemoval(true)
    XCTAssertEqual(response?["status"] as? String, "released")
    XCTAssertFalse(h.owner.requiresCover)
    h.protect(cover: 3)
    h.enqueue(7, reply: 1, flags: 19); response = nil
    try h.submitReady(h.owner.fields) { response = $0 }
    h.protect(cover: 4, selection: 3, selectionChanged: true)
    XCTAssertFalse(h.removalPermission(), "The OS remover must stop before touching a newer plate")
    h.enqueue(8, reply: 4, flags: 17); h.finishRemoval(false)
    XCTAssertEqual(response?["status"] as? String, "stale")
    XCTAssertTrue(h.owner.requiresCover)
  }

  func testLastNativeBlockerRepublishesOnceWithoutPollingOrReleasing() throws {
    let h = PrivacyHarness(); h.bind(); h.safe = false
    h.enqueue(7, reply: 3, flags: 17)
    XCTAssertEqual(try h.ready(h.owner.fields)["status"] as? String, "unsafe")
    let events = h.events.count
    h.enqueue(6, flags: 17); h.owner.retryIfSafe()
    XCTAssertEqual(h.events.count, events)
    h.safe = true
    h.enqueue(6, flags: 31, cover: 3); h.owner.retryIfSafe()
    h.enqueue(6, flags: 19); h.owner.retryIfSafe()
    XCTAssertEqual(h.events.count, events + 1)
    XCTAssertTrue(h.owner.requiresCover); XCTAssertEqual(h.releases, 0)
    h.allowRemoval()
    XCTAssertEqual(try h.ready(h.owner.fields)["status"] as? String, "released")
  }

  func testBlockedFrameBecomesFreshFaultGuidanceBeforeRetry() throws {
    let h = PrivacyHarness(); h.bind(state: .open); h.safe = false
    let old = h.owner.fields
    h.enqueue(7, reply: 3, flags: 17)
    XCTAssertEqual(try h.ready(old)["status"] as? String, "unsafe")
    h.enqueue(6, flags: 31, cover: 3, state: .unavailable); h.owner.retryIfSafe()
    XCTAssertTrue(h.owner.requiresCover); XCTAssertTrue(h.owner.isPublicGuidance)
    h.enqueue(7, reply: 4, flags: 17)
    XCTAssertEqual(try h.ready(old)["status"] as? String, "stale")
    XCTAssertEqual(h.releases, 0)
  }

  func testReadyCannotClaimReleaseWhileTheNativeWindowStillNeedsItsCover() throws {
    let h = PrivacyHarness(); h.bind(state: .open); h.nativeRemovalBlocked = true
    h.enqueue(7, reply: 1, flags: 19); h.enqueue(8, reply: 3, flags: 17)
    XCTAssertEqual(try h.ready(h.owner.fields)["status"] as? String, "unsafe")
    XCTAssertTrue(h.owner.requiresCover); XCTAssertTrue(h.nativeCoverPresent)
  }

  func testLockBehindPublicPinUpdatesFactButNeverReleasesLaterOsProtection() throws {
    let h = PrivacyHarness(); h.bind(state: .open); h.allowRemoval()
    _ = try h.ready(h.owner.fields)
    let installs = h.installs
    h.enqueue(4, flags: 18, cover: 3, selection: 3, state: .locked)
    h.owner.observeOperationSettlement()
    XCTAssertFalse(h.owner.requiresCover); XCTAssertEqual(h.installs, installs)
    h.protect(cover: 4)
    let old = h.owner.fields
    h.enqueue(4, flags: 31, cover: 5); h.owner.observeOperationSettlement()
    XCTAssertTrue(h.owner.requiresCover)
    h.enqueue(7, reply: 4, flags: 17)
    XCTAssertEqual(try h.ready(old)["status"] as? String, "stale")
    h.safe = false; h.enqueue(7, reply: 3, flags: 17)
    XCTAssertEqual(try h.ready(h.owner.fields)["status"] as? String, "unsafe")
  }

  func testAttachPublishesOneAppTupleAndOnlyMatchingReadyReleases() throws {
    let h = PrivacyHarness(); h.bind()
    XCTAssertTrue(h.owner.requiresCover); XCTAssertEqual(h.events.count, 1)
    h.allowRemoval()
    XCTAssertEqual(try h.ready(h.owner.fields)["status"] as? String, "released")
    XCTAssertFalse(h.owner.requiresCover); XCTAssertEqual(h.releases, 1)
  }

  func testUnsafeReadyCannotReleaseAndSafeResumeRepublishesANewTuple() throws {
    let h = PrivacyHarness(); h.bind(); let old = h.owner.fields
    h.safe = false; h.enqueue(7, reply: 3, flags: 17)
    XCTAssertEqual(try h.ready(old)["status"] as? String, "unsafe"); XCTAssertEqual(h.releases, 0)
    h.safe = true; h.protect(cover: 3, republish: true)
    XCTAssertEqual(h.events.count, 2)
    h.enqueue(7, reply: 4, flags: 17)
    XCTAssertEqual(try h.ready(old)["status"] as? String, "stale")
    h.allowRemoval()
    XCTAssertEqual(try h.ready(h.owner.fields)["status"] as? String, "released")
  }

  func testSelectionRetirementFencesOldOpenFrameAndFaultGuidanceNeverChangesCustody() throws {
    let h = PrivacyHarness(); h.bind(state: .open); let old = h.owner.fields
    h.protect(cover: 3, selection: 3, state: .lockUnconfirmed, selectionChanged: true)
    h.enqueue(7, reply: 4, flags: 17)
    XCTAssertEqual(try h.ready(old)["status"] as? String, "stale")
    h.allowRemoval()
    XCTAssertEqual(try h.ready(h.owner.fields)["status"] as? String, "released")
    XCTAssertTrue(h.owner.publicGuidanceReleased)
    XCTAssertEqual(h.current.state, 4)
    h.safe = false; h.protect(cover: 4); h.enqueue(7, reply: 3, flags: 17)
    XCTAssertEqual(try h.ready(h.owner.fields)["status"] as? String, "unsafe")
  }

  func testFreshNativeFaultCannotBeReleasedByAnEarlierLockedReady() throws {
    let h = PrivacyHarness(); h.bind(); let old = h.owner.fields
    h.enqueue(7, reply: 4, flags: 29, cover: 3, selection: 3, state: .unavailable)
    XCTAssertEqual(try h.ready(old)["status"] as? String, "stale")
    XCTAssertTrue(h.owner.requiresCover)
    h.allowRemoval()
    XCTAssertEqual(try h.ready(h.owner.fields)["status"] as? String, "released")
    XCTAssertTrue(h.owner.publicGuidanceReleased)
  }

  func testUnlockAndSameVaultCredentialSettlementCreateNoCoverOrAckDependency() throws {
    let h = PrivacyHarness(); h.bind(); h.allowRemoval(); _ = try h.ready(h.owner.fields)
    let events = h.events.count, installs = h.installs
    h.enqueue(4, flags: 18, state: .open); h.owner.observeOperationSettlement()
    h.enqueue(4, flags: 18); h.owner.observeOperationSettlement()
    XCTAssertFalse(h.owner.requiresCover); XCTAssertEqual(h.events.count, events)
    XCTAssertEqual(h.installs, installs); XCTAssertEqual(h.owner.fields["state"] as? String, "open")
  }

  func testDuplicateProtectionCoalescesAndDetachedReadyCannotRelease() throws {
    let h = PrivacyHarness(); h.bind(); let events = h.events.count
    h.enqueue(2, flags: 19); h.owner.require()
    h.enqueue(2, flags: 19); h.owner.require()
    XCTAssertEqual(h.events.count, events)
    h.detach()
    XCTAssertEqual(try h.ready(h.owner.fields)["status"] as? String, "unsafe")
    XCTAssertTrue(h.owner.requiresCover)
  }

  func testExpandedMalformedAndBooleanEpochPacketsNeverRelease() throws {
    let h = PrivacyHarness(); h.bind()
    for key in ["version", "coverEpoch", "selectionEpoch", "state", "extra"] {
      var fields = h.owner.fields
      if key == "state" { fields[key] = "home" } else { fields[key] = true }
      XCTAssertEqual(try h.ready(fields)["status"] as? String, "unsafe")
    }
    XCTAssertEqual(h.releases, 0)
  }

  func testActualOperationCompletionDoesNotWaitForThePrivacyFrame() throws {
    let h = PrivacyHarness()
    h.bind()
    let id = String(repeating: "3", count: 64)
    var reply: Any?
    let operation = IOSCredentialOperationOwner(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, safe: { true }, selectedSession: { nil }, sendRevoked: { _, _ in })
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
      let operation = IOSCredentialOperationOwner(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, safe: { h.safe }, selectedSession: { nil },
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
      h.bind(); h.allowRemoval()
      XCTAssertEqual(try h.ready(h.owner.fields)["status"] as? String, "released")
      XCTAssertNil(submission, "Privacy readiness is independent of the blocked commit")
      h.safe = false
      h.protect(cover: 3)
      if reason == "detached" { h.detach() }
      else { h.enqueue(7, reply: 3, flags: 17) }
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

  func testOldWindowRemovalCannotMutateAReattachedContext() throws {
    let h = PrivacyHarness(); h.bind(); h.deferRemoval = true
    h.enqueue(7, reply: 1, flags: 19)
    var response: [String: Any]?
    try h.submitReady(h.owner.fields) { response = $0 }
    let oldRemoval = h.finishRemoval
    h.enqueue(1, flags: 31, cover: 3, selection: 3, owner: 2)
    h.owner.attach()
    XCTAssertFalse(h.removalPermission())
    let installs = h.installs, publications = h.events.count
    oldRemoval(true)
    XCTAssertEqual(response?["status"] as? String, "unsafe")
    XCTAssertEqual(h.installs, installs); XCTAssertEqual(h.events.count, publications)
    XCTAssertTrue(h.nativeCoverPresent); XCTAssertTrue(h.owner.requiresCover)
    XCTAssertEqual(h.owner.nativeContext, 2)
    XCTAssertFalse(h.requests.contains { $0.0 == 8 })
  }

  func testRemovedButUnsafeReinstallsBeforeReplyWithFreshFacts() throws {
    let h = PrivacyHarness(); h.bind(); h.deferRemoval = true
    h.enqueue(7, reply: 1, flags: 19)
    var response: [String: Any]?
    try h.submitReady(h.owner.fields) {
      XCTAssertTrue(h.nativeCoverPresent)
      response = $0
    }
    h.safe = false
    h.enqueue(8, reply: 3, flags: 31, cover: 3)
    h.enqueue(2, flags: 31, cover: 4)
    h.finishRemoval(true)
    XCTAssertEqual(response?["status"] as? String, "unsafe")
    XCTAssertTrue(h.owner.requiresCover)
    let begin = try XCTUnwrap(h.requests.first { $0.0 == 7 })
    let finish = try XCTUnwrap(h.requests.first { $0.0 == 8 })
    XCTAssertNotEqual(begin.2 & 8, 0); XCTAssertEqual(finish.2 & 8, 0)
    XCTAssertNotEqual(finish.2 & 256, 0)
    XCTAssertEqual(begin.1, finish.1); XCTAssertEqual(begin.3, finish.3)
    XCTAssertEqual(begin.4, finish.4); XCTAssertEqual(begin.5, finish.5)
    XCTAssertNotEqual(try XCTUnwrap(h.requests.last { $0.0 == 2 }).2 & 64, 0)
  }

  func testWordSettlementRecordsInstalledPlateWithoutReenteringCleanup() {
    let h = PrivacyHarness(); h.bind()
    let installs = h.installs, events = h.events.count
    h.enqueue(5, flags: 23, cover: 3)
    h.owner.observeWordSettlement()
    XCTAssertEqual(h.installs, installs); XCTAssertEqual(h.events.count, events + 1)
    XCTAssertTrue(h.owner.requiresCover)
  }

  func testLostFinishAfterRustReleaseReprotectsOnceBeforeUnsafeReply() throws {
    for succeeds in [false, true] {
      let h = PrivacyHarness(); h.bind(); h.deferRemoval = true
      h.enqueue(7, reply: 1, flags: 19)
      var response: [String: Any]?
      try h.submitReady(h.owner.fields) {
        XCTAssertTrue(h.nativeCoverPresent)
        response = $0
      }
      var committed = h.current; committed.flags = 18; committed.reply = 2
      h.enqueueTransportFailure(8, after: committed)
      if succeeds { h.enqueue(2, flags: 31, cover: 3) }
      else { h.enqueueTransportFailure(2, after: committed) }
      h.finishRemoval(true)
      XCTAssertEqual(response?["status"] as? String, "unsafe")
      XCTAssertTrue(h.owner.requiresCover); XCTAssertTrue(h.nativeCoverPresent)
      XCTAssertEqual(h.requests.filter { $0.0 == 2 }.count, 1)
      XCTAssertNotEqual(try XCTUnwrap(h.requests.last { $0.0 == 2 }).2 & 64, 0)
      if succeeds { XCTAssertEqual(h.owner.fields["coverEpoch"] as? Int64, 3) }
      else { XCTAssertNil(h.owner.fields["coverEpoch"]) }
    }
  }

  func testReadOnlySnapshotDoesNotReenterSafetyOrInventory() {
    let h = PrivacyHarness()
    var facts = 0, safety = 0
    var subject: IOSAppPrivacyCover!
    subject = IOSAppPrivacyCover(safe: {
      safety += 1
      _ = subject.isPublicGuidance
      return true
    }, facts: { facts += 1; return 6 }, report: h.report,
      install: {}, release: { _, done in done(false) }, send: { _ in })
    h.enqueue(1, flags: 31); subject.attach()
    h.enqueue(4, flags: 31, cover: 3); subject.observeOperationSettlement()
    XCTAssertEqual(facts, 2); XCTAssertEqual(safety, 1)
    for _ in 0..<3 {
      _ = subject.fields; _ = subject.requiresCover; _ = subject.isPublicGuidance
    }
    XCTAssertEqual(facts, 2); XCTAssertEqual(safety, 1)
  }

  func testRetiredBindingCannotIssueAnotherBindUntilExplicitAttachment() throws {
    let h = PrivacyHarness(); h.bind()
    let old = h.owner.fields
    h.enqueueTransportFailure(2, after: h.current)
    h.owner.require(republish: true)
    let requests = h.requests.count
    h.owner.require(republish: true)
    h.owner.detach()
    XCTAssertEqual(try h.ready(old)["status"] as? String, "unsafe")
    XCTAssertEqual(h.requests.count, requests)
    XCTAssertTrue(h.owner.requiresCover)
    h.bind(owner: 2)
    XCTAssertEqual(h.owner.nativeContext, 2)
  }

  func testMalformedRustResultsNeverInventATupleOrRelease() {
    for malformed in 0..<7 {
      var releases = 0
      var result = VaultPrivacyCoverResult(status: 0, reply: 0, owner: 1,
        cover_epoch: 2, selection_epoch: 2, state: 2, flags: 17)
      switch malformed {
      case 0: result.status = 3
      case 1: result.owner = 0
      case 2: result.flags = 64
      case 3: result.state = 0
      case 4: result.reply = 5
      case 5: result.cover_epoch = 0
      default: result.selection_epoch = UInt64.max
      }
      let cover = IOSAppPrivacyCover(safe: { true }, facts: { 6 },
        report: { _, _, _, _, _, _ in result }, install: {},
        release: { current, done in releases += 1; done(current()) }, send: { _ in XCTFail("Malformed tuple published") })
      cover.attach()
      XCTAssertTrue(cover.requiresCover); XCTAssertNil(cover.fields["coverEpoch"])
      XCTAssertFalse(cover.publicGuidanceReleased); XCTAssertEqual(releases, 0)
    }
  }

  func testSharedPrivacyPacketsMatchDirectCLayoutAndWireProjection() throws {
    XCTAssertEqual(MemoryLayout<VaultPrivacyCoverResult>.size, 40)
    let url = try XCTUnwrap(Bundle(for: Self.self).url(
      forResource: "privacy-cover-transitions", withExtension: "json"))
    let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    XCTAssertEqual(root["schema"] as? String, "vizor.privacy-cover-transitions.v1")
    let cases = try XCTUnwrap(root["cases"] as? [[String: Any]])
    XCTAssertFalse(cases.isEmpty)
    for fixture in cases {
      for step in try XCTUnwrap(fixture["steps"] as? [[String: Any]]) {
        let expected = try XCTUnwrap(step["expected"] as? [String: Any])
        let hex = try XCTUnwrap(step["packetHex"] as? String)
        XCTAssertEqual(hex.count, 80)
        let bytes = try stride(from: 0, to: hex.count, by: 2).map { offset -> UInt8 in
          let a = hex.index(hex.startIndex, offsetBy: offset)
          let b = hex.index(a, offsetBy: 2)
          return try XCTUnwrap(UInt8(hex[a..<b], radix: 16))
        }
        func read(_ offset: Int, _ length: Int) -> UInt64 {
          bytes[offset..<(offset + length)].reduce(0) { ($0 << 8) | UInt64($1) }
        }
        let decoded = VaultPrivacyCoverResult(status: UInt32(read(0, 4)), reply: UInt32(read(4, 4)),
          owner: read(8, 8), cover_epoch: read(16, 8), selection_epoch: read(24, 8),
          state: UInt32(read(32, 4)), flags: UInt32(read(36, 4)))
        XCTAssertEqual(decoded.status, 0)
        let values: [(String, UInt64)] = [("reply", UInt64(decoded.reply)), ("owner", decoded.owner),
          ("coverEpoch", decoded.cover_epoch), ("selectionEpoch", decoded.selection_epoch),
          ("state", UInt64(decoded.state)), ("flags", UInt64(decoded.flags))]
        for (key, value) in values {
          XCTAssertEqual(value, try XCTUnwrap(expected[key] as? NSNumber).uint64Value)
        }
        // Rust tests execute the reducer sequence. Swift projects the same
        // immutable packet as a read-only snapshot, without another reducer.
        var snapshot = decoded; snapshot.reply = 0; snapshot.flags &= ~UInt32(12)
        let cover = IOSAppPrivacyCover(safe: { false }, facts: { 0 },
          report: { _, _, _, _, _, _ in snapshot }, install: {},
          release: { _, _ in XCTFail("Snapshot must not remove an OS cover") }, send: { _ in })
        cover.attach()
        XCTAssertEqual(cover.fields["coverEpoch"] as? Int64, Int64(decoded.cover_epoch))
        XCTAssertEqual(cover.fields["selectionEpoch"] as? Int64, Int64(decoded.selection_epoch))
        XCTAssertEqual(cover.fields["state"] as? String, IOSAppPrivacyCover.State(code: decoded.state)?.rawValue)
        XCTAssertEqual(cover.requiresCover, decoded.flags & 1 != 0)
        XCTAssertEqual(cover.isPublicGuidance, decoded.state == 4 || decoded.state == 5)
      }
    }
  }

}


private final class PrivacyHarness {
  var safe = true
  var installs = 0, releases = 0
  var nativeRemovalBlocked = false, nativeCoverPresent = true, deferRemoval = false
  var finishRemoval: (Bool) -> Void = { _ in }
  var removalPermission: () -> Bool = { false }
  var events: [[String: Any]] = []
  var requests: [(UInt32, UInt64, UInt32, UInt64, UInt64, UInt32)] = []
  var current = VaultPrivacyCoverResult(status: 0, reply: 0, owner: 1,
    cover_epoch: 2, selection_epoch: 2, state: 2, flags: 17)
  private var answers: [(UInt32, VaultPrivacyCoverResult, VaultPrivacyCoverResult?)] = []
  // Explicit recorded Rust answers only. This double does not decide policy
  // from facts, increment epochs, or implement a second native reducer.
  func enqueue(_ event: UInt32, reply: UInt32 = 0, flags: UInt32,
               cover: UInt64? = nil, selection: UInt64? = nil,
               state: IOSAppPrivacyCover.State? = nil, owner: UInt64? = nil) {
    var result = current
    result.reply = reply; result.flags = flags
    if let cover { result.cover_epoch = cover }
    if let selection { result.selection_epoch = selection }
    if let state { result.state = state.code }
    if let owner { result.owner = owner }
    answers.append((event, result, nil))
  }
  func enqueueTransportFailure(_ event: UInt32, after snapshot: VaultPrivacyCoverResult) {
    let failure = VaultPrivacyCoverResult(status: 9, reply: 3, owner: 0,
      cover_epoch: 0, selection_epoch: 0, state: 0, flags: 9)
    answers.append((event, failure, snapshot))
  }
  func report(_ event: UInt32, _ owner: UInt64, _ facts: UInt32,
              _ cover: UInt64, _ selection: UInt64, _ state: UInt32) -> VaultPrivacyCoverResult {
    requests.append((event, owner, facts, cover, selection, state))
    if event == 10 {
      XCTAssertEqual(facts, 0); XCTAssertEqual(cover, 0); XCTAssertEqual(selection, 0); XCTAssertEqual(state, 0)
      var snapshot = current; snapshot.reply = 0; snapshot.flags &= ~UInt32(12)
      return snapshot
    }
    guard !answers.isEmpty else {
      XCTFail("Unscripted privacy event \(event)")
      return VaultPrivacyCoverResult(status: 9, reply: 3, owner: 0,
        cover_epoch: 0, selection_epoch: 0, state: 0, flags: 9)
    }
    let answer = answers.removeFirst()
    XCTAssertEqual(event, answer.0)
    XCTAssertEqual(owner, event == 1 ? 0 : current.owner)
    current = answer.2 ?? answer.1
    return answer.1
  }
  lazy var owner: IOSAppPrivacyCover = IOSAppPrivacyCover(safe: { [unowned self] in safe },
    facts: { 6 }, report: { [unowned self] in report($0, $1, $2, $3, $4, $5) },
    install: { [unowned self] in installs += 1; nativeCoverPresent = true },
    release: { [unowned self] permissionIsCurrent, done in
      releases += 1
      removalPermission = permissionIsCurrent
      if deferRemoval {
        let binding = owner.nativeContext
        finishRemoval = { [unowned self] removed in
          if removed, owner.nativeContext == binding, permissionIsCurrent() { nativeCoverPresent = false }
          done(removed)
        }
        return
      }
      if !nativeRemovalBlocked, permissionIsCurrent() { nativeCoverPresent = false }
      done(!nativeCoverPresent)
    }, send: { [unowned self] in events.append($0) })

  func bind(state: IOSAppPrivacyCover.State = .locked, owner id: UInt64 = 1) {
    enqueue(1, flags: 31, state: state, owner: id); owner.attach()
  }
  func protect(cover: UInt64, selection: UInt64? = nil,
               state: IOSAppPrivacyCover.State? = nil,
               selectionChanged: Bool = false, republish: Bool = false) {
    enqueue(2, flags: 31, cover: cover, selection: selection, state: state)
    owner.require(selectionChanged: selectionChanged, republish: republish)
  }
  func detach() { enqueue(9, flags: 9); owner.detach() }
  func allowRemoval() { enqueue(7, reply: 1, flags: 19); enqueue(8, reply: 2, flags: 18) }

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
