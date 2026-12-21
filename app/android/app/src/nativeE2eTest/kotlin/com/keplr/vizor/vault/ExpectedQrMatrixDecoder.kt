package com.keplr.vizor.vault

import android.graphics.Bitmap
import android.graphics.Rect
import zxingcpp.BarcodeReader

/** Mirrors the scanner's binary bridge for synthetic screenshot and matrix fixtures. */
internal fun decodedFixture(bytes: ByteArray): ByteArray? {
    return try { cameraFrameBytes(bytes) } finally { bytes.fill(0) }
}

internal fun matrixFixtureFrame(line: String): ByteArray {
    check(line.startsWith('[') && line.endsWith(']'))
    val fields = line.substring(1, line.length - 1).split(',')
    check(fields.size in 1..1568)
    return ByteArray(fields.size) { index ->
        fields[index].trim().toInt().also { check(it in 0..255) }.toByte()
    }
}

/** Decodes the expected public native matrix, never a displayed screenshot. */
internal object ExpectedQrMatrixDecoder {
    fun validate(size: Int, modules: String) {
        check(size in 21..177 && modules.length == size * size)
        check(modules.all { it == '0' || it == '1' })
        check('1' in modules)
    }

    fun requireFrame(fragment: ByteArray): ByteArray {
        check(fragment.size in 4..1568 && fragment.take(4) == listOf<Byte>(8, 1, 16, 5))
        return fragment
    }

    fun decode(size: Int, modules: String): ByteArray {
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
            return requireFrame(checkNotNull(results.single().bytes?.let(::decodedFixture)))
        } finally {
            bitmap?.recycle()
            pixels.fill(0)
        }
    }
}
