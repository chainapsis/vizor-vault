package com.keplr.vizor.vault

import android.app.Activity
import android.graphics.Color
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [30, 35])
class NativeEdgeFadeScrollViewTest {
    @Test fun edgesFollowActualOverflowAndHideAtEachBoundary() {
        val owner = Robolectric.buildActivity(Activity::class.java).setup()
        val scroll = NativeEdgeFadeScrollView(owner.get(), Color.parseColor("#F7F7F7"))
        val content = View(owner.get()).apply { minimumHeight = 1200 }
        scroll.addView(content, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1200))
        owner.get().setContentView(scroll)
        try {
            layout(scroll)
            assertEquals(1200, content.height)
            assertFalse(scroll.isVerticalScrollBarEnabled)
            assertFalse(scroll.isHorizontalScrollBarEnabled)
            assertFalse(scroll.isVerticalFadingEdgeEnabled)
            assertFalse(scroll.showsTopFade)
            assertTrue(scroll.showsBottomFade)
            scroll.scrollTo(0, 400)
            assertTrue(scroll.showsTopFade)
            assertTrue(scroll.showsBottomFade)
            scroll.scrollTo(0, Int.MAX_VALUE)
            assertTrue(scroll.showsTopFade)
            assertFalse(scroll.showsBottomFade)
            content.minimumHeight = 200
            content.layoutParams = FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 200)
            layout(scroll)
            assertFalse(scroll.showsTopFade)
            assertFalse(scroll.showsBottomFade)
            assertEquals(1, scroll.childCount) // No overlay hit target, AX node or content copy.
            assertSame(content, scroll.getChildAt(0))
        } finally { owner.pause().stop().destroy() }
    }

    @Test fun darkNonOverflowContentDoesNotAcquireAnOverlayOrScrollRange() {
        val owner = Robolectric.buildActivity(Activity::class.java).setup()
        val scroll = NativeEdgeFadeScrollView(owner.get(), Color.parseColor("#1B1F1F"))
        val content = View(owner.get()).apply { minimumHeight = 200 }
        scroll.addView(content, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 200))
        owner.get().setContentView(scroll)
        try {
            layout(scroll)
            assertFalse(scroll.showsTopFade)
            assertFalse(scroll.showsBottomFade)
            assertEquals(1, scroll.childCount)
        } finally { owner.pause().stop().destroy() }
    }

    private fun layout(view: View) {
        view.measure(View.MeasureSpec.makeMeasureSpec(320, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(300, View.MeasureSpec.EXACTLY))
        view.layout(0, 0, 320, 300)
    }
}
