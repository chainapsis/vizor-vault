package com.keplr.vizor.vault

import java.util.concurrent.atomic.AtomicInteger

/// A system prompt reserves custody without creating a private native session.
/// Reporting background interruption does not prove that the prompt is gone.
internal class AndroidCameraPermissionGate(
    private val gate: AndroidVaultStorageGate,
    private val now: () -> Long = {
        java.util.concurrent.TimeUnit.NANOSECONDS.toMillis(System.nanoTime())
    },
) {
    class Ticket internal constructor(val requestCode: Int)
    private class Pending(val ticket: Ticket, val owner: AndroidVaultStorageGate.Owner,
        var reply: ((Result<Boolean>) -> Unit)?) {
        var launched = false
        var armedUntil = 0L
        var userLeaveHintConsumed = false
        var awaitingResume = false
        var deferred: Result<Boolean>? = null
        var revoked = false
    }
    private class Delivery(
        val owner: AndroidVaultStorageGate.Owner,
        val reply: ((Result<Boolean>) -> Unit)?,
        val outcome: Result<Boolean>?,
        val closeOwner: Boolean = true,
    )
    private val lock = Any()
    private var pending: Pending? = null
    val isPending: Boolean get() = synchronized(lock) { pending != null }
    /** The system prompt itself took the foreground. */
    val awaitsResume: Boolean get() = synchronized(lock) { pending?.let { it.awaitingResume && !it.revoked } == true }

    fun reserve(reply: (Result<Boolean>) -> Unit): Ticket = synchronized(lock) {
        if (pending != null) throw VaultFailure(VaultFailureCode.BUSY)
        val owner = gate.reserveOwner()
        try {
            val code = requestCodes.getAndIncrement()
            if (code !in 0x5e00..0xffff) throw VaultFailure(VaultFailureCode.UNAVAILABLE)
            Ticket(code).also { pending = Pending(it, owner, reply) }
        } catch (failure: Throwable) { owner.close(); throw failure }
    }

    fun arm(requestCode: Int): Boolean = synchronized(lock) {
        val current = pending?.takeIf {
            it.ticket.requestCode == requestCode && !it.revoked && !it.launched && !it.awaitingResume
        } ?: return@synchronized false
        current.armedUntil = now() + ARM_WINDOW_MS
        true
    }

    fun markLaunched(requestCode: Int): Boolean = synchronized(lock) {
        val current = pending?.takeIf {
            it.ticket.requestCode == requestCode && !it.revoked && !it.launched && !it.awaitingResume &&
                it.armedUntil > now()
        } ?: return@synchronized false
        current.launched = true
        true
    }

    fun pauseForSystemPrompt(): Boolean = synchronized(lock) {
        val current = pending?.takeIf {
            it.launched && !it.revoked && it.armedUntil > now()
        } ?: return@synchronized false
        current.launched = false
        current.awaitingResume = true
        true
    }

    fun consumeExpectedUserLeaveHint(): Boolean = synchronized(lock) {
        val current = pending?.takeIf {
            it.launched && !it.revoked && !it.awaitingResume && !it.userLeaveHintConsumed &&
                it.armedUntil > now()
        } ?: return@synchronized false
        current.userLeaveHintConsumed = true
        true
    }

    fun resumeFromSystemPrompt(): Boolean {
        val delivery = synchronized(lock) {
            val current = pending?.takeIf { it.awaitingResume && !it.revoked }
                ?: return false
            current.awaitingResume = false
            val outcome = current.deferred ?: return true
            pending = null
            Delivery(current.owner, current.reply.also { current.reply = null }, outcome)
        }
        deliver(delivery)
        return true
    }

    fun background() {
        val delivery = synchronized(lock) {
            val current = pending ?: return@synchronized null
            current.revoked = true
            val reply = current.reply.also { current.reply = null }
            if (current.deferred == null) {
                Delivery(current.owner, reply, Result.failure(VaultFailure(VaultFailureCode.INACTIVE)),
                    closeOwner = false)
            } else {
                pending = null
                Delivery(current.owner, reply, Result.failure(VaultFailure(VaultFailureCode.INACTIVE)))
            }
        } ?: return
        runCatching { delivery.reply?.invoke(checkNotNull(delivery.outcome)) }
        if (delivery.closeOwner) delivery.owner.close()
    }

    fun complete(requestCode: Int, granted: Boolean): Boolean =
        finish(requestCode, Result.success(granted), deferUntilResume = true)

    fun fail(requestCode: Int): Boolean =
        finish(requestCode, Result.failure(VaultFailure(VaultFailureCode.UNAVAILABLE)), deferUntilResume = false)

    fun expire(requestCode: Int): Boolean {
        val delivery = synchronized(lock) {
            val current = pending?.takeIf {
                it.ticket.requestCode == requestCode && !it.awaitingResume && it.armedUntil > 0 &&
                    it.armedUntil <= now()
            } ?: return false
            pending = null
            Delivery(
                current.owner,
                current.reply.also { current.reply = null },
                Result.failure(VaultFailure(VaultFailureCode.UNAVAILABLE)),
            )
        }
        deliver(delivery)
        return true
    }

    private fun finish(requestCode: Int, outcome: Result<Boolean>, deferUntilResume: Boolean): Boolean {
        val delivery = synchronized(lock) {
            val current = pending?.takeIf { it.ticket.requestCode == requestCode } ?: return false
            if (current.deferred != null) return false
            if (deferUntilResume && current.awaitingResume && !current.revoked) {
                current.deferred = outcome
                return true
            }
            pending = null
            Delivery(current.owner, current.reply.also { current.reply = null },
                if (current.revoked) null else outcome)
        }
        deliver(delivery)
        return true
    }

    private fun deliver(delivery: Delivery) {
        try { runCatching { delivery.outcome?.let { delivery.reply?.invoke(it) } } }
        finally { if (delivery.closeOwner) delivery.owner.close() }
    }

    fun destroy() {
        val current = synchronized(lock) { pending.also { pending = null } } ?: return
        try { runCatching { current.reply?.invoke(Result.failure(VaultFailure(VaultFailureCode.INACTIVE))) } }
        finally { current.reply = null; current.owner.close() }
    }

    companion object {
        // No wrap/reuse in a process: an old OS callback cannot close a new prompt.
        private val requestCodes = AtomicInteger(0x5e00)
        internal const val ARM_WINDOW_MS = 5_000L
    }
}
