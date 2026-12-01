package com.keplr.vizor.vault

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class WalletPasswordOverlayTest {
    @Test fun liveConfirmationReadsCharactersWithoutCreatingPasswordStrings() {
        class SecretText(private val characters: CharArray) : CharSequence {
            override val length get() = characters.size
            override fun get(index: Int) = characters[index]
            override fun subSequence(startIndex: Int, endIndex: Int): CharSequence =
                error("Password comparison must not copy a subsequence")
            override fun toString(): String = error("Password comparison must not create a String")
        }

        val first = charArrayOf('A', 'b', '1', '!')
        val same = first.copyOf()
        val different = charArrayOf('A', 'b', '1', '?')
        val shorter = charArrayOf('A', 'b', '1')
        try {
            assertTrue(passwordTextMatches(SecretText(first), SecretText(same)))
            assertFalse(passwordTextMatches(SecretText(first), SecretText(different)))
            assertFalse(passwordTextMatches(SecretText(first), SecretText(shorter)))
        } finally {
            first.fill('\u0000'); same.fill('\u0000'); different.fill('\u0000'); shorter.fill('\u0000')
        }
    }
}
