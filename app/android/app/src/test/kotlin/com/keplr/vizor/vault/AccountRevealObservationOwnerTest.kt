package com.keplr.vizor.vault

import java.nio.ByteBuffer
import org.junit.Assert.*
import org.junit.Test

class AccountRevealObservationOwnerTest {
    private val id = "a".repeat(64)
    private fun value(bytes: ByteArray) = mapOf("version" to 1, "id" to id, "display" to bytes)

    private fun consumePreparedAddress(packet: ByteArray): ByteArray =
        consumeNativeProductPacket(packet, 96 * 1024)

    @Test fun largeOriginalDisplayTransfersOnceWithoutNewAuthentication() {
        val engine = Any()
        val owner = AccountRevealObservationOwner(id, engine, { true })
        val source = ByteArray(5000) { 7 }
        owner.completed(value(source))
        source.fill(0)
        assertEquals(VaultFailureCode.CANCELLED, assertThrows(VaultFailure::class.java) { owner.read(Any()) }.code)
        val result = owner.read(engine)

        val transferred = result["display"] as ByteArray
        assertArrayEquals(ByteArray(5000) { 7 }, transferred)
        owner.close()
        assertTrue("Read transferred ownership to the synchronous work reply", transferred.all { it == 7.toByte() })
        assertThrows(VaultFailure::class.java) { owner.read(engine) }
        transferred.fill(0)
    }

    @Test fun preparedAddressExportStatusesAndBoundsEraseEveryPacket() {
        val cases = mapOf(
            1 to VaultFailureCode.INVALID_INPUT, 3 to VaultFailureCode.BINDING_MISMATCH,
            4 to VaultFailureCode.BUSY, 7 to VaultFailureCode.UNAVAILABLE, 8 to VaultFailureCode.SIGNING_FAILED,
            9 to VaultFailureCode.STORAGE, 10 to VaultFailureCode.NATIVE, 11 to VaultFailureCode.NETWORK_MISMATCH,
            14 to VaultFailureCode.UNAVAILABLE, 15 to VaultFailureCode.UNAVAILABLE,
            32 to VaultFailureCode.NATIVE,
        )
        for ((status, code) in cases) {
            val packet = ByteBuffer.allocate(4).putInt(status).array()
            assertEquals(code, assertThrows(VaultFailure::class.java) { consumePreparedAddress(packet) }.code)
            assertTrue(packet.all { it == 0.toByte() })
        }
        assertEquals("vault_network_mismatch", androidVaultChannelCode(VaultFailureCode.NETWORK_MISMATCH))
        assertEquals("vault_binding_mismatch", androidVaultChannelCode(VaultFailureCode.BINDING_MISMATCH))
        val display = syntheticReceiveAddressDisplay()
        val packet = ByteBuffer.allocate(4 + display.size).putInt(0).put(display).array()
        assertArrayEquals(display, consumePreparedAddress(packet))
        assertTrue(packet.all { it == 0.toByte() })
    }

    @Test fun quantumStorageAccountQrStatusesKeepTheSigningRefusalsAndEraseEveryPacket() {
        val cases = mapOf(
            1 to VaultFailureCode.INVALID_INPUT, 3 to VaultFailureCode.BINDING_MISMATCH,
            4 to VaultFailureCode.BUSY, 7 to VaultFailureCode.UNAVAILABLE, 8 to VaultFailureCode.SIGNING_FAILED,
            9 to VaultFailureCode.STORAGE, 10 to VaultFailureCode.NATIVE, 11 to VaultFailureCode.NETWORK_MISMATCH,
            14 to VaultFailureCode.UNAVAILABLE, 15 to VaultFailureCode.UNAVAILABLE,
            32 to VaultFailureCode.NATIVE,
        )
        for ((status, code) in cases) {
            val packet = ByteBuffer.allocate(4).putInt(status).array()
            assertEquals(code, assertThrows(VaultFailure::class.java) { AccountReveal.consumeDisplay(packet, ::pqDisplayFailure) }.code)
            assertTrue(packet.all { it == 0.toByte() })
        }
        val display = syntheticPqAccountQrDisplay()
        val packet = ByteBuffer.allocate(4 + display.size).putInt(0).put(display).array()
        assertArrayEquals(display, AccountReveal.consumeDisplay(packet, ::pqDisplayFailure))
        assertTrue(packet.all { it == 0.toByte() })
    }

    @Test fun quantumStorageAccountQrIsStoredForReadAccountRevealAndEndsOnClose() {
        for (closeFirst in listOf(false, true)) {
            val engine = Any()
            val owner = AccountRevealObservationOwner(id, engine, { true })
            owner.completed(value(syntheticPqAccountQrDisplay()))
            val retained = AccountRevealObservationOwner::class.java.getDeclaredField("display")
                .apply { isAccessible = true }.get(owner) as ByteArray
            if (closeFirst) {
                owner.close()
                assertTrue(retained.all { it == 0.toByte() })
                assertEquals(VaultFailureCode.CANCELLED,
                    assertThrows(VaultFailure::class.java) { owner.read(engine) }.code)
            } else {
                val reply = owner.read(engine)
                assertEquals(setOf("version", "id", "display"), reply.keys)

                assertArrayEquals(syntheticPqAccountQrDisplay(), reply["display"] as ByteArray)
                (reply["display"] as ByteArray).fill(0)
                assertThrows(VaultFailure::class.java) { owner.read(engine) }
                owner.close()
            }
        }
    }

    @Test fun quantumSafeDisplayIsStoredForReadAccountRevealAndEndsOnClose() {
        for (closeFirst in listOf(false, true)) {
            val engine = Any()
            val owner = AccountRevealObservationOwner(id, engine, { true })
            owner.completed(value(syntheticReceiveAddressDisplay()))
            val retained = AccountRevealObservationOwner::class.java.getDeclaredField("display")
                .apply { isAccessible = true }.get(owner) as ByteArray
            if (closeFirst) {
                // Cancel, Lock and privacy revocation all close the owner first.
                owner.close()
                assertTrue(retained.all { it == 0.toByte() })
                assertEquals(VaultFailureCode.CANCELLED,
                    assertThrows(VaultFailure::class.java) { owner.read(engine) }.code)
            } else {
                val reply = owner.read(engine)
                assertEquals(setOf("version", "id", "display"), reply.keys)
                assertEquals(1, reply["version"]); assertEquals(id, reply["id"])

                assertArrayEquals(syntheticReceiveAddressDisplay(), reply["display"] as ByteArray)
                (reply["display"] as ByteArray).fill(0)
                assertThrows(VaultFailure::class.java) { owner.read(engine) }
                owner.close()
            }
        }
    }

    @Test fun concealAndOwnerReplacementEraseUnconsumedBytes() {
        for (replace in listOf(false, true)) {
            var current = true
            val engine = Any()
            val owner = AccountRevealObservationOwner(id, engine, { current })
            owner.completed(value(ByteArray(5000) { 8 }))
            val retained = AccountRevealObservationOwner::class.java.getDeclaredField("display")
                .apply { isAccessible = true }.get(owner) as ByteArray
            if (replace) current = false else owner.close()
            assertThrows(VaultFailure::class.java) { owner.read(engine) }
            assertTrue(retained.all { it == 0.toByte() })
            assertThrows(VaultFailure::class.java) { owner.completed(value(ByteArray(5000))) }
        }
    }
}
