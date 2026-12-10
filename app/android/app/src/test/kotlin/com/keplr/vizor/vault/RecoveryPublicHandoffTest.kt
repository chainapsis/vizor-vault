package com.keplr.vizor.vault

import android.app.Activity
import android.graphics.Rect
import android.os.Looper
import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.TextView
import java.io.File
import java.time.Duration
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** Direct secret-child component tests; the public Flutter actor is verified separately. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class RecoveryPublicHandoffTest {
    private class Fixture(mode: AndroidRecoverySession.Mode, biometrics: Boolean = false,
        method: WalletCredentialMethod = WalletCredentialMethod.PIN) : AutoCloseable {
        val controller = Robolectric.buildActivity(Activity::class.java).setup().visible()
        val activity = controller.get()
        val root = FrameLayout(activity)
        val flutter = View(activity).apply { importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES }
        val fonts = File.createTempFile("vault-handoff-fonts-", ".apk").apply {
            ZipOutputStream(outputStream()).use { zip ->
                for (name in listOf("Geist-Regular.ttf", "Geist-Medium.ttf", "Geist-SemiBold.ttf",
                    "GeistMono-Regular.ttf", "YoungSerif-Medium.ttf", "material-symbols/MaterialSymbolsRounded.ttf")) {
                    zip.putNextEntry(ZipEntry("assets/flutter_assets/assets/fonts/$name"))
                    File("../../assets/fonts/$name").inputStream().use { it.copyTo(zip) }
                    zip.closeEntry()
                }
            }
        }
        val native = SyntheticRecoveryNative()
        var prepareSession: (AndroidRecoverySession) -> Unit = {}
        val session by lazy {
            AndroidRecoverySession(native, SystemClock::elapsedRealtime, mode).also(prepareSession)
        }
        val phases = mutableListOf<SetupBackupPhase>()
        val notices = mutableListOf<Boolean>()
        var sessions = 0
        var safe = true
        var afterCredential: () -> Unit = {}
        var afterCredentialCancelled: () -> Unit = {}
        val results = mutableListOf<Result<Unit>>()
        val checkedSetup = CheckedRecoverySetup()
        val coordinator = checkedSetup.coordinator
        val work = TestPrivateWork()
        val effects = PrivateWorkEffects { work }
        lateinit var overlay: AndroidRecoveryOwner
        init {
            activity.assets.javaClass.getMethod("addAssetPath", String::class.java).invoke(activity.assets, fonts.absolutePath)
            root.addView(flutter)
            activity.setContentView(root)
            overlay = AndroidRecoveryOwner(effects, activity, { sessions++; session }, AndroidVaultProfile.TEE, coordinator,
                mode = mode, setupMethod = method, setupUseBiometrics = biometrics, safe = { safe },
                credentialAccepted = { afterCredential() },
                credentialCancelled = { afterCredentialCancelled() },
                publicPhase = { phase, later ->
                    assertTrue(overlay.detachForPublic())
                    phases.add(phase)
                    notices.add(later)
                }, completion = results::add)
        }
        fun show() { checkedSetup.present(overlay, root); settle() }
        fun settle(width: Int = 390) {
            shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(600))
            repeat(3) {
                root.measure(View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
                    View.MeasureSpec.makeMeasureSpec(844, View.MeasureSpec.EXACTLY))
                root.layout(0, 0, width, 844)
            }
        }
        fun action(value: String) { overlay.continuePublicBackup(value); settle() }
        fun beginQuiz() {
            val words = overlay.consumePublicWords(WordDisplayRequest("1".repeat(64), 1, phases.size.toLong()))
            val packet = WordDisplayPacket.encode(words)
            WordDisplayPacket.wipe(packet); words.erase()
            action("beginQuiz")
        }
        fun answer(option: Int) {
            val choices = overlay.consumePublicQuiz(WordDisplayRequest("1".repeat(64), 1,
                phases.size.toLong(), checkNotNull(overlay.quizRound)))
            val packet = WordDisplayPacket.encode(choices)
            WordDisplayPacket.wipe(packet); choices.erase()
            overlay.choosePublicQuiz(overlay.quizGeneration, option)
            overlay.advancePublicQuiz()
            settle()
        }
        override fun close() {
            overlay.close()
            shadowOf(Looper.getMainLooper()).idle()
            checkedSetup.close()
            controller.pause().stop().destroy()
            check(fonts.delete())
        }
    }

    @Test fun repeatedSetBackCanSwitchBothCredentialMethodsWithoutStartingRecovery() {
        for (initial in WalletCredentialMethod.entries) {
            Fixture(AndroidRecoverySession.Mode.RESTORE, method = initial).use { f ->
                val other = if (initial == WalletCredentialMethod.PIN)
                    WalletCredentialMethod.PASSWORD else WalletCredentialMethod.PIN
                var returns = 0
                for ((index, method) in listOf(initial, other, initial, other).withIndex()) {
                    val driver = CredentialOperationTestDriver((index + 1).toString().repeat(64))
                    f.afterCredentialCancelled = { returns++; driver.owner.completed("cancelled") }
                    if (index == 0) f.overlay.start(driver.owner)
                    else f.overlay.restartCredential(driver.owner, method, false)
                    f.settle()
                    assertEquals("set", driver.fields["purpose"])
                    assertEquals(if (method == WalletCredentialMethod.PIN) "pin" else "password", driver.fields["method"])
                    assertEquals(0, f.sessions)
                    assertEquals(0, f.checkedSetup.checks)
                    assertTrue(f.phases.isEmpty())
                    assertTrue(f.results.isEmpty())
                    if (index < 3) {
                        val revoked = mutableListOf<CredentialOperationStep>()
                        driver.owner.revoke(revoked::add)
                        f.settle()
                        assertEquals(1, revoked.size)
                        assertEquals(index + 1, returns)
                        assertTrue(f.overlay.isPubliclyDetached)
                    } else {
                        f.overlay.cancelSetup(VaultFailureCode.CANCELLED)
                        f.settle()
                        assertEquals(VaultFailureCode.CANCELLED,
                            (f.results.single().exceptionOrNull() as VaultFailure).code)
                        assertEquals(3, returns)
                        driver.complete(f.results.single())
                    }
                    driver.owner.close()
                }
            }
        }
    }

    @Test fun revealPublishesWordsReadyWithoutNativeWordsOrAnAutomaticQuiz() {
        Fixture(AndroidRecoverySession.Mode.CREATE).use { f ->
            f.show()
            assertEquals(0, f.native.wordReads)
            f.action("revealWords")
            assertEquals(listOf(SetupBackupPhase.INTRODUCTION, SetupBackupPhase.WORDS_READY), f.phases)
            assertTrue(f.overlay.isPubliclyDetached)
            assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_YES, f.flutter.importantForAccessibility)
            assertTrue(descendants(f.root).none { it is EditText })
            assertEquals(0, f.native.wordReads)
            assertEquals(0, f.native.challenges)
            val words = f.overlay.consumePublicWords(WordDisplayRequest("1".repeat(64), 1, 2))
            val packet = WordDisplayPacket.encode(words)
            try { assertTrue(packet.isDirect && packet.position() <= 4096) }
            finally { WordDisplayPacket.wipe(packet); words.erase() }
            assertEquals(1, f.native.wordReads)
            assertEquals(0, f.session.selectedCount)
            assertEquals(0, f.native.challenges)
            f.action("beginQuiz")
            assertEquals(1, f.native.challenges)
            assertEquals(AndroidRecoverySession.Phase.CONFIRMING, f.session.phase)
            assertTrue(f.overlay.isPubliclyDetached)
            assertEquals(SetupBackupPhase.QUIZ_READY, f.phases.last())
            assertTrue(descendants(f.root).none { (it.tag as? String)?.startsWith("backup-option-") == true })
            assertEquals(1, f.native.creates)
            assertTrue(f.results.isEmpty())
        }
    }

    @Test fun revealExhaustionAndQuizProofRetainOneDraftAcrossActualSecretDetachment() {
        Fixture(AndroidRecoverySession.Mode.CREATE).use { f ->
            f.show()
            assertEquals(listOf(SetupBackupPhase.INTRODUCTION), f.phases)
            assertTrue(f.overlay.isPubliclyDetached)
            assertEquals(1, f.root.childCount)
            assertEquals(0, f.native.aborts)
            assertTrue(descendants(f.root).none { it is EditText })
            assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_YES, f.flutter.importantForAccessibility)
            f.action("revealWords")
            assertEquals(SetupBackupPhase.WORDS_READY, f.phases.last())
            assertTrue(descendants(f.root).none { it is EditText })
            f.beginQuiz()
            repeat(3) { f.answer(1) }
            assertEquals(SetupBackupPhase.EXHAUSTED, f.phases.last())
            assertTrue(f.overlay.isPubliclyDetached)
            assertEquals(0, f.native.aborts)
            f.action("showWordsAgain")
            f.beginQuiz()
            repeat(24) { f.answer(0) }
            assertEquals(SetupBackupPhase.CONFIRMED, f.phases.last())
            assertTrue(f.session.quizVerified)
            assertTrue(f.overlay.isPubliclyDetached)
            assertTrue(descendants(f.root).none { (it.tag as? String)?.startsWith("backup-option-") == true })
            assertEquals(1, f.native.creates)
            assertEquals(0, f.native.aborts)
            assertEquals(0, f.native.resets)
            assertTrue(f.native.tokenReferences.all { it === f.native.tokenReferences.first() })
        }
    }

    @Test fun exhaustedExactCancellationKeepsItsDefinitelyUnsavedOutcome() {
        Fixture(AndroidRecoverySession.Mode.CREATE).use { f ->
            f.show(); f.action("revealWords")
            f.beginQuiz()
            repeat(3) { f.answer(1) }
            f.overlay.close()
            assertEquals(VaultFailureCode.BACKUP_EXHAUSTED, (f.results.single().exceptionOrNull() as VaultFailure).code)
            assertEquals(1, f.native.aborts)
            assertFalse(f.native.owned)
        }
    }

    @Test fun latePreviousReplyErasureCannotEraseThePreparedSuccessorChallenge() {
        Fixture(AndroidRecoverySession.Mode.CREATE).use { f ->
            f.show(); f.action("revealWords"); f.beginQuiz()
            val first = f.overlay.consumePublicQuiz(WordDisplayRequest("1".repeat(64), 1, 3, 1))
            f.overlay.choosePublicQuiz(f.overlay.quizGeneration, 0)
            f.overlay.advancePublicQuiz()
            val next = f.overlay.consumePublicQuiz(WordDisplayRequest("1".repeat(64), 1, 4, 2))
            val before = (0..4).map(next.index)
            first.erase()
            assertEquals(before, (0..4).map(next.index))
            val packet = WordDisplayPacket.encode(next)
            WordDisplayPacket.wipe(packet); next.erase()
            assertEquals(2, f.session.quizIndex?.plus(1))
            assertEquals(1, f.native.quizChoices)
        }
    }

    @Test fun restoreChecksumRejectionConsumesItsTokenAndAllowsOnlyAFreshInput() {
        Fixture(AndroidRecoverySession.Mode.RESTORE).use { f ->
            f.native.restoreStatus = 1
            f.show()
            assertEquals(listOf(SetupBackupPhase.RESTORE_INPUT), f.phases)
            val first = f.overlay.beginInput("1".repeat(64))
            assertFalse(f.overlay.submitInput("1".repeat(64), first, ByteArray(48)))
            assertEquals(0, f.session.selectedCount)
            assertNull(f.session.wordIndex(0))
            assertFalse(f.overlay.cancelInput("1".repeat(64)))
            val second = f.overlay.beginInput("2".repeat(64))
            assertFalse(f.overlay.cancelInput("1".repeat(64)))
            assertTrue(f.overlay.cancelInput("2".repeat(64)))
            first.fill(0); second.fill(0)
        }
    }

    @Test fun restoreInputRustRetirementJoinsCleanupAndUnknownEndCannotReportSuccess() {
        Fixture(AndroidRecoverySession.Mode.RESTORE).use { f ->
            f.show()
            val token = f.overlay.beginInput("1".repeat(64))
            val ticket = f.work.pending.single()
            f.work.retirements[ticket] = PrivateWorkRetirement.INACTIVE
            f.effects.applyRetirements(); f.settle()
            assertTrue(f.work.pending.isEmpty())
            assertFalse(f.overlay.restoreInputActive)
            assertFalse(f.overlay.cancelInput("1".repeat(64)))
            token.fill(0)
        }
        Fixture(AndroidRecoverySession.Mode.RESTORE).use { f ->
            f.show()
            val token = f.overlay.beginInput("2".repeat(64))
            f.work.failEnd = true
            try { f.overlay.cancelInput("2".repeat(64)); fail("Unknown end must fail closed") }
            catch (failure: VaultFailure) { assertEquals(VaultFailureCode.STORAGE, failure.code) }
            assertTrue(f.work.faulted); assertTrue(f.work.pending.isEmpty())
            token.fill(0)
        }
    }

    @Test fun unavailableOptionalEnrollmentKeepsOneCheckedAuthorizationAndPublishesTheNoticeOnce() {
        Fixture(AndroidRecoverySession.Mode.CREATE, biometrics = true).use { f ->
            org.robolectric.shadow.api.Shadow.extract<org.robolectric.shadows.ShadowBiometricManager>(
                f.activity.getSystemService(android.hardware.biometrics.BiometricManager::class.java))
                .setCanAuthenticate(false)
            f.show()
            assertEquals(1, f.checkedSetup.checks)
            assertEquals(1, f.sessions)
            assertEquals(listOf(SetupBackupPhase.INTRODUCTION), f.phases)
            assertEquals(listOf(true), f.notices)
            f.overlay.resume()
            assertEquals(1, f.sessions)
            assertEquals(1, f.phases.size)
        }
    }

    @Test fun credentialCompletionWaitsForTheSameForegroundBeforeCreatingExactlyOneSession() {
        Fixture(AndroidRecoverySession.Mode.RESTORE).use { f ->
            f.afterCredential = { f.safe = false }
            f.show()
            assertEquals(1, f.checkedSetup.checks)
            assertEquals(0, f.sessions)
            assertTrue(f.phases.isEmpty())
            f.safe = true
            f.overlay.resume()
            f.overlay.resume()
            assertEquals(1, f.sessions)
            assertEquals(listOf(SetupBackupPhase.RESTORE_INPUT), f.phases)
        }
    }

    private companion object {
        fun descendants(view: View): List<View> = listOf(view) + if (view is ViewGroup)
            (0 until view.childCount).flatMap { descendants(view.getChildAt(it)) } else emptyList()
    }
}
