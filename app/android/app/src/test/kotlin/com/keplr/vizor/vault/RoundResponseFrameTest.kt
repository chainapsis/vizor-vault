package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.lang.reflect.Modifier
import org.junit.Assert.*
import org.junit.Test

class RoundResponseFrameTest {
    private val operation = "44".repeat(32)
    private val metadata = RoundResponseMetadata("11".repeat(32), "22".repeat(32), 4, 4000, 12, listOf(20, 40), 440)
    private fun packet(index: Int = 0, count: Int = 12, side: Int = 21) =
        ByteBuffer.allocate(16 + (side * side + 7) / 8).putInt(0).putInt(index).putInt(count).putInt(side)
            .put(ByteArray((side * side + 7) / 8) { 0x80.toByte() }).array()
    private fun rejected(body: () -> Unit) {
        try { body(); fail("malformed native packet was accepted") }
        catch (failure: VaultFailure) { assertEquals(VaultFailureCode.NATIVE, failure.code) }
    }
    private fun facts() = mapOf<String, Any?>("ok" to true, "kind" to "signingRoundResponse", "protocolVersion" to 1,
        "operationId" to operation, "requestDigest" to metadata.requestDigest,
        "aggregateReviewHash" to metadata.aggregateReviewHash,
        "itemCount" to 4, "canonicalBytes" to 4000, "frameCount" to 12, "maxSide" to 117,
        "coarserFrameCounts" to listOf(20, 40), "repairFrameCount" to 440)

    @Test fun metadataNeedsEachFactAndItsOwnOperation() {
        val facts = facts()
        assertEquals(metadata, RoundResponseMetadata.parse(facts, operation))
        for (key in facts.keys - setOf("ok", "kind", "protocolVersion", "maxSide"))
            rejected { RoundResponseMetadata.parse(facts - key, operation) }
        rejected { RoundResponseMetadata.parse(facts, "55".repeat(32)) }
    }

    @Test fun firstMiddleAndLastFramesAreMutableExclusiveCopies() {
        for (index in listOf(0, 6, 11)) {
            val source = packet(index, side = 117)
            val frame = parseRoundResponseFrame(source)
            assertEquals(index, frame.index)
            assertEquals(12, frame.count)
            assertEquals(1712, frame.modules.size)
            source.fill(0)
            assertTrue(frame.modules.all { it == 0x80.toByte() })
            frame.close()
            assertTrue(frame.modules.all { it == 0.toByte() })
        }
        rejected { parseRoundResponseFrame(packet().apply { this[lastIndex] = 1 }) }
        rejected { parseRoundResponseFrame(packet().dropLast(1).toByteArray()) }
    }

    @Test fun failurePacketsKeepTheirRustStatus() {
        for ((status, code) in mapOf(4 to VaultFailureCode.BUSY, 9 to VaultFailureCode.STORAGE,
            32 to VaultFailureCode.NATIVE, 34 to VaultFailureCode.MULTIPLE_EXTERNAL_RECIPIENTS)) {
            val packet = ByteBuffer.allocate(16).putInt(status).array()
            val failure = runCatching { parseRoundResponseFrame(packet) }.exceptionOrNull()
            assertEquals(code, (failure as VaultFailure).code)
        }
        val failure = ByteBuffer.allocate(16).putInt(5).array()
        try { parseRoundResponseFrame(failure); fail() }
        catch (error: VaultFailure) { assertEquals(VaultFailureCode.EXPIRED, error.code) }
    }

    @Test fun channelReplyKeepsMainKeysAndErasesTheMatrixAfterCodecAcknowledgement() {
        for (throws in listOf(false, true)) {
            val frame = parseRoundResponseFrame(packet())
            var successes = 0
            var errors = 0
            val result = object : io.flutter.plugin.common.MethodChannel.Result {
                override fun success(result: Any?) {
                    successes++
                    val map = result as Map<*, *>
                    assertEquals(setOf("version", "id", "displayId", "index", "count", "size", "modules"), map.keys)
                    assertEquals(operation, map["id"])
                    assertTrue((map["modules"] as ByteArray).all { it == 0x80.toByte() })
                    if (throws) throw IllegalStateException("synthetic codec failure")
                }
                override fun error(code: String, message: String?, details: Any?) { errors++ }
                override fun notImplemented() = fail("unexpected fallback")
            }
            deliverRoundResponseFrame(operation, "55".repeat(32), Result.success(frame), result)
            assertEquals(1, successes)
            assertEquals(if (throws) 1 else 0, errors)
            assertTrue(frame.modules.all { it == 0.toByte() })
        }
    }

    @Test fun indexedJniDeclarationMatchesTheExistingNativeAbi() {
        val method = NativeBridge::class.java.getDeclaredMethod("roundResponseFrame", ByteArray::class.java,
            ByteArray::class.java, Int::class.javaPrimitiveType)
        assertEquals(ByteArray::class.java, method.returnType)
        assertTrue(Modifier.isNative(method.modifiers))
    }
}
