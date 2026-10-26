package com.chainapsis.seal

import android.app.Activity
import android.content.Intent
import android.provider.Settings
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** Best-effort desired settings, not radio connections or an air-gap claim. */
internal object ConnectionSettings {
    fun read(getInt: (String) -> Int): Map<String, Any> {
        fun value(key: String): Int? = try { getInt(key) } catch (_: Exception) { null }
        fun toggle(raw: Int?): String = when (raw) { 0 -> "off"; 1 -> "on"; else -> "unknown" }
        return mapOf(
            "version" to 1,
            "support" to "observed",
            "airplaneMode" to toggle(value(Settings.Global.AIRPLANE_MODE_ON)),
            "wifi" to when (value(Settings.Global.WIFI_ON)) {
                0, 3 -> "off"
                1, 2 -> "on"
                else -> "unknown"
            },
            "bluetooth" to toggle(value(Settings.Global.BLUETOOTH_ON)),
            // Third-party apps receive 0 even when ADB may be enabled.
            "usbDebugging" to if (value(Settings.Global.ADB_ENABLED) == 1) "on" else "unknown",
        )
    }

    fun handle(activity: Activity, call: MethodCall, result: MethodChannel.Result): Boolean {
        if (call.method !in setOf("readConnectionSettings", "openConnectionSettings")) return false
        val request = call.arguments as? Map<*, *>
        if (request?.keys != setOf("version") || request["version"] !is Int || request["version"] != 1) {
            result.error("invalid_argument", "Invalid connection settings request.", null)
            return true
        }
        if (call.method == "readConnectionSettings") {
            result.success(read { key -> Settings.Global.getInt(activity.contentResolver, key) })
        } else if (open(activity)) {
            result.success(null)
        } else {
            result.error("connection_settings_unavailable", "Connection settings could not be opened.", null)
        }
        return true
    }

    private fun open(activity: Activity): Boolean {
        for (action in listOf(Settings.ACTION_WIRELESS_SETTINGS, Settings.ACTION_SETTINGS)) {
            val intent = Intent(action)
            try {
                if (intent.resolveActivity(activity.packageManager) == null) continue
                activity.startActivity(intent)
                return true
            } catch (_: Exception) {
                // Only the next resolved public Settings action may be tried.
            }
        }
        return false
    }
}
