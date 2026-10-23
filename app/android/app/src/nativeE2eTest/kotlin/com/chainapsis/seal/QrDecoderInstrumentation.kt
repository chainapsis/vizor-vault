package com.chainapsis.seal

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
                Fixture("t002-fail0-720x1280-v720", 720, 1280, 0),
                Fixture("t002-fail1-720x1280-v720", 720, 1280, 0),
                Fixture("t002-fail2-720x1280-v720", 720, 1280, 0),
                Fixture("ordinary-landscape-640x480-rotation90", 640, 480, 90),
            )
            val decoder = QrFrameDecoder()
            fixtures.forEach { fixture ->
                val bytes = targetContext.assets.open("qr-decoder/${fixture.name}.y.z").use { input ->
                    InflaterInputStream(input).use { it.readBytes() }
                }
                check(bytes.size == fixture.width * fixture.height) {
                    "Unexpected Y-plane size for ${fixture.name}"
                }
                val expected = targetContext.assets.open("qr-decoder/${fixture.name}.y.z.txt")
                    .bufferedReader(Charsets.UTF_8).use { it.readText() }
                val image = FixtureImageProxy(bytes, fixture.width, fixture.height, fixture.rotation)
                val decoded = try {
                    decoder.decode(image)
                } finally {
                    image.close()
                    bytes.fill(0)
                }
                check(decoded == expected) { "Exact decode mismatch for ${fixture.name}" }
                result.putString("fixture.${fixture.name}", "exact-match")
            }
            result.putString("decoder", "zxing-cpp Android 3.1.1 / libzxingcpp_android.so")
            result.putInt("fixtures", fixtures.size)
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
