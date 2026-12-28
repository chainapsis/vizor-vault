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

    private val cadence = LiveQrCadence()

    // A single capture always gets the full recovery pass. Only the serial
    // CameraX analyzer has another frame on which to retry a fast miss.
    fun decode(image: ImageProxy): ByteArray? = fast.qr(image) ?: thorough.qr(image)

    fun decodeLive(image: ImageProxy): ByteArray? =
        cadence.decode(fast.qr(image)) { thorough.qr(image) }

    private fun BarcodeReader.qr(image: ImageProxy): ByteArray? {
        val candidates = read(image)
        try {
            val result = candidates.firstOrNull { it.format == BarcodeReader.Format.QR_CODE }
            return result?.bytes?.let(::cameraFrameBytes)
        } finally {
            candidates.forEach { it.bytes?.fill(0) }
        }
    }
}

internal class LiveQrCadence {
    private var missed = false

    fun <T> decode(fast: T?, recover: () -> T?): T? {
        if (fast != null) {
            missed = false
            return fast
        }
        missed = !missed
        return if (missed) null else recover()
    }
}

// ZXing owns the decoded bytes and clears its storage on return. The camera
// owns this copy until Rust consumes it, with text classification in Rust.
internal fun cameraFrameBytes(payload: ByteArray): ByteArray? =
    payload.takeIf { it.isNotEmpty() }?.copyOf()
