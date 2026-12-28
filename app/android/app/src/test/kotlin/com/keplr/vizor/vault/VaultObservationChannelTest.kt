package com.keplr.vizor.vault

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executor
import org.junit.Assert.*
import org.junit.Test

class VaultObservationChannelTest {
    private class Queue : Executor {
        private val pending = ArrayDeque<Runnable>()
        override fun execute(command: Runnable) { pending.addLast(command) }
        fun step() = pending.removeFirst().run()
        fun empty() = pending.isEmpty()
    }

    private class Fixture(val privacy: (PrivacyInventory) -> Unit = {}) : MethodChannel.Result {
        val admission = AndroidRustAdmission()
        val storage = AndroidVaultStorageGate()
        val worker = Queue()
        val ui = Queue()
        val events = mutableListOf<String>()
        var foreground = true
        var busy = false
        var state = VaultInventoryState.EMPTY
        var fail = false
        var capacityFailure: Exception? = null
        var inspectionThread: Thread? = null
        var value: Any? = null
        var error: String? = null
        var message: String? = null

        val channel = VaultObservationChannel(
            admission, storage, worker, ui,
            refusal = { facts ->
                if (storage.hasCleanupFault) VaultFailureCode.STORAGE
                else if (!foreground || facts == AdmissionFact.STALE) VaultFailureCode.INACTIVE
                else if (busy) VaultFailureCode.BUSY else null
            },
            inventory = {
                inspectionThread = Thread.currentThread()
                events += "inspect"
                check(!fail)
                AndroidVaultInventory(state)
            },
            capacity = { events += "inspect"; capacityFailure?.let { throw it }; false },
            capabilities = { events += "probe"; check(!fail); mapOf("status" to "sample") },
            observePrivacy = { privacy(it); events += "privacy:$it" },
            inventoryReply = { events += "encode"; it.wire() },
            acknowledge = { if (it == "sample") mapOf("status" to "acknowledged") else null },
        )
        fun dispatch(method: String, args: Any? = null) = channel.handle(MethodCall(method, args), this)
        override fun success(result: Any?) { events += "success"; value = result }
        override fun error(code: String, message: String?, details: Any?) {
            events += "error"
            error = code
            this.message = message
        }
        override fun notImplemented() = fail("Unexpected response")
    }

    private val observations = listOf("vaultInventory", "vaultCapacityReached")

    @Test fun coldInventoryRequiresResumeAndFocusBeforeOneActivationAndFreshPrivacyFrame() {
        val f = Fixture().apply { foreground = false }
        val window = WindowActivity()
        val frames = mutableListOf<AppPrivacyTuple>()
        val gate = AppPrivacyCoverGate(TestPrivacyDriver(deferred = true), { false }, {}, {}, frames::add)
        gate.attach()
        val initial = frames.single()
        fun activate() {
            f.events += "active"
            f.foreground = true
            gate.requireProtection(force = true)
            f.channel.readPrivacyInventory { gate.observeInventory(checkNotNull(it)) }
        }
        fun ready(frame: AppPrivacyTuple) = gate.ready(frame, { true },
            { window.focused && f.foreground }, { true }, { false }).fields()["status"]

        window.resume(::activate)
        f.dispatch("vaultInventory")
        assertEquals("vault_inactive", f.error)
        assertEquals(listOf("error"), f.events)
        assertTrue(f.worker.empty())
        assertEquals("unsafe", ready(initial))
        assertTrue(gate.held)

        frames.clear()
        repeat(2) { window.focus(true, ::activate, { fail("Unexpected deactivation") }) }
        assertEquals(listOf("error", "active"), f.events)
        val deferred = frames.single()
        assertEquals("unsafe", ready(deferred))
        val worker = Thread { f.worker.step() }
        worker.start()
        worker.join()
        assertSame(worker, f.inspectionThread)
        assertTrue(gate.held)
        f.ui.step()
        assertEquals(AppPrivacyState.EMPTY, frames.last().state)
        assertEquals("stale", ready(deferred))
        assertEquals("released", ready(frames.last()))
        f.dispatch("vaultInventory")
        f.worker.step()
        f.ui.step()
        assertEquals(listOf("error", "active", "inspect", "inspect", "privacy:EMPTY", "encode", "success"), f.events)
    }

    @Test fun initialPrivacyDiscardsStaleObservationsAndReportsStorageFailuresAsUnavailable() {
        for (invalidate in listOf<(Fixture) -> Unit>(
            { it.admission.transition {} }, { it.storage.reserveOwner().close() },
            { it.foreground = false }, { it.busy = true },
        )) {
            val f = Fixture()
            val delivered = mutableListOf<PrivacyInventory?>()
            f.channel.readPrivacyInventory { delivered.add(it) }
            f.worker.step()
            invalidate(f)
            f.ui.step()
            assertNull(delivered.single())
        }
        val f = Fixture().apply { fail = true }
        val delivered = mutableListOf<PrivacyInventory?>()
        f.channel.readPrivacyInventory { delivered.add(it) }
        f.worker.step()
        assertTrue(delivered.isEmpty())
        f.ui.step()
        assertEquals(PrivacyInventory.UNAVAILABLE, delivered.single())
        f.storage.block()
        f.channel.readPrivacyInventory { delivered.add(it) }
        assertEquals(listOf(PrivacyInventory.UNAVAILABLE, PrivacyInventory.UNAVAILABLE), delivered)
        assertTrue(f.worker.empty())
    }

    @Test fun completedSetupThenInventoryAndEntryKeepThePublicFrame() {
        val driver = TestPrivacyDriver(AppPrivacyState.EMPTY)
        val frames = mutableListOf<AppPrivacyTuple>()
        var installs = 0
        val gate = AppPrivacyCoverGate(driver, { false }, { installs++ }, {}, frames::add)
        gate.attach()
        val initial = frames.single()
        gate.ready(initial, { true }, { true }, { true }, { false })
        val before = installs
        val f = Fixture { gate.observeInventory(it) }
        f.state = VaultInventoryState.LOCKED
        gate.testOperationSettlement(AppPrivacyState.OPEN, true)
        f.dispatch("vaultInventory")
        f.worker.step()
        f.ui.step()
        assertEquals(listOf("inspect", "privacy:OCCUPIED", "encode", "success"), f.events)
        gate.testOperationSettlement(AppPrivacyState.OPEN, true)
        assertEquals(initial.copy(state = AppPrivacyState.OPEN), gate.current)
        assertFalse(gate.held)
        assertEquals(before, installs)
        assertEquals(listOf(initial), frames)
    }

    @Test fun privacyIsObservedBeforeEncodingAndDeliveryForEveryInventoryState() {
        for (state in VaultInventoryState.entries) {
            val f = Fixture()
            f.state = state
            assertTrue(f.dispatch("vaultInventory"))
            assertTrue(f.events.isEmpty())
            f.worker.step()
            assertEquals(listOf("inspect"), f.events)
            f.ui.step()
            val privacy = when (state) {
                VaultInventoryState.EMPTY -> "EMPTY"
                VaultInventoryState.LOCKED -> "OCCUPIED"
                else -> "UNAVAILABLE"
            }
            assertEquals(listOf("inspect", "privacy:$privacy", "encode", "success"), f.events)
            assertEquals(AndroidVaultInventory(state).wire(), f.value)
        }
    }

    @Test fun argumentsThenCleanupThenBusyTakePrecedenceWithoutScheduling() {
        for (method in observations) {
            val f = Fixture()
            f.busy = true
            f.dispatch(method)
            assertEquals("vault_busy", f.error)
            f.foreground = false
            f.dispatch(method)
            assertEquals("Rust's code crosses unchanged", "vault_inactive", f.error)
            f.storage.block()
            f.dispatch(method)
            assertEquals("vault_storage", f.error)
            f.dispatch(method, false)
            assertEquals("invalid_argument", f.error)
            assertTrue(f.worker.empty())
            assertTrue(f.ui.empty())
        }
    }

    @Test fun staleRustOrStorageGenerationCannotPublishAfterWorkerReturns() {
        val invalidate = listOf<Pair<String, (Fixture) -> Unit>>(
            "vault_inactive" to { it.admission.transition {} },
            "vault_inactive" to { it.storage.reserveOwner().close() },
            "vault_inactive" to { it.foreground = false },
            "vault_busy" to { it.busy = true },
            // A Lock that drained meanwhile interrupted the read; what is busy after it did not.
            "vault_inactive" to { it.admission.transition {}; it.busy = true },
        )
        for (method in observations) for ((code, change) in invalidate) {
            val f = Fixture()
            f.dispatch(method)
            f.worker.step()
            change(f)
            f.ui.step()
            assertEquals(listOf("inspect", "error"), f.events)
            assertEquals(code, f.error)
            assertNull(f.value)
        }
    }

    @Test fun missingStorageTicketCannotBecomeValidWhenTheOwnerCloses() {
        for (method in observations) {
            val f = Fixture()
            val owner = f.storage.reserveOwner()
            f.dispatch(method)
            owner.close()
            f.worker.step()
            f.ui.step()
            assertEquals("vault_inactive", f.error)
            assertEquals(listOf("inspect", "error"), f.events)
        }
    }

    @Test fun cleanupFailureWinsEvenAfterForegroundLoss() {
        for (method in observations) {
            val f = Fixture()
            f.dispatch(method)
            f.worker.step()
            f.foreground = false
            f.storage.block()
            f.ui.step()
            assertEquals("vault_storage", f.error)
            assertEquals("Custody cleanup was not confirmed.", f.message)
            assertEquals(listOf("inspect", "error"), f.events)
        }
    }

    @Test fun capacityKeepsFalseDistinctFromFailureAndDoesNotUpdatePrivacy() {
        val f = Fixture()
        f.dispatch("vaultCapacityReached")
        f.worker.step()
        f.ui.step()
        assertEquals(false, f.value)
        assertEquals(listOf("inspect", "success"), f.events)
    }

    @Test fun capacityPreservesClassifiedFailuresAndDefaultsUnknownErrorsToStorage() {
        for ((failure, code) in listOf(
            VaultFailure(VaultFailureCode.UNAVAILABLE) to "vault_unavailable",
            VaultFailure(VaultFailureCode.CUSTODY_MISSING) to "vault_custody_missing",
            VaultFailure(VaultFailureCode.STORAGE) to "vault_storage",
            IllegalStateException() to "vault_storage",
        )) {
            val f = Fixture()
            f.capacityFailure = failure
            f.dispatch("vaultCapacityReached")
            f.worker.step()
            f.ui.step()
            assertEquals(code, f.error)
            assertEquals("Vault capacity is unavailable.", f.message)
            assertEquals(listOf("inspect", "error"), f.events)
        }
    }

    @Test fun capabilityFailureIsAnUnverifiedResponseAndDoesNotClaimPhysicalValidation() {
        for (invalid in listOf(true, false)) {
            val f = Fixture()
            f.fail = true
            f.dispatch("probeCapabilities", if (invalid) 1 else null)
            if (!invalid) {
                f.worker.step()
                assertNull(f.value)
                f.ui.step()
            }
            assertTrue(f.worker.empty())
            val response = f.value as Map<*, *>
            assertEquals("unverified", response["status"])
            assertEquals(false, response["physicalValidation"])
            assertEquals(2, (response["profiles"] as List<*>).size)
            assertNull(f.error)
        }
    }

    @Test fun interruptionAckIsSynchronousAndDoesNotClaimViewingOrAddition() {
        val f = Fixture()
        assertFalse(f.dispatch("vaultInspect"))
        assertFalse(f.dispatch("beginWalletAddition"))
        assertTrue(f.events.isEmpty())
        assertTrue(f.dispatch("acknowledgeSetupInterruption", "sample"))
        assertEquals(mapOf("status" to "acknowledged"), f.value)
        f.dispatch("acknowledgeSetupInterruption")
        assertEquals("invalid_argument", f.error)
        assertTrue(f.worker.empty())
    }
}
