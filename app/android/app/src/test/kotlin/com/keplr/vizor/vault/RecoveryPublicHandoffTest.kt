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
import java.lang.reflect.Proxy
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
        val session = AndroidRecoverySession(native, SystemClock::elapsedRealtime, mode)
        val phases = mutableListOf<SetupBackupPhase>()
        val results = mutableListOf<Result<Unit>>()
        var cover: SetupFrameCover? = null
        val coordinator = AndroidVaultCoordinator({ error("No storage publication in component fixture") },
            AndroidRustAdmission(), RoundScheduler(), Proxy.newProxyInstance(VaultNativeSessions::class.java.classLoader,
                arrayOf(VaultNativeSessions::class.java)) { _, _, _ -> error("No protected read") } as VaultNativeSessions,
            { error("No custody admission") }, {})
        lateinit var overlay: AndroidRecoveryOverlay
        init {
            activity.assets.javaClass.getMethod("addAssetPath", String::class.java).invoke(activity.assets, fonts.absolutePath)
            root.addView(flutter)
            activity.setContentView(root)
            overlay = AndroidRecoveryOverlay(activity, session, AndroidVaultProfile.TEE, coordinator,
                publicPhase = { phase, _ ->
                    cover?.close()
                    cover = SetupFrameCover(root) { overlay.detachForPublic() }
                    assertTrue(cover!!.secretChildDetached)
                    phases.add(phase)
                }, completion = results::add)
        }
        fun show() { overlay.present(root); settle() }
        fun settle(width: Int = 390) {
            shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(600))
            repeat(3) {
                root.measure(View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
                    View.MeasureSpec.makeMeasureSpec(844, View.MeasureSpec.EXACTLY))
                root.layout(0, 0, width, 844)
            }
        }
        fun action(value: String) { assertTrue(cover!!.acknowledge()); overlay.continuePublicBackup(value); settle() }
        fun answer(option: Int) {
            val button = descendants(overlay).filterIsInstance<Button>().single { it.tag == "backup-option-${option + 1}" }
            assertTrue(button.performClick())
            settle()
        }
        override fun close() {
            overlay.close()
            shadowOf(Looper.getMainLooper()).idle()
            cover?.close()
            controller.pause().stop().destroy()
            check(fonts.delete())
        }
    }

    @Test fun publicRevealKeepsChromeVisibleAndCentersTheSameBoundedCardAndActionAfterResize() {
        Fixture(AndroidRecoverySession.Mode.CREATE).use { f ->
            f.show()
            assertTrue(f.overlay.isPubliclyDetached)
            assertTrue(descendants(f.root).none { it is NativeSecretWordCell })
            assertTrue(f.cover!!.acknowledge())
            f.overlay.continuePublicBackup("revealWords")
            // Check before advancing any animator clock: only the native cells
            // unmask here, while the already visible public chrome stays put.
            assertEquals(1f, f.overlay.alpha, 0f)
            assertEquals(0f, f.overlay.translationY, 0f)
            repeat(f.overlay.childCount) { index ->
                val chrome = f.overlay.getChildAt(index)
                assertEquals(1f, chrome.alpha, 0f)
                assertEquals(0f, chrome.translationY, 0f)
            }
            for (width in listOf(393, 1024, 393)) {
                f.settle(width)
                assertEquals(width, f.root.width)
                val views = descendants(f.overlay)
                val card = views.filterIsInstance<NativeSeedPhraseCard>().single()
                val action = f.overlay.findViewById<Button>(R.id.vault_native_recovery_primary)
                val cap = 520 * f.activity.resources.displayMetrics.density
                assertTrue(card.width > 0 && card.width <= cap + 1)
                assertEquals(card.width.toFloat(), action.width.toFloat(), 1f)
                fun bounds(view: View) = Rect(0, 0, view.width, view.height).also {
                    f.root.offsetDescendantRectToMyCoords(view, it)
                }
                assertEquals(width / 2f, bounds(card).exactCenterX(), 1f)
                assertEquals(width / 2f, bounds(action).exactCenterX(), 1f)
                assertEquals(24, views.filterIsInstance<NativeSecretWordCell>().size)
                assertTrue(views.none { it is EditText })
            }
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
            assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS, f.flutter.importantForAccessibility)
            f.action("revealWords")
            assertEquals(24, descendants(f.overlay).filterIsInstance<NativeSecretWordCell>().size)
            assertTrue(f.overlay.findViewById<Button>(R.id.vault_native_recovery_primary).performClick())
            f.settle()
            repeat(3) { f.answer(1) }
            assertEquals(SetupBackupPhase.EXHAUSTED, f.phases.last())
            assertTrue(f.overlay.isPubliclyDetached)
            assertFalse(f.overlay.handleBack())
            assertEquals(0, f.native.aborts)
            f.action("showWordsAgain")
            assertTrue(f.overlay.findViewById<Button>(R.id.vault_native_recovery_primary).performClick())
            f.settle()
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
            f.overlay.findViewById<Button>(R.id.vault_native_recovery_primary).performClick()
            f.settle()
            repeat(3) { f.answer(1) }
            f.overlay.close()
            assertEquals(VaultFailureCode.BACKUP_EXHAUSTED, (f.results.single().exceptionOrNull() as VaultFailure).code)
            assertEquals(1, f.native.aborts)
            assertFalse(f.native.owned)
        }
    }

    @Test fun restoreFinalWordChecksumFailureAndSingleContinueRemainNative() {
        Fixture(AndroidRecoverySession.Mode.RESTORE).use { f ->
            repeat(24) { f.session.replacePrefix(f.native.dictionaryWords[0]); f.session.select(0) }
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
