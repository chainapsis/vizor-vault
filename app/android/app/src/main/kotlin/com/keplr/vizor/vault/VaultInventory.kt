package com.keplr.vizor.vault

internal enum class VaultInventoryState(val wire: String) {
    EMPTY("empty"), LOCKED("locked"), MISSING("missing"), INCONSISTENT("inconsistent"), CORRUPT("corrupt"), UNAVAILABLE("unavailable"),
}

/// LOCKED describes public structure/key metadata only. No ciphertext is
/// authenticated, decrypted or exported by inventory inspection.
internal data class AndroidVaultInventory(
    val state: VaultInventoryState, val profile: AndroidVaultProfile? = null,
    val recoveryEligible: Boolean = false,
) {
    fun wire(): Map<String, Any> = mutableMapOf<String, Any>(
        "version" to 1, "state" to state.wire, "recoveryEligible" to recoveryEligible,
    ).apply {
        profile?.let { put("profile", it.wireId) }
    }
}
