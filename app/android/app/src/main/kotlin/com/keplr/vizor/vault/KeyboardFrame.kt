package com.keplr.vizor.vault

import android.app.Activity
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsAnimationCompat
import androidx.core.view.WindowInsetsCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** Observes OS IME geometry without replacing FlutterView's insets listeners. */
internal class KeyboardFrame(activity: Activity, messenger: BinaryMessenger) :
    View(activity), MethodChannel.MethodCallHandler {
    companion object { const val CHANNEL = "com.keplr.vizor.vault/keyboard_toolbar" }

    private val channel = MethodChannel(messenger, CHANNEL)
    private val main = Handler(Looper.getMainLooper())
    private var attached = false
    private var disposed = false
    private var bottom: Int? = null
    private var target = 0
    private var start = 0
    private var imeAnimation: WindowInsetsAnimationCompat? = null

    internal val animationCallback = object : WindowInsetsAnimationCompat.Callback(
        DISPATCH_MODE_CONTINUE_ON_SUBTREE,
    ) {
        override fun onPrepare(animation: WindowInsetsAnimationCompat) {
            if (disposed || animation.typeMask and WindowInsetsCompat.Type.ime() == 0) return
            start = bottom ?: currentBottom() ?: return
            imeAnimation = animation
        }

        override fun onStart(animation: WindowInsetsAnimationCompat,
            bounds: WindowInsetsAnimationCompat.BoundsCompat): WindowInsetsAnimationCompat.BoundsCompat {
            if (!disposed && imeAnimation === animation) {
                // onApplyWindowInsets has already delivered the target state.
                val end = if (target == 0) 0
                    else if (target >= start) bounds.upperBound.bottom else bounds.lowerBound.bottom
                publish(start, end)
            }
            return bounds
        }

        override fun onProgress(insets: WindowInsetsCompat,
            runningAnimations: MutableList<WindowInsetsAnimationCompat>): WindowInsetsCompat {
            if (!disposed) bottom = imeBottom(insets)
            return insets
        }

        override fun onEnd(animation: WindowInsetsAnimationCompat) {
            if (disposed || imeAnimation !== animation) return
            imeAnimation = null
            bottom?.let { publish(it, it) }
        }
    }

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        // A zero-size sibling observes the window without consuming its insets.
        (activity.window.decorView as ViewGroup).addView(this, ViewGroup.LayoutParams(0, 0))
        ViewCompat.setOnApplyWindowInsetsListener(this) { _, insets ->
            target = imeBottom(insets)
            if (imeAnimation == null) {
                bottom = target
                publish(target, target)
            }
            insets
        }
        // Compat synthesizes animations below R; report only actual geometry there.
        if (Build.VERSION.SDK_INT >= 30) ViewCompat.setWindowInsetsAnimationCallback(this, animationCallback)
        channel.setMethodCallHandler(this)
        ViewCompat.requestApplyInsets(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "attachKeyboardFrame") { result.notImplemented(); return }
        if (call.arguments != null) { result.error("invalid_argument", "Invalid keyboard frame request.", null); return }
        if (disposed) { result.error("keyboard_frame_unavailable", "Keyboard frame is unavailable.", null); return }
        attached = true
        result.success(null)
        main.post {
            if (!disposed) currentBottom()?.let { bottom = it; publish(it, it) }
        }
    }

    fun dispose() {
        if (disposed) return
        disposed = true
        attached = false
        main.removeCallbacksAndMessages(null)
        imeAnimation = null
        channel.setMethodCallHandler(null)
        ViewCompat.setOnApplyWindowInsetsListener(this, null)
        if (Build.VERSION.SDK_INT >= 30) ViewCompat.setWindowInsetsAnimationCallback(this, null)
        (parent as? ViewGroup)?.removeView(this)
    }

    private fun currentBottom(): Int? =
        if (imeAnimation != null) bottom else ViewCompat.getRootWindowInsets(this)?.let(::imeBottom) ?: bottom

    private fun imeBottom(insets: WindowInsetsCompat): Int =
        if (insets.isVisible(WindowInsetsCompat.Type.ime())) insets.getInsets(WindowInsetsCompat.Type.ime()).bottom else 0

    private fun publish(startPx: Int, endPx: Int) {
        if (!attached || disposed || startPx < 0 || endPx < 0) return
        val density = resources.displayMetrics.density.toDouble()
        if (!density.isFinite() || density <= 0) return
        channel.invokeMethod("keyboardFrame", mapOf("startInset" to startPx / density, "endInset" to endPx / density))
    }
}
