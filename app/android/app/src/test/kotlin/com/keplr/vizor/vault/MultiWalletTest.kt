package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test
import java.nio.ByteBuffer

class MultiWalletTest {
    private fun expect(code: VaultFailureCode, action: () -> Unit) {
        try {
            action()
            fail("expected bounded failure")
        } catch (error: VaultFailure) {
            assertEquals(code, error.code)
        }
    }

    @Test
    fun rootEnvelopeCannotBeConfusedWithSeedEnvelope() {
        val envelope =
            WalletRootEnvelope(AndroidVaultProfile.TEE, ByteArray(12) { 1 }, ByteArray(80) { 2 })
        val bytes = envelope.encode()

        val parsed = WalletRootEnvelope.parse(bytes)
        assertEquals(103, bytes.size)
        assertArrayEquals(envelope.ciphertext, parsed.ciphertext)
        expect(VaultFailureCode.CUSTODY_CORRUPT) { WalletRootEnvelope.parse(ByteArray(80)) }
        parsed.close()
        envelope.close()
        assertTrue(envelope.ciphertext.all { it == 0.toByte() })
    }

    @Test
    fun packetParsesOnlyBoundedNativeFieldsAndErasesOwnedBytes() {
        val bytes =
            ByteBuffer.allocate(60 + 2).putInt(0).putInt(4).putLong(60000).put(ByteArray(32))
                .putInt(0).putInt(0).putInt(2).put(byteArrayOf(1, 2)).array()
        val reply = WalletNative.decode(bytes)
        assertEquals(4, reply.outcome)
        assertEquals(
            60000L,
            reply.waitMs
        )
        reply.close()
        assertArrayEquals(byteArrayOf(0, 0), reply.extra)
        val corruptPacket =
            ByteBuffer.allocate(60).putInt(0).putInt(9).putLong(0).put(ByteArray(32))
                .putInt(0).putInt(0).putInt(0).array()
        WalletNative.decode(corruptPacket).use { decoded ->
            assertEquals(9, decoded.outcome)
            assertEquals(VaultFailureCode.CUSTODY_CORRUPT, walletRefusal(decoded).code)
        }
        assertEquals(VaultFailureCode.STORAGE, walletRefusal(5, 0).code)
        val outOfRangePacket =
            ByteBuffer.allocate(60).putInt(0).putInt(10).putLong(0).put(ByteArray(32))
                .putInt(0).putInt(0).putInt(0).array()
        expect(VaultFailureCode.NATIVE) { WalletNative.decode(outOfRangePacket) }
        expect(VaultFailureCode.NATIVE) { WalletNative.decode(bytes + byteArrayOf(0)) }
        expect(VaultFailureCode.NATIVE) { WalletNative.decode(ByteArray(12)) }
    }

    @Test
    fun hiddenPresentationNeverReadsBaseSlotAndUnavailableIsNotDefault() {
        val selected = WalletPresentation(
            "Public fixture", 0, 1, "2026-11",
            byteArrayOf(1, 2, 3, 4, 5, 6, 7, 8),
        )
        var reads = 0
        val read = {
            reads++
            selected
        }
        assertSame(
            selected,
            WalletPresentation.readForContext(AndroidPassphraseContextKind.BASE, read)
        )
        assertNull(WalletPresentation.readForContext(AndroidPassphraseContextKind.PASSPHRASE, read))
        expect(VaultFailureCode.UNAVAILABLE) {
            WalletPresentation.readForContext(
                AndroidPassphraseContextKind.UNAVAILABLE,
                read
            )
        }
        assertEquals(1, reads)
    }

    @Test
    fun presentationContainsNoEntropyAndRequiresALiveSession() {
        val bytes = ByteArray(149)
        bytes[1] = 4
        "Test".encodeToByteArray()
            .copyInto(bytes, 2)
        bytes[130] = 3
        bytes[131] = 1
        bytes[132] = 2
        bytes[133] = 1
        "2023-03".encodeToByteArray().copyInto(bytes, 134)
        byteArrayOf(8, 7, 6, 5, 4, 3, 2, 1).copyInto(bytes, 141)
        val info = WalletPresentation.decode(bytes)
        assertEquals(
            "Test",
            info.name
        )
        assertEquals("03", info.avatarId)
        assertEquals("2023-03", info.month)
        assertEquals("0807060504030201", info.session)
        expect(VaultFailureCode.CORRUPT) { WalletPresentation.decode(bytes.copyOf(154)) }
        bytes.fill(0, 141, 149)
        expect(VaultFailureCode.CORRUPT) { WalletPresentation.decode(bytes) }
    }
}
