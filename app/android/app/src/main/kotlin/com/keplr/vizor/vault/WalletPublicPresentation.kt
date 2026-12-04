package com.keplr.vizor.vault

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodChannel

internal enum class WalletPublicSurface(val wire: String) {
    WAITING("waiting"), HOME("home"), WELCOME("welcome"), ENTRY_FAILURE("entryFailure"), LOCK_FAILURE("lockFailure"),
}

/** Native-owned public frame identity, independent of authentication/results. */
internal class WalletPublicFrame(
    val epoch: Long,
    private val current: () -> Boolean,
    private val accepted: (WalletPublicSurface) -> Unit,
    initialSurface: WalletPublicSurface = WalletPublicSurface.WAITING,
) {
    var revision = 1L
        private set
    var surface = initialSurface
        private set
    private var retired = false
    private var acknowledged = false
    val isAcknowledged get() = acknowledged

    init { require(epoch > 0) }
    fun fields(): Map<String, Any> = mapOf<String, Any>(
        "version" to 2, "epoch" to epoch, "revision" to revision, "surface" to surface.wire)

    fun replace(next: WalletPublicSurface): Boolean {
        if (!isCurrent()) return false
        revision = Math.addExact(revision, 1)
        surface = next
        acknowledged = false
        return true
    }

    fun isCurrent(): Boolean = !retired && current()
    fun retire() { retired = true }

    fun renderedReply(value: Any?): Boolean? {
        val fields = value as? Map<*, *> ?: return null
        fun integer(value: Any?): Long? = when (value) { is Int -> value.toLong(); is Long -> value; else -> null }
        if (fields.keys != setOf("version", "epoch", "revision", "surface", "rendered") ||
            fields["version"] !is Int || fields["version"] != 2 || integer(fields["epoch"]) != epoch ||
            integer(fields["revision"]) != revision || replySurface(fields["surface"]) == null) return null
        return fields["rendered"] as? Boolean
    }

    fun rendered(value: Any?): Boolean {
        if (!isCurrent() || acknowledged || renderedReply(value) != true) return false
        acknowledged = true
        accepted(checkNotNull(replySurface((value as Map<*, *>)["surface"])))
        return true
    }

    /** An actual safe failure can never establish Home authority. */
    private fun replySurface(value: Any?): WalletPublicSurface? = when {
        value == surface.wire -> surface
        surface == WalletPublicSurface.HOME && value == WalletPublicSurface.ENTRY_FAILURE.wire -> WalletPublicSurface.ENTRY_FAILURE
        else -> null
    }
}

/** The shared v2 path only publishes public opaque frames; it grants no custody. */
internal class WalletPublicPresentationHost(
    private val channel: MethodChannel,
    private val currentWindow: () -> Boolean,
) : AutoCloseable {
    private val main = Handler(Looper.getMainLooper())
    private var attached = false
    private var closed = false
    private var pending: WalletPublicFrame? = null
    private var readiness = 0L
    private var emitted: WalletPublicFrame? = null

    fun attach(arguments: Any?, reply: MethodChannel.Result) {
        check(Looper.myLooper() == Looper.getMainLooper())
        val fields = arguments as? Map<*, *>
        if (closed || fields?.keys != setOf("version") || fields["version"] !is Int || fields["version"] != 2) {
            reply.error("invalid_argument", "Invalid public presentation attachment.", null)
            return
        }
        attached = true
        readiness = Math.addExact(readiness, 1)
        reply.success(mapOf("version" to 2, "attached" to true))
        main.post { pending?.let(::clientReady) }
    }

    fun publish(
        surface: WalletPublicSurface,
        current: () -> Boolean,
        accepted: (WalletPublicSurface) -> Unit,
    ): WalletPublicFrame {
        check(Looper.myLooper() == Looper.getMainLooper())
        pending?.retire()
        val frame = WalletPublicFrame(nextWalletEntryPresentationEpoch(), current, accepted, surface)
        pending = frame
        emit(frame)
        return frame
    }

    fun replace(frame: WalletPublicFrame, surface: WalletPublicSurface) {
        check(Looper.myLooper() == Looper.getMainLooper())
        if (pending === frame && frame.replace(surface)) emit(frame)
    }

    private fun emit(frame: WalletPublicFrame) {
        if (!attached || closed || pending !== frame || !currentWindow() || !frame.isCurrent()) return
        val revision = frame.revision
        val sentAtReadiness = readiness
        emitted = frame
        fun retireCurrentRevision() {
            if (pending === frame && frame.revision == revision) frame.retire()
        }
        try { channel.invokeMethod("walletEntryPresentation", frame.fields(), object : MethodChannel.Result {
            override fun success(result: Any?) {
                if (closed || pending !== frame || frame.revision != revision || !currentWindow()) return
                when (frame.renderedReply(result)) {
                    true -> frame.rendered(result)
                    false -> if (readiness > sentAtReadiness) main.post { clientReady(frame) }
                    null -> frame.retire()
                }
            }
            override fun error(code: String, message: String?, details: Any?) = retireCurrentRevision()
            override fun notImplemented() = retireCurrentRevision()
        }) } catch (_: RuntimeException) { retireCurrentRevision() }
    }

    private fun clientReady(frame: WalletPublicFrame) {
        if (closed || pending !== frame || !frame.isCurrent()) return
        if (emitted === frame && !frame.replace(frame.surface)) return
        emit(frame)
    }

    override fun close() {
        check(Looper.myLooper() == Looper.getMainLooper())
        closed = true
        attached = false
        pending?.retire()
        pending = null
    }
}
