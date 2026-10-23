package com.chainapsis.seal

import androidx.camera.core.ImageProxy
import com.google.zxing.Binarizer
import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.MultiFormatReader
import com.google.zxing.NotFoundException
import com.google.zxing.Result
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.common.GlobalHistogramBinarizer
import com.google.zxing.common.HybridBinarizer

internal data class LuminanceFrame(
    val bytes: ByteArray,
    val width: Int,
    val height: Int,
)

internal object LuminanceFrames {
    fun denseY(image: ImageProxy): LuminanceFrame {
        val plane = image.planes.first()
        val buffer = plane.buffer.duplicate()
        val base = buffer.position()
        val width = image.width
        val height = image.height
        val dense = ByteArray(width * height)
        var target = 0
        for (y in 0 until height) {
            val row = base + y * plane.rowStride
            for (x in 0 until width) {
                dense[target++] = buffer.get(row + x * plane.pixelStride)
            }
        }
        return rotate(LuminanceFrame(dense, width, height), image.imageInfo.rotationDegrees)
    }

    fun rotate(frame: LuminanceFrame, degrees: Int): LuminanceFrame =
        when (degrees) {
            0 -> frame
            90 -> rotate90(frame)
            180 -> rotate180(frame)
            270 -> rotate270(frame)
            else -> throw IllegalArgumentException("Unsupported image rotation")
        }

    private fun rotate90(frame: LuminanceFrame): LuminanceFrame {
        val output = ByteArray(frame.bytes.size)
        val outputWidth = frame.height
        for (y in 0 until frame.height) {
            for (x in 0 until frame.width) {
                val outputX = frame.height - 1 - y
                val outputY = x
                output[outputY * outputWidth + outputX] = frame.bytes[y * frame.width + x]
            }
        }
        return LuminanceFrame(output, frame.height, frame.width)
    }

    private fun rotate180(frame: LuminanceFrame): LuminanceFrame =
        LuminanceFrame(frame.bytes.reversedArray(), frame.width, frame.height)

    private fun rotate270(frame: LuminanceFrame): LuminanceFrame {
        val output = ByteArray(frame.bytes.size)
        val outputWidth = frame.height
        for (y in 0 until frame.height) {
            for (x in 0 until frame.width) {
                val outputX = y
                val outputY = frame.width - 1 - x
                output[outputY * outputWidth + outputX] = frame.bytes[y * frame.width + x]
            }
        }
        return LuminanceFrame(output, frame.height, frame.width)
    }
}

internal class QrFrameDecoder(
    private val read: (Binarizer) -> Result,
    private val reset: () -> Unit,
) {
    constructor() : this(
        MultiFormatReader().apply {
            setHints(
                mapOf(
                    DecodeHintType.POSSIBLE_FORMATS to listOf(BarcodeFormat.QR_CODE),
                    DecodeHintType.CHARACTER_SET to "UTF-8",
                ),
            )
        },
    )

    private constructor(reader: MultiFormatReader) : this(
        { reader.decodeWithState(BinaryBitmap(it)) }, reader::reset,
    )

    fun decode(image: ImageProxy): String? = decode(LuminanceFrames.denseY(image))

    internal fun decode(frame: LuminanceFrame): String? {
        val source =
            PlanarYUVLuminanceSource(
                frame.bytes,
                frame.width,
                frame.height,
                0,
                0,
                frame.width,
                frame.height,
                false,
            )
        return try {
            val result = try {
                read(HybridBinarizer(source))
            } catch (_: NotFoundException) {
                reset()
                read(GlobalHistogramBinarizer(source))
            }
            result.text.takeIf { result.barcodeFormat == BarcodeFormat.QR_CODE }
        } catch (_: NotFoundException) {
            null
        } catch (_: com.google.zxing.ChecksumException) {
            null
        } catch (_: com.google.zxing.FormatException) {
            null
        } finally {
            reset()
        }
    }
}
