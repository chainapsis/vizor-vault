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
    case .rustStatus(VaultStatusCode.invalidInput): return "invalid-input"
    case .rustStatus(VaultStatusCode.networkMismatch): return "network-mismatch"
    case .cancelled: return "cancelled"
    case .expired: return "expired"
    case .denied: return "denied"
    case .recoveryInterrupted: return "recovery-interrupted"
    case .phraseInterrupted: return "phrase-interrupted"
    case .screenCaptureActive: return "screen-capture-active"
    case .recoveryScreenshotExposure: return "recovery-screenshot-exposure"
    case .screenshotTaken: return "screenshot-taken"
    case .unavailable: return "unavailable"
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

enum IOSRecoveryDictionary {
  static func load(_ result: VaultNativeFinishResult = vault_custody_dictionary()) throws -> [String] {
    defer { vault_mobile_free(result.response) }
    guard result.status == 0, let pointer = result.response.data,
          let text = String(bytes: UnsafeBufferPointer(start: pointer, count: result.response.len), encoding: .ascii)
    else { throw IOSVaultFailure.native }
    return text.split(separator: "\n").map(String.init)
  }
}
