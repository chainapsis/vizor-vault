package com.keplr.vizor.vault

import android.app.Activity
import android.app.Instrumentation
import android.graphics.ImageFormat
import android.graphics.Rect
import android.media.Image
import android.os.Bundle
import androidx.camera.core.ImageInfo
import androidx.camera.core.ImageProxy
import androidx.camera.core.impl.TagBundle
import androidx.camera.core.impl.utils.ExifData
import java.nio.ByteBuffer
import java.util.zip.InflaterInputStream

/** Focused arm64 regression for the production ImageProxy-to-JNI decoder boundary. */
class QrDecoderInstrumentation : Instrumentation() {
    override fun onCreate(arguments: Bundle?) {
        super.onCreate(arguments)
        start()
    }

    override fun onStart() {
        val result = Bundle()
        try {
            val fixtures = listOf(
                Fixture("portrait-720x1280-ur200-a", 720, 1280, 0),
                Fixture("portrait-720x1280-ur200-b", 720, 1280, 0),
                Fixture("portrait-720x1280-ur200-c", 720, 1280, 0),
                Fixture("ordinary-landscape-640x480-rotation90", 640, 480, 90),
            )
            val decoder = QrFrameDecoder()
            fixtures.forEach { fixture ->
                val bytes = context.assets.open("qr-decoder/${fixture.name}.y.z").use { input ->
                    InflaterInputStream(input).use { it.readBytes() }
                }
                check(bytes.size == fixture.width * fixture.height) {
                    "Unexpected Y-plane size for ${fixture.name}"
                }
                val expected = context.assets.open("qr-decoder/${fixture.name}.y.z.txt")
                    .bufferedReader(Charsets.UTF_8).use { it.readText() }
                val image = FixtureImageProxy(bytes, fixture.width, fixture.height, fixture.rotation)
                val decoded = try {
                    decoder.decode(image)?.decodeToString()
                } finally {
                    image.close()
                    bytes.fill(0)
                }
                check(decoded == expected) { "Exact decode mismatch for ${fixture.name}" }
                result.putString("fixture.${fixture.name}", "exact-match")
            }
            val matrixFixtures = listOf(
                matrixFixture("native-response-matrix"),
                matrixFixture("pure-barcode-response-matrix"),
            )
            matrixFixtures.forEach { fixture ->
                check(ExpectedQrMatrixDecoder.decode(fixture.size, fixture.modules) == fixture.expected) {
                    "Exact matrix decode mismatch for ${fixture.name}"
                }
                result.putString("matrix.${fixture.name}", "exact-match")
            }
            val corrupt = matrixFixtures.first().modules.toCharArray()
            repeat(matrixFixtures.first().size) { y ->
                repeat(matrixFixtures.first().size) { x ->
                    val finder = y < 8 && (x < 8 || x >= matrixFixtures.first().size - 8) ||
                        y >= matrixFixtures.first().size - 8 && x < 8
                    if (!finder) corrupt[y * matrixFixtures.first().size + x] = '0'
                }
            }
            val corruptFailure = runCatching {
                ExpectedQrMatrixDecoder.decode(matrixFixtures.first().size, String(corrupt))
            }.exceptionOrNull()
            check(corruptFailure != null) { "Corrupt matrix payload unexpectedly decoded" }
            result.putString("matrix.corrupt-payload", "rejected")
            result.putString("decoder", "zxing-cpp Android 3.1.1 / libzxingcpp_android.so")
            result.putInt("fixtures", fixtures.size)
            result.putInt("matrixFixtures", matrixFixtures.size)
            finish(Activity.RESULT_OK, result)
        } catch (failure: Throwable) {
            result.putString("failure", failure.javaClass.name)
            result.putString("message", failure.message ?: "")
            finish(Activity.RESULT_CANCELED, result)
        }
    }

    private data class Fixture(
        val name: String,
        val width: Int,
        val height: Int,
        val rotation: Int,
    )

    private data class MatrixFixture(
        val name: String,
        val expected: String,
        val size: Int,
        val modules: String,
    )

    private fun matrixFixture(name: String): MatrixFixture {
        val lines = context.assets.open("$name.txt").bufferedReader(Charsets.UTF_8).use { reader ->
            reader.readLines().filter { it.isNotEmpty() && !it.startsWith("#") }
        }
        check(lines.size == 3) { "Unexpected matrix fixture shape for $name" }
        return MatrixFixture(name, lines[0], lines[1].toInt(), lines[2])
    }
}

private class FixtureImageProxy(
    bytes: ByteArray,
    private val imageWidth: Int,
    private val imageHeight: Int,
    rotation: Int,
) : ImageProxy {
    private var bounds = Rect(0, 0, imageWidth, imageHeight)
    private var closed = false
    private val yBuffer = ByteBuffer.allocateDirect(bytes.size).apply {
        put(bytes)
        rewind()
    }
    private val plane = object : ImageProxy.PlaneProxy {
        override fun getRowStride() = imageWidth
        override fun getPixelStride() = 1
        override fun getBuffer(): ByteBuffer = yBuffer.duplicate()
    }
    private val info = object : ImageInfo {
        override fun getTagBundle(): TagBundle = TagBundle.emptyBundle()
        override fun getTimestamp() = 0L
        override fun getRotationDegrees() = rotation
        override fun populateExifData(builder: ExifData.Builder) = Unit
    }

    override fun close() {
        closed = true
    }

    override fun getCropRect(): Rect = Rect(bounds)

    override fun setCropRect(rect: Rect?) {
        check(!closed)
        bounds = rect?.let(::Rect) ?: Rect(0, 0, imageWidth, imageHeight)
    }

    override fun getFormat() = ImageFormat.YUV_420_888
    override fun getHeight() = imageHeight
    override fun getWidth() = imageWidth
    override fun getPlanes(): Array<ImageProxy.PlaneProxy> = arrayOf(plane)
    override fun getImageInfo(): ImageInfo = info
    override fun getImage(): Image? = null
}
