package com.keplr.vizor.vault

import android.app.Activity
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Build
import android.util.TypedValue
import android.view.ContextThemeWrapper
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [30, 35])
@org.robolectric.annotation.GraphicsMode(org.robolectric.annotation.GraphicsMode.Mode.NATIVE)
class LaunchThemeTest {
    @Config(sdk = [30, 35], qualifiers = "xxxhdpi")
    @Test fun launchTileMatchesTheNativeCoverInAnEdgeToEdgeFrame() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        try {
            for (dark in listOf(false, true)) {
                RuntimeEnvironment.setQualifiers(if (dark) "+night" else "+notnight")
                val activity = controller.get()
                val context = ContextThemeWrapper(activity, R.style.LaunchTheme)
                val density = context.resources.displayMetrics.density
                val width = (375 * density).toInt()
                val height = (812 * density).toInt()
                val cover = nativeVizorPrivacyCover(activity)
                addNativeVizorCoverMark(cover)
                cover.measure(android.view.View.MeasureSpec.makeMeasureSpec(width, android.view.View.MeasureSpec.EXACTLY),
                    android.view.View.MeasureSpec.makeMeasureSpec(height, android.view.View.MeasureSpec.EXACTLY))
                cover.layout(0, 0, width, height)
                val mark = cover.getChildAt(0)
                assertEquals((88 * density).toInt(), mark.width)
                assertEquals((width - mark.width) / 2, mark.left)
                assertEquals((height - mark.height) / 2, mark.top)
                val native = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                cover.draw(Canvas(native))
                val legacy = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                context.getDrawable(R.drawable.launch_background)!!.apply {
                    setBounds(0, 0, width, height); draw(Canvas(legacy))
                }
                System.getenv("VAULT_LAUNCH_CAPTURE_DIRECTORY")?.let { directory ->
                    val output = java.io.File(directory).apply { mkdirs() }
                    for ((name, bitmap) in listOf("cover" to native, "launch" to legacy)) {
                        java.io.File(output, "$name-${Build.VERSION.SDK_INT}-$dark.png").outputStream().use {
                            bitmap.compress(Bitmap.CompressFormat.PNG, 100, it)
                        }
                    }
                }
                assertMatchingFrame(native, legacy, mark, density)
                if (Build.VERSION.SDK_INT >= 31) {
                    val value = TypedValue()
                    assertTrue(context.theme.resolveAttribute(android.R.attr.windowSplashScreenAnimatedIcon, value, true))
                    assertEquals(R.drawable.vault_splash_icon, value.resourceId)
                    assertEquals(android.graphics.Color.TRANSPARENT,
                        backgroundPixel(context, android.R.attr.windowSplashScreenIconBackgroundColor))
                    val splash = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                    val canvas = Canvas(splash)
                    canvas.drawColor(context.getColor(R.color.vault_launch_ground))
                    val icon = context.getDrawable(value.resourceId)!!
                    val size = (288 * density).toInt()
                    assertEquals(size, icon.intrinsicWidth)
                    assertEquals(size, icon.intrinsicHeight)
                    val left = (width - size) / 2
                    val top = (height - size) / 2
                    icon.setBounds(left, top, left + size, top + size)
                    icon.draw(canvas)
                    System.getenv("VAULT_LAUNCH_CAPTURE_DIRECTORY")?.let { directory ->
                        java.io.File(directory, "system-${Build.VERSION.SDK_INT}-$dark.png").outputStream().use {
                            splash.compress(Bitmap.CompressFormat.PNG, 100, it)
                        }
                    }
                    assertMatchingFrame(native, splash, mark, density)
                }
            }
        } finally {
            controller.pause().stop().destroy()
            RuntimeEnvironment.setQualifiers("+notnight")
        }
    }

    @Test fun lightLaunchAndFlutterBackgroundMatchNativeGround() = checkBackground(false)

    @Test fun darkLaunchAndFlutterBackgroundMatchNativeGround() = checkBackground(true)

    private fun assertMatchingFrame(expected: Bitmap, actual: Bitmap, mark: android.view.View, density: Float) {
        val reference = IntArray(expected.width * expected.height)
        val rendered = IntArray(reference.size)
        expected.getPixels(reference, 0, expected.width, 0, 0, expected.width, expected.height)
        actual.getPixels(rendered, 0, actual.width, 0, 0, actual.width, actual.height)
        val radius = (20 * density).toInt()
        for (index in reference.indices) {
            if (reference[index] == rendered[index]) continue
            val x = index % expected.width
            val y = index / expected.width
            val corner = x in mark.left until mark.right && y in mark.top until mark.bottom &&
                (x < mark.left + radius || x >= mark.right - radius) &&
                (y < mark.top + radius || y >= mark.bottom - radius)
            // Path clipping and GradientDrawable round-rect antialiasing can
            // round one color level differently. The logo and ground stay exact.
            assertTrue("Unexpected pixel mismatch at $x,$y", corner &&
                listOf(0, 8, 16, 24).all { shift ->
                    kotlin.math.abs(((reference[index] ushr shift) and 255) -
                        ((rendered[index] ushr shift) and 255)) <= 1
                })
        }
    }

    private fun checkBackground(dark: Boolean) {
        RuntimeEnvironment.setQualifiers(if (dark) "+night" else "+notnight")
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        try {
            val activity = controller.get()
            val expected = android.graphics.Color.parseColor(if (dark) "#1B1F1F" else "#F7F7F7")
            for (theme in listOf(R.style.LaunchTheme, R.style.NormalTheme)) {
                val context = ContextThemeWrapper(activity, theme)
                assertEquals(expected, backgroundPixel(context, android.R.attr.windowBackground))
                if (Build.VERSION.SDK_INT >= 31 && theme == R.style.LaunchTheme) {
                    assertEquals(expected, backgroundPixel(context, android.R.attr.windowSplashScreenBackground))
                }
            }
        } finally {
            controller.pause().stop().destroy()
            RuntimeEnvironment.setQualifiers("+notnight")
        }
    }

    private fun backgroundPixel(context: Context, attribute: Int): Int {
        val value = TypedValue()
        assertTrue(context.theme.resolveAttribute(attribute, value, true))
        if (value.type in TypedValue.TYPE_FIRST_COLOR_INT..TypedValue.TYPE_LAST_COLOR_INT) return value.data
        val drawable = requireNotNull(context.getDrawable(value.resourceId))
        val bitmap = Bitmap.createBitmap(512, 1024, Bitmap.Config.ARGB_8888)
        drawable.setBounds(0, 0, bitmap.width, bitmap.height)
        drawable.draw(Canvas(bitmap))
        return bitmap.getPixel(0, 0)
    }
}
