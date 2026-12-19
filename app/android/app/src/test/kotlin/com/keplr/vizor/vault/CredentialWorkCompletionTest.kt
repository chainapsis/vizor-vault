package com.keplr.vizor.vault

import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.Implementation
import org.robolectric.annotation.Implements
import org.robolectric.util.ReflectionHelpers

/** Exercises the installed work-channel handler, replacing only engine and native-purpose work. */
@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35], shadows = [WorkFlutterActivity::class,
    WorkFlutterEngine::class, WorkDartExecutor::class, WorkActivity::class, WorkLogObserver::class,
    WorkNativeBridge::class])
class CredentialWorkCompletionTest {
    private val operation = "8".repeat(64)
    private val codec = StandardMethodCodec.INSTANCE
    internal lateinit var activity: MainActivity

    @Before fun installChannel() {
        WorkNativeBridge.__staticInitializer__()
        WorkDartExecutor.messenger = WorkMessenger()
        WorkActivity.pending = null
        WorkLogObserver.observed.clear()
        activity = testMainActivityController().get()
        TestActivityPrivateWork(activity)
        activity.setContentView(android.widget.FrameLayout(activity))
        ReflectionHelpers.setField(activity, "isForeground", true)
        shadowOf(activity.getSystemService(android.os.PowerManager::class.java)).setIsInteractive(true)
        shadowOf(activity.getSystemService(android.app.KeyguardManager::class.java)).setIsDeviceLocked(false)
        activity.configureFlutterEngine(uninitialized(FlutterEngine::class.java))
    }

    internal fun start(arguments: Any? = mapOf("operation" to operation, "version" to 1)): MutableList<Any?> =
        send("configureVaultBiometrics", arguments)

    private fun send(method: String, arguments: Any?): MutableList<Any?> {
        val replies = mutableListOf<Any?>()
        WorkDartExecutor.messenger.handlers.getValue("com.keplr.vizor.vault/native").onMessage(
            codec.encodeMethodCall(MethodCall(method, arguments)).apply { flip() },
        ) { encoded ->
            val copy = checkNotNull(encoded).duplicate().apply { flip() }
            replies += try { codec.decodeEnvelope(copy) }
                catch (error: io.flutter.plugin.common.FlutterException) { error.code }
        }
        return replies
    }

    @Test fun operationOnlyBiometricRequestReachesTheNativeSettingsOwner() {
        val replies = start(mapOf("operation" to operation))
        assertNotNull("Operation-only request must reach native biometric admission: $replies", WorkActivity.pending)
        assertTrue(replies.isEmpty())
    }

    @Test fun versionOneCompanionBiometricRequestReachesTheNativeSettingsOwner() {
        // #196 PlatformVaultClient.configureBiometrics sends version:1 before the runner adds operation.
        val replies = start(mapOf("operation" to operation, "version" to 1))
        assertNotNull("Exact companion request must reach native biometric admission: $replies", WorkActivity.pending)
        assertTrue(replies.isEmpty())
    }

    @Test fun malformedAndExtraBiometricArgumentsNeverReachNativeSettings() {
        for (arguments in listOf(null, emptyMap<String, Any>(), mapOf("operation" to "bad"),
            mapOf("operation" to operation, "extra" to true),
            mapOf("operation" to operation, "version" to 2),
            mapOf("operation" to operation, "version" to 1L),
            mapOf("operation" to operation, "version" to 1.0),
            mapOf("operation" to operation, "version" to true),
            mapOf("operation" to operation, "version" to 1, "extra" to true))) {
            WorkActivity.pending = null
            assertEquals(listOf("invalid_argument"), start(arguments))
            assertNull(WorkActivity.pending)
        }
    }

    @Test fun receiveAddressesReachTheAccountRevealStartOnlyAsACredentialOperation() {
        // Routed to the account reveal parser: a malformed id is refused before admission.
        assertEquals(listOf("invalid_argument"), send("revealReceiveAddress",
            mapOf("operation" to operation, "version" to 1, "id" to "zz")))
        // Without its credential operation it is never admitted.
        assertEquals(listOf("invalid_argument"), send("revealReceiveAddress",
            mapOf("version" to 1, "id" to "a".repeat(64))))
        assertTrue(WorkLogObserver.observed.isEmpty())
    }

    @Test fun quantumStorageAccountQrReachesTheAccountRevealStartOnlyAsACredentialOperation() {
        // Routed to the account reveal parser: a malformed id is refused before admission.
        assertEquals(listOf("invalid_argument"), send("revealQuantumSafeAccount",
            mapOf("operation" to operation, "version" to 1, "id" to "zz")))
        // Without its credential operation it is never admitted.
        assertEquals(listOf("invalid_argument"), send("revealQuantumSafeAccount",
            mapOf("version" to 1, "id" to "a".repeat(64))))
        assertTrue(WorkLogObserver.observed.isEmpty())
    }

    @Test fun directPurposeCompletionIsObservedBeforeItsDoneEnvelope() {
        val replies = start()
        val result = checkNotNull(WorkActivity.pending) { "Native admission refused: $replies" }
        val purpose = mapOf("version" to 1, "status" to "configured")
        result.success(purpose)
        assertEquals(listOf(purpose), WorkLogObserver.observed)
        assertEquals("done", (replies.single() as Map<*, *>)["next"])
    }

    @Test fun credentialChallengeDoesNotConsumeThePurposeCompletionObserver() {
        val replies = start()
        val result = checkNotNull(WorkActivity.pending) { "Native admission refused: $replies" }
        val owner = result.admit({ true }, {})
        var worker: ((Result<ByteArray?>) -> Unit)? = null
        val purpose = mapOf("version" to 1, "status" to "configured")
        owner.credential(CredentialSecurityRequest(operation, WalletPasscodePurpose.REAUTHORIZE,
            WalletCredentialMethod.PIN, { true }, { null }, { _, completed -> worker = completed },
            { it(Result.success(Unit)) }, completed = { result.success(purpose) }))
        assertEquals("needCredential", (replies.single() as Map<*, *>)["next"])
        assertTrue("A challenge is not a native purpose completion", WorkLogObserver.observed.isEmpty())
        val need = replies.single() as Map<*, *>
        val resumed = mutableListOf<CredentialOperationStep>()
        owner.submit(CredentialOperationCommand.Submit(operation, (need["token"] as ByteArray).copyOf(),
            WalletCredentialMethod.PIN, byteArrayOf(49, 50, 51, 52, 53, 54), null, false), resumed::add)
        checkNotNull(worker)(Result.success(null))
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(listOf(purpose), WorkLogObserver.observed)
        assertEquals("done", resumed.single().fields()["next"])
    }
}

internal fun <T> uninitialized(type: Class<T>): T {
    return org.robolectric.shadow.api.Shadow.newInstanceOf(type)
}

internal class WorkMessenger : BinaryMessenger {
    val handlers = mutableMapOf<String, BinaryMessenger.BinaryMessageHandler>()
    override fun send(channel: String, message: ByteBuffer?) = Unit
    override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) = Unit
    override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) {
        if (handler == null) handlers.remove(channel) else handlers[channel] = handler
    }
}

@Implements(value = FlutterActivity::class, isInAndroidSdk = false)
open class WorkFlutterActivity : org.robolectric.shadows.ShadowActivity() {
    @Implementation fun configureFlutterEngine(engine: FlutterEngine) = Unit
}

@Implements(value = FlutterEngine::class, isInAndroidSdk = false)
class WorkFlutterEngine {
    @Implementation fun getDartExecutor(): DartExecutor = uninitialized(DartExecutor::class.java)
    @Implementation fun getPlatformViewsController() = io.flutter.plugin.platform.PlatformViewsController()
}

@Implements(value = DartExecutor::class, isInAndroidSdk = false)
class WorkDartExecutor {
    @Implementation fun getBinaryMessenger(): BinaryMessenger = messenger
    companion object { internal lateinit var messenger: WorkMessenger }
}

@Implements(value = MainActivity::class, isInAndroidSdk = false)
internal class WorkActivity : WorkFlutterActivity() {
    @Implementation fun configureVaultBiometrics(result: MethodChannel.Result, policy: WalletSigningPolicy?) {
        pending = result as CredentialOperationAdmission
    }
    companion object { internal var pending: CredentialOperationAdmission? = null }
}

/** Captures exactly the values delivered to the existing one-shot completion observer. */
@Implements(value = AndroidWalletSecurityLogObserver::class, isInAndroidSdk = false)
class WorkLogObserver {
    @Implementation fun wrap(call: MethodCall, original: MethodChannel.Result): MethodChannel.Result =
        object : MethodChannel.Result {
            override fun success(result: Any?) { observed += result; original.success(result) }
            override fun error(code: String, message: String?, details: Any?) = original.error(code, message, details)
            override fun notImplemented() = original.notImplemented()
        }
    companion object { internal val observed = mutableListOf<Any?>() }
}

@Implements(value = NativeBridge::class, isInAndroidSdk = false)
class WorkNativeBridge {
    @Implementation fun call(payload: ByteArray): ByteArray = LifecycleResetTestBridge().call(payload)
    @Implementation fun storageInstall(area: Int, path: ByteArray): Int = VaultStatusCode.OK
    @Implementation fun policySettingLogged(setting: Int, op: Int, value: Int, facts: Int, localDay: Int): ByteArray {
        val packet = ByteBuffer.allocate(12)
        if (setting == PolicySetting.AUTO_LOCK) {
            var flags = 0
            if (op == PolicyOp.SET) {
                val changed = autoLockDelay != value
                autoLockDelay = value
                if (changed && context in 1..2 && (facts and AdmissionFact.FOREGROUND) != 0 &&
                    (facts and AdmissionFact.CLEANUP_FAULT) == 0 && localDay in 0..VaultLimits.SECURITY_LOG_MAX_DAY) {
                    recordedEvents += SecurityEventKind.SETTINGS
                    flags = SecurityFlag.LOG_FLUSH
                }
            }
            return packet.putInt(VaultStatusCode.OK).putInt(autoLockDelay).putInt(flags).array()
        }
        if (setting == PolicySetting.ONE_TIME_ADDRESS_VERIFICATION) {
            var flags = 0
            if (op == PolicyOp.SET) {
                val next = if (value != 0) 1 else 0
                val changed = oneTimeEnabled != next
                oneTimeEnabled = next
                if (changed && context in 1..2 && (facts and AdmissionFact.FOREGROUND) != 0 &&
                    (facts and AdmissionFact.CLEANUP_FAULT) == 0 && localDay in 0..VaultLimits.SECURITY_LOG_MAX_DAY) {
                    recordedEvents += SecurityEventKind.SETTINGS
                    flags = SecurityFlag.LOG_FLUSH
                }
            }
            return packet.putInt(VaultStatusCode.OK).putInt(oneTimeEnabled).putInt(flags).array()
        }
        return packet.putInt(VaultStatusCode.INVALID_INPUT).putInt(0).putInt(0).array()
    }
    @Implementation fun securityEvent(event: Int, facts: Int, arg: Long, localDay: Int): ByteArray =
        securityLogState.event(event, facts, arg, localDay, context, session.toLong())
    @Implementation fun securitySignal(source: Int, sessionBytes: ByteArray, localDay: Int, facts: Int): ByteArray =
        securityLogState.signal(source, sessionBytes, localDay, facts, context, session.toLong())
    @Implementation fun securityLogFlush(): Int = securityLogState.flush()
    @Implementation fun securityLogRead(sessionBytes: ByteArray, localDay: Int, facts: Int): ByteArray =
        securityLogState.read(sessionBytes, localDay, facts, context, session.toLong())
    @Implementation fun passphraseStatus(): ByteArray = ByteBuffer.allocate(16).putInt(0).putInt(context).putLong(1).array()
    @Implementation fun walletCall(command: Int, input: ByteBuffer, length: Int): ByteArray {
        var outcome = 0
        val extra = when (command) {
            // Like Rust presentation(), refused while an extra-word context is open.
            11 -> if (context != 1) ByteArray(0).also { outcome = 1 } else ByteArray(149).apply {
                val name = "Public fixture".encodeToByteArray()
                ByteBuffer.wrap(this).putShort(name.size.toShort()).put(name)
                this[131] = 1
                this[141] = session
            }
            15 -> byteArrayOf(session) + ByteArray(7)
            // The extra-word context's generation, only while one is open.
            32 -> if (context == 2) ByteArray(8) { 2 } else ByteArray(0).also { outcome = 1 }
            22 -> byteArrayOf(1) + ByteArray(16) { wallet }
            25 -> ByteArray(0).also {
                val source = input.duplicate()
                val fields = List(8) { ByteArray(source.int).also(source::get) }
                if (context != 1 || !fields[6].contentEquals(byteArrayOf(session) + ByteArray(7)) ||
                    !fields[7].contentEquals(ByteArray(16) { wallet })) outcome = 1
            }
            else -> error("Unexpected native command $command")
        }
        return ByteBuffer.allocate(60 + extra.size).putInt(0).putInt(outcome).putLong(0).put(ByteArray(32))
            .putInt(0).putInt(0).putInt(extra.size).put(extra).array()
    }
    companion object {
        internal var context = 1
        internal var session: Byte = 1
        internal var wallet: Byte = 11
        internal var autoLockDelay = 30
        internal var oneTimeEnabled = 0
        internal val recordedEvents = mutableListOf<SecurityEventKind>()
        internal var securityLogState = StrictFakeSecurityLogOwner()
        @JvmStatic @Implementation fun __staticInitializer__() {
            val constructor = NativeBridge::class.java.getDeclaredConstructor().apply { isAccessible = true }
            ReflectionHelpers.setStaticField(NativeBridge::class.java, "INSTANCE", constructor.newInstance())
        }
    }
}
