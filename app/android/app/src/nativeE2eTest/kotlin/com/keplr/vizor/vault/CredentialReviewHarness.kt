package com.keplr.vizor.vault

import android.app.Instrumentation
import android.content.Intent
import android.os.SystemClock
import android.view.accessibility.AccessibilityNodeInfo
import org.json.JSONArray
import org.json.JSONObject
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/** Real-Rust Android credential review cases driven through public Flutter controls. */
internal class CredentialReviewHarness(
    private val actor: Instrumentation,
    private val rows: JSONArray,
    private val setStep: (String) -> Unit,
) {
    private val context get() = actor.targetContext
    private val ui by lazy { CredentialUi(actor) }
    private val pin = intArrayOf(0, 1, 2, 3, 4, 5)
    private val wrongPin = intArrayOf(1, 1, 1, 1, 1, 1)
    private var activity: E2EMainActivity? = null
    private var namespace = ""

    fun run(phase: String, namespace: String, location: java.io.File) {
        this.namespace = namespace
        setStep("review-$phase")
        when (phase) {
            "unlock-right" -> unlockRight(location)
            "unlock-shade" -> unlockUnderShade()
            "unlock-wrong" -> unlockWrong(location)
            "setup-rewind" -> setupRewind(location)
            "signing" -> signing(location)
            "kinds-twice" -> kindsTwice(location)
            "delete-biometrics" -> deleteVault(location, withBiometrics = true)
            "delete-no-log" -> deleteWithoutLog(location)
            "lifecycle-cancel" -> lifecycleCancel(location)
            "destroy-ack" -> destroyAfterPin(location)
            "settings-after" -> settingsAfter(location)
            else -> error("Unknown credential review phase")
        }
    }

    private fun record(name: String, body: () -> JSONObject) {
        setStep(name)
        val started = SystemClock.elapsedRealtime()
        val detail = body()
        val elapsed = SystemClock.elapsedRealtime() - started
        val row = detail.put("name", name).put("pass", true)
            .put("elapsedMs", elapsed)
            .put("seconds", "%.3f".format(java.util.Locale.ROOT, elapsed / 1000.0))
        rows.put(row)
    }

    private fun ms(start: Long): Long = SystemClock.elapsedRealtime() - start
    private fun seconds(millis: Long): String =
        "%.3f".format(java.util.Locale.ROOT, millis / 1000.0)

    private fun unlockRight(location: java.io.File) {
        record("review-01-unlock-right-pin") {
            val a = openLockedWallet()
            await(15_000, "right unlock prompt") { ui.isVisible() && ui.isPin() }
            val elapsed = ui.enterPinMeasured(pin, 30_000) { homeVisible() }
            awaitHome()
            finishActivity(a)
            JSONObject().put("fromLastPinDigitToHomeMs", elapsed)
                .put("fromLastPinDigitToHomeSeconds", seconds(elapsed))
        }
    }

    private fun unlockUnderShade() {
        record("unlock-under-notification-shade") {
            val a = actor.startActivitySync(
                Intent(context, E2EMainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra("vaultE2ERootNamespace", namespace)
                    .putExtra("vaultPreseededSigningProfile", "independent"),
            ) as E2EMainActivity
            await(30_000, "unlock prompt") { a.hasWindowFocus() && ui.isVisible() && ui.isPin() }
            val reading = CountDownLatch(1)
            val proceed = CountDownLatch(1)
            val executor = MainActivity::class.java.getDeclaredField("probeExecutor")
                .apply { isAccessible = true }.get(a) as ExecutorService
            fun shade(action: String) {
                val pipe = actor.uiAutomation.executeShellCommand("cmd statusbar $action")
                android.os.ParcelFileDescriptor.AutoCloseInputStream(pipe).use { it.readBytes() }
            }
            // Hold only the post-PIN read. The system shade drives the real window callbacks.
            a.beforeInventoryRead = {
                reading.countDown()
                check(proceed.await(20, TimeUnit.SECONDS))
            }
            try {
                ui.enterPin() // Public preseeded wallet fixture.
                check(reading.await(15, TimeUnit.SECONDS)) { "Missing post-PIN inspection" }
                shade("expand-notifications")
                await(5_000, "shade takes focus") { !a.hasWindowFocus() }
                a.beforeInventoryRead = null
                proceed.countDown()
                // The single probe worker posts its result before this main-thread barrier.
                executor.submit {}.get(10, TimeUnit.SECONDS)
                actor.runOnMainSync { check(!a.hasWindowFocus()) }
            } finally {
                a.beforeInventoryRead = null
                proceed.countDown()
                shade("collapse")
            }
            await(5_000, "focus return") { a.hasWindowFocus() }
            awaitHome()
            finishActivity(a)
            JSONObject().put("homeAfterOneReturn", true)
        }
    }

    private fun unlockWrong(location: java.io.File) {
        record("review-02-unlock-wrong-pin") {
            val a = openLockedWallet()
            await(15_000, "wrong unlock prompt") { ui.isVisible() && ui.isPin() }
            val mismatch = "That PIN didn’t open a vault."
            val wrongMs = ui.enterPinMeasured(wrongPin, 30_000) {
                ui.hasLabel(mismatch) && ui.isVisible()
            }
            check(ui.hasLabel(mismatch)) { "Wrong PIN feedback was not shown" }
            val rightMs = ui.enterPinMeasured(pin, 30_000) { homeVisible() }
            awaitHome()
            finishActivity(a)
            JSONObject().put("wrongPinFromLastDigitToRefusalMs", wrongMs)
                .put("wrongPinFromLastDigitToRefusalSeconds", seconds(wrongMs))
                .put("rightPinAfterWrongFromLastDigitToHomeMs", rightMs)
                .put("rightPinAfterWrongFromLastDigitToHomeSeconds", seconds(rightMs))
        }
    }

    private fun setupRewind(location: java.io.File) {
        record("review-03-setup-back-at-confirm") {
            var a = launch()
            check(a.lastInventoryState == VaultInventoryState.EMPTY) { "Setup rewind requires an empty store" }
            setupRestore(a, rewind = true)
            awaitHome()
            finishActivity(a)
            check(WalletNative.lock())
            a = launch()
            await(15_000, "post-rewind unlock prompt") { ui.isVisible() && ui.isPin() }
            val elapsed = ui.enterPinMeasured(pin, 30_000) { homeVisible() }
            awaitHome()
            finishActivity(a)
            JSONObject().put("backAtConfirmReturnedToSetAndCompleted", true)
                .put("postSetupUnlockMs", elapsed)
        }
    }

    private fun signing(location: java.io.File) {
        record("review-04-signing-pin-then-callback") {
            val a = openUnlockedHome()
            val switchResult = AtomicReference<Boolean?>()
            actor.runOnMainSync { a.activateFixtureNetwork(2, switchResult::set) }
            await(20_000, "signing network credential") { ui.isVisible() || switchResult.get() != null }
            check(switchResult.get() == null) {
                "Signing network entry was refused before credential: result=${switchResult.get()}"
            }
            ui.enterPin(pin)
            await(30_000, "signing testnet switched") { switchResult.get() != null }
            check(switchResult.get() == true && NativeBridge.signerNetwork() == 2)
            awaitHome()
            // Two real signing approvals through the public Scan Request route.
            val frames = context.assets.open("${NativeRoundFixture.BASE}-request-frames.json").use {
                val source = JSONObject(it.readBytes().toString(Charsets.UTF_8)).getJSONArray("frames")
                (0 until source.length()).map { source.frameBytes(it) }
            }
            check(frames.isNotEmpty())
            val timings = JSONArray()
            repeat(2) { index ->
                a.twoAppRequestFrames = frames
                awaitHome()
                clickId("vault.action.scan_request")
                await(20_000, "signing scan or home unlock") {
                    node("vault.home.unlock")?.let { it.isEnabled && it.isClickable } == true ||
                        node("vault.screen.request_scan") != null || node("vault.screen.review") != null
                }
                val homeUnlock = node("vault.home.unlock")
                if (homeUnlock != null) {
                    check(homeUnlock.isEnabled && homeUnlock.isClickable)
                    check(homeUnlock.performAction(AccessibilityNodeInfo.ACTION_CLICK))
                    actor.waitForIdleSync()
                }
                allowCameraPermissionIfPrompted()
                await(30_000, "signing review") { node("vault.screen.review") != null && node("vault.review.approve") != null }
                clickId("vault.review.approve")
                await(15_000, "signing credential prompt") { ui.isVisible() }
                val started = SystemClock.elapsedRealtime()
                ui.enterPin(pin)
                await(30_000, "signing response") { node("vault.screen.response") != null }
                val elapsed = ms(started)
                timings.put(JSONObject().put("index", index + 1).put("seconds", seconds(elapsed)))
                clickId("vault.response.done")
                await(30_000, "signing response cleanup") {
                    node("vault.screen.response") == null && node("vault.action.scan_request") != null &&
                        !a.nativeVault.isBusy
                }
                awaitHome()
            }
            a.twoAppRequestFrames = null
            finishActivity(a)
            JSONObject().put("signings", timings).put("pinSigningRuns", 2)
        }
    }

    private fun kindsTwice(location: java.io.File) {
        record("review-05-kinds-each-twice") {
            val a = openUnlockedHome()
            val timings = JSONArray()
            fun stepRecord(kind: String, index: Int, body: () -> Unit) {
                val started = SystemClock.elapsedRealtime()
                setStep("review-05-$kind-$index")
                body()
                timings.put(JSONObject().put("kind", kind).put("run", index).put("seconds", seconds(ms(started))))
            }
            // Account QR with the post-quantum transparent keys switched on.
            repeat(2) { index ->
                stepRecord("account-qr-quantum-safe", index + 1) {
                    awaitHome()
                    clickId("vault.home.connect_wallet")
                    await(15_000, "account export") { node("vault.screen.account_export") != null &&
                        node("vault.account_export.approve") != null }
                    if (node("vault.account_export.quantum_safe")?.isChecked != true)
                        clickId("vault.account_export.quantum_safe")
                    await(10_000, "account quantum choice") {
                        node("vault.account_export.quantum_safe")?.isChecked == true
                    }
                    clickId("vault.account_export.approve")
                    await(15_000, "account credential") { ui.isVisible() }
                    ui.enterPin(pin)
                    await(10_000, "account credential dismissed") { !ui.isVisible() }
                    await(30_000, "account qr") { node("vault.screen.account_qr") != null }
                    clickId("vault.account_export.hide")
                    awaitHome()
                }
            }
            // Plain account reveal, with the post-quantum transparent keys switched off.
            repeat(2) { index ->
                stepRecord("account-reveal-shielded-only", index + 1) {
                    awaitHome()
                    clickId("vault.home.connect_wallet")
                    await(15_000, "account export plain") { node("vault.screen.account_export") != null &&
                        node("vault.account_export.approve") != null }
                    if (node("vault.account_export.quantum_safe")?.isChecked == true)
                        clickId("vault.account_export.quantum_safe")
                    await(10_000, "account plain choice") {
                        node("vault.account_export.quantum_safe")?.isChecked == false
                    }
                    clickId("vault.account_export.approve")
                    await(15_000, "account plain credential") { ui.isVisible() }
                    ui.enterPin(pin)
                    await(10_000, "account plain credential dismissed") { !ui.isVisible() }
                    await(30_000, "account plain qr") { node("vault.screen.account_qr") != null }
                    clickId("vault.account_export.hide")
                    awaitHome()
                }
            }
            awaitHome()
            clickId("vault.settings.entry")
            await(15_000, "settings screen") { node("vault.screen.settings") != null }
            check(node("vault.phrase.entry") == null)
            actor.uiAutomation.performGlobalAction(
                android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_BACK,
            )
            awaitHome()
            // Network switch twice in a row with a fresh credential each time.
            fun switchNetwork(target: Int, expectCredential: Boolean) {
                awaitHome()
                await(10_000, "network idle before switch") { !a.nativeVault.isBusy }
                SystemClock.sleep(150)
                val result = AtomicReference<Boolean?>()
                actor.runOnMainSync { a.activateFixtureNetwork(target, result::set) }
                if (expectCredential) {
                    await(20_000, "network credential $target") { ui.isVisible() || result.get() != null }
                    check(result.get() == null) {
                        "Network switch $target refused before credential: result=${result.get()} " +
                            "nativeNetwork=${NativeBridge.signerNetwork()} visible=${visibleSummary()}"
                    }
                    ui.enterPin(pin)
                }
                await(30_000, "network switched $target") { result.get() != null }
                check(result.get() == true && NativeBridge.signerNetwork() == target) {
                    "Network switch $target failed: result=${result.get()} native=${NativeBridge.signerNetwork()}"
                }
                awaitHome()
                await(10_000, "network idle after switch") { !a.nativeVault.isBusy }
            }
            repeat(2) { index ->
                stepRecord("network-switch", index + 1) {
                    switchNetwork(2, expectCredential = true)
                }
                if (index == 0) switchNetwork(1, expectCredential = false)
            }
            finishActivity(a)
            JSONObject().put("runs", timings)
        }
    }

    private fun deleteVault(location: java.io.File, withBiometrics: Boolean) {
        record("review-06-delete-vault") {
            val a = openWallet(withBiometrics = withBiometrics)
            unlockOn(a)
            val binding = readSelectedCredentialBinding()
            val walletId = binding.walletId.copyOf()
            binding.close()
            val configuredBefore = AndroidVaultBiometrics.configuredForSettings(context, walletId)
            if (withBiometrics) check(configuredBefore) { "Biometric enrollment was not saved" }
            val result = AtomicReference<Result<Unit>?>()
            actor.runOnMainSync { a.presentActualSystemRemoval { result.set(it) } }
            await(15_000, "delete prompt") { ui.isVisible() }
            ui.enterPin(pin)
            await(30_000, "delete complete") { result.get() != null && !a.nativeVault.isBusy }
            checkNotNull(result.get()).getOrThrow()
            await(20_000, "empty inventory") { a.inspectNativeInventory().state == VaultInventoryState.EMPTY }
            // Empty-store setup retains its shared root envelope/key container (same contract
            // as actual-keystore-last-removal); the selected vault record itself is gone.
            val rootContainerRetained = a.actualSystemKeys.contains()
            val configuredAfter = AndroidVaultBiometrics.configuredForSettings(context, walletId)
            check(!configuredAfter) { "Biometric enrollment remained after removal" }
            walletId.fill(0)
            val logDir = context.noBackupFilesDir.toPath().resolve("security-log")
            check(!Files.exists(logDir) || Files.list(logDir).use { !it.findAny().isPresent }) {
                "Security log remained after removal"
            }
            finishActivity(a)
            val fresh = launch()
            check(fresh.lastInventoryState == VaultInventoryState.EMPTY) { "Restart was not clean" }
            finishActivity(fresh)
            JSONObject().put("withBiometrics", withBiometrics)
                .put("biometricConfiguredBefore", configuredBefore)
                .put("biometricRemoved", true)
                .put("inventoryEmpty", true)
                .put("rootContainerRetained", rootContainerRetained)
                .put("securityLogRemoved", true).put("restartClean", true)
        }
    }

    private fun deleteWithoutLog(location: java.io.File) {
        record("review-07-delete-log-unavailable") {
            val logPath = context.noBackupFilesDir.toPath().resolve("security-log")
            if (Files.exists(logPath)) {
                Files.walk(logPath).use { paths ->
                    paths.sorted(Comparator.reverseOrder<java.nio.file.Path>())
                        .forEach { Files.deleteIfExists(it) }
                }
            }
            Files.write(logPath, byteArrayOf(1, 2, 3))
            try {
                // Setup may run with the log area unavailable; the delete gate must refuse.
                var a = launch()
                if (a.lastInventoryState == VaultInventoryState.EMPTY) {
                    setupRestore(a)
                    awaitHome()
                    finishActivity(a)
                    check(WalletNative.lock())
                    a = launch()
                }
                unlockOn(a)
                val rootBefore = Files.readAllBytes(a.testRoot.resolve("multi-wallet/root.bin"))
                val walletBefore = Files.readAllBytes(a.testRoot.resolve("multi-wallet/wallets.bin"))
                val result = AtomicReference<Result<Unit>?>()
                actor.runOnMainSync { a.presentActualSystemRemoval { result.set(it) } }
                await(15_000, "delete refusal prompt") { ui.isVisible() }
                ui.enterPin(pin)
                await(30_000, "delete refusal settled") { result.get() != null && !a.nativeVault.isBusy }
                check(result.get()!!.isFailure) { "Removal unexpectedly succeeded with unavailable log" }
                val rootAfter = Files.readAllBytes(a.testRoot.resolve("multi-wallet/root.bin"))
                val walletAfter = Files.readAllBytes(a.testRoot.resolve("multi-wallet/wallets.bin"))
                try {
                    check(rootBefore.contentEquals(rootAfter)) { "Root changed on refused removal" }
                    check(walletBefore.contentEquals(walletAfter)) { "Wallet changed on refused removal" }
                } finally {
                    rootBefore.fill(0); rootAfter.fill(0); walletBefore.fill(0); walletAfter.fill(0)
                }
                check(a.actualSystemKeys.contains()) { "Keystore key removed on refused deletion" }
                check(a.inspectNativeInventory().state != VaultInventoryState.EMPTY)
                finishActivity(a)
                JSONObject().put("inventoryKept", true).put("documentUnchanged", true)
                    .put("keystoreKeyKept", true)
                    .put("failureCode", (result.get()!!.exceptionOrNull() as? VaultFailure)?.code?.name ?: "none")
            } finally {
                Files.deleteIfExists(logPath)
            }
        }
    }

    private fun lifecycleCancel(location: java.io.File) {
        record("review-08-background-after-pin") {
            val a = openLockedWallet()
            await(15_000, "background unlock prompt") { ui.isVisible() && ui.isPin() }
            piDigits(wrongPin = false) { }
            await(5_000, "PIN submitted before background") {
                credentialFlowActive(a) || ui.isWaitingVisible() || !ui.isPin()
            }
            // Immediately leave after the last digit is sent, before Home settles.
            actor.uiAutomation.performGlobalAction(
                android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_HOME,
            )
            await(15_000, "background stop") {
                !a.hasWindowFocus() &&
                    !a.lifecycle.currentState.isAtLeast(androidx.lifecycle.Lifecycle.State.STARTED)
            }
            await(15_000, "background credential retired") { !credentialFlowActive(a) }
            SystemClock.sleep(200)
            context.startActivity(
                Intent(context, E2EMainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
                    .putExtra("vaultActualSystemStoreMode", true)
                    .putExtra("vaultActualSystemSetupAdmission", true)
                    .putExtra("vaultBiometricLifecycleAllowUnverifiedKeystore", true)
                    .putExtra("vaultE2ERootNamespace", namespace),
            )
            await(20_000, "foreground return") { a.hasWindowFocus() }
            // Next unlock must work in the same process without a storage error.
            await(15_000, "next unlock prompt, retry or home") {
                ui.isVisible() || node("vault.home.unlock") != null || homeVisible() ||
                    node("vault.settings.recheck") != null
            }
            var retryEntryShown = false
            if (node("vault.settings.recheck") != null) {
                retryEntryShown = true
                clickId("vault.settings.recheck")
                await(20_000, "retried unlock prompt or home") {
                    (ui.isVisible() && ui.isPin()) || homeVisible()
                }
            }
            if (!ui.isVisible()) {
                val homeUnlock = node("vault.home.unlock")
                if (homeUnlock != null) {
                    check(homeUnlock.isEnabled && homeUnlock.isClickable)
                    check(homeUnlock.performAction(AccessibilityNodeInfo.ACTION_CLICK))
                    actor.waitForIdleSync()
                }
                await(15_000, "next unlock prompt") { ui.isVisible() && ui.isPin() }
            }
            ui.enterPin(pin)
            awaitHome()
            check(!a.nativeVault.isBusy)
            finishActivity(a)
            JSONObject().put("backgroundAfterPinRetiredFlow", true)
                .put("retryEntryShown", retryEntryShown)
                .put("nextUnlockWorks", true)
        }
    }

    private fun destroyAfterPin(location: java.io.File) {
        record("review-09-destroy-during-pin-or-ack") {
            var pinCheckAction = 0
            var ackOutcome = "prompt"
            val a = openLockedWallet()
            await(15_000, "destroy PIN-check prompt") { ui.isVisible() && ui.isPin() }
            piDigits(wrongPin = false) { }
            await(10_000, "Rust PIN-check action before destroy") {
                val action = activeCredentialAction()
                if (action == CredentialAction.ROOT_READ || action == CredentialAction.PROBE) {
                    pinCheckAction = action
                    true
                } else false
            }
            val firstFlow = checkNotNull(currentCredentialOperation(a)) { "PIN-check flow was not active" }
            destroyCapturedActivity(a, firstFlow, "PIN-check")
            val (next, firstElapsed) = openAfterDestroy("post-destroy")
            finishActivity(next)
            check(WalletNative.lock())
            // Second destroy: same process, while Rust owns the STEP/ACK action.
            val b = launch()
            await(20_000, "ACK destroy prompt") { ui.isVisible() && ui.isPin() }
            piDigits(wrongPin = false) { }
            await(10_000, "Rust STEP/ACK action before destroy") {
                activeCredentialAction() == CredentialAction.STEP
            }
            val secondFlow = checkNotNull(currentCredentialOperation(b)) { "STEP/ACK flow was not active" }
            destroyCapturedActivity(b, secondFlow, "STEP/ACK")
            val afterAck = launch()
            await(20_000, "post-ACK-destroy prompt or home") {
                (ui.isVisible() && ui.isPin()) || homeVisible()
            }
            if (homeVisible() && !ui.isVisible()) {
                ackOutcome = "completed-home"
                awaitHome()
                finishActivity(afterAck)
                check(WalletNative.lock())
                val fresh = launch()
                await(20_000, "post-ACK-destroy fresh unlock prompt") { ui.isVisible() && ui.isPin() }
                val elapsed = ui.enterPinMeasured(pin, 30_000) { homeVisible() }
                awaitHome()
                finishActivity(fresh)
                JSONObject().put("sameProcessNewActivityUnlocked", true)
                    .put("destroyedDuringPinCheck", true).put("destroyedDuringAck", true)
                    .put("pinCheckAction", pinCheckAction)
                    .put("ackOutcome", ackOutcome)
                    .put("postDestroyUnlockMs", firstElapsed)
                    .put("postAckDestroyUnlockMs", elapsed)
            } else {
                val elapsed = ui.enterPinMeasured(pin, 30_000) { homeVisible() }
                awaitHome()
                finishActivity(afterAck)
                JSONObject().put("sameProcessNewActivityUnlocked", true)
                    .put("destroyedDuringPinCheck", true).put("destroyedDuringAck", true)
                    .put("pinCheckAction", pinCheckAction)
                    .put("ackOutcome", ackOutcome)
                    .put("postDestroyUnlockMs", firstElapsed)
                    .put("postAckDestroyUnlockMs", elapsed)
            }
        }
    }

    private fun destroyCapturedActivity(a: E2EMainActivity, flow: NativeCredentialOperation, label: String) {
        actor.runOnMainSync {
            runCatching { a.componentOwner?.close() }
            a.componentOwner = null
            a.finish()
        }
        await(20_000, "destroyed $label activity") { a.isDestroyed }
        await(20_000, "destroyed $label credential flow retired") {
            var active = true
            actor.runOnMainSync { active = flow.hasPrivateWork }
            !active
        }
        await(20_000, "destroyed $label scope released") {
            AndroidVaultStorageGate.process.currentOwner == null
        }
        check(!AndroidVaultStorageGate.process.hasCleanupFault) {
            "Destroy during $label latched a process cleanup fault"
        }
    }

    private fun openAfterDestroy(label: String): Pair<E2EMainActivity, Long> {
        val a = launch()
        await(20_000, "$label unlock prompt or home") {
            (ui.isVisible() && ui.isPin()) || homeVisible()
        }
        if (ui.isVisible() && ui.isPin()) {
            val elapsed = ui.enterPinMeasured(pin, 30_000) { homeVisible() }
            awaitHome()
            return a to elapsed
        }
        awaitHome()
        finishActivity(a)
        check(WalletNative.lock())
        val fresh = launch()
        await(20_000, "$label fresh unlock prompt") { ui.isVisible() && ui.isPin() }
        val elapsed = ui.enterPinMeasured(pin, 30_000) { homeVisible() }
        awaitHome()
        return fresh to elapsed
    }

    private fun currentCredentialOperation(a: E2EMainActivity?): NativeCredentialOperation? {
        var operation: NativeCredentialOperation? = null
        actor.runOnMainSync { operation = credentialOperationOf(a) }
        return operation
    }

    private fun credentialOperationOf(a: E2EMainActivity?): NativeCredentialOperation? {
        val target = a ?: return null
        val registry = runCatching {
            MainActivity::class.java.getDeclaredField("credentialOperations")
                .apply { isAccessible = true }.get(target)
        }.getOrNull() ?: return null
        return runCatching {
            registry.javaClass.getDeclaredField("native").apply { isAccessible = true }.get(registry)
        }.getOrNull() as? NativeCredentialOperation
    }

    private fun credentialFlowActive(a: E2EMainActivity): Boolean {
        var active = false
        actor.runOnMainSync { active = credentialOperationOf(a)?.hasPrivateWork == true }
        return active
    }

    private fun activeCredentialAction(): Int? {
        var action: Int? = null
        actor.runOnMainSync {
            val native = credentialOperationOf(activity) ?: return@runOnMainSync
            action = runCatching { RustCredentialNative.snapshot(native.ticket).action }.getOrNull()
        }
        return action
    }

    private fun settingsAfter(location: java.io.File) {
        record("review-10-passcode-change-after-flow") {
            val a = openUnlockedHome()
            clickId("vault.settings.entry")
            await(15_000, "settings entry") { node("vault.screen.settings") != null }
            clickId("vault.settings.unlock_method", scroll = true)
            await(15_000, "unlock method settings") { node("vault.settings.change_passcode") != null }
            clickId("vault.settings.change_passcode", scroll = true)
            await(15_000, "current PIN prompt") { ui.isVisible() && ui.hasLabel("Enter your current PIN") }
            ui.enterPin(pin)
            await(15_000, "new PIN prompt") { ui.isVisible() && ui.hasLabel("Set a PIN") }
            val replacement = intArrayOf(5, 4, 3, 2, 1, 0)
            ui.enterPin(replacement)
            await(15_000, "confirm new PIN prompt") { ui.isVisible() && ui.hasLabel("Confirm PIN") }
            ui.enterPin(replacement)
            await(30_000, "passcode change completed") {
                node("vault.credential.pin.key.1") == null && !a.nativeVault.isBusy
            }
            finishActivity(a)
            check(WalletNative.lock())
            // The new PIN opens the vault.
            val b = openLockedWallet()
            await(15_000, "changed PIN prompt") { ui.isVisible() && ui.isPin() }
            ui.enterPin(replacement)
            await(30_000, "new PIN opens vault") { homeVisible() }
            awaitHome()
            replacement.fill(0)
            finishActivity(b)
            JSONObject().put("passcodeChangeCompleted", true).put("newPinOpens", true)
        }
    }

    private fun piDigits(wrongPin: Boolean, after: () -> Unit) {
        val digits = if (wrongPin) this.wrongPin else pin
        check(ui.isPin()) { "PIN keypad not visible" }
        digits.forEach { digit ->
            val id = "vault.credential.pin.key.$digit"
            var target: AccessibilityNodeInfo? = null
            await(5_000, "PIN digit $digit") {
                target = clickableTarget(id)
                target != null
            }
            check(checkNotNull(target).performAction(AccessibilityNodeInfo.ACTION_CLICK))
        }
        after()
    }

    private fun clickableTarget(id: String): AccessibilityNodeInfo? {
        var target = node(id)
        while (target != null) {
            if (target.isVisibleToUser && target.isEnabled && target.isClickable) return target
            if (!target.isVisibleToUser)
                target.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SHOW_ON_SCREEN.id)
            target = target.parent
        }
        return null
    }

    private fun openLockedWallet(): E2EMainActivity = openLockedStore()

    private fun openWallet(withBiometrics: Boolean = false): E2EMainActivity {
        setStep("open-wallet-launch")
        var a = launch()
        setStep("open-wallet-state-${a.lastInventoryState}")
        if (a.lastInventoryState == VaultInventoryState.EMPTY) {
            setupRestore(a, biometrics = withBiometrics)
            setStep("open-wallet-setup-home")
            awaitHome()
            setStep("open-wallet-setup-finish")
            finishActivity(a)
            check(WalletNative.lock())
            a = launch()
        } else if (a.lastInventoryState != VaultInventoryState.LOCKED) {
            finishActivity(a)
            check(WalletNative.lock())
            a = launch()
        }
        return a
    }

    private fun openLockedStore(): E2EMainActivity {
        setStep("open-locked-launch")
        var a = launch()
        setStep("open-locked-state-${a.lastInventoryState}")
        if (a.lastInventoryState == VaultInventoryState.EMPTY) {
            setupRestore(a)
            setStep("open-locked-setup-home")
            awaitHome()
            setStep("open-locked-setup-finish")
            finishActivity(a)
            check(WalletNative.lock())
            a = launch()
        } else if (a.lastInventoryState != VaultInventoryState.LOCKED) {
            finishActivity(a)
            check(WalletNative.lock())
            a = launch()
        }
        return a
    }

    private fun openUnlockedHome(): E2EMainActivity {
        val a = openWallet()
        unlockOn(a)
        return a
    }

    private fun unlockOn(a: E2EMainActivity) {
        await(15_000, "unlock prompt") { ui.isVisible() && ui.isPin() }
        ui.enterPin(pin)
        awaitHome()
        check(!a.nativeVault.isBusy)
    }

    private fun launch(): E2EMainActivity {
        val a = actor.startActivitySync(
            Intent(context, E2EMainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra("vaultActualSystemStoreMode", true)
                .putExtra("vaultActualSystemSetupAdmission", true)
                .putExtra("vaultBiometricLifecycleAllowUnverifiedKeystore", true)
                .putExtra("vaultE2ERootNamespace", namespace),
        ) as E2EMainActivity
        activity = a
        actor.waitForIdleSync()
        await(30_000, "activity inventory") { a.lastInventoryState != null }
        await(15_000, "activity focus") { a.hasWindowFocus() }
        return a
    }

    private fun finishActivity(a: E2EMainActivity) {
        runCatching {
            actor.runOnMainSync {
                runCatching { a.componentOwner?.close() }
                a.componentOwner = null
                a.finish()
            }
            actor.waitForIdleSync()
        }
        await(15_000, "activity destroyed") { a.isDestroyed }
        if (activity === a) activity = null
    }

    private fun setupRestore(
        a: E2EMainActivity,
        rewind: Boolean = false,
        biometrics: Boolean = false,
    ) {
        setStep("setup-await-empty-welcome")
        await(20_000, "empty welcome before setup") {
            a.lastInventoryState == VaultInventoryState.EMPTY &&
                (node("vault.setup.create") != null || node("vault.setup.how_continue") != null)
        }
        actor.waitForIdleSync()
        setStep("setup-begin-restore")
        actor.runOnMainSync { a.beginRestore() }
        actor.waitForIdleSync()
        await(5_000, "begin restore admission") { a.recoveryResult?.exceptionOrNull()?.let { false } ?: true }
        a.recoveryResult?.exceptionOrNull()?.let { throw it }
        val lock = SetupLockUi(actor)
        setStep("setup-lock")
        await(20_000, "setup lock or credential") { lock.isVisible() || ui.isVisible() }
        if (lock.isVisible()) {
            if (biometrics) {
                val switch = node("vault.setup.lock.biometrics.switch")
                check(switch != null && switch.isEnabled) {
                    "Setup biometrics switch is unavailable on this emulator"
                }
            }
            lock.select(biometrics = biometrics)
        }
        if (rewind) {
            setStep("setup-rewind-set")
            ui.awaitPrompt("Set a PIN")
            ui.enterPin(pin)
            ui.awaitPrompt("Confirm PIN")
            ui.back()
            ui.awaitPrompt("Set a PIN")
        }
        setStep("setup-set-confirm")
        ui.awaitPrompt("Set a PIN")
        ui.enterPin(pin)
        ui.awaitPrompt("Confirm PIN")
        ui.enterPin(pin)
        setStep("setup-restore-words")
        val input = RecoveryInputUi(actor, a)
        input.awaitVisible()
        repeat(24) { position -> input.enterWord(if (position == 23) "art" else "abandon") }
        input.continueRestore()
        setStep("setup-restore-result")
        await(60_000, "setup restore result") {
            a.recoveryResult != null && !a.nativeVault.isBusy && recoveryOwner(a) == null
        }
        checkNotNull(a.recoveryResult).getOrThrow()
    }

    private fun recoveryOwner(a: E2EMainActivity): SetupFlowRelay? =
        MainActivity::class.java.getDeclaredField("setupFlow")
            .apply { isAccessible = true }.get(a) as? SetupFlowRelay

    private fun homeVisible(): Boolean =
        !ui.isVisible() && (
            node("vault.screen.home") != null ||
                node("vault.action.scan_request") != null ||
                node("vault.settings.entry") != null ||
                node("vault.home.dismiss_introduction") != null ||
                node("vault.home.connection_warning") != null
            )

    private fun awaitHome() {
        await(20_000, "home") { homeVisible() }
        if (node("vault.action.scan_request") == null && node("vault.home.connection_warning") != null) {
            clickId("vault.home.connection_warning")
            await(10_000, "connection warning") { node("vault.home.ignore_connection_warning") != null }
        }
        if (node("vault.home.ignore_connection_warning") != null)
            clickId("vault.home.ignore_connection_warning")
        if (node("vault.home.dismiss_introduction") != null)
            clickId("vault.home.dismiss_introduction")
        await(15_000, "home settled") {
            node("vault.action.scan_request") != null || node("vault.settings.entry") != null ||
                node("vault.home.dismiss_introduction") != null
        }
    }

    private fun allowCameraPermissionIfPrompted() {
        val permission = android.Manifest.permission.CAMERA
        val deadline = SystemClock.elapsedRealtime() + 15_000
        while (SystemClock.elapsedRealtime() < deadline) {
            val root = actor.uiAutomation.rootInActiveWindow
            val owner = root?.packageName?.toString()
            if (context.checkSelfPermission(permission) ==
                android.content.pm.PackageManager.PERMISSION_GRANTED &&
                owner == context.packageName) return
            if (owner?.contains("permissioncontroller") == true && root != null) {
                fun find(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
                    if (node.isVisibleToUser && node.isEnabled &&
                        node.text?.toString() in setOf("While using the app", "Only this time")) return node
                    repeat(node.childCount) { index ->
                        node.getChild(index)?.let { child -> find(child)?.let { return it } }
                    }
                    return null
                }
                val choice = find(root)
                if (choice != null) {
                    var action: AccessibilityNodeInfo? = choice
                    while (action != null && !action.isClickable) action = action.parent
                    if (action != null && action.performAction(AccessibilityNodeInfo.ACTION_CLICK)) {
                        await(5_000, "camera permission result") {
                            context.checkSelfPermission(permission) ==
                                android.content.pm.PackageManager.PERMISSION_GRANTED &&
                                actor.uiAutomation.rootInActiveWindow?.packageName?.toString() == context.packageName
                        }
                        return
                    }
                }
            }
            SystemClock.sleep(50)
        }
        error("Camera permission dialog did not settle; visible=${visibleSummary()}")
    }

    private fun clickId(id: String, scroll: Boolean = false) {
        var target: AccessibilityNodeInfo? = null
        val deadline = SystemClock.elapsedRealtime() + 15_000
        while (SystemClock.elapsedRealtime() < deadline) {
            target = clickableTarget(id)
            if (target != null) break
            if (scroll) scrollForward()
            SystemClock.sleep(25)
        }
        checkNotNull(target) { "Flutter control unavailable: $id" }
        check(target!!.performAction(AccessibilityNodeInfo.ACTION_CLICK)) { "Flutter click refused: $id" }
        actor.waitForIdleSync()
    }

    private fun scrollForward(): Boolean {
        val root = actor.uiAutomation.rootInActiveWindow ?: return false
        if (root.packageName?.toString() != context.packageName) return false
        fun visit(node: AccessibilityNodeInfo): Boolean {
            if (node.isScrollable &&
                node.performAction(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD)) return true
            repeat(node.childCount) { index ->
                node.getChild(index)?.let { if (visit(it)) return true }
            }
            return false
        }
        return visit(root)
    }

    private fun node(id: String): AccessibilityNodeInfo? {
        val root = actor.uiAutomation.rootInActiveWindow ?: return null
        if (root.packageName?.toString() != context.packageName) return null
        fun visit(value: AccessibilityNodeInfo): AccessibilityNodeInfo? {
            if (value.isVisibleToUser && value.viewIdResourceName == id) return value
            repeat(value.childCount) { index ->
                value.getChild(index)?.let { visit(it)?.let { found -> return found } }
            }
            return null
        }
        return visit(root)
    }

    private fun await(timeoutMs: Long, what: String, predicate: () -> Boolean) {
        val deadline = SystemClock.elapsedRealtime() + timeoutMs
        while (SystemClock.elapsedRealtime() < deadline) {
            if (predicate()) return
            SystemClock.sleep(25)
        }
        error("Timed out waiting for $what; visible=${visibleSummary()}")
    }

    private fun visibleSummary(): String {
        val root = actor.uiAutomation.rootInActiveWindow ?: return "no-window"
        val values = mutableListOf<String>()
        fun visit(node: AccessibilityNodeInfo) {
            if (values.size >= 32) return
            if (node.isVisibleToUser) {
                val id = node.viewIdResourceName?.takeIf { it.isNotEmpty() }
                val text = (node.text ?: node.contentDescription)?.toString()
                    ?.replace('\n', '|')?.take(80)?.takeIf { it.isNotEmpty() }
                if (text != null) values += "t:$text"
                else if (id != null) values += "i:$id"
            }
            repeat(node.childCount) { index -> node.getChild(index)?.let(::visit) }
        }
        visit(root)
        return "${root.packageName}:${values.joinToString(",")}"
    }
}
