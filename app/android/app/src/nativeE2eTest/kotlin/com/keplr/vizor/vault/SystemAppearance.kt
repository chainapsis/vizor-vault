package com.keplr.vizor.vault

import android.app.Instrumentation
import android.content.Context
import android.content.res.Configuration
import android.os.ParcelFileDescriptor
import android.os.SystemClock

/** Changes the excluded capture device's real OS appearance before observing app UI. */
internal enum class SystemAppearance(val wire: String, val dark: Boolean) {
    LIGHT("light", false),
    DARK("dark", true);

    fun apply(actor: Instrumentation, context: Context = actor.targetContext) {
        val command = "cmd uimode night ${if (dark) "yes" else "no"}"
        ParcelFileDescriptor.AutoCloseInputStream(actor.uiAutomation.executeShellCommand(command)).use {
            it.readBytes()
        }
        val expected = if (dark) Configuration.UI_MODE_NIGHT_YES else Configuration.UI_MODE_NIGHT_NO
        val deadline = SystemClock.uptimeMillis() + 5_000
        while (context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK != expected) {
            check(SystemClock.uptimeMillis() < deadline) { "OS appearance did not change to $wire" }
            actor.waitForIdleSync()
            SystemClock.sleep(50)
        }
    }

    companion object {
        fun parse(value: String?): SystemAppearance? = entries.firstOrNull { it.wire == value }
    }
}
