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

    @Test fun terminalCleanupPublishesBehindAnOpaqueReturnCoverWithoutWaitingForAnimation() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        val root = FrameLayout(activity)
        activity.setContentView(root)
        var finished = false
        lateinit var overlay: WalletPasscodeOverlay
        overlay = WalletPasscodeOverlay(activity, WalletPasscodePurpose.UNLOCK,
            attempt = { _, reply -> reply(Result.success(ByteArray(0))) },
            cancelAccepted = { it(Result.success(Unit)) },
            completed = {
                assertNull(overlay.parent)
                assertEquals(1, root.childCount)
                assertEquals(1f, root.getChildAt(0).alpha)
                finished = true
            })
        try {
            overlay.present(root)
            submit(overlay)
            assertEquals(true, finished)
        } finally {
            overlay.close()
            shadowOf(Looper.getMainLooper()).idle()
            controller.pause().stop().destroy()
        }
    }

    @Test fun setConfirmationReusesTheWindowAndChangesOnlyTheBody() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        val root = FrameLayout(activity)
        activity.setContentView(root)
        var attempts = 0
        val overlay = WalletPasscodeOverlay(activity, WalletPasscodePurpose.SET,
            attempt = { _, _ -> attempts++ }, cancelAccepted = { it(Result.success(Unit)) }, completed = {})
        try {
            overlay.present(root)
            val window = overlay.windowToken
            // Inspect this same main-thread turn; idle() may complete platform
            // animators in Robolectric before a midpoint assertion can run.
            for (digit in 1..6) {
                descendants(overlay).filterIsInstance<Button>()
                    .single { it.text.toString() == digit.toString() }.performClick()
            }
            assertEquals(0, attempts)
            assertEquals(root, overlay.parent)
            assertEquals(window, overlay.windowToken)
            val title = descendants(overlay).filterIsInstance<NativeVizorTitle>().single()
            assertEquals(activity.getString(R.string.native_wallet_confirm), title.text.toString().replace("\n", " "))
            assertEquals(0f, title.alpha)
            assertEquals(140L, title.animate().duration)
            submit(overlay)
            assertEquals(1, attempts)
        } finally {
            overlay.close()
            shadowOf(Looper.getMainLooper()).idle()
            controller.pause().stop().destroy()
        }
    }

    @Test fun oldPasscodeAdvancesToSetAndConfirmInTheSameOverlay() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        val root = FrameLayout(activity)
        activity.setContentView(root)
        var authorized = 0
        var attempts = 0
        var terminal = 0
        val overlay = WalletPasscodeOverlay(activity, WalletPasscodePurpose.OLD_PASSCODE,
            attempt = { _, reply -> attempts++; reply(Result.success(ByteArray(0))) },
            cancelAccepted = { it(Result.success(Unit)) }, completed = { terminal++ },
            oldPasscodeAccepted = { authorized++ })
        try {
            overlay.present(root)
            submit(overlay)
            assertEquals(1, authorized)
            assertEquals(1, attempts)
            assertEquals(0, terminal)
            assertEquals(root, overlay.parent)
            submit(overlay)
            assertEquals(1, attempts)
            assertEquals(root, overlay.parent)
            submit(overlay)
            assertEquals(2, attempts)
            assertEquals(1, terminal)
            assertNull(overlay.parent)
        } finally {
            overlay.close()
            shadowOf(Looper.getMainLooper()).idle()
            controller.pause().stop().destroy()
        }
    }

    @Test fun closingDuringAnAttemptConcealsImmediatelyAndDropsTheLateResult() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        val root = FrameLayout(activity)
        activity.setContentView(root)
        var attemptReply: ((Result<ByteArray?>) -> Unit)? = null
        var cleanupReply: ((Result<Unit>) -> Unit)? = null
        var terminals = 0
        val overlay = WalletPasscodeOverlay(activity, WalletPasscodePurpose.REAUTHORIZE,
            attempt = { _, reply -> attemptReply = reply },
            cancelAccepted = { cleanupReply = it }, completed = { terminals++ })
        try {
            overlay.present(root)
            submit(overlay)
            overlay.close()
            assertEquals(View.INVISIBLE, overlay.visibility)
            assertEquals(0, terminals)
            val late = byteArrayOf(7, 8)
            attemptReply!!(Result.success(late))
            shadowOf(Looper.getMainLooper()).idle()
            assertEquals(true, late.all { it == 0.toByte() })
            assertEquals(View.INVISIBLE, overlay.visibility)
            assertEquals(0, terminals)
            cleanupReply!!(Result.success(Unit))
            shadowOf(Looper.getMainLooper()).idle()
            assertEquals(1, terminals)
            assertNull(overlay.parent)
        } finally {
            overlay.close()
            shadowOf(Looper.getMainLooper()).idle()
            controller.pause().stop().destroy()
        }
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
