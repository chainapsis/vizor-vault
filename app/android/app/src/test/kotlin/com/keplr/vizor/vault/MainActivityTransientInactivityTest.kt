package com.keplr.vizor.vault

import android.content.Intent
import android.widget.FrameLayout
import java.lang.reflect.Proxy
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.Implementation
import org.robolectric.annotation.Implements
import org.robolectric.util.ReflectionHelpers

/**
 * Transient inactivity (onPause with the screen on and unlocked) keeps the signing
 * round, its scan and the extra-word entry behind the cover. onStop, screen-off and
 * device lock still retire them. Real Activity callbacks, without JNI or a device.
 */
@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35], shadows = [LifecycleResetTestBridge::class])
class MainActivityTransientInactivityTest {
    @org.junit.Before fun bindCurrentNativeBridgeShadow() {
        LifecycleResetTestBridge.__staticInitializer__()
        LifecycleResetTestBridge.resets = 0
        assertTrue(org.robolectric.shadow.api.Shadow.extract<Any>(NativeBridge) is LifecycleResetTestBridge)
    }
    private class Fixture {
        val id = "ab".repeat(32)
        val activity = testMainActivityController().get()
        val work = TestActivityPrivateWork(activity)
        val scheduler = RoundScheduler()
        val native = RoundNativeFake().apply { frameState = 1 }
        val gate = AndroidVaultStorageGate(); val owner = gate.reserveOwner()
        val cameras = get("cameraAdmissions") as CameraAdmissionRegistry
        val power = shadowOf(activity.getSystemService(android.os.PowerManager::class.java))
        val keyguard = shadowOf(activity.getSystemService(android.app.KeyguardManager::class.java))
        var awake = false
        val keepAwake = AndroidRequestKeepAwakeController(AndroidIdlePreferenceController({ awake }, { awake = it }, scheduler))
        val events = mutableListOf<Map<String, Any?>>()
        val rounds = AndroidSigningRoundAdapter(scheduler, native, RoundProtectedFake(native),
            { get("isForeground") as Boolean }, { cameras.beginScan(it, CameraPurpose.SHARED_SPEND) },
            { cameras.clearHandle(it)?.invoke() }, events::add, native::decode,
            beginKeepAwake = keepAwake::begin, endKeepAwake = { keepAwake.end(it) },
            ownerRetained = activity::signingOwnerRetained)
        val vault = AndroidVaultCoordinator({ error("No protected read") }, AndroidRustAdmission(), scheduler,
            Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader, arrayOf(VaultNativeSessions::class.java)) { _, method, sessionArguments ->
                // No hidden passphrase context is open in this fixture.
                if (method.name == "sessionTransition") testSessionReply(sessionArguments)
                else error("No native session")
            } as VaultNativeSessions, { owner }, {})

        init {
            activity.setContentView(FrameLayout(activity))
            power.setIsInteractive(true); keyguard.setIsDeviceLocked(false)
            assertTrue(AndroidAutoLock.deviceSafe(activity))
            activity.lifecycleWalletLock = { true }
            val shared = AndroidSharedSpendCoordinator(scheduler, RoundProtectedFake(native), { true }, { true }, {}, {})
            AndroidSharedSpendCoordinator::class.java.getDeclaredField("rounds").apply { isAccessible = true }.set(shared, rounds)
            set("sharedSpends\$delegate", lazyOf(shared))
            set("nativeVault\$delegate", lazyOf(vault))
            set("addressScans\$delegate", lazyOf(AndroidVaultAddressScan(vault, scheduler, { false }, { false },
                { error("No new scan") }, { error("No address classification") }, { false }, {}, { 0 }, { _, _ -> }, {}, { 2 }, TestPrivateWork(), { _ -> null })))
            set("requestKeepAwake\$delegate", lazyOf(keepAwake))
            val scopeKind = MainActivity::class.java.declaredClasses.single { it.simpleName == "ScopeKind" }
            val kind = scopeKind.enumConstants!!.single { (it as Enum<*>).name == "SHARED_SPEND" }
            val scopeType = MainActivity::class.java.declaredClasses.single { it.simpleName == "NativeScope" }
            set("nativeScope", scopeType.declaredConstructors.single().apply { isAccessible = true }.newInstance(kind, id, owner, 1L))
            set("isForeground", true)
        }
        fun get(name: String): Any? = MainActivity::class.java.getDeclaredField(name).apply { isAccessible = true }.get(activity)
        fun set(name: String, value: Any?) = MainActivity::class.java.getDeclaredField(name).apply { isAccessible = true }.set(activity, value)
        fun lifecycle(name: String) {
            if (name == "onPause") work.retire(PrivateWorkRetirement.INACTIVE)
            if (name == "onStop") work.retire(PrivateWorkRetirement.BACKGROUND)
            ReflectionHelpers.callInstanceMethod<Void>(activity, name); scheduler.drain()
        }
        fun scanning(): String {
            if (owner.privateWork == null) work.bind(RustPrivateWork.SIGNING_ROUND, owner) { rounds.interrupt() }
            return rounds.start(id).getOrThrow().handle
        }
        fun reviewed(): Map<String, Any?> {
            native.frameState = 3
            val alias = scanning()
            assertTrue(rounds.scanFrame(alias, byteArrayOf(1)).getOrThrow().complete)
            assertTrue(rounds.cameraStopped(alias))
            var result: Result<Map<String, Any?>>? = null
            rounds.acknowledgeHidden(id, alias) { result = it }
            scheduler.drain()
            return result!!.getOrThrow()
        }
    }

    @Test fun expiredReturnKeepsThePlateAndRefusesApprovalRedisplayAndFramesBeforeFenceDelivery() {
        for (published in listOf(false, true)) {
            val f = Fixture()
            val review = f.reviewed()
            fun approve(): Result<Map<String, Any?>> {
                var result: Result<Map<String, Any?>>? = null
                f.rounds.finish(f.id, review["reviewId"] as String, review["binding"] as String) { result = it }
                return checkNotNull(result)
            }
            val display = if (published) approve().getOrThrow()["displayId"] as String else null
            val privacy = ReflectionHelpers.callInstanceMethod<AppPrivacyCover>(f.activity, "getAppPrivacyCover")
            val engine = Any()
            val events = mutableListOf<AppPrivacyTuple>()
            privacy.bind(engine, events::add)
            privacy.attach(engine) { }
            shadowOf(android.os.Looper.getMainLooper()).idle()
            val queue = RoundScheduler()
            var expired = false
            val selection = f.activity.sessionSelection
            val lock = testAutoLockOwner(queue, selection) { event ->
                (expired && event == AutoLockEvent.ACTIVE).also {
                    if (it) { expired = false; f.work.retire(PrivateWorkRetirement.LOCK) }
                }
            }
            lock.attach(f.activity) { fail("Delivery must still be queued") }
            lock.start(f.activity)
            f.set("autoLockOwner", lock)
            f.lifecycle("onPause")
            // Keep the live display during grace. Only the return expires it.
            ReflectionHelpers.callInstanceMethod<Void>(f.activity, "onStop")
            assertTrue(f.rounds.hasSigningDisplay(f.id))
            expired = true
            lock.start(f.activity)
            // onStart reports the expiry before onResume can run its cleanup.
            assertEquals(1, queue.mains.size)
            assertFalse(lock.checkBeforeAdmission())
            assertTrue(privacy.held)
            assertNotEquals("released", privacy.ready(engine, events.last()).fields()["status"])
            assertTrue(privacy.held)
            assertTrue(f.rounds.hasOwner)
            assertFalse(f.rounds.hasSigningDisplay(f.id))
            // A late foreground observation cannot revive the retired ticket.
            f.set("isForeground", true)
            if (display == null) {
                assertEquals(VaultFailureCode.INACTIVE, (approve().exceptionOrNull() as VaultFailure).code)
                assertEquals(0, f.native.approvals)
            } else {
                assertTrue(f.rounds.redisplay(f.id).isFailure)
                var refused = false
                f.rounds.frame(f.id, display, 0, f.owner.acquireUse(), { true }) { refused = it.isFailure }
                assertTrue(refused)
                assertEquals(0, f.native.frameCalls)
            }
            f.set("isForeground", false)
            // The return itself starts the Lock and retires the display. Hold
            // the drain to show that neither waits for the queued delivery.
            f.activity.lifecycleWalletLock = { false }
            f.lifecycle("onResume")
            assertEquals(false, f.get("isForeground"))
            assertFalse(lock.checkBeforeAdmission())
            assertTrue(privacy.held)
            assertFalse(f.rounds.hasOwner)
            assertEquals(1, queue.mains.size)
            f.activity.lifecycleWalletLock = { true }
            awaitActivityLockWorker(f.activity)
            assertFalse(selection.isDraining())
            privacy.destroy()
        }
    }

    @Test fun transientPauseKeepsAMultiFrameScanAndResumeContinuesItsProgress() {
        val f = Fixture()
        val alias = f.scanning()
        assertTrue(f.awake)
        f.lifecycle("onPause")
        assertTrue(f.rounds.hasOwner)
        assertFalse("Keep-awake is revoked on any inactivity", f.awake)
        assertTrue("The retained scan keeps its camera admission", f.cameras.hasOwner)
        assertEquals(VaultFailureCode.INACTIVE,
            (f.rounds.scanFrame(alias, byteArrayOf(1)).exceptionOrNull() as VaultFailure).code)
        assertEquals(0, f.native.intakeFrames)
        f.lifecycle("onResume")
        assertTrue(f.rounds.hasOwner)
        assertTrue("Keep-awake returns for the live scan", f.awake)
        assertEquals("The retained round keeps its root, so nothing new starts",
            VaultFailureCode.BUSY, f.activity.admissionRefusal(Admit.START))
        assertNotNull(f.get("nativeScope"))
        assertTrue(f.owner.isCurrent)
        assertFalse(f.rounds.scanFrame(alias, byteArrayOf(2)).getOrThrow().complete)
        assertEquals(0, f.native.cancellations); assertEquals(0, f.native.terminals)
        assertTrue(f.events.none { it["phase"] == "error" || it["phase"] == "revoked" })
    }

    private class TorchRecorder : ScanCaptureResources {
        val calls = mutableListOf<String>()
        override fun stop(record: ScanCaptureRecord) {}
        override fun releasePresentation(record: ScanCaptureRecord) {}
        override fun pauseTorch() { calls += "pause" }
        override fun republishTorch() { calls += "republish" }
    }

    @Test fun transientPauseAndFocusLossTurnTheRetainedScanTorchOff() {
        val f = Fixture()
        val alias = f.scanning()
        val admission = f.cameras.reserve(5, alias)!!
        val torch = TorchRecorder()
        f.activity.scanSession.installTestCapture(ScanCaptureRecord(
            ScanCaptureSource(1, f.id, alias, admission.generation, admission), torch))
        f.lifecycle("onPause")
        assertTrue(f.cameras.hasOwner)
        assertEquals(listOf("pause"), torch.calls)
        f.lifecycle("onResume")
        assertEquals("The cover is still held; its release republishes", listOf("pause"), torch.calls)
        f.activity.onWindowFocusChanged(false)
        f.activity.onWindowFocusChanged(true)
        assertEquals(listOf("pause", "pause", "republish"), torch.calls)
    }

    @Test fun transientPauseKeepsTheImmutableReviewAndApprovalStillNeedsAFreshRequest() {
        val f = Fixture()
        val review = f.reviewed()
        f.lifecycle("onPause")
        assertTrue(f.rounds.hasOwner)
        f.lifecycle("onResume")
        assertEquals(0, f.native.approvals)
        var response: Result<Map<String, Any?>>? = null
        f.rounds.finish(f.id, review["reviewId"] as String, review["binding"] as String) { response = it }
        f.scheduler.drain()
        assertTrue(response!!.isSuccess)
        assertEquals(1, f.native.approvals)
        // A published response survives a second transient interval too.
        f.lifecycle("onPause")
        assertTrue(f.rounds.hasOwner); assertEquals(0, f.native.terminals)
        f.lifecycle("onResume")
        assertTrue(f.rounds.hasOwner)
        assertTrue(f.rounds.redisplay(f.id).isSuccess)
    }

    @Test fun aFinalFrameDuringTransientInactivityStillStopsItsCameraButNotAfterScreenOff() {
        val f = Fixture()
        f.native.frameState = 3
        val alias = f.scanning()
        val admission = f.cameras.reserve(5, alias)!!
        assertTrue(f.rounds.scanFrame(alias, byteArrayOf(1)).getOrThrow().complete)
        f.lifecycle("onPause")
        assertTrue(f.rounds.hasOwner)
        assertTrue(f.activity.acceptSharedSpendPreflight(admission))
        f.power.setIsInteractive(false)
        assertFalse(f.activity.acceptSharedSpendPreflight(admission))
    }

    @Test fun pauseThenStopRetiresTheRetainedRound() {
        val f = Fixture()
        f.reviewed()
        f.lifecycle("onPause")
        assertTrue(f.rounds.hasOwner)
        f.lifecycle("onStop")
        assertFalse(f.rounds.hasOwner)
        assertEquals(1, f.native.terminals)
    }

    @Test fun pauseWithTheScreenOffOrDeviceLockedTakesTheRetirePath() {
        for (locked in listOf(false, true)) {
            val f = Fixture()
            f.scanning()
            if (locked) f.keyguard.setIsDeviceLocked(true) else f.power.setIsInteractive(false)
            assertFalse(AndroidAutoLock.deviceSafe(f.activity))
            f.lifecycle("onPause")
            assertFalse(f.rounds.hasOwner)
            assertFalse(f.awake)
        }
    }

    @Test fun screenOffDuringATransientIntervalRetiresTheRetainedRound() {
        val f = Fixture()
        f.scanning()
        f.lifecycle("onPause")
        assertTrue(f.rounds.hasOwner)
        f.power.setIsInteractive(false)
        val receiver = f.get("screenOffReceiver") as android.content.BroadcastReceiver
        receiver.onReceive(f.activity, Intent(Intent.ACTION_SCREEN_OFF))
        f.scheduler.drain()
        assertFalse(f.rounds.hasOwner)
    }

    @Test fun transientPauseRevokesAnAccountQrDisclosure() {
        val f = Fixture()
        val sent = mutableListOf<io.flutter.plugin.common.MethodCall>()
        val messenger = object : io.flutter.plugin.common.BinaryMessenger {
            override fun send(channel: String, message: java.nio.ByteBuffer?) = send(channel, message, null)
            override fun send(channel: String, message: java.nio.ByteBuffer?, callback: io.flutter.plugin.common.BinaryMessenger.BinaryReply?) {
                sent += io.flutter.plugin.common.StandardMethodCodec.INSTANCE.decodeMethodCall(message!!.also { it.rewind() })
            }
            override fun setMessageHandler(channel: String, handler: io.flutter.plugin.common.BinaryMessenger.BinaryMessageHandler?) {}
        }
        f.set("accountChannel", io.flutter.plugin.common.MethodChannel(messenger, "test/account"))
        f.owner.close()
        f.set("nativeScope", null)
        val kind = MainActivity::class.java.declaredClasses.single { it.simpleName == "ScopeKind" }
        val scope = MainActivity::class.java.getDeclaredMethod("reserveScope", kind, String::class.java, Admit::class.java, Boolean::class.javaPrimitiveType)
            .apply { isAccessible = true }.invoke(f.activity, kind.enumConstants.single { it.toString() == "ACCOUNT" }, "ef".repeat(32), Admit.START, false)
        val root = scope.javaClass.getDeclaredField("owner").apply { isAccessible = true }
            .get(scope) as AndroidVaultStorageGate.Owner
        try {
            assertEquals(RustPrivateWork.CREDENTIAL, root.privateWork?.kind)
            // exportAccount promotes the credential parent immediately before disclosure.
            assertTrue(checkNotNull(root.privateWork).phase(PrivateWorkPhase.PRIVATE))
            f.set("accountDisplayId", "ef".repeat(32))
            f.lifecycle("onPause")
            val revoked = sent.single { it.method == "privacyRevoked" }
            assertEquals("account", revoked.argument<String>("kind"))
            assertEquals("ef".repeat(32), revoked.argument<String>("id"))
        } finally {
            // No export worker was started; settle the synthetic disclosure's exact root.
            MainActivity::class.java.getDeclaredMethod("finishScope", scope.javaClass,
                Boolean::class.javaPrimitiveType, kotlin.jvm.functions.Function0::class.java)
                .apply { isAccessible = true }.invoke(f.activity, scope, true, {})
            assertFalse(root.isCurrent)
            assertFalse(f.work.effects.hasWork)
        }
    }

    @Test fun transientPauseKeepsTheExtraWordEntryAndStopClosesIt() {
        val f = Fixture()
        f.set("nativeScope", null)
        val entry = ExtraWordInputOwner("cd".repeat(32), f.vault, { true }) {}
        f.work.bind(RustPrivateWork.CREDENTIAL, f.owner) { entry.close() }
        f.set("extraWordInput", entry)
        var token: Any? = null
        entry.begin { token = it["token"] }
        assertNotNull(token)
        f.lifecycle("onPause")
        assertTrue("Typed values are Flutter-owned; the entry capability survives", entry.hasWork)
        f.lifecycle("onResume")
        assertTrue(entry.hasWork)
        f.lifecycle("onPause")
        f.lifecycle("onStop")
        assertFalse(entry.hasWork)
        assertEquals("Idle cleanup uses the exact native reset once", 1, LifecycleResetTestBridge.resets)
        assertFalse("The idle reset must not poison process custody", AndroidVaultStorageGate.process.hasCleanupFault)
    }
}

/** Exact idle-reset reply for the no-JNI lifecycle and following addition fixtures. */
@Implements(value = NativeBridge::class, isInAndroidSdk = false)
class LifecycleResetTestBridge {
    @Implementation fun call(payload: ByteArray): ByteArray {
        check(payload.contentEquals("{\"op\":\"reset\"}".encodeToByteArray()))
        resets++
        return "{\"ok\":true}".encodeToByteArray()
    }
    companion object {
        var resets = 0
        @JvmStatic @Implementation fun __staticInitializer__() {
            val constructor = NativeBridge::class.java.getDeclaredConstructor().apply { isAccessible = true }
            ReflectionHelpers.setStaticField(NativeBridge::class.java, "INSTANCE", constructor.newInstance())
        }
    }
}
