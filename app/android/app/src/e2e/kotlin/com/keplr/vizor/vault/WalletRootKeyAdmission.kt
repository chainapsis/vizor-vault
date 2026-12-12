package com.keplr.vizor.vault

import android.security.keystore.KeyProperties

/** E2E APK only: preserve product admission, or admit the emulator's actual
 * non-exportable AndroidKeyStore software key for storage-path execution. */
internal object WalletRootKeyAdmission {
    fun accepts(profile: AndroidVaultProfile, key: VaultKeyObservation): Boolean {
        if (AndroidVaultPolicy.accepts(profile, key)) return true
        // Pending setup probes StrongBox before TEE for the same key.
        if (key.securityLevel != KeyProperties.SECURITY_LEVEL_SOFTWARE) return false
        return key.apiLevel >= 31 && key.keySize == 256 &&
            key.purposes == AndroidVaultPolicy.PURPOSES &&
            key.blockModes == setOf(KeyProperties.BLOCK_MODE_GCM) &&
            key.encryptionPaddings == setOf(KeyProperties.ENCRYPTION_PADDING_NONE) &&
            key.generated && key.nonExportable && !key.authenticationRequired &&
            key.authenticationTypes == 0 && !key.hardwareAuthentication && !key.onBodyReuse
    }
}
