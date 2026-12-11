package com.keplr.vizor.vault

import android.app.Activity
import android.app.UiModeManager
import android.content.Context
import android.content.ContextWrapper
import android.content.SharedPreferences
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.nio.ByteBuffer
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [30, 31, 35])
class AppThemePreferencesTest {
    @Test fun failedCommitRestoresThePreviousValueBeforeAnyReadback() = withActivity { activity ->
        val stored = activity.getSharedPreferences("vizor_app_appearance", Context.MODE_PRIVATE)
        for (previous in listOf(null, "light")) {
            stored.edit().clear().apply { if (previous != null) putString("theme", previous) }.commit()
            var firstCommit = true
            val failing = object : SharedPreferences by stored {
                override fun edit(): SharedPreferences.Editor {
                    val editor = stored.edit()
                    return object : SharedPreferences.Editor by editor {
                        override fun commit(): Boolean {
                            // A false result may already have mutated the in-memory map.
                            val result = editor.commit()
                            if (firstCommit) { firstCommit = false; return false }
                            return result
                        }
                        override fun putString(key: String?, value: String?): SharedPreferences.Editor {
                            editor.putString(key, value)
                            return this
                        }
                    }
                }
            }
            val context = object : ContextWrapper(activity) {
                override fun getSharedPreferences(name: String?, mode: Int): SharedPreferences = failing
            }
            assertThrows(IllegalStateException::class.java) { AppThemePreferences.write(context, AppTheme.DARK) }
            assertEquals(previous, stored.all["theme"])
            assertEquals(if (previous == null) AppTheme.SYSTEM else AppTheme.LIGHT, AppThemePreferences.read(context))
        }
    }

    private fun withActivity(block: (Activity) -> Unit) {
        val owner = Robolectric.buildActivity(Activity::class.java).setup()
        val preferences = owner.get().getSharedPreferences("vizor_app_appearance", Context.MODE_PRIVATE)
        try { block(owner.get()) } finally {
            preferences.edit().clear().commit()
            owner.pause().stop().destroy()
        }
    }

    @Test fun persistsAllModesAndSystemClearsTheApplicationOverride() = withActivity { activity ->
        assertEquals(AppTheme.SYSTEM, AppThemePreferences.read(activity))
        for (theme in listOf(AppTheme.DARK, AppTheme.LIGHT, AppTheme.SYSTEM)) {
            assertEquals(theme, AppThemePreferences.write(activity, theme))
            assertEquals(theme, AppThemePreferences.read(activity.applicationContext))
            if (android.os.Build.VERSION.SDK_INT >= 31) {
                assertEquals(when (theme) {
                    AppTheme.DARK -> UiModeManager.MODE_NIGHT_YES
                    AppTheme.LIGHT -> UiModeManager.MODE_NIGHT_NO
                    AppTheme.SYSTEM -> UiModeManager.MODE_NIGHT_AUTO
                }, shadowOf(activity.getSystemService(UiModeManager::class.java)).applicationNightMode)
            }
            assertFalse(activity.isDestroyed)
        }
    }

    @Test fun publicChannelRejectsExpandedAndMalformedRequestsAndRetiresItsOwner() = withActivity { activity ->
        var changes = 0
        val channel = AppAppearanceChannel(activity, Messenger()) { changes++ }
        try {
            for (args in listOf(null, mapOf("version" to true), mapOf("version" to 1.0),
                mapOf("version" to 1, "theme" to "Dark"),
                mapOf("version" to 1, "theme" to "dark", "session" to "extra"))) {
                val result = Result()
                channel.onMethodCall(MethodCall("appAppearanceWrite", args), result)
                assertEquals("invalid_argument", result.error)
                assertEquals(AppTheme.SYSTEM, AppThemePreferences.read(activity))
            }
            val write = Result()
            channel.onMethodCall(MethodCall("appAppearanceWrite", mapOf("version" to 1, "theme" to "dark")), write)
            assertEquals(mapOf("version" to 1, "theme" to "dark"), write.value)
            assertEquals(1, changes)
            channel.dispose()
            val stale = Result()
            channel.onMethodCall(MethodCall("appAppearanceWrite", mapOf("version" to 1, "theme" to "light")), stale)
            assertEquals("app_appearance_unavailable", stale.error)
            assertEquals(AppTheme.DARK, AppThemePreferences.read(activity))
            assertEquals(1, changes)
        } finally { channel.dispose() }
    }

    private class Messenger : BinaryMessenger {
        override fun send(channel: String, message: ByteBuffer?) = Unit
        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) = Unit
        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) = Unit
    }
    private class Result : MethodChannel.Result {
        var value: Any? = null
        var error: String? = null
        override fun success(result: Any?) { value = result }
        override fun error(code: String, message: String?, details: Any?) { error = code }
        override fun notImplemented() { fail("Unexpected method") }
    }
}
