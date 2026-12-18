package com.keplr.vizor.vault

import java.nio.ByteBuffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class VaultNativeSessionsTest {
    @Test fun productOnlyErrorsStayGenericForAccountDisplays() {
        val cases = mapOf(
            4 to VaultFailureCode.BUSY,
            7 to VaultFailureCode.UNAVAILABLE,
            14 to VaultFailureCode.UNAVAILABLE,
            15 to VaultFailureCode.UNAVAILABLE,
            26 to VaultFailureCode.ROUND_CONTINUATION_UNAVAILABLE,
        )
        for ((status, code) in cases) {
            assertEquals(code, failure(status) { consumeNativeProductPacket(it, 64) })
            assertEquals(VaultFailureCode.NATIVE, failure(status) { AccountReveal.consumeDisplay(it, ::vaultAccountDisplayFailure) })
        }
    }

    @Test fun storageAndUnknownFailuresRemainConsistentAcrossOutputs() {
        for ((status, code) in mapOf(9 to VaultFailureCode.STORAGE, 30 to VaultFailureCode.NATIVE,
            Int.MAX_VALUE to VaultFailureCode.NATIVE)) {
            assertEquals(code, failure(status) { consumeNativeProductPacket(it, 64) })
            assertEquals(code, failure(status) { AccountReveal.consumeDisplay(it, ::vaultAccountDisplayFailure) })
        }
    }

    private fun failure(status: Int, consume: (ByteArray) -> ByteArray): VaultFailureCode {
        val packet = ByteBuffer.allocate(4).putInt(status).array()
        val failure = runCatching { consume(packet) }.exceptionOrNull() as VaultFailure
        assertTrue(packet.all { it == 0.toByte() })
        return failure.code
    }
}
