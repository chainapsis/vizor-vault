package com.keplr.vizor.vault

import android.app.Activity
import android.content.Context
import android.content.SharedPreferences
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.SoundPool
import android.os.Handler
import android.os.Looper
import android.view.Surface
import io.flutter.FlutterInjector
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference

internal object HomePresentationRequest {
    fun isValid(arguments: Any?): Boolean {
        val map = arguments as? Map<*, *> ?: return false
        return map.keys == setOf("version") && map["version"] is Int && map["version"] == 1
    }
}

/** Install-wide public UI state; never stored in or removed with a vault. */
internal class HomeConnectBannerPreferences(private val preferences: SharedPreferences) {
    companion object { const val KEY = "vault_ui_connect_banner_seen" }

    fun read(): Boolean {
        val value = preferences.all[KEY] ?: return false
        check(value is Boolean)
        return value
    }

    fun consume(): Boolean {
        // Commit even on retry: a failed commit may already have updated memory.
        check(preferences.edit().putBoolean(KEY, true).commit())
        check(read())
        return true
    }
}

/** Fixed Home effects only. This object has no wallet or custody dependency. */
internal class HomePresentationEffects(activity: Activity, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler, EventChannel.StreamHandler {
    companion object {
        const val METHOD_CHANNEL = "com.keplr.vizor.vault/home_presentation"
        const val MOTION_CHANNEL = "com.keplr.vizor.vault/home_motion"
        private const val SOUND_ASSET = "assets/home3d/sounds/unlock1.wav"
        private const val UNAVAILABLE = "home_presentation_unavailable"
        private const val UNAVAILABLE_MESSAGE = "Home presentation is unavailable."
    }

    private val context = activity.applicationContext
    private val owner = WeakReference(activity)
    private val main = Handler(Looper.getMainLooper())
    private val methods = MethodChannel(messenger, METHOD_CHANNEL)
    private val events = EventChannel(messenger, MOTION_CHANNEL)
    private val sensors = context.getSystemService(Context.SENSOR_SERVICE) as SensorManager
    private val audio = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val banner = HomeConnectBannerPreferences(
        context.getSharedPreferences(AppAppearance.PREFERENCES, Context.MODE_PRIVATE),
    )
    private var active = false
    private var disposed = false
    private var generation = 0L
    private var listener: SensorEventListener? = null
    private var soundPool: SoundPool? = null
    private var soundId = 0
    private var streamId = 0
    private var soundReady = false

    init {
        methods.setMethodCallHandler(this)
        events.setStreamHandler(this)
    }

    /** Called from Activity.onResume; does not restart a cancelled stream or cue. */
    fun resume() { if (!disposed) active = true }

    /** Called before Activity.onPause; the Dart route also calls stop on concealment. */
    fun pause() {
        active = false
        stop()
    }

    fun dispose() {
        disposed = true
        pause()
        soundPool?.release()
        soundPool = null
        soundId = 0
        soundReady = false
        methods.setMethodCallHandler(null)
        events.setStreamHandler(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method !in setOf("prepare", "sound", "stop", "bannerRead", "bannerConsume")) {
            result.notImplemented()
            return
        }
        if (!HomePresentationRequest.isValid(call.arguments)) {
            result.error("invalid_argument", "Invalid Home presentation request.", null)
            return
        }
        if (disposed) { unavailable(result); return }
        try {
            when (call.method) {
                "bannerRead", "bannerConsume" -> result.success(mapOf(
                    "version" to 1,
                    "consumed" to if (call.method == "bannerConsume") banner.consume() else banner.read(),
                ))
                "stop" -> { stop(); result.success(mapOf("version" to 1)) }
                "prepare" -> {
                    if (!active) { unavailable(result); return }
                    prepareSound()
                    result.success(mapOf("version" to 1, "gyroscope" to
                        (sensors.getDefaultSensor(Sensor.TYPE_GYROSCOPE) != null)))
                }
                "sound" -> {
                    if (!active || !soundReady) { unavailable(result); return }
                    // Cosmetic audio must remain silent in vibrate/silent modes.
                    if (audio.ringerMode == AudioManager.RINGER_MODE_NORMAL) {
                        if (streamId != 0) soundPool?.stop(streamId)
                        streamId = soundPool?.play(soundId, 1f, 1f, 1, 0, 1f) ?: 0
                        if (streamId == 0) { unavailable(result); return }
                    }
                    result.success(mapOf("version" to 1))
                }
            }
        } catch (_: Exception) { unavailable(result) }
    }

    override fun onListen(arguments: Any?, sink: EventChannel.EventSink) {
        stopMotion()
        if (!HomePresentationRequest.isValid(arguments)) {
            sink.error("invalid_argument", "Invalid Home motion request.", null)
            return
        }
        if (!active || disposed) { sink.error(UNAVAILABLE, UNAVAILABLE_MESSAGE, null); return }
        val sensor = sensors.getDefaultSensor(Sensor.TYPE_GYROSCOPE)
        if (sensor == null) { sink.error(UNAVAILABLE, UNAVAILABLE_MESSAGE, null); return }
        val ticket = generation
        val current = object : SensorEventListener {
            override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit

            override fun onSensorChanged(event: SensorEvent) {
                if (generation != ticket || !active || disposed || event.values.size < 3) return
                val x = event.values[0].toDouble()
                val y = event.values[1].toDouble()
                val z = event.values[2].toDouble()
                val timestamp = event.timestamp.toDouble() / 1_000_000_000.0
                if (!x.isFinite() || !y.isFinite() || !z.isFinite() || !timestamp.isFinite()) {
                    stopMotion()
                    sink.error(UNAVAILABLE, UNAVAILABLE_MESSAGE, null)
                    return
                }
                // Gyro axes use the device's natural orientation, even when the
                // Activity is portrait-locked on a landscape-natural display.
                val (screenX, screenY) = when (owner.get()?.window?.decorView?.display?.rotation) {
                    Surface.ROTATION_0 -> x to y
                    Surface.ROTATION_90 -> -y to x
                    Surface.ROTATION_180 -> -x to -y
                    Surface.ROTATION_270 -> y to -x
                    else -> {
                        stopMotion()
                        sink.error(UNAVAILABLE, UNAVAILABLE_MESSAGE, null)
                        return
                    }
                }
                sink.success(mapOf("version" to 1, "x" to screenX, "y" to screenY, "z" to z, "timestamp" to timestamp))
            }
        }
        listener = current
        try {
            if (!sensors.registerListener(current, sensor, 20_000, main)) {
                stopMotion()
                sink.error(UNAVAILABLE, UNAVAILABLE_MESSAGE, null)
            }
        } catch (_: Exception) {
            stopMotion()
            sink.error(UNAVAILABLE, UNAVAILABLE_MESSAGE, null)
        }
    }

    override fun onCancel(arguments: Any?) { stopMotion() }

    private fun stopMotion() {
        generation += 1
        listener?.let(sensors::unregisterListener)
        listener = null
    }

    private fun stop() {
        stopMotion()
        if (streamId != 0) soundPool?.stop(streamId)
        streamId = 0
    }

    private fun prepareSound() {
        if (soundPool != null) return
        var pool: SoundPool? = null
        try {
            val prepared = SoundPool.Builder().setMaxStreams(1).setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_ASSISTANCE_SONIFICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build(),
            ).build()
            pool = prepared
            soundPool = prepared
            prepared.setOnLoadCompleteListener { loadedPool, loadedId, status ->
                if (!disposed && soundPool === loadedPool && soundId == loadedId) soundReady = status == 0
            }
            val key = FlutterInjector.instance().flutterLoader().getLookupKeyForAsset(SOUND_ASSET)
            context.assets.openFd(key).use { soundId = prepared.load(it, 1) }
        } catch (_: Exception) {
            pool?.release()
            soundPool = null
            soundId = 0
            soundReady = false
        }
    }

    private fun unavailable(result: MethodChannel.Result) {
        result.error(UNAVAILABLE, UNAVAILABLE_MESSAGE, null)
    }
}
