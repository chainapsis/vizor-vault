package com.keplr.vizor.vault

import android.os.Looper
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import android.view.WindowManager
import io.flutter.embedding.engine.FlutterEngine
import java.io.File
import java.lang.reflect.Proxy
import java.nio.ByteBuffer
import java.util.concurrent.ExecutorService
import javax.crypto.Cipher
import java.nio.ByteOrder
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.util.ReflectionHelpers

/**
 * Strict mirror of Rust's `storage/security_log.rs` contract for JVM Robolectric
 * tests where `libvault_mobile.so` is not loaded. Refuses every input Rust refuses.
 */
internal class StrictFakeSecurityLogOwner {
    private data class Capture(val source: Int, val session: Long, val hidden: Boolean, val wallet: Byte)
    internal data class Row(val kind: Int, val day: Int, val count: Int)
    private data class Job(val hidden: Boolean, val kind: Int, val day: Int, val count: Int, val wallet: Int)

    private var nextTicket = 0L
    private val captures = mutableMapOf<Long, Capture>()
    private val queue = ArrayDeque<Job>()
    val baseRows = mutableListOf<Row>()
    val hiddenRows = mutableListOf<Row>()
    val retiredWallets = mutableSetOf<Int>()
    var flushCalls = 0
    var waitingFailures = 0

    private val knownFacts = AdmissionFact.FOREGROUND or AdmissionFact.CLEANUP_FAULT
    private fun validFacts(facts: Int) = (facts and knownFacts.inv()) == 0
    private fun admitted(facts: Int) =
        (facts and AdmissionFact.FOREGROUND) != 0 && (facts and AdmissionFact.CLEANUP_FAULT) == 0
    private fun validDay(day: Int) = day in 0..VaultLimits.SECURITY_LOG_MAX_DAY

    private fun packet(status: Int, flags: Int = 0, ticket: Long = 0): ByteArray =
        ByteBuffer.allocate(32).putInt(status).putInt(0).putInt(0).putInt(flags).putLong(ticket).putLong(0).array()

    private fun kindForSource(source: Int): Int? = when (source) {
        SecuritySource.SETUP_CREATED -> SecurityEventKind.CREATED.tag
        SecuritySource.SETUP_RESTORED -> SecurityEventKind.RESTORED.tag
        SecuritySource.ROUND_RESPONSE -> SecurityEventKind.SIGNED.tag
        SecuritySource.PASSCODE_CHANGED,
        SecuritySource.BIOMETRICS_CONFIGURED,
        SecuritySource.SIGNING_SETTINGS_CONFIGURED -> SecurityEventKind.SETTINGS.tag
        SecuritySource.PHRASE_PUBLISHED -> SecurityEventKind.PHRASE_VIEWED.tag
        SecuritySource.NETWORK -> SecurityEventKind.NETWORK.tag
        SecuritySource.IGNORED -> SecurityEventKind.IGNORED.tag
        else -> null
    }

    private fun allowsBegin(source: Int) = source in setOf(
        SecuritySource.ROUND_RESPONSE,
        SecuritySource.PASSCODE_CHANGED,
        SecuritySource.BIOMETRICS_CONFIGURED,
        SecuritySource.SIGNING_SETTINGS_CONFIGURED,
        SecuritySource.PHRASE_PUBLISHED,
    )
    private fun allowsRecord(source: Int) = source in setOf(SecuritySource.SETUP_CREATED, SecuritySource.SETUP_RESTORED)
    private fun allowsSignal(source: Int) = source in setOf(SecuritySource.NETWORK, SecuritySource.IGNORED)
    private fun allowsHidden(source: Int) = source in setOf(
        SecuritySource.ROUND_RESPONSE, SecuritySource.NETWORK, SecuritySource.IGNORED,
    )

    fun event(event: Int, facts: Int, arg: Long, localDay: Int, context: Int, session: Long): ByteArray {
        if (!validFacts(facts)) return packet(VaultStatusCode.INVALID_INPUT)
        val hidden = context == 2
        val open = context in 1..2
        return when (event) {
            SecurityEvent.BEGIN -> {
                if (!allowsBegin(arg.toInt())) return packet(VaultStatusCode.INVALID_INPUT)
                if (!admitted(facts) || !open || (hidden && !allowsHidden(arg.toInt()))) return packet(VaultStatusCode.OK)
                val id = ++nextTicket
                captures[id] = Capture(arg.toInt(), session, hidden, WorkNativeBridge.wallet)
                packet(VaultStatusCode.OK, ticket = id)
            }
            SecurityEvent.END -> {
                val capture = captures.remove(arg)
                if (!validDay(localDay)) return packet(VaultStatusCode.INVALID_INPUT)
                if (capture == null || !admitted(facts) || !open) return packet(VaultStatusCode.OK)
                val expected = if (capture.source == SecuritySource.PASSCODE_CHANGED) capture.session + 1 else capture.session
                if (session != expected || hidden != capture.hidden || (!hidden && WorkNativeBridge.wallet != capture.wallet)) {
                    return packet(VaultStatusCode.OK)
                }
                val kind = kindForSource(capture.source) ?: return packet(VaultStatusCode.OK)
                if (queue.size < 64) queue.addLast(Job(hidden, kind, localDay, 1, WorkNativeBridge.wallet.toInt()))
                packet(VaultStatusCode.OK, flags = if (queue.isNotEmpty()) SecurityFlag.LOG_FLUSH else 0)
            }
            SecurityEvent.CANCEL -> {
                captures.remove(arg)
                packet(VaultStatusCode.OK)
            }
            SecurityEvent.RECORD -> {
                if (!allowsRecord(arg.toInt()) || !validDay(localDay)) return packet(VaultStatusCode.INVALID_INPUT)
                if (!admitted(facts) || context != 1) return packet(VaultStatusCode.OK)
                val kind = kindForSource(arg.toInt()) ?: return packet(VaultStatusCode.OK)
                if (queue.size < 64) queue.addLast(Job(false, kind, localDay, 1, WorkNativeBridge.wallet.toInt()))
                packet(VaultStatusCode.OK, flags = if (queue.isNotEmpty()) SecurityFlag.LOG_FLUSH else 0)
            }
            SecurityEvent.FLUSH_PENDING -> {
                if (arg != 0L || !validDay(localDay)) return packet(VaultStatusCode.INVALID_INPUT)
                if (admitted(facts) && context == 1 && waitingFailures > 0 && queue.size < 64) {
                    queue.addLast(Job(false, SecurityEventKind.FAILED_UNLOCK.tag, localDay, waitingFailures, WorkNativeBridge.wallet.toInt()))
                    waitingFailures = 0
                }
                packet(VaultStatusCode.OK, flags = if (queue.isNotEmpty()) SecurityFlag.LOG_FLUSH else 0)
            }
            else -> packet(VaultStatusCode.INVALID_INPUT)
        }
    }

    fun signal(source: Int, sessionBytes: ByteArray, localDay: Int, facts: Int, context: Int, session: Long): ByteArray {
        if (!allowsSignal(source) || !validFacts(facts) || !validDay(localDay) || sessionBytes.size != 8) {
            return packet(VaultStatusCode.INVALID_INPUT)
        }
        val expected = ByteBuffer.wrap(sessionBytes).order(ByteOrder.LITTLE_ENDIAN).long
        if (expected == 0L) return packet(VaultStatusCode.INVALID_INPUT)
        if (!admitted(facts) || context !in 1..2 || expected != session) return packet(VaultStatusCode.UNAVAILABLE)
        val hidden = context == 2
        if (!hidden && waitingFailures > 0 && queue.size < 64) {
            queue.addLast(Job(false, SecurityEventKind.FAILED_UNLOCK.tag, localDay, waitingFailures, WorkNativeBridge.wallet.toInt()))
            waitingFailures = 0
        }
        if (queue.size < 64) queue.addLast(Job(hidden, kindForSource(source)!!, localDay, 1, WorkNativeBridge.wallet.toInt()))
        return packet(VaultStatusCode.OK, flags = if (queue.isNotEmpty()) SecurityFlag.LOG_FLUSH else 0)
    }

    fun flush(context: Int = 1): Int {
        flushCalls++
        if (context !in 1..2) { queue.clear(); return VaultStatusCode.OK }
        while (queue.isNotEmpty()) {
            val job = queue.removeFirst()
            if (!job.hidden && job.wallet in retiredWallets) continue
            if (job.hidden != (context == 2)) continue
            val target = if (job.hidden) hiddenRows else baseRows
            if (target.isNotEmpty() && target[0].kind == job.kind && target[0].day == job.day) {
                target[0] = Row(target[0].kind, target[0].day, (target[0].count + job.count).coerceAtMost(255))
            } else target.add(0, Row(job.kind, job.day, job.count))
        }
        return VaultStatusCode.OK
    }

    fun read(sessionBytes: ByteArray, localDay: Int, facts: Int, context: Int, session: Long): ByteArray {
        fun empty(status: Int) = ByteBuffer.allocate(4).putInt(status).array()
        if (!validFacts(facts) || !validDay(localDay) || sessionBytes.size != 8) return empty(VaultStatusCode.INVALID_INPUT)
        val expected = ByteBuffer.wrap(sessionBytes).order(ByteOrder.LITTLE_ENDIAN).long
        if (expected == 0L) return empty(VaultStatusCode.INVALID_INPUT)
        if (!admitted(facts)) return empty(VaultStatusCode.UNAVAILABLE)
        if (context !in 1..2 || expected != session) return empty(VaultStatusCode.VIEWING_STALE)
        flush(context)
        if (context == 1 && waitingFailures > 0) {
            baseRows.add(0, Row(SecurityEventKind.FAILED_UNLOCK.tag, localDay, waitingFailures))
            waitingFailures = 0
        }
        val rows = if (context == 2) hiddenRows else baseRows
        val out = ByteBuffer.allocate(4 + 2 + rows.size * 6).putInt(VaultStatusCode.OK).put(1).put(rows.size.toByte())
        for (row in rows) out.put(row.kind.toByte()).putInt(row.day).put(row.count.toByte())
        return out.array()
    }
}

/** Tests the thin Android relay, argument validation, decode and shared fixture parity. */
@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35], shadows = [WorkFlutterActivity::class,
    WorkFlutterEngine::class, WorkDartExecutor::class, WorkActivity::class, WorkNativeBridge::class])
class CredentialWorkSecurityLogTest {
    private val driver = CredentialWorkCompletionTest()
    private lateinit var log: WalletSecurityLog
    private lateinit var state: StrictFakeSecurityLogOwner
    private lateinit var logWorker: java.util.concurrent.ExecutorService
    private var previous: WalletSecurityLog? = null

    @Before fun installRelay() {
        WorkNativeBridge.context = 1
        WorkNativeBridge.session = 1
        WorkNativeBridge.wallet = 11
        WorkNativeBridge.recordedEvents.clear()
        state = StrictFakeSecurityLogOwner()
        WorkNativeBridge.securityLogState = state
        logWorker = java.util.concurrent.Executors.newSingleThreadExecutor()
        log = WalletSecurityLog(
            directory = "/tmp/fake-log".toByteArray(Charsets.UTF_8),
            today = { 20_000 },
            schedule = { work -> logWorker.submit(work).get() },
            installStorage = { VaultStatusCode.OK },
            flushNative = { state.flush(WorkNativeBridge.context) },
            readNative = { session, day, facts ->
                state.read(session, day, facts, WorkNativeBridge.context, WorkNativeBridge.session.toLong())
            },
        )
        previous = ReflectionHelpers.getStaticField(WalletSecurityLog::class.java, "instance")
        ReflectionHelpers.setStaticField(WalletSecurityLog::class.java, "instance", log)
        driver.installChannel()
    }

    @After fun restoreLog() {
        ReflectionHelpers.setStaticField(WalletSecurityLog::class.java, "instance", previous)
        logWorker.shutdownNow()
        ReflectionHelpers.getField<java.util.concurrent.ExecutorService>(driver.activity, "probeExecutor").shutdown()
    }

    private fun baseKinds(): List<Int> {
        state.flush(WorkNativeBridge.context)
        return state.baseRows.map { it.kind }
    }

    @Test fun autoLockChannelRelaysToPolicySettingLoggedWithFlush() {
        WorkNativeBridge.autoLockDelay = 30
        val codec = StandardMethodCodec.INSTANCE
        fun call(method: String, arguments: Any?): Any? {
            var response: Any? = null
            var completed = false
            WorkDartExecutor.messenger.handlers.getValue("com.keplr.vizor.vault/native").onMessage(
                codec.encodeMethodCall(MethodCall(method, arguments)).apply { flip() },
            ) { encoded ->
                response = try {
                    codec.decodeEnvelope(checkNotNull(encoded).duplicate().apply { flip() })
                } catch (error: io.flutter.plugin.common.FlutterException) {
                    error.code
                }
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
        assertEquals(List(3) { SecurityEventKind.SETTINGS }, WorkNativeBridge.recordedEvents)
    }

    @Test fun observerRelaysBeginEndCancelOnceAndUsesPasscodeSuccessor() {
        for (method in listOf("finishSharedSpend", "launchVaultPasscodeChange")) {
            val observer = AndroidWalletSecurityLogObserver(driver.activity)
            var calls = 0
            val reply = object : MethodChannel.Result {
                override fun success(result: Any?) { calls++ }
                override fun error(code: String, message: String?, details: Any?) = fail(code)
                override fun notImplemented() = fail("Expected completion")
            }
            val wrapped = observer.wrap(MethodCall(method, null), reply)
            val value = if (method == "finishSharedSpend") {
                mapOf("phase" to "response")
            } else {
                WorkNativeBridge.session = 2
                mapOf("status" to "changed")
            }
            wrapped.success(value)
            wrapped.success(value)
            assertEquals(2, calls)
        }
        assertEquals(listOf(SecurityEventKind.SETTINGS.tag, SecurityEventKind.SIGNED.tag), baseKinds())
    }

    @Test fun nonCompletionMethodsAreNotObservedOrLogged() {
        val observer = AndroidWalletSecurityLogObserver(driver.activity)
        for (method in listOf(
            "redisplaySharedSpendResponse", "replaySigningRound", "openPassphraseWallet",
            "closePassphraseWallet", "launchPhraseView",
        )) {
            val original = object : MethodChannel.Result {
                override fun success(result: Any?) = fail("Unexpected original success")
                override fun error(code: String, message: String?, details: Any?) = fail(code)
                override fun notImplemented() = fail("Unexpected original call")
            }
            val wrapped = observer.wrap(MethodCall(method, mapOf("version" to 1)), original)
            assertSame("$method must bypass the security-log wrap", original, wrapped)
        }
        assertEquals(emptyList<Int>(), baseKinds())
        assertTrue(WorkNativeBridge.recordedEvents.isEmpty())
    }

    @Test fun signalAndReadRelayRejectBadArgsAndPreserveStaleVersusUnavailable() {
        val observer = AndroidWalletSecurityLogObserver(driver.activity)
        fun send(method: String, args: Any?): Pair<String?, Any?> {
            var code: String? = null
            var value: Any? = null
            observer.handle(MethodCall(method, args), object : MethodChannel.Result {
                override fun success(result: Any?) { value = result }
                override fun error(errorCode: String, message: String?, details: Any?) { code = errorCode }
                override fun notImplemented() = fail("Expected handled")
            })
            shadowOf(Looper.getMainLooper()).idle()
            return code to value
        }
        assertEquals("invalid_argument", send("securityLogRecordSignal", mapOf("version" to 1, "session" to "00".repeat(8), "kind" to 4)).first)
        assertEquals("invalid_argument", send("securityLogRecordSignal", mapOf("version" to 1, "session" to "0100000000000000", "kind" to 3)).first)
        assertEquals("vault_unavailable", send("securityLogRecordSignal", mapOf("version" to 1, "session" to "0200000000000000", "kind" to 4)).first)
        assertNull(send("securityLogRecordSignal", mapOf("version" to 1, "session" to "0100000000000000", "kind" to 4)).first)
        assertEquals("vault_cancelled", send("securityLogRead", mapOf("version" to 1, "session" to "0200000000000000")).first)
        val ok = send("securityLogRead", mapOf("version" to 1, "session" to "0100000000000000")).second as Map<*, *>
        assertEquals(1, ok["version"])
        assertEquals("0100000000000000", ok["session"])
        assertEquals(1, (ok["events"] as List<*>).size)
    }

    @Test fun waitingFailuresFlushBeforeReadAndStayOutOfHiddenLog() {
        state.waitingFailures = 4
        WorkNativeBridge.context = 2
        val hiddenObserver = AndroidWalletSecurityLogObserver(driver.activity)
        hiddenObserver.flushPending()
        assertEquals(4, state.waitingFailures)
        assertTrue(state.hiddenRows.isEmpty())

        WorkNativeBridge.context = 1
        var reply: Any? = null
        AndroidWalletSecurityLogObserver(driver.activity).handle(
            MethodCall("securityLogRead", mapOf("version" to 1, "session" to "0100000000000000")),
            object : MethodChannel.Result {
                override fun success(result: Any?) { reply = result }
                override fun error(code: String, message: String?, details: Any?) = fail(code)
                override fun notImplemented() = fail("Expected handled")
            },
        )
        shadowOf(Looper.getMainLooper()).idle()
        val events = (reply as Map<*, *>)["events"] as List<*>
        assertEquals(8, (events.first() as Map<*, *>)["kind"])
        assertEquals(4, (events.first() as Map<*, *>)["count"])
    }

    @Test fun decodeAndLocalEpochDayStayExact() {
        for (zone in listOf("America/Los_Angeles", "Asia/Seoul")) {
            val id = java.time.ZoneId.of(zone)
            fun at(hour: Int, minute: Int, day: Int) = java.time.Clock.fixed(
                java.time.LocalDateTime.of(2024, 10, day, hour, minute).atZone(id).toInstant(), id,
            )
            assertEquals("$zone before midnight", 20_000L, WalletSecurityLog.localEpochDay(at(23, 30, 4)))
            assertEquals("$zone after midnight", 20_001L, WalletSecurityLog.localEpochDay(at(0, 30, 5)))
        }
        val row = ByteBuffer.allocate(6).put(8).putInt(2_932_896).put(255.toByte()).array()
        assertEquals(
            listOf(SecurityLogEvent(SecurityEventKind.FAILED_UNLOCK, 2_932_896, 255)),
            WalletSecurityLog.decode(byteArrayOf(1, 1) + row),
        )
        assertTrue(WalletSecurityLog.decode(byteArrayOf(1, 0)).isEmpty())
    }

    @Test fun phraseAuthorizationWithoutWordPublicationRecordsNoViewThroughChannel() {
        val controller = testMainActivityController()
        val activity = controller.get()
        TestActivityPrivateWork(activity)
        activity.setContentView(android.widget.FrameLayout(activity))
        controller.visible()
        ReflectionHelpers.setField(activity, "isForeground", true)
        shadowOf(activity.getSystemService(android.os.PowerManager::class.java)).setIsInteractive(true)
        shadowOf(activity.getSystemService(android.app.KeyguardManager::class.java)).setIsDeviceLocked(false)
        val engine = uninitialized(FlutterEngine::class.java)
        ReflectionHelpers.setField(activity, "credentialFlutterEngine", engine)
        activity.lifecycleDriver.start(activity.lifecycleHost)
        val privacy = (MainActivity::class.java.getDeclaredField("appPrivacyCover\$delegate")
            .apply { isAccessible = true }.get(activity) as Lazy<*>).value as AppPrivacyCover
        var tuple: AppPrivacyTuple? = null
        privacy.bind(engine) { tuple = it }
        privacy.attach(engine) {}
        shadowOf(Looper.getMainLooper()).idle()

        val scheduler = ManualVaultScheduler().apply { clock = android.os.SystemClock.elapsedRealtime() }
        val sessions = Proxy.newProxyInstance(
            VaultNativeSessions::class.java.classLoader,
            arrayOf(VaultNativeSessions::class.java),
        ) { _, method, arguments ->
            when (method.name) {
                in sessionMethods -> testSessionReply(arguments)
                "beginPhrase" -> ByteArray(32) { 1 }
                "cancelHandle" -> 0
                "reset" -> true
                else -> error("Unexpected native session method ${method.name}")
            }
        } as VaultNativeSessions
        val wordRead = object : VaultWordRead {
            override val cipher: Cipher = Cipher.getInstance("AES/GCM/NoPadding")
            override fun finish(
                authenticated: Cipher?, lifetime: AndroidVaultLifetime,
                ticket: AndroidVaultLifetime.Ticket,
            ): ByteArray = error("No generic word read")
            override fun finishWithPasscode(
                passcode: ByteArray, lifetime: AndroidVaultLifetime,
                ticket: AndroidVaultLifetime.Ticket,
            ): ByteArray = error("Word authorization and consumption are separate")
            override fun prepareWithCredential(
                credential: ByteArray, lifetime: AndroidVaultLifetime,
                ticket: AndroidVaultLifetime.Ticket,
            ): VaultCredentialAttempt {
                lifetime.requireActive(ticket)
                return object : VaultCredentialAttempt {
                    override val binding: WalletCredentialBinding? = null
                    override fun commit(
                        lifetime: AndroidVaultLifetime, ticket: AndroidVaultLifetime.Ticket,
                    ): ByteArray {
                        lifetime.requireActive(ticket)
                        return ByteArray(0)
                    }
                    override fun close() = Unit
                }
            }
            override fun consumeWords(
                lifetime: AndroidVaultLifetime, ticket: AndroidVaultLifetime.Ticket,
            ): ByteArray = error("Words were not read after authorization")
            override fun close() = Unit
        }
        val store = Proxy.newProxyInstance(
            VaultProtectedStore::class.java.classLoader,
            arrayOf(VaultProtectedStore::class.java),
        ) { _, method, _ ->
            when (method.name) {
                "preparePhraseReveal" -> wordRead
                else -> error("Unexpected store method ${method.name}")
            }
        } as VaultProtectedStore
        fun scopeOwner(): AndroidVaultStorageGate.Owner {
            val scope = checkNotNull(MainActivity::class.java.getDeclaredField("nativeScope")
                .apply { isAccessible = true }.get(activity))
            return scope.javaClass.getDeclaredField("owner").apply { isAccessible = true }
                .get(scope) as AndroidVaultStorageGate.Owner
        }
        val passcodePresenter = TestWalletPasscodePresenter()
        val coordinator = AndroidVaultCoordinator(
            store = { exact -> check(exact === scopeOwner()); store },
            admission = AndroidRustAdmission(),
            scheduler = scheduler,
            sessions = sessions,
            owner = { scopeOwner() },
            onCustodyAdmission = {},
            nativeAccess = SyntheticVaultNative(),
            walletAuthorizationCancel = { true },
            passcodePresenter = passcodePresenter,
            biometricPresenter = TestWalletBiometricPresenter(),
            credentialOwner = { owner -> activity.credentialForNativeOwner(owner) },
        )
        coordinator.resume()
        ReflectionHelpers.setField(activity, "nativeVault\$delegate", lazyOf(coordinator))
        try {
            val registry = CredentialOperationRegistry(
                PrivateWorkEffects { TestPrivateWork() }, { true }, {}, { _, _ -> },
                { it(CredentialOperationReply.Attached) },
                { CredentialOperationReply.Privacy(AppPrivacyReadyStatus.UNSAFE) },
            )
            var channelReply: Any? = null
            val reply = object : MethodChannel.Result {
                override fun success(result: Any?) { channelReply = result }
                override fun error(code: String, message: String?, details: Any?) { channelReply = code }
                override fun notImplemented() { channelReply = "not_implemented" }
            }
            val admission = CredentialOperationAdmission("6".repeat(64), registry, reply)
            val id = "d".repeat(64)
            assertTrue(activity.setupSession.handle(
                MethodCall("launchPhraseView", mapOf("version" to 1, "id" to id)), admission,
            ))
            scheduler.drain()
            assertTrue("Phrase authorization must wait for the passcode credential", passcodePresenter.pending)
            passcodePresenter.submit()
            scheduler.drain()
            val ready = MainActivity::class.java.getDeclaredMethod(
                "readyAppPrivacy", Any::class.java, AppPrivacyTuple::class.java,
            ).apply { isAccessible = true }
            assertEquals(
                AppPrivacyReadyStatus.RELEASED,
                (ready.invoke(activity, engine, checkNotNull(tuple)) as CredentialOperationReply.Privacy).status,
            )
            shadowOf(Looper.getMainLooper()).idle()
            scheduler.drain()
            val done = checkNotNull(channelReply) as Map<*, *>
            assertEquals("done", done["next"])
            val value = ((done["result"] as Map<*, *>)["value"]) as Map<*, *>
            assertEquals("readAuthorized", value["status"])

            var cancelled: Any? = null
            assertTrue(activity.setupSession.handle(
                MethodCall("cancelPhraseView", mapOf("version" to 1, "id" to id)),
                object : MethodChannel.Result {
                    override fun success(result: Any?) { cancelled = result }
                    override fun error(code: String, message: String?, details: Any?) = fail(code)
                    override fun notImplemented() = fail("Expected handled")
                },
            ))
            scheduler.drain()
            shadowOf(Looper.getMainLooper()).idle()
            assertEquals("closed", (cancelled as? Map<*, *>)?.get("status"))
            state.flush(1)
            assertTrue("Authorization without word publication records no view",
                state.baseRows.none { it.kind == SecurityEventKind.PHRASE_VIEWED.tag })
            assertFalse(coordinator.isBusy)
            assertFalse(coordinator.hasCleanupFault)
        } finally {
            coordinator.cancel(); scheduler.drain()
            ReflectionHelpers.getField<ExecutorService>(activity, "probeExecutor").shutdown()
        }
    }

    @Test fun strictFakeDropsLockedOrDeletedQueuedRowsAndMergesNewestRows() {
        WorkNativeBridge.context = 1
        WorkNativeBridge.wallet = 11
        fun record() = state.event(
            SecurityEvent.RECORD, AdmissionFact.FOREGROUND,
            SecuritySource.SETUP_CREATED.toLong(), 20_000, 1, 1L,
        )
        assertEquals(VaultStatusCode.OK, LifecycleResult.decode(record()).status)
        WorkNativeBridge.context = 0
        state.flush(0)
        assertTrue("A locked context refuses queued writes", state.baseRows.isEmpty())
        WorkNativeBridge.context = 1
        record(); record()
        state.flush(1)
        assertEquals(1, state.baseRows.size)
        assertEquals(2, state.baseRows.single().count)
        record()
        state.retiredWallets.add(WorkNativeBridge.wallet.toInt())
        state.flush(1)
        assertEquals("A deleted wallet refuses queued writes", 2, state.baseRows.single().count)
    }

    @Test fun sharedSecurityLogFixtureMatchesStrictFake() {
        val fixture = File("../../../fixtures/app/security_log_v1.json").takeIf(File::exists)
            ?: File("fixtures/app/security_log_v1.json")
        assertTrue("missing fixtures/app/security_log_v1.json", fixture.exists())
        val text = fixture.readText()
        val pattern = Regex(
            """\{"context": "(\w+)", "source": "(\w+)", "facts": (\d+), "status": (\d+), "flush": (true|false), "recorded": (true|false), "kind": (null|\d+)\}""",
        )
        val sourceMap = mapOf(
            "setupCreated" to SecuritySource.SETUP_CREATED,
            "setupRestored" to SecuritySource.SETUP_RESTORED,
            "roundResponse" to SecuritySource.ROUND_RESPONSE,
            "passcodeChanged" to SecuritySource.PASSCODE_CHANGED,
            "biometricsConfigured" to SecuritySource.BIOMETRICS_CONFIGURED,
            "signingSettingsConfigured" to SecuritySource.SIGNING_SETTINGS_CONFIGURED,
            "phrasePublished" to SecuritySource.PHRASE_PUBLISHED,
            "network" to SecuritySource.NETWORK,
            "ignored" to SecuritySource.IGNORED,
        )
        val matches = pattern.findAll(text).toList()
        assertEquals(81, matches.size)
        for (match in matches) {
            val (ctxName, srcName, factsStr, statusStr, flushStr, recordedStr, kindStr) = match.destructured
            val owner = StrictFakeSecurityLogOwner()
            val context = when (ctxName) { "base" -> 1; "hidden" -> 2; else -> 0 }
            WorkNativeBridge.wallet = 11
            val source = sourceMap.getValue(srcName)
            val facts = factsStr.toInt()
            val session = 1L
            val sessionBytes = ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN).putLong(session).array()
            val raw = when (source) {
                SecuritySource.SETUP_CREATED, SecuritySource.SETUP_RESTORED ->
                    owner.event(SecurityEvent.RECORD, facts, source.toLong(), 20_000, context, session)
                SecuritySource.NETWORK, SecuritySource.IGNORED ->
                    owner.signal(source, sessionBytes, 20_000, facts, context, session)
                else -> {
                    val begun = LifecycleResult.decode(owner.event(SecurityEvent.BEGIN, facts, source.toLong(), 0, context, session))
                    val endSession = if (source == SecuritySource.PASSCODE_CHANGED && context == 1 && begun.ticket != 0L) 2L else session
                    owner.event(SecurityEvent.END, facts, begun.ticket, 20_000, context, endSession)
                }
            }
            val res = LifecycleResult.decode(raw)
            assertEquals("$ctxName/$srcName/$facts", statusStr.toInt(), res.status)
            assertEquals("$ctxName/$srcName/$facts", flushStr.toBoolean(), (res.flags and SecurityFlag.LOG_FLUSH) != 0)
            owner.flush(context)
            val rows = if (context == 2) owner.hiddenRows else owner.baseRows
            assertEquals("$ctxName/$srcName/$facts", recordedStr.toBoolean(), rows.isNotEmpty())
            val expectedKind = if (kindStr == "null") null else kindStr.toInt()
            assertEquals("$ctxName/$srcName/$facts", expectedKind, rows.firstOrNull()?.kind)
        }
    }
}
