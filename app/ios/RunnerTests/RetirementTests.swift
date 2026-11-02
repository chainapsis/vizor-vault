import Foundation
import XCTest
@testable import Runner

private final class RetirementQueue: IOSVaultRetirementScheduling {
  var workers: [() -> Void] = []
  var mains: [() -> Void] = []
  var inWorker = false
  var timeouts: [() -> Void] = []
  func timeout(_ action: @escaping () -> Void) -> () -> Void { timeouts.append(action); return {} }
  func worker(_ action: @escaping () -> Void) { workers.append(action) }
  func main(_ action: @escaping () -> Void) { mains.append(action) }
  func runWorker() { XCTAssertFalse(workers.isEmpty); let action = workers.removeFirst(); inWorker = true; action(); inWorker = false }
  func runMain() { XCTAssertFalse(mains.isEmpty); mains.removeFirst()() }
  func step() { runWorker(); runMain() }
}

private final class RetirementPrepared: IOSPreparedVaultExpectationRemoval {
  let queue: RetirementQueue
  var removed = false, closed = false, closeFailure = false
  var closes = 0
  var markerless = false
  var form: IOSVaultExpectationForm? { markerless ? nil : .bound(.mainnet) }
  init(_ queue: RetirementQueue) { self.queue = queue }
  func requireCurrent() throws { guard !closed, !removed else { throw IOSVaultFailure.storage } }
  func removeVerified() throws { try requireCurrent(); removed = true }
  func requireAbsent() throws { guard removed, !closed else { throw IOSVaultFailure.storage } }
  func close() throws {
    XCTAssertTrue(queue.inWorker)
    closes += 1
    if closeFailure { throw IOSVaultFailure.storage }
    closed = true
  }
}

private final class RetirementRig {
  let gate = IOSVaultStorageGate(), queue = RetirementQueue()
  let diagnostics = IOSRetirementDiagnosticTrace()
  lazy var prepared = RetirementPrepared(queue)
  var active = true, presentationCurrent = true
  var applicationActive = true
  var automaticAuthentication = true
  var authentications = 0, authenticationCancellations = 0
  var authenticationBusy = false
  var authenticationFailures: [IOSQrAutoCloseCredentialResult] = []
  var authenticationReplies: [(IOSQrAutoCloseCredentialResult) -> Void] = []
  var prepareFailure = false, performFailure = false, presentationFailure = false, finalizationFailure = false
  var preparations = 0, mutations = 0, presentations = 0, disables = 0, finalizations = 0
  var confirm: (() -> Void)?, cancel: (() -> Void)?
  var dismissed: ((Result<Void, IOSVaultFailure>) -> Void)?
  func flow(_ id: String = "attempt") -> IOSVaultRetirementFlow {
    IOSVaultRetirementFlow(id: id, gate: gate, scheduler: queue, diagnostics: diagnostics,
      applicationActive: { self.applicationActive },
      foreground: { self.active }, presentationCurrent: { self.presentationCurrent },
      prepare: { removal in
        XCTAssertTrue(self.queue.inWorker); try removal.requireUncommitted(); self.preparations += 1
        if self.prepareFailure { throw IOSVaultFailure.storage }
        return self.prepared
      }, perform: { removal, prepared in
        XCTAssertTrue(self.queue.inWorker)
        try removal.commit {
          XCTAssertTrue(prepared === self.prepared); try prepared.requireCurrent()
          self.mutations += 1
          if self.performFailure { throw IOSVaultFailure.storage }
          try prepared.removeVerified(); try prepared.requireAbsent()
        }
      }, finalize: { _ in
        XCTAssertTrue(self.queue.inWorker); XCTAssertTrue(self.prepared.closed)
        self.finalizations += 1
        if self.finalizationFailure { throw IOSVaultFailure.storage }
      }, present: { confirm, cancel in
        self.presentations += 1
        if self.presentationFailure { throw IOSVaultFailure.inactive }
        self.confirm = confirm; self.cancel = cancel
      }, disable: { self.disables += 1; self.confirm = nil; self.cancel = nil },
      dismiss: { self.dismissed = $0 }, authenticationBusy: { self.authenticationBusy = $0 },
      authenticationFailure: { self.authenticationFailures.append($0) },
      authenticate: { reply in
        self.authentications += 1; self.authenticationReplies.append(reply)
        if self.automaticAuthentication { reply(.succeeded) }
        return { self.authenticationCancellations += 1 }
      })
  }
  func finishDismissal(_ result: Result<Void, IOSVaultFailure> = .success(())) {
    let callback = dismissed; dismissed = nil; callback?(result)
  }
}

final class RetirementTests: XCTestCase {
  func testSceneActivationBeforeApplicationActiveWaitsWithoutCancellingAuthenticatedRemoval() {
    onMain {
      for markerless in [false, true] {
        let rig = RetirementRig(); rig.automaticAuthentication = false; rig.prepared.markerless = markerless
        let flow = rig.flow(); var removed = false
        flow.start { self.success($0, .removed); removed = true }; rig.queue.step(); rig.confirm?()
        rig.active = false; rig.applicationActive = false; rig.presentationCurrent = false; flow.inactive()
        rig.authenticationReplies[0](.succeeded)
        XCTAssertTrue(flow.hasCredentialHandoff); XCTAssertTrue(rig.queue.workers.isEmpty)
        // SceneDelegate has resumed the scene gate; UIApplication is still inactive.
        rig.active = true; flow.resume()
        XCTAssertTrue(flow.hasCredentialHandoff); XCTAssertTrue(rig.queue.workers.isEmpty)
        XCTAssertNil(rig.dismissed); XCTAssertNil(rig.diagnostics.wire)
        // The actual aggregate app-active notification supplies the next trigger.
        rig.applicationActive = true; rig.presentationCurrent = true; flow.resume(); flow.resume()
        XCTAssertEqual(rig.queue.workers.count, 1); XCTAssertEqual(rig.authentications, 1)
        rig.queue.step(); rig.finishDismissal()
        XCTAssertTrue(removed); XCTAssertEqual(rig.mutations, 1); XCTAssertNil(rig.diagnostics.wire)
      }
    }
  }

  func testAppActivationBeforeSceneReturnStillRequiresOriginalActivePresentation() {
    onMain {
      let rig = RetirementRig(); rig.automaticAuthentication = false
      let flow = rig.flow(); flow.start { self.success($0, .removed) }; rig.queue.step(); rig.confirm?()
      rig.active = false; rig.applicationActive = false
      rig.authenticationReplies[0](.succeeded)
      rig.applicationActive = true; flow.resume(); XCTAssertTrue(rig.queue.workers.isEmpty)
      rig.active = true; flow.resume(); rig.queue.step(); rig.finishDismissal()
      XCTAssertEqual(rig.mutations, 1); XCTAssertEqual(rig.authentications, 1)
    }
  }

  func testSuccessfulCredentialCannotRemoveFromChangedPresentationAndReportsCancellation() {
    onMain {
      let rig = RetirementRig(); rig.automaticAuthentication = false
      let flow = rig.flow(); flow.start { self.success($0, .cancelled) }; rig.queue.step(); rig.confirm?()
      rig.presentationCurrent = false; rig.authenticationReplies[0](.succeeded)
      rig.queue.step(); rig.finishDismissal()
      XCTAssertEqual(rig.mutations, 0); XCTAssertFalse(rig.gate.hasCleanupFault)
      XCTAssertEqual(rig.diagnostics.wire?["phase"] as? String, "retirement-cancel-presentation")
      XCTAssertTrue(flow.isClosed)
    }
  }

  func testSuccessfulAuthenticationActivationWaitRemainsBoundedByOriginalTimeout() {
    onMain {
      let rig = RetirementRig(); rig.automaticAuthentication = false
      let flow = rig.flow(); flow.start { self.success($0, .cancelled) }; rig.queue.step(); rig.confirm?()
      rig.active = false; rig.applicationActive = false
      rig.authenticationReplies[0](.succeeded); rig.queue.timeouts[0]()
      rig.queue.step(); rig.finishDismissal()
      XCTAssertEqual(rig.mutations, 0)
      XCTAssertEqual(rig.diagnostics.wire?["phase"] as? String, "retirement-cancel-activation-expired")
      rig.active = true; rig.applicationActive = true; flow.resume()
      XCTAssertTrue(rig.queue.workers.isEmpty); XCTAssertFalse(rig.gate.hasCleanupFault)
    }
  }

  func testEveryPostCredentialCancellationKeepsItsFixedCauseAndNeverMutates() {
    onMain {
      for reason in [IOSRetirementDiagnosticPhase.cancelRequested, .cancelBackground, .cancelWindow,
                     .cancelDisappearance, .cancelCapture, .cancelAttachment] {
        let rig = RetirementRig(); rig.automaticAuthentication = false
        let flow = rig.flow(); flow.start { self.success($0, .cancelled) }; rig.queue.step(); rig.confirm?()
        rig.authenticationReplies[0](.succeeded)
        flow.cancel(reason: reason) { self.success($0, .cancelled) }
        rig.queue.step(); rig.finishDismissal()
        XCTAssertEqual(rig.mutations, 0); XCTAssertFalse(rig.gate.hasCleanupFault)
        XCTAssertEqual(rig.diagnostics.wire?["phase"] as? String, reason.rawValue)
      }
    }
  }

  func testDiagnosticAcceptsOnlyTypedPhaseAndNumbersAndKeepsFirstFailure() {
    let trace = IOSRetirementDiagnosticTrace()
    XCTAssertNil(trace.wire)
    trace.fail(.keychainDelete, osStatus: -25308)
    trace.fail(.witnessClose)
    trace.fail(.viewingInvalidate, nativeStatus: 2)
    XCTAssertEqual(trace.wire?["phase"] as? String, "retirement-keychain-delete")
    XCTAssertEqual(trace.wire?["osStatus"] as? Int32, -25308)
    XCTAssertEqual(Set(trace.wire!.keys), ["version", "phase", "osStatus"])
    let other = IOSRetirementDiagnosticTrace()
    other.fail(.networkReset, nativeStatus: UInt32.max)
    XCTAssertEqual(other.wire?["nativeStatus"] as? UInt32, UInt32.max)
    XCTAssertNil(other.wire?["osStatus"])
  }

  func testFailureStagesRemainExactThroughDismissalAndRegistryReplay() {
    onMain {
      for (variant, expected) in [
        ("prepare", IOSRetirementDiagnosticPhase.witnessPreparation),
        ("perform", .mutation), ("close", .witnessClose),
        ("finalize", .finalInventory), ("dismiss", .dismissal),
      ] {
        let registry = IOSVaultRetirementRegistry(), rig = RetirementRig()
        rig.prepareFailure = variant == "prepare"
        rig.performFailure = variant == "perform"
        rig.prepared.closeFailure = variant == "close"
        rig.finalizationFailure = variant == "finalize"
        registry.launch(id: variant, create: { rig.flow(variant) }) { self.failure($0, .storage) }
        rig.queue.step()
        if variant != "prepare" { rig.confirm?(); rig.queue.step() }
        rig.finishDismissal(variant == "dismiss" ? .failure(.storage) : .success(()))
        XCTAssertEqual(registry.diagnostics(for: variant)?.wire?["phase"] as? String, expected.rawValue)
        XCTAssertNil(registry.diagnostics(for: "foreign"))
        registry.cancel(id: variant) { self.failure($0, .storage) }
        XCTAssertEqual(registry.diagnostics(for: variant)?.wire?["phase"] as? String, expected.rawValue)
      }
    }
  }

  func testSuccessfulRemovalAndCleanCancellationHaveNoFailureDiagnostic() {
    onMain {
      for removing in [false, true] {
        let rig = RetirementRig(), flow = rig.flow()
        flow.start { self.success($0, removing ? .removed : .cancelled) }
        rig.queue.step()
        if removing { rig.confirm?() } else { rig.cancel?() }
        rig.queue.step(); rig.finishDismissal()
        XCTAssertNil(rig.diagnostics.wire)
      }
    }
  }

  private func onMain(_ body: () -> Void) {
    if Thread.isMainThread { body() } else { DispatchQueue.main.sync(execute: body) }
  }
  private func unavailable(_ gate: IOSVaultStorageGate, _ failure: IOSVaultFailure) {
    do { let owner = try gate.reserveOwner(); owner.close(); XCTFail("Unexpected custody admission") }
    catch { XCTAssertEqual(error as? IOSVaultFailure, failure) }
    do { let observation = try gate.acquireObservation(); observation.close(); XCTFail("Unexpected inventory admission") }
    catch { XCTAssertEqual(error as? IOSVaultFailure, failure) }
  }
  private func success(_ result: Result<IOSVaultRetirementStatus, IOSVaultFailure>, _ status: IOSVaultRetirementStatus) {
    switch result { case .success(let value): XCTAssertEqual(value, status); case .failure: XCTFail("Expected terminal status") }
  }
  private func failure(_ result: Result<IOSVaultRetirementStatus, IOSVaultFailure>, _ expected: IOSVaultFailure) {
    switch result { case .success: XCTFail("Expected failure"); case .failure(let value): XCTAssertEqual(value, expected) }
  }

  func testPreflightCancellationKeepsReservationUntilWorkerCloseDismissalAndReplies() {
    onMain {
      let rig = RetirementRig(), flow = rig.flow()
      var replies = 0
      flow.start { self.success($0, .cancelled); self.unavailable(rig.gate, .busy); replies += 1 }
      flow.cancel { self.success($0, .cancelled); self.unavailable(rig.gate, .busy); replies += 1 }
      unavailable(rig.gate, .busy); XCTAssertEqual(rig.preparations, 0)
      rig.queue.step(); XCTAssertEqual(rig.presentations, 0); XCTAssertFalse(rig.prepared.closed)
      rig.queue.step(); XCTAssertTrue(rig.prepared.closed); XCTAssertEqual(replies, 0)
      unavailable(rig.gate, .busy); rig.finishDismissal()
      XCTAssertEqual(replies, 2); XCTAssertEqual(rig.mutations, 0); XCTAssertTrue(flow.isClosed)
      let owner = try! rig.gate.reserveOwner(); owner.close()
    }
  }

  func testConfirmationCancellationNeverMutatesAndClosesOnlyOnWorker() {
    onMain {
      let rig = RetirementRig(), flow = rig.flow()
      flow.start { self.success($0, .cancelled) }
      rig.queue.step(); XCTAssertEqual(rig.presentations, 1)
      let oldConfirm = rig.confirm
      rig.cancel?(); oldConfirm?(); XCTAssertEqual(rig.mutations, 0)
      XCTAssertFalse(rig.prepared.closed)
      rig.queue.step(); rig.finishDismissal()
      XCTAssertTrue(rig.prepared.closed); XCTAssertEqual(rig.mutations, 0); XCTAssertEqual(rig.finalizations, 0)
    }
  }

  func testCommittedRemovalSurvivesBackgroundJoinsCancellationAndWaitsForDismissal() {
    onMain {
      let rig = RetirementRig(), flow = rig.flow()
      var replies = 0
      flow.start { self.success($0, .removed); self.unavailable(rig.gate, .busy); replies += 1 }
      rig.queue.step(); let confirm = rig.confirm; confirm?(); confirm?()
      XCTAssertEqual(rig.queue.workers.count, 1)
      rig.queue.runWorker()
      rig.active = false
      flow.cancel { self.success($0, .removed); self.unavailable(rig.gate, .busy); replies += 1 }
       XCTAssertEqual(rig.mutations, 1); XCTAssertTrue(rig.prepared.closed)
      XCTAssertEqual(rig.finalizations, 1)
      unavailable(rig.gate, .busy); XCTAssertEqual(replies, 0)
      rig.queue.runMain(); unavailable(rig.gate, .busy); XCTAssertEqual(replies, 0)
      flow.cancel { self.success($0, .removed); replies += 1 }
      rig.finishDismissal(); XCTAssertEqual(replies, 3); XCTAssertTrue(flow.isClosed)
      let owner = try! rig.gate.reserveOwner(); owner.close()
    }
  }

  func testFinalNativeActionPromptsOnceAndFailureRetriesWithoutDeleting() {
    onMain {
      for outcome in [IOSQrAutoCloseCredentialResult.cancelled, .denied, .locked, .timedOut, .unavailable] {
        let rig = RetirementRig(); rig.automaticAuthentication = false
        let flow = rig.flow(); flow.start { self.success($0, .removed) }; rig.queue.step()
        XCTAssertEqual(rig.authentications, 0)
        rig.confirm?(); rig.confirm?()
        XCTAssertEqual(rig.authentications, 1); XCTAssertTrue(rig.authenticationBusy)
        XCTAssertTrue(rig.queue.workers.isEmpty); XCTAssertEqual(rig.mutations, 0)
        rig.authenticationReplies[0](outcome)
        XCTAssertFalse(rig.authenticationBusy); XCTAssertEqual(rig.mutations, 0)
        XCTAssertEqual(rig.authenticationFailures, [outcome])
        XCTAssertEqual(rig.presentations, 1, "Retry keeps the same acknowledged confirmation")
        rig.confirm?(); XCTAssertEqual(rig.authentications, 2)
        rig.authenticationReplies[0](.succeeded) // Stale successful result has no authority.
        XCTAssertTrue(rig.queue.workers.isEmpty)
        rig.authenticationReplies[1](.succeeded)
        rig.queue.step(); rig.finishDismissal()
        XCTAssertEqual(rig.mutations, 1); XCTAssertEqual(rig.authentications, 2)
      }
    }
  }

  func testExpectedInactiveDelaysCredentialSuccessUntilSamePresentationReturns() {
    onMain {
      let rig = RetirementRig(); rig.automaticAuthentication = false
      let flow = rig.flow(); flow.start { self.success($0, .removed) }; rig.queue.step()
      rig.confirm?(); rig.active = false; flow.inactive()
      rig.authenticationReplies[0](.succeeded)
      XCTAssertTrue(rig.queue.workers.isEmpty); XCTAssertEqual(rig.mutations, 0)
      rig.active = true; flow.resume(); flow.resume()
      XCTAssertEqual(rig.queue.workers.count, 1)
      rig.queue.step(); rig.finishDismissal(); XCTAssertEqual(rig.mutations, 1)
    }
  }

  func testRevocationBeforeQueuedWorkerCommitWinsOverSuccessfulAuthentication() {
    onMain {
      let rig = RetirementRig(), flow = rig.flow()
      flow.start { self.success($0, .cancelled) }; rig.queue.step(); rig.confirm?()
      rig.active = false; flow.cancel { self.success($0, .cancelled) }
      rig.queue.step(); rig.finishDismissal()
      XCTAssertEqual(rig.authentications, 1); XCTAssertEqual(rig.mutations, 0)
    }
  }

  func testTimeoutCanRetryWithFreshSuccessAndDuplicateResultCannotRemoveTwice() {
    onMain {
      let rig = RetirementRig(); rig.automaticAuthentication = false
      let flow = rig.flow(); flow.start { self.success($0, .removed) }; rig.queue.step(); rig.confirm?()
      rig.queue.timeouts[0](); XCTAssertFalse(rig.authenticationBusy)
      XCTAssertEqual(rig.authenticationFailures, [.timedOut])
      rig.confirm?(); rig.authenticationReplies[0](.succeeded)
      XCTAssertTrue(rig.queue.workers.isEmpty)
      rig.authenticationReplies[1](.succeeded); rig.authenticationReplies[1](.succeeded)
      XCTAssertEqual(rig.queue.workers.count, 1)
      rig.queue.step(); rig.finishDismissal()
      XCTAssertEqual(rig.mutations, 1); XCTAssertEqual(rig.authentications, 2)
    }
  }

  func testPromptTimeoutAndBackgroundCannotLeaveAReusableAuthorization() {
    onMain {
      for background in [false, true] {
        let rig = RetirementRig(); rig.automaticAuthentication = false
        let flow = rig.flow(); flow.start { self.success($0, .cancelled) }; rig.queue.step(); rig.confirm?()
        if background { rig.active = false; flow.cancel { _ in } }
        else { rig.queue.timeouts[0](); XCTAssertFalse(rig.authenticationBusy); flow.cancel { _ in } }
        rig.authenticationReplies[0](.succeeded)
        rig.queue.step(); rig.finishDismissal(); XCTAssertEqual(rig.mutations, 0)
        XCTAssertGreaterThanOrEqual(rig.authenticationCancellations, 1)
      }
    }
  }

  func testFinalTapRechecksForegroundAndExactPresentationBeforeMutation() {
    onMain {
      for background in [false, true] {
        let rig = RetirementRig(), flow = rig.flow()
        flow.start { self.success($0, .cancelled) }; rig.queue.step()
        if background { rig.active = false } else { rig.presentationCurrent = false }
        rig.confirm?(); rig.queue.step(); rig.finishDismissal()
        XCTAssertEqual(rig.mutations, 0); XCTAssertTrue(rig.prepared.closed)
      }
    }
  }

  func testBackgroundAfterWorkerPreflightCannotPublishConfirmation() {
    onMain {
      let rig = RetirementRig(), flow = rig.flow()
      flow.start { self.success($0, .cancelled) }
      rig.queue.runWorker(); rig.active = false; rig.queue.runMain()
      XCTAssertEqual(rig.presentations, 0); rig.queue.step(); rig.finishDismissal()
      XCTAssertEqual(rig.mutations, 0)
    }
  }

  func testPreflightStorageFailureBlocksBeforeTerminalReply() {
    onMain {
      let rig = RetirementRig(), flow = rig.flow()
      rig.prepareFailure = true
      flow.start { self.failure($0, .storage); self.unavailable(rig.gate, .storage) }
      rig.queue.step(); unavailable(rig.gate, .storage); rig.finishDismissal()
      XCTAssertEqual(rig.mutations, 0); XCTAssertTrue(flow.isClosed)
    }
  }

  func testUnavailablePresentationCleanClosesAsCancellationWithoutPoisoningCustody() {
    onMain {
      let rig = RetirementRig(), flow = rig.flow()
      rig.presentationFailure = true
      flow.start { self.success($0, .cancelled); self.unavailable(rig.gate, .busy) }
      rig.queue.step(); rig.queue.step(); rig.finishDismissal()
      XCTAssertEqual(rig.mutations, 0); XCTAssertTrue(rig.prepared.closed); XCTAssertFalse(rig.gate.hasCleanupFault)
      let owner = try! rig.gate.reserveOwner(); owner.close()
    }
  }

  func testCancellationCloseUncertaintyCannotReportCancelledOrReleaseCustody() {
    onMain {
      let rig = RetirementRig(), flow = rig.flow()
      flow.start { self.failure($0, .storage); self.unavailable(rig.gate, .storage) }
      rig.queue.step(); rig.prepared.closeFailure = true
      flow.cancel { self.failure($0, .storage) }
      rig.queue.step(); rig.finishDismissal()
      unavailable(rig.gate, .storage); XCTAssertEqual(rig.mutations, 0); XCTAssertFalse(rig.prepared.closed)
      flow.replay { self.failure($0, .storage) }
    }
  }

  func testDeletionAndPostDeletionCloseFailuresNeverPublishRemoved() {
    onMain {
      for deletion in [false, true] {
        let rig = RetirementRig(), flow = rig.flow()
        rig.performFailure = deletion; rig.prepared.closeFailure = !deletion
        flow.start { self.failure($0, .storage); self.unavailable(rig.gate, .storage) }
        rig.queue.step(); rig.confirm?(); rig.queue.step(); rig.finishDismissal()
        XCTAssertEqual(rig.mutations, 1); unavailable(rig.gate, .storage)
        XCTAssertEqual(rig.finalizations, 0)
        if deletion { XCTAssertTrue(rig.prepared.closed) }
      }
    }
  }

  func testFailedSelectionFinalizationNeverPublishesRemovedOrReopensCustody() {
    onMain {
      let rig = RetirementRig(), flow = rig.flow()
      rig.finalizationFailure = true
      flow.start { self.failure($0, .storage); self.unavailable(rig.gate, .storage) }
      rig.queue.step(); rig.confirm?(); rig.queue.step(); rig.finishDismissal()
      XCTAssertTrue(rig.prepared.closed); XCTAssertEqual(rig.finalizations, 1)
      flow.replay { self.failure($0, .storage) }
      XCTAssertEqual(rig.finalizations, 1)
    }
  }

  func testUnknownDismissalLatchesFaultAndDuplicateCallbackCannotChangeReceipt() {
    onMain {
      let rig = RetirementRig(), flow = rig.flow()
      var replies = 0
      flow.start { self.failure($0, .storage); self.unavailable(rig.gate, .storage); replies += 1 }
      rig.queue.step(); rig.confirm?(); rig.queue.step()
      let dismiss = rig.dismissed; rig.finishDismissal(.failure(.storage)); dismiss?(.success(()))
      flow.replay { self.failure($0, .storage) }
      XCTAssertEqual(replies, 1); unavailable(rig.gate, .storage)
    }
  }

  func testRegistryExactReplayStaleCancelAndReplacementPreserveCurrentAttempt() {
    onMain {
      let registry = IOSVaultRetirementRegistry(), first = RetirementRig()
      registry.launch(id: "first", create: { first.flow("first") }) { self.success($0, .removed) }
      first.queue.step(); first.confirm?(); first.queue.step(); first.finishDismissal()
      for _ in 0..<2 {
        registry.cancel(id: "first") { self.success($0, .removed) }
        registry.launch(id: "first", create: { XCTFail("Receipt replay created a flow"); return first.flow("first") }) { self.success($0, .removed) }
      }
      let second = RetirementRig()
      registry.launch(id: "second", create: { second.flow("second") }) { self.success($0, .cancelled) }
      registry.cancel(id: "first") { self.success($0, .absent) }
      registry.launch(id: "second", create: { XCTFail("Duplicate intent"); return second.flow("second") }) { self.failure($0, .busy) }
      second.queue.step(); XCTAssertEqual(second.presentations, 1)
      unavailable(second.gate, .busy); registry.interrupt(); second.queue.step(); second.finishDismissal()
      XCTAssertEqual(second.mutations, 0)
    }
  }

  func testTerminalReentryCannotReleaseReservationOrAReplacementThroughOldDismissal() {
    onMain {
      let registry = IOSVaultRetirementRegistry(), rig = RetirementRig()
      registry.launch(id: "first", create: { rig.flow("first") }) { result in
        self.success(result, .removed); self.unavailable(rig.gate, .busy)
        registry.cancel(id: "first") { self.success($0, .removed) }
        registry.launch(id: "reentrant", create: { XCTFail("Replacement during reply"); return rig.flow() }) { self.failure($0, .busy) }
      }
      rig.queue.step(); rig.confirm?(); rig.queue.step()
      let oldDismiss = rig.dismissed; rig.finishDismissal()
      let replacement = try! rig.gate.reserveOwner()
      oldDismiss?(.failure(.storage)); XCTAssertFalse(rig.gate.hasCleanupFault); XCTAssertTrue(replacement.isCurrent)
      replacement.close()
    }
  }

  func testForeignOwnerRejectsBeforePreflightWithoutPoisoningItsStorage() {
    onMain {
      let rig = RetirementRig(), root = try! rig.gate.reserveOwner(), flow = rig.flow()
      flow.start { self.failure($0, .busy) }
      XCTAssertTrue(rig.queue.workers.isEmpty); rig.finishDismissal()
      XCTAssertTrue(root.isCurrent); XCTAssertFalse(rig.gate.hasCleanupFault)
      XCTAssertEqual(rig.preparations, 0); root.close()
    }
  }

  func testCachedReceiptReleasesPresentationAndEngineReplyCaptures() {
    onMain {
      final class Capture {}
      let rig = RetirementRig(), registry = IOSVaultRetirementRegistry()
      var presentation: Capture? = Capture(), reply: Capture? = Capture()
      weak var weakPresentation = presentation, weakReply = reply
      let flow = IOSVaultRetirementFlow(id: "release", gate: rig.gate, scheduler: rig.queue, applicationActive: { true },
        foreground: { [held = presentation!] in _ = held; return true }, presentationCurrent: { true },
        prepare: { _ in rig.prepared }, perform: { _, _ in XCTFail("Cancellation mutated custody") }, finalize: { _ in XCTFail("Cancellation finalized removal") },
        present: { confirm, cancel in rig.confirm = confirm; rig.cancel = cancel },
        disable: { rig.confirm = nil; rig.cancel = nil }, dismiss: { rig.dismissed = $0 })
      registry.launch(id: "release", create: { flow }) { [held = reply!] result in _ = held; self.success(result, .cancelled) }
      presentation = nil; reply = nil
      XCTAssertNotNil(weakPresentation); XCTAssertNotNil(weakReply)
      rig.queue.step(); registry.interrupt(); rig.queue.step(); rig.finishDismissal()
      XCTAssertNil(weakPresentation); XCTAssertNil(weakReply)
      registry.cancel(id: "release") { self.success($0, .cancelled) }
    }
  }
}
