import Flutter
import XCTest
import CryptoKit
import Darwin
@testable import Runner

final class PresentationPreferencesTests: XCTestCase {
  func testAvatarAllFifteenChoicesReopenWithoutChangingNameSetupOrQrPreference() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = IOSVaultPresentationStore(directory: root, random: { Data(repeating: 1, count: 32) })
    let identity = try store.bindFresh(setup: IOSVaultSetupMetadata(origin: .created, month: "2026-10"))
    _ = try store.writeName(identity: identity, value: "Public wallet")
    _ = store.enableQrAutoClose()
    let preserved = try ["identity.v1", "account-name.v1", "setup-metadata.v1", "qr-auto-close.v1"].map {
      ($0, try Data(contentsOf: root.appendingPathComponent($0)))
    }
    XCTAssertNil(try store.readAvatar(identity: identity))
    for avatar in IOSVaultAvatar.allCases {
      XCTAssertEqual(try store.writeAvatar(identity: identity, value: avatar), avatar)
      XCTAssertEqual(try IOSVaultPresentationStore(directory: root).readAvatar(identity: identity), avatar)
    }
    for (name, data) in preserved { XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(name)), data) }
    XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.hasSuffix(".tmp") })
  }

  func testAvatarUnlinkFailureCannotBlockFreshIdentityOrRemoval() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    var generation: UInt8 = 1
    let store = IOSVaultPresentationStore(directory: root, removeItem: { url in
      if url.lastPathComponent == "account-avatar" { throw IOSPresentationFailure.storage }
      try FileManager.default.removeItem(at: url)
    }, random: { Data(repeating: generation, count: 32) })
    let first = try store.bindFresh(); _ = try store.writeAvatar(identity: first, value: .profile03)
    generation = 2; let second = try store.bindFresh()
    XCTAssertNil(try store.readAvatar(identity: second))
    XCTAssertThrowsError(try store.readAvatar(identity: first))
    XCTAssertThrowsError(try store.writeAvatar(identity: first, value: .profile01))
    _ = try store.writeAvatar(identity: second, value: .profile06)
    try store.clear(); XCTAssertNil(try store.openExisting())
    generation = 3; let third = try store.bindFresh()
    XCTAssertNil(try store.readAvatar(identity: third))
  }

  func testAvatarRejectsMalformedOversizedAndNonAsciiRecordsButCanReplaceCorruptMetadata() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = IOSVaultPresentationStore(directory: root)
    let identity = try store.bindFresh(); _ = try store.writeAvatar(identity: identity, value: .profile01)
    let path = root.appendingPathComponent("account-avatar")
    let valid = try Data(contentsOf: path)
    var unknown = valid; unknown[41] = 255
    unknown.replaceSubrange(42..<74, with: Data(SHA256.hash(data: unknown.prefix(42))))
    var corrupt = valid; corrupt[5] ^= 1
    for bytes in [Data(), Data(valid.dropLast()), valid + Data([0]), Data(repeating: 0, count: 81), corrupt, unknown] {
      try bytes.write(to: path)
      XCTAssertThrowsError(try store.readAvatar(identity: identity))
    }
    _ = try store.writeAvatar(identity: identity, value: .profile05)
    XCTAssertEqual(try store.readAvatar(identity: identity), .profile05)
  }

  func testUnlistedBoundedAvatarIdsReadAsNoneWithoutRewritingAndRequireExplicitCurrentSave() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = IOSVaultPresentationStore(directory: root)
    let identity = try store.bindFresh(setup: IOSVaultSetupMetadata(origin: .restored, month: "2026-10"))
    _ = try store.writeName(identity: identity, value: "Public account")
    let name = try Data(contentsOf: root.appendingPathComponent("account-name.v1"))
    let path = root.appendingPathComponent("account-avatar")
    _ = try store.writeAvatar(identity: identity, value: .profile01)
    for raw in ["x", "16", "next", "future-x"] {
      var record = Data("VZAVATR1".utf8) + identity.generation + Data(raw.utf8)
      record += Data(SHA256.hash(data: record))
      try record.write(to: path)
      XCTAssertNil(try store.readAvatar(identity: identity))
      XCTAssertNil(try IOSVaultPresentationStore(directory: root).readAvatar(identity: identity))
      XCTAssertEqual(try Data(contentsOf: path), record)
      XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("account-name.v1")), name)
      XCTAssertEqual(try store.writeAvatar(identity: identity, value: .profile15), .profile15)
      XCTAssertEqual(try store.readAvatar(identity: identity), .profile15)
      XCTAssertEqual(try Data(contentsOf: path).count, 74)
    }
  }

  func testFormerOrdinalMetadataIsRejectedAndExplicitCurrentWriteReplacesIt() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = IOSVaultPresentationStore(directory: root, random: { Data(repeating: 1, count: 32) })
    let identity = try store.bindFresh()
    var former = Data("VZPREFV1".utf8) + Data([1]) + identity.generation + Data([0])
    former += Data(SHA256.hash(data: former))
    let path = root.appendingPathComponent("account-avatar")
    try former.write(to: path)
    var fixtureInfo = stat()
    XCTAssertEqual(lstat(path.path, &fixtureInfo), 0)
    let observation: [String: Any] = [
      "type": Int(fixtureInfo.st_mode & S_IFMT),
      "uid": Int(fixtureInfo.st_uid),
      "nlink": Int(fixtureInfo.st_nlink),
      "mode": Int(fixtureInfo.st_mode & 0o777),
      "publicFixtureOnly": true,
    ]
    let attachment = XCTAttachment(data: try JSONSerialization.data(withJSONObject: observation, options: [.sortedKeys]),
      uniformTypeIdentifier: "public.json")
    attachment.name = "former-avatar-fixture-pre-normalization.json"
    attachment.lifetime = .keepAlways; add(attachment)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
    var normalizedInfo = stat()
    XCTAssertEqual(lstat(path.path, &normalizedInfo), 0)
    XCTAssertEqual(normalizedInfo.st_mode & 0o777, 0o600)
    XCTAssertThrowsError(try store.readAvatar(identity: identity))
    XCTAssertEqual(try store.writeAvatar(identity: identity, value: .profile15), .profile15)
    XCTAssertEqual(try store.readAvatar(identity: identity), .profile15)
    XCTAssertEqual(try Data(contentsOf: path).count, 74)
  }

  func testAvatarRejectsASymlinkedPresentationRootBeforeReadingIdentity() throws {
    let outer = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: outer) }
    let real = outer.appendingPathComponent("real"), proxy = outer.appendingPathComponent("proxy")
    let store = IOSVaultPresentationStore(directory: real)
    let identity = try store.bindFresh(); _ = try store.writeAvatar(identity: identity, value: .profile01)
    try FileManager.default.createSymbolicLink(at: proxy, withDestinationURL: real)
    let unsafe = IOSVaultPresentationStore(directory: proxy)
    XCTAssertThrowsError(try unsafe.avatarIdentity())
    XCTAssertThrowsError(try unsafe.readAvatar(identity: identity))
    XCTAssertThrowsError(try unsafe.writeAvatar(identity: identity, value: .profile03))
    XCTAssertEqual(try store.readAvatar(identity: identity), .profile01)
  }

  func testAvatarRejectsSymlinksDirectoriesAndUnsafePermissions() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = IOSVaultPresentationStore(directory: root)
    let identity = try store.bindFresh()
    let path = root.appendingPathComponent("account-avatar")
    let sentinel = root.appendingPathComponent("sentinel")
    try Data([7]).write(to: sentinel)
    try FileManager.default.createSymbolicLink(at: path, withDestinationURL: sentinel)
    XCTAssertThrowsError(try store.readAvatar(identity: identity))
    XCTAssertThrowsError(try store.writeAvatar(identity: identity, value: .profile01))
    XCTAssertEqual(try Data(contentsOf: sentinel), Data([7]))
    try FileManager.default.removeItem(at: path)
    try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
    XCTAssertThrowsError(try store.readAvatar(identity: identity))
    XCTAssertThrowsError(try store.writeAvatar(identity: identity, value: .profile01))
    try FileManager.default.removeItem(at: path)
    _ = try store.writeAvatar(identity: identity, value: .profile01)
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path.path)
    XCTAssertThrowsError(try store.readAvatar(identity: identity))
    XCTAssertThrowsError(try store.writeAvatar(identity: identity, value: .profile01))
  }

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


private final class AvatarChannelFixture {
  static let session = try! IOSWalletSelectionSession(Data([1, 2, 3, 4, 5, 6, 7, 8]))
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let admission = IOSRustAdmission(), gate = IOSVaultStorageGate(), lifecycle = IOSLifecycleGate()
  let store: IOSVaultPresentationStore
  var context: IOSAvatarContext?
  var inventory = true, storeCalls = 0, inventoryCalls = 0
  var jobs: [() -> Void] = [], replies: [() -> Void] = []
  var outcomes: [Result<[String: Any], IOSPresentationFailure>] = []
  lazy var channel = IOSVaultAvatarChannel(capture: { [unowned self] in
    guard let context, lifecycle.isCurrent(context.foreground) else { return nil }
    return context
  }, admission: admission, gate: gate, inventoryLocked: { [unowned self] in
    inventoryCalls += 1; return inventory
  }, store: { [unowned self] in storeCalls += 1; return store },
    worker: { [unowned self] in jobs.append($0) }, main: { [unowned self] in replies.append($0) })
  init() throws {
    store = IOSVaultPresentationStore(directory: root, random: { Data(repeating: 1, count: 32) })
    _ = try store.bindFresh()
    lifecycle.didBecomeActive(); setContext()
  }
  deinit { try? FileManager.default.removeItem(at: root) }
  func setContext(network: IOSVaultNetwork = .mainnet, epoch: UInt64 = 1, kind: IOSAvatarContext.Kind = .base) {
    context = IOSAvatarContext(network: network, networkEpoch: epoch, kind: kind,
      foreground: lifecycle.ticketIfActive()!, admission: admission.ticket(),
      session: kind == .base ? Self.session : nil)
  }
  @discardableResult func call(_ method: String = "vaultAvatarRead", _ arguments: Any = ["version": 2]) -> Bool {
    channel.handle(method: method, arguments: arguments) { [unowned self] in outcomes.append($0) }
  }
  func finish() { jobs.removeFirst()(); replies.removeFirst()() }
}

final class AvatarChannelTests: XCTestCase {
  func testUnlistedIdPublishesNullAndStorageFailureCannotAcknowledgeUntilExplicitSave() throws {
    let fixture = try AvatarChannelFixture()
    let identity = try XCTUnwrap(fixture.store.openExisting())
    _ = try fixture.store.writeName(identity: identity, value: "Public account")
    let name = try Data(contentsOf: fixture.root.appendingPathComponent("account-name.v1"))
    let path = fixture.root.appendingPathComponent("account-avatar")
    _ = try fixture.store.writeAvatar(identity: identity, value: .profile01)
    var record = Data("VZAVATR1".utf8) + identity.generation + Data("next".utf8)
    record += Data(SHA256.hash(data: record)); try record.write(to: path)
    fixture.call(); fixture.finish()
    XCTAssertTrue(try fixture.outcomes.last?.get()["avatar"] is NSNull)
    XCTAssertEqual(try Data(contentsOf: path), record)
    try FileManager.default.removeItem(at: path)
    try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
    fixture.call(); fixture.finish()
    if case .failure(.storage)? = fixture.outcomes.last {} else { XCTFail("Expected storage failure") }
    fixture.call("vaultAvatarWrite", [
      "version": 2, "avatar": "15", "session": AvatarChannelFixture.session.wire,
    ]); fixture.finish()
    if case .failure(.storage)? = fixture.outcomes.last {} else { XCTFail("Expected storage failure") }
    try FileManager.default.removeItem(at: path)
    fixture.call("vaultAvatarWrite", [
      "version": 2, "avatar": "15", "session": AvatarChannelFixture.session.wire,
    ]); fixture.finish()
    XCTAssertEqual(try fixture.outcomes.last?.get()["avatar"] as? String, "15")
    XCTAssertEqual(try Data(contentsOf: fixture.root.appendingPathComponent("account-name.v1")), name)
  }
  func testExactArgumentsAreValidatedBeforeAnyNativeContextOrStoreWork() throws {
    let fixture = try AvatarChannelFixture()
    XCTAssertFalse(fixture.call("other"))
    for arguments: [String: Any] in [
      ["version": true, "avatar": "01", "session": AvatarChannelFixture.session.wire],
      ["version": 2.0, "avatar": "01", "session": AvatarChannelFixture.session.wire],
      ["version": 1, "avatar": "01", "session": AvatarChannelFixture.session.wire],
      ["version": 2, "avatar": "../01", "session": AvatarChannelFixture.session.wire],
      ["version": 2, "avatar": "", "session": AvatarChannelFixture.session.wire],
      ["version": 2, "avatar": NSNull(), "session": AvatarChannelFixture.session.wire],
      ["version": 2, "avatar": "other", "session": AvatarChannelFixture.session.wire],
      ["version": 2, "avatar": "01", "session": "0102030405060708", "network": 0],
    ] {
      XCTAssertTrue(fixture.call("vaultAvatarWrite", arguments))
      if case .failure(.invalid)? = fixture.outcomes.last {} else { XCTFail("Expected invalid arguments") }
    }
    XCTAssertEqual(fixture.storeCalls, 0); XCTAssertEqual(fixture.inventoryCalls, 0)
  }

  func testStaleSessionRejectsBeforeAnyStoreOrInventoryWork() throws {
    let fixture = try AvatarChannelFixture()
    XCTAssertTrue(fixture.call("vaultAvatarWrite", [
      "version": 2, "avatar": "03", "session": "0807060504030201",
    ]))
    if case .failure(.unavailable)? = fixture.outcomes.last {} else {
      XCTFail("A stale selected-wallet session must reject")
    }
    XCTAssertEqual(fixture.storeCalls, 0)
    XCTAssertEqual(fixture.inventoryCalls, 0)
    XCTAssertTrue(fixture.jobs.isEmpty)
  }

  func testAllFifteenChoicesAcknowledgeOnlyAfterPersistenceAndShareTheBaseGenerationAcrossNetworks() throws {
    let fixture = try AvatarChannelFixture()
    for avatar in IOSVaultAvatar.allCases {
      fixture.call("vaultAvatarWrite", [
        "version": 2, "avatar": avatar.rawValue,
        "session": AvatarChannelFixture.session.wire,
      ])
      let before = fixture.outcomes.count
      XCTAssertEqual(fixture.jobs.count, 1); XCTAssertFalse(fixture.gate.hasForeignOwner(nil))
      XCTAssertThrowsError(try fixture.gate.reserveRemoval())
      fixture.finish(); XCTAssertEqual(fixture.outcomes.count, before + 1)
      let reply = try fixture.outcomes.last!.get()
      XCTAssertEqual(Set(reply.keys), ["version", "network", "avatar", "session"])
      XCTAssertEqual(reply["version"] as? Int, 2); XCTAssertEqual(reply["network"] as? Int, 0)
      XCTAssertEqual(reply["session"] as? String, AvatarChannelFixture.session.wire)
      XCTAssertEqual(reply["avatar"] as? String, avatar.rawValue)
      fixture.setContext(network: .testnet, epoch: 2)
      fixture.call(); fixture.finish()
      let testnet = try fixture.outcomes.last!.get()
      XCTAssertEqual(testnet["network"] as? Int, 1); XCTAssertEqual(testnet["avatar"] as? String, avatar.rawValue)
      fixture.setContext()
    }
    XCTAssertFalse(fixture.gate.hasCleanupFault)
    let owner = try fixture.gate.reserveOwner(); owner.close()
  }

  func testHiddenAndUnavailableNeverObtainBaseStoreOrInspectInventory() throws {
    let fixture = try AvatarChannelFixture(); fixture.setContext(network: .testnet, kind: .hidden)
    fixture.call(); let value = try fixture.outcomes.last!.get()
    XCTAssertTrue(value["avatar"] is NSNull); XCTAssertEqual(value["network"] as? Int, 1)
    fixture.call("vaultAvatarWrite", [
      "version": 2, "avatar": "01", "session": AvatarChannelFixture.session.wire,
    ])
    if case .failure(.unavailable)? = fixture.outcomes.last {} else { XCTFail("Hidden write must fail") }
    fixture.context = nil; fixture.call()
    if case .failure(.unavailable)? = fixture.outcomes.last {} else { XCTFail("Unavailable must fail") }
    XCTAssertEqual(fixture.storeCalls, 0); XCTAssertEqual(fixture.inventoryCalls, 0); XCTAssertTrue(fixture.jobs.isEmpty)
    XCTAssertFalse(fixture.gate.hasCleanupFault)
  }

  func testLateContextNetworkForegroundAndAdmissionCannotPublishOrWrite() throws {
    for mutation in 0..<4 {
      let fixture = try AvatarChannelFixture()
      let identity = try XCTUnwrap(fixture.store.openExisting())
      _ = try fixture.store.writeAvatar(identity: identity, value: .profile01)
      fixture.call("vaultAvatarWrite", [
        "version": 2, "avatar": "03", "session": AvatarChannelFixture.session.wire,
      ])
      fixture.jobs.removeFirst()()
      switch mutation {
      case 0: fixture.setContext(kind: .hidden)
      case 1: fixture.setContext(network: .testnet, epoch: 2)
      case 2: fixture.lifecycle.didBecomeInactive()
      default: fixture.admission.transition { }
      }
      fixture.replies.removeFirst()()
      if case .failure(.unavailable)? = fixture.outcomes.last {} else { XCTFail("Late state must reject") }
      XCTAssertEqual(try fixture.store.readAvatar(identity: identity), .profile01)
      XCTAssertFalse(fixture.gate.hasCleanupFault)
      let owner = try fixture.gate.reserveOwner(); owner.close()
    }
  }

  func testLateGenerationDoesNotMutateTheReplacementAndInventoryFailureRemainsPresentationOnly() throws {
    let fixture = try AvatarChannelFixture()
    fixture.call("vaultAvatarWrite", [
      "version": 2, "avatar": "03", "session": AvatarChannelFixture.session.wire,
    ])
    fixture.jobs.removeFirst()()
    let replacement = IOSVaultPresentationStore(directory: fixture.root, random: { Data(repeating: 2, count: 32) })
    let identity = try replacement.bindFresh(); _ = try replacement.writeAvatar(identity: identity, value: .profile06)
    fixture.replies.removeFirst()()
    if case .failure(.unavailable)? = fixture.outcomes.last {} else { XCTFail("Generation must reject") }
    XCTAssertEqual(try replacement.readAvatar(identity: identity), .profile06)
    fixture.inventory = false; fixture.call(); fixture.finish()
    if case .failure(.unavailable)? = fixture.outcomes.last {} else { XCTFail("Unlocked inventory must reject") }
    XCTAssertFalse(fixture.gate.hasCleanupFault)
    let owner = try fixture.gate.reserveOwner(); owner.close()
  }

  func testAbsentGenerationBootstrapsAndCorruptionNeverPoisonsCustody() throws {
    let fixture = try AvatarChannelFixture(); try fixture.store.clear()
    fixture.call(); fixture.finish()
    XCTAssertTrue(try fixture.outcomes.last!.get()["avatar"] is NSNull)
    let identity = try XCTUnwrap(fixture.store.openExisting())
    _ = try fixture.store.writeAvatar(identity: identity, value: .profile01)
    try Data([0]).write(to: fixture.root.appendingPathComponent("account-avatar"))
    fixture.call(); fixture.finish()
    if case .failure(.storage)? = fixture.outcomes.last {} else { XCTFail("Corruption must reject") }
    XCTAssertFalse(fixture.gate.hasCleanupFault)
    let owner = try fixture.gate.reserveOwner(); owner.close()
  }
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

  func testMissingIsOffAndExplicitOnPersistsAcrossColdBootstrapAndWalletClear() throws {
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
    _ = try store.bindFresh()
    try store.clear()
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


private final class DroppedHomeImageDefaults: UserDefaults {
  var readback: Any?
  override func set(_ value: Any?, forKey defaultName: String) {}
  override func object(forKey defaultName: String) -> Any? { readback }
}

final class AppHomeImageTests: XCTestCase {
  func testAppHomeImageParsesOnlyExactVersionShapeAndKnownIds() {
    XCTAssertEqual(IOSAppHomeImage.allCases.map(\.rawValue),
      ["letter", "ronin", "dragon", "warden", "seer", "stamp"])
    XCTAssertEqual(IOSAppHomeImageCommand.parse(method: "vaultHomeImageRead", arguments: ["version": 1]), .read)
    for image in IOSAppHomeImage.allCases {
      XCTAssertEqual(IOSAppHomeImageCommand.parse(method: "vaultHomeImageWrite",
        arguments: ["version": 1, "homeImage": image.rawValue]), .write(image))
    }
    for arguments: [String: Any] in [[:], ["version": true], ["version": 1.0],
      ["version": "1"], ["version": 1, "homeImage": "letter"], ["version": 1, "network": 0]] {
      XCTAssertNil(IOSAppHomeImageCommand.parse(method: "vaultHomeImageRead", arguments: arguments))
    }
    for arguments: [String: Any] in [["version": 1], ["version": true, "homeImage": "letter"],
      ["version": 1.0, "homeImage": "letter"], ["version": 1, "homeImage": "LETTER"],
      ["version": 1, "homeImage": "01"], ["version": 1, "homeImage": NSNull()],
      ["version": 1, "homeImage": "other"], ["version": 1, "homeImage": "camp"],
      ["version": 1, "homeImage": "camp", "network": 1]] {
      XCTAssertNil(IOSAppHomeImageCommand.parse(method: "vaultHomeImageWrite", arguments: arguments))
    }
    XCTAssertNil(IOSAppHomeImageCommand.parse(method: "other", arguments: ["version": 1]))
  }

  func testAppHomeImageAbsentDefaultsToLetterWithExactlyTwoReplyFields() throws {
    let suite = "public-home-image-" + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let reply = try IOSAppHomeImageCommand.read.apply(to: IOSAppHomeImageStore(defaults: defaults))
    XCTAssertEqual(Set(reply.keys), ["version", "homeImage"])
    XCTAssertEqual(reply["version"] as? Int, 1); XCTAssertEqual(reply["homeImage"] as? String, "letter")
    XCTAssertNil(defaults.object(forKey: IOSAppHomeImageStore.key))
    XCTAssertEqual(IOSAppHomeImageStore.key, "vault_ui_home_art")
  }

  func testAppHomeImageEveryChoiceReopensWithConfirmedReadbackAndNoNetworkInAck() throws {
    let suite = "public-home-image-" + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    for image in IOSAppHomeImage.allCases {
      let reply = try IOSAppHomeImageCommand.write(image).apply(to: IOSAppHomeImageStore(defaults: defaults))
      XCTAssertEqual(Set(reply.keys), ["version", "homeImage"])
      XCTAssertEqual(reply["version"] as? Int, 1); XCTAssertEqual(reply["homeImage"] as? String, image.rawValue)
      let reopened = try XCTUnwrap(UserDefaults(suiteName: suite))
      XCTAssertEqual(try IOSAppHomeImageStore(defaults: reopened).read(), image)
      XCTAssertEqual(reopened.object(forKey: IOSAppHomeImageStore.key) as? String, image.rawValue)
    }
  }

  func testAppHomeImageUnknownAndCorruptPreferencesFailUntilExplicitKnownSave() throws {
    let suite = "public-home-image-" + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = IOSAppHomeImageStore(defaults: defaults)
    for value: Any in ["camp", "other", "LETTER", "", 1, true, Data([7]), ["letter"], ["homeImage": "letter"]] {
      defaults.set(value, forKey: IOSAppHomeImageStore.key)
      XCTAssertThrowsError(try IOSAppHomeImageCommand.read.apply(to: store))
    }
    XCTAssertEqual(try store.write(.seer), .seer)
    XCTAssertEqual(try store.read(), .seer)
  }

  func testAppHomeImageAndThemeDoNotChangeEachOthersKeys() throws {
    let suite = "public-home-image-" + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let theme = IOSAppAppearanceStore(defaults: defaults), image = IOSAppHomeImageStore(defaults: defaults)
    XCTAssertTrue(theme.write(.dark))
    _ = try image.write(.ronin)
    XCTAssertEqual(theme.read(), .dark)
    XCTAssertEqual(defaults.object(forKey: IOSAppAppearanceStore.key) as? String, "dark")
    XCTAssertTrue(theme.write(.light))
    XCTAssertEqual(try image.read(), .ronin)
  }

  func testAppHomeImageSurvivesUnrelatedPresentationRestoreGenerationAndClear() throws {
    let suite = "public-home-image-" + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let image = IOSAppHomeImageStore(defaults: defaults), vault = IOSVaultPresentationStore(directory: root)
    _ = try vault.bindFresh()
    _ = try image.write(.stamp)
    _ = try vault.bindFresh(setup: IOSVaultSetupMetadata(origin: .restored, month: "2026-10"))
    XCTAssertEqual(try image.read(), .stamp)
    try vault.clear()
    XCTAssertEqual(try image.read(), .stamp)
    _ = try vault.bindFresh()
    XCTAssertEqual(try image.read(), .stamp)
    XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("home-image").path))
  }

  func testAppHomeImageDroppedOrMismatchedWriteCannotPublishAckIncludingAbsentLetter() throws {
    let suite = "public-home-image-" + UUID().uuidString
    let defaults = try XCTUnwrap(DroppedHomeImageDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = IOSAppHomeImageStore(defaults: defaults)
    XCTAssertEqual(try store.read(), .letter)
    for image in IOSAppHomeImage.allCases {
      XCTAssertThrowsError(try IOSAppHomeImageCommand.write(image).apply(to: store))
    }
    defaults.readback = "other"
    XCTAssertThrowsError(try IOSAppHomeImageCommand.write(.ronin).apply(to: store))
    defaults.readback = "stamp"
    XCTAssertThrowsError(try IOSAppHomeImageCommand.write(.letter).apply(to: store))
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
