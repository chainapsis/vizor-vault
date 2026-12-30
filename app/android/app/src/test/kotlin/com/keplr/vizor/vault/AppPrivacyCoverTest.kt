package com.keplr.vizor.vault

import android.app.Activity
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.LooperMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
@LooperMode(LooperMode.Mode.PAUSED)
class AppPrivacyCoverTest {
    @Test fun scanRetirementOmitsOnlyAnUncoveredInteractiveForegroundPlate() {
        Fixture().use { f ->
            val activity = testMainActivityController().get()
            fun field(name: String, value: Any?) = MainActivity::class.java.getDeclaredField(name)
                .apply { isAccessible = true }.set(activity, value)
            field("appPrivacyCover\$delegate", lazyOf(f.owner)); field("isForeground", true)
            // Robolectric has no native camera snapshot, which production treats
            // as a custody fault. Control just that input for both branches.
            val host = AndroidCameraSession::class.java.getDeclaredField("host")
                .apply { isAccessible = true }.get(activity.scanSession) as AndroidScanSession.Host
            var faulted = false
            val scan = AndroidScanSession(activity, object : AndroidScanSession.Host by host {
                override val custodyFault get() = faulted
            })
            val power = shadowOf(activity.getSystemService(android.os.PowerManager::class.java))
            power.setIsInteractive(true)
            shadowOf(activity.getSystemService(android.app.KeyguardManager::class.java)).setIsDeviceLocked(false)
            fun release() { assertEquals("released", f.owner.ready(f.engine, f.events.last()).fields()["status"]) }
            release(); scan.coverReviewDisplay(required = false)
            assertFalse(f.owner.held)
            faulted = true
            scan.coverReviewDisplay(required = false)
            assertTrue("Custody fault must protect even in the foreground", f.owner.held)
            faulted = false
            release()
            scan.coverReviewDisplay(required = true); assertTrue(f.owner.held)
            val held = f.events.last(); scan.coverReviewDisplay(required = false)
            assertTrue(f.owner.held)
            assertEquals("stale", f.owner.ready(f.engine, held).fields()["status"])
            release(); field("isForeground", false); scan.coverReviewDisplay(required = false)
            assertTrue(f.owner.held)
            release(); field("isForeground", true); power.setIsInteractive(false); scan.coverReviewDisplay(required = false)
            assertTrue(f.owner.held)
        }
    }

    private class Fixture(
        deferred: Boolean = false,
        initialFocus: Boolean = true,
        read: ((PrivacyInventory?) -> Unit) -> Unit = { it(PrivacyInventory.OCCUPIED) },
        onGuidance: () -> Unit = {},
    ) : AutoCloseable {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        val flutter = View(activity).apply { importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES }
        var osSafe = initialFocus
        var wordsSafe = true
        var nativeSurface: View? = null
        val events = mutableListOf<AppPrivacyTuple>()
        val engine = Any()
        val root get() = activity.findViewById<ViewGroup>(android.R.id.content)
        val owner: AppPrivacyCover
        init {
            activity.setContentView(flutter)
            owner = AppPrivacyCover(activity, { osSafe }, { wordsSafe }, { nativeSurface },
                showGuidance = onGuidance, driver = TestPrivacyDriver(deferred = deferred), readInitialInventory = read)
            owner.bind(engine, events::add)
            owner.attach(engine) {}
            shadowOf(Looper.getMainLooper()).idle()
        }
        override fun close() { owner.destroy(); controller.pause().stop().destroy() }
    }

    @Test fun firstFocusAndAttachInEitherOrderRequireObservationThenAnExactFreshFrame() {
        for (focused in listOf(false, true)) {
            val reads = mutableListOf<(PrivacyInventory?) -> Unit>()
            Fixture(deferred = true, initialFocus = focused, read = { reads.add(it) }).use { f ->
                val initial = f.events.single()
                assertEquals(if (focused) 1 else 0, reads.size)
                f.osSafe = true
                repeat(2) { f.owner.ensureInitialInventory() }
                assertEquals("unsafe", f.owner.ready(f.engine, initial).fields()["status"])
                assertTrue(f.owner.held)
                reads.single()(PrivacyInventory.EMPTY)
                assertEquals(AppPrivacyState.EMPTY, f.events.last().state)
                assertEquals("stale", f.owner.ready(f.engine, initial).fields()["status"])
                assertTrue(f.owner.held)
                assertEquals("released", f.owner.ready(f.engine, f.events.last()).fields()["status"])
                f.owner.ensureInitialInventory()
                assertEquals(1, reads.size)
            }
        }
    }

    @Test fun staleObservationCannotReplaceNewForegroundEngineOrOperationInventory() {
        val reads = mutableListOf<(PrivacyInventory?) -> Unit>()
        Fixture(deferred = true, read = { reads.add(it) }).use { f ->
            f.owner.protectForOsTransition()
            f.owner.ensureInitialInventory()
            reads[0](PrivacyInventory.EMPTY)
            assertEquals(AppPrivacyState.UNAVAILABLE, f.events.last().state)
            val next = Any()
            f.owner.detach(f.engine)
            f.owner.bind(next, f.events::add)
            f.owner.attach(next) {}
            shadowOf(Looper.getMainLooper()).idle()
            reads[1](PrivacyInventory.EMPTY)
            assertEquals(AppPrivacyState.UNAVAILABLE, f.events.last().state)
            f.owner.observeOperationSettlement(PrivacyInventory.OCCUPIED)
            val fresh = f.events.last()
            reads[2](PrivacyInventory.EMPTY)
            assertEquals(AppPrivacyState.LOCKED, fresh.state)
            assertEquals(fresh, f.events.last())
        }
    }

    @Test fun unavailableGuidanceDoesNotReleaseProtectionAndPendingLockIsNotGuidance() {
        var guidance = 0
        Fixture { guidance++ }.use { f ->
            f.owner.testNativeState(AppPrivacyState.LOCK_UNCONFIRMED)
            assertEquals(0, guidance)
            f.owner.testNativeState(AppPrivacyState.UNAVAILABLE)
            assertEquals(1, guidance)
            assertTrue(f.owner.held)
            assertEquals(2, f.root.childCount)
            assertTrue(f.activity.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE != 0)
        }
    }

    @Test fun attachmentReturnsBeforeItsEventAndOnlyMatchingSafeWindowCanReleaseTheSinglePlate() {
        Fixture().use { f ->
            assertTrue(f.activity.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE != 0)
            assertEquals(2, f.root.childCount)
            assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS, f.flutter.importantForAccessibility)
            f.events.clear()
            var attached = false
            f.owner.attach(f.engine) { attached = it === CredentialOperationReply.Attached }
            assertTrue(attached)
            assertTrue(f.events.isEmpty())
            shadowOf(Looper.getMainLooper()).idle()
            assertEquals("released", f.owner.ready(f.engine, f.events.single()).fields()["status"])
            assertEquals(1, f.root.childCount)
            assertFalse(f.owner.held)
            assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_YES, f.flutter.importantForAccessibility)
            assertEquals("released", f.owner.ready(f.engine, f.events.single()).fields()["status"])
            assertEquals(1, f.root.childCount)
        }
    }

    @Test fun staleEngineCannotRemoveTheSuccessorsPlateAndUnlockAddsNoNewCoverDependency() {
        Fixture().use { f ->
            f.owner.testNativeState(AppPrivacyState.LOCKED)
            val locked = f.events.last()
            assertEquals("released", f.owner.ready(f.engine, locked).fields()["status"])
            f.owner.testNativeState(AppPrivacyState.OPEN)
            val opened = f.events.last()
            assertEquals(locked.coverEpoch, opened.coverEpoch)
            assertEquals(locked.selectionEpoch, opened.selectionEpoch)
            assertEquals(1, f.root.childCount)
            f.owner.testNativeState(AppPrivacyState.OPEN) // Same-vault PIN session rotation.
            assertEquals(opened, f.events.last())
            val next = Any()
            f.owner.bind(next, f.events::add)
            f.owner.attach(next) {}
            shadowOf(Looper.getMainLooper()).idle()
            assertEquals(2, f.root.childCount)
            assertEquals("unsafe", f.owner.ready(f.engine, opened).fields()["status"])
            f.owner.detach(f.engine)
            assertEquals(2, f.root.childCount)
            assertEquals("released", f.owner.ready(next, f.events.last()).fields()["status"])
        }
    }

    @Test fun inactiveAndNativeWordConcealmentBothRemainRequiredAfterASafeReturn() {
        Fixture().use { f ->
            f.osSafe = false
            f.owner.protectForOsTransition()
            val inactive = f.events.last()
            assertEquals("unsafe", f.owner.ready(f.engine, inactive).fields()["status"])
            f.osSafe = true; f.wordsSafe = false
            f.owner.safeReturn()
            val resumed = f.events.last()
            assertTrue(resumed.coverEpoch > inactive.coverEpoch)
            assertEquals("stale", f.owner.ready(f.engine, inactive).fields()["status"])
            assertEquals("unsafe", f.owner.ready(f.engine, resumed).fields()["status"])
            f.wordsSafe = true
            f.owner.safeReturn()
            assertEquals("released", f.owner.ready(f.engine, f.events.last()).fields()["status"])
        }
    }

    @Test fun biometricInactiveThenAuthenticatedNativeWordsReleasesCoverWithoutExposingFlutterAccessibility() {
        Fixture().use { f ->
            f.owner.ready(f.engine, f.events.last())
            f.osSafe = false
            f.owner.protectForOsTransition()
            val prompt = f.events.last()
            assertEquals("unsafe", f.owner.ready(f.engine, prompt).fields()["status"])
            f.osSafe = true
            f.owner.safeReturn()
            f.wordsSafe = false
            val words = View(f.activity).apply {
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES
            }
            f.root.addView(words)
            f.nativeSurface = words
            f.owner.ensureProtected()
            assertEquals("unsafe", f.owner.ready(f.engine, f.events.last()).fields()["status"])
            // Native authentication/render readiness, with no Dart/native-word ACK.
            f.wordsSafe = true
            f.owner.reconsiderSafety()
            assertEquals("stale", f.owner.ready(f.engine, prompt).fields()["status"])
            assertEquals("released", f.owner.ready(f.engine, f.events.last()).fields()["status"])
            assertFalse(f.owner.held)
            assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_YES, words.importantForAccessibility)
            assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS, f.flutter.importantForAccessibility)
            // Actual native conceal/dismissal restores the pre-cover Flutter setting.
            f.root.removeView(words)
            f.nativeSurface = null
            f.owner.reconsiderSafety()
            assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_YES, f.flutter.importantForAccessibility)
            assertEquals(1, f.root.childCount)
        }
    }

    @Test fun firstContentReplacementCannotReleaseUnderAnEarlierFrameProof() {
        Fixture().use { f ->
            val before = f.events.last()
            f.activity.setContentView(View(f.activity))
            f.owner.ensureProtected()
            assertTrue(f.events.last().coverEpoch > before.coverEpoch)
            assertEquals("stale", f.owner.ready(f.engine, before).fields()["status"])
            assertEquals(2, f.root.childCount)
            assertEquals("released", f.owner.ready(f.engine, f.events.last()).fields()["status"])
        }
    }
}
