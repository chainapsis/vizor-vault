package com.chainapsis.seal

/// Process-wide exclusion between prepared custody use and deliberate removal.
/// A lease stays live through native work and exact cleanup, including after
/// authentication or lifecycle cancellation. Uncertain cleanup is terminal.
internal class AndroidVaultStorageGate {
    private val lock = Any()
    private var users = 0
    private var removal: Removal? = null
    private var fault = false
    private var observationGeneration = 0L
    val hasCleanupFault: Boolean get() = synchronized(lock) { fault }
    val removalPending: Boolean get() = synchronized(lock) { removal != null }
    fun observationTicket(): Long? = synchronized(lock) {
        if (fault || removal != null) null else observationGeneration
    }
    fun isObservationCurrent(ticket: Long): Boolean = synchronized(lock) {
        !fault && removal == null && observationGeneration == ticket
    }

    fun acquireUse(): Use = synchronized(lock) {
        requireAvailable()
        if (removal != null) throw VaultFailure(VaultFailureCode.BUSY)
        users++
        Use()
    }

    fun reserveRemoval(): Removal = synchronized(lock) {
        requireAvailable()
        if (removal != null || users != 0) throw VaultFailure(VaultFailureCode.BUSY)
        observationGeneration++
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
        private var running = false
        private var consumed = false
        private var closeRequested = false
        fun belongsTo(gate: AndroidVaultStorageGate): Boolean = this@AndroidVaultStorageGate === gate
        fun requireCurrent() = synchronized(lock) {
            requireAvailable()
            if (removal !== this) throw VaultFailure(VaultFailureCode.CANCELLED)
        }
        fun <T> commit(body: () -> T): T {
            synchronized(lock) {
                requireCurrent()
                if (consumed || closeRequested) throw VaultFailure(VaultFailureCode.CANCELLED)
                consumed = true
                running = true
            }
            try { return body() }
            catch (failure: Throwable) { block(); throw failure }
            finally { synchronized(lock) {
                running = false
                if (closeRequested && removal === this) removal = null
            } }
        }
        fun block() = synchronized(lock) { if (removal === this) fault = true }
        override fun close() = synchronized(lock) {
            closeRequested = true
            if (!running && removal === this) removal = null
        }
    }

    companion object {
        val process = AndroidVaultStorageGate()
    }
}
