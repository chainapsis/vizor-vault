package com.keplr.vizor.vault

import android.app.Activity
import android.graphics.Rect
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import android.widget.Button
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

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class WalletEntryWaitingPlateTest {
    private fun descendants(view: View): List<View> = listOf(view) + if (view is ViewGroup)
        (0 until view.childCount).flatMap { descendants(view.getChildAt(it)) } else emptyList()
    private fun bounds(view: View): Rect {
        val location = IntArray(2).also(view::getLocationOnScreen)
        return Rect(location[0], location[1], location[0] + view.width, location[1] + view.height)
    }
    private fun layout(root: View) {
        root.measure(View.MeasureSpec.makeMeasureSpec(390, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(844, View.MeasureSpec.EXACTLY))
        root.layout(0, 0, 390, 844)
    }

    @Test fun pinTerminalMovesOnlyPublicHeadingAndMarkAndDoesNotWaitForDart() = verify(password = false)
    @Test fun passwordTerminalErasesFieldsAndMovesOnlyPublicHeadingAndMark() = verify(password = true)

    @Test fun reducedMotionDoesNotReleaseTheWaitingPlateBeforeTheRenderedReply() {
        val animator = android.animation.ValueAnimator::class.java
        val read = animator.getDeclaredMethod("getDurationScale")
        val write = animator.getDeclaredMethod("setDurationScale", Float::class.javaPrimitiveType)
        val previous = read.invoke(null) as Float
        try {
            write.invoke(null, 0f)
            verify(password = false)
            verify(password = true)
        } finally { write.invoke(null, previous) }
    }

    private fun verify(password: Boolean) {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        val root = FrameLayout(activity)
        activity.setContentView(root)
        val underlay = TextView(activity).apply {
            text = "Synthetic previous Flutter surface"
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES
        }
        root.addView(underlay)
        var plate: WalletEntryWaitingPlate? = null
        var terminal = 0
        val retain: (WalletEntryWaitingPlate) -> Boolean = { public ->
            assertNull(public.parent)
            plate = public
            root.addView(public, ViewGroup.LayoutParams(-1, -1))
            true
        }
        val complete: (Result<ByteArray?>) -> Unit = { terminal++ }
        val overlay: View = if (password) WalletPasswordOverlay(activity, WalletPasscodePurpose.UNLOCK,
            attempt = { _, _ -> fail("Cancellation does not submit") }, cancelAccepted = { it(Result.success(Unit)) },
            completed = complete, retainEntryWaiting = retain).also { it.present(root) }
        else WalletPasscodeOverlay(activity, WalletPasscodePurpose.UNLOCK,
            attempt = { _, _ -> fail("Cancellation does not submit") }, cancelAccepted = { it(Result.success(Unit)) },
            completed = complete, retainEntryWaiting = retain).also { it.present(root) }
        try {
            layout(root)
            val heading = descendants(overlay).filterIsInstance<TextView>().single { it.isAccessibilityHeading }
            val mark = overlay.javaClass.getDeclaredField("entryMark").apply { isAccessible = true }.get(overlay) as ImageView
            val headingBefore = bounds(heading)
            val markBefore = bounds(mark)
            val fields = descendants(overlay).filterIsInstance<EditText>()
            fields.forEach { it.setText("SyntheticPass1!") }
            (overlay as WalletCredentialOverlay).close()
            shadowOf(Looper.getMainLooper()).idle()
            layout(root)
            assertEquals(1, terminal)
            assertNull(overlay.parent)
            assertTrue(fields.all { it.text.isEmpty() })
            val waiting = checkNotNull(plate)
            assertSame(root, waiting.parent)
            assertEquals(2, waiting.childCount)
            assertSame(waiting, heading.parent)
            assertSame(waiting, mark.parent)
            assertEquals(headingBefore, bounds(heading))
            assertEquals(markBefore, bounds(mark))
            assertFalse(heading.isEnabled)
            assertFalse(heading.hasOnClickListeners())
            assertTrue(descendants(waiting).none { it is EditText || it is Button })
            assertTrue(descendants(waiting).none { it.hasOnClickListeners() })
            assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS, underlay.importantForAccessibility)
            shadowOf(Looper.getMainLooper()).idleFor(java.time.Duration.ofSeconds(20))
            assertSame("No timeout may release the public lease", root, waiting.parent)
            waiting.restoreAccessibility()
            assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_YES, underlay.importantForAccessibility)
        } finally {
            (overlay as WalletCredentialOverlay).close()
            controller.pause().stop().destroy()
        }
    }
}
