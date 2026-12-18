package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.security.SecureRandom

/** One-use Flutter input admission. Rust/coordinator retain every custody rule. */
internal class ExtraWordInputOwner(
    val id: String,
    private val coordinator: AndroidVaultCoordinator,
    private val foreground: () -> Boolean,
    private val finished: (Result<Unit>) -> Unit,
) {
    private var token: ByteArray? = null
    private var terminal: Map<String, Any?>? = null
    private var waiter: ((Map<String, Any?>) -> Unit)? = null
    private var cancelling = false
    private var started = false
    private var retrying = false
    private var cleanup: Result<Unit>? = null
    private val closeWaiters = mutableListOf<(Result<Unit>) -> Unit>()
    val hasWork get() = terminal == null

    companion object {
        private fun failureCode(error: Throwable) = AndroidVaultStore.failureCode(
            error as? Exception ?: VaultFailure(VaultFailureCode.STORAGE))
        fun failure(id: String, error: Throwable): Map<String, Any?> {
            val code = failureCode(error)
            val channel = when (code) {
                VaultFailureCode.BUSY -> "vault_busy"
                VaultFailureCode.INACTIVE -> "vault_inactive"
                VaultFailureCode.CANCELLED -> "vault_cancelled"
                VaultFailureCode.EXPIRED -> "vault_expired"
                VaultFailureCode.DENIED -> "vault_denied"
                VaultFailureCode.UNAVAILABLE -> "vault_unavailable"
                else -> "vault_storage"
            }
            return mapOf("version" to 1, "id" to id, "status" to "failed", "code" to channel)
        }
    }

    fun begin(reply: (Map<String, Any?>) -> Unit) {
        input("none", reply)
    }

    private fun input(feedback: String, reply: (Map<String, Any?>) -> Unit) {
        token?.fill(0)
        val capability = ByteArray(32)
        try { SecureRandom().nextBytes(capability) }
        catch (_: Exception) {
            capability.fill(0)
            close { reply(failure(id, VaultFailure(VaultFailureCode.STORAGE))) }
            return
        }
        token = capability
        // The shared channel owns/wipes its distinct response allocation.
        reply(mapOf("version" to 1, "id" to id, "status" to "input",
            "token" to capability.copyOf(), "feedback" to feedback))
    }

    fun submit(fields: Map<*, *>, reply: (Map<String, Any?>) -> Unit) {
        val capability = token
        val supplied = fields["token"] as? ByteArray
        if (terminal != null || cancelling || capability == null || supplied?.size != 32) {
            reply(failure(id, VaultFailure(VaultFailureCode.CANCELLED))); return
        }
        var difference = 0
        repeat(32) { difference = difference or (supplied[it].toInt() xor capability[it].toInt()) }
        if (difference != 0) {
            reply(failure(id, VaultFailure(VaultFailureCode.CANCELLED))); return
        }
        token = null; capability.fill(0)
        val primary = fields["primary"] as? ByteArray
        val confirmation = fields["confirmation"] as? ByteArray
        if (primary == null || confirmation == null ||
            primary.size > VaultLimits.PASSPHRASE_BYTES || confirmation.size > VaultLimits.PASSPHRASE_BYTES) {
            close { reply(failure(id, VaultFailure(VaultFailureCode.STORAGE))) }; return
        }
        if (!foreground()) {
            close { reply(failure(id, VaultFailure(VaultFailureCode.INACTIVE))) }; return
        }
        // Typing owns only a platform capability. Start Rust's bounded action
        // when the person submits, never while an input form is idle.
        started = true
        coordinator.beginPassphrase(id) { outcome ->
            outcome.getOrNull()?.fill(0)
            if (!(retrying && failureCode(outcome.exceptionOrNull()
                    ?: VaultFailure(VaultFailureCode.NATIVE)) == VaultFailureCode.CANCELLED)) {
                complete(outcome.map { Unit })
            }
        }
        terminal?.let { reply(it); return }
        var first: ByteBuffer? = null
        var second: ByteBuffer? = null
        try {
            val primaryBuffer = ByteBuffer.allocateDirect(maxOf(1, primary.size))
            first = primaryBuffer
            primaryBuffer.put(primary).flip()
            val confirmationBuffer = ByteBuffer.allocateDirect(maxOf(1, confirmation.size))
            second = confirmationBuffer
            confirmationBuffer.put(confirmation).flip()
            coordinator.submitPassphrase(id, primaryBuffer, primary.size, confirmationBuffer, confirmation.size) { outcome ->
                val accepted = outcome.getOrNull()
                if (outcome.isFailure) {
                    reply(failure(id, outcome.exceptionOrNull() ?: VaultFailure(VaultFailureCode.STORAGE)))
                } else if (accepted == AndroidPassphraseSubmitResult.ACCEPTED) {
                    reply(mapOf("version" to 1, "id" to id, "status" to "accepted"))
                } else if (terminal == null && !cancelling) {
                    retryInput(when (accepted) {
                        AndroidPassphraseSubmitResult.MISMATCH -> "mismatch"
                        AndroidPassphraseSubmitResult.RESOURCE_LIMIT -> "limit"
                        else -> "invalid"
                    }, reply)
                } else { reply(failure(id, VaultFailure(VaultFailureCode.CANCELLED))) }
            }
        } catch (_: Exception) {
            close { reply(failure(id, VaultFailure(VaultFailureCode.STORAGE))) }
        } finally {
            for (buffer in listOfNotNull(first, second)) {
                buffer.clear(); repeat(buffer.capacity()) { buffer.put(0) }; buffer.clear()
            }
        }
    }

    private fun retryInput(feedback: String, reply: (Map<String, Any?>) -> Unit) {
        retrying = true
        coordinator.cancelPassphrase(id) { outcome ->
            retrying = false; started = false
            when {
                outcome.isFailure -> {
                    complete(Result.failure(VaultFailure(VaultFailureCode.STORAGE)))
                    reply(failure(id, VaultFailure(VaultFailureCode.STORAGE)))
                }
                cancelling || terminal != null -> {
                    complete(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
                    reply(failure(id, VaultFailure(VaultFailureCode.CANCELLED)))
                }
                else -> input(feedback, reply)
            }
        }
    }

    fun awaitOpened(reply: (Map<String, Any?>) -> Unit) {
        terminal?.let { reply(it); return }
        if (waiter != null) reply(failure(id, VaultFailure(VaultFailureCode.BUSY)))
        else waiter = reply
    }

    fun close(afterCleanup: (Result<Unit>) -> Unit = {}) {
        token?.fill(0); token = null
        cleanup?.let { afterCleanup(it); return }
        if (terminal != null) { afterCleanup(Result.success(Unit)); return }
        closeWaiters.add(afterCleanup)
        if (cancelling) return
        cancelling = true
        if (!started) {
            cleanup = Result.success(Unit)
            complete(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
            val waiters = closeWaiters.toList(); closeWaiters.clear()
            waiters.forEach { it(Result.success(Unit)) }
            return
        }
        coordinator.cancelPassphrase(id) { outcome ->
            cleanup = outcome
            if (outcome.isFailure) complete(Result.failure(VaultFailure(VaultFailureCode.STORAGE)))
            val waiters = closeWaiters.toList(); closeWaiters.clear()
            waiters.forEach { it(outcome) }
        }
    }

    private fun complete(outcome: Result<Unit>) {
        if (terminal != null) return
        token?.fill(0); token = null
        terminal = if (outcome.isSuccess) mapOf("version" to 1, "id" to id, "status" to "opened")
        else if (failureCode(outcome.exceptionOrNull() ?: VaultFailure(VaultFailureCode.STORAGE)) == VaultFailureCode.CANCELLED)
            mapOf("version" to 1, "id" to id, "status" to "cancelled")
        else failure(id, outcome.exceptionOrNull() ?: VaultFailure(VaultFailureCode.STORAGE))
        finished(outcome)
        val callback = waiter; waiter = null
        callback?.invoke(checkNotNull(terminal))
    }
}
