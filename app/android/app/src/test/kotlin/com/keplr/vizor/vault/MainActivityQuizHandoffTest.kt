package com.keplr.vizor.vault

import android.os.Looper
import android.os.SystemClock
import android.view.View
import android.view.WindowManager
import android.widget.FrameLayout
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.StandardMethodCodec
import java.io.File
import java.time.Duration
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** Actual MainActivity wire/borrow/lifecycle routing with a synthetic native draft and controlled drain. */
@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35], shadows = [LockTestDictionaryBridge::class])
class MainActivityQuizHandoffTest {
    @Before fun bindBridge() { LockTestDictionaryBridge.__staticInitializer__() }

    private class Fixture(choiceFailure: VaultFailureCode? = null) : AutoCloseable {
        val controller = testMainActivityController()
        val activity = controller.get()
        val root = FrameLayout(activity)
        val checked = CheckedRecoverySetup()
        val native = SyntheticRecoveryNative()
        val id = "a1".repeat(32)
        val engine: FlutterEngine = run {
            val type = Class.forName("sun.misc.Unsafe")
            val access = type.getDeclaredField("theUnsafe").apply { isAccessible = true }.get(null)
            type.getMethod("allocateInstance", Class::class.java).invoke(access, FlutterEngine::class.java) as FlutterEngine
        }
        val fonts = File.createTempFile("vault-quiz-handoff-", ".apk").apply {
            ZipOutputStream(outputStream()).use { zip ->
                for (name in listOf("Geist-Regular.ttf", "Geist-Medium.ttf", "Geist-SemiBold.ttf",
                    "GeistMono-Regular.ttf", "YoungSerif-Medium.ttf", "material-symbols/MaterialSymbolsRounded.ttf")) {
                    zip.putNextEntry(ZipEntry("assets/flutter_assets/assets/fonts/$name"))
                    File("../../assets/fonts/$name").inputStream().use { it.copyTo(zip) }
                    zip.closeEntry()
                }
            }
        }
        val session by lazy {
            val source = if (choiceFailure == null) native else object : RecoveryNative by native {
                override fun chooseQuiz(token: ByteArray, generation: Long, option: Int): ByteArray =
                    throw VaultFailure(choiceFailure)
            }
            AndroidRecoverySession(source, SystemClock::elapsedRealtime, AndroidRecoverySession.Mode.CREATE)
        }
        var cancellation: VaultFailureCode? = null
        val terminal = mutableListOf<Map<String, Any>>()
        lateinit var overlay: AndroidRecoveryOwner
        val parent = SetupFlowOwner(testSetupPrivateWork(), id, "Biometrics", AndroidVaultBiometrics.Availability.NO_HARDWARE,
            { _, _ -> }, { cancellation = it }, backupAction = {
                overlay.continuePublicBackup(it)
            })
        val privacy: AppPrivacyCover
        private var tuple: AppPrivacyTuple? = null
        private val scope: Any
        private val storage: AndroidVaultStorageGate.Owner

        init {
            TestActivityPrivateWork(activity)
            activity.assets.javaClass.getMethod("addAssetPath", String::class.java).invoke(activity.assets, fonts.absolutePath)
            activity.setContentView(root)
            controller.visible()
            set("isForeground", true)
            set("credentialFlutterEngine", engine)
            set("nativeVault\$delegate", lazyOf(checked.coordinator))
            privacy = (get("appPrivacyCover\$delegate") as Lazy<*>).value as AppPrivacyCover
            privacy.bind(engine) { tuple = it }
            // A bound callback publishes only after the real host-window attach.
            privacy.attach(engine) {}
            shadowOf(Looper.getMainLooper()).idle()
            assertEquals(AppPrivacyReadyStatus.RELEASED,
                (privacy.ready(engine, checkNotNull(tuple)) as CredentialOperationReply.Privacy).status)
            val kind = MainActivity::class.java.declaredClasses.single { it.simpleName == "ScopeKind" }
            scope = MainActivity::class.java.getDeclaredMethod("reserveScope", kind, String::class.java, Boolean::class.javaPrimitiveType)
                .apply { isAccessible = true }.invoke(activity, kind.enumConstants.single { it.toString() == "RECOVERY" }, id, false)
            storage = scope.javaClass.getDeclaredField("owner").apply { isAccessible = true }.get(scope) as AndroidVaultStorageGate.Owner
            set("setupScope", scope)
            set("setupFlow", parent)
            overlay = AndroidRecoveryOwner(PrivateWorkEffects { TestPrivateWork() }, activity, { session }, AndroidVaultProfile.TEE, checked.coordinator,
                mode = AndroidRecoverySession.Mode.CREATE, safe = { true }, publicPhase = { phase, later ->
                    assertTrue(overlay.detachForPublic())
                    parent.publishPublic(phase, later, if (phase == SetupBackupPhase.QUIZ_READY) overlay.quizRound else null,
                        if (phase == SetupBackupPhase.QUIZ_READY) overlay.quizTriesLeft else null) { snapshot ->
                        if (phase == SetupBackupPhase.WORDS_READY) install(snapshot)
                    }
                }, completion = {})
            set("recoveryOwner", overlay)
            parent.awaitTermination(SetupFlowRequest(id, parent.generation), terminal::add)
            parent.continueFlow(SetupFlowRequest(id, parent.generation, 1, method = WalletCredentialMethod.PIN)) {}
            checked.present(overlay, root)
            settle()
            parent.continueFlow(SetupFlowRequest(id, parent.generation, revision(), action = "revealWords")) {}
            val display = checkNotNull(display())
            display.receive(engine, display.request, false) {}
            display.receive(engine, display.request, true) { decode(it) }
        }

        fun revision() = parent.snapshot()["revision"] as Long
        fun request() = WordDisplayRequest(id, parent.generation, revision(), parent.snapshot()["round"] as? Int)
        fun display() = get("wordDisplay") as? WordDisplayOwner
        fun focus(focused: Boolean) = activity.onWindowFocusChanged(focused)
        fun resumeDisplay(): Map<*, *> {
            var response: Map<*, *>? = null
            activity.handleSetupFlow("continueSetupFlow", mapOf("version" to 1, "id" to id,
                "generation" to parent.generation, "revision" to revision(), "action" to "resumeDisplay"),
                object : io.flutter.plugin.common.MethodChannel.Result {
                    override fun success(result: Any?) { response = result as Map<*, *> }
                    override fun error(code: String, message: String?, details: Any?) { response = mapOf("code" to code) }
                    override fun notImplemented() = fail("Resume must be implemented")
                })
            return checkNotNull(response)
        }
        fun releaseCover() {
            val reply = MainActivity::class.java.getDeclaredMethod("readyAppPrivacy", Any::class.java,
                AppPrivacyTuple::class.java).apply { isAccessible = true }.invoke(activity, engine, checkNotNull(tuple))
            assertEquals(AppPrivacyReadyStatus.RELEASED, (reply as CredentialOperationReply.Privacy).status)
            assertFalse("Released reply must follow actual cover removal", privacy.held)
        }
        fun consumeFreshWords(): Map<*, *> {
            val fresh = checkNotNull(display())
            fresh.receive(engine, fresh.request, false) {}
            var result: Map<*, *>? = null
            fresh.receive(engine, fresh.request, true) { result = decode(it) }
            return checkNotNull(result)
        }
        fun releaseWords() = wire("wordDisplay.setup.advance", request()).also {
            assertEquals("retired", it["status"])
            assertFalse(checkNotNull(display()).borrowed)
            assertTrue(parent.quizProtected)
            assertTrue(awake())
        }
        fun begin() {
            parent.continueFlow(SetupFlowRequest(id, parent.generation, revision(), action = "beginQuiz")) {}
            assertEquals("quizReady", parent.snapshot()["phase"])
            assertTrue(overlay.isPubliclyDetached)
        }
        fun wire(method: String, request: WordDisplayRequest): Map<*, *> {
            var response: Map<*, *>? = null
            val reply: (WordDisplayReply) -> Unit = { response = decode(it) }
            MainActivity::class.java.getDeclaredMethod("receiveSetupDisplay", Any::class.java, String::class.java,
                WordDisplayRequest::class.java, kotlin.jvm.functions.Function1::class.java).apply { isAccessible = true }
                .invoke(activity, engine, method, request, reply)
            return checkNotNull(response)
        }
        fun awake() = activity.window.attributes.flags and WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON != 0
        fun settle() { shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(600)) }
        private fun install(snapshot: Map<String, Any>) {
            MainActivity::class.java.getDeclaredMethod("installSetupWordDisplay", Map::class.java, scope.javaClass,
                AndroidRecoveryOwner::class.java, SetupFlowOwner::class.java).apply { isAccessible = true }
                .invoke(activity, snapshot, scope, overlay, parent)
        }
        private fun decode(reply: WordDisplayReply): Map<*, *> {
            val packet = WordDisplayPacket.encode(reply)
            return try { StandardMethodCodec.INSTANCE.decodeEnvelope(packet.duplicate().apply { flip() }) as Map<*, *> }
            finally { WordDisplayPacket.wipe(packet); if (reply is WordDisplayReply.Words) reply.erase() }
        }
        private fun get(name: String): Any? = MainActivity::class.java.getDeclaredField(name).apply { isAccessible = true }.get(activity)
        private fun set(name: String, value: Any?) { MainActivity::class.java.getDeclaredField(name).apply { isAccessible = true }.set(activity, value) }
        override fun close() {
            display()?.close(WordDisplayEnd.CANCELLED)
            overlay.close()
            parent.finish(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
            (get("idlePreferences") as AndroidIdlePreferenceController).endSecret(parent)
            checked.close()
            storage.close()
            set("nativeScope", null); set("setupScope", null); set("setupFlow", null)
            set("recoveryOwner", null); set("wordDisplay", null)
            assertTrue(fonts.delete())
        }
    }

    @Test fun exactAdvanceClosesThePreviousOwnerBeforeInstallingItsSuccessorAndCompletesOnlyAfterRound24() {
        Fixture().use { f ->
            val words = f.request()
            f.releaseWords()
            assertEquals(0, f.native.challenges)
            assertEquals(words.revision, f.revision())
            f.begin()
            var current = f.request()
            assertEquals("choices", f.wire("wordDisplay.setup.advance", current)["status"])
            repeat(24) { round ->
                assertEquals(round + 1, current.round)
                val previousOwner = checkNotNull(f.display())
                assertEquals("staleRead", f.wire("wordDisplay.setup.advance", current)["code"])
                val answered = f.wire("quizDisplay.setup.choose", current.copy(slot = 1))
                assertEquals("answered", answered["status"])
                assertEquals("correct", answered["feedback"])
                assertEquals(current.revision, f.revision())
                assertEquals("quizReady", f.parent.snapshot()["phase"])
                assertEquals("staleRead", f.wire("quizDisplay.setup.choose", current.copy(slot = 1))["code"])
                assertEquals(round + 1, f.native.quizChoices)
                val next = f.wire("wordDisplay.setup.advance", current)
                assertTrue(previousOwner.isTerminal)
                assertEquals(checkNotNull(current.revision) + 1, next["revision"])
                if (round == 23) {
                    assertEquals("advanced", next["status"])
                    assertEquals("backupConfirmed", next["phase"])
                    assertTrue(f.session.quizVerified)
                    assertFalse(f.parent.quizProtected)
                    assertFalse(f.awake())
                } else {
                    assertEquals("choices", next["status"])
                    assertNotSame(previousOwner, f.display())
                    assertTrue(f.parent.quizProtected)
                    assertTrue(f.awake())
                    assertEquals("staleRead", f.wire("quizDisplay.setup.choose", current.copy(slot = 1))["code"])
                    current = f.request()
                }
            }
        }
    }

    @Test fun focusOnlyCoverKeepsWordsParentAndRequiresFreshOneUseDisplayAfterFocusReturns() {
        Fixture().use { f ->
            val old = f.request()
            f.focus(false)
            assertTrue(f.privacy.held)
            assertTrue(checkNotNull(f.display()).isTerminal)
            assertTrue(f.parent.displaySuspended)
            assertNull(f.cancellation)
            assertTrue(f.terminal.isEmpty())
            assertEquals("vault_inactive", f.resumeDisplay()["code"])
            f.focus(true)
            val fresh = f.resumeDisplay()
            assertEquals("wordsReady", fresh["phase"])
            assertTrue((fresh["revision"] as Long) > checkNotNull(old.revision))
            assertEquals(f.parent.generation, fresh["generation"])
            f.releaseCover()
            assertEquals("words", f.consumeFreshWords()["status"])
            assertEquals("staleRead", f.wire("wordDisplay.setup.advance", old)["code"])
            assertNull(f.cancellation)
        }
    }

    @Test fun transientInSettledWordsHandoffResumesWordsWithoutStartingQuiz() {
        Fixture().use { f ->
            f.releaseWords()
            f.focus(false)
            assertEquals(0, f.native.challenges)
            f.focus(true)
            assertEquals("wordsReady", f.resumeDisplay()["phase"])
            assertFalse(f.parent.quizProtected)
            assertEquals(0, f.native.challenges)
            assertTrue(f.terminal.isEmpty())
            f.releaseCover()
            assertEquals("words", f.consumeFreshWords()["status"])
        }
    }

    @Test fun resumedWordsReadBeforeReadyReproducesCoverHeldRejection() {
        checkCoverHeldResume(quiz = false)
    }

    @Test fun resumedQuizReadBeforeReadyReproducesCoverHeldRejection() {
        checkCoverHeldResume(quiz = true)
    }

    private fun checkCoverHeldResume(quiz: Boolean) {
        for (readBeforeReady in listOf(true, false)) Fixture().use { f ->
            if (quiz) {
                f.releaseWords(); f.begin()
                assertEquals("choices", f.wire("wordDisplay.setup.advance", f.request())["status"])
            }
            f.focus(false); f.focus(true)
            assertEquals(if (quiz) "quizReady" else "wordsReady", f.resumeDisplay()["phase"])
            assertTrue(f.privacy.held)
            val reads = f.native.wordReads
            val challenges = f.native.challenges
            if (!readBeforeReady) f.releaseCover()
            val read = if (quiz) f.wire("wordDisplay.setup.advance", f.request()) else f.consumeFreshWords()
            if (readBeforeReady) {
                assertEquals("inactive", read["code"])
                assertNull(read[if (quiz) "choices" else "words"])
                assertEquals(reads, f.native.wordReads)
                assertEquals(challenges, f.native.challenges)
            } else {
                assertEquals(if (quiz) "choices" else "words", read["status"])
                assertNull(f.cancellation)
                assertTrue(f.terminal.isEmpty())
            }
        }
    }

    @Test fun queuedQuizActionsAfterTransientCoverRejectOnlyTheExactSuspendedFrameAsInactive() {
        for (answered in listOf(false, true)) Fixture().use { f ->
            f.releaseWords(); f.begin()
            val old = f.request()
            assertEquals("choices", f.wire("wordDisplay.setup.advance", old)["status"])
            if (answered) assertEquals("wrong", f.wire("quizDisplay.setup.choose", old.copy(slot = 2))["feedback"])
            f.focus(false)
            for (method in listOf("quizDisplay.setup.choose", "wordDisplay.setup.advance")) {
                val request = if (method.endsWith("choose")) old.copy(slot = 1) else old
                assertEquals("inactive", f.wire(method, request)["code"])
                for (foreign in listOf(request.copy(id = "b2".repeat(32)),
                    request.copy(generation = checkNotNull(request.generation) + 1),
                    request.copy(revision = checkNotNull(request.revision) - 1), request.copy(round = 2))) {
                    assertEquals("staleRead", f.wire(method, foreign)["code"])
                }
            }
            assertEquals(if (answered) 1 else 0, f.native.quizChoices)
            assertNull(f.cancellation)
            assertTrue(f.terminal.isEmpty())
            f.focus(true)
            assertEquals(if (answered) 2 else 3, f.resumeDisplay()["triesLeft"])
            f.releaseCover()
            assertEquals("choices", f.wire("wordDisplay.setup.advance", f.request())["status"])
            assertEquals("staleRead", f.wire("quizDisplay.setup.choose", old.copy(slot = 1))["code"])
        }
    }

    @Test fun transientAfterAcceptedQuizAnswerRefreshesSameChoicesAndPreservesTheSpentTry() {
        Fixture().use { f ->
            f.releaseWords(); f.begin()
            val old = f.request()
            val first = f.wire("wordDisplay.setup.advance", old)["choices"] as List<*>
            assertEquals("wrong", f.wire("quizDisplay.setup.choose", old.copy(slot = 2))["feedback"])
            f.focus(false)
            assertFalse(f.awake())
            assertTrue(f.parent.displaySuspended)
            assertNull(f.cancellation)
            f.focus(true)
            val fresh = f.resumeDisplay()
            assertEquals("quizReady", fresh["phase"])
            assertEquals(1, fresh["round"])
            assertEquals(2, fresh["triesLeft"])
            f.releaseCover()
            val next = f.wire("wordDisplay.setup.advance", f.request())
            assertEquals("choices", next["status"])
            assertTrue(first.toSet() == (next["choices"] as List<*>).toSet())
            assertEquals(1, f.native.quizChoices)
            assertEquals("staleRead", f.wire("quizDisplay.setup.choose", old.copy(slot = 1))["code"])
            assertEquals(1, f.native.quizChoices)
            assertTrue(f.awake())
            assertTrue(f.terminal.isEmpty())
        }
    }

    @Test fun coverRequestsParentCancellationWithFlutterStalledInEveryQuizWindowIncludingNoOpenRead() {
        for (window in 0..3) Fixture().use { f ->
            f.releaseWords()
            if (window >= 1) f.begin()
            if (window >= 2) f.wire("wordDisplay.setup.advance", f.request())
            if (window >= 3) f.wire("quizDisplay.setup.choose", f.request().copy(slot = 2))
            assertTrue(f.parent.quizProtected)
            f.privacy.protectForOsTransition()
            assertTrue(f.privacy.held)
            assertEquals(VaultFailureCode.RECOVERY_INTERRUPTED, f.cancellation)
            assertTrue(f.display()?.isTerminal != false)
            assertTrue("Native worker drain is controlled; do not publish parent completion early", f.terminal.isEmpty())
            assertTrue(f.awake())
            assertTrue(f.activity.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE != 0)
        }
    }

    @Test fun phaseShapeMismatchAndForeignTuplesRejectWithoutSpendingAnAttemptOrCancellingTheParent() {
        Fixture().use { f ->
            assertEquals("invalidRequest", f.wire("wordDisplay.setup.advance", f.request().copy(round = 1))["code"])
            assertNull(f.cancellation)
            f.releaseWords(); f.begin()
            assertEquals("invalidRequest", f.wire("wordDisplay.setup.advance", f.request().copy(round = null))["code"])
            assertEquals("staleRead", f.wire("quizDisplay.setup.choose", f.request().copy(id = "b2".repeat(32), slot = 1))["code"])
            assertEquals(0, f.native.quizChoices)
            assertNull(f.cancellation)
        }
    }

    @Test fun unavailableChooseKeepsItsNativeCauseThroughReadInterruptionAndUncertainDrain() {
        for (cause in listOf(VaultFailureCode.UNAVAILABLE, VaultFailureCode.NATIVE)) Fixture(cause).use { f ->
            f.releaseWords(); f.begin()
            f.wire("wordDisplay.setup.advance", f.request())
            assertEquals("unavailable", f.wire("quizDisplay.setup.choose", f.request().copy(slot = 1))["code"])
            assertEquals(cause, f.cancellation)
            assertTrue(f.terminal.isEmpty())
            f.display()!!.close(WordDisplayEnd.INTERRUPTED)
            f.parent.finish(Result.failure(VaultFailure(VaultFailureCode.STORAGE)))
            assertEquals("unavailable", f.terminal.single()["quizEnd"])
            assertEquals("vault_unavailable", f.terminal.single()["code"])
            assertEquals("uncertain", f.terminal.single()["cleanup"])
        }
    }
}
