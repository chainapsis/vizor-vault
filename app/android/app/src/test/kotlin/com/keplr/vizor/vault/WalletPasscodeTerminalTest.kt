package com.keplr.vizor.vault

import android.app.Activity
import android.os.Looper
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.graphics.drawable.StateListDrawable
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.FrameLayout
import android.widget.TextView
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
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
    @Test fun setupConfirmBackErasesFirstPinAndSetBackCancelsTheNativeAttempt() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        val root = FrameLayout(activity)
        activity.setContentView(root)
        var terminal: Result<ByteArray?>? = null
        val overlay = WalletPasscodeOverlay(activity, WalletPasscodePurpose.SET,
            attempt = { _, _ -> error("Confirm Back must not submit a credential") },
            cancelAccepted = { it(Result.success(Unit)) }, completed = { terminal = it }, showsSetupProgress = true)
        try {
            overlay.present(root)
            submit(overlay)
            val first = WalletPasscodeOverlay::class.java.getDeclaredField("first").apply { isAccessible = true }
            val retained = first.get(overlay) as ByteArray
            assertEquals("Confirm PIN", prompt(overlay).text.toString())
            overlay.handleBack()
            assertEquals(null, first.get(overlay))
            org.junit.Assert.assertArrayEquals(ByteArray(6), retained)
            assertEquals("Set a PIN", prompt(overlay).text.toString())
            assertNull(terminal)
            overlay.handleBack()
            shadowOf(Looper.getMainLooper()).idle()
            assertEquals(VaultFailureCode.CANCELLED, (terminal!!.exceptionOrNull() as VaultFailure).code)
            assertNull(overlay.parent)
        } finally {
            overlay.close()
            controller.pause().stop().destroy()
        }
    }

    private fun paint(root: ViewGroup) {
        root.measure(View.MeasureSpec.makeMeasureSpec(390, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(844, View.MeasureSpec.EXACTLY))
        root.layout(0, 0, 390, 844)
        root.draw(Canvas(Bitmap.createBitmap(390, 844, Bitmap.Config.ARGB_8888)))
        shadowOf(Looper.getMainLooper()).idleFor(java.time.Duration.ofMillis(20))
    }
    private fun descendants(view: View): List<View> = listOf(view) +
        if (view is ViewGroup) (0 until view.childCount).flatMap { descendants(view.getChildAt(it)) }
        else emptyList()

    private fun prompt(overlay: WalletPasscodeOverlay) =
        descendants(overlay).filterIsInstance<NativeVizorText>().single {
            it.isShown && it.isAccessibilityHeading && it.lineBoxSp == VaultFoundationTokens.title.lineHeightSp
        }

    private fun submit(overlay: WalletPasscodeOverlay) {
        for (digit in 1..6) {
            descendants(overlay).filterIsInstance<Button>()
                .single { it.text.toString() == digit.toString() }.performClick()
        }
        shadowOf(Looper.getMainLooper()).idle()
        (overlay.parent as? ViewGroup)?.let(::paint)
    }

    @org.robolectric.annotation.GraphicsMode(org.robolectric.annotation.GraphicsMode.Mode.NATIVE)
    @Test fun acceptedPinIsMovedImmediatelyWhileTheSixthDotStillPaints() {
        val activityController = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = activityController.get()
        val root = FrameLayout(activity)
        activity.setContentView(root)
        var attempts = 0
        var reply: ((Result<ByteArray?>) -> Unit)? = null
        val overlay = WalletPasscodeOverlay(activity, WalletPasscodePurpose.UNLOCK,
            attempt = { _, callback -> attempts++; reply = callback },
            cancelAccepted = { it(Result.success(Unit)) }, completed = {})
        try {
            overlay.present(root)
            paint(root)
            val key = descendants(overlay).filterIsInstance<Button>().single { it.text.toString() == "1" }
            val surface = ((key.background as RippleDrawable).getDrawable(0) as StateListDrawable)
                .current as GradientDrawable
            assertNotEquals((overlay.background as ColorDrawable).color, surface.color!!.defaultColor)
            assertEquals(38 * activity.resources.displayMetrics.density, surface.cornerRadius, 1f)
            for (digit in 1..6) descendants(overlay).filterIsInstance<Button>()
                .single { it.text.toString() == digit.toString() }.performClick()
            assertEquals(1, attempts)
            val dots = descendants(overlay).single {
                it.contentDescription == activity.getString(R.string.native_wallet_digits_entered, 6)
            }
            val bitmap = Bitmap.createBitmap(dots.width, dots.height, Bitmap.Config.ARGB_8888)
            dots.draw(Canvas(bitmap))
            val step = (32 * activity.resources.displayMetrics.density + .5f).toInt()
            val x = (dots.width + step * 5) / 2
            val y = dots.height / 2
            assertEquals(NativeVizorStyle(activity).heading, bitmap.getPixel(x, y))
            paint(root)
            paint(root)
            val pending = Bitmap.createBitmap(dots.width, dots.height, Bitmap.Config.ARGB_8888)
            dots.draw(Canvas(pending))
            assertEquals(NativeVizorStyle(activity).heading, pending.getPixel(x, y))
            checkNotNull(reply).invoke(Result.failure(VaultFailure(VaultFailureCode.PASSCODE_MISMATCH)))
            shadowOf(Looper.getMainLooper()).idle()
            val cleared = Bitmap.createBitmap(dots.width, dots.height, Bitmap.Config.ARGB_8888)
            dots.draw(Canvas(cleared))
            val emptyFill = if (AppAppearance.isDark(activity)) VaultFoundationTokens.Dark.surfacePressed
                else VaultFoundationTokens.Light.surfacePressed
            assertEquals(emptyFill, cleared.getPixel(x, y))
            assertEquals(1, attempts)
        } finally {
            overlay.close()
            shadowOf(Looper.getMainLooper()).idle()
            activityController.pause().stop().destroy()
        }
    }

    @Test fun wrongUnlockPinShakesOnlyTheDotsUnlessMotionIsReduced() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        val root = FrameLayout(activity)
        activity.setContentView(root)
        val overlay = WalletPasscodeOverlay(activity, WalletPasscodePurpose.UNLOCK,
            attempt = { _, done -> done(Result.failure(VaultFailure(VaultFailureCode.PASSCODE_MISMATCH))) },
            cancelAccepted = { it(Result.success(Unit)) }, completed = {})
        val animator = android.animation.ValueAnimator::class.java
        val read = animator.getDeclaredMethod("getDurationScale")
        val write = animator.getDeclaredMethod("setDurationScale", Float::class.javaPrimitiveType)
        val previous = read.invoke(null)
        val looper = shadowOf(Looper.getMainLooper())
        try {
            overlay.present(root)
            paint(root)
            val dots = descendants(overlay).single {
                it.contentDescription == activity.getString(R.string.native_wallet_digits_entered, 0)
            }
            val key = descendants(overlay).filterIsInstance<Button>().single { it.text.toString() == "1" }
            val shake = WalletPasscodeOverlay::class.java.declaredFields
                .single { it.type == android.animation.ObjectAnimator::class.java }
                .apply { isAccessible = true }
            write.invoke(null, 1f)
            submit(overlay)
            val motion = checkNotNull(shake.get(overlay) as? android.animation.ObjectAnimator)
            assertEquals(dots, motion.target)
            assertEquals(320L, motion.duration)
            // Advance the actual animator independent of Robolectric's window clock.
            motion.currentPlayTime = 64L
            assertNotEquals(0f, dots.translationX)
            assertEquals(0f, key.translationX)
            motion.end()
            assertEquals(0f, dots.translationX)

            write.invoke(null, 0f)
            submit(overlay)
            assertNull(shake.get(overlay))
            assertEquals(0f, dots.translationX)
            assertEquals(true, key.isEnabled)
        } finally {
            write.invoke(null, previous)
            overlay.close()
            looper.idle()
            controller.pause().stop().destroy()
        }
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
            val title = prompt(overlay)
            assertEquals(activity.getString(R.string.native_wallet_set), title.text.toString().replace("\n", " "))
            paint(root)
            assertEquals(activity.getString(R.string.native_wallet_confirm), title.text.toString().replace("\n", " "))
            assertEquals(140L, title.animate().duration)
            submit(overlay)
            assertEquals(1, attempts)
        } finally {
            overlay.close()
            shadowOf(Looper.getMainLooper()).idle()
            controller.pause().stop().destroy()
        }
    }

    @Test fun setAndConfirmKeepTheSameDotRowAtNormalAndLargeText() {
        for (scale in listOf(1f, 2f)) {
            val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
            val activity = controller.get()
            val config = android.content.res.Configuration(activity.resources.configuration).apply { fontScale = scale }
            @Suppress("DEPRECATION")
            activity.resources.updateConfiguration(config, activity.resources.displayMetrics)
            val root = FrameLayout(activity)
            activity.setContentView(root)
            val overlay = WalletPasscodeOverlay(activity, WalletPasscodePurpose.SET,
                attempt = { _, _ -> error("confirmation must precede the native attempt") },
                cancelAccepted = { it(Result.success(Unit)) }, completed = {})
            try {
                overlay.present(root)
                paint(root)
                // Settle initial window/insets layout before comparing PIN phases.
                paint(root)
                val dots = descendants(overlay).single {
                    it.contentDescription == activity.getString(R.string.native_wallet_digits_entered, 0)
                }
                val before = IntArray(2).also(dots::getLocationOnScreen)[1]
                val key = descendants(overlay).filterIsInstance<Button>().single { it.text.toString() == "1" }
                val keypadBefore = IntArray(2).also(key::getLocationOnScreen).toList() + key.height
                for (digit in 1..6) descendants(overlay).filterIsInstance<Button>()
                    .single { it.text.toString() == digit.toString() }.performClick()
                paint(root)
                paint(root)
                val after = IntArray(2).also(dots::getLocationOnScreen)[1]
                assertEquals("dot row moved at font scale $scale", before, after)
                assertEquals(keypadBefore, IntArray(2).also(key::getLocationOnScreen).toList() + key.height)
                descendants(overlay).single {
                    it.contentDescription == activity.getString(R.string.native_wallet_back)
                }.performClick()
                paint(root)
                paint(root)
                assertEquals(before, IntArray(2).also(dots::getLocationOnScreen)[1])
                assertEquals(keypadBefore, IntArray(2).also(key::getLocationOnScreen).toList() + key.height)
            } finally {
                overlay.close()
                shadowOf(Looper.getMainLooper()).idle()
                controller.pause().stop().destroy()
            }
        }
    }

    @Test fun confirmationMismatchSignalsWithoutStartingANativeAttempt() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        val root = FrameLayout(activity)
        activity.setContentView(root)
        var attempts = 0
        val overlay = WalletPasscodeOverlay(activity, WalletPasscodePurpose.SET,
            attempt = { _, _ -> attempts++ }, cancelAccepted = { it(Result.success(Unit)) }, completed = {})
        try {
            overlay.present(root)
            submit(overlay)
            repeat(6) { descendants(overlay).filterIsInstance<Button>()
                .single { it.text.toString() == "0" }.performClick() }
            paint(root)
            assertEquals(0, attempts)
            assertEquals(android.view.HapticFeedbackConstants.REJECT,
                shadowOf(overlay).lastHapticFeedbackPerformed())
            assertEquals(activity.getString(R.string.native_wallet_set),
                prompt(overlay).text.toString().replace("\n", " "))
        } finally {
            overlay.close()
            shadowOf(Looper.getMainLooper()).idle()
            controller.pause().stop().destroy()
        }
    }

    @Test fun backBeforeTheSubmittedDotFrameCannotRestoreTheConfirmationPhase() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        val root = FrameLayout(activity)
        activity.setContentView(root)
        val overlay = WalletPasscodeOverlay(activity, WalletPasscodePurpose.SET,
            attempt = { _, _ -> error("no confirmed passcode") },
            cancelAccepted = { it(Result.success(Unit)) }, completed = {})
        try {
            overlay.present(root)
            paint(root)
            for (digit in 1..6) descendants(overlay).filterIsInstance<Button>()
                .single { it.text.toString() == digit.toString() }.performClick()
            descendants(overlay).single {
                it.contentDescription == activity.getString(R.string.native_wallet_back)
            }.performClick()
            paint(root)
            paint(root)
            assertEquals(activity.getString(R.string.native_wallet_set),
                prompt(overlay).text.toString().replace("\n", " "))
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
            assertEquals(1, descendants(overlay).count {
                it.contentDescription == activity.getString(R.string.native_wallet_digits_entered, 0)
            })
            assertEquals(0, descendants(overlay).count {
                it.contentDescription == activity.getString(R.string.native_wallet_digits_entered, 6)
            })
            assertEquals(0, descendants(overlay).filterIsInstance<TextView>().count {
                it.text.toString() == activity.getString(R.string.native_wallet_new)
            })
            val back = descendants(overlay).single {
                it.contentDescription == activity.getString(R.string.native_wallet_back)
            }
            submit(overlay)
            assertEquals(1, attempts)
            assertEquals(root, overlay.parent)
            back.performClick()
            paint(root)
            assertEquals(0, terminal)
            assertEquals(1, attempts)
            assertEquals(root, overlay.parent)
            assertEquals(activity.getString(R.string.native_wallet_set),
                prompt(overlay).text.toString().replace("\n", " "))
            // A fresh Set/Confirm pair, not the abandoned first candidate.
            submit(overlay)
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

    @Test fun userNavigationCannotCancelAnAcceptedPasscodeAttempt() {
        for (purpose in listOf(WalletPasscodePurpose.REAUTHORIZE, WalletPasscodePurpose.UNLOCK)) {
            val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
            val activity = controller.get()
            val root = FrameLayout(activity)
            activity.setContentView(root)
            var reply: ((Result<ByteArray?>) -> Unit)? = null
            var cancellations = 0
            var terminal = 0
            val overlay = WalletPasscodeOverlay(activity, purpose,
                attempt = { _, done -> reply = done },
                cancelAccepted = { cancellations++; it(Result.success(Unit)) },
                completed = { terminal++ })
            try {
                overlay.present(root)
                submit(overlay)
                val back = descendants(overlay).singleOrNull {
                    it.contentDescription == activity.getString(R.string.native_cancel)
                }
                if (purpose == WalletPasscodePurpose.REAUTHORIZE) {
                    assertEquals(false, back!!.isEnabled)
                    back.performClick()
                } else assertNull(back)
                assertEquals(false, descendants(overlay).filterIsInstance<Button>().any {
                    it.text == "Create or restore a wallet"
                })
                shadowOf(Looper.getMainLooper()).idle()
                assertEquals(0, cancellations)
                assertEquals(root, overlay.parent)
                reply!!(Result.failure(VaultFailure(VaultFailureCode.PASSCODE_MISMATCH)))
                shadowOf(Looper.getMainLooper()).idle()
                paint(root)
                assertEquals(0, terminal)
                if (back != null) {
                    assertEquals(true, back.isEnabled)
                    back.performClick()
                    shadowOf(Looper.getMainLooper()).idle()
                    assertEquals(1, cancellations)
                    assertEquals(1, terminal)
                } else {
                    assertEquals(false, descendants(overlay).filterIsInstance<Button>().any {
                        it.text == "Create or restore a wallet"
                    })
                    assertEquals(0, cancellations)
                    assertEquals(0, terminal)
                }
            } finally {
                overlay.close()
                shadowOf(Looper.getMainLooper()).idle()
                controller.pause().stop().destroy()
            }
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

    @Test fun pinBackMarksOnlyAnExplicitUserCancellation() {
        for (user in listOf(false, true)) {
            val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
            val activity = controller.get()
            val root = FrameLayout(activity)
            activity.setContentView(root)
            var terminal: Result<ByteArray?>? = null
            val overlay = WalletPasscodeOverlay(activity, WalletPasscodePurpose.REAUTHORIZE,
                attempt = { _, _ -> error("Back must not attempt authorization") },
                cancelAccepted = { it(Result.success(Unit)) }, completed = { terminal = it })
            try {
                overlay.present(root)
                if (user) descendants(overlay).single {
                    it.contentDescription == activity.getString(R.string.native_cancel)
                }.performClick() else overlay.close()
                shadowOf(Looper.getMainLooper()).idle()
                val failure = terminal!!.exceptionOrNull() as VaultFailure
                assertEquals(VaultFailureCode.CANCELLED, failure.code)
                assertEquals(user, failure.cancelledByUser)
                assertNull(overlay.parent)
            } finally {
                overlay.close()
                shadowOf(Looper.getMainLooper()).idle()
                controller.pause().stop().destroy()
            }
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
                    .single { it.text.toString() == activity.getString(R.string.native_wallet_no_match) }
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
