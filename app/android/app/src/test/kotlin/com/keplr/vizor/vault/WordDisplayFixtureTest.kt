package com.keplr.vizor.vault

import io.flutter.plugin.common.StandardMethodCodec
import java.io.File
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Shared Dart interoperability vectors use a repeated public, non-mnemonic canary. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class WordDisplayFixtureTest {
    private val fixture = JSONObject(File("../../../fixtures/app/word_display_v1.json").readText())
    private fun strings(value: JSONArray) = (0 until value.length()).map(value::getString)

    @Test fun nativeClosedUnionsAndRequestsMatchThePinnedDartFixture() {
        assertEquals("vault.word-display.v1", fixture.getString("schema"))
        assertTrue(fixture.getBoolean("syntheticOnly"))
        assertEquals(strings(fixture.getJSONArray("failures")), WordDisplayFailure.entries.map { it.wire })
        assertEquals(strings(fixture.getJSONArray("terminalReasons")), WordDisplayEnd.entries.map { it.wire })
        assertFalse(fixture.has("phrase"))
        for (kind in listOf("setup")) {
            val source = fixture.getJSONObject(kind)
            val fields = source.keys().asSequence().associateWith { source.get(it) }
            for (action in listOf("awaitTerminal", "consume")) {
                val request = checkNotNull(WordDisplayRequest.parse("wordDisplay.$kind.$action", fields))
                assertEquals(source.getString("id"), request.id)
                assertEquals(kind == "setup", request.setup)
                if (request.setup) {
                    assertEquals(source.getLong("generation"), request.generation)
                    assertEquals(source.getLong("revision"), request.revision)
                }
            }
        }
    }

    @Test fun manualNativeWordsEnvelopeMatchesTheDartIndividualWordCanary() {
        val expected = strings(fixture.getJSONArray("words"))
        assertEquals(24, expected.size)
        assertEquals(setOf("fixture"), expected.toSet())
        val source = fixture.getJSONObject("setup")
        val request = WordDisplayRequest(source.getString("id"), source.getLong("generation"), source.getLong("revision"))
        val packet = WordDisplayPacket.encode(WordDisplayReply.Words(request, listOf("fixture"), { 0 }, {}))
        try {
            val value = StandardMethodCodec.INSTANCE.decodeEnvelope(packet.duplicate().apply { flip() }) as Map<*, *>
            assertEquals(request.fields() + mapOf("status" to "words", "words" to expected), value)
        } finally { WordDisplayPacket.wipe(packet) }
        assertTrue((0 until packet.capacity()).all { packet.get(it) == 0.toByte() })
    }
}
