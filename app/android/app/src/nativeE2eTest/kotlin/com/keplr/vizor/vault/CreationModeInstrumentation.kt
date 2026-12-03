package com.keplr.vizor.vault

import android.app.Activity
import android.app.Instrumentation
import android.content.Intent
import android.graphics.Bitmap
import android.os.Bundle
import android.os.SystemClock
import android.util.Base64
import android.view.InputDevice
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.Button
import android.widget.EditText
import android.widget.ScrollView
import android.widget.TextView
import java.io.ByteArrayOutputStream
import java.nio.file.Files
import org.json.JSONArray
import org.json.JSONObject

/**
 * Successful app-level creation acceptance using only the excluded e2e source set.
 *
 * Creation uses an unfunded native-generated draft and a native-only word relay;
 * its words never enter instrumentation results, screenshots or logs. Restore uses
 * the public BIP39 vector. Both exercise real Rust confirmation and the current
 * multi-wallet document with an excluded synthetic root-key adapter.
 */
class CreationModeInstrumentation : Instrumentation() {
    private lateinit var phase: String
    private var stage = "startup"
    private var activity: E2EMainActivity? = null
    private var backupChallengePositions = emptyList<Int>()
    private var accountQrFrameCount = 0
    private var setupCaptureTheme: AppAppearance.Theme? = null
    private var activeWalletName: String? = null

    override fun onCreate(arguments: Bundle?) {
        super.onCreate(arguments)
        phase = arguments?.getString("phase") ?: error("Missing creation-mode phase")
        check(phase in setOf("create", "relaunch", "restore"))
        setupCaptureTheme = arguments?.getString("setupCaptureAppearance")?.let { appearance ->
            check(phase != "relaunch" && appearance in setOf("light", "dark"))
            checkNotNull(AppAppearance.Theme.parse(appearance))
        }
        start()
    }

    override fun onStart() {
        val result = Bundle()
        try {
            check(targetContext.packageName == "com.keplr.vizor.vault.e2e")
            setupCaptureTheme?.let { AppAppearance.write(targetContext, it) }
            // Attach the accessibility service before the first Flutter frame.
            uiAutomation.serviceInfo = uiAutomation.serviceInfo.apply {
                flags = flags or android.accessibilityservice.AccessibilityServiceInfo.FLAG_REPORT_VIEW_IDS
            }
            val owned = startActivitySync(
                Intent(targetContext, E2EMainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra("vaultCreationMode", true)
                    .putExtra("vaultMultiWalletStoreMode", true),
            ) as E2EMainActivity
            activity = owned
            waitForIdleSync()
            await {
                owned.hasWindowFocus() ||
                    (phase == "relaunch" && owned.testAuth.overlay?.isShown == true)
            }

            when (phase) {
                "create" -> runCreate(owned)
                "relaunch" -> runRelaunch(owned)
                "restore" -> runRestore(owned)
            }

            val root = owned.testRoot
            val paths = listOf(
                root.resolve("multi-wallet/wallets.bin"),
                root.resolve("multi-wallet/root.bin"),
                root.resolve("key-marker"),
            )
            val expectedOccupied = phase != "relaunch"
            check(paths.all { Files.isRegularFile(it, java.nio.file.LinkOption.NOFOLLOW_LINKS) })
            mainNow { check(owned.inspectNativeInventory().state ==
                if (expectedOccupied) VaultInventoryState.LOCKED else VaultInventoryState.EMPTY) }
            check(owned.creationModeLaunches.get() == 1)
            check(owned.nativeProductionCreates.get() == if (phase == "create") 1 else 0)
            check(owned.nativePublicDraftRestores.get() == if (phase == "restore") 1 else 0)
            check(owned.creationModeStoreCommits.get() == if (phase == "relaunch") 0 else 1)

            result.putString(
                "creationModeEvidence",
                JSONObject()
                    .put("schema", "vault.android-creation-mode.phase.v2")
                    .put("phase", phase)
                    .put("syntheticOnly", true)
                    .put("pid", android.os.Process.myPid())
                    .put("qrFrames", accountQrFrameCount)
                    .put("finalInventory", if (expectedOccupied) "locked" else "empty")
                    .put("filesPresent", true)
                    .put("creationModeLaunch", owned.creationModeLaunches.get())
                    .put("nativePublicDraftRestore", owned.nativePublicDraftRestores.get())
                    .put("nativeProductionCreate", owned.nativeProductionCreates.get())
                    .put("storeCommit", owned.creationModeStoreCommits.get())
                    .put("rotatedAddressOwnership", phase == "restore")
                    .put("backupChallengePositions", JSONArray(backupChallengePositions))
                    .toString(),
            )
            finish(Activity.RESULT_OK, result)
        } catch (error: Throwable) {
            val location = error.stackTrace.firstOrNull { it.className.startsWith("com.keplr.vizor.vault") }
            result.putString("creationFailureTrace", error.stackTrace.take(6).joinToString(";") {
                "${it.className.substringAfterLast('.')}.${it.methodName}:${it.lineNumber}"
            })
            if (phase == "restore") {
                val visible = mutableListOf<String>()
                fun observe(node: AccessibilityNodeInfo) {
                    if (node.packageName?.toString() == targetContext.packageName && node.isVisibleToUser) {
                        visible += "${node.viewIdResourceName}: ${node.text ?: node.contentDescription ?: ""}"
                    }
                    repeat(node.childCount) { node.getChild(it)?.let(::observe) }
                }
                uiAutomation.rootInActiveWindow?.let(::observe)
                result.putString("restoreFailurePublicUI", visible.joinToString("\n").take(6000))
                activity?.let { owned ->
                    result.putString("restoreFailureNativeState", mainValue {
                        JSONObject().put("inventory", owned.inspectNativeInventory().state.name)
                            .put("viewingStatus", NativeBridge.viewingStatus())
                            .put("nativeBusy", owned.nativeVault.isBusy)
                            .put("nativeCleanupFault", owned.nativeVault.hasCleanupFault).toString()
                    })
                    mainNow { owned.window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
                    try {
                        Thread.sleep(250)
                        uiAutomation.takeScreenshot()?.let { bitmap ->
                            try { owned.filesDir.resolve("creation-restore-failure.png").outputStream().use {
                                check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it))
                            } } finally { bitmap.recycle() }
                        }
                    } finally { mainNow { owned.window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) } }
                }
            }
            result.putString(
                "stream",
                "Android creation-mode acceptance failed: ${error.javaClass.simpleName} during $stage at ${location?.methodName}:${location?.lineNumber}\n",
            )
            finish(Activity.RESULT_CANCELED, result)
        }
    }

    private fun runCreate(owned: E2EMainActivity) {
        stage = "create preparation"
        clickFlutter(FlutterControlId.SETUP_CREATE)
        completePreparation(owned, FlutterControlId.SETUP_CREATE)
        clickFlutter(FlutterControlId.SETUP_CREATE)
        awaitOverlay(owned)
        enterPIN(owned, setup = true)

        stage = "unfunded generated word grid"
        awaitNativeText(owned, R.id.vault_native_recovery_title, "Your Secret Passphrase")
        assertNativeFocusTarget(owned, R.id.vault_native_recovery_title, "Your Secret Passphrase")
        mainValue {
            check(descendants(owned.window.decorView).none { it is NativeSecretWordCell })
        }
        assertNativeProgress(owned, "Step 3 of 3: Back up", 0.08f)
        captureSetupSurface(owned, "create-words-hidden")
        click(owned, R.id.vault_native_recovery_show_words)
        mainValue {
            val cells = descendants(owned.window.decorView).filterIsInstance<NativeSecretWordCell>().toList()
            assertNativeWordGridLabels(cells)
            cells.forEach { cell -> check(cell.createAccessibilityNodeInfo().text == null) }
        }
        click(owned, R.id.vault_native_recovery_primary)
        backupChallengePositions = answerChallenge(owned)
        commit(owned)
        captureAccountQr(owned)
    }

    private fun runRelaunch(owned: E2EMainActivity) {
        stage = "relaunch cold entry"
        await { descendants(owned.window.decorView).any { it is WalletCredentialChoiceOverlay && it.isShown } }
        check(NativeBridge.viewingStatus() != 0)
        enterPIN(owned)
        stage = "relaunch locked home"
        awaitLockedHome(owned)
        check(NativeBridge.viewingStatus() == 0)
        captureAccountQr(owned)
        clickFlutter(FlutterControlId.SETTINGS_ENTRY)
        clickFlutter(FlutterControlId.RETIREMENT_ENTRY)
        clickFlutter(FlutterControlId.RETIREMENT_APPROVE)
        enterPIN(owned)
        awaitFlutter("Vault removed")
    }

    private fun runRestore(owned: E2EMainActivity) {
        stage = "restore preparation"
        awaitFlutter("Restore from secret passphrase")
        check(flutterTextNode("Zcash testnet") == null)
        captureSetupSurface(owned, "restore-welcome")
        clickFlutter(FlutterControlId.SETUP_RESTORE)
        completePreparation(owned, FlutterControlId.SETUP_RESTORE)
        clickFlutter(FlutterControlId.SETUP_RESTORE)
        awaitOverlay(owned)
        enterPIN(owned, setup = true)
        awaitNativeText(owned, R.id.vault_native_recovery_title, "Enter your secret passphrase")
        assertNativeProgress(owned, "Step 3 of 3: Back up", 0.08f)
        captureSetupSurface(owned, "restore-entry")
        if (setupCaptureTheme != null) {
            repeat(24) { enterWord(owned, "abandon") }
            click(owned, R.id.vault_native_recovery_primary)
            awaitRestoreStatus(owned, "These words don't form a valid secret passphrase.")
            captureSetupSurface(owned, "restore-checksum-error")
            mainNow {
                val action = currentNativeOverlay(owned).findViewById<Button>(R.id.vault_native_recovery_primary)
                check(action.text.toString() == "Start over")
            }
            click(owned, R.id.vault_native_recovery_primary)
            assertNativeProgress(owned, "Step 3 of 3: Back up", 0.08f)
            mainNow {
                val overlay = currentNativeOverlay(owned)
                val progress = overlay.findViewById<NativeSetupProgress>(R.id.vault_native_setup_progress)
                check(progress.stateDescription == "0 of 24 words entered · Word 1")
                check(overlay.findViewById<EditText>(R.id.vault_native_recovery_word_input).text.isEmpty())
                check(!overlay.findViewById<Button>(R.id.vault_native_recovery_primary).isEnabled)
            }
        }
        repeat(23) { enterWord(owned, "abandon") }
        enterWord(owned, "art")
        awaitRestoreStatus(owned, "All 24 words entered.")
        assertNativeProgress(owned, "Step 3 of 3: Back up", 1f)
        captureSetupSurface(owned, "restore-all-entered")
        click(owned, R.id.vault_native_recovery_primary)
        openCompletedVault(owned)
        awaitLockedHome(owned, captureSetupHome = true)
        mainNow {
            check(owned.lastInventoryState == VaultInventoryState.LOCKED)
            check(!owned.nativeVault.isBusy)
        }
        captureAccountQr(owned)
        verifyRotatedAddressOwnership(owned)
    }

    private fun awaitRestoreStatus(owned: E2EMainActivity, label: String) {
        await {
            currentNativeOverlayOrNull(owned)?.let { overlay ->
                descendants(overlay).filterIsInstance<TextView>().any { it.isShown && it.text.toString() == label } &&
                    descendants(overlay).none { it is EditText } &&
                    overlay.rootWindowInsets?.isVisible(android.view.WindowInsets.Type.ime()) != true
            } == true
        }
    }

    private fun assertNativeProgress(owned: E2EMainActivity, label: String, fraction: Float) {
        await {
            val progress = owned.findViewById<NativeSetupProgress>(R.id.vault_native_setup_progress)
            progress?.contentDescription == label && progress.fraction == fraction
        }
    }

    // Capture public restore words and non-secret creation screens only.
    private fun captureSetupSurface(owned: E2EMainActivity, name: String) {
        if (setupCaptureTheme == null) return
        val secure = android.view.WindowManager.LayoutParams.FLAG_SECURE
        mainNow { owned.window.clearFlags(secure) }
        try {
            waitForIdleSync()
            Thread.sleep(250)
            val bitmap = checkNotNull(uiAutomation.takeScreenshot())
            try {
                owned.filesDir.resolve("setup-progress-$name.png").outputStream().use { output ->
                    check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, output))
                }
            } finally {
                bitmap.recycle()
            }
        } finally {
            mainNow { owned.window.addFlags(secure) }
        }
    }

    private fun completePreparation(owned: E2EMainActivity, resultAction: FlutterControlId) {
        awaitFlutterFromTop("Two phones, one wallet")
        clickFlutter(FlutterControlId.SETUP_HOW_CONTINUE)
        awaitFlutterFromTop("Prepare this phone")
        captureSetupSurface(owned, "$phase-prepare")
        for (check in listOf(FlutterControlId.SETUP_CONFIRM_AIRPLANE,
            FlutterControlId.SETUP_CONFIRM_UPDATE, FlutterControlId.SETUP_CONFIRM_PAPER)) {
            clickFlutter(check)
        }
        clickFlutter(FlutterControlId.SETUP_CHECK_PROTECTION)
        awaitFlutterFromTop("Vizor Vault checks")
        await { flutterNode(resultAction, action = true) != null }
        captureSetupSurface(owned, "$phase-readiness")
    }

    private fun openCompletedVault(owned: E2EMainActivity) {
        stage = "$phase vault ready"
        await { flutterScreenNode(FlutterScreenId.HOME) != null }
        check(flutterScreenNode(FlutterScreenId.ACCOUNT_EXPORT) == null)
        mainNow { check(owned.lastInventoryState == VaultInventoryState.LOCKED) }
    }

    private fun answerChallenge(owned: E2EMainActivity): List<Int> {
        stage = "$phase native challenge"
        val positions = mutableListOf<Int>()
        for (expected in 1..24) {
            await { descendants(owned.window.decorView).any {
                it is Button && it.isShown && it.isEnabled && it.tag == "backup-option-1"
            } }
            val position = mainValue { owned.answerGeneratedQuiz() }
            check(position == expected)
            positions += position
            waitForIdleSync()
        }
        awaitNativeText(owned, R.id.vault_native_recovery_title, "Backup confirmed")
        return positions.toList()
    }

    private fun commit(owned: E2EMainActivity) {
        stage = "$phase protect vault"
        assertNativeProgress(owned, "Step 3 of 3: Back up", 1f)
        captureSetupSurface(owned, "create-backup-confirmed")
        click(owned, R.id.vault_native_recovery_primary)
        mainNow { owned.clearGeneratedWords() }
        openCompletedVault(owned)
        awaitLockedHome(owned, captureSetupHome = true)
        mainNow {
            check(owned.lastInventoryState == VaultInventoryState.LOCKED)
            check(!owned.nativeVault.isBusy)
        }
    }

    private fun captureAccountQr(owned: E2EMainActivity) {
        stage = "$phase account QR"
        clickFlutter(FlutterControlId.HOME_CONNECT_WALLET)
        awaitFlutterFromTop("Connect Vizor Wallet")
        awaitFlutter("Show account QR")
        mainNow {
            owned.pairingContextExport?.fill(0)
            owned.pairingContextExport = null
        }
        clickFlutter(FlutterControlId.ACCOUNT_EXPORT_APPROVE)
        await { owned.testAuth.overlay?.isShown == true }
        check(owned.pairingContextExport == null)
        val protectedReadsBefore = E2EVaultKeys.protectedReads.get()
        val selectedReadsBefore = owned.selectedPayloadReads.get()
        enterPIN(owned)
        check(E2EVaultKeys.protectedReads.get() == protectedReadsBefore + 1)
        check(owned.selectedPayloadReads.get() == selectedReadsBefore)
        stage = "$phase account QR presentation"
        awaitFlutterScreenText(FlutterScreenId.ACCOUNT_QR, "Scan with Vizor Wallet")
        if (phase == "restore") {
            check(WalletPresentation.read().walletStart == WalletStartChoice.None)
            captureSetupSurface(owned, "restored-account")
        }
        accountQrFrameCount = awaitAccountQrFrameCount()
        val account = checkNotNull(owned.pairingContextExport).copyOf()
        try {
            check(account.size in 1..4096)
            sendStatus(1, Bundle().apply {
                putString("creationAccountExport", Base64.encodeToString(account, Base64.NO_WRAP))
            })
        } finally { account.fill(0) }
        sendStatus(1, Bundle().apply { putInt("creationAccountQrFrameCount", accountQrFrameCount) })
        if (accountQrFrameCount > 1) {
            clickFlutter(FlutterControlId.QR_PAUSE)
            awaitFlutter("Play QR")
        } else {
            check(flutterNode(FlutterControlId.QR_PAUSE) == null)
            check(flutterNode(FlutterControlId.QR_NEXT_FRAME) == null)
        }

        mainNow { owned.window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
        try {
            repeat(accountQrFrameCount) { zeroBased ->
                val index = zeroBased + 1
                val label = "Account QR frame $index of $accountQrFrameCount. Scan with your wallet app."
                var advances = 0
                while (flutterNode(FlutterIndexedControlId.accountQrFrame(index)) == null &&
                    advances < accountQrFrameCount) {
                    val before = currentAccountQrFrame()
                    clickFlutter(FlutterControlId.QR_NEXT_FRAME)
                    awaitAccountQrFrameChange(before)
                    advances += 1
                }
                scrollFlutterToTop()
                awaitFlutter(label)
                val qrNode = checkNotNull(flutterNode(FlutterIndexedControlId.accountQrFrame(index)))
                checkNotNull(flutterTextNode(label))
                check(qrNode.isVisibleToUser)
                val bounds = android.graphics.Rect().also(qrNode::getBoundsInScreen)
                check(!bounds.isEmpty && bounds.width() == bounds.height())
                val screenshot = publicQrScreenshot(bounds, index, accountQrFrameCount)
                try {
                    check(screenshot.width in 1..4096 && screenshot.height in 1..4096)
                    val output = ByteArrayOutputStream()
                    check(screenshot.compress(Bitmap.CompressFormat.PNG, 100, output))
                    val bytes = output.toByteArray()
                    check(bytes.size in 1..8 * 1024 * 1024)
                    val parts = Base64.encodeToString(bytes, Base64.NO_WRAP).chunked(32 * 1024)
                    check(parts.size in 1..384)
                    parts.forEachIndexed { part, value ->
                        sendStatus(2, Bundle().apply {
                            putString("creation${phase.replaceFirstChar { it.uppercase() }}Qr${index}Part", "$part/${parts.size}:$value")
                        })
                    }
                } finally {
                    screenshot.recycle()
                }
            }
        } finally {
            mainNow { owned.window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
        }
        clickFlutter(FlutterControlId.ACCOUNT_EXPORT_HIDE)
        awaitLockedHome(owned)
    }

    private fun verifyRotatedAddressOwnership(owned: E2EMainActivity) {
        stage = "restore native rotated-address ownership"
        val walletName = checkNotNull(activeWalletName)
        mainNow { owned.unifiedAddressFixture = "rotated_external" }
        val authenticationBefore = owned.testAuth.snapshot().length()
        val protectedReadsBefore = E2EVaultKeys.protectedReads.get()
        clickFlutter(FlutterControlId.HOME_SHOW_MY_ADDRESS)
        clickFlutter(FlutterControlId.HOME_CHECK_RECEIVE_ADDRESS)
        awaitFlutterFromTop("This address belongs to $walletName")
        check(owned.testAuth.snapshot().length() == authenticationBefore)
        check(E2EVaultKeys.protectedReads.get() == protectedReadsBefore)
        val fixture = JSONObject(
            targetContext.assets.open("native-vault/receive-qr-decoded.json").use {
                it.readBytes().toString(Charsets.UTF_8)
            },
        ).getJSONArray("cases")
        val rotated = (0 until fixture.length()).map { fixture.getJSONObject(it) }
            .single { it.getString("name") == "rotated_external" }
        revealFlutter(fullAddressLabel(rotated.getString("address")))
        revealFlutter("Shielded")
        check(flutterTextNode("$walletName · Zcash testnet") == null)
        clickFlutter(FlutterControlId.RESPONSE_HIDE_HOME)
        awaitLockedHome(owned)
        val captures = owned.addressCaptures.snapshot()
        check(captures.length() == 1)
        val capture = captures.getJSONObject(0)
        check(capture.getString("name") == "rotated_external")
        check(capture.getString("address") == rotated.getString("address"))
        check(capture.getBoolean("stopped"))
        check(capture.getString("handle").matches(Regex("^[0-9a-f]{64}$")))
        mainNow { check(!owned.nativeVault.isBusy && !owned.nativeVault.hasCleanupFault) }
    }

    private fun awaitOverlay(owned: E2EMainActivity) =
        await { descendants(owned.window.decorView).any { it is AndroidRecoveryOverlay } }

    private fun awaitLockedHome(owned: E2EMainActivity, captureSetupHome: Boolean = false) {
        await {
            descendants(owned.window.decorView).none { it is AndroidRecoveryOverlay } &&
                !owned.nativeVault.isBusy
        }
        scrollFlutterToTop()
        await {
            flutterNode(FlutterControlId.HOME_DISMISS_INTRODUCTION, action = true) != null ||
                flutterNode(FlutterControlId.ACTION_SCAN_REQUEST, action = true) != null
        }
        if (captureSetupHome) {
            captureSetupSurface(owned, "$phase-first-home")
        }
        if (flutterNode(FlutterControlId.HOME_DISMISS_INTRODUCTION, action = true) != null) {
            check(flutterNode(FlutterControlId.ACTION_SCAN_REQUEST, action = true) == null)
            clickFlutter(FlutterControlId.HOME_DISMISS_INTRODUCTION)
        }
        await { flutterScreenNode(FlutterScreenId.HOME) != null &&
            flutterNode(FlutterControlId.ACTION_SCAN_REQUEST, action = true) != null }
        check(flutterNode(FlutterControlId.HOME_DISMISS_INTRODUCTION) == null)
        await {
            flutterNode(FlutterControlId.HOME_WALLET_NAME)?.contentDescription?.toString()
                ?.let { it !in setOf("Wallet", "Vault 1", "Account 0", "Hidden vault") } == true
        }
        activeWalletName = checkNotNull(
            flutterNode(FlutterControlId.HOME_WALLET_NAME)?.contentDescription?.toString(),
        )
        if (captureSetupHome) {
            awaitFlutter(checkNotNull(activeWalletName))
            captureSetupSurface(owned, "$phase-home")
            if (phase == "restore" && setupCaptureTheme != null) {
                check(NativeBridge.signerNetwork() == 1)
                check(flutterTextNode("Testnet") == null)
                clickFlutter(FlutterControlId.SETTINGS_ENTRY)
                await { flutterScreenNode(FlutterScreenId.SETTINGS) != null }
                check(flutterTextNode("Network") == null)
                captureSetupSurface(owned, "restore-settings")
                clickFlutter(FlutterControlId.ACTION_BACK)
                await { flutterScreenNode(FlutterScreenId.HOME) != null }
            }
        }
        mainNow { check(owned.lastInventoryState == VaultInventoryState.LOCKED && !owned.nativeVault.isBusy) }
        if (NativeBridge.signerNetwork() != 2) {
            check(NativeBridge.signerNetwork() == 1)
            val result = java.util.concurrent.atomic.AtomicReference<Boolean?>()
            mainNow { owned.activateFixtureNetwork(2, result::set) }
            await { result.get() != null }
            check(result.get() == true && NativeBridge.signerNetwork() == 2)
            await { flutterScreenNode(FlutterScreenId.HOME) != null }
        }
    }

    private fun fullAddressLabel(address: String): String {
        val prefixes = listOf("zregtestsapling1", "ztestsapling1", "texregtest1", "uregtest1",
            "textest1", "utest1", "tex1", "zs1", "u1")
        val prefix = prefixes.firstOrNull { address.startsWith(it, ignoreCase = true) }
        val offset = prefix?.length ?: 0
        val groups = (if (offset == 0) emptyList() else listOf(address.take(offset))) +
            address.drop(offset).chunked(4)
        return "Full address, " + groups.joinToString(" ")
    }

    private fun enterWord(owned: E2EMainActivity, word: String) {
        mainNow {
            val input = descendants(owned.window.decorView).filterIsInstance<EditText>().single {
                it.id == R.id.vault_native_recovery_word_input
            }
            check(input.isEnabled)
            check(input.inputType and android.text.InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS != 0)
            check(input.imeOptions and android.view.inputmethod.EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING != 0)
            check(input.importantForAutofill == View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS)
            check(input.importantForContentCapture == View.IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS)
            check(!input.isSaveEnabled)
            input.setText(word)
            input.setSelection(word.length)
            input.onEditorAction(android.view.inputmethod.EditorInfo.IME_ACTION_NEXT)
        }
        waitForIdleSync()
    }

    private fun click(owned: E2EMainActivity, id: Int) {
        mainNow {
            val overlay = currentNativeOverlay(owned)
            val view = descendants(overlay).single { it.isShown && it.id == id }
            check(view.isClickable)
            check(view.isEnabled && view.performClick())
        }
        waitForIdleSync()
    }

    private fun enterPIN(owned: E2EMainActivity, setup: Boolean = false) {
        val window = owned.window.decorView
        await { descendants(window).any {
            it.isShown && (it is WalletCredentialChoiceOverlay || it is WalletPasscodeOverlay)
        } }
        mainNow {
            descendants(window).filterIsInstance<WalletCredentialChoiceOverlay>()
                .singleOrNull { it.isShown }?.let { chooser ->
                    check(descendants(chooser).single {
                        it.isShown && it.isClickable &&
                            it.contentDescription?.toString()?.startsWith("6-digit PIN.") == true
                    }.performClick())
                    check(descendants(chooser).filterIsInstance<Button>()
                        .single { it.isShown && it.text.toString() == "Continue" }.performClick())
                }
        }
        for (title in if (setup) listOf("Set a PIN", "Confirm PIN") else listOf<String?>(null)) {
            await { descendants(owned.window.decorView).filterIsInstance<WalletPasscodeOverlay>().any { overlay ->
                overlay.isShown && (title == null || descendants(overlay).filterIsInstance<TextView>().any {
                    it.isShown && it.text.toString() == title
                })
            } }
            if (title != null) {
                val label = "Step 2 of 3: Lock"
                mainNow {
                    val pad = descendants(owned.window.decorView).filterIsInstance<WalletPasscodeOverlay>()
                        .single { it.isShown }
                    check(pad.findViewById<NativeSetupProgress>(R.id.vault_native_setup_progress)
                        .contentDescription == label)
                }
                val step = if (title == "Set a PIN") "set-pin" else "confirm-pin"
                captureSetupSurface(owned, "$phase-$step")
            }
            mainNow {
                val overlay = descendants(owned.window.decorView).filterIsInstance<WalletPasscodeOverlay>().single { it.isShown }
                for (digit in 1..6) check(descendants(overlay).filterIsInstance<Button>().single {
                    it.isShown && it.isEnabled && it.text.toString() == digit.toString()
                }.performClick())
            }
            waitForIdleSync()
        }
        await { descendants(owned.window.decorView).none { it is WalletPasscodeOverlay && it.isShown } }
        var hasBiometricChoice = false
        if (setup) mainNow {
            hasBiometricChoice = descendants(window)
                .filterIsInstance<WalletBiometricSetupOverlay>().any { it.isShown }
        }
        if (hasBiometricChoice) mainNow {
            val choice = descendants(window).filterIsInstance<WalletBiometricSetupOverlay>().single { it.isShown }
            check(descendants(choice).filterIsInstance<Button>()
                .single { it.text.toString() == "Not now" }.performClick())
        }
    }

    private fun awaitNativeText(owned: E2EMainActivity, id: Int, expectedText: String) {
        await {
            currentNativeOverlayOrNull(owned)?.let { overlay -> descendants(overlay) }
                ?.filterIsInstance<TextView>()?.any {
                    it.id == id && it.text.toString() == expectedText
                } == true
        }
    }

    private fun assertNativeFocusTarget(owned: E2EMainActivity, id: Int, expectedText: String) {
        mainNow {
            val target = descendants(currentNativeOverlay(owned)).filterIsInstance<TextView>().single {
                it.id == id
            }
            check(target.text.toString() == expectedText)
            check(target.isShown && target.isImportantForAccessibility)
            if (expectedText.startsWith("Words ")) check(target.isFocusable)
        }
    }

    private fun currentNativeOverlay(owned: E2EMainActivity): View =
        checkNotNull(currentNativeOverlayOrNull(owned))

    private fun currentNativeOverlayOrNull(owned: E2EMainActivity): View? {
        val matches = descendants(owned.window.decorView).filter {
            it.isShown && (it is AndroidRecoveryOverlay || it is WalletPasscodeOverlay ||
                it is AndroidPhraseOverlay || it is AndroidPassphraseOverlay)
        }.toList()
        check(matches.size <= 1) { "Multiple visible native overlays: ${matches.size}" }
        return matches.singleOrNull()
    }

    private fun flutterNode(id: FlutterControlRole, action: Boolean = false): AccessibilityNodeInfo? {
        val root = uiAutomation.rootInActiveWindow ?: return null
        check(root.packageName?.toString() == targetContext.packageName) {
            "Unexpected accessibility owner for ${id.value}: ${root.packageName}"
        }
        val matches = mutableListOf<AccessibilityNodeInfo>()
        fun visit(node: AccessibilityNodeInfo) {
            if (node.isVisibleToUser && node.viewIdResourceName == id.value) matches.add(node)
            repeat(node.childCount) { node.getChild(it)?.let(::visit) }
        }
        visit(root)
        check(matches.size <= 1) { "Duplicate visible Flutter role ${id.value}: ${matches.size}" }
        val role = matches.singleOrNull() ?: return null
        if (!action) return role
        return flutterActionTarget(role, id)
    }

    private fun flutterActionTarget(
        role: AccessibilityNodeInfo,
        id: FlutterControlRole,
    ): AccessibilityNodeInfo? {
        fun isAction(node: AccessibilityNodeInfo) =
            node.packageName?.toString() == targetContext.packageName &&
                node.isVisibleToUser && node.isEnabled && node.isClickable
        val descendants = mutableListOf<AccessibilityNodeInfo>()
        fun visit(node: AccessibilityNodeInfo) {
            if (isAction(node)) descendants.add(node)
            repeat(node.childCount) { node.getChild(it)?.let(::visit) }
        }
        repeat(role.childCount) { role.getChild(it)?.let(::visit) }
        check(descendants.size <= 1) {
            "Ambiguous clickable descendants for ${id.value}: ${descendants.size}"
        }
        descendants.singleOrNull()?.let { return it }
        if (isAction(role)) return role
        val ancestors = mutableListOf<AccessibilityNodeInfo>()
        var cursor = role.parent
        while (cursor != null) {
            if (cursor.packageName?.toString() != targetContext.packageName) break
            if (isAction(cursor)) ancestors.add(cursor)
            cursor = cursor.parent
        }
        check(ancestors.size <= 1) {
            "Ambiguous clickable ancestors for ${id.value}: ${ancestors.size}"
        }
        return ancestors.singleOrNull()
    }

    private fun flutterTextNode(expectedText: String): AccessibilityNodeInfo? {
        fun matches(node: AccessibilityNodeInfo): Boolean =
            node.text?.toString() == expectedText ||
                node.contentDescription?.toString()?.lineSequence()?.any {
                    it == expectedText || it.startsWith("$expectedText, ")
                } == true
        fun visit(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
            if (matches(node)) return node
            repeat(node.childCount) { node.getChild(it)?.let { child -> visit(child)?.let { return it } } }
            return null
        }
        return uiAutomation.rootInActiveWindow?.let(::visit)
    }

    private fun clickFlutter(id: FlutterControlRole) {
        stage = "$phase Flutter action: ${id.value}"
        repeat(40) {
            val node = flutterNode(id, action = true)
            if (node != null && node.performAction(AccessibilityNodeInfo.ACTION_CLICK)) {
                Thread.sleep(150)
                return
            }
            if (!scrollForward()) swipeFlutter(forward = true)
            Thread.sleep(200)
        }
        error("Flutter action unavailable: ${id.value}")
    }

    private fun awaitFlutter(label: String) {
        repeat(300) {
            if (flutterTextNode(label) != null) return
            Thread.sleep(50)
        }
        error("Flutter screen deadline exceeded: $label")
    }

    private fun awaitFlutterScreenText(id: FlutterScreenId, expectedText: String) {
        repeat(300) {
            val screen = flutterScreenNode(id)
            if (screen != null && scopedFlutterTextNode(screen, expectedText) != null) return
            Thread.sleep(50)
        }
        error("Flutter screen text deadline exceeded: ${id.value} / $expectedText")
    }

    private fun flutterScreenNode(id: FlutterScreenId): AccessibilityNodeInfo? {
        val root = uiAutomation.rootInActiveWindow ?: return null
        check(root.packageName?.toString() == targetContext.packageName)
        val matches = mutableListOf<AccessibilityNodeInfo>()
        fun visit(node: AccessibilityNodeInfo) {
            if (node.isVisibleToUser && node.viewIdResourceName == id.value) matches.add(node)
            repeat(node.childCount) { node.getChild(it)?.let(::visit) }
        }
        visit(root)
        check(matches.size <= 1) { "Duplicate visible Flutter screen ${id.value}: ${matches.size}" }
        return matches.singleOrNull()
    }

    private fun scopedFlutterTextNode(
        root: AccessibilityNodeInfo,
        expectedText: String,
    ): AccessibilityNodeInfo? {
        fun matches(node: AccessibilityNodeInfo): Boolean =
            node.text?.toString() == expectedText ||
                node.contentDescription?.toString()?.lineSequence()?.any {
                    it == expectedText || it.startsWith("$expectedText, ")
                } == true
        fun visit(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
            if (matches(node)) return node
            repeat(node.childCount) {
                node.getChild(it)?.let { child -> visit(child)?.let { found -> return found } }
            }
            return null
        }
        return visit(root)
    }

    private fun revealFlutter(label: String) {
        stage = "$phase Flutter content: $label"
        repeat(40) {
            if (flutterTextNode(label)?.isVisibleToUser == true) return
            if (!scrollForward()) swipeFlutter(forward = true)
            Thread.sleep(150)
        }
        error("Flutter content deadline exceeded: $label")
    }

    private fun awaitFlutterFromTop(label: String) {
        repeat(300) { attempt ->
            if (flutterTextNode(label) != null) return
            if (attempt % 20 == 19) scrollFlutterToTop()
            Thread.sleep(50)
        }
        error("Flutter screen deadline exceeded after bounded top resets: $label")
    }

    private fun compactConsentLayout(owned: E2EMainActivity): Boolean {
        val configuration = owned.resources.configuration
        return configuration.screenHeightDp / configuration.fontScale < 380f
    }

    private fun awaitAccountQrFrameCount(): Int {
        repeat(300) { attempt ->
            currentAccountQrFrame()?.second?.let { return it }
            if (attempt % 20 == 19) scrollFlutterToTop()
            Thread.sleep(50)
        }
        error("Account QR frame count was not published within the bounded display window")
    }

    private fun currentAccountQrFrame(): Pair<Int, Int>? {
        val pattern = Regex("^Account QR frame ([1-6]) of ([1-6])\\. Scan with your wallet app\\.$")
        val root = uiAutomation.rootInActiveWindow ?: return null
        check(root.packageName?.toString() == targetContext.packageName)
        val matches = mutableListOf<Pair<Pair<Int, Int>, AccessibilityNodeInfo>>()
        fun inspect(node: AccessibilityNodeInfo) {
            val id = node.viewIdResourceName.orEmpty()
            val idIndex = id.removePrefix("vault.qr.account.frame.").toIntOrNull()
            sequenceOf(node.text, node.contentDescription).filterNotNull().forEach { value ->
                value.toString().lineSequence().forEach { line ->
                    pattern.matchEntire(line)?.groupValues?.let {
                        val position = it[1].toInt() to it[2].toInt()
                        if (node.isVisibleToUser && idIndex == position.first) matches.add(position to node)
                    }
                }
            }
            repeat(node.childCount) { node.getChild(it)?.let(::inspect) }
        }
        inspect(root)
        check(matches.size <= 1) { "Duplicate visible account QR frames: ${matches.size}" }
        return matches.singleOrNull()?.first
    }

    private fun awaitAccountQrFrameChange(before: Pair<Int, Int>?) {
        repeat(100) {
            val current = currentAccountQrFrame()
            if (current != null && current != before) return
            Thread.sleep(50)
        }
        error("Account QR frame did not advance after the bounded action")
    }


    private fun scrollForward(): Boolean {
        fun scroll(node: AccessibilityNodeInfo): Boolean {
            if (node.isScrollable && node.performAction(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD)) return true
            repeat(node.childCount) { node.getChild(it)?.let { if (scroll(it)) return true } }
            return false
        }
        return uiAutomation.rootInActiveWindow?.let(::scroll) ?: false
    }

    private fun scrollFlutterToTop() {
        fun backward(node: AccessibilityNodeInfo): Boolean {
            if (node.isScrollable && node.performAction(AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD)) return true
            repeat(node.childCount) { node.getChild(it)?.let { if (backward(it)) return true } }
            return false
        }
        repeat(10) {
            val root = uiAutomation.rootInActiveWindow ?: return
            if (!backward(root)) swipeFlutter(forward = false)
            Thread.sleep(100)
        }
    }

    private fun swipeFlutter(forward: Boolean) {
        val root = uiAutomation.rootInActiveWindow ?: return
        val bounds = android.graphics.Rect().also(root::getBoundsInScreen)
        if (bounds.isEmpty) return
        val x = bounds.exactCenterX()
        val upper = bounds.top + bounds.height() * 0.25f
        val lower = bounds.top + bounds.height() * 0.75f
        val startY = if (forward) lower else upper
        val endY = if (forward) upper else lower
        val downTime = SystemClock.uptimeMillis()
        fun inject(action: Int, y: Float) {
            val event = MotionEvent.obtain(downTime, SystemClock.uptimeMillis(), action, x, y, 0)
            event.source = InputDevice.SOURCE_TOUCHSCREEN
            try { check(uiAutomation.injectInputEvent(event, true)) }
            finally { event.recycle() }
        }
        inject(MotionEvent.ACTION_DOWN, startY)
        repeat(5) { step ->
            Thread.sleep(20)
            inject(MotionEvent.ACTION_MOVE, startY + (endY - startY) * (step + 1) / 5f)
        }
        inject(MotionEvent.ACTION_UP, endY)
    }

    private fun publicQrScreenshot(bounds: android.graphics.Rect, frame: Int, total: Int): Bitmap {
        check(total in 1..6 && frame in 1..total)
        Thread.sleep(350)
        repeat(30) {
            val image = uiAutomation.takeScreenshot()
            if (image == null) {
                Thread.sleep(100)
                return@repeat
            }
            check(image.width in 1..4096 && image.height in 1..4096)
            check(
                !bounds.isEmpty && bounds.left >= 0 && bounds.top >= 0 &&
                    bounds.right <= image.width && bounds.bottom <= image.height &&
                    bounds.width() in 1..4096 && bounds.height() in 1..4096,
            )
            return image
        }
        error("Requested public account QR pixels did not reach the compositor")
    }

    private fun await(predicate: () -> Boolean) {
        repeat(300) {
            var done = false
            mainNow { done = predicate() }
            if (done) return
            Thread.sleep(50)
        }
        error("Creation-mode deadline exceeded")
    }

    private fun mainNow(body: () -> Unit) {
        var result: Result<Unit>? = null
        runOnMainSync { result = runCatching(body) }
        result!!.getOrThrow()
    }

    private fun <T> mainValue(body: () -> T): T {
        var result: Result<T>? = null
        runOnMainSync { result = runCatching(body) }
        return result!!.getOrThrow()
    }

    private fun descendants(view: View): Sequence<View> = sequence {
        yield(view)
        if (view is ViewGroup) repeat(view.childCount) { yieldAll(descendants(view.getChildAt(it))) }
    }
}
