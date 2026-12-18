import XCTest
@testable import Runner

/// What the app still decides about a round: aliases, decoded values, display
/// and delivery. Rust decides every close, rollback and wait.
extension SharedSpendTests {
  private func publicReviews() throws -> [(name: String, raw: [String: Any], parsed: IOSSigningRoundReview)] {
    let ordinary = try OrdinarySendAdapterContract.load(), batch = try BatchReviewAdapterContract.load()
    var families: [(name: String, cases: [[String: Any]], binding: [UInt8])] = [
      ("ordinary-send", ordinary.cases, ordinary.binding), ("batch", batch.cases, batch.binding),
    ]
    families += try VotingReviewAdapterContract.load().map { ("voting/\($0.name)", $0.cases, $0.binding) }
    return try families.compactMap { family in
      let valid = try XCTUnwrap(family.cases.first { $0["id"] as? String == "valid" })
      let raw = try XCTUnwrap(valid["review"] as? [String: Any])
      // These rigs run on the selected network's captures.
      if raw["network"] as? String != IOSVaultNetwork.selected.label { return nil }
      return (family.name, raw, try XCTUnwrap(parseRequestReview(raw, binding: family.binding)))
    }
  }

  func testReboundMessengerRejectsTheOldRoundReviewReply() {
    onMain {
      let f = IOSSigningRoundFake(self); f.holdsReview = true
      let bridge = VaultTests.signingBridgeFixture(f.rounds, ownerID: f.id, storageGate: f.gate)
      let old = NativeBridgeTestMessenger(); old.configure(bridge, presenter: nil); bridge.didBecomeActive()
      var replies = 0, oldReply: Any?
      old.call("acknowledgeSigningScanHidden", arguments: ["version": 1, "id": f.id, "handle": f.scanned()]) {
        replies += 1; oldReply = $0
      }
      XCTAssertNotNil(f.reviewed); XCTAssertNil(oldReply)
      let successor = NativeBridgeTestMessenger()
      successor.configure(bridge, presenter: nil); bridge.didBecomeActive()
      f.reviewed?()
      XCTAssertEqual(replies, 1)
      XCTAssertEqual((oldReply as? FlutterError)?.code, "vault_inactive")
      // Rebinding fences delivery. Cleanup uses the successor channel.
      var closed: Any?
      successor.call("terminateSigningOperation", arguments: ["version": 1, "id": f.id]) { closed = $0 }
      XCTAssertEqual((closed as? [String: Any])?["status"] as? String, "closed")
      XCTAssertFalse(f.rounds.hasOwner); XCTAssertFalse(f.rounds.hasCleanupFault)
      XCTAssertEqual(f.approvals, 0)
    }
  }

  func testInterruptedPublicFamilyReviewCannotResurrectAfterReplacement() throws {
    for family in try publicReviews() {
      onMain {
        let f = IOSSigningRoundFake(self); f.holdsReview = true
        f.review = { .success(family.parsed) }
        var outcome: Result<[String: Any], IOSVaultFailure>?, replies = 0
        f.rounds.acknowledgeHidden(id: f.id, handle: f.scanned()) { replies += 1; outcome = $0 }
        let complete = f.reviewed!
        f.held = true
        f.rounds.interrupt()
        XCTAssertTrue(f.rounds.hasOwner); XCTAssertTrue(f.owner.isCurrent); XCTAssertNil(outcome)
        complete()
        XCTAssertNil(outcome, "Only Rust's answer settles the close")
        XCTAssertEqual(family.parsed.bindingHex, "", "The late review is erased")
        f.drain()
        XCTAssertEqual(outcome?.failure, .cancelled, family.name); XCTAssertEqual(replies, 1)
        XCTAssertFalse(f.rounds.hasOwner); XCTAssertFalse(f.owner.isCurrent)

        f.owner = try! f.gate.reserveOwner()
        let next = String(repeating: "cd", count: 32), alias = f.begin(90, id: next)
        complete()
        XCTAssertEqual(replies, 1); XCTAssertTrue(f.rounds.hasOwner); XCTAssertTrue(f.owner.isCurrent)
        var status: String?
        f.rounds.cancelScan(id: next, handle: alias) { status = try? $0.get()["status"] as? String }
        XCTAssertEqual(status, "revoked"); XCTAssertFalse(f.rounds.hasOwner)
        XCTAssertEqual(f.approvals, 0)
      }
    }
  }

  func testPublicFamilyReviewsRejectForeignApprovalAuthorityBeforeProtectedWork() throws {
    for family in try publicReviews() {
      onMain {
        let f = IOSSigningRoundFake(self)
        // The fake answers for the binding of this exact review.
        f.review = { .success(family.parsed) }
        f.binding = family.parsed.binding
        let ready = f.review(f.scanned())!
        XCTAssertEqual(ready["phase"] as? String, "reviewing", family.name)
        XCTAssertEqual(NSDictionary(dictionary: ready["review"] as! [String: Any]), NSDictionary(dictionary: family.raw))
        let reviewId = ready["reviewId"] as! String, binding = ready["binding"] as! String
        for (operation, review, observed) in [
          (String(repeating: "12", count: 32), reviewId, binding), (f.id, String(repeating: "34", count: 32), binding),
          (f.id, reviewId, (binding.first == "0" ? "1" : "0") + String(binding.dropFirst())),
        ] {
          var failure: IOSVaultFailure?
          f.rounds.finish(id: operation, reviewId: review, binding: observed) { failure = $0.failure }
          XCTAssertEqual(failure, .native, family.name)
          XCTAssertEqual(f.approvals, 0, family.name); XCTAssertTrue(f.rounds.hasOwner, family.name)
        }
        XCTAssertTrue(f.requests.isEmpty, "A foreign approval closes nothing")
        f.rounds.terminate(id: f.id) { _ in }
        XCTAssertFalse(f.rounds.hasOwner, family.name); XCTAssertFalse(f.rounds.hasCleanupFault, family.name)
      }
    }
  }

  func testSigningRoundFinalProgressBelongsToStoppedStage() {
    onMain {
      let f = IOSSigningRoundFake(self), alias = f.begin()
      XCTAssertNotNil(f.rounds.acceptFrame(roundScan(10, state: 1, unique: 2, expected: 3), handle: alias))
      XCTAssertNil(f.rounds.readyProgress(id: f.id, handle: alias))
      XCTAssertNotNil(f.rounds.acceptFrame(roundScan(10, state: 3, unique: 4, expected: 3), handle: alias))
      XCTAssertTrue(f.rounds.cameraStopped(handle: alias, result: roundHidden(10), completeCamera: { true }))
      XCTAssertEqual(f.events.map { $0["phase"] as? String }, ["scanProgress", "scanReady"])
      XCTAssertEqual(f.events.last?["result"] as? [String: String], ["handle": alias])
      XCTAssertEqual(f.rounds.readyProgress(id: f.id, handle: alias), .init(unique: 4, expected: 3))
      XCTAssertNil(f.rounds.readyProgress(id: alias, handle: alias))
      XCTAssertNil(f.rounds.readyProgress(id: f.id, handle: f.id))
    }
  }

  func testUnifiedAdoptionNamesItsScanOrCancelsIt() {
    onMain {
      for (state, accepted) in [(UInt32(1), true), (4, false)] {
        let f = IOSSigningRoundFake(self)
        _ = f.effects.bind(VAULT_WORK_UNIFIED_SCAN, root: f.owner, protect: {}, retire: { _ in })
        let result = f.rounds.adoptUnified(id: f.id, result: roundScan(10, state: state, unique: 181, expected: 180),
          storageOwner: f.owner, selectedHandle: String(repeating: "1", count: 64), stopped: nil,
          registerCamera: { _ in true }, cameraStoppedNative: { _ in self.roundHidden(11) })
        XCTAssertEqual((try? result.get()) != nil, accepted)
        if let adoption = try? result.get() {
          XCTAssertEqual(adoption.session["signingRound"] as? Bool, true)
          XCTAssertEqual(adoption.session["replacementCandidate"] as? Bool, false)
        } else {
          XCTAssertEqual(f.requests, [VAULT_LIFECYCLE_ROUND_CANCEL], "No alias names a refused scan")
          XCTAssertTrue(f.rounds.hasCleanupFault)
        }
      }
    }
  }

  func testAQuantumStorageKeyTheSeedDoesNotOwnEndsTheRoundWithItsCause() {
    onMain {
      let f = IOSSigningRoundFake(self); f.finishes = [.failure(IOSVaultFailure.ownerFailure(33)!)]
      var failure: IOSVaultFailure?
      f.sign(f.review(f.scanned())!) { failure = $0.failure }
      XCTAssertEqual(failure, .rustStatus(33))
      let result = f.events.first { $0["phase"] as? String == "error" }?["result"] as? [String: Any]
      XCTAssertEqual(result?["nativeStatus"] as? UInt32, 33); XCTAssertNil(result?["code"])
      XCTAssertFalse(f.events.contains { $0["phase"] as? String == "response" })
      let errorIndex = f.events.firstIndex { $0["phase"] as? String == "error" }
      let revokedIndex = f.events.firstIndex { $0["phase"] as? String == "revoked" }
      XCTAssertNotNil(revokedIndex)
      if let errorIndex, let revokedIndex { XCTAssertLessThan(errorIndex, revokedIndex) }
      XCTAssertFalse(f.rounds.hasOwner)
    }
  }

  func testSigningRoundHiddenAcknowledgementPreservesNetworkCauseAndCleanup() {
    onMain {
      for status: UInt32 in [5, 11, 34, 21, 26, 27, 28, 29, 31, 32, 30, 3, 9, 99] {
        let expected: IOSVaultFailure = [5: .expired, 32: .native, 99: .native, 9: .storage][status] ?? .rustStatus(status)
        let f = IOSSigningRoundFake(self); f.prepareStatus = status
        var completions = 0, observed: IOSVaultFailure?
        f.rounds.acknowledgeHidden(id: f.id, handle: f.scanned()) { completions += 1; observed = $0.failure }
        XCTAssertEqual(observed, expected, "Native status \(status)"); XCTAssertEqual(completions, 1)
        XCTAssertEqual(f.reads + f.approvals, 0)
        XCTAssertEqual(f.rounds.hasCleanupFault, expected == .storage)
        XCTAssertFalse(f.rounds.hasOwner); XCTAssertFalse(f.owner.isCurrent)
        let payload = f.events.last?["result"] as? [String: Any]
        XCTAssertEqual(payload?["nativeStatus"] as? UInt32, expected.nativeStatus)
        XCTAssertEqual(payload?["code"] as? String, expected.nativeStatus != nil ? nil
          : expected.channelCode.replacingOccurrences(of: "vault_", with: ""))
        XCTAssertEqual(f.gate.hasCleanupFault, expected == .storage)
        let fresh = try? f.gate.reserveOwner()
        XCTAssertEqual(fresh == nil, expected == .storage, "A storage fault blocks another owner")
        fresh?.close()
      }
    }
  }

  func testTransientInactivityPausesOnlyUnifiedAndMultiFrameSigningCapture() {
    XCTAssertTrue(IOSCameraPurpose.unified.pausesOnTransientInactivity)
    XCTAssertTrue(IOSCameraPurpose.requestReview.pausesOnTransientInactivity)
    XCTAssertFalse(IOSCameraPurpose.receiveAddress.pausesOnTransientInactivity)
  }

  func testTransientInactivityRetainsTheExactMultiFrameScanner() {
    onMain {
      let f = IOSSigningRoundFake(self)
      var awake = false
      let wake = IOSRequestKeepAwakeController(idle: IOSIdlePreferenceController(read: { awake }, write: { awake = $0 }))
      f.endKeepAwake = { _ = wake.end(id: $0) }
      let alias = f.begin()
      XCTAssertTrue(f.rounds.activateKeepAwake(id: f.id, begin: wake.begin(id:)))
      // Transient inactivity: the bridge revokes keep-awake, intake stops, the scan stays.
      f.foreground = false
      XCTAssertTrue(wake.revokeAll()); XCTAssertFalse(awake)
      XCTAssertFalse(f.rounds.allowsCamera(alias)); XCTAssertTrue(f.rounds.canPauseCamera(alias))
      f.rounds.restoreKeepAwake(begin: wake.begin(id:))
      XCTAssertFalse(awake, "No grant returns while still inactive")
      f.foreground = true
      f.rounds.restoreKeepAwake(begin: wake.begin(id:))
      XCTAssertTrue(awake, "Return restores the exact scanner grant")
      XCTAssertTrue(f.rounds.allowsCamera(alias))
      XCTAssertFalse(f.rounds.canPauseCamera(String(repeating: "2", count: 64)))
      f.stop(alias)
      f.holdsPrepare = true
      f.rounds.acknowledgeHidden(id: f.id, handle: alias) { _ in }
      XCTAssertFalse(awake, "A hidden scanner releases its grant before preparation")
      f.rounds.restoreKeepAwake(begin: wake.begin(id:))
      XCTAssertFalse(awake, "Preparation cannot reacquire a scanner grant")
    }
  }

  func testSigningRoundHiddenAcknowledgementRequiresCurrentStageAlias() {
    onMain {
      let f = IOSSigningRoundFake(self), first = f.scanned()
      var signed: [String: Any]?
      f.sign(f.review(first)!) { signed = try? $0.get() }
      let predecessor = signed!["displayId"] as! String
      let second = f.begin(20)
      var blocked: IOSVaultFailure?
      f.rounds.frame(id: f.id, displayId: predecessor, index: 0) { blocked = $0.failure }
      XCTAssertEqual(blocked, .busy); blocked = nil
      f.rounds.redisplayResponse(id: f.id) { blocked = $0.failure }
      XCTAssertEqual(blocked, .busy); blocked = nil
      f.stop(second, 20)
      f.rounds.acknowledgeHidden(id: f.id, handle: first) { blocked = $0.failure }
      XCTAssertEqual(blocked, .busy)
      f.replay = true
      let replay = f.review(second)
      XCTAssertEqual(replay?["outcome"] as? String, "replay")
      XCTAssertEqual(replay?["ownerId"] as? String, f.id)
      XCTAssertEqual(f.approvals, 1)
      XCTAssertEqual(f.hide(replay!["displayId"] as! String), "hidden")
      f.metadata = { .success(self.roundFrames(frameCount: 2)) }
      f.rounds.redisplayResponse(id: f.id) { blocked = $0.failure }
      XCTAssertEqual(blocked, .native, "Metadata of another response is refused")
    }
  }

  func testSigningRoundFinalReplacementAdoptsFreshOwner() {
    onMain {
      let f = IOSSigningRoundFake(self)
      var signed: [String: Any]?
      f.sign(f.review(f.scanned())!) { signed = try? $0.get() }
      let display = signed!["displayId"] as! String
      f.operationId = String(repeating: "cd", count: 32)
      let alias = f.begin(20); f.stop(alias, 20)
      let replacement = f.review(alias)!
      XCTAssertEqual(replacement["outcome"] as? String, "replaced")
      XCTAssertEqual(replacement["id"] as? String, f.id)
      let next = replacement["ownerId"] as! String
      XCTAssertNotEqual(next, f.id)
      XCTAssertEqual((replacement["review"] as? [String: Any])?["operation_id"] as? String, f.operationId)
      var stale: String?, failure: IOSVaultFailure?
      f.rounds.terminate(id: f.id) { stale = try? $0.get()["status"] as? String }
      XCTAssertEqual(stale, "absent"); XCTAssertTrue(f.owner.isCurrent)
      f.rounds.frame(id: f.id, displayId: display, index: 0) { failure = $0.failure }
      XCTAssertEqual(failure, .native); XCTAssertTrue(f.frames.isEmpty)
      var closed: String?
      f.rounds.terminate(id: next) { closed = try? $0.get()["status"] as? String }
      XCTAssertEqual(closed, "closed")
      XCTAssertFalse(f.rounds.hasOwner); XCTAssertFalse(f.owner.isCurrent); XCTAssertFalse(f.rounds.hasCleanupFault)
      XCTAssertEqual(f.approvals, 1)
    }
  }

  func testCoveredReviewAndResponseResumeUntilCaptureRevokesTheExactOwner() {
    onMain {
      let work = IOSTestPrivateWork()
      let f = IOSSigningRoundFake(self, effects: IOSPrivateWorkEffects { _ in work })
      let alias = f.begin()
      f.foreground = false
      f.rounds.reportBackgroundDisplay()
      XCTAssertTrue(work.phases.isEmpty)
      f.stop(alias)
      var review: [String: Any]?, failure: IOSVaultFailure?
      f.rounds.acknowledgeHidden(id: f.id, handle: alias) { review = try? $0.get() }
      XCTAssertNil(review, "A covered preparation waits")
      f.foreground = true
      f.rounds.restoreKeepAwake(begin: { _ in true })
      f.rounds.reportBackgroundDisplay()
      XCTAssertEqual(work.phases.values.first, VAULT_WORK_PHASE_SIGNING_DISPLAY)
      f.foreground = false
      f.sign(review!) { failure = $0.failure }
      XCTAssertEqual(failure, .inactive); XCTAssertEqual(f.approvals, 0)
      f.foreground = true
      var response: [String: Any]?
      f.sign(review!) { response = try? $0.get() }
      let display = response!["displayId"] as! String
      var frame: [String: Any]?
      func load() { f.rounds.frame(id: f.id, displayId: display, index: 0) { failure = $0.failure; frame = try? $0.get() } }
      func modules() -> IOSSharedSpendFrame { .init(size: 21, count: 1, modules: [UInt8](repeating: 0x31, count: 441)) }
      f.foreground = false; load()
      XCTAssertEqual(failure, .inactive); XCTAssertTrue(f.frames.isEmpty)
      f.foreground = true; load(); f.foreground = false
      let late = modules()
      f.frames.removeFirst()(.success(late))
      XCTAssertEqual(failure, .inactive); XCTAssertNil(late.typedData()); XCTAssertNil(frame)
      f.foreground = true; load()
      f.frames.removeFirst()(.success(modules()))
      XCTAssertEqual(frame?["displayId"] as? String, display)
      load()
      f.rounds.notifyPrivacyRevocation(cause: .capture); f.rounds.interrupt()
      f.frames.removeFirst()(.success(modules()))
      XCTAssertEqual(failure, .cancelled); XCTAssertNil(frame)
      XCTAssertFalse(f.rounds.hasOwner); XCTAssertEqual(f.ends, 1)
      XCTAssertEqual((f.events.last?["result"] as? [String: String])?["cause"], "capture")
    }
  }

  func testSigningRoundFramesAreSerializedTypedAndFencedAfterConceal() {
    onMain {
      let f = IOSSigningRoundFake(self); f.fragmentCount = 32
      var response: [String: Any]?
      f.sign(f.review(f.scanned())!) { response = try? $0.get() }
      let display = response!["displayId"] as! String
      var first: [String: Any]?, replies = 0, overlap: IOSVaultFailure?
      f.rounds.frame(id: f.id, displayId: display, index: 31) { replies += 1; first = try? $0.get() }
      f.rounds.frame(id: f.id, displayId: display, index: 30) { overlap = $0.failure }
      XCTAssertEqual(overlap, .native); XCTAssertEqual(f.frameIndexes, [31])
      let frame = IOSSharedSpendFrame(size: 21, count: 32, modules: [UInt8](repeating: 0x31, count: 441))
      f.frames.removeFirst()(.success(frame))
      XCTAssertEqual(Set(first!.keys), ["version", "id", "displayId", "index", "count", "size", "modules"])
      XCTAssertEqual(first?["index"] as? Int, 31); XCTAssertEqual(first?["count"] as? Int, 32)
      XCTAssertEqual((first?["modules"] as? FlutterStandardTypedData)?.data, Data(repeating: 0x31, count: 441))
      XCTAssertNil(frame.string(), "The borrowed matrix is erased after delivery"); XCTAssertEqual(replies, 1)

      var stale: IOSVaultFailure?
      f.rounds.frame(id: f.id, displayId: display, index: 30) { stale = $0.failure }
      f.held = true
      var hidden: String?
      f.rounds.concealResponse(id: f.id, displayId: display) { hidden = try? $0.get()["status"] as? String }
      XCTAssertNil(hidden, "Hiding is answered only after the frame worker ends")
      XCTAssertTrue(f.rounds.hasPrivatePresentation)
      let late = IOSSharedSpendFrame(size: 21, count: 32, modules: [UInt8](repeating: 0x30, count: 441))
      f.frames.removeFirst()(.success(late))
      XCTAssertEqual(stale, .cancelled); XCTAssertNil(late.string())
      XCTAssertFalse(f.rounds.hasPrivatePresentation)
      f.rounds.reportDelayedCleanup()
      XCTAssertEqual(f.events.last?["phase"] as? String, "cleanupDelayed"); XCTAssertNil(hidden)
      f.drain()
      XCTAssertEqual(hidden, "hidden")
      var again: [String: Any]?
      f.rounds.redisplayResponse(id: f.id) { again = try? $0.get() }
      XCTAssertNotEqual(again?["displayId"] as? String, display); XCTAssertEqual(f.approvals, 1)
    }
  }

  func testReplacementAliasRefusalWaitsForTheCloseAndKeepsTheResponseRedisplayable() {
    onMain {
      let f = IOSSigningRoundFake(self); f.signedPredecessor()
      f.operationId = String(repeating: "cd", count: 32)
      let alias = f.begin(20); f.stop(alias, 20)
      f.rejectedAlias = f.aliases + 1
      f.held = true
      var failure: IOSVaultFailure?, answer: [String: Any]?
      f.rounds.acknowledgeHidden(id: f.id, handle: alias) { result in
        failure = result.failure; answer = try? result.get()
      }
      XCTAssertNil(failure, "The caller waits for Rust's close answer")
      XCTAssertNil(answer)
      f.drain()
      XCTAssertEqual(failure, .native); XCTAssertNil(answer)
      XCTAssertTrue(f.rounds.hasOwner, "The signed predecessor stays owned")
      var response: [String: Any]?
      f.metadata = { .success(self.roundFrames(operationId: String(repeating: "ab", count: 32))) }
      f.rounds.redisplayResponse(id: f.id) { response = try? $0.get() }
      XCTAssertNotNil(response)
      XCTAssertEqual(f.approvals, 1, "Redisplay needs no new approval")
      XCTAssertTrue(f.rounds.canStart(id: f.id), "A following scan can start")
      let next = f.begin(30)
      XCTAssertFalse(next.isEmpty)
      XCTAssertTrue(f.rounds.allowsCamera(next))
    }
  }

  func testSigningRoundCancelledFinalCandidateRestoresRetainedPredecessor() {
    onMain {
      let f = IOSSigningRoundFake(self); f.signedPredecessor()
      f.rounds.cancelHandle(id: f.id, handle: f.begin(40))
      XCTAssertTrue(f.rounds.canStart(id: f.id)); XCTAssertEqual(f.ends, 0)
      var response: [String: Any]?
      f.rounds.redisplayResponse(id: f.id) { response = try? $0.get() }
      XCTAssertNotNil(response); XCTAssertEqual(f.approvals, 1)
    }
  }

  func testSigningRoundDeniedFinishRetainsOwnerWithoutOldResponse() {
    onMain {
      let f = IOSSigningRoundFake(self); f.signedPredecessor()
      f.operationId = String(repeating: "cd", count: 32)
      let alias = f.begin(40); f.stop(alias, 40)
      f.finishes = [.failure(.denied)]
      var failure: IOSVaultFailure?
      f.sign(f.review(alias)!) { failure = $0.failure }
      XCTAssertEqual(failure, .denied); XCTAssertEqual(f.ends, 1); XCTAssertEqual(f.rollbacks, 0)
      XCTAssertTrue(f.rounds.canStart(id: f.id))
      f.rounds.redisplayResponse(id: f.id) { failure = $0.failure }
      XCTAssertEqual(failure, .cancelled)
    }
  }

  func testCleanupDelayedLifecycleEffectReachesTheSigningRound() {
    onMain {
      let f = IOSSigningRoundFake(self)
      XCTAssertNotNil(f.review(f.scanned()))
      let bridge = VaultTests.signingBridgeFixture(f.rounds, storageGate: f.gate) { _, _, _, _ in
        VaultLifecycleResult(status: 0, effects: VAULT_LIFECYCLE_EFFECT_CLEANUP_DELAYED, reply: 0, flags: 0,
          ticket: 0, wake_ms: 0)
      }
      withExtendedLifetime(bridge) { _ = bridge.vault.lifecycleDriver.send(VAULT_LIFECYCLE_WAKE) }
      XCTAssertEqual(f.events.last?["phase"] as? String, "cleanupDelayed")
      XCTAssertEqual(f.events.last?["id"] as? String, f.id)
      XCTAssertEqual((f.events.last?["result"] as? [String: Any])?.count, 0)
    }
  }

  func testPrivacyRevocationRetiresTheVisibleReviewAndNotifiesItsExactOwnerOnce() {
    onMain {
      for screenshot in [false, true] {
        let f = IOSSigningRoundFake(self)
        XCTAssertNotNil(f.review(f.scanned()))
        let bridge = VaultTests.signingBridgeFixture(f.rounds, ownerID: f.id, storageGate: f.gate)
        f.events.removeAll()
        if screenshot { bridge.revokePrivatePresentation(cause: .screenshot) } else { bridge.captureProtectionChanged() }
        bridge.captureProtectionChanged()
        XCTAssertEqual(f.events.count, 1)
        XCTAssertEqual(f.events.first?["id"] as? String, f.id)
        XCTAssertEqual(f.events.first?["phase"] as? String, "revoked")
        XCTAssertEqual(f.events.first?["result"] as? [String: String], ["cause": screenshot ? "other" : "capture"])
        XCTAssertFalse(f.rounds.hasOwner); XCTAssertEqual(f.ends, 1); XCTAssertEqual(f.approvals, 0)
      }
    }
  }

  func testSigningRoundCancellationRetainsFrozenReviewForFreshRetry() {
    onMain {
      for failure: IOSVaultFailure in [.cancelled, .expired] {
        let f = IOSSigningRoundFake(self); f.signedPredecessor()
        f.operationId = String(repeating: "cd", count: 32)
        let alias = f.begin(40); f.stop(alias, 40)
        let review = f.review(alias)!
        f.finishes = [.failure(failure)]
        var observed: IOSVaultFailure?, response: [String: Any]?
        f.sign(review) { observed = $0.failure }
        XCTAssertEqual(observed, failure); XCTAssertEqual(f.rollbacks, 1); XCTAssertEqual(f.ends, 0)
        XCTAssertTrue(f.rounds.hasSigningDisplay)
        XCTAssertFalse(f.rounds.canStart(id: f.id))
        f.sign(review) { response = try? $0.get() }
        XCTAssertEqual(response?["phase"] as? String, "response")
        XCTAssertEqual(f.approvals, 3)
      }
    }
  }

  func testNativeApprovalRefusalEndsTheRoundWithTheCredentialTerminalReply() {
    onMain {
      for (status, code) in [(UInt32(5), "expired"), (4, "busy")] {
        for prior in [false, true] {
          let f = IOSSigningRoundFake(self)
          if prior { f.signedPredecessor(); f.operationId = String(repeating: "cd", count: 32) }
          let alias = f.begin(40); f.stop(alias, 40)
          let review = f.review(alias)!
          let (vault, verify) = VaultTests.signingApprovalFixture(status: status)
          f.finish = { token, binding, trace, admit, done in
            vault.finishSigningRound(review: token, binding: binding, admitted: admit, diagnostics: trace, completion: done)
          }
          let owner = review["ownerId"] as! String
          let bridge = VaultTests.signingBridgeFixture(f.rounds, ownerID: owner)
          let peer = NativeBridgeTestMessenger(); peer.configure(bridge, presenter: nil); bridge.didBecomeActive()
          var raw: Any?, reply: Any?
          peer.startReply = { raw = $0 }
          peer.call("finishSharedSpend", arguments: ["version": 1, "id": owner, "reviewId": review["reviewId"]!,
                                                     "binding": review["binding"]!]) { reply = $0 }
          XCTAssertEqual((reply as? FlutterError)?.code, "vault_\(code)")
          let terminal = raw as? [String: Any] ?? [:]
          XCTAssertEqual(terminal["next"] as? String, "failed"); XCTAssertEqual(terminal["code"] as? String, code)
          XCTAssertNil(terminal["phase"], "A purpose error dictionary changes the Dart error code")
          XCTAssertTrue(f.events.contains { $0["phase"] as? String == "error" })
          XCTAssertNil(peer.credentialChallenge)
          XCTAssertFalse(f.rounds.hasOwner); XCTAssertEqual(f.ends, 1); XCTAssertEqual(f.rollbacks, 0)
          verify()
        }
      }
    }
  }

  func testStorageFailureReportsOneErrorEventPerClose() {
    onMain {
      let f = IOSSigningRoundFake(self); f.prepareStatus = 9
      XCTAssertNil(f.review(f.scanned()))
      XCTAssertTrue(f.rounds.hasCleanupFault)
      XCTAssertFalse(f.rounds.hasOwner)
      let errors = f.events.filter { $0["phase"] as? String == "error" }
      XCTAssertEqual(errors.count, 1)
      XCTAssertEqual(errors.first?["result"] as? [String: String], ["code": "storage"])
    }
  }

  func testStorageFailureRetainsItsCodeWhenItInvalidatesTheWalletContext() {
    onMain {
      let f = IOSSigningRoundFake(self); f.prepareStatus = 9
      let bridge = VaultTests.signingBridgeFixture(f.rounds, ownerID: f.id, storageGate: f.gate)
      let alias = f.scanned()
      let peer = NativeBridgeTestMessenger(); peer.configure(bridge, presenter: nil); bridge.didBecomeActive()
      var reply: Any?
      peer.call("acknowledgeSigningScanHidden", arguments: ["version": 1, "id": f.id, "handle": alias]) { reply = $0 }
      XCTAssertTrue(f.gate.hasCleanupFault)
      if let error = reply as? FlutterError { XCTAssertEqual(error.code, "vault_storage") }
      else { XCTAssertEqual((reply as? [String: Any])?["code"] as? String, "storage") }
      peer.call("startSigningScan", arguments: ["version": 1, "id": f.id]) { reply = $0 }
      XCTAssertEqual((reply as? FlutterError)?.code, "vault_storage")
    }
  }

  func testExplicitSigningCredentialRevokeWaitsForDrainAndRetriesTheSameReview() {
    checkSigningCredentialRevoke("explicit")
  }

  func testNativeExpiredSigningCredentialRequiresNewApprovalForSameReview() {
    checkSigningCredentialRevoke("expired")
  }

  func testCapturedSigningCredentialRevokeDrainsThenRetiresWithoutRetry() {
    checkSigningCredentialRevoke("capture")
  }

  private func checkSigningCredentialRevoke(_ exit: String) {
    onMain {
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }!
      let previous = scene.windows.first { $0.isKeyWindow }
      let host = UIViewController(), window = UIWindow(windowScene: scene)
      window.rootViewController = host; window.makeKeyAndVisible()
      defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
      let f = IOSSigningRoundFake(self); f.holdsFinish = true
      let bridge = VaultTests.signingBridgeFixture(f.rounds, ownerID: f.id)
      let peer = NativeBridgeTestMessenger(); peer.configure(bridge, presenter: host); bridge.didBecomeActive()
      let review = f.review(f.scanned())!
      var drain: (() -> Void)?
      // The prompt belongs to the approval that the fake just admitted.
      f.onAdmitted = {
        let prompt = IOSCredentialPrompt(purpose: .authorize) { result in
          guard case .failure(let failure) = result else {
            if case .success(let input) = result { input.erase() }
            return XCTFail("No credential is submitted")
          }
          drain = { f.finished?(.failure(exit == "expired" ? .expired : failure)) }
        }
        try! bridge.requestCredential(prompt, from: host, current: { true })
      }
      let request: [String: Any] = ["version": 1, "id": f.id, "reviewId": review["reviewId"]!, "binding": review["binding"]!]
      var answer: Any?
      XCTAssertTrue(f.rounds.hasSigningDisplay)
      peer.call("finishSharedSpend", arguments: request) { answer = $0 }
      XCTAssertFalse(f.rounds.hasSigningDisplay)
      XCTAssertEqual(peer.credentialChallenge?["purpose"] as? String, "authorize")
      if exit == "capture" { bridge.revokePrivatePresentation() }
      else { XCTAssertEqual(peer.credentialAction(.back), .accepted) }
      XCTAssertNil(answer, "Revocation must wait for accepted native work")
      XCTAssertEqual(f.ends, 0, "The authorizing parent must survive until its callback")
      XCTAssertNotNil(drain)
      drain?(); drain = nil
      XCTAssertNotNil(answer, "The purpose callback must settle the credential operation")
      XCTAssertNil(bridge.testCredentialPrompt)
      let retryable = exit != "capture"
      XCTAssertEqual(f.ends, retryable ? 0 : 1); XCTAssertEqual(f.rollbacks, retryable ? 1 : 0)
      peer.call("finishSharedSpend", arguments: request) { answer = $0 }
      XCTAssertEqual(f.approvals, retryable ? 2 : 1, "Only a kept review can be approved again")
      if retryable {
        XCTAssertEqual(peer.credentialChallenge?["purpose"] as? String, "authorize")
        bridge.revokePrivatePresentation(); drain?(); drain = nil
        XCTAssertEqual(f.ends, 1)
      }
    }
  }

  // MARK: - Preparation

  func testPreparationFailureKeepsThePreviousOwnerAndResponse() {
    onMain {
      for failure in ["decode", "review alias", "owner alias", "binding"] {
        let f = IOSSigningRoundFake(self); f.signedPredecessor()
        let original = f.operationId
        let alias = f.begin(20); f.stop(alias, 20)
        f.operationId = String(repeating: "cd", count: 32)
        switch failure {
        case "decode": f.review = { .failure(.native) }
        case "review alias": f.rejectedAlias = f.aliases + 1
        case "owner alias": f.rejectedAlias = f.aliases + 2
        default: f.binding = [UInt8](repeating: 8, count: 32)
        }
        var observed: IOSVaultFailure?
        f.rounds.acknowledgeHidden(id: f.id, handle: alias) { observed = $0.failure }
        XCTAssertEqual(observed, .native, failure); XCTAssertEqual(f.commits, 1, "Only the predecessor committed")
        XCTAssertEqual(f.requests.last, VAULT_LIFECYCLE_ROUND_CANCEL)
        f.operationId = original; f.review = nil
        var response: [String: Any]?
        f.rounds.redisplayResponse(id: f.id) { response = try? $0.get() }
        XCTAssertNotNil(response, failure); XCTAssertEqual(f.approvals, 1)
      }
    }
  }

  func testAnUnusableCommitReceiptIsNeverAdoptedOrRepeated() {
    onMain {
      var refused = VaultRoundCommitResult(); refused.status = 8
      var uncommitted = VaultRoundCommitResult(); uncommitted.state = 1; uncommitted.review = roundScan(22).scan
      var unnamed = VaultRoundCommitResult(); unnamed.state = 2
      for (receipt, expected) in [(refused, IOSVaultFailure.rustStatus(8)), (uncommitted, .native), (unnamed, .native)] {
        let f = IOSSigningRoundFake(self); f.commitReceipts = [receipt]
        var failure: IOSVaultFailure?
        f.rounds.acknowledgeHidden(id: f.id, handle: f.scanned()) { failure = $0.failure }
        XCTAssertEqual(failure, expected); XCTAssertEqual(f.commits, 1)
        XCTAssertFalse(f.rounds.hasOwner); XCTAssertFalse(f.rounds.hasCleanupFault)
      }
    }
  }

  func testPreparedReviewAndCommitWaitForResumeWithoutResubmission() {
    onMain {
      for step in ["before read", "before commit", "after commit", "refused dispatch"] {
        let f = IOSSigningRoundFake(self); f.signedPredecessor()
        let alias = f.begin(20); f.stop(alias, 20)
        f.operationId = String(repeating: "cd", count: 32)
        f.holdsPrepare = step == "before read"; f.holdsReview = step == "before commit"; f.holdsCommit = step == "after commit"
        // The lifecycle fence prevented dispatch, so nothing was committed.
        if step == "refused dispatch" { f.commitReceipts = [nil]; f.holdsCommit = true }
        var reply: [String: Any]?
        f.rounds.acknowledgeHidden(id: f.id, handle: alias) { reply = try? $0.get() }
        f.foreground = false
        f.prepared?(); f.reviewed?(); f.committed?()
        XCTAssertNil(reply, step); XCTAssertTrue(f.rounds.ownsHandle(alias))
        f.holdsCommit = false; f.foreground = true
        f.rounds.restoreKeepAwake(begin: { _ in XCTFail("No scanner remains"); return false })
        XCTAssertEqual(reply?["outcome"] as? String, "replaced", step)
        XCTAssertEqual(f.commits, step == "refused dispatch" ? 3 : 2, step)
      }
    }
  }

  func testOriginalScanCancelsItsUndeliveredReviewUntilTheFirstApproval() {
    onMain {
      for approved in [false, true] {
        let f = IOSSigningRoundFake(self), alias = f.scanned()
        let review = f.review(alias)!
        if approved { f.finishes = [.failure(.cancelled)]; f.sign(review) }
        var status: String?
        f.rounds.cancelScan(id: f.id, handle: alias) { status = try? $0.get()["status"] as? String }
        XCTAssertEqual(status, approved ? "absent" : "revoked")
        XCTAssertEqual(f.rounds.hasOwner, approved)
      }
    }
  }

  func testSigningRoundRejectedReplacementStagesRetainSignedPredecessorWithoutAnotherApproval() {
    onMain {
      for stage in ["frame", "camera", "prepare"] {
        let f = IOSSigningRoundFake(self); f.signedPredecessor()
        let alias = f.begin(20)
        switch stage {
        case "frame":
          var refused = VaultRoundScanResult(); refused.status = 3
          XCTAssertNil(f.rounds.acceptFrame(refused, handle: alias))
        case "camera":
          var refused = VaultRoundHiddenResult(); refused.status = 1
          XCTAssertFalse(f.rounds.cameraStopped(handle: alias, result: refused, completeCamera: { true }))
        default:
          f.stop(alias, 20); f.prepareStatus = 3
          XCTAssertNil(f.review(alias))
        }
        XCTAssertEqual(f.events.last?["phase"] as? String, "error", stage)
        XCTAssertTrue(f.rounds.canStart(id: f.id), stage)
        var response: [String: Any]?
        f.rounds.redisplayResponse(id: f.id) { response = try? $0.get() }
        XCTAssertNotNil(response, stage); XCTAssertEqual(f.approvals, 1)
      }
    }
  }

  func testSigningRoundInternalStatusBlocksCustodyAtBeginAndDuringScan() {
    onMain {
      for failAtBegin in [true, false] {
        let f = IOSSigningRoundFake(self)
        var internalError = VaultRoundScanResult(); internalError.status = 9
        if failAtBegin {
          XCTAssertEqual(f.rounds.adopt(id: f.id, begin: internalError, storageOwner: f.owner).failure, .storage)
        } else { XCTAssertNil(f.rounds.acceptFrame(internalError, handle: f.begin())) }
        XCTAssertTrue(f.rounds.hasCleanupFault); XCTAssertFalse(f.rounds.hasOwner)
        do {
          try f.gate.reserveOwner().close()
          XCTFail("A storage fault must block another owner")
        } catch { XCTAssertEqual(error as? IOSVaultFailure, .storage) }
      }
    }
  }

  func testSigningRoundPreservesOnlyCanonicalTypedRequestRefusals() {
    onMain {
      for status: UInt32 in [1, 3, 8, 11, 13, 19, 20, 21, 22, 23, 26, 27, 28, 29, 30, 31, 32, 33] {
        let f = IOSSigningRoundFake(self)
        var refusal = VaultRoundScanResult(); refusal.status = status
        XCTAssertNil(f.rounds.acceptFrame(refusal, handle: f.begin()))
        let result = f.events.last?["result"] as? [String: Any]
        XCTAssertEqual(result?["nativeStatus"] as? UInt32, status == 32 ? nil : status)
        XCTAssertEqual(result?["code"] as? String, status == 32 ? "native" : nil)
        XCTAssertFalse(f.rounds.hasOwner); XCTAssertEqual(f.reads + f.approvals, 0)
      }
    }
  }

  // MARK: - Closing

  func testSigningRoundScanningTerminationDrainsBeforeClosingOwner() {
    onMain {
      let f = IOSSigningRoundFake(self), alias = f.begin()
      f.held = true
      var closed: [String] = []
      for _ in 0..<2 { f.rounds.terminate(id: f.id) { closed.append(try! $0.get()["status"] as! String) } }
      XCTAssertTrue(closed.isEmpty); XCTAssertTrue(f.rounds.hasOwner); XCTAssertTrue(f.owner.isCurrent)
      XCTAssertFalse(f.rounds.allowsCamera(alias)); XCTAssertFalse(f.rounds.canStart(id: f.id))
      f.drain()
      XCTAssertEqual(closed, ["closed", "closed"])
      XCTAssertFalse(f.rounds.hasOwner); XCTAssertFalse(f.owner.isCurrent); XCTAssertFalse(f.rounds.hasCleanupFault)
    }
  }

  func testSigningRoundScanningTerminationPreservesDrainFailure() {
    onMain {
      let f = IOSSigningRoundFake(self); _ = f.begin(); f.held = true
      var failure: IOSVaultFailure?
      f.rounds.terminate(id: f.id) { failure = $0.failure }
      f.drain(9)
      XCTAssertEqual(failure, .storage); XCTAssertTrue(f.rounds.hasCleanupFault); XCTAssertTrue(f.gate.hasCleanupFault)
    }
  }

  func testSigningRoundCancellingInterruptRetainsScanThroughDrain() {
    onMain {
      let f = IOSSigningRoundFake(self); f.signedPredecessor()
      let alias = f.begin(20); f.held = true
      var retained: Bool?
      f.rounds.cancelScan(id: f.id, handle: alias) { retained = try? $0.get()["retained"] as? Bool }
      f.rounds.interrupt()
      XCTAssertNil(retained); XCTAssertTrue(f.rounds.hasOwner)
      f.drain()
      XCTAssertEqual(retained, false, "The stronger close ends the response too")
      XCTAssertFalse(f.rounds.hasOwner); XCTAssertFalse(f.owner.isCurrent)
    }
  }

  func testIndependentCancellationJoinsAutonomousInflightDrain() {
    onMain {
      for cameraFirst in [true, false] { for status: UInt32 in [0, 9] {
        let f = IOSSigningRoundFake(self); f.signedPredecessor()
        let alias = f.begin(20); f.stop(alias, 20)
        f.held = true; f.holdsPrepare = cameraFirst; f.prepareStatus = cameraFirst ? 0 : 33
        var preparation: IOSVaultFailure?, reply: [String: Any]?, failure: IOSVaultFailure?
        f.rounds.acknowledgeHidden(id: f.id, handle: alias) { preparation = $0.failure }
        if cameraFirst { f.rounds.cancelHandle(id: f.id, handle: alias) }
        func cancel(_ handle: String) {
          reply = nil
          f.rounds.cancelScan(id: f.id, handle: handle) { reply = try? $0.get(); failure = $0.failure }
        }
        cancel(alias)
        XCTAssertNil(reply); XCTAssertFalse(f.rounds.canStart(id: f.id))
        f.prepared?()
        XCTAssertNil(reply, "A late native callback cannot finish the worker drain")
        f.drain(status)
        XCTAssertEqual(f.approvals, 1)
        if status == 9 {
          XCTAssertEqual(failure, .storage); XCTAssertEqual(preparation, cameraFirst ? .storage : .rustStatus(33))
          XCTAssertTrue(f.rounds.hasCleanupFault)
          return
        }
        XCTAssertEqual(reply?["status"] as? String, "revoked"); XCTAssertEqual(reply?["retained"] as? Bool, true)
        XCTAssertEqual(Set(reply!.keys), ["version", "id", "status", "retained"])
        XCTAssertEqual(preparation, cameraFirst ? .cancelled : .rustStatus(33))
        cancel(String(repeating: "f", count: 64)); XCTAssertEqual(reply?["retained"] as? Bool, false)
        cancel(alias); XCTAssertEqual(reply?["status"] as? String, "absent"); XCTAssertEqual(reply?["retained"] as? Bool, true)
        _ = f.begin(30)
        cancel(alias); XCTAssertEqual(reply?["retained"] as? Bool, false, "A fresh scan ends the old association")
      }}
    }
  }

  private func cancelThroughBridge(_ f: IOSSigningRoundFake, _ alias: String)
    -> (bridge: NativeBridge, camera: IOSCameraAdmission, cancel: (@escaping (Any?) -> Void) -> Void) {
    let bridge = VaultTests.signingBridgeFixture(f.rounds, ownerID: f.id, storageGate: f.gate)
    let peer = NativeBridgeTestMessenger(); peer.configure(bridge, presenter: nil); bridge.didBecomeActive()
    NativeBridgeTestMessenger.resumeReadiness(for: bridge)
    let presentation = Mirror(reflecting: bridge).children.first { $0.label == "scanPreviewPresentation" }!.value as! IOSScanPreviewPresentation
    let camera = IOSCameraAdmission(token: 1, viewId: 90, handle: alias, generation: 1, purpose: .requestReview)
    XCTAssertTrue(presentation.registerCameraWork(id: f.id, admission: camera))
    return (bridge, camera, { done in
      peer.call("cancelSigningScan", arguments: ["version": 1, "id": f.id, "handle": alias]) { done($0) }
    })
  }

  func testIndependentBridgeRevalidatesRevokedAndAbsentAfterCameraDrain() {
    onMain { for alreadyAborted in [false, true] { for storageFault in [false, true] {
      let f = IOSSigningRoundFake(self); f.signedPredecessor(); let alias = f.begin(20)
      let (bridge, camera, cancel) = cancelThroughBridge(f, alias)
      if alreadyAborted { f.rounds.cancelHandle(id: f.id, handle: alias) }
      var raw: Any?, deliveries = 0
      cancel { deliveries += 1; raw = $0 }
      XCTAssertEqual(deliveries, 0, "Native success must wait for exact camera drain")
      if storageFault { f.gate.block() } else { f.rounds.terminate(id: f.id) { _ in } }
      bridge.scanPreviewCameraDrained(IOSCameraAdmission(token: camera.token, viewId: camera.viewId, handle: camera.handle,
        generation: camera.generation &+ 1, purpose: camera.purpose))
      XCTAssertEqual(deliveries, 0, "A stale drain must not deliver")
      bridge.scanPreviewCameraDrained(camera)
      XCTAssertEqual(deliveries, 1)
      if storageFault { assertSharedSpendStorageFailure(raw, id: f.id) } else {
        let reply = raw as? [String: Any]
        XCTAssertEqual(reply?["retained"] as? Bool, false)
        XCTAssertEqual(reply?["status"] as? String, alreadyAborted ? "absent" : "revoked")
      }
      XCTAssertEqual(f.approvals, 1)
    }}}
  }

  func testIndependentBridgePreservesLiveRetentionAndNativeDrainFailure() {
    onMain { for status: UInt32 in [0, 9] {
      let f = IOSSigningRoundFake(self); f.signedPredecessor(); let alias = f.begin(20)
      let (bridge, camera, cancel) = cancelThroughBridge(f, alias)
      f.held = true
      var raw: Any?, deliveries = 0
      cancel { deliveries += 1; raw = $0 }
      f.drain(status)
      XCTAssertEqual(deliveries, status == 0 ? 0 : 1)
      bridge.scanPreviewCameraDrained(camera)
      XCTAssertEqual(deliveries, 1)
      if status == 0 {
        XCTAssertEqual((raw as? [String: Any])?["retained"] as? Bool, true); XCTAssertTrue(f.owner.isCurrent)
      } else { assertSharedSpendStorageFailure(raw, id: f.id) }
      XCTAssertEqual(f.approvals, 1)
    }}
  }

  func testFinalSigningFragmentThroughTheBridgeReachesCameraStop() throws {
    try assertFinalSigningFragmentThroughBridge(covered: false)
  }

  func testFinalSigningFragmentThroughTheBridgeReachesCameraStopUnderCover() throws {
    try assertFinalSigningFragmentThroughBridge(covered: true)
  }

  private func assertFinalSigningFragmentThroughBridge(covered: Bool) throws {
    let source = try XCTUnwrap(Bundle(for: SharedSpendTests.self).url(
      forResource: "prepared-round-frames", withExtension: "json"))
    let corpus = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: source)) as? [String: Any])
    XCTAssertEqual(corpus["schema"] as? String, "vault.prepared-review-ios-fixture.v1")
    XCTAssertEqual(corpus["public_fixture"] as? Bool, true)
    let frames = try XCTUnwrap((corpus["frames"] as? [String: [String]])?["ordinary"])
    XCTAssertEqual(frames.count, 8)
    XCTAssertTrue(frames.allSatisfy(IOSQrFrameValidator.isValidFragment))

    let admission = IOSRustAdmission(), gate = IOSVaultStorageGate()
    let fixture = try VaultTests.realSigningRoundBridgeFixture(admission: admission, storageGate: gate)
    let bridge = fixture.bridge, vault = fixture.vault
    let id = String(repeating: "a", count: 64)
    var root: IOSVaultStorageGate.Owner?
    var camera: IOSCameraAdmission?
    var active = true
    defer {
      onMain {
        if let camera, bridge.cameraAdmissions.isActive(camera) { bridge.releaseCamera(camera) }
        if bridge.signingRounds.hasOwner { bridge.signingRounds.interrupt() }
        if !active { bridge.didBecomeActive() }
        vault.stop()
      }
      if !phaseIsNone() {
        let drained = expectation(for: NSPredicate { _, _ in self.phaseIsNone() }, evaluatedWith: nil)
        wait(for: [drained], timeout: 8)
      }
      let cleaned = expectation(description: "native cleanup")
      onMain { vault.cancel { _ in cleaned.fulfill() } }
      wait(for: [cleaned], timeout: 8)
      onMain { root?.close() }
      withExtendedLifetime(bridge) {}
      onMain { try? fixture.store.lockUntilSettled() }
      try? FileManager.default.removeItem(at: fixture.directory)
    }

    onMain {
      bridge.didBecomeActive()
      do { root = try gate.reserveOwner() } catch { XCTFail("reserve root: \(error)"); return }
      var begin = vault_custody_round_scan_begin()
      XCTAssertEqual(begin.status, 0)
      let accepted = try? bridge.signingRounds.adopt(id: id, begin: begin, storageOwner: root!).get()
      guard let accepted else { XCTFail("adopt real round"); return }
      root = nil
      XCTAssertTrue(bridge.cameraAdmissions.beginScan(accepted.handle, purpose: .requestReview))
      camera = bridge.reserveCamera(viewId: 90, handle: accepted.handle)
      XCTAssertNotNil(camera)
      if let camera { XCTAssertTrue(bridge.attachCamera(camera) {}) }
    }
    guard let camera else { return }

    for (index, fragment) in frames.enumerated() {
      let isLast = index == frames.count - 1
      let replied = expectation(description: "frame \(index)")
      var response: [String: Any] = [:]
      onMain {
        bridge.submitScanFrame(admission: camera, fragment: fragment) { data in
          response = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
          replied.fulfill()
        }
        if isLast && covered {
          let deadline = Date().addingTimeInterval(8)
          while vault_round_phase() != VAULT_ROUND_PHASE_STOPPING && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.001)
          }
          XCTAssertEqual(vault_round_phase(), VAULT_ROUND_PHASE_STOPPING)
          bridge.willResignActive()
          active = false
        }
      }
      wait(for: [replied], timeout: 8)
      XCTAssertEqual(response["ok"] as? Bool, true, "frame \(index): \(response)")
      XCTAssertEqual(response["status"] as? String,
        isLast ? "sharedSpendAccepted" : "incomplete", "frame \(index): \(response)")
    }

    onMain {
      if covered {
        bridge.didBecomeActive()
        active = true
      }
      XCTAssertTrue(bridge.confirmSharedSpendCameraStopped(camera))
      XCTAssertFalse(bridge.cameraAdmissions.hasOwner)
    }
  }

  private func phaseIsNone() -> Bool {
    if Thread.isMainThread { return vault_round_phase() == VAULT_ROUND_PHASE_NONE }
    return DispatchQueue.main.sync { vault_round_phase() == VAULT_ROUND_PHASE_NONE }
  }
}

private extension Result where Failure == IOSVaultFailure {
  var failure: IOSVaultFailure? { if case .failure(let value) = self { return value }; return nil }
}
