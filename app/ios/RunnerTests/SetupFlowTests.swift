import Foundation
import XCTest
@testable import Runner

final class SetupFlowTests: XCTestCase {
  private let id = String(repeating: "a", count: 64)

  private func onMain(_ body: () throws -> Void) throws {
    if Thread.isMainThread { try body() } else { try DispatchQueue.main.sync(execute: body) }
  }

  private func request(_ command: String, revision: Int64 = 1,
                       method: String = "pin", biometrics: Bool = false) -> IOSSetupFlowRequest {
    var value: [String: Any] = ["version": 1, "id": id, "generation": Int64(1)]
    if command == "continueSetupFlow" {
      value["method"] = method; value["useBiometrics"] = biometrics
    }
    if command == "continueSetupFlow" || command == "acknowledgeSetupFrame" { value["revision"] = revision }
    return IOSSetupFlowRequest.parse(command, value)!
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
    for command in ["readSetupFlow", "cancelSetupFlow"] {
      XCTAssertNotNil(IOSSetupFlowRequest.parse(command, ["version": 1, "id": id, "generation": Int64.max]))
      XCTAssertNil(IOSSetupFlowRequest.parse(command, step))
    }
  }

  func testOnlyExactSafeFrameAckAdmitsOneNativeContinue() throws {
    try onMain {
      var safe = false, releases = 0, starts = 0
      let owner = IOSSetupFlowOwner(id: id, generation: 1,
        capability: .init(presentation: .init(displayName: "Face ID", systemImageName: "faceid"), availability: .available),
        start: { _, _, _ in starts += 1 }, cancel: {},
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
      let owner = IOSSetupFlowOwner(id: id, generation: 1,
        capability: .init(presentation: .init(displayName: "Face ID", systemImageName: "faceid"), availability: .available),
        start: { method, biometrics, back in
          XCTAssertEqual(method, .password); XCTAssertTrue(biometrics); backs.append(back)
        }, cancel: { XCTFail("Set Back cannot terminate admission") }, releaseFrameCover: { true })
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

  func testCancelWaitersAndContinueConvergeOnActualCommittedResult() throws {
    try onMain {
      var cancels = 0, replies: [String] = []
      let owner = IOSSetupFlowOwner(id: id, generation: 1,
        capability: .init(presentation: .init(displayName: "Biometrics", systemImageName: "faceid"), availability: .noHardware),
        start: { _, _, _ in }, cancel: { cancels += 1 }, releaseFrameCover: { true })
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
        let owner = IOSSetupFlowOwner(id: id, generation: 1,
          capability: .init(presentation: .init(displayName: "Biometrics", systemImageName: "faceid"), availability: .unavailable),
          start: { _, _, _ in XCTFail() }, cancel: { cancels += 1 }, releaseFrameCover: { true })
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
      let owner = IOSSetupFlowOwner(id: id, generation: 1,
        capability: .init(presentation: .init(displayName: "Unexpected", systemImageName: "faceid"), availability: .lockedOut),
        start: { _, _, _ in XCTFail() }, cancel: {}, releaseFrameCover: { true })
      XCTAssertEqual(owner.snapshot["biometricName"] as? String, "Biometrics")
      XCTAssertEqual(owner.snapshot["biometricAvailability"] as? String, "lockedOut")
      let stale = IOSSetupFlowRequest.parse("readSetupFlow", ["version": 1, "id": id, "generation": 2])!
      XCTAssertFalse(owner.matches(stale))
      XCTAssertNoThrow(try owner.acknowledge(request("acknowledgeSetupFrame")))
      XCTAssertThrowsError(try owner.proceed(request("continueSetupFlow", biometrics: true)) { _ in XCTFail() })
      XCTAssertEqual(owner.revision, 1)
    }
  }
}
