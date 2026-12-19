package com.keplr.vizor.vault

import android.content.Context
import android.os.Looper
import android.view.Window
import android.view.WindowManager
import java.nio.ByteBuffer
import java.nio.CharBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction
import java.nio.charset.StandardCharsets
import java.time.Clock
import java.time.YearMonth
import java.util.concurrent.Executor

/** Transport bounds only. Rust's vault-name rule (SECURITY.md) judges the content. */
internal object VaultAccountName {
    const val MAX_UTF8_BYTES = VaultLimits.VAULT_NAME_BYTES

    fun withinTransportBounds(value: String): String? {
        val encoded = try {
            StandardCharsets.UTF_8.newEncoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
                .encode(CharBuffer.wrap(value))
        } catch (_: CharacterCodingException) { return null }
        return value.takeIf { encoded.remaining() <= MAX_UTF8_BYTES }
    }
}

internal object PresentationRequest {
    private val sessionPattern = Regex("^[0-9a-f]{16}$")

    fun lockWallet(arguments: Any?): Boolean? {
        if (read(arguments)) return false
        val source = arguments as? Map<*, *> ?: return null
        if (source.keys != setOf("version", "publicFramePainted") ||
            !read(source - "publicFramePainted")) return null
        return source["publicFramePainted"] as? Boolean
    }

    fun read(arguments: Any?): Boolean {
        val source = arguments as? Map<*, *> ?: return false
        return source.keys == setOf("version") && source["version"] is Int && source["version"] == 1
    }

    fun slotRead(arguments: Any?): Boolean {
        val source = arguments as? Map<*, *> ?: return false
        return source.keys == setOf("version") && source["version"] is Int && source["version"] == 2
    }

    fun slotWrite(arguments: Any?): Triple<String, String, Int?>? {
        val source = arguments as? Map<*, *> ?: return null
        if ((source.keys != setOf("version", "name", "session") &&
             source.keys != setOf("version", "name", "session", "avatar")) ||
            source["version"] !is Int || source["version"] != 2) return null
        val name = (source["name"] as? String)?.let(VaultAccountName::withinTransportBounds) ?: return null
        val session = (source["session"] as? String)?.takeIf(sessionPattern::matches) ?: return null
        val avatar = if (source.containsKey("avatar")) {
            VaultAvatarId.parse(source["avatar"] as? String ?: return null) ?: return null
        } else null
        return Triple(name, session, avatar)
    }

    fun session(arguments: Any?, expectedKeys: Set<String>): String? {
        val source = arguments as? Map<*, *> ?: return null
        if (source.keys != expectedKeys || source["version"] !is Int || source["version"] != 2) return null
        return (source["session"] as? String)?.takeIf(sessionPattern::matches)
    }

    fun sessionBytes(value: String): ByteArray? = value.takeIf(sessionPattern::matches)?.let { hex ->
        ByteArray(8) { index -> hex.substring(index * 2, index * 2 + 2).toInt(16).toByte() }
    }
    fun displayIdentity(arguments: Any?): Pair<ByteArray, ULong>? {
        val source = arguments as? Map<*, *> ?: return null
        val session = session(source, setOf("version", "session", "viewingGeneration")) ?: return null
        val wire = source["viewingGeneration"] as? String ?: return null
        if (wire.length !in 1..20) return null
        val generation = wire.toULongOrNull()?.takeIf { it > 0uL && it.toString() == wire } ?: return null
        return (sessionBytes(session) ?: return null) to generation
    }

    fun beginQr(arguments: Any?): Pair<String, Boolean>? {
        val source = arguments as? Map<*, *> ?: return null
        if (source.keys != setOf("version", "id", "boostBrightness") || source["version"] !is Int || source["version"] != 1) return null
        val id = source["id"] as? String ?: return null
        val boost = source["boostBrightness"] as? Boolean ?: return null
        return id.takeIf(::isId)?.let { it to boost }
    }

    fun endQr(arguments: Any?): String? {
        val source = arguments as? Map<*, *> ?: return null
        if (source.keys != setOf("version", "id") || source["version"] !is Int || source["version"] != 1) return null
        return (source["id"] as? String)?.takeIf(::isId)
    }

    private fun isId(id: String) = id.length == 64 && id.all { it in '0'..'9' || it in 'a'..'f' }
}

/** Warm worker relay for the Rust-owned settings policy and its storage area. */
internal object AndroidPolicySettings {
    @Volatile private var installed = false

    fun directory(context: Context): ByteArray =
        VaultNamespace.directory(context.applicationContext.noBackupFilesDir.toPath(), "vault-policy-v1")
            .toString().toByteArray(Charsets.UTF_8)

    @Synchronized
    private fun ensureInstalled(path: ByteArray): Boolean {
        if (installed) return true
        if (NativeBridge.storageInstall(StorageArea.POLICY, path) != VaultStatusCode.OK) return false
        installed = true
        return true
    }

    private data class PolicyReply(val status: Int, val value: Int, val flags: Int)

    private fun decodePolicy(packet: ByteArray?): PolicyReply? {
        if (packet == null || packet.size != 12) return null
        val fields = ByteBuffer.wrap(packet)
        return PolicyReply(fields.int, fields.int, fields.int)
    }

    /** Runs on the existing Rust worker, never the main thread. */
    fun callHere(
        setting: Int,
        op: Int,
        value: Int,
        facts: Int,
        path: ByteArray,
        localDay: Int = WalletSecurityLog.localEpochDayInt(),
        onLogFlush: (() -> Unit)? = null,
    ): Pair<Int, Int> {
        check(Looper.myLooper() != Looper.getMainLooper()) { "Policy storage must run on the worker" }
        if (!ensureInstalled(path)) return VaultStatusCode.UNAVAILABLE to 0
        val reply = decodePolicy(NativeBridge.policySettingLogged(setting, op, value, facts, localDay))
            ?: return VaultStatusCode.UNAVAILABLE to 0
        if (reply.status == VaultStatusCode.OK && (reply.flags and SecurityFlag.LOG_FLUSH) != 0) {
            onLogFlush?.invoke()
        }
        return reply.status to reply.value
    }

    fun dispatch(
        setting: Int,
        op: Int,
        value: Int,
        facts: Int,
        path: ByteArray,
        worker: Executor,
        main: Executor,
        onLogFlush: (() -> Unit)? = null,
        completion: (Int, Int) -> Unit,
    ) {
        val localDay = WalletSecurityLog.localEpochDayInt()
        worker.execute {
            val answer = runCatching { callHere(setting, op, value, facts, path, localDay, onLogFlush) }
                .getOrDefault(VaultStatusCode.UNAVAILABLE to 0)
            main.execute { completion(answer.first, answer.second) }
        }
    }

    /** Memory-only cached read for a main-thread observer; no file I/O. */
    fun readCached(setting: Int): Pair<Int, Int> {
        if (!installed) return VaultStatusCode.UNAVAILABLE to 0
        val reply = decodePolicy(NativeBridge.policySettingLogged(setting, PolicyOp.READ_CACHED, 0, 0, 0))
            ?: return VaultStatusCode.UNAVAILABLE to 0
        return reply.status to reply.value
    }
}

internal object VaultSetupMonth {
    fun local(clock: Clock = Clock.systemDefaultZone()): String = YearMonth.now(clock).toString()

    /** Command 14 setup metadata: origin (1 created or 2 restored) + YYYY-MM. */
    fun setupCommand(origin: Int, month: String): ByteArray =
        byteArrayOf(origin.toByte()) + month.toByteArray(Charsets.US_ASCII)
}

internal interface QrPresentationEffects {
    data class Snapshot(
        val keepScreenOn: Boolean,
        val brightness: Float,
        val appliedBrightness: Float?,
        val idleOwner: String? = null,
    )
    fun begin(id: String, boostBrightness: Boolean): Snapshot
    fun end(snapshot: Snapshot)
}

/** Keeps the window awake until the last visible presentation owner leaves. */
internal class AndroidIdlePreferenceController(
    private val read: () -> Boolean,
    private val write: (Boolean) -> Unit,
    private val scheduler: VaultScheduler,
) {
    private var prior: Boolean? = null
    private val owners = mutableSetOf<String>()
    private val secretOwners = mutableSetOf<Any>()

    @Synchronized fun begin(owner: String): Boolean {
        scheduler.requireMain()
        if (owners.add(owner)) ensureGrant()
        return true
    }

    @Synchronized fun beginSecret(owner: Any) {
        scheduler.requireMain()
        if (secretOwners.add(owner)) ensureGrant()
    }

    @Synchronized fun endSecret(owner: Any): Boolean {
        scheduler.requireMain()
        if (!secretOwners.remove(owner)) return false
        restoreIfUnowned()
        return true
    }

    @Synchronized fun end(owner: String): Boolean {
        scheduler.requireMain()
        if (!owners.remove(owner)) return false
        restoreIfUnowned()
        return true
    }

    private fun ensureGrant() {
        if (prior == null) prior = read()
        if (!read()) write(true)
    }

    private fun restoreIfUnowned() {
        if (owners.isNotEmpty() || secretOwners.isNotEmpty()) return
        val captured = prior
        prior = null
        captured?.let { if (read() != it) write(it) }
    }
}

internal class AndroidRequestKeepAwakeController(private val idle: AndroidIdlePreferenceController) {
    private var id: String? = null
    @Synchronized fun begin(id: String): Boolean {
        this.id?.let { return it == id }
        if (!idle.begin("request:$id")) return false
        this.id = id
        return true
    }
    @Synchronized fun end(id: String): Boolean {
        if (this.id != id) return false
        this.id = null
        return idle.end("request:$id")
    }
    @Synchronized fun revokeAll(): Boolean {
        val current = id ?: return false
        id = null
        return idle.end("request:$current")
    }
}

internal class AndroidWindowQrPresentationEffects(
    private val window: Window,
    private val idle: AndroidIdlePreferenceController = AndroidIdlePreferenceController(
        { window.attributes.flags and WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON != 0 },
        { enabled -> if (enabled) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON) else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON) },
        SystemVaultScheduler(),
    ),
) : QrPresentationEffects {
    override fun begin(id: String, boostBrightness: Boolean): QrPresentationEffects.Snapshot {
        val previousKeep = window.attributes.flags and WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON != 0
        val previousBrightness = window.attributes.screenBrightness
        idle.begin("qr:$id")
        val applied = if (boostBrightness) 1.0f else null
        if (applied != null) window.attributes = window.attributes.apply { screenBrightness = applied }
        return QrPresentationEffects.Snapshot(previousKeep, previousBrightness, applied, "qr:$id")
    }

    override fun end(snapshot: QrPresentationEffects.Snapshot) {
        snapshot.appliedBrightness?.let { applied ->
            if (window.attributes.screenBrightness == applied) {
                window.attributes = window.attributes.apply { screenBrightness = snapshot.brightness }
            }
        }
        snapshot.idleOwner?.let(idle::end)
    }
}

/** Holds the lease and the brightness to restore. Rust decides who may show. */
internal class QrPresentationController(private val effects: QrPresentationEffects,
    private val decide: (facts: Int) -> Int = { NativeBridge.qrDisplay(it) }) {
    private data class Lease(val id: String, val snapshot: QrPresentationEffects.Snapshot)
    private var lease: Lease? = null

    @Synchronized
    fun begin(id: String, facts: Int): Boolean {
        val held = lease
        val shown = decide(if (held != null && held.id != id) facts or QrDisplay.HELD else facts)
        if (shown and QrDisplay.SHOW == 0) return false
        if (held == null) lease = Lease(id, effects.begin(id, shown and QrDisplay.BRIGHT != 0))
        return true
    }

    @Synchronized
    fun end(id: String): Boolean {
        val existing = lease ?: return false
        if (existing.id != id) return false
        lease = null
        effects.end(existing.snapshot)
        return true
    }

    @Synchronized
    fun revoke(id: String) { end(id) }

    @Synchronized
    fun revokeAll() {
        val existing = lease ?: return
        lease = null
        effects.end(existing.snapshot)
    }
}
