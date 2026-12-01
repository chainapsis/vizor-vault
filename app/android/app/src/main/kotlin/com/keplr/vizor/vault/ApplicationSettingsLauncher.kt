package com.keplr.vizor.vault

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import io.flutter.plugin.common.MethodChannel

/** Opens only this application's system settings; the caller supplies no target. */
internal fun openApplicationSettings(activity: Activity, arguments: Any?, result: MethodChannel.Result) {
    val request = arguments as? Map<*, *>
    if (request?.keys != setOf("version") || request["version"] !is Int || request["version"] != 1) {
        result.error("invalid_argument", "Invalid app settings request.", null)
        return
    }
    try {
        activity.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
            Uri.fromParts("package", activity.packageName, null)))
    } catch (_: Exception) {
        result.error("application_settings_unavailable", "App settings could not be opened.", null)
        return
    }
    result.success(null)
}
