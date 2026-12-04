package com.keplr.vizor.vault

import android.graphics.Rect
import android.app.Activity
import android.graphics.Insets
import android.view.View
import android.view.WindowInsets
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ScrollView
import java.lang.reflect.Proxy
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.Robolectric
import org.robolectric.Shadows.shadowOf
import android.os.Looper
import java.time.Duration

/** Window-coordinate geometry, including explicit physically-too-short outcomes. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [30, 35])
class PassphraseFocusRevealTest {
    class EditingActivity : Activity() {
        override fun hasWindowFocus() = true
    }

    @Test fun actualConfirmationCardClearsTheDockWithoutReplacingEditors() = withOverlay { activity, overlay, setForeground ->
        layout(overlay)
        overlay.dispatchApplyWindowInsets(WindowInsets.Builder()
            .setInsets(WindowInsets.Type.systemBars(), Insets.of(0, 24, 0, 0))
            .setInsets(WindowInsets.Type.ime(), Insets.of(0, 0, 0, 220)).build())
        layout(overlay)
        val first = overlay.findViewById<EditText>(R.id.vault_native_passphrase_input)
        val confirmation = overlay.findViewById<EditText>(R.id.vault_native_passphrase_confirmation)
        confirmation.setText("public fixture")
        confirmation.requestFocus()
        val scroll = descendants(overlay).filterIsInstance<ScrollView>().single()
        scroll.scrollTo(0, 0)
        reveal(overlay)
        val card = bounds(confirmation.parent as View)
        val dock = bounds(overlay.findViewById<View>(R.id.vault_native_passphrase_open).parent.parent as View)
        assertTrue(scroll.scrollY > 0)
        assertTrue(card.bottom + kotlin.math.ceil(12 * activity.resources.displayMetrics.density).toInt() <= dock.top)
        assertTrue(card.top >= bounds(scroll).top)
        assertSame(first, overlay.findViewById<EditText>(R.id.vault_native_passphrase_input))
        assertSame(confirmation, overlay.findViewById<EditText>(R.id.vault_native_passphrase_confirmation))
        assertEquals(14, confirmation.length())
        assertTrue(confirmation.hasFocus())
        val previous = scroll.scrollY
        reveal(overlay)
        assertEquals(previous, scroll.scrollY)
        setForeground(false)
    }

    @Test fun focusAndInsetCallbacksRevealAfterLayoutSettles() = withOverlay { _, overlay, _ ->
        shadowOf(Looper.getMainLooper()).idle()
        overlay.layoutParams = FrameLayout.LayoutParams(320, 568)
        layout(overlay)
        val confirmation = overlay.findViewById<EditText>(R.id.vault_native_passphrase_confirmation)
        confirmation.requestFocus()
        overlay.dispatchApplyWindowInsets(WindowInsets.Builder()
            .setInsets(WindowInsets.Type.ime(), Insets.of(0, 0, 0, 220)).build())
        layout(overlay)
        val scroll = descendants(overlay).filterIsInstance<ScrollView>().single()
        scroll.scrollTo(0, 0)
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(48))
        val dock = bounds(overlay.findViewById<View>(R.id.vault_native_passphrase_open).parent.parent as View)
        val clearance = kotlin.math.ceil(12 * overlay.resources.displayMetrics.density).toInt()
        val card = bounds(confirmation.parent as View)
        assertTrue("card=$card dock=$dock scrollY=${scroll.scrollY}", card.bottom + clearance <= dock.top)
        assertTrue(confirmation.hasFocus())
    }

    @Test fun inactiveOrCoveredOwnerDoesNotScrollOrTouchInput() = withOverlay { _, overlay, setForeground ->
        layout(overlay)
        val field = overlay.findViewById<EditText>(R.id.vault_native_passphrase_confirmation)
        field.requestFocus()
        val scroll = descendants(overlay).filterIsInstance<ScrollView>().single()
        scroll.scrollTo(0, 0)
        setForeground(false)
        reveal(overlay)
        assertEquals(0, scroll.scrollY)
        setForeground(true)
        val parent = overlay.parent as android.view.ViewGroup
        val cover = FrameLayout(overlay.context)
        parent.addView(cover)
        reveal(overlay)
        assertEquals(0, scroll.scrollY)
        assertTrue(field.hasFocus())
        parent.removeView(cover)
    }

    @Test fun openTracksNonemptyNfkdEquivalentConfirmationWithoutTrimmingOrCaseFolding() = withOverlay { _, overlay, _ ->
        val first = overlay.findViewById<EditText>(R.id.vault_native_passphrase_input)
        val confirmation = overlay.findViewById<EditText>(R.id.vault_native_passphrase_confirmation)
        val open = overlay.findViewById<View>(R.id.vault_native_passphrase_open)
        for ((left, right, enabled) in listOf(
            Triple("", "", false), Triple("public", "", false), Triple("public", "different", false),
            Triple("public", "public", true), Triple("public", "public ", false),
            Triple("Public", "public", false), Triple("é", "e\u0301", true), Triple("①", "1", true), Triple("Ａ", "A", true), Triple("a", "A", false),
            Triple("é", "é", true), Triple(" ", " ", true), Triple("", " ", false),
        )) {
            first.setText(left); confirmation.setText(right)
            assertEquals(enabled, open.isEnabled)
        }
    }

    @Test fun visibleCardDoesNotRecenterOnRepeatedLayout() {
        val result = passphraseFocusReveal(Rect(24, 120, 296, 192), Rect(40, 150, 280, 174),
            Rect(24, 100, 296, 400), 420, 12)
        assertEquals(0, result.scrollDelta)
        assertTrue(result.fullCardFits)
    }

    @Test fun confirmationGetsOnlyTheMissingDockClearance() {
        val result = passphraseFocusReveal(Rect(24, 350, 296, 422), Rect(40, 380, 280, 404),
            Rect(24, 100, 296, 420), 420, 12)
        assertEquals(14, result.scrollDelta)
        assertTrue(result.fullCardFits)
    }

    @Test fun previousFieldMovesDownOnlyToTheClearTop() {
        val result = passphraseFocusReveal(Rect(24, 80, 296, 152), Rect(40, 110, 280, 134),
            Rect(24, 112, 296, 408), 420, 12)
        assertEquals(-32, result.scrollDelta)
    }

    @Test fun viewportFadeOrOcclusionWinsOverTheDockFloor() {
        val result = passphraseFocusReveal(Rect(24, 350, 296, 422), Rect(40, 380, 280, 404),
            Rect(24, 124, 296, 388), 420, 12)
        assertEquals(34, result.scrollDelta)
    }

    @Test fun guidanceMovesWithTheCardWhenBothFit() {
        val result = passphraseFocusReveal(Rect(24, 300, 296, 372), Rect(40, 330, 280, 354),
            Rect(24, 100, 296, 420), 420, 12, Rect(24, 384, 296, 450))
        assertEquals(42, result.scrollDelta)
        assertTrue(result.fullCardFits)
    }

    @Test fun oversizedGuidanceDoesNotBuryTheFocusedCard() {
        val result = passphraseFocusReveal(Rect(24, 200, 296, 272), Rect(40, 230, 280, 254),
            Rect(24, 100, 296, 300), 312, 12, Rect(24, 450, 296, 600))
        assertEquals(0, result.scrollDelta)
        assertTrue(result.fullCardFits)
    }

    @Test fun shortLandscapePreservesTheInputLineWithoutClaimingFullCard() {
        val result = passphraseFocusReveal(Rect(24, 100, 760, 216), Rect(40, 176, 744, 208),
            Rect(24, 100, 760, 160), 160, 12)
        assertFalse(result.fullCardFits)
        assertTrue(result.inputLineFits)
        assertEquals(48, result.scrollDelta)
    }

    @Test fun noSpaceDoesNotInventAVisibleCardOrDismissTheKeyboard() {
        val result = passphraseFocusReveal(Rect(24, 100, 296, 216), Rect(40, 176, 280, 208),
            Rect(24, 100, 296, 100), 100, 12)
        assertFalse(result.fullCardFits)
        assertFalse(result.inputLineFits)
        assertEquals(0, result.scrollDelta)
    }

    @Test fun alreadyClearInputInTooShortViewportDoesNotJump() {
        val result = passphraseFocusReveal(Rect(24, 40, 296, 156), Rect(40, 105, 280, 137),
            Rect(24, 100, 296, 160), 160, 12)
        assertFalse(result.fullCardFits)
        assertTrue(result.inputLineFits)
        assertEquals(0, result.scrollDelta)
    }

    private fun withOverlay(body: (Activity, AndroidPassphraseOverlay, (Boolean) -> Unit) -> Unit) {
        val controller = Robolectric.buildActivity(EditingActivity::class.java).setup()
        var foreground = true
        val native = Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
            arrayOf(VaultNativeSessions::class.java)) { _, _, _ -> error("No native session in public layout test") } as VaultNativeSessions
        val coordinator = AndroidVaultCoordinator({ error("No protected store") }, AndroidRustAdmission(),
            RoundScheduler(), native, { error("No custody owner") }, {})
        val overlay = AndroidPassphraseOverlay(controller.get(), "public-layout", coordinator, { foreground }) {}
        controller.get().setContentView(overlay)
        try { body(controller.get(), overlay) { foreground = it } }
        finally { overlay.close(); controller.pause().stop().destroy() }
    }
    private fun reveal(overlay: AndroidPassphraseOverlay) = AndroidPassphraseOverlay::class.java
        .getDeclaredMethod("revealFocusedCard").apply { isAccessible = true }.invoke(overlay)
    private fun bounds(view: View): Rect {
        val point = IntArray(2)
        view.getLocationInWindow(point)
        return Rect(point[0], point[1], point[0] + view.width, point[1] + view.height)
    }
    private fun layout(view: View) {
        view.measure(View.MeasureSpec.makeMeasureSpec(320, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(568, View.MeasureSpec.EXACTLY))
        view.layout(0, 0, 320, 568)
    }
    private fun descendants(view: View): List<View> = listOf(view) + if (view is android.view.ViewGroup)
        (0 until view.childCount).flatMap { descendants(view.getChildAt(it)) } else emptyList()
}
