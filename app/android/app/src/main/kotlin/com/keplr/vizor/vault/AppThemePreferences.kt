package com.keplr.vizor.vault

import android.content.Context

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

    fun read(context: Context): AppTheme {
        val values = preferences(context).all
        if ("theme" !in values) return AppTheme.SYSTEM
        return AppTheme.parse(values["theme"]) ?: error("Invalid stored theme")
    }

    fun write(context: Context, theme: AppTheme): AppTheme {
        val stored = preferences(context)
        val previous = stored.all["theme"]
        if (!stored.edit().putString("theme", theme.wire).commit()) {
            // commit() publishes to memory before disk and can then report a
            // failure. Restore that map before Dart's readback or cover paint.
            val rollback = stored.edit()
            // A repair must also roll back the original type on failure.
            when (previous) {
                null -> rollback.remove("theme")
                is String -> rollback.putString("theme", previous)
                is Int -> rollback.putInt("theme", previous)
                is Long -> rollback.putLong("theme", previous)
                is Float -> rollback.putFloat("theme", previous)
                is Boolean -> rollback.putBoolean("theme", previous)
                is Set<*> -> rollback.putStringSet("theme", previous.filterIsInstance<String>().toSet())
            }
            rollback.commit()
            throw IllegalStateException("Theme persistence failed")
        }
        return read(context)
    }
}
