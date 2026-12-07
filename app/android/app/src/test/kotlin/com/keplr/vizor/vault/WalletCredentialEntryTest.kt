package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

class WalletCredentialEntryTest {
    @Test fun passwordLengthAndVisibleAsciiAreTheOnlyFormatRequirements() {
        for (text in listOf("abcdefgh", "12345678", "!".repeat(64))) {
            val bytes = text.encodeToByteArray()
            assertEquals(WalletCredentialMethod.PASSWORD, walletCredentialMethod(bytes))
            val entry = WalletCredentialEntry(WalletPasscodePurpose.SET, WalletCredentialMethod.PASSWORD)
            val result = entry.consume(bytes, text.encodeToByteArray()) as WalletCredentialEntry.Input.Submit
            result.credential.fill(0)
            entry.close()
        }
        for (text in listOf("abcdefg", "a".repeat(65), "has space", "nonasciié", "\u007f".repeat(8))) {
            val bytes = text.encodeToByteArray()
            assertNull(walletCredentialMethod(bytes))
            bytes.fill(0)
        }
    }

    private fun pin() = byteArrayOf(49, 50, 51, 52, 53, 54)
    private fun password() = "Public-fixture1!".encodeToByteArray()
    private fun firstBuffer(entry: WalletCredentialEntry): ByteArray =
        WalletCredentialEntry::class.java.getDeclaredField("firstPin").let {
            it.isAccessible = true
            it.get(entry) as ByteArray
        }

    @Test fun setPinKeepsOnlyNativeCandidateAndTransfersOneCompleteSubmission() {
        val entry = WalletCredentialEntry(WalletPasscodePurpose.SET, WalletCredentialMethod.PIN)
        val first = pin()
        assertSame(WalletCredentialEntry.Input.ConfirmPin, entry.consume(first, null))
        assertTrue(first.all { it == 0.toByte() })
        val retained = firstBuffer(entry)
        assertArrayEquals(pin(), retained)
        val confirm = pin()
        val submitted = entry.consume(confirm, null) as WalletCredentialEntry.Input.Submit
        assertTrue(confirm.all { it == 0.toByte() })
        assertTrue(retained.all { it == 0.toByte() })
        assertFalse(entry.confirmingPin)
        assertTrue(entry.isPending)
        entry.close()
        // Revocation cannot erase the allocation still borrowed by the worker.
        assertArrayEquals(pin(), submitted.credential)
        submitted.credential.fill(0)
    }

    @Test fun confirmationMismatchAndBackEraseTheExactRetainedCandidate() {
        val entry = WalletCredentialEntry(WalletPasscodePurpose.SET, WalletCredentialMethod.PIN)
        entry.consume(pin(), null)
        var retained = firstBuffer(entry)
        val wrong = byteArrayOf(48, 48, 48, 48, 48, 48)
        assertSame(WalletCredentialEntry.Input.ConfirmationMismatch, entry.consume(wrong, null))
        assertTrue(retained.all { it == 0.toByte() })
        assertTrue(wrong.all { it == 0.toByte() })
        entry.consume(pin(), null)
        retained = firstBuffer(entry)
        assertTrue(entry.backToSet())
        assertTrue(retained.all { it == 0.toByte() })
        assertFalse(entry.backToSet())
        entry.close()
    }

    @Test fun passwordSetChecksTwoSeparatelyBoundedInputsNatively() {
        val entry = WalletCredentialEntry(WalletPasscodePurpose.SET, WalletCredentialMethod.PASSWORD)
        val primary = password()
        val confirmation = password()
        val submitted = entry.consume(primary, confirmation) as WalletCredentialEntry.Input.Submit
        assertTrue(primary.all { it == 0.toByte() })
        assertTrue(confirmation.all { it == 0.toByte() })
        assertArrayEquals(password(), submitted.credential)
        submitted.credential.fill(0)
        entry.settled(false)
        val wrong = "Different-public2!".encodeToByteArray()
        assertSame(WalletCredentialEntry.Input.ConfirmationMismatch, entry.consume(password(), wrong))
        assertTrue(wrong.all { it == 0.toByte() })
        val tooLong = ByteArray(65) { 49 }
        assertSame(WalletCredentialEntry.Input.Invalid, entry.consume(password(), tooLong))
        assertTrue(tooLong.all { it == 0.toByte() })
        entry.close()
    }

    @Test fun currentCredentialAdvancesOnlyAfterItsNativeAcceptedResult() {
        val entry = WalletCredentialEntry(WalletPasscodePurpose.OLD_PASSCODE, WalletCredentialMethod.PIN)
        assertFalse(entry.settled(true))
        var submitted = entry.consume(pin(), null) as WalletCredentialEntry.Input.Submit
        assertFalse(entry.backToSet())
        assertFalse(entry.switchTo(WalletCredentialMethod.PASSWORD))
        assertFalse(entry.settled(false))
        submitted.credential.fill(0)
        assertEquals(WalletPasscodePurpose.OLD_PASSCODE, entry.purpose)
        submitted = entry.consume(pin(), null) as WalletCredentialEntry.Input.Submit
        assertTrue(entry.settled(true))
        submitted.credential.fill(0)
        assertEquals(WalletPasscodePurpose.SET, entry.purpose)
        assertFalse(entry.settled(true))
        assertSame(WalletCredentialEntry.Input.ConfirmPin, entry.consume(pin(), null))
        val retained = firstBuffer(entry)
        entry.close()
        assertTrue(retained.all { it == 0.toByte() })
    }

    @Test fun pendingOrRetiredInputCannotSubmitAgainAndEveryInputIsWiped() {
        val entry = WalletCredentialEntry(WalletPasscodePurpose.UNLOCK, WalletCredentialMethod.PIN)
        assertTrue(entry.switchTo(WalletCredentialMethod.PASSWORD))
        assertTrue(entry.switchTo(WalletCredentialMethod.PIN))
        val submitted = entry.consume(pin(), null) as WalletCredentialEntry.Input.Submit
        val repeated = pin()
        assertSame(WalletCredentialEntry.Input.Unavailable, entry.consume(repeated, null))
        assertTrue(repeated.all { it == 0.toByte() })
        assertFalse(entry.switchTo(WalletCredentialMethod.PASSWORD))
        entry.close()
        val late = password()
        val lateConfirm = password()
        assertSame(WalletCredentialEntry.Input.Unavailable, entry.consume(late, lateConfirm))
        assertTrue(late.all { it == 0.toByte() } && lateConfirm.all { it == 0.toByte() })
        assertFalse(entry.settled(true))
        submitted.credential.fill(0)
    }
}
