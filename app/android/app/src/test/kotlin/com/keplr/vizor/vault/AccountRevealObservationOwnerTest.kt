package com.keplr.vizor.vault

import java.nio.ByteBuffer
import org.junit.Assert.*
import org.junit.Test

class AccountRevealObservationOwnerTest {
    private val id = "a".repeat(64)
    private fun value(bytes: ByteArray) = mapOf("version" to 1, "id" to id, "display" to bytes,
        "lifetime" to mapOf("kind" to "timed", "remainingMs" to 100))

    @Test fun largeOriginalDisplayTransfersOnceWithoutNewAuthenticationOrLifetime() {
        var now = 10L
        val engine = Any()
        val owner = AccountRevealObservationOwner(id, engine, { true }, { now })
        val source = ByteArray(5000) { 7 }
        owner.completed(value(source), AndroidQrLifetime.Timed(110))
        source.fill(0)
        assertEquals(VaultFailureCode.CANCELLED, assertThrows(VaultFailure::class.java) { owner.read(Any()) }.code)
        now = 60
        val result = owner.read(engine)
        assertEquals(mapOf("kind" to "timed", "remainingMs" to 50), result["lifetime"])
        val transferred = result["display"] as ByteArray
        assertArrayEquals(ByteArray(5000) { 7 }, transferred)
        owner.close()
        assertTrue("Read transferred ownership to the synchronous work reply", transferred.all { it == 7.toByte() })
        assertThrows(VaultFailure::class.java) { owner.read(engine) }
        transferred.fill(0)
    }

    @Test fun quantumSafeAddressStatusesKeepTheSigningRefusalsAndEraseEveryPacket() {
        val cases = mapOf(
            1 to VaultFailureCode.INVALID_INPUT, 3 to VaultFailureCode.BINDING_MISMATCH,
            4 to VaultFailureCode.BUSY, 7 to VaultFailureCode.UNAVAILABLE, 8 to VaultFailureCode.SIGNING_FAILED,
            9 to VaultFailureCode.STORAGE, 10 to VaultFailureCode.NATIVE, 11 to VaultFailureCode.NETWORK_MISMATCH,
            14 to VaultFailureCode.UNAVAILABLE, 15 to VaultFailureCode.UNAVAILABLE,
            32 to VaultFailureCode.PQ_TRANSPARENT_SIGNING_DISABLED,
        )
        for ((status, code) in cases) {
            val packet = ByteBuffer.allocate(4).putInt(status).array()
            assertEquals(code, assertThrows(VaultFailure::class.java) { AccountReveal.consumePqReceiveAddress(packet) }.code)
            assertTrue(packet.all { it == 0.toByte() })
        }
        assertEquals("pq_transparent_signing_disabled",
            androidVaultChannelCode(VaultFailureCode.PQ_TRANSPARENT_SIGNING_DISABLED))
        assertEquals("vault_network_mismatch", androidVaultChannelCode(VaultFailureCode.NETWORK_MISMATCH))
        assertEquals("vault_binding_mismatch", androidVaultChannelCode(VaultFailureCode.BINDING_MISMATCH))
        // A refusal carries no body; success needs one of this exact kind.
        val other = "{\"ok\":true,\"kind\":\"receiveAddress\",}".encodeToByteArray()
        for (packet in listOf(ByteBuffer.allocate(5).putInt(32).array(), ByteArray(4), ByteArray(3),
            ByteBuffer.allocate(4 + other.size).putInt(0).put(other).array())) {
            assertEquals(VaultFailureCode.NATIVE,
                assertThrows(VaultFailure::class.java) { AccountReveal.consumePqReceiveAddress(packet) }.code)
            assertTrue(packet.all { it == 0.toByte() })
        }
        val display = syntheticPqAddressDisplay()
        val packet = ByteBuffer.allocate(4 + display.size).putInt(0).put(display).array()
        assertArrayEquals(display, AccountReveal.consumePqReceiveAddress(packet))
        assertTrue(packet.all { it == 0.toByte() })
    }

    @Test fun quantumStorageAccountQrStatusesKeepTheSigningRefusalsAndEraseEveryPacket() {
        val cases = mapOf(
            1 to VaultFailureCode.INVALID_INPUT, 3 to VaultFailureCode.BINDING_MISMATCH,
            4 to VaultFailureCode.BUSY, 7 to VaultFailureCode.UNAVAILABLE, 8 to VaultFailureCode.SIGNING_FAILED,
            9 to VaultFailureCode.STORAGE, 10 to VaultFailureCode.NATIVE, 11 to VaultFailureCode.NETWORK_MISMATCH,
            14 to VaultFailureCode.UNAVAILABLE, 15 to VaultFailureCode.UNAVAILABLE,
            32 to VaultFailureCode.PQ_TRANSPARENT_SIGNING_DISABLED,
        )
        for ((status, code) in cases) {
            val packet = ByteBuffer.allocate(4).putInt(status).array()
            assertEquals(code, assertThrows(VaultFailure::class.java) { AccountReveal.consumePqAccountQr(packet) }.code)
            assertTrue(packet.all { it == 0.toByte() })
        }
        // A refusal carries no body. Successful packets keep the generic display envelope.
        for (packet in listOf(ByteBuffer.allocate(5).putInt(32).array(), ByteArray(4), ByteArray(3),
            ByteArray(4) + syntheticPqAddressDisplay())) {
            assertEquals(VaultFailureCode.NATIVE,
                assertThrows(VaultFailure::class.java) { AccountReveal.consumePqAccountQr(packet) }.code)
            assertTrue(packet.all { it == 0.toByte() })
        }
        // Nor is it ever taken as the Quantum-Safe address.
        val accountPacket = ByteBuffer.allocate(4).putInt(0).array() + syntheticPqAccountQrDisplay()
        assertEquals(VaultFailureCode.NATIVE,
            assertThrows(VaultFailure::class.java) { AccountReveal.consumePqReceiveAddress(accountPacket) }.code)
        val display = syntheticPqAccountQrDisplay()
        val packet = ByteBuffer.allocate(4 + display.size).putInt(0).put(display).array()
        assertArrayEquals(display, AccountReveal.consumePqAccountQr(packet))
        assertTrue(packet.all { it == 0.toByte() })
    }

    @Test fun pqDisplaysPreserveFieldOrderAndEnforceTheByteLimitBeforeDelivery() {
        val account = """{"ok":true,"kind":"account","quantumStorage":true,"frames":[]}"""
        val address = """{"ok":true,"kind":"pqReceiveAddress","address":"synthetic"}"""
        for ((json, consume) in listOf(account to AccountReveal::consumePqAccountQr,
            address to AccountReveal::consumePqReceiveAddress)) {
            fun display(size: Int) = (json.dropLast(1).padEnd(size - 1) + "}").encodeToByteArray()
            val oversized = ByteArray(4) + display(96 * 1024 + 1)
            assertEquals(VaultFailureCode.NATIVE, assertThrows(VaultFailure::class.java) {
                consume(oversized)
            }.code)
            assertTrue(oversized.all { it == 0.toByte() })
            val bounded = display(96 * 1024)
            val packet = ByteArray(4) + bounded
            assertArrayEquals(bounded, consume(packet))
            assertTrue(packet.all { it == 0.toByte() })
        }
    }

    @Test fun quantumStorageAccountQrIsStoredForReadAccountRevealAndEndsOnClose() {
        for (closeFirst in listOf(false, true)) {
            val engine = Any()
            val owner = AccountRevealObservationOwner(id, engine, { true }, { 10L })
            owner.completed(value(syntheticPqAccountQrDisplay()), AndroidQrLifetime.Untimed)
            val retained = AccountRevealObservationOwner::class.java.getDeclaredField("display")
                .apply { isAccessible = true }.get(owner) as ByteArray
            if (closeFirst) {
                owner.close()
                assertTrue(retained.all { it == 0.toByte() })
                assertEquals(VaultFailureCode.CANCELLED,
                    assertThrows(VaultFailure::class.java) { owner.read(engine) }.code)
            } else {
                val reply = owner.read(engine)
                assertEquals(setOf("version", "id", "display", "lifetime"), reply.keys)
                assertEquals(mapOf("kind" to "untimed"), reply["lifetime"])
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
            val owner = AccountRevealObservationOwner(id, engine, { true }, { 10L })
            owner.completed(value(syntheticPqAddressDisplay()), AndroidQrLifetime.Untimed)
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
                assertEquals(setOf("version", "id", "display", "lifetime"), reply.keys)
                assertEquals(1, reply["version"]); assertEquals(id, reply["id"])
                assertEquals(mapOf("kind" to "untimed"), reply["lifetime"])
                assertArrayEquals(syntheticPqAddressDisplay(), reply["display"] as ByteArray)
                (reply["display"] as ByteArray).fill(0)
                assertThrows(VaultFailure::class.java) { owner.read(engine) }
                owner.close()
            }
        }
    }

    @Test fun expiryAndConcealEraseUnconsumedBytesAndNeverRenewTheDisplay() {
        for (expire in listOf(false, true)) {
            var now = 10L
            val engine = Any()
            val owner = AccountRevealObservationOwner(id, engine, { true }, { now })
            owner.completed(value(ByteArray(5000) { 8 }), AndroidQrLifetime.Timed(110))
            val retained = AccountRevealObservationOwner::class.java.getDeclaredField("display")
                .apply { isAccessible = true }.get(owner) as ByteArray
            if (expire) now = 110 else owner.close()
            assertThrows(VaultFailure::class.java) { owner.read(engine) }
            assertTrue(retained.all { it == 0.toByte() })
            assertThrows(VaultFailure::class.java) { owner.completed(value(ByteArray(5000)), AndroidQrLifetime.Timed(210)) }
        }
    }
}
