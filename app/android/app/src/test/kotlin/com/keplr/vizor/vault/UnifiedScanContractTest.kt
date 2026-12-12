package com.keplr.vizor.vault

import java.nio.ByteBuffer
import org.junit.Assert.*
import org.junit.Test

class UnifiedScanContractTest {
    @Test fun mixedPurposeRefusalHasItsOwnCauseAndErasesTheIntakePacket() {
        assertEquals("BINDING_MISMATCH", unifiedFailure(3).name)
        assertEquals("MIXED_PURPOSE", unifiedFailure(30).name)
        val packet = ByteBuffer.allocate(56).putInt(30).array()
        val failure = runCatching {
            UnifiedRoundAdoption.consume(packet, AndroidQrLifetime.Untimed, 10)
        }.exceptionOrNull() as VaultFailure
        assertEquals("MIXED_PURPOSE", failure.code.name)
        assertTrue(packet.all { it == 0.toByte() })
        val lease = ByteBuffer.allocate(44).putInt(30).array()
        assertEquals(VaultFailureCode.MIXED_PURPOSE,
            (runCatching { consumeUnifiedLease(lease, 10) }.exceptionOrNull() as VaultBeginRejection).code)
        assertTrue(lease.all { it == 0.toByte() })
        val malformed = ByteBuffer.allocate(56).putInt(30).put(1).array()
        assertEquals(VaultFailureCode.STORAGE,
            (runCatching { UnifiedRoundAdoption.consume(malformed, AndroidQrLifetime.Untimed, 10) }
                .exceptionOrNull() as VaultFailure).code)
        assertTrue(malformed.all { it == 0.toByte() })
    }

    private val id = "1".repeat(64)
    private val handle = "2".repeat(64)
    private val selected = "3".repeat(64)
    private fun command(vararg extra: Pair<String, Any>) = mapOf<String, Any>("version" to 1, "id" to id,
        "handle" to handle, "generation" to 7L) + extra
    private fun round(status: Int = 4, state: Int = 1, kind: Int = 2, remaining: Int = 0,
        unique: Int = 1, expected: Int = 2) =
        ByteBuffer.allocate(56).putInt(status).put(ByteArray(32) { 4 }).putInt(unique).putInt(expected)
            .putInt(kind).putInt(remaining).putInt(state).array()
    private fun spend(status: Int = 4, unique: Int = 1, expected: Int = 2) =
        ByteBuffer.allocate(44).putInt(status).put(ByteArray(32) { 5 }).putInt(unique).putInt(expected).array()

    @Test fun closedRoundContinuationKeepsItsLocalReasonAndRejectsPayloadOnRefusal() {
        assertEquals(VaultFailureCode.ROUND_CONTINUATION_UNAVAILABLE, unifiedFailure(26))
        val lease = ByteBuffer.allocate(44).putInt(26).array()
        val leaseFailure = runCatching { consumeUnifiedLease(lease, 10) }.exceptionOrNull() as VaultBeginRejection
        assertEquals(VaultFailureCode.ROUND_CONTINUATION_UNAVAILABLE, leaseFailure.code)
        assertTrue(lease.all { it == 0.toByte() })
        val packet = ByteBuffer.allocate(56).putInt(26).array()
        val failure = runCatching { UnifiedRoundAdoption.consume(packet, AndroidQrLifetime.Untimed, 10) }
            .exceptionOrNull() as VaultFailure
        assertEquals(VaultFailureCode.ROUND_CONTINUATION_UNAVAILABLE, failure.code)
        assertTrue(packet.all { it == 0.toByte() })
        for (status in listOf(24, 25, 33)) {
            val unknown = ByteBuffer.allocate(56).putInt(status).array()
            assertEquals(VaultFailureCode.STORAGE, (runCatching {
                UnifiedRoundAdoption.consume(unknown, AndroidQrLifetime.Untimed, 10)
            }.exceptionOrNull() as VaultFailure).code)
            assertTrue(unknown.all { it == 0.toByte() })
        }
        val withPayload = ByteBuffer.allocate(56).putInt(26).put(1).array()
        assertEquals(VaultFailureCode.STORAGE, (runCatching {
            UnifiedRoundAdoption.consume(withPayload, AndroidQrLifetime.Untimed, 10)
        }.exceptionOrNull() as VaultFailure).code)
        assertTrue(withPayload.all { it == 0.toByte() })
    }

    @Test fun poolPolicyRefusalsStayTypedAndEraseOnlyCanonicalPackets() {
        for ((status, expected) in mapOf(
            27 to VaultFailureCode.EXTERNAL_SAPLING_RECIPIENT,
            28 to VaultFailureCode.ORCHARD_INFLOW,
            29 to VaultFailureCode.SAPLING_NEW_FUNDS,
            31 to VaultFailureCode.EXPIRY_OUT_OF_RANGE,
            32 to VaultFailureCode.PQ_TRANSPARENT_SIGNING_DISABLED,
        )) {
            assertEquals(expected, unifiedFailure(status))
            val lease = ByteBuffer.allocate(44).putInt(status).array()
            assertEquals(expected,
                (runCatching { consumeUnifiedLease(lease, 10) }.exceptionOrNull() as VaultBeginRejection).code)
            assertTrue(lease.all { it == 0.toByte() })
            val packet = ByteBuffer.allocate(56).putInt(status).array()
            assertEquals(expected,
                (runCatching { UnifiedRoundAdoption.consume(packet, AndroidQrLifetime.Untimed, 10) }
                    .exceptionOrNull() as VaultFailure).code)
            assertTrue(packet.all { it == 0.toByte() })
            val malformed = ByteBuffer.allocate(56).putInt(status).put(1).array()
            assertEquals(VaultFailureCode.STORAGE,
                (runCatching { UnifiedRoundAdoption.consume(malformed, AndroidQrLifetime.Untimed, 10) }
                    .exceptionOrNull() as VaultFailure).code)
            assertTrue(malformed.all { it == 0.toByte() })
        }
    }

    @Test fun exactMethodsRequireNonzeroIdentitiesPositiveIntegerGenerationAndClosedKeys() {
        assertNotNull(UnifiedScanCommand.parse("startUnifiedScan", mapOf("version" to 2, "id" to id, "purpose" to "any")))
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
        assertNull(UnifiedScanCommand.parse("startUnifiedScan", mapOf("version" to 2, "id" to "0".repeat(64), "purpose" to "any")))
    }

    @Test fun startAloneRequiresVersionTwoAndAnExplicitClosedPurpose() {
        val start = mapOf<String, Any?>("version" to 2, "id" to id, "purpose" to "any")
        for ((wire, purpose) in listOf("any" to UnifiedScanPurpose.ANY, "address" to UnifiedScanPurpose.ADDRESS)) {
            assertEquals(purpose, UnifiedScanCommand.parse("startUnifiedScan", start + ("purpose" to wire))?.purpose)
        }
        for (version in listOf<Any?>(null, 1, 3, 2L, 2.0, true, "2")) {
            assertNull(UnifiedScanCommand.parse("startUnifiedScan", start + ("version" to version)))
        }
        for (purpose in listOf<Any?>(null, "", "request", "ADDRESS", true, 1, listOf("address"))) {
            assertNull(UnifiedScanCommand.parse("startUnifiedScan", start + ("purpose" to purpose)))
        }
        assertNull(UnifiedScanCommand.parse("startUnifiedScan", start - "purpose"))
        assertNull(UnifiedScanCommand.parse("startUnifiedScan", start + ("extra" to "not allowed")))
        assertNull(UnifiedScanCommand.parse("startUnifiedScan", mapOf("version" to 1, "id" to id)))
        for (method in UnifiedScanCommand.methods - "startUnifiedScan") {
            assertNull(UnifiedScanCommand.parse(method, command() + ("version" to 2)))
        }
        for (method in listOf("adoptUnifiedScan", "cancelUnifiedScan", "acknowledgeUnifiedScanCancelledHidden")) {
            assertNotNull(UnifiedScanCommand.parse(method, command()))
            assertNull(UnifiedScanCommand.parse(method, command() + ("version" to 2)))
            assertNull(UnifiedScanCommand.parse(method, command() + ("purpose" to "any")))
        }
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

    @Test fun spendAdoptionPreservesTheNeutralLifetimeAndExactReplayProgress() {
        for (packet in listOf(spend(), spend(0, 0, 0))) {
            val complete = ByteBuffer.wrap(packet).int == 0
            UnifiedSpendAdoption.consume(packet, AndroidQrLifetime.Timed(100)).use { parsed ->
                assertEquals(complete, parsed.complete)
                assertEquals(if (complete) 0 else 1, parsed.unique)
                assertEquals(if (complete) 0 else 2, parsed.expected)
                assertEquals(AndroidQrLifetime.Timed(100), parsed.lifetime)
            }
            assertTrue(packet.all { it == 0.toByte() })
        }
        for (packet in listOf(spend(0, 1, 2), spend(4, 0, 0), spend(4, 257, 128), spend(22, 1, 2))) {
            try { UnifiedSpendAdoption.consume(packet, AndroidQrLifetime.Untimed).close(); fail("Malformed packet accepted") }
            catch (_: VaultFailure) { assertTrue(packet.all { it == 0.toByte() }) }
        }
        val unsupported = ByteBuffer.allocate(44).putInt(22).array()
        try { UnifiedSpendAdoption.consume(unsupported, AndroidQrLifetime.Untimed); fail("Unsupported request accepted") }
        catch (failure: VaultFailure) { assertEquals(VaultFailureCode.UNSUPPORTED_REQUEST, failure.code) }
        assertTrue(unsupported.all { it == 0.toByte() })
    }

    @Test fun adoptedFamiliesKeepTheirNativeTransportBounds() {
        UnifiedSpendAdoption.consume(spend(4, 256, 128), AndroidQrLifetime.Untimed).close()
        UnifiedRoundAdoption.consume(
            round(unique = 512, expected = 180),
            AndroidQrLifetime.Untimed,
            0,
        ).close()
        for (packet in listOf(spend(4, 257, 128), spend(4, 256, 129))) {
            try { UnifiedSpendAdoption.consume(packet, AndroidQrLifetime.Untimed).close(); fail("Spend bound widened") }
            catch (_: VaultFailure) { assertTrue(packet.all { it == 0.toByte() }) }
        }
        for (packet in listOf(round(unique = 513, expected = 180), round(unique = 512, expected = 181))) {
            try { UnifiedRoundAdoption.consume(packet, AndroidQrLifetime.Untimed, 0).close(); fail("Round bound widened") }
            catch (_: VaultFailure) { assertTrue(packet.all { it == 0.toByte() }) }
        }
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
