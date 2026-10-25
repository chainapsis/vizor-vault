package com.chainapsis.seal

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import android.util.Size
import android.view.View
import androidx.camera.core.CameraSelector
import androidx.camera.core.Camera
import androidx.camera.core.CameraState
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.Preview
import androidx.camera.core.resolutionselector.AspectRatioStrategy
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.core.content.ContextCompat
import androidx.lifecycle.Observer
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
        if (admission == null || !activity.attachCamera(admission, view::closeForLifecycle,
                if (admission.purpose == CameraPurpose.UNIFIED) view::stopForUnifiedTransfer else null,
                if (admission.purpose == CameraPurpose.UNIFIED) view::freezeForUnifiedTransfer else null)) {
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
            implementationMode = PreviewView.ImplementationMode.COMPATIBLE
        }
    private val channel = MethodChannel(messenger, "$VIEW_CHANNEL_PREFIX/$viewId")
    private val mainHandler = Handler(Looper.getMainLooper())
    private val analysisExecutor = Executors.newSingleThreadExecutor()
    private val decoder = QrFrameDecoder()
    private val analyzing = AtomicBoolean(false)
    private var cameraProvider: ProcessCameraProvider? = null
    private var camera: Camera? = null
    private var addressStopObserver: AutoCloseable? = null
    private var addressOpenObserver: AutoCloseable? = null
    private var addressCameraOpened = false
    private var preview: Preview? = null
    private var analysis: ImageAnalysis? = null
    private var lastFragment: String? = null
    private var startRequested = false
    private var startupError: String? = null
    private var closed = false
    private var unifiedStop: Result<CameraStopEvidence>? = null
    private var unifiedStopping = false
    private var unifiedBindingAttempted = false
    private var unifiedStopObserver: AutoCloseable? = null
    private val unifiedStopWaiters = mutableListOf<(Result<CameraStopEvidence>) -> Unit>()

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
        val lifetime = activity.cameraLifetime(admission)
        if (lifetime == null) { fatal("camera_stale"); return }
        lifetime.remainingMilliseconds(android.os.SystemClock.elapsedRealtime())?.let { remaining ->
            if (remaining <= 0) { fatal("camera_timeout"); return }
            mainHandler.postDelayed(timeout, remaining.toLong())
        }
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
                            .setResolutionSelector(
                                ResolutionSelector.Builder()
                                    .setResolutionStrategy(
                                        ResolutionStrategy(
                                            Size(1280, 720),
                                            ResolutionStrategy.FALLBACK_RULE_CLOSEST_HIGHER_THEN_LOWER,
                                        ),
                                    )
                                    .setAspectRatioStrategy(
                                        AspectRatioStrategy.RATIO_16_9_FALLBACK_AUTO_STRATEGY,
                                    )
                                    .build(),
                            )
                            .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                            .build()
                            .also { it.setAnalyzer(analysisExecutor, ::analyze) }
                    if (admission.purpose == CameraPurpose.UNIFIED) {
                        cameraProvider = provider; preview = localPreview; analysis = localAnalysis
                        unifiedBindingAttempted = true
                    }
                    camera = provider.bindToLifecycle(
                        activity,
                        CameraSelector.DEFAULT_BACK_CAMERA,
                        localPreview,
                        localAnalysis,
                    )
                    if (admission.purpose == CameraPurpose.RECEIVE_ADDRESS) {
                        val state = camera!!.cameraInfo.cameraState
                        val observer = Observer<CameraState> { if (it.type == CameraState.Type.OPEN) addressCameraOpened = true }
                        addressOpenObserver = AutoCloseable { state.removeObserver(observer) }
                        state.observeForever(observer)
                    }
                    cameraProvider = provider
                    preview = localPreview
                    analysis = localAnalysis
                    if (!activity.observeSelectedPreview(admission, previewView)) fatal("camera_unavailable")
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
        // A neutral candidate can only freeze a preview already presented to the user.
        if (localAdmission?.purpose == CameraPurpose.UNIFIED &&
            previewView.previewStreamState.value != PreviewView.StreamState.STREAMING) {
            image.close()
            return
        }
        if (closed || localAdmission == null || localHandle == null ||
            !activity.isCameraActive(localAdmission) || !analyzing.compareAndSet(false, true)
        ) {
            image.close()
            return
        }
        var releaseAfterAnalyze = true
        var addressCandidate: String? = null
        var unifiedCandidate: ByteArray? = null
        try {
            val fragment = decoder.decode(image) ?: return
            if (fragment == lastFragment) return
            lastFragment = fragment
            if (localAdmission.purpose == CameraPurpose.UNIFIED) {
                // Bound before encoding. The owned first-frame buffer remains
                // Kotlin/JNI-only and is never a PlatformView channel result.
                if (fragment.length > CameraFramePolicy.MAX_FRAGMENT_BYTES) {
                    mainHandler.post { activity.failUnifiedCamera(localAdmission, VaultFailureCode.RESOURCE_LIMIT) }
                } else if (fragment.any { it.code > 127 }) {
                    mainHandler.post { activity.unsupportedUnifiedCamera(localAdmission); analyzing.set(false) }
                } else unifiedCandidate = fragment.toByteArray(Charsets.US_ASCII)
                releaseAfterAnalyze = false
                return
            }
            if (localAdmission.purpose == CameraPurpose.RECEIVE_ADDRESS) {
                addressCandidate = fragment
                releaseAfterAnalyze = false
                return
            }
            CameraFramePolicy.channelError(fragment)?.let {
                releaseAfterAnalyze = false
                fatal(it)
                return
            }
            val command = CameraFramePolicy.nativePayload(
                localAdmission.purpose,
                localHandle,
                fragment,
            ) ?: return
            val response = activity.dispatchCameraFrame(localAdmission, command) ?: return
            releaseAfterAnalyze = false
            handleNativeResponse(response)
        } catch (_: Throwable) {
            releaseAfterAnalyze = false
            fatal("camera_decode")
        } finally {
            image.close()
            addressCandidate?.let { deliverAddressCandidate(localAdmission, it) }
            unifiedCandidate?.let { bytes -> mainHandler.post {
                if (closed || !activity.isCameraActive(localAdmission)) { bytes.fill(0); analyzing.set(false) }
                else if (!activity.acceptUnifiedCamera(localAdmission, bytes)) analyzing.set(false)
            } }
            if (releaseAfterAnalyze) analyzing.set(false)
        }
    }

    private fun deliverAddressCandidate(admission: CameraAdmission, text: String) {
        mainHandler.post {
            if (closed || !activity.isCameraActive(admission)) { analyzing.set(false); return@post }
            if (!addressCameraOpened) { lastFragment = null; analyzing.set(false); return@post }
            if (!activity.acceptAddressCamera(admission, text)) { analyzing.set(false); return@post }
            val state = camera?.cameraInfo?.cameraState
            closeLocalCamera()
            if (state == null) { activity.cancelAddressCamera(admission); return@post }
            val observer = Observer<CameraState> { value ->
                if (value.type == CameraState.Type.CLOSED) {
                    addressStopObserver?.close(); addressStopObserver = null
                    if (activity.confirmAddressCameraStopped(admission)) {
                        emitResult(JSONObject().put("ok", true).put("handle", admission.handle)
                            .put("status", "addressAccepted").toString().toByteArray(Charsets.UTF_8))
                    }
                }
            }
            addressStopObserver = AutoCloseable { state.removeObserver(observer) }
            state.observeForever(observer)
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
            parsed.optString("status") == "preflightComplete" &&
                localAdmission.purpose == CameraPurpose.SHARED_SPEND ->
                deliverSharedPreflight(localAdmission, response)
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

    private fun deliverSharedPreflight(admission: CameraAdmission, response: ByteArray) {
        mainHandler.post {
            if (closed || !activity.acceptSharedSpendPreflight(admission)) {
                analyzing.set(false)
                return@post
            }
            val state = camera?.cameraInfo?.cameraState
            closeLocalCamera()
            if (state == null) {
                activity.cancelSharedSpendCamera(admission)
                return@post
            }
            val observer = Observer<CameraState> { value ->
                if (value.type == CameraState.Type.CLOSED) {
                    addressStopObserver?.close()
                    addressStopObserver = null
                    if (activity.confirmSharedSpendCameraStopped(admission)) emitResult(response)
                }
            }
            addressStopObserver = AutoCloseable { state.removeObserver(observer) }
            state.observeForever(observer)
        }
    }

    private fun fatal(error: String) {
        val localAdmission = admission
        mainHandler.post {
            if (closed) {
                analyzing.set(false)
                return@post
            }
            if (localAdmission?.purpose == CameraPurpose.UNIFIED) {
                activity.failUnifiedCamera(localAdmission, when (error) {
                    "camera_timeout" -> VaultFailureCode.EXPIRED
                    "camera_resource_limit" -> VaultFailureCode.RESOURCE_LIMIT
                    "camera_permission", "camera_unavailable" -> VaultFailureCode.UNAVAILABLE
                    else -> VaultFailureCode.NATIVE
                })
                return@post
            }
            if (localAdmission != null && activity.isCameraActive(localAdmission)) {
                val rejected = error == "camera_resource_limit" &&
                    activity.rejectSharedSpendCameraResource(localAdmission)
                if (!rejected) activity.cancelCamera(localAdmission)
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
        addressStopObserver?.close(); addressStopObserver = null
        stopLocal()
    }

    private fun stopLocal() {
        if (admission?.purpose == CameraPurpose.UNIFIED) {
            stopForUnifiedTransfer { activity.releaseCamera(admission) }
            return
        }
        admission?.let(activity::releaseCamera)
        closeLocalCamera()
    }

    fun closeForLifecycle() {
        if (admission?.purpose == CameraPurpose.UNIFIED) {
            if (Looper.myLooper() == Looper.getMainLooper()) stopForUnifiedTransfer {}
            else mainHandler.post { stopForUnifiedTransfer {} }
            return
        }
        if (Looper.myLooper() == Looper.getMainLooper()) {
            closeLocalCamera()
        } else {
            mainHandler.post(::closeLocalCamera)
        }
    }

    fun freezeForUnifiedTransfer(): Boolean {
        check(Looper.myLooper() == Looper.getMainLooper())
        val source = admission ?: return false
        return !closed && activity.freezeUnifiedPreview(source, previewView)
    }

    fun stopForUnifiedTransfer(completion: (Result<CameraStopEvidence>) -> Unit) {
        check(Looper.myLooper() == Looper.getMainLooper())
        unifiedStop?.let { completion(it); return }
        unifiedStopWaiters.add(completion)
        if (unifiedStopping) return
        unifiedStopping = true
        val state = camera?.cameraInfo?.cameraState
        closeLocalCamera()
        fun done(result: Result<CameraStopEvidence>) {
            if (unifiedStop != null) return
            unifiedStop = result
            unifiedStopObserver?.close(); unifiedStopObserver = null
            unifiedStopWaiters.toList().also { unifiedStopWaiters.clear() }.forEach { it(result) }
        }
        if (state == null) {
            done(if (unifiedBindingAttempted) Result.failure(VaultFailure(VaultFailureCode.STORAGE))
                else Result.success(CameraStopEvidence.NEVER_STARTED))
            return
        }
        val observer = Observer<CameraState> { value ->
            if (value.type == CameraState.Type.CLOSED) done(Result.success(CameraStopEvidence.CLOSED))
        }
        unifiedStopObserver = AutoCloseable { state.removeObserver(observer) }
        state.observeForever(observer)
    }

    private fun closeLocalCamera() {
        if (closed) return
        closed = true
        addressOpenObserver?.close(); addressOpenObserver = null
        lastFragment = null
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
        camera = null
        analysisExecutor.shutdownNow()
    }

    private fun errorResponse(error: String): ByteArray =
        JSONObject().put("ok", false).put("error", error).toString().toByteArray(Charsets.UTF_8)

    private companion object {
        const val VIEW_CHANNEL_PREFIX = "com.chainapsis.seal/qr-camera"
        const val START_METHOD = "start"
        const val STOP_METHOD = "stop"
        const val RESULT_METHOD = "result"
    }
}
