#if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
import CryptoKit
import Darwin
import Foundation

private let iosCurrentSharedPairingNotificationCallback: CFNotificationCallback = { _, _, name, _, _ in
  IOSCurrentSharedPairingE2E.handleNotification(name)
}

/// Excluded adapter for one current Companion-to-Vault shared-spend exchange.
/// The app exports its native pairing before the host may publish a request;
/// signing still uses the production protected-review and spend C ABI.
enum IOSCurrentSharedPairingE2E {
  private static var current: Context?
  static var isEnabled: Bool { launchNamespace != nil }

  private static var launchNamespace: String? {
    let arguments = ProcessInfo.processInfo.arguments
    guard let index = arguments.firstIndex(of: "--seal-current-shared-pairing") else { return nil }
    guard index + 1 < arguments.count, isHex(arguments[index + 1], count: 32) else {
      preconditionFailure("Missing current shared-pairing namespace")
    }
    return arguments[index + 1]
  }

  static func awaitRuntimeVerification(protectedReads: @escaping () -> Int,
                                       nativeCreations: @escaping () -> Int) {
    precondition(Thread.isMainThread && current == nil)
    guard let namespace = launchNamespace else { preconditionFailure("Missing current pairing namespace") }
    current = Context(namespace: namespace, protectedReads: protectedReads, nativeCreations: nativeCreations)
  }

  static func prepare() { current?.prepare() }
  static func recordScanStarted(handle: String) { current?.recordScanStarted(handle: handle) }
  static func recordCameraResponse(_ data: Data) { current?.recordCameraResponse(data) }
  static func recordSharedSpendEvent(_ event: [String: Any]) { current?.recordRuntimeEvent(event) }
  static func recordCameraStop(handle: String, wasRunning: Bool, confirmed: Bool) {
    current?.recordCameraStop(handle: handle, wasRunning: wasRunning, confirmed: confirmed)
  }
  static func beginAuthentication() -> Int { current?.beginAuthentication() ?? 0 }
  static func recordAuthentication(sequence: Int, source: String, accepted: Bool) {
    current?.recordAuthentication(sequence: sequence, source: source, accepted: accepted)
  }
  static func recordPairingExport(_ result: VaultNativeFinishResult) { current?.recordPairingExport(result) }
  static func recordPairingRender(_ result: VaultNativeDisplayResult) { current?.recordPairingRender(result) }
  static func recordSpendReview(_ result: VaultSpendReviewResult) { current?.recordSpendReview(result) }
  static func recordSpendBegin(_ result: VaultNativeLeaseResult) { current?.recordSpendBegin(result) }
  static func recordSpendFinish(lease: VaultNativeToken, result: VaultNativeFinishResult) {
    current?.recordSpendFinish(lease: lease, result: result)
  }
  static func recordCanonicalResponse(_ response: UnsafeBufferPointer<UInt8>) {
    current?.recordCanonicalResponse(response)
  }
  static func recordSpendRender(before: VaultSpendPhaseResult, result: VaultNativeDisplayResult,
                                after: VaultSpendPhaseResult) {
    current?.recordSpendRender(before: before, result: result, after: after)
  }
  static func recordSpendAbort(before: VaultSpendPhaseResult, status: UInt32,
                               after: VaultSpendPhaseResult) {
    current?.recordSpendAbort(before: before, status: status, after: after)
  }
  static func flush() { current?.flush() }
  static func loadRequest(completion: @escaping (Result<[String], InputError>) -> Void) {
    guard let current else { completion(.failure(.code("not_current_pairing"))); return }
    current.loadRequest(completion: completion)
  }

  fileprivate static func handleNotification(_ name: CFNotificationName?) {
    guard let current, let raw = name?.rawValue as String?,
          raw.hasPrefix(current.notificationPrefix + "capture-") else { return }
    let label = String(raw.dropFirst((current.notificationPrefix + "capture-").count))
    guard ["pairing", "review", "response", "complete"].contains(label) else { return }
    DispatchQueue.main.async { current.capture(label) }
  }

  enum InputError: Error {
    case code(String)
    var value: String { switch self { case .code(let value): return value } }
  }

  private final class Context {
    let namespace: String
    let runId: String
    let profile: String
    let notificationPrefix: String
    private let root: URL
    private let input: URL
    private let output: URL
    private let protectedReads: () -> Int
    private let nativeCreations: () -> Int
    private let lock = NSLock()
    private var sequence = 0
    private var events: [[String: Any]] = []
    private var snapshots: [[String: Any]] = []
    private var launch: [String: Any]
    private var request: [String: Any] = [:]
    private var pairing: [String: Any] = [:]
    private var pairingBytes = Data()
    private var pairingPublishedAt: Date?
    private var review: [String: Any] = [:]
    private var expectedReview: [String: Any] = [:]
    private var response: [String: Any] = [:]
    private var responseBytes = Data()
    private var responseLease: VaultNativeToken?
    private var expectedScanOwner: String?
    private var expectedFrameCount = 0
    private var scanCaptureCount = 0
    private var cameraStopCount = 0
    private var runtimeEventCount = 0
    private var renderCount = 0
    private var spendBeginCount = 0
    private var spendFinishCount = 0
    private var terminalScanResponseRecorded = false
    private var cameraActive = false
    private var responseOperationId: String?
    private var sawMatchingRevocation = false
    private var runtimePhase = 0
    private var authenticationEvents: [[String: Any]] = []
    private var authenticationSequence = 0
    private var requestLoading = false
    private var requestAccepted = false
    private var consumedPolling = false
    private var consumedAccepted = false

    init(namespace: String, protectedReads: @escaping () -> Int,
         nativeCreations: @escaping () -> Int) {
      self.namespace = namespace
      self.protectedReads = protectedReads
      self.nativeCreations = nativeCreations
      runId = Self.requiredEnvironment("VAULT_CURRENT_SHARED_RUN_ID", count: 64)
      profile = ProcessInfo.processInfo.environment["VAULT_CURRENT_SHARED_PROFILE"] ?? ""
      precondition(["ordinary", "ordinary-four-change",
                    "self", "maximum", "immediate"].contains(profile),
                   "Missing or invalid current shared-pairing profile")
      notificationPrefix = "com.chainapsis.seal.current-shared.\(namespace)."
      let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      root = documents.appendingPathComponent("seal-current-shared", isDirectory: true)
        .appendingPathComponent(namespace, isDirectory: true)
      input = root.appendingPathComponent("input", isDirectory: true)
      output = root.appendingPathComponent("output", isDirectory: true)
      Self.requireDirectory(root)
      Self.requireDirectory(input)
      Self.requireDirectory(output)
      precondition((try! FileManager.default.contentsOfDirectory(atPath: output.path)).isEmpty,
                   "Current shared-pairing output must be fresh")
      precondition(Set(try! FileManager.default.contentsOfDirectory(atPath: input.path)) == ["launch.json"],
                   "Current shared-pairing launch inventory changed")
      let launchData = try! Self.readBoundedRegularFile(
        input.appendingPathComponent("launch.json"), maximum: 16 * 1024)
      launch = try! JSONSerialization.jsonObject(with: launchData) as! [String: Any]
      let expectedKeys: Set<String> = [
        "schema", "syntheticOnly", "namespace", "runId", "network", "profile",
        "pocCommit", "pocTree", "companionCommit", "companionTree",
      ]
      precondition(Set(launch.keys) == expectedKeys
        && launch["schema"] as? String == "seal.current-shared-launch.v1"
        && launch["syntheticOnly"] as? Bool == true
        && launch["namespace"] as? String == namespace
        && launch["runId"] as? String == runId
        && ["mainnet", "testnet"].contains(launch["network"] as? String ?? "")
        && launch["profile"] as? String == profile
        && Self.isGitIdentity(launch["pocCommit"])
        && Self.isGitIdentity(launch["pocTree"])
        && Self.isGitIdentity(launch["companionCommit"])
        && Self.isGitIdentity(launch["companionTree"]),
        "Current shared-pairing launch binding changed")
    }

    func prepare() {
      let center = CFNotificationCenterGetDarwinNotifyCenter()
      for label in ["pairing", "review", "response", "complete"] {
        CFNotificationCenterAddObserver(center, nil, iosCurrentSharedPairingNotificationCallback,
          "\(notificationPrefix)capture-\(label)" as CFString, nil, .deliverImmediately)
      }
      record(kind: "process", label: "prepared")
      publish("launch-accepted", ["launchSha256": Self.sha256(try! JSONSerialization.data(
        withJSONObject: launch, options: [.sortedKeys]))])
    }

    func loadRequest(completion: @escaping (Result<[String], InputError>) -> Void) {
      lock.lock()
      precondition(!requestLoading && !requestAccepted && !pairingBytes.isEmpty,
                   "Current shared request loaded before exact pairing publication or more than once")
      requestLoading = true
      lock.unlock()
      DispatchQueue.global(qos: .userInitiated).async {
        let ready = self.input.appendingPathComponent("request-ready.json")
        let deadline = Date().addingTimeInterval(90)
        while !FileManager.default.fileExists(atPath: ready.path) && Date() < deadline {
          Thread.sleep(forTimeInterval: 0.05)
        }
        let outcome: Result<[String], InputError>
        do { outcome = .success(try self.readRequest()) }
        catch let failure as InputError { outcome = .failure(failure) }
        catch { outcome = .failure(.code("invalid_request")) }
        DispatchQueue.main.async {
          self.lock.lock()
          self.requestLoading = false
          if case .success = outcome { self.requestAccepted = true }
          let accepted: Bool
          if case .success = outcome { accepted = true } else { accepted = false }
          self.appendEventLocked(kind: "handoff", label: accepted ? "request-accepted" : "request-rejected")
          self.writeEvidenceLocked()
          self.lock.unlock()
          self.post(accepted ? "request-accepted" : "request-rejected")
          completion(outcome)
        }
      }
    }

    private func readRequest() throws -> [String] {
      let expected = Set(["launch.json", "handoff.json", "request.cbor", "request-frames.json", "request-ready.json"])
      guard Set(try FileManager.default.contentsOfDirectory(atPath: input.path)) == expected else {
        throw InputError.code("request_inventory")
      }
      lock.lock()
      guard let pairingPublishedAt else { lock.unlock(); throw InputError.code("pairing_not_published") }
      lock.unlock()
      let handoffData = try Self.readBoundedRegularFile(input.appendingPathComponent("handoff.json"), maximum: 192 * 1024, minimumDate: pairingPublishedAt)
      let requestData = try Self.readBoundedRegularFile(input.appendingPathComponent("request.cbor"), maximum: 64 * 1024, minimumDate: pairingPublishedAt)
      let frameData = try Self.readBoundedRegularFile(input.appendingPathComponent("request-frames.json"), maximum: 96 * 1024, minimumDate: pairingPublishedAt)
      let readyData = try Self.readBoundedRegularFile(input.appendingPathComponent("request-ready.json"), maximum: 4096, minimumDate: pairingPublishedAt)
      let handoff = try JSONSerialization.jsonObject(with: handoffData) as? [String: Any]
      let frameDocument = try JSONSerialization.jsonObject(with: frameData) as? [String: Any]
      let ready = try JSONSerialization.jsonObject(with: readyData) as? [String: Any]
      let frames = frameDocument?["frames"] as? [String]
      let requestHash = Self.sha256(requestData), frameHash = Self.sha256(frameData)
      let pairingHash = Self.sha256(pairingBytes), handoffHash = Self.sha256(handoffData)
      guard let handoff, let frameDocument, let ready, let frames,
            Set(handoff.keys) == Set(["schema", "syntheticOnly", "namespace", "runId", "network", "profile",
                                    "pocCommit", "pocTree", "companionCommit", "companionTree",
                                    "pairingSha256", "requestBytes", "requestSha256", "framesBytes",
                                    "framesSha256", "frameCount", "urType", "fragmentBytes", "intervalMs",
                                    "expectedReview", "expectedReviewSha256"]),
            handoff["schema"] as? String == "seal.current-shared-app-handoff.v1",
            handoff["syntheticOnly"] as? Bool == true,
            handoff["namespace"] as? String == namespace,
            handoff["runId"] as? String == runId,
            handoff["network"] as? String == IOSVaultNetwork.selected.label,
            handoff["profile"] as? String == profile,
            handoff["pocCommit"] as? String == launch["pocCommit"] as? String,
            handoff["pocTree"] as? String == launch["pocTree"] as? String,
            handoff["companionCommit"] as? String == launch["companionCommit"] as? String,
            handoff["companionTree"] as? String == launch["companionTree"] as? String,
            handoff["pairingSha256"] as? String == pairingHash,
            handoff["requestBytes"] as? Int == requestData.count,
            handoff["requestSha256"] as? String == requestHash,
            handoff["framesBytes"] as? Int == frameData.count,
            handoff["framesSha256"] as? String == frameHash,
            handoff["frameCount"] as? Int == frames.count,
            handoff["urType"] as? String == "bytes",
            handoff["fragmentBytes"] as? Int == 200,
            handoff["intervalMs"] as? Int == 200,
            let expectedReview = handoff["expectedReview"] as? [String: Any],
            Set(expectedReview.keys) == Set(["schema", "case", "network", "binding", "review", "display"]),
            expectedReview["schema"] as? String == "seal.current-core-expected-review.v1",
            expectedReview["case"] as? String == profile,
            expectedReview["network"] as? String == IOSVaultNetwork.selected.label,
            let expectedReviewData = try? JSONSerialization.data(withJSONObject: expectedReview,
                                                                  options: [.sortedKeys]),
            handoff["expectedReviewSha256"] as? String == Self.sha256(expectedReviewData),
            Set(frameDocument.keys) == Set(["schema", "syntheticOnly", "namespace", "frames"]),
            frameDocument["schema"] as? String == "seal.current-shared-request-frames.v1",
            frameDocument["syntheticOnly"] as? Bool == true,
            frameDocument["namespace"] as? String == namespace,
            (1...128).contains(frames.count), frames.allSatisfy(IOSQrFrameValidator.isValidFragment),
            Set(ready.keys) == Set(["schema", "namespace", "runId", "handoffSha256"]),
            ready["schema"] as? String == "seal.current-shared-request-ready.v1",
            ready["namespace"] as? String == namespace,
            ready["runId"] as? String == runId,
            ready["handoffSha256"] as? String == handoffHash else {
        throw InputError.code("invalid_request")
      }
      lock.lock()
      expectedFrameCount = frames.count
      self.expectedReview = expectedReview
      request = ["handoffSha256": handoffHash, "requestBytes": requestData.count,
                 "requestSha256": requestHash, "framesBytes": frameData.count,
                 "framesSha256": frameHash, "frameCount": frames.count,
                 "pairingSha256": pairingHash,
                 "expectedReviewSha256": Self.sha256(expectedReviewData)]
      writeEvidenceLocked()
      lock.unlock()
      return frames
    }

    func beginAuthentication() -> Int {
      lock.lock(); defer { lock.unlock() }
      authenticationSequence += 1
      authenticationEvents.append(["sequence": authenticationSequence, "event": "presented"])
      appendEventLocked(kind: "authentication", label: "presented",
                        fields: ["authenticationSequence": authenticationSequence])
      writeEvidenceLocked()
      return authenticationSequence
    }

    func recordAuthentication(sequence: Int, source: String, accepted: Bool) {
      mutate {
        self.authenticationEvents.append(["sequence": sequence,
          "event": accepted ? "resolved" : "lateIgnored", "source": source])
        self.appendEventLocked(kind: "authentication", label: accepted ? "resolved" : "lateIgnored",
                               fields: ["authenticationSequence": sequence, "source": source])
      }
    }

    func recordScanStarted(handle: String) {
      mutate {
        precondition(self.expectedScanOwner == nil && !self.cameraActive && self.scanCaptureCount == 0
          && !self.terminalScanResponseRecorded && IOSSharedSpendBinding.isDigest(handle))
        self.expectedScanOwner = handle; self.cameraActive = true
        self.appendEventLocked(kind: "scan", label: "started", fields: ["handle": handle])
      }
    }

    func recordCameraResponse(_ data: Data) {
      let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
      mutate {
        guard object?["ok"] as? Bool == true, let owner = self.expectedScanOwner,
              object?["handle"] as? String == owner, let status = object?["status"] as? String,
              !self.terminalScanResponseRecorded else { preconditionFailure("Current request owner changed") }
        let ordinal = self.scanCaptureCount + 1
        if status == "incomplete" {
          precondition(self.cameraActive && self.cameraStopCount == 0 && ordinal < self.expectedFrameCount
            && object?["uniqueFragments"] as? Int == ordinal
            && object?["expectedFragments"] as? Int == self.expectedFrameCount)
        } else {
          precondition(status == "sharedSpendAccepted" && !self.cameraActive && self.cameraStopCount == 1
            && ordinal == self.expectedFrameCount)
          self.terminalScanResponseRecorded = true
        }
        self.scanCaptureCount += 1
        self.appendEventLocked(kind: "scan", label: "response", fields: ["status": status, "ordinal": ordinal])
      }
    }

    func recordCameraStop(handle: String, wasRunning: Bool, confirmed: Bool) {
      mutate {
        precondition(self.expectedScanOwner == handle && self.cameraActive && wasRunning && confirmed
          && self.cameraStopCount == 0 && !self.terminalScanResponseRecorded
          && self.scanCaptureCount == self.expectedFrameCount - 1)
        self.cameraActive = false; self.cameraStopCount += 1
        self.appendEventLocked(kind: "camera", label: "stopped", fields: ["handle": handle])
      }
    }

    func recordRuntimeEvent(_ event: [String: Any]) {
      guard Set(event.keys) == Set(["version", "kind", "id", "phase", "result"]),
            Self.integer(event["version"]) == 1,
            event["kind"] as? String == "sharedSpend", let id = event["id"] as? String,
            IOSSharedSpendBinding.isDigest(id), let phase = event["phase"] as? String,
            let result = event["result"] as? [String: Any] else {
        preconditionFailure("Invalid current shared-spend event")
      }
      mutate {
        self.runtimeEventCount += 1
        precondition(self.runtimeEventCount <= self.expectedFrameCount + 2)
        if self.responseOperationId == nil { self.responseOperationId = id }
        precondition(self.responseOperationId == id)
        switch phase {
        case "scanProgress":
          precondition(self.runtimePhase == 0
            && Set(result.keys) == Set(["uniqueFragments", "expectedFragments", "remainingMs"])
            && Self.integer(result["uniqueFragments"]) == self.runtimeEventCount
            && Self.integer(result["expectedFragments"]) == self.expectedFrameCount
            && self.validRemaining(result["remainingMs"], maximum: 120_000)
            && self.runtimeEventCount < self.expectedFrameCount)
        case "scanReady":
          precondition(self.runtimePhase == 0
            && self.runtimeEventCount == self.expectedFrameCount
            && Set(result.keys) == Set(["handle", "remainingMs"])
            && result["handle"] as? String == self.expectedScanOwner
            && self.validRemaining(result["remainingMs"], maximum: 300_000))
          self.runtimePhase = 1
        case "review":
          precondition(self.runtimePhase == 1
            && self.runtimeEventCount == self.expectedFrameCount + 1
            && Set(result.keys) == Set(["binding", "review", "remainingMs"])
            && self.validRemaining(result["remainingMs"], maximum: 300_000)
            && Self.canonicalJSON(result["binding"]) == Self.canonicalJSON(self.review["binding"])
            && Self.canonicalJSON(result["review"]) == Self.canonicalJSON(self.review["json"]))
          self.runtimePhase = 2
        case "revoked":
          precondition(self.runtimePhase == 2
            && self.runtimeEventCount == self.expectedFrameCount + 2 && result.isEmpty)
          self.runtimePhase = 3
          self.sawMatchingRevocation = true
        default: preconditionFailure("Unexpected current shared-spend phase")
        }
        self.appendEventLocked(kind: "runtime", label: phase, fields: ["id": id])
      }
    }

    func recordPairingExport(_ result: VaultNativeFinishResult) {
      guard result.status == 0, let data = Self.data(result.response),
            (1...(96 * 1024)).contains(data.count) else {
        preconditionFailure("Current native pairing export failed")
      }
      mutate {
        precondition(self.pairingBytes.isEmpty)
        self.pairingBytes = data
        self.pairing = ["status": result.status, "bytes": data.count, "sha256": Self.sha256(data)]
        self.appendEventLocked(kind: "pairing", label: "exported", fields: ["bytes": data.count])
      }
    }

    func recordPairingRender(_ result: VaultNativeDisplayResult) {
      let display = Self.data(result.display), matrices = display.flatMap(Self.matrices) ?? []
      mutate {
        precondition(result.status == 0 && !matrices.isEmpty)
        self.pairing["renderStatus"] = result.status
        self.pairing["displayBytes"] = display?.count ?? 0
        self.pairing["frameCount"] = matrices.count
        self.pairing["matrices"] = matrices
        self.appendEventLocked(kind: "pairing", label: "rendered", fields: ["frameCount": matrices.count])
      }
    }

    func recordSpendReview(_ result: VaultSpendReviewResult) {
      let json = Self.data(result.review_json), binding = Self.binding(result.binding)
      let object = json.flatMap { data in
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
      }
      mutate {
        let expectedBinding = self.expectedReview["binding"]
        let expectedJSON = self.expectedReview["review"]
        guard result.status == 0, let json, let object, binding.count == 7,
              object["schema_version"] as? Int == 2,
              object["network"] as? String == IOSVaultNetwork.selected.label,
              binding["handle"] == self.expectedScanOwner,
              Self.bindingMatchesExpected(binding, expectedBinding),
              Self.canonicalJSON(object) == Self.canonicalJSON(expectedJSON) else {
          preconditionFailure("Current shared-spend review failed")
        }
        self.review = ["status": result.status, "bindingBytes": MemoryLayout<VaultSpendBinding>.size,
          "reviewJsonBytes": json.count, "binding": binding, "json": object]
        self.appendEventLocked(kind: "review", label: "native")
      }
    }

    func recordSpendBegin(_ result: VaultNativeLeaseResult) {
      mutate {
        self.spendBeginCount += 1
        precondition(self.spendBeginCount == 1 && result.status == 0)
        self.appendEventLocked(kind: "spend", label: "begun", fields: ["status": result.status])
      }
    }

    func recordSpendFinish(lease: VaultNativeToken, result: VaultNativeFinishResult) {
      guard result.status == 0, let data = Self.data(result.response), !data.isEmpty else {
        preconditionFailure("Current shared-spend finish returned no response")
      }
      mutate {
        self.spendFinishCount += 1
        precondition(self.spendFinishCount == 1 && self.responseLease == nil)
        self.responseLease = lease; self.responseBytes = data
        self.response = ["bytes": data.count, "sha256": Self.sha256(data)]
        self.appendEventLocked(kind: "spend", label: "finished", fields: ["bytes": data.count])
      }
    }

    func recordCanonicalResponse(_ response: UnsafeBufferPointer<UInt8>) {
      let data = Data(buffer: response)
      mutate { precondition(data == self.responseBytes) }
    }

    func recordSpendRender(before: VaultSpendPhaseResult, result: VaultNativeDisplayResult,
                           after: VaultSpendPhaseResult) {
      let display = Self.data(result.display), matrices = display.flatMap(Self.matrices) ?? []
      mutate {
        self.renderCount += 1
        precondition(self.renderCount == 1 && result.status == 0 && !matrices.isEmpty)
        self.response["render"] = ["beforeStatus": before.status, "beforePhase": before.phase,
          "renderStatus": result.status, "displayBytes": display?.count ?? 0,
          "afterStatus": after.status, "afterPhase": after.phase]
        self.response["frameCount"] = matrices.count; self.response["matrices"] = matrices
        self.appendEventLocked(kind: "spend", label: "rendered", fields: ["frameCount": matrices.count])
      }
    }

    func recordSpendAbort(before: VaultSpendPhaseResult, status: UInt32, after: VaultSpendPhaseResult) {
      mutate {
        self.appendEventLocked(kind: "spend", label: "abort", fields: [
          "beforeStatus": before.status, "beforePhase": before.phase,
          "abortStatus": status, "afterStatus": after.status, "afterPhase": after.phase])
      }
    }

    func capture(_ label: String) {
      lock.lock()
      if label == "pairing" {
        precondition(!pairingBytes.isEmpty && pairing["renderStatus"] as? UInt32 == 0
          && (pairing["frameCount"] as? Int ?? 0) > 0)
        Self.writeExclusive(pairingBytes, to: output.appendingPathComponent("pairing.cbor"))
        publishLocked("pairing-ready", ["pairingBytes": pairingBytes.count,
          "pairingSha256": Self.sha256(pairingBytes), "frameCount": pairing["frameCount"]!])
        pairingPublishedAt = Date()
      } else if label == "review" {
        precondition(requestAccepted && review["bindingBytes"] as? Int == 224
          && (review["reviewJsonBytes"] as? Int ?? 0) > 0)
      } else if label == "response" {
        guard let lease = responseLease else { preconditionFailure("Missing current response lease") }
        let phase = vault_spend_phase(lease)
        precondition(phase.status == 0 && phase.phase == 8 && phase.remaining_ms > 0
          && (response["frameCount"] as? Int ?? 0) > 0)
        Self.writeExclusive(responseBytes, to: output.appendingPathComponent("response.cbor"))
        publishLocked("response-ready", ["requestSha256": request["requestSha256"]!,
          "responseBytes": responseBytes.count, "responseSha256": Self.sha256(responseBytes),
          "frameCount": response["frameCount"]!])
        startConsumedPollingLocked(expectedFrameCount: response["frameCount"] as! Int)
      } else if label == "complete" {
        guard var lease = responseLease else { preconditionFailure("Missing current cleanup lease") }
        let phase = vault_spend_phase(lease)
        precondition(consumedAccepted && phase.status == 2 && phase.phase == 0
          && phase.remaining_ms == 0 && sawMatchingRevocation
          && runtimePhase == 3 && runtimeEventCount == expectedFrameCount + 2
          && spendBeginCount == 1 && spendFinishCount == 1 && renderCount == 1)
        withUnsafeMutableBytes(of: &lease) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
        withUnsafeMutableBytes(of: &responseLease) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
        responseLease = nil
        publishLocked("complete", ["terminalRoute": "locked-home", "ownerUseCount": 1])
      }
      snapshots.append(["label": label, "protectedReads": protectedReads(),
        "nativeCreations": nativeCreations(), "scanCaptureCount": scanCaptureCount,
        "cameraStopCount": cameraStopCount, "runtimeEventCount": runtimeEventCount,
        "authPresented": authenticationEvents.filter { $0["event"] as? String == "presented" }.count,
        "authResolved": authenticationEvents.filter { $0["event"] as? String == "resolved" }.count])
      appendEventLocked(kind: "capture", label: label)
      writeEvidenceLocked()
      lock.unlock()
      post("\(label)-written")
    }

    private func startConsumedPollingLocked(expectedFrameCount: Int) {
      precondition(!consumedPolling); consumedPolling = true
      let expectedResponse = Self.sha256(responseBytes)
      let expectedRequest = request["requestSha256"] as! String
      let responsePublishedAt = Date()
      DispatchQueue.global(qos: .userInitiated).async {
        let file = self.input.appendingPathComponent("response-consumed.json")
        let deadline = Date().addingTimeInterval(115)
        while !FileManager.default.fileExists(atPath: file.path) && Date() < deadline {
          Thread.sleep(forTimeInterval: 0.05)
        }
        var accepted = false
        let receiptFile = self.input.appendingPathComponent("native-response-received.json")
        let expectedMatrices = (self.response["matrices"] as? [[String: Any]])?
          .compactMap { $0["modulesSha256"] as? String } ?? []
        let sourceFields: Set<String> = ["namespace", "runId", "network", "profile",
                                         "pocCommit", "pocTree", "companionCommit", "companionTree"]
        if Set((try? FileManager.default.contentsOfDirectory(atPath: self.input.path)) ?? [])
             == Set(["launch.json", "handoff.json", "request.cbor", "request-frames.json",
                     "request-ready.json", "native-response-received.json", "response-consumed.json"]),
           let receiptData = try? Self.readBoundedRegularFile(receiptFile, maximum: 128 * 1024,
                                                               minimumDate: responsePublishedAt),
           let receipt = try? JSONSerialization.jsonObject(with: receiptData) as? [String: Any],
           let ordered = receipt["orderedFrames"] as? [[String: Any]],
           let operation = receipt["operationId"] as? String,
           UUID(uuidString: operation)?.uuidString.lowercased() == operation,
           let responseCalls = Self.integer(receipt["responseCalls"]),
           let data = try? Self.readBoundedRegularFile(file, maximum: 16 * 1024, minimumDate: responsePublishedAt),
           let object = try? JSONSerialization.jsonObject(with: data),
           let value = object as? [String: Any] {
          let matrixHashes = ordered.compactMap { $0["matrixSha256"] as? String }
          let pngHashes = ordered.compactMap { $0["pngSha256"] as? String }
          accepted = Set(value.keys) == Set(["schema", "syntheticOnly", "namespace", "runId",
                                              "operationId", "requestSha256", "responseSha256",
                                              "nativeReceiptSha256", "responseDigestSource",
                                              "captureReceiptSha256", "orderedFramePngSha256",
                                              "orderedMatrixSha256", "frameCount", "companionCommit", "companionTree"])
            && value["schema"] as? String == "seal.current-shared-response-consumed.v2"
            && value["syntheticOnly"] as? Bool == true
            && value["namespace"] as? String == self.namespace
            && value["runId"] as? String == self.runId
            && value["operationId"] as? String == operation
            && value["requestSha256"] as? String == expectedRequest
            && value["responseSha256"] as? String == expectedResponse
            && Self.integer(value["frameCount"]) == expectedFrameCount
            && value["nativeReceiptSha256"] as? String == Self.sha256(receiptData)
            && value["responseDigestSource"] as? String == "root-pixel-sdk"
            && Self.isDigest(value["captureReceiptSha256"] as? String)
            && value["orderedFramePngSha256"] as? [String] == pngHashes
            && value["orderedMatrixSha256"] as? [String] == expectedMatrices
            && Set(receipt.keys) == sourceFields.union(["schema", "syntheticOnly", "operationId",
                "requestSha256", "responseSha256", "responseDigestSource", "captureReceiptSha256",
                "frameCount", "orderedFrames", "nativeStatus", "uniqueFragments", "expectedFragments",
                "responseCalls", "checkpointCallsAtReceipt", "scannerRetired", "receiptReminderObserved"])
            && receipt["schema"] as? String == "vizor.current-shared-native-response-received.v1"
            && receipt["syntheticOnly"] as? Bool == true
            && sourceFields.allSatisfy { receipt[$0] as? String == self.launch[$0] as? String }
            && receipt["requestSha256"] as? String == expectedRequest
            && receipt["responseSha256"] as? String == expectedResponse
            && receipt["responseDigestSource"] as? String == "root-pixel-sdk"
            && receipt["nativeStatus"] as? String == "received"
            && Self.integer(receipt["uniqueFragments"]) == 0
            && Self.integer(receipt["expectedFragments"]) == 0
            && Self.integer(receipt["checkpointCallsAtReceipt"]) == 0
            && (1...256).contains(responseCalls)
            && receipt["scannerRetired"] as? Bool == true
            && receipt["receiptReminderObserved"] as? Bool == true
            && receipt["captureReceiptSha256"] as? String == value["captureReceiptSha256"] as? String
            && Self.integer(receipt["frameCount"]) == expectedFrameCount
            && ordered.count == expectedFrameCount
            && ordered.enumerated().allSatisfy { index, item in
              Set(item.keys) == Set(["index", "pngSha256", "matrixSha256"])
                && Self.integer(item["index"]) == index
                && Self.isDigest(item["pngSha256"] as? String)
                && item["matrixSha256"] as? String == expectedMatrices[index]
            }
            && matrixHashes == expectedMatrices
            && value["companionCommit"] as? String == self.launch["companionCommit"] as? String
            && value["companionTree"] as? String == self.launch["companionTree"] as? String
        }
        DispatchQueue.main.async {
          self.mutate {
            self.consumedAccepted = accepted
            self.appendEventLocked(kind: "handoff", label: accepted ? "response-consumed" : "response-rejected")
          }
          self.post(accepted ? "response-consumed" : "response-rejected")
        }
      }
    }

    func flush() { mutate {} }

    private func record(kind: String, label: String) {
      mutate { self.appendEventLocked(kind: kind, label: label) }
    }
    private func mutate(_ body: () -> Void) {
      lock.lock(); body(); writeEvidenceLocked(); lock.unlock()
    }
    private func appendEventLocked(kind: String, label: String, fields: [String: Any] = [:]) {
      sequence += 1
      var event: [String: Any] = ["sequence": sequence, "kind": kind, "label": label]
      fields.forEach { event[$0.key] = $0.value }
      events.append(event); precondition(events.count <= 256)
    }
    private func publish(_ name: String, _ fields: [String: Any]) {
      lock.lock(); publishLocked(name, fields); writeEvidenceLocked(); lock.unlock(); post("\(name)-written")
    }
    private func publishLocked(_ name: String, _ fields: [String: Any]) {
      var value: [String: Any] = ["schema": "seal.current-shared-\(name).v1",
        "syntheticOnly": true, "namespace": namespace, "runId": runId,
        "network": IOSVaultNetwork.selected.label, "profile": profile,
        "pocCommit": launch["pocCommit"]!, "pocTree": launch["pocTree"]!,
        "companionCommit": launch["companionCommit"]!, "companionTree": launch["companionTree"]!]
      fields.forEach { value[$0.key] = $0.value }
      let data = try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
      Self.writeExclusive(data, to: output.appendingPathComponent("\(name).json"))
    }
    private func writeEvidenceLocked() {
      let value: [String: Any] = ["schema": "seal.ios-current-shared-pairing-e2e.v1",
        "syntheticCustodyOnly": true, "namespace": namespace, "runId": runId,
        "network": IOSVaultNetwork.selected.label, "profile": profile, "launch": launch,
        "request": request, "pairing": pairing, "review": review, "response": response,
        "events": events, "snapshots": snapshots,
        "authentication": ["events": authenticationEvents]]
      let data = try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
      precondition(data.count <= 512 * 1024)
      try! data.write(to: output.appendingPathComponent("evidence.json"), options: [.atomic])
    }
    private func post(_ action: String) {
      CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        CFNotificationName("\(notificationPrefix)\(action)" as CFString), nil, nil, true)
    }

    private static func requiredEnvironment(_ name: String, count: Int) -> String {
      let value = ProcessInfo.processInfo.environment[name] ?? ""
      precondition(isHex(value, count: count), "Missing current shared-pairing environment")
      return value
    }
    private static func isGitIdentity(_ value: Any?) -> Bool {
      guard let value = value as? String else { return false }
      return isHex(value, count: 40) || isHex(value, count: 64)
    }
    private static func requireDirectory(_ url: URL) {
      var value = stat()
      precondition(lstat(url.path, &value) == 0 && value.st_mode & S_IFMT == S_IFDIR && value.st_nlink >= 1,
                   "Missing or unsafe current shared-pairing directory")
    }
    private static func readBoundedRegularFile(_ url: URL, maximum: Int,
                                               minimumDate: Date? = nil) throws -> Data {
      let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
      guard descriptor >= 0 else { throw InputError.code("missing_or_unsafe_file") }
      defer { close(descriptor) }
      var before = stat(), after = stat()
      guard fstat(descriptor, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
            before.st_nlink == 1, before.st_size > 0, before.st_size <= maximum else {
        throw InputError.code("invalid_file")
      }
      if let minimumDate {
        let modified = Date(timeIntervalSince1970: TimeInterval(before.st_mtimespec.tv_sec)
          + TimeInterval(before.st_mtimespec.tv_nsec) / 1_000_000_000)
        guard modified >= minimumDate.addingTimeInterval(-1) else {
          throw InputError.code("stale_file")
        }
      }
      let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
      let data = try handle.readToEnd() ?? Data()
      guard data.count == Int(before.st_size), fstat(descriptor, &after) == 0,
            before.st_dev == after.st_dev, before.st_ino == after.st_ino,
            before.st_size == after.st_size,
            before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
            before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec else {
        throw InputError.code("changed_file")
      }
      return data
    }
    private static func writeExclusive(_ data: Data, to url: URL) {
      precondition(data.count <= 512 * 1024)
      let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
      precondition(descriptor >= 0, "Current shared-pairing publication already exists")
      defer { close(descriptor) }
      data.withUnsafeBytes { bytes in
        var offset = 0
        while offset < bytes.count {
          let written = write(descriptor, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
          precondition(written > 0, "Current shared-pairing publication failed")
          offset += written
        }
      }
      precondition(fsync(descriptor) == 0)
    }
    private static func data(_ buffer: VaultMobileBuffer) -> Data? {
      guard let pointer = buffer.data, buffer.len > 0 else { return nil }
      return Data(bytes: pointer, count: buffer.len)
    }
    private static func binding(_ value: VaultSpendBinding) -> [String: String] {
      let bytes = withUnsafeBytes(of: value) { Array($0) }
      guard bytes.count == 224 else { return [:] }
      var result: [String: String] = [:]
      for (index, field) in IOSSharedSpendBinding.fieldNames.enumerated() {
        result[field] = bytes[(index * 32)..<((index + 1) * 32)]
          .map { String(format: "%02x", $0) }.joined()
      }
      return result
    }
    private static func matrices(_ data: Data) -> [[String: Any]]? {
      guard data.count <= IOSSharedSpendFrames.maximumDisplayBytes,
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let frames = object["frames"] as? [[String: Any]], !frames.isEmpty,
            frames.count <= IOSSharedSpendFrames.maximumFrames else { return nil }
      return frames.enumerated().map { index, frame in
        let size = (frame["size"] as? NSNumber)?.intValue ?? 0
        let modules = frame["modules"] as? String ?? ""
        precondition((21...117).contains(size) && size % 4 == 1 && modules.utf8.count == size * size
          && modules.utf8.allSatisfy { $0 == 48 || $0 == 49 })
        return ["index": index, "count": frames.count, "size": size,
          "modulesSha256": sha256(Data(modules.utf8))]
      }
    }
    private static func sha256(_ data: Data) -> String {
      SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    private func validRemaining(_ value: Any?, maximum: Int) -> Bool {
      guard let value = Self.integer(value) else { return false }
      return value > 0 && value <= maximum
    }
    private static func integer(_ value: Any?) -> Int? {
      guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
      return value.intValue
    }
    private static func canonicalJSON(_ value: Any?) -> Data? {
      guard let value, JSONSerialization.isValidJSONObject(value) else { return nil }
      return try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    }
    private static func bindingMatchesExpected(_ actual: [String: String], _ value: Any?) -> Bool {
      guard let expected = value as? [String: Any],
            Set(expected.keys) == Set(IOSSharedSpendBinding.fieldNames.filter { $0 != "handle" }),
            actual["handle"].map(IOSSharedSpendBinding.isDigest) == true else { return false }
      return expected.allSatisfy { key, value in
        guard let value = value as? String, IOSSharedSpendBinding.isDigest(value) else { return false }
        return actual[key] == value
      }
    }
    private static func isDigest(_ value: String?) -> Bool {
      guard let value else { return false }
      return IOSSharedSpendBinding.isDigest(value)
    }
  }

  private static func isHex(_ value: String, count: Int) -> Bool {
    value.count == count && value.utf8.allSatisfy {
      ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102)
    }
  }
}

private let iosCanonicalPairedNotificationCallback: CFNotificationCallback = { _, _, name, _, _ in
  IOSCanonicalPairedE2E.handleNotification(name)
}

/// Excluded iOS adapter for one Companion-owned canonical signing round.
/// It transports only source-bound files and public QR evidence; all review,
/// approval, signing, response ownership, and continuation authority stay in
/// the production signing-round coordinator and native owner.
enum IOSCanonicalPairedE2E {
  private static var context: Context?
  static var isEnabled: Bool { launchNamespace != nil }

  private static var launchNamespace: String? {
    let arguments = ProcessInfo.processInfo.arguments
    guard let index = arguments.firstIndex(of: "--seal-canonical-paired") else { return nil }
    guard index + 1 < arguments.count, isHex(arguments[index + 1], count: 32) else {
      preconditionFailure("Missing canonical paired namespace")
    }
    return arguments[index + 1]
  }

  static func configure(protectedReads: @escaping () -> Int,
                        authenticationEvents: @escaping () -> Int) {
    precondition(Thread.isMainThread && context == nil)
    validatePrimaryCycleContract()
    context = Context(namespace: launchNamespace!, protectedReads: protectedReads,
                      authenticationEvents: authenticationEvents)
  }
  static func prepare() { context?.prepare() }
  static func loadRequest(completion: @escaping (Result<[String], InputError>) -> Void) {
    guard let context else { completion(.failure(.code("not_canonical_paired"))); return }
    context.loadRequest(completion: completion)
  }
  static func recordPairingExport(_ result: VaultNativeFinishResult) {
    context?.recordPairingExport(result)
  }
  static func recordPairingRender(_ result: VaultNativeDisplayResult) {
    context?.recordPairingRender(result)
  }
  static func recordReview(_ result: VaultRoundReviewResult) { context?.recordReview(result) }
  static func recordApproval(_ result: VaultRoundLeaseResult) { context?.recordApproval(result) }
  static func recordFinish(_ result: VaultRoundResponseResult) { context?.recordFinish(result) }
  static func recordRedisplay(_ result: VaultRoundDisplayResult, response: VaultRoundResponseHandle) {
    context?.recordRedisplay(result, response: response)
  }

  fileprivate static func handleNotification(_ name: CFNotificationName?) {
    guard let context, let raw = name?.rawValue as String?,
          raw.hasPrefix(context.notificationPrefix) else { return }
    let action = String(raw.dropFirst(context.notificationPrefix.count))
    DispatchQueue.main.async { context.handle(action) }
  }

  enum InputError: Error { case code(String) }

  private static func validatePrimaryCycleContract() {
    let directory = "seal-app-e2e/signing-round-v1/base-ordinary-ironwood/rounds"
    guard let url = Bundle.main.url(forResource: "000-request-frames", withExtension: "json",
                                    subdirectory: directory),
          let data = try? Data(contentsOf: url),
          let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let frames = value["frames"] as? [String], Context.validCycle(frames), frames.count > 1
    else { preconditionFailure("Canonical paired bundled request cycle is invalid") }
    var extraSlash = frames
    extraSlash[0] += "/extra"
    precondition(!Context.validCycle(extraSlash))
    var misordered = frames
    misordered.swapAt(0, 1)
    precondition(!Context.validCycle(misordered))
  }

  private struct Request {
    let frames: [String]
    let runId: String
    let ownerRequestId: String
    let roundIndex: Int
    let requestSha256: String
    let nativeExportReceiptSha256: String
  }

  private final class Context {
    let namespace: String
    let notificationPrefix: String
    private let root: URL
    private let protectedReads: () -> Int
    private let authenticationEvents: () -> Int
    private let expectedRunId: String
    private let source: [String: String]
    private let lock = NSLock()
    private var pairing = Data()
    private var pairingFrameCount = 0
    private var pairingAccepted = false
    private var request: Request?
    private var requestReadBaseline = 0
    private var authenticationBaseline = 0
    private var reviewOperationId: String?
    private var reviewRoundIndex: Int?
    private var approvals = 0
    private var finishes = 0
    private var responseMatrices: [[String: Any]] = []
    private var pairingPublishedAt: Date?
    private var responseRenderedAt: Date?
    private var responsePublishedAt: Date?
    private var responseFramesSha256: String?
    private var validatedResponseSha256: String?

    init(namespace: String, protectedReads: @escaping () -> Int,
         authenticationEvents: @escaping () -> Int) {
      self.namespace = namespace
      self.protectedReads = protectedReads
      self.authenticationEvents = authenticationEvents
      notificationPrefix = "com.chainapsis.seal.canonical-paired.\(namespace)."
      let environment = ProcessInfo.processInfo.environment
      let selectedSource = [
        "network": environment["VAULT_CANONICAL_PAIRED_NETWORK"] ?? "",
        "vaultCommit": environment["VAULT_CANONICAL_PAIRED_VAULT_COMMIT"] ?? "",
        "vaultTree": environment["VAULT_CANONICAL_PAIRED_VAULT_TREE"] ?? "",
        "companionCommit": environment["VAULT_CANONICAL_PAIRED_COMPANION_COMMIT"] ?? "",
        "companionTree": environment["VAULT_CANONICAL_PAIRED_COMPANION_TREE"] ?? "",
      ]
      let selectedRunId = environment["VAULT_CANONICAL_PAIRED_RUN_ID"] ?? ""
      precondition(["mainnet", "testnet"].contains(selectedSource["network"] ?? ""))
      precondition(Self.isDigest(selectedRunId))
      precondition(["vaultCommit", "vaultTree", "companionCommit", "companionTree"]
        .allSatisfy { Self.isGit(selectedSource[$0]) })
      let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      let expected = documents.appendingPathComponent("seal-canonical-paired", isDirectory: true)
        .appendingPathComponent(namespace, isDirectory: true)
      precondition(environment["VAULT_CANONICAL_PAIRED_ROOT"] == expected.path,
                   "Canonical paired root is not this app's private container")
      source = selectedSource
      expectedRunId = selectedRunId
      root = expected
      Self.createPrivateDirectory(root.deletingLastPathComponent())
      Self.createPrivateDirectory(root)
      Self.createPrivateDirectory(root.appendingPathComponent("captures", isDirectory: true))
      for name in ["pairing.cbor", "pairing-ready.json", "response-native.json",
                   "response-ready.json", "complete.json"] {
        let file = root.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: file.path) { try! FileManager.default.removeItem(at: file) }
      }
    }

    func prepare() {
      for action in ["pairing-visible", "response-visible", "complete"] {
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil,
          iosCanonicalPairedNotificationCallback,
          "\(notificationPrefix)\(action)" as CFString, nil, .deliverImmediately)
      }
    }

    func recordPairingExport(_ result: VaultNativeFinishResult) {
      guard result.status == 0, let bytes = Self.data(result.response),
            (1...2048).contains(bytes.count) else {
        preconditionFailure("Canonical paired account export failed")
      }
      lock.lock(); defer { lock.unlock() }
      precondition(pairing.isEmpty)
      pairing = bytes
    }

    func recordPairingRender(_ result: VaultNativeDisplayResult) {
      let frames = Self.displayFrames(result.display)
      lock.lock(); defer { lock.unlock() }
      precondition(result.status == 0 && !pairing.isEmpty && !frames.isEmpty)
      pairingFrameCount = frames.count
      Self.writeExclusive(pairing, to: root.appendingPathComponent("pairing.cbor"))
      var value = sourceJSON("seal.canonical-paired-ios-pairing-ready.v1")
      value["pairingSha256"] = Self.sha256(pairing)
      value["pairingBytes"] = pairing.count
      Self.writeJSONExclusive(value, to: root.appendingPathComponent("pairing-ready.json"))
      pairingPublishedAt = Date()
      post("pairing-ready")
    }

    func loadRequest(completion: @escaping (Result<[String], InputError>) -> Void) {
      DispatchQueue.global(qos: .userInitiated).async {
        do {
          self.lock.lock(); let pairingAccepted = self.pairingAccepted; self.lock.unlock()
          guard pairingAccepted else { throw InputError.code("pairing_not_consumed") }
          try self.waitFor("request.json", timeout: 120)
          let request = try self.readRequest()
          DispatchQueue.main.async {
            self.lock.lock()
            precondition(self.request == nil)
            self.request = request
            self.requestReadBaseline = self.protectedReads()
            self.authenticationBaseline = self.authenticationEvents()
            self.lock.unlock()
            self.post("request-accepted")
            completion(.success(request.frames))
          }
        } catch let error as InputError {
          DispatchQueue.main.async { completion(.failure(error)) }
        } catch {
          DispatchQueue.main.async { completion(.failure(.code("invalid_request"))) }
        }
      }
    }

    func recordReview(_ result: VaultRoundReviewResult) {
      guard result.status == 0, let bytes = Self.data(result.review_json),
            let value = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
            let operation = value["operation_id"] as? String,
            let round = Self.integer(value["round_index"]) else {
        preconditionFailure("Canonical paired native review failed")
      }
      lock.lock(); defer { lock.unlock() }
      guard let request else { preconditionFailure("Review preceded canonical request") }
      precondition(operation == request.ownerRequestId && round == request.roundIndex)
      precondition(protectedReads() == requestReadBaseline)
      precondition(authenticationEvents() == authenticationBaseline)
      reviewOperationId = operation; reviewRoundIndex = round
    }

    func recordApproval(_ result: VaultRoundLeaseResult) {
      lock.lock(); defer { lock.unlock() }
      precondition(result.status == 0 && reviewOperationId != nil && approvals == 0)
      precondition(protectedReads() == requestReadBaseline)
      approvals = 1
    }

    func recordFinish(_ result: VaultRoundResponseResult) {
      lock.lock(); defer { lock.unlock() }
      precondition(result.status == 0 && approvals == 1 && finishes == 0)
      precondition(protectedReads() == requestReadBaseline + 1)
      precondition(authenticationEvents() == authenticationBaseline + 2)
      finishes = 1
    }

    func recordRedisplay(_ result: VaultRoundDisplayResult, response: VaultRoundResponseHandle) {
      let frames = Self.lazyRoundFrames(result, response: response)
      lock.lock(); defer { lock.unlock() }
      precondition(result.status == 0 && finishes == 1 && !frames.isEmpty)
      responseMatrices = frames
      guard let request else { preconditionFailure("Missing canonical paired request") }
      var value = sourceJSON("seal.canonical-paired-ios-response-native.v1")
      value.merge(["runId": request.runId, "ownerRequestId": request.ownerRequestId,
                   "roundIndex": request.roundIndex, "requestSha256": request.requestSha256,
                   "frameCount": frames.count, "frames": frames]) { _, new in new }
      Self.writeJSONExclusive(value, to: root.appendingPathComponent("response-native.json"))
      responseRenderedAt = Date()
    }

    func handle(_ action: String) {
      switch action {
      case "pairing-visible":
        precondition(pairingFrameCount > 0)
        post("pairing-visible-written")
        DispatchQueue.global(qos: .userInitiated).async {
          do {
            try self.waitFor("pairing-consumed.json", timeout: 120)
            try self.validatePairingConsumed()
            DispatchQueue.main.async {
              self.lock.lock(); self.pairingAccepted = true; self.lock.unlock()
              self.post("pairing-consumed")
            }
          } catch { preconditionFailure("Canonical pairing was not consumed: \(error)") }
        }
      case "response-visible":
        beginResponsePublication()
      case "complete":
        publishComplete()
      default: break
      }
    }

    private func beginResponsePublication() {
      lock.lock()
      precondition(responsePublishedAt == nil && !responseMatrices.isEmpty)
      responsePublishedAt = Date()
      lock.unlock()
      DispatchQueue.global(qos: .userInitiated).async {
        do {
          try self.waitFor("response-observed.json", timeout: 120)
          let observed = try self.readResponseObserved()
          DispatchQueue.main.async {
            self.publishResponse(observed)
            self.beginConsumedPolling()
          }
        } catch { preconditionFailure("Canonical paired response observation failed: \(error)") }
      }
    }

    private func publishResponse(_ observed: [String: Any]) {
      lock.lock(); defer { lock.unlock() }
      guard let request else { preconditionFailure("Missing canonical paired request") }
      var value = sourceJSON("seal.canonical-paired-ios-response-ready.v1")
      value.merge([
        "runId": request.runId, "ownerRequestId": request.ownerRequestId,
        "roundIndex": request.roundIndex,
        "nativeExportReceiptSha256": request.nativeExportReceiptSha256,
        "requestSha256": request.requestSha256,
        "requestFrameCount": request.frames.count,
        "canonicalCoordinatorAccepted": true,
        "protectedReadDelta": protectedReads() - requestReadBaseline,
        "authenticationEventDelta": authenticationEvents() - authenticationBaseline,
        "responseFrameCount": responseMatrices.count,
        "responseFramesSha256": observed["responseFramesSha256"]!,
        "frames": observed["frames"]!, "pixelEvidence": observed["pixelEvidence"]!,
      ]) { _, new in new }
      responseFramesSha256 = observed["responseFramesSha256"] as? String
      Self.writeJSONExclusive(value, to: root.appendingPathComponent("response-ready.json"))
      post("response-ready")
    }

    private func beginConsumedPolling() {
      DispatchQueue.global(qos: .userInitiated).async {
        do {
          try self.waitFor("response-consumed.json", timeout: 120)
          let responseHash = try self.validateResponseConsumed()
          DispatchQueue.main.async {
            self.lock.lock()
            self.validatedResponseSha256 = responseHash
            self.responsePublishedAt = nil
            self.lock.unlock()
            self.post("response-consumed")
          }
        } catch { preconditionFailure("Canonical paired response was not consumed: \(error)") }
      }
    }

    private func publishComplete() {
      lock.lock(); defer { lock.unlock() }
      guard let request else { preconditionFailure("Missing canonical paired completion") }
      let retained = NativeBridge.shared.appE2ERetainsSigningRoundResponse(
        nativeOperationId: request.ownerRequestId, roundIndex: request.roundIndex)
      precondition(retained, "Canonical paired response was not retained after presentation closed")
      precondition(protectedReads() == requestReadBaseline + 1)
      precondition(authenticationEvents() == authenticationBaseline + 2)
      guard let validatedResponseSha256 else {
        preconditionFailure("Canonical paired response was not validated")
      }
      var value = sourceJSON("seal.canonical-paired-ios-complete.v1")
      value.merge(["runId": request.runId, "ownerRequestId": request.ownerRequestId,
                   "roundIndex": request.roundIndex, "requestSha256": request.requestSha256,
                   "responseSha256": validatedResponseSha256, "returnedHome": true,
                   "retainedNativeOwner": retained, "retainedResponse": retained]) { _, new in new }
      Self.writeJSONExclusive(value, to: root.appendingPathComponent("complete.json"))
      post("complete-written")
    }

    private func validatePairingConsumed() throws {
      guard let pairingPublishedAt else { throw InputError.code("pairing_not_published") }
      let value = try Self.readJSON(root.appendingPathComponent("pairing-consumed.json"),
                                    maximum: 64 * 1024, minimumDate: pairingPublishedAt)
      let capture = try validateCapture(phase: "account", count: pairingFrameCount,
                                        minimumDate: pairingPublishedAt)
      let required = sourceKeys.union(["schema", "syntheticOnly", "namespace", "pairingSha256",
        "pairingBytes", "accountFrameCount", "accountTransportReceiptSha256", "captureReceiptSha256"])
      guard Set(value.keys) == required,
            validSource(value, schema: "seal.canonical-paired-ios-pairing-consumed.v1"),
            value["pairingSha256"] as? String == Self.sha256(pairing),
            Self.integer(value["pairingBytes"]) == pairing.count,
            Self.integer(value["accountFrameCount"]) == pairingFrameCount,
            Self.isDigest(value["accountTransportReceiptSha256"]),
            let captureHash = value["captureReceiptSha256"] as? String,
            captureHash == capture.hash else {
        throw InputError.code("invalid_pairing_receipt")
      }
    }

    private func readRequest() throws -> Request {
      guard let pairingPublishedAt else { throw InputError.code("pairing_not_published") }
      let value = try Self.readJSON(root.appendingPathComponent("request.json"),
                                    maximum: 512 * 1024, minimumDate: pairingPublishedAt)
      let required = sourceKeys.union(["schema", "syntheticOnly", "namespace", "runId", "source",
        "ownerRequestId", "roundIndex", "nativeExportReceiptSha256", "companionRequestArtifactPath",
        "pairingSha256", "requestSha256", "requestBytes", "requestFrameCount", "fragmentDataBytes",
        "requestTransportReceiptSha256", "frames"])
      guard Set(value.keys) == required,
            validSource(value, schema: "seal.canonical-paired-ios-request.v1"),
            value["source"] as? String == "companion-native-signing-round",
            value["pairingSha256"] as? String == Self.sha256(pairing),
            Self.integer(value["fragmentDataBytes"]) == 200,
            let runId = value["runId"] as? String, runId == expectedRunId,
            let owner = value["ownerRequestId"] as? String,
            !owner.isEmpty && owner.utf8.count <= 256,
            let round = Self.integer(value["roundIndex"]), (0...1024).contains(round),
            let receipt = value["nativeExportReceiptSha256"] as? String, Self.isDigest(receipt),
            Self.isDigest(value["requestTransportReceiptSha256"]),
            let path = value["companionRequestArtifactPath"] as? String,
            !path.isEmpty && path.utf8.count <= 1024,
            let hash = value["requestSha256"] as? String, Self.isDigest(hash),
            let frames = value["frames"] as? [String], Self.validCycle(frames),
            Self.integer(value["requestFrameCount"]) == frames.count else {
        throw InputError.code("invalid_request")
      }
      let raw = try Self.readRegular(root.appendingPathComponent("request.cbor"),
                                     maximum: 64 * 1024, minimumDate: pairingPublishedAt)
      guard Self.integer(value["requestBytes"]) == raw.count, Self.sha256(raw) == hash else {
        throw InputError.code("wrong_request_bytes")
      }
      return Request(frames: frames, runId: runId, ownerRequestId: owner, roundIndex: round,
                     requestSha256: hash, nativeExportReceiptSha256: receipt)
    }

    private func readResponseObserved() throws -> [String: Any] {
      guard let responsePublishedAt else { throw InputError.code("response_not_published") }
      let value = try Self.readJSON(root.appendingPathComponent("response-observed.json"),
                                    maximum: 512 * 1024, minimumDate: responsePublishedAt)
      let required = sourceKeys.union(["schema", "syntheticOnly", "namespace", "runId",
        "ownerRequestId", "roundIndex", "requestSha256", "responseFrameCount",
        "responseFramesSha256", "frames", "pixelEvidence"])
      guard let responseRenderedAt else { throw InputError.code("response_not_rendered") }
      let capture = try validateCapture(phase: "response", count: responseMatrices.count,
                                        minimumDate: responseRenderedAt)
      guard let request, Set(value.keys) == required,
            validSource(value, schema: "seal.canonical-paired-ios-response-observed.v1"),
            value["runId"] as? String == request.runId,
            value["ownerRequestId"] as? String == request.ownerRequestId,
            Self.integer(value["roundIndex"]) == request.roundIndex,
            value["requestSha256"] as? String == request.requestSha256,
            let frames = value["frames"] as? [String], Self.validCycle(frames),
            frames.count == responseMatrices.count,
            Self.integer(value["responseFrameCount"]) == frames.count,
            value["responseFramesSha256"] as? String == Self.frameCycleSha256(frames),
            let pixel = value["pixelEvidence"] as? [String: Any],
            Set(pixel.keys) == ["frameCount", "matchesNativeMatrixFragments", "captureAttempts", "frames"],
            Self.integer(pixel["frameCount"]) == frames.count,
            pixel["matchesNativeMatrixFragments"] as? Bool == true,
            let attempts = pixel["captureAttempts"] as? [[String: Any]],
            !attempts.isEmpty && attempts.count <= 128,
            let observed = pixel["frames"] as? [[String: Any]], observed.count == frames.count,
            observed.enumerated().allSatisfy({ index, item in
              Set(item.keys) == ["index", "total", "displayedPngSha256", "decodedUrSha256",
                                 "nativeMatrixSha256", "nativeMatrixUrSha256", "sandboxPngPath",
                                 "ordinalStable", "matchesNativeMatrixFragment"]
                && Self.integer(item["index"]) == index && Self.integer(item["total"]) == frames.count
                && item["ordinalStable"] as? Bool == true
                && item["matchesNativeMatrixFragment"] as? Bool == true
                && item["displayedPngSha256"] as? String == capture.pngSha256[index]
                && item["decodedUrSha256"] as? String == Self.sha256(Data(frames[index].utf8))
                && item["nativeMatrixSha256"] as? String
                  == self.responseMatrices[index]["modulesSha256"] as? String
                && item["nativeMatrixUrSha256"] as? String == Self.sha256(Data(frames[index].utf8))
                && self.isCapturePath(item["sandboxPngPath"] as? String,
                                      phase: "response", index: index)
            }) else { throw InputError.code("invalid_response_observation") }
      return value
    }

    private func validateResponseConsumed() throws -> String {
      guard let request else { throw InputError.code("missing_request") }
      guard let responsePublishedAt, let responseFramesSha256 else {
        throw InputError.code("response_not_published")
      }
      let value = try Self.readJSON(root.appendingPathComponent("response-consumed.json"),
                                    maximum: 512 * 1024, minimumDate: responsePublishedAt)
      let required = sourceKeys.union(["schema", "syntheticOnly", "namespace", "runId",
        "ownerRequestId", "roundIndex", "requestSha256", "responseFramesSha256",
        "responseFrameCount", "responseSha256", "responseBytes", "responseTransportReceiptSha256",
        "companionNativeAccepted", "preparedOperationId", "checkpointOperationId", "nativeReceiptSha256"])
      guard Set(value.keys) == required,
            validSource(value, schema: "seal.canonical-paired-ios-response-consumed.v1"),
            value["runId"] as? String == request.runId,
            value["ownerRequestId"] as? String == request.ownerRequestId,
            Self.integer(value["roundIndex"]) == request.roundIndex,
            value["requestSha256"] as? String == request.requestSha256,
            Self.integer(value["responseFrameCount"]) == responseMatrices.count,
            value["responseFramesSha256"] as? String == responseFramesSha256,
            value["companionNativeAccepted"] as? Bool == true,
            value["preparedOperationId"] as? String == request.ownerRequestId,
            value["checkpointOperationId"] as? String == request.ownerRequestId,
            Self.integer(value["responseBytes"]).map({ (1...(64 * 1024)).contains($0) }) == true,
            let responseHash = value["responseSha256"] as? String, Self.isDigest(responseHash),
            Self.isDigest(value["responseFramesSha256"]),
            Self.isDigest(value["responseTransportReceiptSha256"]),
            Self.isDigest(value["nativeReceiptSha256"]) else {
        throw InputError.code("invalid_response_receipt")
      }
      return responseHash
    }

    private func validateCapture(phase: String, count: Int,
                                 minimumDate: Date) throws -> (hash: String, pngSha256: [String]) {
      let url = root.appendingPathComponent("\(phase)-capture.json")
      let data = try Self.readRegular(url, maximum: 512 * 1024, minimumDate: minimumDate)
      guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            Set(value.keys) == ["schema", "syntheticOnly", "namespace", "phase", "frameCount", "frames"],
            value["schema"] as? String == "seal.canonical-paired-ios-capture.v1",
            value["syntheticOnly"] as? Bool == true,
            value["namespace"] as? String == namespace, value["phase"] as? String == phase,
            Self.integer(value["frameCount"]) == count,
            let frames = value["frames"] as? [[String: Any]], frames.count == count,
            frames.enumerated().allSatisfy({ index, frame in
              let name = String(format: "frame-%03d.png", index + 1)
              let png = try? Self.readRegular(
                root.appendingPathComponent("captures", isDirectory: true)
                  .appendingPathComponent(phase, isDirectory: true).appendingPathComponent(name),
                maximum: 16 * 1024 * 1024, minimumDate: minimumDate)
              return Set(frame.keys) == ["index", "total", "file", "pngBytes", "pngSha256"]
                && Self.integer(frame["index"]) == index && Self.integer(frame["total"]) == count
                && frame["file"] as? String == name
                && Self.integer(frame["pngBytes"]) == png?.count
                && frame["pngSha256"] as? String == png.map(Self.sha256)
            }) else { throw InputError.code("invalid_capture_receipt") }
      return (Self.sha256(data), frames.map { $0["pngSha256"] as! String })
    }

    private func isCapturePath(_ path: String?, phase: String, index: Int) -> Bool {
      guard let path else { return false }
      let expected = root.appendingPathComponent("captures", isDirectory: true)
        .appendingPathComponent(phase, isDirectory: true)
        .appendingPathComponent(String(format: "frame-%03d.png", index + 1)).path
      return path == expected
    }

    private var sourceKeys: Set<String> {
      ["network", "vaultCommit", "vaultTree", "companionCommit", "companionTree"]
    }
    private func sourceJSON(_ schema: String) -> [String: Any] {
      var value: [String: Any] = ["schema": schema, "syntheticOnly": true, "namespace": namespace]
      source.forEach { value[$0.key] = $0.value }
      return value
    }
    private func validSource(_ value: [String: Any], schema: String) -> Bool {
      value["schema"] as? String == schema && value["syntheticOnly"] as? Bool == true
        && value["namespace"] as? String == namespace
        && source.allSatisfy { value[$0.key] as? String == $0.value }
    }
    private func post(_ action: String) {
      CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        CFNotificationName("\(notificationPrefix)\(action)" as CFString), nil, nil, true)
    }
    private func waitFor(_ name: String, timeout: TimeInterval) throws {
      let file = root.appendingPathComponent(name), deadline = Date().addingTimeInterval(timeout)
      while !FileManager.default.fileExists(atPath: file.path) && Date() < deadline {
        Thread.sleep(forTimeInterval: 0.05)
      }
      guard FileManager.default.fileExists(atPath: file.path) else { throw InputError.code("timeout") }
    }

    private static func data(_ buffer: VaultMobileBuffer) -> Data? {
      guard let pointer = buffer.data, buffer.len > 0 else { return nil }
      return Data(bytes: pointer, count: buffer.len)
    }
    // The production ABI publishes bounded metadata and regenerates frames on
    // demand. Keep this excluded pixel oracle on the same lazy-frame contract.
    private static func lazyRoundFrames(_ result: VaultRoundDisplayResult,
                                        response: VaultRoundResponseHandle) -> [[String: Any]] {
      guard result.status == 0, let pointer = result.metadata_json.data,
            let metadata = IOSSigningRoundMetadata(bytes: UnsafeBufferPointer(
              start: pointer, count: result.metadata_json.len)) else { return [] }
      defer { metadata.close() }
      var frames: [[String: Any]] = []
      for index in 0..<metadata.count {
        let frame = vault_round_response_frame(response, UInt32(index))
        defer { vault_mobile_free(frame.modules) }
        guard frame.status == 0, frame.index == UInt32(index),
              frame.frame_count == UInt32(metadata.count),
              (21...117).contains(frame.side), frame.side % 4 == 1,
              frame.side <= UInt32(metadata.identity.maxSide),
              frame.modules.len == Int(frame.side * frame.side),
              let bytes = frame.modules.data else { return [] }
        let modules = Data(bytes: bytes, count: frame.modules.len)
        guard modules.allSatisfy({ $0 == 48 || $0 == 49 }),
              let text = String(data: modules, encoding: .ascii) else { return [] }
        frames.append(["index": index, "size": Int(frame.side), "modules": text,
                       "modulesSha256": sha256(modules)])
      }
      return frames
    }

    private static func displayFrames(_ buffer: VaultMobileBuffer) -> [[String: Any]] {
      guard let data = data(buffer), data.count <= 192 * 1024,
            let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let frames = value["frames"] as? [[String: Any]],
            !frames.isEmpty && frames.count <= 12,
            frames.allSatisfy({ frame in
              guard Set(frame.keys) == ["size", "modules"],
                    let size = integer(frame["size"]), (21...117).contains(size), size % 4 == 1,
                    let modules = frame["modules"] as? String else { return false }
              return modules.utf8.count == size * size && modules.utf8.allSatisfy { $0 == 48 || $0 == 49 }
            }) else { return [] }
      return frames.enumerated().map { index, frame in
        var copy = frame
        copy["index"] = index
        copy["modulesSha256"] = sha256(Data((frame["modules"] as! String).utf8))
        return copy
      }
    }
    fileprivate static func validCycle(_ frames: [String]) -> Bool {
      guard let first = frames.first else { return false }
      func messageType(_ frame: String) -> UInt32 {
        Array(frame.utf8).withUnsafeBufferPointer {
          vault_ur_message_type($0.baseAddress, $0.count)
        }
      }
      let family = messageType(first)
      guard [VAULT_UR_SIGN_REQUEST.rawValue, VAULT_UR_ROUND_REQUEST.rawValue,
             VAULT_UR_BATCH_REQUEST.rawValue].contains(family),
            (1...(family == VAULT_UR_ROUND_REQUEST.rawValue ? 180 : 128)).contains(frames.count),
            Set(frames).count == frames.count else { return false }
      return frames.enumerated().allSatisfy { index, frame in
        guard IOSQrFrameValidator.isValidFragment(frame), messageType(frame) == family else { return false }
        let pieces = frame.split(separator: "/", omittingEmptySubsequences: false)
        if pieces.count == 2 { return frames.count == 1 && !pieces[1].isEmpty }
        guard pieces.count == 3, !pieces[2].isEmpty else { return false }
        let sequence = pieces[1].split(separator: "-")
        return sequence.count == 2 && Int(sequence[0]) == index + 1 && Int(sequence[1]) == frames.count
      }
    }
    private static func frameCycleSha256(_ frames: [String]) -> String {
      sha256(Data((frames.joined(separator: "\n") + "\n").utf8))
    }
    private static func integer(_ value: Any?) -> Int? {
      guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
      return value.intValue
    }
    private static func isDigest(_ value: Any?) -> Bool {
      guard let value = value as? String else { return false }
      return IOSCanonicalPairedE2E.isHex(value, count: 64)
    }
    private static func isGit(_ value: String?) -> Bool {
      guard let value else { return false }
      return IOSCanonicalPairedE2E.isHex(value, count: 40)
        || IOSCanonicalPairedE2E.isHex(value, count: 64)
    }
    private static func sha256(_ data: Data) -> String {
      SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    private static func createPrivateDirectory(_ url: URL) {
      do { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700]) }
      catch {
        var existing = stat()
        precondition(lstat(url.path, &existing) == 0
          && existing.st_mode & S_IFMT == S_IFDIR,
          "Canonical paired private directory creation failed: \(error)")
      }
      var state = stat()
      precondition(lstat(url.path, &state) == 0 && state.st_mode & S_IFMT == S_IFDIR)
    }
    private static func readJSON(_ url: URL, maximum: Int,
                                 minimumDate: Date? = nil) throws -> [String: Any] {
      let data = try readRegular(url, maximum: maximum, minimumDate: minimumDate)
      guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw InputError.code("invalid_json")
      }
      return value
    }
    private static func readRegular(_ url: URL, maximum: Int,
                                    minimumDate: Date? = nil) throws -> Data {
      let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
      guard descriptor >= 0 else { throw InputError.code("missing_file") }
      defer { close(descriptor) }
      var before = stat(), after = stat(), pathBefore = stat(), pathAfter = stat()
      guard fstat(descriptor, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
            lstat(url.path, &pathBefore) == 0, pathBefore.st_mode & S_IFMT == S_IFREG,
            before.st_dev == pathBefore.st_dev, before.st_ino == pathBefore.st_ino,
            before.st_nlink == 1, before.st_size > 0, before.st_size <= maximum else {
        throw InputError.code("unsafe_file")
      }
      if let minimumDate {
        let modified = Date(timeIntervalSince1970: TimeInterval(before.st_mtimespec.tv_sec)
          + TimeInterval(before.st_mtimespec.tv_nsec) / 1_000_000_000)
        guard modified >= minimumDate.addingTimeInterval(-1) else {
          throw InputError.code("stale_file")
        }
      }
      let data = try FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        .read(upToCount: maximum + 1) ?? Data()
      guard data.count == Int(before.st_size), fstat(descriptor, &after) == 0,
            lstat(url.path, &pathAfter) == 0,
            before.st_dev == after.st_dev, before.st_ino == after.st_ino,
            after.st_dev == pathAfter.st_dev, after.st_ino == pathAfter.st_ino,
            before.st_size == after.st_size,
            before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
            before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
            before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
            before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec,
            before.st_ctimespec.tv_sec == pathBefore.st_ctimespec.tv_sec,
            before.st_ctimespec.tv_nsec == pathBefore.st_ctimespec.tv_nsec,
            after.st_ctimespec.tv_sec == pathAfter.st_ctimespec.tv_sec,
            after.st_ctimespec.tv_nsec == pathAfter.st_ctimespec.tv_nsec else {
        throw InputError.code("changed_file")
      }
      return data
    }
    private static func writeJSONExclusive(_ value: [String: Any], to url: URL) {
      let data = try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
      writeExclusive(data, to: url)
    }
    private static func writeExclusive(_ data: Data, to url: URL) {
      precondition((1...(512 * 1024)).contains(data.count))
      let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,
                            S_IRUSR | S_IWUSR)
      precondition(descriptor >= 0, "Canonical paired publication already exists")
      defer { close(descriptor) }
      data.withUnsafeBytes { bytes in
        var offset = 0
        while offset < bytes.count {
          let written = write(descriptor, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
          precondition(written > 0); offset += written
        }
      }
      precondition(fsync(descriptor) == 0)
    }
  }

  private static func isHex(_ value: String, count: Int) -> Bool {
    value.utf8.count == count && value.utf8.allSatisfy {
      ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102)
    }
  }
}
#endif
