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
) : FrameLayout(activity), AutoCloseable {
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
    private val column = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
    private val hiddenSiblings = mutableListOf<Pair<View, Int>>()
    private val scroll = ScrollView(activity)
    private var words: AndroidPhraseWords? = null
    private var page = 0
    private var phraseHeading: TextView? = null
    private var pageRange: TextView? = null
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
        accessibilityPaneTitle = "Recovery words"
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
        column.addView(button("Cancel", false) { close() })
        column.addView(heading("Unlock to view recovery words"))
        column.addView(text("Complete the system key-access prompt on this device.", 16f, regular, body, 12))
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
        column.addView(button("Hide recovery words", false) { finish(Result.success(Unit)) })
        phraseHeading = heading("Your recovery words").also(column::addView)
        column.addView(text("Anyone with these words can spend your funds. Keep them private and in order.", 16f, regular, body, 12))
        pageRange = text("Words ${page * 6 + 1}–${page * 6 + 6} of 24", 14f, medium, secondary, 24).apply {
            isFocusable = true
        }.also(column::addView)
        val group = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            background = surface(base)
            isSaveEnabled = false
        }
        repeat(6) { group.addView(WordView(page * 6 + it)) }
        column.addView(group, rowParams(12))
        if (page > 0) column.addView(button("Previous words", false) {
            page--; render(); scroll.scrollTo(0, 0); requestAccessibilityFocus(pageRange)
        }, rowParams(16))
        if (page < 3) column.addView(button("Next words", true) {
            page++; render(); scroll.scrollTo(0, 0); requestAccessibilityFocus(pageRange)
        }, rowParams(16))
        else column.addView(button("Done viewing", true) { finish(Result.success(Unit)) }, rowParams(16))
        column.addView(text("Do not photograph or share this screen. It closes within two minutes of starting authentication.", 14f, regular, secondary, 16))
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

    private inner class WordView(private val position: Int) : View(activity) {
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { typeface = medium; textSize = sp(18f) }
        init { isSaveEnabled = false; importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO; isFocusable = true }
        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            val width = MeasureSpec.getSize(widthMeasureSpec)
            val index = words?.wordIndex(position)
            val x = NativeRecoveryWordLayout.wordOrigin(paint, dp(16).toFloat(), dp(48).toFloat())
            val lines = if (index == null) 1 else NativeRecoveryWordLayout.lineCount(
                paint, dictionary[index], width - x - dp(16))
            setMeasuredDimension(width, kotlin.math.ceil(paint.fontSpacing * lines + dp(32)).toInt())
        }
        override fun onDraw(canvas: Canvas) {
            val index = words?.wordIndex(position) ?: return
            val y = dp(16) - paint.fontMetrics.ascent
            paint.color = secondary
            canvas.drawText((position + 1).toString().padStart(2, '0'), dp(16).toFloat(), y, paint)
            paint.color = heading
            val x = NativeRecoveryWordLayout.wordOrigin(paint, dp(16).toFloat(), dp(48).toFloat())
            NativeRecoveryWordLayout.draw(canvas, paint, dictionary[index], x, y, width - x - dp(16))
        }
        override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
            super.onInitializeAccessibilityNodeInfo(info)
            val index = words?.wordIndex(position) ?: return
            info.contentDescription = "Recovery word ${position + 1}"
            info.text = dictionary[index]
        }
    }

    private fun text(value: String, size: Float, face: Typeface, ink: Int, top: Int) = TextView(activity).apply {
        text = value; textSize = size; typeface = face; setTextColor(ink)
        setPadding(0, dp(top), 0, 0); setLineSpacing(0f, 1.2f)
        isSaveEnabled = false; setTextIsSelectable(false)
    }
    private fun heading(value: String) = text(value, 28f, semibold, heading, 28).apply {
        isAccessibilityHeading = true
    }
    private fun button(label: String, filled: Boolean, action: () -> Unit) = Button(activity).apply {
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
