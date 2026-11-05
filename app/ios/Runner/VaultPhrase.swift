import Darwin
import Foundation
import Security

/// Fixed, non-secret failure context owned by one vault inspection or phrase
/// attempt. No custody values or provider text are accepted, logged or persisted.
final class IOSPhraseDiagnosticTrace {
  private static let phases: Set<String> = [
    "protected-precheck", "protected-read", "protected-postcheck", "protected-attributes",
    "protected-payload", "phrase-derive", "phrase-presentation", "inventory",
    "phrase-auth-handoff", "phrase-waiting-display", "phrase-render",
    "viewing-begin", "viewing-derive", "viewing-install", "viewing-cleanup",
  ]
  private static let reasons: Set<String> = [
    "cancelled", "expired", "denied", "unavailable", "missing", "corrupt",
    "network-mismatch", "native", "storage", "inactive", "busy", "invalid-input",
    "auth-failed", "interaction-not-allowed", "not-available", "item-not-found", "decode",
    "missing-entitlement", "invalid-parameter", "unexpected-keychain",
    "capture-unsafe", "view-detached", "viewing-absent", "viewing-pending", "viewing-internal",
    "capture-unknown", "capture-detected", "app-inactive", "scene-inactive", "handoff-missing",
    "recovery-screenshot-exposure",
    "IOS-A00", "IOS-A01", "IOS-A02", "IOS-A03", "IOS-A04", "IOS-A05", "IOS-A06", "IOS-A07",
  ]
  private static let signingPhases: Set<String> = [
    "signing-protected-read", "signing-custody-validate", "signing-network-status",
    "signing-round-approve", "signing-round-finish", "signing-response-handle",
    "signing-round-redisplay", "signing-metadata-match", "signing-round-match",
    "signing-lifetime", "signing-admission", "signing-response-frame-0",
  ]
  private let lock = NSLock()
  private let signing: Bool
  private var phase: String
  private var reason: String?
  private var osStatus: OSStatus?
  private var nativeStatus: UInt32?

  init(signing: Bool = false) {
    self.signing = signing
    phase = signing ? "signing-admission" : "phrase-presentation"
  }

  func mark(_ value: String) {
    lock.lock(); defer { lock.unlock() }
    guard reason == nil else { return }
    if signing {
      let mapped = value == "protected-read"
        ? "signing-protected-read"
        : (value.hasPrefix("protected-") ? "signing-admission" : value)
      guard Self.signingPhases.contains(mapped) else { return }
      phase = mapped
    } else {
      guard Self.phases.contains(value) else { return }
      phase = value
    }
  }

  func fail(_ value: String, osStatus: OSStatus? = nil, nativeStatus: UInt32? = nil) {
    lock.lock(); defer { lock.unlock() }
    guard reason == nil else { return }
    reason = Self.reasons.contains(value) ? value : "native"
    if signing, phase == "signing-protected-read" { self.osStatus = osStatus }
    else if signing { self.nativeStatus = nativeStatus }
  }

  func failKeychain(_ status: OSStatus) {
    fail(IOSVaultFailure.keychainDiagnosticReason(status), osStatus: status)
  }

  var wire: [String: Any]? {
    lock.lock(); defer { lock.unlock() }
    guard let reason else { return nil }
    var value: [String: Any] = ["version": 1, "phase": phase, "reason": reason]
    if let osStatus { value["osStatus"] = osStatus }
    if let nativeStatus { value["nativeStatus"] = nativeStatus }
    return value
  }
}

extension IOSVaultFailure {
  static func keychainDiagnosticReason(_ status: OSStatus) -> String {
    switch status {
    case errSecUserCanceled: return "cancelled"
    case errSecAuthFailed: return "auth-failed"
    case errSecInteractionNotAllowed: return "interaction-not-allowed"
    case errSecNotAvailable: return "not-available"
    case errSecItemNotFound: return "item-not-found"
    case errSecDecode: return "decode"
    case errSecMissingEntitlement: return "missing-entitlement"
    case errSecParam: return "invalid-parameter"
    default: return "unexpected-keychain"
    }
  }

  var diagnosticReason: String {
    switch self {
    case .cancelled: return "cancelled"
    case .expired: return "expired"
    case .denied: return "denied"
    case .authenticationCancelled: return "authentication-cancelled"
    case .authenticationFailed: return "authentication-failed"
    case .authenticationLocked: return "authentication-locked"
    case .authenticationTimeout: return "authentication-timeout"
    case .authenticationUnavailable: return "authentication-unavailable"
    case .recoveryInterrupted: return "recovery-interrupted"
    case .phraseInterrupted: return "phrase-interrupted"
    case .screenCaptureActive: return "screen-capture-active"
    case .recoveryScreenshotExposure: return "recovery-screenshot-exposure"
    case .unavailable, .authenticationRequired: return "unavailable"
    case .missing, .custodyMissing: return "missing"
    case .corrupt, .custodyCorrupt: return "corrupt"
    case .networkMismatch: return "network-mismatch"
    case .storage: return "storage"
    case .inactive: return "inactive"
    case .busy: return "busy"
    case .invalidInput: return "invalid-input"
    default: return "native"
    }
  }
}

/// One exclusively writable allocation crosses the C boundary and is shared
/// with the native painter. No secret Data, array or complete phrase is made.
final class IOSPhraseWords {
  private let lock = NSLock()
  private let pointer: UnsafeMutablePointer<UInt8>
  private var closed = false

  private init() {
    pointer = .allocate(capacity: 48)
    pointer.initialize(repeating: 0, count: 48)
  }

  static func reveal(deadline: TimeInterval, now: @escaping () -> TimeInterval,
                     write: (UnsafeMutableBufferPointer<UInt8>) -> UInt32) -> Result<IOSPhraseWords, IOSVaultFailure> {
    let words = IOSPhraseWords()
    words.lock.lock()
    let status = write(UnsafeMutableBufferPointer(start: words.pointer, count: 48))
    let result: Result<IOSPhraseWords, IOSVaultFailure>
    if status == 0 {
      if !(0..<24).allSatisfy({ words.index($0) < 2048 }) { result = .failure(.storage) }
      else if now() >= deadline { result = .failure(.expired) }
      else { result = .success(words) }
    } else if ![UInt32(1), 2, 4, 5, 7, 9].contains(status) ||
                !(0..<48).allSatisfy({ words.pointer[$0] == 0 }) { result = .failure(.storage) }
    else { result = .failure(status == 5 ? .expired : (status == 4 ? .busy : .native)) }
    if case .failure = result { words.eraseLocked() }
    words.lock.unlock()
    return result
  }

  func wordIndex(at position: Int) -> Int? {
    lock.lock(); defer { lock.unlock() }
    guard !closed else { return nil }
    return (0..<24).contains(position) ? index(position) : nil
  }
  private func index(_ position: Int) -> Int { Int(pointer[position * 2]) * 256 + Int(pointer[position * 2 + 1]) }
  private func eraseLocked() { closed = true; _ = memset_s(pointer, 48, 0, 48) }
  func close() { lock.lock(); eraseLocked(); lock.unlock() }
  deinit { close(); pointer.deallocate() }
}

/// Cancellation borrows only an exact opaque handle. The serial worker erases
/// the retained handle after any in-flight protected read has drained.
final class IOSPhraseOwner {
  let id: String
  let deadline: TimeInterval
  let conceal: (IOSVaultFailure) -> Void
  private let lock = NSLock()
  private var handle: VaultNativeToken
  private var closed = false
  init(id: String, deadline: TimeInterval, handle: inout VaultNativeToken, conceal: @escaping (IOSVaultFailure) -> Void) {
    self.id = id; self.deadline = deadline; self.handle = handle; self.conceal = conceal
    withUnsafeMutableBytes(of: &handle) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
  }
  func withHandle<T>(_ body: (VaultNativeToken) -> T) -> T? {
    lock.lock()
    if closed { lock.unlock(); return nil }
    var borrowed = handle
    lock.unlock()
    defer { withUnsafeMutableBytes(of: &borrowed) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    return body(borrowed)
  }
  func close() {
    lock.lock(); closed = true
    withUnsafeMutableBytes(of: &handle) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    lock.unlock()
  }
  deinit { close() }
}

enum IOSRecoveryDictionary {
  static func load() throws -> [String] {
    let result = vault_custody_dictionary()
    defer { vault_mobile_free(result.response) }
    guard result.status == 0, let pointer = result.response.data, (1...20 * 1024).contains(result.response.len),
          let text = String(bytes: UnsafeBufferPointer(start: pointer, count: result.response.len), encoding: .ascii), text.last == "\n"
    else { throw IOSVaultFailure.native }
    let words = text.dropLast().split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    guard words.count == 2048, Set(words).count == 2048, words == words.sorted(),
          words.allSatisfy({ (1...8).contains($0.utf8.count) && $0.utf8.allSatisfy { (97...122).contains($0) } })
    else { throw IOSVaultFailure.native }
    return words
  }
}
