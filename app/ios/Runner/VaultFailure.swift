import Foundation
import Security

enum IOSVaultFailure: Error, Equatable {
  case rustStatus(UInt32)
  case inactive, busy, cancelled, expired, denied, unavailable, retirementRefused
  case biometricPolicyChangedFaceID, biometricPolicyChangedTouchID
  case biometricPolicyChangedOpticID, biometricPolicyChangedBiometrics
  case recoveryInterrupted, phraseInterrupted, screenCaptureActive, recoveryScreenshotExposure
  /// A screenshot notification retired a secret surface. Distinct from
  /// recording/mirroring (`screenCaptureActive`) so copy names the cause.
  case screenshotTaken
  case alreadyExists, missing, corrupt, storage, native, invalidInput, passphraseMismatch
  case resourceLimit, unsupportedAddress, externalSaplingRecipient, orchardInflow, saplingNewFunds, consensusBranchExpiry, expiryOutOfRange, unreviewableMemo, oneTimeAddressVerificationDisabled
  case mainnetBlockedPendingAudit, hybridNotSupported, feeExceedsMinimum
  case pqTransparentNotOwned
  case unsupportedRequest, unsupportedVersion, roundContinuationUnavailable
  case bindingMismatch, mixedPurpose, signingFailed
  case backupMismatch, backupExhausted
  case custodyMissing, custodyCorrupt
  /// Request or native-selected transaction network mismatch.
  case networkMismatch
  var isBiometricPolicyChange: Bool {
    switch self {
    case .biometricPolicyChangedFaceID, .biometricPolicyChangedTouchID,
         .biometricPolicyChangedOpticID, .biometricPolicyChangedBiometrics: return true
    default: return false
    }
  }
  var channelCode: String {
    if let code = rustRefusalChannelCode { return code }
    switch self {
    case .rustStatus: return "vault_native_status"
    case .retirementRefused: return "vault_retirement_refused"
    case .custodyMissing: return "vault_custody_missing"
    case .biometricPolicyChangedFaceID: return "vault_biometric_policy_changed_face_id"
    case .biometricPolicyChangedTouchID: return "vault_biometric_policy_changed_touch_id"
    case .biometricPolicyChangedOpticID: return "vault_biometric_policy_changed_optic_id"
    case .biometricPolicyChangedBiometrics: return "vault_biometric_policy_changed_biometrics"
    case .custodyCorrupt: return "vault_custody_corrupt"
    case .alreadyExists: return "vault_already_exists"
    case .recoveryInterrupted: return "vault_recovery_interrupted"
    case .phraseInterrupted: return "vault_phrase_interrupted"
    case .screenCaptureActive: return "vault_screen_capture_active"
    case .recoveryScreenshotExposure: return "vault_recovery_screenshot_exposure"
    case .screenshotTaken: return "vault_screenshot_taken"
    case .backupMismatch: return "vault_backup_mismatch"
    case .backupExhausted: return "vault_backup_exhausted"
    case .passphraseMismatch: return "vault_passphrase_mismatch"
    default: return "vault_\(self)"
    }
  }

  var nativeStatus: UInt32? {
    if case .rustStatus(let status) = self { return status }
    return nil
  }

  var signingErrorResult: [String: Any] {
    if let status = nativeStatus { return ["nativeStatus": status] }
    let code = channelCode
    return ["code": code.hasPrefix("vault_") ? String(code.dropFirst(6)) : code]
  }

  /// Internal session faults are process-custody failures, never a retryable request refusal.
  static func ownerFailure(_ status: UInt32) -> Self? {
    status == VaultStatusCode.internalError ? .storage : requestRefusal(status)
  }

  // Apply only to errors from fixed protected storage or its decoded payload.
  var custodyReadFailure: Self {
    switch self {
    case .missing: return .custodyMissing
    case .corrupt: return .custodyCorrupt
    default: return self
    }
  }

  static func keychain(_ status: OSStatus) -> Self {
    switch status {
    case errSecDuplicateItem: return .alreadyExists
    case errSecItemNotFound: return .missing
    case errSecUserCanceled: return .cancelled
    case errSecAuthFailed: return .denied
    case errSecInteractionNotAllowed, errSecNotAvailable: return .unavailable
    case errSecDecode: return .corrupt
    default: return .storage
    }
  }
}
