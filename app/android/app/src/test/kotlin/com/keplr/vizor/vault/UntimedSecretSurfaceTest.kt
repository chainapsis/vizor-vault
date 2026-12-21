package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

/** Public synthetic JVM data only; native Rust lifetime semantics are a separate gate. */
class UntimedSecretSurfaceTest {


    @Test fun successfulPhrasePacketRemainsReadableUntilExplicitClose() {
        var now = 10L
        val packet = ByteArray(52).also { it[51] = 102 }
        val words = AndroidPhraseWords(packet)
        now += 901_000
        assertEquals(102, words.wordIndex(23))
        words.close()
        assertTrue(packet.all { it == 0.toByte() })
        assertNull(words.wordIndex(23))
    }
}
