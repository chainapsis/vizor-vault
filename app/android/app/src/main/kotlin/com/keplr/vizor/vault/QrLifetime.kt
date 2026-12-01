package com.keplr.vizor.vault

/** Native-authoritative lifetime captured for one logical QR exchange phase. */
internal sealed class AndroidQrLifetime {
    data class Timed(val deadline: Long) : AndroidQrLifetime()
    data object Untimed : AndroidQrLifetime()

    fun tightened(kind: Int, remainingMs: Int, now: Long): AndroidQrLifetime? {
        val observed = capture(kind, remainingMs, now) ?: return null
        return when {
            this is Untimed && observed is Untimed -> Untimed
            this is Timed && observed is Timed -> Timed(minOf(deadline, observed.deadline))
            else -> null
        }
    }

    fun failure(now: Long): VaultFailureCode? =
        if (this is Timed && now >= deadline) VaultFailureCode.EXPIRED else null

    /** Protected reads, authentication and signing always retain a finite cap. */
    fun protectedActionDeadline(now: Long, budgetMs: Long = PROTECTED_ACTION_MILLIS): Long? = when (this) {
        Untimed -> now + budgetMs
        is Timed -> if (now < deadline) minOf(deadline, now + budgetMs) else null
    }

    fun remainingMilliseconds(now: Long): Int? = when (this) {
        Untimed -> null
        is Timed -> (deadline - now).coerceIn(0, Int.MAX_VALUE.toLong()).toInt()
    }

    fun channelValue(now: Long): Map<String, Any>? = when (this) {
        Untimed -> mapOf("kind" to "untimed")
        is Timed -> remainingMilliseconds(now)?.takeIf { it > 0 }?.let {
            mapOf("kind" to "timed", "remainingMs" to it)
        }
    }

    companion object {
        const val TIMED_TAG = 1
        const val UNTIMED_TAG = 2
        const val MAXIMUM_PHASE_MILLIS = 300_000
        const val PROTECTED_ACTION_MILLIS = 120_000L

        fun capture(kind: Int, remainingMs: Int, now: Long): AndroidQrLifetime? = when (kind) {
            TIMED_TAG -> remainingMs.takeIf { it in 1..MAXIMUM_PHASE_MILLIS }
                ?.let { Timed(now + it) }
            UNTIMED_TAG -> if (remainingMs == 0) Untimed else null
            else -> null
        }

        fun validatesChannelValue(value: Any?): Boolean {
            val source = value as? Map<*, *> ?: return false
            return when (source["kind"]) {
                "untimed" -> source.keys == setOf("kind")
                "timed" -> source.keys == setOf("kind", "remainingMs") &&
                    (source["remainingMs"] as? Int)?.let { it in 1..MAXIMUM_PHASE_MILLIS } == true
                else -> false
            }
        }
    }
}

internal data class AndroidQrLifetimeLease(
    val lease: ByteArray,
    val lifetime: AndroidQrLifetime,
) : AutoCloseable {
    override fun close() = lease.fill(0)
}
