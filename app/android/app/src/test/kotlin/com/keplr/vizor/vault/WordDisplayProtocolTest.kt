package com.keplr.vizor.vault

import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer
import org.junit.Assert.*
import org.junit.Test

class WordDisplayProtocolTest {
    private val phrase = WordDisplayRequest("1".repeat(64))
    private val setup = WordDisplayRequest("2".repeat(64), Long.MAX_VALUE, 129)
    private val codec = StandardMethodCodec.INSTANCE
    private fun decoded(reply: WordDisplayReply): Map<*, *> {
        val packet = WordDisplayPacket.encode(reply)
        return try {
            assertTrue(packet.isDirect)
            assertTrue(packet.position() <= 4096)
            codec.decodeEnvelope(packet.duplicate().apply { flip() }) as Map<*, *>
        } finally {
            WordDisplayPacket.wipe(packet)
            assertTrue((0 until packet.capacity()).all { packet.get(it) == 0.toByte() })
        }
    }

    @Test fun internalErrorsNeverBecomeQuizFeedbackOrPermissionSuccess() {
        val failed = LifecycleResult(status = VaultStatusCode.INTERNAL, reply = SetupOutcome.CHOICE_CORRECT)
        assertEquals(WordDisplayFailure.CLEANUP_UNCERTAIN, failed.setupDisplayFailure(WordDisplayFailure.STALE_READ))
        val gate = AndroidVaultStorageGate()
        assertTrue(!cameraStatusOK(failed.status, gate))
        assertTrue(gate.hasCleanupFault)
        assertEquals(LifecycleReply.PERMISSION_UNAVAILABLE,
            cameraPermissionReply(LifecycleResult(status = VaultStatusCode.INVALID_INPUT, reply = 3)))
    }

    @Test fun exactMethodsTypesFieldsAndPositiveInt64CorrelationsOnly() {
        for (request in listOf(phrase, setup)) for (action in listOf("awaitTerminal", "consume")) {
            val method = "wordDisplay.${if (request.setup) "setup" else "phrase"}.$action"
            assertEquals(request, WordDisplayRequest.parse(method, request.fields()))
            for (bad in listOf(request.fields() + ("version" to 1L), request.fields() + ("version" to true),
                request.fields() + ("id" to "A".repeat(64)), request.fields() + ("extra" to 1),
                request.fields() - "id")) assertNull(WordDisplayRequest.parse(method, bad))
            if (request.setup) for (bad in listOf(0, -1, 1.0, true, "1")) {
                assertNull(WordDisplayRequest.parse(method, request.fields() + ("revision" to bad)))
                assertNull(WordDisplayRequest.parse(method, request.fields() + ("generation" to bad)))
            }
        }
        assertNull(WordDisplayRequest.parse("wordDisplay.phrase.replay", phrase.fields()))
        assertNull(WordDisplayRequest.parse("wordDisplay.phrase.consume", setup.fields()))
        assertNull(WordDisplayRequest.parse("wordDisplay.setup.consume", phrase.fields()))
    }

    @Test fun everyClosedFailureAndTerminalMatchesTheShippingCodecWithoutWordFields() {
        for (request in listOf(phrase, setup)) {
            WordDisplayFailure.entries.forEach { failure ->
                assertEquals(request.fields() + mapOf("status" to "failed", "code" to failure.wire),
                    decoded(WordDisplayReply.Failed(request, failure)))
            }
            WordDisplayEnd.entries.filter { request.setup || it !in setOf(WordDisplayEnd.CONTINUED, WordDisplayEnd.SUSPENDED) }.forEach { reason ->
                for (uncertain in listOf(false, true)) assertEquals(request.fields() + mapOf(
                    "status" to "ended", "reason" to reason.wire, "cleanup" to if (uncertain) "uncertain" else "settled"),
                    decoded(WordDisplayReply.Ended(request, reason, uncertain)))
            }
        }
        assertTrue(runCatching { WordDisplayReply.Ended(phrase, WordDisplayEnd.CONTINUED, false) }.isFailure)
    }

    @Test fun individualDictionaryBytesFitTheEnvelopeAndTheFullOwnedAllocationIsWiped() {
        // Deliberately public, non-wallet dictionary fixture; never a real phrase.
        for (request in listOf(phrase, setup)) {
            val reply = WordDisplayReply.Words(request, listOf("abcdefgh"), { 0 }, {})
            val value = decoded(reply)
            assertEquals(request.fields().keys + setOf("status", "words"), value.keys)
            assertEquals("words", value["status"])
            assertEquals(List(24) { "abcdefgh" }, value["words"])
        }
    }

    @Test fun invalidIndicesAndNonAsciiDictionaryNeverProduceAnEnvelope() {
        for (reply in listOf(
            WordDisplayReply.Words(phrase, listOf("public"), { if (it == 23) 1 else 0 }, {}),
            WordDisplayReply.Words(phrase, listOf("public"), { null }, {}),
            WordDisplayReply.Words(phrase, listOf("Public"), { 0 }, {}),
            WordDisplayReply.Words(phrase, listOf("toooolong"), { 0 }, {})))
            assertTrue(runCatching { WordDisplayPacket.encode(reply) }.isFailure)
    }

    @Test fun aPartialEncodingFailureWipesTheFullOwnedAllocationIncludingItsUnwrittenTail() {
        val packet = ByteBuffer.allocateDirect(4096).apply { repeat(capacity()) { put(it, 9) } }
        val reply = WordDisplayReply.Words(phrase, listOf("public", "INVALID"), { if (it == 17) 1 else 0 }, {})
        val encode = WordDisplayPacket::class.java.getDeclaredMethod("encode", WordDisplayReply::class.java,
            ByteBuffer::class.java).apply { isAccessible = true }
        assertTrue(runCatching { encode.invoke(WordDisplayPacket, reply, packet) }.isFailure)
        assertTrue((0 until packet.capacity()).all { packet.get(it) == 0.toByte() })
    }

    @Test fun quizAndWordReleaseUseOnlyTheClosedTupleAndSlotShapes() {
        val round = setup.copy(round = 1)
        assertEquals(setup, WordDisplayRequest.parse("wordDisplay.setup.advance", setup.fields()))
        assertEquals(round, WordDisplayRequest.parse("wordDisplay.setup.advance", round.fields()))
        assertEquals(round.copy(slot = 5), WordDisplayRequest.parse("quizDisplay.setup.choose", round.fields() + ("slot" to 5)))
        for (slot in listOf(0, 6, true, 1.0, "1")) {
            val malformed = round.fields() + ("slot" to slot)
            assertNull(WordDisplayRequest.parse("quizDisplay.setup.choose", malformed))
            assertEquals(round, WordDisplayRequest.failureIdentity("quizDisplay.setup.choose", malformed))
        }
        for (bad in listOf(round.fields() + ("extra" to 1), round.fields() + ("round" to 25),
            round.fields() + ("round" to 0), round.fields() + ("round" to 1.0)))
            assertNull(WordDisplayRequest.parse("wordDisplay.setup.advance", bad))
        assertNull(WordDisplayRequest.parse("wordDisplay.setup.consume", round.fields()))
        assertNull(WordDisplayRequest.parse("quizDisplay.setup.consume", round.fields()))
        assertNull(WordDisplayRequest.parse("wordDisplay.setup.advance", round.fields() + ("slot" to 1)))
    }

    @Test fun quizPacketsMatchTheSharedFixtureAndNeverReturnIndicesOrTheSelectedSlot() {
        val round = setup.copy(round = 1)
        val dictionary = listOf("fixture", "sample", "canary", "public", "marker")
        val fields = decoded(WordDisplayReply.Words(round, dictionary, { it }, {}, 3))
        assertEquals(round.fields() + mapOf("phase" to "quizReady", "triesLeft" to 3,
            "status" to "choices", "choices" to dictionary), fields)
        for (correct in listOf(true, false)) {
            val tries = if (correct) 3 else 0
            assertEquals(round.fields() + mapOf("status" to "answered", "feedback" to if (correct) "correct" else "wrong",
                "triesLeft" to tries), decoded(WordDisplayReply.Answered(round, correct, tries)))
        }
        assertEquals(setup.fields() + mapOf("status" to "retired", "cleanup" to "settled"),
            decoded(WordDisplayReply.Retired(setup, false)))
        assertEquals(setup.fields() + mapOf("phase" to "backupConfirmed", "status" to "advanced", "cleanup" to "settled"),
            decoded(WordDisplayReply.Advanced(round.copy(slot = 1).finishedQuiz(129), SetupBackupPhase.CONFIRMED)))
        assertTrue(runCatching { WordDisplayPacket.encode(WordDisplayReply.Answered(round, false, 3)) }.isFailure)
        assertTrue(runCatching { WordDisplayPacket.encode(WordDisplayReply.Words(round, dictionary, { 0 }, {}, 3)) }.isFailure)
        assertTrue(runCatching { WordDisplayPacket.encode(WordDisplayReply.Words(round, dictionary, { it }, {}, 0)) }.isFailure)
    }
}
