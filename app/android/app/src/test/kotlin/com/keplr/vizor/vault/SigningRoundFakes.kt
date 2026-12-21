package com.keplr.vizor.vault

import java.nio.ByteBuffer
import org.junit.Assert.assertArrayEquals

private fun ByteArray.hex() = joinToString("") { "%02x".format(it) }

internal class RoundScheduler : VaultScheduler {
    private val mainThread = Thread.currentThread()
    class Timer(val due: Long, val body: () -> Unit) : AutoCloseable {
        var closed = false
        override fun close() { closed = true }
    }
    var clock = 100L
    val workers = ArrayDeque<() -> Unit>()
    val mains = ArrayDeque<() -> Unit>()
    val timers = mutableListOf<Timer>()
    var tick = 0L
    override fun now() = clock.also { clock += tick }
    override fun requireMain() { check(Thread.currentThread() === mainThread) }
    override fun worker(body: () -> Unit) { workers.addLast(body) }
    override fun main(body: () -> Unit) { mains.addLast(body) }
    override fun timeout(milliseconds: Long, body: () -> Unit) = Timer(clock + milliseconds, body).also(timers::add)
    fun drain() {
        while (workers.isNotEmpty() || mains.isNotEmpty()) {
            if (workers.isNotEmpty()) workers.removeFirst()()
            while (mains.isNotEmpty()) mains.removeFirst()()
        }
    }
    fun advance(milliseconds: Long) {
        clock += milliseconds
        timers.filter { !it.closed && it.due <= clock }.toList().forEach { it.close(); it.body() }
        drain()
    }
}

/** JNI packets plus the phase and closes Rust owns. Rust's own tests prove the real ones. */
internal class RoundNativeFake : SigningRoundNative {
    lateinit var scheduler: VaultScheduler
    private var current = RoundPhase.NONE
    private var retained = false
    private var prepared = false
    private var approving = false
    var signed = false
    var cancelApproval: () -> Unit = {}
    val events = mutableListOf<Int>()
    var holdHide = false
    private var heldHide: ((Int) -> Unit)? = null
    fun releaseHide(reply: Int = LifecycleReply.ROUND_HIDDEN) { holdHide = false; heldHide?.invoke(reply); heldHide = null }
    private class Close(var whole: Boolean) { val replies = mutableListOf<(Int) -> Unit>() }
    private var closing: Close? = null
    private val scanning get() = current in RoundPhase.SCANNING..RoundPhase.PREPARING || current == RoundPhase.REVIEW && prepared
    override fun phase() = if (closing != null) RoundPhase.CLOSING else current

    fun request(event: Int, arg: Long, reply: (Int) -> Unit) {
        events += event
        when (event) {
            LifecycleEvent.ROUND_HIDE -> if (holdHide) heldHide = reply else reply(LifecycleReply.ROUND_HIDDEN)
            LifecycleEvent.ROUND_SETTLED -> {
                approving = false
                val kept = when {
                    closing != null || current != RoundPhase.APPROVAL -> null
                    signed -> RoundPhase.RESPONSE to LifecycleReply.ROUND_RESPONSE
                    arg != 0L -> { rollbacks++; RoundPhase.REVIEW to LifecycleReply.ROUND_REVIEW }
                    else -> null
                }
                signed = false
                if (kept != null) { current = kept.first; reply(kept.second) } else close(true, reply)
            }
            else -> close(event == LifecycleEvent.ROUND_END, reply)
        }
    }
    private fun close(whole: Boolean, reply: (Int) -> Unit) {
        val running = closing
        if (running != null) { running.whole = running.whole || whole; running.replies += reply; return }
        if (current == RoundPhase.NONE || !whole && !scanning) return reply(LifecycleReply.ROUND_ABSENT)
        closing = Close(whole).also { it.replies += reply }
        if (approving) cancelApproval()
        scheduler.main(::step)
    }
    private fun step() {
        val close = closing ?: return
        val review = current == RoundPhase.REVIEW
        val status = when {
            approving -> VaultStatusCode.PENDING
            scanning && prepared -> {
                abortedCandidates.add(candidate.copyOf()); aborts++
                if (abortPendingReplies > 0) { abortPendingReplies--; VaultStatusCode.PENDING }
                else if (review && cancellationStatus == 0) end() else cancellationStatus
            }
            scanning -> cancel(scan)
            else -> 0
        }.let { if (it == 0 && close.whole && !(review && prepared) && (retained || !scanning)) end() else it }
        if (status == VaultStatusCode.PENDING) { scheduler.timeout(20, ::step); return }
        val failed = status !in releasedStatuses
        val kept = !close.whole && retained && !(review && prepared)
        current = if (kept) RoundPhase.RESPONSE else RoundPhase.NONE
        prepared = false; closing = null
        val reply = if (failed) LifecycleReply.STORAGE else if (kept) LifecycleReply.ROUND_RETAINED else LifecycleReply.ROUND_CLOSED
        close.replies.forEach { it(reply) }
    }
    private fun end(): Int { cancelledRounds.add(terminal.copyOf()); terminals++; return terminalStatus }
    private fun cancel(scan: ByteArray): Int {
        cancelledScans.add(scan.copyOf())
        cancellationCheck(); cancellations++; return cancellationStatus
    }
    var frameStatusOverride: Int? = null
    var framePacketOverride: ByteArray? = null
    var returnedScanPacket: ByteArray? = null
    var frameState = 3
    var uniqueOverride: Int? = null
    var expectedOverride: Int? = null
    /** Null follows the round: a retained response makes the next scan a replacement. */
    var beginState: Int? = null
    var outcome = 1
    var hiddenStatus = 0
    var stoppedStatus = 0
    var nativeId = "11".repeat(32)
    var reviewProjectionOverride: Map<String, Any?>? = null
    var cancellations = 0
    val cancelledScans = mutableListOf<ByteArray>()
    var cancellationCheck: () -> Unit = {}
    var cancellationStatus = 0
    var terminals = 0
    val cancelledRounds = mutableListOf<ByteArray>()
    var terminalStatus = 0
    var approvals = 0
    var rollbacks = 0
    var displays = 0
    val redisplayArguments = mutableListOf<Pair<ByteArray, ByteArray>>()
    var beginDelay: () -> Unit = {}
    var begins = 0
    var intakeFrames = 0
    var physicalStops = 0
    val intakeArguments = mutableListOf<Pair<ByteArray, ByteArray>>()
    val stoppedArguments = mutableListOf<ByteArray>()
    val closedScanArguments = mutableListOf<ByteArray>()
    val hiddenArguments = mutableListOf<ByteArray>()
    val reviewArguments = mutableListOf<ByteArray>()
    val approvalArguments = mutableListOf<Pair<ByteArray, ByteArray>>()
    var reviewDelay: () -> Unit = {}
    var reviewHandle: ByteArray? = null
    var approvalPacket: ByteArray? = null
    var hiddenPacket: ByteArray? = null
    val scan = ByteArray(32) { 1 }
    val review = ByteArray(32) { 2 }
    val retire = ByteArray(32) { 3 }
    var terminal = ByteArray(32) { 4 }
    val pair = ByteArray(64) { if (it < 32) 5 else 6 }
    val binding = ByteArray(32) { 7 }
    private fun packet(vararg values: ByteArray) = ByteBuffer.allocate(4 + values.sumOf { it.size }).putInt(0).also { b -> values.forEach(b::put) }.array()
    private fun number(value: Int) = ByteBuffer.allocate(4).putInt(value).array()
    override fun begin() = packet(
        scan, number(0), number(0), number(beginState ?: if (current == RoundPhase.RESPONSE) 4 else 0),
        number(0),
    ).also {
        begins++; beginDelay()
        retained = current == RoundPhase.RESPONSE; prepared = false; current = RoundPhase.SCANNING
    }
    /** Models Rust event 64 moving the round from awaiting-camera-stop to stopped. */
    fun event64() {
        if (current == RoundPhase.STOPPING) {
            closedScanArguments.add(scan.copyOf())
            physicalStops++
            current = RoundPhase.STOPPED
        }
    }
    /** A unified scan hands over a request that already started. */
    fun adopted(ready: Boolean) { current = if (ready) RoundPhase.STOPPING else RoundPhase.SCANNING }
    var frameDelay: () -> Unit = {}
    override fun frame(scan: ByteArray, fragment: ByteArray): ByteArray {
        intakeArguments.add(scan.copyOf() to fragment.copyOf())
        return (framePacketOverride?.copyOf() ?: packet(this.scan, number(uniqueOverride ?: 1),
        number(expectedOverride ?: if (frameState == 3) 1 else 2), number(frameState),
        number(if (frameState == 3) CameraFrame.TERMINAL else CameraFrame.PROGRESS)).also {
        ByteBuffer.wrap(it).putInt(frameStatusOverride ?: if (frameState == 3) 0 else 4)
    }).also {
            if (ByteBuffer.wrap(it).int == 0 && frameState == 3) current = RoundPhase.STOPPING
            intakeFrames++; returnedScanPacket = it; frameDelay()
        }
    }
    private fun hidden(hidden: ByteArray): ByteArray {
        hiddenArguments.add(hidden.copyOf())
        if (hiddenStatus != 0) return ByteBuffer.allocate(168).putInt(hiddenStatus).array()
        return packet(number(outcome), if (outcome in setOf(1, 3)) review else ByteArray(32),
            if (outcome in setOf(1, 3)) retire else ByteArray(32), if (outcome in setOf(1, 3)) terminal else ByteArray(32),
            if (outcome == 2) pair else ByteArray(64))
            .also { hiddenPacket = it }
    }
    var reviewPacketOverride: ByteArray? = null
    var returnedReviewPacket: ByteArray? = null
    var shortReviewPacket = false
    val candidate = ByteArray(32) { 21 }
    var commits = 0
    var aborts = 0
    var commitPacketOverride: ByteArray? = null
    var loseCommitReply = false
    var abortPendingReplies = 0
    var commitDelay: () -> Unit = {}
    val committedCandidates = mutableListOf<ByteArray>()
    val abortedCandidates = mutableListOf<ByteArray>()
    override fun prepareHidden(scan: ByteArray): ByteArray {
        // The close that overtook this worker already took the scan.
        if (phase() != RoundPhase.STOPPED) return ByteBuffer.allocate(204).putInt(VaultStatusCode.INVALID_HANDLE).array()
        val old = this.hidden(scan)
        try {
            val status = ByteBuffer.wrap(old).int
            if (status != 0) return ByteBuffer.allocate(204).putInt(status).array().also { hiddenPacket = it }
            val value = ByteBuffer.wrap(old)
            value.int
            val outcome = value.int
            current = if (outcome == 2) RoundPhase.RESPONSE else RoundPhase.PREPARING
            prepared = outcome != 2
            return ByteBuffer.allocate(204).putInt(0).putInt(outcome).apply {
                if (outcome == 2) {
                    put(ByteArray(128)); putInt(0); put(pair)
                } else {
                    put(candidate); put(retire); put(terminal); put(binding)
                    putInt(reviewPacketOverride?.let { (it.size - 68).coerceAtLeast(1) } ?: 1)
                    put(ByteArray(64))
                }
            }.array().also { hiddenPacket = it }
        } finally { old.fill(0) }
    }
    override fun preparedReview(candidate: ByteArray): ByteArray {
        val packet = review(candidate)
        if (packet.size >= 68 && ByteBuffer.wrap(packet).int == 0 &&
            (0 until 32).all { packet[it + 4] == review[it] }) candidate.copyInto(packet, 4)
        return packet
    }
    /** Rust repeats the same receipt for a repeated commit. */
    override fun commitPrepared(candidate: ByteArray, binding: ByteArray): ByteArray? {
        if (closing != null) return ByteBuffer.allocate(104).putInt(VaultStatusCode.INVALID_HANDLE).array()
        committedCandidates.add(candidate.copyOf())
        assertArrayEquals(this.candidate, candidate)
        assertArrayEquals(this.binding, binding)
        commits++
        current = RoundPhase.REVIEW; retained = false
        commitDelay()
        if (loseCommitReply) { loseCommitReply = false; return null }
        return commitPacketOverride?.copyOf() ?: ByteBuffer.allocate(104).putInt(0).putInt(2)
            .put(review).put(retire).put(terminal).array()
    }
    override fun review(review: ByteArray): ByteArray {
        reviewArguments.add(review.copyOf())
        reviewHandle = review
        reviewDelay()
        reviewPacketOverride?.let { return it.copyOf().also { packet -> returnedReviewPacket = packet } }
        if (shortReviewPacket) return ByteArray(67)
        return packet(this.review, binding, byteArrayOf(1))
    }
    override fun approve(review: ByteArray, binding: ByteArray): ByteArray {
        approvalArguments.add(review.copyOf() to binding.copyOf())
        approvals++; assertArrayEquals(this.binding, binding)
        current = RoundPhase.APPROVAL; prepared = false; approving = true
        return packet(ByteArray(32) { 8 }).also { approvalPacket = it }
    }
    override fun redisplay(display: ByteArray, acknowledgement: ByteArray): ByteArray {
        displays++; assertArrayEquals(pair.copyOfRange(0, 32), display); assertArrayEquals(pair.copyOfRange(32, 64), acknowledgement)
        recordRedisplay(display, acknowledgement)
        return packet(byteArrayOf(2))
    }
    private fun recordRedisplay(display: ByteArray, acknowledgement: ByteArray) {
        redisplayArguments.add(display.copyOf() to acknowledgement.copyOf())
    }
    var frameCalls = 0
    val responseFrameArguments = mutableListOf<Triple<ByteArray, ByteArray, Int>>()
    var responsePacketOverride: ByteArray? = null
    var lastPacket: ByteArray? = null
    var responseCount = 1
    var memberCount = 1
    var paymentNetworks = listOf("mainnet")
    var canonicalBytes = 400
    var responseRequestDigest = "12".repeat(32)
    var responseSide = 21
    val responseCoarser get() = if (2 * responseCount <= 128)
        listOf(2 * responseCount) else emptyList()
    val responseRepair get() = if (responseCount == 1) 0 else responseCount
    var responseIndexOverride: Int? = null
    var responseDelay: () -> Unit = {}
    override fun responseFrame(display: ByteArray, acknowledgement: ByteArray, index: Int): ByteArray {
        responseFrameArguments.add(Triple(display.copyOf(), acknowledgement.copyOf(), index))
        frameCalls++; responseDelay()
        assertArrayEquals(pair.copyOfRange(0, 32), display)
        assertArrayEquals(pair.copyOfRange(32, 64), acknowledgement)
        val cycleCount = if (index < responseCount + responseRepair) responseCount else responseCoarser.singleOrNull() ?: responseCount
        return (responsePacketOverride?.copyOf() ?: packet(number(responseIndexOverride ?: index), number(cycleCount), number(responseSide),
            ByteArray((responseSide * responseSide + 7) / 8) { if (it == 0) 0x80.toByte() else 0 })
            ).also { lastPacket = it }
    }
    fun decode(bytes: ByteArray): Map<String, Any?> = if (bytes.single() == 1.toByte()) reviewProjectionOverride ?: mapOf(
        "schema_version" to 1, "profile" to "signing_request", "purpose" to "payment", "review_binding" to binding.hex(),
        "operation_id" to nativeId, "request_digest" to "12".repeat(32), "network" to paymentNetworks.first(),
        "account_commitment" to "23".repeat(32), "member_count" to memberCount,
        "projected_response_geometry" to mapOf("canonical_bytes" to 400, "fragment_count" to responseCount, "max_qr_side" to null, "qr_payload_bytes" to null),
        "content" to mapOf("fee_zat" to 10_000, "fee_above_standard" to false, "change_index_unusual" to false, "total_leaving_zat" to 10_001,
            "pools" to listOf(mapOf("pool" to "ironwood", "input_zat" to 10_001, "owned_output_zat" to 0, "external_output_zat" to 1, "net_zat" to "10001")),
            "verified_intermediates" to emptyList<Any>(), "members" to List(memberCount) { mapOf("ordinal" to it, "change_index_unusual" to false, "review" to mapOf("schema_version" to 1, "network" to paymentNetworks[it % paymentNetworks.size], "account_commitment" to "23".repeat(32), "inputs" to emptyList<Any>(), "opaque_zero_outputs" to emptyList<Any>(), "fee_above_standard" to false, "change_index_unusual" to false)) }),
    ) else mapOf(
        "ok" to true, "kind" to "signingRoundResponse", "protocolVersion" to 1,
        "operationId" to nativeId, "requestDigest" to responseRequestDigest,
        "aggregateReviewHash" to binding.hex(),
        "itemCount" to memberCount, "canonicalBytes" to canonicalBytes, "frameCount" to responseCount, "maxSide" to responseSide,
        "coarserFrameCounts" to responseCoarser, "repairFrameCount" to responseRepair,
    )
}

internal class RoundProtectedFake(private val native: RoundNativeFake) {
    data class Call(val id: String, val lease: ByteArray)
    val arguments = mutableListOf<Call>()
    var reads = 0
    var failure: VaultFailureCode? = null
    var observedLease: ByteArray? = null
    var returnedPair: ByteArray? = null
    fun sign(id: String, lease: ByteArray, completion: (Result<ByteArray>) -> Unit) {
        arguments.add(Call(id, lease.copyOf()))
        reads++
        observedLease = lease
        failure?.let { completion(Result.failure(VaultFailure(it))); return }
        native.signed = true
        completion(Result.success(native.pair.copyOf().also { returnedPair = it }))
    }
}

/** The production owner on the fake, without the process-wide session admission. */
internal fun roundCoordinator(
    scheduler: VaultScheduler, native: RoundNativeFake, protected: RoundProtectedFake = RoundProtectedFake(native),
    foreground: () -> Boolean = { true }, registerCamera: (String) -> Boolean = { true },
    clearCamera: (String) -> Unit = {}, event: (Map<String, Any?>) -> Unit = {},
    jsonDecoder: ((ByteArray) -> Map<String, Any?>)? = null,
    beginKeepAwake: (String) -> Boolean = { true }, endKeepAwake: (String) -> Unit = {},
    ownerRetained: (String, Boolean) -> Boolean = { _, closing -> !closing },
    seam: SigningRoundNative = native,
    sign: (String, ByteArray, (Result<ByteArray>) -> Unit) -> Unit = protected::sign,
): AndroidSharedSpendCoordinator {
    native.scheduler = scheduler
    return AndroidSharedSpendCoordinator(scheduler, sign, native::request, foreground, event,
        beginKeepAwake, endKeepAwake, seam, ownerRetained, {}, jsonDecoder)
}
