package com.keplr.vizor.vault

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import android.util.Size
import android.view.View
import android.widget.FrameLayout
import androidx.camera.core.CameraSelector
import androidx.camera.core.Camera
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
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
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/** Work failures never latch a cleanup fault; only a failed physical close does. */
internal fun cameraFailureFacts(@Suppress("UNUSED_PARAMETER") error: String): Int = 0

internal class QrCameraViewFactory(
    private val activity: MainActivity,
    private val messenger: BinaryMessenger,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val handle = (args as? Map<*, *>)?.get("handle") as? String
        val lease = handle?.let { activity.reserveCamera(viewId, it) }
        val view = QrCameraView(activity, messenger, viewId, handle, lease)
        if (lease == null || !RustCameraAdapter.attach(view, lease.cameraId)) {
            if (lease != null) RustCameraAdapter.abandonReserved(lease.cameraId)
            view.rejectStale()
        }
        return view
    }
}

/**
 * One OS camera view. Rust owns the slot, actions and close ordering; this view
 * only runs CameraX/AVFoundation-style effects and reports physical facts with
 * its exact Rust camera id.
 */
internal class QrCameraView(
    private val activity: MainActivity,
    messenger: BinaryMessenger,
    private val viewId: Int,
    private val handle: String?,
    private val lease: RustCameraLease?,
) : PlatformView, RustCameraHost, ScanCaptureResources {
    private val record: ScanCaptureRecord? = lease?.let { activity.createCameraCapture(it, this) }
    private val admission: CameraAdmission? get() = lease?.let {
        CameraAdmission(it.cameraId, it.viewId, it.handle, it.consumerEpoch, it.purpose)
    }
    private fun frameAdmission(current: RustCameraLease): CameraAdmission? =
        record?.source?.admission?.copy(
            handle = current.handle,
            generation = current.consumerEpoch,
            purpose = current.purpose,
        )
    private var physicalCloseDone = false
    private var physicalCloseClosing = false
    private val physicalCloseWaiters = mutableListOf<(Boolean) -> Unit>()
    private val previewView = PreviewView(activity).apply {
        scaleType = PreviewView.ScaleType.FILL_CENTER
        implementationMode = PreviewView.ImplementationMode.COMPATIBLE
    }
    private val channel = MethodChannel(messenger, "$VIEW_CHANNEL_PREFIX/$viewId")
    private val mainHandler = Handler(Looper.getMainLooper())
    private val host = FrameLayout(activity).apply {
        setBackgroundColor(android.graphics.Color.rgb(0x23, 0x28, 0x28))
        addView(previewView, FrameLayout.LayoutParams(-1, -1))
    }
    private val worker: ExecutorService = Executors.newSingleThreadExecutor()
    private val analyzer = ImageAnalysis.Analyzer { image -> analyze(image) }
    private val decoder by lazy(LazyThreadSafetyMode.NONE) { QrFrameDecoder() }
    private val analyzing = AtomicBoolean(false)
    @Volatile private var lastAcceptedFrameTimestamp: Long = Long.MIN_VALUE
    private var previewObserver: Observer<PreviewView.StreamState>? = null
    @Volatile private var previewStreaming = false
    @Volatile private var paused = false
    @Volatile private var fenced = false
    @Volatile private var disposed = false
    @Volatile private var closed = false
    private var firstVideoFrameSent = false
    private var firstFrameActionSeen = false
    private var streamingReported = false
    private var providerPending = false
    private var cameraProvider: ProcessCameraProvider? = null
    private var camera: Camera? = null
    private var preview: Preview? = null
    private var analysis: ImageAnalysis? = null
    @Volatile private var lastFragment: String? = null
    private var startSeen = false
    private var startPending = false
    private var startupError: String? = null
    private var pendingAddressReply: String? = null
    private var storageUse: AndroidVaultStorageGate.Use? = null
    private var cameraClosedFact = false
    private val torch = QrCameraTorch(activity, channel, viewId, { camera }, ::canUseTorch, { disposed })

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                START_METHOD -> {
                    if (call.arguments != null) {
                        result.error("invalid_argument", "start takes no arguments.", null)
                    } else {
                        val begin = !startSeen
                        startSeen = true
                        result.success(null)
                        if (begin) startupError?.let(::emitStandaloneError) ?: start()
                    }
                }
                "setTorch" -> torch.setTorch(call.arguments, result)
                STOP_METHOD -> {
                    if (call.arguments != null) {
                        result.error("invalid_argument", "stop takes no arguments.", null)
                    } else {
                        result.success(null)
                        val current = lease ?: return@setMethodCallHandler
                        RustCameraAdapter.reportDisposed(current.cameraId, 0)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun getView(): View = host

    fun rejectStale() {
        startupError = "camera_stale"
        if (startSeen) mainHandler.post { emitStandaloneError("camera_stale") }
    }

    private fun start() {
        val current = lease ?: run { rejectStale(); return }
        if (disposed) return
        if (ContextCompat.checkSelfPermission(activity, Manifest.permission.CAMERA) !=
            PackageManager.PERMISSION_GRANTED) {
            fatal("camera_permission"); return
        }
        storageUse = storageUse ?: activity.acquireCameraStorageUse() ?: run {
            fatal("camera_unavailable"); return
        }
        val facts = activity.admissionFacts() or
            if (AndroidAutoLock.deviceSafe(activity)) AdmissionFact.DEVICE_SAFE else 0
        val result = RustCameraAdapter.reportEvent(LifecycleEvent.CAMERA_START, current.cameraId, facts)
        startPending = result.status != VaultStatusCode.OK
    }

    override fun restartStart(cameraId: Long) {
        val current = lease ?: return
        if (!activity.foregroundNow()) return
        if (current.cameraId != cameraId || !startPending || disposed || closed) return
        start()
    }

    override fun cameraRefused(cameraId: Long, refusal: Int) {
        val current = lease ?: return
        if (current.cameraId != cameraId || disposed) return
        val reason = if (refusal == 5) VaultFailureCode.EXPIRED else VaultFailureCode.UNAVAILABLE
        activity.cameraFlowFailure(current, reason)
        if (current.purpose != CameraPurpose.UNIFIED) {
            emitStandaloneError(if (refusal == 5) "camera_timeout" else "camera_unavailable")
        }
    }

    override fun executeCameraAction(action: Int, snapshot: CameraSnapshot, completion: () -> Unit) {
        when (action) {
            CameraAction.RUN -> bindCamera(completion)
            CameraAction.PAUSE -> pauseCapture(completion)
            CameraAction.RESUME -> resumeCapture(completion)
            CameraAction.FENCE -> fenceCapture(completion)
            CameraAction.REBIND -> rebindCapture(snapshot, completion)
            CameraAction.FIRST_FRAME -> firstFrame(completion)
            CameraAction.TORCH -> torchAction(completion)
            CameraAction.RELEASE_HOST -> releaseHostFor(completion)
            else -> completion()
        }
    }

    private fun once(completion: () -> Unit): () -> Unit {
        val done = AtomicBoolean(false)
        return { if (done.compareAndSet(false, true)) completion() }
    }

    private fun postAfterWorker(body: () -> Unit) {
        try {
            worker.execute { mainHandler.post(body) }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            mainHandler.post(body)
        }
    }

    private fun currentLease(): RustCameraLease? = lease?.takeIf { !disposed && !closed }

    private fun stillCurrent(current: RustCameraLease): Boolean =
        !closed && !disposed && !paused && !fenced &&
            lease?.cameraId == current.cameraId && activity.ownsCameraLease(current)

    private fun bindCamera(completion: () -> Unit) {
        val finish = once(completion)
        val current = lease ?: run { finish(); return }
        if (disposed || closed || camera != null || providerPending) { finish(); return }
        if (!activity.ownsCameraLease(current)) { finish(); return }
        val providerFuture = try { ProcessCameraProvider.getInstance(activity) }
        catch (_: Throwable) { fatal("camera_unavailable"); finish(); return }
        providerPending = true
        try {
            providerFuture.addListener({
                providerPending = false
                try {
                    if (disposed || closed) { finish(); return@addListener }
                    val provider = providerFuture.get()
                    if (!activity.ownsCameraLease(current)) { finish(); return@addListener }
                    observePreviewFrames()
                    val localPreview = Preview.Builder().build().also {
                        it.setSurfaceProvider(previewView.surfaceProvider)
                    }
                    val localAnalysis = ImageAnalysis.Builder().setResolutionSelector(
                        ResolutionSelector.Builder().setResolutionStrategy(ResolutionStrategy(Size(1280, 720),
                            ResolutionStrategy.FALLBACK_RULE_CLOSEST_HIGHER_THEN_LOWER))
                            .setAspectRatioStrategy(AspectRatioStrategy.RATIO_16_9_FALLBACK_AUTO_STRATEGY).build())
                        .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST).build().also {
                            it.setAnalyzer(worker, analyzer)
                        }
                    cameraProvider = provider; preview = localPreview; analysis = localAnalysis
                    camera = provider.bindToLifecycle(activity, CameraSelector.DEFAULT_BACK_CAMERA,
                        localPreview, localAnalysis)
                    torch.observeTorch()
                    RustCameraAdapter.reportEvent(LifecycleEvent.CAMERA_OPENED, current.cameraId, 0)
                } catch (_: Throwable) {
                    fatal("camera_unavailable")
                } finally {
                    finish()
                }
            }, ContextCompat.getMainExecutor(activity))
        } catch (_: Throwable) {
            providerPending = false
            fatal("camera_unavailable")
            finish()
        }
    }

    private fun pauseCapture(completion: () -> Unit) {
        val finish = once(completion)
        val current = lease
        if (current == null || paused || closed || disposed) { finish(); return }
        paused = true
        lastFragment = null
        analyzing.set(false)
        analysis?.clearAnalyzer()
        torch.pauseTorch { postAfterWorker { finish() } }
    }

    private fun resumeCapture(completion: () -> Unit) {
        val finish = once(completion)
        val current = lease
        if (current == null || !paused || closed || disposed) { finish(); return }
        paused = false
        lastFragment = null
        analyzing.set(false)
        runCatching { analysis?.setAnalyzer(worker, analyzer) }.onFailure { fatal("camera_unavailable") }
        torch.republishTorch {
            previewView.previewStreamState.value?.let(::previewStreamChanged)
        }
        finish()
    }

    private fun fenceCapture(completion: () -> Unit) {
        val finish = once(completion)
        val current = lease ?: run { finish(); return }
        if (fenced || closed || disposed) { finish(); return }
        fenced = true
        lastFragment = null
        postAfterWorker {
            try {
                if (!disposed && lease?.cameraId == current.cameraId && !closed) {
                    analyzing.set(false)
                    RustCameraAdapter.reportEvent(LifecycleEvent.CAMERA_FENCED, current.cameraId, 0)
                    activity.onCameraFenced(current)
                }
            } finally { finish() }
        }
    }

    private fun rebindCapture(snapshot: CameraSnapshot, completion: () -> Unit) {
        val finish = once(completion)
        val current = lease ?: run { finish(); return }
        if (closed || disposed) { finish(); return }
        current.consumerEpoch = snapshot.consumerEpoch
        CameraPurpose.fromRust(snapshot.purpose)?.let { current.purpose = it }
        fenced = true
        lastFragment = null
        analyzing.set(false)
        RustCameraAdapter.reportEvent(LifecycleEvent.CAMERA_REBOUND, current.cameraId, 0)
        finish()
    }

    private fun firstFrame(completion: () -> Unit) {
        val finish = once(completion)
        val current = lease ?: run { finish(); return }
        if (closed || disposed) { finish(); return }
        firstFrameActionSeen = true
        if (!firstVideoFrameSent && previewStreaming && !paused) {
            try {
                channel.invokeMethod("firstVideoFrame", mapOf("version" to 1, "viewId" to viewId))
                firstVideoFrameSent = true
            } catch (_: Exception) {
                // An uncertain metadata delivery never retries.
            }
        }
        torch.publishTorchState()
        finish()
    }

    private fun torchAction(completion: () -> Unit) {
        val finish = once(completion)
        if (disposed || closed) { finish(); return }
        if (!canUseTorch()) {
            torch.pauseTorch { finish() }
            return
        }
        torch.republishTorch {
            previewView.previewStreamState.value?.let(::previewStreamChanged)
        }
        finish()
    }

    private fun releaseHostFor(completion: () -> Unit) {
        val finish = once(completion)
        val current = lease ?: run { finish(); return }
        RustCameraAdapter.releaseHost(current.cameraId)
        finish()
    }

    override fun openIngress(cameraId: Long) {
        val current = lease ?: return
        if (current.cameraId != cameraId || closed || disposed) return
        fenced = false
        lastFragment = null
        analyzing.set(false)
        torch.publishTorchState()
    }

    private fun observePreviewFrames() {
        check(Looper.myLooper() == Looper.getMainLooper())
        if (disposed || closed || previewObserver != null) return
        val observer = Observer<PreviewView.StreamState> { state -> previewStreamChanged(state) }
        previewObserver = observer
        previewView.previewStreamState.observeForever(observer)
    }

    private fun previewStreamChanged(state: PreviewView.StreamState) {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            mainHandler.post { previewStreamChanged(state) }; return
        }
        if (state != PreviewView.StreamState.STREAMING || closed || disposed) {
            previewStreaming = false
            return
        }
        previewStreaming = true
        val current = lease ?: return
        if (!streamingReported) {
            streamingReported = true
            RustCameraAdapter.reportEvent(LifecycleEvent.CAMERA_STREAMING, current.cameraId, 0)
        } else if (firstFrameActionSeen && !firstVideoFrameSent && !paused && !fenced) {
            try {
                channel.invokeMethod("firstVideoFrame", mapOf("version" to 1, "viewId" to viewId))
                firstVideoFrameSent = true
            } catch (_: Exception) { }
        }
    }

    private fun canUseTorch(): Boolean =
        !closed && !disposed && !paused && !fenced && previewStreaming &&
            firstVideoFrameSent && activity.foregroundNow() && activity.hasWindowFocus()

    override fun closeCameraPhysically(completion: (Boolean) -> Unit) {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            mainHandler.post { closeCameraPhysically(completion) }
            return
        }
        val current = lease
        if (current == null) { completion(false); return }
        synchronized(this) {
            if (physicalCloseDone) { completion(true); return }
            physicalCloseWaiters.add(completion)
            if (physicalCloseClosing) return
            physicalCloseClosing = true
        }
        closed = true
        paused = false
        fenced = false
        previewStreaming = false
        previewView.visibility = View.INVISIBLE
        previewObserver?.let { previewView.previewStreamState.removeObserver(it) }
        previewObserver = null
        torch.closeTorch()
        val localAnalysis = analysis
        val localPreview = preview
        val localProvider = cameraProvider
        val finish = {
            val waiters = synchronized(this) { physicalCloseWaiters.toList().also { physicalCloseWaiters.clear() } }
            var ok = true
            try {
                localAnalysis?.clearAnalyzer()
                localPreview?.setSurfaceProvider(null)
                val uses = listOfNotNull(localPreview, localAnalysis)
                if (uses.isNotEmpty()) localProvider?.unbind(*uses.toTypedArray())
            } catch (_: Throwable) {
                ok = false
            }
            synchronized(this) {
                physicalCloseClosing = false
                if (ok) {
                    physicalCloseDone = true
                    camera = null; preview = null; analysis = null; cameraProvider = null
                }
            }
            if (ok) RustCameraAdapter.reportHiddenOnce(current.cameraId, 0)
            waiters.forEach { runCatching { it(ok) } }
        }
        try {
            worker.execute { mainHandler.post(finish) }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            mainHandler.post(finish)
        }
    }

    override fun stop(record: ScanCaptureRecord) {
        val current = lease ?: run { completeRecordWithoutLiveSlot(record); return }
        if (RustCameraAdapter.activeLease?.cameraId == current.cameraId) {
            // A direct flow close still reports the fine-grained physical fact to Rust.
            if (physicalCloseDone) {
                completeRecordWithoutLiveSlot(record)
                RustCameraAdapter.reportEvent(LifecycleEvent.CAMERA_CAPTURE_CLOSED, current.cameraId, 0)
            } else {
                previewView.visibility = View.INVISIBLE
                RustCameraAdapter.stopRecord(current.cameraId)
            }
        } else {
            completeRecordWithoutLiveSlot(record)
        }
    }

    private fun completeRecordWithoutLiveSlot(record: ScanCaptureRecord) {
        record.observeConcealed(record.source)
        record.observeEndpointRetired(record.source)
        record.observeUnbound(record.source)
        record.observeCameraClosed(record.source)
    }

    override fun rebindConsumer(record: ScanCaptureRecord, previous: Long, next: Long): Boolean {
        lease?.let { it.consumerEpoch = next }
        return true
    }

    override fun appWorkDrained(record: ScanCaptureRecord) {
        record.observeChannelRetired(record.source)
        try { storageUse?.close() } catch (_: Throwable) { }
        storageUse = null
        record.observeCaptureUseClosed(record.source)
    }

    override fun releasePresentation(record: ScanCaptureRecord) {
        try { host.removeAllViews() } catch (_: Throwable) { }
    }

    override fun pauseTorch() {
        if (Looper.myLooper() == Looper.getMainLooper() && !closed) torch.pauseTorch()
    }

    override fun republishTorch() {
        if (Looper.myLooper() == Looper.getMainLooper() && !closed && !disposed) torch.republishTorch {
            previewView.previewStreamState.value?.let(::previewStreamChanged)
        }
    }

    override fun captureClosedReported(ok: Boolean) {
        val current = lease ?: return
        if (!ok) { record?.failCleanup(); return }
        record?.let { rec ->
            try {
                rec.observeConcealed(rec.source)
                rec.observeEndpointRetired(rec.source)
                rec.observeUnbound(rec.source)
                rec.observeCameraClosed(rec.source)
            } catch (_: Throwable) { rec.failCleanup() }
        }
        activity.onCameraCaptureClosed(current)
        pendingAddressReply?.let { status ->
            pendingAddressReply = null
            emitResult(JSONObject().put("ok", true).put("handle", current.handle)
                .put("status", status).toString().encodeToByteArray())
        }
    }

    override fun releaseCameraHost(): Boolean {
        val current = lease
        return try {
            streamlessRelease()
            if (current != null) {
                try { storageUse?.close() } catch (_: Throwable) { }
                storageUse = null
                RustCameraAdapter.detach(this)
            }
            true
        } catch (_: Throwable) {
            false
        }
    }

    private fun streamlessRelease() {
        closed = true
        if (Looper.myLooper() != Looper.getMainLooper()) {
            mainHandler.post {
                host.removeAllViews()
                channel.setMethodCallHandler(null)
            }
        } else {
            host.removeAllViews()
            channel.setMethodCallHandler(null)
        }
        torch.closeTorch()
        try { worker.shutdownNow() } catch (_: Throwable) { }
    }

    private fun analyze(image: ImageProxy) {
        try {
            val current = currentLease()
            if (current == null || paused || fenced) return
            if (!analyzing.compareAndSet(false, true)) return
            if (BuildConfig.DEBUG) lastAcceptedFrameTimestamp = image.imageInfo.timestamp
            var delivered = false
            try {
                val fragment = CameraFramePolicy.lowercaseUr(decoder.decode(image) ?: return)
                if (fragment == lastFragment) return
                lastFragment = fragment
                when (current.purpose) {
                    CameraPurpose.UNIFIED -> {
                        if (fragment.length > CameraFramePolicy.MAX_FRAGMENT_BYTES) {
                            postFatal("camera_resource_limit"); return
                        }
                        if (fragment.any { it.code > 127 }) {
                            mainHandler.post {
                                if (stillCurrent(current)) {
                                    frameAdmission(current)?.let { activity.unsupportedUnifiedCamera(it) }
                                }
                            }
                            return
                        }
                        val bytes = fragment.toByteArray(Charsets.US_ASCII)
                        delivered = true
                        mainHandler.post {
                            try {
                                if (!stillCurrent(current)) return@post
                                val ad = frameAdmission(current)
                                val terminal = ad != null && activity.acceptUnifiedCamera(ad, bytes)
                                if (!terminal) lastFragment = null
                            } finally {
                                bytes.fill(0); analyzing.set(false)
                            }
                        }
                    }
                    CameraPurpose.RECEIVE_ADDRESS -> {
                        delivered = true
                        mainHandler.post {
                            try {
                                if (!stillCurrent(current)) return@post
                                val ad = frameAdmission(current)
                                val accepted = ad != null && activity.acceptAddressCamera(ad, fragment)
                                if (accepted) {
                                    pendingAddressReply = "addressAccepted"
                                } else {
                                    lastFragment = null
                                }
                            } finally { analyzing.set(false) }
                        }
                    }
                    CameraPurpose.REQUEST_REVIEW -> {
                        CameraFramePolicy.channelError(fragment)?.let { postFatal(it); return }
                        val command = fragment.toByteArray(Charsets.UTF_8)
                        delivered = true
                        mainHandler.post {
                            try {
                                if (!stillCurrent(current)) return@post
                                val ad = frameAdmission(current)
                                val reply = ad?.let { activity.dispatchCameraFrameReply(it, command) }
                                if (reply == null) {
                                    lastFragment = null
                                } else {
                                    emitResult(reply.payload)
                                    if (reply.terminal) RustCameraAdapter.closeWithoutSnapshot()
                                }
                            } finally {
                                command.fill(0); analyzing.set(false)
                            }
                        }
                    }
                }
            } catch (_: Throwable) {
                if (!delivered) postFatal("camera_decode")
            } finally {
                if (!delivered) analyzing.set(false)
            }
        } finally {
            image.close()
        }
    }

    private fun postFatal(error: String) {
        if (Looper.myLooper() == Looper.getMainLooper()) fatal(error) else mainHandler.post { fatal(error) }
    }

    private fun fatal(error: String) {
        val current = lease ?: return
        val reason = when (error) {
            "camera_timeout" -> VaultFailureCode.EXPIRED
            "camera_resource_limit" -> VaultFailureCode.RESOURCE_LIMIT
            "camera_permission", "camera_unavailable" -> VaultFailureCode.UNAVAILABLE
            else -> VaultFailureCode.NATIVE
        }
        if (current.purpose == CameraPurpose.UNIFIED) {
            admission?.let { activity.failUnifiedCamera(it, reason) }
        }
        // A bad QR, decoder error or failed start is an ordinary work failure.
        // Only a failed physical close may latch a cleanup fault.
        RustCameraAdapter.reportEvent(
            LifecycleEvent.CAMERA_WORK_FAILED, current.cameraId, cameraFailureFacts(error),
        )
        if (current.purpose != CameraPurpose.UNIFIED) emitResult(errorResponse(error))
    }

    private fun emitStandaloneError(error: String) {
        if (disposed) return
        emitResult(errorResponse(error))
    }

    private fun emitResult(response: ByteArray) {
        if (disposed) return
        try {
            channel.invokeMethod(RESULT_METHOD, response)
        } catch (_: Exception) { }
    }

    private fun errorResponse(error: String): ByteArray =
        JSONObject().put("ok", false).put("error", error).toString().toByteArray(Charsets.UTF_8)

    override fun dispose() {
        if (disposed) return
        disposed = true
        val current = lease
        if (current != null) {
            RustCameraAdapter.reportDisposed(current.cameraId, 0)
        } else {
            RustCameraAdapter.detach(this)
        }
        previewObserver?.let { previewView.previewStreamState.removeObserver(it) }
        previewObserver = null
        try { channel.setMethodCallHandler(null) } catch (_: Exception) { }
    }

    fun pauseTorchForFocus() = torch.pauseTorch()
    fun republishTorchForFocus() = torch.republishTorch {
        previewView.previewStreamState.value?.let(::previewStreamChanged)
    }

    private companion object {
        const val VIEW_CHANNEL_PREFIX = "com.keplr.vizor.vault/qr-camera"
        const val START_METHOD = "start"
        const val STOP_METHOD = "stop"
        const val RESULT_METHOD = "result"
    }
}
