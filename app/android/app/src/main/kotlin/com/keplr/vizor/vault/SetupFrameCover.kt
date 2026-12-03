package com.keplr.vizor.vault

import android.view.View
import android.view.ViewGroup

/** An opaque, non-snapshot cover owned only by the initial public Lock handoff. */
internal class SetupFrameCover(private val root: ViewGroup) : AutoCloseable {
    private val cover = nativeVizorPrivacyCover(root.context)
    private val siblings = (0 until root.childCount).map { root.getChildAt(it) }.map {
        (it to it.importantForAccessibility).also { _ ->
            it.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        }
    }
    private var released = false

    init { root.addView(cover, ViewGroup.LayoutParams(-1, -1)) }

    fun acknowledge(): Boolean {
        if (released) return true
        if (cover.parent !== root || !cover.isAttachedToWindow) return false
        close()
        return true
    }

    override fun close() {
        if (released) return
        released = true
        root.removeView(cover)
        siblings.forEach { (view, previous) -> view.importantForAccessibility = previous }
    }
}
