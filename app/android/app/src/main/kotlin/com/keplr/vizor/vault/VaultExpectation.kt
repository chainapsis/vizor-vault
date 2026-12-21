package com.keplr.vizor.vault

import java.nio.file.Path

/// The native-selected protocol network (wire values from `vault_signer_network`).
/// Only explicit Settings activation changes it; QR data never selects it.
internal val VaultNetwork.label get() = name.lowercase(java.util.Locale.ROOT)

internal fun VaultNetwork.Companion.fromWire(value: Int): VaultNetwork =
    VaultNetwork.entries.singleOrNull { it.wire.toInt() == value } ?: throw VaultFailure(VaultFailureCode.NATIVE)

internal fun VaultNetwork.Companion.selected(): VaultNetwork = fromWire(NativeBridge.signerNetwork())

/// One custody directory, independent of the selected signing network.
internal object VaultNamespace {
    fun directory(root: Path, name: String): Path = root.resolve(name)
}

/// The current fixed network-bound storage contract; public metadata only.
internal data class AndroidVaultStorageForm(
    val profile: AndroidVaultProfile,
    val network: VaultNetwork,
) {
    val version: Int get() = 2

    fun requireBoundTo(selected: VaultNetwork): AndroidVaultProfile {
        if (network != selected) throw VaultFailure(VaultFailureCode.NETWORK_MISMATCH)
        return profile
    }

    companion object {
        fun bound(profile: AndroidVaultProfile, network: VaultNetwork) = AndroidVaultStorageForm(profile, network)
    }
}
