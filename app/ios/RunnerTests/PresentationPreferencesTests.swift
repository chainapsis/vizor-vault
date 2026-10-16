import Flutter
import XCTest
@testable import Runner

final class PresentationPreferencesTests: XCTestCase {
  func testAccountNameRejectsControlsBidiNonNFCAndBounds() {
    XCTAssertEqual(IOSVaultAccountName.canonical("Vault One"), "Vault One")
    XCTAssertEqual(IOSVaultAccountName.canonical(""), "")
    XCTAssertNil(IOSVaultAccountName.canonical(" padded "))
    XCTAssertNil(IOSVaultAccountName.canonical("line\nbreak"))
    XCTAssertNil(IOSVaultAccountName.canonical("left\u{202E}right"))
    XCTAssertNil(IOSVaultAccountName.canonical("e\u{0301}"))
    XCTAssertNil(IOSVaultAccountName.canonical(String(repeating: "a", count: 129)))
  }

  func testFreshIdentityCannotInheritOldAliasAndAdoptionPreservesCurrentAlias() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    var counter: UInt8 = 1
    let store = IOSVaultPresentationStore(directory: root) {
      defer { counter &+= 1 }; return Data(repeating: counter, count: 32)
    }
    let first = try store.bindFresh(network: .testnet, setup: try IOSVaultSetupMetadata(
      origin: .created, month: "2026-10"))
    XCTAssertEqual(try store.writeName(identity: first, value: "First"), "First")
    XCTAssertEqual(try store.readSetup(identity: first), try IOSVaultSetupMetadata(
      origin: .created, month: "2026-10"))
    let second = try store.bindFresh(network: .testnet)
    XCTAssertNil(try store.readName(identity: second))
    XCTAssertNil(try store.readSetup(identity: second))
    XCTAssertThrowsError(try store.readName(identity: first))
    XCTAssertEqual(try store.writeName(identity: second, value: "Ronin"), "Ronin")
    let adopted = try store.adopt(second, to: .mainnet)
    XCTAssertEqual(try store.readName(identity: adopted), "Ronin")
    XCTAssertThrowsError(try store.readName(identity: second))
  }

  func testRestoredSetupSurvivesRestartAndAdoptionAndClearRemovesIt() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let generation = Data(repeating: 7, count: 32)
    let store = IOSVaultPresentationStore(directory: root, random: { generation })
    let testnet = try store.bindFresh(network: .testnet, setup: try IOSVaultSetupMetadata(
      origin: .restored, month: "2026-09"))
    let reopened = IOSVaultPresentationStore(directory: root, random: { Data(repeating: 8, count: 32) })
    let existing = try XCTUnwrap(reopened.openExisting(network: .testnet))
    XCTAssertEqual(existing, testnet)
    XCTAssertEqual(try reopened.readSetup(identity: existing), try IOSVaultSetupMetadata(
      origin: .restored, month: "2026-09"))
    let mainnet = try reopened.adopt(existing, to: .mainnet)
    XCTAssertEqual(try reopened.readSetup(identity: mainnet), try IOSVaultSetupMetadata(
      origin: .restored, month: "2026-09"))
    XCTAssertThrowsError(try reopened.readSetup(identity: existing))
    try reopened.clear()
    XCTAssertNil(try reopened.openExisting(network: .mainnet))
    XCTAssertTrue((try FileManager.default.contentsOfDirectory(atPath: root.path)).isEmpty)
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
    let identity = try store.bindFresh(network: .testnet, setup: try IOSVaultSetupMetadata(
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
    let previous = try store.bindFresh(network: .testnet, setup: try IOSVaultSetupMetadata(
      origin: .restored, month: "2026-09"))
    let setup = root.appendingPathComponent("setup-metadata.v1")
    let replay = try Data(contentsOf: setup)
    let current = try store.bindFresh(network: .testnet, setup: try IOSVaultSetupMetadata(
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
}

private final class FakeEffects: IOSQrPresentationEffects {
  struct Snapshot {}
  var begins = 0, ends = 0
  func begin(boostBrightness: Bool) throws -> Snapshot { begins += 1; return Snapshot() }
  func end(_ snapshot: Snapshot) { ends += 1 }
}
