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
    private class Fixture(mode: AndroidRecoverySession.Mode) : AutoCloseable {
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
        val results = mutableListOf<Result<Unit>>()
        val checkedSetup = CheckedRecoverySetup()
        val coordinator = checkedSetup.coordinator
        lateinit var overlay: AndroidRecoveryOverlay
        init {
            activity.assets.javaClass.getMethod("addAssetPath", String::class.java).invoke(activity.assets, fonts.absolutePath)
            root.addView(flutter)
            activity.setContentView(root)
            overlay = AndroidRecoveryOverlay(activity, { session }, AndroidVaultProfile.TEE, coordinator,
                mode = mode,
                publicPhase = { phase, _ ->
                    assertTrue(overlay.detachForPublic())
                    phases.add(phase)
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

    @Test fun revealPublishesWordsReadyWithoutNativeWordsOrAnAutomaticQuiz() {
        Fixture(AndroidRecoverySession.Mode.CREATE).use { f ->
            f.show()
            assertEquals(0, f.native.wordReads)
            f.action("revealWords")
            assertEquals(listOf(SetupBackupPhase.INTRODUCTION, SetupBackupPhase.WORDS_READY), f.phases)
            assertTrue(f.overlay.isPubliclyDetached)
            assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_YES, f.flutter.importantForAccessibility)
            assertTrue(descendants(f.root).none { it is NativeSecretWordCell || it is EditText })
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
            assertNull(f.overlay.parent)
            assertEquals(0, f.native.aborts)
            assertTrue(descendants(f.root).none { it is NativeSecretWordCell || it is EditText })
            assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_YES, f.flutter.importantForAccessibility)
            f.action("revealWords")
            assertEquals(SetupBackupPhase.WORDS_READY, f.phases.last())
            assertTrue(descendants(f.root).none { it is NativeSecretWordCell })
            f.beginQuiz()
            repeat(3) { f.answer(1) }
            assertEquals(SetupBackupPhase.EXHAUSTED, f.phases.last())
            assertTrue(f.overlay.isPubliclyDetached)
            assertFalse(f.overlay.handleBack())
            assertEquals(0, f.native.aborts)
            f.action("showWordsAgain")
            f.beginQuiz()
            repeat(24) { f.answer(0) }
            assertEquals(SetupBackupPhase.CONFIRMED, f.phases.last())
            assertTrue(f.session.quizVerified)
            assertTrue(f.overlay.isPubliclyDetached)
            assertTrue(descendants(f.root).none { it is NativeSecretWordCell || (it.tag as? String)?.startsWith("backup-option-") == true })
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

    @Test fun restoreFinalWordChecksumFailureAndSingleContinueRemainNative() {
        Fixture(AndroidRecoverySession.Mode.RESTORE).use { f ->
            f.prepareSession = { session ->
                repeat(24) { session.replacePrefix(f.native.dictionaryWords[0]); session.select(0) }
            }
            f.native.restoreStatus = 1
            f.show()
            assertTrue(f.phases.isEmpty())
            assertEquals(1, descendants(f.overlay).filterIsInstance<NativeSecretWordCell>().size)
            val primary = f.overlay.findViewById<Button>(R.id.vault_native_recovery_primary)
            assertEquals("Continue", primary.text.toString())
            primary.performClick(); f.settle()
            assertSame(f.root, f.overlay.parent)
            assertTrue(f.phases.isEmpty())
            assertEquals("Start over", f.overlay.findViewById<Button>(R.id.vault_native_recovery_primary).text.toString())
            assertEquals(1, descendants(f.overlay).filterIsInstance<NativeSecretWordCell>().size)
            assertTrue(descendants(f.overlay).filterIsInstance<TextView>().none { it.text.toString() == "Backup confirmed" })
        }
    }

    private companion object {
        fun descendants(view: View): List<View> = listOf(view) + if (view is ViewGroup)
            (0 until view.childCount).flatMap { descendants(view.getChildAt(it)) } else emptyList()
    }
}
