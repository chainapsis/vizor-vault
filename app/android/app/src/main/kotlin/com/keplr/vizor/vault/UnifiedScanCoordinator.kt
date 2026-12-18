package com.keplr.vizor.vault

import java.security.SecureRandom
import java.util.Locale

internal interface UnifiedScanTarget {
    fun address(id: String, stop: UnifiedStoppedTransfer): Result<Map<String, Any?>>
    fun round(id: String, first: UnifiedRoundAdoption, capture: ScanCaptureRecord, activate: Boolean): Result<Map<String, Any?>>
    fun cameraStopped(id: String, handle: String): Boolean
    fun current(id: String, selection: String, handle: String): Boolean
    fun cancel(id: String, selection: String, handle: String?, userCancelled: Boolean, completion: (Result<Unit>) -> Unit)
    fun hidden(id: String, selection: String, completion: (Result<Unit>) -> Unit)
}

/**
 * Relays one unified scan to Rust. Rust owns classification, candidate bytes,
 * the selection mailbox, selection decisions and retirement; this object keeps
 * the capture record, aliases, OS effects and channel replies and runs what
 * Rust returns.
 */
internal class AndroidUnifiedScanCoordinator(
    private val scheduler: VaultScheduler,
    private val native: UnifiedFlowNative,
    private val ticket: () -> Long?,
    private val target: UnifiedScanTarget,
    private val foreground: () -> Boolean,
    private val registerCamera: (String) -> Boolean,
    private val stopCamera: (String, (Result<UnifiedCaptureStop>) -> Unit) -> Unit,
    private val retireCamera: (UnifiedCaptureStop) -> Boolean,
    private val selected: (String, String) -> Unit,
    private val selectedStateChanged: (Map<String, Any?>) -> Unit,
    private val event: (Map<String, Any?>) -> Unit,
    private val revoke: (String, Boolean) -> Unit,
    private val protect: () -> Unit,
    private val releaseRoot: (String, Boolean) -> Unit,
    private val captureForSource: (String, String, Long) -> ScanCaptureRecord?,
    private val installConsumer: (ScanCaptureRecord, SelectedScanBinding) -> Boolean,
    private val releaseCapture: (ScanCaptureRecord) -> Boolean,
    private val identity: () -> String = {
        ByteArray(32).also(SecureRandom()::nextBytes).joinToString("") { "%02x".format(it) }
    },
    private val beginKeepAwake: (String) -> Boolean = { true },
    private val endKeepAwake: (String) -> Unit = {},
) {
    private data class Key(val id: String, val handle: String, val generation: Long) {
        fun base(): Map<String, Any?> = mapOf("version" to 1, "id" to id, "handle" to handle, "generation" to generation)
    }

    private class Operation(val key: Key, val ticket: Long, val purpose: UnifiedScanPurpose) {
        var capture: ScanCaptureRecord? = null
        var frameAdmission: CameraAdmission? = null
        var stopped: Result<UnifiedCaptureStop>? = null
        var stopping = false
        var stopCallbacks = mutableListOf<(Result<UnifiedCaptureStop>) -> Unit>()
        var candidatePublished = false
        var errorPublished = false
        var lastGuidance: Pair<Int, Int>? = null
        var selection: String? = null
        var selectedHandle: String? = null
        var selectedRequestReady = false
        var selectionAcknowledged = false
        var adoptRunning = false
        var adoptCompletion: ((Result<Map<String, Any?>>) -> Unit)? = null
        var userCancelled = false
        var cleanupStarted = false
        var cleanupResult: Result<Unit>? = null
        var cleanupRunning = false
        var cleanupReported = false
        var cleanupFault = false
        var hidden = false
        var hiddenRunning = false
        var unpublished = false
        var cameraRegistrationFailed = false
        var cancelRequested = false
        var hiddenWaiters = mutableListOf<(Result<Map<String, Any?>>) -> Unit>()
    }

    private data class Selected(
        val ticket: Long,
        val id: String,
        val handle: String,
        var kind: String,
        var retired: Boolean = false,
        var lastHintedRevision: Int = 0,
        var unique: Int = 0,
        var expected: Int = 0,
    )

    private var generation = 0L
    private var operation: Operation? = null
    private var selectedInfo: Selected? = null
    private var lastClosed: Key? = null
    private var fault = false
    val hasCleanupFault get() = fault
    val hasOwner get() = operation != null

    fun owns(id: String) = operation?.key?.id == id
    fun passiveSelection(id: String) = operation?.let {
        it.key.id == id && it.selection != null && !it.selectionAcknowledged
    } == true
    fun ownsCamera(handle: String) = operation?.key?.handle == handle
    fun allowsCamera(handle: String): Boolean {
        val current = operation ?: return false
        if (fault || !foreground()) return false
        if (current.key.handle == handle) return phase(current) == UnifiedPhase.SCANNING
        if (current.selectedHandle == handle && current.selection == "request") {
            return phase(current) == UnifiedPhase.HANDOFF && !current.selectionAcknowledged
        }
        return false
    }
    fun captureSourceGeneration(handle: String): Long? = operation?.takeIf {
        it.key.handle == handle && !fault && phase(it) == UnifiedPhase.SCANNING
    }?.key?.generation

    private fun phase(current: Operation): Int = native.snapshot(current.ticket).phase

    fun start(id: String, purpose: UnifiedScanPurpose): Result<Map<String, Any?>> = runCatching {
        scheduler.requireMain()
        if (fault) fail(VaultFailureCode.STORAGE)
        if (!foreground()) fail(VaultFailureCode.INACTIVE)
        if (operation != null) fail(VaultFailureCode.BUSY)
        if (unifiedIdentity(id) == null) fail(VaultFailureCode.NATIVE)
        val alias = unifiedIdentity(identity()) ?: fail(VaultFailureCode.STORAGE)
        if (generation == Long.MAX_VALUE) { fault = true; fail(VaultFailureCode.STORAGE) }
        val work = ticket() ?: fail(VaultFailureCode.STORAGE)
        val key = Key(id, alias, ++generation)
        selectedInfo = null
        val current = Operation(key, work, purpose).also { operation = it }
        try {
            val facts = AdmissionFact.ADDRESS_ONLY.takeIf { purpose == UnifiedScanPurpose.ADDRESS } ?: 0
            val started = send(current, LifecycleEvent.UNIFIED_SCAN_START, extra = facts)
            if (started.status != 0) {
                operation = null
                fail(statusFailure(started.status).code)
            }
            if (current.cameraRegistrationFailed) {
                current.unpublished = true
                send(current, LifecycleEvent.UNIFIED_WORK_FAILED)
                fail(VaultFailureCode.BUSY)
            }
            live(current)
            current.key.base() + mapOf("phase" to "scanning")
        } catch (failure: Exception) {
            current.unpublished = true
            if (operation === current && phase(current) != UnifiedPhase.CLOSING &&
                phase(current) != UnifiedPhase.DRAINED && phase(current) != UnifiedPhase.CLOSED) {
                send(current, LifecycleEvent.UNIFIED_CANCEL)
            }
            throw failure
        }
    }

    /** Feeds one decoded frame to Rust; Rust copies any accepted candidate. */
    fun frame(admission: CameraAdmission, bytes: ByteArray): Boolean {
        scheduler.requireMain()
        if (operation?.key?.handle != admission.handle) return false
        try {
            val current = operation?.takeIf { it.key.handle == admission.handle } ?: return false
            if (!foreground()) return false
            if (fault) fail(VaultFailureCode.STORAGE)
            val capture = captureForSource(current.key.id, current.key.handle, current.key.generation)
                ?: fail(VaultFailureCode.STORAGE)
            if (capture.source.admission != admission) fail(VaultFailureCode.STORAGE)
            current.capture = capture
            current.frameAdmission = admission
            val result = native.fragment(current.ticket, bytes)
            if (result.status != 0) return false
            // The Rust reply decides: a candidate fences or closes the capture,
            // and a terminal classification retires the flow. Guidance keeps the
            // scanner open and lets the next frame replace the duplicate one.
            return result.effects and (LifecycleEffect.UNIFIED_CAMERA_FENCE or
                LifecycleEffect.UNIFIED_CAMERA_CLOSE or LifecycleEffect.UNIFIED_RETIRE) != 0
        } catch (_: Exception) {
            return false
        } finally {
            bytes.fill(0)
        }
    }

    fun adopt(command: UnifiedScanCommand, completion: (Result<Map<String, Any?>>) -> Unit) {
        scheduler.requireMain()
        var current: Operation? = null
        try {
            val active = exact(command); current = active; live(active)
            if (active.adoptCompletion != null || active.adoptRunning) fail(VaultFailureCode.BUSY)
            val snapshot = native.snapshot(active.ticket)
            if (snapshot.phase != UnifiedPhase.CANDIDATE) fail(VaultFailureCode.BUSY)
            val selection = when (snapshot.kind) {
                FlowKind.ADDRESS -> "address"
                FlowKind.REQUEST -> "request"
                else -> fail(VaultFailureCode.STORAGE)
            }
            val capture = active.capture ?: fail(VaultFailureCode.STORAGE)
            active.selection = selection
            active.adoptCompletion = completion
            active.adoptRunning = true
            if (selection == "address") {
                if (!capture.closedAndDrained) fail(VaultFailureCode.STORAGE)
                val status = native.adoptAddress(active.ticket)
                if (status != 0) {
                    val failure = statusFailure(status)
                    reportWorkFailed(active, failure.code == VaultFailureCode.STORAGE)
                    fail(failure.code)
                }
                val stopped = UnifiedCaptureStop(active.key.handle, capture.source.admission).transfer(capture.source.admission)
                val session = try { target.address(active.key.id, stopped).getOrThrow() }
                finally { active.selectedHandle = stopped.selectedHandle }
                val handle = prepareAdopt(active, selection, capture, session)
                finishAdopt(active, selection, capture, session, handle, Result.success(Unit))
            } else {
                val packet = native.adoptRound(active.ticket) ?: run {
                    reportWorkFailed(active, true); fail(VaultFailureCode.STORAGE)
                }
                val round = UnifiedRoundAdoption.consume(packet)
                round.use {
                    if (round.scan.contentEquals(active.key.handle.encodeToByteArray())) fail(VaultFailureCode.STORAGE)
                    active.selection = selection
                    active.selectedRequestReady = round.ready
                    val session = try {
                        target.round(active.key.id, round, capture, foreground()).getOrThrow()
                    } finally { active.selectedHandle = capture.selectedBinding?.handle }
                    active.selectedHandle = active.selectedHandle ?: session["handle"] as? String
                    val handle = prepareAdopt(active, selection, capture, session)
                    val ready = round.ready
                    if (ready) {
                        capture.close { result -> scheduler.main {
                            finishAdopt(active, selection, capture, session, handle, result)
                        } }
                    } else finishAdopt(active, selection, capture, session, handle, Result.success(Unit))
                }
            }
        } catch (failure: Exception) {
            val active = current
            if (active != null && operation === active) {
                active.adoptRunning = false
                active.adoptCompletion = null
                reportFailure(active, failure)
                completion(Result.failure(failure))
            } else completion(Result.failure(failure))
        }
    }

    /** Validates and installs the selected owner while the capture is still paused. */
    private fun prepareAdopt(current: Operation, selection: String, capture: ScanCaptureRecord,
        session: Map<String, Any?>): String {
        val handle = unifiedIdentity(session["handle"])?.takeIf { it != current.key.handle }
            ?: current.selectedHandle ?: fail(VaultFailureCode.STORAGE)
        if (current.selectedHandle != handle) fail(VaultFailureCode.STORAGE)
        current.selectedHandle = handle
        validateSession(current, session, selection)
        if (selection == "request") {
            val binding = capture.selectedBinding ?: fail(VaultFailureCode.STORAGE)
            if (binding.handle != handle || !installConsumer(capture, binding)) fail(VaultFailureCode.STORAGE)
        } else if (!capture.selectAddress(capture.source, handle)) fail(VaultFailureCode.STORAGE)
        if (!target.current(current.key.id, selection, handle)) fail(VaultFailureCode.CANCELLED)
        return handle
    }

    private fun finishAdopt(current: Operation, selection: String, capture: ScanCaptureRecord,
        session: Map<String, Any?>, handle: String, outcome: Result<Unit>) {
        try {
            outcome.getOrThrow()
            if (operation !== current) fail(VaultFailureCode.CANCELLED)
            if (current.selectedRequestReady && (!capture.closedAndDrained || !target.cameraStopped(current.key.id, handle))) {
                fail(VaultFailureCode.STORAGE)
            }
            val before = native.snapshot(current.ticket)
            selectedInfo = Selected(current.ticket, current.key.id, handle, selection,
                lastHintedRevision = before.revision, unique = before.uniqueFragments,
                expected = before.expectedFragments)
            current.adoptRunning = false
            val captureClosed = if (selection == "request" && current.selectedRequestReady) AdmissionFact.CAPTURE_CLOSED else 0
            val facts = if (current.selectedRequestReady && capture.closedAndDrained) captureClosed else 0
            val selectedResult = send(current, LifecycleEvent.UNIFIED_SELECTED, extra = facts)
            val post = native.snapshot(current.ticket)
            if (selectedResult.status != 0 ||
                (selectedResult.effects and LifecycleEffect.UNIFIED_RETIRE) != 0) {
                fail(VaultFailureCode.CANCELLED)
            }
            selected(current.key.id, selection)
            val reply = current.key.base().toMutableMap()
            reply["selection"] = selection
            reply["session"] = session
            if (selection == "request") {
                val ready = post.flags and FlowFlag.MAILBOX_READY != 0
                reply["requestState"] = if (ready) "scanReady" else "scanning"
                reply["progress"] = mapOf("uniqueFragments" to post.uniqueFragments,
                    "expectedFragments" to post.expectedFragments)
            }
            val completion = current.adoptCompletion
            current.adoptCompletion = null
            completion?.invoke(Result.success(reply))
        } catch (failure: Exception) {
            current.adoptRunning = false
            val completion = current.adoptCompletion
            current.adoptCompletion = null
            reportFailure(current, failure)
            completion?.invoke(Result.failure(failure))
        }
    }

    fun selection(command: UnifiedScanCommand): Result<Map<String, Any?>> = runCatching {
        scheduler.requireMain()
        val current = exact(command); live(current)
        val capture = current.capture ?: fail(VaultFailureCode.STORAGE)
        val handle = current.selectedHandle ?: fail(VaultFailureCode.CANCELLED)
        val kind = current.selection ?: fail(VaultFailureCode.CANCELLED)
        val snapshot = native.snapshot(current.ticket)
        if (snapshot.phase != UnifiedPhase.HANDOFF || command.selection != kind ||
            command.selectedHandle != handle || !target.current(current.key.id, kind, handle) ||
            !capture.acknowledgeSelection(capture.source, handle, kind)) fail(VaultFailureCode.CANCELLED)
        val selectedResult = send(current, LifecycleEvent.UNIFIED_SELECTION_SEEN)
        if (selectedResult.status != 0) fail(VaultFailureCode.CANCELLED)
        val ready = snapshot.flags and FlowFlag.MAILBOX_READY != 0
        if (kind == "address" || ready) endKeepAwake(current.key.id)
        current.selectionAcknowledged = true
        selectedInfo?.let { info ->
            info.lastHintedRevision = maxOf(info.lastHintedRevision, snapshot.revision)
            info.unique = snapshot.uniqueFragments
            info.expected = snapshot.expectedFragments
        }
        lastClosed = current.key
        operation = null
        current.key.base() + mapOf("status" to "adopted")
    }

    fun selectedClosed(id: String, selection: String, verified: Boolean): Boolean {
        val current = operation?.takeIf {
            it.key.id == id && it.selection == selection && !it.selectionAcknowledged && !it.adoptRunning
        } ?: return false
        val capture = current.capture ?: return false
        val handle = current.selectedHandle ?: return false
        if (!verified || !capture.presentationReleased || target.current(id, selection, handle)) return false
        current.cleanupResult = Result.success(Unit)
        current.cleanupRunning = false
        current.hidden = true
        finalizeClosed(current)
        return true
    }

    fun cancel(command: UnifiedScanCommand, completion: (Result<Map<String, Any?>>) -> Unit) {
        scheduler.requireMain()
        val current = matching(command)
        if (current == null) { completion(Result.success(base(command) + mapOf("status" to "absent"))); return }
        current.userCancelled = true
        current.cancelRequested = true
        send(current, LifecycleEvent.UNIFIED_CANCEL, deliberate = true)
        completion(Result.success(current.key.base() + mapOf("status" to "revoked")))
    }

    fun cancelledHidden(command: UnifiedScanCommand, completion: (Result<Map<String, Any?>>) -> Unit) {
        scheduler.requireMain()
        val current = matching(command)
        if (current == null) {
            completion(if (lastClosed == Key(command.id, command.handle.orEmpty(), command.generation ?: 0))
                Result.success(base(command) + mapOf("status" to "closed"))
            else Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
            return
        }
        if (current.hiddenWaiters.size >= 16) {
            completion(Result.failure(VaultFailure(VaultFailureCode.BUSY))); return
        }
        current.hidden = true
        current.hiddenWaiters.add(completion)
        send(current, LifecycleEvent.UNIFIED_CANCELLED_HIDDEN)
        maybeFinalizeClosed(current)
    }

    fun presentationFailure(id: String) {
        scheduler.main {
            operation?.takeIf { it.key.id == id }?.let { reportFlowFailure(it, FlowCode.UNAVAILABLE) }
        }
    }
    fun interrupt() {
        scheduler.requireMain()
        operation?.let { current ->
            current.cancelRequested = true
            send(current, LifecycleEvent.UNIFIED_CANCEL)
        }
    }
    fun restoreKeepAwake() {
        scheduler.requireMain()
        val current = operation ?: return
        if (!fault && phase(current) == UnifiedPhase.SCANNING && foreground()) beginKeepAwake(current.key.id)
    }
    fun cameraFailure(handle: String, code: VaultFailureCode) {
        scheduler.main {
            operation?.takeIf { it.key.handle == handle }?.let { reportFailure(it, VaultFailure(code)) }
        }
    }
    fun unsupported(handle: String) {
        scheduler.main {
            val current = operation?.takeIf { it.key.handle == handle && !fault } ?: return@main
            if (phase(current) == UnifiedPhase.SCANNING) {
                // A byte outside printable ASCII asks Rust to publish unsupported guidance.
                val marker = byteArrayOf(0xFF.toByte())
                try { native.fragment(current.ticket, marker) } finally { marker.fill(0) }
            }
        }
    }
    fun unpublished(id: String) {
        scheduler.main {
            operation?.takeIf { it.key.id == id }?.let { current ->
                current.unpublished = true
                if (phase(current) == UnifiedPhase.SCANNING || phase(current) == UnifiedPhase.STOPPING ||
                    phase(current) == UnifiedPhase.CANDIDATE || phase(current) == UnifiedPhase.TRANSFERRING ||
                    phase(current) == UnifiedPhase.HANDOFF || phase(current) == UnifiedPhase.PASSIVE) {
                    send(current, LifecycleEvent.UNIFIED_CANCEL)
                }
            }
        }
    }
    fun selectedCaptureFailed(id: String, handle: String, reason: VaultFailureCode) {
        scheduler.main {
            val info = selectedInfo?.takeIf { it.id == id && it.handle == handle && !it.retired } ?: return@main
            native.report(info.ticket, FlowReport.FAILURE, flowCode(reason), 0)
        }
    }

    fun readSelected(command: UnifiedScanCommand): Map<String, Any?> {
        scheduler.requireMain()
        val info = selectedInfo
        if (info == null || info.id != command.id || info.handle != command.handle) return absent(command)
        val snapshot = native.snapshot(info.ticket)
        if ((snapshot.flags and FlowFlag.MAILBOX_RETIRED) != 0 || info.retired) {
            return mapOf("version" to 1, "id" to info.id, "handle" to info.handle, "status" to "retired")
        }
        val phase = mailboxPhase(snapshot.flags) ?: return absent(command)
        val result = mutableMapOf<String, Any?>(
            "version" to 1, "id" to info.id, "handle" to info.handle, "status" to "snapshot",
            "revision" to snapshot.revision, "phase" to phase,
            "consumed" to ((snapshot.flags and FlowFlag.CONSUMED) != 0),
        )
        if (phase == "scanning" || phase == "scanReady") {
            result["progress"] = mapOf(
                "uniqueFragments" to snapshot.uniqueFragments,
                "expectedFragments" to snapshot.expectedFragments,
            )
        } else if (phase == "error" && snapshot.refusal in unifiedRefusalStatuses) {
            result["nativeStatus"] = snapshot.refusal.toLong()
        } else {
            result["code"] = flowCodeName(snapshot.guidance)
        }
        return result
    }

    fun consumeSelected(command: UnifiedScanCommand): Map<String, Any?> {
        scheduler.requireMain()
        val info = selectedInfo
        val revision = command.revision ?: throw VaultFailure(VaultFailureCode.CANCELLED)
        if (info == null || info.id != command.id || info.handle != command.handle) {
            return mapOf("version" to 1, "id" to command.id, "handle" to command.handle.orEmpty(),
                "revision" to revision, "status" to "changed")
        }
        val base = mapOf("version" to 1, "id" to info.id, "handle" to info.handle, "revision" to revision)
        return when (native.consume(info.ticket, revision)) {
            FlowConsume.CONSUMED -> base + mapOf("status" to "consumed")
            FlowConsume.CHANGED -> base + mapOf("status" to "changed")
            FlowConsume.BUSY -> throw VaultFailure(VaultFailureCode.BUSY)
            else -> throw VaultFailure(VaultFailureCode.CANCELLED)
        }
    }

    /** Relays selected request facts emitted by the signing round. */
    fun observeSelectedEvent(value: Map<String, Any?>) {
        scheduler.requireMain()
        val info = selectedInfo?.takeIf { !it.retired } ?: return
        val id = value["id"] as? String
        val phase = value["phase"] as? String
        val result = value["result"] as? Map<*, *>
        if (id != info.id) return
        when (phase) {
            "scanProgress" -> {
                val unique = strictInt(result?.get("uniqueFragments")) ?: return
                val expected = strictInt(result?.get("expectedFragments")) ?: return
                info.unique = unique; info.expected = expected
                native.report(info.ticket, FlowReport.PROGRESS, unique, expected)
            }
            "scanReady" -> {
                if (result?.get("handle") as? String != info.handle) return
                native.report(info.ticket, FlowReport.READY, info.unique, info.expected)
            }
            "error" -> {
                val status = (result?.get("nativeStatus") as? Number)?.toLong()
                val code = result?.get("code") as? String
                val extra = status?.takeIf { it in 1..0xffff_ffffL && it.toInt() in unifiedRefusalStatuses }?.toInt() ?: 0
                val flowCode = if (extra != 0) FlowCode.NATIVE else flowCodeForName(code)
                native.report(info.ticket, FlowReport.FAILURE, flowCode, extra)
            }
            "revoked" -> native.report(info.ticket, FlowReport.REVOKED, FlowCode.CANCELLED, 0)
        }
    }

    fun selectedRetired(id: String) {
        scheduler.requireMain()
        val info = selectedInfo ?: return
        if (info.id != id || info.retired) return
        info.retired = true
        var facts = 0
        if (foreground()) facts = facts or AdmissionFact.FOREGROUND
        if (fault) facts = facts or AdmissionFact.CLEANUP_FAULT
        native.event(LifecycleEvent.UNIFIED_SELECTED_RETIRED, info.ticket, facts)
    }

    /** Runs one unified flow effect from the lifecycle driver. */
    fun effect(effect: Int) {
        scheduler.requireMain()
        when (effect) {
            LifecycleEffect.UNIFIED_CAMERA_REGISTER -> cameraRegisterEffect()
            LifecycleEffect.UNIFIED_CAMERA_FENCE -> cameraFenceEffect()
            LifecycleEffect.UNIFIED_CAMERA_CLOSE -> cameraCloseEffect()
            LifecycleEffect.UNIFIED_COVER -> protect()
            LifecycleEffect.UNIFIED_RETIRE -> if (operation != null) retireEffect()
            LifecycleEffect.UNIFIED_CHANGED -> changedEffect()
        }
    }

    private fun cameraRegisterEffect() {
        val current = operation ?: return
        if (!registerCamera(current.key.handle) || !beginKeepAwake(current.key.id)) {
            current.cameraRegistrationFailed = true
        }
    }

    private fun cameraFenceEffect() {
        val current = operation ?: return
        val capture = current.capture ?: captureForSource(current.key.id, current.key.handle, current.key.generation)
            ?: run { send(current, LifecycleEvent.UNIFIED_CAMERA_QUIET, fault = true); return }
        current.capture = capture
        try {
            capture.fence { scheduler.main {
                if (operation !== current) return@main
                val failed = capture.failure != null
                send(current, LifecycleEvent.UNIFIED_CAMERA_QUIET, fault = failed)
            } }
        } catch (_: Exception) {
            send(current, LifecycleEvent.UNIFIED_CAMERA_QUIET, fault = true)
        }
    }

    private fun cameraCloseEffect() {
        val current = operation ?: return
        if (current.stopping || current.stopped != null) {
            stop(current) { result -> scheduler.main { reportCameraClosed(current, result) } }
            return
        }
        stop(current) { result -> scheduler.main { reportCameraClosed(current, result) } }
    }

    private fun reportCameraClosed(current: Operation, result: Result<UnifiedCaptureStop>) {
        if (operation !== current) return
        send(current, LifecycleEvent.UNIFIED_CAMERA_CLOSED, fault = result.isFailure)
    }

    private fun stop(current: Operation, onStopped: ((Result<UnifiedCaptureStop>) -> Unit)? = null) {
        if (onStopped != null) current.stopCallbacks.add(onStopped)
        if (current.stopped != null) {
            if (current.cleanupStarted) continueRetire(current)
            return
        }
        if (current.stopping) return
        current.stopping = true
        val callback: (Result<UnifiedCaptureStop>) -> Unit = { result -> scheduler.main {
            if (operation !== current || current.stopped != null) return@main
            current.stopped = result
            if (result.isFailure) { fault = true; protect() }
            val callbacks = current.stopCallbacks.toList()
            current.stopCallbacks.clear()
            callbacks.forEach { it(result) }
            if (current.cleanupStarted) continueRetire(current)
        } }
        val capture = current.capture ?: captureForSource(current.key.id, current.key.handle, current.key.generation)?.also { current.capture = it }
        try {
            if (capture != null) capture.close { closed ->
                callback(closed.map { UnifiedCaptureStop(current.key.handle, capture.source.admission) })
            } else stopCamera(current.key.handle, callback)
        } catch (_: Exception) { callback(Result.failure(VaultFailure(VaultFailureCode.STORAGE))) }
    }

    private fun retireEffect() {
        val current = operation ?: return
        if (current.cleanupStarted) return
        current.cleanupStarted = true
        val userCancellation = current.userCancelled && !fault
        endKeepAwake(current.key.id)
        runCatching { revoke(current.key.id, userCancellation) }.onFailure { fault = true; protect() }
        val capture = current.capture ?: captureForSource(current.key.id, current.key.handle, current.key.generation)?.also { current.capture = it }
        capture?.let {
            it.noteFailure(if (fault) VaultFailureCode.STORAGE else VaultFailureCode.CANCELLED)
            it.cancelSource(it.source) {}
        }
        stop(current)
        if (current.stopped != null) continueRetire(current)
    }

    private fun continueRetire(current: Operation) {
        if (operation !== current || !current.cleanupStarted || current.cleanupRunning || current.cleanupResult != null) return
        if (current.stopped == null) return
        current.cleanupRunning = true
        fun done(result: Result<Unit>) {
            if (operation !== current) return
            current.cleanupRunning = false
            if (result.isFailure || current.stopped?.isFailure == true) { fault = true; protect() }
            current.cleanupResult = if (fault) Result.failure(VaultFailure(VaultFailureCode.STORAGE)) else result
            if (current.unpublished && current.capture == null && current.stopped?.getOrNull()?.admission == null) current.hidden = true
            reportEffectsDone(current)
        }
        try {
            val kind = current.selection
            if (kind != null) {
                target.cancel(current.key.id, kind, current.selectedHandle,
                    current.userCancelled && !fault, ::done)
            } else done(Result.success(Unit))
        } catch (_: Exception) { done(Result.failure(VaultFailure(VaultFailureCode.STORAGE))) }
    }

    private fun reportEffectsDone(current: Operation) {
        if (current.cleanupReported) return
        current.cleanupReported = true
        send(current, LifecycleEvent.UNIFIED_EFFECTS_DONE, fault = current.cleanupResult?.isFailure == true)
        if (current.unpublished && current.hidden) {
            val snap = native.snapshot(current.ticket)
            if (snap.phase == UnifiedPhase.DRAINED) {
                send(current, LifecycleEvent.UNIFIED_CANCELLED_HIDDEN)
            }
        }
        maybeFinalizeClosed(current)
    }

    private fun maybeFinalizeClosed(current: Operation) {
        if (operation !== current) return
        if (current.cleanupResult == null) return
        val snapshot = native.snapshot(current.ticket)
        if (snapshot.phase != UnifiedPhase.CLOSED) return
        if (current.unpublished && current.capture == null && current.stopped?.getOrNull()?.admission == null) current.hidden = true
        if (!current.hidden || current.hiddenRunning) return
        current.hiddenRunning = true
        val capture = current.capture
        if (capture != null) {
            if (!capture.acknowledgeCancelledHidden(capture.source) || !releaseCapture(capture)) {
                completeRootClosure(current, Result.failure(VaultFailure(VaultFailureCode.STORAGE))); return
            }
        } else if (current.stopped?.getOrNull()?.let(retireCamera) != true) {
            completeRootClosure(current, Result.failure(VaultFailure(VaultFailureCode.STORAGE))); return
        }
        try {
            current.selection?.let { target.hidden(current.key.id, it) { result -> completeRootClosure(current, result) } }
                ?: completeRootClosure(current, current.cleanupResult ?: Result.success(Unit))
        } catch (_: Exception) { completeRootClosure(current, Result.failure(VaultFailure(VaultFailureCode.STORAGE))) }
    }

    private fun finalizeClosed(current: Operation) {
        if (current.hiddenRunning) return
        current.hiddenRunning = true
        val capture = current.capture
        if (capture != null) {
            if (!capture.acknowledgeCancelledHidden(capture.source) || !releaseCapture(capture)) {
                completeRootClosure(current, Result.failure(VaultFailure(VaultFailureCode.STORAGE))); return
            }
        } else if (current.stopped?.getOrNull()?.let(retireCamera) != true) {
            completeRootClosure(current, Result.failure(VaultFailure(VaultFailureCode.STORAGE))); return
        }
        try {
            current.selection?.let { target.hidden(current.key.id, it) { result -> completeRootClosure(current, result) } }
                ?: completeRootClosure(current, current.cleanupResult ?: Result.success(Unit))
        } catch (_: Exception) { completeRootClosure(current, Result.failure(VaultFailure(VaultFailureCode.STORAGE))) }
    }

    private fun completeRootClosure(current: Operation, result: Result<Unit>) = scheduler.main {
        if (operation !== current) return@main
        if (result.isFailure || current.capture?.presentationReleased == false) { fault = true; protect() }
        if (fault) {
            current.hiddenWaiters.toList().also { current.hiddenWaiters.clear() }
                .forEach { it(Result.failure(VaultFailure(VaultFailureCode.STORAGE))) }
            releaseRoot(current.key.id, false)
            return@main
        }
        endKeepAwake(current.key.id)
        lastClosed = current.key
        operation = null
        releaseRoot(current.key.id, true)
        val reply = Result.success(current.key.base() + mapOf("status" to "closed"))
        current.hiddenWaiters.toList().also { current.hiddenWaiters.clear() }.forEach { it(reply) }
    }

    private fun changedEffect() {
        val current = operation
        val ticket = current?.ticket ?: selectedInfo?.ticket ?: return
        val snapshot = native.snapshot(ticket)
        if (current != null && current.ticket == ticket) {
            if (snapshot.phase == UnifiedPhase.SCANNING) {
                val guidance = snapshot.guidance
                if (guidance in FlowCode.UNSUPPORTED_QR..FlowCode.ADDRESS_TOO_LONG_UNAVAILABLE_NETWORK) {
                    val key = guidance to snapshot.detectedNetwork
                    if (current.lastGuidance != key) {
                        current.lastGuidance = key
                        emit(current, "unsupported", mapOf(
                            "code" to guidanceName(guidance),
                            "detectedNetwork" to networkName(snapshot.detectedNetwork),
                        ))
                    }
                }
            }
            if (snapshot.phase == UnifiedPhase.CANDIDATE && !current.candidatePublished) {
                current.candidatePublished = true
                emit(current, "candidate", emptyMap())
            }
            if (snapshot.phase == UnifiedPhase.CLOSING && !current.errorPublished && isFlowFailure(snapshot)) {
                current.errorPublished = true
                emit(current, "error", mapOf("code" to errorCode(snapshot)))
            }
            if (snapshot.phase == UnifiedPhase.CLOSED && current.cleanupResult != null) {
                maybeFinalizeClosed(current)
            }
        }
        val info = selectedInfo
        if (info != null && info.ticket == ticket && !info.retired) {
            val hasMailbox = (snapshot.flags and (FlowFlag.MAILBOX_SCANNING or FlowFlag.MAILBOX_READY or
                FlowFlag.MAILBOX_ERROR or FlowFlag.MAILBOX_REVOKED)) != 0
            if (hasMailbox && snapshot.revision > info.lastHintedRevision) {
                info.lastHintedRevision = snapshot.revision
                info.unique = snapshot.uniqueFragments
                info.expected = snapshot.expectedFragments
                selectedStateChanged(mapOf(
                    "version" to 1, "id" to info.id, "handle" to info.handle,
                    "revision" to snapshot.revision,
                ))
            }
        }
    }

    private fun reportWorkFailed(current: Operation, cleanupFault: Boolean) {
        if (operation !== current) return
        send(current, LifecycleEvent.UNIFIED_WORK_FAILED, fault = cleanupFault)
    }

    private fun reportFailure(current: Operation, failure: Exception) {
        val code = (failure as? VaultFailure)?.code ?: VaultFailureCode.STORAGE
        if (code == VaultFailureCode.STORAGE) fault = true
        val snapshot = native.snapshot(current.ticket)
        if (snapshot.phase == UnifiedPhase.CLOSING || snapshot.phase == UnifiedPhase.DRAINED ||
            snapshot.phase == UnifiedPhase.CLOSED || current.cleanupStarted) return
        reportFlowFailure(current, flowCode(code))
    }

    private fun reportFlowFailure(current: Operation, code: Int) {
        native.report(current.ticket, FlowReport.FLOW_FAILURE, code,
            if (code == FlowCode.STORAGE) VaultStatusCode.INTERNAL else 0)
    }

    private fun send(current: Operation, event: Int, deliberate: Boolean = false,
        fault: Boolean? = null, extra: Int = 0): LifecycleResult {
        var facts = extra
        if (foreground()) facts = facts or AdmissionFact.FOREGROUND
        if (deliberate) facts = facts or AdmissionFact.DELIBERATE
        if (fault ?: this.fault) facts = facts or AdmissionFact.CLEANUP_FAULT
        return native.event(event, current.ticket, facts)
    }

    private fun matching(command: UnifiedScanCommand) = operation?.takeIf {
        it.key.id == command.id && it.key.handle == command.handle && it.key.generation == command.generation
    }
    private fun exact(command: UnifiedScanCommand) = matching(command) ?: fail(VaultFailureCode.CANCELLED)
    private fun base(command: UnifiedScanCommand) = Key(command.id, command.handle.orEmpty(), command.generation ?: 0).base()
    private fun absent(command: UnifiedScanCommand) = mapOf(
        "version" to 1, "id" to command.id, "handle" to command.handle.orEmpty(), "status" to "absent",
    )
    private fun emit(current: Operation, phase: String, result: Map<String, Any?>) =
        event(current.key.base() + mapOf("phase" to phase, "result" to result))
    private fun live(current: Operation) {
        if (operation !== current || !foreground()) fail(VaultFailureCode.CANCELLED)
        if (fault) fail(VaultFailureCode.STORAGE)
    }
    private fun fail(code: VaultFailureCode): Nothing = throw VaultFailure(code)
    private fun validateSession(current: Operation, session: Map<String, Any?>, selection: String) {
        val fields = setOf("version", "id", "handle") +
            if (selection == "request") setOf("phase", "replacementCandidate", "signingRound") else emptySet()
        if (session.keys != fields || session["version"] !is Int || session["version"] != 1 ||
            session["id"] != current.key.id ||
            selection == "request" && (session["phase"] != "scanning" ||
                session["replacementCandidate"] != false || session["signingRound"] != true)) {
            fail(VaultFailureCode.STORAGE)
        }
    }

    private fun statusFailure(status: Int): VaultFailure =
        VaultFailure(vaultBeginRejectionFailure(status) ?: unifiedFailure(status))

    private fun mailboxPhase(flags: Int): String? = when {
        flags and FlowFlag.MAILBOX_SCANNING != 0 -> "scanning"
        flags and FlowFlag.MAILBOX_READY != 0 -> "scanReady"
        flags and FlowFlag.MAILBOX_ERROR != 0 -> "error"
        flags and FlowFlag.MAILBOX_REVOKED != 0 -> "revoked"
        else -> null
    }

    private fun isFlowFailure(snapshot: UnifiedFlowSnapshot): Boolean {
        if (snapshot.phase != UnifiedPhase.CLOSING) return false
        if (snapshot.refusal != 0) return true
        return snapshot.guidance != FlowCode.NONE
    }

    private fun errorCode(snapshot: UnifiedFlowSnapshot): String {
        if (snapshot.refusal != 24 && snapshot.refusal != 0) {
            return unifiedFailure(snapshot.refusal).name.lowercase(Locale.ROOT)
        }
        return flowCodeName(snapshot.guidance)
    }

    private fun flowCode(code: VaultFailureCode): Int = when (code) {
        VaultFailureCode.INACTIVE -> FlowCode.INACTIVE
        VaultFailureCode.BUSY -> FlowCode.BUSY
        VaultFailureCode.CANCELLED -> FlowCode.CANCELLED
        VaultFailureCode.EXPIRED -> FlowCode.EXPIRED
        VaultFailureCode.DENIED -> FlowCode.DENIED
        VaultFailureCode.UNAVAILABLE -> FlowCode.UNAVAILABLE
        VaultFailureCode.STORAGE -> FlowCode.STORAGE
        VaultFailureCode.RESOURCE_LIMIT -> FlowCode.STORAGE
        VaultFailureCode.SCAN_PURPOSE_REQUEST_NOT_ALLOWED -> FlowCode.SCAN_PURPOSE_REQUEST_NOT_ALLOWED
        VaultFailureCode.RETIRED_REQUEST, VaultFailureCode.UNSUPPORTED_REQUEST,
        VaultFailureCode.UNSUPPORTED_VERSION, VaultFailureCode.NATIVE -> FlowCode.NATIVE
        else -> FlowCode.NATIVE
    }

    private fun flowCodeForName(name: String?): Int = when (name) {
        "inactive" -> FlowCode.INACTIVE
        "busy" -> FlowCode.BUSY
        "cancelled" -> FlowCode.CANCELLED
        "expired" -> FlowCode.EXPIRED
        "denied" -> FlowCode.DENIED
        "unavailable" -> FlowCode.UNAVAILABLE
        "camera_permission" -> FlowCode.CAMERA_PERMISSION
        "unsupported_qr" -> FlowCode.UNSUPPORTED_QR
        "storage" -> FlowCode.STORAGE
        "scan_purpose_request_not_allowed" -> FlowCode.SCAN_PURPOSE_REQUEST_NOT_ALLOWED
        else -> FlowCode.NATIVE
    }

    private fun flowCodeName(code: Int): String = when (code) {
        FlowCode.UNSUPPORTED_QR -> "unsupported_qr"
        FlowCode.PAYMENT_LINK -> "payment_link"
        FlowCode.ADDRESS_MALFORMED -> "address_malformed"
        FlowCode.ADDRESS_TOO_LONG -> "address_too_long"
        FlowCode.ADDRESS_TOO_LONG_WRONG_NETWORK -> "address_too_long_wrong_network"
        FlowCode.ADDRESS_TOO_LONG_UNAVAILABLE_NETWORK -> "address_too_long_unavailable_network"
        FlowCode.INACTIVE -> "inactive"
        FlowCode.BUSY -> "busy"
        FlowCode.CANCELLED -> "cancelled"
        FlowCode.EXPIRED -> "expired"
        FlowCode.DENIED -> "denied"
        FlowCode.UNAVAILABLE -> "unavailable"
        FlowCode.CAMERA_PERMISSION -> "camera_permission"
        FlowCode.STORAGE -> "storage"
        FlowCode.SCAN_PURPOSE_REQUEST_NOT_ALLOWED -> "scan_purpose_request_not_allowed"
        else -> "native"
    }

    private fun guidanceName(code: Int) = flowCodeName(code)

    private fun networkName(value: Int): String? = when (value) {
        1 -> "mainnet"
        2 -> "testnet"
        3 -> "regtest"
        else -> null
    }

    private fun strictInt(value: Any?): Int? = value as? Int
}
