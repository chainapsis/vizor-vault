package com.keplr.vizor.vault

import io.flutter.plugin.common.MethodChannel
import org.junit.Assert.*
import org.junit.Test

class PhraseViewTerminalOwnerTest {
    private class Reply : MethodChannel.Result {
        var value: Any? = null
        var code: String? = null
        var calls = 0
        override fun success(result: Any?) { calls++; value = result }
        override fun error(code: String, message: String?, details: Any?) { calls++; this.code = code; assertNull(details) }
        override fun notImplemented() = fail("Purpose observation must be implemented")
    }

    @Test fun nativeWordFailuresKeepTheirExistingTypedCauseEvenWhenTheObserverArrivesLate() {
        for (code in listOf(VaultFailureCode.PHRASE_INTERRUPTED,
            VaultFailureCode.EXPIRED, VaultFailureCode.STORAGE)) {
            val engine = Any()
            val owner = PhraseViewTerminalOwner("1".repeat(64), engine) { fail("Already settled") }
            owner.finish(Result.failure(VaultFailure(code)))
            val observed = Reply()
            owner.await(engine, observed)
            assertEquals("vault_${code.name.lowercase(java.util.Locale.ROOT)}", observed.code)
            assertEquals(1, observed.calls)
            assertNull(observed.value)
        }
    }

    @Test fun detachRevokesTheExactNativeScreenButAnExistingObserverWaitsForActualCleanup() {
        val engine = Any()
        var cancellations = 0
        val owner = PhraseViewTerminalOwner("2".repeat(64), engine) { cancellations++ }
        val observed = Reply()
        owner.await(engine, observed)
        owner.detach(engine)
        owner.detach(engine)
        assertEquals(1, cancellations)
        assertEquals(0, observed.calls)
        owner.finish(Result.failure(VaultFailure(VaultFailureCode.PHRASE_INTERRUPTED)))
        assertEquals("vault_phrase_interrupted", observed.code)
        assertEquals(1, observed.calls)
        owner.finish(Result.success(Unit))
        assertEquals(1, observed.calls)
    }

    @Test fun aForeignEngineAndADuplicateAwaitCannotConsumeTheOriginalOwnersTerminal() {
        val engine = Any()
        val owner = PhraseViewTerminalOwner("3".repeat(64), engine) {}
        val foreign = Reply()
        owner.await(Any(), foreign)
        assertEquals("vault_cancelled", foreign.code)
        val observed = Reply()
        owner.await(engine, observed)
        val duplicate = Reply()
        owner.await(engine, duplicate)
        assertEquals("vault_busy", duplicate.code)
        owner.finish(Result.success(Unit))
        assertEquals(mapOf("version" to 1, "id" to "3".repeat(64), "status" to "closed"), observed.value)
        val replay = Reply()
        owner.await(engine, replay)
        assertEquals("vault_cancelled", replay.code)
        assertEquals(1, observed.calls)
    }
}
