package com.chainapsis.seal

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import android.view.View
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import org.json.JSONObject
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

internal class QrCameraViewFactory(
    private val activity: MainActivity,
    private val messenger: BinaryMessenger,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val handle = (args as? Map<*, *>)?.get("handle") as? String
        val admission = handle?.let { activity.reserveCamera(viewId, it) }
        val view = QrCameraView(activity, messenger, viewId, handle, admission)
        if (admission == null || !activity.attachCamera(admission, view::closeForLifecycle)) {
            view.rejectStale()
        }
        return view
    }
}

internal class QrCameraView(
    private val activity: MainActivity,
    messenger: BinaryMessenger,
    viewId: Int,
    private val handle: String?,
    private val admission: CameraAdmission?,
) : PlatformView {
    private val previewView =
        PreviewView(activity).apply {
            scaleType = PreviewView.ScaleType.FILL_CENTER
            implementationMode = PreviewView.ImplementationMode.PERFORMANCE
        }
    private val channel = MethodChannel(messenger, "$VIEW_CHANNEL_PREFIX/$viewId")
    private val mainHandler = Handler(Looper.getMainLooper())
    private val analysisExecutor = Executors.newSingleThreadExecutor()
    private val decoder = QrFrameDecoder()
    private val analyzing = AtomicBoolean(false)
    private var cameraProvider: ProcessCameraProvider? = null
    private var preview: Preview? = null
    private var analysis: ImageAnalysis? = null
    private var lastFragment: String? = null
    private var startRequested = false
    private var startupError: String? = null
    private var closed = false

    private val timeout = Runnable { fatal("camera_timeout") }

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                START_METHOD -> {
                    if (call.arguments != null) {
                        result.error("invalid_argument", "start takes no arguments.", null)
                    } else {
                        val shouldStart = !startRequested
                        startRequested = true
                        result.success(null)
                        if (shouldStart) {
                            startupError?.let(::emitStandaloneError) ?: start()
                        }
                    }
                }
                STOP_METHOD -> {
                    if (call.arguments != null) {
                        result.error("invalid_argument", "stop takes no arguments.", null)
                    } else {
                        result.success(null)
                        stopLocal()
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun getView(): View = previewView

    private fun start() {
        if (closed || admission == null || handle == null) return
        if (ContextCompat.checkSelfPermission(activity, Manifest.permission.CAMERA) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            fatal("camera_permission")
            return
        }
        mainHandler.postDelayed(timeout, CAMERA_TIMEOUT_MILLIS)
        val providerFuture = ProcessCameraProvider.getInstance(activity)
        providerFuture.addListener(
            {
                if (closed || !activity.isCameraActive(admission)) return@addListener
                try {
                    val provider = providerFuture.get()
                    val localPreview =
                        Preview.Builder().build().also {
                            it.setSurfaceProvider(previewView.surfaceProvider)
                        }
                    val localAnalysis =
                        ImageAnalysis.Builder()
                            .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                            .build()
                            .also { it.setAnalyzer(analysisExecutor, ::analyze) }
                    provider.bindToLifecycle(
                        activity,
                        CameraSelector.DEFAULT_BACK_CAMERA,
                        localPreview,
                        localAnalysis,
                    )
                    cameraProvider = provider
                    preview = localPreview
                    analysis = localAnalysis
                } catch (_: Throwable) {
                    fatal("camera_unavailable")
                }
            },
            ContextCompat.getMainExecutor(activity),
        )
    }

    fun rejectStale() {
        startupError = "camera_stale"
        if (startRequested) {
            mainHandler.post { emitStandaloneError("camera_stale") }
        }
    }

    private fun analyze(image: androidx.camera.core.ImageProxy) {
        val localAdmission = admission
        val localHandle = handle
        if (closed || localAdmission == null || localHandle == null ||
            !activity.isCameraActive(localAdmission) || !analyzing.compareAndSet(false, true)
        ) {
            image.close()
            return
        }
        var releaseAfterAnalyze = true
        try {
            val fragment = decoder.decode(image) ?: return
            if (fragment == lastFragment) return
            lastFragment = fragment
            CameraFramePolicy.fragmentError(fragment)?.let {
                releaseAfterAnalyze = false
                fatal(it)
                return
            }
            val command =
                JSONObject()
                    .put("op", "scanframe")
                    .put("handle", localHandle)
                    .put("fragment", fragment)
                    .toString()
                    .toByteArray(Charsets.UTF_8)
            val response = activity.dispatchCameraFrame(localAdmission, command) ?: return
            releaseAfterAnalyze = false
            handleNativeResponse(response)
        } catch (_: Throwable) {
            releaseAfterAnalyze = false
            fatal("camera_decode")
        } finally {
            image.close()
            if (releaseAfterAnalyze) analyzing.set(false)
        }
    }

    private fun handleNativeResponse(response: ByteArray) {
        val localAdmission = admission ?: return
        val localHandle = handle ?: return
        val parsed =
            runCatching {
                val decoder =
                    Charsets.UTF_8.newDecoder()
                        .onMalformedInput(CodingErrorAction.REPORT)
                        .onUnmappableCharacter(CodingErrorAction.REPORT)
                val text = decoder.decode(ByteBuffer.wrap(response)).toString()
                JSONObject(text)
            }.getOrElse {
                fatal("camera_native")
                return
            }
        if (!parsed.optBoolean("ok", false)) {
            deliverNativeError(localAdmission, response)
            return
        }
        if (parsed.optString("handle") != localHandle) {
            fatal("camera_session")
            return
        }
        when {
            parsed.optString("status") in setOf("incomplete", "duplicate") &&
                parsed.opt("uniqueFragments") is Number &&
                parsed.opt("expectedFragments") is Number ->
                deliverProgress(localAdmission, response)
            parsed.optJSONObject("review") != null -> deliverFinal(localAdmission, response)
            else -> fatal("camera_native")
        }
    }

    private fun deliverNativeError(admission: CameraAdmission, response: ByteArray) {
        mainHandler.post {
            if (closed || !activity.isCameraActive(admission)) {
                analyzing.set(false)
                return@post
            }
            activity.cancelCamera(admission)
            closeLocalCamera()
            emitResult(response)
        }
    }

    private fun deliverProgress(admission: CameraAdmission, response: ByteArray) {
        mainHandler.post {
            if (!closed && activity.isCameraActive(admission)) {
                emitResult(response)
            } else {
                analyzing.set(false)
            }
        }
    }

    private fun deliverFinal(admission: CameraAdmission, response: ByteArray) {
        mainHandler.post {
            if (closed || !activity.completeCamera(admission, response)) {
                analyzing.set(false)
                return@post
            }
            closeLocalCamera()
            emitResult(response)
        }
    }

    private fun fatal(error: String) {
        val localAdmission = admission
        mainHandler.post {
            if (closed) {
                analyzing.set(false)
                return@post
            }
            if (localAdmission != null && activity.isCameraActive(localAdmission)) {
                activity.cancelCamera(localAdmission)
            }
            closeLocalCamera()
            emitResult(errorResponse(error))
        }
    }

    private fun emitStandaloneError(error: String) {
        if (closed) return
        closeLocalCamera()
        channel.invokeMethod(RESULT_METHOD, errorResponse(error))
    }

    private fun emitResult(response: ByteArray) {
        channel.invokeMethod(
            RESULT_METHOD,
            response,
            object : MethodChannel.Result {
                override fun success(result: Any?) {
                    analyzing.set(false)
                }

                override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                    analyzing.set(false)
                }

                override fun notImplemented() {
                    analyzing.set(false)
                }
            },
        )
    }

    override fun dispose() {
        channel.setMethodCallHandler(null)
        stopLocal()
    }

    private fun stopLocal() {
        admission?.let(activity::releaseCamera)
        closeLocalCamera()
    }

    fun closeForLifecycle() {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            closeLocalCamera()
        } else {
            mainHandler.post(::closeLocalCamera)
        }
    }

    private fun closeLocalCamera() {
        if (closed) return
        closed = true
        mainHandler.removeCallbacks(timeout)
        analysis?.clearAnalyzer()
        val provider = cameraProvider
        val ownUseCases = listOfNotNull(preview, analysis)
        if (provider != null && ownUseCases.isNotEmpty()) {
            runCatching { provider.unbind(*ownUseCases.toTypedArray()) }
        }
        preview = null
        analysis = null
        cameraProvider = null
        analysisExecutor.shutdownNow()
    }

    private fun errorResponse(error: String): ByteArray =
        JSONObject().put("ok", false).put("error", error).toString().toByteArray(Charsets.UTF_8)

    private companion object {
        const val VIEW_CHANNEL_PREFIX = "com.chainapsis.seal/qr-camera"
        const val START_METHOD = "start"
        const val STOP_METHOD = "stop"
        const val RESULT_METHOD = "result"
        const val CAMERA_TIMEOUT_MILLIS = 120_000L
    }
}
