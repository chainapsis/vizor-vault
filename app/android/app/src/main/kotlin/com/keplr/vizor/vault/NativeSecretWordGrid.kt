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
    surface: Int,
    private val heading: Int,
    private val secondary: Int,
    private val inPhraseCard: Boolean = false,
) : View(context) {
    private val wordPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = face
        textSize = sp(if (inPhraseCard) 16f else 15f)
    }
    private val numberPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = face
        fontFeatureSettings = "tnum"
        textSize = sp(if (inPhraseCard) 14f else 13f)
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
        if (!inPhraseCard) background = GradientDrawable().apply { setColor(surface); cornerRadius = dp(NativeUiRadii.SURFACE).toFloat() }
    }
    private val sideInset: Int get() = if (inPhraseCard) 0 else dp(8)
    private val wordX: Float get() {
        val gap = if (inPhraseCard) maxOf(dp(4).toFloat(), numberPaint.textSize * 4 / 14) else dp(6).toFloat()
        return sideInset + ceil(numberPaint.measureText("24")) + gap
    }
    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val width = MeasureSpec.getSize(widthMeasureSpec)
        val lines = word()?.let { NativeRecoveryWordLayout.lineCount(wordPaint, it, width - wordX - sideInset) } ?: 1
        setMeasuredDimension(width, maxOf(if (inPhraseCard) ceil(46.75f * resources.displayMetrics.density).toInt() else dp(if (isClickable) 48 else 40),
            ceil(wordPaint.fontSpacing * lines + dp(16)).toInt()))
    }
    override fun onDraw(canvas: Canvas) {
        val word = word().orEmpty()
        val lines = NativeRecoveryWordLayout.lineCount(wordPaint, word, width - wordX - sideInset)
        val top = maxOf(dp(8).toFloat(), (height - wordPaint.fontSpacing * lines) / 2)
        val baseline = top - wordPaint.fontMetrics.ascent
        numberPaint.color = secondary
        canvas.drawText((position + 1).toString().padStart(2, '0'), sideInset.toFloat(), baseline, numberPaint)
        wordPaint.color = heading
        NativeRecoveryWordLayout.draw(canvas, wordPaint, word, wordX, baseline, width - wordX - sideInset)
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

internal class NativeSecretWordGrid(context: Context, private val cells: List<View>, private val inPhraseCard: Boolean = false) : LinearLayout(context) {
    private var columns = 0
    init {
        orientation = VERTICAL
        isSaveEnabled = false
        isSaveFromParentEnabled = false
        importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        importantForContentCapture = IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
    }
    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val width = MeasureSpec.getSize(widthMeasureSpec) / resources.displayMetrics.density
        val count = columnCount(width, resources.configuration.fontScale)
        if (count != columns) {
            columns = count
            cells.forEach { (it.parent as? LinearLayout)?.removeView(it) }
            removeAllViews()
            cells.chunked(columns).forEachIndexed { rowIndex, group ->
                val row = LinearLayout(context).apply { orientation = HORIZONTAL; isSaveEnabled = false }
                repeat(columns) { index ->
                    row.addView(group.getOrNull(index) ?: View(context), LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f).apply {
                        if (index > 0) marginStart = dp(4)
                    })
                }
                addView(row, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply {
                    if (rowIndex > 0 && !inPhraseCard) topMargin = dp(4)
                })
            }
        }
        super.onMeasure(widthMeasureSpec, heightMeasureSpec)
    }
    private fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()
    companion object {
        fun columnCount(widthDp: Float, fontScale: Float): Int =
            ((maxOf(0f, widthDp) + 4f) / (96f * maxOf(1f, fontScale) + 4f)).toInt().coerceIn(1, 3)
    }
}

internal class NativeSeedPhraseCard(context: Context, title: String?, cells: List<View>) : LinearLayout(context) {
    init {
        fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()
        val style = NativeVizorStyle(context)
        orientation = VERTICAL
        isSaveEnabled = false
        isSaveFromParentEnabled = false
        importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        importantForContentCapture = IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
        setPadding(dp(24), dp(32), dp(24), dp(32))
        background = GradientDrawable().apply { setColor(style.phraseCard); cornerRadius = dp(32).toFloat() }
        elevation = dp(2).toFloat()
        if (title != null) {
            minimumHeight = dp(488)
            addView(NativeVizorText(context, 18f, 26f).apply {
                text = title
                typeface = Typeface.createFromAsset(context.assets, "flutter_assets/assets/fonts/Geist-SemiBold.ttf")
                letterSpacing = -0.24f / 18f
                setTextColor(style.phraseWord)
                isAccessibilityHeading = true
                isSaveEnabled = false
            }, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(24) })
        }
        addView(NativeSecretWordGrid(context, cells, inPhraseCard = true))
    }
}

internal class NativeSecretWordHeader(context: Context, title: View, close: View) : LinearLayout(context) {
    init {
        orientation = HORIZONTAL
        gravity = android.view.Gravity.CENTER_VERTICAL
        isSaveEnabled = false
        addView(title, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
        val size = (48 * resources.displayMetrics.density).toInt()
        addView(close, LayoutParams(size, size))
    }
}

internal fun nativeSecretWordClose(context: Context, label: String, ground: Int, ink: Int,
                                   close: () -> Unit): android.widget.ImageButton {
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
            requireNotNull(context.getDrawable(R.drawable.vault_icon_close)).mutate(), 0) {
            override fun getIntrinsicWidth() = dp(22)
            override fun getIntrinsicHeight() = dp(22)
        })
        imageTintList = android.content.res.ColorStateList.valueOf(ink)
        setOnClickListener { close() }
    }
}
