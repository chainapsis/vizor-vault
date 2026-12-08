import CryptoKit
import Darwin
import Foundation

/// Fixed local activity kinds, never request-derived text or hidden-vault events.
enum IOSSecurityEventKind: UInt8, CaseIterable {
  case created = 1, restored, signed, wifi, bluetooth, cellular, network, ignored, settings, sharedKeys
}
struct IOSSecurityLogEvent: Equatable {
  let kind: IOSSecurityEventKind
  let timestamp: Int64
  var channelValue: [String: Any] { ["kind": Int(kind.rawValue), "timestamp": timestamp] }
}

/// Credential-bound encrypted activity metadata, not a complete or tamper-proof audit trail.
final class IOSWalletSecurityLog {
  static let capacity = 20
  static let shared = IOSWalletSecurityLog(directory: FileManager.default.urls(
    for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("security-log-v1", isDirectory: true), verify: { path, directory in
      #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
      if let verify = testProtectionVerification { try verify(path, directory); return }
      #endif
      try verifyProtection(path, directory: directory)
    })
  #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
  static var testProtectionVerification: ((URL, Bool) throws -> Void)?
  #endif
  private static let maximumTime: Int64 = 8_640_000_000_000_000
  private static let worker = DispatchQueue(label: "com.keplr.vizor.vault.security-events", qos: .utility)
  private static let pendingGate = NSLock()
  private static var pending = 0
  private let directory: URL
  private let now: () -> Int64
  private let schedule: (@escaping () -> Void) throws -> Void
  private let protect: (URL, Bool) throws -> Void
  private let crypt: (String, Data, Data, Bool) throws -> Data
  private let verify: (URL, Bool) throws -> Void
  private let fileGate = NSLock()
  private let revisionGate = NSLock()
  private var revision: UInt64 = 0
  private var retired = Set<String>()

  init(directory: URL, now: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
       schedule: @escaping (@escaping () -> Void) throws -> Void = IOSWalletSecurityLog.enqueue,
       protect: @escaping (URL, Bool) throws -> Void = IOSWalletSecurityLog.protectFile,
       verify: @escaping (URL, Bool) throws -> Void = IOSWalletSecurityLog.verifyProtection,
       crypt: @escaping (String, Data, Data, Bool) throws -> Data = IOSWalletSecurityLog.nativeCrypt) {
    self.directory = directory; self.now = now; self.schedule = schedule; self.protect = protect; self.verify = verify; self.crypt = crypt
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

  /// Admission and enqueue do not wait for disk or delay the signing result.
  func record(walletID: Data, kind: IOSSecurityEventKind, session: String, current: @escaping () -> Bool) {
    guard let key = try? key(walletID) else { return }
    let expected = generation(), timestamp = now()
    guard (0...Self.maximumTime).contains(timestamp) else { return }
    try? schedule { [self] in
      fileGate.lock(); defer { fileGate.unlock() }
      guard generation() == expected, !retired.contains(key), current() else { return }
      do {
        let events = Array(([IOSSecurityLogEvent(kind: kind, timestamp: timestamp)] + (try readKey(key, walletID: walletID, session: session))).prefix(Self.capacity))
        try replace(key, walletID: walletID, session: session, events: events)
      } catch { /* Activity recording never changes a protected action's outcome. */ }
    }
  }
  func read(walletID: Data, session: String, current: @escaping () -> Bool = { true }, completion: @escaping (Result<[IOSSecurityLogEvent], Error>) -> Void) {
    do {
      let key = try key(walletID)
      try schedule { [self] in
        fileGate.lock(); defer { fileGate.unlock() }
        completion(Result {
          guard current() else { throw IOSVaultFailure.cancelled }
          let events = try readKey(key, walletID: walletID, session: session)
          guard current() else { throw IOSVaultFailure.cancelled }
          return events
        })
      }
    } catch { completion(.failure(error)) }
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
  private func readKey(_ key: String, walletID: Data, session: String) throws -> [IOSSecurityLogEvent] {
    guard !retired.contains(key) else { throw IOSVaultFailure.cancelled }
    guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
    try requireOwned(directory, directory: true)
    let path = directory.appendingPathComponent(key)
    // An empty directory has no activity metadata to read. The first write
    // applies and verifies its protection before creating any ciphertext.
    guard FileManager.default.fileExists(atPath: path.path) else { return [] }
    try verify(directory, true)
    try requireOwned(path, directory: false)
    try verify(path, false)
    let attributes = try FileManager.default.attributesOfItem(atPath: path.path)
    guard let size = attributes[.size] as? NSNumber, size.intValue == 211 else { throw IOSVaultFailure.storage }
    let encrypted = try Data(contentsOf: path)
    guard encrypted.count == 211 else { throw IOSVaultFailure.storage }
    var bytes = try crypt(session, walletID, encrypted, false)
    defer { bytes.resetBytes(in: 0..<bytes.count) }
    guard bytes.count >= 2, bytes[0] == 1, Int(bytes[1]) <= Self.capacity,
          bytes.count == 2 + Int(bytes[1]) * 9 else { throw IOSVaultFailure.storage }
    return try (0..<Int(bytes[1])).map { index in
      let offset = 2 + index * 9
      guard let kind = IOSSecurityEventKind(rawValue: bytes[offset]) else { throw IOSVaultFailure.storage }
      let time = bytes[(offset+1)..<(offset+9)].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
      guard time <= UInt64(Self.maximumTime) else { throw IOSVaultFailure.storage }
      return IOSSecurityLogEvent(kind: kind, timestamp: Int64(time))
    }
  }
  private func replace(_ key: String, walletID: Data, session: String, events: [IOSSecurityLogEvent]) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700, .protectionKey: FileProtectionType.complete])
    try requireOwned(directory, directory: true); try protect(directory, true); try verify(directory, true)
    var bytes = Data([1, UInt8(events.count)])
    for event in events {
      bytes.append(event.kind.rawValue)
      for shift in stride(from: 56, through: 0, by: -8) { bytes.append(UInt8((UInt64(event.timestamp) >> shift) & 255)) }
    }
    defer { bytes.resetBytes(in: 0..<bytes.count) }
    var sealed = try crypt(session, walletID, bytes, true)
    defer { sealed.resetBytes(in: 0..<sealed.count) }
    guard sealed.count == 211 else { throw IOSVaultFailure.storage }
    let temporary = directory.appendingPathComponent(".\(key).tmp")
    if unlink(temporary.path) != 0, errno != ENOENT { throw IOSVaultFailure.storage }
    defer { _ = unlink(temporary.path) }
    try sealed.write(to: temporary, options: [.withoutOverwriting, .completeFileProtection])
    try protect(temporary, false); try verify(temporary, false); try sync(temporary)
    let destination = directory.appendingPathComponent(key)
    guard rename(temporary.path, destination.path) == 0 else { throw IOSVaultFailure.storage }
    try protect(destination, false); try verify(destination, false)
    try sync(directory)
  }
  static func isCurrent(session: String, walletID: Data) -> Bool {
    (try? nativeOperation(session, walletID: walletID, bytes: Data(), command: 25).isEmpty) == true
  }
  private static func nativeCrypt(_ session: String, walletID: Data, bytes: Data, seal: Bool) throws -> Data {
    try nativeOperation(session, walletID: walletID, bytes: bytes, command: seal ? 23 : 24)
  }
  private static func nativeOperation(_ session: String, walletID: Data, bytes: Data, command: UInt32) throws -> Data {
    guard let selection = IOSWalletSelectionSession(wire: session) else { throw IOSVaultFailure.invalidInput }
    let reply = try bytes.withUnsafeBytes {
      try IOSWalletNative.call(command, material: $0.bindMemory(to: UInt8.self), token: selection.bytes, kind: walletID)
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

struct IOSSecurityLogTicket {
  let walletID: Data
  let session: String
}
enum IOSSecurityLogSource {
  static let methods: Set<String> = ["finishSharedSpend", "vaultPresentationWrite", "vaultAvatarWrite",
    "qrAutoCloseSet", "oneTimeAddressVerificationSet", "autoLockSet", "pqTransparentSigningSet", "launchVaultPasscodeChange", "configureVaultBiometrics"]
  static func event(method: String, arguments: Any?, response: Any?, previousEnabled: Bool? = nil, metadataChanged: Bool = true, eligibleAtStart: Bool = true, previousDelaySeconds: Int? = nil, publicKeys: Bool = false) -> IOSSecurityEventKind? {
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
    case "finishSharedSpend": return value["phase"] as? String == "response" ? (publicKeys ? .sharedKeys : .signed) : nil
    case "vaultPresentationWrite", "vaultAvatarWrite": return metadataChanged && value["version"] as? Int == 2 && value["session"] is String ? .settings : nil
    case "launchVaultPasscodeChange": return value["status"] as? String == "changed" ? .settings : nil
    case "configureVaultBiometrics": return value["status"] as? String == "configured" ? .settings : nil
    case "qrAutoCloseSet":
      guard let enabled = value["enabled"] as? Bool, enabled == args?["enabled"] as? Bool else { return nil }
      return value["outcome"] as? String == "committed" && value["retryRequired"] as? Bool == false ? .settings : nil
    case "oneTimeAddressVerificationSet", "pqTransparentSigningSet":
      guard let previousEnabled, let enabled = value["enabled"] as? Bool,
            enabled == args?["enabled"] as? Bool, previousEnabled != enabled else { return nil }
      return .settings
    default: return nil
    }
  }
  /// The mutation's one known successor, never a replacement unlock session.
  static func completionSession(method: String, initial: String?, response: Any?) -> String? {
    guard let initial else { return nil }
    guard ["vaultPresentationWrite", "vaultAvatarWrite", "launchVaultPasscodeChange"].contains(method) else { return initial }
    guard initial.count == 16 else { return nil }
    let pairs = stride(from: 0, to: 16, by: 2).map { offset -> String in
      let start = initial.index(initial.startIndex, offsetBy: offset)
      return String(initial[start..<initial.index(start, offsetBy: 2)])
    }
    guard let epoch = UInt64(pairs.reversed().joined(), radix: 16), epoch < UInt64.max else { return nil }
    let next = (0..<8).map { String(format: "%02x", ((epoch + 1) >> ($0 * 8)) & 255) }.joined()
    if method != "launchVaultPasscodeChange", (response as? [String: Any])?["session"] as? String != next { return nil }
    return next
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
          raw.doubleValue == Double(raw.intValue), (4...8).contains(raw.intValue),
          let kind = IOSSecurityEventKind(rawValue: UInt8(raw.intValue)) else { return nil }
    return (session, kind)
  }
}
