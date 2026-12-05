package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

class PhraseWordsTest {
    @Test fun onlyClosedOwnerHidesWordsAndErasesTheBorrowedPacket() {
        val packet = ByteArray(52).also { it[51] = 102 }
        val words = AndroidPhraseWords(packet)
        assertNull(words.wordIndex(-1)); assertNull(words.wordIndex(24))
        assertEquals(0, words.wordIndex(0)); assertEquals(102, words.wordIndex(23))
        assertEquals(0, words.wordIndex(0)); assertEquals(102, words.wordIndex(23))
        words.close()
        assertTrue(packet.all { it == 0.toByte() })
        assertNull(words.wordIndex(23))
    }

    @Test fun malformedOrFailurePacketsNeverBecomeAWordSource() {
        for (packet in listOf(ByteArray(0), ByteArray(51), ByteArray(53), ByteArray(52).also { it[4] = 8 }, ByteArray(52).also { it[3] = 5 }, ByteArray(52).also { it[3] = 9; it[51] = 102 })) {
            try { AndroidPhraseWords(packet); fail("Invalid native phrase packet accepted") }
            catch (_: VaultFailure) { }
        }
    }
}
