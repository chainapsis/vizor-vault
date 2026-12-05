package com.keplr.vizor.vault

import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.util.TypedValue
import android.view.View
import android.view.ViewGroup
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.Button
import android.widget.LinearLayout
import kotlin.math.ceil
import kotlin.math.roundToInt

/** One public screen-reader notice per modal, before its secret views attach. */
internal class NativeWordPrivacyNotice {
    private var announced = false
    fun beforeReveal(parent: ViewGroup) {
        if (announced) return
        announced = true
        parent.announceForAccessibility(parent.resources.getString(R.string.native_phrase_talkback_warning))
    }
}

/// Native views borrow one dictionary word at draw time. No second phrase,
/// editable text, saved state, clipboard or Flutter secret model is created.
internal abstract class NativeSecretWordCell(
    context: Context,
    private val position: Int,
    face: Typeface,
    private val surface: Int,
    private val heading: Int,
    private val secondary: Int,
    private val inPhraseCard: Boolean = false,
    private val readOnlyPhrase: Boolean = false,
    private val enteredReview: Boolean = false,
    private val restoreCard: Boolean = false,
    private val alignsNumberToWord: Boolean = false,
    private val setupBackup: Boolean = false,
) : View(context), NativeAppearanceSurface {
    private val usesFoundationType = readOnlyPhrase
    private val wordPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = if (enteredReview) VaultFoundationTokens.headline.typeface() else if (usesFoundationType) VaultFoundationTokens.word.typeface() else face
        textSize = sp(if (enteredReview) 22f else if (usesFoundationType) VaultFoundationTokens.word.sizeSp else if (inPhraseCard) 16f else 15f)
        if (enteredReview || readOnlyPhrase) letterSpacing = nativeLogicalTracking(context, if (enteredReview) -0.3f else -0.2f, textSize)
    }
    private val numberSize = if (enteredReview) 18f else if (usesFoundationType) VaultFoundationTokens.caption.sizeSp else if (inPhraseCard) 14f else 13f
    private val numberPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = if (enteredReview) Typeface.create("sans-serif", Typeface.BOLD) else if (usesFoundationType) VaultFoundationTokens.headline.typeface() else face
        fontFeatureSettings = "tnum"
        textSize = sp(numberSize)
        if (enteredReview || readOnlyPhrase) letterSpacing = nativeLogicalTracking(context, if (enteredReview) -0.41f else -0.31f, textSize)
    }
    private val acceptedCheck = if (restoreCard) context.getDrawable(R.drawable.vault_icon_check)?.mutate() else null
    private val rightInset: Int get() = if (restoreCard) dp(44) else sideInset
    private var revealFraction = 1f
    private var revealAnimator: android.animation.ValueAnimator? = null
    val isCovered: Boolean get() = revealFraction < 1f
    fun cover() { revealFraction = 0f; invalidate() }
    fun reveal() {
        if (revealFraction == 1f) return
        revealAnimator?.cancel()
        if (!android.animation.ValueAnimator.areAnimatorsEnabled()) {
            revealFraction = 1f; invalidate()
            if (position == 0) performHapticFeedback(android.view.HapticFeedbackConstants.KEYBOARD_TAP)
            return
        }
        // The prototype maps the nominal per-word stagger onto a 420 ms card clock.
        val clock = 420f / (140 * 23 + 280)
        revealAnimator = android.animation.ValueAnimator.ofFloat(0f, 1f).apply {
            startDelay = (position * 140 * clock).toLong()
            duration = (280 * clock).toLong()
            interpolator = android.view.animation.LinearInterpolator()
            addUpdateListener { revealFraction = it.animatedValue as Float; invalidate() }
            addListener(object : android.animation.AnimatorListenerAdapter() {
                override fun onAnimationEnd(animation: android.animation.Animator) {
                    if (isAttachedToWindow && revealFraction == 1f)
                        performHapticFeedback(android.view.HapticFeedbackConstants.KEYBOARD_TAP)
                }
            })
            start()
        }
    }
    override fun onDetachedFromWindow() {
        revealAnimator?.cancel(); revealAnimator = null
        super.onDetachedFromWindow()
    }
    protected abstract fun word(): String?
    protected open fun wordLabel(): String =
        resources.nativeFormat(R.string.native_recovery_word_number, position + 1)
    init {
        id = R.id.vault_native_recovery_word
        isSaveEnabled = false
        isSaveFromParentEnabled = false
        importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        importantForContentCapture = IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
        isFocusable = true
        filterTouchesWhenObscured = true
        SensitiveAccessibility.protect(this) { wordLabel() }
        if (!inPhraseCard && !enteredReview) background = GradientDrawable().apply { setColor(surface); cornerRadius = dp(NativeUiRadii.SURFACE).toFloat() }
    }
    private val sideInset: Int get() = if (restoreCard) dp(20) else if (inPhraseCard || enteredReview) 0 else dp(8)
    private val wordX: Float get() {
        if (setupBackup) return sideInset.toFloat()
        if (enteredReview) return sideInset + maxOf(dp(30).toFloat(), ceil(numberPaint.measureText("24"))) + dp(if (restoreCard) 8 else 6)
        val gap = if (inPhraseCard) dp(10).toFloat() else dp(6).toFloat()
        return sideInset + maxOf(if (inPhraseCard) dp(22).toFloat() else 0f, ceil(numberPaint.measureText("24"))) + gap
    }
    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val width = MeasureSpec.getSize(widthMeasureSpec)
        val lines = if (readOnlyPhrase || enteredReview) 1 else {
            word()?.let { NativeRecoveryWordLayout.lineCount(wordPaint, it, width - wordX - rightInset) } ?: 1
        }
        val minimum = when {
            enteredReview -> dp(48)
            readOnlyPhrase -> dp(40)
            inPhraseCard -> ceil(46.75f * resources.displayMetrics.density).toInt()
            else -> dp(if (isClickable) 48 else 40)
        }
        val desired = if (setupBackup) maxOf(dp(44), ceil(numberPaint.fontSpacing + wordPaint.fontSpacing + dp(6)).toInt())
            else maxOf(minimum, ceil(wordPaint.fontSpacing * lines + dp(16)).toInt())
        setMeasuredDimension(width, if (restoreCard) resolveSize(desired, heightMeasureSpec) else desired)
    }
    override fun onDraw(canvas: Canvas) {
        val word = if (revealFraction < 0.5f) "******" else word().orEmpty()
        val available = maxOf(1f, width - wordX - rightInset)
        val lines = if (readOnlyPhrase || enteredReview) 1 else NativeRecoveryWordLayout.lineCount(wordPaint, word, available)
        val top = if (setupBackup) dp(2) + numberPaint.fontSpacing
            else maxOf(dp(8).toFloat(), (height - wordPaint.fontSpacing * lines) / 2)
        val baseline = top - wordPaint.fontMetrics.ascent
        val wordInk = if (readOnlyPhrase) {
            if (AppAppearance.isDark(context)) VaultFoundationTokens.Dark.onDarkCard else VaultFoundationTokens.Light.onDarkCard
        } else NativeVizorStyle(context).heading
        val numberInk = if (readOnlyPhrase) (wordInk and 0x00ffffff) or (153 shl 24) else if (enteredReview) { if (AppAppearance.isDark(context)) VaultFoundationTokens.Dark.inkTertiary else VaultFoundationTokens.Light.inkTertiary } else NativeVizorStyle(context).secondary
        numberPaint.color = if (enteredReview && isActivated) { if (AppAppearance.isDark(context)) VaultFoundationTokens.Dark.accentInk else VaultFoundationTokens.Light.accent } else numberInk
        numberPaint.textAlign = if (inPhraseCard && !setupBackup) Paint.Align.RIGHT else Paint.Align.LEFT
        val numberX = if (inPhraseCard && !setupBackup) wordX - dp(10) else sideInset.toFloat()
        val numberBaseline = if (setupBackup) dp(2) - numberPaint.fontMetrics.ascent
            else if (alignsNumberToWord) baseline else
            maxOf(dp(8).toFloat(), (height - numberPaint.fontSpacing) / 2) - numberPaint.fontMetrics.ascent
        val ordinal = (position + 1).toString().let { if (alignsNumberToWord) it.padStart(2, '0') else it }
        canvas.drawText(ordinal, numberX, numberBaseline, numberPaint)
        wordPaint.color = wordInk
        val masked = revealFraction < 0.5f
        wordPaint.alpha = (kotlin.math.abs(2 * revealFraction - 1) * (if (masked) 0.4f else 1f) * 255).toInt()
        if (readOnlyPhrase || enteredReview) {
            // Draw a bounded dictionary prefix and public mask runs without a copied word String.
            val actual = if (revealFraction > 0f) word().orEmpty() else ""
            val shown = (revealFraction * actual.length).toInt()
            val length = (6 + (actual.length - 6) * revealFraction).roundToInt()
            val stars = (length - shown).coerceIn(0, 8)
            wordPaint.alpha = 255
            val prefixWidth = wordPaint.measureText(actual, 0, shown)
            val runWidth = prefixWidth + wordPaint.measureText("********", 0, stars)
            val save = canvas.save()
            canvas.translate(wordX, baseline)
            canvas.scale(if (runWidth > available) available / runWidth else 1f, 1f)
            canvas.drawText(actual, 0, shown, 0f, 0f, wordPaint)
            wordPaint.alpha = 102
            canvas.drawText("********", 0, stars, prefixWidth, dp(3).toFloat(), wordPaint)
            canvas.restoreToCount(save)
            numberPaint.color = if (enteredReview) {
                if (isActivated) { if (AppAppearance.isDark(context)) VaultFoundationTokens.Dark.accent else VaultFoundationTokens.Light.accent }
                else { if (AppAppearance.isDark(context)) VaultFoundationTokens.Dark.surfacePressed else VaultFoundationTokens.Light.surfacePressed }
            } else (wordInk and 0x00ffffff) or (51 shl 24)
            numberPaint.strokeWidth = maxOf(1f, resources.displayMetrics.density * if (enteredReview && isActivated) 2 else 1)
            val ruleY = height - resources.displayMetrics.density * 0.5f
            if (!restoreCard) canvas.drawLine(wordX, ruleY, width - sideInset.toFloat(), ruleY, numberPaint)
        } else {
            NativeRecoveryWordLayout.draw(canvas, wordPaint, word, wordX, baseline, available)
        }
        wordPaint.alpha = 255
        acceptedCheck?.let { glyph ->
            glyph.setTint(if (AppAppearance.isDark(context)) VaultFoundationTokens.Dark.ok else VaultFoundationTokens.Light.ok)
            val size = dp(26); val x = width - dp(18) - size; val y = (height - size) / 2
            glyph.setBounds(x, y, x + size, y + size); glyph.draw(canvas)
        }
    }
    override fun refreshNativeAppearance() {
        if (!inPhraseCard && !enteredReview) background = GradientDrawable().apply {
            setColor(NativeVizorStyle(context).base)
            cornerRadius = dp(NativeUiRadii.SURFACE).toFloat()
        }
        invalidate()
    }
    override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
        super.onInitializeAccessibilityNodeInfo(info)
        info.contentDescription = wordLabel()
        info.text = null
        if (isClickable) {
            info.className = Button::class.java.name
            info.addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_CLICK)
        }
    }
    private fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()
    private fun sp(value: Float) = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, value, resources.displayMetrics)
}

internal fun nativeSecretWordClose(context: Context, label: String, ground: Int, ink: Int,
                                   icon: Int = R.drawable.vault_icon_close, close: () -> Unit): android.widget.ImageButton {
    val density = context.resources.displayMetrics.density
    fun dp(value: Int) = (value * density).toInt()
    return android.widget.ImageButton(context).apply {
        id = R.id.vault_native_phrase_close
        contentDescription = label
        isSaveEnabled = false
        filterTouchesWhenObscured = true
        setPadding(dp(11), dp(11), dp(11), dp(11))
        backgroundTintList = null; imageTintList = null
        background = nativeRecoveryControl(android.graphics.Color.TRANSPARENT, ink, dp(NativeUiRadii.PILL).toFloat(), dp(2))
        setImageDrawable(object : android.graphics.drawable.InsetDrawable(
            requireNotNull(context.getDrawable(icon)).mutate(), 0) {
            override fun getIntrinsicWidth() = dp(22)
            override fun getIntrinsicHeight() = dp(22)
        })
        imageTintList = android.content.res.ColorStateList.valueOf(ink)
        setOnClickListener { close() }
    }
}
