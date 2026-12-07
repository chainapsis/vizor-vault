package com.keplr.vizor.vault

import android.app.Activity
import android.graphics.Insets
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.WindowInsetsAnimation
import android.view.animation.LinearInterpolator
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.LooperMode
import org.robolectric.util.ReflectionHelpers

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [30, 35])
@LooperMode(LooperMode.Mode.PAUSED)
class KeyboardFrameTest {
    private class Messenger : BinaryMessenger {
        val calls = mutableListOf<MethodCall>()
        var handler: BinaryMessenger.BinaryMessageHandler? = null
        override fun send(channel: String, message: ByteBuffer?) = send(channel, message, null)
        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {
            assertEquals(KeyboardFrame.CHANNEL, channel)
            calls.add(StandardMethodCodec.INSTANCE.decodeMethodCall(checkNotNull(message).apply { flip() }))
        }
        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) {
            assertEquals(KeyboardFrame.CHANNEL, channel)
            this.handler = handler
        }
    }

    private class Reply : MethodChannel.Result {
        var succeeded = false
        var error: String? = null
        var unknown = false
        override fun success(result: Any?) { assertNull(result); succeeded = true }
        override fun error(code: String, message: String?, details: Any?) { error = code }
        override fun notImplemented() { unknown = true }
    }

    private class Fixture : AutoCloseable {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        val messenger = Messenger()
        val observer = KeyboardFrame(activity, messenger)
        init {
            shadowOf(Looper.getMainLooper()).idle()
            activity.resources.displayMetrics.density = 2f
        }
        fun apply(bottom: Int) {
            val insets = insets(bottom)
            val root = ReflectionHelpers.callInstanceMethod<Any>(activity.window.decorView, "getViewRootImpl")
            ReflectionHelpers.setField(root, "mLastWindowInsets", insets)
            assertEquals(bottom, observer.rootWindowInsets.getInsets(WindowInsets.Type.ime()).bottom)
            observer.dispatchApplyWindowInsets(insets)
        }
        fun attach(): Reply = Reply().also { observer.onMethodCall(MethodCall("attachKeyboardFrame", null), it) }
        fun frame(index: Int = messenger.calls.lastIndex): Map<*, *> {
            val call = messenger.calls[index]
            assertEquals("keyboardFrame", call.method)
            val map = call.arguments as Map<*, *>
            assertEquals(setOf("startInset", "endInset"), map.keys)
            for (value in map.values) assertTrue(value is Double && value.isFinite() && value >= 0)
            return map
        }
        fun expect(start: Double, end: Double) {
            assertEquals(mapOf("startInset" to start, "endInset" to end), frame())
        }
        override fun close() { observer.dispose(); controller.pause().stop().destroy() }
    }

    @Test fun attachRepliesBeforePublishingCurrentGeometryAndReattachReadsChangedWindow() {
        Fixture().use { f ->
            f.apply(600)
            assertTrue(f.messenger.calls.isEmpty())
            assertTrue(f.attach().succeeded)
            assertTrue(f.messenger.calls.isEmpty())
            shadowOf(Looper.getMainLooper()).idle()
            f.expect(300.0, 300.0)
            f.apply(0)
            f.expect(0.0, 0.0)
            val count = f.messenger.calls.size
            assertTrue(f.attach().succeeded)
            assertEquals(count, f.messenger.calls.size)
            shadowOf(Looper.getMainLooper()).idle()
            f.expect(0.0, 0.0)
        }
    }

    @Test fun showAndHideUseTargetBoundsBeforeFirstProgressInsteadOfAnInterpolatedHeight() {
        Fixture().use { f ->
            f.apply(0); f.attach(); shadowOf(Looper.getMainLooper()).idle()
            val show = animation()
            f.observer.dispatchWindowInsetsAnimationPrepare(show)
            f.apply(600)
            f.expect(0.0, 0.0) // The pre-animation target layout is not a settled frame.
            val bounds = bounds(0, 600)
            val forwarded = f.observer.dispatchWindowInsetsAnimationStart(show, bounds)
            assertEquals(bounds.lowerBound, forwarded.lowerBound)
            assertEquals(bounds.upperBound, forwarded.upperBound)
            f.expect(0.0, 300.0)
            val count = f.messenger.calls.size
            f.observer.dispatchWindowInsetsAnimationProgress(insets(20), listOf(show))
            assertEquals(count, f.messenger.calls.size)
            f.observer.dispatchWindowInsetsAnimationProgress(insets(600), listOf(show))
            f.observer.dispatchWindowInsetsAnimationEnd(show)
            f.expect(300.0, 300.0)

            val hide = animation()
            f.observer.dispatchWindowInsetsAnimationPrepare(hide)
            f.apply(0)
            f.observer.dispatchWindowInsetsAnimationStart(hide, bounds)
            f.expect(300.0, 0.0)
            f.observer.dispatchWindowInsetsAnimationProgress(insets(0), listOf(hide))
            f.observer.dispatchWindowInsetsAnimationEnd(hide)
            f.expect(0.0, 0.0)
        }
    }

    @Test fun visibleKeyboardResizePreservesNonzeroLowerBoundAndOtherInsetTypesDoNotPublish() {
        Fixture().use { f ->
            f.apply(600); f.attach(); shadowOf(Looper.getMainLooper()).idle()
            val shrink = animation()
            f.observer.dispatchWindowInsetsAnimationPrepare(shrink)
            f.apply(400)
            f.observer.dispatchWindowInsetsAnimationStart(shrink, bounds(400, 600))
            f.expect(300.0, 200.0)
            f.observer.dispatchWindowInsetsAnimationProgress(insets(400), listOf(shrink))
            f.observer.dispatchWindowInsetsAnimationEnd(shrink)
            val count = f.messenger.calls.size
            val bars = animation(WindowInsets.Type.statusBars())
            f.observer.dispatchWindowInsetsAnimationPrepare(bars)
            f.observer.dispatchWindowInsetsAnimationStart(bars, bounds(0, 24))
            f.observer.dispatchWindowInsetsAnimationProgress(insets(400), listOf(bars))
            f.observer.dispatchWindowInsetsAnimationEnd(bars)
            assertEquals(count, f.messenger.calls.size)
        }
    }

    @Test fun reattachDuringAnimationReportsActualProgressAndReplacementIgnoresOldEnd() {
        Fixture().use { f ->
            f.apply(0); f.attach(); shadowOf(Looper.getMainLooper()).idle()
            val show = animation()
            f.observer.dispatchWindowInsetsAnimationPrepare(show)
            f.apply(600)
            f.observer.dispatchWindowInsetsAnimationStart(show, bounds(0, 600))
            f.observer.dispatchWindowInsetsAnimationProgress(insets(200), listOf(show))
            f.attach(); shadowOf(Looper.getMainLooper()).idle()
            f.expect(100.0, 100.0)
            val hide = animation()
            f.observer.dispatchWindowInsetsAnimationPrepare(hide)
            f.apply(0)
            f.observer.dispatchWindowInsetsAnimationStart(hide, bounds(0, 600))
            f.expect(100.0, 0.0)
            val count = f.messenger.calls.size
            f.observer.dispatchWindowInsetsAnimationEnd(show)
            assertEquals(count, f.messenger.calls.size)
        }
    }

    @Test fun hidingImeStillReportsZeroWhenCombinedSystemBarBoundsHaveANonzeroLowerEdge() {
        Fixture().use { f ->
            f.apply(600); f.attach(); shadowOf(Looper.getMainLooper()).idle()
            val hide = animation(WindowInsets.Type.ime() or WindowInsets.Type.navigationBars())
            f.observer.dispatchWindowInsetsAnimationPrepare(hide)
            f.apply(0)
            f.observer.dispatchWindowInsetsAnimationStart(hide, bounds(24, 600))
            f.expect(300.0, 0.0)
        }
    }

    @Test fun disposalRemovesOnlyObserverAndFencesQueuedAttachAndLateCallbacks() {
        Fixture().use { f ->
            val decor = f.activity.window.decorView as ViewGroup
            val sibling = View(f.activity)
            decor.addView(sibling)
            f.apply(400); f.attach()
            val animation = animation()
            f.observer.dispatchWindowInsetsAnimationPrepare(animation)
            f.observer.dispose(); f.observer.dispose()
            shadowOf(Looper.getMainLooper()).idle()
            f.observer.dispatchWindowInsetsAnimationStart(animation, bounds(0, 400))
            f.observer.dispatchWindowInsetsAnimationProgress(insets(400), listOf(animation))
            f.observer.dispatchWindowInsetsAnimationEnd(animation)
            assertTrue(f.messenger.calls.isEmpty())
            assertNull(f.observer.parent)
            assertSame(decor, sibling.parent)
            assertNull(f.messenger.handler)
        }
    }

    @Test fun channelRejectsArgumentsAndUnknownMethodsAndNeverPublishesInvalidDensity() {
        Fixture().use { f ->
            for (arguments in listOf(true, 1, mapOf("version" to 1), emptyMap<String, Any>())) {
                val reply = Reply()
                f.observer.onMethodCall(MethodCall("attachKeyboardFrame", arguments), reply)
                assertEquals("invalid_argument", reply.error)
            }
            val unknown = Reply()
            f.observer.onMethodCall(MethodCall("dismiss", null), unknown)
            assertTrue(unknown.unknown)
            f.attach(); shadowOf(Looper.getMainLooper()).idle(); f.messenger.calls.clear()
            for (density in listOf(0f, -1f, Float.NaN, Float.POSITIVE_INFINITY)) {
                f.activity.resources.displayMetrics.density = density
                f.apply(600)
                assertTrue(f.messenger.calls.isEmpty())
            }
        }
    }

    companion object {
        private fun insets(bottom: Int): WindowInsets = WindowInsets.Builder()
            .setInsets(WindowInsets.Type.ime(), Insets.of(0, 0, 0, bottom))
            .setVisible(WindowInsets.Type.ime(), bottom > 0).build()
        private fun animation(type: Int = WindowInsets.Type.ime()) =
            WindowInsetsAnimation(type, LinearInterpolator(), 200)
        private fun bounds(lower: Int, upper: Int) = WindowInsetsAnimation.Bounds(
            Insets.of(0, 0, 0, lower), Insets.of(0, 0, 0, upper),
        )
    }
}
