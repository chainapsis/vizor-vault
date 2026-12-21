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

// The QR carries the protobuf bytes themselves. Hex exists only across the
// native ASCII boundary. Never let a printed bridge string impersonate a frame.
internal fun cameraFrameBytes(payload: ByteArray): ByteArray? {
    if (payload.isEmpty()) return null
    if (payload[0].toInt() != 0x08) {
        if (payload.size >= 3 && payload[0].toInt().toChar().uppercaseChar() == 'V' &&
            payload[1].toInt().toChar().uppercaseChar() == 'Q' && payload[2].toInt().toChar() == ':'
        ) return null
        return payload.copyOf() // Plain address; Rust owns validation.
    }
    if (payload.size > (4096 - 3) / 2) return null
    val result = ByteArray(3 + payload.size * 2)
    result[0] = 'V'.code.toByte()
    result[1] = 'Q'.code.toByte()
    result[2] = ':'.code.toByte()
    val digits = "0123456789abcdef"
    payload.forEachIndexed { index, value ->
        val byte = value.toInt() and 0xff
        result[3 + index * 2] = digits[byte ushr 4].code.toByte()
        result[4 + index * 2] = digits[byte and 15].code.toByte()
    }
    return result
}
