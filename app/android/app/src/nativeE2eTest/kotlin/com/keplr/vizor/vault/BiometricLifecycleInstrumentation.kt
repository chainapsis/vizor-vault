package com.keplr.vizor.vault

import android.app.Activity
import android.app.Application
import android.app.Instrumentation
import android.content.Intent
import android.os.Bundle
import android.os.SystemClock
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import org.json.JSONArray
import org.json.JSONObject

/** Runs real framework CryptoObject prompts and records only Activity lifecycle metadata. */
class BiometricLifecycleInstrumentation : Instrumentation() {
    private data class PromptResult(
        val outcome: AndroidVaultBiometrics.Outcome,
        val cleanup: AutoCloseable?,
    )

    private class LifecycleTrace(private val activity: Activity) : Application.ActivityLifecycleCallbacks {
        private val lock = Any()
        private val events = mutableListOf<Pair<String, Long>>()

        fun clear() = synchronized(lock) { events.clear() }

        fun count(name: String): Int = synchronized(lock) { events.count { it.first == name } }

        fun receipt(): JSONObject = synchronized(lock) {
            val names = events.map { it.first }
            JSONObject()
                .put("resumeCount", names.count { it == "onResume" })
                .put("pauseCount", names.count { it == "onPause" })
                .put("stopCount", names.count { it == "onStop" })
                .put("events", JSONArray().also { output ->
                    events.forEach { (name, uptimeMs) ->
                        output.put(JSONObject().put("name", name).put("uptimeMs", uptimeMs))
                    }
                })
        }

        private fun record(candidate: Activity, name: String) {
            if (candidate === activity) synchronized(lock) {
                events += name to SystemClock.uptimeMillis()
            }
        }

        override fun onActivityPrePaused(activity: Activity) = record(activity, "onPause")
        override fun onActivityPreStopped(activity: Activity) = record(activity, "onStop")
        override fun onActivityPreResumed(activity: Activity) = record(activity, "onResume")
        override fun onActivityCreated(activity: Activity, state: Bundle?) = Unit
        override fun onActivityStarted(activity: Activity) = Unit
        override fun onActivityResumed(activity: Activity) = Unit
        override fun onActivityPaused(activity: Activity) = Unit
        override fun onActivityStopped(activity: Activity) = Unit
        override fun onActivitySaveInstanceState(activity: Activity, state: Bundle) = Unit
        override fun onActivityDestroyed(activity: Activity) = Unit
    }

    override fun onCreate(arguments: Bundle?) {
        super.onCreate(arguments)
        start()
    }

    override fun onStart() {
        val activity = startActivitySync(
            Intent(targetContext, E2EMainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
                .putExtra("vaultBiometricVisualAvailable", false)
                .putExtra("vaultBiometricLifecycleAllowUnverifiedKeystore", true),
        ) as E2EMainActivity
        waitForIdleSync()
        val application = activity.application as Application
        val trace = LifecycleTrace(activity)
        application.registerActivityLifecycleCallbacks(trace)

        val receipt = JSONObject()
            .put("schema", 1)
            .put("sdk", android.os.Build.VERSION.SDK_INT)
            .put("buildFingerprint", android.os.Build.FINGERPRINT)
            .put("activity", activity.javaClass.name)
            .put("promptApi", "android.hardware.biometrics.BiometricPrompt.authenticate(CryptoObject)")
        var failure: Throwable? = null
        try {
            receipt.put("setup", runSetupPrompt(activity, trace))
            receipt.put("settings", runSettingsPrompt(activity, trace))
            receipt.put("negativeControl", runHomeBackgroundControl(activity, trace))
        } catch (error: Throwable) {
            failure = error
            receipt.put("failureType", error.javaClass.name)
                .put("failureMessage", error.message ?: "")
        } finally {
            application.unregisterActivityLifecycleCallbacks(trace)
            runOnMainSync { activity.finish() }
        }

        val output = Bundle().apply { putString("stream", receipt.toString() + "\n") }
        finish(if (failure == null) Activity.RESULT_OK else Activity.RESULT_CANCELED, output)
    }

    private fun runSetupPrompt(activity: Activity, trace: LifecycleTrace): JSONObject {
        val operation = AtomicReference<AndroidVaultBiometrics.EnrollmentOperation?>()
        val result = runPrompt("setup", trace) { completed ->
            runOnMainSync {
                operation.set(AndroidVaultBiometrics.beginEnrollment(
                    activity,
                    WalletCredentialMethod.PIN,
                    completed = completed,
                ))
            }
        }
        val cleanupSucceeded = runCatching { result.cleanup?.close() }.isSuccess
        operation.getAndSet(null)?.close()
        check(cleanupSucceeded) { "Setup enrollment cleanup failed" }
        check(result.outcome == AndroidVaultBiometrics.Outcome.SUCCESS) {
            "Setup framework prompt returned ${result.outcome}"
        }
        return successfulPromptReceipt("Setup", trace).put("outcome", result.outcome.name)
            .put("cleanupSucceeded", cleanupSucceeded)
    }

    private fun runSettingsPrompt(activity: Activity, trace: LifecycleTrace): JSONObject {
        val walletId = ByteArray(16) { (it + 1).toByte() }
        val binding = WalletCredentialBinding(WalletCredentialMethod.PIN, walletId)
        return try {
            val result = runPrompt("settings", trace) { completed ->
                runOnMainSync {
                    AndroidVaultBiometrics.enroll(activity, binding, current = { true }) { outcome ->
                        completed(outcome, null)
                    }
                }
            }
            check(result.outcome == AndroidVaultBiometrics.Outcome.SUCCESS) {
                "Settings framework prompt returned ${result.outcome}"
            }
            val promptReceipt = successfulPromptReceipt("Settings", trace)
            val configuredBeforeCleanup = AndroidVaultBiometrics.configuredForSettings(activity, walletId)
            AndroidVaultBiometrics.disable(activity, walletId)
            val configuredAfterCleanup = AndroidVaultBiometrics.configuredForSettings(activity, walletId)
            check(configuredBeforeCleanup && !configuredAfterCleanup) {
                "Settings biometric binding cleanup was not exact"
            }
            promptReceipt.put("outcome", result.outcome.name)
                .put("configuredBeforeCleanup", configuredBeforeCleanup)
                .put("configuredAfterCleanup", configuredAfterCleanup)
        } finally {
            binding.close()
        }
    }

    private fun runPrompt(
        stage: String,
        trace: LifecycleTrace,
        startPrompt: (((AndroidVaultBiometrics.Outcome, AndroidVaultBiometrics.PendingEnrollment?) -> Unit) -> Unit),
    ): PromptResult {
        val latch = CountDownLatch(1)
        val result = AtomicReference<PromptResult?>()
        trace.clear()
        startPrompt { outcome, cleanup ->
            result.set(PromptResult(outcome, cleanup))
            latch.countDown()
        }
        sendStatus(2, Bundle().apply { putString("stream", "BIOMETRIC_LIFECYCLE_STAGE=$stage\n") })
        check(latch.await(45, TimeUnit.SECONDS)) { "$stage framework prompt timed out" }
        waitForIdleSync()
        sendStatus(2, Bundle().apply { putString("stream", "BIOMETRIC_LIFECYCLE_STAGE=$stage-dismissed\n") })
        Thread.sleep(5_000)
        return checkNotNull(result.get())
    }

    private fun successfulPromptReceipt(stage: String, trace: LifecycleTrace): JSONObject {
        val receipt = trace.receipt()
        check(receipt.getInt("pauseCount") == 0) { "$stage prompt paused MainActivity" }
        check(receipt.getInt("stopCount") == 0) { "$stage prompt stopped MainActivity" }
        return receipt
    }

    private fun runHomeBackgroundControl(
        activity: E2EMainActivity,
        trace: LifecycleTrace,
    ): JSONObject {
        trace.clear()
        sendStatus(2, Bundle().apply {
            putString("stream", "BIOMETRIC_LIFECYCLE_STAGE=negative-control-home\n")
        })
        uiAutomation.executeShellCommand("input keyevent 3").close()
        waitForCount(trace, "onPause")
        waitForCount(trace, "onStop")
        val background = trace.receipt()
        sendStatus(2, Bundle().apply {
            putString("stream", "BIOMETRIC_LIFECYCLE_STAGE=negative-control-return\n")
        })
        targetContext.startActivity(
            Intent(targetContext, E2EMainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT),
        )
        waitForIdleSync()
        waitForCount(trace, "onResume")
        sendStatus(2, Bundle().apply {
            putString("stream", "BIOMETRIC_LIFECYCLE_STAGE=negative-control-returned\n")
        })
        return trace.receipt()
            .put("backgroundPauseCount", background.getInt("pauseCount"))
            .put("backgroundStopCount", background.getInt("stopCount"))
    }

    private fun waitForCount(trace: LifecycleTrace, event: String) {
        val deadline = SystemClock.uptimeMillis() + 10_000
        while (trace.count(event) == 0 && SystemClock.uptimeMillis() < deadline) {
            Thread.sleep(25)
        }
        check(trace.count(event) > 0) { "Negative control did not observe $event" }
    }
}
