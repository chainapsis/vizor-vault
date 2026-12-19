package com.keplr.vizor.vault

import android.os.Looper
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

import android.content.BroadcastReceiver
import android.content.Intent
import android.view.View
import android.view.ViewGroup
import android.widget.EditText
import android.widget.FrameLayout
import java.io.File
import java.lang.reflect.Proxy
import java.nio.ByteBuffer
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import javax.crypto.Cipher
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.Implementation
import org.robolectric.annotation.Implements
import org.robolectric.util.ReflectionHelpers

private class LifecycleCredentialBackend : NativeCredentialBackend {
    private val lock = Any()
    private var snap = NativeCredentialSnapshot(0, 0, 0, 0)
    private var prompt = NativeCredentialPrompt(
        CredentialPurpose.UNLOCK, CredentialMethod.PIN, CredentialFeedback.NONE, 0,
    )
    @Volatile var onCancel: (Long) -> Unit = {}
    var startAction: Int = CredentialAction.PROMPT
    var probeEntered: CountDownLatch? = null
    var probeRelease: CountDownLatch? = null
    var cancels = 0
        private set

    override fun begin(
        ticket: Long, kind: Int, purpose: Int, parent: Long, method: Int,
        intent: ByteArray, session: ByteArray, nowMs: Long, facts: Int,
        expectedPolicy: Int, clock: ByteArray,
    ): LifecycleResult {
        synchronized(lock) {
            snap = NativeCredentialSnapshot(ticket, startAction, 1, CredentialOutcome.NONE)
            prompt = NativeCredentialPrompt(purpose,
                if (method == CredentialMethod.PASSWORD) CredentialMethod.PASSWORD else CredentialMethod.PIN,
                CredentialFeedback.NONE, 0)
        }
        return LifecycleResult()
    }
    override fun submit(ticket: Long, token: ByteArray, nowMs: Long) =
        LifecycleResult(reply = CredentialOutcome.STALE_OPERATION)
    override fun probe(ticket: Long, credential: ByteBuffer, credentialLength: Int,
        candidate: ByteBuffer, candidateLength: Int, nowMs: Long): LifecycleResult {
        probeEntered?.countDown()
        probeRelease?.await(5, TimeUnit.SECONDS)
        return LifecycleResult()
    }
    override fun work(ticket: Long) =
        NativeCredentialWork(VaultStatusCode.OK, CredentialWork.NONE, 0, 1, ByteArray(7))
    override fun workDone(ticket: Long, work: Int, status: Int, revision: Int,
        bytes: ByteArray, nowMs: Long) = LifecycleResult(reply = CredentialOutcome.INVALID_REQUEST)
    override fun promptDone(ticket: Long, reason: Int, nowMs: Long) = LifecycleResult()
    override fun biometricDone(ticket: Long, revision: Int, outcome: Int, nowMs: Long) =
        LifecycleResult(reply = CredentialOutcome.INVALID_REQUEST)
    override fun step(ticket: Long, nowMs: Long) =
        LifecycleResult(reply = CredentialOutcome.INVALID_REQUEST)
    override fun ackAction(ticket: Long, revision: Int, nowMs: Long): LifecycleResult {
        synchronized(lock) {
            if (snap.ticket == ticket && snap.revision == revision) snap = snap.copy(action = 0)
        }
        return LifecycleResult()
    }
    override fun cancel(ticket: Long, reason: Int, nowMs: Long): LifecycleResult {
        synchronized(lock) {
            if (snap.ticket != ticket || snap.outcome != CredentialOutcome.NONE) return LifecycleResult()
            snap = snap.copy(action = 0, revision = snap.revision + 1,
                outcome = CredentialOutcome.CANCELLED)
            cancels++
        }
        onCancel(ticket)
        return LifecycleResult(effects = LifecycleEffect.CREDENTIAL_CHANGED)
    }
    override fun snapshot(ticket: Long) = synchronized(lock) { snap }
    override fun prompt(ticket: Long) = synchronized(lock) { prompt }
    override fun token(ticket: Long) = ByteArray(32) { 1 }
    override fun takeGrant(ticket: Long, nowMs: Long): Pair<Int, ByteArray?> = 2 to null
}

/** Synthetic component views/packets and credential entry; no JNI or physical lock evidence. */
@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35], shadows = [LockTestDictionaryBridge::class])
class MainActivitySecretLockTest {
    @org.junit.Before fun bindCurrentNativeBridgeShadow() {
        // A cached Kotlin singleton can retain a different test class's native shadow.
        LockTestDictionaryBridge.__staticInitializer__()
        LockTestDictionaryBridge.resets = 0
        assertTrue(org.robolectric.shadow.api.Shadow.extract<Any>(NativeBridge) is LockTestDictionaryBridge)
    }

    private fun set(activity: MainActivity, field: String, value: Any) {
        MainActivity::class.java.getDeclaredField(field).apply { isAccessible = true }.set(activity, value)
    }
    private fun descendants(view: View): List<View> = listOf(view) +
        if (view is ViewGroup) (0 until view.childCount).flatMap { descendants(view.getChildAt(it)) } else emptyList()

    private fun await(latch: CountDownLatch) {
        repeat(200) {
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            if (latch.await(10, TimeUnit.MILLISECONDS)) return
        }
        fail("Timed out waiting for the biometric configuration result")
    }

    private class Fixture(activityClass: Class<out MainActivity> = MainActivity::class.java) {
        private val controller = testMainActivityController(activityClass)
        val activity = controller.get()
        val work = TestActivityPrivateWork(activity)
        val parent = FrameLayout(activity)
        val scheduler = RoundScheduler()
        val coordinator = AndroidVaultCoordinator({ error("No protected storage") }, AndroidRustAdmission(),
            scheduler, Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
                arrayOf(VaultNativeSessions::class.java)) { _, method, sessionArguments ->
                    if (method.name in sessionMethods) testSessionReply(sessionArguments, { body -> scheduler.main(body) })
                    else error("No native session")
                } as VaultNativeSessions,
            { error("No custody owner") }, {})
        init {
            val fonts = File.createTempFile("vault-lock-test-fonts-", ".apk")
            ZipOutputStream(fonts.outputStream()).use { zip ->
                for (name in listOf("Geist-Regular.ttf", "Geist-Medium.ttf", "Geist-SemiBold.ttf",
                    "GeistMono-Regular.ttf", "YoungSerif-Medium.ttf")) {
                    zip.putNextEntry(ZipEntry("assets/flutter_assets/assets/fonts/$name"))
                    File("../../assets/fonts/$name").inputStream().use { it.copyTo(zip) }
                    zip.closeEntry()
                }
            }
            check((activity.assets.javaClass.getMethod("addAssetPath", String::class.java)
                .invoke(activity.assets, fonts.absolutePath) as Int) != 0)
            activity.setContentView(parent)
            MainActivity::class.java.getDeclaredField("isForeground").apply { isAccessible = true }.setBoolean(activity, true)
            MainActivity::class.java.getDeclaredField("nativeVault\$delegate")
                .apply { isAccessible = true }.set(activity, lazyOf(coordinator))
            // This fixture has no JNI. Inject the address owner's Rust boundary
            // too; an unimplemented workFaults call must not invent a fault here.
            val addresses = idleAddressScans(scheduler)
            MainActivity::class.java.getDeclaredField("addressScans\$delegate")
                .apply { isAccessible = true }.set(activity, lazyOf(addresses))
            assertFalse("The injected native boundary starts healthy", addresses.hasCleanupFault)
            org.robolectric.Shadows.shadowOf(activity.getSystemService(android.os.PowerManager::class.java)).setIsInteractive(true)
            org.robolectric.Shadows.shadowOf(activity.getSystemService(android.app.KeyguardManager::class.java)).setIsDeviceLocked(false)
            activity.lifecycleDriver.start(activity.lifecycleHost)
        }
        fun reserveScope(kindName: String, id: String): Any {
            val kind = MainActivity::class.java.declaredClasses.single { it.simpleName == "ScopeKind" }
            return MainActivity::class.java.getDeclaredMethod("reserveScope", kind, String::class.java,
                Admit::class.java, Boolean::class.javaPrimitiveType).apply { isAccessible = true }
                .invoke(activity, kind.enumConstants.single { it.toString() == kindName }, id, Admit.START, false)
        }
        fun finishScope(scope: Any) {
            MainActivity::class.java.getDeclaredMethod("finishScope", scope.javaClass,
                Boolean::class.javaPrimitiveType, kotlin.jvm.functions.Function0::class.java)
                .apply { isAccessible = true }.invoke(activity, scope, true, {})
        }
        fun root(scope: Any) = scope.javaClass.getDeclaredField("owner")
            .apply { isAccessible = true }.get(scope) as AndroidVaultStorageGate.Owner
        fun lifecycle(name: String) {
            work.retire(if (name == "onStop") PrivateWorkRetirement.BACKGROUND else PrivateWorkRetirement.INACTIVE)
            ReflectionHelpers.callInstanceMethod<Void>(activity, name)
        }
        fun lock() {
            val receiver = MainActivity::class.java.getDeclaredField("screenOffReceiver")
                .apply { isAccessible = true }.get(activity) as BroadcastReceiver
            receiver.onReceive(activity, Intent(Intent.ACTION_SCREEN_OFF))
        }
        fun showWindow() { controller.visible() }
        fun showRecovery(overlay: AndroidRecoveryOwner, checkedSetup: CheckedRecoverySetup) {
            // Credential transitions wait for a drawn frame on an attached window.
            controller.visible()
            checkedSetup.present(overlay, parent)
        }
    }

    private fun setImeVisible(activity: MainActivity, visible: Boolean) {
        val decor = activity.window.decorView
        val root = ReflectionHelpers.callInstanceMethod<Any>(decor, "getViewRootImpl")
        ReflectionHelpers.setField(root, "mLastWindowInsets", android.view.WindowInsets.Builder()
            .setInsets(android.view.WindowInsets.Type.ime(), android.graphics.Insets.of(0, 0, 0, if (visible) 320 else 0))
            .setVisible(android.view.WindowInsets.Type.ime(), visible).build())
        assertEquals(visible, decor.rootWindowInsets.isVisible(android.view.WindowInsets.Type.ime()))
    }

    @Test @Config(sdk = [32], shadows = [RecoveryFlutterBackShadow::class])
    @Suppress("DEPRECATION")
    fun recoveryBackHidesImeBeforeForwardingToFlutter() {
        val f = Fixture(); f.showWindow()
        RecoveryFlutterBackShadow.forwarded = 0
        setImeVisible(f.activity, true)
        f.activity.onBackPressed()
        assertEquals(0, RecoveryFlutterBackShadow.forwarded)
        setImeVisible(f.activity, false)
        f.activity.onBackPressed()
        assertEquals(1, RecoveryFlutterBackShadow.forwarded)
    }



    @Test fun restoreInputWakeHoldReturnsOnlyForTheSameLiveFocusedInput() {
        for (prior in listOf(false, true)) {
            val f = Fixture()
            val flag = android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
            if (prior) f.activity.window.addFlags(flag)
            fun awake() = f.activity.window.attributes.flags and flag != 0
            val idle = MainActivity::class.java.getDeclaredField("idlePreferences")
                .apply { isAccessible = true }.get(f.activity) as AndroidIdlePreferenceController
            val parent = SetupFlowOwner(testSetupPrivateWork(), "ab".repeat(32), "Biometrics",
                AndroidVaultBiometrics.Availability.NO_HARDWARE, { _, _ -> }, {},
                mode = AndroidRecoverySession.Mode.RESTORE)
            parent.continueFlow(SetupFlowRequest(parent.id, parent.generation, 1,
                method = WalletCredentialMethod.PIN)) {}
            val checked = CheckedRecoverySetup()
            var sessions = 0
            val overlay = AndroidRecoveryOwner(f.work.effects, f.activity,
                { sessions++; AndroidRecoverySession(SyntheticRecoveryNative(), { 100L }, AndroidRecoverySession.Mode.RESTORE) },
                AndroidVaultProfile.TEE, checked.coordinator, mode = AndroidRecoverySession.Mode.RESTORE,
                safe = { true }, publicPhase = { phase -> parent.publishPublic(phase) }) {}
            try {
                f.showRecovery(overlay, checked)
                set(f.activity, "setupFlow", parent)
                set(f.activity, "recoveryOwner", overlay)
                assertTrue(overlay.restoreInputActive)
                idle.beginSecret(parent)
                assertTrue(awake())
                f.activity.onWindowFocusChanged(false)
                assertEquals("Focus loss restores the previous OS policy", prior, awake())
                assertTrue(overlay.restoreInputActive)
                set(f.activity, "isForeground", false)
                f.activity.onWindowFocusChanged(true)
                assertEquals("Focus without foreground cannot acquire a hold", prior, awake())
                set(f.activity, "isForeground", true)
                f.activity.onWindowFocusChanged(true)
                val liveReturnAwake = awake()
                assertEquals(1, sessions)
                overlay.close()
                parent.finish(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
                idle.endSecret(parent)
                f.activity.onWindowFocusChanged(true)
                assertEquals("A retired input cannot acquire a hold", prior, awake())
                assertTrue("Safe focused return must reacquire the live input hold", liveReturnAwake)
            } finally {
                overlay.close()
                parent.finish(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
                idle.endSecret(parent)
                checked.close()
            }
        }
    }

    @Test fun screenOffReleasesQrAndScanWakeGrantsWithoutActivityPause() {
        val f = Fixture()
        val idle = MainActivity::class.java.getDeclaredField("idlePreferences")
            .apply { isAccessible = true }.get(f.activity) as AndroidIdlePreferenceController
        val request = AndroidRequestKeepAwakeController(idle)
        MainActivity::class.java.getDeclaredField("requestKeepAwake\$delegate")
            .apply { isAccessible = true }.set(f.activity, lazyOf(request))
        val qr = QrPresentationController(AndroidWindowQrPresentationEffects(f.activity.window, idle)) { QrDisplay.SHOW }
        MainActivity::class.java.getDeclaredField("qrPresentation\$delegate")
            .apply { isAccessible = true }.set(f.activity, lazyOf(qr))
        assertTrue(request.begin("public-scan"))
        assertTrue(qr.begin("public-response", QrDisplay.RESPONSE))
        assertTrue(f.activity.window.attributes.flags and android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON != 0)
        f.lock()
        assertFalse(f.activity.window.attributes.flags and android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON != 0)
        assertFalse(request.end("public-scan"))
        assertFalse(qr.end("public-response"))
    }

    @Test @Config(sdk = [32], shadows = [RecoveryFlutterBackShadow::class]) fun legacyBackForwardsCredentialNavigationWithoutCancellingItsNativeOwner() {
        val f = Fixture()
        val walletId = ByteArray(16) { (it + 1).toByte() }
        val binding = WalletCredentialBinding(WalletCredentialMethod.PIN, walletId.copyOf())
        val delivered = CountDownLatch(1)
        var value: Any? = null
        var error: String? = null
        val result = object : io.flutter.plugin.common.MethodChannel.Result {
            override fun success(result: Any?) { value = result; delivered.countDown() }
            override fun error(code: String, message: String?, details: Any?) {
                error = code
                delivered.countDown()
            }
            override fun notImplemented() = fail("Biometric configuration channel must exist")
        }
        val owner = BiometricConfigurationOwner<Any>(result, binding, true)
        set(f.activity, "isForeground", true)
        set(f.activity, "biometricConfiguration", owner)

        RecoveryFlutterBackShadow.forwarded = 0
        f.activity.onBackPressed()
        assertEquals(1, RecoveryFlutterBackShadow.forwarded)
        assertEquals(1L, delivered.count)
        MainActivity::class.java.getDeclaredMethod("cancelBiometricConfigurationForLifecycle")
            .apply { isAccessible = true }.invoke(f.activity)
        await(delivered)

        assertNull(error)
        assertEquals(mapOf("version" to 1, "status" to "cancelled"), value)
        assertTrue(binding.walletId.all { it == 0.toByte() })
        assertNull(MainActivity::class.java.getDeclaredField("biometricConfiguration")
            .apply { isAccessible = true }.get(f.activity))
        assertFalse(f.activity.isFinishing)
    }

    @Test @Config(sdk = [31, 32], shadows = [RecoveryFlutterBackShadow::class])
    fun legacyBackForwardsEveryDetachedPublicBackupPhaseToFlutter() {
        for (phase in listOf(SetupBackupPhase.INTRODUCTION, SetupBackupPhase.CONFIRMED, SetupBackupPhase.EXHAUSTED)) {
            val f = Fixture()
            val native = SyntheticRecoveryNative()
            val checkedSetup = CheckedRecoverySetup()
            val session by lazy {
                AndroidRecoverySession(native, { 100L }, AndroidRecoverySession.Mode.CREATE).also { session ->
                    if (phase != SetupBackupPhase.INTRODUCTION) {
                        session.startQuiz()
                        repeat(if (phase == SetupBackupPhase.CONFIRMED) 24 else 3) {
                            session.chooseQuiz(session.quizGeneration, if (phase == SetupBackupPhase.CONFIRMED) 0 else 1)
                        }
                    }
                }
            }
            lateinit var overlay: AndroidRecoveryOwner
            overlay = AndroidRecoveryOwner(f.work.effects, f.activity, { session }, AndroidVaultProfile.TEE, checkedSetup.coordinator,
                mode = AndroidRecoverySession.Mode.CREATE, safe = { true },
                publicPhase = { actual ->
                    assertEquals(phase, actual)
                    assertTrue(overlay.detachForPublic())
                }) {}
            try {
                f.showRecovery(overlay, checkedSetup)
                set(f.activity, "recoveryOwner", overlay)
                assertTrue(overlay.isPubliclyDetached)
                RecoveryFlutterBackShadow.forwarded = 0
                f.activity.onBackPressed()
                assertEquals(1, RecoveryFlutterBackShadow.forwarded)
                assertEquals(0, native.aborts)
            } finally { overlay.close(); checkedSetup.close() }
        }
    }

    @Test @Config(sdk = [31, 32], shadows = [RecoveryFlutterBackShadow::class])
    fun wordDisplayBackLeavesSynchronousDisposalAndNavigationToFlutter() {
        val f = Fixture()
        val request = WordDisplayRequest("4".repeat(64))
        val engine = Any()
        var cancellations = 0
        val display = WordDisplayOwner(f.work.effects, request, engine, { null }, { error("No read requested") },
            { _, done -> cancellations++; done(true) }, {})
        set(f.activity, "wordDisplay", display)
        try {
            RecoveryFlutterBackShadow.forwarded = 0
            f.activity.onBackPressed()
            assertEquals(1, RecoveryFlutterBackShadow.forwarded)
            assertEquals(0, cancellations)
            assertFalse(display.isTerminal)
        } finally { display.close(WordDisplayEnd.CANCELLED) }
    }

    @Test @Config(sdk = [31, 32], shadows = [RecoveryFlutterBackShadow::class])
    fun legacyBackStillBlocksPublicSavingAndLetsAttachedRecoveryConsumeBack() {
        val f = Fixture()
        val owner = SetupFlowOwner(testSetupPrivateWork(), "ab".repeat(32), "Biometrics", AndroidVaultBiometrics.Availability.NO_HARDWARE,
            { _, _ -> }, {})
        val request = SetupFlowRequest(owner.id, owner.generation, 1,
            method = WalletCredentialMethod.PIN)
        owner.continueFlow(request) {}
        owner.publishPublic(SetupBackupPhase.SAVING)
        set(f.activity, "setupFlow", owner)
        RecoveryFlutterBackShadow.forwarded = 0
        f.activity.onBackPressed()
        assertEquals(0, RecoveryFlutterBackShadow.forwarded)
        assertTrue(owner.isSaving)

        owner.finish(Result.success(Unit))
        val native = SyntheticRecoveryNative()
        val checkedSetup = CheckedRecoverySetup()
        val session by lazy { AndroidRecoverySession(native, { 100L }, AndroidRecoverySession.Mode.RESTORE) }
        val overlay = AndroidRecoveryOwner(f.work.effects, f.activity, { session }, AndroidVaultProfile.TEE, checkedSetup.coordinator,
            mode = AndroidRecoverySession.Mode.RESTORE, safe = { true },
            publicPhase = { phase -> assertEquals(SetupBackupPhase.RESTORE_INPUT, phase) }) {}
        f.showRecovery(overlay, checkedSetup)
        set(f.activity, "recoveryOwner", overlay)
        f.activity.onBackPressed()
        assertEquals(1, RecoveryFlutterBackShadow.forwarded)
        assertEquals(AndroidRecoverySession.Phase.ENTERING, session.phase)
        assertEquals(0, native.creates)
        assertEquals("An empty restore editor has no custody token to abort", 0, native.aborts)
        overlay.close()
        checkedSetup.close()
    }

    @Test fun signingPolicySaveWithEnrolledBiometricCancellationDoesNotWritePolicy() {
        for (method in WalletCredentialMethod.entries) {
            val f = Fixture()
            val walletId = ByteArray(16) { (it + 1).toByte() }
            val identity = byteArrayOf(method.wire) + walletId
            LockTestDictionaryBridge.selectedCredential = identity.copyOf()
            val directory = f.activity.noBackupFilesDir.toPath().resolve("vault-biometric-v1")
            java.nio.file.Files.createDirectories(directory)
            val marker = directory.resolve(walletId.joinToString("") { "%02x".format(it.toInt() and 255) })
            val enrolled = ByteBuffer.allocate(78).put(3).put(WalletSigningPolicy.CREDENTIAL_THEN_BIOMETRICS.wire)
                .put(ByteArray(16) { 7 }).put(ByteArray(12) { 8 }).put(ByteArray(48) { 9 }).array()
            java.nio.file.Files.write(marker, enrolled)
            val gate = AndroidVaultStorageGate()
            val owner = gate.reserveOwner()
            var firstFactors = 0
            var commits = 0
            var attemptsClosed = 0
            var preparedClosed = 0
            var biometricPresentations = 0
            var biometricResult: ((AndroidVaultBiometrics.Outcome) -> Unit)? = null
            val action = object : VaultCredentialAction {
                override val cipher: Cipher = Cipher.getInstance("AES/GCM/NoPadding")
                override fun finish(authenticated: Cipher?, lifetime: AndroidVaultLifetime,
                    ticket: AndroidVaultLifetime.Ticket): ByteArray = error("Must prepare before enrolled BIO")
                override fun prepareFirstFactor(authenticated: Cipher?, lifetime: AndroidVaultLifetime,
                    ticket: AndroidVaultLifetime.Ticket): VaultCredentialAttempt {
                    lifetime.requireActive(ticket)
                    firstFactors++
                    return object : VaultCredentialAttempt {
                        override val binding = WalletCredentialBinding(method, walletId.copyOf())
                        override fun commit(lifetime: AndroidVaultLifetime,
                            ticket: AndroidVaultLifetime.Ticket): ByteArray {
                            commits++
                            error("BIO cancellation must never commit credential authorization")
                        }
                        override fun close() { attemptsClosed++; binding.close() }
                    }
                }
                override fun close() { preparedClosed++ }
            }
            val store = Proxy.newProxyInstance(VaultProtectedStore::class.java.classLoader,
                arrayOf(VaultProtectedStore::class.java)) { _, called, arguments ->
                check(called.name == "prepareWalletAction")
                assertEquals(3, arguments!![0])
                assertArrayEquals(if (method == WalletCredentialMethod.PIN) "123456".encodeToByteArray()
                    else "PublicFixture1!".encodeToByteArray(), arguments[1] as ByteArray)
                action
            } as VaultProtectedStore
            val sessions = Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
                arrayOf(VaultNativeSessions::class.java)) { _, called, sessionArguments ->
                check(called.name in sessionMethods)
                testSessionReply(sessionArguments)
            } as VaultNativeSessions
            val biometric = object : WalletBiometricPresenter {
                override fun captureSigningAuthorization(): WalletSigningAuthorization =
                    error("Settings authorization must ignore the signing factor policy")
                override fun isConfigured(binding: WalletCredentialBinding): Boolean {
                    assertEquals(method, binding.method)
                    assertArrayEquals(walletId, binding.walletId)
                    return AndroidVaultBiometrics.isConfigured(f.activity, binding.walletId)
                }
                override fun present(binding: WalletCredentialBinding,
                    completed: (AndroidVaultBiometrics.Outcome) -> Unit): AutoCloseable {
                    biometricPresentations++
                    biometricResult = completed
                    return AutoCloseable { biometricResult = null }
                }
            }
            val coordinator = AndroidVaultCoordinator({ store }, AndroidRustAdmission(), f.scheduler,
                sessions, { owner }, {}, nativeAccess = SyntheticVaultNative(), biometricPresenter = biometric)
            set(f.activity, "nativeVault\$delegate", lazyOf(coordinator))
            set(f.activity, "isForeground", true)
            f.scheduler.clock = android.os.SystemClock.elapsedRealtime()
            coordinator.resume()
            var value: Any? = null
            var error: String? = null
            var replies = 0
            val delivered = CountDownLatch(1)
            val reply = object : io.flutter.plugin.common.MethodChannel.Result {
                override fun success(result: Any?) { value = result; replies++; delivered.countDown() }
                override fun error(code: String, message: String?, details: Any?) {
                    error = code; replies++; delivered.countDown()
                }
                override fun notImplemented() = fail("Signing policy Save handler must exist")
            }
            try {
                val client = CredentialActivityTestClient(f.activity)
                MainActivity::class.java.getDeclaredMethod("configureVaultBiometrics",
                    io.flutter.plugin.common.MethodChannel.Result::class.java, WalletSigningPolicy::class.java)
                    .apply { isAccessible = true }.invoke(f.activity, client.start(reply), WalletSigningPolicy.CREDENTIAL)
                org.robolectric.Shadows.shadowOf(Looper.getMainLooper()).idle()
                assertNotNull("Expected admitted credential; error=$error replies=$replies", client.need)
                assertNull(client.submit())
                org.robolectric.Shadows.shadowOf(Looper.getMainLooper()).idle()
                f.scheduler.drain()
                org.robolectric.Shadows.shadowOf(Looper.getMainLooper()).idle()
                assertEquals(1, firstFactors)
                assertEquals(1, biometricPresentations)
                assertNotNull(biometricResult)
                assertEquals(0, commits)
                assertEquals(0, replies)
                checkNotNull(biometricResult).invoke(AndroidVaultBiometrics.Outcome.CANCELLED)
                f.scheduler.drain()
                await(delivered)
                assertNull(error)
                assertEquals(mapOf("version" to 1, "status" to "cancelled"), value)
                assertEquals(1, replies)
                assertEquals(0, commits)
                assertEquals(1, attemptsClosed)
                assertEquals(1, preparedClosed)
                assertArrayEquals(enrolled, java.nio.file.Files.readAllBytes(marker))
                assertFalse(java.nio.file.Files.exists(marker.resolveSibling(marker.fileName.toString() + ".new")))
                assertEquals(WalletSigningPolicy.CREDENTIAL_THEN_BIOMETRICS to true,
                    AndroidVaultBiometrics.signingSettings(f.activity, walletId))
                assertNull(MainActivity::class.java.getDeclaredField("biometricConfiguration")
                    .apply { isAccessible = true }.get(f.activity))
                assertFalse(coordinator.isBusy)
                assertFalse(coordinator.hasCleanupFault)
            } finally {
                coordinator.cancel()
                f.scheduler.drain()
                owner.close()
                java.nio.file.Files.deleteIfExists(marker)
                LockTestDictionaryBridge.selectedCredential?.fill(0)
                LockTestDictionaryBridge.selectedCredential = null
            }
        }
    }

    @Test fun lockedWalletFlowStartsWithPinAndLocalChoiceAddsNoNativeNavigation() {
        val f = Fixture()
        LockTestDictionaryBridge.selectedCredential = byteArrayOf(1) + ByteArray(16) { 7 }
        var completions = 0
        val driver = CredentialOperationTestDriver()
        val flow = AndroidWalletFlow(f.activity, f.coordinator,
            java.util.concurrent.Executor { it.run() }, driver.operation, driver.owner) {
            driver.complete(it); completions++
        }
        driver.cancelParent = flow::close
        fun drain() = repeat(3) {
            f.scheduler.drain()
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
        }
        try {
            flow.present(); drain()
            assertEquals("current", driver.fields["purpose"])
            assertEquals("pin", driver.fields["method"])
            assertEquals(1, driver.steps.size)
            assertEquals(0, completions)
        } finally {
            flow.close(); drain()
            LockTestDictionaryBridge.selectedCredential?.fill(0)
            LockTestDictionaryBridge.selectedCredential = null
        }
        assertEquals(1, completions)
    }

    @Test fun expiredCredentialOwnerCompletesTheNativeFlowWithoutLeavingInputOrAnOwner() {
        val f = Fixture()
        LockTestDictionaryBridge.selectedCredential = byteArrayOf(1) + ByteArray(16) { 7 }
        var completions = 0
        var failure: VaultFailure? = null
        val driver = CredentialOperationTestDriver().apply { current = false }
        val flow = AndroidWalletFlow(f.activity, f.coordinator,
            java.util.concurrent.Executor { it.run() }, driver.operation, driver.owner) {
            driver.complete(it); completions++
            failure = it.exceptionOrNull() as? VaultFailure
        }
        flow.present()
        org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
        assertEquals(1, completions)
        assertEquals(VaultFailureCode.EXPIRED, failure?.code)
        assertFalse(f.coordinator.isBusy)
        assertTrue(driver.steps.none { it is CredentialOperationStep.Need })
        flow.close()
        assertEquals(1, completions)
        LockTestDictionaryBridge.selectedCredential?.fill(0)
        LockTestDictionaryBridge.selectedCredential = null
    }

    @Test fun oldCredentialRetryBindsOnlyItsSuccessfulGrantDeadlineThroughSetAndConfirm() =
        checkRetainedCredentialCheckpoint(stop = false, resume = false)

    @Test fun temporaryInactivePreservesTheOriginalCheckpointForFreshChild() =
        checkRetainedCredentialCheckpoint(stop = false)

    @Test fun actualStopCancelsTheRetainedCheckpointAfterInactiveAndFreshChildResume() =
        checkRetainedCredentialCheckpoint(stop = true)

    @Test fun engineDetachCancelsTheRetainedCheckpointWithoutALiveCredentialChild() =
        checkRetainedCredentialCheckpoint(stop = false, resume = false, engineBoundary = "detach")

    @Test fun engineReplacementCannotReuseTheOldRetainedCredentialGrant() =
        checkRetainedCredentialCheckpoint(stop = false, resume = false, engineBoundary = "replace")

    private fun checkRetainedCredentialCheckpoint(stop: Boolean, resume: Boolean = true, engineBoundary: String? = null) {
        val f = Fixture()
        val engine = engineIdentity()
        set(f.activity, "credentialFlutterEngine", engine)
        // No unrelated generic Rust session exists in this synthetic phrase/credential fixture.
        set(f.activity, "phraseStarting", true)
        org.robolectric.Shadows.shadowOf(f.activity.getSystemService(android.os.PowerManager::class.java)).setIsInteractive(true)
        org.robolectric.Shadows.shadowOf(f.activity.getSystemService(android.app.KeyguardManager::class.java)).setIsDeviceLocked(false)
        val gate = AndroidVaultStorageGate()
        val owner = gate.reserveOwner()
        val walletId = ByteArray(16) { 7 }
        val presentation = ByteArray(149).apply {
            val name = "Public fixture".encodeToByteArray()
            ByteBuffer.wrap(this).putShort(name.size.toShort()).put(name)
            this[131] = 1
            for (index in 141..148) this[index] = 1
        }
        LockTestDictionaryBridge.selectedCredential = byteArrayOf(1) + walletId
        LockTestDictionaryBridge.selectedPresentation = presentation
        var attempts = 0
        var acceptedDeadline: Long? = null
        val kinds = mutableListOf<Int>()
        val action = object : VaultCredentialAction {
            override val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            override fun finish(authenticated: Cipher?, lifetime: AndroidVaultLifetime,
                ticket: AndroidVaultLifetime.Ticket): ByteArray = error("Credential action must use its native attempt")
            override fun prepareFirstFactor(authenticated: Cipher?, lifetime: AndroidVaultLifetime,
                ticket: AndroidVaultLifetime.Ticket): VaultCredentialAttempt {
                lifetime.requireActive(ticket)
                if (++attempts == 1) throw VaultFailure(VaultFailureCode.PASSCODE_MISMATCH)
                return object : VaultCredentialAttempt {
                    override val binding = WalletCredentialBinding(WalletCredentialMethod.PIN, walletId.copyOf())
                    override fun commit(lifetime: AndroidVaultLifetime, ticket: AndroidVaultLifetime.Ticket): ByteArray {
                        lifetime.requireActive(ticket)
                        acceptedDeadline = ticket.deadline
                        return ByteBuffer.allocate(44).putInt(0).putLong(0).put(ByteArray(32) { 9 }).array()
                    }
                    override fun close() = binding.close()
                }
            }
            override fun close() = Unit
        }
        val store = Proxy.newProxyInstance(VaultProtectedStore::class.java.classLoader,
            arrayOf(VaultProtectedStore::class.java)) { _, method, arguments ->
            check(method.name == "prepareWalletAction")
            kinds += arguments!![0] as Int
            action
        } as VaultProtectedStore
        val sessions = Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
            arrayOf(VaultNativeSessions::class.java)) { _, method, sessionArguments ->
            check(method.name in sessionMethods)
            testSessionReply(sessionArguments)
        } as VaultNativeSessions
        val scheduler = object : VaultScheduler by f.scheduler {
            override fun now() = android.os.SystemClock.elapsedRealtime()
        }
        val coordinator = AndroidVaultCoordinator({ store }, AndroidRustAdmission(), scheduler,
            sessions, { owner }, {}, nativeAccess = SyntheticVaultNative())
        val renderer = CredentialOperationTestDriver()
        var completions = 0
        var terminal: Result<Unit>? = null
        val flow = AndroidWalletFlow(f.activity, coordinator,
            java.util.concurrent.Executor { it.run() }, renderer.operation, renderer.owner) {
                renderer.complete(it); completions++; terminal = it
            }
        set(f.activity, "nativeVault\$delegate", lazyOf(coordinator))
        set(f.activity, "walletFlow", flow)
        f.work.bind(PrivateWorkCode.CREDENTIAL, owner) { flow.close() }
        renderer.cancelParent = flow::close
        fun deadline() = (AndroidWalletFlow::class.java.getDeclaredField("parentDeadline").apply {
            isAccessible = true
        }.get(flow) as CredentialParentDeadline).value
        fun drain() = repeat(6) {
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            f.scheduler.drain()
        }
        try {
            coordinator.resume()
            flow.present(); drain()
            val original = renderer.operation
            assertNull(deadline())
            assertNull(renderer.submit())
            drain()
            assertEquals("current", renderer.fields["purpose"])
            assertNull(deadline())
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idleFor(java.time.Duration.ofMillis(1000))
            assertNull(renderer.submit())
            drain()
            assertEquals(0, completions)
            assertEquals("set", renderer.fields["purpose"])
            assertEquals(listOf(3, 3), kinds)
            val grant = checkNotNull(acceptedDeadline)
            assertEquals(grant, deadline())
            assertEquals(original, renderer.fields["operation"])
            assertNull(renderer.submit())
            drain()
            assertEquals("confirm", renderer.fields["purpose"])
            assertEquals(grant, deadline())
            assertEquals(2, attempts)
            renderer.owner.revoke {
                val result = it.fields()["result"] as Map<*, *>
                assertEquals("cancelled", result["outcome"])
                assertEquals("rewound", (result["value"] as Map<*, *>)["status"])
            }
            assertEquals(0, completions)
            assertFalse(renderer.owner.hasPrivateWork)
            if (resume) {
                assertTrue(flow.hasRetainedCredentialCheckpoint)
                f.lifecycle("onPause"); drain()
                assertEquals(0, completions)
                assertEquals(grant, deadline())
                ReflectionHelpers.callInstanceMethod<Void>(f.activity, "onResume"); drain()
                val fresh = CredentialOperationTestDriver("8".repeat(64))
                fresh.cancelParent = flow::close
                flow.resume(fresh.owner) { fresh.complete(it); completions++; terminal = it }
                drain()
                assertEquals("set", fresh.fields["purpose"])
                assertEquals(grant, deadline())
                assertEquals(2, attempts)
                assertNull(fresh.submit()); drain()
                assertEquals("confirm", fresh.fields["purpose"])
                fresh.owner.revoke {}
                assertTrue(flow.hasRetainedCredentialCheckpoint)
                assertEquals(grant, deadline())
            }
            if (engineBoundary != null) {
                val ownedGrant = AndroidWalletFlow::class.java.getDeclaredField("authorization").apply {
                    isAccessible = true
                }.get(flow) as ByteArray
                assertTrue(ownedGrant.any { it != 0.toByte() })
                // A stale detach cannot retire the current engine's retained parent.
                f.activity.cleanUpFlutterEngine(engineIdentity()); drain()
                assertTrue(flow.hasRetainedCredentialCheckpoint)
                assertEquals(0, completions)
                if (engineBoundary == "detach") f.activity.cleanUpFlutterEngine(engine)
                else {
                    // The exact production replacement boundary, before attaching the new engine.
                    ReflectionHelpers.callInstanceMethod<Void>(f.activity, "retireCredentialEngine",
                        ReflectionHelpers.ClassParameter.from(FlutterEngine::class.java, engine))
                    set(f.activity, "credentialFlutterEngine", engineIdentity())
                }
                drain()
                assertTrue(cover(f.activity).held)
                assertTrue(ownedGrant.all { it == 0.toByte() })
                assertFalse(flow.hasRetainedCredentialCheckpoint)
                val fresh = CredentialOperationTestDriver("9".repeat(64))
                assertEquals(VaultFailureCode.EXPIRED, (runCatching {
                    flow.resume(fresh.owner) { error("Old parent must not resume") }
                }.exceptionOrNull() as? VaultFailure)?.code)
                // The rejected synthetic child never acquired native work.
                fresh.owner.settledFailure(CredentialOperationFailure.STALE_OPERATION)
                fresh.owner.close()
                f.activity.cleanUpFlutterEngine(engine); drain()
            } else if (stop) {
                LockTestDictionaryBridge.resets = 0
                f.lifecycle("onStop")
            } else {
                val remaining = grant - android.os.SystemClock.elapsedRealtime()
                assertTrue(remaining > 0)
                org.robolectric.Shadows.shadowOf(Looper.getMainLooper()).idleFor(java.time.Duration.ofMillis(remaining + 1))
            }
            drain()
            assertEquals(1, completions)
            assertEquals(if (stop || engineBoundary != null) VaultFailureCode.CANCELLED else VaultFailureCode.EXPIRED,
                (terminal?.exceptionOrNull() as? VaultFailure)?.code)
            assertFalse(renderer.owner.hasPrivateWork)
            assertFalse(coordinator.isBusy)
            assertEquals(2, attempts)
            if (stop) assertEquals("Background admits no reset; Rust asks for it on return", 0,
                LockTestDictionaryBridge.resets)
            assertFalse("A verified reset must not poison later custody owners",
                AndroidVaultStorageGate.process.hasCleanupFault)
        } finally {
            flow.close(); drain(); owner.close()
            LockTestDictionaryBridge.selectedCredential?.fill(0)
            LockTestDictionaryBridge.selectedCredential = null
            LockTestDictionaryBridge.selectedPresentation = null
            walletId.fill(0); presentation.fill(0)
        }
    }

    private fun engineIdentity(): FlutterEngine {
        // Identity-only fixture: do not load the native engine or start an unrelated Dart isolate.
        val type = Class.forName("sun.misc.Unsafe")
        val access = type.getDeclaredField("theUnsafe").apply { isAccessible = true }.get(null)
        return type.getMethod("allocateInstance", Class::class.java).invoke(access, FlutterEngine::class.java) as FlutterEngine
    }

    private fun cover(activity: MainActivity) =
        (MainActivity::class.java.getDeclaredField("appPrivacyCover\$delegate").apply { isAccessible = true }
            .get(activity) as Lazy<*>).value as AppPrivacyCover

    @Test fun inactivePreservesALiveSetupParentWithoutAChildButActualStopCancelsIt() =
        checkIdleSetupEngineBoundary()

    @Test fun engineDetachCancelsIdleSetupLockChoiceWithoutAChild() =
        checkIdleSetupEngineBoundary(engineBoundary = "detach")

    @Test fun engineReplacementCancelsIdleSetupBackupWithoutAChild() =
        checkIdleSetupEngineBoundary(engineBoundary = "replace", backup = true)

    private fun checkIdleSetupEngineBoundary(engineBoundary: String? = null, backup: Boolean = false) {
        val f = Fixture()
        val engine = engineIdentity()
        set(f.activity, "credentialFlutterEngine", engine)
        org.robolectric.Shadows.shadowOf(f.activity.getSystemService(android.os.PowerManager::class.java)).setIsInteractive(true)
        org.robolectric.Shadows.shadowOf(f.activity.getSystemService(android.app.KeyguardManager::class.java)).setIsDeviceLocked(false)
        val gate = AndroidVaultStorageGate()
        val owner = gate.reserveOwner()
        var cancellations = 0
        lateinit var parent: SetupFlowOwner
        val registration = f.work.bind(PrivateWorkCode.SETUP, owner) { parent.cancel(VaultFailureCode.RECOVERY_INTERRUPTED) }
        assertTrue(registration.phase(PrivateWorkPhase.RETAINED))
        parent = SetupFlowOwner(registration, "a".repeat(64), "Biometrics", AndroidVaultBiometrics.Availability.NO_HARDWARE,
            { _, _ -> check(backup) }, {
                if (engineBoundary != null) assertTrue("Cover precedes native parent cancellation", cover(f.activity).held)
                cancellations++
            })
        if (backup) {
            parent.continueFlow(SetupFlowRequest(parent.id, parent.generation, 1,
                method = WalletCredentialMethod.PIN)) {}
            parent.credentialAccepted()
            parent.publishPublic(SetupBackupPhase.INTRODUCTION)
        }
        val snapshot = parent.snapshot()
        val kindClass = MainActivity::class.java.declaredClasses.single { it.simpleName == "ScopeKind" }
        val kind = kindClass.enumConstants!!.single { (it as Enum<*>).name == "RECOVERY" }
        val scopeClass = MainActivity::class.java.declaredClasses.single { it.simpleName == "NativeScope" }
        val scope = scopeClass.declaredConstructors.single().apply { isAccessible = true }
            .newInstance(kind, parent.id, owner, 1L)
        set(f.activity, "nativeScope", scope)
        set(f.activity, "setupScope", scope)
        set(f.activity, "setupFlow", parent)
        try {
            if (engineBoundary != null) {
                f.activity.cleanUpFlutterEngine(engineIdentity())
                assertEquals(0, cancellations)
                assertEquals(snapshot, parent.snapshot())
                if (engineBoundary == "detach") f.activity.cleanUpFlutterEngine(engine)
                else {
                    ReflectionHelpers.callInstanceMethod<Void>(f.activity, "retireCredentialEngine",
                        ReflectionHelpers.ClassParameter.from(FlutterEngine::class.java, engine))
                    set(f.activity, "credentialFlutterEngine", engineIdentity())
                }
                assertEquals(1, cancellations)
                assertEquals(VaultFailureCode.CANCELLED, (runCatching {
                    parent.continueFlow(SetupFlowRequest(parent.id, parent.generation, snapshot["revision"] as Long,
                        method = if (backup) null else WalletCredentialMethod.PIN,
                        action = if (backup) "revealWords" else null)) {}
                }.exceptionOrNull() as? VaultFailure)?.code)
                f.activity.cleanUpFlutterEngine(engine)
                assertEquals(1, cancellations)
            } else {
                f.lifecycle("onPause")
            org.robolectric.Shadows.shadowOf(Looper.getMainLooper()).idle()
            assertEquals(0, cancellations)
            assertEquals(snapshot, parent.snapshot())
            ReflectionHelpers.callInstanceMethod<Void>(f.activity, "onResume")
            assertEquals(0, cancellations)
            assertTrue(owner.isCurrent)
            assertEquals(snapshot, parent.snapshot())
            f.lifecycle("onStop")
            f.scheduler.drain()
            org.robolectric.Shadows.shadowOf(Looper.getMainLooper()).idle()
            assertEquals(1, cancellations)
            }
            parent.finish(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
        } finally {
            for (field in listOf("setupFlow", "setupScope", "nativeScope"))
                ReflectionHelpers.setField(f.activity, field, null)
            owner.close()
        }
    }

    @Test fun walletFlowExpiryConcealsTheRealPinBeforeAStalledWorkerCanDrain() {
        val f = Fixture()
        LockTestDictionaryBridge.selectedCredential = byteArrayOf(1) + ByteArray(16) { 7 }
        val gate = AndroidVaultStorageGate()
        val owner = gate.reserveOwner()
        var preparedClosed = 0
        var completions = 0
        var outcome: Result<Unit>? = null
        var latePacket: ByteArray? = null
        val store = Proxy.newProxyInstance(VaultProtectedStore::class.java.classLoader,
            arrayOf(VaultProtectedStore::class.java)) { _, method, _ ->
            check(method.name == "prepareWalletAction")
            object : VaultProtectedRead {
                override val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                override fun finish(authenticated: Cipher?, lifetime: AndroidVaultLifetime,
                    ticket: AndroidVaultLifetime.Ticket): ByteArray =
                    ByteBuffer.allocate(44).putInt(0).putLong(0).put(ByteArray(32)).array()
                        .also { latePacket = it }
                override fun close() { preparedClosed++ }
            }
        } as VaultProtectedStore
        val sessions = Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
            arrayOf(VaultNativeSessions::class.java)) { _, method, sessionArguments ->
            check(method.name in sessionMethods)
            testSessionReply(sessionArguments)
        } as VaultNativeSessions
        val coordinator = AndroidVaultCoordinator({ store }, AndroidRustAdmission(), f.scheduler,
            sessions, { owner }, {}, nativeAccess = SyntheticVaultNative())
        val renderer = CredentialOperationTestDriver()
        val privacy = AppPrivacyCover(f.activity, { true }, { true }, driver = TestPrivacyDriver())
        renderer.protect = privacy::protectForOsTransition
        val flow = AndroidWalletFlow(f.activity, coordinator, java.util.concurrent.Executor { it.run() },
            renderer.operation, renderer.owner) {
            renderer.complete(it)
            outcome = it
            completions++
        }
        renderer.cancelParent = flow::close
        try {
            coordinator.resume()
            flow.present()
            val content = f.activity.findViewById<ViewGroup>(android.R.id.content)
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            assertNull(renderer.submit())
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            assertTrue(renderer.pending)
            assertEquals(CredentialOperationFailure.BUSY, renderer.submit())
            // Finish preparation, then deliberately leave the read queued behind a stalled worker.
            f.scheduler.workers.removeFirst()()
            while (f.scheduler.mains.isNotEmpty()) f.scheduler.mains.removeFirst()()
            assertEquals(1, f.scheduler.workers.size)
            val timeout = f.scheduler.timers.single { !it.closed }
            f.scheduler.clock = timeout.due
            timeout.close()
            timeout.body()

            assertTrue("Expiry installs its native opaque cover before worker drain", content.getChildAt(content.childCount - 1).isOpaque)
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            assertEquals(listOf("expired"), renderer.revocations)
            assertEquals(0, preparedClosed)
            assertEquals(0, completions)
            assertTrue(coordinator.isBusy)
            assertNull(gate.observationTicket())

            // Only the exact queued worker and its cleanup may release custody and deliver a terminal result.
            repeat(4) {
                f.scheduler.drain()
                org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            }
            assertEquals(1, preparedClosed)
            assertEquals(1, completions)
            assertEquals(VaultFailureCode.EXPIRED, (outcome!!.exceptionOrNull() as VaultFailure).code)
            assertTrue(checkNotNull(latePacket).all { it == 0.toByte() })
            assertFalse(renderer.owner.hasPrivateWork)
            assertFalse(coordinator.isBusy)
            assertFalse(coordinator.hasCleanupFault)
        } finally {
            flow.close(); owner.close()
            LockTestDictionaryBridge.selectedCredential?.fill(0)
            LockTestDictionaryBridge.selectedCredential = null
        }
    }

    @Test fun screenOffLocksAndStopsTheScreenEvenWithoutAnActiveCredentialTicket() {
        val f = Fixture()
        assertFalse(f.coordinator.isBusy)
        f.lock()
        assertTrue(LifecycleEvent.LOCK_NOW in (f.activity.sessionSelection.driver as TestSessionDriver).events)
        assertEquals("A Lock that lost the screen stops its native owners", false,
            ReflectionHelpers.getField<Boolean>(f.activity, "isForeground"))
        f.scheduler.drain()
        assertFalse(f.coordinator.isBusy)
        assertFalse(f.coordinator.hasCleanupFault)
    }

    @Test @Config(sdk = [30, 35]) fun interactiveButDeviceLockedCannotAdmitPrivateUse() {
        val f = Fixture()
        val power = org.robolectric.Shadows.shadowOf(f.activity.getSystemService(android.os.PowerManager::class.java))
        val keyguard = org.robolectric.Shadows.shadowOf(f.activity.getSystemService(android.app.KeyguardManager::class.java))
        power.setIsInteractive(true); keyguard.setIsDeviceLocked(false)
        assertTrue(AndroidAutoLock.deviceSafe(f.activity))
        keyguard.setIsDeviceLocked(true)
        assertFalse(AndroidAutoLock.deviceSafe(f.activity))
        keyguard.setIsDeviceLocked(false); power.setIsInteractive(false)
        assertFalse(AndroidAutoLock.deviceSafe(f.activity))
    }

    @Test fun rejectedExplicitLockRetiresTheRegisteredSetupGrantBeforeReportingFailure() {
        val f = Fixture()
        val id = "a".repeat(64)
        val scope = f.reserveScope("RECOVERY", id)
        val registration = MainActivity::class.java.getDeclaredMethod("bindScopeWork",
            scope.javaClass, Int::class.javaPrimitiveType).apply { isAccessible = true }
            .invoke(f.activity, scope, PrivateWorkCode.SETUP) as PrivateWorkRegistration
        var ended = 0
        registration.whenEnded { if (it) ended++ }
        CheckedRecoverySetup().use { checked ->
            var interrupted: VaultFailureCode? = null
            val overlay = AndroidRecoveryOwner(f.work.effects, f.activity,
                { AndroidRecoverySession(SyntheticRecoveryNative(), { 100L }, AndroidRecoverySession.Mode.RESTORE) },
                AndroidVaultProfile.TEE, checked.coordinator, mode = AndroidRecoverySession.Mode.RESTORE,
                safe = { true }, publicPhase = {}) { outcome ->
                interrupted = (outcome.exceptionOrNull() as? VaultFailure)?.code
                f.finishScope(scope)
            }
            try {
                val parent = SetupFlowOwner(registration, id, "Biometrics",
                    AndroidVaultBiometrics.Availability.NO_HARDWARE, { _, _ -> }, overlay::cancelSetup)
                set(f.activity, "setupScope", scope)
                set(f.activity, "setupFlow", parent)
                f.showRecovery(overlay, checked)
                assertEquals(0, checked.releases)
                assertTrue(registration.live)
                f.activity.lifecycleDriver = AndroidLifecycleDriver({ true }, f.scheduler) { event, _, _, _ ->
                    assertEquals(LifecycleEvent.USER_LOCK, event)
                    f.work.retire(PrivateWorkRetirement.LOCK)
                    LifecycleResult(LifecycleEffect.COVER or LifecycleEffect.RETIRE, LifecycleReply.STORAGE)
                }.also { it.attach(f.activity.lifecycleHost) }
                val errors = mutableListOf<String>()
                val reply = object : MethodChannel.Result {
                    override fun success(result: Any?) = fail("A rejected claim cannot succeed")
                    override fun notImplemented() = fail("Expected a storage failure")
                    override fun error(code: String, message: String?, details: Any?) {
                        errors.add(code)
                        assertEquals(1, checked.releases)
                    }
                }
                (f.activity.lifecycleHost as AndroidWalletSession).lockWallet(reply, publicFramePainted = false)
                assertEquals(listOf("vault_storage"), errors)
                assertEquals(VaultFailureCode.RECOVERY_INTERRUPTED, interrupted)
                assertEquals(1, ended)
                f.work.effects.applyRetirements()
                assertEquals(1, checked.releases)
            } finally {
                overlay.close()
                f.finishScope(scope)
            }
        }
    }

    @Test fun screenOffRevokesCredentialThenClearsRecoveryWithoutActivityPause() {
        val f = Fixture()
        val native = SyntheticRecoveryNative()
        val checkedSetup = CheckedRecoverySetup()
        val session by lazy { AndroidRecoverySession(native, { 100L }, AndroidRecoverySession.Mode.RESTORE) }
        var completions = 0
        val overlay = AndroidRecoveryOwner(f.work.effects, f.activity, { session }, AndroidVaultProfile.TEE, checkedSetup.coordinator,
            mode = AndroidRecoverySession.Mode.RESTORE, safe = { true }, publicPhase = { _ -> }) {
            assertEquals(VaultFailureCode.RECOVERY_INTERRUPTED, (it.exceptionOrNull() as VaultFailure).code)
            completions++
        }
        f.showRecovery(overlay, checkedSetup)
        set(f.activity, "recoveryOwner", overlay)
        val token = overlay.beginInput("9".repeat(64))
        f.lock()
        assertFalse(overlay.restoreInputActive)
        assertFalse(overlay.cancelInput("9".repeat(64)))
        token.fill(0)
        assertEquals(AndroidRecoverySession.Phase.CLOSED, session.phase)
        assertFalse(overlay.isPubliclyDetached)
        f.lock()
        assertEquals(1, completions)
        checkedSetup.close()
    }





    @Test fun temporaryInactivePreservesOperationButActualStopRevokesBothCredentialMethods() {
        for (method in WalletCredentialMethod.entries) {
            val f = Fixture()
            assertFalse(AndroidVaultStorageGate.process.hasCleanupFault)
            org.robolectric.Shadows.shadowOf(f.activity.getSystemService(android.os.PowerManager::class.java)).setIsInteractive(true)
            org.robolectric.Shadows.shadowOf(f.activity.getSystemService(android.app.KeyguardManager::class.java)).setIsDeviceLocked(false)
            var locks = 0; var cancellations = 0
            f.activity.lifecycleWalletLock = { locks++; true }
            val driver = CredentialOperationTestDriver()
            val scope = f.reserveScope("PHRASE", driver.operation)
            val root = f.root(scope)
            val borrowed = root.acquireUse()
            assertEquals(PrivateWorkCode.CREDENTIAL, root.privateWork?.kind)
            assertTrue(checkNotNull(root.privateWork).live)
            val registry = CredentialOperationRegistry(f.work.effects, { true }, {}, { _, _ -> },
                { it(CredentialOperationReply.Attached) },
                { CredentialOperationReply.Privacy(AppPrivacyReadyStatus.RELEASED) })
            set(f.activity, "credentialOperations", registry)
            lateinit var record: CredentialOperationOwner
            record = registry.admit(driver.operation, {}, { true }, {})
            record.credential(CredentialSecurityRequest(driver.operation, WalletPasscodePurpose.REAUTHORIZE,
                method, deadline = { null }, current = { true },
                attempt = { _, _ -> error("Lifecycle must not authenticate") },
                cancel = { done -> cancellations++; done(Result.success(Unit)) },
                completed = { record.completed("cancelled") }))
            val lifecycle = f.activity.lifecycleDriver
            lifecycle.pause(f.activity.lifecycleHost)
            assertTrue(registry.hasPrivateWork)
            assertTrue("The actual reveal credential parent survives transient inactivity", checkNotNull(root.privateWork).live)
            assertEquals(0, cancellations)
            f.work.retire(PrivateWorkRetirement.BACKGROUND)
            lifecycle.stop(f.activity.lifecycleHost)
            org.robolectric.Shadows.shadowOf(Looper.getMainLooper()).idle()
            f.scheduler.drain()
            assertEquals(1, cancellations)
            assertFalse(registry.hasPrivateWork)
            assertFalse(checkNotNull(root.privateWork).live)
            assertTrue("Retirement cannot attest the borrowed native resource drained", f.work.effects.hasWork)
            assertEquals(0, locks)
            assertFalse(AndroidVaultStorageGate.process.hasCleanupFault)
            f.finishScope(scope)
            assertTrue("The exact root still owes its borrowed use", f.work.effects.hasWork)
            borrowed.close()
            assertFalse(f.work.effects.hasWork)
        }
    }

    @Test fun settingIoFailureRevokesActiveInputWithoutWaitingForActivityPause() {
        for (method in WalletCredentialMethod.entries) {
            val f = Fixture()
            org.robolectric.Shadows.shadowOf(f.activity.getSystemService(android.os.PowerManager::class.java)).setIsInteractive(true)
            org.robolectric.Shadows.shadowOf(f.activity.getSystemService(android.app.KeyguardManager::class.java)).setIsDeviceLocked(false)
            var locks = 0; var cancellations = 0
            f.activity.lifecycleWalletLock = { locks++; true }
            val registry = CredentialOperationRegistry(f.work.effects, { true }, {}, { _, _ -> },
                { it(CredentialOperationReply.Attached) },
                { CredentialOperationReply.Privacy(AppPrivacyReadyStatus.RELEASED) })
            set(f.activity, "credentialOperations", registry)
            lateinit var record: CredentialOperationOwner
            record = registry.admit("7".repeat(64), {}, { true }, {})
            record.credential(CredentialSecurityRequest(record.operation, WalletPasscodePurpose.REAUTHORIZE,
                method, deadline = { null }, current = { true },
                attempt = { _, _ -> error("A setting failure cannot authenticate") },
                cancel = { done -> cancellations++; done(Result.success(Unit)) },
                completed = { record.completed("cancelled") }))
            val settings = AndroidAutoLockSettings(
                { f.activity.lifecycleDriver.lockImmediately() }) { _, _, done ->
                done(VaultStatusCode.UNAVAILABLE, 0)
            }
            val reply = object : io.flutter.plugin.common.MethodChannel.Result {
                override fun success(result: Any?) = fail("A failed read must not return a default")
                override fun error(code: String, message: String?, details: Any?) { assertEquals("auto_lock_unavailable", code) }
                override fun notImplemented() = fail("Expected native setting handling")
            }
            settings.handle(io.flutter.plugin.common.MethodCall("autoLockRead", mapOf("version" to 1)), reply)
            settleLock()
            f.scheduler.drain()
            assertFalse(registry.hasPrivateWork)
            assertEquals(1, cancellations); assertEquals(1, locks)
            assertEquals(true, org.robolectric.util.ReflectionHelpers.getField<Boolean>(f.activity, "isForeground"))
        }
    }

    @Test @Config(sdk = [30, 35]) fun screenOffInterruptsWordBorrowBeforeAnyFlutterCallbackAndJoinsNativeDrain() {
        val f = Fixture()
        val request = WordDisplayRequest("3".repeat(64))
        val engine = Any()
        var nativeDrain: ((Boolean) -> Unit)? = null
        var interrupted = 0
        val terminal = mutableListOf<WordDisplayReply>()
        val packet = ByteArray(52).also { it[51] = 1 }
        val display = WordDisplayOwner(f.work.effects, request, engine, { null }, { reply ->
            val words = AndroidPhraseWords(packet)
            reply(Result.success(WordDisplayReply.Words(request, listOf("public", "sample"), words::wordIndex, words::close)))
        }, { _, done ->
            assertTrue("Native cover is installed before borrow interruption", cover(f.activity).held)
            interrupted++
            nativeDrain = done
        }, {})
        set(f.activity, "wordDisplay", display)
        try {
            display.receive(engine, request, false, terminal::add)
            display.receive(engine, request, true) { assertTrue(it is WordDisplayReply.Words) }
            assertTrue(display.borrowed)
            assertTrue(display.delivered)
            assertTrue(packet.all { it == 0.toByte() })
            f.lock()
            assertTrue(cover(f.activity).held)
            assertTrue(f.activity.window.attributes.flags and android.view.WindowManager.LayoutParams.FLAG_SECURE != 0)
            assertEquals(1, interrupted)
            assertTrue(display.borrowed)
            assertFalse(display.delivered)
            assertTrue(terminal.isEmpty())
            nativeDrain!!(true)
            assertFalse(display.borrowed)
            assertEquals(WordDisplayEnd.INTERRUPTED, (terminal.single() as WordDisplayReply.Ended).reason)
            f.lock()
            assertEquals(1, interrupted)
        } finally {
            display.interrupt()
            nativeDrain?.invoke(true)
        }
    }

    @Test fun phraseAuthorizationUsesTheActualReadyReleaseTriggerWithoutOpeningABorrowUnderTheCover() {
        val f = Fixture()
        f.showWindow()
        val engine = engineIdentity()
        set(f.activity, "credentialFlutterEngine", engine)
        val privacy = cover(f.activity)
        var tuple: AppPrivacyTuple? = null
        privacy.bind(engine) { tuple = it }
        privacy.attach(engine) {}
        org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
        val kind = MainActivity::class.java.declaredClasses.single { it.simpleName == "ScopeKind" }
        val scope = MainActivity::class.java.getDeclaredMethod("reserveScope", kind, String::class.java, Admit::class.java, Boolean::class.javaPrimitiveType)
            .apply { isAccessible = true }.invoke(f.activity, kind.enumConstants.single { it.toString() == "PHRASE" }, "d".repeat(64), Admit.START, false)
        val root = scope.javaClass.getDeclaredField("owner").apply { isAccessible = true }.get(scope) as AndroidVaultStorageGate.Owner
        val display = WordDisplayOwner(f.work.effects, WordDisplayRequest("d".repeat(64)), engine, { null },
            { error("Ready must not read or open a W borrow") }, { _, done -> done(true) }, {})
        set(f.activity, "wordDisplay", display)
        var publications = 0
        val publish: () -> Unit = { publications++ }
        val wait = AndroidWordChannels::class.java.getDeclaredMethod("awaitPhrasePrivacy", Any::class.java,
            WordDisplayOwner::class.java, kotlin.jvm.functions.Function0::class.java).apply { isAccessible = true }
        wait.invoke(f.activity.setupSession.words, engine, display, publish)
        assertEquals(0, publications)
        assertTrue(privacy.held)
        assertFalse(display.borrowed)
        val ready = MainActivity::class.java.getDeclaredMethod("readyAppPrivacy", Any::class.java,
            AppPrivacyTuple::class.java).apply { isAccessible = true }
        assertEquals(AppPrivacyReadyStatus.RELEASED,
            (ready.invoke(f.activity, engine, checkNotNull(tuple)) as CredentialOperationReply.Privacy).status)
        assertEquals("Ready reply precedes authorization publication", 0, publications)
        org.robolectric.Shadows.shadowOf(Looper.getMainLooper()).idle()
        assertEquals(1, publications)
        assertFalse(display.borrowed)
        ready.invoke(f.activity, engine, checkNotNull(tuple))
        org.robolectric.Shadows.shadowOf(Looper.getMainLooper()).idle()
        assertEquals(1, publications)
        privacy.safeReturn()
        wait.invoke(f.activity.setupSession.words, engine, display, publish)
        display.close(WordDisplayEnd.CANCELLED)
        ready.invoke(f.activity, engine, checkNotNull(tuple))
        org.robolectric.Shadows.shadowOf(Looper.getMainLooper()).idle()
        assertEquals("A late Ready cannot publish a cancelled purpose", 1, publications)
        root.close()
    }

    @Test fun uncertainWordCleanupRetainsActualMainCoverAndCustodyFenceAcrossFreshPublicProofs() {
        val f = Fixture()
        f.showWindow()
        val engine = engineIdentity()
        set(f.activity, "credentialFlutterEngine", engine)
        val privacy = cover(f.activity)
        var tuple: AppPrivacyTuple? = null
        privacy.bind(engine) { tuple = it }
        privacy.attach(engine) {}
        org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
        assertEquals(AppPrivacyReadyStatus.RELEASED,
            (privacy.ready(engine, checkNotNull(tuple)) as CredentialOperationReply.Privacy).status)
        val request = WordDisplayRequest("c".repeat(64))
        var drain: ((Boolean) -> Unit)? = null
        val terminal = mutableListOf<WordDisplayReply>()
        val display = WordDisplayOwner(f.work.effects, request, engine, { null }, { reply ->
            val words = AndroidPhraseWords(ByteArray(52).also { it[51] = 1 })
            reply(Result.success(WordDisplayReply.Words(request, listOf("public", "sample"), words::wordIndex, words::close)))
        }, { _, done -> drain = done }, { clean ->
            ReflectionHelpers.callInstanceMethod<Void>(f.activity.setupSession.words, "wordBorrowSettled",
                ReflectionHelpers.ClassParameter.from(Boolean::class.javaPrimitiveType, clean))
        })
        set(f.activity, "wordDisplay", display)
        display.receive(engine, request, false, terminal::add)
        display.receive(engine, request, true) { assertTrue(it is WordDisplayReply.Words) }
        privacy.protectForOsTransition()
        display.close(WordDisplayEnd.EXPOSURE)
        checkNotNull(drain)(false)
        assertTrue(display.cleanupUncertain)
        assertFalse(display.borrowed)
        assertTrue(f.activity.recoveryCustodyFault())
        val ended = terminal.single() as WordDisplayReply.Ended
        assertEquals(WordDisplayEnd.EXPOSURE, ended.reason)
        assertTrue(ended.uncertain)
        val ready = MainActivity::class.java.getDeclaredMethod("readyAppPrivacy", Any::class.java,
            AppPrivacyTuple::class.java).apply { isAccessible = true }
        repeat(2) {
            privacy.safeReturn()
            org.robolectric.Shadows.shadowOf(Looper.getMainLooper()).idle()
            assertEquals(AppPrivacyState.UNAVAILABLE, checkNotNull(tuple).state)
            assertEquals(AppPrivacyReadyStatus.UNSAFE,
                (ready.invoke(f.activity, engine, checkNotNull(tuple)) as CredentialOperationReply.Privacy).status)
            assertTrue(privacy.held)
        }
    }
    @Test fun designerCleanWordSettlementInvalidatesOldReadyBeforeTerminalObserver() {
        designerSettlementReentry(clean = true)
    }

    @Test fun designerUncertainWordSettlementCannotReleaseFromTerminalObserver() {
        designerSettlementReentry(clean = false)
    }

    private fun designerSettlementReentry(clean: Boolean) {
        val f = Fixture()
        f.showWindow()
        val engine = engineIdentity()
        set(f.activity, "credentialFlutterEngine", engine)
        val privacy = cover(f.activity)
        var tuple: AppPrivacyTuple? = null
        var publications = 0
        privacy.bind(engine) { tuple = it; publications++ }
        privacy.attach(engine) {}
        org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
        assertEquals(AppPrivacyReadyStatus.RELEASED,
            (privacy.ready(engine, checkNotNull(tuple)) as CredentialOperationReply.Privacy).status)
        val request = WordDisplayRequest("d".repeat(64))
        var drain: ((Boolean) -> Unit)? = null
        val ready = MainActivity::class.java.getDeclaredMethod("readyAppPrivacy", Any::class.java,
            AppPrivacyTuple::class.java).apply { isAccessible = true }
        val display = WordDisplayOwner(f.work.effects, request, engine, { null }, { reply ->
            val words = AndroidPhraseWords(ByteArray(52).also { it[51] = 1 })
            reply(Result.success(WordDisplayReply.Words(request, listOf("public", "sample"), words::wordIndex, words::close)))
        }, { _, done -> drain = done }, { result ->
            ReflectionHelpers.callInstanceMethod<Void>(f.activity.setupSession.words, "wordBorrowSettled",
                ReflectionHelpers.ClassParameter.from(Boolean::class.javaPrimitiveType, result))
        })
        set(f.activity, "wordDisplay", display)
        var beforeSettlement: AppPrivacyTuple? = null
        var reentrantStatus: AppPrivacyReadyStatus? = null
        var heldAtObserver = false
        var epochAtObserver: Long? = null
        display.receive(engine, request, false) {
            reentrantStatus = (ready.invoke(f.activity, engine, checkNotNull(beforeSettlement)) as CredentialOperationReply.Privacy).status
            heldAtObserver = privacy.held
            epochAtObserver = tuple?.coverEpoch
        }
        display.receive(engine, request, true) { assertTrue(it is WordDisplayReply.Words) }
        privacy.protectForOsTransition()
        beforeSettlement = checkNotNull(tuple)
        val beforePublications = publications
        checkNotNull(drain)(clean)
        val publicationsAtObserver = publications
        org.robolectric.Shadows.shadowOf(Looper.getMainLooper()).idle()
        val evidence = "clean=$clean status=$reentrantStatus heldAtObserver=$heldAtObserver " +
            "beforeEpoch=${beforeSettlement!!.coverEpoch} observerEpoch=$epochAtObserver finalEpoch=${tuple?.coverEpoch} " +
            "publications=$beforePublications/$publicationsAtObserver/$publications finalHeld=${privacy.held}"
        println("DesignerWSettlement: $evidence")
        assertNotEquals("Old Ready must not release before a fresh settlement tuple: $evidence",
            AppPrivacyReadyStatus.RELEASED, reentrantStatus)
        assertTrue("The native cover must survive terminal observer reentry: $evidence", heldAtObserver)
        assertTrue("Settlement must publish a newer tuple: $evidence",
            checkNotNull(tuple).coverEpoch > beforeSettlement!!.coverEpoch)
        assertTrue("Cleanup fault must remain native custody failure", clean || f.activity.recoveryCustodyFault())
    }

    @Test fun cancelledUnlockLocksWalletBeforeReporting() {
        val f = Fixture()
        val driver = NativeCredentialTestDriver("c".repeat(64))
        val order = mutableListOf<String>()
        val locked = CountDownLatch(1)
        val completed = CountDownLatch(1)
        var result: Result<Unit>? = null
        val flow = NativeWalletAction(f.activity, 1, driver.owner, { true },
            lockWallet = { order += "lock"; locked.countDown() }) {
            order += "result"
            result = it
            completed.countDown()
        }
        flow.present()
        assertEquals(1, driver.steps.count { it is CredentialOperationStep.Need })
        driver.owner.retire("background")
        assertTrue(locked.await(5, TimeUnit.SECONDS))
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
        while (completed.count != 0L && System.nanoTime() < deadline) {
            org.robolectric.Shadows.shadowOf(Looper.getMainLooper()).idle()
            Thread.sleep(5)
        }
        assertEquals(0L, completed.count)
        assertEquals(listOf("lock", "result"), order)
        assertEquals(VaultFailureCode.INACTIVE, (result!!.exceptionOrNull() as VaultFailure).code)
        driver.owner.completed("cancelled")
        assertFalse(driver.owner.hasPrivateWork)
        flow.close()
    }

    @Test fun destroyedActivityCannotDropCredentialCancelAndNextFlowStartsInSameProcess() {
        val f = Fixture()
        val effects = object : NativeCredentialEffects by AndroidNativeCredentialEffects(f.activity) {
            override fun now() = 1_000L
            override fun facts() = AdmissionFact.FOREGROUND or AdmissionFact.DEVICE_SAFE
            override fun clock() = ByteArray(24) { 1 }
            override fun apply(result: LifecycleResult) = Unit
            override fun ensureStorage() = true
            override fun releaseGrant(token: ByteArray): Boolean { token.fill(0); return true }
        }
        val backend = LifecycleCredentialBackend()
        val firstId = "a".repeat(64)
        var firstNeed = false
        val firstCancel = CountDownLatch(1)
        val firstTerminal = CountDownLatch(1)
        backend.onCancel = { firstCancel.countDown() }
        val first = NativeCredentialOperation(f.work.effects, firstId,
            { step -> if (step is CredentialOperationStep.Need) firstNeed = true },
            { true }, { true }, {}, { _, _ -> }, {}, {}, effects, backend)
        first.start(NativeCredentialRequest(firstId, CredentialKind.UNLOCK, CredentialPurpose.UNLOCK, 0,
            WalletCredentialMethod.PIN, grantUse = NativeCredentialGrantUse.RELEASE,
            onTerminal = { code, grant ->
                grant?.fill(0)
                if (code == CredentialOutcome.CANCELLED) first.completed("cancelled")
                else first.settledFailure(CredentialOperationFailure.UNAVAILABLE)
                firstTerminal.countDown()
            }))
        assertTrue(firstNeed)

        val probe = MainActivity::class.java.getDeclaredField("probeExecutor")
            .apply { isAccessible = true }.get(f.activity) as java.util.concurrent.ExecutorService
        val started = CountDownLatch(1)
        val release = CountDownLatch(1)
        probe.execute {
            started.countDown()
            try { release.await() } catch (_: InterruptedException) {}
        }
        assertTrue(started.await(5, TimeUnit.SECONDS))
        fun awaitOnMain(latch: CountDownLatch): Boolean {
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
            while (latch.count != 0L && System.nanoTime() < deadline) {
                org.robolectric.Shadows.shadowOf(Looper.getMainLooper()).idle()
                Thread.sleep(5)
            }
            return latch.count == 0L
        }
        try {
            // Stop and destroy in one main-thread message: no cancel callback can run between them.
            f.lifecycle("onStop")
            ReflectionHelpers.callInstanceMethod<Void>(f.activity, "onDestroy")
            assertTrue("The credential cancel must survive Activity destroy", firstCancel.await(5, TimeUnit.SECONDS))
            assertTrue("The first flow must end after destroy", awaitOnMain(firstTerminal))
            assertEquals(1, backend.cancels)
        } finally {
            release.countDown()
        }

        val secondId = "b".repeat(64)
        var secondNeed = false
        val secondCancel = CountDownLatch(1)
        val secondTerminal = CountDownLatch(1)
        val second = NativeCredentialOperation(f.work.effects, secondId,
            { step -> if (step is CredentialOperationStep.Need) secondNeed = true },
            { true }, { true }, {}, { _, _ -> }, {}, {}, effects, backend)
        backend.onCancel = { if (it == second.ticket) secondCancel.countDown() }
        second.start(NativeCredentialRequest(secondId, CredentialKind.UNLOCK, CredentialPurpose.UNLOCK, 0,
            WalletCredentialMethod.PIN, grantUse = NativeCredentialGrantUse.RELEASE,
            onTerminal = { code, grant ->
                grant?.fill(0)
                if (code == CredentialOutcome.CANCELLED) second.completed("cancelled")
                else second.settledFailure(CredentialOperationFailure.UNAVAILABLE)
                secondTerminal.countDown()
            }))
        assertTrue(secondNeed)
        second.retire("background")
        assertTrue(secondCancel.await(5, TimeUnit.SECONDS))
        assertTrue("The second flow must work after Activity destroy", awaitOnMain(secondTerminal))
        assertEquals(2, backend.cancels)
    }

    @Test fun destroyedActivityCannotDropCredentialProbeCancelAndNextFlowStartsInSameProcess() {
        val f = Fixture()
        val effects = object : NativeCredentialEffects by AndroidNativeCredentialEffects(f.activity) {
            override fun now() = 1_000L
            override fun facts() = AdmissionFact.FOREGROUND or AdmissionFact.DEVICE_SAFE
            override fun clock() = ByteArray(24) { 1 }
            override fun apply(result: LifecycleResult) = Unit
            override fun ensureStorage() = true
            override fun releaseGrant(token: ByteArray): Boolean { token.fill(0); return true }
        }
        val backend = LifecycleCredentialBackend()
        val probeEntered = CountDownLatch(1)
        val probeRelease = CountDownLatch(1)
        backend.startAction = CredentialAction.PROBE
        backend.probeEntered = probeEntered
        backend.probeRelease = probeRelease
        val firstId = "a".repeat(64)
        val firstCancel = CountDownLatch(1)
        val firstTerminal = CountDownLatch(1)
        backend.onCancel = { firstCancel.countDown() }
        val first = NativeCredentialOperation(f.work.effects, firstId, {},
            { true }, { true }, {}, { _, _ -> }, {}, {}, effects, backend)
        first.start(NativeCredentialRequest(firstId, CredentialKind.UNLOCK, CredentialPurpose.UNLOCK, 0,
            WalletCredentialMethod.PIN, grantUse = NativeCredentialGrantUse.RELEASE,
            onTerminal = { code, grant ->
                grant?.fill(0)
                if (code == CredentialOutcome.CANCELLED) first.completed("cancelled")
                else first.settledFailure(CredentialOperationFailure.UNAVAILABLE)
                firstTerminal.countDown()
            }))
        assertTrue(probeEntered.await(5, TimeUnit.SECONDS))
        fun awaitOnMain(latch: CountDownLatch): Boolean {
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
            while (latch.count != 0L && System.nanoTime() < deadline) {
                org.robolectric.Shadows.shadowOf(Looper.getMainLooper()).idle()
                Thread.sleep(5)
            }
            return latch.count == 0L
        }
        try {
            f.lifecycle("onStop")
            ReflectionHelpers.callInstanceMethod<Void>(f.activity, "onDestroy")
            assertFalse("The probe must survive until its worker finishes",
                firstCancel.await(50, TimeUnit.MILLISECONDS))
        } finally {
            probeRelease.countDown()
        }
        assertTrue("The credential cancel must survive Activity destroy", firstCancel.await(5, TimeUnit.SECONDS))
        assertTrue("The probe flow must end after destroy", awaitOnMain(firstTerminal))
        assertEquals(1, backend.cancels)

        backend.startAction = CredentialAction.PROMPT
        backend.probeEntered = null
        backend.probeRelease = null
        val secondId = "b".repeat(64)
        var secondNeed = false
        val secondCancel = CountDownLatch(1)
        val secondTerminal = CountDownLatch(1)
        val second = NativeCredentialOperation(f.work.effects, secondId,
            { step -> if (step is CredentialOperationStep.Need) secondNeed = true },
            { true }, { true }, {}, { _, _ -> }, {}, {}, effects, backend)
        backend.onCancel = { if (it == second.ticket) secondCancel.countDown() }
        second.start(NativeCredentialRequest(secondId, CredentialKind.UNLOCK, CredentialPurpose.UNLOCK, 0,
            WalletCredentialMethod.PIN, grantUse = NativeCredentialGrantUse.RELEASE,
            onTerminal = { code, grant ->
                grant?.fill(0)
                if (code == CredentialOutcome.CANCELLED) second.completed("cancelled")
                else second.settledFailure(CredentialOperationFailure.UNAVAILABLE)
                secondTerminal.countDown()
            }))
        assertTrue(secondNeed)
        second.retire("background")
        assertTrue(secondCancel.await(5, TimeUnit.SECONDS))
        assertTrue("The second flow must work after Activity destroy", awaitOnMain(secondTerminal))
        assertEquals(2, backend.cancels)
    }

}

/** Observes only the final FlutterActivity Back dispatch, without starting an engine. */
@Implements(value = io.flutter.embedding.android.FlutterActivity::class, isInAndroidSdk = false)
class RecoveryFlutterBackShadow : org.robolectric.shadows.ShadowActivity() {
    @Implementation override fun onBackPressed() { forwarded++ }
    companion object { var forwarded = 0 }
}

/** Replaces only the native dictionary in this isolated view test. */
@Implements(value = NativeBridge::class, isInAndroidSdk = false)
class LockTestDictionaryBridge {
    @Implementation fun call(payload: ByteArray): ByteArray {
        check(payload.contentEquals("{\"op\":\"reset\"}".encodeToByteArray()))
        resets++
        return "{\"ok\":true}".encodeToByteArray()
    }
    @Implementation fun walletCall(command:Int,input:ByteBuffer,length:Int):ByteArray {
        check(input.isDirect && length == when (command) { 10 -> 64; 21 -> 40; else -> 32 })
        val extra = when (command) {
            22 -> checkNotNull(selectedCredential).copyOf()
            11 -> checkNotNull(selectedPresentation).copyOf()
            21 -> { checkNotNull(selectedPresentation); byteArrayOf(1, 1) }
            10 -> { checkNotNull(selectedPresentation); byteArrayOf(WalletSettlementResult.UNKNOWN_HANDLE.toByte()) }
            else -> ByteArray(0).also { check(command == 6) }
        }
        return ByteBuffer.allocate(60 + extra.size).putInt(0).putInt(0).putLong(0).put(ByteArray(32))
            .putInt(0).putInt(0).putInt(extra.size).put(extra).array()
    }

    @Implementation fun vaultDictionary(): ByteArray = SyntheticRecoveryNative().dictionary()
    companion object {
        var resets = 0
        var selectedCredential: ByteArray? = null
        var selectedPresentation: ByteArray? = null
        @JvmStatic @Implementation fun __staticInitializer__() {
            val constructor = NativeBridge::class.java.getDeclaredConstructor().apply { isAccessible = true }
            ReflectionHelpers.setStaticField(NativeBridge::class.java, "INSTANCE", constructor.newInstance())
        }
    }
}
