package com.keplr.vizor.vault

import android.app.Activity
import android.content.res.Configuration
import android.graphics.Color
import android.os.Looper
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.view.ViewGroup
import android.view.ViewTreeObserver
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.TextView
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** Real native input views with public synthetic dictionary data; no JNI, auth or device. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [30, 35])
class RecoveryInputPresentationTest {
    class EditingActivity : Activity() {
        override fun hasWindowFocus() = true
    }
    private val errorCopy = "Type a full word, or choose a suggestion."

    @org.robolectric.annotation.GraphicsMode(org.robolectric.annotation.GraphicsMode.Mode.NATIVE)
    @Test fun nativeWindowStyleRestoresFlutterChromeWithoutChangingWindowFlags() {
        for (dark in listOf(false, true)) {
            val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
            val activity = controller.get()
            @Suppress("DEPRECATION")
            activity.resources.updateConfiguration(Configuration(activity.resources.configuration).apply {
                uiMode = (uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or
                    if (dark) Configuration.UI_MODE_NIGHT_YES else Configuration.UI_MODE_NIGHT_NO
            }, activity.resources.displayMetrics)
            val root = FrameLayout(activity)
            activity.setContentView(root)
            val window = activity.window
            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE or WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            window.statusBarColor = Color.rgb(45, 67, 89)
            window.isStatusBarContrastEnforced = true
            val insets = requireNotNull(window.insetsController)
            val light = android.view.WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS
            val navigation = android.view.WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS
            insets.setSystemBarsAppearance(navigation, light or navigation)
            val originalColor = window.statusBarColor
            val originalAppearance = insets.systemBarsAppearance
            val originalFlags = window.attributes.flags
            val surface = FrameLayout(AppAppearance.themedContext(activity))
            nativeVizorWindowStyle(surface, activity)
            try {
                root.addView(surface)
                assertTrue(surface.isAttachedToWindow)
                assertEquals(Color.TRANSPARENT, window.statusBarColor)
                assertFalse(window.isStatusBarContrastEnforced)
                assertEquals(if (dark) 0 else light, insets.systemBarsAppearance and light)
                assertEquals(originalAppearance and navigation, insets.systemBarsAppearance and navigation)
                assertEquals(originalFlags, window.attributes.flags)
                root.removeView(surface)
                assertEquals(originalColor, window.statusBarColor)
                assertTrue(window.isStatusBarContrastEnforced)
                assertEquals(originalAppearance, insets.systemBarsAppearance)
                assertEquals(originalFlags, window.attributes.flags)
            } finally { controller.pause().stop().destroy() }
        }
    }

    @Suppress("DEPRECATION")
    @Test fun mountedPrivacyCoversFollowSystemAppearanceInPlace() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        activity.window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        val root = FrameLayout(activity)
        activity.setContentView(root)
        fun night(value: Int) {
            activity.resources.updateConfiguration(Configuration(activity.resources.configuration).apply {
                uiMode = (uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or value
            }, activity.resources.displayMetrics)
        }
        night(Configuration.UI_MODE_NIGHT_NO)
        val cover = nativeVizorPrivacyCover(activity)
        root.addView(cover, ViewGroup.LayoutParams(-1, -1))
        addNativeVizorCoverMark(cover)
        val mark = cover.getChildAt(0)
        val flags = activity.window.attributes.flags
        val coverIdentity = System.identityHashCode(cover)
        try {
                for ((mode, colors) in listOf(
                    Configuration.UI_MODE_NIGHT_YES to ("#1B1F1F" to "#FFFFFF"),
                    Configuration.UI_MODE_NIGHT_NO to ("#F7F7F7" to "#141818"),
                )) {
                    night(mode)
                    refreshNativeAppearanceTree(root)
                    val background = (cover.background as android.graphics.drawable.ColorDrawable).color
                    assertEquals(Color.parseColor(colors.first), background)
                    assertEquals(255, Color.alpha(background))
                    assertEquals(1f, cover.alpha)
                    assertTrue(cover.isClickable)
                    assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS,
                        cover.importantForAccessibility)
                    assertEquals(flags, activity.window.attributes.flags)
                    assertEquals(coverIdentity, System.identityHashCode(cover))
                    assertSame(root, cover.parent)
                    assertSame(mark, cover.getChildAt(0))
                }
        } finally {
            root.removeView(cover)
            controller.pause().stop().destroy()
        }
    }

    @org.robolectric.annotation.GraphicsMode(org.robolectric.annotation.GraphicsMode.Mode.NATIVE)
    @Test fun primaryButtonUsesTheSpecifiedSolidPressedFill() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        val activity = controller.get()
        try {
            val background = nativeVizorPrimaryBackground(activity)
            background.state = intArrayOf(android.R.attr.state_enabled)
            assertEquals(Color.parseColor("#2E3232"), drawableFill(background))
            background.state = intArrayOf(android.R.attr.state_enabled, android.R.attr.state_pressed)
            assertEquals(Color.parseColor("#862D4E"), drawableFill(background))
            val text = nativeVizorPrimaryText(activity)
            assertEquals(
                Color.parseColor("#F7F7F7"),
                text.getColorForState(
                    intArrayOf(android.R.attr.state_enabled, android.R.attr.state_pressed),
                    Color.TRANSPARENT,
                ),
            )
        } finally {
            controller.pause().stop().destroy()
        }
    }

    @Test fun nativeCoverKeepsThePublicMarkOpaqueAndReleasesRemovedContent() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        try {
            val activity = controller.get()
            for ((dark, color) in listOf(false to "#F7F7F7", true to "#1B1F1F")) {
                @Suppress("DEPRECATION")
                activity.resources.updateConfiguration(Configuration(activity.resources.configuration).apply {
                    uiMode = (uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or
                        if (dark) Configuration.UI_MODE_NIGHT_YES else Configuration.UI_MODE_NIGHT_NO
                }, activity.resources.displayMetrics)
                assertEquals(Color.parseColor(if (dark) "#F7F7F7" else "#2E3232"),
                    NativeVizorStyle(activity).control)
                val cover = nativeVizorPrivacyCover(activity)
                activity.setContentView(cover)
                assertEquals(Color.parseColor(color),
                    (cover.background as android.graphics.drawable.ColorDrawable).color)
                assertTrue(cover.isOpaque)
                assertEquals(1f, cover.alpha)
                addNativeVizorCoverMark(cover)
                assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS, cover.importantForAccessibility)
                assertEquals(1, cover.childCount)
                val mark = cover.getChildAt(0) as ImageView
                assertNotNull(mark.drawable)
                assertFalse(mark.isSaveEnabled)
                val markLayout = mark.layoutParams as FrameLayout.LayoutParams
                val density = cover.resources.displayMetrics.density
                assertEquals((88 * density).toInt(), markLayout.width)
                assertEquals((88 * density).toInt(), markLayout.height)
                assertEquals(Gravity.CENTER, markLayout.gravity)
                assertEquals(ImageView.ScaleType.MATRIX, mark.scaleType)
                cover.removeAllViews()
                assertEquals(1f, cover.alpha)
                assertNull(mark.parent)
                assertEquals(0, cover.childCount)
            }
        } finally { controller.pause().stop().destroy() }
    }

    @Test fun phraseExpiryCopyPromisesOnlyAutomaticClosure() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        try {
            assertEquals(
                "This screen closes automatically.",
                controller.get().getString(R.string.native_phrase_expiry),
            )
        } finally {
            controller.pause().stop().destroy()
        }
    }

    @Test fun removalCopyKeepsAuthenticationRefusalSeparateFromPassphraseRecoveryRequirement() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup()
        try {
            val activity = controller.get()
            assertEquals("Removal not completed. Nothing was removed. Try again or keep this vault.",
                activity.getString(R.string.native_retirement_not_completed))
            assertEquals("Only this phone’s copy is removed. Any other copies are unchanged. " +
                "Restoring a hidden vault also needs its exact extra word.",
                activity.getString(R.string.native_retirement_scope))
        } finally { controller.pause().stop().destroy() }
    }

    private fun assertNoInputTimer(root: View) {
        assertFalse(descendants(root).filterIsInstance<TextView>().any {
            it.text.startsWith("Time remaining ")
        })
    }

    private fun assertPrivateInput(input: EditText, purpose: String = "Word input") {
        val node = input.createAccessibilityNodeInfo()
        assertNull(node.text)
        assertNull(node.hintText)
        assertNull(node.error)
        assertEquals(purpose, node.contentDescription)
        assertFalse(input.isSaveEnabled)
        assertFalse(input.onTextContextMenuItem(android.R.id.copy))
        assertFalse(input.isLongClickable)
        assertFalse(input.isTextSelectable)
        assertFalse(input.performLongClick())
        assertTrue(input.inputType and InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS != 0)
        assertEquals(View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS,
            input.importantForAutofill)
        assertEquals(View.IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS,
            input.importantForContentCapture)
        val drag = org.robolectric.util.ReflectionHelpers.callConstructor(android.view.DragEvent::class.java)
        for (action in listOf(android.view.DragEvent.ACTION_DRAG_STARTED, android.view.DragEvent.ACTION_DROP)) {
            org.robolectric.util.ReflectionHelpers.setField(drag, "mAction", action)
            assertFalse(input.onDragEvent(drag))
        }
        for (callback in listOf(input.customSelectionActionModeCallback,
            input.customInsertionActionModeCallback)) {
            assertNotNull(callback)
            assertFalse(callback!!.onCreateActionMode(null, null))
            assertFalse(callback.onPrepareActionMode(null, null))
            assertFalse(callback.onActionItemClicked(null, null))
        }
        assertTrue(input.imeOptions and android.view.inputmethod.EditorInfo.IME_FLAG_NO_EXTRACT_UI != 0)
        assertTrue(input.imeOptions and android.view.inputmethod.EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING != 0)
        val editor = EditorInfo()
        input.onCreateInputConnection(editor)
        assertTrue(editor.imeOptions and EditorInfo.IME_FLAG_NO_EXTRACT_UI != 0)
    }

    private fun settle(root: View, width: Int = 375, height: Int = 812) {
        repeat(3) {
            shadowOf(Looper.getMainLooper()).idle()
            measureAndLayout(root, width, height)
            ViewTreeObserver::class.java.getDeclaredMethod("dispatchOnDraw").apply {
                isAccessible = true
            }.invoke(root.viewTreeObserver)
        }
    }

    private fun measureAndLayout(root: View, width: Int, height: Int) {
        root.measure(View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(height, View.MeasureSpec.EXACTLY))
        root.layout(0, 0, width, height)
    }

    private fun descendants(view: View): List<View> = listOf(view) +
        if (view is ViewGroup) (0 until view.childCount).flatMap { descendants(view.getChildAt(it)) } else emptyList()

    private fun drawableFill(drawable: android.graphics.drawable.Drawable): Int = when (drawable) {
        is android.graphics.drawable.StateListDrawable -> drawableFill(drawable.current)
        is android.graphics.drawable.RippleDrawable -> drawableFill(drawable.getDrawable(0))
        is android.graphics.drawable.GradientDrawable -> checkNotNull(drawable.color).defaultColor
        else -> error("Unexpected drawable ${drawable.javaClass.name}")
    }

    private fun contrastRatio(foreground: Int, background: Int): Double {
        fun channel(value: Int): Double {
            val normalized = value / 255.0
            return if (normalized <= 0.04045) normalized / 12.92
            else Math.pow((normalized + 0.055) / 1.055, 2.4)
        }
        fun luminance(color: Int): Double =
            0.2126 * channel(Color.red(color)) +
                0.7152 * channel(Color.green(color)) +
                0.0722 * channel(Color.blue(color))
        val high = maxOf(luminance(foreground), luminance(background))
        val low = minOf(luminance(foreground), luminance(background))
        return (high + 0.05) / (low + 0.05)
    }

}
