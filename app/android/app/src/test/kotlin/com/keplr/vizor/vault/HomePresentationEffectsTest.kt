package com.keplr.vizor.vault

import android.app.Activity
import android.content.Context
import android.content.SharedPreferences
import android.content.pm.ActivityInfo
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorManager
import android.view.Surface
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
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
import org.robolectric.shadows.ShadowSensor
import org.robolectric.util.ReflectionHelpers
import org.robolectric.util.ReflectionHelpers.ClassParameter

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class HomePresentationEffectsTest {
    private val request = mapOf("version" to 1)

    @Test fun malformedRequestsDoNotAcceptOtherCodecTypesOrExtraArguments() {
        assertTrue(HomePresentationRequest.isValid(request))
        for (arguments in listOf(null, mapOf("version" to true), mapOf("version" to 1.0),
            mapOf("version" to 1L), mapOf("version" to 2), mapOf("version" to 1, "path" to "ignored"))) {
            assertFalse(HomePresentationRequest.isValid(arguments))
        }
    }

    @Test fun bannerSurvivesFreshOwnersAndFailedCommitIsNotAcknowledged() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup()
        try {
            val preferences = activity.get().getSharedPreferences(AppAppearance.PREFERENCES, Context.MODE_PRIVATE)
            preferences.edit().clear().commit()
            assertFalse(HomeConnectBannerPreferences(preferences).read())
            var commitsSucceed = false
            val controlled = object : SharedPreferences by preferences {
                override fun edit(): SharedPreferences.Editor {
                    val editor = preferences.edit()
                    return object : SharedPreferences.Editor by editor {
                        override fun putBoolean(key: String?, value: Boolean): SharedPreferences.Editor {
                            editor.putBoolean(key, value)
                            return this
                        }
                        override fun commit(): Boolean {
                            if (commitsSucceed) return editor.commit()
                            editor.apply() // Model Android's memory change despite failed disk write.
                            return false
                        }
                    }
                }
            }
            val store = HomeConnectBannerPreferences(controlled)
            repeat(2) {
                try { store.consume(); fail("A failed commit must not be acknowledged") }
                catch (_: IllegalStateException) { }
            }
            commitsSucceed = true
            assertTrue(store.consume())
            assertTrue(store.consume())
            assertTrue(HomeConnectBannerPreferences(preferences).read())
            preferences.edit().putString(HomeConnectBannerPreferences.KEY, "true").commit()
            try { store.read(); fail("Malformed flags must not be coerced") }
            catch (_: IllegalStateException) { }
        } finally { activity.pause().stop().destroy() }
    }

    @Test fun stopAndPauseFenceLateSamplesAndRequireFreshSubscription() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup()
        val helper = HomePresentationEffects(activity.get(), Messenger())
        try {
            val manager = activity.get().getSystemService(Context.SENSOR_SERVICE) as SensorManager
            val shadow = shadowOf(manager)
            shadow.addSensor(ShadowSensor.newInstance(Sensor.TYPE_GYROSCOPE))
            helper.resume()
            val first = Sink()
            helper.onListen(request, first)
            val old = shadow.listeners.single()
            val sample = ReflectionHelpers.callConstructor(SensorEvent::class.java,
                ClassParameter.from(Int::class.javaPrimitiveType, 3))
            sample.values[0] = 1f
            sample.values[1] = 2f
            sample.values[2] = 3f
            sample.timestamp = 2_000_000_000
            old.onSensorChanged(sample)
            assertEquals(2.0, (first.values.single() as Map<*, *>)["timestamp"])
            helper.onMethodCall(MethodCall("stop", request), Result())
            assertTrue(shadow.listeners.isEmpty())
            old.onSensorChanged(sample)
            assertEquals(1, first.values.size)

            val second = Sink()
            helper.onListen(request, second)
            val current = shadow.listeners.single()
            old.onSensorChanged(sample)
            assertTrue(second.values.isEmpty())
            current.onSensorChanged(sample)
            assertEquals(1, second.values.size)
            helper.pause()
            helper.resume()
            current.onSensorChanged(sample)
            assertEquals(1, second.values.size)
            assertTrue(shadow.listeners.isEmpty())
        } finally { helper.dispose(); activity.pause().stop().destroy() }
    }

    @Test fun gyroRatesFollowCurrentDisplayAxesEvenWhenActivityIsPortraitLocked() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup()
        activity.get().requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
        val helper = HomePresentationEffects(activity.get(), Messenger())
        try {
            val manager = activity.get().getSystemService(Context.SENSOR_SERVICE) as SensorManager
            val sensorManager = shadowOf(manager)
            sensorManager.addSensor(ShadowSensor.newInstance(Sensor.TYPE_GYROSCOPE))
            val display = checkNotNull(activity.get().window.decorView.display)
            helper.resume()
            val sink = Sink()
            helper.onListen(request, sink)
            val listener = sensorManager.listeners.single()
            // Natural-device vectors for a positive turn about screen-right and
            // screen-up. On a landscape-natural device portrait uses 90 or 270.
            val bases = listOf(
                Triple(Surface.ROTATION_0, floatArrayOf(1f, 0f), floatArrayOf(0f, 1f)),
                Triple(Surface.ROTATION_90, floatArrayOf(0f, -1f), floatArrayOf(1f, 0f)),
                Triple(Surface.ROTATION_180, floatArrayOf(-1f, 0f), floatArrayOf(0f, -1f)),
                Triple(Surface.ROTATION_270, floatArrayOf(0f, 1f), floatArrayOf(-1f, 0f)),
            )
            for ((rotation, right, up) in bases) {
                shadowOf(display).setRotation(rotation)
                assertEquals(ActivityInfo.SCREEN_ORIENTATION_PORTRAIT, activity.get().requestedOrientation)
                for ((raw, expected) in listOf(right to (1.0 to 0.0), up to (0.0 to 1.0))) {
                    val sample = ReflectionHelpers.callConstructor(SensorEvent::class.java,
                        ClassParameter.from(Int::class.javaPrimitiveType, 3))
                    sample.values[0] = raw[0]
                    sample.values[1] = raw[1]
                    sample.values[2] = 3f
                    sample.timestamp = 2_000_000_000
                    listener.onSensorChanged(sample)
                    val value = sink.values.last() as Map<*, *>
                    assertEquals(expected.first, value["x"] as Double, 0.0)
                    assertEquals(expected.second, value["y"] as Double, 0.0)
                    assertEquals(3.0, value["z"])
                    assertEquals(2.0, value["timestamp"])
                    assertEquals(setOf("version", "x", "y", "z", "timestamp"), value.keys)
                }
            }
            assertEquals(8, sink.values.size)
        } finally { helper.dispose(); activity.pause().stop().destroy() }
    }

    private class Messenger : BinaryMessenger {
        override fun send(channel: String, message: ByteBuffer?) = Unit
        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) = Unit
        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) = Unit
    }

    private class Sink : EventChannel.EventSink {
        val values = mutableListOf<Any?>()
        override fun success(event: Any?) { values.add(event) }
        override fun error(code: String, message: String?, details: Any?) { fail("Unexpected motion failure: $code") }
        override fun endOfStream() = Unit
    }

    private class Result : MethodChannel.Result {
        override fun success(result: Any?) = Unit
        override fun error(code: String, message: String?, details: Any?) { fail("Unexpected method failure: $code") }
        override fun notImplemented() { fail("Unexpected method") }
    }
}
