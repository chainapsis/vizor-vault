package com.keplr.vizor.vault

import android.app.Instrumentation
import android.graphics.ImageFormat
import android.graphics.Rect
import android.media.Image
import android.os.Bundle
import android.os.Looper
import android.view.ViewGroup
import android.widget.FrameLayout
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageInfo
import androidx.camera.core.ImageProxy
import androidx.camera.core.impl.TagBundle
import androidx.camera.core.impl.utils.ExifData
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer
import java.security.SecureRandom
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import org.json.JSONObject

/**
 * Production QrCameraView + real Rust device cases. Frames enter at the
 * production ImageAnalysis analyzer; the test never substitutes the host,
 * adapter, bridge or Rust library.
 */
internal class CameraViewDeviceLane(
    private val instrumentation: Instrumentation,
    private val activity: E2EMainActivity,
) {
    private class CapturingResult : MethodChannel.Result {
        val replied = AtomicBoolean(false)
        val value = AtomicReference<Any?>()
        val errorCode = AtomicReference<String?>()
        val errorMessage = AtomicReference<String?>()
        val errorDetails = AtomicReference<Any?>()
        override fun success(result: Any?) { value.set(result); replied.set(true) }
        override fun error(code: String, message: String?, details: Any?) {
            errorCode.set(code); errorMessage.set(message); errorDetails.set(details); replied.set(true)
        }
        override fun notImplemented() { errorCode.set("not_implemented"); replied.set(true) }
    }

    private class OutboundMessenger : BinaryMessenger {
        val handlers = mutableMapOf<String, BinaryMessenger.BinaryMessageHandler>()
        val events = mutableListOf<Pair<String, Any?>>()
        val results = mutableListOf<String>()
        override fun send(channel: String, message: ByteBuffer?) = send(channel, message, null)
        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {
            val copy = checkNotNull(message).duplicate()
            copy.rewind()
            val call = StandardMethodCodec.INSTANCE.decodeMethodCall(copy)
            synchronized(this) {
                if (call.method == "result") {
                    val bytes = call.arguments as? ByteArray
                    results += if (bytes != null) bytes.toString(Charsets.UTF_8) else call.arguments.toString()
                } else {
                    events += call.method to call.arguments
                }
            }
            callback?.reply(StandardMethodCodec.INSTANCE.encodeSuccessEnvelope(null).apply { flip() })
        }
        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) {
            synchronized(this) { if (handler == null) handlers.remove(channel) else handlers[channel] = handler }
        }
        fun invoke(channel: String, method: String, args: Any?) {
            val handler = synchronized(this) { handlers[channel] } ?: error("No handler for $channel")
            val encoded = StandardMethodCodec.INSTANCE.encodeMethodCall(MethodCall(method, args))
            encoded.flip()
            handler.onMessage(encoded) { }
        }
    }

    private class ViewHandle(
        val viewId: Int,
        val view: QrCameraView,
        val messenger: OutboundMessenger,
    )

    private val matrices: Map<String, Pair<Int, String>> by lazy {
        val raw = instrumentation.context.assets.open("camera-view-qr.json")
            .bufferedReader(Charsets.UTF_8).use { it.readText() }
        val cases = JSONObject(raw).getJSONObject("cases")
        cases.keys().asSequence().associateWith { name ->
            val item = cases.getJSONObject(name)
            item.getInt("size") to item.getString("modules")
        }
    }
    private val accountMessenger = OutboundMessenger()
    private var nextViewId = 9100
    private val views = mutableListOf<ViewHandle>()

    fun run(caseName: String) {
        check(instrumentation.context.checkSelfPermission(android.Manifest.permission.CAMERA) ==
            android.content.pm.PackageManager.PERMISSION_GRANTED) { "Camera permission was not granted" }
        mainNow {
            val field = MainActivity::class.java.getDeclaredField("accountChannel")
                .apply { isAccessible = true }
            field.set(activity, MethodChannel(accountMessenger, "com.keplr.vizor.vault/native"))
        }
        when (caseName) {
            "unified_address_start_to_result" -> unifiedAddressStartToResult()
            "direct_address_check" -> directAddressCheck()
            "direct_signing_scan_hidden_ack" -> directSigningScanHiddenAck()
            "multipart_request_scan_ready" -> multipartRequestScanReady()
            "ingress_opens_only_at_active" -> ingressOpensOnlyAtActive()
            "non_ascii_then_good_scan" -> nonAsciiThenGoodScan()
            "kelvin_then_good_scan" -> nonAsciiThenGoodScan("kelvin")
            "dotted_i_then_good_scan" -> nonAsciiThenGoodScan("dotted-i")
            "pause_frame_resume" -> resumeRefusedStart(checkPausedFrame = true)
            "failed_close_covered_fault" -> failedCloseCoveredFault()
            "second_scan_same_process" -> secondScanSameProcess()
            "resume_refused_start" -> resumeRefusedStart()
            else -> error("Unknown camera device case: $caseName")
        }
    }

    private fun mainNow(block: () -> Unit) {
        val failure = AtomicReference<Throwable?>()
        instrumentation.runOnMainSync { try { block() } catch (error: Throwable) { failure.set(error) } }
        failure.get()?.let { throw it }
    }

    private fun <T> mainValue(block: () -> T): T {
        val result = AtomicReference<Result<T>>()
        instrumentation.runOnMainSync { result.set(runCatching(block)) }
        return result.get().getOrThrow()
    }

    private fun await(what: String, timeoutMs: Long = 45_000, predicate: () -> Boolean) {
        val deadline = android.os.SystemClock.elapsedRealtime() + timeoutMs
        var last: Throwable? = null
        while (android.os.SystemClock.elapsedRealtime() < deadline) {
            if (runCatching(predicate).onFailure { last = it }.getOrDefault(false)) return
            Thread.sleep(25)
        }
        error("Timed out waiting for $what${last?.let { " (${it.javaClass.simpleName}: ${it.message})" } ?: ""}")
    }

    private fun randomId(): String =
        ByteArray(32).also(SecureRandom()::nextBytes).joinToString("") { "%02x".format(it) }

    private fun call(method: String, args: Any?, timeoutMs: Long = 30_000): CapturingResult {
        val result = CapturingResult()
        mainNow {
            check(activity.scanSession.handle(MethodCall(method, args), result)) { "Unhandled scan call $method" }
        }
        await("$method reply") { result.replied.get() }
        return result
    }

    private fun callMap(method: String, args: Any?): Map<*, *> {
        val result = call(method, args)
        result.errorCode.get()?.let { error("$method failed: $it ${result.errorMessage.get() ?: ""} ${result.errorDetails.get() ?: ""}") }
        return result.value.get() as? Map<*, *> ?: error("$method returned non-map ${result.value.get()}")
    }

    private fun createView(handle: String): ViewHandle {
        val viewId = nextViewId++
        val messenger = OutboundMessenger()
        val handleView = mainValue {
            val factory = QrCameraViewFactory(activity, messenger)
            val view = factory.create(activity, viewId, mapOf("handle" to handle)) as QrCameraView
            activity.addContentView(view.view, FrameLayout.LayoutParams(160, 120))
            ViewHandle(viewId, view, messenger)
        }
        check(mainValue { RustCameraAdapter.activeLease?.cameraId } != null) { "Production view did not reserve a Rust camera" }
        views += handleView
        return handleView
    }

    private fun startView(handle: ViewHandle) {
        mainNow {
            handle.messenger.invoke(
                "com.keplr.vizor.vault/qr-camera/${handle.viewId}", "start", null,
            )
        }
        awaitCamera("running camera") {
            it.phase == CameraPhase.STREAMING && it.actions == 0
        }
    }

    private fun awaitCamera(what: String, predicate: (CameraSnapshot) -> Boolean) {
        await(what, 45_000) { predicate(mainValue { RustCameraAdapter.currentSnapshot() }) }
    }

    private fun analyzer(view: QrCameraView): ImageAnalysis.Analyzer =
        QrCameraView::class.java.getDeclaredField("analyzer")
            .apply { isAccessible = true }.get(view) as ImageAnalysis.Analyzer

    private var nextInjectionTimestamp = 1L

    private fun analyzing(view: QrCameraView): AtomicBoolean =
        QrCameraView::class.java.getDeclaredField("analyzing")
            .apply { isAccessible = true }.get(view) as AtomicBoolean

    private fun lastAcceptedFrameTimestamp(view: QrCameraView): Long =
        QrCameraView::class.java.getDeclaredField("lastAcceptedFrameTimestamp")
            .apply { isAccessible = true }.getLong(view)

    private fun inject(handle: ViewHandle, matrixName: String) {
        val matrix = matrices[matrixName] ?: error("Missing QR fixture $matrixName")
        val deadline = android.os.SystemClock.elapsedRealtime() + 45_000
        while (android.os.SystemClock.elapsedRealtime() < deadline) {
            runCatching {
                await("analyzer idle before $matrixName", timeoutMs = 2_000) {
                    analyzing(handle.view).get() == false
                }
                val timestamp = nextInjectionTimestamp++
                val proxy = MatrixImageProxy(render(matrix.first, matrix.second), 640, 480, 0, timestamp)
                mainNow { analyzer(handle.view).analyze(proxy) }
                if (lastAcceptedFrameTimestamp(handle.view) == timestamp) {
                    await("analyzer idle after $matrixName", timeoutMs = 5_000) {
                        analyzing(handle.view).get() == false
                    }
                    return
                }
            }
            Thread.sleep(10)
        }
        error("Timed out injecting QR $matrixName: analyzer did not take the frame")
    }

    /** One analyzer pass without waiting for acceptance; used while ingress is fenced. */
    private fun attemptAnalyzerFrame(handle: ViewHandle, matrixName: String) {
        val matrix = matrices[matrixName] ?: error("Missing QR fixture $matrixName")
        val timestamp = nextInjectionTimestamp++
        val proxy = MatrixImageProxy(render(matrix.first, matrix.second), 640, 480, 0, timestamp)
        mainNow { analyzer(handle.view).analyze(proxy) }
        await("analyzer idle after $matrixName", timeoutMs = 5_000) {
            analyzing(handle.view).get() == false
        }
    }

    private fun render(size: Int, modules: String): ByteArray {
        val width = 640
        val height = 480
        val quiet = 4
        val scale = minOf(width / (size + quiet * 2), height / (size + quiet * 2)).coerceAtLeast(1)
        val side = (size + quiet * 2) * scale
        val left = (width - side) / 2 + quiet * scale
        val top = (height - side) / 2 + quiet * scale
        val plane = ByteArray(width * height) { 255.toByte() }
        for (y in 0 until size) for (x in 0 until size) {
            if (modules[y * size + x] != '1') continue
            for (dy in 0 until scale) for (dx in 0 until scale) {
                plane[(top + y * scale + dy) * width + left + x * scale + dx] = 0
            }
        }
        return plane
    }

    private fun awaitResult(handle: ViewHandle, index: Int, scan: String): JSONObject {
        await("$scan camera result ${index + 1}") {
            synchronized(handle.messenger) { handle.messenger.results.size > index }
        }
        val raw = synchronized(handle.messenger) { handle.messenger.results[index] }
        return JSONObject(raw)
    }

    private fun resultCount(handle: ViewHandle): Int = synchronized(handle.messenger) { handle.messenger.results.size }

    private fun awaitAccountEvent(method: String, predicate: (Map<*, *>) -> Boolean) {
        await("$method event") {
            synchronized(accountMessenger) {
                accountMessenger.events.any { (name, args) ->
                    name == method && args is Map<*, *> && predicate(args)
                }
            }
        }
    }

    private fun eventsNamed(method: String): List<Map<*, *>> = synchronized(accountMessenger) {
        accountMessenger.events.filter { it.first == method }.mapNotNull { it.second as? Map<*, *> }
    }

    private fun waitNoCamera(what: String = "camera release") {
        await(what, 30_000) {
            mainValue {
                RustCameraAdapter.activeLease == null && RustCameraAdapter.currentSnapshot().ticket == 0L
            }
        }
    }

    private fun assertClean() {
        check(!mainValue { AndroidVaultStorageGate.process.hasCleanupFault }) { "Storage gate has a cleanup fault" }
        check(!mainValue { activity.sharedSpends.hasCleanupFault || activity.unifiedScans.hasCleanupFault || activity.addressScans.hasCleanupFault }) {
            "A scan coordinator has a cleanup fault"
        }
    }

    private fun unifiedAddressStartToResult() {
        val id = randomId()
        val started = callMap("startUnifiedScan", mapOf("version" to 2, "id" to id, "purpose" to "any"))
        val handle = started["handle"] as String
        val generation = (started["generation"] as Number).toLong()
        val view = createView(handle)
        startView(view)
        inject(view, "address-rotated_external")
        awaitAccountEvent("unifiedScanEvent") {
            it["id"] == id && it["phase"] == "candidate"
        }
        val adopted = callMap("adoptUnifiedScan", mapOf("version" to 1, "id" to id, "handle" to handle, "generation" to generation))
        check(adopted["selection"] == "address") { "Unified address selection mismatch: $adopted" }
        val selected = (adopted["session"] as Map<*, *>)["handle"] as String
        check(selected != handle)
        callMap("acknowledgeUnifiedScanSelection", mapOf(
            "version" to 1, "id" to id, "handle" to handle, "generation" to generation,
            "selection" to "address", "selectedHandle" to selected,
        ))
        val verified = callMap("verifyVaultAddress", mapOf("version" to 1, "id" to id))
        val verification = verified["verification"] as Map<*, *>
        check(verification["address"] == matricesAddress("address-rotated_external"))
        val cancelled = callMap("cancelVaultAddressScan", mapOf("version" to 1, "id" to id))
        check(cancelled["status"] in setOf("revoked", "absent"))
        val hidden = callMap("acknowledgeScanPresentation", mapOf(
            "version" to 1, "id" to id, "handle" to selected, "selection" to "address",
        ))
        check(hidden["status"] == "hidden")
        val addressHidden = callMap("acknowledgeVaultAddressScanHidden", mapOf("version" to 1, "id" to id))
        check(addressHidden["status"] in setOf("closed", "absent"))
        waitNoCamera()
        assertClean()
    }

    private fun matricesAddress(name: String): String {
        val request = instrumentation.context.assets.open("camera-view-qr.json")
            .bufferedReader(Charsets.UTF_8).use { JSONObject(it.readText()) }
        return request.getJSONObject("cases").getJSONObject(name).getString("text")
    }

    private fun directAddressCheck(scan: String = "direct address") {
        val id = randomId()
        val started = callMap("startVaultAddressScan", mapOf("version" to 1, "id" to id))
        val handle = started["handle"] as String
        val view = createView(handle)
        startView(view)
        inject(view, "address-rotated_external")
        val accepted = awaitResult(view, 0, scan)
        check(accepted.optBoolean("ok") && accepted.optString("status") == "addressAccepted") { "Address start result: $accepted" }
        val verified = callMap("verifyVaultAddress", mapOf("version" to 1, "id" to id))
        val verification = verified["verification"] as Map<*, *>
        check(verification["address"] == matricesAddress("address-rotated_external"))
        val cancelled = callMap("cancelVaultAddressScan", mapOf("version" to 1, "id" to id))
        check(cancelled["status"] in setOf("revoked", "absent"))
        val hidden = callMap("acknowledgeVaultAddressScanHidden", mapOf("version" to 1, "id" to id))
        check(hidden["status"] in setOf("closed", "absent"))
        waitNoCamera()
        assertClean()
    }

    private fun directSigningScanHiddenAck() {
        val id = randomId()
        val started = callMap("startSigningScan", mapOf("version" to 1, "id" to id))
        val handle = started["handle"] as String
        val view = createView(handle)
        startView(view)
        for (index in 0..5) {
            inject(view, "request-$index")
            val reply = awaitResult(view, index, "direct signing frame $index")
            check(reply.optBoolean("ok")) { "Signing frame $index failed: $reply" }
            check(reply.optString("status") == if (index == 5) "preflightComplete" else "incomplete") {
                "Signing frame $index status: $reply"
            }
        }
        awaitAccountEvent("sharedSpendEvent") {
            it["id"] == id && it["phase"] == "scanReady"
        }
        val acknowledged = callMap("acknowledgeSigningScanHidden", mapOf("version" to 1, "id" to id, "handle" to handle))
        check(acknowledged["outcome"] == "reviewed") { "Hidden acknowledgement: $acknowledged" }
        val ownerId = acknowledged["ownerId"] as String
        val terminated = callMap("terminateSigningOperation", mapOf("version" to 1, "id" to ownerId))
        check(terminated["status"] in setOf("closed", "absent"))
        waitNoCamera()
        assertClean()
    }

    private fun multipartRequestScanReady() {
        val id = randomId()
        val started = callMap("startUnifiedScan", mapOf("version" to 2, "id" to id, "purpose" to "any"))
        val handle = started["handle"] as String
        val generation = (started["generation"] as Number).toLong()
        val view = createView(handle)
        startView(view)
        inject(view, "request-0")
        awaitAccountEvent("unifiedScanEvent") { it["id"] == id && it["phase"] == "candidate" }
        val adopted = callMap("adoptUnifiedScan", mapOf("version" to 1, "id" to id, "handle" to handle, "generation" to generation))
        check(adopted["selection"] == "request") { "Unified request selection: $adopted" }
        val selected = (adopted["session"] as Map<*, *>)["handle"] as String
        callMap("acknowledgeUnifiedScanSelection", mapOf(
            "version" to 1, "id" to id, "handle" to handle, "generation" to generation,
            "selection" to "request", "selectedHandle" to selected,
        ))
        for (index in 1..5) {
            inject(view, "request-$index")
            val reply = awaitResult(view, index - 1, "multipart request frame $index")
            check(reply.optBoolean("ok")) { "Request frame $index failed: $reply" }
            if (index == 5) check(reply.optString("status") == "preflightComplete") { "Last frame: $reply" }
        }
        await("selected request scanReady") {
            val state = callMap("readSelectedScanState", mapOf("version" to 1, "id" to id, "handle" to selected))
            state["phase"] == "scanReady"
        }
        val acknowledged = callMap("acknowledgeSigningScanHidden", mapOf(
            "version" to 1, "id" to id, "handle" to selected,
        ))
        check(acknowledged["outcome"] == "reviewed") { "Selected request review: $acknowledged" }
        val ownerId = acknowledged["ownerId"] as String
        val hidden = callMap("acknowledgeScanPresentation", mapOf(
            "version" to 1, "id" to id, "handle" to selected, "selection" to "request",
        ))
        check(hidden["status"] == "hidden")
        val terminated = callMap("terminateSigningOperation", mapOf("version" to 1, "id" to ownerId))
        check(terminated["status"] in setOf("closed", "absent"))
        waitNoCamera()
        assertClean()
    }

    private fun ingressOpensOnlyAtActive() {
        val id = randomId()
        val started = callMap("startUnifiedScan", mapOf("version" to 2, "id" to id, "purpose" to "any"))
        val handle = started["handle"] as String
        val generation = (started["generation"] as Number).toLong()
        val view = createView(handle)
        startView(view)
        inject(view, "request-0")
        awaitAccountEvent("unifiedScanEvent") { it["id"] == id && it["phase"] == "candidate" }
        val adopted = callMap("adoptUnifiedScan", mapOf("version" to 1, "id" to id, "handle" to handle, "generation" to generation))
        check(adopted["selection"] == "request") { "Unified request selection: $adopted" }
        val selected = (adopted["session"] as Map<*, *>)["handle"] as String
        awaitCamera("HANDOFF after REBIND") { it.phase == CameraPhase.HANDOFF && it.actions == 0 }
        val before = resultCount(view)
        val hintsBefore = eventsNamed("selectedScanStateChanged").size
        // HANDOFF: REBIND has run, but Dart has not acknowledged the selection.
        attemptAnalyzerFrame(view, "request-1")
        Thread.sleep(400)
        check(resultCount(view) == before) { "Selected tail result advanced while ingress was still fenced" }
        check(eventsNamed("selectedScanStateChanged").size == hintsBefore) {
            "Selected tail event advanced while ingress was still fenced"
        }
        check(mainValue { RustCameraAdapter.currentSnapshot().phase } != CameraPhase.ACTIVE) {
            "Camera became ACTIVE before selection was acknowledged"
        }
        callMap("acknowledgeUnifiedScanSelection", mapOf(
            "version" to 1, "id" to id, "handle" to handle, "generation" to generation,
            "selection" to "request", "selectedHandle" to selected,
        ))
        awaitCamera("ACTIVE after selection") { it.phase == CameraPhase.ACTIVE }
        for (index in 1..5) {
            inject(view, "request-$index")
            val reply = awaitResult(view, index - 1, "selected request frame $index")
            check(reply.optBoolean("ok")) { "Selected frame $index failed: $reply" }
            if (index == 5) check(reply.optString("status") == "preflightComplete") { "Last frame: $reply" }
        }
        await("selected request scanReady") {
            val state = callMap("readSelectedScanState", mapOf("version" to 1, "id" to id, "handle" to selected))
            state["phase"] == "scanReady"
        }
        val acknowledged = callMap("acknowledgeSigningScanHidden", mapOf(
            "version" to 1, "id" to id, "handle" to selected,
        ))
        check(acknowledged["outcome"] == "reviewed") { "Selected request review: $acknowledged" }
        val ownerId = acknowledged["ownerId"] as String
        val hidden = callMap("acknowledgeScanPresentation", mapOf(
            "version" to 1, "id" to id, "handle" to selected, "selection" to "request",
        ))
        check(hidden["status"] == "hidden")
        val terminated = callMap("terminateSigningOperation", mapOf("version" to 1, "id" to ownerId))
        check(terminated["status"] in setOf("closed", "absent"))
        waitNoCamera()
        assertClean()
    }

    private fun nonAsciiThenGoodScan(matrix: String = "non-ascii") {
        val id = randomId()
        val started = callMap("startSigningScan", mapOf("version" to 1, "id" to id))
        val handle = started["handle"] as String
        val view = createView(handle)
        startView(view)
        inject(view, matrix)
        val refused = awaitResult(view, 0, "non-ascii refusal")
        check(!refused.optBoolean("ok") && refused.optString("error") == "camera_invalid_frame") { "Bad frame result: $refused" }
        awaitCamera("ordinary camera close without cleanup fault") {
            it.phase == CameraPhase.NONE && it.fault == CameraFault.NONE
        }
        assertClean()
        val cancelled = callMap("cancelSigningScan", mapOf("version" to 1, "id" to id, "handle" to handle))
        check(cancelled["status"] in setOf("revoked", "absent"))
        waitNoCamera()
        // A good address scan still works in the same process after the bad QR.
        directAddressCheck("good scan after non-ascii")
    }

    private fun failedCloseCoveredFault() {
        val id = randomId()
        val started = callMap("startVaultAddressScan", mapOf("version" to 1, "id" to id))
        val handle = started["handle"] as String
        val view = createView(handle)
        startView(view)
        val cameraId = mainValue { RustCameraAdapter.activeLease?.cameraId ?: error("No active camera") }
        // Make the real CameraX provider fail unbind by giving it an uninitialized repository.
        mainNow {
            val implClass = Class.forName("androidx.camera.lifecycle.LifecycleCameraProviderImpl")
            val impl = implClass.getDeclaredConstructor().apply { isAccessible = true }.newInstance()
            val providerClass = Class.forName("androidx.camera.lifecycle.ProcessCameraProvider")
            val provider = providerClass.getDeclaredConstructor(implClass)
                .apply { isAccessible = true }.newInstance(impl)
            QrCameraView::class.java.getDeclaredField("cameraProvider")
                .apply { isAccessible = true }.set(view.view, provider)
        }
        inject(view, "address-rotated_external")
        await("covered cleanup fault") {
            val snapshot = mainValue {
                CameraSnapshot.decode(NativeBridge.cameraSnapshot(cameraId))
            } ?: error("Camera snapshot unavailable")
            snapshot.fault == CameraFault.CLEANUP && snapshot.phase == CameraPhase.CLEANUP_FAULT
        }
        check(mainValue { RustCameraAdapter.activeLease?.cameraId } == cameraId)
        check(mainValue { activity.scanSession.currentCapture?.hasCleanupFault } == true)
        check(mainValue { RustCameraAdapter.closeFailureReportCount } == 1) {
            "failed close reported cleanup fault more than once"
        }
        val attemptsAtFault = mainValue { RustCameraAdapter.closeAttemptCount }
        check(attemptsAtFault >= 1) { "failed close did not attempt physical close" }
        await("first delayed close retry") {
            mainValue { RustCameraAdapter.closeAttemptCount } >= attemptsAtFault + 1
        }
        await("second delayed close retry") {
            mainValue { RustCameraAdapter.closeAttemptCount } >= attemptsAtFault + 2
        }
        val attempts = mainValue { RustCameraAdapter.closeAttemptCount }
        val reports = mainValue { RustCameraAdapter.closeFailureReportCount }
        val firstGap = mainValue { RustCameraAdapter.firstCloseRetryGapMs }
        check(reports == 1) { "failed close reported cleanup fault $reports times" }
        check(attempts >= 2) { "failed close did not retry" }
        check(firstGap >= 50) { "close retry ran without delay: ${firstGap}ms" }
        check(mainValue { RustCameraAdapter.activeLease?.cameraId } == cameraId)
        // The one report must not recurse or crash the main thread.
        Thread.sleep(300)
        check(mainValue { RustCameraAdapter.closeFailureReportCount } == 1) {
            "failed close repeated its cleanup fault report"
        }
    }


    private fun resumeRefusedStart(checkPausedFrame: Boolean = false) {
        val id = randomId()
        val started = callMap("startUnifiedScan", mapOf("version" to 2, "id" to id, "purpose" to "any"))
        val handle = started["handle"] as String
        val generation = (started["generation"] as Number).toLong()
        val view = createView(handle)
        mainNow { instrumentation.callActivityOnPause(activity) }
        await("activity paused") { !mainValue { activity.foregroundNow() } }
        // Dart's start reaches the view while the Activity is paused; Rust
        // refuses it without a foreground fact and keeps the slot RESERVED.
        mainNow {
            view.messenger.invoke("com.keplr.vizor.vault/qr-camera/${view.viewId}", "start", null)
        }
        await("paused start refusal keeps reservation") {
            val snapshot = mainValue { RustCameraAdapter.currentSnapshot() }
            snapshot.phase == CameraPhase.RESERVED && snapshot.actions == 0
        }
        if (checkPausedFrame) {
            val count = resultCount(view)
            val prior = lastAcceptedFrameTimestamp(view.view)
            attemptAnalyzerFrame(view, "request-0")
            check(lastAcceptedFrameTimestamp(view.view) == prior)
            check(resultCount(view) == count)
        }
        // Returning to foreground must resend START with FOREGROUND and reach
        // the running camera instead of spinning in CAMERA_CHANGED.
        mainNow { instrumentation.callActivityOnResume(activity) }
        check(mainValue { activity.foregroundNow() }) { "Activity did not return to foreground" }
        awaitCamera("resumed start reaches streaming") {
            it.phase == CameraPhase.STREAMING && it.actions == 0
        }
        if (checkPausedFrame) {
            inject(view, "request-0")
            awaitAccountEvent("unifiedScanEvent") { it["id"] == id && it["phase"] == "candidate" }
        }
        val command = mapOf("version" to 1, "id" to id, "handle" to handle, "generation" to generation)
        val cancelled = callMap("cancelUnifiedScan", command)
        check(cancelled["status"] in setOf("revoked", "absent"))
        val hidden = callMap("acknowledgeUnifiedScanCancelledHidden", command)
        check(hidden["status"] in setOf("closed", "absent"))
        waitNoCamera()
        assertClean()
    }

    private fun secondScanSameProcess() {
        unifiedAddressStartToResult()
        directAddressCheck()
        unifiedAddressStartToResult()
    }

    private class MatrixImageProxy(
        bytes: ByteArray,
        private val imageWidth: Int,
        private val imageHeight: Int,
        rotation: Int,
        private val timestamp: Long = 0L,
    ) : ImageProxy {
        private var bounds = Rect(0, 0, imageWidth, imageHeight)
        private var closed = false
        private val yBuffer = ByteBuffer.allocateDirect(bytes.size).apply { put(bytes); rewind() }
        private val plane = object : ImageProxy.PlaneProxy {
            override fun getRowStride() = imageWidth
            override fun getPixelStride() = 1
            override fun getBuffer(): ByteBuffer = yBuffer.duplicate()
        }
        private val info = object : ImageInfo {
            override fun getTagBundle(): TagBundle = TagBundle.emptyBundle()
            override fun getTimestamp(): Long = this@MatrixImageProxy.timestamp
            override fun getRotationDegrees() = rotation
            override fun populateExifData(builder: ExifData.Builder) = Unit
        }
        override fun close() { closed = true }
        override fun getCropRect(): Rect = Rect(bounds)
        override fun setCropRect(rect: Rect?) {
            check(!closed)
            bounds = rect?.let(::Rect) ?: Rect(0, 0, imageWidth, imageHeight)
        }
        override fun getFormat() = ImageFormat.YUV_420_888
        override fun getHeight() = imageHeight
        override fun getWidth() = imageWidth
        override fun getPlanes(): Array<ImageProxy.PlaneProxy> = arrayOf(plane)
        override fun getImageInfo(): ImageInfo = info
        override fun getImage(): Image? = null
    }
}
