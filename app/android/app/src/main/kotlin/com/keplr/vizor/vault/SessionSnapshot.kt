package com.keplr.vizor.vault

import java.nio.ByteBuffer
import org.json.JSONObject

/** Metadata decoded from the one Rust owner; this adapter holds no policy/cache. */
internal data class SessionSnapshot(
    val selection: Int, val hidden: Int, val fault: Int, val revision: Long,
    val generation: ULong, val kind: Int, val flags: Int,
) {
    fun fields(): Map<String, Any> = mapOf("version" to 1, "revision" to revision.toString(),
        "selection" to listOf("locked", "open", "switching", "locking")[selection - 1],
        "hidden" to listOf("none", "opening", "open", "closing")[hidden],
        "fault" to if (fault == 0) "none" else "storage",
        "context" to contextFields(kind, generation), "lockFailed" to (flags and SnapshotFlag.LOCK_FAILED != 0), "addition" to (flags and SnapshotFlag.ADDITION != 0))
    companion object {
        fun decode(packet: ByteArray?): SessionSnapshot? {
            val b = SessionSnapshotResultPacket.decode(packet) ?: return null
            val status = b.status; val selection = b.selection; val hidden = b.hidden; val fault = b.fault
            val revision = b.revision; val generation = b.generation.toULong(); val kind = b.kind; val flags = b.flags
            if (status != 0 || selection !in 1..4 || hidden !in 0..3 || fault !in 0..1 ||
                revision <= 0 || kind !in 0..2 || (kind == 0) != (generation == 0uL) || flags and (3 or SnapshotFlag.RUST_OPERATION_ACTIVE or SnapshotFlag.PRIVATE_PRESENTATION).inv() != 0 ||
                kind != 0 && (selection != 2 || fault != 0) || kind == 1 && hidden != 0 || kind == 2 && hidden != 2) return null
            return SessionSnapshot(selection, hidden, fault, revision, generation, kind, flags)
        }
    }
}

private fun contextFields(kind: Int, generation: ULong): Map<String, String> =
    mapOf("kind" to listOf("unavailable", "base", "passphrase")[kind], "generation" to generation.toString())

internal data class SessionContextCheck(val required: Boolean, val kind: Int, val generation: ULong, val status: Int = 0) {
    val fields get() = contextFields(kind, generation)
    companion object {
        fun decode(packet: ByteArray?): SessionContextCheck? {
            val b = WalletContextCheckResultPacket.decode(packet) ?: return null
            val status = b.status; val required = b.required; val kind = b.kind; val reserved = b.reserved; val generation = b.generation.toULong()
            if (status != 0) return if (status in sessionContextErrors && required == 1 && kind == 0 && reserved == 0 && generation == 0uL)
                SessionContextCheck(true, 0, 0uL, status) else null
            if (required !in 0..1 || reserved != 0 ||
                required == 0 && (kind != 0 || generation != 0uL) ||
                required == 1 && (kind !in 1..2 || generation == 0uL)) return null
            return SessionContextCheck(required == 1, kind, generation)
        }
    }
}

internal interface SessionPresentationDriver {
    fun snapshot(nativeFault: Boolean): SessionSnapshot?
    fun check(stage: Int, metadata: ByteArray): SessionContextCheck?
}

internal object RustSessionPresentationDriver : SessionPresentationDriver {
    override fun snapshot(nativeFault: Boolean): SessionSnapshot? = runCatching {
        SessionSnapshot.decode(NativeBridge.sessionSnapshot(if (nativeFault) 1 else 0))
    }.getOrNull()
    override fun check(stage: Int, metadata: ByteArray): SessionContextCheck? = runCatching {
        require(metadata.size in 1..1024)
        val direct = ByteBuffer.allocateDirect(metadata.size)
        try {
            direct.put(metadata)
            SessionContextCheck.decode(NativeBridge.walletContextCheck(stage, direct, metadata.size))
        } finally { for (i in 0 until direct.capacity()) direct.put(i, 0) }
    }.getOrNull()
}

/** Whitelist scalar routing metadata only; never serialize the request/payload. */
internal fun sessionContextMetadata(method: String, arguments: Any?, reply: Any? = null): ByteArray {
    fun bounded(value: String): String {
        require(value.length <= 128 && value.all { it.code in 0x20..0x7e })
        return value
    }
    val fields = JSONObject().put("method", bounded(method))
    val request = arguments as? Map<*, *>
    for (key in listOf("contextKind", "contextGeneration", "id"))
        (request?.get(key) as? String)?.takeIf { it.length <= 128 && it.all { c -> c.code in 0x20..0x7e } }?.let { fields.put(key, it) }
    val value = reply as? Map<*, *>
    if (value != null) {
        val result = JSONObject()
        val version = value["version"]
        if (version is Int || version is Long) result.put("version", version)
        for (key in listOf("id", "ownerId", "phase", "outcome"))
            (value[key] as? String)?.takeIf { it.length <= 128 && it.all { c -> c.code in 0x20..0x7e } }?.let { result.put(key, it) }
        fields.put("reply", result)
    }
    return fields.toString().toByteArray(Charsets.UTF_8).also { require(it.size <= 1024) }
}
