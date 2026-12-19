package com.keplr.vizor.vault

import android.os.Looper
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.lang.reflect.Proxy
import java.nio.ByteBuffer
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.TimeUnit
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import javax.crypto.Cipher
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

/** Synthetic OS/provider boundaries; no physical biometric or Keystore claim. */
@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35], shadows = [BiometricSettingsNativeBridge::class])
class MainActivityBiometricSettingsTest {
    @org.junit.Before fun bindCurrentNativeBridgeShadow() {
        // A cached Kotlin singleton can retain a different test class's native shadow.
        BiometricSettingsNativeBridge.__staticInitializer__()
        assertTrue(org.robolectric.shadow.api.Shadow.extract<Any>(NativeBridge) is BiometricSettingsNativeBridge)
    }

    internal class SettingsActivity : MainActivity() {
        var configured = false
        var session: Byte = 1
        var enrollments = 0
        var removals = 0
        var readbacks = 0
        var disableCalls = 0
        var releasesAtDisable = -1
        var ignoreDisable = false
        var afterDisable: () -> Unit = {}
        var enrollmentCurrent: (() -> Boolean)? = null
        var enrollmentResult: ((AndroidVaultBiometrics.Outcome) -> Unit)? = null
        var removalResult: ((AndroidVaultBiometrics.Outcome) -> Unit)? = null
        override fun currentBiometricSelection() = ByteArray(8) { session }
        override fun vaultBiometricsConfigured(walletId: ByteArray): Boolean { readbacks++; return configured }
        override fun disableVaultBiometrics(walletId: ByteArray) {
            disableCalls++
            releasesAtDisable = BiometricSettingsNativeBridge.authorizationReleases
            if (!ignoreDisable) configured = false
            afterDisable()
        }
        override fun enrollVaultBiometrics(binding: WalletCredentialBinding, current: () -> Boolean,
            completed: (AndroidVaultBiometrics.Outcome) -> Unit): AutoCloseable {
            enrollments++; enrollmentCurrent = current; enrollmentResult = completed
            return AutoCloseable { enrollmentResult = null }
        }
        override fun authenticateVaultBiometricsForRemoval(binding: WalletCredentialBinding,
            completed: (AndroidVaultBiometrics.Outcome) -> Unit): AutoCloseable {
            removals++; removalResult = completed
            return AutoCloseable { removalResult = null }
        }
    }

    private class Fixture(configured: Boolean, val method: WalletCredentialMethod = WalletCredentialMethod.PIN) : AutoCloseable {
        val activity = testMainActivityController(SettingsActivity::class.java).get()
        val root = FrameLayout(activity)
        val host: ViewGroup get() = activity.findViewById(android.R.id.content)
        val scheduler = RoundScheduler()
        val client = CredentialActivityTestClient(activity)
        val walletId = ByteArray(16) { 11 }
        val done = CountDownLatch(1)
        var value: Any? = null
        var error: String? = null
        var replies = 0
        var firstFactors = 0
        var factorCommits = 0
        var secondFactors = 0
        var mismatch = false
        var wrongBinding = false
        private val fonts = File.createTempFile("vault-biometric-settings-fonts-", ".apk")
        private val processGate = AndroidVaultStorageGate.process
        val coordinator: AndroidVaultCoordinator
        init {
            assertNotNull("The previous fixture must drain its process owner", processGate.observationTicket())
            BiometricSettingsNativeBridge.authorizationReleases = 0
            ZipOutputStream(fonts.outputStream()).use { zip ->
                for (name in listOf("Geist-Regular.ttf", "Geist-Medium.ttf", "Geist-SemiBold.ttf",
                    "GeistMono-Regular.ttf", "YoungSerif-Medium.ttf")) {
                    zip.putNextEntry(ZipEntry("assets/flutter_assets/assets/fonts/$name"))
                    File("../../assets/fonts/$name").inputStream().use { it.copyTo(zip) }; zip.closeEntry()
                }
            }
            activity.assets.javaClass.getMethod("addAssetPath", String::class.java).invoke(activity.assets, fonts.absolutePath)
            activity.setContentView(root)
            activity.configured = configured
            LockTestDictionaryBridge.selectedCredential = byteArrayOf(method.wire) + walletId
            field("isForeground", true)
            val action = object : VaultCredentialAction {
                override val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                override fun finish(authenticated: Cipher?, lifetime: AndroidVaultLifetime,
                    ticket: AndroidVaultLifetime.Ticket): ByteArray = error("Use the shared credential attempt path")
                override fun prepareFirstFactor(authenticated: Cipher?, lifetime: AndroidVaultLifetime,
                    ticket: AndroidVaultLifetime.Ticket): VaultCredentialAttempt {
                    lifetime.requireActive(ticket); firstFactors++
                    if (mismatch) throw VaultFailure(VaultFailureCode.PASSCODE_MISMATCH, waitMs = 60_000)
                    return object : VaultCredentialAttempt {
                        override val binding = WalletCredentialBinding(method,
                            if (wrongBinding) ByteArray(16) { 12 } else walletId.copyOf())
                        override fun commit(lifetime: AndroidVaultLifetime, ticket: AndroidVaultLifetime.Ticket): ByteArray {
                            lifetime.requireActive(ticket); factorCommits++
                            return ByteBuffer.allocate(44).putInt(0).putLong(0).put(ByteArray(32) { 9 }).array()
                        }
                        override fun close() = binding.close()
                    }
                }
                override fun close() = Unit
            }
            val store = Proxy.newProxyInstance(VaultProtectedStore::class.java.classLoader,
                arrayOf(VaultProtectedStore::class.java)) { _, called, arguments ->
                check(called.name == "prepareWalletAction"); assertEquals(3, arguments!![0]); action
            } as VaultProtectedStore
            val sessions = Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
                arrayOf(VaultNativeSessions::class.java)) { _, called, sessionArguments ->
                check(called.name in sessionMethods)
                testSessionReply(sessionArguments)
            } as VaultNativeSessions
            val biometric = object : WalletBiometricPresenter {
                override fun captureSigningAuthorization(): WalletSigningAuthorization = error("No signing policy bypass")
                override fun isConfigured(binding: WalletCredentialBinding) = true
                override fun present(binding: WalletCredentialBinding,
                    completed: (AndroidVaultBiometrics.Outcome) -> Unit): AutoCloseable {
                    secondFactors++; error("The unavailable removal factor must not be requested again")
                }
            }
            coordinator = AndroidVaultCoordinator({ store }, AndroidRustAdmission(), scheduler, sessions, {
                val scope = get("nativeScope") ?: error("Settings must own native exclusion")
                scope.javaClass.getDeclaredField("owner").apply { isAccessible = true }.get(scope) as AndroidVaultStorageGate.Owner
            }, {}, nativeAccess = SyntheticVaultNative(), biometricPresenter = biometric)
            field("nativeVault\$delegate", lazyOf(coordinator))
            scheduler.clock = android.os.SystemClock.elapsedRealtime(); coordinator.resume()
        }
        fun get(name: String): Any? = MainActivity::class.java.getDeclaredField(name).apply { isAccessible = true }.get(activity)
        fun field(name: String, value: Any) = MainActivity::class.java.getDeclaredField(name).apply { isAccessible = true }.set(activity, value)
        fun start() {
            val reply = object : MethodChannel.Result {
                override fun success(result: Any?) { value = result; replies++; done.countDown() }
                override fun error(code: String, message: String?, details: Any?) { error = code; replies++; done.countDown() }
                override fun notImplemented() = fail("Settings handler is required")
            }
            MainActivity::class.java.getDeclaredMethod("configureVaultBiometrics", MethodChannel.Result::class.java,
                WalletSigningPolicy::class.java).apply { isAccessible = true }.invoke(activity, client.start(reply), null)
        }
        fun await() {
            repeat(200) {
                scheduler.drain(); shadowOf(Looper.getMainLooper()).idle()
                if (done.await(10, TimeUnit.MILLISECONDS)) return
            }
            fail("Settings owner did not drain")
        }
        fun submit() {
            shadowOf(Looper.getMainLooper()).idle()
            assertNull(client.submit())
            shadowOf(Looper.getMainLooper()).idle()
            scheduler.drain()
            shadowOf(Looper.getMainLooper()).idle()
        }
        fun assertNoCredential() = assertNull(client.need)
        override fun close() {
            if (get("biometricConfiguration") != null) {
                client.revoke()
                MainActivity::class.java.getDeclaredMethod("cancelBiometricConfigurationForLifecycle")
                    .apply { isAccessible = true }.invoke(activity)
                await()
            }
            (get("probeExecutor") as ExecutorService).shutdown()
            assertNull(get("nativeScope"))
            assertFalse(processGate.hasForeignOwner(null))
            assertFalse(processGate.removalPending)
            // A fault stays latched throughout the tested process. Only after
            // exact owner drain does the next fixture model a new app process.
            ReflectionHelpers.setField(processGate, "fault", false)
            LockTestDictionaryBridge.selectedCredential = null; walletId.fill(0); check(fonts.delete())
        }
    }

    @Test fun enablingAndDisablingGoDirectlyToOsThenNativeReadbackWithoutAnyCredential() {
        for (method in WalletCredentialMethod.entries) for (configured in listOf(false, true)) Fixture(configured, method).use { f ->
            f.start(); f.assertNoCredential(); assertEquals(0, f.firstFactors); assertEquals(0, f.replies)
            assertNotNull(f.get("nativeScope"))
            if (configured) {
                assertEquals(1, f.activity.removals); assertEquals(0, f.activity.disableCalls)
                checkNotNull(f.activity.removalResult)(AndroidVaultBiometrics.Outcome.SUCCESS)
            } else {
                assertEquals(1, f.activity.enrollments); assertTrue(checkNotNull(f.activity.enrollmentCurrent)())
                f.activity.configured = true
                checkNotNull(f.activity.enrollmentResult)(AndroidVaultBiometrics.Outcome.SUCCESS)
            }
            f.await(); assertNull(f.error); assertEquals(mapOf("version" to 1, "status" to "configured"), f.value)
            assertEquals(!configured, f.activity.configured); assertTrue(f.activity.readbacks >= 2)
            assertEquals(0, f.firstFactors); assertEquals(1, f.replies); f.assertNoCredential()
            assertNull(f.get("nativeScope")); assertNull(f.get("biometricConfiguration"))
        }
    }

    @Test fun duplicateRemovalCompletionCannotReplaceAnAdmittedFallback() = Fixture(true).use { f ->
        f.start()
        val complete = checkNotNull(f.activity.removalResult)
        complete(AndroidVaultBiometrics.Outcome.UNAVAILABLE)
        complete(AndroidVaultBiometrics.Outcome.SUCCESS)
        assertEquals(0, f.replies)
        assertEquals(0, f.activity.disableCalls)
        assertTrue(f.activity.configured)
        f.submit()
        f.await()
        assertEquals(1, f.firstFactors)
        assertEquals(1, f.replies)
        assertEquals(1, f.activity.disableCalls)
        assertEquals(mapOf("version" to 1, "status" to "configured"), f.value)
        assertNull(f.get("nativeScope"))
    }

    @Test fun enrollmentNeverOffersRemovalFallback() {
        for (outcome in listOf(AndroidVaultBiometrics.Outcome.UNAVAILABLE,
                AndroidVaultBiometrics.Outcome.INVALIDATED)) Fixture(false).use { f ->
            f.start()
            checkNotNull(f.activity.enrollmentResult)(outcome)
            f.await()
            f.assertNoCredential()
            assertFalse(f.activity.configured)
            assertEquals(0, f.firstFactors)
            assertEquals(1, f.replies)
            assertEquals(mapOf("version" to 1, "status" to "cancelled"), f.value)
            assertNull(f.get("biometricConfiguration"))
        }
    }

    @Test fun cancellationNeverFallsBackOrChangesTheConfiguredFactor() {
        for (configured in listOf(false, true)) Fixture(configured).use { f ->
            f.start()
            checkNotNull(if (configured) f.activity.removalResult else f.activity.enrollmentResult)(AndroidVaultBiometrics.Outcome.CANCELLED)
            f.await(); f.assertNoCredential(); assertEquals(configured, f.activity.configured)
            assertEquals(0, f.firstFactors); assertEquals(mapOf("version" to 1, "status" to "cancelled"), f.value)
        }
    }

    @Test fun selectionChangeAfterVerifiedRemovalCannotReportCancellation() = Fixture(true).use { f ->
        f.start()
        f.activity.afterDisable = { f.activity.session = 2 }
        checkNotNull(f.activity.removalResult)(AndroidVaultBiometrics.Outcome.SUCCESS)
        f.await()
        assertNull(f.error)
        assertFalse(f.activity.configured)
        assertEquals(1, f.activity.disableCalls)
        assertEquals(mapOf("version" to 1, "status" to "configured"), f.value)
    }

    @Test fun changedSelectionCannotPublishOrTurnOffThePreviousVault() {
        for (configured in listOf(false, true)) Fixture(configured).use { f ->
            f.start(); f.activity.session = 2
            checkNotNull(if (configured) f.activity.removalResult else f.activity.enrollmentResult)(AndroidVaultBiometrics.Outcome.SUCCESS)
            f.await(); assertEquals(configured, f.activity.configured); f.assertNoCredential()
            assertEquals(mapOf("version" to 1, "status" to "cancelled"), f.value)
        }
    }

    @Test fun backgroundRevokesEnrollmentAndLateSuccessCannotReopenItsOwner() = Fixture(false).use { f ->
        f.start()
        val late = checkNotNull(f.activity.enrollmentResult)
        f.field("isForeground", false)
        MainActivity::class.java.getDeclaredMethod("cancelBiometricConfigurationForLifecycle")
            .apply { isAccessible = true }.invoke(f.activity)
        f.await(); assertFalse(checkNotNull(f.activity.enrollmentCurrent)())
        late(AndroidVaultBiometrics.Outcome.SUCCESS)
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(1, f.replies); assertFalse(f.activity.configured); f.assertNoCredential()
        assertNull(f.get("nativeScope")); assertNull(f.get("biometricConfiguration"))
    }

    @Test fun expiredOsAuthorizationCannotRemoveTheFactor() = Fixture(true).use { f ->
        f.start()
        val owner = checkNotNull(f.get("biometricConfiguration"))
        owner.javaClass.getDeclaredField("authorizationDeadline").apply { isAccessible = true }
            .set(owner, android.os.SystemClock.elapsedRealtime() - 1)
        checkNotNull(f.activity.removalResult)(AndroidVaultBiometrics.Outcome.SUCCESS)
        f.await(); assertTrue(f.activity.configured); assertEquals(0, f.activity.disableCalls)
        assertEquals(mapOf("version" to 1, "status" to "cancelled"), f.value)
    }

    @Test fun onlyUnavailableOrInvalidatedRemovalOffersTheSelectedCredentialWithoutRepeatingOs() {
        for (method in WalletCredentialMethod.entries) for (outcome in listOf(
            AndroidVaultBiometrics.Outcome.UNAVAILABLE, AndroidVaultBiometrics.Outcome.INVALIDATED)) Fixture(true, method).use { f ->
            f.start()
            val owner = checkNotNull(f.get("biometricConfiguration"))
            val deadline = owner.javaClass.getDeclaredField("authorizationDeadline").apply { isAccessible = true }
            val originalDeadline = deadline.get(owner)
            checkNotNull(f.activity.removalResult)(outcome)
            assertEquals("Fallback must not renew the admitted deadline", originalDeadline, deadline.get(owner))
            assertTrue(f.activity.configured); assertEquals(0, f.replies); assertEquals(0, f.firstFactors)
            f.submit(); f.await(); assertNull(f.error)
            assertEquals(1, f.firstFactors); assertEquals(1, f.factorCommits); assertEquals(0, f.secondFactors)
            assertEquals(1, BiometricSettingsNativeBridge.authorizationReleases)
            assertEquals("The credential authorization must retire before factor mutation", 1, f.activity.releasesAtDisable)
            assertFalse(f.activity.configured); assertEquals(mapOf("version" to 1, "status" to "configured"), f.value)
        }
    }

    @Test fun fallbackCredentialMismatchRetainsTheFactorAndTheSharedAttemptFeedback() = Fixture(true).use { f ->
        f.mismatch = true; f.start(); checkNotNull(f.activity.removalResult)(AndroidVaultBiometrics.Outcome.UNAVAILABLE)
        f.submit(); assertTrue(f.activity.configured); assertEquals(1, f.firstFactors); assertEquals(0, f.factorCommits)
        assertEquals(0, f.replies); assertEquals(0, f.secondFactors)
        assertEquals("mismatch", f.client.need?.get("feedback"))
        assertTrue((f.client.need?.get("remainingDelayMs") as Long) > 0)
    }

    @Test fun mismatchedFallbackVaultCannotCommitRemoval() = Fixture(true).use { f ->
        f.wrongBinding = true; f.start(); checkNotNull(f.activity.removalResult)(AndroidVaultBiometrics.Outcome.INVALIDATED)
        f.submit(); f.await(); assertTrue(f.activity.configured); assertEquals(0, f.factorCommits)
        assertEquals(mapOf("version" to 1, "status" to "cancelled"), f.value)
    }

    @Test fun failedNativeReadbackCannotAcknowledgeTheSwitch() = Fixture(true).use { f ->
        f.activity.ignoreDisable = true; f.start(); checkNotNull(f.activity.removalResult)(AndroidVaultBiometrics.Outcome.SUCCESS)
        f.await(); assertEquals("vault_storage", f.error); assertTrue(f.activity.configured); f.assertNoCredential()
        assertTrue(AndroidVaultStorageGate.process.hasCleanupFault)
    }

    @Test fun coordinatorRejectsRemovalFallbackForEveryOtherBiometricOutcome() = Fixture(true).use { f ->
        for (outcome in AndroidVaultBiometrics.Outcome.entries.filter { it !in setOf(
            AndroidVaultBiometrics.Outcome.UNAVAILABLE, AndroidVaultBiometrics.Outcome.INVALIDATED) }) {
            WalletCredentialBinding(f.method, f.walletId.copyOf()).use { binding ->
                var refusal: VaultFailureCode? = null
                val passcode = "123456".encodeToByteArray()
                try {
                    assertFalse(f.coordinator.authorizeBiometricRemovalFallback(binding, outcome, passcode,
                        f.scheduler.now() + 120_000) { refusal = (it.exceptionOrNull() as? VaultFailure)?.code })
                } finally { passcode.fill(0) }
                assertEquals(VaultFailureCode.INVALID_INPUT, refusal)
                assertEquals(0, f.firstFactors); assertEquals(0, f.factorCommits)
                assertTrue(f.activity.configured); assertNull(f.get("nativeScope"))
            }
        }
    }

    companion object {
        private fun all(view: View): List<View> = listOf(view) + if (view is ViewGroup)
            (0 until view.childCount).flatMap { all(view.getChildAt(it)) } else emptyList()
    }
}

/** Checks the real wallet command framing at the synthetic JNI boundary. */
@Implements(NativeBridge::class, isInAndroidSdk = false)
class BiometricSettingsNativeBridge {
    @Implementation fun walletCall(command: Int, input: ByteBuffer, length: Int): ByteArray {
        if (command != 10) return LockTestDictionaryBridge().walletCall(command, input, length)
        check(input.isDirect && length == 64)
        val source = input.duplicate()
        repeat(6) { check(source.int == 0) }
        check(source.int == 32)
        val authorization = ByteArray(32).also(source::get)
        try { check(authorization.all { it == 9.toByte() }) }
        finally { authorization.fill(0) }
        check(source.int == 0 && !source.hasRemaining())
        authorizationReleases++
        return ByteBuffer.allocate(61).putInt(0).putInt(0).putLong(0).put(ByteArray(32))
            .putInt(0).putInt(0).putInt(1).put(WalletSettlementResult.UNKNOWN_HANDLE.toByte()).array()
    }
    @Implementation fun vaultDictionary(): ByteArray = SyntheticRecoveryNative().dictionary()
    companion object {
        var authorizationReleases = 0
        @JvmStatic @Implementation fun __staticInitializer__() = LockTestDictionaryBridge.__staticInitializer__()
    }
}
