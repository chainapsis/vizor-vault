package com.keplr.vizor.vault

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference
import java.util.concurrent.atomic.AtomicBoolean

internal data class AndroidSecurityLogTicket(val walletId: ByteArray, val session: String)

/**
 * Observes successful native channel outcomes and records only the fixed
 * activity policy in [SecurityLogSource]. It never delays or changes the
 * observed operation's result.
 */
internal class AndroidWalletSecurityLogObserver(activity: MainActivity) {
    private val activity = WeakReference(activity)
    private val log = WalletSecurityLog.forApp(activity)

    fun wrap(call: MethodCall, original: MethodChannel.Result): MethodChannel.Result {
        if (call.method !in SecurityLogSource.methods) return original
        val owner = activity.get() ?: return original
        val initial = owner.captureSecurityLogTicket()
        val before = if (initial != null && call.method in setOf(
                "vaultPresentationWrite", "vaultAvatarWrite")) {
            runCatching { WalletPresentation.read() }.getOrNull()
        } else null
        val args = call.arguments as? Map<*, *>
        val metadataChanged = when (call.method) {
            "vaultPresentationWrite" -> before != null && ((before.name ?: "") != args?.get("name") ||
                (args?.containsKey("avatar") == true && before.avatarId != args["avatar"]))
            "vaultAvatarWrite" -> before != null && before.avatarId != args?.get("avatar")
            else -> true
        }
        val previous = owner.securityLogExperimentalSetting(call.method)
        val previousDelay = if (initial != null && call.method == "autoLockSet") {
            owner.securityLogAutoLockDelay()
        } else null
        // The review this call approves; a successful finish has already released it.
        val publicKeys = owner.securityLogReviewsPublicKeys()
        val delivered = AtomicBoolean()
        return object : MethodChannel.Result {
            override fun success(value: Any?) {
                if (delivered.compareAndSet(false, true)) {
                    val currentOwner = activity.get()
                    val kind = SecurityLogSource.event(
                        call.method, call.arguments, value, previous, metadataChanged,
                        eligibleAtStart = initial != null,
                        previousDelaySeconds = previousDelay,
                        publicKeys = publicKeys,
                    )
                    val current = if (kind == null || currentOwner == null) null
                    else if (call.method == "finishSharedSpend") {
                        initial?.let { AndroidSecurityLogTicket(it.walletId.copyOf(), it.session) }
                    } else {
                        SecurityLogSource.completionSession(call.method, initial?.session, value)
                            ?.let { currentOwner.captureSecurityLogTicket(it) }
                    }
                    if (kind != null && current != null &&
                        initial?.walletId?.contentEquals(current.walletId) == true) {
                        log.record(current.walletId, kind, current.session) {
                            activity.get()?.securityLogWorkerCurrent(current) == true
                        }
                    }
                    initial?.walletId?.fill(0)
                }
                original.success(value)
            }

            override fun error(code: String, message: String?, details: Any?) {
                delivered.set(true)
                initial?.walletId?.fill(0)
                original.error(code, message, details)
            }

            override fun notImplemented() {
                delivered.set(true)
                initial?.walletId?.fill(0)
                original.notImplemented()
            }
        }
    }

    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        if (call.method !in setOf("securityLogRead", "securityLogRecordSignal")) return false
        val request = SecurityLogSource.request(
            call.arguments, call.method == "securityLogRecordSignal")
        if (request == null) {
            result.error("invalid_argument", "Invalid local event request.", null)
            return true
        }
        val owner = activity.get()
        val ticket = owner?.captureSecurityLogTicket(request.first)
        if (ticket == null) {
            result.error("vault_unavailable", "Local events are unavailable now.", null)
            return true
        }
        val kind = request.second
        if (kind != null) {
            log.record(ticket.walletId, kind, ticket.session) {
                activity.get()?.securityLogWorkerCurrent(ticket) == true
            }
            result.success(null)
        } else {
            log.readAsync(ticket.walletId, ticket.session, {
                activity.get()?.securityLogWorkerCurrent(ticket) == true
            }) { events ->
                val owner = activity.get()
                if (owner == null || !owner.postSecurityLogDelivery {
                    try {
                        if (!owner.securityLogTicketIsCurrent(ticket)) {
                            result.error("vault_cancelled", "Local events are unavailable now.", null)
                        } else events.fold(
                            { values -> result.success(mapOf(
                                "version" to 1,
                                "session" to ticket.session,
                                "events" to values.map(SecurityLogEvent::channelValue),
                            )) },
                            { result.error("vault_unavailable", "Local events could not be read.", null) },
                        )
                    } finally {
                        ticket.walletId.fill(0)
                    }
                }) ticket.walletId.fill(0)
            }
        }
        return true
    }
}
