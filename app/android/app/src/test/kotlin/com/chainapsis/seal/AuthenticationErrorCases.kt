package com.chainapsis.seal

import android.hardware.biometrics.BiometricPrompt

internal data class AuthenticationErrorCase(
    val platformCode: Int,
    val vault: VaultFailureCode,
    val credential: QrAutoCloseCredentialResult,
)

// Independent expectations shared by the actual intent-controller tests.
internal val authenticationErrorCases = listOf(
    AuthenticationErrorCase(BiometricPrompt.BIOMETRIC_ERROR_CANCELED,
        VaultFailureCode.CANCELLED, QrAutoCloseCredentialResult.CANCELLED),
    AuthenticationErrorCase(BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED,
        VaultFailureCode.CANCELLED, QrAutoCloseCredentialResult.CANCELLED),
    AuthenticationErrorCase(BiometricPrompt.BIOMETRIC_ERROR_TIMEOUT,
        VaultFailureCode.AUTHENTICATION_TIMEOUT, QrAutoCloseCredentialResult.DENIED),
    AuthenticationErrorCase(BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT,
        VaultFailureCode.AUTHENTICATION_LOCKED, QrAutoCloseCredentialResult.DENIED),
    AuthenticationErrorCase(BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT_PERMANENT,
        VaultFailureCode.AUTHENTICATION_LOCKED, QrAutoCloseCredentialResult.DENIED),
    AuthenticationErrorCase(BiometricPrompt.BIOMETRIC_ERROR_UNABLE_TO_PROCESS,
        VaultFailureCode.AUTHENTICATION_FAILED, QrAutoCloseCredentialResult.DENIED),
    AuthenticationErrorCase(BiometricPrompt.BIOMETRIC_ERROR_NO_SPACE,
        VaultFailureCode.AUTHENTICATION_FAILED, QrAutoCloseCredentialResult.DENIED),
    AuthenticationErrorCase(BiometricPrompt.BIOMETRIC_ERROR_VENDOR,
        VaultFailureCode.AUTHENTICATION_FAILED, QrAutoCloseCredentialResult.DENIED),
    AuthenticationErrorCase(BiometricPrompt.BIOMETRIC_ERROR_HW_UNAVAILABLE,
        VaultFailureCode.AUTHENTICATION_UNAVAILABLE, QrAutoCloseCredentialResult.UNAVAILABLE),
    AuthenticationErrorCase(BiometricPrompt.BIOMETRIC_ERROR_HW_NOT_PRESENT,
        VaultFailureCode.AUTHENTICATION_UNAVAILABLE, QrAutoCloseCredentialResult.UNAVAILABLE),
    AuthenticationErrorCase(BiometricPrompt.BIOMETRIC_ERROR_NO_BIOMETRICS,
        VaultFailureCode.AUTHENTICATION_UNAVAILABLE, QrAutoCloseCredentialResult.UNAVAILABLE),
    AuthenticationErrorCase(BiometricPrompt.BIOMETRIC_ERROR_NO_DEVICE_CREDENTIAL,
        VaultFailureCode.AUTHENTICATION_UNAVAILABLE, QrAutoCloseCredentialResult.UNAVAILABLE),
    AuthenticationErrorCase(BiometricPrompt.BIOMETRIC_ERROR_SECURITY_UPDATE_REQUIRED,
        VaultFailureCode.AUTHENTICATION_UNAVAILABLE, QrAutoCloseCredentialResult.DENIED),
    AuthenticationErrorCase(999, VaultFailureCode.AUTHENTICATION_FAILED, QrAutoCloseCredentialResult.DENIED),
)
