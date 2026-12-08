package com.keplr.vizor.vault

import android.app.Activity
import android.app.Instrumentation
import android.content.Intent
import android.os.Bundle
import android.os.SystemClock
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.json.JSONObject

/** Public fixture through real Flutter actions and native publication/drain. */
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
            SystemAppearance.LIGHT.apply(actor)
            val owned = actor.startActivitySync(Intent(actor.targetContext, E2EMainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra("vaultPublicRecoveryFixture", true)
                .putExtra("vaultMultiWalletStoreMode", true)
                .putExtra("vaultE2ERootNamespace", "save-busy-${java.util.UUID.randomUUID()}")) as E2EMainActivity
            activity = owned
            await { owned.hasWindowFocus() && owned.lastInventoryState == VaultInventoryState.EMPTY }
            val owner = (actor as RecoveryInstrumentation).startCheckedRecoveryComponent(owned,
                if (restore) AndroidRecoverySession.Mode.RESTORE else AndroidRecoverySession.Mode.CREATE)
            val input = RecoveryInputUi(actor, owned)
            val backup = SetupBackupUi(actor)
            stage = "confirmed input"
            if (restore) {
                input.awaitVisible()
                repeat(24) { input.enterWord(if (it == 23) "art" else "abandon") }
                await { input.isComplete() && owned.window.decorView.rootWindowInsets
                    ?.isVisible(android.view.WindowInsets.Type.ime()) != true }
            } else {
                WordDisplayUi(actor).continueBackup()
                repeat(24) { check(backup.answerGeneratedQuiz(owned) == it + 1) }
                await { backup.confirmedVisible() }
            }
            main { owned.recoveryCommitBarrier = { entered.countDown(); check(release.await(15, TimeUnit.SECONDS)) } }
            if (restore) input.continueRestore() else backup.save()
            stage = "busy action"
            check(entered.await(10, TimeUnit.SECONDS))
            await { backup.savingVisible() }
            check(if (restore) input.isComplete() else backup.confirmedVisible())
            check(owned.recoveryResult == null)
            main { check(MainActivity::class.java.getDeclaredField("recoveryOwner")
                .apply { isAccessible = true }.get(owned) === owner) }
            check(actor.uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_BACK))
            actor.waitForIdleSync()
            check(backup.savingVisible() && owned.recoveryResult == null)
            release.countDown()
            stage = "native settlement"
            await { owned.recoveryResult != null && !owned.nativeVault.isBusy }
            main {
                check(owned.recoveryResult?.isSuccess == true)
                check(MainActivity::class.java.getDeclaredField("recoveryOwner")
                    .apply { isAccessible = true }.get(owned) == null)
            }
            val directory = owned.filesDir.resolve("save-busy-${if (restore) "restore" else "create"}").apply { mkdirs() }
            directory.resolve("receipt.json").writeText(JSONObject()
                .put("publicFixtureOnly", true).put("realNativePublicationCompleted", true)
                .put("samePageAndActionWhileBusy", true).put("backBlocked", true)
                .put("busyPresentation", if (restore) "flutter-word24-continue" else "flutter-confirmed-save")
                .put("nativeOwnerRetiredAfterSettlement", true).put("framesCaptured", 0)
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
            if (condition()) return
            SystemClock.sleep(25)
        }
        error("Flutter save/publication did not settle")
    }
}
