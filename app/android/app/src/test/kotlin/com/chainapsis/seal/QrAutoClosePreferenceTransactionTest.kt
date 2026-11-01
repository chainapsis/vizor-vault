package com.chainapsis.seal

import android.hardware.biometrics.BiometricManager
import java.nio.file.Files
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class QrAutoClosePreferenceTransactionTest {
    @get:Rule val temporary = TemporaryFolder()

    @Test fun preferenceDefaultsOffPersistsCanonicalOnAndSurvivesWalletClear() {
        val directory = temporary.root.toPath().resolve("presentation")
        val store = AndroidVaultPresentationStore(directory)
        assertEquals(QrAutoClosePreferenceObservation.OFF, store.readQrAutoClosePreference())

        val enabled = store.enableQrAutoClose()
        assertTrue(enabled is QrAutoClosePreferenceCommit.Committed)
        assertEquals(QrAutoCloseCommitDurability.CONFIRMED,
            (enabled as QrAutoClosePreferenceCommit.Committed).durability)
        assertArrayEquals("VZQRAUTO1".encodeToByteArray(),
            Files.readAllBytes(directory.resolve("qr-auto-close.v1")))
        store.bindFresh()
        store.clear()

        assertEquals(QrAutoClosePreferenceObservation.ON, store.readQrAutoClosePreference())
        assertFalse(Files.exists(directory.resolve("identity.v1")))
    }

    @Test fun credentialPolicyAllowsDeviceCredentialOnly() {
        assertEquals(
            BiometricManager.Authenticators.DEVICE_CREDENTIAL,
            QR_AUTO_CLOSE_ALLOWED_AUTHENTICATORS,
        )
    }

    @Test fun malformedOrNonRegularRecordIsConservativeTimedAndRetryable() {
        val directory = temporary.root.toPath().resolve("presentation")
        Files.createDirectories(directory)
        val record = directory.resolve("qr-auto-close.v1")
        Files.write(record, "wrong".encodeToByteArray())
        val store = AndroidVaultPresentationStore(directory)
        assertEquals(QrAutoClosePreferenceObservation.UNAVAILABLE, store.readQrAutoClosePreference())
        assertTrue(store.disableQrAutoClose() is QrAutoClosePreferenceCommit.Unresolved)

        Files.delete(record)
        Files.createDirectory(record)
        assertEquals(QrAutoClosePreferenceObservation.UNAVAILABLE, store.readQrAutoClosePreference())
        assertTrue(store.enableQrAutoClose() is QrAutoClosePreferenceCommit.Unresolved)
    }

    @Test fun disableFaultBeforeUnlinkLeavesCanonicalOnUnchanged() {
        val directory = temporary.root.toPath().resolve("presentation")
        var fault = false
        val store = AndroidVaultPresentationStore(directory, qrFault = {
            if (fault && it == QrAutoCloseStoreFaultPoint.BEFORE_UNLINK) error("controlled")
        })
        store.enableQrAutoClose()
        fault = true

        val result = store.disableQrAutoClose()
        assertEquals(QrAutoClosePreferenceObservation.ON, result.observation)
        assertTrue(result is QrAutoClosePreferenceCommit.Unchanged)
    }

    @Test fun disableFaultAfterUnlinkReportsCommittedUncertainOffWithRetry() {
        for (cut in listOf(
            QrAutoCloseStoreFaultPoint.AFTER_UNLINK,
            QrAutoCloseStoreFaultPoint.BEFORE_DIRECTORY_SYNC,
        )) {
            val directory = temporary.newFolder().toPath().resolve("presentation")
            var fault = false
            val store = AndroidVaultPresentationStore(directory, qrFault = {
                if (fault && it == cut) error("controlled")
            })
            store.enableQrAutoClose()
            fault = true

            val result = store.disableQrAutoClose()
            assertTrue(result is QrAutoClosePreferenceCommit.Committed)
            result as QrAutoClosePreferenceCommit.Committed
            assertEquals(QrAutoCloseCommitDurability.UNCERTAIN, result.durability)
            assertEquals(QrAutoClosePolicy.UNTIMED, result.observation.policy)
            assertTrue(result.observation.retryRequired)
            assertEquals(QrAutoClosePreferenceObservation.OFF, store.readQrAutoClosePreference())
        }
    }

    @Test fun enableCommitsImmediatelyWithoutCredentialPrompt() {
        val fixture = fixture(QrAutoClosePreferenceObservation.OFF)
        val initial = fixture.coordinator.read()
        var result: QrAutoCloseTransactionResult? = null

        fixture.coordinator.set(ID_A, true, initial.revision, 4) { result = it }

        assertEquals(0, fixture.authenticator.requests.size)
        assertEquals(QrAutoCloseTransactionOutcome.COMMITTED, result?.outcome)
        assertEquals(true, result?.publication?.enabled)
        assertEquals(1L, result?.publication?.revision)
    }

    @Test fun disableKeepsOnWhilePendingAndExactDuplicatesShareOnePromptAndResult() {
        val fixture = fixture(QrAutoClosePreferenceObservation.ON)
        val initial = fixture.coordinator.read()
        val results = mutableListOf<QrAutoCloseTransactionResult>()
        fixture.coordinator.set(ID_A, false, initial.revision, 9) { results += it }
        fixture.coordinator.set(ID_A, false, initial.revision, 9) { results += it }

        assertEquals(1, fixture.authenticator.requests.size)
        assertEquals(QrAutoClosePreferenceObservation.ON, fixture.store.observation)
        assertEquals(1, fixture.handoff.begins.size)
        assertTrue(fixture.handoff.ends.isEmpty())
        fixture.authenticator.complete(0, QrAutoCloseCredentialResult.SUCCEEDED)

        assertEquals(2, results.size)
        assertTrue(results.all { it.outcome == QrAutoCloseTransactionOutcome.COMMITTED })
        assertTrue(results.all { !it.publication.enabled && it.publication.revision == 1L })
        assertEquals(
            listOf(FakeHandoff.EndReason.COMPLETED),
            fixture.handoff.ends.map { it.reason },
        )
    }

    @Test fun foreignAndLateCredentialCallbacksCannotCommitReplacement() {
        val fixture = fixture(QrAutoClosePreferenceObservation.ON)
        val initial = fixture.coordinator.read()
        val results = mutableListOf<QrAutoCloseTransactionResult>()
        fixture.coordinator.set(ID_A, false, initial.revision, 3) { results += it }
        val request = fixture.authenticator.requests.single()
        request.completion(
            QrAutoCloseDisableIntent(ID_B, initial.revision, 3),
            QrAutoCloseCredentialResult.SUCCEEDED,
        )
        assertTrue(results.isEmpty())
        assertEquals(QrAutoClosePreferenceObservation.ON, fixture.store.observation)

        assertEquals(QrAutoCloseCancelResult.CLOSED, fixture.coordinator.cancel(ID_A))
        request.completion(request.intent, QrAutoCloseCredentialResult.SUCCEEDED)
        assertEquals(listOf(QrAutoCloseTransactionOutcome.CANCELLED), results.map { it.outcome })
        assertEquals(QrAutoClosePreferenceObservation.ON, fixture.store.observation)
    }

    @Test fun lateCallbackCannotCommitAnIdenticalReplacementIntent() {
        val fixture = fixture(QrAutoClosePreferenceObservation.ON)
        val initial = fixture.coordinator.read()
        val oldOutcomes = mutableListOf<QrAutoCloseTransactionOutcome>()
        val newOutcomes = mutableListOf<QrAutoCloseTransactionOutcome>()
        fixture.coordinator.set(ID_A, false, initial.revision, 5) { oldOutcomes += it.outcome }
        val old = fixture.authenticator.requests.single()
        fixture.coordinator.cancel(ID_A)
        fixture.coordinator.set(ID_A, false, initial.revision, 5) { newOutcomes += it.outcome }

        old.completion(old.intent, QrAutoCloseCredentialResult.SUCCEEDED)
        assertEquals(listOf(QrAutoCloseTransactionOutcome.CANCELLED), oldOutcomes)
        assertTrue(newOutcomes.isEmpty())
        assertEquals(0, fixture.store.disableCalls)

        fixture.authenticator.complete(1, QrAutoCloseCredentialResult.SUCCEEDED)
        assertEquals(listOf(QrAutoCloseTransactionOutcome.COMMITTED), newOutcomes)
        assertEquals(1, fixture.store.disableCalls)
    }

    @Test fun staleLifecycleSuccessAndTimeoutCloseHandoffWithoutStoreMutation() {
        val fixture = fixture(QrAutoClosePreferenceObservation.ON)
        val initial = fixture.coordinator.read()
        val outcomes = mutableListOf<QrAutoCloseTransactionOutcome>()
        fixture.coordinator.set(ID_A, false, initial.revision, 1) { outcomes += it.outcome }
        fixture.intentCurrent = false
        fixture.authenticator.complete(0, QrAutoCloseCredentialResult.SUCCEEDED)
        assertEquals(listOf(QrAutoCloseTransactionOutcome.CANCELLED), outcomes)
        assertEquals(0, fixture.store.disableCalls)

        fixture.intentCurrent = true
        fixture.coordinator.set(ID_B, false, initial.revision, 2) { outcomes += it.outcome }
        fixture.main.fireTimeout()
        assertEquals(
            listOf(QrAutoCloseTransactionOutcome.CANCELLED, QrAutoCloseTransactionOutcome.CANCELLED),
            outcomes,
        )
        assertEquals(QrAutoClosePreferenceObservation.ON, fixture.store.observation)
        assertEquals(
            listOf(
                FakeHandoff.EndReason.REVOKED,
                FakeHandoff.EndReason.REVOKED,
            ),
            fixture.handoff.ends.map { it.reason },
        )
    }

    @Test fun promptWaitsForAcceptedHandoffAcknowledgement() {
        val fixture = fixture(QrAutoClosePreferenceObservation.ON)
        fixture.handoff.acceptImmediately = false
        val initial = fixture.coordinator.read()
        var result: QrAutoCloseTransactionResult? = null

        fixture.coordinator.set(ID_A, false, initial.revision, 6) { result = it }
        assertEquals(1, fixture.handoff.begins.size)
        assertTrue(fixture.authenticator.requests.isEmpty())
        assertNull(result)
        assertEquals(QrAutoClosePreferenceObservation.ON, fixture.store.observation)

        fixture.handoff.reply(0, true)
        assertEquals(1, fixture.authenticator.requests.size)
        assertNull(result)
    }

    @Test fun reentrantCancelBeforeBeginReturnsRevokesReturnedSessionWithoutPrompt() {
        val fixture = fixture(QrAutoClosePreferenceObservation.ON)
        val initial = fixture.coordinator.read()
        fixture.handoff.duringBegin = { fixture.coordinator.cancel(ID_A) }
        var result: QrAutoCloseTransactionResult? = null

        fixture.coordinator.set(ID_A, false, initial.revision, 13) { result = it }

        assertEquals(QrAutoCloseTransactionOutcome.CANCELLED, result?.outcome)
        assertTrue(fixture.authenticator.requests.isEmpty())
        assertEquals(listOf(FakeHandoff.EndReason.REVOKED), fixture.handoff.ends.map { it.reason })
        assertEquals(QrAutoClosePreferenceObservation.ON, fixture.store.observation)
    }

    @Test fun rejectedHandoffAcknowledgementCancelsAndRevokesExactSession() {
        val fixture = fixture(QrAutoClosePreferenceObservation.ON)
        fixture.handoff.acceptImmediately = false
        val initial = fixture.coordinator.read()
        var result: QrAutoCloseTransactionResult? = null
        fixture.coordinator.set(ID_A, false, initial.revision, 7) { result = it }

        fixture.handoff.reply(0, false)

        assertEquals(QrAutoCloseTransactionOutcome.CANCELLED, result?.outcome)
        assertTrue(fixture.authenticator.requests.isEmpty())
        assertEquals(listOf(FakeHandoff.EndReason.REVOKED), fixture.handoff.ends.map { it.reason })
        assertEquals(QrAutoClosePreferenceObservation.ON, fixture.store.observation)
    }

    @Test fun acceptedAcknowledgementAfterCancelOnlyRevokesHandoff() {
        val fixture = fixture(QrAutoClosePreferenceObservation.ON)
        fixture.handoff.acceptImmediately = false
        val initial = fixture.coordinator.read()
        val outcomes = mutableListOf<QrAutoCloseTransactionOutcome>()
        fixture.coordinator.set(ID_A, false, initial.revision, 8) { outcomes += it.outcome }

        assertEquals(QrAutoCloseCancelResult.CLOSED, fixture.coordinator.cancel(ID_A))
        fixture.handoff.reply(0, true)

        assertEquals(listOf(QrAutoCloseTransactionOutcome.CANCELLED), outcomes)
        assertTrue(fixture.authenticator.requests.isEmpty())
        assertEquals(
            listOf(FakeHandoff.EndReason.REVOKED),
            fixture.handoff.ends.map { it.reason },
        )
        assertEquals(QrAutoClosePreferenceObservation.ON, fixture.store.observation)
    }

    @Test fun lostHandoffAcknowledgementStillTimesOutFromOriginalStart() {
        val fixture = fixture(QrAutoClosePreferenceObservation.ON)
        fixture.handoff.acceptImmediately = false
        val initial = fixture.coordinator.read()
        var result: QrAutoCloseTransactionResult? = null
        fixture.coordinator.set(ID_A, false, initial.revision, 10) { result = it }

        fixture.main.fireTimeout()

        assertEquals(QrAutoCloseTransactionOutcome.CANCELLED, result?.outcome)
        assertTrue(fixture.authenticator.requests.isEmpty())
        assertEquals(listOf(FakeHandoff.EndReason.REVOKED), fixture.handoff.ends.map { it.reason })
        assertEquals(QrAutoClosePreferenceObservation.ON, fixture.store.observation)
    }

    @Test fun authenticatedDisableWaitsForCompletedHandoffDelivery() {
        val fixture = fixture(QrAutoClosePreferenceObservation.ON)
        fixture.handoff.deliverCompletedImmediately = false
        val initial = fixture.coordinator.read()
        var result: QrAutoCloseTransactionResult? = null
        fixture.coordinator.set(ID_A, false, initial.revision, 11) { result = it }

        fixture.authenticator.complete(0, QrAutoCloseCredentialResult.SUCCEEDED)
        assertNull(result)
        assertEquals(0, fixture.store.disableCalls)
        assertEquals(QrAutoClosePreferenceObservation.ON, fixture.store.observation)
        assertEquals(
            listOf(FakeHandoff.EndReason.COMPLETED),
            fixture.handoff.ends.map { it.reason },
        )

        fixture.handoff.deliver(0)
        assertEquals(QrAutoCloseTransactionOutcome.COMMITTED, result?.outcome)
        assertEquals(1, fixture.store.disableCalls)
        assertEquals(QrAutoClosePreferenceObservation.OFF, fixture.store.observation)
    }

    @Test fun cancellationWhileCompletedDeliveryIsDeferredRevokesAndFencesLateDelivery() {
        val fixture = fixture(QrAutoClosePreferenceObservation.ON)
        fixture.handoff.deliverCompletedImmediately = false
        val initial = fixture.coordinator.read()
        val outcomes = mutableListOf<QrAutoCloseTransactionOutcome>()
        fixture.coordinator.set(ID_A, false, initial.revision, 12) { outcomes += it.outcome }
        fixture.authenticator.complete(0, QrAutoCloseCredentialResult.SUCCEEDED)

        fixture.coordinator.cancelAll()
        fixture.handoff.deliver(0)

        assertEquals(listOf(QrAutoCloseTransactionOutcome.CANCELLED), outcomes)
        assertEquals(0, fixture.store.disableCalls)
        assertEquals(QrAutoClosePreferenceObservation.ON, fixture.store.observation)
        assertEquals(
            listOf(
                FakeHandoff.EndReason.COMPLETED,
                FakeHandoff.EndReason.REVOKED,
            ),
            fixture.handoff.ends.map { it.reason },
        )
    }

    @Test fun deniedUnavailableAndExplicitCancelLeaveAuthoritativePolicyOn() {
        for (terminal in listOf(
            QrAutoCloseCredentialResult.DENIED,
            QrAutoCloseCredentialResult.UNAVAILABLE,
            QrAutoCloseCredentialResult.CANCELLED,
        )) {
            val fixture = fixture(QrAutoClosePreferenceObservation.ON)
            val initial = fixture.coordinator.read()
            var result: QrAutoCloseTransactionResult? = null
            fixture.coordinator.set(ID_A, false, initial.revision, 0) { result = it }
            fixture.authenticator.complete(0, terminal)
            val expected = when (terminal) {
                QrAutoCloseCredentialResult.DENIED -> QrAutoCloseTransactionOutcome.DENIED
                QrAutoCloseCredentialResult.UNAVAILABLE -> QrAutoCloseTransactionOutcome.UNAVAILABLE
                else -> QrAutoCloseTransactionOutcome.CANCELLED
            }
            assertEquals(expected, result?.outcome)
            assertEquals(true, result?.publication?.enabled)
            assertEquals(0, fixture.store.disableCalls)
        }
    }

    @Test fun revisionChangesOnlyWhenEffectiveObservationChanges() {
        val fixture = fixture(QrAutoClosePreferenceObservation.ON)
        val first = fixture.coordinator.read()
        assertEquals(first, fixture.coordinator.read())
        fixture.store.observation = QrAutoClosePreferenceObservation.UNAVAILABLE
        val unavailable = fixture.coordinator.read()
        assertEquals(first.revision + 1, unavailable.revision)
        assertTrue(unavailable.enabled)
        assertTrue(unavailable.retryRequired)
        assertEquals(2, fixture.publications.size)
    }

    private fun fixture(initial: QrAutoClosePreferenceObservation): Fixture {
        val store = FakeStore(initial)
        val authenticator = FakeAuthenticator()
        val main = FakeMainExecutor()
        val publications = mutableListOf<QrAutoClosePolicyPublication>()
        val handoff = FakeHandoff()
        val fixture = Fixture(store, authenticator, main, publications, handoff)
        fixture.coordinator = QrAutoClosePreferenceTransactionCoordinator(
            store,
            authenticator,
            main,
            { fixture.intentCurrent },
            { publications += it },
            handoff::begin,
        )
        return fixture
    }

    private class Fixture(
        val store: FakeStore,
        val authenticator: FakeAuthenticator,
        val main: FakeMainExecutor,
        val publications: MutableList<QrAutoClosePolicyPublication>,
        val handoff: FakeHandoff,
    ) {
        var intentCurrent = true
        lateinit var coordinator: QrAutoClosePreferenceTransactionCoordinator
    }

    private class FakeStore(var observation: QrAutoClosePreferenceObservation) : QrAutoClosePreferenceStore {
        var enableCalls = 0
        var disableCalls = 0
        override fun readQrAutoClosePreference() = observation
        override fun enableQrAutoClose(): QrAutoClosePreferenceCommit {
            enableCalls += 1
            observation = QrAutoClosePreferenceObservation.ON
            return QrAutoClosePreferenceCommit.Committed(observation, QrAutoCloseCommitDurability.CONFIRMED)
        }
        override fun disableQrAutoClose(): QrAutoClosePreferenceCommit {
            disableCalls += 1
            observation = QrAutoClosePreferenceObservation.OFF
            return QrAutoClosePreferenceCommit.Committed(observation, QrAutoCloseCommitDurability.CONFIRMED)
        }
    }

    private class FakeAuthenticator : QrAutoCloseCredentialAuthenticator {
        data class Request(
            val intent: QrAutoCloseDisableIntent,
            val completion: (QrAutoCloseDisableIntent, QrAutoCloseCredentialResult) -> Unit,
            var cancelled: Boolean = false,
        )
        val requests = mutableListOf<Request>()
        override fun authenticate(
            intent: QrAutoCloseDisableIntent,
            completion: (QrAutoCloseDisableIntent, QrAutoCloseCredentialResult) -> Unit,
        ): AutoCloseable {
            val request = Request(intent, completion)
            requests += request
            return AutoCloseable { request.cancelled = true }
        }
        fun complete(index: Int, result: QrAutoCloseCredentialResult) {
            val request = requests[index]
            request.completion(request.intent, result)
        }
    }

    private class FakeHandoff {
        enum class EndReason { COMPLETED, REVOKED }
        data class Begin(
            val intent: QrAutoCloseDisableIntent,
            val acknowledgement: (Boolean) -> Unit,
            val session: Session,
        )
        data class End(
            val intent: QrAutoCloseDisableIntent,
            val reason: EndReason,
            val delivery: () -> Unit,
        )
        inner class Session(
            private val intent: QrAutoCloseDisableIntent,
        ) : QrAutoCloseCredentialHandoffSession {
            private var ended = false
            override fun launched() = !ended
            override fun complete(delivery: () -> Unit) {
                if (ended) return
                ends += End(intent, EndReason.COMPLETED, delivery)
                if (deliverCompletedImmediately) delivery()
            }
            override fun revoke() {
                if (ended) return
                ended = true
                ends += End(intent, EndReason.REVOKED) {}
            }
        }
        var acceptImmediately = true
        var deliverCompletedImmediately = true
        var duringBegin: (() -> Unit)? = null
        val begins = mutableListOf<Begin>()
        val ends = mutableListOf<End>()
        fun begin(
            intent: QrAutoCloseDisableIntent,
            acknowledgement: (Boolean) -> Unit,
        ): QrAutoCloseCredentialHandoffSession {
            val session = Session(intent)
            begins += Begin(intent, acknowledgement, session)
            if (acceptImmediately) acknowledgement(true)
            duringBegin?.invoke()
            return session
        }
        fun reply(index: Int, accepted: Boolean) = begins[index].acknowledgement(accepted)
        fun deliver(index: Int) = ends[index].delivery()
    }

    private class FakeMainExecutor : QrAutoCloseMainExecutor {
        private data class Task(val body: () -> Unit, var cancelled: Boolean = false)
        private val tasks = mutableListOf<Task>()
        override fun requireMain() = Unit
        override fun main(body: () -> Unit) = body()
        override fun timeout(milliseconds: Long, body: () -> Unit): AutoCloseable {
            assertEquals(QR_AUTO_CLOSE_AUTH_TIMEOUT_MS, milliseconds)
            val task = Task(body)
            tasks += task
            return AutoCloseable { task.cancelled = true }
        }
        fun fireTimeout() = tasks.last { !it.cancelled }.body()
    }

    private companion object {
        val ID_A = "a".repeat(64)
        val ID_B = "b".repeat(64)
    }
}
