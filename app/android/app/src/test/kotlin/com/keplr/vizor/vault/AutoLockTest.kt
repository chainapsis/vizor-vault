package com.keplr.vizor.vault

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.junit.Assert.*
import org.junit.Test

class AutoLockTest {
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
    private class Fixture : AndroidLifecycleDriver.Host {
        val clock = Clock()
        var safe = true
        val events = mutableListOf<Event>()
        val effects = mutableListOf<Int>()
        var answer: (Event) -> LifecycleResult = { LifecycleResult(flags = LifecycleFlag.ADMITTED) }
        val owner = AndroidLifecycleDriver({ safe }, clock) { code, now, facts, arg ->
            Event(code, now, facts, arg).also(events::add).let(answer)
        }
        init { owner.attach(this); owner.start(this); events.clear() }
        var facts = AdmissionFact.FOREGROUND
        override fun lifecycleFacts() = facts
        override fun lifecycleEffect(effect: Int) { effects += effect }
        fun codes() = events.map { it.code }
    }

    @Test fun eachEventCarriesTheSleepInclusiveClockAndEveryFactButAnAdmissionOnlyTheDevice() {
        val f = Fixture(); f.clock.time = 5_000
        f.owner.pause(f); f.owner.stop(f); f.owner.checkBeforeAdmission()
        f.clock.time = 6_000; f.owner.start(f); f.owner.active()
        f.answer = { LifecycleResult(ticket = 4) }; f.owner.request(LifecycleEvent.USER_LOCK, 1) {}
        assertEquals(listOf(LifecycleEvent.INACTIVE, LifecycleEvent.BACKGROUND, LifecycleEvent.ADMISSION,
            LifecycleEvent.ACTIVE, LifecycleEvent.ACTIVE, LifecycleEvent.USER_LOCK), f.codes())
        assertEquals(listOf(5_000L, 5_000L, 5_000L, 6_000L, 6_000L, 6_000L), f.events.map { it.now })
        assertEquals(0L, f.events[1].arg); assertEquals(1L, f.events[5].arg)
        for (event in f.events) assertEquals(AdmissionFact.DEVICE_SAFE or
            if (event.code == LifecycleEvent.ADMISSION) 0 else AdmissionFact.FOREGROUND, event.facts)
    }

    @Test fun backgroundCarriesNoPreferenceArgumentAndUnknownDeviceSafetyIsReported() {
        val f = Fixture(); f.owner.stop(f)
        assertEquals(0L, f.events.single().arg)
        val facts = mutableListOf<Int>()
        AndroidLifecycleDriver({ error("Unavailable power state") }, Clock()) { _, _, seen, _ ->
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
        f.answer = { LifecycleResult(reply = 3, wakeMs = 10) }
        f.owner.stop(f); assertEquals(listOf("c2"), replies)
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

    private class Reply : MethodChannel.Result {
        var value: Any? = null
        var error: String? = null
        override fun success(result: Any?) { value = result }
        override fun error(code: String, message: String?, details: Any?) { error = code }
        override fun notImplemented() = error("Unexpected method")
    }

    @Test fun settingsWireRejectsInvalidRequestsAndRelaysRustValues() {
        var failures = 0
        val asked = mutableListOf<Pair<Int, Int>>()
        var answer: Pair<Int, Int> = VaultStatusCode.OK to 30
        val settings = AndroidAutoLockSettings({ failures++ }) { op, value, done ->
            asked += op to value; done(answer.first, answer.second)
        }
        fun call(method: String, fields: Any?) = Reply().also { assertTrue(settings.handle(MethodCall(method, fields), it)) }
        assertEquals(30, call("autoLockRead", mapOf("version" to 1)).value?.let { (it as Map<*, *>)["delaySeconds"] })
        for (delay in listOf(0, 30, 60)) {
            answer = VaultStatusCode.OK to delay
            assertEquals(mapOf("version" to 1, "delaySeconds" to delay),
                call("autoLockSet", mapOf("version" to 1, "delaySeconds" to delay)).value)
        }
        for (value in listOf(true, 30.0, 30L, -1, 1, 120, "30", null)) {
            assertEquals("invalid_argument", call("autoLockSet", mapOf("version" to 1, "delaySeconds" to value)).error)
        }
        assertEquals("invalid_argument", call("autoLockRead", mapOf("version" to 1, "extra" to 0)).error)
        assertEquals("invalid_argument", call("autoLockRead", mapOf("version" to 1L)).error)
        assertEquals("invalid_argument", call("autoLockSet", mapOf("version" to 1, "delaySeconds" to 30, "extra" to 0)).error)
        assertEquals(listOf(PolicyOp.READ to 0, PolicyOp.SET to 0, PolicyOp.SET to 30, PolicyOp.SET to 60), asked)
        assertEquals(0, failures)
    }

    @Test fun relayFailuresRequestImmediateLockAndNeverReportADefault() {
        var locks = 0; var called = 7
        val settings = AndroidAutoLockSettings({ locks++ }) { _, _, done ->
            called = 0; done(VaultStatusCode.UNAVAILABLE, 0)
        }
        val read = Reply(); settings.handle(MethodCall("autoLockRead", mapOf("version" to 1)), read)
        assertEquals(0, called); assertEquals("auto_lock_unavailable", read.error); assertNull(read.value)
        val write = Reply(); settings.handle(MethodCall("autoLockSet", mapOf("version" to 1, "delaySeconds" to 60)), write)
        assertEquals("auto_lock_unavailable", write.error); assertNull(write.value); assertEquals(2, locks)
    }

    @Test fun inactiveSetRefusalIsRelayedToRustAndLocks() {
        var locks = 0; val asked = mutableListOf<Int>()
        val settings = AndroidAutoLockSettings({ locks++ }) { op, _, done ->
            asked += op
            if (op == PolicyOp.SET) done(VaultStatusCode.UNAVAILABLE, 0)
            else done(VaultStatusCode.OK, 30)
        }
        val read = Reply(); settings.handle(MethodCall("autoLockRead", mapOf("version" to 1)), read)
        assertEquals(mapOf("version" to 1, "delaySeconds" to 30), read.value)
        val write = Reply(); settings.handle(MethodCall("autoLockSet", mapOf("version" to 1, "delaySeconds" to 60)), write)
        assertEquals("auto_lock_unavailable", write.error); assertEquals(1, locks)
        assertEquals(listOf(PolicyOp.READ, PolicyOp.SET), asked)
    }
}
