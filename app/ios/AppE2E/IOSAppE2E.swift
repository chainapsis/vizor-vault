#if DEBUG && SEAL_APP_E2E && targetEnvironment(simulator)
import AVFoundation
import CryptoKit
import Darwin
import Flutter
import Foundation
import LocalAuthentication
import Security
import UIKit

private let iosAppE2ENotificationCallback: CFNotificationCallback = { _, _, name, _, _ in
  IOSAppE2E.handleTwoAppNotification(name)
}

// Compiled only for the isolated Simulator app. No system Keychain operation
// is performed; the only stored phrase comes from public test UI input.
// Simulator file protection observations are synthetic; syscalls, backup
// exclusion and the system protection setter still execute on actual files.
private final class IOSAppE2EFileProtection: IOSVaultExpectationTestProtection {
  private struct Identity: Hashable { let device: Int32; let inode: UInt64 }
  private var protected: Set<Identity> = []
  private func identity(_ url: URL) throws -> Identity {
    var info = stat()
    guard lstat(url.path, &info) == 0 else { throw IOSVaultFailure.unavailable }
    return Identity(device: info.st_dev, inode: info.st_ino)
  }
  func apply(_ url: URL) throws {
    try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
    protected.insert(try identity(url))
  }
  func verify(_ url: URL) throws {
    guard protected.contains(try identity(url)) else { throw IOSVaultFailure.corrupt }
  }
  func remove(_ url: URL) throws { protected.remove(try identity(url)) }
}

enum IOSAppE2E {
  // The two-app lane is enabled only by the explicit simulator launch flag.
  // Its namespace directory accepts one fresh atomic request, publishes the
  // actual native response hash, and requires the companion receipt-bound
  // handoff file before the UI test acknowledges the response as scanned.
  private struct TwoAppFileIdentity: Equatable {
    let device: Int32
    let inode: UInt64
    let size: Int64
    let modifiedSeconds: Int
    let modifiedNanoseconds: Int
    let changedSeconds: Int
    let changedNanoseconds: Int
  }

  private final class TwoAppContext {
    let namespace: String
    let profile: String?
    var isNativeWorker: Bool { profile != nil }
    var schemaStem: String {
      switch profile {
      case nil: return "ordinary"
      case "mixed_pool_v1": return "mixed-pool"
      case "linked_tex_v1": return "linked-tex"
      default: preconditionFailure("Unsupported two-app profile")
      }
    }
    let directory: URL
    var readyAt: Date?
    var state = "awaiting_home"
    var failure: String?
    var nativeResponseBytes: Int?
    var nativeResponseSha256: String?
    var nativeResponseAt: Date?
    var nativeResponseIdentity: TwoAppFileIdentity?
    var nativeResponseRetired = false
    var responseCaptureSha256s: [String] = []
    var responseCaptureManifestFinalized = false
    var handoffPolling = false

    init?() {
      let arguments = ProcessInfo.processInfo.arguments
      guard let index = arguments.firstIndex(of: "--seal-two-app-e2e") else { return nil }
      precondition(arguments.filter { $0 == "--seal-two-app-e2e" }.count == 1,
        "Duplicate two-app namespace flag")
      guard index + 1 < arguments.count else { preconditionFailure("Missing two-app namespace") }
      let value = arguments[index + 1]
      guard value.count == 16,
            value.allSatisfy({ ("0"..."9").contains(String($0)) || ("a"..."f").contains(String($0)) }) else {
        preconditionFailure("Invalid two-app namespace")
      }
      namespace = value
      let profileIndexes = arguments.indices.filter { arguments[$0] == "--seal-two-app-profile" }
      precondition(profileIndexes.count <= 1, "Duplicate two-app profile flag")
      if let profileIndex = profileIndexes.first {
        guard profileIndex + 1 < arguments.count,
              ["mixed_pool_v1", "linked_tex_v1"].contains(arguments[profileIndex + 1]) else {
          preconditionFailure("Invalid two-app profile")
        }
        profile = arguments[profileIndex + 1]
      } else {
        profile = nil
      }
      directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("seal-two-app", isDirectory: true)
        .appendingPathComponent(value, isDirectory: true)
    }

    func notification(_ action: String) -> CFString {
      "com.chainapsis.seal.two-app.\(namespace).\(action)" as CFString
    }
  }

  static let keychain = IOSAppE2EKeychain()
  private static var captures: [[String: Any]] = []
  private static var addressCaptures: [[String: Any]] = []
  private static var postFaultObservations = 0
  private static var postFaultCustody: [String: Any] = [:]
  private struct RetirementSnapshot { let record: Data?; let marker: Data?; let reads: Int; let removals: Int }
  private static var retirementSnapshots: [String: RetirementSnapshot] = [:]
  private static var retirementTerminals: [String: IOSVaultRetirementStatus] = [:]
  private static var retirementReceipts: [[String: Any]] = []
  private static var retirementEmptyObservations: [[String: Any]] = []
  private static var activityObserver: NSObjectProtocol?
  private static let evidence = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("seal-app-e2e-evidence.json")
  private static let signedResponse = evidence.deletingLastPathComponent()
    .appendingPathComponent("seal-app-e2e-signed-response.cbor")
  private static let twoApp = TwoAppContext()
  private static var twoAppObserversInstalled = false

  static func makeBridge() -> NativeBridge {
    precondition(Bundle.main.bundleIdentifier == "com.chainapsis.seal.e2e")
    precondition(ProcessInfo.processInfo.arguments.contains("--seal-app-e2e"))
    let profileFlags = ["--seal-multiple-recipient-e2e", "--seal-independent-batch-e2e",
      "--seal-mixed-pool-e2e", "--seal-linked-tex-e2e"]
    precondition(ProcessInfo.processInfo.arguments.filter { profileFlags.contains($0) }.count <= 1,
      "Conflicting excluded signing profile flags")
    precondition(!ProcessInfo.processInfo.arguments.contains("--seal-two-app-e2e") ||
      !ProcessInfo.processInfo.arguments.contains(where: { profileFlags.contains($0) }),
      "A dynamic two-app run cannot select a static injected fixture")
    try! FileManager.default.createDirectory(at: evidence.deletingLastPathComponent(), withIntermediateDirectories: true)
    for file in [evidence, signedResponse] {
      if FileManager.default.fileExists(atPath: file.path) { try! FileManager.default.removeItem(at: file) }
    }
    // This excluded test package stores only a public fixture in memory. Reset
    // its matching installation marker together with that synthetic custody.
    let directory = IOSFileVaultExpectations.forApp().directory
    if FileManager.default.fileExists(atPath: directory.path) {
      try! FileManager.default.removeItem(at: directory)
    }
    let expectations = IOSFileVaultExpectations(testDirectory: directory, testProtection: IOSAppE2EFileProtection())
    captures = []
    addressCaptures = []
    postFaultObservations = 0
    postFaultCustody = [:]
    retirementSnapshots = [:]; retirementTerminals = [:]
    retirementReceipts = []; retirementEmptyObservations = []
    if let twoApp {
      precondition(!FileManager.default.fileExists(atPath: twoApp.directory.path))
      try! FileManager.default.createDirectory(at: twoApp.directory, withIntermediateDirectories: true)
      installTwoAppObservers(twoApp)
      writeTwoAppResult()
    }
    if let activityObserver { NotificationCenter.default.removeObserver(activityObserver) }
    activityObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
      object: nil, queue: .main) { _ in
        guard keychain.corruptReads == 1, keychain.removals == 0 else { return }
        // Reinspect actual fixture storage after each post-fault app return.
        // The UI test returns once in guidance and again after Back to storage.
        let inventory = IOSVaultInventory.inspect(keychain: keychain, expectations: expectations)
        postFaultObservations += 1
        postFaultCustody = ["inspections": postFaultObservations, "inventory": inventory.rawValue,
          "expectationPresent": (try? expectations.read()) == true,
          "recordIsCorruptFixture": keychain.hasCorruptFixture]
        writeEvidence()
      }
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: expectations, admission: admission, sessions: IOSAppE2ESessions())
    return NativeBridge(testVault: coordinator, admission: admission,
      testInventory: {
        let inventory = IOSVaultInventory.inspect(keychain: keychain, expectations: expectations)
        let removals = keychain.removals
        if inventory == .empty, removals > 0 {
          let receipt: [String: Any] = ["removals": removals, "protectedReads": keychain.reads,
            "creations": keychain.creations, "expectationAbsent": markerSnapshot() == nil,
            "custodyAbsent": keychain.fixtureSnapshot() == nil]
          DispatchQueue.main.async {
            if retirementEmptyObservations.count < removals {
              precondition(retirementEmptyObservations.count + 1 == removals)
              retirementEmptyObservations.append(receipt); writeEvidence()
            }
          }
        }
        return inventory
      }, testCapabilities: {
        ["platform": "ios", "status": "available", "physicalValidation": false,
         "details": ["Synthetic test Keychain only. No OS custody evidence."],
         "profiles": [["id": "ios-keychain-user-presence", "status": "available",
                       "reason": "Excluded Simulator test adapter."]]]
      })
  }

  static func begin(_ handle: String) -> Int {
    precondition(Thread.isMainThread && captures.count < 4)
    captures.append(["handle": handle, "responses": [[String: Any]]()])
    return captures.count - 1
  }

  private static func installTwoAppObservers(_ context: TwoAppContext) {
    precondition(!twoAppObserversInstalled)
    twoAppObserversInstalled = true
    let center = CFNotificationCenterGetDarwinNotifyCenter()
    CFNotificationCenterAddObserver(center, nil, iosAppE2ENotificationCallback,
      context.notification("ready"), nil, .deliverImmediately)
    CFNotificationCenterAddObserver(center, nil, iosAppE2ENotificationCallback,
      context.notification("response-visible"), nil, .deliverImmediately)
    CFNotificationCenterAddObserver(center, nil, iosAppE2ENotificationCallback,
      context.notification("complete"), nil, .deliverImmediately)
    if context.isNativeWorker {
      CFNotificationCenterAddObserver(center, nil, iosAppE2ENotificationCallback,
        context.notification("capture-response"), nil, .deliverImmediately)
      CFNotificationCenterAddObserver(center, nil, iosAppE2ENotificationCallback,
        context.notification("capture-response-complete"), nil, .deliverImmediately)
    }
  }

  fileprivate static func handleTwoAppNotification(_ name: CFNotificationName?) {
    guard let twoApp, let name else { return }
    let raw = name.rawValue as String
    DispatchQueue.main.async {
      if raw == twoApp.notification("ready") as String { publishTwoAppReady() }
      else if raw == twoApp.notification("response-visible") as String { markTwoAppResponseVisible() }
      else if raw == twoApp.notification("complete") as String { completeTwoAppFlow() }
      else if raw == twoApp.notification("capture-response") as String { captureTwoAppResponseFrame() }
      else if raw == twoApp.notification("capture-response-complete") as String { finalizeTwoAppResponseCaptures() }
    }
  }

  private static func postTwoApp(_ action: String) {
    guard let twoApp else { return }
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
      CFNotificationName(twoApp.notification(action)), nil, nil, true)
  }

  private static func publishTwoAppReady() {
    guard let twoApp, twoApp.state == "awaiting_home", keychain.fixtureSnapshot() != nil else {
      preconditionFailure("Two-app ready was requested before protected fixture storage")
    }
    twoApp.readyAt = Date()
    var ready: [String: Any] = [
      "schema": "vizor.offline-\(twoApp.schemaStem)-signer-ready.v1",
      "syntheticOnly": true,
      "namespace": twoApp.namespace,
    ]
    if let profile = twoApp.profile { ready["profile"] = profile }
    writeAtomicJSON(ready, to: twoApp.directory.appendingPathComponent("signer-ready.json"))
    twoApp.state = "ready"
    writeTwoAppResult()
    postTwoApp("ready-written")
  }

  fileprivate static func loadTwoAppRequest(completion: @escaping (Result<[String], TwoAppInputError>) -> Void) {
    guard let twoApp else { completion(.failure(.code("not_two_app"))); return }
    DispatchQueue.global(qos: .userInitiated).async {
      let request = twoApp.directory.appendingPathComponent("request.json")
      let deadline = Date().addingTimeInterval(45)
      while !FileManager.default.fileExists(atPath: request.path) && Date() < deadline {
        Thread.sleep(forTimeInterval: 0.05)
      }
      let outcome: Result<[String], TwoAppInputError>
      do {
        guard let readyAt = twoApp.readyAt else { throw TwoAppInputError.code("not_ready") }
        let data = try readBoundedRegularFile(request, maximum: 96 * 1024, newerThan: readyAt)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let expectedKeys: Set<String> = twoApp.profile == nil
          ? ["schema", "syntheticOnly", "namespace", "frames"]
          : ["schema", "syntheticOnly", "namespace", "profile", "frames"]
        let expectedSchema = "vizor.offline-\(twoApp.schemaStem)-request.v1"
        guard let object,
              Set(object.keys) == expectedKeys,
              object["schema"] as? String == expectedSchema,
              isExactTrue(object["syntheticOnly"]),
              object["namespace"] as? String == twoApp.namespace,
              (twoApp.profile == nil || object["profile"] as? String == twoApp.profile),
              let frames = object["frames"] as? [String],
              (1...128).contains(frames.count), frames.allSatisfy(IOSQrFrameValidator.isValidFragment),
              twoApp.profile == nil || Set(frames).count == frames.count else {
          throw TwoAppInputError.code("invalid_request")
        }
        outcome = .success(frames)
      } catch let error as TwoAppInputError { outcome = .failure(error) }
      catch { outcome = .failure(.code("invalid_request")) }
      DispatchQueue.main.async {
        switch outcome {
        case .success:
          twoApp.state = "request_accepted"; twoApp.failure = nil; writeTwoAppResult()
        case .failure(let failure):
          twoApp.state = "request_rejected"; twoApp.failure = failure.value; writeTwoAppResult(); postTwoApp("request-rejected")
        }
        completion(outcome)
      }
    }
  }

  static func beginAddress(_ handle: String) -> (Int, String) {
    precondition(Thread.isMainThread)
    let sequence = ["rotated_external", "rotated_external", "internal_change", "other_account"]
    precondition(addressCaptures.count < sequence.count)
    let source = Bundle.main.url(forResource: "receive-qr-decoded", withExtension: "json", subdirectory: "seal-app-e2e")!
    let fixture = try! JSONSerialization.jsonObject(with: Data(contentsOf: source)) as! [String: Any]
    precondition(fixture["schema"] as? String == "seal.receive-qr-decoded.v1" && fixture["syntheticOnly"] as? Bool == true)
    let cases = fixture["cases"] as! [[String: String]]
    precondition(cases.count == 6)
    let item = cases.first { $0["name"] == sequence[addressCaptures.count] }!
    addressCaptures.append(["handle": handle, "name": item["name"]!, "address": item["address"]!, "stopped": false])
    return (addressCaptures.count - 1, item["address"]!)
  }

  static func addressStopped(_ index: Int) {
    precondition(Thread.isMainThread && addressCaptures[index]["stopped"] as? Bool == false)
    addressCaptures[index]["stopped"] = true
    writeEvidence()
  }

  static func flushEvidence() { writeEvidence() }

  private static func markerSnapshot() -> Data? {
    let path = IOSFileVaultExpectations.forApp().directory.appendingPathComponent("vault.expected")
    var info = stat()
    if lstat(path.path, &info) == -1 { precondition(errno == ENOENT); return nil }
    precondition(info.st_mode & S_IFMT == S_IFREG && info.st_size == 16)
    return try! Data(contentsOf: path)
  }

  static func retirementPrepared(id: String) {
    precondition(!Thread.isMainThread)
    let snapshot = RetirementSnapshot(record: keychain.fixtureSnapshot(), marker: markerSnapshot(),
      reads: keychain.reads, removals: keychain.removals)
    DispatchQueue.main.async {
      precondition(retirementSnapshots[id] == nil && retirementTerminals[id] == nil && retirementReceipts.count < 4)
      retirementSnapshots[id] = snapshot
    }
  }

  static func retirementReceipt(id: String, status: IOSVaultRetirementStatus) {
    precondition(Thread.isMainThread)
    if status == .absent { return }
    if let terminal = retirementTerminals[id] { precondition(terminal == status); return }
    let before = retirementSnapshots.removeValue(forKey: id)!
    let record = keychain.fixtureSnapshot(), marker = markerSnapshot()
    retirementReceipts.append(["status": status.rawValue, "protectedReadsBefore": before.reads,
      "protectedReadsAfter": keychain.reads, "removalsBefore": before.removals, "removalsAfter": keychain.removals,
      "creations": keychain.creations, "preconfirmBytesUnchanged": before.record == record && before.marker == marker,
      "custodyAbsent": record == nil, "expectationAbsent": marker == nil])
    retirementTerminals[id] = status; writeEvidence()
  }

  static func record(_ data: Data, index: Int) {
    precondition(Thread.isMainThread && data.count <= 128 * 1024)
    let response = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    precondition(response["ok"] as? Bool == true && response["handle"] as? String == captures[index]["handle"] as? String)
    var responses = captures[index]["responses"] as! [[String: Any]]
    precondition(responses.count < 128)
    responses.append(response)
    captures[index]["responses"] = responses
    if response["review"] != nil { captures[index]["final"] = response }
    writeEvidence()
    if let twoApp, response["review"] != nil {
      twoApp.state = "review_ready"
      writeTwoAppResult()
    }
  }

  static func recordSigningResponse(_ response: UnsafeBufferPointer<UInt8>) {
    precondition(!Thread.isMainThread && (1...1536).contains(response.count))
    // This public-fixture response is evidence from the real C signer. The
    // production coordinator still exclusively owns and clears its raw buffer.
    let responseData = Data(buffer: response)
    try! responseData.write(to: signedResponse, options: [.atomic])
    let responseCount = response.count
    let digest = sha256(responseData)
    var nativeResponseIdentity: TwoAppFileIdentity?
    if let twoApp, twoApp.isNativeWorker {
      nativeResponseIdentity = writeCreateOnce(
        responseData,
        to: twoApp.directory.appendingPathComponent("native-response.cbor")
      )
    }
    DispatchQueue.main.async {
      writeEvidence()
      if let twoApp {
        twoApp.nativeResponseBytes = responseCount
        twoApp.nativeResponseSha256 = digest
        twoApp.nativeResponseAt = Date()
        twoApp.nativeResponseIdentity = nativeResponseIdentity
        twoApp.state = "native_response"
        writeTwoAppResult()
        if twoApp.profile == nil { beginTwoAppHandoffPolling() }
      }
    }
  }

  private static func captureTwoAppResponseFrame() {
    guard let twoApp, twoApp.isNativeWorker, twoApp.state == "native_response",
          !twoApp.responseCaptureManifestFinalized, twoApp.responseCaptureSha256s.count < 6 else {
      preconditionFailure("Unexpected two-app response capture")
    }
    let windows = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap(\.windows)
    guard let window = windows.first(where: \.isKeyWindow), !window.bounds.isEmpty else {
      preconditionFailure("No foreground signer window for response capture")
    }
    let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
    let image = renderer.image { context in
      precondition(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
    }
    guard let png = image.pngData(), (1...(8 * 1024 * 1024)).contains(png.count),
          png.starts(with: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]) else {
      preconditionFailure("Invalid two-app response PNG")
    }
    let digest = sha256(png)
    precondition(!twoApp.responseCaptureSha256s.contains(digest), "Duplicate two-app response capture")
    let index = twoApp.responseCaptureSha256s.count + 1
    let destination = twoApp.directory.appendingPathComponent(
      String(format: "response-frame-%03d.png", index)
    )
    writeCreateOnce(png, to: destination)
    twoApp.responseCaptureSha256s.append(digest)
    writeTwoAppResult()
    postTwoApp("capture-response-written")
  }

  private static func finalizeTwoAppResponseCaptures() {
    guard let twoApp, twoApp.isNativeWorker, twoApp.state == "native_response",
          !twoApp.responseCaptureManifestFinalized,
          (1...6).contains(twoApp.responseCaptureSha256s.count),
          Set(twoApp.responseCaptureSha256s).count == twoApp.responseCaptureSha256s.count else {
      preconditionFailure("Invalid two-app response capture cycle")
    }
    writeCreateOnceJSON([
      "schema": "seal.two-app.\(twoApp.schemaStem)-response-captures.v1",
      "syntheticOnly": true,
      "namespace": twoApp.namespace,
      "profile": twoApp.profile!,
      "screenshotSha256s": twoApp.responseCaptureSha256s,
    ], to: twoApp.directory.appendingPathComponent("response-captures.json"))
    twoApp.responseCaptureManifestFinalized = true
    writeTwoAppResult()
    postTwoApp("capture-response-complete-written")
  }

  private static func markTwoAppResponseVisible() {
    guard let twoApp, twoApp.state == "native_response", twoApp.nativeResponseSha256 != nil,
          twoApp.profile == nil || twoApp.responseCaptureManifestFinalized else {
      preconditionFailure("Two-app response visibility was signalled before native output")
    }
    twoApp.state = "signed_response"
    writeTwoAppResult()
    if twoApp.isNativeWorker { beginTwoAppHandoffPolling() }
    postTwoApp("response-visible-written")
  }

  private static func beginTwoAppHandoffPolling() {
    guard let twoApp, !twoApp.handoffPolling, let expectedHash = twoApp.nativeResponseSha256,
          let responseDate = twoApp.nativeResponseAt else { return }
    twoApp.handoffPolling = true
    let expectedScreenshotSha256s = twoApp.responseCaptureSha256s
    DispatchQueue.global(qos: .userInitiated).async {
      let handoff = twoApp.directory.appendingPathComponent("handoff-complete.json")
      let deadline = Date().addingTimeInterval(115)
      while !FileManager.default.fileExists(atPath: handoff.path) && Date() < deadline {
        Thread.sleep(forTimeInterval: 0.05)
      }
      var failure: String?
      do {
        let data = try readBoundedRegularFile(handoff,
          maximum: twoApp.profile == nil ? 4096 : 96 * 1024, newerThan: responseDate)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        if twoApp.isNativeWorker {
          let linked = twoApp.profile == "linked_tex_v1"
          let commonKeys: Set<String> = ["schema", "syntheticOnly", "namespace", "profile", "source",
            "responseSha256", "screenshotSha256s", "frames", "finalizedReceiptSha256"]
          let expectedKeys = commonKeys.union(linked ? ["fundingTransactionId", "paymentTransactionId"] : ["transactionId"])
          guard let object,
                Set(object.keys) == expectedKeys,
                object["schema"] as? String == "vizor.offline-\(twoApp.schemaStem)-handoff-complete.v1",
                isExactTrue(object["syntheticOnly"]),
                object["namespace"] as? String == twoApp.namespace,
                object["profile"] as? String == twoApp.profile,
                object["source"] as? String == "actual-haze-app-qr-pixels",
                object["responseSha256"] as? String == expectedHash,
                let screenshotSha256s = object["screenshotSha256s"] as? [String],
                screenshotSha256s == expectedScreenshotSha256s,
                (1...6).contains(screenshotSha256s.count),
                Set(screenshotSha256s).count == screenshotSha256s.count,
                screenshotSha256s.allSatisfy(isLowercaseSha256),
                let frames = object["frames"] as? [String],
                frames.count == screenshotSha256s.count,
                validateResponseFrameCycle(frames),
                let finalizedReceiptSha256 = object["finalizedReceiptSha256"] as? String,
                isLowercaseSha256(finalizedReceiptSha256) else {
            throw TwoAppInputError.code("invalid_handoff")
          }
          if linked {
            guard let funding = object["fundingTransactionId"] as? String,
                  let payment = object["paymentTransactionId"] as? String,
                  isLowercaseSha256(funding), isLowercaseSha256(payment), funding != payment else {
              throw TwoAppInputError.code("invalid_handoff")
            }
          } else {
            guard let transactionId = object["transactionId"] as? String,
                  isLowercaseSha256(transactionId) else { throw TwoAppInputError.code("invalid_handoff") }
          }
        } else {
          guard let object,
                Set(object.keys) == ["schema", "syntheticOnly", "namespace", "responseSha256"],
                object["schema"] as? String == "vizor.offline-ordinary-handoff-complete.v1",
                isExactTrue(object["syntheticOnly"]),
                object["namespace"] as? String == twoApp.namespace,
                object["responseSha256"] as? String == expectedHash else {
            throw TwoAppInputError.code("invalid_handoff")
          }
        }
      } catch let error as TwoAppInputError { failure = error.value }
      catch { failure = "invalid_handoff" }
      if twoApp.isNativeWorker {
        do {
          try retireTwoAppNativeResponse(twoApp, expectedSha256: expectedHash)
        } catch {
          DispatchQueue.main.async {
            preconditionFailure("Could not retire exact two-app native response: \(error)")
          }
          return
        }
      }
      DispatchQueue.main.async {
        if twoApp.isNativeWorker { twoApp.nativeResponseRetired = true }
        if let failure {
          twoApp.state = "handoff_rejected"; twoApp.failure = failure; writeTwoAppResult(); postTwoApp("handoff-rejected")
        } else {
          twoApp.state = "handoff_accepted"; twoApp.failure = nil; writeTwoAppResult(); postTwoApp("handoff-accepted")
        }
      }
    }
  }

  private static func completeTwoAppFlow() {
    guard let twoApp, twoApp.state == "handoff_accepted",
          twoApp.profile == nil ||
            (twoApp.nativeResponseRetired &&
              pathIsAbsent(twoApp.directory.appendingPathComponent("native-response.cbor"))) else {
      preconditionFailure("Two-app completion was requested before bound handoff")
    }
    twoApp.state = "complete"
    writeTwoAppResult()
    postTwoApp("complete-written")
  }

  fileprivate enum TwoAppInputError: Error {
    case code(String)
    var value: String {
      switch self { case .code(let value): return value }
    }
  }

  private static func isExactTrue(_ value: Any?) -> Bool {
    guard let value = value as? NSNumber else { return false }
    return CFGetTypeID(value) == CFBooleanGetTypeID() && value.boolValue
  }

  private static func isLowercaseSha256(_ value: String) -> Bool {
    value.count == 64 && value.allSatisfy {
      ("0"..."9").contains(String($0)) || ("a"..."f").contains(String($0))
    }
  }

  private static func validateResponseFrameCycle(_ frames: [String]) -> Bool {
    guard (1...6).contains(frames.count) else { return false }
    let pattern = frames.count == 1
      ? #"^ur:bytes/[a-z]+$"#
      : #"^ur:bytes/([1-9][0-9]*)-([1-9][0-9]*)/[a-z]+$"#
    guard let expression = try? NSRegularExpression(pattern: pattern) else { return false }
    for (offset, frame) in frames.enumerated() {
      guard frame.count <= 4096, IOSQrFrameValidator.isValidFragment(frame) else { return false }
      let range = NSRange(frame.startIndex..<frame.endIndex, in: frame)
      guard let match = expression.firstMatch(in: frame, range: range), match.range == range else { return false }
      if frames.count > 1 {
        guard let indexRange = Range(match.range(at: 1), in: frame),
              let totalRange = Range(match.range(at: 2), in: frame),
              Int(frame[indexRange]) == offset + 1,
              Int(frame[totalRange]) == frames.count else { return false }
      }
    }
    return true
  }

  private static func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  private static func fileIdentity(_ info: stat) -> TwoAppFileIdentity {
    TwoAppFileIdentity(
      device: info.st_dev,
      inode: info.st_ino,
      size: info.st_size,
      modifiedSeconds: info.st_mtimespec.tv_sec,
      modifiedNanoseconds: info.st_mtimespec.tv_nsec,
      changedSeconds: info.st_ctimespec.tv_sec,
      changedNanoseconds: info.st_ctimespec.tv_nsec
    )
  }

  private static func pathIsAbsent(_ url: URL) -> Bool {
    var info = stat()
    if lstat(url.path, &info) == 0 { return false }
    return errno == ENOENT
  }

  private static func retireTwoAppNativeResponse(
    _ twoApp: TwoAppContext,
    expectedSha256: String
  ) throws {
    guard let expectedIdentity = twoApp.nativeResponseIdentity,
          isLowercaseSha256(expectedSha256) else {
      throw TwoAppInputError.code("missing_native_response_identity")
    }
    let source = twoApp.directory.appendingPathComponent("native-response.cbor")
    let descriptor = open(source.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
    guard descriptor >= 0 else { throw TwoAppInputError.code("missing_or_unsafe_native_response") }
    defer { close(descriptor) }
    var before = stat(), afterFirstRead = stat()
    guard fstat(descriptor, &before) == 0,
          before.st_mode & S_IFMT == S_IFREG,
          before.st_nlink == 1,
          (1...1536).contains(Int(before.st_size)),
          fileIdentity(before) == expectedIdentity else {
      throw TwoAppInputError.code("replaced_native_response")
    }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
    let firstBytes = try handle.read(upToCount: 1537) ?? Data()
    guard firstBytes.count == Int(before.st_size),
          fstat(descriptor, &afterFirstRead) == 0,
          fileIdentity(afterFirstRead) == expectedIdentity,
          sha256(firstBytes) == expectedSha256 else {
      throw TwoAppInputError.code("mismatched_native_response")
    }

    var current = stat()
    guard lstat(source.path, &current) == 0,
          current.st_mode & S_IFMT == S_IFREG,
          current.st_nlink == 1,
          fileIdentity(current) == expectedIdentity else {
      throw TwoAppInputError.code("replaced_native_response")
    }
    let quarantine = twoApp.directory.appendingPathComponent(
      ".native-response.cbor.\(UUID().uuidString).retiring"
    )
    guard renamex_np(source.path, quarantine.path, UInt32(RENAME_EXCL)) == 0 else {
      throw TwoAppInputError.code("native_response_retirement_failed")
    }
    var heldAfterRename = stat(), quarantined = stat()
    guard fstat(descriptor, &heldAfterRename) == 0,
          lstat(quarantine.path, &quarantined) == 0,
          quarantined.st_mode & S_IFMT == S_IFREG,
          quarantined.st_nlink == 1,
          fileIdentity(quarantined) == fileIdentity(heldAfterRename),
          quarantined.st_dev == expectedIdentity.device,
          quarantined.st_ino == expectedIdentity.inode,
          quarantined.st_size == expectedIdentity.size,
          quarantined.st_mtimespec.tv_sec == expectedIdentity.modifiedSeconds,
          quarantined.st_mtimespec.tv_nsec == expectedIdentity.modifiedNanoseconds else {
      if pathIsAbsent(source) {
        _ = renamex_np(quarantine.path, source.path, UInt32(RENAME_EXCL))
      }
      throw TwoAppInputError.code("replaced_native_response")
    }
    try handle.seek(toOffset: 0)
    let secondBytes = try handle.read(upToCount: 1537) ?? Data()
    var afterSecondRead = stat()
    guard secondBytes.count == Int(expectedIdentity.size),
          sha256(secondBytes) == expectedSha256,
          fstat(descriptor, &afterSecondRead) == 0,
          fileIdentity(afterSecondRead) == fileIdentity(heldAfterRename) else {
      if pathIsAbsent(source) {
        _ = renamex_np(quarantine.path, source.path, UInt32(RENAME_EXCL))
      }
      throw TwoAppInputError.code("mismatched_native_response")
    }
    guard unlink(quarantine.path) == 0, pathIsAbsent(source), pathIsAbsent(quarantine) else {
      throw TwoAppInputError.code("native_response_retirement_failed")
    }
  }

  private static func writeCreateOnceJSON(_ value: [String: Any], to url: URL) {
    let data = try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    precondition(data.count <= 512 * 1024)
    writeCreateOnce(data, to: url)
  }

  @discardableResult
  private static func writeCreateOnce(_ data: Data, to url: URL) -> TwoAppFileIdentity {
    let temporary = url.deletingLastPathComponent()
      .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).pending")
    precondition(!FileManager.default.fileExists(atPath: url.path))
    do {
      try data.write(to: temporary, options: [.atomic])
      guard link(temporary.path, url.path) == 0 else {
        throw TwoAppInputError.code("create_once_failed")
      }
      try FileManager.default.removeItem(at: temporary)
      var published = stat()
      guard lstat(url.path, &published) == 0,
            published.st_mode & S_IFMT == S_IFREG,
            published.st_nlink == 1,
            Int(published.st_size) == data.count else {
        throw TwoAppInputError.code("unsafe_published_file")
      }
      return fileIdentity(published)
    } catch {
      try? FileManager.default.removeItem(at: temporary)
      preconditionFailure("Could not publish create-once two-app evidence: \(error)")
    }
  }

  private static func readBoundedRegularFile(_ url: URL, maximum: Int, newerThan minimumDate: Date) throws -> Data {
    let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
    guard descriptor >= 0 else { throw TwoAppInputError.code("missing_or_unsafe_file") }
    defer { close(descriptor) }
    var before = stat(), after = stat()
    guard fstat(descriptor, &before) == 0, before.st_mode & S_IFMT == S_IFREG, before.st_nlink == 1,
          before.st_size > 0, before.st_size <= maximum else { throw TwoAppInputError.code("invalid_file") }
    let modified = Date(timeIntervalSince1970: TimeInterval(before.st_mtimespec.tv_sec)
      + TimeInterval(before.st_mtimespec.tv_nsec) / 1_000_000_000)
    guard modified >= minimumDate else { throw TwoAppInputError.code("stale_file") }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
    let data = try handle.readToEnd() ?? Data()
    guard data.count == Int(before.st_size), data.count <= maximum, fstat(descriptor, &after) == 0,
          before.st_dev == after.st_dev, before.st_ino == after.st_ino, before.st_size == after.st_size,
          before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
          before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec else {
      throw TwoAppInputError.code("changed_file")
    }
    return data
  }

  private static func writeTwoAppResult() {
    guard let twoApp else { return }
    var result: [String: Any] = ["schema": "seal.two-app.signer-result.v1", "syntheticOnly": true,
      "namespace": twoApp.namespace, "state": twoApp.state, "captures": captures,
      "protectedReads": keychain.reads, "nativeCreations": keychain.creations]
    if let profile = twoApp.profile {
      result["profile"] = profile
      result["responseCaptureSha256s"] = twoApp.responseCaptureSha256s
      result["responseCaptureManifestFinalized"] = twoApp.responseCaptureManifestFinalized
    }
    if let failure = twoApp.failure { result["failure"] = failure }
    if let bytes = twoApp.nativeResponseBytes, let digest = twoApp.nativeResponseSha256 {
      result["nativeResponse"] = ["bytes": bytes, "sha256": digest]
    }
    writeAtomicJSON(result, to: twoApp.directory.appendingPathComponent("result.json"))
  }

  private static func writeAtomicJSON(_ value: [String: Any], to url: URL) {
    let data = try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    precondition(data.count <= 512 * 1024)
    try! data.write(to: url, options: [.atomic])
  }

  private static func writeEvidence() {
    precondition(Thread.isMainThread)
    let bytes = try! JSONSerialization.data(withJSONObject: [
      "schema": "seal.ios-app-review.v1", "captures": captures, "addressCaptures": addressCaptures,
      "nativeCreations": keychain.creations, "protectedReads": keychain.reads,
      "corruptFixtureReads": keychain.corruptReads,
      "postFaultCustody": postFaultCustody,
      "retirementReceipts": retirementReceipts, "retirementEmptyObservations": retirementEmptyObservations,
      "cameraAuthorization": AVCaptureDevice.authorizationStatus(for: .video).rawValue,
    ], options: [.sortedKeys])
    precondition(bytes.count <= 256 * 1024)
    try! bytes.write(to: evidence, options: [.atomic])
  }
}

private struct IOSAppE2ESessions: IOSVaultNativeSessions {
  func begin(_ binding: HazeNativeBinding) -> HazeNativeLeaseResult { haze_native_begin(binding) }
  func beginIndependentBatch(_ binding: HazeNativeBatchBinding) -> HazeNativeLeaseResult {
    haze_native_begin_independent_batch(binding)
  }
  func beginLinkedTex(_ binding: HazeNativeLinkedTexBinding) -> HazeNativeLeaseResult {
    haze_native_begin_linked_tex(binding)
  }
  func finish(_ lease: HazeNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> HazeNativeFinishResult {
    haze_native_finish(lease, protected.baseAddress, protected.count)
  }
  func renderResponse(_ lease: HazeNativeToken, _ response: UnsafeBufferPointer<UInt8>) -> HazeNativeDisplayResult {
    IOSAppE2E.recordSigningResponse(response)
    return haze_native_render_response(lease, response.baseAddress, response.count)
  }
  func beginPhrase() -> HazePhraseBeginResult { haze_phrase_reveal_begin() }
  func beginReviewScan(_ profile: IOSVaultReviewProfile, _ protected: UnsafeBufferPointer<UInt8>) -> HazeVaultScanResult {
    switch profile {
    case .ordinary: return haze_vault_begin_review_scan(protected.baseAddress, protected.count)
    case .multipleRecipientV1:
      return haze_vault_begin_multiple_recipient_review_scan(protected.baseAddress, protected.count)
    case .mixedPoolV1:
      return haze_vault_begin_mixed_pool_review_scan(protected.baseAddress, protected.count)
    case .independentTransactionBatchV1:
      return haze_vault_begin_independent_batch_review_scan(protected.baseAddress, protected.count)
    case .linkedTexV1:
      return haze_vault_begin_linked_tex_review_scan(protected.baseAddress, protected.count)
    }
  }
  func revealPhrase(_ handle: HazeNativeToken, _ protected: UnsafeBufferPointer<UInt8>, _ output: UnsafeMutableBufferPointer<UInt8>) -> UInt32 {
    haze_vault_reveal_phrase(handle, protected.baseAddress, protected.count, output.baseAddress, output.count)
  }
  func abortDraft(_ token: HazeNativeToken) -> UInt32 { haze_vault_abort(token) }
  func abortSigning(_ lease: HazeNativeToken) -> UInt32 { haze_native_abort(lease, 1) }
  func cancelHandle(_ handle: HazeNativeToken) -> UInt32 { haze_native_cancel_handle(handle) }
  func reset() -> Bool { IOSNativeOwner.reset() }
}

final class IOSAppE2EKeychain: IOSVaultKeychain {
  private let lock = NSLock()
  private var record: Data?
  private var metadata: [String: Any]?
  private var creationCount = 0
  private var readCount = 0
  private var corruptReadCount = 0
  private var removalCount = 0
  var removals: Int { lock.lock(); defer { lock.unlock() }; return removalCount }
  var creations: Int { lock.lock(); defer { lock.unlock() }; return creationCount }
  var reads: Int { lock.lock(); defer { lock.unlock() }; return readCount }
  var corruptReads: Int { lock.lock(); defer { lock.unlock() }; return corruptReadCount }
  func fixtureSnapshot() -> Data? { lock.lock(); defer { lock.unlock() }; return record }
  var hasCorruptFixture: Bool {
    lock.lock(); defer { lock.unlock() }
    return record?.count == 80 && record?.allSatisfy({ $0 == 255 }) == true
  }

  func add(_ query: CFDictionary) -> OSStatus {
    lock.lock(); defer { lock.unlock() }
    guard record == nil else { return errSecDuplicateItem }
    var values = query as! [String: Any]
    guard let value = values.removeValue(forKey: kSecValueData as String),
          CFGetTypeID(value as CFTypeRef) == CFDataGetTypeID() else { return errSecParam }
    let bytes = value as! CFData
    guard CFDataGetLength(bytes) == 80, let pointer = CFDataGetBytePtr(bytes) else { return errSecParam }
    record = Data(bytes: pointer, count: 80)
    values.removeValue(forKey: kSecUseAuthenticationContext as String)
    values[kSecAttrAccessible as String] = kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
    metadata = values
    creationCount += 1
    return errSecSuccess
  }

  func copy(_ query: CFDictionary) -> (OSStatus, CFTypeRef?) {
    let values = query as! [String: Any]
    let context = values[kSecUseAuthenticationContext as String] as! LAContext
    lock.lock()
    let data = record
    let attributes = metadata
    let inventory = values[kSecReturnAttributes as String] as? Bool == true
    if !inventory { readCount += 1 }
    lock.unlock()
    guard let data, let attributes else { return (errSecItemNotFound, nil) }
    if inventory {
      precondition(context.interactionNotAllowed && context.touchIDAuthenticationAllowableReuseDuration == 0)
      return (errSecSuccess, attributes as CFDictionary)
    }
    DispatchQueue.main.async { IOSAppE2E.flushEvidence() }
    precondition(!Thread.isMainThread && !context.interactionNotAllowed && context.touchIDAuthenticationAllowableReuseDuration == 0)
    let (status, corruptFixture) = IOSAppE2EAuthentication().authorize()
    if status == errSecSuccess && corruptFixture {
      // Persistent semantic corruption of this excluded public fixture only.
      // Metadata remains valid so public inventory cannot validate the record.
      let invalid = Data(repeating: 255, count: 80)
      lock.lock(); record = invalid; corruptReadCount += 1; lock.unlock()
      DispatchQueue.main.async { IOSAppE2E.flushEvidence() }
      return (status, invalid as CFData)
    }
    return status == errSecSuccess ? (status, data as CFData) : (status, nil)
  }

  func delete(_ query: CFDictionary) -> OSStatus {
    let values = query as! [String: Any]
    precondition(Set(values.keys) == Set(IOSVaultQueries.identity().keys).union([kSecUseAuthenticationContext as String]))
    precondition(IOSVaultQueries.identity().allSatisfy { (values[$0.key] as? NSObject)?.isEqual($0.value) == true })
    let context = values[kSecUseAuthenticationContext as String] as! LAContext
    precondition(context.interactionNotAllowed && context.touchIDAuthenticationAllowableReuseDuration == 0)
    lock.lock(); defer { lock.unlock() }
    removalCount += 1
    guard record != nil else { return errSecItemNotFound }
    record = nil; metadata = nil
    return errSecSuccess
  }
}

// SecItemCopyMatching normally blocks its worker. This synthetic replacement
// waits for a test UIAlert action and never presents or evaluates LAContext.
private final class IOSAppE2EAuthentication {
  private let condition = NSCondition()
  private var status: OSStatus?
  private var corruptFixture = false
  private weak var alert: UIAlertController?
  private var observer: NSObjectProtocol?

  func authorize() -> (OSStatus, Bool) {
    DispatchQueue.main.async {
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }
      guard var presenter = scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController else {
        self.finish(errSecNotAvailable); return
      }
      if let phrase = presenter.presentedViewController as? IOSPhraseViewController { presenter = phrase }
      guard presenter.presentedViewController == nil, presenter.viewIfLoaded?.window != nil,
            !presenter.isBeingDismissed else { self.finish(errSecNotAvailable); return }
      let alert = UIAlertController(title: "Synthetic key access",
        message: "Public test fixture only. This is not OS authentication.", preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: "Allow", style: .default) { _ in self.finish(errSecSuccess) })
      alert.addAction(UIAlertAction(title: "Return corrupt fixture", style: .destructive) { _ in self.finish(errSecSuccess, corruptFixture: true) })
      alert.addAction(UIAlertAction(title: "Deny", style: .cancel) { _ in self.finish(errSecUserCanceled) })
      self.alert = alert
      self.observer = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
        object: nil, queue: .main) { _ in self.finish(errSecUserCanceled); alert.dismiss(animated: false) }
      presenter.present(alert, animated: false)
    }
    condition.lock()
    let deadline = Date().addingTimeInterval(40)
    while status == nil && condition.wait(until: deadline) {}
    let result = status ?? errSecUserCanceled
    let corrupted = corruptFixture
    condition.unlock()
    DispatchQueue.main.async {
      if let observer = self.observer { NotificationCenter.default.removeObserver(observer) }
      self.alert?.dismiss(animated: false)
    }
    return (result, corrupted)
  }

  private func finish(_ value: OSStatus, corruptFixture: Bool = false) {
    condition.lock(); if status == nil { status = value; self.corruptFixture = corruptFixture }; condition.signal(); condition.unlock()
  }
}

final class IOSAppE2EQrFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger
  private let bridge: NativeBridge
  init(messenger: FlutterBinaryMessenger, bridge: NativeBridge) { self.messenger = messenger; self.bridge = bridge }
  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol { FlutterStandardMessageCodec.sharedInstance() }
  func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments: Any?) -> FlutterPlatformView {
    IOSAppE2EQrView(frame: frame, viewId: viewId, arguments: arguments, messenger: messenger, bridge: bridge)
  }
}

final class IOSAppE2EQrView: NSObject, FlutterPlatformView {
  private let surface: UILabel
  private let channel: FlutterMethodChannel
  private let bridge: NativeBridge
  private let admission: IOSCameraAdmission
  private let capture: Int
  private let addressCapture: Int?
  private var frames: [String] = []
  private var closed = false
  private var started = false
  private lazy var coordinator: IOSQrFrameCoordinator = IOSQrFrameCoordinator(submit: { [weak self] frame, completion in
    guard let self else { completion(IOSQrCameraResponse.error("camera_inactive")); return }
    self.bridge.submitScanFrame(admission: self.admission, fragment: frame, completion: completion)
  }, emit: { [weak self] response, delivered in
    guard let self else { delivered(); return }
    if self.addressCapture == nil { IOSAppE2E.record(response, index: self.capture) }
    self.channel.invokeMethod("result", arguments: FlutterStandardTypedData(bytes: response), result: { _ in delivered() })
  }, stop: { [weak self] in self?.closed = true }, stopAddress: { [weak self] completed in
    guard let self else { return }
    self.closed = true
    // No sensor exists in this excluded view; only its native stop gate is exercised.
    precondition(self.bridge.confirmAddressCameraStopped(self.admission))
    IOSAppE2E.addressStopped(self.addressCapture!)
    completed()
  })

  init(frame: CGRect, viewId: Int64, arguments: Any?, messenger: FlutterBinaryMessenger, bridge: NativeBridge) {
    let values = arguments as! [String: Any]
    precondition(Set(values.keys) == ["handle"])
    let handle = values["handle"] as! String
    admission = bridge.reserveCamera(viewId: viewId, handle: handle)!
    self.bridge = bridge
    if admission.purpose == .receiveAddress {
      let input = IOSAppE2E.beginAddress(handle)
      addressCapture = input.0
      capture = -1
      frames = [input.1]
    } else {
      addressCapture = nil
      capture = IOSAppE2E.begin(handle)
      if !ProcessInfo.processInfo.arguments.contains("--seal-two-app-e2e") {
        let fixture: String
        if ProcessInfo.processInfo.arguments.contains("--seal-independent-batch-e2e") {
          fixture = "independent-batch-request-frames"
        } else if ProcessInfo.processInfo.arguments.contains("--seal-multiple-recipient-e2e") {
          fixture = "multiple-recipient-request-frames"
        } else if ProcessInfo.processInfo.arguments.contains("--seal-mixed-pool-e2e") {
          fixture = "mixed-pool-request-frames"
        } else if ProcessInfo.processInfo.arguments.contains("--seal-linked-tex-e2e") {
          fixture = "linked-tex-request-frames"
        } else {
          fixture = "request-frames"
        }
        let data = try! Data(contentsOf: Bundle.main.url(forResource: fixture, withExtension: "json", subdirectory: "seal-app-e2e")!)
        precondition(data.count <= 96 * 1024)
        frames = (try! JSONSerialization.jsonObject(with: data) as! [String: Any])["frames"] as! [String]
        precondition((1...128).contains(frames.count) && frames.allSatisfy(IOSQrFrameValidator.isValidFragment))
      }
    }
    channel = FlutterMethodChannel(name: "com.chainapsis.seal/qr-camera/\(viewId)", binaryMessenger: messenger)
    surface = UILabel(frame: frame)
    surface.text = "Injected public UR frames. Camera sensor is not exercised."
    surface.numberOfLines = 0
    super.init()
    precondition(bridge.attachCamera(admission, close: { [weak self] in self?.stop() }))
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { result(nil); return }
      precondition(call.arguments == nil || call.arguments is NSNull)
      switch call.method {
      case "start":
        result(nil)
        if !self.started && !self.closed {
          self.started = true
          if ProcessInfo.processInfo.arguments.contains("--seal-two-app-e2e") {
            IOSAppE2E.loadTwoAppRequest { [weak self] outcome in
              guard let self, !self.closed else { return }
              switch outcome {
              case .success(let frames): self.frames = frames; self.submit(0)
              case .failure: self.surface.text = "Dynamic request rejected. No frame was submitted."
              }
            }
          } else { self.submit(0) }
        }
      case "stop": self.stop(); result(nil)
      default: result(FlutterMethodNotImplemented)
      }
    }
  }
  func view() -> UIView { surface }
  private func submit(_ index: Int) {
    guard !closed else { return }
    coordinator.receive(frames[index]) { [weak self] in
      DispatchQueue.main.async {
        guard let self, !self.closed else { return }
        precondition(index + 1 < self.frames.count)
        self.submit(index + 1)
      }
    }
  }
  private func stop() {
    closed = true
    coordinator.invalidate()
    bridge.releaseCamera(admission)
  }
  deinit {
    channel.setMethodCallHandler(nil)
    let owner = bridge, token = admission
    DispatchQueue.main.async { owner.releaseCamera(token) }
  }
}
#endif
