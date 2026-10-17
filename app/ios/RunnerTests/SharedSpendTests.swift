import XCTest
@testable import Runner

final class SharedSpendTests: XCTestCase {
  private func onMain(_ body: () -> Void) {
    if Thread.isMainThread { body() }
    else { DispatchQueue.main.sync(execute: body) }
  }
  private func binding(seed: UInt8 = 1) -> IOSSharedSpendBinding {
    var value = SealSpendBinding()
    withUnsafeMutableBytes(of: &value) { bytes in
      for index in bytes.indices { bytes[index] = seed &+ UInt8(index / 32) }
    }
    return IOSSharedSpendBinding(taking: &value)
  }

  private func reviewBytes(_ binding: IOSSharedSpendBinding,
                           mutate: (inout [String: Any]) -> Void = { _ in }) -> Data {
    let expected = binding.dictionary()!
    var review: [String: Any] = [
      "schema_version": 2,
      "request_id": expected["requestId"]!,
      "request_digest": expected["requestDigest"]!,
      "review_hash": expected["reviewHash"]!,
      "network": IOSVaultNetwork.selected.label,
      "account_commitment": expected["accountCommitment"]!,
      "transaction_version": 5,
      "consensus_branch_id": 0,
      "expiry_height": 1,
      "scope": ["kind": "single"],
      "effect_hash": expected["effectHash"]!,
      "shielded_sighash": expected["shieldedSighash"]!,
      "inputs": [["pool": "orchard"]],
      "outputs": [["pool": "orchard"]],
      "pool_balances": [["pool": "orchard"]],
      "fee_zat": 10_000,
      "conventional_fee_zat": 10_000,
      "fee_overpay_zat": 0,
      "external_payment_zat": 1,
      "external_debit_zat": 10_001,
      "required_signatures": [["pool": "orchard"]],
      "action_counts": [["pool": "orchard"]],
      "resource_usage": ["signer_pczt_bytes": 1],
    ]
    mutate(&review)
    return try! JSONSerialization.data(withJSONObject: review)
  }

  private func review(_ binding: IOSSharedSpendBinding) -> IOSSharedSpendReview {
    let bytes = reviewBytes(binding)
    return bytes.withUnsafeBytes {
      IOSSharedSpendReview(
        bytes: UnsafeBufferPointer(start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count),
        binding: binding
      )!
    }
  }

  private func frames(_ binding: IOSSharedSpendBinding,
                      mutate: (inout [String: Any]) -> Void = { _ in }) -> IOSSharedSpendFrames? {
    let expected = binding.dictionary()!
    var value: [String: Any] = [
      "ok": true, "kind": "signingResponse", "protocolVersion": 1,
      "requestId": expected["requestId"]!,
      "accountCommitment": expected["accountCommitment"]!,
      "requestDigest": expected["requestDigest"]!,
      "reviewHash": expected["reviewHash"]!,
      "effectHash": expected["effectHash"]!,
      "frames": [["size": 21, "modules": String(repeating: "01", count: 220) + "0"]],
    ]
    mutate(&value)
    let data = try! JSONSerialization.data(withJSONObject: value)
    return data.withUnsafeBytes {
      IOSSharedSpendFrames(
        bytes: UnsafeBufferPointer(start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count),
        binding: binding
      )
    }
  }

  private func scan(seed: UInt8 = 1, status: UInt32 = 0,
                    unique: UInt32 = 0, expected: UInt32 = 0) -> SealSpendScanResult {
    var result = SealSpendScanResult()
    result.status = status
    result.unique_fragments = unique
    result.expected_fragments = expected
    _ = withUnsafeMutableBytes(of: &result.handle) { $0.initializeMemory(as: UInt8.self, repeating: seed) }
    return result
  }

  private func resourceLimitScan(malformed: Bool = false) -> SealSpendScanResult {
    var result = SealSpendScanResult()
    result.status = 13
    if malformed {
      result.unique_fragments = 1
      _ = withUnsafeMutableBytes(of: &result.handle) {
        $0.initializeMemory(as: UInt8.self, repeating: 3)
      }
    }
    return result
  }

  private func phase(_ value: UInt32, remainingMs: UInt32 = 42_000) -> SealSpendPhaseResult {
    SealSpendPhaseResult(status: 0, phase: value, remaining_ms: remainingMs)
  }

  private func token(_ seed: UInt8 = 9) -> SealNativeToken {
    var value = SealNativeToken()
    _ = withUnsafeMutableBytes(of: &value) {
      $0.initializeMemory(as: UInt8.self, repeating: seed)
    }
    return value
  }

  func testBindingRequiresAllSevenExactFieldsAndErasesSource() {
    var native = SealSpendBinding()
    withUnsafeMutableBytes(of: &native) { bytes in
      for index in bytes.indices { bytes[index] = UInt8(index / 32 + 1) }
    }
    let owner = IOSSharedSpendBinding(taking: &native)
    XCTAssertTrue(withUnsafeBytes(of: native) { $0.allSatisfy { $0 == 0 } })
    let exact = owner.dictionary()!
    XCTAssertEqual(Set(exact.keys), Set(IOSSharedSpendBinding.fieldNames))
    XCTAssertTrue(owner.matches(exact))
    var missing = exact; missing.removeValue(forKey: "shieldedSighash")
    XCTAssertFalse(owner.matches(missing))
    var extra = exact; extra["approved"] = "true"
    XCTAssertFalse(owner.matches(extra))
  }

  func testRequestParsersRequireExactDisplayOwnershipShapes() {
    let id = String(repeating: "a", count: 64)
    let displayId = String(repeating: "b", count: 64)
    XCTAssertEqual(
      IOSSharedSpendRequest.frame([
        "version": 1, "id": id, "displayId": displayId, "index": 0,
      ])?.displayId,
      displayId
    )
    XCTAssertNil(IOSSharedSpendRequest.frame(["version": 1, "id": id, "index": 0]))
    XCTAssertNil(IOSSharedSpendRequest.frame([
      "version": 1, "id": id, "displayId": id.uppercased(), "index": 0,
    ]))
    XCTAssertNil(IOSSharedSpendRequest.frame([
      "version": 1, "id": id, "displayId": displayId, "index": 0, "extra": true,
    ]))

    XCTAssertNil(IOSSharedSpendRequest.concealed(["version": 1, "id": id]))
    XCTAssertNil(IOSSharedSpendRequest.concealed([
      "version": 1, "id": id, "displayId": "short",
    ]))
    XCTAssertEqual(
      IOSSharedSpendRequest.concealed([
        "version": 1, "id": id, "displayId": displayId,
      ])?.displayId,
      displayId
    )
    XCTAssertNotNil(IOSSharedSpendRequest.concealed([
      "version": 1, "id": id, "displayId": NSNull(),
    ]))
    XCTAssertNil(IOSSharedSpendRequest.concealed([
      "version": 1, "id": id, "displayId": NSNull(), "extra": true,
    ]))
  }

  func testReviewParserBindsSchemaTwoToNativeFacts() {
    let acceptedBinding = binding()
    let accepted = reviewBytes(acceptedBinding).withUnsafeBytes {
      IOSSharedSpendReview(
        bytes: UnsafeBufferPointer(start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count),
        binding: acceptedBinding
      )
    }
    XCTAssertEqual(accepted?.review["schema_version"] as? Int, 2)
    XCTAssertEqual(Set(accepted!.channelResult()!.keys), ["review", "binding"])

    let unknownBinding = binding(seed: 7)
    let unknown = reviewBytes(unknownBinding) { $0["approved"] = true }.withUnsafeBytes {
      IOSSharedSpendReview(
        bytes: UnsafeBufferPointer(start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count),
        binding: unknownBinding
      )
    }
    XCTAssertNil(unknown)

    let mismatchBinding = binding(seed: 12)
    let mismatch = reviewBytes(mismatchBinding) { $0["review_hash"] = String(repeating: "0", count: 64) }.withUnsafeBytes {
      IOSSharedSpendReview(
        bytes: UnsafeBufferPointer(start: $0.bindMemory(to: UInt8.self).baseAddress, count: $0.count),
        binding: mismatchBinding
      )
    }
    XCTAssertNil(mismatch)
  }

  func testResponseParserRetainsOnlyBoundedIndividualMatrices() {
    let owner = binding()
    let parsed = frames(owner)!
    XCTAssertEqual(parsed.count, 1)
    XCTAssertEqual(parsed.frame(at: 0)?.size, 21)
    XCTAssertEqual(parsed.frame(at: 0)?.string(), String(repeating: "01", count: 220) + "0")
    XCTAssertNil(parsed.frame(at: 1))

    let invalid = binding(seed: 9)
    XCTAssertNil(frames(invalid) { $0["frames"] = [["size": 21, "modules": "010"]] })
    let unknown = binding(seed: 10)
    XCTAssertNil(frames(unknown) { $0["canonicalResponse"] = "00" })
  }

  func testPrivacyCoverAllowsLivePhasesAndWaitsForRetirementDrainAndConcealment() {
    onMain {
      let gate = IOSVaultStorageGate()
      var foreground = true
      var nativePhase: UInt32 = 1
      var reviewCallback: ((Result<IOSSharedSpendReview, IOSVaultFailure>) -> Void)?
      var finishCallback: ((Result<(SealNativeToken, IOSSharedSpendCanonicalResponse), IOSVaultFailure>) -> Void)?
      var renderCallback: ((Result<IOSSharedSpendFrames, IOSVaultFailure>) -> Void)?
      var cleanupCallback: ((Result<Void, IOSVaultFailure>) -> Void)?
      let coordinator = IOSSharedSpendCoordinator(
        inspectPhase: { _ in self.phase(nativePhase) }, foreground: { foreground },
        review: { _, _, _, completion in reviewCallback = completion },
        finish: { _, _, _, completion in finishCallback = completion },
        render: { _, _, _, _, _, completion in renderCallback = completion },
        cancelProtected: { cleanupCallback = $0 },
        abortHandle: { _ in 0 }, abortLease: { _ in 0 }, clearCamera: { _ in },
        makeDisplayId: { String(repeating: "d", count: 64) }, event: { _ in }
      )
      XCTAssertFalse(coordinator.requiresPrivacyCover)
      let id = String(repeating: "a", count: 64)
      let owner = try! gate.reserveOwner()
      let adopted = try! coordinator.adopt(id: id, begin: scan(), storageOwner: owner).get()
      XCTAssertTrue(coordinator.hasOwner)
      XCTAssertFalse(coordinator.requiresPrivacyCover, "Scanning is a live phase")
      nativePhase = 2
      _ = coordinator.acceptFrame(scan(), handle: adopted.handle)
      XCTAssertFalse(coordinator.requiresPrivacyCover, "Waiting for camera stop is a live phase")
      nativePhase = 3
      XCTAssertTrue(coordinator.cameraStopped(handle: adopted.handle, nativeStatus: 0) { true })
      XCTAssertFalse(coordinator.requiresPrivacyCover, "Waiting for hidden acknowledgement is a live phase")
      var reviewed = false
      coordinator.acknowledgeHidden(id: id) { reviewed = (try? $0.get()) != nil }
      XCTAssertNotNil(reviewCallback)
      XCTAssertFalse(reviewed)
      // The protected-read owner survives temporary OS prompt inactivity.
      // SceneDelegate, rather than the live owner, supplies the inactive cover.
      foreground = false
      XCTAssertTrue(owner.isCurrent)
      XCTAssertFalse(coordinator.requiresPrivacyCover)
      foreground = true
      let acceptedBinding = binding()
      nativePhase = 5
      reviewCallback?(.success(review(acceptedBinding)))
      XCTAssertTrue(reviewed)
      XCTAssertFalse(coordinator.requiresPrivacyCover, "Review must be visible after authentication")
      var response: [String: Any]?
      coordinator.finish(id: id, binding: acceptedBinding.dictionary()!) { response = try? $0.get() }
      XCTAssertNotNil(finishCallback)
      foreground = false
      XCTAssertTrue(owner.isCurrent)
      XCTAssertFalse(coordinator.requiresPrivacyCover, "Signing authentication preserves the same owner")
      foreground = true
      nativePhase = 8
      finishCallback?(.success((token(), IOSSharedSpendCanonicalResponse(
        SealNativeFinishResult(status: 0, response: SealMobileBuffer(data: nil, len: 0))
      ))))
      XCTAssertNotNil(renderCallback)
      XCTAssertFalse(coordinator.requiresPrivacyCover)
      renderCallback?(.success(frames(acceptedBinding)!))
      XCTAssertEqual(response?["phase"] as? String, "response")
      XCTAssertFalse(coordinator.requiresPrivacyCover, "Response must be visible after authentication")
      XCTAssertTrue(coordinator.cancel(id: id))
      XCTAssertTrue(coordinator.requiresPrivacyCover, "Retiring owner remains covered during cleanup")
      cleanupCallback?(.success(()))
      XCTAssertTrue(coordinator.requiresPrivacyCover, "Drained owner remains covered until concealment")
      XCTAssertTrue(owner.isCurrent)
      var concealed = false
      coordinator.acknowledgeConcealed(id: id, displayId: response?["displayId"] as? String) {
        concealed = (try? $0.get()) == true
      }
      XCTAssertTrue(concealed)
      XCTAssertFalse(owner.isCurrent)
      XCTAssertFalse(coordinator.hasOwner)
      XCTAssertFalse(coordinator.requiresPrivacyCover)
    }
  }

  func testPrivacyCoverPersistsAfterProtectedOrNativeCleanupFailure() {
    onMain {
      for protectedFailure in [false, true] {
        let gate = IOSVaultStorageGate()
        let coordinator = IOSSharedSpendCoordinator(
          inspectPhase: { _ in self.phase(1) }, foreground: { true },
          review: { _, _, _, _ in XCTFail("No protected review is requested") },
          finish: { _, _, _, _ in XCTFail("No signature is requested") },
          render: { _, _, _, _, _, _ in XCTFail("No response is rendered") },
          cancelProtected: { $0(protectedFailure ? .failure(.storage) : .success(())) },
          abortHandle: { _ in protectedFailure ? 0 : 1 }, abortLease: { _ in 0 },
          clearCamera: { _ in }, event: { _ in }
        )
        let id = String(repeating: "a", count: 64)
        _ = try! coordinator.adopt(id: id, begin: scan(), storageOwner: try! gate.reserveOwner()).get()
        XCTAssertFalse(coordinator.requiresPrivacyCover)
        coordinator.interrupt()
        XCTAssertTrue(coordinator.requiresPrivacyCover)
        var failure: IOSVaultFailure?
        coordinator.acknowledgeConcealed(id: id, displayId: nil) { failure = $0.failure }
        XCTAssertEqual(failure, .storage)
        XCTAssertFalse(coordinator.hasOwner)
        XCTAssertTrue(coordinator.hasCleanupFault)
        XCTAssertTrue(gate.hasCleanupFault)
        XCTAssertTrue(coordinator.requiresPrivacyCover, "Concealment cannot clear a cleanup fault")
      }
    }
  }

  func testCoordinatorRequiresCameraStopAndHiddenAckBeforeReview() {
    onMain {
    var time: TimeInterval = 10
    let gate = IOSVaultStorageGate()
    var reviewed = 0
    var events: [[String: Any]] = []
    var nativePhase: UInt32 = 1
    let coordinator = IOSSharedSpendCoordinator(
      now: { time }, inspectPhase: { _ in self.phase(nativePhase) }, foreground: { true },
      review: { _, _, _, completion in
        reviewed += 1
        nativePhase = 5
        completion(.success(self.review(self.binding())))
      },
      finish: { _, _, _, _ in XCTFail("finish is outside this test") },
      render: { _, _, _, _, _, completion in completion(.failure(.native)) },
      abortHandle: { _ in 0 }, abortLease: { _ in 0 }, clearCamera: { _ in },
      event: { events.append($0) }
    )
    let owner = try! gate.reserveOwner()
    let started = coordinator.adopt(id: String(repeating: "a", count: 64), begin: scan(), storageOwner: owner)
    guard case .success(let accepted) = started else { return XCTFail("start failed") }
    let handle = accepted.handle
    XCTAssertEqual(accepted.remainingMs, 42_000)
    var rejected = false
    coordinator.acknowledgeHidden(id: String(repeating: "a", count: 64)) {
      if case .failure(.busy) = $0 { rejected = true }
    }
    XCTAssertTrue(rejected)
    XCTAssertEqual(reviewed, 0)
    nativePhase = 2
    let terminal = coordinator.acceptFrame(scan(), handle: handle)
    XCTAssertEqual(terminal?["status"] as? String, "sharedSpendAccepted")
    nativePhase = 3
    XCTAssertTrue(coordinator.cameraStopped(handle: handle, nativeStatus: 0) { true })
    var completed = false
    coordinator.acknowledgeHidden(id: String(repeating: "a", count: 64)) {
      completed = (try? $0.get()) != nil
    }
    XCTAssertTrue(completed)
    XCTAssertEqual(reviewed, 1)
    XCTAssertEqual(events.last?["phase"] as? String, "review")
    time += 1
    }
  }

  func testCoordinatorFinishesWithOneFrameAtATimeAndStaleAckCannotCloseReplacement() {
    onMain {
    let gate = IOSVaultStorageGate()
    var events: [[String: Any]] = []
    var concealed: [String] = []
    var expectedBinding: IOSSharedSpendBinding?
    var nativePhase: UInt32 = 1
    let coordinator = IOSSharedSpendCoordinator(
      inspectPhase: { _ in self.phase(nativePhase) }, foreground: { true },
      review: { _, _, _, completion in
        let binding = self.binding()
        expectedBinding = binding
        nativePhase = 5
        completion(.success(self.review(binding)))
      },
      finish: { binding, _, _, completion in
        var lease = SealNativeToken()
        _ = withUnsafeMutableBytes(of: &lease) { $0.initializeMemory(as: UInt8.self, repeating: 9) }
        nativePhase = 8
        completion(.success((lease, IOSSharedSpendCanonicalResponse(
          SealNativeFinishResult(status: 0, response: SealMobileBuffer(data: nil, len: 0))
        ))))
      },
      render: { _, _, binding, _, _, completion in completion(.success(self.frames(binding)!)) },
      abortHandle: { _ in 0 }, abortLease: { _ in 0 }, clearCamera: { _ in },
      makeDisplayId: { String(repeating: "d", count: 64) },
      concealDisplay: { concealed.append($0) },
      event: { events.append($0) }
    )
    let firstId = String(repeating: "b", count: 64)
    let first = coordinator.adopt(id: firstId, begin: scan(), storageOwner: try! gate.reserveOwner())
    guard case .success(let accepted) = first else { return XCTFail("start failed") }
    let handle = accepted.handle
    nativePhase = 2
    _ = coordinator.acceptFrame(scan(), handle: handle)
    nativePhase = 3
    XCTAssertTrue(coordinator.cameraStopped(handle: handle, nativeStatus: 0) { true })
    coordinator.acknowledgeHidden(id: firstId) { _ = try? $0.get() }
    var response: [String: Any]?
    coordinator.finish(id: firstId, binding: expectedBinding!.dictionary()!) {
      response = try? $0.get()
    }
    XCTAssertEqual(response?["phase"] as? String, "response")
    let displayId = response?["displayId"] as! String
    XCTAssertEqual(displayId, String(repeating: "d", count: 64))
    XCTAssertNotEqual(displayId, firstId)
    let frame = try! coordinator.frame(id: firstId, displayId: displayId, index: 0).get()
    XCTAssertEqual(frame["displayId"] as? String, displayId)
    XCTAssertEqual((frame["modules"] as? String)?.count, 441)
    XCTAssertNil(try? coordinator.frame(id: firstId, displayId: firstId, index: 0).get())
    XCTAssertNil(try? coordinator.frame(id: firstId, displayId: displayId, index: 1).get())
    var mismatched = false
    XCTAssertFalse(coordinator.acknowledgeConcealed(id: firstId, displayId: nil) {
      if case .failure(.cancelled) = $0 { mismatched = true }
    })
    XCTAssertTrue(mismatched)
    var closed = false
    XCTAssertTrue(coordinator.acknowledgeConcealed(id: firstId, displayId: displayId) {
      closed = (try? $0.get()) == true
    })
    XCTAssertTrue(closed)
    XCTAssertEqual(concealed, [displayId])

    let secondId = String(repeating: "c", count: 64)
    nativePhase = 1
    XCTAssertNotNil(try? coordinator.adopt(id: secondId, begin: scan(seed: 2), storageOwner: try! gate.reserveOwner()).get())
    var stale: Bool?
    coordinator.acknowledgeConcealed(id: firstId, displayId: displayId) { stale = try? $0.get() }
    XCTAssertEqual(stale, false)
    XCTAssertEqual(concealed, [displayId])
    XCTAssertTrue(coordinator.cancel(id: secondId))
    coordinator.acknowledgeConcealed(id: secondId, displayId: nil) { _ = try? $0.get() }
    let revoked = events.filter { $0["phase"] as? String == "revoked" }
    XCTAssertEqual(revoked.count, 2)
    XCTAssertTrue(revoked.allSatisfy { ($0["result"] as? [String: Any])?.isEmpty == true })
    }
  }

  func testCoordinatorSeparatesOperationalErrorFromEmptyRevocation() {
    onMain {
      let gate = IOSVaultStorageGate()
      var snapshot = phase(1)
      var events: [[String: Any]] = []
      let coordinator = IOSSharedSpendCoordinator(
        inspectPhase: { _ in snapshot }, foreground: { true },
        review: { _, _, _, _ in XCTFail("review is outside this test") },
        finish: { _, _, _, _ in XCTFail("finish is outside this test") },
        render: { _, _, _, _, _, _ in XCTFail("render is outside this test") },
        abortHandle: { _ in 0 }, abortLease: { _ in 0 }, clearCamera: { _ in },
        event: { events.append($0) }
      )
      let id = String(repeating: "d", count: 64)
      let adopted = try! coordinator.adopt(
        id: id, begin: scan(), storageOwner: try! gate.reserveOwner()
      ).get()
      snapshot = SealSpendPhaseResult(status: 5, phase: 0, remaining_ms: 0)
      XCTAssertNil(coordinator.acceptFrame(scan(status: 4), handle: adopted.handle))
      XCTAssertEqual(events.last?["phase"] as? String, "error")
      XCTAssertEqual((events.last?["result"] as? [String: Any])?["code"] as? String, "expired")
      XCTAssertFalse(events.contains { $0["phase"] as? String == "revoked" })
      coordinator.acknowledgeConcealed(id: id, displayId: nil) { _ = try? $0.get() }
    }
  }

  func testCoordinatorTypesOnlyCanonicalResourceLimitAndRecoversAfterCleanup() {
    onMain {
      let gate = IOSVaultStorageGate()
      var events: [[String: Any]] = []
      var cleared: [String] = []
      var aborts = 0
      let coordinator = IOSSharedSpendCoordinator(
        inspectPhase: { _ in self.phase(1) }, foreground: { true },
        review: { _, _, _, _ in XCTFail("resource intake must not read protected review") },
        finish: { _, _, _, _ in XCTFail("resource intake must not sign") },
        render: { _, _, _, _, _, _ in XCTFail("resource intake must not render") },
        abortHandle: { _ in aborts += 1; return 0 }, abortLease: { _ in 0 },
        clearCamera: { cleared.append($0) }, event: { events.append($0) }
      )

      let firstId = String(repeating: "a", count: 64)
      let first = try! coordinator.adopt(
        id: firstId, begin: scan(), storageOwner: try! gate.reserveOwner()
      ).get()
      XCTAssertNil(coordinator.acceptFrame(resourceLimitScan(), handle: first.handle))
      XCTAssertEqual((events.last?["result"] as? [String: Any])?["code"] as? String, "resource_limit")
      var firstClosed = false
      XCTAssertTrue(coordinator.acknowledgeConcealed(id: firstId, displayId: nil) {
        firstClosed = (try? $0.get()) == true
      })
      XCTAssertTrue(firstClosed)
      XCTAssertFalse(coordinator.hasOwner)

      let secondId = String(repeating: "b", count: 64)
      let second = try! coordinator.adopt(
        id: secondId, begin: scan(seed: 2), storageOwner: try! gate.reserveOwner()
      ).get()
      XCTAssertNotEqual(first.handle, second.handle)
      XCTAssertNil(coordinator.acceptFrame(resourceLimitScan(malformed: true), handle: second.handle))
      XCTAssertEqual((events.last?["result"] as? [String: Any])?["code"] as? String, "native")
      XCTAssertTrue(coordinator.acknowledgeConcealed(id: secondId, displayId: nil) { _ = try? $0.get() })
      XCTAssertFalse(coordinator.hasOwner)
      XCTAssertEqual(cleared, [first.handle, second.handle])
      XCTAssertEqual(aborts, 2)
    }
  }

  func testResourceLimitRejectionRequiresExactCurrentScanningOwnerAndRecoversAfterCleanup() {
    onMain {
      let gate = IOSVaultStorageGate()
      var foreground = true
      var nativePhase: UInt32 = 1
      var events: [[String: Any]] = []
      var cleared: [String] = []
      let coordinator = IOSSharedSpendCoordinator(
        inspectPhase: { _ in self.phase(nativePhase) }, foreground: { foreground },
        review: { _, _, _, _ in XCTFail("camera resource rejection must not read review") },
        finish: { _, _, _, _ in XCTFail("camera resource rejection must not sign") },
        render: { _, _, _, _, _, _ in XCTFail("camera resource rejection must not render") },
        abortHandle: { _ in 0 }, abortLease: { _ in 0 },
        clearCamera: { cleared.append($0) }, event: { events.append($0) }
      )
      let firstId = String(repeating: "c", count: 64)
      let first = try! coordinator.adopt(
        id: firstId, begin: scan(), storageOwner: try! gate.reserveOwner()
      ).get()

      nativePhase = 2
      XCTAssertFalse(coordinator.rejectResourceLimit(handle: first.handle))
      nativePhase = 1
      XCTAssertFalse(coordinator.rejectResourceLimit(handle: String(repeating: "f", count: 64)))
      foreground = false
      XCTAssertFalse(coordinator.rejectResourceLimit(handle: first.handle))
      foreground = true
      XCTAssertTrue(coordinator.rejectResourceLimit(handle: first.handle))
      XCTAssertEqual(cleared, [first.handle])
      XCTAssertEqual((events.last?["result"] as? [String: Any])?["code"] as? String, "resource_limit")
      XCTAssertFalse(coordinator.rejectResourceLimit(handle: first.handle))

      var firstClosed = false
      XCTAssertTrue(coordinator.acknowledgeConcealed(id: firstId, displayId: nil) {
        firstClosed = (try? $0.get()) == true
      })
      XCTAssertTrue(firstClosed)
      XCTAssertFalse(coordinator.hasOwner)

      let secondId = String(repeating: "d", count: 64)
      let secondOwner = try! gate.reserveOwner()
      let second = try! coordinator.adopt(
        id: secondId, begin: scan(seed: 2), storageOwner: secondOwner
      ).get()
      XCTAssertNotEqual(first.handle, second.handle)
      secondOwner.close()
      XCTAssertFalse(coordinator.rejectResourceLimit(handle: second.handle))
      XCTAssertTrue(coordinator.cancel(id: secondId))
      XCTAssertTrue(coordinator.acknowledgeConcealed(id: secondId, displayId: nil) { _ = try? $0.get() })
      XCTAssertFalse(coordinator.hasOwner)
    }
  }

  func testCancellationCompletesDelayedReviewOnceAndClosesLateReview() {
    onMain {
      let gate = IOSVaultStorageGate()
      var nativePhase: UInt32 = 1
      var reviewCallback: ((Result<IOSSharedSpendReview, IOSVaultFailure>) -> Void)?
      let coordinator = IOSSharedSpendCoordinator(
        inspectPhase: { _ in self.phase(nativePhase) }, foreground: { true },
        review: { _, _, _, completion in reviewCallback = completion },
        finish: { _, _, _, _ in XCTFail("finish is outside this test") },
        render: { _, _, _, _, _, _ in XCTFail("render is outside this test") },
        abortHandle: { _ in 0 }, abortLease: { _ in 0 }, clearCamera: { _ in },
        event: { _ in }
      )
      let id = String(repeating: "e", count: 64)
      let adopted = try! coordinator.adopt(
        id: id, begin: scan(), storageOwner: try! gate.reserveOwner()
      ).get()
      nativePhase = 2
      _ = coordinator.acceptFrame(scan(), handle: adopted.handle)
      nativePhase = 3
      XCTAssertTrue(coordinator.cameraStopped(handle: adopted.handle, nativeStatus: 0) { true })
      var outcomes: [Result<Void, IOSVaultFailure>] = []
      coordinator.acknowledgeHidden(id: id) { outcomes.append($0) }
      XCTAssertNotNil(reviewCallback)

      XCTAssertTrue(coordinator.cancel(id: id))
      XCTAssertEqual(outcomes.count, 1)
      XCTAssertEqual(outcomes.first?.failure, .cancelled)

      let lateBinding = binding(seed: 21)
      let lateReview = review(lateBinding)
      reviewCallback?(.success(lateReview))
      XCTAssertEqual(outcomes.count, 1)
      XCTAssertNil(lateBinding.dictionary())
      coordinator.acknowledgeConcealed(id: id, displayId: nil) { _ = try? $0.get() }
      XCTAssertFalse(coordinator.hasOwner)
    }
  }

  func testCancellationCompletesDelayedFinishOnceAndAbortsLateLease() {
    onMain {
      let gate = IOSVaultStorageGate()
      var nativePhase: UInt32 = 1
      var acceptedBinding: IOSSharedSpendBinding?
      var finishCallback: ((Result<(SealNativeToken, IOSSharedSpendCanonicalResponse), IOSVaultFailure>) -> Void)?
      var abortedLeases = 0
      let coordinator = IOSSharedSpendCoordinator(
        inspectPhase: { _ in self.phase(nativePhase) }, foreground: { true },
        review: { _, _, _, completion in
          let value = self.binding()
          acceptedBinding = value
          nativePhase = 5
          completion(.success(self.review(value)))
        },
        finish: { _, _, _, completion in finishCallback = completion },
        render: { _, _, _, _, _, _ in XCTFail("render is outside this test") },
        abortHandle: { _ in 0 },
        abortLease: { _ in abortedLeases += 1; return 0 },
        clearCamera: { _ in }, event: { _ in }
      )
      let id = String(repeating: "f", count: 64)
      let adopted = try! coordinator.adopt(
        id: id, begin: scan(), storageOwner: try! gate.reserveOwner()
      ).get()
      nativePhase = 2
      _ = coordinator.acceptFrame(scan(), handle: adopted.handle)
      nativePhase = 3
      XCTAssertTrue(coordinator.cameraStopped(handle: adopted.handle, nativeStatus: 0) { true })
      coordinator.acknowledgeHidden(id: id) { _ = try? $0.get() }
      var outcomes: [Result<[String: Any], IOSVaultFailure>] = []
      coordinator.finish(id: id, binding: acceptedBinding!.dictionary()!) { outcomes.append($0) }
      XCTAssertNotNil(finishCallback)

      XCTAssertTrue(coordinator.cancel(id: id))
      XCTAssertEqual(outcomes.count, 1)
      XCTAssertEqual(outcomes.first?.failure, .cancelled)

      let allocation = seal_vault_dictionary().response
      let response = IOSSharedSpendCanonicalResponse(
        SealNativeFinishResult(status: 0, response: allocation)
      )
      finishCallback?(.success((token(41), response)))
      XCTAssertEqual(outcomes.count, 1)
      XCTAssertEqual(abortedLeases, 1)
      XCTAssertNil(response.withBytes { $0.count })
      coordinator.acknowledgeConcealed(id: id, displayId: nil) { _ = try? $0.get() }
      XCTAssertFalse(coordinator.hasOwner)
    }
  }

  func testCancellationCompletesDelayedRenderOnceAndErasesLateFrames() {
    onMain {
      let gate = IOSVaultStorageGate()
      var nativePhase: UInt32 = 1
      var acceptedBinding: IOSSharedSpendBinding?
      var renderCallback: ((Result<IOSSharedSpendFrames, IOSVaultFailure>) -> Void)?
      var abortedLeases = 0
      let coordinator = IOSSharedSpendCoordinator(
        inspectPhase: { _ in self.phase(nativePhase) }, foreground: { true },
        review: { _, _, _, completion in
          let value = self.binding()
          acceptedBinding = value
          nativePhase = 5
          completion(.success(self.review(value)))
        },
        finish: { _, _, _, completion in
          nativePhase = 8
          completion(.success((self.token(61), IOSSharedSpendCanonicalResponse(
            SealNativeFinishResult(status: 0, response: SealMobileBuffer(data: nil, len: 0))
          ))))
        },
        render: { _, _, _, _, _, completion in renderCallback = completion },
        abortHandle: { _ in 0 },
        abortLease: { _ in abortedLeases += 1; return 0 },
        clearCamera: { _ in }, event: { _ in }
      )
      let id = String(repeating: "1", count: 64)
      let adopted = try! coordinator.adopt(
        id: id, begin: scan(), storageOwner: try! gate.reserveOwner()
      ).get()
      nativePhase = 2
      _ = coordinator.acceptFrame(scan(), handle: adopted.handle)
      nativePhase = 3
      XCTAssertTrue(coordinator.cameraStopped(handle: adopted.handle, nativeStatus: 0) { true })
      coordinator.acknowledgeHidden(id: id) { _ = try? $0.get() }
      var outcomes: [Result<[String: Any], IOSVaultFailure>] = []
      coordinator.finish(id: id, binding: acceptedBinding!.dictionary()!) { outcomes.append($0) }
      XCTAssertNotNil(renderCallback)
      let lateFrames = frames(acceptedBinding!)!

      XCTAssertTrue(coordinator.cancel(id: id))
      XCTAssertEqual(outcomes.count, 1)
      XCTAssertEqual(outcomes.first?.failure, .cancelled)
      XCTAssertEqual(abortedLeases, 1)

      renderCallback?(.success(lateFrames))
      XCTAssertEqual(outcomes.count, 1)
      XCTAssertNil(lateFrames.frame(at: 0)?.string())
      coordinator.acknowledgeConcealed(id: id, displayId: nil) { _ = try? $0.get() }
      XCTAssertFalse(coordinator.hasOwner)
    }
  }
}

private extension Result {
  var failure: Failure? {
    guard case .failure(let failure) = self else { return nil }
    return failure
  }
}
