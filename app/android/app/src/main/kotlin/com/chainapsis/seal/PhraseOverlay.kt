package com.chainapsis.seal

import android.app.Activity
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
    private val idle: AndroidIdlePreferenceController? = null,
    private var completion: ((Result<Unit>) -> Unit)?,
) : FrameLayout(AppAppearance.themedContext(activity)), AutoCloseable {
    private val dictionary = consumeRecoveryDictionary(NativeBridge.vaultDictionary())
    private val style = NativeVizorStyle(context)
    private val ground = style.ground
    private val base = style.base
    private val heading = style.heading
    private val body = style.secondary
    private val secondary = style.secondary
    private val buttonFill = style.control
    private val buttonInk = style.onControl
    private val regular = Typeface.createFromAsset(activity.assets, "flutter_assets/assets/fonts/Geist-Regular.ttf")
    private val medium = Typeface.createFromAsset(activity.assets, "flutter_assets/assets/fonts/Geist-Medium.ttf")
    private val content = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
    private val header = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
    private val dock = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL; setPadding(dp(16), dp(16), dp(16), dp(16))
    }
    private val column = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
    private val hiddenSiblings = mutableListOf<Pair<View, Int>>()
    private val wordPrivacyNotice = NativeWordPrivacyNotice()
    private val scroll = NativeEdgeFadeScrollView(context, ground)
    private var words: AndroidPhraseWords? = null
    private var phraseHeading: TextView? = null
    private val wakeOwner = Any()
    private var closing = false
    private var finished: Result<Unit>? = null
    private val closeWaiters = mutableListOf<(Result<Unit>) -> Unit>()

    init {
        setId(R.id.vault_native_phrase_overlay)
        isSaveEnabled = false
        isSaveFromParentEnabled = false
        importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        importantForContentCapture = IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
        filterTouchesWhenObscured = true
        isClickable = true
        isFocusableInTouchMode = true
        accessibilityPaneTitle = resources.getString(R.string.native_recovery_words)
        setBackgroundColor(ground)
        nativeVizorWindowStyle(this, activity)
        setOnApplyWindowInsetsListener { _, insets ->
            val bars = insets.getInsets(android.view.WindowInsets.Type.systemBars())
            setPadding(bars.left, bars.top, bars.right, bars.bottom)
            insets
        }
        header.setPadding(dp(16), 0, dp(16), 0)
        column.setPadding(dp(24), dp(24), dp(24), dp(40))
        column.gravity = Gravity.CENTER
        scroll.isSaveEnabled = false
        scroll.isFillViewport = true
        scroll.addView(column, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        content.addView(header, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        content.addView(scroll, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, 0, 1f))
        content.addView(dock, LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        addView(content, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        header.addView(NativeVizorHeader(context, null,
            nativeSecretWordClose(context, resources.getString(R.string.native_cancel), ground, heading) { close() }))
        column.addView(nativeVizorGlyph(context, NativeVizorGlyph.LOCK, heading, circled = true),
            LinearLayout.LayoutParams(dp(64), dp(64)).apply { gravity = Gravity.CENTER_HORIZONTAL; bottomMargin = dp(24) })
        column.addView(heading(resources.getString(R.string.native_phrase_unlock_title), 28f, NativeVizorTitleRole.STATUS).apply {
            maxWidth = dp(310)
        }, LinearLayout.LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
        column.addView(text(resources.getString(R.string.native_phrase_unlock_body), 16f, regular, body, 10).apply {
            maxWidth = dp(310); gravity = Gravity.CENTER
        }, LinearLayout.LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
        dock.visibility = View.GONE
    }

    fun present(parent: ViewGroup) {
        check(Looper.myLooper() == Looper.getMainLooper())
        repeat(parent.childCount) { index ->
            val child = parent.getChildAt(index)
            hiddenSiblings.add(child to child.importantForAccessibility)
            child.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        }
        wordPrivacyNotice.beforeReveal(parent)
        parent.addView(this, ViewGroup.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        NativeEntryMotion.showContent(this)
        requestApplyInsets()
        requestFocus()
        coordinator.revealPhrase(id, SystemClock.elapsedRealtime() + 120_000, { code ->
            val reason = if (!foreground() && code in setOf(VaultFailureCode.CANCELLED, VaultFailureCode.INACTIVE))
                VaultFailureCode.PHRASE_INTERRUPTED else code
            finish(Result.failure(VaultFailure(reason)))
        }) { result ->
            if (closing) { result.getOrNull()?.fill(0); return@revealPhrase }
            val error = result.exceptionOrNull()
            if (error != null) { finish(Result.failure(error)); return@revealPhrase }
            try {
                if (!foreground()) throw VaultFailure(VaultFailureCode.INACTIVE)
                words = AndroidPhraseWords(result.getOrThrow() ?: throw VaultFailure(VaultFailureCode.NATIVE))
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

    fun interrupt() = finish(Result.failure(VaultFailure(VaultFailureCode.PHRASE_INTERRUPTED)))

    override fun onDetachedFromWindow() {
        if (!closing) close()
        super.onDetachedFromWindow()
    }

    private fun render() {
        if (closing) return
        if (!foreground()) {
            finish(Result.failure(VaultFailure(VaultFailureCode.EXPIRED))); return
        }
        if (parent != null) idle?.beginSecret(wakeOwner)
        NativeEntryMotion.cancel(this)
        column.removeAllViews()
        header.removeAllViews()
        dock.removeAllViews()
        column.gravity = Gravity.TOP
        column.setPadding(dp(16), dp(20), dp(16), dp(16))
        phraseHeading = heading(resources.getString(R.string.native_phrase_title)).apply {
            id = R.id.vault_native_phrase_title
        }
        val close = nativeSecretWordClose(
            activity,
            resources.getString(R.string.native_phrase_hide),
            ground,
            heading,
        ) {
            if (!closing) finish(Result.success(Unit))
        }
        header.addView(NativeVizorHeader(context, phraseHeading!!, close))
        val warning = LinearLayout(context).apply { orientation = LinearLayout.HORIZONTAL; setPadding(dp(4), 0, dp(4), 0) }
        warning.addView(nativeVizorGlyph(context, NativeVizorGlyph.WARNING, style.warning),
            LinearLayout.LayoutParams(dp(18), dp(18)).apply { topMargin = dp(2); marginEnd = dp(10) })
        warning.addView(text(resources.getString(R.string.native_phrase_warning), 14f, medium, heading, 0).apply { lineBoxSp = 20f },
            LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
        column.addView(warning)
        column.addView(NativeSecretWordGrid(activity, List(24) { WordView(it) }), rowParams(20))
        dock.visibility = View.VISIBLE
        dock.addView(button(resources.getString(R.string.native_phrase_done), true) {
            finish(Result.success(Unit))
        }.apply { id = R.id.vault_native_phrase_done }, rowParams(0))
    }

    private fun finish(result: Result<Unit>) {
        if (closing) return
        closing = true
        NativeEntryMotion.cancel(this)
        // Conceal before erasure/retirement. Keep the opaque modal mounted
        // until exact Rust cancellation and serial protected-read cleanup join.
        column.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        column.removeAllViews()
        header.removeAllViews()
        dock.removeAllViews()
        words?.close()
        words = null
        idle?.endSecret(wakeOwner)
        coordinator.closePhrase(id) { cleanup ->
            val outcome = if (cleanup.isFailure) Result.failure(VaultFailure(VaultFailureCode.STORAGE)) else result
            finished = cleanup
            val returnCover = NativeEntryMotion.installFlutterReturnCover(this)
            (parent as? ViewGroup)?.removeView(this)
            hiddenSiblings.forEach { (view, previous) -> view.importantForAccessibility = previous }
            hiddenSiblings.clear()
            NativeEntryMotion.revealFlutter(returnCover)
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
        NativeSecretWordCell(activity, position, style.mono, base, heading, secondary) {
        init { background = GradientDrawable().apply { setColor(base); cornerRadius = dp(10).toFloat() } }
        override fun word(): String? = words?.wordIndex(position)?.let { dictionary[it] }
    }

    private fun text(value: String, size: Float, face: Typeface, ink: Int, top: Int) = NativeVizorText(context, if (size == 16f) 15f else size, if (size == 14f) 21f else 22f).apply {
        text = value; typeface = face; setTextColor(ink)
        setPadding(0, dp(top), 0, 0)
        isSaveEnabled = false; setTextIsSelectable(false)
    }
    private fun heading(value: String, size: Float = 24f, role: NativeVizorTitleRole = NativeVizorTitleRole.STANDARD) = NativeVizorTitle(context, size, role).apply {
        text = value; typeface = style.title; setTextColor(heading); isSaveEnabled = false
        setLineSpacing(0f, 1.2f)
        isAccessibilityHeading = true
        gravity = Gravity.CENTER
    }
    private fun button(label: String, filled: Boolean, action: () -> Unit) = Button(context).apply {
        text = label; textSize = 16f; typeface = medium; isAllCaps = false
        if (filled) setTextColor(nativeVizorPrimaryText(context)) else setTextColor(heading)
        backgroundTintList = null
        background = if (filled) nativeVizorPrimaryBackground(context) else nativeRecoveryControl(ground, heading, dp(NativeUiRadii.PILL).toFloat(), dp(2))
        minHeight = dp(if (filled) 56 else 48); minimumWidth = 0; gravity = Gravity.CENTER
        setPadding(dp(12), dp(12), dp(12), dp(12)); isSaveEnabled = false; filterTouchesWhenObscured = true
        setOnClickListener { if (!closing) action() }
    }
    private fun surface(fill: Int) = GradientDrawable().apply { setColor(fill); cornerRadius = dp(NativeUiRadii.SURFACE).toFloat() }
    private fun rowParams(top: Int) = LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply { topMargin = dp(top) }
    private fun requestAccessibilityFocus(target: View?) {
        target ?: return
        target.post {
            if (!NativePhraseAccessibility.canMoveFocus(
                    closing, words != null, foreground(),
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
    fun canMoveFocus(closing: Boolean, hasWords: Boolean, foreground: Boolean, overlayAttached: Boolean, windowVisible: Boolean,
                     hasWindowFocus: Boolean, targetAttached: Boolean, targetShown: Boolean): Boolean =
        !closing && hasWords && foreground && overlayAttached && windowVisible &&
            hasWindowFocus && targetAttached && targetShown
}
