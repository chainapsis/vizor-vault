package com.keplr.vizor.vault

import android.app.Activity
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.TextView
import java.time.Duration
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class WalletEntryReturnCoverTest {
    private fun descendants(view: View): List<View> = listOf(view) + if (view is ViewGroup)
        (0 until view.childCount).flatMap { descendants(view.getChildAt(it)) } else emptyList()
    private fun layout(view: View) {
        view.measure(View.MeasureSpec.makeMeasureSpec(390, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(844, View.MeasureSpec.EXACTLY))
        view.layout(0, 0, 390, 844)
    }
    private fun plate(root: FrameLayout): WalletEntryWaitingPlate {
        val credential = FrameLayout(root.context)
        val title = TextView(root.context).apply { text = "Enter PIN" }
        val mark = ImageView(root.context)
        credential.addView(title, FrameLayout.LayoutParams(200, 40))
        credential.addView(mark, FrameLayout.LayoutParams(56, 56))
        root.addView(credential, ViewGroup.LayoutParams(-1, -1))
        layout(root)
        val result = checkNotNull(WalletEntryWaitingPlate.take(credential, title, mark, 0xff000000.toInt()))
        root.removeView(credential)
        root.addView(result, ViewGroup.LayoutParams(-1, -1))
        return result
    }

    @Test fun pinFastHomeAckHasNoResidualCoverAndOldCompletionCannotRemoveSuccessor() = fastAck(password = false)
    @Test fun passwordFastHomeAckHasNoResidualCoverAndOldCompletionCannotRemoveSuccessor() = fastAck(password = true)

    private fun fastAck(password: Boolean) {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        val root = FrameLayout(activity)
        activity.setContentView(root)
        val finalHome = TextView(activity).apply { text = "Synthetic rendered Home" }
        root.addView(finalHome)
        var waiting: WalletEntryWaitingPlate? = null
        var successor: View? = null
        var completions = 0
        val gate = WalletEntryPresentationGate(1L)
        val retain: (WalletEntryWaitingPlate) -> Boolean = { public ->
            root.addView(public, ViewGroup.LayoutParams(-1, -1))
            waiting = public
            gate.concealed()
            true
        }
        val completed: (Result<ByteArray?>) -> Unit = { result ->
            assertTrue(result.isSuccess)
            // Synchronous final Home ACK precedes finish's old 220ms reveal call.
            gate.completed(true)
            gate.rendered(mapOf("version" to 1, "epoch" to 1L, "surface" to "home"))
            assertTrue(gate.ready())
            checkNotNull(waiting).restoreAccessibility()
            root.removeView(waiting)
            assertEquals("No generic return cover may remain behind the admitted plate", 1, root.childCount)
            assertSame(finalHome, root.getChildAt(0))
            val nextCredential = FrameLayout(activity)
            root.addView(nextCredential)
            successor = NativeEntryMotion.installFlutterReturnCover(nextCredential)
            root.removeView(nextCredential)
            completions++
        }
        val overlay: View = if (password) WalletPasswordOverlay(activity, WalletPasscodePurpose.UNLOCK,
            attempt = { _, reply -> reply(Result.success(ByteArray(0))) }, cancelAccepted = { it(Result.success(Unit)) },
            completed = completed, retainEntryWaiting = retain).also { it.present(root) }
        else WalletPasscodeOverlay(activity, WalletPasscodePurpose.UNLOCK,
            attempt = { _, reply -> reply(Result.success(ByteArray(0))) }, cancelAccepted = { it(Result.success(Unit)) },
            completed = completed, retainEntryWaiting = retain).also { it.present(root) }
        try {
            layout(root)
            if (password) {
                descendants(overlay).filterIsInstance<EditText>().first().setText("SyntheticPass1!")
                descendants(overlay).filterIsInstance<Button>().single {
                    it.text.toString() == activity.getString(R.string.native_recovery_continue)
                }.performClick()
            } else for (digit in 1..6) descendants(overlay).filterIsInstance<Button>()
                .single { it.text.toString() == digit.toString() }.performClick()
            shadowOf(Looper.getMainLooper()).idle()
            assertEquals(1, completions)
            assertNull(overlay.parent)
            assertSame(root, checkNotNull(successor).parent)
            shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(500))
            assertSame("Old finish/frame cannot release the successor cover", root, checkNotNull(successor).parent)
            assertEquals(1f, checkNotNull(successor).alpha)
        } finally {
            (overlay as WalletCredentialOverlay).close()
            controller.pause().stop().destroy()
        }
    }

    @Test fun delayedCancellationCleanupDoesNotRecreateReturnCoverOnSecondConceal() {
        for (password in listOf(false, true)) {
            val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
            val activity = controller.get()
            val root = FrameLayout(activity)
            activity.setContentView(root)
            val finalFailure = TextView(activity).apply { text = "Synthetic rendered entry failure" }
            root.addView(finalFailure)
            var cleanup: ((Result<Unit>) -> Unit)? = null
            var waiting: WalletEntryWaitingPlate? = null
            var completed = 0
            val retain: (WalletEntryWaitingPlate) -> Boolean = { public ->
                root.addView(public, ViewGroup.LayoutParams(-1, -1)); waiting = public; true
            }
            val finish: (Result<ByteArray?>) -> Unit = {
                assertTrue(it.isFailure)
                assertEquals(2, root.childCount) // Final surface plus the public waiting plate only.
                checkNotNull(waiting).restoreAccessibility()
                root.removeView(waiting)
                assertSame(finalFailure, root.getChildAt(0))
                assertEquals(1, root.childCount)
                completed++
            }
            val overlay: View = if (password) WalletPasswordOverlay(activity, WalletPasscodePurpose.UNLOCK,
                { _, _ -> fail("No credential submitted") }, { cleanup = it }, finish,
                retainEntryWaiting = retain).also { it.present(root) }
            else WalletPasscodeOverlay(activity, WalletPasscodePurpose.UNLOCK,
                { _, _ -> fail("No credential submitted") }, { cleanup = it }, finish,
                retainEntryWaiting = retain).also { it.present(root) }
            try {
                layout(root)
                (overlay as WalletCredentialOverlay).close()
                assertNotNull(waiting)
                assertEquals(0, completed)
                checkNotNull(cleanup).invoke(Result.success(Unit))
                shadowOf(Looper.getMainLooper()).idle()
                assertEquals(1, completed)
                shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(500))
                assertEquals(1, root.childCount)
            } finally { controller.pause().stop().destroy() }
        }
    }

    @Test fun onlyExactCurrentCoverUnderAnAttachedPlateCanRetireAndQueuedOldFrameIsCancelled() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        val root = FrameLayout(activity)
        activity.setContentView(root)
        try {
            val oldCredential = FrameLayout(activity)
            root.addView(oldCredential)
            val oldCover = checkNotNull(NativeEntryMotion.installFlutterReturnCover(oldCredential))
            NativeEntryMotion.revealFlutter(oldCover) // Queue the exact old frame.
            val public = plate(root)
            assertTrue(NativeEntryMotion.retireEntryReturnCover(oldCover, public))
            assertNull(oldCover.parent)
            assertFalse(NativeEntryMotion.retireEntryReturnCover(oldCover, public))
            val nextCredential = FrameLayout(activity)
            root.addView(nextCredential)
            val nextCover = checkNotNull(NativeEntryMotion.installFlutterReturnCover(nextCredential))
            assertFalse(NativeEntryMotion.retireEntryReturnCover(oldCover, public))
            assertFalse("A plate below a successor cannot adopt its cover", NativeEntryMotion.retireEntryReturnCover(nextCover, public))
            val otherRoot = FrameLayout(activity)
            root.addView(otherRoot)
            val foreignPlate = plate(otherRoot)
            assertFalse(NativeEntryMotion.retireEntryReturnCover(nextCover, foreignPlate))
            NativeEntryMotion.revealFlutter(oldCover)
            shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(500))
            assertSame(root, nextCover.parent)
            assertEquals(1f, nextCover.alpha)
        } finally { controller.pause().stop().destroy() }
    }
}
