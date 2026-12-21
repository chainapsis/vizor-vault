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

internal data class QrDecodedFrame(
    val rawBytes: ByteArray,
    val text: String?,
) {
    /**
     * Returns raw Mode B binary `QRFrame` bytes losslessly when the decoded QR
     * carries the canonical protobuf v1 header (`0x08 0x01 0x10`), otherwise
     * returns UTF-8 text bytes (e.g. legacy UR or Zcash address QR).
     */
    fun payloadBytes(): ByteArray =
        if (isBinaryQrFramePrefix(rawBytes)) rawBytes.copyOf()
        else text?.encodeToByteArray() ?: rawBytes.copyOf()

    override fun equals(other: Any?): Boolean =
        this === other || (other is QrDecodedFrame && rawBytes.contentEquals(other.rawBytes) && text == other.text)

    override fun hashCode(): Int = 31 * rawBytes.contentHashCode() + (text?.hashCode() ?: 0)
}

internal fun isBinaryQrFramePrefix(bytes: ByteArray): Boolean =
    bytes.size >= 4 && bytes[0] == 0x08.toByte() && bytes[1] == 0x01.toByte() && bytes[2] == 0x10.toByte()

internal class QrFrameDecoder {
    private val fast = BarcodeReader(qrReaderOptions(thorough = false))
    private val thorough = BarcodeReader(qrReaderOptions())

    private val cadence = LiveQrCadence()

    // A single capture always gets the full recovery pass. Only the serial
    // CameraX analyzer has another frame on which to retry a fast miss.
    fun decode(image: ImageProxy): String? = fast.qr(image) ?: thorough.qr(image)

    fun decodeLive(image: ImageProxy): String? =
        cadence.decode(fast.qr(image)) { thorough.qr(image) }

    fun decodeFrame(image: ImageProxy): QrDecodedFrame? =
        fast.qrFrame(image) ?: thorough.qrFrame(image)

    fun decodeLiveFrame(image: ImageProxy): QrDecodedFrame? =
        cadence.decode(fast.qrFrame(image)) { thorough.qrFrame(image) }

    private fun BarcodeReader.qr(image: ImageProxy): String? =
        read(image).firstOrNull { it.format == BarcodeReader.Format.QR_CODE }?.text

    private fun BarcodeReader.qrFrame(image: ImageProxy): QrDecodedFrame? {
        val hit = read(image).firstOrNull { it.format == BarcodeReader.Format.QR_CODE } ?: return null
        val bytes = hit.bytes ?: hit.text?.encodeToByteArray() ?: return null
        return QrDecodedFrame(rawBytes = bytes, text = hit.text)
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
