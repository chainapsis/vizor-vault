package com.keplr.vizor.vault

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.provider.Settings
import io.flutter.plugin.common.MethodChannel
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [30, 35])
class ApplicationSettingsLauncherTest {
    @Test fun opensOnlyTheCurrentPackageAndCompletesWithNull() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        val activity = controller.get()
        try {
            val result = Reply()
            openApplicationSettings(activity, mapOf("version" to 1), result)
            val intent = shadowOf(activity).nextStartedActivity
            assertNotNull(intent)
            assertEquals(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, intent.action)
            assertEquals("package:${activity.packageName}", intent.dataString)
            assertNull(intent.extras)
            assertNull(shadowOf(activity).nextStartedActivity)
            assertEquals(1, result.successes)
            assertNull(result.value)
            assertNull(result.code)
        } finally { controller.pause().stop().destroy() }
    }

    @Test fun malformedArgumentsNeverLaunchAnyActivity() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        val activity = controller.get()
        try {
            for (arguments in listOf(null, emptyMap<String, Any>(), 1,
                mapOf("version" to true), mapOf("version" to 1L), mapOf("version" to 1.0),
                mapOf("version" to 2), mapOf("version" to 1, "url" to "https://example.com"),
                mapOf("version" to 1, "package" to activity.packageName))) {
                val result = Reply()
                openApplicationSettings(activity, arguments, result)
                assertEquals("invalid_argument", result.code)
                assertEquals(0, result.successes)
                assertNull(result.details)
                assertNull(shadowOf(activity).nextStartedActivity)
            }
        } finally { controller.pause().stop().destroy() }
    }

    @Test fun unavailableSettingsReturnsOnlyTheFixedLocalFailure() {
        val controller = Robolectric.buildActivity(UnavailableSettingsActivity::class.java).setup()
        try {
            val result = Reply()
            openApplicationSettings(controller.get(), mapOf("version" to 1), result)
            assertEquals("application_settings_unavailable", result.code)
            assertEquals("App settings could not be opened.", result.message)
            assertNull(result.details)
            assertEquals(0, result.successes)
        } finally { controller.pause().stop().destroy() }
    }

    class UnavailableSettingsActivity : Activity() {
        override fun startActivity(intent: Intent) {
            throw ActivityNotFoundException("Synthetic platform exception must not escape")
        }
    }

    private class Reply : MethodChannel.Result {
        var successes = 0
        var value: Any? = null
        var code: String? = null
        var message: String? = null
        var details: Any? = null
        override fun success(result: Any?) { successes++; value = result }
        override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
            code = errorCode; message = errorMessage; details = errorDetails
        }
        override fun notImplemented() { fail("Launcher must handle its closed contract") }
    }
}
