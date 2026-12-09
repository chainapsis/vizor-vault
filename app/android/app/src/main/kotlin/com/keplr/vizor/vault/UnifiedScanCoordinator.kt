package com.keplr.vizor.vault

import java.security.SecureRandom
import java.util.Locale

internal interface UnifiedScanNative {
    fun begin(): ByteArray?
    fun messageType(fragment: ByteArray): Int
    fun classifyAddress(address: ByteArray): ByteArray
    fun selectedNetwork(): Int
    fun adoptAddress(neutral: ByteArray, address: ByteArray): ByteArray?
    fun adoptRound(neutral: ByteArray, fragment: ByteArray): ByteArray?
    fun cancel(neutral: ByteArray): Int
}

internal interface UnifiedScanTarget {
    fun address(id: String, lease: AndroidQrLifetimeLease, address: ByteArray, stop: UnifiedStoppedTransfer,
        network: Int): Result<Map<String, Any?>>
    fun round(id: String, first: UnifiedRoundAdoption, capture: ScanCaptureRecord, activate: Boolean): Result<Map<String, Any?>>
    fun cameraStopped(id: String, handle: String): Boolean
    fun current(id: String, selection: String, handle: String): Boolean
    fun cancel(id: String, selection: String, handle: String?, userCancelled: Boolean, completion: (Result<Unit>) -> Unit)
    fun hidden(id: String, selection: String, completion: (Result<Unit>) -> Unit)
}

/** One neutral intake transfers its consumer, never its physical capture or custody owner. */
internal class AndroidUnifiedScanCoordinator(
    private val scheduler: VaultScheduler,
    private val native: UnifiedScanNative,
    private val target: UnifiedScanTarget,
    private val foreground: () -> Boolean,
    private val registerCamera: (String) -> Boolean,
    private val stopCamera: (String, (Result<UnifiedCaptureStop>) -> Unit) -> Unit,
    private val retireCamera: (UnifiedCaptureStop) -> Boolean,
    private val selected: (String, String) -> Unit,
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
    private enum class Phase { SCANNING, STOPPING, CANDIDATE, TRANSFERRING, HANDOFF, CLOSING }
    private data class Key(val id: String, val handle: String, val generation: Long) {
        fun base(): Map<String, Any?> = mapOf("version" to 1, "id" to id, "handle" to handle, "generation" to generation)
    }
    private class Operation(val key: Key, val token: ByteArray, val lifetime: AndroidQrLifetime, val network: Int,
        val purpose: UnifiedScanPurpose) {
        var phase = Phase.SCANNING
        var capture: ScanCaptureRecord? = null
        var frame: ByteArray? = null
        var frameAdmission: CameraAdmission? = null
        var inputSelection: String? = null
        var requestType: VaultUrMessageType? = null
        var stopped: Result<UnifiedCaptureStop>? = null
        var stopping = false
        var lastGuidance: Pair<String, String?>? = null
        var transferRunning = false
        var selection: String? = null
        var selectedRequestReady = false
        var selectedHandle: String? = null
        var cleanupRunning = false
        var wakeReleased = false
        var cleanup: Result<Unit>? = null
        var hidden = false
        var unpublished = false
        var userCancellation = false
        var hiddenRunning = false
        val cancels = mutableListOf<(Result<Map<String, Any?>>) -> Unit>()
        val hiddenWaiters = mutableListOf<(Result<Map<String, Any?>>) -> Unit>()
    }
    private var generation = 0L
    private var operation: Operation? = null
    private var lastClosed: Key? = null
    private var fault = false
    val hasCleanupFault get() = fault
    val hasOwner get() = operation != null
    fun owns(id: String) = operation?.key?.id == id
    fun passiveSelection(id: String) = operation?.let { it.key.id == id && it.selection != null } == true
    fun allowsCamera(handle: String) = operation?.let {
        (it.key.handle == handle && it.phase == Phase.SCANNING || it.selectedHandle == handle && it.phase == Phase.HANDOFF) &&
            foreground() && !fault && it.lifetime.failure(scheduler.now()) == null
    } == true
    fun cameraLifetime(handle: String): AndroidQrLifetime? = operation?.takeIf { it.key.handle == handle }?.lifetime
    fun captureSourceGeneration(handle: String): Long? = operation?.takeIf {
        it.key.handle == handle && it.phase == Phase.SCANNING && !fault
    }?.key?.generation

    fun start(id: String, purpose: UnifiedScanPurpose): Result<Map<String, Any?>> = runCatching {
        scheduler.requireMain()
        if (fault) fail(VaultFailureCode.STORAGE)
        if (!foreground()) fail(VaultFailureCode.INACTIVE)
        if (operation != null) fail(VaultFailureCode.BUSY)
        if (unifiedIdentity(id) == null) fail(VaultFailureCode.NATIVE)
        val alias = unifiedIdentity(identity()) ?: fail(VaultFailureCode.STORAGE)
        if (generation == Long.MAX_VALUE) { fault = true; fail(VaultFailureCode.STORAGE) }
        val key = Key(id, alias, ++generation)
        val begun = try { consumeUnifiedLease(native.begin(), scheduler.now()) }
        catch (failure: Exception) { if (failure !is VaultBeginRejection) fault = true; throw failure }
        val network = native.selectedNetwork()
        if (network !in 1..2) { native.cancel(begun.lease); fail(VaultFailureCode.NATIVE) }
        val current = Operation(key, begun.lease, begun.lifetime, network, purpose).also { operation = it }
        try {
            if (!registerCamera(alias) || !beginKeepAwake(id)) fail(VaultFailureCode.BUSY)
            live(current)
            current.key.base() + mapOf("phase" to "scanning", "lifetime" to lifetime(current))
        } catch (failure: Exception) { current.unpublished = true; retire(current, code(failure)); throw failure }
    }

    /** Takes ownership of the first native-only decoder buffer exactly once. */
    fun frame(admission: CameraAdmission, bytes: ByteArray): Boolean {
        scheduler.requireMain()
        var retained = false
        try {
            val current = operation?.takeIf { it.key.handle == admission.handle && it.phase == Phase.SCANNING } ?: return false
            live(current)
            if (bytes.size > CameraFramePolicy.MAX_FRAGMENT_BYTES) { retire(current, VaultFailureCode.RESOURCE_LIMIT); return true }
            val ascii = bytes.size >= 4 && bytes.all { it.toInt() in 0..127 }
            val text = if (ascii) bytes.toString(Charsets.US_ASCII) else null
            val ur = text?.startsWith("ur:") == true
            val messageType = if (ur) VaultUrMessageType.fromNative(native.messageType(bytes)) else null
            val header = text?.substringBefore('/')?.lowercase(Locale.ROOT)
            if (header == "ur:vv-sign-request" || header == "ur:vv-batch-request" ||
                messageType == VaultUrMessageType.SIGN_REQUEST || messageType == VaultUrMessageType.BATCH_REQUEST) {
                retire(current, VaultFailureCode.UNSUPPORTED_REQUEST, terminalCode = "unsupported_qr")
                return true
            }
            if (messageType == VaultUrMessageType.UNSUPPORTED_PROTOCOL) {
                retire(current, VaultFailureCode.UNSUPPORTED_VERSION)
                return true
            }
            val request = messageType == VaultUrMessageType.ROUND_REQUEST
            if (request && current.purpose == UnifiedScanPurpose.ADDRESS) {
                retire(current, VaultFailureCode.SCAN_PURPOSE_REQUEST_NOT_ALLOWED)
                return true
            }
            if (ur && !request) {
                retire(current, VaultFailureCode.UNSUPPORTED_REQUEST)
                return true
            }
            var classifiedInput = false
            val address = if (!request && bytes.size in 1..4096 && bytes.all { it.toInt() in 0..127 }) {
                classifiedInput = true
                val value = VaultAddressClassification.parse(native.classifyAddress(bytes), bytes.size)
                if (value.status != 0) {
                    if (value.status == 1) false else { retire(current, unifiedFailure(value.status)); return true }
                } else when (value.category) {
                    1 -> true
                    2 -> { guidance(current, sizeGuidance(value.detectedNetwork, current.network)); false }
                    3 -> { guidance(current, "address_malformed" to null); false }
                    4 -> {
                        val prefix = "zcash:".toByteArray(Charsets.US_ASCII)
                        val paymentLink = bytes.size > prefix.size &&
                            prefix.indices.all { bytes[it] == prefix[it] } &&
                            bytes.all { it.toInt() in 0x21..0x7e }
                        guidance(current, (if (paymentLink) "payment_link" else "unsupported_qr") to null)
                        false
                    }
                    else -> fail(VaultFailureCode.STORAGE)
                }
            } else false
            if (!request && !address) {
                if (!classifiedInput && bytes.size <= 4096 && bytes.any { it.toInt() !in 0x21..0x7e }) guidance(current, "unsupported_qr" to null)
                return false
            }
            if (address && bytes.size > 512) fail(VaultFailureCode.STORAGE)
            val capture = captureForSource(current.key.id, current.key.handle, current.key.generation) ?: fail(VaultFailureCode.STORAGE)
            if (capture.source.admission != admission) fail(VaultFailureCode.STORAGE)
            current.capture = capture; current.lastGuidance = null
            current.frame = bytes; retained = true; current.frameAdmission = admission
            current.inputSelection = if (request) "request" else "address"
            current.requestType = messageType
            current.phase = Phase.STOPPING
            if (request) capture.fence { scheduler.main {
                if (operation === current && current.phase == Phase.STOPPING) try {
                    live(current); capture.failure?.let(::fail)
                    current.phase = Phase.CANDIDATE
                    emit(current, "candidate", mapOf("lifetime" to lifetime(current)))
                } catch (failure: Exception) { retire(current, code(failure)) }
            } } else stop(current)
            return true
        } catch (failure: Exception) { operation?.let { retire(it, code(failure)) }; return true }
        finally { if (!retained) bytes.fill(0) }
    }

    private fun stop(current: Operation) {
        if (current.stopping) return
        current.stopping = true
        val capture = current.capture ?: captureForSource(current.key.id, current.key.handle, current.key.generation)?.also { current.capture = it }
        val callback: (Result<UnifiedCaptureStop>) -> Unit = { result -> scheduler.main {
            if (operation === current && current.stopped == null) {
                current.stopped = result
                if (result.isFailure) { fault = true; retire(current, VaultFailureCode.STORAGE) }
                else if (current.phase == Phase.STOPPING && current.inputSelection == "address") try {
                    live(current)
                    if (capture?.closedAndDrained != true || result.getOrThrow().admission != current.frameAdmission) fail(VaultFailureCode.STORAGE)
                    current.phase = Phase.CANDIDATE
                    emit(current, "candidate", mapOf("lifetime" to lifetime(current)))
                } catch (failure: Exception) { retire(current, code(failure)) }
                if (current.phase == Phase.CLOSING) drain(current)
            }
        } }
        try {
            if (capture != null) capture.close { closed -> callback(closed.map { UnifiedCaptureStop(current.key.handle, capture.source.admission) }) }
            else stopCamera(current.key.handle, callback)
        } catch (_: Exception) { callback(Result.failure(VaultFailure(VaultFailureCode.STORAGE))) }
    }

    fun adopt(command: UnifiedScanCommand, completion: (Result<Map<String, Any?>>) -> Unit) {
        scheduler.requireMain()
        var current: Operation? = null
        try {
            val active = exact(command); current = active; live(active)
            if (active.phase != Phase.CANDIDATE) fail(VaultFailureCode.BUSY)
            val capture = active.capture ?: fail(VaultFailureCode.STORAGE)
            val bytes = active.frame ?: fail(VaultFailureCode.STORAGE)
            val observedAt = scheduler.now()
            active.phase = Phase.TRANSFERRING; active.transferRunning = true
            var ready = false
            var progress: Map<String, Int>? = null
            var selectedLifetime: AndroidQrLifetime = active.lifetime
            val selection = checkNotNull(active.inputSelection)
            val session = try {
                if (selection == "request") when (active.requestType) {
                    VaultUrMessageType.ROUND_REQUEST -> UnifiedRoundAdoption.consume(
                        native.adoptRound(active.token, bytes), active.lifetime, scheduler.now(),
                    ).use { round ->
                        if (round.scan.contentEquals(active.token)) fail(VaultFailureCode.STORAGE)
                        active.selection = selection; ready = round.ready
                        active.selectedRequestReady = ready
                        selectedLifetime = round.lifetime
                        progress = mapOf("uniqueFragments" to round.unique, "expectedFragments" to round.expected)
                        try { target.round(active.key.id, round, capture, active.phase == Phase.TRANSFERRING && foreground()).getOrThrow() }
                        finally { active.selectedHandle = capture.selectedBinding?.handle }
                    }
                    else -> fail(VaultFailureCode.UNSUPPORTED_REQUEST)
                } else consumeUnifiedLease(native.adoptAddress(active.token, bytes), scheduler.now()).use { lease ->
                    if (lease.lease.contentEquals(active.token) || !capture.closedAndDrained) fail(VaultFailureCode.STORAGE)
                    active.selection = selection
                    active.selectedHandle = lease.lease.joinToString("") { "%02x".format(it) }
                    selectedLifetime = tighten(active.lifetime, lease.lifetime)
                    val stopped = UnifiedCaptureStop(active.key.handle, capture.source.admission).transfer(capture.source.admission)
                    target.address(active.key.id, AndroidQrLifetimeLease(lease.lease, selectedLifetime), bytes, stopped, active.network).getOrThrow()
                }
            } finally { bytes.fill(0); active.frame = null }
            val handle = unifiedIdentity(session["handle"])?.takeIf { it != active.key.handle } ?: fail(VaultFailureCode.STORAGE)
            if (active.selectedHandle != null && active.selectedHandle != handle) fail(VaultFailureCode.STORAGE)
            active.selectedHandle = handle
            validateSession(active, session, selection, observedAt)
            if (selection == "request") {
                val binding = capture.selectedBinding ?: fail(VaultFailureCode.STORAGE)
                if (binding.handle != handle || !installConsumer(capture, binding)) fail(VaultFailureCode.STORAGE)
            } else if (!capture.selectAddress(capture.source, handle)) fail(VaultFailureCode.STORAGE)
            fun finishReady(outcome: Result<Unit>) {
                try {
                    outcome.getOrThrow(); live(active)
                    if (active.phase != Phase.TRANSFERRING || !target.current(active.key.id, selection, handle)) fail(VaultFailureCode.CANCELLED)
                    if (ready && (!capture.closedAndDrained || !target.cameraStopped(active.key.id, handle))) fail(VaultFailureCode.STORAGE)
                    val currentLifetime = if (selection == "request") {
                        val key = capture.selectedBinding ?: fail(VaultFailureCode.STORAGE)
                        val snapshot = capture.selectedMailbox?.read(key, scheduler.now()) ?: fail(VaultFailureCode.STORAGE)
                        if (snapshot["phase"] != if (ready) "scanReady" else "scanning") {
                            fail(VaultFailureCode.entries.firstOrNull { it.name.lowercase(Locale.ROOT) == snapshot["code"] } ?: VaultFailureCode.STORAGE)
                        }
                        snapshot["lifetime"] ?: fail(VaultFailureCode.EXPIRED)
                    } else selectedLifetime.channelValue(scheduler.now()) ?: fail(VaultFailureCode.EXPIRED)
                    selected(active.key.id, selection)
                    active.phase = Phase.HANDOFF
                    val reply = active.key.base().toMutableMap()
                    reply["selection"] = selection; reply["session"] = session + ("lifetime" to currentLifetime)
                    if (selection == "request") { reply["requestState"] = if (ready) "scanReady" else "scanning"; reply["progress"] = progress }
                    completion(Result.success(reply))
                } catch (failure: Exception) { retire(active, code(failure)); completion(Result.failure(failure)) }
                finally { active.transferRunning = false; if (active.phase == Phase.CLOSING) drain(active) }
            }
            if (ready) capture.close { result -> scheduler.main { finishReady(result) } }
            else finishReady(Result.success(Unit))
        } catch (failure: Exception) {
            current?.let { it.transferRunning = false; retire(it, code(failure)); drain(it) }
            completion(Result.failure(failure))
        }
    }

    fun selection(command: UnifiedScanCommand): Result<Map<String, Any?>> = runCatching {
        scheduler.requireMain()
        val current = exact(command); live(current)
        val capture = current.capture ?: fail(VaultFailureCode.STORAGE)
        val handle = current.selectedHandle ?: fail(VaultFailureCode.CANCELLED)
        val kind = current.selection ?: fail(VaultFailureCode.CANCELLED)
        if (current.phase != Phase.HANDOFF || command.selection != kind || command.selectedHandle != handle ||
            !target.current(current.key.id, kind, handle) || !capture.acknowledgeSelection(capture.source, handle, kind)) fail(VaultFailureCode.CANCELLED)
        current.token.fill(0)
        // A partial request transfers the same grant to its selected scanner.
        // Ready requests and addresses have already left the scan surface.
        if (kind == "address" || current.selectedRequestReady) endKeepAwake(current.key.id)
        operation = null
        current.key.base() + mapOf("status" to "adopted")
    }

    fun selectedClosed(id: String, selection: String, verified: Boolean): Boolean {
        val current = operation?.takeIf { it.key.id == id && it.selection == selection && it.phase == Phase.HANDOFF } ?: return false
        val capture = current.capture ?: return false
        if (!verified || !capture.presentationReleased || current.transferRunning || target.current(id, selection, current.selectedHandle ?: return false)) return false
        current.cleanup = Result.success(Unit); current.hidden = true; current.phase = Phase.CLOSING
        finish(current)
        return true
    }

    fun cancel(command: UnifiedScanCommand, completion: (Result<Map<String, Any?>>) -> Unit) {
        scheduler.requireMain()
        val current = matching(command)
        if (current == null) { completion(Result.success(base(command) + mapOf("status" to "absent"))); return }
        if (current.cancels.size >= 16) { completion(Result.failure(VaultFailure(VaultFailureCode.BUSY))); return }
        current.cancels.add(completion); retire(current, VaultFailureCode.CANCELLED, userCancelled = true); finish(current)
    }
    fun cancelledHidden(command: UnifiedScanCommand, completion: (Result<Map<String, Any?>>) -> Unit) {
        scheduler.requireMain()
        val current = matching(command)
        if (current == null) {
            completion(if (lastClosed == Key(command.id, command.handle.orEmpty(), command.generation ?: 0))
                Result.success(base(command) + mapOf("status" to "closed")) else Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
            return
        }
        if (current.phase != Phase.CLOSING || current.hiddenWaiters.size >= 16) { completion(Result.failure(VaultFailure(VaultFailureCode.BUSY))); return }
        current.hidden = true; current.hiddenWaiters.add(completion); finish(current)
    }
    fun presentationFailure(id: String) { operation?.takeIf { it.key.id == id }?.let { retire(it, VaultFailureCode.UNAVAILABLE) } }
    fun interrupt() { scheduler.requireMain(); operation?.let { retire(it, VaultFailureCode.CANCELLED) } }
    /** Reacquire keep-awake after transient inactivity for a still-live scanning operation only. */
    fun restoreKeepAwake() {
        scheduler.requireMain()
        val current = operation ?: return
        if (!fault && current.phase == Phase.SCANNING && !current.wakeReleased && foreground() &&
            current.lifetime.failure(scheduler.now()) == null) beginKeepAwake(current.key.id)
    }
    fun cameraFailure(handle: String, code: VaultFailureCode) { operation?.takeIf { it.key.handle == handle }?.let { retire(it, code) } }
    fun unsupported(handle: String) { operation?.takeIf { it.key.handle == handle && it.phase == Phase.SCANNING }?.let { guidance(it, "unsupported_qr" to null) } }
    fun unpublished(id: String) { operation?.takeIf { it.key.id == id }?.let { it.unpublished = true; retire(it, VaultFailureCode.CANCELLED) } }

    private fun retire(current: Operation, reason: VaultFailureCode, terminalCode: String? = null, userCancelled: Boolean = false) {
        if (operation !== current) return
        if (reason == VaultFailureCode.STORAGE) fault = true
        val userCancellation = userCancelled && !fault && current.lifetime.failure(scheduler.now()) == null
        if (current.phase == Phase.CLOSING) { if (!userCancellation) { current.userCancellation = false; protect() }; return }
        current.userCancellation = userCancellation
        current.phase = Phase.CLOSING
        scheduler.main {
            if (operation !== current) return@main
            endKeepAwake(current.key.id); current.wakeReleased = true
            if (!current.transferRunning) { current.frame?.fill(0); current.frame = null }
            runCatching { revoke(current.key.id, userCancellation) }.onFailure { fault = true; protect() }
            if (reason != VaultFailureCode.CANCELLED) runCatching { emit(current, "error", mapOf("code" to (terminalCode ?: reason.name.lowercase(Locale.ROOT)))) }
            current.capture = current.capture ?: captureForSource(current.key.id, current.key.handle, current.key.generation)
            current.capture?.let { capture ->
                capture.noteFailure(reason)
                capture.cancelSource(capture.source) {}
            }
            stop(current); drain(current)
        }
    }
    private fun drain(current: Operation) {
        if (operation !== current || current.phase != Phase.CLOSING || !current.wakeReleased || current.transferRunning || current.stopped == null || current.cleanupRunning || current.cleanup != null) return
        current.cleanupRunning = true
        fun done(result: Result<Unit>) {
            if (operation !== current || current.cleanup != null) return
            if (result.isFailure || current.stopped?.isFailure == true) { fault = true; protect() }
            current.cleanup = if (fault) Result.failure(VaultFailure(VaultFailureCode.STORAGE)) else result
            current.token.fill(0)
            if (current.unpublished && current.capture == null && current.stopped?.getOrNull()?.admission == null) current.hidden = true
            finish(current)
        }
        try {
            val kind = current.selection
            if (kind != null) target.cancel(current.key.id, kind, current.selectedHandle, current.userCancellation && !fault, ::done)
            else done(runCatching { if (native.cancel(current.token) !in setOf(0, 2, 5)) fail(VaultFailureCode.STORAGE) })
        } catch (_: Exception) { done(Result.failure(VaultFailure(VaultFailureCode.STORAGE))) }
    }
    private fun finish(current: Operation) {
        if (operation !== current) return
        val cleanup = current.cleanup ?: return
        current.cancels.toList().also { current.cancels.clear() }.forEach { it(cleanup.map { current.key.base() + mapOf("status" to "revoked") }) }
        if (!current.hidden || current.hiddenRunning) return
        current.hiddenRunning = true
        val capture = current.capture
        if (capture != null) {
            if (!capture.acknowledgeCancelledHidden(capture.source) || !releaseCapture(capture)) { completeRootClosure(current, Result.failure(VaultFailure(VaultFailureCode.STORAGE))); return }
        } else if (current.stopped?.getOrNull()?.let(retireCamera) != true) { completeRootClosure(current, Result.failure(VaultFailure(VaultFailureCode.STORAGE))); return }
        try { current.selection?.let { target.hidden(current.key.id, it) { result -> completeRootClosure(current, result) } }
            ?: completeRootClosure(current, cleanup) }
        catch (_: Exception) { completeRootClosure(current, Result.failure(VaultFailure(VaultFailureCode.STORAGE))) }
    }
    private fun completeRootClosure(current: Operation, result: Result<Unit>) = scheduler.main {
        if (operation !== current) return@main
        if (result.isFailure || current.capture?.presentationReleased == false) { fault = true; protect() }
        if (fault) {
            current.hiddenWaiters.toList().also { current.hiddenWaiters.clear() }.forEach { it(Result.failure(VaultFailure(VaultFailureCode.STORAGE))) }
            releaseRoot(current.key.id, false)
            return@main
        }
        current.frame?.fill(0); current.token.fill(0)
        endKeepAwake(current.key.id)
        lastClosed = current.key; operation = null
        releaseRoot(current.key.id, !fault)
        val reply = if (fault) Result.failure(VaultFailure(VaultFailureCode.STORAGE)) else Result.success(current.key.base() + mapOf("status" to "closed"))
        current.hiddenWaiters.toList().also { current.hiddenWaiters.clear() }.forEach { it(reply) }
    }
    private fun matching(command: UnifiedScanCommand) = operation?.takeIf { it.key.id == command.id && it.key.handle == command.handle && it.key.generation == command.generation }
    private fun exact(command: UnifiedScanCommand) = matching(command) ?: fail(VaultFailureCode.CANCELLED)
    private fun base(command: UnifiedScanCommand) = Key(command.id, command.handle.orEmpty(), command.generation ?: 0).base()
    private fun emit(current: Operation, phase: String, result: Map<String, Any?>) = event(current.key.base() + mapOf("phase" to phase, "result" to result))
    private fun lifetime(current: Operation) = current.lifetime.channelValue(scheduler.now()) ?: fail(VaultFailureCode.EXPIRED)
    private fun live(current: Operation) {
        if (operation !== current || !foreground()) fail(VaultFailureCode.CANCELLED)
        if (fault) fail(VaultFailureCode.STORAGE)
        current.lifetime.failure(scheduler.now())?.let(::fail)
    }
    private fun sizeGuidance(detected: Int, selected: Int): Pair<String, String?> = when {
        detected == 3 -> "address_too_long_unavailable_network" to "regtest"
        detected == selected -> "address_too_long" to if (detected == 1) "mainnet" else "testnet"
        detected in 1..2 -> "address_too_long_wrong_network" to if (detected == 1) "mainnet" else "testnet"
        else -> fail(VaultFailureCode.STORAGE)
    }

    private fun guidance(current: Operation, value: Pair<String, String?>) {
        live(current)
        if (native.selectedNetwork() != current.network) fail(VaultFailureCode.STORAGE)
        if (current.lastGuidance == value) return
        current.lastGuidance = value
        emit(current, "unsupported", mapOf("code" to value.first, "detectedNetwork" to value.second))
    }
    private fun tighten(original: AndroidQrLifetime, observed: AndroidQrLifetime) = when {
        original is AndroidQrLifetime.Untimed && observed is AndroidQrLifetime.Untimed -> original
        original is AndroidQrLifetime.Timed && observed is AndroidQrLifetime.Timed -> AndroidQrLifetime.Timed(minOf(original.deadline, observed.deadline))
        else -> fail(VaultFailureCode.STORAGE)
    }
    private fun code(failure: Exception) = (failure as? VaultFailure)?.code ?: VaultFailureCode.STORAGE
    private fun validateSession(current: Operation, session: Map<String, Any?>, selection: String, observedAt: Long) {
        val fields = setOf("version", "id", "handle", "lifetime") +
            if (selection == "request") setOf("phase", "stagedFinalCandidate", "signingRound") else emptySet()
        if (session.keys != fields || session["version"] !is Int || session["version"] != 1 || session["id"] != current.key.id ||
            selection == "request" && (session["phase"] != "scanning" || session["stagedFinalCandidate"] != false ||
                session["signingRound"] != (current.requestType == VaultUrMessageType.ROUND_REQUEST))) fail(VaultFailureCode.STORAGE)
        val life = session["lifetime"] as? Map<*, *> ?: fail(VaultFailureCode.STORAGE)
        if (!AndroidQrLifetime.validatesChannelValue(life)) fail(VaultFailureCode.STORAGE)
        when (val original = current.lifetime) {
            AndroidQrLifetime.Untimed -> if (life["kind"] != "untimed") fail(VaultFailureCode.STORAGE)
            is AndroidQrLifetime.Timed -> if (life["kind"] != "timed" ||
                (life["remainingMs"] as Int) > checkNotNull(original.remainingMilliseconds(observedAt))) fail(VaultFailureCode.STORAGE)
        }
    }
    private fun fail(code: VaultFailureCode): Nothing = throw VaultFailure(code)
}
