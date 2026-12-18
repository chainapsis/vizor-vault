package com.keplr.vizor.vault

import android.app.Application
import android.content.Intent
import org.robolectric.Robolectric
import org.robolectric.RuntimeEnvironment

/** Scripted Rust admission. `admission_v1.json` holds it to the real decision. */
internal fun scriptedAdmission(purpose: Int, facts: Int, state: SessionTransitionResult, kinds: Int = 0): Int {
    fun facts(vararg values: Int) = values.fold(0, Int::or)
    val scans = 1 shl PrivateWorkCode.SIGNING_ROUND or (1 shl PrivateWorkCode.UNIFIED_SCAN)
    val (blocking, allowed) = when (Admit.entries.firstOrNull { it.raw == purpose }) {
        Admit.START -> facts(AdmissionFact.ROOT, AdmissionFact.OPERATION, AdmissionFact.CAMERA_OWNER, AdmissionFact.PRESENTATION) to 0
        Admit.READ -> facts(AdmissionFact.OPERATION, AdmissionFact.PRESENTATION) to 0
        Admit.CLOSE -> AdmissionFact.ROOT to 0
        Admit.RESUME -> facts(AdmissionFact.OPERATION, AdmissionFact.CAMERA_OWNER) to scans
        Admit.CAMERA -> AdmissionFact.OPERATION to (scans or (1 shl PrivateWorkCode.ADDRESS_SCAN))
        Admit.OWNED -> 0 to -1
        null -> return 1
    }
    val pending = SessionCommand.LOCK_PENDING or SessionCommand.CLOSE_PENDING or SessionCommand.SWITCH_PENDING
    return when {
        facts and AdmissionFact.CLEANUP_FAULT != 0 || state.faulted -> 1
        facts and AdmissionFact.FOREGROUND == 0 || facts and AdmissionFact.STALE != 0 -> 2
        state.flags and pending != 0 || facts and blocking != 0 || kinds and (allowed or (1 shl PrivateWorkCode.CREDENTIAL)).inv() != 0 -> 3
        else -> 0
    }
}

internal fun scriptedSessionDriver(body: (Int, Long) -> SessionTransitionResult) = object : SessionTransitionDriver {
    override fun call(command: Int, ticket: Long) = body(command, ticket)
    override fun admission(purpose: Int, facts: Int) =
        scriptedAdmission(purpose, facts, body(SessionCommand.STATE, 0))
}

/** For Activities whose native owners are not built: only the foreground fact. */
internal fun MainActivity.foregroundAdmission(purpose: Admit, observed: Int): VaultFailureCode? {
    val foreground = org.robolectric.util.ReflectionHelpers.getField<Boolean>(this, "isForeground")
    return sessionSelection.refusal(purpose, observed or if (foreground) AdmissionFact.FOREGROUND else 0)
}

/**
 * Scripted Rust session owner for JVM tests, which cannot load the library.
 * One Lock at a time: an event fences it, the worker step drains it and the
 * next wake answers it. vault-mobile tests the real retry and deadline rules.
 */
internal class TestSessionDriver(private val shared: TestSessionDriver? = null) : SessionTransitionDriver {
    var onFence: () -> Unit = {}
    /** One worker step: true drains the Lock, null fails it and false waits. */
    var lockStep: () -> Boolean? = { true }
    /** Events that find the grace period over. */
    var expires: (event: Int) -> Boolean = { false }
    /** Whether registered work survives the event; vault-mobile owns the real registry. */
    var live: () -> Boolean = { AndroidVaultStorageGate.process.currentOwner?.privateWork?.live == true }
    val events = mutableListOf<Int>()
    private var serial = 0L
    private var fenced = false
    private var failed = false
    private var fault = false
    private var ticket = 0L
    private var settling = 0L
    private var drained: Boolean? = null
    private var requested = false
    private var background = false
    private var foreground = false
    private val permits = mutableSetOf<Long>()

    override fun admission(purpose: Int, facts: Int) =
        scriptedAdmission(purpose, facts, call(SessionCommand.STATE, 0))

    @Synchronized override fun call(command: Int, ticket: Long): SessionTransitionResult {
        shared?.let { return it.call(command, ticket) }
        fun result(status: Int = 0, id: Long = 0) = SessionTransitionResult(status,
            (if (fenced) SessionCommand.LOCK_PENDING else 0) or (if (failed) SessionCommand.LOCK_FAILURE else 0) or
                (if (fault) SessionCommand.CLEANUP_FAULT else 0), id, serial, serial, serial)
        return when (command) {
            SessionCommand.STATE -> result()
            SessionCommand.ADMISSION_BEGIN -> if (fenced || fault) result(4) else result(id = (++serial).also(permits::add))
            SessionCommand.ADMISSION_END -> if (permits.remove(ticket)) result() else { fault = true; result(2) }
            SessionCommand.CLEANUP_FAILED -> { fault = true; result(9) }
            else -> result(1)
        }
    }

    fun lifecycle(event: Int, facts: Int, arg: Long): LifecycleResult {
        val owner = shared ?: this
        events += event
        // A held step must not hold the owner, so it runs outside its monitor.
        val step = if (event == LifecycleEvent.DRAIN && owner.call(SessionCommand.STATE, 0).lockPending) lockStep() else false
        return synchronized(owner) { owner.apply(event, facts, arg, step, this) }
    }

    private fun apply(event: Int, facts: Int, arg: Long, step: Boolean?, script: TestSessionDriver): LifecycleResult {
        val lockEffects = LifecycleEffect.COVER or LifecycleEffect.RETIRE or LifecycleEffect.PUBLISH
        fun fence(): Int { fenced = true; failed = false; drained = null; ticket = ++serial; script.onFence(); return LifecycleFlag.DRAIN }
        fun seen(flags: Int = 0) = flags or if (!requested && !background) LifecycleFlag.ADMITTED else 0
        return when (event) {
            LifecycleEvent.USER_LOCK -> {
                val unrooted = AdmissionFact.ROOT or AdmissionFact.OPERATION or AdmissionFact.CAMERA_OWNER or AdmissionFact.PRESENTATION
                val faulted = fault || facts and AdmissionFact.CLEANUP_FAULT != 0
                when {
                    facts and AdmissionFact.FOREGROUND == 0 -> LifecycleResult(reply = LifecycleReply.BUSY)
                    facts and (AdmissionFact.EXCLUSIVE or AdmissionFact.UNREGISTERED) != 0 ||
                        facts and unrooted != 0 && facts and AdmissionFact.ROOT_REGISTERED == 0 ->
                        if (faulted) LifecycleResult(LifecycleEffect.COVER or LifecycleEffect.RETIRE, LifecycleReply.STORAGE)
                        else LifecycleResult(reply = LifecycleReply.BUSY)
                    else -> {
                        val flags = if (fenced && !failed) 0 else fence()
                        LifecycleResult(LifecycleEffect.COVER or LifecycleEffect.RETIRE, flags = flags, ticket = ticket)
                    }
                }
            }
            LifecycleEvent.CLOSE_HIDDEN -> LifecycleResult(ticket = ++serial, wakeMs = 1)
            LifecycleEvent.SETTLE -> if (fenced && !failed) LifecycleResult(ticket = (++serial).also { settling = it }, wakeMs = 1)
                else LifecycleResult(reply = LifecycleReply.SETTLED)
            LifecycleEvent.DRAIN -> {
                if (fenced && step != false) { fenced = step == null; failed = step == null; drained = step == true }
                LifecycleResult(wakeMs = 1)
            }
            LifecycleEvent.WAKE -> if (arg != 0L && arg == settling) {
                if (fenced && !failed) LifecycleResult(wakeMs = 1) else LifecycleResult(reply = LifecycleReply.SETTLED)
            } else {
                val done = drained.also { drained = null }
                val reply = when {
                    done == null && arg != 0L && arg != ticket -> LifecycleReply.NOT_OPEN
                    done == null -> 0
                    fault || facts and AdmissionFact.CLEANUP_FAULT != 0 -> LifecycleReply.STORAGE
                    done -> LifecycleReply.LOCKED
                    else -> LifecycleReply.BUSY
                }
                val effects = if (done == null) 0 else if (reply == LifecycleReply.LOCKED)
                    LifecycleEffect.RESUME or LifecycleEffect.REFRESH_COVER else LifecycleEffect.LOCK_FAILED
                val again = fenced && !failed
                LifecycleResult(effects, reply, seen(if (again) LifecycleFlag.DRAIN else 0), wakeMs = if (again) 10 else 0)
            }
            LifecycleEvent.DETACHED -> LifecycleResult(LifecycleEffect.END_OWNERS or if (arg == 0L) 0 else
                LifecycleEffect.RETIRE or LifecycleEffect.STOP or LifecycleEffect.RELEASE_CAMERA)
            else -> {
                val safe = facts and AdmissionFact.DEVICE_SAFE != 0
                val entered = event == LifecycleEvent.BACKGROUND && !background
                if (event == LifecycleEvent.ACTIVE) { background = false; foreground = safe }
                if (event == LifecycleEvent.INACTIVE) foreground = false
                if (event == LifecycleEvent.BACKGROUND) { background = true; foreground = false }
                val lock = event == LifecycleEvent.LOCK_NOW || script.expires(event) || !safe
                val retry = fenced && failed && event in setOf(LifecycleEvent.ACTIVE, LifecycleEvent.LOCK_NOW)
                val flags = if (lock && !fenced || retry) fence() else 0
                if (lock) requested = true
                else if (!fenced && !background && event != LifecycleEvent.INACTIVE) requested = false
                val inactive = event == LifecycleEvent.INACTIVE
                val idle = scriptedAdmission(Admit.START.raw, facts or AdmissionFact.FOREGROUND, call(SessionCommand.STATE, 0)) == 0
                var effects = if (flags != 0 && !retry) lockEffects else 0
                if (inactive || entered || lock && event in setOf(LifecycleEvent.ACTIVE, LifecycleEvent.LOCK_NOW)) {
                    effects = effects or LifecycleEffect.RETIRE
                    if (lock) effects = effects or LifecycleEffect.COVER
                    if (facts and AdmissionFact.CAMERA_RETAINED == 0) effects = effects or LifecycleEffect.RELEASE_CAMERA
                    val prompt = inactive && !lock && facts and AdmissionFact.PERMISSION_PROMPT != 0
                    val stays = event == LifecycleEvent.LOCK_NOW && arg == 0L && safe && foreground
                    if ((lock || !script.live()) && !prompt && !stays) effects = effects or LifecycleEffect.STOP or
                        if (inactive && !lock && idle) LifecycleEffect.IDLE_RESET else 0
                } else if (event == LifecycleEvent.ACTIVE && idle && facts and AdmissionFact.FOREGROUND != 0 &&
                    seen() != 0) effects = effects or LifecycleEffect.IDLE_RESET
                LifecycleResult(effects, flags = seen(flags))
            }
        }
    }

    fun selection() = SessionSelection(this) { true }

    /** Answers a proxied [VaultNativeSessions] call; nothing hidden is open. */
    fun reply(arguments: Array<out Any?>?): Any? = testSessionReply(arguments) { command, ticket -> call(command, ticket) }
}

/** The production driver over a scripted Rust owner. */
internal fun testLifecycleDriver(scheduler: VaultScheduler, deviceSafe: () -> Boolean = { true },
    driver: () -> TestSessionDriver) = AndroidLifecycleDriver({ 30 }, deviceSafe, scheduler) { event, _, facts, arg ->
    driver().lifecycle(event, facts, arg)
}

internal object TestSessionEnvironment {
    private val owners = java.util.WeakHashMap<Application, SessionSelection>()
    val process: SessionSelection get() = synchronized(owners) {
        owners.getOrPut(RuntimeEnvironment.getApplication()) { TestSessionDriver().selection() }
    }
}

/** The lifecycle host an Activity attaches in onCreate. */
internal val MainActivity.lifecycleHost get() =
    MainActivity::class.java.getDeclaredField("walletSession").apply { isAccessible = true }.get(this) as AndroidLifecycleDriver.Host

/** Runs queued worker steps and main callbacks until the Lock settles. */
internal fun settleLock() {
    val main = org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper())
    repeat(4) {
        lockWorker.submit {}.get(5, java.util.concurrent.TimeUnit.SECONDS)
        main.idleFor(java.time.Duration.ofMillis(20))
    }
}
private val lockWorker = java.util.concurrent.Executors.newSingleThreadExecutor()

internal fun testMainActivityController(intent: Intent? = null) =
    testMainActivityController(MainActivity::class.java, intent)

internal fun <T : MainActivity> testMainActivityController(
    activityClass: Class<T>, intent: Intent? = null,
): org.robolectric.android.controller.ActivityController<T> {
    val controller = if (intent == null) Robolectric.buildActivity(activityClass)
        else Robolectric.buildActivity(activityClass, intent)
    val shared = TestSessionEnvironment.process.driver as TestSessionDriver
    val activity = controller.get()
    activity.sessionSelection = TestSessionDriver(shared).selection()
    val scheduler = object : VaultScheduler by SystemVaultScheduler() {
        override fun worker(body: () -> Unit) { lockWorker.execute(body) }
    }
    activity.lifecycleDriver = testLifecycleDriver(scheduler, { AndroidAutoLock.deviceSafe(activity) }) {
        activity.sessionSelection.driver as? TestSessionDriver ?: shared
    }.also { it.attach(activity.lifecycleHost) }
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
internal var MainActivity.lifecycleWalletLock: () -> Boolean?
    get() = scriptedSession.lockStep
    set(value) { scriptedSession.lockStep = value }

internal fun <T> SessionSelection.admit(body: () -> T): T = admit(body, {})
/** An explicitly absent selected context for tests that prohibit native calls. */
@Suppress("UNCHECKED_CAST")
internal fun testSessionReply(arguments: Array<out Any?>?, deliver: (() -> Unit) -> Unit = { it() }, call: (Int, Long) -> SessionTransitionResult = { command, _ ->
    when (command) {
        SessionCommand.STATE -> SessionTransitionResult(0, 0)
        SessionCommand.CLEANUP_FAILED -> SessionTransitionResult(9, SessionCommand.CLEANUP_FAULT)
        else -> error("Unexpected session command")
    }
}): Any? {
    val first = (arguments ?: return null)[0] // lifecycleWake
    if (first is Int) return call(first, arguments[1] as Long)
    deliver { (first as (Int) -> Unit)(LifecycleReply.NOT_OPEN) }
    return null
}
internal val sessionMethods = setOf("sessionTransition", "closeHidden", "lifecycleWake")
