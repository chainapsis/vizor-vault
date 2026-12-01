package com.keplr.vizor.vault

import android.app.Activity
import android.app.KeyguardManager
import android.content.Context
import android.content.Intent
import android.location.LocationManager
import android.provider.Settings
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** Best-effort desired settings, not radio connections or an air-gap claim. */
internal object ConnectionSettings {
    fun read(getInt: (String) -> Int, locationEnabled: () -> Boolean): Map<String, Any> {
        fun value(key: String): Int? = try { getInt(key) } catch (_: Exception) { null }
        fun toggle(raw: Int?): String = when (raw) { 0 -> "off"; 1 -> "on"; else -> "unknown" }
        val locationServices = try { if (locationEnabled()) "on" else "off" } catch (_: Exception) { "unknown" }
        return mapOf(
            "version" to 2,
            "support" to "observed",
            "airplaneMode" to toggle(value(Settings.Global.AIRPLANE_MODE_ON)),
            "wifi" to when (value(Settings.Global.WIFI_ON)) {
                0, 3 -> "off"
                1, 2 -> "on"
                else -> "unknown"
            },
            "bluetooth" to toggle(value(Settings.Global.BLUETOOTH_ON)),
            "locationServices" to locationServices,
            // Third-party apps receive 0 even when ADB may be enabled.
            "usbDebugging" to if (value(Settings.Global.ADB_ENABLED) == 1) "on" else "unknown",
        )
    }

    fun handle(activity: Activity, call: MethodCall, result: MethodChannel.Result): Boolean {
        if (call.method !in setOf("readConnectionSettings", "openConnectionSettings", "readScreenLockAdvice")) return false
        val request = call.arguments as? Map<*, *>
        val opening = call.method == "openConnectionSettings"
        val reading = call.method == "readConnectionSettings"
        val target = if (opening) request?.get("target") as? String else null
        val actions = if (opening) actions(target) else null
        val keys = if (opening) setOf("version", "target") else setOf("version")
        val version = if (reading) 2 else 1
        if (request?.keys != keys || request["version"] !is Int || request["version"] != version ||
            (opening && actions == null)) {
            result.error("invalid_argument", "Invalid connection settings request.", null)
            return true
        }
        if (call.method == "readScreenLockAdvice") {
            result.success(screenLockAdvice {
                (activity.getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager).isDeviceSecure
            })
        } else if (call.method == "readConnectionSettings") {
            result.success(read(
                getInt = { key -> Settings.Global.getInt(activity.contentResolver, key) },
                locationEnabled = {
                    (activity.getSystemService(Context.LOCATION_SERVICE) as LocationManager).isLocationEnabled
                },
            ))
        } else if (open(activity, actions!!)) {
            result.success(null)
        } else {
            result.error("connection_settings_unavailable", "Connection settings could not be opened.", null)
        }
        return true
    }

    // Permission-free configuration only; this never requests credential UI.
    internal fun screenLockAdvice(read: () -> Boolean): Map<String, Any> = mapOf(
        "version" to 1,
        "state" to try { if (read()) "set" else "notSet" } catch (_: Exception) { "unknown" },
    )

    internal fun actions(target: String?): List<String>? {
        val first = when (target) {
            "connections" -> emptyList()
            "airplane" -> listOf(Settings.ACTION_AIRPLANE_MODE_SETTINGS)
            "wifi" -> listOf(Settings.Panel.ACTION_WIFI, Settings.ACTION_WIFI_SETTINGS)
            "bluetooth" -> listOf(Settings.ACTION_BLUETOOTH_SETTINGS)
            "location" -> listOf(Settings.ACTION_LOCATION_SOURCE_SETTINGS)
            "cellular" -> listOf(Settings.Panel.ACTION_INTERNET_CONNECTIVITY)
            else -> return null
        }
        return first + listOf(Settings.ACTION_WIRELESS_SETTINGS, Settings.ACTION_SETTINGS)
    }

    private fun open(activity: Activity, actions: List<String>): Boolean {
        for (action in actions) {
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
