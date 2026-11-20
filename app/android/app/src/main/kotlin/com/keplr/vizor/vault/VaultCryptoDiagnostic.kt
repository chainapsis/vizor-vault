package com.keplr.vizor.vault

import android.os.Build
import android.security.KeyStoreException
import android.security.keystore.UserNotAuthenticatedException
import java.security.InvalidKeyException
import javax.crypto.AEADBadTagException

internal enum class VaultCryptoPhase(val wire: String) {
    ENCRYPT_INIT("android-encrypt-init"),
    ENCRYPT_AAD("android-encrypt-aad"),
    ENCRYPT_FINAL("android-encrypt-final"),
    DECRYPT_INIT("android-decrypt-init"),
    DECRYPT_AAD("android-decrypt-aad"),
    DECRYPT_FINAL("android-decrypt-final"),
}

// Diagnostics carry fixed context only, never Throwable/provider text or key data.
// They do not participate in custody policy or the primary failure classification.
internal class VaultCryptoDiagnostic private constructor(
    private val phase: VaultCryptoPhase,
    private val reason: Reason,
    private val keystoreStatus: Int?,
) {
    private enum class Reason(val wire: String) {
        KEYSTORE("keystore"),
        USER_NOT_AUTHENTICATED("user-not-authenticated"),
        INVALID_KEY("invalid-key"),
        AUTHENTICATION_TAG("authentication-tag"),
        CRYPTO("crypto"),
    }

    fun wire(): Map<String, Any> = linkedMapOf<String, Any>(
        "version" to 1,
        "phase" to phase.wire,
        "reason" to reason.wire,
    ).apply { keystoreStatus?.let { put("keystoreStatus", it) } }

    companion object {
        fun capture(phase: VaultCryptoPhase, failure: Exception): VaultCryptoDiagnostic {
            var reason: Reason? = null
            var status: Int? = null
            var current: Throwable? = failure
            // Providers may wrap a typed Keystore failure. Bound the walk even
            // for cyclic causes; never inspect messages or hidden error codes.
            repeat(8) {
                val cause = current ?: return@repeat
                if (reason == null) reason = when (cause) {
                    is UserNotAuthenticatedException -> Reason.USER_NOT_AUTHENTICATED
                    is AEADBadTagException -> Reason.AUTHENTICATION_TAG
                    is InvalidKeyException -> Reason.INVALID_KEY
                    else -> if (Build.VERSION.SDK_INT >= 33 && cause is KeyStoreException) Reason.KEYSTORE else null
                }
                if (status == null && Build.VERSION.SDK_INT >= 33 && cause is KeyStoreException) {
                    // Public normalized Keystore code, not raw KeyMint status.
                    status = runCatching { cause.numericErrorCode }.getOrNull()?.takeIf { it >= 0 }
                }
                current = cause.cause
            }
            return VaultCryptoDiagnostic(phase, reason ?: Reason.CRYPTO, status)
        }
    }
}
