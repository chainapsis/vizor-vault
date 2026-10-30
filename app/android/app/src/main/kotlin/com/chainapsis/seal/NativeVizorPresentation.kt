package com.chainapsis.seal

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.Paint
import android.graphics.Path
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.ShapeDrawable
import android.graphics.drawable.shapes.PathShape
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.animation.DecelerateInterpolator
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.TextView
import android.util.TypedValue

/** Public presentation only. Secret ownership and concealment stay with each native modal. */
internal class NativeVizorStyle(context: Context) {
    private val dark = AppAppearance.isDark(context)
    val ground = Color.parseColor(if (dark) "#1B1F1F" else "#F7F7F7")
    val base = Color.parseColor(if (dark) "#232828" else "#FFFFFF")
    val raised = Color.parseColor(if (dark) "#2D3232" else "#EBEBEB")
    val heading = Color.parseColor(if (dark) "#FFFFFF" else "#141818")
    val body = Color.parseColor(if (dark) "#C2C3C3" else "#4D5252")
    val secondary = Color.parseColor(if (dark) "#A3A4A4" else "#626767")
    val control = Color.parseColor(if (dark) "#F7F7F7" else "#2E3232")
    val onControl = ground
    val plum = Color.parseColor(if (dark) "#C48AD4" else "#772E89")
    val onPlum = if (dark) ground else Color.parseColor("#F7F7F7")
    val warning = Color.parseColor(if (dark) "#D7B481" else "#9A5B00")
    val title: Typeface by lazy(LazyThreadSafetyMode.NONE) {
        Typeface.createFromAsset(context.assets, "flutter_assets/assets/fonts/YoungSerif-Regular.ttf")
    }
    val mono: Typeface by lazy(LazyThreadSafetyMode.NONE) {
        Typeface.createFromAsset(context.assets, "flutter_assets/assets/fonts/GeistMono-Regular.ttf")
    }
}

internal enum class NativeVizorGlyph { LOCK, TRASH, WARNING, INFO, CHECK }

/** Fixed public line icons; no secret text, image acquisition or retained snapshots. */
internal fun nativeVizorGlyph(context: Context, kind: NativeVizorGlyph, ink: Int, circled: Boolean = false): ImageView {
    val density = context.resources.displayMetrics.density
    fun dp(value: Int) = (value * density).toInt()
    val path = Path().apply {
        when (kind) {
            NativeVizorGlyph.LOCK -> {
                addRoundRect(5f, 10f, 19f, 21f, 2f, 2f, Path.Direction.CW)
                moveTo(8f, 10f); lineTo(8f, 7f); cubicTo(8f, 2f, 16f, 2f, 16f, 7f); lineTo(16f, 10f)
                moveTo(12f, 14f); lineTo(12f, 17f)
            }
            NativeVizorGlyph.TRASH -> {
                moveTo(3f, 6f); lineTo(21f, 6f)
                moveTo(8f, 6f); lineTo(8f, 3f); lineTo(16f, 3f); lineTo(16f, 6f)
                moveTo(5f, 6f); lineTo(6f, 21f); lineTo(18f, 21f); lineTo(19f, 6f)
                moveTo(10f, 10f); lineTo(10f, 17f); moveTo(14f, 10f); lineTo(14f, 17f)
            }
            NativeVizorGlyph.WARNING -> {
                moveTo(12f, 3f); lineTo(22f, 21f); lineTo(2f, 21f); close()
                moveTo(12f, 9f); lineTo(12f, 14f); moveTo(12f, 17f); lineTo(12f, 17.1f)
            }
            NativeVizorGlyph.INFO -> {
                addCircle(12f, 12f, 9f, Path.Direction.CW)
                moveTo(12f, 11f); lineTo(12f, 17f); moveTo(12f, 7f); lineTo(12f, 7.1f)
            }
            NativeVizorGlyph.CHECK -> {
                moveTo(5f, 12f); lineTo(10f, 17f); lineTo(20f, 7f)
            }
        }
    }
    return ImageView(context).apply {
        isSaveEnabled = false
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        setImageDrawable(ShapeDrawable(PathShape(path, 24f, 24f)).apply {
            intrinsicWidth = dp(24); intrinsicHeight = dp(24)
            paint.color = ink; paint.style = Paint.Style.STROKE; paint.strokeWidth = 1.7f
            paint.strokeCap = Paint.Cap.ROUND; paint.strokeJoin = Paint.Join.ROUND
        })
        if (circled) {
            val style = NativeVizorStyle(context)
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL; setColor(style.base); setStroke(dp(1), style.raised)
            }
            setPadding(dp(18), dp(18), dp(18), dp(18))
        }
    }
}

/** Symmetric title space keeps the heading centered independently of the trailing close target. */
internal class NativeVizorHeader(context: Context, title: View?, close: View) : FrameLayout(context) {
    init {
        fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()
        isSaveEnabled = false
        minimumHeight = dp(56)
        title?.let {
            addView(it, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT,
                Gravity.CENTER).apply { marginStart = dp(44); marginEnd = dp(44) })
        }
        addView(close, LayoutParams(dp(44), dp(44), Gravity.END or Gravity.TOP))
    }
}

/** Public serif headings only; private word canvases and body scaling are separate. */
internal class NativeVizorTitle(context: Context, private val nominalSp: Float) : TextView(context) {
    init {
        setTextSize(TypedValue.COMPLEX_UNIT_SP, nominalSp)
        fontFeatureSettings = "lnum"
        letterSpacing = -0.4f / nominalSp
        includeFontPadding = false
        hyphenationFrequency = android.text.Layout.HYPHENATION_FREQUENCY_NONE
    }
    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val width = MeasureSpec.getSize(widthMeasureSpec) - compoundPaddingLeft - compoundPaddingRight
        val nominal = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, nominalSp, resources.displayMetrics)
        val measuring = Paint(paint).apply { textSize = nominal }
        val longest = text.toString().split(Regex("\\s+")).maxOfOrNull(measuring::measureText) ?: 0f
        val fitted = if (width > 0 && MeasureSpec.getMode(widthMeasureSpec) != MeasureSpec.UNSPECIFIED && longest > width)
            nominal * width / longest else nominal
        if (kotlin.math.abs(textSize - fitted) > 0.1f) setTextSize(TypedValue.COMPLEX_UNIT_PX, fitted)
        val leading = kotlin.math.round(fitted * (nominalSp + 4f) / nominalSp).toInt().coerceAtLeast(1)
        // Use one line-box authority: TextView spacing plus a height span would
        // apply the natural-font correction twice on real native font metrics.
        if (lineSpacingExtra != 0f || lineSpacingMultiplier != 1f) setLineSpacing(0f, 1f)
        val paragraph = text as? android.text.Spanned
        val span = paragraph?.getSpans(0, paragraph.length, android.text.style.LineHeightSpan.Standard::class.java)?.singleOrNull()
        if (span?.height != leading) {
            // The span also sets the final line box; TextView line spacing alone
            // otherwise leaves this font's taller natural last-line metrics.
            text = android.text.SpannableString(text.toString()).apply {
                setSpan(android.text.style.LineHeightSpan.Standard(leading), 0, length,
                    android.text.Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            }
        }
        super.onMeasure(widthMeasureSpec, heightMeasureSpec)
    }
}

internal object NativeEntryMotion {
    const val DURATION_MS = 200L

    fun showContent(root: ViewGroup) {
        val motionEnabled = ValueAnimator.areAnimatorsEnabled()
        repeat(root.childCount) { index ->
            root.getChildAt(index).apply {
                animate().cancel()
                alpha = if (motionEnabled) 0f else 1f
                if (motionEnabled) animate().alpha(1f).setDuration(DURATION_MS)
                    .setInterpolator(DecelerateInterpolator()).start()
            }
        }
    }

    /** Called before replacing/removing content; no outgoing view is retained to animate dismissal. */
    fun cancel(root: ViewGroup) {
        repeat(root.childCount) { index ->
            root.getChildAt(index).apply { animate().cancel(); alpha = 1f }
        }
    }
}

internal fun nativeVizorPrivacyCover(context: Context) = FrameLayout(context).apply {
    setBackgroundColor(NativeVizorStyle(context).ground)
    isClickable = true
    importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
}

/** Attach only after the opaque cover is installed; the mark is public and never captures content. */
internal fun addNativeVizorCoverMark(cover: FrameLayout) {
    val size = (88 * cover.resources.displayMetrics.density).toInt()
    cover.addView(object : ImageView(cover.context) {
        private val tileClip = Path()
        override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
            super.onSizeChanged(w, h, oldw, oldh)
            val radius = 20 * resources.displayMetrics.density
            tileClip.reset()
            tileClip.addRoundRect(0f, 0f, w.toFloat(), h.toFloat(), radius, radius, Path.Direction.CW)
            // The approved launcher export has a 186px seal tile centered in 432px
            // transparent padding. Crop only that padding at draw time.
            val image = drawable ?: return
            val scale = w / (image.intrinsicWidth * (186f / 432f))
            imageMatrix = android.graphics.Matrix().apply {
                setScale(scale, scale)
                postTranslate((w - image.intrinsicWidth * scale) / 2, (h - image.intrinsicHeight * scale) / 2)
            }
        }
        override fun onDraw(canvas: android.graphics.Canvas) {
            val saved = canvas.save()
            // Keep the public tile identical in hardware and native View.draw captures.
            canvas.clipPath(tileClip)
            super.onDraw(canvas)
            canvas.restoreToCount(saved)
        }
    }.apply {
        isSaveEnabled = false
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        setImageResource(R.drawable.vault_launcher_mark)
        scaleType = ImageView.ScaleType.MATRIX
        clipToOutline = true
        outlineProvider = object : android.view.ViewOutlineProvider() {
            override fun getOutline(view: View, outline: android.graphics.Outline) {
                outline.setRoundRect(0, 0, view.width, view.height, 20 * view.resources.displayMetrics.density)
            }
        }
    }, FrameLayout.LayoutParams(size, size, Gravity.CENTER))
}
