import Foundation
import XCTest
@testable import Runner

@MainActor
final class SetupFlowTests: XCTestCase {
  private let id = String(repeating: "a", count: 64)

  func testSetupRetainsParentAcrossRevealAndKeepsRootUntilCleanup() throws {
    for failPhase in [false, true] {
      let gate = IOSVaultStorageGate(), root = try gate.reserveOwner(), child = try root.acquireUse()
      let work = IOSTestPrivateWork(), effects = IOSPrivateWorkEffects { _ in work }
      var flow: IOSSetupFlowOwner!
      var cancels = 0, actions = 0, faults = 0
      let registration = try XCTUnwrap(effects.bind(VAULT_WORK_SETUP, root: root,
        protect: { faults += 1 }, retire: { flow.interrupt($0 == .unknown ? .storage : .recoveryInterrupted) }))
      flow = IOSSetupFlowOwner(work: registration, id: id, generation: 1, mode: .create,
        capability: .init(presentation: .init(displayName: "Biometrics", systemImageName: "faceid"), availability: .noHardware),
        start: { _, _, _ in }, continueBackup: { _ in actions += 1 }, cancel: { cancels += 1 })
      XCTAssertTrue(flow.reportCurrentPhase())
      try flow.proceed(request()) { _ in }
      flow.presentBackup(.backupIntroduction)
      XCTAssertEqual(work.phases[registration.ticket], VAULT_WORK_PHASE_RETAINED)
      work.failPhase = failPhase
      try flow.proceed(request(revision: 3, action: "revealWords")) { _ in }
      XCTAssertEqual(actions, failPhase ? 0 : 1)
      XCTAssertEqual(cancels, failPhase ? 1 : 0)
      if !failPhase { XCTAssertEqual(work.phases[registration.ticket], VAULT_WORK_PHASE_RETAINED) }
      root.close()
      XCTAssertEqual(work.pending, [registration.ticket])
      child.close()
      XCTAssertTrue(work.pending.isEmpty)
      XCTAssertEqual(faults, failPhase ? 1 : 0)
      flow.settle(.failure(.cancelled))
    }
  }

  func testSuspendedWordsResumeOnceAtFreshRevisionWithoutEndingParent() throws {
    var cancels = 0
    let flow = owner(cancel: { cancels += 1 })
    try flow.proceed(request()) { _ in }
    flow.presentBackup(.backupIntroduction)
    try flow.proceed(request(revision: 3, action: "revealWords")) { _ in }
    var terminal: [String: Any]?
    try flow.awaitTermination(request("awaitSetupTermination")) { terminal = $0 }
    let old = IOSWordDisplayRequest(id: id, generation: 1, revision: flow.revision)
    flow.suspendDisplay()
    XCTAssertFalse(flow.matchesWords(old))
    XCTAssertTrue(flow.matchesSuspendedDisplay(old))
    var foreignRound = old; foreignRound.round = 1
    for foreign in [IOSWordDisplayRequest(id: String(repeating: "b", count: 64), generation: 1, revision: flow.revision),
                    IOSWordDisplayRequest(id: id, generation: 2, revision: flow.revision),
                    IOSWordDisplayRequest(id: id, generation: 1, revision: flow.revision - 1), foreignRound] {
      XCTAssertFalse(flow.matchesSuspendedDisplay(foreign))
    }
    let resume = request(revision: flow.revision, action: "resumeDisplay")
    var resumed: [String: Any]?
    try flow.resumeDisplay(resume, refresh: { nil }) { resumed = $0 }
    XCTAssertEqual(resumed?["phase"] as? String, "wordsReady")
    XCTAssertGreaterThan(flow.revision, try XCTUnwrap(old.revision))
    XCTAssertFalse(flow.displaySuspended)
    XCTAssertFalse(flow.matchesSuspendedDisplay(old))
    XCTAssertNil(terminal)
    XCTAssertEqual(cancels, 0)
    XCTAssertThrowsError(try flow.resumeDisplay(resume, refresh: { XCTFail(); return nil }) { _ in XCTFail() })
  }

  func testInterruptedParentCannotResumeSuspendedDisplay() throws {
    let flow = owner()
    try flow.proceed(request()) { _ in }
    flow.presentBackup(.backupIntroduction)
    try flow.proceed(request(revision: 3, action: "revealWords")) { _ in }
    let resume = request(revision: flow.revision, action: "resumeDisplay")
    flow.suspendDisplay()
    flow.interrupt(.recoveryInterrupted)
    XCTAssertThrowsError(try flow.resumeDisplay(resume, refresh: { XCTFail(); return nil }) { _ in XCTFail() })
  }

  func testOnlyDeliberateCancellationMayRenewAnAddition() {
    let deliberate = owner()
    XCTAssertFalse(deliberate.cancellationAllowsAdditionRetry)
    deliberate.cancel { _ in }
    XCTAssertTrue(deliberate.cancellationAllowsAdditionRetry)
    for reason: IOSVaultFailure in [.inactive, .expired, .recoveryInterrupted, .storage] {
      let flow = owner()
      flow.interrupt(reason)
      XCTAssertFalse(flow.cancellationAllowsAdditionRetry)
      flow.cancel { _ in }
      XCTAssertFalse(flow.cancellationAllowsAdditionRetry)
    }
    deliberate.interrupt(.inactive)
    XCTAssertFalse(deliberate.cancellationAllowsAdditionRetry)
  }

  func testScreenshotOutsideQuizPublishesScreenshotCode() throws {
    let flow = owner()
    try flow.proceed(request()) { _ in }
    var receipt: [String: Any]?
    try flow.awaitTermination(request("awaitSetupTermination")) { receipt = $0 }
    flow.interrupt(.screenshotTaken)
    flow.settle(.failure(.cancelled))
    XCTAssertEqual(receipt?["phase"] as? String, "failed")
    XCTAssertEqual(receipt?["code"] as? String, "vault_screenshot_taken")
    XCTAssertNil(receipt?["quizEnd"])
  }

  private func request(_ command: String = "continueSetupFlow", revision: Int64 = 1,
                       generation: Int64 = 1, method: String = "pin", biometrics: Bool = false,
                       action: String? = nil) -> IOSSetupFlowRequest {
    var fields: [String: Any] = ["version": 1, "id": id, "generation": generation]
    if command == "continueSetupFlow" {
      if let action { fields["action"] = action }
      else { fields["method"] = method; fields["useBiometrics"] = biometrics }
    }
    if ["continueSetupFlow", "awaitSetupCompletion"].contains(command) { fields["revision"] = revision }
    return IOSSetupFlowRequest.parse(command, fields)!
  }

  private func owner(mode: IOSRecoverySession.Mode = .create,
                     start: @escaping IOSSetupFlowOwner.Start = { _, _, _ in },
                     resume: @escaping IOSSetupFlowOwner.Start = { _, _, _ in },
                     action: @escaping (IOSSetupBackupAction) throws -> Void = { _ in },
                     cancel: @escaping () -> Void = {}) -> IOSSetupFlowOwner {
    IOSSetupFlowOwner(work: testSetupPrivateWork(), id: id, generation: 1, mode: mode,
      capability: .init(presentation: .init(displayName: "Biometrics", systemImageName: "faceid"),
        availability: .noHardware),
      start: start, resumeCredential: resume, continueBackup: action, cancel: cancel)
  }

  func testNativeContinueNeedsExactParentRevisionAndRunsOnlyOnceWithoutPaintAck() throws {
    var starts = 0
    let flow = owner(start: { _, _, _ in starts += 1 })
    XCTAssertThrowsError(try flow.proceed(request(revision: 2)) { _ in XCTFail() })
    XCTAssertThrowsError(try flow.proceed(request(generation: 2)) { _ in XCTFail() })
    try flow.proceed(request()) { _ in }
    XCTAssertEqual(starts, 1)
    XCTAssertEqual(flow.revision, 2)
    XCTAssertEqual(flow.snapshot["phase"] as? String, "nativeFlow")
    XCTAssertThrowsError(try flow.proceed(request()) { _ in XCTFail() })
    XCTAssertEqual(starts, 1)
  }

  func testAllSetupCommandsRejectExpandedMissingAndWrongTypedIdentityFields() throws {
    let identity: [String: Any] = ["version": 1, "id": id, "generation": Int64(1)]
    let cases: [(String, [String: Any])] = [
      ("beginSetupFlow", ["version": 1, "id": id, "mode": "create", "profile": "ios-keychain-device-passcode"]),
      ("continueSetupFlow", identity.merging(["revision": 1, "method": "pin", "useBiometrics": true]) { _, new in new }),
      ("readSetupFlow", identity), ("cancelSetupFlow", identity),
      ("awaitSetupTermination", identity),
      ("awaitSetupCompletion", identity.merging(["revision": 1]) { _, new in new }),
    ] + ["revealWords", "showWordsAgain", "save"].map { action in
      ("continueSetupFlow", identity.merging(["revision": 1, "action": action]) { _, new in new })
    }
    for (command, fields) in cases {
      XCTAssertNotNil(IOSSetupFlowRequest.parse(command, fields), command)
      for key in fields.keys {
        var missing = fields; missing.removeValue(forKey: key)
        XCTAssertNil(IOSSetupFlowRequest.parse(command, missing), command + " missing " + key)
      }
      for extra in [["words": Data()], ["method": "pin", "action": "save"], ["unknown": true]] as [[String: Any]] {
        XCTAssertNil(IOSSetupFlowRequest.parse(command, fields.merging(extra) { _, new in new }), command)
      }
      for key in ["version", "generation", "revision"] where fields[key] != nil {
        for invalid: Any in [true, 1.0, 0, -1, UInt64.max] {
          var wrong = fields; wrong[key] = invalid
          XCTAssertNil(IOSSetupFlowRequest.parse(command, wrong), command + " invalid " + key)
        }
      }
      for invalid in ["", String(repeating: "A", count: 64), String(repeating: "a", count: 63)] {
        var wrong = fields; wrong["id"] = invalid
        XCTAssertNil(IOSSetupFlowRequest.parse(command, wrong), command)
      }
      XCTAssertNil(IOSSetupFlowRequest.parse("unknownSetupCommand", fields))
    }
    for change in [["mode": "unknown"], ["profile": "other-platform"], ["mode": true]] as [[String: Any]] {
      XCTAssertNil(IOSSetupFlowRequest.parse("beginSetupFlow", cases[0].1.merging(change) { _, new in new }))
    }
  }

  func testSetBackRetainsEnabledBiometricsAndMethodAcrossFreshContinuation() throws {
    var returns: [() -> Void] = []
    var admissions: [(IOSWalletCredentialMethod, Bool)] = []
    var replies: [[String: Any]] = []
    let flow = IOSSetupFlowOwner(work: testSetupPrivateWork(), id: id, generation: 1, mode: .create,
      capability: .init(presentation: .init(displayName: "Face ID", systemImageName: "faceid"), availability: .available),
      start: { method, biometrics, back in admissions.append((method, biometrics)); returns.append(back) },
      continueBackup: { _ in XCTFail("Back cannot enter backup") }, cancel: { XCTFail("Back cannot end the parent") })
    try flow.proceed(request(method: "password", biometrics: true)) { replies.append($0) }
    returns[0]()
    XCTAssertEqual(flow.snapshot["phase"] as? String, "lockChoice")
    XCTAssertEqual(flow.snapshot["method"] as? String, "password")
    XCTAssertEqual(flow.snapshot["useBiometrics"] as? Bool, true)
    XCTAssertEqual(flow.snapshot["biometricAvailability"] as? String, "available")
    try flow.proceed(request(revision: 3, method: "password", biometrics: true)) { replies.append($0) }
    XCTAssertEqual(admissions.count, 2)
    XCTAssertTrue(admissions.allSatisfy { $0.0 == .password && $0.1 })
    returns[0]()
    XCTAssertEqual(flow.revision, 4, "Earlier Set Back cannot mutate the new continuation")
    returns[1]()
    XCTAssertEqual(flow.revision, 5)
    XCTAssertEqual(replies.count, 2)
    XCTAssertEqual(replies.last?["useBiometrics"] as? Bool, true)
  }

  func testSetBackRetainsOwnerAndChoicesAndRejectsEarlierNativeReturn() throws {
    var backs: [() -> Void] = [], replies: [[String: Any]] = []
    let flow = owner(start: { method, biometric, back in
      XCTAssertEqual(method, .password); XCTAssertFalse(biometric); backs.append(back)
    }, cancel: { XCTFail("Set Back cannot end the parent") })
    try flow.proceed(request(method: "password")) { replies.append($0) }
    backs[0]()
    XCTAssertEqual(flow.revision, 3)
    XCTAssertEqual(flow.snapshot["method"] as? String, "password")
    try flow.proceed(request(revision: 3, method: "password")) { replies.append($0) }
    backs[0]()
    XCTAssertEqual(flow.revision, 4)
    backs[1]()
    XCTAssertEqual(flow.revision, 5)
    XCTAssertEqual(replies.count, 2)
    XCTAssertEqual(replies.last?["phase"] as? String, "lockChoice")
  }

  func testConfirmRewindRequiresFreshRevisionAndSameMethodBeforeSetBack() throws {
    var initialBack: (() -> Void)?, resumedBack: (() -> Void)?
    var replies: [[String: Any]] = []
    var resumes = 0
    let flow = owner(start: { _, _, back in initialBack = back },
      resume: { method, biometric, back in
        XCTAssertEqual(method, .pin); XCTAssertFalse(biometric)
        resumes += 1; resumedBack = back
      }, cancel: { XCTFail("Child rewind cannot end the parent") })
    try flow.proceed(request()) { replies.append($0) }
    XCTAssertTrue(flow.canRewindCredentialChild)
    flow.completeCredentialRewind()
    XCTAssertEqual(replies.last?["status"] as? String, "rewound")
    XCTAssertEqual(Set(replies.last!.keys), ["version", "id", "generation", "revision", "status"])
    XCTAssertThrowsError(try flow.proceed(request(revision: 2)) { _ in XCTFail() })
    XCTAssertThrowsError(try flow.proceed(request(revision: 3, method: "password")) { _ in XCTFail() })
    try flow.proceed(request(revision: 3)) { replies.append($0) }
    XCTAssertEqual(resumes, 1)
    initialBack?()
    XCTAssertEqual(flow.revision, 3, "Old child callbacks remain fenced")
    resumedBack?()
    XCTAssertEqual(flow.revision, 4)
    XCTAssertEqual(replies.last?["phase"] as? String, "lockChoice")
  }

  func testPublicBackupActionsRequireExactNativeCheckpointWithoutFrameTimers() throws {
    var actions: [IOSSetupBackupAction] = [], replies: [[String: Any]] = []
    let flow = owner(action: { actions.append($0) })
    try flow.proceed(request()) { replies.append($0) }
    flow.presentBackup(.backupConfirmed)
    flow.presentBackup(.backupExhausted)
    XCTAssertEqual(flow.revision, 2)
    flow.presentBackup(.backupIntroduction)
    XCTAssertEqual(flow.revision, 3)
    XCTAssertEqual(Set(flow.snapshot.keys), ["version", "id", "generation", "revision", "phase"])
    XCTAssertThrowsError(try flow.proceed(request(revision: 3, action: "save")) { _ in XCTFail() })
    try flow.proceed(request(revision: 3, action: "revealWords")) { replies.append($0) }
    XCTAssertThrowsError(try flow.proceed(request(revision: 3, action: "revealWords")) { _ in XCTFail() })
    flow.presentBackup(.backupIntroduction)
    XCTAssertEqual(flow.revision, 4)
    XCTAssertEqual(flow.snapshot["phase"] as? String, "wordsReady")
    XCTAssertThrowsError(try flow.proceed(request(revision: 4, action: "beginQuiz")) { _ in XCTFail() })
    let initialWords = IOSWordDisplayRequest(id: id, generation: 1, revision: 4)
    XCTAssertTrue(flow.matchesWords(initialWords))
    flow.deliveredWords(.init(id: id, generation: 1, revision: 3))
    XCTAssertThrowsError(try flow.proceed(request(revision: 4, action: "beginQuiz")) { _ in XCTFail() })
    flow.deliveredWords(initialWords)
    try flow.awaitTermination(request("awaitSetupTermination")) { _ in }
    try flow.beginQuizScope(initialWords)
    flow.continuedWords(initialWords)
    try flow.proceed(request(revision: 4, action: "beginQuiz")) { replies.append($0) }
    XCTAssertFalse(flow.matchesWords(initialWords))
    try flow.publishQuiz(.exhausted)
    XCTAssertEqual(flow.revision, 6)
    XCTAssertThrowsError(try flow.proceed(request(revision: 6, action: "revealWords")) { _ in XCTFail() })
    try flow.proceed(request(revision: 6, action: "showWordsAgain")) { replies.append($0) }
    XCTAssertEqual(flow.revision, 7)
    let retryWords = IOSWordDisplayRequest(id: id, generation: 1, revision: 7)
    flow.deliveredWords(retryWords)
    try flow.beginQuizScope(retryWords); flow.continuedWords(retryWords)
    try flow.proceed(request(revision: 7, action: "beginQuiz")) { replies.append($0) }
    try flow.publishQuiz(.confirmed)
    XCTAssertEqual(flow.revision, 9)
    try flow.proceed(request(revision: 9, action: "save")) { replies.append($0) }
    XCTAssertEqual(actions, [.revealWords, .beginQuiz, .showWordsAgain, .beginQuiz, .save])
    flow.presentBackup(.saving)
    XCTAssertEqual(flow.revision, 9, "Only native acceptance can publish saving")
    flow.acceptCreateSave(); flow.presentBackup(.saving)
    XCTAssertEqual(flow.revision, 10)
    XCTAssertEqual(replies.last?["phase"] as? String, "saving")
  }

  private func acceptedSave(cancel: @escaping () -> Void = {}, terminal: @escaping IOSSetupFlowOwner.Reply = { _ in }) throws -> IOSSetupFlowOwner {
    let flow = owner(cancel: cancel)
    try flow.proceed(request()) { _ in }
    flow.presentBackup(.backupIntroduction)
    try flow.proceed(request(revision: 3, action: "revealWords")) { _ in }
    let words = IOSWordDisplayRequest(id: id, generation: 1, revision: 4)
    flow.deliveredWords(words)
    try flow.awaitTermination(request("awaitSetupTermination"), reply: terminal)
    try flow.beginQuizScope(words); flow.continuedWords(words)
    try flow.proceed(request(revision: 4, action: "beginQuiz")) { _ in }
    try flow.publishQuiz(.confirmed)
    try flow.proceed(request(revision: 6, action: "save")) { _ in }
    flow.acceptCreateSave()
    return flow
  }

  func testQuizHandoffRequiresObservedSettledWordsAndAnswersPublishOnlyThroughAdvance() throws {
    let flow = owner()
    try flow.proceed(request()) { _ in }
    flow.presentBackup(.backupIntroduction)
    try flow.proceed(request(revision: 3, action: "revealWords")) { _ in }
    let words = IOSWordDisplayRequest(id: id, generation: 1, revision: 4)
    flow.deliveredWords(words)
    XCTAssertThrowsError(try flow.beginQuizScope(words), "Parent termination must already be observed")
    try flow.awaitTermination(request("awaitSetupTermination")) { _ in }
    try flow.beginQuizScope(words)
    defer { flow.finishQuizCleanup(confirmed: true) }
    XCTAssertThrowsError(try flow.proceed(request(revision: 4, action: "beginQuiz")) { _ in })
    flow.continuedWords(words)
    try flow.proceed(request(revision: 4, action: "beginQuiz")) { _ in }
    try flow.publishQuiz(.ready(round: 1, triesLeft: 3))
    let revision = flow.revision
    let read = IOSWordDisplayRequest(id: id, generation: 1, revision: revision, round: 1)
    XCTAssertTrue(flow.matchesQuiz(read))
    XCTAssertFalse(flow.matchesQuiz(.init(id: id, generation: 1, revision: revision - 1, round: 1)))
    XCTAssertThrowsError(try flow.publishQuiz(.ready(round: 2, triesLeft: 3), advancing: true))
    try flow.reserveQuizAnswer(read)
    XCTAssertThrowsError(try flow.reserveQuizAnswer(read))
    XCTAssertEqual(flow.revision, revision)
    XCTAssertEqual(flow.snapshot["round"] as? Int, 1)
    XCTAssertEqual(Set(flow.snapshot.keys), ["version", "id", "generation", "revision", "phase", "round", "triesLeft"])
    XCTAssertThrowsError(try flow.proceed(request(revision: revision, action: "save")) { _ in })
    try flow.publishQuiz(.ready(round: 1, triesLeft: 2), advancing: true)
    XCTAssertEqual(flow.revision, revision + 1)
    XCTAssertEqual(flow.snapshot["triesLeft"] as? Int, 2)
    XCTAssertFalse(flow.matchesQuiz(read))
    XCTAssertTrue(flow.quizScopeActive, "Feedback/retry must retain the same parent scope")
    let retry = IOSWordDisplayRequest(id: id, generation: 1, revision: flow.revision, round: 1)
    try flow.reserveQuizAnswer(retry)
    try flow.publishQuiz(.exhausted, advancing: true)
    XCTAssertEqual(flow.snapshot["phase"] as? String, "backupExhausted")
    XCTAssertFalse(flow.quizScopeActive)
  }

  func testQuizTerminalKeepsSpecificCauseAndActualUncertainCleanupBeforeParentReply() throws {
    for (failure, cause, code) in [(IOSVaultFailure.screenCaptureActive, "capture", "vault_screen_capture_active"),
                                  (.recoveryScreenshotExposure, "exposure", "vault_recovery_screenshot_exposure"),
                                  (.screenshotTaken, "exposure", "vault_recovery_screenshot_exposure"),
                                  (.inactive, "interrupted", "vault_recovery_interrupted"),
                                  (.expired, "expired", "vault_expired"), (.unavailable, "unavailable", "vault_unavailable")] {
      let flow = owner()
      try flow.proceed(request()) { _ in }
      flow.presentBackup(.backupIntroduction)
      try flow.proceed(request(revision: 3, action: "revealWords")) { _ in }
      let words = IOSWordDisplayRequest(id: id, generation: 1, revision: 4)
      flow.deliveredWords(words)
      var receipt: [String: Any]?
      try flow.awaitTermination(request("awaitSetupTermination")) { receipt = $0 }
      try flow.beginQuizScope(words)
      flow.interrupt(failure)
      XCTAssertNil(receipt, "The parent cannot publish before actual native drain")
      XCTAssertTrue(flow.quizScopeActive)
      flow.finishQuizCleanup(confirmed: false)
      flow.settle(.failure(.storage))
      XCTAssertEqual(receipt?["quizEnd"] as? String, cause)
      XCTAssertEqual(receipt?["cleanup"] as? String, "uncertain")
      XCTAssertEqual(receipt?["code"] as? String, code)
      XCTAssertFalse(flow.quizScopeActive)
    }
  }

  func testAcceptedSaveCompletionAndCancellationWaitForActualNativeSettlement() throws {
    var cancels = 0, terminal: [[String: Any]] = [], saving: [[String: Any]] = [], cancelled: [[String: Any]] = []
    let flow = try acceptedSave(cancel: { cancels += 1 }, terminal: { terminal.append($0) })
    flow.presentBackup(.saving)
    XCTAssertThrowsError(try flow.awaitCompletion(request("awaitSetupCompletion", revision: 6)) { _ in XCTFail() })
    try flow.awaitCompletion(request("awaitSetupCompletion", revision: 7)) { saving.append($0) }
    XCTAssertThrowsError(try flow.awaitCompletion(request("awaitSetupCompletion", revision: 7)) { _ in XCTFail() })
    flow.cancel { cancelled.append($0) }; flow.cancel { cancelled.append($0) }
    XCTAssertEqual(cancels, 1)
    XCTAssertTrue(terminal.isEmpty); XCTAssertTrue(saving.isEmpty); XCTAssertTrue(cancelled.isEmpty)
    flow.settle(.success(())); flow.settle(.failure(.storage))
    XCTAssertEqual(saving.count, 1); XCTAssertEqual(terminal.count, 1); XCTAssertEqual(cancelled.count, 2)
    XCTAssertEqual(terminal[0]["phase"] as? String, "completed")
    XCTAssertEqual(saving[0]["revision"] as? Int64, 8)
    var replay: [String: Any]?
    try flow.awaitCompletion(request("awaitSetupCompletion", revision: 7)) { replay = $0 }
    XCTAssertEqual(replay?["phase"] as? String, "completed")
    XCTAssertThrowsError(try flow.awaitCompletion(request("awaitSetupCompletion", revision: 6)) { _ in XCTFail() })
  }

  func testAcceptedSaveMayCompleteBeforePublishingSaving() throws {
    let flow = try acceptedSave()
    flow.settle(.success(()))
    flow.presentBackup(.saving)
    XCTAssertEqual(flow.revision, 7)
    XCTAssertEqual(flow.snapshot["phase"] as? String, "completed")
    var reply: [String: Any]?
    try flow.awaitCompletion(request("awaitSetupCompletion", revision: 7)) { reply = $0 }
    XCTAssertEqual(reply?["phase"] as? String, "completed")
  }

  func testBackgroundRetiresIdleParentOnlyAfterCleanupAndStorageFailureWins() throws {
    for storage in [false, true] {
      var cancels = 0, replies: [[String: Any]] = []
      let flow = owner(mode: .restore, cancel: { cancels += 1 })
      XCTAssertThrowsError(try flow.awaitTermination(request("awaitSetupTermination", generation: 2)) { _ in XCTFail() })
      try flow.awaitTermination(request("awaitSetupTermination")) { replies.append($0) }
      flow.interrupt(.recoveryInterrupted); flow.interrupt(.screenCaptureActive)
      XCTAssertEqual(cancels, 1); XCTAssertTrue(replies.isEmpty)
      XCTAssertThrowsError(try flow.proceed(request()) { _ in XCTFail() })
      flow.settle(.failure(storage ? .storage : .cancelled))
      XCTAssertEqual(replies.count, 1)
      XCTAssertEqual(replies[0]["code"] as? String, storage ? "vault_storage" : "vault_recovery_interrupted")
      XCTAssertEqual(replies[0]["revision"] as? Int64, 2)
    }
  }

  func testRestoreCannotPublishOrContinueCreateBackup() throws {
    let flow = owner(mode: .restore)
    try flow.proceed(request()) { _ in }
    flow.presentBackup(.backupIntroduction); flow.presentBackup(.backupConfirmed)
    flow.acceptCreateSave(); flow.presentBackup(.saving)
    XCTAssertEqual(flow.revision, 2)
    XCTAssertThrowsError(try flow.proceed(request(revision: 2, action: "save")) { _ in XCTFail() })
    XCTAssertThrowsError(try flow.awaitCompletion(request("awaitSetupCompletion", revision: 2)) { _ in XCTFail() })
  }

  func testUnavailableBiometricAndExpandedRequestCannotEnterNativeWork() throws {
    var starts = 0
    let flow = owner(start: { _, _, _ in starts += 1 })
    XCTAssertThrowsError(try flow.proceed(request(biometrics: true)) { _ in XCTFail() })
    XCTAssertEqual(starts, 0)
    let base: [String: Any] = ["version": 1, "id": id, "generation": 1, "revision": 1,
      "method": "pin", "useBiometrics": false]
    for change: [String: Any] in [["version": true], ["generation": 1.0], ["generation": 0],
      ["revision": true], ["revision": 0], ["method": "unknown"], ["useBiometrics": 1], ["primary": Data()]] {
      XCTAssertNil(IOSSetupFlowRequest.parse("continueSetupFlow", base.merging(change) { _, new in new }))
    }
    XCTAssertNil(IOSSetupFlowRequest.parse("acknowledgeSetupFrame", base))
  }
}
