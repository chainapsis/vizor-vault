package com.chainapsis.seal

/// Process-wide exclusion between prepared custody use and deliberate removal.
/// A lease stays live through native work and exact cleanup, including after
/// authentication or lifecycle cancellation. Uncertain cleanup is terminal.
internal class AndroidVaultStorageGate {
    private val lock = Any()
    private var users = 0
    private var removal: Removal? = null
    private var fault = false

    fun acquireUse(): Use = synchronized(lock) {
        requireAvailable()
        if (removal != null) throw VaultFailure(VaultFailureCode.BUSY)
        users++
        Use()
    }

    fun reserveRemoval(): Removal = synchronized(lock) {
        requireAvailable()
        if (removal != null || users != 0) throw VaultFailure(VaultFailureCode.BUSY)
        Removal().also { removal = it }
    }

    private fun requireAvailable() {
        if (fault) throw VaultFailure(VaultFailureCode.STORAGE)
    }

    inner class Use internal constructor() : AutoCloseable {
        private var closed = false
        fun block() = synchronized(lock) { if (!closed) fault = true }
        override fun close() = synchronized(lock) {
            if (!closed) { closed = true; users-- }
        }
    }

    inner class Removal internal constructor() : AutoCloseable {
        fun requireCurrent() = synchronized(lock) {
            requireAvailable()
            if (removal !== this) throw VaultFailure(VaultFailureCode.CANCELLED)
        }
        fun block() = synchronized(lock) { if (removal === this) fault = true }
        override fun close() = synchronized(lock) {
            if (removal === this) removal = null
        }
    }

    companion object {
        val process = AndroidVaultStorageGate()
    }
}
