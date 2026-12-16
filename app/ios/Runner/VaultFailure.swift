import Foundation
import Security

enum IOSVaultFailure: Error, Equatable {
  case rustStatus(UInt32)
  case inactive, busy, cancelled, expired, denied, unavailable
  case biometricPolicyChangedFaceID, biometricPolicyChangedTouchID
  case biometricPolicyChangedOpticID, biometricPolicyChangedBiometrics
  case recoveryInterrupted, phraseInterrupted, screenCaptureActive, recoveryScreenshotExposure
  /// A screenshot notification retired a secret surface. Distinct from
  /// recording/mirroring (`screenCaptureActive`) so copy names the cause.
  case screenshotTaken
  case alreadyExists, missing, corrupt, storage, native, invalidInput, passphraseMismatch
  case resourceLimit, unsupportedAddress, externalSaplingRecipient, orchardInflow, saplingNewFunds, consensusBranchExpiry, expiryOutOfRange, oneTimeAddressVerificationDisabled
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
    switch self {
    case .rustStatus: return "vault_native_status"
    case .custodyMissing: return "vault_custody_missing"
    case .biometricPolicyChangedFaceID: return "vault_biometric_policy_changed_face_id"
    case .biometricPolicyChangedTouchID: return "vault_biometric_policy_changed_touch_id"
    case .biometricPolicyChangedOpticID: return "vault_biometric_policy_changed_optic_id"
    case .biometricPolicyChangedBiometrics: return "vault_biometric_policy_changed_biometrics"
    case .custodyCorrupt: return "vault_custody_corrupt"
    case .alreadyExists: return "vault_already_exists"
    case .resourceLimit: return "vault_resource_limit"
    case .unsupportedRequest: return "vault_unsupported_request"
    case .unsupportedVersion: return "vault_unsupported_version"
    case .roundContinuationUnavailable: return "vault_round_continuation_unavailable"
    case .unsupportedAddress: return "vault_unsupported_address"
    case .externalSaplingRecipient: return "vault_external_sapling_recipient"
    case .orchardInflow: return "vault_orchard_inflow"
    case .saplingNewFunds: return "vault_sapling_new_funds"
    case .consensusBranchExpiry: return "vault_consensus_branch_expiry"
    case .expiryOutOfRange: return "vault_expiry_out_of_range"
    case .oneTimeAddressVerificationDisabled: return "one_time_address_verification_disabled"
    case .pqTransparentNotOwned: return "vault_pq_transparent_not_owned"
    case .networkMismatch: return "vault_network_mismatch"
    case .recoveryInterrupted: return "vault_recovery_interrupted"
    case .phraseInterrupted: return "vault_phrase_interrupted"
    case .screenCaptureActive: return "vault_screen_capture_active"
    case .recoveryScreenshotExposure: return "vault_recovery_screenshot_exposure"
    case .screenshotTaken: return "vault_screenshot_taken"
    case .invalidInput: return "vault_invalid_input"
    case .bindingMismatch: return "vault_binding_mismatch"
    case .mixedPurpose: return "vault_mixed_purpose"
    case .signingFailed: return "vault_signing_failed"
    case .backupMismatch: return "vault_backup_mismatch"
    case .backupExhausted: return "vault_backup_exhausted"
    case .passphraseMismatch: return "vault_passphrase_mismatch"
    default: return "vault_\(self)"
    }
  }

  /// Typed request refusals only; custody and cleanup status policies stay at their call sites.
  // BEGIN generated request refusals (scripts/generate-native-status.py)
  static func requestRefusal(_ status: UInt32) -> Self? {
    switch status {
    case 1, 3, 8, 11, 13, 19, 20, 21, 22, 23, 26, 27, 28, 29, 30, 31, 33:
      return .rustStatus(status)
    default: return nil
    }
  }
  // END generated request refusals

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
    status == 9 ? .storage : requestRefusal(status)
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
