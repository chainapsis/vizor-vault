package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.lang.reflect.Modifier
import org.junit.Assert.*
import org.junit.Test

class RoundResponseFrameTest {
    private val operation = "44".repeat(32)
    private val metadata = RoundResponseMetadata("11".repeat(32), "22".repeat(32), 4, 4000, 12, 117,
        listOf(20, 40), 440)
    private fun packet(index: Int = 0, count: Int = 12, side: Int = 21) =
        ByteBuffer.allocate(16 + side * side).putInt(0).putInt(index).putInt(count).putInt(side)
            .put(ByteArray(side * side) { 0x30 }).array()
    private fun rejected(body: () -> Unit) {
        try { body(); fail("malformed native packet was accepted") }
        catch (failure: VaultFailure) { assertEquals(VaultFailureCode.NATIVE, failure.code) }
    }
    private fun facts() = mapOf<String, Any?>("ok" to true, "kind" to "signingRoundResponse", "protocolVersion" to 1,
        "operationId" to operation, "requestDigest" to metadata.requestDigest,
        "aggregateReviewHash" to metadata.aggregateReviewHash,
        "itemCount" to 4, "canonicalBytes" to 4000, "frameCount" to 12, "maxSide" to 117,
        "coarserFrameCounts" to listOf(20, 40), "repairFrameCount" to 440)

    @Test fun metadataIsExactAndKeepsTheResponseFrameLimit() {
        val facts = facts()
        assertEquals(metadata, RoundResponseMetadata.parse(facts, operation))
        for (key in facts.keys) rejected { RoundResponseMetadata.parse(facts - key, operation) }
        for ((key, value) in listOf("frames" to emptyList<Any>(), "frameCount" to 0, "frameCount" to 220,
            "canonicalBytes" to 0, "canonicalBytes" to 128 * 1024 + 1, "maxSide" to 22, "maxSide" to 121,
            "maxSide" to null, "itemCount" to ResponseLimits.maximumMembers + 1, "requestDigest" to "private", "roundIndex" to 1)) {
            rejected { RoundResponseMetadata.parse(facts + (key to value), operation) }
        }
        rejected { RoundResponseMetadata.parse(facts, "55".repeat(32)) }
    }

    @Test fun roundMetadataAcceptsTheUnifiedMaximum() {
        // No coarser cycle or repair tail, which every frame count admits.
        val unscheduled = facts() + mapOf("coarserFrameCounts" to emptyList<Int>(), "repairFrameCount" to 0)
        for (count in listOf(1, 12, 13, 32, 40, 209, 219)) {
            val parsed = RoundResponseMetadata.parse(unscheduled + mapOf("frameCount" to count, "itemCount" to ResponseLimits.maximumMembers), operation)
            assertEquals(count, parsed.frameCount)
            assertEquals(ResponseLimits.maximumMembers, parsed.itemCount)
            assertTrue(signingRoundResponseFrameCountAllowed(count))
        }
        for (count in listOf(-1, 0, 220)) {
            assertFalse(signingRoundResponseFrameCountAllowed(count))
            rejected { RoundResponseMetadata.parse(unscheduled + ("frameCount" to count), operation) }
        }
        rejected { RoundResponseMetadata.parse(unscheduled + ("itemCount" to ResponseLimits.maximumMembers + 1), operation) }
    }

    @Test fun fortyFrameIndexAndCountRemainExactAtTheSideLimit() {
        val full = metadata.copy(itemCount = 40, canonicalBytes = 24_000, frameCount = 40,
            coarserFrameCounts = listOf(120), repairFrameCount = 348)
        val frame = parseRoundResponseFrame(packet(index = 39, count = 40, side = 117), 39, full)
        assertEquals(39, frame.index)
        assertEquals(40, frame.count)
        assertEquals(117 * 117, frame.modules.size)
        frame.close()
        assertTrue(frame.modules.all { it == 0.toByte() })
        for (bad in listOf(packet(index = 40, count = 40), packet(index = 39, count = 39),
            packet(index = 39, count = 41), packet(index = 39, count = 40, side = 121))) {
            rejected { parseRoundResponseFrame(bad, 39, full) }
        }
        rejected { parseRoundResponseFrame(packet(index = 219, count = 220), 219, full.copy(frameCount = 220)) }
        rejected { parseRoundResponseFrame(packet(index = 39, count = 40, side = 121), 39, full.copy(maxSide = 121)) }
    }

    @Test fun aScheduleOutsideTheTransportLimitsIsRefused() {
        // The three cycles use 72 of the 512 playback slots.
        val limit = facts() + mapOf("coarserFrameCounts" to listOf(20, 40), "repairFrameCount" to 440)
        assertEquals(440, RoundResponseMetadata.parse(limit, operation).repairFrameCount)
        for ((key, value) in listOf("coarserFrameCounts" to listOf(12), "coarserFrameCounts" to listOf(40, 20),
            "coarserFrameCounts" to listOf(20, 129), "coarserFrameCounts" to listOf(20, 40, 80),
            "coarserFrameCounts" to listOf(127, 128),
            "coarserFrameCounts" to listOf(20, "40"), "coarserFrameCounts" to null,
            "repairFrameCount" to -1, "repairFrameCount" to 441, "repairFrameCount" to null)) {
            rejected { RoundResponseMetadata.parse(limit + (key to value), operation) }
        }
        // Only a pair has the tighter first-cycle limit. Large responses use one cycle.
        fun cycles(coarser: List<Int>) = limit + mapOf("canonicalBytes" to 24_000, "frameCount" to 40,
            "coarserFrameCounts" to coarser, "repairFrameCount" to 0)
        assertEquals(0, RoundResponseMetadata.parse(cycles(listOf(120)), operation).repairFrameCount)
        assertEquals(0, RoundResponseMetadata.parse(cycles(listOf(64, 128)), operation).repairFrameCount)
        rejected { RoundResponseMetadata.parse(cycles(listOf(65, 128)), operation) }
        rejected { RoundResponseMetadata.parse(cycles(listOf(100, 117)), operation) }
        rejected { RoundResponseMetadata.parse(cycles(listOf(100, 128)), operation) }
    }

    @Test fun coarseSlotsUseTheirOwnCycleCount() {
        // A 12,800-byte round: 22 frames, cycles of 64 and 128, then 297 slots of repair tail.
        val full = metadata.copy(canonicalBytes = 12_800, frameCount = 22,
            coarserFrameCounts = listOf(64, 128), repairFrameCount = 297)
        for ((index, count) in listOf(22 to 64, 85 to 64, 86 to 128, 213 to 128, 214 to 22, 510 to 22)) {
            val frame = parseRoundResponseFrame(packet(index = index, count = count),
                index, full)
            assertEquals(index, frame.index)
            assertEquals(count, frame.count)

            frame.close()
        }
        rejected { parseRoundResponseFrame(packet(index = 22, count = 22),
            22, full) }
        rejected { parseRoundResponseFrame(packet(index = 214, count = 128),
            214, full) }
        rejected { parseRoundResponseFrame(packet(index = 511, count = 22),
            511, full) }
    }

    @Test fun repairFramesAreBoundedByThePrimarySideAndCoarseFramesByTheLimit() {
        val one = metadata.copy(canonicalBytes = 7_890, frameCount = 14, maxSide = 101,
            coarserFrameCounts = listOf(40, 79), repairFrameCount = 378)
        fun parse(index: Int, count: Int, side: Int) = parseRoundResponseFrame(
            packet(index = index, count = count, side = side), index, one)
        for ((index, count) in listOf(0 to 14, 133 to 14, 150 to 14, 510 to 14)) {
            parse(index, count, 101).close()
            rejected { parse(index, count, 105) }
        }
        parse(14, 40, 117).close()
        parse(54, 79, 117).close()
        rejected { parse(511, 14, 101) }
    }

    @Test fun firstMiddleAndLastFramesAreMutableExclusiveCopies() {
        for (index in listOf(0, 6, 11)) {
            val source = packet(index, side = 117)
            val frame = parseRoundResponseFrame(source, index, metadata)
            assertEquals(index, frame.index)
            assertEquals(12, frame.count)
            assertEquals(117 * 117, frame.modules.size)
            source.fill(0)
            assertTrue(frame.modules.all { it == 0x30.toByte() })
            frame.close()
            assertTrue(frame.modules.all { it == 0.toByte() })
        }
        rejected { parseRoundResponseFrame(packet(12), 12, metadata) }
    }

    @Test fun geometryAsciiCountAndPacketShapeRemainClosed() {
        for (bad in listOf(packet(1), packet(count = 11), packet(side = 22), packet(side = 121),
            packet().dropLast(1).toByteArray(), packet() + byteArrayOf(0), packet().also { it[16] = 1 })) {
            rejected { parseRoundResponseFrame(bad, 0, metadata) }
        }
    }

    @Test fun failurePacketsHaveNoGeometryOrModulePayload() {
        for ((status, code) in mapOf(4 to VaultFailureCode.BUSY, 9 to VaultFailureCode.STORAGE,
            32 to VaultFailureCode.NATIVE, 34 to VaultFailureCode.MULTIPLE_EXTERNAL_RECIPIENTS)) {
            val packet = ByteBuffer.allocate(16).putInt(status).array()
            val failure = runCatching { parseRoundResponseFrame(packet, 0, metadata) }.exceptionOrNull()
            assertEquals(code, (failure as VaultFailure).code)
        }
        val failure = ByteBuffer.allocate(16).putInt(5).array()
        try { parseRoundResponseFrame(failure, 0, metadata); fail() }
        catch (error: VaultFailure) { assertEquals(VaultFailureCode.EXPIRED, error.code) }
        rejected { parseRoundResponseFrame(failure + byteArrayOf(0x30), 0, metadata) }
        rejected { parseRoundResponseFrame(failure.copyOf().also { it[7] = 1 }, 0, metadata) }
    }

    @Test fun channelReplyKeepsMainKeysAndErasesTheMatrixAfterCodecAcknowledgement() {
        for (throws in listOf(false, true)) {
            val frame = parseRoundResponseFrame(packet(), 0, metadata)
            var successes = 0
            var errors = 0
            val result = object : io.flutter.plugin.common.MethodChannel.Result {
                override fun success(result: Any?) {
                    successes++
                    val map = result as Map<*, *>
                    assertEquals(setOf("version", "id", "displayId", "index", "count", "size", "modules"), map.keys)
                    assertEquals(operation, map["id"])
                    assertTrue((map["modules"] as ByteArray).all { it == 0x30.toByte() })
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
