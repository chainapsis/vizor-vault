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
  func testBrightnessRoundingAllowsRestorationButManualChangeWins() {
    XCTAssertTrue(IOSSceneQrPresentationEffects.shouldRestoreBrightness(current: 0.999, applied: 1))
    XCTAssertFalse(IOSSceneQrPresentationEffects.shouldRestoreBrightness(current: 0.95, applied: 1))
  }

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
    script[VAULT_LIFECYCLE_LOCK_NOW] = VaultLifecycleResult(status: 0, effects: 8191, dirty_owners: 0, reply: 0, flags: 0, ticket: 0, wake_ms: 1_500)
    owner.lockImmediately(); owner.lockImmediately()
    let order = (0..<13).map { UInt32(1) << $0 }
    XCTAssertEqual(effects, order + order)
    XCTAssertEqual(timers.map(\.0), [1.5, 1.5])
    XCTAssertEqual(cancelled, 1)
    script[VAULT_LIFECYCLE_LOCK_NOW] = VaultLifecycleResult()
    owner.lockImmediately()
    XCTAssertEqual(cancelled, 1, "Zero leaves the timer alone")
  }

  func testOnlyDirtyOwnersRunAfterEffectsAndAfterSchedulingWake() {
    let owner = driver()
    var events: [UInt32] = []
    owner.effect = { events.append($0) }
    owner.dirtyOwner = { bit in
      XCTAssertEqual(self.timers.last?.0, 0.017)
      events.append(bit)
    }
    var result = VaultLifecycleResult()
    result.wake_ms = 17
    result.effects = VAULT_LIFECYCLE_EFFECT_COVER
    result.dirty_owners = VAULT_DIRTY_SETTINGS
    owner.apply(result)
    XCTAssertEqual(events, [VAULT_LIFECYCLE_EFFECT_COVER, VAULT_DIRTY_SETTINGS])
    events.removeAll()
    result.effects = 0
    result.dirty_owners = VAULT_DIRTY_SWITCH | VAULT_DIRTY_REVEAL
    owner.apply(result)
    XCTAssertEqual(events, [VAULT_DIRTY_REVEAL, VAULT_DIRTY_SWITCH])
  }

  func testEveryWaitingCallerGetsTheOneAnswerForItsTicket() {
    let owner = driver()
    var replies: [String] = []
    let waiting = VaultLifecycleResult(status: 0, effects: 0, dirty_owners: 0, reply: 0, flags: 0, ticket: 9, wake_ms: 10)
    owner.answer(waiting) { replies.append("a\($0)") }
    owner.answer(waiting) { replies.append("b\($0)") }
    owner.answer(VaultLifecycleResult(status: 0, effects: 0, dirty_owners: 0, reply: 2, flags: 0, ticket: 0, wake_ms: 0)) { replies.append("c\($0)") }
    XCTAssertEqual(replies, ["c2"], "A refusal answers at once")
    // A reply on another event is never for a ticket, even if its argument matches.
    script[VAULT_LIFECYCLE_BACKGROUND] = VaultLifecycleResult(status: 9, effects: 0, dirty_owners: 0, reply: 3, flags: 0, ticket: 0, wake_ms: 10)
    owner.didEnterBackground()
    XCTAssertEqual(replies, ["c2"])
    script[VAULT_LIFECYCLE_WAKE] = VaultLifecycleResult(status: 0, effects: 0, dirty_owners: 0, reply: 1, flags: 0, ticket: 0, wake_ms: 0)
    timers.last?.1(); timers.last?.1()
    XCTAssertEqual(replies, ["c2", "a1", "b1"])
    XCTAssertEqual(sent.filter { $0.event == VAULT_LIFECYCLE_WAKE }.map(\.arg), [9, 0])
  }

  func testTheWorkerStepRunsOnceAndItsResultSchedulesTheNextWake() {
    let owner = driver()
    script[VAULT_LIFECYCLE_LOCK_NOW] = VaultLifecycleResult(status: 0, effects: 0, dirty_owners: 0, reply: 0,
      flags: VAULT_LIFECYCLE_FLAG_DRAIN, ticket: 0, wake_ms: 0)
    script[VAULT_LIFECYCLE_DRAIN] = VaultLifecycleResult(status: 0, effects: 0, dirty_owners: 0, reply: 0, flags: 0, ticket: 0, wake_ms: 1)
    owner.lockImmediately()
    XCTAssertTrue(owner.draining)
    let stepped = expectation(for: NSPredicate { _, _ in self.timers.count == 1 }, evaluatedWith: nil)
    wait(for: [stepped], timeout: 2)
    XCTAssertEqual(sent.map(\.event), [VAULT_LIFECYCLE_LOCK_NOW, VAULT_LIFECYCLE_DRAIN])
    XCTAssertTrue(owner.draining, "The wake that settles the step is still due")
    timers[0].1()
    XCTAssertFalse(owner.draining)
  }

  func testInactiveAndStaleTicketsSkipAdmission() throws {
    var calls = 0
    let gate = IOSLifecycleGate { calls += 1; return true }
    XCTAssertNil(gate.ticketIfActive())
    gate.didBecomeActive()
    let ticket = try XCTUnwrap(gate.ticketIfActive())
    gate.didBecomeInactive()
    XCTAssertFalse(gate.isCurrent(ticket))
    gate.didBecomeActive()
    XCTAssertFalse(gate.isCurrent(ticket))
    XCTAssertEqual(calls, 1)
  }

  @MainActor func testDeferredBiometricAdmissionStopsAfterOneDirtyWake() throws {
    let owner = driver()
    var result = VaultLifecycleResult()
    result.dirty_owners = VAULT_DIRTY_CREDENTIAL
    result.wake_ms = 17
    script[VAULT_LIFECYCLE_ADMISSION] = result
    let storage = IOSVaultStorageGate()
    let reservation = try storage.reserveOwner()
    let use = try reservation.acquireUse()
    let workEffects = IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }
    let work = try XCTUnwrap(workEffects.begin(VAULT_WORK_CREDENTIAL) { _ in })
    defer { work.end(confirmed: true); use.close(); reservation.close() }
    var revision: UInt32 = 1
    let relay = IOSRustCredentialRelay(
      worker: .main, workEffects: workEffects, storageGate: storage,
      effects: .init(
        readRoot: { _ in }, readPolicy: { _ in (false, VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL) },
        evaluateBiometric: { _, _ in XCTFail("Unsafe biometric prompt"); return VAULT_CREDENTIAL_BIOMETRIC_STORAGE },
        retireBiometric: { _ in }, ensureSecurityLog: { true }, onDeleteCompleted: {},
        biometryDisplayName: { "Face ID" }, lockAfterCancelledUnlock: {},
        unlockCompletedPayload: { nil }, selectedSession: { nil }, clock: { Data() },
        safe: owner.admitsProtectedWork, sendRevoked: { _, _ in }, applyResult: { _ in }, wake: {}
      ),
      readSnapshot: { ticket in
        VaultCredentialSnapshot(ticket: ticket, action: VAULT_CREDENTIAL_ACTION_BIOMETRIC,
                                revision: revision, outcome: 0, flags: 0, retry_delay_ms: 0)
      }
    )
    var deliveries = 0
    owner.dirtyOwner = { [weak relay] bit in
      XCTAssertEqual(bit, VAULT_DIRTY_CREDENTIAL)
      deliveries += 1
      if deliveries <= 4 { relay?.sync() } // Bound even a regressed loop.
    }
    func drainTwoTurns() {
      let done = expectation(description: "main queue drained")
      DispatchQueue.main.async { DispatchQueue.main.async { done.fulfill() } }
      wait(for: [done], timeout: 2)
    }
    relay.testSyncSynthetic(id: String(repeating: "a", count: 64), ticket: work.ticket,
                            work: work, storageOwner: reservation, storageUse: use, reply: nil)
    XCTAssertEqual(deliveries, 0)
    drainTwoTurns()
    XCTAssertEqual(sent.map(\.event), [VAULT_LIFECYCLE_ADMISSION])
    XCTAssertEqual(deliveries, 1)
    XCTAssertEqual(timers.map(\.0), [0.017])

    // Dirty notifications without a timer must still reach a newer revision.
    result.wake_ms = 0
    script[VAULT_LIFECYCLE_ADMISSION] = result
    revision += 1
    XCTAssertFalse(owner.admitsProtectedWork())
    drainTwoTurns()
    XCTAssertEqual(deliveries, 3)
    XCTAssertEqual(sent.count, 3)
    XCTAssertEqual(timers.count, 1)
  }

  func testAnAdmissionCheckOffTheMainThreadReturnsAtOnceAndAppliesItsEffectsOnMain() {
    let owner = driver()
    let applied = expectation(description: "effect ran on main")
    owner.effect = { _ in XCTAssertTrue(Thread.isMainThread); applied.fulfill() }
    script[VAULT_LIFECYCLE_ADMISSION] = VaultLifecycleResult(status: 0, effects: 1, dirty_owners: 0, reply: 0, flags: 0, ticket: 0, wake_ms: 0)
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
  func testOnlyExplicitOutOfSpaceWriteErrorsSignalStorageFull() {
    XCTAssertEqual(iosStorageApplyFailure(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))), 3)
    XCTAssertEqual(iosStorageApplyFailure(NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)), 3)
    XCTAssertEqual(iosStorageApplyFailure(NSError(domain: "other", code: Int(ENOSPC))), 1)
    XCTAssertEqual(iosStorageApplyFailure(NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))), 1)
  }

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

private func securityLifecycle(_ status: UInt32 = 0, flags: UInt32 = 0,
                               ticket: UInt64 = 0) -> VaultLifecycleResult {
  VaultLifecycleResult(status: status, effects: 0, dirty_owners: 0, reply: 0, flags: flags,
                       ticket: ticket, wake_ms: 0)
}

private final class TestSecurityLogHost: IOSWalletSecurityLogHost {
  var facts: UInt32 = VAULT_FACT_FOREGROUND
  var canDeliver = true
  var postImmediately = true
  var deliveries: [() -> Void] = []
  func securityLogFacts() -> UInt32 { facts }
  func securityLogCanDeliver() -> Bool { canDeliver }
  func postSecurityLogDelivery(_ delivery: @escaping () -> Void) {
    if postImmediately { delivery() } else { deliveries.append(delivery) }
  }
}

private final class StrictSecurityLogFake {
  struct Row: Equatable { let kind: Int; let day: Int; let count: Int }
  private struct Capture { let source: UInt32; let hidden: Bool; let session: UInt64 }
  var context: Int // 1 base, 2 hidden, 3 locked
  var deleted = false
  var currentSession: UInt64 = 1
  private var nextTicket: UInt64 = 0
  private var captures: [UInt64: Capture] = [:]
  private var queue: [(hidden: Bool, kind: Int, day: Int, count: Int)] = []
  var baseRows: [Row] = []
  var hiddenRows: [Row] = []
  var flushCalls = 0
  var waitingFailures = 0

  init(context: Int) { self.context = context }
  private var knownFacts: UInt32 { VAULT_FACT_FOREGROUND | VAULT_FACT_CLEANUP_FAULT }
  private func validFacts(_ facts: UInt32) -> Bool { facts & ~knownFacts == 0 }
  private func admitted(_ facts: UInt32) -> Bool {
    facts & VAULT_FACT_FOREGROUND != 0 && facts & VAULT_FACT_CLEANUP_FAULT == 0
  }
  private func validDay(_ day: UInt32) -> Bool { day <= UInt32(VAULT_LIMIT_SECURITY_LOG_MAX_DAY) }
  private func kind(_ source: UInt32) -> Int? {
    switch source {
    case VAULT_SECURITY_SOURCE_SETUP_CREATED: return Int(IOSSecurityEventKind.created.rawValue)
    case VAULT_SECURITY_SOURCE_SETUP_RESTORED: return Int(IOSSecurityEventKind.restored.rawValue)
    case VAULT_SECURITY_SOURCE_ROUND_RESPONSE: return Int(IOSSecurityEventKind.signed.rawValue)
    case VAULT_SECURITY_SOURCE_PASSCODE_CHANGED, VAULT_SECURITY_SOURCE_BIOMETRICS_CONFIGURED,
         VAULT_SECURITY_SOURCE_SIGNING_SETTINGS_CONFIGURED:
      return Int(IOSSecurityEventKind.settings.rawValue)
    case VAULT_SECURITY_SOURCE_PHRASE_PUBLISHED: return Int(IOSSecurityEventKind.phraseViewed.rawValue)
    case VAULT_SECURITY_SOURCE_NETWORK: return Int(IOSSecurityEventKind.network.rawValue)
    case VAULT_SECURITY_SOURCE_IGNORED: return Int(IOSSecurityEventKind.ignored.rawValue)
    default: return nil
    }
  }
  private func allowsBegin(_ source: UInt32) -> Bool {
    [VAULT_SECURITY_SOURCE_ROUND_RESPONSE, VAULT_SECURITY_SOURCE_PASSCODE_CHANGED,
     VAULT_SECURITY_SOURCE_BIOMETRICS_CONFIGURED, VAULT_SECURITY_SOURCE_SIGNING_SETTINGS_CONFIGURED,
     VAULT_SECURITY_SOURCE_PHRASE_PUBLISHED].contains(source)
  }
  private func allowsRecord(_ source: UInt32) -> Bool {
    source == VAULT_SECURITY_SOURCE_SETUP_CREATED || source == VAULT_SECURITY_SOURCE_SETUP_RESTORED
  }
  private func allowsSignal(_ source: UInt32) -> Bool {
    source == VAULT_SECURITY_SOURCE_NETWORK || source == VAULT_SECURITY_SOURCE_IGNORED
  }
  private func allowsHidden(_ source: UInt32) -> Bool {
    [VAULT_SECURITY_SOURCE_ROUND_RESPONSE, VAULT_SECURITY_SOURCE_NETWORK,
     VAULT_SECURITY_SOURCE_IGNORED].contains(source)
  }
  private func enqueue(hidden: Bool, kind: Int, day: UInt32, count: Int = 1) -> Bool {
    guard queue.count < 64 else { return false }
    queue.append((hidden, kind, Int(day), count))
    return true
  }
  func event(_ event: UInt32, _ facts: UInt32, _ arg: UInt64, _ day: UInt32) -> VaultLifecycleResult {
    if !validFacts(facts) { return securityLifecycle(UInt32(VAULT_STATUS_INVALID_INPUT)) }
    let hidden = context == 2
    switch event {
    case VAULT_SECURITY_EVENT_BEGIN:
      guard let code = UInt32(exactly: arg), allowsBegin(code) else {
        return securityLifecycle(UInt32(VAULT_STATUS_INVALID_INPUT))
      }
      if !admitted(facts) || context == 3 || (hidden && !allowsHidden(code)) {
        return securityLifecycle()
      }
      nextTicket += 1
      captures[nextTicket] = Capture(source: code, hidden: hidden, session: currentSession)
      return securityLifecycle(ticket: nextTicket)
    case VAULT_SECURITY_EVENT_END:
      let capture = captures.removeValue(forKey: arg)
      if !validDay(day) { return securityLifecycle(UInt32(VAULT_STATUS_INVALID_INPUT)) }
      guard let capture, admitted(facts), context != 3 else { return securityLifecycle() }
      let expected = capture.source == VAULT_SECURITY_SOURCE_PASSCODE_CHANGED ? capture.session + 1 : capture.session
      if capture.hidden != hidden || currentSession != expected {
        return securityLifecycle()
      }
      guard let kind = kind(capture.source) else { return securityLifecycle() }
      _ = enqueue(hidden: hidden, kind: kind, day: day)
      return securityLifecycle(flags: queue.isEmpty ? 0 : VAULT_SECURITY_FLAG_LOG_FLUSH)
    case VAULT_SECURITY_EVENT_CANCEL:
      captures.removeValue(forKey: arg)
      return securityLifecycle()
    case VAULT_SECURITY_EVENT_RECORD:
      guard let code = UInt32(exactly: arg), allowsRecord(code), validDay(day) else {
        return securityLifecycle(UInt32(VAULT_STATUS_INVALID_INPUT))
      }
      if !admitted(facts) || context != 1 { return securityLifecycle() }
      guard let kind = kind(code) else { return securityLifecycle() }
      _ = enqueue(hidden: false, kind: kind, day: day)
      return securityLifecycle(flags: queue.isEmpty ? 0 : VAULT_SECURITY_FLAG_LOG_FLUSH)
    case VAULT_SECURITY_EVENT_FLUSH_PENDING:
      if arg != 0 || !validDay(day) { return securityLifecycle(UInt32(VAULT_STATUS_INVALID_INPUT)) }
      if admitted(facts), context == 1, waitingFailures > 0, queue.count < 64 {
        _ = enqueue(hidden: false, kind: Int(IOSSecurityEventKind.failedUnlock.rawValue), day: day, count: waitingFailures)
        waitingFailures = 0
      }
      return securityLifecycle(flags: queue.isEmpty ? 0 : VAULT_SECURITY_FLAG_LOG_FLUSH)
    default:
      return securityLifecycle(UInt32(VAULT_STATUS_INVALID_INPUT))
    }
  }
  func signal(_ source: UInt32, _ session: Data, _ day: UInt32, _ facts: UInt32) -> VaultLifecycleResult {
    if !allowsSignal(source) || !validFacts(facts) || !validDay(day) || session.count != 8 {
      return securityLifecycle(UInt32(VAULT_STATUS_INVALID_INPUT))
    }
    let expected = session.enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << UInt64($1.offset * 8) }
    if expected == 0 { return securityLifecycle(UInt32(VAULT_STATUS_INVALID_INPUT)) }
    if !admitted(facts) || context == 3 || expected != currentSession {
      return securityLifecycle(UInt32(VAULT_STATUS_UNAVAILABLE))
    }
    let hidden = context == 2
    if !hidden, waitingFailures > 0, queue.count < 64 {
      _ = enqueue(hidden: false, kind: Int(IOSSecurityEventKind.failedUnlock.rawValue), day: day, count: waitingFailures)
      waitingFailures = 0
    }
    guard let kind = kind(source) else { return securityLifecycle() }
    _ = enqueue(hidden: hidden, kind: kind, day: day)
    return securityLifecycle(flags: queue.isEmpty ? 0 : VAULT_SECURITY_FLAG_LOG_FLUSH)
  }
  func flush() {
    flushCalls += 1
    guard context == 1 || context == 2, !deleted else { queue.removeAll(); return }
    while !queue.isEmpty {
      let job = queue.removeFirst()
      if job.hidden != (context == 2) { continue }
      var rows = job.hidden ? hiddenRows : baseRows
      if let first = rows.first, first.kind == job.kind && first.day == job.day {
        rows[0] = Row(kind: first.kind, day: first.day, count: min(255, first.count + job.count))
      } else {
        rows.insert(Row(kind: job.kind, day: job.day, count: job.count), at: 0)
      }
      if job.hidden { hiddenRows = rows } else { baseRows = rows }
    }
  }
}

final class SecurityLogTests: XCTestCase {
  private let session = "0100000000000000"
  private var sessionBytes: Data { Data([1, 0, 0, 0, 0, 0, 0, 0]) }
  private let worker = DispatchQueue(label: "security-log-tests-worker")
  private func onWorker<T>(_ body: @escaping () -> T) throws -> T {
    let done = DispatchSemaphore(value: 0)
    var result: T?
    worker.async {
      result = body()
      done.signal()
    }
    done.wait()
    return try XCTUnwrap(result)
  }
  private func scheduleOnWorker(_ work: @escaping () -> Void) throws {
    let done = DispatchSemaphore(value: 0)
    worker.async {
      work()
      done.signal()
    }
    done.wait()
  }
  private func testLog(install: @escaping (URL) -> UInt32 = { _ in UInt32(VAULT_STATUS_OK) },
                       flush: @escaping () -> UInt32 = { UInt32(VAULT_STATUS_OK) },
                       read: @escaping IOSWalletSecurityLog.Read = { _, _, _ in (0, Data([1, 0])) })
    -> IOSWalletSecurityLog {
    IOSWalletSecurityLog(directory: URL(fileURLWithPath: "/tmp/fake-security-log"),
      today: { 20_000 }, schedule: { [weak self] work in
        guard let self else { throw IOSVaultFailure.unavailable }
        try self.scheduleOnWorker(work)
      }, installStorage: install,
      flushNative: flush, readNative: read)
  }

  func testDecodeAcceptsOnlyWholeRowsAndWipesPlaintext() throws {
    func row(_ kind: UInt8, _ day: Int, _ count: UInt8) -> Data {
      var bytes = Data([1, 1, kind])
      for shift in [24, 16, 8, 0] { bytes.append(UInt8(truncatingIfNeeded: day >> shift)) }
      bytes.append(count)
      return bytes
    }
    let expected = [IOSSecurityLogEvent(kind: .failedUnlock, day: 2_932_896, count: 255)]
    var full = row(8, 2_932_896, 255)
    XCTAssertEqual(try IOSWalletSecurityLog.decode(&full), expected)
    XCTAssertTrue(full.allSatisfy { $0 == 0 })
    var empty = Data([1, 0])
    XCTAssertEqual(try IOSWalletSecurityLog.decode(&empty), [])
    var trailing = row(3, 1, 1); trailing.append(0)
    let earlier = Data([1, 1, 3, 0, 0, 0, 0, 0, 0, 0, 100])
    for bytes in [row(9, 1, 1), row(0, 1, 1), trailing, Data([2, 0]), Data([1, 21]), Data([1]), earlier] {
      var copy = bytes
      XCTAssertThrowsError(try IOSWalletSecurityLog.decode(&copy))
      XCTAssertTrue(copy.allSatisfy { $0 == 0 })
    }
  }

  func testLocalEpochDayIsTheDeviceCalendarDateAcrossTimeZonesAndClamps() throws {
    for zone in ["America/Los_Angeles", "Asia/Seoul"] {
      var calendar = Calendar(identifier: .gregorian)
      calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
      let before = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 10, day: 4, hour: 23, minute: 30)))
      let after = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 10, day: 5, hour: 0, minute: 30)))
      XCTAssertEqual(IOSWalletSecurityLog.localEpochDay(at: before, calendar: calendar), 20_000, zone)
      XCTAssertEqual(IOSWalletSecurityLog.localEpochDay(at: after, calendar: calendar), 20_001, zone)
      XCTAssertEqual(IOSWalletSecurityLog.localEpochDayU32(at: before, calendar: calendar), 20_000)
      for identifier in [Calendar.Identifier.buddhist, .japanese, .islamicUmmAlQura] {
        var preferred = Calendar(identifier: identifier)
        preferred.timeZone = calendar.timeZone
        XCTAssertEqual(IOSWalletSecurityLog.localEpochDay(at: before, calendar: preferred), 20_000, "\(zone) \(identifier)")
        XCTAssertEqual(IOSWalletSecurityLog.localEpochDay(at: after, calendar: preferred), 20_001, "\(zone) \(identifier)")
      }
    }
    let before1970 = Date(timeIntervalSince1970: -86_400)
    XCTAssertEqual(IOSWalletSecurityLog.localEpochDayU32(at: before1970), UInt32.max)
    let afterMax = Date(timeIntervalSince1970: Double(VAULT_LIMIT_SECURITY_LOG_MAX_DAY + 2) * 86_400)
    XCTAssertEqual(IOSWalletSecurityLog.localEpochDayU32(at: afterMax), UInt32.max)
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
    for invalid in [["version": true, "session": "0100000000000000"], ["version": 1, "session": "0000000000000000"],
                    ["version": 1, "session": "010000000000000G"], ["version": 1, "session": "01"]] as [[String: Any]] {
      XCTAssertNil(IOSSecurityLogSource.request(invalid, signal: false))
    }
  }

  func testRelayObservesOnlyTheFourCompletionMethods() {
    XCTAssertTrue(IOSWalletSecurityLogObserver.observes("finishSharedSpend"))
    XCTAssertTrue(IOSWalletSecurityLogObserver.observes("launchVaultPasscodeChange"))
    XCTAssertTrue(IOSWalletSecurityLogObserver.observes("configureVaultBiometrics"))
    XCTAssertTrue(IOSWalletSecurityLogObserver.observes("configureVaultSigningSettings"))
    for method in ["autoLockSet", "oneTimeAddressVerificationSet", "revealReceiveAddress",
                   "revealQuantumSafeAccount", "vaultPresentationWrite",
                   "redisplaySharedSpendResponse", "replaySigningRound", "openPassphraseWallet",
                   "closePassphraseWallet", "launchPhraseView"] {
      XCTAssertFalse(IOSWalletSecurityLogObserver.observes(method))
    }
  }

  func testRelayWrapCapturesBeginAndEndsOrCancelsExactlyOnce() {
    var calls: [(UInt32, UInt32, UInt64, UInt32)] = []
    var ticket: UInt64 = 0
    let host = TestSecurityLogHost()
    let observer = IOSWalletSecurityLogObserver(bridge: host, log: testLog(),
      event: { event, facts, arg, day in
        calls.append((event, facts, arg, day))
        if event == VAULT_SECURITY_EVENT_BEGIN { ticket += 1; return securityLifecycle(ticket: ticket) }
        return securityLifecycle(flags: event == VAULT_SECURITY_EVENT_END ? VAULT_SECURITY_FLAG_LOG_FLUSH : 0)
      }, signal: { _, _, _, _ in securityLifecycle() })
    var originals: [Any?] = []
    for (method, source, status) in [
      ("launchVaultPasscodeChange", VAULT_SECURITY_SOURCE_PASSCODE_CHANGED, "changed"),
      ("configureVaultBiometrics", VAULT_SECURITY_SOURCE_BIOMETRICS_CONFIGURED, "configured"),
      ("configureVaultSigningSettings", VAULT_SECURITY_SOURCE_SIGNING_SETTINGS_CONFIGURED, "configured"),
    ] {
      let finish = observer.credentialCompletion(FlutterMethodCall(methodName: method, arguments: nil))
      XCTAssertEqual(calls.map(\.0), [VAULT_SECURITY_EVENT_BEGIN])
      XCTAssertEqual(calls.first?.2, UInt64(source))
      let value = IOSCredentialOperationOwner.donePayload("fixture", outcome: "completed", selectionSession: nil,
        value: ["status": status], retired: false)
      finish(value); finish(value)
      XCTAssertEqual(calls.map(\.0), [VAULT_SECURITY_EVENT_BEGIN, VAULT_SECURITY_EVENT_END])
      calls.removeAll()
      observer.credentialCompletion(FlutterMethodCall(methodName: method, arguments: nil))(
        IOSCredentialOperationOwner.failure("fixture", "cleanupUncertain"))
      XCTAssertEqual(calls.map(\.0), [VAULT_SECURITY_EVENT_BEGIN, VAULT_SECURITY_EVENT_CANCEL])
      calls.removeAll()
    }
    ticket = 0
    let result = observer.wrap(FlutterMethodCall(methodName: "finishSharedSpend", arguments: nil)) {
      originals.append($0)
    }
    result(["phase": "response"]); result(["phase": "response"])
    XCTAssertEqual(originals.count, 2)
    XCTAssertEqual(calls.count, 2)
    guard calls.count == 2 else { return }
    XCTAssertEqual(calls[0].0, VAULT_SECURITY_EVENT_BEGIN)
    XCTAssertEqual(calls[0].2, UInt64(VAULT_SECURITY_SOURCE_ROUND_RESPONSE))
    XCTAssertEqual(calls[1].0, VAULT_SECURITY_EVENT_END)
    XCTAssertEqual(calls[1].2, 1)
    XCTAssertEqual(calls[1].3, 20_000)

    calls.removeAll()
    let cancelled = observer.wrap(FlutterMethodCall(methodName: "launchVaultPasscodeChange", arguments: nil)) { _ in }
    cancelled(["status": "cancelled"])
    XCTAssertEqual(calls.map(\.0), [VAULT_SECURITY_EVENT_BEGIN, VAULT_SECURITY_EVENT_CANCEL])
    guard calls.count == 2 else { return }
    XCTAssertEqual(calls[1].1, 0)

    calls.removeAll()
    let configured = observer.wrap(FlutterMethodCall(methodName: "configureVaultBiometrics", arguments: nil)) { _ in }
    configured(["status": "configured"])
    XCTAssertEqual(calls.map(\.0), [VAULT_SECURITY_EVENT_BEGIN, VAULT_SECURITY_EVENT_END])
    guard calls.count == 2 else { return }
    XCTAssertEqual(calls[0].2, UInt64(VAULT_SECURITY_SOURCE_BIOMETRICS_CONFIGURED))
    XCTAssertEqual(calls[1].2, 3)
  }

  func testRelaySetupAndFlushUseFactsAndLocalDay() {
    var calls: [(UInt32, UInt32, UInt64, UInt32)] = []
    let host = TestSecurityLogHost()
    host.facts = VAULT_FACT_FOREGROUND
    let observer = IOSWalletSecurityLogObserver(bridge: host, log: testLog(),
      event: { event, facts, arg, day in
        calls.append((event, facts, arg, day))
        return securityLifecycle(flags: event == VAULT_SECURITY_EVENT_RECORD ? VAULT_SECURITY_FLAG_LOG_FLUSH : 0)
      }, signal: { _, _, _, _ in securityLifecycle() })
    observer.recordCompletedSetup(mode: .create)
    observer.recordCompletedSetup(mode: .restore)
    observer.flushPending()
    XCTAssertEqual(calls.map(\.0), [VAULT_SECURITY_EVENT_RECORD, VAULT_SECURITY_EVENT_RECORD,
      VAULT_SECURITY_EVENT_FLUSH_PENDING])
    guard calls.count == 3 else { return }
    XCTAssertEqual(calls[0].2, UInt64(VAULT_SECURITY_SOURCE_SETUP_CREATED))
    XCTAssertEqual(calls[1].2, UInt64(VAULT_SECURITY_SOURCE_SETUP_RESTORED))
    XCTAssertEqual(calls[0].3, 20_000)
    XCTAssertEqual(calls[2].2, 0)
    XCTAssertEqual(calls[2].3, 20_000)
  }

  func testRelaySignalMapsKindsSchedulesFlushAndRejectsBadArguments() {
    var signals: [(UInt32, Data, UInt32, UInt32)] = []
    var answer = securityLifecycle(flags: VAULT_SECURITY_FLAG_LOG_FLUSH)
    var flushes = 0
    let host = TestSecurityLogHost()
    let log = testLog(flush: { flushes += 1; return UInt32(VAULT_STATUS_OK) })
    let observer = IOSWalletSecurityLogObserver(bridge: host, log: log,
      event: { _, _, _, _ in securityLifecycle() },
      signal: { source, session, day, facts in
        signals.append((source, session, day, facts)); return answer
      })
    func send(_ args: Any?) -> (String?, Any?) {
      var code: String?; var value: Any?
      XCTAssertTrue(observer.handle(FlutterMethodCall(methodName: "securityLogRecordSignal", arguments: args)) {
        if let error = $0 as? FlutterError { code = error.code } else { value = $0 }
      })
      return (code, value)
    }
    XCTAssertEqual(send(["version": 1, "session": "0000000000000000", "kind": 4]).0, "invalid_argument")
    XCTAssertEqual(send(["version": 1, "session": "0100000000000000", "kind": 3]).0, "invalid_argument")
    XCTAssertTrue(signals.isEmpty)
    XCTAssertNil(send(["version": 1, "session": session, "kind": 4]).0)
    XCTAssertEqual(signals.last?.0, VAULT_SECURITY_SOURCE_NETWORK)
    XCTAssertEqual(signals.last?.1, sessionBytes)
    XCTAssertEqual(signals.last?.2, 20_000)
    XCTAssertEqual(flushes, 1)
    answer = securityLifecycle(UInt32(VAULT_STATUS_UNAVAILABLE))
    XCTAssertEqual(send(["version": 1, "session": session, "kind": 5]).0, "vault_unavailable")
    XCTAssertEqual(signals.last?.0, VAULT_SECURITY_SOURCE_IGNORED)
  }

  func testRelayReadMapsResultsAndCancellation() {
    final class Reply {
      var code: String?; var value: Any?
      func result(_ value: Any?) {
        if let error = value as? FlutterError { code = error.code } else { self.value = value }
      }
    }
    let host = TestSecurityLogHost()
    var readStatus: UInt32 = 0
    var readPlain = Data([1, 1, 8, 0, 0, 0x4e, 0x20, 4])
    var flushes = 0
    let log = testLog(flush: { flushes += 1; return UInt32(VAULT_STATUS_OK) },
      read: { session, day, facts in
        XCTAssertEqual(session, self.sessionBytes); XCTAssertEqual(day, 20_000)
        XCTAssertEqual(facts, host.facts); return (readStatus, readPlain)
      })
    let observer = IOSWalletSecurityLogObserver(bridge: host, log: log,
      event: { _, _, _, _ in securityLifecycle() },
      signal: { _, _, _, _ in securityLifecycle() })
    let reply = Reply()
    XCTAssertTrue(observer.handle(FlutterMethodCall(methodName: "securityLogRead",
      arguments: ["version": 1, "session": session]), result: reply.result))
    let success = reply.value as? [String: Any]
    XCTAssertEqual(success?["version"] as? Int, 1)
    XCTAssertEqual(success?["session"] as? String, session)
    let events = success?["events"] as? [[String: Any]]
    XCTAssertEqual(events?.first?["kind"] as? Int, 8)
    XCTAssertEqual(events?.first?["count"] as? Int, 4)
    XCTAssertEqual(flushes, 0)

    readStatus = UInt32(VAULT_STATUS_VIEWING_STALE)
    let stale = Reply()
    _ = observer.handle(FlutterMethodCall(methodName: "securityLogRead",
      arguments: ["version": 1, "session": session]), result: stale.result)
    XCTAssertEqual(stale.code, "vault_cancelled")

    readStatus = UInt32(VAULT_STATUS_UNAVAILABLE)
    let unavailable = Reply()
    _ = observer.handle(FlutterMethodCall(methodName: "securityLogRead",
      arguments: ["version": 1, "session": session]), result: unavailable.result)
    XCTAssertEqual(unavailable.code, "vault_unavailable")

    host.canDeliver = false
    readStatus = 0
    let cancelled = Reply()
    _ = observer.handle(FlutterMethodCall(methodName: "securityLogRead",
      arguments: ["version": 1, "session": session]), result: cancelled.result)
    XCTAssertEqual(cancelled.code, "vault_cancelled")
  }

  func testReaderInstallsOnceRetriesFailureFlushesAndMapsReads() throws {
    var installCalls = 0
    var installStatus = UInt32(VAULT_STATUS_UNAVAILABLE)
    var flushes = 0
    var readStatus: UInt32 = 0
    var readPlain = Data([1, 2, 3, 0, 0, 0x4e, 0x20, 1, 6, 0, 0, 0x4e, 0x20, 2])
    var seen: [(Data, UInt32, UInt32)] = []
    let log = IOSWalletSecurityLog(directory: URL(fileURLWithPath: "/tmp/fake-security-log"),
      today: { 20_000 }, schedule: { [weak self] work in
        guard let self else { throw IOSVaultFailure.unavailable }
        try self.scheduleOnWorker(work)
      },
      installStorage: { _ in installCalls += 1; return installStatus },
      flushNative: { flushes += 1; return UInt32(VAULT_STATUS_OK) },
      readNative: { session, day, facts in
        seen.append((session, day, facts)); return (readStatus, readPlain)
      })
    log.scheduleFlush()
    XCTAssertEqual(installCalls, 1); XCTAssertEqual(flushes, 0)
    XCTAssertFalse(try onWorker { log.ensureInstalled() })
    XCTAssertEqual(installCalls, 2)
    installStatus = UInt32(VAULT_STATUS_OK)
    log.scheduleFlush()
    XCTAssertEqual(installCalls, 3); XCTAssertEqual(flushes, 1)
    XCTAssertTrue(try onWorker { log.ensureInstalled() })
    XCTAssertEqual(installCalls, 3)
    log.scheduleFlush()
    XCTAssertEqual(installCalls, 3); XCTAssertEqual(flushes, 2)

    func read(_ session: Data = Data([1, 0, 0, 0, 0, 0, 0, 0])) throws -> Result<[IOSSecurityLogEvent], Error> {
      var value: Result<[IOSSecurityLogEvent], Error>?
      log.read(session: session, facts: VAULT_FACT_FOREGROUND) { value = $0 }
      return try XCTUnwrap(value)
    }
    let events = try read().get()
    XCTAssertEqual(events, [IOSSecurityLogEvent(kind: .signed, day: 20_000, count: 1),
                            IOSSecurityLogEvent(kind: .settings, day: 20_000, count: 2)])
    XCTAssertEqual(seen.first?.1, 20_000)
    XCTAssertEqual(seen.first?.2, VAULT_FACT_FOREGROUND)
    // Invalid session length is refused before touching Rust.
    let short = try read(Data([1]))
    if case .failure(let error) = short {
      XCTAssertEqual(error as? IOSVaultFailure, .invalidInput)
    } else { XCTFail("Short session must fail") }
    readStatus = UInt32(VAULT_STATUS_VIEWING_STALE)
    let stale = try read()
    if case .failure(let error) = stale { XCTAssertEqual(error as? IOSVaultFailure, .cancelled) }
    else { XCTFail("Stale read must fail") }
    readStatus = UInt32(VAULT_STATUS_UNAVAILABLE)
    let unavailable = try read()
    if case .failure(let error) = unavailable { XCTAssertEqual(error as? IOSVaultFailure, .unavailable) }
    else { XCTFail("Unavailable read must fail") }
    readStatus = 0; readPlain = Data([1, 1, 9, 0, 0, 0, 1, 1])
    let corrupt = try read()
    if case .failure(let error) = corrupt { XCTAssertEqual(error as? IOSVaultFailure, .unavailable) }
    else { XCTFail("Corrupt rows must fail closed") }
    log.scheduleFlush()
    XCTAssertEqual(installCalls, 3)
  }

  func testFixtureConstantsAndAllCasesMatchRustOwnedRules() throws {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("../../../fixtures/app/security_log_v1.json")
    let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    let events = try XCTUnwrap(root["events"] as? [String: Int])
    XCTAssertEqual(events["begin"], Int(VAULT_SECURITY_EVENT_BEGIN))
    XCTAssertEqual(events["end"], Int(VAULT_SECURITY_EVENT_END))
    XCTAssertEqual(events["cancel"], Int(VAULT_SECURITY_EVENT_CANCEL))
    XCTAssertEqual(events["record"], Int(VAULT_SECURITY_EVENT_RECORD))
    XCTAssertEqual(events["flushPending"], Int(VAULT_SECURITY_EVENT_FLUSH_PENDING))
    let sources = try XCTUnwrap(root["sources"] as? [String: Int])
    XCTAssertEqual(sources["setupCreated"], Int(VAULT_SECURITY_SOURCE_SETUP_CREATED))
    XCTAssertEqual(sources["setupRestored"], Int(VAULT_SECURITY_SOURCE_SETUP_RESTORED))
    XCTAssertEqual(sources["roundResponse"], Int(VAULT_SECURITY_SOURCE_ROUND_RESPONSE))
    XCTAssertEqual(sources["passcodeChanged"], Int(VAULT_SECURITY_SOURCE_PASSCODE_CHANGED))
    XCTAssertEqual(sources["biometricsConfigured"], Int(VAULT_SECURITY_SOURCE_BIOMETRICS_CONFIGURED))
    XCTAssertEqual(sources["signingSettingsConfigured"], Int(VAULT_SECURITY_SOURCE_SIGNING_SETTINGS_CONFIGURED))
    XCTAssertEqual(sources["phrasePublished"], Int(VAULT_SECURITY_SOURCE_PHRASE_PUBLISHED))
    XCTAssertEqual(sources["network"], Int(VAULT_SECURITY_SOURCE_NETWORK))
    XCTAssertEqual(sources["ignored"], Int(VAULT_SECURITY_SOURCE_IGNORED))
    let factsTable = try XCTUnwrap(root["facts"] as? [String: Int])
    XCTAssertEqual(factsTable["foreground"], Int(VAULT_FACT_FOREGROUND))
    XCTAssertEqual(factsTable["cleanupFault"], Int(VAULT_FACT_CLEANUP_FAULT))
    XCTAssertEqual(VAULT_SECURITY_FLAG_LOG_FLUSH, 16)
    let cases = try XCTUnwrap(root["cases"] as? [[String: Any]])
    XCTAssertEqual(cases.count, 81)
    let sessionData = Data([1, 0, 0, 0, 0, 0, 0, 0])
    let expectedSession = sessionData.enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << UInt64($1.offset * 8) }
    for entry in cases {
      let contextName = try XCTUnwrap(entry["context"] as? String)
      let sourceName = try XCTUnwrap(entry["source"] as? String)
      let facts = UInt32(try XCTUnwrap(entry["facts"] as? Int))
      let status = UInt32(try XCTUnwrap(entry["status"] as? Int))
      let flush = try XCTUnwrap(entry["flush"] as? Bool)
      let recorded = try XCTUnwrap(entry["recorded"] as? Bool)
      let expectedKind = entry["kind"] as? Int
      let context = contextName == "base" ? 1 : contextName == "hidden" ? 2 : 3
      let fake = StrictSecurityLogFake(context: context)
      let code = UInt32(try XCTUnwrap(sources[sourceName]))
      let res: VaultLifecycleResult
      if code == VAULT_SECURITY_SOURCE_SETUP_CREATED || code == VAULT_SECURITY_SOURCE_SETUP_RESTORED {
        res = fake.event(VAULT_SECURITY_EVENT_RECORD, facts, UInt64(code), 20_000)
      } else if code == VAULT_SECURITY_SOURCE_NETWORK || code == VAULT_SECURITY_SOURCE_IGNORED {
        res = fake.signal(code, sessionData, 20_000, facts)
      } else {
        let begun = fake.event(VAULT_SECURITY_EVENT_BEGIN, facts, UInt64(code), 0)
        if code == VAULT_SECURITY_SOURCE_PASSCODE_CHANGED && context == 1 && begun.ticket != 0 {
          fake.currentSession = expectedSession + 1
        }
        res = fake.event(VAULT_SECURITY_EVENT_END, facts, begun.ticket, 20_000)
      }
      XCTAssertEqual(res.status, status, "\(contextName)/\(sourceName)/\(facts)")
      XCTAssertEqual(res.flags & VAULT_SECURITY_FLAG_LOG_FLUSH != 0, flush, "\(contextName)/\(sourceName)/\(facts)")
      fake.flush()
      let rows = context == 2 ? fake.hiddenRows : fake.baseRows
      XCTAssertEqual(!rows.isEmpty, recorded, "\(contextName)/\(sourceName)/\(facts)")
      XCTAssertEqual(rows.first?.kind, expectedKind, "\(contextName)/\(sourceName)/\(facts)")
    }
  }

  func testStrictFakeDropsLockedOrDeletedQueuedRowsAndMergesNewestRows() {
    let fake = StrictSecurityLogFake(context: 1)
    func signed() {
      let ticket = fake.event(VAULT_SECURITY_EVENT_BEGIN, VAULT_FACT_FOREGROUND,
                              UInt64(VAULT_SECURITY_SOURCE_ROUND_RESPONSE), 0).ticket
      _ = fake.event(VAULT_SECURITY_EVENT_END, VAULT_FACT_FOREGROUND, ticket, 20_000)
    }
    signed()
    fake.context = 3
    fake.flush()
    XCTAssertTrue(fake.baseRows.isEmpty, "Locked context refuses queued writes")
    fake.context = 1
    signed(); signed()
    fake.flush()
    XCTAssertEqual(fake.baseRows, [StrictSecurityLogFake.Row(
      kind: Int(IOSSecurityEventKind.signed.rawValue), day: 20_000, count: 2)])
    signed()
    fake.deleted = true
    fake.flush()
    XCTAssertEqual(fake.baseRows.last?.count, 2, "Deleted wallet refuses queued writes")
  }

  func testRealRustRejectsMalformedSecurityCallsAndRequiresNoMainQueue() {
    XCTAssertEqual(vault_security_event(99, VAULT_FACT_FOREGROUND, 0, 20_000).status,
                   UInt32(VAULT_STATUS_INVALID_INPUT))
    XCTAssertEqual(vault_security_event(VAULT_SECURITY_EVENT_BEGIN, VAULT_FACT_FOREGROUND,
                                        UInt64(VAULT_SECURITY_SOURCE_SETUP_CREATED), 0).status,
                   UInt32(VAULT_STATUS_INVALID_INPUT))
    let session = [UInt8](repeating: 0, count: 7)
    let signalStatus = session.withUnsafeBufferPointer {
      vault_security_signal(VAULT_SECURITY_SOURCE_ROUND_RESPONSE, $0.baseAddress, $0.count,
                            20_000, VAULT_FACT_FOREGROUND).status
    }
    XCTAssertEqual(signalStatus, UInt32(VAULT_STATUS_INVALID_INPUT))
    let nullRead = vault_security_log_read(nil, 0, 20_000, VAULT_FACT_FOREGROUND)
    XCTAssertEqual(nullRead.status, UInt32(VAULT_STATUS_INVALID_INPUT))
    XCTAssertEqual(vault_security_log_flush(), UInt32(VAULT_STATUS_OK))
  }

  func testSharedLogInstallsOnWorkerWithProtectionCallbacks() {
    let done = expectation(description: "security log worker install")
    var installed = false
    DispatchQueue(label: "security-log-test-install").async {
      XCTAssertFalse(Thread.isMainThread)
      installed = IOSWalletSecurityLog.shared.ensureInstalled()
      done.fulfill()
    }
    wait(for: [done], timeout: 5)
    XCTAssertTrue(installed)
    XCTAssertTrue(IOSWalletSecurityLog.shared.ensureInstalled())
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

  @MainActor func testPresentationRelayReleasesWorkAndStorageOnStaleSessionAndReadFailure() throws {
    let work = IOSTestPrivateWork(), gate = IOSVaultStorageGate()
    let effects = IOSPrivateWorkEffects { _ in work }
    let stale = try source.selectionSession()
    var reads = 0
    let relay = IOSRustPresentationRelay(worker: .main, workEffects: effects, storageGate: gate,
      effects: .init(
        readRoot: { _ in XCTFail("Refused writes must not read the root") },
        readPresentation: { [source] in
          reads += 1
          if reads == 2 { throw IOSVaultFailure.storage }
          return try source.selectedPresentation()
        },
        clock: IOSWalletNative.clock,
        applyResult: { _ in XCTFail("Refused writes must not start a Rust flow") },
        wake: { XCTFail("Unexpected wake") }))

    for expected in [IOSVaultFailure.cancelled, .storage] {
      var failures = [IOSVaultFailure]()
      relay.begin(name: nil, avatar: 4, session: stale, facts: VAULT_FACT_FOREGROUND) { result in
        guard case .failure(let failure) = result else { return XCTFail("Unexpected write") }
        failures.append(failure)
        XCTAssertFalse(relay.isBusy)
        XCTAssertFalse(effects.hasWork)
        XCTAssertTrue(work.pending.isEmpty)
        XCTAssertFalse(work.faulted)
        XCTAssertNil(gate.currentOwner)
      }
      XCTAssertEqual(failures, [expected])
      XCTAssertNoThrow(try gate.reserveOwner().close())
    }
    XCTAssertEqual(reads, 2)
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
