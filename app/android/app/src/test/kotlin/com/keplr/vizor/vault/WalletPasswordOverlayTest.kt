package com.keplr.vizor.vault

import android.app.Activity
import android.os.Looper
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.view.accessibility.AccessibilityEvent
import java.time.Duration
import org.junit.Assert.assertFalse
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class WalletPasswordOverlayTest {
    private fun descendants(view: android.view.View): List<android.view.View> = listOf(view) +
        if (view is android.view.ViewGroup) (0 until view.childCount).flatMap {
            descendants(view.getChildAt(it))
        } else emptyList()

    @Test fun liveConfirmationReadsCharactersWithoutCreatingPasswordStrings() {
        class SecretText(private val characters: CharArray) : CharSequence {
            override val length get() = characters.size
            override fun get(index: Int) = characters[index]
            override fun subSequence(startIndex: Int, endIndex: Int): CharSequence =
                error("Password comparison must not copy a subsequence")
            override fun toString(): String = error("Password comparison must not create a String")
        }

        val first = charArrayOf('A', 'b', '1', '!')
        val same = first.copyOf()
        val different = charArrayOf('A', 'b', '1', '?')
        val shorter = charArrayOf('A', 'b', '1')
        try {
            assertTrue(passwordTextMatches(SecretText(first), SecretText(same)))
            assertFalse(passwordTextMatches(SecretText(first), SecretText(different)))
            assertFalse(passwordTextMatches(SecretText(first), SecretText(shorter)))
        } finally {
            first.fill('\u0000'); same.fill('\u0000'); different.fill('\u0000'); shorter.fill('\u0000')
        }
    }

    @Test fun revealedPasswordTextChangeIsRedactedAfterFrameworkPopulation() {
        val field = SecurePasswordEditText(RuntimeEnvironment.getApplication()).apply {
            transformationMethod = null
            setText("Secret1!")
        }
        val event = AccessibilityEvent.obtain(AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED).apply {
            beforeText = "Secret1"
        }

        try {
            field.onPopulateAccessibilityEvent(event)

            assertTrue(event.isPassword)
            assertEquals(listOf("••••••••"), event.text.map { it.toString() })
            assertNull(event.beforeText)
        } finally {
            field.text.clear()
        }
    }

    @Test fun passcodeMismatchWaitDisablesPasswordUntilTheDelayExpires() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        val root = FrameLayout(activity)
        activity.setContentView(root)
        val overlay = WalletPasswordOverlay(
            activity,
            WalletPasscodePurpose.REAUTHORIZE,
            attempt = { _, reply ->
                reply(Result.failure(VaultFailure(VaultFailureCode.PASSCODE_MISMATCH, waitMs = 1_500)))
            },
            cancelAccepted = { it(Result.success(Unit)) },
            completed = {},
        )
        try {
            overlay.present(root)
            val input = descendants(overlay).filterIsInstance<EditText>().single()
            val submit = descendants(overlay).filterIsInstance<Button>().single {
                it.text.toString() == "Continue"
            }
            input.setText("PublicPass1!")
            assertTrue(submit.isEnabled)
            submit.performClick()
            shadowOf(Looper.getMainLooper()).idle()

            assertFalse(input.isEnabled)
            assertFalse(submit.isEnabled)

            shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(2_500))
            assertTrue(input.isEnabled)
            input.setText("PublicPass2!")
            assertTrue(submit.isEnabled)
        } finally {
            overlay.close()
            shadowOf(Looper.getMainLooper()).idle()
            controller.pause().stop().destroy()
        }
    }
}
