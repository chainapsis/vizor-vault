package com.chainapsis.seal

import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.MultiFormatReader
import com.google.zxing.RGBLuminanceSource
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeWriter
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CameraFramePolicyTest {
    @Test
    fun `handle must be exact lowercase hex`() {
        assertTrue(CameraFramePolicy.isValidHandle("0a".repeat(32)))
        assertFalse(CameraFramePolicy.isValidHandle("0A".repeat(32)))
        assertFalse(CameraFramePolicy.isValidHandle("0a".repeat(31)))
        assertFalse(CameraFramePolicy.isValidHandle("z".repeat(64)))
    }

    @Test
    fun `fragment policy distinguishes resource limits from malformed input`() {
        assertNull(CameraFramePolicy.fragmentError("ur:bytes/abcd"))
        assertNull(CameraFramePolicy.fragmentError("a".repeat(4096)))
        assertEquals("camera_invalid_fragment", CameraFramePolicy.fragmentError(""))
        assertEquals(
            "camera_resource_limit",
            CameraFramePolicy.fragmentError("a".repeat(4097)),
        )
        assertEquals("camera_invalid_fragment", CameraFramePolicy.fragmentError("ur:bytes/한"))
        assertEquals("camera_invalid_frame", CameraFramePolicy.channelError(""))
        assertEquals("camera_invalid_frame", CameraFramePolicy.channelError("ur:bytes/한"))
        assertEquals("camera_resource_limit", CameraFramePolicy.channelError("a".repeat(4097)))
    }

    @Test
    fun `shared spend sends exact bounded raw ur`() {
        val handle = "0a".repeat(32)
        val fragment = "ur:bytes/1-2/lpadamcscy"

        assertArrayEquals(
            fragment.encodeToByteArray(),
            CameraFramePolicy.nativePayload(CameraPurpose.SHARED_SPEND, handle, fragment),
        )
        assertNull(CameraFramePolicy.nativePayload(CameraPurpose.SHARED_SPEND, handle.uppercase(), fragment))
        assertNull(CameraFramePolicy.nativePayload(CameraPurpose.SHARED_SPEND, handle, "ur:bytes/한"))
        assertArrayEquals(
            "a".repeat(4096).encodeToByteArray(),
            CameraFramePolicy.nativePayload(CameraPurpose.SHARED_SPEND, handle, "a".repeat(4096)),
        )
        assertNull(CameraFramePolicy.nativePayload(CameraPurpose.SHARED_SPEND, handle, "a".repeat(4097)))
    }

    @Test
    fun `luminance rotation keeps exact pixel order`() {
        val source = LuminanceFrame(byteArrayOf(1, 2, 3, 4, 5, 6), 3, 2)

        assertArrayEquals(
            byteArrayOf(4, 1, 5, 2, 6, 3),
            LuminanceFrames.rotate(source, 90).bytes,
        )
        assertArrayEquals(
            byteArrayOf(6, 5, 4, 3, 2, 1),
            LuminanceFrames.rotate(source, 180).bytes,
        )
        assertArrayEquals(
            byteArrayOf(3, 6, 2, 5, 1, 4),
            LuminanceFrames.rotate(source, 270).bytes,
        )
    }

    @Test
    fun `pinned zxing core round trips a qr fragment locally`() {
        val fragment = "ur:bytes/1-2/lpadamcscy"
        val matrix = QRCodeWriter().encode(fragment, BarcodeFormat.QR_CODE, 320, 320)
        val pixels =
            IntArray(matrix.width * matrix.height) { index ->
                val x = index % matrix.width
                val y = index / matrix.width
                if (matrix[x, y]) 0xff000000.toInt() else 0xffffffff.toInt()
            }
        val bitmap =
            BinaryBitmap(
                HybridBinarizer(RGBLuminanceSource(matrix.width, matrix.height, pixels)),
            )
        val result =
            MultiFormatReader().decode(
                bitmap,
                mapOf(DecodeHintType.POSSIBLE_FORMATS to listOf(BarcodeFormat.QR_CODE)),
            )

        assertEquals(BarcodeFormat.QR_CODE, result.barcodeFormat)
        assertEquals(fragment, result.text)
    }
}
