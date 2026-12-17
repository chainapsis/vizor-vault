package com.keplr.vizor.vault

/**
 * Bounds how long one signing-round cleanup can stay silent.
 *
 * The watch never completes, shortens or fails the cleanup it observes. Native
 * work that is still draining may hold references, so the owner stays
 * installed and keeps refusing new requests. At the deadline the watch reports
 * once that cleanup is overdue; the real settlement remains the only success or
 * failure result. Callers hold [monitor] while arming or settling.
 */
internal class SigningCleanupWatch(
    private val scheduler: VaultScheduler,
    private val monitor: Any,
    private val budgetMillis: Long = SIGNING_CLEANUP_NOTICE_MILLIS,
) {
    private var timer: AutoCloseable? = null
    private var episode = 0L

    /** True after the deadline passed with this cleanup still outstanding. */
    var overdue = false
        private set

    /** Captures the deadline once per cleanup; joining callers keep it. */
    fun arm(pending: () -> Boolean, report: () -> Unit) {
        if (timer != null || overdue) return
        val armed = ++episode
        timer = scheduler.timeout(budgetMillis) {
            synchronized(monitor) {
                if (armed != episode || timer == null) return@synchronized
                timer = null
                if (!pending()) return@synchronized
                overdue = true
                report()
            }
        }
    }

    fun settle() {
        episode++
        timer?.close(); timer = null
        overdue = false
    }

    companion object {
        /**
         * Cleanup waits behind native work that the protected-action cap
         * bounds at 120 seconds, the same budget as the Rust lock drain and
         * the iOS signing cleanup deadline. Shorter would flag valid work.
         */
        const val SIGNING_CLEANUP_NOTICE_MILLIS = PROTECTED_ACTION_MILLIS

        fun delayedEvent(id: String): Map<String, Any?> = mapOf(
            "version" to 1, "kind" to "sharedSpend", "id" to id,
            "phase" to "cleanupDelayed", "result" to emptyMap<String, Any?>(),
        )
    }
}
