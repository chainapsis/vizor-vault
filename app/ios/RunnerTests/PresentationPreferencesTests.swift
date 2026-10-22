import Flutter
import XCTest
@testable import Runner

final class PresentationPreferencesTests: XCTestCase {
  func testOneCustodyPresentationPreservesNameBackupAndUnownedDirectories() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = IOSVaultNamespace.directory(root, name: "vault-presentation-v1")
    XCTAssertEqual(directory, root.appendingPathComponent("vault-presentation-v1", isDirectory: true))
    let unowned = root.appendingPathComponent("testnet", isDirectory: true)
    try FileManager.default.createDirectory(at: unowned, withIntermediateDirectories: true)
    let sentinel = unowned.appendingPathComponent("unowned")
    try Data([7]).write(to: sentinel)
    let first = IOSVaultPresentationStore(directory: directory, random: { Data(repeating: 1, count: 32) })
    let identity = try first.bindFresh(setup: try IOSVaultSetupMetadata(origin: .created, month: "2026-10"))
    _ = try first.writeName(identity: identity, value: "My wallet")
    let reopened = IOSVaultPresentationStore(directory: directory)
    XCTAssertEqual(try reopened.bootstrapExisting(), identity)
    XCTAssertEqual(try reopened.readName(identity: identity), "My wallet")
    XCTAssertEqual(try reopened.readSetup(identity: identity)?.month, "2026-10")
    try reopened.clear()
    XCTAssertNil(try first.openExisting())
    XCTAssertEqual(try Data(contentsOf: sentinel), Data([7]))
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

  func testFreshIdentityCannotInheritAnotherGenerationName() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    var counter: UInt8 = 1
    let store = IOSVaultPresentationStore(directory: root) {
      defer { counter &+= 1 }; return Data(repeating: counter, count: 32)
    }
    let first = try store.bindFresh(setup: try IOSVaultSetupMetadata(
      origin: .created, month: "2026-10"))
    XCTAssertEqual(try store.writeName(identity: first, value: "First"), "First")
    XCTAssertEqual(try store.readSetup(identity: first), try IOSVaultSetupMetadata(
      origin: .created, month: "2026-10"))
    let second = try store.bindFresh()
    XCTAssertNil(try store.readName(identity: second))
    XCTAssertNil(try store.readSetup(identity: second))
    XCTAssertThrowsError(try store.readName(identity: first))
    XCTAssertEqual(try store.writeName(identity: second, value: "Ronin"), "Ronin")
    XCTAssertEqual(try store.readName(identity: second), "Ronin")
  }

  func testRestoredSetupSurvivesRestartAndClearRemovesIt() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let generation = Data(repeating: 7, count: 32)
    let store = IOSVaultPresentationStore(directory: root, random: { generation })
    let identity = try store.bindFresh(setup: try IOSVaultSetupMetadata(
      origin: .restored, month: "2026-09"))
    let reopened = IOSVaultPresentationStore(directory: root, random: { Data(repeating: 8, count: 32) })
    let existing = try XCTUnwrap(reopened.openExisting())
    XCTAssertEqual(existing, identity)
    XCTAssertEqual(try reopened.readSetup(identity: existing), try IOSVaultSetupMetadata(
      origin: .restored, month: "2026-09"))
    XCTAssertEqual(try reopened.openExisting()?.network, .mainnet)
    try reopened.clear()
    XCTAssertNil(try reopened.openExisting())
    XCTAssertTrue((try FileManager.default.contentsOfDirectory(atPath: root.path)).isEmpty)
  }

  func testSetupUnlinkFailureCannotBlockClearOrReattachToFreshIdentity() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    var counter: UInt8 = 21
    let random = { () throws -> Data in defer { counter &+= 1 }; return Data(repeating: counter, count: 32) }
    let initial = IOSVaultPresentationStore(directory: root, random: random)
    let previous = try initial.bindFresh(setup: try IOSVaultSetupMetadata(
      origin: .restored, month: "2026-09"))
    XCTAssertEqual(try initial.writeName(identity: previous, value: "Previous"), "Previous")
    let setup = root.appendingPathComponent("setup-metadata.v1")
    let alias = root.appendingPathComponent("account-name.v1")
    let failing = IOSVaultPresentationStore(directory: root, removeItem: { url in
      if url.lastPathComponent == setup.lastPathComponent { throw CocoaError(.fileWriteNoPermission) }
      try FileManager.default.removeItem(at: url)
    }, random: random)

    XCTAssertNoThrow(try failing.clear())
    XCTAssertNil(try failing.openExisting())
    XCTAssertFalse(FileManager.default.fileExists(atPath: alias.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: setup.path))

    let current = try failing.bindFresh()
    XCTAssertThrowsError(try failing.readSetup(identity: current))
    XCTAssertThrowsError(try failing.readSetup(identity: previous))
    let replacement = try failing.bindFresh(setup: try IOSVaultSetupMetadata(
      origin: .created, month: "2026-10"))
    XCTAssertEqual(try failing.readSetup(identity: replacement), try IOSVaultSetupMetadata(
      origin: .created, month: "2026-10"))
  }

  func testRequiredIdentityAndAliasUnlinkFailuresRemainFatal() throws {
    for blocked in ["identity.v1", "account-name.v1"] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
      let initial = IOSVaultPresentationStore(directory: root) { Data(repeating: 31, count: 32) }
      let identity = try initial.bindFresh(setup: try IOSVaultSetupMetadata(
        origin: .created, month: "2026-10"))
      XCTAssertEqual(try initial.writeName(identity: identity, value: "Bound"), "Bound")
      let failing = IOSVaultPresentationStore(directory: root, removeItem: { url in
        if url.lastPathComponent == blocked { throw CocoaError(.fileWriteNoPermission) }
        try FileManager.default.removeItem(at: url)
      })

      XCTAssertThrowsError(try failing.clear(), "Expected required \(blocked) failure")
      if blocked == "identity.v1" {
        XCTAssertEqual(try failing.openExisting(), identity)
        XCTAssertEqual(try failing.readSetup(identity: identity), try IOSVaultSetupMetadata(
          origin: .created, month: "2026-10"))
      } else {
        XCTAssertNil(try failing.openExisting())
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(blocked).path))
      }
    }
  }

  func testSetupMonthIsLocalCanonicalAndRejectsInvalidValues() throws {
    let timeZone = TimeZone(secondsFromGMT: 9 * 3600)!
    let date = Date(timeIntervalSince1970: 1_767_197_400)
    XCTAssertEqual(IOSVaultSetupMonth.local(date: date, timeZone: timeZone), "2026-01")
    XCTAssertTrue(IOSVaultSetupMonth.isCanonical("2026-01"))
    XCTAssertFalse(IOSVaultSetupMonth.isCanonical("2026-13"))
    XCTAssertFalse(IOSVaultSetupMonth.isCanonical("＋026-01"))
    XCTAssertThrowsError(try IOSVaultSetupMetadata(origin: .created, month: "2026-1"))
  }

  func testCorruptSetupRecordIsUnavailable() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = IOSVaultPresentationStore(directory: root) { Data(repeating: 4, count: 32) }
    let identity = try store.bindFresh(setup: try IOSVaultSetupMetadata(
      origin: .created, month: "2026-10"))
    let setup = root.appendingPathComponent("setup-metadata.v1")
    var bytes = try Data(contentsOf: setup)
    bytes[42] ^= 1
    try bytes.write(to: setup, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: setup.path)

    XCTAssertThrowsError(try store.readSetup(identity: identity))
  }

  func testPreviousGenerationSetupRecordCannotReplayIntoFreshVault() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    var counter: UInt8 = 5
    let store = IOSVaultPresentationStore(directory: root) {
      defer { counter &+= 1 }; return Data(repeating: counter, count: 32)
    }
    let previous = try store.bindFresh(setup: try IOSVaultSetupMetadata(
      origin: .restored, month: "2026-09"))
    let setup = root.appendingPathComponent("setup-metadata.v1")
    let replay = try Data(contentsOf: setup)
    let current = try store.bindFresh(setup: try IOSVaultSetupMetadata(
      origin: .created, month: "2026-10"))
    XCTAssertNotEqual(previous, current)
    try replay.write(to: setup, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: setup.path)

    XCTAssertThrowsError(try store.readSetup(identity: current))
  }

  func testStrictRequestParsersAcceptFoundationCodecTypesWithoutCoercion() {
    let id = String(repeating: "a", count: 64)
    XCTAssertTrue(IOSPresentationRequest.read(["version": 1]))
    XCTAssertFalse(IOSPresentationRequest.read(["version": true]))
    XCTAssertFalse(IOSPresentationRequest.read(["version": 1.0]))
    XCTAssertFalse(IOSPresentationRequest.read(["version": 1, "extra": 1]))
    XCTAssertEqual(IOSPresentationRequest.write(["version": 1, "name": "Local"]), "Local")
    XCTAssertNil(IOSPresentationRequest.write(["version": 1, "name": "Local", "approved": true]))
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
    XCTAssertEqual(IOSPresentationRequest.write(roundTrip(["version": 1, "name": "Local"])), "Local")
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
