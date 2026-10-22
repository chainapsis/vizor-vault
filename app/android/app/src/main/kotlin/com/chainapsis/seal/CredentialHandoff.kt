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
) : CredentialHandoff {
    private data class Active(
        val ticket: CredentialHandoffTicket,
        val deadline: Long,
        var sawPause: Boolean = false,
        var sawStop: Boolean = false,
        var completion: (() -> Unit)? = null,
    )

    private var active: Active? = null
    val isActive: Boolean get() = active != null
    val preservesNativeVault: Boolean get() = active != null
    val preservesSharedSpend: Boolean get() = active?.ticket?.purpose in setOf("signing", "qrPreference")
    val preservesRecoveryOverlay: Boolean get() = active?.ticket?.purpose == "creation"
    val preservesRetirementOverlay: Boolean get() = active?.ticket?.purpose == "retirement"
    val preservesPhraseOverlay: Boolean get() = active?.ticket?.purpose == "phraseReveal"
    val preservesPassphraseOverlay: Boolean get() = active?.ticket?.purpose == "passphraseOpen"

    fun pendingTicket(purpose: String, id: String): CredentialHandoffTicket? =
        active?.ticket?.takeIf { it.purpose == purpose && it.id == id }

    override fun begin(
        purpose: String,
        id: String?,
        remainingMs: Int,
        completion: (Result<CredentialHandoffTicket>) -> Unit,
    ) {
        if (!foreground() || active != null || remainingMs !in 1..120_000 ||
            purpose !in setOf("entry", "signing", "qrPreference") ||
            (purpose == "entry" && id != null) ||
            (purpose in setOf("signing", "qrPreference") &&
                (id == null || !id.matches(Regex("^[0-9a-f]{64}$"))))) {
            completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
            return
        }
        val ticket = CredentialHandoffTicket(purpose, id, randomToken())
        val candidate = Active(ticket, now() + remainingMs)
        active = candidate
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
                val accepted = result as? Map<*, *>
                val valid = accepted != null && accepted.size == 2 &&
                    accepted["version"] == 1 && accepted["accepted"] == true
                if (active !== candidate || !valid || !foreground() || now() >= candidate.deadline) {
                    if (active === candidate) active = null
                    completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
                } else completion(Result.success(ticket))
            }
            override fun error(code: String, message: String?, details: Any?) {
                if (active === candidate) active = null
                completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
            }
            override fun notImplemented() {
                if (active === candidate) active = null
                completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
            }
        }
        if (!send(payload, reply)) {
            active = null
            completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
        }
    }

    override fun beginNative(
        purpose: String,
        remainingMs: Int,
        completion: (Result<CredentialHandoffTicket>) -> Unit,
    ) {
        if (!foreground() || active != null || remainingMs !in 1..120_000 ||
            purpose !in NATIVE_PURPOSES) {
            completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
            return
        }
        val ticket = CredentialHandoffTicket(purpose, null, randomToken())
        active = Active(ticket, now() + remainingMs)
        completion(Result.success(ticket))
    }

    override fun complete(ticket: CredentialHandoffTicket, delivery: () -> Unit) {
        val current = active?.takeIf { it.ticket == ticket } ?: return
        if (now() >= current.deadline) {
            finish(current, "revoked", null)
            onRevoked()
        } else if (current.sawPause && !foreground()) current.completion = delivery
        else finish(current, "completed", delivery)
    }

    override fun revoke(ticket: CredentialHandoffTicket) {
        val current = active?.takeIf { it.ticket == ticket } ?: return
        finish(current, "revoked", null)
    }

    fun paused(): Boolean {
        val current = active ?: return false
        if (current.sawPause) {
            finish(current, "revoked", null)
            onRevoked()
            return false
        }
        current.sawPause = true
        return true
    }

    fun stopped(): Boolean {
        val current = active ?: return false
        if (!current.sawPause || current.sawStop) {
            finish(current, "revoked", null)
            onRevoked()
            return false
        }
        current.sawStop = true
        return true
    }

    fun resumed() {
        val current = active ?: return
        val delivery = current.completion ?: return
        if (now() >= current.deadline) {
            finish(current, "revoked", null)
            onRevoked()
        } else finish(current, "completed", delivery)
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
        if (current.ticket.purpose in setOf("entry", "signing", "qrPreference")) {
            send(mapOf(
                "version" to 1,
                "phase" to "end",
                "purpose" to current.ticket.purpose,
                "id" to current.ticket.id,
                "token" to current.ticket.token,
                "reason" to reason,
            ), null)
        }
        delivery?.invoke()
    }

    private fun send(payload: Map<String, Any?>, result: MethodChannel.Result?): Boolean {
        transport?.let { return it(payload, result) }
        val target = channel() ?: return false
        target.invokeMethod("credentialHandoff", payload, result)
        return true
    }

    private fun randomToken(): String = ByteArray(32).also(SecureRandom()::nextBytes)
        .joinToString("") { "%02x".format(it) }

    private companion object {
        val NATIVE_PURPOSES = setOf(
            "creation", "legacySigning", "accountExport", "pairingContextExport", "phraseReveal",
            "passphraseOpen", "retirement",
        )
    }
}
