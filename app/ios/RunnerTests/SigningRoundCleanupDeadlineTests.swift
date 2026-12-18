import XCTest
@testable import Runner

/// Cleanup that outlives its notice deadline: the owner stays installed and
/// keeps refusing new requests, reports one non-terminal delay and settles only
/// on the real native result. Late completion recovers without a fault.
extension SharedSpendTests {
  /// Main-thread clock whose timers fire only when a test advances it.
  private final class ManualSchedule {
    private var clock: TimeInterval = 0
    private var next = 0
    private var timers: [Int: (due: TimeInterval, work: () -> Void)] = [:]
    var armed: Int { timers.count }

    func schedule(_ delay: TimeInterval, _ work: @escaping () -> Void) -> () -> Void {
      next += 1
      let id = next
      timers[id] = (clock + delay, work)
      return { [weak self] in self?.timers[id] = nil }
    }

    func advance(_ interval: TimeInterval) {
      clock += interval
      for (id, timer) in timers.filter({ $0.value.due <= clock }).sorted(by: { $0.key < $1.key })
      where timers.removeValue(forKey: id) != nil { timer.work() }
    }
  }

  private final class CleanupFixture {
    let test: SharedSpendTests
    let id = String(repeating: "a", count: 64)
    let nextId = String(repeating: "c", count: 64)
    let schedule = ManualSchedule()
    let gate = IOSVaultStorageGate()
    lazy var owner = try! gate.reserveOwner()
    var events: [[String: Any]] = []
    var aliases = 0
    var cancelStatus: UInt32 = 0, terminalStatus: UInt32 = 0, concealStatus: UInt32 = 0
    var holdFinish = false
    var signed: (() -> Void)?
    var protectedCancels = 0, holdProtected = false
    var protectedReleased: ((Bool) -> Void)?
    var holdPrepare = false, holdFrame = false, loseReceipt = false
    var receiptQuery: ((VaultRoundCommitResult) -> Void)?
    var receiptDeadline: TimeInterval?
    var prepare: (() -> Void)?
    var frame: ((Result<IOSSharedSpendFrame, IOSVaultFailure>) -> Void)?
    var drain: ((UInt32) -> Void)?
    var abort: ((VaultRoundAbortResult) -> Void)?
    var retire: ((UInt32) -> Void)?
    init(_ test: SharedSpendTests) { self.test = test }

    lazy var rounds = IOSSigningRoundCoordinator(
      workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, retireRoot: { _ in },
      now: { 100 }, foreground: { true },
      acknowledge: { _, _ in XCTFail("Use the prepared handoff") },
      review: { _, _, _, _ in XCTFail("Use the prepared handoff") },
      finish: { _, _, _, _, admit, done in
        admit()
        let signed = { done(.success(self.test.roundReplay(12).response)) }
        if self.holdFinish { self.signed = signed } else { signed() }
      },
      redisplay: { _, _, _, _, done in done(.success(self.test.roundFrames())) },
      frame: { _, _, _, _, _, _, done in
        if self.holdFrame { self.frame = done } else { done(.failure(.unavailable)) }
      },
      cancelIntake: { _ in self.cancelStatus }, drainIntake: { _, done in self.drain = done },
      concealRequest: { _ in self.concealStatus }, terminalCancel: { _ in self.terminalStatus },
      cancelProtected: { done in
        self.protectedCancels += 1
        if self.holdProtected { self.protectedReleased = done } else { done(true) }
      }, clearCamera: { _ in },
      makeAlias: { self.aliases += 1; return String(format: "%064llx", UInt64(self.aliases)) },
      event: { self.events.append($0) },
      preparedHandoff: .init(
        prepare: { hidden, done in
          let seed = withUnsafeBytes(of: hidden) { $0[0] } &+ 1
          let native = self.test.roundReviewed(seed, outcome: seed == 12 ? 1 : 3)
          var result = VaultRoundPreparedResult()
          result.outcome = native.outcome; result.candidate = native.review
          result.request_retire = native.request_retire; result.terminal_cancel = native.terminal_cancel
          result.review_bytes = 1
          withUnsafeMutableBytes(of: &result.review_binding) { $0.initializeMemory(as: UInt8.self, repeating: 7) }
          if self.holdPrepare { self.prepare = { done(result) } } else { done(result) }
        },
        review: { _, _, _, done in
          done(.success(self.test.roundReview(operationId: String(repeating: "ab", count: 32))))
        },
        commit: { candidate, _, _, _, done in
          let native = self.test.roundReviewed(withUnsafeBytes(of: candidate) { $0[0] })
          var receipt = VaultRoundCommitResult()
          receipt.state = 2; receipt.review = candidate
          receipt.request_retire = native.request_retire; receipt.terminal_cancel = native.terminal_cancel
          done(self.loseReceipt ? VaultRoundCommitResult() : receipt)
        },
        state: { _, deadline, done in self.receiptDeadline = deadline; self.receiptQuery = done },
        abort: { _, done in self.abort = done },
        retire: { _, _, done in self.retire = done }),
      schedule: schedule.schedule)

    var delayed: [[String: Any]] { events.filter { $0["phase"] as? String == "cleanupDelayed" } }

    /// Opens a request and leaves its camera stopped and hidden.
    func capture(_ seed: UInt8 = 10, replacement: Bool = false) -> String {
      let scan = try! rounds.adopt(
        id: id, begin: test.roundScan(seed, state: replacement ? 4 : 0), storageOwner: owner).get()
      _ = rounds.acceptFrame(test.roundScan(seed, state: 3, unique: 1, expected: 1), handle: scan.handle)
      XCTAssertTrue(rounds.cameraStopped(
        handle: scan.handle, result: test.roundHidden(seed &+ 1), completeCamera: { true }))
      return scan.handle
    }

    /// Starts review preparation and withholds its native worker.
    func heldPreparation(_ seed: UInt8 = 10, replacement: Bool = false) -> String {
      let alias = capture(seed, replacement: replacement)
      holdPrepare = true
      rounds.acknowledgeHidden(id: id, handle: alias) { _ in }
      XCTAssertNotNil(prepare)
      return alias
    }

    func reviewed() -> [String: Any]? {
      let alias = capture()
      var ready: [String: Any]?
      rounds.acknowledgeHidden(id: id, handle: alias) { ready = try? $0.get() }
      XCTAssertNotNil(ready)
      return ready
    }

    func response() -> String {
      let ready = reviewed()
      var response: [String: Any]?
      rounds.finish(id: id, reviewId: ready?["reviewId"] as? String ?? "",
                    binding: ready?["binding"] as? String ?? "") { response = try? $0.get() }
      XCTAssertNotNil(response)
      return response?["displayId"] as? String ?? ""
    }

    func assertNotices(_ count: Int, file: StaticString = #filePath, line: UInt = #line) {
      XCTAssertEqual(delayed.count, count, file: file, line: line)
      for notice in delayed {
        XCTAssertEqual(Set(notice.keys), ["version", "kind", "id", "phase", "result"], file: file, line: line)
        XCTAssertEqual(notice["kind"] as? String, "sharedSpend", file: file, line: line)
        XCTAssertEqual(notice["id"] as? String, id, file: file, line: line)
        XCTAssertEqual((notice["result"] as? [String: Any])?.isEmpty, true, file: file, line: line)
      }
    }

    /// Without a settlement the owner blocks everything and nothing has failed.
    func assertStillBlocking(file: StaticString = #filePath, line: UInt = #line) {
      XCTAssertTrue(rounds.hasOwner, file: file, line: line)
      XCTAssertTrue(owner.isCurrent, file: file, line: line)
      XCTAssertFalse(rounds.hasCleanupFault, "The notice is not a cleanup fault", file: file, line: line)
      XCTAssertFalse(rounds.canStart(id: id), file: file, line: line)
      XCTAssertFalse(rounds.canStart(id: nextId), file: file, line: line)
      XCTAssertThrowsError(try gate.reserveOwner(), "A new request stays refused", file: file, line: line)
      XCTAssertFalse(rounds.hasSigningDisplay, file: file, line: line)
      var redisplayed: Result<[String: Any], IOSVaultFailure>?
      rounds.redisplayResponse(id: id) { redisplayed = $0 }
      XCTAssertThrowsError(try redisplayed?.get(), "A retired response stays hidden", file: file, line: line)
    }

    func assertRecovered(file: StaticString = #filePath, line: UInt = #line) {
      XCTAssertFalse(rounds.hasOwner, file: file, line: line)
      XCTAssertFalse(rounds.hasCleanupFault, file: file, line: line)
      XCTAssertEqual(schedule.armed, 0, "A settled cleanup leaves no timer", file: file, line: line)
      let notices = delayed.count
      schedule.advance(10 * IOSProtectedAction.seconds)
      XCTAssertEqual(delayed.count, notices, "A settled cleanup leaves no stale notice", file: file, line: line)
      XCTAssertNoThrow(try gate.reserveOwner().close(), "The next request is admitted", file: file, line: line)
    }

    func assertFaulted(file: StaticString = #filePath, line: UInt = #line) {
      XCTAssertTrue(rounds.hasCleanupFault, file: file, line: line)
      XCTAssertFalse(owner.isCurrent, file: file, line: line)
      XCTAssertThrowsError(try gate.reserveOwner(), file: file, line: line)
      XCTAssertEqual(schedule.armed, 0, file: file, line: line)
    }
  }

  private static func status(_ result: Result<[String: Any], IOSVaultFailure>?) -> String? {
    (try? result?.get())?["status"] as? String
  }

  private static func failure(_ result: Result<[String: Any], IOSVaultFailure>?) -> IOSVaultFailure? {
    if case .failure(let failure)? = result { return failure }
    return nil
  }

  func testOverdueScanCloseReportsOnceThenSettlesOnlyOnTheRealResult() {
    onMain {
      for settlement: UInt32? in [nil, 0, 9] {
        let f = CleanupFixture(self)
        _ = try! f.rounds.adopt(id: f.id, begin: roundScan(10), storageOwner: f.owner).get()
        var closed: Result<[String: Any], IOSVaultFailure>?
        f.rounds.terminate(id: f.id) { closed = $0 }
        f.schedule.advance(IOSProtectedAction.seconds - 1)
        f.assertNotices(0)
        f.schedule.advance(1)
        f.assertNotices(1)
        XCTAssertNil(closed, "Cleanup must not be reported before native settles")
        f.assertStillBlocking()

        guard let settlement else {
          f.schedule.advance(10 * IOSProtectedAction.seconds)
          f.assertNotices(1)
          XCTAssertNil(closed)
          f.assertStillBlocking()
          continue
        }
        f.drain?(settlement)
        if settlement == 0 {
          // The exact terminal receipt follows the settled intake drain.
          XCTAssertEqual(Self.status(closed), "closed")
          f.assertRecovered()
        } else {
          XCTAssertEqual(Self.failure(closed), .storage)
          f.assertFaulted()
        }
        f.assertNotices(1)
      }
    }
  }

  func testCloseBehindAPreparationThatHasNotReturnedStillReportsTheDelay() {
    onMain {
      for background in [false, true] { for late: UInt32 in [0, 9] {
        let f = CleanupFixture(self)
        _ = f.heldPreparation()
        // Actual background retires the owner; Flutter's terminal close joins it.
        if background { f.rounds.interrupt() }
        var closed: Result<[String: Any], IOSVaultFailure>?
        f.rounds.terminate(id: f.id) { closed = $0 }
        XCTAssertNil(f.drain, "No native drain starts while the worker is held")
        f.schedule.advance(IOSProtectedAction.seconds)
        f.assertNotices(1)
        XCTAssertNil(closed)
        f.assertStillBlocking()

        f.prepare?()
        XCTAssertNil(closed, "The late candidate still owns cleanup")
        var aborted = VaultRoundAbortResult(); aborted.status = late
        f.abort?(aborted)
        if late == 0 {
          XCTAssertNil(closed, "The exact terminal has not settled")
          f.assertStillBlocking()
          f.retire?(0)
          XCTAssertEqual(Self.status(closed), "closed")
          f.assertRecovered()
        } else {
          XCTAssertEqual(Self.failure(closed), .storage)
          f.assertFaulted()
        }
        f.assertNotices(1)
      }}
    }
  }

  func testEachCallerThatJoinsAnOverdueCloseIsToldAndReceivesTheSettledResult() {
    onMain {
      for late: UInt32 in [0, 9] {
        let f = CleanupFixture(self)
        let scan = try! f.rounds.adopt(id: f.id, begin: roundScan(10), storageOwner: f.owner).get()
        // Camera cleanup starts the drain before any caller waits on it.
        f.cancelStatus = 4
        f.rounds.cancelHandle(id: f.id, handle: scan.handle)
        f.schedule.advance(IOSProtectedAction.seconds)
        f.assertNotices(1)

        var replies: [Result<[String: Any], IOSVaultFailure>] = []
        f.rounds.cancelScan(id: f.id, handle: scan.handle) { replies.append($0) }
        f.assertNotices(2)
        f.rounds.cancelScan(id: f.id, handle: scan.handle) { replies.append($0) }
        f.assertNotices(3)
        f.rounds.terminate(id: f.id) { replies.append($0) }
        f.assertNotices(4)
        f.rounds.terminate(id: f.id) { replies.append($0) }
        f.assertNotices(5)
        // A lifecycle exit is not a caller waiting for a reply, and it does
        // not turn the settled close into a cancelled one.
        f.rounds.interrupt()
        f.assertNotices(5)
        XCTAssertTrue(replies.isEmpty)
        f.assertStillBlocking()

        f.cancelStatus = 0
        f.drain?(late)
        XCTAssertEqual(replies.count, 4)
        if late == 0 {
          XCTAssertEqual(replies.compactMap { Self.status($0) }.sorted(), ["closed", "closed", "revoked", "revoked"])
          f.assertRecovered()
        } else {
          XCTAssertEqual(replies.compactMap { Self.failure($0) }, Array(repeating: .storage, count: 4))
          f.assertFaulted()
          var joined: Result<[String: Any], IOSVaultFailure>?
          f.rounds.terminate(id: f.id) { joined = $0 }
          XCTAssertEqual(Self.failure(joined), .storage, "A failed cleanup is not a delayed one")
        }
        f.assertNotices(5)
      }
    }
  }

  func testCloseBehindARunningFrameReportsTheDelayAndKeepsTheResponseHidden() {
    onMain {
      let f = CleanupFixture(self)
      let display = f.response()
      f.holdFrame = true
      f.rounds.frame(id: f.id, displayId: display, index: 0) { _ in }
      XCTAssertNotNil(f.frame)
      var closed: Result<[String: Any], IOSVaultFailure>?
      f.rounds.terminate(id: f.id) { closed = $0 }
      f.schedule.advance(IOSProtectedAction.seconds)
      f.assertNotices(1)
      XCTAssertNil(closed)
      f.assertStillBlocking()
      f.frame?(.failure(.cancelled))
      XCTAssertEqual(Self.status(closed), "closed")
      f.assertRecovered()
      f.assertNotices(1)
    }
  }

  func testClosingAnApprovedReviewWaitsForItsSigningWorker() {
    onMain {
      for late: UInt32 in [0, 9] {
        let f = CleanupFixture(self)
        let ready = f.reviewed()
        let reviewId = ready?["reviewId"] as? String ?? ""
        f.holdFinish = true
        var finished: Result<[String: Any], IOSVaultFailure>?
        f.rounds.finish(id: f.id, reviewId: reviewId, binding: ready?["binding"] as? String ?? "") { finished = $0 }
        // Rust keeps the closing round while the signature is produced.
        f.terminalStatus = 4
        var closed: Result<[String: Any], IOSVaultFailure>?
        f.rounds.terminate(id: f.id) { closed = $0 }
        XCTAssertNil(closed)
        XCTAssertNotNil(f.retire)
        f.assertStillBlocking()
        // A signature that arrives during the close is never shown.
        f.signed?()
        XCTAssertEqual(Self.failure(finished), .cancelled)
        f.assertStillBlocking()

        f.schedule.advance(IOSProtectedAction.seconds)
        f.assertNotices(1)
        var joined: Result<[String: Any], IOSVaultFailure>?, cancelled: Result<[String: Any], IOSVaultFailure>?
        f.rounds.terminate(id: f.id) { joined = $0 }
        f.assertNotices(2)
        f.rounds.cancelReview(id: f.id, reviewId: reviewId) { cancelled = $0 }
        f.assertNotices(3)
        f.rounds.interrupt()
        f.assertNotices(3)
        XCTAssertNil(closed); XCTAssertNil(joined); XCTAssertNil(cancelled)
        f.assertStillBlocking()

        f.retire?(late)
        if late == 0 {
          XCTAssertEqual(Self.status(closed), "closed"); XCTAssertEqual(Self.status(joined), "closed")
          XCTAssertEqual(Self.status(cancelled), "cancelled")
          f.assertRecovered()
        } else {
          for result in [closed, joined, cancelled] { XCTAssertEqual(Self.failure(result), .storage) }
          f.assertFaulted()
        }
      }
    }
  }

  /// Android: cancelReview drains the request, cancels protected work, and
  /// only then answers cancelled.
  func testCancellingAReviewWhileSigningWaitsForNativeAndProtectedWork() {
    onMain {
      for concealed: UInt32 in [0, 4] { for released in [true, false] {
        let f = CleanupFixture(self)
        let ready = f.reviewed()
        let reviewId = ready?["reviewId"] as? String ?? ""
        f.holdFinish = true; f.holdProtected = true
        var finished: Result<[String: Any], IOSVaultFailure>?
        f.rounds.finish(id: f.id, reviewId: reviewId, binding: ready?["binding"] as? String ?? "") { finished = $0 }
        f.concealStatus = concealed; f.terminalStatus = concealed
        var cancelled: Result<[String: Any], IOSVaultFailure>?, closed: Result<[String: Any], IOSVaultFailure>?
        f.rounds.cancelReview(id: f.id, reviewId: reviewId) { cancelled = $0 }
        if concealed == 4 {
          XCTAssertEqual(f.protectedCancels, 0, "Native retirement settles first")
          f.retire?(0)
        }
        XCTAssertEqual(f.protectedCancels, 1)
        XCTAssertNil(cancelled, "Protected work has not been released")
        f.rounds.terminate(id: f.id) { closed = $0 }
        XCTAssertEqual(f.protectedCancels, 1, "A joining close starts no second cancellation")
        f.schedule.advance(IOSProtectedAction.seconds)
        f.assertNotices(1)
        f.assertStillBlocking()
        f.signed?()
        XCTAssertEqual(Self.failure(finished), .cancelled)
        XCTAssertNil(cancelled)

        f.protectedReleased?(released)
        if released {
          XCTAssertEqual(Self.status(cancelled), "cancelled")
          XCTAssertEqual((try? cancelled?.get())?["retained"] as? Bool, false)
          XCTAssertEqual(Self.status(closed), "closed")
          f.assertRecovered()
        } else {
          XCTAssertEqual(Self.failure(cancelled), .storage); XCTAssertEqual(Self.failure(closed), .storage)
          f.assertFaulted()
        }
      }}
    }
  }

  func testClosingWhileSigningCancelsProtectedWorkBeforeReporting() {
    onMain {
      let f = CleanupFixture(self)
      let ready = f.reviewed()
      f.holdFinish = true; f.holdProtected = true
      f.rounds.finish(id: f.id, reviewId: ready?["reviewId"] as? String ?? "",
                      binding: ready?["binding"] as? String ?? "") { _ in }
      var closed: Result<[String: Any], IOSVaultFailure>?
      f.rounds.terminate(id: f.id) { closed = $0 }
      XCTAssertEqual(f.protectedCancels, 1)
      XCTAssertNil(closed)
      f.assertStillBlocking()
      f.protectedReleased?(true)
      XCTAssertEqual(Self.status(closed), "closed")
      f.assertRecovered()
    }
  }

  func testACloseThatSettlesFirstStillAnswersTheSigningCall() {
    onMain {
      let f = CleanupFixture(self)
      let ready = f.reviewed()
      f.holdFinish = true
      var replies: [Result<[String: Any], IOSVaultFailure>] = []
      f.rounds.finish(id: f.id, reviewId: ready?["reviewId"] as? String ?? "",
                      binding: ready?["binding"] as? String ?? "") { replies.append($0) }
      f.terminalStatus = 4
      f.rounds.terminate(id: f.id) { _ in }
      f.retire?(0)
      XCTAssertFalse(f.rounds.hasOwner)
      f.signed?(); f.signed?()
      XCTAssertEqual(replies.map { Self.failure($0) }, [.cancelled])
      f.assertRecovered()
    }
  }

  func testBackgroundExitOfAResponseWaitsForAPendingNativeClose() {
    onMain {
      for late: UInt32 in [0, 9] {
        let f = CleanupFixture(self)
        _ = f.response()
        f.terminalStatus = 4
        f.rounds.interrupt()
        XCTAssertFalse(f.rounds.hasPrivatePresentation, "The response is hidden at once")
        f.assertStillBlocking()
        var closed: Result<[String: Any], IOSVaultFailure>?
        f.rounds.terminate(id: f.id) { closed = $0 }
        f.schedule.advance(IOSProtectedAction.seconds)
        f.assertNotices(1)
        XCTAssertNil(closed)
        f.retire?(late)
        if late == 0 {
          XCTAssertEqual(Self.status(closed), "closed")
          f.assertRecovered()
        } else {
          XCTAssertEqual(Self.failure(closed), .storage)
          f.assertFaulted()
        }
      }
    }
  }

  func testClosesDuringAPendingScanCancellationJoinItsRelease() {
    onMain {
      for late: UInt32 in [0, 9] {
        let f = CleanupFixture(self)
        let scan = try! f.rounds.adopt(id: f.id, begin: roundScan(10), storageOwner: f.owner).get()
        // The interrupted scan keeps its scanning phase while Rust is pending.
        f.cancelStatus = 4
        f.rounds.interrupt()
        XCTAssertNotNil(f.drain)
        f.assertStillBlocking()
        var replies: [Result<[String: Any], IOSVaultFailure>] = []
        f.rounds.terminate(id: f.id) { replies.append($0) }
        f.rounds.terminate(id: f.id) { replies.append($0) }
        f.rounds.cancelScan(id: f.id, handle: scan.handle) { replies.append($0) }
        XCTAssertTrue(replies.isEmpty)
        f.schedule.advance(IOSProtectedAction.seconds)
        f.assertNotices(1)
        f.rounds.terminate(id: f.id) { replies.append($0) }
        f.assertNotices(2)
        XCTAssertTrue(replies.isEmpty)
        f.assertStillBlocking()

        f.drain?(late)
        XCTAssertEqual(replies.count, 4)
        if late == 0 {
          XCTAssertEqual(replies.compactMap { Self.status($0) }, ["closed", "closed", "revoked", "closed"])
          f.assertRecovered()
        } else {
          XCTAssertEqual(replies.compactMap { Self.failure($0) }, Array(repeating: .storage, count: 4))
          f.assertFaulted()
        }
      }
    }
  }

  func testCancellingAReviewWaitsForAPendingNativeRetirement() {
    onMain {
      for late: UInt32 in [0, 9] {
        let f = CleanupFixture(self)
        let reviewId = f.reviewed()?["reviewId"] as? String ?? ""
        f.concealStatus = 4; f.terminalStatus = 4
        var cancelled: Result<[String: Any], IOSVaultFailure>?
        f.rounds.cancelReview(id: f.id, reviewId: reviewId) { cancelled = $0 }
        XCTAssertNil(cancelled)
        f.assertStillBlocking()
        f.schedule.advance(IOSProtectedAction.seconds)
        f.assertNotices(1)
        f.retire?(late)
        if late == 0 {
          XCTAssertEqual(Self.status(cancelled), "cancelled")
          XCTAssertEqual((try? cancelled?.get())?["retained"] as? Bool, false)
          f.assertRecovered()
        } else {
          XCTAssertEqual(Self.failure(cancelled), .storage)
          f.assertFaulted()
        }
      }
    }
  }

  func testCleanupInsideTheBudgetNeverReportsADelay() {
    onMain {
      let f = CleanupFixture(self)
      _ = try! f.rounds.adopt(id: f.id, begin: roundScan(10), storageOwner: f.owner).get()
      var closed: Result<[String: Any], IOSVaultFailure>?
      f.rounds.terminate(id: f.id) { closed = $0 }
      f.schedule.advance(IOSProtectedAction.seconds - 1)
      f.drain?(0)
      XCTAssertEqual(Self.status(closed), "closed")
      f.assertRecovered()
      f.assertNotices(0)
    }
  }

  func testARetainedResponseGetsAFreshBudgetForItsNextCleanup() {
    onMain {
      let f = CleanupFixture(self)
      let display = f.response()
      _ = try! f.rounds.concealResponse(id: f.id, displayId: display).get()
      for (seed, notices) in [(UInt8(20), 0), (30, 1)] {
        let alias = f.capture(seed, replacement: true)
        var cancelled: Result<[String: Any], IOSVaultFailure>?
        f.rounds.cancelScan(id: f.id, handle: alias) { cancelled = $0 }
        f.schedule.advance(IOSProtectedAction.seconds - 1)
        f.assertNotices(0)
        if notices == 1 {
          f.schedule.advance(1)
          f.assertStillBlocking()
        }
        f.assertNotices(notices)
        XCTAssertNil(cancelled)
        f.drain?(0)
        XCTAssertEqual((try? cancelled?.get())?["retained"] as? Bool, true)
        XCTAssertEqual(f.schedule.armed, 0)
        XCTAssertTrue(f.rounds.canStart(id: f.id))
        XCTAssertFalse(f.rounds.hasCleanupFault)
      }
      var shown: [String: Any]?
      f.rounds.redisplayResponse(id: f.id) { shown = try? $0.get() }
      XCTAssertNotNil(shown, "A late rollback gives the retained response back")
    }
  }

  func testCommitReceiptStillPendingAtItsDeadlineHandsOverToCleanupWithoutAFault() {
    onMain {
      for late: UInt32 in [0, 9] {
        let f = CleanupFixture(self)
        let alias = f.capture()
        f.loseReceipt = true
        var prepared: Result<[String: Any], IOSVaultFailure>?
        f.rounds.acknowledgeHidden(id: f.id, handle: alias) { prepared = $0 }
        XCTAssertEqual(f.receiptDeadline, 100 + IOSProtectedAction.seconds)
        var pending = VaultRoundCommitResult(); pending.status = VaultStatusCode.pending
        f.receiptQuery?(pending)
        XCTAssertNil(prepared, "The abort has not settled")
        XCTAssertNotNil(f.abort)
        XCTAssertEqual(f.events.filter { $0["phase"] as? String == "error" }.count, 1, "Flutter closes the request")
        f.assertStillBlocking()

        var closed: Result<[String: Any], IOSVaultFailure>?
        f.rounds.terminate(id: f.id) { closed = $0 }
        f.schedule.advance(IOSProtectedAction.seconds)
        f.assertNotices(1)
        f.assertStillBlocking()
        var aborted = VaultRoundAbortResult(); aborted.status = late
        f.abort?(aborted)
        if late == 0 {
          f.retire?(0)
          XCTAssertEqual(Self.status(closed), "closed")
          XCTAssertEqual(Self.failure(prepared), .expired)
          f.assertRecovered()
        } else {
          XCTAssertEqual(Self.failure(closed), .storage)
          XCTAssertEqual(Self.failure(prepared), .storage)
          f.assertFaulted()
        }
      }
    }
  }

  func testProtectedActionBudgetIsTheGeneratedRustValue() {
    XCTAssertEqual(IOSProtectedAction.seconds * 1_000, Double(IOSProtectedActionLimits.maximumMilliseconds))
  }

  func testPendingSettlementLeavesTheWorkerFreeAndFinishesOnce() {
    let worker = DispatchQueue(label: "test.cleanup-settlement")
    var steps = 0, released = false
    let settled = expectation(description: "settled")
    IOSNativeSettlement.wait(on: worker, interval: 0.001, step: { () -> UInt32? in
      steps += 1
      return released ? 9 : nil
    }, completion: { status in
      XCTAssertTrue(Thread.isMainThread)
      XCTAssertEqual(status, 9)
      settled.fulfill()
    })
    let interleaved = expectation(description: "other native work runs while cleanup is pending")
    worker.asyncAfter(deadline: .now() + 0.05) {
      XCTAssertGreaterThan(steps, 1)
      released = true
      interleaved.fulfill()
    }
    wait(for: [interleaved, settled], timeout: 8, enforceOrder: true)
  }

  /// The close of a request whose preparation is still inside Rust must return
  /// to the main run loop, where the notice timer lives.
  func testCancellingBehindARunningNativeCallDoesNotBlockTheMainThread() {
    let admission = IOSRustAdmission(), gate = IOSVaultStorageGate()
    let bridge = onMainResult {
      let bridge = VaultTests.signingBridgeFixture(admission: admission, storageGate: gate)
      bridge.didBecomeActive()
      return bridge
    }
    let id = String(repeating: "a", count: 64)
    let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
    let ticket = admission.ticket()
    DispatchQueue.global().async {
      _ = admission.dispatch(ticket) { entered.signal(); release.wait() }
    }
    XCTAssertEqual(entered.wait(timeout: .now() + 8), .success)
    // Never leave the main thread blocked if the close does wait.
    DispatchQueue.global().asyncAfter(deadline: .now() + 5) { release.signal() }
    let cancelled = expectation(description: "settled cancellation")
    onMain {
      let rounds = bridge.signingRounds
      let alias = try! rounds.adopt(id: id, begin: roundScan(10), storageOwner: try! gate.reserveOwner()).get().handle
      _ = rounds.acceptFrame(roundScan(10, state: 3, unique: 1, expected: 1), handle: alias)
      XCTAssertTrue(rounds.cameraStopped(handle: alias, result: roundHidden(11), completeCamera: { true }))
      let started = IOSMonotonicClock.now()
      rounds.acknowledgeHidden(id: id, handle: alias) { _ in }
      rounds.cancelScan(id: id, handle: alias) {
        XCTAssertEqual(Self.status($0), "revoked")
        cancelled.fulfill()
      }
      XCTAssertLessThan(IOSMonotonicClock.now() - started, 2)
      XCTAssertFalse(admission.isCurrent(ticket), "Queued native calls are still invalidated")
      XCTAssertTrue(rounds.hasOwner)
    }
    release.signal()
    wait(for: [cancelled], timeout: 8)
    onMain {
      XCTAssertFalse(bridge.signingRounds.hasOwner)
      XCTAssertFalse(bridge.signingRounds.hasCleanupFault)
    }
  }

  private func onMainResult<T>(_ body: () -> T) -> T {
    Thread.isMainThread ? body() : DispatchQueue.main.sync(execute: body)
  }
}
