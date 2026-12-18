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
        val workers = mutableListOf<() -> Unit>()
        override fun now() = time
        override fun requireMain() = Unit
        override fun worker(body: () -> Unit) { workers += body }
        override fun main(body: () -> Unit) { main += body }
        override fun timeout(milliseconds: Long, body: () -> Unit): AutoCloseable {
            val timer = Timer(time + milliseconds, body).also(timers::add)
            return AutoCloseable { timer.cancelled = true }
        }
        fun drainWorkers() { while (workers.isNotEmpty()) workers.removeAt(0).invoke() }
        fun drain() {
            while (workers.isNotEmpty() || main.isNotEmpty()) {
                drainWorkers()
                while (main.isNotEmpty()) main.removeAt(0).invoke()
            }
        }
    }

    /** Scripted stand-in for the Rust owner; its rule is tested in vault-mobile. */
    private class Machine {
        class Event(val code: Int, val now: Long, val safe: Boolean, val delay: Int, val epoch: Long)
        val events = mutableListOf<Event>()
        var answer: (Event) -> AutoLockDecision = { AutoLockDecision(false) }
        fun report(code: Int, now: Long, safe: Boolean, delay: Int, epoch: Long) =
            Event(code, now, safe, delay, epoch).also(events::add).let(answer)
        fun codes() = events.map { it.code }
    }

    private class Fixture(var delay: Int = 30) {
        val clock = Clock()
        val machine = Machine()
        var safe = true
        var unreadable = false
        var fences = 0
        var locks = 0
        val owner = AndroidAutoLockOwner({ if (unreadable) error("Unavailable setting") else delay },
            { safe }, clock, { { fences++; Unit } }, machine = machine::report)
        val activity = Any()
        init { owner.attach(activity) { locks++ }; owner.start(activity); machine.events.clear() }
        fun background() { owner.stop(activity) }
        fun lockOn(vararg codes: Int) { machine.answer = { AutoLockDecision(it.code in codes) } }
    }

    @Test fun lifecycleReportsEachEventWithTheSleepInclusiveClockAndCapturedPreference() {
        val f = Fixture(60); f.clock.time = 5_000
        f.owner.pause(); f.background(); assertFalse(f.owner.checkBeforeAdmission())
        f.clock.time = 6_000; f.owner.start(f.activity); f.owner.checkBeforeAdmission(AutoLockEvent.ACTIVE)
        assertEquals(listOf(AutoLockEvent.INACTIVE, AutoLockEvent.BACKGROUND, AutoLockEvent.ADMISSION,
            AutoLockEvent.ACTIVE, AutoLockEvent.ACTIVE), f.machine.codes())
        assertEquals(listOf(5_000L, 5_000L, 5_000L, 6_000L, 6_000L), f.machine.events.map { it.now })
        assertEquals(60, f.machine.events[1].delay)
        assertTrue(f.machine.events.all { it.safe })
        assertEquals(0, f.fences)
    }

    @Test fun unreadableOrInvalidPreferenceAndUnknownDeviceSafetyAreReportedForRustToLock() {
        for ((unreadable, delay, expected) in listOf(Triple(true, 30, -1), Triple(false, 31, 31))) {
            val f = Fixture(delay); f.unreadable = unreadable; f.background()
            assertEquals(expected, f.machine.events.single().delay)
        }
        val f = Fixture()
        val owner = AndroidAutoLockOwner({ 30 }, { error("Unavailable power state") }, f.clock, { {} }, machine = f.machine::report)
        owner.checkBeforeAdmission()
        assertFalse(f.machine.events.single().safe)
    }

    @Test fun backgroundGraceRetainsSelectionButNeverAdmitsPrivateWork() {
        val f = Fixture(60)
        assertTrue(f.owner.checkBeforeAdmission())
        f.background()
        f.clock.time = 1
        assertFalse(f.owner.checkBeforeAdmission())
        assertEquals(0, f.fences); assertEquals(0, f.locks)
        f.owner.start(f.activity)
        assertTrue(f.owner.checkBeforeAdmission())
        assertEquals(0, f.fences)
    }

    @Test fun aLockAnswerClosesAdmissionOnceBeforeDeferredFenceAndDelivery() {
        val f = Fixture(); f.lockOn(AutoLockEvent.ADMISSION, AutoLockEvent.LOCK_NOW)
        assertFalse(f.owner.checkBeforeAdmission()); f.owner.lockImmediately(); assertFalse(f.owner.checkBeforeAdmission())
        assertEquals(0, f.fences); assertEquals(0, f.locks)
        f.lockOn(); assertFalse(f.owner.checkBeforeAdmission())
        f.clock.drain(); assertEquals(1, f.locks)
        f.lockOn(AutoLockEvent.ADMISSION, AutoLockEvent.LOCK_NOW)
        assertFalse(f.owner.checkBeforeAdmission()); f.clock.drain()
        assertEquals(1, f.fences); assertEquals(1, f.locks)
        f.lockOn(); assertTrue(f.owner.checkBeforeAdmission())
        f.lockOn(AutoLockEvent.ADMISSION); assertFalse(f.owner.checkBeforeAdmission()); f.clock.drain()
        assertEquals(2, f.fences); assertEquals(2, f.locks)
    }

    @Test fun returningAtExpiryStaysBlockedThroughDeliveryUntilRustClearsTheFence() {
        val clock = Clock()
        val selection = TestSessionDriver().selection()
        var expire = false
        val owner = AndroidAutoLockOwner({ 30 }, { true }, clock, selection::prepareFence,
            lockPending = selection::isDraining) { code, _, _, _, _ ->
            AutoLockDecision(expire && code == AutoLockEvent.ACTIVE)
        }
        val activity = Any()
        owner.attach(activity) {}
        owner.start(activity)
        owner.stop(activity)
        expire = true
        owner.start(activity)
        expire = false
        assertFalse(owner.checkBeforeAdmission(AutoLockEvent.ACTIVE))
        assertTrue(owner.blocked())
        clock.drainWorkers()
        assertFalse(owner.checkBeforeAdmission())
        clock.drain()
        assertFalse(owner.awaitingFence())
        assertFalse(owner.checkBeforeAdmission())
        assertTrue(owner.blocked())
        val lease = checkNotNull(selection.begin())
        assertFalse(owner.checkBeforeAdmission())
        assertTrue(selection.complete(lease, true))
        assertTrue(owner.checkBeforeAdmission(AutoLockEvent.ACTIVE))
        assertFalse(owner.blocked())
    }

    @Test fun aTimerAnswerSchedulesOneRecheckThatEchoesItsEpochAndReturnCancelsIt() {
        val f = Fixture()
        f.machine.answer = { if (it.code == AutoLockEvent.BACKGROUND) AutoLockDecision(false, 7, 30_000) else AutoLockDecision(false) }
        f.background(); val first = f.clock.timers.single(); assertEquals(30_000L, first.due)
        f.machine.answer = { AutoLockDecision(false, it.epoch, 1) }
        f.clock.time = 29_999; first.body()
        assertEquals(7L, f.machine.events.last().epoch); assertEquals(30_000L, f.clock.timers.last().due)
        f.lockOn(AutoLockEvent.TIMER); f.clock.time = 30_000; f.clock.timers.last().body(); f.clock.drain()
        assertEquals(1, f.fences); assertEquals(1, f.locks)
        val g = Fixture()
        g.machine.answer = { AutoLockDecision(false, 1, if (it.code == AutoLockEvent.BACKGROUND) 30_000 else 0) }
        g.background(); g.owner.start(g.activity)
        assertTrue(g.clock.timers.single().cancelled)
    }

    @Test fun repeatedStopsAndMultiWindowReportOneBackground() {
        val f = Fixture(); val other = Any()
        f.owner.attach(other) { f.locks++ }; f.owner.start(other); f.machine.events.clear()
        f.background(); assertTrue(f.machine.events.isEmpty())
        f.owner.stop(other); f.owner.stop(other); f.background()
        assertEquals(listOf(AutoLockEvent.BACKGROUND), f.machine.codes())
    }

    @Test fun screenOffFollowedByLifecycleStopDoesNotStartAnotherEpochOrLock() {
        val f = Fixture(); f.lockOn(AutoLockEvent.LOCK_NOW)
        f.owner.lockImmediately(); f.clock.drain()
        f.background(); f.background()
        assertEquals(listOf(AutoLockEvent.LOCK_NOW), f.machine.codes())
        assertEquals(1, f.fences); assertEquals(1, f.locks); assertTrue(f.clock.timers.isEmpty())
    }

    @Test fun aFailingOwnerFailsClosed() {
        val f = Fixture(); f.machine.answer = { error("Rust owner unavailable") }
        assertFalse(f.owner.checkBeforeAdmission()); f.clock.drain()
        assertEquals(1, f.fences); assertEquals(1, f.locks)
    }

    @Test fun expiredSelectionCannotStartANativeStoreUseWhileLockDeliveryIsQueued() {
        val clock = Clock(); val driver = TestSessionDriver(); val activity = Any()
        lateinit var owner: AndroidAutoLockOwner
        val admission = SessionSelection(driver, { 0L }, {}, { owner.checkBeforeAdmission() })
        owner = AndroidAutoLockOwner({ 30 }, { true }, clock, admission::prepareFence) { code, _, _, _, _ ->
            AutoLockDecision(code == AutoLockEvent.ADMISSION) }
        owner.attach(activity) {}; owner.start(activity); owner.stop(activity)
        owner.checkBeforeAdmission()
        assertEquals(VaultFailureCode.INACTIVE,
            assertThrows(VaultFailure::class.java) { admission.admit { fail("Expired selection admitted a protected read") } }.code)
        clock.drainWorkers()
        assertEquals(4, driver.call(SessionCommand.ADMISSION_BEGIN, 0, 0).status)
    }

    @Test fun aRetiredDeliveryCannotIssueALockAgainstAFreshNativeSelection() {
        val admission = TestSessionDriver().selection(); val clock = Clock(); var locks = 0; var expired = true
        val owner = AndroidAutoLockOwner({ 30 }, { true }, clock, admission::prepareFence) { code, _, _, _, _ ->
            AutoLockDecision(expired && code == AutoLockEvent.ADMISSION) }
        val activity = Any()
        owner.attach(activity) {
            if (admission.isDraining()) admission.begin()?.let { ticket ->
                admission.lockIfCurrent(ticket) { locks++; true }
                admission.complete(ticket, true)
            }
        }
        owner.start(activity); owner.stop(activity)
        owner.checkBeforeAdmission(); clock.drainWorkers(); assertTrue(admission.isDraining()); expired = false
        // Resume's existing lock retry drained this exact fence before a new unlock.
        val ticket = checkNotNull(admission.begin()); admission.complete(ticket, true)
        owner.start(activity); clock.drain(); assertEquals(0, locks)
    }

    @Test fun destructionOfOneWindowDoesNotLockAnotherButTheLastHostCannotOrphanADrain() {
        val f = Fixture(); val other = Any(); f.lockOn(AutoLockEvent.LOCK_NOW)
        f.owner.attach(other) {}; f.owner.start(other)
        assertFalse(f.owner.detach(f.activity)); assertEquals(0, f.fences)
        assertTrue(f.owner.detach(other)); assertEquals(0, f.fences)
        f.clock.drain(); assertEquals(1, f.fences)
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
