#if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
import CryptoKit
import Darwin
import Foundation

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
    guard let index = arguments.firstIndex(of: "--vault-canonical-paired") else { return nil }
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
    let directory = "vault-app-e2e/signing-round-v1/base-ordinary-ironwood/rounds"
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
      notificationPrefix = "com.keplr.vizor.vault.canonical-paired.\(namespace)."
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
      let expected = documents.appendingPathComponent("vault-canonical-paired", isDirectory: true)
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
      var value = sourceJSON("vault.canonical-paired-ios-pairing-ready.v1")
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
      var value = sourceJSON("vault.canonical-paired-ios-response-native.v1")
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
      var value = sourceJSON("vault.canonical-paired-ios-response-ready.v1")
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
      var value = sourceJSON("vault.canonical-paired-ios-complete.v1")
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
            validSource(value, schema: "vault.canonical-paired-ios-pairing-consumed.v1"),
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
            validSource(value, schema: "vault.canonical-paired-ios-request.v1"),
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
            validSource(value, schema: "vault.canonical-paired-ios-response-observed.v1"),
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
            validSource(value, schema: "vault.canonical-paired-ios-response-consumed.v1"),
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
            value["schema"] as? String == "vault.canonical-paired-ios-capture.v1",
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
