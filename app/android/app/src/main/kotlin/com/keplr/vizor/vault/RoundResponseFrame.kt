package com.keplr.vizor.vault

import java.nio.ByteBuffer
import io.flutter.plugin.common.MethodChannel

internal const val MAX_SIGNING_ROUND_MEMBERS = 40
internal const val MAX_SIGNING_ROUND_RESPONSE_FRAMES = 40
internal fun signingRoundResponseFrameCountAllowed(count: Int): Boolean = count in 1..MAX_SIGNING_ROUND_RESPONSE_FRAMES

/** Unique fragments that one receiver admits, which every frame of a response display fits. */
private const val RESPONSE_UNIQUE_FRAGMENTS = 256
/** Frames of one cycle, the transport's fragment cap. */
private const val MAX_RESPONSE_CYCLE_FRAMES = 128

/** Public response facts only; the retained native response pair stays in the adapter. */
internal data class RoundResponseMetadata(
    val roundDigest: String,
    val aggregateReviewHash: String,
    val acceptedPrefixDigest: String,
    val itemCount: Int,
    val canonicalBytes: Int,
    val frameCount: Int,
    val maxSide: Int,
    /** Rust's schedule: the coarser cycles after the primary one, then the primary playback's repair tail. */
    val coarserFrameCounts: List<Int>,
    val repairFrameCount: Int,
) {
    private val repairSlot: Int = frameCount + coarserFrameCounts.sum()

    fun countForSlot(index: Int): Int? {
        if (index < 0) return null
        var position = index
        for (count in listOf(frameCount) + coarserFrameCounts) {
            if (position < count) return count
            position -= count
        }
        return frameCount.takeIf { position < repairFrameCount }
    }

    /** Whether a slot shows the primary density, whose side the metadata bounds. */
    fun isPrimarySlot(index: Int): Boolean =
        index in 0 until frameCount || index - repairSlot in 0 until repairFrameCount

    companion object {
        fun parse(root: Map<String, Any?>, operation: String, round: Long): RoundResponseMetadata {
            fun invalid(): Nothing = throw VaultFailure(VaultFailureCode.NATIVE)
            fun integer(name: String, range: IntRange): Int {
                val value = when (val raw = root[name]) { is Int -> raw.toLong(); is Long -> raw; else -> invalid() }
                if (value !in range.first.toLong()..range.last.toLong()) invalid()
                return value.toInt()
            }
            fun digest(name: String): String = (root[name] as? String)?.takeIf {
                it.length == 64 && it.all { char -> char in "0123456789abcdef" }
            } ?: invalid()
            if (root.keys != setOf("ok", "kind", "protocolVersion", "operationId", "roundIndex", "roundDigest",
                    "aggregateReviewHash", "acceptedPrefixDigest", "itemCount", "canonicalBytes", "frameCount", "maxSide",
                    "coarserFrameCounts", "repairFrameCount") ||
                root["ok"] != true || root["kind"] != "signingRoundResponse" ||
                integer("protocolVersion", 1..1) != 1 || root["operationId"] != operation ||
                (when (val index = root["roundIndex"]) { is Int -> index.toLong(); is Long -> index; else -> invalid() }) != round) invalid()
            val side = integer("maxSide", 21..117)
            if (side % 4 != 1) invalid()
            val frames = integer("frameCount", 1..MAX_SIGNING_ROUND_RESPONSE_FRAMES)
            // Rust derives the schedule; this only bounds it. Each coarser cycle is longer than
            // the one before and within the fragment cap. A repair tail shows at most two slots for
            // each unique fragment that the cycles leave a receiver.
            val coarser = (root["coarserFrameCounts"] as? List<*>)?.takeIf { it.size <= 2 } ?: invalid()
            var previous = frames
            val counts = coarser.map {
                val count = when (it) { is Int -> it.toLong(); is Long -> it; else -> invalid() }
                if (count <= previous || count > MAX_RESPONSE_CYCLE_FRAMES) invalid()
                previous = count.toInt()
                count.toInt()
            }
            val repair = integer("repairFrameCount", 0..2 * (RESPONSE_UNIQUE_FRAGMENTS - frames - counts.sum()))
            return RoundResponseMetadata(digest("roundDigest"), digest("aggregateReviewHash"), digest("acceptedPrefixDigest"),
                integer("itemCount", 1..MAX_SIGNING_ROUND_MEMBERS), integer("canonicalBytes", 1..70 * 1024), frames, side,
                counts, repair)
        }
    }
}

/** One mutable matrix, erased after the original Main channel acknowledgement. */
internal class RoundResponseFrame(
    val index: Int, val count: Int, val size: Int, val modules: ByteArray, val lifetime: AndroidQrLifetime,
) : AutoCloseable {
    override fun close() { modules.fill(0) }
}

internal fun parseRoundResponseFrame(
    packet: ByteArray, requested: Int, metadata: RoundResponseMetadata,
    retained: AndroidQrLifetime, now: Long,
): RoundResponseFrame {
    fun invalid(): Nothing = throw VaultFailure(VaultFailureCode.NATIVE)
    if (packet.size < 24) invalid()
    val value = ByteBuffer.wrap(packet)
    val status = value.int
    val index = value.int; val count = value.int; val side = value.int
    val kind = value.int; val remaining = value.int
    if (status != 0) {
        if (packet.size != 24 || listOf(index, count, side, kind, remaining).any { it != 0 }) invalid()
        throw VaultFailure(when (status) {
            4 -> VaultFailureCode.BUSY; 5 -> VaultFailureCode.EXPIRED
            13 -> VaultFailureCode.RESOURCE_LIMIT; 20 -> VaultFailureCode.CONSENSUS_BRANCH_EXPIRY
            31 -> VaultFailureCode.EXPIRY_OUT_OF_RANGE
            21 -> VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED
            22 -> VaultFailureCode.UNSUPPORTED_REQUEST; 23 -> VaultFailureCode.UNSUPPORTED_VERSION
            else -> VaultFailureCode.NATIVE
        })
    }
    val expectedCount = metadata.countForSlot(requested) ?: invalid()
    val maximumSide = if (metadata.isPrimarySlot(requested)) metadata.maxSide else 117
    if (!signingRoundResponseFrameCountAllowed(metadata.frameCount) ||
        index != requested || count != expectedCount ||
        side !in 21..minOf(117, maximumSide) || side % 4 != 1 || packet.size != 24 + side * side) invalid()
    val observed = AndroidQrLifetime.capture(kind, remaining, now) ?: invalid()
    when (retained) {
        AndroidQrLifetime.Untimed -> if (observed !is AndroidQrLifetime.Untimed) invalid()
        is AndroidQrLifetime.Timed -> if (observed !is AndroidQrLifetime.Timed || retained.failure(now) != null) invalid()
    }
    for (offset in 24 until packet.size) if (packet[offset] != 0x30.toByte() && packet[offset] != 0x31.toByte()) invalid()
    val tightened = retained.tightened(kind, remaining, now) ?: invalid()
    return RoundResponseFrame(index, count, side, packet.copyOfRange(24, packet.size), tightened)
}

/** The adapter retains its original frame worker until this codec reply returns. */
internal fun deliverRoundResponseFrame(
    id: String, displayId: String, reply: Result<RoundResponseFrame>, result: MethodChannel.Result,
) {
    try {
        val frame = reply.getOrThrow()
        result.success(mapOf("version" to 1, "id" to id, "displayId" to displayId,
            "index" to frame.index, "count" to frame.count, "size" to frame.size, "modules" to frame.modules))
    } catch (failure: Throwable) {
        val code = (failure as? VaultFailure)?.code ?: VaultFailureCode.NATIVE
        result.error("vault_${code.name.lowercase(java.util.Locale.ROOT)}", "The response frame is unavailable.", null)
    } finally {
        reply.getOrNull()?.close()
    }
}
