package com.keplr.vizor.vault

import android.graphics.Bitmap
import android.graphics.Rect
import zxingcpp.BarcodeReader

/** Decodes the expected public native matrix, never a displayed screenshot. */
internal fun fixtureLowercaseUr(text: String): String =
    if (text.startsWith("UR:")) text.lowercase(java.util.Locale.ROOT) else text

internal object ExpectedQrMatrixDecoder {
    fun validate(size: Int, modules: String) {
        check(size in 21..177 && modules.length == size * size)
        check(modules.all { it == '0' || it == '1' })
        check('1' in modules)
    }

    fun requireUr(decoded: String): String {
        val fragment = fixtureLowercaseUr(decoded)
        check(fragment.startsWith("ur:"))
        return fragment
    }

    fun decode(size: Int, modules: String): String {
        validate(size, modules)
        val quiet = 4
        val scale = 4
        val edge = (size + quiet * 2) * scale
        val pixels = IntArray(edge * edge) { -1 }
        var bitmap: Bitmap? = null
        try {
            repeat(size) { y ->
                repeat(size) { x ->
                    if (modules[y * size + x] == '1') repeat(scale) { dy ->
                        repeat(scale) { dx ->
                            pixels[((y + quiet) * scale + dy) * edge + (x + quiet) * scale + dx] =
                                -0x1000000
                        }
                    }
                }
            }
            bitmap = Bitmap.createBitmap(pixels, edge, edge, Bitmap.Config.ARGB_8888)
            val options = qrReaderOptions().apply { isPure = true }
            val results = BarcodeReader(options).read(bitmap, Rect(0, 0, edge, edge), 0)
            check(results.size == 1)
            check(results.single().format == BarcodeReader.Format.QR_CODE)
            return requireUr(checkNotNull(results.single().text))
        } finally {
            bitmap?.recycle()
            pixels.fill(0)
        }
    }
}
