package com.chainapsis.seal

import org.json.JSONArray
import org.json.JSONObject
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import java.security.SecureRandom

/** Private platform packets; none of these capabilities cross MethodChannel. */
internal interface SigningRoundNative {
    fun begin(): ByteArray
    fun frame(scan: ByteArray, fragment: ByteArray): ByteArray
    fun stopped(scan: ByteArray): ByteArray
    fun hidden(hidden: ByteArray): ByteArray
    fun review(review: ByteArray): ByteArray
    fun approve(review: ByteArray, binding: ByteArray, terminal: ByteArray): ByteArray
    fun redisplay(display: ByteArray, acknowledgement: ByteArray): ByteArray
    fun cancel(scan: ByteArray): Int
    fun conceal(request: ByteArray): Int
    fun terminate(terminal: ByteArray): Int
}

internal object DirectSigningRoundNative : SigningRoundNative {
    override fun begin() = NativeBridge.roundScanBegin()
    override fun frame(scan: ByteArray, fragment: ByteArray) = NativeBridge.roundScanFrame(scan, fragment)
    override fun stopped(scan: ByteArray) = NativeBridge.roundCameraStopped(scan)
    override fun hidden(hidden: ByteArray) = NativeBridge.roundAcknowledgeHidden(hidden)
    override fun review(review: ByteArray) = NativeBridge.vaultRoundReview(review)
    override fun approve(review: ByteArray, binding: ByteArray, terminal: ByteArray) = NativeBridge.roundApproveObserved(review, binding, terminal)
    override fun redisplay(display: ByteArray, acknowledgement: ByteArray) = NativeBridge.roundRedisplay(display, acknowledgement)
    override fun cancel(scan: ByteArray) = NativeBridge.roundCancelIntake(scan)
    override fun conceal(request: ByteArray) = NativeBridge.roundConcealRequest(request)
    override fun terminate(terminal: ByteArray) = NativeBridge.roundTerminalCancel(terminal)
}

/** Presentation adapter for the existing Rust owner, not a second verifier. */
internal class AndroidSigningRoundAdapter(
    private val scheduler: VaultScheduler,
    private val native: SigningRoundNative,
    private val protected: SharedSpendProtectedAccess,
    private val foreground: () -> Boolean,
    private val registerCamera: (String) -> Boolean,
    private val clearCamera: (String) -> Unit,
    private val event: (Map<String, Any?>) -> Unit,
    private val jsonDecoder: ((ByteArray) -> Map<String, Any?>)? = null,
) {
    private enum class Phase { SCANNING, STOPPING, STOPPED, PREPARING, REVIEW, AUTH, IDLE, CLOSING }
    private class Stage(val alias: String, val scan: ByteArray, var deadline: Long) {
        var phase = Phase.SCANNING
        var hidden: ByteArray? = null
        var workerRunning = false
        var nativeClosed = false
        var lateCleanup = false
        val cancelWaiters = mutableListOf<() -> Unit>()
        val terminalWaiters = mutableListOf<(Result<Boolean>) -> Unit>()
        fun erase() { scan.fill(0); hidden?.fill(0) }
    }
    private class Review(
        val id: String, val handle: ByteArray, val retire: ByteArray,
        val binding: ByteArray, val prior: Boolean, val deadline: Long, val roundIndex: Long,
    ) {
        fun erase() { handle.fill(0); retire.fill(0); binding.fill(0) }
    }
    private class Response(val pair: ByteArray, var deadline: Long, val roundIndex: Long) {
        var displayId: String? = null
        var frames: List<SharedSpendFrame>? = null
        fun erase() { pair.fill(0); displayId = null; frames = null }
    }
    private class Operation(var id: String) {
        var nativeOperationId: String? = null
        var stage: Stage? = null
        var review: Review? = null
        var response: Response? = null
        var terminal: ByteArray? = null
        var prior = false
        var phase = Phase.IDLE
        var terminating = false
        var timer: AutoCloseable? = null
        var lease: ByteArray? = null
        val cleanup = mutableListOf<(Result<Boolean>) -> Unit>()
    }
    private var operation: Operation? = null
    private var fault = false
    val hasOwner get() = synchronized(this) { operation != null }
    val hasCleanupFault get() = synchronized(this) { fault }
    fun owns(id: String) = synchronized(this) { operation?.id == id }

    @Synchronized fun start(id: String): Result<Pair<String, Int>> = runCatching {
        scheduler.requireMain()
        if (fault) fail(VaultFailureCode.STORAGE)
        if (!foreground()) fail(VaultFailureCode.INACTIVE)
        val current = operation ?: Operation(id).also { operation = it }
        if (current.id != id || current.stage != null || current.review != null || current.phase == Phase.CLOSING) {
            fail(VaultFailureCode.BUSY)
        }
        val started = scheduler.now()
        val packet = native.begin()
        val (scan, remaining) = try {
            requirePacket(packet, 52)
            val value = ByteBuffer.wrap(packet)
            value.int
            val token = ByteArray(32).also(value::get).also(::requireToken)
            if (value.int != 0 || value.int != 0) fail(VaultFailureCode.NATIVE)
            val time = positive(value.int)
            if (value.int != 0) fail(VaultFailureCode.NATIVE)
            token to time
        } catch (error: Exception) {
            if (current.terminal == null && current.response == null) operation = null
            throw error
        } finally { packet.fill(0) }
        val alias = randomId()
        val stage = Stage(alias, scan, minOf(started + remaining, current.response?.deadline ?: Long.MAX_VALUE))
        current.stage = stage
        current.response?.let { it.displayId = null; it.frames = null }
        if (!registerCamera(alias)) {
            cancelStage(current, stage) {}
            fail(VaultFailureCode.BUSY)
        }
        current.phase = Phase.SCANNING
        arm(current)
        alias to remaining(current, stage.deadline)
    }

    @Synchronized fun ownsCamera(alias: String): Boolean = operation?.stage?.alias == alias
    @Synchronized fun allowsCamera(alias: String): Boolean = operation?.let {
        it.stage?.let { stage -> stage.alias == alias && stage.phase == Phase.SCANNING && live(it, stage.deadline) }
    } == true
    @Synchronized fun allowsStopped(alias: String): Boolean = operation?.let {
        it.stage?.let { stage -> stage.alias == alias && stage.phase == Phase.STOPPING && live(it, stage.deadline) }
    } == true

    @Synchronized fun scanFrame(alias: String, fragment: ByteArray): Result<SharedSpendScanProgress> = runCatching {
        val current = operation ?: fail(VaultFailureCode.CANCELLED)
        val stage = current.stage?.takeIf { it.alias == alias && it.phase == Phase.SCANNING }
            ?: fail(VaultFailureCode.CANCELLED)
        if (!live(current, stage.deadline)) fail(VaultFailureCode.EXPIRED)
        val started = scheduler.now()
        val packet = native.frame(stage.scan, fragment)
        try {
            if (packet.size != 52) fail(VaultFailureCode.NATIVE)
            val value = ByteBuffer.wrap(packet)
            val status = value.int
            if (status !in setOf(0, 4)) fail(statusCode(status))
            val scan = ByteArray(32).also(value::get)
            val matches = scan.contentEquals(stage.scan); scan.fill(0)
            val unique = value.int; val expected = value.int; val remaining = positive(value.int); val state = value.int
            if (!matches || unique !in 0..256 || expected !in 0..128 ||
                state !in 1..3 ||
                (state == 3) != (status == 0)) fail(VaultFailureCode.NATIVE)
            if (operation !== current || current.stage !== stage || !live(current, stage.deadline)) fail(VaultFailureCode.CANCELLED)
            stage.deadline = minOf(stage.deadline, started + remaining)
            if (state == 3) stage.phase = Phase.STOPPING
            else publishStageEvent(current, stage, "scanProgress", mapOf(
                "uniqueFragments" to unique, "expectedFragments" to expected,
                "remainingMs" to remaining(current, stage.deadline),
            ))
            SharedSpendScanProgress(state == 3, unique, expected, remaining(current, stage.deadline))
        } finally { packet.fill(0) }
    }.onFailure { error ->
        val current = operation
        val stage = current?.stage?.takeIf { it.alias == alias }
        if (current != null && stage != null) publishStageEvent(current, stage, "error", mapOf(
            "code" to ((error as? VaultFailure)?.code ?: VaultFailureCode.NATIVE).name.lowercase(java.util.Locale.ROOT),
        ))
    }

    @Synchronized fun cameraStopped(alias: String): Boolean = runCatching {
        scheduler.requireMain()
        val current = operation ?: return false
        val stage = current.stage?.takeIf { it.alias == alias && it.phase == Phase.STOPPING } ?: return false
        val started = scheduler.now()
        val packet = native.stopped(stage.scan)
        try {
            requirePacket(packet, 40)
            stage.hidden = packet.copyOfRange(4, 36).also(::requireToken)
            stage.deadline = minOf(stage.deadline, started + positive(ByteBuffer.wrap(packet, 36, 4).int))
            stage.phase = Phase.STOPPED
            clearCamera(alias)
            publishStageEvent(current, stage, "scanReady", mapOf(
                "handle" to alias, "remainingMs" to remaining(current, stage.deadline),
            ))
            true
        } finally { packet.fill(0) }
    }.getOrDefault(false)

    @Synchronized fun acknowledgeHidden(id: String, alias: String, completion: (Result<Map<String, Any?>>) -> Unit) {
        scheduler.requireMain()
        val current = operation?.takeIf { it.id == id } ?: return completion(failure(VaultFailureCode.CANCELLED))
        val stage = current.stage?.takeIf { it.alias == alias && it.phase == Phase.STOPPED } ?: return completion(failure(VaultFailureCode.CANCELLED))
        if (!live(current, stage.deadline)) return completion(failure(VaultFailureCode.EXPIRED))
        stage.phase = Phase.PREPARING
        stage.workerRunning = true
        val started = scheduler.now()
        scheduler.worker {
            val prepared = runCatching { native.hidden(stage.hidden!!) }
            scheduler.main {
                synchronized(this) {
                    stage.workerRunning = false
                    if (operation !== current || current.stage !== stage || current.phase == Phase.CLOSING || stage.phase == Phase.CLOSING) {
                        retireLateHidden(current, stage, prepared.getOrNull(), current.terminating) {
                            finishStageCancellation(current, stage)
                            completion(failure(VaultFailureCode.CANCELLED))
                        }
                        return@synchronized
                    }
                    val result = prepared.mapCatching { packet ->
                        try {
                            requirePacket(packet, 172)
                            val value = ByteBuffer.wrap(packet); value.int
                            val outcome = value.int
                            val handle = ByteArray(32).also(value::get)
                            val retire = ByteArray(32).also(value::get)
                            val terminal = ByteArray(32).also(value::get)
                            val pair = ByteArray(64).also(value::get)
                            val deadline = minOf(stage.deadline, started + positive(value.int))
                            if (outcome == 1) {
                                requireToken(handle); requireToken(retire); requireToken(terminal)
                                if (pair.any { it != 0.toByte() }) fail(VaultFailureCode.NATIVE)
                                val reviewPacket = native.review(handle)
                                val facts = try {
                                    if (reviewPacket.size !in 73..(256 * 1024 + 72)) fail(VaultFailureCode.NATIVE)
                                    requireStatus(reviewPacket)
                                    val r = ByteBuffer.wrap(reviewPacket); r.int
                                    val returned = ByteArray(32).also(r::get)
                                    val exact = returned.contentEquals(handle); returned.fill(0)
                                    if (!exact) fail(VaultFailureCode.NATIVE)
                                    val binding = ByteArray(32).also(r::get)
                                    val bound = minOf(deadline, started + positive(r.int))
                                    val root = decodeObject(reviewPacket.copyOfRange(72, reviewPacket.size))
                                    if (root["schema_version"] != 1 || root["profile"] != "signing_round_v1" ||
                                        root["review_binding"] != binding.hex()) fail(VaultFailureCode.NATIVE)
                                    Triple(binding, bound, root)
                                } finally { reviewPacket.fill(0) }
                                val nativeId = facts.third["operation_id"] as? String ?: fail(VaultFailureCode.NATIVE)
                                if (nativeId.length != 64 || nativeId.any { it !in "0123456789abcdef" }) fail(VaultFailureCode.NATIVE)
                                val replacement = current.nativeOperationId?.let { it != nativeId } == true
                                current.nativeOperationId = nativeId
                                if (replacement) current.id = randomId()
                                current.response?.erase(); current.response = null
                                current.terminal?.fill(0); current.terminal = terminal
                                val roundIndex = roundIndex(facts.third["round_index"])
                                current.prior = roundIndex > 0
                                val review = Review(randomId(), handle, retire, facts.first, current.prior, facts.second, roundIndex)
                                current.review = review
                                current.phase = Phase.REVIEW
                                mapOf("version" to 1, "outcome" to "reviewed", "id" to id, "ownerId" to current.id, "phase" to "reviewing",
                                    "reviewId" to review.id, "binding" to review.binding.hex(), "review" to facts.third,
                                    "remainingMs" to remaining(current, review.deadline))
                            } else if (outcome == 2) {
                                if (handle.any { it != 0.toByte() } || retire.any { it != 0.toByte() } || terminal.any { it != 0.toByte() }) fail(VaultFailureCode.NATIVE)
                                requirePair(pair)
                                val held = current.response ?: fail(VaultFailureCode.NATIVE)
                                if (!held.pair.contentEquals(pair)) fail(VaultFailureCode.NATIVE)
                                pair.fill(0)
                                current.phase = Phase.IDLE
                                responseReply(current) + mapOf("outcome" to "replay", "ownerId" to current.id)
                            } else fail(VaultFailureCode.NATIVE)
                        } finally { packet.fill(0) }
                    }
                    if (result.isSuccess) {
                        val queued = stage.terminalWaiters.toList()
                        stage.erase(); current.stage = null; arm(current); completion(result)
                        queued.forEach { waiter ->
                            if (current.id != id) waiter(Result.success(false)) else terminate(id, waiter)
                        }
                    } else cancelStage(current, stage) {
                        completion(result)
                        stage.terminalWaiters.toList().forEach { terminate(id, it) }
                    }
                }
            }
        }
    }

    @Synchronized fun finish(id: String, reviewId: String, binding: String, completion: (Result<Map<String, Any?>>) -> Unit) {
        scheduler.requireMain()
        val current = operation?.takeIf { it.id == id && it.phase == Phase.REVIEW }
        val review = current?.review?.takeIf { it.id == reviewId && it.binding.hex() == binding }
        if (current == null || review == null || !live(current, review.deadline)) return completion(failure(VaultFailureCode.CANCELLED))
        val started = scheduler.now()
        val approved = runCatching {
            val packet = native.approve(review.handle, review.binding, current.terminal!!)
            try {
                requirePacket(packet, 40)
                packet.copyOfRange(4, 36).also(::requireToken) to minOf(review.deadline,
                    started + positive(ByteBuffer.wrap(packet, 36, 4).int))
            } finally { packet.fill(0) }
        }
        if (approved.isFailure) { terminate(id) { completion(Result.failure(approved.exceptionOrNull()!!)) }; return }
        val (lease, deadline) = approved.getOrThrow()
        current.lease = lease; current.phase = Phase.AUTH
        protected.finishRound(id, lease, review.retire, current.terminal!!, deadline) { result ->
            scheduler.requireMain()
            synchronized(this) {
                if (operation !== current || current.phase != Phase.AUTH || current.review !== review) {
                    result.getOrNull()?.fill(0); completion(failure(VaultFailureCode.CANCELLED)); return@synchronized
                }
                val replied = result.mapCatching { bytes ->
                    try {
                        if (bytes.size != 68) fail(VaultFailureCode.NATIVE)
                        val pair = bytes.copyOfRange(0, 64).also(::requirePair)
                        val end = minOf(deadline, started + positive(ByteBuffer.wrap(bytes, 64, 4).int))
                        current.response = Response(pair, end, review.roundIndex)
                        current.review?.erase(); current.review = null
                        current.lease?.fill(0); current.lease = null
                        current.phase = Phase.IDLE
                        responseReply(current)
                    } finally { bytes.fill(0) }
                }
                if (replied.isFailure) {
                    val code = (replied.exceptionOrNull() as? VaultFailure)?.code
                    if (code in setOf(VaultFailureCode.DENIED, VaultFailureCode.CANCELLED))
                        cancelReview(id, reviewId) { completion(replied) }
                    else terminate(id) { completion(replied) }
                } else {
                    protected.cancel { cleanup ->
                        if (cleanup.isFailure) { fault = true; terminate(id) { completion(failure(VaultFailureCode.STORAGE)) } }
                        else { arm(current); completion(replied) }
                    }
                }
            }
        }
    }

    @Synchronized fun conceal(id: String, displayId: String): Boolean {
        val response = operation?.takeIf { it.id == id }?.response ?: return false
        if (response.displayId != displayId) return false
        response.displayId = null; response.frames = null
        return true
    }

    @Synchronized fun redisplay(id: String): Result<Map<String, Any?>> = runCatching {
        val current = operation?.takeIf { it.id == id && it.phase != Phase.CLOSING } ?: fail(VaultFailureCode.CANCELLED)
        if (current.stage != null || current.review != null) fail(VaultFailureCode.BUSY)
        responseReply(current)
    }

    @Synchronized fun frame(id: String, displayId: String, index: Int): SharedSpendFrame? =
        operation?.takeIf { it.id == id && it.phase != Phase.CLOSING }?.response?.takeIf {
            it.displayId == displayId && foreground() && scheduler.now() < it.deadline
        }?.frames?.getOrNull(index)
    @Synchronized fun displayId(id: String): String? = operation?.takeIf { it.id == id }?.response?.displayId

    @Synchronized fun cancelScan(id: String, alias: String, completion: (Result<Boolean>) -> Unit) {
        val current = operation?.takeIf { it.id == id } ?: return completion(Result.success(false))
        val stage = current.stage?.takeIf { it.alias == alias } ?: return completion(Result.success(false))
        cancelStage(current, stage) { completion(if (fault) failure(VaultFailureCode.STORAGE) else Result.success(operation === current)) }
    }
    @Synchronized fun cancelCamera(alias: String): Boolean {
        val current = operation ?: return false
        val stage = current.stage?.takeIf { it.alias == alias } ?: return false
        cancelStage(current, stage) {}
        return true
    }
    @Synchronized fun cancelReview(id: String, reviewId: String, completion: (Result<Boolean>) -> Unit) {
        val current = operation?.takeIf { it.id == id } ?: return completion(Result.success(false))
        val review = current.review?.takeIf { it.id == reviewId } ?: return completion(Result.success(false))
        current.phase = Phase.CLOSING
        drain({ native.conceal(review.retire) }) { cleanup ->
            protected.cancel { protectedCleanup ->
                synchronized(this) {
                    if (operation !== current || current.terminating) {
                        completion(failure(VaultFailureCode.CANCELLED)); return@synchronized
                    }
                    if (!cleanup || protectedCleanup.isFailure) fault = true
                    current.review?.erase(); current.review = null
                    current.lease?.fill(0); current.lease = null
                    if (!current.prior) { erase(current); operation = null }
                    else current.phase = Phase.IDLE
                    completion(if (fault) failure(VaultFailureCode.STORAGE) else Result.success(operation === current))
                }
            }
        }
    }

    @Synchronized fun terminate(id: String, completion: (Result<Boolean>) -> Unit = {}) {
        val current = operation?.takeIf { it.id == id } ?: return completion(if (fault) failure(VaultFailureCode.STORAGE) else Result.success(false))
        val pendingStage = current.stage
        if (pendingStage?.workerRunning == true && current.phase != Phase.CLOSING) {
            pendingStage.terminalWaiters.add(completion)
            return
        }
        current.cleanup.add(completion)
        if (current.terminating) return
        terminateCurrent(current)
    }

    private fun terminateCurrent(current: Operation) {
        val id = current.id
        current.phase = Phase.CLOSING
        current.terminating = true
        current.timer?.close()
        current.stage?.let { clearCamera(it.alias) }
        val terminal = current.terminal
        val scan = current.stage?.scan
        drain({ when { terminal != null -> native.terminate(terminal); scan != null -> native.cancel(scan); else -> 0 } }) { nativeClosed ->
            awaitStageWorker(current) { protected.cancel { protectedClosed ->
                synchronized(this) {
                    if (operation !== current) return@synchronized
                    if (!nativeClosed || protectedClosed.isFailure) fault = true
                    val callbacks = current.cleanup.toList()
                    val stageCallbacks = current.stage?.cancelWaiters?.toList().orEmpty()
                    val terminalCallbacks = current.stage?.terminalWaiters?.toList().orEmpty()
                    erase(current); operation = null
                    stageCallbacks.forEach { it() }
                    terminalCallbacks.forEach { it(if (fault) failure(VaultFailureCode.STORAGE) else Result.success(true)) }
                    callbacks.forEach { it(if (fault) failure(VaultFailureCode.STORAGE) else Result.success(true)) }
                    scheduler.main { event(mapOf("version" to 1, "kind" to "sharedSpend", "id" to id,
                        "phase" to "revoked", "result" to mapOf("code" to if (fault) "storage" else "cancelled"))) }
                }
            } }
        }
    }
    @Synchronized fun interrupt() { operation?.let { if (!it.terminating) terminateCurrent(it) } }

    private fun awaitStageWorker(current: Operation, done: () -> Unit) {
        val stage = current.stage
        if (stage?.workerRunning == true || stage?.lateCleanup == true) scheduler.timeout(20) { awaitStageWorker(current, done) }
        else done()
    }

    private fun retireLateHidden(current: Operation, stage: Stage, packet: ByteArray?, terminal: Boolean, done: () -> Unit) {
        if (packet == null) { done(); return }
        val token = try {
            if (packet.size == 172 && ByteBuffer.wrap(packet).int == 0 && ByteBuffer.wrap(packet, 4, 4).int == 1) {
                if (!terminal) {
                    val nextTerminal = packet.copyOfRange(72, 104)
                    val continuation = current.terminal?.contentEquals(nextTerminal) == true && current.response != null
                    current.response?.erase(); current.response = null
                    current.terminal?.fill(0); current.terminal = nextTerminal
                    current.prior = continuation
                }
                packet.copyOfRange(if (terminal) 72 else 40, if (terminal) 104 else 72)
            } else null
        } finally { packet.fill(0) }
        if (token == null) { done(); return }
        stage.lateCleanup = true
        drain({ if (terminal) native.terminate(token) else native.conceal(token) }) { closed ->
            token.fill(0); if (!closed) fault = true
            stage.lateCleanup = false
            done()
        }
    }

    private fun cancelStage(current: Operation, stage: Stage, completion: () -> Unit) {
        stage.cancelWaiters.add(completion)
        if (stage.phase == Phase.CLOSING) return
        stage.phase = Phase.CLOSING
        scheduler.main {
            clearCamera(stage.alias)
            drain({ native.cancel(stage.scan) }) { closed ->
                synchronized(this) {
                    if (operation !== current || current.stage !== stage || current.phase == Phase.CLOSING) return@synchronized
                    if (!closed) { fault = true; terminateCurrent(current); return@synchronized }
                    stage.nativeClosed = true
                    finishStageCancellation(current, stage)
                }
            }
        }
    }

    private fun finishStageCancellation(current: Operation, stage: Stage) {
        if (operation !== current || current.stage !== stage || current.phase == Phase.CLOSING ||
            stage.workerRunning || stage.lateCleanup || !stage.nativeClosed) return
        stage.erase(); current.stage = null; current.phase = Phase.IDLE
        if (current.response == null && !current.prior) { erase(current); operation = null }
        else arm(current)
        stage.cancelWaiters.toList().forEach { it() }
        stage.cancelWaiters.clear()
    }

    private fun responseReply(current: Operation): Map<String, Any?> {
        val response = current.response ?: fail(VaultFailureCode.CANCELLED)
        if (!live(current, response.deadline)) fail(VaultFailureCode.EXPIRED)
        val started = scheduler.now()
        val displayToken = response.pair.copyOfRange(0, 32)
        val acknowledgement = response.pair.copyOfRange(32, 64)
        val packet = try { native.redisplay(displayToken, acknowledgement) }
            finally { displayToken.fill(0); acknowledgement.fill(0) }
        try {
            if (packet.size !in 9..(192 * 1024 + 8)) fail(VaultFailureCode.NATIVE)
            requireStatus(packet)
            response.deadline = minOf(response.deadline, started + positive(ByteBuffer.wrap(packet, 4, 4).int))
            val root = decodeObject(packet.copyOfRange(8, packet.size))
            if (root.keys != setOf("ok", "kind", "protocolVersion", "operationId", "roundIndex", "roundDigest",
                    "aggregateReviewHash", "acceptedPrefixDigest", "itemCount", "frames") ||
                root["ok"] != true || root["kind"] != "signingRoundResponse" || root["protocolVersion"] != 1 ||
                root["operationId"] != current.nativeOperationId || roundIndex(root["roundIndex"]) != response.roundIndex) fail(VaultFailureCode.NATIVE)
            @Suppress("UNCHECKED_CAST") val values = root["frames"] as? List<Map<String, Any?>> ?: fail(VaultFailureCode.NATIVE)
            if (!sharedResponseFrameCountAllowed(values.size)) fail(VaultFailureCode.NATIVE)
            response.frames = values.mapIndexed { index, item ->
                val side = item["size"] as? Int ?: fail(VaultFailureCode.NATIVE)
                val modules = item["modules"] as? String ?: fail(VaultFailureCode.NATIVE)
                if (item.keys != setOf("size", "modules") || side !in 21..117 || side % 4 != 1 ||
                    modules.length != side * side || modules.any { it !in "01" }) fail(VaultFailureCode.NATIVE)
                SharedSpendFrame(index, values.size, side, modules)
            }
            response.displayId = randomId()
            arm(current)
            return mapOf("version" to 1, "id" to current.id, "phase" to "response", "displayId" to response.displayId,
                "frameCount" to values.size, "remainingMs" to remaining(current, response.deadline))
        } finally { packet.fill(0) }
    }

    private fun publishStageEvent(current: Operation, stage: Stage, phase: String, result: Map<String, Any?>) {
        val id = current.id
        scheduler.main {
            synchronized(this) {
                if (operation !== current || current.stage !== stage || current.id != id ||
                    current.terminating || stage.phase == Phase.CLOSING) return@synchronized
                event(mapOf("version" to 1, "kind" to "sharedSpend", "id" to id,
                    "phase" to phase, "result" to result))
            }
        }
    }

    private fun roundIndex(value: Any?): Long {
        val index = when (value) { is Int -> value.toLong(); is Long -> value; else -> fail(VaultFailureCode.NATIVE) }
        if (index !in 0..0xffff_ffffL) fail(VaultFailureCode.NATIVE)
        return index
    }

    private fun arm(current: Operation) {
        current.timer?.close()
        val deadline = listOfNotNull(current.stage?.deadline, current.review?.deadline, current.response?.deadline).minOrNull() ?: return
        current.timer = scheduler.timeout(maxOf(0, deadline - scheduler.now())) {
            synchronized(this) {
                if (operation !== current) return@synchronized
                val stage = current.stage
                if (stage != null && stage.deadline <= scheduler.now() &&
                    (current.response?.deadline ?: Long.MAX_VALUE) > scheduler.now()) {
                    cancelStage(current, stage) { event(mapOf("version" to 1, "kind" to "sharedSpend", "id" to current.id,
                        "phase" to "error", "result" to mapOf("code" to "expired"))) }
                } else terminate(current.id)
            }
        }
    }
    private fun drain(action: () -> Int, done: (Boolean) -> Unit) {
        val status = runCatching(action).getOrElse { done(false); return }
        if (status == 4) scheduler.timeout(20) { drain(action, done) }
        else done(status in setOf(0, 2, 5))
    }
    private fun live(current: Operation, deadline: Long) = operation === current &&
        current.phase != Phase.CLOSING && foreground() && scheduler.now() < deadline
    private fun remaining(current: Operation, deadline: Long): Int {
        if (!live(current, deadline)) fail(VaultFailureCode.EXPIRED)
        return (deadline - scheduler.now()).coerceAtMost(120_000).toInt().coerceAtLeast(1)
    }
    private fun erase(current: Operation) {
        current.timer?.close(); current.stage?.erase(); current.review?.erase(); current.response?.erase()
        current.terminal?.fill(0); current.lease?.fill(0)
    }
    private fun requirePacket(packet: ByteArray, size: Int) { if (packet.size != size) fail(VaultFailureCode.NATIVE); requireStatus(packet) }
    private fun requireStatus(packet: ByteArray) { if (packet.size < 4) fail(VaultFailureCode.NATIVE); val status = ByteBuffer.wrap(packet).int; if (status != 0) fail(statusCode(status)) }
    private fun requireToken(token: ByteArray) { if (token.size != 32 || token.all { it == 0.toByte() }) fail(VaultFailureCode.NATIVE) }
    private fun requirePair(pair: ByteArray) { if (pair.size != 64) fail(VaultFailureCode.NATIVE); requireToken(pair.copyOfRange(0, 32)); requireToken(pair.copyOfRange(32, 64)) }
    private fun positive(value: Int): Int { if (value !in 1..120_000) fail(VaultFailureCode.NATIVE); return value }
    private fun fail(code: VaultFailureCode): Nothing = throw VaultFailure(code)
    private fun <T> failure(code: VaultFailureCode): Result<T> = Result.failure(VaultFailure(code))
    private fun statusCode(status: Int): VaultFailureCode = when (status) {
        4 -> VaultFailureCode.BUSY
        5 -> VaultFailureCode.EXPIRED
        13 -> VaultFailureCode.RESOURCE_LIMIT
        19 -> VaultFailureCode.UNSUPPORTED_ADDRESS
        else -> VaultFailureCode.NATIVE
    }
    private fun decodeObject(bytes: ByteArray): Map<String, Any?> = try {
        jsonDecoder?.invoke(bytes) ?: run {
        val text = Charsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(bytes)).toString()
        @Suppress("UNCHECKED_CAST")
        val result = jsonValue(JSONObject(text), 0) as? Map<String, Any?>
        result ?: fail(VaultFailureCode.NATIVE)
        }
    } finally { bytes.fill(0) }
    private fun jsonValue(value: Any?, depth: Int): Any? {
        if (depth > 24) fail(VaultFailureCode.NATIVE)
        return when (value) {
            JSONObject.NULL, null -> null
            is JSONObject -> value.keys().asSequence().associateWith { jsonValue(value.get(it), depth + 1) }
            is JSONArray -> List(value.length()) { jsonValue(value.get(it), depth + 1) }
            is String, is Int, is Long, is Boolean -> value
            else -> fail(VaultFailureCode.NATIVE)
        }
    }
    private fun randomId(): String = ByteArray(32).also(SecureRandom()::nextBytes).hex()
    private fun ByteArray.hex() = joinToString("") { "%02x".format(it) }
}
