package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

/** Public synthetic JVM data only; native Rust lifetime semantics are a separate gate. */
class UntimedSecretSurfaceTest {
    @Test fun recoveryRevealRemainsEditablePastTheOldInputBudget() {
        var now = 10L
        val native = SyntheticRecoveryNative()
        val session = AndroidRecoverySession(native, { now }, AndroidRecoverySession.Mode.CREATE)
        now += 901_000
        assertEquals(0, session.wordIndex(23))
        session.beginConfirmation()
        assertEquals(1, session.confirmationPosition())
        session.showWordsAgain()
        assertEquals(1, native.creates)
        session.close()
        assertEquals(1, native.aborts)
    }

    @Test fun diceInputSurvivesTheOldNineHundredSecondBudget() {
        var now = 10L
        val native = SyntheticRecoveryNative()
        val session = AndroidRecoverySession(native, { now }, AndroidRecoverySession.Mode.CREATE_DICE)
        now += 901_000
        session.finishDiceBasePreview()
        session.appendDice(3)
        assertEquals(1, native.diceAppendCalls)
        session.close()
        assertEquals(1, native.aborts)
    }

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
