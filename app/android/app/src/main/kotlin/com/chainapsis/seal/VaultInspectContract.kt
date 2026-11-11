package com.chainapsis.seal

/** Strict Flutter-facing entry contract. Wallet slots and names never cross this boundary. */
internal object VaultInspectContract {
    private const val VERSION = 2

    enum class NativeEntry {
        OPENED,
        UNLOCK,
        LOCK_THEN_UNLOCK,
        LOCK_THEN_UNAVAILABLE,
        UNAVAILABLE,
    }

    fun accepts(arguments: Any?): Boolean {
        val request = arguments as? Map<*, *> ?: return false
        return request.size == 1 && request.keys == setOf("version") &&
            request["version"] is Int && request["version"] == VERSION
    }

    fun opened(inventory: AndroidVaultInventory): Map<String, Any> {
        require(inventory.state == VaultInventoryState.LOCKED)
        return inventoryResult("opened", inventory)
    }

    fun observed(inventory: AndroidVaultInventory): Map<String, Any> {
        require(inventory.state != VaultInventoryState.LOCKED)
        return inventoryResult("observed", inventory)
    }

    fun setup(): Map<String, Any> = terminal("setup")

    fun cancelled(): Map<String, Any> = terminal("cancelled")

    /** Viewing and the selected key are separate native owners; neither alone can open Home. */
    fun nativeEntry(
        viewingFailure: VaultFailureCode?,
        selectedWalletReady: Boolean,
        lockDrainPending: Boolean = false,
    ): NativeEntry = when {
        lockDrainPending -> NativeEntry.UNAVAILABLE
        viewingFailure == null && selectedWalletReady -> NativeEntry.OPENED
        viewingFailure == VaultFailureCode.AUTHENTICATION_UNAVAILABLE && selectedWalletReady ->
            NativeEntry.LOCK_THEN_UNAVAILABLE
        viewingFailure == null || selectedWalletReady -> NativeEntry.LOCK_THEN_UNLOCK
        mayPresentUnlock(checkNotNull(viewingFailure)) -> NativeEntry.UNLOCK
        else -> NativeEntry.UNAVAILABLE
    }

    /** A known unavailable authenticator/key is reported directly, without collecting a PIN. */
    fun mayPresentUnlock(failure: VaultFailureCode): Boolean = when (failure) {
        VaultFailureCode.AUTHENTICATION_REQUIRED,
        VaultFailureCode.CANCELLED,
        VaultFailureCode.DENIED,
        VaultFailureCode.AUTHENTICATION_CANCELLED,
        VaultFailureCode.AUTHENTICATION_FAILED,
        VaultFailureCode.AUTHENTICATION_TIMEOUT,
        VaultFailureCode.EXPIRED,
        VaultFailureCode.INACTIVE,
        VaultFailureCode.BUSY -> true
        else -> false
    }

    private fun inventoryResult(
        status: String,
        inventory: AndroidVaultInventory,
    ): Map<String, Any> = linkedMapOf(
        "version" to VERSION,
        "status" to status,
        "inventory" to inventory.wire(),
    )

    private fun terminal(status: String): Map<String, Any> = linkedMapOf(
        "version" to VERSION,
        "status" to status,
    )
}
