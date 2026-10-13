import Foundation
import LocalAuthentication
import Security
import XCTest
import UIKit
@testable import Runner

// This test-only Keychain implements no OS authentication guarantee. Its only
// secret is the checked-in public synthetic BIP39 account, never a user vault.
private final class SyntheticVaultKeychain: IOSVaultKeychain {
  private let lock = NSLock()
  private var record: Data?
  private(set) var additionMetadata: [[String: Any]] = []
  private(set) var contexts: [LAContext] = []
  private(set) var creationPolicies: [(noninteractive: Bool, reuse: TimeInterval)] = []
  private(set) var readPolicies: [(reuse: TimeInterval, reason: String)] = []
  var copyFailure: OSStatus?
  var onCopy: (() -> Void)?

  func add(_ query: CFDictionary) -> OSStatus {
    lock.lock()
    defer { lock.unlock() }
    var metadata = query as! [String: Any]
    guard let value = metadata.removeValue(forKey: kSecValueData as String) else {
      return errSecParam
    }
    additionMetadata.append(metadata)
    let context = metadata[kSecUseAuthenticationContext as String] as! LAContext
    creationPolicies.append((context.interactionNotAllowed,
                             context.touchIDAuthenticationAllowableReuseDuration))
    guard record == nil else { return errSecDuplicateItem }
    let data = value as! CFData
    record = Data(bytes: CFDataGetBytePtr(data)!, count: CFDataGetLength(data))
    return errSecSuccess
  }

  func copy(_ query: CFDictionary) -> (OSStatus, CFTypeRef?) {
    let values = query as! [String: Any]
    lock.lock()
    let context = values[kSecUseAuthenticationContext as String] as! LAContext
    contexts.append(context)
    readPolicies.append((context.touchIDAuthenticationAllowableReuseDuration,
                         context.localizedReason))
    let failure = copyFailure
    let snapshot = record
    let hook = onCopy
    lock.unlock()
    hook?()
    if let failure { return (failure, nil) }
    return snapshot.map { (errSecSuccess, $0 as CFData) } ?? (errSecItemNotFound, nil)
  }

  func replaceSyntheticRecord(_ record: Data?) {
    lock.lock()
    self.record = record
    lock.unlock()
  }
}

private final class InventoryKeychain: IOSVaultKeychain {
  var status: OSStatus = errSecSuccess
  var result: CFTypeRef?
  var copies = 0
  var contexts: [LAContext] = []
  func add(_ query: CFDictionary) -> OSStatus { XCTFail("Inventory cannot mutate Keychain"); return errSecParam }
  func copy(_ query: CFDictionary) -> (OSStatus, CFTypeRef?) {
    copies += 1
    let query = query as! [String: Any]
    XCTAssertEqual(query[kSecReturnAttributes as String] as? Bool, true)
    for key in [kSecReturnData, kSecReturnRef, kSecReturnPersistentRef, kSecUseAuthenticationUI] {
      XCTAssertNil(query[key as String])
    }
    XCTAssertEqual(query[kSecMatchLimit as String] as? String, kSecMatchLimitOne as String)
    XCTAssertEqual(query[kSecAttrSynchronizable as String] as? Bool, false)
    let context = query[kSecUseAuthenticationContext as String] as! LAContext
    XCTAssertTrue(context.interactionNotAllowed)
    XCTAssertEqual(context.touchIDAuthenticationAllowableReuseDuration, 0)
    contexts.append(context)
    return (status, result)
  }
}

private final class FaultVaultSessions: IOSVaultNativeSessions {
  var abortStatus: UInt32?
  var resetSucceeds = true
  var resets = 0
  var cancelStatus: UInt32?
  var cancellations = 0
  func begin(_ binding: SealNativeBinding) -> SealNativeLeaseResult { seal_native_begin(binding) }
  func abortDraft(_ token: SealNativeToken) -> UInt32 { abortStatus ?? seal_vault_abort(token) }
  func abortSigning(_ lease: SealNativeToken) -> UInt32 { abortStatus ?? seal_native_abort(lease, 1) }
  func cancelHandle(_ handle: SealNativeToken) -> UInt32 {
    cancellations += 1
    return cancelStatus ?? seal_native_cancel_handle(handle)
  }
  func reset() -> Bool { resets += 1; return resetSucceeds && IOSNativeOwner.reset() }
}

private final class VaultTestClock {
  private let lock = NSLock()
  private var value: TimeInterval = 100
  func now() -> TimeInterval { lock.lock(); defer { lock.unlock() }; return value }
  func set(_ value: TimeInterval) { lock.lock(); self.value = value; lock.unlock() }
}

final class VaultTests: XCTestCase {
  override func setUp() {
    super.setUp()
    _ = nativeJSON(["op": "reset"])
  }

  override func tearDown() {
    _ = nativeJSON(["op": "reset"])
    super.tearDown()
  }

  func testQueuedGenericAdmissionAndResultAreInvalidatedByCustodyTransition() {
    let admission = IOSRustAdmission()
    let queued = admission.ticket()
    XCTAssertEqual(admission.dispatch(queued) { 1 }, 1)
    admission.transition {}
    XCTAssertFalse(admission.isCurrent(queued))
    var called = false
    XCTAssertNil(admission.dispatch(queued) { called = true })
    XCTAssertFalse(called)
    let current = admission.ticket()
    XCTAssertEqual(admission.dispatch(current) { 2 }, 2)
  }

  func testAccountRevealAcceptsOnlyExactVersionAndOpaqueLowercaseIdentity() {
    let id = String(repeating: "a", count: 64)
    XCTAssertEqual(IOSAccountReveal.parse(["version": 1, "id": id]), id)
    let invalid: [[String: Any]] = [
      ["version": true, "id": id], ["version": 1.0, "id": id],
      ["version": 2, "id": id], ["version": 1, "id": id.uppercased()],
      ["version": 1, "id": id + "\n"], ["version": 1, "id": "a"],
      ["version": 1, "id": id, "secret": "forbidden"],
    ]
    for value in invalid { XCTAssertNil(IOSAccountReveal.parse(value)) }
  }

  func testCancelledAccountAcknowledgementJoinsCleanupAndPreservesFailure() {
    let owner = IOSAccountCleanup()
    owner.reserve("first")
    var observed: IOSVaultFailure?
    var callbacks = 0
    XCTAssertFalse(owner.join("stale") { _ in XCTFail("Different id joined cleanup") })
    XCTAssertTrue(owner.join("first") { result in
      callbacks += 1
      if case .failure(let failure) = result { observed = failure }
    })
    XCTAssertEqual(callbacks, 0)
    XCTAssertTrue(owner.isBusy)
    owner.finish("first", .failure(.storage))
    XCTAssertEqual(callbacks, 1)
    XCTAssertEqual(observed, .storage)
    XCTAssertFalse(owner.isBusy)
    owner.reserve("replacement")
    owner.finish("first", .success(()))
    XCTAssertTrue(owner.isBusy)
    XCTAssertFalse(owner.join("first") { _ in XCTFail("Stale id consumed replacement") })
  }

  func testCompletedCleanupWaitsForExactHiddenFrameAcknowledgement() {
    let owner = IOSAccountCleanup()
    owner.reserve("first")
    owner.finish("first", .failure(.storage))
    XCTAssertTrue(owner.isBusy)
    XCTAssertFalse(owner.join("wrong") { _ in XCTFail("Different id acknowledged display") })
    var observed: IOSVaultFailure?
    XCTAssertTrue(owner.join("first") { if case .failure(let failure) = $0 { observed = failure } })
    XCTAssertEqual(observed, .storage)
    XCTAssertFalse(owner.isBusy)
  }

  func testAuthenticationHandoffIsLimitedToProtectedReadAndNeverBackground() {
    let lifetime = IOSVaultLifetime()
    lifetime.didBecomeActive()
    let first = lifetime.reserve()!
    XCTAssertTrue(lifetime.beginProtectedRead(first))
    XCTAssertTrue(lifetime.willResignActive())
    lifetime.endProtectedRead(first)
    XCTAssertTrue(lifetime.isCurrent(first))
    XCTAssertFalse(lifetime.finishIfActive(first))
    // Another interruption after the OS read returned must cancel this intent.
    XCTAssertFalse(lifetime.willResignActive())
    XCTAssertFalse(lifetime.isCurrent(first))
    lifetime.didBecomeActive()
    let second = lifetime.reserve()!
    XCTAssertTrue(lifetime.beginProtectedRead(second))
    XCTAssertTrue(lifetime.willResignActive())
    lifetime.didEnterBackground()
    XCTAssertFalse(lifetime.isCurrent(second))
    lifetime.didBecomeActive()
    let replacement = lifetime.reserve()!
    lifetime.cancel(second)
    XCTAssertTrue(lifetime.isCurrent(replacement))
    XCTAssertTrue(lifetime.finishIfActive(replacement))
  }

  func testStaleOrInactiveCreationCannotReachCommit() {
    let lifetime = IOSVaultLifetime()
    lifetime.didBecomeActive()
    let old = lifetime.reserve()!
    XCTAssertFalse(lifetime.willResignActive())
    var commits = 0
    XCTAssertNil(lifetime.commitIfActive(old) { commits += 1 })
    lifetime.didBecomeActive()
    let current = lifetime.reserve()!
    XCTAssertNil(lifetime.commitIfActive(old) { commits += 1 })
    XCTAssertEqual(lifetime.commitIfActive(current) { commits += 1; return commits }, 1)
  }

  func testCreateExportAndDuplicateCreationPreserveFirstProtectedRecord() {
    let keychain = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    XCTAssertEqual(keychain.additionMetadata.count, 1)
    let metadata = keychain.additionMetadata[0]
    XCTAssertEqual(metadata[kSecAttrSynchronizable as String] as? Bool, false)
    XCTAssertEqual(metadata[kSecUseDataProtectionKeychain as String] as? Bool, true)
    XCTAssertEqual(metadata[kSecAttrService as String] as? String, "com.chainapsis.seal.vault.v1")
    XCTAssertNotNil(metadata[kSecAttrAccessControl as String])
    XCTAssertEqual(metadata[kSecAttrGeneric as String] as? Data, IOSVaultQueries.policyMarker)
    XCTAssertTrue(keychain.creationPolicies[0].noninteractive)
    XCTAssertEqual(keychain.creationPolicies[0].reuse, 0)
    XCTAssertEqual(export(coordinator), fixture("account-export", "cbor"))
    create(coordinator, expected: .alreadyExists)
    XCTAssertEqual(export(coordinator), fixture("account-export", "cbor"))
    XCTAssertEqual(keychain.additionMetadata.count, 2)
    XCTAssertEqual(keychain.contexts.count, 2)
    XCTAssertFalse(keychain.contexts[0] === keychain.contexts[1])
    for policy in keychain.readPolicies {
      XCTAssertEqual(policy.reuse, 0)
      XCTAssertFalse(policy.reason.isEmpty)
    }
    for context in keychain.contexts {
      var error: NSError?
      XCTAssertFalse(context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error))
      XCTAssertEqual(error?.code, LAError.invalidContext.rawValue)
    }
  }

  func testWrongBackupAnswerCannotReachKeychainAndConsumesDraft() {
    let keychain = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain)
    onMain { coordinator.didBecomeActive() }
    let (token, _) = draft()
    let done = expectation(description: "wrong backup ended")
    onMain {
      Data(repeating: 255, count: 6).withUnsafeBytes {
        coordinator.createConfirmedDraft(token: token, answers: $0, deadline: IOSMonotonicClock.now() + 300) { result in
          XCTAssertEqual(result.failure, .native)
          done.fulfill()
        }
      }
    }
    wait(for: [done], timeout: 8)
    XCTAssertEqual(keychain.additionMetadata.count, 0)
    let result = seal_vault_words(token)
    defer { seal_mobile_free(result.response) }
    XCTAssertNotEqual(result.status, 0)
  }

  func testInventoryUsesOnlyNoninteractiveAttributesAndNeverReturnsSecretData() {
    let keychain = InventoryKeychain()
    let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .userPresence, nil)!
    let attributes: [String: Any] = [
      kSecAttrService as String: "com.chainapsis.seal.vault.v1",
      kSecAttrAccount as String: "bip39-english-24-testnet-0",
      kSecAttrSynchronizable as String: false,
      kSecAttrAccessible as String: kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
      kSecAttrAccessControl as String: access,
      kSecAttrGeneric as String: IOSVaultQueries.policyMarker,
    ]
    keychain.result = attributes as CFDictionary
    XCTAssertEqual(IOSVaultInventory.inspect(keychain: keychain), .locked)
    XCTAssertEqual(IOSVaultInventory.locked.wire["profile"] as? String, "ios-keychain-user-presence")
    XCTAssertEqual(Set(IOSVaultInventory.locked.wire.keys), ["version", "state", "profile"])
    for (key, value) in [
      (kSecAttrService as String, "wrong" as Any), (kSecAttrAccount as String, "wrong" as Any),
      (kSecAttrSynchronizable as String, true as Any),
      (kSecAttrAccessible as String, kSecAttrAccessibleAfterFirstUnlock as Any),
      (kSecAttrAccessControl as String, "invalid" as Any), (kSecAttrGeneric as String, Data() as Any),
      (kSecValueData as String, Data([0]) as Any),
    ] {
      var altered = attributes; altered[key] = value
      keychain.result = altered as CFDictionary
      XCTAssertEqual(IOSVaultInventory.inspect(keychain: keychain), .inconsistent)
    }
    for key in attributes.keys {
      var altered = attributes; altered.removeValue(forKey: key)
      keychain.result = altered as CFDictionary
      XCTAssertEqual(IOSVaultInventory.inspect(keychain: keychain), .inconsistent)
    }
    keychain.result = Data([0]) as CFData
    XCTAssertEqual(IOSVaultInventory.inspect(keychain: keychain), .inconsistent)
    XCTAssertEqual(keychain.copies, 15)
    for context in keychain.contexts {
      var error: NSError?
      XCTAssertFalse(context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error))
      XCTAssertEqual(error?.code, LAError.invalidContext.rawValue)
    }
  }

  func testFailedInventoryNeverTreatsAuthenticationOrStorageFailureAsAnEmptyVault() {
    let keychain = InventoryKeychain()
    for (status, expected) in [
      (errSecItemNotFound, IOSVaultInventory.empty), (errSecDecode, .corrupt),
      (errSecInteractionNotAllowed, .unavailable), (errSecNotAvailable, .unavailable),
      (errSecAuthFailed, .unavailable), (errSecMissingEntitlement, .unavailable),
      (errSecParam, .unavailable), (errSecUserCanceled, .unavailable),
    ] {
      keychain.status = status
      XCTAssertEqual(IOSVaultInventory.inspect(keychain: keychain), expected)
    }
    XCTAssertEqual(keychain.copies, 8)
    XCTAssertEqual(Set(IOSVaultInventory.empty.wire.keys), ["version", "state"])
  }

  func testBackgroundAfterConfirmationCannotCommitLateMaterial() {
    let keychain = SyntheticVaultKeychain()
    let derived = expectation(description: "confirmed before commit")
    let resume = DispatchSemaphore(value: 0)
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, beforeCreateCommit: {
      derived.fulfill()
      _ = resume.wait(timeout: .now() + 8)
    })
    onMain { coordinator.didBecomeActive() }
    let (token, answers) = draft()
    var callbacks = 0
    onMain {
      answers.withUnsafeBytes {
        coordinator.createConfirmedDraft(token: token, answers: $0, deadline: IOSMonotonicClock.now() + 300) { result in
          XCTAssertEqual(result.failure, .cancelled)
          callbacks += 1
        }
      }
    }
    wait(for: [derived], timeout: 8)
    onMain { coordinator.didEnterBackground() }
    onMain { coordinator.didBecomeActive() }
    resume.signal()
    awaitCleanup(coordinator)
    // This subsequent worker result is queued after the old commit callback,
    // so awaiting it also drains that callback before the no-add assertion.
    XCTAssertNil(export(coordinator, expected: .missing))
    XCTAssertEqual(callbacks, 1)
    XCTAssertEqual(keychain.additionMetadata.count, 0)
  }

  func testDeniedMissingAndCorruptItemsFailWithoutDisclosure() {
    let keychain = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain)
    onMain { coordinator.didBecomeActive() }
    XCTAssertNil(export(coordinator, expected: .missing))
    create(coordinator)
    for (status, failure): (OSStatus, IOSVaultFailure) in [
      (errSecUserCanceled, .cancelled), (errSecAuthFailed, .denied),
      (errSecInteractionNotAllowed, .unavailable), (errSecDecode, .corrupt),
    ] {
      keychain.copyFailure = status
      XCTAssertNil(export(coordinator, expected: failure))
    }
    keychain.copyFailure = nil
    for length in [0, 79, 80, 81, 4096] {
      keychain.replaceSyntheticRecord(Data(repeating: 255, count: length))
      XCTAssertNil(export(coordinator, expected: .corrupt))
    }
  }

  func testProtectedReadHandoffWithholdsResultUntilActive() {
    let keychain = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let reading = expectation(description: "OS copy pending")
    let readReturned = expectation(description: "OS copy returned")
    let resume = DispatchSemaphore(value: 0)
    keychain.onCopy = {
      reading.fulfill()
      _ = resume.wait(timeout: .now() + 8)
      DispatchQueue.main.async { readReturned.fulfill() }
    }
    var exports = 0
    let done = expectation(description: "delivered when active")
    onMain {
      coordinator.exportAccount { result in
        XCTAssertEqual((try? result.get())?.withBytes { Data(buffer: $0) }, self.fixture("account-export", "cbor"))
        exports += 1
        done.fulfill()
      }
    }
    wait(for: [reading], timeout: 8)
    onMain { XCTAssertTrue(coordinator.willResignActive()) }
    resume.signal()
    wait(for: [readReturned], timeout: 8)
    XCTAssertEqual(exports, 0)
    onMain { coordinator.didBecomeActive() }
    wait(for: [done], timeout: 8)
    XCTAssertEqual(exports, 1)
    XCTAssertTrue(coordinator.isBusy)
    discard(coordinator)
    XCTAssertFalse(coordinator.isBusy)
  }

  func testBackgroundCancelsCopyAndLateCallbackPreservesReplacement() {
    let keychain = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let reading = expectation(description: "first copy pending")
    let resume = DispatchSemaphore(value: 0)
    keychain.onCopy = {
      reading.fulfill()
      _ = resume.wait(timeout: .now() + 8)
    }
    var cancelled = 0
    onMain {
      coordinator.exportAccount { result in
        XCTAssertEqual(result.failure, .cancelled)
        cancelled += 1
      }
    }
    wait(for: [reading], timeout: 8)
    onMain {
      coordinator.didEnterBackground()
      coordinator.didBecomeActive()
    }
    keychain.onCopy = nil
    resume.signal()
    awaitCleanup(coordinator)
    XCTAssertEqual(export(coordinator), fixture("account-export", "cbor"))
    XCTAssertEqual(cancelled, 1)
  }

  func testActualNativeSigningRetainsResponseUntilExplicitDiscard() {
    let keychain = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let binding = reviewedBinding()
    let done = expectation(description: "actual Rust signing")
    var response: IOSVaultDisplayBuffer?
    onMain {
      coordinator.finishSigning(binding: binding) { result in
        XCTAssertNil(result.failure)
        response = try? result.get()
        done.fulfill()
      }
    }
    wait(for: [done], timeout: 8)
    XCTAssertTrue(coordinator.isBusy)
    XCTAssertEqual(nativeJSON(["op": "open", "account": fixture("account-export", "cbor").hex,
                               "request": fixture("request", "cbor").hex])["error"] as? String,
                   "session_pending")
    let attachment = XCTAttachment(data: response!.withBytes { Data(buffer: $0) }!, uniformTypeIdentifier: "public.data")
    attachment.name = "native-vault-signing-response.cbor"
    attachment.lifetime = .keepAlways
    add(attachment)
    discard(coordinator)
    XCTAssertNil(response!.withBytes { $0.count })
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertEqual(nativeJSON(["op": "open", "account": fixture("account-export", "cbor").hex,
                               "request": fixture("request", "cbor").hex])["ok"] as? Bool, true)
  }

  func testNativeRecoveryControlsRestoreExportAndSignTheOriginalRequest() throws {
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain())
    let done = expectation(description: "native restore controls protect the fixture")
    let shown = expectation(description: "native recovery presented")
    var ui: NativeRecoveryTestUI?
    var failure: Error?
    onMain {
      coordinator.didBecomeActive()
      let controller = IOSRecoveryViewController(testMode: .restore,
        committer: IOSRecoveryVaultCommitter(coordinator: coordinator), capture: { .safe }) { result in
          XCTAssertNil(result.failure); done.fulfill()
        }
      do {
        ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
      } catch { failure = error; controller.close() }
    }
    defer { onMain { ui?.hide() } }
    if let failure { throw failure }
    wait(for: [shown], timeout: 8)
    onMain {
      do {
        let restore = XCTAttachment(data: ui!.capture(), uniformTypeIdentifier: "public.png")
        restore.name = "native-recovery-restore.png"; restore.lifetime = .keepAlways; add(restore)
        try ui!.restoreAndConfirm()
        let confirm = XCTAttachment(data: ui!.capture(), uniformTypeIdentifier: "public.png")
        confirm.name = "native-recovery-confirm.png"; confirm.lifetime = .keepAlways; add(confirm)
        try ui!.click("Protect vault")
      } catch { failure = error; ui?.controller.close() }
    }
    if let failure { throw failure }
    wait(for: [done], timeout: 8)
    XCTAssertEqual(export(coordinator), fixture("account-export", "cbor"))
    let signed = expectation(description: "restored native vault signs original PCZT")
    var handle: IOSVaultDisplayBuffer?
    onMain { coordinator.finishSigning(binding: reviewedBinding()) { result in
      XCTAssertNil(result.failure); handle = try? result.get(); signed.fulfill()
    } }
    wait(for: [signed], timeout: 8)
    let response = try XCTUnwrap(handle?.withBytes { Data(buffer: $0) })
    let attachment = XCTAttachment(data: response, uniformTypeIdentifier: "public.data")
    attachment.name = "native-recovery-signing-response.cbor"; attachment.lifetime = .keepAlways; add(attachment)
    discard(coordinator)
    XCTAssertNil(handle?.withBytes { $0.count })
  }

  func testOriginalDeadlineGatesReadAndCommitWithoutRunningTheUITimer() {
    let clock = VaultTestClock()
    let lifetime = IOSVaultLifetime(now: clock.now)
    lifetime.didBecomeActive()
    let ticket = lifetime.reserve(deadline: 100.1)!
    clock.set(100.1)
    XCTAssertEqual(lifetime.currentFailure(ticket), .expired)
    XCTAssertFalse(lifetime.beginProtectedRead(ticket))
    XCTAssertNil(lifetime.commitIfActive(ticket) { XCTFail("Expired material must not persist") })
    XCTAssertFalse(lifetime.finishIfActive(ticket))
    lifetime.cancel(ticket)
    XCTAssertNil(lifetime.reserve(deadline: 100.1))
  }

  func testConfirmationCannotPersistAfterOriginalRecoveryDeadline() {
    let keychain = SyntheticVaultKeychain()
    let clock = VaultTestClock()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, now: clock.now,
                                          beforeCreateCommit: { clock.set(100.2) })
    onMain { coordinator.didBecomeActive() }
    let (token, answers) = draft()
    let done = expectation(description: "original recovery deadline preserved")
    onMain {
      answers.withUnsafeBytes { bytes in
        XCTAssertTrue(coordinator.createConfirmedDraft(token: token, answers: bytes, deadline: 100.1) { result in
          XCTAssertEqual(result.failure, .expired)
          done.fulfill()
        })
      }
    }
    wait(for: [done], timeout: 8)
    XCTAssertTrue(keychain.additionMetadata.isEmpty)
    XCTAssertFalse(coordinator.isBusy)
  }

  func testCancelDuringConfirmationWaitsForCleanupAndBlocksReplacement() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    sessions.abortStatus = 9
    sessions.resetSucceeds = false
    let derived = expectation(description: "worker derivation complete")
    let release = DispatchSemaphore(value: 0)
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, sessions: sessions,
      beforeCreateCommit: { derived.fulfill(); _ = release.wait(timeout: .now() + 8) })
    onMain { coordinator.didBecomeActive() }
    let (token, answers) = draft()
    var callbacks = 0
    let cancelled = expectation(description: "terminal storage failure")
    onMain {
      answers.withUnsafeBytes { bytes in
        coordinator.createConfirmedDraft(token: token, answers: bytes, deadline: IOSMonotonicClock.now() + 300) { result in
          XCTAssertEqual(result.failure, .storage)
          callbacks += 1
        }
      }
    }
    wait(for: [derived], timeout: 8)
    let started = IOSMonotonicClock.now()
    onMain {
      coordinator.cancel { result in
        XCTAssertEqual(result.failure, .storage)
        cancelled.fulfill()
      }
      XCTAssertTrue(coordinator.isBusy)
      coordinator.exportAccount { XCTAssertEqual($0.failure, .busy) }
    }
    XCTAssertLessThan(IOSMonotonicClock.now() - started, 1)
    XCTAssertEqual(callbacks, 0)
    release.signal()
    wait(for: [cancelled], timeout: 8)
    onMain {
      XCTAssertTrue(coordinator.hasCleanupFault)
      coordinator.exportAccount { XCTAssertEqual($0.failure, .storage) }
      XCTAssertEqual(callbacks, 1)
    }
    XCTAssertEqual(sessions.resets, 1)
    XCTAssertTrue(keychain.additionMetadata.isEmpty)
    XCTAssertTrue(keychain.contexts.isEmpty)
  }

  func testUnknownAbortRequiresOneVerifiedResetBeforeCleanCancellation() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    sessions.abortStatus = 6
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    let (token, answers) = draft()
    let done = expectation(description: "native cancellation acknowledged")
    onMain {
      answers.withUnsafeBytes { bytes in
        coordinator.createConfirmedDraft(token: token, answers: bytes, deadline: IOSMonotonicClock.now() + 300) { result in
          XCTAssertEqual(result.failure, .cancelled)
          done.fulfill()
        }
      }
      coordinator.cancel()
      XCTAssertTrue(coordinator.isBusy)
    }
    wait(for: [done], timeout: 8)
    XCTAssertEqual(sessions.resets, 1)
    XCTAssertFalse(coordinator.hasCleanupFault)
    create(coordinator)
    XCTAssertEqual(export(coordinator), fixture("account-export", "cbor"))
  }

  func testBackgroundDuringPendingCleanupCannotStartAnUnacknowledgedSecondReset() {
    let sessions = FaultVaultSessions()
    sessions.resetSucceeds = false
    let derived = expectation(description: "confirmation worker paused")
    let release = DispatchSemaphore(value: 0)
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), sessions: sessions,
      beforeCreateCommit: { derived.fulfill(); _ = release.wait(timeout: .now() + 8) })
    onMain { coordinator.didBecomeActive() }
    let (token, answers) = draft()
    let done = expectation(description: "failed cleanup acknowledged once")
    onMain {
      answers.withUnsafeBytes { bytes in
        coordinator.createConfirmedDraft(token: token, answers: bytes, deadline: IOSMonotonicClock.now() + 300) {
          XCTAssertEqual($0.failure, .storage)
          done.fulfill()
        }
      }
    }
    wait(for: [derived], timeout: 8)
    onMain {
      coordinator.cancel()
      XCTAssertEqual(sessions.resets, 1)
      sessions.resetSucceeds = true
      coordinator.didEnterBackground()
      XCTAssertEqual(sessions.resets, 1)
      XCTAssertTrue(coordinator.isBusy)
    }
    release.signal()
    wait(for: [done], timeout: 8)
    XCTAssertTrue(coordinator.hasCleanupFault)
    XCTAssertEqual(sessions.resets, 1)
  }

  func testViewingKeyBackgroundRetirementAlsoClearsAnExistingGenericReview() {
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    _ = reviewedBinding()
    let done = expectation(description: "viewing key delivered")
    onMain { coordinator.exportAccount { result in
      XCTAssertNil(result.failure)
      done.fulfill()
    } }
    wait(for: [done], timeout: 8)
    onMain { coordinator.didEnterBackground() }
    awaitCleanup(coordinator)
    XCTAssertEqual(sessions.resets, 1)
    XCTAssertEqual(nativeJSON(["op": "open", "account": fixture("account-export", "cbor").hex,
      "request": fixture("request", "cbor").hex])["ok"] as? Bool, true)
  }

  func testCompletedInactiveCleanupIsNotRepeatedByBackgroundOrDuplicateCallbacks() {
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let delivered = expectation(description: "account reveal ready")
    onMain { coordinator.exportAccount { _ in delivered.fulfill() } }
    wait(for: [delivered], timeout: 8)
    onMain { XCTAssertFalse(coordinator.willResignActive()) }
    awaitCleanup(coordinator)
    onMain {
      coordinator.didEnterBackground()
      coordinator.didEnterBackground()
      XCTAssertFalse(coordinator.willResignActive())
      XCTAssertEqual(sessions.resets, 1)
      coordinator.didBecomeActive()
      coordinator.didEnterBackground()
      XCTAssertEqual(sessions.resets, 2)
    }
  }

  func testFailedRespondedLeaseCleanupErasesRetainedHandleAndLatchesStorageFault() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let done = expectation(description: "native response owned")
    var handle: IOSVaultDisplayBuffer?
    onMain { coordinator.finishSigning(binding: reviewedBinding()) { result in
      handle = try? result.get()
      done.fulfill()
    } }
    wait(for: [done], timeout: 8)
    XCTAssertNotNil(handle?.withBytes { $0.count })
    sessions.abortStatus = 9
    sessions.resetSucceeds = false
    discard(coordinator, expected: .storage)
    XCTAssertNil(handle?.withBytes { $0.count })
    XCTAssertTrue(coordinator.hasCleanupFault)
    onMain { coordinator.exportAccount { XCTAssertEqual($0.failure, .storage) } }
    XCTAssertEqual(sessions.resets, 1)
  }

  func testBackgroundErasesDeliveredViewingKeyHandleWithoutSecondCompletion() {
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain())
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let done = expectation(description: "viewing-key owner delivered once")
    var handle: IOSVaultDisplayBuffer?
    var callbacks = 0
    onMain { coordinator.exportAccount { result in
      handle = try? result.get()
      callbacks += 1
      done.fulfill()
    } }
    wait(for: [done], timeout: 8)
    onMain {
      coordinator.didEnterBackground()
      XCTAssertNil(handle?.withBytes { $0.count })
    }
    awaitCleanup(coordinator)
    XCTAssertEqual(callbacks, 1)
  }

  func testCustodyAdmissionTicketIncludesTransitionAndRejectsStaleScanAdoption() {
    let admission = IOSRustAdmission()
    let previous = admission.ticket()
    let captured = admission.transitionWithTicket { $0 }
    XCTAssertFalse(admission.isCurrent(previous))
    XCTAssertTrue(admission.isCurrent(captured))
    XCTAssertEqual(admission.dispatch(captured) { 7 }, 7)
    admission.transition {}
    var adopted = false
    XCTAssertNil(admission.dispatch(captured) { adopted = true })
    XCTAssertFalse(adopted)
  }

  func testProtectedScanReturnsOnlyNativeHandleAndPreservesOriginalDeadline() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let clock = VaultTestClock()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, now: clock.now, sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator, deadline: 400)
    let owner = scan(coordinator, deadline: 220)!
    XCTAssertEqual(owner.deadline, 220)
    let handle = owner.copyHandle()!
    XCTAssertEqual(withUnsafeBytes(of: handle.bytes) { $0.count }, 32)
    XCTAssertEqual(seal_native_status(handle), 6)
    XCTAssertEqual(keychain.readPolicies.last?.reuse, 0)
    XCTAssertEqual(keychain.readPolicies.last?.reason, "Authenticate to review a request for this account.")
    XCTAssertEqual(nativeJSON(["op": "scanbegin", "account": fixture("account-export", "cbor").hex])["error"] as? String, "session_pending")
    XCTAssertEqual(seal_vault_create().status, 4)
    XCTAssertTrue(coordinator.isBusy)
    awaitCleanup(coordinator)
    XCTAssertNil(owner.copyHandle())
    XCTAssertEqual(sessions.cancellations, 1)
    XCTAssertEqual(sessions.resets, 0)
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  func testProtectedScanTransfersExactOwnershipWithoutGlobalReset() {
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let owner = scan(coordinator)!
    let handle = owner.copyHandle()!
    onMain { coordinator.transferReviewScan(handle: SealNativeToken()) { XCTAssertEqual($0.failure, .cancelled) } }
    XCTAssertNotNil(owner.copyHandle())
    XCTAssertTrue(coordinator.isBusy)
    let transferred = expectation(description: "protected read drained without reset")
    onMain { coordinator.transferReviewScan(handle: handle) { result in
      XCTAssertNil(result.failure)
      transferred.fulfill()
    } }
    wait(for: [transferred], timeout: 8)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertNil(owner.copyHandle())
    XCTAssertEqual(sessions.cancellations, 0)
    XCTAssertEqual(sessions.resets, 0)
    XCTAssertEqual(nativeJSON(["op": "scanbegin", "account": fixture("account-export", "cbor").hex])["error"] as? String, "session_pending")
    XCTAssertEqual(seal_native_cancel_handle(handle), 0)
    let replacement = scan(coordinator)!
    let nextHandle = replacement.copyHandle()!
    XCTAssertNotEqual(withUnsafeBytes(of: handle.bytes) { Data($0) }, withUnsafeBytes(of: nextHandle.bytes) { Data($0) })
    XCTAssertEqual(seal_native_cancel_handle(handle), 2)
    XCTAssertNotNil(replacement.copyHandle())
    XCTAssertEqual(seal_vault_create().status, 4)
    awaitCleanup(coordinator)
    XCTAssertEqual(sessions.resets, 0)
  }

  func testRejectedProtectedScanPreservesStorageAndAnOccupiedRequest() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    keychain.copyFailure = errSecAuthFailed
    XCTAssertNil(scan(coordinator, expected: .denied))
    keychain.copyFailure = nil
    for length in [0, 79, 80, 81] {
      keychain.replaceSyntheticRecord(Data(repeating: 255, count: length))
      XCTAssertNil(scan(coordinator, expected: .corrupt))
    }
    let (token, answers) = draft()
    let confirmed = answers.withUnsafeBytes { seal_vault_confirm(token, $0.baseAddress, $0.count) }
    defer { seal_mobile_free(confirmed.response) }
    XCTAssertEqual(confirmed.status, 0)
    keychain.replaceSyntheticRecord(Data(bytes: confirmed.response.data!, count: confirmed.response.len))
    let binding = reviewedBinding()
    XCTAssertNil(scan(coordinator, expected: .native))
    let original = seal_native_begin(binding)
    XCTAssertEqual(original.status, 0)
    XCTAssertEqual(seal_native_abort(original.lease, 1), 0)
    XCTAssertEqual(sessions.cancellations, 0)
    XCTAssertEqual(sessions.resets, 0)
    XCTAssertFalse(coordinator.hasCleanupFault)
    let owner = scan(coordinator)!
    XCTAssertNotNil(owner.copyHandle())
    awaitCleanup(coordinator)
  }

  func testBackgroundBeforeScanAdoptionRejectsLateProtectedCopyUntilDrain() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let reading = expectation(description: "protected read pending")
    let resume = DispatchSemaphore(value: 0)
    keychain.onCopy = { reading.fulfill(); _ = resume.wait(timeout: .now() + 8) }
    let cancelled = expectation(description: "late read rejected after drain")
    onMain { coordinator.beginReviewScan(deadline: IOSMonotonicClock.now() + 120) { result in
      XCTAssertEqual(result.failure, .cancelled)
      cancelled.fulfill()
    } }
    wait(for: [reading], timeout: 8)
    onMain {
      coordinator.didEnterBackground()
      coordinator.didBecomeActive()
      coordinator.beginReviewScan(deadline: IOSMonotonicClock.now() + 120) { XCTAssertEqual($0.failure, .busy) }
    }
    keychain.onCopy = nil
    resume.signal()
    wait(for: [cancelled], timeout: 8)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertEqual(sessions.cancellations, 0)
    XCTAssertEqual(sessions.resets, 0)
    let replacement = scan(coordinator)!
    XCTAssertNotNil(replacement.copyHandle())
    awaitCleanup(coordinator)
  }

  func testBackgroundAfterNativeScanAdoptionCancelsExactHandleBeforeReplacement() {
    let sessions = FaultVaultSessions()
    let derived = expectation(description: "native scan adopted before main delivery")
    let resume = DispatchSemaphore(value: 0)
    var first = true
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), sessions: sessions,
      beforeReviewDelivery: {
        if first { first = false; derived.fulfill(); _ = resume.wait(timeout: .now() + 8) }
      })
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let cancelled = expectation(description: "exact late scan cleanup acknowledged")
    onMain { coordinator.beginReviewScan(deadline: IOSMonotonicClock.now() + 120) { result in
      XCTAssertEqual(result.failure, .cancelled)
      cancelled.fulfill()
    } }
    wait(for: [derived], timeout: 8)
    XCTAssertEqual(seal_vault_create().status, 4)
    onMain {
      coordinator.didEnterBackground()
      coordinator.didBecomeActive()
      coordinator.beginReviewScan(deadline: IOSMonotonicClock.now() + 120) { XCTAssertEqual($0.failure, .busy) }
    }
    resume.signal()
    wait(for: [cancelled], timeout: 8)
    XCTAssertEqual(sessions.cancellations, 1)
    XCTAssertEqual(sessions.resets, 0)
    let replacement = scan(coordinator)!
    XCTAssertNotNil(replacement.copyHandle())
    awaitCleanup(coordinator)
  }

  func testScanDeadlineBeforeOrAfterNativeAdoptionDoesNotWaitForTimer() {
    for afterAdoption in [false, true] {
      let keychain = SyntheticVaultKeychain()
      let sessions = FaultVaultSessions()
      let clock = VaultTestClock()
      let coordinator = IOSVaultCoordinator(testKeychain: keychain, now: clock.now, sessions: sessions,
        beforeReviewDelivery: { if afterAdoption { clock.set(220) } })
      onMain { coordinator.didBecomeActive() }
      create(coordinator, deadline: 400)
      if !afterAdoption { keychain.onCopy = { clock.set(220) } }
      XCTAssertNil(scan(coordinator, deadline: 220, expected: .expired))
      XCTAssertEqual(sessions.cancellations, afterAdoption ? 1 : 0)
      XCTAssertEqual(sessions.resets, 0)
      XCTAssertFalse(coordinator.isBusy)
      let draft = seal_vault_create()
      XCTAssertEqual(draft.status, 0)
      XCTAssertEqual(seal_vault_abort(draft.lease), 0)
    }
  }

  func testDeliveredScanCannotTransferAfterOriginalDeadline() {
    let clock = VaultTestClock()
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), now: clock.now, sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator, deadline: 400)
    let owner = scan(coordinator, deadline: 220)!
    let handle = owner.copyHandle()!
    clock.set(220)
    let done = expectation(description: "expired transfer cleans originating handle")
    onMain { coordinator.transferReviewScan(handle: handle) { result in
      XCTAssertEqual(result.failure, .expired)
      done.fulfill()
    } }
    wait(for: [done], timeout: 8)
    XCTAssertNil(owner.copyHandle())
    XCTAssertEqual(sessions.cancellations, 1)
    XCTAssertEqual(sessions.resets, 0)
    XCTAssertFalse(coordinator.isBusy)
  }

  func testUnconfirmedScanCleanupLatchesFaultWithoutResetFallback() {
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let owner = scan(coordinator)!
    let handle = owner.copyHandle()!
    sessions.cancelStatus = 9
    awaitCleanup(coordinator, expected: .storage)
    XCTAssertTrue(coordinator.hasCleanupFault)
    XCTAssertNotNil(owner.copyHandle())
    onMain { coordinator.beginReviewScan(deadline: IOSMonotonicClock.now() + 120) { XCTAssertEqual($0.failure, .storage) } }
    XCTAssertEqual(sessions.resets, 0)
    sessions.cancelStatus = nil
    XCTAssertTrue(owner.close())
    XCTAssertEqual(seal_native_status(handle), 6)
    XCTAssertTrue(coordinator.hasCleanupFault)
  }

  func testInvalidScanResultsNeverResolveCleanupUncertainty() {
    for (status, nonzero) in [(UInt32(0), false), (5, false), (11, false), (1, true), (9, true)] {
      var cancelled = 0
      let owner = IOSVaultScanHandleOwner(deadline: 220) { _ in cancelled += 1; return 0 }
      XCTAssertTrue(owner.beginAdoption())
      var result = SealVaultScanResult()
      result.status = status
      if nonzero { withUnsafeMutableBytes(of: &result.handle.bytes) { $0.initializeMemory(as: UInt8.self, repeating: 7) } }
      XCTAssertEqual(owner.accept(result).failure, .storage)
      XCTAssertNil(owner.copyHandle())
      XCTAssertFalse(owner.close())
      XCTAssertEqual(cancelled, nonzero ? 1 : 0)
      XCTAssertFalse(owner.close())
      XCTAssertEqual(cancelled, nonzero ? 1 : 0)
    }
    for status: UInt32 in [1, 4, 9] {
      let owner = IOSVaultScanHandleOwner(deadline: 220) { _ in XCTFail("Rejected input has no handle to cancel"); return 9 }
      XCTAssertTrue(owner.beginAdoption())
      var result = SealVaultScanResult()
      result.status = status
      XCTAssertEqual(owner.accept(result).failure, status == 1 ? .corrupt : .native)
      XCTAssertTrue(owner.close())
    }
  }

  @discardableResult
  private func scan(_ coordinator: IOSVaultCoordinator, deadline: TimeInterval = IOSMonotonicClock.now() + 120,
                    expected: IOSVaultFailure? = nil) -> IOSVaultScanHandleOwner? {
    let done = expectation(description: "protected local scan prepared")
    var owner: IOSVaultScanHandleOwner?
    onMain { coordinator.beginReviewScan(deadline: deadline) { result in
      XCTAssertEqual(result.failure, expected)
      owner = try? result.get()
      done.fulfill()
    } }
    wait(for: [done], timeout: 8)
    return owner
  }

  private func create(_ coordinator: IOSVaultCoordinator, expected: IOSVaultFailure? = nil,
                      deadline: TimeInterval? = nil) {
    let (token, answers) = draft()
    let done = expectation(description: "confirmed vault stored")
    onMain {
      answers.withUnsafeBytes {
        coordinator.createConfirmedDraft(token: token, answers: $0, deadline: deadline ?? IOSMonotonicClock.now() + 300) { result in
          XCTAssertEqual(result.failure, expected)
          done.fulfill()
        }
      }
    }
    wait(for: [done], timeout: 8)
  }

  @discardableResult
  private func export(
    _ coordinator: IOSVaultCoordinator, expected: IOSVaultFailure? = nil
  ) -> Data? {
    let done = expectation(description: "protected account export")
    var value: Data?
    var handle: IOSVaultDisplayBuffer?
    onMain {
      coordinator.exportAccount { result in
        XCTAssertEqual(result.failure, expected)
        handle = try? result.get()
        value = handle?.withBytes { Data(buffer: $0) }
        done.fulfill()
      }
    }
    wait(for: [done], timeout: 8)
    if let handle {
      discard(coordinator)
      XCTAssertNil(handle.withBytes { $0.count })
    }
    return value
  }

  private func discard(_ coordinator: IOSVaultCoordinator, expected: IOSVaultFailure? = nil) {
    let done = expectation(description: "owned response and native lease released")
    onMain { coordinator.discardResponse { result in
      XCTAssertEqual(result.failure, expected)
      done.fulfill()
    } }
    wait(for: [done], timeout: 8)
  }

  private func awaitCleanup(_ coordinator: IOSVaultCoordinator, expected: IOSVaultFailure? = nil) {
    let done = expectation(description: "native worker cleanup acknowledged")
    onMain { coordinator.cancel { result in
      XCTAssertEqual(result.failure, expected)
      done.fulfill()
    } }
    wait(for: [done], timeout: 8)
  }

  private func draft() -> (SealNativeToken, Data) {
    let words = Data(repeating: 0, count: 47) + Data([102])
    let draft = words.withUnsafeBytes { seal_vault_restore($0.baseAddress, $0.count) }
    XCTAssertEqual(draft.status, 0)
    let challenge = seal_vault_challenge(draft.lease)
    defer { seal_mobile_free(challenge.response) }
    XCTAssertEqual(challenge.status, 0)
    XCTAssertEqual(challenge.response.len, 3)
    let positions = UnsafeBufferPointer(start: challenge.response.data!, count: 3)
    let answers = Data(positions.flatMap { [UInt8(0), $0 == 23 ? UInt8(102) : UInt8(0)] })
    return (draft.lease, answers)
  }

  private func reviewedBinding() -> SealNativeBinding {
    let review = nativeJSON(["op": "open", "account": fixture("account-export", "cbor").hex,
                             "request": fixture("request", "cbor").hex])
    XCTAssertEqual(review["ok"] as? Bool, true)
    var binding = SealNativeBinding()
    func copy<T>(_ key: String, _ value: inout T) {
      let hex = review[key] as! String
      let bytes = stride(from: 0, to: hex.count, by: 2).map { index -> UInt8 in
        let start = hex.index(hex.startIndex, offsetBy: index)
        let end = hex.index(start, offsetBy: 2)
        return UInt8(hex[start..<end], radix: 16)!
      }
      withUnsafeMutableBytes(of: &value) { $0.copyBytes(from: bytes) }
    }
    copy("handle", &binding.handle.bytes)
    copy("requestDigest", &binding.request_digest)
    copy("reviewHash", &binding.review_hash)
    copy("effectHash", &binding.effect_hash)
    return binding
  }

  private func fixture(_ name: String, _ ext: String) -> Data {
    let bundle = Bundle(for: VaultTests.self)
    return try! Data(contentsOf: bundle.url(forResource: name, withExtension: ext)!)
  }

  private func nativeJSON(_ object: [String: Any]) -> [String: Any] {
    let data = try! JSONSerialization.data(withJSONObject: object)
    return data.withUnsafeBytes {
      let response = seal_mobile_call($0.baseAddress, $0.count)
      defer { seal_mobile_free(response) }
      let result = Data(bytes: response.data!, count: response.len)
      return try! JSONSerialization.jsonObject(with: result) as! [String: Any]
    }
  }

  private func onMain(_ action: () -> Void) {
    if Thread.isMainThread { action() } else { DispatchQueue.main.sync(execute: action) }
  }
}

private extension Data {
  var hex: String { map { String(format: "%02x", $0) }.joined() }
}

private extension Result {
  var failure: Failure? {
    if case .failure(let failure) = self { return failure }
    return nil
  }
}
