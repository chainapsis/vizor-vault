package com.keplr.vizor.vault

import android.app.Application
import android.content.Intent
import org.robolectric.Robolectric
import org.robolectric.RuntimeEnvironment

/** Rust fences inside its Auto-lock decision and has no such command; only the fake needs one. */
internal const val SCRIPTED_FENCE = 1

/** Scripted Rust admission. `admission_v1.json` holds it to the real decision. */
internal fun scriptedAdmission(purpose: Int, facts: Int, state: SessionTransitionResult, kinds: Int = 0): Int {
    fun facts(vararg values: Int) = values.fold(0, Int::or)
    val scans = 1 shl RustPrivateWork.SIGNING_ROUND or (1 shl RustPrivateWork.UNIFIED_SCAN)
    val (blocking, allowed) = when (Admit.entries.firstOrNull { it.raw == purpose }) {
        Admit.START -> facts(AdmissionFact.ROOT, AdmissionFact.OPERATION, AdmissionFact.CAMERA_OWNER, AdmissionFact.PRESENTATION) to 0
        Admit.READ -> facts(AdmissionFact.OPERATION, AdmissionFact.PRESENTATION) to 0
        Admit.CLOSE -> AdmissionFact.ROOT to 0
        Admit.RESUME -> facts(AdmissionFact.OPERATION, AdmissionFact.CAMERA_OWNER) to scans
        Admit.CAMERA -> AdmissionFact.OPERATION to (scans or (1 shl RustPrivateWork.ADDRESS_SCAN))
        Admit.OWNED -> 0 to -1
        null -> return 1
    }
    val pending = SessionCommand.LOCK_PENDING or SessionCommand.CLOSE_PENDING or SessionCommand.SWITCH_PENDING
    return when {
        facts and AdmissionFact.CLEANUP_FAULT != 0 || state.faulted -> 1
        facts and AdmissionFact.FOREGROUND == 0 -> 2
        state.flags and pending != 0 || facts and blocking != 0 || kinds and (allowed or (1 shl RustPrivateWork.CREDENTIAL)).inv() != 0 -> 3
        else -> 0
    }
}

internal fun scriptedSessionDriver(body: (Int, Long, Long) -> SessionTransitionResult) = object : SessionTransitionDriver {
    override fun call(command: Int, nowMs: Long, ticket: Long) = body(command, nowMs, ticket)
    override fun admission(purpose: Int, facts: Int) =
        scriptedAdmission(purpose, facts, body(SessionCommand.STATE, 0, 0))
}

/** For Activities whose native owners are not built: only the foreground fact. */
internal fun MainActivity.foregroundAdmission(purpose: Admit, observed: Int): VaultFailureCode? {
    val foreground = org.robolectric.util.ReflectionHelpers.getField<Boolean>(this, "isForeground")
    return sessionSelection.refusal(purpose, observed or if (foreground) AdmissionFact.FOREGROUND else 0)
}

/** Test-only scripted Rust boundary; production has no local session fallback. */
internal class TestSessionDriver(private val shared: TestSessionDriver? = null) : SessionTransitionDriver {
    var onFence: () -> Unit = {}
    var clock: () -> Long = { 0 }
    var pause: (Long) -> Unit = { Thread.sleep(it) }
    var lockStep: () -> Boolean = { true }
    var closeHasContext: () -> Boolean = { false }
    var closeStep: () -> Int = { 0 }
    private var serial = 0L
    private var fenced = false
    private var executor: Long? = null
    private var deadline = 0L
    private var failed = false
    private var fault = false
    private var receipt: Long? = null
    private var close: Long? = null
    private var closeDeadline = 0L
    private var changed = false
    private var closeReceipt: Long? = null
    private val permits = mutableSetOf<Long>()
    private var revision = 0L

    override fun admission(purpose: Int, facts: Int) =
        scriptedAdmission(purpose, facts, call(SessionCommand.STATE, 0, 0))

    @Synchronized override fun call(command: Int, nowMs: Long, ticket: Long): SessionTransitionResult {
        if (command == SCRIPTED_FENCE || command == SessionCommand.LOCK_CLAIM) onFence()
        shared?.let { owner ->
            return synchronized(owner) {
                val previous = owner.lockStep
                owner.lockStep = lockStep
                try { owner.call(command, nowMs, ticket) } finally { owner.lockStep = previous }
            }
        }
        fun result(status: Int = 0, id: Long = 0): SessionTransitionResult {
            val flags = (if (fenced) SessionCommand.LOCK_PENDING else 0) or
                (if (executor != null) SessionCommand.LOCK_IN_FLIGHT else 0) or
                (if (failed) SessionCommand.LOCK_FAILURE else 0) or
                (if (close != null) SessionCommand.CLOSE_PENDING else 0) or
                (if (fault) SessionCommand.CLEANUP_FAULT else 0)
            return SessionTransitionResult(status, flags, id, revision, revision, revision, changed)
        }
        return when (command) {
            SessionCommand.STATE -> result()
            SCRIPTED_FENCE -> { fenced = true; result() }
            SessionCommand.LOCK_CLAIM -> {
                if (executor != null) result(4) else {
                    fenced = true; failed = false; deadline = nowMs + 120_000
                    executor = ++serial; result(id = serial)
                }
            }
            SessionCommand.LOCK_STEP -> when {
                receipt == ticket -> result(id = ticket)
                executor != ticket -> result(15)
                nowMs >= deadline -> { executor = null; failed = true; revision++; result(5) }
                permits.isNotEmpty() -> result(4)
                !lockStep() -> result(4)
                else -> {
                    fenced = false; executor = null; failed = false; receipt = ticket; revision++
                    closeReceipt = close; close = null
                    result(id = ticket)
                }
            }
            SessionCommand.LOCK_RECEIPT -> result(if (receipt == ticket) 0 else 15, ticket)
            SessionCommand.LOCK_ABANDON, SessionCommand.LOCK_FAILED -> {
                if (executor != ticket) result(15) else {
                    executor = null; failed = command == SessionCommand.LOCK_FAILED; result()
                }
            }
            SessionCommand.ADMISSION_BEGIN -> {
                if (fenced || close != null || fault || permits.size >= 16) result(4)
                else { val id = ++serial; permits.add(id); result(id = id) }
            }
            SessionCommand.ADMISSION_END -> {
                if (permits.remove(ticket)) result() else { fault = true; result(2) }
            }
            SessionCommand.CLOSE_REQUEST -> {
                if (fault) result(9) else {
                    if (close == null) { close = ++serial; closeDeadline = nowMs + 120_000; changed = closeHasContext() }
                    result(id = checkNotNull(close))
                }
            }
            SessionCommand.CLOSE_STEP -> when {
                closeReceipt == ticket -> result(id = ticket)
                close != ticket -> result(15)
                fenced -> result(4)
                nowMs >= closeDeadline -> { fault = true; close = null; result(9) }
                else -> {
                    val status = closeStep()
                    if (status != 4) { closeReceipt = ticket; close = null }
                    if (status !in setOf(0, 4, 15)) fault = true
                    result(status, ticket)
                }
            }
            SessionCommand.CLEANUP_FAILED -> { fault = true; close = null; result(9) }
            else -> result(1)
        }
    }

    fun selection() = SessionSelection(this, { clock() }, { pause(it) }, { true })
}

internal object TestSessionEnvironment {
    private val owners = java.util.WeakHashMap<Application, SessionSelection>()
    val process: SessionSelection get() = synchronized(owners) {
        owners.getOrPut(RuntimeEnvironment.getApplication()) { TestSessionDriver().selection() }
    }
}

/** Scripted Rust Auto-lock owner; vault-mobile tests the real rule. A lock event
 * fences and requests once, then admits only after the drain and a safe check. */
internal class TestAutoLockMachine(
    private val driver: SessionTransitionDriver, private val locks: (event: Int) -> Boolean,
) {
    private var requested = false
    private var background = false
    @Synchronized fun report(event: Int, now: Long, safe: Boolean, delay: Int, epoch: Long): AutoLockDecision {
        val pending = driver.call(SessionCommand.STATE, now, 0).lockPending
        if (event == AutoLockEvent.ACTIVE) background = false
        if (event == AutoLockEvent.BACKGROUND) background = true
        val lock = !safe || locks(event)
        val request = lock && !pending && (!requested || event == AutoLockEvent.ACTIVE)
        if (request) driver.call(SCRIPTED_FENCE, now, 0)
        if (lock) requested = true
        else if (!pending && !background && event in setOf(AutoLockEvent.ACTIVE, AutoLockEvent.ADMISSION)) requested = false
        return AutoLockDecision(request, !requested && !background)
    }
}

internal fun testAutoLockOwner(scheduler: VaultScheduler, selection: SessionSelection,
    withoutHost: () -> Unit = {}, locks: (event: Int) -> Boolean) = AndroidAutoLockOwner({ 30 }, { true },
    scheduler, selection::lifecycleLockRequested, withoutHost, TestAutoLockMachine(selection.driver, locks)::report)

internal fun awaitActivityLockWorker(activity: MainActivity) {
    val worker = MainActivity::class.java.getDeclaredField("probeExecutor").apply { isAccessible = true }
        .get(activity) as java.util.concurrent.ExecutorService
    worker.submit {}.get(2, java.util.concurrent.TimeUnit.SECONDS)
    org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
}

/** Exercises the immediate fence followed by its posted Activity delivery. */
internal fun exerciseProductionAutoLockDelivery(activity: MainActivity, expectDrained: Boolean = true) {
    val lock = MainActivity::class.java.getDeclaredMethod("lockWalletForLifecycle").apply { isAccessible = true }
    val retry = MainActivity::class.java.getDeclaredMethod("retryWalletLockOnForeground").apply { isAccessible = true }
    var deliveries = 0
    val owner = testAutoLockOwner(SystemVaultScheduler(), activity.sessionSelection) { it == AutoLockEvent.BACKGROUND }
    owner.attach(activity) {
        deliveries++
        if (activity.sessionSelection.isDraining()) lock.invoke(activity)
    }
    owner.start(activity)
    owner.stop(activity)
    org.junit.Assert.assertTrue("Auto-lock fences before delivering its Activity callback", activity.sessionSelection.isDraining())
    org.junit.Assert.assertEquals(0, deliveries)
    org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
    owner.start(activity)
    retry.invoke(activity)
    val worker = MainActivity::class.java.getDeclaredField("probeExecutor").apply { isAccessible = true }
        .get(activity) as java.util.concurrent.ExecutorService
    worker.submit {}.get(2, java.util.concurrent.TimeUnit.SECONDS)
    org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
    org.junit.Assert.assertEquals("A user Lock that awaits retry already owns the fence",
        if (expectDrained) 1 else 0, deliveries)
    org.junit.Assert.assertEquals("Only a still-pending user Lock suppresses the lifecycle request",
        !expectDrained, activity.sessionSelection.isDraining())
}

internal fun testMainActivityController(intent: Intent? = null) =
    testMainActivityController(MainActivity::class.java, intent)

internal fun <T : MainActivity> testMainActivityController(
    activityClass: Class<T>, intent: Intent? = null,
): org.robolectric.android.controller.ActivityController<T> {
    val controller = if (intent == null) Robolectric.buildActivity(activityClass)
        else Robolectric.buildActivity(activityClass, intent)
    val shared = TestSessionEnvironment.process.driver as TestSessionDriver
    controller.get().sessionSelection = TestSessionDriver(shared).selection()
    controller.get().privacyTransitionDriver = TestPrivacyDriver(pending = { controller.get().sessionSelection.isDraining() })
    // These OS-routing fixtures inject the Rust boundary; JNI admission is tested separately.
    var sessionRevision = 0L
    controller.get().sessionPresentationDriver = object : SessionPresentationDriver {
        override fun snapshot(nativeFault: Boolean) = SessionSnapshot(
            if (controller.get().sessionSelection.isDraining()) 4 else 1, 0,
            if (nativeFault) 1 else 0, ++sessionRevision, 0uL, 0, 0)
        override fun check(stage: Int, metadata: ByteArray): SessionContextCheck? = SessionContextCheck(false, 0, 0uL)
    }
    return controller
}

private val MainActivity.scriptedSession get() = sessionSelection.driver as TestSessionDriver
internal var MainActivity.lifecycleWalletLock: () -> Boolean
    get() = scriptedSession.lockStep
    set(value) { scriptedSession.lockStep = value }
internal var MainActivity.lifecycleWalletLockNow: () -> Long
    get() = scriptedSession.clock
    set(value) { scriptedSession.clock = value }
internal var MainActivity.lifecycleWalletLockPause: (Long) -> Unit
    get() = scriptedSession.pause
    set(value) { scriptedSession.pause = value }

/** Old test assertions may drive completion, but production completion is
 * established only by the Rust DrainStep and exact receipt. */
internal fun SessionSelection.complete(lease: SessionSelection.Lease, succeeded: Boolean): Boolean {
    if (!succeeded) return failed(lease)
    val script = driver as TestSessionDriver
    val previous = script.lockStep; script.lockStep = { true }
    return try { step(lease).status == 0 } finally { script.lockStep = previous }
}
internal fun <T> SessionSelection.admit(body: () -> T): T = admit(body, {})
internal fun SessionSelection.lockIfCurrent(lease: SessionSelection.Lease, nativeLock: () -> Boolean): Boolean? {
    val script = driver as TestSessionDriver
    val previous = script.lockStep; script.lockStep = nativeLock
    return try { when (step(lease).status) { 0 -> true; 4 -> false; else -> null } }
    finally { script.lockStep = previous }
}

/** An explicitly absent selected context for tests that prohibit native calls. */
internal fun testSessionReply(arguments: Array<out Any?>?): SessionTransitionResult {
    val command = arguments!![0] as Int
    return when (command) {
        SessionCommand.STATE -> SessionTransitionResult(0, 0)
        SessionCommand.CLOSE_REQUEST, SessionCommand.CLOSE_STEP ->
            SessionTransitionResult(0, 0, ticket = 1)
        SessionCommand.CLEANUP_FAILED -> SessionTransitionResult(9, SessionCommand.CLEANUP_FAULT)
        else -> error("Unexpected session command")
    }
}
