#if DEBUG && SEAL_APP_E2E && targetEnvironment(simulator)
import CryptoKit
import Darwin
import Foundation

private let iosNativeProducerE2ENotificationCallback: CFNotificationCallback = { _, _, name, _, _ in
  IOSNativeProducerE2E.handleNotification(name)
}

/// Excluded Simulator evidence adapter for the fixed public native-producer
/// fixtures. Every cryptographic operation still enters the production C ABI.
enum IOSNativeProducerE2E {
  enum Profile: String, CaseIterable {
    case maximumNoChange = "maximum-no-change"
    case v5ExternalSapling = "v5-external-sapling"
    case v5OwnedInternalSapling = "v5-owned-internal-sapling"
    case testnetMaximum = "testnet-maximum-no-change"
    case testnetExternalSapling = "testnet-external-sapling"
    case testnetInternalSapling = "testnet-internal-sapling-self"
    case mainnetMaximum = "mainnet-maximum-no-change"
    case mainnetOrdinary = "mainnet-ordinary"
    case mainnetSelf = "mainnet-self-payment"
    case mainnetExternalSapling = "mainnet-external-sapling"
    case mainnetInternalSapling = "mainnet-internal-sapling-self"
    case mainImmediateThree = "main-immediate-3"
    case mainImmediateSeventeen = "main-immediate-17"
    case testImmediateThree = "test-immediate-3"
    case testImmediateSeventeen = "test-immediate-17"

    var network: IOSVaultNetwork {
      switch self {
      case .maximumNoChange, .v5ExternalSapling, .v5OwnedInternalSapling,
           .testnetMaximum, .testnetExternalSapling, .testnetInternalSapling,
           .testImmediateThree, .testImmediateSeventeen: return .testnet
      case .mainnetMaximum, .mainnetOrdinary, .mainnetSelf,
           .mainnetExternalSapling, .mainnetInternalSapling,
           .mainImmediateThree, .mainImmediateSeventeen: return .mainnet
      }
    }

    var isRoundtrip: Bool {
      switch self {
      case .maximumNoChange, .v5ExternalSapling, .v5OwnedInternalSapling: return false
      case .testnetMaximum, .testnetExternalSapling, .testnetInternalSapling,
           .mainnetMaximum, .mainnetOrdinary, .mainnetSelf,
           .mainnetExternalSapling, .mainnetInternalSapling,
           .mainImmediateThree, .mainImmediateSeventeen,
           .testImmediateThree, .testImmediateSeventeen: return true
      }
    }

    var isImmediate: Bool {
      switch self {
      case .mainImmediateThree, .mainImmediateSeventeen,
           .testImmediateThree, .testImmediateSeventeen: return true
      default: return false
      }
    }

    var startsExecutionLane: Bool {
      rawValue.hasSuffix("maximum-no-change") || self == .mainImmediateThree || self == .testImmediateThree
    }
  }

  struct Resource {
    let name: String
    let subdirectory: String
  }

  private static let schema = "seal.ios-native-producer-app-e2e.v1"
  private static let captureLabels = ["account", "review", "response", "complete"]
  private static var current: Context?

  static var isEnabled: Bool { profile != nil }
  static var requestFramesResource: Resource? {
    guard let profile else { return nil }
    return Resource(name: "request-frames", subdirectory: "seal-app-e2e/native-producer/\(profile.rawValue)")
  }

  private static var profile: Profile? {
    let arguments = ProcessInfo.processInfo.arguments
    guard let index = arguments.firstIndex(of: "--seal-native-producer-profile") else { return nil }
    guard index + 1 < arguments.count, let value = Profile(rawValue: arguments[index + 1]) else {
      preconditionFailure("Missing or invalid native-producer profile")
    }
    return value
  }

  static func awaitRuntimeVerification(protectedReads: @escaping () -> Int, nativeCreations: @escaping () -> Int) {
    precondition(Thread.isMainThread && current == nil)
    guard let profile else { preconditionFailure("Missing native-producer profile") }
    precondition(profile.network == IOSVaultNetwork.selected, "Fixture differs from the compiled native network")
    let context = Context(profile: profile, protectedReads: protectedReads, nativeCreations: nativeCreations)
    current = context
    context.awaitRuntimeVerification()
  }

  static func prepare() {
    guard let current else { preconditionFailure("Missing verified runtime context") }
    current.prepare()
  }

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
  static func recordPairingExport(_ result: SealNativeFinishResult) { current?.recordPairingExport(result) }
  static func recordPairingRender(_ result: SealNativeDisplayResult) { current?.recordPairingRender(result) }
  static func recordSpendReview(_ result: SealSpendReviewResult) { current?.recordSpendReview(result) }
  static func recordSpendBegin(_ result: SealNativeLeaseResult) { current?.recordSpendBegin(result) }
  static func recordSpendFinish(lease: SealNativeToken, result: SealNativeFinishResult) {
    current?.recordSpendFinish(lease: lease, result: result)
  }
  static func recordCanonicalResponse(_ response: UnsafeBufferPointer<UInt8>) {
    current?.recordCanonicalResponse(response)
  }
  static func recordSpendRender(before: SealSpendPhaseResult, result: SealNativeDisplayResult,
                                after: SealSpendPhaseResult) {
    current?.recordSpendRender(before: before, result: result, after: after)
  }
  static func recordSpendAbort(before: SealSpendPhaseResult, status: UInt32, after: SealSpendPhaseResult) {
    current?.recordSpendAbort(before: before, status: status, after: after)
  }
  static func flush() { current?.flush() }

  fileprivate static func handleNotification(_ name: CFNotificationName?) {
    guard let current, let name else { return }
    let raw = name.rawValue as String
    guard raw.hasPrefix(current.notificationPrefix + "capture-") else { return }
    let label = String(raw.dropFirst((current.notificationPrefix + "capture-").count))
    guard captureLabels.contains(label) else { return }
    DispatchQueue.main.async { current.capture(label) }
  }

  private final class Context {
    let profile: Profile
    let evidence: URL
    let responseFile: URL
    let executionMarker: URL
    let runId: String
    let runtimeNonce: String
    let notificationPrefix: String
    private let protectedReads: () -> Int
    private let nativeCreations: () -> Int
    private let lock = NSLock()
    private var sequence = 0
    private var events: [[String: Any]] = []
    private var snapshots: [[String: Any]] = []
    private var pairing: [String: Any] = [:]
    private var review: [String: Any] = [:]
    private var response: [String: Any] = [:]
    private var authenticationEvents: [[String: Any]] = []
    private var authenticationSequence = 0
    private var scanCaptureCount = 0
    private var cameraStopCount = 0
    private var runtimeEventCount = 0
    private var renderCount = 0
    private var responseLease: SealNativeToken?
    // The terminal callback follows confirmed capture stop. Its immutable
    // request owner outlives the camera's active state.
    private var expectedScanOwner: String?
    private var expectedFrameCount = 0
    private var cameraActive = false
    private var terminalScanResponseRecorded = false
    private var responseOperationId: String?
    private var sawMatchingRevocation = false
    private var fixture: [String: Any] = [:]
    private var expectedPairing = Data()
    private var executionAnchor = Data()
    private var execution: [String: Any] = [:]

    init(profile: Profile, protectedReads: @escaping () -> Int, nativeCreations: @escaping () -> Int) {
      self.profile = profile
      self.protectedReads = protectedReads
      self.nativeCreations = nativeCreations
      runId = ProcessInfo.processInfo.environment["SEAL_NATIVE_PRODUCER_RUN_ID"] ?? ""
      runtimeNonce = ProcessInfo.processInfo.environment["SEAL_NATIVE_PRODUCER_RUNTIME_NONCE"] ?? ""
      precondition(runId.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil)
      precondition(runtimeNonce.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil)
      let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      executionMarker = documents.appendingPathComponent("seal-ios-native-producer-\(runId)-execution.json")
      evidence = documents.appendingPathComponent("seal-ios-native-producer-\(profile.rawValue).json")
      responseFile = documents.appendingPathComponent("seal-ios-native-producer-\(profile.rawValue)-response.cbor")
      notificationPrefix = "com.chainapsis.seal.native-producer-e2e.\(profile.rawValue)."
    }

    func awaitRuntimeVerification() {
      let manager = FileManager.default
      try! manager.createDirectory(at: executionMarker.deletingLastPathComponent(), withIntermediateDirectories: true)
      executionAnchor = currentExecutionAnchor()
      execution = try! JSONSerialization.jsonObject(with: executionAnchor) as! [String: Any]
      execution["anchorSha256"] = Self.sha256(executionAnchor)
      let ready = executionMarker.deletingLastPathComponent()
        .appendingPathComponent("seal-ios-native-producer-\(runId)-runtime-ready.json")
      let ack = executionMarker.deletingLastPathComponent()
        .appendingPathComponent("seal-ios-native-producer-\(runId)-runtime-ack.json")
      if profile.startsExecutionLane {
        precondition((try? manager.attributesOfItem(atPath: ready.path)) == nil
          && (try? manager.attributesOfItem(atPath: ack.path)) == nil)
        try! executionAnchor.write(to: executionMarker, options: [.withoutOverwriting])
        let data = try! JSONSerialization.data(withJSONObject: [
          "schema": "seal.ios-native-producer-runtime-ready.v1", "execution": execution,
        ], options: [.sortedKeys])
        try! data.write(to: ready, options: [.atomic])
        let deadline = ProcessInfo.processInfo.systemUptime + 90
        while (try? manager.attributesOfItem(atPath: ack.path)) == nil {
          precondition(ProcessInfo.processInfo.systemUptime < deadline, "Runtime verification acknowledgement timed out")
          RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
      } else {
        precondition((try! Data(contentsOf: executionMarker)) == executionAnchor,
          "Native-producer execution container changed between profiles")
      }
      let attributes = try! manager.attributesOfItem(atPath: ack.path)
      precondition(attributes[.type] as? FileAttributeType == .typeRegular)
      let size = (attributes[.size] as! NSNumber).intValue
      precondition((1...4096).contains(size))
      let handle = try! FileHandle(forReadingFrom: ack)
      let data = (try! handle.read(upToCount: 4097)) ?? Data()
      try! handle.close()
      precondition(data.count == size && data.count <= 4096)
      let value = try! JSONSerialization.jsonObject(with: data) as! [String: String]
      precondition(value == ["schema": "seal.ios-native-producer-runtime-ack.v1", "runId": runId,
        "runtimeNonce": runtimeNonce, "anchorSha256": Self.sha256(executionAnchor)])
      precondition(currentExecutionAnchor() == executionAnchor
        && (try! Data(contentsOf: executionMarker)) == executionAnchor)
    }

    func prepare() {
      precondition(!executionAnchor.isEmpty)
      for url in [evidence, responseFile] where FileManager.default.fileExists(atPath: url.path) {
        try! FileManager.default.removeItem(at: url)
      }
      let directory = "seal-app-e2e/native-producer/\(profile.rawValue)"
      let manifestURL = Bundle.main.url(forResource: "manifest", withExtension: "json", subdirectory: directory)!
      let pairingURL = Bundle.main.url(forResource: "account-pairing", withExtension: "cbor", subdirectory: directory)!
      let framesURL = Bundle.main.url(forResource: "request-frames", withExtension: "json", subdirectory: directory)!
      let manifest = try! Data(contentsOf: manifestURL)
      expectedPairing = try! Data(contentsOf: pairingURL)
      let frames = try! Data(contentsOf: framesURL)
      let source = try! JSONSerialization.jsonObject(with: manifest) as! [String: Any]
      let pairingRecord = profile.isImmediate
        ? source["pairing"] as? [String: Any]
        : profile.isRoundtrip
          ? (source["files"] as? [String: Any])?["account"] as? [String: Any]
          : source["account_pairing"] as? [String: Any]
      let sourceCase = profile.isImmediate ? source["case"] as? String : source["fixture"] as? String
      precondition(sourceCase == profile.rawValue
        && source["network"] as? String == IOSVaultNetwork.selected.label
        && source["synthetic_only"] as? Bool == true
        && expectedPairing.count == pairingRecord?["bytes"] as? Int
        && expectedPairing.count == (profile.network == .mainnet ? 477 : 481)
        && frames.count <= 96 * 1024)
      let frameObject = try! JSONSerialization.jsonObject(with: frames) as! [String: Any]
      let fragments = frameObject["frames"] as! [String]
      precondition((1...128).contains(fragments.count))
      expectedFrameCount = fragments.count
      fixture = [
        "manifestSha256": Self.sha256(manifest),
        "accountPairingBytes": expectedPairing.count,
        "accountPairingSha256": Self.sha256(expectedPairing),
        "requestFramesSha256": Self.sha256(frames),
      ]
      let center = CFNotificationCenterGetDarwinNotifyCenter()
      for label in IOSNativeProducerE2E.captureLabels {
        CFNotificationCenterAddObserver(center, nil, iosNativeProducerE2ENotificationCallback,
          "\(notificationPrefix)capture-\(label)" as CFString, nil, .deliverImmediately)
      }
      record(kind: "process", label: "prepared")
    }

    func beginAuthentication() -> Int {
      lock.lock()
      authenticationSequence += 1
      let value = authenticationSequence
      authenticationEvents.append(["sequence": value, "event": "presented"])
      appendEventLocked(kind: "authentication", label: "presented", fields: ["authenticationSequence": value])
      writeLocked()
      lock.unlock()
      return value
    }

    func recordAuthentication(sequence: Int, source: String, accepted: Bool) {
      mutate {
        self.authenticationEvents.append([
          "sequence": sequence, "event": accepted ? "resolved" : "lateIgnored", "source": source,
        ])
        self.appendEventLocked(kind: "authentication", label: accepted ? "resolved" : "lateIgnored",
                               fields: ["authenticationSequence": sequence, "source": source])
      }
    }

    func recordCameraResponse(_ data: Data) {
      precondition(data.count <= 128 * 1024)
      let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
      mutate {
        guard object?["ok"] as? Bool == true,
              let owner = self.expectedScanOwner,
              object?["handle"] as? String == owner,
              let status = object?["status"] as? String,
              !self.terminalScanResponseRecorded else {
          preconditionFailure("Native-producer camera response changed owner")
        }
        let ordinal = self.scanCaptureCount + 1
        if status == "incomplete" {
          precondition(self.cameraActive && self.cameraStopCount == 0
            && ordinal < self.expectedFrameCount
            && object?["uniqueFragments"] as? Int == ordinal
            && object?["expectedFragments"] as? Int == self.expectedFrameCount,
            "Native-producer progress was duplicated, stale or out of order")
        } else {
          precondition(status == "sharedSpendAccepted" && !self.cameraActive
            && self.cameraStopCount == 1 && ordinal == self.expectedFrameCount,
            "Native-producer terminal response preceded confirmed camera stop")
          self.terminalScanResponseRecorded = true
        }
        self.scanCaptureCount += 1
        self.appendEventLocked(kind: "scan", label: "response", fields: [
          "ok": true, "status": status, "handle": owner, "ordinal": ordinal,
        ])
      }
    }

    func recordRuntimeEvent(_ event: [String: Any]) {
      guard event["kind"] as? String == "sharedSpend",
            let id = event["id"] as? String,
            let phase = event["phase"] as? String,
            let result = event["result"] as? [String: Any] else {
        preconditionFailure("Invalid native-producer runtime event")
      }
      mutate {
        self.runtimeEventCount += 1
        if self.responseOperationId == nil { self.responseOperationId = id }
        if phase == "revoked" && self.responseOperationId == id { self.sawMatchingRevocation = true }
        self.appendEventLocked(kind: "runtime", label: phase, fields: ["id": id, "result": result])
      }
    }

    func recordCameraStop(handle: String, wasRunning: Bool, confirmed: Bool) {
      mutate {
        precondition(self.expectedScanOwner == handle && self.cameraActive
          && wasRunning && confirmed && self.cameraStopCount == 0
          && !self.terminalScanResponseRecorded
          && self.scanCaptureCount == self.expectedFrameCount - 1,
          "Native-producer camera stop changed owner or response order")
        self.cameraActive = false
        self.cameraStopCount += 1
        self.appendEventLocked(kind: "camera", label: "stopped", fields: [
          "handle": handle, "wasRunning": wasRunning, "confirmed": confirmed,
        ])
      }
    }

    func recordPairingExport(_ result: SealNativeFinishResult) {
      let data = Self.data(result.response)
      mutate {
        guard result.status == 0, let data else { preconditionFailure("Native pairing export failed") }
        let exact = data == self.expectedPairing
        precondition(exact)
        self.pairing = [
          "status": result.status, "bytes": data.count, "sha256": Self.sha256(data),
          "fixtureBytes": self.expectedPairing.count,
          "fixtureSha256": Self.sha256(self.expectedPairing), "exactMatch": exact,
        ]
        self.appendEventLocked(kind: "pairing", label: "exported", fields: ["bytes": data.count])
      }
    }

    func recordPairingRender(_ result: SealNativeDisplayResult) {
      let data = Self.data(result.display)
      let matrices = data.flatMap(Self.matrices) ?? []
      mutate {
        self.pairing["renderStatus"] = result.status
        self.pairing["displayBytes"] = data?.count ?? 0
        self.pairing["frameCount"] = matrices.count
        self.pairing["matrices"] = matrices
        self.appendEventLocked(kind: "pairing", label: "rendered", fields: ["frameCount": matrices.count])
      }
    }

    func recordSpendReview(_ result: SealSpendReviewResult) {
      let json = Self.data(result.review_json)
      let binding = Self.binding(result.binding)
      let object: [String: Any]?
      if let json, let decoded = try? JSONSerialization.jsonObject(with: json) {
        object = decoded as? [String: Any]
      } else {
        object = nil
      }
      mutate {
        guard result.status == 0, let json, let object, binding.count == 7 else {
          preconditionFailure("Native producer review failed")
        }
        self.review = [
          "status": result.status,
          "bindingBytes": MemoryLayout<SealSpendBinding>.size,
          "reviewJsonBytes": json.count,
          "packetBytes": MemoryLayout<SealSpendBinding>.size + json.count,
          "binding": binding,
          "json": object,
        ]
        self.appendEventLocked(kind: "review", label: "native", fields: [
          "bindingBytes": MemoryLayout<SealSpendBinding>.size, "reviewJsonBytes": json.count,
        ])
      }
    }

    func recordSpendBegin(_ result: SealNativeLeaseResult) {
      mutate {
        self.appendEventLocked(kind: "spend", label: "begun", fields: ["status": result.status])
      }
    }

    func recordSpendFinish(lease: SealNativeToken, result: SealNativeFinishResult) {
      guard result.status == 0, let data = Self.data(result.response), !data.isEmpty else {
        preconditionFailure("Native producer finish returned no response")
      }
      try! data.write(to: responseFile, options: [.atomic])
      mutate {
        self.responseLease = lease
        self.response = ["bytes": data.count, "sha256": Self.sha256(data)]
        self.appendEventLocked(kind: "spend", label: "finished", fields: ["bytes": data.count])
      }
    }

    func recordCanonicalResponse(_ response: UnsafeBufferPointer<UInt8>) {
      guard let base = response.baseAddress else { preconditionFailure("Empty canonical response") }
      let data = Data(bytes: base, count: response.count)
      mutate {
        precondition(self.response["bytes"] as? Int == data.count)
        precondition(self.response["sha256"] as? String == Self.sha256(data))
      }
    }

    func recordSpendRender(before: SealSpendPhaseResult, result: SealNativeDisplayResult,
                           after: SealSpendPhaseResult) {
      let data = Self.data(result.display)
      let matrices = data.flatMap(Self.matrices) ?? []
      mutate {
        self.renderCount += 1
        self.response["render"] = [
          "beforeStatus": before.status, "beforePhase": before.phase,
          "renderStatus": result.status, "displayBytes": data?.count ?? 0,
          "afterStatus": after.status, "afterPhase": after.phase,
        ]
        self.response["frameCount"] = matrices.count
        self.response["matrices"] = matrices
        self.appendEventLocked(kind: "spend", label: "rendered", fields: ["frameCount": matrices.count])
      }
    }

    func recordSpendAbort(before: SealSpendPhaseResult, status: UInt32, after: SealSpendPhaseResult) {
      mutate {
        self.appendEventLocked(kind: "spend", label: "abort", fields: [
          "beforeStatus": before.status, "beforePhase": before.phase,
          "abortStatus": status, "afterStatus": after.status, "afterPhase": after.phase,
        ])
      }
    }

    func record(kind: String, label: String) {
      mutate { self.appendEventLocked(kind: kind, label: label) }
    }

    func recordScanStarted(handle: String) {
      mutate {
        precondition(self.expectedScanOwner == nil && !self.cameraActive
          && !self.terminalScanResponseRecorded && self.scanCaptureCount == 0
          && IOSSharedSpendBinding.isDigest(handle))
        self.expectedScanOwner = handle
        self.cameraActive = true
        self.appendEventLocked(kind: "scan", label: "started", fields: ["handle": handle])
      }
    }

    func capture(_ label: String) {
      lock.lock()
      if label == "account" {
        precondition(pairing["exactMatch"] as? Bool == true && pairing["renderStatus"] as? UInt32 == 0
          && (pairing["frameCount"] as? Int ?? 0) > 0)
      } else if label == "review" {
        precondition(review["bindingBytes"] as? Int == 224
          && (review["reviewJsonBytes"] as? Int ?? 0) > 0
          && (review["binding"] as? [String: String])?.count == 7)
      } else if label == "response" {
        guard let lease = responseLease else { preconditionFailure("Missing response lease") }
        let phase = seal_spend_phase(lease)
        let render = response["render"] as? [String: Any]
        precondition(phase.status == 0 && phase.phase == 8 && phase.remaining_ms > 0
          && render?["renderStatus"] as? UInt32 == 0
          && (response["frameCount"] as? Int ?? 0) > 0)
        response["cleanup"] = [
          "phaseBeforeStatus": phase.status, "phaseBefore": phase.phase,
          "phaseAfterStatus": NSNull(), "phaseAfter": NSNull(),
        ]
      } else if label == "complete" {
        guard var lease = responseLease else { preconditionFailure("Missing cleanup lease") }
        let phase = seal_spend_phase(lease)
        precondition(phase.status == 2 && phase.phase == 0 && phase.remaining_ms == 0 && sawMatchingRevocation)
        var cleanup = response["cleanup"] as? [String: Any] ?? [:]
        cleanup["phaseAfterStatus"] = phase.status
        cleanup["phaseAfter"] = phase.phase
        response["cleanup"] = cleanup
        withUnsafeMutableBytes(of: &lease) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
        withUnsafeMutableBytes(of: &responseLease) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
        responseLease = nil
      }
      let snapshot: [String: Any] = [
        "label": label, "protectedReads": protectedReads(), "nativeCreations": nativeCreations(),
        "authPresented": authenticationEvents.filter { $0["event"] as? String == "presented" }.count,
        "authResolved": authenticationEvents.filter { $0["event"] as? String == "resolved" }.count,
        "scanCaptureCount": scanCaptureCount, "cameraStopCount": cameraStopCount,
        "runtimeEventCount": runtimeEventCount, "renderCount": renderCount,
      ]
      snapshots.removeAll { $0["label"] as? String == label }
      snapshots.append(snapshot)
      appendEventLocked(kind: "capture", label: label)
      writeLocked()
      lock.unlock()
      post("\(label)-written")
    }

    func flush() { mutate {} }

    private func mutate(_ body: () -> Void) {
      lock.lock(); body(); writeLocked(); lock.unlock()
    }

    private func appendEventLocked(kind: String, label: String, fields: [String: Any] = [:]) {
      sequence += 1
      var event: [String: Any] = ["sequence": sequence, "kind": kind, "label": label]
      fields.forEach { event[$0.key] = $0.value }
      events.append(event)
      precondition(events.count <= 256)
    }

    private func writeLocked() {
      precondition(currentExecutionAnchor() == executionAnchor
        && (try! Data(contentsOf: executionMarker)) == executionAnchor,
        "Native-producer execution container changed during a profile")
      let value: [String: Any] = [
        "schema": IOSNativeProducerE2E.schema,
        "syntheticCustodyOnly": true,
        "network": IOSVaultNetwork.selected.label,
        "profile": profile.rawValue,
        "execution": execution,
        "fixture": fixture,
        "events": events,
        "snapshots": snapshots,
        "pairing": pairing,
        "review": review,
        "response": response,
        "authentication": [
          "presented": authenticationEvents.filter { $0["event"] as? String == "presented" }.count,
          "resolved": authenticationEvents.filter { $0["event"] as? String == "resolved" }.count,
          "events": authenticationEvents,
        ],
      ]
      let data = try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
      precondition(data.count <= 512 * 1024)
      try! data.write(to: evidence, options: [.atomic])
    }

    private func currentExecutionAnchor() -> Data {
      let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      let container = documents.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
      let attributes = try! FileManager.default.attributesOfItem(atPath: container.path)
      precondition(attributes[.type] as? FileAttributeType == .typeDirectory)
      return try! JSONSerialization.data(withJSONObject: [
        "schema": "seal.ios-native-producer-execution.v1", "runId": runId, "runtimeNonce": runtimeNonce,
        "dataContainer": container.path,
        "directoryDevice": (attributes[.systemNumber] as! NSNumber).stringValue,
        "directoryInode": (attributes[.systemFileNumber] as! NSNumber).stringValue,
      ], options: [.sortedKeys])
    }

    private func post(_ action: String) {
      CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        CFNotificationName("\(notificationPrefix)\(action)" as CFString), nil, nil, true)
    }

    private static func data(_ buffer: SealMobileBuffer) -> Data? {
      guard let pointer = buffer.data, buffer.len > 0 else { return nil }
      return Data(bytes: pointer, count: buffer.len)
    }

    private static func binding(_ value: SealSpendBinding) -> [String: String] {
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
            let decoded = try? JSONSerialization.jsonObject(with: data),
            let object = decoded as? [String: Any],
            let frames = object["frames"] as? [[String: Any]],
            !frames.isEmpty, frames.count <= IOSSharedSpendFrames.maximumFrames else { return nil }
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
  }
}
#endif
