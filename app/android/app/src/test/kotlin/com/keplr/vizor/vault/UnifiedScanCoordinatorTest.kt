package com.keplr.vizor.vault

import java.io.File
import java.nio.ByteBuffer
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

internal class UnifiedScheduler(private val queuedMain: Boolean = false) : VaultScheduler {
    private val mainThread = Thread.currentThread()
    private val mains = ArrayDeque<() -> Unit>()
    var clock = 10L
    private val timers = mutableListOf<Triple<Long, BooleanArray, () -> Unit>>()
    override fun now() = clock
    override fun requireMain() { check(Thread.currentThread() === mainThread) }
    override fun worker(body: () -> Unit) = body()
    override fun main(body: () -> Unit) { if (!queuedMain && Thread.currentThread() === mainThread) body() else mains.addLast(body) }
    fun drain() { requireMain(); while (mains.isNotEmpty()) mains.removeFirst()() }
    override fun timeout(milliseconds: Long, body: () -> Unit): AutoCloseable {
        val closed = booleanArrayOf(false)
        timers += Triple(clock + milliseconds, closed, body)
        return AutoCloseable { closed[0] = true }
    }
    fun advance(ms: Long) {
        clock += ms
        timers.filter { !it.second[0] && it.first <= clock }.toList().forEach { it.second[0] = true; it.third() }
    }
}

/** Scripted Rust side of the unified flow: states and effects only, no native owners. */
internal class ScriptedUnifiedNative(
    private val selectedAlias: String,
) : UnifiedFlowNative {
    var phase = UnifiedPhase.NONE
    var kind = FlowKind.NONE
    var guidance = FlowCode.NONE
    var revision = 0
    var unique = 0
    var expected = 0
    var flags = 0
    var consumed = false
    var retired = false
    var mailbox = false
    var hintedRevision = 0
    var failureCode: String? = null
    var failureNativeStatus: Int? = null
    var ready = false
    var adoptUnique = 1
    var adoptExpected = 1
    var adoptPending = false
    var adoptRefusal: Int? = null
    var cancelPending = false
    var hidden = false
    var replayCase: org.json.JSONObject? = null
    var lastFragment: String? = null
    var nextGuidance = false
    var lastFlowFailure: Pair<Int, Int>? = null
    var coordinator: AndroidUnifiedScanCoordinator? = null
    var host: ((Int) -> Unit)? = null

    private fun apply(effects: Int) {
        for (bit in 0 until 32) if (effects and (1 shl bit) != 0) host?.invoke(1 shl bit)
    }

    private fun deliver(effects: Int, status: Int = 0): LifecycleResult {
        val result = LifecycleResult(effects = effects, status = status)
        apply(effects)
        return result
    }

    private fun close(deliberate: Boolean, fault: Boolean): Int {
        if (phase < UnifiedPhase.CLOSING) {
            phase = UnifiedPhase.CLOSING
            val covered = !deliberate || fault
            return LifecycleEffect.UNIFIED_RETIRE or LifecycleEffect.UNIFIED_CHANGED or
                if (covered) LifecycleEffect.UNIFIED_COVER else 0
        }
        return 0
    }

    private fun loadReplaySnapshot() {
        val snap = checkNotNull(replayCase).getJSONObject("snapshot")
        phase = snap.getInt("phase"); kind = snap.getInt("kind"); flags = snap.getInt("flags")
        guidance = snap.getInt("guidance"); revision = snap.getInt("revision")
        unique = snap.getInt("uniqueFragments"); expected = snap.getInt("expectedFragments")
    }

    private fun eventScripted(event: Int, ticket: Long, facts: Int): LifecycleResult = when (event) {
        LifecycleEvent.UNIFIED_SCAN_START -> {
            if (phase != UnifiedPhase.NONE && phase != UnifiedPhase.CLOSED) {
                LifecycleResult(status = VaultStatusCode.PENDING)
            } else {
                phase = UnifiedPhase.SCANNING
                kind = FlowKind.NONE
                guidance = FlowCode.NONE
                flags = 0
                consumed = false
                retired = false
                mailbox = false
                hintedRevision = 0
                failureCode = null
                failureNativeStatus = null
                hidden = false
                cancelPending = false
                deliver(LifecycleEffect.UNIFIED_CAMERA_REGISTER)
            }
        }
        LifecycleEvent.UNIFIED_CAMERA_QUIET -> {
            if (phase == UnifiedPhase.STOPPING && kind == FlowKind.REQUEST) {
                phase = UnifiedPhase.CANDIDATE
                guidance = FlowCode.NONE
                deliver(LifecycleEffect.UNIFIED_CHANGED)
            } else LifecycleResult(status = VaultStatusCode.PENDING)
        }
        LifecycleEvent.UNIFIED_CAMERA_CLOSED -> {
            if (phase == UnifiedPhase.STOPPING && kind == FlowKind.ADDRESS) {
                phase = UnifiedPhase.CANDIDATE
                guidance = FlowCode.NONE
                deliver(LifecycleEffect.UNIFIED_CHANGED)
            } else LifecycleResult(status = VaultStatusCode.PENDING)
        }
        LifecycleEvent.UNIFIED_SELECTED -> {
            if (phase != UnifiedPhase.TRANSFERRING || !adoptPending) {
                LifecycleResult(status = VaultStatusCode.PENDING)
            } else if (cancelPending) {
                cancelPending = false
                adoptPending = false
                deliver(close(deliberate = true, fault = false))
            } else {
                phase = UnifiedPhase.HANDOFF
                revision = 1
                unique = adoptUnique
                expected = adoptExpected
                flags = FlowFlag.MAILBOX_SCANNING
                mailbox = true
                hintedRevision = revision
                if (ready && facts and AdmissionFact.CAPTURE_CLOSED != 0) {
                    revision = 2
                    flags = FlowFlag.MAILBOX_READY
                }
                deliver(LifecycleEffect.UNIFIED_CHANGED)
            }
        }
        LifecycleEvent.UNIFIED_SELECTION_SEEN -> {
            if (phase == UnifiedPhase.HANDOFF) {
                phase = UnifiedPhase.PASSIVE
                LifecycleResult()
            } else LifecycleResult(status = VaultStatusCode.INVALID_HANDLE)
        }
        LifecycleEvent.UNIFIED_SELECTED_RETIRED -> {
            retired = true
            flags = flags or FlowFlag.MAILBOX_RETIRED
            LifecycleResult()
        }
        LifecycleEvent.UNIFIED_CANCEL -> {
            if (phase == UnifiedPhase.TRANSFERRING) {
                cancelPending = true
                LifecycleResult()
            } else {
                val effects = close(
                    deliberate = facts and AdmissionFact.DELIBERATE != 0,
                    fault = facts and AdmissionFact.CLEANUP_FAULT != 0,
                )
                deliver(effects)
            }
        }
        LifecycleEvent.UNIFIED_WORK_FAILED -> {
            if (phase >= UnifiedPhase.CLOSING) {
                deliver(0)
            } else {
                phase = UnifiedPhase.CLOSING
                deliver(LifecycleEffect.UNIFIED_COVER or LifecycleEffect.UNIFIED_RETIRE or
                    LifecycleEffect.UNIFIED_CHANGED)
            }
        }
        LifecycleEvent.UNIFIED_EFFECTS_DONE -> {
            if (phase == UnifiedPhase.CLOSING) {
                phase = UnifiedPhase.DRAINED
                if (hidden) phase = UnifiedPhase.CLOSED
                deliver(LifecycleEffect.UNIFIED_CHANGED)
            } else LifecycleResult()
        }
        LifecycleEvent.UNIFIED_CANCELLED_HIDDEN -> {
            if (phase == UnifiedPhase.DRAINED || (phase == UnifiedPhase.TRANSFERRING && cancelPending)) {
                hidden = true
                if (phase == UnifiedPhase.DRAINED) {
                    phase = UnifiedPhase.CLOSED
                    deliver(LifecycleEffect.UNIFIED_CHANGED)
                } else LifecycleResult()
            } else LifecycleResult(status = VaultStatusCode.PENDING)
        }
        else -> LifecycleResult(status = VaultStatusCode.PENDING)
    }

    override fun event(event: Int, ticket: Long, facts: Int): LifecycleResult {
        val replay = replayCase
        if (event == LifecycleEvent.UNIFIED_SCAN_START && replay != null) {
            loadReplaySnapshot()
            val recorded = replay.getJSONObject("event")
            return deliver(recorded.getInt("effects"), recorded.getInt("status"))
        }
        return eventScripted(event, ticket, facts)
    }

    override fun fragment(ticket: Long, bytes: ByteArray): LifecycleResult {
        val replay = replayCase
        if (replay != null) {
            loadReplaySnapshot()
            lastFragment = bytes.toString(Charsets.UTF_8)
            val recorded = replay.getJSONObject("fragmentResult")
            return LifecycleResult(effects = recorded.getInt("effects"), status = recorded.getInt("status"),
                reply = recorded.getInt("reply"), flags = recorded.getInt("flags"))
        }
        if (phase != UnifiedPhase.SCANNING) return LifecycleResult(status = VaultStatusCode.INVALID_HANDLE)
        if (nextGuidance || bytes.contentEquals(byteArrayOf(0xFF.toByte()))) {
            guidance = FlowCode.UNSUPPORTED_QR
            return deliver(LifecycleEffect.UNIFIED_CHANGED)
        }
        kind = FlowKind.REQUEST
        phase = UnifiedPhase.STOPPING
        guidance = FlowCode.NONE
        return deliver(LifecycleEffect.UNIFIED_CAMERA_FENCE)
    }

    override fun adoptAddress(ticket: Long): Int {
        if (phase != UnifiedPhase.CANDIDATE || kind != FlowKind.ADDRESS) return VaultStatusCode.INVALID_HANDLE
        phase = UnifiedPhase.TRANSFERRING
        adoptPending = true
        return VaultStatusCode.OK
    }

    override fun adoptRound(ticket: Long): ByteArray? {
        if (phase != UnifiedPhase.CANDIDATE || kind != FlowKind.REQUEST) return null
        phase = UnifiedPhase.TRANSFERRING
        adoptRefusal?.let { status ->
            adoptRefusal = null
            return ByteBuffer.allocate(48)
                .putInt(status)
                .put(ByteArray(32))
                .putInt(0)
                .putInt(0)
                .putInt(0)
                .array()
        }
        adoptPending = true
        unique = adoptUnique
        expected = adoptExpected
        return ByteBuffer.allocate(48)
            .putInt(if (ready) VaultStatusCode.OK else VaultStatusCode.PENDING)
            .put(ByteArray(32) { 0x22 })
            .putInt(adoptUnique)
            .putInt(adoptExpected)
            .putInt(if (ready) 3 else 1)
            .array()
    }

    override fun consume(ticket: Long, revision: Int): Int {
        if (revision <= 0 || revision > this.revision) return FlowConsume.ABSENT
        if (revision != this.revision) return FlowConsume.CHANGED
        if (flags and FlowFlag.MAILBOX_SCANNING != 0) return FlowConsume.BUSY
        if (retired) return FlowConsume.CHANGED
        consumed = true
        flags = flags or FlowFlag.CONSUMED
        return FlowConsume.CONSUMED
    }

    override fun report(ticket: Long, report: Int, value: Int, extra: Int): LifecycleResult {
        return when (report) {
            FlowReport.PROGRESS -> {
                if (phase < UnifiedPhase.CLOSING && value != unique) {
                    unique = value
                    revision++
                    deliveredChanged()
                } else deliver(0)
            }
            FlowReport.READY -> {
                if (phase < UnifiedPhase.CLOSING) {
                    unique = value
                    expected = extra
                    flags = (flags and FlowFlag.MAILBOX_SCANNING.inv()) or FlowFlag.MAILBOX_READY
                    revision++
                    deliveredChanged()
                } else deliver(0)
            }
            FlowReport.FAILURE, FlowReport.REVOKED -> {
                if (phase < UnifiedPhase.CLOSING) {
                    guidance = value
                    flags = (flags and FlowFlag.MAILBOX_SCANNING.inv()) or
                        if (report == FlowReport.REVOKED) FlowFlag.MAILBOX_REVOKED else FlowFlag.MAILBOX_ERROR
                    revision++
                    deliveredChanged()
                } else deliver(0)
            }
            FlowReport.FLOW_FAILURE -> {
                lastFlowFailure = value to extra
                if (phase < UnifiedPhase.CLOSING) {
                    guidance = value
                    phase = UnifiedPhase.CLOSING
                    deliver(LifecycleEffect.UNIFIED_COVER or LifecycleEffect.UNIFIED_RETIRE or
                        LifecycleEffect.UNIFIED_CHANGED)
                } else deliver(0)
            }
            else -> LifecycleResult(status = VaultStatusCode.INVALID_INPUT)
        }
    }

    override fun flowCodeNamed(name: String): Int = when (name) {
        "unsupported_qr" -> FlowCode.UNSUPPORTED_QR
        "cancelled" -> FlowCode.CANCELLED
        "storage" -> FlowCode.STORAGE
        "unavailable" -> FlowCode.UNAVAILABLE
        "native" -> FlowCode.NATIVE
        else -> -1
    }
    override fun selectedRead(ticket: Long, id: String, handle: String): String? {
        if (!mailbox) return null
        val reply = org.json.JSONObject()
            .put("version", 1).put("id", id).put("handle", handle)
        if (retired) return reply.put("status", "retired").toString()
        val mailboxPhase = when {
            flags and FlowFlag.MAILBOX_REVOKED != 0 -> "revoked"
            flags and FlowFlag.MAILBOX_ERROR != 0 -> "error"
            flags and FlowFlag.MAILBOX_READY != 0 -> "scanReady"
            else -> "scanning"
        }
        reply.put("status", "snapshot").put("revision", revision)
            .put("phase", mailboxPhase).put("consumed", consumed)
        if (mailboxPhase == "error" || mailboxPhase == "revoked") {
            if (failureNativeStatus != null) reply.put("nativeStatus", failureNativeStatus)
            else reply.put("code", failureCode ?: "native")
        } else {
            reply.put("progress", org.json.JSONObject()
                .put("uniqueFragments", unique).put("expectedFragments", expected))
        }
        return reply.toString()
    }

    override fun selectedEvent(
        ticket: Long, event: ByteArray, handle: String, progress: Long,
    ): LifecycleResult {
        if (!mailbox) return LifecycleResult()
        val value = org.json.JSONObject(event.toString(Charsets.UTF_8))
        val result = value.optJSONObject("result") ?: return LifecycleResult(status = VaultStatusCode.INVALID_INPUT)
        val before = revision
        when (value.optString("phase")) {
            "scanProgress" -> if (!retired && !consumed &&
                flags and FlowFlag.MAILBOX_SCANNING != 0 &&
                result.length() == 2 && result.has("uniqueFragments") && result.has("expectedFragments")) {
                val nextUnique = result.optInt("uniqueFragments", -1)
                val nextExpected = result.optInt("expectedFragments", -1)
                if (nextUnique >= unique && nextExpected == expected && nextUnique != unique) {
                    revision++
                    unique = nextUnique
                    flags = flags and FlowFlag.CONSUMED.inv()
                }
            }
            "scanReady" -> if (result.optString("handle") == selectedAlias && !retired &&
                flags and FlowFlag.MAILBOX_SCANNING != 0) {
                val nextUnique = if (progress != -1L) (progress ushr 32).toInt()
                    else result.optInt("uniqueFragments", unique)
                val nextExpected = if (progress != -1L) progress.toInt()
                    else result.optInt("expectedFragments", expected)
                if (nextUnique >= unique && nextExpected == expected) {
                    revision++
                    consumed = false
                    unique = nextUnique
                    expected = nextExpected
                    flags = FlowFlag.MAILBOX_READY
                }
            }
            "error" -> if (!retired && flags and (FlowFlag.MAILBOX_ERROR or FlowFlag.MAILBOX_REVOKED) == 0 &&
                !(flags and FlowFlag.MAILBOX_READY != 0 && consumed)) {
                revision++
                consumed = false
                failureNativeStatus = result.opt("nativeStatus") as? Int
                failureCode = result.optString("code", "native").takeIf { it.isNotEmpty() } ?: "native"
                flags = FlowFlag.MAILBOX_ERROR
            }
            "revoked" -> if (!retired && flags and (FlowFlag.MAILBOX_ERROR or FlowFlag.MAILBOX_REVOKED) == 0) {
                revision++
                consumed = false
                flags = FlowFlag.MAILBOX_REVOKED
            }
        }
        return if (revision != before) deliver(LifecycleEffect.UNIFIED_CHANGED) else LifecycleResult()
    }

    override fun notice(ticket: Long): String? {
        val notice = when {
            phase == UnifiedPhase.SCANNING && guidance in FlowCode.UNSUPPORTED_QR..FlowCode.ADDRESS_TOO_LONG_UNAVAILABLE_NETWORK ->
                org.json.JSONObject("{\"event\":{\"phase\":\"unsupported\",\"result\":{\"code\":\"unsupported_qr\",\"detectedNetwork\":null}}}")
            phase == UnifiedPhase.CANDIDATE -> org.json.JSONObject("{\"event\":{\"phase\":\"candidate\",\"result\":{}}}")
            else -> org.json.JSONObject()
        }
        if (mailbox && !retired && revision > hintedRevision) {
            notice.put("hint", revision)
            hintedRevision = revision
        }
        return notice.toString()
    }

    private fun deliveredChanged(): LifecycleResult = deliver(LifecycleEffect.UNIFIED_CHANGED)

    override fun state(ticket: Long): Int =
        (phase and 0xff) or ((kind and 0xff) shl 8) or ((flags and 0xffff) shl 16)
    override fun progress(ticket: Long): Long = (unique.toLong() shl 32) or (expected.toLong() and 0xffff_ffffL)

}

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class UnifiedScanCoordinatorTest {
    private class Fixture(var ready: Boolean = false, val withCapture: Boolean = true,
        val registrationElapsed: Long = 0, queuedMain: Boolean = false, val rootGeneration: Long = 1,
        replayCase: org.json.JSONObject? = null) {
        val revocations = mutableListOf<Boolean>()
        val selectedHints = mutableListOf<Map<String, Any?>>()
        var protections = 0
        val id = "1".repeat(64); val alias = "2".repeat(64); val selectedAlias = "3".repeat(64)
        val scheduler = UnifiedScheduler(queuedMain)
        var awake = false
        val idle = AndroidIdlePreferenceController({ awake }, { awake = it }, scheduler)
        val keepAwake = AndroidRequestKeepAwakeController(idle)
        val gate = AndroidVaultStorageGate(); var root = gate.reserveOwner()
        val cameras = CameraAdmissionRegistry()
        val events = mutableListOf<Map<String, Any?>>()
        var physical: CameraAdmission? = null
        var capture: ScanCaptureRecord? = null
        var captureUse: AndroidVaultStorageGate.Use? = null
        var stops = 0; var releasedViews = 0; var rootReleases = 0; var registrations = 0; var rebinds = 0
        var stoppedSelected = 0; var targetCancelOrigins = mutableListOf<Boolean>()
        var targetOwned = false; var targetCancelled = 0; var targetHidden = 0
        var roundFailure: VaultFailure? = null
        var failReleaseCapture = false
        var foreground = true
        private var tickets = 0L
        val native = ScriptedUnifiedNative(selectedAlias).also { it.ready = ready; it.replayCase = replayCase }
        val target = object : UnifiedScanTarget {
            override fun round(id: String, round: UnifiedRoundAdoption, capture: ScanCaptureRecord,
                activate: Boolean): Result<Map<String, Any?>> = runCatching {
                roundFailure?.also { roundFailure = null }?.let { throw it }
                if (!activate || !foreground) throw VaultFailure(VaultFailureCode.CANCELLED)
                capture.selectRequest(capture.source, selectedAlias, round.unique, round.expected)
                targetOwned = true
                mapOf("version" to 1, "id" to id, "handle" to selectedAlias, "phase" to "scanning",
                    "replacementCandidate" to false, "signingRound" to true)
            }
            override fun address(id: String, stop: UnifiedStoppedTransfer): Result<Map<String, Any?>> = runCatching {
                stop.claim(selectedAlias); targetOwned = true
                mapOf("version" to 1, "id" to id, "handle" to selectedAlias)
            }
            override fun cameraStopped(id: String, handle: String): Boolean {
                stoppedSelected++
                val record = capture ?: return false
                return targetOwned && handle == selectedAlias && record.selectedBinding?.handle == selectedAlias &&
                    record.closedAndDrained
            }
            override fun current(id: String, selection: String, handle: String) =
                targetOwned && id == this@Fixture.id && handle == selectedAlias
            override fun cancel(id: String, selection: String, handle: String?, userCancelled: Boolean,
                completion: (Result<Unit>) -> Unit) {
                targetCancelOrigins.add(userCancelled)
                if (handle != selectedAlias) { completion(Result.success(Unit)); return }
                targetCancelled++; targetOwned = false
                completion(Result.success(Unit))
            }
            override fun hidden(id: String, selection: String, completion: (Result<Unit>) -> Unit) {
                targetHidden++
                if (targetOwned) completion(Result.failure(VaultFailure(VaultFailureCode.BUSY)))
                else completion(Result.success(Unit))
            }
        }
        val coordinator = AndroidUnifiedScanCoordinator(
            scheduler, native, { root.privateWork?.ticket ?: (7000L + ++tickets) }, target,
            { foreground },
            { handle ->
                registrations++
                val begun = cameras.beginScan(handle, CameraPurpose.UNIFIED)
                scheduler.clock += registrationElapsed
                if (begun && withCapture) {
                    val admission = checkNotNull(cameras.reserve(42, handle))
                    physical = admission
                    captureUse = root.acquireUse()
                    val record = ScanCaptureRecord(ScanCaptureSource(rootGeneration, id, handle,
                        registrations.toLong(), admission), object : ScanCaptureResources {
                        override fun stop(record: ScanCaptureRecord) { stops++ }
                        override fun rebindConsumer(record: ScanCaptureRecord, previous: Long, next: Long): Boolean {
                            rebinds++; return previous == 1L && next == 2L
                        }
                        override fun appWorkDrained(record: ScanCaptureRecord) {
                            record.observeChannelRetired(record.source)
                            captureUse?.close(); captureUse = null
                            record.observeCaptureUseClosed(record.source)
                        }
                        override fun releasePresentation(record: ScanCaptureRecord) { releasedViews++ }
                    })
                    capture = record; check(cameras.associateRecord(admission, record))
                }
                begun
            },
            { handle, reply -> cameras.stopUnified(handle, reply) },
            cameras::retireUnifiedStop,
            { _, _ -> },
            { selectedHints.add(it) },
            { events.add(it) },
            { _, userCancelled -> revocations.add(userCancelled) },
            { protections++ },
            { _, verified -> rootReleases++; if (verified) { root.close(); root = gate.reserveOwner() } else root.abandon() },
            { requestId, handle, generation -> capture?.takeIf {
                it.source.id == requestId && it.source.handle == handle && it.source.generation == generation
            } },
            { record, binding -> cameras.transferConsumer(record.source.admission, binding.handle) != null &&
                record.rebindSelectedConsumer(binding) },
            { record -> if (failReleaseCapture) false else if (cameras.recordFor(record.source.admission) === record)
                cameras.complete(record.source.admission) else !cameras.hasOwner },
            { if (registrations == 0) alias else "4".repeat(64) },
            beginKeepAwake = keepAwake::begin,
            endKeepAwake = { keepAwake.end(it) },
        )

        init {
            native.coordinator = coordinator
            native.host = { coordinator.effect(it) }
        }

        fun start(purpose: UnifiedScanPurpose = UnifiedScanPurpose.ANY) = coordinator.start(id, purpose).getOrThrow()
        fun command(method: String = "adoptUnifiedScan") =
            UnifiedScanCommand(method, id, physical?.handle ?: alias, registrations.toLong())
        fun frame(text: String = "ur:test-request/public") =
            coordinator.frame(checkNotNull(physical), text.encodeToByteArray())
        fun adopt(done: (Result<Map<String, Any?>>) -> Unit) = coordinator.adopt(command(), done)
        fun adoptNow(): Map<String, Any?> {
            var result: Result<Map<String, Any?>>? = null; adopt { result = it }
            scheduler.drain()
            return checkNotNull(result).getOrThrow()
        }
        fun selection(select: String = "request") =
            coordinator.selection(command("acknowledgeUnifiedScanSelection").copy(
                selection = select, selectedHandle = selectedAlias))
        fun stopped() {
            val record = checkNotNull(capture)
            record.observeConcealed(record.source); record.observeEndpointRetired(record.source)
            record.observeUnbound(record.source); record.observeCameraClosed(record.source)
        }
    }

    @Test fun scanFlowFixtureMatchesNativeRelayContract() {
        val root = org.json.JSONObject(File("../../../fixtures/app/scan_flow_v1.json").readText())
        val events = root.getJSONObject("events")
        assertEquals(LifecycleEvent.UNIFIED_SCAN_START, events.getInt("unifiedScanStart"))
        assertEquals(LifecycleEvent.UNIFIED_CAMERA_QUIET, events.getInt("cameraQuiet"))
        assertEquals(LifecycleEvent.UNIFIED_CAMERA_CLOSED, events.getInt("cameraClosed"))
        assertEquals(LifecycleEvent.UNIFIED_SELECTED, events.getInt("selected"))
        assertEquals(LifecycleEvent.UNIFIED_WORK_FAILED, events.getInt("workFailed"))
        assertEquals(LifecycleEvent.UNIFIED_SELECTION_SEEN, events.getInt("selectionSeen"))
        assertEquals(LifecycleEvent.UNIFIED_CANCEL, events.getInt("cancel"))
        assertEquals(LifecycleEvent.UNIFIED_CANCELLED_HIDDEN, events.getInt("cancelledHidden"))
        assertEquals(LifecycleEvent.UNIFIED_SELECTED_RETIRED, events.getInt("selectedRetired"))
        assertEquals(LifecycleEvent.UNIFIED_EFFECTS_DONE, events.getInt("effectsDone"))
        val effects = root.getJSONObject("effects")
        assertEquals(LifecycleEffect.UNIFIED_CAMERA_REGISTER, effects.getInt("cameraRegister"))
        assertEquals(LifecycleEffect.UNIFIED_CAMERA_FENCE, effects.getInt("cameraFence"))
        assertEquals(LifecycleEffect.UNIFIED_CAMERA_CLOSE, effects.getInt("cameraClose"))
        assertEquals(LifecycleEffect.UNIFIED_COVER, effects.getInt("cover"))
        assertEquals(LifecycleEffect.UNIFIED_RETIRE, effects.getInt("retire"))
        assertEquals(LifecycleEffect.UNIFIED_CHANGED, effects.getInt("changed"))
        val facts = root.getJSONObject("facts")
        assertEquals(AdmissionFact.FOREGROUND, facts.getInt("foreground"))
        assertEquals(AdmissionFact.ADDRESS_ONLY, facts.getInt("addressOnly"))
        assertEquals(AdmissionFact.CAPTURE_CLOSED, facts.getInt("captureClosed"))
        assertTrue(root.getString("singlePartRequest").startsWith("ur:vv-round-request/"))
        assertEquals(6, root.getJSONArray("cases").length())
    }

    @Test fun scanFlowFixtureReplaysEveryCaseThroughCoordinator() {
        val root = org.json.JSONObject(File("../../../fixtures/app/scan_flow_v1.json").readText())
        val cases = root.getJSONArray("cases")
        assertEquals(6, cases.length())
        for (index in 0 until cases.length()) {
            val case = cases.getJSONObject(index)
            val name = case.getString("name")
            val f = Fixture(replayCase = case)
            assertEquals(name, "scanning", f.start()["phase"])
            val accepted = f.frame(case.getString("fragment"))
            val recorded = case.getJSONObject("fragmentResult")
            val effects = recorded.getInt("effects")
            val terminal = effects and (LifecycleEffect.UNIFIED_CAMERA_FENCE or
                LifecycleEffect.UNIFIED_CAMERA_CLOSE or LifecycleEffect.UNIFIED_RETIRE)
            assertEquals(name, recorded.getInt("status") == 0 && terminal != 0, accepted)
            assertEquals(name, case.getString("fragment"), f.native.lastFragment)
            val snap = case.getJSONObject("snapshot")
            val state = f.native.state(0)
            assertEquals(name, snap.getInt("phase"), state and 0xff)
            assertEquals(name, snap.getInt("kind"), (state ushr 8) and 0xff)
            assertEquals(name, snap.getInt("flags"), state ushr 16)
            assertEquals(name, snap.getInt("phase") == UnifiedPhase.SCANNING, f.coordinator.allowsCamera(f.alias))
        }
    }

    @Test fun singlePartRequestFromFirstFrameThroughAdoptionReachesCameraStop() {
        val f = Fixture(ready = true); f.start()
        assertTrue(f.frame())
        assertTrue(f.events.any { it["phase"] == "candidate" })
        var adopted: Result<Map<String, Any?>>? = null
        f.adopt { adopted = it }
        assertNull("A ready request waits for its physical capture close", adopted)
        assertFalse(f.capture!!.closedAndDrained)
        f.stopped()
        f.scheduler.drain()
        val reply = checkNotNull(adopted).getOrThrow()
        assertEquals("scanReady", reply["requestState"])
        assertEquals("request", reply["selection"])
        assertEquals(1, f.stoppedSelected)
        assertTrue("Adoption closes the capture before exposing a ready request", f.capture!!.closedAndDrained)
        assertEquals(1, f.stops)
        assertEquals(1, f.rebinds)
        assertFalse(f.coordinator.allowsCamera(f.alias))
        assertTrue(f.selection().isSuccess)
        assertFalse(f.coordinator.hasOwner)
    }

    @Test fun refusedSinglePartAdoptionKeepsTypedRefusalAndAllowsNextScanCamera() {
        val f = Fixture(); f.start(); assertTrue(f.frame())
        assertTrue(f.events.any { it["phase"] == "candidate" })
        f.native.adoptRefusal = VaultStatusCode.INVALID_INPUT
        var outcome: Result<Map<String, Any?>>? = null
        f.adopt { outcome = it }
        f.stopped(); f.scheduler.drain()
        val failure = checkNotNull(outcome).exceptionOrNull() as VaultFailure
        assertEquals(VaultFailureCode.INVALID_INPUT, failure.code)
        assertEquals(FlowCode.NATIVE to VaultStatusCode.INVALID_INPUT, f.native.lastFlowFailure)
        assertFalse(f.coordinator.hasCleanupFault)
        val cancel = f.command("cancelUnifiedScan")
        var cancelled: Result<Map<String, Any?>>? = null
        f.coordinator.cancel(cancel) { cancelled = it }
        f.scheduler.drain()
        assertEquals("revoked", cancelled?.getOrThrow()?.get("status"))
        var hidden: Result<Map<String, Any?>>? = null
        f.coordinator.cancelledHidden(f.command("acknowledgeUnifiedScanCancelledHidden")) { hidden = it }
        f.scheduler.drain()
        assertEquals("closed", hidden?.getOrThrow()?.get("status"))
        assertFalse(f.coordinator.hasOwner)
        assertFalse(f.coordinator.hasCleanupFault)
        assertEquals("scanning", f.start()["phase"])
        assertTrue(f.cameras.hasOwner)
        assertTrue(f.coordinator.allowsCamera(checkNotNull(f.physical).handle))
    }

    @Test fun multiPartRequestFromFirstFrameTransfersCaptureForRemainingFramesAndStops() {
        val f = Fixture(ready = false); f.start()
        assertTrue(f.frame())
        val reply = f.adoptNow()
        assertEquals("scanning", reply["requestState"])
        val capture = checkNotNull(f.capture)
        assertEquals(f.selectedAlias, capture.selectedBinding?.handle)
        assertEquals(1, f.rebinds)
        assertFalse("A partial request keeps its physical capture", capture.closedAndDrained)
        assertEquals(0, f.stoppedSelected)
        assertEquals(0, f.stops)
        val acknowledged = f.selection().getOrThrow()
        assertEquals("adopted", acknowledged["status"])
        assertFalse(f.coordinator.hasOwner)
        // The selected signing round keeps the same capture and confirms its
        // stop after the final frame; closing it releases the camera receipt.
        capture.close {}
        f.stopped()
        f.scheduler.drain()
        assertTrue(capture.closedAndDrained)
        assertTrue(f.target.cameraStopped(f.id, f.selectedAlias))
        assertEquals(1, f.stoppedSelected)
        assertEquals(1, f.stops)
    }

    @Test fun guidanceFrameKeepsTheScannerOpenThroughTheBridge() {
        val f = Fixture(); f.start()
        f.native.nextGuidance = true
        assertFalse("Guidance is not a terminal candidate", f.frame("unrelated"))
        assertTrue(f.events.any { it["phase"] == "unsupported" })
        assertEquals(FlowCode.UNSUPPORTED_QR, f.native.guidance)
        assertTrue(f.coordinator.allowsCamera(f.alias))
        assertNull("Guidance never selects", f.capture?.selectedBinding)
        assertEquals(0, f.stops)
    }

    @Test fun secondAdoptIsBusyWithoutClearingFirstCompletion() {
        val f = Fixture(ready = true); f.start(); assertTrue(f.frame())
        var first: Result<Map<String, Any?>>? = null
        var second: Result<Map<String, Any?>>? = null
        f.adopt { first = it }
        f.adopt { second = it }
        assertEquals(VaultFailureCode.BUSY, (checkNotNull(second).exceptionOrNull() as VaultFailure).code)
        assertNull(first)
        f.stopped()
        f.scheduler.drain()
        assertEquals("scanReady", checkNotNull(first).getOrThrow()["requestState"])
    }

    @Test fun adoptionResourceLimitKeepsTypedRefusalWithoutCleanupFault() {
        val f = Fixture(); f.start(); assertTrue(f.frame())
        f.roundFailure = VaultFailure(VaultFailureCode.RESOURCE_LIMIT)
        var outcome: Result<Map<String, Any?>>? = null
        f.adopt { outcome = it }
        f.scheduler.drain()
        assertEquals(VaultFailureCode.RESOURCE_LIMIT, (checkNotNull(outcome).exceptionOrNull() as VaultFailure).code)
        assertEquals(FlowCode.NATIVE to 13, f.native.lastFlowFailure)
        assertFalse(f.coordinator.hasCleanupFault)
    }

    @Test fun transientInactivityKeepsScanAndRestoresWakeGrant() {
        val f = Fixture(); f.start(); assertTrue(f.awake)
        f.foreground = false
        assertFalse(f.coordinator.frame(checkNotNull(f.physical), byteArrayOf(1)))
        f.keepAwake.revokeAll(); assertFalse(f.awake)
        f.coordinator.restoreKeepAwake(); assertFalse(f.awake)
        f.foreground = true
        f.coordinator.restoreKeepAwake(); assertTrue(f.awake)
        assertEquals(UnifiedPhase.SCANNING, f.native.phase)
        assertEquals(0, f.stops)
    }

    @Test fun cameraFailureReleasesWakeBeforeItsCaptureDrains() {
        val f = Fixture(); f.start(); assertTrue(f.awake)
        f.coordinator.cameraFailure(f.alias, VaultFailureCode.UNAVAILABLE)
        assertFalse(f.awake)
        assertTrue(f.coordinator.hasOwner)
    }

    @Test fun lostSelectionReplyThenInterruptLeavesSelectedOwner() {
        val f = Fixture(); f.start(); assertTrue(f.frame()); f.adoptNow()
        assertTrue(f.selection().isSuccess)
        assertTrue(f.targetOwned)
        f.coordinator.interrupt()
        assertEquals(0, f.targetCancelled)
        assertTrue(f.targetOwned)
    }

    @Test fun rootReleaseFailureLatchesCleanupFaultAndFailsHiddenAck() {
        val f = Fixture(); f.start()
        f.coordinator.cancel(f.command("cancelUnifiedScan")) {}
        f.scheduler.drain()
        val capture = checkNotNull(f.capture)
        capture.close {}; f.stopped(); f.scheduler.drain()
        f.failReleaseCapture = true
        var hidden: Result<Map<String, Any?>>? = null
        f.coordinator.cancelledHidden(f.command("acknowledgeUnifiedScanCancelledHidden")) { hidden = it }
        f.scheduler.drain()
        assertTrue(f.coordinator.hasCleanupFault)
        assertTrue(checkNotNull(hidden).isFailure)
    }

    @Test fun cancelledDuringAdoptionCompletesClosedAndAllowsFreshScan() {
        val f = Fixture(ready = true); f.start(); assertTrue(f.frame())
        var adopted: Result<Map<String, Any?>>? = null
        f.adopt { adopted = it }
        var revoked: Result<Map<String, Any?>>? = null
        f.coordinator.cancel(f.command("cancelUnifiedScan")) { revoked = it }
        assertEquals("revoked", revoked?.getOrThrow()?.get("status"))
        var hidden: Result<Map<String, Any?>>? = null
        f.coordinator.cancelledHidden(f.command("acknowledgeUnifiedScanCancelledHidden")) { hidden = it }
        assertNull("The acknowledgement waits for the pending adoption", hidden)
        f.stopped(); f.scheduler.drain()
        assertEquals("closed", hidden?.getOrThrow()?.get("status"))
        assertTrue(checkNotNull(adopted).isFailure)
        assertFalse(f.coordinator.hasOwner)
        assertFalse(f.coordinator.hasCleanupFault)
        assertFalse(f.cameras.hasOwner)
        assertEquals("scanning", f.start()["phase"])
    }

    @Test fun cancellationRetiresThroughEffectsAndReleasesTheRootAfterHidden() {
        val f = Fixture(); f.start()
        var reply: Result<Map<String, Any?>>? = null
        f.coordinator.cancel(f.command("cancelUnifiedScan")) { reply = it }
        f.scheduler.drain()
        assertEquals("revoked", reply?.getOrThrow()?.get("status"))
        assertFalse(f.coordinator.allowsCamera(f.alias))
        val capture = checkNotNull(f.capture)
        capture.close {}
        f.stopped()
        f.scheduler.drain()
        var hidden: Result<Map<String, Any?>>? = null
        f.coordinator.cancelledHidden(f.command("acknowledgeUnifiedScanCancelledHidden")) { hidden = it }
        f.scheduler.drain()
        assertEquals("closed", hidden?.getOrThrow()?.get("status"))
        assertFalse(f.coordinator.hasOwner)
        assertFalse(f.coordinator.hasCleanupFault)
        assertEquals(1, f.rootReleases)
        assertFalse(f.cameras.hasOwner)
    }

    @Test fun selectedReadyEventHintsReadsConsumesAndPresentationRetire() {
        val f = Fixture(); f.native.adoptExpected = 3; f.start(); assertTrue(f.frame())
        val adopted = f.adoptNow()
        assertEquals("scanning", adopted["requestState"])
        assertTrue(f.selection().isSuccess)
        assertFalse(f.coordinator.hasOwner)
        val beforeEvents = f.events.size
        val ready = mapOf(
            "version" to 1, "kind" to "sharedSpend", "id" to f.id,
            "phase" to "scanReady", "result" to mapOf("handle" to f.selectedAlias),
        )
        val observed = checkNotNull(f.coordinator.observeSelectedEvent(ready, 3 to 3))
        assertNotEquals(0, observed.effects and LifecycleEffect.UNIFIED_CHANGED)
        assertEquals(2, f.selectedHints.single()["revision"])
        assertEquals("Selected-state hints never emit a direct unified event", beforeEvents, f.events.size)
        val read = UnifiedScanCommand("readSelectedScanState", f.id, f.selectedAlias)
        val snapshot = f.coordinator.readSelected(read)
        assertEquals("snapshot", snapshot["status"])
        assertEquals(2, snapshot["revision"])
        assertEquals("scanReady", snapshot["phase"])
        assertEquals(false, snapshot["consumed"])
        assertEquals(mapOf("uniqueFragments" to 3, "expectedFragments" to 3), snapshot["progress"])
        val consumed = f.coordinator.consumeSelected(read.copy(method = "consumeSelectedScanState", revision = 2))
        assertEquals("consumed", consumed["status"])
        assertEquals(true, f.coordinator.readSelected(read)["consumed"])
        // The selected review's rendered-hidden acknowledgement retires the mailbox.
        f.coordinator.selectedRetired(f.id)
        assertEquals("retired", f.coordinator.readSelected(read)["status"])
    }
}
