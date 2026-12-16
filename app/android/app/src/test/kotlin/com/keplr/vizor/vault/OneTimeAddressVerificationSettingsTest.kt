package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test

class OneTimeAddressVerificationSettingsTest {
    private class Store : ExperimentalPreferenceStore {
        var value = false
        var pending = false
        var readFailure = false
        var reads = 0
        var failAt: String? = null
        var onBegin: () -> Unit = {}
        var durability = PresentationCommitDurability.CONFIRMED
        val writes = mutableListOf<Boolean>()
        override fun read(): Boolean {
            reads++
            check(!pending && !readFailure)
            return value
        }
        override fun begin() { onBegin(); check(failAt != "begin"); pending = true }
        override fun write(enabled: Boolean): Boolean {
            check(pending)
            value = enabled
            writes += enabled
            check(failAt != "write")
            return value
        }
        override fun commit(): PresentationCommitDurability {
            check(failAt != "unlink")
            pending = false
            return durability
        }
    }

    private class Fixture {
        val store = Store()
        val admission = AndroidRustAdmission()
        var idle = true
        var native = false
        var reject: Int? = null
        var rejectOn = false
        val publications = mutableListOf<Int>()
        val processState = ExperimentalSettings.State()
        fun settings(state: ExperimentalSettings.State = processState) =
            ExperimentalSettings(store, admission, { idle },
                VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_SETTING_UNAVAILABLE, state) {
            publications += it
            val status = reject ?: if (rejectOn && it == 1) 9 else 0
            if (status == 0) native = it == 1
            status
        }
    }

    private fun failure(code: VaultFailureCode, body: () -> Unit) {
        try { body(); fail("setting unexpectedly succeeded") }
        catch (failure: VaultFailure) { assertEquals(code, failure.code) }
    }

    @Test fun coldDefaultOffAndSuccessfulEnableSurviveReload() {
        val f = Fixture()
        val settings = f.settings()
        assertFalse(settings.read())
        assertTrue(settings.set(true))
        assertTrue(f.native)
        assertFalse(f.store.pending)
        assertTrue(f.settings(ExperimentalSettings.State()).read())
        assertEquals(listOf(0, 0, 1, 1), f.publications)
    }

    @Test fun requestAdmissionRetriesAFailedStartupPublication() {
        val f = Fixture(); f.store.value = true; f.reject = 9
        val settings = f.settings()
        assertFalse(experimentalSettingsAdmitStart(settings))
        assertFalse(f.native)
        f.reject = null
        assertTrue(experimentalSettingsAdmitStart(settings))
        assertTrue(settings.read())
        assertTrue(f.native)
        assertEquals(listOf(1, 1), f.publications)
    }

    @Test fun platformBusyPreservesAcknowledgedOnAndStandardTicket() {
        val f = Fixture(); f.store.value = true
        val settings = f.settings(); assertTrue(settings.read())
        val ticket = f.admission.ticket()
        f.idle = false
        failure(VaultFailureCode.BUSY) { settings.set(false) }
        assertTrue(settings.read())
        assertTrue(f.native)
        assertTrue(f.admission.isCurrent(ticket))
        assertEquals(listOf(1), f.publications)
        assertTrue(f.store.writes.isEmpty())
    }

    @Test fun nativeBusyPreservesAcknowledgedOnWithoutPersistenceOrTicketRevocation() {
        val f = Fixture(); f.store.value = true
        val settings = f.settings(); assertTrue(settings.read())
        val ticket = f.admission.ticket(); f.reject = 4
        failure(VaultFailureCode.BUSY) { settings.set(false) }
        assertTrue(settings.read()); assertTrue(f.native)
        assertTrue(f.admission.isCurrent(ticket)); assertTrue(f.store.writes.isEmpty())
        assertFalse(f.store.pending)
    }

    @Test fun malformedStoreIsSettingScopedAndLeavesStandardAdmissionReady() {
        val f = Fixture(); f.store.readFailure = true
        val settings = f.settings()
        assertTrue(settings.bootstrap()); assertFalse(f.native)
        failure(VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_SETTING_UNAVAILABLE) { settings.read() }
        assertTrue(settings.bootstrap())
        assertEquals(listOf(0), f.publications)
    }

    @Test fun interruptedOnWriteAndFailedUnlinkRemainOffAcrossColdBootstrap() {
        for (point in listOf("write", "unlink")) {
            val f = Fixture(); val settings = f.settings()
            assertFalse(settings.read()); f.store.failAt = point
            failure(VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_SETTING_UNAVAILABLE) { settings.set(true) }
            assertFalse(f.native); assertTrue(f.store.pending); assertTrue(f.store.value)
            val cold = f.settings(ExperimentalSettings.State()); assertTrue(cold.bootstrap()); assertFalse(f.native)
            failure(VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_SETTING_UNAVAILABLE) { cold.read() }
        }
    }

    @Test fun rejectedNativeOnLeavesPendingAndCannotRepublishAfterRestart() {
        val f = Fixture(); val settings = f.settings(); assertFalse(settings.read())
        f.rejectOn = true
        failure(VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_SETTING_UNAVAILABLE) { settings.set(true) }
        assertTrue(f.store.pending); assertFalse(f.native)
        assertTrue(f.settings(ExperimentalSettings.State()).bootstrap()); assertFalse(f.native)
    }

    @Test fun unlinkSuccessWithUncertainDurabilityAcknowledgesActualOn() {
        val f = Fixture(); f.store.durability = PresentationCommitDurability.UNCERTAIN
        val settings = f.settings()
        assertTrue(settings.set(true)); assertTrue(settings.read())
        assertTrue(f.native); assertFalse(f.store.pending)
    }

    @Test fun explicitRetryRecoversPendingWithoutAutomaticOnRetry() {
        val f = Fixture(); val settings = f.settings(); f.store.failAt = "write"
        failure(VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_SETTING_UNAVAILABLE) { settings.set(true) }
        f.store.failAt = null
        assertFalse(settings.set(false)); assertFalse(settings.read()); assertFalse(f.native)
        assertFalse(f.store.pending)
    }

    @Test fun markerCreationFailureKeepsRuntimeOffButPreservesPriorDurableAcknowledgement() {
        val f = Fixture(); f.store.value = true
        val settings = f.settings(); assertTrue(settings.read()); f.store.failAt = "begin"
        failure(VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_SETTING_UNAVAILABLE) { settings.set(false) }
        assertFalse(f.native); assertFalse(f.store.pending); assertTrue(f.store.writes.isEmpty())
        failure(VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_SETTING_UNAVAILABLE) { settings.read() }
        assertFalse(f.native)
        failure(VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_SETTING_UNAVAILABLE) { f.settings().read() }
        assertFalse(f.native)
        assertTrue(f.settings(ExperimentalSettings.State()).read()); assertTrue(f.native)
    }

    @Test fun disabledProductPacketKeepsDedicatedCodeAndErasesBuffer() {
        val packet = java.nio.ByteBuffer.allocate(4).putInt(21).array()
        failure(VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED) {
            consumeNativeProductPacket(packet, 128 * 1024)
        }
        assertTrue(packet.all { it == 0.toByte() })
        assertEquals(VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED, unifiedFailure(21))
    }

    @Test fun recreatedCoordinatorRetriesOnlyOffAfterFaultConfirmationFailure() {
        val f = Fixture(); f.store.value = true
        val settings = f.settings(); assertTrue(settings.read())
        f.store.failAt = "begin"
        f.store.onBegin = { f.reject = 9 }
        failure(VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_SETTING_UNAVAILABLE) { settings.set(false) }
        assertFalse(f.processState.initialized)
        assertTrue(f.processState.unavailable)
        assertTrue(f.store.value); assertFalse(f.store.pending)

        f.reject = null
        val recreated = f.settings()
        assertTrue(recreated.bootstrap())
        failure(VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_SETTING_UNAVAILABLE) { recreated.read() }
        assertFalse(f.native)
        assertEquals(1, f.store.reads)
        assertTrue(f.store.writes.isEmpty())
        assertEquals(listOf(1, 0, 0, 0), f.publications)

        f.store.failAt = null; f.store.onBegin = {}
        assertTrue(recreated.set(true))
        assertTrue(f.native); assertTrue(recreated.read())
        assertEquals(1, f.store.reads)
    }

    @Test fun failedOffConfirmationNeverStartsPersistentMutation() {
        val f = Fixture(); f.store.value = true
        val settings = f.settings(); assertTrue(settings.read()); f.reject = 9
        failure(VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_SETTING_UNAVAILABLE) { settings.set(false) }
        assertTrue(f.native); assertTrue(f.store.writes.isEmpty()); assertFalse(f.store.pending)
    }
}
