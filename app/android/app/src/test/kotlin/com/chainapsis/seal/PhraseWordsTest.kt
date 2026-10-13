package com.chainapsis.seal

import org.junit.Assert.*
import org.junit.Test

class PhraseWordsTest {
    @Test fun originalDeadlineAndClosedOwnerHideEveryWordAndEraseTheBorrowedPacket() {
        val packet = ByteArray(52).also { it[51] = 102 }
        var now = 100L
        val words = AndroidPhraseWords(packet, { now }, 120_100)
        assertNull(words.wordIndex(-1)); assertNull(words.wordIndex(24))
        assertEquals(0, words.wordIndex(0)); assertEquals(102, words.wordIndex(23))
        now = 120_100
        assertNull(words.wordIndex(0)); assertNull(words.wordIndex(23))
        words.close()
        assertTrue(packet.all { it == 0.toByte() })
        now = 100
        assertNull(words.wordIndex(23))
    }

    @Test fun malformedOrFailurePacketsNeverBecomeAWordSource() {
        for (packet in listOf(ByteArray(0), ByteArray(51), ByteArray(53), ByteArray(52).also { it[4] = 8 }, ByteArray(52).also { it[3] = 5 }, ByteArray(52).also { it[3] = 9; it[51] = 102 })) {
            try { AndroidPhraseWords(packet, { 0L }, 120_000); fail("Invalid native phrase packet accepted") }
            catch (_: VaultFailure) { }
        }
    }
}
