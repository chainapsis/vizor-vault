package com.chainapsis.seal

import java.security.SecureRandom
import java.util.Locale

internal interface UnifiedScanNative {
    fun begin(): ByteArray?
    fun classifyAddress(address: ByteArray): ByteArray
    fun selectedNetwork(): Int
    fun adoptAddress(neutral: ByteArray, address: ByteArray): ByteArray?
    fun adoptRound(neutral: ByteArray, fragment: ByteArray): ByteArray?
    fun cancel(neutral: ByteArray): Int
}

internal interface UnifiedScanTarget {
    fun address(id: String, lease: AndroidQrLifetimeLease, address: ByteArray, stop: UnifiedStoppedTransfer,
        network: Int): Result<Map<String, Any?>>
    fun request(id: String, round: UnifiedRoundAdoption, stop: UnifiedStoppedTransfer, activate: Boolean): Result<Map<String, Any?>>
    fun current(id: String, selection: String, handle: String): Boolean
    fun cancel(id: String, selection: String, completion: (Result<Unit>) -> Unit)
    fun hidden(id: String, selection: String, completion: (Result<Unit>) -> Unit)
}

/** One platform transfer fence around the existing single native session owner. */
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
    private val revoke: (String) -> Unit,
    private val releaseRoot: (String, Boolean) -> Unit,
    private val identity: () -> String = {
        ByteArray(32).also(SecureRandom()::nextBytes).joinToString("") { "%02x".format(it) }
    },
    private val beginKeepAwake: (String) -> Boolean = { true },
    private val endKeepAwake: (String) -> Unit = {},
    private val beginPresentation: (String, String, Long) -> Boolean = { _, _, _ -> true },
    private val preparePresentation: (CameraAdmission) -> Boolean = { true },
    private val associatePresentation: (String, CameraAdmission, String, Boolean) -> Boolean = { _, _, _, _ -> true },
    private val clearPresentation: (String) -> Boolean = { true },
    private val presentationAbsent: (String) -> Boolean = { true },
) {
    private enum class Phase { SCANNING, STOPPING, CANDIDATE, TRANSFERRING, HANDOFF, CLOSING }
    private data class Key(val id: String, val handle: String, val generation: Long) {
        fun base(): Map<String, Any?> = mapOf("version" to 1, "id" to id, "handle" to handle, "generation" to generation)
    }
    private class Operation(val key: Key, val token: ByteArray, val lifetime: AndroidQrLifetime, val network: Int) {
        var phase = Phase.SCANNING
        var frame: ByteArray? = null
        var frameAdmission: CameraAdmission? = null
        var inputSelection: String? = null
        var stopped: Result<UnifiedCaptureStop>? = null
        var stopping = false
        var cameraRetired = false
        var lastGuidance: Pair<String, String?>? = null
        var transferRunning = false
        var selection: String? = null
        var selectedHandle: String? = null
        var cleanupRunning = false
        var cleanup: Result<Unit>? = null
        var hidden = false
        var unpublished = false
        var hiddenRunning = false
        var timer: AutoCloseable? = null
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
        it.key.handle == handle && it.phase == Phase.SCANNING && foreground() && !fault && it.lifetime.failure(scheduler.now()) == null
    } == true
    fun cameraLifetime(handle: String): AndroidQrLifetime? = operation?.takeIf { it.key.handle == handle }?.lifetime

    fun start(id: String): Result<Map<String, Any?>> = runCatching {
        scheduler.requireMain()
        if (fault) fail(VaultFailureCode.STORAGE)
        if (!foreground()) fail(VaultFailureCode.INACTIVE)
        if (operation != null) fail(VaultFailureCode.BUSY)
        if (unifiedIdentity(id) == null) fail(VaultFailureCode.NATIVE)
        val alias = unifiedIdentity(identity()) ?: fail(VaultFailureCode.STORAGE)
        if (generation == Long.MAX_VALUE) { fault = true; fail(VaultFailureCode.STORAGE) }
        val key = Key(id, alias, ++generation)
        val begun = try { consumeUnifiedLease(native.begin(), scheduler.now()) }
        catch (failure: Exception) {
            if (failure !is VaultBeginRejection) fault = true
            throw failure
        }
        val network = native.selectedNetwork()
        if (network !in 1..2) {
            native.cancel(begun.lease)
            fail(VaultFailureCode.NATIVE)
        }
        val current = Operation(key, begun.lease, begun.lifetime, network).also { operation = it }
        try {
            if (!registerCamera(alias)) fail(VaultFailureCode.BUSY)
            if (!beginKeepAwake(id)) fail(VaultFailureCode.BUSY)
            if (!beginPresentation(id, alias, key.generation)) fail(VaultFailureCode.STORAGE)
            current.lifetime.remainingMilliseconds(scheduler.now())?.let { remaining ->
                current.timer = scheduler.timeout(remaining.toLong()) {
                    if (operation === current) retire(current, VaultFailureCode.EXPIRED)
                }
            }
            live(current)
            key.base() + mapOf("phase" to "scanning", "lifetime" to lifetime(current))
        } catch (failure: Exception) {
            current.unpublished = true
            retire(current, code(failure))
            throw failure
        }
    }

    /** Takes ownership of one bounded decoder buffer; no input is returned to Dart. */
    fun frame(admission: CameraAdmission, bytes: ByteArray): Boolean {
        scheduler.requireMain()
        var retained = false
        try {
            val current = operation?.takeIf { it.key.handle == admission.handle && it.phase == Phase.SCANNING } ?: return false
            live(current)
            if (bytes.size > CameraFramePolicy.MAX_FRAGMENT_BYTES) { retire(current, VaultFailureCode.RESOURCE_LIMIT); return true }
            val request = bytes.size >= 9 && bytes.all { it.toInt() in 0..127 } &&
                bytes.toString(Charsets.US_ASCII).startsWith("ur:bytes/") && bytes.none { it.toInt() in 65..90 }
            var classifiedInput = false
            val address = if (!request && bytes.size in 1..4096 && bytes.all { it.toInt() in 0..0x7f }) {
                classifiedInput = true
                val classified = VaultAddressClassification.parse(native.classifyAddress(bytes), bytes.size)
                if (classified.status != 0) {
                    if (classified.status == 1) false
                    else { retire(current, unifiedFailure(classified.status)); return true }
                } else when (classified.category) {
                    1 -> true
                    2 -> { guidance(current, sizeGuidance(classified.detectedNetwork, current.network)); false }
                    3 -> { guidance(current, "address_malformed" to null); false }
                    4 -> { guidance(current, "unsupported_qr" to null); false }
                    else -> fail(VaultFailureCode.STORAGE)
                }
            } else false
            if (!request && !address) {
                if (!classifiedInput && bytes.size <= 4096 && bytes.any { it.toInt() !in 0x21..0x7e }) {
                    guidance(current, "unsupported_qr" to null)
                }
                return false
            }
            if (address && bytes.size > 512) fail(VaultFailureCode.STORAGE)
            current.lastGuidance = null
            current.frame = bytes; retained = true
            current.frameAdmission = admission
            current.inputSelection = if (request) "request" else "address"
            if (!preparePresentation(admission)) { retire(current, VaultFailureCode.UNAVAILABLE); return true }
            live(current)
            current.phase = Phase.STOPPING
            stop(current)
            return true
        } catch (failure: Exception) {
            operation?.let { retire(it, code(failure)) }
            return true
        } finally { if (!retained) bytes.fill(0) }
    }

    private fun stop(current: Operation) {
        if (current.stopping) return
        current.stopping = true
        try { stopCamera(current.key.handle) { result ->
            scheduler.requireMain()
            if (operation !== current || current.stopped != null) return@stopCamera
            current.stopped = result
            if (result.isFailure) { fault = true; retire(current, VaultFailureCode.STORAGE) }
            else if (current.phase == Phase.STOPPING) {
                try {
                    live(current)
                    if (result.getOrThrow().admission != current.frameAdmission ||
                        result.getOrThrow().evidence != CameraStopEvidence.CLOSED) fail(VaultFailureCode.STORAGE)
                    current.phase = Phase.CANDIDATE
                    emit(current, "candidate", mapOf("lifetime" to lifetime(current)))
                } catch (failure: Exception) { retire(current, code(failure)) }
            }
            if (current.phase == Phase.CLOSING) drain(current)
        } } catch (_: Exception) {
            current.stopped = Result.failure(VaultFailure(VaultFailureCode.STORAGE))
            fault = true; retire(current, VaultFailureCode.STORAGE)
        }
    }

    fun hidden(command: UnifiedScanCommand): Result<Map<String, Any?>> = runCatching {
        scheduler.requireMain()
        val current = exact(command)
        live(current)
        if (current.phase != Phase.CANDIDATE) fail(VaultFailureCode.BUSY)
        val receipt = current.stopped?.getOrNull() ?: fail(VaultFailureCode.STORAGE)
        val admission = current.frameAdmission ?: fail(VaultFailureCode.STORAGE)
        val bytes = current.frame ?: fail(VaultFailureCode.STORAGE)
        val adoptionStarted = scheduler.now()
        current.phase = Phase.TRANSFERRING; current.transferRunning = true
        try {
            if (!retireCamera(receipt)) fail(VaultFailureCode.STORAGE)
            current.cameraRetired = true
            val stopped = receipt.transfer(admission)
            val selection = checkNotNull(current.inputSelection)
            var progress: Map<String, Int>? = null
            val session = if (selection == "request") {
                UnifiedRoundAdoption.consume(native.adoptRound(current.token, bytes), current.lifetime, scheduler.now()).use { round ->
                    if (round.scan.contentEquals(current.token)) fail(VaultFailureCode.STORAGE)
                    progress = mapOf("uniqueFragments" to round.unique, "expectedFragments" to round.expected)
                    current.selection = selection
                    val adopted = target.request(current.key.id, round, stopped,
                        current.phase == Phase.TRANSFERRING && foreground() && current.lifetime.failure(scheduler.now()) == null).getOrThrow()
                    adopted to if (round.ready) "scanReady" else "scanning"
                }
            } else {
                consumeUnifiedLease(native.adoptAddress(current.token, bytes), scheduler.now()).use { lease ->
                    if (lease.lease.contentEquals(current.token)) fail(VaultFailureCode.STORAGE)
                    current.selection = selection
                    val tightened = tighten(current.lifetime, lease.lifetime)
                    AndroidQrLifetimeLease(lease.lease, tightened).let {
                        target.address(current.key.id, it, bytes, stopped, current.network).getOrThrow()
                    } to null
                }
            }
            val handle = unifiedIdentity(session.first["handle"])?.takeIf { it != current.key.handle } ?: fail(VaultFailureCode.STORAGE)
            validateSession(current, session.first, selection, adoptionStarted)
            current.selectedHandle = handle
            live(current)
            if (current.phase != Phase.TRANSFERRING) fail(VaultFailureCode.CANCELLED)
            if (!associatePresentation(current.key.id, admission, handle, session.second == "scanning")) fail(VaultFailureCode.STORAGE)
            if (!target.current(current.key.id, selection, handle)) fail(VaultFailureCode.STORAGE)
            live(current)
            if (current.phase != Phase.TRANSFERRING) fail(VaultFailureCode.CANCELLED)
            selected(current.key.id, selection)
            current.phase = Phase.HANDOFF
            val reply: MutableMap<String, Any?> = current.key.base().toMutableMap()
            reply["selection"] = selection
            reply["session"] = session.first
            session.second?.let { reply["requestState"] = it }
            progress?.let { reply["progress"] = it }
            reply
        } catch (failure: Exception) {
            retire(current, code(failure)); throw failure
        } finally {
            bytes.fill(0); current.frame = null
            current.transferRunning = false
            if (current.phase == Phase.CLOSING) drain(current)
        }
    }

    fun selection(command: UnifiedScanCommand): Result<Map<String, Any?>> = runCatching {
        scheduler.requireMain()
        val current = exact(command)
        live(current)
        if (current.phase != Phase.HANDOFF || command.selection != current.selection ||
            command.selectedHandle != current.selectedHandle || !target.current(current.key.id,
                checkNotNull(current.selection), checkNotNull(current.selectedHandle))) fail(VaultFailureCode.CANCELLED)
        current.timer?.close(); current.token.fill(0)
        if (current.selection == "address") endKeepAwake(current.key.id)
        operation = null
        current.key.base() + mapOf("status" to "adopted")
    }

    /** Joins the existing selected terminal result if its delivery receipt never arrived. */
    fun selectedClosed(id: String, selection: String, verified: Boolean): Boolean {
        scheduler.requireMain()
        val current = operation?.takeIf { it.key.id == id && it.selection == selection &&
            it.selectedHandle != null && it.phase in setOf(Phase.HANDOFF, Phase.CLOSING) } ?: return false
        // Selection cannot render a new surface before its receipt is processed.
        // This is the original actual capture-stop + rendered-hidden barrier,
        // not an inferred hidden ACK for a selected camera or visible review.
        if (!presentationAbsent(id) || !current.cameraRetired || current.frame != null || current.transferRunning ||
            current.stopped?.getOrNull()?.evidence != CameraStopEvidence.CLOSED) return false
        if (!verified || fault) { fault = true; return false }
        if (target.current(id, selection, checkNotNull(current.selectedHandle))) return false
        current.timer?.close()
        current.cleanup = Result.success(Unit)
        deliverCancellation(current, checkNotNull(current.cleanup))
        completeRootClosure(current, checkNotNull(current.cleanup))
        return true
    }

    fun cancel(command: UnifiedScanCommand, completion: (Result<Map<String, Any?>>) -> Unit) {
        scheduler.requireMain()
        val current = matching(command)
        if (current == null) { completion(Result.success(base(command) + mapOf("status" to "absent"))); return }
        current.cancels.add(completion)
        retire(current, VaultFailureCode.CANCELLED)
        finish(current)
    }

    fun cancelledHidden(command: UnifiedScanCommand, completion: (Result<Map<String, Any?>>) -> Unit) {
        scheduler.requireMain()
        val current = matching(command)
        if (current == null) {
            completion(if (lastClosed == Key(command.id, command.handle.orEmpty(), command.generation ?: 0))
                Result.success(base(command) + mapOf("status" to "closed")) else Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
            return
        }
        if (current.phase != Phase.CLOSING) { completion(Result.failure(VaultFailure(VaultFailureCode.BUSY))); return }
        current.hidden = true
        current.hiddenWaiters.add(completion)
        finish(current)
    }

    fun presentationFailure(id: String) {
        scheduler.requireMain()
        operation?.takeIf { it.key.id == id }?.let { retire(it, VaultFailureCode.UNAVAILABLE) }
    }
    fun interrupt() { scheduler.requireMain(); operation?.let { retire(it, VaultFailureCode.CANCELLED) } }
    fun cameraFailure(handle: String, code: VaultFailureCode) {
        scheduler.requireMain()
        operation?.takeIf { it.key.handle == handle }?.let { retire(it, code) }
    }
    fun unsupported(handle: String) {
        scheduler.requireMain()
        operation?.takeIf { it.key.handle == handle && it.phase == Phase.SCANNING }?.let {
            guidance(it, "unsupported_qr" to null)
        }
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
    fun unpublished(id: String) { scheduler.requireMain(); operation?.takeIf { it.key.id == id }?.let {
        it.unpublished = true; retire(it, VaultFailureCode.CANCELLED)
    } }

    private fun retire(current: Operation, reason: VaultFailureCode) {
        if (operation !== current) return
        if (reason == VaultFailureCode.STORAGE) fault = true
        if (current.phase != Phase.CLOSING) {
            current.phase = Phase.CLOSING
            if (!runCatching { clearPresentation(current.key.id) }.getOrDefault(false)) fault = true
            current.timer?.close()
            runCatching { endKeepAwake(current.key.id) }.onFailure { fault = true }
            if (!current.transferRunning) { current.frame?.fill(0); current.frame = null }
            runCatching { revoke(current.key.id) }.onFailure { fault = true }
            if (reason !in setOf(VaultFailureCode.CANCELLED)) runCatching {
                emit(current, "error", mapOf("code" to reason.name.lowercase(Locale.ROOT)))
            }.onFailure { fault = true }
        }
        stop(current)
        drain(current)
    }

    private fun drain(current: Operation) {
        if (operation !== current || current.phase != Phase.CLOSING || current.transferRunning ||
            current.stopped == null || current.cleanupRunning || current.cleanup != null) return
        current.cleanupRunning = true
        fun done(result: Result<Unit>) {
            scheduler.requireMain()
            if (operation !== current || current.cleanup != null) return
            if (result.isFailure || current.stopped?.isFailure == true) fault = true
            current.cleanup = if (fault) Result.failure(VaultFailure(VaultFailureCode.STORAGE)) else result
            current.token.fill(0)
            if (current.unpublished && current.stopped?.getOrNull()?.admission == null) current.hidden = true
            finish(current)
        }
        try {
            val selection = current.selection
            if (selection != null) target.cancel(current.key.id, selection, ::done)
            else {
                val result = runCatching {
                    if (native.cancel(current.token) !in setOf(0, 2, 5)) fail(VaultFailureCode.STORAGE)
                    if (!current.cameraRetired) current.stopped?.getOrNull()?.let {
                        if (!retireCamera(it)) fail(VaultFailureCode.STORAGE)
                        current.cameraRetired = true
                    }
                }
                done(result)
            }
        } catch (_: Exception) { done(Result.failure(VaultFailure(VaultFailureCode.STORAGE))) }
    }

    private fun finish(current: Operation) {
        if (operation !== current) return
        val cleanup = current.cleanup ?: return
        deliverCancellation(current, cleanup)
        if (!current.hidden || current.hiddenRunning) return
        current.hiddenRunning = true
        try {
            current.selection?.let { target.hidden(current.key.id, it) { result -> completeRootClosure(current, result) } }
                ?: completeRootClosure(current, cleanup)
        } catch (_: Exception) { completeRootClosure(current, Result.failure(VaultFailure(VaultFailureCode.STORAGE))) }
    }

    private fun deliverCancellation(current: Operation, cleanup: Result<Unit>) {
        current.cancels.toList().also { current.cancels.clear() }.forEach {
            it(cleanup.map { current.key.base() + mapOf("status" to "revoked") })
        }
    }

    private fun completeRootClosure(current: Operation, result: Result<Unit>) {
        if (operation !== current) return
        if (!presentationAbsent(current.key.id)) {
            fault = true
            current.hiddenWaiters.toList().also { current.hiddenWaiters.clear() }.forEach {
                it(Result.failure(VaultFailure(VaultFailureCode.STORAGE)))
            }
            return
        }
        if (result.isFailure) fault = true
        current.frame?.fill(0); current.token.fill(0)
        operation = null; lastClosed = current.key
        runCatching { endKeepAwake(current.key.id) }.onFailure { fault = true }
        releaseRoot(current.key.id, !fault)
        val reply = if (fault) Result.failure(VaultFailure(VaultFailureCode.STORAGE))
            else Result.success(current.key.base() + mapOf("status" to "closed"))
        current.hiddenWaiters.toList().also { current.hiddenWaiters.clear() }.forEach { it(reply) }
    }

    private fun matching(command: UnifiedScanCommand): Operation? = operation?.takeIf {
        it.key.id == command.id && it.key.handle == command.handle && it.key.generation == command.generation
    }
    private fun exact(command: UnifiedScanCommand) = matching(command) ?: fail(VaultFailureCode.CANCELLED)
    private fun base(command: UnifiedScanCommand): Map<String, Any?> = Key(command.id, command.handle.orEmpty(), command.generation ?: 0).base()
    private fun emit(current: Operation, phase: String, result: Map<String, Any?>) {
        event(current.key.base() + mapOf("phase" to phase, "result" to result))
    }
    private fun lifetime(current: Operation) = current.lifetime.channelValue(scheduler.now()) ?: fail(VaultFailureCode.EXPIRED)
    private fun live(current: Operation) {
        if (operation !== current || !foreground()) fail(VaultFailureCode.CANCELLED)
        if (fault) fail(VaultFailureCode.STORAGE)
        current.lifetime.failure(scheduler.now())?.let(::fail)
    }
    private fun tighten(original: AndroidQrLifetime, observed: AndroidQrLifetime) = when {
        original is AndroidQrLifetime.Untimed && observed is AndroidQrLifetime.Untimed -> original
        original is AndroidQrLifetime.Timed && observed is AndroidQrLifetime.Timed -> AndroidQrLifetime.Timed(minOf(original.deadline, observed.deadline))
        else -> fail(VaultFailureCode.STORAGE)
    }
    private fun code(failure: Exception) = (failure as? VaultFailure)?.code ?: VaultFailureCode.STORAGE
    private fun validateSession(current: Operation, session: Map<String, Any?>, selection: String, observedAt: Long) {
        val fields = setOf("version", "id", "handle", "lifetime") +
            if (selection == "request") setOf("phase", "stagedFinalCandidate") else emptySet()
        if (session.keys != fields || session["version"] !is Int || session["version"] != 1 || session["id"] != current.key.id ||
            selection == "request" && (session["phase"] != "scanning" || session["stagedFinalCandidate"] != false)) fail(VaultFailureCode.STORAGE)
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
