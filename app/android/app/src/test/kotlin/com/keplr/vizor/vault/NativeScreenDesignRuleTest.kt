package com.keplr.vizor.vault

import android.animation.ValueAnimator
import android.app.Activity
import android.graphics.Outline
import android.graphics.Typeface
import android.text.method.PasswordTransformationMethod
import android.view.View
import android.view.ViewGroup
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.TextView
import java.lang.reflect.Proxy
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class NativeScreenDesignRuleTest {
    private fun <T> field(owner: Any, name: String): T = owner.javaClass.getDeclaredField(name)
        .apply { isAccessible = true }.get(owner) as T
    private fun descendants(view: View): List<View> = listOf(view) + if (view is ViewGroup)
        (0 until view.childCount).flatMap { descendants(view.getChildAt(it)) } else emptyList()
    private fun layout(view: View, width: Int = 320) {
        view.measure(View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(1200, View.MeasureSpec.AT_MOST))
        view.layout(0, 0, width, view.measuredHeight)
    }
    private fun withInput(body: (Activity, AndroidPassphraseOverlay) -> Unit) {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val native = Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
            arrayOf(VaultNativeSessions::class.java)) { _, _, _ -> error("No native access in public layout test") } as VaultNativeSessions
        val coordinator = AndroidVaultCoordinator({ error("No store") }, AndroidRustAdmission(),
            RoundScheduler(), native, { error("No custody owner") }, {})
        val overlay = AndroidPassphraseOverlay(controller.get(), "public-layout", coordinator, { true }) {}
        controller.get().setContentView(overlay)
        try { body(controller.get(), overlay) }
        finally { overlay.close(); controller.pause().stop().destroy() }
    }

    @Test fun hiddenHeaderReserves48dpControlsAndGrowsItsUntruncatedHeadline() = withInput { activity, overlay ->
        val density = activity.resources.displayMetrics.density
        val header = field<ViewGroup>(overlay, "header")
        val title = header.getChildAt(0) as TextView
        val close = overlay.findViewById<View>(R.id.vault_native_passphrase_cancel)
        assertEquals((10 * density).toInt(), header.paddingLeft)
        assertEquals((10 * density).toInt(), header.paddingRight)
        assertEquals((48 * density).toInt(), close.layoutParams.width)
        assertEquals((48 * density).toInt(), close.layoutParams.height)
        assertNull(title.ellipsize)
        assertEquals(Int.MAX_VALUE, title.maxLines)
        layout(header)
        val original = header.height
        title.text = "A complete public heading that must wrap instead of hiding behind the Back target"
        layout(header)
        assertTrue(header.height > original)
    }

    @Test fun hiddenFieldsStayMaskedInRaised16dpCardsWithFootnoteLabels() = withInput { activity, overlay ->
        val density = activity.resources.displayMetrics.density
        for (id in listOf(R.id.vault_native_passphrase_input, R.id.vault_native_passphrase_confirmation)) {
            val input = overlay.findViewById<EditText>(id)
            val card = input.parent as ViewGroup
            assertTrue(input.transformationMethod is PasswordTransformationMethod)
            val label = card.getChildAt(0) as NativeVizorText
            assertEquals(id, label.labelFor)
            assertEquals(21f, label.lineBoxSp, .001f)
            assertEquals(16 * activity.resources.displayMetrics.scaledDensity, label.textSize, .001f)
            val outline = Outline()
            card.background.setBounds(0, 0, 200, 72)
            card.background.getOutline(outline)
            assertEquals(16 * density, outline.radius, .001f)
            val bitmap = android.graphics.Bitmap.createBitmap(200, 72, android.graphics.Bitmap.Config.ARGB_8888)
            try {
                card.background.draw(android.graphics.Canvas(bitmap))
                assertEquals(3 * density, field<android.graphics.Paint>(card.background, "paint").strokeWidth, .001f)
            } finally { bitmap.recycle() }
            assertEquals((16 * density).toInt(), card.paddingLeft)
        }
        val controls = descendants(overlay).filterIsInstance<TextView>().map { it.text.toString() }
        assertFalse(controls.any { it == "Show" || it == "Hide" })
    }

    @Test fun publicFocusBorderUses180msAndImmediatelySettlesWhenAnimationIsDisabled() = withInput { _, overlay ->
        val input = overlay.findViewById<EditText>(R.id.vault_native_passphrase_input)
        val drawable = (input.parent as View).background
        val scale = ValueAnimator::class.java.getDeclaredMethod("setDurationScale", Float::class.javaPrimitiveType)
            .apply { isAccessible = true }
        try {
            scale.invoke(null, 1f)
            drawable.state = intArrayOf(android.R.attr.state_enabled, android.R.attr.state_focused)
            assertEquals(180L, field<ValueAnimator>(drawable, "animator").duration)
            drawable.jumpToCurrentState()
            val focused = field<Int>(drawable, "borderColor")
            scale.invoke(null, 0f)
            drawable.state = intArrayOf(android.R.attr.state_enabled)
            assertEquals(android.graphics.Color.TRANSPARENT, field<Int>(drawable, "borderColor"))
            drawable.state = intArrayOf(android.R.attr.state_enabled, android.R.attr.state_focused)
            assertEquals(focused, field<Int>(drawable, "borderColor"))
        } finally { scale.invoke(null, 1f) }
    }

    @Test fun mismatchReserves34dpAndInputFeedbackKeeps16By22Wrapping() = withInput { activity, overlay ->
        val show = overlay.javaClass.getDeclaredMethod("showStatus", String::class.java,
            Boolean::class.javaPrimitiveType, Boolean::class.javaPrimitiveType).apply { isAccessible = true }
        show.invoke(overlay, "Public mismatch", true, true)
        val status = overlay.findViewById<NativeVizorText>(R.id.vault_native_passphrase_status)
        assertEquals((34 * activity.resources.displayMetrics.density).toInt(), (status.parent as View).minimumHeight)
        assertEquals(16 * activity.resources.displayMetrics.scaledDensity, status.textSize, .001f)
        assertEquals(22f, status.lineBoxSp, .001f)
        assertNull(status.ellipsize)
        assertTrue(status.maxLines > 1)
        show.invoke(overlay, "Public input feedback wraps without truncating", true, false)
        assertEquals(22f, status.lineBoxSp, .001f)
    }

    @Test fun finishingKeepsTheInitiatingOpenControlAndDisablesEditing() = withInput { _, overlay ->
        val first = overlay.findViewById<EditText>(R.id.vault_native_passphrase_input)
        val confirmation = overlay.findViewById<EditText>(R.id.vault_native_passphrase_confirmation)
        first.setText("public fixture"); confirmation.setText("public fixture")
        val open = overlay.findViewById<View>(R.id.vault_native_passphrase_open)
        val parent = open.parent
        // The real ACCEPTED callback records this before entering finishing UI.
        overlay.javaClass.getDeclaredField("accepted").apply { isAccessible = true }.setBoolean(overlay, true)
        overlay.javaClass.getDeclaredMethod("showFinishing").apply { isAccessible = true }.invoke(overlay)
        assertSame(open, overlay.findViewById<View>(R.id.vault_native_passphrase_open))
        assertSame(parent, open.parent)
        assertFalse(first.isEnabled); assertFalse(confirmation.isEnabled)
        assertFalse(open.isEnabled)
        assertNotNull(open.stateDescription)
    }

    @Test fun phraseCardKeeps24PublicCellsAndStacksCompleteRangeBeforeLabelFragmentation() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        val cells = List(24) { TextView(activity).apply { text = "public fixture"; tag = it } }
        val card = NativeSeedPhraseCard(activity, null, cells, readOnlyPhrase = true)
        try {
            activity.setContentView(card)
            for (width in listOf(320, 220, 160)) {
                layout(card, width)
                assertEquals(24, descendants(card).filter { it in cells }.size)
                val labels = card.getChildAt(0) as LinearLayout
                assertEquals(2, labels.childCount)
                if (width == 160) assertEquals(LinearLayout.VERTICAL, labels.orientation)
                for (i in 0..1) {
                    val label = labels.getChildAt(i) as TextView
                    assertNull(label.ellipsize)
                    assertEquals(1, label.layout.lineCount)
                }
            }
        } finally { controller.pause().stop().destroy() }
    }
}
