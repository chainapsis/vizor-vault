#if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
import AVFoundation
import CryptoKit
import Darwin
import Foundation
import Security
import UIKit

private let iosSigningFaultSnapshotCallback: CFNotificationCallback = { _, _, _, _, _ in
  IOSSigningFaultE2E.handleSnapshotRequest()
}

private let iosSigningFaultReleaseCallback: CFNotificationCallback = { _, _, _, _, _ in
  IOSSigningFaultE2E.handleReleaseRequest()
}

private let iosSigningFaultResponseCallback: CFNotificationCallback = { _, _, name, _, _ in
  IOSSigningFaultE2E.handleResponseObservation(name)
}

/// Excluded Simulator-only adapter for the signing fault lane. It exercises the
/// production shared-spend coordinator and native ABI with public frozen input.
/// Keychain invalidation remains unavailable because this adapter never claims
/// to emulate an operating-system custody transition.
enum IOSSigningFaultE2E {
  static let cases = [
    "camera_permission_denied", "review_auth_denied", "sign_auth_denied",
    "background_held_sign_completion", "expired_held_sign_completion",
    "custody_missing_at_sign", "custody_corrupt_at_sign",
    "response_render_rejected", "consumed_lease_replay",
  ]

  private static let argument = "--seal-ios-signing-fault-e2e"
  private static var selected: String? {
    let arguments = ProcessInfo.processInfo.arguments
    guard let index = arguments.firstIndex(of: argument) else { return nil }
    precondition(arguments.filter { $0 == argument }.count == 1 && index + 1 < arguments.count)
    let value = arguments[index + 1]
    precondition(cases.contains(value))
    return value
  }
  static var isEnabled: Bool { selected != nil }

  private static var runId = ""
  private static var nonce = ""
  private static var events: [String] = []
  private static var authenticationEvents: [[String: Any]] = []
  private static var exactUiStrings: [String] = []
  private static var reviewKeyLoadAttempts = 0
  private static var signKeyLoadAttempts = 0
  private static var reviewSeedReadsSucceeded = 0
  private static var signSeedReadsSucceeded = 0
  private static var reviewNativeCalls = 0
  private static var reviewNativeSuccesses = 0
  private static var signNativeCalls = 0
  private static var signNativeSuccesses = 0
  private static var finishResponsesHeld = 0
  private static var finishResponsesReleased = 0
  private static var finishResponsesDiscardedLate = 0
  private static var renderFaultsInjected = 0
  private static var oldCompletionDispatched = 0
  private static var replayStatus: UInt32?
  private static var replayResponseBytes: Int?
  private static var heldPhase: UInt32?
  private static var heldNativeRemainingMs: UInt32?
  private static var heldElapsedMs: Int?
  private static var releasedAfterDeadline = false
  private static var oldCompletionAffectedReplacement: Bool?
  private static var configuredDeadlineMs: Int?
  private static var terminal = "pending"
  private static var permissionDialog = false
  private static var actualCameraAuthorizationStatus: Int?
  private static var inputFramesSha256: String?
  private static var custodyMarkerDeleted = false
  private static var cameraOwners: [String] = []
  private static var activeOwners: Set<String> = []
  private static var primaryOwner: String?
  private static var replacementOwner: String?
  private static var runtimeSnapshots: [[String: Any]] = []
  private static var finishDeliveryObservations: [[String: Any]] = []
  private static var primaryLateFinishDiscarded = false
  private static var replayResponseVisible = false
  private static var replayResponseClosed = false
  private static var runtimeSnapshot: (() -> IOSAppE2ERuntimeSnapshot)?
  private static var start = DispatchTime.now()
  private static var markerDelete: (() -> Bool)?
  private static var releaseObserverInstalled = false
  private static var lifecycleObserver: NSObjectProtocol?
  private static let condition = NSCondition()
  private static var releaseRequested = false
  private static var evidence: URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("seal-ios-signing-fault-\(selected ?? "invalid").json")
  }

  static func prepare(deleteMarker: @escaping () -> Bool) {
    guard let selected else { return }
    precondition(Bundle.main.bundleIdentifier == "com.chainapsis.seal.e2e")
    runId = ProcessInfo.processInfo.environment["VAULT_IOS_SIGNING_FAULT_RUN_ID"] ?? ""
    nonce = ProcessInfo.processInfo.environment["VAULT_IOS_SIGNING_FAULT_NONCE"] ?? ""
    precondition(runId.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil)
    precondition(nonce.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil)
    markerDelete = deleteMarker
    events = []; authenticationEvents = []; exactUiStrings = []
    reviewKeyLoadAttempts = 0; signKeyLoadAttempts = 0
    reviewSeedReadsSucceeded = 0; signSeedReadsSucceeded = 0
    reviewNativeCalls = 0; reviewNativeSuccesses = 0
    signNativeCalls = 0; signNativeSuccesses = 0
    finishResponsesHeld = 0; finishResponsesReleased = 0
    finishResponsesDiscardedLate = 0; renderFaultsInjected = 0
    oldCompletionDispatched = 0; replayStatus = nil; replayResponseBytes = nil
    heldPhase = nil; heldNativeRemainingMs = nil; heldElapsedMs = nil
    releasedAfterDeadline = false; oldCompletionAffectedReplacement = nil
    configuredDeadlineMs = nil
    terminal = "pending"; permissionDialog = false; actualCameraAuthorizationStatus = nil
    inputFramesSha256 = nil
    custodyMarkerDeleted = false
    start = .now(); releaseRequested = false
    cameraOwners = []; activeOwners = []; primaryOwner = nil; replacementOwner = nil
    runtimeSnapshots = []; finishDeliveryObservations = []
    primaryLateFinishDiscarded = false
    replayResponseVisible = false; replayResponseClosed = false
    try? FileManager.default.removeItem(at: evidence)
    installReleaseObserver()
    if selected == "background_held_sign_completion" {
      lifecycleObserver = NotificationCenter.default.addObserver(
        forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
      ) { _ in record("backgroundRetirementObserved") }
    }
    record("configured")
  }

  static func configureRuntimeSnapshot(_ snapshot: @escaping () -> IOSAppE2ERuntimeSnapshot) {
    guard isEnabled else { return }
    runtimeSnapshot = snapshot
    installSnapshotObserver()
  }

  private static func captureRuntime(_ witness: String) {
    precondition(Thread.isMainThread)
    appendRuntime(currentRuntime(), witness: witness)
  }

  private static func currentRuntime() -> IOSAppE2ERuntimeSnapshot {
    guard let value = runtimeSnapshot?() else { preconditionFailure("Missing runtime snapshot") }
    return value
  }

  private static func appendRuntime(_ value: IOSAppE2ERuntimeSnapshot, witness: String) {
    runtimeSnapshots.append([
      "witness": witness, "source": "NativeBridge.appE2ERuntimeSnapshot",
      "sharedOwner": value.sharedOwner, "sharedPhase": value.sharedPhase ?? NSNull(),
      "responseLeaseRetained": value.responseLeaseRetained,
      "framesRetained": value.framesRetained, "cleanupFault": value.cleanupFault,
      "cameraOwner": value.cameraOwner, "vaultBusy": value.vaultBusy,
    ])
    writeEvidence()
  }

  private static func installSnapshotObserver() {
    let center = CFNotificationCenterGetDarwinNotifyCenter()
    let request = "com.chainapsis.seal.signing-fault.\(runId).\(nonce).snapshot" as CFString
    CFNotificationCenterAddObserver(
      center, nil, iosSigningFaultSnapshotCallback, request, nil, .deliverImmediately)
    for action in ["response-visible", "response-closed"] {
      let name = "com.chainapsis.seal.signing-fault.\(runId).\(nonce).\(action)" as CFString
      CFNotificationCenterAddObserver(
        center, nil, iosSigningFaultResponseCallback, name, nil, .deliverImmediately)
    }
  }

  fileprivate static func handleSnapshotRequest() {
    DispatchQueue.main.async {
      let authorization = AVCaptureDevice.authorizationStatus(for: .video)
      actualCameraAuthorizationStatus = authorization.rawValue
      if selected == "camera_permission_denied" {
        precondition(authorization == .denied,
          "Camera-denial evidence requires the actual denied authorization status")
        permissionDialog = true
        terminal = "camera_permission_denied"
        exactUiStrings = ["Camera permission is required. Allow it in settings and retry."]
        record("cameraPermissionDenied")
      } else {
        precondition(authorization == .authorized,
          "Injected-camera signing cases require actual authorized camera access")
        if selected == "consumed_lease_replay" {
          precondition(replayResponseVisible && replayResponseClosed,
            "Replay drain requires visible and closed response observations")
        }
      }
      captureRuntime("drained")
      CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        CFNotificationName("com.chainapsis.seal.signing-fault.\(runId).\(nonce).snapshot-written" as CFString),
        nil, nil, true)
    }
  }

  fileprivate static func handleResponseObservation(_ name: CFNotificationName?) {
    guard let name else { return }
    DispatchQueue.main.async {
      precondition(selected == "consumed_lease_replay")
      let prefix = "com.chainapsis.seal.signing-fault.\(runId).\(nonce)."
      let raw = name.rawValue as String
      precondition(raw.hasPrefix(prefix))
      let action = String(raw.dropFirst(prefix.count))
      let value = currentRuntime()
      if action == "response-visible" {
        precondition(!replayResponseVisible && !replayResponseClosed
          && value.sharedOwner && value.sharedPhase == "responded"
          && value.responseLeaseRetained && value.framesRetained
          && !value.cleanupFault && !value.cameraOwner && !value.vaultBusy)
        appendRuntime(value, witness: "responseVisible")
        replayResponseVisible = true
        record("firstResponseVisible")
      } else if action == "response-closed" {
        precondition(replayResponseVisible && !replayResponseClosed
          && !value.sharedOwner && value.sharedPhase == nil
          && !value.responseLeaseRetained && !value.framesRetained
          && !value.cleanupFault && !value.cameraOwner && !value.vaultBusy)
        appendRuntime(value, witness: "responseClosed")
        replayResponseClosed = true
        terminal = "response_acknowledged"
        exactUiStrings = ["Review send", "Show to Vizor"]
        record("firstResponseDisplayedAndClosed")
      } else {
        preconditionFailure("Unexpected replay response observation")
      }
      CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        CFNotificationName("\(prefix)\(action)-written" as CFString), nil, nil, true)
    }
  }

  fileprivate static func handleReleaseRequest() {
    condition.lock()
    releaseRequested = true
    condition.broadcast()
    condition.unlock()
  }

  private static func installReleaseObserver() {
    guard !releaseObserverInstalled else { return }
    releaseObserverInstalled = true
    let name = "com.chainapsis.seal.signing-fault.\(runId).\(nonce).release" as CFString
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil,
      iosSigningFaultReleaseCallback, name, nil, .deliverImmediately)
  }

  private static func record(_ event: String) {
    guard isEnabled else { return }
    events.append(event)
    writeEvidence()
  }

  private static func hasAuthenticationTrace(_ sources: [String]) -> Bool {
    guard authenticationEvents.count == sources.count * 2 else { return false }
    for (offset, source) in sources.enumerated() {
      let sequence = offset + 1
      let presented = authenticationEvents[offset * 2]
      let resolved = authenticationEvents[offset * 2 + 1]
      guard presented["sequence"] as? Int == sequence,
            presented["event"] as? String == "presented",
            resolved["sequence"] as? Int == sequence,
            resolved["event"] as? String == "resolved",
            resolved["source"] as? String == source else { return false }
    }
    return true
  }

  static func cameraInput(owner: String) -> [String]? {
    guard isEnabled else { return nil }
    precondition(!owner.isEmpty && !cameraOwners.contains(owner) && cameraOwners.count < 2)
    let url = Bundle.main.url(
      forResource: "frames", withExtension: "json",
      subdirectory: "seal-app-e2e/intake-faults/valid-current-request")!
    var info = stat()
    precondition(lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
      && info.st_nlink == 1 && info.st_size == 8265 && info.st_size <= 96 * 1024)
    let data = try! Data(contentsOf: url, options: [.mappedIfSafe])
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    precondition(data.count == Int(info.st_size)
      && digest == "0a5d8c85701879714ac77c122c5fff048827a8e896c50d8f800e853dbf4f0be8")
    let object = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    precondition(Set(object.keys) == ["frames", "maxFragmentDataBytes", "message", "synthetic"]
      && object["maxFragmentDataBytes"] as? Int == 800
      && object["message"] as? String == "SigningRequest"
      && object["synthetic"] as? Bool == true)
    let frames = object["frames"] as! [String]
    precondition(frames.count == 5 && frames.allSatisfy {
      IOSQrFrameValidator.isValidFragment($0) && $0.canBeConverted(to: .ascii)
    })
    precondition(inputFramesSha256 == nil || inputFramesSha256 == digest)
    inputFramesSha256 = digest
    cameraOwners.append(owner)
    if cameraOwners.count == 1 {
      record("inputFramesFullOwner")
      return frames
    }
    record("inputFramesFirstFragmentOwner")
    return [frames[0]]
  }

  static func observeSharedSpendEvent(_ event: [String: Any]) {
    guard let selected else { return }
    guard let id = event["id"] as? String, let phase = event["phase"] as? String,
          let result = event["result"] as? [String: Any] else { return }
    if primaryOwner == nil { primaryOwner = id; activeOwners.insert(id) }
    else if id != primaryOwner && replacementOwner == nil {
      replacementOwner = id; activeOwners.insert(id); record("replacementOwnerAccepted")
      captureRuntime("replacementAccepted")
      if selected == "background_held_sign_completion" && primaryLateFinishDiscarded {
        oldCompletionAffectedReplacement = false
        record("oldCompletionIgnoredByReplacement")
      }
    }
    switch phase {
    case "scanReady": record("reviewStage")
    case "review":
      if selected == "custody_missing_at_sign" && id == primaryOwner {
        precondition(!custodyMarkerDeleted && reviewSeedReadsSucceeded == 1
          && reviewNativeCalls == 1 && reviewNativeSuccesses == 1,
          "Custody removal must follow exactly one successful protected review")
        precondition(markerDelete?() == true)
        custodyMarkerDeleted = true
        record("custodyKeyMarkerDeleted")
      }
    case "response": break
    case "error":
      captureRuntime("retiring")
      let code = result["code"] as? String
      if selected == "custody_missing_at_sign" {
        terminal = "custody_missing"
        exactUiStrings = ["Review send", "Protected storage is missing"]
        record("missingCustodyRejected")
      } else if selected == "custody_corrupt_at_sign" {
        terminal = "custody_corrupt"
        exactUiStrings = ["Review send", "Your wallet data didn't pass its check"]
        record("corruptCustodyRejected")
      } else if selected == "response_render_rejected" {
        terminal = "response_render_rejected"
        exactUiStrings = ["Review send", "Signed response unavailable. Check Vizor before signing again."]
        record("responseConversionRejected")
      } else if selected == "expired_held_sign_completion" && code == "expired" {
        terminal = "expired"
        exactUiStrings = ["Review send", "Request expired. Scan it again to start a new review."]
        record("expiredResponseRejected")
      }
      activeOwners.remove(id)
    case "revoked":
      captureRuntime("retiring")
      if selected == "review_auth_denied" && id == primaryOwner {
        precondition(hasAuthenticationTrace(["deny"])
          && reviewKeyLoadAttempts == 1 && signKeyLoadAttempts == 0
          && reviewSeedReadsSucceeded == 0 && signSeedReadsSucceeded == 0
          && reviewNativeCalls == 0 && reviewNativeSuccesses == 0
          && signNativeCalls == 0 && signNativeSuccesses == 0,
          "Review authentication denial must revoke before protected or native work")
        terminal = "review_auth_denied"
        exactUiStrings = ["Request closed. Start a new scan when you are ready."]
        record("reviewAuthenticationRevoked")
      } else if selected == "sign_auth_denied" && id == primaryOwner {
        precondition(hasAuthenticationTrace(["allow", "deny"])
          && reviewKeyLoadAttempts == 1 && signKeyLoadAttempts == 1
          && reviewSeedReadsSucceeded == 1 && signSeedReadsSucceeded == 0
          && reviewNativeCalls == 1 && reviewNativeSuccesses == 1
          && signNativeCalls == 0 && signNativeSuccesses == 0,
          "Sign authentication denial must revoke after review but before signing")
        terminal = "sign_auth_denied"
        exactUiStrings = ["Review send", "Request closed. Start a new scan when you are ready."]
        record("signAuthenticationRevoked")
      } else if selected == "background_held_sign_completion" {
        terminal = "background_revoked"; exactUiStrings = ["Review send"]
      }
      activeOwners.remove(id)
      if id == replacementOwner { record("replacementOwnerRetired") }
    default: break
    }
    writeEvidence()
  }

  /// Called at the coordinator's delivery guard, after the Vault worker has
  /// returned the held finish result to the main queue.
  static func observeFinishDelivery(id: String, accepted: Bool, succeeded: Bool) {
    guard let selected,
          selected == "background_held_sign_completion" || selected == "expired_held_sign_completion",
          id == primaryOwner else { return }
    finishDeliveryObservations.append([
      "source": "IOSSharedSpendCoordinator.finishProtected.completion",
      "stage": "callback",
      "primaryOwner": true, "accepted": accepted,
      "outcome": succeeded ? "success" : "failure",
    ])
    if selected == "background_held_sign_completion" {
      oldCompletionDispatched += 1
      record("oldSigningCompletionDispatched")
    } else if accepted && succeeded {
      record("finishResponseDeliveredAfterDeadline")
    }
    if !accepted {
      primaryLateFinishDiscarded = true
      finishResponsesDiscardedLate += 1
      record("finishResponseDiscardedLate")
    }
    writeEvidence()
  }

  /// Called only when the coordinator's phase-8 validation rejects the raw
  /// successful worker result before it can retain or render the response.
  static func observeFinishPhaseRejection(id: String, code: String) {
    guard selected == "expired_held_sign_completion", id == primaryOwner else { return }
    finishDeliveryObservations.append([
      "source": "IOSSharedSpendCoordinator.phase8",
      "stage": "phase8", "primaryOwner": true,
      "accepted": false, "outcome": code,
    ])
    if code == "expired" { record("finishResponseRejectedExpiredPhase") }
    writeEvidence()
  }

  static func authenticationPresented(sequence: Int) {
    guard isEnabled else { return }
    authenticationEvents.append(["sequence": sequence, "event": "presented"])
    let attempt = authenticationEvents.filter { $0["event"] as? String == "presented" }.count
    if attempt == 1 { reviewKeyLoadAttempts += 1; record("reviewKeyLoadAttempt") }
    else { signKeyLoadAttempts += 1; record("signKeyLoadAttempt") }
  }

  static func authenticationResolved(sequence: Int, source: String, accepted: Bool) {
    guard isEnabled else { return }
    authenticationEvents.append([
      "sequence": sequence, "event": accepted ? "resolved" : "lateIgnored", "source": source,
    ])
    let attempt = authenticationEvents.filter { $0["event"] as? String == "presented" }.count
    if !accepted || source == "deny" {
      record(attempt == 1 ? "reviewAuthenticationDenied" : "signAuthenticationDenied")
    }
    writeEvidence()
  }

  static func shouldCorruptProtectedRead() -> Bool {
    guard selected == "custody_corrupt_at_sign", signKeyLoadAttempts == 1 else { return false }
    record("custodyCiphertextCorrupted")
    return true
  }

  static func protectedReadSucceeded() {
    guard isEnabled else { return }
    if signKeyLoadAttempts > 0 { signSeedReadsSucceeded += 1 }
    else { reviewSeedReadsSucceeded += 1 }
    writeEvidence()
  }

  static func reviewed(_ result: VaultSpendReviewResult) {
    guard isEnabled else { return }
    reviewNativeCalls += 1
    if result.status == 0 { reviewNativeSuccesses += 1; record("reviewNativeSuccess") }
    else { record("reviewNativeFailure") }
  }

  static func beganSpend() { if isEnabled { record("signStage") } }

  static func finishSpend(
    lease: VaultNativeToken, protected: UnsafeBufferPointer<UInt8>,
    call: () -> VaultNativeFinishResult
  ) -> VaultNativeFinishResult {
    guard let selected else { return call() }
    signNativeCalls += 1
    let result = call()
    if result.status == 0 { signNativeSuccesses += 1; record("signNativeSuccess") }
    else { record("signNativeFailure") }

    if selected == "consumed_lease_replay" {
      signNativeCalls += 1
      let replay = vault_custody_spend_finish(lease, protected.baseAddress, protected.count)
      replayStatus = replay.status; replayResponseBytes = replay.response.len
      if replay.status == 0 { signNativeSuccesses += 1 } else { record("signNativeFailure") }
      vault_mobile_free(replay.response)
      record("consumedLeaseReplayed")
    }

    if selected == "background_held_sign_completion" || selected == "expired_held_sign_completion" {
      let phase = vault_spend_phase(lease)
      heldPhase = phase.phase; heldNativeRemainingMs = phase.remaining_ms
      if selected == "expired_held_sign_completion" {
        configuredDeadlineMs = Int(phase.remaining_ms)
      }
      finishResponsesHeld += 1
      record("finishResponseHeld")
      DispatchQueue.main.sync { captureRuntime("held") }
      CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        CFNotificationName("com.chainapsis.seal.signing-fault.\(runId).\(nonce).held" as CFString),
        nil, nil, true)
      let heldAt = DispatchTime.now()
      condition.lock()
      let deadline = Date().addingTimeInterval(
        selected == "expired_held_sign_completion" ? 140 : 12)
      while !releaseRequested && condition.wait(until: deadline) {}
      let released = releaseRequested
      condition.unlock()
      precondition(released, "Signing-fault UI test did not release held native response")
      heldElapsedMs = Int((DispatchTime.now().uptimeNanoseconds - heldAt.uptimeNanoseconds) / 1_000_000)
      releasedAfterDeadline = selected == "expired_held_sign_completion"
        && heldElapsedMs! >= Int(phase.remaining_ms)
      finishResponsesReleased += 1; record("finishResponseReleased")
    }
    return result
  }

  static func corruptResponseForRender(_ response: UnsafeBufferPointer<UInt8>) {
    guard selected == "response_render_rejected", let base = response.baseAddress, response.count > 0 else { return }
    UnsafeMutablePointer(mutating: base).pointee ^= 0xff
    renderFaultsInjected += 1; record("responseConversionFaultInjected")
  }

  static func writeEvidence() {
    guard let selected, !runId.isEmpty else { return }
    let counters: [String: Int] = [
      "reviewKeyLoadAttempts": reviewKeyLoadAttempts, "signKeyLoadAttempts": signKeyLoadAttempts,
      "reviewSeedReadsSucceeded": reviewSeedReadsSucceeded, "signSeedReadsSucceeded": signSeedReadsSucceeded,
      "reviewNativeCalls": reviewNativeCalls, "reviewNativeSuccesses": reviewNativeSuccesses,
      "signNativeCalls": signNativeCalls, "signNativeSuccesses": signNativeSuccesses,
      "finishResponsesHeld": finishResponsesHeld, "finishResponsesReleased": finishResponsesReleased,
      "finishResponsesDiscardedLate": finishResponsesDiscardedLate,
      "renderFaultsInjected": renderFaultsInjected, "oldCompletionDispatched": oldCompletionDispatched,
    ]
    func nullable(_ value: Any?) -> Any { value ?? NSNull() }
    var item: [String: Any] = [
      "id": selected, "terminal": terminal, "actualEventSequence": events,
      "exactUiStrings": exactUiStrings, "permissionDialog": permissionDialog,
      "actualCameraAuthorizationStatus": nullable(actualCameraAuthorizationStatus),
      "inputFramesSha256": nullable(inputFramesSha256),
      "oldCompletionAffectedReplacement": nullable(oldCompletionAffectedReplacement),
      "configuredDeadlineMs": nullable(configuredDeadlineMs),
      "releasedAfterDeadline": releasedAfterDeadline,
      "replayStatus": nullable(replayStatus), "replayResponseBytes": nullable(replayResponseBytes),
      "heldPhase": nullable(heldPhase), "heldNativeRemainingMs": nullable(heldNativeRemainingMs),
      "heldElapsedMs": nullable(heldElapsedMs), "runtimeSnapshots": runtimeSnapshots,
      "finishDeliveryObservations": finishDeliveryObservations,
      "authenticationEvents": authenticationEvents,
    ]
    counters.forEach { item[$0.key] = $0.value }
    let object: [String: Any] = [
      "schema": "seal.ios-signing-faults.v1", "syntheticCustodyOnly": true,
      "osInvalidationCoverage": "unavailable", "runId": runId, "nonce": nonce,
      "case": item,
    ]
    precondition(JSONSerialization.isValidJSONObject(object))
    let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    precondition(data.count < 128 * 1024)
    try! data.write(to: evidence, options: [.atomic])
  }
}
#endif
