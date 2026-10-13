import Darwin
import Foundation

/// Public installation state only: no key, address or account identity.
protocol IOSVaultExpectations {
  func read() throws -> Bool
  func commitNew() throws
  func removeVerified() throws
  func prepareRemoval() throws -> IOSPreparedVaultExpectationRemoval
}

/// Read-only preflight identity retained through native final confirmation.
/// Implementations must verify the same directory and marker before mutation.
protocol IOSPreparedVaultExpectationRemoval: AnyObject {
  func requireCurrent() throws
  func removeVerified() throws
  func requireAbsent() throws
  func close() throws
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
  static func encode() -> Data {
    Data([83, 69, 65, 76, 69, 88, 80, 0, 0, 1, 3, 0, 0, 0, 0, 0])
  }
  static func validate(_ value: Data) throws {
    guard value == encode() else { throw IOSVaultFailure.corrupt }
  }
}

/// Fixed-target, no-replace publication. Inspection never prepares directories
/// or repairs metadata. Callers serialize mutations through IOSVaultStorage.
final class IOSFileVaultExpectations: IOSVaultExpectations {
  let directory: URL
  private var path: URL { directory.appendingPathComponent("vault.expected") }

  init(directory: URL) { self.directory = directory }

  #if DEBUG
  private var testProtection: IOSVaultExpectationTestProtection?
  var testBeforeRemoval: ((String) throws -> Void)?
  convenience init(testDirectory: URL, testProtection: IOSVaultExpectationTestProtection) {
    self.init(directory: testDirectory)
    self.testProtection = testProtection
  }
  #endif

  static func forApp() -> IOSFileVaultExpectations {
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    return IOSFileVaultExpectations(directory: support.appendingPathComponent("vault-v1", isDirectory: true))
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
    guard try directoryPresent() else { return false }
    guard let descriptor = try openRead(path) else { return false }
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
    try IOSVaultExpectationCodec.validate(bytes)
    return true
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

  func commitNew() throws {
    do {
      guard try !read() else { throw IOSVaultFailure.storage }
      if try !directoryPresent() {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
          attributes: [.protectionKey: FileProtectionType.complete, .posixPermissions: 0o700])
        try protectAndExclude(directory)
      }
      guard try directoryPresent() else { throw IOSVaultFailure.storage }
      try syncDirectory(directory.deletingLastPathComponent())
      try syncDirectory(directory.deletingLastPathComponent().deletingLastPathComponent())
      let temporary = directory.appendingPathComponent(".expectation-\(UUID().uuidString).tmp")
      let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_NONBLOCK, 0o600)
      guard descriptor >= 0 else { throw IOSVaultFailure.storage }
      defer { close(descriptor); _ = unlink(temporary.path) }
      let bytes = IOSVaultExpectationCodec.encode()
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
      guard try read() else { throw IOSVaultFailure.storage }
      // Never delete a published marker or Keychain item after uncertainty.
    } catch { throw IOSVaultFailure.storage }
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
    guard try read() else { throw IOSVaultFailure.missing }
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
    try IOSVaultExpectationCodec.validate(bytes)
    let prepared = Prepared(owner: self, directory: descriptor, marker: marker,
      directoryIdentity: held, markerIdentity: item)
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
    private var closed = false
    private var removed = false

    init(owner: IOSFileVaultExpectations, directory: Int32, marker: Int32,
         directoryIdentity: stat, markerIdentity: stat) {
      self.owner = owner; self.directory = directory; self.marker = marker
      self.directoryIdentity = directoryIdentity; self.markerIdentity = markerIdentity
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
      guard count == bytes.count else { throw IOSVaultFailure.storage }
      try IOSVaultExpectationCodec.validate(bytes)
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
