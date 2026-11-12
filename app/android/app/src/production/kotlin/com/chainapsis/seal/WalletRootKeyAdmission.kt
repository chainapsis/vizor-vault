package com.chainapsis.seal

/** Product variants admit only the exact hardware-backed custody policy. */
internal object WalletRootKeyAdmission {
    fun accepts(profile: AndroidVaultProfile, key: VaultKeyObservation): Boolean =
        AndroidVaultPolicy.accepts(profile, key)
}
