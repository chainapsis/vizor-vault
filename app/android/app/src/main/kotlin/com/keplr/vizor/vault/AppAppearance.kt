package com.keplr.vizor.vault

import android.app.Activity
import android.app.UiModeManager
import android.content.Context
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.os.Build

/** Public app appearance; never opens storage custody or a native owner. */
internal object AppAppearance {
    private var snapshot = AppTheme.SYSTEM

    fun isDark(context: Context): Boolean = when (snapshot) {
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

    fun apply(context: Context, theme: AppTheme) {
        snapshot = theme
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
