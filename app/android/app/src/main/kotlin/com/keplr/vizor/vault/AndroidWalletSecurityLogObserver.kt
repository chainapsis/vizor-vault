package com.keplr.vizor.vault

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference
import java.util.concurrent.atomic.AtomicBoolean

/**
 * A standard-vault ticket names its wallet. An extra-word ticket has no file; its walletId
 * holds the hidden context's 8-byte generation, which Rust checks on every command.
 */
internal data class AndroidSecurityLogTicket(val walletId: ByteArray, val session: String, val hidden: Boolean = false)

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
        val previous = if (call.method == "oneTimeAddressVerificationSet") {
            owner.securityLogOneTimeAddressVerification()
        } else null
        val previousDelay = if (initial != null && call.method == "autoLockSet") {
            owner.securityLogAutoLockDelay()
        } else null
        val delivered = AtomicBoolean()
        return object : MethodChannel.Result {
            override fun success(value: Any?) {
                if (delivered.compareAndSet(false, true)) {
                    val currentOwner = activity.get()
                    val kind = SecurityLogSource.event(
                        call.method, call.arguments, value, previous,
                        eligibleAtStart = initial != null,
                        previousDelaySeconds = previousDelay,
                    )
                    val current = if (kind == null || currentOwner == null) null
                    else if (call.method == "finishSharedSpend") {
                        initial?.let { AndroidSecurityLogTicket(it.walletId.copyOf(), it.session, it.hidden) }
                    } else {
                        SecurityLogSource.completionSession(call.method, initial?.session, value)
                            ?.let { currentOwner.captureSecurityLogTicket(it) }
                    }
                    if (kind != null && current != null && initial != null &&
                        initial.hidden == current.hidden && initial.walletId.contentEquals(current.walletId)) {
                        log.record(current, kind) {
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
        // Any log request from Flutter is a moment the standard vault's log may be reachable again.
        // Queue that write now, on this main-thread call, so a read queued next sees it.
        activity.get()?.flushClearedFailuresNow()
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
            log.record(ticket, kind) {
                activity.get()?.securityLogWorkerCurrent(ticket) == true
            }
            result.success(null)
        } else {
            log.readAsync(ticket, {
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
