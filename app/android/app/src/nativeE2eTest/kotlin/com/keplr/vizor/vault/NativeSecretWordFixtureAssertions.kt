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

internal fun assertPublicNativeWordPage(cells: List<NativeSecretWordCell>, firstPosition: Int) {
    assertNativeWordPageLabels(cells, firstPosition)
    cells.forEach { cell ->
        val position = cell.createAccessibilityNodeInfo().contentDescription.toString()
            .removePrefix("Word ").toInt() - 1
        assertPublicNativeWordCell(cell, position)
    }
}

internal fun assertNativeWordPageLabels(cells: List<NativeSecretWordCell>, firstPosition: Int) {
    check(firstPosition in setOf(0, 12))
    check(cells.size == 12)
    val positions = cells.map { cell ->
        val label = cell.createAccessibilityNodeInfo().contentDescription.toString()
        check(label.startsWith("Word "))
        label.removePrefix("Word ").toInt() - 1
    }
    check(positions.toSet() == (firstPosition until firstPosition + 12).toSet())
}
