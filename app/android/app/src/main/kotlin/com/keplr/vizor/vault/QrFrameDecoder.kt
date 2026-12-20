package com.keplr.vizor.vault

import androidx.camera.core.ImageProxy
import zxingcpp.BarcodeReader

internal fun qrReaderOptions(thorough: Boolean = true) =
    BarcodeReader.Options(
        formats = setOf(BarcodeReader.Format.QR_CODE),
        tryHarder = thorough,
        tryRotate = thorough,
        tryInvert = thorough,
        tryDownscale = thorough,
    )

internal class QrFrameDecoder {
    private val fast = BarcodeReader(qrReaderOptions(thorough = false))
    private val thorough = BarcodeReader(qrReaderOptions())

    // CameraX owns the image until both passes return. Never skip the
    // recovery pass for a rotated, inverted or unusually dense symbol.
    fun decode(image: ImageProxy): String? = fast.qr(image) ?: thorough.qr(image)

    private fun BarcodeReader.qr(image: ImageProxy): String? =
        read(image).firstOrNull { it.format == BarcodeReader.Format.QR_CODE }?.text
}
