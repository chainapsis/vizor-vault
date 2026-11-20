package com.keplr.vizor.vault

import android.app.Instrumentation
import android.os.SystemClock
import android.view.Choreographer
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.Button
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/** Public-fixture presentation lane. This is not a PIN/custody acceptance test. */
internal class NativeMotionCaptureCatalog(
    private val instrumentation: Instrumentation,
    private val activity: E2EMainActivity,
    private val profile: String,
) {
    private val directory = File(activity.filesDir, "native-motion-$profile").apply { mkdirs() }
    private val events = JSONArray()
    private val frames = JSONArray()
    private var active = true
    private var surface: View? = null
    private var event = "baseline"
    private val sample = object : Choreographer.FrameCallback {
        override fun doFrame(time: Long) {
            if (!active) return
            val view = surface
            frames.put(JSONObject().put("frame_ns", time).put("event", event)
                .put("surface_attached", view?.isAttachedToWindow ?: false)
                .put("surface_visible", view?.visibility == View.VISIBLE)
                .put("secure", activity.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE != 0)
                .put("children", JSONArray().apply {
                    if (view is ViewGroup) repeat(view.childCount) { i ->
                        val child = view.getChildAt(i)
                        put(JSONObject().put("alpha", child.alpha.toDouble()).put("y", child.translationY.toDouble()))
                    }
                }))
            Choreographer.getInstance().postFrameCallback(this)
        }
    }
    private fun main(body: () -> Unit) {
        var result: Result<Unit>? = null
        instrumentation.runOnMainSync { result = runCatching(body) }
        result!!.getOrThrow()
    }
    private fun mark(name: String, body: () -> Unit = {}) = main {
        event = name
        events.put(JSONObject().put("id", name).put("uptime_ms", SystemClock.uptimeMillis())
            .put("elapsed_ns", SystemClock.elapsedRealtimeNanos()))
        body()
    }
    private fun views(view: View): List<View> = listOf(view) + if (view is ViewGroup)
        (0 until view.childCount).flatMap { views(view.getChildAt(it)) } else emptyList()
    private fun digits(overlay: WalletPasscodeOverlay) {
        for (digit in 1..6) views(overlay).filterIsInstance<Button>()
            .single { it.text.toString() == digit.toString() }.performClick()
    }
    private fun pause() = Thread.sleep(500)
    fun run() {
        File(directory, "ready").writeText("ready")
        val deadline = SystemClock.uptimeMillis() + 30000
        while (!File(directory, "go").exists()) {
            check(SystemClock.uptimeMillis() < deadline)
            Thread.sleep(25)
        }
        main { Choreographer.getInstance().postFrameCallback(sample) }
        try {
            pause()
            val parent = activity.findViewById<ViewGroup>(android.R.id.content)
            for ((name, purpose) in listOf(
                "unlock" to WalletPasscodePurpose.UNLOCK,
                "set-confirm" to WalletPasscodePurpose.SET,
                "change" to WalletPasscodePurpose.OLD_PASSCODE,
                "sign" to WalletPasscodePurpose.REAUTHORIZE,
                "phrase" to WalletPasscodePurpose.REAUTHORIZE,
                "remove" to WalletPasscodePurpose.DELETE,
            )) {
                var attempts = 0
                lateinit var overlay: WalletPasscodeOverlay
                mark("$name-open") {
                    overlay = WalletPasscodeOverlay(activity, purpose,
                        attempt = { _, reply ->
                            attempts++
                            reply(if (name == "unlock" && attempts == 1)
                                Result.failure(VaultFailure(VaultFailureCode.PASSCODE_MISMATCH))
                                else Result.success(ByteArray(0)))
                        }, cancelAccepted = { it(Result.success(Unit)) }, completed = {
                            events.put(JSONObject().put("id", "$name-terminal").put("uptime_ms", SystemClock.uptimeMillis()))
                        }, oldPasscodeAccepted = if (purpose == WalletPasscodePurpose.OLD_PASSCODE) ({}) else null)
                    surface = overlay
                    overlay.present(parent)
                }
                pause()
                if (name in setOf("unlock", "set-confirm", "change")) {
                    mark("$name-body") { digits(overlay) }
                    pause()
                    check(overlay.parent === parent)
                }
                if (name == "set-confirm") {
                    mark("$name-mismatch") {
                        for (digit in 0..5) views(overlay).filterIsInstance<Button>()
                            .single { it.text.toString() == digit.toString() }.performClick()
                    }
                    pause()
                }
                mark("$name-close") { overlay.close() }
                pause()
            }
            // The real create renderer receives only the standard public BIP-39 display packet.
            val direct = DirectRecoveryNative { false }
            main { activity.recoveryNativeOverride = object : RecoveryNative by direct {
                override fun words(token: ByteArray) = ByteArray(52).also { it[51] = 102 }
            } }
            for (name in listOf("create", "restore")) {
                mark("$name-open") {
                    if (name == "create") activity.beginCreate() else activity.beginRestore()
                    surface = views(activity.window.decorView).filterIsInstance<AndroidRecoveryOverlay>().singleOrNull()
                }
                Thread.sleep(800)
                main { surface = views(activity.window.decorView).filterIsInstance<AndroidRecoveryOverlay>().single() }
                pause()
                mark("$name-close") { (surface as AndroidRecoveryOverlay).close() }
                val until = SystemClock.uptimeMillis() + 5000
                while (true) {
                    var gone = false
                    main { gone = views(activity.window.decorView).none { it is AndroidRecoveryOverlay } }
                    if (gone) break
                    check(SystemClock.uptimeMillis() < until)
                    Thread.sleep(25)
                }
                pause()
            }
            // A close before the first reveal must not resurrect private content.
            mark("rapid-open-close") {
                val pin = WalletPasscodeOverlay(activity, WalletPasscodePurpose.UNLOCK,
                    attempt = { _, _ -> error("No input expected") },
                    cancelAccepted = { it(Result.success(Unit)) }, completed = {})
                surface = pin
                pin.present(parent)
                pin.close()
            }
            pause()
        } finally {
            main { active = false; Choreographer.getInstance().removeFrameCallback(sample) }
            File(directory, "manifest.json").writeText(JSONObject()
                .put("profile", profile).put("public_fixture_only", true)
                .put("security_exception", false).put("presentation_only", true)
                .put("events", events).put("frame_observations", frames).toString(2))
            File(directory, "done").writeText("done")
            // Hold only the test process after native cleanup, so recording can
            // stop before Instrumentation tears down the Activity/window.
            val until = SystemClock.uptimeMillis() + 15000
            while (!File(directory, "recording-stopped").exists()) {
                check(SystemClock.uptimeMillis() < until)
                Thread.sleep(25)
            }
        }
    }
}
