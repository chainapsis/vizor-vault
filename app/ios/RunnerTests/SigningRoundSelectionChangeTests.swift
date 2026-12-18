import XCTest
@testable import Runner

/// Closing the extra-word wallet replaces the selected wallet while the vault
/// stays unlocked. It must not run beneath an open signing round: the round
/// owns the single storage root from scan through response display, so the
/// close is refused before Rust is asked to change the selection, and it is
/// admitted only after the round ends through its own termination.
extension SharedSpendTests {
  enum SelectionChangeStage { case acknowledging, reviewRead, responseDisplay }

  func testExtraWordCloseBeforeTheRoundCommitsIsRefusedAndKeepsTheRoundOnItsWallet() {
    checkExtraWordClose(during: .acknowledging)
  }

  func testExtraWordCloseWhileTheReviewReadIsOutstandingIsRefusedBeforeAnyReviewPublishes() {
    checkExtraWordClose(during: .reviewRead)
  }

  func testExtraWordCloseDuringResponseDisplayIsRefusedUntilTheRoundEnds() {
    checkExtraWordClose(during: .responseDisplay)
  }

  private func checkExtraWordClose(during stage: SelectionChangeStage,
                                   file: StaticString = #filePath, line: UInt = #line) {
    let id = String(repeating: "ab", count: 32)
    let closeId = String(repeating: "cd", count: 32)
    let gate = IOSVaultStorageGate()
    let workEffects = IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }
    var bridge: NativeBridge?
    var closeBegins: () -> Int = { -1 }
    let peer = NativeBridgeTestMessenger()
    var retiredRoots = 0
    var acknowledged: ((VaultRoundHiddenAcknowledgeResult) -> Void)?
    var reviewRead: ((Result<IOSSigningRoundReview, IOSVaultFailure>) -> Void)?
    onMain {
      let rounds = IOSSigningRoundCoordinator(
        workEffects: workEffects, retireRoot: { _ in retiredRoots += 1 },
        now: { 100 }, foreground: { true },
        acknowledge: { _, done in acknowledged = done },
        review: { _, _, _, done in reviewRead = done },
        finish: { _, _, _, _, admit, done in admit(); done(.success(self.roundReplay(30).response)) },
        redisplay: { _, _, _, _, done in done(.success(self.roundFrames())) },
        frame: { _, _, _, _, _, _, done in done(.failure(.unavailable)) },
        cancelIntake: { _ in 0 }, concealRequest: { _ in 0 }, terminalCancel: { _ in 0 },
        clearCamera: { _ in }, event: { _ in })
      let fixture = VaultTests.extraWordCloseBridgeFixture(rounds, storageGate: gate, workEffects: workEffects)
      bridge = fixture.0; closeBegins = fixture.1
      peer.configure(fixture.0, presenter: nil); fixture.0.didBecomeActive()

      let owner = try! gate.reserveOwner()
      let scan = try! rounds.adopt(id: id, begin: roundScan(10), storageOwner: owner).get()
      _ = rounds.acceptFrame(roundScan(10, state: 3, unique: 1, expected: 1), handle: scan.handle)
      XCTAssertTrue(rounds.cameraStopped(handle: scan.handle, result: roundHidden(11), completeCamera: { true }),
                    file: file, line: line)
      var reviewReply: [String: Any]?
      peer.call("acknowledgeSigningScanHidden", arguments: ["version": 1, "id": id, "handle": scan.handle]) {
        reviewReply = $0 as? [String: Any]
      }
      XCTAssertNotNil(acknowledged, file: file, line: line)
      if stage != .acknowledging {
        acknowledged?(roundReviewed(12))
        XCTAssertNotNil(reviewRead, "The committed round must be reading its review", file: file, line: line)
      }
      if stage == .responseDisplay {
        reviewRead?(.success(roundReview(operationId: id)))
        guard let review = reviewReply, let reviewId = review["reviewId"] as? String,
              let binding = review["binding"] as? String else {
          return XCTFail("The review did not publish", file: file, line: line)
        }
        var response: [String: Any]?
        rounds.finish(id: id, reviewId: reviewId, binding: binding) { response = try? $0.get() }
        XCTAssertNotNil(response?["displayId"] as? String, "The response must be on display", file: file, line: line)
        reviewReply = nil
      }

      // The production close entry, exactly as Flutter calls it.
      var refused: Any?
      peer.call("closePassphraseWallet", arguments: ["version": 1, "id": closeId]) { refused = $0 }
      XCTAssertEqual((refused as? FlutterError)?.code, "vault_busy", file: file, line: line)
      XCTAssertEqual(closeBegins(), 0, "Rust must not be asked to change the selection", file: file, line: line)
      XCTAssertTrue(gate.currentOwner === owner, "The round keeps the storage root", file: file, line: line)
      XCTAssertTrue(owner.isCurrent, file: file, line: line)
      XCTAssertTrue(rounds.hasOwner, file: file, line: line)
      XCTAssertEqual(owner.privateWork?.live, true, "The round's private work stays live", file: file, line: line)
      XCTAssertEqual(retiredRoots, 0, file: file, line: line)
      XCTAssertFalse(rounds.hasCleanupFault, file: file, line: line)

      switch stage {
      case .acknowledging:
        XCTAssertNil(reviewReply, file: file, line: line)
        acknowledged?(roundReviewed(12))
        reviewRead?(.success(roundReview(operationId: id)))
      case .reviewRead:
        XCTAssertNil(reviewReply, file: file, line: line)
        reviewRead?(.success(roundReview(operationId: id)))
      case .responseDisplay:
        break
      }
      if stage != .responseDisplay {
        // The selection never changed, so this review still belongs to the selected wallet.
        XCTAssertNotNil(reviewReply?["reviewId"] as? String, file: file, line: line)
        XCTAssertEqual(closeBegins(), 0, file: file, line: line)
      }

      // Flutter ends the open request before it closes the extra-word wallet.
      var terminated: Any?
      peer.call("terminateSigningOperation", arguments: ["version": 1, "id": id]) { terminated = $0 }
      XCTAssertEqual((terminated as? [String: Any])?["status"] as? String, "closed", file: file, line: line)
      XCTAssertFalse(rounds.hasOwner, file: file, line: line)
      XCTAssertNil(gate.currentOwner, "Terminating the round releases its storage root", file: file, line: line)
    }

    let closed = expectation(description: "extra-word close after the round ends")
    var reply: Any?
    onMain {
      peer.call("closePassphraseWallet", arguments: ["version": 1, "id": closeId]) { reply = $0; closed.fulfill() }
      XCTAssertNotNil(gate.currentOwner, "The close holds its own storage root", file: file, line: line)
    }
    wait(for: [closed], timeout: 8)
    onMain {
      XCTAssertEqual((reply as? [String: Any])?["status"] as? String, "closed", file: file, line: line)
      XCTAssertEqual(closeBegins(), 1, file: file, line: line)
      XCTAssertNil(gate.currentOwner, "The close releases its storage root", file: file, line: line)
      XCTAssertFalse(workEffects.hasWork, "Every private-work ticket has ended", file: file, line: line)
      XCTAssertFalse(gate.hasCleanupFault, file: file, line: line)
      withExtendedLifetime(bridge) {}
    }
  }
}
