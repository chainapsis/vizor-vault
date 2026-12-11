package com.keplr.vizor.vault

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import android.util.Size
import android.view.View
import android.widget.FrameLayout
import java.lang.ref.WeakReference
import java.util.concurrent.Executor
import java.util.concurrent.ThreadFactory
import com.google.common.util.concurrent.ListenableFuture
import androidx.camera.core.CameraSelector
import androidx.camera.core.Camera
import androidx.camera.core.CameraState
import androidx.camera.core.TorchState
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
                if (admission.purpose == CameraPurpose.UNIFIED) view::stopForUnifiedTransfer else null)) {
            view.rejectStale()
        }
        return view
    }
}

internal class QrCameraView(
    private val activity: MainActivity,
    messenger: BinaryMessenger,
    private val viewId: Int,
    private val handle: String?,
    private val admission: CameraAdmission?,
) : PlatformView, CaptureFrameActor, CaptureWorkerWaiter, ScanCaptureResources {
    private val previewView =
        PreviewView(activity).apply {
            scaleType = PreviewView.ScaleType.FILL_CENTER
            implementationMode = PreviewView.ImplementationMode.COMPATIBLE
        }
    private val channel = MethodChannel(messenger, "$VIEW_CHANNEL_PREFIX/$viewId")
    private val mainHandler = Handler(Looper.getMainLooper())
    private val host = FrameLayout(activity).apply {
        setBackgroundColor(android.graphics.Color.rgb(0x23, 0x28, 0x28))
        addView(previewView, FrameLayout.LayoutParams(-1, -1))
    }
    private val captureRecord = admission?.let { activity.createCaptureRecord(it, this) }
    private var previewObserver: Observer<PreviewView.StreamState>? = null
    private var firstVideoFrameObserved = false
    private var firstVideoFrameSent = false
    @Volatile private var presentationConsumerEpoch = captureRecord?.consumerEpoch ?: 1L
    @Volatile private var disposed = false
    private var captureUse: AndroidVaultStorageGate.Use? = null
    private var startupDebt: ScanCaptureRecord.Debt? = null
    private var endpoint: CaptureCallbackEndpoint? = null
    private var workerLease: CallbackDispatchManager.Lease? = null
    private val frameDebt = ThreadLocal<ScanCaptureRecord.Debt>()
    private var providerPending = false
    private var finalStopObserver: AutoCloseable? = null
    // Only the admitted serial image worker initializes or uses the decoder.
    private val decoder by lazy(LazyThreadSafetyMode.NONE) { QrFrameDecoder() }
    private val analyzing = AtomicBoolean(false)
    private var cameraProvider: ProcessCameraProvider? = null
    private var camera: Camera? = null
    private var torchObserver: Observer<Int>? = null
    private var lastTorchState: Pair<Boolean, Boolean>? = null
    // Closed by transient inactivity or focus loss; only a foreground, focused,
    // presentable republish reopens it. Focus loss alone keeps canUseTorch true.
    private var torchFenced = false
    private var addressOpenObserver: AutoCloseable? = null
    private var addressCameraOpened = false
    private var preview: Preview? = null
    private var analysis: ImageAnalysis? = null
    @Volatile private var lastFragment: String? = null
    private var startRequested = false
    private var startupError: String? = null
    private var closed = false
    private var unifiedBindingAttempted = false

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
                "setTorch" -> setTorch(call.arguments, result)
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

    override fun getView(): View = host

    private fun start() {
        if (closed || admission == null || handle == null) return
        val record = captureRecord ?: run { rejectStale(); return }
        if (callbackManager.hasAdmissionFault) { record.failCleanup(); return }
        startupDebt = record.admit(ScanCaptureDebt.STARTUP, record.consumerEpoch) ?: return
        captureUse = activity.acquireCaptureUse(record) ?: run { startupDebt?.close(); startupDebt = null; record.failCleanup(); return }
        startWithWorker()
    }

    override fun onWorkerAvailable() { startWithWorker() }

    private fun startWithWorker() {
        val admission = admission ?: return
        val record = captureRecord ?: return
        if (closed || startupDebt?.canRun != true) { startupDebt?.close(); startupDebt = null; return }
        if (callbackManager.hasAdmissionFault) { record.failCleanup(); return }
        val lease = callbackManager.acquire(this) ?: return
        workerLease = lease
        endpoint = CaptureCallbackEndpoint(record.source.admission.token, record.consumerEpoch, record, this, lease)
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
        val providerFuture = try { ProcessCameraProvider.getInstance(activity) }
        catch (_: Throwable) { startupDebt?.close(); startupDebt = null; fatal("camera_unavailable"); return }
        providerPending = true
        registerCaptureProviderListener(providerFuture, CaptureProviderDelivery(this, record, startupDebt!!, providerFuture),
            ContextCompat.getMainExecutor(activity), record)
    }

    internal fun providerAvailable(providerFuture: ListenableFuture<ProcessCameraProvider>) {
        val record = captureRecord ?: return
        val admission = admission ?: return
        try {
            if (closed || startupDebt?.canRun != true || !activity.isCameraActive(admission)) return
            val provider = providerFuture.get()
            observePreviewFrames()
            val localPreview = Preview.Builder().build().also { it.setSurfaceProvider(previewView.surfaceProvider) }
            val localAnalysis = ImageAnalysis.Builder().setResolutionSelector(
                ResolutionSelector.Builder().setResolutionStrategy(ResolutionStrategy(Size(1280, 720),
                    ResolutionStrategy.FALLBACK_RULE_CLOSEST_HIGHER_THEN_LOWER))
                    .setAspectRatioStrategy(AspectRatioStrategy.RATIO_16_9_FALLBACK_AUTO_STRATEGY).build())
                .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST).build().also {
                    val receiver = endpoint ?: throw VaultFailure(VaultFailureCode.STORAGE)
                    it.setAnalyzer(receiver, receiver)
                }
            cameraProvider = provider; preview = localPreview; analysis = localAnalysis
            unifiedBindingAttempted = true
            camera = provider.bindToLifecycle(activity, CameraSelector.DEFAULT_BACK_CAMERA, localPreview, localAnalysis)
            observeTorch()
            if (admission.purpose == CameraPurpose.RECEIVE_ADDRESS) {
                val state = camera!!.cameraInfo.cameraState
                val observer = CaptureOpenedObserver(this)
                addressOpenObserver = AutoCloseable { state.removeObserver(observer) }
                state.observeForever(observer)
            }
        } catch (_: Throwable) { fatal("camera_unavailable") }
        finally {
            providerPending = false; startupDebt = null
            if (closed && camera == null) {
                if (!unifiedBindingAttempted) record.observeCameraClosed(record.source) else record.failCleanup()
            }
        }
    }

    internal fun cameraOpened() { addressCameraOpened = true }

    internal fun observePreviewFrames() {
        check(Looper.myLooper() == Looper.getMainLooper())
        if (closed || disposed || firstVideoFrameSent || previewObserver != null) return
        val recipient = WeakReference(this)
        val observer = Observer<PreviewView.StreamState> { state -> recipient.get()?.previewStreamChanged(state) }
        previewObserver = observer
        // COMPATIBLE STREAMING is the actual visible-preview signal. Observe
        // before binding, never substitute provider OPEN or decoded fragments.
        previewView.previewStreamState.observeForever(observer)
    }

    private fun previewStreamChanged(state: PreviewView.StreamState) {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            val recipient = WeakReference(this)
            mainHandler.post { recipient.get()?.previewStreamChanged(state) }
            return
        }
        if (state != PreviewView.StreamState.STREAMING || closed || disposed || firstVideoFrameSent) return
        val record = captureRecord ?: return
        val physical = admission ?: return
        if (activity.cameraPreviewPresentation(record, physical, viewId) == null) return
        firstVideoFrameObserved = true
        publishFirstVideoFrame()
    }

    private fun publishFirstVideoFrame() {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            val recipient = WeakReference(this)
            mainHandler.post { recipient.get()?.publishFirstVideoFrame() }
            return
        }
        if (!firstVideoFrameObserved || firstVideoFrameSent || closed || disposed) return
        if (previewView.previewStreamState.value != PreviewView.StreamState.STREAMING) return
        val record = captureRecord ?: return
        val physical = admission ?: return
        if (!activity.canPublishCameraPreview(record, physical, viewId, presentationConsumerEpoch)) return
        try {
            channel.invokeMethod("firstVideoFrame", mapOf("version" to 1, "viewId" to viewId))
            firstVideoFrameSent = true
        } catch (_: Exception) {
            // An uncertain metadata delivery never retries or affects the capture owner.
            firstVideoFrameObserved = false
        }
        removePreviewObserver()
        publishTorchState()
    }

    private fun canUseTorch(): Boolean {
        val record = captureRecord ?: return false
        val physical = admission ?: return false
        return !closed && !disposed && firstVideoFrameSent &&
            activity.canPublishCameraPreview(record, physical, viewId, presentationConsumerEpoch)
    }

    private fun observeTorch() {
        val bound = camera ?: return
        // CameraX owns the flash for this bound camera; no separate camera is opened.
        try { bound.cameraControl.enableTorch(false) } catch (_: Exception) { }
        val recipient = WeakReference(this)
        val observer = Observer<Int> { recipient.get()?.publishTorchState() }
        torchObserver = observer
        bound.cameraInfo.torchState.observeForever(observer)
    }

    /**
     * The fence reopens only for a foreground (in canUseTorch), uncovered and
     * focused view, whether on republish, the first frame or a state change.
     * While it stays closed, no availability is shown that setTorch would refuse.
     */
    private fun torchPresentable(): Boolean {
        if (!canUseTorch()) return false
        if (torchFenced && activity.hasWindowFocus()) torchFenced = false
        return !torchFenced
    }

    private fun publishTorchState() {
        if (!torchPresentable()) return
        val bound = camera ?: return
        val available = bound.cameraInfo.hasFlashUnit()
        val enabled = available && bound.cameraInfo.torchState.value == TorchState.ON
        val state = available to enabled
        if (lastTorchState == state) return
        lastTorchState = state
        try {
            channel.invokeMethod("torchState", mapOf("version" to 1, "viewId" to viewId,
                "available" to available, "enabled" to enabled))
        } catch (_: Exception) { lastTorchState = null }
    }

    private fun setTorch(argument: Any?, result: MethodChannel.Result) {
        if (argument !is Boolean) {
            result.error("invalid_argument", "setTorch takes a boolean.", null)
            return
        }
        val bound = camera
        if (torchFenced || !canUseTorch() || bound == null) {
            result.error("camera_inactive", null, null)
            return
        }
        if (!bound.cameraInfo.hasFlashUnit()) {
            result.error("torch_unavailable", null, null)
            return
        }
        try {
            val change = bound.cameraControl.enableTorch(argument)
            val recipient = WeakReference(this)
            change.addListener({
                try {
                    change.get()
                    recipient.get()?.publishTorchState()
                    result.success(null)
                } catch (_: Exception) { result.error("torch_unavailable", null, null) }
            }, ContextCompat.getMainExecutor(activity))
        } catch (_: Exception) { result.error("torch_unavailable", null, null) }
    }

    /** Like iOS on resign: turn the torch off and publish nothing until [republishTorch]. */
    override fun pauseTorch() {
        if (Looper.myLooper() != Looper.getMainLooper() || closed) return
        torchFenced = true
        val bound = camera ?: return
        lastTorchState = null
        try { bound.cameraControl.enableTorch(false) } catch (_: Exception) { }
    }

    /** The preview gate drops state changes while covered; report the current fact. */
    override fun republishTorch() {
        if (Looper.myLooper() != Looper.getMainLooper() || closed || disposed) return
        lastTorchState = null
        // The first STREAMING update may have arrived behind the global cover.
        // Recheck its current native owner before restoring preview/torch metadata.
        previewView.previewStreamState.value?.let(::previewStreamChanged)
        publishTorchState()
    }

    private fun closeTorch() {
        val bound = camera ?: return
        torchObserver?.let { bound.cameraInfo.torchState.removeObserver(it) }
        torchObserver = null
        // Request OFF before unbinding; CameraX also turns the torch off on unbind.
        try { bound.cameraControl.enableTorch(false) } catch (_: Exception) { }
        if (lastTorchState != null && !disposed) {
            try {
                channel.invokeMethod("torchState", mapOf("version" to 1, "viewId" to viewId,
                    "available" to false, "enabled" to false))
            } catch (_: Exception) { /* Torch metadata never blocks capture cleanup. */ }
        }
        lastTorchState = null
    }

    private fun removePreviewObserver() {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            val recipient = WeakReference(this)
            mainHandler.post { recipient.get()?.removePreviewObserver() }
            return
        }
        previewObserver?.let { previewView.previewStreamState.removeObserver(it) }
        previewObserver = null
    }

    override fun rebindConsumer(record: ScanCaptureRecord, previous: Long, next: Long): Boolean {
        if (record !== captureRecord || closed || endpoint?.rebindConsumerEpoch(previous, next) != true) return false
        // The neutral first-frame delivery has drained; the same actor can now
        // decode selected fragments after the ACK opens its new epoch.
        analyzing.set(false)
        presentationConsumerEpoch = next
        publishFirstVideoFrame()
        return true
    }

    override fun cleanupFailed(record: ScanCaptureRecord) { activity.captureCleanupFailed(record) }

    fun rejectStale() {
        startupError = "camera_stale"
        if (startRequested) {
            mainHandler.post { emitStandaloneError("camera_stale") }
        }
    }

    override fun onFrame(image: androidx.camera.core.ImageProxy, workerDebt: ScanCaptureRecord.Debt) {
        frameDebt.set(workerDebt)
        try { analyze(image) } finally { frameDebt.remove() }
    }

    private fun analyze(image: androidx.camera.core.ImageProxy) {
        val localAdmission = admission?.let(activity::currentCameraConsumer)
        val localHandle = localAdmission?.handle
        // A neutral candidate can only freeze a preview already presented to the user.
        if (localAdmission?.purpose == CameraPurpose.UNIFIED &&
            previewView.previewStreamState.value != PreviewView.StreamState.STREAMING) {
            return
        }
        if (closed || localAdmission == null || localHandle == null ||
            !activity.isCameraActive(localAdmission) || !analyzing.compareAndSet(false, true)
        ) {
            return
        }
        var releaseAfterAnalyze = true
        var addressCandidate: String? = null
        var unifiedCandidate: ByteArray? = null
        try {
            val fragment = CameraFramePolicy.lowercaseUr(decoder.decode(image) ?: return)
            if (fragment == lastFragment) return
            lastFragment = fragment
            if (localAdmission.purpose == CameraPurpose.UNIFIED) {
                // Bound before encoding. The owned first-frame buffer remains
                // Kotlin/JNI-only and is never a PlatformView channel result.
                if (fragment.length > CameraFramePolicy.MAX_FRAGMENT_BYTES) {
                    postFrame(CameraDeliveryKind.FATAL, localAdmission, error = "camera_resource_limit")
                } else if (fragment.any { it.code > 127 }) {
                    postFrame(CameraDeliveryKind.UNSUPPORTED, localAdmission)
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
            // An unadmitted frame (for example during transient inactivity) is
            // not a decoded duplicate; let the same fragment retry after resume.
            val response = activity.dispatchCameraFrame(localAdmission, command) ?: run { lastFragment = null; return }
            releaseAfterAnalyze = false
            handleNativeResponse(response)
        } catch (_: Throwable) {
            releaseAfterAnalyze = false
            fatal("camera_decode")
        } finally {
            addressCandidate?.let { deliverAddressCandidate(localAdmission, it) }
            unifiedCandidate?.let { bytes -> postFrame(CameraDeliveryKind.UNIFIED, localAdmission!!, bytes = bytes) }
            if (releaseAfterAnalyze) analyzing.set(false)
        }
    }

    private fun deliverAddressCandidate(admission: CameraAdmission, text: String) {
        postFrame(CameraDeliveryKind.ADDRESS, admission, text = text)
    }

    private fun handleNativeResponse(response: ByteArray) {
        val localAdmission = admission?.let(activity::currentCameraConsumer) ?: return
        val localHandle = localAdmission.handle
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
            else -> fatal("camera_native")
        }
    }

    private fun deliverNativeError(admission: CameraAdmission, response: ByteArray) =
        postFrame(CameraDeliveryKind.NATIVE_ERROR, admission, bytes = response)
    private fun deliverProgress(admission: CameraAdmission, response: ByteArray) =
        postFrame(CameraDeliveryKind.PROGRESS, admission, bytes = response)
    private fun deliverSharedPreflight(admission: CameraAdmission, response: ByteArray) =
        postFrame(CameraDeliveryKind.PREFLIGHT, admission, bytes = response)

    private fun postFrame(kind: CameraDeliveryKind, admission: CameraAdmission,
        bytes: ByteArray? = null, text: String? = null, error: String? = null) {
        val record = captureRecord ?: run { bytes?.fill(0); return }
        val parent = frameDebt.get()
        val debt = (if (parent != null) parent.child(ScanCaptureDebt.MAIN)
            else record.admit(ScanCaptureDebt.MAIN, record.consumerEpoch)) ?: run { bytes?.fill(0); return }
        val delivery = CameraFrameDelivery(this, record, debt, CameraDelivery(kind, admission, bytes, text, error))
        if (!mainHandler.post(delivery)) { debt.failCapture(); bytes?.fill(0); debt.close() }
    }

    internal fun receiveFrame(delivery: CameraDelivery) {
        val admission = delivery.admission
        if (delivery.kind != CameraDeliveryKind.FATAL && (closed || !activity.isCameraActive(admission) && delivery.kind != CameraDeliveryKind.PREFLIGHT)) {
            // Transient inactivity keeps this camera; a frame dropped here was never
            // processed, so the same static QR must be read again after resume.
            if (!closed) lastFragment = null
            analyzing.set(false); return
        }
        when (delivery.kind) {
            CameraDeliveryKind.UNIFIED -> {
                val bytes = delivery.takeBytes() ?: return
                if (!activity.acceptUnifiedCamera(admission, bytes)) { bytes.fill(0); lastFragment = null; analyzing.set(false) }
            }
            CameraDeliveryKind.UNSUPPORTED -> { activity.unsupportedUnifiedCamera(admission); analyzing.set(false) }
            CameraDeliveryKind.ADDRESS -> {
                if (!addressCameraOpened) { lastFragment = null; analyzing.set(false); return }
                if (!activity.acceptAddressCamera(admission, delivery.text!!)) { analyzing.set(false); return }
                captureRecord?.close { outcome ->
                    if (outcome.isSuccess && activity.confirmAddressCameraStopped(admission))
                        emitResult(JSONObject().put("ok", true).put("handle", admission.handle)
                            .put("status", "addressAccepted").toString().encodeToByteArray())
                }
            }
            CameraDeliveryKind.PROGRESS -> emitResult(delivery.bytes!!)
            CameraDeliveryKind.NATIVE_ERROR -> { activity.cancelCamera(admission); closeLocalCamera(); emitResult(delivery.bytes!!) }
            CameraDeliveryKind.PREFLIGHT -> {
                if (!activity.acceptSharedSpendPreflight(admission)) { analyzing.set(false); return }
                val bytes = delivery.takeBytes() ?: return
                captureRecord?.close { outcome ->
                    try {
                        if (outcome.isSuccess && activity.confirmSharedSpendCameraStopped(admission)) emitResult(bytes)
                    } finally { bytes.fill(0) }
                }
            }
            CameraDeliveryKind.FATAL -> receiveFatal(delivery.error!!, admission)
        }
    }

    private fun fatal(error: String) {
        val record = captureRecord ?: return
        val source = admission?.let(activity::currentCameraConsumer) ?: return
        val reason = when (error) {
            "camera_timeout" -> VaultFailureCode.EXPIRED
            "camera_resource_limit" -> VaultFailureCode.RESOURCE_LIMIT
            "camera_permission", "camera_unavailable" -> VaultFailureCode.UNAVAILABLE
            else -> VaultFailureCode.NATIVE
        }
        record.noteFailure(reason)
        record.selectedBinding?.let { record.selectedMailbox?.failure(it, "error", reason) }
        if (Looper.myLooper() == Looper.getMainLooper()) receiveFatal(error, source)
        else postFrame(CameraDeliveryKind.FATAL, source, error = error)
    }

    private fun receiveFatal(error: String, source: CameraAdmission? = admission?.let(activity::currentCameraConsumer)) {
        val record = captureRecord ?: return
        val local = source ?: return
        val reason = record.failure ?: VaultFailureCode.NATIVE
        activity.cancelCaptureConsumer(record, local, reason)
        closeLocalCamera()
        if (local.purpose != CameraPurpose.UNIFIED && record.selectedBinding == null) emitResult(errorResponse(error))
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
            CameraChannelReceipt(analyzing),
        )
    }

    override fun dispose() {
        disposed = true
        removePreviewObserver()
        channel.setMethodCallHandler(null)
        stopLocal()
    }

    private fun stopLocal() {
        val record = captureRecord
        if (record != null) record.close {} else { admission?.let(activity::releaseCamera); closed = true }
    }

    fun closeForLifecycle() {
        captureRecord?.let { if (!it.closedAndDrained) it.revokePending(); it.close {} } ?: run { closed = true }
    }

    fun stopForUnifiedTransfer(completion: (Result<CameraStopEvidence>) -> Unit) {
        val record = captureRecord
        if (record == null) {
            completion(if (unifiedBindingAttempted) Result.failure(VaultFailure(VaultFailureCode.STORAGE))
                else Result.success(CameraStopEvidence.NEVER_STARTED))
            return
        }
        record.close { outcome -> completion(outcome.map {
            if (unifiedBindingAttempted) CameraStopEvidence.CLOSED else CameraStopEvidence.NEVER_STARTED
        }) }
    }

    private fun closeLocalCamera() {
        captureRecord?.close {} ?: run { closed = true }
    }

    override fun stop(record: ScanCaptureRecord) {
        if (record !== captureRecord) { record.failCleanup(); return }
        if (Looper.myLooper() != Looper.getMainLooper()) {
            if (!mainHandler.post(CaptureCleanupDelivery(this, record, false))) record.failCleanup()
            return
        }
        stopCaptureOnMain(record)
    }

    internal fun stopCaptureOnMain(record: ScanCaptureRecord) {
        if (record !== captureRecord || closed) return
        closed = true
        closeTorch()
        removePreviewObserver()
        callbackManager.withdrawWaiter(this)
        previewView.visibility = View.INVISIBLE
        record.observeConcealed(record.source)
        endpoint?.retire()
        if (endpoint == null) workerLease?.retire()
        record.observeEndpointRetired(record.source)
        addressOpenObserver?.close(); addressOpenObserver = null
        mainHandler.removeCallbacks(timeout)
        val state = camera?.cameraInfo?.cameraState
        try {
            analysis?.clearAnalyzer()
            preview?.setSurfaceProvider(null)
            val useCases = listOfNotNull(preview, analysis)
            if (useCases.isNotEmpty()) cameraProvider?.unbind(*useCases.toTypedArray())
            record.observeUnbound(record.source)
        } catch (_: Throwable) { record.failCleanup(); return }
        if (state != null) {
            val observer = CaptureClosedObserver(record)
            finalStopObserver = AutoCloseable { state.removeObserver(observer) }
            state.observeForever(observer)
        } else if (!providerPending && !unifiedBindingAttempted) {
            record.observeCameraClosed(record.source)
        } else if (!providerPending) record.failCleanup()
        if (!providerPending) { startupDebt?.close(); startupDebt = null }
    }

    override fun appWorkDrained(record: ScanCaptureRecord) {
        if (!mainHandler.post(CaptureCleanupDelivery(this, record, true))) record.failCleanup()
    }

    internal fun finishAppWork(record: ScanCaptureRecord) {
        if (record !== captureRecord || !closed) { record.failCleanup(); return }
        try {
            finalStopObserver?.close(); finalStopObserver = null
            channel.setMethodCallHandler(null)
            record.observeChannelRetired(record.source)
            captureUse?.close(); captureUse = null
            record.observeCaptureUseClosed(record.source)
        } catch (_: Throwable) { record.failCleanup() }
    }

    override fun releasePresentation(record: ScanCaptureRecord) {
        check(Looper.myLooper() == Looper.getMainLooper())
        check(record === captureRecord && record.closedAndDrained)
        host.removeAllViews()
        preview = null; analysis = null; cameraProvider = null; camera = null
        endpoint = null; workerLease = null; lastFragment = null
    }

    private fun errorResponse(error: String): ByteArray =
        JSONObject().put("ok", false).put("error", error).toString().toByteArray(Charsets.UTF_8)

    private companion object {
        val callbackManager = CallbackDispatchManager(
            Executor { task -> Handler(Looper.getMainLooper()).post(task) },
            ThreadFactory { task -> Thread(task, "vault-camera-callback") },
        )
        const val VIEW_CHANNEL_PREFIX = "com.keplr.vizor.vault/qr-camera"
        const val START_METHOD = "start"
        const val STOP_METHOD = "stop"
        const val RESULT_METHOD = "result"
    }
}

/** Framework observers and queued cleanup carry only weak exact-capture recipients. */
private class CaptureClosedObserver(record: ScanCaptureRecord) : Observer<CameraState> {
    private val recordRef = WeakReference(record)
    override fun onChanged(value: CameraState) {
        if (value.type == CameraState.Type.CLOSED) recordRef.get()?.let { it.observeCameraClosed(it.source) }
    }
}

private class CaptureCleanupDelivery(actor: QrCameraView, record: ScanCaptureRecord, private val finalizer: Boolean) : Runnable {
    private val actorRef = WeakReference(actor)
    private val recordRef = WeakReference(record)
    override fun run() {
        val record = recordRef.get() ?: return
        val actor = record.promoteResources(actorRef) ?: run { record.failCleanup(); return }
        if (finalizer) actor.finishAppWork(record) else actor.stopCaptureOnMain(record)
    }
}

internal class CaptureProviderDelivery(actor: QrCameraView, record: ScanCaptureRecord,
    private val debt: ScanCaptureRecord.Debt, private val future: ListenableFuture<ProcessCameraProvider>) : Runnable {
    private val actorRef = WeakReference(actor)
    private val recordRef = WeakReference(record)
    override fun run() {
        try {
            val record = recordRef.get() ?: throw VaultFailure(VaultFailureCode.STORAGE)
            val actor = record.promoteResources(actorRef) ?: run { record.failCleanup(); return }
            actor.providerAvailable(future)
        } finally { debt.close() }
    }
}

/** A throwing registration is not proof that its already-admitted callback was discarded. */
internal fun registerCaptureProviderListener(future: ListenableFuture<ProcessCameraProvider>, listener: Runnable,
    executor: Executor, record: ScanCaptureRecord) {
    try { future.addListener(listener, executor) }
    catch (_: Throwable) { record.failCleanup() }
}

private class CaptureOpenedObserver(actor: QrCameraView) : Observer<CameraState> {
    private val actorRef = WeakReference(actor)
    override fun onChanged(value: CameraState) {
        if (value.type == CameraState.Type.OPEN) actorRef.get()?.cameraOpened()
    }
}

internal enum class CameraDeliveryKind { UNIFIED, UNSUPPORTED, ADDRESS, PROGRESS, NATIVE_ERROR, PREFLIGHT, FATAL }
internal class CameraDelivery(val kind: CameraDeliveryKind, val admission: CameraAdmission,
    var bytes: ByteArray? = null, val text: String? = null, val error: String? = null) {
    fun takeBytes(): ByteArray? = bytes.also { bytes = null }
    fun erase() { bytes?.fill(0); bytes = null }
}

private class CameraFrameDelivery(actor: QrCameraView, record: ScanCaptureRecord, private val debt: ScanCaptureRecord.Debt,
    private val delivery: CameraDelivery) : Runnable {
    private val actorRef = WeakReference(actor)
    private val recordRef = WeakReference(record)
    override fun run() {
        try {
            val actor = if (delivery.kind == CameraDeliveryKind.FATAL) recordRef.get()?.promoteResources(actorRef)
                else debt.promoteActor(actorRef)
            if (actor != null) actor.receiveFrame(delivery)
            else if (debt.canRun) debt.failCapture()
        } catch (_: Throwable) { debt.failCapture() }
        finally { delivery.erase(); debt.close() }
    }
}

private class CameraChannelReceipt(private val analyzing: AtomicBoolean) : MethodChannel.Result {
    override fun success(result: Any?) { analyzing.set(false) }
    override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) { analyzing.set(false) }
    override fun notImplemented() { analyzing.set(false) }
}
