package com.keplr.vizor.vault

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.*
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.View
import android.widget.ImageView
import java.lang.ref.WeakReference
import java.util.concurrent.Executors

internal enum class WalletMetalShape { VAULT, FINGERPRINT }

/** Public artwork only. Its clock never participates in entry readiness. */
internal class NativeWalletMetalMark(
    context: Context,
    internal val shape: WalletMetalShape = WalletMetalShape.VAULT,
    internal val timelineStartMs: Long = SystemClock.uptimeMillis(),
) : ImageView(context), NativeAppearanceSurface {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    private var runtime: Shader? = null
    private var runtimeRejected = false
    private var runtimePreparing = false
    private val nextFrame = object : Runnable {
        override fun run() { invalidate(); scheduleFrame() }
    }
    init {
        isSaveEnabled = false
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        scaleType = ScaleType.FIT_CENTER
    }
    override fun refreshNativeAppearance() { invalidate() }
    internal fun publicCopy() = NativeWalletMetalMark(context, shape, timelineStartMs)
    private fun animateNow() = Build.VERSION.SDK_INT >= 33 && ValueAnimator.areAnimatorsEnabled() &&
        runtime != null && !runtimeRejected && isAttachedToWindow && isShown && hasWindowFocus()
    private fun scheduleFrame() {
        removeCallbacks(nextFrame)
        if (animateNow()) postOnAnimation(nextFrame)
    }
    override fun onAttachedToWindow() { super.onAttachedToWindow(); scheduleFrame() }
    override fun onDetachedFromWindow() { removeCallbacks(nextFrame); super.onDetachedFromWindow() }
    override fun onWindowVisibilityChanged(visibility: Int) {
        super.onWindowVisibilityChanged(visibility)
        scheduleFrame()
    }
    override fun onWindowFocusChanged(hasWindowFocus: Boolean) {
        super.onWindowFocusChanged(hasWindowFocus)
        scheduleFrame()
    }
    override fun onDraw(canvas: Canvas) {
        if (width <= 0 || height <= 0) return
        val dark = AppAppearance.isDark(context)
        if (Build.VERSION.SDK_INT >= 33 && canvas.isHardwareAccelerated && !runtimeRejected) {
            if (runtime == null) prepareRuntime()
            try {
                val shader = runtime as? RuntimeShader
                if (shader != null) {
                    val time = if (ValueAnimator.areAnimatorsEnabled())
                        (SystemClock.uptimeMillis() - timelineStartMs) / 1000f else 0f
                    WalletMetalApi33.update(shader, width.toFloat(), height.toFloat(), resources.displayMetrics.density, time)
                    paint.shader = shader
                    paint.colorFilter = tone(dark)
                    canvas.drawRect(0f, 0f, width.toFloat(), height.toFloat(), paint)
                    scheduleFrame()
                    return
                }
            } catch (_: IllegalArgumentException) {
                // A decoration failure cannot interrupt authentication or Home.
                runtimeRejected = true
                removeCallbacks(nextFrame)
            }
        }
        paint.shader = null
        paint.colorFilter = tone(dark)
        canvas.drawBitmap(frameZero(context, shape), null, Rect(0, 0, width, height), paint)
    }
    @android.annotation.TargetApi(33)
    private fun prepareRuntime() {
        if (runtimePreparing) return
        runtimePreparing = true
        val target = WeakReference(this)
        val application = context.applicationContext
        val artwork = shape
        shaderWorker.execute {
            val prepared = runCatching { WalletMetalApi33.create(application, artwork) }
            main.post {
                target.get()?.let { mark ->
                    mark.runtimePreparing = false
                    prepared.fold({ mark.runtime = it }, { mark.runtimeRejected = true })
                    mark.invalidate()
                    mark.scheduleFrame()
                }
            }
        }
    }
    private fun tone(dark: Boolean) = ColorMatrixColorFilter(floatArrayOf(
        .88f, 0f, 0f, 0f, if (dark) 30.6f else 0f,
        0f, .88f, 0f, 0f, if (dark) 30.6f else 0f,
        0f, 0f, .88f, 0f, if (dark) 30.6f else 0f,
        0f, 0f, 0f, 1f, 0f,
    ))
    companion object {
        private val main = Handler(Looper.getMainLooper())
        private val shaderWorker = Executors.newSingleThreadExecutor { task ->
            Thread(task, "vault-wallet-mark").apply { isDaemon = true }
        }
        private val frames = mutableMapOf<WalletMetalShape, Bitmap>()
        private fun frameZero(context: Context, shape: WalletMetalShape): Bitmap = frames.getOrPut(shape) {
            context.assets.open(if (shape == WalletMetalShape.VAULT) "vault_metal_frame0.png"
                else "vault_fingerprint_frame0.png").use { checkNotNull(BitmapFactory.decodeStream(it)) }
        }
    }
}

/** API floor is isolated from the API30-32 static renderer. */
@android.annotation.TargetApi(33)
private object WalletMetalApi33 {
    private val masks = mutableMapOf<WalletMetalShape, Bitmap>()
    fun create(context: Context, shape: WalletMetalShape): RuntimeShader {
        val mask = masks.getOrPut(shape) {
            val path = if (shape == WalletMetalShape.VAULT) "flutter_assets/assets/brand/vault_mark_metal.png"
                else "vault_fingerprint_metal.png"
            context.assets.open(path).use { stream ->
                checkNotNull(BitmapFactory.decodeStream(stream, null, BitmapFactory.Options().apply { inPremultiplied = false }))
            }
        }
        val source = context.assets.open("vault_liquid_metal.agsl").bufferedReader().use { it.readText() }
        return RuntimeShader(source).apply {
            setInputBuffer("uImage", BitmapShader(mask, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP))
            setFloatUniform("uTextureSize", mask.width.toFloat(), mask.height.toFloat())
            setFloatUniform("uTexel", 1f / 4096, 1f / 4096)
            setFloatUniform("uColorBack", 0f, 0f, 0f, 0f)
            setFloatUniform("uColorTint", 1f, 1f, 1f, 1f)
            setFloatUniform("uSoftness", 1f); setFloatUniform("uRepetition", 2f)
            setFloatUniform("uShiftRed", .3f); setFloatUniform("uShiftBlue", .3f)
            setFloatUniform("uDistortion", .07f); setFloatUniform("uContour", .4f); setFloatUniform("uAngle", 70f)
        }
    }
    fun update(shader: RuntimeShader, width: Float, height: Float, density: Float, time: Float) {
        val side = minOf(width, height)
        shader.setFloatUniform("uDeviceScale", density)
        shader.setFloatUniform("uSize", width / density, height / density)
        shader.setFloatUniform("uImageBox", side / density, side / density)
        shader.setFloatUniform("uPixel", 1f / side, 1f / side)
        shader.setFloatUniform("uMinResolution", side / density * maxOf(density, 2f))
        shader.setFloatUniform("uTime", time)
    }
}

internal fun walletCredentialMark(context: Context, purpose: WalletPasscodePurpose): ImageView =
    if (purpose == WalletPasscodePurpose.UNLOCK) NativeWalletMetalMark(context)
    else ImageView(context).apply { setImageResource(R.drawable.vault_credential_mark) }
