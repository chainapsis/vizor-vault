import CryptoKit
import Darwin
import Foundation
import Security
import UIKit

struct IOSVaultPresentationIdentity: Equatable {
  let network: IOSVaultNetwork
  let generation: Data
  init(network: IOSVaultNetwork, generation: Data) throws {
    guard network == .mainnet, generation.count == 32 else { throw IOSPresentationFailure.storage }
    self.network = network; self.generation = generation
  }
}

enum IOSPresentationFailure: Error, Equatable { case invalid, unavailable, storage, busy }

enum IOSQrAutoClosePolicy: Equatable { case untimed, timed }

struct IOSQrAutoClosePreferenceObservation: Equatable {
  let policy: IOSQrAutoClosePolicy
  let retryRequired: Bool
  var enabled: Bool { policy == .timed }

  static let off = IOSQrAutoClosePreferenceObservation(policy: .untimed, retryRequired: false)
  static let on = IOSQrAutoClosePreferenceObservation(policy: .timed, retryRequired: false)
  static let unavailable = IOSQrAutoClosePreferenceObservation(policy: .timed, retryRequired: true)
}

enum IOSQrAutoCloseCommitDurability: Equatable { case confirmed, uncertain }

enum IOSQrAutoClosePreferenceCommit: Equatable {
  case committed(IOSQrAutoClosePreferenceObservation, IOSQrAutoCloseCommitDurability)
  case unchanged(IOSQrAutoClosePreferenceObservation)
  case unresolved(IOSQrAutoClosePreferenceObservation)

  var observation: IOSQrAutoClosePreferenceObservation {
    switch self {
    case let .committed(value, _), let .unchanged(value), let .unresolved(value): value
    }
  }
}

enum IOSQrAutoCloseStoreFaultPoint: Equatable { case beforeUnlink, afterUnlink, beforeDirectorySync }

enum IOSOneTimeAddressVerificationCommitDurability: Equatable { case confirmed, uncertain }
enum IOSOneTimeAddressVerificationStoreFaultPoint: Equatable {
  case beforePendingWrite, afterPendingRename, afterValueRename
  case beforeCommitUnlink, beforeCommitDirectorySync
}

enum IOSVaultSetupOrigin: UInt8, Equatable { case created = 0, restored = 1 }

struct IOSVaultSetupMetadata: Equatable {
  let origin: IOSVaultSetupOrigin
  let month: String
  init(origin: IOSVaultSetupOrigin, month: String) throws {
    guard IOSVaultSetupMonth.isCanonical(month) else { throw IOSPresentationFailure.invalid }
    self.origin = origin; self.month = month
  }
}

enum IOSVaultSetupMonth {
  static func local(date: Date = Date(), timeZone: TimeZone = .current) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let parts = calendar.dateComponents([.year, .month], from: date)
    precondition(parts.year != nil && parts.month != nil)
    return String(format: "%04d-%02d", parts.year!, parts.month!)
  }
  static func isCanonical(_ value: String) -> Bool {
    let bytes = Array(value.utf8)
    guard bytes.count == 7, bytes[4] == 45,
          bytes.enumerated().allSatisfy({ index, byte in
            index == 4 || (byte >= 48 && byte <= 57)
          }),
          let year = Int(value.prefix(4)), let month = Int(value.suffix(2)) else { return false }
    return (1...9999).contains(year) && (1...12).contains(month)
  }
}

enum IOSVaultAccountName {
  static let maxUTF8Bytes = 128
  static func canonical(_ value: String) -> String? {
    if value.isEmpty { return "" }
    guard value == value.trimmingCharacters(in: .whitespacesAndNewlines),
          !value.allSatisfy({ $0.isWhitespace }),
          value.precomposedStringWithCanonicalMapping == value,
          value.lengthOfBytes(using: .utf8) <= maxUTF8Bytes else { return nil }
    let rejected = CharacterSet.controlCharacters
      .union(.illegalCharacters).union(.nonBaseCharacters)
    guard value.unicodeScalars.allSatisfy({ scalar in
      !rejected.contains(scalar) && scalar.properties.generalCategory != .format
        && scalar.properties.generalCategory != .privateUse
        && scalar.properties.generalCategory != .unassigned
    }) else { return nil }
    return value
  }
}

enum IOSVaultAvatar: String, CaseIterable {
  case profile01 = "01", profile02 = "02", profile03 = "03", profile04 = "04", profile05 = "05"
  case profile06 = "06", profile07 = "07", profile08 = "08", profile09 = "09", profile10 = "10"
  case profile11 = "11", profile12 = "12", profile13 = "13", profile14 = "14", profile15 = "15"
}

/// Display-only metadata. `bindFresh` replaces the vault generation before an
/// old alias is removed, so interrupted cleanup cannot attach it to a new vault.
final class IOSVaultPresentationStore: IOSQrAutoClosePreferenceStoring, IOSOneTimeAddressVerificationPreferenceStoring {
  private let directory: URL
  private let random: () throws -> Data
  private let removeItem: (URL) throws -> Void
  private let qrFault: (IOSQrAutoCloseStoreFaultPoint) throws -> Void
  private let oneTimeFault: (IOSOneTimeAddressVerificationStoreFaultPoint) throws -> Void
  private var identityURL: URL { directory.appendingPathComponent("identity.v1") }
  private var aliasURL: URL { directory.appendingPathComponent("account-name.v1") }
  private var avatarURL: URL { directory.appendingPathComponent("account-avatar") }
  private var setupURL: URL { directory.appendingPathComponent("setup-metadata.v1") }
  private var qrAutoCloseURL: URL { directory.appendingPathComponent("qr-auto-close.v1") }
  private var oneTimeAddressVerificationURL: URL {
    directory.appendingPathComponent("one-time-address-verification.v1")
  }

  private var oneTimePendingURL: URL { directory.appendingPathComponent("one-time-address-verification.pending") }
  private static let oneTimePending = Data("VZOTPND1".utf8)

  init(directory: URL,
       removeItem: @escaping (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) },
       qrFault: @escaping (IOSQrAutoCloseStoreFaultPoint) throws -> Void = { _ in },
       oneTimeFault: @escaping (IOSOneTimeAddressVerificationStoreFaultPoint) throws -> Void = { _ in },
       random: @escaping () throws -> Data = IOSVaultPresentationStore.randomGeneration) {
    self.directory = directory; self.random = random; self.removeItem = removeItem; self.qrFault = qrFault
    self.oneTimeFault = oneTimeFault
  }

  func readOneTimeAddressVerification() throws -> Bool {
    var info = stat()
    if lstat(directory.path, &info) != 0 {
      if errno == ENOENT { return false }
      throw IOSPresentationFailure.storage
    }
    try validateDirectoryForQrPreference()
    if try read(oneTimePendingURL, maximum: Self.oneTimePending.count) != nil {
      throw IOSPresentationFailure.unavailable
    }
    return try readOneTimeAddressVerificationValue()
  }

  private func readOneTimeAddressVerificationValue() throws -> Bool {
    guard let bytes = try read(oneTimeAddressVerificationURL, maximum: 2) else { return false }
    guard bytes.count == 2, bytes[0] == 1, bytes[1] <= 1 else {
      throw IOSPresentationFailure.storage
    }
    return bytes[1] == 1
  }

  func beginOneTimeAddressVerificationMutation() throws {
    try oneTimeFault(.beforePendingWrite)
    try write(oneTimePendingURL, bytes: Self.oneTimePending,
              afterRename: { try self.oneTimeFault(.afterPendingRename) })
  }

  func writeOneTimeAddressVerification(_ enabled: Bool) throws {
    guard try read(oneTimePendingURL, maximum: Self.oneTimePending.count) == Self.oneTimePending else {
      throw IOSPresentationFailure.storage
    }
    try write(oneTimeAddressVerificationURL, bytes: Data([1, enabled ? 1 : 0]),
              afterRename: { try self.oneTimeFault(.afterValueRename) })
    guard try readOneTimeAddressVerificationValue() == enabled else { throw IOSPresentationFailure.storage }
  }

  func commitOneTimeAddressVerificationMutation() throws -> IOSOneTimeAddressVerificationCommitDurability {
    guard try read(oneTimePendingURL, maximum: Self.oneTimePending.count) == Self.oneTimePending else {
      throw IOSPresentationFailure.storage
    }
    try oneTimeFault(.beforeCommitUnlink)
    guard unlink(oneTimePendingURL.path) == 0 else { throw IOSPresentationFailure.storage }
    // Unlink is the commit point. A later fsync error may restore PENDING on
    // reboot (safe OFF), but must not falsely acknowledge failed/current OFF.
    do {
      try oneTimeFault(.beforeCommitDirectorySync)
      try syncDirectory()
      return .confirmed
    } catch { return .uncertain }
  }

  static func forApp() -> IOSVaultPresentationStore {
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    return IOSVaultPresentationStore(directory: IOSVaultNamespace.directory(
      support, name: "vault-presentation-v1"))
  }

  func bindFresh(setup: IOSVaultSetupMetadata? = nil) throws -> IOSVaultPresentationIdentity {
    let identity = try IOSVaultPresentationIdentity(network: .mainnet, generation: random())
    try write(identityURL, bytes: IdentityCodec.encode(identity))
    try? removeItem(aliasURL)
    try? removeItem(avatarURL)
    try? removeItem(setupURL)
    if let setup { try write(setupURL, bytes: SetupCodec.encode(identity, metadata: setup)) }
    try syncDirectory()
    return identity
  }

  func openExisting() throws -> IOSVaultPresentationIdentity? {
    guard let bytes = try read(identityURL, maximum: IdentityCodec.bytes) else { return nil }
    let identity = try IdentityCodec.decode(bytes)
    return identity.network == .mainnet ? identity : nil
  }

  func bootstrapExisting() throws -> IOSVaultPresentationIdentity {
    try openExisting() ?? bindFresh()
  }

  func readName(identity: IOSVaultPresentationIdentity) throws -> String? {
    try requireCurrent(identity)
    guard let bytes = try read(aliasURL, maximum: AliasCodec.maximumBytes) else { return nil }
    return try AliasCodec.decode(bytes, identity: identity)
  }

  func writeName(identity: IOSVaultPresentationIdentity, value: String) throws -> String? {
    try requireCurrent(identity)
    guard let name = IOSVaultAccountName.canonical(value) else { throw IOSPresentationFailure.invalid }
    if name.isEmpty {
      if FileManager.default.fileExists(atPath: aliasURL.path) { try removeItem(aliasURL) }
      try syncDirectory(); return nil
    }
    try write(aliasURL, bytes: AliasCodec.encode(identity, name: name))
    return name
  }

  func avatarIdentity() throws -> IOSVaultPresentationIdentity? {
    var info = stat()
    if lstat(directory.path, &info) != 0 {
      if errno == ENOENT { return nil }
      throw IOSPresentationFailure.storage
    }
    try validateDirectoryForQrPreference()
    return try openExisting()
  }

  func readAvatar(identity: IOSVaultPresentationIdentity) throws -> IOSVaultAvatar? {
    try validateDirectoryForQrPreference()
    try requireCurrent(identity)
    guard let bytes = try read(avatarURL, maximum: AvatarCodec.readMaximum) else { return nil }
    return try AvatarCodec.decode(bytes, identity: identity)
  }

  func writeAvatar(identity: IOSVaultPresentationIdentity, value: IOSVaultAvatar) throws -> IOSVaultAvatar {
    try validateDirectoryForQrPreference()
    try requireCurrent(identity)
    var info = stat()
    if lstat(avatarURL.path, &info) == 0 {
      guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
            info.st_nlink == 1, info.st_mode & 0o077 == 0 else { throw IOSPresentationFailure.storage }
    } else if errno != ENOENT { throw IOSPresentationFailure.storage }
    try write(avatarURL, bytes: AvatarCodec.encode(identity, avatar: value))
    return value
  }

  func readSetup(identity: IOSVaultPresentationIdentity) throws -> IOSVaultSetupMetadata? {
    try requireCurrent(identity)
    guard let bytes = try read(setupURL, maximum: SetupCodec.bytes) else { return nil }
    return try SetupCodec.decode(bytes, identity: identity)
  }

  func readQrAutoClosePreference() -> IOSQrAutoClosePreferenceObservation {
    switch readQrAutoCloseRaw() {
    case .absent: return .off
    case .canonicalOn: return .on
    case .unavailable: return .unavailable
    }
  }

  func enableQrAutoClose() -> IOSQrAutoClosePreferenceCommit {
    if readQrAutoCloseRaw() == .canonicalOn { return .unchanged(.on) }
    do {
      try write(qrAutoCloseURL, bytes: Self.qrAutoCloseOn)
      return .committed(.on, .confirmed)
    } catch {
      switch readQrAutoCloseRaw() {
      case .canonicalOn: return .committed(.on, .uncertain)
      case .absent: return .unchanged(.off)
      case .unavailable: return .unresolved(.unavailable)
      }
    }
  }

  func disableQrAutoClose() -> IOSQrAutoClosePreferenceCommit {
    switch readQrAutoCloseRaw() {
    case .absent: return .unchanged(.off)
    case .unavailable: return .unresolved(.unavailable)
    case .canonicalOn: break
    }
    do {
      try validateDirectoryForQrPreference()
      try qrFault(.beforeUnlink)
      try removeItem(qrAutoCloseURL)
      try qrFault(.afterUnlink)
      try qrFault(.beforeDirectorySync)
      try syncDirectory()
      return .committed(.off, .confirmed)
    } catch {
      return resolveQrDisableFailure()
    }
  }

  func clear() throws {
    // Identity removal is the presentation revocation point. Once it is gone,
    // a leftover generation-bound setup record cannot attach to another vault.
    if FileManager.default.fileExists(atPath: identityURL.path) { try removeItem(identityURL) }
    if FileManager.default.fileExists(atPath: aliasURL.path) { try removeItem(aliasURL) }
    try? removeItem(avatarURL)
    if FileManager.default.fileExists(atPath: setupURL.path) { try? removeItem(setupURL) }
    if FileManager.default.fileExists(atPath: directory.path) { try syncDirectory() }
  }

  private func resolveQrDisableFailure() -> IOSQrAutoClosePreferenceCommit {
    switch readQrAutoCloseRaw() {
    case .absent:
      return .committed(
        IOSQrAutoClosePreferenceObservation(policy: .untimed, retryRequired: true),
        .uncertain
      )
    case .canonicalOn: return .unchanged(.on)
    case .unavailable: return .unresolved(.unavailable)
    }
  }

  private func validateDirectoryForQrPreference() throws {
    let descriptor = open(directory.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { throw IOSPresentationFailure.storage }
    defer { close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
      throw IOSPresentationFailure.storage
    }
  }

  private func readQrAutoCloseRaw() -> QrAutoCloseRaw {
    do {
      guard let bytes = try read(qrAutoCloseURL, maximum: Self.qrAutoCloseOn.count) else {
        return .absent
      }
      return bytes == Self.qrAutoCloseOn ? .canonicalOn : .unavailable
    } catch {
      return .unavailable
    }
  }

  private func requireCurrent(_ identity: IOSVaultPresentationIdentity) throws {
    guard try openExisting() == identity else { throw IOSPresentationFailure.storage }
  }

  private func prepareDirectory() throws {
    var directoryFlag: ObjCBool = false
    if FileManager.default.fileExists(atPath: directory.path, isDirectory: &directoryFlag) {
      guard directoryFlag.boolValue else { throw IOSPresentationFailure.storage }
      var info = stat()
      guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw IOSPresentationFailure.storage }
    } else {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
        attributes: [.protectionKey: FileProtectionType.complete, .posixPermissions: 0o700])
    }
    try protectAndExclude(directory, permissions: 0o700)
  }

  private func protectAndExclude(_ url: URL, permissions: Int) throws {
    try FileManager.default.setAttributes([
      .protectionKey: FileProtectionType.complete, .posixPermissions: permissions,
    ], ofItemAtPath: url.path)
    var target = url
    var values = URLResourceValues(); values.isExcludedFromBackup = true
    try target.setResourceValues(values)
    target.removeAllCachedResourceValues()
    guard try target.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true else {
      throw IOSPresentationFailure.storage
    }
  }

  private func read(_ url: URL, maximum: Int) throws -> Data? {
    let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    if descriptor < 0 {
      if errno == ENOENT { return nil }
      throw IOSPresentationFailure.storage
    }
    defer { close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
          info.st_uid == getuid(), info.st_nlink == 1, info.st_mode & 0o077 == 0,
          info.st_size > 0, info.st_size <= maximum else { throw IOSPresentationFailure.storage }
    var bytes = Data(count: Int(info.st_size))
    let count = bytes.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, $0.count, 0) }
    guard count == bytes.count else { throw IOSPresentationFailure.storage }
    try protectAndExclude(url, permissions: 0o600)
    return bytes
  }

  private func write(_ url: URL, bytes: Data, afterRename: () throws -> Void = {}) throws {
    try prepareDirectory()
    let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
    let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { throw IOSPresentationFailure.storage }
    defer { close(descriptor); unlink(temporary.path) }
    try bytes.withUnsafeBytes { source in
      var offset = 0
      while offset < source.count {
        let count = Darwin.write(descriptor, source.baseAddress!.advanced(by: offset), source.count - offset)
        guard count > 0 else { throw IOSPresentationFailure.storage }
        offset += count
      }
    }
    try protectAndExclude(temporary, permissions: 0o600)
    guard fsync(descriptor) == 0, rename(temporary.path, url.path) == 0 else { throw IOSPresentationFailure.storage }
    try afterRename()
    try syncDirectory()
  }

  private func syncDirectory() throws {
    let descriptor = open(directory.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { throw IOSPresentationFailure.storage }
    defer { close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, fsync(descriptor) == 0 else {
      throw IOSPresentationFailure.storage
    }
  }

  private static func randomGeneration() throws -> Data {
    var bytes = Data(count: 32)
    let status = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
    guard status == errSecSuccess else { throw IOSPresentationFailure.storage }
    return bytes
  }

  private enum QrAutoCloseRaw { case absent, canonicalOn, unavailable }
  private static let qrAutoCloseOn = Data("VZQRAUTO1".utf8)

  private enum IdentityCodec {
    static let magic = Data("VZPREFI1".utf8), bytes = 74
    static func encode(_ identity: IOSVaultPresentationIdentity) -> Data {
      var body = magic + Data([1, UInt8(identity.network.rawValue)]) + identity.generation
      body += Data(SHA256.hash(data: body)); return body
    }
    static func decode(_ data: Data) throws -> IOSVaultPresentationIdentity {
      guard data.count == bytes, data.prefix(8) == magic, data[8] == 1,
            Data(SHA256.hash(data: data.prefix(bytes - 32))) == data.suffix(32),
            let network = IOSVaultNetwork(rawValue: UInt32(data[9])) else { throw IOSPresentationFailure.storage }
      return try IOSVaultPresentationIdentity(network: network, generation: data.subdata(in: 10..<42))
    }
  }

  private enum AliasCodec {
    static let magic = Data("VZPREFA1".utf8), maximumBytes = 203
    static func encode(_ identity: IOSVaultPresentationIdentity, name: String) -> Data {
      let encoded = Data(name.utf8)
      var length = UInt16(encoded.count).bigEndian
      var body = magic + Data([1]) + identity.generation + Data(bytes: &length, count: 2) + encoded
      body += Data(SHA256.hash(data: body)); return body
    }
    static func decode(_ data: Data, identity: IOSVaultPresentationIdentity) throws -> String {
      guard data.count >= 76, data.count <= maximumBytes, data.prefix(8) == magic, data[8] == 1,
            data.subdata(in: 9..<41) == identity.generation,
            Data(SHA256.hash(data: data.prefix(data.count - 32))) == data.suffix(32) else {
        throw IOSPresentationFailure.storage
      }
      let length = data.subdata(in: 41..<43).withUnsafeBytes { Int(UInt16(bigEndian: $0.load(as: UInt16.self))) }
      guard length > 0, length <= IOSVaultAccountName.maxUTF8Bytes, data.count == 43 + length + 32,
            let name = String(data: data.subdata(in: 43..<(43 + length)), encoding: .utf8),
            IOSVaultAccountName.canonical(name) == name else { throw IOSPresentationFailure.storage }
      return name
    }
  }

  private enum AvatarCodec {
    static let magic = Data("VZAVATR1".utf8), bytes = 74
    static let readMinimum = 8 + 32 + 1 + 32, readMaximum = 8 + 32 + 8 + 32
    static func encode(_ identity: IOSVaultPresentationIdentity, avatar: IOSVaultAvatar) -> Data {
      var body = magic + identity.generation + Data(avatar.rawValue.utf8)
      precondition(body.count == bytes - 32)
      body += Data(SHA256.hash(data: body)); return body
    }
    static func decode(_ data: Data, identity: IOSVaultPresentationIdentity) throws -> IOSVaultAvatar? {
      guard (readMinimum...readMaximum).contains(data.count), data.prefix(8) == magic,
            Data(SHA256.hash(data: data.prefix(data.count - 32))) == data.suffix(32) else {
        throw IOSPresentationFailure.storage
      }
      let identifier = data.subdata(in: 40..<(data.count - 32))
      guard identifier.allSatisfy({ (0x21...0x7e).contains($0) }),
            let raw = String(data: identifier, encoding: .ascii) else { throw IOSPresentationFailure.storage }
      guard data.subdata(in: 8..<40) == identity.generation else { return nil }
      return IOSVaultAvatar(rawValue: raw)
    }
  }

  private enum SetupCodec {
    static let magic = Data("VZPREFS1".utf8), bytes = 8 + 1 + 32 + 1 + 7 + 32
    static func encode(_ identity: IOSVaultPresentationIdentity,
                       metadata: IOSVaultSetupMetadata) -> Data {
      var body = magic + Data([1]) + identity.generation + Data([metadata.origin.rawValue])
        + Data(metadata.month.utf8)
      body += Data(SHA256.hash(data: body)); return body
    }
    static func decode(_ data: Data, identity: IOSVaultPresentationIdentity) throws -> IOSVaultSetupMetadata {
      guard data.count == bytes, data.prefix(8) == magic, data[8] == 1,
            data.subdata(in: 9..<41) == identity.generation,
            let origin = IOSVaultSetupOrigin(rawValue: data[41]),
            let month = String(data: data.subdata(in: 42..<49), encoding: .utf8),
            Data(SHA256.hash(data: data.prefix(bytes - 32))) == data.suffix(32) else {
        throw IOSPresentationFailure.storage
      }
      return try IOSVaultSetupMetadata(origin: origin, month: month)
    }
  }
}

protocol IOSQrPresentationEffects {
  associatedtype Snapshot
  func begin(id: String, boostBrightness: Bool) throws -> Snapshot
  func end(_ snapshot: Snapshot)
}

final class IOSIdlePreferenceController {
  static let shared = IOSIdlePreferenceController()
  typealias Schedule = (TimeInterval, @escaping () -> Void) -> () -> Void
  private let read: () -> Bool
  private let write: (Bool) -> Void
  private let clock: () -> TimeInterval
  private let schedule: Schedule
  private let foreground: () -> Bool
  private var prior: Bool?
  private var owners = Set<String>()
  private var secretOwners = Set<String>()
  private var lastActivity: TimeInterval
  private var cancelTimer: (() -> Void)?
  private var timerGeneration: UInt64 = 0
  static let activityWindow: TimeInterval = 120

  init(read: @escaping () -> Bool = { UIApplication.shared.isIdleTimerDisabled },
       write: @escaping (Bool) -> Void = { UIApplication.shared.isIdleTimerDisabled = $0 },
       clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
       schedule: @escaping Schedule = { delay, callback in
         let task = DispatchWorkItem(block: callback)
         DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: task)
         return { task.cancel() }
       },
       foreground: @escaping () -> Bool = { UIApplication.shared.applicationState == .active }) {
    self.read = read; self.write = write; self.clock = clock
    self.schedule = schedule; self.foreground = foreground
    lastActivity = clock()
  }

  func noteUserActivity() {
    precondition(Thread.isMainThread)
    guard foreground() else { return }
    lastActivity = clock()
    refreshGrant()
  }

  func begin(owner: String) -> Bool {
    precondition(Thread.isMainThread)
    if owners.contains(owner) { return true }
    owners.insert(owner)
    refreshGrant()
    return true
  }

  @discardableResult
  func end(owner: String) -> Bool {
    precondition(Thread.isMainThread)
    guard owners.remove(owner) != nil else { return false }
    refreshGrant()
    return true
  }

  func beginSecret(owner: String) {
    precondition(Thread.isMainThread)
    guard secretOwners.insert(owner).inserted else { return }
    refreshGrant()
  }

  @discardableResult
  func endSecret(owner: String) -> Bool {
    precondition(Thread.isMainThread)
    guard secretOwners.remove(owner) != nil else { return false }
    refreshGrant()
    return true
  }

  private func refreshGrant() {
    timerGeneration &+= 1
    cancelTimer?(); cancelTimer = nil
    let remaining = owners.isEmpty ? 0 : lastActivity + Self.activityWindow - clock()
    guard !secretOwners.isEmpty || remaining > 0 else { releaseGrant(); return }
    if prior == nil { prior = read() }
    if !read() { write(true) }
    // Secret-display ownership never changes the timed owners' activity clock.
    guard remaining > 0 else { return }
    let generation = timerGeneration
    cancelTimer = schedule(remaining) { [weak self] in
      guard let self, self.timerGeneration == generation else { return }
      self.refreshGrant()
    }
  }

  private func releaseGrant() {
    timerGeneration &+= 1
    cancelTimer?(); cancelTimer = nil
    if let prior {
      self.prior = nil
      if read() != prior { write(prior) }
    }
  }
}

final class IOSRequestKeepAwakeController {
  private let idle: IOSIdlePreferenceController
  private var id: String?
  init(idle: IOSIdlePreferenceController) { self.idle = idle }
  func begin(id: String) -> Bool {
    precondition(Thread.isMainThread)
    if let current = self.id { return current == id }
    guard idle.begin(owner: "request:\(id)") else { return false }
    self.id = id; return true
  }
  @discardableResult
  func end(id: String) -> Bool {
    precondition(Thread.isMainThread)
    guard self.id == id else { return false }
    self.id = nil; return idle.end(owner: "request:\(id)")
  }
  @discardableResult
  func revokeAll() -> Bool {
    precondition(Thread.isMainThread)
    guard let id else { return false }
    self.id = nil; return idle.end(owner: "request:\(id)")
  }
}

struct IOSSceneQrPresentationSnapshot {
  let screen: UIScreen
  let priorBrightness: CGFloat
  let appliedBrightness: CGFloat?
  let idleOwner: String
}

enum IOSSceneQrPresentationObservation: Equatable {
  case began(boostBrightness: Bool)
  case ended
}

final class IOSSceneQrPresentationEffects: IOSQrPresentationEffects {
  private let window: () -> UIWindow?
  private let idle: IOSIdlePreferenceController
  private let observe: (IOSSceneQrPresentationObservation) -> Void
  init(window: @escaping () -> UIWindow?, idle: IOSIdlePreferenceController = .shared,
       observe: @escaping (IOSSceneQrPresentationObservation) -> Void = { _ in }) {
    self.window = window
    self.idle = idle
    self.observe = observe
  }
  func begin(id: String, boostBrightness: Bool) throws -> IOSSceneQrPresentationSnapshot {
    guard let window = window(), let scene = window.windowScene, scene.activationState == .foregroundActive else {
      throw IOSPresentationFailure.unavailable
    }
    let screen = scene.screen
    let idleOwner = "qr:\(id)"
    _ = idle.begin(owner: idleOwner)
    let snapshot = IOSSceneQrPresentationSnapshot(screen: screen, priorBrightness: screen.brightness,
      appliedBrightness: boostBrightness ? 1 : nil, idleOwner: idleOwner)
    if boostBrightness { screen.brightness = 1 }
    observe(.began(boostBrightness: boostBrightness))
    return snapshot
  }
  func end(_ snapshot: IOSSceneQrPresentationSnapshot) {
    if let applied = snapshot.appliedBrightness, snapshot.screen.brightness == applied {
      snapshot.screen.brightness = snapshot.priorBrightness
    }
    _ = idle.end(owner: snapshot.idleOwner)
    observe(.ended)
  }
}

final class IOSQrPresentationController<Effects: IOSQrPresentationEffects> {
  private struct Lease { let id: String; let snapshot: Effects.Snapshot }
  private let effects: Effects
  private var lease: Lease?
  init(effects: Effects) { self.effects = effects }

  func begin(id: String, boostBrightness: Bool, authorized: (String) -> Bool) throws -> Bool {
    precondition(Thread.isMainThread)
    if let lease { return lease.id == id && authorized(id) }
    guard authorized(id) else { return false }
    lease = Lease(id: id, snapshot: try effects.begin(id: id, boostBrightness: boostBrightness))
    return true
  }
  func end(id: String) -> Bool {
    precondition(Thread.isMainThread)
    guard let lease, lease.id == id else { return false }
    self.lease = nil; effects.end(lease.snapshot); return true
  }
  @discardableResult
  func revokeAll() -> Bool {
    precondition(Thread.isMainThread)
    guard let lease else { return false }
    self.lease = nil; effects.end(lease.snapshot)
    return true
  }
}

protocol IOSOneTimeAddressVerificationPreferenceStoring {
  func readOneTimeAddressVerification() throws -> Bool
  func beginOneTimeAddressVerificationMutation() throws
  func writeOneTimeAddressVerification(_ enabled: Bool) throws
  func commitOneTimeAddressVerificationMutation() throws -> IOSOneTimeAddressVerificationCommitDurability
}

/// The bridge holds its admission barrier across bootstrap and each write.
/// A setting fault is local to this optional feature, never custody admission.
final class IOSOneTimeAddressVerificationSettings {
  private let store: IOSOneTimeAddressVerificationPreferenceStoring
  private let publish: (Bool) -> UInt32
  private var cached: Result<Bool, IOSPresentationFailure>?
  var isInitialized: Bool { cached != nil }

  init(store: IOSOneTimeAddressVerificationPreferenceStoring, publish: @escaping (Bool) -> UInt32) {
    self.store = store; self.publish = publish
  }

  func read() -> Result<Bool, IOSPresentationFailure> {
    if let cached { return cached }
    guard publish(false) == 0 else { return remember(.failure(.unavailable)) }
    do {
      let enabled = try store.readOneTimeAddressVerification()
      if enabled, publish(true) != 0 { throw IOSPresentationFailure.unavailable }
      return remember(.success(enabled))
    } catch {
      _ = publish(false)
      return remember(.failure(.unavailable))
    }
  }

  func set(_ enabled: Bool) -> Result<Bool, IOSPresentationFailure> {
    _ = read()
    // Revoke first: an uncertain write or failed ON publication cannot retain ON.
    let admission = publish(false)
    guard admission == 0 else {
      return .failure(admission == 4 ? .busy : .unavailable)
    }
    do {
      try store.beginOneTimeAddressVerificationMutation()
      try store.writeOneTimeAddressVerification(enabled)
      if enabled, publish(true) != 0 { throw IOSPresentationFailure.unavailable }
      _ = try store.commitOneTimeAddressVerificationMutation()
      return remember(.success(enabled))
    } catch {
      _ = publish(false)
      // PENDING remains durable across a failed value/publication/commit. It
      // blocks ON bootstrap even if the canonical value was already renamed.
      return remember(.failure(.unavailable))
    }
  }

  private func remember(_ value: Result<Bool, IOSPresentationFailure>) -> Result<Bool, IOSPresentationFailure> {
    cached = value
    return value
  }
}

enum IOSPresentationRequest {
  static func read(_ value: Any?) -> Bool {
    guard let source = value as? [String: Any], Set(source.keys) == ["version"],
          isVersionOne(source["version"]) else { return false }
    return true
  }
  static func oneTimeAddressVerificationSet(_ value: Any?) -> Bool? {
    guard let source = value as? [String: Any], Set(source.keys) == ["version", "enabled"],
          isVersionOne(source["version"]) else { return nil }
    return strictBoolean(source["enabled"])
  }
  static func selectedRead(_ value: Any?) -> Bool {
    guard let source = value as? [String: Any], Set(source.keys) == ["version"],
          isVersionTwo(source["version"]) else { return false }
    return true
  }
  static func selectedWrite(_ value: Any?) -> (String, IOSWalletSelectionSession)? {
    guard let source = value as? [String: Any],
          Set(source.keys) == ["version", "session", "name"],
          isVersionTwo(source["version"]), let name = source["name"] as? String,
          let canonical = IOSVaultAccountName.canonical(name),
          let session = (source["session"] as? String).flatMap(IOSWalletSelectionSession.init(wire:))
    else { return nil }
    return (canonical, session)
  }
  static func selectedAvatarWrite(_ value: Any?) -> (IOSVaultAvatar, IOSWalletSelectionSession)? {
    guard let source = value as? [String: Any],
          Set(source.keys) == ["version", "session", "avatar"],
          isVersionTwo(source["version"]), let raw = source["avatar"] as? String,
          let avatar = IOSVaultAvatar(rawValue: raw),
          let session = (source["session"] as? String).flatMap(IOSWalletSelectionSession.init(wire:))
    else { return nil }
    return (avatar, session)
  }
  static func beginQR(_ value: Any?) -> (String, Bool)? {
    guard let source = value as? [String: Any], Set(source.keys) == ["version", "id", "boostBrightness"],
          isVersionOne(source["version"]),
          let id = source["id"] as? String, isId(id),
          let boost = strictBoolean(source["boostBrightness"]) else { return nil }
    return (id, boost)
  }
  static func endQR(_ value: Any?) -> String? {
    guard let source = value as? [String: Any], Set(source.keys) == ["version", "id"],
          isVersionOne(source["version"]),
          let id = source["id"] as? String, isId(id) else { return nil }
    return id
  }
  private static func isVersionOne(_ value: Any?) -> Bool {
    guard let number = value as? NSNumber,
          CFGetTypeID(number) != CFBooleanGetTypeID(),
          !CFNumberIsFloatType(number) else { return false }
    return number.int64Value == 1
  }
  private static func isVersionTwo(_ value: Any?) -> Bool {
    guard let number = value as? NSNumber,
          CFGetTypeID(number) != CFBooleanGetTypeID(),
          !CFNumberIsFloatType(number) else { return false }
    return number.int64Value == 2
  }
  private static func strictBoolean(_ value: Any?) -> Bool? {
    guard let number = value as? NSNumber,
          CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
    return number.boolValue
  }
  private static func isId(_ id: String) -> Bool {
    id.count == 64 && id.unicodeScalars.allSatisfy { (48...57).contains($0.value) || (97...102).contains($0.value) }
  }
}


/// App-wide, non-secret appearance. Independent of custody and selected account.
enum IOSAppAppearance: String, CaseIterable {
  case system, light, dark
  var style: UIUserInterfaceStyle {
    switch self { case .system: .unspecified; case .light: .light; case .dark: .dark }
  }
}

enum IOSAppAppearanceCommand {
  case read
  case write(IOSAppAppearance)

  static func parse(method: String, arguments: Any?) -> IOSAppAppearanceCommand? {
    guard let map = arguments as? [String: Any],
          let version = map["version"] as? NSNumber,
          CFGetTypeID(version) != CFBooleanGetTypeID(),
          !CFNumberIsFloatType(version), version.int64Value == 1 else { return nil }
    switch method {
    case "appAppearanceRead":
      return Set(map.keys) == ["version"] ? .read : nil
    case "appAppearanceWrite":
      guard Set(map.keys) == ["version", "theme"],
            let raw = map["theme"] as? String,
            let theme = IOSAppAppearance(rawValue: raw) else { return nil }
      return .write(theme)
    default: return nil
    }
  }
}

final class IOSAppAppearanceStore {
  static let shared = IOSAppAppearanceStore(defaults: .standard)
  static let key = "vault_ui_theme"
  private let defaults: UserDefaults

  init(defaults: UserDefaults) { self.defaults = defaults }

  func read() -> IOSAppAppearance {
    defaults.string(forKey: Self.key).flatMap(IOSAppAppearance.init(rawValue:)) ?? .system
  }

  func write(_ theme: IOSAppAppearance) -> Bool {
    defaults.set(theme.rawValue, forKey: Self.key)
    return read() == theme
  }

  func apply(to window: UIWindow) {
    precondition(Thread.isMainThread)
    let style = read().style
    if window.overrideUserInterfaceStyle != style { window.overrideUserInterfaceStyle = style }
    window.backgroundColor = IOSRecoveryStyle.ground
  }

  func applyToWindows() {
    precondition(Thread.isMainThread)
    for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
      // UIKit owns additional transparent windows, including text-input overlays.
      // Giving those windows the app's ground colour hides the Flutter surface.
      if let window = (scene.delegate as? SceneDelegate)?.window { apply(to: window) }
    }
  }
}


/// App-wide artwork shares Theme's defaults domain, not a vault identity.
enum IOSAppHomeImage: String, CaseIterable {
  case letter, ronin, dragon, warden, seer, stamp
}

enum IOSAppHomeImageCommand: Equatable {
  case read
  case write(IOSAppHomeImage)

  static func parse(method: String, arguments: Any?) -> IOSAppHomeImageCommand? {
    guard let map = arguments as? [String: Any],
          let version = map["version"] as? NSNumber,
          CFGetTypeID(version) != CFBooleanGetTypeID(),
          !CFNumberIsFloatType(version), version.int64Value == 1 else { return nil }
    switch method {
    case "vaultHomeImageRead":
      return Set(map.keys) == ["version"] ? .read : nil
    case "vaultHomeImageWrite":
      guard Set(map.keys) == ["version", "homeImage"],
            let raw = map["homeImage"] as? String,
            let image = IOSAppHomeImage(rawValue: raw) else { return nil }
      return .write(image)
    default: return nil
    }
  }

  func apply(to store: IOSAppHomeImageStore) throws -> [String: Any] {
    let image: IOSAppHomeImage
    switch self {
    case .read: image = try store.read()
    case .write(let requested): image = try store.write(requested)
    }
    return ["version": 1, "homeImage": image.rawValue]
  }
}

final class IOSAppHomeImageStore {
  static let shared = IOSAppHomeImageStore(defaults: .standard)
  static let key = "vault_ui_home_art"
  private let defaults: UserDefaults

  init(defaults: UserDefaults) { self.defaults = defaults }

  func read() throws -> IOSAppHomeImage {
    guard let value = defaults.object(forKey: Self.key) else { return .letter }
    guard let raw = value as? String, let image = IOSAppHomeImage(rawValue: raw) else {
      throw IOSPresentationFailure.storage
    }
    return image
  }

  func write(_ image: IOSAppHomeImage) throws -> IOSAppHomeImage {
    defaults.set(image.rawValue, forKey: Self.key)
    // Read the actual value: the absent-record default must never ACK a
    // dropped first write of letter.
    guard defaults.object(forKey: Self.key) as? String == image.rawValue else {
      throw IOSPresentationFailure.storage
    }
    return image
  }
}


struct IOSAvatarContext: Equatable {
  enum Kind: Equatable { case base, hidden }
  let network: IOSVaultNetwork
  let networkEpoch: UInt64
  let kind: Kind
  let foreground: IOSLifecycleGate.Ticket
  let admission: IOSRustAdmission.Ticket
  let session: IOSWalletSelectionSession?
}

/// Bounded display metadata; hidden reads never obtain the base store or inventory.
final class IOSVaultAvatarChannel {
  typealias Completion = (Result<[String: Any], IOSPresentationFailure>) -> Void
  private let capture: () -> IOSAvatarContext?
  private let admission: IOSRustAdmission
  private let gate: IOSVaultStorageGate
  private let inventoryLocked: () -> Bool
  private let store: () -> IOSVaultPresentationStore
  private let worker: (@escaping () -> Void) -> Void
  private let main: (@escaping () -> Void) -> Void

  init(capture: @escaping () -> IOSAvatarContext?, admission: IOSRustAdmission,
       gate: IOSVaultStorageGate, inventoryLocked: @escaping () -> Bool,
       store: @escaping () -> IOSVaultPresentationStore,
       worker: @escaping (@escaping () -> Void) -> Void,
       main: @escaping (@escaping () -> Void) -> Void) {
    self.capture = capture; self.admission = admission; self.gate = gate
    self.inventoryLocked = inventoryLocked; self.store = store; self.worker = worker; self.main = main
  }

  @discardableResult
  func handle(method: String, arguments: Any?, completion: @escaping Completion) -> Bool {
    guard method == "vaultAvatarRead" || method == "vaultAvatarWrite" else { return false }
    let writing = method == "vaultAvatarWrite"
    let requested = writing ? IOSPresentationRequest.selectedAvatarWrite(arguments) : nil
    guard writing ? requested != nil : IOSPresentationRequest.selectedRead(arguments) else {
      completion(.failure(.invalid)); return true
    }
    do {
      guard let context = capture() else { completion(.failure(.unavailable)); return true }
      let observation = try gate.acquireObservation()
      func current() -> Bool {
        observation.isCurrent && admission.isCurrent(context.admission) && capture() == context
      }
      guard current() else { observation.close(); completion(.failure(.unavailable)); return true }
      if context.kind == .hidden {
        defer { observation.close() }
        if writing { completion(.failure(.unavailable)) }
        else { completion(.success(reply(context, avatar: nil))) }
        return true
      }
      guard let session = context.session,
            !writing || requested?.1 == session else {
        observation.close(); completion(.failure(.unavailable)); return true
      }
      let selectedStore: IOSVaultPresentationStore
      let generation: Data?
      do {
        selectedStore = store()
        generation = try selectedStore.avatarIdentity()?.generation
      } catch {
        observation.close(); completion(.failure(.storage)); return true
      }
      worker {
        let locked = observation.isCurrent && self.inventoryLocked()
        self.main {
          defer { observation.close() }
          do {
            guard current(), locked else { completion(.failure(.unavailable)); return }
            let value: Result<(IOSVaultAvatar?, Data), Error>? = self.admission.dispatch(context.admission) {
              Result {
                let identity = try selectedStore.avatarIdentity()
                guard identity?.generation == generation else { throw IOSPresentationFailure.unavailable }
                let bound = try identity ?? selectedStore.bootstrapExisting()
                let avatar: IOSVaultAvatar?
                if let requested { avatar = try selectedStore.writeAvatar(identity: bound, value: requested.0) }
                else { avatar = try selectedStore.readAvatar(identity: bound) }
                return (avatar, bound.generation)
              }
            }
            guard let value else { completion(.failure(.unavailable)); return }
            let (avatar, boundGeneration) = try value.get()
            guard current(), try selectedStore.avatarIdentity()?.generation == boundGeneration else {
              completion(.failure(.unavailable)); return
            }
            completion(.success(self.reply(context, avatar: avatar)))
          } catch let failure as IOSPresentationFailure { completion(.failure(failure)) }
          catch { completion(.failure(.storage)) }
        }
      }
    } catch { completion(.failure(.storage)) }
    return true
  }

  private func reply(_ context: IOSAvatarContext, avatar: IOSVaultAvatar?) -> [String: Any] {
    ["version": 2, "network": context.network == .mainnet ? 0 : 1,
     "avatar": avatar?.rawValue ?? NSNull(), "session": context.session?.wire ?? NSNull()]
  }
}
