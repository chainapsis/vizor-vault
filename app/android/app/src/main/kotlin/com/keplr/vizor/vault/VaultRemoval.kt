package com.keplr.vizor.vault

/// Fixed platform identity only. This interface cannot retrieve a key or seed.
internal interface VaultRemovalKeys {
    fun deleteFixed()
    fun requireAbsent()
}
