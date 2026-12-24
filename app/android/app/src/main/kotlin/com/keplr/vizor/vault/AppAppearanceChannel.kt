package com.keplr.vizor.vault

import android.app.Activity
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference
import java.util.concurrent.Executors

/** Thin relay over Rust `vault_appearance_begin` / `vault_appearance_finish`. */
internal interface AppearanceTicketBackend {
    fun begin(nowMs: Long): ByteArray?
    fun finish(ticket: Long, workStatus: Int, theme: Int, nowMs: Long): ByteArray?
}

internal object RustAppearanceTicketBackend : AppearanceTicketBackend {
    override fun begin(nowMs: Long): ByteArray? = NativeBridge.appearanceBegin(nowMs)
    override fun finish(ticket: Long, workStatus: Int, theme: Int, nowMs: Long): ByteArray? =
        NativeBridge.appearanceFinish(ticket, workStatus, theme, nowMs)
}

internal var appearanceTicketBackend: AppearanceTicketBackend = RustAppearanceTicketBackend

/** Only public display preferences cross this channel; no wallet/session authority. */
internal class AppAppearanceChannel(
    activity: Activity,
    messenger: BinaryMessenger,
    changed: () -> Unit,
) : MethodChannel.MethodCallHandler {
    private val owner = WeakReference(activity)
    private val channel = MethodChannel(messenger, "com.keplr.vizor.vault/app_appearance")
    private var repaint: (() -> Unit)? = changed
    private val main = Handler(Looper.getMainLooper())

    private companion object {
        // Serialize across engine replacement, including failed-commit rollback.
        val storage = Executors.newSingleThreadExecutor()
        const val VAULT_KEYBOARD_DEFAULT = true
    }

    init { channel.setMethodCallHandler(this) }

    private fun vaultKeyboard(call: MethodCall, result: MethodChannel.Result) {
        val write = call.method == "vaultKeyboardWrite"
        val args = call.arguments as? Map<*, *>
        val key = "vault_keyboard"
        val enabled = args?.get("enabled") as? Boolean
        if (args == null || args.keys != (if (write) setOf("version", "enabled") else setOf("version")) ||
            args["version"] != 1 || (write && enabled == null)) {
            result.error("invalid_argument", "Invalid keyboard preference.", null)
            return
        }
        val context = currentActivity()?.applicationContext ?: return unavailable(result)
        storage.execute {
            val observed = try {
                val prefs = context.getSharedPreferences("vizor_app_appearance", Activity.MODE_PRIVATE)
                val previous = prefs.getBoolean(key, VAULT_KEYBOARD_DEFAULT)
                if (enabled != null && !prefs.edit().putBoolean(key, enabled).commit()) {
                    prefs.edit().putBoolean(key, previous).commit()
                    null
                } else prefs.getBoolean(key, VAULT_KEYBOARD_DEFAULT)
            } catch (_: Exception) { null }
            main.post {
                if (currentActivity() == null || observed == null) unavailable(result)
                else result.success(mapOf("version" to 1, "enabled" to observed))
            }
        }
    }

    private fun appLanguage(call: MethodCall, result: MethodChannel.Result) {
        val write = call.method == "appLanguageWrite"
        val args = call.arguments as? Map<*, *>
        val choice = AppLanguageChoice.parse(args?.get("language"))
        if (args == null || args.keys != (if (write) setOf("version", "language") else setOf("version")) ||
            args["version"] !is Int || args["version"] != 1 || (write && choice == null)) {
            result.error("invalid_argument", "Invalid language request.", null)
            return
        }
        val context = currentActivity()?.applicationContext ?: return unavailable(result)
        storage.execute {
            val observed = try {
                if (choice != null) AppLanguagePreferences.write(context, choice)
                else AppLanguagePreferences.read(context)
            } catch (_: Exception) { null }
            main.post {
                if (currentActivity() == null || observed == null) unavailable(result)
                else result.success(mapOf("version" to 1, "language" to observed.wire))
            }
        }
    }

    fun dispose() {
        repaint = null
        channel.setMethodCallHandler(null)
        owner.clear()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method in setOf("pinShuffleRead", "pinShuffleWrite", "pinShuffleSetupRead", "pinShuffleSetupComplete")) {
            pinShuffle(call, result)
            return
        }
        if (call.method in setOf("appLanguageRead", "appLanguageWrite")) {
            appLanguage(call, result)
            return
        }
        val bootstrap = call.method == "bootstrapPublicState"
        if (!bootstrap && call.method != "appAppearanceRead" && call.method != "appAppearanceWrite") {
            if (call.method == "vaultKeyboardRead" || call.method == "vaultKeyboardWrite") {
                vaultKeyboard(call, result)
            } else result.notImplemented()
            return
        }
        val write = call.method == "appAppearanceWrite"
        val args = call.arguments as? Map<*, *>
        val theme = AppTheme.parse(args?.get("theme"))
        if (args == null || args.keys != (if (write) setOf("version", "theme") else setOf("version")) ||
            args["version"] !is Int || args["version"] != 1 || (write && theme == null)) {
            result.error("invalid_argument", "Invalid theme request.", null); return
        }
        val context = currentActivity()?.applicationContext ?: return unavailable(result)
        val begun = appearanceTicketBackend.begin(SystemClock.elapsedRealtime())
        if (begun == null || begun.size != 20) return unavailable(result)
        val b = requireNotNull(AppearanceTicketPacket.decode(begun))
        val beginStatus = b.status
        val ticket = b.ticket
        val deadline = b.deadlineMs
        if (beginStatus != VaultStatusCode.OK || ticket == 0L) return unavailable(result)
        storage.execute {
            var workStatus = AppearanceWork.FAILED
            var observed: AppTheme? = null
            try {
                if (SystemClock.elapsedRealtime() < deadline) {
                    observed = if (theme != null) AppThemePreferences.write(context, theme)
                    else AppThemePreferences.read(context)
                    workStatus = AppearanceWork.OK
                }
            } catch (_: Exception) {
                workStatus = AppearanceWork.FAILED
            }
            val preferences = mutableMapOf<String, Any>("version" to 1)
            if (bootstrap) {
                // Use the same storage queue and defaults as individual reads.
                for ((name, key, default) in listOf(
                    Triple("pinShuffle", "pin_shuffle", true),
                    Triple("setupComplete", "pin_shuffle_setup_complete", false),
                    Triple("vaultKeyboard", "vault_keyboard", VAULT_KEYBOARD_DEFAULT),
                )) {
                    try {
                        preferences[name] = context.getSharedPreferences("vizor_app_appearance", Activity.MODE_PRIVATE)
                            .getBoolean(key, default)
                    } catch (_: Exception) {
                        // An absent field is unreadable, never a confirmed setting.
                    }
                }
                try {
                    preferences["language"] = AppLanguagePreferences.read(context).wire
                } catch (_: Exception) {
                    // Absent for the same reason.
                }
            }
            val themeCode = when (observed) {
                AppTheme.LIGHT -> AppearanceTheme.LIGHT
                AppTheme.DARK -> AppearanceTheme.DARK
                else -> AppearanceTheme.SYSTEM
            }
            main.post {
                val finished = appearanceTicketBackend.finish(
                    ticket, workStatus, themeCode, SystemClock.elapsedRealtime(),
                )
                val activity = currentActivity()
                if (activity == null || finished == null || finished.size != 16) {
                    return@post unavailable(result)
                }
                val f = requireNotNull(AppearanceResultPacket.decode(finished))
                val status = f.status
                val outcome = f.outcome
                val approvedTheme = when (f.theme) {
                    AppearanceTheme.LIGHT -> AppTheme.LIGHT
                    AppearanceTheme.DARK -> AppTheme.DARK
                    else -> AppTheme.SYSTEM
                }
                val apply = f.apply
                if (status != VaultStatusCode.OK || outcome != AppearanceOutcome.COMPLETED || apply != 1) {
                    return@post unavailable(result)
                }
                try {
                    AppAppearance.apply(activity, approvedTheme)
                    repaint?.invoke()
                } catch (_: Exception) {
                    return@post unavailable(result)
                }
                preferences["theme"] = approvedTheme.wire
                result.success(preferences)
            }
        }
    }

    private fun pinShuffle(call: MethodCall, result: MethodChannel.Result) {
        val write = call.method == "pinShuffleWrite"
        val args = call.arguments as? Map<*, *>
        val marker = call.method == "pinShuffleSetupRead" || call.method == "pinShuffleSetupComplete"
        val key = if (marker) "pin_shuffle_setup_complete" else "pin_shuffle"
        val defaultValue = !marker
        val enabled = if (call.method == "pinShuffleSetupComplete") true else args?.get("enabled") as? Boolean
        if (args == null || args.keys != (if (write) setOf("version", "enabled") else setOf("version")) ||
            args["version"] != 1 || (write && enabled == null)) {
            result.error("invalid_argument", "Invalid keypad preference.", null)
            return
        }
        val context = currentActivity()?.applicationContext ?: return unavailable(result)
        storage.execute {
            val observed = try {
                val prefs = context.getSharedPreferences("vizor_app_appearance", Activity.MODE_PRIVATE)
                val previous = prefs.getBoolean(key, defaultValue)
                if (enabled != null && !prefs.edit().putBoolean(key, enabled).commit()) {
                    prefs.edit().putBoolean(key, previous).commit()
                    null
                } else prefs.getBoolean(key, defaultValue)
            } catch (_: Exception) { null }
            main.post {
                if (currentActivity() == null || observed == null) unavailable(result)
                else result.success(mapOf("version" to 1, "enabled" to observed))
            }
        }
    }

    private fun currentActivity() = owner.get()?.takeUnless { it.isDestroyed || it.isFinishing }

    private fun unavailable(result: MethodChannel.Result) =
        result.error("app_appearance_unavailable", "Theme is unavailable.", null)
}
