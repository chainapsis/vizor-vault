package com.chainapsis.seal

import android.app.Activity
import android.app.Instrumentation
import android.content.Intent
import android.graphics.Bitmap
import android.os.Bundle
import android.util.Base64
import android.view.View
import android.view.ViewGroup
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.Button
import android.widget.CheckBox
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
            await { owned.hasWindowFocus() }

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
                    .put("qrFrames", 2)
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
        awaitFlutter("Create a wallet")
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
            click(owned, if (page < 3) "Next words" else "I've written all 24 words")
        }
        check(pageCounts.toString() == "[6,6,6,6]")
        backupChallengePositions = answerChallenge(owned)
        commit(owned)
        captureAccountQr(owned)
    }

    private fun runRelaunch(owned: E2EMainActivity) {
        stage = "relaunch locked home"
        awaitLockedHome(owned)
        captureAccountQr(owned)

        stage = "remove isolated e2e vault"
        clickFlutter("Settings")
        clickFlutter("Remove wallet from this phone")
        awaitFlutter("Keep access before removal")
        clickFlutter("Remove from this phone")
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
        awaitFlutter("Wallet removed from this phone. Any other copies are unchanged.")
        awaitFlutter("Create a wallet")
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
        click(owned, "Confirm recovery words")
        backupChallengePositions = answerChallenge(owned)
        commit(owned)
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
        awaitLockedHome(owned)
        mainNow {
            check(owned.lastInventoryState == VaultInventoryState.LOCKED)
            check(!owned.nativeVault.isBusy)
        }
    }

    private fun captureAccountQr(owned: E2EMainActivity) {
        stage = "$phase account QR"
        clickFlutter("Connect a wallet app")
        awaitFlutter("Check what Vizor can see")
        clickFlutter("I understand this shares viewing access")
        clickFlutter("Show account QR")
        allow(owned)
        awaitFlutter("Scan with Vizor")
        clickFlutter("Pause QR")
        awaitFlutter("Play QR")

        mainNow { owned.window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
        try {
            repeat(2) { zeroBased ->
                val index = zeroBased + 1
                val label = "Account QR frame $index of 2. Scan with Vizor."
                if (flutterNode(label) == null) clickFlutter("Next frame")
                scrollFlutterToTop()
                awaitFlutter(label)
                val qrNode = checkNotNull(flutterNode(label))
                check(qrNode.isVisibleToUser)
                val bounds = android.graphics.Rect().also(qrNode::getBoundsInScreen)
                check(!bounds.isEmpty && bounds.width() == bounds.height())
                val screenshot = publicQrScreenshot(bounds, index)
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
        clickFlutter("Done")
        awaitLockedHome(owned)
    }

    private fun verifyRotatedAddressOwnership(owned: E2EMainActivity) {
        stage = "restore native rotated-address ownership"
        clickFlutter("Check receive address")
        awaitFlutter("Check a receiving address")
        clickFlutter("Scan address")
        allow(owned)
        awaitFlutter("This address belongs to Account\u00a00")
        val fixture = JSONObject(
            targetContext.assets.open("native-vault/receive-qr-decoded.json").use {
                it.readBytes().toString(Charsets.UTF_8)
            },
        ).getJSONArray("cases")
        val rotated = (0 until fixture.length()).map { fixture.getJSONObject(it) }
            .single { it.getString("name") == "rotated_external" }
        awaitFlutter(rotated.getString("address"))
        for (fact in listOf("Wallet account", "Account\u00a00", "Wallet network", "Zcash testnet", "Shielded pool", "Orchard")) {
            awaitFlutter(fact)
        }
        clickFlutter("Hide and return home")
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

    private fun awaitLockedHome(owned: E2EMainActivity) {
        awaitFlutter("Scan request")
        mainNow { check(owned.lastInventoryState == VaultInventoryState.LOCKED && !owned.nativeVault.isBusy) }
    }

    private fun enterWord(owned: E2EMainActivity, word: String) {
        word.forEach { click(owned, it.toString()) }
        click(owned, word)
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
            scrollForward()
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
            if (!backward(root)) return
            Thread.sleep(100)
        }
    }

    private fun publicQrScreenshot(bounds: android.graphics.Rect, frame: Int): Bitmap {
        check(frame in 1..2)
        repeat(30) {
            val image = uiAutomation.takeScreenshot()
            if (image == null) {
                Thread.sleep(100)
                return@repeat
            }
            check(image.width in 1..4096 && image.height in 1..4096)
            if (decodePureQrCrop(image, bounds, "ur:bytes/$frame-2/")) return image
            image.recycle()
            Thread.sleep(100)
        }
        error("Requested public account QR pixels did not reach the compositor")
    }

    private fun decodePureQrCrop(
        image: Bitmap,
        bounds: android.graphics.Rect,
        expectedPrefix: String,
    ): Boolean {
        check(
            !bounds.isEmpty && bounds.left >= 0 && bounds.top >= 0 &&
                bounds.right <= image.width && bounds.bottom <= image.height &&
                bounds.width() in 1..4096 && bounds.height() in 1..4096,
        )
        val crop = Bitmap.createBitmap(image, bounds.left, bounds.top, bounds.width(), bounds.height())
        val pixels = IntArray(crop.width * crop.height)
        return try {
            crop.getPixels(pixels, 0, crop.width, 0, 0, crop.width, crop.height)
            runCatching {
                val source = com.google.zxing.RGBLuminanceSource(crop.width, crop.height, pixels)
                val reader = com.google.zxing.qrcode.QRCodeReader()
                try {
                    val decoded = reader.decode(
                        com.google.zxing.BinaryBitmap(com.google.zxing.common.HybridBinarizer(source)),
                        mapOf(com.google.zxing.DecodeHintType.PURE_BARCODE to true),
                    )
                    decoded.text.length in 1..4096 && decoded.text.startsWith(expectedPrefix)
                } finally {
                    reader.reset()
                }
            }.getOrDefault(false)
        } finally {
            pixels.fill(0)
            if (crop !== image) crop.recycle()
        }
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
