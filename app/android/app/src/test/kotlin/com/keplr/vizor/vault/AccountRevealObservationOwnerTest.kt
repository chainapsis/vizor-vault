package com.keplr.vizor.vault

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
