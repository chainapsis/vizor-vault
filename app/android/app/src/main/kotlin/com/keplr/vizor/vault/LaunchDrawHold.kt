package com.keplr.vizor.vault

import android.view.View
import android.view.ViewTreeObserver

/** Retains only the starting window; Flutter's SurfaceView keeps rendering underneath. */
internal class LaunchDrawHold(
    private val view: View,
    private val released: () -> Boolean,
) : AutoCloseable {
    private var closed = false
    private val timeout = Runnable { close() }
    private val listener = ViewTreeObserver.OnPreDrawListener {
        if (released()) close()
        closed
    }

    init {
        view.viewTreeObserver.addOnPreDrawListener(listener)
        view.postDelayed(timeout, 3_000)
    }

    override fun close() {
        if (closed) return
        closed = true
        view.removeCallbacks(timeout)
        if (view.viewTreeObserver.isAlive) view.viewTreeObserver.removeOnPreDrawListener(listener)
        view.invalidate()
    }
}
