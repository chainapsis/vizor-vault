package com.chainapsis.seal

import android.os.Build
import android.os.Bundle
import android.view.MotionEvent
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val probeExecutor = Executors.newSingleThreadExecutor()
    private var isForeground = false

    override fun onCreate(savedInstanceState: Bundle?) {
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        if (Build.VERSION.SDK_INT >= 31) {
            window.setHideOverlayWindows(true)
        }
        window.decorView.filterTouchesWhenObscured = true
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL_NAME)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "nativeCall" -> {
                        val payload = call.arguments as? ByteArray
                        result.success(nativeCall(payload))
                    }
                    "probeCapabilities" -> {
                        if (call.arguments != null) {
                            result.success(unverifiedProbe("Capability probe takes no arguments."))
                        } else {
                            probeExecutor.execute {
                                val response =
                                    runCatching { CapabilityProbe(applicationContext).probe() }
                                        .getOrElse {
                                            unverifiedProbe("Capability probe failed.")
                                        }
                                runOnUiThread { result.success(response) }
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        val obscured =
            event.flags and
                (MotionEvent.FLAG_WINDOW_IS_OBSCURED or
                    MotionEvent.FLAG_WINDOW_IS_PARTIALLY_OBSCURED) != 0
        return if (obscured) false else super.dispatchTouchEvent(event)
    }

    override fun onResume() {
        super.onResume()
        isForeground = true
    }

    override fun onPause() {
        // MethodChannel handlers and lifecycle callbacks both run on the main
        // thread. Close the gate before resetting so a channel message queued
        // behind this callback cannot reopen a native session in background.
        isForeground = false
        resetNativeSession()
        super.onPause()
    }

    override fun onStop() {
        isForeground = false
        resetNativeSession()
        super.onStop()
    }

    override fun onDestroy() {
        probeExecutor.shutdownNow()
        super.onDestroy()
    }

    private fun nativeCall(payload: ByteArray?): ByteArray {
        if (payload == null || payload.size > MAX_NATIVE_BYTES) {
            return INVALID_INPUT
        }
        if (!isForeground) {
            return SESSION_INACTIVE
        }
        return try {
            NativeBridge.call(payload).takeIf { it.size <= MAX_NATIVE_BYTES } ?: INTERNAL_ERROR
        } catch (_: Throwable) {
            NATIVE_UNAVAILABLE
        }
    }

    private fun resetNativeSession() {
        try {
            NativeBridge.call(RESET_SESSION)
        } catch (_: Throwable) {
            // Lifecycle cleanup is best effort when the native library is absent.
        }
    }

    private fun unverifiedProbe(reason: String): Map<String, Any> =
        linkedMapOf(
            "platform" to "android",
            "status" to "unverified",
            "physicalValidation" to false,
            "details" to listOf(reason),
            "profiles" to
                listOf("android-strongbox", "android-tee").map { id ->
                    ProfileResult(
                        id = id,
                        status = ProbeStatus.UNVERIFIED,
                        securityLevel = SecurityLevel.UNVERIFIED,
                        hardwareAuthentication = false,
                        reason = reason,
                    ).toMap()
                },
        )

    private companion object {
        const val CHANNEL_NAME = "com.chainapsis.seal/native"
        const val MAX_NATIVE_BYTES = 256 * 1024
        val RESET_SESSION = "{\"op\":\"reset\"}".encodeToByteArray()
        val INVALID_INPUT = "{\"ok\":false,\"error\":\"invalid_input\"}".encodeToByteArray()
        val SESSION_INACTIVE =
            "{\"ok\":false,\"error\":\"session_inactive\"}".encodeToByteArray()
        val INTERNAL_ERROR = "{\"ok\":false,\"error\":\"internal_error\"}".encodeToByteArray()
        val NATIVE_UNAVAILABLE =
            "{\"ok\":false,\"error\":\"native_unavailable\"}".encodeToByteArray()
    }
}
