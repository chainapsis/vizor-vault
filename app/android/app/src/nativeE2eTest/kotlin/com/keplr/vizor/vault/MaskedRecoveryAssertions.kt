package com.keplr.vizor.vault

import android.view.View
import android.view.ViewGroup
import android.widget.TextView

internal fun assertMaskedRecoveryGrid(root: View) {
    val cells = maskedRecoveryViews(root).filterIsInstance<NativeSecretWordCell>().toList()
    check(cells.size == 24) { "The covered recovery grid must retain all 24 cells" }
    val fraction = NativeSecretWordCell::class.java.getDeclaredField("revealFraction")
        .apply { isAccessible = true }
    val animator = NativeSecretWordCell::class.java.getDeclaredField("revealAnimator")
        .apply { isAccessible = true }
    check(cells.all { fraction.getFloat(it) == 0f && animator.get(it) == null }) {
        "Recovery cells must have no visible word prefix or pending reveal animation"
    }
    val publicWords = Regex("\\b(?:abandon|art)\\b", RegexOption.IGNORE_CASE)
    maskedRecoveryViews(root).forEach { view ->
        check(view !is TextView || !publicWords.containsMatchIn(view.text.toString())) {
            "A masked recovery view published word text"
        }
        check(!publicWords.containsMatchIn(view.contentDescription?.toString().orEmpty())) {
            "A masked recovery view published a word description"
        }
    }
    cells.forEachIndexed { position, cell ->
        val node = cell.createAccessibilityNodeInfo()
        check(node.text.isNullOrEmpty() && node.contentDescription == "Word ${position + 1}") {
            "A masked recovery cell must expose only its ordinal"
        }
        check(node.hintText == null && node.stateDescription == null &&
            node.tooltipText == null && node.error == null && node.paneTitle == null &&
            node.extras.isEmpty && node.availableExtraData.isEmpty())
        check(cell.accessibilityNodeProvider == null)
    }
}

private fun maskedRecoveryViews(root: View): Sequence<View> = sequence {
    yield(root)
    if (root is ViewGroup) repeat(root.childCount) { yieldAll(maskedRecoveryViews(root.getChildAt(it))) }
}
