package com.chainapsis.seal

import io.flutter.plugin.common.MethodChannel
import org.junit.Assert.*
import org.junit.Test

class CredentialHandoffTest {
    private class Harness {
        var now = 100L
        var foreground = true
        var revoked = 0
        var acknowledge = true
        var writable = true
        val payloads = mutableListOf<Map<String, Any?>>()
        val replies = mutableListOf<MethodChannel.Result>()
        private data class Alarm(val deadline: Long, val body: () -> Unit, var closed: Boolean = false)
        private val alarms = mutableListOf<Alarm>()
        val handoff = AndroidCredentialHandoff(
            channel = { null }, foreground = { foreground }, onRevoked = { revoked++ }, now = { now },
            transport = { payload, result ->
                payloads += payload
                check(writable) { "Synthetic channel unavailable" }
                if (result != null) {
                    replies += result
                    if (acknowledge) result.success(mapOf("version" to 1, "accepted" to true))
                }
                true
            },
            timeout = { milliseconds, body ->
                val alarm = Alarm(now + milliseconds, body)
                alarms += alarm
                AutoCloseable { alarm.closed = true }
            },
        )
        fun advance(milliseconds: Long) {
            now += milliseconds
            alarms.toList().filter { !it.closed && now >= it.deadline }.forEach { it.body() }
        }
        fun begin(purpose: String = "entry", remaining: Int = 100): CredentialHandoffTicket {
            var ticket: CredentialHandoffTicket? = null
            val completion: (Result<CredentialHandoffTicket>) -> Unit = { ticket = it.getOrThrow() }
            if (purpose in setOf("entry", "signing", "qrPreference")) {
                handoff.begin(purpose, if (purpose == "entry") null else "ab".repeat(32), remaining, completion)
            } else handoff.beginNative(purpose, remaining, completion)
            return checkNotNull(ticket)
        }
        fun launch(purpose: String = "entry", remaining: Int = 100): CredentialHandoffTicket =
            begin(purpose, remaining).also { assertTrue(handoff.launched(it)) }
    }

    @Test fun missingNegativeOrExpandedAcknowledgementsCannotLaunch() {
        for (ack in listOf(null, mapOf("version" to 1, "accepted" to false),
                mapOf("version" to 1, "accepted" to true, "extra" to true))) {
            val f = Harness(); f.acknowledge = false
            var failure: Throwable? = null
            f.handoff.begin("entry", null, 100) { failure = it.exceptionOrNull() }
            f.replies.last().success(ack)
            assertNotNull(failure)
            assertFalse(f.handoff.isActive)
            assertFalse(f.handoff.preservesNativeVault)
        }
    }

    @Test fun invalidPurposeIdentityAndBudgetNeverReserve() {
        for ((purpose, id, remaining) in listOf(
                Triple("entry", "ab".repeat(32), 100), Triple("signing", null, 100),
                Triple("signing", "AB".repeat(32), 100), Triple("entry", null, 0),
                Triple("entry", null, 120_001), Triple("accountExport", null, 100))) {
            val f = Harness()
            var failure: Throwable? = null
            f.handoff.begin(purpose, id, remaining) { failure = it.exceptionOrNull() }
            assertNotNull(failure)
            assertFalse(f.handoff.isActive)
            assertTrue(f.payloads.isEmpty())
        }
    }

    @Test fun inactiveAndBusyRefusalsKeepTheirCauseWithoutRevokingAnotherHandoff() {
        for (purpose in listOf("entry", "phraseReveal", "creation", "signing", "retirement")) {
            val f = Harness(); f.foreground = false
            fun attempt(): VaultFailureCode {
                var failure: Throwable? = null
                val completed: (Result<CredentialHandoffTicket>) -> Unit = { failure = it.exceptionOrNull() }
                if (purpose in setOf("entry", "signing")) f.handoff.begin(purpose,
                    if (purpose == "entry") null else "ab".repeat(32), 100, completed)
                else f.handoff.beginNative(purpose, 100, completed)
                return (failure as VaultFailure).code
            }
            assertEquals(VaultFailureCode.INACTIVE, attempt())
            assertTrue(f.payloads.isEmpty()); assertEquals(0, f.revoked)
            f.foreground = true
            val original = f.begin(purpose)
            assertEquals(VaultFailureCode.BUSY, attempt())
            assertEquals(1, f.payloads.size); assertEquals(0, f.revoked)
            assertTrue(f.handoff.launched(original))
            var delivered = false
            f.handoff.complete(original) { delivered = true }
            assertTrue(delivered)
        }
    }

    @Test fun reservationAndPositiveBeginAcknowledgementDoNotExemptPause() {
        val f = Harness()
        val ticket = f.begin()
        assertTrue(f.handoff.isActive)
        assertFalse(f.handoff.preservesNativeVault)
        assertFalse(f.handoff.paused())
        assertEquals(1, f.revoked)
        assertFalse(f.handoff.launched(ticket))
    }

    @Test fun everyAdmittedPurposeRequiresTheExactLaunchAndAllowsOneCredentialPauseAndStop() {
        for (purpose in listOf("entry", "signing", "qrPreference", "creation", "legacySigning",
                "phraseReveal", "passphraseOpen", "retirement")) {
            val f = Harness()
            val ticket = f.launch(purpose)
            assertEquals(listOf("begin", "launched"), f.payloads.map { it["phase"] })
            assertTrue(f.handoff.preservesNativeVault)
            f.foreground = false
            assertTrue(f.handoff.paused())
            assertTrue(f.handoff.stopped())
            var delivered = 0
            f.handoff.complete(ticket) { delivered++ }
            assertEquals(0, delivered)
            f.foreground = true
            f.handoff.resumed()
            assertEquals(1, delivered)
            assertFalse(f.handoff.isActive)
            assertEquals("completed", f.payloads.last()["reason"])
            assertEquals(ticket.token, f.payloads.last()["token"])
            assertEquals(0, f.revoked)
        }
    }

    @Test fun actualLeaveRevokeAndLockRetireEvenAfterTheExpectedPauseAndStop() {
        for (end in listOf<(Harness, CredentialHandoffTicket) -> Unit>(
                { f, _ -> f.handoff.userLeft() },
                { f, ticket -> f.handoff.revoke(ticket) },
                { f, _ -> f.handoff.screenLocked() })) {
            val f = Harness()
            val ticket = f.launch("passphraseOpen")
            f.foreground = false
            assertTrue(f.handoff.paused()); assertTrue(f.handoff.stopped())
            var delivered = false
            f.handoff.complete(ticket) { delivered = true }
            end(f, ticket)
            f.foreground = true
            f.handoff.resumed()
            f.handoff.complete(ticket) { delivered = true }
            assertFalse(delivered)
            assertFalse(f.handoff.preservesNativeVault)
            assertEquals(1, f.revoked)
            assertEquals("revoked", f.payloads.last()["reason"])
        }
    }

    @Test fun originalDeadlineActivelyRevokesWithoutAResumeOrAnAuthenticationCallback() {
        for (launched in listOf(false, true)) {
            val f = Harness()
            val ticket = f.begin("phraseReveal", 20)
            if (launched) assertTrue(f.handoff.launched(ticket))
            f.advance(20)
            assertFalse(f.handoff.isActive)
            assertEquals(1, f.revoked)
            var delivered = false
            f.handoff.complete(ticket) { delivered = true }
            assertFalse(delivered)
        }
    }

    @Test fun synchronousAuthenticationCallbackWaitsForNormalReturnAndExactLaunchAcknowledgement() {
        val f = Harness()
        val ticket = f.begin()
        var delivered = 0
        f.handoff.complete(ticket) { delivered++ }
        assertEquals(0, delivered)
        f.acknowledge = false
        assertTrue(f.handoff.launched(ticket))
        assertEquals(0, delivered)
        f.replies.last().success(mapOf("version" to 1, "accepted" to true))
        assertEquals(1, delivered)
        assertFalse(f.handoff.isActive)
        f.replies.last().success(mapOf("version" to 1, "accepted" to true))
        assertEquals(1, delivered)
    }

    @Test fun callbackFollowedByAuthenticateThrowCannotDeliverOrReviveTheTicket() {
        val f = Harness()
        val ticket = f.begin()
        var delivered = false
        f.handoff.complete(ticket) { delivered = true }
        // The caller revokes when authenticate throws instead of returning.
        f.handoff.revoke(ticket)
        assertFalse(f.handoff.launched(ticket))
        f.handoff.resumed()
        assertFalse(delivered)
        assertEquals(1, f.revoked)
    }

    @Test fun launchRemainingTimeNeverRestartsTheOriginalDeadline() {
        val f = Harness()
        val ticket = f.begin(remaining = 100)
        f.advance(40)
        assertTrue(f.handoff.launched(ticket))
        assertEquals(60, f.payloads.last()["remainingMs"])
        f.advance(60)
        assertFalse(f.handoff.isActive)
        assertEquals(1, f.revoked)
    }

    @Test fun failedChannelDeliveryRetiresInsteadOfRunningTheQueuedAuthenticationResult() {
        for (atLaunch in listOf(true, false)) {
            val f = Harness()
            val ticket = f.begin()
            if (!atLaunch) assertTrue(f.handoff.launched(ticket))
            f.writable = false
            var delivered = false
            f.handoff.complete(ticket) { delivered = true }
            if (atLaunch) assertFalse(f.handoff.launched(ticket))
            assertFalse(delivered)
            assertFalse(f.handoff.isActive)
            assertEquals(1, f.revoked)
        }
    }

    @Test fun rejectedLaunchAcknowledgementDropsAnAlreadyQueuedSuccess() {
        val f = Harness()
        val ticket = f.begin()
        var delivered = false
        f.handoff.complete(ticket) { delivered = true }
        f.acknowledge = false
        assertTrue(f.handoff.launched(ticket))
        f.replies.last().success(mapOf("version" to 1, "accepted" to false))
        assertFalse(delivered)
        assertFalse(f.handoff.isActive)
        assertEquals(1, f.revoked)
    }

    @Test fun beginAcknowledgementAfterLeaveIsInert() {
        val f = Harness()
        f.acknowledge = false
        var accepted = false
        f.handoff.beginNative("creation", 100) { accepted = it.isSuccess }
        assertFalse(f.handoff.preservesRecoveryOverlay)
        val reply = f.replies.last()
        f.handoff.userLeft()
        reply.success(mapOf("version" to 1, "accepted" to true))
        assertFalse(accepted)
        assertFalse(f.handoff.isActive)
    }

    @Test fun repeatedPauseOrStopRevokesInsteadOfGrantingAnotherWindow() {
        for (repeatPause in listOf(true, false)) {
            val f = Harness()
            f.launch()
            f.foreground = false
            assertTrue(f.handoff.paused())
            if (repeatPause) assertFalse(f.handoff.paused())
            else { assertTrue(f.handoff.stopped()); assertFalse(f.handoff.stopped()) }
            assertEquals(1, f.revoked)
            assertFalse(f.handoff.isActive)
        }
    }

    @Test fun accountRevealAndExportNeverAllocateCredentialEvidence() {
        for (purpose in listOf("accountExport", "accountReveal", "unknown")) {
            val f = Harness()
            var failure: Throwable? = null
            f.handoff.beginNative(purpose, 100) { failure = it.exceptionOrNull() }
            assertNotNull(failure)
            assertTrue(f.payloads.isEmpty())
            assertFalse(f.handoff.isActive)
        }
    }

    @Test fun forgedTicketsCannotCompleteOrRevokeTheCurrentWindow() {
        val f = Harness()
        val ticket = f.launch("signing")
        var delivered = false
        val forged = ticket.copy(token = "ff".repeat(32))
        f.handoff.complete(forged) { delivered = true }
        f.handoff.revoke(forged)
        assertFalse(f.handoff.launched(forged))
        assertTrue(f.handoff.isActive)
        assertFalse(delivered)
        assertEquals(0, f.revoked)
        f.handoff.complete(ticket) { delivered = true }
        assertTrue(delivered)
    }
}
