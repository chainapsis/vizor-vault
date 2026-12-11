package com.keplr.vizor.vault

import android.app.UiModeManager
import android.content.Context
import android.os.Build

internal enum class AppTheme(val wire: String) {
    SYSTEM("system"), LIGHT("light"), DARK("dark");

    companion object {
        fun parse(value: Any?): AppTheme? = entries.firstOrNull { it.wire == value }
    }
}

/** Public installation preference, independent of vault custody and selection. */
internal object AppThemePreferences {
    private fun preferences(context: Context) =
        context.getSharedPreferences("vizor_app_appearance", Context.MODE_PRIVATE)

    fun read(context: Context): AppTheme =
        AppTheme.parse(preferences(context).all["theme"]) ?: AppTheme.SYSTEM

    fun write(context: Context, theme: AppTheme): AppTheme {
        val stored = preferences(context)
        val previous = stored.getString("theme", null)
        if (!stored.edit().putString("theme", theme.wire).commit()) {
            // commit() publishes to memory before disk and can then report a
            // failure. Restore that map before Dart's readback or cover paint.
            val rollback = stored.edit()
            if (previous == null) rollback.remove("theme") else rollback.putString("theme", previous)
            rollback.commit()
            throw IllegalStateException("Theme persistence failed")
        }
        return read(context).also { applyFrameworkMode(context, it) }
    }

    fun applyFrameworkMode(context: Context, theme: AppTheme = read(context)) {
        if (Build.VERSION.SDK_INT >= 31) {
            // Application-local AUTO clears the override (UI_MODE_NIGHT_UNDEFINED).
            // This is not the global setNightMode(AUTO) time/location policy.
            context.getSystemService(UiModeManager::class.java).setApplicationNightMode(
                when (theme) {
                    AppTheme.SYSTEM -> UiModeManager.MODE_NIGHT_AUTO
                    AppTheme.LIGHT -> UiModeManager.MODE_NIGHT_NO
                    AppTheme.DARK -> UiModeManager.MODE_NIGHT_YES
                },
            )
        }
    }
}
