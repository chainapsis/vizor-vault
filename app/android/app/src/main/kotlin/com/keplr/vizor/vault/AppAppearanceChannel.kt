package com.keplr.vizor.vault

import android.app.Activity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference

/** Only a nonsecret theme enum crosses this channel; no wallet/session authority. */
internal class AppAppearanceChannel(
    activity: Activity,
    messenger: BinaryMessenger,
    private val changed: () -> Unit,
) : MethodChannel.MethodCallHandler {
    private val owner = WeakReference(activity)
    private val channel = MethodChannel(messenger, "com.keplr.vizor.vault/app_appearance")
    private var disposed = false

    init { channel.setMethodCallHandler(this) }

    fun dispose() {
        disposed = true
        channel.setMethodCallHandler(null)
        owner.clear()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "appAppearanceRead" && call.method != "appAppearanceWrite") {
            result.notImplemented(); return
        }
        val write = call.method == "appAppearanceWrite"
        val args = call.arguments as? Map<*, *>
        val theme = AppTheme.parse(args?.get("theme"))
        if (args == null || args.keys != (if (write) setOf("version", "theme") else setOf("version")) ||
            args["version"] !is Int || args["version"] != 1 || (write && theme == null)) {
            result.error("invalid_argument", "Invalid theme request.", null); return
        }
        val activity = owner.get()
        if (disposed || activity == null || activity.isDestroyed || activity.isFinishing) {
            result.error("app_appearance_unavailable", "Theme is unavailable.", null); return
        }
        try {
            val observed = if (write) AppThemePreferences.write(activity, theme!!).also { changed() }
                else AppThemePreferences.read(activity)
            result.success(mapOf("version" to 1, "theme" to observed.wire))
        } catch (_: Exception) {
            result.error("app_appearance_unavailable", "Theme is unavailable.", null)
        }
    }
}
