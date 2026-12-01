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
    private val readOnlyPhrase: Boolean = false,
    private val editableReview: Boolean = false,
) : View(context) {
    private val usesFoundationType = readOnlyPhrase || editableReview
    private val wordPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = if (usesFoundationType) VaultFoundationTokens.word.typeface() else face
        textSize = sp(if (usesFoundationType) VaultFoundationTokens.word.sizeSp else if (inPhraseCard) 16f else 15f)
    }
    private val numberSize = if (usesFoundationType) VaultFoundationTokens.caption.sizeSp else if (inPhraseCard) 14f else 13f
    private val numberPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = if (usesFoundationType) VaultFoundationTokens.caption.typeface() else face
        fontFeatureSettings = "tnum"
        textSize = sp(numberSize)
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
        val gap = if (inPhraseCard) maxOf(dp(4).toFloat(), numberPaint.textSize * 4 / numberSize) else dp(6).toFloat()
        return sideInset + ceil(numberPaint.measureText("24")) + gap
    }
    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val width = MeasureSpec.getSize(widthMeasureSpec)
        val lines = if (readOnlyPhrase) 1 else {
            word()?.let { NativeRecoveryWordLayout.lineCount(wordPaint, it, width - wordX - sideInset) } ?: 1
        }
        val minimum = when {
            readOnlyPhrase -> dp(38)
            editableReview -> ceil(48f * resources.displayMetrics.density).toInt()
            inPhraseCard -> ceil(46.75f * resources.displayMetrics.density).toInt()
            else -> dp(if (isClickable) 48 else 40)
        }
        setMeasuredDimension(width, maxOf(minimum,
            ceil(wordPaint.fontSpacing * lines + dp(16)).toInt()))
    }
    override fun onDraw(canvas: Canvas) {
        val word = word().orEmpty()
        val available = maxOf(1f, width - wordX - sideInset)
        val lines = if (readOnlyPhrase) 1 else NativeRecoveryWordLayout.lineCount(wordPaint, word, available)
        val top = maxOf(dp(8).toFloat(), (height - wordPaint.fontSpacing * lines) / 2)
        val baseline = top - wordPaint.fontMetrics.ascent
        numberPaint.color = secondary
        canvas.drawText((position + 1).toString().padStart(2, '0'), sideInset.toFloat(), baseline, numberPaint)
        wordPaint.color = heading
        if (readOnlyPhrase) {
            // Keep the entire spelling on one line at large text without
            // reducing its line height or changing the two-column order.
            val advance = wordPaint.measureText(word)
            wordPaint.textScaleX = if (advance > available) available / advance else 1f
            try { canvas.drawText(word, wordX, baseline, wordPaint) }
            finally { wordPaint.textScaleX = 1f }
            numberPaint.color = secondary
            numberPaint.strokeWidth = maxOf(1f, resources.displayMetrics.density)
            canvas.drawLine(wordX, minOf(height - dp(3).toFloat(), baseline + dp(6)),
                width - sideInset.toFloat(), minOf(height - dp(3).toFloat(), baseline + dp(6)), numberPaint)
        } else {
            NativeRecoveryWordLayout.draw(canvas, wordPaint, word, wordX, baseline, available)
        }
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

internal class NativeSecretWordGrid(
    context: Context,
    private val cells: List<View>,
    private val inPhraseCard: Boolean = false,
    private val readOnlyPhrase: Boolean = false,
) : LinearLayout(context) {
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
        val count = if (readOnlyPhrase) {
            if (width >= 3 * 80f * maxOf(1f, resources.configuration.fontScale) + 8f) 3 else 2
        } else columnCount(width, resources.configuration.fontScale)
        if (count != columns) {
            columns = count
            cells.forEach { (it.parent as? LinearLayout)?.removeView(it) }
            removeAllViews()
            val rows = cells.chunked(columns)
            rows.forEachIndexed { rowIndex, group ->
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

internal class NativeSeedPhraseCard(
    context: Context,
    title: String?,
    cells: List<View>,
    readOnlyPhrase: Boolean = false,
    editableReview: Boolean = false,
) : LinearLayout(context) {
    init {
        fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()
        val style = NativeVizorStyle(context)
        orientation = VERTICAL
        isSaveEnabled = false
        isSaveFromParentEnabled = false
        importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        importantForContentCapture = IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
        val usesFoundation = readOnlyPhrase || editableReview
        val horizontal = dp(if (usesFoundation) 20 else 24)
        val vertical = dp(if (usesFoundation) 20 else 32)
        setPadding(horizontal, vertical, horizontal, vertical)
        background = GradientDrawable().apply {
            val plate = if (!usesFoundation) style.phraseCard else if (AppAppearance.isDark(context))
                VaultFoundationTokens.Dark.darkCard else VaultFoundationTokens.Light.darkCard
            setColor(plate)
            cornerRadius = (if (usesFoundation) VaultFoundationTokens.raisedRadius else 32f) *
                resources.displayMetrics.density
        }
        if (title != null) {
            minimumHeight = dp(488)
            val titleRow = LinearLayout(context).apply {
                orientation = HORIZONTAL
                gravity = android.view.Gravity.CENTER_VERTICAL
            }
            val heading = if (usesFoundation) NativeVizorText(context, VaultFoundationTokens.headline)
                else NativeVizorText(context, 18f, 26f).apply {
                    typeface = Typeface.createFromAsset(context.assets, "flutter_assets/assets/fonts/Geist-SemiBold.ttf")
                    letterSpacing = -0.24f / 18f
                }
            titleRow.addView(heading.apply {
                text = title
                setTextColor(style.phraseWord)
                isAccessibilityHeading = true
                isSaveEnabled = false
            }, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
            addView(titleRow, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply {
                bottomMargin = dp(18)
            })
        }
        addView(NativeSecretWordGrid(context, cells, inPhraseCard = true,
            readOnlyPhrase = readOnlyPhrase))
    }
}

internal class NativeSeedPhraseIntroduction(context: Context, setup: Boolean = false) : LinearLayout(context) {
    val title = NativeVizorText(context, VaultFoundationTokens.title, wholeWordFloorSp = 16f)

    init {
        fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()
        val style = NativeVizorStyle(context)
        orientation = VERTICAL
        gravity = android.view.Gravity.CENTER_HORIZONTAL
        isSaveEnabled = false
        addView(title.apply {
            text = resources.getString(if (setup) R.string.native_recovery_setup_phrase_title
                else R.string.native_phrase_title)
            gravity = android.view.Gravity.CENTER
            setTextColor(style.heading)
            isAccessibilityHeading = true
            isSaveEnabled = false
        }, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        val detail = NativeVizorText(context, VaultFoundationTokens.body)
        addView(detail.apply {
            text = resources.getString(if (setup) R.string.native_recovery_setup_phrase_paper
                else R.string.native_recovery_write_paper)
            gravity = android.view.Gravity.CENTER
            setTextColor(style.body)
            isSaveEnabled = false
        }, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(12)
        })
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
