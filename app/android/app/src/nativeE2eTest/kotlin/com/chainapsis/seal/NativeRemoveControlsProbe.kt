package com.chainapsis.seal

import android.app.Activity
import android.app.Instrumentation
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Color
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Gravity
import android.view.MotionEvent
import android.view.PixelCopy
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.CheckBox
import android.widget.FrameLayout
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** Test-APK-only hardware-window pixels. No wallet, credential or removal is invoked. */
internal class NativeRemoveControlsProbe(private val test: Instrumentation) {
    private fun <T> main(action: () -> T): T {
        var result: Result<T>? = null
        test.runOnMainSync { result = runCatching(action) }
        return result!!.getOrThrow()
    }

    fun run(theme: String, report: Bundle) {
        check(test.targetContext.packageName == "com.chainapsis.seal.e2e")
        AppAppearance.write(test.targetContext, if (theme == "dark") AppAppearance.Theme.DARK else AppAppearance.Theme.LIGHT)
        val activity = test.startActivitySync(Intent(test.targetContext, E2EMainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) as E2EMainActivity
        test.waitForIdleSync()
        Thread.sleep(700)
        val dir = File(activity.filesDir, "remove-controls-$theme").apply { mkdirs() }
        report.putString("controlsDirectory", dir.absolutePath)
        var confirms = 0
        val parent = main { activity.findViewById<ViewGroup>(android.R.id.content) }
        val overlay = main { AndroidRetirementOverlay(activity, { confirms++ }, {}).also { it.present(parent) } }
        Thread.sleep(450)
        val ack = main { overlay.findViewById<CheckBox>(R.id.vault_native_retirement_acknowledge) }
        val primary = main { overlay.findViewById<Button>(R.id.vault_native_retirement_confirm) }
        val before = frame(activity, dir, "remove-unchecked")
        touch(ack, false)
        Thread.sleep(450)
        val checked = frame(activity, dir, "remove-after-tap")
        val checkedState = main { ack.isChecked }
        val enabledAfterTap = main { primary.isEnabled }
        val box = main {
            val at = IntArray(2); ack.getLocationInWindow(at)
            val d = ack.resources.displayMetrics.density
            intArrayOf(at[0] + ack.paddingLeft, at[1] + (ack.height - (22*d).toInt())/2, (22*d).toInt())
        }
        val style = main { NativeVizorStyle(ack.context) }
        fun count(bitmap: Bitmap, color: Int): Int {
            var n = 0
            for (y in box[1] until box[1]+box[2]) for (x in box[0] until box[0]+box[2]) {
                val c = bitmap.getPixel(x, y)
                if (kotlin.math.abs(Color.red(c)-Color.red(color)) < 12 &&
                    kotlin.math.abs(Color.green(c)-Color.green(color)) < 12 &&
                    kotlin.math.abs(Color.blue(c)-Color.blue(color)) < 12) n++
            }
            return n
        }
        val filledBefore = count(before, style.plum)
        val filledAfter = count(checked, style.plum)
        val d = main { ack.resources.displayMetrics.density }
        val markColor = main { if (AppAppearance.isDark(ack.context)) style.ground else Color.WHITE }
        var markPixels = 0
        for (y in box[1]+(5*d).toInt() until box[1]+(17*d).toInt())
            for (x in box[0]+(5*d).toInt() until box[0]+(17*d).toInt()) {
                val c = checked.getPixel(x,y)
                if (kotlin.math.abs(Color.red(c)-Color.red(markColor)) < 12 &&
                    kotlin.math.abs(Color.green(c)-Color.green(markColor)) < 12 &&
                    kotlin.math.abs(Color.blue(c)-Color.blue(markColor)) < 12) markPixels++
            }
        val pixelsPass = filledAfter > filledBefore + box[2]*box[2]/3 && markPixels > (4*d*d).toInt()
        before.recycle(); checked.recycle()
        val observations = JSONArray()
        observations.put(press(activity, dir, "remove", primary))
        main { overlay.detach().getOrThrow() }
        val session = AndroidRecoverySession(DirectRecoveryNative { true }, SystemClock::uptimeMillis,
            AndroidRecoverySession.Mode.RESTORE)
        val recovery = main { AndroidRecoveryOverlay(activity, session, AndroidVaultProfile.TEE, activity.nativeVault, completion = {}) }
        val passphrase = main { AndroidPassphraseOverlay(activity, "public-controls-only", activity.nativeVault, { true }, {}) }
        for ((name, owner) in listOf("recovery" to recovery, "passphrase" to passphrase)) {
            val button = main {
                val method = owner.javaClass.getDeclaredMethod("button", String::class.java,
                    Boolean::class.javaPrimitiveType, kotlin.jvm.functions.Function0::class.java)
                method.isAccessible = true
                method.invoke(owner, name, true, { confirms++; Unit }) as Button
            }
            val panel = main {
                FrameLayout(button.context).apply {
                    setBackgroundColor(NativeVizorStyle(context).ground)
                    addView(button, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT,
                        ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.CENTER).apply {
                        leftMargin = (16*resources.displayMetrics.density).toInt(); rightMargin = leftMargin
                    })
                    parent.addView(this, ViewGroup.LayoutParams(-1, -1))
                }
            }
            Thread.sleep(250)
            observations.put(press(activity, dir, name, button))
            main { parent.removeView(panel) }
        }
        session.close()
        val evidence = JSONObject().put("publicFixtureOnly", true).put("theme", theme)
            .put("renderer", "PixelCopy of actual hardware-accelerated window; no View.draw")
            .put("checked", checkedState).put("primaryEnabledAfterTap", enabledAfterTap)
            .put("checkboxBox", JSONArray(box.toList())).put("plumBefore", filledBefore)
            .put("plumAfterTap", filledAfter).put("checkboxPixelsPass", pixelsPass)
            .put("checkMarkPixels", markPixels)
            .put("confirmOrAuthCalls", confirms).put("buttons", observations)
        File(dir, "result.json").writeText(evidence.toString(2))
        main { activity.finish() }
        check(confirms == 0) { "A press probe must never click or authenticate" }
        check(checkedState && enabledAfterTap) { "Actual tap did not enable the acknowledged removal control" }
        check(pixelsPass) { "Checked state changed, but the drawn checkbox did not fill after the tap" }
        for (i in 0 until observations.length()) check(observations.getJSONObject(i).getInt("outsidePillPixels") == 0) {
            "Pressed button draws outside its rounded outline"
        }
    }

    private fun touch(view: View, hold: Boolean): Long {
        val p = main { IntArray(2).also { view.getLocationOnScreen(it) }.let {
            floatArrayOf(it[0]+view.width/2f, it[1]+view.height/2f)
        } }
        val now = SystemClock.uptimeMillis()
        test.sendPointerSync(MotionEvent.obtain(now, now, MotionEvent.ACTION_DOWN, p[0], p[1], 0))
        if (!hold) test.sendPointerSync(MotionEvent.obtain(now, SystemClock.uptimeMillis(), MotionEvent.ACTION_UP, p[0], p[1], 0))
        return now
    }

    private fun press(activity: Activity, dir: File, name: String, button: Button): JSONObject {
        frame(activity, dir, "$name-rest").recycle()
        val down = touch(button, true)
        Thread.sleep(450)
        val observation = main {
            val at = IntArray(2); button.getLocationInWindow(at)
            JSONObject().put("name", name).put("pressed", button.isPressed)
                .put("x", at[0]).put("y", at[1]).put("width", button.width).put("height", button.height)
                .put("density", button.resources.displayMetrics.density)
                .put("elevation", button.elevation).put("translationZ", button.translationZ)
                .put("stateListAnimator", button.stateListAnimator != null)
        }
        val held = frame(activity, dir, "$name-held")
        val ground = main { NativeVizorStyle(button.context).ground }
        val x0 = observation.getInt("x"); val y0 = observation.getInt("y")
        val w = observation.getInt("width"); val h = observation.getInt("height")
        val r = minOf(NativeUiRadii.PILL * observation.getDouble("density"), h/2.0, w/2.0)
        var outside = 0
        for (y in y0 until y0+h) for (x in x0 until x0+w) {
            val dx = (x+0.5) - (x+0.5).coerceIn(x0+r, x0+w-r)
            val dy = (y+0.5) - (y+0.5).coerceIn(y0+r, y0+h-r)
            if (dx*dx+dy*dy <= (r+2)*(r+2)) continue
            val c = held.getPixel(x,y)
            if (kotlin.math.abs(Color.red(c)-Color.red(ground)) > 2 ||
                kotlin.math.abs(Color.green(c)-Color.green(ground)) > 2 ||
                kotlin.math.abs(Color.blue(c)-Color.blue(ground)) > 2) outside++
        }
        observation.put("outsidePillPixels", outside)
        held.recycle()
        main { button.dispatchTouchEvent(MotionEvent.obtain(down, SystemClock.uptimeMillis(), MotionEvent.ACTION_CANCEL, button.width/2f, button.height/2f, 0)) }
        check(observation.getBoolean("pressed")) { "Capture must observe a held button" }
        return observation
    }

    private fun frame(activity: Activity, dir: File, name: String): Bitmap {
        test.waitForIdleSync()
        val bitmap = main { Bitmap.createBitmap(activity.window.decorView.width, activity.window.decorView.height, Bitmap.Config.ARGB_8888) }
        val latch = CountDownLatch(1)
        var status = -1
        main { PixelCopy.request(activity.window, bitmap, { status = it; latch.countDown() }, Handler(Looper.getMainLooper())) }
        check(latch.await(5, TimeUnit.SECONDS) && status == PixelCopy.SUCCESS) { "Window PixelCopy failed: $status" }
        File(dir, "$name.png").outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        return bitmap
    }
}
