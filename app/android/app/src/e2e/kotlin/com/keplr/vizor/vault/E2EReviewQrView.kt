package com.keplr.vizor.vault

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
import java.lang.ref.WeakReference
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

// Bounds excluded test evidence only. Repeated public-fixture signing can
// complete 63 captures in one process; product intake budgets are unchanged.
private const val MAX_RECORDED_SYNTHETIC_CAPTURES = 64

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
        check(records.size < MAX_RECORDED_SYNTHETIC_CAPTURES)
        records.add(JSONObject().put("handle", handle).put("wasRunning", wasRunning)
            .put("confirmed", confirmed))
    }
    @Synchronized fun snapshot() = JSONArray(records.map { JSONObject(it.toString()) })
}

internal class E2EUnifiedCaptures(
    private val readSelected: (Long, String, String) -> Map<String, Any?> = E2ESelectedMailbox::read,
) {
    private data class AddressRelease(
        val source: ScanCaptureSource,
        val selectedHandle: String,
        val consumerEpoch: Long,
        val phase: String,
        val neutralFrameWasNull: Boolean,
    )
    private val records = mutableListOf<JSONObject>()
    // Value metadata only: never keep the released capture, operation or Activity alive.
    private val addressReleases = mutableMapOf<Int, AddressRelease>()
    private var activeRecord: ScanCaptureRecord? = null
    private var activeEvidence: JSONObject? = null
    private var firstFragment: String? = null
    private var nativeOperation: Any? = null
    private val sourcePartGate = Any()
    private val sourcePartRecords = mutableListOf<JSONObject>()
    private var activeSourceParts: JSONObject? = null

    fun sourcePartsSnapshot(): JSONArray = synchronized(sourcePartGate) {
        JSONArray(sourcePartRecords.map { JSONObject(it.toString()) })
    }

    private fun sourcePartRebound(activity: E2EMainActivity, record: ScanCaptureRecord, consumer: CameraAdmission) {
        synchronized(sourcePartGate) {
            val item = activeSourceParts ?: return
            check(record === activeRecord)
            val source = record.source
            check(consumer.handle == record.currentHandle && consumer.handle != source.handle &&
                consumer.token == source.admission.token &&
                consumer.viewId == source.admission.viewId &&
                consumer.generation == source.admission.generation &&
                consumer.purpose == CameraPurpose.REQUEST_REVIEW &&
                record.consumerEpoch == consumer.generation)
            val ticket = checkNotNull(activity.unifiedTicketForObservation(source.id, consumer.handle))
            val snapshot = readSelected(ticket, source.id, consumer.handle)
            check(snapshot["status"] == "snapshot" && snapshot["phase"] == "scanning" &&
                snapshot["revision"] == 1 && snapshot["consumed"] == false)
            val progress = snapshot["progress"] as Map<*, *>
            check(progress["uniqueFragments"] == 1)
            check(!item.has("neutral"))
            item.put("selectedHandle", consumer.handle)
                .put("selectedToken", consumer.token).put("selectedGeneration", consumer.generation)
                .put("selectedViewId", consumer.viewId).put("selectedRootGeneration", source.rootGeneration)
                .put("consumerEpoch", consumer.generation)
                .put("neutral", JSONObject(snapshot).put("ordinal", 1))
        }
    }

    fun sourcePartFrameResult(record: ScanCaptureRecord, ordinal: Int, bytes: ByteArray) {
        synchronized(sourcePartGate) {
            val item = activeSourceParts ?: return
            check(record === activeRecord && ordinal in 2..256 && bytes.size in 1..128 * 1024)
            val parsed = JSONObject(bytes.toString(Charsets.UTF_8))
            check(parsed.getString("handle") == item.getString("selectedHandle"))
            val results = item.getJSONArray("selectedTailResults")
            check(ordinal == results.length() + 2)
            val result = JSONObject().put("ordinal", ordinal)
                .put("handle", parsed.getString("handle")).put("ok", parsed.getBoolean("ok"))
            for (key in listOf("status", "error", "uniqueFragments", "expectedFragments")) {
                if (parsed.has(key)) result.put(key, parsed.get(key))
            }
            results.put(result)
        }
    }

    private fun sourcePartReleased(record: ScanCaptureRecord, snapshot: Map<String, Any?>?, closure: JSONArray) {
        val item = synchronized(sourcePartGate) {
            val evidence = activeSourceParts ?: return
            check(record === activeRecord)
            if (record.selectedBinding == null) {
                check(!evidence.has("neutral") && !evidence.has("selectedHandle"))
                evidence.put("neutral", JSONObject().put("ordinal", 1)
                    .put("failure", checkNotNull(record.failure).name.lowercase(Locale.ROOT)))
            } else {
                evidence.put("finalMailbox", JSONObject(checkNotNull(snapshot)))
            }
            evidence.put("syntheticLogicalClosureOrder", JSONArray(closure.toString()))
            activeSourceParts = null
            evidence
        }
        // Observe the real RELEASED state on the next Main turn without retaining
        // the released capture, its operation, Activity or native mailbox.
        val weakRecord = WeakReference(record)
        val source = record.source
        val gate = sourcePartGate
        Handler(Looper.getMainLooper()).post {
            val released = weakRecord.get()
            if (released != null && released.source == source) synchronized(gate) {
                item.put("captureClosedAndDrained", released.closedAndDrained)
                    .put("capturePresentationReleased", released.presentationReleased)
                    .put("captureCleanupFault", released.hasCleanupFault)
            }
            weakRecord.clear()
        }
    }

    fun viewCreated(admission: CameraAdmission) {
        if (admission.purpose == CameraPurpose.REQUEST_REVIEW) {
            val prior = records.lastOrNull()?.takeIf {
                it.optString("selection") == "request" && it.optBoolean("presentationReleased")
            }
            prior?.put("directRoundOriginDistinct", true)
                ?.put("directRoundPhysicalTokenDistinct", prior.optLong("physicalToken") != admission.token)
                ?.put("directRoundViewId", admission.viewId)
            return
        }
        if (admission.purpose != CameraPurpose.UNIFIED) return
        check(admission.purpose == CameraPurpose.UNIFIED)
        check(activeRecord == null && activeEvidence == null && firstFragment == null)
    }

    fun replacementAttempt(handle: String): Nothing {
        records.lastOrNull()?.put("replacementViewAttempted", true)?.put("replacementHandle", handle)
        error("Selected scan attempted to replace its physical camera view")
    }

    fun captureCreated(activity: E2EMainActivity, record: ScanCaptureRecord) {
        check(records.size < MAX_RECORDED_SYNTHETIC_CAPTURES)
        check(activeRecord == null && activeEvidence == null && firstFragment == null && nativeOperation == null)
        check(record.source.admission.purpose == CameraPurpose.UNIFIED)
        activeRecord = record
        nativeOperation = checkNotNull(activity.unifiedOperationForObservation())
        val authorized = activity.checkSelfPermission(android.Manifest.permission.CAMERA) ==
            android.content.pm.PackageManager.PERMISSION_GRANTED
        check(authorized)
        activeEvidence = JSONObject()
            .put("cameraAuthorized", authorized)
            .put("evidenceScope", "synthetic_logical_capture")
            .put("origin", "unified")
            .put("neutralFragments", 0)
            .put("physicalToken", record.source.admission.token)
            .put("physicalGeneration", record.source.admission.generation)
            .put("physicalViewId", record.source.admission.viewId)
            .put("sourceHandle", record.source.handle)
            .put("viewCount", 1)
            .put("bindCount", 1)
            .put("startCount", 0)
            .put("replacementViewAttempted", false)
            .also(records::add)
        if (activity.sourcePartBoundaryScenario != null) {
            check(activity.intakeBudgetInput == null && activity.byteBoundaryInput == null)
            synchronized(sourcePartGate) {
                check(activeSourceParts == null)
                activeSourceParts = JSONObject().put("sourceHandle", record.source.handle)
                    .put("sourceId", record.source.id).put("rootGeneration", record.source.rootGeneration)
                    .put("physicalToken", record.source.admission.token)
                    .put("physicalGeneration", record.source.admission.generation)
                    .put("physicalViewId", record.source.admission.viewId)
                    .put("sourceEpoch", record.consumerEpoch).put("neutralFrameCount", 0)
                    .put("selectedTailResults", JSONArray()).also(sourcePartRecords::add)
            }
        }
    }

    fun started(record: ScanCaptureRecord) {
        check(record === activeRecord)
        val item = checkNotNull(activeEvidence)
        check(item.getInt("startCount") == 0)
        item.put("startCount", 1)
    }

    fun begin(record: ScanCaptureRecord, fragment: String) {
        check(record === activeRecord && firstFragment == null)
        firstFragment = fragment
        val item = checkNotNull(activeEvidence)
        check(item.getInt("neutralFragments") == 0)
        item.put("neutralFragments", 1)
        synchronized(sourcePartGate) {
            activeSourceParts?.let { check(it.getInt("neutralFrameCount") == 0); it.put("neutralFrameCount", 1) }
        }
    }

    fun rebound(activity: E2EMainActivity, record: ScanCaptureRecord, previous: Long, next: Long,
        consumer: CameraAdmission, frames: List<String>) {
        check(record === activeRecord && consumer.purpose == CameraPurpose.REQUEST_REVIEW)
        check(record.source.admission.token == consumer.token && record.source.admission.viewId == consumer.viewId)
        check(next == previous + 1 && record.consumerEpoch == next)
        check(frames.isNotEmpty() && frames.first() == firstFragment)
        val evidence = checkNotNull(activeEvidence)
        check(!evidence.has("consumerEpoch"))
        evidence.put("selection", "request")
            .put("consumerEpoch", next)
            .put("samePhysicalAdmission", true)
            .put("immutableOrigin", record.source.handle == evidence.getString("sourceHandle") &&
                consumer.handle != record.source.handle)
            .put("selectedHandle", consumer.handle)
            .put("selectedPurpose", consumer.purpose.name)
            .put("selectedToken", consumer.token)
            .put("selectedViewId", consumer.viewId)
            .put("selectedGeneration", consumer.generation)
            .put("selectedTailFirstOrdinal", 2)
            .put("selectedTailCount", frames.size - 1)
            .put("selectedPlatformResultCount", 0)
            .put("firstFragmentReinjected", false)
        sourcePartRebound(activity, record, consumer)
    }

    fun stopped(record: ScanCaptureRecord, syntheticPumpWasRunning: Boolean,
        coordinatorStopResult: CameraStopEvidence) {
        check(record === activeRecord)
        val item = checkNotNull(activeEvidence)
        check(!item.has("closedCount"))
        item.put("closedCount", 1)
            .put("syntheticPumpWasRunning", syntheticPumpWasRunning)
            .put("syntheticCoordinatorStopResult", coordinatorStopResult.name)
            .put("captureCloseRequested", true)
            .put("syntheticLogicalClosureOrder", JSONArray(listOf(
                "fixtureConcealed", "fixtureEndpointRetired", "fixtureUnbound", "fixtureCameraClosedEvent",
            )))
    }

    private fun field(name: String): Any? = checkNotNull(nativeOperation).let { operation ->
        operation.javaClass.getDeclaredField(name).apply { isAccessible = true }.get(operation)
    }

    fun appWorkDrained(record: ScanCaptureRecord) {
        check(record === activeRecord)
        val item = checkNotNull(activeEvidence)
        item.getJSONArray("syntheticLogicalClosureOrder")
            .put("fixtureChannelRetired").put("fixtureCaptureUseClosed")
        item.put("appWorkDrained", true)
    }

    fun releasePresentation(activity: E2EMainActivity, record: ScanCaptureRecord) {
        check(record === activeRecord && record.closedAndDrained && !record.presentationReleased)
        val item = checkNotNull(activeEvidence)
        val binding = record.selectedBinding
        var selectedSnapshot: Map<String, Any?>? = null
        var flowObservation: Map<String, Any?>? = null
        if (binding != null) {
            val ticket = checkNotNull(activity.unifiedTicketForObservation(binding.id, binding.handle))
            val snapshot = readSelected(ticket, binding.id, binding.handle)
            if (snapshot["status"] != "snapshot" || snapshot["consumed"] != true) {
                throw AssertionError(
                    "Selected presentation requires a consumed mailbox: status=${snapshot["status"]} " +
                        "phase=${snapshot["phase"]} consumed=${snapshot["consumed"]} " +
                        "revision=${snapshot["revision"]} retired=${snapshot["retired"]}",
                )
            }
            selectedSnapshot = snapshot
            flowObservation = snapshot
            item.put("selectedMailboxRead", true)
                .put("selectedMailboxRevision", snapshot["revision"])
                .put("selectedMailboxPhase", snapshot["phase"])
                .put("selectedMailboxConsumed", true)
        }
        if (field("selection") == "address") {
            val source = record.source
            val operation = checkNotNull(nativeOperation)
            val selectedHandle = checkNotNull(field("selectedHandle") as? String)
            val key = checkNotNull(field("key"))
            fun keyField(name: String) = key.javaClass.getDeclaredField(name)
                .apply { isAccessible = true }.get(key)
            check(keyField("id") == source.id && keyField("handle") == source.handle &&
                keyField("generation") == source.generation && field("capture") === record)
            check(field("selectedHandle") == selectedHandle && selectedHandle != source.handle)
            check(record.selectedBinding == null && record.consumerEpoch == 1L)
            val ticket = checkNotNull(activity.unifiedTicketForObservation(source.id, selectedHandle))
            val observation = readSelected(ticket, source.id, selectedHandle)
            check(observation["status"] == "absent")
            flowObservation = observation
            val flowPhase = (observation["flowPhase"] as Number).toInt()
            val phase = when (flowPhase) {
                UnifiedPhase.HANDOFF -> "HANDOFF"
                UnifiedPhase.PASSIVE -> "PASSIVE"
                else -> "OTHER_$flowPhase"
            }
            // Rust owns the adopted neutral candidate; the operation keeps no frame bytes.
            val frameWasNull = operation.javaClass.declaredFields.none { candidate ->
                candidate.type == ByteArray::class.java && runCatching {
                    candidate.isAccessible = true; candidate.get(operation) != null
                }.getOrDefault(false)
            }
            check(phase in setOf("HANDOFF", "PASSIVE") && frameWasNull)
            check(item.getString("sourceHandle") == source.handle &&
                item.getLong("physicalToken") == source.admission.token &&
                item.getInt("physicalViewId") == source.admission.viewId &&
                item.getLong("physicalGeneration") == source.admission.generation)
            check(!addressReleases.containsKey(records.lastIndex))
            addressReleases[records.lastIndex] = AddressRelease(source, selectedHandle,
                record.consumerEpoch, phase, frameWasNull)
            item.put("firstFragmentReinjected", false)
                .put("samePhysicalAdmission", true)
                .put("selectedHandle", selectedHandle)
                .put("selectedPurpose", CameraPurpose.RECEIVE_ADDRESS.name)
                .put("selectedToken", source.admission.token)
                .put("selectedViewId", source.admission.viewId)
                .put("selectedGeneration", source.admission.generation)
        }
        val observedPhase = (flowObservation?.get("flowPhase") as? Number)?.toInt()
        item.put("hiddenAdoptionObserved",
                observedPhase == UnifiedPhase.HANDOFF || observedPhase == UnifiedPhase.PASSIVE)
            .put("selection", field("selection"))
            .put("presentationAckExact", true)
            .put("presentationReleased", true)
            .put("hostReleasedAfterAck", true)
        item.getJSONArray("syntheticLogicalClosureOrder")
            .put("fixtureHiddenAck").put("fixtureHostReleased")
        sourcePartReleased(record, selectedSnapshot, item.getJSONArray("syntheticLogicalClosureOrder"))
        activeRecord = null
        activeEvidence = null
        firstFragment = null
        nativeOperation = null
    }

    fun addressReleaseReady(expectedIndex: Int): Boolean {
        if (activeRecord != null || activeEvidence != null || firstFragment != null || nativeOperation != null ||
            expectedIndex != records.lastIndex) return false
        val released = addressReleases[expectedIndex] ?: return false
        val item = records.getOrNull(expectedIndex) ?: return false
        return released.phase in setOf("HANDOFF", "PASSIVE") && released.neutralFrameWasNull && released.consumerEpoch == 1L &&
            item.optString("selection") == "address" && item.optBoolean("hiddenAdoptionObserved") &&
            item.optBoolean("presentationAckExact") && item.optBoolean("presentationReleased") &&
            item.optString("sourceHandle") == released.source.handle &&
            item.optString("selectedHandle") == released.selectedHandle &&
            item.optString("selectedPurpose") == CameraPurpose.RECEIVE_ADDRESS.name &&
            item.optLong("physicalToken") == released.source.admission.token &&
            item.optInt("physicalViewId", -1) == released.source.admission.viewId &&
            item.optLong("physicalGeneration") == released.source.admission.generation &&
            item.optLong("selectedToken") == released.source.admission.token &&
            item.optInt("selectedViewId", -1) == released.source.admission.viewId &&
            item.optLong("selectedGeneration") == released.source.admission.generation
    }

    fun addressReleaseDiagnostic(expectedIndex: Int): JSONObject = JSONObject()
        .put("expectedIndex", expectedIndex)
        .put("latestIndex", records.lastIndex)
        .put("exactIndex", expectedIndex == records.lastIndex)
        .put("witnessPresent", addressReleases.containsKey(expectedIndex))
        .put("ready", addressReleaseReady(expectedIndex))
        .put("activeRecordPresent", activeRecord != null)
        .put("activeEvidencePresent", activeEvidence != null)
        .put("fragmentPresent", firstFragment != null)
        .put("operationPresent", nativeOperation != null)
        .put("captureClosedAndDrained", activeRecord?.closedAndDrained ?: JSONObject.NULL)
        .put("capturePresentationReleased", activeRecord?.presentationReleased ?: JSONObject.NULL)
        .put("captureCleanupFault", activeRecord?.hasCleanupFault ?: JSONObject.NULL)

    fun completeAddress(expectedIndex: Int) {
        check(activeRecord == null && activeEvidence == null && firstFragment == null && nativeOperation == null)
        check(expectedIndex == records.lastIndex)
        val released = checkNotNull(addressReleases[expectedIndex])
        val item = records[expectedIndex]
        check(released.phase in setOf("HANDOFF", "PASSIVE") && released.neutralFrameWasNull && released.consumerEpoch == 1L)
        check(item.getString("selection") == "address" && item.getBoolean("hiddenAdoptionObserved") &&
            item.getBoolean("presentationAckExact") && item.getBoolean("presentationReleased"))
        check(item.getString("sourceHandle") == released.source.handle &&
            item.getString("selectedHandle") == released.selectedHandle &&
            item.getString("selectedPurpose") == CameraPurpose.RECEIVE_ADDRESS.name)
        check(item.getLong("selectedToken") == released.source.admission.token &&
            item.getInt("selectedViewId") == released.source.admission.viewId &&
            item.getLong("selectedGeneration") == released.source.admission.generation)
    }

    fun completeRejected(activity: E2EMainActivity) {
        check(!activity.unifiedRuntimeDiagnostic().getBoolean("ownerPresent"))
        val latest = records.last()
        check(latest.getBoolean("presentationReleased"))
        latest.put("retiredWithoutSelection", true)
    }

    fun unsupported(activity: E2EMainActivity) {
        val record = checkNotNull(activeRecord)
        val ticket = checkNotNull(activity.unifiedTicketForObservation(record.source.id, record.source.handle))
        val observation = readSelected(ticket, record.source.id, record.source.handle)
        check(observation["flowPhase"] == UnifiedPhase.SCANNING &&
            observation["flowKind"] == FlowKind.NONE && observation["status"] == "absent")
        records.last().put("unsupportedObserved", true)
    }
    fun requestPresentationConfirmed(): Boolean = records.lastOrNull()?.let {
        it.optString("selection") == "request" && it.optBoolean("selectedMailboxRead") &&
            it.optBoolean("selectedMailboxConsumed") && it.optBoolean("presentationAckExact") &&
            it.optBoolean("presentationReleased") && !it.optBoolean("replacementViewAttempted")
    } == true

    fun allReleased(): Boolean = activeRecord == null && records.all { it.optBoolean("presentationReleased") }

    fun runtimeSnapshot(): JSONObject = JSONObject()
        .put("schema", "vizor.sm25.synthetic-logical-capture.v2")
        .put("physicalCameraEvidence", false)
        .put("activeCapture", activeRecord != null)
        .put("captureCount", records.size)
        .put("allReleased", allReleased())
        .put("syntheticCaptureResourcesReleased", activeRecord == null)
        .put("records", snapshot())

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
        check(fixture.getString("schema") == "vault.receive-qr-decoded.v1" && fixture.getBoolean("syntheticOnly"))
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
        val lease = activity.reserveCamera(viewId, handle)
            ?: activity.unifiedCaptures.replacementAttempt(handle)
        val admission = CameraAdmission(lease.cameraId, lease.viewId, lease.handle,
            lease.consumerEpoch, lease.purpose)
        activity.unifiedCaptures.viewCreated(admission)
        val view = E2EReviewQrView(activity, messenger, viewId, lease, admission, captures)
        if (!RustCameraAdapter.attach(view, lease.cameraId)) view.rejectStale()
        return view
    }
}

internal class E2EReviewQrView(
    private val activity: E2EMainActivity,
    messenger: BinaryMessenger,
    viewId: Int,
    private val lease: RustCameraLease,
    private val admission: CameraAdmission,
    private val captures: E2EReviewCaptures,
) : PlatformView, ScanCaptureResources, RustCameraHost {
    private val surface = E2ERasterPreview(activity, admission, activity.previewHandoffEvidence)
    private val channel = MethodChannel(messenger, "com.keplr.vizor.vault/qr-camera/$viewId")
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val captureRecord = checkNotNull(activity.createCameraCapture(lease, this)).also {
        if (admission.purpose == CameraPurpose.UNIFIED) activity.unifiedCaptures.captureCreated(activity, it)
    }
    private var captureUse: AndroidVaultStorageGate.Use? = null
    private var startupDebt: ScanCaptureRecord.Debt? = null
    private val capture = if (activity.intakeBudgetInput == null && activity.byteBoundaryInput == null && admission.purpose == CameraPurpose.REQUEST_REVIEW)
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
            check(bytes.size in 1..256 * 1024)
            val encoded = bytes.toString(Charsets.UTF_8)
            val array = if (encoded.trimStart().startsWith("[")) {
                JSONArray(encoded)
            } else {
                JSONObject(encoded).getJSONArray("frames")
            }
            check(array.length() in 1..if (activity.sourcePartBoundaryScenario == null) 128 else 257)
            List(array.length()) { index -> array.getString(index).also { frame ->
                check(frame.length in 1..2048 && CameraFramePolicy.fragmentError(frame) == null)
            } }
        }
    private var started = false
    private var syntheticPumpEverStarted = false
    private var syntheticPumpRunning = false
    private var selectedTailPending = false
    @Volatile private var closed = false
    @Volatile private var paused = false
    @Volatile private var fenced = false
    @Volatile private var selectedConsumer: CameraAdmission? = null
    private var physicalClosed = false
    private var pendingAddressReply: String? = null
    private var pendingSharedAccepted: ByteArray? = null
    private var pendingSharedHandle: String? = null
    private var pendingSharedWasRunning = false
    private val stopCounted = AtomicBoolean()
    private val cleanupStarted = AtomicBoolean()

    init {
        activity.intakeBudgetCapture?.begin(admission.handle)
        activity.byteBoundaryCapture?.begin(admission.handle)
        if (activity.appFaultScenario != null) {
            activity.registerAppFaultCamera(admission, sourceFrames.first())
        }
        channel.setMethodCallHandler { call, result ->
            check(call.arguments == null)
            when (call.method) {
                "start" -> {
                    result.success(null)
                    if (!started && !closed) {
                        started = true
                        startupDebt = captureRecord.admit(ScanCaptureDebt.STARTUP, captureRecord.consumerEpoch)
                        captureUse = activity.scanSession.acquireCaptureUse(captureRecord)
                        if (startupDebt == null || captureUse == null) {
                            startupDebt?.close(); startupDebt = null
                            captureRecord.failCleanup()
                            return@setMethodCallHandler
                        }
                        if (activity.hasBoundaryDiagnostics) {
                            activity.appFaultCounters.cameraStarts.incrementAndGet()
                        }
                        val facts = activity.admissionFacts() or
                            if (AndroidAutoLock.deviceSafe(activity)) AdmissionFact.DEVICE_SAFE else 0
                        val outcome = RustCameraAdapter.reportEvent(LifecycleEvent.CAMERA_START, lease.cameraId, facts)
                        if (outcome.status != VaultStatusCode.OK) {
                            captureUse?.close(); captureUse = null
                            captureRecord.close {}
                        }
                    }
                }
                "stop" -> { captureRecord.close {}; result.success(null) }
                else -> result.notImplemented()
            }
        }
    }

    override fun getView(): View = surface.view

    private fun submit(index: Int) {
        if (closed || index !in sourceFrames.indices) return
        val epoch = captureRecord.consumerEpoch
        val workerDebt = captureRecord.admit(ScanCaptureDebt.WORKER, epoch) ?: return
        try {
            worker.execute {
                try {
                    val consumer = currentConsumer(admission)
                    if (!workerDebt.canRun || consumer == null || !activity.isCameraActive(consumer) ||
                        paused || fenced) return@execute
                    check(consumer.token == admission.token && consumer.viewId == admission.viewId &&
                        consumer.generation == admission.generation)
                    if (admission.purpose == CameraPurpose.UNIFIED && index == 0) {
                        val mainDebt = workerDebt.child(ScanCaptureDebt.MAIN) ?: return@execute
                        val posted = main.post {
                            try {
                                if (!mainDebt.canRun || closed || !activity.isCameraActive(admission)) return@post
                                activity.unifiedCaptures.begin(captureRecord, sourceFrames.first())
                                val nativeDebt = mainDebt.child(ScanCaptureDebt.NATIVE) ?: return@post
                                try {
                                    // Count the actual neutral delivery separately from selected-tail dispatch.
                                    if (activity.sourcePartBoundaryScenario != null) {
                                        activity.appFaultCounters.deliveredFrames.incrementAndGet()
                                    }
                                    // The first decoded fragment enters the native neutral gate once.
                                    if (!activity.acceptUnifiedCamera(
                                            admission, sourceFrames.first().toByteArray(Charsets.US_ASCII))) {
                                        activity.unifiedCaptures.unsupported(activity)
                                    }
                                } finally { nativeDebt.close() }
                            } finally { mainDebt.close() }
                        }
                        if (!posted) { mainDebt.failCapture(); mainDebt.close() }
                        return@execute
                    }
                    if (consumer.purpose == CameraPurpose.RECEIVE_ADDRESS) {
                        val mainDebt = workerDebt.child(ScanCaptureDebt.MAIN) ?: return@execute
                        val posted = main.post {
                            try {
                                if (!mainDebt.canRun || closed || !activity.isCameraActive(consumer)) return@post
                                pendingAddressReply = "addressAccepted"
                                if (!activity.acceptAddressCamera(consumer, checkNotNull(addressInput).second)) {
                                    pendingAddressReply = null
                                    captureRecord.close {}
                                }
                            } finally { mainDebt.close() }
                        }
                        if (!posted) { mainDebt.failCapture(); mainDebt.close() }
                        return@execute
                    }
            // This excluded length probe reaches the JNI bound directly. Normal
            // camera input is rejected by CameraFramePolicy before native dispatch.
            val payload = if (activity.intakeBudgetInput?.nativeLengthProbe == true) {
                check(consumer.purpose == CameraPurpose.REQUEST_REVIEW)
                sourceFrames[index].encodeToByteArray()
            } else checkNotNull(
                CameraFramePolicy.nativePayload(consumer.purpose, consumer.handle, sourceFrames[index]),
            )
            if (activity.hasBoundaryDiagnostics) {
                activity.appFaultCounters.deliveredFrames.incrementAndGet()
            }
                    val nativeDebt = workerDebt.child(ScanCaptureDebt.NATIVE) ?: run {
                        payload.fill(0); return@execute
                    }
                    val response = try { activity.dispatchCameraFrame(consumer, payload) }
                        finally { payload.fill(0); nativeDebt.close() }
                    response?.let { recordFrameResult(index + 1, it) }
                    activity.intakeBudgetCapture?.response(checkNotNull(response))
                    activity.byteBoundaryCapture?.response(checkNotNull(response))
                    val mainDebt = workerDebt.child(ScanCaptureDebt.MAIN) ?: run {
                        response?.fill(0); return@execute
                    }
                    val posted = main.post {
                        try { receiveResponse(index, consumer, response) }
                        finally { mainDebt.close() }
                    }
                    if (!posted) { mainDebt.failCapture(); response?.fill(0); mainDebt.close() }
                } finally { workerDebt.close() }
            }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            workerDebt.close()
        }
    }

    private fun receiveResponse(index: Int, consumer: CameraAdmission, response: ByteArray?) {
        if (closed || response == null) { response?.fill(0); return }
        val parsed = JSONObject(response.toString(Charsets.UTF_8))
        check(parsed.getString("handle") == consumer.handle)
        if (!parsed.getBoolean("ok")) {
            recordResponse(response, true)
            val rejected = parsed.toString().encodeToByteArray()
            response.fill(0)
            val reason = VaultFailureCode.entries.firstOrNull {
                it.name.equals(parsed.getString("error"), ignoreCase = true)
            } ?: VaultFailureCode.NATIVE
            captureRecord.noteFailure(reason)
            activity.scanSession.cancelCaptureConsumer(captureRecord, consumer, reason)
            captureRecord.close { if (admission.purpose != CameraPurpose.UNIFIED) emitResult(rejected) else rejected.fill(0) }
            return
        }
        val sharedFinal = consumer.purpose == CameraPurpose.REQUEST_REVIEW &&
            parsed.getString("status") == "preflightComplete"
        if (sharedFinal) {
            check(index == sourceFrames.lastIndex)
            activity.vaultBusyAtSharedPreflight = activity.nativeVault.isBusy
            check(activity.acceptSharedSpendPreflight(consumer))
            pendingSharedWasRunning = syntheticPumpRunning
            pendingSharedHandle = consumer.handle
            pendingSharedAccepted = if (admission.purpose != CameraPurpose.UNIFIED) {
                JSONObject(parsed.toString()).put("status", "sharedSpendAccepted")
                    .toString().encodeToByteArray()
            } else null
            response.fill(0)
            RustCameraAdapter.closeWithoutSnapshot()
            return
        }
        // No flat review payload is a valid camera completion after retirement.
        check(!parsed.has("review")) { "Retired flat camera response reached the E2E adapter" }
        // A current round still needs every selected-tail fragment before its
        // preflightComplete reply above. Keep that progress pump independent
        // of the removed flat final-review response path.
        check(consumer.purpose == CameraPurpose.REQUEST_REVIEW &&
            index < sourceFrames.lastIndex && parsed.getString("status") in setOf("incomplete", "duplicate"))
        recordResponse(response, false)
        response.fill(0)
        if (admission.purpose == CameraPurpose.UNIFIED) submit(index + 1)
        else emitProgressThenContinue(parsed.toString().encodeToByteArray(), index + 1)
    }

    private fun emitProgressThenContinue(response: ByteArray, next: Int) {
        channel.invokeMethod("result", response, object : MethodChannel.Result {
            override fun success(result: Any?) { response.fill(0); if (!closed) submit(next) }
            override fun error(code: String, message: String?, details: Any?) { response.fill(0); captureRecord.close {} }
            override fun notImplemented() { response.fill(0); captureRecord.close {} }
        })
    }

    private fun emitResult(response: ByteArray) {
        channel.invokeMethod("result", response, object : MethodChannel.Result {
            override fun success(result: Any?) { response.fill(0) }
            override fun error(code: String, message: String?, details: Any?) { response.fill(0); captureRecord.close {} }
            override fun notImplemented() { response.fill(0); captureRecord.close {} }
        })
    }

    private fun recordResponse(bytes: ByteArray, final: Boolean) {
        if (capture >= 0) captures.response(capture, bytes, final)
    }

    private fun recordFrameResult(ordinal: Int, bytes: ByteArray) {
        if (capture >= 0) {
            captures.frameResult(capture, ordinal, bytes)
        }
        if (activity.sourcePartBoundaryScenario != null) {
            activity.unifiedCaptures.sourcePartFrameResult(captureRecord, ordinal, bytes)
        }
    }

    override fun rebindConsumer(record: ScanCaptureRecord, previous: Long, next: Long): Boolean {
        check(Looper.myLooper() == Looper.getMainLooper())
        if (record !== captureRecord || closed || admission.purpose != CameraPurpose.UNIFIED) return false
        val handle = RustCameraAdapter.presentation(admission.token)?.handle ?: return false
        if (handle == record.source.handle) return false
        val consumer = admission.copy(handle = handle, purpose = CameraPurpose.REQUEST_REVIEW)
        lease.consumerEpoch = next
        lease.purpose = CameraPurpose.REQUEST_REVIEW
        selectedConsumer = consumer
        activity.unifiedCaptures.rebound(activity, record, previous, next, consumer, sourceFrames)
        if (sourceFrames.size > 1) {
            selectedTailPending = true
            main.post(selectedTailPump)
        }
        return true
    }

    private fun currentConsumer(physical: CameraAdmission): CameraAdmission? {
        val active = RustCameraAdapter.leaseFor(physical.token) ?: return null
        selectedConsumer?.let { if (active.purpose == CameraPurpose.REQUEST_REVIEW) return it }
        return if (active.purpose == physical.purpose) physical else null
    }

    private val selectedTailPump = object : Runnable {
        override fun run() {
            if (closed || !selectedTailPending) return
            val consumer = currentConsumer(admission)
            if (consumer?.purpose == CameraPurpose.REQUEST_REVIEW && captureRecord.ingressOpen &&
                !fenced && activity.isCameraActive(consumer)) {
                selectedTailPending = false
                submit(1)
            } else main.postDelayed(this, 5)
        }
    }

    fun stopForUnifiedTransfer(completion: (Result<CameraStopEvidence>) -> Unit) {
        check(Looper.myLooper() == Looper.getMainLooper())
        captureRecord.close { outcome -> completion(outcome.map {
            if (syntheticPumpEverStarted) CameraStopEvidence.CLOSED else CameraStopEvidence.NEVER_STARTED
        }) }
    }

    fun closeForLifecycle() {
        captureRecord.close {}
    }

    override fun stop(record: ScanCaptureRecord) {
        if (record !== captureRecord) { record.failCleanup(); return }
        if (RustCameraAdapter.leaseFor(lease.cameraId) != null) {
            RustCameraAdapter.closeWithoutSnapshot()
        } else finishPhysicalClose(record, ok = true)
    }

    override fun closeCameraPhysically(completion: (Boolean) -> Unit) {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            main.post { closeCameraPhysically(completion) }
            return
        }
        finishPhysicalClose(captureRecord, ok = true)
        completion(true)
    }

    private fun finishPhysicalClose(record: ScanCaptureRecord, ok: Boolean) {
        if (physicalClosed) return
        physicalClosed = true
        val syntheticPumpWasRunning = syntheticPumpRunning
        closed = true
        selectedTailPending = false
        main.removeCallbacks(selectedTailPump)
        startupDebt?.close(); startupDebt = null
        syntheticPumpRunning = false
        markStopped()
        surface.view.visibility = View.INVISIBLE
        surface.closeSynthetic()
        worker.shutdown()
        addressInput?.let { activity.addressCaptures.stopped(it.first) }
        if (admission.purpose == CameraPurpose.UNIFIED) {
            activity.unifiedCaptures.stopped(record, syntheticPumpWasRunning,
                if (syntheticPumpEverStarted) CameraStopEvidence.CLOSED else CameraStopEvidence.NEVER_STARTED)
        }
        if (ok) {
            RustCameraAdapter.reportHiddenOnce(lease.cameraId, 0)
        }
    }

    override fun executeCameraAction(action: Int, snapshot: CameraSnapshot, completion: () -> Unit) {
        when (action) {
            CameraAction.RUN -> runAction(completion)
            CameraAction.PAUSE -> {
                paused = true
                completion()
            }
            CameraAction.RESUME -> {
                paused = false
                completion()
            }
            CameraAction.FENCE -> {
                fenced = true
                RustCameraAdapter.reportEvent(LifecycleEvent.CAMERA_FENCED, lease.cameraId, 0)
                activity.onCameraFenced(lease)
                completion()
            }
            CameraAction.REBIND -> {
                lease.consumerEpoch = snapshot.consumerEpoch
                CameraPurpose.fromRust(snapshot.purpose)?.let { lease.purpose = it }
                fenced = true
                RustCameraAdapter.reportEvent(LifecycleEvent.CAMERA_REBOUND, lease.cameraId, 0)
                completion()
            }
            CameraAction.FIRST_FRAME, CameraAction.TORCH -> completion()
            CameraAction.RELEASE_HOST -> {
                RustCameraAdapter.releaseHost(lease.cameraId)
                completion()
            }
            else -> completion()
        }
    }

    override fun openIngress(cameraId: Long) {
        if (cameraId != lease.cameraId || closed) return
        fenced = false
        if (selectedTailPending) main.post(selectedTailPump)
    }

    override fun cameraRefused(cameraId: Long, refusal: Int) {
        if (cameraId != lease.cameraId) return
        val reason = if (refusal == 5) VaultFailureCode.EXPIRED else VaultFailureCode.UNAVAILABLE
        activity.cameraFlowFailure(lease, reason)
        if (lease.purpose != CameraPurpose.UNIFIED && !closed) {
            emitResult(JSONObject().put("ok", false)
                .put("error", if (refusal == 5) "camera_timeout" else "camera_unavailable")
                .toString().toByteArray())
        }
    }

    private fun runAction(completion: () -> Unit) {
        if (closed) { completion(); return }
        syntheticPumpEverStarted = true
        syntheticPumpRunning = true
        if (admission.purpose == CameraPurpose.UNIFIED) activity.unifiedCaptures.started(captureRecord)
        surface.whenSyntheticPresented {
            try {
                startupDebt?.close(); startupDebt = null
                if (closed) return@whenSyntheticPresented
                RustCameraAdapter.reportEvent(LifecycleEvent.CAMERA_OPENED, lease.cameraId, 0)
                RustCameraAdapter.reportEvent(LifecycleEvent.CAMERA_STREAMING, lease.cameraId, 0)
                if (!closed && activity.isCameraActive(admission) && !activity.shouldPauseAppFaultFrames()) submit(0)
            } finally { completion() }
        }
    }

    override fun releaseCameraHost(): Boolean {
        return try {
            try { channel.setMethodCallHandler(null) } catch (_: Exception) {}
            try { worker.shutdownNow() } catch (_: Exception) {}
            RustCameraAdapter.detach(this)
            true
        } catch (_: Throwable) { false }
    }

    override fun captureClosedReported(ok: Boolean) {
        if (!ok) { captureRecord.failCleanup(); return }
        try {
            captureRecord.observeConcealed(captureRecord.source)
            captureRecord.observeEndpointRetired(captureRecord.source)
            captureRecord.observeUnbound(captureRecord.source)
            captureRecord.observeCameraClosed(captureRecord.source)
        } catch (_: Throwable) { captureRecord.failCleanup() }
        val confirmed = activity.onCameraCaptureClosed(lease)
        pendingAddressReply?.let { status ->
            pendingAddressReply = null
            emitResult(JSONObject().put("ok", true).put("handle", lease.handle)
                .put("status", status).toString().encodeToByteArray())
        }
        pendingSharedHandle?.let { handle ->
            val accepted = pendingSharedAccepted
            pendingSharedHandle = null
            pendingSharedAccepted = null
            activity.vaultBusyAfterSharedCameraStop = activity.nativeVault.isBusy
            activity.sharedSpendStops.stopped(handle, pendingSharedWasRunning, confirmed)
            check(confirmed)
            accepted?.let {
                recordResponse(it, false)
                emitResult(it)
                it.fill(0)
            }
        }
    }

    fun rejectStale() {
        main.post { if (!closed) emitResult(JSONObject().put("ok", false)
            .put("handle", admission.handle).put("error", "camera_stale").toString().toByteArray()) }
    }

    override fun appWorkDrained(record: ScanCaptureRecord) {
        if (!main.post { finishAppWork(record) }) record.failCleanup()
    }

    private fun finishAppWork(record: ScanCaptureRecord) {
        if (record !== captureRecord || !closed) { record.failCleanup(); return }
        try {
            channel.setMethodCallHandler(null)
            record.observeChannelRetired(record.source)
            captureUse?.close(); captureUse = null
            record.observeCaptureUseClosed(record.source)
            if (admission.purpose == CameraPurpose.UNIFIED) activity.unifiedCaptures.appWorkDrained(record)
        } catch (_: Throwable) { record.failCleanup() }
    }

    override fun cleanupFailed(record: ScanCaptureRecord) {
        activity.scanSession.captureCleanupFailed(record)
    }

    override fun releasePresentation(record: ScanCaptureRecord) {
        check(Looper.myLooper() == Looper.getMainLooper())
        check(record === captureRecord && record.closedAndDrained)
        surface.view.removeAllViews()
        if (admission.purpose == CameraPurpose.UNIFIED) activity.unifiedCaptures.releasePresentation(activity, record)
    }

    private fun markStopped() {
        if (started && stopCounted.compareAndSet(false, true) &&
            (activity.hasBoundaryDiagnostics)) {
            activity.appFaultCounters.cameraStops.incrementAndGet()
        }
    }

    override fun dispose() {
        if (closed) return
        RustCameraAdapter.reportDisposed(lease.cameraId, 0)
    }
}
