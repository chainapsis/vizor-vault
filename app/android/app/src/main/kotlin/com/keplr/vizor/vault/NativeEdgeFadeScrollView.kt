package com.keplr.vizor.vault

import android.content.Context
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Shader
import android.widget.ScrollView

/** Passive ground-color edges, without another view, snapshot or content buffer. */
internal class NativeEdgeFadeScrollView(context: Context, private val ground: Int) : ScrollView(context) {
    private val edgePaint = Paint()
    private var topHeight = 0f
    private var bottomHeight = 0f
    private var topGradient: Shader? = null
    private var bottomGradient: Shader? = null
    val showsTopFade: Boolean get() = canScrollVertically(-1)
    val showsBottomFade: Boolean get() = canScrollVertically(1)

    init {
        isVerticalScrollBarEnabled = false
        isHorizontalScrollBarEnabled = false
        isVerticalFadingEdgeEnabled = false
        isHorizontalFadingEdgeEnabled = false
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        topHeight = minOf(24 * resources.displayMetrics.density, h / 2f)
        bottomHeight = minOf(32 * resources.displayMetrics.density, h / 2f)
        val clear = ground and 0x00ffffff
        topGradient = if (topHeight > 0) LinearGradient(0f, 0f, 0f, topHeight, ground, clear, Shader.TileMode.CLAMP) else null
        bottomGradient = if (bottomHeight > 0) LinearGradient(0f, h - bottomHeight, 0f, h.toFloat(), clear, ground, Shader.TileMode.CLAMP) else null
    }

    override fun onScrollChanged(l: Int, t: Int, oldl: Int, oldt: Int) {
        super.onScrollChanged(l, t, oldl, oldt)
        invalidate()
    }

    override fun dispatchDraw(canvas: Canvas) {
        super.dispatchDraw(canvas)
        val saved = canvas.save()
        canvas.translate(scrollX.toFloat(), scrollY.toFloat())
        if (showsTopFade && topGradient != null) {
            edgePaint.shader = topGradient
            canvas.drawRect(0f, 0f, width.toFloat(), topHeight, edgePaint)
        }
        if (showsBottomFade && bottomGradient != null) {
            edgePaint.shader = bottomGradient
            canvas.drawRect(0f, height - bottomHeight, width.toFloat(), height.toFloat(), edgePaint)
        }
        canvas.restoreToCount(saved)
    }
}
