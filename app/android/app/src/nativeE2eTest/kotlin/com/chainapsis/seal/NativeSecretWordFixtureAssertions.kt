package com.chainapsis.seal

/** Check the existing public fixture's native drawing source, not AX exports. */
internal fun assertPublicNativeWordCell(cell: NativeSecretWordCell, position: Int) {
    check(cell.context.packageName == "com.chainapsis.seal.e2e")
    check(position in 0 until 24)
    val read = NativeSecretWordCell::class.java.getDeclaredMethod("word")
    read.isAccessible = true
    // No phrase array, returned word, assertion value or attachment is retained.
    check(read.invoke(cell) == if (position == 23) "art" else "abandon") {
        "Native drawing source did not match the public fixture"
    }
}
