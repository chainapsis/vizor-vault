package com.keplr.vizor.vault

import android.app.KeyguardManager
import android.content.Context
import android.os.PowerManager
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.nio.ByteBuffer

internal object AutoLockDelay {
    const val DEFAULT = 30
    fun valid(value: Any?): Boolean = value is Int && value in setOf(0, 30, 60)
}

/** Event codes of the shared Rust Auto-lock owner; a negative delay is unreadable. */
internal object AutoLockEvent { const val ACTIVE = 1; const val INACTIVE = 2; const val BACKGROUND = 3
    const val LOCK_NOW = 4; const val TIMER = 5; const val ADMISSION = 6 }
internal class AutoLockDecision(val lock: Boolean, val timerEpoch: Long = 0, val timerMs: Long = 0)

/** Rust owns the Auto-lock epoch, deadline and expiry; this keeps Activity coalescing and the lock request. */
internal class AndroidAutoLockOwner(
    private val readDelay: () -> Int,
    private val deviceSafe: () -> Boolean,
    private val scheduler: VaultScheduler,
    private val prepareFence: () -> (() -> Unit),
    private val withoutHost: () -> Unit = {},
    private val lockPending: () -> Boolean = { false },
    private val machine: (event: Int, nowMs: Long, deviceSafe: Boolean, delay: Int, epoch: Long) -> AutoLockDecision,
) {
    private val activities = linkedMapOf<Any, () -> Unit>()
    private val started = mutableSetOf<Any>()
    private var timer: AutoCloseable? = null
    private var lockRequested = false
    private var delivery: Any? = null

    @Synchronized fun attach(activity: Any, lock: () -> Unit) { activities[activity] = lock }

    @Synchronized fun start(activity: Any) {
        if (started.add(activity)) cancelTimer()
        checkBeforeAdmission(AutoLockEvent.ACTIVE)
    }

    @Synchronized fun pause() { report(AutoLockEvent.INACTIVE) }

    @Synchronized fun stop(activity: Any) {
        if (!started.remove(activity) || started.isNotEmpty()) return
        cancelTimer()
        if (!lockRequested) report(AutoLockEvent.BACKGROUND, runCatching(readDelay).getOrDefault(-1))
    }

    /** Last-host destruction is conservative: it cannot leave an orphaned drain executor. */
    @Synchronized fun detach(activity: Any): Boolean {
        stop(activity)
        activities.remove(activity)
        return activities.isEmpty().also {
            if (it) {
                lockImmediately()
                if (delivery == null) scheduler.main {
                    // onDestroy releases the outgoing Activity lease before this
                    // main-loop handoff can offer it to the process worker.
                    synchronized(this) {
                        if (activities.isEmpty()) scheduler.worker(withoutHost)
                    }
                }
            }
        }
    }

    @Synchronized fun checkBeforeAdmission(event: Int = AutoLockEvent.ADMISSION): Boolean {
        if (report(event).lock) return false
        if (started.isEmpty() || delivery != null || lockRequested && lockPending()) return false
        lockRequested = false
        return true
    }

    @Synchronized fun blocked() = lockRequested || delivery != null
    @Synchronized fun awaitingFence() = delivery != null

    @Synchronized fun lockImmediately() { report(AutoLockEvent.LOCK_NOW) }

    /** Rust returns a timer only after stop cancelled the last one or when the current one fires. */
    private fun report(event: Int, delay: Int = 0, epoch: Long = 0): AutoLockDecision = runCatching {
        machine(event, scheduler.now(), runCatching(deviceSafe).getOrDefault(false), delay, epoch)
    }.getOrDefault(AutoLockDecision(true)).also { decision ->
        if (decision.lock) requestLock() else if (decision.timerMs > 0) {
            timer = scheduler.timeout(decision.timerMs) { synchronized(this) { report(AutoLockEvent.TIMER, epoch = decision.timerEpoch) } }
        }
    }

    private fun requestLock() {
        if (lockRequested) return
        lockRequested = true
        cancelTimer()
        // Close local admission before queueing behind any long Rust step.
        val request = Any().also { delivery = it }
        val fence = prepareFence()
        scheduler.worker {
            fence()
            scheduler.main {
                synchronized(this) {
                    if (delivery === request) {
                        activities.values.lastOrNull()?.invoke() ?: scheduler.worker(withoutHost)
                        delivery = null
                    }
                }
            }
        }
    }

    private fun cancelTimer() { timer?.close(); timer = null }
}

internal object AndroidAutoLock {
    @Volatile private var owner: AndroidAutoLockOwner? = null
    // Lock drains can wait for cleanup on the ordinary protected-work queue.
    // Keep their process-lived executor separate from that queue and Activities.
    private val worker = java.util.concurrent.Executors.newSingleThreadExecutor()

    @Synchronized fun process(context: Context, selection: SessionSelection = AndroidSessionSelection.process): AndroidAutoLockOwner = owner ?: run {
        val app = context.applicationContext
        val store = AndroidVaultPresentationStore(VaultNamespace.directory(app.noBackupFilesDir.toPath(), "vault-presentation-v1"))
        val scheduler = object : VaultScheduler by SystemVaultScheduler() {
            override fun worker(body: () -> Unit) { worker.execute(body) }
        }
        AndroidAutoLockOwner({ read(store) }, { deviceSafe(app) }, scheduler,
            selection::prepareFence, selection::drainWithoutHost, selection::isDraining, this::rust).also { owner = it }
    }

    fun checkBeforeAdmission(): Boolean = owner?.checkBeforeAdmission() ?: true

    /** Packet: status, lock, background, entered, timer epoch, timer milliseconds; any failure locks. */
    private fun rust(event: Int, nowMs: Long, deviceSafe: Boolean, delay: Int, epoch: Long) =
        NativeBridge.autoLockEvent(event, nowMs, if (deviceSafe) 1 else 0, delay, epoch)?.takeIf { it.size == 32 }
            ?.let(ByteBuffer::wrap)?.takeIf { it.int == 0 }?.let { AutoLockDecision(it.int != 0, it.getLong(16), it.getLong(24)) }
            ?: AutoLockDecision(true)

    fun read(store: AndroidVaultPresentationStore): Int = store.readAutoLockDelay()

    fun write(store: AndroidVaultPresentationStore, delay: Int): Int = store.writeAutoLockDelay(delay)

    fun deviceSafe(context: Context): Boolean = runCatching {
        (context.getSystemService(Context.POWER_SERVICE) as? PowerManager)?.isInteractive == true &&
            (context.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager)?.isDeviceLocked == false
    }.getOrDefault(false)
}

/** Closed settings wire; only a completed native write and exact readback can succeed. */
internal class AndroidAutoLockSettings(
    private val read: () -> Int,
    private val write: (Int) -> Int,
    private val foreground: () -> Boolean,
    private val failed: () -> Unit,
) {
    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        if (call.method !in setOf("autoLockRead", "autoLockSet")) return false
        val fields = call.arguments as? Map<*, *>
        val set = call.method == "autoLockSet"
        if (fields?.keys != (if (set) setOf("version", "delaySeconds") else setOf("version")) ||
            fields["version"] !is Int || fields["version"] != 1 || (set && !AutoLockDelay.valid(fields["delaySeconds"]))) {
            result.error("invalid_argument", "Invalid auto-lock setting.", null)
        } else if (set && !foreground()) {
            failed()
            result.error("auto_lock_unavailable", "Auto-lock setting is unavailable.", null)
        } else try {
            val delay = if (set) write(fields["delaySeconds"] as Int) else read()
            result.success(mapOf("version" to 1, "delaySeconds" to delay))
        } catch (_: Exception) {
            failed()
            result.error("auto_lock_unavailable", "Auto-lock setting is unavailable.", null)
        }
        return true
    }
}
