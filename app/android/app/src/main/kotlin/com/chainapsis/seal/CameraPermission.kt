package com.chainapsis.seal

import java.util.concurrent.atomic.AtomicInteger

/// A system prompt reserves custody without creating a private native session.
/// Reporting background interruption does not prove that the prompt is gone.
internal class AndroidCameraPermissionGate(private val gate: AndroidVaultStorageGate) {
    class Ticket internal constructor(val requestCode: Int)
    private class Pending(val ticket: Ticket, val owner: AndroidVaultStorageGate.Owner,
        var reply: ((Result<Boolean>) -> Unit)?)
    private val lock = Any()
    private var pending: Pending? = null

    fun reserve(reply: (Result<Boolean>) -> Unit): Ticket = synchronized(lock) {
        if (pending != null) throw VaultFailure(VaultFailureCode.BUSY)
        val owner = gate.reserveOwner()
        try {
            val code = requestCodes.getAndIncrement()
            if (code !in 0x5e00..0xffff) throw VaultFailure(VaultFailureCode.UNAVAILABLE)
            Ticket(code).also { pending = Pending(it, owner, reply) }
        } catch (failure: Throwable) { owner.close(); throw failure }
    }

    fun background() {
        val reply = synchronized(lock) { pending?.let { it.reply.also { _ -> it.reply = null } } }
        runCatching { reply?.invoke(Result.failure(VaultFailure(VaultFailureCode.INACTIVE))) }
    }

    fun complete(requestCode: Int, granted: Boolean): Boolean =
        finish(requestCode, Result.success(granted))

    fun fail(requestCode: Int): Boolean =
        finish(requestCode, Result.failure(VaultFailure(VaultFailureCode.UNAVAILABLE)))

    private fun finish(requestCode: Int, outcome: Result<Boolean>): Boolean {
        val current = synchronized(lock) {
            pending?.takeIf { it.ticket.requestCode == requestCode }?.also { pending = null }
        } ?: return false
        try { runCatching { current.reply?.invoke(outcome) } }
        finally { current.reply = null; current.owner.close() }
        return true
    }

    fun destroy() {
        val current = synchronized(lock) { pending.also { pending = null } } ?: return
        try { runCatching { current.reply?.invoke(Result.failure(VaultFailure(VaultFailureCode.INACTIVE))) } }
        finally { current.reply = null; current.owner.close() }
    }

    companion object {
        // No wrap/reuse in a process: an old OS callback cannot close a new prompt.
        private val requestCodes = AtomicInteger(0x5e00)
    }
}
