package com.chainapsis.seal

import android.app.Activity
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.FrameLayout
import android.widget.TextView
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [31])
class WalletPasscodeTerminalTest {
    private fun descendants(view: View): List<View> = listOf(view) +
        if (view is ViewGroup) (0 until view.childCount).flatMap { descendants(view.getChildAt(it)) }
        else emptyList()

    private fun submit(overlay: WalletPasscodeOverlay) {
        for (digit in 1..6) {
            descendants(overlay).filterIsInstance<Button>()
                .single { it.text.toString() == digit.toString() }.performClick()
        }
        shadowOf(Looper.getMainLooper()).idle()
    }

    @Test fun cancelledDeniedAndExpiredActionsCloseInsteadOfOfferingAnOsAuthenticationRetry() {
        for (code in listOf(VaultFailureCode.CANCELLED, VaultFailureCode.DENIED, VaultFailureCode.EXPIRED)) {
            val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
            val activity = controller.get()
            val root = FrameLayout(activity)
            activity.setContentView(root)
            var attempts = 0
            var terminal: Result<ByteArray?>? = null
            val overlay = WalletPasscodeOverlay(activity, WalletPasscodePurpose.REAUTHORIZE,
                attempt = { _, reply ->
                    attempts++
                    reply(Result.failure(VaultFailure(code)))
                }, cancelAccepted = { it(Result.success(Unit)) }, completed = { terminal = it })
            try {
                overlay.present(root)
                submit(overlay)
                assertEquals(code, (terminal?.exceptionOrNull() as? VaultFailure)?.code)
                assertEquals(1, attempts)
                assertNull(overlay.parent)
            } finally {
                overlay.close()
                shadowOf(Looper.getMainLooper()).idle()
                controller.pause().stop().destroy()
            }
        }
    }

    @Test fun aWrongWalletPasscodeKeepsTheSameKeypadForAnotherChargedAttempt() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        val root = FrameLayout(activity)
        activity.setContentView(root)
        var attempts = 0
        var terminal: Result<ByteArray?>? = null
        val overlay = WalletPasscodeOverlay(activity, WalletPasscodePurpose.REAUTHORIZE,
            attempt = { _, reply ->
                attempts++
                reply(Result.failure(VaultFailure(VaultFailureCode.PASSCODE_MISMATCH)))
            }, cancelAccepted = { it(Result.success(Unit)) }, completed = { terminal = it })
        try {
            overlay.present(root)
            submit(overlay)
            assertNull(terminal)
            assertEquals(root, overlay.parent)
            assertEquals(
                activity.getString(R.string.native_wallet_no_match),
                descendants(overlay).filterIsInstance<TextView>()
                    .single { it.text == activity.getString(R.string.native_wallet_no_match) }
                    .text.toString(),
            )
            submit(overlay)
            assertEquals(2, attempts)
            assertNull(terminal)
        } finally {
            overlay.close()
            shadowOf(Looper.getMainLooper()).idle()
            controller.pause().stop().destroy()
        }
    }
}
