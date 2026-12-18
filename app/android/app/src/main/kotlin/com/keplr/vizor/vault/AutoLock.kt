package com.keplr.vizor.vault

import android.app.KeyguardManager
import android.content.Context
import android.os.PowerManager
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.nio.ByteBuffer

internal object AutoLockDelay {
    const val DEFAULT = 30
    fun valid(value: Any?): Boolean = value is Int && value in AUTO_LOCK_DELAYS
}

internal class LifecycleResult(val effects: Int = 0, val reply: Int = 0, val flags: Int = 0,
    val ticket: Long = 0, val wakeMs: Long = 0, val status: Int = 0) {
    companion object {
        /** A lost result admits nothing, covers, and asks again. */
        val lost = LifecycleResult(LifecycleEffect.COVER or LifecycleEffect.RETIRE or LifecycleEffect.STOP or
            LifecycleEffect.RELEASE_CAMERA or LifecycleEffect.PUBLISH, LifecycleReply.STORAGE, wakeMs = 1_000,
            status = VaultStatusCode.INTERNAL)
        /** Packet: status, effects, reply, flags, ticket, wake milliseconds. */
        fun decode(packet: ByteArray?) = packet?.takeIf { it.size == 32 }?.let(ByteBuffer::wrap)
            ?.let { val status = it.int; LifecycleResult(it.int, it.int, it.int, it.long, it.long, status) } ?: lost
    }
}

/** Rust owns classification, mailbox, selection and retirement for one unified flow. */
internal interface UnifiedFlowNative {
    fun event(event: Int, ticket: Long, facts: Int): LifecycleResult
    fun fragment(ticket: Long, bytes: ByteArray): LifecycleResult
    fun state(ticket: Long): Int; fun progress(ticket: Long): Long
    fun adoptAddress(ticket: Long): Int; fun adoptRound(ticket: Long): ByteArray?
    fun consume(ticket: Long, revision: Int): Int
    fun report(ticket: Long, report: Int, value: Int, extra: Int): LifecycleResult
    fun flowCodeNamed(name: String): Int
    fun selectedRead(ticket: Long, id: String, handle: String): String?
    fun selectedEvent(ticket: Long, event: ByteArray, handle: String, progress: Long): LifecycleResult
    fun notice(ticket: Long): String?
}

/**
 * Reports lifecycle, Lock and hidden close to their one Rust owner and runs
 * what it returns: effects from the lowest bit up, one timer, one worker step.
 * It outlives every Activity, so a Lock finishes after the last one is gone.
 * Everything here belongs to the main thread except an admission check.
 */
internal class AndroidLifecycleDriver(
    private val deviceSafe: () -> Boolean,
    private val scheduler: VaultScheduler,
    private val rust: (event: Int, nowMs: Long, facts: Int, arg: Long) -> LifecycleResult,
) : AddressFlowNative, UnifiedFlowNative {
    interface Host { fun lifecycleFacts(): Int; fun lifecycleEffect(effect: Int) }
    private val hosts = linkedSetOf<Host>()
    private val started = mutableSetOf<Host>()
    /** The callers each waiting ticket still owes an answer. */
    private val replies = mutableMapOf<Long, MutableList<(Int) -> Unit>>()
    private var timer: AutoCloseable? = null

    fun attach(host: Host) { hosts.add(host) }
    fun start(host: Host) {
        // The last started host is the one a user sees and the one facts describe.
        if (hosts.remove(host)) hosts.add(host)
        started.add(host); active()
    }
    fun active() = admitted(send(LifecycleEvent.ACTIVE))
    /** Only the paused screen and a replaced one are addressed alone. */
    fun pause(host: Host) { send(LifecycleEvent.INACTIVE, host = host) }
    fun replaceScreen(host: Host) { send(LifecycleEvent.DETACHED, host = host) }
    fun stop(host: Host) {
        if (started.remove(host) && started.isEmpty()) send(LifecycleEvent.BACKGROUND)
    }
    /** Losing the last host is conservative: it always asks for a Lock. */
    fun detach(host: Host) {
        stop(host)
        send(LifecycleEvent.DETACHED, 1, host)
        hosts.remove(host)
        if (hosts.isEmpty()) lockImmediately()
    }
    /** [screenLost]: this process can no longer show private work. */
    fun lockImmediately(screenLost: Boolean = false) { send(LifecycleEvent.LOCK_NOW, if (screenLost) 1 else 0) }
    fun checkBeforeAdmission() = admitted(send(LifecycleEvent.ADMISSION))
    /** Asks for the one next timer after Rust started something that can expire. */
    fun wake() { send(LifecycleEvent.WAKE) }

    /** [reply] runs now, or when Rust answers the ticket it granted. */
    fun request(event: Int, arg: Long = 0, reply: (Int) -> Unit) {
        val result = send(event, arg)
        if (result.reply != 0) reply(result.reply) else replies.getOrPut(result.ticket) { mutableListOf() }.add(reply)
    }

    override fun event(event: Int, ticket: Long, facts: Int) = send(event, ticket, own = facts)
    override fun fragment(ticket: Long, text: ByteArray) =
        LifecycleResult.decode(NativeBridge.flowFragment(ticket, text)).also { apply(it, 0) }
    override fun snapshot(ticket: Long) = NativeBridge.flowSnapshot(ticket)
    override fun verify(ticket: Long) = NativeBridge.addressVerify(ticket)
    var unifiedAdmission: () -> AndroidRustAdmission? = { null }
    override fun state(ticket: Long): Int = NativeBridge.flowState(ticket)
    override fun progress(ticket: Long): Long = NativeBridge.flowProgress(ticket)
    override fun adoptAddress(ticket: Long): Int = (unifiedAdmission() ?: AndroidRustAdmission()).transition { NativeBridge.unifiedScanAdoptAddress(ticket) }
    override fun adoptRound(ticket: Long): ByteArray? = (unifiedAdmission() ?: AndroidRustAdmission()).transition { NativeBridge.unifiedScanAdoptRound(ticket) }
    override fun consume(ticket: Long, revision: Int): Int = NativeBridge.flowConsume(ticket, revision)
    override fun report(ticket: Long, report: Int, value: Int, extra: Int): LifecycleResult = LifecycleResult.decode(NativeBridge.unifiedReport(ticket, report, value, extra)).also { apply(it, 0) }
    override fun flowCodeNamed(name: String): Int = NativeBridge.flowCodeNamed(name)
    override fun selectedRead(ticket: Long, id: String, handle: String): String? = NativeBridge.flowSelectedRead(ticket, id, handle)
    override fun selectedEvent(ticket: Long, event: ByteArray, handle: String, progress: Long): LifecycleResult = LifecycleResult.decode(NativeBridge.flowSelectedEvent(ticket, event, handle, progress)).also { apply(it, 0) }
    override fun notice(ticket: Long): String? = NativeBridge.flowNotice(ticket)

    private fun admitted(result: LifecycleResult) = result.flags and LifecycleFlag.ADMITTED != 0

    private fun send(event: Int, arg: Long = 0, host: Host? = null, own: Int? = null): LifecycleResult {
        // Any thread may ask for an admission, so it reads only the device.
        val facts = own ?: if (event == LifecycleEvent.ADMISSION) 0 else (host ?: hosts.lastOrNull())?.lifecycleFacts() ?: 0
        val safe = if (runCatching(deviceSafe).getOrDefault(false)) AdmissionFact.DEVICE_SAFE else 0
        val result = report(event, facts or safe, arg)
        val ticket = if (event == LifecycleEvent.WAKE) arg else 0
        if (runCatching(scheduler::requireMain).isSuccess) apply(result, ticket, host) else scheduler.main { apply(result, ticket) }
        return result
    }

    private fun report(event: Int, facts: Int, arg: Long) =
        runCatching { rust(event, scheduler.now(), facts, arg) }.getOrDefault(LifecycleResult.lost)

    private fun apply(result: LifecycleResult, ticket: Long, host: Host? = null) {
        // First, because an effect may report again and its timer is the newer one.
        if (result.wakeMs > 0) {
            timer?.close()
            timer = scheduler.timeout(result.wakeMs) {
                replies.keys.sorted().ifEmpty { listOf(0L) }.forEach { send(LifecycleEvent.WAKE, it) }
            }
        }
        for (bit in 0 until Int.SIZE_BITS) if (result.effects and (1 shl bit) != 0)
            (host?.let(::listOf) ?: hosts.toList()).forEach { it.lifecycleEffect(1 shl bit) }
        if (result.flags and LifecycleFlag.DRAIN != 0) scheduler.worker {
            val step = report(LifecycleEvent.DRAIN, 0, 0)
            scheduler.main { apply(step, 0) }
        }
        if (result.reply != 0) replies.remove(ticket)?.forEach { runCatching { it(result.reply) } }
    }
}

internal object AndroidAutoLock {
    @Volatile private var driver: AndroidLifecycleDriver? = null
    // Lock drains can wait for cleanup on the ordinary protected-work queue.
    // Keep their process-lived executor separate from that queue and Activities.
    private val worker = java.util.concurrent.Executors.newSingleThreadExecutor()

    @Synchronized fun process(context: Context): AndroidLifecycleDriver = driver ?: run {
        val app = context.applicationContext
        val scheduler = object : VaultScheduler by SystemVaultScheduler() {
            override fun worker(body: () -> Unit) { worker.execute(body) }
        }
        val created = AndroidLifecycleDriver({ deviceSafe(app) }, scheduler) { event, nowMs, facts, arg ->
            LifecycleResult.decode(NativeBridge.lifecycleEvent(event, nowMs, facts, arg))
        }.also { driver = it }
        val path = AndroidPolicySettings.directory(app)
        worker.execute {
            val (status, _) = AndroidPolicySettings.callHere(
                PolicySetting.AUTO_LOCK, PolicyOp.BOOTSTRAP, 0, 0, path,
            )
            if (status != VaultStatusCode.OK) scheduler.main { created.lockImmediately() }
        }
        created
    }

    fun checkBeforeAdmission(): Boolean = driver?.checkBeforeAdmission() ?: true

    fun deviceSafe(context: Context): Boolean = runCatching {
        (context.getSystemService(Context.POWER_SERVICE) as? PowerManager)?.isInteractive == true &&
            (context.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager)?.isDeviceLocked == false
    }.getOrDefault(false)
}

/** Closed settings wire; only a completed native write and exact readback can succeed. */
internal class AndroidAutoLockSettings(
    private val failed: () -> Unit,
    private val dispatch: (op: Int, value: Int, completion: (Int, Int) -> Unit) -> Unit,
) {
    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        if (call.method !in setOf("autoLockRead", "autoLockSet")) return false
        val fields = call.arguments as? Map<*, *>
        val set = call.method == "autoLockSet"
        if (fields?.keys != (if (set) setOf("version", "delaySeconds") else setOf("version")) ||
            fields["version"] !is Int || fields["version"] != 1 || (set && !AutoLockDelay.valid(fields["delaySeconds"]))) {
            result.error("invalid_argument", "Invalid auto-lock setting.", null)
        } else dispatch(
            if (set) PolicyOp.SET else PolicyOp.READ,
            if (set) fields["delaySeconds"] as Int else 0,
        ) { status, delay ->
            if (status == VaultStatusCode.OK) {
                result.success(mapOf("version" to 1, "delaySeconds" to delay))
            } else {
                failed()
                result.error("auto_lock_unavailable", "Auto-lock setting is unavailable.", null)
            }
        }
        return true
    }
}
