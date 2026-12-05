package com.keplr.vizor.vault

import android.os.Handler
import android.os.Looper
import android.os.SystemClock

/** The native parent expires even when no credential child or Dart listener remains attached. */
internal class CredentialParentDeadline(
    private val expired: () -> Unit,
    private val main: Handler = Handler(Looper.getMainLooper()),
    private val now: () -> Long = SystemClock::elapsedRealtime,
) : AutoCloseable {
    var value: Long? = null
        private set
    private var closed = false
    private val expire = Runnable { if (!closed) expired() }

    fun retain(deadline: Long) {
        check(Looper.myLooper() == Looper.getMainLooper())
        if (closed) throw VaultFailure(VaultFailureCode.CANCELLED)
        if (deadline <= now() || value != null && value != deadline) throw VaultFailure(VaultFailureCode.EXPIRED)
        if (value != null) return
        value = deadline
        main.postDelayed(expire, deadline - now())
    }

    override fun close() {
        check(Looper.myLooper() == Looper.getMainLooper())
        closed = true
        main.removeCallbacks(expire)
    }
}
