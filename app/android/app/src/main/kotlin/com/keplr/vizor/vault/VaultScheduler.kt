package com.keplr.vizor.vault

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import java.util.concurrent.Executors

/** A queued borrower takes over cleanup only when dispatch succeeds. */
internal inline fun ByteArray?.eraseUnlessQueued(dispatch: () -> Boolean) {
    var queued = false
    try {
        queued = dispatch()
    } finally {
        if (!queued) this?.fill(0)
    }
}

internal interface VaultScheduler {
    fun now(): Long
    fun requireMain()
    fun worker(body: () -> Unit)
    fun main(body: () -> Unit)
    fun timeout(milliseconds: Long, body: () -> Unit): AutoCloseable
}

internal class SystemVaultScheduler : VaultScheduler {
    private val main = Handler(Looper.getMainLooper())
    override fun now() = SystemClock.elapsedRealtime()
    override fun requireMain() { check(Looper.myLooper() == Looper.getMainLooper()) }
    override fun worker(body: () -> Unit) { worker.execute(body) }
    override fun main(body: () -> Unit) { main.post(body) }
    override fun timeout(milliseconds: Long, body: () -> Unit): AutoCloseable {
        val runnable = Runnable(body)
        main.postDelayed(runnable, milliseconds)
        return AutoCloseable { main.removeCallbacks(runnable) }
    }
    private companion object { val worker = Executors.newSingleThreadExecutor() }
}
