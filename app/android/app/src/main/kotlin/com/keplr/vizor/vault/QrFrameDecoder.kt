package com.keplr.vizor.vault

import androidx.camera.core.ImageProxy
import zxingcpp.BarcodeReader

internal fun qrReaderOptions() =
    BarcodeReader.Options(
        formats = setOf(BarcodeReader.Format.QR_CODE),
        tryHarder = true,
        tryRotate = true,
        tryInvert = true,
        tryDownscale = true,
    )

internal class QrFrameDecoder(
    private val reader: BarcodeReader = BarcodeReader(qrReaderOptions()),
) {
    fun decode(image: ImageProxy): String? =
        reader.read(image)
            .firstOrNull { it.format == BarcodeReader.Format.QR_CODE }
            ?.text
}
