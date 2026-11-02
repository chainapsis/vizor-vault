package com.chainapsis.seal

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.content.SharedPreferences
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

class HomeImagePreferenceActivity : Activity() {
    var preferenceContext: Context? = null
    override fun getApplicationContext(): Context = preferenceContext ?: super.getApplicationContext()
}

/** App-local artwork preferences; no vault owner, JNI, authentication or device. */
@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [31, 35])
class HomeImageAppPreferenceTest {
    private class Reply : MethodChannel.Result {
        var value: Any? = null
        var code: String? = null
        var count = 0
        var beforeSuccess: (() -> Unit)? = null
        override fun success(result: Any?) { beforeSuccess?.invoke(); value = result; count++ }
        override fun error(errorCode: String, message: String?, details: Any?) {
            assertNull(details); code = errorCode; count++
        }
        override fun notImplemented() = fail("Unexpected method")
    }

    private fun withActivity(block: (HomeImagePreferenceActivity) -> Unit) {
        val owner = Robolectric.buildActivity(HomeImagePreferenceActivity::class.java).setup()
        try { block(owner.get()) } finally { owner.pause().stop().destroy() }
    }
    private fun preferences(context: Context) =
        context.getSharedPreferences(AppAppearance.PREFERENCES, Context.MODE_PRIVATE)
    private fun read(activity: Activity, args: Any? = mapOf("version" to 1)) = Reply().also {
        assertTrue(AppAppearance.handle(activity, MethodCall("vaultHomeImageRead", args), it))
    }
    private fun write(activity: Activity, id: String, reply: Reply = Reply()) = reply.also {
        assertTrue(AppAppearance.handle(activity, MethodCall("vaultHomeImageWrite", mapOf("version" to 1, "homeImage" to id)), it))
    }
    private fun overridePreferences(activity: HomeImagePreferenceActivity, value: SharedPreferences) {
        activity.preferenceContext = object : ContextWrapper(activity.applicationContext) {
            override fun getApplicationContext(): Context = this
            override fun getSharedPreferences(name: String, mode: Int): SharedPreferences {
                assertEquals("vault_ui", name); assertEquals(Context.MODE_PRIVATE, mode)
                return value
            }
        }
    }

    @Test fun absentAndAllSixChoicesUseExactAppOnlyRepliesAndCommitBeforeAck() = withActivity { activity ->
        val prefs = preferences(activity)
        assertEquals(mapOf("version" to 1, "homeImage" to "letter"), read(activity).value)
        assertTrue(prefs.all.isEmpty())
        AppAppearance.write(activity, AppAppearance.Theme.DARK)
        assertEquals(listOf("letter", "ronin", "dragon", "warden", "seer", "stamp"), AppAppearance.HomeImage.entries.map { it.wire })
        for (choice in AppAppearance.HomeImage.entries) {
            val result = Reply().also { reply -> reply.beforeSuccess = {
                assertEquals(choice.wire, prefs.getString("vault_ui_home_art", null))
                assertEquals(choice, AppAppearance.readHomeImage(activity.applicationContext))
            } }
            write(activity, choice.wire, result)
            assertNull(result.code); assertEquals(1, result.count)
            assertEquals(mapOf("version" to 1, "homeImage" to choice.wire), result.value)
            assertEquals(result.value, read(activity).value)
            assertEquals(setOf("vault_ui_theme", "vault_ui_home_art"), prefs.all.keys)
            assertEquals("dark", prefs.getString("vault_ui_theme", null))
        }
    }

    @Test fun artworkIsApplicationScopedAndSurvivesActivityReplacement() {
        withActivity { activity -> assertNull(write(activity, "ronin").code) }
        withActivity { activity ->
            assertEquals(mapOf("version" to 1, "homeImage" to "ronin"), read(activity).value)
            assertEquals("ronin", preferences(activity.applicationContext).getString("vault_ui_home_art", null))
        }
    }

    @Test fun malformedRequestsAndUnknownIdsCannotMutatePreferences() = withActivity { activity ->
        write(activity, "seer")
        val prefs = preferences(activity); val before = prefs.all.toMap()
        for (args in listOf(null, emptyMap<String, Any>(), mapOf("version" to 1L), mapOf("version" to true),
            mapOf("version" to 1.0), mapOf("version" to 2), mapOf("version" to 1, "network" to 0),
            mapOf("version" to 1, "homeImage" to "letter"))) {
            val reply = read(activity, args)
            assertEquals("invalid_argument", reply.code); assertNull(reply.value); assertEquals(1, reply.count)
        }
        val badValues = listOf(null, true, 1, "", "Letter", "camp", "next", "../letter", "letter\u0000", " ronin")
        val writes = badValues.map { mapOf("version" to 1, "homeImage" to it) } + listOf(
            mapOf("version" to 1L, "homeImage" to "letter"), mapOf("version" to true, "homeImage" to "letter"),
            mapOf("version" to 1, "homeImage" to "letter", "network" to 0), mapOf("version" to 1, "avatar" to "letter"),
        )
        for (args in writes) {
            val reply = Reply()
            assertTrue(AppAppearance.handle(activity, MethodCall("vaultHomeImageWrite", args), reply))
            assertEquals("invalid_argument", reply.code); assertNull(reply.value); assertEquals(1, reply.count)
        }
        assertEquals(before, prefs.all)
        val foreign = Reply()
        assertFalse(AppAppearance.handle(activity, MethodCall("vaultHomeImageReset", null), foreign))
        assertEquals(0, foreign.count)
    }

    @Test fun corruptStoredValuesFailInsteadOfSilentlyDefaulting() = withActivity { activity ->
        val prefs = preferences(activity)
        for (value in listOf<Any>("camp", "unknown", "Letter", 7, true)) {
            val editor = prefs.edit()
            when (value) {
                is String -> editor.putString("vault_ui_home_art", value)
                is Int -> editor.putInt("vault_ui_home_art", value)
                is Boolean -> editor.putBoolean("vault_ui_home_art", value)
            }
            assertTrue(editor.commit())
            val reply = read(activity)
            assertEquals("home_image_unavailable", reply.code); assertNull(reply.value); assertEquals(1, reply.count)
            assertEquals(value, prefs.all["vault_ui_home_art"])
        }
        assertNull(write(activity, "stamp").code)
        assertEquals(mapOf("version" to 1, "homeImage" to "stamp"), read(activity).value)
    }

    @Test fun failedCommitDoesNotSendSuccessEvenWhenMemoryMatches() = withActivity { activity ->
        val prefs = preferences(activity)
        overridePreferences(activity, object : SharedPreferences by prefs {
            override fun edit(): SharedPreferences.Editor {
                val editor = prefs.edit()
                return object : SharedPreferences.Editor by editor {
                    override fun putString(key: String?, value: String?): SharedPreferences.Editor {
                        editor.putString(key, value); return this
                    }
                    override fun commit(): Boolean { editor.commit(); return false }
                }
            }
        })
        val reply = write(activity, "dragon")
        assertEquals("dragon", prefs.getString("vault_ui_home_art", null))
        assertEquals("home_image_unavailable", reply.code); assertNull(reply.value); assertEquals(1, reply.count)
    }

    @Test fun successfulCommitWithDifferentReadbackDoesNotSendSuccess() = withActivity { activity ->
        val prefs = preferences(activity)
        overridePreferences(activity, object : SharedPreferences by prefs {
            override fun edit(): SharedPreferences.Editor {
                val editor = prefs.edit()
                return object : SharedPreferences.Editor by editor {
                    override fun putString(key: String?, value: String?): SharedPreferences.Editor {
                        editor.putString(key, value); return this
                    }
                    override fun commit(): Boolean {
                        editor.putString("vault_ui_home_art", "stamp"); return editor.commit()
                    }
                }
            }
        })
        val reply = write(activity, "dragon")
        assertEquals("stamp", prefs.getString("vault_ui_home_art", null))
        assertEquals("home_image_unavailable", reply.code); assertNull(reply.value); assertEquals(1, reply.count)
    }

    @Test fun homeCallsNeverApplyWindowBackgroundAndThemeCallsKeepHomeChoice() = withActivity { activity ->
        AppAppearance.write(activity, AppAppearance.Theme.DARK)
        activity.window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        val background = ColorDrawable(Color.MAGENTA)
        activity.window.setBackgroundDrawable(background)
        val flags = activity.window.attributes.flags
        val originalConfiguration = activity.resources.configuration.uiMode
        for (reply in listOf(read(activity), write(activity, "warden"), write(activity, "next"), read(activity, null))) {
            assertEquals(1, reply.count)
            assertSame(background, activity.window.decorView.background)
            assertEquals(flags, activity.window.attributes.flags)
            assertEquals(originalConfiguration, activity.resources.configuration.uiMode)
            assertEquals(AppAppearance.Theme.DARK, AppAppearance.read(activity))
        }
        val theme = Reply()
        AppAppearance.handle(activity, MethodCall("appAppearanceWrite", mapOf("version" to 1, "theme" to "light")), theme)
        assertNull(theme.code)
        assertEquals(mapOf("version" to 1, "theme" to "light"), theme.value)
        assertEquals(Color.parseColor("#F7F7F7"), (activity.window.decorView.background as ColorDrawable).color)
        assertEquals(AppAppearance.HomeImage.WARDEN, AppAppearance.readHomeImage(activity))
        assertTrue(activity.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE != 0)
    }
}
