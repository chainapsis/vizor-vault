package com.keplr.vizor.vault

import android.app.KeyguardManager
import android.content.Context
import android.os.PowerManager
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

internal object AutoLockDelay {
    const val DEFAULT = 30
    fun valid(value: Any?): Boolean = value is Int && value in setOf(0, 30, 60)
}

/** Process-wide selection deadline only. Private-operation retirement never waits for it. */
internal class AndroidAutoLockOwner(
    private val readDelay: () -> Int,
    private val deviceSafe: () -> Boolean,
    private val scheduler: VaultScheduler,
    private val fence: () -> Unit,
) {
    private val activities = linkedMapOf<Any, () -> Unit>()
    private val started = mutableSetOf<Any>()
    private var generation = 0L
    private var deadline: Long? = null
    private var timer: AutoCloseable? = null
    private var lockRequested = false
    private var delivery: Any? = null

    @Synchronized fun attach(activity: Any, lock: () -> Unit) { activities[activity] = lock }

    @Synchronized fun start(activity: Any) {
        checkBeforeAdmission()
        if (!started.add(activity)) return
        cancelTimer()
        deadline = null
        lockRequested = false
    }

    @Synchronized fun stop(activity: Any) {
        if (!started.remove(activity) || started.isNotEmpty()) return
        cancelTimer()
        if (lockRequested) { deadline = null; return }
        val delay = runCatching { readDelay().also { check(AutoLockDelay.valid(it)) } }.getOrDefault(0)
        deadline = Math.addExact(scheduler.now(), delay * 1_000L)
        if (!safe() || delay == 0) lockImmediately() else schedule()
    }

    /** Last-host destruction is conservative: it cannot leave an orphaned drain executor. */
    @Synchronized fun detach(activity: Any): Boolean {
        stop(activity)
        activities.remove(activity)
        if (activities.isNotEmpty()) return false
        lockImmediately()
        return true
    }

    @Synchronized fun checkBeforeAdmission(): Boolean {
        if (!safe() || deadline?.let { scheduler.now() >= it } == true) {
            lockImmediately()
            return false
        }
        else if (started.isNotEmpty() && deadline == null && delivery == null) lockRequested = false
        return true
    }

    @Synchronized fun lockImmediately() {
        if (lockRequested) return
        lockRequested = true
        cancelTimer()
        deadline = null
        // Close native admission synchronously, even if the main loop or OS was suspended.
        fence()
        val request = Any().also { delivery = it }
        scheduler.main {
            synchronized(this) {
                if (delivery === request) {
                    delivery = null
                    activities.values.lastOrNull()?.invoke()
                }
            }
        }
    }

    private fun safe() = runCatching(deviceSafe).getOrDefault(false)

    private fun schedule() {
        val epoch = generation
        val due = checkNotNull(deadline)
        timer = scheduler.timeout((due - scheduler.now()).coerceAtLeast(0)) {
            synchronized(this) {
                if (epoch != generation || deadline != due || started.isNotEmpty()) return@synchronized
                timer = null
                if (scheduler.now() >= due || !safe()) lockImmediately() else schedule()
            }
        }
    }

    private fun cancelTimer() { generation++; timer?.close(); timer = null }
}

internal object AndroidAutoLock {
    @Volatile private var owner: AndroidAutoLockOwner? = null
    @Volatile private var settingFault = false

    @Synchronized fun process(context: Context): AndroidAutoLockOwner = owner ?: run {
        val app = context.applicationContext
        val store = AndroidVaultPresentationStore(VaultNamespace.directory(app.noBackupFilesDir.toPath(), "vault-presentation-v1"))
        AndroidAutoLockOwner({ read(store) }, { deviceSafe(app) }, SystemVaultScheduler(),
            AndroidWalletLockAdmission.process::fence).also { owner = it }
    }

    fun checkBeforeAdmission(): Boolean = owner?.checkBeforeAdmission() ?: true

    fun read(store: AndroidVaultPresentationStore): Int {
        if (settingFault) throw VaultPresentationStorageException()
        return try { store.readAutoLockDelay() }
        catch (failure: Exception) { settingFault = true; throw failure }
    }

    fun write(store: AndroidVaultPresentationStore, delay: Int): Int = try {
        store.writeAutoLockDelay(delay).also { settingFault = false }
    } catch (failure: Exception) { settingFault = true; throw failure }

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
