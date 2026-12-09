package com.keplr.vizor.vault

import android.graphics.Bitmap
import android.graphics.Rect
import zxingcpp.BarcodeReader

/** Normal detection of observed screenshot pixels, independent of expected native matrices. */
internal object ScreenshotQrDecoder {
    internal class Attempt(
        val text: String?,
        val failure: Throwable?,
        val operation: String,
    ) {
        fun valueOrThrow(): String {
            failure?.let { throw it }
            return checkNotNull(text)
        }
    }

    fun decode(pixels: IntArray, width: Int, height: Int): Attempt {
        var bitmap: Bitmap? = null
        var operation = "Bitmap.createBitmap"
        return try {
            bitmap = Bitmap.createBitmap(pixels, width, height, Bitmap.Config.ARGB_8888)
            operation = "BarcodeReader.read"
            val candidates = BarcodeReader(qrReaderOptions()).read(
                bitmap,
                Rect(0, 0, width, height),
                0,
            )
            operation = "single observed QR"
            check(candidates.size == 1) { "Exactly one observed QR required" }
            val result = candidates.single()
            check(result.format == BarcodeReader.Format.QR_CODE) { "Observed QR required" }
            operation = "observed QR geometry"
            val position = result.position
            listOf(position.topLeft, position.topRight, position.bottomRight, position.bottomLeft)
                .forEach { point ->
                    check(point.x in 0 until width && point.y in 0 until height) {
                        "QR geometry outside screenshot crop"
                    }
                }
            operation = "decoded text"
            Attempt(result.text?.let(CameraFramePolicy::lowercaseUr), null, operation)
        } catch (failure: Throwable) {
            Attempt(null, failure, operation)
        } finally {
            bitmap?.recycle()
        }
    }
}
