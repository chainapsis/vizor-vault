package com.keplr.vizor.vault

import java.nio.ByteBuffer
import io.flutter.plugin.common.MethodChannel

/** One mutable matrix, erased after the original Main channel acknowledgement. */
internal class RoundResponseFrame(
    val index: Int, val count: Int, val size: Int, val modules: ByteArray,
) : AutoCloseable {
    override fun close() { modules.fill(0) }
}

internal fun parseRoundResponseFrame(
    packet: ByteArray, requested: Int, metadata: RoundResponseMetadata,
): RoundResponseFrame {
    fun invalid(): Nothing = throw VaultFailure(VaultFailureCode.NATIVE)
    if (packet.size < 16) invalid()
    val value = ByteBuffer.wrap(packet)
    val status = value.int
    val index = value.int; val count = value.int; val side = value.int
    if (status != 0) {
        if (packet.size != 16 || listOf(index, count, side).any { it != 0 }) invalid()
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
    val maximumSide = if (metadata.isPrimarySlot(requested)) metadata.maxSide else ResponseLimits.maximumSide
    if (!signingRoundResponseFrameCountAllowed(metadata.frameCount) ||
        index != requested || count != expectedCount ||
        side !in 21..minOf(ResponseLimits.maximumSide, maximumSide) || side % 4 != 1 || packet.size != 16 + side * side) invalid()
    for (offset in 16 until packet.size) if (packet[offset] != 0x30.toByte() && packet[offset] != 0x31.toByte()) invalid()
    return RoundResponseFrame(index, count, side, packet.copyOfRange(16, packet.size))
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
