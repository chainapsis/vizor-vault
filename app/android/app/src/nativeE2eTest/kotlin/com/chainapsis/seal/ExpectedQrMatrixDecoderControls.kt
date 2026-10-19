package com.chainapsis.seal

import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.EncodeHintType
import com.google.zxing.NotFoundException
import com.google.zxing.RGBLuminanceSource
import com.google.zxing.ReaderException
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import com.google.zxing.qrcode.QRCodeWriter
import java.nio.file.Files
import java.nio.file.Path

/** Focused host-JVM controls for the excluded helper, using the bundled ZXing. */
internal object ExpectedQrMatrixDecoderControls {
    private data class Fixture(val expected: String, val size: Int, val modules: String)

    private fun fixture(path: Path): Fixture {
        val lines = Files.readAllLines(path).filter { it.isNotEmpty() && !it.startsWith("#") }
        check(lines.size == 3)
        return Fixture(lines[0], lines[1].toInt(), lines[2])
    }

    private fun rejected(name: String, action: () -> Unit) {
        val failure = try {
            action()
            null
        } catch (error: Exception) {
            error
        }
        check(failure is IllegalStateException || failure is ReaderException) {
            "$name did not fail closed with a validation/decoder error"
        }
    }

    // This is the previous detector path over the same mathematically pure
    // quiet4/scale4 raster, retained as a failing control rather than a fallback.
    private fun oldDetector(value: Fixture): String {
        val edge = (value.size + 8) * 4
        val pixels = IntArray(edge * edge) { -1 }
        repeat(value.size) { y -> repeat(value.size) { x ->
            if (value.modules[y * value.size + x] == '1') repeat(4) { dy -> repeat(4) { dx ->
                pixels[((y + 4) * 4 + dy) * edge + (x + 4) * 4 + dx] = -0x1000000
            } }
        } }
        return QRCodeReader().decode(BinaryBitmap(HybridBinarizer(
            RGBLuminanceSource(edge, edge, pixels),
        ))).text
    }

    @JvmStatic
    fun main(args: Array<String>) {
        check(args.size == 1)
        val root = Path.of(args[0])
        val native = fixture(root.resolve("native-response-matrix.txt"))
        val regenerated = fixture(root.resolve("regenerated-detector-refusal.txt"))
        var passed = 0
        check(ExpectedQrMatrixDecoder.decode(native.size, native.modules) == native.expected)
        passed++
        val refusal = runCatching { oldDetector(regenerated) }.exceptionOrNull()
        check(refusal is NotFoundException) { "The fixed detector-refusal control changed" }
        passed++
        check(ExpectedQrMatrixDecoder.decode(regenerated.size, regenerated.modules) == regenerated.expected)
        passed++
        for (size in listOf(0, 20, 178, Int.MAX_VALUE)) {
            rejected("matrix size") { ExpectedQrMatrixDecoder.decode(size, "") }
            passed++
        }
        rejected("module length") {
            ExpectedQrMatrixDecoder.decode(native.size, native.modules.dropLast(1))
        }
        passed++
        rejected("nonbinary module") {
            ExpectedQrMatrixDecoder.decode(native.size, "x" + native.modules.drop(1))
        }
        passed++
        rejected("blank matrix") { ExpectedQrMatrixDecoder.decode(21, "0".repeat(21 * 21)) }
        passed++
        val corrupt = native.modules.toCharArray()
        repeat(native.size) { y -> repeat(native.size) { x ->
            val finder = y < 8 && (x < 8 || x >= native.size - 8) ||
                y >= native.size - 8 && x < 8
            if (!finder) corrupt[y * native.size + x] = '0'
        } }
        rejected("corrupt payload") { ExpectedQrMatrixDecoder.decode(native.size, String(corrupt)) }
        passed++
        val foreign = QRCodeWriter().encode(
            "https://example.invalid", BarcodeFormat.QR_CODE, 0, 0,
            mapOf(EncodeHintType.MARGIN to 0),
        )
        val foreignBits = buildString {
            repeat(foreign.height) { y -> repeat(foreign.width) { x ->
                append(if (foreign[x, y]) '1' else '0')
            } }
        }
        rejected("non-UR QR") { ExpectedQrMatrixDecoder.decode(foreign.width, foreignBits) }
        passed++
        println("Expected native QR matrix controls: $passed passed")
    }
}
