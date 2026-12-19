import Foundation
import LocalAuthentication
import Security

protocol IOSVaultKeychain {
  func add(_ query: CFDictionary) -> OSStatus
  func copy(_ query: CFDictionary) -> (OSStatus, CFTypeRef?)
  func delete(_ query: CFDictionary) -> OSStatus
}

struct IOSSystemVaultKeychain: IOSVaultKeychain {
  func add(_ query: CFDictionary) -> OSStatus { SecItemAdd(query, nil) }
  func delete(_ query: CFDictionary) -> OSStatus { SecItemDelete(query) }

  func copy(_ query: CFDictionary) -> (OSStatus, CFTypeRef?) {
    var value: CFTypeRef?
    let status = SecItemCopyMatching(query, &value)
    return (status, value)
  }
}

enum IOSVaultQueries {
  static let payloadBytes = Int(VAULT_LIMIT_VAULT_PAYLOAD_BYTES)
}

enum IOSVaultInspectionIssue: String {
  case markerCorrupt = "IOS-M01", markerUnavailable = "IOS-M02", markerMissing = "IOS-M03"
  case keychainMissing = "IOS-K01", keychainCorrupt = "IOS-K02"
  case interactionRequired = "IOS-K03", keychainUnavailable = "IOS-K04", keychainFailure = "IOS-K05"
  case attributesInvalid = "IOS-A00", serviceMismatch = "IOS-A01", accountMismatch = "IOS-A02"
  case synchronizationMismatch = "IOS-A03", accessibilityMismatch = "IOS-A04"
  case policyMismatch = "IOS-A05", unexpectedData = "IOS-A06", accessControlMismatch = "IOS-A07"
}

/// A bounded failure location only; never item values, payloads or OS error text.
struct IOSVaultInventoryObservation {
  let state: IOSVaultInventory
  let issue: IOSVaultInspectionIssue?
  let recoveryEligible: Bool

  init(_ state: IOSVaultInventory, _ issue: IOSVaultInspectionIssue? = nil,
       recoveryEligible: Bool = false) {
    self.state = state
    self.issue = issue
    self.recoveryEligible = recoveryEligible
  }

  var wire: [String: Any] {
    var value = state.wire
    if let issue { value["inspectionCode"] = issue.rawValue }
    value["recoveryEligible"] = recoveryEligible
    return value
  }
}

/// LOCKED is a passive candidate: public metadata either matches the creation
/// contract or is authentication-gated for the exact fixed v3 identity. It
/// becomes usable only when the same custody generation owns a native viewing
/// context installed from a fully validated combined protected result.
enum IOSVaultInventory: String {
  case empty, locked, missing, inconsistent, corrupt, unavailable

  var wire: [String: Any] {
    var value: [String: Any] = ["version": 1, "state": rawValue]
    if self == .locked {
      value["profile"] = "ios-keychain-device-passcode"
    }
    return value
  }
}
