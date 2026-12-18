package com.keplr.vizor.vault

import android.os.SystemClock
import android.content.Context
import android.graphics.Bitmap
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.nio.ByteBuffer

/** Test-APK-only driver for the existing public round corpus and real JNI owner.
 * It supplies no storage, authentication, key or policy substitute. */
internal class NativeRoundFixture private constructor(
    val review: ByteArray,
    val binding: ByteArray,
    val requestRetire: ByteArray,
    val terminal: ByteArray,
) : AutoCloseable {
    fun approve(): ByteArray {
        val packet = NativeBridge.roundApproveObserved(review, binding, terminal, SystemClock.elapsedRealtime())
        return try {
            check(packet.size == 36 && ByteBuffer.wrap(packet).int == 0)
            packet.copyOfRange(4, 36)
        } finally { packet.fill(0) }
    }

    override fun close() {
        try { check(NativeBridge.roundTerminalCancel(terminal) == 0) }
        finally { review.fill(0); binding.fill(0); requestRetire.fill(0); terminal.fill(0) }
    }

    companion object {
        const val CASE = "base-ordinary-ironwood"
        const val BASE = "signing-round-v1/$CASE/rounds/000"

        fun open(context: Context): NativeRoundFixture {
            val begun = NativeBridge.roundScanBegin()
            val scan = try {
                check(begun.size == 48 && ByteBuffer.wrap(begun).int == 0)
                begun.copyOfRange(4, 36)
            } finally { begun.fill(0) }
            var transferred = false
            try {
                val frames = context.assets.open("$BASE-request-frames.json").use {
                    JSONObject(it.readBytes().toString(Charsets.UTF_8)).getJSONArray("frames")
                }
                for (index in 0 until frames.length()) {
                    val fragment = frames.getString(index).encodeToByteArray()
                    val packet = try { NativeBridge.roundScanFrame(scan, fragment) }
                        finally { fragment.fill(0) }
                    try {
                        val complete = index == frames.length() - 1
                        check(packet.size == 48 && ByteBuffer.wrap(packet).int == if (complete) 0 else 4) {
                            "Round frame $index status/length differs from the JNI progress contract"
                        }
                        check(ByteBuffer.wrap(packet).getInt(44) == if (complete) 3 else 1)
                    } finally { packet.fill(0) }
                }
                val stopped = NativeBridge.roundCameraStopped(scan)
                val hidden = try {
                    check(stopped.size == 36 && ByteBuffer.wrap(stopped).int == 0)
                    stopped.copyOfRange(4, 36)
                } finally { stopped.fill(0) }
                val acknowledged = try { NativeBridge.roundAcknowledgeHidden(hidden) }
                    finally { hidden.fill(0) }
                try {
                    check(acknowledged.size == 168 && ByteBuffer.wrap(acknowledged).int == 0)
                    check(ByteBuffer.wrap(acknowledged).getInt(4) == 1)
                    val review = acknowledged.copyOfRange(8, 40)
                    val retire = acknowledged.copyOfRange(40, 72)
                    val terminal = acknowledged.copyOfRange(72, 104)
                    val packet = NativeBridge.vaultRoundReview(review)
                    try {
                        check(packet.size in 69..(68 + ResponseLimits.maximumReviewBytes) && ByteBuffer.wrap(packet).int == 0)
                        check(packet.copyOfRange(4, 36).contentEquals(review))
                        val binding = packet.copyOfRange(36, 68)
                        val facts = JSONObject(packet.copyOfRange(68, packet.size).toString(Charsets.UTF_8))
                        check(facts.getString("profile") == "signing_round_v1")
                        check(facts.getString("review_binding") == binding.joinToString("") { "%02x".format(it) })
                        transferred = true
                        return NativeRoundFixture(review, binding, retire, terminal)
                    } catch (failure: Throwable) {
                        NativeBridge.roundTerminalCancel(terminal)
                        review.fill(0); retire.fill(0); terminal.fill(0)
                        throw failure
                    } finally { packet.fill(0) }
                } finally { acknowledged.fill(0) }
            } finally {
                if (!transferred) NativeBridge.roundCancelIntake(scan)
                scan.fill(0)
            }
        }

        fun captureFrames(response: ByteArray, directory: File): JSONObject {
            check(response.size == 64)
            val display = response.copyOfRange(0, 32)
            val acknowledgement = response.copyOfRange(32, 64)
            try {
                val metadata = NativeBridge.roundRedisplay(display, acknowledgement, SystemClock.elapsedRealtime())
                val count = try {
                    check(metadata.size in 5..(4 + ResponseLimits.maximumMetadataBytes) && ByteBuffer.wrap(metadata).int == 0)
                    JSONObject(metadata.copyOfRange(4, metadata.size).toString(Charsets.UTF_8))
                        .getInt("frameCount").also { check(it in 1..ResponseLimits.maximumFrames) }
                } finally { metadata.fill(0) }
                val frames = JSONArray()
                repeat(count) { index ->
                    val packet = NativeBridge.roundResponseFrame(display, acknowledgement, index)
                    try {
                        val fields = ByteBuffer.wrap(packet)
                        check(fields.int == 0 && fields.int == index && fields.int == count)
                        val side = fields.int
                        check(side in 21..ResponseLimits.maximumSide && side % 4 == 1 && packet.size == 16 + side * side)
                        val modules = packet.copyOfRange(16, packet.size)
                        try {
                            check(modules.all { it == 48.toByte() || it == 49.toByte() })
                            val image = Bitmap.createBitmap((side + 8) * 4, (side + 8) * 4, Bitmap.Config.ARGB_8888)
                            try {
                                image.eraseColor(android.graphics.Color.WHITE)
                                for (y in 0 until side) for (x in 0 until side) {
                                    if (modules[y * side + x] == 49.toByte()) {
                                        for (dy in 0..3) for (dx in 0..3) image.setPixel(
                                            (x + 4) * 4 + dx, (y + 4) * 4 + dy, android.graphics.Color.BLACK)
                                    }
                                }
                                val file = File(directory, "actual-keystore-response-$index.png")
                                file.outputStream().use { check(image.compress(Bitmap.CompressFormat.PNG, 100, it)) }
                                frames.put(JSONObject().put("index", index).put("count", count)
                                    .put("size", side).put("png", file.absolutePath))
                            } finally { image.recycle() }
                        } finally { modules.fill(0) }
                    } finally { packet.fill(0) }
                }
                return JSONObject().put("schema", "vault.native.round-response-rasters.v1")
                    .put("case", CASE).put("round", 0).put("frames", frames)
            } finally { display.fill(0); acknowledgement.fill(0) }
        }
    }
}
