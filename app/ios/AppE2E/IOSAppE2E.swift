#if DEBUG && SEAL_APP_E2E && targetEnvironment(simulator)
import AVFoundation
import Darwin
import Flutter
import Foundation
import LocalAuthentication
import Security
import UIKit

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

  static func makeBridge() -> NativeBridge {
    precondition(Bundle.main.bundleIdentifier == "com.chainapsis.seal.e2e")
    precondition(ProcessInfo.processInfo.arguments.contains("--seal-app-e2e"))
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
  }

  static func recordSigningResponse(_ response: UnsafeBufferPointer<UInt8>) {
    precondition(!Thread.isMainThread && (1...1536).contains(response.count))
    // This public-fixture response is evidence from the real C signer. The
    // production coordinator still exclusively owns and clears its raw buffer.
    try! Data(buffer: response).write(to: signedResponse, options: [.atomic])
    DispatchQueue.main.async { writeEvidence() }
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
  func begin(_ binding: SealNativeBinding) -> SealNativeLeaseResult { seal_native_begin(binding) }
  func finish(_ lease: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> SealNativeFinishResult {
    seal_native_finish(lease, protected.baseAddress, protected.count)
  }
  func renderResponse(_ lease: SealNativeToken, _ response: UnsafeBufferPointer<UInt8>) -> SealNativeDisplayResult {
    IOSAppE2E.recordSigningResponse(response)
    return seal_native_render_response(lease, response.baseAddress, response.count)
  }
  func beginPhrase() -> SealPhraseBeginResult { seal_phrase_reveal_begin() }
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
  private let frames: [String]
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
      let data = try! Data(contentsOf: Bundle.main.url(forResource: "request-frames", withExtension: "json", subdirectory: "seal-app-e2e")!)
      precondition(data.count <= 96 * 1024)
      frames = (try! JSONSerialization.jsonObject(with: data) as! [String: Any])["frames"] as! [String]
      precondition((1...128).contains(frames.count) && frames.allSatisfy(IOSQrFrameValidator.isValidFragment))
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
        if !self.started && !self.closed { self.started = true; self.submit(0) }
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
