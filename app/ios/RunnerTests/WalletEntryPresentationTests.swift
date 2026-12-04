import XCTest
@testable import Runner

/// Public layout belongs to the shared widget tests. These tests retain the
/// native currentness, closed ACK and covered-readiness boundaries of v2.
final class WalletEntryPresentationTests: XCTestCase {
  func testReadinessRepliesBeforePublishingAndWaitingIsSeparateFromFinal() throws {
    let peer = PublicCredentialTestPeer()
    let ticket = try peer.surface.begin(.waiting, current: { _ in true })
    XCTAssertTrue(peer.calls.isEmpty)
    XCTAssertTrue(peer.surface.requiresCover)
    XCTAssertTrue(peer.surface.attach(["version": 2]))
    XCTAssertTrue(peer.calls.isEmpty)
    drain()
    XCTAssertEqual(peer.calls.count, 1)
    XCTAssertEqual(peer.calls[0].fields["surface"] as? String, "waiting")
    var waiting: Bool?
    peer.surface.awaitFrame(ticket) { waiting = $0 }
    peer.render(0)
    drain()
    XCTAssertEqual(waiting, true)
    XCTAssertFalse(peer.surface.requiresCover)
    let revision = peer.calls[0].fields["revision"] as? Int64
    peer.surface.show(.home, on: ticket)
    XCTAssertTrue(peer.surface.requiresCover)
    XCTAssertEqual(peer.calls.count, 2)
    XCTAssertGreaterThan(peer.calls[1].fields["revision"] as? Int64 ?? 0, revision ?? 0)
    var final: Bool?
    peer.surface.awaitFrame(ticket) { final = $0 }
    XCTAssertNil(final, "A waiting ACK cannot acknowledge Home")
    peer.render(1)
    drain()
    XCTAssertEqual(final, true)
    peer.surface.retire(ticket)
    XCTAssertNil(peer.surface.ticket)
  }

  func testExactInactiveNACKWaitsForReadinessAndFreshRevision() throws {
    let peer = PublicCredentialTestPeer()
    XCTAssertTrue(peer.surface.attach(["version": 2])); drain()
    let ticket = try peer.surface.begin(.waiting, current: { _ in true })
    var rendered: Bool?
    peer.surface.awaitFrame(ticket) { rendered = $0 }
    peer.render(0, rendered: false); drain()
    XCTAssertNil(rendered)
    XCTAssertEqual(peer.faults, 0)
    XCTAssertTrue(peer.surface.requiresCover)
    XCTAssertTrue(peer.surface.attach(["version": 2])); drain()
    XCTAssertEqual(peer.calls.count, 2)
    XCTAssertGreaterThan(peer.calls[1].fields["revision"] as? Int64 ?? 0,
      peer.calls[0].fields["revision"] as? Int64 ?? 0)
    peer.render(0); drain()
    XCTAssertNil(rendered, "A stale reply cannot upgrade the resumed frame")
    peer.render(1); drain()
    XCTAssertEqual(rendered, true)
  }

  func testDuplicateAttachDoesNotReplayAnAdmittedFrame() throws {
    let peer = PublicCredentialTestPeer()
    XCTAssertTrue(peer.surface.attach(["version": 2])); drain()
    _ = try peer.surface.begin(.waiting, current: { _ in true })
    peer.render(0); drain()
    XCTAssertTrue(peer.surface.attach(["version": 2])); drain()
    XCTAssertEqual(peer.calls.count, 1)
  }

  func testMalformedBooleanOldVersionAndExtraFieldRepliesRemainCovered() throws {
    let mutations: [([String: Any]) -> [String: Any]] = [
      { var value = $0; value["version"] = 1; return value },
      { var value = $0; value["epoch"] = true; return value },
      { var value = $0; value["revision"] = 0; return value },
      { var value = $0; value["rendered"] = 1; return value },
      { var value = $0; value["extra"] = true; return value },
      { var value = $0; value.removeValue(forKey: "revision"); return value },
    ]
    for mutate in mutations {
      let peer = PublicCredentialTestPeer()
      XCTAssertTrue(peer.surface.attach(["version": 2])); drain()
      let ticket = try peer.surface.begin(.waiting, current: { _ in true })
      var accepted: Bool?
      peer.surface.awaitFrame(ticket) { accepted = $0 }
      peer.calls[0].reply(mutate(peer.reply(0))); drain()
      XCTAssertEqual(accepted, false)
      XCTAssertEqual(peer.faults, 1)
      XCTAssertTrue(peer.surface.requiresCover)
      peer.render(0); drain()
      XCTAssertEqual(accepted, false, "Later success cannot upgrade malformed proof")
    }
  }

  func testOnlyHomeCanAcknowledgeTheClosedEntryFailureBranch() throws {
    for requested: IOSCredentialPublicSurface.Surface in [.waiting, .home, .entryFailure, .lockFailure, .welcome] {
      for actual: IOSCredentialPublicSurface.Surface in [.waiting, .home, .entryFailure, .lockFailure, .welcome] {
        let peer = PublicCredentialTestPeer()
        XCTAssertTrue(peer.surface.attach(["version": 2])); drain()
        var checked: [IOSCredentialPublicSurface.Surface] = []
        let ticket = try peer.surface.begin(requested, current: { checked.append($0); return true })
        var result: Bool?
        peer.surface.awaitFrame(ticket) { result = $0 }
        var response = peer.reply(0); response["surface"] = actual.rawValue
        peer.calls[0].reply(response); drain()
        let permitted = actual == requested || (requested == .home && actual == .entryFailure)
        XCTAssertEqual(result, permitted, "\(requested) -> \(actual)")
        if permitted { XCTAssertEqual(checked.last, actual) }
        else { XCTAssertTrue(peer.surface.requiresCover) }
      }
    }
  }

  func testChangedOwnerAndEngineDetachCannotReleaseFromAnOldACK() throws {
    let peer = PublicCredentialTestPeer()
    XCTAssertTrue(peer.surface.attach(["version": 2])); drain()
    var current = true
    let ticket = try peer.surface.begin(.waiting, current: { _ in current })
    var result: Bool?
    peer.surface.awaitFrame(ticket) { result = $0 }
    current = false
    peer.render(0); drain()
    XCTAssertEqual(result, false)
    XCTAssertTrue(peer.surface.requiresCover)
    peer.surface.detach()
    XCTAssertEqual(result, false)
    peer.render(0); drain()
    XCTAssertNil(peer.surface.ticket)
  }

  func testTransientInactiveReplyDoesNotGrantVisualRelease() throws {
    let peer = PublicCredentialTestPeer()
    XCTAssertTrue(peer.surface.attach(["version": 2])); drain()
    let ticket = try peer.surface.begin(.waiting, current: { _ in true })
    var result: Bool?
    peer.surface.awaitFrame(ticket) { result = $0 }
    peer.safe = false; peer.surface.willResignActive()
    peer.render(0); drain()
    XCTAssertNil(result)
    XCTAssertTrue(peer.surface.requiresCover)
    peer.safe = true
    XCTAssertTrue(peer.surface.attach(["version": 2])); drain()
    peer.render(1); drain()
    XCTAssertEqual(result, true)
  }

  func testReadinessHasNoLegacyOrBooleanVersionDecoder() {
    let peer = PublicCredentialTestPeer()
    for value: Any? in [nil, ["version": 1], ["version": true], ["version": 2.0],
                        ["version": 2, "extra": true], ["version": 2, "epoch": 1]] {
      XCTAssertFalse(peer.surface.attach(value))
    }
    XCTAssertTrue(peer.surface.attach(["version": 2]))
  }

  func testPublicCaptureSafetyCanReturnWithoutRearmingASecretOrRenewingReadiness() throws {
    let peer = PublicCredentialTestPeer()
    XCTAssertTrue(peer.surface.attach(["version": 2])); drain()
    let ticket = try peer.surface.begin(.waiting, current: { _ in true })
    var rendered: Bool?
    peer.surface.awaitFrame(ticket) { rendered = $0 }
    peer.safe = false
    peer.render(0); drain()
    XCTAssertNil(rendered)
    XCTAssertTrue(peer.surface.requiresCover)
    peer.safe = true; peer.surface.didBecomeSafe()
    XCTAssertEqual(rendered, true)
    XCTAssertEqual(peer.calls.count, 1, "An exact public proof grants no new secret frame")
    XCTAssertEqual(peer.faults, 0)
  }

  func testPublicACKInterruptionMatrixFencesOldAttemptsBeforeAttach() throws {
    enum Interruption: CaseIterable { case inactive, repeated, resumed, background }
    enum ReplyOrder: CaseIterable { case beforeAttach, queuedAcrossAttach, afterAttach }
    var exercised = 0
    for surface: IOSCredentialPublicSurface.Surface in [.waiting, .home, .entryFailure, .lockFailure, .welcome] {
      for interruption in Interruption.allCases {
        for order in ReplyOrder.allCases {
          for accepted in [false, true] {
            let peer = PublicCredentialTestPeer()
            XCTAssertTrue(peer.surface.attach(["version": 2])); drain()
            let ticket = try peer.surface.begin(surface, current: { $0 == surface })
            var results: [Bool] = []
            peer.surface.awaitFrame(ticket) { results.append($0) }
            peer.safe = false; peer.surface.willResignActive()
            if interruption == .background { peer.surface.retireUnderOpaqueSuccessor(ticket) }
            if interruption == .resumed {
              peer.safe = true; peer.surface.didBecomeSafe()
              XCTAssertTrue(peer.surface.requiresCover, "Foreground safety is not Dart readiness")
            }
            func resume(delivering old: Int) {
              if order == .beforeAttach {
                peer.render(old, rendered: accepted); drain()
                if interruption != .background {
                  XCTAssertTrue(peer.surface.requiresCover)
                  XCTAssertTrue(results.isEmpty, "An inactive old ACK cannot release a waiter")
                }
              } else if order == .queuedAcrossAttach {
                // The reply handler is queued before attach's publish block,
                // but executes after attach synchronously reports readiness.
                peer.render(old, rendered: accepted)
              }
              peer.safe = true
              let sent = peer.calls.count
              XCTAssertTrue(peer.surface.attach(["version": 2]))
              XCTAssertEqual(peer.calls.count, sent, "Attach returns before publishing")
              drain()
              if order == .afterAttach { peer.render(old, rendered: accepted); drain() }
            }
            resume(delivering: 0)
            if interruption == .repeated {
              let old = peer.calls.count - 1
              peer.safe = false; peer.surface.willResignActive()
              resume(delivering: old)
            }
            XCTAssertEqual(peer.faults, 0)
            if interruption == .background {
              XCTAssertEqual(results, [false])
              XCTAssertNil(peer.surface.ticket)
              XCTAssertEqual(peer.calls.count, 1, "A retired public ticket cannot rearm")
            } else {
              XCTAssertTrue(results.isEmpty)
              XCTAssertTrue(peer.surface.requiresCover, "Only the fresh frame can release its waiter")
              XCTAssertEqual(peer.calls.count, interruption == .repeated ? 3 : 2)
              let fresh = try XCTUnwrap(peer.calls.last)
              XCTAssertEqual(fresh.fields["surface"] as? String, surface.rawValue)
              XCTAssertEqual(fresh.fields["epoch"] as? Int64, peer.calls[0].fields["epoch"] as? Int64)
              XCTAssertGreaterThan(fresh.fields["revision"] as? Int64 ?? 0,
                peer.calls[0].fields["revision"] as? Int64 ?? 0)
              peer.render(peer.calls.count - 1); drain()
              XCTAssertEqual(results, [true])
              XCTAssertFalse(peer.surface.requiresCover)
              peer.render(0, rendered: accepted); drain()
              XCTAssertEqual(results, [true], "Late old replies cannot settle twice or cancel readiness")
              XCTAssertFalse(peer.surface.requiresCover)
              peer.surface.retire(ticket)
              XCTAssertNil(peer.surface.ticket)
            }
            exercised += 1
          }
        }
      }
    }
    XCTAssertEqual(exercised, 120, "Five surfaces x four interruptions x three reply orders x true/false")
  }

  private func drain() {
    let done = expectation(description: "main queue protocol continuation")
    DispatchQueue.main.async { done.fulfill() }
    wait(for: [done], timeout: 1)
  }
}

private final class PublicCredentialTestPeer {
  struct Call { let fields: [String: Any]; let reply: (Any?) -> Void }
  var safe = true
  var covers = 0
  var faults = 0
  var calls: [Call] = []
  lazy var surface = IOSCredentialPublicSurface(safe: { [weak self] in self?.safe == true },
    cover: { [weak self] in self?.covers += 1 }, changed: {},
    fault: { [weak self] in self?.faults += 1 },
    send: { [weak self] fields, reply in self?.calls.append(.init(fields: fields, reply: reply)) })
  func reply(_ index: Int, rendered: Bool = true) -> [String: Any] {
    var value = calls[index].fields; value["rendered"] = rendered; return value
  }
  func render(_ index: Int, rendered: Bool = true) { calls[index].reply(reply(index, rendered: rendered)) }
}
