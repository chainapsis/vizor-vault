package com.keplr.vizor.vault

internal fun protectedCustodyFailureCode(failure: Exception): VaultFailureCode {
    if (failure is android.security.keystore.KeyPermanentlyInvalidatedException ||
        failure is javax.crypto.AEADBadTagException) {
        return VaultFailureCode.CUSTODY_CORRUPT
    }
    return when (val code = AndroidVaultStore.failureCode(failure)) {
        VaultFailureCode.MISSING -> VaultFailureCode.CUSTODY_MISSING
        VaultFailureCode.CORRUPT -> VaultFailureCode.CUSTODY_CORRUPT
        else -> code
    }
}

// Shared platform channel classification; no single-record storage remains.
internal class AndroidVaultStore {
    companion object {
        internal fun failureCode(failure: Exception): VaultFailureCode = when (failure) {
            is VaultFailure -> failure.code
            is java.nio.file.FileAlreadyExistsException -> VaultFailureCode.ALREADY_EXISTS
            is java.nio.file.NoSuchFileException -> VaultFailureCode.MISSING
            is android.security.keystore.UserNotAuthenticatedException -> VaultFailureCode.DENIED
            is android.security.keystore.KeyPermanentlyInvalidatedException,
            is android.security.keystore.StrongBoxUnavailableException,
            is java.security.GeneralSecurityException,
            is java.security.ProviderException -> VaultFailureCode.UNAVAILABLE
            else -> VaultFailureCode.STORAGE
        }
    }
}
