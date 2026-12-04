package com.keplr.vizor.vault

import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Typeface
import android.graphics.Color
import android.graphics.drawable.StateListDrawable
import android.graphics.drawable.GradientDrawable
import android.util.TypedValue
import android.view.Gravity
import android.widget.Button

/** Existing named native action; the Material symbol is decorative. */
internal class WalletMethodSwitch(context: Context, label: String, val symbol: String) : Button(context), NativeAppearanceSurface {
    private val glyphPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = Typeface.createFromAsset(context.assets,
            "flutter_assets/assets/fonts/material-symbols/MaterialSymbolsRounded.ttf")
        setFontVariationSettings("'FILL' 1, 'wght' 400, 'GRAD' 0, 'opsz' 20")
        textSize = dp(20).toFloat()
    }
    init {
        text = label
        isAllCaps = false
        setTextColor(NativeVizorStyle(context).heading)
        textSize = 17f
        typeface = VaultFoundationTokens.headline.typeface()
        includeFontPadding = false
        gravity = Gravity.CENTER
        maxLines = Int.MAX_VALUE
        ellipsize = null
        minHeight = dp(54)
        minimumHeight = dp(54)
        minimumWidth = 0
        setPadding(dp(50), dp(12), dp(22), dp(12))
        setLineSpacing(dp(22).toFloat() * resources.configuration.fontScale - paint.fontSpacing, 1f)
        backgroundTintList = null
        refreshNativeAppearance()
        isSaveEnabled = false
        filterTouchesWhenObscured = true
    }
    override fun refreshNativeAppearance() {
        setTextColor(NativeVizorStyle(context).heading)
        background = StateListDrawable().apply {
            addState(intArrayOf(android.R.attr.state_pressed), GradientDrawable().apply {
                cornerRadius = dp(28).toFloat(); setColor(NativeVizorStyle(context).raised)
            })
            addState(intArrayOf(), android.graphics.drawable.ColorDrawable(Color.TRANSPARENT))
        }
    }
    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val lines = layout ?: return
        val left = (0 until lines.lineCount).minOfOrNull { lines.getLineLeft(it) } ?: 0f
        glyphPaint.color = currentTextColor
        val x = totalPaddingLeft + left - dp(28)
        val baseline = height / 2f - (glyphPaint.fontMetrics.ascent + glyphPaint.fontMetrics.descent) / 2f
        canvas.drawText(symbol, x, baseline, glyphPaint)
    }
    private fun dp(n: Int) = (n * resources.displayMetrics.density + .5f).toInt()
}
