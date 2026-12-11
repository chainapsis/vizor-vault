import CryptoKit
import Darwin
import Foundation

/// Fixed local activity kinds, matching the Rust log format. Never request-derived text.
enum IOSSecurityEventKind: UInt8, CaseIterable {
  case created = 1, restored, signed, network, ignored, settings, phraseViewed, failedUnlock
}
/// One log row: local calendar day (days since 1970-01-01) and how many times it happened in a row.
struct IOSSecurityLogEvent: Equatable {
  let kind: IOSSecurityEventKind
  let day: Int
  let count: Int
  var channelValue: [String: Any] { ["kind": Int(kind.rawValue), "day": day, "count": count] }
}

/// Credential-bound encrypted activity metadata, not a complete or tamper-proof audit trail.
/// Rust owns the row policy (merge, eviction, expiry). This class only moves the standard
/// vault's sealed bytes between Rust and one file, and forwards the extra-word vault's events
/// to Rust's in-memory log, which never reaches storage.
final class IOSWalletSecurityLog {
  static let capacity = 20
  static let sealedBytes = 211
  /// 9999-12-31 as a local epoch day; the same bound Rust enforces.
  static let maximumDay = 2_932_896
  static let shared: IOSWalletSecurityLog = {
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    let log = IOSWalletSecurityLog(
      directory: support.appendingPathComponent("security-log", isDirectory: true), verify: { path, directory in
        #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
        if let verify = testProtectionVerification { try verify(path, directory); return }
        #endif
        try verifyProtection(path, directory: directory)
      })
    log.discard(support.appendingPathComponent("security-log-v1", isDirectory: true))
    return log
  }()
  #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
  static var testProtectionVerification: ((URL, Bool) throws -> Void)?
  #endif
  private static let worker = DispatchQueue(label: "com.keplr.vizor.vault.security-events", qos: .utility)
  private static let pendingGate = NSLock()
  private static var pending = 0
  private let directory: URL
  private let today: () -> Int
  private let schedule: (@escaping () -> Void) throws -> Void
  private let protect: (URL, Bool) throws -> Void
  /// (command, stored sealed bytes, event or day, session, wallet id) -> reply extra.
  private let native: (UInt32, Data, Data, String, Data) throws -> Data
  private let verify: (URL, Bool) throws -> Void
  private let fileGate = NSLock()
  private let revisionGate = NSLock()
  private var revision: UInt64 = 0
  private var retired = Set<String>()

  init(directory: URL, today: @escaping () -> Int = { IOSWalletSecurityLog.localEpochDay() },
       schedule: @escaping (@escaping () -> Void) throws -> Void = IOSWalletSecurityLog.enqueue,
       protect: @escaping (URL, Bool) throws -> Void = IOSWalletSecurityLog.protectFile,
       verify: @escaping (URL, Bool) throws -> Void = IOSWalletSecurityLog.verifyProtection,
       native: @escaping (UInt32, Data, Data, String, Data) throws -> Data = IOSWalletSecurityLog.nativeOperation) {
    self.directory = directory; self.today = today; self.schedule = schedule; self.protect = protect; self.verify = verify; self.native = native
  }
  /// The device's local calendar date, counted in days from 1970-01-01.
  /// Only the preferred calendar's time zone is used; the date is always Gregorian.
  static func localEpochDay(at now: Date = Date(), calendar: Calendar = .current) -> Int {
    var local = Calendar(identifier: .gregorian)
    local.timeZone = calendar.timeZone
    let components = local.dateComponents([.year, .month, .day], from: now)
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(identifier: "UTC")!
    guard let midnight = utc.date(from: components) else { return -1 }
    return Int((midnight.timeIntervalSince1970 / 86_400).rounded(.down))
  }
  private static func enqueue(_ work: @escaping () -> Void) throws {
    pendingGate.lock()
    guard pending < 64 else { pendingGate.unlock(); throw IOSVaultFailure.busy }
    pending += 1; pendingGate.unlock()
    worker.async {
      defer { pendingGate.lock(); pending -= 1; pendingGate.unlock() }
      work()
    }
  }
  private static func protectFile(_ path: URL, directory: Bool) throws {
    try FileManager.default.setAttributes([
      .posixPermissions: directory ? 0o700 : 0o600,
      .protectionKey: FileProtectionType.complete,
    ], ofItemAtPath: path.path)
    var value = path; var resources = URLResourceValues(); resources.isExcludedFromBackup = true
    try value.setResourceValues(resources)
  }
  private static func verifyProtection(_ path: URL, directory: Bool) throws {
    let attributes = try FileManager.default.attributesOfItem(atPath: path.path)
    let protection = (attributes[.protectionKey] as? FileProtectionType)?.rawValue
      ?? (attributes[.protectionKey] as? String)
    var checked = path; checked.removeAllCachedResourceValues()
    guard protection == FileProtectionType.complete.rawValue,
          (attributes[.posixPermissions] as? NSNumber)?.intValue == (directory ? 0o700 : 0o600),
          try checked.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true else {
      throw IOSVaultFailure.storage
    }
  }
  private func key(_ walletID: Data) throws -> String {
    guard walletID.count == 16 else { throw IOSVaultFailure.invalidInput }
    var input = Data("vizor-vault-security-log-v1".utf8); input.append(walletID)
    return SHA256.hash(data: input).map { String(format: "%02x", $0) }.joined()
  }
  private func generation() -> UInt64 { revisionGate.lock(); defer { revisionGate.unlock() }; return revision }
  private static func bigEndian(_ value: Int) -> Data {
    Data([24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) })
  }

  /// Admission and enqueue do not wait for disk or delay the signing result.
  /// `failed` runs once, on any thread, if the event is not written for any reason.
  func record(_ ticket: IOSSecurityLogTicket, kind: IOSSecurityEventKind, count: Int = 1,
              failed: @escaping () -> Void = {}, current: @escaping () -> Bool) {
    let day = today()
    guard (0...Self.maximumDay).contains(day), (1...255).contains(count) else { return failed() }
    var event = Data([kind.rawValue]); event.append(Self.bigEndian(day)); event.append(UInt8(count))
    if ticket.hidden {
      do {
        try schedule { [self] in
          guard current(), (try? native(30, Data(), event, ticket.session, ticket.walletID)) != nil else { return failed() }
        }
      } catch { failed() }
      return
    }
    guard let key = try? key(ticket.walletID) else { return failed() }
    let expected = generation()
    do {
      try schedule { [self] in
        fileGate.lock(); defer { fileGate.unlock() }
        guard generation() == expected, !retired.contains(key), current() else { return failed() }
        var landed = false
        do {
          var existing = try readSealed(key) ?? Data()
          defer { existing.resetBytes(in: 0..<existing.count) }
          var sealed = try native(28, existing, event, ticket.session, ticket.walletID)
          defer { sealed.resetBytes(in: 0..<sealed.count) }
          try replace(key, sealed: sealed) { landed = true }
        } catch {
          // Activity recording never changes a protected action's outcome. Once in the
          // file, the event is written even if a later step fails.
          if !landed { failed() }
        }
      }
    } catch { failed() }
  }
  func read(_ ticket: IOSSecurityLogTicket, current: @escaping () -> Bool = { true }, completion: @escaping (Result<[IOSSecurityLogEvent], Error>) -> Void) {
    do {
      let key = ticket.hidden ? nil : try key(ticket.walletID)
      try schedule { [self] in
        completion(Result {
          let day = today()
          guard (0...Self.maximumDay).contains(day) else { throw IOSVaultFailure.unavailable }
          guard current() else { throw IOSVaultFailure.cancelled }
          let events: [IOSSecurityLogEvent]
          if let key {
            fileGate.lock(); defer { fileGate.unlock() }
            guard !retired.contains(key) else { throw IOSVaultFailure.cancelled }
            var existing = try readSealed(key) ?? Data()
            defer { existing.resetBytes(in: 0..<existing.count) }
            var plain = try native(29, existing, Self.bigEndian(day), ticket.session, ticket.walletID)
            events = try Self.decode(&plain)
          } else {
            var plain = try native(31, Data(), Self.bigEndian(day), ticket.session, ticket.walletID)
            events = try Self.decode(&plain)
          }
          guard current() else { throw IOSVaultFailure.cancelled }
          return events
        })
      }
    } catch { completion(.failure(error)) }
  }
  /// Plaintext from Rust: `[1][rows]` then `[kind][day u32 BE][count]` per row, newest first.
  /// Parses in place and erases the caller's buffer, valid or not.
  static func decode(_ plain: inout Data) throws -> [IOSSecurityLogEvent] {
    defer { plain.resetBytes(in: 0..<plain.count) }
    return try plain.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
      guard raw.count >= 2, raw[0] == 1, Int(raw[1]) <= capacity, raw.count == 2 + Int(raw[1]) * 6 else {
        throw IOSVaultFailure.storage
      }
      return try (0..<Int(raw[1])).map { index in
        let offset = 2 + index * 6
        guard let kind = IOSSecurityEventKind(rawValue: raw[offset]) else { throw IOSVaultFailure.storage }
        let day = (1...4).reduce(0) { ($0 << 8) | Int(raw[offset + $1]) }
        let count = Int(raw[offset + 5])
        guard day <= maximumDay, count >= 1 else { throw IOSVaultFailure.storage }
        return IOSSecurityLogEvent(kind: kind, day: day, count: count)
      }
    }
  }
  /// Deletes the log directory of the earlier format, whose rows are not carried over.
  /// Best effort on the worker: a failure never blocks or changes anything else.
  func discard(_ earlier: URL) {
    try? schedule {
      var isDirectory: ObjCBool = false
      guard FileManager.default.fileExists(atPath: earlier.path, isDirectory: &isDirectory), isDirectory.boolValue,
            (try? earlier.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { return }
      try? FileManager.default.removeItem(at: earlier)
    }
  }
  /// Authenticated removal clears its log before changing the custody document.
  func retire(walletID: Data) throws {
    let key = try key(walletID)
    revisionGate.lock(); revision &+= 1; revisionGate.unlock()
    fileGate.lock(); defer { fileGate.unlock() }
    retired.insert(key)
    guard FileManager.default.fileExists(atPath: directory.path) else { return }
    try requireOwned(directory, directory: true)
    for name in [key, ".\(key).tmp"] {
      if unlink(directory.appendingPathComponent(name).path) != 0, errno != ENOENT { throw IOSVaultFailure.storage }
    }
    try sync(directory)
  }
  /// Release only after the existing exact unchanged-document cancellation proof.
  func releaseRetirement(walletID: Data) {
    guard let key = try? key(walletID) else { return }
    revisionGate.lock(); revision &+= 1; revisionGate.unlock()
    fileGate.lock(); retired.remove(key); fileGate.unlock()
  }
  private func requireOwned(_ path: URL, directory: Bool) throws {
    var value = stat()
    guard lstat(path.path, &value) == 0, value.st_uid == getuid(),
          value.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG),
          directory || value.st_nlink == 1 else { throw IOSVaultFailure.storage }
  }
  private func readSealed(_ key: String) throws -> Data? {
    guard !retired.contains(key) else { throw IOSVaultFailure.cancelled }
    guard FileManager.default.fileExists(atPath: directory.path) else { return nil }
    try requireOwned(directory, directory: true)
    let path = directory.appendingPathComponent(key)
    // An empty directory has no activity metadata to read. The first write
    // applies and verifies its protection before creating any ciphertext.
    guard FileManager.default.fileExists(atPath: path.path) else { return nil }
    try verify(directory, true)
    try requireOwned(path, directory: false)
    try verify(path, false)
    let attributes = try FileManager.default.attributesOfItem(atPath: path.path)
    guard let size = attributes[.size] as? NSNumber, size.intValue == Self.sealedBytes else { throw IOSVaultFailure.storage }
    let encrypted = try Data(contentsOf: path)
    guard encrypted.count == Self.sealedBytes else { throw IOSVaultFailure.storage }
    return encrypted
  }
  private func replace(_ key: String, sealed: Data, landed: () -> Void) throws {
    guard sealed.count == Self.sealedBytes else { throw IOSVaultFailure.storage }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700, .protectionKey: FileProtectionType.complete])
    try requireOwned(directory, directory: true); try protect(directory, true); try verify(directory, true)
    let temporary = directory.appendingPathComponent(".\(key).tmp")
    if unlink(temporary.path) != 0, errno != ENOENT { throw IOSVaultFailure.storage }
    defer { _ = unlink(temporary.path) }
    try sealed.write(to: temporary, options: [.withoutOverwriting, .completeFileProtection])
    try protect(temporary, false); try verify(temporary, false); try sync(temporary)
    let destination = directory.appendingPathComponent(key)
    guard rename(temporary.path, destination.path) == 0 else { throw IOSVaultFailure.storage }
    landed()
    try protect(destination, false); try verify(destination, false)
    try sync(directory)
  }
  /// The generation an extra-word ticket carries; Rust refuses it once that context closes.
  static func hiddenBinding(session: String) throws -> Data {
    let binding = try nativeOperation(32, stored: Data(), value: Data(), session: session, walletID: Data())
    guard binding.count == 8 else { throw IOSVaultFailure.storage }
    return binding
  }
  static func isCurrent(session: String, walletID: Data) -> Bool {
    (try? nativeOperation(25, stored: Data(), value: Data(), session: session, walletID: walletID).isEmpty) == true
  }
  private static func nativeOperation(_ command: UInt32, stored: Data, value: Data, session: String, walletID: Data) throws -> Data {
    guard let selection = IOSWalletSelectionSession(wire: session) else { throw IOSVaultFailure.invalidInput }
    let reply = try stored.withUnsafeBytes {
      try IOSWalletNative.call(command, material: $0.bindMemory(to: UInt8.self), clock: value, token: selection.bytes, kind: walletID)
    }
    guard reply.outcome == 0 else { throw IOSVaultFailure.cancelled }
    return try reply.withExtra { Data($0) }
  }
  private func sync(_ path: URL) throws {
    let fd = open(path.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw IOSVaultFailure.storage }
    defer { close(fd) }
    guard fsync(fd) == 0 else { throw IOSVaultFailure.storage }
  }
}

/// A standard-vault ticket names its wallet. An extra-word ticket has no file; its walletID
/// holds the hidden context's 8-byte generation, which Rust checks on every command.
struct IOSSecurityLogTicket {
  let walletID: Data
  let session: String
  var hidden = false
}
enum IOSSecurityLogSource {
  /// Name and picture changes are not security settings and are not recorded.
  static let methods: Set<String> = ["finishSharedSpend", "oneTimeAddressVerificationSet", "autoLockSet",
    "launchVaultPasscodeChange", "configureVaultBiometrics", "configureVaultSigningSettings", "launchPhraseView"]
  static func event(method: String, arguments: Any?, response: Any?, previousEnabled: Bool? = nil, eligibleAtStart: Bool = true, previousDelaySeconds: Int? = nil) -> IOSSecurityEventKind? {
    guard eligibleAtStart else { return nil }
    guard let value = response as? [String: Any] else { return nil }
    let args = arguments as? [String: Any]
    switch method {
    case "autoLockSet":
      guard let previousDelaySeconds, [0, 30, 60].contains(previousDelaySeconds),
            let requested = IOSPresentationRequest.autoLockSet(arguments),
            IOSPresentationRequest.autoLockSet(response) == requested,
            requested != previousDelaySeconds else { return nil }
      return .settings
    case "finishSharedSpend": return value["phase"] as? String == "response" ? .signed : nil
    case "launchVaultPasscodeChange": return value["status"] as? String == "changed" ? .settings : nil
    case "configureVaultBiometrics", "configureVaultSigningSettings":
      return value["status"] as? String == "configured" ? .settings : nil
    case "launchPhraseView": return value["status"] as? String == "readAuthorized" ? .phraseViewed : nil
    case "oneTimeAddressVerificationSet":
      guard let previousEnabled, let enabled = value["enabled"] as? Bool,
            enabled == args?["enabled"] as? Bool, previousEnabled != enabled else { return nil }
      return .settings
    default: return nil
    }
  }
  /// The mutation's one known successor, never a replacement unlock session.
  static func completionSession(method: String, initial: String?, response: Any?) -> String? {
    guard let initial else { return nil }
    guard method == "launchVaultPasscodeChange" else { return initial }
    guard initial.count == 16 else { return nil }
    let pairs = stride(from: 0, to: 16, by: 2).map { offset -> String in
      let start = initial.index(initial.startIndex, offsetBy: offset)
      return String(initial[start..<initial.index(start, offsetBy: 2)])
    }
    guard let epoch = UInt64(pairs.reversed().joined(), radix: 16), epoch < UInt64.max else { return nil }
    return (0..<8).map { String(format: "%02x", ((epoch + 1) >> ($0 * 8)) & 255) }.joined()
  }
  static func request(_ arguments: Any?, signal: Bool) -> (String, IOSSecurityEventKind?)? {
    guard let value = arguments as? [String: Any],
          Set(value.keys) == (signal ? ["version", "session", "kind"] : ["version", "session"]),
          let version = value["version"] as? NSNumber, CFGetTypeID(version) != CFBooleanGetTypeID(),
          ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"].contains(String(cString: version.objCType)), version.doubleValue == 1,
          let session = value["session"] as? String, session.count == 16,
          session.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
          session.contains(where: { $0 != "0" }) else { return nil }
    if !signal { return (session, nil) }
    guard let raw = value["kind"] as? NSNumber, CFGetTypeID(raw) != CFBooleanGetTypeID(),
          ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"].contains(String(cString: raw.objCType)),
          raw.doubleValue == Double(raw.intValue), (4...5).contains(raw.intValue),
          let kind = IOSSecurityEventKind(rawValue: UInt8(raw.intValue)) else { return nil }
    return (session, kind)
  }
}
