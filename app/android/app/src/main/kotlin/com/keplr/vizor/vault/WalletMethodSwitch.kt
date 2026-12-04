package com.keplr.vizor.vault

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Typeface
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.text.SpannableString
import android.text.Spanned
import android.text.style.LineHeightSpan
import android.util.TypedValue
import android.view.Gravity
import android.widget.Button

/** Existing named native action; the Material symbol is decorative. */
internal class WalletMethodSwitch(context: Context, label: String, val symbol: String) : Button(context), NativeAppearanceSurface {
    private val glyphPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = Typeface.createFromAsset(context.assets,
            "flutter_assets/assets/fonts/material-symbols/MaterialSymbolsRounded.ttf")
        setFontVariationSettings("'FILL' 1, 'wght' 400, 'GRAD' 0, 'opsz' 20")
        textSize = dp(16).toFloat()
    }
    init {
        text = SpannableString(label).apply {
            setSpan(LineHeightSpan.Standard(TypedValue.applyDimension(
                TypedValue.COMPLEX_UNIT_SP, 16f, resources.displayMetrics).toInt()),
                0, length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        }
        isAllCaps = false
        textSize = 14f
        typeface = VaultFoundationTokens.footnote.typeface()
        letterSpacing = nativeLogicalTracking(context, -0.06f, textSize)
        includeFontPadding = false
        gravity = Gravity.CENTER
        maxLines = Int.MAX_VALUE
        ellipsize = null
        minHeight = dp(44)
        minimumHeight = dp(44)
        minWidth = dp(96)
        minimumWidth = dp(96)
        // Add 4dp of invisible touch area above and below the 36dp visual row.
        setPadding(dp(32), dp(14), dp(16), dp(14))
        backgroundTintList = null
        stateListAnimator = null
        elevation = 0f
        refreshNativeAppearance()
        isSaveEnabled = false
        filterTouchesWhenObscured = true
    }
    override fun refreshNativeAppearance() {
        val dark = AppAppearance.isDark(context)
        val style = NativeVizorStyle(context)
        setTextColor(ColorStateList(
            arrayOf(intArrayOf(-android.R.attr.state_enabled), intArrayOf()),
            intArrayOf(Color.parseColor(if (dark) "#626767" else "#9A9A9A"),
                if (dark) style.body else style.control),
        ))
        background = ColorDrawable(Color.TRANSPARENT)
    }
    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val lines = layout ?: return
        val left = (0 until lines.lineCount).minOfOrNull { lines.getLineLeft(it) } ?: 0f
        glyphPaint.color = currentTextColor
        val x = totalPaddingLeft + left - dp(20)
        val baseline = height / 2f - (glyphPaint.fontMetrics.ascent + glyphPaint.fontMetrics.descent) / 2f
        canvas.drawText(symbol, x, baseline, glyphPaint)
    }
    private fun dp(n: Int) = (n * resources.displayMetrics.density + .5f).toInt()
}
