import Foundation

enum IOSRetirementDiagnosticPhase: String, CaseIterable {
  case admission = "retirement-admission", sessionReset = "retirement-session-reset"
  case witnessPreparation = "retirement-witness-preparation", witnessCheck = "retirement-witness-check"
  case keychainPresence = "retirement-keychain-presence", keychainDelete = "retirement-keychain-delete"
  case keychainAbsence = "retirement-keychain-absence", witnessRemoval = "retirement-witness-removal"
  case witnessAbsence = "retirement-witness-absence", witnessClose = "retirement-witness-close"
  case viewingInvalidate = "retirement-viewing-invalidate", finalInventory = "retirement-final-inventory"
  case networkReset = "retirement-network-reset", confirmation = "retirement-confirmation"
  case mutation = "retirement-mutation", presentation = "retirement-presentation"
  case dismissal = "retirement-dismissal", presentationClear = "retirement-presentation-clear"
  case cancelPresentation = "retirement-cancel-presentation", cancelPermit = "retirement-cancel-permit"
  case cancelRequested = "retirement-cancel-requested", cancelInactive = "retirement-cancel-inactive"
  case cancelBackground = "retirement-cancel-background", cancelAttachment = "retirement-cancel-attachment"
  case cancelWindow = "retirement-cancel-window", cancelDisappearance = "retirement-cancel-disappearance"
  case cancelCapture = "retirement-cancel-capture", cancelActivationExpired = "retirement-cancel-activation-expired"
}

/// One attempt's first failure only. No provider text, attributes or wallet data.
/// It observes existing calls; it never retries, changes policy or grants removal.
final class IOSRetirementDiagnosticTrace {
  private let lock = NSLock()
  private var first: [String: Any]?

  func fail(_ phase: IOSRetirementDiagnosticPhase, osStatus: Int32? = nil, nativeStatus: UInt32? = nil) {
    lock.lock(); defer { lock.unlock() }
    guard first == nil else { return }
    var value: [String: Any] = ["version": 1, "phase": phase.rawValue]
    if let osStatus { value["osStatus"] = osStatus }
    if let nativeStatus { value["nativeStatus"] = nativeStatus }
    first = value
  }

  func observe<T>(_ phase: IOSRetirementDiagnosticPhase, _ action: () throws -> T) rethrows -> T {
    do { return try action() }
    catch { fail(phase); throw error }
  }

  var wire: [String: Any]? {
    lock.lock(); defer { lock.unlock() }
    return first
  }
}

enum IOSVaultRetirementStatus: String { case removed, cancelled, absent }
