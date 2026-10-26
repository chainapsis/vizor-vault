package com.chainapsis.seal

import android.app.Activity
import android.content.res.Configuration
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Looper
import android.os.SystemClock
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView

/// Viewing has its own native owner and original lifetime. It never opens a
/// recovery draft, an input connection, a clipboard or a Flutter secret DTO.
internal class AndroidPhraseOverlay(
    private val activity: Activity,
    val id: String,
    private val coordinator: AndroidVaultCoordinator,
    private val foreground: () -> Boolean,
    private var completion: ((Result<Unit>) -> Unit)?,
) : FrameLayout(AppAppearance.themedContext(activity)), AutoCloseable {
    private val deadline = SystemClock.elapsedRealtime() + 120_000
    private val dictionary = consumeRecoveryDictionary(NativeBridge.vaultDictionary())
    private val dark = resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
    private val ground = color(if (dark) "#151B1D" else "#F8F7F3")
    private val base = color(if (dark) "#1D2527" else "#F0F1ED")
    private val heading = color(if (dark) "#F2F1EA" else "#1F2B2D")
    private val body = color(if (dark) "#C5CDCD" else "#425457")
    private val secondary = color(if (dark) "#98A5A5" else "#5E6C6F")
    private val buttonFill = color(if (dark) "#E7ECE8" else "#283334")
    private val buttonInk = color(if (dark) "#151B1D" else "#F8F7F3")
    private val regular = Typeface.createFromAsset(activity.assets, "flutter_assets/assets/fonts/Geist-Regular.ttf")
    private val medium = Typeface.createFromAsset(activity.assets, "flutter_assets/assets/fonts/Geist-Medium.ttf")
    private val semibold = Typeface.createFromAsset(activity.assets, "flutter_assets/assets/fonts/Geist-SemiBold.ttf")
    private val column = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
    private val hiddenSiblings = mutableListOf<Pair<View, Int>>()
    private val scroll = ScrollView(context)
    private var words: AndroidPhraseWords? = null
    private var phraseHeading: TextView? = null
    private var closing = false
    private var finished: Result<Unit>? = null
    private val closeWaiters = mutableListOf<(Result<Unit>) -> Unit>()

    init {
        isSaveEnabled = false
        isSaveFromParentEnabled = false
        importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        importantForContentCapture = IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
        filterTouchesWhenObscured = true
        isClickable = true
        isFocusableInTouchMode = true
        accessibilityPaneTitle = resources.getString(R.string.native_recovery_words)
        setBackgroundColor(ground)
        setOnApplyWindowInsetsListener { _, insets ->
            val bars = insets.getInsets(android.view.WindowInsets.Type.systemBars())
            setPadding(bars.left, bars.top, bars.right, bars.bottom)
            insets
        }
        column.setPadding(dp(24), dp(16), dp(24), dp(32))
        scroll.isSaveEnabled = false
        scroll.isFillViewport = true
        scroll.addView(column, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        addView(scroll, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        column.addView(button(resources.getString(R.string.native_cancel), false) { close() })
        column.addView(heading(resources.getString(R.string.native_phrase_unlock_title)))
        column.addView(text(resources.getString(R.string.native_phrase_unlock_body), 16f, regular, body, 12))
    }

    fun present(parent: ViewGroup) {
        check(Looper.myLooper() == Looper.getMainLooper())
        repeat(parent.childCount) { index ->
            val child = parent.getChildAt(index)
            hiddenSiblings.add(child to child.importantForAccessibility)
            child.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        }
        parent.addView(this, ViewGroup.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        requestApplyInsets()
        requestFocus()
        coordinator.revealPhrase(id, deadline, { code -> finish(Result.failure(VaultFailure(code))) }) { result ->
            if (closing) { result.getOrNull()?.fill(0); return@revealPhrase }
            val error = result.exceptionOrNull()
            if (error != null) { finish(Result.failure(error)); return@revealPhrase }
            try {
                if (!foreground()) throw VaultFailure(VaultFailureCode.INACTIVE)
                if (SystemClock.elapsedRealtime() >= deadline) throw VaultFailure(VaultFailureCode.EXPIRED)
                words = AndroidPhraseWords(result.getOrThrow() ?: throw VaultFailure(VaultFailureCode.NATIVE),
                    SystemClock::elapsedRealtime, deadline)
                render()
                requestAccessibilityFocus(phraseHeading)
            } catch (error: Exception) { finish(Result.failure(error as? VaultFailure ?: VaultFailure(VaultFailureCode.NATIVE))) }
        }
    }

    override fun close() = close(null)

    fun close(afterCleanup: ((Result<Unit>) -> Unit)?) {
        check(Looper.myLooper() == Looper.getMainLooper())
        val terminal = finished
        if (terminal != null) { afterCleanup?.invoke(terminal); return }
        afterCleanup?.let(closeWaiters::add)
        finish(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
    }

    override fun onDetachedFromWindow() {
        if (!closing) close()
        super.onDetachedFromWindow()
    }

    private fun render() {
        if (closing) return
        if (!foreground() || SystemClock.elapsedRealtime() >= deadline) {
            finish(Result.failure(VaultFailure(VaultFailureCode.EXPIRED))); return
        }
        column.removeAllViews()
        phraseHeading = heading(resources.getString(R.string.native_phrase_title))
        val close = nativeSecretWordClose(
            activity,
            resources.getString(R.string.native_phrase_hide),
            ground,
            heading,
        ) {
            if (!closing) finish(Result.success(Unit))
        }
        column.addView(NativeSecretWordHeader(activity, phraseHeading!!, close))
        column.addView(text(resources.getString(R.string.native_phrase_warning), 16f, regular, body, 12))
        column.addView(NativeSecretWordGrid(activity, List(24) { WordView(it) }), rowParams(16))
        column.addView(button(resources.getString(R.string.native_phrase_done), true) {
            finish(Result.success(Unit))
        }, rowParams(16))
        column.addView(text(resources.getString(R.string.native_phrase_expiry), 14f, regular, secondary, 16))
    }

    private fun finish(result: Result<Unit>) {
        if (closing) return
        closing = true
        // Conceal before erasure/retirement. Keep the opaque modal mounted
        // until exact Rust cancellation and serial protected-read cleanup join.
        column.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        column.removeAllViews()
        words?.close()
        words = null
        coordinator.closePhrase(id) { cleanup ->
            val outcome = if (cleanup.isFailure) Result.failure(VaultFailure(VaultFailureCode.STORAGE)) else result
            finished = cleanup
            (parent as? ViewGroup)?.removeView(this)
            hiddenSiblings.forEach { (view, previous) -> view.importantForAccessibility = previous }
            hiddenSiblings.clear()
            val callback = completion
            completion = null
            val waiters = closeWaiters.toList()
            closeWaiters.clear()
            // An engine completion may throw during detach. It must not strand
            // another exact cancellation waiting for the same terminal cleanup.
            runCatching { callback?.invoke(outcome) }
            waiters.forEach { waiter -> runCatching { waiter(cleanup) } }
        }
    }

    private inner class WordView(private val position: Int) :
        NativeSecretWordCell(activity, position, medium, base, heading, secondary) {
        override fun word(): String? = words?.wordIndex(position)?.let { dictionary[it] }
    }

    private fun text(value: String, size: Float, face: Typeface, ink: Int, top: Int) = TextView(context).apply {
        text = value; textSize = size; typeface = face; setTextColor(ink)
        setPadding(0, dp(top), 0, 0); setLineSpacing(0f, 1.2f)
        isSaveEnabled = false; setTextIsSelectable(false)
    }
    private fun heading(value: String) = text(value, 28f, semibold, heading, 0).apply {
        isAccessibilityHeading = true
    }
    private fun button(label: String, filled: Boolean, action: () -> Unit) = Button(context).apply {
        text = label; textSize = 16f; typeface = medium; isAllCaps = false
        setTextColor(if (filled) buttonInk else heading)
        backgroundTintList = null
        background = nativeRecoveryControl(if (filled) buttonFill else ground,
            if (filled) buttonInk else heading, dp(14).toFloat(), dp(2))
        minHeight = dp(if (filled) 56 else 48); minimumWidth = 0; gravity = Gravity.CENTER
        setPadding(dp(12), dp(12), dp(12), dp(12)); isSaveEnabled = false; filterTouchesWhenObscured = true
        setOnClickListener { if (!closing) action() }
    }
    private fun surface(fill: Int) = GradientDrawable().apply { setColor(fill); cornerRadius = dp(14).toFloat() }
    private fun rowParams(top: Int) = LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply { topMargin = dp(top) }
    private fun requestAccessibilityFocus(target: View?) {
        target ?: return
        target.post {
            if (!NativePhraseAccessibility.canMoveFocus(
                    closing, words != null, foreground(), SystemClock.elapsedRealtime(), deadline,
                    isAttachedToWindow, windowVisibility == View.VISIBLE, hasWindowFocus(),
                    target.isAttachedToWindow, target.isShown,
                )) return@post
            target.performAccessibilityAction(AccessibilityNodeInfo.ACTION_ACCESSIBILITY_FOCUS, null)
        }
    }
    private fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()
    private fun sp(value: Float) = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, value, resources.displayMetrics)
    private fun color(value: String) = android.graphics.Color.parseColor(value)
}

internal object NativePhraseAccessibility {
    fun canMoveFocus(closing: Boolean, hasWords: Boolean, foreground: Boolean, now: Long,
                     deadline: Long, overlayAttached: Boolean, windowVisible: Boolean,
                     hasWindowFocus: Boolean, targetAttached: Boolean, targetShown: Boolean): Boolean =
        !closing && hasWords && foreground && now < deadline && overlayAttached && windowVisible &&
            hasWindowFocus && targetAttached && targetShown
}
