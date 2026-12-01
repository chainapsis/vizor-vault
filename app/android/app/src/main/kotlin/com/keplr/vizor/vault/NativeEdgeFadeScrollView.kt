package com.keplr.vizor.vault

import android.content.Context
import android.widget.ScrollView

/** Plain single-child scrolling for native secret surfaces. */
internal class NativeEdgeFadeScrollView(
    context: Context,
) : ScrollView(context) {
    init {
        isVerticalScrollBarEnabled = false
        isHorizontalScrollBarEnabled = false
        isVerticalFadingEdgeEnabled = false
        isHorizontalFadingEdgeEnabled = false
    }
}
