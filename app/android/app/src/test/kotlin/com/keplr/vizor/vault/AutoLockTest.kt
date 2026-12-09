package com.keplr.vizor.vault

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.nio.file.Files
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class AutoLockTest {
    @get:Rule val temporary = TemporaryFolder()

    private class Clock : VaultScheduler {
        var time = 0L
        class Timer(val due: Long, val body: () -> Unit) { var cancelled = false }
        val timers = mutableListOf<Timer>()
        val main = mutableListOf<() -> Unit>()
        override fun now() = time
        override fun requireMain() = Unit
        override fun worker(body: () -> Unit) = error("No protected worker")
        override fun main(body: () -> Unit) { main += body }
        override fun timeout(milliseconds: Long, body: () -> Unit): AutoCloseable {
            val timer = Timer(time + milliseconds, body).also(timers::add)
            return AutoCloseable { timer.cancelled = true }
        }
        fun drain() { while (main.isNotEmpty()) main.removeAt(0).invoke() }
    }

    private class Fixture(var delay: Int = 30) {
        val clock = Clock()
        var safe = true
        var unreadable = false
        var fences = 0
        var locks = 0
        val owner = AndroidAutoLockOwner({ if (unreadable) error("Unavailable setting") else delay },
            { safe }, clock, { fences++ })
        val activity = Any()
        init { owner.attach(activity) { locks++ }; owner.start(activity) }
        fun background() { owner.stop(activity) }
    }

    @Test fun deadlineIsInclusiveAndAHandlerNeverDefinesTheClock() {
        for (seconds in listOf(30, 60)) {
            val f = Fixture(seconds); f.background()
            f.clock.time = seconds * 1_000L - 1
            f.owner.checkBeforeAdmission(); assertEquals(0, f.fences)
            f.clock.time++ // The scheduled callback has not run: models OS suspension.
            f.owner.checkBeforeAdmission(); assertEquals(1, f.fences)
            assertEquals(0, f.locks) // Admission closes before queued lock/drain.
            f.clock.drain(); assertEquals(1, f.locks)
        }
    }

    @Test fun backgroundGraceRetainsSelectionButNeverAdmitsPrivateWork() {
        val f = Fixture(60)
        assertTrue(f.owner.checkBeforeAdmission())
        f.background()
        f.clock.time = 1
        assertFalse(f.owner.checkBeforeAdmission())
        assertEquals(0, f.fences)
        assertEquals(0, f.locks)
        f.owner.start(f.activity)
        assertTrue(f.owner.checkBeforeAdmission())
        assertEquals(0, f.fences)
    }

    @Test fun immediateAndUnavailablePreferencesNeverGrantGrace() {
        for (bad in listOf(false, true)) {
            val f = Fixture(0); f.unreadable = bad; f.background()
            assertEquals(1, f.fences); assertTrue(f.clock.timers.isEmpty())
            f.clock.drain(); assertEquals(1, f.locks)
        }
        val invalid = Fixture(31); invalid.background(); assertEquals(1, invalid.fences)
    }

    @Test fun returningAt29999CancelsOnlyThatEpochAndStaleCallbackCannotLockTheNext() {
        val f = Fixture(); f.background()
        val old = f.clock.timers.single()
        f.clock.time = 29_999; f.owner.start(f.activity)
        assertTrue(old.cancelled)
        f.clock.time = 30_000; old.body(); f.clock.drain()
        assertEquals(0, f.fences); assertEquals(0, f.locks)
        f.background(); assertEquals(60_000L, f.clock.timers.last().due)
        old.body(); f.clock.drain(); assertEquals(0, f.locks)
    }

    @Test fun returnAtExpiryFencesBeforeForegroundAdmissionEvenWithoutTimerDelivery() {
        val f = Fixture(); f.background(); f.clock.time = 30_000
        f.owner.start(f.activity)
        assertEquals(1, f.fences)
        f.clock.drain(); assertEquals(1, f.locks)
    }

    @Test fun expiredSelectionCannotStartANativeStoreUseWhileLockDeliveryIsQueued() {
        val clock = Clock(); val admission = WalletLockAdmission(); val activity = Any()
        val owner = AndroidAutoLockOwner({ 30 }, { true }, clock, admission::fence)
        owner.attach(activity) {}; owner.start(activity); owner.stop(activity)
        clock.time = 30_000; owner.checkBeforeAdmission()
        assertEquals(VaultFailureCode.BUSY,
            assertThrows(VaultFailure::class.java) { admission.admit { fail("Expired selection admitted a protected read") } }.code)
    }

    @Test fun repeatedStopsAndMultiWindowProduceOneBackgroundDeadline() {
        val f = Fixture(); val other = Any()
        f.owner.attach(other) { f.locks++ }; f.owner.start(other)
        f.background(); f.clock.time = 10_000
        assertTrue(f.clock.timers.isEmpty())
        f.owner.stop(other); assertEquals(40_000L, f.clock.timers.single().due)
        f.clock.time = 20_000; f.owner.stop(other); f.background()
        assertEquals(1, f.clock.timers.size)
        f.clock.time = 40_000; f.clock.timers.single().body(); f.clock.drain()
        assertEquals(1, f.fences); assertEquals(1, f.locks)
    }

    @Test fun deviceLockDuringGraceAndDuplicateSignalsLockOnce() {
        val f = Fixture(60); f.background(); val stale = f.clock.timers.single()
        f.clock.time = 1; f.safe = false
        f.owner.checkBeforeAdmission(); f.owner.lockImmediately(); f.owner.checkBeforeAdmission()
        f.clock.drain(); assertEquals(1, f.fences); assertEquals(1, f.locks)
        stale.body(); f.clock.drain(); assertEquals(1, f.locks)
    }

    @Test fun screenOffFollowedByLifecycleStopDoesNotStartAnotherEpochOrLock() {
        val f = Fixture(); f.safe = false
        f.owner.lockImmediately(); f.clock.drain()
        f.background(); f.background(); f.owner.checkBeforeAdmission(); f.clock.drain()
        assertEquals(1, f.fences); assertEquals(1, f.locks); assertTrue(f.clock.timers.isEmpty())
    }

    @Test fun stillLockedDeviceRejectsEveryAdmissionAfterItsFirstLockHasDrained() {
        val f = Fixture(); f.safe = false
        assertFalse(f.owner.checkBeforeAdmission()); f.clock.drain()
        assertFalse(f.owner.checkBeforeAdmission())
        assertFalse(f.owner.checkBeforeAdmission())
        assertEquals(1, f.fences); assertEquals(1, f.locks)
        f.safe = true
        assertTrue(f.owner.checkBeforeAdmission())
    }

    @Test fun deviceLockOnResumeAndClockCheckedBeforeNativeStoreAdmission() {
        val f = Fixture(); f.background(); f.safe = false
        f.owner.start(f.activity); f.clock.drain(); assertEquals(1, f.locks)
        f.safe = true; f.owner.checkBeforeAdmission()
        f.safe = false; f.owner.checkBeforeAdmission(); f.clock.drain()
        assertEquals(2, f.locks)
    }

    @Test fun changedPreferenceIsCapturedOnlyForTheNextBackground() {
        val f = Fixture(); f.background(); f.delay = 60
        assertEquals(30_000L, f.clock.timers.single().due)
        f.clock.time = 1; f.owner.start(f.activity); f.background()
        assertEquals(60_001L, f.clock.timers.last().due)
    }

    @Test fun anEarlyScheduledCallbackRechecksRatherThanLockingEarly() {
        val f = Fixture(); f.background(); f.clock.time = 100
        f.clock.timers.single().body(); f.clock.drain(); assertEquals(0, f.locks)
        assertEquals(30_000L, f.clock.timers.last().due)
    }

    @Test fun aRetiredDeliveryCannotIssueALockAgainstAFreshNativeSelection() {
        val admission = WalletLockAdmission(); val clock = Clock(); var locks = 0
        val owner = AndroidAutoLockOwner({ 30 }, { true }, clock, admission::fence)
        val activity = Any()
        owner.attach(activity) {
            if (admission.isDraining()) admission.begin()?.let { ticket ->
                admission.lockIfCurrent(ticket) { locks++; true }
                admission.complete(ticket, true)
            }
        }
        owner.start(activity); owner.stop(activity); clock.time = 30_000
        owner.checkBeforeAdmission(); assertTrue(admission.isDraining())
        // Resume's existing lock retry drained this exact fence before a new unlock.
        val ticket = checkNotNull(admission.begin()); admission.complete(ticket, true)
        owner.start(activity); clock.drain(); assertEquals(0, locks)
    }

    @Test fun destructionOfOneWindowDoesNotLockAnotherButTheLastHostCannotOrphanADrain() {
        val f = Fixture(); val other = Any()
        f.owner.attach(other) {}; f.owner.start(other)
        assertFalse(f.owner.detach(f.activity)); assertEquals(0, f.fences)
        assertTrue(f.owner.detach(other)); assertEquals(1, f.fences)
    }

    @Test fun onlyCanonicalPreferenceRecordsRoundTripAndAbsenceMeans30() {
        val directory = temporary.root.toPath().resolve("presentation")
        val store = AndroidVaultPresentationStore(directory)
        assertEquals(30, store.readAutoLockDelay())
        for (delay in listOf(0, 30, 60)) {
            assertEquals(delay, store.writeAutoLockDelay(delay))
            assertEquals(delay, AndroidVaultPresentationStore(directory).readAutoLockDelay())
        }
        for (bytes in listOf(byteArrayOf(), "VZAUTO1".encodeToByteArray() + 31.toByte(), ByteArray(9), "INVALID!".encodeToByteArray())) {
            Files.write(directory.resolve("auto-lock.v1"), bytes)
            assertThrows(VaultPresentationStorageException::class.java) { store.readAutoLockDelay() }
        }
    }

    @Test fun symlinksAndNonDirectoriesAreNotFreshInstallDefaults() {
        val target = temporary.newFolder("actual").toPath()
        val link = temporary.root.toPath().resolve("link")
        Files.createSymbolicLink(link, target)
        assertThrows(VaultPresentationStorageException::class.java) { AndroidVaultPresentationStore(link).readAutoLockDelay() }
        val parent = temporary.newFile("file").toPath()
        assertThrows(VaultPresentationStorageException::class.java) { AndroidVaultPresentationStore(parent).readAutoLockDelay() }
        val store = AndroidVaultPresentationStore(target)
        Files.createSymbolicLink(target.resolve("auto-lock.v1"), parent)
        assertThrows(VaultPresentationStorageException::class.java) { store.readAutoLockDelay() }
    }

    @Test fun aFailedNativePreferenceWriteDoesNotPoisonTheNextRead() {
        val valid = AndroidVaultPresentationStore(temporary.newFolder("valid").toPath())
        val invalid = AndroidVaultPresentationStore(temporary.newFile("not-a-directory").toPath())
        try {
            assertThrows(VaultPresentationStorageException::class.java) { AndroidAutoLock.write(invalid, 60) }
            assertEquals(30, AndroidAutoLock.read(valid))
            assertEquals(0, AndroidAutoLock.write(valid, 0))
            assertEquals(0, AndroidAutoLock.read(valid))
        } finally { AndroidAutoLock.write(valid, 30) }
    }

    @Test fun repairedAutoLockFileIsReadAgainWithoutASettingsWrite() {
        val directory = temporary.newFolder("retry-read").toPath()
        val store = AndroidVaultPresentationStore(directory)
        val record = directory.resolve("auto-lock.v1")
        Files.write(record, byteArrayOf(1, 2, 3))
        assertThrows(VaultPresentationStorageException::class.java) { AndroidAutoLock.read(store) }
        Files.delete(record)
        assertEquals(30, AndroidAutoLock.read(store))
    }

    private class Reply : MethodChannel.Result {
        var value: Any? = null
        var error: String? = null
        override fun success(result: Any?) { value = result }
        override fun error(code: String, message: String?, details: Any?) { error = code }
        override fun notImplemented() = error("Unexpected method")
    }

    @Test fun settingsWireRejectsNonIntegerOrExpandedRequestsAndUsesNativeReadback() {
        var saved = 30; var writes = 0; var failures = 0
        val settings = AndroidAutoLockSettings({ saved }, { saved = it; writes++; saved }, { true }, { failures++ })
        fun call(method: String, fields: Any?) = Reply().also { assertTrue(settings.handle(MethodCall(method, fields), it)) }
        assertEquals(mapOf("version" to 1, "delaySeconds" to 30), call("autoLockRead", mapOf("version" to 1)).value)
        for (delay in listOf(0, 30, 60)) assertEquals(mapOf("version" to 1, "delaySeconds" to delay),
            call("autoLockSet", mapOf("version" to 1, "delaySeconds" to delay)).value)
        for (value in listOf(true, 30.0, 30L, -1, 1, 120, "30", null)) {
            assertEquals("invalid_argument", call("autoLockSet", mapOf("version" to 1, "delaySeconds" to value)).error)
        }
        assertEquals("invalid_argument", call("autoLockRead", mapOf("version" to 1, "extra" to 0)).error)
        assertEquals("invalid_argument", call("autoLockRead", mapOf("version" to 1L)).error)
        assertEquals("invalid_argument", call("autoLockSet", mapOf("version" to 1, "delaySeconds" to 30, "extra" to 0)).error)
        assertEquals(3, writes); assertEquals(0, failures)
    }

    @Test fun settingsReadAndWriteFailuresRequestImmediateLockAndNeverReport30() {
        var locks = 0
        val settings = AndroidAutoLockSettings({ throw VaultPresentationStorageException() },
            { throw VaultPresentationStorageException() }, { true }, { locks++ })
        for (method in listOf("autoLockRead", "autoLockSet")) {
            val reply = Reply()
            val fields = if (method == "autoLockRead") mapOf("version" to 1) else mapOf("version" to 1, "delaySeconds" to 60)
            assertTrue(settings.handle(MethodCall(method, fields), reply))
            assertEquals("auto_lock_unavailable", reply.error); assertNull(reply.value)
        }
        assertEquals(2, locks)
    }

    @Test fun publicSettingReadNeedsNoPrivateAdmissionButInactiveWritesLockAndFail() {
        var writes = 0; var locks = 0
        val settings = AndroidAutoLockSettings({ 30 }, { writes++; it }, { false }, { locks++ })
        val read = Reply(); settings.handle(MethodCall("autoLockRead", mapOf("version" to 1)), read)
        assertEquals(mapOf("version" to 1, "delaySeconds" to 30), read.value)
        val write = Reply(); settings.handle(MethodCall("autoLockSet", mapOf("version" to 1, "delaySeconds" to 60)), write)
        assertEquals("auto_lock_unavailable", write.error); assertEquals(0, writes); assertEquals(1, locks)
    }
}
