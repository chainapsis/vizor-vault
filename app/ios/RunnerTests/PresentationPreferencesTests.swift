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


private final class AvatarChannelFixture {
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
      foreground: lifecycle.ticketIfActive()!, admission: admission.ticket())
  }
  @discardableResult func call(_ method: String = "vaultAvatarRead", _ arguments: Any = ["version": 1]) -> Bool {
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
    fixture.call("vaultAvatarWrite", ["version": 1, "avatar": "15"]); fixture.finish()
    if case .failure(.storage)? = fixture.outcomes.last {} else { XCTFail("Expected storage failure") }
    try FileManager.default.removeItem(at: path)
    fixture.call("vaultAvatarWrite", ["version": 1, "avatar": "15"]); fixture.finish()
    XCTAssertEqual(try fixture.outcomes.last?.get()["avatar"] as? String, "15")
    XCTAssertEqual(try Data(contentsOf: fixture.root.appendingPathComponent("account-name.v1")), name)
  }
  func testExactArgumentsAreValidatedBeforeAnyNativeContextOrStoreWork() throws {
    let fixture = try AvatarChannelFixture()
    XCTAssertFalse(fixture.call("other"))
    for arguments: [String: Any] in [
      ["version": true, "avatar": "01"], ["version": 1.0, "avatar": "01"],
      ["version": 1, "avatar": "../01"], ["version": 1, "avatar": ""],
      ["version": 1, "avatar": NSNull()], ["version": 1, "avatar": "other"],
      ["version": 1, "avatar": "01", "network": 0],
    ] {
      XCTAssertTrue(fixture.call("vaultAvatarWrite", arguments))
      if case .failure(.invalid)? = fixture.outcomes.last {} else { XCTFail("Expected invalid arguments") }
    }
    XCTAssertEqual(fixture.storeCalls, 0); XCTAssertEqual(fixture.inventoryCalls, 0)
  }

  func testAllFifteenChoicesAcknowledgeOnlyAfterPersistenceAndShareTheBaseGenerationAcrossNetworks() throws {
    let fixture = try AvatarChannelFixture()
    for avatar in IOSVaultAvatar.allCases {
      fixture.call("vaultAvatarWrite", ["version": 1, "avatar": avatar.rawValue])
      let before = fixture.outcomes.count
      XCTAssertEqual(fixture.jobs.count, 1); XCTAssertFalse(fixture.gate.hasForeignOwner(nil))
      XCTAssertThrowsError(try fixture.gate.reserveRemoval())
      fixture.finish(); XCTAssertEqual(fixture.outcomes.count, before + 1)
      let reply = try fixture.outcomes.last!.get()
      XCTAssertEqual(Set(reply.keys), ["version", "network", "avatar"])
      XCTAssertEqual(reply["version"] as? Int, 1); XCTAssertEqual(reply["network"] as? Int, 0)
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
    fixture.call("vaultAvatarWrite", ["version": 1, "avatar": "01"])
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
      fixture.call("vaultAvatarWrite", ["version": 1, "avatar": "03"])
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
    fixture.call("vaultAvatarWrite", ["version": 1, "avatar": "03"])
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
