package com.chainapsis.seal

import java.nio.ByteBuffer
import org.junit.Assert.*
import org.junit.Test

class UnifiedScanContractTest {
    private val id = "1".repeat(64)
    private val handle = "2".repeat(64)
    private val selected = "3".repeat(64)
    private fun command(vararg extra: Pair<String, Any>) = mapOf<String, Any>("version" to 1, "id" to id,
        "handle" to handle, "generation" to 7L) + extra
    private fun round(status: Int = 4, state: Int = 1, kind: Int = 2, remaining: Int = 0) =
        ByteBuffer.allocate(56).putInt(status).put(ByteArray(32) { 4 }).putInt(1).putInt(2)
            .putInt(kind).putInt(remaining).putInt(state).array()

    @Test fun exactMethodsRequireNonzeroIdentitiesPositiveIntegerGenerationAndClosedKeys() {
        assertNotNull(UnifiedScanCommand.parse("startUnifiedScan", mapOf("version" to 1, "id" to id)))
        for (method in listOf("adoptUnifiedScan", "cancelUnifiedScan", "acknowledgeUnifiedScanCancelledHidden")) {
            assertNotNull(UnifiedScanCommand.parse(method, command()))
            for (value in listOf<Any>(0, -1, 1.0, true, "7")) {
                assertNull(UnifiedScanCommand.parse(method, command() + ("generation" to value)))
            }
            assertNull(UnifiedScanCommand.parse(method, command("payload" to "not allowed")))
            assertNull(UnifiedScanCommand.parse(method, command() + ("handle" to "0".repeat(64))))
        }
        assertNotNull(UnifiedScanCommand.parse("acknowledgeUnifiedScanSelection", command("selection" to "request", "selectedHandle" to selected)))
        assertNull(UnifiedScanCommand.parse("acknowledgeUnifiedScanSelection", command("selection" to "request", "selectedHandle" to handle)))
        assertNull(UnifiedScanCommand.parse("acknowledgeUnifiedScanSelection", command("selection" to "other", "selectedHandle" to selected)))
        assertNull(UnifiedScanCommand.parse("startUnifiedScan", mapOf("version" to true, "id" to id)))
        assertNull(UnifiedScanCommand.parse("startUnifiedScan", mapOf("version" to 1, "id" to "0".repeat(64))))
    }

    @Test fun oldAdoptionNameIsRejectedInsteadOfFallingBack() {
        assertNull(UnifiedScanCommand.parse("acknowledgeUnifiedScanHidden", command()))
    }

    @Test fun selectedReadsConsumesAndPresentationHaveClosedDistinctSchemas() {
        val selectedIdentity = mapOf<String, Any>("version" to 1, "id" to id, "handle" to selected)
        assertNotNull(UnifiedScanCommand.parse("readSelectedScanState", selectedIdentity))
        assertNull(UnifiedScanCommand.parse("readSelectedScanState", selectedIdentity + ("generation" to 1)))
        assertNull(UnifiedScanCommand.parse("readSelectedScanState", selectedIdentity + ("payload" to "forbidden")))
        assertNotNull(UnifiedScanCommand.parse("consumeSelectedScanState", selectedIdentity + ("revision" to 1)))
        for (revision in listOf<Any>(0, -1, true, 1.0, "1", 2147483648L)) {
            assertNull(UnifiedScanCommand.parse("consumeSelectedScanState", selectedIdentity + ("revision" to revision)))
        }
        assertNull(UnifiedScanCommand.parse("consumeSelectedScanState", selectedIdentity))
        for (kind in listOf("request", "address")) {
            assertNotNull(UnifiedScanCommand.parse("acknowledgeScanPresentation", selectedIdentity + ("selection" to kind)))
        }
        assertNull(UnifiedScanCommand.parse("acknowledgeScanPresentation", selectedIdentity + ("selection" to "other")))
        assertNull(UnifiedScanCommand.parse("acknowledgeScanPresentation", selectedIdentity + mapOf("selection" to "request", "generation" to 1)))
        assertNull(UnifiedScanCommand.parse("readSelectedScanState", selectedIdentity + ("handle" to "0".repeat(64))))
    }

    @Test fun roundAdoptionConsumesPostReplayPacketsWithoutTreatingPendingAsBeginFailure() {
        for ((status, state) in listOf(4 to 1, 4 to 2, 0 to 3)) {
            val packet = round(status, state)
            UnifiedRoundAdoption.consume(packet, AndroidQrLifetime.Untimed, 10).use { parsed ->
                assertEquals(state == 3, parsed.ready)
                assertEquals(1, parsed.unique)
                assertEquals(2, parsed.expected)
                assertEquals(AndroidQrLifetime.Untimed, parsed.lifetime)
            }
            assertTrue(packet.all { it == 0.toByte() })
        }
    }

    @Test fun malformedOrAmbiguousPacketsFailClosedAndAreAlwaysErased() {
        for (packet in listOf(round(0, 0), round(0, 4), round(4, 3), round(0, 1), round(9, 0), round().copyOf(55),
            round().also { it.fill(0, 4, 36) }, round().also { ByteBuffer.wrap(it).putInt(36, -1) })) {
            try { UnifiedRoundAdoption.consume(packet, AndroidQrLifetime.Untimed, 10).close(); fail("Malformed packet accepted") }
            catch (_: VaultFailure) { assertTrue(packet.all { it == 0.toByte() }) }
        }
        try { UnifiedRoundAdoption.consume(null, AndroidQrLifetime.Untimed, 10); fail("Null delivery accepted") }
        catch (failure: VaultFailure) { assertEquals(VaultFailureCode.STORAGE, failure.code) }
    }

    @Test fun timedAdoptionOnlyTightensOriginalDeadlineAndUntimedNeverGainsACap() {
        UnifiedRoundAdoption.consume(round(kind = 1, remaining = 90), AndroidQrLifetime.Timed(100), 20).use {
            assertEquals(AndroidQrLifetime.Timed(100), it.lifetime)
        }
        UnifiedRoundAdoption.consume(round(), AndroidQrLifetime.Untimed, 1_000_000).use {
            assertNull(it.lifetime.failure(2_000_000))
        }
        try { UnifiedRoundAdoption.consume(round(kind = 1, remaining = 20), AndroidQrLifetime.Untimed, 10); fail("Policy changed") }
        catch (_: VaultFailure) { }
    }
}
