package com.chainapsis.seal

import android.app.Activity
import android.app.Instrumentation
import android.content.Intent
import android.graphics.Bitmap
import android.os.Bundle
import android.os.SystemClock
import android.util.Base64
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.TextView
import android.view.accessibility.AccessibilityNodeInfo
import java.nio.file.Files
import java.io.ByteArrayOutputStream
import org.json.JSONObject

/// Separate actual Flutter recovery/account/review and native component lanes.
/// Synthetic custody and a virtual scene do not establish OS authentication or physical camera behavior.
class RecoveryInstrumentation : Instrumentation() {
    private var stage = "startup"
    private var currentActivity: E2EMainActivity? = null
    private var appFlow = false
    private var multipleRecipient = false
    private var independentBatch = false
    private var mixedPool = false
    private var linkedTex = false
    private var cameraPath = false
    private var twoAppNamespace: String? = null
    override fun onCreate(arguments: Bundle?) {
        super.onCreate(arguments)
        val lane = arguments?.getString("lane")
        appFlow = lane == "app"
        cameraPath = lane == "camera"
        val requestedProfile = arguments?.getString("profile")
        check(
            requestedProfile == null || requestedProfile in setOf(
                "multiple_recipient_v1",
                "independent_transaction_batch_v1",
                "mixed_pool_v1",
                "linked_tex_v1",
            ),
        ) { "Unsupported excluded profile" }
        multipleRecipient = requestedProfile == "multiple_recipient_v1"
        independentBatch = requestedProfile == "independent_transaction_batch_v1"
        mixedPool = requestedProfile == "mixed_pool_v1"
        linkedTex = requestedProfile == "linked_tex_v1"
        check(listOf(multipleRecipient, independentBatch, mixedPool, linkedTex).count { it } <= 1)
        check(!independentBatch || appFlow || lane == "two-app")
        check(!multipleRecipient || appFlow || lane == "two-app")
        check(!mixedPool || appFlow || lane == "two-app")
        check(!linkedTex || appFlow || lane == "two-app")
        check(!cameraPath || requestedProfile == null)
        if (lane == "two-app") {
            twoAppNamespace = arguments.getString("namespace")
                ?: error("Two-app lane requires an explicit namespace")
        }
        start()
    }

    override fun onStart() {
        val report = Bundle()
        try {
            if (cameraPath) {
                runCameraPath(report)
                return
            }
            twoAppNamespace?.let { namespace ->
                runTwoAppSigning(
                    namespace,
                    when {
                        multipleRecipient -> TwoAppSigningProfile.MULTIPLE_RECIPIENT
                        independentBatch -> TwoAppSigningProfile.INDEPENDENT_BATCH
                        mixedPool -> TwoAppSigningProfile.MIXED_POOL
                        linkedTex -> TwoAppSigningProfile.LINKED_TEX
                        else -> TwoAppSigningProfile.ORDINARY
                    },
                    report,
                )
                return
            }
            if (appFlow) {
                check(targetContext.packageName == "com.chainapsis.seal.e2e")
                val root = targetContext.noBackupFilesDir.toPath().resolve("e2e-recovery")
                Files.deleteIfExists(root.resolve("vault/vault.bin"))
                Files.deleteIfExists(root.resolve("vault/vault.expected"))
                Files.deleteIfExists(root.resolve("key-marker"))
            }
            var activity = startActivitySync(fixtureIntent()
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra("sealMultipleRecipient", multipleRecipient)
                .putExtra("sealIndependentBatch", independentBatch)
                .putExtra("sealMixedPool", mixedPool)
                .putExtra("sealLinkedTex", linkedTex)) as E2EMainActivity
            currentActivity = activity
            var accessibilitySibling: View? = null
            waitForIdleSync()
            check(targetContext.packageName == "com.chainapsis.seal.e2e")
            stage = "atomic vault publication"
            verifyAtomicPublication(activity)
            stage = "read-only vault inventory"
            verifyInventoryHeaders(activity)
            stage = "durable vault expectation"
            verifyVaultExpectations(activity)
            stage = "held-directory vault removal"
            verifyVaultRemovalFiles(activity, report)
            stage = "recovery draft ownership"
            verifyDraftOwnership()
            if (appFlow) {
                verifyAppNavigation(activity)
            } else mainNow {
                activity.nativeVault.cancel()
                Files.deleteIfExists(activity.testRoot.resolve("vault/vault.bin"))
                Files.deleteIfExists(activity.testRoot.resolve("vault/vault.expected"))
                Files.deleteIfExists(activity.testRoot.resolve("key-marker"))
                val content = activity.findViewById<ViewGroup>(android.R.id.content)
                var underlyingTouches = 0
                val underlying = View(activity).apply {
                    importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES
                    setOnTouchListener { _, _ -> underlyingTouches++; true }
                }
                accessibilitySibling = underlying
                content.addView(underlying, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
                activity.beginRestore()
                val overlay = descendants(activity.window.decorView).filterIsInstance<AndroidRecoveryOverlay>().single()
                check(underlying.importantForAccessibility == View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS)
                check(overlay.isClickable)
                check(overlay.importantForAutofill == View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS)
                check(overlay.importantForContentCapture == View.IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS)
                check(!overlay.isSaveEnabled && !overlay.isSaveFromParentEnabled)
                check(descendants(overlay).none { it is android.widget.EditText })
                val now = SystemClock.uptimeMillis()
                listOf(MotionEvent.ACTION_DOWN, MotionEvent.ACTION_UP).forEach { action ->
                    val event = MotionEvent.obtain(now, now + 10, action, 1f, 1f, 0)
                    try { check(content.dispatchTouchEvent(event)) } finally { event.recycle() }
                }
                check(underlyingTouches == 0)
                content.removeView(underlying)
            }
            capture(activity, report, "restorePng")
            enterAndConfirm(activity)
            capture(activity, report, "confirmPng")
            stage = "protect restored vault"
            click(activity, "Protect vault")
            allow(activity)
            stage = "persist confirmed restoration"
            if (appFlow) {
                awaitLockedHome()
                check(activity.inventoryReads.get() >= 5)
                mainNow { check(!activity.nativeVault.isBusy && activity.recoveryResult == null) }
                report.putBoolean("flutterRecoveryFlow", true)
                verifyAccountNavigation(activity, report)
                verifyRequestNavigation(activity, report)
                verifyAddressNavigation(activity, report)
                verifyPhraseNavigation(activity, report)
                verifyUndeliveredScanStarts(activity, report)
            } else {
                await { activity.recoveryResult != null && !activity.nativeVault.isBusy }
                mainNow {
                    activity.recoveryResult!!.getOrThrow()
                    check(accessibilitySibling?.importantForAccessibility == View.IMPORTANT_FOR_ACCESSIBILITY_YES)
                    accessibilitySibling = null
                    report.putBoolean("nativeModalSemanticsRestoredAfterCleanup", true)
                }
            }

            mainNow {
                check(activity.componentOwner == null)
                activity.componentOwner = AndroidVaultStorageGate.process.reserveOwner()
            }
            var account: ByteArray? = null
            stage = "explicit viewing-key export"
            mainNow { activity.nativeVault.exportAccount { account = it.getOrThrow() } }
            allow(activity)
            await { account != null }
            val expected = targetContext.assets.open("native-vault-advanced-account/account-export-advanced.cbor").use { it.readBytes() }
            check(account!!.contentEquals(expected))
            mainNow { activity.nativeVault.discardResponse { check(it.isSuccess) } }
            await { !activity.nativeVault.isBusy }
            check(account!!.all { it == 0.toByte() })

            stage = "protected scan adoption and exact transfer"
            verifyProtectedScanTransfer(activity, expected)
            report.putBoolean("nativeReviewScanTransfer", true)

            val request = targetContext.assets.open("native-vault/request.cbor").use { it.readBytes() }
            val signingDeadline = android.os.SystemClock.elapsedRealtime() + 120_000
            lateinit var review: JSONObject
            mainNow {
                val command = JSONObject().put("op", "open").put("account", hex(expected)).put("request", hex(request))
                val packet = NativeBridge.call(command.toString().encodeToByteArray())
                try { review = JSONObject(packet.toString(Charsets.UTF_8)) } finally { packet.fill(0) }
                check(review.getBoolean("ok"))
            }
            val binding = listOf("handle", "requestDigest", "reviewHash", "effectHash")
                .flatMap { decodeHex(review.getString(it)).toList() }.toByteArray()
            var response: ByteArray? = null
            var signingReady = false
            stage = "native signing"
            mainNow { activity.nativeVault.finishSigning(binding, signingDeadline) { it.getOrThrow(); signingReady = true } }
            binding.fill(0)
            allow(activity)
            await { signingReady }
            mainNow { activity.nativeVault.renderSigningResponse { response = it.getOrThrow() } }
            await { response != null }
            report.putString("responseHex", hex(activity.signedFixtureResponse!!))
            activity.signedFixtureResponse!!.fill(0)
            activity.signedFixtureResponse = null
            mainNow { activity.nativeVault.discardResponse { check(it.isSuccess) } }
            await { !activity.nativeVault.isBusy }
            check(response!!.all { it == 0.toByte() })

            mainNow { activity.componentOwner!!.close(); activity.componentOwner = null }
            if (appFlow) {
                verifyCustodyFaultNavigation(activity, report)
                activity = verifyNativeRetirement(activity, report)
                activity = verifyFlutterRetirement(activity, report)
                currentActivity = activity
            }

            // Only the isolated test package's public fixture state is removed.
            // A failed owned-key cleanup must block another draft at presentation.
            mainNow {
                stage = "cleanup-fault recovery"
                Files.deleteIfExists(activity.testRoot.resolve("vault/vault.bin"))
                Files.deleteIfExists(activity.testRoot.resolve("vault/vault.expected"))
                Files.deleteIfExists(activity.testRoot.resolve("key-marker"))
                activity.beginRestore()
            }
            enterAndConfirm(activity)
            click(activity, "Protect vault")
            await { activity.testAuth.dialog?.isShowing == true }
            mainNow {
                activity.testKeys.cleanupNoop = true
                activity.testAuth.dialog!!.getButton(android.content.DialogInterface.BUTTON_NEGATIVE).performClick()
            }
            await { activity.recoveryResult != null }
            mainNow {
                check((activity.recoveryResult!!.exceptionOrNull() as VaultFailure).code == VaultFailureCode.STORAGE)
                activity.beginCreate()
                check((activity.recoveryResult!!.exceptionOrNull() as VaultFailure).code == VaultFailureCode.STORAGE)
                check(descendants(activity.window.decorView).none { it is AndroidRecoveryOverlay })
            }
            report.putString("stream", "Atomic no-replace publication, held-directory file retirement, native recovery, modal isolation, confirmed vault, export, protected scan transfer, one-use JNI signing and cleanup-fault gating passed. Synthetic custody only.\n")
            finish(Activity.RESULT_OK, report)
        } catch (error: Throwable) {
            val location = error.stackTrace.firstOrNull { it.className.startsWith("com.chainapsis.seal") }
            report.putString("stream", "Native recovery component failed: ${error.javaClass.simpleName} ${(error as? VaultFailure)?.code?.name ?: ""} during $stage at ${location?.methodName}:${location?.lineNumber}; file ${currentActivity?.fileFailure ?: "none"}\n")
            finish(Activity.RESULT_CANCELED, report)
        }
    }

    private fun fixtureIntent() = Intent(targetContext, E2EMainActivity::class.java)
        .putExtra("sealMultipleRecipient", multipleRecipient)
        .putExtra("sealIndependentBatch", independentBatch)
        .putExtra("sealMixedPool", mixedPool)
        .putExtra("sealLinkedTex", linkedTex)

    private fun runCameraPath(report: Bundle) {
        check(targetContext.packageName == "com.chainapsis.seal.e2e")
        val root = targetContext.noBackupFilesDir.toPath().resolve("e2e-recovery")
        Files.deleteIfExists(root.resolve("vault/vault.bin"))
        Files.deleteIfExists(root.resolve("vault/vault.expected"))
        Files.deleteIfExists(root.resolve("key-marker"))
        val activity = startActivitySync(
            fixtureIntent()
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra("sealCameraPath", true),
        ) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()
        check(activity.intent.getBooleanExtra("sealCameraPath", false))

        stage = "camera-path synthetic restoration"
        verifyAppNavigation(activity)
        enterAndConfirm(activity)
        click(activity, "Protect vault")
        allow(activity)
        awaitLockedHome()
        mainNow {
            check(!activity.nativeVault.isBusy)
            check(activity.lastInventoryState == VaultInventoryState.LOCKED)
        }

        stage = "production camera request start"
        scrollFlutterToTop()
        clickFlutter("Scan request")
        awaitFlutter("Review before you sign")
        clickFlutter("Start scan")
        allow(activity)
        await {
            activity.productionCameraFactorySelected.get() &&
                activity.productionCameraViewCount.get() == 1
        }
        check(activity.requestCaptures.snapshot().length() == 0)
        val cameraDeadline = SystemClock.elapsedRealtime() + 90_000
        stage = "production camera stream start"
        var streaming = false
        while (!streaming && SystemClock.elapsedRealtime() < cameraDeadline) {
            mainNow {
                val runtime = activity.cameraRuntimeObservation()?.runtime
                streaming = runtime != null && runtime.optString("cameraState") == "OPEN" &&
                    runtime.optString("streamState") == "STREAMING"
            }
            if (!streaming) Thread.sleep(50)
        }
        sendCameraDiagnostic(activity)
        check(streaming) { "Production camera did not begin streaming" }
        sendStatus(2, Bundle().apply { putString("cameraStage", "awaiting_prefix") })

        stage = "production camera scan"
        var binding: ByteArray? = null
        while (binding == null && SystemClock.elapsedRealtime() < cameraDeadline) {
            mainNow { binding = activity.cameraReviewBindingSnapshot() }
            Thread.sleep(50)
        }
        val retainedBinding = binding ?: error("No retained production camera binding")
        val expectedRequestDigest = "27d126596f56969271be0ac200d82fa5b8910f3b89f2c7109bccfef39e240ef7"
        val expectedReviewHash = "e223c216336af69b69f1b73f1de4f9fec7ae2bda99aaac207178579fd568930a"
        val expectedEffectHash = "39a4ff422ce3923269901f4e65b2d3717ac924acc55d84c9ba0a0d466d92b130"
        try {
            sendStatus(2, Bundle().apply { putString("cameraStage", "native_review_observed") })
            awaitFlutter("Review payment")
            val expectedReview = targetContext.assets.open("native-vault/review.json").use {
                JSONObject(it.readBytes().toString(Charsets.UTF_8))
            }
            verifyTransactionValueFlow(expectedReview, listOf(expectedReview.getJSONObject("external")))
            scrollFlutterToTop()
            revealFlutter("Zcash testnet")
            revealFlutter("Memo")
            clickFlutter("Memo")
            revealFlutter("Seal G1 synthetic external memo")
            revealFlutter("Technical bindings")
            clickFlutter("Technical bindings")
            revealFlutter(expectedRequestDigest)
            revealFlutter(expectedReviewHash)
            revealFlutter(expectedEffectHash)
            check(flutterNode("Signed") == null)
            check(matchesHex(retainedBinding, 0, activity.productionCameraHandle()))
            check(matchesHex(retainedBinding, 32, expectedRequestDigest))
            check(matchesHex(retainedBinding, 64, expectedReviewHash))
            check(matchesHex(retainedBinding, 96, expectedEffectHash))
            check(activity.requestCaptures.snapshot().length() == 0)
            sendStatus(2, Bundle().apply { putString("cameraStage", "review_ready") })

            // The host presents late original and unrelated public QR pixels
            // during this fixed window. The completed production view has
            // already closed admission, so the retained review must not move.
            Thread.sleep(3_000)
            var frozen: ByteArray? = null
            mainNow { frozen = activity.cameraReviewBindingSnapshot() }
            val frozenBinding = frozen ?: error("Production camera review was not retained")
            try { check(frozenBinding.contentEquals(retainedBinding)) } finally { frozenBinding.fill(0) }
            check(flutterNode("Review payment") != null && flutterNode("Signed") == null)
        } finally { retainedBinding.fill(0) }

        stage = "camera review discard and hidden acknowledgement"
        clickFlutter("Close request")
        awaitLockedHome()
        await { !activity.hasCameraReviewOwner() && !activity.nativeVault.isBusy }
        check(!AndroidVaultStorageGate.process.hasForeignOwner(null))
        check(activity.requestCaptures.snapshot().length() == 0)
        check(activity.productionCameraFactorySelected.get() && activity.productionCameraViewCount.get() == 1)

        report.putString(
            "cameraPathReport",
            JSONObject()
                .put("schema", "seal.android-camera-path.v1")
                .put("syntheticOnly", true)
                .put("productionFactorySelected", true)
                .put("productionViewCount", 1)
                .put("injectedRequestCaptures", 0)
                .put("requestDigest", expectedRequestDigest)
                .put("reviewHash", expectedReviewHash)
                .put("effectHash", expectedEffectHash)
                .put("reviewFixtureSha256", sha256(targetContext.assets.open("native-vault/review.json").use { it.readBytes() }))
                .put("frozenAfterLateFrames", true)
                .put("discardedToLockedHome", true)
                .put("nativeIdle", true)
                .toString(),
        )
        sendStatus(2, Bundle().apply { putString("cameraStage", "discarded") })
        finish(Activity.RESULT_OK, report)
    }

    private fun sha256(bytes: ByteArray): String = java.security.MessageDigest.getInstance("SHA-256")
        .digest(bytes).joinToString("") { "%02x".format(it.toInt() and 255) }

    private fun sendCameraDiagnostic(activity: E2EMainActivity) {
        var preview: Bitmap? = null
        var observation: E2ECameraRuntimeObservation? = null
        mainNow {
            preview = activity.cameraPreviewSnapshot()
            observation = activity.cameraRuntimeObservation()
        }
        val frames = JSONObject(
            targetContext.assets.open("native-vault/request-frames.json").use {
                it.readBytes().toString(Charsets.UTF_8)
            },
        ).getJSONArray("frames")
        val observed = observation?.lastFragment
        val fixtureIndex = if (observed == null) -1 else (0 until frames.length()).firstOrNull {
            frames.getString(it) == observed
        } ?: -2
        val diagnostic = JSONObject()
            .put("schema", "seal.android-camera-diagnostic.v2")
            .put("previewAvailable", preview != null)
            .put("decodedFragmentObserved", observed != null)
            .put("decodedFixtureIndex", fixtureIndex)
            .put("fixtureFragmentCount", frames.length())
            .put("cameraClosed", observation?.closed ?: false)
            .put("cameraAnalyzing", observation?.analyzing ?: false)
            .put("runtime", checkNotNull(observation).runtime)
        preview?.let { source ->
            val longest = maxOf(source.width, source.height)
            val scale = minOf(1.0, 128.0 / longest.toDouble())
            val width = maxOf(1, (source.width * scale).toInt())
            val height = maxOf(1, (source.height * scale).toInt())
            val bounded = Bitmap.createScaledBitmap(source, width, height, false)
            try {
                val output = ByteArrayOutputStream()
                check(bounded.compress(Bitmap.CompressFormat.PNG, 100, output))
                val bytes = output.toByteArray()
                check(bytes.size in 1..80 * 1024)
                diagnostic.put("previewWidth", width)
                diagnostic.put("previewHeight", height)
                diagnostic.put("previewPngSha256", sha256(bytes))
                val parts = Base64.encodeToString(bytes, Base64.NO_WRAP).chunked(24 * 1024)
                check(parts.size in 1..5)
                parts.forEachIndexed { index, value ->
                    sendStatus(2, Bundle().apply {
                        putString("cameraPreviewPngPart", "$index/${parts.size}:$value")
                    })
                }
            } finally {
                if (bounded !== source) bounded.recycle()
                source.recycle()
            }
        }
        sendStatus(2, Bundle().apply { putString("cameraDiagnostic", diagnostic.toString()) })
    }

    private fun matchesHex(bytes: ByteArray, offset: Int, value: String): Boolean =
        value.length == 64 && offset in 0..(bytes.size - 32) && (0 until 32).all { index ->
            bytes[offset + index] == value.substring(index * 2, index * 2 + 2).toInt(16).toByte()
        }

    private fun runTwoAppSigning(
        namespace: String,
        profile: TwoAppSigningProfile,
        report: Bundle,
    ) {
        check(targetContext.packageName == "com.chainapsis.seal.e2e")
        val contract = TwoAppSigningContract.open(targetContext.filesDir.toPath(), namespace, profile)
        contract.reset()
        val root = targetContext.noBackupFilesDir.toPath().resolve("e2e-recovery")
        Files.deleteIfExists(root.resolve("vault/vault.bin"))
        Files.deleteIfExists(root.resolve("vault/vault.expected"))
        Files.deleteIfExists(root.resolve("key-marker"))
        E2EVaultKeys.protectedReads.set(0)
        E2EVaultKeys.creations.set(0)

        val activity = startActivitySync(
            fixtureIntent()
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra("sealTwoAppNamespace", namespace)
                .putExtra(
                    "sealMultipleRecipient",
                    profile == TwoAppSigningProfile.MULTIPLE_RECIPIENT,
                )
                .putExtra(
                    "sealIndependentBatch",
                    profile == TwoAppSigningProfile.INDEPENDENT_BATCH,
                )
                .putExtra(
                    "sealMixedPool",
                    profile == TwoAppSigningProfile.MIXED_POOL,
                )
                .putExtra("sealLinkedTex", profile == TwoAppSigningProfile.LINKED_TEX),
        ) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()
        check(activity.intent.getStringExtra("sealTwoAppNamespace") == namespace)
        check(
            activity.intent.getBooleanExtra("sealMultipleRecipient", false) ==
                (profile == TwoAppSigningProfile.MULTIPLE_RECIPIENT),
        )
        check(
            activity.intent.getBooleanExtra("sealIndependentBatch", false) ==
                (profile == TwoAppSigningProfile.INDEPENDENT_BATCH),
        )
        check(
            activity.intent.getBooleanExtra("sealMixedPool", false) ==
                (profile == TwoAppSigningProfile.MIXED_POOL),
        )
        check(activity.intent.getBooleanExtra("sealLinkedTex", false) ==
            (profile == TwoAppSigningProfile.LINKED_TEX))
        val nativeWorker = profile in setOf(TwoAppSigningProfile.MIXED_POOL, TwoAppSigningProfile.LINKED_TEX)
        fun publish(
            state: String,
            responseBytes: Int? = null,
            responseSha256: String? = null,
            failure: String? = null,
        ) = contract.publishResult(
            state,
            activity.requestCaptures.snapshot(),
            E2EVaultKeys.protectedReads.get(),
            E2EVaultKeys.creations.get(),
            responseBytes,
            responseSha256,
            failure,
        )

        stage = "two-app native restoration"
        publish("awaiting_home")
        verifyAppNavigation(activity)
        enterAndConfirm(activity)
        click(activity, "Protect vault")
        allow(activity)
        awaitLockedHome()
        mainNow { check(!activity.nativeVault.isBusy && activity.lastInventoryState == VaultInventoryState.LOCKED) }
        check(E2EVaultKeys.creations.get() == 1)
        publish("ready")
        val readySeconds = contract.publishReady()

        stage = "two-app dynamic request"
        awaitTwoAppFile(120_000, contract::requestExists)
        val request = try {
            contract.readRequest(readySeconds)
        } catch (_: Exception) {
            publish("request_rejected", failure = "invalid_request")
            error("Two-app request rejected")
        }
        activity.twoAppRequestFrames = request.frames
        publish("request_accepted")

        scrollFlutterToTop()
        clickFlutter("Scan request")
        awaitFlutter("Review before you sign")
        if (profile == TwoAppSigningProfile.MULTIPLE_RECIPIENT) {
            clickFlutter("Multiple recipients")
        } else if (profile == TwoAppSigningProfile.INDEPENDENT_BATCH) {
            clickFlutter("Multiple transactions")
        } else if (profile == TwoAppSigningProfile.MIXED_POOL) {
            clickFlutter("Mixed-pool transaction")
        } else if (profile == TwoAppSigningProfile.LINKED_TEX) {
            clickFlutter("TEX payment")
        }
        clickFlutter("Start scan")
        allow(activity)
        awaitFlutter(
            when (profile) {
                TwoAppSigningProfile.MULTIPLE_RECIPIENT -> "Review recipients"
                TwoAppSigningProfile.INDEPENDENT_BATCH -> "Review transactions"
                TwoAppSigningProfile.MIXED_POOL -> "Review mixed-pool payment"
                TwoAppSigningProfile.LINKED_TEX -> "Review TEX payment"
                TwoAppSigningProfile.ORDINARY -> "Review payment"
            },
        )
        await {
            activity.requestCaptures.snapshot().let { captures ->
                captures.length() == 1 && captures.getJSONObject(0).has("final")
            }
        }
        publish("review_ready")

        stage = "two-app protected signing"
        holdFlutterApproval()
        allow(activity)
        awaitFlutter("Signed response")
        scrollFlutterToTop()
        val responseFrameCount = when (profile) {
            TwoAppSigningProfile.INDEPENDENT_BATCH -> 3
            TwoAppSigningProfile.MIXED_POOL, TwoAppSigningProfile.LINKED_TEX -> {
                await { currentResponseQrPosition()?.second?.let { it in 1..6 } == true }
                currentResponseQrPosition()?.second ?: error("Missing mixed-pool response frame count")
            }
            else -> 1
        }
        if (!nativeWorker) {
            awaitFlutter("Signed response QR frame 1 of $responseFrameCount. Scan with Vizor.")
        }
        check(E2EVaultKeys.protectedReads.get() == 2)
        val nativeResponse = activity.signedFixtureResponse?.copyOf()
            ?: error("No fresh two-app native response")
        check(nativeResponse.size in 1..1536)
        val responseSize = nativeResponse.size
        val responseSha256 = TwoAppSigningContract.sha256(nativeResponse)
        val nativeResponseSeconds = try {
            contract.publishNativeResponse(nativeResponse)
            publish("native_response", responseSize, responseSha256)
        } finally {
            nativeResponse.fill(0)
            activity.signedFixtureResponse?.fill(0)
            activity.signedFixtureResponse = null
        }

        stage = "two-app handoff acknowledgement"
        // Only this excluded synthetic lane permits the host orchestrator to
        // capture the actual Flutter QR surface while the handoff is pending.
        mainNow { activity.window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
        var capturedResponseHashes: List<String>? = null
        try {
            if (profile == TwoAppSigningProfile.INDEPENDENT_BATCH) {
                captureIndependentTwoAppResponse(activity, contract)
            } else if (nativeWorker) {
                capturedResponseHashes = captureMixedPoolTwoAppResponse(
                    activity,
                    contract,
                    responseFrameCount,
                )
            }
            publish("signed_response", responseSize, responseSha256)
            awaitTwoAppFile(120_000, contract::handoffExists)
            try {
                contract.readHandoff(
                    nativeResponseSeconds,
                    responseSha256,
                    capturedResponseHashes,
                )
            } catch (_: Exception) {
                publish("handoff_rejected", responseSize, responseSha256, "invalid_handoff")
                error("Two-app handoff rejected")
            }
        } finally {
            mainNow { activity.window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
            contract.retireNativeResponse(responseSha256)
        }
        publish("handoff_accepted", responseBytes = responseSize, responseSha256 = responseSha256)
        clickFlutter("Vizor scanned it")
        awaitFlutter("Signed locally")
        check(flutterNode("Signed response QR frame 1 of $responseFrameCount. Scan with Vizor.") == null)
        clickFlutter("Back to home")
        awaitLockedHome()
        publish("complete", responseBytes = responseSize, responseSha256 = responseSha256)
        activity.twoAppRequestFrames = null
        report.putString("twoAppNamespace", namespace)
        profile.wireId?.let { report.putString("twoAppProfile", it) }
        report.putString("twoAppResponseSha256", responseSha256)
        report.putBoolean("twoAppComplete", true)
        finish(Activity.RESULT_OK, report)
    }

    private fun captureIndependentTwoAppResponse(
        activity: E2EMainActivity,
        contract: TwoAppSigningContract,
    ) {
        scrollFlutterToTop()
        clickFlutter("Pause QR")
        val hashes = mutableListOf<String>()
        for (index in 1..3) {
            awaitFlutter("Signed response QR frame $index of 3. Scan with Vizor.")
            Thread.sleep(100)
            val screen = publicScreenshot(
                qrTextPredicate = { frame ->
                    TwoAppResponseCaptureCycle.acceptsDecodedFrame(frame, index, 3)
                },
                checkStatusContrast = true,
            )
            try {
                val output = ByteArrayOutputStream()
                check(screen.compress(Bitmap.CompressFormat.PNG, 100, output))
                val bytes = output.toByteArray()
                try {
                    hashes += contract.publishResponseCapture(index, 3, bytes)
                } finally {
                    bytes.fill(0)
                }
            } finally {
                screen.recycle()
            }
            if (index < 3) clickFlutter("Next frame")
        }
        contract.publishResponseCaptureManifest(hashes)
    }

    private fun captureMixedPoolTwoAppResponse(
        activity: E2EMainActivity,
        contract: TwoAppSigningContract,
        expectedTotal: Int,
    ): List<String> {
        scrollFlutterToTop()
        check(expectedTotal in 1..6)
        await { currentResponseQrPosition()?.second == expectedTotal }
        if (expectedTotal > 1) {
            clickFlutter("Pause QR")
            repeat(expectedTotal) {
                if (currentResponseQrPosition()?.first != 1) {
                    clickFlutter("Next frame")
                    Thread.sleep(100)
                }
            }
            check(currentResponseQrPosition() == (1 to expectedTotal))
        }
        val hashes = mutableListOf<String>()
        for (index in 1..expectedTotal) {
            awaitFlutter("Signed response QR frame $index of $expectedTotal. Scan with Vizor.")
            Thread.sleep(100)
            val screen = publicScreenshot(
                qrTextPredicate = { frame ->
                    TwoAppResponseCaptureCycle.acceptsDecodedFrame(frame, index, expectedTotal)
                },
                checkStatusContrast = true,
            )
            try {
                val output = ByteArrayOutputStream()
                check(screen.compress(Bitmap.CompressFormat.PNG, 100, output))
                val bytes = output.toByteArray()
                try {
                    hashes += contract.publishResponseCapture(index, expectedTotal, bytes)
                } finally {
                    bytes.fill(0)
                }
            } finally {
                screen.recycle()
            }
            if (index < expectedTotal) {
                clickFlutter("Next frame")
                await { currentResponseQrPosition()?.first == index + 1 }
            }
        }
        contract.publishResponseCaptureManifest(hashes)
        return hashes.toList()
    }

    private fun awaitTwoAppFile(timeoutMilliseconds: Long, predicate: () -> Boolean) {
        val deadline = SystemClock.elapsedRealtime() + timeoutMilliseconds
        while (SystemClock.elapsedRealtime() < deadline) {
            if (predicate()) return
            Thread.sleep(100)
        }
        error("Two-app file deadline exceeded")
    }

    private fun verifyProtectedScanTransfer(activity: E2EMainActivity, account: ByteArray) {
        fun adopted(): ByteArray {
            var result: Result<ByteArray?>? = null
            mainNow { activity.nativeVault.beginReviewScan { result = it } }
            allow(activity)
            await { result != null }
            val borrowed = result!!.getOrThrow()!!
            check(borrowed.size == 32 && borrowed.any { it != 0.toByte() })
            val handle = borrowed.copyOf()
            var transferred: Result<Unit>? = null
            mainNow { activity.nativeVault.transferReviewScan(handle) { transferred = it } }
            await { transferred != null && !activity.nativeVault.isBusy }
            transferred!!.getOrThrow()
            check(borrowed.all { it == 0.toByte() })
            check(NativeBridge.nativeOperationStatus(handle) == 6)
            return handle
        }
        fun requireOccupied() {
            val command = JSONObject().put("op", "scanbegin").put("account", hex(account)).toString().encodeToByteArray()
            val packet = NativeBridge.call(command)
            try {
                val result = JSONObject(packet.toString(Charsets.UTF_8))
                check(!result.getBoolean("ok") && result.getString("error") == "session_pending")
            } finally { command.fill(0); packet.fill(0) }
        }
        val first = adopted()
        var second: ByteArray? = null
        try {
            requireOccupied()
            check(NativeBridge.cancelNativeHandle(first) == 0)
            second = adopted()
            check(!first.contentEquals(second))
            check(NativeBridge.cancelNativeHandle(first) == 2)
            requireOccupied()
            check(NativeBridge.cancelNativeHandle(second) == 0)
        } finally { first.fill(0); second?.fill(0) }
    }

    private fun verifyUndeliveredScanStarts(activity: E2EMainActivity, report: Bundle) {
        for (review in listOf(true, false)) {
            stage = "undelivered ${if (review) "review" else "address"} scan start"
            val callbacks = java.util.concurrent.atomic.AtomicInteger()
            var handle: ByteArray? = null
            val result = object : io.flutter.plugin.common.MethodChannel.Result {
                override fun success(value: Any?) {
                    handle = decodeHex((value as Map<*, *>)["handle"] as String)
                    callbacks.incrementAndGet(); error("Synthetic undelivered start")
                }
                override fun error(code: String, message: String?, details: Any?) { error("Unexpected start failure: $code") }
                override fun notImplemented() { error("Unexpected missing handler") }
            }
            mainNow {
                if (review) activity.startReviewScan("67".repeat(32), result)
                else activity.startAddressScan("68".repeat(32), result)
            }
            if (review) allow(activity)
            await { callbacks.get() == 1 && !activity.nativeVault.isBusy && !AndroidVaultStorageGate.process.hasForeignOwner(null) }
            mainNow {
                check(!activity.nativeVault.hasCleanupFault)
                check(NativeBridge.cancelNativeHandle(handle!!) in setOf(2, 5))
                handle!!.fill(0)
                AndroidVaultStorageGate.process.reserveRemoval().close()
            }
        }
        report.putBoolean("undeliveredScanStartCleanup", true)
    }

    private fun verifyNativeRetirement(initialActivity: E2EMainActivity, report: Bundle): E2EMainActivity {
        var activity = initialActivity
        val root = activity.testRoot
        val paths = listOf(root.resolve("vault/vault.bin"), root.resolve("vault/vault.expected"), root.resolve("key-marker"))
        val original = paths.map { Files.readAllBytes(it) }
        val reads = E2EVaultKeys.protectedReads.get()
        val removals = E2EVaultKeys.removals.get()
        fun unchanged() { paths.forEachIndexed { index, path -> check(Files.readAllBytes(path).contentEquals(original[index])) } }
        fun overlay() = descendants(activity.window.decorView).filterIsInstance<AndroidRetirementOverlay>().singleOrNull()
        var completed: Result<VaultRetirementOutcome>? = null
        fun launch(id: String) {
            completed = null
            mainNow { activity.presentRetirement(id) { completed = it } }
            await { overlay() != null || completed != null }
            check(completed == null)
        }
        fun consent() {
            mainNow {
                val checkbox = descendants(overlay()!!).filterIsInstance<android.widget.CheckBox>().single()
                check(checkbox.isEnabled && !checkbox.isChecked)
                checkbox.performClick()
                check(checkbox.isChecked)
                check(descendants(overlay()!!).filterIsInstance<Button>().single {
                    it.text.toString() == "Remove wallet"
                }.isEnabled)
            }
            waitForIdleSync()
        }

        stage = "native retirement final checkbox and cancelled intent"
        launch("71".repeat(32))
        mainNow {
            val final = descendants(overlay()!!).filterIsInstance<Button>().single { it.text.toString() == "Remove wallet" }
            check(!final.isEnabled)
            final.performClick()
            check(AndroidVaultStorageGate.process.removalPending)
            check(activity.testAuth.dialog == null)
        }
        unchanged()
        capture(activity, report, "retirementConfirmPng")
        click(activity, "Keep wallet")
        await { completed != null && overlay() == null }
        check(completed!!.getOrThrow() == VaultRetirementOutcome.CANCELLED)
        unchanged()

        stage = "native retirement preconfirm background cancellation"
        launch("72".repeat(32)); consent()
        check(uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_HOME))
        await { !activity.hasWindowFocus() && completed != null && overlay() == null }
        check(completed!!.getOrThrow() == VaultRetirementOutcome.CANCELLED)
        unchanged()
        stage = "native retirement return after preconfirm cancellation"
        targetContext.startActivity(fixtureIntent()
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT))
        await { activity.hasWindowFocus() }

        stage = "native committed corrupt-vault retirement across Activity recreation"
        val entered = java.util.concurrent.CountDownLatch(1)
        val release = java.util.concurrent.CountDownLatch(1)
        activity.testKeys.beforeRemoval = {
            entered.countDown()
            check(release.await(10, java.util.concurrent.TimeUnit.SECONDS))
        }
        val monitor = addMonitor(E2EMainActivity::class.java.name, null, false)
        try {
            launch("73".repeat(32)); consent(); click(activity, "Remove wallet")
            check(entered.await(5, java.util.concurrent.TimeUnit.SECONDS))
            mainNow {
                check(activity.testAuth.dialog == null)
                check(AndroidVaultStorageGate.process.removalPending)
                check(runCatching { AndroidVaultStorageGate.process.reserveOwner() }.exceptionOrNull() is VaultFailure)
                activity.recreate()
            }
            activity = waitForMonitorWithTimeout(monitor, 8_000) as? E2EMainActivity ?: error("No replacement fixture Activity")
            currentActivity = activity
            mainNow {
                check(AndroidVaultStorageGate.process.removalPending)
                check(runCatching { AndroidVaultStorageGate.process.reserveRemoval() }.exceptionOrNull() is VaultFailure)
            }
        } finally {
            release.countDown()
            removeMonitor(monitor)
        }
        await { completed != null && !AndroidVaultStorageGate.process.removalPending }
        check(completed!!.getOrThrow() == VaultRetirementOutcome.REMOVED)
        check(paths.none { Files.exists(it, java.nio.file.LinkOption.NOFOLLOW_LINKS) })
        mainNow { repeat(2) {
            AndroidVaultRetirementRegistry.process.cancel("73".repeat(32)) { check(it.getOrThrow() == VaultRetirementStatus.REMOVED) }
        } }
        check(E2EVaultKeys.protectedReads.get() == reads)
        check(E2EVaultKeys.removals.get() == removals + 1)
        original.forEach { it.fill(0) }

        stage = "native healthy-vault retirement after fresh restoration"
        await { activity.hasWindowFocus() }
        mainNow { activity.beginRestore() }
        enterAndConfirm(activity); click(activity, "Protect vault"); allow(activity)
        await { activity.recoveryResult != null && !activity.nativeVault.isBusy }
        mainNow { activity.recoveryResult!!.getOrThrow() }
        launch("74".repeat(32))
        mainNow {
            AndroidVaultRetirementRegistry.process.cancel("73".repeat(32)) { check(it.getOrThrow() == VaultRetirementStatus.ABSENT) }
            check(overlay() != null && AndroidVaultStorageGate.process.removalPending)
        }
        consent(); click(activity, "Remove wallet")
        await { completed != null && overlay() == null && !AndroidVaultStorageGate.process.removalPending }
        check(completed!!.getOrThrow() == VaultRetirementOutcome.REMOVED)
        check(paths.none { Files.exists(it, java.nio.file.LinkOption.NOFOLLOW_LINKS) })
        check(E2EVaultKeys.protectedReads.get() == reads)
        check(E2EVaultKeys.removals.get() == removals + 2)
        report.putString("nativeRetirementCases", JSONObject()
            .put("schema", "seal.android-native-retirement.v1").put("syntheticOnly", true)
            .put("cases", org.json.JSONArray(listOf("nativeCheckbox", "cancel", "preconfirmBackground", "corruptVault", "committedActivityRecreation", "terminalReplay", "staleCancel", "healthyVault")))
            .put("protectedReadsBefore", reads).put("protectedReadsAfter", E2EVaultKeys.protectedReads.get())
            .put("verifiedRemovals", E2EVaultKeys.removals.get() - removals).put("preconfirmBytesUnchanged", true).toString())
        return activity
    }

    private fun verifyFlutterRetirement(initialActivity: E2EMainActivity, report: Bundle): E2EMainActivity {
        // Native component fixtures have completed removal. Start a fresh
        // Flutter engine once, then keep it for both complete product flows.
        stage = "Flutter retirement fresh empty bootstrap"
        val monitor = addMonitor(E2EMainActivity::class.java.name, null, false)
        val activity = try {
            mainNow { initialActivity.recreate() }
            waitForMonitorWithTimeout(monitor, 8_000) as? E2EMainActivity ?: error("No fresh fixture Activity")
        } finally { removeMonitor(monitor) }
        currentActivity = activity
        await { activity.hasWindowFocus() }
        awaitFlutter("Create a wallet")
        val paths = listOf(activity.testRoot.resolve("vault/vault.bin"),
            activity.testRoot.resolve("vault/vault.expected"), activity.testRoot.resolve("key-marker"))
        val removals = E2EVaultKeys.removals.get()
        var protectedReadDelta = 0
        var emptyInventories = 0
        fun restore() {
            verifyAppNavigation(activity)
            enterAndConfirm(activity)
            click(activity, "Protect vault"); allow(activity)
            awaitLockedHome()
            mainNow { check(activity.lastInventoryState == VaultInventoryState.LOCKED) }
        }
        fun openFinal() {
            clickFlutter("Remove wallet from this phone")
            awaitFlutter("Keep access before removal")
            mainNow { check(descendants(activity.window.decorView).none { it is AndroidRetirementOverlay }) }
            clickFlutter("Review removal on this phone")
            await { descendants(activity.window.decorView).any { it is AndroidRetirementOverlay } }
        }
        fun remove() {
            val reads = E2EVaultKeys.protectedReads.get()
            mainNow {
                val overlay = descendants(activity.window.decorView).filterIsInstance<AndroidRetirementOverlay>().single()
                val checkbox = descendants(overlay).filterIsInstance<android.widget.CheckBox>().single()
                check(checkbox.isEnabled && !checkbox.isChecked)
                checkbox.performClick(); check(checkbox.isChecked)
            }
            click(activity, "Remove wallet")
            awaitFlutter("Wallet removed from this phone. Any other copies are unchanged.")
            awaitFlutter("Create a wallet")
            mainNow {
                check(activity.lastInventoryState == VaultInventoryState.EMPTY)
                check(!AndroidVaultStorageGate.process.removalPending)
                check(descendants(activity.window.decorView).none { it is AndroidRetirementOverlay })
                check(activity.testAuth.dialog == null)
            }
            check(paths.none { Files.exists(it, java.nio.file.LinkOption.NOFOLLOW_LINKS) })
            protectedReadDelta += E2EVaultKeys.protectedReads.get() - reads
            emptyInventories++
        }

        restore()
        openFlutterSecurity(); awaitFlutter("Vault protected")
        stage = "Flutter healthy retirement cancellation"
        val original = paths.map { Files.readAllBytes(it) }
        openFinal(); click(activity, "Keep wallet")
        awaitFlutter("Removal cancelled. Your wallet has not been removed by this attempt.")
        paths.forEachIndexed { index, path -> check(Files.readAllBytes(path).contentEquals(original[index])) }
        original.forEach { it.fill(0) }
        clickFlutter("Keep wallet"); awaitFlutter("Vault protected")

        stage = "Flutter corrupt-vault retirement and semantic-fault clearing"
        val ciphertext = Files.readAllBytes(paths[0])
        ciphertext[ciphertext.lastIndex] = (ciphertext.last().toInt() xor 1).toByte()
        Files.write(paths[0], ciphertext); ciphertext.fill(0)
        clickFlutter("View recovery words")
        clickFlutter("I am in a private place and will keep these words secret")
        clickFlutter("Authenticate to view words"); allow(activity)
        awaitFlutter("Vault data could not be validated")
        check(flutterNode("Inspect storage again") == null)
        openFinal(); remove()

        stage = "Flutter fresh restoration after exact removed receipt and empty proof"
        restore()
        openFlutterSecurity(); awaitFlutter("Vault protected")
        stage = "Flutter healthy-vault retirement and fresh empty proof"
        openFinal(); remove()
        check(protectedReadDelta == 0 && emptyInventories == 2)
        check(E2EVaultKeys.removals.get() == removals + 2)
        report.putString("flutterRetirementCases", JSONObject()
            .put("schema", "seal.android-retirement-app.v1").put("syntheticOnly", true)
            .put("cases", org.json.JSONArray(listOf("cancelledHealthy", "corruptVault", "freshEmptyAfterRemoval", "freshRestore", "healthyVault", "nativeConfirmation", "noProtectedReadDuringRemoval")))
            .put("verifiedRemovals", 2).put("freshEmptyInventories", emptyInventories)
            .put("protectedReadsDuringRemoval", protectedReadDelta).put("preconfirmBytesUnchanged", true).toString())
        return activity
    }

    private fun verifyAppNavigation(activity: E2EMainActivity) {
        stage = "Flutter bootstrap and preparation"
        clickFlutter("Create a wallet")
        for (title in listOf("Use a dedicated phone", "Install current OS updates", "Turn off radios", "Prepare a private space")) {
            clickFlutter(title)
        }
        clickFlutter("Check device protection")
        clickFlutter(listOf("Inspect protection", "Check again"))
        stage = "Flutter creation launch and native cancellation"
        clickFlutter("Create wallet")
        await { descendants(activity.window.decorView).any { it is AndroidRecoveryOverlay } }
        click(activity, "Cancel")
        awaitFlutter("Vault setup cancelled.")
        stage = "Flutter restoration launch"
        clickFlutter("Use a recovery phrase instead")
        await { descendants(activity.window.decorView).any { it is AndroidRecoveryOverlay } }
    }

    private fun verifyAccountNavigation(activity: E2EMainActivity, report: Bundle) {
        stage = "Flutter viewing-key acknowledgement and denied authentication"
        clickFlutter("Show account QR")
        awaitFlutter("Share account viewing access")
        clickFlutter("I understand this shares viewing access")
        clickFlutter("Reveal account QR")
        await { activity.testAuth.dialog?.isShowing == true }
        mainNow { activity.testAuth.dialog!!.getButton(android.content.DialogInterface.BUTTON_NEGATIVE).performClick() }
        awaitFlutter("Authentication was cancelled. Reveal the account only when you are ready.")
        check(flutterNode("Scan with Vizor") == null)
        stage = "Flutter protected account QR display"
        clickFlutter("I understand this shares viewing access")
        clickFlutter("Reveal account QR")
        allow(activity)
        awaitFlutter("Scan with Vizor")
        clickFlutter("Pause QR")
        awaitFlutter("Play QR")
        // Only this excluded test target, after restoring the fixed public
        // fixture, permits screenshots of its actual Flutter QR surface.
        mainNow { activity.window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
        try {
            for (index in 1..2) {
                val label = "Account QR frame $index of 2. Scan with Vizor."
                if (flutterNode(label) == null) clickFlutter("Next frame")
                scrollFlutterToTop()
                awaitFlutter(label)
                Thread.sleep(150)
                val screen = publicScreenshot(qrPrefix = "ur:bytes/$index-2/")
                try {
                    check(screen.width in 1..4096 && screen.height in 1..4096)
                    val output = ByteArrayOutputStream()
                    check(screen.compress(Bitmap.CompressFormat.PNG, 100, output))
                    val bytes = output.toByteArray()
                    check(bytes.size in 1..8 * 1024 * 1024)
                    // Separate bounded status packets avoid Binder's aggregate
                    // result limit without dropping or downscaling QR pixels.
                    val parts = Base64.encodeToString(bytes, Base64.NO_WRAP).chunked(32 * 1024)
                    check(parts.size in 1..384)
                    parts.forEachIndexed { part, value ->
                        sendStatus(2, Bundle().apply {
                            putString("accountQr${index}Part", "$part/${parts.size}:$value")
                        })
                    }
                } finally { screen.recycle() }
            }
        } finally {
            mainNow { activity.window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
        }
        clickFlutter("Hide account QR")
        awaitLockedHome()
        // A second fresh protected reveal must succeed. A stale-id hide could
        // otherwise return absent while the first native display stays busy.
        clickFlutter("Show account QR")
        clickFlutter("I understand this shares viewing access")
        clickFlutter("Reveal account QR")
        allow(activity)
        awaitFlutter("Scan with Vizor")
        clickFlutter("Hide account QR")
        awaitLockedHome()
        report.putBoolean("flutterAccountFlow", true)
    }

    private fun flutterNode(label: String, action: Boolean = false): AccessibilityNodeInfo? {
        val root = uiAutomation.rootInActiveWindow ?: return null
        fun matches(node: AccessibilityNodeInfo): Boolean {
            if (node.text?.toString() == label) return true
            val description = node.contentDescription?.toString() ?: return false
            // Android joins a Flutter label and its semantic state with a comma.
            return description.lineSequence().any { it == label } || description.startsWith("$label, ")
        }
        fun hasAction(node: AccessibilityNodeInfo): Boolean {
            var target: AccessibilityNodeInfo? = node
            while (target != null) {
                if (target.isVisibleToUser && target.isEnabled && target.isClickable) return true
                target = target.parent
            }
            return false
        }
        fun visit(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
            // Headings and tabs may share a label. Actions must select an
            // enabled clickable target rather than the first matching heading.
            if (matches(node) && (!action || hasAction(node))) return node
            repeat(node.childCount) { node.getChild(it)?.let { child -> visit(child)?.let { found -> return found } } }
            return null
        }
        return visit(root)
    }

    private fun verifyRequestNavigation(activity: E2EMainActivity, report: Bundle) {
        if (linkedTex) {
            verifyLinkedTexRequestNavigation(activity, report)
            return
        }
        if (mixedPool) {
            verifyMixedPoolRequestNavigation(activity, report)
            return
        }
        if (independentBatch) {
            verifyIndependentBatchRequestNavigation(activity, report)
            return
        }
        if (multipleRecipient) {
            verifyMultipleRecipientRequestNavigation(activity, report)
            return
        }
        val expected = targetContext.assets.open("native-vault/review.json").use {
            JSONObject(it.readBytes().toString(Charsets.UTF_8))
        }
        val external = expected.getJSONObject("external")
        scrollFlutterToTop()
        clickFlutter("Scan request")
        awaitFlutter("Review before you sign")
        repeat(2) { index ->
            stage = "Flutter protected request ${index + 1}"
            clickFlutter("Start scan")
            allow(activity)
            awaitFlutter("Review payment")
            await { activity.requestCaptures.snapshot().length() == index + 1 &&
                activity.requestCaptures.snapshot().getJSONObject(index).has("final") }
            verifyTransactionValueFlow(expected, listOf(external))
            check(flutterNode("Signed") == null)
            if (index == 0) {
                clickFlutter("Close request")
                awaitLockedHome()
                check(flutterNode("Review payment") == null && flutterNode("From Account 0") == null)
                scrollFlutterToTop()
                clickFlutter("Scan request")
                awaitFlutter("Review before you sign")
            } else {
                stage = "Flutter deliberate approval and fresh native authentication"
                holdFlutterApproval()
                allow(activity)
                awaitFlutter("Signed response")
                scrollFlutterToTop()
                awaitFlutter("Signed response QR frame 1 of 1. Scan with Vizor.")
                val signed = activity.signedFixtureResponse ?: error("No fresh app signing response")
                check(signed.size in 1..1536)
                report.putString("flutterSignedResponseHex", hex(signed))
                signed.fill(0)
                activity.signedFixtureResponse = null
                // The excluded public-fixture lane alone can capture QR pixels.
                recordResponseStatusBarAppearance(activity, report, "Ordinary", "BeforeCapture")
                report.putBoolean("flutterOrdinaryResponseStatusContrastRequired", true)
                mainNow { activity.window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
                try {
                    recordResponseStatusBarAppearance(activity, report, "Ordinary", "DuringCapture")
                    Thread.sleep(150)
                    val screen = publicScreenshot(qrPrefix = "ur:bytes/", checkStatusContrast = true)
                    report.putBoolean("flutterOrdinaryResponseStatusContrastPassed", true)
                    try {
                        check(screen.width in 1..4096 && screen.height in 1..4096)
                        val output = ByteArrayOutputStream()
                        check(screen.compress(Bitmap.CompressFormat.PNG, 100, output))
                        val bytes = output.toByteArray()
                        check(bytes.size in 1..8 * 1024 * 1024)
                        val parts = Base64.encodeToString(bytes, Base64.NO_WRAP).chunked(32 * 1024)
                        check(parts.size in 1..384)
                        parts.forEachIndexed { part, value -> sendStatus(2, Bundle().apply {
                            putString("signedResponseQr1Part", "$part/${parts.size}:$value")
                        }) }
                    } finally { screen.recycle() }
                } finally {
                    mainNow { activity.window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
                    recordResponseStatusBarAppearance(activity, report, "Ordinary", "AfterCapture")
                }
                clickFlutter("Vizor scanned it")
                awaitFlutter("Signed locally")
                check(flutterNode("Signed response QR frame 1 of 1. Scan with Vizor.") == null)
                clickFlutter("Back to home")
                awaitLockedHome()
                report.putBoolean("flutterSigningFlow", true)
            }
        }
        val captures = activity.requestCaptures.snapshot()
        check(captures.length() == 2 && captures.getJSONObject(0).getString("handle") !=
            captures.getJSONObject(1).getString("handle"))
        report.putString("flutterReviewCaptures", captures.toString())
        report.putBoolean("flutterReviewFlow", true)
    }

    private fun verifyLinkedTexRequestNavigation(activity: E2EMainActivity, report: Bundle) {
        verifyLinkedTexAccountConnection(activity, report)
        val expected = targetContext.assets.open("linked-tex-native-vault/review.json").use {
            JSONObject(it.readBytes().toString(Charsets.UTF_8))
        }
        val manifest = targetContext.assets.open("linked-tex-native-vault/manifest.json").use {
            JSONObject(it.readBytes().toString(Charsets.UTF_8))
        }
        check(manifest.getString("profile") == "linked_tex_v1")
        scrollFlutterToTop()
        clickFlutter("Scan request")
        awaitFlutter("Review before you sign")
        clickFlutter("TEX payment")
        clickFlutter("Start scan")
        allow(activity)
        awaitFlutter("Review TEX payment")
        await { activity.requestCaptures.snapshot().length() == 1 &&
            activity.requestCaptures.snapshot().getJSONObject(0).has("final") }
        val final = activity.requestCaptures.snapshot().getJSONObject(0).getJSONObject("final")
        check(final.getString("profile") == "linked_tex_v1")
        val actual = final.getJSONObject("review")
        for (field in expected.keys()) check(actual.get(field).toString() == expected.get(field).toString())
        check(actual.length() == expected.length())
        val bindings = manifest.getJSONObject("bindings")
        check(final.getString("linkedDigest") == bindings.getString("linked_digest"))
        check(final.getString("reviewHash") == bindings.getString("review_hash"))
        for (label in listOf(
            "2 linked transactions", "This payment is public", "One payment, two transactions",
            "1. Fund temporary address", "Ironwood input, ${amount(expected.getLong("funding_input_zat"))}",
            "Temporary output, ${amount(expected.getLong("ephemeral_value_zat"))}",
            "Funding fee, ${amount(expected.getLong("funding_fee_zat"))}",
            "Shielded change, ${amount(expected.getLong("shielded_change_zat"))}",
            "2. Pay TEX recipient", "Temporary input, ${amount(expected.getLong("ephemeral_value_zat"))}",
            "Recipient receives, ${amount(expected.getLong("recipient_value_zat"))}",
            "Payment fee, ${amount(expected.getLong("payment_fee_zat"))}",
            "TEX recipient, ${expected.getString("recipient_tex_address")}",
            "Combined network fees, ${amount(expected.getLong("funding_fee_zat") + expected.getLong("payment_fee_zat"))}",
            "Total leaving Account\u00A00, ${amount(expected.getLong("total_debit_zat"))}",
        )) revealFlutter(label)
        clickFlutter("Technical bindings")
        revealFlutter("Expiry height, ${expected.getLong("expiry_height")}")
        stage = "Flutter linked-TEX deliberate approval"
        holdFlutterApproval()
        allow(activity)
        awaitFlutter("Signed response")
        revealFlutter("2 linked signed transactions")
        captureExpandedResponseQr(activity, report, "LinkedTex")
        val signed = activity.signedFixtureResponse ?: error("No fresh linked-TEX response")
        check(signed.size in 1..1536)
        report.putString("flutterLinkedTexResponseHex", hex(signed))
        signed.fill(0); activity.signedFixtureResponse = null
        clickFlutter("Vizor scanned it")
        awaitFlutter("Signed locally")
        clickFlutter("Back to home")
        awaitLockedHome()
        report.putBoolean("flutterLinkedTexFlow", true)
    }

    private fun verifyLinkedTexAccountConnection(activity: E2EMainActivity, report: Bundle) {
        stage = "Flutter deliberate TEX account extension reveal"
        scrollFlutterToTop()
        clickFlutter("Show account QR")
        clickFlutter("Connect linked TEX payments")
        clickFlutter("I understand this shares a correlatable public key")
        clickFlutter("Reveal TEX connection QR")
        await { activity.testAuth.dialog?.isShowing == true }
        mainNow { activity.testAuth.dialog!!.getButton(android.content.DialogInterface.BUTTON_NEGATIVE).performClick() }
        awaitFlutter("Authentication was cancelled. Reveal the account only when you are ready.")
        clickFlutter("I understand this shares a correlatable public key")
        clickFlutter("Reveal TEX connection QR")
        allow(activity)
        scrollFlutterToTop()
        awaitFlutter("TEX connection QR frame 1 of 1. Scan with Vizor.")
        mainNow { activity.window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
        try {
            val screen = publicScreenshot(qrPrefix = "ur:bytes/")
            try {
                val output = ByteArrayOutputStream()
                check(screen.compress(Bitmap.CompressFormat.PNG, 100, output))
                val pixels = output.toByteArray()
                check(pixels.size in 1..8 * 1024 * 1024)
                val packets = Base64.encodeToString(pixels, Base64.NO_WRAP).chunked(32 * 1024)
                check(packets.size in 1..384)
                packets.forEachIndexed { index, value -> sendStatus(2, Bundle().apply {
                    putString("linkedTexAccountQr1Part", "$index/${packets.size}:$value")
                }) }
            } finally { screen.recycle() }
        } finally { mainNow { activity.window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) } }
        clickFlutter("Hide TEX connection QR")
        awaitLockedHome()
        report.putBoolean("flutterLinkedTexAccountRevealFlow", true)
    }

    private fun verifyMixedPoolRequestNavigation(activity: E2EMainActivity, report: Bundle) {
        val expected = targetContext.assets.open("native-vault-mixed-pool/review.json").use {
            JSONObject(it.readBytes().toString(Charsets.UTF_8))
        }
        val manifest = targetContext.assets.open("native-vault-mixed-pool/manifest.json").use {
            JSONObject(it.readBytes().toString(Charsets.UTF_8))
        }
        check(manifest.getString("profile") == "mixed_pool_v1")
        val inputs = expected.getJSONArray("inputs")
        val orchard = (0 until inputs.length()).map { inputs.getJSONObject(it) }
            .single { it.getString("pool") == "orchard" }
        val ironwood = (0 until inputs.length()).map { inputs.getJSONObject(it) }
            .single { it.getString("pool") == "ironwood" }
        val external = expected.getJSONObject("external")
        val change = expected.getJSONObject("change")

        scrollFlutterToTop()
        clickFlutter("Scan request")
        awaitFlutter("Review before you sign")
        clickFlutter("Mixed-pool transaction")
        clickFlutter("Start scan")
        allow(activity)
        awaitFlutter("Review mixed-pool payment")
        await { activity.requestCaptures.snapshot().length() == 1 &&
            activity.requestCaptures.snapshot().getJSONObject(0).has("final") }
        val final = activity.requestCaptures.snapshot().getJSONObject(0).getJSONObject("final")
        check(final.getString("profile") == manifest.getString("profile"))
        val actual = final.getJSONObject("review")
        val actualInputs = actual.getJSONArray("inputs")
        val actualOrchard = (0 until actualInputs.length()).map { actualInputs.getJSONObject(it) }
            .single { it.getString("pool") == "orchard" }
        val actualIronwood = (0 until actualInputs.length()).map { actualInputs.getJSONObject(it) }
            .single { it.getString("pool") == "ironwood" }
        check(actualOrchard.getLong("value_zat") == orchard.getLong("value_zat"))
        check(actualIronwood.getLong("value_zat") == ironwood.getLong("value_zat"))
        for (field in listOf(
            "orchard_value_balance_zat",
            "ironwood_value_balance_zat",
            "recipient_zat",
            "fee_zat",
            "total_debit_zat",
            "expiry_height",
        )) check(actual.getLong(field) == expected.getLong(field))
        check(actual.getJSONObject("external").getLong("amount_zat") == external.getLong("amount_zat"))
        check(actual.getJSONObject("external").getString("address") == external.getString("address"))
        check(actual.getJSONObject("change").getLong("amount_zat") == change.getLong("amount_zat"))
        check(actual.getJSONObject("change").getString("address") == change.getString("address"))
        val bindings = manifest.getJSONObject("bindings")
        check(final.getString("requestDigest") == bindings.getString("request_digest"))
        check(final.getString("reviewHash") == bindings.getString("review_hash"))
        check(final.getString("effectHash") == bindings.getString("effect_hash"))

        for (label in listOf(
            "Cross-pool amounts are public",
            "Orchard input, ${amount(orchard.getLong("value_zat"))}",
            "Ironwood input, ${amount(ironwood.getLong("value_zat"))}",
            "Selected input, ${amount(orchard.getLong("value_zat") + ironwood.getLong("value_zat"))}",
            "Recipient receives",
            amount(expected.getLong("recipient_zat")),
            "Recipient output · Ironwood",
            "Recipient address, ${external.getString("address")}",
            "Network fee, ${amount(expected.getLong("fee_zat"))}",
            "Change retained, ${amount(change.getLong("amount_zat"))}",
            "Change address, ${change.getString("address")}",
            "Total leaving Account 0, ${amount(expected.getLong("total_debit_zat"))}",
        )) revealFlutter(label)
        clickFlutter("Pool balance details")
        for (label in listOf(
            "Orchard · Net out",
            "+${amount(expected.getLong("orchard_value_balance_zat"))}",
            "Ironwood · Net in",
            "−${amount(-expected.getLong("ironwood_value_balance_zat"))}",
        )) revealFlutter(label)
        clickFlutter("Request details")
        revealFlutter("Expiry height, ${expected.getLong("expiry_height")}")

        stage = "Flutter mixed-pool deliberate approval"
        holdFlutterApproval()
        allow(activity)
        awaitFlutter("Signed response")
        captureExpandedResponseQr(activity, report, "MixedPool")
        val signed = activity.signedFixtureResponse ?: error("No fresh mixed-pool response")
        check(signed.size in 1..1536)
        report.putString("flutterMixedPoolResponseHex", hex(signed))
        signed.fill(0)
        activity.signedFixtureResponse = null
        clickFlutter("Vizor scanned it")
        awaitFlutter("Signed locally")
        check(flutterNode("Vizor scanned it") == null)
        clickFlutter("Back to home")
        awaitLockedHome()
        report.putBoolean("flutterMixedPoolFlow", true)
    }

    private fun amount(value: Long) = "%d.%08d ZEC".format(
        java.util.Locale.ROOT,
        value / 100_000_000,
        value % 100_000_000,
    )

    private fun verifyTransactionValueFlow(
        expected: JSONObject,
        recipients: List<JSONObject>,
        sharedFields: Boolean = true,
        includeDecisionTotal: Boolean = true,
    ) {
        check(expected.getString("pool") == "ironwood")
        val inputs = expected.getJSONArray("inputs")
        var inputTotal = 0L
        repeat(inputs.length()) {
            inputTotal += inputs.getJSONObject(it).getLong("value_zat")
        }
        if (sharedFields) {
            revealFlutter(
                "From Account 0, selected input ${amount(inputTotal)}, input pool Ironwood",
            )
        }
        recipients.forEachIndexed { index, recipient ->
            val role = if (recipients.size == 1) "To recipient" else "Recipient ${index + 1}"
            val summary = "$role, ${amount(recipient.getLong("amount_zat"))}"
            revealFlutter(summary)
            if (recipients.size > 1 && index > 0) clickFlutter(summary)
            if (sharedFields && index == 0) revealFlutter("Recipient output · Ironwood")
            revealFlutter("Recipient address, ${recipient.getString("address")}")
        }
        if (sharedFields) revealFlutter("Network fee, ${amount(expected.getLong("fee_zat"))}")
        val change = expected.getJSONObject("change")
        revealFlutter(
            "Change retained, ${amount(change.getLong("amount_zat"))}, " +
                "Returns to Account 0, change pool Ironwood, address ${change.getString("address")}",
        )
        if (sharedFields) {
            revealFlutter("Expiry height")
            revealFlutter(expected.getLong("expiry_height").toString())
        }
        if (includeDecisionTotal) {
            revealFlutter("Total leaving Account 0")
            val recipientTotal = recipients.sumOf { it.getLong("amount_zat") }
            revealFlutter(amount(recipientTotal + expected.getLong("fee_zat")))
        }
    }

    private fun verifyMultipleRecipientRequestNavigation(activity: E2EMainActivity, report: Bundle) {
        val expected = targetContext.assets.open("multiple-recipient-native-vault/review.json").use {
            JSONObject(it.readBytes().toString(Charsets.UTF_8))
        }
        scrollFlutterToTop()
        clickFlutter("Scan request")
        awaitFlutter("Review before you sign")
        clickFlutter("Multiple recipients")
        clickFlutter("Start scan")
        allow(activity)
        awaitFlutter("Review recipients")
        await { activity.requestCaptures.snapshot().length() == 1 &&
            activity.requestCaptures.snapshot().getJSONObject(0).has("final") }
        val recipients = expected.getJSONArray("recipients")
        verifyTransactionValueFlow(
            expected,
            List(recipients.length()) { recipients.getJSONObject(it) },
        )
        stage = "Flutter multiple-recipient deliberate approval"
        holdFlutterApproval()
        allow(activity)
        awaitFlutter("Signed response")
        captureExpandedResponseQr(activity, report, "MultipleRecipient")
        val signed = activity.signedFixtureResponse ?: error("No fresh multiple-recipient response")
        check(signed.size in 1..1536)
        report.putString("flutterMultipleRecipientResponseHex", hex(signed))
        signed.fill(0)
        activity.signedFixtureResponse = null
        clickFlutter("Vizor scanned it")
        awaitFlutter("Signed locally")
        clickFlutter("Back to home")
        awaitLockedHome()
    }

    private fun verifyIndependentBatchRequestNavigation(activity: E2EMainActivity, report: Bundle) {
        val expected = targetContext.assets.open("independent-batch-native-vault/review.json").use {
            JSONObject(it.readBytes().toString(Charsets.UTF_8))
        }
        scrollFlutterToTop()
        clickFlutter("Scan request")
        awaitFlutter("Review before you sign")
        clickFlutter("Multiple transactions")
        clickFlutter("Start scan")
        allow(activity)
        awaitFlutter("Review transactions")
        await { activity.requestCaptures.snapshot().length() == 1 &&
            activity.requestCaptures.snapshot().getJSONObject(0).has("final") }
        for (label in listOf(
            "Total leaving Account 0", amount(expected.getLong("total_debit_zat")),
            "Recipients receive", amount(expected.getLong("total_recipient_zat")),
            "Network fees", amount(expected.getLong("total_fee_zat")),
            "3 independent transactions",
        )) revealFlutter(label)
        val items = expected.getJSONArray("items")
        repeat(items.length()) { index ->
            revealFlutter("Transaction ${index + 1}")
            verifyTransactionValueFlow(
                items.getJSONObject(index).getJSONObject("review"),
                listOf(items.getJSONObject(index).getJSONObject("review").getJSONObject("external")),
                sharedFields = index == 0,
                includeDecisionTotal = false,
            )
        }
        stage = "Flutter independent-batch deliberate approval"
        holdFlutterApproval()
        allow(activity)
        awaitFlutter("Signed response")
        captureExpandedResponseQr(activity, report, "IndependentBatch")
        val signed = activity.signedFixtureResponse ?: error("No fresh independent-batch response")
        check(signed.size in 1..1536)
        report.putString("flutterIndependentBatchResponseHex", hex(signed))
        signed.fill(0)
        activity.signedFixtureResponse = null
        clickFlutter("Vizor scanned it")
        awaitFlutter("Signed locally")
        clickFlutter("Back to home")
        awaitLockedHome()
    }

    private fun captureExpandedResponseQr(activity: E2EMainActivity, report: Bundle, profile: String) {
        scrollFlutterToTop()
        await { currentResponseQrPosition() != null }
        val total = currentResponseQrPosition()?.second ?: error("Missing signed response QR frame count")
        check(total in 1..6)
        if (total > 1) {
            clickFlutter("Pause QR")
            repeat(total) {
                if (currentResponseQrPosition()?.first == 1) return@repeat
                clickFlutter("Next frame")
                Thread.sleep(100)
            }
            check(currentResponseQrPosition() == (1 to total))
        }
        recordResponseStatusBarAppearance(activity, report, profile, "BeforeCapture")
        report.putBoolean("flutter${profile}ResponseStatusContrastRequired", true)
        mainNow { activity.window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
        try {
            recordResponseStatusBarAppearance(activity, report, profile, "DuringCapture")
            for (index in 1..total) {
                awaitFlutter("Signed response QR frame $index of $total. Scan with Vizor.")
                Thread.sleep(100)
                val screen = publicScreenshot(qrPrefix = "ur:bytes/", checkStatusContrast = true)
                try {
                    val output = ByteArrayOutputStream()
                    check(screen.compress(Bitmap.CompressFormat.PNG, 100, output))
                    val bytes = output.toByteArray()
                    check(bytes.size in 1..8 * 1024 * 1024)
                    val parts = Base64.encodeToString(bytes, Base64.NO_WRAP).chunked(32 * 1024)
                    check(parts.size in 1..384)
                    parts.forEachIndexed { part, value -> sendStatus(2, Bundle().apply {
                        putString("expandedResponseQr${index}Part", "$part/${parts.size}:$value")
                    }) }
                } finally { screen.recycle() }
                if (index < total) {
                    clickFlutter("Next frame")
                    await { currentResponseQrPosition()?.first == index + 1 }
                }
            }
            report.putBoolean("flutter${profile}ResponseStatusContrastPassed", true)
        } finally {
            mainNow { activity.window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
            recordResponseStatusBarAppearance(activity, report, profile, "AfterCapture")
        }
        report.putInt("expandedResponseFrameCount", total)
    }

    private fun currentResponseQrPosition(): Pair<Int, Int>? {
        val labelPattern = Regex(
            "Signed response QR frame ([1-9][0-9]?) of ([1-9][0-9]?)\\. Scan with Vizor\\.",
        )
        val root = uiAutomation.rootInActiveWindow ?: return null
        fun visit(node: AccessibilityNodeInfo): Pair<Int, Int>? {
            val values = listOfNotNull(node.text?.toString(), node.contentDescription?.toString())
            for (value in values) {
                for (line in value.lineSequence()) {
                    val match = labelPattern.matchEntire(line) ?: continue
                    return match.groupValues[1].toInt() to match.groupValues[2].toInt()
                }
            }
            repeat(node.childCount) {
                node.getChild(it)?.let { child -> visit(child)?.let { found -> return found } }
            }
            return null
        }
        return visit(root)
    }

    private fun recordResponseStatusBarAppearance(activity: E2EMainActivity, report: Bundle, profile: String, phase: String) {
        mainNow {
            val dark = activity.resources.configuration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK ==
                android.content.res.Configuration.UI_MODE_NIGHT_YES
            report.putBoolean("flutter${profile}ResponseExpectedLightStatusBars", !dark)
            report.putBoolean("flutter${profile}Response${phase}LightStatusBars",
                androidx.core.view.WindowInsetsControllerCompat(activity.window, activity.window.decorView)
                    .isAppearanceLightStatusBars)
        }
    }

    private fun revealFlutter(label: String) {
        stage = "Flutter review field: $label"
        repeat(40) {
            if (flutterNode(label)?.isVisibleToUser == true) return
            if (!scrollFlutterForward()) error("Review field unavailable")
            Thread.sleep(150)
        }
        error("Review field deadline exceeded")
    }

    private fun verifyAddressNavigation(activity: E2EMainActivity, report: Bundle) {
        val cases = targetContext.assets.open("native-vault/receive-addresses.json").use {
            JSONObject(it.readBytes().toString(Charsets.UTF_8)).getJSONArray("cases")
        }
        val names = listOf("rotated_external", "rotated_external", "internal_change", "other_account")
        for ((index, name) in names.withIndex()) {
            scrollFlutterToTop()
            clickFlutter("Check receive address")
            awaitFlutter("Check a receiving address")
            clickFlutter("Scan address")
            if (index == 0) {
                stage = "Flutter receive-address denied authentication"
                await { activity.testAuth.dialog?.isShowing == true }
                mainNow { activity.testAuth.dialog!!.getButton(android.content.DialogInterface.BUTTON_NEGATIVE).performClick() }
                awaitFlutter("Authentication was cancelled. Start a new scan when you are ready.")
                check(flutterNode("This address belongs to Account\u00a00") == null)
                clickFlutter("Close address check")
            } else {
                stage = "Flutter receive-address ownership $name"
                allow(activity)
                val title = when (name) {
                    "rotated_external" -> "This address belongs to Account\u00a00"
                    "internal_change" -> "This is a change address"
                    else -> "Not from this wallet"
                }
                awaitFlutter(title)
                mainNow {
                    val dark = activity.resources.configuration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK ==
                        android.content.res.Configuration.UI_MODE_NIGHT_YES
                    check(androidx.core.view.WindowInsetsControllerCompat(activity.window, activity.window.decorView)
                        .isAppearanceLightStatusBars == !dark)
                }
                val item = (0 until cases.length()).map { cases.getJSONObject(it) }.single { it.getString("name") == name }
                revealFlutter(item.getString("address"))
                for (fact in listOf("Wallet account", "Account\u00a00", "Wallet network", "Zcash testnet", "Shielded pool", "Orchard")) revealFlutter(fact)
                if (index != 1) check(flutterNode("This address belongs to Account\u00a00") == null)
                mainNow { activity.window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
                try {
                    // Wait for the excluded test window's public-fixture
                    // capture permission to reach the compositor.
                    Thread.sleep(200)
                    val screen = publicScreenshot(checkStatusContrast = true)
                    try {
                        val colors = mutableSetOf<Int>()
                        var samples = 0
                        var visible = 0
                        for (y in screen.height / 6 until screen.height * 5 / 6 step maxOf(1, screen.height / 80)) {
                            for (x in 0 until screen.width step maxOf(1, screen.width / 40)) {
                                val color = screen.getPixel(x, y) and 0x00ffffff
                                colors.add(color)
                                samples++
                                if (color != 0) visible++
                            }
                        }
                        check(colors.size >= 8 && visible > samples / 2)
                        val output = ByteArrayOutputStream()
                        check(screen.compress(Bitmap.CompressFormat.PNG, 100, output))
                        val bytes = output.toByteArray()
                        check(bytes.size in 1..8 * 1024 * 1024)
                        val parts = Base64.encodeToString(bytes, Base64.NO_WRAP).chunked(32 * 1024)
                        check(parts.size in 1..384)
                        parts.forEachIndexed { part, value -> sendStatus(2, Bundle().apply {
                            putString("addressResult${index}Part", "$part/${parts.size}:$value")
                        }) }
                    } finally { screen.recycle() }
                } finally { mainNow { activity.window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) } }
                clickFlutter("Hide and return home")
            }
            awaitLockedHome()
            check(flutterNode("Checked address") == null)
            mainNow { check(!activity.nativeVault.isBusy && !activity.nativeVault.hasCleanupFault) }
        }
        report.putString("flutterAddressCaptures", activity.addressCaptures.snapshot().toString())
        report.putBoolean("flutterAddressFlow", true)
    }

    private fun verifyPhraseNavigation(activity: E2EMainActivity, report: Bundle) {
        stage = "Flutter phrase warning and denied authentication"
        openFlutterSecurity()
        awaitFlutter("Vault protected")
        clickFlutter("View recovery words")
        awaitFlutter("View in private")
        mainNow {
            check(descendants(activity.window.decorView).none { it is AndroidPhraseOverlay })
            check(activity.testAuth.dialog == null)
        }
        fun launch() {
            clickFlutter("I am in a private place and will keep these words secret")
            clickFlutter("Authenticate to view words")
        }
        launch()
        await { activity.testAuth.dialog?.isShowing == true }
        mainNow { activity.testAuth.dialog!!.getButton(android.content.DialogInterface.BUTTON_NEGATIVE).performClick() }
        awaitFlutter("Device authentication was denied. Your recovery words were not shown.")
        mainNow { check(!activity.nativeVault.isBusy && descendants(activity.window.decorView).none { it is AndroidPhraseOverlay }) }

        fun currentOverlay(): AndroidPhraseOverlay = descendants(activity.window.decorView).filterIsInstance<AndroidPhraseOverlay>().single()
        fun assertPage(page: Int) {
            await {
                val overlay = currentOverlay()
                descendants(overlay).filterIsInstance<android.widget.TextView>().any { it.text.toString() == "Words ${page * 6 + 1}–${page * 6 + 6} of 24" }
            }
            mainNow {
                val entries = descendants(currentOverlay()).map { it.createAccessibilityNodeInfo() }
                    .filter { it.contentDescription?.startsWith("Recovery word ") == true }.toList()
                check(entries.size == 6)
                entries.forEachIndexed { offset, info ->
                    val position = page * 6 + offset
                    check(info.contentDescription.toString() == "Recovery word ${position + 1}")
                    check(info.text.toString() == if (position == 23) "art" else "abandon")
                }
                check(activity.window.attributes.flags and android.view.WindowManager.LayoutParams.FLAG_SECURE != 0)
            }
        }

        stage = "Flutter native phrase pages and acknowledged hide"
        launch(); allow(activity)
        await { descendants(activity.window.decorView).filterIsInstance<android.widget.TextView>().any { it.text.toString() == "Your recovery words" } }
        repeat(4) { page ->
            assertPage(page)
            if (page == 0) {
                mainNow { activity.window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
                try {
                    Thread.sleep(200)
                    val screen = publicScreenshot(checkStatusContrast = true)
                    try {
                        val output = ByteArrayOutputStream()
                        check(screen.compress(Bitmap.CompressFormat.PNG, 100, output))
                        val bytes = output.toByteArray()
                        check(bytes.size in 1..8 * 1024 * 1024)
                        val parts = Base64.encodeToString(bytes, Base64.NO_WRAP).chunked(32 * 1024)
                        check(parts.size in 1..384)
                        parts.forEachIndexed { index, value -> sendStatus(2, Bundle().apply {
                            putString("phraseView1Part", "$index/${parts.size}:$value")
                        }) }
                    } finally { screen.recycle() }
                } finally { mainNow { activity.window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) } }
            }
            if (page < 3) click(activity, "Next words")
        }
        click(activity, "Done viewing")
        awaitFlutter("Recovery words hidden.")
        mainNow { check(!activity.nativeVault.isBusy && descendants(activity.window.decorView).none { it is AndroidPhraseOverlay }) }

        stage = "Flutter native phrase back cancellation"
        launch(); allow(activity); assertPage(0)
        check(uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_BACK))
        awaitFlutter("Phrase viewing cancelled.")
        stage = "Flutter native phrase background retirement"
        launch(); allow(activity); assertPage(0)
        check(uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_HOME))
        await { !activity.hasWindowFocus() && !activity.nativeVault.isBusy && descendants(activity.window.decorView).none { it is AndroidPhraseOverlay } }
        targetContext.startActivity(fixtureIntent()
            .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK or android.content.Intent.FLAG_ACTIVITY_REORDER_TO_FRONT))
        await { activity.hasWindowFocus() }
        awaitFlutter("Phrase viewing cancelled.")
        mainNow { check(!activity.nativeVault.isBusy && descendants(activity.window.decorView).none { it is AndroidPhraseOverlay }) }
        clickFlutter("Close phrase viewing")
        awaitFlutter("Vault protected")

        stage = "native phrase completion callback isolation"
        val callbacks = java.util.concurrent.CopyOnWriteArrayList<String>()
        mainNow { activity.presentPhrase("98".repeat(32)) { callbacks.add("launch"); error("Synthetic callback failure") } }
        allow(activity); assertPage(0)
        mainNow {
            val overlay = currentOverlay()
            overlay.close { check(it.isSuccess); callbacks.add("first"); error("Synthetic waiter failure") }
            overlay.close { check(it.isSuccess); callbacks.add("second") }
        }
        await { callbacks.size == 3 && !activity.nativeVault.isBusy }
        check(callbacks.toList() == listOf("launch", "first", "second"))
        mainNow { check(descendants(activity.window.decorView).none { it is AndroidPhraseOverlay }) }
        report.putBoolean("flutterPhraseFlow", true)
        report.putString("flutterPhraseCases", JSONObject().put("syntheticOnly", true)
            .put("cases", org.json.JSONArray(listOf("denied", "fourPages", "back", "background", "callbackIsolation")))
            .put("wordCounts", org.json.JSONArray(listOf(6, 6, 6, 6))).put("callbackOrder", org.json.JSONArray(callbacks)).toString())
    }

    private fun verifyCustodyFaultNavigation(activity: E2EMainActivity, report: Bundle) {
        stage = "Flutter protected ciphertext corruption and recovery guidance"
        // Direct component prompts are outside Flutter's private-operation
        // state and can leave a public unavailable observation. Resolve it
        // through the real public retry before starting this app-owned intent.
        if (flutterNode("Inspect storage again") != null) clickFlutter("Inspect storage again")
        awaitFlutter("Vault protected")
        awaitFlutter("View recovery words")
        val path = activity.testRoot.resolve("vault/vault.bin")
        val corrupted = Files.readAllBytes(path)
        corrupted[corrupted.lastIndex] = (corrupted.last().toInt() xor 1).toByte()
        Files.write(path, corrupted)
        java.nio.channels.FileChannel.open(path, java.nio.file.StandardOpenOption.WRITE).use { it.force(true) }
        mainNow { check(activity.inspectNativeInventory().state == VaultInventoryState.LOCKED) }
        clickFlutter("View recovery words")
        clickFlutter("I am in a private place and will keep these words secret")
        clickFlutter("Authenticate to view words")
        allow(activity)
        awaitFlutter("Vault data could not be validated")
        mainNow { check(!activity.nativeVault.isBusy && descendants(activity.window.decorView).none { it is AndroidPhraseOverlay }) }
        check(flutterNode("Inspect storage again") == null)
        check(flutterNode("Create wallet") == null)
        clickFlutter("Review recovery steps")
        awaitFlutter("Recover on another signer")
        clickFlutter("My recovery words may be exposed")
        awaitFlutter("Protect a fresh wallet")
        check(uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_HOME))
        await { !activity.hasWindowFocus() }
        targetContext.startActivity(fixtureIntent()
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT))
        await { activity.hasWindowFocus() }
        awaitFlutter("Protect a fresh wallet")
        clickFlutter("Back to storage status")
        awaitFlutter("Vault data could not be validated")
        check(flutterNode("Inspect storage again") == null)
        check(Files.readAllBytes(path).contentEquals(corrupted))
        check(Files.exists(path.parent.resolve("vault.expected")) && activity.testKeys.contains())
        corrupted.fill(0)
        report.putString("flutterCustodyFaultCases", JSONObject().put("schema", "seal.custody-fault-ui.v1")
            .put("syntheticOnly", true).put("fault", "corrupt")
            .put("cases", org.json.JSONArray(listOf("protectedRead", "blocked", "noPublicRetry", "deviceFaultGuide", "exposureGuide", "background", "back")))
            .put("custodyRetained", true).toString())
    }

    private fun publicScreenshot(
        qrPrefix: String? = null,
        qrTextPredicate: ((String) -> Boolean)? = null,
        checkStatusContrast: Boolean = false,
    ): Bitmap {
        check(qrPrefix == null || qrTextPredicate == null)
        repeat(30) {
            val image = uiAutomation.takeScreenshot()
            if (image == null) {
                // The excluded fixture window's secure-flag change can reach
                // the compositor after its semantics have already updated.
                Thread.sleep(100)
                return@repeat
            }
            check(image.width in 1..4096 && image.height in 1..4096)
            var visible = true
            if (qrPrefix != null || qrTextPredicate != null) {
                val pixels = IntArray(image.width * image.height)
                image.getPixels(pixels, 0, image.width, 0, 0, image.width, image.height)
                visible = runCatching {
                    val source = com.google.zxing.RGBLuminanceSource(image.width, image.height, pixels)
                    val reader = com.google.zxing.qrcode.QRCodeReader()
                    try {
                        val decoded = reader.decode(com.google.zxing.BinaryBitmap(com.google.zxing.common.HybridBinarizer(source)))
                        decoded.text.length in 1..4096 &&
                            (qrTextPredicate?.invoke(decoded.text) ?: decoded.text.startsWith(checkNotNull(qrPrefix)))
                    } finally { reader.reset() }
                }.getOrDefault(false)
                pixels.fill(0)
            }
            if (checkStatusContrast) {
                var minimum = 255
                var maximum = 0
                for (y in image.height / 100 until image.height / 20) {
                    for (x in image.width / 20 until image.width / 3) {
                        val color = image.getPixel(x, y)
                        val gray = ((color shr 16 and 255) + (color shr 8 and 255) + (color and 255)) / 3
                        minimum = minOf(minimum, gray)
                        maximum = maxOf(maximum, gray)
                    }
                }
                val background = image.getPixel(image.width / 2, image.height / 40)
                val backgroundGray = ((background shr 16 and 255) + (background shr 8 and 255) + (background and 255)) / 3
                visible = visible && if (backgroundGray < 128) maximum - backgroundGray >= 100 else backgroundGray - minimum >= 100
            }
            if (visible) return image
            image.recycle()
            Thread.sleep(100)
        }
        error("Public-fixture pixels did not reach the required visible state")
    }

    private fun scrollFlutterForward(): Boolean {
        fun scroll(node: AccessibilityNodeInfo): Boolean {
            if (node.isScrollable && node.performAction(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD)) return true
            repeat(node.childCount) { node.getChild(it)?.let { if (scroll(it)) return true } }
            return false
        }
        return uiAutomation.rootInActiveWindow?.let { scroll(it) } ?: false
    }

    private fun awaitFlutter(label: String) {
        repeat(300) {
            if (flutterNode(label) != null) return
            Thread.sleep(50)
        }
        // Only known public UI labels and structural test state enter diagnostics.
        val visible = listOf("Vault locked", "Vault storage needs attention", "Device protection", "Share account viewing access", "Scan with Vizor", "Create wallet", "Use a recovery phrase instead",
            "View in private", "View recovery words", "Recovery words hidden.", "Phrase viewing cancelled.",
            "Phrase viewing did not complete. Try again while this app is active.",
            "The account could not be revealed. Keep your recovery backup and inspect this device before retrying.",
            "The account could not be revealed. Try again while this app is active.",
            "Custody cleanup could not be confirmed. Close and reopen the app before continuing.")
            .filter { flutterNode(it) != null }.joinToString(",")
        val activity = currentActivity
        stage = "$stage / expected=$label visible=$visible inventory=${activity?.lastInventoryState} reads=${activity?.inventoryReads?.get()} busy=${activity?.nativeVault?.isBusy} fault=${activity?.nativeVault?.hasCleanupFault}"
        error("Flutter screen deadline exceeded")
    }

    private fun awaitLockedHome() {
        awaitFlutter("Scan request")
        mainNow {
            val activity = currentActivity ?: error("Missing owned app activity")
            check(activity.lastInventoryState == VaultInventoryState.LOCKED)
            check(!activity.nativeVault.isBusy)
        }
    }

    private fun openFlutterSecurity() {
        clickFlutter("Settings")
        clickFlutter("Security")
    }

    private fun holdFlutterApproval() {
        val label = "Hold to sign"
        revealFlutter(label)
        val node = flutterNode(label, action = true) ?: error("Missing hold approval")
        check(node.isVisibleToUser && node.isEnabled)
        val bounds = android.graphics.Rect()
        node.getBoundsInScreen(bounds)
        check(!bounds.isEmpty)
        val downTime = SystemClock.uptimeMillis()
        fun inject(action: Int) {
            val event = MotionEvent.obtain(downTime, SystemClock.uptimeMillis(), action,
                bounds.exactCenterX(), bounds.exactCenterY(), 0)
            event.source = android.view.InputDevice.SOURCE_TOUCHSCREEN
            try { check(uiAutomation.injectInputEvent(event, true)) }
            finally { event.recycle() }
        }
        inject(MotionEvent.ACTION_DOWN)
        try { Thread.sleep(1300) }
        finally { inject(MotionEvent.ACTION_UP) }
    }

    private fun clickFlutter(label: String) = clickFlutter(listOf(label))

    private fun clickFlutter(labels: List<String>) {
        stage = "Flutter action: ${labels.joinToString(" or ")}"
        repeat(40) {
            var node = labels.firstNotNullOfOrNull { flutterNode(it, action = true) }
            if (node?.isVisibleToUser == true) {
                while (node != null) {
                    if (node.isEnabled && node.isClickable && node.performAction(AccessibilityNodeInfo.ACTION_CLICK)) {
                        Thread.sleep(150)
                        return
                    }
                    node = node.parent
                }
            }
            fun scroll(node: AccessibilityNodeInfo): Boolean {
                if (node.isScrollable && node.performAction(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD)) return true
                repeat(node.childCount) { node.getChild(it)?.let { if (scroll(it)) return true } }
                return false
            }
            uiAutomation.rootInActiveWindow?.let { scroll(it) }
            Thread.sleep(200)
        }
        val found = labels.firstNotNullOfOrNull { flutterNode(it) }
        val bounds = android.graphics.Rect()
        found?.getBoundsInScreen(bounds)
        val candidates = mutableListOf<String>()
        fun inspect(node: AccessibilityNodeInfo) {
            sequenceOf(node.text, node.contentDescription).filterNotNull().forEach {
                val value = it.toString()
                if (labels.any { value.contains(it) } && value.length < 160) candidates.add(value.replace('\n', '|'))
            }
            repeat(node.childCount) { node.getChild(it)?.let(::inspect) }
        }
        uiAutomation.rootInActiveWindow?.let(::inspect)
        stage = "$stage / found=${found != null} clickable=${found?.isClickable} enabled=${found?.isEnabled} visible=${found?.isVisibleToUser} bounds=$bounds candidates=$candidates"
        error("Flutter action unavailable")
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

    private fun mainNow(body: () -> Unit) {
        var result: Result<Unit>? = null
        runOnMainSync { result = runCatching(body) }
        result!!.getOrThrow()
    }

    private fun verifyVaultRemovalFiles(activity: E2EMainActivity, report: Bundle) {
        val root = Files.createTempDirectory(activity.testRoot, "retirement-")
        fun candidate(name: String): java.nio.file.Path {
            val path = Files.createDirectory(root.resolve(name))
            android.system.Os.chmod(path.toString(), 0x1C0)
            Files.write(path.resolve("vault.bin"), ByteArray(119))
            android.system.Os.chmod(path.resolve("vault.bin").toString(), 0x180)
            FileVaultExpectations(path).commitNew(AndroidVaultProfile.STRONGBOX)
            Files.write(path.resolve("neighbor"), "public-neighbor-fixture".encodeToByteArray())
            return path
        }
        fun begin(path: java.nio.file.Path): ByteArray = consumeNativeBeginPacket(NativeBridge.beginVaultRemovalFiles(path.toString().encodeToByteArray()))
        try {
            val path = candidate("complete")
            for ((name, size) in listOf(".vault-public.tmp" to 80, ".vault-interrupted.tmp" to 0)) {
                Files.write(path.resolve(name), ByteArray(size))
                android.system.Os.chmod(path.resolve(name).toString(), 0x180)
            }
            val trace = mutableListOf<String>()
            var key = true
            val gate = AndroidVaultStorageGate()
            val removal = AndroidVaultRemoval(gate, object : VaultRemovalKeys {
                override fun deleteFixed() {
                    trace.add("key-delete")
                    check(!Files.exists(path.resolve("vault.bin")) && FileVaultExpectations(path).read() != null)
                    key = false
                }
                override fun requireAbsent() { trace.add("key-absence"); check(!key) }
            }) {
                trace.add("files-open")
                val files = NativeVaultRemovalFiles.open(path)
                object : VaultRemovalFiles {
                    override fun removeCiphertext() { trace.add("ciphertext-delete"); files.removeCiphertext() }
                    override fun requireCiphertextAbsent() { trace.add("ciphertext-absence"); files.requireCiphertextAbsent() }
                    override fun removeMarker() { trace.add("marker-delete"); files.removeMarker() }
                    override fun requireEmpty() { trace.add("files-absence"); files.requireEmpty() }
                    override fun close() { trace.add("files-close"); files.close() }
                }
            }
            gate.reserveRemoval().use { removal.perform(it) }
            check(!key && FileVaultExpectations(path).read() == null)
            check(Files.list(path).use { it.iterator().asSequence().map { p -> p.fileName.toString() }.toList() } == listOf("neighbor"))
            check(Files.readAllBytes(path.resolve("neighbor")).contentEquals("public-neighbor-fixture".encodeToByteArray()))

            val partial = candidate("partial")
            Files.delete(partial.resolve("vault.bin"))
            NativeVaultRemovalFiles.open(partial).use {
                it.removeCiphertext(); it.requireCiphertextAbsent(); it.removeMarker(); it.requireEmpty()
            }
            val unsafe = candidate("unsafe")
            Files.createSymbolicLink(unsafe.resolve(".vault-stale.tmp"), unsafe.resolve("neighbor"))
            NativeVaultRemovalFiles.open(unsafe).use {
                check(runCatching { it.removeCiphertext() }.exceptionOrNull() is VaultFailure)
            }
            check(Files.exists(unsafe.resolve("vault.bin")) && FileVaultExpectations(unsafe).read() != null)
            check(Files.readAllBytes(unsafe.resolve("neighbor")).contentEquals("public-neighbor-fixture".encodeToByteArray()))

            val malformed = candidate("malformed")
            Files.write(malformed.resolve("vault.expected"), ByteArray(16))
            check(runCatching { NativeVaultRemovalFiles.open(malformed) }.exceptionOrNull() is VaultFailure)
            check(Files.readAllBytes(malformed.resolve("vault.expected")).contentEquals(ByteArray(16)))
            check(Files.exists(malformed.resolve("vault.bin")))
            val absent = root.resolve("absent")
            check(runCatching { NativeVaultRemovalFiles.open(absent) }.exceptionOrNull() is VaultFailure)
            check(!Files.exists(absent))

            val oldPath = candidate("old-owner")
            val currentPath = candidate("new-owner")
            val old = begin(oldPath)
            check(NativeBridge.closeVaultRemovalFiles(old) == 0)
            val current = begin(currentPath)
            check(NativeBridge.closeVaultRemovalFiles(old) == 2)
            check(NativeBridge.stepVaultRemovalFiles(old, 0) == 2)
            check(NativeBridge.stepVaultRemovalFiles(current, 0) == 0)
            check(NativeBridge.closeVaultRemovalFiles(current) == 0)
            old.fill(0); current.fill(0)
            check(Files.exists(oldPath.resolve("vault.bin")) && FileVaultExpectations(currentPath).read() != null)
            val expectedTrace = listOf("files-open", "ciphertext-delete", "key-delete", "key-absence", "ciphertext-absence", "marker-delete", "files-absence", "key-absence", "files-close")
            check(trace == expectedTrace)
            report.putString("vaultRemovalCases", JSONObject()
                .put("schema", "seal.android-vault-removal-files.v1").put("syntheticOnly", true)
                .put("trace", org.json.JSONArray(trace))
                .put("cases", org.json.JSONArray(listOf("complete", "partial", "unsafeTemporary", "malformedMarker", "noDirectoryCreation", "staleOwner", "neighborPreserved"))).toString())
        } finally {
            Files.walk(root).use { it.sorted(java.util.Comparator.reverseOrder()).forEach { path -> Files.delete(path) } }
        }
    }

    private fun verifyAtomicPublication(activity: E2EMainActivity) {
        val directory = Files.createTempDirectory(activity.testRoot, "publication-")
        fun candidate(size: Int = 119) = Files.createTempFile(directory, ".vault-", ".tmp").also {
            Files.write(it, ByteArray(size) { 0x42 })
        }
        fun publish(source: java.nio.file.Path) = NativeBridge.publishVaultRecord(
            directory.toString().encodeToByteArray(), source.fileName.toString().encodeToByteArray())
        val target = directory.resolve("vault.bin")
        try {
            val initial = candidate()
            check(publish(initial) == 0 && !Files.exists(initial))
            val replacement = candidate()
            Files.write(replacement, ByteArray(119) { 0x71 })
            check(publish(replacement) == 1)
            check(Files.readAllBytes(target).all { it == 0x42.toByte() })
            check(Files.exists(replacement))
            Files.delete(target)
            Files.createSymbolicLink(target, directory.resolve("absent-target"))
            check(publish(replacement) == 1 && Files.isSymbolicLink(target))
            Files.delete(target)
            val short = candidate(118)
            check(publish(short) == 3 && !Files.exists(target))
            val link = directory.resolve(".vault-source-link.tmp")
            Files.createSymbolicLink(link, replacement)
            check(publish(link) == 3 && !Files.exists(target))
        } finally {
            Files.list(directory).use { entries -> entries.forEach { Files.deleteIfExists(it) } }
            Files.delete(directory)
        }
    }

    private fun verifyDraftOwnership() {
        check(NativeBridge.resetOwner())
        val native = DirectRecoveryNative { false }
        fun editor() = AndroidRecoverySession(native, SystemClock::elapsedRealtime, AndroidRecoverySession.Mode.CREATE)
        val first = editor()
        try { editor(); error("Expected occupied draft rejection") }
        catch (failure: VaultFailure) { check(failure.code == VaultFailureCode.BUSY) }
        first.beginConfirmation()
        check(first.confirmationPosition() != null)
        first.close()
        val stale = editor()
        check(NativeBridge.resetOwner())
        val replacement = editor()
        try { stale.close(); error("Expected unconfirmed stale cleanup") }
        catch (failure: VaultFailure) { check(failure.code == VaultFailureCode.STORAGE) }
        replacement.beginConfirmation()
        check(replacement.confirmationPosition() != null)
        replacement.close()
        check(NativeBridge.resetOwner())
    }

    private fun verifyInventoryHeaders(activity: E2EMainActivity) {
        val directory = Files.createTempDirectory(activity.testRoot, "inventory-")
        val path = directory.resolve("vault.bin")
        val record = VaultEnvelope.encrypted(AndroidVaultProfile.STRONGBOX, ByteArray(12), ByteArray(96)).use { it.encode() }
        fun reject() {
            try { inspectAndroidVaultHeader(path); error("Expected corrupt file metadata") }
            catch (failure: VaultFailure) { check(failure.code == VaultFailureCode.CORRUPT) }
        }
        try {
            Files.createFile(path, java.nio.file.attribute.PosixFilePermissions.asFileAttribute(
                java.nio.file.attribute.PosixFilePermissions.fromString("rw-------")))
            Files.write(path, record)
            val modified = Files.getLastModifiedTime(path)
            check(inspectAndroidVaultHeader(path) == AndroidVaultProfile.STRONGBOX)
            check(Files.readAllBytes(path).contentEquals(record) && Files.getLastModifiedTime(path) == modified)
            android.system.Os.chmod(path.toString(), 0x1A4)
            reject()
            android.system.Os.chmod(path.toString(), 0x180)
            Files.write(path, ByteArray(118)); reject()
            Files.write(path, ByteArray(119)); reject()
            Files.delete(path)
            Files.createSymbolicLink(path, directory.resolve("missing")); reject()
            Files.delete(path)
            android.system.Os.mkfifo(path.toString(), 0x180); reject()
        } finally {
            Files.deleteIfExists(path)
            Files.delete(directory)
        }
    }

    private fun verifyVaultExpectations(activity: E2EMainActivity) {
        val directory = Files.createTempDirectory(activity.testRoot, "expectation-")
        val path = directory.resolve("vault.expected")
        val alias = directory.resolve("alias")
        val marker = FileVaultExpectations(directory)
        fun reject() {
            try { marker.read(); error("Expected corrupt expectation") }
            catch (failure: VaultFailure) { check(failure.code == VaultFailureCode.CORRUPT) }
        }
        try {
            val absent = directory.resolve("absent")
            check(FileVaultExpectations(absent).read() == null && !Files.exists(absent))
            check(marker.read() == null && !Files.exists(path))
            marker.commitNew(AndroidVaultProfile.STRONGBOX)
            val bytes = Files.readAllBytes(path)
            val modified = Files.getLastModifiedTime(path)
            check(FileVaultExpectations(directory).read() == AndroidVaultProfile.STRONGBOX)
            check(Files.getLastModifiedTime(path) == modified)
            try { marker.commitNew(AndroidVaultProfile.TEE); error("Cannot replace an expectation") }
            catch (failure: VaultFailure) { check(failure.code == VaultFailureCode.STORAGE) }
            check(Files.readAllBytes(path).contentEquals(bytes))
            val noKey = object : VaultKeys {
                override fun contains() = false
                override fun load(): VaultWrappingKey = error("No key")
                override fun generate(profile: AndroidVaultProfile): VaultWrappingKey = error("Read-only")
                override fun deleteCreated(key: VaultWrappingKey): Unit = error("Read-only")
            }
            check(inspectVaultInventory(noKey, FileVaultExpectations(directory), { false }, { error("No blob") }).state == VaultInventoryState.MISSING)
            android.system.Os.chmod(directory.toString(), 0x1ED); reject()
            android.system.Os.chmod(directory.toString(), 0x1C0)
            android.system.Os.chmod(path.toString(), 0x1A4); reject()
            android.system.Os.chmod(path.toString(), 0x180)
            try {
                Files.createLink(alias, path); reject(); Files.delete(alias)
            } catch (_: java.nio.file.AccessDeniedException) {
                // Android app SELinux forbids hard links; denial must preserve
                // the original marker and must not create the alias.
                check(!Files.exists(alias) && marker.read() == AndroidVaultProfile.STRONGBOX)
            }
            for (length in listOf(0, 15, 16, 17)) { Files.write(path, ByteArray(length)); reject() }
            Files.delete(path)
            Files.createSymbolicLink(path, alias); reject(); Files.delete(path)
            Files.createDirectory(path); reject(); Files.delete(path)
            android.system.Os.mkfifo(path.toString(), 0x180); reject()
        } finally {
            Files.deleteIfExists(alias)
            Files.deleteIfExists(path)
            Files.delete(directory)
        }
    }

    private fun enterAndConfirm(activity: E2EMainActivity) {
        repeat(23) { enterWord(activity, "abandon") }
        enterWord(activity, "art")
        click(activity, "Confirm recovery words")
        repeat(3) {
            var position = 0
            mainNow {
                val title = descendants(activity.window.decorView).filterIsInstance<TextView>()
                    .map { it.text.toString() }.single { it.matches(Regex("Enter word [0-9]+")) }
                position = title.substringAfterLast(' ').toInt()
            }
            enterWord(activity, if (position == 24) "art" else "abandon")
        }
        mainNow {
            val views = descendants(activity.window.decorView)
            check(views.filterIsInstance<TextView>().count { it.text.toString() == "Backup confirmed" } == 1)
            check(views.filterIsInstance<Button>().none {
                it.text.toString() == "Delete" || it.text.toString().matches(Regex("[a-z]"))
            })
            val close = views.single { it.contentDescription?.toString() == "Cancel" && it.isClickable }
            val minimumTarget = (48 * activity.resources.displayMetrics.density).toInt()
            check(close.width >= minimumTarget && close.height >= minimumTarget)
            check(close.filterTouchesWhenObscured && close.background is android.graphics.drawable.RippleDrawable)
        }
    }

    private fun capture(activity: Activity, report: Bundle, key: String) {
        mainNow {
            val view = activity.window.decorView
            descendants(view).filter { it is AndroidRecoveryOverlay || it is AndroidPhraseOverlay }.forEach { modal ->
                val parent = modal.parent as ViewGroup
                repeat(parent.childCount) { index ->
                    val sibling = parent.getChildAt(index)
                    if (sibling !== modal) check(sibling.importantForAccessibility == View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS)
                }
                check(!modal.accessibilityPaneTitle.isNullOrEmpty())
                descendants(modal).filterIsInstance<Button>().forEach { button ->
                    check(button.background is android.graphics.drawable.RippleDrawable)
                    check(button.background.isStateful)
                }
                report.putBoolean("nativeModalSemanticsIsolated", true)
            }
            val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
            view.draw(android.graphics.Canvas(bitmap))
            val output = ByteArrayOutputStream()
            bitmap.compress(Bitmap.CompressFormat.PNG, 100, output)
            bitmap.recycle()
            report.putString(key, Base64.encodeToString(output.toByteArray(), Base64.NO_WRAP))
        }
    }

    private fun enterWord(activity: E2EMainActivity, word: String) {
        word.forEach { click(activity, it.toString()) }
        click(activity, word)
    }

    private fun click(activity: E2EMainActivity, label: String) {
        mainNow {
            val button = descendants(activity.window.decorView).single {
                it.isClickable && ((it is TextView && it.text.toString() == label) || it.contentDescription?.toString() == label)
            }
            check(button.isEnabled)
            check(button.performClick())
        }
        waitForIdleSync()
    }

    private fun allow(activity: E2EMainActivity) {
        var showing = false
        var failure: VaultFailureCode? = null
        await {
            showing = activity.testAuth.dialog?.isShowing == true
            failure = (activity.recoveryResult?.exceptionOrNull() as? VaultFailure)?.code
            showing || failure != null
        }
        if (!showing) {
            stage = "$stage / ${failure?.name}"
            throw VaultFailure(failure ?: VaultFailureCode.NATIVE)
        }
        mainNow { activity.testAuth.dialog!!.getButton(android.content.DialogInterface.BUTTON_POSITIVE).performClick() }
    }

    private fun await(predicate: () -> Boolean) {
        repeat(300) {
            var done = false
            mainNow { done = predicate() }
            if (done) return
            Thread.sleep(50)
        }
        error("Native component deadline exceeded")
    }

    private fun descendants(view: View): Sequence<View> = sequence {
        yield(view)
        if (view is ViewGroup) repeat(view.childCount) { yieldAll(descendants(view.getChildAt(it))) }
    }

    private fun hex(bytes: ByteArray) = bytes.joinToString("") { "%02x".format(it.toInt() and 255) }
    private fun decodeHex(value: String) = value.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
}
