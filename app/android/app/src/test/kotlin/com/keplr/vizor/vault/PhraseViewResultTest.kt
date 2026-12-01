package com.keplr.vizor.vault

import io.flutter.plugin.common.MethodChannel
import org.junit.Assert.*
import org.junit.Test

class PhraseViewResultTest {
    private class Reply : MethodChannel.Result {
        var value: Any? = null
        var code: String? = null
        override fun success(result: Any?) { value = result }
        override fun error(code: String, message: String?, details: Any?) { this.code = code }
        override fun notImplemented() { fail("Unexpected missing phrase method") }
    }

    @Test fun systemCancellationIsNotAnExplicitUserCancellation() {
        val reply = Reply()
        deliverPhraseViewResult("public-phrase-id", Result.failure(VaultFailure(VaultFailureCode.CANCELLED)), reply)
        assertEquals("vault_cancelled", reply.code)
        assertNull(reply.value)
    }

    @Test fun phraseHideAndOtherFailuresKeepTheirExistingChannelContract() {
        val cancelled = Reply()
        deliverPhraseViewResult("public-phrase-id", Result.failure(VaultFailure(
            VaultFailureCode.CANCELLED, cancelledByUser = true,
        )), cancelled)
        assertEquals(mapOf("version" to 1, "id" to "public-phrase-id", "status" to "cancelled"), cancelled.value)
        assertNull(cancelled.code)
        val hidden = Reply()
        deliverPhraseViewResult("public-phrase-id", Result.success(Unit), hidden)
        assertEquals(mapOf("version" to 1, "id" to "public-phrase-id", "status" to "closed"), hidden.value)
        for (code in listOf(VaultFailureCode.PHRASE_INTERRUPTED, VaultFailureCode.EXPIRED, VaultFailureCode.STORAGE)) {
            val reply = Reply()
            deliverPhraseViewResult("public-phrase-id", Result.failure(VaultFailure(code)), reply)
            assertEquals("vault_${code.name.lowercase(java.util.Locale.ROOT)}", reply.code)
            assertNull(reply.value)
        }
    }
}
