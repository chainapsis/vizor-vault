package com.keplr.vizor.vault

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Thin relay from native completion hooks and Flutter's two security-log channel
 * methods to Rust's security log owner. Never delays or alters the observed result.
 */
internal class AndroidWalletSecurityLogObserver(activity: MainActivity) {
    private val activity = WeakReference(activity)
    private val log = WalletSecurityLog.forApp(activity)

    private fun event(kind: Int, facts: Int, arg: Long, localDay: Int): LifecycleResult {
        val result = runCatching {
            LifecycleResult.decode(NativeBridge.securityEvent(kind, facts, arg, localDay))
        }.getOrDefault(LifecycleResult(status = VaultStatusCode.UNAVAILABLE))
        if (result.status == VaultStatusCode.OK && (result.flags and SecurityFlag.LOG_FLUSH) != 0) {
            log.scheduleFlush()
        }
        return result
    }

    private fun signal(source: Int, session: ByteArray, localDay: Int, facts: Int): LifecycleResult {
        val result = runCatching {
            LifecycleResult.decode(NativeBridge.securitySignal(source, session, localDay, facts))
        }.getOrDefault(LifecycleResult(status = VaultStatusCode.UNAVAILABLE))
        if (result.status == VaultStatusCode.OK && (result.flags and SecurityFlag.LOG_FLUSH) != 0) {
            log.scheduleFlush()
        }
        return result
    }

    fun beginPhraseView(): Long =
        event(SecurityEvent.BEGIN, activity.get()?.securityLogFacts() ?: 0, SecuritySource.PHRASE_PUBLISHED.toLong(), 0).ticket

    fun endPhraseView(ticket: Long) {
        if (ticket == 0L) return
        event(SecurityEvent.END, activity.get()?.securityLogFacts() ?: 0, ticket, WalletSecurityLog.localEpochDayInt())
    }

    fun cancelPhraseView(ticket: Long) {
        if (ticket == 0L) return
        event(SecurityEvent.CANCEL, 0, ticket, 0)
    }

    fun recordCompletedSetup(mode: AndroidRecoverySession.Mode) {
        val source = if (mode == AndroidRecoverySession.Mode.CREATE) {
            SecuritySource.SETUP_CREATED
        } else {
            SecuritySource.SETUP_RESTORED
        }
        event(SecurityEvent.RECORD, activity.get()?.securityLogFacts() ?: 0, source.toLong(), WalletSecurityLog.localEpochDayInt())
    }

    fun flushPending() {
        event(SecurityEvent.FLUSH_PENDING, activity.get()?.securityLogFacts() ?: 0, 0, WalletSecurityLog.localEpochDayInt())
    }

    fun wrap(call: MethodCall, original: MethodChannel.Result): MethodChannel.Result {
        val source = observedSources[call.method] ?: return original
        val owner = activity.get() ?: return original
        val ticket = event(SecurityEvent.BEGIN, owner.securityLogFacts(), source.toLong(), 0).ticket
        val delivered = AtomicBoolean()
        fun finish(matched: Boolean) {
            if (!delivered.compareAndSet(false, true) || ticket == 0L) return
            val currentOwner = activity.get()
            if (matched && currentOwner != null) {
                event(SecurityEvent.END, currentOwner.securityLogFacts(), ticket, WalletSecurityLog.localEpochDayInt())
            } else {
                event(SecurityEvent.CANCEL, 0, ticket, 0)
            }
        }
        return object : MethodChannel.Result {
            override fun success(value: Any?) {
                finish(matchesCompletion(call.method, value))
                original.success(value)
            }

            override fun error(code: String, message: String?, details: Any?) {
                finish(false)
                original.error(code, message, details)
            }

            override fun notImplemented() {
                finish(false)
                original.notImplemented()
            }
        }
    }

    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        if (call.method != "securityLogRead" && call.method != "securityLogRecordSignal") return false
        val isSignal = call.method == "securityLogRecordSignal"
        val request = SecurityLogSource.request(call.arguments, isSignal)
        if (request == null) {
            result.error("invalid_argument", "Invalid local event request.", null)
            return true
        }
        val owner = activity.get()
        if (owner == null) {
            result.error("vault_unavailable", "Local events are unavailable now.", null)
            return true
        }
        val facts = owner.securityLogFacts()
        val sessionBytes = WalletSecurityLog.sessionBytes(request.first)
        val kind = request.second
        if (kind != null) {
            val source = if (kind == SecurityEventKind.NETWORK) {
                SecuritySource.NETWORK
            } else {
                SecuritySource.IGNORED
            }
            val answer = try {
                signal(source, sessionBytes, WalletSecurityLog.localEpochDayInt(), facts)
            } finally {
                sessionBytes.fill(0)
            }
            if (answer.status == VaultStatusCode.OK) {
                result.success(null)
            } else {
                result.error("vault_unavailable", "Local events are unavailable now.", null)
            }
        } else {
            val session = request.first
            log.readAsync(sessionBytes, facts) { events ->
                sessionBytes.fill(0)
                val target = activity.get()
                if (target == null) return@readAsync
                target.postSecurityLogDelivery {
                    if (!target.securityLogCanDeliver()) {
                        result.error("vault_cancelled", "Local events are unavailable now.", null)
                    } else {
                        events.fold(
                            { values ->
                                result.success(mapOf(
                                    "version" to 1,
                                    "session" to session,
                                    "events" to values.map(SecurityLogEvent::channelValue),
                                ))
                            },
                            { error ->
                                val cancelled = (error as? VaultFailure)?.code == VaultFailureCode.CANCELLED
                                result.error(
                                    if (cancelled) "vault_cancelled" else "vault_unavailable",
                                    if (cancelled) "Local events are unavailable now."
                                    else "Local events could not be read.",
                                    null,
                                )
                            },
                        )
                    }
                }
            }
        }
        return true
    }

    private companion object {
        val observedSources = mapOf(
            "finishSharedSpend" to SecuritySource.ROUND_RESPONSE,
            "launchVaultPasscodeChange" to SecuritySource.PASSCODE_CHANGED,
            "configureVaultBiometrics" to SecuritySource.BIOMETRICS_CONFIGURED,
            "configureVaultSigningSettings" to SecuritySource.SIGNING_SETTINGS_CONFIGURED,
        )

        fun matchesCompletion(method: String, value: Any?): Boolean {
            val map = value as? Map<*, *> ?: return false
            return when (method) {
                "finishSharedSpend" -> map["phase"] == "response"
                "launchVaultPasscodeChange" -> map["status"] == "changed"
                "configureVaultBiometrics", "configureVaultSigningSettings" -> map["status"] == "configured"
                else -> false
            }
        }
    }
}
