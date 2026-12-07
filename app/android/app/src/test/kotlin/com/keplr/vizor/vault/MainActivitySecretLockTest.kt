package com.keplr.vizor.vault

import android.os.Looper
import io.flutter.embedding.engine.FlutterEngine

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

/** Synthetic component views/packets and credential entry; no JNI or physical lock evidence. */
@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35], shadows = [LockTestDictionaryBridge::class])
class MainActivitySecretLockTest {
    @org.junit.Before fun bindCurrentNativeBridgeShadow() {
        // A cached Kotlin singleton can retain a different test class's native shadow.
        LockTestDictionaryBridge.__staticInitializer__()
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
        private val controller = Robolectric.buildActivity(activityClass)
        val activity = controller.get()
        val parent = FrameLayout(activity)
        val scheduler = RoundScheduler()
        val coordinator = AndroidVaultCoordinator({ error("No protected storage") }, AndroidRustAdmission(),
            scheduler, Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
                arrayOf(VaultNativeSessions::class.java)) { _, method, _ ->
                    if (method.name == "beginPassphraseClose") ByteBuffer.allocate(36).putInt(15).array()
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
        }
        fun lock() {
            val receiver = MainActivity::class.java.getDeclaredField("screenOffReceiver")
                .apply { isAccessible = true }.get(activity) as BroadcastReceiver
            receiver.onReceive(activity, Intent(Intent.ACTION_SCREEN_OFF))
        }
        fun showWindow() { controller.visible() }
        fun showRecovery(overlay: AndroidRecoveryOverlay, checkedSetup: CheckedRecoverySetup) {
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

    @Test fun overlaySystemBackHidesImeBeforeDispatchingExistingNavigation() {
        val f = Fixture()
        f.showWindow()
        ReflectionHelpers.callInstanceMethod<Void>(f.activity.applicationInfo, "setEnableOnBackInvokedCallback",
            ReflectionHelpers.ClassParameter.from(Boolean::class.javaPrimitiveType, true))
        val owner = MainActivity::class.java.declaredClasses.single { it.simpleName == "RecoveryBack" }
        val instance = owner.getDeclaredField("INSTANCE").apply { isAccessible = true }.get(null)
        val register = owner.declaredMethods.single { it.name == "register" }.apply { isAccessible = true }
        var dispatched = 0
        val close: () -> Unit = { dispatched++ }
        val lease = register.invoke(instance, f.activity, close) as AutoCloseable
        try {
            // Robolectric retains Activity callbacks on its unattached proxy.
            val callbacks = ReflectionHelpers.getField<List<android.util.Pair<android.window.OnBackInvokedCallback, Int>>>(
                f.activity.onBackInvokedDispatcher, "mCallbacks")
            val callback = callbacks.single { it.second == android.window.OnBackInvokedDispatcher.PRIORITY_OVERLAY }.first
            setImeVisible(f.activity, true)
            callback.onBackInvoked()
            assertEquals("The visible IME must consume Back before the native owner", 0, dispatched)
            setImeVisible(f.activity, false)
            callback.onBackInvoked()
            assertEquals("Once the IME is hidden, retain the existing owner navigation", 1, dispatched)
        } finally { lease.close() }
    }

    @Test @Config(sdk = [32])
    @Suppress("DEPRECATION")
    fun legacySystemBackHidesImeBeforeClosingNativeExtraWordEntry() {
        val f = Fixture()
        var completions = 0
        val overlay = AndroidPassphraseOverlay(f.activity, "public-back-test", f.coordinator, { true }) { completions++ }
        f.parent.addView(overlay)
        set(f.activity, "passphraseOverlay", overlay)
        f.showWindow()
        setImeVisible(f.activity, true)
        f.activity.onBackPressed()
        assertSame("Back must preserve the current native input owner while hiding the IME", f.parent, overlay.parent)
        assertEquals(0, completions)
        setImeVisible(f.activity, false)
        f.activity.onBackPressed()
        org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
        assertNull(overlay.parent)
        assertEquals(1, completions)
    }

    @Test fun screenOffReleasesQrAndScanWakeGrantsWithoutActivityPause() {
        val f = Fixture()
        val idle = MainActivity::class.java.getDeclaredField("idlePreferences")
            .apply { isAccessible = true }.get(f.activity) as AndroidIdlePreferenceController
        val request = AndroidRequestKeepAwakeController(idle)
        MainActivity::class.java.getDeclaredField("requestKeepAwake\$delegate")
            .apply { isAccessible = true }.set(f.activity, lazyOf(request))
        val qr = QrPresentationController(AndroidWindowQrPresentationEffects(f.activity.window, idle))
        MainActivity::class.java.getDeclaredField("qrPresentation\$delegate")
            .apply { isAccessible = true }.set(f.activity, lazyOf(qr))
        assertTrue(request.begin("public-scan"))
        assertTrue(qr.begin("public-response", false) { true })
        assertTrue(f.activity.window.attributes.flags and android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON != 0)
        f.lock()
        assertFalse(f.activity.window.attributes.flags and android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON != 0)
        assertFalse(request.end("public-scan"))
        assertFalse(qr.end("public-response"))
    }

    @Test fun phrasePinEntryDoesNotClaimThatAnOsAuthenticationPromptIsOpen() {
        val f = Fixture()
        val overlay = AndroidPhraseOverlay(f.activity, "public-phrase-pin-test", f.coordinator, { true }) { Unit }
        f.parent.addView(overlay)
        val visibleCopy = descendants(overlay).filterIsInstance<android.widget.TextView>()
            .filter { it.visibility == View.VISIBLE }.map { it.text.toString() }
        assertFalse(visibleCopy.contains("Complete the system key-access prompt on this device."))
        assertFalse(visibleCopy.contains("Unlock to view recovery words"))
        assertTrue(descendants(overlay).any { it.contentDescription == "Cancel" })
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
        val ownerType = Class.forName("com.keplr.vizor.vault.MainActivity\$BiometricConfigurationOwner")
        val owner = ownerType.getDeclaredConstructor(
            io.flutter.plugin.common.MethodChannel.Result::class.java,
            WalletCredentialBinding::class.java,
            Boolean::class.javaPrimitiveType,
            WalletSigningPolicy::class.java,
        ).apply { isAccessible = true }.newInstance(result, binding, true, null)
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
            lateinit var overlay: AndroidRecoveryOverlay
            overlay = AndroidRecoveryOverlay(f.activity, { session }, AndroidVaultProfile.TEE, checkedSetup.coordinator,
                mode = AndroidRecoverySession.Mode.CREATE,
                publicPhase = { actual, _ ->
                    assertEquals(phase, actual)
                    assertTrue(overlay.detachForPublic())
                }) {}
            try {
                f.showRecovery(overlay, checkedSetup)
                set(f.activity, "recoveryOverlay", overlay)
                assertTrue(overlay.isPubliclyDetached)
                RecoveryFlutterBackShadow.forwarded = 0
                f.activity.onBackPressed()
                assertEquals(1, RecoveryFlutterBackShadow.forwarded)
                assertEquals(0, native.aborts)
            } finally { overlay.close(); checkedSetup.close() }
        }
    }

    @Test @Config(sdk = [31, 32], shadows = [RecoveryFlutterBackShadow::class])
    fun legacyBackStillBlocksPublicSavingAndLetsAttachedRecoveryConsumeBack() {
        val f = Fixture()
        val owner = SetupFlowOwner("ab".repeat(32), "Biometrics", AndroidVaultBiometrics.Availability.NO_HARDWARE,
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
        val overlay = AndroidRecoveryOverlay(f.activity, { session }, AndroidVaultProfile.TEE, checkedSetup.coordinator,
            mode = AndroidRecoverySession.Mode.RESTORE,
            publicPhase = { _, _ -> fail("Restore must stay native") }) {}
        f.showRecovery(overlay, checkedSetup)
        set(f.activity, "recoveryOverlay", overlay)
        f.activity.onBackPressed()
        assertEquals(0, RecoveryFlutterBackShadow.forwarded)
        assertEquals(AndroidRecoverySession.Phase.CLOSED, session.phase)
        assertEquals(0, native.creates)
        assertEquals("An empty restore editor has no custody token to abort", 0, native.aborts)
        assertNull(overlay.parent)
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
                arrayOf(VaultNativeSessions::class.java)) { _, called, _ ->
                check(called.name == "beginPassphraseClose")
                ByteBuffer.allocate(36).putInt(15).array()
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

    @Test fun explicitPhraseBackAndProgrammaticCloseKeepDistinctCancellationOrigins() {
        for (user in listOf(false, true)) {
            val f = Fixture()
            var result: Result<Unit>? = null
            val overlay = AndroidPhraseOverlay(f.activity, "public-phrase-origin", f.coordinator, { true }) {
                result = it
            }
            f.parent.addView(overlay)
            if (user) descendants(overlay).single { it.contentDescription == "Cancel" }.performClick()
            else overlay.close()
            f.scheduler.drain()
            val failure = result!!.exceptionOrNull() as VaultFailure
            assertEquals(VaultFailureCode.CANCELLED, failure.code)
            assertEquals(user, failure.cancelledByUser)
            assertNull(overlay.parent)
        }
    }

    @Test fun phrasePinCancellationTravelsThroughConcealOverlayAndChannelResult() {
        for (origin in listOf("credential-back", "programmatic", "background", "word-successor")) {
            val f = Fixture()
            if (origin == "word-successor") f.showWindow()
            val gate = AndroidVaultStorageGate()
            val owner = gate.reserveOwner()
            var reads = 0
            var preparedClosed = 0
            var nativeCancels = 0
            var foreground = true
            val prepared = object : VaultSelectedRead {
                override val cipher: Cipher get() = error("PIN cancellation cannot access a cipher")
                override fun finish(authenticated: Cipher?, lifetime: AndroidVaultLifetime,
                    ticket: AndroidVaultLifetime.Ticket): ByteArray = error("No secret read without PIN")
                override fun finishWithPasscode(passcode: ByteArray, lifetime: AndroidVaultLifetime,
                    ticket: AndroidVaultLifetime.Ticket): ByteArray {
                    reads++
                    if (origin == "word-successor") return ByteArray(52)
                    error("This test never submits a PIN")
                }
                override fun close() { preparedClosed++ }
            }
            val store = Proxy.newProxyInstance(VaultProtectedStore::class.java.classLoader,
                arrayOf(VaultProtectedStore::class.java)) { _, method, _ ->
                    check(method.name == "preparePhraseReveal")
                    prepared
                } as VaultProtectedStore
            val sessions = Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
                arrayOf(VaultNativeSessions::class.java)) { _, method, _ ->
                    when (method.name) {
                        "beginPhrase" -> ByteArray(32) { 23 }
                        "beginPassphraseClose" -> ByteBuffer.allocate(36).putInt(15).array()
                        "cancelHandle" -> { nativeCancels++; 0 }
                        else -> error("Unexpected native call ${method.name}")
                    }
                } as VaultNativeSessions
            val renderer = CredentialOperationTestDriver()
            LockTestDictionaryBridge.selectedCredential = byteArrayOf(1) + ByteArray(16) { 7 }
            // Attached view animations advance the platform test clock. Match
            // production's one clock instead of freezing coordinator time
            // before the overlay captures its original 120-second deadline.
            val scheduler = if (origin == "word-successor") object : VaultScheduler by f.scheduler {
                override fun now() = android.os.SystemClock.elapsedRealtime()
            } else f.scheduler
            val coordinator = AndroidVaultCoordinator({ store }, AndroidRustAdmission(), scheduler,
                sessions, { owner }, {}, nativeAccess = SyntheticVaultNative(), passcodePresenter = AndroidWalletPasscodePresenter(),
                credentialOwner = { renderer.owner })
            var value: Any? = null
            var code: String? = null
            var replies = 0
            val reply = object : io.flutter.plugin.common.MethodChannel.Result {
                override fun success(result: Any?) { value = result; replies++ }
                override fun error(error: String, message: String?, details: Any?) { code = error; replies++ }
                override fun notImplemented() { fail("Phrase channel must exist") }
            }
            val id = "23".repeat(32)
            val content = f.activity.findViewById<ViewGroup>(android.R.id.content)
            val overlay = AndroidPhraseOverlay(f.activity, id, coordinator, { foreground }) {
                if (!renderer.owner.completedSuccessfully) renderer.complete(it)
                deliverPhraseViewResult(id, it, reply)
            }
            renderer.cancelParent = overlay::close
            set(f.activity, "phraseOverlay", overlay)
            try {
                f.scheduler.clock = android.os.SystemClock.elapsedRealtime()
                coordinator.resume()
                overlay.present(if (origin == "word-successor") content else f.parent)
                f.scheduler.drain()
                org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
                f.scheduler.drain()
                assertEquals("pin", renderer.fields["method"])
                assertNull("No native word screen before authentication", overlay.parent)
                assertEquals(0, reads)
                when (origin) {
                    "credential-back" -> renderer.owner.revoke {
                        assertEquals("cancelled", (it.fields()["result"] as Map<*, *>)["outcome"])
                    }
                    "programmatic" -> overlay.close()
                    "word-successor" -> {
                        assertNull(renderer.submit())
                        repeat(6) {
                            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
                            f.scheduler.drain()
                        }
                        assertEquals(24, descendants(overlay).filterIsInstance<NativeSecretWordCell>().count())
                        assertTrue(renderer.owner.completedSuccessfully)
                        assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS, f.parent.importantForAccessibility)
                        overlay.close()
                    }
                    else -> { foreground = false; coordinator.stop() }
                }
                org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
                f.scheduler.drain()
                org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
                f.scheduler.drain()
                assertEquals(1, replies)
                assertNull(value)
                assertEquals(if (origin == "background") "vault_phrase_interrupted" else "vault_cancelled", code)
                assertEquals(if (origin == "word-successor") 1 else 0, reads)
                assertEquals(1, preparedClosed)
                assertEquals(1, nativeCancels)
                assertFalse(coordinator.isBusy)
                assertFalse(coordinator.hasCleanupFault)
                assertNull(overlay.parent)
                assertFalse(renderer.owner.hasPrivateWork)
                if (origin == "word-successor") assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_AUTO, f.parent.importantForAccessibility)
            } finally {
                overlay.close(); owner.close()
                LockTestDictionaryBridge.selectedCredential?.fill(0)
                LockTestDictionaryBridge.selectedCredential = null
            }
        }
    }

    @Test fun lockedWalletFlowStartsWithPinAndLocalChoiceAddsNoNativeNavigation() {
        val f = Fixture()
        var completions = 0
        val driver = CredentialOperationTestDriver()
        val flow = AndroidWalletFlow(f.activity, f.coordinator,
            java.util.concurrent.Executor { it.run() }, 1, driver.operation, driver.owner) {
            driver.complete(it); completions++
        }
        driver.cancelParent = flow::close
        fun drain() = repeat(3) {
            f.scheduler.drain()
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
        }
        try {
            flow.present(); drain()
            assertEquals("pin", driver.fields["method"])
            driver.choose(WalletCredentialMethod.PASSWORD)
            driver.choose(WalletCredentialMethod.PIN)
            assertEquals(1, driver.steps.size)
            assertEquals(0, completions)
        } finally { flow.close(); drain() }
        assertEquals(1, completions)
    }

    @Test fun expiredCredentialOwnerCompletesTheNativeFlowWithoutLeavingInputOrAnOwner() {
        val f = Fixture()
        var completions = 0
        var failure: VaultFailure? = null
        val driver = CredentialOperationTestDriver().apply { current = false }
        val flow = AndroidWalletFlow(f.activity, f.coordinator,
            java.util.concurrent.Executor { it.run() }, 1, driver.operation, driver.owner) {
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
        val presentation = ByteArray(154).apply {
            val name = "Public fixture".encodeToByteArray()
            ByteBuffer.wrap(this).putShort(name.size.toShort()).put(name)
            this[131] = 1
            for (index in 146..153) this[index] = 1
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
            arrayOf(VaultNativeSessions::class.java)) { _, method, _ ->
            check(method.name == "beginPassphraseClose")
            ByteBuffer.allocate(36).putInt(15).array()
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
            java.util.concurrent.Executor { it.run() }, 3, renderer.operation, renderer.owner) {
                renderer.complete(it); completions++; terminal = it
            }
        set(f.activity, "nativeVault\$delegate", lazyOf(coordinator))
        set(f.activity, "walletFlow", flow)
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
                ReflectionHelpers.callInstanceMethod<Void>(f.activity, "onPause"); drain()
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
            } else if (stop) ReflectionHelpers.callInstanceMethod<Void>(f.activity, "onStop")
            else {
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
        val parent = SetupFlowOwner("a".repeat(64), "Biometrics", AndroidVaultBiometrics.Availability.NO_HARDWARE,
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
                ReflectionHelpers.callInstanceMethod<Void>(f.activity, "onPause")
            org.robolectric.Shadows.shadowOf(Looper.getMainLooper()).idle()
            assertEquals(0, cancellations)
            assertEquals(snapshot, parent.snapshot())
            ReflectionHelpers.callInstanceMethod<Void>(f.activity, "onResume")
            assertEquals(0, cancellations)
            assertTrue(owner.isCurrent)
            assertEquals(snapshot, parent.snapshot())
            ReflectionHelpers.callInstanceMethod<Void>(f.activity, "onStop")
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
            arrayOf(VaultNativeSessions::class.java)) { _, method, _ ->
            check(method.name == "beginPassphraseClose")
            ByteBuffer.allocate(36).putInt(15).array()
        } as VaultNativeSessions
        val coordinator = AndroidVaultCoordinator({ store }, AndroidRustAdmission(), f.scheduler,
            sessions, { owner }, {}, nativeAccess = SyntheticVaultNative())
        val renderer = CredentialOperationTestDriver()
        val privacy = AppPrivacyCover(f.activity, { true }, { true })
        renderer.protect = privacy::protectForOsTransition
        val flow = AndroidWalletFlow(f.activity, coordinator, java.util.concurrent.Executor { it.run() }, 1,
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
        } finally { flow.close(); owner.close() }
    }

    @Test fun screenOffRetiresSelectedContextEvenWithoutAnActiveCredentialTicket() {
        val f = Fixture()
        assertFalse(f.coordinator.isBusy)
        f.lock()
        assertTrue(f.coordinator.isBusy)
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

    @Test fun screenOffRevokesCredentialThenClearsRecoveryWithoutActivityPause() {
        val f = Fixture()
        val native = SyntheticRecoveryNative()
        val checkedSetup = CheckedRecoverySetup()
        val session by lazy { AndroidRecoverySession(native, { 100L }, AndroidRecoverySession.Mode.RESTORE) }
        var completions = 0
        val overlay = AndroidRecoveryOverlay(f.activity, { session }, AndroidVaultProfile.TEE, checkedSetup.coordinator,
            mode = AndroidRecoverySession.Mode.RESTORE, publicPhase = { _, _ -> }) {
            assertEquals(VaultFailureCode.RECOVERY_INTERRUPTED, (it.exceptionOrNull() as VaultFailure).code)
            completions++
        }
        f.showRecovery(overlay, checkedSetup)
        set(f.activity, "recoveryOverlay", overlay)
        val input = descendants(overlay).filterIsInstance<EditText>().single()
        input.setText("aaaa")
        f.lock()
        assertEquals("", input.text.toString())
        assertEquals(AndroidRecoverySession.Phase.CLOSED, session.phase)
        assertNull(overlay.parent)
        f.lock()
        assertEquals(1, completions)
        checkedSetup.close()
    }

    @Test fun screenOffClearsBothPassphraseFieldsWithoutActivityPause() {
        val f = Fixture()
        var completions = 0
        val overlay = AndroidPassphraseOverlay(f.activity, "public-lock-test", f.coordinator, { true }) {
            completions++
        }
        f.parent.addView(overlay)
        set(f.activity, "passphraseOverlay", overlay)
        val inputs = descendants(overlay).filterIsInstance<EditText>()
        assertEquals(2, inputs.size)
        inputs.forEach { it.setText("public synthetic input") }
        f.lock()
        assertTrue(inputs.all { it.text.isEmpty() })
        f.scheduler.drain()
        assertNull(overlay.parent)
        f.lock()
        assertEquals(1, completions)
    }

    @Test fun inactiveRetirementErasesPrivateInputWithoutLockingTheSelectedWalletDuringGrace() {
        val f = Fixture()
        org.robolectric.Shadows.shadowOf(f.activity.getSystemService(android.os.PowerManager::class.java)).setIsInteractive(true)
        org.robolectric.Shadows.shadowOf(f.activity.getSystemService(android.app.KeyguardManager::class.java)).setIsDeviceLocked(false)
        var locks = 0
        f.activity.lifecycleWalletLock = { locks++; true }
        val overlay = AndroidPassphraseOverlay(f.activity, "public-grace-test", f.coordinator, { true }) {}
        f.parent.addView(overlay)
        set(f.activity, "passphraseOverlay", overlay)
        val fields = descendants(overlay).filterIsInstance<EditText>()
        fields.forEach { it.setText("public synthetic input") }
        MainActivity::class.java.getDeclaredMethod("retirePrivateForInactivity", Boolean::class.javaPrimitiveType, Boolean::class.javaPrimitiveType)
            .apply { isAccessible = true }.invoke(f.activity, false, false)
        assertTrue(fields.all { it.text.isEmpty() })
        f.scheduler.drain()
        assertNull(overlay.parent)
        assertFalse(f.coordinator.isBusy)
        assertFalse(f.coordinator.hasCleanupFault)
        assertEquals(0, locks)
    }

    @Test fun temporaryInactivePreservesOperationButActualStopRevokesBothCredentialMethods() {
        for (method in WalletCredentialMethod.entries) {
            val f = Fixture()
            // This synthetic phrase owner has no generic Rust session to reset after stop.
            set(f.activity, "phraseStarting", true)
            assertFalse(AndroidVaultStorageGate.process.hasCleanupFault)
            org.robolectric.Shadows.shadowOf(f.activity.getSystemService(android.os.PowerManager::class.java)).setIsInteractive(true)
            org.robolectric.Shadows.shadowOf(f.activity.getSystemService(android.app.KeyguardManager::class.java)).setIsDeviceLocked(false)
            var locks = 0; var cancellations = 0
            f.activity.lifecycleWalletLock = { locks++; true }
            val driver = CredentialOperationTestDriver()
            val registry = CredentialOperationRegistry({ true }, {}, { _, _ -> },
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
            val retire = MainActivity::class.java.getDeclaredMethod("retirePrivateForInactivity",
                Boolean::class.javaPrimitiveType, Boolean::class.javaPrimitiveType).apply { isAccessible = true }
            retire.invoke(f.activity, false, false)
            assertTrue(registry.hasPrivateWork)
            assertEquals(0, cancellations)
            retire.invoke(f.activity, false, true)
            org.robolectric.Shadows.shadowOf(Looper.getMainLooper()).idle()
            f.scheduler.drain()
            assertEquals(1, cancellations)
            assertFalse(registry.hasPrivateWork)
            assertEquals(0, locks)
            assertFalse(AndroidVaultStorageGate.process.hasCleanupFault)
        }
    }

    @Test fun settingIoFailureRevokesActiveInputWithoutWaitingForActivityPause() {
        for (method in WalletCredentialMethod.entries) {
            val f = Fixture()
            org.robolectric.Shadows.shadowOf(f.activity.getSystemService(android.os.PowerManager::class.java)).setIsInteractive(true)
            org.robolectric.Shadows.shadowOf(f.activity.getSystemService(android.app.KeyguardManager::class.java)).setIsDeviceLocked(false)
            var locks = 0; var cancellations = 0
            f.activity.lifecycleWalletLock = { locks++; true }
            val registry = CredentialOperationRegistry({ true }, {}, { _, _ -> },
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
            val failure = MainActivity::class.java.getDeclaredMethod("cancelCredentialForScreenOff", Boolean::class.javaPrimitiveType)
                .apply { isAccessible = true }
            val settings = AndroidAutoLockSettings({ throw VaultPresentationStorageException() }, { it }, { true },
                { failure.invoke(f.activity, false) })
            val reply = object : io.flutter.plugin.common.MethodChannel.Result {
                override fun success(result: Any?) = fail("A failed read must not return a default")
                override fun error(code: String, message: String?, details: Any?) { assertEquals("auto_lock_unavailable", code) }
                override fun notImplemented() = fail("Expected native setting handling")
            }
            settings.handle(io.flutter.plugin.common.MethodCall("autoLockRead", mapOf("version" to 1)), reply)
            org.robolectric.Shadows.shadowOf(Looper.getMainLooper()).idle()
            f.scheduler.drain()
            assertFalse(registry.hasPrivateWork)
            assertEquals(1, cancellations); assertEquals(1, locks)
            assertEquals(true, org.robolectric.util.ReflectionHelpers.getField<Boolean>(f.activity, "isForeground"))
        }
    }

    @Test @Config(sdk = [30, 35]) fun screenOffConcealsAndErasesDisplayedWordsWithoutActivityPause() {
        val f = Fixture()
        val overlay = AndroidPhraseOverlay(f.activity, "public-phrase-test", f.coordinator, { true }) {
            Unit
        }
        val packet = ByteArray(52).also { it[51] = 102 }
        AndroidPhraseOverlay::class.java.getDeclaredField("words").apply { isAccessible = true }
            .set(overlay, AndroidPhraseWords(packet))
        AndroidPhraseOverlay::class.java.getDeclaredMethod("render").apply { isAccessible = true }.invoke(overlay)
        f.parent.addView(overlay)
        set(f.activity, "phraseOverlay", overlay)
        f.parent.measure(View.MeasureSpec.makeMeasureSpec(375, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(812, View.MeasureSpec.EXACTLY))
        f.parent.layout(0, 0, 375, 812)
        val cells = descendants(overlay).filterIsInstance<NativeSecretWordCell>()
        assertEquals((1..24).map { "Word $it" },
            cells.map { it.createAccessibilityNodeInfo().contentDescription.toString() })
        val grid = descendants(overlay).filterIsInstance<NativeSecretWordGrid>().single()
        assertEquals(8, grid.childCount)
        cells.forEach { cell ->
            assertNull(cell.createAccessibilityNodeInfo().text)
            assertFalse(cell.isSaveEnabled)
            assertFalse(cell.isSaveFromParentEnabled)
        }
        assertEquals("Hide secret passphrase", overlay.findViewById<View>(R.id.vault_native_phrase_close).contentDescription)
        val title = overlay.findViewById<android.widget.TextView>(R.id.vault_native_phrase_title)
        assertEquals("Your Secret Passphrase", title.text.toString())
        assertEquals(Int.MAX_VALUE, title.maxLines)
        assertNull(title.ellipsize)
        val cardHeaderLabels = descendants(overlay).filterIsInstance<android.widget.TextView>().filter {
            it.text.toString() in setOf("Words 1–24", "of 24")
        }
        assertEquals(2, cardHeaderLabels.size)
        cardHeaderLabels.forEach { label ->
            assertEquals(Int.MAX_VALUE, label.maxLines)
            assertNull(label.ellipsize)
        }
        assertTrue(title.isAccessibilityHeading)
        assertFalse(descendants(overlay).filterIsInstance<android.widget.TextView>().any {
            it.text.toString() == "Keep all 24 words in order on paper."
        })
        assertTrue(descendants(overlay).filterIsInstance<android.widget.TextView>().any {
            it.text.toString() == "Anyone who sees these words can take your funds."
        })
        assertEquals("Hide", overlay.findViewById<android.widget.Button>(R.id.vault_native_phrase_done).text)
        f.lock()
        assertTrue(packet.all { it == 0.toByte() })
        f.scheduler.drain()
        assertNull(overlay.parent)
        f.lock()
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
    @Implementation fun walletCall(command:Int,input:ByteBuffer,length:Int):ByteArray {
        check(input.isDirect && length == when (command) { 10 -> 64; 21 -> 40; else -> 32 })
        val extra = when (command) {
            22 -> checkNotNull(selectedCredential).copyOf()
            11 -> checkNotNull(selectedPresentation).copyOf()
            21 -> { checkNotNull(selectedPresentation); byteArrayOf(1, 1) }
            10 -> { checkNotNull(selectedPresentation); ByteArray(0) }
            else -> ByteArray(0).also { check(command == 6) }
        }
        return ByteBuffer.allocate(60 + extra.size).putInt(0).putInt(0).putLong(0).put(ByteArray(32))
            .putInt(0).putInt(0).putInt(extra.size).put(extra).array()
    }

    @Implementation fun vaultDictionary(): ByteArray = SyntheticRecoveryNative().dictionary()
    companion object {
        var selectedCredential: ByteArray? = null
        var selectedPresentation: ByteArray? = null
        @JvmStatic @Implementation fun __staticInitializer__() {
            val constructor = NativeBridge::class.java.getDeclaredConstructor().apply { isAccessible = true }
            ReflectionHelpers.setStaticField(NativeBridge::class.java, "INSTANCE", constructor.newInstance())
        }
    }
}
