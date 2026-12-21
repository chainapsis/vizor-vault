import Foundation

/// One log row: local calendar day (days since 1970-01-01) and how many times it happened in a row.
struct IOSSecurityLogEvent: Equatable {
  let kind: IOSSecurityEventKind
  let day: Int
  let count: Int
  var channelValue: [String: Any] { ["kind": Int(kind.rawValue), "day": day, "count": count] }
}

/// Thin serial-worker relay for Rust's security log owner (`VAULT_STORAGE_AREA_SECURITY_LOG`).
/// Rust owns selection, capture tickets, queue ordering, waiting cleared failures, delete
/// retirement and sealed file I/O. Swift keeps only the worker, local calendar day,
/// request parsing and plaintext row decoding.
final class IOSWalletSecurityLog {
  typealias Read = (Data, UInt32, UInt32) -> (status: UInt32, plain: Data)
  static let shared = IOSWalletSecurityLog()
  static var defaultDirectory: URL {
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    return IOSVaultNamespace.directory(support, name: "security-log")
  }
  private static let worker = DispatchQueue(label: "com.keplr.vizor.vault.security-events", qos: .utility)
  private static let pendingGate = NSLock()
  private static var pending = 0
  private let directory: URL
  private let today: () -> UInt32
  private let schedule: (@escaping () -> Void) throws -> Void
  private let installStorage: (URL) -> UInt32
  private let flushNative: () -> UInt32
  private let readNative: Read
  private let installLock = NSLock()
  private var installed = false

  init(directory: URL? = nil,
       today: @escaping () -> UInt32 = { IOSWalletSecurityLog.localEpochDayU32() },
       schedule: @escaping (@escaping () -> Void) throws -> Void = IOSWalletSecurityLog.enqueue,
       installStorage: ((URL) -> UInt32)? = nil,
       flushNative: (() -> UInt32)? = nil,
       readNative: Read? = nil) {
    self.directory = directory ?? Self.defaultDirectory
    self.today = today
    self.schedule = schedule
    self.installStorage = installStorage ?? Self.install
    self.flushNative = flushNative ?? { vault_security_log_flush() }
    self.readNative = readNative ?? Self.nativeRead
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

  private static func install(_ directory: URL) -> UInt32 {
    var path = Array(directory.path.utf8)
    var protection = VaultStorageProtection(
      context: nil, apply: iosPolicyProtectionApply, verify: iosPolicyProtectionVerify)
    return path.withUnsafeBufferPointer { buffer in
      withUnsafePointer(to: &protection) {
        vault_storage_install(VAULT_STORAGE_AREA_SECURITY_LOG, buffer.baseAddress, buffer.count, $0)
      }
    }
  }

  private static func nativeRead(session: Data, day: UInt32, facts: UInt32) -> (status: UInt32, plain: Data) {
    let result = session.withUnsafeBytes { raw -> VaultNativeFinishResult in
      vault_security_log_read(
        raw.bindMemory(to: UInt8.self).baseAddress, session.count, day, facts)
    }
    let plain: Data
    if let data = result.response.data, result.response.len > 0 {
      plain = Data(bytes: data, count: result.response.len)
    } else {
      plain = Data()
    }
    var response = result.response
    vault_mobile_free(response)
    response = VaultMobileBuffer(data: nil, len: 0)
    return (result.status, plain)
  }

  func currentDay() -> UInt32 { today() }

  func ensureInstalled() -> Bool {
    installLock.lock(); defer { installLock.unlock() }
    if installed { return true }
    guard !Thread.isMainThread else { return false }
    let status = installStorage(directory)
    installed = status == 0 || status == UInt32(VAULT_STATUS_PENDING)
    return installed
  }

  /// Schedules a non-blocking drain of queued Rust writes on the dedicated log worker.
  func scheduleFlush() {
    try? schedule { [self] in
      guard ensureInstalled() else { return }
      _ = flushNative()
    }
  }

  /// Reads visible rows on the dedicated log worker. Delivers success or
  /// failure(IOSVaultFailure.cancelled | .unavailable).
  func read(session: Data, facts: UInt32,
            completion: @escaping (Result<[IOSSecurityLogEvent], Error>) -> Void) {
    guard session.count == 8 else {
      completion(.failure(IOSVaultFailure.invalidInput)); return
    }
    let sessionCopy = session
    do {
      try schedule { [self] in
        let outcome: Result<[IOSSecurityLogEvent], Error>
        if !ensureInstalled() {
          outcome = .failure(IOSVaultFailure.unavailable)
        } else {
          let outcomeValue = readNative(sessionCopy, today(), facts)
          let status = outcomeValue.status
          var plain = outcomeValue.plain
          if status == 0 {
            do {
              outcome = .success(try Self.decode(&plain))
            } catch {
              plain.resetBytes(in: 0..<plain.count)
              outcome = .failure(IOSVaultFailure.unavailable)
            }
          } else if status == UInt32(VAULT_STATUS_VIEWING_STALE) {
            outcome = .failure(IOSVaultFailure.cancelled)
          } else {
            outcome = .failure(IOSVaultFailure.unavailable)
          }
        }
        completion(outcome)
      }
    } catch {
      completion(.failure(error))
    }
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

  static func localEpochDayU32(at now: Date = Date(), calendar: Calendar = .current) -> UInt32 {
    let day = localEpochDay(at: now, calendar: calendar)
    return (0...Int(VAULT_LIMIT_SECURITY_LOG_MAX_DAY)).contains(day) ? UInt32(day) : UInt32.max
  }

  /// Plaintext from Rust: `[1][rows]` then `[kind][day u32 BE][count]` per row, newest first.
  /// Parses in place and erases the caller's buffer, valid or not.
  static func decode(_ plain: inout Data) throws -> [IOSSecurityLogEvent] {
    defer { plain.resetBytes(in: 0..<plain.count) }
    return try plain.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
      guard raw.count >= 2, raw[0] == 1, raw.count == 2 + Int(raw[1]) * 6 else {
        throw IOSVaultFailure.storage
      }
      return try (0..<Int(raw[1])).map { index in
        let offset = 2 + index * 6
        guard let kind = IOSSecurityEventKind(rawValue: raw[offset]) else { throw IOSVaultFailure.storage }
        let day = (1...4).reduce(0) { ($0 << 8) | Int(raw[offset + $1]) }
        return IOSSecurityLogEvent(kind: kind, day: day, count: Int(raw[offset + 5]))
      }
    }
  }
}

enum IOSSecurityLogSource {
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
