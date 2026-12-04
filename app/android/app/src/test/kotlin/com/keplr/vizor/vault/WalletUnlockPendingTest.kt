package com.keplr.vizor.vault

import android.app.Activity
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

    private fun verify(password: Boolean, biometric: Boolean) {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        val root = FrameLayout(activity)
        activity.setContentView(root)
        var reply: ((Result<ByteArray?>) -> Unit)? = null
        var terminal = 0
        var held: WalletEntryWaitingPlate? = null
        var switches = 0
        val attempt: (ByteArray, (Result<ByteArray?>) -> Unit) -> Unit = { _, done -> reply = done }
        val retain: (WalletEntryWaitingPlate) -> Boolean = { held = it; root.addView(it); true }
        val overlay: View = if (password) WalletPasswordOverlay(activity, WalletPasscodePurpose.UNLOCK,
            attempt, { it(Result.success(Unit)) }, { terminal++ }, switchCredential = { switches++ }, retainEntryWaiting = retain)
            .also { it.present(root) }
        else WalletPasscodeOverlay(activity, WalletPasscodePurpose.UNLOCK,
            attempt, { it(Result.success(Unit)) }, { terminal++ }, switchCredential = { switches++ }, retainEntryWaiting = retain)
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
            assertEquals(.32f, switch.alpha)
            assertEquals(0, switches)
            if (biometric) {
                (overlay as WalletCredentialOverlay).showUnlockBiometrics()
                assertNotNull(all(overlay).singleOrNull { it.tag == "vault.wallet.unlock.biometric" })
            }
            reply!!.invoke(Result.success(ByteArray(0)))
            shadowOf(Looper.getMainLooper()).idle()
            layout(root)
            assertEquals(1, terminal)
            assertNull(overlay.parent)
            val waiting = checkNotNull(held)
            assertSame(root, waiting.parent)
            assertTrue(all(waiting).none { it is EditText || it.hasOnClickListeners() })
            if (biometric) {
                assertNotNull(all(waiting).singleOrNull { it.tag == "vault.wallet.unlock.biometric" })
                assertTrue(all(waiting).filterIsInstance<TextView>().none { it.text.toString() == "7" })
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
    private fun all(view: View): List<View> = listOf(view) + if (view is ViewGroup)
        (0 until view.childCount).flatMap { all(view.getChildAt(it)) } else emptyList()
    private fun layout(view: View) {
        view.measure(View.MeasureSpec.makeMeasureSpec(390, View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(844, View.MeasureSpec.EXACTLY))
        view.layout(0, 0, 390, 844)
    }
    private fun windowY(view: View) = IntArray(2).also(view::getLocationInWindow)[1]
}
