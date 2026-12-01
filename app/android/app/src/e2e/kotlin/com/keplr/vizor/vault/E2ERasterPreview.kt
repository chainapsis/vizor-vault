package com.keplr.vizor.vault

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.view.TextureView
import android.view.View
import androidx.camera.view.PreviewView
import androidx.lifecycle.MutableLiveData
import org.json.JSONArray
import org.json.JSONObject

/** Excluded public-raster observation, never optical or physical CameraX evidence. */
internal class E2EPreviewHandoffEvidence {
    private val events = mutableListOf<JSONObject>()
    fun record(admission: CameraAdmission, event: String, width: Int = 0, height: Int = 0) {
        check(events.size < 256)
        events += JSONObject().put("viewId", admission.viewId).put("generation", admission.generation)
            .put("purpose", admission.purpose.name).put("event", event)
            .put("width", width).put("height", height)
    }
    fun snapshot(): JSONObject = JSONObject().put("schema", "vizor.sm25.synthetic-native-preview.v1")
        .put("publicDeterministicRaster", true).put("sensorExercised", false)
        .put("opticalEvidence", false).put("cameraXStreamingEvidence", false).put("physicalClosedEvidence", false)
        .put("events", JSONArray(events.map { JSONObject(it.toString()) }))
}

/**
 * Only this excluded factory substitutes the source. A native checkerboard is
 * drawn and copied into the normal bounded destination; decoded inputs are
 * supplied independently by the pre-existing fixture. The STREAMING value here
 * is explicitly synthetic, not a CameraX or physical first-presented witness.
 */
internal class E2ERasterPreview(
    context: Context,
    private val admission: CameraAdmission,
    private val evidence: E2EPreviewHandoffEvidence,
) {
    val view = PreviewView(context)
    private val paint = Paint()
    private var stopped = false
    private var posted = false
    private var presented = false
    private val waiters = mutableListOf<() -> Unit>()
    private val texture = object : TextureView(context) {
        override fun isAvailable() = presented && !stopped
        override fun getBitmap(bitmap: Bitmap): Bitmap {
            check(presented && !stopped)
            check(bitmap.width.toLong() * bitmap.height <= FrozenPreviewImage.MAX_PIXELS)
            raster(Canvas(bitmap), bitmap.width, bitmap.height)
            evidence.record(admission, "bounded-native-copy", bitmap.width, bitmap.height)
            return bitmap
        }
    }
    private val raster = object : View(context) {
        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            if (stopped) return
            raster(canvas, width, height)
            if (!posted) {
                posted = true
                post {
                    if (stopped || !isAttachedToWindow) return@post
                    presented = true
                    evidence.record(admission, "public-raster-native-draw", width, height)
                    (view.previewStreamState as MutableLiveData<PreviewView.StreamState>).value = PreviewView.StreamState.STREAMING
                    waiters.toList().also { waiters.clear() }.forEach { it() }
                }
            }
        }
    }
    init {
        view.implementationMode = PreviewView.ImplementationMode.COMPATIBLE
        view.addView(texture, android.widget.FrameLayout.LayoutParams(-1, -1))
        view.addView(raster, android.widget.FrameLayout.LayoutParams(-1, -1))
    }
    fun whenSyntheticPresented(body: () -> Unit) {
        if (stopped) return
        if (presented) body() else waiters += body
    }
    fun closeSynthetic() {
        stopped = true
        waiters.clear()
        (view.previewStreamState as MutableLiveData<PreviewView.StreamState>).value = PreviewView.StreamState.IDLE
        evidence.record(admission, "synthetic-capture-stopped")
    }
    private fun raster(canvas: Canvas, width: Int, height: Int) {
        canvas.drawColor(Color.rgb(224, 224, 224))
        for (row in 0 until 8) for (column in 0 until 8) {
            paint.color = if ((row + column) % 2 == 0) Color.rgb(24, 48, 72) else Color.rgb(232, 208, 160)
            canvas.drawRect(column * width / 8f, row * height / 8f,
                (column + 1) * width / 8f, (row + 1) * height / 8f, paint)
        }
    }
}
