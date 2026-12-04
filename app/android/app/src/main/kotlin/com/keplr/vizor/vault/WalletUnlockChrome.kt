package com.keplr.vizor.vault

import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.drawable.Drawable
import android.util.TypedValue
import android.view.View
import android.view.ViewGroup
import android.widget.*

/** Rebuild public layout only; no editor, listener, controller or secret image is retained. */
internal fun copyWalletUnlockChrome(source: View, dots: View? = null, count: Int = 0): View {
    val context = source.context
    val copy: View = when {
        source === dots -> WalletPublicDots(context, count)
        source is NativeWalletMetalMark -> source.publicCopy()
        source is WalletMethodSwitch -> WalletMethodSwitch(context, source.text.toString(), source.symbol)
        source is EditText -> TextView(context).apply {
            // Deliberately never read the editor's text, selection or hint.
            contentDescription = "Password"
        }
        source is NativeVizorText -> source.emptyStyleCopy()
        source is TextView -> TextView(context)
        source is ImageView -> ImageView(context).apply {
            setImageDrawable(publicDrawable(source.drawable)); scaleType = source.scaleType
            imageTintList = source.imageTintList
        }
        source is ProgressBar -> ProgressBar(context, null, android.R.attr.progressBarStyleSmall).apply {
            isIndeterminate = true; indeterminateTintList = source.indeterminateTintList
        }
        source is ScrollView -> PublicWalletScroll(context, source.scrollY).apply { isFillViewport = source.isFillViewport }
        source is LinearLayout -> LinearLayout(context).apply {
            orientation = source.orientation; gravity = source.gravity; weightSum = source.weightSum
            isBaselineAligned = source.isBaselineAligned
        }
        source is ViewGroup -> FrameLayout(context)
        else -> View(context)
    }
    if (source is TextView && copy is TextView) {
        if (source !is EditText && source !is WalletMethodSwitch) copy.text = source.text.toString()
        copy.setTextSize(TypedValue.COMPLEX_UNIT_PX, source.textSize)
        copy.typeface = source.typeface; copy.gravity = source.gravity
        copy.includeFontPadding = source.includeFontPadding
        copy.setTextColor(source.currentTextColor)
        copy.letterSpacing = source.letterSpacing; copy.fontFeatureSettings = source.fontFeatureSettings
        copy.maxLines = source.maxLines; copy.ellipsize = source.ellipsize
        copy.setLineSpacing(source.lineSpacingExtra, source.lineSpacingMultiplier)
    }
    if (source !is EditText) {
        copy.contentDescription = source.contentDescription?.toString()
        copy.stateDescription = source.stateDescription
    }
    copy.visibility = source.visibility
    copy.alpha = source.alpha
    copy.minimumWidth = source.minimumWidth; copy.minimumHeight = source.minimumHeight
    copy.setPadding(source.paddingLeft, source.paddingTop, source.paddingRight, source.paddingBottom)
    copy.background = publicDrawable(source.background)?.apply { state = source.drawableState }
    copy.elevation = source.elevation
    copy.isSaveEnabled = false; copy.isSaveFromParentEnabled = false
    copy.importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
    copy.importantForContentCapture = View.IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
    copy.isEnabled = false; copy.isClickable = false; copy.isLongClickable = false
    copy.isFocusable = false; copy.isFocusableInTouchMode = false
    copy.isAccessibilityHeading = source.isAccessibilityHeading
    copy.layoutDirection = source.layoutDirection
    copy.layoutParams = when (val p = source.layoutParams) {
        is LinearLayout.LayoutParams -> LinearLayout.LayoutParams(p)
        is FrameLayout.LayoutParams -> FrameLayout.LayoutParams(p)
        null -> ViewGroup.LayoutParams(-1, -2)
        else -> ViewGroup.LayoutParams(p)
    }
    if (source is ViewGroup && copy is ViewGroup) {
        for (i in 0 until source.childCount) copy.addView(copyWalletUnlockChrome(source.getChildAt(i), dots, count))
    }
    return copy
}

private fun publicDrawable(drawable: Drawable?): Drawable? = drawable?.constantState?.newDrawable()?.mutate()

private class PublicWalletScroll(context: Context, private val initialScroll: Int) : ScrollView(context) {
    private var positioned = false
    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        super.onLayout(changed, l, t, r, b)
        if (!positioned) { positioned = true; scrollTo(0, initialScroll) }
    }
}
private class WalletPublicDots(context: Context, private val count: Int) : View(context) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    override fun onDraw(canvas: Canvas) {
        val density = resources.displayMetrics.density
        val step = 32 * density
        val start = (width - step * 5) / 2f
        val style = NativeVizorStyle(context)
        repeat(6) { index ->
            paint.color = if (index < count) style.heading else if (AppAppearance.isDark(context))
                VaultFoundationTokens.Dark.surfacePressed else VaultFoundationTokens.Light.surfacePressed
            canvas.drawCircle(start + index * step, height / 2f, 7 * density, paint)
        }
    }
}

/** Reuse the same opaque, centered-mark cover shown for application privacy. */
internal fun walletUnlockPrivacyCover(context: Context): FrameLayout =
    nativeVizorPrivacyCover(context).apply {
        tag = "vault.wallet.unlock.privacy"
        isSaveEnabled = false; isSaveFromParentEnabled = false
        importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        importantForContentCapture = View.IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
        addNativeVizorCoverMark(this)
    }

/** Freeze the public entrance position without retaining its animation callback. */
internal fun heldWalletUnlockChrome(source: View, dots: View? = null, count: Int = 0): View =
    copyWalletUnlockChrome(source, dots, count).apply {
        alpha = 1f
        translationX = source.translationX
        translationY = source.translationY
    }
