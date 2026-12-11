package com.keplr.vizor.vault

import android.app.Activity
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.Path
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.ImageView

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

internal fun refreshNativeAppearanceTree(view: View) {
    (view as? NativeAppearanceSurface)?.refreshNativeAppearance()
    if (view is ViewGroup) {
        for (index in 0 until view.childCount) refreshNativeAppearanceTree(view.getChildAt(index))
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
