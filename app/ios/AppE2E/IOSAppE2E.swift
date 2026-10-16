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

private let iosPresentationE2ENotificationCallback: CFNotificationCallback = { _, _, name, _, _ in
  IOSAppE2E.handlePresentationNotification(name)
}

private var iosPresentationE2EEnabled: Bool {
  ProcessInfo.processInfo.arguments.contains("--seal-presentation-preferences-e2e")
}

private var iosPresentationE2EResuming: Bool {
  ProcessInfo.processInfo.arguments.contains("--seal-presentation-resume")
}

private var iosPresentationE2EFresh: Bool {
  ProcessInfo.processInfo.arguments.contains("--seal-presentation-fresh")
}

// Compiled only for the isolated Simulator app. No system Keychain operation
// is performed; the only stored phrase comes from public test UI input. The
// focused presentation-preferences lane persists those public fixture bytes
// across one process restart so it can exercise the actual app reload path.
// Simulator file protection observations are synthetic; syscalls, backup
// exclusion and the system protection setter still execute on actual files.
private final class IOSAppE2EFileProtection: IOSVaultExpectationTestProtection {
  private struct Identity: Hashable { let device: Int32; let inode: UInt64 }
  private var protected: Set<Identity> = []
  init(existing: [URL] = []) {
    for url in existing where FileManager.default.fileExists(atPath: url.path) {
      protected.insert(try! identity(url))
    }
  }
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
  private final class TwoAppContext {
    let namespace: String
    let directory: URL
    var readyAt: Date?
    var state = "awaiting_home"
    var failure: String?
    var nativeResponseBytes: Int?
    var nativeResponseSha256: String?
    var handoffPolling = false

    init?() {
      let arguments = ProcessInfo.processInfo.arguments
      guard let index = arguments.firstIndex(of: "--seal-two-app-e2e") else { return nil }
      guard index + 1 < arguments.count else { preconditionFailure("Missing two-app namespace") }
      let value = arguments[index + 1]
      guard value.count == 16,
            value.allSatisfy({ ("0"..."9").contains(String($0)) || ("a"..."f").contains(String($0)) }) else {
        preconditionFailure("Invalid two-app namespace")
      }
      namespace = value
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
  private static var sharedSpendEvents: [[String: Any]] = []
  private static var sharedSpendCameraStops: [[String: Any]] = []
  private static var sharedSpendRenderEvents: [[String: Any]] = []
  private static var authenticationEvents: [[String: Any]] = []
  private static var authenticationSequence = 0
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
  private static let presentationEvidence = evidence.deletingLastPathComponent()
    .appendingPathComponent("seal-ios-presentation-preferences-evidence.json")
  private static var presentationEvents: [[String: Any]] = []
  private static var presentationObserversInstalled = false
  private static var presentationBackgroundPending = false
  private static let twoApp = TwoAppContext()
  private static var twoAppObserversInstalled = false

  static func makeBridge() -> NativeBridge {
    precondition(Bundle.main.bundleIdentifier == "com.chainapsis.seal.e2e")
    precondition(ProcessInfo.processInfo.arguments.contains("--seal-app-e2e"))
    if IOSCurrentSharedPairingE2E.isEnabled {
      IOSCurrentSharedPairingE2E.awaitRuntimeVerification(
        protectedReads: { keychain.reads }, nativeCreations: { keychain.creations })
    } else if IOSNativeProducerE2E.isEnabled {
      IOSNativeProducerE2E.awaitRuntimeVerification(
        protectedReads: { keychain.reads }, nativeCreations: { keychain.creations })
    }
    if IOSNetworkAdoptionE2E.isEnabled {
      return IOSNetworkAdoptionE2E.makeBridge()
    }
    precondition(!iosPresentationE2EEnabled || iosPresentationE2EFresh != iosPresentationE2EResuming)
    try! FileManager.default.createDirectory(at: evidence.deletingLastPathComponent(), withIntermediateDirectories: true)
    for file in [evidence, signedResponse] {
      if FileManager.default.fileExists(atPath: file.path) { try! FileManager.default.removeItem(at: file) }
    }
    // This excluded test package stores only a public fixture in memory. Reset
    // its matching installation marker together with that synthetic custody.
    let directory = IOSFileVaultExpectations.forApp().directory
    let preservePresentationFixture = iosPresentationE2EEnabled && iosPresentationE2EResuming
    if !preservePresentationFixture && FileManager.default.fileExists(atPath: directory.path) {
      try! FileManager.default.removeItem(at: directory)
    }
    let existingProtection = preservePresentationFixture
      ? [directory, directory.appendingPathComponent("vault.expected")]
      : []
    let expectations = IOSFileVaultExpectations(testDirectory: directory,
      testProtection: IOSAppE2EFileProtection(existing: existingProtection))
    captures = []
    addressCaptures = []
    sharedSpendEvents = []
    sharedSpendCameraStops = []
    sharedSpendRenderEvents = []
    authenticationEvents = []
    authenticationSequence = 0
    postFaultObservations = 0
    postFaultCustody = [:]
    retirementSnapshots = [:]; retirementTerminals = [:]
    retirementReceipts = []; retirementEmptyObservations = []
    if IOSCurrentSharedPairingE2E.isEnabled {
      IOSCurrentSharedPairingE2E.prepare()
    } else if IOSNativeProducerE2E.isEnabled {
      IOSNativeProducerE2E.prepare()
    }
    if iosPresentationE2EEnabled {
      preparePresentationEvidence()
      installPresentationObservers()
    }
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
      testCapabilities: {
        ["platform": "ios", "status": "available", "physicalValidation": false,
         "details": ["Synthetic test Keychain only. No OS custody evidence."],
         "profiles": [["id": "ios-keychain-user-presence", "status": "available",
                       "reason": "Excluded Simulator test adapter."]]]
      }, testInventoryObservation: {
        let observation = IOSVaultInventory.observe(keychain: keychain, expectations: expectations)
        let inventory = observation.state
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
        return observation
      })
  }

  static func begin(_ handle: String) -> Int {
    if IOSCurrentSharedPairingE2E.isEnabled {
      IOSCurrentSharedPairingE2E.recordScanStarted(handle: handle)
      return -1
    }
    if IOSNativeProducerE2E.isEnabled {
      IOSNativeProducerE2E.recordScanStarted(handle: handle)
      return -1
    }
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
  }

  private static func preparePresentationEvidence() {
    precondition(Thread.isMainThread && iosPresentationE2EEnabled)
    if iosPresentationE2EFresh {
      presentationEvents = []
      try? FileManager.default.removeItem(at: presentationEvidence)
    } else {
      let data = try! Data(contentsOf: presentationEvidence)
      let object = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
      precondition(object["schema"] as? String == "seal.ios-presentation-preferences-e2e.v1")
      presentationEvents = object["events"] as! [[String: Any]]
    }
    presentationEvents.append([
      "kind": "process", "phase": iosPresentationE2EFresh ? "fresh" : "resume",
    ])
    writePresentationEvidence()
  }

  private static func installPresentationObservers() {
    guard !presentationObserversInstalled else { return }
    presentationObserversInstalled = true
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil,
      iosPresentationE2ENotificationCallback,
      "com.chainapsis.seal.presentation-e2e.manual-brightness" as CFString, nil, .deliverImmediately)
  }

  fileprivate static func handlePresentationNotification(_ name: CFNotificationName?) {
    guard iosPresentationE2EEnabled,
          name?.rawValue as String? == "com.chainapsis.seal.presentation-e2e.manual-brightness" else { return }
    DispatchQueue.main.async {
      guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
        .first(where: { $0.activationState == .foregroundActive }) else {
        preconditionFailure("Manual brightness requires the foreground E2E scene")
      }
      // This changes and then observes the Simulator's real UIScreen property.
      // The host report still excludes any claim about physical display behavior.
      scene.screen.brightness = 0.42
      recordPresentationSnapshot(action: "manualBrightness")
      CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        CFNotificationName("com.chainapsis.seal.presentation-e2e.manual-brightness-applied" as CFString),
        nil, nil, true)
    }
  }

  static func recordPresentationName(operation: String, name: String?) {
    guard iosPresentationE2EEnabled else { return }
    precondition(Thread.isMainThread && ["read", "write"].contains(operation))
    presentationEvents.append([
      "kind": "accountName", "operation": operation, "value": name ?? NSNull(),
    ])
    writePresentationEvidence()
  }

  static func recordPresentationSnapshot(action: String, boostBrightnessRequested: Bool? = nil) {
    guard iosPresentationE2EEnabled else { return }
    precondition(Thread.isMainThread)
    let scenes = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
    guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first,
          let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first else {
      preconditionFailure("Presentation evidence requires the app scene")
    }
    var event: [String: Any] = [
      "kind": "qr", "action": action,
      "brightness": Double(scene.screen.brightness),
      "idleTimerDisabled": UIApplication.shared.isIdleTimerDisabled,
      "activationState": scene.activationState.rawValue,
      "windowVisible": !window.isHidden,
    ]
    if let boostBrightnessRequested { event["boostBrightnessRequested"] = boostBrightnessRequested }
    presentationEvents.append(event)
    if action == "inactive" { presentationBackgroundPending = true }
    else if action == "background" { presentationBackgroundPending = false }
    writePresentationEvidence()
  }

  static func recordPresentationBackgroundIfPending() {
    guard iosPresentationE2EEnabled, presentationBackgroundPending else { return }
    recordPresentationSnapshot(action: "background")
  }

  private static func writePresentationEvidence() {
    precondition(Thread.isMainThread)
    writeAtomicJSON([
      "schema": "seal.ios-presentation-preferences-e2e.v1",
      "syntheticCustodyOnly": true,
      "events": presentationEvents,
    ], to: presentationEvidence)
  }

  fileprivate static func handleTwoAppNotification(_ name: CFNotificationName?) {
    guard let twoApp, let name else { return }
    let raw = name.rawValue as String
    DispatchQueue.main.async {
      if raw == twoApp.notification("ready") as String { publishTwoAppReady() }
      else if raw == twoApp.notification("response-visible") as String { markTwoAppResponseVisible() }
      else if raw == twoApp.notification("complete") as String { completeTwoAppFlow() }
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
    writeAtomicJSON(["schema": "vizor.offline-ordinary-signer-ready.v1", "syntheticOnly": true,
      "namespace": twoApp.namespace], to: twoApp.directory.appendingPathComponent("signer-ready.json"))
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
        guard let object,
              Set(object.keys) == ["schema", "syntheticOnly", "namespace", "frames"],
              object["schema"] as? String == "vizor.offline-ordinary-request.v1",
              object["syntheticOnly"] as? Bool == true,
              object["namespace"] as? String == twoApp.namespace,
              let frames = object["frames"] as? [String],
              (1...128).contains(frames.count), frames.allSatisfy(IOSQrFrameValidator.isValidFragment) else {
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

  static func recordSharedSpendEvent(_ event: [String: Any]) {
    if IOSCurrentSharedPairingE2E.isEnabled {
      IOSCurrentSharedPairingE2E.recordSharedSpendEvent(event)
      return
    }
    if IOSNativeProducerE2E.isEnabled {
      IOSNativeProducerE2E.recordSharedSpendEvent(event)
      return
    }
    precondition(Thread.isMainThread && sharedSpendEvents.count < 32)
    guard event["kind"] as? String == "sharedSpend",
          let id = event["id"] as? String,
          let phase = event["phase"] as? String,
          let result = event["result"] as? [String: Any] else {
      preconditionFailure("Invalid shared-spend event")
    }
    // All values originate from the bundled public fixture. Keep the typed
    // review and binding for cross-layer verification, but never record the
    // protected phrase, canonical response CBOR, or signature bytes here.
    sharedSpendEvents.append(["id": id, "phase": phase, "result": result])
    writeEvidence()
  }

  static func recordSharedSpendCameraStop(handle: String, wasRunning: Bool, confirmed: Bool) {
    if IOSCurrentSharedPairingE2E.isEnabled {
      IOSCurrentSharedPairingE2E.recordCameraStop(handle: handle, wasRunning: wasRunning, confirmed: confirmed)
      return
    }
    if IOSNativeProducerE2E.isEnabled {
      IOSNativeProducerE2E.recordCameraStop(handle: handle, wasRunning: wasRunning, confirmed: confirmed)
      return
    }
    precondition(Thread.isMainThread && sharedSpendCameraStops.count < 8)
    sharedSpendCameraStops.append([
      "handle": handle, "wasRunning": wasRunning, "confirmed": confirmed,
    ])
    writeEvidence()
  }

  static func beginAuthentication() -> Int {
    if IOSCurrentSharedPairingE2E.isEnabled {
      return IOSCurrentSharedPairingE2E.beginAuthentication()
    }
    if IOSNativeProducerE2E.isEnabled {
      return IOSNativeProducerE2E.beginAuthentication()
    }
    precondition(Thread.isMainThread)
    authenticationSequence += 1
    let sequence = authenticationSequence
    authenticationEvents.append(["sequence": sequence, "event": "presented"])
    writeEvidence()
    return sequence
  }

  static func recordAuthentication(sequence: Int, source: String, accepted: Bool) {
    if IOSCurrentSharedPairingE2E.isEnabled {
      IOSCurrentSharedPairingE2E.recordAuthentication(sequence: sequence, source: source, accepted: accepted)
      return
    }
    if IOSNativeProducerE2E.isEnabled {
      IOSNativeProducerE2E.recordAuthentication(sequence: sequence, source: source, accepted: accepted)
      return
    }
    let append = {
      precondition(authenticationEvents.count < 24)
      authenticationEvents.append([
        "sequence": sequence, "event": accepted ? "resolved" : "lateIgnored",
        "source": source,
      ])
      writeEvidence()
    }
    if Thread.isMainThread { append() } else { DispatchQueue.main.async(execute: append) }
  }

  static func flushEvidence() {
    if IOSCurrentSharedPairingE2E.isEnabled { IOSCurrentSharedPairingE2E.flush() }
    else if IOSNativeProducerE2E.isEnabled { IOSNativeProducerE2E.flush() }
    else { writeEvidence() }
  }

  /// Presents the existing public-fixture authentication stand-in for an
  /// isolated AppE2E lane. It never evaluates or represents OS authentication.
  static func authorizePublicFixture() -> (OSStatus, Bool) {
    IOSAppE2EAuthentication(denialStatus: errSecAuthFailed).authorize()
  }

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
    if IOSCurrentSharedPairingE2E.isEnabled {
      IOSCurrentSharedPairingE2E.recordCameraResponse(data)
      return
    }
    if IOSNativeProducerE2E.isEnabled {
      IOSNativeProducerE2E.recordCameraResponse(data)
      return
    }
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
    if IOSCurrentSharedPairingE2E.isEnabled {
      IOSCurrentSharedPairingE2E.recordCanonicalResponse(response)
      return
    }
    if IOSNativeProducerE2E.isEnabled {
      IOSNativeProducerE2E.recordCanonicalResponse(response)
      return
    }
    precondition(!Thread.isMainThread && (1...1536).contains(response.count))
    // This public-fixture response is evidence from the real C signer. The
    // production coordinator still exclusively owns and clears its raw buffer.
    try! Data(buffer: response).write(to: signedResponse, options: [.atomic])
    let responseCount = response.count
    let digest = SHA256.hash(data: Data(buffer: response)).map { String(format: "%02x", $0) }.joined()
    DispatchQueue.main.async {
      writeEvidence()
      if let twoApp {
        twoApp.nativeResponseBytes = responseCount
        twoApp.nativeResponseSha256 = digest
        twoApp.state = "native_response"
        writeTwoAppResult()
        beginTwoAppHandoffPolling()
      }
    }
  }

  static func recordSharedSpendRender(
    before: SealSpendPhaseResult, result: SealNativeDisplayResult, after: SealSpendPhaseResult
  ) {
    if IOSCurrentSharedPairingE2E.isEnabled {
      IOSCurrentSharedPairingE2E.recordSpendRender(before: before, result: result, after: after)
      return
    }
    if IOSNativeProducerE2E.isEnabled {
      IOSNativeProducerE2E.recordSpendRender(before: before, result: result, after: after)
      return
    }
    precondition(!Thread.isMainThread)
    let event: [String: Any] = [
      "beforeStatus": before.status, "beforePhase": before.phase,
      "renderStatus": result.status, "displayBytes": result.display.len,
      "afterStatus": after.status, "afterPhase": after.phase,
    ]
    DispatchQueue.main.async {
      sharedSpendRenderEvents.append(event)
      writeEvidence()
    }
  }

  private static func markTwoAppResponseVisible() {
    guard let twoApp, twoApp.state == "native_response", twoApp.nativeResponseSha256 != nil else {
      preconditionFailure("Two-app response visibility was signalled before native output")
    }
    twoApp.state = "signed_response"
    writeTwoAppResult()
    postTwoApp("response-visible-written")
  }

  private static func beginTwoAppHandoffPolling() {
    guard let twoApp, !twoApp.handoffPolling, let expectedHash = twoApp.nativeResponseSha256 else { return }
    twoApp.handoffPolling = true
    let responseDate = Date()
    DispatchQueue.global(qos: .userInitiated).async {
      let handoff = twoApp.directory.appendingPathComponent("handoff-complete.json")
      let deadline = Date().addingTimeInterval(115)
      while !FileManager.default.fileExists(atPath: handoff.path) && Date() < deadline {
        Thread.sleep(forTimeInterval: 0.05)
      }
      var failure: String?
      do {
        let data = try readBoundedRegularFile(handoff, maximum: 4096, newerThan: responseDate)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let object,
              Set(object.keys) == ["schema", "syntheticOnly", "namespace", "responseSha256"],
              object["schema"] as? String == "vizor.offline-ordinary-handoff-complete.v1",
              object["syntheticOnly"] as? Bool == true,
              object["namespace"] as? String == twoApp.namespace,
              object["responseSha256"] as? String == expectedHash else {
          throw TwoAppInputError.code("invalid_handoff")
        }
      } catch let error as TwoAppInputError { failure = error.value }
      catch { failure = "invalid_handoff" }
      DispatchQueue.main.async {
        if let failure {
          twoApp.state = "handoff_rejected"; twoApp.failure = failure; writeTwoAppResult(); postTwoApp("handoff-rejected")
        } else {
          twoApp.state = "handoff_accepted"; twoApp.failure = nil; writeTwoAppResult(); postTwoApp("handoff-accepted")
        }
      }
    }
  }

  private static func completeTwoAppFlow() {
    guard let twoApp, twoApp.state == "handoff_accepted" else {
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
    if IOSNativeProducerE2E.isEnabled {
      IOSNativeProducerE2E.flush()
      return
    }
    precondition(Thread.isMainThread)
    let bytes = try! JSONSerialization.data(withJSONObject: [
      "schema": "seal.ios-app-review.v1", "captures": captures, "addressCaptures": addressCaptures,
      "sharedSpendEvents": sharedSpendEvents, "sharedSpendCameraStops": sharedSpendCameraStops,
      "sharedSpendRenderEvents": sharedSpendRenderEvents,
      "authenticationEvents": authenticationEvents,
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
  func begin(_ binding: SealNativeBinding) -> SealNativeLeaseResult { seal_native_begin(binding) }
  func beginIndependentBatch(_ binding: SealNativeBatchBinding) -> SealNativeLeaseResult {
    seal_native_begin_independent_batch(binding)
  }
  func finish(_ lease: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> SealNativeFinishResult {
    seal_native_finish(lease, protected.baseAddress, protected.count)
  }
  func renderResponse(_ lease: SealNativeToken, _ response: UnsafeBufferPointer<UInt8>) -> SealNativeDisplayResult {
    IOSAppE2E.recordSigningResponse(response)
    return seal_native_render_response(lease, response.baseAddress, response.count)
  }
  func renderSpend(_ lease: SealNativeToken, _ response: UnsafeBufferPointer<UInt8>) -> SealNativeDisplayResult {
    let before = seal_spend_phase(lease)
    let result = seal_spend_render_response(lease, response.baseAddress, response.count)
    IOSAppE2E.recordSharedSpendRender(before: before, result: result, after: seal_spend_phase(lease))
    IOSAppE2E.recordSigningResponse(response)
    return result
  }
  func reviewSpend(_ handle: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> SealSpendReviewResult {
    let result = seal_vault_spend_review(handle, protected.baseAddress, protected.count)
    IOSCurrentSharedPairingE2E.recordSpendReview(result)
    IOSNativeProducerE2E.recordSpendReview(result)
    return result
  }
  func beginSpend(_ binding: SealSpendBinding) -> SealNativeLeaseResult {
    let result = seal_spend_begin(binding)
    IOSCurrentSharedPairingE2E.recordSpendBegin(result)
    IOSNativeProducerE2E.recordSpendBegin(result)
    return result
  }
  func finishSpend(_ lease: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> SealNativeFinishResult {
    let result = seal_vault_spend_finish(lease, protected.baseAddress, protected.count)
    IOSCurrentSharedPairingE2E.recordSpendFinish(lease: lease, result: result)
    IOSNativeProducerE2E.recordSpendFinish(lease: lease, result: result)
    return result
  }
  func exportPairingContext(_ protected: UnsafeBufferPointer<UInt8>) -> SealNativeFinishResult {
    let result = seal_vault_export_pairing_context(protected.baseAddress, protected.count)
    IOSCurrentSharedPairingE2E.recordPairingExport(result)
    IOSNativeProducerE2E.recordPairingExport(result)
    return result
  }
  func renderPairingContext(_ pairing: UnsafeBufferPointer<UInt8>) -> SealNativeDisplayResult {
    let result = seal_vault_render_pairing_context(pairing.baseAddress, pairing.count)
    IOSCurrentSharedPairingE2E.recordPairingRender(result)
    IOSNativeProducerE2E.recordPairingRender(result)
    return result
  }
  func phaseSpend(_ token: SealNativeToken) -> SealSpendPhaseResult { seal_spend_phase(token) }
  func statusSpend(_ lease: SealNativeToken) -> UInt32 { seal_spend_status(lease) }
  func abortSpend(_ lease: SealNativeToken) -> UInt32 {
    guard IOSNativeProducerE2E.isEnabled || IOSCurrentSharedPairingE2E.isEnabled else {
      return seal_spend_abort(lease)
    }
    let before = seal_spend_phase(lease)
    let status = seal_spend_abort(lease)
    IOSCurrentSharedPairingE2E.recordSpendAbort(before: before, status: status, after: seal_spend_phase(lease))
    IOSNativeProducerE2E.recordSpendAbort(before: before, status: status, after: seal_spend_phase(lease))
    return status
  }
  func beginPhrase() -> SealPhraseBeginResult { seal_phrase_reveal_begin() }
  func beginReviewScan(_ profile: IOSVaultReviewProfile, _ protected: UnsafeBufferPointer<UInt8>) -> SealVaultScanResult {
    switch profile {
    case .ordinary: return seal_vault_begin_review_scan(protected.baseAddress, protected.count)
    case .multipleRecipientV1:
      return seal_vault_begin_multiple_recipient_review_scan(protected.baseAddress, protected.count)
    case .independentTransactionBatchV1:
      return seal_vault_begin_independent_batch_review_scan(protected.baseAddress, protected.count)
    }
  }
  func revealPhrase(_ handle: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>, _ output: UnsafeMutableBufferPointer<UInt8>) -> UInt32 {
    seal_vault_reveal_phrase(handle, protected.baseAddress, protected.count, output.baseAddress, output.count)
  }
  func abortDraft(_ token: SealNativeToken) -> UInt32 { seal_vault_abort(token) }
  func abortSigning(_ lease: SealNativeToken) -> UInt32 { seal_native_abort(lease, 1) }
  func cancelHandle(_ handle: SealNativeToken) -> UInt32 { seal_native_cancel_handle(handle) }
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
  private let persistedFixture: URL?

  init() {
    guard iosPresentationE2EEnabled else { persistedFixture = nil; return }
    let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("seal-presentation-public-vault.bin")
    persistedFixture = url
    if iosPresentationE2EFresh {
      try? FileManager.default.removeItem(at: url)
      return
    }
    guard iosPresentationE2EResuming,
          let bytes = try? Data(contentsOf: url), bytes.count == IOSVaultQueries.payloadBytes else {
      preconditionFailure("Missing durable public presentation fixture")
    }
    record = bytes
    metadata = Self.fixtureMetadata()
    creationCount = 1
  }

  private static func fixtureMetadata() -> [String: Any] {
    guard let access = SecAccessControlCreateWithFlags(
      nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .userPresence, nil
    ) else { preconditionFailure("Could not reconstruct public fixture metadata") }
    let identity = IOSVaultIdentity.bound(.selected)
    var values = IOSVaultQueries.identity(identity)
    values[kSecAttrAccessControl as String] = access
    values[kSecAttrGeneric as String] = identity.marker
    values[kSecAttrAccessible as String] = kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
    return values
  }

  private func persist(_ value: Data?) {
    guard let persistedFixture else { return }
    if let value { try! value.write(to: persistedFixture, options: [.atomic]) }
    else { try? FileManager.default.removeItem(at: persistedFixture) }
  }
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
    persist(record)
    return errSecSuccess
  }

  func copy(_ query: CFDictionary) -> (OSStatus, CFTypeRef?) {
    let values = query as! [String: Any]
    let context = values[kSecUseAuthenticationContext as String] as! LAContext
    lock.lock()
    let data = record
    let attributes = metadata
    let inventory = values[kSecReturnAttributes as String] as? Bool == true
    let matchesIdentity = attributes.map { attributes in
      IOSVaultQueries.identity().keys.allSatisfy { key in
        (values[key] as? NSObject)?.isEqual(attributes[key]) == true
      }
    } ?? false
    if matchesIdentity && !inventory { readCount += 1 }
    lock.unlock()
    guard matchesIdentity, let data, let attributes else { return (errSecItemNotFound, nil) }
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
    persist(nil)
    return errSecSuccess
  }
}

// SecItemCopyMatching normally blocks its worker. This synthetic replacement
// waits for a test UIAlert action and never presents or evaluates LAContext.
private final class IOSAppE2EAuthentication {
  private let denialStatus: OSStatus
  private let condition = NSCondition()
  private var status: OSStatus?
  private var corruptFixture = false
  private weak var alert: UIAlertController?
  private var observer: NSObjectProtocol?
  private var sequence = 0

  init(denialStatus: OSStatus = errSecUserCanceled) {
    self.denialStatus = denialStatus
  }

  func authorize() -> (OSStatus, Bool) {
    DispatchQueue.main.async {
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }
      guard var presenter = scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController else {
        self.finish(errSecNotAvailable); return
      }
      if let phrase = presenter.presentedViewController as? IOSPhraseViewController { presenter = phrase }
      if let adoption = presenter.presentedViewController as? IOSNetworkAdoptionViewController {
        presenter = adoption
      }
      guard presenter.presentedViewController == nil, presenter.viewIfLoaded?.window != nil,
            !presenter.isBeingDismissed else { self.finish(errSecNotAvailable); return }
      let alert = UIAlertController(title: "Synthetic key access",
        message: "Public test fixture only. This is not OS authentication.", preferredStyle: .alert)
      self.sequence = IOSAppE2E.beginAuthentication()
      alert.addAction(UIAlertAction(title: "Allow", style: .default) { _ in
        self.finish(errSecSuccess, source: "allow")
      })
      alert.addAction(UIAlertAction(title: "Allow after delay", style: .default) { _ in
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
          self.finish(errSecSuccess, source: "delayedAllow")
        }
      })
      alert.addAction(UIAlertAction(title: "Return corrupt fixture", style: .destructive) { _ in
        self.finish(errSecSuccess, corruptFixture: true, source: "corruptFixture")
      })
      alert.addAction(UIAlertAction(title: "Deny", style: .cancel) { _ in
        self.finish(self.denialStatus, source: "deny")
      })
      self.alert = alert
      self.observer = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
        object: nil, queue: .main) { _ in
          self.finish(errSecUserCanceled, source: "background")
          alert.dismiss(animated: false)
        }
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

  private func finish(_ value: OSStatus, corruptFixture: Bool = false, source: String = "unavailable") {
    condition.lock()
    let accepted = status == nil
    if accepted { status = value; self.corruptFixture = corruptFixture }
    condition.signal()
    condition.unlock()
    IOSAppE2E.recordAuthentication(sequence: sequence, source: source, accepted: accepted)
  }
}

/// A deterministic physical-session stand-in for the excluded simulator app.
/// It proves the shared-spend terminal waits for the platform stop callback.
private final class IOSAppE2ECameraFixture {
  private var running = false
  private(set) var lastStopWasRunning = false
  func start() {
    precondition(Thread.isMainThread && !running)
    running = true
  }
  func stop(_ completion: @escaping (Bool) -> Void) {
    precondition(Thread.isMainThread)
    let wasRunning = running
    lastStopWasRunning = wasRunning
    running = false
    DispatchQueue.main.async { completion(wasRunning) }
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
  private let cameraFixture = IOSAppE2ECameraFixture()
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
  }, stopSharedSpend: { [weak self] stopped in
    guard let self else { return }
    IOSQrTerminalCameraStop.sharedSpend(
      stopPhysical: { completion in
        self.cameraFixture.stop { _ in completion() }
      },
      confirmStopped: { [weak self] in
        guard let self else { return false }
        return self.bridge.confirmSharedSpendCameraStopped(self.admission)
      },
      releaseOnFailure: { [weak self] in
        guard let self else { return }
        self.bridge.releaseCamera(self.admission)
      },
      completion: { [weak self] confirmed in
        guard let self else { return }
        self.closed = true
        IOSAppE2E.recordSharedSpendCameraStop(
          handle: self.admission.handle,
          wasRunning: self.cameraFixture.lastStopWasRunning,
          confirmed: confirmed)
        if confirmed { stopped() } else { self.coordinator.invalidate() }
      }
    )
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
      if !ProcessInfo.processInfo.arguments.contains("--seal-two-app-e2e")
          && !IOSCurrentSharedPairingE2E.isEnabled {
        let fixture: String
        let subdirectory: String
        if let producerFixture = IOSNativeProducerE2E.requestFramesResource {
          fixture = producerFixture.name
          subdirectory = producerFixture.subdirectory
        } else if ProcessInfo.processInfo.arguments.contains("--seal-independent-batch-e2e") {
          fixture = "independent-batch-request-frames"
          subdirectory = "seal-app-e2e"
        } else if ProcessInfo.processInfo.arguments.contains("--seal-multiple-recipient-e2e") {
          fixture = "multiple-recipient-request-frames"
          subdirectory = "seal-app-e2e"
        } else {
          fixture = "request-frames"
          subdirectory = "seal-app-e2e"
        }
        let data = try! Data(contentsOf: Bundle.main.url(forResource: fixture, withExtension: "json", subdirectory: subdirectory)!)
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
          self.cameraFixture.start()
          if IOSCurrentSharedPairingE2E.isEnabled {
            IOSCurrentSharedPairingE2E.loadRequest { [weak self] outcome in
              guard let self, !self.closed else { return }
              switch outcome {
              case .success(let frames): self.frames = frames; self.submit(0)
              case .failure: self.surface.text = "Dynamic current request rejected. No frame was submitted."
              }
            }
          } else if ProcessInfo.processInfo.arguments.contains("--seal-two-app-e2e") {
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
        // Releasing the final source frame precedes asynchronous capture-stop
        // completion. The fixture has no further frame to submit while that
        // native acknowledgement is pending.
        guard index + 1 < self.frames.count else { return }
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
