package com.keplr.vizor.vault

import android.app.Activity
import android.app.Instrumentation
import android.os.Bundle

/** Runs [S6cSettingsE2eCases] against the real Rust library on an Android runtime. */
class S6cSettingsInstrumentation : Instrumentation() {
    override fun onCreate(arguments: Bundle?) {
        super.onCreate(arguments)
        start()
    }

    override fun onStart() {
        val result = Bundle()
        try {
            val checks = mapOf(
                "s9RemovalPromptMapping" to S6cSettingsE2eCases.verifyRemovalPromptMapping(),
                "appearanceTicket" to S6cSettingsE2eCases.verifyAppearanceTicket(),
                "retirementResultMapping" to S6cSettingsE2eCases.verifyRetirementResultMapping(),
            )
            checks.forEach { (name, passed) -> result.putBoolean(name, passed) }
            val failed = checks.filterValues { !it }.keys
            if (failed.isNotEmpty()) {
                result.putString("error", "Failed checks: ${failed.joinToString(",")}")
                finish(Activity.RESULT_CANCELED, result)
            } else {
                finish(Activity.RESULT_OK, result)
            }
        } catch (error: Throwable) {
            result.putString("error", "${error.javaClass.simpleName}: ${error.message}")
            finish(Activity.RESULT_CANCELED, result)
        }
    }
}
