package com.keplr.vizor.vault

import android.os.Looper
import android.view.View
import com.keplr.vizor.vault.MainActivity.NativeScope
import com.keplr.vizor.vault.MainActivity.ScopeKind
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.nio.ByteBuffer
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35], shadows = [LockTestDictionaryBridge::class])
class SetupCoverSuspensionTest {
    @Before fun bindNativeDictionary() {
        LockTestDictionaryBridge.__staticInitializer__()
    }

    private class Reply : MethodChannel.Result {
        var value: Any? = null
        var errorCode: String? = null
        override fun success(result: Any?) { value = result }
        override fun error(code: String, message: String?, details: Any?) { errorCode = code }
        override fun notImplemented() = fail("Unexpected notImplemented")
    }

    private class FakeSetupBackend(
        initialPhase: Int,
        initialPermittedActions: Int,
        initialFlags: Int = 0,
    ) : SetupOwnerBackend {
        var phase: Int = initialPhase
        var revision: Int = 5
        var permittedActions: Int = initialPermittedActions
        var flags: Int = initialFlags
        var covered: Boolean = false
        var suspendedRevision: Int? = null
        var suspendedPhase: Int? = null
        val commands = mutableListOf<Int>()

        fun onLifecycle(event: Int): LifecycleResult {
            when (event) {
                LifecycleEvent.SETUP_SUSPEND -> {
                    covered = true
                    when (phase) {
                        SetupPhase.WORDS_READY, SetupPhase.QUIZ_READY,
                        SetupPhase.CONFIRMED, SetupPhase.EXHAUSTED -> {
                            if (suspendedRevision == null) {
                                suspendedRevision = revision
                                suspendedPhase = phase
                            }
                            revision++
                        }
                        SetupPhase.RESTORE_INPUT -> {
                            if (suspendedRevision == null) {
                                suspendedRevision = revision
                                suspendedPhase = phase
                            }
                        }
                        SetupPhase.SAVING -> {}
                        else -> revision++
                    }
                }
                LifecycleEvent.SETUP_RESUME -> {
                    val wasCovered = covered
                    covered = false
                    if (suspendedPhase == SetupPhase.RESTORE_INPUT) {
                        suspendedRevision = null
                        suspendedPhase = null
                    } else if (wasCovered && phase != SetupPhase.SAVING) {
                        revision++
                    }
                }
            }
            return LifecycleResult(status = VaultStatusCode.OK, reply = SetupOutcome.NONE)
        }

        override fun snapshot(ticket: Long): NativeSetupSnapshot {
            val activeFlags = flags or (if (covered || suspendedRevision != null) SetupFlag.SUSPENDED else 0)
            val actions = if (suspendedRevision != null) {
                1 shl SetupCommand.RESUME_DISPLAY
            } else {
                permittedActions
            }
            return NativeSetupSnapshot(
                ticket = ticket,
                phase = phase,
                action = 0,
                revision = revision,
                outcome = if (phase == SetupPhase.COMPLETED) SetupOutcome.COMPLETED else SetupOutcome.NONE,
                mode = SetupMode.CREATE,
                method = SetupMethod.PIN,
                feedback = 0,
                round = if (phase == SetupPhase.QUIZ_READY) 1 else 0,
                triesLeft = if (phase == SetupPhase.QUIZ_READY) 3 else 0,
                quizEnd = SetupCause.NONE,
                cleanup = if (flags and SetupFlag.RETIRED != 0) 1 else 0,
                refusal = SetupRefusal.NONE,
                flags = activeFlags,
                savingRevision = if (phase == SetupPhase.SAVING) revision else 0,
                retryDelayMs = 0,
                publicPhase = phase,
                publicRevision = revision,
                permittedActions = actions,
            )
        }

        override fun begin(ticket: Long, mode: Int, nowMs: Long, facts: Int) =
            LifecycleResult(status = VaultStatusCode.OK, reply = SetupOutcome.NONE)

        override fun action(
            ticket: Long,
            action: Int,
            revision: Int,
            value: Long,
            nowMs: Long,
            facts: Int,
        ): LifecycleResult {
            commands += action
            if (covered || (suspendedRevision != null && action != SetupCommand.RESUME_DISPLAY)) {
                return LifecycleResult(status = VaultStatusCode.OK, reply = SetupOutcome.INACTIVE)
            }
            if (action == SetupCommand.RESUME_DISPLAY) {
                val start = suspendedRevision
                    ?: return LifecycleResult(status = VaultStatusCode.OK, reply = SetupOutcome.INVALID_REQUEST)
                if (revision !in start..this.revision) {
                    return LifecycleResult(status = VaultStatusCode.OK, reply = SetupOutcome.STALE)
                }
                suspendedRevision = null
                suspendedPhase = null
                this.revision++
                return LifecycleResult(status = VaultStatusCode.OK, reply = SetupOutcome.NONE)
            }
            if (revision != this.revision) {
                return LifecycleResult(status = VaultStatusCode.OK, reply = SetupOutcome.STALE)
            }
            when (action) {
                SetupCommand.SAVE -> {
                    phase = SetupPhase.SAVING
                    permittedActions = 0
                    this.revision++
                }
                SetupCommand.SHOW_WORDS_AGAIN -> {
                    phase = SetupPhase.WORDS_READY
                    permittedActions = 0
                    this.revision++
                }
                SetupCommand.CANCEL -> {
                    phase = SetupPhase.CANCELLED
                    permittedActions = 0
                    this.revision++
                }
            }
            return LifecycleResult(status = VaultStatusCode.OK, reply = SetupOutcome.NONE)
        }

        override fun ack(ticket: Long, revision: Int) = LifecycleResult()
        override fun effectsDone(ticket: Long, facts: Int, nowMs: Long) = LifecycleResult()
        override fun token(ticket: Long) = VaultStatusCode.OK to ByteArray(32) { 1 }
        override fun submit(ticket: Long, token: ByteArray, indices: ByteBuffer, nowMs: Long) =
            LifecycleResult()
        override fun work(ticket: Long) = NativeSetupWork(VaultStatusCode.OK, SetupWork.NONE, revision, 0, ByteArray(0))
        override fun workDone(
            ticket: Long,
            work: Int,
            status: Int,
            revision: Int,
            bytes: ByteArray,
            nowMs: Long,
        ) = LifecycleResult()
        override fun erased(ticket: Long, revision: Int, cause: Int, clean: Int, nowMs: Long) =
            LifecycleResult()
    }

    private class Harness(
        phase: Int,
        permittedActions: Int,
        flags: Int = 0,
    ) {
        val activity: MainActivity = testMainActivityController().visible().get().also {
            it.setContentView(View(it))
        }
        val backend = FakeSetupBackend(phase, permittedActions, flags)
        val lifecycleEvents = mutableListOf<Int>()
        val gate = AndroidVaultStorageGate()
        val owner = gate.reserveOwner()
        val scope = NativeScope(ScopeKind.RECOVERY, "scope-id", owner, 1L).apply { committed = true }
        val effects = PrivateWorkEffects { TestPrivateWork() }
        val work = checkNotNull(effects.bind(PrivateWorkCode.SETUP, owner, { it() }, {}) {})
        val engine: FlutterEngine = run {
            val type = Class.forName("sun.misc.Unsafe")
            val access = type.getDeclaredField("theUnsafe").apply { isAccessible = true }.get(null)
            type.getMethod("allocateInstance", Class::class.java)
                .invoke(access, FlutterEngine::class.java) as FlutterEngine
        }
        val privacy = TestPrivacyDriver(AppPrivacyState.EMPTY)
        val cover = AppPrivacyCover(activity, { true }, { true }, { null }, driver = privacy,
            readInitialInventory = { it(PrivacyInventory.EMPTY) }).also {
            val events = mutableListOf<AppPrivacyTuple>()
            it.bind(engine, events::add)
            it.attach(engine) {}
            shadowOf(Looper.getMainLooper()).idle()
            checkEqualsReleased(it.ready(engine, events.last()))
        }
        val baseHost = AndroidSetupSession::class.java.getDeclaredField("host")
            .apply { isAccessible = true }
            .get(activity.setupSession) as AndroidSetupSession.Host
        val host = object : AndroidSetupSession.Host by baseHost {
            override val nativeScope: NativeScope get() = scope
            override val isForeground: Boolean get() = true
            override val custodyFault: Boolean get() = false
            override val credentialFlutterEngine: FlutterEngine get() = engine
            override val nativeWindowFocused: Boolean get() = true
            override val wordCoverHeld: Boolean get() = false
            override val appPrivacyCover: AppPrivacyCover get() = cover
            override var setupFlow: SetupFlowRelay? = null
            override var setupScope: NativeScope? = scope
            override fun screenIsInteractive(): Boolean = true
            override fun setupFacts(): Int = AdmissionFact.FOREGROUND
            override fun applyNativeResult(result: LifecycleResult): LifecycleResult = result
            override fun setupLifecycleEvent(event: Int, ticket: Long, facts: Int): LifecycleResult {
                lifecycleEvents += event
                return backend.onLifecycle(event)
            }
            override fun finishScope(scope: NativeScope, verified: Boolean, delivery: () -> Unit) {
                delivery()
            }
        }
        val id = "ab".repeat(32)
        val generation = 7L
        val relay = SetupFlowRelay(
            activity = activity,
            host = host,
            id = id,
            generation = generation,
            mode = RecoveryMode.CREATE,
            profile = AndroidVaultProfile.STRONGBOX,
            scope = scope,
            work = work,
            backend = backend,
        ).also {
            host.setupFlow = it
            it.snapshot()
        }
        val registry = CredentialOperationRegistry(
            effects,
            { true },
            {},
            { _, _ -> },
            { it(CredentialOperationReply.Attached) },
            { CredentialOperationReply.Privacy(AppPrivacyReadyStatus.RELEASED) },
        )

        private fun checkEqualsReleased(reply: CredentialOperationReply) {
            assertEquals("released", reply.fields()["status"])
        }

        fun continueAction(action: String, revision: Long): Pair<Reply, Map<*, *>?> {
            val reply = Reply()
            val operation = "4".repeat(64)
            val admission = CredentialOperationAdmission(operation, registry, reply)
            val session = AndroidSetupSession(activity, host)
            session.handleSetupFlow(
                "continueSetupFlow",
                mapOf(
                    "version" to 1,
                    "id" to id,
                    "generation" to generation,
                    "revision" to revision,
                    "action" to action,
                ),
                admission,
            )
            shadowOf(Looper.getMainLooper()).idle()
            val step = reply.value as? Map<*, *>
            val result = step?.get("result") as? Map<*, *>
            val unwrapped = (result?.get("value") as? Map<*, *>) ?: step
            return reply to unwrapped
        }
    }

    @Test fun completedSetupSettlesBeforeTheFirstInventoryObservation() {
        val h = Harness(SetupPhase.SAVING, 0)
        val before = h.privacy.tuple
        h.privacy.selected = AppPrivacyState.OPEN
        h.backend.phase = SetupPhase.COMPLETED
        h.backend.flags = SetupFlag.RETIRED
        h.backend.revision++
        h.relay.onNativeChanged()
        assertNull(h.host.setupFlow)
        assertEquals(before.copy(state = AppPrivacyState.OPEN), h.privacy.tuple)
        h.cover.observeInventory(PrivacyInventory.OCCUPIED)
        assertFalse(h.cover.held)
    }

    @Test fun transientCoverOnBackupConfirmedDoesNotSuspendOrWedgeSave() {
        val h = Harness(
            phase = SetupPhase.CONFIRMED,
            permittedActions = 1 shl SetupCommand.SAVE,
        )
        val initialRevision = h.relay.snapshot()["revision"] as Long
        assertEquals("backupConfirmed", h.relay.snapshot()["phase"])

        h.relay.onCoverSuspended()
        h.relay.onCoverResumed()

        assertTrue(h.lifecycleEvents.isEmpty())
        assertFalse(h.relay.displaySuspended)
        assertEquals(initialRevision, h.relay.snapshot()["revision"])

        val (reply, payload) = h.continueAction("save", initialRevision)
        assertNull(reply.errorCode)
        assertNotNull(payload)
        assertEquals("saving", payload!!["phase"])
        assertEquals(listOf(SetupCommand.SAVE), h.backend.commands)
    }

    @Test fun transientCoverOnBackupExhaustedDoesNotSuspendOrWedgeShowWordsAgain() {
        val h = Harness(
            phase = SetupPhase.EXHAUSTED,
            permittedActions = 1 shl SetupCommand.SHOW_WORDS_AGAIN,
        )
        val initialRevision = h.relay.snapshot()["revision"] as Long
        assertEquals("backupExhausted", h.relay.snapshot()["phase"])

        h.relay.onCoverSuspended()
        h.relay.onCoverResumed()

        assertTrue(h.lifecycleEvents.isEmpty())
        assertFalse(h.relay.displaySuspended)
        assertEquals(initialRevision, h.relay.snapshot()["revision"])

        val (reply, payload) = h.continueAction("showWordsAgain", initialRevision)
        assertNull(reply.errorCode)
        assertNotNull(payload)
        assertEquals("wordsReady", payload!!["phase"])
        assertEquals(listOf(SetupCommand.SHOW_WORDS_AGAIN), h.backend.commands)
    }

    @Test fun transientCoverStillSuspendsLiveWordsAndQuizDisplaysAndAllowsResumeDisplay() {
        for (phase in listOf(SetupPhase.WORDS_READY, SetupPhase.QUIZ_READY)) {
            val h = Harness(phase = phase, permittedActions = 0)
            val suspendedRevision = h.relay.snapshot()["revision"] as Long

            h.relay.onCoverSuspended()
            assertTrue(h.relay.displaySuspended)
            assertEquals(listOf(LifecycleEvent.SETUP_SUSPEND), h.lifecycleEvents)

            h.relay.onCoverResumed()
            assertEquals(
                listOf(LifecycleEvent.SETUP_SUSPEND, LifecycleEvent.SETUP_RESUME),
                h.lifecycleEvents,
            )
            // Rust retains suspended_revision until the client issues resumeDisplay.
            assertTrue(h.relay.displaySuspended)

            val (reply, payload) = h.continueAction("resumeDisplay", suspendedRevision)
            assertNull(reply.errorCode)
            assertNotNull(payload)
            assertEquals(if (phase == SetupPhase.WORDS_READY) "wordsReady" else "quizReady", payload!!["phase"])
            assertFalse(h.relay.displaySuspended)
            assertEquals(listOf(SetupCommand.RESUME_DISPLAY), h.backend.commands)
        }
    }
}
