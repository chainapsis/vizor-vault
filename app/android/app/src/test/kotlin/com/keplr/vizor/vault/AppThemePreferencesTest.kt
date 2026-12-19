package com.keplr.vizor.vault

import android.app.Activity
import android.app.UiModeManager
import android.content.Context
import android.content.ContextWrapper
import android.content.SharedPreferences
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.nio.ByteBuffer
import java.time.Duration
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [30, 31, 35])
class AppThemePreferencesTest {
    private var nextTicket = 0L
    private var activeTicket = 0L
    private var activeDeadline = 0L

    @Before fun installAppearanceFake() {
        nextTicket = 0L
        activeTicket = 0L
        activeDeadline = 0L
        appearanceTicketBackend = object : AppearanceTicketBackend {
            override fun begin(nowMs: Long): ByteArray {
                val ticket = ++nextTicket
                activeTicket = ticket
                activeDeadline = nowMs + 1_500L
                return ByteBuffer.allocate(20)
                    .putInt(VaultStatusCode.OK).putLong(ticket).putLong(activeDeadline).array()
            }
            override fun finish(ticket: Long, workStatus: Int, theme: Int, nowMs: Long): ByteArray {
                val apply = ticket == activeTicket && workStatus == AppearanceWork.OK && nowMs < activeDeadline
                if (ticket == activeTicket) activeTicket = 0L
                return ByteBuffer.allocate(16)
                    .putInt(VaultStatusCode.OK)
                    .putInt(if (apply) AppearanceOutcome.COMPLETED else AppearanceOutcome.STALE)
                    .putInt(theme)
                    .putInt(if (apply) 1 else 0)
                    .array()
            }
        }
    }

    @After fun restoreAppearanceBackend() {
        appearanceTicketBackend = RustAppearanceTicketBackend
    }
    class SlowActivity : Activity() {
        var delayed: Context? = null
        override fun getApplicationContext(): Context = delayed ?: super.getApplicationContext()
        override fun getSharedPreferences(name: String, mode: Int): SharedPreferences =
            delayed?.getSharedPreferences(name, mode) ?: super.getSharedPreferences(name, mode)
    }

    @Test fun blockedStorageAllowsLaunchPaintingAndDeadlineOnMain() {
        val owner = Robolectric.buildActivity(SlowActivity::class.java).setup()
        val activity = owner.get()
        val app = activity.applicationContext
        val stored = app.getSharedPreferences("vizor_app_appearance", Context.MODE_PRIVATE)
        stored.edit().putString("theme", "dark").commit()
        val entered = CountDownLatch(1)
        val resume = CountDownLatch(1)
        activity.delayed = object : ContextWrapper(app) {
            override fun getSharedPreferences(name: String, mode: Int): SharedPreferences {
                if (name == "vizor_app_appearance") {
                    assertNotSame(Looper.getMainLooper(), Looper.myLooper())
                    entered.countDown()
                    check(resume.await(5, TimeUnit.SECONDS))
                }
                return super.getSharedPreferences(name, mode)
            }
        }
        var changes = 0
        val channel = AppAppearanceChannel(activity, Messenger()) { changes++ }
        try {
            AppAppearance.applyWindowBackground(activity)
            val read = Result()
            channel.onMethodCall(MethodCall("appAppearanceRead", mapOf("version" to 1)), read)
            assertTrue(entered.await(5, TimeUnit.SECONDS))
            val fallback = AppAppearance.isDark(activity)
            var painted = false
            Handler(Looper.getMainLooper()).postDelayed({
                AppAppearance.applyWindowBackground(activity)
                assertEquals(fallback, AppAppearance.isDark(activity))
                painted = true
            }, 1500)
            shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(1500))
            assertTrue(painted)
            assertNull(read.value)
            val write = Result()
            channel.onMethodCall(MethodCall("appAppearanceWrite", mapOf("version" to 1, "theme" to "light")), write)
            assertEquals("dark", stored.all["theme"])
            resume.countDown()
            read.awaitReply()
            write.awaitReply()
            assertEquals("app_appearance_unavailable", read.error)
            assertEquals("light", stored.all["theme"])
            assertFalse(AppAppearance.isDark(activity))
            assertEquals(1, changes)
        } finally {
            resume.countDown()
            channel.dispose()
            activity.delayed = null
            stored.edit().clear().commit()
            AppAppearance.apply(activity, AppTheme.SYSTEM)
            owner.pause().stop().destroy()
        }
    }

    @Test fun committedWriteSurvivesLostReplyAndReadbackReconcilesTheWindow() = withActivity { activity ->
        val stored = activity.getSharedPreferences("vizor_app_appearance", Context.MODE_PRIVATE)
        var paints = 0
        val channel = AppAppearanceChannel(activity, Messenger()) { paints++ }
        try {
            val write = Result()
            channel.onMethodCall(MethodCall("appAppearanceWrite", mapOf("version" to 1, "theme" to "dark")), write)
            // Keep the main queue paused until the worker has published the change.
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
            while (stored.all["theme"] != "dark" && System.nanoTime() < deadline) Thread.yield()
            assertEquals("dark", stored.all["theme"])
            assertNull(write.value)
            val recovery = Result()
            channel.onMethodCall(MethodCall("appAppearanceRead", mapOf("version" to 1)), recovery)
            recovery.awaitReply()
            assertEquals("app_appearance_unavailable", write.error)
            assertEquals(mapOf("version" to 1, "theme" to "dark"), recovery.value)
            assertTrue(AppAppearance.isDark(activity))
            assertEquals(1, paints)
        } finally { channel.dispose() }
    }

    @Test fun queuedReadCannotRepaintAfterDisposal() = withActivity { activity ->
        val stored = activity.getSharedPreferences("vizor_app_appearance", Context.MODE_PRIVATE)
        stored.edit().putString("theme", "dark").commit()
        val old = AppAppearanceChannel(activity, Messenger()) { fail("Repainted a retired owner") }
        val stale = Result()
        val read = MethodCall("appAppearanceRead", mapOf("version" to 1))
        old.onMethodCall(read, stale)
        old.dispose()
        stale.awaitReply()
        assertEquals("app_appearance_unavailable", stale.error)
        var changes = 0
        val current = AppAppearanceChannel(activity, Messenger()) {
            assertSame(Looper.getMainLooper(), Looper.myLooper())
            changes++
        }
        try {
            val result = Result()
            current.onMethodCall(read, result)
            result.awaitReply()
            assertEquals(mapOf("version" to 1, "theme" to "dark"), result.value)
            assertTrue(AppAppearance.isDark(activity))
            assertEquals(1, changes)
        } finally { current.dispose() }
    }

    @Test fun malformedValuesRemainUnconfirmedUntilAnExplicitSave() = withActivity { activity ->
        val stored = activity.getSharedPreferences("vizor_app_appearance", Context.MODE_PRIVATE)
        val channel = AppAppearanceChannel(activity, Messenger()) {}
        try {
            for (bad in listOf(42, "unknown")) {
                if (bad is Int) stored.edit().putInt("theme", bad).commit()
                else stored.edit().putString("theme", bad as String).commit()
                val read = Result()
                channel.onMethodCall(MethodCall("appAppearanceRead", mapOf("version" to 1)), read)
                read.awaitReply()
                assertEquals("app_appearance_unavailable", read.error)
                AppAppearance.applyWindowBackground(activity)
                assertEquals(bad, stored.all["theme"])
                val write = Result()
                channel.onMethodCall(MethodCall("appAppearanceWrite", mapOf("version" to 1, "theme" to "dark")), write)
                write.awaitReply()
                assertEquals(mapOf("version" to 1, "theme" to "dark"), write.value)
                assertEquals("dark", stored.all["theme"])
            }
        } finally { channel.dispose() }
    }

    @Test fun failedCommitRestoresThePreviousValueBeforeAnyReadback() = withActivity { activity ->
        val stored = activity.getSharedPreferences("vizor_app_appearance", Context.MODE_PRIVATE)
        for (previous in listOf(null, "light", 42, "unknown")) {
            stored.edit().clear().apply {
                if (previous is Int) putInt("theme", previous)
                if (previous is String) putString("theme", previous)
            }.commit()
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
            when (previous) {
                null -> assertEquals(AppTheme.SYSTEM, AppThemePreferences.read(context))
                "light" -> assertEquals(AppTheme.LIGHT, AppThemePreferences.read(context))
                else -> assertThrows(IllegalStateException::class.java) { AppThemePreferences.read(context) }
            }
        }
    }

    private fun withActivity(block: (Activity) -> Unit) {
        val owner = Robolectric.buildActivity(Activity::class.java).setup()
        val preferences = owner.get().getSharedPreferences("vizor_app_appearance", Context.MODE_PRIVATE)
        try { block(owner.get()) } finally {
            preferences.edit().clear().commit()
            AppAppearance.apply(owner.get(), AppTheme.SYSTEM)
            owner.pause().stop().destroy()
        }
    }

    @Test fun keypadPreferenceIsIndependentOfThemeAndDefaultsOn() = withActivity { activity ->
        val channel = AppAppearanceChannel(activity, Messenger()) { error("No theme repaint") }
        try {
            fun invoke(method: String, args: Map<String, Any>): Result = Result().also {
                channel.onMethodCall(MethodCall(method, args), it)
                it.awaitReply()
            }
            val version = mapOf("version" to 1)
            val off = version + ("enabled" to false)
            val on = version + ("enabled" to true)
            assertEquals(on, invoke("pinShuffleRead", version).value)
            assertEquals(off, invoke("pinShuffleSetupRead", version).value)
            assertEquals("invalid_argument", invoke("pinShuffleWrite", version + ("enabled" to 1)).error)
            assertEquals(off, invoke("pinShuffleWrite", off).value)
            AppThemePreferences.write(activity, AppTheme.DARK)
            assertEquals(off, invoke("pinShuffleRead", version).value)
            assertEquals(off, invoke("pinShuffleSetupRead", version).value)
            assertEquals(on, invoke("pinShuffleSetupComplete", version).value)
            assertEquals(off, invoke("pinShuffleRead", version).value)
            assertEquals(on, invoke("pinShuffleWrite", on).value)
            assertEquals(on, invoke("pinShuffleSetupRead", version).value)
            assertEquals(AppTheme.DARK, AppThemePreferences.read(activity))
        } finally {
            channel.dispose()
        }
    }

    @Test fun persistsAllModesAndSystemClearsTheApplicationOverride() = withActivity { activity ->
        val channel = AppAppearanceChannel(activity, Messenger()) {}
        try {
            val absent = Result()
            channel.onMethodCall(MethodCall("appAppearanceRead", mapOf("version" to 1)), absent)
            absent.awaitReply()
            assertEquals(mapOf("version" to 1, "theme" to "system"), absent.value)
            for (theme in listOf(AppTheme.DARK, AppTheme.LIGHT, AppTheme.SYSTEM)) {
                val write = Result()
                val args = mapOf("version" to 1, "theme" to theme.wire)
                channel.onMethodCall(MethodCall("appAppearanceWrite", args), write)
                write.awaitReply()
                assertEquals(args, write.value)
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
        } finally { channel.dispose() }
    }

    @Test fun keyboardPreferenceIsIndependentOfThemeAndDefaultsOn() = withActivity { activity ->
        val channel = AppAppearanceChannel(activity, Messenger()) { error("No theme repaint") }
        try {
            fun invoke(method: String, args: Map<String, Any>): Result = Result().also {
                channel.onMethodCall(MethodCall(method, args), it)
                it.awaitReply()
            }
            val version = mapOf("version" to 1)
            val off = version + ("enabled" to false)
            val on = version + ("enabled" to true)
            assertEquals(on, invoke("passwordKeyboardRead", version).value)
            assertEquals("invalid_argument", invoke("passwordKeyboardWrite", version + ("enabled" to 1)).error)
            assertEquals(off, invoke("passwordKeyboardWrite", off).value)
            AppThemePreferences.write(activity, AppTheme.DARK)
            assertEquals(off, invoke("passwordKeyboardRead", version).value)
            assertEquals(on, invoke("passwordKeyboardWrite", on).value)
            assertEquals(AppTheme.DARK, AppThemePreferences.read(activity))
        } finally {
            channel.dispose()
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
            write.awaitReply()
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
        fun awaitReply() {
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
            while (value == null && error == null && System.nanoTime() < deadline) {
                shadowOf(Looper.getMainLooper()).idle()
                Thread.yield()
            }
            assertTrue("Missing channel reply", value != null || error != null)
        }
        override fun success(result: Any?) {
            assertSame(Looper.getMainLooper(), Looper.myLooper())
            value = result
        }
        override fun error(code: String, message: String?, details: Any?) { error = code }
        override fun notImplemented() { fail("Unexpected method") }
    }
}
