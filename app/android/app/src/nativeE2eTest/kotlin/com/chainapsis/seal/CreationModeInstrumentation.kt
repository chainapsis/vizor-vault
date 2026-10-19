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
                    .putExtra("sealCreationMode", true),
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
        revealFlutter("Create a wallet")
        clickFlutter("Create a wallet")
        completePreparation()
        clickFlutter(listOf("Inspect protection", "Check protection again"))
        clickFlutter("Create wallet")
        awaitOverlay(owned)

        stage = "public creation words"
        val pageCounts = JSONArray()
        repeat(4) { page ->
            val expectedTitle = "Words ${page * 6 + 1}–${page * 6 + 6} of 24"
            awaitNativeText(owned, expectedTitle)
            assertNativeFocusTarget(owned, if (page == 0) "Write down your recovery words" else expectedTitle)
            val words = mainValue {
                descendants(owned.window.decorView)
                    .mapNotNull { view ->
                        val node = view.createAccessibilityNodeInfo()
                        if (node.contentDescription?.toString()?.startsWith("Recovery word ") == true) {
                            node.text?.toString()
                        } else null
                    }.toList()
            }
            check(words.size == 6)
            check(
                if (page < 3) words.all { it == "abandon" }
                else words.dropLast(1).all { it == "abandon" } && words.last() == "art",
            )
            pageCounts.put(words.size)
            mainNow {
                check(descendants(owned.window.decorView).filterIsInstance<TextView>().single {
                    it.text.toString() == "Write down your recovery words"
                }.isAccessibilityHeading)
            }
            if (page == 1) {
                click(owned, "Previous words")
                awaitNativeText(owned, "Words 1–6 of 24")
                assertNativeFocusTarget(owned, "Words 1–6 of 24")
                mainNow {
                    check(descendants(owned.window.decorView).filterIsInstance<AndroidRecoveryOverlay>()
                        .single().let { overlay -> descendants(overlay).filterIsInstance<ScrollView>().single().scrollY == 0 })
                }
                click(owned, "Next words")
                awaitNativeText(owned, expectedTitle)
                assertNativeFocusTarget(owned, expectedTitle)
            }
            click(owned, if (page < 3) "Next words" else "I've written all 24 words")
        }
        check(pageCounts.toString() == "[6,6,6,6]")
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
        awaitLockedHome(owned, "Sign a payment")
        check(E2EVaultKeys.protectedReads.get() == protectedReadsBefore)
        check(owned.testAuth.snapshot().let { events ->
            events.length() == 2 &&
                events.getJSONObject(0).getString("event") == "presented" &&
                events.getJSONObject(1).getString("event") == "resolved" &&
                events.getJSONObject(1).getString("source") == "allow"
        })
        captureAccountQr(owned)

        stage = "remove isolated e2e vault"
        clickFlutter("Settings")
        clickFlutter("Security")
        clickFlutter("Remove wallet from this phone")
        awaitFlutter("Remove wallet")
        revealFlutter("Keep access before removal")
        clickFlutter("Review removal on this phone")
        await { descendants(owned.window.decorView).any { it is AndroidRetirementOverlay } }
        stage = "relaunch native removal acknowledgement"
        mainNow {
            val overlay = descendants(owned.window.decorView).filterIsInstance<AndroidRetirementOverlay>().single()
            val checkBox = descendants(overlay).filterIsInstance<CheckBox>().single()
            check(checkBox.isEnabled && !checkBox.isChecked)
            checkBox.performClick()
            check(checkBox.isChecked)
        }
        click(owned, "Remove wallet")
        revealFlutter("Wallet removed from this phone. Any other copies are unchanged.")
        revealFlutter("Create a wallet")
        mainNow {
            check(owned.lastInventoryState == VaultInventoryState.EMPTY)
            check(!owned.nativeVault.isBusy)
        }
    }

    private fun runRestore(owned: E2EMainActivity) {
        stage = "restore preparation"
        awaitFlutter("Restore a wallet")
        clickFlutter("Restore a wallet")
        completePreparation()
        clickFlutter(listOf("Inspect protection", "Check protection again"))
        clickFlutter("Restore wallet")
        awaitOverlay(owned)
        repeat(23) { enterWord(owned, "abandon") }
        enterWord(owned, "art")
        click(owned, "Restore wallet")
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
        for (title in listOf(
            "Use a dedicated phone",
            "Install current OS updates",
            "Turn off radios",
            "Prepare a private space",
        )) clickFlutter(title)
        clickFlutter("Check device protection")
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
        awaitNativeText(owned, "Backup confirmed")
        return positions.toList()
    }

    private fun commit(owned: E2EMainActivity) {
        stage = "$phase protect vault"
        click(owned, "Protect vault")
        allow(owned)
        awaitLockedHome(owned, "Connect your wallet app")
        mainNow {
            check(owned.lastInventoryState == VaultInventoryState.LOCKED)
            check(!owned.nativeVault.isBusy)
        }
    }

    private fun captureAccountQr(owned: E2EMainActivity) {
        stage = "$phase account QR"
        clickFlutter("Connect a wallet app")
        awaitFlutterFromTop("Your wallet app gets viewing access to this account’s activity, amounts and memos. Signing keys stay on this phone. Anyone who copies this viewing key keeps the same access.")
        awaitFlutter("Show account QR")
        clickFlutter(if (compactConsentLayout(owned)) "Share viewing access" else "I understand this shares viewing access")
        clickFlutter("Show account QR")
        allow(owned)
        accountQrFrameCount = awaitAccountQrFrameCount()
        clickFlutter("Pause QR")
        awaitFlutter("Play QR")

        mainNow { owned.window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
        try {
            repeat(accountQrFrameCount) { zeroBased ->
                val index = zeroBased + 1
                val label = "Account QR frame $index of $accountQrFrameCount. Scan with your wallet app."
                var advances = 0
                while (flutterNode(label) == null && advances < accountQrFrameCount) {
                    val before = currentAccountQrFrame()
                    clickFlutter("Next frame")
                    awaitAccountQrFrameChange(before)
                    advances += 1
                }
                scrollFlutterToTop()
                awaitFlutter(label)
                val qrNode = checkNotNull(flutterNode(label))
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
        clickFlutter("Hide account QR")
        awaitLockedHome(owned, "Sign a payment")
    }

    private fun verifyRotatedAddressOwnership(owned: E2EMainActivity) {
        stage = "restore native rotated-address ownership"
        clickFlutter("Check receive address")
        awaitFlutter("Check a receiving address")
        val authenticationBefore = owned.testAuth.snapshot().length()
        val protectedReadsBefore = E2EVaultKeys.protectedReads.get()
        clickFlutter("Scan address")
        awaitFlutterFromTop("This address belongs to Account\u00a00")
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
        for (fact in listOf("Wallet account", "Account\u00a00", "Wallet network", "Zcash testnet", "Shielded pool", "Orchard")) {
            revealFlutter(fact)
        }
        clickFlutter("Hide and return home")
        awaitLockedHome(owned, "Sign a payment")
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
            val input = descendants(owned.window.decorView).filterIsInstance<EditText>().single()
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

    private fun click(owned: E2EMainActivity, label: String) {
        mainNow {
            val view = descendants(owned.window.decorView).single {
                it.isClickable && ((it is TextView && it.text.toString() == label) || it.contentDescription?.toString() == label)
            }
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

    private fun awaitNativeText(owned: E2EMainActivity, label: String) {
        await {
            descendants(owned.window.decorView).filterIsInstance<TextView>().any { it.text.toString() == label }
        }
    }

    private fun assertNativeFocusTarget(owned: E2EMainActivity, label: String) {
        mainNow {
            val target = descendants(owned.window.decorView).filterIsInstance<TextView>().single {
                it.text.toString() == label
            }
            check(target.isShown && target.isImportantForAccessibility)
            if (label.startsWith("Words ")) check(target.isFocusable)
        }
    }

    private fun flutterNode(label: String, action: Boolean = false): AccessibilityNodeInfo? {
        fun matches(node: AccessibilityNodeInfo): Boolean =
            node.text?.toString() == label || node.contentDescription?.toString()?.lineSequence()?.any {
                it == label || it.startsWith("$label, ")
            } == true
        fun actionable(node: AccessibilityNodeInfo): Boolean {
            var cursor: AccessibilityNodeInfo? = node
            while (cursor != null) {
                if (cursor.isVisibleToUser && cursor.isEnabled && cursor.isClickable) return true
                cursor = cursor.parent
            }
            return false
        }
        fun visit(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
            if (matches(node) && (!action || actionable(node))) return node
            repeat(node.childCount) { node.getChild(it)?.let { child -> visit(child)?.let { return it } } }
            return null
        }
        return uiAutomation.rootInActiveWindow?.let(::visit)
    }

    private fun clickFlutter(label: String) = clickFlutter(listOf(label))

    private fun clickFlutter(labels: List<String>) {
        stage = "$phase Flutter action: ${labels.joinToString(" or ")}"
        repeat(40) {
            var node = labels.firstNotNullOfOrNull { flutterNode(it, action = true) }
            while (node != null) {
                if (node.isVisibleToUser && node.isEnabled && node.isClickable &&
                    node.performAction(AccessibilityNodeInfo.ACTION_CLICK)) {
                    Thread.sleep(150)
                    return
                }
                node = node.parent
            }
            if (!scrollForward()) swipeFlutter(forward = true)
            Thread.sleep(200)
        }
        error("Flutter action unavailable")
    }

    private fun awaitFlutter(label: String) {
        repeat(300) {
            if (flutterNode(label) != null) return
            Thread.sleep(50)
        }
        error("Flutter screen deadline exceeded: $label")
    }

    private fun revealFlutter(label: String) {
        stage = "$phase Flutter content: $label"
        repeat(40) {
            if (flutterNode(label)?.isVisibleToUser == true) return
            if (!scrollForward()) swipeFlutter(forward = true)
            Thread.sleep(150)
        }
        error("Flutter content deadline exceeded: $label")
    }

    private fun awaitFlutterFromTop(label: String) {
        repeat(300) { attempt ->
            if (flutterNode(label) != null) return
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
        val pattern = Regex("^Account QR frame [1-6] of ([1-6])\\. Scan with your wallet app\\.$")
        repeat(300) { attempt ->
            fun inspect(node: AccessibilityNodeInfo): Int? {
                sequenceOf(node.text, node.contentDescription).filterNotNull().forEach { value ->
                    value.toString().lineSequence().forEach { line ->
                        pattern.matchEntire(line)?.groupValues?.get(1)?.toInt()?.let { return it }
                    }
                }
                repeat(node.childCount) { node.getChild(it)?.let { child -> inspect(child)?.let { return it } } }
                return null
            }
            uiAutomation.rootInActiveWindow?.let(::inspect)?.let { return it }
            if (attempt % 20 == 19) scrollFlutterToTop()
            Thread.sleep(50)
        }
        error("Account QR frame count was not published within the bounded display window")
    }

    private fun currentAccountQrFrame(): Pair<Int, Int>? {
        val pattern = Regex("^Account QR frame ([1-6]) of ([1-6])\\. Scan with your wallet app\\.$")
        fun inspect(node: AccessibilityNodeInfo): Pair<Int, Int>? {
            sequenceOf(node.text, node.contentDescription).filterNotNull().forEach { value ->
                value.toString().lineSequence().forEach { line ->
                    pattern.matchEntire(line)?.groupValues?.let { return it[1].toInt() to it[2].toInt() }
                }
            }
            repeat(node.childCount) { node.getChild(it)?.let { child -> inspect(child)?.let { return it } } }
            return null
        }
        return uiAutomation.rootInActiveWindow?.let(::inspect)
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
