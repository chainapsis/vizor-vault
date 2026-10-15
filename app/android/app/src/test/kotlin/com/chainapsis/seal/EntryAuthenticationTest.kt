package com.chainapsis.seal

import org.junit.Assert.*
import org.junit.Test

class EntryAuthenticationTest {
    private class Scheduler : VaultScheduler {
        private val workers = ArrayDeque<() -> Unit>()
        private val timers = mutableListOf<Timer>()
        var time = 0L

        private class Timer(val body: () -> Unit) : AutoCloseable {
            var closed = false
            override fun close() { closed = true }
            fun fire() { if (!closed) body() }
        }

        override fun now() = time
        override fun requireMain() = Unit
        override fun worker(body: () -> Unit) { workers.addLast(body) }
        override fun main(body: () -> Unit) = body()
        override fun timeout(milliseconds: Long, body: () -> Unit): AutoCloseable =
            Timer(body).also(timers::add)

        fun worker() = workers.removeFirst().invoke()
        fun timeout() = timers.single().fire()
    }

    private class Authenticator : EntryAuthenticator {
        var calls = 0
        var closes = 0
        lateinit var success: () -> Unit
        lateinit var failure: (VaultFailureCode) -> Unit

        override fun authenticate(
            success: () -> Unit,
            failure: (VaultFailureCode) -> Unit,
        ): AutoCloseable {
            calls++
            this.success = success
            this.failure = failure
            return AutoCloseable { closes++ }
        }
    }

    private data class Fixture(
        val gate: AndroidVaultStorageGate,
        val admission: AndroidRustAdmission,
        val scheduler: Scheduler,
        val authenticator: Authenticator,
        val coordinator: AndroidEntryAuthCoordinator,
        val results: MutableList<Result<AndroidVaultInventory>>,
        val setForeground: (Boolean) -> Unit,
        val bumpEpoch: () -> Unit,
    )

    private fun fixture(vararg observations: AndroidVaultInventory): Fixture {
        val gate = AndroidVaultStorageGate()
        val admission = AndroidRustAdmission()
        val scheduler = Scheduler()
        val authenticator = Authenticator()
        val queue = ArrayDeque(observations.toList())
        var foreground = true
        var epoch = 1L
        val results = mutableListOf<Result<AndroidVaultInventory>>()
        val coordinator = AndroidEntryAuthCoordinator(
            gate, admission, authenticator, scheduler,
            { queue.removeFirst() }, { foreground }, { epoch },
        )
        return Fixture(
            gate, admission, scheduler, authenticator, coordinator, results,
            { foreground = it }, { epoch++ },
        )
    }

    private fun Fixture.begin() = coordinator.inspect(results::add)

    private fun assertFailure(code: VaultFailureCode, result: Result<AndroidVaultInventory>) {
        assertEquals(code, (result.exceptionOrNull() as VaultFailure).code)
    }

    @Test fun unhealthyPublicStatesReturnExactlyWithoutPrompting() {
        val states = listOf(
            AndroidVaultInventory(VaultInventoryState.EMPTY),
            AndroidVaultInventory(VaultInventoryState.MISSING),
            AndroidVaultInventory(VaultInventoryState.INCONSISTENT),
            AndroidVaultInventory(VaultInventoryState.CORRUPT),
            AndroidVaultInventory(VaultInventoryState.UNAVAILABLE),
        )
        for (expected in states) {
            val current = fixture(expected)
            current.begin()
            current.scheduler.worker()
            assertEquals(expected, current.results.single().getOrThrow())
            assertEquals(0, current.authenticator.calls)
            current.gate.reserveOwner().close()
        }
    }

    @Test fun lockedSuccessRequiresAKeylessPromptAndSamePostflightProfile() {
        val locked = AndroidVaultInventory(VaultInventoryState.LOCKED, AndroidVaultProfile.STRONGBOX)
        val current = fixture(locked, locked)
        current.begin()
        current.scheduler.worker()
        assertEquals(1, current.authenticator.calls)
        assertTrue(current.coordinator.isBusy)
        assertThrows(VaultFailure::class.java) { current.gate.reserveOwner() }
        assertThrows(VaultFailure::class.java) { current.gate.reserveRemoval() }

        current.authenticator.success()
        assertTrue(current.coordinator.isBusy)
        current.scheduler.worker()

        assertEquals(locked, current.results.single().getOrThrow())
        assertFalse(current.coordinator.isBusy)
        assertEquals(1, current.authenticator.closes)
        current.gate.reserveOwner().close()
    }

    @Test fun changedPostflightCannotPublishAReplacementLockedProfile() {
        val current = fixture(
            AndroidVaultInventory(VaultInventoryState.LOCKED, AndroidVaultProfile.STRONGBOX),
            AndroidVaultInventory(VaultInventoryState.LOCKED, AndroidVaultProfile.TEE),
        )
        current.begin()
        current.scheduler.worker()
        current.authenticator.success()
        current.scheduler.worker()
        assertEquals(
            AndroidVaultInventory(VaultInventoryState.INCONSISTENT),
            current.results.single().getOrThrow(),
        )
    }

    @Test fun changedUnhealthyPostflightPreservesTheNewPublicState() {
        val changed = AndroidVaultInventory(VaultInventoryState.MISSING)
        val current = fixture(
            AndroidVaultInventory(VaultInventoryState.LOCKED, AndroidVaultProfile.STRONGBOX),
            changed,
        )
        current.begin()
        current.scheduler.worker()
        current.authenticator.success()
        current.scheduler.worker()
        assertEquals(changed, current.results.single().getOrThrow())
    }

    @Test fun concurrentRequestIsBusyAndCannotReplaceThePromptOwner() {
        val locked = AndroidVaultInventory(VaultInventoryState.LOCKED, AndroidVaultProfile.STRONGBOX)
        val current = fixture(locked, locked)
        current.begin()
        current.scheduler.worker()
        current.begin()
        assertFailure(VaultFailureCode.BUSY, current.results.single())
        assertEquals(1, current.authenticator.calls)
        current.authenticator.success()
        current.scheduler.worker()
        assertEquals(2, current.results.size)
        assertEquals(locked, current.results.last().getOrThrow())
    }

    @Test fun backgroundReleasesTheExactReservationAndIgnoresLateCallbacks() {
        val locked = AndroidVaultInventory(VaultInventoryState.LOCKED, AndroidVaultProfile.STRONGBOX)
        val current = fixture(locked, locked)
        current.begin()
        current.scheduler.worker()
        current.setForeground(false)
        current.bumpEpoch()
        current.coordinator.background()
        current.coordinator.background()
        current.coordinator.destroy()
        assertFailure(VaultFailureCode.INACTIVE, current.results.single())
        assertEquals(1, current.authenticator.closes)
        current.authenticator.success()
        current.authenticator.failure(VaultFailureCode.DENIED)
        assertEquals(1, current.results.size)
        current.gate.reserveRemoval().close()
    }

    @Test fun promptFailuresRemainBoundedAndReleaseStorage() {
        val locked = AndroidVaultInventory(VaultInventoryState.LOCKED, AndroidVaultProfile.STRONGBOX)
        for (code in listOf(
            VaultFailureCode.CANCELLED,
            VaultFailureCode.UNAVAILABLE,
            VaultFailureCode.DENIED,
        )) {
            val current = fixture(locked)
            current.begin()
            current.scheduler.worker()
            current.authenticator.failure(code)
            assertFailure(code, current.results.single())
            assertEquals(1, current.authenticator.closes)
            current.gate.reserveOwner().close()
        }
    }

    @Test fun timeoutRetiresThePromptOnceAndAllowsAFreshOwner() {
        val locked = AndroidVaultInventory(VaultInventoryState.LOCKED, AndroidVaultProfile.STRONGBOX)
        val current = fixture(locked)
        current.begin()
        current.scheduler.worker()
        current.scheduler.timeout()
        assertFailure(VaultFailureCode.EXPIRED, current.results.single())
        assertEquals(1, current.authenticator.closes)
        current.scheduler.timeout()
        current.authenticator.success()
        assertEquals(1, current.results.size)
        current.gate.reserveOwner().close()
    }

    @Test fun changedRustOrForegroundEpochCannotCompleteTheAdmission() {
        val locked = AndroidVaultInventory(VaultInventoryState.LOCKED, AndroidVaultProfile.STRONGBOX)
        for (invalidate in listOf<(Fixture) -> Unit>(
            { it.admission.transition {} },
            { it.bumpEpoch() },
        )) {
            val current = fixture(locked, locked)
            current.begin()
            current.scheduler.worker()
            invalidate(current)
            current.authenticator.success()
            assertFailure(VaultFailureCode.INACTIVE, current.results.single())
            assertEquals(1, current.authenticator.closes)
            current.gate.reserveOwner().close()
        }
    }

    @Test fun inactiveStartNeverTakesStorageOrPrompts() {
        val current = fixture(AndroidVaultInventory(VaultInventoryState.LOCKED, AndroidVaultProfile.STRONGBOX))
        current.setForeground(false)
        current.begin()
        assertFailure(VaultFailureCode.INACTIVE, current.results.single())
        assertEquals(0, current.authenticator.calls)
        current.gate.reserveOwner().close()
    }

    @Test fun cleanupFaultRejectsBeforeInventoryOrPrompt() {
        val current = fixture(AndroidVaultInventory(VaultInventoryState.LOCKED, AndroidVaultProfile.STRONGBOX))
        current.gate.acquireObservation().use { it.block() }
        current.begin()
        assertFailure(VaultFailureCode.STORAGE, current.results.single())
        assertEquals(0, current.authenticator.calls)
    }
}
