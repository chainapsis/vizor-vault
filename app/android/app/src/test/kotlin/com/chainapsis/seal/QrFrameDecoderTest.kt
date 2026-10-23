package com.chainapsis.seal

import com.google.zxing.BarcodeFormat
import com.google.zxing.Binarizer
import com.google.zxing.BinaryBitmap
import com.google.zxing.ChecksumException
import com.google.zxing.DecodeHintType
import com.google.zxing.EncodeHintType
import com.google.zxing.FormatException
import com.google.zxing.MultiFormatReader
import com.google.zxing.MultiFormatWriter
import com.google.zxing.NotFoundException
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.Result
import com.google.zxing.common.BitMatrix
import com.google.zxing.common.GlobalHistogramBinarizer
import com.google.zxing.common.HybridBinarizer
import java.util.zip.InflaterInputStream
import org.junit.Assert.*
import org.junit.Test

class QrFrameDecoderTest {
    private val files = (0..2).map { "t002-fail$it-720x1280-v720.y.z" }
    private fun resource(name: String) = checkNotNull(javaClass.getResourceAsStream("/qr-binarizer/$name"))
    private fun recorded(name: String): LuminanceFrame {
        val bytes = InflaterInputStream(resource(name)).use { it.readBytes() }
        assertEquals(720 * 1280, bytes.size)
        return LuminanceFrame(bytes, 720, 1280)
    }
    private fun source(frame: LuminanceFrame) = PlanarYUVLuminanceSource(
        frame.bytes, frame.width, frame.height, 0, 0, frame.width, frame.height, false,
    )
    private fun qrReader() = MultiFormatReader().apply {
        setHints(mapOf(DecodeHintType.POSSIBLE_FORMATS to listOf(BarcodeFormat.QR_CODE), DecodeHintType.CHARACTER_SET to "UTF-8"))
    }
    private fun frame(matrix: BitMatrix) = LuminanceFrame(
        ByteArray(matrix.width * matrix.height) { i -> if (matrix[i % matrix.width, i / matrix.width]) 0 else 255.toByte() },
        matrix.width, matrix.height,
    )
    private val ordinaryText = "Synthetic Vault QR · 한글"
    private fun ordinary() = frame(MultiFormatWriter().encode(
        ordinaryText, BarcodeFormat.QR_CODE, 256, 256, mapOf(EncodeHintType.CHARACTER_SET to "UTF-8"),
    ))
    private fun blank() = LuminanceFrame(ByteArray(256 * 256) { 255.toByte() }, 256, 256)
    private fun result(format: BarcodeFormat = BarcodeFormat.QR_CODE) = Result("synthetic", null, null, format)

    @Test fun `three synthetic phone frames fail hybrid and recover their exact public QR with production decoder`() {
        val decoder = QrFrameDecoder()
        for (name in files) {
            val image = recorded(name)
            val expected = resource("$name.txt").bufferedReader().use { it.readText() }
            assertTrue(expected.startsWith("ur:bytes/"))
            val baseline = qrReader()
            try {
                assertThrows(NotFoundException::class.java) { baseline.decodeWithState(BinaryBitmap(HybridBinarizer(source(image)))) }
            } finally { baseline.reset() }
            assertEquals(expected, decoder.decode(image))
        }
    }

    @Test fun `ordinary QR succeeds through hybrid with original UTF-8 QR-only configuration`() {
        val image = ordinary()
        val baseline = qrReader()
        try { assertEquals(ordinaryText, baseline.decodeWithState(BinaryBitmap(HybridBinarizer(source(image)))).text) }
        finally { baseline.reset() }
        assertEquals(ordinaryText, QrFrameDecoder().decode(image))
    }

    @Test fun `blank and non QR barcodes stay absent and reader can be reused across failures and successes`() {
        val decoder = QrFrameDecoder()
        val barcode = frame(MultiFormatWriter().encode("123456789012", BarcodeFormat.CODE_128, 400, 180))
        assertNull(decoder.decode(barcode))
        repeat(2) {
            assertNull(decoder.decode(blank()))
            assertEquals(ordinaryText, decoder.decode(ordinary()))
            for (name in files) {
                assertEquals(resource("$name.txt").bufferedReader().use { it.readText() }, decoder.decode(recorded(name)))
                assertNull(decoder.decode(blank()))
            }
            assertEquals(ordinaryText, decoder.decode(ordinary()))
        }
    }

    @Test fun `not found triggers one reset and one global retry over identical luminance source`() {
        val attempts = mutableListOf<Binarizer>()
        val events = mutableListOf<String>()
        val decoder = QrFrameDecoder({ binarizer ->
            attempts += binarizer
            events += binarizer.javaClass.simpleName
            if (attempts.size == 1) throw NotFoundException.getNotFoundInstance()
            result()
        }, { events += "reset" })
        assertEquals("synthetic", decoder.decode(blank()))
        assertEquals(listOf("HybridBinarizer", "reset", "GlobalHistogramBinarizer", "reset"), events)
        assertSame(attempts[0].luminanceSource, attempts[1].luminanceSource)
    }

    @Test fun `first attempt success or non QR result has no retry and one final reset`() {
        for (format in listOf(BarcodeFormat.QR_CODE, BarcodeFormat.CODE_128)) {
            var reads = 0; var resets = 0
            val decoder = QrFrameDecoder({ assertEquals(HybridBinarizer::class.java, it.javaClass); reads++; result(format) }, { resets++ })
            assertEquals(if (format == BarcodeFormat.QR_CODE) "synthetic" else null, decoder.decode(blank()))
            assertEquals(1, reads); assertEquals(1, resets)
        }
    }

    @Test fun `two not found attempts stop with null and reset after each attempt`() {
        var reads = 0; var resets = 0
        val decoder = QrFrameDecoder({ reads++; throw NotFoundException.getNotFoundInstance() }, { resets++ })
        assertNull(decoder.decode(blank())); assertEquals(2, reads); assertEquals(2, resets)
    }

    @Test fun `checksum and format errors never trigger a fallback from hybrid`() {
        for (failure in listOf(ChecksumException.getChecksumInstance(), FormatException.getFormatInstance())) {
            var reads = 0; var resets = 0
            val decoder = QrFrameDecoder({ reads++; throw failure }, { resets++ })
            assertNull(decoder.decode(blank())); assertEquals(1, reads); assertEquals(1, resets)
        }
    }

    @Test fun `checksum and format errors from fallback still end with reset and null`() {
        for (failure in listOf(ChecksumException.getChecksumInstance(), FormatException.getFormatInstance())) {
            var reads = 0; var resets = 0
            val decoder = QrFrameDecoder({
                if (++reads == 1) throw NotFoundException.getNotFoundInstance()
                throw failure
            }, { resets++ })
            assertNull(decoder.decode(blank())); assertEquals(2, reads); assertEquals(2, resets)
        }
    }

    @Test fun `arbitrary error is reset and propagated without global retry`() {
        var reads = 0; var resets = 0
        val decoder = QrFrameDecoder({ reads++; error("synthetic failure") }, { resets++ })
        assertThrows(IllegalStateException::class.java) { decoder.decode(blank()) }
        assertEquals(1, reads); assertEquals(1, resets)
    }
}
