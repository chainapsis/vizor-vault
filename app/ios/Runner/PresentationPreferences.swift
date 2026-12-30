import Darwin
import Foundation
import UIKit

/// Canonical current namespaces. Mainnet retains its existing paths.
enum IOSVaultNamespace {
  static func directory(_ root: URL, name: String) -> URL {
    root.appendingPathComponent(name, isDirectory: true)
  }
}

enum IOSPresentationFailure: Error, Equatable { case invalid, unavailable, storage, busy }

/// Reports lifecycle, Lock and hidden close to their one Rust owner and runs
/// what it returns: effects from the lowest bit up, one timer, one worker step.
/// Everything here belongs to the main thread except an admission check.
final class IOSLifecycleDriver {
  typealias Schedule = (TimeInterval, @escaping () -> Void) -> () -> Void
  typealias Report = (_ event: UInt32, _ nowMs: UInt64, _ facts: UInt32, _ arg: UInt64) -> VaultLifecycleResult
  private let now: () -> UInt64
  private let schedule: Schedule
  private let report: Report
  var worker: DispatchQueue
  var deviceSafe: () -> Bool = { UIApplication.shared.isProtectedDataAvailable }
  var facts: () -> UInt32 = { 0 }
  var effect: (UInt32) -> Void = { _ in }
  var dirtyOwner: (UInt32) -> Void = { _ in }
  /// Runs on main after each worker `DRAIN` result has been applied.
  var drainApplied: () -> Void = {}
  private var cancelTimer: (() -> Void)?
  /// The callers each waiting ticket still owes an answer.
  private var replies: [UInt64: [(UInt32) -> Void]] = [:]
  /// A worker step, or the wake that settles it, is still due.
  private(set) var draining = false
  #if DEBUG
  /// Runs on the worker before the first step of a Lock.
  var testBeforeLock: (() -> Void)?
  #endif

  init(worker: DispatchQueue, now: @escaping () -> UInt64 = IOSMonotonicClock.milliseconds,
       schedule: @escaping Schedule = { delay, callback in
         let work = DispatchWorkItem(block: callback)
         DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
         return { work.cancel() }
       },
       report: @escaping Report = { vault_lifecycle_event($0, $1, $2, $3) }) {
    self.worker = worker; self.now = now; self.schedule = schedule; self.report = report
  }
  deinit { cancelTimer?() }

  func admitsProtectedWork() -> Bool { send(VAULT_LIFECYCLE_ADMISSION).flags & VAULT_LIFECYCLE_FLAG_ADMITTED != 0 }
  /// `screenLost`: this process can no longer show private work.
  func lockImmediately(screenLost: Bool = false) { send(VAULT_LIFECYCLE_LOCK_NOW, screenLost ? 1 : 0) }
  func didEnterBackground() { send(VAULT_LIFECYCLE_BACKGROUND) }

  @discardableResult
  func send(_ event: UInt32, _ arg: UInt64 = 0, facts own: UInt32? = nil,
            within barrier: (() -> VaultLifecycleResult) -> VaultLifecycleResult = { $0() }) -> VaultLifecycleResult {
    // Any thread may ask for an admission, so it reads only the device.
    let seen = (deviceSafe() ? VAULT_FACT_DEVICE_SAFE : 0) | (own ?? (event == VAULT_LIFECYCLE_ADMISSION ? 0 : facts()))
    let result = barrier { report(event, now(), seen, arg) }
    let ticket = event == VAULT_LIFECYCLE_WAKE ? arg : 0
    if Thread.isMainThread { apply(result, ticket) } else { DispatchQueue.main.async { self.apply(result, ticket) } }
    return result
  }

  /// Answers now, or when Rust answers the ticket it granted.
  func answer(_ result: VaultLifecycleResult, _ callback: @escaping (UInt32) -> Void) {
    if result.reply != 0 { callback(result.reply) } else { replies[result.ticket, default: []].append(callback) }
  }

  func apply(_ result: VaultLifecycleResult, _ ticket: UInt64 = 0) {
    // First, because an effect may report again and its timer is the newer one.
    if result.wake_ms > 0 {
      cancelTimer?()
      cancelTimer = schedule(Double(result.wake_ms) / 1_000) { [weak self] in self?.wake() }
    }
    for bit in 0..<UInt32.bitWidth where result.effects & 1 << bit != 0 { effect(1 << bit) }
    for bit in 0..<UInt32.bitWidth where result.dirty_owners & 1 << bit != 0 { dirtyOwner(1 << bit) }
    if result.flags & VAULT_LIFECYCLE_FLAG_DRAIN != 0 {
      #if DEBUG
      if result.effects != 0, let testBeforeLock { worker.async(execute: testBeforeLock) }
      #endif
      draining = true
      worker.async { [self] in
        let step = report(VAULT_LIFECYCLE_DRAIN, now(), 0, 0)
        DispatchQueue.main.async {
          self.apply(step, 0)
          self.drainApplied()
        }
      }
    }
    if result.reply != 0 { replies.removeValue(forKey: ticket)?.forEach { $0(result.reply) } }
  }

  private func wake() {
    draining = false
    for ticket in replies.isEmpty ? [0] : replies.keys.sorted() { send(VAULT_LIFECYCLE_WAKE, ticket) }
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
}

/// Transport bounds only. Rust's vault-name rule (SECURITY.md) judges the content.
enum IOSVaultAccountName {
  static let maxUTF8Bytes = Int(VAULT_LIMIT_VAULT_NAME_BYTES)
  static func withinTransportBounds(_ value: String) -> String? {
    value.utf8.count <= maxUTF8Bytes ? value : nil
  }
}

/// The profile image's two-digit channel name and Rust's number for it.
enum IOSVaultAvatar {
  static func name(_ number: UInt8) -> String { String(format: "%02d", number) }
  static func number(_ name: String) -> UInt8? { (1...UInt8(VAULT_LIMIT_AVATARS)).first { Self.name($0) == name } }
}

/// App-wide presentation preferences that contain no wallet identity or name.
final class IOSVaultPresentationStore {
  private let directory: URL
  private let themeAfterRename: () throws -> Void
  private var appThemeURL: URL { directory.appendingPathComponent("app-theme.v1") }

  init(directory: URL, themeAfterRename: @escaping () throws -> Void = {}) {
    self.directory = directory
    self.themeAfterRename = themeAfterRename
  }

  func pinShuffle(writing enabled: Bool? = nil, setupMarker: Bool = false) throws -> Bool {
    let defaultValue = !setupMarker
    let pinShuffleURL = directory.appendingPathComponent(
      setupMarker ? "pin-shuffle-setup.v1" : "pin-shuffle.v1"
    )
    if let enabled {
      try write(pinShuffleURL, bytes: Data([1, enabled ? 1 : 0]))
    }
    var info = stat()
    if lstat(directory.path, &info) != 0 {
      if errno == ENOENT && enabled == nil { return defaultValue }
      throw IOSPresentationFailure.storage
    }
    try validateDirectory()
    guard let bytes = try read(pinShuffleURL, maximum: 2) else {
      if enabled == nil { return defaultValue }
      throw IOSPresentationFailure.storage
    }
    guard bytes.count == 2, bytes[0] == 1, bytes[1] <= 1 else {
      throw IOSPresentationFailure.storage
    }
    return bytes[1] == 1
  }

  func readAppTheme() throws -> AppTheme {
    var info = stat()
    if lstat(directory.path, &info) != 0 {
      if errno == ENOENT { return .system }
      throw IOSPresentationFailure.storage
    }
    try validateDirectory()
    guard let bytes = try read(appThemeURL, maximum: 2) else { return .system }
    guard bytes.count == 2, bytes[0] == 1,
          let theme = AppTheme(storedValue: bytes[1]) else { throw IOSPresentationFailure.storage }
    return theme
  }

  func writeAppTheme(_ theme: AppTheme) throws {
    try write(appThemeURL, bytes: Data([1, theme.storedValue]), afterRename: themeAfterRename)
    guard try readAppTheme() == theme else { throw IOSPresentationFailure.storage }
  }

  func vaultKeyboard(writing enabled: Bool? = nil) throws -> Bool {
    let vaultKeyboardURL = directory.appendingPathComponent(
      "vault-keyboard.v1"
    )
    if let enabled {
      try write(vaultKeyboardURL, bytes: Data([1, enabled ? 1 : 0]))
    }
    var info = stat()
    if lstat(directory.path, &info) != 0 {
      if errno == ENOENT && enabled == nil { return true }
      throw IOSPresentationFailure.storage
    }
    try validateDirectory()
    guard let bytes = try read(vaultKeyboardURL, maximum: 2) else {
      if enabled == nil { return true }
      throw IOSPresentationFailure.storage
    }
    guard bytes.count == 2, bytes[0] == 1, bytes[1] <= 1 else {
      throw IOSPresentationFailure.storage
    }
    return bytes[1] == 1
  }

  func appLanguage(writing choice: AppLanguageChoice? = nil) throws -> AppLanguageChoice {
    let url = directory.appendingPathComponent("app-language.v1")
    if let choice {
      try write(url, bytes: Data([1, choice.storedValue]))
    }
    var info = stat()
    if lstat(directory.path, &info) != 0 {
      if errno == ENOENT && choice == nil { return .system }
      throw IOSPresentationFailure.storage
    }
    try validateDirectory()
    guard let bytes = try read(url, maximum: 2) else {
      if choice == nil { return .system }
      throw IOSPresentationFailure.storage
    }
    guard bytes.count == 2, bytes[0] == 1,
          let stored = AppLanguageChoice(storedValue: bytes[1]) else { throw IOSPresentationFailure.storage }
    return stored
  }

  static func forApp() -> IOSVaultPresentationStore {
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    return IOSVaultPresentationStore(directory: IOSVaultNamespace.directory(
      support, name: "vault-presentation-v1"))
  }

  private func validateDirectory() throws {
    let descriptor = open(directory.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { throw IOSPresentationFailure.storage }
    defer { close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
      throw IOSPresentationFailure.storage
    }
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

}

func iosPolicyProtectionVerify(
  _: UnsafeMutableRawPointer?, _ path: UnsafePointer<CChar>?, _ directory: UInt32
) -> UInt32 {
  guard let path else { return 1 }
  let item = String(cString: path), permissions = directory != 0 ? 0o700 : 0o600
  do {
    let attributes = try FileManager.default.attributesOfItem(atPath: item)
    // 2 is a confirmed mismatch after the attributes were read; 1 stays a
    // failed check that could not establish mismatch.
    guard let observed = attributes[.posixPermissions] as? NSNumber,
          observed.intValue & 0o777 == permissions else { return 2 }
    // Simulator-only test/E2E builds explicitly substitute the protection
    // observation: Foundation reports no NSFileProtectionKey even after the
    // real setter succeeds. Permissions, backup exclusion and every filesystem
    // operation remain real; device and release builds keep the strict check.
    #if !(DEBUG && targetEnvironment(simulator))
    let protection = (attributes[.protectionKey] as? FileProtectionType)?.rawValue
      ?? (attributes[.protectionKey] as? String)
    guard protection == FileProtectionType.complete.rawValue else { return 2 }
    #endif
    let values = try URL(fileURLWithPath: item, isDirectory: directory != 0)
      .resourceValues(forKeys: [.isExcludedFromBackupKey])
    return values.isExcludedFromBackup == true ? 0 : 2
  } catch { return 1 }
}

func iosStorageApplyFailure(_ error: NSError) -> UInt32 {
  if (error.domain == NSPOSIXErrorDomain && error.code == Int(ENOSPC)) ||
     (error.domain == NSCocoaErrorDomain && error.code == NSFileWriteOutOfSpaceError) {
    return 3
  }
  return 1
}

func iosPolicyProtectionApply(
  _ context: UnsafeMutableRawPointer?, _ path: UnsafePointer<CChar>?, _ directory: UInt32
) -> UInt32 {
  guard let path else { return 1 }
  let item = String(cString: path), permissions = directory != 0 ? 0o700 : 0o600
  do {
    try FileManager.default.setAttributes([
      .protectionKey: FileProtectionType.complete, .posixPermissions: permissions,
    ], ofItemAtPath: item)
    var target = URL(fileURLWithPath: item, isDirectory: directory != 0), values = URLResourceValues()
    values.isExcludedFromBackup = true
    try target.setResourceValues(values)
    target.removeAllCachedResourceValues()
  } catch { return iosStorageApplyFailure(error as NSError) }
  return iosPolicyProtectionVerify(context, path, directory)
}

/// Installs Rust's wallet storage area once per process on the native worker.
/// Pending means this process already installed the same area; keep it installed.
final class IOSWalletStorage {
  static let shared = IOSWalletStorage()
  static var defaultDirectory: URL {
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    return IOSVaultNamespace.directory(support, name: "vault-root-v1")
  }
  private let lock = NSLock()
  private var installed = false
  #if DEBUG
  private var testPath: URL?
  var testBeforeInstall: (() -> Void)?
  #endif
  private init() {}

  func ensureInstalled() -> Bool {
    lock.lock()
    if installed { lock.unlock(); return true }
    lock.unlock()
    // File I/O and install belong to the Rust worker. A main-thread observation
    // before that bootstrap fails closed as unavailable instead of installing.
    guard !Thread.isMainThread else { return false }
    #if DEBUG
    testBeforeInstall?()
    #endif
    lock.lock(); defer { lock.unlock() }
    if installed { return true }
    #if DEBUG
    let directory = testPath ?? Self.defaultDirectory
    #else
    let directory = Self.defaultDirectory
    #endif
    var path = Array(directory.path.utf8)
    var protection = VaultStorageProtection(
      context: nil, apply: iosPolicyProtectionApply, verify: iosPolicyProtectionVerify)
    let status = path.withUnsafeBufferPointer { buffer in
      withUnsafePointer(to: &protection) {
        vault_storage_install(VAULT_STORAGE_AREA_VAULT, buffer.baseAddress, buffer.count, $0)
      }
    }
    installed = status == 0 || status == UInt32(VAULT_STATUS_PENDING)
    return installed
  }

  #if DEBUG
  /// RunnerTests install temporary Rust areas directly and mark the shared
  /// installer ready; the worker-thread install path has its own tests.
  func testMarkInstalled() {
    lock.lock(); installed = true; testPath = nil; lock.unlock()
  }
  func testResetInstalled(path: URL? = nil) {
    lock.lock(); installed = false; testPath = path; lock.unlock()
  }
  #endif
}

/// Thin relay to Rust's settings policy; native stores no setting state.
final class IOSPolicySettings {
  static let shared = IOSPolicySettings()
  private let lock = NSLock()
  private var installed = false
  private init() {}

  func ensureInstalled() -> Bool {
    lock.lock(); defer { lock.unlock() }
    if installed { return true }
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    var path = Array(IOSVaultNamespace.directory(support, name: "vault-policy-v1").path.utf8)
    var protection = VaultStorageProtection(context: nil, apply: iosPolicyProtectionApply, verify: iosPolicyProtectionVerify)
    let status = path.withUnsafeBufferPointer { buffer in
      withUnsafePointer(to: &protection) {
        vault_storage_install(VAULT_STORAGE_AREA_POLICY, buffer.baseAddress, buffer.count, $0)
      }
    }
    installed = status == 0
    return installed
  }

  func call(_ setting: UInt32, _ op: UInt32, _ value: UInt32,
            facts: UInt32, localDay: UInt32 = IOSWalletSecurityLog.localEpochDayU32()) -> (UInt32, UInt32) {
    assert(!Thread.isMainThread, "Policy storage must run on the Rust worker")
    guard ensureInstalled() else { return (UInt32(VAULT_STATUS_UNAVAILABLE), 0) }
    let result = vault_policy_setting_logged(setting, op, value, facts, localDay)
    if result.status == UInt32(VAULT_STATUS_OK), result.flags & VAULT_SECURITY_FLAG_LOG_FLUSH != 0 {
      IOSWalletSecurityLog.shared.scheduleFlush()
    }
    return (result.status, result.value)
  }
}

protocol IOSQrPresentationEffects {
  associatedtype Snapshot
  func begin(id: String, boostBrightness: Bool) throws -> Snapshot
  func end(_ snapshot: Snapshot)
}

final class IOSIdlePreferenceController {
  static let shared = IOSIdlePreferenceController()
  private let read: () -> Bool
  private let write: (Bool) -> Void
  private var prior: Bool?
  private var owners = Set<String>()
  private var secretOwners = Set<String>()

  init(read: @escaping () -> Bool = { UIApplication.shared.isIdleTimerDisabled },
       write: @escaping (Bool) -> Void = { UIApplication.shared.isIdleTimerDisabled = $0 }) {
    self.read = read; self.write = write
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

  /// Visual revocation is immediate even if native QR cleanup is still draining.
  func revokePresentations() {
    precondition(Thread.isMainThread)
    owners.removeAll()
    refreshGrant()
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
    guard !secretOwners.isEmpty || !owners.isEmpty else { releaseGrant(); return }
    if prior == nil { prior = read() }
    if !read() { write(true) }
  }

  private func releaseGrant() {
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
  static func shouldRestoreBrightness(current: CGFloat, applied: CGFloat) -> Bool {
    abs(current - applied) < 0.01
  }

  func end(_ snapshot: IOSSceneQrPresentationSnapshot) {
    if let applied = snapshot.appliedBrightness,
       Self.shouldRestoreBrightness(current: snapshot.screen.brightness, applied: applied) {
      snapshot.screen.brightness = snapshot.priorBrightness
    }
    _ = idle.end(owner: snapshot.idleOwner)
    observe(.ended)
  }
}

/// Holds the lease and the brightness to restore. Rust decides who may show.
final class IOSQrPresentationController<Effects: IOSQrPresentationEffects> {
  private struct Lease { let id: String; let snapshot: Effects.Snapshot }
  private let effects: Effects
  private var lease: Lease?
  init(effects: Effects) { self.effects = effects }

  func begin(id: String, facts: UInt32) throws -> Bool {
    precondition(Thread.isMainThread)
    let shown = vault_qr_display(facts | (lease.map { $0.id != id } == true ? VAULT_QR_HELD : 0))
    guard shown & VAULT_QR_SHOW != 0 else { return false }
    if lease == nil { lease = Lease(id: id, snapshot: try effects.begin(id: id, boostBrightness: shown & VAULT_QR_BRIGHT != 0)) }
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

enum IOSPresentationRequest {
  static func networkSwitch(_ value: Any?) -> (IOSVaultNetwork, IOSWalletSelectionSession)? {
    guard let source = value as? [String: Any], Set(source.keys) == ["version", "target", "session"],
          isVersionTwo(source["version"]), let number = source["target"] as? NSNumber,
          CFGetTypeID(number) != CFBooleanGetTypeID(), !CFNumberIsFloatType(number),
          let raw = UInt32(exactly: number.int64Value), let target = IOSVaultNetwork(rawValue: raw),
          target != .selected, let wire = source["session"] as? String,
          let session = IOSWalletSelectionSession(wire: wire) else { return nil }
    return (target, session)
  }

  static func lockWallet(_ value: Any?) -> Bool? {
    if read(value) { return false }
    guard var source = value as? [String: Any], Set(source.keys) == ["version", "publicFramePainted"],
          let painted = strictBoolean(source.removeValue(forKey: "publicFramePainted")), read(source) else { return nil }
    return painted
  }

  static func read(_ value: Any?) -> Bool {
    guard let source = value as? [String: Any], Set(source.keys) == ["version"],
          isVersionOne(source["version"]) else { return false }
    return true
  }
  static func experimentalSet(_ value: Any?) -> Bool? {
    guard let source = value as? [String: Any], Set(source.keys) == ["version", "enabled"],
          isVersionOne(source["version"]) else { return nil }
    return strictBoolean(source["enabled"])
  }
  static func autoLockSet(_ value: Any?) -> Int? {
    guard let source = value as? [String: Any], Set(source.keys) == ["version", "delaySeconds"],
          isVersionOne(source["version"]), let number = source["delaySeconds"] as? NSNumber,
          CFGetTypeID(number) != CFBooleanGetTypeID(),
          ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"].contains(String(cString: number.objCType)),
          autoLockDelays.contains(number.intValue) else { return nil }
    return number.intValue
  }
  static func selectedRead(_ value: Any?) -> Bool {
    guard let source = value as? [String: Any], Set(source.keys) == ["version"],
          isVersionTwo(source["version"]) else { return false }
    return true
  }
  static func selectedWrite(_ value: Any?) -> (String, IOSWalletSelectionSession, UInt8?)? {
    guard let source = value as? [String: Any],
          Set(source.keys) == ["version", "session", "name"] ||
            Set(source.keys) == ["version", "session", "name", "avatar"],
          isVersionTwo(source["version"]), let name = source["name"] as? String,
          let canonical = IOSVaultAccountName.withinTransportBounds(name),
          let session = (source["session"] as? String).flatMap(IOSWalletSelectionSession.init(wire:))
    else { return nil }
    var avatar: UInt8?
    if source.keys.contains("avatar") {
      guard let raw = source["avatar"] as? String,
            let parsed = IOSVaultAvatar.number(raw) else { return nil }
      avatar = parsed
    }
    return (canonical, session, avatar)
  }
  static func selectedAvatarWrite(_ value: Any?) -> (UInt8, IOSWalletSelectionSession)? {
    guard let source = value as? [String: Any],
          Set(source.keys) == ["version", "session", "avatar"],
          isVersionTwo(source["version"]), let raw = source["avatar"] as? String,
          let avatar = IOSVaultAvatar.number(raw),
          let session = (source["session"] as? String).flatMap(IOSWalletSelectionSession.init(wire:))
    else { return nil }
    return (avatar, session)
  }
  static func selectedSummary(_ value: Any?) -> IOSWalletSelectionSession? {
    guard let source = value as? [String: Any], Set(source.keys) == ["version", "session"],
          isVersionTwo(source["version"]), let wire = source["session"] as? String
    else { return nil }
    return IOSWalletSelectionSession(wire: wire)
  }
  static func selectedDisplayIdentity(_ value: Any?) -> (IOSWalletSelectionSession, UInt64)? {
    guard var source = value as? [String: Any],
          Set(source.keys) == ["version", "session", "viewingGeneration"],
          let wire = source.removeValue(forKey: "viewingGeneration") as? String,
          wire.utf8.count <= 20, let generation = UInt64(wire), generation > 0,
          String(generation) == wire, let session = selectedSummary(source) else { return nil }
    return (session, generation)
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

struct IOSAvatarContext: Equatable {
  enum Kind: Equatable { case base, hidden }
  let network: IOSVaultNetwork
  let networkEpoch: UInt64
  let kind: Kind
  let foreground: IOSLifecycleGate.Ticket
  let admission: IOSRustAdmission.Ticket
  let session: IOSWalletSelectionSession?
}

// Nikita Vault UI lib/core/theme/vizor_palette.dart SHA-256 c60cad1e63f6960617d24dd43d361ba5c2fff629dc7a5c1719110df43d51ae3e
// Nikita Vault UI lib/core/theme/tokens.dart SHA-256 10f411c320318a0052eb9b251b1e9ad595f004759ba98d00b07d570cf652fd1d
// Nikita Vault UI lib/core/theme/typography.dart SHA-256 fe75273a9567857f7bea9e7957b08e860b09ed3712aba5d71b6c5ebf66360cf2
// Nikita Vault UI lib/core/theme/motion.dart SHA-256 baef4eb900821db79dbf42b4a0b293c130e0ec2c7253975d7b3f19f32effb6af
/// Presentation roles shared by the native redesign screens.
enum IOSVaultFoundation {
  struct TypeRole {
    let size: CGFloat
    let lineHeight: CGFloat
    let weight: UIFont.Weight
    let tracking: CGFloat
    let tabular: Bool

    func font(compatibleWith traits: UITraitCollection?) -> UIFont {
      let style: UIFont.TextStyle = size >= 30 ? .title1 : size >= 22 ? .title2 : .body
      let base = UIFont.systemFont(ofSize: size, weight: weight)
      return UIFontMetrics(forTextStyle: style).scaledFont(for: base, compatibleWith: traits)
    }
  }

  static func color(light: UInt32, dark: UInt32) -> UIColor {
    UIColor { traits in
      let value = traits.userInterfaceStyle == .dark ? dark : light
      return UIColor(red: CGFloat(value >> 16 & 255) / 255,
        green: CGFloat(value >> 8 & 255) / 255, blue: CGFloat(value & 255) / 255,
        alpha: CGFloat(value >> 24) / 255)
    }
  }

  enum Light {
    static let canvas: UInt32 = 0xFFF7F7F7
    static let surface: UInt32 = 0xFFFFFFFF
    static let surfaceSunken: UInt32 = 0xFFEBEBEB
    static let surfacePressed: UInt32 = 0xFFE1E1E1
    static let ink: UInt32 = 0xFF141818
    static let inkSecondary: UInt32 = 0xFF626767
    static let inkTertiary: UInt32 = 0xFF858686
    static let hairline: UInt32 = 0xFFE1E1E1
    static let darkCard: UInt32 = 0xFF2E3232
    static let onDarkCard: UInt32 = 0xFFFFFFFF
    static let primary: UInt32 = 0xFF2E3232
    static let primaryPressed: UInt32 = 0xFF862D4E
    static let onPrimary: UInt32 = 0xFFEBEBEB
    static let accent: UInt32 = 0xFFA83861
    static let accentSoft: UInt32 = 0xFFF6EBEF
    static let ok: UInt32 = 0xFF007F49
    static let okSoft: UInt32 = 0x263BD38B
    static let warn: UInt32 = 0xFFEDB54A
    static let warnInk: UInt32 = 0xFF845B15
    static let onWarn: UInt32 = 0xFF141818
    static let warnSoft: UInt32 = 0xFFFBF1D6
    static let danger: UInt32 = 0xFFAB40BF
    static let dangerSoft: UInt32 = 0xFFF6ECF9
  }

  enum Dark {
    static let canvas: UInt32 = 0xFF1B1F1F
    static let surface: UInt32 = 0xFF232828
    static let surfaceSunken: UInt32 = 0xFF2D3232
    static let surfacePressed: UInt32 = 0xFF393E3E
    static let ink: UInt32 = 0xFFFFFFFF
    static let inkSecondary: UInt32 = 0xFFA3A4A4
    static let inkTertiary: UInt32 = 0xFF858686
    static let hairline: UInt32 = 0xFF2D3232
    static let darkCard: UInt32 = 0xFF393E3E
    static let onDarkCard: UInt32 = 0xFFF7F7F7
    static let primary: UInt32 = 0xFFF7F7F7
    static let primaryPressed: UInt32 = 0xFF862D4E
    static let onPrimary: UInt32 = 0xFF1B1F1F
    static let accent: UInt32 = 0xFFC4476F
    static let accentInk: UInt32 = 0xFFCF92A8
    static let accentSoft: UInt32 = 0xFF32111D
    static let ok: UInt32 = 0xFF3BD38B
    static let okSoft: UInt32 = 0x260DC87D
    static let warn: UInt32 = 0xFFF0BF5E
    static let warnInk: UInt32 = 0xFFEFC66E
    static let onWarn: UInt32 = 0xFF141818
    static let warnSoft: UInt32 = 0xFF3A2E12
    static let danger: UInt32 = 0xFFC06ECE
    static let dangerSoft: UInt32 = 0xFF2F133A
  }

  static let display = TypeRole(size: 36, lineHeight: 40, weight: .bold, tracking: -0.5, tabular: false)
  static let title = TypeRole(size: 30, lineHeight: 36, weight: .bold, tracking: -0.6, tabular: false)
  static let title2 = TypeRole(size: 22, lineHeight: 28, weight: .semibold, tracking: -0.35, tabular: false)
  static let headline = TypeRole(size: 17, lineHeight: 22, weight: .semibold, tracking: -0.41, tabular: false)
  static let body = TypeRole(size: 17, lineHeight: 24, weight: .regular, tracking: -0.41, tabular: false)
  static let callout = TypeRole(size: 16, lineHeight: 22, weight: .regular, tracking: -0.31, tabular: false)
  static let footnote = TypeRole(size: 16, lineHeight: 21, weight: .medium, tracking: -0.31, tabular: true)
  static let caption = TypeRole(size: 16, lineHeight: 21, weight: .medium, tracking: -0.31, tabular: true)
  static let word = TypeRole(size: 17, lineHeight: 22, weight: .medium, tracking: -0.2, tabular: false)
  static let keypad = TypeRole(size: 28, lineHeight: 28, weight: .bold, tracking: 0, tabular: true)
  static let pressMillis = 120
  static let quickMillis = 180
  static let baseMillis = 260
  static let entranceMillis = 420
  static let staggerMillis = 45
  static let settleMillis = 450
  static let cardRadius: CGFloat = 24
  static let raisedRadius: CGFloat = 24
  static let rowRadius: CGFloat = 16
  static let chipRadius: CGFloat = 10
  static let outlineWidth: CGFloat = 3
}
