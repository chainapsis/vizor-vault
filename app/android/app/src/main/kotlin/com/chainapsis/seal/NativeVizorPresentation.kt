package com.chainapsis.seal

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Color
import android.graphics.Typeface
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.animation.DecelerateInterpolator
import android.widget.FrameLayout
import android.widget.ImageView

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
    val title: Typeface by lazy(LazyThreadSafetyMode.NONE) {
        Typeface.createFromAsset(context.assets, "flutter_assets/assets/fonts/YoungSerif-Regular.ttf")
    }
    val mono: Typeface by lazy(LazyThreadSafetyMode.NONE) {
        Typeface.createFromAsset(context.assets, "flutter_assets/assets/fonts/GeistMono-Regular.ttf")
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
                Gravity.CENTER).apply { marginStart = dp(48); marginEnd = dp(48) })
        }
        addView(close, LayoutParams(dp(48), dp(48), Gravity.END or Gravity.TOP))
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
    val size = (192 * cover.resources.displayMetrics.density).toInt()
    cover.addView(ImageView(cover.context).apply {
        isSaveEnabled = false
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        setImageResource(R.drawable.vault_launcher_mark)
        scaleType = ImageView.ScaleType.FIT_CENTER
    }, FrameLayout.LayoutParams(size, size, Gravity.CENTER))
}
