import Darwin
import CryptoKit
import Foundation
import Security

enum IOSVaultPendingCreationState: UInt8 {
  case prepared = 1
  case authorized = 2
}

struct IOSVaultPendingCreation: Equatable {
  static let transactionBytes = 32
  let state: IOSVaultPendingCreationState
  let network: IOSVaultNetwork
  let transactionId: Data

  init(state: IOSVaultPendingCreationState, network: IOSVaultNetwork, transactionId: Data) throws {
    guard transactionId.count == Self.transactionBytes,
          transactionId.contains(where: { $0 != 0 }) else { throw IOSVaultFailure.corrupt }
    self.state = state; self.network = network; self.transactionId = transactionId
  }
}

enum IOSVaultPendingCreationCodec {
  private static let magic = Data([83, 69, 65, 76, 73, 79, 83, 67])
  private static let version: UInt8 = 1
  static let bytes = 80

  static func encode(_ value: IOSVaultPendingCreation) -> Data {
    var body = Data()
    body.append(magic); body.append(version); body.append(value.state.rawValue)
    body.append(3); body.append(UInt8(value.network.rawValue)); body.append(Data(repeating: 0, count: 4))
    body.append(value.transactionId)
    precondition(body.count == bytes - 32)
    body.append(Data(SHA256.hash(data: body)))
    return body
  }

  static func decode(_ value: Data) throws -> IOSVaultPendingCreation {
    guard value.count == bytes, value.prefix(8) == magic, value[8] == version,
          value[10] == 3, value[12..<16].allSatisfy({ $0 == 0 }),
          Data(SHA256.hash(data: value.prefix(bytes - 32))) == value.suffix(32),
          let state = IOSVaultPendingCreationState(rawValue: value[9]),
          let network = IOSVaultNetwork(rawValue: UInt32(value[11]))
    else { throw IOSVaultFailure.corrupt }
    return try IOSVaultPendingCreation(state: state, network: network,
      transactionId: Data(value[16..<48]))
  }
}

/// The single expectation marker is the installation's custody form record.
/// `legacy` is the deployed unbound version 1; `bound` names the network the
/// protected Keychain identity was created or adopted for.
enum IOSVaultExpectationForm: Equatable {
  case legacy
  case bound(IOSVaultNetwork, adopted: Bool)
}

/// Public installation state only: no key, address or account identity.
protocol IOSVaultExpectations {
  /// True only for custody bound to this build's network. Legacy or foreign
  /// forms throw typed network failures; they are never reported as absent.
  func read() throws -> Bool
  /// The exact recognised form, or nil when the marker is absent.
  func readForm() throws -> IOSVaultExpectationForm?
  func commitNew() throws
  /// Atomically replaces the exact legacy marker with the adopted bound form.
  /// Throws `storage` before the commit point and `adoptionUncertain` after it.
  func commitAdoption() throws
  func removeVerified() throws
  func prepareRemoval() throws -> IOSPreparedVaultExpectationRemoval
  func readPendingCreation() throws -> IOSVaultPendingCreation?
  func prepareCreation(_ network: IOSVaultNetwork) throws -> IOSVaultPendingCreation
  func authorizeCreation(_ prepared: IOSVaultPendingCreation) throws -> IOSVaultPendingCreation
  func deleteCreation(_ value: IOSVaultPendingCreation) throws
  func recoverCreationJournal() throws -> IOSVaultPendingCreation?
}

extension IOSVaultExpectations {
  func readForm() throws -> IOSVaultExpectationForm? {
    try read() ? .bound(IOSVaultNetwork.selected, adopted: false) : nil
  }
  func commitAdoption() throws { throw IOSVaultFailure.storage }
  func recoverCreationJournal() throws -> IOSVaultPendingCreation? { try readPendingCreation() }
}

/// Maps a marker form to presence for one build network.
enum IOSVaultExpectationBinding {
  static func present(_ form: IOSVaultExpectationForm?, network: IOSVaultNetwork) throws -> Bool {
    switch form {
    case nil: return false
    case .bound(network, _)?: return true
    case .legacy? where network == .mainnet: throw IOSVaultFailure.adoptionRequired
    case .legacy?, .bound?: throw IOSVaultFailure.networkMismatch
    }
  }
}

/// Read-only preflight identity retained through native final confirmation.
/// Implementations must verify the same directory and marker before mutation.
protocol IOSPreparedVaultExpectationRemoval: AnyObject {
  /// The exact held marker form; it selects every Keychain identity to retire.
  var form: IOSVaultExpectationForm { get }
  func requireCurrent() throws
  func removeVerified() throws
  func requireAbsent() throws
  func close() throws
}

extension IOSPreparedVaultExpectationRemoval {
  var form: IOSVaultExpectationForm { .bound(.selected, adopted: false) }
}

#if DEBUG
/// Simulator-only callers explicitly substitute protection observations.
/// Backup exclusion and every filesystem operation remain real.
protocol IOSVaultExpectationTestProtection {
  func apply(_ url: URL) throws
  func verify(_ url: URL) throws
}
#endif

/// Serializes noninteractive inventory and creation across native queues.
/// Protected Keychain retrieval and its authentication never run under this lock.
enum IOSVaultStorage {
  private static let lock = NSLock()
  static func withLock<T>(_ body: () throws -> T) rethrows -> T {
    lock.lock()
    defer { lock.unlock() }
    return try body()
  }
}

enum IOSVaultExpectationCodec {
  static let bytes = 16
  /// The deployed unbound marker. It is read for classification, adoption and
  /// explicit removal only; nothing writes it.
  static let legacy = Data([83, 69, 65, 76, 69, 88, 80, 0, 0, 1, 3, 0, 0, 0, 0, 0])
  /// Version 2: iOS profile 3, network wire value, origin (0 created, 1 adopted).
  static func encode(_ network: IOSVaultNetwork, adopted: Bool = false) -> Data {
    Data([83, 69, 65, 76, 69, 88, 80, 0, 0, 2, 3, UInt8(network.rawValue), adopted ? 1 : 0, 0, 0, 0])
  }
  static func decode(_ value: Data) throws -> IOSVaultExpectationForm {
    if value == legacy { return .legacy }
    for network in [IOSVaultNetwork.mainnet, .testnet] {
      for adopted in [false, true] where value == encode(network, adopted: adopted) {
        return .bound(network, adopted: adopted)
      }
    }
    throw IOSVaultFailure.corrupt
  }
  /// Any recognised form; explicit removal may retire each of them.
  static func validate(_ value: Data) throws { _ = try decode(value) }
}

/// Fixed-target, no-replace publication. Inspection never prepares directories
/// or repairs metadata. Callers serialize mutations through IOSVaultStorage.
final class IOSFileVaultExpectations: IOSVaultExpectations {
  let directory: URL
  let network: IOSVaultNetwork
  private var path: URL { directory.appendingPathComponent("vault.expected") }
  private var pendingPath: URL { directory.appendingPathComponent("vault.creation.pending") }

  init(directory: URL, network: IOSVaultNetwork) { self.directory = directory; self.network = network }

  #if DEBUG
  private var testProtection: IOSVaultExpectationTestProtection?
  var testBeforeRemoval: ((String) throws -> Void)?
  var testAdoptionStep: ((String) throws -> Void)?
  convenience init(testDirectory: URL, testProtection: IOSVaultExpectationTestProtection,
                   network: IOSVaultNetwork = .selected) {
    self.init(directory: testDirectory, network: network)
    self.testProtection = testProtection
  }
  #endif

  /// The directory name is historical; the marker inside records the form.
  static func forApp() -> IOSFileVaultExpectations {
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    return IOSFileVaultExpectations(directory: support.appendingPathComponent("vault-v1", isDirectory: true),
                                    network: .selected)
  }

  private func openRead(_ url: URL) throws -> Int32? {
    let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else {
      if errno == ENOENT { return nil }
      throw errno == ELOOP || errno == ENOTDIR ? IOSVaultFailure.corrupt : .unavailable
    }
    return descriptor
  }

  private func verifySystemProtection(_ url: URL) throws {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    let protection = (attributes[.protectionKey] as? FileProtectionType)?.rawValue
      ?? (attributes[.protectionKey] as? String)
    guard protection == FileProtectionType.complete.rawValue else { throw IOSVaultFailure.corrupt }
  }

  private func verifyAttributes(_ source: URL) throws {
    do {
      #if DEBUG
      if let testProtection { try testProtection.verify(source) }
      else { try verifySystemProtection(source) }
      #else
      try verifySystemProtection(source)
      #endif
      var url = source
      url.removeAllCachedResourceValues()
      guard try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
      else { throw IOSVaultFailure.corrupt }
    } catch let failure as IOSVaultFailure { throw failure }
    catch { throw IOSVaultFailure.unavailable }
  }

  private func directoryPresent() throws -> Bool {
    guard let descriptor = try openRead(directory) else { return false }
    defer { close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0 else { throw IOSVaultFailure.unavailable }
    guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(), info.st_mode & 0o077 == 0
    else { throw IOSVaultFailure.corrupt }
    try verifyAttributes(directory)
    return true
  }

  func read() throws -> Bool {
    try IOSVaultExpectationBinding.present(readForm(), network: network)
  }

  func readForm() throws -> IOSVaultExpectationForm? {
    guard try directoryPresent() else { return nil }
    guard let descriptor = try openRead(path) else { return nil }
    defer { close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0 else { throw IOSVaultFailure.unavailable }
    guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_nlink == 1,
          info.st_mode & 0o077 == 0, info.st_size == IOSVaultExpectationCodec.bytes
    else { throw IOSVaultFailure.corrupt }
    try verifyAttributes(path)
    var bytes = Data(count: IOSVaultExpectationCodec.bytes)
    let count = bytes.withUnsafeMutableBytes { Darwin.pread(descriptor, $0.baseAddress, $0.count, 0) }
    guard count == bytes.count else { throw IOSVaultFailure.corrupt }
    return try IOSVaultExpectationCodec.decode(bytes)
  }

  private func protectAndExclude(_ source: URL) throws {
    #if DEBUG
    if let testProtection { try testProtection.apply(source) }
    else { try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: source.path) }
    #else
    try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: source.path)
    #endif
    var url = source
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try url.setResourceValues(values)
    try verifyAttributes(url)
  }

  private func syncDirectory(_ url: URL) throws {
    let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard descriptor >= 0 else { throw IOSVaultFailure.storage }
    defer { close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, fsync(descriptor) == 0
    else { throw IOSVaultFailure.storage }
  }

  private func prepareDirectory() throws {
    if try !directoryPresent() {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
        attributes: [.protectionKey: FileProtectionType.complete, .posixPermissions: 0o700])
      try protectAndExclude(directory)
    }
    guard try directoryPresent() else { throw IOSVaultFailure.storage }
    try syncDirectory(directory.deletingLastPathComponent())
    try syncDirectory(directory.deletingLastPathComponent().deletingLastPathComponent())
  }

  private struct OwnedTemporaryIdentity {
    let name: String
    let device: UInt64
    let inode: UInt64
    let size: Int64
  }

  /// Proves only an uncommitted app-private temporary inode. Protection may
  /// still be absent when the process died immediately after O_EXCL creation;
  /// the already verified private/protected parent, exact name, owner, mode and
  /// single-link inode are the ownership boundary for retiring that file.
  private func inspectOwnedTemporary(_ name: String, maximumBytes: Int) throws -> OwnedTemporaryIdentity {
    guard let directoryDescriptor = try openRead(directory) else { throw IOSVaultFailure.storage }
    defer { close(directoryDescriptor) }
    var heldDirectory = stat(), namedDirectory = stat()
    guard fstat(directoryDescriptor, &heldDirectory) == 0,
          heldDirectory.st_mode & S_IFMT == S_IFDIR, heldDirectory.st_uid == getuid(),
          heldDirectory.st_mode & 0o077 == 0,
          lstat(directory.path, &namedDirectory) == 0,
          heldDirectory.st_dev == namedDirectory.st_dev,
          heldDirectory.st_ino == namedDirectory.st_ino else { throw IOSVaultFailure.storage }
    let descriptor = openat(directoryDescriptor, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { throw IOSVaultFailure.storage }
    defer { close(descriptor) }
    var held = stat(), named = stat()
    guard fstat(descriptor, &held) == 0, held.st_mode & S_IFMT == S_IFREG,
          held.st_uid == getuid(), held.st_nlink == 1, held.st_mode & 0o077 == 0,
          held.st_size >= 0, held.st_size <= maximumBytes,
          fstatat(directoryDescriptor, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
          held.st_dev == named.st_dev, held.st_ino == named.st_ino else {
      throw IOSVaultFailure.storage
    }
    return OwnedTemporaryIdentity(name: name, device: UInt64(held.st_dev), inode: UInt64(held.st_ino),
      size: Int64(held.st_size))
  }

  private func removeOwnedTemporary(_ identity: OwnedTemporaryIdentity) throws {
    guard let directoryDescriptor = try openRead(directory) else { throw IOSVaultFailure.storage }
    defer { close(directoryDescriptor) }
    let descriptor = openat(directoryDescriptor, identity.name,
      O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { throw IOSVaultFailure.storage }
    defer { close(descriptor) }
    var held = stat(), named = stat()
    guard fstat(descriptor, &held) == 0, held.st_mode & S_IFMT == S_IFREG,
          held.st_uid == getuid(), held.st_nlink == 1, held.st_mode & 0o077 == 0,
          UInt64(held.st_dev) == identity.device, UInt64(held.st_ino) == identity.inode,
          Int64(held.st_size) == identity.size,
          fstatat(directoryDescriptor, identity.name, &named, AT_SYMLINK_NOFOLLOW) == 0,
          held.st_dev == named.st_dev, held.st_ino == named.st_ino,
          unlinkat(directoryDescriptor, identity.name, 0) == 0 else {
      throw IOSVaultFailure.storage
    }
    try syncDirectory(directory)
  }

  private func recoverMarkerTemporaries(_ names: [String], pending: IOSVaultPendingCreation?) throws {
    let markerNames = names.filter { $0.hasPrefix(".creation-marker-") }
    guard markerNames.count <= 256 else { throw IOSVaultFailure.storage }
    guard !markerNames.isEmpty else { return }
    let form = try readForm()
    guard let pending, pending.state == .authorized, pending.network == network,
          form == nil || form == .bound(network, adopted: false) else {
      throw IOSVaultFailure.storage
    }
    var identities: [OwnedTemporaryIdentity] = []
    identities.reserveCapacity(markerNames.count)
    for name in markerNames {
      guard name.hasSuffix(".tmp") else { throw IOSVaultFailure.storage }
      let token = String(name.dropFirst(".creation-marker-".count).dropLast(".tmp".count))
      guard let uuid = UUID(uuidString: token), uuid.uuidString == token else {
        throw IOSVaultFailure.storage
      }
      identities.append(try inspectOwnedTemporary(name, maximumBytes: IOSVaultExpectationCodec.bytes))
    }
    // Validate the complete bounded set before mutating any name.
    for identity in identities { try removeOwnedTemporary(identity) }
  }

  private func readPending(_ source: URL) throws -> IOSVaultPendingCreation? {
    guard let descriptor = try openRead(source) else { return nil }
    defer { close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
          info.st_uid == getuid(), info.st_nlink == 1, info.st_mode & 0o077 == 0,
          info.st_size == IOSVaultPendingCreationCodec.bytes else { throw IOSVaultFailure.corrupt }
    try verifyAttributes(source)
    var current = stat()
    guard lstat(source.path, &current) == 0, current.st_dev == info.st_dev,
          current.st_ino == info.st_ino else { throw IOSVaultFailure.corrupt }
    var bytes = Data(count: IOSVaultPendingCreationCodec.bytes)
    guard bytes.withUnsafeMutableBytes({ Darwin.pread(descriptor, $0.baseAddress, $0.count, 0) }) == bytes.count
    else { throw IOSVaultFailure.corrupt }
    return try IOSVaultPendingCreationCodec.decode(bytes)
  }

  func readPendingCreation() throws -> IOSVaultPendingCreation? {
    guard try directoryPresent() else { return nil }
    return try readPending(pendingPath)
  }

  private func writeNew(_ value: IOSVaultPendingCreation, to temporary: URL) throws {
    let descriptor = open(temporary.path,
      O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { throw IOSVaultFailure.storage }
    var info = stat()
    var remove = true
    defer { close(descriptor); if remove { _ = unlink(temporary.path) } }
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
          info.st_uid == getuid(), info.st_nlink == 1, info.st_mode & 0o077 == 0 else {
      throw IOSVaultFailure.storage
    }
    try protectAndExclude(temporary)
    var current = stat()
    guard lstat(temporary.path, &current) == 0, current.st_dev == info.st_dev,
          current.st_ino == info.st_ino else { throw IOSVaultFailure.storage }
    let bytes = IOSVaultPendingCreationCodec.encode(value)
    try bytes.withUnsafeBytes { source in
      var offset = 0
      while offset < source.count {
        let count = Darwin.write(descriptor, source.baseAddress!.advanced(by: offset), source.count - offset)
        guard count > 0 else { throw IOSVaultFailure.storage }
        offset += count
      }
    }
    guard fsync(descriptor) == 0 else { throw IOSVaultFailure.storage }
    remove = false
  }

  func prepareCreation(_ network: IOSVaultNetwork) throws -> IOSVaultPendingCreation {
    do {
      guard try readPendingCreation() == nil, try readForm() == nil else { throw IOSVaultFailure.storage }
      try prepareDirectory()
      var id = Data(count: IOSVaultPendingCreation.transactionBytes)
      guard id.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }) == errSecSuccess
      else { throw IOSVaultFailure.storage }
      let value = try IOSVaultPendingCreation(state: .prepared, network: network, transactionId: id)
      let temporary = directory.appendingPathComponent(".creation-\(id.map { String(format: "%02x", $0) }.joined()).prepare.tmp")
      try writeNew(value, to: temporary)
      defer { _ = unlink(temporary.path) }
      guard renamex_np(temporary.path, pendingPath.path, UInt32(RENAME_EXCL)) == 0 else {
        throw IOSVaultFailure.storage
      }
      try syncDirectory(directory)
      guard try readPendingCreation() == value else { throw IOSVaultFailure.storage }
      return value
    } catch { throw IOSVaultFailure.storage }
  }

  func authorizeCreation(_ prepared: IOSVaultPendingCreation) throws -> IOSVaultPendingCreation {
    do {
      guard prepared.state == .prepared, try readPendingCreation() == prepared else {
        throw IOSVaultFailure.storage
      }
      let value = try IOSVaultPendingCreation(state: .authorized, network: prepared.network,
        transactionId: prepared.transactionId)
      let id = prepared.transactionId.map { String(format: "%02x", $0) }.joined()
      let temporary = directory.appendingPathComponent(".creation-\(id).authorize.tmp")
      try writeNew(value, to: temporary)
      defer { _ = unlink(temporary.path) }
      guard renameatx_np(AT_FDCWD, temporary.path, AT_FDCWD, pendingPath.path,
                         UInt32(RENAME_SWAP)) == 0 else { throw IOSVaultFailure.storage }
      // The swapped-out name must contain the exact PREPARED transaction.
      guard try readPending(temporary) == prepared, unlink(temporary.path) == 0 else {
        throw IOSVaultFailure.storage
      }
      try syncDirectory(directory)
      guard try readPendingCreation() == value else { throw IOSVaultFailure.storage }
      return value
    } catch { throw IOSVaultFailure.storage }
  }

  func deleteCreation(_ value: IOSVaultPendingCreation) throws {
    do {
      guard try readPendingCreation() == value else { throw IOSVaultFailure.storage }
      guard let directoryDescriptor = try openRead(directory),
            let pendingDescriptor = try openRead(pendingPath) else { throw IOSVaultFailure.storage }
      defer { close(pendingDescriptor); close(directoryDescriptor) }
      var heldDirectory = stat(), namedDirectory = stat(), held = stat(), named = stat()
      guard fstat(directoryDescriptor, &heldDirectory) == 0,
            lstat(directory.path, &namedDirectory) == 0,
            heldDirectory.st_dev == namedDirectory.st_dev, heldDirectory.st_ino == namedDirectory.st_ino,
            fstat(pendingDescriptor, &held) == 0,
            held.st_mode & S_IFMT == S_IFREG, held.st_uid == getuid(), held.st_nlink == 1,
            held.st_mode & 0o077 == 0, held.st_size == IOSVaultPendingCreationCodec.bytes,
            fstatat(directoryDescriptor, "vault.creation.pending", &named, AT_SYMLINK_NOFOLLOW) == 0,
            held.st_dev == named.st_dev, held.st_ino == named.st_ino else { throw IOSVaultFailure.storage }
      try verifyAttributes(directory); try verifyAttributes(pendingPath)
      var bytes = Data(count: IOSVaultPendingCreationCodec.bytes)
      guard bytes.withUnsafeMutableBytes({ Darwin.pread(pendingDescriptor, $0.baseAddress, $0.count, 0) }) == bytes.count,
            try IOSVaultPendingCreationCodec.decode(bytes) == value else { throw IOSVaultFailure.storage }
      guard fstatat(directoryDescriptor, "vault.creation.pending", &named, AT_SYMLINK_NOFOLLOW) == 0,
            held.st_dev == named.st_dev, held.st_ino == named.st_ino,
            unlinkat(directoryDescriptor, "vault.creation.pending", 0) == 0 else {
        throw IOSVaultFailure.storage
      }
      try syncDirectory(directory)
      guard fstatat(directoryDescriptor, "vault.creation.pending", &named, AT_SYMLINK_NOFOLLOW) != 0,
            errno == ENOENT else { throw IOSVaultFailure.storage }
    } catch { throw IOSVaultFailure.storage }
  }

  func recoverCreationJournal() throws -> IOSVaultPendingCreation? {
    do {
      guard try directoryPresent() else { return nil }
      var names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
      guard names.count <= 512 else { throw IOSVaultFailure.storage }
      let pending = try readPendingCreation()
      try recoverMarkerTemporaries(names, pending: pending)
      names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
      guard names.count <= 256 else { throw IOSVaultFailure.storage }
      let creationNames = names.filter { $0.hasPrefix(".creation-") }
      guard creationNames.count <= 1 else { throw IOSVaultFailure.storage }
      guard let name = creationNames.first else { return pending }
      let parts = name.split(separator: ".", omittingEmptySubsequences: true)
      guard parts.count == 3, parts[0].hasPrefix("creation-"),
            ["prepare", "authorize"].contains(String(parts[1])), parts[2] == "tmp" else {
        throw IOSVaultFailure.storage
      }
      let id = String(parts[0].dropFirst("creation-".count))
      guard id.count == IOSVaultPendingCreation.transactionBytes * 2,
            id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
        throw IOSVaultFailure.storage
      }
      // A zero transaction identifier is never generated by this writer. Keep
      // such a name as foreign rather than using its shape as ownership proof.
      guard id.contains(where: { $0 != "0" }) else { throw IOSVaultFailure.storage }
      let temporary = directory.appendingPathComponent(name)
      guard let directoryDescriptor = try openRead(directory) else { throw IOSVaultFailure.storage }
      defer { close(directoryDescriptor) }
      var heldDirectory = stat(), namedDirectory = stat()
      guard fstat(directoryDescriptor, &heldDirectory) == 0,
            heldDirectory.st_mode & S_IFMT == S_IFDIR, heldDirectory.st_uid == getuid(),
            heldDirectory.st_mode & 0o077 == 0,
            lstat(directory.path, &namedDirectory) == 0,
            heldDirectory.st_dev == namedDirectory.st_dev,
            heldDirectory.st_ino == namedDirectory.st_ino else { throw IOSVaultFailure.storage }
      let descriptor = openat(directoryDescriptor, name,
        O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
      guard descriptor >= 0 else { throw IOSVaultFailure.storage }
      defer { close(descriptor) }
      var held = stat(), named = stat()
      guard fstat(descriptor, &held) == 0, held.st_mode & S_IFMT == S_IFREG,
            held.st_uid == getuid(), held.st_nlink == 1, held.st_mode & 0o077 == 0,
            held.st_size >= 0, held.st_size <= IOSVaultPendingCreationCodec.bytes,
            fstatat(directoryDescriptor, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
            held.st_dev == named.st_dev, held.st_ino == named.st_ino else {
        throw IOSVaultFailure.storage
      }
      let staged: IOSVaultPendingCreation?
      if held.st_size == IOSVaultPendingCreationCodec.bytes {
        var bytes = Data(count: IOSVaultPendingCreationCodec.bytes)
        guard bytes.withUnsafeMutableBytes({ Darwin.pread(descriptor, $0.baseAddress, $0.count, 0) }) == bytes.count
        else { throw IOSVaultFailure.storage }
        staged = try? IOSVaultPendingCreationCodec.decode(bytes)
      } else { staged = nil }

      func requireCurrentTemporary() throws {
        guard fstatat(directoryDescriptor, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
              held.st_dev == named.st_dev, held.st_ino == named.st_ino,
              lstat(directory.path, &namedDirectory) == 0,
              heldDirectory.st_dev == namedDirectory.st_dev,
              heldDirectory.st_ino == namedDirectory.st_ino else {
          throw IOSVaultFailure.storage
        }
      }
      func removeCurrentTemporary() throws {
        try requireCurrentTemporary()
        guard unlinkat(directoryDescriptor, name, 0) == 0 else { throw IOSVaultFailure.storage }
        try syncDirectory(directory)
      }
      let kind = String(parts[1])
      switch (pending, kind, staged) {
      // With no fixed journal, a prepare temporary never reached its only
      // publication point. No Keychain mutation can have followed. Its exact
      // transaction-shaped name plus the private parent and held safe inode
      // are sufficient to retire even a short or corrupt pre-publication file.
      case (nil, "prepare", _):
        try removeCurrentTemporary()
      // The fixed PREPARED journal proves the authorize swap and SecItemAdd
      // have not happened. A partial authorize write is likewise noncustodial.
      case (.some(let current), "authorize", nil) where current.state == .prepared &&
        current.transactionId.map({ String(format: "%02x", $0) }).joined() == id:
        try removeCurrentTemporary()
      case (.some(let current), "authorize", .some(let next))
        where current.state == .prepared && next.state == .authorized &&
              current.network == next.network && current.transactionId == next.transactionId &&
              current.transactionId.map({ String(format: "%02x", $0) }).joined() == id:
        // A complete state transition may be published only with the same
        // protection attributes required of the fixed journal.
        try verifyAttributes(temporary)
        try requireCurrentTemporary()
        guard renameatx_np(directoryDescriptor, name, directoryDescriptor, "vault.creation.pending",
                           UInt32(RENAME_SWAP)) == 0,
              try readPending(temporary) == current, unlink(temporary.path) == 0 else {
          throw IOSVaultFailure.storage
        }
        try syncDirectory(directory)
      case (.some(let current), "authorize", .some(let previous))
        where current.state == .authorized && previous.state == .prepared &&
              current.network == previous.network && current.transactionId == previous.transactionId &&
              current.transactionId.map({ String(format: "%02x", $0) }).joined() == id:
        try verifyAttributes(temporary)
        try removeCurrentTemporary()
      default: throw IOSVaultFailure.storage
      }
      return try readPendingCreation()
    } catch let failure as IOSVaultFailure { throw failure }
    catch { throw IOSVaultFailure.storage }
  }

  func commitNew() throws {
    do {
      guard try readForm() == nil else { throw IOSVaultFailure.storage }
      try prepareDirectory()
      let temporary = directory.appendingPathComponent(".creation-marker-\(UUID().uuidString).tmp")
      let descriptor = open(temporary.path,
        O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
      guard descriptor >= 0 else { throw IOSVaultFailure.storage }
      defer { close(descriptor); _ = unlink(temporary.path) }
      let bytes = IOSVaultExpectationCodec.encode(network)
      try bytes.withUnsafeBytes { source in
        var offset = 0
        while offset < source.count {
          let count = Darwin.write(descriptor, source.baseAddress!.advanced(by: offset), source.count - offset)
          guard count > 0 else { throw IOSVaultFailure.storage }
          offset += count
        }
      }
      try protectAndExclude(temporary)
      guard fsync(descriptor) == 0,
            renamex_np(temporary.path, path.path, UInt32(RENAME_EXCL)) == 0
      else { throw IOSVaultFailure.storage }
      try syncDirectory(directory)
      guard try readForm() == .bound(network, adopted: false) else { throw IOSVaultFailure.storage }
      // Never delete a published marker or Keychain item after uncertainty.
    } catch { throw IOSVaultFailure.storage }
  }

  /// One held directory, the exact held legacy marker inode and a protected,
  /// synced replacement. `renameatx_np(RENAME_SWAP)` is the single commit
  /// point: before it the legacy marker is untouched; after it the swapped-out
  /// file must be that exact legacy inode, which is then unlinked.
  func commitAdoption() throws {
    guard network == .mainnet else { throw IOSVaultFailure.storage }
    var committed = false
    do {
      guard try readForm() == .legacy, let directoryDescriptor = try openRead(directory) else {
        throw IOSVaultFailure.storage
      }
      defer { Darwin.close(directoryDescriptor) }
      var held = stat(), current = stat()
      guard fstat(directoryDescriptor, &held) == 0, held.st_mode & S_IFMT == S_IFDIR,
            held.st_uid == getuid(), held.st_mode & 0o077 == 0,
            lstat(directory.path, &current) == 0, current.st_dev == held.st_dev, current.st_ino == held.st_ino
      else { throw IOSVaultFailure.storage }
      try verifyAttributes(directory)
      let marker = openat(directoryDescriptor, "vault.expected", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
      guard marker >= 0 else { throw IOSVaultFailure.storage }
      defer { Darwin.close(marker) }
      var legacy = stat()
      guard fstat(marker, &legacy) == 0, legacy.st_mode & S_IFMT == S_IFREG, legacy.st_uid == getuid(),
            legacy.st_nlink == 1, legacy.st_mode & 0o077 == 0, legacy.st_size == IOSVaultExpectationCodec.bytes
      else { throw IOSVaultFailure.storage }
      var bytes = Data(count: IOSVaultExpectationCodec.bytes)
      guard bytes.withUnsafeMutableBytes({ Darwin.pread(marker, $0.baseAddress, $0.count, 0) }) == bytes.count,
            bytes == IOSVaultExpectationCodec.legacy else { throw IOSVaultFailure.storage }
      let name = ".expectation-\(UUID().uuidString).tmp"
      let temporary = directory.appendingPathComponent(name)
      let descriptor = openat(directoryDescriptor, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
      guard descriptor >= 0 else { throw IOSVaultFailure.storage }
      // Only an uncommitted temporary is ours to remove here. After the swap
      // that name is unlinked solely once it is proven to be the legacy inode.
      defer { Darwin.close(descriptor); if !committed { _ = unlinkat(directoryDescriptor, name, 0) } }
      let replacement = IOSVaultExpectationCodec.encode(network, adopted: true)
      try replacement.withUnsafeBytes { source in
        var offset = 0
        while offset < source.count {
          let count = Darwin.write(descriptor, source.baseAddress!.advanced(by: offset), source.count - offset)
          guard count > 0 else { throw IOSVaultFailure.storage }
          offset += count
        }
      }
      try protectAndExclude(temporary)
      guard fsync(descriptor) == 0 else { throw IOSVaultFailure.storage }
      #if DEBUG
      try testAdoptionStep?("swap")
      #endif
      guard fstatat(directoryDescriptor, "vault.expected", &current, AT_SYMLINK_NOFOLLOW) == 0,
            current.st_dev == legacy.st_dev, current.st_ino == legacy.st_ino,
            lstat(directory.path, &current) == 0, current.st_dev == held.st_dev, current.st_ino == held.st_ino,
            renameatx_np(directoryDescriptor, name, directoryDescriptor, "vault.expected", UInt32(RENAME_SWAP)) == 0
      else { throw IOSVaultFailure.storage }
      committed = true
      #if DEBUG
      try testAdoptionStep?("retire-marker")
      #endif
      // The swapped-out name must hold exactly the held legacy marker.
      guard fstatat(directoryDescriptor, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
            current.st_dev == legacy.st_dev, current.st_ino == legacy.st_ino,
            unlinkat(directoryDescriptor, name, 0) == 0
      else { throw IOSVaultFailure.adoptionUncertain }
      #if DEBUG
      try testAdoptionStep?("sync")
      #endif
      guard fsync(directoryDescriptor) == 0, try readForm() == .bound(network, adopted: true)
      else { throw IOSVaultFailure.adoptionUncertain }
    } catch {
      // Before the swap nothing changed. After it nothing is reverted or deleted.
      throw committed ? IOSVaultFailure.adoptionUncertain : IOSVaultFailure.storage
    }
  }

  /// Verify and unlink only the fixed, valid public marker from one held
  /// directory. ENOENT alone proves absence; unknown I/O is never empty.
  func removeVerified() throws {
    let prepared = try prepareRemoval()
    do {
      try prepared.removeVerified()
      try prepared.close()
    } catch {
      try? prepared.close()
      throw IOSVaultFailure.storage
    }
  }

  func prepareRemoval() throws -> IOSPreparedVaultExpectationRemoval {
    #if DEBUG
    try testBeforeRemoval?("open")
    #endif
    guard try recoverCreationJournal() == nil else { throw IOSVaultFailure.storage }
    guard try readForm() != nil else { throw IOSVaultFailure.missing }
    guard let descriptor = try openRead(directory) else { throw IOSVaultFailure.storage }
    var transferred = false
    defer { if !transferred { Darwin.close(descriptor) } }
    var held = stat()
    guard fstat(descriptor, &held) == 0, held.st_mode & S_IFMT == S_IFDIR,
          held.st_uid == getuid(), held.st_mode & 0o077 == 0
    else { throw IOSVaultFailure.storage }
    try verifyAttributes(directory)
    let marker = openat(descriptor, "vault.expected", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard marker >= 0 else { throw IOSVaultFailure.storage }
    defer { if !transferred { Darwin.close(marker) } }
    var item = stat()
    guard fstat(marker, &item) == 0, item.st_mode & S_IFMT == S_IFREG,
          item.st_uid == getuid(), item.st_nlink == 1, item.st_mode & 0o077 == 0,
          item.st_size == IOSVaultExpectationCodec.bytes
    else { throw IOSVaultFailure.storage }
    try verifyAttributes(path)
    var bytes = Data(count: IOSVaultExpectationCodec.bytes)
    let count = bytes.withUnsafeMutableBytes { Darwin.pread(marker, $0.baseAddress, $0.count, 0) }
    guard count == bytes.count else { throw IOSVaultFailure.storage }
    let form = try IOSVaultExpectationCodec.decode(bytes)
    let prepared = Prepared(owner: self, directory: descriptor, marker: marker,
      directoryIdentity: held, markerIdentity: item, form: form)
    // The prepared object now owns both descriptors, including on recheck error.
    transferred = true
    do { try prepared.requireCurrent(); return prepared }
    catch { try? prepared.close(); throw IOSVaultFailure.storage }
  }

  private final class Prepared: IOSPreparedVaultExpectationRemoval {
    private let lock = NSRecursiveLock()
    private let owner: IOSFileVaultExpectations
    private let directory: Int32
    private let marker: Int32
    private let directoryIdentity: stat
    private let markerIdentity: stat
    let form: IOSVaultExpectationForm
    private var closed = false
    private var removed = false

    init(owner: IOSFileVaultExpectations, directory: Int32, marker: Int32,
         directoryIdentity: stat, markerIdentity: stat, form: IOSVaultExpectationForm) {
      self.owner = owner; self.directory = directory; self.marker = marker
      self.directoryIdentity = directoryIdentity; self.markerIdentity = markerIdentity
      self.form = form
    }

    deinit { try? close() }

    private func synchronized<T>(_ body: () throws -> T) rethrows -> T {
      lock.lock(); defer { lock.unlock() }
      return try body()
    }

    private func requireDirectory() throws {
      guard !closed else { throw IOSVaultFailure.storage }
      var held = stat(), current = stat()
      guard fstat(directory, &held) == 0,
            held.st_mode & S_IFMT == S_IFDIR, held.st_uid == getuid(), held.st_mode & 0o077 == 0,
            held.st_dev == directoryIdentity.st_dev, held.st_ino == directoryIdentity.st_ino,
            lstat(owner.directory.path, &current) == 0,
            current.st_dev == held.st_dev, current.st_ino == held.st_ino
      else { throw IOSVaultFailure.storage }
      try owner.verifyAttributes(owner.directory)
      // Attribute APIs resolve paths. They cannot substitute a different inode
      // for the already-open directory, even when that inode is also protected.
      guard lstat(owner.directory.path, &current) == 0,
            current.st_dev == held.st_dev, current.st_ino == held.st_ino
      else { throw IOSVaultFailure.storage }
    }

    func requireCurrent() throws { try synchronized { try requireCurrentLocked() } }

    private func requireCurrentLocked() throws {
      try requireDirectory()
      guard !removed else { throw IOSVaultFailure.storage }
      var held = stat(), current = stat()
      guard fstat(marker, &held) == 0,
            held.st_mode & S_IFMT == S_IFREG, held.st_uid == getuid(), held.st_nlink == 1,
            held.st_mode & 0o077 == 0, held.st_size == IOSVaultExpectationCodec.bytes,
            held.st_dev == markerIdentity.st_dev, held.st_ino == markerIdentity.st_ino,
            fstatat(directory, "vault.expected", &current, AT_SYMLINK_NOFOLLOW) == 0,
            current.st_dev == held.st_dev, current.st_ino == held.st_ino
      else { throw IOSVaultFailure.storage }
      try owner.verifyAttributes(owner.path)
      var bytes = Data(count: IOSVaultExpectationCodec.bytes)
      let count = bytes.withUnsafeMutableBytes { Darwin.pread(marker, $0.baseAddress, $0.count, 0) }
      guard count == bytes.count, try IOSVaultExpectationCodec.decode(bytes) == form else { throw IOSVaultFailure.storage }
      guard fstatat(directory, "vault.expected", &current, AT_SYMLINK_NOFOLLOW) == 0,
            current.st_dev == held.st_dev, current.st_ino == held.st_ino
      else { throw IOSVaultFailure.storage }
      try requireDirectory()
    }

    func removeVerified() throws { try synchronized { try removeVerifiedLocked() } }

    private func removeVerifiedLocked() throws {
      try requireCurrent()
      #if DEBUG
      try owner.testBeforeRemoval?("unlink")
      #endif
      try requireCurrent()
      guard unlinkat(directory, "vault.expected", 0) == 0 else { throw IOSVaultFailure.storage }
      removed = true
      #if DEBUG
      try owner.testBeforeRemoval?("sync")
      #endif
      guard fsync(directory) == 0 else { throw IOSVaultFailure.storage }
      #if DEBUG
      try owner.testBeforeRemoval?("absence")
      #endif
      try requireAbsent()
      #if DEBUG
      try owner.testBeforeRemoval?("directory")
      #endif
      try requireAbsent()
    }

    func requireAbsent() throws { try synchronized { try requireAbsentLocked() } }

    private func requireAbsentLocked() throws {
      try requireDirectory()
      guard removed else { throw IOSVaultFailure.storage }
      var current = stat()
      let observation = fstatat(directory, "vault.expected", &current, AT_SYMLINK_NOFOLLOW)
      guard observation == -1, errno == ENOENT else { throw IOSVaultFailure.storage }
    }

    func close() throws { try synchronized { try closeLocked() } }

    private func closeLocked() throws {
      guard !closed else { return }
      closed = true
      #if DEBUG
      let cut = Result { try owner.testBeforeRemoval?("close") }
      #endif
      let markerClosed = Darwin.close(marker)
      let directoryClosed = Darwin.close(directory)
      guard markerClosed == 0, directoryClosed == 0 else { throw IOSVaultFailure.storage }
      #if DEBUG
      try cut.get()
      #endif
    }
  }
}
