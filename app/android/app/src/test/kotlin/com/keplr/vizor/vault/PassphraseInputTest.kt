package com.keplr.vizor.vault

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class PassphraseInputTest {
    @Test fun `warning detects every unicode space separator without changing input`() {
        val separators = listOf('\u0020', '\u00a0', '\u1680', '\u2000', '\u2001', '\u2002',
            '\u2003', '\u2004', '\u2005', '\u2006', '\u2007', '\u2008', '\u2009', '\u200a',
            '\u202f', '\u205f', '\u3000')
        for (space in separators) {
            for (value in listOf("${space}alpha", "alpha$space", "a${space}${space}b", "$space")) {
                val editable = StringBuilder(value)
                assertTrue(hasPassphraseSpaceWarning(editable))
                assertEquals(value, editable.toString())
            }
            assertEquals(false, hasPassphraseSpaceWarning("a${space}b"))
        }
        assertTrue(hasPassphraseSpaceWarning("a\u00a0\u3000b"))
        for (value in listOf("", "alpha", "alpha beta", "\talpha\t", "a\nb", "🔐 alpha")) {
            assertEquals(false, hasPassphraseSpaceWarning(value))
        }
    }

    @Test fun `unicode input is encoded exactly into a direct buffer and caller characters are wiped`() {
        val chars = charArrayOf(' ', 'C', 'a', 'f', '\u00e9', ' ', '\ud83d', '\udd10')
        val expected = " Café 🔐".encodeToByteArray()

        val input = DirectPassphraseInput.encodeOwned(chars)
        val actual = ByteArray(input.length).also { input.buffer.duplicate().get(it) }

        assertTrue(input.buffer.isDirect)
        assertArrayEquals(expected, actual)
        assertTrue(chars.all { it == '\u0000' })
        input.close()
        val erased = ByteArray(input.buffer.capacity()).also {
            input.buffer.duplicate().apply { clear() }.get(it)
        }
        assertTrue(erased.all { it == 0.toByte() })
    }

    @Test fun `space-only input remains a nonempty exact passphrase`() {
        val input = DirectPassphraseInput.encodeOwned(charArrayOf(' '))
        try {
            assertEquals(1, input.length)
            assertEquals(' '.code.toByte(), input.buffer.get(0))
        } finally { input.close() }
    }

    @Test fun `malformed surrogate is rejected without replacement encoding`() {
        val chars = charArrayOf('\ud800')
        val failure = runCatching { DirectPassphraseInput.encodeOwned(chars) }.exceptionOrNull()

        assertEquals(AndroidPassphraseInputFailure.INVALID_INPUT,
            (failure as AndroidPassphraseInputException).reason)
        assertTrue(chars.all { it == '\u0000' })
    }

    @Test fun `platform allocation ceiling rejects without truncating`() {
        val chars = CharArray(1025) { 'a' }
        val failure = runCatching { DirectPassphraseInput.encodeOwned(chars) }.exceptionOrNull()

        assertEquals(AndroidPassphraseInputFailure.RESOURCE_LIMIT,
            (failure as AndroidPassphraseInputException).reason)
        assertTrue(chars.all { it == '\u0000' })
    }
}
