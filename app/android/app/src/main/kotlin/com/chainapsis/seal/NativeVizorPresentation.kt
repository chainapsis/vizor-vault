package com.chainapsis.seal

import android.animation.ValueAnimator
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.Paint
import android.graphics.Path
import android.graphics.drawable.GradientDrawable
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.ViewTreeObserver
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

/** Approved public fill geometry; no secret text, image acquisition or retained snapshots. */
internal fun nativeVizorGlyph(context: Context, kind: NativeVizorGlyph, ink: Int, circled: Boolean = false): ImageView {
    val density = context.resources.displayMetrics.density
    fun dp(value: Int) = (value * density).toInt()
    val resource = when (kind) {
        NativeVizorGlyph.LOCK -> R.drawable.vault_icon_lock
        NativeVizorGlyph.TRASH -> R.drawable.vault_icon_trash
        NativeVizorGlyph.WARNING -> R.drawable.vault_icon_warning
        NativeVizorGlyph.INFO -> R.drawable.vault_icon_info
        NativeVizorGlyph.CHECK -> R.drawable.vault_icon_check
    }
    return ImageView(context).apply {
        isSaveEnabled = false
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        setImageResource(resource)
        imageTintList = ColorStateList.valueOf(ink)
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
    const val RETURN_DURATION_MS = 220L
    private val reveals = java.util.WeakHashMap<ViewGroup, Any>()
    private val pendingDraws = java.util.WeakHashMap<ViewGroup, ViewTreeObserver.OnDrawListener>()

    fun showContent(root: ViewGroup) {
        cancel(root)
        val motionEnabled = ValueAnimator.areAnimatorsEnabled()
        val token = Any()
        reveals[root] = token
        val rise = 24f * root.resources.displayMetrics.density
        repeat(root.childCount) { index ->
            root.getChildAt(index).apply {
                animate().cancel()
                alpha = if (motionEnabled) 0f else 1f
                translationY = if (motionEnabled) rise else 0f
                if (motionEnabled) animate().setDuration(DURATION_MS)
                    .setInterpolator(DecelerateInterpolator())
            }
        }
        if (!motionEnabled) {
            reveals.remove(root)
            return
        }
        val observer = object : ViewTreeObserver.OnDrawListener {
            private var coveredFrameDrawn = false

            override fun onDraw() {
                if (coveredFrameDrawn || reveals[root] !== token) return
                coveredFrameDrawn = true
                // OnDraw is the first proof that the opaque root and hidden
                // content reached an actual draw. Remove the listener outside
                // draw dispatch, then reveal on the following frame only.
                root.post remove@{
                    if (pendingDraws[root] !== this) return@remove
                    if (root.viewTreeObserver.isAlive) root.viewTreeObserver.removeOnDrawListener(this)
                    pendingDraws.remove(root)
                    root.postOnAnimation {
                        if (reveals[root] !== token || !root.isAttachedToWindow) return@postOnAnimation
                        repeat(root.childCount) { index ->
                            root.getChildAt(index).animate().alpha(1f).translationY(0f)
                                .setDuration(DURATION_MS).setInterpolator(DecelerateInterpolator())
                                .withEndAction { if (reveals[root] === token) reveals.remove(root) }.start()
                        }
                    }
                }
            }
        }
        pendingDraws[root] = observer
        root.viewTreeObserver.addOnDrawListener(observer)
    }

    /** Called before replacing/removing content; no outgoing view is retained to animate dismissal. */
    fun cancel(root: ViewGroup) {
        reveals.remove(root)
        pendingDraws.remove(root)?.let { observer ->
            if (root.viewTreeObserver.isAlive) root.viewTreeObserver.removeOnDrawListener(observer)
        }
        repeat(root.childCount) { index ->
            root.getChildAt(index).apply { animate().cancel(); alpha = 1f; translationY = 0f }
        }
    }

    /**
     * Installs an independent public ground cover above the native surface.
     * The caller still conceals secrets, drains native work, removes the exact
     * owner, and delivers its terminal callback without waiting for this cover.
     */
    fun installFlutterReturnCover(root: ViewGroup): View? {
        cancel(root)
        val parent = root.parent as? ViewGroup ?: return null
        repeat(root.childCount) { index ->
            root.getChildAt(index).apply {
                alpha = 0f
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            }
        }
        return nativeVizorPrivacyCover(root.context).also { cover ->
            parent.addView(cover, ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        }
    }

    fun revealFlutter(cover: View?) {
        cover ?: return
        if (!ValueAnimator.areAnimatorsEnabled()) {
            (cover.parent as? ViewGroup)?.removeView(cover)
            return
        }
        cover.animate().cancel()
        cover.animate().alpha(0f).setDuration(RETURN_DURATION_MS)
            .setInterpolator(DecelerateInterpolator()).withEndAction {
                (cover.parent as? ViewGroup)?.removeView(cover)
            }.start()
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
