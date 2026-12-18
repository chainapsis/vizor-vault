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

    private class Event(val code: Int, val now: Long, val facts: Int, val arg: Long)

    /** The production driver over a scripted Rust owner, whose rules vault-mobile tests. */
    private class Fixture(var delay: Int = 30) : AndroidLifecycleDriver.Host {
        val clock = Clock()
        var safe = true
        var unreadable = false
        val events = mutableListOf<Event>()
        val effects = mutableListOf<Int>()
        var answer: (Event) -> LifecycleResult = { LifecycleResult(flags = LifecycleFlag.ADMITTED) }
        val owner = AndroidLifecycleDriver({ if (unreadable) error("Unavailable setting") else delay }, { safe }, clock) {
            code, now, facts, arg -> Event(code, now, facts, arg).also(events::add).let(answer)
        }
        init { owner.attach(this); owner.start(this); events.clear() }
        var facts = AdmissionFact.FOREGROUND
        override fun lifecycleFacts() = facts
        override fun lifecycleEffect(effect: Int) { effects += effect }
        fun codes() = events.map { it.code }
    }

    @Test fun eachEventCarriesTheSleepInclusiveClockAndEveryFactButAnAdmissionOnlyTheDevice() {
        val f = Fixture(60); f.clock.time = 5_000
        f.owner.pause(f); f.owner.stop(f); f.owner.checkBeforeAdmission()
        f.clock.time = 6_000; f.owner.start(f); f.owner.active()
        f.answer = { LifecycleResult(ticket = 4) }; f.owner.request(LifecycleEvent.USER_LOCK, 1) {}
        assertEquals(listOf(LifecycleEvent.INACTIVE, LifecycleEvent.BACKGROUND, LifecycleEvent.ADMISSION,
            LifecycleEvent.ACTIVE, LifecycleEvent.ACTIVE, LifecycleEvent.USER_LOCK), f.codes())
        assertEquals(listOf(5_000L, 5_000L, 5_000L, 6_000L, 6_000L, 6_000L), f.events.map { it.now })
        assertEquals(60L, f.events[1].arg); assertEquals(1L, f.events[5].arg)
        for (event in f.events) assertEquals(AdmissionFact.DEVICE_SAFE or
            if (event.code == LifecycleEvent.ADMISSION) 0 else AdmissionFact.FOREGROUND, event.facts)
    }

    @Test fun unreadableOrInvalidPreferenceAndUnknownDeviceSafetyAreReportedForRustToLock() {
        for ((unreadable, delay, expected) in listOf(Triple(true, 30, -1L), Triple(false, 31, 31L))) {
            val f = Fixture(delay); f.unreadable = unreadable; f.owner.stop(f)
            assertEquals(expected, f.events.single().arg)
        }
        val facts = mutableListOf<Int>()
        AndroidLifecycleDriver({ 30 }, { error("Unavailable power state") }, Clock()) { _, _, seen, _ ->
            facts += seen; LifecycleResult()
        }.checkBeforeAdmission()
        assertEquals(listOf(0), facts)
    }

    @Test fun admissionIsExactlyRustsAnswer() {
        val f = Fixture()
        for (admitted in listOf(true, false, true)) {
            f.answer = { LifecycleResult(flags = if (admitted) LifecycleFlag.ADMITTED else LifecycleFlag.DRAIN) }
            assertEquals(admitted, f.owner.checkBeforeAdmission()); assertEquals(admitted, f.owner.active())
        }
    }

    @Test fun effectsRunFromTheLowestBitAndTheOneTimerIsReplaced() {
        val f = Fixture(); f.answer = { LifecycleResult(effects = 8191, wakeMs = 1_500) }
        f.owner.lockImmediately(); f.owner.lockImmediately()
        assertEquals(List(13) { 1 shl it }.let { it + it }, f.effects)
        assertEquals(listOf(true, false), f.clock.timers.map { it.cancelled })
        f.answer = { LifecycleResult() }; f.owner.lockImmediately()
        assertFalse("Zero leaves the timer alone", f.clock.timers.last().cancelled)
    }

    @Test fun everyWaitingCallerGetsTheOneAnswerForItsTicket() {
        val f = Fixture(); val replies = mutableListOf<String>()
        f.answer = { LifecycleResult(ticket = 9, wakeMs = 10) }
        f.owner.request(LifecycleEvent.USER_LOCK) { replies += "a$it"; error("A dead channel") }
        f.owner.request(LifecycleEvent.USER_LOCK) { replies += "b$it" }
        f.answer = { LifecycleResult(reply = LifecycleReply.BUSY) }
        f.owner.request(LifecycleEvent.USER_LOCK) { replies += "c$it" }
        assertEquals("A refusal answers at once", listOf("c2"), replies)
        // A reply on another event is never for a ticket, even if its argument matches.
        f.delay = 9; f.owner.stop(f); assertEquals(listOf("c2"), replies)
        f.answer = { LifecycleResult(reply = LifecycleReply.LOCKED) }; f.events.clear()
        f.clock.timers.last().body(); f.clock.timers.last().body()
        assertEquals(listOf("c2", "a1", "b1"), replies)
        assertEquals(listOf(9L, 0L), f.events.map { it.arg })
    }

    @Test fun theOneTimerWakesEveryWaitingTicketInSortedOrder() {
        val f = Fixture()
        for (ticket in listOf(9L, 5L, 3L)) {
            f.answer = { LifecycleResult(ticket = ticket, wakeMs = 10) }
            f.owner.request(LifecycleEvent.USER_LOCK) {}
        }
        f.events.clear()
        f.clock.timers.last().body()
        assertEquals(listOf(3L, 5L, 9L), f.events.map { it.arg })
    }

    @Test fun theWorkerStepRunsOffMainAndItsResultSchedulesTheNextWake() {
        val f = Fixture()
        f.answer = { if (it.code == LifecycleEvent.DRAIN) LifecycleResult(wakeMs = 1) else LifecycleResult(flags = LifecycleFlag.DRAIN) }
        f.owner.lockImmediately()
        assertEquals(listOf(LifecycleEvent.LOCK_NOW), f.codes())
        f.clock.drainWorkers(); assertTrue("Only main applies a result", f.clock.timers.isEmpty())
        f.clock.drain()
        assertEquals(listOf(LifecycleEvent.LOCK_NOW, LifecycleEvent.DRAIN), f.codes())
        assertEquals(1L, f.clock.timers.single().due)
    }

    @Test fun repeatedStopsAndMultiWindowReportOneBackground() {
        val f = Fixture(); val other = Fixture()
        f.owner.attach(other); f.owner.start(other); f.events.clear()
        f.owner.stop(f); assertTrue(f.events.isEmpty())
        f.owner.stop(other); f.owner.stop(other); f.owner.stop(f)
        assertEquals(listOf(LifecycleEvent.BACKGROUND), f.codes())
    }

    @Test fun aUserLockReadsTheFactsOfTheLastStartedWindow() {
        val f = Fixture(); val other = Fixture().apply { facts = AdmissionFact.ROOT }
        f.answer = { LifecycleResult(reply = LifecycleReply.BUSY) }
        fun asked(): Int { f.owner.request(LifecycleEvent.USER_LOCK) {}; return f.events.last().facts and AdmissionFact.DEVICE_SAFE.inv() }
        f.owner.attach(other); f.owner.start(other); assertEquals(AdmissionFact.ROOT, asked())
        f.owner.start(f); assertEquals(AdmissionFact.FOREGROUND, asked())
    }

    @Test fun aFailingOwnerCoversAdmitsNothingAndAsksAgain() {
        val f = Fixture(); f.answer = { error("Rust owner unavailable") }
        assertFalse(f.owner.checkBeforeAdmission())
        assertEquals(listOf(LifecycleEffect.COVER, LifecycleEffect.RETIRE, LifecycleEffect.STOP,
            LifecycleEffect.RELEASE_CAMERA, LifecycleEffect.PUBLISH), f.effects)
        assertEquals(1_000L, f.clock.timers.single().due)
        var reply = 0; f.owner.request(LifecycleEvent.USER_LOCK) { reply = it }
        assertEquals(LifecycleReply.STORAGE, reply)
    }

    @Test fun expiredSelectionCannotStartANativeStoreUseWhileItsLockIsQueued() {
        val clock = Clock(); val driver = TestSessionDriver().apply { expires = { it == LifecycleEvent.ADMISSION } }
        val owner = testLifecycleDriver(clock) { driver }
        val admission = SessionSelection(driver) { owner.checkBeforeAdmission() }
        assertEquals(VaultFailureCode.INACTIVE,
            assertThrows(VaultFailure::class.java) { admission.admit { fail("Expired selection admitted a protected read") } }.code)
        assertEquals(4, driver.call(SessionCommand.ADMISSION_BEGIN, 0).status)
    }

    @Test fun onlyLosingTheLastWindowAsksForALock() {
        val f = Fixture(); val other = Fixture()
        f.owner.attach(other); f.owner.start(other); f.events.clear()
        f.owner.detach(f); assertEquals(listOf(LifecycleEvent.DETACHED), f.codes())
        f.events.clear(); f.owner.detach(other)
        assertEquals(listOf(LifecycleEvent.BACKGROUND, LifecycleEvent.DETACHED, LifecycleEvent.LOCK_NOW), f.codes())
        assertEquals(1L, f.events[1].arg)
    }

    @Test fun aPausedOrReplacedWindowLeavesTheOtherWindowAlone() {
        val f = Fixture(); val other = Fixture()
        f.owner.attach(other); f.owner.start(other)
        f.answer = { LifecycleResult(LifecycleEffect.STOP) }
        f.owner.pause(f); f.owner.replaceScreen(f)
        assertEquals(listOf(LifecycleEffect.STOP, LifecycleEffect.STOP), f.effects); assertTrue(other.effects.isEmpty())
        f.owner.lockImmediately(); assertEquals(listOf(LifecycleEffect.STOP), other.effects)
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
