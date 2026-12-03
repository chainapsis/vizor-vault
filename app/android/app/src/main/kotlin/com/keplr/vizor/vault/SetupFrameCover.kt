package com.keplr.vizor.vault

import android.view.View
import android.view.ViewGroup

/** An opaque, non-snapshot cover owned only by the initial public Lock handoff. */
internal class SetupFrameCover(
    private val root: ViewGroup,
    concealSecretChild: () -> Boolean = { true },
) : AutoCloseable {
    private val cover = nativeVizorPrivacyCover(root.context)
    private val siblings = mutableListOf<Pair<View, Int>>()
    private var released = false

    val secretChildDetached: Boolean

    init {
        root.addView(cover, ViewGroup.LayoutParams(-1, -1))
        secretChildDetached = runCatching(concealSecretChild).getOrDefault(false)
        // Capture public accessibility only after the old child restores its
        // siblings. Failed concealment stays covered until exact terminal cleanup.
        repeat(root.childCount) { index ->
            val child = root.getChildAt(index)
            if (child !== cover) {
                siblings.add(child to child.importantForAccessibility)
                child.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            }
        }
    }

    fun acknowledge(): Boolean {
        if (released) return true
        if (!secretChildDetached) return false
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
