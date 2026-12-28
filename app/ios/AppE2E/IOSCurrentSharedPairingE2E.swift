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
  static var refusalObserved: Bool { context?.refusalEvidence != nil }

  private enum Scenario: String {
    case ordinaryIronwood = "ordinary-ironwood"
    case ownIronwood = "sapling-own-ironwood"
    case externalIronwood = "sapling-external-ironwood"
    case p2pkh = "sapling-p2pkh"
    case refusal = "sapling-external-refusal"

    var inputPool: String { self == .ordinaryIronwood ? "ironwood" : "sapling" }
    var outputPool: String { self == .p2pkh ? "transparent" : "ironwood" }
  }

  private struct ExpectedReview {
    let address: String
    let amount: Int
    let fee: Int
    let leaving: Int
  }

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
  static func loadRequest(completion: @escaping (Result<[[UInt8]], InputError>) -> Void) {
    guard let context else { completion(.failure(.code("not_canonical_paired"))); return }
    context.loadRequest(completion: completion)
  }
  static func recordPairingExport(_ result: VaultNativeFinishResult) {
    context?.recordPairingExport(result)
  }
  static func recordPairingRender(_ result: VaultNativeDisplayResult) {
    context?.recordPairingRender(result)
  }
  static func recordAdoptionStatus(_ status: UInt32?) {
    if status == UInt32(VAULT_STATUS_EXTERNAL_SAPLING_RECIPIENT) {
      context?.recordRefusal("native_adoption_status")
    }
  }
  static func recordHiddenAcknowledgement(status: UInt32, outcome: UInt32) {
    guard let context, status == UInt32(VAULT_STATUS_EXTERNAL_SAPLING_RECIPIENT) else { return }
    precondition(outcome == 0)
    context.recordRefusal("native_hidden_acknowledgement_status")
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
          let frames = value["frames"] as? [[UInt8]], Context.validCycle(frames, family: VaultMessageKind.roundRequest.rawValue), frames.count > 1
    else { preconditionFailure("Canonical paired bundled request cycle is invalid") }
    precondition(!Context.validCycle(frames, family: VaultMessageKind.roundResponse.rawValue))
    var trailingByte = frames
    trailingByte[0].append(0)
    precondition(!Context.validCycle(trailingByte, family: VaultMessageKind.roundRequest.rawValue))
    var misordered = frames
    misordered.swapAt(0, 1)
    precondition(!Context.validCycle(misordered, family: VaultMessageKind.roundRequest.rawValue))
  }

  private struct Request {
    let frames: [[UInt8]]
    let runId: String
    let logicalOperationId: String
    let requestSha256: String
    let nativeExportReceiptSha256: String?
    let preparationHandle: String?
    let outboxUuid: String?
    let expectedReview: ExpectedReview?

    var identity: [String: Any] {
      var values: [String: Any] = [
        "runId": runId, "logicalOperationId": logicalOperationId,
        "roundIndex": 0, "requestSha256": requestSha256,
      ]
      values["companionPreparationHandle"] = preparationHandle
      values["companionOutboxUuid"] = outboxUuid
      values["nativeExportReceiptSha256"] = nativeExportReceiptSha256
      return values
    }
  }

  private final class Context {
    let namespace: String
    let notificationPrefix: String
    private let root: URL
    private let protectedReads: () -> Int
    private let authenticationEvents: () -> Int
    private let expectedRunId: String
    private let scenario: Scenario
    private let consumer: String
    private let source: [String: String]
    private let lock = NSLock()
    private var pairing = Data()
    private var pairingFrameCount = 0
    private var pairingAccepted = false
    private var request: Request?
    private var requestReadBaseline = 0
    private var authenticationBaseline = 0
    private var reviewOperationId: String?
    private var selectedPINPrompts = 0
    private(set) var refusalEvidence: String?
    private var observedResponseSha256: String?
    private var observedResponseBytes: Int?
    private var nativeReceiptSha256: String?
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
      precondition(selectedSource["network"] == "testnet")
      guard let scenario = Scenario(rawValue: environment["VAULT_CANONICAL_PAIRED_SCENARIO"] ?? "")
      else { preconditionFailure("Unknown canonical paired scenario") }
      self.scenario = scenario
      let consumer = environment["VAULT_CANONICAL_PAIRED_CONSUMER"] ?? "companion-native"
      precondition(["companion-native", "fixture-host-verifier"].contains(consumer))
      self.consumer = consumer
      precondition(Self.isDigest(selectedRunId))
      precondition(["vaultCommit", "vaultTree", "companionCommit", "companionTree"]
        .allSatisfy { Self.isGit(selectedSource[$0]) })
      let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      let expected = documents.appendingPathComponent("vault-canonical-paired", isDirectory: true)
        .appendingPathComponent(namespace, isDirectory: true)
      source = selectedSource
      expectedRunId = selectedRunId
      root = expected
      Self.createPrivateDirectory(root.deletingLastPathComponent())
      try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
      Self.createPrivateDirectory(root.appendingPathComponent("captures", isDirectory: true))
      var binding = sourceJSON("vault.canonical-paired-ios-run-binding.v2")
      binding["runId"] = selectedRunId
      Self.writeJSONExclusive(binding, to: root.appendingPathComponent("run-binding.json"))
    }

    func prepare() {
      for action in ["pairing-visible", "response-visible", "selected-pin-presented", "complete", "refusal-visible"] {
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
      guard result.status == 0, let count = Self.accountFrameCount(result.display) else {
        preconditionFailure("Malformed pairing display packet")
      }
      lock.lock(); defer { lock.unlock() }
      precondition(!pairing.isEmpty)
      pairingFrameCount = count
      Self.writeExclusive(pairing, to: root.appendingPathComponent("pairing.pb"))
      var value = sourceJSON("vault.canonical-paired-ios-pairing-ready.v2")
      value["runId"] = expectedRunId
      value["pairingSha256"] = Self.sha256(pairing)
      value["accountFrameCount"] = pairingFrameCount
      value["pairingBytes"] = pairing.count
      Self.writeJSONExclusive(value, to: root.appendingPathComponent("pairing-ready.json"))
      pairingPublishedAt = Date()
      post("pairing-ready")
    }

    func loadRequest(completion: @escaping (Result<[[UInt8]], InputError>) -> Void) {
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
      precondition(operation == request.logicalOperationId && round == 0)
      precondition(reviewOperationId == nil && protectedReads() == requestReadBaseline)
      precondition(authenticationEvents() == authenticationBaseline)
      guard let expected = request.expectedReview,
            value["final_round"] as? Bool == true, value["purpose"] as? String == "payment",
            let content = value["content"] as? [String: Any],
            Self.integer(content["fee_zat"]) == expected.fee,
            Self.integer(content["total_leaving_zat"]) == expected.leaving,
            let members = content["members"] as? [[String: Any]], members.count == 1,
            let facts = members[0]["review"] as? [String: Any],
            facts["network"] as? String == "testnet",
            let inputs = facts["inputs"] as? [[String: Any]],
            let outputs = facts["outputs"] as? [[String: Any]] else {
        preconditionFailure("Canonical paired review does not match the case oracle")
      }
      let authorizedInputs = inputs.filter { $0["authorization"] as? String == "required" }
      precondition(!authorizedInputs.isEmpty &&
                   authorizedInputs.allSatisfy { $0["pool"] as? String == scenario.inputPool },
                   "Canonical paired signing inputs have an unexpected pool")
      precondition(inputs.allSatisfy {
        $0["authorization"] as? String == "required" ||
          ($0["authorization"] as? String == "preauthorized_dummy" &&
           Self.integer($0["value_zat"]) == 0)
      }, "Canonical paired padding must be preauthorized and zero value")
      let recipients = outputs.filter {
        (Self.integer($0["amount_zat"]) ?? 0) > 0 &&
          ($0["role"] as? String != "owned_internal" || scenario == .ownIronwood)
      }
      let matches = recipients.filter {
        $0["pool"] as? String == scenario.outputPool &&
          $0["address"] as? String == expected.address &&
          Self.integer($0["amount_zat"]) == expected.amount &&
          (scenario == .ownIronwood
            ? ["owned_internal", "owned_external_payment"].contains($0["role"] as? String ?? "")
            : $0["role"] as? String == "external_payment")
      }
      precondition(matches.count == 1)
      precondition(scenario == .ownIronwood
        ? recipients.allSatisfy { $0["role"] as? String != "external_payment" }
        : recipients.count == 1)
      if scenario == .p2pkh {
        precondition(matches[0]["address_kind"] as? String == "transparent" &&
                     matches[0]["receiver_kind"] as? String == "transparent")
      }
      reviewOperationId = operation
    }

    func recordRefusal(_ evidence: String) {
      lock.lock(); defer { lock.unlock() }
      precondition(scenario == .refusal && request != nil && reviewOperationId == nil)
      if refusalEvidence == nil { refusalEvidence = evidence }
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
      assertCounters(reads: 2, pins: 1)
      precondition(withUnsafeBytes(of: result.response.display) { $0.contains { $0 != 0 } })
      precondition(withUnsafeBytes(of: result.response.acknowledgement) { $0.contains { $0 != 0 } })
      finishes = 1
    }

    func recordRedisplay(_ result: VaultRoundDisplayResult, response: VaultRoundResponseHandle) {
      let frames = Self.lazyRoundFrames(result, response: response)
      lock.lock(); defer { lock.unlock() }
      precondition(result.status == 0 && finishes == 1 && !frames.isEmpty)
      responseMatrices = frames
      guard let request else { preconditionFailure("Missing canonical paired request") }
      var value = sourceJSON("vault.canonical-paired-ios-response-native.v2")
      value.merge(request.identity) { _, new in new }
      value.merge(["frameCount": frames.count, "frames": frames]) { _, new in new }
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
      case "selected-pin-presented":
        lock.lock(); defer { lock.unlock() }
        precondition(scenario != .refusal && approvals == 1 && selectedPINPrompts == 0)
        selectedPINPrompts = 1
      case "complete":
        publishComplete()
      case "refusal-visible":
        publishRefusal()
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
      var value = sourceJSON("vault.canonical-paired-ios-response-ready.v2")
      value.merge([
        "responseSha256": observed["responseSha256"]!,
        "responseBytes": observed["responseBytes"]!,
        "selectedPINPromptDelta": selectedPINPrompts,
        "requestFrameCount": request.frames.count,
        "approvalCount": approvals, "signingFinishCount": finishes,
        "canonicalCoordinatorAccepted": true,
        "protectedReadDelta": protectedReads() - requestReadBaseline,
        "authenticationEventDelta": authenticationEvents() - authenticationBaseline,
        "responseFrameCount": responseMatrices.count,
        "responseFramesSha256": observed["responseFramesSha256"]!,
        "frames": observed["frames"]!, "pixelEvidence": observed["pixelEvidence"]!,
      ]) { _, new in new }
      value.merge(request.identity) { _, new in new }
      responseFramesSha256 = observed["responseFramesSha256"] as? String
      observedResponseSha256 = observed["responseSha256"] as? String
      observedResponseBytes = Self.integer(observed["responseBytes"])
      Self.writeJSONExclusive(value, to: root.appendingPathComponent("response-ready.json"))
      post("response-ready")
    }

    private func beginConsumedPolling() {
      DispatchQueue.global(qos: .userInitiated).async {
        do {
          try self.waitFor("response-consumed.json", timeout: 120)
          let acceptance = try self.validateResponseConsumed()
          DispatchQueue.main.async {
            self.lock.lock()
            self.validatedResponseSha256 = acceptance.response
            self.nativeReceiptSha256 = acceptance.receipt
            self.responsePublishedAt = nil
            self.lock.unlock()
            self.post("response-consumed")
          }
        } catch { preconditionFailure("Canonical paired response was not consumed: \(error)") }
      }
    }

    private func assertCounters(reads: Int, pins: Int) {
      precondition(protectedReads() == requestReadBaseline + reads)
      precondition(authenticationEvents() == authenticationBaseline)
      precondition(selectedPINPrompts == pins)
    }

    private func assertOwnerRetired(_ request: Request) {
      let bridge = NativeBridge.shared
      let snapshot = bridge.appE2ERuntimeSnapshot()
      precondition(!snapshot.canonicalSigningOwner && !snapshot.unifiedOwner &&
        !snapshot.unifiedPassive && !snapshot.cameraOwner && !snapshot.storageOwner &&
        !snapshot.vaultBusy && !snapshot.storageCleanupFault && !snapshot.canonicalCleanupFault &&
        !snapshot.unifiedCleanupFault)
      precondition(!bridge.appE2ERetainsSigningRoundResponse(
        nativeOperationId: request.logicalOperationId))
    }

    private func publishComplete() {
      lock.lock(); defer { lock.unlock() }
      guard let request, let validatedResponseSha256, let nativeReceiptSha256 else {
        preconditionFailure("Missing canonical paired acceptance")
      }
      assertOwnerRetired(request)
      assertCounters(reads: 2, pins: 1)
      precondition(approvals == 1 && finishes == 1 && scenario != .refusal)
      var value = sourceJSON("vault.canonical-paired-ios-complete.v2")
      value.merge(request.identity) { _, new in new }
      value.merge(["responseSha256": validatedResponseSha256, "nativeReceiptSha256": nativeReceiptSha256,
                   "consumer": consumer, "returnedHome": true,
                   "retainedNativeOwner": false, "retainedResponse": false]) { _, new in new }
      Self.writeJSONExclusive(value, to: root.appendingPathComponent("complete.json"))
      post("complete-written")
    }

    private func publishRefusal() {
      lock.lock(); defer { lock.unlock() }
      guard scenario == .refusal, let request, let refusalEvidence else {
        preconditionFailure("Missing canonical paired refusal")
      }
      assertOwnerRetired(request)
      assertCounters(reads: 0, pins: 0)
      precondition(reviewOperationId == nil && approvals == 0 && finishes == 0 &&
                   responseMatrices.isEmpty && responsePublishedAt == nil)
      let image = try! Self.readRegular(root.appendingPathComponent("refusal.png"),
                                        maximum: 16 * 1024 * 1024)
      var value = sourceJSON("vault.canonical-paired-ios-refused.v2")
      value.merge(request.identity) { _, new in new }
      value.merge(["nativeStatus": 27, "nativeStatusEvidence": refusalEvidence,
                   "code": "external_sapling_recipient", "refusalPngSha256": Self.sha256(image),
                   "approvals": 0, "selectedPINPrompts": 0, "protectedReads": 0,
                   "authenticationEvents": 0, "signingFinishes": 0, "responseFrames": 0,
                   "retainedNativeOwner": false, "retainedResponse": false]) { _, new in new }
      Self.writeJSONExclusive(value, to: root.appendingPathComponent("refused.json"))
      post("refusal-written")
    }

    private func validatePairingConsumed() throws {
      guard let pairingPublishedAt else { throw InputError.code("pairing_not_published") }
      let value = try Self.readJSON(root.appendingPathComponent("pairing-consumed.json"),
                                    maximum: 64 * 1024, minimumDate: pairingPublishedAt)
      let capture = try validateCapture(phase: "account", count: pairingFrameCount,
                                        minimumDate: pairingPublishedAt)
      let required = sourceKeys.union(["schema", "syntheticOnly", "namespace", "runId", "pairingSha256",
        "pairingBytes", "accountFrameCount", "accountTransportReceiptSha256", "captureReceiptSha256"])
      guard Set(value.keys) == required,
            validSource(value, schema: "vault.canonical-paired-ios-pairing-consumed.v2"),
            value["runId"] as? String == expectedRunId,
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
      let common = sourceKeys.union(["schema", "syntheticOnly", "namespace", "runId", "source",
        "logicalOperationId", "roundIndex", "pairingSha256", "requestSha256", "requestBytes",
        "requestFrameCount", "fragmentDataBytes", "requestTransportReceiptSha256", "frames"])
      let positive = ["nativeExportReceiptSha256", "companionPreparationHandle",
                      "companionOutboxUuid", "expectedReview"]
      guard Set(value.keys) == (scenario == .refusal ? common : common.union(positive)),
            validSource(value, schema: "vault.canonical-paired-ios-request.v2"),
            value["source"] as? String == (scenario == .refusal ? "public-refusal-fixture" : consumer),
            value["pairingSha256"] as? String == Self.sha256(pairing),
            Self.integer(value["fragmentDataBytes"]) == 200,
            let runId = value["runId"] as? String, runId == expectedRunId,
            let logical = value["logicalOperationId"] as? String, Self.isDigest(logical),
            Self.integer(value["roundIndex"]) == 0,
            Self.isDigest(value["requestTransportReceiptSha256"]),
            let hash = value["requestSha256"] as? String, Self.isDigest(hash),
            let frames = value["frames"] as? [[UInt8]],
            Self.validCycle(frames, family: VaultMessageKind.roundRequest.rawValue),
            Self.integer(value["requestFrameCount"]) == frames.count else {
        throw InputError.code("invalid_request")
      }
      let raw = try Self.readRegular(root.appendingPathComponent("request.pb"),
                                     maximum: 64 * 1024, minimumDate: pairingPublishedAt)
      guard Self.integer(value["requestBytes"]) == raw.count, Self.sha256(raw) == hash else {
        throw InputError.code("wrong_request_bytes")
      }
      if scenario == .refusal {
        return Request(frames: frames, runId: runId, logicalOperationId: logical,
                       requestSha256: hash, nativeExportReceiptSha256: nil,
                       preparationHandle: nil, outboxUuid: nil, expectedReview: nil)
      }
      guard let receipt = value["nativeExportReceiptSha256"] as? String, Self.isDigest(receipt),
            let handle = value["companionPreparationHandle"] as? String, Self.isAsciiToken(handle),
            let uuid = value["companionOutboxUuid"] as? String,
            UUID(uuidString: uuid)?.uuidString.lowercased() == uuid, handle != uuid, handle != logical,
            let review = value["expectedReview"] as? [String: Any],
            Set(review.keys) == ["destinationAddress", "destinationZat", "feeZat", "totalLeavingZat"],
            let address = review["destinationAddress"] as? String, Self.isAsciiToken(address, maximum: 512),
            scenario != .p2pkh || address.hasPrefix("tm"),
            let amount = Self.money(review["destinationZat"]), amount > 0,
            let fee = Self.money(review["feeZat"]),
            let leaving = Self.money(review["totalLeavingZat"]),
            leaving == fee + (scenario == .ownIronwood ? 0 : amount) else {
        throw InputError.code("invalid_positive_oracle")
      }
      return Request(frames: frames, runId: runId, logicalOperationId: logical,
                     requestSha256: hash, nativeExportReceiptSha256: receipt,
                     preparationHandle: handle, outboxUuid: uuid,
                     expectedReview: ExpectedReview(address: address, amount: amount, fee: fee, leaving: leaving))
    }

    private func readResponseObserved() throws -> [String: Any] {
      guard let responsePublishedAt else { throw InputError.code("response_not_published") }
      let value = try Self.readJSON(root.appendingPathComponent("response-observed.json"),
                                    maximum: 512 * 1024, minimumDate: responsePublishedAt)
      let required = sourceKeys.union(["schema", "syntheticOnly", "namespace", "runId",
        "logicalOperationId", "roundIndex", "requestSha256", "responseFrameCount",
        "responseFramesSha256", "responseSha256", "responseBytes", "frames", "pixelEvidence"])
      guard let responseRenderedAt else { throw InputError.code("response_not_rendered") }
      let capture = try validateCapture(phase: "response", count: responseMatrices.count,
                                        minimumDate: responseRenderedAt)
      guard let request, Set(value.keys) == required,
            validSource(value, schema: "vault.canonical-paired-ios-response-observed.v2"),
            value["runId"] as? String == request.runId,
            value["logicalOperationId"] as? String == request.logicalOperationId,
            Self.integer(value["roundIndex"]) == 0,
            value["requestSha256"] as? String == request.requestSha256,
            let frames = value["frames"] as? [[UInt8]],
            Self.validCycle(frames, family: VaultMessageKind.roundResponse.rawValue),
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
              Set(item.keys) == ["index", "total", "displayedPngSha256", "decodedFrameSha256",
                                 "nativeMatrixSha256", "nativeMatrixFrameSha256", "sandboxPngPath",
                                 "ordinalStable", "matchesNativeMatrixFragment"]
                && Self.integer(item["index"]) == index && Self.integer(item["total"]) == frames.count
                && item["ordinalStable"] as? Bool == true
                && item["matchesNativeMatrixFragment"] as? Bool == true
                && item["displayedPngSha256"] as? String == capture.pngSha256[index]
                && item["decodedFrameSha256"] as? String == Self.sha256(Data(frames[index]))
                && item["nativeMatrixSha256"] as? String
                  == self.responseMatrices[index]["modulesSha256"] as? String
                && item["nativeMatrixFrameSha256"] as? String == Self.sha256(Data(frames[index]))
                && self.isCapturePath(item["sandboxPngPath"] as? String,
                                      phase: "response", index: index)
            }) else { throw InputError.code("invalid_response_observation") }
      let raw = try Self.readRegular(root.appendingPathComponent("response.pb"),
                                     maximum: 64 * 1024, minimumDate: responseRenderedAt)
      guard Self.integer(value["responseBytes"]) == raw.count,
            value["responseSha256"] as? String == Self.sha256(raw) else {
        throw InputError.code("wrong_response_bytes")
      }
      return value
    }

    private func validateResponseConsumed() throws -> (response: String, receipt: String) {
      guard let request else { throw InputError.code("missing_request") }
      guard let responsePublishedAt, let responseFramesSha256 else {
        throw InputError.code("response_not_published")
      }
      let value = try Self.readJSON(root.appendingPathComponent("response-consumed.json"),
                                    maximum: 512 * 1024, minimumDate: responsePublishedAt)
      let required = sourceKeys.union(["schema", "syntheticOnly", "namespace", "runId",
        "logicalOperationId", "roundIndex", "requestSha256", "responseFramesSha256",
        "responseFrameCount", "responseSha256", "responseBytes", "responseTransportReceiptSha256",
        "consumer", "nativeAccepted", "companionPreparationHandle", "companionOutboxUuid",
        "nativeExportReceiptSha256", "nativeReceiptSha256"])
      guard Set(value.keys) == required,
            validSource(value, schema: "vault.canonical-paired-ios-response-consumed.v2"),
            value["runId"] as? String == request.runId,
            value["logicalOperationId"] as? String == request.logicalOperationId,
            Self.integer(value["roundIndex"]) == 0,
            value["requestSha256"] as? String == request.requestSha256,
            Self.integer(value["responseFrameCount"]) == responseMatrices.count,
            value["responseFramesSha256"] as? String == responseFramesSha256,
            value["consumer"] as? String == consumer,
            value["nativeAccepted"] as? Bool == true,
            value["companionPreparationHandle"] as? String == request.preparationHandle,
            value["companionOutboxUuid"] as? String == request.outboxUuid,
            value["nativeExportReceiptSha256"] as? String == request.nativeExportReceiptSha256,
            Self.integer(value["responseBytes"]) == observedResponseBytes,
            let responseHash = value["responseSha256"] as? String, responseHash == observedResponseSha256,
            Self.isDigest(value["responseTransportReceiptSha256"]),
            let receipt = value["nativeReceiptSha256"] as? String, Self.isDigest(receipt) else {
        throw InputError.code("invalid_response_receipt")
      }
      let data = try Self.readRegular(root.appendingPathComponent("native-acceptance.json"),
                                      maximum: 64 * 1024, minimumDate: responsePublishedAt)
      guard Self.sha256(data) == receipt,
            let native = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            Set(native.keys) == ["schema", "runId", "logicalOperationId", "companionPreparationHandle",
                                 "companionOutboxUuid", "requestSha256", "responseSha256",
                                 "consumer", "nativeAccepted", "nativeEvidenceSha256"],
            native["schema"] as? String == "vault.canonical-paired-ios-native-acceptance.v2",
            native["runId"] as? String == request.runId,
            native["logicalOperationId"] as? String == request.logicalOperationId,
            native["companionPreparationHandle"] as? String == request.preparationHandle,
            native["companionOutboxUuid"] as? String == request.outboxUuid,
            native["requestSha256"] as? String == request.requestSha256,
            native["responseSha256"] as? String == responseHash,
            native["consumer"] as? String == consumer, native["nativeAccepted"] as? Bool == true,
            Self.isDigest(native["nativeEvidenceSha256"]) else {
        throw InputError.code("wrong_native_acceptance_record")
      }
      return (responseHash, receipt)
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
      ["network", "vaultCommit", "vaultTree", "companionCommit", "companionTree", "scenario"]
    }
    private func sourceJSON(_ schema: String) -> [String: Any] {
      var value: [String: Any] = ["schema": schema, "syntheticOnly": true, "namespace": namespace]
      source.forEach { value[$0.key] = $0.value }
      value["scenario"] = scenario.rawValue
      return value
    }
    private func validSource(_ value: [String: Any], schema: String) -> Bool {
      value["schema"] as? String == schema && value["syntheticOnly"] as? Bool == true
        && value["namespace"] as? String == namespace
        && value["scenario"] as? String == scenario.rawValue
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
      for index in 0..<metadata.identity.frameCount {
        let frame = vault_round_response_frame(response, UInt32(index))
        defer { vault_mobile_free(frame.modules) }
        guard frame.status == 0, frame.index == UInt32(index),
              frame.frame_count == UInt32(metadata.identity.frameCount),
              (21...117).contains(frame.side), frame.side % 4 == 1,
              frame.side <= UInt32(metadata.identity.maxSide),
              frame.modules.len == (Int(frame.side * frame.side) + 7) / 8,
              let bytes = frame.modules.data else { return [] }
        guard bytes[frame.modules.len - 1] & 0x7f == 0 else { return [] }
        // Only the synthetic pixel oracle needs the unpacked reference text.
        var modules = Data(capacity: Int(frame.side * frame.side))
        for bit in 0..<Int(frame.side * frame.side) {
          let mask = UInt8(0x80) >> (bit % 8)
          modules.append(bytes[bit / 8] & mask == 0 ? 48 : 49)
        }
        let text = String(decoding: modules, as: UTF8.self)
        frames.append(["index": index, "size": Int(frame.side), "modules": text,
                       "modulesSha256": sha256(modules)])
      }
      return frames
    }

    private static func accountFrameCount(_ buffer: VaultMobileBuffer) -> Int? {
      guard let pointer = buffer.data, (5...96 * 1024).contains(buffer.len) else { return nil }
      let packet = UnsafeBufferPointer(start: pointer, count: buffer.len)
      let length = packet.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
      guard (1...1024).contains(length), 4 + length < packet.count,
            let metadata = try? JSONSerialization.jsonObject(with: Data(packet[4..<(4 + length)]))
              as? [String: Any], metadata["kind"] as? String == "account",
            metadata["ok"] as? Bool == true,
            let primary = metadata["frameSizes"] as? [Int], primary.count == 2,
            let coarse = metadata["coarserFrameSizes"] as? [[Int]], coarse.map(\.count) == [4, 8]
      else { return nil }
      var offset = 4 + length
      for side in primary + coarse.flatMap({ $0 }) {
        guard (21...117).contains(side), side % 4 == 1 else { return nil }
        offset += (side * side + 7) / 8
        guard offset <= packet.count, packet[offset - 1] & 0x7f == 0 else { return nil }
      }
      return offset == packet.count ? primary.count : nil
    }
    fileprivate static func validCycle(_ frames: [[UInt8]], family: UInt32) -> Bool {
      let limit = family == VaultMessageKind.roundRequest.rawValue
        ? IOSSigningRoundLimits.requestSourceParts : IOSSigningRoundLimits.maximumFrames
      guard (1...limit).contains(frames.count), Set(frames).count == frames.count else { return false }
      return frames.enumerated().allSatisfy { index, frame in
        IOSQrFrameValidator.isValidFragment(frame) &&
          frame.withUnsafeBufferPointer { vault_qr_frame_kind($0.baseAddress, $0.count) } == family &&
          isSourceFrame(frame, family: family, index: index, total: frames.count)
      }
    }

    // Validate the systematic pass (including packed shards) before handing
    // excluded paired fixture data to Rust for full validation.
    private static func isSourceFrame(_ frame: [UInt8], family: UInt32, index: Int, total: Int) -> Bool {
      var pos = 0
      func byte() -> Int {
        guard pos < frame.count else { return -1 }
        defer { pos += 1 }
        return Int(frame[pos])
      }
      func integer(_ tag: Int) -> Int {
        guard byte() == tag else { return -1 }
        var value = 0
        for shift in stride(from: 0, through: 14, by: 7) {
          let next = byte()
          guard next >= 0 else { return -1 }
          value |= (next & 127) << shift
          if next < 128 { return next == 0 && shift != 0 ? -1 : value }
        }
        return -1
      }
      guard integer(8) == 1, integer(16) == Int(family) else { return false }
      let length = integer(24)
      guard length > 0, byte() == 37 else { return false }
      pos += 4
      let shards = integer(40), first = integer(48), size = integer(58)
      guard (1...256).contains(shards), shards % total == 0, size > 0 else { return false }
      let packed = shards / total, shardBytes = 2 * ((length + 2 * shards - 1) / (2 * shards))
      guard first == index * packed, size == packed * shardBytes else { return false }
      pos += size
      guard pos == frame.count - 5, byte() == 69 else { return false }
      var crc: UInt32 = .max
      for octet in frame.dropLast(5) {
        crc ^= UInt32(octet)
        for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 1 ? 0xedb88320 : 0) }
      }
      return stride(from: 0, through: 24, by: 8).allSatisfy { byte() == Int((~crc >> $0) & 255) }
    }

    private static func frameCycleSha256(_ frames: [[UInt8]]) -> String {
      var input = Data()
      for frame in frames {
        withUnsafeBytes(of: UInt32(frame.count).bigEndian) { input.append(contentsOf: $0) }
        input.append(contentsOf: frame)
      }
      return sha256(input)
    }
    private static func integer(_ value: Any?) -> Int? {
      guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
      guard let exact = Int(value.stringValue) else { return nil }
      return exact
    }
    private static func money(_ value: Any?) -> Int? {
      guard let exact = integer(value), (0...2_100_000_000_000_000).contains(exact) else { return nil }
      return exact
    }
    private static func isAsciiToken(_ value: String, maximum: Int = 256) -> Bool {
      (1...maximum).contains(value.utf8.count) &&
        value.utf8.allSatisfy { (0x21...0x7e).contains($0) }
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
