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
class LaunchThemeTest {
    @Test fun lightLaunchAndFlutterBackgroundMatchNativeGround() = checkBackground(false)

    @Test fun darkLaunchAndFlutterBackgroundMatchNativeGround() = checkBackground(true)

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
        val bitmap = Bitmap.createBitmap(1, 1, Bitmap.Config.ARGB_8888)
        drawable.setBounds(0, 0, 1, 1)
        drawable.draw(Canvas(bitmap))
        return bitmap.getPixel(0, 0)
    }
}
