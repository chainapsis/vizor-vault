package com.keplr.vizor.vault

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.ActivityInfo
import android.content.pm.ResolveInfo
import android.location.LocationManager
import android.provider.Settings
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** Host shadows only: no actual radio, Settings app, engine or JNI is started. */
@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [31, 36])
class ConnectionSettingsTest {
    @Test fun screenLockAdviceIsNeverAnAuthenticationOrCapabilityResult() {
        assertEquals(mapOf("version" to 1, "state" to "set"), ConnectionSettings.screenLockAdvice { true })
        assertEquals(mapOf("version" to 1, "state" to "notSet"), ConnectionSettings.screenLockAdvice { false })
        assertEquals(mapOf("version" to 1, "state" to "unknown"), ConnectionSettings.screenLockAdvice { throw SecurityException() })
    }

    @Test fun everyRadioOpensOnlyItsPublicSettingsPanelWithNoDataOrExtras() {
        val first = mapOf(
            "airplane" to Settings.ACTION_AIRPLANE_MODE_SETTINGS,
            "wifi" to Settings.Panel.ACTION_WIFI,
            "bluetooth" to Settings.ACTION_BLUETOOTH_SETTINGS,
            "location" to Settings.ACTION_LOCATION_SOURCE_SETTINGS,
            "cellular" to Settings.Panel.ACTION_INTERNET_CONNECTIVITY,
        )
        for ((target, action) in first) {
            val controller = Robolectric.buildActivity(Activity::class.java).setup()
            try {
                val activity = controller.get()
                resolve(activity, action)
                val reply = Reply()
                assertTrue(ConnectionSettings.handle(activity,
                    MethodCall("openConnectionSettings", mapOf("version" to 1, "target" to target)), reply))
                assertEquals(1, reply.successes)
                val intent = shadowOf(activity).nextStartedActivity
                assertEquals(action, intent.action)
                assertNull(intent.data)
                assertNull(intent.extras)
                assertNull(shadowOf(activity).nextStartedActivity)
            } finally { controller.pause().stop().destroy() }
        }
        for (target in listOf(null, "", "mobile", Settings.ACTION_WIFI_SETTINGS, "https://example.com")) {
            assertNull(ConnectionSettings.actions(target))
        }
        assertEquals(listOf(Settings.Panel.ACTION_WIFI, Settings.ACTION_WIFI_SETTINGS,
            Settings.ACTION_WIRELESS_SETTINGS, Settings.ACTION_SETTINGS), ConnectionSettings.actions("wifi"))
    }

    @Test fun jsonAdmissionRejectsRetiredCommandsAndRetainsOnlyExactReset() {
        val activity = Robolectric.buildActivity(MainActivity::class.java).get()
        val call = MainActivity::class.java.getDeclaredMethod("nativeCall", ByteArray::class.java)
            .apply { isAccessible = true }
        for (op in listOf("open", "scanbegin", "displayaccount", "cancel", "scanframe", "review")) {
            val result = call.invoke(activity, "{\"op\":\"$op\"}".encodeToByteArray()) as ByteArray
            assertEquals("{\"ok\":false,\"error\":\"invalid_input\"}", result.decodeToString())
        }
        for (payload in listOf("{\"op\":\"reset\",\"extra\":true}", "{\"op\":1}", "{}")) {
            val result = call.invoke(activity, payload.encodeToByteArray()) as ByteArray
            assertEquals("{\"ok\":false,\"error\":\"invalid_input\"}", result.decodeToString())
        }
        // An unstarted host has no foreground admission. Reaching that refusal
        // proves the command was admitted without starting a Flutter engine or JNI.
        for (op in listOf("reset")) {
            val result = call.invoke(activity, "{\"op\":\"$op\"}".encodeToByteArray()) as ByteArray
            assertEquals("{\"ok\":false,\"error\":\"session_inactive\"}", result.decodeToString())
        }
    }

    @Test fun everyDocumentedIntegerAndUnexpectedValueIsNormalized() {
        val expected = mapOf(
            Settings.Global.AIRPLANE_MODE_ON to mapOf(0 to "off", 1 to "on"),
            Settings.Global.WIFI_ON to mapOf(0 to "off", 1 to "on", 2 to "on", 3 to "off"),
            Settings.Global.BLUETOOTH_ON to mapOf(0 to "off", 1 to "on"),
            Settings.Global.ADB_ENABLED to mapOf(0 to "unknown", 1 to "on"),
        )
        val names = mapOf(Settings.Global.AIRPLANE_MODE_ON to "airplaneMode",
            Settings.Global.WIFI_ON to "wifi", Settings.Global.BLUETOOTH_ON to "bluetooth",
            Settings.Global.ADB_ENABLED to "usbDebugging")
        for (raw in listOf(Int.MIN_VALUE, -1, 0, 1, 2, 3, 4, Int.MAX_VALUE)) {
            val keys = mutableListOf<String>()
            val result = ConnectionSettings.read(
                getInt = { key -> keys += key; raw }, locationEnabled = { false })
            assertEquals(expected.keys.toList(), keys)
            assertEquals(setOf("version", "support", "airplaneMode", "wifi", "bluetooth",
                "locationServices", "usbDebugging"), result.keys)
            assertEquals(2, result["version"])
            assertEquals("observed", result["support"])
            assertEquals("off", result["locationServices"])
            for ((key, mapping) in expected) assertEquals(mapping[raw] ?: "unknown", result[names[key]])
        }
    }

    @Test fun deniedMissingAndOtherReadFailuresStayPerFieldUnknown() {
        for (failure in listOf(SecurityException("synthetic secret detail"),
            Settings.SettingNotFoundException("missing"), IllegalArgumentException("OEM failure"))) {
            val readKeys = mutableListOf<String>()
            val result = ConnectionSettings.read(
                getInt = { key ->
                    readKeys += key
                    if (key == Settings.Global.WIFI_ON) throw failure
                    if (key == Settings.Global.AIRPLANE_MODE_ON) 1 else 0
                },
                locationEnabled = { true },
            )
            assertEquals(4, readKeys.size)
            assertEquals("on", result["airplaneMode"])
            assertEquals("unknown", result["wifi"])
            assertEquals("off", result["bluetooth"])
            assertEquals("on", result["locationServices"])
            assertEquals("unknown", result["usbDebugging"])
            assertFalse(result.toString().contains("synthetic"))
        }
    }

    @Test fun channelReadsMissingNonIntegerAndPartialValuesWithoutDefaults() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        val activity = controller.get()
        try {
            activity.applicationInfo.targetSdkVersion = 36
            val resolver = activity.contentResolver
            Settings.Global.putString(resolver, Settings.Global.AIRPLANE_MODE_ON, "1")
            Settings.Global.putString(resolver, Settings.Global.WIFI_ON, "not an integer")
            Settings.Global.putString(resolver, Settings.Global.BLUETOOTH_ON, null)
            Settings.Global.putString(resolver, Settings.Global.ADB_ENABLED, "0")
            shadowOf(activity.getSystemService(Activity.LOCATION_SERVICE) as LocationManager)
                .setLocationEnabled(true)
            val result = Reply()
            assertTrue(ConnectionSettings.handle(activity, MethodCall("readConnectionSettings", mapOf("version" to 2)), result))
            val observation = result.value as Map<*, *>
            assertEquals("on", observation["airplaneMode"])
            assertEquals("unknown", observation["wifi"])
            assertEquals("unknown", observation["bluetooth"])
            assertEquals("on", observation["locationServices"])
            assertEquals("unknown", observation["usbDebugging"])
            assertNull(result.code)
            assertEquals(1, result.successes)
            assertNull(shadowOf(activity).nextStartedActivity)
        } finally { controller.pause().stop().destroy() }
    }

    @Test fun strictRequestsRejectExtraKeysWrongVersionsAndWrongTypes() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        try {
            for ((method, wrongVersion) in listOf(
                "readConnectionSettings" to 1,
                "openConnectionSettings" to 2,
            )) {
                for (args in listOf(null, 1, emptyMap<String, Any>(), mapOf("version" to true),
                    mapOf("version" to 1L), mapOf("version" to 1.0), mapOf("version" to wrongVersion),
                    mapOf("version" to (if (method == "readConnectionSettings") 2 else 1),
                        "action" to Settings.ACTION_WIFI_SETTINGS))) {
                    val result = Reply()
                    assertTrue(ConnectionSettings.handle(controller.get(), MethodCall(method, args), result))
                    assertEquals("invalid_argument", result.code)
                    assertNull(result.details)
                    assertEquals(0, result.successes)
                    assertNull(shadowOf(controller.get()).nextStartedActivity)
                }
            }
            assertFalse(ConnectionSettings.handle(controller.get(), MethodCall("nativeCall", null), Reply()))
        } finally { controller.pause().stop().destroy() }
    }

    @Test fun opensOnlyResolvedWirelessSettingsAndReturnsNull() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        try {
            val activity = controller.get()
            resolve(activity, Settings.ACTION_WIRELESS_SETTINGS)
            resolve(activity, Settings.ACTION_SETTINGS)
            val reply = open(activity)
            val intent = shadowOf(activity).nextStartedActivity
            assertEquals(Settings.ACTION_WIRELESS_SETTINGS, intent.action)
            assertNull(intent.data)
            assertNull(intent.extras)
            assertNull(shadowOf(activity).nextStartedActivity)
            assertEquals(1, reply.successes)
            assertNull(reply.value)
        } finally { controller.pause().stop().destroy() }
    }

    @Test fun unresolvedWirelessSettingsUsesOnlyResolvedGeneralSettings() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        try {
            resolve(controller.get(), Settings.ACTION_SETTINGS)
            val reply = open(controller.get())
            assertEquals(Settings.ACTION_SETTINGS, shadowOf(controller.get()).nextStartedActivity.action)
            assertEquals(1, reply.successes)
        } finally { controller.pause().stop().destroy() }
    }

    @Test fun aFailedWirelessLaunchMayUseOnlyTheResolvedFallback() {
        val controller = Robolectric.buildActivity(WirelessUnavailableActivity::class.java).setup()
        try {
            resolve(controller.get(), Settings.ACTION_WIRELESS_SETTINGS)
            resolve(controller.get(), Settings.ACTION_SETTINGS)
            assertEquals(1, open(controller.get()).successes)
            assertEquals(Settings.ACTION_SETTINGS, shadowOf(controller.get()).nextStartedActivity.action)
        } finally { controller.pause().stop().destroy() }
    }

    @Test fun noResolvedActionReturnsAFixedFailureWithoutLaunchingAnything() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        try {
            val reply = open(controller.get())
            assertEquals("connection_settings_unavailable", reply.code)
            assertEquals("Connection settings could not be opened.", reply.message)
            assertNull(reply.details)
            assertEquals(0, reply.successes)
            assertNull(shadowOf(controller.get()).nextStartedActivity)
        } finally { controller.pause().stop().destroy() }
    }

    @Test fun queriesAndSettingsDoNotTouchBusyPreferenceOrPrivateOwners() {
        val activity = Robolectric.buildActivity(MainActivity::class.java).get()
        val idField = MainActivity::class.java.getDeclaredField("qrPreferenceRequestId").apply { isAccessible = true }
        val readyField = MainActivity::class.java.getDeclaredField("qrPreferencePolicyReady").apply { isAccessible = true }
        idField.set(activity, "synthetic preference busy")
        readyField.setBoolean(activity, false)
        val gate = AndroidVaultStorageGate.process
        val owner = gate.reserveOwner()
        try {
            resolve(activity, Settings.ACTION_WIRELESS_SETTINGS)
            assertTrue(gate.hasForeignOwner(null))
            val read = Reply()
            assertTrue(ConnectionSettings.handle(activity, MethodCall("readConnectionSettings", mapOf("version" to 2)), read))
            assertEquals(1, read.successes)
            assertEquals(1, open(activity).successes)
            assertTrue(gate.hasForeignOwner(null))
            assertTrue(owner.isCurrent)
            assertEquals("synthetic preference busy", idField.get(activity))
            assertFalse(readyField.getBoolean(activity))
        } finally { owner.close() }
    }

    @Test fun locationServicesOnOffAndFailureDoNotChangeExistingSensorProjection() {
        fun observation(location: () -> Boolean): Map<String, Any> = ConnectionSettings.read(
            getInt = { key -> when (key) {
                Settings.Global.AIRPLANE_MODE_ON -> 1
                Settings.Global.WIFI_ON -> 2
                Settings.Global.BLUETOOTH_ON -> 0
                Settings.Global.ADB_ENABLED -> 1
                else -> error("unexpected key")
            } },
            locationEnabled = location,
        )
        val on = observation { true }
        val off = observation { false }
        val unknown = observation { throw SecurityException("synthetic location failure") }
        assertEquals("on", on["locationServices"])
        assertEquals("off", off["locationServices"])
        assertEquals("unknown", unknown["locationServices"])
        val existing = setOf("support", "airplaneMode", "wifi", "bluetooth", "usbDebugging")
        assertEquals(on.filterKeys(existing::contains), off.filterKeys(existing::contains))
        assertEquals(on.filterKeys(existing::contains), unknown.filterKeys(existing::contains))
        assertFalse(unknown.toString().contains("synthetic"))
    }

    class WirelessUnavailableActivity : Activity() {
        override fun startActivity(intent: Intent) {
            if (intent.action == Settings.ACTION_WIRELESS_SETTINGS) throw ActivityNotFoundException("synthetic failure")
            super.startActivity(intent)
        }
    }

    private fun resolve(activity: Activity, action: String) {
        val info = ResolveInfo().apply {
            activityInfo = ActivityInfo().apply {
                packageName = "com.android.settings"; name = "ConnectionSettings"; exported = true
            }
        }
        shadowOf(activity.packageManager).addResolveInfoForIntent(Intent(action), info)
    }

    private fun open(activity: Activity): Reply = Reply().also {
        assertTrue(ConnectionSettings.handle(activity, MethodCall("openConnectionSettings", mapOf("version" to 1, "target" to "connections")), it))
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
        override fun notImplemented() = fail("Unexpected method")
    }
}
