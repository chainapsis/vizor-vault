package com.chainapsis.seal

import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.RGBLuminanceSource
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader

/** Decodes the expected public native matrix, never a displayed screenshot. */
internal object ExpectedQrMatrixDecoder {
    fun decode(size: Int, modules: String): String {
        check(size in 21..177 && modules.length == size * size)
        check(modules.all { it == '0' || it == '1' })
        val quiet = 4
        val scale = 4
        val edge = (size + quiet * 2) * scale
        val pixels = IntArray(edge * edge) { -1 }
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
            val source = RGBLuminanceSource(edge, edge, pixels)
            val reader = QRCodeReader()
            return try {
                // These modules already define an exact, unrotated pure raster.
                // Actual screenshot crops keep their separate detector path.
                val decoded = reader.decode(
                    BinaryBitmap(HybridBinarizer(source)),
                    mapOf(DecodeHintType.PURE_BARCODE to true),
                ).text
                check(decoded.startsWith("ur:"))
                decoded
            } finally {
                reader.reset()
            }
        } finally {
            pixels.fill(0)
        }
    }
}
