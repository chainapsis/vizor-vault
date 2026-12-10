package com.keplr.vizor.vault

import android.os.Looper
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.LooperMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
@LooperMode(LooperMode.Mode.PAUSED)
class CredentialOperationOwnerTest {
    private val id = "2".repeat(64)

    @Test fun lateRevokeSeesCommittedReceiptAndRetainedBytesAreOwnedUntilDisposal() {
        val initial = mutableListOf<CredentialOperationStep>()
        var cancellations = 0
        val owner = CredentialOperationOwner(PrivateWorkEffects { TestPrivateWork() }, id, initial::add, { true }, { true }, {}, { _, _ -> }, { cancellations++ })
        val payload = byteArrayOf(7, 8, 9)
        owner.completed("completed", "1".repeat(16), value = mapOf("payload" to payload))
        payload.fill(0) // The original producer may wipe its own buffer after its callback returns.
        var late: CredentialOperationStep? = null
        owner.revoke { late = it }
        assertSame(initial.single(), late)
        val fields = checkNotNull(late).fields()["result"] as Map<*, *>
        val value = fields["value"] as Map<*, *>
        val retained = value["payload"] as ByteArray
        assertArrayEquals(byteArrayOf(7, 8, 9), retained)
        assertEquals("completed", fields["outcome"])
        assertEquals(0, cancellations)
        owner.close()
        assertTrue(retained.all { it == 0.toByte() })
        owner.revoke { assertEquals("staleOperation", it.fields()["code"]) }
    }

    @Test fun backAndBackgroundRevokeJoinRealDrainWithoutReplacingTheSubmissionObserver() {
        for (background in listOf(false, true)) {
        val replies = mutableListOf<CredentialOperationStep>()
        val revocations = mutableListOf<CredentialOperationStep>()
        val calls = mutableListOf<String>()
        var cleanup: ((Result<Unit>) -> Unit)? = null
        var workerReply: ((Result<ByteArray?>) -> Unit)? = null
        lateinit var owner: CredentialOperationOwner
        owner = CredentialOperationOwner(PrivateWorkEffects { TestPrivateWork() }, id, replies::add, { true }, { true },
            { calls += "protect" }, { _, _ -> calls += "event" }, { calls += "parentCancel" })
        owner.credential(CredentialSecurityRequest(id, WalletPasscodePurpose.REAUTHORIZE, WalletCredentialMethod.PIN,
            { true }, { null }, attempt = { _, reply -> workerReply = reply },
            cancel = { calls += "drain"; cleanup = it },
            completed = { owner.completed("cancelled") }))
        val token = replies.single().fields()["token"] as ByteArray
        replies.clear()
        owner.submit(CredentialOperationCommand.Submit(id, token, WalletCredentialMethod.PIN,
            byteArrayOf(49, 50, 51, 52, 53, 54), null, false), replies::add)
        if (background) owner.retire("background")
        owner.revoke(revocations::add)
        assertEquals(if (background) listOf("protect", "event", "drain") else listOf("drain"), calls)
        assertTrue(replies.isEmpty() && revocations.isEmpty())
        val late = byteArrayOf(7, 7)
        checkNotNull(workerReply)(Result.success(late))
        shadowOf(Looper.getMainLooper()).idle()
        assertTrue(late.all { it == 0.toByte() })
        assertTrue(replies.isEmpty() && revocations.isEmpty())
        checkNotNull(cleanup)(Result.success(Unit))
        shadowOf(Looper.getMainLooper()).idle()
        assertSame(replies.single(), revocations.single())
        assertEquals("cancelled", (replies.single().fields()["result"] as Map<*, *>)["outcome"])
        owner.close()
        }
    }

    @Test fun retiredOwnerCannotAdmitAStaleSubmissionAndMustEraseItsInputs() {
        var current = true
        var compared = false
        val initial = mutableListOf<CredentialOperationStep>()
        val owner = CredentialOperationOwner(PrivateWorkEffects { TestPrivateWork() }, id, initial::add, { current }, { true }, {}, { _, _ -> }, {})
        owner.credential(CredentialSecurityRequest(id, WalletPasscodePurpose.REAUTHORIZE, WalletCredentialMethod.PIN,
            { true }, { null }, { _, _ -> compared = true }, { it(Result.success(Unit)) }, completed = {}))
        val token = initial.single().fields()["token"] as ByteArray
        val input = byteArrayOf(49, 50, 51, 52, 53, 54)
        current = false
        owner.submit(CredentialOperationCommand.Submit(id, token, WalletCredentialMethod.PIN, input, null, false)) {
            assertEquals("staleOperation", it.fields()["code"])
        }
        assertFalse(compared)
        assertTrue(token.all { it == 0.toByte() } && input.all { it == 0.toByte() })
        owner.retire("selectionReplaced")
        shadowOf(Looper.getMainLooper()).idle()
        owner.settledFailure(CredentialOperationFailure.STALE_OPERATION)
        owner.close()
    }

    @Test fun confirmedCandidateRewindSettlesOnlyTheChildUsingTheNativeParentReceipt() {
        val initial = mutableListOf<CredentialOperationStep>()
        val submitted = mutableListOf<CredentialOperationStep>()
        var cancellations = 0
        lateinit var owner: CredentialOperationOwner
        owner = CredentialOperationOwner(PrivateWorkEffects { TestPrivateWork() }, id, initial::add, { true }, { true }, {}, { _, _ -> }, { cancellations++ })
        owner.credential(CredentialSecurityRequest(id, WalletPasscodePurpose.SET, WalletCredentialMethod.PIN,
            { true }, { null }, { _, _ -> fail("Candidate alone cannot start a native comparison") },
            { cancellations++; it(Result.success(Unit)) },
            rewound = { owner.completed("cancelled", value = mapOf("version" to 1, "id" to id, "status" to "rewound")) },
            completed = { fail("Candidate rewind cannot complete the parent") }))
        owner.submit(CredentialOperationCommand.Submit(id, initial.single().fields()["token"] as ByteArray,
            WalletCredentialMethod.PIN, byteArrayOf(49, 50, 51, 52, 53, 54), null, true), submitted::add)
        assertEquals("confirm", submitted.single().fields()["purpose"])
        owner.revoke { terminal ->
            val result = terminal.fields()["result"] as Map<*, *>
            assertEquals("cancelled", result["outcome"])
            assertEquals("rewound", (result["value"] as Map<*, *>)["status"])
        }
        assertEquals(0, cancellations)
        owner.close()
    }

    @Test fun nativeProtectionFailureStillCancelsTheExactParentAndCannotLoseItsTerminal() {
        val calls = mutableListOf<String>()
        val initial = mutableListOf<CredentialOperationStep>()
        lateinit var owner: CredentialOperationOwner
        owner = CredentialOperationOwner(PrivateWorkEffects { TestPrivateWork() }, id, initial::add, { true }, { true },
            { calls += "protect"; throw IllegalStateException() },
            { _, _ -> calls += "event" },
            { calls += "drain"; owner.settledFailure(CredentialOperationFailure.CLEANUP_UNCERTAIN) })
        assertThrows(IllegalStateException::class.java) { owner.retire("background") }
        assertEquals(listOf("protect", "event", "drain"), calls)
        assertEquals("cleanupUncertain", initial.single().fields()["code"])
        owner.close()
    }
}
