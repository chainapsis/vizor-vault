package com.keplr.vizor.vault

import android.app.Activity
import android.app.Instrumentation
import android.content.Intent
import android.graphics.Bitmap
import android.os.Bundle
import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.Button
import android.widget.EditText
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/** Actual native component layouts with public fixtures; never custody/authentication evidence. */
internal class NativeCredentialDesignFixture(private val actor: Instrumentation) {
    private lateinit var activity: E2EMainActivity
    private lateinit var directory: File
    private val frames = JSONArray()
    private var surface: View? = null
    private var cleanup: (() -> Unit)? = null
    private var compactOnly = false
    private var backupOnly = false
    private var stage = "startup"
    private var focusPurpose: String? = null

    fun run(arguments: Bundle) {
        val result = Bundle()
        try {
            check(actor.targetContext.packageName == "com.keplr.vizor.vault.e2e")
            AppAppearance.write(actor.targetContext, AppAppearance.Theme.LIGHT)
            compactOnly = arguments.getString("states") == "compact-credentials"
            backupOnly = arguments.getString("states") == "backup-large"
            val availabilityOnly = arguments.getString("states") == "biometric-availability"
            focusPurpose = arguments.getString("purpose")?.also { value ->
                check(compactOnly && WalletPasscodePurpose.entries.any { it.name == value })
            }
            directory = File(actor.targetContext.filesDir,
                "native-credential-design/${checkNotNull(arguments.getString("profile"))}").apply { mkdirs() }
            activity = actor.startActivitySync(Intent(actor.targetContext, E2EMainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra("vaultPublicRecoveryFixture", true)
                .putExtra("vaultE2ERootNamespace", "credential-design-${java.util.UUID.randomUUID()}")) as E2EMainActivity
            actor.waitForIdleSync()
            if (arguments.getString("states") == "hidden-entry") {
                captureHiddenEntry()
                File(directory, "receipt.json").writeText(JSONObject()
                    .put("publicFixtureOnly", true).put("protectedReadOrCommitInvoked", false)
                    .put("nativeStatusPresentationOnly", true)
                    .put("secureWindowRestoredAfterEachPublicScreenshot", true)
                    .put("frames", frames).toString(2))
                result.putString("nativeCredentialDirectory", directory.absolutePath)
                actor.finish(Activity.RESULT_OK, result)
                return
            }
            if (arguments.getString("states") == "standalone-unlock") {
                captureStandaloneUnlock()
                File(directory, "receipt.json").writeText(JSONObject()
                    .put("publicFixtureOnly", true).put("credentialsSubmitted", false)
                    .put("pinFirst", true).put("directCredentialSwitches", true)
                    .put("osAuthenticationEstablished", false).put("frames", frames).toString(2))
                result.putString("nativeCredentialDirectory", directory.absolutePath)
                actor.finish(Activity.RESULT_OK, result)
                return
            }
            if (!compactOnly && !backupOnly) {
            for (setup in if (availabilityOnly) listOf(false) else listOf(true, false)) {
                main {
                    activity.intent.putExtra("vaultBiometricVisualAvailable", true)
                    val view = WalletCredentialChoiceOverlay(activity, setup, { _, _ -> }, {})
                    view.present(root()); surface = view; cleanup = view::close
                }
                capture(if (setup) "01-method" else "02-change-method"); close()
            }
            main {
                activity.intent.putExtra("vaultBiometricVisualAvailable", false)
                val view = WalletCredentialChoiceOverlay(activity, true, { _, _ -> }, {})
                view.present(root()); surface = view; cleanup = view::close
            }
            capture("01u-biometric-capability"); close()
            }
            if (!availabilityOnly) {
            for (purpose in WalletPasscodePurpose.entries.filter {
                (!compactOnly || it in setOf(WalletPasscodePurpose.UNLOCK, WalletPasscodePurpose.OLD_PASSCODE)) && focusPurpose == null && !backupOnly
            }) {
                main {
                    val view = WalletPasscodeOverlay(activity, purpose,
                        { bytes, done -> bytes.fill(0); done(Result.success(ByteArray(0))) },
                        { it(Result.success(Unit)) }, {}, walletName = "Public Fixture",
                        showsSetupProgress = purpose == WalletPasscodePurpose.SET,
                        switchCredential = if (purpose == WalletPasscodePurpose.UNLOCK) ({}) else null)
                    view.present(root()); surface = view; cleanup = view::close
                }
                capture("pin-${purpose.name.lowercase()}")
                if (compactOnly) {
                    main {
                        check(descendants(checkNotNull(surface)).filterIsInstance<Button>()
                            .single { it.text.toString() == "0" }.performClick())
                    }
                    capture("pin-${purpose.name.lowercase()}-entered")
                }
                if (purpose == WalletPasscodePurpose.SET) {
                    main { for (digit in 1..6) check(descendants(checkNotNull(surface)).filterIsInstance<Button>()
                        .single { it.text.toString() == digit.toString() }.performClick()) }
                    capture("pin-confirm")
                }
                close()
            }
            for (purpose in WalletPasscodePurpose.entries.filter { focusPurpose == null || it.name == focusPurpose }.filter { !backupOnly }) {
                main {
                    val view = WalletPasswordOverlay(activity, purpose,
                        { bytes, done -> bytes.fill(0); done(Result.success(ByteArray(0))) },
                        { it(Result.success(Unit)) }, {}, walletName = "Public Fixture",
                        showsSetupProgress = false,
                        switchCredential = if (purpose == WalletPasscodePurpose.UNLOCK) ({}) else null)
                    view.present(root()); surface = view; cleanup = view::close
                }
                capture("password-${purpose.name.lowercase()}", keyboard = true)
                if (purpose == WalletPasscodePurpose.SET) {
                    main {
                        descendants(checkNotNull(surface)).filterIsInstance<EditText>().single().setText("PublicFixture1!")
                        check(descendants(checkNotNull(surface)).filterIsInstance<Button>()
                            .single { it.text.toString() == "Continue" }.performClick())
                    }
                    capture("password-confirm", keyboard = true)
                }
                close()
            }
            if (!compactOnly) {
            if (!backupOnly) {
            main {
                val view = WalletPasswordOverlay(activity, WalletPasscodePurpose.SET,
                    { bytes, done -> bytes.fill(0); done(Result.success(ByteArray(0))) },
                    { it(Result.success(Unit)) }, {}, showsSetupProgress = true)
                view.present(root()); surface = view; cleanup = view::close
            }
            capture("06-password-setup", keyboard = true); close()
            main {
                val view = AndroidPassphraseOverlay(activity, "public-layout-only", activity.nativeVault, { true }, {})
                // No beginPassphrase or submit: this component render has no authorization owner.
                root().addView(view, ViewGroup.LayoutParams(-1, -1))
                surface = view; cleanup = view::close
                descendants(view).filterIsInstance<EditText>().first().requestFocus()
            }
            capture("10-hidden-entry", keyboard = true); close()
            }
            main {
                val session = AndroidRecoverySession(activity.createRecoveryNative { false },
                    SystemClock::elapsedRealtime, AndroidRecoverySession.Mode.CREATE)
                val view = AndroidRecoveryOverlay(activity, session, AndroidVaultProfile.STRONGBOX, activity.nativeVault) {}
                view.present(root()); surface = view; cleanup = view::close
            }
            capture("11-backup-covered")
            main { check(checkNotNull(surface).findViewById<View>(R.id.vault_native_recovery_show_words).performClick()) }
            capture("11-backup-revealed")
            if (backupOnly) {
                main {
                    val grid = descendants(checkNotNull(surface)).filterIsInstance<NativeSecretWordGrid>().single()
                    check(grid.childCount == 24 && (grid.getChildAt(0) as ViewGroup).childCount == 1)
                    val scroll = descendants(checkNotNull(surface)).filterIsInstance<android.widget.ScrollView>().first()
                    scroll.scrollTo(0, scroll.getChildAt(0).height)
                }
                capture("11-backup-large-bottom")
            }
            main {
                val view = checkNotNull(surface)
                AndroidRecoveryOverlay::class.java.getDeclaredMethod("clearColumn").apply { isAccessible = true }.invoke(view)
                AndroidRecoveryOverlay::class.java.declaredMethods.single { it.name == "renderStatus" }
                    .apply { isAccessible = true }.invoke(view,
                        activity.getString(R.string.native_recovery_protecting_title), null,
                        NativeVizorGlyph.LOCK, NativeVizorStyle(activity).heading, false, null, true)
            }
            capture("committing"); close()
            }
            }
            File(directory, "receipt.json").writeText(JSONObject()
                .put("publicFixtureOnly", true).put("protectedReadOrCommitInvoked", false)
                .put("osAuthenticationEstablished", false).put("secureWindowRestoredAfterEachPublicScreenshot", true)
                .put("systemKeyboardPixelsIncluded", true).put("frames", frames).toString(2))
            result.putString("nativeCredentialDirectory", directory.absolutePath)
            actor.finish(Activity.RESULT_OK, result)
        } catch (error: Throwable) {
            result.putString("nativeCredentialFailure", "$stage: ${error.javaClass.simpleName}: ${error.stackTrace.firstOrNull()}")
            actor.finish(Activity.RESULT_CANCELED, result)
        } finally { if (cleanup != null) close() }
    }

    private fun captureStandaloneUnlock() {
        val worker = java.util.concurrent.Executors.newSingleThreadExecutor()
        val closed = java.util.concurrent.CountDownLatch(1)
        val flow = AndroidWalletFlow(activity, activity.nativeVault, worker, 1) { closed.countDown() }
        fun awaitScreen(password: Boolean) {
            val deadline = SystemClock.elapsedRealtime() + 10_000
            while (SystemClock.elapsedRealtime() < deadline) {
                main {
                    check(descendants(root()).none { it is WalletCredentialChoiceOverlay && it.isShown })
                    surface = descendants(root()).singleOrNull {
                        it.isShown && if (password) it is WalletPasswordOverlay else it is WalletPasscodeOverlay
                    }
                }
                if (surface != null) return
                SystemClock.sleep(25)
            }
            error("Standalone credential screen was not presented")
        }
        fun switch(label: String) = main {
            check(descendants(checkNotNull(surface)).filterIsInstance<Button>().single {
                it.text.toString() == label && it.isEnabled
            }.performClick())
        }
        try {
            main { flow.present() }
            awaitScreen(false); capture("cold-pin")
            switch("Use a password")
            awaitScreen(true); capture("cold-password", keyboard = true)
            switch("Use a 6-digit PIN")
            awaitScreen(false); capture("cold-pin-return")
        } finally {
            main { flow.close() }
            check(closed.await(10, java.util.concurrent.TimeUnit.SECONDS))
            surface = null
            worker.shutdown()
        }
    }

    private fun captureHiddenEntry() {
        for (state in listOf("composition", "invalid", "required", "resource-limit", "spaces", "finishing")) {
            main {
                val view = AndroidPassphraseOverlay(activity, "public-hidden-layout-only", activity.nativeVault, { true }, {})
                // Mount native presentation without beginning a passphrase or obtaining custody.
                root().addView(view, ViewGroup.LayoutParams(-1, -1))
                surface = view; cleanup = view::close
                val fields = descendants(view).filterIsInstance<EditText>()
                fields.first().requestFocus()
                fun status(resource: Int) {
                    AndroidPassphraseOverlay::class.java.getDeclaredMethod("showStatus", String::class.java,
                        Boolean::class.javaPrimitiveType, Boolean::class.javaPrimitiveType)
                        .apply { isAccessible = true }.invoke(view, activity.getString(resource), true, false)
                }
                when (state) {
                    "composition" -> {
                        fields.forEach { it.setText("PublicFixture") }
                        fields.first().editableText.setSpan(Any(), 0, fields.first().length(),
                            android.text.Spanned.SPAN_EXCLUSIVE_EXCLUSIVE or android.text.Spanned.SPAN_COMPOSING)
                        AndroidPassphraseOverlay::class.java.getDeclaredMethod("submit")
                            .apply { isAccessible = true }.invoke(view)
                    }
                    "invalid" -> status(R.string.native_passphrase_invalid)
                    "required" -> AndroidPassphraseOverlay::class.java.getDeclaredMethod("submit")
                        .apply { isAccessible = true }.invoke(view)
                    "resource-limit" -> status(R.string.native_passphrase_too_long)
                    "spaces" -> fields.forEach { it.setText(" PublicFixture ") }
                    "finishing" -> {
                        fields.forEach { it.setText("PublicFixture") }
                        AndroidPassphraseOverlay::class.java.getDeclaredField("accepted")
                            .apply { isAccessible = true }.setBoolean(view, true)
                        AndroidPassphraseOverlay::class.java.getDeclaredMethod("showFinishing")
                            .apply { isAccessible = true }.invoke(view)
                        fields.forEach { it.editableText.clear() }
                    }
                }
            }
            capture("hidden-$state", keyboard = state != "finishing")
            close()
        }
    }

    private fun root(): ViewGroup = activity.findViewById(android.R.id.content)
    private fun main(action: () -> Unit) {
        var failure: Throwable? = null
        actor.runOnMainSync { try { action() } catch (error: Throwable) { failure = error } }
        failure?.let { throw it }
    }
    private fun close() {
        main {
            cleanup?.invoke(); cleanup = null
            surface = null
            activity.getSystemService(android.view.inputmethod.InputMethodManager::class.java)
                .hideSoftInputFromWindow(root().windowToken, 0)
        }
        actor.waitForIdleSync()
    }
    private fun capture(name: String, keyboard: Boolean = false) {
        stage = name
        SystemClock.sleep(650); actor.waitForIdleSync()
        if (keyboard) {
            main {
                val field = descendants(checkNotNull(surface)).filterIsInstance<EditText>().first()
                field.requestFocus()
                activity.getSystemService(android.view.inputmethod.InputMethodManager::class.java)
                    .showSoftInput(field, android.view.inputmethod.InputMethodManager.SHOW_IMPLICIT)
            }
            val deadline = SystemClock.elapsedRealtime() + 3_000
            while (SystemClock.elapsedRealtime() < deadline &&
                checkNotNull(surface).rootWindowInsets?.isVisible(android.view.WindowInsets.Type.ime()) != true) {
                SystemClock.sleep(50)
            }
            check(checkNotNull(surface).rootWindowInsets?.isVisible(android.view.WindowInsets.Type.ime()) == true)
            SystemClock.sleep(250); actor.waitForIdleSync()
        }
        var visibilityFailure: Throwable? = null
        main {
            val view = checkNotNull(surface)
            check(view.isShown && view.width > 0 && view.height > 0)
            try { if (compactOnly) {
                fun fullyVisible(target: View) {
                    val rect = android.graphics.Rect()
                    val visible = target.getGlobalVisibleRect(rect) && rect.height() == target.height && rect.width() == target.width
                    if (!visible) File(directory, "$stage-visibility.json").writeText(JSONObject()
                        .put("stage", stage).put("visibleRect", rect.toShortString())
                        .put("targetWidth", target.width).put("targetHeight", target.height)
                        .put("surfaceHeight", view.height)
                        .put("imeBottom", view.rootWindowInsets?.getInsets(android.view.WindowInsets.Type.ime())?.bottom)
                        .put("scrollY", descendants(view).filterIsInstance<android.widget.ScrollView>().single().scrollY)
                        .put("scrollHeight", descendants(view).filterIsInstance<android.widget.ScrollView>().single().height)
                        .toString(2))
                    check(visible)
                }
                if (view is WalletPasscodeOverlay) {
                    check(descendants(view).filterIsInstance<android.widget.ScrollView>().single().scrollY == 0)
                    descendants(view).filterIsInstance<Button>()
                        .filter { it.text.toString().toIntOrNull() != null }.also { check(it.size == 10) }
                        .forEach(::fullyVisible)
                    if (name.endsWith("-entered")) fullyVisible(descendants(view).filterIsInstance<Button>()
                        .single { it.contentDescription == "Delete" })
                }
                if (view is WalletPasswordOverlay) fullyVisible(descendants(view).filterIsInstance<NativeVizorText>()
                    .single { it.isAccessibilityHeading && it.lineBoxSp == VaultFoundationTokens.title.lineHeightSp })
            } } catch (error: Throwable) { visibilityFailure = error }
            check(activity.packageName == "com.keplr.vizor.vault.e2e")
            check(activity.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE != 0)
            // The isolated actor owns only public fixture input. Production
            // capture policy is unchanged; restore it before advancing.
            activity.window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
        try {
            SystemClock.sleep(120); actor.waitForIdleSync()
            val bitmap = checkNotNull(actor.uiAutomation.takeScreenshot())
            try {
                File(directory, "$name.png").outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
                frames.put(JSONObject().put("id", name).put("width", bitmap.width).put("height", bitmap.height))
            } finally { bitmap.recycle() }
        } finally {
            main { activity.window.addFlags(WindowManager.LayoutParams.FLAG_SECURE) }
        }
        visibilityFailure?.let { throw it }
    }
    private fun descendants(view: View): List<View> = listOf(view) +
        if (view is ViewGroup) (0 until view.childCount).flatMap { descendants(view.getChildAt(it)) } else emptyList()
}
