import CryptoKit
import Flutter
import XCTest
import Darwin
@testable import Runner

private final class PresentationPreferencesTestMessenger: NSObject, FlutterBinaryMessenger {
  private var handler: FlutterBinaryMessageHandler?

  func send(onChannel channel: String, message: Data?) {}
  func send(
    onChannel channel: String,
    message: Data?,
    binaryReply callback: FlutterBinaryReply?
  ) {
    callback?(nil)
  }

  func setMessageHandlerOnChannel(
    _ channel: String,
    binaryMessageHandler handler: FlutterBinaryMessageHandler?
  ) -> Int64 {
    if channel == NativeBridge.channelName { self.handler = handler }
    return 1
  }

  func cleanUpConnection(_ connection: Int64) { handler = nil }

  func call(_ method: String, arguments: Any?) -> Data? {
    let codec = FlutterStandardMethodCodec.sharedInstance()
    let request = codec.encode(FlutterMethodCall(methodName: method, arguments: arguments))
    var completed = false
    var response: Data?
    handler?(request) {
      response = $0
      completed = true
    }
    XCTAssertTrue(completed, "The configured native channel must complete every call")
    return response
  }
}

private struct PresentationPreferencesEmptyKeychain: IOSVaultKeychain {
  func add(_ query: CFDictionary) -> OSStatus { errSecInteractionNotAllowed }
  func copy(_ query: CFDictionary) -> (OSStatus, CFTypeRef?) { (errSecItemNotFound, nil) }
  func delete(_ query: CFDictionary) -> OSStatus { errSecItemNotFound }
}

final class PresentationPreferencesTests: XCTestCase {
  func testDisplayProjectionRequiresExactSessionAndCanonicalViewingGeneration() {
    let source: [String: Any] = ["version": 2, "session": "0100000000000000", "viewingGeneration": "18446744073709551615"]
    XCTAssertEqual(IOSPresentationRequest.selectedDisplayIdentity(source)?.1, UInt64.max)
    XCTAssertNil(IOSPresentationRequest.selectedDisplayIdentity(source.filter { $0.key != "viewingGeneration" }))
    for invalid: Any in ["0", "01", "+1", "-1", "18446744073709551616", "1\n", 1, true] {
      var value = source
      value["viewingGeneration"] = invalid
      XCTAssertNil(IOSPresentationRequest.selectedDisplayIdentity(value))
    }
    var extra = source
    extra["hidden"] = true
    XCTAssertNil(IOSPresentationRequest.selectedDisplayIdentity(extra))
  }
  func testLockPaintFlagIsOptionalStrictBooleanAndHasNoOtherFields() {
    XCTAssertEqual(IOSPresentationRequest.lockWallet(["version": 1]), false)
    for painted in [false, true] {
      XCTAssertEqual(IOSPresentationRequest.lockWallet(["version": 1, "publicFramePainted": painted]), painted)
    }
    for bad: [String: Any] in [["version": true], ["version": 1, "publicFramePainted": 1],
      ["version": 1, "publicFramePainted": true, "extra": 0]] {
      XCTAssertNil(IOSPresentationRequest.lockWallet(bad))
    }
  }
  func testNativeBridgeRejectsRemovedPresentationRoutesWithoutMutatingStoredValues() throws {
    let keys = ["vault_ui_theme", "vault_ui_home_art"]
    let defaults = UserDefaults.standard
    let previous = keys.map { ($0, defaults.object(forKey: $0)) }
    defer {
      for (key, value) in previous {
        if let value { defaults.set(value, forKey: key) }
        else { defaults.removeObject(forKey: key) }
      }
    }
    defaults.set("dark", forKey: "vault_ui_theme")
    defaults.set("stamp", forKey: "vault_ui_home_art")
    let expected = keys.map { defaults.object(forKey: $0) as? String }

    let admission = IOSRustAdmission()
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("vault-presentation-prefs-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = IOSMultiWalletStore(
      files: TestWalletFiles(directory: directory),
      roots: IOSWalletRootStore(keychain: PresentationPreferencesEmptyKeychain()))
    let vault = IOSVaultCoordinator(admission: admission, testMultiWallet: store)
    let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: vault, admission: admission)
    let messenger = PresentationPreferencesTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }) }

    for (method, arguments): (String, [String: Any]) in [
      ("appAppearanceRead", ["version": 1]),
      ("appAppearanceWrite", ["version": 1, "theme": "light"]),
      ("vaultHomeImageRead", ["version": 1]),
      ("vaultHomeImageWrite", ["version": 1, "homeImage": "letter"]),
    ] {
      let response = onMain { messenger.call(method, arguments: arguments) }
      XCTAssertNil(response, "A nil MethodChannel reply is FlutterMethodNotImplemented")
      XCTAssertEqual(keys.map { defaults.object(forKey: $0) as? String }, expected)
    }
  }

  private func onMain<T>(_ body: () -> T) -> T {
    if Thread.isMainThread { return body() }
    return DispatchQueue.main.sync(execute: body)
  }

  func testAccountNameChecksOnlyTransportBoundsAndLeavesContentToRust() {
    for name in [
      "Vault One", "", "\u{1F600}", "\u{2764}\u{FE0F}",
      "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}", "\u{0E2A}\u{0E27}\u{0E31}\u{0E2A}\u{0E14}\u{0E35}",
      "\u{0928}\u{092E}\u{0938}\u{094D}\u{0924}\u{0947}", " padded ", "e\u{0301}",
      String(repeating: "a", count: 128),
    ] {
      XCTAssertEqual(IOSVaultAccountName.withinTransportBounds(name), name)
      XCTAssertEqual(IOSPresentationRequest.selectedWrite(
        ["version": 2, "name": name, "session": "0807060504030201"])?.0, name)
    }
    XCTAssertNil(IOSVaultAccountName.withinTransportBounds(String(repeating: "a", count: 129)))
    XCTAssertNil(IOSVaultAccountName.withinTransportBounds(String(repeating: "\u{1F600}", count: 33)))
  }

  func testStoredPresentationNamesThatRustAcceptedDecodeOnIOS() throws {
    for name in ["\u{2764}\u{FE0F}", "\u{0E2A}\u{0E27}\u{0E31}\u{0E2A}\u{0E14}\u{0E35}", "\u{1F600}"] {
      let encoded = Data(name.utf8)
      var bytes = Data(repeating: 0, count: 149)
      bytes[1] = UInt8(encoded.count)
      bytes.replaceSubrange(2..<(2 + encoded.count), with: encoded)
      bytes[130] = 3
      bytes[131] = 1
      bytes.replaceSubrange(141..<149, with: Data([1, 2, 3, 4, 5, 6, 7, 8]))
      let presentation = try bytes.withUnsafeBytes {
        try IOSWalletPresentation($0.bindMemory(to: UInt8.self))
      }
      XCTAssertEqual(presentation.name, name)
    }
  }

  func testSetupMonthIsLocal() {
    let timeZone = TimeZone(secondsFromGMT: 9 * 3600)!
    let date = Date(timeIntervalSince1970: 1_767_197_400)
    XCTAssertEqual(IOSVaultSetupMonth.local(date: date, timeZone: timeZone), "2026-01")
  }

  func testCombinedProfileWriteKeepsExactSessionAndRejectsMalformedFields() {
    let request: [String: Any] = [
      "version": 2, "name": "Local", "session": "0807060504030201", "avatar": "02",
    ]
    let codec = FlutterStandardMessageCodec.sharedInstance()
    let parsed = IOSPresentationRequest.selectedWrite(codec.decode(codec.encode(request)))
    XCTAssertEqual(parsed?.0, "Local")
    XCTAssertEqual(parsed?.1.wire, "0807060504030201")
    XCTAssertEqual(parsed?.2, 2)
    let invalidAvatars: [Any] = [NSNull(), 2, "2", "00", "16"]
    for avatar in invalidAvatars {
      var invalid = request; invalid["avatar"] = avatar
      XCTAssertNil(IOSPresentationRequest.selectedWrite(invalid))
    }
    let invalidFields: [(String, Any)] = [
      ("version", true), ("session", "stale"), ("name", String(repeating: "a", count: 129)), ("extra", 1),
    ]
    for (key, value) in invalidFields {
      var invalid = request; invalid[key] = value
      XCTAssertNil(IOSPresentationRequest.selectedWrite(invalid))
    }
  }

  func testStrictRequestParsersAcceptFoundationCodecTypesWithoutCoercion() {
    let id = String(repeating: "a", count: 64)
    let session = "abcdef0102030405"
    XCTAssertTrue(IOSPresentationRequest.read(["version": 1]))
    XCTAssertFalse(IOSPresentationRequest.read(["version": true]))
    XCTAssertFalse(IOSPresentationRequest.read(["version": 1.0]))
    XCTAssertFalse(IOSPresentationRequest.read(["version": 1, "extra": 1]))
    XCTAssertTrue(IOSPresentationRequest.selectedRead(["version": 2]))
    XCTAssertFalse(IOSPresentationRequest.selectedRead(["version": 1]))
    XCTAssertEqual(
      IOSPresentationRequest.selectedWrite(
        ["version": 2, "name": "Local", "session": session])?.0,
      "Local")
    XCTAssertEqual(
      IOSPresentationRequest.selectedWrite(
        ["version": 2, "name": "Local", "session": session])?.1.wire,
      session)
    XCTAssertNil(IOSPresentationRequest.selectedWrite(
      ["version": 1, "name": "Local", "session": session]))
    XCTAssertNil(IOSPresentationRequest.selectedWrite(
      ["version": 2, "name": "Local", "session": session.uppercased()]))
    XCTAssertEqual(IOSPresentationRequest.beginQR(["version": 1, "id": id, "boostBrightness": true])?.0, id)
    XCTAssertNil(IOSPresentationRequest.beginQR(["version": 1, "id": id, "boostBrightness": 1]))

    let native = NSDictionary(dictionary: [
      "version": NSNumber(value: 1), "id": id, "boostBrightness": NSNumber(value: true),
    ])
    XCTAssertEqual(IOSPresentationRequest.beginQR(native)?.0, id)
    XCTAssertEqual(IOSPresentationRequest.beginQR(native)?.1, true)

    let codec = FlutterStandardMessageCodec.sharedInstance()
    func roundTrip(_ value: Any) -> Any? { codec.decode(codec.encode(value)) }
    XCTAssertTrue(IOSPresentationRequest.read(roundTrip(["version": 1])))
    XCTAssertTrue(IOSPresentationRequest.selectedRead(roundTrip(["version": 2])))
    XCTAssertEqual(IOSPresentationRequest.selectedWrite(roundTrip([
      "version": 2, "name": "Local", "session": session,
    ]))?.1.wire, session)
    XCTAssertEqual(
      IOSPresentationRequest.beginQR(roundTrip([
        "version": 1, "id": id, "boostBrightness": true,
      ]))?.0,
      id
    )
    XCTAssertEqual(IOSPresentationRequest.endQR(roundTrip(["version": 1, "id": id])), id)
    XCTAssertFalse(IOSPresentationRequest.read(roundTrip(["version": true])))
    XCTAssertFalse(IOSPresentationRequest.read(roundTrip(["version": 1.0])))
    XCTAssertNil(IOSPresentationRequest.beginQR(roundTrip([
      "version": 1, "id": id, "boostBrightness": 1,
    ])))
  }

  func testQrLeaseIsIdempotentAndStaleEndCannotRestoreReplacement() throws {
    let effects = FakeEffects()
    let controller = IOSQrPresentationController(effects: effects)
    let first = String(repeating: "a", count: 64), second = String(repeating: "b", count: 64)
    XCTAssertTrue(try controller.begin(id: first, facts: VAULT_QR_RESPONSE | VAULT_QR_BOOST))
    XCTAssertTrue(try controller.begin(id: first, facts: VAULT_QR_RESPONSE))
    XCTAssertEqual(effects.begins, 1)
    XCTAssertFalse(try controller.begin(id: second, facts: VAULT_QR_RESPONSE))
    XCTAssertFalse(controller.end(id: second)); XCTAssertEqual(effects.ends, 0)
    XCTAssertTrue(controller.end(id: first)); XCTAssertEqual(effects.ends, 1)
    XCTAssertTrue(try controller.begin(id: second, facts: VAULT_QR_ACCOUNT))
    XCTAssertFalse(controller.end(id: first)); XCTAssertEqual(effects.ends, 1)
    controller.revokeAll(); XCTAssertEqual(effects.ends, 2)
  }

  func testIdleOwnersRestoreExactPriorStateInEitherEndOrder() {
    for requestFirst in [true, false] {
      var disabled = false
      let idle = IOSIdlePreferenceController(read: { disabled }, write: { disabled = $0 })
      let request = IOSRequestKeepAwakeController(idle: idle)
      XCTAssertTrue(request.begin(id: "request"))
      XCTAssertTrue(idle.begin(owner: "qr:response")); XCTAssertTrue(disabled)
      if requestFirst {
        XCTAssertTrue(request.end(id: "request")); XCTAssertTrue(disabled)
        XCTAssertTrue(idle.end(owner: "qr:response"))
      } else {
        XCTAssertTrue(idle.end(owner: "qr:response")); XCTAssertTrue(disabled)
        XCTAssertTrue(request.end(id: "request"))
      }
      XCTAssertFalse(disabled)
    }

    var disabled = true
    let idle = IOSIdlePreferenceController(read: { disabled }, write: { disabled = $0 })
    let request = IOSRequestKeepAwakeController(idle: idle)
    XCTAssertTrue(request.begin(id: "request")); XCTAssertTrue(request.end(id: "request"))
    XCTAssertTrue(disabled)
  }

  func testStrictAutoLockWireRejectsNonIntegerFloatAndExpandedValues() {
    let codec = FlutterStandardMessageCodec.sharedInstance()
    func parsed(_ arguments: [String: Any]) -> Int? {
      IOSPresentationRequest.autoLockSet(codec.decode(codec.encode(arguments)))
    }
    for value in [0, 30, 60] { XCTAssertEqual(parsed(["version": 1, "delaySeconds": value]), value) }
    for value: Any in [true, false, 0.0, 30.0, 60.0, -1, 1, 31, 120, "30", NSNull()] {
      XCTAssertNil(parsed(["version": 1, "delaySeconds": value]))
    }
    XCTAssertNil(parsed(["version": true, "delaySeconds": 30]))
    XCTAssertNil(parsed(["version": 1.0, "delaySeconds": 30]))
    XCTAssertNil(parsed(["version": 1, "delaySeconds": 30, "extra": 0]))
    XCTAssertNil(parsed(["version": 1]))
  }

  func testExperimentalSettingWireRequiresExactVersionIntegerAndBoolean() {
    XCTAssertEqual(IOSPresentationRequest.experimentalSet(["version": 1, "enabled": true]), true)
    XCTAssertEqual(IOSPresentationRequest.experimentalSet(["version": 1, "enabled": false]), false)
    for value: [String: Any] in [
      ["version": true, "enabled": true], ["version": 1.0, "enabled": true],
      ["version": 1, "enabled": 1], ["version": 1, "enabled": "true"],
      ["version": 1], ["version": 1, "enabled": true, "extra": false],
    ] { XCTAssertNil(IOSPresentationRequest.experimentalSet(value)) }
    XCTAssertEqual(IOSVaultFailure.oneTimeAddressVerificationDisabled.channelCode,
                   "one_time_address_verification_disabled")
  }
}
/// The driver only relays. A scripted Rust owner decides every step here.
final class LifecycleDriverTests: XCTestCase {
  private var script: [UInt32: VaultLifecycleResult] = [:]
  private var sent: [(event: UInt32, facts: UInt32, arg: UInt64)] = []
  private var timers: [(TimeInterval, () -> Void)] = []
  private var cancelled = 0

  private func driver() -> IOSLifecycleDriver {
    let driver = IOSLifecycleDriver(worker: .main, now: { 7 }, schedule: { [unowned self] delay, callback in
      timers.append((delay, callback)); return { self.cancelled += 1 }
    }, report: { [unowned self] event, now, facts, arg in
      XCTAssertEqual(now, 7)
      sent.append((event, facts, arg))
      return script[event] ?? VaultLifecycleResult()
    })
    driver.deviceSafe = { true }
    driver.facts = { VAULT_FACT_FOREGROUND }
    return driver
  }

  func testEffectsRunFromTheLowestBitAndOneTimerIsReplaced() {
    let owner = driver()
    var effects: [UInt32] = []
    owner.effect = { effects.append($0) }
    script[VAULT_LIFECYCLE_LOCK_NOW] = VaultLifecycleResult(status: 0, effects: 8191, reply: 0, flags: 0, ticket: 0, wake_ms: 1_500)
    owner.lockImmediately(); owner.lockImmediately()
    let order = (0..<13).map { UInt32(1) << $0 }
    XCTAssertEqual(effects, order + order)
    XCTAssertEqual(timers.map(\.0), [1.5, 1.5])
    XCTAssertEqual(cancelled, 1)
    script[VAULT_LIFECYCLE_LOCK_NOW] = VaultLifecycleResult()
    owner.lockImmediately()
    XCTAssertEqual(cancelled, 1, "Zero leaves the timer alone")
  }

  func testEveryWaitingCallerGetsTheOneAnswerForItsTicket() {
    let owner = driver()
    var replies: [String] = []
    let waiting = VaultLifecycleResult(status: 0, effects: 0, reply: 0, flags: 0, ticket: 9, wake_ms: 10)
    owner.answer(waiting) { replies.append("a\($0)") }
    owner.answer(waiting) { replies.append("b\($0)") }
    owner.answer(VaultLifecycleResult(status: 0, effects: 0, reply: 2, flags: 0, ticket: 0, wake_ms: 0)) { replies.append("c\($0)") }
    XCTAssertEqual(replies, ["c2"], "A refusal answers at once")
    // A reply on another event is never for a ticket, even if its argument matches.
    script[VAULT_LIFECYCLE_BACKGROUND] = VaultLifecycleResult(status: 9, effects: 0, reply: 3, flags: 0, ticket: 0, wake_ms: 10)
    owner.didEnterBackground()
    XCTAssertEqual(replies, ["c2"])
    script[VAULT_LIFECYCLE_WAKE] = VaultLifecycleResult(status: 0, effects: 0, reply: 1, flags: 0, ticket: 0, wake_ms: 0)
    timers.last?.1(); timers.last?.1()
    XCTAssertEqual(replies, ["c2", "a1", "b1"])
    XCTAssertEqual(sent.filter { $0.event == VAULT_LIFECYCLE_WAKE }.map(\.arg), [9, 0])
  }

  func testTheWorkerStepRunsOnceAndItsResultSchedulesTheNextWake() {
    let owner = driver()
    script[VAULT_LIFECYCLE_LOCK_NOW] = VaultLifecycleResult(status: 0, effects: 0, reply: 0,
      flags: VAULT_LIFECYCLE_FLAG_DRAIN, ticket: 0, wake_ms: 0)
    script[VAULT_LIFECYCLE_DRAIN] = VaultLifecycleResult(status: 0, effects: 0, reply: 0, flags: 0, ticket: 0, wake_ms: 1)
    owner.lockImmediately()
    XCTAssertTrue(owner.draining)
    let stepped = expectation(for: NSPredicate { _, _ in self.timers.count == 1 }, evaluatedWith: nil)
    wait(for: [stepped], timeout: 2)
    XCTAssertEqual(sent.map(\.event), [VAULT_LIFECYCLE_LOCK_NOW, VAULT_LIFECYCLE_DRAIN])
    XCTAssertTrue(owner.draining, "The wake that settles the step is still due")
    timers[0].1()
    XCTAssertFalse(owner.draining)
  }

  func testAnAdmissionCheckOffTheMainThreadReturnsAtOnceAndAppliesItsEffectsOnMain() {
    let owner = driver()
    let applied = expectation(description: "effect ran on main")
    owner.effect = { _ in XCTAssertTrue(Thread.isMainThread); applied.fulfill() }
    script[VAULT_LIFECYCLE_ADMISSION] = VaultLifecycleResult(status: 0, effects: 1, reply: 0, flags: 0, ticket: 0, wake_ms: 0)
    let checked = expectation(description: "worker got its answer")
    DispatchQueue.global().async { XCTAssertFalse(owner.admitsProtectedWork()); checked.fulfill() }
    wait(for: [checked, applied], timeout: 2)
    XCTAssertEqual(sent.first?.facts, VAULT_FACT_DEVICE_SAFE, "Only the device fact is read off main")
  }
}

private final class FakeEffects: IOSQrPresentationEffects {
  struct Snapshot {}
  var begins = 0, ends = 0
  func begin(id: String, boostBrightness: Bool) throws -> Snapshot { begins += 1; return Snapshot() }
  func end(_ snapshot: Snapshot) { ends += 1 }
}

extension PresentationPreferencesTests {
  func testQrOwnersStayAwakeWithoutAnActivityClockAndRestoreOnDismissal() {
    for owner in ["scan:request", "qr:response", "qr:account"] {
      var disabled = false
      let idle = IOSIdlePreferenceController(read: { disabled }, write: { disabled = $0 })
      XCTAssertTrue(idle.begin(owner: owner)); XCTAssertTrue(disabled)
      for _ in 0..<2 {
        XCTAssertTrue(disabled, "Visible QR ownership has no touch or idle deadline")
      }
      XCTAssertTrue(idle.end(owner: owner)); XCTAssertFalse(disabled)
    }
  }

  func testLockAndBackgroundRevokeQrOwnersBeforeCleanupAndRejectStaleEnds() {
    for prior in [false, true] {
      var disabled = prior
      let idle = IOSIdlePreferenceController(read: { disabled }, write: { disabled = $0 })
      let request = IOSRequestKeepAwakeController(idle: idle)
      XCTAssertTrue(request.begin(id: "old"))
      XCTAssertTrue(idle.begin(owner: "scan:old"))
      XCTAssertTrue(idle.begin(owner: "qr:old"))
      XCTAssertTrue(disabled)
      // The bridge uses this synchronous sequence on Lock/background/inactivity.
      XCTAssertTrue(request.revokeAll())
      idle.revokePresentations(); XCTAssertEqual(disabled, prior)
      XCTAssertTrue(request.begin(id: "new")); XCTAssertTrue(disabled)
      XCTAssertFalse(request.end(id: "old"))
      XCTAssertFalse(idle.end(owner: "qr:old")); XCTAssertTrue(disabled)
      XCTAssertTrue(request.end(id: "new")); XCTAssertEqual(disabled, prior)
    }
  }

  func testSecretAndQrWakeReleaseIndependently() {
    var disabled = false
    let idle = IOSIdlePreferenceController(read: { disabled }, write: { disabled = $0 })
    XCTAssertTrue(idle.begin(owner: "request"))
    idle.beginSecret(owner: "recovery")
    XCTAssertTrue(idle.endSecret(owner: "recovery")); XCTAssertTrue(disabled)
    idle.beginSecret(owner: "phrase")
    idle.revokePresentations(); XCTAssertTrue(disabled)
    XCTAssertTrue(idle.endSecret(owner: "phrase")); XCTAssertFalse(disabled)
    XCTAssertFalse(idle.end(owner: "request"))
  }

  func testSecretWakeRestoresPreexistingGrantAndReleasesEveryOwner() {
    for initial in [false, true] {
      var disabled = initial
      let idle = IOSIdlePreferenceController(read: { disabled }, write: { disabled = $0 })
      idle.beginSecret(owner: "phrase"); idle.beginSecret(owner: "restore")
      XCTAssertTrue(disabled)
      XCTAssertTrue(idle.endSecret(owner: "phrase")); XCTAssertTrue(disabled)
      XCTAssertTrue(idle.endSecret(owner: "restore")); XCTAssertEqual(disabled, initial)
      XCTAssertFalse(idle.endSecret(owner: "restore")); XCTAssertEqual(disabled, initial)
    }
  }
}

final class ProtectionCallbackTests: XCTestCase {
  private func directory() throws -> URL {
    let value = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: value, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    addTeardownBlock { try? FileManager.default.removeItem(at: value) }
    return value
  }

  func testVerifyUsesTwoForConfirmedMismatchAndOneForUnreadable() throws {
    let dir = try directory()
    let file = dir.appendingPathComponent("item")
    try Data([1]).write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    var target = file
    var values = URLResourceValues(); values.isExcludedFromBackup = true
    try target.setResourceValues(values)
    XCTAssertEqual(file.path.withCString { iosPolicyProtectionVerify(nil, $0, 0) }, 0)
    XCTAssertEqual(iosPolicyProtectionVerify(nil, nil, 0), 1)
    XCTAssertEqual(dir.appendingPathComponent("missing").path.withCString {
      iosPolicyProtectionVerify(nil, $0, 0)
    }, 1)
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
    XCTAssertEqual(file.path.withCString { iosPolicyProtectionVerify(nil, $0, 0) }, 2,
      "a read attribute mismatch is confirmed")
    XCTAssertEqual(file.path.withCString { iosPolicyProtectionApply(nil, $0, 0) }, 0)
    XCTAssertEqual(file.path.withCString { iosPolicyProtectionVerify(nil, $0, 0) }, 0)
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: dir.path)
    XCTAssertEqual(dir.path.withCString { iosPolicyProtectionVerify(nil, $0, 1) }, 2,
      "directory permissions use the same confirmed mismatch code")
  }

  func testWalletStorageInstallsOnceOnWorkerAndTreatsPendingAsInstalled() throws {
    let directory = try directory().appendingPathComponent("vault-root-v1", isDirectory: true)
    _ = vault_test_reset_vault_storage()
    IOSWalletStorage.shared.testResetInstalled(path: directory)
    defer {
      // Leave the shared installer latched for later test classes; the next
      // TestWalletFiles fixture resets and installs its own area.
      IOSWalletStorage.shared.testMarkInstalled()
    }
    // Main-thread queries fail closed and never install storage there.
    XCTAssertFalse(IOSWalletStorage.shared.ensureInstalled())
    let worker = DispatchQueue(label: "wallet-storage-test-worker")
    let installed = expectation(description: "worker install")
    worker.async {
      XCTAssertTrue(IOSWalletStorage.shared.ensureInstalled())
      installed.fulfill()
    }
    wait(for: [installed], timeout: 5)
    XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))
    XCTAssertTrue(IOSWalletStorage.shared.ensureInstalled(),
      "installed state is readable from main without file I/O")
    let reply = try IOSWalletNative.lockReply()
    defer { reply.close() }
    XCTAssertEqual(reply.outcome, IOSWalletOutcome.ok.rawValue)

    // Forget only the Swift latch while Rust still owns the area: the second
    // install reports Pending and must count as installed.
    IOSWalletStorage.shared.testResetInstalled(path: directory)
    let pending = expectation(description: "pending install")
    worker.async {
      XCTAssertTrue(IOSWalletStorage.shared.ensureInstalled())
      pending.fulfill()
    }
    wait(for: [pending], timeout: 5)
    let replyAfterPending = try IOSWalletNative.lockReply()
    defer { replyAfterPending.close() }
    XCTAssertEqual(replyAfterPending.outcome, IOSWalletOutcome.ok.rawValue)
  }
}

/// Stands in for the Rust commands. Rust owns merge, eviction and expiry (covered by its own tests);
/// this fake only prepends rows so the Swift file and session handling can be checked.
private final class FakeSecurityLogRust {
  var commands: [UInt32] = []
  var hidden: [Data] = []
  func call(_ command: UInt32, _ stored: Data, _ value: Data, _ session: String, _ walletID: Data) throws -> Data {
    commands.append(command)
    switch command {
    case 28: return try seal(walletID, rows: Array(([value] + rows(walletID, stored)).prefix(20)))
    case 29: return plain(try rows(walletID, stored))
    case 30:
      guard stored.isEmpty, walletID.count == 8 else { throw IOSVaultFailure.invalidInput }
      hidden.insert(value, at: 0); return Data()
    case 31:
      guard stored.isEmpty, walletID.count == 8 else { throw IOSVaultFailure.invalidInput }
      return plain(hidden)
    default: throw IOSVaultFailure.invalidInput
    }
  }
  private func plain(_ rows: [Data]) -> Data { rows.reduce(Data([1, UInt8(rows.count)])) { $0 + $1 } }
  private func seal(_ walletID: Data, rows: [Data]) throws -> Data {
    var padded = plain(rows); padded.append(Data(repeating: 0, count: 182 - padded.count))
    return Data([1]) + (try ChaChaPoly.seal(padded, using: SymmetricKey(data: SHA256.hash(data: walletID)))).combined
  }
  private func rows(_ walletID: Data, _ stored: Data) throws -> [Data] {
    guard !stored.isEmpty else { return [] }
    guard stored.count == 211, stored.first == 1 else { throw IOSVaultFailure.storage }
    let plain = try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: stored.dropFirst()),
      using: SymmetricKey(data: SHA256.hash(data: walletID)))
    return (0..<Int(plain[1])).map { Data(plain[(2 + $0 * 6)..<(8 + $0 * 6)]) }
  }
}

final class SecurityLogTests: XCTestCase {
  private let session = "0100000000000000"
  private lazy var a = IOSSecurityLogTicket(walletID: Data(repeating: 1, count: 16), session: session)
  private lazy var b = IOSSecurityLogTicket(walletID: Data(repeating: 2, count: 16), session: session)
  private lazy var extraWord = IOSSecurityLogTicket(walletID: Data(repeating: 7, count: 8), session: session, hidden: true)
  private func store(directory: URL, rust: FakeSecurityLogRust = FakeSecurityLogRust(), today: @escaping () -> Int = { 20_000 },
                     schedule: @escaping (@escaping () -> Void) throws -> Void = { $0() },
                     verifyFault: @escaping (URL, Bool) throws -> Void = { _, _ in }) -> IOSWalletSecurityLog {
    IOSWalletSecurityLog(directory: directory, today: today, schedule: schedule, verify: { path, isDirectory in
      try verifyFault(path, isDirectory)
      let attributes = try FileManager.default.attributesOfItem(atPath: path.path)
      guard (attributes[.posixPermissions] as? NSNumber)?.intValue == (isDirectory ? 0o700 : 0o600),
            try path.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true else {
        throw IOSVaultFailure.storage
      }
    }, native: rust.call)
  }
  private func directory() throws -> URL {
    let value = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: value, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: value) }
    return value
  }
  private func read(_ store: IOSWalletSecurityLog, _ ticket: IOSSecurityLogTicket) -> Result<[IOSSecurityLogEvent], Error>? {
    var result: Result<[IOSSecurityLogEvent], Error>?
    store.read(ticket) { result = $0 }
    return result
  }
  func testStandardLogKeepsOnlySealedBytesInOneProtectedFile() throws {
    let path = try directory(), rust = FakeSecurityLogRust()
    let store = store(directory: path, rust: rust)
    store.record(a, kind: .signed, current: { true })
    store.record(a, kind: .failedUnlock, count: 7, current: { true })
    let events = try XCTUnwrap(read(store, a)).get()
    XCTAssertEqual(events, [IOSSecurityLogEvent(kind: .failedUnlock, day: 20_000, count: 7),
                            IOSSecurityLogEvent(kind: .signed, day: 20_000, count: 1)])
    XCTAssertEqual(Set(try XCTUnwrap(events.first).channelValue.keys), ["kind", "day", "count"])
    XCTAssertEqual(rust.commands, [28, 28, 29])
    let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: path, includingPropertiesForKeys: nil).first)
    XCTAssertEqual(try Data(contentsOf: file).count, 211)
    XCTAssertEqual(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
  }
  func testExtraWordEventsGoToRustMemoryAndNeverTouchStorage() throws {
    let path = try directory().appendingPathComponent("security-log"), rust = FakeSecurityLogRust()
    let store = store(directory: path, rust: rust)
    store.record(extraWord, kind: .signed, current: { true })
    store.record(extraWord, kind: .network, current: { true })
    XCTAssertEqual(try XCTUnwrap(read(store, extraWord)).get().map(\.kind), [.network, .signed])
    XCTAssertEqual(rust.commands, [30, 30, 31])
    XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
    store.record(extraWord, kind: .signed, current: { false })
    XCTAssertEqual(rust.hidden.count, 2)
  }
  func testACountBeyondItsByteIsDropped() throws {
    let path = try directory(), rust = FakeSecurityLogRust()
    for count in [-1, 256] { store(directory: path, rust: rust).record(a, kind: .failedUnlock, count: count, current: { true }) }
    XCTAssertEqual(rust.commands, [])
    store(directory: path, rust: rust).record(a, kind: .failedUnlock, count: 255, current: { true })
    XCTAssertEqual(rust.commands, [28])
  }
  func testInvalidDaysAndZeroCountAreRefusedBeforeScheduling() throws {
    var jobs: [() -> Void] = []
    var failures = 0
    let rejectedDays = [4_294_967_296, Int.min, Int(VAULT_LIMIT_SECURITY_LOG_MAX_DAY) + 1]
    for day in rejectedDays {
      store(directory: try directory(), today: { day }, schedule: { jobs.append($0) })
        .record(a, kind: .signed, failed: { failures += 1 }, current: { true })
    }
    store(directory: try directory(), schedule: { jobs.append($0) })
      .record(a, kind: .signed, count: 0, failed: { failures += 1 }, current: { true })
    XCTAssertTrue(jobs.isEmpty)
    XCTAssertEqual(failures, rejectedDays.count + 1)
  }
  func testOutOfRangeReadDaysFailBeforeCallingRust() throws {
    let rust = FakeSecurityLogRust()
    for day in [4_294_967_296, Int.min, Int(VAULT_LIMIT_SECURITY_LOG_MAX_DAY) + 1] {
      let store = store(directory: try directory(), rust: rust, today: { day })
      if case .success = try XCTUnwrap(read(store, a)) { XCTFail("Invalid day must not read") }
    }
    XCTAssertEqual(rust.commands, [])
  }
  func testDayZeroAndMaximumDayAreRecordedAndRead() throws {
    for day in [0, Int(VAULT_LIMIT_SECURITY_LOG_MAX_DAY)] {
      let store = store(directory: try directory(), today: { day })
      store.record(a, kind: .signed, current: { true })
      XCTAssertEqual(try XCTUnwrap(read(store, a)).get(),
                     [IOSSecurityLogEvent(kind: .signed, day: day, count: 1)])
    }
  }
  func testVaultIsolationAndRetirementRejectQueuedWrites() throws {
    var jobs: [() -> Void] = []
    let store = store(directory: try directory(), schedule: { jobs.append($0) })
    store.record(a, kind: .created, current: { true }); jobs.removeFirst()()
    store.record(b, kind: .restored, current: { true }); jobs.removeFirst()()
    store.record(a, kind: .signed, current: { true })
    try store.retire(walletID: a.walletID); jobs.removeFirst()()
    store.record(a, kind: .settings, current: { true }); jobs.removeFirst()()
    store.read(a) { if case .success = $0 { XCTFail("Retired logs cannot be read") } }; jobs.removeFirst()()
    store.read(b) { XCTAssertEqual(try? $0.get().map(\.kind), [.restored]) }; jobs.removeFirst()()
  }
  func testRetirementClearsFinalAndTemporaryUntilExactCancellationReleasesIt() throws {
    let path = try directory(); let store = store(directory: path)
    store.record(a, kind: .created, current: { true })
    let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: path, includingPropertiesForKeys: nil).first)
    let temporary = path.appendingPathComponent(".\(file.lastPathComponent).tmp")
    try FileManager.default.copyItem(at: file, to: temporary)
    try store.retire(walletID: a.walletID)
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
    store.record(a, kind: .settings, current: { true })
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    store.releaseRetirement(walletID: a.walletID)
    store.record(a, kind: .settings, current: { true })
    XCTAssertEqual(try XCTUnwrap(read(store, a)).get().map(\.kind), [.settings])
  }
  func testStaleAndFailedWritesDoNotAffectTheSource() throws {
    var jobs: [() -> Void] = []
    let path = try directory().appendingPathComponent("not-a-directory")
    try Data([1]).write(to: path)
    let failing = store(directory: path, schedule: { jobs.append($0) })
    failing.record(a, kind: .signed, current: { true })
    XCTAssertEqual(jobs.count, 1) // The caller returns before any disk access.
    jobs.removeFirst()()
    let safe = store(directory: try directory())
    for kind in IOSSecurityEventKind.allCases { safe.record(a, kind: kind, current: { false }) }
    XCTAssertEqual(try XCTUnwrap(read(safe, a)).get(), [])
  }
  func testCiphertextHidesTheDayAndTamperingFailsTheRead() throws {
    let path = try directory(); let store = store(directory: path)
    store.record(a, kind: .signed, current: { true })
    let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: path, includingPropertiesForKeys: nil).first)
    var bytes = try Data(contentsOf: file)
    XCTAssertEqual(bytes.count, 211)
    XCTAssertNil(bytes.range(of: Data([0, 0, 0x4e, 0x20])))
    bytes[20] ^= 1; try bytes.write(to: file)
    if case .success = try XCTUnwrap(read(store, a)) { XCTFail("Tampered events must not read") }
  }
  func testSimulatorProtectionMetadataMeasurement() throws {
    let path = try directory().appendingPathComponent("protection-measurement")
    try Data([1]).write(to: path, options: [.completeFileProtection])
    let attributes = try FileManager.default.attributesOfItem(atPath: path.path)
    print("SECURITY_LOG_PROTECTION_MEASUREMENT protection=\(String(describing: attributes[.protectionKey]))")
  }
  func testCorruptDataIsNotReportedAsAnEmptyLog() throws {
    let path = try directory()
    let store = store(directory: path)
    store.record(a, kind: .created, current: { true })
    let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: path, includingPropertiesForKeys: nil).first)
    try Data([1, 1, 1]).write(to: file)
    if case .success = try XCTUnwrap(read(store, a)) { XCTFail("Corrupt local events must not appear empty") }
    XCTAssertEqual(try XCTUnwrap(read(store, b)).get(), [])
  }
  func testDecodeAcceptsOnlyWholeRows() throws {
    func row(_ kind: UInt8, _ day: Int, _ count: UInt8) -> Data {
      var bytes = Data([1, 1, kind])
      for shift in [24, 16, 8, 0] { bytes.append(UInt8(truncatingIfNeeded: day >> shift)) }
      bytes.append(count)
      return bytes
    }
    let expected = [IOSSecurityLogEvent(kind: .failedUnlock, day: 2_932_896, count: 255)]
    var full = row(8, 2_932_896, 255)
    XCTAssertEqual(try IOSWalletSecurityLog.decode(&full), expected)
    var empty = Data([1, 0])
    XCTAssertEqual(try IOSWalletSecurityLog.decode(&empty), [])
    var trailing = row(3, 1, 1)
    trailing.append(0)
    // The earlier 9-byte rows (kind and millisecond time) are not read.
    let earlier = Data([1, 1, 3, 0, 0, 0, 0, 0, 0, 0, 100])
    let invalid: [Data] = [row(9, 1, 1), row(0, 1, 1), trailing, Data([1, 21]), Data([1]), earlier]
    for bytes in invalid {
      var copy = bytes
      XCTAssertThrowsError(try IOSWalletSecurityLog.decode(&copy))
    }
  }
  func testTheEarlierLogDirectoryIsDeletedWithoutBlocking() throws {
    let base = try directory()
    let earlier = base.appendingPathComponent("security-log-v1", isDirectory: true)
    try FileManager.default.createDirectory(at: earlier, withIntermediateDirectories: true)
    try Data(count: 211).write(to: earlier.appendingPathComponent(String(repeating: "a", count: 64)))
    var jobs: [() -> Void] = []
    let store = store(directory: base.appendingPathComponent("security-log"), schedule: { jobs.append($0) })
    store.discard(earlier)
    XCTAssertTrue(FileManager.default.fileExists(atPath: earlier.path)) // Queued, not done on the caller.
    jobs.removeFirst()()
    XCTAssertFalse(FileManager.default.fileExists(atPath: earlier.path))
    store.discard(earlier); jobs.removeFirst()()
    let file = base.appendingPathComponent("not-a-directory")
    try Data([1]).write(to: file)
    store.discard(file); jobs.removeFirst()()
    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    self.store(directory: base, schedule: { _ in throw IOSVaultFailure.busy }).discard(earlier)
  }
  func testLocalEpochDayIsTheDeviceCalendarDateAcrossTimeZones() throws {
    // 2024-10-04T23:30 and 2024-10-05T00:30 local time in UTC-8 (PDT here) and UTC+9.
    for zone in ["America/Los_Angeles", "Asia/Seoul"] {
      var calendar = Calendar(identifier: .gregorian)
      calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
      let before = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 10, day: 4, hour: 23, minute: 30)))
      let after = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 10, day: 5, hour: 0, minute: 30)))
      XCTAssertEqual(IOSWalletSecurityLog.localEpochDay(at: before, calendar: calendar), 20_000, zone)
      XCTAssertEqual(IOSWalletSecurityLog.localEpochDay(at: after, calendar: calendar), 20_001, zone)
      // A non-Gregorian preferred calendar only lends its time zone.
      for identifier in [Calendar.Identifier.buddhist, .japanese, .islamicUmmAlQura] {
        var preferred = Calendar(identifier: identifier)
        preferred.timeZone = calendar.timeZone
        XCTAssertEqual(IOSWalletSecurityLog.localEpochDay(at: before, calendar: preferred), 20_000, "\(zone) \(identifier)")
        XCTAssertEqual(IOSWalletSecurityLog.localEpochDay(at: after, calendar: preferred), 20_001, "\(zone) \(identifier)")
      }
    }
  }
  func testWaitingWrongEntriesAccumulateUntilTakenOnce() {
    var notified = 0
    IOSClearedFailureReports.install { notified += 1 }
    defer { IOSClearedFailureReports.install(nil); _ = IOSClearedFailureReports.take() }
    _ = IOSClearedFailureReports.take()
    IOSClearedFailureReports.publish(200)
    IOSClearedFailureReports.publish(100)
    XCTAssertEqual(notified, 2)
    XCTAssertEqual(IOSClearedFailureReports.pending(), 255)
    XCTAssertEqual(IOSClearedFailureReports.take(), 255)
    XCTAssertEqual(IOSClearedFailureReports.take(), 0)
  }
  func testAWaitingCountWaitsThroughTheExtraWordVaultAndReturnsOnFailure() {
    _ = IOSClearedFailureReports.take()
    defer { _ = IOSClearedFailureReports.take() }
    IOSClearedFailureReports.publish(4)
    var recorded: [(IOSSecurityLogTicket, Int)] = []
    var failWrite = false
    func step(_ ticket: IOSSecurityLogTicket?) -> Bool {
      IOSWalletSecurityLogObserver.flushStep(capture: { ticket }) { ticket, count, failed in
        recorded.append((ticket, count))
        if failWrite { failed() }
      }
    }
    // While the extra-word vault is open, or nothing is reachable, the count waits.
    XCTAssertTrue(step(extraWord))
    XCTAssertTrue(step(nil))
    XCTAssertTrue(recorded.isEmpty)
    XCTAssertEqual(IOSClearedFailureReports.pending(), 4)
    // Back in the standard vault: a failed write puts the count back.
    failWrite = true
    XCTAssertFalse(step(a))
    XCTAssertEqual(IOSClearedFailureReports.pending(), 4)
    failWrite = false
    XCTAssertFalse(step(a))
    XCTAssertEqual(recorded.map(\.1), [4, 4])
    XCTAssertFalse(recorded.contains { $0.0.hidden })
    XCTAssertEqual(IOSClearedFailureReports.pending(), 0)
    XCTAssertFalse(step(a))
    XCTAssertEqual(recorded.count, 2)
  }
  func testAnEventThatIsNotWrittenReportsItOnce() throws {
    let path = try directory()
    var failures = 0
    store(directory: path).record(a, kind: .failedUnlock, count: 3, failed: { failures += 1 }, current: { true })
    XCTAssertEqual(failures, 0)
    store(directory: path).record(a, kind: .failedUnlock, count: 3, failed: { failures += 1 }, current: { false })
    XCTAssertEqual(failures, 1)
    store(directory: path).record(extraWord, kind: .signed, failed: { failures += 1 }, current: { false })
    XCTAssertEqual(failures, 2)
    store(directory: path, schedule: { _ in throw IOSVaultFailure.busy })
      .record(a, kind: .failedUnlock, count: 3, failed: { failures += 1 }, current: { true })
    XCTAssertEqual(failures, 3)
    let retiring = store(directory: path)
    try retiring.retire(walletID: a.walletID)
    retiring.record(a, kind: .failedUnlock, count: 3, failed: { failures += 1 }, current: { true })
    XCTAssertEqual(failures, 4)
  }
  func testAReplaceThatLandsBeforeItsFinalCheckFailsCountsAsWritten() throws {
    var faults = 1, failures = 0
    let store = store(directory: try directory(), verifyFault: { path, isDirectory in
      // Only the final file, once: by then the rename has already happened.
      guard !isDirectory, !path.lastPathComponent.hasPrefix("."), faults > 0 else { return }
      faults -= 1; throw IOSVaultFailure.storage
    })
    store.record(a, kind: .failedUnlock, count: 3, failed: { failures += 1 }, current: { true })
    // The row is already in the file, so putting the count back would record it twice.
    XCTAssertEqual(failures, 0)
    XCTAssertEqual(try XCTUnwrap(read(store, a)).get(), [IOSSecurityLogEvent(kind: .failedUnlock, day: 20_000, count: 3)])
  }
  private final class Host: IOSSecurityLogHost {
    let ticket: IOSSecurityLogTicket
    init(_ ticket: IOSSecurityLogTicket) { self.ticket = ticket }
    func captureSecurityLogTicket(session: String?) -> IOSSecurityLogTicket? { ticket }
    func securityLogTicketIsCurrent(_ ticket: IOSSecurityLogTicket) -> Bool { true }
    func securityLogWorkerCurrent(_ ticket: IOSSecurityLogTicket) -> Bool { true }
    func securityLogExperimentalSetting(_ method: String) -> Bool? { nil }
    func securityLogAutoLockDelay() -> Int? { nil }
  }
  func testPhraseAuthorizationWithoutWordPublicationDoesNotRecordAView() throws {
    let log = store(directory: try directory())
    let host = Host(a)
    let observer = IOSWalletSecurityLogObserver(bridge: host, log: log)
    let authorize = observer.wrap(FlutterMethodCall(methodName: "launchPhraseView", arguments: nil)) { _ in }
    authorize(["version": 1, "status": "readAuthorized"])
    // A later cancellation/read failure has no word packet to publish.
    XCTAssertTrue(try XCTUnwrap(read(log, a)).get().isEmpty)
  }
  func testAFailedObserverWriteOfTheWaitingCountPutsItBack() throws {
    _ = IOSClearedFailureReports.take()
    defer { _ = IOSClearedFailureReports.take() }
    IOSClearedFailureReports.publish(4)
    let blocked = try directory().appendingPathComponent("not-a-directory")
    try Data([1]).write(to: blocked)
    var jobs: [() -> Void] = []
    let host = Host(a)
    let observer = IOSWalletSecurityLogObserver(bridge: host, log: store(directory: blocked, schedule: { jobs.append($0) }))
    XCTAssertTrue(observer.handle(
      FlutterMethodCall(methodName: "securityLogRead", arguments: ["version": 1, "session": session])) { _ in })
    // Taken for the queued write, then put back when that write fails.
    XCTAssertEqual(IOSClearedFailureReports.pending(), 0)
    while !jobs.isEmpty { jobs.removeFirst()() }
    XCTAssertEqual(IOSClearedFailureReports.pending(), 4)
  }
  func testOpeningTheLogWritesAWaitingCountBeforeReadingIt() throws {
    _ = IOSClearedFailureReports.take()
    defer { _ = IOSClearedFailureReports.take() }
    // A count left waiting while the extra-word vault was open.
    IOSClearedFailureReports.publish(4)
    var jobs: [() -> Void] = []
    let rust = FakeSecurityLogRust()
    let host = Host(a)
    let observer = IOSWalletSecurityLogObserver(
      bridge: host, log: store(directory: try directory(), rust: rust, schedule: { jobs.append($0) }))
    let replied = expectation(description: "read reply")
    var events: [[String: Any]] = []
    XCTAssertTrue(observer.handle(
      FlutterMethodCall(methodName: "securityLogRead", arguments: ["version": 1, "session": session])
    ) { value in
      events = ((value as? [String: Any])?["events"] as? [[String: Any]]) ?? []
      replied.fulfill()
    })
    // The write is queued before the read on the serial log worker.
    while !jobs.isEmpty { jobs.removeFirst()() }
    wait(for: [replied], timeout: 2)
    XCTAssertEqual(rust.commands, [28, 29])
    XCTAssertEqual(events.first?["kind"] as? Int, 8)
    XCTAssertEqual(events.first?["count"] as? Int, 4)
  }
  func testDecodeErasesTheCallersPlaintext() throws {
    var plain = Data([1, 1, 3, 0, 0, 0x4e, 0x20, 2])
    XCTAssertEqual(try IOSWalletSecurityLog.decode(&plain), [IOSSecurityLogEvent(kind: .signed, day: 20_000, count: 2)])
    XCTAssertTrue(plain.allSatisfy { $0 == 0 })
    var invalid = Data([1, 1, 9, 0, 0, 0, 1, 1])
    XCTAssertThrowsError(try IOSWalletSecurityLog.decode(&invalid))
    XCTAssertTrue(invalid.allSatisfy { $0 == 0 })
  }
  func testSourcesRecordOnlyAuthoritativeCompletionAndNeverRedisplayOrHiddenEvents() {
    func event(_ method: String, _ status: String) -> IOSSecurityEventKind? {
      IOSSecurityLogSource.event(method: method, arguments: ["mode": "create"], response: ["status": status])
    }
    XCTAssertNil(event("launchRecovery", "completed"))
    XCTAssertNil(event("launchRecovery", "cancelled"))
    for method in ["beginSetupFlow", "continueSetupFlow", "readSetupFlow", "cancelSetupFlow"] {
      XCTAssertNil(event(method, "completed"), "Public receipts cannot create setup log events")
    }
    XCTAssertEqual(IOSSecurityLogSource.event(method: "finishSharedSpend", arguments: nil, response: ["phase": "response"]), .signed)
    for method in ["redisplaySharedSpendResponse", "replaySigningRound", "openPassphraseWallet", "closePassphraseWallet"] {
      XCTAssertNil(IOSSecurityLogSource.event(method: method, arguments: nil, response: ["phase": "response", "status": "completed"]))
    }
    for method in ["configureVaultBiometrics", "configureVaultSigningSettings"] {
      XCTAssertEqual(event(method, "configured"), .settings)
      XCTAssertNil(event(method, "cancelled"))
    }
    XCTAssertEqual(event("launchVaultPasscodeChange", "changed"), .settings)
    XCTAssertNil(event("launchVaultPasscodeChange", "cancelled"))
    XCTAssertNil(event("launchPhraseView", "readAuthorized"))
    for status in ["cancelled", "closed", "completed"] { XCTAssertNil(event("launchPhraseView", status)) }
    XCTAssertEqual(IOSSecurityLogSource.event(method: "oneTimeAddressVerificationSet", arguments: ["enabled": true], response: ["enabled": true], previousEnabled: false), .settings)
    XCTAssertNil(IOSSecurityLogSource.event(method: "oneTimeAddressVerificationSet", arguments: ["enabled": true], response: ["enabled": true], previousEnabled: true))
    for method in IOSSecurityLogSource.methods {
      XCTAssertNil(IOSSecurityLogSource.event(method: method, arguments: ["enabled": true],
        response: ["phase": "response", "status": "configured", "enabled": true], previousEnabled: false, eligibleAtStart: false))
    }
  }
  func testNameAndPictureChangesAreNotSecuritySettings() {
    for method in ["vaultPresentationWrite", "vaultAvatarWrite"] {
      XCTAssertFalse(IOSSecurityLogSource.methods.contains(method))
      XCTAssertNil(IOSSecurityLogSource.event(method: method, arguments: nil, response: ["version": 2, "session": session]))
    }
    XCTAssertTrue(IOSSecurityLogSource.methods.contains("configureVaultSigningSettings"))
  }
  func testKindTagsMatchTheRustFormat() {
    XCTAssertEqual(IOSSecurityEventKind.allCases.map(\.rawValue), [1, 2, 3, 4, 5, 6, 7, 8])
    XCTAssertEqual(IOSSecurityEventKind.allCases, [.created, .restored, .signed, .network, .ignored, .settings, .phraseViewed, .failedUnlock])
  }
  func testAutoLockRecordsOnlyAChangedExactNativeReadback() {
    XCTAssertTrue(IOSSecurityLogSource.methods.contains("autoLockSet"))
    XCTAssertFalse(IOSSecurityLogSource.methods.contains("autoLockRead"))
    let codec = FlutterStandardMessageCodec.sharedInstance()
    func event(_ arguments: Any?, _ response: Any?, previous: Int? = 30,
               eligible: Bool = true) -> IOSSecurityEventKind? {
      IOSSecurityLogSource.event(method: "autoLockSet",
        arguments: codec.decode(codec.encode(arguments)), response: codec.decode(codec.encode(response)),
        eligibleAtStart: eligible, previousDelaySeconds: previous)
    }
    for previous in [0, 30, 60] { for next in [0, 30, 60] {
      let packet: [String: Any] = ["version": 1, "delaySeconds": next]
      XCTAssertEqual(event(packet, packet, previous: previous), previous == next ? nil : .settings)
      XCTAssertNil(event(packet, packet, previous: previous, eligible: false))
    } }
    let packet: [String: Any] = ["version": 1, "delaySeconds": 60]
    XCTAssertNil(event(packet, packet, previous: nil))
    XCTAssertNil(event(packet, packet, previous: 45))
    let invalid: [Any?] = [nil, [:] as [String: Any],
      ["version": 1, "delaySeconds": 60, "extra": 0],
      ["version": 2, "delaySeconds": 60], ["version": true, "delaySeconds": 60],
      ["version": 1.0, "delaySeconds": 60], ["version": 1, "delaySeconds": true],
      ["version": 1, "delaySeconds": 60.0], ["version": 1, "delaySeconds": 45],
      ["code": "auto_lock_unavailable"]]
    for value in invalid {
      XCTAssertNil(event(value, packet)); XCTAssertNil(event(packet, value))
    }
    XCTAssertNil(event(packet, ["version": 1, "delaySeconds": 0]))
    XCTAssertEqual(IOSSecurityLogSource.completionSession(
      method: "autoLockSet", initial: session, response: packet), session)
    XCTAssertNil(IOSSecurityLogSource.completionSession(
      method: "autoLockSet", initial: nil, response: packet))
  }
  func testPasscodeChangeAcceptsOnlyItsExactSuccessor() {
    let first = "0100000000000000", next = "0200000000000000"
    XCTAssertEqual(IOSSecurityLogSource.completionSession(method: "launchVaultPasscodeChange", initial: first, response: nil), next)
    XCTAssertEqual(IOSSecurityLogSource.completionSession(method: "finishSharedSpend", initial: first, response: nil), first)
    XCTAssertNil(IOSSecurityLogSource.completionSession(method: "launchVaultPasscodeChange", initial: "ffffffffffffffff", response: nil))
    XCTAssertNil(IOSSecurityLogSource.completionSession(method: "launchVaultPasscodeChange", initial: nil, response: nil))
  }
  func testWorkerAdmissionUsesNativeSelectionWithoutMainThreadCoordinatorAccess() {
    let done = expectation(description: "native-only worker admission")
    DispatchQueue(label: "security-log-test").async {
      XCTAssertFalse(Thread.isMainThread)
      XCTAssertFalse(IOSWalletSecurityLog.isCurrent(session: self.session, walletID: Data(repeating: 0, count: 16)))
      done.fulfill()
    }
    wait(for: [done], timeout: 2)
  }
  func testSignalChannelAcceptsOnlyNetworkAndIgnoredWarnings() {
    let read: [String: Any] = ["version": 1, "session": "0100000000000000"]
    XCTAssertNotNil(IOSSecurityLogSource.request(read, signal: false))
    for kind in 0...9 {
      var signal = read; signal["kind"] = kind
      XCTAssertEqual(IOSSecurityLogSource.request(signal, signal: true) != nil, (4...5).contains(kind))
      for extra in ["timestamp", "day", "walletID"] {
        signal[extra] = 1; XCTAssertNil(IOSSecurityLogSource.request(signal, signal: true)); signal.removeValue(forKey: extra)
      }
    }
    var invalid = read; invalid["version"] = true
    XCTAssertNil(IOSSecurityLogSource.request(invalid, signal: false))
  }
}

private final class SyntheticPresentationSource: IOSWalletPresentationSource {
  var reads = 0
  var lookups = 0
  var generation: UInt64?
  var requested: String?

  func selectedPresentation() throws -> IOSWalletPresentation {
    reads += 1
    var bytes = [UInt8](repeating: 0, count: 149)
    bytes[131] = 1
    bytes[141..<149] = [1, 2, 3, 4, 5, 6, 7, 8]
    return try bytes.withUnsafeBufferPointer(IOSWalletPresentation.init)
  }

  func selectedDisplayIdentity(session: IOSWalletSelectionSession, generation: UInt64) throws
    -> (shortId: String, avatar: Int, name: String) {
    lookups += 1
    requested = session.wire
    self.generation = generation
    return ("ABCD 1234", 3, "Sample")
  }

  func selectedWalletSummary(session: IOSWalletSelectionSession) throws -> (number: Int, count: Int) {
    lookups += 1
    requested = session.wire
    return (2, 4)
  }

  func selectionSession() throws -> IOSWalletSelectionSession {
    try IOSWalletSelectionSession(Data([8, 7, 6, 5, 4, 3, 2, 1]))
  }
}

final class WalletPresentationChannelTests: XCTestCase {
  private let source = SyntheticPresentationSource()
  private let session = "0807060504030201"
  private var replies = [Any]()
  private var submitted: (String?, UInt8?, String)?
  private var complete: ((Result<IOSWalletPresentation, IOSVaultFailure>) -> Void)?

  private func send(_ name: String, _ arguments: [String: Any], active: Bool = true,
                    kind: IOSAvatarContext.Kind? = .base) throws {
    let method = try XCTUnwrap(IOSWalletPresentationMethod(rawValue: name))
    let lifecycle = IOSLifecycleGate()
    lifecycle.didBecomeActive()
    let foreground = try XCTUnwrap(lifecycle.ticketIfActive())
    let codec = FlutterStandardMessageCodec.sharedInstance()
    method.handle(codec.decode(codec.encode(arguments)), store: source, active: { active }, context: {
      kind.map { IOSAvatarContext(network: .mainnet, networkEpoch: 1, kind: $0,
        foreground: foreground, admission: IOSRustAdmission().ticket(), session: nil) }
    }, update: { name, avatar, expected, done in
      self.submitted = (name, avatar, expected.wire)
      self.complete = done
    }, result: { [weak self] in self?.replies.append($0 ?? NSNull()) })
  }

  func testHiddenReadsAndAvatarWriteDoNotAccessBase() throws {
    try send("vaultPresentationRead", ["version": 2], kind: .hidden)
    try send("vaultAvatarRead", ["version": 2], kind: .hidden)
    try send("vaultAvatarWrite", ["version": 2, "avatar": "02", "session": session], kind: .hidden)
    XCTAssertEqual(replies.count, 3)
    for (value, field) in zip(replies, ["accountName", "avatar"]) {
      let response = try XCTUnwrap(value as? [String: Any])
      XCTAssertTrue(response[field] is NSNull)
      XCTAssertTrue(response["session"] is NSNull)
      XCTAssertEqual(response["network"] as? Int, 0)
    }
    XCTAssertEqual((replies.last as? FlutterError)?.code, "vault_unavailable")
    XCTAssertEqual(source.reads, 0)
    XCTAssertNil(complete)
  }

  func testBaseDefaultsKeepTheirSessionAndUnavailableContextFails() throws {
    for method in ["vaultPresentationRead", "vaultAvatarRead"] {
      try send(method, ["version": 2])
      let reply = try XCTUnwrap(replies.last as? [String: Any])
      XCTAssertEqual(reply["session"] as? String, "0102030405060708")
      XCTAssertTrue(reply[method == "vaultAvatarRead" ? "avatar" : "accountName"] is NSNull)
      try send(method, ["version": 2], kind: nil)
      XCTAssertEqual((replies.last as? FlutterError)?.code, "vault_unavailable")
    }
    XCTAssertEqual(source.reads, 2)
  }

  func testDisplayAndSummaryRequireActiveContextAndExactSession() throws {
    let display: [String: Any] = ["version": 2, "session": session, "viewingGeneration": "42"]
    let summary: [String: Any] = ["version": 2, "session": session]
    try send("selectedWalletDisplayIdentity", display, active: false)
    try send("selectedWalletSummary", summary, active: false)
    XCTAssertEqual(replies.compactMap { ($0 as? FlutterError)?.code }, ["vault_inactive", "vault_inactive"])
    XCTAssertEqual(source.lookups, 0)
    try send("selectedWalletDisplayIdentity", display)
    XCTAssertEqual(source.generation, 42)
    XCTAssertEqual(source.requested, session)
    XCTAssertEqual((replies.last as? [String: Any])?["name"] as? String, "Sample")
    try send("selectedWalletSummary", summary)
    XCTAssertEqual((replies.last as? [String: Any])?["count"] as? Int, 4)
    XCTAssertEqual(source.lookups, 2)
  }

  func testSelectionVersionAndUnclaimedMethods() throws {
    XCTAssertNil(IOSWalletPresentationMethod(rawValue: "beginQrPresentation"))
    try send("walletSelectionSession", ["version": 2])
    XCTAssertEqual((replies.last as? FlutterError)?.code, "invalid_argument")
    try send("walletSelectionSession", ["version": 1])
    XCTAssertEqual((replies.last as? [String: Any])?["session"] as? String, session)
  }

  func testProfileWaitsForStoredValuesAndPreservesCombinedAvatarEncoding() throws {
    try send("vaultPresentationWrite", ["version": 2, "name": "Sample", "avatar": "03", "session": session])
    XCTAssertEqual(submitted?.0, "Sample")
    XCTAssertEqual(submitted?.1, 3)
    XCTAssertEqual(submitted?.2, session)
    XCTAssertTrue(replies.isEmpty)
    let done = try XCTUnwrap(complete)
    done(.success(try source.selectedPresentation()))
    let reply = try XCTUnwrap(replies.last as? [String: Any])
    XCTAssertEqual(reply["avatar"] as? String, "00")
    XCTAssertTrue(reply["accountName"] is NSNull)
    XCTAssertEqual(reply["session"] as? String, "0102030405060708")
  }

  func testAvatarOnlyAndNameOnlyKeepSeparateReplies() throws {
    try send("vaultAvatarWrite", ["version": 2, "avatar": "04", "session": session])
    XCTAssertNil(submitted?.0)
    XCTAssertEqual(submitted?.1, 4)
    let saved = try source.selectedPresentation()
    try XCTUnwrap(complete)(.success(saved))
    let avatar = try XCTUnwrap(replies.last as? [String: Any])
    XCTAssertTrue(avatar["avatar"] is NSNull)
    XCTAssertNil(avatar["accountName"])
    try send("vaultPresentationWrite", ["version": 2, "name": "Edited", "session": session])
    XCTAssertNil(submitted?.1)
    try XCTUnwrap(complete)(.success(saved))
    let profile = try XCTUnwrap(replies.last as? [String: Any])
    XCTAssertNil(profile["avatar"])
    XCTAssertTrue(profile["accountName"] is NSNull)
  }
}
