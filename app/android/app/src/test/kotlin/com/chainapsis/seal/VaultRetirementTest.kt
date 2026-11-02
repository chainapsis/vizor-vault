package com.chainapsis.seal

import org.junit.Assert.*
import org.junit.Test

class VaultRetirementTest {
    private class Scheduler : VaultScheduler {
        val workers = ArrayDeque<() -> Unit>()
        val mains = ArrayDeque<() -> Unit>()
        var rejectNext = false
        val timeouts = mutableListOf<() -> Unit>()
        private var main = true
        override fun now() = 0L
        override fun requireMain() { check(main) }
        override fun timeout(milliseconds: Long, body: () -> Unit): AutoCloseable { timeouts.add(body); return AutoCloseable {} }
        override fun worker(body: () -> Unit) {
            if (rejectNext) { rejectNext = false; throw IllegalStateException("Synthetic dispatch refusal") }
            workers.addLast(body)
        }
        override fun main(body: () -> Unit) { mains.addLast(body) }
        fun workerOne() { main = false; try { workers.removeFirst()() } finally { main = true } }
        fun drain() {
            repeat(100) {
                if (workers.isEmpty() && mains.isEmpty()) return
                if (workers.isNotEmpty()) workerOne()
                if (mains.isNotEmpty()) mains.removeFirst()()
            }
            error("Retirement did not drain")
        }
    }
    private class Fixture {
        val gate = AndroidVaultStorageGate()
        val scheduler = Scheduler()
        val registry = AndroidVaultRetirementRegistry()
        val events = mutableListOf<String>()
        val launches = mutableListOf<Result<VaultRetirementOutcome>>()
        var marker = true
        var ciphertext = true
        var key = true
        var active = true
        var automaticAuthentication = true
        var authenticating = false
        var authentications = 0
        var authenticationCancellations = 0
        val authenticationReplies = mutableListOf<(QrAutoCloseCredentialResult) -> Unit>()
        var presented = false
        var disabled = false
        var resetSucceeds = true
        var failure: String? = null
        var holdDismiss = false
        var dismissal: ((Result<Unit>) -> Unit)? = null
        var throwLaunch = false
        fun step(name: String) { events.add(name); if (failure == name) throw IllegalStateException("Synthetic $name") }
        val api = AndroidVaultRemoval(gate, object : VaultRemovalKeys {
            override fun deleteFixed() { step("key-delete"); key = false }
            override fun requireAbsent() { step("key-absent"); check(!key) }
        }) {
            step("files-open"); check(marker)
            object : VaultRemovalFiles {
                override fun removeCiphertext() { step("ciphertext-delete"); check(marker); ciphertext = false }
                override fun requireCiphertextAbsent() { step("ciphertext-absent"); check(!ciphertext && marker) }
                override fun removeMarker() { step("marker-delete"); check(!key && !ciphertext && marker); marker = false }
                override fun requireEmpty() { step("files-empty"); check(!marker && !ciphertext) }
                override fun close() { step("files-close") }
            }
        }
        fun flow(id: String = "ab".repeat(32)) = AndroidVaultRetirementFlow(id, gate, api, scheduler,
            { active }, { active && presented }, { step("reset"); resetSucceeds },
            { _, _ -> presented = true; step("present") }, { disabled = true },
            { reply -> step("dismiss"); presented = false
                if (holdDismiss) dismissal = reply else reply(Result.success(Unit)) },
            { authenticating = it },
            { reply ->
                authentications++; authenticationReplies.add(reply)
                if (automaticAuthentication) reply(QrAutoCloseCredentialResult.SUCCEEDED)
                AutoCloseable { authenticationCancellations++ }
            })
        fun start(flow: AndroidVaultRetirementFlow) = flow.start {
            launches.add(it)
            busy { gate.reserveRemoval() }
            if (throwLaunch) throw IllegalStateException("Synthetic lost terminal reply")
        }
        fun unchanged() = assertTrue(marker && ciphertext && key)
    }
    companion object {
        private fun busy(body: () -> Unit) {
            try { body(); fail("Expected an owned retirement reservation") }
            catch (failure: VaultFailure) { assertEquals(VaultFailureCode.BUSY, failure.code) }
        }
        private fun storage(result: Result<*>) = assertEquals(VaultFailureCode.STORAGE,
            (result.exceptionOrNull() as VaultFailure).code)
    }

    @Test fun preflightRetainsOneReadOnlyFileIdentityThroughConfirmationAndVerifiedDeletion() {
        val f = Fixture(); val flow = f.flow(); f.start(flow); f.scheduler.drain()
        f.unchanged()
        assertEquals(listOf("reset", "files-open", "present"), f.events)
        busy { f.gate.reserveOwner() }; busy { f.gate.acquireObservation() }
        flow.confirm(); f.scheduler.drain()
        assertEquals(VaultRetirementOutcome.REMOVED, f.launches.single().getOrThrow())
        assertEquals(1, f.events.count { it == "files-open" })
        assertEquals(1, f.events.count { it == "files-close" })
        assertTrue(f.events.indexOf("key-absent") < f.events.indexOf("marker-delete"))
        assertTrue(f.events.indexOf("files-close") < f.events.indexOf("dismiss"))
        assertFalse(f.marker || f.ciphertext || f.key)
        assertFalse(f.gate.hasCleanupFault)
        f.gate.reserveOwner().close()
    }

    @Test fun preflightCancellationAndForegroundLossCloseTheHeldIdentityWithoutMutations() {
        for (point in 0..2) {
            val f = Fixture(); val flow = f.flow(); f.start(flow)
            if (point == 1) f.scheduler.workerOne()
            if (point == 2) f.active = false else flow.cancel {}
            assertTrue(f.gate.removalPending)
            f.scheduler.drain()
            f.unchanged()
            assertEquals(VaultRetirementOutcome.CANCELLED, f.launches.single().getOrThrow())
            assertEquals(1, f.events.count { it == "files-close" })
            assertFalse(f.events.contains("present"))
            f.gate.reserveRemoval().close()
        }
    }

    @Test fun cancellationWinsBeforeFinalTapAndRejectsAQueuedDuplicateTap() {
        val f = Fixture(); val flow = f.flow(); f.start(flow); f.scheduler.drain()
        var cancelled: Result<VaultRetirementOutcome>? = null
        flow.cancel { cancelled = it }; flow.confirm(); flow.confirm()
        assertTrue(f.disabled)
        busy { f.gate.reserveOwner() }
        f.scheduler.drain(); f.unchanged()
        assertEquals(VaultRetirementOutcome.CANCELLED, cancelled!!.getOrThrow())
        assertFalse(f.events.contains("ciphertext-delete"))
    }

    @Test fun finalTapWinsBeforeBackgroundAndEveryCancellationJoinsTheSameWorker() {
        val f = Fixture(); val flow = f.flow(); f.start(flow); f.scheduler.drain()
        flow.confirm(); flow.confirm()
        f.scheduler.mains.removeFirst()() // Credential result, before destructive dispatch.
        f.scheduler.workerOne() // Worker commitment wins before background.
        f.active = false
        val joined = mutableListOf<Result<VaultRetirementOutcome>>()
        repeat(3) { flow.cancel(joined::add) }
        assertTrue(joined.isEmpty())
        busy { f.gate.reserveOwner() }; busy { f.gate.reserveRemoval() }
        assertTrue(joined.isEmpty()); assertTrue(f.gate.removalPending)
        f.scheduler.drain()
        assertEquals(List(3) { VaultRetirementOutcome.REMOVED }, joined.map { it.getOrThrow() })
        assertEquals(1, f.events.count { it == "ciphertext-delete" })
        assertEquals(1, f.events.count { it == "key-delete" })
        assertEquals(1, f.events.count { it == "dismiss" })
    }

    @Test fun finalActionPromptsOnceAndRejectedAuthenticationCanRetryWithoutDeleting() {
        for (outcome in listOf(QrAutoCloseCredentialResult.CANCELLED,
                QrAutoCloseCredentialResult.DENIED, QrAutoCloseCredentialResult.UNAVAILABLE)) {
            val f = Fixture(); f.automaticAuthentication = false
            val flow = f.flow(); f.start(flow); f.scheduler.drain()
            assertEquals(0, f.authentications)
            flow.confirm(); flow.confirm(); assertEquals(1, f.authentications)
            assertTrue(f.authenticating); f.unchanged()
            f.authenticationReplies[0](outcome); f.scheduler.drain()
            assertFalse(f.authenticating); f.unchanged(); assertTrue(f.launches.isEmpty())
            flow.confirm(); assertEquals(2, f.authentications)
            f.authenticationReplies[0](QrAutoCloseCredentialResult.SUCCEEDED); f.scheduler.drain()
            f.unchanged(); assertTrue(f.launches.isEmpty())
            f.authenticationReplies[1](QrAutoCloseCredentialResult.SUCCEEDED)
            f.scheduler.drain()
            assertEquals(VaultRetirementOutcome.REMOVED, f.launches.single().getOrThrow())
            assertEquals(1, f.events.count { it == "key-delete" })
        }
    }

    @Test fun platformErrorMatrixReturnsToConfirmationWithoutDeletingBeforeAnExplicitRetry() {
        for (case in authenticationErrorCases) {
            val f = Fixture(); f.automaticAuthentication = false
            val flow = f.flow(); f.start(flow); f.scheduler.drain(); flow.confirm()
            assertEquals(case.credential, deviceCredentialAuthenticationError(case.platformCode))
            f.authenticationReplies.single()(deviceCredentialAuthenticationError(case.platformCode))
            f.scheduler.drain()
            f.unchanged(); assertFalse(f.authenticating); assertTrue(f.launches.isEmpty())
            assertEquals(0, f.events.count { it == "key-delete" })
            flow.confirm(); assertEquals(2, f.authentications)
            f.authenticationReplies.first()(QrAutoCloseCredentialResult.SUCCEEDED)
            f.scheduler.drain(); f.unchanged()
            f.authenticationReplies.last()(QrAutoCloseCredentialResult.SUCCEEDED)
            f.scheduler.drain()
            assertEquals(VaultRetirementOutcome.REMOVED, f.launches.single().getOrThrow())
            assertEquals(1, f.events.count { it == "key-delete" })
        }
    }

    @Test fun expectedInactiveDefersSuccessUntilSameNativePresentationIsActive() {
        val f = Fixture(); f.automaticAuthentication = false
        val flow = f.flow(); f.start(flow); f.scheduler.drain(); flow.confirm()
        f.active = false; f.authenticationReplies[0](QrAutoCloseCredentialResult.SUCCEEDED)
        f.scheduler.drain(); f.unchanged()
        f.active = true; flow.resume(); flow.resume(); f.scheduler.drain()
        assertEquals(VaultRetirementOutcome.REMOVED, f.launches.single().getOrThrow())
        assertEquals(1, f.authentications); assertEquals(1, f.events.count { it == "key-delete" })
    }

    @Test fun backgroundRevokesSuccessfulAuthenticationBeforeQueuedWorkerCommit() {
        val f = Fixture(); val flow = f.flow(); f.start(flow); f.scheduler.drain(); flow.confirm()
        f.scheduler.mains.removeFirst()()
        f.active = false; flow.cancel {}; f.scheduler.drain()
        f.unchanged(); assertEquals(VaultRetirementOutcome.CANCELLED, f.launches.single().getOrThrow())
    }

    @Test fun timeoutCanRetryWithFreshSuccessAndDuplicateResultCannotRemoveTwice() {
        val f = Fixture(); f.automaticAuthentication = false
        val flow = f.flow(); f.start(flow); f.scheduler.drain(); flow.confirm()
        f.scheduler.timeouts.single()(); assertFalse(f.authenticating)
        flow.confirm(); f.authenticationReplies[0](QrAutoCloseCredentialResult.SUCCEEDED)
        f.scheduler.drain(); f.unchanged()
        repeat(2) { f.authenticationReplies[1](QrAutoCloseCredentialResult.SUCCEEDED) }
        f.scheduler.drain()
        assertEquals(VaultRetirementOutcome.REMOVED, f.launches.single().getOrThrow())
        assertEquals(1, f.events.count { it == "key-delete" }); assertEquals(2, f.authentications)
    }

    @Test fun timeoutAndLateSuccessCannotAuthorizeDeletion() {
        val f = Fixture(); f.automaticAuthentication = false
        val flow = f.flow(); f.start(flow); f.scheduler.drain(); flow.confirm()
        f.scheduler.timeouts.single()(); assertFalse(f.authenticating)
        f.authenticationReplies[0](QrAutoCloseCredentialResult.SUCCEEDED); f.scheduler.drain(); f.unchanged()
        flow.cancel {}; f.scheduler.drain(); f.unchanged()
        assertTrue(f.authenticationCancellations >= 1)
    }

    @Test fun actualDismissalAndAllAcceptedRepliesPrecedeReservationRelease() {
        val f = Fixture(); f.holdDismiss = true; f.throwLaunch = true
        val flow = f.flow(); f.start(flow); f.scheduler.drain(); flow.confirm(); f.scheduler.drain()
        assertTrue(f.launches.isEmpty()); assertTrue(f.gate.removalPending)
        val replies = mutableListOf<VaultRetirementOutcome>()
        flow.cancel { busy { f.gate.reserveRemoval() }; replies.add(it.getOrThrow()); error("Synthetic detached waiter") }
        flow.cancel { busy { f.gate.reserveOwner() }; replies.add(it.getOrThrow()) }
        f.dismissal!!(Result.success(Unit)); f.dismissal!!(Result.success(Unit))
        assertEquals(List(2) { VaultRetirementOutcome.REMOVED }, replies)
        assertEquals(1, f.launches.size)
        assertFalse(f.gate.hasCleanupFault)
        f.gate.reserveOwner().close()
    }

    @Test fun preflightResetFailureNeverOpensFilesOrManufacturesEmptyCustody() {
        val f = Fixture(); f.resetSucceeds = false
        val flow = f.flow(); f.start(flow); f.scheduler.drain(); f.unchanged()
        storage(f.launches.single()); assertFalse(f.events.contains("files-open"))
        assertTrue(f.gate.hasCleanupFault)
    }

    @Test fun closeAndProviderFailurePreserveMarkerAndCacheOnlyFailure() {
        for (cut in listOf("files-close", "key-delete", "ciphertext-absent")) {
            val f = Fixture(); val flow = f.flow(); f.start(flow); f.scheduler.drain(); f.failure = cut
            if (cut == "files-close") flow.cancel {} else flow.confirm()
            f.scheduler.drain(); storage(f.launches.single())
            assertTrue(f.marker); assertTrue(f.gate.hasCleanupFault)
            var replay: Result<VaultRetirementOutcome>? = null
            flow.cancel { replay = it }; storage(replay!!)
            if (cut == "files-close") f.unchanged()
        }
    }

    @Test fun rejectedDispatchNeverClosesHeldResourcesOnMainOrReportsRemoval() {
        for (point in 0..2) {
            val f = Fixture(); val flow = f.flow()
            if (point == 0) f.scheduler.rejectNext = true
            f.start(flow)
            if (point != 0) {
                f.scheduler.drain(); f.scheduler.rejectNext = true
                if (point == 1) flow.confirm() else flow.cancel {}
            }
            f.scheduler.drain(); f.unchanged(); storage(f.launches.single())
            assertTrue(f.gate.hasCleanupFault)
            assertFalse(f.events.contains("files-close"))
            assertFalse(f.events.contains("ciphertext-delete"))
        }
    }

    @Test fun receiptReplaySurvivesCallerReplacementAndDuplicateCancelDoesNotConsumeIt() {
        val f = Fixture(); val flow = f.flow(); f.registry.launch(flow.id, { flow }, f.launches::add)
        f.scheduler.drain(); flow.confirm(); f.scheduler.drain()
        repeat(3) { f.registry.cancel(flow.id) { assertEquals(VaultRetirementStatus.REMOVED, it.getOrThrow()) } }
        f.registry.launch(flow.id, { error("Replayed launch must not present again") }) {
            assertEquals(VaultRetirementOutcome.REMOVED, it.getOrThrow())
        }
        assertEquals(1, f.events.count { it == "present" })
    }

    @Test fun terminalCallbackCannotReplaceTheCachedReceiptBeforeReservationRelease() {
        val f = Fixture(); val old = f.flow()
        f.registry.launch(old.id, { old }) { result ->
            assertEquals(VaultRetirementOutcome.REMOVED, result.getOrThrow())
            f.registry.launch("cd".repeat(32), { error("Replacement must not be constructed during terminal delivery") }) {
                assertEquals(VaultFailureCode.BUSY, (it.exceptionOrNull() as VaultFailure).code)
            }
            f.registry.cancel(old.id) { assertEquals(VaultRetirementStatus.REMOVED, it.getOrThrow()) }
        }
        f.scheduler.drain(); old.confirm(); f.scheduler.drain()
        f.registry.cancel(old.id) { assertEquals(VaultRetirementStatus.REMOVED, it.getOrThrow()) }
        assertTrue(old.isClosed)
        f.gate.reserveOwner().close()
    }

    @Test fun staleCancellationCannotDismissOrConsumeAReplacementAttempt() {
        val f = Fixture(); val old = f.flow(); f.registry.launch(old.id, { old }, {})
        f.scheduler.drain(); old.cancel {}; f.scheduler.drain()
        val next = f.flow("cd".repeat(32)); f.registry.launch(next.id, { next }, {})
        f.scheduler.drain()
        f.registry.cancel(old.id) { assertEquals(VaultRetirementStatus.ABSENT, it.getOrThrow()) }
        assertTrue(f.presented); busy { f.gate.reserveOwner() }
        next.cancel {}; f.scheduler.drain(); f.unchanged()
    }

    @Test fun unverifiedDismissalCannotProduceAnAuthoritativeRemovedReceipt() {
        val f = Fixture(); f.holdDismiss = true; val flow = f.flow()
        f.start(flow); f.scheduler.drain(); flow.confirm(); f.scheduler.drain()
        f.dismissal!!(Result.failure(IllegalStateException("Synthetic undetached UI")))
        storage(f.launches.single()); assertTrue(f.gate.hasCleanupFault)
        assertFalse(f.marker || f.ciphertext || f.key)
    }

    @Test fun lostForegroundOrPresentationBeforeFinalTapCancelsWithoutDeleting() {
        for (background in listOf(false, true)) {
            val f = Fixture(); val flow = f.flow(); f.start(flow); f.scheduler.drain()
            if (background) f.active = false else f.presented = false
            flow.confirm(); f.scheduler.drain(); f.unchanged()
            assertEquals(VaultRetirementOutcome.CANCELLED, f.launches.single().getOrThrow())
        }
    }
}
