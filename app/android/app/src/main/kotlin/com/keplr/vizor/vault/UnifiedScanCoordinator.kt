package com.keplr.vizor.vault

import java.security.SecureRandom
import java.util.Locale
import org.json.JSONObject

internal interface UnifiedScanTarget {
    fun address(id: String, stop: UnifiedStoppedTransfer): Result<Map<String, Any?>>
    fun round(id: String, first: UnifiedRoundAdoption, capture: ScanCaptureRecord, activate: Boolean): Result<Map<String, Any?>>
    fun cameraStopped(id: String, handle: String): Boolean
    fun current(id: String, selection: String, handle: String): Boolean
    fun cancel(id: String, selection: String, handle: String?, userCancelled: Boolean, completion: (Result<Unit>) -> Unit)
    fun hidden(id: String, selection: String, completion: (Result<Unit>) -> Unit)
}

/** Relays one unified scan to Rust: OS capture, aliases, effects and replies. */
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

    private class Operation(val key: Key, val ticket: Long) {
        var capture: ScanCaptureRecord? = null
        var stopped: Result<UnifiedCaptureStop>? = null
        var stopping = false
        var stopCallbacks = mutableListOf<(Result<UnifiedCaptureStop>) -> Unit>()
        var selection: String? = null
        var selectedHandle: String? = null
        var selectionAcknowledged = false
        var adoptRunning = false
        var adoptCompletion: ((Result<Map<String, Any?>>) -> Unit)? = null
        var userCancelled = false
        var cleanupResult: Result<Unit>? = null
        var hidden = false
        var unpublished = false
        var cameraRegistrationFailed = false
        var hiddenWaiters = mutableListOf<(Result<Map<String, Any?>>) -> Unit>()
    }

    private data class Selected(val ticket: Long, val id: String, val handle: String)

    private var generation = 0L
    private var operation: Operation? = null
    private var selectedInfo: Selected? = null
    private var lastClosed: Key? = null
    private var fault = false
    val hasCleanupFault get() = fault
    val hasOwner get() = operation != null
    fun owns(id: String) = operation?.key?.id == id
    fun ownsCamera(handle: String) = operation?.key?.handle == handle
    fun passiveSelection(id: String) = operation?.let {
        it.key.id == id && it.selection != null && !it.selectionAcknowledged
    } == true
    private fun phaseOf(state: Int) = state and 0xff
    private fun kindOf(state: Int) = (state ushr 8) and 0xff
    private fun flagsOf(state: Int) = state ushr 16
    private fun phase(current: Operation) = phaseOf(native.state(current.ticket))
    private fun need(ok: Boolean, code: VaultFailureCode) { if (!ok) fail(code) }

    fun allowsCamera(handle: String): Boolean {
        val current = operation ?: return false
        if (fault || !foreground()) return false
        return if (current.key.handle == handle) phase(current) == UnifiedPhase.SCANNING
        else current.selectedHandle == handle && current.selection == "request" &&
            phase(current) == UnifiedPhase.HANDOFF && !current.selectionAcknowledged
    }
    fun captureSourceGeneration(handle: String): Long? = operation?.takeIf {
        it.key.handle == handle && !fault && phase(it) == UnifiedPhase.SCANNING
    }?.key?.generation

    fun start(id: String, purpose: UnifiedScanPurpose): Result<Map<String, Any?>> = runCatching {
        scheduler.requireMain()
        if (fault) fail(VaultFailureCode.STORAGE)
        need(foreground(), VaultFailureCode.INACTIVE)
        need(operation == null, VaultFailureCode.BUSY)
        need(unifiedIdentity(id) != null, VaultFailureCode.NATIVE)
        val alias = unifiedIdentity(identity()) ?: fail(VaultFailureCode.STORAGE)
        if (generation == Long.MAX_VALUE) { fault = true; fail(VaultFailureCode.STORAGE) }
        val current = Operation(Key(id, alias, ++generation), ticket() ?: fail(VaultFailureCode.STORAGE))
        selectedInfo = null; operation = current
        try {
            val started = send(current, LifecycleEvent.UNIFIED_SCAN_START,
                extra = if (purpose == UnifiedScanPurpose.ADDRESS) AdmissionFact.ADDRESS_ONLY else 0)
            if (started.status != 0) { operation = null; fail(statusFailure(started.status).code) }
            if (current.cameraRegistrationFailed) {
                current.unpublished = true
                send(current, LifecycleEvent.UNIFIED_WORK_FAILED)
                fail(VaultFailureCode.BUSY)
            }
            live(current)
            current.key.base() + mapOf("phase" to "scanning")
        } catch (failure: Exception) {
            current.unpublished = true
            if (operation === current && phase(current) < UnifiedPhase.CLOSING) send(current, LifecycleEvent.UNIFIED_CANCEL)
            throw failure
        }
    }

    /** Feeds one decoded frame to Rust; Rust copies any accepted candidate. */
    fun frame(admission: CameraAdmission, bytes: ByteArray): Boolean {
        scheduler.requireMain()
        val current = operation?.takeIf { it.key.handle == admission.handle } ?: return false
        try {
            if (!foreground() || fault) return false
            val capture = captureForSource(current.key.id, current.key.handle, current.key.generation) ?: return false
            if (capture.source.admission != admission) return false
            current.capture = capture
            val result = native.fragment(current.ticket, bytes)
            return result.status == 0 && result.effects and (LifecycleEffect.UNIFIED_CAMERA_FENCE or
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
            val active = exact(command); live(active)
            need(active.adoptCompletion == null && !active.adoptRunning, VaultFailureCode.BUSY)
            val state = native.state(active.ticket)
            need(phaseOf(state) == UnifiedPhase.CANDIDATE, VaultFailureCode.BUSY)
            val selection = when (kindOf(state)) {
                FlowKind.ADDRESS -> "address"; FlowKind.REQUEST -> "request"; else -> fail(VaultFailureCode.STORAGE)
            }
            val capture = active.capture ?: fail(VaultFailureCode.STORAGE)
            current = active
            active.selection = selection; active.adoptCompletion = completion; active.adoptRunning = true
            if (selection == "address") {
                need(capture.closedAndDrained, VaultFailureCode.STORAGE)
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
                finishAdopt(active, selection, capture, session, handle, false, Result.success(Unit))
            } else {
                val packet = native.adoptRound(active.ticket) ?: run {
                    reportWorkFailed(active, true); fail(VaultFailureCode.STORAGE)
                }
                UnifiedRoundAdoption.consume(packet).use { round ->
                    need(!round.scan.contentEquals(active.key.handle.encodeToByteArray()), VaultFailureCode.STORAGE)
                    val session = try { target.round(active.key.id, round, capture, foreground()).getOrThrow() }
                    finally { active.selectedHandle = capture.selectedBinding?.handle }
                    active.selectedHandle = active.selectedHandle ?: session["handle"] as? String
                    val handle = prepareAdopt(active, selection, capture, session)
                    if (!round.ready) finishAdopt(active, selection, capture, session, handle, false, Result.success(Unit))
                    else capture.close { result -> scheduler.main {
                        finishAdopt(active, selection, capture, session, handle, true, result)
                    } }
                }
            }
        } catch (failure: Exception) {
            val active = current
            if (active != null && operation === active) {
                active.adoptRunning = false; active.adoptCompletion = null
                reportFailure(active, failure)
            }
            completion(Result.failure(failure))
        }
    }

    private fun prepareAdopt(current: Operation, selection: String, capture: ScanCaptureRecord,
        session: Map<String, Any?>): String {
        val handle = unifiedIdentity(session["handle"])?.takeIf { it != current.key.handle }
            ?: current.selectedHandle ?: fail(VaultFailureCode.STORAGE)
        need(current.selectedHandle == handle, VaultFailureCode.STORAGE)
        current.selectedHandle = handle
        validateSession(current, session, selection)
        if (selection == "request") {
            val binding = capture.selectedBinding ?: fail(VaultFailureCode.STORAGE)
            need(binding.handle == handle && installConsumer(capture, binding), VaultFailureCode.STORAGE)
        } else need(capture.selectAddress(capture.source, handle), VaultFailureCode.STORAGE)
        need(target.current(current.key.id, selection, handle), VaultFailureCode.CANCELLED)
        return handle
    }

    private fun finishAdopt(current: Operation, selection: String, capture: ScanCaptureRecord,
        session: Map<String, Any?>, handle: String, ready: Boolean, outcome: Result<Unit>) {
        try {
            outcome.getOrThrow()
            need(operation === current, VaultFailureCode.CANCELLED)
            need(!ready || capture.closedAndDrained && target.cameraStopped(current.key.id, handle),
                VaultFailureCode.STORAGE)
            selectedInfo = Selected(current.ticket, current.key.id, handle)
            current.adoptRunning = false
            val selectedResult = send(current, LifecycleEvent.UNIFIED_SELECTED,
                extra = if (ready && capture.closedAndDrained) AdmissionFact.CAPTURE_CLOSED else 0)
            need(selectedResult.status == 0 && selectedResult.effects and LifecycleEffect.UNIFIED_RETIRE == 0,
                VaultFailureCode.CANCELLED)
            selected(current.key.id, selection)
            val flags = flagsOf(native.state(current.ticket))
            val reply = current.key.base().toMutableMap().apply {
                put("selection", selection); put("session", session)
                if (selection == "request") {
                    val progress = native.progress(current.ticket)
                    put("requestState", if (flags and FlowFlag.MAILBOX_READY != 0) "scanReady" else "scanning")
                    put("progress", mapOf("uniqueFragments" to (progress ushr 32).toInt(),
                        "expectedFragments" to progress.toInt()))
                }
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
        val state = native.state(current.ticket)
        need(phaseOf(state) == UnifiedPhase.HANDOFF && command.selection == kind &&
            command.selectedHandle == handle && target.current(current.key.id, kind, handle) &&
            capture.acknowledgeSelection(capture.source, handle, kind), VaultFailureCode.CANCELLED)
        need(send(current, LifecycleEvent.UNIFIED_SELECTION_SEEN).status == 0, VaultFailureCode.CANCELLED)
        if (kind == "address" || flagsOf(state) and FlowFlag.MAILBOX_READY != 0) endKeepAwake(current.key.id)
        current.selectionAcknowledged = true
        lastClosed = current.key; operation = null
        current.key.base() + mapOf("status" to "adopted")
    }

    fun selectedClosed(id: String, selection: String, verified: Boolean): Boolean {
        val current = operation?.takeIf {
            it.key.id == id && it.selection == selection && !it.selectionAcknowledged && !it.adoptRunning
        } ?: return false
        val capture = current.capture ?: return false
        val handle = current.selectedHandle ?: return false
        if (!verified || !capture.presentationReleased || target.current(id, selection, handle)) return false
        current.cleanupResult = Result.success(Unit); current.hidden = true
        finalizeClosed(current)
        return true
    }

    fun cancel(command: UnifiedScanCommand, completion: (Result<Map<String, Any?>>) -> Unit) {
        scheduler.requireMain()
        val current = matching(command)
        if (current == null) { completion(Result.success(base(command) + mapOf("status" to "absent"))); return }
        current.userCancelled = true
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
        if (current.hiddenWaiters.size >= 16) { completion(Result.failure(VaultFailure(VaultFailureCode.BUSY))); return }
        current.hidden = true; current.hiddenWaiters.add(completion)
        send(current, LifecycleEvent.UNIFIED_CANCELLED_HIDDEN)
        maybeFinalizeClosed(current)
    }

    fun presentationFailure(id: String) = scheduler.main {
        operation?.takeIf { it.key.id == id }?.let { reportFlowFailure(it, FlowCode.UNAVAILABLE) }
    }
    fun interrupt() { scheduler.requireMain(); operation?.let { send(it, LifecycleEvent.UNIFIED_CANCEL) } }
    fun restoreKeepAwake() {
        scheduler.requireMain()
        val current = operation ?: return
        if (!fault && phase(current) == UnifiedPhase.SCANNING && foreground()) beginKeepAwake(current.key.id)
    }
    fun cameraFailure(handle: String, code: VaultFailureCode) = scheduler.main {
        operation?.takeIf { it.key.handle == handle }?.let { reportFailure(it, VaultFailure(code)) }
    }
    fun unsupported(handle: String) = scheduler.main {
        val current = operation?.takeIf { it.key.handle == handle && !fault } ?: return@main
        if (phase(current) == UnifiedPhase.SCANNING) {
            val marker = byteArrayOf(0xFF.toByte())
            try { native.fragment(current.ticket, marker) } finally { marker.fill(0) }
        }
    }
    fun unpublished(id: String) = scheduler.main {
        operation?.takeIf { it.key.id == id }?.let { current ->
            current.unpublished = true
            if (phase(current) < UnifiedPhase.CLOSING) send(current, LifecycleEvent.UNIFIED_CANCEL)
        }
    }
    fun selectedCaptureFailed(id: String, handle: String, reason: VaultFailureCode) = scheduler.main {
        val info = selectedInfo?.takeIf { it.id == id && it.handle == handle } ?: return@main
        if ((flagsOf(native.state(info.ticket)) and FlowFlag.MAILBOX_RETIRED) != 0) return@main
        native.report(info.ticket, FlowReport.FAILURE, flowCode(reason), 0)
    }

    fun readSelected(command: UnifiedScanCommand): Map<String, Any?> {
        scheduler.requireMain()
        val info = selectedInfo?.takeIf { it.id == command.id && it.handle == command.handle }
            ?: return absent(command)
        return decodeJsonMap(native.selectedRead(info.ticket, info.id, info.handle) ?: "")
            ?: absent(command)
    }

    fun consumeSelected(command: UnifiedScanCommand): Map<String, Any?> {
        scheduler.requireMain()
        val revision = command.revision ?: throw VaultFailure(VaultFailureCode.CANCELLED)
        val info = selectedInfo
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

    private fun decodeJsonMap(text: String): Map<String, Any?>? {
        if (text.isEmpty()) return null
        fun value(raw: Any?): Any? = when (raw) {
            JSONObject.NULL, null -> null
            is JSONObject -> raw.keys().asSequence().associateWith { value(raw.get(it)) }
            is String, is Int, is Long, is Boolean -> raw
            is Number -> raw.toLong().takeIf { it > Int.MAX_VALUE || it < Int.MIN_VALUE } ?: raw.toInt()
            else -> null
        }
        return runCatching { value(JSONObject(text)) as? Map<String, Any?> }.getOrNull()
    }

    /** Relays selected request facts emitted by the signing round. */
    fun observeSelectedEvent(
        value: Map<String, Any?>, progress: Pair<Int, Int>? = null,
    ): LifecycleResult? {
        scheduler.requireMain()
        val info = selectedInfo ?: return null
        if (value["id"] as? String != info.id) return null
        val json = runCatching {
            val objectValue = JSONObject(value)
            if (progress != null && value["phase"] == "scanReady") {
                val result = objectValue.optJSONObject("result") ?: JSONObject()
                result.put("uniqueFragments", progress.first).put("expectedFragments", progress.second)
                objectValue.put("result", result)
            }
            objectValue.toString().encodeToByteArray()
        }.getOrNull() ?: return null
        return native.selectedEvent(info.ticket, json, info.handle)
    }

    fun selectedRetired(id: String) {
        scheduler.requireMain()
        val info = selectedInfo?.takeIf { it.id == id } ?: return
        var facts = 0
        if (foreground()) facts = facts or AdmissionFact.FOREGROUND
        if (fault) facts = facts or AdmissionFact.CLEANUP_FAULT
        native.event(LifecycleEvent.UNIFIED_SELECTED_RETIRED, info.ticket, facts)
    }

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
        if (!registerCamera(current.key.handle) || !beginKeepAwake(current.key.id)) current.cameraRegistrationFailed = true
    }

    private fun cameraFenceEffect() {
        val current = operation ?: return
        val capture = current.capture ?: captureForSource(current.key.id, current.key.handle, current.key.generation)
            ?: run { send(current, LifecycleEvent.UNIFIED_CAMERA_QUIET, fault = true); return }
        current.capture = capture
        try {
            capture.fence { scheduler.main {
                if (operation === current) send(current, LifecycleEvent.UNIFIED_CAMERA_QUIET, fault = capture.failure != null)
            } }
        } catch (_: Exception) { send(current, LifecycleEvent.UNIFIED_CAMERA_QUIET, fault = true) }
    }

    private fun cameraCloseEffect() {
        val current = operation ?: return
        stop(current) { result -> scheduler.main {
            if (operation === current) send(current, LifecycleEvent.UNIFIED_CAMERA_CLOSED, fault = result.isFailure)
        } }
    }

    private fun stop(current: Operation, onStopped: (Result<UnifiedCaptureStop>) -> Unit) {
        current.stopped?.let { onStopped(it); return }
        current.stopCallbacks.add(onStopped)
        if (current.stopping) return
        current.stopping = true
        val callback: (Result<UnifiedCaptureStop>) -> Unit = { result -> scheduler.main {
            if (operation !== current || current.stopped != null) return@main
            current.stopped = result
            if (result.isFailure) { fault = true; protect() }
            val callbacks = current.stopCallbacks.toList(); current.stopCallbacks.clear()
            callbacks.forEach { it(result) }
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
        if (current.cleanupResult != null) { reportEffectsDone(current); return }
        endKeepAwake(current.key.id)
        runCatching { revoke(current.key.id, current.userCancelled && !fault) }.onFailure { fault = true; protect() }
        val capture = current.capture ?: captureForSource(current.key.id, current.key.handle, current.key.generation)?.also { current.capture = it }
        capture?.let {
            it.noteFailure(if (fault) VaultFailureCode.STORAGE else VaultFailureCode.CANCELLED)
            it.cancelSource(it.source) {}
        }
        stop(current) { result -> finishRetire(current, result) }
    }

    private fun finishRetire(current: Operation, stopped: Result<UnifiedCaptureStop>) {
        if (operation !== current) return
        if (stopped.isFailure) { fault = true; protect() }
        fun done(result: Result<Unit>) {
            if (operation !== current) return
            current.cleanupResult = if (fault) Result.failure(VaultFailure(VaultFailureCode.STORAGE)) else result
            if (current.unpublished && current.capture == null && current.stopped?.getOrNull()?.admission == null) current.hidden = true
            reportEffectsDone(current)
        }
        try {
            val kind = current.selection
            if (kind != null) target.cancel(current.key.id, kind, current.selectedHandle, current.userCancelled && !fault, ::done)
            else done(Result.success(Unit))
        } catch (_: Exception) { done(Result.failure(VaultFailure(VaultFailureCode.STORAGE))) }
    }

    private fun reportEffectsDone(current: Operation) {
        send(current, LifecycleEvent.UNIFIED_EFFECTS_DONE, fault = current.cleanupResult?.isFailure == true)
        if (current.unpublished && current.hidden && phaseOf(native.state(current.ticket)) == UnifiedPhase.DRAINED) {
            send(current, LifecycleEvent.UNIFIED_CANCELLED_HIDDEN)
        }
        maybeFinalizeClosed(current)
    }

    private fun maybeFinalizeClosed(current: Operation) {
        if (operation !== current || !current.hidden || current.cleanupResult == null) return
        if (phaseOf(native.state(current.ticket)) != UnifiedPhase.CLOSED) return
        finalizeClosed(current)
    }

    private fun finalizeClosed(current: Operation) {
        if (operation !== current) return
        val result = current.cleanupResult ?: return
        current.cleanupResult = null
        val capture = current.capture
        if (capture != null) {
            if (!capture.acknowledgeCancelledHidden(capture.source) || !releaseCapture(capture)) {
                completeRootClosure(current, Result.failure(VaultFailure(VaultFailureCode.STORAGE))); return
            }
        } else if (current.stopped?.getOrNull()?.let(retireCamera) != true) {
            completeRootClosure(current, Result.failure(VaultFailure(VaultFailureCode.STORAGE))); return
        }
        try {
            current.selection?.let { target.hidden(current.key.id, it) { done -> completeRootClosure(current, done) } }
                ?: completeRootClosure(current, result)
        } catch (_: Exception) { completeRootClosure(current, Result.failure(VaultFailure(VaultFailureCode.STORAGE))) }
    }

    private fun completeRootClosure(current: Operation, result: Result<Unit>) = scheduler.main {
        if (operation !== current) return@main
        if (result.isFailure || current.capture?.presentationReleased == false) { fault = true; protect() }
        if (fault) {
            current.hiddenWaiters.toList().also { current.hiddenWaiters.clear() }
                .forEach { it(Result.failure(VaultFailure(VaultFailureCode.STORAGE))) }
            releaseRoot(current.key.id, false); return@main
        }
        endKeepAwake(current.key.id); lastClosed = current.key; operation = null
        releaseRoot(current.key.id, true)
        val reply = Result.success(current.key.base() + mapOf("status" to "closed"))
        current.hiddenWaiters.toList().also { current.hiddenWaiters.clear() }.forEach { it(reply) }
    }

    private fun changedEffect() {
        val current = operation
        val ticket = current?.ticket ?: selectedInfo?.ticket ?: return
        decodeJsonMap(native.notice(ticket) ?: "")?.let { notice ->
            val event = notice["event"] as? Map<*, *>
            val phase = event?.get("phase") as? String
            val result = event?.get("result") as? Map<*, *>
            if (current != null && phase != null && result != null) {
                @Suppress("UNCHECKED_CAST")
                emit(current, phase, result as Map<String, Any?>)
            }
            (notice["hint"] as? Number)?.let { revision ->
                selectedInfo?.let { info ->
                    selectedStateChanged(mapOf(
                        "version" to 1, "id" to info.id, "handle" to info.handle, "revision" to revision.toInt(),
                    ))
                }
            }
        }
        if (current != null) maybeFinalizeClosed(current)
    }

    private fun reportWorkFailed(current: Operation, cleanupFault: Boolean) {
        if (operation === current) send(current, LifecycleEvent.UNIFIED_WORK_FAILED, fault = cleanupFault)
    }

    private fun reportFailure(current: Operation, failure: Exception) {
        val typed = failure as? VaultFailure
        val code = typed?.code ?: VaultFailureCode.STORAGE
        if (code == VaultFailureCode.STORAGE) fault = true
        if (phase(current) >= UnifiedPhase.CLOSING) return
        val status = refusalStatus(typed)
        reportFlowFailure(current, flowCode(code),
            if (status != 0) status else if (code == VaultFailureCode.STORAGE) VaultStatusCode.INTERNAL else 0)
    }

    private fun refusalStatus(failure: VaultFailure?): Int {
        failure ?: return 0
        failure.nativeStatus?.takeIf { it in 1..Int.MAX_VALUE.toLong() }?.let { return it.toInt() }
        return unifiedRefusalStatuses.firstOrNull { unifiedFailure(it) == failure.code } ?: 0
    }

    private fun reportFlowFailure(current: Operation, code: Int, extra: Int = 0) {
        native.report(current.ticket, FlowReport.FLOW_FAILURE, code, extra)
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
        need(session.keys == fields && session["version"] == 1 && session["id"] == current.key.id &&
            (selection != "request" || (session["phase"] == "scanning" &&
                session["replacementCandidate"] == false && session["signingRound"] == true)), VaultFailureCode.STORAGE)
    }
    private fun statusFailure(status: Int): VaultFailure =
        VaultFailure(vaultBeginRejectionFailure(status) ?: unifiedFailure(status))
    private fun flowCode(code: VaultFailureCode): Int =
        native.flowCodeNamed(code.name.lowercase(Locale.ROOT)).takeIf { it >= 0 } ?: FlowCode.NATIVE
}
