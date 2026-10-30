package com.chainapsis.seal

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
import android.widget.CheckBox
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
 * The creation adapter selects the public BIP39 test vector. The native recovery
 * session, native challenge, native confirmation and vault commit remain real.
 * Evidence contains only public UI pixels, counters and file-presence facts.
 */
class CreationModeInstrumentation : Instrumentation() {
    private lateinit var phase: String
    private var stage = "startup"
    private var activity: E2EMainActivity? = null
    private var backupChallengePositions = emptyList<Int>()
    private var accountQrFrameCount = 0

    override fun onCreate(arguments: Bundle?) {
        super.onCreate(arguments)
        phase = arguments?.getString("phase") ?: error("Missing creation-mode phase")
        check(phase in setOf("create", "relaunch", "restore"))
        start()
    }

    override fun onStart() {
        val result = Bundle()
        try {
            check(targetContext.packageName == "com.chainapsis.seal.e2e")
            val owned = startActivitySync(
                Intent(targetContext, E2EMainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra("vaultCreationMode", true),
            ) as E2EMainActivity
            activity = owned
            waitForIdleSync()
            await {
                owned.hasWindowFocus() ||
                    (phase == "relaunch" && owned.testAuth.dialog?.isShowing == true)
            }

            when (phase) {
                "create" -> runCreate(owned)
                "relaunch" -> runRelaunch(owned)
                "restore" -> runRestore(owned)
            }

            val root = owned.testRoot
            val paths = listOf(
                root.resolve("vault/vault.bin"),
                root.resolve("vault/vault.expected"),
                root.resolve("key-marker"),
            )
            val expectedPresent = phase != "relaunch"
            check(paths.all { Files.exists(it, java.nio.file.LinkOption.NOFOLLOW_LINKS) } == expectedPresent)
            check(owned.creationModeLaunches.get() == 1)
            check(owned.nativeProductionCreates.get() == 0)
            check(owned.nativePublicDraftRestores.get() == if (phase == "create") 1 else 0)
            check(owned.creationModeStoreCommits.get() == if (phase == "relaunch") 0 else 1)

            result.putString(
                "creationModeEvidence",
                JSONObject()
                    .put("schema", "seal.android-creation-mode.phase.v1")
                    .put("phase", phase)
                    .put("syntheticOnly", true)
                    .put("pid", android.os.Process.myPid())
                    .put("qrFrames", accountQrFrameCount)
                    .put("finalInventory", if (expectedPresent) "locked" else "empty")
                    .put("filesPresent", expectedPresent)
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
            val location = error.stackTrace.firstOrNull { it.className.startsWith("com.chainapsis.seal") }
            result.putString(
                "stream",
                "Android creation-mode acceptance failed: ${error.javaClass.simpleName} during $stage at ${location?.methodName}:${location?.lineNumber}\n",
            )
            finish(Activity.RESULT_CANCELED, result)
        }
    }

    private fun runCreate(owned: E2EMainActivity) {
        stage = "create preparation"
        revealFlutter("Create wallet")
        clickFlutter(FlutterControlId.SETUP_CREATE)
        completePreparation()
        clickFlutter(FlutterControlId.SETUP_CHECK_PROTECTION)
        clickFlutter(FlutterControlId.SETUP_CREATE)
        awaitOverlay(owned)

        stage = "public creation words"
        awaitNativeText(owned, R.id.vault_native_recovery_title, "Write down your recovery words")
        assertNativeFocusTarget(owned, R.id.vault_native_recovery_title, "Write down your recovery words")
        mainValue {
            val cells = descendants(owned.window.decorView).filterIsInstance<NativeSecretWordCell>().toList()
            check(cells.size == 24)
            cells.forEachIndexed { position, cell ->
                assertPublicNativeWordCell(cell, position)
                val node = cell.createAccessibilityNodeInfo()
                check(node.text == null && node.contentDescription == "Recovery word ${position + 1}")
            }
        }
        click(owned, R.id.vault_native_recovery_primary)
        backupChallengePositions = answerChallenge(owned)
        commit(owned)
        captureAccountQr(owned)
    }

    private fun runRelaunch(owned: E2EMainActivity) {
        stage = "relaunch cold entry"
        val protectedReadsBefore = E2EVaultKeys.protectedReads.get()
        check(protectedReadsBefore == 1)
        check(owned.testAuth.snapshot().let { events ->
            events.length() == 1 && events.getJSONObject(0).getString("event") == "presented"
        })
        allow(owned)
        stage = "relaunch locked home"
        awaitLockedHome(owned, "Ready to sign")
        check(E2EVaultKeys.protectedReads.get() == protectedReadsBefore)
        check(owned.testAuth.snapshot().let { events ->
            events.length() == 2 &&
                events.getJSONObject(0).getString("event") == "presented" &&
                events.getJSONObject(1).getString("event") == "resolved" &&
                events.getJSONObject(1).getString("source") == "allow"
        })
        captureAccountQr(owned)

        stage = "remove isolated e2e vault"
        clickFlutter(FlutterControlId.SETTINGS_ENTRY)
        clickFlutter(FlutterControlId.RETIREMENT_ENTRY)
        awaitFlutter("Remove this wallet?")
        clickFlutter(FlutterControlId.RETIREMENT_APPROVE)
        await { descendants(owned.window.decorView).any { it is AndroidRetirementOverlay } }
        stage = "relaunch native removal acknowledgement"
        mainNow {
            val overlay = descendants(owned.window.decorView).filterIsInstance<AndroidRetirementOverlay>().single()
            val checkBox = descendants(overlay).filterIsInstance<CheckBox>().single()
            check(checkBox.isEnabled && !checkBox.isChecked)
            checkBox.performClick()
            check(checkBox.isChecked)
        }
        click(owned, R.id.vault_native_retirement_confirm)
        revealFlutter("Wallet removed from this phone. Any other copies are unchanged.")
        revealFlutter("Create wallet")
        mainNow {
            check(owned.lastInventoryState == VaultInventoryState.EMPTY)
            check(!owned.nativeVault.isBusy)
        }
    }

    private fun runRestore(owned: E2EMainActivity) {
        stage = "restore preparation"
        awaitFlutter("Restore wallet")
        clickFlutter(FlutterControlId.SETUP_RESTORE)
        awaitOverlay(owned)
        repeat(23) { enterWord(owned, "abandon") }
        enterWord(owned, "art")
        click(owned, R.id.vault_native_recovery_primary)
        allow(owned)
        awaitLockedHome(owned, "Connect your wallet app")
        mainNow {
            check(owned.lastInventoryState == VaultInventoryState.LOCKED)
            check(!owned.nativeVault.isBusy)
        }
        captureAccountQr(owned)
        verifyRotatedAddressOwnership(owned)
    }

    private fun completePreparation() {
        clickFlutter(FlutterControlId.SETUP_CHECK_PROTECTION)
    }

    private fun answerChallenge(owned: E2EMainActivity): List<Int> {
        stage = "$phase native challenge"
        val positions = mutableListOf<Int>()
        repeat(3) {
            val position = mainValue {
                descendants(owned.window.decorView).filterIsInstance<TextView>()
                    .map { it.text.toString() }
                    .single { it.matches(Regex("Enter word [0-9]+")) }
                    .substringAfterLast(' ').toInt()
            }
            check(position in 1..24 && position !in positions)
            positions += position
            enterWord(owned, if (position == 24) "art" else "abandon")
        }
        click(owned, R.id.vault_native_recovery_primary)
        awaitNativeText(owned, R.id.vault_native_recovery_title, "Backup confirmed")
        return positions.toList()
    }

    private fun commit(owned: E2EMainActivity) {
        stage = "$phase protect vault"
        click(owned, R.id.vault_native_recovery_primary)
        allow(owned)
        awaitLockedHome(owned, "Connect your wallet app")
        mainNow {
            check(owned.lastInventoryState == VaultInventoryState.LOCKED)
            check(!owned.nativeVault.isBusy)
        }
    }

    private fun captureAccountQr(owned: E2EMainActivity) {
        stage = "$phase account QR"
        clickFlutter(FlutterControlId.HOME_CONNECT_WALLET)
        awaitFlutterFromTop("Your wallet app can see payments, amounts and messages, and create and track public receiving addresses and refunds for this account. Signing keys stay on this phone.")
        awaitFlutter("Slide to show QR")
        clickFlutter(FlutterControlId.ACCOUNT_EXPORT_APPROVE)
        allow(owned)
        accountQrFrameCount = awaitAccountQrFrameCount()
        clickFlutter(FlutterControlId.QR_PAUSE)
        awaitFlutter("Play QR")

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
        awaitLockedHome(owned, "Ready to sign")
    }

    private fun verifyRotatedAddressOwnership(owned: E2EMainActivity) {
        stage = "restore native rotated-address ownership"
        clickFlutter(FlutterTestOnlyControlId.ADDRESS_ENTRY)
        awaitFlutterScreenText(FlutterScreenId.ADDRESS_SCAN, "Check a receiving address")
        val authenticationBefore = owned.testAuth.snapshot().length()
        val protectedReadsBefore = E2EVaultKeys.protectedReads.get()
        clickFlutter(FlutterTestOnlyControlId.ACTION_SCAN_ADDRESS)
        awaitFlutterFromTop("Receive address verified")
        check(owned.testAuth.snapshot().length() == authenticationBefore)
        check(E2EVaultKeys.protectedReads.get() == protectedReadsBefore)
        val fixture = JSONObject(
            targetContext.assets.open("native-vault/receive-qr-decoded.json").use {
                it.readBytes().toString(Charsets.UTF_8)
            },
        ).getJSONArray("cases")
        val rotated = (0 until fixture.length()).map { fixture.getJSONObject(it) }
            .single { it.getString("name") == "rotated_external" }
        revealFlutter(rotated.getString("address"))
        for (fact in listOf("Account 0", "Zcash testnet", "Unified address")) {
            revealFlutter(fact)
        }
        clickFlutter(FlutterControlId.RESPONSE_HIDE_HOME)
        awaitLockedHome(owned, "Ready to sign")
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

    private fun awaitLockedHome(owned: E2EMainActivity, heading: String) {
        await {
            descendants(owned.window.decorView).none { it is AndroidRecoveryOverlay } &&
                !owned.nativeVault.isBusy
        }
        scrollFlutterToTop()
        awaitFlutter(heading)
        mainNow { check(owned.lastInventoryState == VaultInventoryState.LOCKED && !owned.nativeVault.isBusy) }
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

    private fun allow(owned: E2EMainActivity) {
        await { owned.testAuth.dialog?.isShowing == true }
        mainNow {
            val button = checkNotNull(owned.testAuth.dialog?.getButton(android.content.DialogInterface.BUTTON_POSITIVE))
            check(button.isEnabled && button.performClick())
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
            it.isShown && (it is AndroidRecoveryOverlay || it is AndroidRetirementOverlay ||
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
