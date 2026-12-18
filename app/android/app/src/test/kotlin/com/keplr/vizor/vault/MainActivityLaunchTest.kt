package com.keplr.vizor.vault

import android.content.ComponentName
import android.content.Intent
import android.net.Uri
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.loader.FlutterLoader
import org.junit.After
import org.junit.Before
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.util.ReflectionHelpers
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class MainActivityLaunchTest {
    private fun launchController(intent: Intent? = null): org.robolectric.android.controller.ActivityController<MainActivity> {
        val controller = testMainActivityController(intent)
        val sessions = java.lang.reflect.Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
            arrayOf(VaultNativeSessions::class.java)) { _, method, arguments ->
            check(method.name in sessionMethods)
            testSessionReply(arguments)
        } as VaultNativeSessions
        val coordinator = AndroidVaultCoordinator({ error("No protected storage") }, AndroidRustAdmission(),
            SystemVaultScheduler(), sessions, { error("No custody owner") }, {})
        ReflectionHelpers.setField(controller.get(), "nativeVault\$delegate", lazyOf(coordinator))
        val scans = ReflectionHelpers.getField<Lazy<AndroidVaultAddressScan>>(
            controller.get(), "addressScans\$delegate").value
        ReflectionHelpers.setField(scans, "work", object : PrivateWork {
            override val faulted = false
            override fun begin(): Long? = error("No native scan work")
            override fun phase(ticket: Long, phase: PrivateWorkPhase): Boolean = error("No native scan work")
            override fun retirement(ticket: Long): PrivateWorkRetirement = error("No native scan work")
            override fun retained(ticket: Long, facts: Int): Boolean = error("No native scan work")
            override fun end(ticket: Long) { error("No native scan work") }
            override fun fault() { error("No native scan work") }
        })
        return controller
    }

    @Before fun installManifestLoader() {
        val loader = object : FlutterLoader() {
            override fun findAppBundlePath(): String = "manifest_selected_assets"
        }
        FlutterInjector.reset()
        FlutterInjector.setInstance(FlutterInjector.Builder().setFlutterLoader(loader).build())
    }
    @After fun resetInjector() { FlutterInjector.reset() }
    @Test fun externalExtrasCannotSelectTheEngineEntrypointRouteOrWindow() {
        val intent = Intent(Intent.ACTION_RUN, Uri.parse("file:///untrusted/assets"))
            .putExtra("cached_engine_id", "missing-engine")
            .putExtra("cached_engine_group_id", "foreign-group")
            .putExtra("background_mode", "not-an-enum")
            .putExtra("dart_entrypoint", "foreignEntrypoint")
            .putExtra("dart_entrypoint_args", 42)
            .putExtra("route", "/external-route")
            .putExtra("destroy_engine_with_activity", false)
            .putExtra("enable_state_restoration", false)
            .putExtra("trace-startup", true)
        val activity = launchController(intent).get()
        assertNull(activity.getCachedEngineId())
        assertNull(activity.getCachedEngineGroupId())
        assertEquals("main", activity.getDartEntrypointFunctionName())
        assertNull(activity.getDartEntrypointLibraryUri())
        assertNull(activity.getDartEntrypointArgs())
        assertEquals("manifest_selected_assets", activity.getAppBundlePath())
        assertEquals("/", activity.getInitialRoute())
        assertEquals("opaque", activity.getBackgroundMode().name)
        assertTrue(activity.getFlutterEngineFlags().isEmpty())
        assertFalse(activity.shouldHandleDeeplinking())
        assertTrue(activity.shouldDestroyEngineWithHost())
        assertTrue(activity.shouldRestoreAndSaveState())
    }

    @Test fun forwardedLauncherIntentHasNoExternalUriExtrasOrForeignFlags() {
        val component = ComponentName("com.keplr.vizor.vault", MainActivity::class.java.name)
        val forwarded = vaultLauncherIntent(component)
        assertEquals(component, forwarded.component)
        assertEquals(Intent.ACTION_MAIN, forwarded.action)
        assertEquals(setOf(Intent.CATEGORY_LAUNCHER), forwarded.categories)
        assertNull(forwarded.data)
        assertNull(forwarded.extras)
        assertNull(forwarded.clipData)
        assertEquals(0, forwarded.flags)
    }
    @Test fun configurationNoticeIsRepeatedUntilExactAckThenAbsentFromRetention() {
        val activity = launchController().get()
        val empty = AndroidVaultInventory(VaultInventoryState.EMPTY)
        assertNull(activity.onRetainNonConfigurationInstance())
        ReflectionHelpers.setField(activity, "pendingSetupInterruption", RecoverySetupInterruption.INTERRUPTED)
        assertSame(RecoverySetupInterruption.INTERRUPTED, activity.onRetainNonConfigurationInstance())
        repeat(2) {
            assertEquals("vault_recovery_interrupted", activity.inventoryWithSetupInterruption(empty)["setupInterruption"])
        }
        val ack = mapOf("version" to 1, "code" to "vault_recovery_interrupted")
        for (invalid in listOf(null, emptyMap<String, Any>(), ack + ("version" to 1.0),
            ack + ("version" to 2), ack + ("code" to "vault_native"), ack + ("extra" to true))) {
            assertNull(activity.acknowledgeSetupInterruption(invalid))
            assertSame(RecoverySetupInterruption.INTERRUPTED, activity.onRetainNonConfigurationInstance())
        }
        assertEquals(mapOf("version" to 1, "status" to "acknowledged"), activity.acknowledgeSetupInterruption(ack))
        assertNull(activity.onRetainNonConfigurationInstance())
        assertFalse(activity.inventoryWithSetupInterruption(empty).containsKey("setupInterruption"))
        assertEquals(mapOf("version" to 1, "status" to "absent"), activity.acknowledgeSetupInterruption(ack))
        assertNull(launchController().get().onRetainNonConfigurationInstance())
    }

    @Test fun nonemptyInventoryDiscardsTheOldSetupNotice() {
        val activity = launchController().get()
        for (state in VaultInventoryState.entries.filter { it != VaultInventoryState.EMPTY }) {
            ReflectionHelpers.setField(activity, "pendingSetupInterruption", RecoverySetupInterruption.INTERRUPTED)
            assertFalse(activity.inventoryWithSetupInterruption(AndroidVaultInventory(state)).containsKey("setupInterruption"))
            assertNull(activity.onRetainNonConfigurationInstance())
        }
    }

    @Test fun passiveOccupiedInventoryRemainsALockedVersionOneObservation() {
        val activity = launchController().get()
        val locked = AndroidVaultInventory(
            VaultInventoryState.LOCKED,
            AndroidVaultProfile.STRONGBOX,
            recoveryEligible = true,
        )
        assertEquals(locked.wire(), activity.inventoryWithSetupInterruption(locked))
    }

    @Test fun projectionRetirementIsValueFreeAndUsesTheRustRevision() {
        val fields = SessionSnapshot(4, 0, 0, 7, 0uL, 0, 1).fields()
        assertEquals("7", fields["revision"])
        assertEquals("locking", fields["selection"])
        assertEquals(true, fields["lockFailed"])
        assertFalse(fields.containsKey("epoch"))
    }

    @Test fun explicitLockSettlesWithoutRetirementEventWhileLifecycleStillPublishesOne() {
        val activity = launchController().get()
        activity.setContentView(android.widget.FrameLayout(activity))
        ReflectionHelpers.setField(activity, "isForeground", true)
        val events = mutableListOf<String>()
        val messenger = object : io.flutter.plugin.common.BinaryMessenger {
            override fun send(channel: String, message: java.nio.ByteBuffer?) = send(channel, message, null)
            override fun send(channel: String, message: java.nio.ByteBuffer?, callback: io.flutter.plugin.common.BinaryMessenger.BinaryReply?) {
                val source = checkNotNull(message).duplicate().apply { flip() }
                events += io.flutter.plugin.common.StandardMethodCodec.INSTANCE.decodeMethodCall(source).method
            }
            override fun setMessageHandler(channel: String, handler: io.flutter.plugin.common.BinaryMessenger.BinaryMessageHandler?) = Unit
        }
        var revision = 0L
        activity.sessionPresentationDriver = object : SessionPresentationDriver {
            override fun snapshot(nativeFault: Boolean) = SessionSnapshot(
                if (TestSessionEnvironment.process.isDraining()) 4 else 1, 0,
                if (nativeFault) 1 else 0, ++revision, 0uL, 0, 0)
            override fun check(stage: Int, metadata: ByteArray): SessionContextCheck? = error("No data call")
        }
        val endpoint = object : CredentialOperationEndpoint {
            override fun receive(command: CredentialOperationCommand, completed: (CredentialOperationReply) -> Unit) = error("No secret call")
            override fun engineDetached() = Unit
            override fun transportFailed() = fail("Unexpected session delivery failure")
        }
        val transport = CredentialOperationChannel(messenger, endpoint, publishSessionState = { true }, sessionDeliveryFailed = {})
        ReflectionHelpers.setField(activity, "credentialOperationChannel", transport)

        activity.lifecycleWalletLock = { true }
        val values = mutableListOf<Any?>()
        val reply = object : io.flutter.plugin.common.MethodChannel.Result {
            override fun success(result: Any?) { values += result }
            override fun error(code: String, message: String?, details: Any?) = fail(code)
            override fun notImplemented() = fail("Expected Lock")
        }
        (activity.lifecycleHost as AndroidWalletSession).lockWallet(reply, publicFramePainted = false)
        settleLock()
        assertEquals(listOf(mapOf("version" to 1, "status" to "locked")), values)
        assertTrue(events.isEmpty())
        assertFalse(TestSessionEnvironment.process.isDraining())
        activity.lifecycleDriver.lockImmediately()
        settleLock()
        assertEquals(listOf("sessionState"), events)
        assertFalse(TestSessionEnvironment.process.isDraining())
        assertTrue(privacyCover(activity).held)
    }

    @Test fun aLockOutlivesItsActivityAndTheNextOneIsNotLockedAgain() {
        val first = launchController().get()
        first.setContentView(android.widget.FrameLayout(first))
        val release = java.util.concurrent.CountDownLatch(1)
        val steps = java.util.concurrent.atomic.AtomicInteger()
        first.lifecycleWalletLock = {
            steps.incrementAndGet()
            check(release.await(5, java.util.concurrent.TimeUnit.SECONDS))
            true
        }
        try {
            first.lifecycleDriver.lockImmediately()
            assertTrue(TestSessionEnvironment.process.isDraining())
            first.lifecycleDriver.detach(first.lifecycleHost)
        } finally { release.countDown() }
        settleLock()
        assertFalse("The drain needs no Activity", TestSessionEnvironment.process.isDraining())
        val next = launchController().get()
        next.setContentView(android.widget.FrameLayout(next))
        assertTrue(next.lifecycleDriver.active())
        settleLock()
        assertEquals(1, steps.get())
    }

    @Test @Config(shadows = [LockTestDictionaryBridge::class])
    fun persistentLifecycleLockFailurePublishesOnlyAGlobalFactAndPrivacyReadinessCannotClearTheFault() {
        assertFalse(TestSessionEnvironment.process.isDraining())
        val activity = launchController().get()
        activity.setContentView(android.widget.FrameLayout(activity))
        val coordinator = AndroidVaultCoordinator({ error("Guidance cannot access protected storage") },
            AndroidRustAdmission(), RoundScheduler(),
            java.lang.reflect.Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
                arrayOf(VaultNativeSessions::class.java)) { _, method, arguments ->
                if (method.name in sessionMethods) testSessionReply(arguments) else error("Guidance cannot open a native session")
            } as VaultNativeSessions, { error("Guidance cannot acquire a custody owner") }, {},
            nativeAccess = SyntheticVaultNative())
        ReflectionHelpers.setField(activity, "nativeVault\$delegate", lazyOf(coordinator))
        activity.lifecycleWalletLock = { null }
        ReflectionHelpers.setField(activity, "isForeground", false)
        val privacy = privacyCover(activity)
        val events = mutableListOf<AppPrivacyTuple>()
        val engine = Any()
        privacy.bind(engine, events::add)
        privacy.attach(engine) {}
        org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
        val initialEvents = events.size
        activity.lifecycleDriver.lockImmediately()
        settleLock()
        assertTrue(TestSessionEnvironment.process.isDraining())
        assertTrue(privacy.held)
        assertTrue("Retirement and its unchanged failure must both publish guidance", events.size >= initialEvents + 2)
        privacy.ready(engine, events.last())
        assertTrue("Pixel readiness cannot release native lock admission", TestSessionEnvironment.process.isDraining())
        activity.lifecycleWalletLock = { true }
        ReflectionHelpers.setField(activity, "isForeground", true)
        activity.lifecycleDriver.active()
        settleLock()
        assertFalse(TestSessionEnvironment.process.isDraining())
        assertEquals(AppPrivacyState.LOCKED, events.last().state)
    }

    private fun privacyCover(activity: MainActivity): AppPrivacyCover =
        ReflectionHelpers.getField<Lazy<AppPrivacyCover>>(activity, "appPrivacyCover\$delegate").value

    @Test fun cleanupFaultAfterCredentialSettlementInvalidatesEarlierOpenPrivacyReadiness() {
        val activity = launchController().get()
        activity.setContentView(android.widget.FrameLayout(activity))
        val privacy = privacyCover(activity)
        val engine = Any()
        val events = mutableListOf<AppPrivacyTuple>()
        privacy.bind(engine, events::add)
        privacy.attach(engine) {}
        org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
        privacy.testNativeState(AppPrivacyState.OPEN)
        val opened = events.last()
        ReflectionHelpers.setField(activity, "phraseFault", true)
        val result = MainActivity::class.java.getDeclaredMethod("readyAppPrivacy", Any::class.java, AppPrivacyTuple::class.java)
            .apply { isAccessible = true }.invoke(activity, engine, opened) as CredentialOperationReply
        assertEquals("stale", result.fields()["status"])
        assertEquals(AppPrivacyState.UNAVAILABLE, events.last().state)
        assertTrue(events.last().coverEpoch > opened.coverEpoch)
        assertTrue(privacy.held)
        assertTrue(ReflectionHelpers.getField<Boolean>(activity, "phraseFault"))
    }

    @Test fun expectedPermissionHintStillRetiresItsExactCustodyTicketOnBackground() {
        val storage = AndroidVaultStorageGate()
        val permission = AndroidCameraPermissionGate(storage)
        val ticket = permission.reserve {}
        assertTrue(permission.arm(ticket.requestCode))
        assertTrue(permission.markLaunched(ticket.requestCode))
        assertTrue(permission.consumeExpectedUserLeaveHint())

        permission.background()
        try {
            storage.reserveRemoval()
            fail("The OS permission callback still owns its exact custody ticket")
        } catch (failure: VaultFailure) {
            assertEquals(VaultFailureCode.BUSY, failure.code)
        }
        assertTrue(permission.complete(ticket.requestCode, false))
        storage.reserveRemoval().close()
    }

    @Test fun anotherNativeOperationDropsThePendingSetupNotice() {
        val activity = launchController().get()
        TestActivityPrivateWork(activity)
        ReflectionHelpers.setField(activity, "isForeground", true)
        ReflectionHelpers.setField(activity, "pendingSetupInterruption", RecoverySetupInterruption.INTERRUPTED)
        val kind = MainActivity::class.java.declaredClasses.single { it.simpleName == "ScopeKind" }
        val network = kind.enumConstants!!.single { (it as Enum<*>).name == "NETWORK" }
        val reserve = MainActivity::class.java.getDeclaredMethod("reserveScope", kind, String::class.java, Admit::class.java, Boolean::class.javaPrimitiveType).apply { isAccessible = true }
        val scope = reserve.invoke(activity, network, "public-test-operation", Admit.START, false)
        try {
            assertNull(activity.onRetainNonConfigurationInstance())
        } finally {
            val owner = scope.javaClass.getDeclaredField("owner").apply { isAccessible = true }.get(scope) as AndroidVaultStorageGate.Owner
            owner.close()
            ReflectionHelpers.setField(activity, "nativeScope", null)
        }
    }

    @Test fun automaticResumeHousekeepingPreservesTheUnconsumedNotice() {
        val activity = launchController().get()
        ReflectionHelpers.setField(activity, "pendingSetupInterruption", RecoverySetupInterruption.INTERRUPTED)
        val kind = MainActivity::class.java.declaredClasses.single { it.simpleName == "ScopeKind" }
        val generic = kind.enumConstants!!.single { (it as Enum<*>).name == "GENERIC" }
        val reserve = MainActivity::class.java.getDeclaredMethod("reserveScope", kind, String::class.java, Admit::class.java, Boolean::class.javaPrimitiveType).apply { isAccessible = true }
        val scope = reserve.invoke(activity, generic, "automatic-resume-reset", Admit.OWNED, true)
        try {
            assertSame(RecoverySetupInterruption.INTERRUPTED, activity.onRetainNonConfigurationInstance())
        } finally {
            val owner = scope.javaClass.getDeclaredField("owner").apply { isAccessible = true }.get(scope) as AndroidVaultStorageGate.Owner
            owner.close()
            ReflectionHelpers.setField(activity, "nativeScope", null)
        }
    }

}
