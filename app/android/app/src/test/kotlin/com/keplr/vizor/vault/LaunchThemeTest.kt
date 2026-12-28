package com.keplr.vizor.vault

import android.app.Activity
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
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
import kotlin.math.roundToInt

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
                val background = TypedValue()
                assertTrue(context.theme.resolveAttribute(android.R.attr.windowBackground, background, true))
                assertEquals(R.drawable.launch_background, background.resourceId)
                context.getDrawable(background.resourceId)!!.apply {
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

    @Config(sdk = [31, 35], qualifiers = "420dpi")
    @Test fun systemSplashKeepsTheTileCenteredAfterForegroundScaling() {
        for (mode in listOf("+notnight", "+night")) {
            RuntimeEnvironment.setQualifiers(mode)
            val context = ContextThemeWrapper(RuntimeEnvironment.getApplication(), R.style.LaunchTheme)
            val density = context.resources.displayMetrics.density
            val value = TypedValue()
            assertTrue(context.theme.resolveAttribute(android.R.attr.windowSplashScreenAnimatedIcon, value, true))
            val icon = requireNotNull(context.getDrawable(value.resourceId))

            // AOSP SplashscreenIconDrawableFactory rasterizes a static foreground
            // at 1.5x the 108dp source bounds, then scales the visible area to
            // 192dp for a transparent icon background. Fixed dp layers grow here.
            val source = (108 * density).roundToInt()
            val center = source / 2
            val half = (source * 0.75f).toInt()
            val raster = Bitmap.createBitmap(source, source, Bitmap.Config.ARGB_8888)
            icon.setBounds(center - half, center - half, center + half, center + half)
            icon.draw(Canvas(raster))
            val size = (192 * density).roundToInt()
            val result = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
            Canvas(result).drawBitmap(raster, null, Rect(0, 0, size, size), Paint(Paint.FILTER_BITMAP_FLAG))

            // Allow two output pixels for integer source bounds and filtering.
            val tile = (88 * density).roundToInt()
            val start = (size - tile) / 2.0
            fun opaque(x: Int, y: Int) = Color.alpha(result.getPixel(x, y)) >= 128
            val axis = 0 until size
            for (horizontal in listOf(true, false)) {
                val span = axis.filter { if (horizontal) opaque(it, size / 2) else opaque(size / 2, it) }
                assertEquals(tile.toDouble(), span.size.toDouble(), 2.0)
                assertEquals(size / 2.0, (span.first() + span.last() + 1) / 2.0, 2.0)
            }
            // A quarter circle meets the diagonal at r * (1 - 1/sqrt(2)).
            val corner = 20 * density * (1 - 1 / kotlin.math.sqrt(2.0))
            assertEquals(start + corner, axis.first { opaque(it, it) }.toDouble(), 2.0)

            // The foreground bitmap must scale with the tile as well.
            val reference = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
            requireNotNull(context.getDrawable(R.drawable.vault_launch_tile)).apply {
                setBounds(0, 0, size, size)
                draw(Canvas(reference))
            }
            fun markWidth(bitmap: Bitmap): Int {
                val pixels = axis.filter {
                    val color = bitmap.getPixel(it, size / 2)
                    Color.red(color) - Color.green(color) > 80
                }
                return pixels.last() - pixels.first() + 1
            }
            assertEquals(markWidth(reference).toDouble(), markWidth(result).toDouble(), 3.0)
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
