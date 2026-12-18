package com.keplr.vizor.vault

import android.os.Looper
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.util.ReflectionHelpers

/** Real observer and encrypted log, with synthetic native identity/crypto and engine boundaries. */
@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35], shadows = [WorkFlutterActivity::class,
    WorkFlutterEngine::class, WorkDartExecutor::class, WorkActivity::class, WorkNativeBridge::class])
class CredentialWorkSecurityLogTest {
    @get:Rule val temporary = TemporaryFolder()
    private val driver = CredentialWorkCompletionTest()
    private lateinit var log: WalletSecurityLog
    private val rust = FakeSecurityLogRust()
    private var previous: WalletSecurityLog? = null

    @Before fun installRealObserver() {
        WorkNativeBridge.context = 1; WorkNativeBridge.session = 1; WorkNativeBridge.wallet = 11
        log = WalletSecurityLog(temporary.newFolder().toPath(), { 20_000L }, { it() }, rust::call)
        previous = ReflectionHelpers.getStaticField(WalletSecurityLog::class.java, "instance")
        ReflectionHelpers.setStaticField(WalletSecurityLog::class.java, "instance", log)
        driver.installChannel()
        assertNotNull("Fixture must have an eligible native base selection", driver.activity.captureSecurityLogTicket())
    }

    @After fun restoreLog() {
        ReflectionHelpers.setStaticField(WalletSecurityLog::class.java, "instance", previous)
        ReflectionHelpers.getField<java.util.concurrent.ExecutorService>(driver.activity, "probeExecutor").shutdown()
    }

    private fun events(): List<SecurityEventKind> {
        var events: List<SecurityLogEvent>? = null
        log.readAsync(AndroidSecurityLogTicket(ByteArray(16) { 11 }, "0100000000000000")) { events = it.getOrThrow() }
        return checkNotNull(events).map { it.kind }
    }

    @Test fun autoLockChannelRecordsChangedRelayedValuesButNotReadsNoOpsOrInvalidWrites() {
        WorkNativeBridge.autoLockDelay = 30
        val codec = StandardMethodCodec.INSTANCE
        fun call(method: String, arguments: Any?): Any? {
            var response: Any? = null
            var completed = false
            WorkDartExecutor.messenger.handlers.getValue("com.keplr.vizor.vault/native").onMessage(
                codec.encodeMethodCall(MethodCall(method, arguments)).apply { flip() },
            ) { encoded ->
                response = try { codec.decodeEnvelope(checkNotNull(encoded).duplicate().apply { flip() }) }
                    catch (error: io.flutter.plugin.common.FlutterException) { error.code }
                completed = true
            }
            val deadline = System.nanoTime() + 5_000_000_000L
            while (!completed && System.nanoTime() < deadline) {
                shadowOf(Looper.getMainLooper()).idle()
                if (!completed) Thread.sleep(2)
            }
            assertTrue("Native channel reply did not complete", completed)
            return response
        }
        for (delay in listOf(60, 60, 0, 30)) {
            val packet = mapOf("version" to 1, "delaySeconds" to delay)
            assertEquals(packet, call("autoLockSet", packet))
            assertEquals(delay, WorkNativeBridge.autoLockDelay)
        }
        assertEquals(mapOf("version" to 1, "delaySeconds" to 30), call("autoLockRead", mapOf("version" to 1)))
        assertEquals("invalid_argument", call("autoLockSet", mapOf("version" to 1, "delaySeconds" to true)))
        assertEquals(List(3) { SecurityEventKind.SETTINGS }, events())
    }

    @Test fun autoLockObserverRejectsHiddenReplacedClosedBackgroundAndFailedCompletions() {
        for (change in listOf("hiddenAtStart", "hiddenAtEnd", "wallet", "session", "closed", "background", "error")) {
            WorkNativeBridge.context = 1; WorkNativeBridge.session = 1; WorkNativeBridge.wallet = 11
            ReflectionHelpers.setField(driver.activity, "isForeground", true)
            WorkNativeBridge.autoLockDelay = 30
            if (change == "hiddenAtStart") WorkNativeBridge.context = 2
            val packet = mapOf("version" to 1, "delaySeconds" to 60)
            var deliveries = 0
            val reply = object : MethodChannel.Result {
                override fun success(result: Any?) { deliveries++ }
                override fun error(code: String, message: String?, details: Any?) { deliveries++ }
                override fun notImplemented() = fail("Expected completion")
            }
            val wrapped = AndroidWalletSecurityLogObserver(driver.activity).wrap(MethodCall("autoLockSet", packet), reply)
            WorkNativeBridge.autoLockDelay = 60
            when (change) {
                "hiddenAtStart" -> WorkNativeBridge.context = 1
                "hiddenAtEnd" -> WorkNativeBridge.context = 2
                "wallet" -> WorkNativeBridge.wallet = 12
                "session" -> WorkNativeBridge.session = 2
                "closed" -> WorkNativeBridge.context = 0
                "background" -> ReflectionHelpers.setField(driver.activity, "isForeground", false)
            }
            if (change == "error") wrapped.error("auto_lock_unavailable", null, null) else wrapped.success(packet)
            assertEquals(1, deliveries)
            assertTrue(change, events().isEmpty())
        }
    }

    @Test fun autoLockObserverWritesOnlyOnceForDuplicateSuccess() {
        WorkNativeBridge.autoLockDelay = 30
        val packet = mapOf("version" to 1, "delaySeconds" to 60)
        val reply = object : MethodChannel.Result {
            override fun success(result: Any?) {}
            override fun error(code: String, message: String?, details: Any?) = fail(code)
            override fun notImplemented() = fail("Expected completion")
        }
        val wrapped = AndroidWalletSecurityLogObserver(driver.activity).wrap(MethodCall("autoLockSet", packet), reply)
        WorkNativeBridge.autoLockDelay = 60
        wrapped.success(packet); wrapped.success(packet)
        assertEquals(listOf(SecurityEventKind.SETTINGS), events())
    }

    @Test fun directBiometricCompletionWritesExactlyOneSettingsEvent() {
        driver.start()
        val result = checkNotNull(WorkActivity.pending)
        result.success(mapOf("version" to 1, "status" to "configured"))
        result.success(mapOf("version" to 1, "status" to "configured"))
        assertEquals(listOf(SecurityEventKind.SETTINGS), events())
    }

    @Test fun credentialContinuationWritesOnlyAfterItsActualNativeCompletion() {
        val initial = driver.start()
        val result = checkNotNull(WorkActivity.pending)
        val owner = result.admit({ true }, {})
        var worker: ((Result<ByteArray?>) -> Unit)? = null
        // Capture the submitted capability from the actual encoded work-channel reply.
        val replies = mutableListOf<CredentialOperationStep>()
        owner.credential(CredentialSecurityRequest(result.operation, WalletPasscodePurpose.REAUTHORIZE,
            WalletCredentialMethod.PIN, { true }, { null }, { _, completed -> worker = completed },
            { it(Result.success(Unit)) }, completed = { result.success(mapOf("version" to 1, "status" to "configured")) }))
        assertTrue(events().isEmpty())
        val token = ((initial.single() as Map<*, *>)["token"] as ByteArray).copyOf()
        owner.submit(CredentialOperationCommand.Submit(result.operation, token, WalletCredentialMethod.PIN,
            byteArrayOf(49, 50, 51, 52, 53, 54), null, false), replies::add)
        checkNotNull(worker)(Result.success(null)); shadowOf(Looper.getMainLooper()).idle()
        assertEquals("done", replies.single().fields()["next"])
        assertEquals(listOf(SecurityEventKind.SETTINGS), events())
    }

    @Test fun cancelledHiddenAndReplacedSelectionsNeverWriteSettingsEvents() {
        for (change in listOf("cancelled", "hidden", "wallet", "session")) {
            WorkNativeBridge.context = 1; WorkNativeBridge.session = 1; WorkNativeBridge.wallet = 11
            driver.start(mapOf("version" to 1, "operation" to (when (change) {
                "cancelled" -> "1"; "hidden" -> "2"; "wallet" -> "3"; else -> "4"
            }).repeat(64)))
            when (change) {
                "hidden" -> WorkNativeBridge.context = 2
                "wallet" -> WorkNativeBridge.wallet = 12
                "session" -> WorkNativeBridge.session = 2
            }
            checkNotNull(WorkActivity.pending).success(mapOf("version" to 1,
                "status" to if (change == "cancelled") "cancelled" else "configured"))
            assertTrue(events().isEmpty())
        }
    }

    private fun complete(method: String, value: Map<String, Any>) {
        val observer = AndroidWalletSecurityLogObserver(driver.activity)
        val registry = CredentialOperationRegistry(PrivateWorkEffects { TestPrivateWork() }, { true }, {}, { _, _ -> },
            { it(CredentialOperationReply.Attached) }, { CredentialOperationReply.Privacy(AppPrivacyReadyStatus.UNSAFE) })
        val reply = object : MethodChannel.Result {
            override fun success(result: Any?) {}
            override fun error(code: String, message: String?, details: Any?) = fail(code)
            override fun notImplemented() = fail("Expected completion")
        }
        val admission = CredentialOperationAdmission("6".repeat(64), registry, reply,
            observeCompletion = { observer.wrap(MethodCall(method, null), it) })
        admission.admit({ true }, {})
        admission.success(value)
    }

    @Test fun phraseAuthorizationFollowedByCancellationOrReadFailureNeverRecordsAView() {
        complete("configureVaultSigningSettings", mapOf("version" to 1, "status" to "configured"))
        complete("launchPhraseView", mapOf("version" to 1, "id" to "0".repeat(64), "status" to "cancelled"))
        complete("launchPhraseView", mapOf("version" to 1, "id" to "0".repeat(64), "status" to "readAuthorized"))
        // The later word read may be cancelled or fail; authorization alone is not a view.
        assertEquals(listOf(SecurityEventKind.SETTINGS), events())
    }

    @Test fun extraWordSigningGoesToRustMemoryOnly() {
        WorkNativeBridge.context = 2
        complete("finishSharedSpend", mapOf("phase" to "response"))
        WorkNativeBridge.context = 1
        assertTrue(events().isEmpty())
        assertEquals(listOf(3), rust.hidden.map { it[0].toInt() })
    }

    @Test fun wrongEntriesReportedWhileTheExtraWordVaultIsOpenWaitForTheStandardLog() {
        WorkNativeBridge.context = 2
        driver.activity.recordClearedFailures(4)
        // Longer than the immediate retries.
        shadowOf(Looper.getMainLooper()).idleFor(java.time.Duration.ofSeconds(10))
        assertTrue(events().isEmpty())
        assertTrue(rust.hidden.isEmpty())
        WorkNativeBridge.context = 1
        // The next Security log request from the standard vault records the waiting count.
        var replied = false
        AndroidWalletSecurityLogObserver(driver.activity).handle(
            MethodCall("securityLogRecordSignal", mapOf("version" to 1, "session" to "0100000000000000", "kind" to 4)),
            object : MethodChannel.Result {
                override fun success(result: Any?) { replied = true }
                override fun error(code: String, message: String?, details: Any?) = fail(code)
                override fun notImplemented() = fail("Expected completion")
            })
        shadowOf(Looper.getMainLooper()).idle()
        assertTrue(replied)
        assertEquals(listOf(SecurityEventKind.FAILED_UNLOCK, SecurityEventKind.NETWORK).toSet(), events().toSet())
    }

    @Test fun aWaitingCountOutlivesTheActivityThatReceivedIt() {
        val listener = ClearedFailureReports.listener
        try {
            // No Activity is listening, as between destruction and recreation.
            ClearedFailureReports.listener = null
            ClearedFailureReports.publish(5)
            assertTrue(events().isEmpty())
            driver.activity.flushClearedFailures()
            shadowOf(Looper.getMainLooper()).idle()
            assertEquals(listOf(SecurityEventKind.FAILED_UNLOCK), events())
            assertEquals(0, ClearedFailureReports.pending())
        } finally { ClearedFailureReports.listener = listener }
    }

    @Test fun aFailedWriteOfTheWaitingCountPutsItBack() {
        val listener = ClearedFailureReports.listener
        val jobs = mutableListOf<() -> Unit>()
        // A file where the log directory should be: every write fails.
        ReflectionHelpers.setStaticField(WalletSecurityLog::class.java, "instance",
            WalletSecurityLog(temporary.newFile().toPath(), { 20_000L }, { jobs += it }, rust::call))
        try {
            ClearedFailureReports.listener = null
            ClearedFailureReports.publish(4)
            driver.activity.flushClearedFailures()
            shadowOf(Looper.getMainLooper()).idle()
            // Taken for the queued write, then put back when that write fails.
            assertEquals(0, ClearedFailureReports.pending())
            assertEquals(1, jobs.size)
            jobs.removeAt(0)()
            assertEquals(4, ClearedFailureReports.pending())
        } finally {
            ClearedFailureReports.listener = listener
            ClearedFailureReports.take()
        }
    }

    @Test fun openingTheLogWritesAWaitingCountBeforeReadingIt() {
        val listener = ClearedFailureReports.listener
        try {
            // A count left waiting while the extra-word vault was open.
            ClearedFailureReports.listener = null
            ClearedFailureReports.publish(4)
            var reply: Any? = null
            AndroidWalletSecurityLogObserver(driver.activity).handle(
                MethodCall("securityLogRead", mapOf("version" to 1, "session" to "0100000000000000")),
                object : MethodChannel.Result {
                    override fun success(result: Any?) { reply = result }
                    override fun error(code: String, message: String?, details: Any?) = fail(code)
                    override fun notImplemented() = fail("Expected completion")
                })
            shadowOf(Looper.getMainLooper()).idle()
            val events = (reply as Map<*, *>)["events"] as List<*>
            assertEquals(8, (events.first() as Map<*, *>)["kind"])
            assertEquals(4, (events.first() as Map<*, *>)["count"])
        } finally { ClearedFailureReports.listener = listener }
    }

    @Test fun signingAndCredentialChangesRecordTheirRawPurposeAndExactMutationSuccessor() {
        for (method in listOf("finishSharedSpend", "launchVaultPasscodeChange")) {
            val observer = AndroidWalletSecurityLogObserver(driver.activity)
            val registry = CredentialOperationRegistry(PrivateWorkEffects { TestPrivateWork() }, { true }, {}, { _, _ -> },
                { it(CredentialOperationReply.Attached) }, { CredentialOperationReply.Privacy(AppPrivacyReadyStatus.UNSAFE) })
            var calls = 0
            val reply = object : MethodChannel.Result {
                override fun success(result: Any?) { calls++ }
                override fun error(code: String, message: String?, details: Any?) = fail(code)
                override fun notImplemented() = fail("Expected completion")
            }
            val admission = CredentialOperationAdmission("5".repeat(64), registry, reply,
                observeCompletion = { observer.wrap(MethodCall(method, null), it) })
            admission.admit({ true }, {})
            val purpose = if (method == "finishSharedSpend") mapOf("phase" to "response") else {
                WorkNativeBridge.session = 2
                mapOf("status" to "changed")
            }
            admission.success(purpose); admission.success(purpose)
            assertEquals(1, calls)
        }
        assertEquals(listOf(SecurityEventKind.SETTINGS, SecurityEventKind.SIGNED), events())
    }
}
