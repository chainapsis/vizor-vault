package com.keplr.vizor.vault

import java.nio.ByteBuffer
import io.flutter.plugin.common.MethodChannel

/** One mutable matrix, erased after the original Main channel acknowledgement. */
internal class RoundResponseFrame(
    val index: Int, val count: Int, val size: Int, val modules: ByteArray,
) : AutoCloseable {
    override fun close() { modules.fill(0) }
}

internal fun parseRoundResponseFrame(packet: ByteArray): RoundResponseFrame {
    if (packet.size < 16) throw VaultFailure(VaultFailureCode.NATIVE)
    val value = ByteBuffer.wrap(packet)
    val status = value.int
    if (status != 0) throw VaultFailure(roundPacketFailure(status))
    val index = value.int; val count = value.int; val side = value.int
    if (side !in 21..ResponseLimits.maximumSide || side % 4 != 1 ||
        packet.size != 16 + (side * side + 7) / 8 || (packet.last().toInt() and 0x7f) != 0
    ) throw VaultFailure(VaultFailureCode.NATIVE)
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
