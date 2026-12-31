package com.keplr.vizor.vault

import android.content.Context
import android.graphics.Color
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
    val control get() = Color.parseColor(if (dark) "#F7F7F7" else "#2E3232")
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
internal fun addNativeVizorCoverMark(cover: FrameLayout, offset: Int = 0) {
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
    }, FrameLayout.LayoutParams(size, size, Gravity.CENTER).apply { bottomMargin = offset })
}

internal object BiometricBrand

internal fun addBiometricBrand(cover: FrameLayout) {
    cover.tag = BiometricBrand
    val density = cover.resources.displayMetrics.density
    cover.addView(object : View(cover.context) {
        private val paint = android.graphics.Paint()
        override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
            if (w <= 0 || h <= 0) return
            val color = if (AppAppearance.isDark(context)) 0x33C4476F else 0x24A83861
            paint.shader = android.graphics.RadialGradient(w / 2f, 0f, minOf(w * .9f, h * .65f),
                color, color and 0xffffff, android.graphics.Shader.TileMode.CLAMP)
        }
        override fun onDraw(canvas: android.graphics.Canvas) = canvas.drawPaint(paint)
    }, FrameLayout.LayoutParams(-1, -1))
    addNativeVizorCoverMark(cover, (22 * density).toInt())
    cover.addView(android.widget.TextView(cover.context).apply {
        text = "Vizor Vault"
        textSize = 22f
        typeface = android.graphics.Typeface.create("sans-serif-medium", android.graphics.Typeface.NORMAL)
        setTextColor(NativeVizorStyle(context).control)
    }, FrameLayout.LayoutParams(-2, -2, Gravity.CENTER).apply { topMargin = (52 * density).toInt() })
}
