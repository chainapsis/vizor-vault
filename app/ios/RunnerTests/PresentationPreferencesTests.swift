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

private struct PresentationPreferencesEmptyExpectations: IOSVaultExpectations {
  func read() throws -> Bool { false }
  func commitNew() throws { throw IOSVaultFailure.storage }
  func removeVerified() throws { throw IOSVaultFailure.missing }
  func prepareRemoval() throws -> IOSPreparedVaultExpectationRemoval {
    throw IOSVaultFailure.missing
  }
  func readPendingCreation() throws -> IOSVaultPendingCreation? { nil }
  func prepareCreation(_ network: IOSVaultNetwork) throws -> IOSVaultPendingCreation {
    throw IOSVaultFailure.storage
  }
  func authorizeCreation(_ prepared: IOSVaultPendingCreation) throws -> IOSVaultPendingCreation {
    throw IOSVaultFailure.storage
  }
  func deleteCreation(_ value: IOSVaultPendingCreation) throws {
    throw IOSVaultFailure.storage
  }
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
    let vault = IOSVaultCoordinator(
      testKeychain: PresentationPreferencesEmptyKeychain(),
      testExpectations: PresentationPreferencesEmptyExpectations(),
      admission: admission
    )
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

  func testSetupMonthIsLocalCanonicalAndRejectsInvalidValues() {
    let timeZone = TimeZone(secondsFromGMT: 9 * 3600)!
    let date = Date(timeIntervalSince1970: 1_767_197_400)
    XCTAssertEqual(IOSVaultSetupMonth.local(date: date, timeZone: timeZone), "2026-01")
    XCTAssertTrue(IOSVaultSetupMonth.isCanonical("2026-01"))
    XCTAssertFalse(IOSVaultSetupMonth.isCanonical("2026-13"))
    XCTAssertFalse(IOSVaultSetupMonth.isCanonical("＋026-01"))
  }

  func testCombinedProfileWriteKeepsExactSessionAndRejectsMalformedFields() {
    let request: [String: Any] = [
      "version": 2, "name": "Local", "session": "0807060504030201", "avatar": "02",
    ]
    let codec = FlutterStandardMessageCodec.sharedInstance()
    let parsed = IOSPresentationRequest.selectedWrite(codec.decode(codec.encode(request)))
    XCTAssertEqual(parsed?.0, "Local")
    XCTAssertEqual(parsed?.1.wire, "0807060504030201")
    XCTAssertEqual(parsed?.2?.rawValue, "02")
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
    XCTAssertTrue(try controller.begin(id: first, boostBrightness: true) { $0 == first })
    XCTAssertTrue(try controller.begin(id: first, boostBrightness: false) { $0 == first })
    XCTAssertEqual(effects.begins, 1)
    XCTAssertFalse(try controller.begin(id: second, boostBrightness: true) { _ in true })
    XCTAssertFalse(controller.end(id: second)); XCTAssertEqual(effects.ends, 0)
    XCTAssertTrue(controller.end(id: first)); XCTAssertEqual(effects.ends, 1)
    XCTAssertTrue(try controller.begin(id: second, boostBrightness: false) { _ in true })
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
}

/// Drives the shared Rust owner. Each test starts and ends in the foreground,
/// because every bridge in this process reports to the same owner.
private final class AutoLockHarness {
  var clock: UInt64 = 100_000
  var protectedData = true
  var locks = 0
  var retirements = 0
  var callbacks: [() -> Void] = []
  lazy var owner = IOSAutoLockController(now: { [unowned self] in clock },
    protectedDataAvailable: { [unowned self] in protectedData },
    schedule: { [unowned self] _, callback in callbacks.append(callback); return {} },
    requestLock: { [unowned self] in locks += 1 })
  @discardableResult func background(_ seconds: Int?) -> Bool {
    owner.didEnterBackground(delaySeconds: seconds) { self.retirements += 1 }
  }
  static func foreground() {
    _ = vault_auto_lock_event(UInt32(VAULT_AUTO_LOCK_ACTIVE), 0, 1, 0, 0)
  }
}

final class AutoLockTests: XCTestCase {
  override func setUp() { super.setUp(); AutoLockHarness.foreground() }
  override func tearDown() { AutoLockHarness.foreground(); super.tearDown() }

  func testCapturedPoliciesBoundaryAndDuplicateCallbacks() {
    for delay in [0, 30, 60] {
      AutoLockHarness.foreground()
      let h = AutoLockHarness()
      XCTAssertTrue(h.background(delay))
      XCTAssertFalse(h.background(60))
      XCTAssertEqual(h.retirements, 1)
      if delay > 0 {
        h.clock = 100_000 + UInt64(delay) * 1_000 - 1
        h.callbacks.last?()
        XCTAssertEqual(h.locks, 0)
        h.clock = 100_000 + UInt64(delay) * 1_000
        XCTAssertFalse(h.owner.admitsProtectedWork())
      }
      XCTAssertEqual(h.locks, 1)
      XCTAssertTrue(h.owner.requiresCover)
      h.callbacks.forEach { $0() }
      XCTAssertEqual(h.locks, 1)
      h.owner.didLock()
      h.owner.didBecomeActive()
      XCTAssertTrue(h.owner.admitsProtectedWork())
    }
  }

  func testQuickReturnCancelsOnlyDeadlineAndKeepsInputRetired() {
    let h = AutoLockHarness()
    h.background(30)
    let stale = h.callbacks[0]
    h.clock = 129_999
    h.owner.didBecomeActive()
    XCTAssertTrue(h.owner.admitsProtectedWork())
    XCTAssertEqual(h.retirements, 1)
    h.clock = 1_000_000
    stale()
    XCTAssertEqual(h.locks, 0)
    XCTAssertTrue(h.owner.admitsProtectedWork())
  }

  func testSleepJumpOnResumeFencesRealLifecycleAdmissionUntilDrain() throws {
    let h = AutoLockHarness()
    let gate = IOSLifecycleGate(admission: { h.owner.admitsProtectedWork() })
    gate.didBecomeActive()
    let old = try XCTUnwrap(gate.ticketIfActive())
    gate.didBecomeInactive()
    h.owner.didResignActive()
    h.background(60)
    h.clock = 10_000_000
    h.owner.didBecomeActive()
    gate.didBecomeActive()
    XCTAssertNil(gate.ticketIfActive())
    XCTAssertTrue(gate.foregroundActive, "Public cleanup keeps OS truth while protected work is fenced")
    XCTAssertFalse(gate.isCurrent(old))
    XCTAssertEqual(h.locks, 1)
    h.owner.didLock()
    XCTAssertNotNil(gate.ticketIfActive())
    XCTAssertFalse(gate.isCurrent(old))
  }

  func testTemporaryInactiveDoesNotStartGrace() throws {
    let h = AutoLockHarness()
    let gate = IOSLifecycleGate(admission: { h.owner.admitsProtectedWork() })
    gate.didBecomeActive()
    let old = try XCTUnwrap(gate.ticketIfActive())
    gate.didBecomeInactive()
    h.owner.didResignActive()
    h.clock += 3_600_000
    h.owner.didBecomeActive()
    gate.didBecomeActive()
    XCTAssertNotNil(gate.ticketIfActive())
    XCTAssertFalse(gate.isCurrent(old))
    XCTAssertEqual(h.locks, 0)
    XCTAssertTrue(h.callbacks.isEmpty)
  }

  func testDeviceLockOverridesGraceAndCannotReleaseAdmissionBeforeDrain() {
    let h = AutoLockHarness()
    h.background(60)
    h.clock += 1_000
    h.protectedData = false
    XCTAssertFalse(h.owner.admitsProtectedWork())
    XCTAssertEqual(h.locks, 1)
    h.owner.lockImmediately()
    XCTAssertEqual(h.locks, 1)
    h.protectedData = true
    h.owner.didBecomeActive()
    XCTAssertFalse(h.owner.admitsProtectedWork())
    h.owner.didLock()
    XCTAssertTrue(h.owner.admitsProtectedWork())
  }

  func testProtectedDataRemainsClosedAfterLockCompletesUntilAvailable() {
    let h = AutoLockHarness()
    h.owner.lockImmediately()
    h.protectedData = false
    h.owner.didLock()
    XCTAssertFalse(h.owner.admitsProtectedWork())
    XCTAssertTrue(h.owner.requiresCover)
    XCTAssertEqual(h.locks, 1)
    h.protectedData = true
    XCTAssertTrue(h.owner.admitsProtectedWork())
    h.owner.lockImmediately()
    XCTAssertEqual(h.locks, 2)
  }

  func testStaleTimerCannotLockReplacementForegroundOrBackgroundEpoch() {
    let h = AutoLockHarness()
    h.background(30)
    let old = h.callbacks[0]
    h.clock = 110_000; h.owner.didBecomeActive()
    h.clock = 120_000; h.background(60)
    h.clock = 130_000; old()
    XCTAssertEqual(h.locks, 0)
    XCTAssertEqual(h.callbacks.count, 2, "A stale callback cannot schedule another timer")
    h.clock = 180_000; h.callbacks.last?()
    XCTAssertEqual(h.locks, 1)
  }

  func testImmediateLockInvalidatesGraceAndUnreadableOrOverflowingInputFailsClosed() {
    let h = AutoLockHarness()
    h.background(60)
    let old = h.callbacks[0]
    h.owner.lockImmediately()
    h.clock = 1_000_000; old()
    XCTAssertEqual(h.locks, 1)
    XCTAssertTrue(h.owner.requiresCover)
    let failClosed: [(UInt64, Int?)] = [(100_000, nil), (.max - 1, 30)]
    for (clock, delay) in failClosed {
      AutoLockHarness.foreground()
      let invalid = AutoLockHarness()
      invalid.clock = clock
      XCTAssertTrue(invalid.background(delay))
      XCTAssertEqual(invalid.locks, 1)
      XCTAssertEqual(invalid.retirements, 1)
      XCTAssertTrue(invalid.callbacks.isEmpty)
    }
  }

  func testFreshProcessDoesNotRestoreAnyDeadlineOrUnlockedSession() {
    let fresh = AutoLockHarness()
    fresh.clock = 1_000_000
    fresh.owner.didBecomeActive()
    XCTAssertEqual(fresh.locks, 0)
    XCTAssertTrue(fresh.callbacks.isEmpty)
    XCTAssertTrue(fresh.owner.admitsProtectedWork())
    // The owner never contains a selected session; Rust still starts locked.
  }

  func testStoreDefaultsAndExactPolicyReadbackWithoutBackups() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: path) }
    let store = IOSVaultPresentationStore(directory: path)
    XCTAssertEqual(try store.readAutoLockDelay(), 30)
    for value in [0, 30, 60] {
      try store.writeAutoLockDelay(value)
      XCTAssertEqual(try IOSVaultPresentationStore(directory: path).readAutoLockDelay(), value)
    }
    XCTAssertTrue(try path.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    let file = path.appendingPathComponent("auto-lock.v1")
    XCTAssertTrue(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    XCTAssertThrowsError(try store.writeAutoLockDelay(45))
    XCTAssertEqual(try store.readAutoLockDelay(), 60)
    for bad in [Data(), Data([1]), Data([2, 30]), Data([1, 45]), Data([1, 30, 0])] {
      try bad.write(to: file)
      XCTAssertThrowsError(try store.readAutoLockDelay())
    }
  }

  func testStoreRejectsSymlinkAndUnavailableDirectory() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: path) }
    let store = IOSVaultPresentationStore(directory: path)
    try store.writeAutoLockDelay(30)
    let file = path.appendingPathComponent("auto-lock.v1")
    try FileManager.default.moveItem(at: file, to: path.appendingPathComponent("target"))
    try FileManager.default.createSymbolicLink(atPath: file.path, withDestinationPath: path.appendingPathComponent("target").path)
    XCTAssertThrowsError(try store.readAutoLockDelay())
    let invalid = IOSVaultPresentationStore(directory: file)
    XCTAssertThrowsError(try invalid.readAutoLockDelay())
    XCTAssertThrowsError(try invalid.writeAutoLockDelay(60))
  }

  func testStrictSchemaRejectsBooleanFloatExtraAndUnsupportedValues() {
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

  func testNativeChannelPersistsReadbackAndRejectsExpandedPackets() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: path) }
    try onMain {
      let admission = IOSRustAdmission()
      let vault = IOSVaultCoordinator(testKeychain: PresentationPreferencesEmptyKeychain(),
        testExpectations: PresentationPreferencesEmptyExpectations(), admission: admission)
      let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: vault, admission: admission)
      bridge.testAutoLockStore = IOSVaultPresentationStore(directory: path)
      bridge.testProtectedDataAvailable = { true }
      bridge.testMultiWalletBackgroundLock = {}
      let messenger = PresentationPreferencesTestMessenger()
      bridge.configure(messenger: messenger, presenter: { nil })
      bridge.didBecomeActive()
      let codec = FlutterStandardMethodCodec.sharedInstance()
      func call(_ method: String, _ arguments: [String: Any]) throws -> Any? {
        codec.decodeEnvelope(try XCTUnwrap(messenger.call(method, arguments: arguments)))
      }
      let initial = try XCTUnwrap(try call("autoLockRead", ["version": 1]) as? [String: Any])
      XCTAssertEqual(Set(initial.keys), ["version", "delaySeconds"])
      XCTAssertEqual(initial["delaySeconds"] as? Int, 30)
      XCTAssertEqual(bridge.securityLogAutoLockDelay(), 30)
      for value in [0, 30, 60] {
        let result = try XCTUnwrap(try call("autoLockSet", ["version": 1, "delaySeconds": value]) as? [String: Any])
        XCTAssertEqual(Set(result.keys), ["version", "delaySeconds"])
        XCTAssertEqual(result["delaySeconds"] as? Int, value)
        XCTAssertEqual(try bridge.testAutoLockStore?.readAutoLockDelay(), value)
        XCTAssertEqual(bridge.securityLogAutoLockDelay(), value)
      }
      for arguments: [String: Any] in [
        ["version": 1, "delaySeconds": true], ["version": 1, "delaySeconds": 30.0],
        ["version": 1, "delaySeconds": 30, "extra": 0], ["version": 1, "delaySeconds": 45],
      ] {
        XCTAssertEqual((try call("autoLockSet", arguments) as? FlutterError)?.code, "invalid_argument")
      }
      XCTAssertEqual((try call("autoLockRead", ["version": 1, "extra": 0]) as? FlutterError)?.code, "invalid_argument")
      XCTAssertEqual(try bridge.testAutoLockStore?.readAutoLockDelay(), 60)
      try Data([1, 45]).write(to: path.appendingPathComponent("auto-lock.v1"))
      XCTAssertEqual((try call("autoLockRead", ["version": 1]) as? FlutterError)?.code, "auto_lock_unavailable")
      XCTAssertTrue(bridge.requiresPrivacyCover, "Read failure fences admission before replying")
    }
  }

  func testNativeChannelWriteFailureEnforcesImmediateLock() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data([1]).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    try onMain {
      let admission = IOSRustAdmission()
      let vault = IOSVaultCoordinator(testKeychain: PresentationPreferencesEmptyKeychain(),
        testExpectations: PresentationPreferencesEmptyExpectations(), admission: admission)
      let bridge = NativeBridge(testPrivateWorkEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, testVault: vault, admission: admission)
      bridge.testAutoLockStore = IOSVaultPresentationStore(directory: file)
      bridge.testProtectedDataAvailable = { true }
      bridge.testMultiWalletBackgroundLock = {}
      let messenger = PresentationPreferencesTestMessenger()
      bridge.configure(messenger: messenger, presenter: { nil })
      bridge.didBecomeActive()
      let bytes = try XCTUnwrap(messenger.call("autoLockSet", arguments: ["version": 1, "delaySeconds": 60]))
      let error = FlutterStandardMethodCodec.sharedInstance().decodeEnvelope(bytes) as? FlutterError
      XCTAssertEqual(error?.code, "auto_lock_unavailable")
      XCTAssertTrue(bridge.requiresPrivacyCover)
    }
  }

  func testNativeBackgroundRetiresCredentialWorkDuringGraceWithoutSelectionLock() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: path) }
    let cancelled = expectation(description: "Unfinished credential operation retired immediately")
    let selectionLock = expectation(description: "Grace must retain selected session")
    selectionLock.isInverted = true
    let admission = IOSRustAdmission()
    let vault = IOSVaultCoordinator(testKeychain: PresentationPreferencesEmptyKeychain(),
      testExpectations: PresentationPreferencesEmptyExpectations(), admission: admission)
    let effects = IOSPrivateWorkEffects { IOSRustPrivateWork(kind: $0) }
    let bridge = NativeBridge(testPrivateWorkEffects: effects, testVault: vault, admission: admission)
    try onMain {
      let store = IOSVaultPresentationStore(directory: path)
      try store.writeAutoLockDelay(30)
      bridge.testAutoLockStore = store
      bridge.testProtectedDataAvailable = { true }
      bridge.testAllScenesBackground = { true }
      bridge.testMultiWalletBackgroundLock = { selectionLock.fulfill() }
      bridge.didBecomeActive()
      let flow = IOSWalletPasscodeChangeFlow(worker: DispatchQueue(label: "auto-lock-test"),
        presenter: { _ in },
        oldAttempt: { _, _, _ in XCTFail("Background cannot verify a credential"); throw IOSVaultFailure.storage },
        newAttempt: { _, _, _ in XCTFail("Background cannot commit a credential"); throw IOSVaultFailure.storage },
        release: { _ in })
      let root = try vault.storageGate.reserveOwner()
      XCTAssertNotNil(effects.bind(VAULT_WORK_CREDENTIAL, root: root,
        protect: { XCTFail("Exact cancellation must drain cleanly") }, retire: { _ in flow.cancel() }))
      flow.start { result in
        root.close()
        if case .failure(.cancelled) = result { cancelled.fulfill() }
        else { XCTFail("Expected exact credential cancellation") }
      }
      bridge.testInstallWalletPasscodeChange(flow, requestId: "public-auto-lock-test")
      bridge.didEnterBackground()
      bridge.didEnterBackground()
    }
    wait(for: [cancelled], timeout: 2)
    wait(for: [selectionLock], timeout: 0.05)
    onMain { bridge.didBecomeActive() }
  }

  private func onMain<T>(_ body: () throws -> T) rethrows -> T {
    if Thread.isMainThread { return try body() }
    return try DispatchQueue.main.sync(execute: body)
  }
}

private final class FakeEffects: IOSQrPresentationEffects {
  struct Snapshot {}
  var begins = 0, ends = 0
  func begin(id: String, boostBrightness: Bool) throws -> Snapshot { begins += 1; return Snapshot() }
  func end(_ snapshot: Snapshot) { ends += 1 }
}

private final class OneTimeAddressVerificationTestStore: IOSExperimentalPreferenceStoring {
  var enabled = false
  var readFails = false
  var failingWrites = 0
  var pending = false
  var writes: [Bool] = []
  func readExperimental(_ preference: IOSExperimentalPreference) throws -> Bool {
    if readFails || pending { throw IOSPresentationFailure.storage }
    return enabled
  }
  func beginExperimentalMutation(_ preference: IOSExperimentalPreference) throws { pending = true }
  func commitExperimentalMutation(_ preference: IOSExperimentalPreference) throws -> IOSExperimentalCommitDurability {
    pending = false; return .confirmed
  }
  func writeExperimental(_ preference: IOSExperimentalPreference, enabled value: Bool) throws {
    guard pending else { throw IOSPresentationFailure.storage }
    writes.append(value)
    enabled = value
    if failingWrites > 0 {
      failingWrites -= 1
      throw IOSPresentationFailure.storage
    }
    readFails = false
  }
}

final class OneTimeAddressVerificationPreferenceTests: XCTestCase {
  private func persist(_ enabled: Bool, in store: IOSVaultPresentationStore) throws {
    try store.beginExperimentalMutation(.oneTimeAddressVerification)
    try store.writeExperimental(.oneTimeAddressVerification, enabled: enabled)
    _ = try store.commitExperimentalMutation(.oneTimeAddressVerification)
  }

  func testMissingIsOffAndExplicitOnPersistsAcrossColdBootstrap() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = IOSVaultPresentationStore(directory: root)
    XCTAssertFalse(try store.readExperimental(.oneTimeAddressVerification))
    var policy = false
    var publications: [Bool] = []
    let settings = IOSExperimentalSettings(store: store, preference: .oneTimeAddressVerification) {
      publications.append($0); policy = $0; return 0
    }
    XCTAssertEqual(try settings.read().get(), false)
    XCTAssertEqual(try settings.read().get(), false)
    XCTAssertEqual(publications, [false], "A cached read must not mutate an admitted operation")
    XCTAssertEqual(try settings.set(true).get(), true)
    XCTAssertTrue(policy)
    XCTAssertTrue(try IOSVaultPresentationStore(directory: root).readExperimental(.oneTimeAddressVerification))
    policy = false
    let cold = IOSExperimentalSettings(store: store, preference: .oneTimeAddressVerification) { policy = $0; return 0 }
    XCTAssertTrue(try cold.read().get())
    XCTAssertTrue(policy)
    XCTAssertFalse(try cold.set(false).get())
    XCTAssertFalse(policy)
    XCTAssertFalse(try IOSVaultPresentationStore(directory: root).readExperimental(.oneTimeAddressVerification))
  }

  func testMalformedRecordsAreOffWithSettingFaultAndExplicitSaveCanRepair() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = IOSVaultPresentationStore(directory: root)
    try persist(false, in: store)
    let path = root.appendingPathComponent("one-time-address-verification.v1")
    for bytes in [Data(), Data([1]), Data([1, 2]), Data([2, 1]), Data([1, 1, 0])] {
      try bytes.write(to: path)
      var policy = false
      let settings = IOSExperimentalSettings(store: store, preference: .oneTimeAddressVerification) { policy = $0; return 0 }
      XCTAssertThrowsError(try settings.read().get())
      XCTAssertFalse(policy)
      XCTAssertTrue(try settings.set(true).get())
      XCTAssertTrue(policy)
    }
  }

  func testPreferenceRejectsSymlinksNonRegularAndRelaxedPermissions() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = IOSVaultPresentationStore(directory: root)
    try persist(true, in: store)
    let path = root.appendingPathComponent("one-time-address-verification.v1")
    XCTAssertEqual(chmod(path.path, 0o644), 0)
    XCTAssertThrowsError(try store.readExperimental(.oneTimeAddressVerification))
    try FileManager.default.removeItem(at: path)
    try FileManager.default.createSymbolicLink(at: path, withDestinationURL: root.appendingPathComponent("absent"))
    XCTAssertThrowsError(try store.readExperimental(.oneTimeAddressVerification))
    try FileManager.default.removeItem(at: path)
    try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
    XCTAssertThrowsError(try store.readExperimental(.oneTimeAddressVerification))
    let link = root.appendingPathExtension("link")
    defer { try? FileManager.default.removeItem(at: link) }
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
    XCTAssertThrowsError(try IOSVaultPresentationStore(directory: link).readExperimental(.oneTimeAddressVerification))
  }

  func testRejectedBusyMutationPreservesAcknowledgedOnAndDoesNotWrite() throws {
    let store = OneTimeAddressVerificationTestStore()
    store.enabled = true
    var busy = false
    var policy = false
    let settings = IOSExperimentalSettings(store: store, preference: .oneTimeAddressVerification) {
      if busy { return 4 }
      policy = $0; return 0
    }
    XCTAssertTrue(try settings.read().get())
    busy = true
    XCTAssertEqual(settings.set(false), .failure(.busy))
    XCTAssertTrue(try settings.read().get())
    XCTAssertTrue(policy)
    XCTAssertTrue(store.writes.isEmpty)
  }

  func testAdmittedOffSaveFailureStaysOffAndDoesNotReactivateFromCachedRead() throws {
    let store = OneTimeAddressVerificationTestStore()
    store.enabled = true
    var policy = false
    let settings = IOSExperimentalSettings(store: store, preference: .oneTimeAddressVerification) { policy = $0; return 0 }
    XCTAssertTrue(try settings.read().get())
    store.failingWrites = 1
    XCTAssertEqual(settings.set(false), .failure(.unavailable))
    XCTAssertFalse(policy)
    XCTAssertEqual(store.writes, [false])
    XCTAssertTrue(store.pending, "A failed value write must keep durable mutation evidence")
    XCTAssertEqual(settings.read(), .failure(.unavailable))
    XCTAssertFalse(policy)
    XCTAssertTrue(try settings.set(true).get(), "A deliberate successful setting write clears the scoped fault")
  }

  func testFailedOnPublicationKeepsPendingAndNativeOff() throws {
    let store = OneTimeAddressVerificationTestStore()
    var policy = false
    let settings = IOSExperimentalSettings(store: store, preference: .oneTimeAddressVerification) {
      if $0 { return 9 }
      policy = false; return 0
    }
    XCTAssertFalse(try settings.read().get())
    XCTAssertEqual(settings.set(true), .failure(.unavailable))
    XCTAssertFalse(policy)
    XCTAssertTrue(store.enabled, "The renamed ON value is not authority while PENDING exists")
    XCTAssertTrue(store.pending)
    XCTAssertThrowsError(try store.readExperimental(.oneTimeAddressVerification))
    XCTAssertEqual(store.writes, [true])
    XCTAssertEqual(settings.read(), .failure(.unavailable))
  }

  func testUnreadableBootstrapAndUncertainWriteAreSettingFaultsWithNativeOff() throws {
    let store = OneTimeAddressVerificationTestStore()
    store.readFails = true
    var policy = false
    let settings = IOSExperimentalSettings(store: store, preference: .oneTimeAddressVerification) { policy = $0; return 0 }
    XCTAssertEqual(settings.read(), .failure(.unavailable))
    XCTAssertFalse(policy)
    store.failingWrites = 2
    XCTAssertEqual(settings.set(true), .failure(.unavailable))
    XCTAssertFalse(policy)
    XCTAssertEqual(settings.read(), .failure(.unavailable))
  }

  func testBusyPolicyAdmissionDoesNotInvalidateExistingWorkTicket() throws {
    let admission = IOSRustAdmission()
    let ticket = admission.ticket()
    let store = OneTimeAddressVerificationTestStore()
    store.enabled = true
    var busy = false
    let settings = IOSExperimentalSettings(store: store, preference: .oneTimeAddressVerification) { _ in busy ? 4 : 0 }
    XCTAssertTrue(try admission.withPolicyBarrier { settings.read() }.get())
    busy = true
    XCTAssertEqual(admission.withPolicyBarrier { settings.set(false) }, .failure(.busy))
    XCTAssertTrue(admission.isCurrent(ticket))
    XCTAssertTrue(store.writes.isEmpty)
  }

  func testRefusedBootstrapPublicationIsRetriedOnTheNextCall() throws {
    for stored in [false, true] {
      let store = OneTimeAddressVerificationTestStore()
      store.enabled = stored
      var policy: Bool?
      var refusals = 1
      let settings = IOSExperimentalSettings(store: store, preference: .oneTimeAddressVerification) {
        if refusals > 0 { refusals -= 1; return 4 }
        policy = $0; return 0
      }
      XCTAssertEqual(settings.read(), .failure(.busy))
      XCTAssertFalse(settings.isInitialized, "The bridge bootstraps again on its next call")
      XCTAssertNil(policy)
      XCTAssertEqual(try settings.read().get(), stored)
      XCTAssertTrue(settings.isInitialized)
      XCTAssertEqual(policy, stored)
    }
  }

  func testWriteDuringARefusedBootstrapIsBusyAndWritesNothing() throws {
    let store = OneTimeAddressVerificationTestStore()
    var policy: Bool?
    var refusals = 1
    let settings = IOSExperimentalSettings(store: store, preference: .oneTimeAddressVerification) {
      if refusals > 0 { refusals -= 1; return 4 }
      policy = $0; return 0
    }
    XCTAssertEqual(settings.set(true), .failure(.busy))
    XCTAssertTrue(store.writes.isEmpty)
    XCTAssertFalse(store.pending)
    XCTAssertNil(policy)
    XCTAssertFalse(settings.isInitialized)
    XCTAssertTrue(try settings.set(true).get())
    XCTAssertEqual(policy, true)
    XCTAssertEqual(store.writes, [true])
  }

  func testRefusedRevokeAfterPublishedOnIsRepublishedOffBeforeTheNextRead() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = IOSVaultPresentationStore(directory: root, experimentalFault: {
      if $0 == .beforeCommitUnlink { throw IOSPresentationFailure.storage }
    })
    var policy = false
    var publications: [Bool] = []
    var refuseNextOff = false
    let settings = IOSExperimentalSettings(store: store, preference: .oneTimeAddressVerification) {
      publications.append($0)
      if !$0 && refuseNextOff { refuseNextOff = false; return 4 }
      if $0 { refuseNextOff = true }
      policy = $0; return 0
    }
    XCTAssertFalse(try settings.read().get())
    XCTAssertEqual(settings.set(true), .failure(.unavailable))
    XCTAssertTrue(policy, "Commit failed after ON was published and the revoke was refused")
    XCTAssertFalse(settings.isInitialized, "The refused revoke is recorded for the next bootstrap")
    publications.removeAll()
    XCTAssertEqual(settings.read(), .failure(.unavailable))
    XCTAssertFalse(policy)
    XCTAssertEqual(publications, [false], "Only OFF is retried; the store is not read again")
    XCTAssertTrue(settings.isInitialized)
  }

  func testPendingAndRenamedOnStayOffAtColdStartUntilExplicitRepair() throws {
    let cuts: [IOSExperimentalStoreFaultPoint] = [
      .afterPendingRename, .afterValueRename, .beforeCommitUnlink,
    ]
    for cut in cuts {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
      var armed = true
      let store = IOSVaultPresentationStore(directory: root, experimentalFault: {
        if armed && $0 == cut { throw IOSPresentationFailure.storage }
      })
      var policy = false
      let settings = IOSExperimentalSettings(store: store, preference: .oneTimeAddressVerification) { policy = $0; return 0 }
      XCTAssertEqual(settings.set(true), .failure(.unavailable))
      XCTAssertFalse(policy)
      var coldPublications: [Bool] = []
      let cold = IOSExperimentalSettings(store: IOSVaultPresentationStore(directory: root), preference: .oneTimeAddressVerification) {
        coldPublications.append($0); return 0
      }
      XCTAssertEqual(cold.read(), .failure(.unavailable))
      XCTAssertFalse(coldPublications.contains(true))
      XCTAssertTrue(FileManager.default.fileExists(atPath:
        root.appendingPathComponent("one-time-address-verification.pending").path))
      armed = false
      XCTAssertTrue(try settings.set(true).get())
      XCTAssertTrue(policy)
      XCTAssertTrue(try IOSVaultPresentationStore(directory: root).readExperimental(.oneTimeAddressVerification))
    }
  }

  func testFailedNativeOnPublicationKeepsRenamedOnBehindPendingAtColdStart() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = IOSVaultPresentationStore(directory: root)
    let settings = IOSExperimentalSettings(store: store, preference: .oneTimeAddressVerification) { $0 ? 9 : 0 }
    XCTAssertEqual(settings.set(true), .failure(.unavailable))
    XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("one-time-address-verification.v1")), Data([1, 1]))
    let cold = IOSExperimentalSettings(store: IOSVaultPresentationStore(directory: root), preference: .oneTimeAddressVerification) {
      XCTAssertFalse($0); return 0
    }
    XCTAssertEqual(cold.read(), .failure(.unavailable))
  }

  func testSuccessfulUnlinkWithFailedDirectorySyncReportsActualCommittedOn() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = IOSVaultPresentationStore(directory: root, experimentalFault: {
      if $0 == .beforeCommitDirectorySync { throw IOSPresentationFailure.storage }
    })
    var policy = false
    let settings = IOSExperimentalSettings(store: store, preference: .oneTimeAddressVerification) { policy = $0; return 0 }
    XCTAssertTrue(try settings.set(true).get())
    XCTAssertTrue(policy)
    XCTAssertTrue(try settings.read().get())
    XCTAssertTrue(try IOSVaultPresentationStore(directory: root).readExperimental(.oneTimeAddressVerification))
    try store.beginExperimentalMutation(.oneTimeAddressVerification)
    try store.writeExperimental(.oneTimeAddressVerification, enabled: true)
    XCTAssertEqual(try store.commitExperimentalMutation(.oneTimeAddressVerification), .uncertain)
    // A reboot that restores the unlinked marker may only reduce capability.
    try store.beginExperimentalMutation(.oneTimeAddressVerification)
    let cold = IOSExperimentalSettings(store: IOSVaultPresentationStore(directory: root), preference: .oneTimeAddressVerification) {
      XCTAssertFalse($0); return 0
    }
    XCTAssertEqual(cold.read(), .failure(.unavailable))
  }

  func testValueWriteRequiresPendingAndFailedPendingWriteCannotCreateOn() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = IOSVaultPresentationStore(directory: root, experimentalFault: {
      if $0 == .beforePendingWrite { throw IOSPresentationFailure.storage }
    })
    XCTAssertThrowsError(try store.writeExperimental(.oneTimeAddressVerification, enabled: true))
    let settings = IOSExperimentalSettings(store: store, preference: .oneTimeAddressVerification) { enabled in
      XCTAssertFalse(enabled); return 0
    }
    XCTAssertEqual(settings.set(true), .failure(.unavailable))
    XCTAssertFalse(try IOSVaultPresentationStore(directory: root).readExperimental(.oneTimeAddressVerification))
    XCTAssertFalse(FileManager.default.fileExists(atPath:
      root.appendingPathComponent("one-time-address-verification.v1").path))
  }

  func testPreDurableFailureKeepsCurrentProcessOffAndPreviousAcknowledgedOnForNextBoot() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try persist(true, in: IOSVaultPresentationStore(directory: root))
    let path = root.appendingPathComponent("one-time-address-verification.v1")
    let acknowledged = try Data(contentsOf: path)
    var armed = true
    var valueWrites = 0
    let store = IOSVaultPresentationStore(directory: root, experimentalFault: {
      if $0 == .afterValueRename { valueWrites += 1 }
      if armed && $0 == .beforePendingWrite { throw IOSPresentationFailure.storage }
    })
    var policy = false
    let settings = IOSExperimentalSettings(store: store, preference: .oneTimeAddressVerification) { policy = $0; return 0 }
    XCTAssertTrue(try settings.read().get())
    XCTAssertEqual(settings.set(false), .failure(.unavailable))
    XCTAssertFalse(policy)
    XCTAssertEqual(valueWrites, 0, "No durable mutation or new enabled value was written")
    XCTAssertEqual(try Data(contentsOf: path), acknowledged)
    XCTAssertFalse(FileManager.default.fileExists(atPath:
      root.appendingPathComponent("one-time-address-verification.pending").path))
    XCTAssertEqual(settings.read(), .failure(.unavailable))
    XCTAssertFalse(policy, "A routine read must not republish the previous acknowledged ON")
    let cold = IOSExperimentalSettings(store: IOSVaultPresentationStore(directory: root), preference: .oneTimeAddressVerification) { _ in 0 }
    XCTAssertTrue(try cold.read().get(), "Pre-durable failure preserves the previously acknowledged preference")
    armed = false
    XCTAssertFalse(try settings.set(false).get(), "Only explicit retry clears this process's setting fault")
    XCTAssertFalse(policy)
  }

  func testSettingWireRequiresExactVersionIntegerAndBoolean() {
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

final class PqTransparentSigningPreferenceTests: XCTestCase {
  func testDefaultsOffAndPersistsOnlyItsOwnRecord() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = IOSVaultPresentationStore(directory: root)
    var publications: [Bool] = []
    let settings = IOSExperimentalSettings(store: store, preference: .pqTransparentSigning) {
      publications.append($0); return 0
    }
    XCTAssertFalse(try settings.read().get())
    XCTAssertTrue(try settings.set(true).get())
    XCTAssertEqual(publications, [false, false, true])
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["pq-transparent-signing.v1"])
    XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("pq-transparent-signing.v1")), Data([1, 1]))
    XCTAssertFalse(try store.readExperimental(.oneTimeAddressVerification))
  }

  func testEachPendingMarkerBlocksOnlyItsOwnSetting() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = IOSVaultPresentationStore(directory: root)
    try store.beginExperimentalMutation(.pqTransparentSigning)
    XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("pq-transparent-signing.pending")),
                   Data("VZPQPND1".utf8))
    XCTAssertThrowsError(try store.readExperimental(.pqTransparentSigning))
    XCTAssertFalse(try store.readExperimental(.oneTimeAddressVerification))
    _ = try store.commitExperimentalMutation(.pqTransparentSigning)
    try store.beginExperimentalMutation(.oneTimeAddressVerification)
    XCTAssertFalse(try store.readExperimental(.pqTransparentSigning))
    XCTAssertThrowsError(try store.readExperimental(.oneTimeAddressVerification))
  }

  func testUsesItsOwnFailureCodesAndNativeSetter() {
    XCTAssertEqual(IOSExperimentalPreference.pqTransparentSigning.unavailableCode,
                   "pq_transparent_signing_setting_unavailable")
    XCTAssertEqual(IOSVaultFailure.pqTransparentSigningDisabled.channelCode, "pq_transparent_signing_disabled")
    XCTAssertEqual(vault_pq_transparent_signing_policy_set(2), 1, "Invalid input changes nothing")
  }
}


extension PresentationPreferencesTests {
  func testQrOwnersStayAwakeWithoutAnActivityClockAndRestoreOnDismissal() {
    for owner in ["scan:request", "qr:response", "qr:account"] {
      var disabled = false
      var now: TimeInterval = 0
      let lifetime = IOSQrLifetime.untimed
      let idle = IOSIdlePreferenceController(read: { disabled }, write: { disabled = $0 })
      XCTAssertTrue(idle.begin(owner: owner)); XCTAssertTrue(disabled)
      for elapsed: TimeInterval in [121, 3600] {
        now = elapsed
        XCTAssertNil(lifetime.failure(now: now))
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

final class SecurityLogTests: XCTestCase {
  private let a = Data(repeating: 1, count: 16)
  private let b = Data(repeating: 2, count: 16)
  private let session = "0100000000000000"
  private func store(directory: URL, now: @escaping () -> Int64 = { 100 },
                     schedule: @escaping (@escaping () -> Void) throws -> Void = { $0() }) -> IOSWalletSecurityLog {
    IOSWalletSecurityLog(directory: directory, now: now, schedule: schedule, verify: { path, isDirectory in
      let attributes = try FileManager.default.attributesOfItem(atPath: path.path)
      guard (attributes[.posixPermissions] as? NSNumber)?.intValue == (isDirectory ? 0o700 : 0o600),
            try path.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true else {
        throw IOSVaultFailure.storage
      }
    }, crypt: { _, id, bytes, seal in
      let key = SymmetricKey(data: SHA256.hash(data: id))
      if seal {
        var padded = bytes; padded.append(Data(repeating: 0, count: 182 - bytes.count))
        defer { padded.resetBytes(in: 0..<padded.count) }
        return Data([1]) + (try ChaChaPoly.seal(padded, using: key)).combined
      }
      var plain = try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: bytes.dropFirst()), using: key)
      defer { plain.resetBytes(in: 0..<plain.count) }
      return Data(plain.prefix(2 + Int(plain[1]) * 9))
    })
  }
  private func directory() throws -> URL {
    let value = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: value, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: value) }
    return value
  }
  func testTwentyNewestInsertionsStayInOrderAcrossClockRollback() throws {
    let path = try directory(); var time: Int64 = 100
    let store = store(directory: path, now: { defer { time -= 1 }; return time }, schedule: { $0() })
    for _ in 0..<25 { store.record(walletID: a, kind: .signed, session: session, current: { true }) }
    var events: [IOSSecurityLogEvent] = []
    store.read(walletID: a, session: session) { events = (try? $0.get()) ?? [] }
    XCTAssertEqual(events.count, 20)
    XCTAssertEqual(events.first?.timestamp, 76)
    XCTAssertEqual(events.last?.timestamp, 95)
    XCTAssertEqual(Set(try XCTUnwrap(events.first).channelValue.keys), ["kind", "timestamp"])
    let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: path, includingPropertiesForKeys: nil).first)
    XCTAssertEqual(try Data(contentsOf: file).count, 211)
    XCTAssertEqual(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
  }
  func testVaultIsolationAndRetirementRejectQueuedWrites() throws {
    var jobs: [() -> Void] = []
    let store = store(directory: try directory(), now: { 100 }, schedule: { jobs.append($0) })
    store.record(walletID: a, kind: .created, session: session, current: { true }); jobs.removeFirst()()
    store.record(walletID: b, kind: .restored, session: session, current: { true }); jobs.removeFirst()()
    store.record(walletID: a, kind: .signed, session: session, current: { true })
    try store.retire(walletID: a); jobs.removeFirst()()
    store.record(walletID: a, kind: .settings, session: session, current: { true }); jobs.removeFirst()()
    store.read(walletID: a, session: session) { if case .success = $0 { XCTFail("Retired logs cannot be read") } }; jobs.removeFirst()()
    store.read(walletID: b, session: session) { XCTAssertEqual(try? $0.get().map(\.kind), [.restored]) }; jobs.removeFirst()()
  }
  func testRetirementClearsFinalAndTemporaryUntilExactCancellationReleasesIt() throws {
    let path = try directory(); let store = store(directory: path)
    store.record(walletID: a, kind: .created, session: session, current: { true })
    let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: path, includingPropertiesForKeys: nil).first)
    let temporary = path.appendingPathComponent(".\(file.lastPathComponent).tmp")
    try FileManager.default.copyItem(at: file, to: temporary)
    try store.retire(walletID: a)
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
    store.record(walletID: a, kind: .settings, session: session, current: { true })
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    store.releaseRetirement(walletID: a)
    store.record(walletID: a, kind: .settings, session: session, current: { true })
    store.read(walletID: a, session: session) { XCTAssertEqual(try? $0.get().map(\.kind), [.settings]) }
  }
  func testHiddenStaleAndFailedWritesDoNotAffectTheSource() throws {
    var jobs: [() -> Void] = []
    let path = try directory().appendingPathComponent("not-a-directory")
    try Data([1]).write(to: path)
    let failing = store(directory: path, now: { 100 }, schedule: { jobs.append($0) })
    failing.record(walletID: a, kind: .signed, session: session, current: { true })
    XCTAssertEqual(jobs.count, 1) // The caller returns before any disk access.
    jobs.removeFirst()()
    let safe = store(directory: try directory(), now: { 100 }, schedule: { $0() })
    for kind in IOSSecurityEventKind.allCases { safe.record(walletID: a, kind: kind, session: session, current: { false }) }
    safe.read(walletID: a, session: session) { XCTAssertEqual(try? $0.get(), []) }
  }
  func testHiddenSigningAndSettingsNeverChangeBaseCiphertext() throws {
    let path = try directory(); let store = store(directory: path)
    store.record(walletID: a, kind: .created, session: session, current: { true })
    let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: path, includingPropertiesForKeys: nil).first)
    let before = try Data(contentsOf: file)
    for method in ["finishSharedSpend", "vaultPresentationWrite", "configureVaultBiometrics"] {
      let result: [String: Any] = ["phase": "response", "status": "configured", "version": 2,
        "session": session, "outcome": "committed", "enabled": true, "retryRequired": false]
      let kind = IOSSecurityLogSource.event(method: method, arguments: ["enabled": true], response: result, eligibleAtStart: false)
      XCTAssertNil(kind) // Base may be current again by delivery; initial hidden admission still rejects it.
      if let kind { store.record(walletID: a, kind: kind, session: session, current: { true }) }
    }
    for method in ["openPassphraseWallet", "closePassphraseWallet"] {
      XCTAssertNil(IOSSecurityLogSource.event(method: method, arguments: nil, response: ["status": "completed"]))
    }
    XCTAssertEqual(try Data(contentsOf: file), before)
    XCTAssertEqual(before.count, 211)
  }
  func testSimulatorProtectionMetadataMeasurement() throws {
    let path = try directory().appendingPathComponent("protection-measurement")
    try Data([1]).write(to: path, options: [.completeFileProtection])
    let attributes = try FileManager.default.attributesOfItem(atPath: path.path)
    print("SECURITY_LOG_PROTECTION_MEASUREMENT protection=\(String(describing: attributes[.protectionKey]))")
  }
  func testCorruptDataIsNotReportedAsAnEmptyLog() throws {
    let path = try directory()
    let store = store(directory: path, now: { 100 }, schedule: { $0() })
    store.record(walletID: a, kind: .created, session: session, current: { true })
    let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: path, includingPropertiesForKeys: nil).first)
    try Data([1, 1, 127]).write(to: file)
    store.read(walletID: a, session: session) { if case .success = $0 { XCTFail("Corrupt local events must not appear empty") } }
    store.read(walletID: b, session: session) { XCTAssertEqual(try? $0.get(), []) }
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
    for method in ["vaultPresentationWrite", "vaultAvatarWrite"] {
      XCTAssertEqual(IOSSecurityLogSource.event(method: method, arguments: nil, response: ["version": 2, "session": "0100000000000000"]), .settings)
      XCTAssertNil(IOSSecurityLogSource.event(method: method, arguments: nil, response: ["code": "vault_storage"]))
    }
    XCTAssertEqual(event("configureVaultBiometrics", "configured"), .settings)
    XCTAssertNil(event("configureVaultBiometrics", "cancelled"))
    XCTAssertEqual(event("launchVaultPasscodeChange", "changed"), .settings)
    XCTAssertNil(event("launchVaultPasscodeChange", "cancelled"))
    XCTAssertEqual(IOSSecurityLogSource.event(method: "oneTimeAddressVerificationSet", arguments: ["enabled": true], response: ["enabled": true], previousEnabled: false), .settings)
    XCTAssertNil(IOSSecurityLogSource.event(method: "oneTimeAddressVerificationSet", arguments: ["enabled": true], response: ["enabled": true], previousEnabled: true))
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
    XCTAssertEqual(IOSSecurityEventKind.settings.rawValue, 9)
  }
  func testMutationCompletionCannotAdoptAnotherUnlockedSessionOrNoOpMetadata() {
    let first = "0100000000000000", next = "0200000000000000"
    for method in ["vaultPresentationWrite", "vaultAvatarWrite", "launchVaultPasscodeChange"] {
      XCTAssertEqual(IOSSecurityLogSource.completionSession(method: method, initial: first, response: ["session": next]), next)
      if method != "launchVaultPasscodeChange" {
        XCTAssertNil(IOSSecurityLogSource.completionSession(method: method, initial: first, response: ["session": "0300000000000000"]))
        XCTAssertNil(IOSSecurityLogSource.event(method: method, arguments: nil, response: ["version": 2, "session": next], metadataChanged: false))
      }
    }
    XCTAssertNil(IOSSecurityLogSource.completionSession(method: "vaultAvatarWrite", initial: nil, response: ["session": next]))
    XCTAssertEqual(IOSSecurityLogSource.completionSession(method: "finishSharedSpend", initial: first, response: nil), first)
    XCTAssertNil(IOSSecurityLogSource.completionSession(method: "launchVaultPasscodeChange", initial: "ffffffffffffffff", response: nil))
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
  func testSignalChannelCannotSupplyCriticalEventsTextTimestampsOrAnotherWalletID() {
    let read: [String: Any] = ["version": 1, "session": "0100000000000000"]
    XCTAssertNotNil(IOSSecurityLogSource.request(read, signal: false))
    for kind in 1...9 {
      var signal = read; signal["kind"] = kind
      XCTAssertEqual(IOSSecurityLogSource.request(signal, signal: true) != nil, (4...8).contains(kind))
      for extra in ["timestamp", "text", "walletID"] {
        signal[extra] = 1; XCTAssertNil(IOSSecurityLogSource.request(signal, signal: true)); signal.removeValue(forKey: extra)
      }
    }
    var invalid = read; invalid["version"] = true
    XCTAssertNil(IOSSecurityLogSource.request(invalid, signal: false))
  }
}
