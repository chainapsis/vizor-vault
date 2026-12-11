package com.keplr.vizor.vault

import android.app.Activity
import android.content.Context
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.drawable.ColorDrawable

/** Public app appearance; never opens storage custody or a native owner. */
internal object AppAppearance {
    fun isDark(context: Context): Boolean = when (AppThemePreferences.read(context)) {
        AppTheme.DARK -> true
        AppTheme.LIGHT -> false
        AppTheme.SYSTEM -> context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK ==
            Configuration.UI_MODE_NIGHT_YES
    }

    fun themedContext(base: Context): Context = base

    fun applyWindowBackground(activity: Activity) {
        activity.window.setBackgroundDrawable(ColorDrawable(Color.parseColor(
            if (isDark(activity)) "#1B1F1F" else "#F7F7F7")))
    }
}
