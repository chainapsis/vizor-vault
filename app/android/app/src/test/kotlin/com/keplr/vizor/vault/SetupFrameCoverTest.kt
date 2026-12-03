package com.keplr.vizor.vault

import android.app.Activity
import android.view.View
import android.widget.FrameLayout
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class SetupFrameCoverTest {
    @Test fun failedSecretConcealmentKeepsAnOpaqueUnacknowledgeableCoverUntilCleanup() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        val root = FrameLayout(activity)
        val nativeChild = View(activity)
        root.addView(nativeChild)
        activity.setContentView(root)
        val cover = SetupFrameCover(root) { false }
        assertFalse(cover.secretChildDetached)
        assertFalse(cover.acknowledge())
        assertEquals(2, root.childCount)
        assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS, nativeChild.importantForAccessibility)
        root.removeView(nativeChild)
        cover.close()
        assertEquals(0, root.childCount)
        controller.pause().stop().destroy()
    }

    @Test fun exactFrameReleaseRemovesOnlyItsCoverAndRestoresAccessibility() {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        val root = FrameLayout(activity)
        val flutter = View(activity).apply { importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES }
        root.addView(flutter)
        activity.setContentView(root)
        val cover = SetupFrameCover(root)
        assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS, flutter.importantForAccessibility)
        assertEquals(2, root.childCount)
        assertTrue(cover.acknowledge())
        assertEquals(1, root.childCount)
        assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_YES, flutter.importantForAccessibility)
        val successor = View(activity)
        root.addView(successor)
        assertTrue(cover.acknowledge())
        cover.close()
        assertSame(root, successor.parent)
        controller.pause().stop().destroy()
    }

    @Test fun detachedCoverIsNotAnAcknowledgedFlutterFrame() {
        val activity = Robolectric.buildActivity(Activity::class.java).get()
        val root = FrameLayout(activity)
        val cover = SetupFrameCover(root)
        assertFalse(cover.acknowledge())
        assertEquals(1, root.childCount)
        cover.close()
        assertEquals(0, root.childCount)
    }
}
