package com.chainapsis.seal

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
        val activity = Robolectric.buildActivity(MainActivity::class.java, intent).get()
        assertNull(activity.getCachedEngineId())
        assertNull(activity.getCachedEngineGroupId())
        assertEquals("main", activity.getDartEntrypointFunctionName())
        assertNull(activity.getDartEntrypointLibraryUri())
        assertNull(activity.getDartEntrypointArgs())
        assertEquals("manifest_selected_assets", activity.getAppBundlePath())
        assertEquals("/", activity.getInitialRoute())
        assertEquals("opaque", activity.getBackgroundMode().name)
        assertEquals(0, activity.getFlutterShellArgs().toArray().size)
        assertFalse(activity.shouldHandleDeeplinking())
        assertTrue(activity.shouldDestroyEngineWithHost())
        assertTrue(activity.shouldRestoreAndSaveState())
    }

    @Test fun forwardedLauncherIntentHasNoExternalUriExtrasOrForeignFlags() {
        val component = ComponentName("com.chainapsis.seal", MainActivity::class.java.name)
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
        val activity = Robolectric.buildActivity(MainActivity::class.java).get()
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
        assertNull(Robolectric.buildActivity(MainActivity::class.java).get().onRetainNonConfigurationInstance())
    }

    @Test fun nonemptyInventoryDiscardsTheOldSetupNotice() {
        val activity = Robolectric.buildActivity(MainActivity::class.java).get()
        for (state in VaultInventoryState.entries.filter { it != VaultInventoryState.EMPTY }) {
            ReflectionHelpers.setField(activity, "pendingSetupInterruption", RecoverySetupInterruption.INTERRUPTED)
            assertFalse(activity.inventoryWithSetupInterruption(AndroidVaultInventory(state)).containsKey("setupInterruption"))
            assertNull(activity.onRetainNonConfigurationInstance())
        }
    }

    @Test fun passiveOccupiedInventoryRemainsALockedVersionOneObservation() {
        val activity = Robolectric.buildActivity(MainActivity::class.java).get()
        val locked = AndroidVaultInventory(
            VaultInventoryState.LOCKED,
            AndroidVaultProfile.STRONGBOX,
            recoveryEligible = true,
        )
        assertEquals(locked.wire(), activity.inventoryWithSetupInterruption(locked))
    }

    @Test fun lifecycleRetirementEventIsExactPositiveAndCredentialOverlaysDoNotStartIt() {
        val first = nextWalletSelectionRetiredEvent()
        val second = nextWalletSelectionRetiredEvent()
        assertEquals(setOf("version", "epoch"), first.keys)
        assertEquals(1, first["version"])
        assertTrue((first["epoch"] as Long) > 0)
        assertTrue((second["epoch"] as Long) > (first["epoch"] as Long))
        assertFalse(shouldLockWalletForLifecycle(credentialTransition = true, cameraPermissionTransition = false))
        assertFalse(shouldLockWalletForLifecycle(credentialTransition = false, cameraPermissionTransition = true))
        assertTrue(shouldLockWalletForLifecycle(credentialTransition = false, cameraPermissionTransition = false))
    }

    @Test fun expectedPermissionHintDoesNotExemptARealStopFromWalletLock() {
        val storage = AndroidVaultStorageGate()
        val permission = AndroidCameraPermissionGate(storage)
        val ticket = permission.reserve {}
        assertTrue(permission.arm(ticket.requestCode))
        assertTrue(permission.markLaunched(ticket.requestCode))
        assertTrue(permission.consumeExpectedUserLeaveHint())

        assertTrue(shouldLockWalletForLifecycle(
            credentialTransition = false,
            cameraPermissionTransition = false,
        ))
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

    @Test fun unlockSystemBackBackgroundsWithoutDeliveringACancelledEntry() {
        var backgrounds = 0
        var delivered: Map<String, Any>? = null

        dispatchWalletSystemBack(
            unlockVisible = true,
            background = { backgrounds++ },
            close = { delivered = VaultInspectContract.cancelled() },
        )

        assertEquals(1, backgrounds)
        assertNull(delivered)

        dispatchWalletSystemBack(
            unlockVisible = false,
            background = { fail("Setup and delete Back must keep their close behavior") },
            close = { delivered = VaultInspectContract.cancelled() },
        )
        assertEquals(VaultInspectContract.cancelled(), delivered)
    }

    @Test fun anotherNativeOperationDropsThePendingSetupNotice() {
        val activity = Robolectric.buildActivity(MainActivity::class.java).get()
        ReflectionHelpers.setField(activity, "pendingSetupInterruption", RecoverySetupInterruption.INTERRUPTED)
        val kind = MainActivity::class.java.declaredClasses.single { it.simpleName == "ScopeKind" }
        val network = kind.enumConstants!!.single { (it as Enum<*>).name == "NETWORK" }
        val reserve = MainActivity::class.java.getDeclaredMethod("reserveScope", kind, String::class.java, Boolean::class.javaPrimitiveType).apply { isAccessible = true }
        val scope = reserve.invoke(activity, network, "public-test-operation", false)
        try {
            assertNull(activity.onRetainNonConfigurationInstance())
        } finally {
            val owner = scope.javaClass.getDeclaredField("owner").apply { isAccessible = true }.get(scope) as AndroidVaultStorageGate.Owner
            owner.close()
            ReflectionHelpers.setField(activity, "nativeScope", null)
        }
    }

    @Test fun automaticResumeHousekeepingPreservesTheUnconsumedNotice() {
        val activity = Robolectric.buildActivity(MainActivity::class.java).get()
        ReflectionHelpers.setField(activity, "pendingSetupInterruption", RecoverySetupInterruption.INTERRUPTED)
        val kind = MainActivity::class.java.declaredClasses.single { it.simpleName == "ScopeKind" }
        val generic = kind.enumConstants!!.single { (it as Enum<*>).name == "GENERIC" }
        val reserve = MainActivity::class.java.getDeclaredMethod("reserveScope", kind, String::class.java, Boolean::class.javaPrimitiveType).apply { isAccessible = true }
        val scope = reserve.invoke(activity, generic, "automatic-resume-reset", true)
        try {
            assertSame(RecoverySetupInterruption.INTERRUPTED, activity.onRetainNonConfigurationInstance())
        } finally {
            val owner = scope.javaClass.getDeclaredField("owner").apply { isAccessible = true }.get(scope) as AndroidVaultStorageGate.Owner
            owner.close()
            ReflectionHelpers.setField(activity, "nativeScope", null)
        }
    }

}
