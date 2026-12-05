package com.keplr.vizor.vault

import android.app.Activity
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.animation.ArgbEvaluator
import android.animation.ValueAnimator
import android.content.Context
import android.graphics.ColorFilter
import android.graphics.Outline
import android.graphics.PixelFormat
import android.graphics.drawable.Drawable
import android.os.Looper
import android.os.SystemClock
import android.text.Layout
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
    private val nativePresented: () -> Unit = {},
    private var completion: ((Result<Unit>) -> Unit)?,
) : FrameLayout(AppAppearance.themedContext(activity)), AutoCloseable, NativeAppearanceSurface {
    private val dictionary = consumeRecoveryDictionary(NativeBridge.vaultDictionary())
    private val style = NativeVizorStyle(context)
    private val ground get() = style.ground
    private val heading get() = style.heading
    private val medium = Typeface.createFromAsset(activity.assets, "flutter_assets/assets/fonts/Geist-Medium.ttf")
    private val content = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
    private val header = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
    private val dock = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL; setPadding(dp(24), dp(4), dp(24), dp(16))
    }
    private val column = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
    private val hiddenSiblings = mutableListOf<Pair<View, Int>>()
    private val wordPrivacyNotice = NativeWordPrivacyNotice()
    private val scroll = NativeEdgeFadeScrollView(context)
    private var words: AndroidPhraseWords? = null
    private var phraseHeading: TextView? = null
    private val closeControls = mutableListOf<android.widget.ImageButton>()
    private val secondaryLabels = mutableListOf<TextView>()
    private val primaryButtons = mutableListOf<Button>()
    private val wakeOwner = Any()
    private var closing = false
    private var detaching = false
    private var privateSurfaceReady = false
    internal val privacyReady get() = privateSurfaceReady && !closing && parent != null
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
            dock.setPadding(dp(24), dp(4), dp(24), maxOf(dp(16) - bars.bottom, 0))
            insets
        }
        header.setPadding(dp(10), 0, dp(10), 0)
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
            nativeSecretWordClose(context, resources.getString(R.string.native_cancel), ground, heading) { cancelByUser() }
                .also(closeControls::add)))
        dock.visibility = View.GONE
    }

    fun present(parent: ViewGroup) {
        check(Looper.myLooper() == Looper.getMainLooper())
        check(this.parent == null && !closing)
        coordinator.revealPhrase(id, SystemClock.elapsedRealtime() + 120_000, { failure ->
            val reason = if (!foreground() && failure.code in setOf(VaultFailureCode.CANCELLED, VaultFailureCode.INACTIVE))
                VaultFailure(VaultFailureCode.PHRASE_INTERRUPTED) else failure
            finish(Result.failure(reason))
        }) { result ->
            if (closing) { result.getOrNull()?.fill(0); return@revealPhrase }
            val error = result.exceptionOrNull()
            if (error != null) { finish(Result.failure(error)); return@revealPhrase }
            try {
                if (!foreground()) throw VaultFailure(VaultFailureCode.INACTIVE)
                words = AndroidPhraseWords(result.getOrThrow() ?: throw VaultFailure(VaultFailureCode.NATIVE))
                repeat(parent.childCount) { index ->
                    val child = parent.getChildAt(index)
                    hiddenSiblings.add(child to child.importantForAccessibility)
                    child.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
                }
                wordPrivacyNotice.beforeReveal(parent)
                parent.addView(this, ViewGroup.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
                render()
                privateSurfaceReady = !closing && words != null
                requestApplyInsets()
                requestFocus()
                nativePresented()
                requestAccessibilityFocus(phraseHeading)
            } catch (error: Exception) { finish(Result.failure(error as? VaultFailure ?: VaultFailure(VaultFailureCode.NATIVE))) }
        }
    }

    override fun close() = close(null)

    fun cancelByUser() = finish(Result.failure(VaultFailure(
        VaultFailureCode.CANCELLED, cancelledByUser = true,
    )))

    fun close(afterCleanup: ((Result<Unit>) -> Unit)?) {
        check(Looper.myLooper() == Looper.getMainLooper())
        val terminal = finished
        if (terminal != null) { afterCleanup?.invoke(terminal); return }
        afterCleanup?.let(closeWaiters::add)
        finish(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
    }

    fun interrupt() = finish(Result.failure(VaultFailure(VaultFailureCode.PHRASE_INTERRUPTED)))

    override fun onDetachedFromWindow() {
        detaching = true
        try { if (!closing) close() }
        finally { detaching = false; super.onDetachedFromWindow() }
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
        closeControls.clear()
        secondaryLabels.clear()
        primaryButtons.clear()
        column.gravity = Gravity.TOP
        column.setPadding(dp(24), dp(16), dp(24), dp(40))
        val close = nativeSecretWordClose(activity, resources.getString(R.string.native_phrase_hide), ground, heading) {
            if (!closing) finish(Result.success(Unit))
        }.apply {
            background = PhraseCloseDrawable(context)
            setImageDrawable(null)
            elevation = if (AppAppearance.isDark(context)) 0f else dp(2).toFloat()
            stateListAnimator = null
            setPadding(dp(14), dp(14), dp(14), dp(14))
        }.also(closeControls::add)
        val title = NativeVizorText(context, VaultFoundationTokens.headline).apply {
            id = R.id.vault_native_phrase_title
            text = resources.getString(R.string.native_phrase_title)
            contentDescription = text
            setTextColor(heading)
            gravity = Gravity.CENTER
            isAccessibilityHeading = true
            isSaveEnabled = false
            setSingleLine(false)
            maxLines = Int.MAX_VALUE
            ellipsize = null
            breakStrategy = Layout.BREAK_STRATEGY_SIMPLE
            hyphenationFrequency = Layout.HYPHENATION_FREQUENCY_NONE
        }
        phraseHeading = title
        header.addView(FrameLayout(context).apply {
            minimumHeight = dp(52)
            isSaveEnabled = false
            addView(title, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT, Gravity.CENTER).apply {
                marginStart = dp(48); marginEnd = dp(48)
                topMargin = dp(8); bottomMargin = dp(8)
            })
            addView(close, LayoutParams(dp(48), dp(48), Gravity.START or Gravity.CENTER_VERTICAL))
        })
        var hasEyebrow = false
        runCatching { WalletPresentation.readForContext(coordinator.passphraseContextKind()) }
            .getOrNull()?.let { presentation ->
                val name = presentation.name ?: presentation.copySessionBytes().let { session ->
                    try {
                        runCatching { WalletPresentation.selectedWalletSummary(session).first }.getOrNull()
                            ?.let { resources.getString(R.string.native_wallet_numbered_wallet, it) }
                    } finally { session.fill(0) }
                }
                if (name != null) {
                    column.addView(NativeVizorText(context, VaultFoundationTokens.footnote).apply {
                        text = name
                        typeface = VaultFoundationTokens.headline.typeface()
                        gravity = Gravity.CENTER
                        setTextColor(style.secondary)
                        isSaveEnabled = false
                    }.also(secondaryLabels::add), rowParams(0))
                    hasEyebrow = true
                }
            }
        column.addView(NativeSeedPhraseCard(activity, null,
            List(24) { WordView(it) }, readOnlyPhrase = true), rowParams(if (hasEyebrow) 34 else 0))
        column.addView(NativeDashedNotice(context, text = R.string.native_phrase_warning,
            identifier = View.NO_ID, trackingScalesWithText = false), rowParams(16))
        dock.visibility = View.VISIBLE
        dock.addView(button(resources.getString(R.string.native_phrase_done), true) {
            finish(Result.success(Unit))
        }.apply { id = R.id.vault_native_phrase_done }.also(primaryButtons::add), rowParams(0))
    }

    private fun finish(result: Result<Unit>) {
        if (closing) return
        closing = true
        privateSurfaceReady = false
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
            val delivered = {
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
            if (detaching) android.os.Handler(Looper.getMainLooper()).post { delivered() }
            else delivered()
        }
    }

    private inner class WordView(private val position: Int) :
        NativeSecretWordCell(activity, position, medium, style.phraseCard, style.phraseWord, style.phraseNumber,
            inPhraseCard = true, readOnlyPhrase = true) {
        override fun word(): String? = words?.wordIndex(position)?.let { dictionary[it] }
    }

    private fun button(label: String, filled: Boolean, action: () -> Unit) = Button(context).apply {
        text = label; textSize = 17f; typeface = VaultFoundationTokens.headline.typeface(); isAllCaps = false
        letterSpacing = nativeLogicalTracking(context, -0.41f, textSize)
        if (filled) setTextColor(nativeVizorPrimaryText(context)) else setTextColor(heading)
        backgroundTintList = null
        background = if (filled) nativeVizorPrimaryBackground(context) else nativeRecoveryControl(ground, heading, dp(NativeUiRadii.PILL).toFloat(), dp(2))
        stateListAnimator = null; elevation = 0f; translationZ = 0f
        minHeight = dp(if (filled) 54 else 48); minimumWidth = 0; gravity = Gravity.CENTER
        setPadding(dp(12), dp(12), dp(12), dp(12)); isSaveEnabled = false; filterTouchesWhenObscured = true
        setOnClickListener { if (!closing) action() }
    }

    override fun refreshNativeAppearance() {
        setBackgroundColor(ground)
        refreshNativeVizorWindowStyle(this, activity)
        phraseHeading?.setTextColor(heading)
        secondaryLabels.forEach { it.setTextColor(style.secondary) }
        primaryButtons.forEach {
            it.setTextColor(nativeVizorPrimaryText(context))
            it.background = nativeVizorPrimaryBackground(context)
        }
        closeControls.forEach { close ->
            close.imageTintList = android.content.res.ColorStateList.valueOf(heading)
            val currentBackground = close.background
            if (currentBackground is PhraseCloseDrawable) currentBackground.invalidateSelf() else {
                close.background = nativeRecoveryControl(
                    android.graphics.Color.TRANSPARENT,
                    heading,
                    dp(NativeUiRadii.PILL).toFloat(),
                    dp(2),
                )
            }
            close.elevation = if (AppAppearance.isDark(context)) 0f else dp(2).toFloat()
        }
        invalidate()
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

/** Only public artwork animates. Framework pressed state and the 48dp hit target remain authoritative. */
private class PhraseCloseDrawable(private val context: Context) : Drawable() {
    private val density = context.resources.displayMetrics.density
    private val style = NativeVizorStyle(context)
    private val sunken get() = if (AppAppearance.isDark(context)) VaultFoundationTokens.Dark.surfaceSunken
        else VaultFoundationTokens.Light.surfaceSunken
    private val icon = requireNotNull(context.getDrawable(R.drawable.vault_icon_close)).mutate()
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val evaluator = ArgbEvaluator()
    private var phase = 0f
    private var pressed = false
    private var drawableAlpha = 255
    private var animator: ValueAnimator? = null

    override fun isStateful() = true

    override fun onStateChange(state: IntArray): Boolean {
        val next = android.R.attr.state_pressed in state && android.R.attr.state_enabled in state
        if (pressed == next) { invalidateSelf(); return true }
        pressed = next
        animator?.cancel()
        val target = if (pressed) 1f else 0f
        if (!isVisible || !ValueAnimator.areAnimatorsEnabled()) {
            phase = target; invalidateSelf(); (callback as? View)?.invalidateOutline(); return true
        }
        animator = ValueAnimator.ofFloat(phase, target).apply {
            duration = VaultFoundationTokens.pressMillis
            interpolator = android.view.animation.PathInterpolator(0.23f, 1f, 0.32f, 1f)
            addUpdateListener {
                phase = it.animatedValue as Float
                invalidateSelf()
                (callback as? View)?.invalidateOutline()
            }
            start()
        }
        return true
    }

    override fun draw(canvas: Canvas) {
        icon.setTint(style.heading)
        val cx = bounds.exactCenterX(); val cy = bounds.exactCenterY()
        val scale = if (ValueAnimator.areAnimatorsEnabled()) 1f - 0.08f * phase else 1f
        paint.style = Paint.Style.FILL
        paint.color = evaluator.evaluate(phase, style.base, sunken) as Int
        paint.alpha = drawableAlpha
        canvas.drawCircle(cx, cy, 20f * density * scale, paint)
        if (android.R.attr.state_focused in state) {
            paint.style = Paint.Style.STROKE; paint.strokeWidth = 2f * density
            paint.color = style.heading
            paint.alpha = drawableAlpha
            canvas.drawCircle(cx, cy, 19f * density * scale, paint)
        }
        val halfIcon = 10f * density * scale
        icon.setBounds((cx - halfIcon).toInt(), (cy - halfIcon).toInt(),
            (cx + halfIcon).toInt(), (cy + halfIcon).toInt())
        icon.draw(canvas)
    }

    override fun getOutline(outline: Outline) {
        val radius = 20f * density * (if (ValueAnimator.areAnimatorsEnabled()) 1f - 0.08f * phase else 1f)
        outline.setOval((bounds.exactCenterX() - radius).toInt(), (bounds.exactCenterY() - radius).toInt(),
            (bounds.exactCenterX() + radius).toInt(), (bounds.exactCenterY() + radius).toInt())
    }

    override fun jumpToCurrentState() {
        animator?.cancel(); animator = null
        phase = if (pressed) 1f else 0f
        invalidateSelf()
    }

    override fun setVisible(visible: Boolean, restart: Boolean): Boolean {
        if (!visible) jumpToCurrentState()
        return super.setVisible(visible, restart)
    }
    override fun setAlpha(alpha: Int) { drawableAlpha = alpha; icon.alpha = alpha; invalidateSelf() }
    override fun setColorFilter(colorFilter: ColorFilter?) {
        paint.colorFilter = colorFilter; icon.colorFilter = colorFilter; invalidateSelf()
    }
    override fun getOpacity() = PixelFormat.TRANSLUCENT
}

internal object NativePhraseAccessibility {
    fun canMoveFocus(closing: Boolean, hasWords: Boolean, foreground: Boolean, overlayAttached: Boolean, windowVisible: Boolean,
                     hasWindowFocus: Boolean, targetAttached: Boolean, targetShown: Boolean): Boolean =
        !closing && hasWords && foreground && overlayAttached && windowVisible &&
            hasWindowFocus && targetAttached && targetShown
}
