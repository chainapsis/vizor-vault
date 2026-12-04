package com.keplr.vizor.vault

import android.app.Activity
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import android.widget.*
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [30, 35])
class WalletUnlockPendingTest {
    @Test fun pinKeepsDisabledKeysAndSwitchThroughSuccess() = verify(password = false, biometric = false)
    @Test fun passwordKeepsEmptyCardAndButtonBusyThroughSuccess() = verify(password = true, biometric = false)
    @Test fun pinNeverReturnsFromBiometricToKeypadOnSuccess() = verify(password = false, biometric = true)
    @Test fun passwordNeverReturnsFromBiometricToFieldOnSuccess() = verify(password = true, biometric = true)
    @Test fun biometricCancellationOrUnavailabilityReturnsToEmptyCredentialsBeforeAnotherAttempt() {
        for (password in listOf(false, true)) {
            for (code in listOf(VaultFailureCode.CANCELLED, VaultFailureCode.UNAVAILABLE)) {
                verify(password, biometric = true, firstFailure = code)
            }
        }
    }
    @Test fun biometricStorageFailureKeepsThePrivacyCoverAndDoesNotRearmCredentials() {
        for (password in listOf(false, true)) verify(password, biometric = true,
            terminalFailure = VaultFailureCode.STORAGE)
    }

    private fun verify(password: Boolean, biometric: Boolean, firstFailure: VaultFailureCode? = null,
        terminalFailure: VaultFailureCode? = null) {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        val root = FrameLayout(activity)
        activity.setContentView(root)
        var reply: ((Result<ByteArray?>) -> Unit)? = null
        var terminal = 0
        val results = mutableListOf<Result<ByteArray?>>()
        var held: WalletEntryWaitingPlate? = null
        var switches = 0
        val attempt: (ByteArray, (Result<ByteArray?>) -> Unit) -> Unit = { _, done -> reply = done }
        val retain: (WalletEntryWaitingPlate) -> Boolean = { held = it; root.addView(it); true }
        val overlay: View = if (password) WalletPasswordOverlay(activity, WalletPasscodePurpose.UNLOCK,
            attempt, { it(Result.success(Unit)) }, { terminal++; results += it }, switchCredential = { switches++ }, retainEntryWaiting = retain)
            .also { it.present(root) }
        else WalletPasscodeOverlay(activity, WalletPasscodePurpose.UNLOCK,
            attempt, { it(Result.success(Unit)) }, { terminal++; results += it }, switchCredential = { switches++ }, retainEntryWaiting = retain)
            .also { it.present(root) }
        try {
            layout(root)
            if (password) {
                all(overlay).filterIsInstance<EditText>().first().setText("PublicFixture1!")
                val submit = all(overlay).filterIsInstance<Button>().single { it.text.toString() == "Continue" }
                assertTrue(submit.performClick())
                assertTrue(all(overlay).filterIsInstance<EditText>().all { it.text.isEmpty() && !it.isEnabled })
                val spinner = all(overlay).filterIsInstance<ProgressBar>().single()
                assertEquals(View.VISIBLE, spinner.visibility)
                assertSame(submit.parent, spinner.parent)
                val switch = all(overlay).filterIsInstance<WalletMethodSwitch>().single()
                layout(root)
                assertTrue(windowY(switch) >= windowY(submit) + submit.height)
            } else {
                for (digit in 1..6) all(overlay).filterIsInstance<Button>().single { it.text.toString() == "$digit" }.performClick()
                assertTrue(all(overlay).filterIsInstance<Button>().all { !it.isEnabled })
            }
            assertNotNull(reply)
            val switch = all(overlay).filterIsInstance<WalletMethodSwitch>().single()
            assertFalse(switch.isEnabled)
            assertEquals(Color.parseColor(if (AppAppearance.isDark(switch.context)) "#626767" else "#9A9A9A"),
                switch.currentTextColor)
            assertEquals(0, switches)
            if (biometric) {
                (overlay as WalletCredentialOverlay).showUnlockBiometrics()
                val cover = all(root).single { it.tag == "vault.wallet.unlock.privacy" }
                assertSame(root, cover.parent)
                assertTrue(all(cover).none { it is TextView || it is EditText })
                assertEquals(View.INVISIBLE, (overlay as ViewGroup).getChildAt(0).visibility)
            }
            if (firstFailure != null) {
                reply!!.invoke(Result.failure(VaultFailure(firstFailure)))
                shadowOf(Looper.getMainLooper()).idle()
                layout(root)
                assertEquals(0, terminal)
                assertNull(held)
                assertTrue(all(root).none { it.tag == "vault.wallet.unlock.privacy" })
                assertEquals(View.VISIBLE, (overlay as ViewGroup).getChildAt(0).visibility)
                assertTrue(switch.isEnabled)
                if (password) {
                    val field = all(overlay).filterIsInstance<EditText>().first()
                    assertTrue(field.isEnabled && field.text.isEmpty())
                    field.setText("PublicFixture1!")
                    assertTrue(all(overlay).filterIsInstance<Button>().single { it.text.toString() == "Continue" }.performClick())
                } else {
                    for (digit in 1..6) assertTrue(all(overlay).filterIsInstance<Button>()
                        .single { it.isEnabled && it.text.toString() == "$digit" }.performClick())
                }
                (overlay as WalletCredentialOverlay).showUnlockBiometrics()
                assertEquals(1, all(root).count { it.tag == "vault.wallet.unlock.privacy" })
            }
            reply!!.invoke(if (terminalFailure == null) Result.success(ByteArray(0))
                else Result.failure(VaultFailure(terminalFailure)))
            shadowOf(Looper.getMainLooper()).idle()
            layout(root)
            assertEquals(1, terminal)
            if (terminalFailure == null) assertTrue(results.single().isSuccess)
            else assertEquals(terminalFailure, (results.single().exceptionOrNull() as VaultFailure).code)
            assertNull(overlay.parent)
            val waiting = checkNotNull(held)
            assertSame(root, waiting.parent)
            assertTrue(all(waiting).none { it is EditText || it.hasOnClickListeners() })
            if (biometric) {
                assertNotNull(all(waiting).singleOrNull { it.tag == "vault.wallet.unlock.privacy" })
                assertTrue(all(waiting).none { it is TextView || it is EditText || it is ProgressBar })
            } else if (password) {
                assertTrue(all(waiting).any { it.contentDescription == "Password" })
                assertEquals(View.VISIBLE, all(waiting).filterIsInstance<ProgressBar>().single().visibility)
            } else assertTrue(all(waiting).filterIsInstance<TextView>().any { it.text.toString() == "7" })
            shadowOf(Looper.getMainLooper()).idleFor(java.time.Duration.ofSeconds(20))
            assertSame("Cosmetic hold cannot time out into Home", root, waiting.parent)
        } finally {
            (overlay as WalletCredentialOverlay).close()
            held?.restoreAccessibility()
            controller.pause().stop().destroy()
        }
    }
    @Test @org.robolectric.annotation.GraphicsMode(org.robolectric.annotation.GraphicsMode.Mode.NATIVE)
    fun pinAndPasswordHaveTheSameVisibleMarkSlotAndCanDrawFrameZeroBeforeInput() {
        val positions = mutableListOf<Int>()
        for (password in listOf(false, true)) {
            val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
            val activity = controller.get()
            val root = FrameLayout(activity)
            activity.setContentView(root)
            val overlay: View = if (password) WalletPasswordOverlay(activity, WalletPasscodePurpose.UNLOCK,
                { _, _ -> fail("No credential is submitted") }, { it(Result.success(Unit)) }, {})
                .also { it.present(root) }
            else WalletPasscodeOverlay(activity, WalletPasscodePurpose.UNLOCK,
                { _, _ -> fail("No credential is submitted") }, { it(Result.success(Unit)) }, {})
                .also { it.present(root) }
            try {
                layout(root)
                val mark = all(overlay).filterIsInstance<NativeWalletMetalMark>().single()
                assertTrue(mark.width > 0 && mark.height > 0 && mark.isShown)
                positions += windowY(mark)
                val bitmap = android.graphics.Bitmap.createBitmap(mark.width, mark.height, android.graphics.Bitmap.Config.ARGB_8888)
                try {
                    mark.draw(android.graphics.Canvas(bitmap))
                    val pixels = IntArray(mark.width * mark.height)
                    bitmap.getPixels(pixels, 0, mark.width, 0, 0, mark.width, mark.height)
                    assertTrue("Bundled frame zero must already contain visible artwork", pixels.any { Color.alpha(it) > 0 })
                } finally { bitmap.recycle() }
            } finally {
                (overlay as WalletCredentialOverlay).close()
                shadowOf(Looper.getMainLooper()).idle()
                controller.pause().stop().destroy()
            }
        }
        assertEquals(positions[0], positions[1])
    }
    @Test fun methodSwitchKeepsACompactCenteredTouchTargetAndUnclippedLargeText() {
        for (dark in listOf(false, true)) {
            for (minimumLabelScale in listOf(1f, 2f)) {
                val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
                val activity = controller.get()
                val configuration = android.content.res.Configuration(activity.resources.configuration)
                    .apply {
                        // Android 14+ maps 14sp to only 26dp at the system's 200%
                        // setting. Stress actual 200% label pixels with its next
                        // linear configuration instead; keep the measured proof.
                        fontScale = if (minimumLabelScale == 2f && android.os.Build.VERSION.SDK_INT >= 34)
                            2.1f else minimumLabelScale
                        uiMode = (uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK.inv()) or
                            if (dark) android.content.res.Configuration.UI_MODE_NIGHT_YES
                            else android.content.res.Configuration.UI_MODE_NIGHT_NO
                    }
                val context = activity.createConfigurationContext(configuration)
                val root = FrameLayout(context)
                activity.setContentView(root)
                try {
                    for (label in listOf("Use a password", "Use a 6-digit PIN")) {
                        val button = WalletMethodSwitch(context, label, "\uE0BC")
                        val actualLabelScale = button.textSize / (14 * context.resources.displayMetrics.density)
                        assertTrue("Requested $minimumLabelScale label scale, measured $actualLabelScale",
                            actualLabelScale >= minimumLabelScale - .001f)
                        var taps = 0
                        button.setOnClickListener { taps++ }
                        root.removeAllViews()
                        root.addView(button, FrameLayout.LayoutParams(-2, -2, android.view.Gravity.CENTER))
                        for (width in listOf(320, 390)) {
                            val density = context.resources.displayMetrics.density
                            val pixels = (width * density).toInt()
                            root.measure(View.MeasureSpec.makeMeasureSpec(pixels, View.MeasureSpec.EXACTLY),
                                View.MeasureSpec.makeMeasureSpec((844 * density).toInt(), View.MeasureSpec.EXACTLY))
                            root.layout(0, 0, pixels, (844 * density).toInt())
                            assertTrue(button.width >= 96 * density)
                            assertTrue(button.height >= 44 * density)
                            assertTrue(button.width <= root.width)
                            assertEquals(root.width / 2f, button.left + button.width / 2f, 1f)
                            assertEquals(label.length, button.layout.getLineEnd(button.layout.lineCount - 1))
                            assertEquals(0, (0 until button.layout.lineCount).sumOf { button.layout.getEllipsisCount(it) })
                            assertTrue(button.layout.height <= button.height - button.totalPaddingTop - button.totalPaddingBottom)
                            if (minimumLabelScale == 1f) assertTrue(button.width < root.width * .8f)
                        }
                        assertEquals(Color.TRANSPARENT, (button.background as ColorDrawable).color)
                        assertTrue(button.performClick())
                        assertEquals(1, taps)
                        button.isEnabled = false
                        assertEquals(Color.parseColor(if (dark) "#626767" else "#9A9A9A"),
                            button.currentTextColor)
                    }
                } finally { controller.pause().stop().destroy() }
            }
        }
    }
    private fun all(view: View): List<View> = listOf(view) + if (view is ViewGroup)
        (0 until view.childCount).flatMap { all(view.getChildAt(it)) } else emptyList()
    private fun layout(view: View) {
        view.measure(View.MeasureSpec.makeMeasureSpec(390, View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(844, View.MeasureSpec.EXACTLY))
        view.layout(0, 0, 390, 844)
    }
    private fun windowY(view: View) = IntArray(2).also(view::getLocationInWindow)[1]
}
