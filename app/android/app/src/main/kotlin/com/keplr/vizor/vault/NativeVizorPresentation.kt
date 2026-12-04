package com.keplr.vizor.vault

import android.animation.ValueAnimator
import android.app.Activity
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Canvas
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
internal class NativeVizorStyle(private val context: Context) {
    private val dark get() = AppAppearance.isDark(context)
    val ground get() = Color.parseColor(if (dark) "#1B1F1F" else "#F7F7F7")
    val base get() = Color.parseColor(if (dark) "#232828" else "#FFFFFF")
    val raised get() = Color.parseColor(if (dark) "#2D3232" else "#EBEBEB")
    val heading get() = Color.parseColor(if (dark) "#FFFFFF" else "#141818")
    val body get() = Color.parseColor(if (dark) "#C2C3C3" else "#4D5252")
    val secondary get() = Color.parseColor(if (dark) "#A3A4A4" else "#626767")
    val control get() = Color.parseColor(if (dark) "#F7F7F7" else "#2E3232")
    val onControl get() = ground
    val primaryPressed = Color.parseColor("#862D4E")
    val onPrimaryPressed = Color.parseColor("#F7F7F7")
    val plum get() = Color.parseColor(if (dark) "#C48AD4" else "#772E89")
    val onPlum get() = if (dark) ground else Color.parseColor("#F7F7F7")
    val warning get() = Color.parseColor(if (dark) "#EFC66E" else "#845B15")
    val error get() = Color.parseColor(if (dark) "#ED9FA7" else "#963E49")
    val phraseCard = Color.parseColor("#2E3232")
    val controlOutline = Color.rgb(133, 134, 134)
    val crimson get() = Color.parseColor(if (dark) "#C4476F" else "#A83861")
    val phraseWord = Color.WHITE
    val phraseNumber = Color.argb(153, 255, 255, 255)
    val title: Typeface by lazy(LazyThreadSafetyMode.NONE) {
        Typeface.createFromAsset(context.assets, "flutter_assets/assets/fonts/YoungSerif-Medium.ttf")
    }
    val mono: Typeface by lazy(LazyThreadSafetyMode.NONE) {
        Typeface.createFromAsset(context.assets, "flutter_assets/assets/fonts/GeistMono-Regular.ttf")
    }
}

/** Reapplies palette-only properties to an existing native surface. */
internal interface NativeAppearanceSurface {
    fun refreshNativeAppearance()
}

internal class NativeAppearanceBindings {
    private val updates = mutableListOf<() -> Unit>()

    fun bind(update: () -> Unit) {
        updates += update
        update()
    }

    fun refresh() = updates.forEach { it() }

    fun clear() = updates.clear()
}

internal fun refreshNativeAppearanceTree(view: View) {
    (view as? NativeAppearanceSurface)?.refreshNativeAppearance()
    if (view is ViewGroup) {
        for (index in 0 until view.childCount) refreshNativeAppearanceTree(view.getChildAt(index))
    }
}

internal enum class NativeVizorGlyph { LOCK, SHIELD, WARNING, CHECK }

/** Approved public fill geometry; no secret text, image acquisition or retained snapshots. */
internal fun nativeVizorGlyph(context: Context, kind: NativeVizorGlyph, ink: Int, circled: Boolean = false): ImageView {
    val density = context.resources.displayMetrics.density
    fun dp(value: Int) = (value * density).toInt()
    val resource = when (kind) {
        NativeVizorGlyph.LOCK -> R.drawable.vault_icon_lock
        NativeVizorGlyph.SHIELD -> R.drawable.vault_icon_shield
        NativeVizorGlyph.WARNING -> R.drawable.vault_icon_warning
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
internal class NativeVizorHeader(context: Context, title: View?, close: View, leading: Boolean = false) : FrameLayout(context) {
    init {
        fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()
        isSaveEnabled = false
        minimumHeight = dp(if (title == null) 56 else (56 * resources.configuration.fontScale.coerceAtLeast(1f)).toInt())
        title?.let {
            addView(it, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT,
                Gravity.CENTER).apply { marginStart = dp(44); marginEnd = dp(44) })
        }
        val edge = if (leading) Gravity.START else Gravity.END
        val target = if (leading) 48 else 44
        addView(close, LayoutParams(dp(target), dp(target), edge or Gravity.CENTER_VERTICAL))
    }
}

/** The shared recovery task bar keeps equal clearances around the title. */
internal class NativeRecoveryTitleBar(
    context: Context,
    value: String,
    control: View,
    leading: Boolean,
    progress: NativeSetupProgress? = null,
) : FrameLayout(context) {
    val title = NativeVizorText(context, 18f, 26f).apply {
        text = value
        contentDescription = value
        typeface = Typeface.createFromAsset(context.assets, "flutter_assets/assets/fonts/Geist-SemiBold.ttf")
        setTextColor(NativeVizorStyle(context).heading)
        letterSpacing = -0.24f / 18f
        gravity = Gravity.CENTER
        isAccessibilityHeading = true
        isSaveEnabled = false
    }

    init {
        fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()
        isSaveEnabled = false
        minimumHeight = dp(if (progress == null) 74 else 52)
        if (progress == null) {
            addView(title, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT, Gravity.CENTER).apply {
                marginStart = dp(56)
                marginEnd = dp(56)
                topMargin = dp(12)
                bottomMargin = dp(12)
            })
        } else {
            addView(progress, LayoutParams(dp(148), dp(44), Gravity.CENTER))
        }
        val edge = if (leading) Gravity.START else Gravity.END
        addView(control, LayoutParams(dp(48), dp(50), edge or Gravity.CENTER_VERTICAL).apply {
            marginStart = dp(12)
            marginEnd = dp(12)
        })
    }
}

// BEGIN generated setup progress
internal object SetupProgressModel {
    const val segmentCount = 3
    const val lockIndex = 1
    const val backupIndex = 2
    const val unlockMethod = 0.25f
    const val setPin = 0.5f
    const val confirmPin = 0.75f
    const val setPassword = 0.6f
    const val biometrics = 1.0f
}
// END generated setup progress

internal class NativeSetupProgress(
    context: Context,
    private val step: Step,
) : View(context), NativeAppearanceSurface {
    enum class Step(val index: Int, val label: Int) {
        LOCK(SetupProgressModel.lockIndex, R.string.native_recovery_step_lock),
        BACKUP(SetupProgressModel.backupIndex, R.string.native_recovery_step_backup),
    }

    private val segmentCount = SetupProgressModel.segmentCount
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val dark get() = AppAppearance.isDark(context)
    private val track get() = if (dark) VaultFoundationTokens.Dark.hairline else VaultFoundationTokens.Light.hairline
    private val ink get() = if (dark) VaultFoundationTokens.Dark.ink else VaultFoundationTokens.Light.ink
    var fraction = 0f
        private set

    init {
        id = R.id.vault_native_setup_progress
        isSaveEnabled = false
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_YES
        contentDescription = resources.getString(R.string.native_recovery_step_progress,
            step.index + 1, segmentCount, resources.getString(step.label))
    }

    fun update(fraction: Float, detail: String? = null) {
        if (stateDescription != detail) stateDescription = detail
        val clamped = fraction.coerceIn(0f, 1f)
        if (this.fraction == clamped) return
        this.fraction = clamped
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val density = resources.displayMetrics.density
        val gap = 4 * density
        val radius = 2 * density
        val segment = (width - gap * (segmentCount - 1)) / segmentCount
        if (segment <= 0f) return
        val top = height / 2f - radius
        repeat(segmentCount) { index ->
            val left = index * (segment + gap)
            val right = left + segment
            val bottom = top + gap
            paint.color = track
            canvas.drawRoundRect(left, top, right, bottom, radius, radius, paint)
            val fill = when {
                index < step.index -> 1f
                index == step.index -> fraction
                else -> 0f
            }
            if (fill > 0f) {
                val restore = canvas.save()
                canvas.clipRect(left, top, left + segment * fill, bottom)
                paint.color = ink
                canvas.drawRoundRect(left, top, right, bottom, radius, radius, paint)
                canvas.restoreToCount(restore)
            }
        }
    }

    override fun refreshNativeAppearance() = invalidate()

    companion object {
        fun backupFraction(count: Int): Float = 0.08f + 0.92f * count / 24
    }
}

internal class NativeDashedNotice(
    context: Context,
    text: Int = R.string.native_recovery_setup_phrase_notice,
    icon: NativeVizorGlyph = NativeVizorGlyph.SHIELD,
    ink: Int? = null,
    identifier: Int = R.id.vault_native_setup_phrase_notice,
    trackingScalesWithText: Boolean = true,
) : FrameLayout(context), NativeAppearanceSurface {
    private val fixedInk = ink
    private val label = NativeVizorText(context, VaultFoundationTokens.callout,
        trackingScalesWithText = trackingScalesWithText)
    private val glyph = nativeVizorGlyph(context, icon, fixedInk ?: NativeVizorStyle(context).crimson)
    private val badge = FrameLayout(context)

    init {
        val density = resources.displayMetrics.density
        fun dp(value: Int) = kotlin.math.round(value * density).toInt()
        id = identifier
        isSaveEnabled = false
        addView(label.apply {
            setText(text)
            typeface = Typeface.create(Typeface.DEFAULT, 600, false)
            gravity = Gravity.CENTER
            setPadding(dp(22), dp(22), dp(22), dp(16))
        }, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(14)
        })
        addView(badge.apply {
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            addView(glyph, LayoutParams(dp(28), dp(28), Gravity.CENTER))
        }, LayoutParams(dp(44), dp(28), Gravity.TOP or Gravity.CENTER_HORIZONTAL))
        refreshNativeAppearance()
    }

    override fun refreshNativeAppearance() {
        val density = resources.displayMetrics.density
        fun dp(value: Int) = kotlin.math.round(value * density).toInt()
        val style = NativeVizorStyle(context)
        val dark = AppAppearance.isDark(context)
        val outline = if (dark) VaultFoundationTokens.Dark.surfacePressed else VaultFoundationTokens.Light.surfacePressed
        val accent = if (dark) VaultFoundationTokens.Dark.accent else VaultFoundationTokens.Light.accent
        label.setTextColor(style.secondary)
        label.background = GradientDrawable().apply {
            cornerRadius = dp(24).toFloat()
            setColor(Color.TRANSPARENT)
            setStroke(dp(2), outline, 5 * density, 7 * density)
        }
        badge.setBackgroundColor(style.ground)
        glyph.imageTintList = ColorStateList.valueOf(fixedInk ?: accent)
    }
}

internal fun nativeRecoveryNotice(context: Context, value: String, icon: NativeVizorGlyph, ink: Int): View {
    fun dp(value: Int) = (value * context.resources.displayMetrics.density).toInt()
    return android.widget.LinearLayout(context).apply {
        orientation = android.widget.LinearLayout.HORIZONTAL
        addView(nativeVizorGlyph(context, icon, ink),
            android.widget.LinearLayout.LayoutParams(dp(20), dp(20)).apply { marginEnd = dp(8) })
        addView(NativeVizorText(context, 16f, 24f).apply {
            text = value
            typeface = Typeface.createFromAsset(context.assets, "flutter_assets/assets/fonts/Geist-Regular.ttf")
            setTextColor(ink)
            isSaveEnabled = false
        }, android.widget.LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
    }
}

internal class NativeRecoveryPositionChips(context: Context) : android.widget.LinearLayout(context) {
    private val style = NativeVizorStyle(context)
    private val face = Typeface.createFromAsset(context.assets, "flutter_assets/assets/fonts/Geist-SemiBold.ttf")
    init {
        orientation = HORIZONTAL
        gravity = Gravity.CENTER
        isSaveEnabled = false
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
    }

    fun update(positions: List<Int>, current: Int) {
        removeAllViews()
        fun dp(value: Float) = kotlin.math.round(value * resources.displayMetrics.density).toInt()
        positions.forEachIndexed { slot, position ->
            addView(NativeVizorText(context, 17f, 24f).apply {
                text = (position + 1).toString().padStart(2, '0')
                typeface = face
                gravity = Gravity.CENTER
                minWidth = dp(64f)
                minHeight = dp(30f)
                setTextColor(when {
                    slot == current -> style.onControl
                    slot < current -> style.secondary
                    else -> style.heading
                })
                background = GradientDrawable().apply {
                    setColor(when {
                        slot == current -> style.control
                        slot < current -> style.raised
                        else -> style.ground
                    })
                    cornerRadius = dp(8f).toFloat()
                    if (slot > current) setStroke(dp(1.5f), style.control)
                }
            }, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply {
                if (slot > 0) marginStart = dp(4f)
            })
        }
    }
}

internal enum class NativeVizorTitleRole { STANDARD, STATUS }

/** Public serif headings only; private word canvases and body scaling are separate. */
internal class NativeVizorTitle(
    context: Context,
    private val nominalSp: Float,
    private val role: NativeVizorTitleRole = NativeVizorTitleRole.STANDARD,
    private val trackingScalesWithText: Boolean = true,
) : TextView(context) {
    init {
        setTextSize(TypedValue.COMPLEX_UNIT_SP, nominalSp)
        fontFeatureSettings = "lnum"
        letterSpacing = if (trackingScalesWithText) -0.4f / nominalSp
            else nativeLogicalTracking(context, -0.4f, textSize)
        includeFontPadding = false
        hyphenationFrequency = android.text.Layout.HYPHENATION_FREQUENCY_NONE
        breakStrategy = android.text.Layout.BREAK_STRATEGY_BALANCED
    }
    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val width = MeasureSpec.getSize(widthMeasureSpec) - compoundPaddingLeft - compoundPaddingRight
        val systemNominal = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, nominalSp, resources.displayMetrics)
        // Cap the effective status size, including nonlinear platform SP scaling.
        // Standard content/header titles retain the platform conversion in full.
        val nominal = if (role == NativeVizorTitleRole.STATUS)
            minOf(systemNominal, nominalSp * resources.displayMetrics.density * 1.5f) else systemNominal
        val trackingPx = -0.4f * resources.displayMetrics.density
        val fitted = if (MeasureSpec.getMode(widthMeasureSpec) == MeasureSpec.UNSPECIFIED)
            nominal else if (trackingScalesWithText) fitWholeWordTitle(text, paint, nominal, width, floor = 1f)
            else fitWholeWordTitle(text, paint, nominal, width, floor = 1f, trackingPx = trackingPx)
        if (kotlin.math.abs(textSize - fitted) > 0.1f || (role == NativeVizorTitleRole.STATUS && textSize > nominal)) setTextSize(TypedValue.COMPLEX_UNIT_PX, fitted)
        if (!trackingScalesWithText) letterSpacing = trackingPx / textSize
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
    const val BODY_DURATION_MS = 140L
    private val bodies = java.util.WeakHashMap<ViewGroup, List<View>>()
    private val returns = java.util.WeakHashMap<ViewGroup, View>()
    private val returnFrames = java.util.WeakHashMap<View, Runnable>()

    private fun cancelReturnFrame(cover: View) {
        returnFrames.remove(cover)?.let(cover::removeCallbacks)
    }
    private val reveals = java.util.WeakHashMap<ViewGroup, Any>()
    private val pendingDraws = java.util.WeakHashMap<ViewGroup, ViewTreeObserver.OnDrawListener>()

    fun showContent(root: ViewGroup) {
        cancel(root)
        // The incoming opaque root replaces only this helper's public cover.
        (root.parent as? ViewGroup)?.let { parent ->
            returns.remove(parent)?.let { cover ->
                cancelReturnFrame(cover)
                cover.animate().cancel()
                parent.removeView(cover)
            }
        }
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

    /** Replace public phase text immediately; input and native work do not await the fade. */
    fun changeBody(root: ViewGroup, views: List<View>, update: () -> Unit) {
        bodies.remove(root)?.forEach { it.animate().cancel(); it.alpha = 1f }
        update()
        if (!ValueAnimator.areAnimatorsEnabled()) {
            views.forEach { it.alpha = 1f }
            return
        }
        bodies[root] = views
        views.forEach {
            it.animate().cancel()
            it.alpha = 0f
            it.animate().setDuration(BODY_DURATION_MS)
        }
        root.postOnAnimation {
            if (bodies[root] !== views || !root.isAttachedToWindow || root.visibility != View.VISIBLE) return@postOnAnimation
            views.forEach { view ->
                view.animate().alpha(1f).setDuration(BODY_DURATION_MS)
                    .setInterpolator(DecelerateInterpolator()).withEndAction {
                        if (bodies[root] === views) bodies.remove(root)
                    }.start()
            }
        }
    }

    /** Called before replacing/removing content; no outgoing view is retained to animate dismissal. */
    fun cancel(root: ViewGroup) {
        reveals.remove(root)
        bodies.remove(root)?.forEach { it.animate().cancel(); it.alpha = 1f }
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
            returns.put(parent, cover)?.let { previous ->
                cancelReturnFrame(previous)
                previous.animate().cancel()
                parent.removeView(previous)
            }
        }
    }

    /** The exact admitted entry plate replaces only its own underlying return cover. */
    fun retireEntryReturnCover(cover: View?, plate: WalletEntryWaitingPlate): Boolean {
        cover ?: return false
        val parent = cover.parent as? ViewGroup ?: return false
        if (returns[parent] !== cover || plate.parent !== parent || !plate.isAttachedToWindow ||
            plate.visibility != View.VISIBLE || plate.alpha != 1f ||
            parent.indexOfChild(plate) <= parent.indexOfChild(cover)) return false
        returns.remove(parent)
        cancelReturnFrame(cover)
        cover.animate().cancel()
        parent.removeView(cover)
        return true
    }

    fun revealFlutter(cover: View?) {
        cover ?: return
        val parent = cover.parent as? ViewGroup ?: return
        if (returns[parent] !== cover) return
        if (!ValueAnimator.areAnimatorsEnabled()) {
            cancelReturnFrame(cover)
            returns.remove(parent)
            parent.removeView(cover)
            return
        }
        cover.animate().cancel()
        cover.animate().setDuration(RETURN_DURATION_MS)
        // Terminal delivery/cleanup has already run. Start only the visual
        // reveal on a subsequent frame, without retaining the private surface.
        cancelReturnFrame(cover)
        val frame = Runnable {
            returnFrames.remove(cover)
            if (returns[parent] !== cover || cover.parent !== parent) return@Runnable
            if (!cover.isAttachedToWindow || cover.windowVisibility != View.VISIBLE) {
                returns.remove(parent)
                parent.removeView(cover)
                return@Runnable
            }
            cover.animate().alpha(0f).setDuration(RETURN_DURATION_MS)
                .setInterpolator(DecelerateInterpolator()).withEndAction {
                    if (returns[parent] === cover) returns.remove(parent)
                    parent.removeView(cover)
                }.start()
        }
        returnFrames[cover] = frame
        cover.postOnAnimation(frame)
    }
}

/** Covers contain only the public mark or fixed lock-failure guidance. */
internal fun nativeVizorPrivacyCover(context: Context): FrameLayout =
    object : FrameLayout(context), NativeAppearanceSurface {
        private val style = NativeVizorStyle(context)

        init {
            refreshNativeAppearance()
            isClickable = true
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        }

        override fun refreshNativeAppearance() {
            setBackgroundColor(style.ground)
            // The sole text role on this opaque surface is public failure guidance.
            // Leave the bundled mark and all cover/retirement authority untouched.
            for (index in 0 until childCount) {
                (getChildAt(index) as? NativeVizorText)?.setTextColor(style.heading)
            }
        }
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
            // The adaptive foreground places a 72dp brand tile in its 108dp viewport.
            val image = drawable ?: return
            val scale = w / (image.intrinsicWidth * (72f / 108f))
            imageMatrix = android.graphics.Matrix().apply {
                setScale(scale, scale)
                postTranslate((w - image.intrinsicWidth * scale) / 2, (h - image.intrinsicHeight * scale) / 2)
            }
        }
        override fun onDraw(canvas: android.graphics.Canvas) {
            val saved = canvas.save()
            // Keep the public tile identical in hardware and native View.draw captures.
            canvas.clipPath(tileClip)
            canvas.drawColor(context.getColor(R.color.vault_launcher_background))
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


private fun fitWholeWordTitle(text: CharSequence, paint: Paint, nominal: Float, width: Int, floor: Float): Float {
    val measuring = Paint(paint).apply { textSize = nominal }
    val longest = text.split(Regex("\\s+")).maxOfOrNull(measuring::measureText) ?: 0f
    return if (width > 0 && longest > width)
        maxOf(floor, nominal * (width - 1).coerceAtLeast(1) / longest)
    else nominal
}

private fun fitWholeWordTitle(text: CharSequence, paint: Paint, nominal: Float, width: Int, floor: Float,
                              trackingPx: Float): Float {
    if (width <= 0) return nominal
    val measuring = Paint(paint).apply { textSize = nominal }
    val words = text.split(Regex("\\s+"))
    fun longestAt(size: Float): Float {
        measuring.textSize = size
        measuring.letterSpacing = trackingPx / size
        return words.maxOfOrNull(measuring::measureText) ?: 0f
    }
    val available = (width - 1).coerceAtLeast(1).toFloat()
    if (longestAt(nominal) <= available) return nominal
    var low = floor.coerceAtMost(nominal)
    if (longestAt(low) > available) return low
    var high = nominal
    // Font hinting quantizes advances: a proportional estimate can still
    // exceed the line by a pixel. Fit against the final Paint measurements.
    repeat(18) {
        val middle = (low + high) / 2
        if (longestAt(middle) <= available) low = middle else high = middle
    }
    return low
}

/** Flutter scales the font, while its tracking remains in logical points. */
internal fun nativeLogicalTracking(context: Context, points: Float, textSizePx: Float): Float =
    points * context.resources.displayMetrics.density / textSizePx

/** Source BalancedText shaping for fixed public product copy, never private word/prefix views. */
private object NativePublicTextBalance {
    data class Shape(val text: String, val width: Int?)
    data class Metrics(val lines: Int, val widest: Float, val total: Float)
    fun shape(text: String, paint: android.text.TextPaint, width: Int, unit: Float,
              breaks: Int, hyphens: Int): Shape {
        fun measure(value: String, available: Int): Metrics {
            val layout = android.text.StaticLayout.Builder.obtain(value, 0, value.length, paint, maxOf(1, available))
                .setIncludePad(false).setBreakStrategy(breaks).setHyphenationFrequency(hyphens).build()
            val widths = (0 until layout.lineCount).map(layout::getLineWidth)
            return Metrics(layout.lineCount, widths.maxOrNull() ?: 0f, widths.sum())
        }
        if (width <= 0 || text.contains('\n') || measure(text, width).lines <= 1) return Shape(text, null)
        var bound = text
        for (name in listOf("Vizor Wallet", "Vizor Vault")) bound = bound.replace(name, name.replace(' ', '\u00a0'))
        bound = bound.replace(" · ", "\u00a0· ")
        val natural = measure(bound, width)
        if (natural.lines <= 1 || natural.lines > 4) return Shape(bound, null)
        val sentences = bound.split(Regex("(?<=[.!?…])\\s+")).filter(String::isNotEmpty)
        var best: String? = null
        var bestWidth = Float.POSITIVE_INFINITY
        fun deal(starts: List<Int>) {
            if (starts.size == natural.lines - 1) {
                val cuts = listOf(0) + starts + sentences.size
                val out = mutableListOf<String>(); var widest = 0f
                for (i in 0 until natural.lines) {
                    val line = sentences.subList(cuts[i], cuts[i + 1]).joinToString(" ")
                    val measured = measure(line, 1_000_000).widest
                    if (measured > width) return
                    widest = maxOf(widest, measured); out.add(line)
                }
                if (widest < bestWidth) { bestWidth = widest; best = out.joinToString("\n") }
                return
            }
            for (next in (starts.lastOrNull() ?: 0) + 1 until sentences.size) deal(starts + next)
        }
        if (sentences.size >= natural.lines) deal(emptyList())
        best?.let { return Shape(it, null) }
        // Android can keep the same line count by splitting a word. A
        // balanced box must still honor the design's whole-word boundary.
        val wordFloor = minOf(width.toFloat(),
            bound.split(Regex("\\s+")).maxOfOrNull { measure(it, 1_000_000).widest }?.let {
                kotlin.math.ceil(it / unit) * unit + unit
            } ?: 0f)
        var low = maxOf(wordFloor, natural.total / natural.lines - unit)
        var high = maxOf(low, minOf(width.toFloat(), kotlin.math.ceil(natural.widest / unit) * unit + unit))
        repeat(12) {
            if (high - low > unit) {
                val middle = (low + high) / 2
                if (measure(bound, kotlin.math.ceil(middle).toInt()).lines <= natural.lines) high = middle else low = middle
            }
        }
        return Shape(bound, (kotlin.math.ceil(high / unit) * unit).toInt())
    }
}

/** Public text only. The private word canvases and native EditText stay separate. */
internal class NativeVizorText(
    context: Context,
    private val sizeSp: Float,
    var lineBoxSp: Float,
    private val wholeWordFloorSp: Float? = null,
    private var trackingScalesWithText: Boolean = true,
) : TextView(context) {
    private var logicalTracking: Float? = null
    /** Typography metadata only; deliberately excludes text and callbacks. */
    fun emptyStyleCopy() = NativeVizorText(context, sizeSp, lineBoxSp, wholeWordFloorSp, trackingScalesWithText).also {
        logicalTracking?.let(it::setLogicalTracking)
    }
    fun setLogicalTracking(points: Float) {
        trackingScalesWithText = false
        logicalTracking = points
        letterSpacing = nativeLogicalTracking(context, points, textSize)
    }
    private var balancedPublicCopy: String? = null
    private var balancedLayout: android.text.StaticLayout? = null
    fun balancePublicCopy() { balancedPublicCopy = text.toString(); requestLayout() }
    fun balancedPublicLines(): List<String> {
        val layout = balancedLayout ?: return emptyList()
        check(balancedPublicCopy != null)
        return (0 until layout.lineCount).map { line ->
            layout.text.subSequence(layout.getLineStart(line), layout.getLineEnd(line)).toString().trim()
        }
    }
    init { setTextSize(TypedValue.COMPLEX_UNIT_SP, sizeSp); includeFontPadding = false }

    constructor(context: Context, role: VaultFoundationTokens.TypeRole, wholeWordFloorSp: Float? = null,
                trackingScalesWithText: Boolean = true) :
        this(context, role.sizeSp, role.lineHeightSp, wholeWordFloorSp, trackingScalesWithText) {
        typeface = role.typeface()
        if (trackingScalesWithText) letterSpacing = role.trackingSp / role.sizeSp
        else setLogicalTracking(role.trackingSp)
        if (role.tabular) fontFeatureSettings = "tnum"
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        fun sp(value: Float) = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, value, resources.displayMetrics)
        val trackingPx = logicalTracking?.let { it * resources.displayMetrics.density }
            ?: (letterSpacing * textSize)
        val leading = if (wholeWordFloorSp == null) sp(lineBoxSp) else {
            val nominal = sp(sizeSp)
            val width = MeasureSpec.getSize(widthMeasureSpec) - compoundPaddingLeft - compoundPaddingRight
            val fitted = if (MeasureSpec.getMode(widthMeasureSpec) == MeasureSpec.UNSPECIFIED)
                nominal else if (trackingScalesWithText) fitWholeWordTitle(text, paint, nominal, width, sp(wholeWordFloorSp))
                else fitWholeWordTitle(text, paint, nominal, width, sp(wholeWordFloorSp), trackingPx)
            if (kotlin.math.abs(textSize - fitted) > (if (trackingScalesWithText) 0.1f else 0.0001f)) {
                setTextSize(TypedValue.COMPLEX_UNIT_PX, fitted)
            }
            fitted * lineBoxSp / sizeSp
        }.let { kotlin.math.round(it).toInt().coerceAtLeast(1) }
        val trackingEm = trackingPx / textSize
        if (!trackingScalesWithText && kotlin.math.abs(letterSpacing - trackingEm) > 0.000001f) letterSpacing = trackingEm
        if (lineSpacingExtra != 0f || lineSpacingMultiplier != 1f) setLineSpacing(0f, 1f)
        val paragraph = text as? android.text.Spanned
        val span = paragraph?.getSpans(0, paragraph.length, android.text.style.LineHeightSpan.Standard::class.java)?.singleOrNull()
        if (text.isNotEmpty() && span?.height != leading) text = android.text.SpannableString(text.toString()).apply {
            setSpan(android.text.style.LineHeightSpan.Standard(leading), 0, length, android.text.Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        }
        super.onMeasure(widthMeasureSpec, heightMeasureSpec)
        val copy = balancedPublicCopy
        val available = measuredWidth - compoundPaddingLeft - compoundPaddingRight
        if (copy != null && available > 0) {
            val shape = NativePublicTextBalance.shape(copy, paint, available, resources.displayMetrics.density,
                breakStrategy, hyphenationFrequency)
            val laidOut = android.text.SpannableString(shape.text).apply {
                setSpan(android.text.style.LineHeightSpan.Standard(leading), 0, length, android.text.Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            }
            balancedLayout = android.text.StaticLayout.Builder.obtain(laidOut, 0, laidOut.length,
                android.text.TextPaint(paint), minOf(available, shape.width ?: available))
                .setIncludePad(false).setAlignment(android.text.Layout.Alignment.ALIGN_CENTER)
                .setBreakStrategy(breakStrategy).setHyphenationFrequency(hyphenationFrequency).build()
            val desired = checkNotNull(balancedLayout).height + compoundPaddingTop + compoundPaddingBottom
            setMeasuredDimension(measuredWidth, View.resolveSizeAndState(maxOf(suggestedMinimumHeight, desired), heightMeasureSpec, 0))
        }
    }
    override fun onDraw(canvas: Canvas) {
        val layout = balancedLayout
        if (balancedPublicCopy == null || layout == null) { super.onDraw(canvas); return }
        layout.paint.color = currentTextColor
        val saved = canvas.save()
        canvas.translate(compoundPaddingLeft + (width - compoundPaddingLeft - compoundPaddingRight - layout.width) / 2f,
            compoundPaddingTop.toFloat())
        layout.draw(canvas); canvas.restoreToCount(saved)
    }
}

/** Only the status-bar presentation is leased; security flags and owner order are untouched. */
internal fun nativeVizorWindowStyle(view: View, activity: Activity) {
    view.addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
        private var previous: Triple<Int, Boolean, Int>? = null
        override fun onViewAttachedToWindow(v: View) {
            val window = activity.window
            val controller = window.insetsController
            previous = Triple(window.statusBarColor, window.isStatusBarContrastEnforced, controller?.systemBarsAppearance ?: 0)
            window.statusBarColor = Color.TRANSPARENT
            window.isStatusBarContrastEnforced = false
            refreshNativeVizorWindowStyle(v, activity)
        }
        override fun onViewDetachedFromWindow(v: View) {
            previous?.let { (color, contrast, appearance) ->
                val window = activity.window
                window.statusBarColor = color
                window.isStatusBarContrastEnforced = contrast
                window.insetsController?.setSystemBarsAppearance(appearance, android.view.WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS)
            }
            previous = null
        }
    })
}

internal fun refreshNativeVizorWindowStyle(view: View, activity: Activity) {
    if (!view.isAttachedToWindow || !view.isShown) return
    val lightIcons = android.view.WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS
    activity.window.insetsController?.setSystemBarsAppearance(
        if (AppAppearance.isDark(view.context)) 0 else lightIcons,
        lightIcons,
    )
}

/** A 40 dp raised Back circle inside the existing 48 dp navigation target. */
internal fun nativeCredentialBack(view: android.widget.ImageButton) {
    val context = view.context
    val density = context.resources.displayMetrics.density
    val style = NativeVizorStyle(context)
    view.background = android.graphics.drawable.InsetDrawable(
        nativeRecoveryControl(style.base, style.heading, 20f * density, (2 * density).toInt()),
        (4 * density).toInt(),
    )
    val inset = (13 * density).toInt()
    view.setPadding(inset, inset, inset, inset)
    view.elevation = if (AppAppearance.isDark(context)) 0f else 2f * density
    view.stateListAnimator = null
}

internal fun nativeVizorPrimaryBackground(context: Context): android.graphics.drawable.StateListDrawable {
    val style = NativeVizorStyle(context)
    val density = context.resources.displayMetrics.density
    return android.graphics.drawable.StateListDrawable().apply {
        addState(intArrayOf(-android.R.attr.state_enabled), nativeRecoveryControl(style.raised, style.secondary, NativeUiRadii.PILL * density, (2 * density).toInt()))
        addState(intArrayOf(android.R.attr.state_enabled, android.R.attr.state_pressed), nativeRecoveryControl(style.primaryPressed, style.onPrimaryPressed, NativeUiRadii.PILL * density, (2 * density).toInt(), rippleAlpha = 0))
        addState(intArrayOf(), nativeRecoveryControl(style.control, style.onControl, NativeUiRadii.PILL * density, (2 * density).toInt()))
    }
}
internal fun nativeVizorPrimaryText(context: Context): ColorStateList {
    val style = NativeVizorStyle(context)
    return ColorStateList(
        arrayOf(
            intArrayOf(-android.R.attr.state_enabled),
            intArrayOf(android.R.attr.state_enabled, android.R.attr.state_pressed),
            intArrayOf(),
        ),
        intArrayOf(style.secondary, style.onPrimaryPressed, style.onControl),
    )
}

// Nikita Vault UI lib/core/theme/vizor_palette.dart SHA-256 c60cad1e63f6960617d24dd43d361ba5c2fff629dc7a5c1719110df43d51ae3e
// Nikita Vault UI lib/core/theme/tokens.dart SHA-256 10f411c320318a0052eb9b251b1e9ad595f004759ba98d00b07d570cf652fd1d
// Nikita Vault UI lib/core/theme/typography.dart SHA-256 fe75273a9567857f7bea9e7957b08e860b09ed3712aba5d71b6c5ebf66360cf2
// Nikita Vault UI lib/core/theme/motion.dart SHA-256 baef4eb900821db79dbf42b4a0b293c130e0ec2c7253975d7b3f19f32effb6af
/** Presentation roles shared by the native redesign screens. */
internal object VaultFoundationTokens {
    data class TypeRole(
        val sizeSp: Float,
        val lineHeightSp: Float,
        val weight: Int,
        val trackingSp: Float,
        val tabular: Boolean,
    ) {
        fun typeface(): Typeface = Typeface.create(Typeface.DEFAULT, weight, false)
    }

    object Light {
        val canvas = 0xFFF7F7F7.toInt()
        val surface = 0xFFFFFFFF.toInt()
        val surfaceSunken = 0xFFEBEBEB.toInt()
        val surfacePressed = 0xFFE1E1E1.toInt()
        val ink = 0xFF141818.toInt()
        val inkSecondary = 0xFF626767.toInt()
        val inkTertiary = 0xFF858686.toInt()
        val hairline = 0xFFE1E1E1.toInt()
        val darkCard = 0xFF2E3232.toInt()
        val onDarkCard = 0xFFFFFFFF.toInt()
        val primary = 0xFF2E3232.toInt()
        val primaryPressed = 0xFF862D4E.toInt()
        val onPrimary = 0xFFEBEBEB.toInt()
        val accent = 0xFFA83861.toInt()
        val accentSoft = 0xFFF6EBEF.toInt()
        val ok = 0xFF007F49.toInt()
        val okSoft = 0x263BD38B.toInt()
        val warn = 0xFFEDB54A.toInt()
        val warnInk = 0xFF845B15.toInt()
        val onWarn = 0xFF141818.toInt()
        val warnSoft = 0xFFFBF1D6.toInt()
        val danger = 0xFFAB40BF.toInt()
        val dangerSoft = 0xFFF6ECF9.toInt()
    }

    object Dark {
        val canvas = 0xFF1B1F1F.toInt()
        val surface = 0xFF232828.toInt()
        val surfaceSunken = 0xFF2D3232.toInt()
        val surfacePressed = 0xFF393E3E.toInt()
        val ink = 0xFFFFFFFF.toInt()
        val inkSecondary = 0xFFA3A4A4.toInt()
        val inkTertiary = 0xFF858686.toInt()
        val hairline = 0xFF2D3232.toInt()
        val darkCard = 0xFF393E3E.toInt()
        val onDarkCard = 0xFFF7F7F7.toInt()
        val primary = 0xFFF7F7F7.toInt()
        val primaryPressed = 0xFF862D4E.toInt()
        val onPrimary = 0xFF1B1F1F.toInt()
        val accent = 0xFFC4476F.toInt()
        val accentInk = 0xFFCF92A8.toInt()
        val accentSoft = 0xFF32111D.toInt()
        val ok = 0xFF3BD38B.toInt()
        val okSoft = 0x260DC87D.toInt()
        val warn = 0xFFF0BF5E.toInt()
        val warnInk = 0xFFEFC66E.toInt()
        val onWarn = 0xFF141818.toInt()
        val warnSoft = 0xFF3A2E12.toInt()
        val danger = 0xFFC06ECE.toInt()
        val dangerSoft = 0xFF2F133A.toInt()
    }

    val display = TypeRole(36f, 40f, 700, -0.5f, false)
    val title = TypeRole(30f, 36f, 700, -0.6f, false)
    val title2 = TypeRole(22f, 28f, 600, -0.35f, false)
    val headline = TypeRole(17f, 22f, 600, -0.41f, false)
    val body = TypeRole(17f, 24f, 400, -0.41f, false)
    val callout = TypeRole(16f, 22f, 400, -0.31f, false)
    val footnote = TypeRole(16f, 21f, 500, -0.31f, true)
    val caption = TypeRole(16f, 21f, 500, -0.31f, true)
    val word = TypeRole(17f, 22f, 500, -0.2f, false)
    val keypad = TypeRole(28f, 28f, 700, 0f, true)
    const val pressMillis = 120L
    const val quickMillis = 180L
    const val baseMillis = 260L
    const val entranceMillis = 420L
    const val staggerMillis = 45L
    const val settleMillis = 450L
    const val cardRadius = 24f
    const val raisedRadius = 24f
    const val rowRadius = 16f
    const val chipRadius = 10f
    const val outlineWidth = 3f
}
