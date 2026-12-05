import Darwin
import Foundation
import UIKit

enum IOSPresentationFailure: Error, Equatable { case invalid, unavailable, storage, busy }

/// Process-wide selection-lock timing, separate from immediate private-input retirement.
/// The clock and protected-data check also run on worker admission, not just timers.
final class IOSAutoLockController {
  typealias Schedule = (TimeInterval, @escaping () -> Void) -> () -> Void
  private let mutex = NSLock()
  private let now: () -> TimeInterval
  private let protectedDataAvailable: () -> Bool
  private let schedule: Schedule
  private let requestLock: () -> Void
  private var background = false
  private var deadline: TimeInterval?
  private var epoch: UInt64 = 0
  private var cancelTimer: (() -> Void)?
  private var lockIssued = false
  private var blocked = false

  init(now: @escaping () -> TimeInterval = IOSMonotonicClock.now,
       protectedDataAvailable: @escaping () -> Bool = { UIApplication.shared.isProtectedDataAvailable },
       schedule: @escaping Schedule = { delay, callback in
         let work = DispatchWorkItem(block: callback)
         DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
         return { work.cancel() }
       }, requestLock: @escaping () -> Void) {
    self.now = now; self.protectedDataAvailable = protectedDataAvailable
    self.schedule = schedule; self.requestLock = requestLock
  }
  deinit { cancelTimer?() }

  var requiresCover: Bool {
    mutex.lock(); defer { mutex.unlock() }
    return blocked || !protectedDataAvailable()
  }

  @discardableResult
  func didEnterBackground(delaySeconds: Int, retirePrivate: () -> Void = {}) -> Bool {
    precondition([0, 30, 60].contains(delaySeconds))
    mutex.lock()
    guard !background else { mutex.unlock(); return false }
    background = true; epoch &+= 1
    deadline = now() + Double(delaySeconds)
    let observed = epoch
    mutex.unlock()
    retirePrivate()
    checkTimer(observed)
    return true
  }

  func didBecomeActive() {
    mutex.lock()
    let notify = enforceLocked()
    background = false; deadline = nil; epoch &+= 1
    cancelTimer?(); cancelTimer = nil
    mutex.unlock()
    if notify { requestLock() }
  }

  func admitsProtectedWork() -> Bool {
    mutex.lock()
    let notify = enforceLocked()
    let allowed = !background && !blocked && protectedDataAvailable()
    if allowed { lockIssued = false }
    mutex.unlock()
    if notify { requestLock() }
    return allowed
  }

  func lockImmediately() {
    mutex.lock(); let notify = requireLockLocked(); mutex.unlock()
    if notify { requestLock() }
  }

  /// Called only after the existing native lock/drain actually succeeds.
  func didLock() {
    mutex.lock(); blocked = false; mutex.unlock()
  }

  private func enforceLocked() -> Bool {
    let instant = now()
    if !protectedDataAvailable() || !instant.isFinite || deadline.map({ instant >= $0 }) == true {
      return requireLockLocked()
    }
    return false
  }

  private func requireLockLocked() -> Bool {
    let notify = !lockIssued
    lockIssued = true; deadline = nil; epoch &+= 1
    if notify { blocked = true }
    cancelTimer?(); cancelTimer = nil
    return notify
  }

  private func checkTimer(_ observed: UInt64) {
    mutex.lock()
    guard background, observed == epoch, let deadline else { mutex.unlock(); return }
    let notify = enforceLocked()
    guard self.deadline != nil else {
      mutex.unlock()
      if notify { requestLock() }
      return
    }
    let remaining = deadline - now()
    mutex.unlock()
    if notify { requestLock(); return }
    let cancel = schedule(max(0, remaining)) { [weak self] in self?.checkTimer(observed) }
    mutex.lock()
    if background, observed == epoch, self.deadline != nil { cancelTimer = cancel }
    else { cancel() }
    mutex.unlock()
  }
}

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

/// App-wide presentation preferences that contain no wallet identity or name.
final class IOSVaultPresentationStore: IOSQrAutoClosePreferenceStoring, IOSOneTimeAddressVerificationPreferenceStoring {
  private let directory: URL
  private let removeItem: (URL) throws -> Void
  private let qrFault: (IOSQrAutoCloseStoreFaultPoint) throws -> Void
  private let oneTimeFault: (IOSOneTimeAddressVerificationStoreFaultPoint) throws -> Void
  private var qrAutoCloseURL: URL { directory.appendingPathComponent("qr-auto-close.v1") }
  private var autoLockURL: URL { directory.appendingPathComponent("auto-lock.v1") }
  private var oneTimeAddressVerificationURL: URL {
    directory.appendingPathComponent("one-time-address-verification.v1")
  }

  private var oneTimePendingURL: URL { directory.appendingPathComponent("one-time-address-verification.pending") }
  private static let oneTimePending = Data("VZOTPND1".utf8)

  init(directory: URL,
       removeItem: @escaping (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) },
       qrFault: @escaping (IOSQrAutoCloseStoreFaultPoint) throws -> Void = { _ in },
       oneTimeFault: @escaping (IOSOneTimeAddressVerificationStoreFaultPoint) throws -> Void = { _ in }) {
    self.directory = directory; self.removeItem = removeItem; self.qrFault = qrFault
    self.oneTimeFault = oneTimeFault
  }

  func readAutoLockDelay() throws -> Int {
    var info = stat()
    if lstat(directory.path, &info) != 0 {
      if errno == ENOENT { return 30 }
      throw IOSPresentationFailure.storage
    }
    try validateDirectoryForQrPreference()
    guard let bytes = try read(autoLockURL, maximum: 2) else { return 30 }
    guard bytes.count == 2, bytes[0] == 1, [0, 30, 60].contains(bytes[1]) else {
      throw IOSPresentationFailure.storage
    }
    return Int(bytes[1])
  }

  func writeAutoLockDelay(_ seconds: Int) throws {
    guard [0, 30, 60].contains(seconds) else { throw IOSPresentationFailure.invalid }
    try write(autoLockURL, bytes: Data([1, UInt8(seconds)]))
    guard try readAutoLockDelay() == seconds else { throw IOSPresentationFailure.storage }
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

  private enum QrAutoCloseRaw { case absent, canonicalOn, unavailable }
  private static let qrAutoCloseOn = Data("VZQRAUTO1".utf8)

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
  static func autoLockSet(_ value: Any?) -> Int? {
    guard let source = value as? [String: Any], Set(source.keys) == ["version", "delaySeconds"],
          isVersionOne(source["version"]), let number = source["delaySeconds"] as? NSNumber,
          CFGetTypeID(number) != CFBooleanGetTypeID(),
          ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"].contains(String(cString: number.objCType)),
          [0, 30, 60].contains(number.int64Value) else { return nil }
    return number.intValue
  }
  static func selectedRead(_ value: Any?) -> Bool {
    guard let source = value as? [String: Any], Set(source.keys) == ["version"],
          isVersionTwo(source["version"]) else { return false }
    return true
  }
  static func selectedWrite(_ value: Any?) -> (String, IOSWalletSelectionSession, IOSVaultAvatar?)? {
    guard let source = value as? [String: Any],
          Set(source.keys) == ["version", "session", "name"] ||
            Set(source.keys) == ["version", "session", "name", "avatar"],
          isVersionTwo(source["version"]), let name = source["name"] as? String,
          let canonical = IOSVaultAccountName.canonical(name),
          let session = (source["session"] as? String).flatMap(IOSWalletSelectionSession.init(wire:))
    else { return nil }
    var avatar: IOSVaultAvatar?
    if source.keys.contains("avatar") {
      guard let raw = source["avatar"] as? String,
            let parsed = IOSVaultAvatar(rawValue: raw) else { return nil }
      avatar = parsed
    }
    return (canonical, session, avatar)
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
  static func selectedSummary(_ value: Any?) -> IOSWalletSelectionSession? {
    guard let source = value as? [String: Any], Set(source.keys) == ["version", "session"],
          isVersionTwo(source["version"]), let wire = source["session"] as? String
    else { return nil }
    return IOSWalletSelectionSession(wire: wire)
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
