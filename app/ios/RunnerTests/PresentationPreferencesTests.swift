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
  func testNativeBridgeKeepsThemeRoutesAndRejectsRetiredHomeImageRoutes() throws {
    XCTAssertTrue(NativeBridge.handlesAppAppearanceMethod("appAppearanceRead"))
    XCTAssertTrue(NativeBridge.handlesAppAppearanceMethod("appAppearanceWrite"))
    XCTAssertFalse(NativeBridge.handlesAppAppearanceMethod("vaultHomeImageRead"))
    XCTAssertFalse(NativeBridge.handlesAppAppearanceMethod("vaultHomeImageWrite"))
    XCTAssertNotNil(IOSAppAppearanceCommand.parse(
      method: "appAppearanceRead", arguments: ["version": 1]))
    XCTAssertNil(IOSAppAppearanceCommand.parse(
      method: "vaultHomeImageRead", arguments: ["version": 1]))

    let keys = [IOSAppAppearanceStore.key, "vault_ui_home_art"]
    let defaults = UserDefaults.standard
    let previous = keys.map { ($0, defaults.object(forKey: $0)) }
    defer {
      for (key, value) in previous {
        if let value { defaults.set(value, forKey: key) }
        else { defaults.removeObject(forKey: key) }
      }
    }
    defaults.set("dark", forKey: IOSAppAppearanceStore.key)
    defaults.set("stamp", forKey: "vault_ui_home_art")
    let expected = keys.map { defaults.object(forKey: $0) as? String }

    let admission = IOSRustAdmission()
    let vault = IOSVaultCoordinator(
      testKeychain: PresentationPreferencesEmptyKeychain(),
      testExpectations: PresentationPreferencesEmptyExpectations(),
      admission: admission
    )
    let bridge = NativeBridge(testVault: vault, admission: admission)
    let messenger = PresentationPreferencesTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }) }

    let codec = FlutterStandardMethodCodec.sharedInstance()
    let themeReply = onMain {
      messenger.call("appAppearanceRead", arguments: ["version": 1])
    }
    let theme = try codec.decodeEnvelope(XCTUnwrap(themeReply)) as? [String: Any]
    XCTAssertEqual(theme?["theme"] as? String, "dark")

    for (method, arguments): (String, [String: Any]) in [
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

  func testAccountNameRejectsControlsBidiNonNFCAndBounds() {
    XCTAssertEqual(IOSVaultAccountName.canonical("Vault One"), "Vault One")
    XCTAssertEqual(IOSVaultAccountName.canonical(""), "")
    XCTAssertNil(IOSVaultAccountName.canonical(" padded "))
    XCTAssertNil(IOSVaultAccountName.canonical("line\nbreak"))
    XCTAssertNil(IOSVaultAccountName.canonical("left\u{202E}right"))
    XCTAssertNil(IOSVaultAccountName.canonical("e\u{0301}"))
    XCTAssertNil(IOSVaultAccountName.canonical(String(repeating: "a", count: 129)))
  }

  func testSetupMonthIsLocalCanonicalAndRejectsInvalidValues() {
    let timeZone = TimeZone(secondsFromGMT: 9 * 3600)!
    let date = Date(timeIntervalSince1970: 1_767_197_400)
    XCTAssertEqual(IOSVaultSetupMonth.local(date: date, timeZone: timeZone), "2026-01")
    XCTAssertTrue(IOSVaultSetupMonth.isCanonical("2026-01"))
    XCTAssertFalse(IOSVaultSetupMonth.isCanonical("2026-13"))
    XCTAssertFalse(IOSVaultSetupMonth.isCanonical("＋026-01"))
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

private final class FakeEffects: IOSQrPresentationEffects {
  struct Snapshot {}
  var begins = 0, ends = 0
  func begin(id: String, boostBrightness: Bool) throws -> Snapshot { begins += 1; return Snapshot() }
  func end(_ snapshot: Snapshot) { ends += 1 }
}


private final class OneTimeAddressVerificationTestStore: IOSOneTimeAddressVerificationPreferenceStoring {
  var enabled = false
  var readFails = false
  var failingWrites = 0
  var pending = false
  var writes: [Bool] = []
  func readOneTimeAddressVerification() throws -> Bool {
    if readFails || pending { throw IOSPresentationFailure.storage }
    return enabled
  }
  func beginOneTimeAddressVerificationMutation() throws { pending = true }
  func commitOneTimeAddressVerificationMutation() throws -> IOSOneTimeAddressVerificationCommitDurability {
    pending = false; return .confirmed
  }
  func writeOneTimeAddressVerification(_ value: Bool) throws {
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
    try store.beginOneTimeAddressVerificationMutation()
    try store.writeOneTimeAddressVerification(enabled)
    _ = try store.commitOneTimeAddressVerificationMutation()
  }

  func testMissingIsOffAndExplicitOnPersistsAcrossColdBootstrap() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = IOSVaultPresentationStore(directory: root)
    XCTAssertFalse(try store.readOneTimeAddressVerification())
    var policy = false
    var publications: [Bool] = []
    let settings = IOSOneTimeAddressVerificationSettings(store: store) {
      publications.append($0); policy = $0; return 0
    }
    XCTAssertEqual(try settings.read().get(), false)
    XCTAssertEqual(try settings.read().get(), false)
    XCTAssertEqual(publications, [false], "A cached read must not mutate an admitted operation")
    XCTAssertEqual(try settings.set(true).get(), true)
    XCTAssertTrue(policy)
    XCTAssertTrue(try IOSVaultPresentationStore(directory: root).readOneTimeAddressVerification())
    policy = false
    let cold = IOSOneTimeAddressVerificationSettings(store: store) { policy = $0; return 0 }
    XCTAssertTrue(try cold.read().get())
    XCTAssertTrue(policy)
    XCTAssertFalse(try cold.set(false).get())
    XCTAssertFalse(policy)
    XCTAssertFalse(try IOSVaultPresentationStore(directory: root).readOneTimeAddressVerification())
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
      let settings = IOSOneTimeAddressVerificationSettings(store: store) { policy = $0; return 0 }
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
    XCTAssertThrowsError(try store.readOneTimeAddressVerification())
    try FileManager.default.removeItem(at: path)
    try FileManager.default.createSymbolicLink(at: path, withDestinationURL: root.appendingPathComponent("absent"))
    XCTAssertThrowsError(try store.readOneTimeAddressVerification())
    try FileManager.default.removeItem(at: path)
    try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
    XCTAssertThrowsError(try store.readOneTimeAddressVerification())
    let link = root.appendingPathExtension("link")
    defer { try? FileManager.default.removeItem(at: link) }
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
    XCTAssertThrowsError(try IOSVaultPresentationStore(directory: link).readOneTimeAddressVerification())
  }

  func testRejectedBusyMutationPreservesAcknowledgedOnAndDoesNotWrite() throws {
    let store = OneTimeAddressVerificationTestStore()
    store.enabled = true
    var busy = false
    var policy = false
    let settings = IOSOneTimeAddressVerificationSettings(store: store) {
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
    let settings = IOSOneTimeAddressVerificationSettings(store: store) { policy = $0; return 0 }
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
    let settings = IOSOneTimeAddressVerificationSettings(store: store) {
      if $0 { return 9 }
      policy = false; return 0
    }
    XCTAssertFalse(try settings.read().get())
    XCTAssertEqual(settings.set(true), .failure(.unavailable))
    XCTAssertFalse(policy)
    XCTAssertTrue(store.enabled, "The renamed ON value is not authority while PENDING exists")
    XCTAssertTrue(store.pending)
    XCTAssertThrowsError(try store.readOneTimeAddressVerification())
    XCTAssertEqual(store.writes, [true])
    XCTAssertEqual(settings.read(), .failure(.unavailable))
  }

  func testUnreadableBootstrapAndUncertainWriteAreSettingFaultsWithNativeOff() throws {
    let store = OneTimeAddressVerificationTestStore()
    store.readFails = true
    var policy = false
    let settings = IOSOneTimeAddressVerificationSettings(store: store) { policy = $0; return 0 }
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
    let settings = IOSOneTimeAddressVerificationSettings(store: store) { _ in busy ? 4 : 0 }
    XCTAssertTrue(try admission.withPolicyBarrier { settings.read() }.get())
    busy = true
    XCTAssertEqual(admission.withPolicyBarrier { settings.set(false) }, .failure(.busy))
    XCTAssertTrue(admission.isCurrent(ticket))
    XCTAssertTrue(store.writes.isEmpty)
  }

  func testPendingAndRenamedOnStayOffAtColdStartUntilExplicitRepair() throws {
    let cuts: [IOSOneTimeAddressVerificationStoreFaultPoint] = [
      .afterPendingRename, .afterValueRename, .beforeCommitUnlink,
    ]
    for cut in cuts {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
      var armed = true
      let store = IOSVaultPresentationStore(directory: root, oneTimeFault: {
        if armed && $0 == cut { throw IOSPresentationFailure.storage }
      })
      var policy = false
      let settings = IOSOneTimeAddressVerificationSettings(store: store) { policy = $0; return 0 }
      XCTAssertEqual(settings.set(true), .failure(.unavailable))
      XCTAssertFalse(policy)
      var coldPublications: [Bool] = []
      let cold = IOSOneTimeAddressVerificationSettings(store: IOSVaultPresentationStore(directory: root)) {
        coldPublications.append($0); return 0
      }
      XCTAssertEqual(cold.read(), .failure(.unavailable))
      XCTAssertFalse(coldPublications.contains(true))
      XCTAssertTrue(FileManager.default.fileExists(atPath:
        root.appendingPathComponent("one-time-address-verification.pending").path))
      armed = false
      XCTAssertTrue(try settings.set(true).get())
      XCTAssertTrue(policy)
      XCTAssertTrue(try IOSVaultPresentationStore(directory: root).readOneTimeAddressVerification())
    }
  }

  func testFailedNativeOnPublicationKeepsRenamedOnBehindPendingAtColdStart() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = IOSVaultPresentationStore(directory: root)
    let settings = IOSOneTimeAddressVerificationSettings(store: store) { $0 ? 9 : 0 }
    XCTAssertEqual(settings.set(true), .failure(.unavailable))
    XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("one-time-address-verification.v1")), Data([1, 1]))
    let cold = IOSOneTimeAddressVerificationSettings(store: IOSVaultPresentationStore(directory: root)) {
      XCTAssertFalse($0); return 0
    }
    XCTAssertEqual(cold.read(), .failure(.unavailable))
  }

  func testSuccessfulUnlinkWithFailedDirectorySyncReportsActualCommittedOn() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = IOSVaultPresentationStore(directory: root, oneTimeFault: {
      if $0 == .beforeCommitDirectorySync { throw IOSPresentationFailure.storage }
    })
    var policy = false
    let settings = IOSOneTimeAddressVerificationSettings(store: store) { policy = $0; return 0 }
    XCTAssertTrue(try settings.set(true).get())
    XCTAssertTrue(policy)
    XCTAssertTrue(try settings.read().get())
    XCTAssertTrue(try IOSVaultPresentationStore(directory: root).readOneTimeAddressVerification())
    try store.beginOneTimeAddressVerificationMutation()
    try store.writeOneTimeAddressVerification(true)
    XCTAssertEqual(try store.commitOneTimeAddressVerificationMutation(), .uncertain)
    // A reboot that restores the unlinked marker may only reduce capability.
    try store.beginOneTimeAddressVerificationMutation()
    let cold = IOSOneTimeAddressVerificationSettings(store: IOSVaultPresentationStore(directory: root)) {
      XCTAssertFalse($0); return 0
    }
    XCTAssertEqual(cold.read(), .failure(.unavailable))
  }

  func testValueWriteRequiresPendingAndFailedPendingWriteCannotCreateOn() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = IOSVaultPresentationStore(directory: root, oneTimeFault: {
      if $0 == .beforePendingWrite { throw IOSPresentationFailure.storage }
    })
    XCTAssertThrowsError(try store.writeOneTimeAddressVerification(true))
    let settings = IOSOneTimeAddressVerificationSettings(store: store) { enabled in
      XCTAssertFalse(enabled); return 0
    }
    XCTAssertEqual(settings.set(true), .failure(.unavailable))
    XCTAssertFalse(try IOSVaultPresentationStore(directory: root).readOneTimeAddressVerification())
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
    let store = IOSVaultPresentationStore(directory: root, oneTimeFault: {
      if $0 == .afterValueRename { valueWrites += 1 }
      if armed && $0 == .beforePendingWrite { throw IOSPresentationFailure.storage }
    })
    var policy = false
    let settings = IOSOneTimeAddressVerificationSettings(store: store) { policy = $0; return 0 }
    XCTAssertTrue(try settings.read().get())
    XCTAssertEqual(settings.set(false), .failure(.unavailable))
    XCTAssertFalse(policy)
    XCTAssertEqual(valueWrites, 0, "No durable mutation or new enabled value was written")
    XCTAssertEqual(try Data(contentsOf: path), acknowledged)
    XCTAssertFalse(FileManager.default.fileExists(atPath:
      root.appendingPathComponent("one-time-address-verification.pending").path))
    XCTAssertEqual(settings.read(), .failure(.unavailable))
    XCTAssertFalse(policy, "A routine read must not republish the previous acknowledged ON")
    let cold = IOSOneTimeAddressVerificationSettings(store: IOSVaultPresentationStore(directory: root)) { _ in 0 }
    XCTAssertTrue(try cold.read().get(), "Pre-durable failure preserves the previously acknowledged preference")
    armed = false
    XCTAssertFalse(try settings.set(false).get(), "Only explicit retry clears this process's setting fault")
    XCTAssertFalse(policy)
  }

  func testSettingWireRequiresExactVersionIntegerAndBoolean() {
    XCTAssertEqual(IOSPresentationRequest.oneTimeAddressVerificationSet(["version": 1, "enabled": true]), true)
    XCTAssertEqual(IOSPresentationRequest.oneTimeAddressVerificationSet(["version": 1, "enabled": false]), false)
    for value: [String: Any] in [
      ["version": true, "enabled": true], ["version": 1.0, "enabled": true],
      ["version": 1, "enabled": 1], ["version": 1, "enabled": "true"],
      ["version": 1], ["version": 1, "enabled": true, "extra": false],
    ] { XCTAssertNil(IOSPresentationRequest.oneTimeAddressVerificationSet(value)) }
    XCTAssertEqual(IOSVaultFailure.oneTimeAddressVerificationDisabled.channelCode,
                   "one_time_address_verification_disabled")
  }
}


extension PresentationPreferencesTests {
  func testIdleActivityBudgetExpiresWithoutClosingLogicalOwners() {
    var now: TimeInterval = 0, disabled = false, active = true
    var timers: [() -> Void] = []
    let idle = IOSIdlePreferenceController(read: { disabled }, write: { disabled = $0 },
      clock: { now }, schedule: { _, callback in timers.append(callback); return {} }, foreground: { active })
    XCTAssertTrue(idle.begin(owner: "request")); XCTAssertTrue(disabled)
    now = 60
    XCTAssertTrue(idle.begin(owner: "request"))
    XCTAssertTrue(idle.begin(owner: "qr"))
    now = 120; timers.last?(); XCTAssertFalse(disabled)
    // A deliberate input can reacquire only the grant, on the still-live owners.
    idle.noteUserActivity(); XCTAssertTrue(disabled)
    active = false; now = 180; idle.noteUserActivity()
    now = 240; timers.last?(); XCTAssertFalse(disabled)
    XCTAssertTrue(idle.end(owner: "request")); XCTAssertTrue(idle.end(owner: "qr"))
    idle.noteUserActivity(); XCTAssertFalse(disabled)
  }

  func testIdleStaleTimerCannotExpireReplacementAndRestoresPriorState() {
    var now: TimeInterval = 0, disabled = false
    var timers: [() -> Void] = []
    let idle = IOSIdlePreferenceController(read: { disabled }, write: { disabled = $0 },
      clock: { now }, schedule: { _, callback in timers.append(callback); return {} }, foreground: { true })
    _ = idle.begin(owner: "old"); let stale = timers.last!
    _ = idle.end(owner: "old"); XCTAssertFalse(disabled)
    now = 10; idle.noteUserActivity(); _ = idle.begin(owner: "new")
    now = 120; stale(); XCTAssertTrue(disabled)
    now = 130; timers.last?(); XCTAssertFalse(disabled)
    disabled = true // An external owner changes idle state after our grant expired.
    _ = idle.end(owner: "new"); XCTAssertTrue(disabled)
    idle.noteUserActivity(); _ = idle.begin(owner: "prior-on")
    now = 250; timers.last?(); XCTAssertTrue(disabled)
    XCTAssertTrue(idle.end(owner: "prior-on")); XCTAssertTrue(disabled)
  }
}


extension PresentationPreferencesTests {
  func testSecretWakeSurvivesTimedExpiryWithoutRefillingTheTimedOwner() {
    var now: TimeInterval = 0, disabled = false
    var timers: [() -> Void] = []
    let idle = IOSIdlePreferenceController(read: { disabled }, write: { disabled = $0 },
      clock: { now }, schedule: { _, callback in timers.append(callback); return {} }, foreground: { true })
    XCTAssertTrue(idle.begin(owner: "request"))
    now = 30; idle.beginSecret(owner: "recovery")
    now = 120; timers.last?(); XCTAssertTrue(disabled)
    now = 1000; XCTAssertTrue(disabled)
    XCTAssertTrue(idle.endSecret(owner: "recovery")); XCTAssertFalse(disabled)
    XCTAssertTrue(idle.end(owner: "request")); XCTAssertFalse(disabled)
  }

  func testEndingSecretWakePreservesLiveTimedGrantAndRejectsOldRelease() {
    var now: TimeInterval = 0, disabled = false
    var timers: [() -> Void] = []
    let idle = IOSIdlePreferenceController(read: { disabled }, write: { disabled = $0 },
      clock: { now }, schedule: { _, callback in timers.append(callback); return {} }, foreground: { true })
    idle.beginSecret(owner: "old"); XCTAssertTrue(timers.isEmpty)
    XCTAssertTrue(idle.begin(owner: "request"))
    now = 20; idle.beginSecret(owner: "new")
    XCTAssertTrue(idle.endSecret(owner: "old")); XCTAssertTrue(disabled)
    XCTAssertFalse(idle.endSecret(owner: "old")); XCTAssertTrue(disabled)
    now = 40; XCTAssertTrue(idle.endSecret(owner: "new")); XCTAssertTrue(disabled)
    now = 120; timers.last?(); XCTAssertFalse(disabled)
    XCTAssertTrue(idle.end(owner: "request"))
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
