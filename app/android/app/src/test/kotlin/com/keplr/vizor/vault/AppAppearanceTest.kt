package com.keplr.vizor.vault

import android.app.Activity
import android.content.Context
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.view.WindowManager
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Window and cover appearance without an engine, JNI, auth or device. */
@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [31, 35])
class AppAppearanceTest {
    @Test fun existingPrivacyCoverRepaintsWithTheAppPreference() = withActivity { activity ->
        val cover = nativeVizorPrivacyCover(activity)
        try {
            for (theme in listOf(AppTheme.DARK, AppTheme.LIGHT)) {
                AppAppearance.apply(activity, theme)
                refreshNativeAppearanceTree(cover)
                assertEquals(Color.parseColor(if (theme == AppTheme.DARK) "#1B1F1F" else "#F7F7F7"),
                    (cover.background as ColorDrawable).color)
                assertTrue(cover.isClickable)
                assertEquals(android.view.View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS,
                    cover.importantForAccessibility)
            }
        } finally { AppAppearance.apply(activity, AppTheme.SYSTEM) }
    }

    @Suppress("DEPRECATION")
    @Test fun confirmedSnapshotControlsAppearanceOnWindowCreation() = withActivity { activity ->
        try {
            for (case in listOf(
                AppearanceCase("dark", Configuration.UI_MODE_NIGHT_NO, true, "#1B1F1F"),
                AppearanceCase("light", Configuration.UI_MODE_NIGHT_YES, false, "#F7F7F7"),
            )) {
                AppAppearance.apply(activity, requireNotNull(AppTheme.parse(case.saved)))
                val configuration = Configuration(activity.resources.configuration).apply {
                    uiMode = (uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or case.night
                }
                activity.resources.updateConfiguration(configuration, activity.resources.displayMetrics)
                assertEquals(case.expectedDark, AppAppearance.isDark(activity))
                AppAppearance.applyWindowBackground(activity)
                assertEquals(Color.parseColor(case.color),
                    (activity.window.decorView.background as ColorDrawable).color)
            }
        } finally {
            AppAppearance.apply(activity, AppTheme.SYSTEM)
        }
    }

    private fun withActivity(block: (Activity) -> Unit) {
        val owner = Robolectric.buildActivity(Activity::class.java).setup()
        try { block(owner.get()) } finally { owner.pause().stop().destroy() }
    }

    @Suppress("DEPRECATION")
    @Test fun staleSavedThemeCannotOverrideCurrentSystemAppearance() = withActivity { activity ->
        val preferences = activity.getSharedPreferences("vault_ui", Context.MODE_PRIVATE)
        for (case in listOf(
            AppearanceCase("dark", Configuration.UI_MODE_NIGHT_NO, false, "#F7F7F7"),
            AppearanceCase("light", Configuration.UI_MODE_NIGHT_YES, true, "#1B1F1F"),
        )) {
            assertTrue(preferences.edit().putString("vault_ui_theme", case.saved).commit())
            val configuration = Configuration(activity.resources.configuration).apply {
                uiMode = (uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or case.night
            }
            activity.resources.updateConfiguration(configuration, activity.resources.displayMetrics)

            assertEquals(case.expectedDark, AppAppearance.isDark(activity))
            assertSame(activity, AppAppearance.themedContext(activity))
            AppAppearance.applyWindowBackground(activity)
            assertEquals(Color.parseColor(case.color),
                (activity.window.decorView.background as ColorDrawable).color)
            assertEquals(case.saved, preferences.getString("vault_ui_theme", null))
        }
    }

    @Suppress("DEPRECATION")
    @Test fun systemChangesUpdateTheBackgroundAndPreserveSecureWindow() = withActivity { activity ->
        activity.window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        for (case in listOf(
            AppearanceCase("", Configuration.UI_MODE_NIGHT_NO, false, "#F7F7F7"),
            AppearanceCase("", Configuration.UI_MODE_NIGHT_YES, true, "#1B1F1F"),
        )) {
            val configuration = Configuration(activity.resources.configuration).apply {
                uiMode = (uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or case.night
            }
            activity.resources.updateConfiguration(configuration, activity.resources.displayMetrics)
            AppAppearance.applyWindowBackground(activity)

            assertEquals(case.expectedDark, AppAppearance.isDark(activity))
            assertEquals(Color.parseColor(case.color),
                (activity.window.decorView.background as ColorDrawable).color)
            assertFalse(activity.isDestroyed)
            assertTrue(activity.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE != 0)
        }
    }

    private data class AppearanceCase(
        val saved: String,
        val night: Int,
        val expectedDark: Boolean,
        val color: String,
    )
}
