package com.keplr.vizor.vault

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
