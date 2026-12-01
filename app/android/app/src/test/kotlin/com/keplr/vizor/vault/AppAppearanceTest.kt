package com.keplr.vizor.vault

import android.app.Activity
import android.content.Context
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.view.WindowManager
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** App-local preference and view configuration only; no engine, JNI, auth or device. */
@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [31, 35])
class AppAppearanceTest {
    @Test fun retiredHomeImageMethodsLeaveExistingPreferencesUntouched() = withActivity { activity ->
        val preferences = activity.getSharedPreferences(AppAppearance.PREFERENCES, Context.MODE_PRIVATE)
        assertTrue(preferences.edit().putString("vault_ui_home_art", "stamp").commit())
        for ((method, arguments) in listOf(
            "vaultHomeImageRead" to mapOf("version" to 1),
            "vaultHomeImageWrite" to mapOf("version" to 1, "homeImage" to "letter"),
        )) {
            val reply = Reply()
            assertFalse(AppAppearance.handle(activity, MethodCall(method, arguments), reply))
            assertNull(reply.value)
            assertNull(reply.code)
            assertEquals("stamp", preferences.getString("vault_ui_home_art", null))
        }
        val theme = Reply()
        assertTrue(AppAppearance.handle(activity, MethodCall("appAppearanceWrite",
            mapOf("version" to 1, "theme" to "dark")), theme))
        assertEquals(mapOf("version" to 1, "theme" to "dark"), theme.value)
        assertEquals("stamp", preferences.getString("vault_ui_home_art", null))
    }

    private class Reply : MethodChannel.Result {
        var value: Any? = null
        var code: String? = null
        override fun success(result: Any?) { value = result }
        override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
            code = errorCode
            assertNull(errorDetails)
        }
        override fun notImplemented() = fail("Unexpected notImplemented")
    }

    private fun withActivity(block: (Activity) -> Unit) {
        val owner = Robolectric.buildActivity(Activity::class.java).setup()
        try { block(owner.get()) } finally { owner.pause().stop().destroy() }
    }

    @Test fun absentPreferenceIsSystemAndAllThreeModesPersistWithoutOldKeys() = withActivity { activity ->
        assertEquals(AppAppearance.Theme.SYSTEM, AppAppearance.read(activity))
        for (theme in AppAppearance.Theme.entries) {
            val reply = Reply()
            assertTrue(AppAppearance.handle(activity, MethodCall("appAppearanceWrite", mapOf("version" to 1, "theme" to theme.wire)), reply))
            assertNull(reply.code)
            assertEquals(mapOf("version" to 1, "theme" to theme.wire), reply.value)
            assertEquals(theme, AppAppearance.read(activity.applicationContext))
            val prefs = activity.getSharedPreferences(AppAppearance.PREFERENCES, Context.MODE_PRIVATE)
            assertEquals(setOf("vault_ui_theme"), prefs.all.keys)
            assertEquals(theme.wire, prefs.getString("vault_ui_theme", null))
            val observed = Reply()
            AppAppearance.handle(activity, MethodCall("appAppearanceRead", mapOf("version" to 1)), observed)
            assertEquals(reply.value, observed.value)
        }
    }

    @Test fun malformedRequestsCannotChangeThePreference() = withActivity { activity ->
        AppAppearance.write(activity, AppAppearance.Theme.DARK)
        val invalid = listOf(null, emptyMap<String, Any>(), mapOf("version" to 1L),
            mapOf("version" to true), mapOf("version" to 1.0), mapOf("version" to 2),
            mapOf("version" to 1, "theme" to "auto"), mapOf("version" to 1, "theme" to null),
            mapOf("version" to 1, "theme" to 1), mapOf("version" to 1, "theme" to "light", "network" to "mainnet"))
        for (arguments in invalid) {
            val reply = Reply()
            assertTrue(AppAppearance.handle(activity, MethodCall("appAppearanceWrite", arguments), reply))
            assertEquals("invalid_argument", reply.code)
            assertNull(reply.value)
            assertEquals(AppAppearance.Theme.DARK, AppAppearance.read(activity))
        }
        for (arguments in listOf(null, mapOf("version" to 1, "theme" to "dark"), mapOf("version" to false))) {
            val reply = Reply()
            AppAppearance.handle(activity, MethodCall("appAppearanceRead", arguments), reply)
            assertEquals("invalid_argument", reply.code)
        }
        val foreign = Reply()
        assertFalse(AppAppearance.handle(activity, MethodCall("unrelated", null), foreign))
        assertNull(foreign.value)
        assertNull(foreign.code)
    }

    @Test fun explicitModesChangeOnlyViewScopedResourcesAndKeepDensity() = withActivity { activity ->
        val original = Configuration(activity.resources.configuration)
        for ((mode, expected) in listOf(AppAppearance.Theme.DARK to Configuration.UI_MODE_NIGHT_YES,
                AppAppearance.Theme.LIGHT to Configuration.UI_MODE_NIGHT_NO)) {
            AppAppearance.write(activity, mode)
            val scoped = AppAppearance.themedContext(activity)
            assertNotSame(activity, scoped)
            assertEquals(expected, scoped.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK)
            assertEquals(original.uiMode, activity.resources.configuration.uiMode)
            assertEquals(original.densityDpi, scoped.resources.configuration.densityDpi)
            assertEquals(original.fontScale, scoped.resources.configuration.fontScale)
        }
        AppAppearance.write(activity, AppAppearance.Theme.SYSTEM)
        assertSame(activity, AppAppearance.themedContext(activity))
    }

    @Suppress("DEPRECATION")
    @Test fun systemTracksCurrentConfigurationWhenNativeSurfaceIsOpenedAgain() = withActivity { activity ->
        AppAppearance.write(activity, AppAppearance.Theme.SYSTEM)
        for ((night, expected) in listOf(Configuration.UI_MODE_NIGHT_NO to false, Configuration.UI_MODE_NIGHT_YES to true)) {
            val configuration = Configuration(activity.resources.configuration).apply {
                uiMode = (uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or night
            }
            activity.resources.updateConfiguration(configuration, activity.resources.displayMetrics)
            assertEquals(expected, AppAppearance.isDark(activity))
            assertSame(activity, AppAppearance.themedContext(activity))
            assertEquals(night, AppAppearance.themedContext(activity).resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK)
        }
    }

    @Test fun startupAndWritesUpdateOnlyTheBackgroundAndPreserveSecureWindow() = withActivity { activity ->
        activity.window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        for ((theme, color) in listOf(AppAppearance.Theme.DARK to "#1B1F1F", AppAppearance.Theme.LIGHT to "#F7F7F7")) {
            AppAppearance.write(activity, theme)
            AppAppearance.applyWindowBackground(activity)
            assertEquals(Color.parseColor(color), (activity.window.decorView.background as ColorDrawable).color)
            assertFalse(activity.isDestroyed)
            assertTrue(activity.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE != 0)
        }
    }
}
