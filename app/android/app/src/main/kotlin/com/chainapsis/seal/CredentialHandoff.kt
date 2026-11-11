package com.chainapsis.seal

import android.os.SystemClock
import io.flutter.plugin.common.MethodChannel
import java.security.SecureRandom

internal data class CredentialHandoffTicket(
    val purpose: String,
    val id: String?,
    val token: String,
)

internal interface CredentialHandoff {
    fun begin(
        purpose: String,
        id: String?,
        remainingMs: Int,
        completion: (Result<CredentialHandoffTicket>) -> Unit,
    )
    fun beginNative(
        purpose: String,
        remainingMs: Int,
        completion: (Result<CredentialHandoffTicket>) -> Unit,
    ) = completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
    fun launched(ticket: CredentialHandoffTicket): Boolean = false
    fun complete(ticket: CredentialHandoffTicket, delivery: () -> Unit)
    fun revoke(ticket: CredentialHandoffTicket)
}

internal object NoCredentialHandoff : CredentialHandoff {
    override fun begin(
        purpose: String,
        id: String?,
        remainingMs: Int,
        completion: (Result<CredentialHandoffTicket>) -> Unit,
    ) = completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
    override fun beginNative(
        purpose: String,
        remainingMs: Int,
        completion: (Result<CredentialHandoffTicket>) -> Unit,
    ) = completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
    override fun complete(ticket: CredentialHandoffTicket, delivery: () -> Unit) = Unit
    override fun revoke(ticket: CredentialHandoffTicket) = Unit
}

/**
 * Bridges only the expected framework credential UI lifecycle transition.
 * The token grants no custody, review or signing authority.
 */
internal class AndroidCredentialHandoff(
    private val channel: () -> MethodChannel?,
    private val foreground: () -> Boolean,
    private val onRevoked: () -> Unit,
    private val now: () -> Long = SystemClock::elapsedRealtime,
    private val transport: ((Map<String, Any?>, MethodChannel.Result?) -> Boolean)? = null,
    private val timeout: (Long, () -> Unit) -> AutoCloseable = { milliseconds, body ->
        SystemVaultScheduler().timeout(milliseconds, body)
    },
) : CredentialHandoff {
    private data class Active(
        val ticket: CredentialHandoffTicket,
        val deadline: Long,
        var acknowledged: Boolean = false,
        var launched: Boolean = false,
        var launchAcknowledged: Boolean = false,
        var revoked: Boolean = false,
        var timer: AutoCloseable? = null,
        var sawPause: Boolean = false,
        var sawStop: Boolean = false,
        var completion: (() -> Unit)? = null,
    )

    private var active: Active? = null
    val isActive: Boolean get() = active != null
    private val launchedTicket: CredentialHandoffTicket?
        get() = active?.takeIf { it.launched && now() < it.deadline }?.ticket
    val preservesNativeVault: Boolean get() = launchedTicket != null
    val preservesSharedSpend: Boolean get() = launchedTicket?.purpose in setOf("signing", "qrPreference")
    val preservesRecoveryOverlay: Boolean get() = launchedTicket?.purpose == "creation"
    val preservesRetirementOverlay: Boolean get() = launchedTicket?.purpose == "retirement"
    val preservesPhraseOverlay: Boolean get() = launchedTicket?.purpose == "phraseReveal"
    val preservesPassphraseOverlay: Boolean get() = launchedTicket?.purpose == "passphraseOpen"

    fun pendingTicket(purpose: String, id: String): CredentialHandoffTicket? =
        active?.ticket?.takeIf { it.purpose == purpose && it.id == id }

    override fun begin(
        purpose: String,
        id: String?,
        remainingMs: Int,
        completion: (Result<CredentialHandoffTicket>) -> Unit,
    ) = reserve(purpose, id, remainingMs, false, completion)

    private fun reserve(
        purpose: String,
        id: String?,
        remainingMs: Int,
        native: Boolean,
        completion: (Result<CredentialHandoffTicket>) -> Unit,
    ) {
        val isForeground = foreground()
        if (!isForeground || active != null) {
            completion(Result.failure(VaultFailure(if (!isForeground) VaultFailureCode.INACTIVE else VaultFailureCode.BUSY)))
            return
        }
        if (remainingMs !in 1..120_000 ||
            purpose !in (if (native) NATIVE_PURPOSES else setOf("entry", "signing", "qrPreference")) ||
            ((native || purpose == "entry") && id != null) ||
            (purpose in setOf("signing", "qrPreference") &&
                (id == null || !id.matches(Regex("^[0-9a-f]{64}$"))))) {
            completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
            return
        }
        val ticket = CredentialHandoffTicket(purpose, id, randomToken())
        val candidate = Active(ticket, now() + remainingMs)
        active = candidate
        try {
            candidate.timer = timeout(remainingMs.toLong()) {
                if (active === candidate) revoke(ticket)
            }
        } catch (_: Exception) {
            revoke(ticket)
            completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
            return
        }
        val payload = mapOf(
            "version" to 1,
            "phase" to "begin",
            "purpose" to purpose,
            "id" to id,
            "token" to ticket.token,
            "remainingMs" to remainingMs,
        )
        val reply = object : MethodChannel.Result {
            override fun success(result: Any?) {
                if (active !== candidate || candidate.acknowledged) return
                val accepted = result as? Map<*, *>
                val valid = accepted != null && accepted.size == 2 &&
                    accepted["version"] == 1 && accepted["accepted"] == true
                if (active !== candidate || !valid || !foreground() || now() >= candidate.deadline) {
                    revoke(ticket)
                    completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
                } else {
                    candidate.acknowledged = true
                    completion(Result.success(ticket))
                }
            }
            override fun error(code: String, message: String?, details: Any?) {
                if (active !== candidate || candidate.acknowledged) return
                revoke(ticket)
                completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
            }
            override fun notImplemented() {
                if (active !== candidate || candidate.acknowledged) return
                revoke(ticket)
                completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
            }
        }
        if (!send(payload, reply)) {
            revoke(ticket)
            completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
        }
    }

    override fun beginNative(
        purpose: String,
        remainingMs: Int,
        completion: (Result<CredentialHandoffTicket>) -> Unit,
    ) = reserve(purpose, null, remainingMs, true, completion)

    // Called only after the exact platform authenticate call returns normally.
    // This is bounded launch evidence, never a claim that the prompt is visible.
    override fun launched(ticket: CredentialHandoffTicket): Boolean {
        val current = active?.takeIf { it.ticket == ticket } ?: return false
        if (!current.acknowledged || current.launched || !foreground() || now() >= current.deadline) {
            revoke(ticket)
            return false
        }
        current.launched = true
        val reply = object : MethodChannel.Result {
            override fun success(result: Any?) {
                if (active !== current || current.launchAcknowledged) return
                val accepted = result as? Map<*, *>
                if (accepted?.size != 2 || accepted["version"] != 1 ||
                        accepted["accepted"] != true || now() >= current.deadline) revoke(ticket)
                else {
                    current.launchAcknowledged = true
                    current.completion?.let { if (foreground()) finish(current, "completed", it) }
                }
            }
            override fun error(code: String, message: String?, details: Any?) = revoke(ticket)
            override fun notImplemented() = revoke(ticket)
        }
        if (!send(mapOf(
                "version" to 1, "phase" to "launched", "purpose" to ticket.purpose,
                "id" to ticket.id, "token" to ticket.token,
                "remainingMs" to (current.deadline - now()).toInt(),
            ), reply)) revoke(ticket)
        return !current.revoked
    }

    override fun complete(ticket: CredentialHandoffTicket, delivery: () -> Unit) {
        val current = active?.takeIf { it.ticket == ticket } ?: return
        if (now() >= current.deadline) {
            finish(current, "revoked", null)
            onRevoked()
        } else if (!current.launchAcknowledged || !foreground()) {
            // A synchronous callback must not run before authenticate returns.
            if (current.completion == null) current.completion = delivery
        }
        else finish(current, "completed", delivery)
    }

    override fun revoke(ticket: CredentialHandoffTicket) {
        val current = active?.takeIf { it.ticket == ticket } ?: return
        finish(current, "revoked", null)
        onRevoked()
    }

    fun paused(): Boolean {
        val current = active ?: return false
        if (!current.launched || now() >= current.deadline || current.sawPause) {
            finish(current, "revoked", null)
            onRevoked()
            return false
        }
        current.sawPause = true
        return true
    }

    fun stopped(): Boolean {
        val current = active ?: return false
        if (!current.launched || now() >= current.deadline || !current.sawPause || current.sawStop) {
            finish(current, "revoked", null)
            onRevoked()
            return false
        }
        current.sawStop = true
        return true
    }

    fun resumed() {
        val current = active ?: return
        if (now() >= current.deadline) {
            finish(current, "revoked", null)
            onRevoked()
        } else if (current.launchAcknowledged) current.completion?.let { finish(current, "completed", it) }
    }

    fun userLeft() {
        val current = active ?: return
        finish(current, "revoked", null)
        onRevoked()
    }

    // Screen-off is distinct from the credential Activity's expected stop.
    fun screenLocked() = userLeft()

    private fun finish(current: Active, reason: String, delivery: (() -> Unit)?) {
        if (active !== current) return
        active = null
        current.revoked = reason == "revoked"
        current.timer?.close()
        val sent = send(mapOf(
                "version" to 1,
                "phase" to "end",
                "purpose" to current.ticket.purpose,
                "id" to current.ticket.id,
                "token" to current.ticket.token,
                "reason" to reason,
            ), null)
        if (reason == "completed" && !sent) {
            current.revoked = true
            onRevoked()
            return
        }
        delivery?.invoke()
    }

    private fun send(payload: Map<String, Any?>, result: MethodChannel.Result?): Boolean {
        return try {
            transport?.let { return it(payload, result) }
            val target = channel() ?: return false
            target.invokeMethod("credentialHandoff", payload, result)
            true
        } catch (_: Exception) { false }
    }

    private fun randomToken(): String = ByteArray(32).also(SecureRandom()::nextBytes)
        .joinToString("") { "%02x".format(it) }

    private companion object {
        val NATIVE_PURPOSES = setOf(
            "creation", "legacySigning", "phraseReveal",
            "passphraseOpen", "retirement", "walletChange",
        )
    }
}
