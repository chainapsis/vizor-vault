package com.keplr.vizor.vault

/** Masking proof shared with the setup actor; never reads a recovery word. */
internal fun assertMaskedNativeWordGrid(cells: List<NativeSecretWordCell>) {
    check(cells.size == 24) { "The covered recovery grid must retain all 24 cells" }
    val fraction = NativeSecretWordCell::class.java.getDeclaredField("revealFraction")
        .apply { isAccessible = true }
    val animator = NativeSecretWordCell::class.java.getDeclaredField("revealAnimator")
        .apply { isAccessible = true }
    check(cells.all { fraction.getFloat(it) == 0f && animator.get(it) == null }) {
        "Recovery cells must have no visible word prefix or pending reveal animation"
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

/** Check the existing public fixture's native drawing source, not AX exports. */
internal fun assertPublicNativeWordCell(cell: NativeSecretWordCell, position: Int) {
    check(cell.context.packageName == "com.keplr.vizor.vault.e2e")
    check(position in 0 until 24)
    val read = NativeSecretWordCell::class.java.getDeclaredMethod("word")
    read.isAccessible = true
    // No phrase array, returned word, assertion value or attachment is retained.
    check(read.invoke(cell) == if (position == 23) "art" else "abandon") {
        "Native drawing source did not match the public fixture"
    }
}

internal fun assertPublicNativeWordGrid(cells: List<NativeSecretWordCell>) {
    assertNativeWordGridLabels(cells)
    cells.forEachIndexed { position, cell -> assertPublicNativeWordCell(cell, position) }
}

internal fun assertNativeWordGridLabels(cells: List<NativeSecretWordCell>) {
    check(cells.size == 24)
    cells.forEachIndexed { position, cell ->
        check(cell.createAccessibilityNodeInfo().contentDescription.toString() == "Word ${position + 1}")
    }
}
