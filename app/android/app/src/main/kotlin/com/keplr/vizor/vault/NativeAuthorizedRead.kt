package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.nio.ByteOrder

internal data class AuthorizedReadResult(
    val status: Int,
    val work: Int,
    val revision: Int,
    val bytes: ByteArray,
) : AutoCloseable {
    override fun close() = bytes.fill(0)

    companion object {
        const val RECORD_BYTES = 80

        fun decode(packet: ByteArray?): AuthorizedReadResult {
            val raw = packet ?: throw VaultFailure(VaultFailureCode.NATIVE)
            try {
                if (raw.size < 16) throw VaultFailure(VaultFailureCode.NATIVE)
                val b = ByteBuffer.wrap(raw).order(ByteOrder.BIG_ENDIAN)
                val status = b.int
                val work = b.int
                val revision = b.int
                val len = b.int
                if (len < 0 || len != b.remaining() || len > RECORD_BYTES) {
                    throw VaultFailure(VaultFailureCode.NATIVE)
                }
                return AuthorizedReadResult(status, work, revision, ByteArray(len).also(b::get))
            } finally {
                raw.fill(0)
            }
        }
    }
}

internal interface AuthorizedReadBackend {
    fun read(ticket: Long, root: ByteArray, intent: ByteArray, nowMs: Long): AuthorizedReadResult
}

internal object RustAuthorizedReadBackend : AuthorizedReadBackend {
    override fun read(ticket: Long, root: ByteArray, intent: ByteArray, nowMs: Long): AuthorizedReadResult =
        AuthorizedReadResult.decode(NativeBridge.credentialAuthorizedRead(ticket, root, intent, nowMs))
}

/** Thin relay for Rust `vault_credential_authorized_read` (re-auth kinds 4..=7, incl. phrase borrow seam). */
internal class AuthorizedReadRelay(
    private val backend: AuthorizedReadBackend = RustAuthorizedReadBackend,
) {
    /** Calls Rust once and zeroizes `root` and `intent` on every exit. Caller owns `bytes` and must close/erase. */
    fun read(ticket: Long, root: ByteArray, intent: ByteArray, nowMs: Long): AuthorizedReadResult {
        try {
            if (ticket == 0L || root.isEmpty() || intent.size != 33) {
                throw VaultFailure(VaultFailureCode.INVALID_INPUT)
            }
            val res = backend.read(ticket, root, intent, nowMs)
            if (res.status != VaultStatusCode.OK || res.bytes.size != AuthorizedReadResult.RECORD_BYTES) {
                res.close()
                throw VaultFailure(when (res.status) {
                    VaultStatusCode.INVALID_INPUT -> VaultFailureCode.INVALID_INPUT
                    VaultStatusCode.PENDING -> VaultFailureCode.BUSY
                    VaultStatusCode.VIEWING_STALE, VaultStatusCode.INVALID_HANDLE -> VaultFailureCode.CANCELLED
                    else -> VaultFailureCode.STORAGE
                })
            }
            return res
        } finally {
            root.fill(0)
            intent.fill(0)
        }
    }
}

internal data class CredentialChangeSnapshot(
    val ticket: Long,
    val action: Int,
    val revision: Int,
    val outcome: Int,
    val flags: Int,
    val retryDelayMs: Long,
) {
    val releasePending: Boolean get() = (flags and CredentialFlag.RELEASE_PENDING) != 0
}

internal interface PasscodeChangeBackend {
    fun snapshot(ticket: Long): CredentialChangeSnapshot
    fun ackAction(ticket: Long, revision: Int, nowMs: Long): LifecycleResult
    fun cancel(ticket: Long, reason: Int, nowMs: Long): LifecycleResult
}

/** Thin relay for Rust `CredentialFlow` kind 8 (`VAULT_CREDENTIAL_KIND_CHANGE`). */
internal class NativePasscodeChangeRelay(
    val ticket: Long,
    private val nowMs: () -> Long,
    private val apply: (LifecycleResult) -> Unit,
    private val backend: PasscodeChangeBackend,
    private val onAction: (CredentialChangeSnapshot) -> Unit = {},
    private val onTerminal: (Int) -> Unit = {},
) : AutoCloseable {
    private var closed = false
    private var dispatching = false
    private var recheck = false
    private var terminalAcked = false

    fun nativeChanged() = dispatch()

    fun dispatch() {
        if (closed) return
        if (dispatching) { recheck = true; return }
        dispatching = true
        try {
            do {
                recheck = false
                val snap = runCatching { backend.snapshot(ticket) }.getOrNull() ?: return
                if (snap.ticket != ticket || snap.retryDelayMs > 0L) return
                if (snap.action != 0) {
                    onAction(snap)
                    return
                }
                if (snap.outcome != CredentialOutcome.NONE) {
                    if (snap.releasePending) return
                    if (!terminalAcked) {
                        terminalAcked = true
                        apply(backend.ackAction(ticket, snap.revision, nowMs()))
                        if (recheck) continue
                    }
                    closed = true
                    onTerminal(snap.outcome)
                }
            } while (recheck && !closed)
        } finally {
            dispatching = false
        }
    }

    override fun close() {
        if (closed) return
        closed = true
        runCatching { backend.cancel(ticket, CredentialReason.USER, nowMs()) }
    }
}
