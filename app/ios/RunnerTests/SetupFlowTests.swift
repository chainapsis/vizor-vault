import Foundation
import XCTest
@testable import Runner

final class SetupFlowTests: XCTestCase {
  private let id = String(repeating: "a", count: 64)

  private func onMain(_ body: () throws -> Void) throws {
    if Thread.isMainThread { try body() } else { try DispatchQueue.main.sync(execute: body) }
  }

  private func request(_ command: String, revision: Int64 = 1, generation: Int64 = 1,
                       method: String = "pin", biometrics: Bool = false,
                       action: String? = nil) -> IOSSetupFlowRequest {
    var value: [String: Any] = ["version": 1, "id": id, "generation": generation]
    if command == "continueSetupFlow" {
      if let action { value["action"] = action }
      else { value["method"] = method; value["useBiometrics"] = biometrics }
    }
    if ["continueSetupFlow", "acknowledgeSetupFrame", "awaitSetupCompletion"].contains(command) {
      value["revision"] = revision
    }
    return IOSSetupFlowRequest.parse(command, value)!
  }

  private func createOwnerAtBackupConfirmed(
    action: @escaping (IOSSetupBackupAction) throws -> Void,
    cancel: @escaping () -> Void = {},
    releaseFrameCover: @escaping () -> Bool = { true }
  ) throws -> IOSSetupFlowOwner {
    let owner = IOSSetupFlowOwner(id: id, generation: 1, mode: .create,
      capability: .init(
        presentation: .init(displayName: "Biometrics", systemImageName: "faceid"),
        availability: .noHardware),
      start: { _, _, _ in }, continueBackup: action, cancel: cancel,
      releaseFrameCover: releaseFrameCover)
    _ = try owner.acknowledge(request("acknowledgeSetupFrame"))
    try owner.proceed(request("continueSetupFlow")) { _ in }
    owner.presentBackup(.backupIntroduction)
    _ = try owner.acknowledge(request("acknowledgeSetupFrame", revision: 3))
    try owner.proceed(
      request("continueSetupFlow", revision: 3, action: "revealWords")) { _ in }
    owner.presentBackup(.backupConfirmed)
    return owner
  }

  func testRequestsRejectExpandedKeysWrongTypesAndSecretFields() throws {
    let begin: [String: Any] = ["version": 1, "id": id, "mode": "restore", "profile": "ios-keychain-device-passcode"]
    XCTAssertNotNil(IOSSetupFlowRequest.parse("beginSetupFlow", begin))
    for change in [["version": true], ["version": 1.0], ["id": String(repeating: "A", count: 64)],
                   ["id": "bad"], ["mode": "unknown"], ["profile": "android-tee"], ["words": [1]]] as [[String: Any]] {
      XCTAssertNil(IOSSetupFlowRequest.parse("beginSetupFlow", begin.merging(change) { _, new in new }))
    }
    let step: [String: Any] = ["version": 1, "id": id, "generation": 1, "revision": 1,
      "method": "password", "useBiometrics": false]
    XCTAssertNotNil(IOSSetupFlowRequest.parse("continueSetupFlow", step))
    for change in [["generation": true], ["generation": 1.0], ["generation": 0], ["generation": -1],
                   ["generation": UInt64.max], ["revision": true], ["revision": 1.0], ["revision": 0],
                   ["method": "biometrics"], ["useBiometrics": 1], ["password": "fixture"]] as [[String: Any]] {
      XCTAssertNil(IOSSetupFlowRequest.parse("continueSetupFlow", step.merging(change) { _, new in new }))
    }
    for command in ["readSetupFlow", "cancelSetupFlow", "awaitSetupTermination"] {
      XCTAssertNotNil(IOSSetupFlowRequest.parse(command, ["version": 1, "id": id, "generation": Int64.max]))
      XCTAssertNil(IOSSetupFlowRequest.parse(command, step))
    }

    let action: [String: Any] = ["version": 1, "id": id, "generation": 1, "revision": 3,
      "action": "revealWords"]
    XCTAssertEqual(IOSSetupFlowRequest.parse("continueSetupFlow", action)?.action, .revealWords)
    for change in [["action": "unknown"], ["action": true], ["revision": 3.0],
                   ["method": "pin"], ["words": [1]], ["token": "native"]] as [[String: Any]] {
      XCTAssertNil(IOSSetupFlowRequest.parse("continueSetupFlow", action.merging(change) { _, new in new }))
    }
    var missingAction = action
    missingAction.removeValue(forKey: "action")
    XCTAssertNil(IOSSetupFlowRequest.parse("continueSetupFlow", missingAction))

    let wait: [String: Any] = ["version": 1, "id": id, "generation": 1, "revision": 8]
    XCTAssertNotNil(IOSSetupFlowRequest.parse("awaitSetupCompletion", wait))
    for change in [["version": true], ["generation": 1.0], ["revision": 0],
                   ["action": "save"], ["proof": [0]], ["seed": "fixture"]] as [[String: Any]] {
      XCTAssertNil(IOSSetupFlowRequest.parse("awaitSetupCompletion", wait.merging(change) { _, new in new }))
    }
    var missingRevision = wait
    missingRevision.removeValue(forKey: "revision")
    XCTAssertNil(IOSSetupFlowRequest.parse("awaitSetupCompletion", missingRevision))
  }

  func testOnlyExactSafeFrameAckAdmitsOneNativeContinue() throws {
    try onMain {
      var safe = false, releases = 0, starts = 0
      let owner = IOSSetupFlowOwner(id: id, generation: 1, mode: .create,
        capability: .init(presentation: .init(displayName: "Face ID", systemImageName: "faceid"), availability: .available),
        start: { _, _, _ in starts += 1 }, continueBackup: { _ in XCTFail() }, cancel: {},
        releaseFrameCover: { releases += 1; return safe })
      XCTAssertThrowsError(try owner.proceed(request("continueSetupFlow")) { _ in XCTFail() })
      XCTAssertThrowsError(try owner.acknowledge(request("acknowledgeSetupFrame", revision: 2)))
      XCTAssertThrowsError(try owner.acknowledge(request("acknowledgeSetupFrame")))
      safe = true
      XCTAssertNoThrow(try owner.acknowledge(request("acknowledgeSetupFrame")))
      XCTAssertNoThrow(try owner.acknowledge(request("acknowledgeSetupFrame")))
      XCTAssertEqual(releases, 2, "Only the successful exact ACK releases a cover once")
      XCTAssertNoThrow(try owner.proceed(request("continueSetupFlow")) { _ in })
      XCTAssertEqual(starts, 1)
      XCTAssertEqual(owner.snapshot["phase"] as? String, "nativeFlow")
      XCTAssertEqual(Set(owner.snapshot.keys), ["version", "id", "generation", "revision", "phase"])
      XCTAssertThrowsError(try owner.proceed(request("continueSetupFlow")) { _ in XCTFail() })
      XCTAssertThrowsError(try owner.acknowledge(request("acknowledgeSetupFrame")))
      XCTAssertEqual(starts, 1)
    }
  }

  func testSetBackRetainsOwnerAndChoicesButRequiresNewFrameAck() throws {
    try onMain {
      var backs: [() -> Void] = [], replies: [[String: Any]] = []
      let owner = IOSSetupFlowOwner(id: id, generation: 1, mode: .create,
        capability: .init(presentation: .init(displayName: "Face ID", systemImageName: "faceid"), availability: .available),
        start: { method, biometrics, back in
          XCTAssertEqual(method, .password); XCTAssertTrue(biometrics); backs.append(back)
        }, continueBackup: { _ in XCTFail() }, cancel: { XCTFail("Set Back cannot terminate admission") }, releaseFrameCover: { true })
      XCTAssertNoThrow(try owner.acknowledge(request("acknowledgeSetupFrame")))
      XCTAssertNoThrow(try owner.proceed(request("continueSetupFlow", method: "password", biometrics: true)) { replies.append($0) })
      XCTAssertTrue(replies.isEmpty)
      backs[0]()
      XCTAssertEqual(replies.count, 1)
      XCTAssertEqual(owner.revision, 3)
      XCTAssertEqual(owner.snapshot["generation"] as? Int64, 1)
      XCTAssertEqual(owner.snapshot["method"] as? String, "password")
      XCTAssertEqual(owner.snapshot["useBiometrics"] as? Bool, true)
      XCTAssertThrowsError(try owner.proceed(request("continueSetupFlow", revision: 3)) { _ in XCTFail() })
      XCTAssertNoThrow(try owner.acknowledge(request("acknowledgeSetupFrame", revision: 3)))
      XCTAssertNoThrow(try owner.proceed(request("continueSetupFlow", revision: 3, method: "password", biometrics: true)) { replies.append($0) })
      backs[0]()
      XCTAssertEqual(owner.revision, 4, "A callback from the earlier native revision is stale")
      owner.settle(.success(()))
      XCTAssertEqual(replies.count, 2)
      XCTAssertEqual(replies[1]["phase"] as? String, "completed")
      XCTAssertEqual(owner.revision, 5)
    }
  }

  func testIdlePublicTerminationWaitsForExactCleanupAndRejectsAnotherOwner() throws {
    try onMain {
      for backup in [false, true] {
        var cancels = 0, terminal: [[String: Any]] = []
        let owner: IOSSetupFlowOwner
        if backup {
          owner = try createOwnerAtBackupConfirmed(action: { _ in }, cancel: { cancels += 1 })
        } else {
          owner = IOSSetupFlowOwner(id: id, generation: 1, mode: .restore,
            capability: .init(presentation: .init(displayName: "Biometrics", systemImageName: "faceid"), availability: .unavailable),
            start: { _, _, _ in XCTFail() }, continueBackup: { _ in XCTFail() },
            cancel: { cancels += 1 }, releaseFrameCover: { true })
        }
        let publicRevision = owner.revision
        _ = try owner.acknowledge(request("acknowledgeSetupFrame", revision: publicRevision))
        XCTAssertThrowsError(try owner.awaitTermination(request("awaitSetupTermination", generation: 2)) { _ in XCTFail() })
        try owner.awaitTermination(request("awaitSetupTermination")) { terminal.append($0) }
        XCTAssertThrowsError(try owner.awaitTermination(request("awaitSetupTermination")) { _ in XCTFail() })
        owner.interrupt(.recoveryInterrupted)
        owner.interrupt(.screenCaptureActive)
        XCTAssertEqual(cancels, 1)
        XCTAssertTrue(terminal.isEmpty, "Interruption is not proof that accepted work and cleanup drained")
        owner.settle(.failure(.cancelled))
        owner.settle(.success(()))
        XCTAssertEqual(terminal.count, 1)
        XCTAssertEqual(terminal[0]["id"] as? String, id)
        XCTAssertEqual(terminal[0]["generation"] as? Int64, 1)
        XCTAssertEqual(terminal[0]["revision"] as? Int64, publicRevision + 1)
        XCTAssertEqual(terminal[0]["phase"] as? String, "failed")
        XCTAssertEqual(terminal[0]["code"] as? String, "vault_recovery_interrupted")
        var replay: [String: Any]?
        try owner.awaitTermination(request("awaitSetupTermination")) { replay = $0 }
        XCTAssertEqual(replay?["revision"] as? Int64, publicRevision + 1)
      }
    }
  }

  func testTerminationObserverAndSavingWaiterReceiveTheSameAcceptedPublication() throws {
    try onMain {
      let owner = try createOwnerAtBackupConfirmed(action: { _ in })
      var terminal: [[String: Any]] = [], saving: [[String: Any]] = []
      try owner.awaitTermination(request("awaitSetupTermination")) { terminal.append($0) }
      _ = try owner.acknowledge(request("acknowledgeSetupFrame", revision: 5))
      try owner.proceed(request("continueSetupFlow", revision: 5, action: "save")) { _ in }
      owner.acceptCreateSave(); owner.presentBackup(.saving)
      try owner.awaitCompletion(request("awaitSetupCompletion", revision: 6)) { saving.append($0) }
      owner.interrupt(.recoveryInterrupted)
      XCTAssertTrue(terminal.isEmpty); XCTAssertTrue(saving.isEmpty)
      owner.settle(.success(()))
      XCTAssertEqual(terminal.count, 1); XCTAssertEqual(saving.count, 1)
      XCTAssertEqual(terminal[0]["phase"] as? String, "completed")
      XCTAssertEqual(terminal[0]["revision"] as? Int64, 7)
      XCTAssertEqual(saving[0]["revision"] as? Int64, 7)
    }
  }

  func testCancelWaitersAndContinueConvergeOnActualCommittedResult() throws {
    try onMain {
      var cancels = 0, replies: [String] = []
      let owner = IOSSetupFlowOwner(id: id, generation: 1, mode: .create,
        capability: .init(presentation: .init(displayName: "Biometrics", systemImageName: "faceid"), availability: .noHardware),
        start: { _, _, _ in }, continueBackup: { _ in XCTFail() }, cancel: { cancels += 1 }, releaseFrameCover: { true })
      XCTAssertNoThrow(try owner.acknowledge(request("acknowledgeSetupFrame")))
      XCTAssertNoThrow(try owner.proceed(request("continueSetupFlow")) { replies.append($0["phase"] as! String) })
      owner.cancel { replies.append($0["phase"] as! String) }
      owner.cancel { replies.append($0["phase"] as! String) }
      XCTAssertEqual(cancels, 1); XCTAssertTrue(replies.isEmpty)
      owner.settle(.success(()))
      owner.settle(.failure(.cancelled))
      owner.cancel { replies.append($0["phase"] as! String) }
      XCTAssertEqual(replies, Array(repeating: "completed", count: 4))
      XCTAssertEqual(cancels, 1)
    }
  }

  func testPublicFrameTimeoutRetiresExactOwnerAndCleanupFailureWins() throws {
    try onMain {
      for storageFailure in [false, true] {
        var cancels = 0
        let owner = IOSSetupFlowOwner(id: id, generation: 1, mode: .create,
          capability: .init(presentation: .init(displayName: "Biometrics", systemImageName: "faceid"), availability: .unavailable),
          start: { _, _, _ in XCTFail() }, continueBackup: { _ in XCTFail() }, cancel: { cancels += 1 }, releaseFrameCover: { true })
        owner.expirePublicFrame(revision: 2)
        XCTAssertEqual(cancels, 0)
        owner.expirePublicFrame(revision: 1)
        owner.expirePublicFrame(revision: 1)
        XCTAssertEqual(cancels, 1)
        XCTAssertFalse(owner.isTerminal, "Cleanup must finish before a terminal receipt")
        XCTAssertThrowsError(try owner.acknowledge(request("acknowledgeSetupFrame")))
        owner.settle(.failure(storageFailure ? .storage : .cancelled))
        XCTAssertEqual(owner.snapshot["phase"] as? String, "failed")
        XCTAssertEqual(owner.snapshot["code"] as? String, storageFailure ? "vault_storage" : "vault_expired")
      }
    }
  }

  func testUnavailableBiometricsAndWrongOwnerNeverEnterNativeWork() throws {
    try onMain {
      let owner = IOSSetupFlowOwner(id: id, generation: 1, mode: .create,
        capability: .init(presentation: .init(displayName: "Unexpected", systemImageName: "faceid"), availability: .lockedOut),
        start: { _, _, _ in XCTFail() }, continueBackup: { _ in XCTFail() }, cancel: {}, releaseFrameCover: { true })
      XCTAssertEqual(owner.snapshot["biometricName"] as? String, "Biometrics")
      XCTAssertEqual(owner.snapshot["biometricAvailability"] as? String, "lockedOut")
      let stale = IOSSetupFlowRequest.parse("readSetupFlow", ["version": 1, "id": id, "generation": 2])!
      XCTAssertFalse(owner.matches(stale))
      XCTAssertNoThrow(try owner.acknowledge(request("acknowledgeSetupFrame")))
      XCTAssertThrowsError(try owner.proceed(request("continueSetupFlow", biometrics: true)) { _ in XCTFail() })
      XCTAssertEqual(owner.revision, 1)
    }
  }

  func testCreateBackupPhasesRequireFreshAckAndTheirExactAction() throws {
    try onMain {
      var actions: [IOSSetupBackupAction] = []
      var replies: [[String: Any]] = []
      let owner = IOSSetupFlowOwner(id: id, generation: 1, mode: .create,
        capability: .init(
          presentation: .init(displayName: "Face ID", systemImageName: "faceid"),
          availability: .available),
        start: { _, _, _ in }, continueBackup: { actions.append($0) },
        cancel: { XCTFail("Public backup actions must not cancel the owner") },
        releaseFrameCover: { true })

      _ = try owner.acknowledge(request("acknowledgeSetupFrame"))
      try owner.proceed(request("continueSetupFlow")) { replies.append($0) }
      owner.presentBackup(.backupIntroduction, biometricNoticeLater: true)
      XCTAssertEqual(owner.revision, 3)
      XCTAssertEqual(owner.snapshot["phase"] as? String, "backupIntroduction")
      XCTAssertEqual(owner.snapshot["biometricNotice"] as? String, "later")
      XCTAssertEqual(Set(owner.snapshot.keys),
        ["version", "id", "generation", "revision", "phase", "biometricNotice"])
      XCTAssertEqual(replies.count, 1)
      XCTAssertEqual(replies[0]["generation"] as? Int64, 1)
      XCTAssertThrowsError(try owner.proceed(
        request("continueSetupFlow", revision: 3, action: "showWordsAgain")) { _ in XCTFail() })
      XCTAssertThrowsError(try owner.proceed(
        request("continueSetupFlow", revision: 3, action: "save")) { _ in XCTFail() })
      XCTAssertThrowsError(try owner.proceed(
        request("continueSetupFlow", revision: 3, action: "revealWords")) { _ in XCTFail() })

      _ = try owner.acknowledge(request("acknowledgeSetupFrame", revision: 3))
      XCTAssertThrowsError(try owner.proceed(
        request("continueSetupFlow", revision: 3, generation: 2, action: "revealWords")) { _ in XCTFail() })
      try owner.proceed(
        request("continueSetupFlow", revision: 3, action: "revealWords")) { replies.append($0) }
      XCTAssertEqual(actions, [.revealWords])
      XCTAssertEqual(owner.revision, 4)
      XCTAssertEqual(owner.snapshot["phase"] as? String, "nativeFlow")
      XCTAssertThrowsError(try owner.acknowledge(request("acknowledgeSetupFrame", revision: 3)))
      XCTAssertThrowsError(try owner.proceed(
        request("continueSetupFlow", revision: 3, action: "revealWords")) { _ in XCTFail() })

      owner.presentBackup(.backupExhausted)
      XCTAssertEqual(owner.revision, 5)
      XCTAssertEqual(owner.snapshot["phase"] as? String, "backupExhausted")
      XCTAssertEqual(Set(owner.snapshot.keys), ["version", "id", "generation", "revision", "phase"])
      XCTAssertThrowsError(try owner.proceed(
        request("continueSetupFlow", revision: 5, action: "showWordsAgain")) { _ in XCTFail() })
      XCTAssertThrowsError(try owner.proceed(
        request("continueSetupFlow", revision: 5, action: "revealWords")) { _ in XCTFail() })
      _ = try owner.acknowledge(request("acknowledgeSetupFrame", revision: 5))
      try owner.proceed(
        request("continueSetupFlow", revision: 5, action: "showWordsAgain")) { replies.append($0) }
      XCTAssertEqual(actions, [.revealWords, .showWordsAgain])
      XCTAssertEqual(owner.revision, 6)
      XCTAssertEqual(owner.snapshot["phase"] as? String, "nativeFlow")

      owner.presentBackup(.backupConfirmed)
      XCTAssertEqual(owner.revision, 7)
      XCTAssertEqual(owner.snapshot["phase"] as? String, "backupConfirmed")
      XCTAssertEqual(owner.snapshot["generation"] as? Int64, 1)
      XCTAssertThrowsError(try owner.proceed(
        request("continueSetupFlow", revision: 7, action: "save")) { _ in XCTFail() })
      XCTAssertThrowsError(try owner.proceed(
        request("continueSetupFlow", revision: 7, action: "showWordsAgain")) { _ in XCTFail() })
      _ = try owner.acknowledge(request("acknowledgeSetupFrame", revision: 7))
      try owner.proceed(
        request("continueSetupFlow", revision: 7, action: "save")) { replies.append($0) }
      XCTAssertEqual(actions, [.revealWords, .showWordsAgain, .save])
      XCTAssertEqual(owner.revision, 7, "Save does not publish saving before native acceptance")
      XCTAssertEqual(replies.count, 3)
    }
  }

  func testNativeReturnStageRejectsImpossiblePublicCallbacksWithoutMutation() throws {
    try onMain {
      var actions: [IOSSetupBackupAction] = []
      var replies: [[String: Any]] = []
      let owner = IOSSetupFlowOwner(id: id, generation: 1, mode: .create,
        capability: .init(
          presentation: .init(displayName: "Biometrics", systemImageName: "faceid"),
          availability: .noHardware),
        start: { _, _, _ in }, continueBackup: { actions.append($0) },
        cancel: { XCTFail("Rejected native returns must not cancel the owner") },
        releaseFrameCover: { true })

      _ = try owner.acknowledge(request("acknowledgeSetupFrame"))
      try owner.proceed(request("continueSetupFlow")) { replies.append($0) }
      XCTAssertEqual(owner.revision, 2)
      XCTAssertEqual(owner.snapshot["phase"] as? String, "nativeFlow")

      owner.presentBackup(.backupConfirmed)
      owner.presentBackup(.backupExhausted)
      XCTAssertEqual(owner.revision, 2)
      XCTAssertEqual(owner.snapshot["phase"] as? String, "nativeFlow")
      XCTAssertTrue(replies.isEmpty)

      owner.presentBackup(.backupIntroduction)
      XCTAssertEqual(owner.revision, 3)
      XCTAssertEqual(owner.snapshot["phase"] as? String, "backupIntroduction")
      XCTAssertEqual(replies.count, 1)

      _ = try owner.acknowledge(request("acknowledgeSetupFrame", revision: 3))
      try owner.proceed(
        request("continueSetupFlow", revision: 3, action: "revealWords")) { replies.append($0) }
      XCTAssertEqual(actions, [.revealWords])
      XCTAssertEqual(owner.revision, 4)
      XCTAssertEqual(owner.snapshot["phase"] as? String, "nativeFlow")

      owner.presentBackup(.backupIntroduction)
      XCTAssertEqual(owner.revision, 4)
      XCTAssertEqual(owner.snapshot["phase"] as? String, "nativeFlow")
      XCTAssertEqual(replies.count, 1)

      owner.presentBackup(.backupConfirmed)
      XCTAssertEqual(owner.revision, 5)
      XCTAssertEqual(owner.snapshot["phase"] as? String, "backupConfirmed")
      XCTAssertEqual(replies.count, 2)
    }
  }

  func testRestoreCannotPublishOrActOnPublicBackupPhases() throws {
    try onMain {
      var replies: [[String: Any]] = []
      let owner = IOSSetupFlowOwner(id: id, generation: 1, mode: .restore,
        capability: .init(
          presentation: .init(displayName: "Biometrics", systemImageName: "faceid"),
          availability: .noHardware),
        start: { _, _, _ in }, continueBackup: { _ in XCTFail("Restore has no public backup action") },
        cancel: {}, releaseFrameCover: { true })
      _ = try owner.acknowledge(request("acknowledgeSetupFrame"))
      try owner.proceed(request("continueSetupFlow")) { replies.append($0) }
      XCTAssertEqual(owner.revision, 2)
      XCTAssertEqual(owner.snapshot["phase"] as? String, "nativeFlow")

      owner.presentBackup(.backupIntroduction)
      owner.presentBackup(.backupExhausted)
      owner.presentBackup(.backupConfirmed)
      owner.acceptCreateSave()
      owner.presentBackup(.saving)
      XCTAssertEqual(owner.revision, 2)
      XCTAssertTrue(replies.isEmpty)
      XCTAssertThrowsError(try owner.proceed(
        request("continueSetupFlow", revision: 2, action: "revealWords")) { _ in XCTFail() })
      XCTAssertThrowsError(try owner.proceed(
        request("continueSetupFlow", revision: 2, action: "save")) { _ in XCTFail() })
      XCTAssertThrowsError(try owner.awaitCompletion(
        request("awaitSetupCompletion", revision: 2)) { _ in XCTFail() })

      owner.settle(.success(()))
      XCTAssertEqual(replies.count, 1)
      XCTAssertEqual(replies[0]["phase"] as? String, "completed")
      XCTAssertEqual(replies[0]["revision"] as? Int64, 3)
    }
  }

  func testAcceptedCreateSavePublishesOneSavingFrameAndOneCompletionWaiter() throws {
    try onMain {
      var actions: [IOSSetupBackupAction] = []
      var saveReplies: [[String: Any]] = []
      var completionReplies: [[String: Any]] = []
      let owner = try createOwnerAtBackupConfirmed(action: { actions.append($0) })
      XCTAssertEqual(owner.revision, 5)
      XCTAssertEqual(owner.snapshot["phase"] as? String, "backupConfirmed")
      XCTAssertThrowsError(try owner.awaitCompletion(
        request("awaitSetupCompletion", revision: 5)) { _ in XCTFail() })
      XCTAssertThrowsError(try owner.proceed(
        request("continueSetupFlow", revision: 5, action: "save")) { _ in XCTFail() })

      _ = try owner.acknowledge(request("acknowledgeSetupFrame", revision: 5))
      try owner.proceed(
        request("continueSetupFlow", revision: 5, action: "save")) { saveReplies.append($0) }
      XCTAssertEqual(actions, [.revealWords, .save])
      owner.presentBackup(.saving)
      XCTAssertEqual(owner.revision, 5, "Native acceptance is required before saving can publish")
      XCTAssertTrue(saveReplies.isEmpty)
      XCTAssertThrowsError(try owner.awaitCompletion(
        request("awaitSetupCompletion", revision: 5)) { _ in XCTFail() })

      owner.acceptCreateSave()
      XCTAssertThrowsError(try owner.awaitCompletion(
        request("awaitSetupCompletion", revision: 5)) { _ in XCTFail() })
      owner.presentBackup(.saving)
      XCTAssertEqual(owner.revision, 6)
      XCTAssertEqual(owner.snapshot["phase"] as? String, "saving")
      XCTAssertEqual(Set(owner.snapshot.keys), ["version", "id", "generation", "revision", "phase"])
      XCTAssertEqual(saveReplies.count, 1)
      XCTAssertEqual(saveReplies[0]["revision"] as? Int64, 6)

      XCTAssertThrowsError(try owner.awaitCompletion(
        request("awaitSetupCompletion", revision: 6, generation: 2)) { _ in XCTFail() })
      XCTAssertThrowsError(try owner.awaitCompletion(
        request("awaitSetupCompletion", revision: 7)) { _ in XCTFail() })
      XCTAssertNoThrow(try owner.awaitCompletion(
        request("awaitSetupCompletion", revision: 6)) { completionReplies.append($0) })
      XCTAssertThrowsError(try owner.awaitCompletion(
        request("awaitSetupCompletion", revision: 6)) { _ in XCTFail() }) { error in
          XCTAssertEqual(error as? IOSVaultFailure, .busy)
        }
      XCTAssertTrue(completionReplies.isEmpty)

      owner.settle(.success(()))
      XCTAssertEqual(owner.revision, 7)
      XCTAssertEqual(completionReplies.count, 1)
      XCTAssertEqual(completionReplies[0]["phase"] as? String, "completed")
      var receipt: [[String: Any]] = []
      XCTAssertNoThrow(try owner.awaitCompletion(
        request("awaitSetupCompletion", revision: 6)) { receipt.append($0) })
      XCTAssertNoThrow(try owner.awaitCompletion(
        request("awaitSetupCompletion", revision: 7)) { receipt.append($0) })
      XCTAssertEqual(receipt.map { $0["phase"] as? String }, ["completed", "completed"])
    }
  }

  func testAcceptedSaveCanCompleteBeforeSavingIsPresented() throws {
    try onMain {
      var direct: [[String: Any]] = []
      let owner = try createOwnerAtBackupConfirmed(action: { _ in })
      _ = try owner.acknowledge(request("acknowledgeSetupFrame", revision: 5))
      try owner.proceed(
        request("continueSetupFlow", revision: 5, action: "save")) { direct.append($0) }
      owner.acceptCreateSave()
      owner.settle(.success(()))

      XCTAssertEqual(owner.revision, 6)
      XCTAssertEqual(owner.snapshot["phase"] as? String, "completed")
      XCTAssertEqual(direct.count, 1)
      XCTAssertEqual(direct[0]["phase"] as? String, "completed")
      owner.presentBackup(.saving)
      XCTAssertEqual(owner.snapshot["phase"] as? String, "completed")

      var receipt: [[String: Any]] = []
      XCTAssertNoThrow(try owner.awaitCompletion(
        request("awaitSetupCompletion", revision: 6)) { receipt.append($0) })
      XCTAssertEqual(receipt.count, 1)
      XCTAssertEqual(receipt[0]["phase"] as? String, "completed")
      XCTAssertThrowsError(try owner.awaitCompletion(
        request("awaitSetupCompletion", revision: 5)) { _ in XCTFail() })
    }
  }

  func testSavingFrameExpiryDoesNotCancelAndAcceptedCompletionWinsCancel() throws {
    try onMain {
      var cancels = 0
      var releases = 0
      var completion: [String] = []
      var cancellation: [String] = []
      let owner = try createOwnerAtBackupConfirmed(
        action: { _ in }, cancel: { cancels += 1 },
        releaseFrameCover: { releases += 1; return true })
      _ = try owner.acknowledge(request("acknowledgeSetupFrame", revision: 5))
      try owner.proceed(
        request("continueSetupFlow", revision: 5, action: "save")) { _ in }
      owner.acceptCreateSave()
      owner.presentBackup(.saving)
      XCTAssertEqual(owner.revision, 6)

      owner.expirePublicFrame(revision: 7)
      XCTAssertEqual(cancels, 0)
      owner.expirePublicFrame(revision: 6)
      owner.expirePublicFrame(revision: 6)
      XCTAssertEqual(cancels, 0, "A presentation-only saving deadline cannot cancel accepted work")
      XCTAssertFalse(owner.isTerminal)
      XCTAssertThrowsError(try owner.acknowledge(
        request("acknowledgeSetupFrame", revision: 6)))
      XCTAssertNoThrow(try owner.awaitCompletion(
        request("awaitSetupCompletion", revision: 6)) {
          completion.append($0["phase"] as! String)
        })

      owner.cancel { cancellation.append($0["phase"] as! String) }
      XCTAssertEqual(cancels, 1)
      XCTAssertTrue(completion.isEmpty)
      XCTAssertTrue(cancellation.isEmpty)
      owner.settle(.success(()))
      owner.settle(.failure(.cancelled))
      XCTAssertEqual(completion, ["completed"])
      XCTAssertEqual(cancellation, ["completed"])
      XCTAssertEqual(owner.snapshot["phase"] as? String, "completed")
      XCTAssertEqual(owner.revision, 7)
      XCTAssertEqual(releases, 3, "Only Lock, introduction, and confirmed covers were ACKed")
    }
  }
}
