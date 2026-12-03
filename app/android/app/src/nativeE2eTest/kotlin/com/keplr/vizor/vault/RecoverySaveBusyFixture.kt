package com.keplr.vizor.vault

import android.app.Activity
import android.app.Instrumentation
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Rect
import android.os.Bundle
import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.Button
import android.widget.EditText
import android.widget.ProgressBar
import android.widget.TextView
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.json.JSONObject

/** Public restored-draft fixture: real native UI and publication, no hardware claim. */
internal class RecoverySaveBusyFixture(private val actor: Instrumentation) {
    fun run(arguments: Bundle) {
        val result = Bundle()
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        var activity: E2EMainActivity? = null
        var stage = "startup"
        try {
            check(actor.targetContext.packageName == "com.keplr.vizor.vault.e2e")
            val restore = arguments.getString("mode") == "restore"
            AppAppearance.write(actor.targetContext, AppAppearance.Theme.LIGHT)
            val owned = actor.startActivitySync(Intent(actor.targetContext, E2EMainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra("vaultPublicRecoveryFixture", true)
                .putExtra("vaultMultiWalletStoreMode", true)
                .putExtra("vaultE2ERootNamespace", "save-busy-${java.util.UUID.randomUUID()}")) as E2EMainActivity
            activity = owned
            fun views() = descendants(owned.window.decorView)
            fun overlay() = views().filterIsInstance<AndroidRecoveryOverlay>().single()
            fun action() = overlay().findViewById<Button>(R.id.vault_native_recovery_primary)
            await { owned.hasWindowFocus() && owned.lastInventoryState == VaultInventoryState.EMPTY }
            main { if (restore) owned.beginRestore() else owned.beginCreate() }
            SetupLockUi(actor).select()
            for (title in listOf("Set a PIN", "Confirm PIN")) {
                await { views().filterIsInstance<TextView>().any { it.isShown && it.text.toString() == title } }
                main {
                    val pad = views().filterIsInstance<WalletPasscodeOverlay>().single()
                    for (digit in 1..6) check(descendants(pad).filterIsInstance<Button>()
                        .single { it.text.toString() == digit.toString() }.performClick())
                }
            }
            stage = "confirmed input"
            if (restore) {
                repeat(24) { position ->
                    await { views().any { it is EditText && it.id == R.id.vault_native_recovery_word_input && it.isEnabled } }
                    main { owned.findViewById<EditText>(R.id.vault_native_recovery_word_input)
                        .setText((if (position == 23) "art" else "abandon") + " ") }
                }
                await { views().filterIsInstance<TextView>().any { it.isShown && it.text.toString() == "All 24 words entered." } }
                await {
                    val insets = overlay().rootWindowInsets
                    insets?.isVisible(android.view.WindowInsets.Type.ime()) == false &&
                        insets.getInsets(android.view.WindowInsets.Type.ime()).bottom == 0
                }
            } else {
                SetupBackupUi(actor).revealWords()
                main { check(action().performClick()) }
                repeat(24) { position ->
                    val word = if (position == 23) "art" else "abandon"
                    await { views().filterIsInstance<TextView>().any { it.isShown && it.text.toString() == "Select word ${position + 1}" } &&
                        views().filterIsInstance<Button>().any { it.isEnabled && it.text.toString() == word } }
                    main { check(views().filterIsInstance<Button>().single {
                        it.isShown && it.isEnabled && it.text.toString() == word }.performClick()) }
                }
                await { SetupBackupUi(actor).confirmedVisible() }
            }
            val directory = File(owned.filesDir, "save-busy-${if (restore) "restore" else "create"}").apply { mkdirs() }
            var button: Button? = null
            var heading: TextView? = null
            main {
                owned.recoveryCommitBarrier = { entered.countDown(); check(release.await(15, TimeUnit.SECONDS)) }
                if (restore) {
                    button = action()
                    heading = overlay().findViewById(R.id.vault_native_recovery_title)
                    check(checkNotNull(button).performClick())
                }
            }
            if (!restore) SetupBackupUi(actor).save()
            stage = "busy action"
            check(entered.await(10, TimeUnit.SECONDS))
            actor.waitForIdleSync()
            if (restore) main {
                val surface = overlay()
                val primary = checkNotNull(button)
                check(action() === primary && !primary.isEnabled)
                check(surface.findViewById<TextView>(R.id.vault_native_recovery_title) === heading)
                check(primary.stateDescription == "Protecting your vault")
                val visible = Rect()
                check(primary.getGlobalVisibleRect(visible) && visible.height() == primary.height &&
                    visible.width() == primary.width)
                val spinner = descendants(surface).filterIsInstance<ProgressBar>().single()
                check(spinner.isIndeterminate)
                val bounds = Rect(); spinner.getHitRect(bounds)
                check(Rect(primary.left, primary.top, primary.right, primary.bottom).contains(bounds))
                check(surface.handleBack())
                surface.findViewById<View>(R.id.vault_native_recovery_close).performClick()
                primary.performClick()
                check(surface.isAttachedToWindow)
            } else {
                await { SetupBackupUi(actor).savingVisible() }
                check(SetupBackupUi(actor).confirmedVisible() && !SetupBackupUi(actor).saveEnabled())
                main { check(views().none { it is AndroidRecoveryOverlay }) }
                check(actor.uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_BACK))
                actor.waitForIdleSync()
                check(SetupBackupUi(actor).savingVisible() && !SetupBackupUi(actor).saveEnabled())
                check(owned.recoveryResult == null)
            }
            main { owned.window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE) }
            try {
                SystemClock.sleep(150)
                val bitmap = checkNotNull(actor.uiAutomation.takeScreenshot())
                try { File(directory, "busy.png").outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) } }
                finally { bitmap.recycle() }
            } finally { main { owned.window.addFlags(WindowManager.LayoutParams.FLAG_SECURE) } }
            release.countDown()
            stage = "native settlement"
            await { owned.recoveryResult != null && views().none { it is AndroidRecoveryOverlay } }
            main { check(owned.recoveryResult?.isSuccess == true && !owned.nativeVault.isBusy) }
            File(directory, "receipt.json").writeText(JSONObject()
                .put("publicFixtureOnly", true).put("realNativePublicationCompleted", true)
                .put("samePageAndActionWhileBusy", true).put("backAndDuplicateTapBlocked", true)
                .put("busyPresentation", if (restore) "native-word24-continue" else "flutter-confirmed-disabled-save")
                .put("nativeOverlayRetiredAfterSettlement", true).put("homeRouteExercised", false)
                .put("osHardwareProtectionEstablished", false).toString(2))
            result.putString("saveBusyDirectory", directory.absolutePath)
            actor.finish(Activity.RESULT_OK, result)
        } catch (error: Throwable) {
            result.putString("saveBusyFailure", "$stage: ${error.javaClass.simpleName}: ${error.stackTrace.firstOrNull()}")
            actor.finish(Activity.RESULT_CANCELED, result)
        } finally {
            release.countDown()
            activity?.let { owned -> main { owned.recoveryCommitBarrier = null } }
        }
    }

    private fun main(action: () -> Unit) {
        var failure: Throwable? = null
        actor.runOnMainSync { try { action() } catch (error: Throwable) { failure = error } }
        failure?.let { throw it }
    }

    private fun await(condition: () -> Boolean) {
        val deadline = SystemClock.elapsedRealtime() + 20_000
        while (SystemClock.elapsedRealtime() < deadline) {
            var ready = false
            main { ready = condition() }
            if (ready) return
            SystemClock.sleep(25)
        }
        error("Public busy fixture timed out")
    }

    private fun descendants(view: View): List<View> = listOf(view) +
        if (view is ViewGroup) (0 until view.childCount).flatMap { descendants(view.getChildAt(it)) } else emptyList()
}
