package com.chainapsis.seal

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.view.View
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

// This excluded source set substitutes decoded QR frames only. Flutter, native
// custody, camera admission, Rust review and hidden-frame cleanup remain real.
internal class E2EReviewCaptures {
    private val records = mutableListOf<JSONObject>()
    @Synchronized fun begin(handle: String): Int {
        check(records.size < 5)
        records.add(JSONObject().put("handle", handle).put("responses", JSONArray()))
        return records.lastIndex
    }
    @Synchronized fun response(index: Int, bytes: ByteArray, final: Boolean) {
        check(bytes.size in 1..128 * 1024)
        val record = records[index]
        val responses = record.getJSONArray("responses")
        check(responses.length() < 128)
        val parsed = JSONObject(bytes.toString(Charsets.UTF_8))
        check(parsed.getString("handle") == record.getString("handle"))
        responses.put(parsed)
        if (final) record.put("final", parsed)
    }
    @Synchronized fun frameResult(index: Int, ordinal: Int, bytes: ByteArray) {
        check(bytes.size in 1..128 * 1024 && ordinal in 1..128)
        val record = records[index]
        val results = record.optJSONArray("frameResults") ?: JSONArray().also {
            record.put("frameResults", it)
        }
        check(results.length() < 128)
        val result = JSONObject().put("ordinal", ordinal)
        val parsed = runCatching { JSONObject(bytes.toString(Charsets.UTF_8)) }.getOrNull()
        if (parsed == null) {
            result.put("shape", "invalid_json")
        } else {
            result.put(
                "handleMatches",
                parsed.opt("handle") is String && parsed.optString("handle") == record.getString("handle"),
            )
            when (val ok = parsed.opt("ok")) {
                is Boolean -> {
                    result.put("ok", ok)
                    val field = if (ok) "status" else "error"
                    val value = parsed.opt(field)
                    val boundedCode = value is String && value.length in 1..64 &&
                        value.all { it == '_' || it in 'a'..'z' || it in 'A'..'Z' }
                    if (boundedCode) result.put(field, value)
                    else result.put("shape", "invalid_$field")
                }
                else -> result.put("shape", "invalid_ok")
            }
        }
        results.put(result)
    }
    @Synchronized fun snapshot() = JSONArray(records.map { JSONObject(it.toString()) })
}

internal class E2ESharedSpendStops {
    private val records = mutableListOf<JSONObject>()
    @Synchronized fun stopped(handle: String, wasRunning: Boolean, confirmed: Boolean) {
        check(records.size < 8)
        records.add(JSONObject().put("handle", handle).put("wasRunning", wasRunning)
            .put("confirmed", confirmed))
    }
    @Synchronized fun snapshot() = JSONArray(records.map { JSONObject(it.toString()) })
}

internal class E2EUnifiedCaptures {
    private val records = mutableListOf<JSONObject>()
    private var first: String? = null
    private var nativeOperation: Any? = null

    fun begin(activity: E2EMainActivity, fragment: String) {
        check(records.size < 8)
        // Rejected owners are finalized by instrumentation before another owner starts.
        check(first == null && nativeOperation == null)
        first = fragment
        nativeOperation = checkNotNull(activity.unifiedOperationForObservation())
        val authorized = activity.checkSelfPermission(android.Manifest.permission.CAMERA) ==
            android.content.pm.PackageManager.PERMISSION_GRANTED
        check(authorized)
        records.add(JSONObject().put("cameraAuthorized", authorized).put("neutralFragments", 1))
    }

    fun stopped(wasRunning: Boolean) {
        check(wasRunning)
        val record = records.last()
        check(!record.has("closedCount"))
        record.put("closedCount", 1).put("stopEvidence", "CLOSED")
    }

    private fun field(name: String): Any? = checkNotNull(nativeOperation).let { operation ->
        operation.javaClass.getDeclaredField(name).apply { isAccessible = true }.get(operation)
    }

    fun selectedTail(activity: E2EMainActivity, handle: String, frames: List<String>): List<String> {
        val prefix = first
        if (prefix == null) {
            val retained = activity.signingRoundRuntimeDiagnostic()
            check(retained.getBoolean("ownerPresent") && retained.getBoolean("responsePresent") &&
                retained.getBoolean("stagePresent"))
            return frames
        }
        check(frames.first() == prefix)
        check(field("selectedHandle") == handle && field("phase").toString() == "HANDOFF")
        check(field("cameraRetired") == true && field("frame") == null)
        val record = records.last()
        check(record.getInt("closedCount") == 1)
        record.put("hiddenAdoptionObserved", true).put("selection", field("selection"))
            .put("selectedTailFirstOrdinal", 2).put("selectedTailCount", frames.size - 1)
            .put("firstFragmentReinjected", false)
        first = null; nativeOperation = null
        return frames.drop(1)
    }

    fun completeAddress() {
        check(first != null && field("selection") == "address")
        check(field("phase").toString() == "HANDOFF" && field("frame") == null && field("cameraRetired") == true)
        records.last().put("hiddenAdoptionObserved", true).put("selection", "address")
            .put("firstFragmentReinjected", false)
        first = null; nativeOperation = null
    }

    fun completeRejected(activity: E2EMainActivity) {
        check(!activity.unifiedRuntimeDiagnostic().getBoolean("ownerPresent"))
        records.last().put("retiredWithoutSelection", true)
        first = null; nativeOperation = null
    }

    fun unsupported() {
        check(field("lastGuidance") == ("unsupported_qr" to null))
        records.last().put("unsupportedObserved", true)
    }
    fun snapshot() = JSONArray(records.map { JSONObject(it.toString()) })
}

internal class E2EAddressCaptures {
    private val records = mutableListOf<JSONObject>()
    private val sequence = listOf("rotated_external", "rotated_external", "internal_change", "other_account")
    @Synchronized fun begin(activity: E2EMainActivity, handle: String, name: String? = null): Pair<Int, String> {
        check(records.size < sequence.size)
        val fixture = activity.assets.open("native-vault/receive-qr-decoded.json").use {
            JSONObject(it.readBytes().toString(Charsets.UTF_8))
        }
        check(fixture.getString("schema") == "seal.receive-qr-decoded.v1" && fixture.getBoolean("syntheticOnly"))
        val cases = fixture.getJSONArray("cases")
        check(cases.length() == 6)
        val item = (0 until cases.length()).map { cases.getJSONObject(it) }
            .single { it.getString("name") == (name ?: sequence[records.size]) }
        records.add(JSONObject().put("handle", handle).put("name", item.getString("name"))
            .put("address", item.getString("address")).put("stopped", false))
        return records.lastIndex to item.getString("address")
    }
    @Synchronized fun stopped(index: Int) { check(!records[index].getBoolean("stopped")); records[index].put("stopped", true) }
    @Synchronized fun snapshot() = JSONArray(records.map { JSONObject(it.toString()) })
}

internal class E2EReviewQrViewFactory(
    private val activity: E2EMainActivity,
    private val messenger: BinaryMessenger,
    private val captures: E2EReviewCaptures,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val map = args as? Map<*, *>
        val handle = map?.get("handle") as? String
        check(map?.size == 1 && handle != null)
        val admission = activity.reserveCamera(viewId, handle) ?: error("Camera admission rejected")
        val view = E2EReviewQrView(activity, messenger, viewId, admission, captures)
        check(activity.attachCamera(admission, view::closeForLifecycle,
            if (admission.purpose == CameraPurpose.UNIFIED) view::stopForUnifiedTransfer else null,
            if (admission.purpose == CameraPurpose.UNIFIED) view::freezeForUnifiedTransfer else null))
        return view
    }
}

internal class E2EReviewQrView(
    private val activity: E2EMainActivity,
    messenger: BinaryMessenger,
    viewId: Int,
    private val admission: CameraAdmission,
    private val captures: E2EReviewCaptures,
) : PlatformView {
    private val surface = E2ERasterPreview(activity, admission, activity.previewHandoffEvidence)
    private val channel = MethodChannel(messenger, "com.chainapsis.seal/qr-camera/$viewId")
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val capture = if (activity.intakeBudgetInput == null && activity.byteBoundaryInput == null && admission.purpose in setOf(CameraPurpose.REQUEST_REVIEW, CameraPurpose.SHARED_SPEND))
        captures.begin(admission.handle) else -1
    private val addressInput = if (admission.purpose == CameraPurpose.RECEIVE_ADDRESS ||
        (admission.purpose == CameraPurpose.UNIFIED && activity.unifiedAddressFixture != null))
        activity.addressCaptures.begin(activity, admission.handle, activity.unifiedAddressFixture) else null
    private val sourceFrames: List<String> = if (addressInput != null) listOf(addressInput.second) else
        activity.byteBoundaryInput?.frames ?: activity.intakeBudgetInput?.let { input -> List(input.attempts, input::frame) }
            ?: activity.twoAppRequestFrames?.toList() ?: activity.assets.open(
            when {
                activity.sourcePartBoundaryScenario != null ->
                    "source-part-boundary/${checkNotNull(activity.sourcePartBoundaryScenario).fixtureName}/frames.json"
                activity.appFaultScenario != null ->
                    "app-faults/signer/${checkNotNull(activity.appFaultScenario).fixtureName}/frames.json"
                activity.intent.getBooleanExtra("vaultIndependentBatch", false) ->
                    "independent-batch-native-vault/request-frames.json"
                activity.intent.getBooleanExtra("vaultMultipleRecipient", false) ->
                    "multiple-recipient-native-vault/request-frames.json"
                activity.intent.getStringExtra("vaultSharedRouteCase") != null -> {
                    val case = checkNotNull(activity.intent.getStringExtra("vaultSharedRouteCase"))
                    check(case in setOf(
                        "linked-ordinary-shielded-parent-testnet",
                        "linked-ordinary-transparent-parent-testnet",
                        "ordinary-transparent-external-testnet",
                        "shield-ephemeral-testnet",
                    ))
                    "transparent-operations/$case/request-frames.json"
                }
                activity.intent.getStringExtra("vaultNativeImmediateCase") != null -> {
                    val case = checkNotNull(activity.intent.getStringExtra("vaultNativeImmediateCase"))
                    check(case in setOf(
                        "test-immediate-3",
                        "test-immediate-17",
                        "main-immediate-3",
                        "main-immediate-17",
                    ))
                    "native-immediate-producer/$case/request-frames.json"
                }
                activity.intent.getStringExtra("vaultNativeCorpusCase") != null -> {
                    val case = checkNotNull(activity.intent.getStringExtra("vaultNativeCorpusCase"))
                    check(case in setOf(
                        "testnet-maximum-no-change",
                        "testnet-ordinary",
                        "testnet-self-payment",
                        "mainnet-maximum-no-change",
                        "mainnet-ordinary",
                        "mainnet-self-payment",
                    ))
                    "native-producer-roundtrip/$case/request-frames.json"
                }
                activity.intent.getStringExtra("vaultNativeProducerProfile") != null -> {
                    val profile = checkNotNull(activity.intent.getStringExtra("vaultNativeProducerProfile"))
                    check(profile in setOf(
                        "maximum-no-change",
                        "ordinary",
                        "self-payment",
                    ))
                    "native-vault-producer/$profile/request-frames.json"
                }
                else -> "native-vault/request-frames.json"
            }
        ).use {
            val bytes = it.readBytes()
            check(bytes.size in 1..96 * 1024)
            val encoded = bytes.toString(Charsets.UTF_8)
            val array = if (encoded.trimStart().startsWith("[")) {
                JSONArray(encoded)
            } else {
                JSONObject(encoded).getJSONArray("frames")
            }
            check(array.length() in 1..if (activity.sourcePartBoundaryScenario == null) 128 else 129)
            List(array.length()) { index -> array.getString(index).also { frame ->
                check(frame.length in 1..2048 && CameraFramePolicy.fragmentError(frame) == null)
            } }
        }
    private val frames = if (admission.purpose == CameraPurpose.SHARED_SPEND)
        activity.unifiedCaptures.selectedTail(activity, admission.handle, sourceFrames) else sourceFrames
    private var unifiedStop: Result<CameraStopEvidence>? = null
    private var started = false
    private var syntheticCameraRunning = false
    @Volatile private var closed = false
    private val stopCounted = AtomicBoolean()

    init {
        activity.intakeBudgetCapture?.begin(admission.handle)
        activity.byteBoundaryCapture?.begin(admission.handle)
        if (activity.appFaultScenario != null) {
            activity.registerAppFaultCamera(admission, frames.first())
        }
        channel.setMethodCallHandler { call, result ->
            check(call.arguments == null)
            when (call.method) {
                "start" -> {
                    result.success(null)
                    if (!started && !closed) {
                        started = true
                        if (activity.hasBoundaryDiagnostics) {
                            activity.appFaultCounters.cameraStarts.incrementAndGet()
                        }
                        syntheticCameraRunning = true
                        surface.whenSyntheticPresented {
                            if (!closed && activity.isCameraActive(admission)) {
                                check(activity.observeSelectedPreview(admission, surface.view))
                                if (!activity.shouldPauseAppFaultFrames()) submit(0)
                            }
                        }
                    }
                }
                "stop" -> { stop(); result.success(null) }
                else -> result.notImplemented()
            }
        }
    }

    override fun getView(): View = surface.view

    private fun submit(index: Int) {
        if (closed) return
        if (admission.purpose == CameraPurpose.UNIFIED) {
            check(index == 0)
            main.post {
                if (closed || !activity.isCameraActive(admission)) return@post
                activity.unifiedCaptures.begin(activity, frames.first())
                // Raw decoded bytes enter only the production native unified gate.
                if (!activity.acceptUnifiedCamera(admission, frames.first().toByteArray(Charsets.US_ASCII))) {
                    activity.unifiedCaptures.unsupported()
                }
            }
            return
        }
        if (addressInput != null) {
            main.post {
                if (closed || !activity.isCameraActive(admission)) return@post
                check(activity.acceptAddressCamera(admission, addressInput.second))
                closed = true
                worker.shutdown()
                // This excluded adapter has no sensor. It acknowledges its
                // own stopped state through the production native owner gate.
                check(activity.confirmAddressCameraStopped(admission))
                activity.addressCaptures.stopped(addressInput.first)
                val response = JSONObject().put("ok", true).put("handle", admission.handle)
                    .put("status", "addressAccepted").toString().encodeToByteArray()
                channel.invokeMethod("result", response, object : MethodChannel.Result {
                    override fun success(result: Any?) { response.fill(0) }
                    override fun error(code: String, message: String?, details: Any?) { response.fill(0); stop() }
                    override fun notImplemented() { response.fill(0); stop() }
                })
            }
            return
        }
        worker.execute {
            if (closed || !activity.isCameraActive(admission)) return@execute
            // This excluded length probe reaches the JNI bound directly. Normal
            // camera input is rejected by CameraFramePolicy before native dispatch.
            val payload = if (activity.intakeBudgetInput?.nativeLengthProbe == true) {
                check(admission.purpose == CameraPurpose.SHARED_SPEND)
                frames[index].encodeToByteArray()
            } else checkNotNull(
                CameraFramePolicy.nativePayload(admission.purpose, admission.handle, frames[index]),
            )
            if (activity.hasBoundaryDiagnostics) {
                activity.appFaultCounters.deliveredFrames.incrementAndGet()
            }
            val response = try { activity.dispatchCameraFrame(admission, payload) }
                finally { payload.fill(0) }
            response?.let { recordFrameResult(index + 1, it) }
            activity.intakeBudgetCapture?.response(checkNotNull(response))
            activity.byteBoundaryCapture?.response(checkNotNull(response))
            val boundaryErrorCaptured = response?.let { bytes ->
                if (activity.sourcePartBoundaryScenario == null) false
                else JSONObject(bytes.toString(Charsets.UTF_8)).let { parsed ->
                    if (parsed.getBoolean("ok")) false
                    else true.also { recordResponse(bytes, true) }
                }
            } ?: false
            main.post {
                if (closed || response == null) {
                    response?.fill(0)
                    return@post
                }
                val parsed = JSONObject(response.toString(Charsets.UTF_8))
                check(parsed.getString("handle") == admission.handle)
                if (!parsed.getBoolean("ok")) {
                    if (!boundaryErrorCaptured) recordResponse(response, true)
                    response.fill(0)
                    markStopped()
                    closed = true
                    syntheticCameraRunning = false
                    worker.shutdown()
                    val rejected = parsed.toString().encodeToByteArray()
                    channel.invokeMethod("result", rejected, object : MethodChannel.Result {
                        override fun success(result: Any?) { rejected.fill(0) }
                        override fun error(code: String, message: String?, details: Any?) {
                            rejected.fill(0)
                        }
                        override fun notImplemented() { rejected.fill(0) }
                    })
                    return@post
                }
                val sharedFinal = admission.purpose == CameraPurpose.SHARED_SPEND &&
                    parsed.getString("status") == "preflightComplete"
                val admitted = if (sharedFinal) {
                    activity.vaultBusyAtSharedPreflight = activity.nativeVault.isBusy
                    activity.acceptSharedSpendPreflight(admission)
                } else {
                    activity.isCameraActive(admission)
                }
                if (!admitted) {
                    response.fill(0)
                    return@post
                }
                val final = parsed.has("review") || sharedFinal
                if (sharedFinal) {
                    check(index == frames.lastIndex)
                    val wasRunning = syntheticCameraRunning
                    syntheticCameraRunning = false
                    main.post {
                        if (closed || !activity.acceptSharedSpendPreflight(admission)) {
                            response.fill(0)
                            return@post
                        }
                        val confirmed = activity.confirmSharedSpendCameraStopped(admission)
                        activity.vaultBusyAfterSharedCameraStop = activity.nativeVault.isBusy
                        markStopped()
                        activity.sharedSpendStops.stopped(admission.handle, wasRunning, confirmed)
                        check(confirmed)
                        closed = true
                        worker.shutdown()
                        val accepted = JSONObject(response.toString(Charsets.UTF_8))
                            .put("status", "sharedSpendAccepted").toString().encodeToByteArray()
                        response.fill(0)
                        recordResponse(accepted, false)
                        channel.invokeMethod("result", accepted, object : MethodChannel.Result {
                            override fun success(result: Any?) { accepted.fill(0) }
                            override fun error(code: String, message: String?, details: Any?) { accepted.fill(0); stop() }
                            override fun notImplemented() { accepted.fill(0); stop() }
                        })
                    }
                    return@post
                } else if (final) {
                    check(index == frames.lastIndex && activity.completeCamera(admission, response))
                    closed = true
                    worker.shutdown()
                } else check(index < frames.lastIndex && parsed.getString("status") in setOf("incomplete", "duplicate"))
                recordResponse(response, final)
                channel.invokeMethod("result", response, object : MethodChannel.Result {
                    override fun success(result: Any?) {
                        response.fill(0)
                        if (!final && !closed) submit(index + 1)
                    }
                    override fun error(code: String, message: String?, details: Any?) {
                        response.fill(0)
                        stop()
                    }
                    override fun notImplemented() { response.fill(0); stop() }
                })
            }
        }
    }

    private fun recordResponse(bytes: ByteArray, final: Boolean) {
        if (activity.intakeBudgetInput == null && activity.byteBoundaryInput == null) captures.response(capture, bytes, final)
    }

    private fun recordFrameResult(ordinal: Int, bytes: ByteArray) {
        if (activity.intakeBudgetInput == null && activity.byteBoundaryInput == null) {
            captures.frameResult(capture, ordinal, bytes)
        }
    }

    fun freezeForUnifiedTransfer(): Boolean = !closed && activity.freezeUnifiedPreview(admission, surface.view)

    fun stopForUnifiedTransfer(completion: (Result<CameraStopEvidence>) -> Unit) {
        check(Looper.myLooper() == Looper.getMainLooper())
        unifiedStop?.let { completion(it); return }
        val wasRunning = syntheticCameraRunning
        closeForLifecycle()
        val evidence = if (wasRunning) CameraStopEvidence.CLOSED else CameraStopEvidence.NEVER_STARTED
        if (wasRunning) {
            activity.unifiedCaptures.stopped(true)
            addressInput?.let { activity.addressCaptures.stopped(it.first) }
        }
        val stopped = Result.success(evidence)
        unifiedStop = stopped
        main.post { completion(stopped) }
    }

    fun closeForLifecycle() {
        surface.closeSynthetic()
        markStopped()
        closed = true
        syntheticCameraRunning = false
        worker.shutdown()
    }

    private fun stop() {
        activity.releaseCamera(admission)
        closeForLifecycle()
    }

    private fun markStopped() {
        if (started && stopCounted.compareAndSet(false, true) &&
            (activity.hasBoundaryDiagnostics)) {
            activity.appFaultCounters.cameraStops.incrementAndGet()
        }
    }

    override fun dispose() {
        channel.setMethodCallHandler(null)
        stop()
    }
}
