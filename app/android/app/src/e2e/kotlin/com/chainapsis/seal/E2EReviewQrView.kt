package com.chainapsis.seal

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.view.View
import android.widget.TextView
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.Executors

// This excluded source set substitutes decoded QR frames only. Flutter, native
// custody, camera admission, Rust review and hidden-frame cleanup remain real.
internal class E2EReviewCaptures {
    private val records = mutableListOf<JSONObject>()
    @Synchronized fun begin(handle: String): Int {
        check(records.size < 4)
        records.add(JSONObject().put("handle", handle).put("responses", JSONArray()))
        return records.lastIndex
    }
    @Synchronized fun response(index: Int, bytes: ByteArray, final: Boolean) {
        check(bytes.size in 1..128 * 1024)
        val record = records[index]
        val responses = record.getJSONArray("responses")
        check(responses.length() < 128)
        val parsed = JSONObject(bytes.toString(Charsets.UTF_8))
        check(parsed.getString("handle") == record.getString("handle"))
        responses.put(parsed)
        if (final) record.put("final", parsed)
    }
    @Synchronized fun snapshot() = JSONArray(records.map { JSONObject(it.toString()) })
}

internal class E2EReviewQrViewFactory(
    private val activity: E2EMainActivity,
    private val messenger: BinaryMessenger,
    private val captures: E2EReviewCaptures,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val map = args as? Map<*, *>
        val handle = map?.get("handle") as? String
        check(map?.size == 1 && handle != null)
        val admission = activity.reserveCamera(viewId, handle) ?: error("Camera admission rejected")
        val view = E2EReviewQrView(activity, messenger, viewId, admission, captures)
        check(activity.attachCamera(admission, view::closeForLifecycle))
        return view
    }
}

internal class E2EReviewQrView(
    private val activity: E2EMainActivity,
    messenger: BinaryMessenger,
    viewId: Int,
    private val admission: CameraAdmission,
    private val captures: E2EReviewCaptures,
) : PlatformView {
    private val surface = TextView(activity).apply {
        text = "Injected public QR frames. Camera sensor is not exercised."
    }
    private val channel = MethodChannel(messenger, "com.chainapsis.seal/qr-camera/$viewId")
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val capture = captures.begin(admission.handle)
    private val frames: List<String> = activity.assets.open("native-vault/request-frames.json").use {
        val bytes = it.readBytes()
        check(bytes.size in 1..96 * 1024)
        val array = JSONObject(bytes.toString(Charsets.UTF_8)).getJSONArray("frames")
        check(array.length() in 1..128)
        List(array.length()) { index -> array.getString(index).also { frame ->
            check(frame.length in 1..2048 && CameraFramePolicy.fragmentError(frame) == null)
        } }
    }
    private var started = false
    @Volatile private var closed = false

    init {
        channel.setMethodCallHandler { call, result ->
            check(call.arguments == null)
            when (call.method) {
                "start" -> {
                    result.success(null)
                    if (!started && !closed) {
                        started = true
                        submit(0)
                    }
                }
                "stop" -> { stop(); result.success(null) }
                else -> result.notImplemented()
            }
        }
    }

    override fun getView(): View = surface

    private fun submit(index: Int) {
        if (closed) return
        worker.execute {
            if (closed || !activity.isCameraActive(admission)) return@execute
            val payload = JSONObject().put("op", "scanframe").put("handle", admission.handle)
                .put("fragment", frames[index]).toString().encodeToByteArray()
            val response = try { activity.dispatchCameraFrame(admission, payload) }
                finally { payload.fill(0) }
            main.post {
                if (closed || !activity.isCameraActive(admission)) {
                    response?.fill(0)
                    return@post
                }
                check(response != null)
                val parsed = JSONObject(response.toString(Charsets.UTF_8))
                check(parsed.getBoolean("ok") && parsed.getString("handle") == admission.handle)
                val final = parsed.has("review")
                if (final) {
                    check(index == frames.lastIndex && activity.completeCamera(admission, response))
                    closed = true
                    worker.shutdown()
                } else check(index < frames.lastIndex && parsed.getString("status") in setOf("incomplete", "duplicate"))
                captures.response(capture, response, final)
                channel.invokeMethod("result", response, object : MethodChannel.Result {
                    override fun success(result: Any?) {
                        response.fill(0)
                        if (!final && !closed) submit(index + 1)
                    }
                    override fun error(code: String, message: String?, details: Any?) {
                        response.fill(0)
                        stop()
                    }
                    override fun notImplemented() { response.fill(0); stop() }
                })
            }
        }
    }

    fun closeForLifecycle() {
        closed = true
        worker.shutdown()
    }

    private fun stop() {
        activity.releaseCamera(admission)
        closeForLifecycle()
    }

    override fun dispose() {
        channel.setMethodCallHandler(null)
        stop()
    }
}
