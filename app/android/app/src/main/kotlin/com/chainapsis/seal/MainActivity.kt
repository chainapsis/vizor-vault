package com.chainapsis.seal

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.view.MotionEvent
import android.view.WindowManager
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val probeExecutor = Executors.newSingleThreadExecutor()
    private val cameraAdmissions = CameraAdmissionRegistry()
    @Volatile private var isForeground = false
    private var pendingCameraPermission: MethodChannel.Result? = null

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
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CAMERA_CHANNEL_NAME)
            .setMethodCallHandler { call, result ->
                if (call.method != "permission") {
                    result.notImplemented()
                } else if (call.arguments != null || !isForeground) {
                    result.success(false)
                } else if (
                    ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) ==
                    PackageManager.PERMISSION_GRANTED
                ) {
                    result.success(true)
                } else if (pendingCameraPermission != null) {
                    result.success(false)
                } else {
                    pendingCameraPermission = result
                    requestPermissions(arrayOf(Manifest.permission.CAMERA), CAMERA_PERMISSION_REQUEST)
                }
            }
        flutterEngine.platformViewsController.registry.registerViewFactory(
            CAMERA_VIEW_TYPE,
            QrCameraViewFactory(this, flutterEngine.dartExecutor.binaryMessenger),
        )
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
        cameraAdmissions.invalidate()?.invoke()
        resetNativeSession()
        super.onPause()
    }

    override fun onStop() {
        isForeground = false
        pendingCameraPermission?.success(false)
        pendingCameraPermission = null
        cameraAdmissions.invalidate()?.invoke()
        resetNativeSession()
        super.onStop()
    }

    override fun onDestroy() {
        pendingCameraPermission?.success(false)
        pendingCameraPermission = null
        cameraAdmissions.invalidate()?.invoke()
        probeExecutor.shutdownNow()
        super.onDestroy()
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != CAMERA_PERMISSION_REQUEST) return
        val pending = pendingCameraPermission
        pendingCameraPermission = null
        val cameraIndex = permissions.indexOf(Manifest.permission.CAMERA)
        val granted =
            cameraIndex >= 0 &&
                grantResults.getOrNull(cameraIndex) == PackageManager.PERMISSION_GRANTED
        pending?.success(granted)
    }

    private fun nativeCall(payload: ByteArray?): ByteArray {
        if (payload == null || payload.size > MAX_NATIVE_BYTES) {
            return INVALID_INPUT
        }
        if (!isForeground) {
            return SESSION_INACTIVE
        }
        return try {
            val response =
                NativeBridge.call(payload).takeIf { it.size <= MAX_NATIVE_BYTES } ?: INTERNAL_ERROR
            observeNativeCall(payload, response)
            response
        } catch (_: Throwable) {
            NATIVE_UNAVAILABLE
        }
    }

    internal fun reserveCamera(viewId: Int, handle: String): CameraAdmission? {
        if (!isForeground) return null
        return cameraAdmissions.reserve(viewId, handle)
    }

    internal fun attachCamera(admission: CameraAdmission, close: () -> Unit): Boolean =
        isForeground && cameraAdmissions.attach(admission, close)

    internal fun isCameraActive(admission: CameraAdmission): Boolean =
        isForeground && cameraAdmissions.isActive(admission)

    internal fun dispatchCameraFrame(admission: CameraAdmission, payload: ByteArray): ByteArray? {
        if (payload.size > MAX_NATIVE_BYTES || !isCameraActive(admission)) return null
        val response =
            try {
                NativeBridge.call(payload).takeIf { it.size <= MAX_CAMERA_RESULT_BYTES }
                    ?: CAMERA_NATIVE_ERROR
            } catch (_: Throwable) {
                CAMERA_NATIVE_ERROR
            }
        return response.takeIf { isCameraActive(admission) }
    }

    internal fun completeCamera(admission: CameraAdmission): Boolean =
        isForeground && cameraAdmissions.complete(admission)

    internal fun cancelCamera(admission: CameraAdmission) {
        if (!isCameraActive(admission)) return
        runCatching {
            NativeBridge.call(
                JSONObject()
                    .put("op", "cancel")
                    .put("handle", admission.handle)
                    .toString()
                    .toByteArray(Charsets.UTF_8),
            )
        }
        cameraAdmissions.clearHandle(admission.handle)?.invoke()
    }

    internal fun releaseCamera(admission: CameraAdmission) {
        cameraAdmissions.release(admission)
    }

    private fun observeNativeCall(payload: ByteArray, response: ByteArray) {
        val requestJson = payload.decodeJsonOrNull() ?: return
        val responseJson = response.decodeJsonOrNull() ?: return
        if (!responseJson.optBoolean("ok", false)) return
        when (requestJson.optString("op")) {
            "scanbegin" -> {
                val handle = responseJson.optString("handle")
                cameraAdmissions.beginScan(handle)
            }
            "cancel" -> {
                val handle = requestJson.optString("handle")
                cameraAdmissions.clearHandle(handle)?.invoke()
            }
            "reset", "open" -> cameraAdmissions.invalidate()?.invoke()
        }
    }

    private fun ByteArray.decodeJsonOrNull(): JSONObject? =
        runCatching { JSONObject(toString(Charsets.UTF_8)) }.getOrNull()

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
        const val CAMERA_CHANNEL_NAME = "com.chainapsis.seal/camera"
        const val CAMERA_VIEW_TYPE = "com.chainapsis.seal/qr-camera"
        const val CAMERA_PERMISSION_REQUEST = 0x5345
        const val MAX_NATIVE_BYTES = 256 * 1024
        const val MAX_CAMERA_RESULT_BYTES = 128 * 1024
        val RESET_SESSION = "{\"op\":\"reset\"}".encodeToByteArray()
        val INVALID_INPUT = "{\"ok\":false,\"error\":\"invalid_input\"}".encodeToByteArray()
        val SESSION_INACTIVE =
            "{\"ok\":false,\"error\":\"session_inactive\"}".encodeToByteArray()
        val INTERNAL_ERROR = "{\"ok\":false,\"error\":\"internal_error\"}".encodeToByteArray()
        val NATIVE_UNAVAILABLE =
            "{\"ok\":false,\"error\":\"native_unavailable\"}".encodeToByteArray()
        val CAMERA_NATIVE_ERROR =
            "{\"ok\":false,\"error\":\"camera_native\"}".encodeToByteArray()
    }
}
