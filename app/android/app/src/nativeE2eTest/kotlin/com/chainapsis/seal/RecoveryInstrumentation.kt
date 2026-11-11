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
import android.widget.EditText
import android.widget.TextView
import android.view.accessibility.AccessibilityNodeInfo
import java.nio.file.Files
import java.nio.ByteBuffer
import java.io.ByteArrayOutputStream
import org.json.JSONObject
import org.json.JSONArray

/// Separate actual Flutter recovery/account/review and native component lanes.
/// Synthetic custody and a virtual scene do not establish OS authentication or physical camera behavior.
class RecoveryInstrumentation : Instrumentation() {
    // Public test-only wallet passcode for the fixed abandon/art recovery fixture.
    private val publicTestWalletPasscode = listOf(1, 2, 3, 4, 5, 6)

    private fun fullAddressLabel(address: String): String {
        val value = address.trim()
        val prefixes = listOf("zregtestsapling1", "ztestsapling1", "texregtest1", "uregtest1",
            "textest1", "utest1", "tex1", "zs1", "u1")
        val prefix = prefixes.firstOrNull { value.startsWith(it, ignoreCase = true) }
        val offset = prefix?.length ?: 0
        val groups = (if (offset == 0) emptyList() else listOf(value.take(offset))) +
            value.drop(offset).chunked(4)
        return "Full address, " + groups.joinToString(" ")
    }

    private var requestedFixtureNetwork: String? = null
    private var realKeystoreProbe = false
    private var walkthroughCase: String? = null
    private var walkthroughRun = ""
    private lateinit var walkthroughDirectory: java.io.File
    private var walkthroughSensitive = false
    private var walkthroughPublicFixture = false
    private var walkthroughCleanupUncertain = false
    private var walkthroughPhase = "startup"
    private var walkthroughCheckpointCount = 0
    private val walkthroughLifecycleLock = Any()
    private val walkthroughLifecycleEvents = JSONArray()
    private var walkthroughLifecycleTruncated = false
    private var walkthroughLifecycleCollectionFailed = false
    private val walkthroughCheckpoints = JSONArray()
    private val walkthroughCaptures = JSONArray()
    private var walkthroughResponseObservation: JSONObject? = null
    private val walkthroughCases = setOf(
        "backup-retry-save", "backup-exhaust-restart", "backup-exhaust-close", "backup-exhaust-back",
        "backup-show-again", "words-home", "words-screen-off", "save-auth-retry",
        "rounds-background", "response-back", "permission-settings",
        "kill-words", "kill-review", "kill-response", "cold-observe",
    )
    private enum class WalkthroughControl(override val value: String) : FlutterControlRole {
        OPEN_SETTINGS("vault.action.open_settings"),
        CONNECTION_SETTINGS("vault.connection_settings.open"),
    }
    private var polishProfile: String? = null
    private var nativeRemoveControls: String? = null
    private var polishCredential = false
    private var polishNativeEntryOnly = false
    private var polishNativeFollowup = false
    private var polishReleased2075 = false
    private var polishHostCapture = false
    private var polishNativeCorrections = false
    private var polishNativeCoverOnly = false
    private var polishCaptureIds: Set<String>? = null
    private var polishChangedWords = false
    private var polishAppearance: AppAppearance.Theme? = null
    private var retirementAuthPath = false
    private var stage = "startup"
    private var currentActivity: E2EMainActivity? = null
    private var appFlow = false
    private var multipleRecipient = false
    private var independentBatch = false
    private var cameraPath = false
    private var sharedSpendPath = false
    private var unifiedSupplementPath = false
    private var signingRoundPath = false
    private var signingRoundLifetimePath = false
    private var canonicalPairedPath = false
    private var signingRoundProfile: String? = null
    private var coldEntryPath = false
    private var restoreEntryPath = false
    private var passphrasePath = false
    private var passphraseUiOnly = false
    private var diceDraftPath = false
    private var diceDirectPath = false
    private var nativeAccessibilityPath = false
    private var sensitiveAccessibilityBaseline = false
    private var nativeAccessibilityTheme = "dark"
    private var appFaultsPath = false
    private var sourcePartBoundaryPath = false
    private var intakeBudgetPath = false
    private var byteBoundaryPath = false
    private var signingFaultPermissionPath = false
    private var signingFaultsPath = false
    private val signingFaultStoppedActivity = java.util.concurrent.atomic.AtomicReference<Activity?>()
    private var signingFaultCompletedCases: org.json.JSONArray? = null
    private var signingRoundCompletedCases: org.json.JSONArray? = null
    private var signingRoundFrameCaptureProgress: JSONObject? = null
    private var canonicalPairedMatrixEvidence: JSONObject? = null
    private var qrCropDecodeFailure: JSONObject? = null
    private var failedQrRaster: JSONObject? = null
    private var nativeProducerProfile: String? = null
    private var nativeCorpusCase: String? = null
    private var nativeImmediateCase: String? = null
    private var creationFilesystemNonce: String? = null
    private var twoAppNamespace: String? = null
    private var canonicalPairedNamespace: String? = null
    private var canonicalPairedSource: CanonicalPairedSource? = null
    private var canonicalPairedProfile = CanonicalPairedProfile.ORDINARY
    private var canonicalLinkedCase: String? = null
    private var currentPairedNamespace: String? = null
    private var currentPairedProfile: String? = null
    private var currentPairedImmediateNoteCount: Int? = null
    private var accountQrFailureDiagnostic: String? = null
    override fun onCreate(arguments: Bundle?) {
        super.onCreate(arguments)
        val lane = arguments?.getString("lane")
        nativeRemoveControls = arguments?.getString("nativeRemoveControls")?.also { check(it in setOf("light", "dark")) }
        if (lane == "walkthrough-r3") {
            walkthroughCase = arguments.getString("walkthroughCase")
            check(walkthroughCase in walkthroughCases)
            walkthroughRun = checkNotNull(arguments.getString("walkthroughRun"))
            check(walkthroughRun.matches(Regex("[a-z0-9-]{1,64}")))
        } else check(arguments?.containsKey("walkthroughCase") != true &&
            arguments?.containsKey("walkthroughRun") != true)
        if (lane == "polish-catalog" || lane == "polish-credential") {
            polishCredential = lane == "polish-credential"
            polishNativeEntryOnly = arguments.getString("polishNativeEntryOnly") == "true"
            polishReleased2075 = arguments.getString("polishReleased2075") == "true"
            polishHostCapture = arguments.getString("polishHostCapture") == "true"
            check(!polishHostCapture || polishReleased2075)
            polishNativeCorrections = arguments.getString("polishNativeFollowup") == "compact-corrections"
            polishNativeCoverOnly = arguments.getString("polishNativeFollowup") == "cover"
            polishNativeFollowup = arguments.getString("polishNativeFollowup") == "true" || polishNativeCorrections || polishNativeCoverOnly || polishReleased2075
            polishCaptureIds = arguments.getString("polishCaptureIds")?.split(',')?.toSet()
            check(polishCaptureIds == null || polishNativeFollowup)
            check(!polishNativeFollowup || (!polishCredential && !polishNativeEntryOnly && !arguments.containsKey("polishAppearance")))
            check(!polishNativeEntryOnly || !polishCredential)
            if (arguments.containsKey("polishAppearance")) {
                polishAppearance = checkNotNull(AppAppearance.Theme.parse(arguments.getString("polishAppearance")))
                check(!polishCredential && arguments.getString("polishChangedWords") != "true")
            }
            polishChangedWords = arguments.getString("polishChangedWords") == "true"
            polishProfile = checkNotNull(arguments.getString("polishProfile"))
            check(polishProfile in setOf("light", "dark", "dense-light", "dense-dark"))
        }
        requestedFixtureNetwork = arguments?.getString("fixtureNetwork")
        check(requestedFixtureNetwork == null || requestedFixtureNetwork in setOf("mainnet", "testnet"))
        realKeystoreProbe = lane == "real-keystore-probe"
        retirementAuthPath = lane == "retirement-auth"
        restoreEntryPath = lane == "restore-entry"
        appFlow = lane == "app" || restoreEntryPath
        cameraPath = lane == "camera"
        sharedSpendPath = lane == "shared-spend"
        unifiedSupplementPath = lane == "unified-scan"
        signingRoundPath = lane == "signing-round"
        signingRoundLifetimePath = lane == "signing-round-lifetime"
        canonicalPairedPath = lane == "canonical-paired"
        signingRoundProfile = arguments?.getString("signingRoundProfile")
        check(signingRoundProfile == null ||
            (signingRoundPath && signingRoundProfile in setOf("continuation", "hidden", "voting-single", "voting-multi")))
        coldEntryPath = lane == "cold-entry"
        passphrasePath = lane == "passphrase"
        passphraseUiOnly = arguments?.getString("passphraseUiOnly") == "true"
        diceDraftPath = lane == "dice-draft"
        diceDirectPath = lane == "dice-direct"
        check(!passphraseUiOnly || passphrasePath)
        nativeAccessibilityPath = lane == "native-accessibility"
        sensitiveAccessibilityBaseline = lane == "sensitive-accessibility-baseline"
        nativeAccessibilityTheme = arguments?.getString("nativeAccessibilityTheme") ?: "dark"
        check(nativeAccessibilityTheme in setOf("dark", "light"))
        check(nativeAccessibilityPath || arguments?.getString("nativeAccessibilityTheme") == null)
        appFaultsPath = lane == "app-faults"
        sourcePartBoundaryPath = lane == "source-part-boundary"
        intakeBudgetPath = lane == "intake-budgets"
        byteBoundaryPath = lane == "byte-boundaries"
        signingFaultPermissionPath = lane == "signing-fault-permission"
        signingFaultsPath = lane == "signing-faults"
        nativeProducerProfile = arguments?.getString("nativeProducerProfile")
        nativeCorpusCase = arguments?.getString("nativeCorpusCase")
        nativeImmediateCase = arguments?.getString("nativeImmediateCase")
        creationFilesystemNonce = arguments?.getString("creationFilesystemNonce")
        if (lane == "creation-filesystem") {
            check(creationFilesystemNonce?.matches(Regex("^[0-9a-f]{32}$")) == true)
        } else {
            check(creationFilesystemNonce == null)
        }
        check(nativeProducerProfile == null || nativeProducerProfile in setOf(
            "maximum-no-change",
            "ordinary",
            "self-payment",
        )) { "Unsupported native producer profile" }
        check(nativeProducerProfile == null || sharedSpendPath) {
            "Native producer profiles are limited to the excluded shared-spend lane"
        }
        check(nativeCorpusCase == null || nativeCorpusCase in setOf(
            "testnet-maximum-no-change",
            "testnet-ordinary",
            "testnet-self-payment",
            "mainnet-maximum-no-change",
            "mainnet-ordinary",
            "mainnet-self-payment",
        )) { "Unsupported native corpus case" }
        check(nativeCorpusCase == null || sharedSpendPath) {
            "Native corpus cases are limited to the excluded shared-spend lane"
        }
        check(nativeImmediateCase == null || nativeImmediateCase in setOf(
            "test-immediate-3",
            "test-immediate-17",
            "main-immediate-3",
            "main-immediate-17",
        )) { "Unsupported native Immediate case" }
        check(nativeImmediateCase == null || sharedSpendPath) {
            "Native Immediate cases are limited to the excluded shared-spend lane"
        }
        check(listOf(nativeProducerProfile, nativeCorpusCase, nativeImmediateCase).count { it != null } <= 1) {
            "Select one native producer fixture family"
        }
        check(!(appFaultsPath || sourcePartBoundaryPath || intakeBudgetPath || byteBoundaryPath || signingFaultPermissionPath || signingFaultsPath) || listOf(
            nativeProducerProfile, nativeCorpusCase, nativeImmediateCase,
            creationFilesystemNonce,
        ).all { it == null }) { "Fault lanes do not accept another fixture selector" }
        val requestedProfile = arguments?.getString("profile")
        val requestedImmediateNoteCount = arguments?.getString("immediateNoteCount")
        check(!(appFaultsPath || sourcePartBoundaryPath || intakeBudgetPath || byteBoundaryPath || signingFaultPermissionPath || signingFaultsPath) || (
            requestedProfile == null && requestedImmediateNoteCount == null &&
                arguments?.getString("namespace") == null
        )) { "Fault lanes do not accept profile or namespace inputs" }
        check(creationFilesystemNonce == null || requestedProfile == null)
        check(
            requestedProfile == null || requestedProfile in setOf(
                "multiple_recipient_v1",
                "independent_transaction_batch_v1",
                *CurrentPairedSigningContract.PROFILES.toTypedArray(),
            ),
        ) { "Unsupported excluded profile" }
        multipleRecipient = requestedProfile == "multiple_recipient_v1"
        independentBatch = requestedProfile == "independent_transaction_batch_v1"
        check(!(multipleRecipient && independentBatch))
        check(!independentBatch || appFlow || lane == "two-app")
        check(!multipleRecipient || appFlow || lane == "two-app")
        check(!cameraPath || requestedProfile == null)
        check(requestedProfile !in CurrentPairedSigningContract.PROFILES || lane == "current-paired")
        if (lane == "two-app") {
            twoAppNamespace = arguments.getString("namespace")
                ?: error("Two-app lane requires an explicit namespace")
        }
        if (canonicalPairedPath) {
            val canonicalArguments = checkNotNull(arguments)
            canonicalPairedProfile = CanonicalPairedProfile.parse(canonicalArguments.getString("canonicalProfile"))
            canonicalLinkedCase = canonicalArguments.getString("canonicalLinkedCase")
            canonicalPairedNamespace = canonicalArguments.getString("namespace")
                ?: error("Canonical paired lane requires an explicit namespace")
            canonicalPairedSource = CanonicalPairedSource(
                network = canonicalArguments.getString("network")
                    ?: error("Canonical paired lane requires an explicit network"),
                vaultCommit = canonicalArguments.getString("vaultCommit")
                    ?: error("Canonical paired lane requires the Vault commit"),
                vaultTree = canonicalArguments.getString("vaultTree")
                    ?: error("Canonical paired lane requires the Vault tree"),
                companionCommit = canonicalArguments.getString("companionCommit")
                    ?: error("Canonical paired lane requires the Companion commit"),
                companionTree = canonicalArguments.getString("companionTree")
                    ?: error("Canonical paired lane requires the Companion tree"),
            ).also { CanonicalPairedSigningContract.validateSource(it) }
            CanonicalPairedSigningContract.validateLinkedSelection(
                canonicalLinkedCase, canonicalPairedProfile, checkNotNull(canonicalPairedSource).network,
            )
        } else {
            check(canonicalPairedNamespace == null && canonicalPairedSource == null)
        }
        if (lane == "current-paired") {
            currentPairedNamespace = arguments.getString("namespace")
                ?: error("Current paired lane requires an explicit namespace")
            currentPairedProfile = requestedProfile
                ?: error("Current paired lane requires an explicit closed profile")
            currentPairedImmediateNoteCount = requestedImmediateNoteCount?.let {
                check(it == "3" || it == "17") { "Invalid Immediate note count" }
                it.toInt()
            }
            CurrentPairedSigningContract.validateProfileSelection(
                currentPairedProfile!!,
                currentPairedImmediateNoteCount,
            )
        } else {
            check(currentPairedNamespace == null)
            check(requestedImmediateNoteCount == null)
        }
        start()
    }

    override fun onStart() {
        val report = Bundle()
        nativeRemoveControls?.let { theme ->
            try {
                NativeRemoveControlsProbe(this).run(theme, report)
                finish(Activity.RESULT_OK, report)
            } catch (error: Throwable) {
                report.putString("controlsFailure", error.message ?: error.javaClass.simpleName)
                finish(Activity.RESULT_CANCELED, report)
            }
            return
        }
        if (walkthroughCase != null) {
            // This lane must never fall through to the legacy AX/screenshot error handler.
            try { runWalkthroughR3(report) }
            catch (error: Throwable) {
                walkthroughSensitive = true
                runCatching { currentActivity?.let(::walkthroughRetireRecovery) }
                    .onFailure { walkthroughCleanupUncertain = true }
                report.putString("walkthroughR3Evidence", walkthroughResult("failed")
                    .put("failureType", error.javaClass.simpleName).toString())
                finish(Activity.RESULT_CANCELED, report)
            }
            return
        }
        try {
            polishProfile?.let {
                if (polishCredential) runPolishCredentialCatalog(it, report) else runPolishCatalog(it, report)
                return
            }
            if (realKeystoreProbe) {
                check(targetContext.packageName == "com.chainapsis.seal.e2e")
                val observation = JSONObject(CapabilityProbe(targetContext).probe())
                    .put("syntheticAuthentication", false)
                    .put("osAuthenticationExercised", false)
                    .put("protectedVaultRoundTripEstablished", false)
                    .put("source", "production disposable Android Keystore probe")
                val destination = java.io.File(targetContext.filesDir, "real-keystore-observation.json")
                destination.writeText(observation.toString(2), Charsets.UTF_8)
                report.putString("realKeystoreObservation", observation.toString())
                finish(Activity.RESULT_OK, report)
                return
            }
            if (retirementAuthPath) { runRetirementAuth(report); return }
            if (sensitiveAccessibilityBaseline) { runSensitiveAccessibilityBaseline(report); return }
            selectFixtureNetworkThroughSettings(report)
            if (diceDraftPath) {
                runPublicDiceDraft(report)
                return
            }
            if (diceDirectPath) {
                runDirectDiceCreation(report)
                return
            }
            creationFilesystemNonce?.let { nonce ->
                report.putString("creationFilesystemReport", CreationFilesystemProbe.run(targetContext, nonce).toString())
                finish(Activity.RESULT_OK, report)
                return
            }
            currentPairedNamespace?.let { namespace ->
                runCurrentPaired(
                    namespace,
                    checkNotNull(currentPairedProfile),
                    currentPairedImmediateNoteCount,
                    report,
                )
                return
            }
            canonicalPairedNamespace?.let { namespace ->
                runCanonicalPaired(namespace, checkNotNull(canonicalPairedSource), report)
                return
            }
            if (appFaultsPath) {
                runAppFaults(report)
                return
            }
            if (byteBoundaryPath) {
                runByteBoundaries(report)
                return
            }
            if (intakeBudgetPath) {
                runIntakeBudgets(report)
                return
            }
            if (sourcePartBoundaryPath) {
                runSourcePartBoundary(report)
                return
            }
            if (signingFaultPermissionPath) {
                runSigningFaultPermission(report)
                return
            }
            if (signingFaultsPath) {
                runSigningFaults(report)
                return
            }
            if (sharedSpendPath) {
                runSharedSpendPath(report)
                return
            }
            if (unifiedSupplementPath) {
                runUnifiedScanSupplement(report)
                return
            }
            if (signingRoundPath) {
                runSigningRoundPath(report)
                return
            }
            if (signingRoundLifetimePath) {
                runSigningRoundLifetimePath(report)
                return
            }
            if (coldEntryPath) {
                runColdEntryPath(report)
                return
            }
            if (restoreEntryPath) {
                runRestoreEntryPath(report)
                return
            }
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
                        else -> TwoAppSigningProfile.ORDINARY
                    },
                    report,
                )
                return
            }
            if (appFlow || nativeAccessibilityPath || passphrasePath) {
                check(targetContext.packageName == "com.chainapsis.seal.e2e")
                val root = targetContext.noBackupFilesDir.toPath().resolve("e2e-recovery")
                Files.deleteIfExists(root.resolve("vault/vault.bin"))
                Files.deleteIfExists(root.resolve("vault/vault.expected"))
                Files.deleteIfExists(root.resolve("key-marker"))
            }
            var activity = startActivitySync(fixtureIntent()
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra("vaultMultipleRecipient", multipleRecipient)
                .putExtra("vaultIndependentBatch", independentBatch)) as E2EMainActivity
            currentActivity = activity
            var accessibilitySibling: View? = null
            waitForIdleSync()
            check(targetContext.packageName == "com.chainapsis.seal.e2e")
            check(targetContext.packageManager.getApplicationIcon(targetContext.packageName)
                is android.graphics.drawable.AdaptiveIconDrawable)
            report.putBoolean("nativeRoninAdaptiveIconSelected", true)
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
            if (appFlow || passphrasePath) {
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
                val input = recoveryWordInput(overlay)
                check(input.inputType and android.text.InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS != 0)
                check(input.imeOptions and android.view.inputmethod.EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING != 0)
                check(input.importantForAutofill == View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS)
                check(input.importantForContentCapture == View.IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS)
                check(!input.isSaveEnabled)
                val now = SystemClock.uptimeMillis()
                listOf(MotionEvent.ACTION_DOWN, MotionEvent.ACTION_UP).forEach { action ->
                    val event = MotionEvent.obtain(now, now + 10, action, 1f, 1f, 0)
                    try { check(content.dispatchTouchEvent(event)) } finally { event.recycle() }
                }
                check(underlyingTouches == 0)
                content.removeView(underlying)
            }
            capture(activity, report, "restorePng")
            enterAndRestore(activity)
            capture(activity, report, "restoreSubmissionPng")
            stage = "protect restored vault"
            allow(activity)
            stage = "persist confirmed restoration"
            if (appFlow || passphrasePath) {
                awaitLockedHome()
                check(activity.inventoryReads.get() >= 5)
                mainNow { check(!activity.nativeVault.isBusy && activity.recoveryResult == null) }
                if (passphrasePath) {
                    verifyPassphraseWallet(activity, report)
                    finish(Activity.RESULT_OK, report)
                    return
                }
                report.putBoolean("flutterRecoveryFlow", true)
                if (!independentBatch && !multipleRecipient) {
                    E2EVaultKeys.protectedReads.set(0)
                    mainNow { activity.testAuth.resetEvidence() }
                }
                verifyAccountNavigation(activity, report)
                if (independentBatch || multipleRecipient) {
                    verifyExpandedRequestNavigation(activity, report)
                }
                verifyAddressNavigation(activity, report)
                verifyPhraseNavigation(activity, report)
                if (!independentBatch && !multipleRecipient) {
                    check(activity.requestCaptures.snapshot().length() == 0)
                    report.putString(
                        "flutterBasicAuthenticationEvents",
                        activity.testAuth.snapshot().toString(),
                    )
                    report.putInt("flutterBasicProtectedReads", E2EVaultKeys.protectedReads.get())
                }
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

            if (nativeAccessibilityPath) {
                verifyNativeAccessibilitySurfaces(activity, report)
                report.putString(
                    "stream",
                    "Native recovery, phrase and removal accessibility surfaces passed with public synthetic custody only.\n",
                )
                finish(Activity.RESULT_OK, report)
                return
            }

            mainNow {
                check(activity.componentOwner == null)
                activity.componentOwner = AndroidVaultStorageGate.process.reserveOwner()
            }
            var account: ByteArray? = null
            stage = "explicit viewing-key export"
            val readsBeforeAccount = E2EVaultKeys.protectedReads.get()
            val authenticationBeforeAccount = activity.testAuth.snapshot().toString()
            mainNow {
                activity.nativeVault.exportAccount("01".repeat(32)) {
                    val exported = it.getOrThrow()
                    check(exported.second == AndroidQrLifetime.Untimed)
                    account = exported.first
                }
            }
            await { account != null }
            check(E2EVaultKeys.protectedReads.get() == readsBeforeAccount)
            check(activity.testAuth.snapshot().toString() == authenticationBeforeAccount)
            val expected = targetContext.assets.open("native-vault/compiled-account-export.cbor").use { it.readBytes() }
            check(account!!.contentEquals(expected))
            mainNow { activity.nativeVault.discardResponse { check(it.isSuccess) } }
            await { !activity.nativeVault.isBusy }
            check(account!!.all { it == 0.toByte() })

            stage = "protected scan adoption and exact transfer"
            verifyProtectedScanTransfer(activity, expected)
            report.putBoolean("nativeReviewScanTransfer", true)

            stage = "unbound public fixture review admission rejection"
            mainNow {
                val request = targetContext.assets.open("native-vault/request.cbor").use { it.readBytes() }
                val command = JSONObject().put("op", "open").put("account", hex(expected))
                    .put("request", hex(request)).toString().encodeToByteArray()
                val opened = NativeBridge.call(command)
                val unboundReview = try { JSONObject(opened.toString(Charsets.UTF_8)) }
                    finally { request.fill(0); command.fill(0); opened.fill(0) }
                check(unboundReview.getBoolean("ok"))
                val unboundBinding = listOf("handle", "requestDigest", "reviewHash", "effectHash")
                    .flatMap { decodeHex(unboundReview.getString(it)).toList() }.toByteArray()
                val packet = try { NativeBridge.beginNativeOperation(unboundBinding) }
                    finally { unboundBinding.fill(0) }
                try {
                    val status = packet.takeIf { it.size >= 4 }?.let { ByteBuffer.wrap(it).int }
                    val productionRejection = runCatching { consumeNativeBeginPacket(packet.copyOf()) }.exceptionOrNull()
                    report.putString("unboundReviewBeginDiagnostic", JSONObject()
                        .put("stage", "beginNativeOperation").put("packetSize", packet.size)
                        .put("nativeStatus", status).put("productionKnownRejection", productionRejection is VaultBeginRejection)
                        .toString())
                    check(packet.size == 36 && status == 15)
                    check((4 until packet.size).all { packet[it] == 0.toByte() })
                    check(productionRejection is VaultBeginRejection)
                } finally { packet.fill(0) }
            }
            stage = "native viewing-bound review admission"
            val readsBeforeReview = E2EVaultKeys.protectedReads.get()
            val authenticationBeforeReview = activity.testAuth.snapshot().toString()
            var scanResult: Result<AndroidQrLifetimeLease?>? = null
            mainNow { activity.nativeVault.beginReviewScan { scanResult = it } }
            await { scanResult != null }
            val borrowedScan = checkNotNull(scanResult!!.getOrThrow()).also {
                check(it.lifetime == AndroidQrLifetime.Untimed)
            }.lease
            val scanHandle = borrowedScan.copyOf()
            var transferResult: Result<Unit>? = null
            mainNow { activity.nativeVault.transferReviewScan(scanHandle) { transferResult = it } }
            await { transferResult != null && !activity.nativeVault.isBusy }
            transferResult!!.getOrThrow()
            check(borrowedScan.all { it == 0.toByte() })
            val requestFrames = targetContext.assets.open("native-vault/request-frames.json").use {
                JSONObject(it.readBytes().toString(Charsets.UTF_8)).getJSONArray("frames")
            }
            check(requestFrames.length() in 1..128)
            lateinit var review: JSONObject
            try {
                for (index in 0 until requestFrames.length()) mainNow {
                    val command = JSONObject().put("op", "scanframe").put("handle", hex(scanHandle))
                        .put("fragment", requestFrames.getString(index)).toString().encodeToByteArray()
                    val packet = NativeBridge.call(command)
                    try { review = JSONObject(packet.toString(Charsets.UTF_8)) }
                    finally { command.fill(0); packet.fill(0) }
                    check(review.getBoolean("ok"))
                }
                check(review.has("review") && review.getString("handle") == hex(scanHandle))
            } finally { scanHandle.fill(0) }
            check(activity.testAuth.snapshot().toString() == authenticationBeforeReview)
            check(E2EVaultKeys.protectedReads.get() == readsBeforeReview)
            val signingDeadline = android.os.SystemClock.elapsedRealtime() + 120_000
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
            enterAndRestore(activity)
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
            accountQrFailureDiagnostic?.let {
                report.putString("accountQrFailureDiagnostic", it)
            }
            if (appFlow && !independentBatch && !multipleRecipient) {
                currentActivity?.let { activity ->
                    val diagnostic = activity.pairingBoundaryDiagnostic.report(stage, error).toString()
                    check(diagnostic.toByteArray().size in 1..2048)
                    report.putString("pairingBoundaryFailureDiagnostic", diagnostic)
                }
            }
            if (sharedSpendPath || signingRoundPath || signingRoundLifetimePath || signingFaultsPath) {
                runCatching {
                    currentActivity?.let { activity ->
                        report.putString(
                            "sharedSpendFailureDiagnostic",
                            sendSharedSpendFailureDiagnostic(activity, stage, error).toString(),
                        )
                    }
                }.onFailure { diagnosticFailure ->
                    report.putString(
                        "sharedSpendFailureDiagnosticError",
                        diagnosticFailure.javaClass.simpleName,
                    )
                }
            }
            if (signingRoundPath || signingRoundLifetimePath) {
                runCatching {
                    report.putString("signingRoundCompletedCases", (signingRoundCompletedCases ?: org.json.JSONArray()).toString())
                    var previewDiagnostic: JSONObject? = null
                    currentActivity?.let { activity -> mainNow {
                        previewDiagnostic = activity.previewHandoffRuntimeDiagnostic()
                    } }
                    report.putString("signingRoundFailureDiagnostic", JSONObject()
                        .put("partial", true)
                        .put("stage", stage)
                        .put("currentRound", currentActivity?.signingRoundRuntimeDiagnostic())
                        .put("previewHandoff", previewDiagnostic ?: JSONObject.NULL)
                        .put("frameCaptureProgress", signingRoundFrameCaptureProgress)
                        .put("qrCropDecodeFailure", qrCropDecodeFailure ?: JSONObject.NULL)
                        .put("failedQrRaster", failedQrRaster ?: JSONObject.NULL)
                        .toString())
                }.onFailure { diagnosticFailure ->
                    report.putString("signingRoundDiagnosticError", diagnosticFailure.javaClass.simpleName)
                }
            }
            if (canonicalPairedPath) {
                runCatching {
                    val activity = checkNotNull(currentActivity)
                    val diagnostic = JSONObject()
                        .put("syntheticOnly", true)
                        .put("stage", stage)
                        .put("exceptionClass", error.javaClass.name)
                        .put("nativeMatrix", canonicalPairedMatrixEvidence ?: JSONObject.NULL)
                        .put("frameCaptureProgress", signingRoundFrameCaptureProgress ?: JSONObject.NULL)
                        .put("qrCropDecodeFailure", qrCropDecodeFailure ?: JSONObject.NULL)
                        .put("failedQrRaster", failedQrRaster ?: JSONObject.NULL)
                        .put("runtime", canonicalPairedResponseDiagnostic(activity))
                    val file = preserveCanonicalDiagnostic(
                        activity, checkNotNull(canonicalPairedNamespace),
                        "response-failure-diagnostic.json", diagnostic,
                    )
                    report.putString("canonicalPairedFailureDiagnostic", file.toString())
                }.onFailure { failure ->
                    report.putString("canonicalPairedFailureDiagnosticError", failure.javaClass.simpleName)
                }
            }
            if (signingFaultsPath) {
                runCatching {
                    report.putString("signingFaultPartialEvidence", JSONObject()
                        .put("partial", true)
                        .put("completedCases", signingFaultCompletedCases ?: org.json.JSONArray())
                        .put("stage", stage)
                        .put("current", currentActivity?.signingFaultRuntimeDiagnostic())
                        .toString())
                }.onFailure { diagnosticFailure ->
                    report.putString("signingFaultDiagnosticError", diagnosticFailure.javaClass.simpleName)
                }
            }
            val location = error.stackTrace.firstOrNull { it.className.startsWith("com.chainapsis.seal") }
            report.putString("stream", "Native recovery component failed: ${error.javaClass.simpleName} ${(error as? VaultFailure)?.code?.name ?: ""} during $stage at ${location?.methodName}:${location?.lineNumber}; detail ${error.message?.take(160) ?: "none"}; file ${currentActivity?.fileFailure ?: "none"}\n")
            finish(Activity.RESULT_CANCELED, report)
        }
    }

    private fun recordWalkthroughLifecycle(activity: Activity, event: String,
        restoredState: Boolean? = null, incomingIntentFlags: Int? = null) {
        if (walkthroughCase == null || activity !is E2EMainActivity) return
        // Test-only lifecycle metadata; never inspect views, words or exception messages.
        val entry = runCatching {
            val config = activity.resources.configuration
            JSONObject().put("event", event)
                .put("activityIdentity", System.identityHashCode(activity))
                .put("taskId", activity.taskId)
                .put("elapsedRealtimeMillis", SystemClock.elapsedRealtime())
                .put("isChangingConfigurations", activity.isChangingConfigurations)
                .put("changingConfigurationsMask", java.lang.Integer.toUnsignedLong(activity.changingConfigurations))
                .put("isFinishing", activity.isFinishing).put("isDestroyed", activity.isDestroyed)
                .put("requestedOrientation", activity.requestedOrientation)
                .put("intentFlags", java.lang.Integer.toUnsignedLong(activity.intent.flags))
                .put("restoredState", restoredState ?: JSONObject.NULL)
                .put("incomingIntentFlags", incomingIntentFlags?.let(java.lang.Integer::toUnsignedLong) ?: JSONObject.NULL)
                .put("configuration", JSONObject()
                    .put("orientation", config.orientation).put("uiMode", config.uiMode)
                    .put("densityDpi", config.densityDpi).put("fontScale", config.fontScale.toDouble())
                    .put("screenWidthDp", config.screenWidthDp).put("screenHeightDp", config.screenHeightDp)
                    .put("smallestScreenWidthDp", config.smallestScreenWidthDp)
                    .put("screenLayout", config.screenLayout).put("colorMode", config.colorMode)
                    .put("touchscreen", config.touchscreen).put("keyboard", config.keyboard)
                    .put("keyboardHidden", config.keyboardHidden).put("hardKeyboardHidden", config.hardKeyboardHidden)
                    .put("navigation", config.navigation).put("navigationHidden", config.navigationHidden)
                    .put("mcc", config.mcc).put("mnc", config.mnc)
                    .put("locales", config.locales.toLanguageTags()).apply {
                        if (android.os.Build.VERSION.SDK_INT >= 31) put("fontWeightAdjustment", config.fontWeightAdjustment)
                    })
        }.getOrNull()
        synchronized(walkthroughLifecycleLock) {
            if (entry == null) walkthroughLifecycleCollectionFailed = true
            else if (walkthroughLifecycleEvents.length() < 32) walkthroughLifecycleEvents.put(entry)
            else walkthroughLifecycleTruncated = true
        }
    }

    private fun walkthroughLifecycleEvidence(): JSONObject = synchronized(walkthroughLifecycleLock) {
        JSONObject().put("limit", 32)
            .put("events", JSONArray(walkthroughLifecycleEvents.toString()))
            .put("truncated", walkthroughLifecycleTruncated)
            .put("collectionFailed", walkthroughLifecycleCollectionFailed)
    }

    override fun callActivityOnCreate(activity: Activity, state: Bundle?) {
        super.callActivityOnCreate(activity, state)
        recordWalkthroughLifecycle(activity, "onCreate", restoredState = state != null)
    }

    override fun callActivityOnCreate(activity: Activity, state: Bundle?, persistentState: android.os.PersistableBundle?) {
        super.callActivityOnCreate(activity, state, persistentState)
        recordWalkthroughLifecycle(activity, "onCreatePersistent", restoredState = state != null)
    }

    override fun callActivityOnNewIntent(activity: Activity, intent: Intent) {
        super.callActivityOnNewIntent(activity, intent)
        recordWalkthroughLifecycle(activity, "onNewIntent", incomingIntentFlags = intent.flags)
    }

    override fun callActivityOnResume(activity: Activity) {
        super.callActivityOnResume(activity)
        recordWalkthroughLifecycle(activity, "onResume")
    }

    override fun callActivityOnPause(activity: Activity) {
        super.callActivityOnPause(activity)
        recordWalkthroughLifecycle(activity, "onPause")
    }

    override fun callActivityOnUserLeaving(activity: Activity) {
        super.callActivityOnUserLeaving(activity)
        recordWalkthroughLifecycle(activity, "onUserLeaving")
    }

    override fun callActivityOnDestroy(activity: Activity) {
        super.callActivityOnDestroy(activity)
        recordWalkthroughLifecycle(activity, "onDestroy")
    }

    override fun callActivityOnStop(activity: Activity) {
        super.callActivityOnStop(activity)
        if (signingFaultsPath && activity === currentActivity &&
            activity is E2EMainActivity &&
            activity.signingFaultScenario == SigningFaultScenario.BACKGROUND_HELD_SIGN_COMPLETION) {
            activity.signingFaultControl.record("backgroundActivityStopped")
            signingFaultStoppedActivity.set(activity)
        }
        recordWalkthroughLifecycle(activity, "onStop")
    }

    private var fixtureNetworkTarget = 1
    private var fixtureNetworkReport: Bundle? = null
    private var fixtureNetworkSelectionRunning = false

    private fun fixtureAmountUnit(): String {
        check(NativeBridge.signerNetwork() == fixtureNetworkTarget)
        return when (fixtureNetworkTarget) {
            1 -> "ZEC"
            2 -> "TAZ"
            else -> error("Unknown fixture network")
        }
    }

    private fun selectFixtureNetworkThroughSettings(report: Bundle) {
        check(targetContext.packageName == "com.chainapsis.seal.e2e")
        check(NativeBridge.signerNetwork() == 1) { "A cold process must start Mainnet" }
        val fixtureNetwork = canonicalPairedSource?.network ?: when {
            passphraseUiOnly -> "mainnet"
            nativeCorpusCase?.startsWith("mainnet-") == true -> "mainnet"
            nativeImmediateCase?.startsWith("main-") == true -> "mainnet"
            else -> "testnet"
        }
        check(requestedFixtureNetwork == null || requestedFixtureNetwork == fixtureNetwork)
        check(fixtureNetwork in setOf("mainnet", "testnet"))
        fixtureNetworkTarget = if (fixtureNetwork == "mainnet") 1 else 2
        fixtureNetworkReport = report
        recordFixtureNetworkSelection(selectedThroughSettings = false)
    }

    /** No Flutter wallet exists in these native-component fixtures. Exercise
     * canonical custody staging with public words and label it as native-only. */
    private fun selectPublicNativeComponentNetwork() {
        if (fixtureNetworkTarget == 1) return
        fun body(packet: ByteArray, size: Int): ByteArray = try {
            check(packet.size == size + 4 && ByteBuffer.wrap(packet).int == 0)
            packet.copyOfRange(4, packet.size)
        } finally { packet.fill(0) }
        val words = ByteBuffer.allocate(48).apply { repeat(23) { putShort(0) }; putShort(102) }.array()
        val draft = try { body(NativeBridge.vaultRestore(words), 32) } finally { words.fill(0) }
        val payload = try { body(NativeBridge.vaultCompleteRestore(draft), 80) } finally { draft.fill(0) }
        try {
            check(payload[10] == 1.toByte())
            val install = body(NativeBridge.viewingInstallBegin(), 32)
            val direct = ByteBuffer.allocateDirect(80).apply { put(payload); flip() }
            try {
                check(NativeBridge.vaultViewingInstallPrepare(install, direct) == 0)
                check(NativeBridge.viewingInstallCommit(install) == 0)
            } finally { direct.clear(); repeat(80) { direct.put(0) }; install.fill(0) }
            val generation = ByteArray(32) { 1 }
            check(NativeBridge.networkBindCurrent(generation) == 0)
            val packet = body(NativeBridge.networkSwitchBegin(2, generation), 36)
            val token = packet.copyOfRange(0, 32)
            try {
                check(ByteBuffer.wrap(packet, 32, 4).int == 1)
                check(NativeBridge.networkSwitchPrepare(token, payload) == 0)
                check(NativeBridge.networkSwitchCommit(token) == 0)
            } finally { packet.fill(0); token.fill(0); generation.fill(0) }
        } finally { payload.fill(0) }
    }

    private fun recordFixtureNetworkSelection(selectedThroughSettings: Boolean) {
        fixtureNetworkReport?.putString("runtimeNetworkEntry", JSONObject()
            .put("coldNetwork", "mainnet")
            .put("fixtureNetwork", if (fixtureNetworkTarget == 1) "mainnet" else "testnet")
            .put("observedRuntimeNetwork", if (NativeBridge.signerNetwork() == 1) "mainnet" else "testnet")
            .put("selectedThroughSettings", selectedThroughSettings).toString())
    }

    private fun selectFixtureNetworkAfterWalletReady() {
        if (fixtureNetworkSelectionRunning || NativeBridge.signerNetwork() == fixtureNetworkTarget) return
        check(fixtureNetworkTarget == 2)
        val activity = checkNotNull(currentActivity)
        check(activity.lastInventoryState == VaultInventoryState.LOCKED)
        fixtureNetworkSelectionRunning = true
        try {
            openFlutterSettings()
            awaitFlutterScreen(FlutterScreenId.SETTINGS)
            scrollFlutterToTop()
            awaitFlutterActions(FlutterControlId.SETTINGS_NETWORK)
            clickFlutter(FlutterControlId.SETTINGS_NETWORK)
            clickFlutter(FlutterControlId.SETTINGS_NETWORK_TESTNET_OPTION)
            allow(activity)
            await { NativeBridge.signerNetwork() == fixtureNetworkTarget }
            awaitFlutterScreen(FlutterScreenId.SETTINGS)
            scrollFlutterToTop()
            awaitFlutterActions(FlutterControlId.SETTINGS_NETWORK)
            clickFlutter(FlutterControlId.SETTINGS_NETWORK)
            await {
                val selected = flutterNode(FlutterControlId.SETTINGS_NETWORK_TESTNET_OPTION)
                val mainnet = flutterNode(FlutterControlId.SETTINGS_NETWORK_MAINNET)
                selected?.isSelected == true && mainnet?.isSelected == false &&
                    NativeBridge.signerNetwork() == fixtureNetworkTarget
            }
            clickFlutter(FlutterControlId.ACTION_CLOSE)
            clickFlutter(FlutterControlId.ACTION_BACK)
            awaitFlutter("Zcash testnet")
            revealFlutter("Scan request")
            recordFixtureNetworkSelection(selectedThroughSettings = true)
        } finally { fixtureNetworkSelectionRunning = false }
    }

    private fun fixtureIntent(
        appFaultScenario: AppFaultScenario? = null,
        signingFaultScenario: SigningFaultScenario? = null,
        sourcePartBoundaryScenario: SourcePartBoundaryScenario? = null,
        intakeBudgetScenario: String? = null,
        byteBoundaryScenario: String? = null,
    ) =
        Intent(targetContext, E2EMainActivity::class.java)
        .putExtra("vaultMultipleRecipient", multipleRecipient)
        .putExtra("vaultIndependentBatch", independentBatch)
        .putExtra("vaultNativeProducerProfile", nativeProducerProfile)
        .putExtra("vaultNativeCorpusCase", nativeCorpusCase)
        .putExtra("vaultNativeImmediateCase", nativeImmediateCase)
        .putExtra("vaultDirectDiceLane", diceDirectPath)
        .putExtra("vaultAppFaultScenario", appFaultScenario?.wireName)
        .putExtra("vaultSourcePartBoundaryScenario", sourcePartBoundaryScenario?.wireName)
        .putExtra("vaultIntakeBudgetScenario", intakeBudgetScenario)
        .putExtra("vaultByteBoundaryScenario", byteBoundaryScenario)
        .putExtra("vaultSigningFaultScenario", signingFaultScenario?.wireName)

    private fun runAppFaults(report: Bundle) {
        check(targetContext.packageName == "com.chainapsis.seal.e2e")
        val root = targetContext.noBackupFilesDir.toPath().resolve("e2e-recovery")
        Files.deleteIfExists(root.resolve("vault/vault.bin"))
        Files.deleteIfExists(root.resolve("vault/vault.expected"))
        Files.deleteIfExists(root.resolve("key-marker"))

        var activity = startActivitySync(
            fixtureIntent().addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        ) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()
        stage = "app-fault public fixture restoration"
        verifyAppNavigation(activity)
        enterAndRestore(activity)
        allow(activity)
        awaitSharedSpendHome(expectedHeading = "Connect your wallet app")

        val cases = org.json.JSONArray()
        val ordered = listOf(
            AppFaultScenario.WRONG_ACCOUNT,
            AppFaultScenario.WRONG_NETWORK,
            AppFaultScenario.MALFORMED_INPUT,
            AppFaultScenario.VALID_A_REVIEW_CANCEL,
        )
        ordered.forEach { scenario ->
            mainNow { activity.finish() }
            await { activity.isDestroyed }
            activity = startActivitySync(
                fixtureIntent(scenario).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            ) as E2EMainActivity
            currentActivity = activity
            waitForIdleSync()
            awaitSharedSpendHome()
            E2EVaultKeys.protectedReads.set(0)
            mainNow {
                activity.testAuth.resetEvidence()
                activity.appFaultCounters.reset()
            }

            stage = "app-fault ${scenario.wireName} scan"
            scrollFlutterToTop()
            clickFlutter(FlutterControlId.ACTION_SCAN_REQUEST)
            when (scenario) {
                AppFaultScenario.VALID_A_REVIEW_CANCEL -> {
                    awaitFlutterScreenText(FlutterScreenId.REVIEW, "Review payment")
                    check(activity.appFaultCounters.reviewProtectedReads.get() == 0)
                    check(uiAutomation.performGlobalAction(
                        android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_BACK,
                    ))
                    awaitSharedSpendHome()
                }
                AppFaultScenario.WRONG_ACCOUNT -> {
                    awaitFlutter("Couldn't verify this request")
                    awaitAppFaultRetired(activity)
                }
                AppFaultScenario.WRONG_NETWORK,
                AppFaultScenario.MALFORMED_INPUT -> {
                    awaitFlutter("Couldn't verify this request")
                    awaitAppFaultRetired(activity)
                }
            }

            val runtime = activity.appFaultRuntimeDiagnostic()
            check(runtime.getInt("requestOwnersAfter") == 0)
            check(runtime.getInt("cameraOwnersAfter") == 0)
            check(runtime.getInt("cameraStarts") == 1)
            check(runtime.getInt("cameraStops") == 1)
            check(runtime.getInt("deliveredFrames") > 0)
            check(runtime.getInt("signProtectedReads") == 0)
            check(runtime.getInt("finishCalls") == 0)
            check(runtime.getInt("renderCalls") == 0)
            check(!runtime.getBoolean("responseRetained"))
            check(!runtime.getBoolean("frameRetained"))
            check(!runtime.getBoolean("cleanupFault"))
            if (scenario in setOf(AppFaultScenario.WRONG_NETWORK, AppFaultScenario.MALFORMED_INPUT)) {
                check(runtime.getInt("reviewProtectedReads") == 0)
                check(runtime.getInt("reviewNativeCalls") == 0)
                check(activity.testAuth.snapshot().length() == 0)
            } else {
                check(runtime.getInt("reviewProtectedReads") == 0)
                check(runtime.getInt("reviewNativeCalls") == 1)
                check(activity.testAuth.snapshot().length() == 0)
            }
            if (scenario != AppFaultScenario.VALID_A_REVIEW_CANCEL) {
                check(flutterNode("Review payment") == null)
            }

            mainNow { activity.pauseAppFaultReplacementFrames() }
            if (scenario != AppFaultScenario.VALID_A_REVIEW_CANCEL) {
                clickFlutter(FlutterControlId.ACTION_CLOSE_REQUEST)
            }
            awaitSharedSpendHome()
            scrollFlutterToTop()
            clickFlutter(FlutterControlId.ACTION_SCAN_REQUEST)
            await {
                val control = activity.appFaultRuntimeDiagnostic()
                activity.hasActiveAppFaultReplacementCamera() &&
                    control.getInt("requestOwnersAfter") == 1 &&
                    control.getInt("cameraOwnersAfter") == 1 &&
                    control.getInt("cameraStarts") == 2
            }
            lateinit var staleCallback: org.json.JSONObject
            mainNow { staleCallback = activity.dispatchRetiredAppFaultCameraFrame() }
            check(staleCallback.getString("callbackKind") == "native_camera_frame")
            check(!staleCallback.getBoolean("staleCallbackAccepted"))
            check(staleCallback.getBoolean("replacementOwnerPreserved"))
            check(uiAutomation.performGlobalAction(
                android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_BACK,
            ))
            awaitSharedSpendHome()
            awaitAppFaultRetired(activity)
            val finalRuntime = activity.appFaultRuntimeDiagnostic()
            check(finalRuntime.getInt("requestOwnersAfter") == 0)
            check(finalRuntime.getInt("cameraOwnersAfter") == 0)
            check(finalRuntime.getInt("cameraStarts") == 2)
            check(finalRuntime.getInt("cameraStops") == 2)
            check(finalRuntime.getInt("reviewProtectedReads") == runtime.getInt("reviewProtectedReads"))
            check(finalRuntime.getInt("reviewNativeCalls") == runtime.getInt("reviewNativeCalls"))
            check(finalRuntime.getInt("signProtectedReads") == 0)
            check(finalRuntime.getInt("finishCalls") == 0)
            check(finalRuntime.getInt("renderCalls") == 0)
            cases.put(org.json.JSONObject()
                .put("id", scenario.wireName)
                .put("terminal", when (scenario) {
                    AppFaultScenario.WRONG_ACCOUNT -> "rejected"
                    AppFaultScenario.WRONG_NETWORK -> "invalid_rejected"
                    AppFaultScenario.MALFORMED_INPUT -> "malformed_rejected"
                    AppFaultScenario.VALID_A_REVIEW_CANCEL -> "review_cancelled"
                })
                .put("uiObserved", true)
                .put("requestOwnersAfter", finalRuntime.getInt("requestOwnersAfter"))
                .put("cameraOwnersAfter", finalRuntime.getInt("cameraOwnersAfter"))
                .put("reviewProtectedReads", finalRuntime.getInt("reviewProtectedReads"))
                .put("signProtectedReads", finalRuntime.getInt("signProtectedReads"))
                .put("finishCalls", finalRuntime.getInt("finishCalls"))
                .put("renderCalls", finalRuntime.getInt("renderCalls"))
                .put("responseRetained", finalRuntime.getBoolean("responseRetained"))
                .put("frameRetained", finalRuntime.getBoolean("frameRetained"))
                .put("staleCallbackAccepted", staleCallback.getBoolean("staleCallbackAccepted"))
                .put("replacementOwnerPreserved", staleCallback.getBoolean("replacementOwnerPreserved"))
                .put("cleanupFault", finalRuntime.getBoolean("cleanupFault")))
        }
        val evidence = org.json.JSONObject()
            .put("schema", "seal.android-app-faults.v3")
            .put("syntheticCustodyOnly", true)
            .put("fixtureSchema", "vizor.app-fault-fixtures.v2")
            .put("callbackKind", "native_camera_frame")
            .put("cases", cases)
        report.putString("appFaultEvidence", evidence.toString())
        finish(Activity.RESULT_OK, report)
    }

    private fun runByteBoundaries(report: Bundle) {
        check(targetContext.packageName == "com.chainapsis.seal.e2e")
        val root = targetContext.noBackupFilesDir.toPath().resolve("e2e-recovery")
        Files.deleteIfExists(root.resolve("vault/vault.bin"))
        Files.deleteIfExists(root.resolve("vault/vault.expected"))
        Files.deleteIfExists(root.resolve("key-marker"))
        val manifestBytes = E2EByteBoundaryInput.read(targetContext.assets, "manifest.json", 16 * 1024)
        val manifest = JSONObject(manifestBytes.toString(Charsets.UTF_8))
        check(manifest.getString("schema") == "seal.byte-boundary-fixtures.v1")
        var activity = startActivitySync(fixtureIntent().addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()
        stage = "byte boundary public fixture restoration"
        verifyAppNavigation(activity)
        enterAndRestore(activity)
        allow(activity)
        awaitSharedSpendHome(expectedHeading = "Connect your wallet app")
        val evidenceCases = org.json.JSONArray()
        val handles = mutableSetOf<String>()
        E2EByteBoundaryInput.sequence.forEach { id ->
            mainNow { activity.finish() }
            await { activity.isDestroyed }
            activity = startActivitySync(
                fixtureIntent(byteBoundaryScenario = id).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            ) as E2EMainActivity
            currentActivity = activity
            waitForIdleSync()
            awaitSharedSpendHome()
            val input = checkNotNull(activity.byteBoundaryInput)
            E2EVaultKeys.protectedReads.set(0)
            mainNow { activity.testAuth.resetEvidence(); activity.appFaultCounters.reset() }
            stage = "byte boundary $id scan"
            scrollFlutterToTop()
            clickFlutter(FlutterControlId.ACTION_SCAN_REQUEST)
            var reviewMatched = false
            if (input.reviews) {
                awaitFlutterScreenText(FlutterScreenId.REVIEW, "Review migration")
                val expectedReview = checkNotNull(input.expectedReview)
                val packet = checkNotNull(activity.sharedSpendReviewPacket)
                check(packet.size == SharedSpendBinding.BYTES + expectedReview.size)
                reviewMatched = packet.copyOfRange(SharedSpendBinding.BYTES, packet.size).contentEquals(expectedReview)
                check(reviewMatched)
                packet.fill(0)
                activity.sharedSpendReviewPacket = null
                check(uiAutomation.performGlobalAction(
                    android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_BACK,
                ))
                awaitSharedSpendHome()
            } else {
                awaitFlutter(if (input.expected.getString("expectedTerminal") == "resource_limit")
                    "Return to your wallet app to prepare a new request."
                    else "Couldn't verify this request")
                if (input.expected.getString("expectedTerminal") == "resource_limit") {
                    clickFlutter(FlutterControlId.ACTION_CLOSE_REQUEST)
                    awaitSharedSpendHome()
                }
            }
            awaitAppFaultRetired(activity)
            val runtime = activity.appFaultRuntimeDiagnostic()
            check(runtime.getInt("requestOwnersAfter") == 0 && runtime.getInt("cameraOwnersAfter") == 0)
            check(runtime.getInt("cameraStarts") == 1 && runtime.getInt("cameraStops") == 1)
            check(runtime.getInt("deliveredFrames") == input.attempts)
            check(runtime.getInt("reviewProtectedReads") == 0)
            check(runtime.getInt("reviewNativeCalls") == if (input.reviews) 1 else 0)
            check(runtime.getInt("signProtectedReads") == 0 && runtime.getInt("finishCalls") == 0)
            check(runtime.getInt("renderCalls") == 0 && !runtime.getBoolean("responseRetained"))
            check(!runtime.getBoolean("frameRetained") && !runtime.getBoolean("cleanupFault"))
            check(activity.testAuth.snapshot().length() == 0)
            val capture = checkNotNull(activity.byteBoundaryCapture).snapshot()
            check(handles.add(capture.getString("ownerHandle")))
            evidenceCases.put(capture.put("runtime", runtime)
                .put("errorCopyObserved", !input.reviews)
                .put("reviewMatchedExpected", reviewMatched)
                .put("expectedReviewSha256", input.expected.opt("expectedReviewSha256"))
                .put("authenticationEvents", activity.testAuth.snapshot().length()))
            input.expectedReview?.fill(0)
        }
        check(handles.size == 7)
        report.putString("byteBoundaryEvidence", JSONObject()
            .put("schema", "seal.android-byte-boundaries.v1")
            .put("syntheticCustodyOnly", true).put("decodedFramesInjected", true)
            .put("sourceRequestSha256", manifest.getString("sourceRequestSha256"))
            .put("fixtureManifestSha256", sha256(manifestBytes))
            .put("cases", evidenceCases).toString())
        finish(Activity.RESULT_OK, report)
    }

    private fun runIntakeBudgets(report: Bundle) {
        check(targetContext.packageName == "com.chainapsis.seal.e2e")
        val root = targetContext.noBackupFilesDir.toPath().resolve("e2e-recovery")
        Files.deleteIfExists(root.resolve("vault/vault.bin"))
        Files.deleteIfExists(root.resolve("vault/vault.expected"))
        Files.deleteIfExists(root.resolve("key-marker"))
        val manifestBytes = E2EIntakeBudgetInput.read(targetContext.assets, "manifest.json", 16 * 1024)
        val manifest = JSONObject(manifestBytes.toString(Charsets.UTF_8))
        check(manifest.getString("schema") == "seal.intake-budget-fixtures.v1")
        val expectedReview = E2EIntakeBudgetInput.read(targetContext.assets, "expected-review.json", 16 * 1024)
        check(sha256(expectedReview) == manifest.getString("expectedReviewSha256"))
        val request = E2EIntakeBudgetInput.read(targetContext.assets, "request.cbor", 32 * 1024)
        check(sha256(request) == manifest.getString("requestSha256") && request.size == 20783)
        request.fill(0)
        var activity = startActivitySync(fixtureIntent().addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()
        stage = "intake budget public fixture restoration"
        verifyAppNavigation(activity)
        enterAndRestore(activity)
        allow(activity)
        awaitSharedSpendHome(expectedHeading = "Connect your wallet app")
        val evidenceCases = org.json.JSONArray()
        val handles = mutableSetOf<String>()
        E2EIntakeBudgetInput.failureIds.forEach { failureId ->
            listOf(failureId, "$failureId-recovery").forEach { id ->
                mainNow { activity.finish() }
                await { activity.isDestroyed }
                activity = startActivitySync(
                    fixtureIntent(intakeBudgetScenario = id).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                ) as E2EMainActivity
                currentActivity = activity
                waitForIdleSync()
                awaitSharedSpendHome()
                val input = checkNotNull(activity.intakeBudgetInput)
                E2EVaultKeys.protectedReads.set(0)
                mainNow { activity.testAuth.resetEvidence(); activity.appFaultCounters.reset() }
                stage = "intake budget $id scan"
                scrollFlutterToTop()
                clickFlutter(FlutterControlId.ACTION_SCAN_REQUEST)
                var reviewMatched = false
                if (input.recovery) {
                    awaitFlutterScreenText(FlutterScreenId.REVIEW, "Review migration")
                    val packet = checkNotNull(activity.sharedSpendReviewPacket)
                    check(packet.size == SharedSpendBinding.BYTES + expectedReview.size)
                    reviewMatched = packet.copyOfRange(SharedSpendBinding.BYTES, packet.size).contentEquals(expectedReview)
                    check(reviewMatched)
                    packet.fill(0)
                    activity.sharedSpendReviewPacket = null
                    check(uiAutomation.performGlobalAction(
                        android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_BACK,
                    ))
                    awaitSharedSpendHome()
                } else {
                    awaitFlutter("Return to your wallet app to prepare a new request.")
                    clickFlutter(FlutterControlId.ACTION_CLOSE_REQUEST)
                    awaitSharedSpendHome()
                }
                awaitAppFaultRetired(activity)
                val runtime = activity.appFaultRuntimeDiagnostic()
                check(runtime.getInt("requestOwnersAfter") == 0 && runtime.getInt("cameraOwnersAfter") == 0)
                check(runtime.getInt("cameraStarts") == 1 && runtime.getInt("cameraStops") == 1)
                check(runtime.getInt("deliveredFrames") == input.attempts)
                check(runtime.getInt("reviewProtectedReads") == 0)
                check(runtime.getInt("reviewNativeCalls") == if (input.recovery) 1 else 0)
                check(runtime.getInt("signProtectedReads") == 0 && runtime.getInt("finishCalls") == 0)
                check(runtime.getInt("renderCalls") == 0 && !runtime.getBoolean("responseRetained"))
                check(!runtime.getBoolean("frameRetained") && !runtime.getBoolean("cleanupFault"))
                check(activity.testAuth.snapshot().length() == 0)
                val capture = checkNotNull(activity.intakeBudgetCapture).snapshot()
                check(handles.add(capture.getString("ownerHandle")))
                evidenceCases.put(capture.put("runtime", runtime)
                    .put("resourceLimitCopyObserved", !input.recovery)
                    .put("reviewMatchedExpected", reviewMatched)
                    .put("authenticationEvents", activity.testAuth.snapshot().length()))
            }
        }
        expectedReview.fill(0)
        check(handles.size == 8)
        report.putString("intakeBudgetEvidence", JSONObject()
            .put("schema", "seal.android-intake-budget.v1")
            .put("syntheticCustodyOnly", true).put("decodedFramesInjected", true)
            .put("requestSha256", manifest.getString("requestSha256"))
            .put("expectedReviewSha256", manifest.getString("expectedReviewSha256"))
            .put("decodedAsciiBoundary", "direct-native-jni-length-guard")
            .put("cases", evidenceCases).toString())
        finish(Activity.RESULT_OK, report)
    }

    private fun runSourcePartBoundary(report: Bundle) {
        check(targetContext.packageName == "com.chainapsis.seal.e2e")
        val root = targetContext.noBackupFilesDir.toPath().resolve("e2e-recovery")
        Files.deleteIfExists(root.resolve("vault/vault.bin"))
        Files.deleteIfExists(root.resolve("vault/vault.expected"))
        Files.deleteIfExists(root.resolve("key-marker"))

        val manifestBytes = targetContext.assets.open("source-part-boundary/manifest.json").use {
            it.readBytes()
        }
        val manifest = JSONObject(manifestBytes.toString(Charsets.UTF_8))
        check(manifest.keys().asSequence().toSet() == setOf(
            "schema", "syntheticOnly", "sourceBuilder", "referenceWallet",
            "sourcePairingSha256", "accountCommitment", "requestBytes", "requestSha256",
            "reviewOracleSha256", "memberCount", "requiredSignatures", "sourcePartLimit",
            "sameCanonicalRequestForEveryCarrier", "cases", "scope", "notEstablished",
        ))
        check(manifest.getString("schema") == "seal.source-part-boundary-fixtures.v2")
        check(manifest.getBoolean("syntheticOnly"))
        check(manifest.getString("sourceBuilder") ==
            "public-testnet-paired-orchard-transparent-signing-round-v1")
        check(manifest.getString("referenceWallet") ==
            "testnet-bip39-zero256-empty-passphrase-account-0")
        check(manifest.getInt("memberCount") == 39)
        check(manifest.getInt("requiredSignatures") == 94)
        check(manifest.getInt("sourcePartLimit") == 180)
        check(manifest.getBoolean("sameCanonicalRequestForEveryCarrier"))
        val fixtureCases = manifest.getJSONArray("cases")
        check(fixtureCases.length() == 3)
        val expectedParts = mapOf(
            "at-source-limit" to 180,
            "over-source-limit" to 181,
            "recovery-request" to 88,
        )
        expectedParts.forEach { (name, count) ->
            val item = (0 until fixtureCases.length()).map { fixtureCases.getJSONObject(it) }
                .single { it.getString("case") == name }
            check(item.getInt("primarySourceParts") == count)
            check(item.getBoolean("firstFrameRejects") == (name == "over-source-limit"))
        }
        val reviewOracleBytes = targetContext.assets.open(
            "source-part-boundary/expected-review-oracle.json",
        ).use { it.readBytes() }
        check(sha256(reviewOracleBytes) == manifest.getString("reviewOracleSha256"))
        val reviewOracle = JSONObject(reviewOracleBytes.toString(Charsets.UTF_8))
        check(reviewOracle.getString("schema") == "seal.signing-round-review-oracle.v1")
        check(reviewOracle.getString("profile") == "signing_round_v1")
        check(reviewOracle.getString("purpose") == "payment")
        check(reviewOracle.getJSONArray("members").length() == manifest.getInt("memberCount"))
        val request = targetContext.assets.open("source-part-boundary/request.cbor").use { it.readBytes() }
        check(request.size == manifest.getInt("requestBytes"))
        check(sha256(request) == manifest.getString("requestSha256"))
        request.fill(0)

        fun matchesExpectedJson(expected: Any?, actual: Any?): Boolean = when {
            expected === JSONObject.NULL -> actual === JSONObject.NULL || actual == null
            expected is JSONObject && actual is JSONObject -> {
                val keys = expected.keys().asSequence().toSet()
                actual.keys().asSequence().toSet() == keys && keys.all { key ->
                    matchesExpectedJson(expected.get(key), actual.get(key))
                }
            }
            expected is JSONArray && actual is JSONArray ->
                expected.length() == actual.length() && (0 until expected.length()).all { index ->
                    matchesExpectedJson(expected.get(index), actual.get(index))
                }
            expected is Number && actual is Number -> expected.toLong() == actual.toLong()
            else -> expected == actual
        }

        fun signingRoundOracle(actual: Map<String, Any?>): JSONObject {
            fun objectValue(value: Any?): Map<*, *> = value as? Map<*, *>
                ?: error("Expected signing-round review object")
            fun arrayValue(value: Any?): List<*> = value as? List<*>
                ?: error("Expected signing-round review array")
            fun projectedPool(value: Any?) = objectValue(value).let { pool -> JSONObject()
                .put("pool", pool["pool"])
                .put("inputZat", pool["input_zat"])
                .put("ownedOutputZat", pool["owned_output_zat"])
                .put("externalOutputZat", pool["external_output_zat"])
                .put("netZat", pool["net_zat"])
            }
            fun projectedSignature(value: Any?) = objectValue(value).let { signature -> JSONObject()
                .put("pool", signature["pool"])
                .put("actionIndex", signature["action_index"])
            }
            val geometry = objectValue(actual["projected_response_geometry"])
            val content = objectValue(actual["content"])
            val members = JSONArray(arrayValue(content["members"]).map { entry ->
                val member = objectValue(entry)
                val review = objectValue(member["review"])
                JSONObject()
                    .put("globalOrdinal", member["global_ordinal"])
                    .put("requestId", review["request_id"])
                    .put("requestDigest", review["request_digest"])
                    .put("reviewHash", review["review_hash"])
                    .put("network", review["network"])
                    .put("accountCommitment", review["account_commitment"])
                    .put("effectHash", review["effect_hash"])
                    .put("shieldedSighash", review["shielded_sighash"])
                    .put("requiredSignatures", JSONArray(
                        arrayValue(review["required_signatures"]).map(::projectedSignature),
                    ))
            })
            val intermediates = JSONArray(arrayValue(content["verified_intermediates"]).map { entry ->
                objectValue(entry).let { value -> JSONObject()
                    .put("parentOrdinal", value["parent_ordinal"])
                    .put("pool", value["pool"])
                    .put("actionIndex", value["action_index"])
                    .put("valueZat", value["value_zat"])
                }
            })
            return JSONObject()
                .put("schema", "seal.signing-round-review-oracle.v1")
                .put("profile", actual["profile"])
                .put("purpose", actual["purpose"])
                .put("operationId", actual["operation_id"])
                .put("manifestDigest", actual["manifest_digest"])
                .put("roundIndex", actual["round_index"])
                .put("roundCount", actual["roundCount"])
                .put("firstOrdinal", actual["first_ordinal"])
                .put("endOrdinal", actual["end_ordinal"])
                .put("expectedPrefixDigest", actual["expected_prefix_digest"] ?: JSONObject.NULL)
                .put("projectedPrefixDigest", actual["projected_prefix_digest"])
                .put("finalRound", actual["final_round"])
                .put("reviewBinding", actual["review_binding"])
                .put("projectedResponse", JSONObject()
                    .put("canonicalBytes", geometry["canonical_bytes"])
                    .put("fragmentCount", geometry["fragment_count"]))
                .put("feeZat", content["fee_zat"])
                .put("totalLeavingZat", content["total_leaving_zat"])
                .put("pools", JSONArray(arrayValue(content["pools"]).map(::projectedPool)))
                .put("verifiedIntermediates", intermediates)
                .put("members", members)
        }

        var activity = startActivitySync(
            fixtureIntent().addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        ) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()
        stage = "source-part boundary public fixture restoration"
        verifyAppNavigation(activity)
        enterAndRestore(activity)
        allow(activity)
        awaitSharedSpendHome(expectedHeading = "Connect your wallet app")

        val cases = org.json.JSONArray()
        val ordered = listOf(
            SourcePartBoundaryScenario.AT_SOURCE_LIMIT,
            SourcePartBoundaryScenario.OVER_SOURCE_LIMIT,
            SourcePartBoundaryScenario.RECOVERY_REQUEST,
        )
        val ownerHandles = mutableSetOf<String>()
        val sourceHandles = mutableSetOf<String>()
        ordered.forEach { scenario ->
            mainNow { activity.finish() }
            await { activity.isDestroyed }
            activity = startActivitySync(
                fixtureIntent(sourcePartBoundaryScenario = scenario)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            ) as E2EMainActivity
            currentActivity = activity
            waitForIdleSync()
            awaitSharedSpendHome()
            E2EVaultKeys.protectedReads.set(0)
            mainNow {
                activity.testAuth.resetEvidence()
                activity.appFaultCounters.reset()
            }

            stage = "source-part boundary ${scenario.wireName} scan"
            scrollFlutterToTop()
            clickFlutter(FlutterControlId.ACTION_SCAN_REQUEST)
            var reviewMatched = false
            if (scenario == SourcePartBoundaryScenario.OVER_SOURCE_LIMIT) {
                awaitFlutter(
                    "This request exceeds the supported limits. Return to your wallet app to prepare a new request.",
                )
                awaitAppFaultRetired(activity)
                awaitSharedSpendHome()
            } else {
                awaitFlutterScreenText(FlutterScreenId.REVIEW, "Review transactions")
                val actualReview = mainNowResult(activity::signingRoundReviewSnapshot)
                val projected = signingRoundOracle(actualReview)
                reviewMatched = matchesExpectedJson(reviewOracle, projected)
                check(reviewMatched) { "Boundary review differs from the signing-round oracle" }
                check(uiAutomation.performGlobalAction(
                    android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_BACK,
                ))
                awaitSharedSpendHome()
                awaitAppFaultRetired(activity)
            }

            // The release callback precedes the real RELEASED transition. Wait for
            // its weak observation and both actual owner registries, not legacy responses.
            stage = "source-part boundary ${scenario.wireName} cleanup retirement poll"
            await {
                val captures = activity.unifiedCaptures.sourcePartsSnapshot()
                captures.length() == 1 && captures.getJSONObject(0).optBoolean("capturePresentationReleased") &&
                    !activity.unifiedRuntimeDiagnostic().getBoolean("ownerPresent") &&
                    activity.appFaultRuntimeDiagnostic().getInt("cameraOwnersAfter") == 0
            }
            val runtime = mainValue { activity.appFaultRuntimeDiagnostic() }
            val unified = mainValue { activity.unifiedRuntimeDiagnostic() }
            check(!unified.getBoolean("ownerPresent"))
            check(!unified.getJSONObject("capture").getBoolean("activeCapture"))
            check(unified.getJSONObject("capture").getBoolean("allReleased"))
            val accepted = scenario != SourcePartBoundaryScenario.OVER_SOURCE_LIMIT
            val delivered = when (scenario) {
                SourcePartBoundaryScenario.AT_SOURCE_LIMIT -> 180
                SourcePartBoundaryScenario.OVER_SOURCE_LIMIT -> 1
                SourcePartBoundaryScenario.RECOVERY_REQUEST -> 88
            }
            check(runtime.getInt("requestOwnersAfter") == 0)
            check(runtime.getInt("cameraOwnersAfter") == 0)
            check(runtime.getInt("cameraStarts") == 1)
            check(runtime.getInt("cameraStops") == 1)
            check(runtime.getInt("deliveredFrames") == delivered)
            check(runtime.getInt("reviewProtectedReads") == 0)
            check(runtime.getInt("reviewNativeCalls") == 0)
            check(runtime.getInt("signProtectedReads") == 0)
            check(runtime.getInt("finishCalls") == 0)
            check(runtime.getInt("renderCalls") == 0)
            check(!runtime.getBoolean("responseRetained"))
            check(!runtime.getBoolean("frameRetained"))
            check(!runtime.getBoolean("cleanupFault"))
            check(activity.testAuth.snapshot().length() == 0)
            check(flutterNode("Review transactions") == null)
            val captures = activity.unifiedCaptures.sourcePartsSnapshot()
            check(captures.length() == 1) {
                "${scenario.wireName}: expected one physical source capture, got ${captures.length()}"
            }
            val capture = captures.getJSONObject(0)
            val sourceHandle = capture.getString("sourceHandle")
            check(sourceHandle.matches(Regex("^[0-9a-f]{64}$")) && sourceHandles.add(sourceHandle))
            check(capture.getBoolean("captureClosedAndDrained"))
            check(capture.getBoolean("capturePresentationReleased"))
            check(!capture.getBoolean("captureCleanupFault"))
            val closure = capture.getJSONArray("syntheticLogicalClosureOrder")
            val expectedClosure = listOf("fixtureConcealed", "fixtureEndpointRetired", "fixtureUnbound",
                "fixtureCameraClosedEvent", "fixtureChannelRetired", "fixtureCaptureUseClosed",
                "fixtureHiddenAck", "fixtureHostReleased")
            check(closure.length() == expectedClosure.size)
            expectedClosure.forEachIndexed { index, value -> check(closure.getString(index) == value) }
            check(capture.getInt("neutralFrameCount") == 1)
            val neutral = capture.getJSONObject("neutral")
            check(neutral.getInt("ordinal") == 1)
            val tails = capture.getJSONArray("selectedTailResults")
            val ownerHandle: String
            if (accepted) {
                ownerHandle = capture.getString("selectedHandle")
                check(ownerHandle != sourceHandle)
                check(capture.getLong("selectedToken") == capture.getLong("physicalToken"))
                check(capture.getLong("selectedGeneration") == capture.getLong("physicalGeneration"))
                check(capture.getInt("selectedViewId") == capture.getInt("physicalViewId"))
                check(capture.getLong("selectedRootGeneration") == capture.getLong("rootGeneration"))
                check(capture.getLong("consumerEpoch") == capture.getLong("sourceEpoch") + 1)
                check(neutral.getString("handle") == ownerHandle &&
                    neutral.getString("id") == capture.getString("sourceId"))
                check(neutral.getString("status") == "snapshot" && neutral.getString("phase") == "scanning")
                check(neutral.getInt("revision") == 1 && !neutral.getBoolean("consumed"))
                check(neutral.getJSONObject("progress").getInt("uniqueFragments") == 1)
                check(neutral.getJSONObject("progress").getInt("expectedFragments") == delivered)
                check(tails.length() == delivered - 1)
                repeat(tails.length()) { index ->
                    val response = tails.getJSONObject(index)
                    check(response.getInt("ordinal") == index + 2)
                    check(response.getString("handle") == ownerHandle && response.getBoolean("ok"))
                    if (index == tails.length() - 1) {
                        check(response.getString("status") == "preflightComplete")
                        check(response.getInt("uniqueFragments") == delivered)
                        check(response.getInt("expectedFragments") == delivered)
                    } else {
                        check(response.getString("status") == "incomplete")
                        check(response.getInt("uniqueFragments") == index + 2)
                        check(response.getInt("expectedFragments") == delivered)
                    }
                }
                val completed = capture.getJSONObject("finalMailbox")
                check(completed.getString("handle") == ownerHandle &&
                    completed.getString("id") == capture.getString("sourceId"))
                check(completed.getString("status") == "snapshot" && completed.getString("phase") == "scanReady")
                check(completed.getInt("revision") == delivered && completed.getBoolean("consumed"))
                check(completed.getJSONObject("progress").getInt("uniqueFragments") == delivered)
                check(completed.getJSONObject("progress").getInt("expectedFragments") == delivered)
            } else {
                ownerHandle = sourceHandle
                check(!capture.has("selectedHandle") && !capture.has("consumerEpoch") && !capture.has("finalMailbox"))
                check(tails.length() == 0)
                check(neutral.getString("failure") == "resource_limit")
            }
            check(ownerHandle.matches(Regex("^[0-9a-f]{64}$")))
            check(ownerHandles.add(ownerHandle)) { "Boundary scan reused a retired request owner" }
            cases.put(JSONObject()
                .put("id", scenario.wireName)
                .put("terminal", if (accepted) "review_cancelled" else "resource_limit_rejected")
                .put("sourceParts", expectedParts.getValue(scenario.fixtureName))
                .put("deliveredFrames", delivered)
                .put("ownerHandle", ownerHandle)
                .put("freshOwner", true)
                .put("nativeResponsesValidated", true)
                .put("roundReviewHeaderValidated", accepted)
                .put("legacySpendReviewCalls", runtime.getInt("reviewNativeCalls"))
                .put("uiObserved", true)
                .put("resourceLimitError", !accepted)
                .put("resourceLimitCopy", !accepted)
                .put("reviewMatchedExpected", reviewMatched)
                .put("requestOwnersAfter", runtime.getInt("requestOwnersAfter"))
                .put("cameraOwnersAfter", runtime.getInt("cameraOwnersAfter"))
                .put("cameraStarts", runtime.getInt("cameraStarts"))
                .put("cameraStops", runtime.getInt("cameraStops"))
                .put("reviewProtectedReads", runtime.getInt("reviewProtectedReads"))
                .put("reviewNativeCalls", runtime.getInt("reviewNativeCalls"))
                .put("signProtectedReads", runtime.getInt("signProtectedReads"))
                .put("finishCalls", runtime.getInt("finishCalls"))
                .put("renderCalls", runtime.getInt("renderCalls"))
                .put("responseRetained", runtime.getBoolean("responseRetained"))
                .put("frameRetained", runtime.getBoolean("frameRetained"))
                .put("cleanupFault", runtime.getBoolean("cleanupFault")))
        }
        check(ownerHandles.size == ordered.size)
        reviewOracleBytes.fill(0)
        val evidence = JSONObject()
            .put("schema", "seal.android-source-part-boundary.v1")
            .put("syntheticCustodyOnly", true)
            .put("decodedFramesInjected", true)
            .put("fixtureSchema", manifest.getString("schema"))
            .put("sourceBuilder", manifest.getString("sourceBuilder"))
            .put("accountCommitment", manifest.getString("accountCommitment"))
            .put("requestSha256", manifest.getString("requestSha256"))
            .put("reviewOracleSha256", manifest.getString("reviewOracleSha256"))
            .put("sameCanonicalRequestForEveryCarrier", true)
            .put("callbackKind", "native_camera_frame")
            .put("cases", cases)
        report.putString("sourcePartBoundaryEvidence", evidence.toString())
        finish(Activity.RESULT_OK, report)
    }

    private fun awaitAppFaultRetired(activity: E2EMainActivity) {
        await {
            val runtime = activity.appFaultRuntimeDiagnostic()
            runtime.getInt("requestOwnersAfter") == 0 &&
                runtime.getInt("cameraOwnersAfter") == 0
        }
    }

    private fun runSigningFaultPermission(report: Bundle) {
        check(targetContext.packageName == "com.chainapsis.seal.e2e")
        val scenario = SigningFaultScenario.CAMERA_PERMISSION_DENIED
        val activity = restoreSigningFaultActivity(scenario, appFixture = false)
        stage = "signing-fault ${scenario.wireName} real OS permission denial"
        scrollFlutterToTop()
        clickFlutter(FlutterControlId.ACTION_SCAN_REQUEST)
        val permission = denyRealCameraPermission()
        val message = "Camera permission is required. Allow it in settings and retry."
        awaitFlutter(message)
        awaitSigningFaultRetired(activity)
        activity.signingFaultControl.record("cameraPermissionDenied")
        val case = signingFaultCase(
            activity,
            scenario,
            terminal = "camera_permission_denied",
            uiStrings = listOf(message),
            permissionDialog = permission,
        )
        val evidence = JSONObject()
            .put("schema", "seal.android-signing-fault-permission.v1")
            .put("syntheticCustodyOnly", true)
            .put("case", case)
        mainNow { activity.finish() }
        await { activity.isDestroyed }
        report.putString("signingFaultPermissionEvidence", evidence.toString())
        finish(Activity.RESULT_OK, report)
    }

    private fun runSigningFaults(report: Bundle) {
        check(targetContext.packageName == "com.chainapsis.seal.e2e")
        val cases = org.json.JSONArray().also { signingFaultCompletedCases = it }
        val ordered = listOf(
            SigningFaultScenario.REVIEW_AUTH_DENIED,
            SigningFaultScenario.SIGN_AUTH_DENIED,
            SigningFaultScenario.BACKGROUND_HELD_SIGN_COMPLETION,
            SigningFaultScenario.EXPIRED_HELD_SIGN_COMPLETION,
            SigningFaultScenario.CUSTODY_MISSING_AT_SIGN,
            SigningFaultScenario.CUSTODY_CORRUPT_AT_SIGN,
            SigningFaultScenario.RESPONSE_RENDER_REJECTED,
            SigningFaultScenario.CONSUMED_LEASE_REPLAY,
        )
        ordered.forEach { scenario ->
            var activity = restoreSigningFaultActivity(scenario, appFixture = true)
            stage = "signing-fault ${scenario.wireName} review"
            mainNow { activity.setSigningFaultStage(E2EProtectedStage.REVIEW) }
            scrollFlutterToTop()
            clickFlutter(FlutterControlId.ACTION_SCAN_REQUEST)
            await { activity.testAuth.dialog?.isShowing == true }

            if (scenario == SigningFaultScenario.REVIEW_AUTH_DENIED) {
                deny(activity)
                val message = "This request was not approved. Scan a new request when you are ready."
                awaitFlutter(message)
                awaitSigningFaultRetired(activity)
                activity.signingFaultControl.record("reviewAuthenticationDenied")
                cases.put(signingFaultCase(
                    activity, scenario, "review_auth_denied", listOf(message),
                ))
                return@forEach
            }

            allow(activity)
            awaitFlutterScreenText(FlutterScreenId.REVIEW, "Review payment")
            mainNow { activity.setSigningFaultStage(E2EProtectedStage.SIGN) }
            if (scenario in setOf(
                    SigningFaultScenario.CUSTODY_MISSING_AT_SIGN,
                    SigningFaultScenario.CUSTODY_CORRUPT_AT_SIGN,
                )) {
                mainNow { activity.mutateSigningCustody(scenario) }
            }
            stage = "signing-fault ${scenario.wireName} approval"
            activateFlutterAssistive(FlutterControlId.REVIEW_APPROVE)

            when (scenario) {
                SigningFaultScenario.SIGN_AUTH_DENIED -> {
                    await { activity.testAuth.dialog?.isShowing == true }
                    deny(activity)
                    val message = "Signing was not approved. Scan a new request when you are ready."
                    awaitFlutter(message)
                    awaitSigningFaultRetired(activity)
                    activity.signingFaultControl.record("signAuthenticationDenied")
                    cases.put(signingFaultCase(
                        activity, scenario, "sign_auth_denied", listOf("Review payment", message),
                    ))
                }
                SigningFaultScenario.CUSTODY_MISSING_AT_SIGN -> {
                    val message = "Protected storage is missing"
                    awaitFlutter(message)
                    awaitSigningFaultRetired(activity)
                    activity.signingFaultControl.record("missingCustodyRejected")
                    cases.put(signingFaultCase(
                        activity, scenario, "custody_missing", listOf("Review payment", message),
                    ))
                }
                SigningFaultScenario.CUSTODY_CORRUPT_AT_SIGN -> {
                    await { activity.testAuth.dialog?.isShowing == true }
                    allow(activity)
                    val message = "Your wallet data didn't pass its check"
                    awaitFlutter(message)
                    awaitSigningFaultRetired(activity)
                    activity.signingFaultControl.record("corruptCustodyRejected")
                    cases.put(signingFaultCase(
                        activity, scenario, "custody_corrupt", listOf("Review payment", message),
                    ))
                }
                SigningFaultScenario.RESPONSE_RENDER_REJECTED -> {
                    await { activity.testAuth.dialog?.isShowing == true }
                    allow(activity)
                    val message = "Signed response unavailable. Check your wallet app before signing again."
                    awaitFlutter(message)
                    awaitSigningFaultRetired(activity)
                    activity.signingFaultControl.record("responseConversionRejected")
                    cases.put(signingFaultCase(
                        activity, scenario, "response_render_rejected", listOf("Review payment", message),
                    ))
                }
                SigningFaultScenario.CONSUMED_LEASE_REPLAY -> {
                    await { activity.testAuth.dialog?.isShowing == true }
                    allow(activity)
                    awaitFlutterScreenText(FlutterScreenId.RESPONSE, "Show to your wallet app")
                    clickFlutter(FlutterControlId.RESPONSE_DONE)
                    stage = "signing-fault response acknowledged Home"
                    awaitSharedSpendHome(expectedHeading = "Connect your wallet app")
                    activity.signingFaultControl.record("firstResponseDisplayedAndClosed")
                    cases.put(signingFaultCase(
                        activity, scenario, "response_acknowledged", listOf("Review payment", "Show to your wallet app"),
                    ))
                }
                SigningFaultScenario.BACKGROUND_HELD_SIGN_COMPLETION -> {
                    await { activity.testAuth.dialog?.isShowing == true }
                    allow(activity)
                    await { activity.signingFaultControl.finishResponsesHeld.get() == 1 }
                    signingFaultStoppedActivity.set(null)
                    mainNow { activity.moveTaskToBack(true) }
                    // onPause retires native work before Flutter receives its
                    // paused lifecycle. Observe the actual stop before return.
                    await { signingFaultStoppedActivity.get() === activity && !activity.hasWindowFocus() }
                    await {
                        val runtime = activity.signingFaultRuntimeDiagnostic()
                        runtime.getString("ownerPhase") == "RETIRING" &&
                            runtime.getBoolean("nativeVaultBusyAfter")
                    }
                    val heldRuntime = activity.signingFaultRuntimeDiagnostic()
                    val ownerPhaseWhileHeld = heldRuntime.getString("ownerPhase")
                    val replacementAvailableWhileHeld = flutterNode(FlutterControlId.ACTION_SCAN_REQUEST, action = true) != null
                    check(!replacementAvailableWhileHeld)
                    activity.signingFaultControl.record("backgroundRetirementObserved")
                    activity.signingFaultControl.releaseHeldFinish()
                    targetContext.startActivity(fixtureIntent(
                        AppFaultScenario.VALID_A_REVIEW_CANCEL,
                        scenario,
                    ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT))
                    await { activity.hasWindowFocus() }
                    stage = "signing-fault background returned Home"
                    awaitSharedSpendHome(expectedHeading = "Connect your wallet app")
                    val original = activity
                    mainNow { original.finish() }
                    await { original.isDestroyed }
                    activity = startActivitySync(fixtureIntent(
                        AppFaultScenario.VALID_A_REVIEW_CANCEL,
                        SigningFaultScenario.REVIEW_AUTH_DENIED,
                    ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) as E2EMainActivity
                    currentActivity = activity
                    waitForIdleSync()
                    stage = "signing-fault replacement activity Home"
                    awaitSharedSpendHome()
                    mainNow { activity.setSigningFaultStage(E2EProtectedStage.REVIEW) }
                    scrollFlutterToTop()
                    clickFlutter(FlutterControlId.ACTION_SCAN_REQUEST)
                    await { activity.testAuth.dialog?.isShowing == true }
                    val replacementBefore = activity.signingFaultRuntimeDiagnostic()
                    check(mainNowResult { original.testAuth.dispatchSavedSigningSuccess() })
                    waitForIdleSync()
                    val replacementAfter = activity.signingFaultRuntimeDiagnostic()
                    val oldCompletionAffectedReplacement =
                        activity.testAuth.dialog?.isShowing != true ||
                            replacementAfter.getInt("requestOwnersAfter") != replacementBefore.getInt("requestOwnersAfter") ||
                            replacementAfter.getString("ownerPhase") != replacementBefore.getString("ownerPhase")
                    check(!oldCompletionAffectedReplacement)
                    deny(activity)
                    awaitFlutter("This request was not approved. Scan a new request when you are ready.")
                    awaitSigningFaultRetired(activity)
                    original.signingFaultControl.record("oldCompletionIgnoredByReplacement")
                    cases.put(signingFaultCase(
                        original,
                        scenario,
                        "background_revoked",
                        listOf("Review payment"),
                        ownerPhaseWhileHeld = ownerPhaseWhileHeld,
                        replacementAvailableWhileHeld = replacementAvailableWhileHeld,
                        oldCompletionAffectedReplacement = oldCompletionAffectedReplacement,
                        finalActivity = activity,
                    ))
                }
                SigningFaultScenario.EXPIRED_HELD_SIGN_COMPLETION -> {
                    await { activity.testAuth.dialog?.isShowing == true }
                    allow(activity)
                    await { activity.signingFaultControl.finishResponsesHeld.get() == 1 }
                    val heldAt = checkNotNull(activity.signingFaultControl.heldAtElapsedMs)
                    val releaseAt = heldAt + 120_250L
                    val waitMs = releaseAt - SystemClock.elapsedRealtime()
                    if (waitMs > 0) Thread.sleep(waitMs)
                    activity.signingFaultControl.releaseHeldFinish()
                    val message = "Request expired. Scan it again to start a new review."
                    awaitFlutter(message)
                    awaitFlutter("Scan new request")
                    awaitSigningFaultRetired(activity)
                    activity.signingFaultControl.record("expiredResponseRejected")
                    cases.put(signingFaultCase(
                        activity,
                        scenario,
                        "expired",
                        listOf("Review payment", message),
                        configuredDeadlineMs = 120_000,
                        releasedAfterDeadline = checkNotNull(
                            activity.signingFaultControl.releasedAtElapsedMs,
                        ) - heldAt >= 120_000,
                    ))
                }
                SigningFaultScenario.CAMERA_PERMISSION_DENIED,
                SigningFaultScenario.REVIEW_AUTH_DENIED -> error("Scenario belongs to another branch")
            }
        }
        val evidence = JSONObject()
            .put("schema", "seal.android-signing-faults-batch.v1")
            .put("syntheticCustodyOnly", true)
            .put("fixtureSchema", "vizor.app-fault-fixtures.v2")
            .put("cases", cases)
        currentActivity?.let { activity ->
            mainNow { activity.finish() }
            await { activity.isDestroyed }
        }
        report.putString("signingFaultEvidence", evidence.toString())
        finish(Activity.RESULT_OK, report)
    }

    private fun restoreSigningFaultActivity(
        scenario: SigningFaultScenario,
        appFixture: Boolean,
    ): E2EMainActivity {
        currentActivity?.let { old ->
            mainNow { old.finish() }
            await { old.isDestroyed }
        }
        val root = targetContext.noBackupFilesDir.toPath().resolve("e2e-recovery")
        Files.deleteIfExists(root.resolve("vault/vault.bin"))
        Files.deleteIfExists(root.resolve("vault/vault.expected"))
        Files.deleteIfExists(root.resolve("key-marker"))
        val activity = startActivitySync(fixtureIntent(
            AppFaultScenario.VALID_A_REVIEW_CANCEL.takeIf { appFixture },
            scenario,
        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()
        stage = "signing-fault ${scenario.wireName} public fixture restoration"
        verifyAppNavigation(activity)
        enterAndRestore(activity)
        allow(activity)
        awaitSharedSpendHome(expectedHeading = "Connect your wallet app")
        E2EVaultKeys.protectedReads.set(0)
        mainNow { activity.testAuth.resetEvidence() }
        return activity
    }

    private fun awaitSigningFaultRetired(activity: E2EMainActivity) {
        await {
            val runtime = activity.signingFaultRuntimeDiagnostic()
            runtime.getInt("requestOwnersAfter") == 0 &&
                runtime.getInt("cameraOwnersAfter") == 0 &&
                !runtime.getBoolean("nativeVaultBusyAfter")
        }
    }

    private fun signingFaultCase(
        activity: E2EMainActivity,
        scenario: SigningFaultScenario,
        terminal: String,
        uiStrings: List<String>,
        permissionDialog: JSONObject? = null,
        ownerPhaseWhileHeld: String? = null,
        replacementAvailableWhileHeld: Boolean? = null,
        oldCompletionAffectedReplacement: Boolean? = null,
        configuredDeadlineMs: Int? = null,
        releasedAfterDeadline: Boolean? = null,
        finalActivity: E2EMainActivity = activity,
    ): JSONObject {
        val source = activity.signingFaultRuntimeDiagnostic()
        val finalRuntime = finalActivity.signingFaultRuntimeDiagnostic()
        val events = source.remove("events")
        return source
            .put("id", scenario.wireName)
            .put("terminal", terminal)
            .put("actualEventSequence", events)
            .put("exactUiStrings", org.json.JSONArray(uiStrings))
            .put("permissionDialog", permissionDialog ?: org.json.JSONObject.NULL)
            .put("ownerPhaseWhileHeld", ownerPhaseWhileHeld ?: org.json.JSONObject.NULL)
            .put("replacementAvailableWhileHeld", replacementAvailableWhileHeld ?: org.json.JSONObject.NULL)
            .put("oldCompletionAffectedReplacement", oldCompletionAffectedReplacement ?: org.json.JSONObject.NULL)
            .put("configuredDeadlineMs", configuredDeadlineMs ?: org.json.JSONObject.NULL)
            .put("releasedAfterDeadline", releasedAfterDeadline ?: org.json.JSONObject.NULL)
            .put("requestOwnersAfter", finalRuntime.getInt("requestOwnersAfter"))
            .put("cameraOwnersAfter", finalRuntime.getInt("cameraOwnersAfter"))
            .put("nativeVaultBusyAfter", finalRuntime.getBoolean("nativeVaultBusyAfter"))
            .put("responseRetained", finalRuntime.getBoolean("responseRetained"))
            .put("frameRetained", finalRuntime.getBoolean("frameRetained"))
            .put("cleanupFault", finalRuntime.getBoolean("cleanupFault"))
    }

    private fun denyRealCameraPermission(): JSONObject {
        val labels = setOf("Don’t allow", "Don't allow", "Deny")
        repeat(200) {
            val root = uiAutomation.rootInActiveWindow
            val packageName = root?.packageName?.toString()
            if (root != null && packageName?.contains("permissioncontroller") == true) {
                fun find(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
                    if (node.text?.toString() in labels) return node
                    repeat(node.childCount) { index ->
                        node.getChild(index)?.let { child -> find(child)?.let { return it } }
                    }
                    return null
                }
                val node = find(root)
                if (node != null) {
                    var action: AccessibilityNodeInfo? = node
                    while (action != null && !action.isClickable) action = action.parent
                    val target = checkNotNull(action)
                    val evidence = JSONObject()
                        .put("package", packageName)
                        .put("resource", node.viewIdResourceName ?: org.json.JSONObject.NULL)
                        .put("text", node.text.toString())
                    check(target.performAction(AccessibilityNodeInfo.ACTION_CLICK))
                    Thread.sleep(250)
                    return evidence
                }
            }
            Thread.sleep(50)
        }
        error("Real OS camera permission denial control unavailable")
    }

    private fun runDirectDiceCreation(report: Bundle) {
        check(targetContext.packageName == "com.chainapsis.seal.e2e")
        val root = targetContext.noBackupFilesDir.toPath().resolve("e2e-recovery")
        listOf(root.resolve("vault/vault.bin"), root.resolve("vault/vault.expected"), root.resolve("key-marker"))
            .forEach(Files::deleteIfExists)
        E2EVaultKeys.protectedReads.set(0)
        val activity = startActivitySync(fixtureIntent().addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()
        mainNow {
            check(activity.directDiceLane)
            activity.testAuth.resetEvidence()
            activity.beginCreateDice()
        }
        try {
            stage = "direct native dice base preview"
            await { descendants(activity.window.decorView).any { it is TextView && it.text == "Words before mixing" } }
            click(activity, R.id.vault_native_recovery_primary)

            stage = "direct native dice entry"
            await { descendants(activity.window.decorView).any { it is TextView && it.text == "Enter physical dice rolls" } }
            repeat(50) { index ->
                click(activity, R.id.vault_native_recovery_dice_face, index = index % 6)
            }
            await { descendants(activity.window.decorView).any { it is TextView && it.text == "50 of at least 50 rolls" } }
            click(activity, R.id.vault_native_recovery_dice_finish)

            stage = "direct native generated backup confirmation"
            await { descendants(activity.window.decorView).any { it is TextView && it.text == "Write down your recovery words" } }
            click(activity, R.id.vault_native_recovery_primary)
            repeat(3) {
                mainNow { activity.answerDirectDiceConfirmation() }
                waitForIdleSync()
            }
            click(activity, R.id.vault_native_recovery_primary)
            await { descendants(activity.window.decorView).any { it is TextView && it.text == "Backup confirmed" } }

            stage = "direct native dice protection"
            click(activity, R.id.vault_native_recovery_primary)
            allow(activity)
            await { activity.recoveryResult != null && !activity.nativeVault.isBusy }
            mainNow {
                activity.recoveryResult!!.getOrThrow()
                check(activity.directDiceCounters().contentEquals(intArrayOf(1, 1, 0)))
                check(activity.hasDirectDiceWords())
                check(NativeBridge.viewingStatus() == 0)
            }
            check(Files.exists(root.resolve("vault/vault.bin")))
            check(Files.exists(root.resolve("vault/vault.expected")))
            check(Files.exists(root.resolve("key-marker")))

            fun remove(id: String) {
                var completed: Result<VaultRetirementOutcome>? = null
                mainNow { activity.presentRetirement(id) { completed = it } }
                await { descendants(activity.window.decorView).any { it is AndroidRetirementOverlay } }
                mainNow {
                    val overlay = descendants(activity.window.decorView).filterIsInstance<AndroidRetirementOverlay>().single()
                    val consent = descendants(overlay).filterIsInstance<android.widget.CheckBox>().single()
                    check(consent.isEnabled && !consent.isChecked)
                    consent.performClick()
                    check(consent.isChecked)
                    val remove = descendants(overlay).filterIsInstance<Button>().single {
                        it.id == R.id.vault_native_retirement_confirm
                    }
                    check(remove.text == "Remove wallet")
                    check(remove.isEnabled && remove.performClick())
                }
                allow(activity)
                await { completed != null && !AndroidVaultStorageGate.process.removalPending }
                check(completed!!.getOrThrow() == VaultRetirementOutcome.REMOVED)
            }

            stage = "remove direct dice vault before restore"
            remove("d7".repeat(32))
            check(!Files.exists(root.resolve("vault/vault.bin")))
            check(!Files.exists(root.resolve("vault/vault.expected")))
            check(!Files.exists(root.resolve("key-marker")))

            stage = "restore direct dice backup without external secret transfer"
            mainNow { activity.beginRestore() }
            await { descendants(activity.window.decorView).any { it is TextView && it.text == "Restore wallet" } }
            PublicDiceRecoveryNative.RESULT_WORDS.split(' ').forEach { enterWord(activity, it) }
            click(activity, R.id.vault_native_recovery_primary)
            allow(activity)
            await { activity.recoveryResult != null && !activity.nativeVault.isBusy }
            mainNow {
                activity.recoveryResult!!.getOrThrow()
                check(activity.directDiceCounters().contentEquals(intArrayOf(1, 1, 1)))
                check(NativeBridge.viewingStatus() == 0)
            }

            val authEvents = activity.testAuth.snapshot()
            check(authEvents.length() == 4)
            check(E2EVaultKeys.protectedReads.get() == 0)
            mainNow { activity.clearDirectDiceWords() }
            check(!activity.hasDirectDiceWords())

            stage = "remove restored direct dice vault"
            remove("d8".repeat(32))
            check(!Files.exists(root.resolve("vault/vault.bin")))
            check(!Files.exists(root.resolve("vault/vault.expected")))
            check(!Files.exists(root.resolve("key-marker")))

            report.putString("directDiceEvidence", JSONObject()
                .put("schema", "seal.android-direct-dice-creation.v1")
                .put("syntheticWrappingKeyAndAuthenticator", true)
                .put("nativeCreateDiceCalls", activity.directDiceCounters()[0])
                .put("nativeWordPackets", activity.directDiceCounters()[1])
                .put("generatedWordPackets", 1)
                .put("restoredWordPackets", 0)
                .put("rollControlPresses", 50)
                .put("backupChallenges", 2)
                .put("credentialPrompts", 2)
                .put("matchingNativeRestores", activity.directDiceCounters()[2])
                .put("protectedReads", E2EVaultKeys.protectedReads.get())
                .put("secretEvidenceRetained", false)
                .put("finalStoreRemoved", true)
                .toString())
            finish(Activity.RESULT_OK, report)
        } finally {
            mainNow { activity.clearDirectDiceWords() }
        }
    }

    private fun runPublicDiceDraft(report: Bundle) {
        check(targetContext.packageName == "com.chainapsis.seal.e2e")
        val activity = startActivitySync(fixtureIntent().addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()
        val native = PublicDiceRecoveryNative()
        mainNow {
            activity.recoveryNativeOverride = native
            activity.beginCreateDice()
        }
        stage = "public dice recomputation base"
        await { descendants(activity.window.decorView).any { it is TextView && it.text == "Words before mixing" } }
        val overlay = mainNowResult {
            descendants(activity.window.decorView).filterIsInstance<AndroidRecoveryOverlay>().single()
        }
        mainNow {
            check(descendants(overlay).none { it is android.widget.EditText })
            check(overlay.importantForAutofill == View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS)
            check(overlay.importantForContentCapture == View.IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS)
        }
        capture(activity, report, "diceBasePng")
        click(activity, R.id.vault_native_recovery_primary)
        stage = "six fixed physical dice controls"
        await { descendants(activity.window.decorView).any { it is TextView && it.text == "Enter physical dice rolls" } }
        mainNow {
            val labels = descendants(overlay).filterIsInstance<Button>().map { it.text.toString() }
            check((1..6).all { it.toString() in labels })
            check(descendants(overlay).none { it is android.widget.EditText })
        }
        fun revealControl(id: Int, index: Int, expectedLabel: String): Pair<Button, android.widget.ScrollView> {
            var control: Button? = null
            var scroll: android.widget.ScrollView? = null
            mainNow {
                control = descendants(overlay).filterIsInstance<Button>().filter { it.id == id }.elementAt(index)
                check(
                    control?.text?.toString() == expectedLabel ||
                        control?.contentDescription?.toString() == expectedLabel,
                )
                scroll = descendants(overlay).filterIsInstance<android.widget.ScrollView>().single()
                val target = checkNotNull(control)
                check(target.isFocusable)
                check(target.importantForAccessibility != View.IMPORTANT_FOR_ACCESSIBILITY_NO)
                target.requestRectangleOnScreen(
                    android.graphics.Rect(0, 0, target.width, target.height),
                    true,
                )
            }
            waitForIdleSync()
            mainNow {
                val target = checkNotNull(control)
                val frame = android.graphics.Rect().also(activity.window.decorView::getWindowVisibleDisplayFrame)
                val bounds = android.graphics.Rect()
                check(target.getGlobalVisibleRect(bounds))
                check(
                    target.isShown && target.isEnabled &&
                        bounds.left >= frame.left && bounds.top >= frame.top &&
                        bounds.right <= frame.right && bounds.bottom <= frame.bottom,
                )
                val minimum = (48 * activity.resources.displayMetrics.density).toInt()
                check(bounds.width() >= minimum && bounds.height() >= minimum) {
                    "$expectedLabel visible=${bounds.width()}x${bounds.height()} " +
                        "measured=${target.measuredWidth}x${target.measuredHeight} " +
                        "minimum=$minimum frame=$frame bounds=$bounds scrollY=${scroll!!.scrollY}"
                }
            }
            return checkNotNull(control) to checkNotNull(scroll)
        }
        mainNow {
            val heading = descendants(overlay).filterIsInstance<TextView>().single {
                it.text.toString() == "Enter physical dice rolls"
            }
            val count = descendants(overlay).filterIsInstance<TextView>().single {
                it.text.toString() == "0 of at least 50 rolls"
            }
            check(heading.isAccessibilityHeading)
            check(count.accessibilityLiveRegion == View.ACCESSIBILITY_LIVE_REGION_POLITE)
        }
        (1..6).forEach { revealControl(R.id.vault_native_recovery_dice_face, it - 1, "Dice face $it") }
        val (faceOne, diceScroll) = revealControl(R.id.vault_native_recovery_dice_face, 0, "Dice face 1")
        val faceScrollY = mainNowResult { diceScroll.scrollY }
        click(activity, R.id.vault_native_recovery_dice_face, index = 0)
        mainNow {
            check(descendants(overlay).filterIsInstance<Button>().single {
                it.contentDescription?.toString() == "Dice face 1"
            } === faceOne)
            check(diceScroll.scrollY == faceScrollY)
            check(descendants(overlay).filterIsInstance<TextView>().single {
                it.text.toString() == "1 of at least 50 rolls"
            }.accessibilityLiveRegion == View.ACCESSIBILITY_LIVE_REGION_POLITE)
        }
        val (undo, undoScroll) = revealControl(R.id.vault_native_recovery_dice_undo, 0, "Undo last roll")
        val undoScrollY = mainNowResult { undoScroll.scrollY }
        click(activity, R.id.vault_native_recovery_dice_undo)
        mainNow {
            check(descendants(overlay).filterIsInstance<Button>().single {
                it.text.toString() == "Undo last roll"
            } === undo)
            check(undoScroll.scrollY == undoScrollY)
            check(descendants(overlay).filterIsInstance<TextView>().single {
                it.text.toString() == "0 of at least 50 rolls"
            }.accessibilityLiveRegion == View.ACCESSIBILITY_LIVE_REGION_POLITE)
        }
        revealControl(R.id.vault_native_recovery_dice_face, 5, "Dice face 6")
        PublicDiceRecoveryNative.PUBLIC_DICE_ROLLS.forEach { face ->
            click(activity, R.id.vault_native_recovery_dice_face, index = face.digitToInt() - 1)
        }
        await { descendants(activity.window.decorView).any { it is TextView && it.text == "50 of at least 50 rolls" } }
        capture(activity, report, "diceEntryPng")
        revealControl(R.id.vault_native_recovery_dice_finish, 0, "Mix and show wallet backup")
        click(activity, R.id.vault_native_recovery_dice_finish)
        stage = "public dice result enters ordinary backup flow"
        await { descendants(activity.window.decorView).any { it is TextView && it.text == "Write down your recovery words" } }
        capture(activity, report, "diceFinalBackupPng")
        click(activity, R.id.vault_native_recovery_close)
        await { activity.recoveryResult != null }
        mainNow {
            val failure = activity.recoveryResult?.exceptionOrNull() as? VaultFailure
            check(failure?.code == VaultFailureCode.CANCELLED)
            check(native.aborts == 1 && !native.owned)
        }

        stage = "discontinuous dice count exact overlay cleanup"
        val discontinuous = PublicDiceRecoveryNative(discontinuousFirstAppend = true)
        mainNow {
            activity.recoveryNativeOverride = discontinuous
            activity.beginCreateDice()
        }
        await { descendants(activity.window.decorView).any { it is TextView && it.text == "Words before mixing" } }
        click(activity, R.id.vault_native_recovery_primary)
        click(activity, R.id.vault_native_recovery_dice_face, index = 0)
        await { activity.recoveryResult != null && descendants(activity.window.decorView).none { it is AndroidRecoveryOverlay } }
        mainNow {
            val failure = activity.recoveryResult?.exceptionOrNull() as? VaultFailure
            check(failure?.code == VaultFailureCode.NATIVE)
            check(discontinuous.diceAppendCalls == 1)
            check(discontinuous.aborts == 1 && !discontinuous.owned)
            check(!activity.nativeVault.isBusy)
            activity.recoveryNativeOverride = null
        }
        report.putString("diceDraftEvidence", JSONObject()
            .put("schema", "seal.android-dice-draft-ui.v1")
            .put("syntheticOnly", true)
            .put("vector", "incrementing-base-50")
            .put("basePreviewPages", 4)
            .put("rollCount", 50)
            .put("undoVerified", true)
            .put("allSixControlsHittable", true)
            .put("countLiveRegionPolite", true)
            .put("rollControlIdentityPreserved", true)
            .put("talkBackFocusClaim", false)
            .put("scrollOffsetPreserved", true)
            .put("discontinuousCountCleanup", true)
            .put("nativeTextInput", false)
            .put("credentialPrompts", 0)
            .put("persisted", false)
            .put("displayWidthPixels", activity.resources.displayMetrics.widthPixels)
            .put("densityDpi", activity.resources.displayMetrics.densityDpi)
            .put(
                "logicalWidthDp",
                activity.resources.displayMetrics.widthPixels / activity.resources.displayMetrics.density,
            )
            .put("fontScale", activity.resources.configuration.fontScale)
            .put(
                "nightMode",
                activity.resources.configuration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK,
            )
            .toString())
        finish(Activity.RESULT_OK, report)
    }

    /** Public-vector UI adapter only. Cryptographic mixing is verified by the
     * Rust vector tests; this adapter proves native screen transitions without
     * capturing any non-public generated base or wallet words. */
    private class PublicDiceRecoveryNative(
        private val discontinuousFirstAppend: Boolean = false,
        private val biasedPublicFixture: Boolean = false,
    ) : RecoveryNative {
        private val words = dictionaryWords()
        private val token = ByteArray(32) { 0x5a }
        private val rolls = mutableListOf<Int>()
        var owned = false
            private set
        var aborts = 0
            private set
        var diceAppendCalls = 0
            private set
        private var mixed = false

        override fun dictionary() = status(words.joinToString("\n").encodeToByteArray())
        override fun create() = statusOnly(1)
        override fun createDice(): ByteArray {
            check(!owned)
            owned = true
            return status(token.copyOf())
        }
        override fun diceBaseWords(token: ByteArray) = status(indices(BASE_WORDS))
        override fun diceAppend(token: ByteArray, face: Int): ByteArray {
            check(owned && token.contentEquals(this.token) && face in 1..6 && rolls.size < 256)
            diceAppendCalls++
            rolls += face
            return count(if (discontinuousFirstAppend && diceAppendCalls == 1) rolls.size + 4 else rolls.size)
        }
        override fun diceUndo(token: ByteArray): ByteArray {
            check(owned && token.contentEquals(this.token))
            if (rolls.isNotEmpty()) rolls.removeAt(rolls.lastIndex)
            return count(rolls.size)
        }
        override fun diceFinish(token: ByteArray): Int {
            check(owned && token.contentEquals(this.token))
            if (rolls.size < 50) return 17
            if (biasedPublicFixture) return 18
            check(rolls.joinToString("") == PUBLIC_DICE_ROLLS)
            mixed = true
            return 0
        }
        override fun restore(indices: ByteArray) = statusOnly(1)
        override fun words(token: ByteArray): ByteArray {
            check(mixed && token.contentEquals(this.token))
            return status(indices(RESULT_WORDS))
        }
        override fun challenge(token: ByteArray) = status(byteArrayOf(1, 12, 23))
        // Public UI adapter only; real confirmation is covered by the Rust ABI.
        override fun checkConfirmation(token: ByteArray, answers: ByteArray): Long {
            check(owned && token.contentEquals(this.token) && answers.size == 6)
            return 2L
        }
        override fun abort(token: ByteArray): Int {
            check(this.token.contentEquals(token))
            aborts++
            owned = false
            rolls.clear()
            return 0
        }
        override fun reset(): Boolean { owned = false; rolls.clear(); return true }

        private fun indices(phrase: String): ByteArray = ByteBuffer.allocate(48).apply {
            phrase.split(' ').forEach { putShort(words.indexOf(it).also { index -> check(index >= 0) }.toShort()) }
        }.array()
        private fun count(value: Int) = status(byteArrayOf((value ushr 8).toByte(), value.toByte()))
        private fun status(body: ByteArray) = ByteBuffer.allocate(4 + body.size).putInt(0).put(body).array()
        private fun statusOnly(value: Int) = ByteBuffer.allocate(4).putInt(value).array()

        companion object {
            const val PUBLIC_DICE_ROLLS = "12345612345612345612345612345612345612345612345612"
            const val BASE_WORDS = "abandon amount liar amount expire adjust cage candy arch gather drum bullet absurd math era live bid rhythm alien crouch range attend journey unaware"
            const val RESULT_WORDS = "satisfy disorder absent crisp grunt hawk update motion large pair require sea property sustain skate trigger pelican roof volcano burst mix style sheriff elegant"
            private fun dictionaryWords(): List<String> {
                val packet = NativeBridge.vaultDictionary()
                return try {
                    check(packet.size in 5..(4 + 20 * 1024) && ByteBuffer.wrap(packet).int == 0)
                    packet.copyOfRange(4, packet.size).toString(Charsets.US_ASCII).trimEnd('\n').split('\n')
                        .also { check(it.size == 2048) }
                } finally { packet.fill(0) }
            }
        }
    }

    private fun <T> mainNowResult(body: () -> T): T {
        var value: Result<T>? = null
        mainNow { value = runCatching(body) }
        return checkNotNull(value).getOrThrow()
    }

    private data class SigningRoundAsset(
        val case: String,
        val round: Int,
        val frames: List<String>,
        val requestSha256: String,
        val responseSha256: String,
    ) {
        val finalRound: Boolean
            get() = case !in setOf(
                "base-owned-transparent-two-round",
                "nfkd-hidden-owned-transparent-two-round",
            ) || round == 1
    }

    private fun signingRoundAsset(case: String, round: Int): SigningRoundAsset {
        check(case in setOf(
            "base-ordinary-ironwood",
            "base-owned-transparent-two-round",
            "nfkd-hidden-owned-transparent-two-round",
            "voting-single", "voting-multi",
        ))
        check(round in 0..1 && (case !in setOf("base-ordinary-ironwood", "voting-single", "voting-multi") || round == 0))
        val root = "signing-round-v1/$case/rounds/${round.toString().padStart(3, '0')}"
        val frameBytes = targetContext.assets.open("$root-request-frames.json").use { it.readBytes() }
        val source = JSONObject(frameBytes.toString(Charsets.UTF_8))
        check(source.getString("schema") == "seal.signing-round-app-e2e-frames.v1")
        check(source.getString("message") == "SigningRoundRequest")
        check(source.getInt("fragmentDataBytes") == 200)
        val values = source.getJSONArray("frames")
        val frames = List(values.length()) { index -> values.getString(index) }
        check(frames.size == when (case to round) {
            "voting-single" to 0 -> 12
            "voting-multi" to 0 -> 23
            "base-ordinary-ironwood" to 0 -> 9
            "base-owned-transparent-two-round" to 0 -> 10
            "nfkd-hidden-owned-transparent-two-round" to 0 -> 10
            else -> 3
        })
        val request = targetContext.assets.open("$root-request.cbor").use { it.readBytes() }
        val response = targetContext.assets.open("$root-response.cbor").use { it.readBytes() }
        return SigningRoundAsset(case, round, frames, sha256(request), sha256(response))
    }

    private fun verifySigningRoundPairing(
        activity: E2EMainActivity,
        case: String = "base-ordinary-ironwood",
        equivalentCase: String? = "base-owned-transparent-two-round",
    ): String {
        stage = "signing-round authenticated pairing identity"
        scrollFlutterToTop()
        clickFlutter(FlutterControlId.HOME_CONNECT_WALLET)
        awaitFlutter("Connect a wallet app")
        activateFlutterAssistive(FlutterControlId.ACCOUNT_EXPORT_APPROVE)
        check(activity.testAuth.dialog?.isShowing != true)
        stage = "signing-round account QR image and hide action"
        val accountQr = Regex(
            "Account QR frame ([1-9][0-9]?) of ([1-9][0-9]?)\\. Scan with your wallet app\\.",
        )
        await {
            currentFlutterQrFrame(FlutterQrFrameKind.ACCOUNT, accountQr) != null &&
                flutterNode(FlutterControlId.ACCOUNT_EXPORT_HIDE, action = true)?.isVisibleToUser == true
        }
        val index = targetContext.assets.open("signing-round-v1/index.json").use {
            JSONObject(it.readBytes().toString(Charsets.UTF_8))
        }
        check(index.keys().asSequence().toSet() == setOf("schema", "network", "urTypes", "cases", "files"))
        check(index.getString("schema") == "seal.signing-round-app-e2e-fixtures.v1")
        check(index.getString("network") == "testnet")
        val urTypes = index.getJSONObject("urTypes")
        check(urTypes.keys().asSequence().toSet() == setOf("account", "roundRequest", "roundResponse"))
        checkUrMessageType(urTypes.getString("account"), VaultUrMessageType.ACCOUNT)
        checkUrMessageType(urTypes.getString("roundRequest"), VaultUrMessageType.ROUND_REQUEST)
        checkUrMessageType(urTypes.getString("roundResponse"), VaultUrMessageType.ROUND_RESPONSE)
        fun readAccountExport(caseName: String): ByteArray {
            val path = "$caseName/account-export.cbor"
            val files = index.getJSONArray("files")
            val descriptor = (0 until files.length()).map { files.getJSONObject(it) }.single {
                it.getString("path") == path
            }
            check(descriptor.keys().asSequence().toSet() == setOf("path", "bytes", "sha256"))
            val bytes = targetContext.assets.open("signing-round-v1/$path").use { it.readBytes() }
            check(bytes.size == descriptor.getInt("bytes"))
            check(sha256(bytes) == descriptor.getString("sha256"))
            return bytes
        }
        val expectedAccount = readAccountExport(case)
        equivalentCase?.let {
            val equivalent = readAccountExport(it)
            check(expectedAccount.contentEquals(equivalent))
        }
        val exported = activity.pairingContextExport ?: error("Missing signing-round pairing context")
        check(exported.contentEquals(expectedAccount))
        val exportedSha256 = sha256(exported)
        clickFlutter(FlutterControlId.ACCOUNT_EXPORT_HIDE)
        awaitSharedSpendHome()
        exported.fill(0)
        activity.pairingContextExport = null
        return exportedSha256
    }

    private fun currentSharedSigningAction(): String {
        stage = "await enabled signing approval"
        repeat(200) {
            val role = flutterNode(FlutterControlId.REVIEW_APPROVE)
            if (role != null && flutterNode(FlutterControlId.REVIEW_APPROVE, action = true) != null) {
                return assistiveApprovalCopy(FlutterControlId.REVIEW_APPROVE, role)
            }
            Thread.sleep(50)
        }
        error("Missing enabled result-labelled signing approval")
    }

    private fun allowSigningRoundCameraIfPrompted() {
        check(targetContext.packageName == "com.chainapsis.seal.e2e")
        val previousStage = stage
        stage = "signing-round real OS camera permission"
        fun granted() = targetContext.checkSelfPermission(android.Manifest.permission.CAMERA) ==
            android.content.pm.PackageManager.PERMISSION_GRANTED
        val alreadyGranted = granted()
        var clicked: String? = null
        repeat(300) {
            // Permission state can update before PermissionController finishes
            // dismissing its window. Wait for the app before querying Flutter.
            if (granted() && uiAutomation.rootInActiveWindow?.packageName?.toString() ==
                targetContext.packageName) {
                sendStatus(2, Bundle().apply {
                    putString("signingRoundCameraPermission", JSONObject()
                        .put("alreadyGranted", alreadyGranted)
                        .put("osPromptChoice", clicked ?: JSONObject.NULL)
                        .put("granted", true).toString())
                })
                stage = previousStage
                return
            }
            val root = uiAutomation.rootInActiveWindow
            if (clicked == null && root?.packageName?.toString()?.contains("permissioncontroller") == true) {
                fun find(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
                    if (node.isVisibleToUser && node.isEnabled &&
                        node.text?.toString() in setOf("While using the app", "Only this time")) return node
                    repeat(node.childCount) { index ->
                        node.getChild(index)?.let { child -> find(child)?.let { return it } }
                    }
                    return null
                }
                val node = find(root)
                if (node != null) {
                    var action: AccessibilityNodeInfo? = node
                    while (action != null && !action.isClickable) action = action.parent
                    val target = checkNotNull(action)
                    check(target.isVisibleToUser && target.isEnabled)
                    check(target.performAction(AccessibilityNodeInfo.ACTION_CLICK))
                    clicked = if (node.text?.toString() == "While using the app") "foreground" else "oneTime"
                }
            }
            Thread.sleep(50)
        }
        error("Real OS camera permission was not granted for the signing round")
    }

    private fun presentSigningRound(
        activity: E2EMainActivity,
        fixture: SigningRoundAsset,
        replay: Boolean,
        assertReviewHasNoAuthorization: Boolean = false,
        completeResponse: Boolean = true,
        inspectResponseFrames: Boolean = true,
    ): JSONObject {
        stage = "signing-round ${fixture.case} round ${fixture.round}${if (replay) " replay" else ""}"
        val reads = E2EVaultKeys.protectedReads.get()
        val auth = activity.testAuth.snapshot().length()
        activity.twoAppRequestFrames = fixture.frames
        scrollFlutterToTop()
        clickFlutter(
            if (fixture.round == 0) FlutterControlId.ACTION_SCAN_REQUEST
            else FlutterControlId.ACTION_SCAN_NEXT_REQUEST,
        )
        if (signingRoundPath && signingRoundProfile in setOf(null, "continuation", "voting-single", "voting-multi")) {
            allowSigningRoundCameraIfPrompted()
        }
        if (!replay) {
            val voting = fixture.case in setOf("voting-single", "voting-multi")
            val reviewTitle = when {
                voting && fixture.round > 0 -> "Continue voting delegation"
                voting -> "Delegate voting power"
                fixture.case in setOf(
                    "base-owned-transparent-two-round",
                    "nfkd-hidden-owned-transparent-two-round",
                ) && fixture.round == 0 -> "Review transfer"
                else -> "Review payment"
            }
            awaitFlutterScreenText(
                FlutterScreenId.REVIEW, reviewTitle, readyAction = FlutterControlId.REVIEW_APPROVE,
            )
            if (fixture.round == 0) {
                await { activity.unifiedRequestPresentationConfirmed() }
                mainNow {
                    val handoffs = activity.unifiedCaptures.snapshot()
                    val handoff = handoffs.getJSONObject(handoffs.length() - 1)
                    check(handoff.getString("evidenceScope") == "synthetic_logical_capture")
                    check(handoff.getString("origin") == "unified")
                    check(handoff.getInt("neutralFragments") == 1)
                    check(handoff.getInt("viewCount") == 1)
                    check(handoff.getInt("bindCount") == 1 && handoff.getInt("startCount") == 1 &&
                        handoff.getInt("closedCount") == 1)
                    check(handoff.getBoolean("samePhysicalAdmission"))
                    check(handoff.getBoolean("immutableOrigin"))
                    check(handoff.getString("selectedPurpose") == "SHARED_SPEND")
                    check(handoff.getLong("selectedToken") == handoff.getLong("physicalToken"))
                    check(handoff.getInt("selectedViewId") == handoff.getInt("physicalViewId"))
                    check(handoff.getLong("selectedGeneration") == handoff.getLong("physicalGeneration"))
                    check(!handoff.getBoolean("replacementViewAttempted"))
                    check(!handoff.getBoolean("firstFragmentReinjected"))
                    check(handoff.getInt("selectedTailCount") == fixture.frames.size - 1)
                    check(handoff.getInt("selectedTailCount") > 0)
                    check(handoff.getInt("selectedPlatformResultCount") == 0)
                    check(handoff.getBoolean("selectedMailboxRead"))
                    check(handoff.getBoolean("selectedMailboxConsumed"))
                    check(handoff.getBoolean("presentationAckExact"))
                    check(handoff.getBoolean("hostReleasedAfterAck"))
                    check(handoff.getString("syntheticCoordinatorStopResult") == "CLOSED")
                    check(handoff.getBoolean("syntheticPumpWasRunning"))
                    check(handoff.getJSONArray("syntheticLogicalClosureOrder").toString() ==
                        "[\"fixtureConcealed\",\"fixtureEndpointRetired\",\"fixtureUnbound\",\"fixtureCameraClosedEvent\",\"fixtureChannelRetired\",\"fixtureCaptureUseClosed\",\"fixtureHiddenAck\",\"fixtureHostReleased\"]")
                }
            } else {
                mainNow {
                    val handoffs = activity.unifiedCaptures.snapshot()
                    val origin = handoffs.getJSONObject(handoffs.length() - 1)
                    check(origin.getBoolean("directRoundOriginDistinct"))
                    check(origin.getBoolean("directRoundPhysicalTokenDistinct"))
                }
            }
            if (voting) verifyVotingRoundReview(fixture.case)
            if (fixture.case in setOf("base-owned-transparent-two-round", "nfkd-hidden-owned-transparent-two-round")) {
                awaitFlutter("Request ${fixture.round + 1} of 2")
            }
            if (assertReviewHasNoAuthorization) {
                check(E2EVaultKeys.protectedReads.get() == reads)
                check(activity.testAuth.snapshot().length() == auth)
            }
            activateFlutterAssistive(FlutterControlId.REVIEW_APPROVE)
            allow(activity)
        }
        awaitFlutterScreenText(FlutterScreenId.RESPONSE, "Scan response")
        if (!inspectResponseFrames) {
            check(walkthroughCase in setOf("rounds-background", "response-back", "kill-response") &&
                !replay && !completeResponse)
            val pattern = Regex("Signed response QR frame ([1-9][0-9]?) of ([1-9][0-9]?)\\. Scan with your wallet app\\.")
            await { currentFlutterQrFrame(FlutterQrFrameKind.RESPONSE, pattern) != null }
            val painted = checkNotNull(currentFlutterQrFrame(FlutterQrFrameKind.RESPONSE, pattern))
            val bounds = android.graphics.Rect().also(painted.third::getBoundsInScreen)
            check(painted.third.isVisibleToUser && !bounds.isEmpty)
            val owner = mainValue { activity.signingRoundRuntimeDiagnostic() }
            check(owner.getBoolean("ownerPresent") && owner.getBoolean("responsePresent"))
            val readDelta = E2EVaultKeys.protectedReads.get() - reads
            val authDelta = activity.testAuth.snapshot().length() - auth
            check(readDelta == 1 && authDelta == 2)
            // Lifecycle observation only; no competing native frame RPC or pixel inspection.
            return JSONObject().put("case", fixture.case).put("round", fixture.round)
                .put("protectedReadDelta", readDelta).put("authenticationEventDelta", authDelta)
                .put("paintedFrameIndex", painted.first).put("paintedFrameCount", painted.second)
                .put("paintedResponseFrameObserved", true).put("nativeResponseOwnerObserved", true)
                .put("nativeResponseFrameRpcPerformed", false).put("responsePixelsDecoded", false)
                .put("evidenceScope", "lifecycle_response_observation")
                .also {
                    walkthroughResponseObservation = it
                    java.io.File(walkthroughDirectory, "response-observation.json").writeText(it.toString(2))
                }
        }
        val frameEvidence = signingRoundFrameSnapshot(activity)
            ?: error("Missing signing-round response matrices")
        val decodedFrames = decodeSigningRoundMatrices(frameEvidence)
        val uiFrames = captureSigningRoundResponseFrames(
            activity,
            fixture,
            replay,
            decodedFrames,
        )
        if (completeResponse && fixture.finalRound) {
            clickFlutter(FlutterControlId.RESPONSE_DONE)
            awaitSigningRoundHome(expectedOwners = 0)
            check(flutterNode(FlutterControlId.ACTION_SCAN_REQUEST, action = true)?.isVisibleToUser == true)
            fun retainedResponseCard(node: AccessibilityNodeInfo): Boolean {
                if (accessibilityLines(node).any {
                    it.startsWith("Response shown") || it == "Show response again"
                }) return true
                repeat(node.childCount) { index ->
                    node.getChild(index)?.let { if (retainedResponseCard(it)) return true }
                }
                return false
            }
            check(!retainedResponseCard(checkNotNull(uiAutomation.rootInActiveWindow)))
        } else if (completeResponse) {
            awaitFlutter("Scan next request")
            mainNow { check(activity.sharedSpendRuntimeDiagnostic().getInt("ownerCount") == 1) }
        }
        val readDelta = E2EVaultKeys.protectedReads.get() - reads
        val authDelta = activity.testAuth.snapshot().length() - auth
        check(readDelta == if (replay) 0 else 1)
        check(authDelta == if (replay) 0 else 2)
        return JSONObject()
            .put("case", fixture.case)
            .put("round", fixture.round)
            .put("replay", replay)
            .put("requestFrameCount", fixture.frames.size)
            .put("requestSha256", fixture.requestSha256)
            .put("acceptedFixtureResponseSha256", fixture.responseSha256)
            .put("protectedReadDelta", readDelta)
            .put("authenticationEventDelta", authDelta)
            .put("responseMatrices", frameEvidence)
            .put("decodedResponseFrames", decodedFrames)
            .put("displayedResponseFrames", uiFrames)
            .put("responsePixelEvidence", "ZXing native-matrix raster and displayed screenshot crop")
            .put("responseCryptographicVerification", "pending-independent-host-verifier")
    }

    private fun verifyVotingRoundReview(case: String) {
        val expected = targetContext.assets.open("signing-round-v1/$case/rounds/000-review.json")
            .use { JSONObject(it.readBytes().toString(Charsets.UTF_8)) }
        check(expected.getString("schema") == "seal.recoverable-voting-app-review.v1")
        check(expected.getString("sourceIndexSha256") ==
            "c2099215641e838230dec500f1053e1c414647cb376720ba109d276105cc2b1b")
        check(expected.getLong("feeZat") == 0L && expected.getLong("totalLeavingZat") == 0L)
        revealFlutter("Voting power ${formatZat(expected.getLong("delegatedAmountZat"))} ${fixtureAmountUnit()}")
        revealFlutter(fullAddressLabel(expected.getString("hotkeyAddress")))
        revealFlutter("No funds are sent")
        revealFlutter("Voting round\n${expected.getString("roundName")}")
        clickFlutter(FlutterControlId.REVIEW_DELEGATION_DETAILS)
        revealFlutter("Account 0")
        revealFlutter("Zcash testnet")
        revealFlutter("Amount before rounding")
        revealFlutter("${formatZat(expected.getLong("rawAmountZat"))} ${fixtureAmountUnit()}")
        val members = expected.getJSONArray("memberDelegatedAmountsZat")
        check(members.length() == expected.getInt("memberCount"))
        if (members.length() > 1) repeat(members.length()) { index ->
            revealFlutter("Part ${index + 1} of ${members.length()}")
            revealFlutter("${formatZat(members.getLong(index))} ${fixtureAmountUnit()}")
        }
        revealFlutter("Snapshot height")
        revealFlutter(expected.getInt("snapshotHeight").toString())
        revealFlutter("Delegation recipient, ${fullAddressLabel(expected.getString("hotkeyAddress")).removePrefix("Full address, ")}")
        clickFlutter(FlutterControlId.ACTION_CLOSE)
    }

    private fun openSigningRoundHiddenContext(activity: E2EMainActivity): JSONObject {
        val reads = E2EVaultKeys.protectedReads.get()
        val auth = activity.testAuth.snapshot().length()
        openFlutterSettings()
        revealFlutter("Open a passphrase wallet")
        clickFlutter(FlutterControlId.PASSPHRASE_ENTRY)
        await { descendants(activity.window.decorView).any { it is AndroidPassphraseOverlay } }
        mainNow {
            val overlay = descendants(activity.window.decorView)
                .filterIsInstance<AndroidPassphraseOverlay>()
                .single()
            val inputs = passphraseInputs(overlay)
            check(inputs.map { it.contentDescription.toString() } == listOf("Passphrase", "Confirm passphrase"))
            checkPassphraseInputPrivacy(inputs)
            inputs[0].setText("Café")
            inputs[1].setText("Cafe\u0301")
        }
        check(flutterNode("Café") == null && flutterNode("Cafe\u0301") == null)
        click(activity, R.id.vault_native_passphrase_open)
        await { activity.testAuth.dialog?.isShowing == true }
        check(E2EVaultKeys.protectedReads.get() == reads + 1)
        allow(activity)
        awaitFlutter("Passphrase wallet opened.")
        mainNow {
            check(descendants(activity.window.decorView).none { it is AndroidPassphraseOverlay })
            check(activity.nativeVault.passphraseContextKind() == AndroidPassphraseContextKind.PASSPHRASE)
        }
        val events = activity.testAuth.snapshot()
        check(events.length() == auth + 2)
        check(events.getJSONObject(auth).getString("event") == "presented")
        check(events.getJSONObject(auth + 1).getString("event") == "resolved")
        clickFlutter(FlutterControlId.ACTION_BACK)
        clickFlutter(FlutterControlId.ACTION_BACK)
        awaitLockedHome()
        return JSONObject()
            .put("protectedReads", 1)
            .put("authenticationPresentations", 1)
            .put("normalization", "NFKD-equivalent")
    }

    private fun captureSigningRoundResponseFrames(
        activity: E2EMainActivity,
        fixture: SigningRoundAsset,
        replay: Boolean,
        expected: org.json.JSONArray,
    ): JSONObject = captureSigningRoundResponseFrames(
        activity = activity,
        expected = expected,
        filePrefix = "signing-round-${fixture.case}-${fixture.round}-${if (replay) "replay" else "signed"}",
        progress = JSONObject()
            .put("case", fixture.case)
            .put("round", fixture.round)
            .put("replay", replay),
    )

    private fun captureSigningRoundResponseFrames(
        activity: E2EMainActivity,
        expected: org.json.JSONArray,
        filePrefix: String,
        progress: JSONObject,
    ): JSONObject {
        val labelPattern = Regex(
            "Signed response QR frame ([1-9][0-9]?) of ([1-9][0-9]?)\\. Scan with your wallet app\\.",
        )
        fun current() = currentFlutterQrFrame(FlutterQrFrameKind.RESPONSE, labelPattern)

        await { current() != null }
        val total = current()?.second ?: error("Missing signing-round response QR frame count")
        check(total in 1..32 && expected.length() == total)
        val frames = org.json.JSONArray()
        val captureAttempts = org.json.JSONArray()
        val transitionTrace = org.json.JSONArray()
        val transitionEvents = mutableSetOf<Triple<String, Int, Int>>()
        val transitionStartedAt = SystemClock.elapsedRealtime()
        signingRoundFrameCaptureProgress = progress
            .put("frameCount", total)
            .put("attempts", captureAttempts)
            .put("transitionTrace", transitionTrace)
            .put("transitionTraceTruncated", false)
        fun traceTransition(
            event: String,
            observed: Pair<Int, Int>?,
            expectedOrdinal: Int = 0,
            transition: Int = 0,
            captureIndex: Int = 0,
            completed: Boolean = false,
        ) {
            if (transitionTrace.length() >= 64) {
                progress.put("transitionTraceTruncated", true)
                return
            }
            if (!transitionEvents.add(Triple(event, transition, captureIndex))) return
            // Read the same existing test-visible state as the native reference
            // observer. Missing state is unavailable, never a new native query.
            val nativeIdle = mainValue {
                runCatching {
                    val delegate = MainActivity::class.java.getDeclaredField("sharedSpends\$delegate")
                        .apply { isAccessible = true }.get(activity) as Lazy<*>
                    if (!delegate.isInitialized()) return@runCatching null
                    val coordinator = delegate.value ?: return@runCatching null
                    val rounds = coordinator.javaClass.getDeclaredField("rounds")
                        .apply { isAccessible = true }.get(coordinator) ?: return@runCatching null
                    val operation = rounds.javaClass.getDeclaredField("operation")
                        .apply { isAccessible = true }.get(rounds) ?: return@runCatching null
                    !operation.javaClass.getDeclaredField("frameRunning")
                        .apply { isAccessible = true }.getBoolean(operation)
                }.getOrNull()
            }
            val entry = JSONObject()
                .put("event", event)
                .put("elapsedMs", SystemClock.elapsedRealtime() - transitionStartedAt)
                .put("observed", observed != null)
                .put("expectedOrdinal", expectedOrdinal)
                .put("transition", transition)
                .put("captureIndex", captureIndex)
                .put("completed", completed)
                .put("nativeFrameIdleAvailable", nativeIdle != null)
            observed?.let { entry.put("ordinal", it.first).put("count", it.second) }
            nativeIdle?.let { entry.put("nativeFrameIdle", it) }
            transitionTrace.put(entry)
        }
        fun observeOrdinal() = current()?.let { it.first to it.second }
        fun awaitOrdinal(event: String, expectedOrdinal: Int, transition: Int = 0, captureIndex: Int = 0) {
            stage = "signing-round capture $event ordinal await expected=$expectedOrdinal count=$total transition=$transition captureIndex=$captureIndex"
            traceTransition("$event-await-enter", observeOrdinal(), expectedOrdinal, transition, captureIndex)
            var lastObserved: Pair<Int, Int>? = null
            var completed = false
            try {
                await {
                    val observed = current()
                    lastObserved = observed?.let { it.first to it.second }
                    observed?.let { it.first == expectedOrdinal && it.second == total } == true
                }
                completed = true
            } finally {
                traceTransition("$event-await-observed", lastObserved, expectedOrdinal, transition, captureIndex, completed)
            }
        }
        if (total > 1) {
            traceTransition("pause-before", observeOrdinal())
            clickFlutter(FlutterControlId.QR_PAUSE)
            traceTransition("pause-returned", observeOrdinal())
            var transitions = 0
            while (current()?.first != 1 && transitions < total) {
                val observed = current() ?: error("Missing paused signing-round response ordinal")
                val ordinal = observed.first
                val next = if (ordinal == total) 1 else ordinal + 1
                traceTransition("normalize-next-before", ordinal to observed.second, next, transitions)
                clickFlutter(FlutterControlId.QR_NEXT_FRAME)
                traceTransition("normalize-next-returned", observeOrdinal(), next, transitions)
                awaitOrdinal("normalize", next, transition = transitions)
                transitions += 1
            }
            check(current()?.let { it.first to it.second } == (1 to total))
        }

        mainNow { activity.window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
        try {
            for (index in 1..total) {
                awaitOrdinal("capture-index", index, captureIndex = index)
                val expectedFrame = expected.getString(index - 1)
                var matched: JSONObject? = null
                for (attemptIndex in 0 until 30) {
                    val observedBefore = checkNotNull(current())
                    check(observedBefore.first == index && observedBefore.second == total)
                    val node = observedBefore.third
                    check(node.isVisibleToUser)
                    val bounds = android.graphics.Rect().also(node::getBoundsInScreen)
                    check(!bounds.isEmpty)
                    val screen = publicScreenshot(qrPrefix = "ur:", pureQrBounds = bounds)
                    try {
                        val crop = Bitmap.createBitmap(
                            screen,
                            bounds.left,
                            bounds.top,
                            bounds.width(),
                            bounds.height(),
                        )
                        try {
                            val output = ByteArrayOutputStream()
                            check(crop.compress(Bitmap.CompressFormat.PNG, 100, output))
                            val bytes = output.toByteArray()
                            check(bytes.size in 1..8 * 1024 * 1024)
                            val decodedResult = runCatching { decodeQrCropText(screen, bounds) }
                            val decoded = decodedResult.getOrNull()
                            val observedAfter = current()
                            val ordinalStable = observedAfter?.let {
                                it.first == index && it.second == total
                            } == true
                            val matchesExpected = ordinalStable && decoded == expectedFrame
                            val attempt = attemptIndex + 1
                            val fileSuffix = if (matchesExpected) {
                                "$index-of-$total"
                            } else {
                                "$index-of-$total-attempt-$attempt-mismatch"
                            }
                            val file = activity.filesDir.resolve(
                                "$filePrefix-response-$fileSuffix.png",
                            )
                            file.writeBytes(bytes)
                            val evidence = JSONObject()
                                .put("expectedOrdinal", index)
                                .put("observedOrdinalBefore", observedBefore.first)
                                .put("observedOrdinalAfter", observedAfter?.first ?: JSONObject.NULL)
                                .put("total", total)
                                .put("attempt", attempt)
                                .put("decoded", decoded ?: JSONObject.NULL)
                                .put(
                                    "decodeError",
                                    decodedResult.exceptionOrNull()?.javaClass?.simpleName ?: JSONObject.NULL,
                                )
                                .put("expectedSha256", sha256(expectedFrame.toByteArray()))
                                .put("observedSha256", decoded?.let { sha256(it.toByteArray()) } ?: JSONObject.NULL)
                                .put("pngSha256", sha256(bytes))
                                .put("sandboxPath", file.absolutePath)
                                .put("ordinalStable", ordinalStable)
                                .put("matchesExpected", matchesExpected)
                            captureAttempts.put(evidence)
                            if (matchesExpected) {
                                frames.put(evidence)
                                matched = evidence
                            }
                        } finally {
                            if (crop !== screen) crop.recycle()
                        }
                    } finally {
                        screen.recycle()
                    }
                    if (matched != null) break
                    Thread.sleep(100)
                }
                check(matched != null) {
                    "Displayed signing-round response pixels did not match paused frame $index of $total"
                }
                if (index < total) {
                    traceTransition("capture-next-before", observeOrdinal(), index + 1, captureIndex = index)
                    clickFlutter(FlutterControlId.QR_NEXT_FRAME)
                    traceTransition("capture-next-returned", observeOrdinal(), index + 1, captureIndex = index)
                    awaitOrdinal("capture-next", index + 1, captureIndex = index)
                }
            }
        } finally {
            mainNow { activity.window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
        }
        return JSONObject()
            .put("frameCount", total)
            .put("framePolicy", "1..32")
            .put("pixelDecode", "ZXing QR detector from displayed response screenshot crop")
            .put("matchesNativeMatrixFragments", true)
            .put("captureAttempts", captureAttempts)
            .put("frames", frames)
    }

    private fun decodeSigningRoundMatrices(source: JSONObject): org.json.JSONArray {
        check(source.getInt("version") == 1)
        val frames = source.getJSONArray("frames")
        check(frames.length() in 1..32)
        return org.json.JSONArray().also { decoded ->
            repeat(frames.length()) { index ->
                val frame = frames.getJSONObject(index)
                val size = frame.getInt("size")
                val modules = frame.getString("modules")
                check(size in 21..177 && modules.length == size * size)
                check(frame.getInt("index") == index && frame.getInt("count") == frames.length())
                val decodedFrame = ExpectedQrMatrixDecoder.decode(size, modules)
                check(decodedFrame.startsWith("ur:"))
                decoded.put(decodedFrame)
            }
        }
    }

    private fun canonicalPairedResponseDiagnostic(activity: E2EMainActivity): JSONObject =
        mainNowResult {
            val authentication = activity.testAuth.snapshot()
            JSONObject()
                .put("native", activity.signingRoundRuntimeDiagnostic())
                .put("protectedReads", E2EVaultKeys.protectedReads.get())
                .put("authenticationEventCount", authentication.length())
                .put("authenticationEvents", JSONArray(List(authentication.length()) { index ->
                    authentication.getJSONObject(index).getString("event")
                }))
        }

    private fun preserveCanonicalDiagnostic(
        activity: E2EMainActivity,
        namespace: String,
        name: String,
        value: JSONObject,
    ): JSONObject {
        check(canonicalPairedPath && targetContext.packageName == "com.chainapsis.seal.e2e")
        check(namespace.matches(Regex("^[a-f0-9]{32}$")))
        check(name in setOf(
            "response-native-matrices.json", "response-pre-decode-diagnostic.json",
            "response-failure-diagnostic.json",
        ))
        val directory = activity.filesDir.toPath().resolve("seal-canonical-paired").resolve(namespace)
        check(Files.isDirectory(directory, java.nio.file.LinkOption.NOFOLLOW_LINKS))
        val bytes = value.toString().toByteArray(Charsets.UTF_8)
        check(bytes.size in 1..512 * 1024)
        val path = directory.resolve(name)
        try {
            java.nio.channels.FileChannel.open(
                path, java.nio.file.StandardOpenOption.CREATE_NEW, java.nio.file.StandardOpenOption.WRITE,
            ).use { channel ->
                val buffer = ByteBuffer.wrap(bytes)
                while (buffer.hasRemaining()) channel.write(buffer)
                channel.force(true)
            }
            return JSONObject().put("path", path.toString())
                .put("bytes", bytes.size).put("sha256", sha256(bytes))
        } finally {
            bytes.fill(0)
        }
    }

    private fun signingRoundFrameSnapshot(activity: E2EMainActivity): JSONObject? {
        val serialObserver = signingRoundPath && signingRoundProfile in
            setOf(null, "continuation", "voting-single", "voting-multi")
        var resumePlayback = false
        fun nativeFrameIdle(): Boolean {
            val delegate = MainActivity::class.java.getDeclaredField("sharedSpends\$delegate")
                .apply { isAccessible = true }.get(activity) as Lazy<*>
            val coordinator = checkNotNull(delegate.value)
            val rounds = coordinator.javaClass.getDeclaredField("rounds")
                .apply { isAccessible = true }.get(coordinator)
            val operation = rounds.javaClass.getDeclaredField("operation")
                .apply { isAccessible = true }.get(rounds) ?: return false
            return !operation.javaClass.getDeclaredField("frameRunning")
                .apply { isAccessible = true }.getBoolean(operation)
        }
        if (serialObserver) {
            val label = Regex(
                "Signed response QR frame ([1-9][0-9]?) of ([1-9][0-9]?)\\. Scan with your wallet app\\.",
            )
            stage = "signing-round observer waits for painted frame"
            var count: Int? = null
            await {
                count = currentFlutterQrFrame(FlutterQrFrameKind.RESPONSE, label)?.second
                count != null
            }
            resumePlayback = checkNotNull(count) > 1
            if (resumePlayback) {
                clickFlutter(FlutterControlId.QR_PAUSE)
                awaitFlutter("Play QR")
            }
            stage = "signing-round observer waits for native frame ACK"
            await(::nativeFrameIdle)
            sendStatus(2, Bundle().apply {
                putString("signingRoundObserverBoundary", JSONObject()
                    .put("referenceSource", "existing native frame RPC after UI pause and ACK")
                    .put("paintedFirstFrameObserved", true)
                    .put("playbackPaused", resumePlayback)
                    .put("nativeFrameIdle", true).toString())
            })
            stage = "signing-round serialized native reference snapshot"
        }
        val completed = java.util.concurrent.CountDownLatch(1)
        val result = java.util.concurrent.atomic.AtomicReference<Result<JSONObject?>?>()
        val delivered = java.util.concurrent.atomic.AtomicBoolean(false)
        mainNow {
            activity.signingRoundFrameSnapshot {
                check(delivered.compareAndSet(false, true))
                result.set(it)
                completed.countDown()
            }
        }
        check(completed.await(30, java.util.concurrent.TimeUnit.SECONDS)) {
            "Indexed signing-round response snapshot timed out"
        }
        val snapshot = checkNotNull(result.get()).getOrThrow()
        if (serialObserver) {
            await(::nativeFrameIdle)
            if (resumePlayback) {
                clickFlutter(FlutterControlId.QR_PLAY)
                awaitFlutter("Pause QR")
            }
        }
        return snapshot
    }

    private fun runUnifiedScanSupplement(report: Bundle) {
        check(targetContext.packageName == "com.chainapsis.seal.e2e")
        val activity = startActivitySync(fixtureIntent().addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()
        verifyAppNavigation(activity)
        enterAndRestore(activity)
        allow(activity)
        awaitSharedSpendHome()
        val reads = E2EVaultKeys.protectedReads.get()
        val authentication = activity.testAuth.snapshot().length()
        val results = JSONArray()
        for (name in listOf("rotated_external", "internal_change", "other_account")) {
            stage = "unified address $name through Home Scan request"
            mainNow { activity.unifiedAddressFixture = name }
            clickFlutter(FlutterControlId.ACTION_SCAN_REQUEST)
            allowSigningRoundCameraIfPrompted()
            val title = when (name) {
                "rotated_external" -> "Receive address verified"
                "internal_change" -> "This is a change address"
                else -> "Not from Account 0"
            }
            awaitFlutter(title)
            val expectedAddress = mainNowResult {
                activity.addressCaptures.snapshot().getJSONObject(results.length()).getString("address")
            }
            revealFlutter(expectedAddress)
            val captureIndex = results.length()
            stage = "unified address $name awaits exact capture release"
            var releaseWaitDiagnostic: JSONObject? = null
            try {
                await {
                    releaseWaitDiagnostic = activity.unifiedCaptures.addressReleaseDiagnostic(captureIndex)
                    activity.unifiedCaptures.addressReleaseReady(captureIndex)
                }
            } catch (failure: Throwable) {
                report.putString("unifiedAddressReleaseFailureDiagnostic",
                    (releaseWaitDiagnostic ?: JSONObject().put("expectedIndex", captureIndex)
                        .put("sampleAvailable", false)).toString())
                throw failure
            }
            mainNow { activity.unifiedCaptures.completeAddress(captureIndex) }
            clickFlutter(FlutterControlId.RESPONSE_HIDE_HOME)
            awaitSigningRoundHome(expectedOwners = 0)
            await { activity.allUnifiedCapturesReleased() }
            mainNow {
                val capture = activity.unifiedCaptures.snapshot().getJSONObject(results.length())
                check(capture.getString("evidenceScope") == "synthetic_logical_capture")
                check(capture.getString("origin") == "unified")
                check(capture.getInt("neutralFragments") == 1)
                check(capture.getString("selection") == "address")
                check(capture.getInt("viewCount") == 1)
                check(capture.getInt("bindCount") == 1 && capture.getInt("startCount") == 1 &&
                    capture.getInt("closedCount") == 1)
                check(capture.getBoolean("samePhysicalAdmission"))
                check(capture.getString("selectedPurpose") == "RECEIVE_ADDRESS")
                check(capture.getLong("selectedToken") == capture.getLong("physicalToken"))
                check(capture.getInt("selectedViewId") == capture.getInt("physicalViewId"))
                check(capture.getLong("selectedGeneration") == capture.getLong("physicalGeneration"))
                check(!capture.getBoolean("replacementViewAttempted"))
                check(!capture.getBoolean("firstFragmentReinjected"))
                check(capture.getString("syntheticCoordinatorStopResult") == "CLOSED")
                check(capture.getBoolean("syntheticPumpWasRunning"))
                check(capture.getBoolean("presentationAckExact"))
                check(capture.getBoolean("hostReleasedAfterAck"))
                check(capture.getJSONArray("syntheticLogicalClosureOrder").toString() ==
                    "[\"fixtureConcealed\",\"fixtureEndpointRetired\",\"fixtureUnbound\",\"fixtureCameraClosedEvent\",\"fixtureChannelRetired\",\"fixtureCaptureUseClosed\",\"fixtureHiddenAck\",\"fixtureHostReleased\"]")
            }
            results.put(JSONObject().put("case", name).put("visibleTitle", title)
                .put("native", mainNowResult { activity.unifiedRuntimeDiagnostic() }))
            check(E2EVaultKeys.protectedReads.get() == reads)
            check(activity.testAuth.snapshot().length() == authentication)
        }
        stage = "unknown unified QR cancel and Settings recovery"
        mainNow { activity.unifiedAddressFixture = null; activity.twoAppRequestFrames = listOf("not a vault QR") }
        clickFlutter(FlutterControlId.ACTION_SCAN_REQUEST)
        await { activity.unifiedCaptures.snapshot().optJSONObject(3)?.optBoolean("unsupportedObserved") == true }
        // The native unsupported observation above proves an active neutral
        // owner. Do not mistake the Home Scan request action for its heading.
        awaitFlutter("Scan request")
        awaitFlutter("Cancel")
        check(flutterNode(FlutterControlId.ACTION_SCAN_REQUEST, action = true) == null)
        awaitFlutter("This QR isn't a request or address from your wallet app.")
        clickFlutter(FlutterControlId.ACTION_CANCEL)
        awaitSigningRoundHome(expectedOwners = 0)
        await { activity.allUnifiedCapturesReleased() }
        mainNow { activity.unifiedCaptures.completeRejected(activity) }
        clickFlutter(FlutterControlId.SETTINGS_ENTRY)
        awaitFlutterScreenText(FlutterScreenId.SETTINGS, "Settings")
        clickFlutter(FlutterControlId.SETTINGS_NETWORK)
        val option = flutterNode(FlutterControlId.SETTINGS_NETWORK_TESTNET_OPTION, action = true)
            ?: error("Network selection is not enabled after cancelled scan")
        check(option.isEnabled && option.isVisibleToUser)
        clickFlutter(FlutterControlId.ACTION_CLOSE)
        check(uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_BACK))
        awaitSigningRoundHome(expectedOwners = 0)
        check(E2EVaultKeys.protectedReads.get() == reads)
        check(activity.testAuth.snapshot().length() == authentication)
        report.putString("unifiedScanEvidence", JSONObject()
            .put("schema", "vizor.android-unified-scan-supplement.v2")
            .put("provenance", "synthetic-logical-capture")
            .put("cameraXCoverage", "none")
            .put("addressCameraXCoverage", false)
            .put("cases", results)
            .put("syntheticLogicalHandoffs", mainNowResult { activity.unifiedCaptures.snapshot() })
            .put("unknownCancelled", true).put("settingsAndNetworkEnabled", true)
            .put("additionalProtectedReads", E2EVaultKeys.protectedReads.get() - reads)
            .put("finalNative", mainNowResult { activity.unifiedRuntimeDiagnostic() }).toString())
        finish(Activity.RESULT_OK, report)
    }

    private fun runSigningRoundPath(report: Bundle) {
        check(targetContext.packageName == "com.chainapsis.seal.e2e")
        val root = targetContext.noBackupFilesDir.toPath().resolve("e2e-recovery")
        Files.deleteIfExists(root.resolve("vault/vault.bin"))
        Files.deleteIfExists(root.resolve("vault/vault.expected"))
        Files.deleteIfExists(root.resolve("key-marker"))
        val activity = startActivitySync(
            fixtureIntent()
                .putExtra("vaultMultiWalletStoreMode", true)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        ) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()
        check(activity.multiWalletStoreMode)

        stage = "signing-round public fixture restoration"
        verifyAppNavigation(activity)
        enterAndRestore(activity)
        allow(activity)
        awaitSharedSpendHome()
        val hiddenOnly = signingRoundProfile == "hidden"
        val hiddenOpenEvidence = if (hiddenOnly) {
            E2EVaultKeys.protectedReads.set(0)
            mainNow { activity.appFaultCounters.reset(); activity.testAuth.resetEvidence() }
            openSigningRoundHiddenContext(activity)
        } else null
        val pairingReads = E2EVaultKeys.protectedReads.get()
        val pairingAuth = activity.testAuth.snapshot().length()
        val pairingSha256 = if (hiddenOnly) {
            verifySigningRoundPairing(
                activity,
                case = "nfkd-hidden-owned-transparent-two-round",
                equivalentCase = null,
            )
        } else {
            verifySigningRoundPairing(activity)
        }
        val hiddenPairingEvidence = if (hiddenOnly) {
            check(E2EVaultKeys.protectedReads.get() == pairingReads)
            val events = activity.testAuth.snapshot()
            check(events.length() == pairingAuth)
            mainNow {
                check(activity.nativeVault.passphraseContextKind() == AndroidPassphraseContextKind.PASSPHRASE)
            }
            JSONObject()
                .put("protectedReads", 1)
                .put("authenticationPresentations", 1)
        } else null
        E2EVaultKeys.protectedReads.set(0)
        mainNow { activity.appFaultCounters.reset(); activity.testAuth.resetEvidence() }

        val ordinary = signingRoundAsset("base-ordinary-ironwood", 0)
        val linked0 = signingRoundAsset("base-owned-transparent-two-round", 0)
        val linked1 = signingRoundAsset("base-owned-transparent-two-round", 1)
        val cases = org.json.JSONArray().also { signingRoundCompletedCases = it }
        val continuationOnly = signingRoundProfile == "continuation"
        val votingOnly = signingRoundProfile in setOf("voting-single", "voting-multi")
        if (votingOnly) {
            val voting = signingRoundAsset(checkNotNull(signingRoundProfile), 0)
            cases.put(presentSigningRound(activity, voting, replay = false, assertReviewHasNoAuthorization = true))
            check(E2EVaultKeys.protectedReads.get() == 1)
            check(activity.appFaultCounters.finishCalls.get() == 1)
        } else if (hiddenOnly) {
            val hidden0 = signingRoundAsset("nfkd-hidden-owned-transparent-two-round", 0)
            val hidden1 = signingRoundAsset("nfkd-hidden-owned-transparent-two-round", 1)
            mainNow {
                check(activity.nativeVault.passphraseContextKind() == AndroidPassphraseContextKind.PASSPHRASE)
            }
            cases.put(presentSigningRound(
                activity,
                hidden0,
                replay = false,
                assertReviewHasNoAuthorization = true,
            ))
            mainNow {
                check(activity.nativeVault.passphraseContextKind() == AndroidPassphraseContextKind.PASSPHRASE)
            }
            cases.put(presentSigningRound(
                activity,
                hidden1,
                replay = false,
                assertReviewHasNoAuthorization = true,
            ))
            mainNow {
                check(activity.nativeVault.passphraseContextKind() == AndroidPassphraseContextKind.PASSPHRASE)
            }
            check(E2EVaultKeys.protectedReads.get() == 2)
            check(activity.appFaultCounters.finishCalls.get() == 2)
        } else if (continuationOnly) {
            cases.put(presentSigningRound(activity, linked0, replay = false))
            cases.put(presentSigningRound(activity, linked1, replay = false))
            check(E2EVaultKeys.protectedReads.get() == 2)
            check(activity.appFaultCounters.finishCalls.get() == 2)
        } else {
            cases.put(presentSigningRound(activity, ordinary, replay = false))

            stage = "signing-round future child rejected before parent"
            val readsBeforeBadStage = E2EVaultKeys.protectedReads.get()
            activity.twoAppRequestFrames = linked1.frames
            scrollFlutterToTop()
            clickFlutter(FlutterControlId.ACTION_SCAN_REQUEST)
            awaitFlutterScreenText(FlutterScreenId.REQUEST_SCAN, "Request unavailable")
            check(E2EVaultKeys.protectedReads.get() == readsBeforeBadStage)
            clickFlutter(FlutterControlId.ACTION_CLOSE_REQUEST)
            awaitSigningRoundHome(expectedOwners = 0)

            cases.put(presentSigningRound(activity, linked0, replay = false))
            cases.put(presentSigningRound(activity, linked1, replay = false))
            check(E2EVaultKeys.protectedReads.get() == 3)
            check(activity.appFaultCounters.finishCalls.get() == 3)
        }
        var hiddenBackgroundEvidence: JSONObject? = null
        if (hiddenOnly) {
            val reads = E2EVaultKeys.protectedReads.get()
            val authentication = activity.testAuth.snapshot().toString()
            check(uiAutomation.performGlobalAction(
                android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_HOME,
            ))
            await {
                !activity.hasWindowFocus() && !activity.nativeVault.isBusy &&
                    activity.nativeVault.passphraseContextKind() == AndroidPassphraseContextKind.BASE &&
                    !activity.signingRoundRuntimeDiagnostic().getBoolean("ownerPresent")
            }
            targetContext.startActivity(fixtureIntent().addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT,
            ))
            await { activity.hasWindowFocus() }
            awaitSigningRoundHome(expectedOwners = 0)
            check(E2EVaultKeys.protectedReads.get() == reads)
            check(activity.testAuth.snapshot().toString() == authentication)
            hiddenBackgroundEvidence = JSONObject()
                .put("restoredBase", true)
                .put("ownerAbsent", true)
                .put("additionalProtectedReads", 0)
                .put("additionalAuthenticationPresentations", 0)
        }
        report.putString(
            "signingRoundEvidence",
            JSONObject()
                .put("schema", "seal.android-signing-round-app-e2e.v2")
                .put("syntheticOnly", org.json.JSONArray(listOf(
                    "vault custody", "authentication", "decoded camera frames",
                    "logical camera lifecycle events",
                )))
                .put("network", "testnet")
                .put("profile", signingRoundProfile ?: "all")
                .put("pairingSha256", pairingSha256)
                .put("hiddenOpen", hiddenOpenEvidence ?: JSONObject.NULL)
                .put("hiddenPairing", hiddenPairingEvidence ?: JSONObject.NULL)
                .put("hiddenBackground", hiddenBackgroundEvidence ?: JSONObject.NULL)
                .put("cases", cases)
                .put("badStageRejectedBeforeProtectedRead", !continuationOnly && !hiddenOnly && !votingOnly)
                .put("doneTerminallyRetiresOwner", true)
                .put("syntheticLogicalHandoffs", mainNowResult { activity.unifiedCaptures.snapshot() })
                .put("finalNative", mainNowResult {
                    activity.unifiedRuntimeDiagnostic().put("selectedOwnerCount",
                        activity.sharedSpendRuntimeDiagnostic().getInt("ownerCount"))
                })
                .put("continuationUsesPrivateNativePrefix", !votingOnly)
                .put("votingReviewValidated", votingOnly)
                .toString(),
        )
        activity.twoAppRequestFrames = null
        finish(Activity.RESULT_OK, report)
    }

    /** Explicit runtime scenarios; never used by the existing signing acceptance lanes. */
    private fun runWalkthroughR3(report: Bundle) {
        check(targetContext.packageName == "com.chainapsis.seal.e2e")
        val scenario = checkNotNull(walkthroughCase)
        walkthroughDirectory = java.io.File(targetContext.filesDir, "walkthrough-r3/$walkthroughRun").apply {
            check(!exists()); check(mkdirs())
        }
        var failureType: String? = null
        var failureDiagnostic: JSONObject? = null
        try {
            selectFixtureNetworkThroughSettings(report)
            val activity = startActivitySync(Intent(targetContext, E2EMainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK).putExtra("vaultWalkthroughR3", true)
                .putExtra("vaultCameraPath", scenario == "permission-settings")) as E2EMainActivity
            currentActivity = activity
            check(activity.walkthroughR3 && !activity.creationMode && !activity.directDiceLane)
            check(activity.recoveryNativeOverride == null)
            if (scenario == "cold-observe") walkthroughColdObserve(activity)
            else {
                check(!Files.exists(activity.testRoot.resolve("vault/vault.bin")))
                if (scenario.startsWith("backup-") || scenario in setOf("words-home", "words-screen-off",
                        "save-auth-retry", "kill-words")) walkthroughRecovery(activity, scenario)
                else {
                    walkthroughRestorePublic(activity)
                    when (scenario) {
                        "rounds-background" -> walkthroughRounds(activity)
                        "response-back" -> walkthroughResponse(activity)
                        "permission-settings" -> walkthroughPermission(activity)
                        "kill-review", "kill-response" -> walkthroughKillRequest(activity, scenario)
                        else -> error("Unknown closed runtime scenario")
                    }
                }
            }
            walkthroughCheckpoint("complete")
        } catch (error: Throwable) {
            // No exception message, generic legacy dump or AX traversal in a random-word interval.
            failureType = error.javaClass.simpleName
            // Static call-site metadata only: never message, cause text or toString().
            failureDiagnostic = JSONObject().put("frames", JSONArray(error.stackTrace.take(12).map {
                JSONObject().put("className", it.className).put("methodName", it.methodName)
                    .put("fileName", it.fileName ?: JSONObject.NULL).put("lineNumber", it.lineNumber)
            })).put("vaultFailureCode", (error as? VaultFailure)?.code?.name ?: JSONObject.NULL)
            runCatching {
                currentActivity?.let { activity -> mainValue {
                    failureDiagnostic!!.put("currentActivityIdentity", System.identityHashCode(activity))
                        .put("currentActivityTaskId", activity.taskId)
                        .put("failureElapsedRealtimeMillis", SystemClock.elapsedRealtime())
                        .put("generatedCreateCount", activity.walkthroughGeneratedCreates())
                        .put("backupCheckCount", activity.walkthroughBackupChecks().size)
                    runCatching { activity.walkthroughRecoveryDiagnostic() }
                        .onSuccess { failureDiagnostic!!.put("nativeRecoveryStateAtFailure", it) }
                        .onFailure { failureDiagnostic!!.put("nativeRecoveryStateUnavailable", true) }
                } }
            }
        } finally {
            // Cleanup failure must not escape to the legacy screenshot/AX catch.
            runCatching {
                currentActivity?.let(::walkthroughRetireRecovery)
            }.onFailure {
                walkthroughSensitive = true
                walkthroughCleanupUncertain = true
                if (failureType == null) failureType = it.javaClass.simpleName
            }
        }
        val evidence = walkthroughResult(if (failureType == null) "passed" else "failed")
        if (failureType != null) {
            if (walkthroughCase in setOf("words-home", "words-screen-off", "rounds-background")) {
                runCatching { walkthroughPostCleanupSurface() }
                    .onSuccess { evidence.put("postCleanupSurface", it) }
                    .onFailure { evidence.put("postCleanupSurface", JSONObject()
                        .put("collected", false).put("reason", "diagnostic_unavailable")) }
            }
            evidence.put("failureType", failureType)
            failureDiagnostic?.let { evidence.put("failureDiagnostic", it) }
            if (!walkthroughSensitive && walkthroughPublicFixture) runCatching {
                evidence.put("observedState", walkthroughPublicState())
                walkthroughSavePublicScreen("failure-public.png")
            }.onFailure { evidence.put("observationFailed", true) }
        }
        runCatching { java.io.File(walkthroughDirectory, "result.json").writeText(evidence.toString(2)) }
            .onFailure { failureType = "EvidenceWriteFailure"; evidence.put("status", "failed").put("evidenceWriteFailed", true) }
        report.putString("walkthroughR3Evidence", evidence.toString())
        finish(if (failureType == null) Activity.RESULT_OK else Activity.RESULT_CANCELED, report)
    }

    private fun walkthroughRetireRecovery(activity: E2EMainActivity) {
        try {
            val requiresRecoveryRelease = !walkthroughPublicFixture || mainValue {
                descendants(activity.window.decorView).any { it is AndroidRecoveryOverlay }
            }
            mainNow {
                // Existing interrupt conceals words before native draft/prepared-key cleanup.
                descendants(activity.window.decorView).filterIsInstance<AndroidRecoveryOverlay>()
                    .toList().forEach { it.interrupt() }
            }
            await { descendants(activity.window.decorView).none { it is AndroidRecoveryOverlay } &&
                !activity.nativeVault.isBusy && (!requiresRecoveryRelease ||
                AndroidVaultStorageGate.process.observationTicket() != null) }
            mainNow {
                check(!activity.nativeVault.hasCleanupFault && !AndroidVaultStorageGate.process.hasCleanupFault)
                check(descendants(activity.window.decorView).none { it is NativeSecretWordCell })
            }
        } finally {
            mainNow { activity.clearDirectDiceWords() }
        }
    }

    private fun walkthroughResult(status: String) = JSONObject()
        .put("schema", "vizor.android-walkthrough-r3.v1").put("scenario", walkthroughCase)
        .put("status", status).put("phase", walkthroughPhase).put("processId", android.os.Process.myPid())
        .put("checkpoints", walkthroughCheckpoints).put("syntheticCustody", true)
        .put("activityLifecycle", walkthroughLifecycleEvidence())
        .put("optionalCaptures", walkthroughCaptures)
        .put("responseObservation", walkthroughResponseObservation ?: JSONObject.NULL)
        .put("syntheticAuthentication", true).put("realOsVaultAuthentication", false)
        .put("decodedRequestInputSynthetic", walkthroughCase in setOf(
            "rounds-background", "response-back", "kill-review", "kill-response"))
        .put("randomWordEvidenceRetained", false)
        .put("recoveryCleanupUncertain", walkthroughCleanupUncertain)
        .put("hostStopOnly", walkthroughCleanupUncertain)

    private fun walkthroughPostCleanupSurface(): JSONObject {
        val activity = checkNotNull(currentActivity)
        val safe = !walkthroughCleanupUncertain && mainValue { activity.walkthroughPostCleanupReady() }
        if (!safe) return JSONObject().put("collected", false).put("reason", "cleanup_not_proven")
        if (!activity.hasWindowFocus()) return JSONObject().put("collected", false).put("reason", "app_not_focused")
        val root = uiAutomation.rootInActiveWindow
            ?: return JSONObject().put("collected", false).put("reason", "no_accessibility_root")
        if (root.packageName?.toString() != targetContext.packageName) {
            return JSONObject().put("collected", false).put("reason", "other_window_active")
        }
        // Presence checks only: no child text/description, value or hierarchy export.
        val ids = mapOf(
            "welcome" to "vault.screen.welcome", "standby" to "vault.screen.home",
            "protectionDetails" to "vault.setup.protection_details",
            "protectionCheck" to "vault.setup.check_protection",
            "unlockOrRecheck" to "vault.settings.recheck",
            "troubleOrRecoverySteps" to "vault.recovery.steps",
            "recovery" to "vault.screen.recovery", "requestScan" to "vault.screen.request_scan",
            "review" to "vault.screen.review", "response" to "vault.screen.response",
        )
        val present = ids.mapValues { false }.toMutableMap()
        var visited = 0
        var truncated = false
        fun visit(node: AccessibilityNodeInfo, depth: Int) {
            if (visited >= 2048) { truncated = true; return }
            visited++
            if (depth > 48) { truncated = true; return }
            if (node.isVisibleToUser) ids.forEach { (name, id) ->
                if (node.viewIdResourceName == id) present[name] = true
            }
            val count = minOf(node.childCount, 128)
            var index = 0
            while (index < count && visited < 2048) {
                node.getChild(index++)?.let { visit(it, depth + 1) }
            }
            if (node.childCount > 128 || index < count) truncated = true
        }
        visit(root, 0)
        val labels = mapOf(
            "protection" to "Device protection", "locked" to "Wallet locked",
            "trouble" to "Trouble unlocking?", "cleanupUncertain" to "This step could not be closed safely",
            "standby" to "Scan request", "opening" to "Opening your wallet…",
            "storageUnavailable" to "Storage could not be checked",
        )
        val catalog = JSONObject()
        labels.forEach { (name, label) ->
            val matches = root.findAccessibilityNodeInfosByText(label)
            catalog.put(name, matches.take(8).any { it.isVisibleToUser })
            if (matches.size > 8) truncated = true
        }
        if (!mainValue { activity.walkthroughPostCleanupReady() }) {
            return JSONObject().put("collected", false).put("reason", "cleanup_changed")
        }
        return JSONObject().put("collected", true).put("cleanupProven", true)
            .put("staticIdPresence", JSONObject(present)).put("staticCatalogPresence", catalog)
            .put("observationTruncated", truncated)
    }

    private fun walkthroughPublicState(): JSONObject {
        check(!walkthroughSensitive && walkthroughPublicFixture)
        val activity = checkNotNull(currentActivity)
        val keyguard = activity.getSystemService(android.app.KeyguardManager::class.java)
        val state = JSONObject().put("keyguardLocked", keyguard.isKeyguardLocked)
            .put("deviceLocked", keyguard.isDeviceLocked).put("windowFocus", activity.hasWindowFocus())
            .put("activityDestroyed", activity.isDestroyed).put("activityFinishing", activity.isFinishing)
            .put("inventoryStatus", activity.lastInventoryState?.name ?: "not_observed")
            .put("nativeBusy", activity.nativeVault.isBusy).put("cleanupFault", activity.nativeVault.hasCleanupFault)
            .put("syntheticAuthDialog", activity.testAuth.dialog?.isShowing == true)
        val activePackage = uiAutomation.rootInActiveWindow?.packageName?.toString() ?: "none"
        state.put("activePackage", activePackage)
        val screens = JSONObject()
        if (activePackage == targetContext.packageName) {
            FlutterScreenId.entries.forEach { screens.put(it.name, flutterScreenNode(it)?.isVisibleToUser == true) }
        }
        state.put("screenRolesObserved", activePackage == targetContext.packageName)
        return state.put("screens", screens)
    }

    private fun walkthroughCheckpoint(phase: String, waitForHost: Boolean = false) {
        walkthroughPhase = phase
        val activity = checkNotNull(currentActivity)
        val index = ++walkthroughCheckpointCount
        val entry = JSONObject().put("phase", phase).put("index", index)
            .put("processId", android.os.Process.myPid()).put("sensitive", walkthroughSensitive)
            .put("publicFixture", walkthroughPublicFixture)
            .put("screenshotAllowed", !walkthroughSensitive && walkthroughPublicFixture)
            .put("keepScreenOn", mainValue { activity.window.attributes.flags and
                android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON != 0 })
            .put("generatedCreates", activity.walkthroughGeneratedCreates())
        if (phase == "round_background_stopped" || phase == "round_background_return") {
            entry.put("activityLifecycleState", mainValue { activity.lifecycle.currentState.name })
                .put("activityWindowFocus", mainValue { activity.hasWindowFocus() })
        }
        if (phase == "synthetic_save_auth_retry") {
            runCatching { mainValue { activity.walkthroughRecoveryDiagnostic() } }
                .onSuccess { entry.put("nativeRecoveryStateBeforeRetry", it) }
                .onFailure { entry.put("nativeRecoveryStateUnavailable", true) }
        }
        walkthroughCheckpoints.put(entry)
        java.io.File(walkthroughDirectory, "checkpoint.json").writeText(entry.toString(2))
        sendStatus(2, Bundle().apply { putString("walkthroughCheckpoint", entry.toString()) })
        if (waitForHost) {
            val resume = java.io.File(walkthroughDirectory, "resume-$index")
            val deadline = SystemClock.elapsedRealtime() + 60_000
            while (!resume.exists() && SystemClock.elapsedRealtime() < deadline) Thread.sleep(50)
            check(resume.isFile)
            check(resume.delete())
        }
    }

    private fun walkthroughAwaitHome(activity: E2EMainActivity, normalUnlock: Boolean = false) {
        var unlockAttempted = false
        repeat(300) {
            // Wait for our foreground window, without querying another app's roles.
            if (uiAutomation.rootInActiveWindow?.packageName?.toString() == targetContext.packageName) {
                if (mainValue { activity.testAuth.dialog?.isShowing == true }) {
                    check(normalUnlock && !unlockAttempted)
                    unlockAttempted = true
                    walkthroughCheckpoint("synthetic_entry_prompt_presented")
                    allow(activity) // Existing prompt, never a real OS-authentication claim.
                } else {
                    if (flutterScreenNode(FlutterScreenId.HOME)?.isVisibleToUser == true) return
                    if (normalUnlock && !unlockAttempted &&
                        flutterNode(FlutterControlId.SETTINGS_RECHECK, action = true) != null &&
                        flutterNode("Unlock wallet") != null) {
                        walkthroughCheckpoint("explicit_unlock_offered")
                        clickFlutter(FlutterControlId.SETTINGS_RECHECK)
                        unlockAttempted = true
                        allow(activity)
                    }
                }
            }
            Thread.sleep(50)
        }
        error("Typed Home not reached")
    }

    private fun walkthroughRestorePublic(activity: E2EMainActivity) {
        walkthroughPhase = "public_restore_entry"
        clickFlutter(FlutterControlId.SETUP_RESTORE)
        await { descendants(activity.window.decorView).any { it is AndroidRecoveryOverlay } }
        enterAndRestore(activity)
        allow(activity)
        walkthroughPublicFixture = true // Only the fixed23 abandon + art path above; no create call.
        walkthroughAwaitHome(activity, normalUnlock = true)
        check(activity.walkthroughGeneratedCreates() == 0)
        selectFixtureNetworkAfterWalletReady()
        walkthroughCheckpoint("public_restored_home")
    }

    private fun walkthroughAnswer(activity: E2EMainActivity, wrong: Boolean) {
        repeat(3) {
            mainNow {
                activity.answerWalkthroughConfirmation(wrong) { word ->
                    val input = recoveryWordInput(activity.window.decorView)
                    check(input.isEnabled)
                    input.setText(word)
                    input.onEditorAction(android.view.inputmethod.EditorInfo.IME_ACTION_NEXT)
                }
            }
            waitForIdleSync()
        }
        click(activity, R.id.vault_native_recovery_primary)
    }

    private fun walkthroughChecks(activity: E2EMainActivity, expected: List<Pair<Int, Int>>) {
        check(mainValue { activity.walkthroughBackupChecks() } == expected)
        java.io.File(walkthroughDirectory, "backup-checks.json").writeText(JSONArray(expected.map {
            JSONObject().put("status", it.first).put("remaining", it.second)
        }).toString(2))
    }

    private fun walkthroughRecovery(activity: E2EMainActivity, scenario: String) {
        walkthroughSensitive = true
        walkthroughPhase = "created_setup_entry"
        launchFlutterCreation(activity) // Real Created entropy; no public restore replacement.
        walkthroughPhase = "actual_created_words"
        await { activity.walkthroughGeneratedCreates() == 1 && activity.hasDirectDiceWords() }
        if (scenario in setOf("words-home", "words-screen-off", "kill-words")) {
            check(mainValue { activity.window.attributes.flags and
                android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON != 0 })
            if (scenario == "kill-words") { walkthroughKillCheckpoint(activity, "words"); return }
            walkthroughCheckpoint(scenario, waitForHost = true) // Host records dumpsys and actual Home/Power.
            await { descendants(activity.window.decorView).none { it is AndroidRecoveryOverlay } }
            check(!activity.hasDirectDiceWords())
            walkthroughSensitive = false
            awaitFlutterScreen(FlutterScreenId.WELCOME)
            awaitFlutter("Wallet setup stopped when Vizor Vault left the screen. Nothing was saved. Start setup again.")
            check(mainValue { activity.window.attributes.flags and
                android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON == 0 })
            return
        }
        click(activity, R.id.vault_native_recovery_primary)
        if (scenario.startsWith("backup-exhaust-")) {
            repeat(3) { walkthroughAnswer(activity, wrong = true) }
            walkthroughChecks(activity, listOf(24 to 2, 24 to 1, 25 to 0))
            check(!activity.hasDirectDiceWords())
            check(mainValue { descendants(activity.window.decorView).none { it is NativeSecretWordCell } })
            if (scenario == "backup-exhaust-restart") {
                click(activity, R.id.vault_native_recovery_primary)
                check(activity.walkthroughGeneratedCreates() == 2 && activity.hasDirectDiceWords())
                click(activity, R.id.vault_native_recovery_close)
            } else {
                if (scenario == "backup-exhaust-back") {
                    check(uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_BACK))
                } else click(activity, R.id.vault_native_recovery_close)
            }
            await { descendants(activity.window.decorView).none { it is AndroidRecoveryOverlay } }
            check(!activity.hasDirectDiceWords())
            walkthroughSensitive = false
            if (scenario != "backup-exhaust-restart") {
                awaitFlutterScreen(FlutterScreenId.WELCOME)
                awaitFlutterActions(FlutterControlId.SETUP_CREATE)
                check(flutterNode("Vault setup cancelled.") == null)
            } else {
                // A fresh, unexhausted draft uses ordinary cancellation. Observe
                // Flutter publication before instrumentation can close the app.
                awaitFlutter("Device protection")
                revealFlutter("Vault setup cancelled.")
                awaitFlutterActions(FlutterControlId.SETUP_CREATE)
                check(flutterScreenNode(FlutterScreenId.WELCOME) == null)
            }
            check(flutterNode("Wallet setup stopped when Vizor Vault left the screen. Nothing was saved. Start setup again.") == null)
            check(!Files.exists(activity.testRoot.resolve("vault/vault.bin")))
            walkthroughCheckpoint("backup_final_flutter_" +
                if (scenario == "backup-exhaust-restart") "protection_cancelled" else "welcome_silent")
            return
        }
        if (scenario in setOf("backup-retry-save", "backup-show-again")) {
            walkthroughAnswer(activity, wrong = true)
            walkthroughChecks(activity, listOf(24 to 2))
            if (scenario == "backup-show-again") {
                mainNow {
                    val overlay = currentNativeOverlay(activity)
                    val control = descendants(overlay).filterIsInstance<Button>().single {
                        it.text.toString() == activity.getString(R.string.native_recovery_show_words_again)
                    }
                    check(control.isEnabled && control.performClick())
                }
                click(activity, R.id.vault_native_recovery_primary)
                walkthroughAnswer(activity, wrong = true)
                walkthroughChecks(activity, listOf(24 to 2, 24 to 1))
            }
        }
        walkthroughAnswer(activity, wrong = false)
        val expected = when (scenario) {
            "backup-retry-save" -> listOf(24 to 2, 0 to 1)
            "backup-show-again" -> listOf(24 to 2, 24 to 1, 0 to 0)
            else -> listOf(0 to 2)
        }
        walkthroughChecks(activity, expected)
        click(activity, R.id.vault_native_recovery_primary)
        if (scenario == "save-auth-retry") {
            await { activity.testAuth.dialog?.isShowing == true }
            mainNow { activity.testAuth.dialog!!.cancel() } // Synthetic DENIED, not system CANCELED5.
            await { descendants(activity.window.decorView).filterIsInstance<TextView>().any {
                it.text.toString() == activity.getString(R.string.native_passphrase_unlock_retry)
            } }
            check(activity.walkthroughGeneratedCreates() == 1)
            walkthroughCheckpoint("synthetic_save_auth_retry")
            click(activity, R.id.vault_native_recovery_primary)
        }
        allow(activity)
        await { descendants(activity.window.decorView).none { it is AndroidRecoveryOverlay } }
        check(!activity.hasDirectDiceWords())
        walkthroughSensitive = false
        walkthroughAwaitHome(activity)
        check(Files.exists(activity.testRoot.resolve("vault/vault.bin")))
        check(activity.walkthroughGeneratedCreates() == 1)
    }

    private fun walkthroughRounds(activity: E2EMainActivity) {
        val readsBeforeSign = E2EVaultKeys.protectedReads.get()
        walkthroughPhase = "round_zero_present_response"
        presentSigningRound(activity, signingRoundAsset("base-owned-transparent-two-round", 0),
            replay = false, assertReviewHasNoAuthorization = true, completeResponse = false,
            inspectResponseFrames = false)
        check(E2EVaultKeys.protectedReads.get() == readsBeforeSign + 1)
        walkthroughCheckpoint("round_zero_response_before_background")
        check(uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_HOME))
        // A lost window focus is only inactive. Wait for actual onStop before
        // returning, so this exercises background retirement rather than a
        // transient Home/foreground race that never reaches Flutter paused.
        await { activity.lifecycle.currentState == androidx.lifecycle.Lifecycle.State.CREATED &&
            !activity.hasWindowFocus() && !activity.nativeVault.isBusy &&
            !activity.signingRoundRuntimeDiagnostic().getBoolean("ownerPresent") }
        walkthroughCheckpoint("round_background_stopped")
        targetContext.startActivity(Intent(targetContext, E2EMainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
            .putExtra("vaultWalkthroughR3", true))
        await { activity.lifecycle.currentState == androidx.lifecycle.Lifecycle.State.RESUMED &&
            activity.hasWindowFocus() }
        walkthroughCheckpoint("round_background_return")
        walkthroughAwaitHome(activity, normalUnlock = true)
        awaitFlutter("The remaining requests were cancelled when Vizor Vault left the screen. Check your wallet app before continuing.")
        val readsBeforeRejectedContinuation = E2EVaultKeys.protectedReads.get()
        val finishBeforeRejectedContinuation = activity.appFaultCounters.finishCalls.get()
        val childFrames = signingRoundAsset("base-owned-transparent-two-round", 1).frames
        activity.twoAppRequestFrames = childFrames
        walkthroughCheckpoint("round_child_before_scan")
        try {
            clickFlutter(FlutterControlId.ACTION_SCAN_REQUEST)
            awaitFlutter("Request unavailable")
            check(E2EVaultKeys.protectedReads.get() == readsBeforeRejectedContinuation)
            check(activity.appFaultCounters.finishCalls.get() == finishBeforeRejectedContinuation)
            walkthroughCheckpoint("closed_round_continuation_rejected")
        } finally {
            java.io.File(walkthroughDirectory, "child-observation.json").writeText(JSONObject()
                .put("configuredFrames", childFrames.size)
                .put("protectedReadsBefore", readsBeforeRejectedContinuation)
                .put("protectedReadsAfter", E2EVaultKeys.protectedReads.get())
                .put("finishCallsBefore", finishBeforeRejectedContinuation)
                .put("finishCallsAfter", activity.appFaultCounters.finishCalls.get())
                .put("protectedReadDelta", E2EVaultKeys.protectedReads.get() - readsBeforeRejectedContinuation)
                .put("finishCallDelta", activity.appFaultCounters.finishCalls.get() - finishBeforeRejectedContinuation)
                .toString(2))
        }
    }

    private fun walkthroughResponse(activity: E2EMainActivity) {
        presentSigningRound(activity, signingRoundAsset("base-ordinary-ironwood", 0),
            replay = false, assertReviewHasNoAuthorization = true, completeResponse = false,
            inspectResponseFrames = false)
        walkthroughCheckpoint("response_before_android_back")
        check(uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_BACK))
        awaitFlutterScreen(FlutterScreenId.RESPONSE)
        check(activity.signingRoundRuntimeDiagnostic().getBoolean("responsePresent"))
        clickFlutter(FlutterControlId.RESPONSE_DONE)
        walkthroughAwaitHome(activity)
        walkthroughCheckpoint("response_done_home")
        check(flutterNode(WalkthroughControl.CONNECTION_SETTINGS, action = true) != null ||
            flutterNode("Connect Vizor Vault in your wallet app. If this account is already connected, scan a request right away.") != null)
        check(flutterNode("The response is hidden. Check your wallet app before signing again.") == null)
        walkthroughSavePublicScreen("done-home-public.png")
    }

    private fun walkthroughPermission(activity: E2EMainActivity) {
        check(targetContext.checkSelfPermission(android.Manifest.permission.CAMERA) != android.content.pm.PackageManager.PERMISSION_GRANTED)
        clickFlutter(FlutterControlId.ACTION_SCAN_REQUEST)
        val denied = denyRealCameraPermission()
        java.io.File(walkthroughDirectory, "camera-permission-denied.json").writeText(denied.toString(2))
        awaitFlutter("Camera permission is required. Allow it in settings and retry.")
        walkthroughCheckpoint("permission_denied")
        clickFlutter(WalkthroughControl.OPEN_SETTINGS)
        walkthroughSystemTap("Permissions")
        walkthroughSystemTap("Camera")
        walkthroughSystemTap("Allow only while using the app")
        repeat(3) { check(uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_BACK)); Thread.sleep(250) }
        await { activity.hasWindowFocus() }
        await { targetContext.checkSelfPermission(android.Manifest.permission.CAMERA) == android.content.pm.PackageManager.PERMISSION_GRANTED }
        await { activity.productionCameraFactorySelected.get() && activity.productionCameraViewCount.get() > 0 }
        await {
            val observation = activity.cameraRuntimeObservation()
            observation != null && !observation.closed &&
                observation.runtime.getBoolean("admissionActive") &&
                observation.runtime.getBoolean("previewBound") &&
                observation.runtime.getBoolean("analysisBound") &&
                observation.runtime.getString("cameraState") == "OPEN" &&
                observation.runtime.getString("streamState") == "STREAMING"
        }
        val runtime = mainValue { checkNotNull(activity.cameraRuntimeObservation()).runtime }
        java.io.File(walkthroughDirectory, "camera-runtime.json").writeText(runtime.toString(2))
        walkthroughCheckpoint("permission_settings_return_camera_streaming")
        walkthroughPhase = "permission_public_capture"
        walkthroughSavePublicScreen("permission-return-public.png")
    }

    private fun walkthroughSystemTap(label: String) {
        repeat(200) {
            val root = uiAutomation.rootInActiveWindow
            if (root != null && root.packageName?.toString() in setOf(
                    "com.android.settings", "com.google.android.permissioncontroller", "com.android.permissioncontroller")) {
                val nodes = root.findAccessibilityNodeInfosByText(label).filter { it.text?.toString() == label }
                if (nodes.size == 1) {
                    var node: AccessibilityNodeInfo? = nodes.single()
                    while (node != null && !node.isClickable) node = node.parent
                    if (node != null) { check(node.performAction(AccessibilityNodeInfo.ACTION_CLICK)); return }
                }
            }
            Thread.sleep(50)
        }
        error("Expected system Settings control not reached")
    }

    private fun walkthroughSavePublicScreen(name: String) {
        check(walkthroughPublicFixture && !walkthroughSensitive)
        val entry = JSONObject().put("name", name)
        if (mainValue { checkNotNull(currentActivity).window.attributes.flags and
                android.view.WindowManager.LayoutParams.FLAG_SECURE != 0 }) {
            walkthroughCaptures.put(entry.put("status", "not-captured").put("reason", "secure_window"))
            return
        }
        val captured = runCatching {
            val bitmap = checkNotNull(uiAutomation.takeScreenshot())
            try { java.io.FileOutputStream(java.io.File(walkthroughDirectory, name)).use {
                check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it))
            } } finally { bitmap.recycle() }
        }.isSuccess
        walkthroughCaptures.put(if (captured) entry.put("status", "captured")
            else entry.put("status", "not-captured").put("reason", "capture_unavailable"))
    }

    private fun walkthroughKillRequest(activity: E2EMainActivity, scenario: String) {
        val fixture = signingRoundAsset("base-ordinary-ironwood", 0)
        if (scenario == "kill-response") presentSigningRound(activity, fixture, replay = false,
            assertReviewHasNoAuthorization = true, completeResponse = false, inspectResponseFrames = false)
        else {
            activity.twoAppRequestFrames = fixture.frames
            clickFlutter(FlutterControlId.ACTION_SCAN_REQUEST)
            awaitFlutterScreenText(FlutterScreenId.REVIEW, "Review payment")
        }
        walkthroughKillCheckpoint(activity, if (scenario == "kill-response") "response" else "review")
    }

    private fun walkthroughKillCheckpoint(activity: E2EMainActivity, phase: String) {
        val pending = JSONObject().put("phase", phase).put("processId", android.os.Process.myPid())
            .put("publicFixture", walkthroughPublicFixture)
            .put("storePresent", Files.exists(activity.testRoot.resolve("vault/vault.bin")))
        java.io.File(targetContext.filesDir, "walkthrough-r3/pending-kill.json").writeText(pending.toString())
        walkthroughCheckpoint("host_kill_$phase", waitForHost = true)
        error("Expected external process kill; a resume acknowledgement cannot pass this scenario")
    }

    private fun walkthroughColdObserve(activity: E2EMainActivity) {
        val pending = JSONObject(java.io.File(targetContext.filesDir, "walkthrough-r3/pending-kill.json").readText())
        check(pending.getString("phase") in setOf("words", "review", "response"))
        check(pending.getInt("processId") != android.os.Process.myPid())
        walkthroughPublicFixture = pending.getBoolean("publicFixture")
        check(NativeBridge.signerNetwork() == 1) // Actual cold process; do not replay Testnet selection.
        walkthroughCheckpoint("cold_process_started")
        if (pending.getBoolean("storePresent")) walkthroughAwaitHome(activity, normalUnlock = true)
        else awaitFlutterScreen(FlutterScreenId.WELCOME)
        check(!activity.signingRoundRuntimeDiagnostic().getBoolean("ownerPresent"))
        check(!activity.signingRoundRuntimeDiagnostic().getBoolean("responsePresent"))
        check(activity.walkthroughGeneratedCreates() == 0 && activity.twoAppRequestFrames == null)
        walkthroughCheckpoint("cold_process_no_request_replay")
    }

    private fun runSigningRoundLifetimePath(report: Bundle) {
        check(targetContext.packageName == "com.chainapsis.seal.e2e")
        val root = targetContext.noBackupFilesDir.toPath().resolve("e2e-recovery")
        Files.deleteIfExists(root.resolve("vault/vault.bin"))
        Files.deleteIfExists(root.resolve("vault/vault.expected"))
        Files.deleteIfExists(root.resolve("key-marker"))
        val activity = startActivitySync(
            fixtureIntent().addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        ) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()

        stage = "signing-round lifetime public fixture restoration"
        verifyAppNavigation(activity)
        enterAndRestore(activity)
        allow(activity)
        awaitSharedSpendHome()
        val pairingSha256 = verifySigningRoundPairing(activity)
        E2EVaultKeys.protectedReads.set(0)
        mainNow { activity.appFaultCounters.reset(); activity.testAuth.resetEvidence() }
        val ordinary = signingRoundAsset("base-ordinary-ironwood", 0)
        val cases = org.json.JSONArray().also { signingRoundCompletedCases = it }

        fun assertNativeOwnerAbsent() {
            val current = activity.signingRoundRuntimeDiagnostic()
            check(!current.getBoolean("ownerPresent"))
            check(!current.getBoolean("stagePresent"))
            check(!current.getBoolean("reviewPresent"))
            check(!current.getBoolean("responsePresent"))
        }

        fun backgroundAndReturn() {
            check(uiAutomation.performGlobalAction(
                android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_HOME,
            ))
            await { !activity.hasWindowFocus() && !activity.nativeVault.isBusy }
            await { !activity.signingRoundRuntimeDiagnostic().getBoolean("ownerPresent") }
            targetContext.startActivity(fixtureIntent().addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT,
            ))
            await { activity.hasWindowFocus() }
            awaitSigningRoundHome(expectedOwners = 0)
            assertNativeOwnerAbsent()
        }

        stage = "signing-round review closes on actual Home background"
        activity.twoAppRequestFrames = ordinary.frames
        scrollFlutterToTop()
        clickFlutter(FlutterControlId.ACTION_SCAN_REQUEST)
        awaitFlutterScreenText(FlutterScreenId.REVIEW, "Review payment")
        check(E2EVaultKeys.protectedReads.get() == 0)
        check(activity.testAuth.snapshot().length() == 0)
        backgroundAndReturn()
        check(E2EVaultKeys.protectedReads.get() == 0)
        check(activity.testAuth.snapshot().length() == 0)

        stage = "signing-round synthetic credential signs while active"
        cases.put(presentSigningRound(
            activity,
            ordinary,
            replay = false,
            completeResponse = false,
        ))
        check(E2EVaultKeys.protectedReads.get() == 1)
        val authentication = activity.testAuth.snapshot()
        check(authentication.length() == 2)
        check(authentication.getJSONObject(0).getString("event") == "presented")
        check(authentication.getJSONObject(1).getString("event") == "resolved")
        val retained = activity.signingRoundRuntimeDiagnostic()
        check(retained.getBoolean("ownerPresent"))
        check(retained.getString("ownerPhase") == "IDLE")
        check(!retained.getBoolean("stagePresent"))
        check(!retained.getBoolean("reviewPresent"))
        check(retained.getBoolean("responsePresent"))

        stage = "signing-round visible response closes on actual Home background"
        backgroundAndReturn()
        check(E2EVaultKeys.protectedReads.get() == 1)
        check(activity.testAuth.snapshot().toString() == authentication.toString())

        report.putString(
            "signingRoundLifetimeEvidence",
            JSONObject()
                .put("schema", "seal.android-signing-round-lifetime-e2e.v1")
                .put("syntheticOnly", org.json.JSONArray(listOf(
                    "vault custody", "authentication", "decoded camera frames",
                )))
                .put("network", "testnet")
                .put("pairingSha256", pairingSha256)
                .put("reviewBackgroundOwnerAbsent", true)
                .put("reviewBackgroundProtectedReads", 0)
                .put("reviewBackgroundAuthenticationEvents", 0)
                .put("signedCases", cases)
                .put("signProtectedReads", 1)
                .put("signAuthenticationEvents", authentication)
                .put("doneRetainedResponse", true)
                .put("responseBackgroundOwnerAbsent", true)
                .put("responseBackgroundAdditionalProtectedReads", 0)
                .put("responseBackgroundAdditionalAuthenticationEvents", 0)
                .put("physicalAuthenticationClaim", false)
                .toString(),
        )
        activity.twoAppRequestFrames = null
        finish(Activity.RESULT_OK, report)
    }

    private fun runSharedSpendPath(report: Bundle) {
        check(targetContext.packageName == "com.chainapsis.seal.e2e")
        val root = targetContext.noBackupFilesDir.toPath().resolve("e2e-recovery")
        Files.deleteIfExists(root.resolve("vault/vault.bin"))
        Files.deleteIfExists(root.resolve("vault/vault.expected"))
        Files.deleteIfExists(root.resolve("key-marker"))
        var activity = startActivitySync(fixtureIntent().addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()

        stage = "shared-spend public fixture restoration"
        verifyAppNavigation(activity)
        enterAndRestore(activity)
        allow(activity)
        awaitSharedSpendHome()
        nativeProducerProfile?.let { verifyNativeProducerPairing(activity, it) }
        val corpusSourceIdentity = nativeCorpusCase?.let { verifyNativeCorpusPairing(activity, it) }
        val immediateSourceIdentity = nativeImmediateCase?.let {
            verifyNativeImmediatePairing(activity, it)
        }
        E2EVaultKeys.protectedReads.set(0)
        mainNow {
            activity.appFaultCounters.reset()
            activity.testAuth.resetEvidence()
        }
        val viewingStatusBeforeScan = NativeBridge.viewingStatus()
        check(viewingStatusBeforeScan == 0) { "Process viewing identity is not ready before request scan" }
        val noNativeFixture = nativeProducerProfile == null && nativeCorpusCase == null &&
            nativeImmediateCase == null
        var ordinaryFailureAuthentication: org.json.JSONArray? = null
        var ordinaryFailureProtectedReads: Int? = null

        if (noNativeFixture) {
            stage = "shared-spend denied post-approval authentication"
            scrollFlutterToTop()
            clickFlutter(FlutterControlId.ACTION_SCAN_REQUEST)
            awaitFlutterScreenText(FlutterScreenId.REVIEW, "Review payment")
            var diagnostic = activity.sharedSpendRuntimeDiagnostic()
            check(diagnostic.getInt("authenticationPresented") == 0)
            check(diagnostic.getInt("protectedReads") == 0)
            activateFlutterAssistive(FlutterControlId.REVIEW_APPROVE)
            await { activity.testAuth.dialog?.isShowing == true }
            mainNow { activity.testAuth.dialog!!.getButton(android.content.DialogInterface.BUTTON_NEGATIVE).performClick() }
            awaitFlutter("Signing was not approved. Scan a new request when you are ready.")
            clickFlutter(FlutterControlId.ACTION_RETRY)

            stage = "shared-spend post-approval background cancellation and late callback"
            awaitFlutterScreenText(FlutterScreenId.REVIEW, "Review payment")
            diagnostic = activity.sharedSpendRuntimeDiagnostic()
            check(diagnostic.getInt("authenticationPresented") == 1)
            check(diagnostic.getInt("protectedReads") == 1)
            activateFlutterAssistive(FlutterControlId.REVIEW_APPROVE)
            await { activity.testAuth.dialog?.isShowing == true }
            mainNow { activity.testAuth.dialog!!.getButton(android.content.DialogInterface.BUTTON_NEUTRAL).performClick() }
            check(uiAutomation.performGlobalAction(
                android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_HOME,
            ))
            Thread.sleep(2200)
            targetContext.startActivity(fixtureIntent().addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT,
            ))
            await { activity.hasWindowFocus() }
            awaitSharedSpendHome()
            Thread.sleep(1800)
            ordinaryFailureAuthentication = activity.testAuth.snapshot()
            ordinaryFailureProtectedReads = E2EVaultKeys.protectedReads.get()
            check(ordinaryFailureProtectedReads == 2)
            mainNow {
                activity.appFaultCounters.reset()
                activity.testAuth.resetEvidence()
            }
            E2EVaultKeys.protectedReads.set(0)
        }

        stage = "shared-spend schema-2 review"
        scrollFlutterToTop()
        clickFlutter(FlutterControlId.ACTION_SCAN_REQUEST)
        val reviewTitle = when {
            nativeImmediateCase != null -> "Review migration"
            else -> "Review payment"
        }
        awaitFlutterScreenText(FlutterScreenId.REVIEW, reviewTitle)
        val reviewLabels = when {
            nativeProducerProfile != null ->
                listOf("Tx fee", "Signing with", "Account 0 · Zcash testnet")
            nativeCorpusCase != null || nativeImmediateCase != null -> emptyList()
            else -> listOf(
                "From Account 0, spending from 0.01 ZEC, input pool Ironwood",
                "To recipient, 0.002 ZEC",
                fullAddressLabel("utest1synx0adsrnsph3m9rtxkv5tqlllcncaddn7nkutp0u360r0m0t8w5ehzgqhe4z3ys67aqnzkxrx0hsg7zggy3z2w73qvuy05rukd64gj"),
                "Network fee, 0.0001 ZEC",
                "Signing with", "Account 0 · Zcash testnet",
                "Total leaving Account 0", "0.0021 ZEC",
            )
        }
        scrollFlutterToTop()
        for (label in reviewLabels) revealFlutter(label)
        if (noNativeFixture) {
            revealFlutter("Transaction details")
            clickFlutter(FlutterControlId.REVIEW_TRANSACTION_DETAILS)
            revealFlutter("Back to you, 0.0079 ZEC")
            revealFlutter("Change pool, Ironwood")
            revealFlutter(fullAddressLabel("utest1ha8pvk7kvp75ucl8skheqsvka4wjzdhx9dz2qtmg4qu66lsh77eugyqp5pxqvv6z0ed77qfel0jld456znzktzz2lsqrk2thwya3rkg3"))
            clickFlutter(FlutterControlId.ACTION_CLOSE)
        }
        val reviewPacket = activity.sharedSpendReviewPacket ?: error("Missing native shared-spend review")
        check(reviewPacket.size > SharedSpendBinding.BYTES)
        val corpusVisibility = nativeCorpusCase?.let { case ->
            verifyNativeCorpusReviewVisibility(
                "native-producer-roundtrip", case, case.substringBefore('-'), reviewPacket,
            )
        }
        val immediateVisibility = nativeImmediateCase?.let { case ->
            verifyNativeCorpusReviewVisibility(
                "native-immediate-producer", case, nativeImmediateNetwork(case), reviewPacket,
                immediateMigration = true,
            )
        }
        val beforeSlide = activity.sharedSpendRuntimeDiagnostic()
        if (noNativeFixture) {
            check(beforeSlide.getInt("authenticationPresented") == 0)
            check(beforeSlide.getInt("authenticationResolved") == 0)
            check(beforeSlide.getInt("protectedReads") == 0)
            check(activity.appFaultCounters.reviewNativeCalls.get() == 1)
            check(activity.appFaultCounters.reviewProtectedReads.get() == 0)
        }

        stage = "shared-spend assistive approval and fresh signing authentication"
        activateFlutterAssistive(FlutterControlId.REVIEW_APPROVE)
        allow(activity)
        awaitFlutterScreenText(FlutterScreenId.RESPONSE, "Show to your wallet app")
        val afterSign = activity.sharedSpendRuntimeDiagnostic()
        if (noNativeFixture) {
            check(afterSign.getInt("authenticationPresented") == 1)
            check(afterSign.getInt("authenticationResolved") == 1)
            check(afterSign.getInt("protectedReads") == 1)
            check(activity.appFaultCounters.reviewProtectedReads.get() == 0)
            check(activity.appFaultCounters.signProtectedReads.get() == 1)
            check(activity.appFaultCounters.finishCalls.get() == 1)
        }
        if (nativeImmediateCase != null) {
            val targetAmount = nativeImmediateTargetAmount(reviewPacket)
            revealFlutter("Amount")
            revealFlutter("${formatZat(targetAmount)} ZEC")
            revealFlutter("To")
            revealFlutter("This account")
            revealFlutter("Details")
        }
        val response = activity.sharedSpendResponse ?: error("Missing native shared-spend response")
        check(response.size in 1..(if (nativeImmediateCase == null) 1536 else 64 * 1024))
        var matrices: JSONObject? = null
        mainNow { matrices = activity.sharedSpendFrameSnapshot() }
        val responseMatrices = matrices ?: error("Missing shared-spend response matrices")
        clickFlutter(FlutterControlId.RESPONSE_DONE)
        awaitSharedSpendHome()
        val closedRuntime = activity.sharedSpendRuntimeDiagnostic()
        check(closedRuntime.getInt("ownerCount") == 0)
        check(!closedRuntime.getBoolean("cleanupFault"))

        val evidence = JSONObject()
            .put("schema", if (noNativeFixture) {
                "seal.android-shared-spend-e2e.v2"
            } else if (nativeProducerProfile != null) {
                "seal.android-native-producer-spend-e2e.v1"
            } else if (nativeCorpusCase != null) {
                "seal.android-native-corpus-spend-e2e.v1"
            } else "seal.android-native-immediate-spend-e2e.v1")
            .put("syntheticOnly", if (noNativeFixture) true else org.json.JSONArray(
                listOf("vault custody", "authentication", "decoded camera frames"),
            ))
            .put("captures", activity.requestCaptures.snapshot())
            .put("cameraStops", activity.sharedSpendStops.snapshot())
            .put("authenticationEvents", activity.testAuth.snapshot())
            .put("protectedReads", E2EVaultKeys.protectedReads.get())
            .put("reviewPacketHex", hex(reviewPacket))
            .put("responseHex", hex(response))
            .put("responseMatrices", responseMatrices)
            .put("assistiveApproval", true)
        if (nativeProducerProfile != null) {
            evidence
                .put("profile", nativeProducerProfile)
                .put("responseHiddenOwnerCount", closedRuntime.getInt("ownerCount"))
                .put("proofAndFinalTransaction", "pending-proven-pczt-and-final-transaction")
        }
        if (nativeCorpusCase != null) {
            evidence
                .put("case", nativeCorpusCase)
                .put("network", nativeCorpusCase!!.substringBefore('-'))
                .put("source", checkNotNull(corpusSourceIdentity))
                .put("reviewVisibility", checkNotNull(corpusVisibility))
                .put("responseHiddenOwnerCount", closedRuntime.getInt("ownerCount"))
                .put("returnedHome", true)
                .put("oneUseOwnerRetired", true)
                .put("responsePixelEvidence", "native-matrix-snapshot-no-screenshot-decode")
                .put("proofAndFinalTransaction", "not-verified-by-app-lane")
        }
        if (nativeImmediateCase != null) {
            evidence
                .put("syntheticOnly", org.json.JSONArray(listOf(
                    "vault custody", "authentication", "decoded camera frames",
                    "camera permission pre-grant",
                )))
                .put("case", nativeImmediateCase)
                .put("network", nativeImmediateNetwork(nativeImmediateCase!!))
                .put("source", checkNotNull(immediateSourceIdentity))
                .put("reviewVisibility", checkNotNull(immediateVisibility))
                .put("responseHiddenOwnerCount", closedRuntime.getInt("ownerCount"))
                .put("returnedHome", true)
                .put("oneUseOwnerRetired", true)
                .put("responsePixelEvidence", "native-matrix-snapshot-no-screenshot-decode")
                .put("proofAndFinalTransaction", "not-verified-by-app-lane")
                .put("allNoteSelectionAuthenticated", false)
        }
        if (noNativeFixture) {
            evidence
                .put("viewingStatusBeforeScan", viewingStatusBeforeScan)
                .put("beforeSlide", JSONObject()
                    .put("authenticationPresented", beforeSlide.getInt("authenticationPresented"))
                    .put("authenticationResolved", beforeSlide.getInt("authenticationResolved"))
                    .put("protectedReads", beforeSlide.getInt("protectedReads"))
                    .put("reviewNativeCalls", activity.appFaultCounters.reviewNativeCalls.get())
                    .put("reviewPacketPresent", true))
                .put("afterSign", JSONObject()
                    .put("authenticationPresented", afterSign.getInt("authenticationPresented"))
                    .put("authenticationResolved", afterSign.getInt("authenticationResolved"))
                    .put("protectedReads", afterSign.getInt("protectedReads"))
                    .put("reviewProtectedReads", activity.appFaultCounters.reviewProtectedReads.get())
                    .put("signProtectedReads", activity.appFaultCounters.signProtectedReads.get())
                    .put("finishCalls", activity.appFaultCounters.finishCalls.get())
                    .put("responsePresent", afterSign.getBoolean("responsePresent")))
                .put("failureAuthenticationEvents", checkNotNull(ordinaryFailureAuthentication))
                .put("failureProtectedReads", checkNotNull(ordinaryFailureProtectedReads))
        }
        reviewPacket.fill(0); activity.sharedSpendReviewPacket = null
        response.fill(0); activity.sharedSpendResponse = null
        report.putString("sharedSpendEvidence", evidence.toString())
        finish(Activity.RESULT_OK, report)
    }

    private fun runColdEntryPath(report: Bundle) {
        check(targetContext.packageName == "com.chainapsis.seal.e2e")
        val root = targetContext.noBackupFilesDir.toPath().resolve("e2e-recovery")
        check(Files.exists(root.resolve("vault/vault.bin"))) {
            "Cold-entry lane requires custody persisted by an earlier process"
        }
        val checkpointPath = root.resolve("restore-entry-checkpoint.json")
        check(Files.isRegularFile(checkpointPath, java.nio.file.LinkOption.NOFOLLOW_LINKS)) {
            "Cold-entry lane requires the exact restore-entry checkpoint"
        }
        val checkpoint = JSONObject(Files.readAllBytes(checkpointPath).toString(Charsets.UTF_8))
        check(checkpoint.getString("schema") == "seal.android-restore-entry-checkpoint.v1")
        val expectedRecordSha256 = checkpoint.getString("recordSha256")
        val expectedAccountSha256 = checkpoint.getString("accountSha256")
        val originalProcessId = checkpoint.getInt("processId")
        check(originalProcessId != android.os.Process.myPid()) {
            "Cold reopen must run in a different app process"
        }
        check(sha256(Files.readAllBytes(root.resolve("vault/vault.expected"))) == checkpoint.getString("expectationSha256"))
        check(sha256(Files.readAllBytes(root.resolve("key-marker"))) == checkpoint.getString("keyMarkerSha256"))
        val recordBefore = sha256(Files.readAllBytes(root.resolve("vault/vault.bin")))
        check(recordBefore == expectedRecordSha256)
        E2EVaultKeys.protectedReads.set(0)
        var activity = startActivitySync(
            fixtureIntent().addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        ) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()

        stage = "cold entry protected bootstrap"
        await { activity.testAuth.dialog?.isShowing == true }
        check(E2EVaultKeys.protectedReads.get() == 1)
        check(NativeBridge.viewingStatus() != 0)
        allow(activity)
        awaitSharedSpendHome()
        check(E2EVaultKeys.protectedReads.get() == 1)
        check(NativeBridge.viewingStatus() == 0)
        val coldAuthentication = activity.testAuth.snapshot()
        check(coldAuthentication.length() == 2)

        stage = "background resume keeps process viewing context"
        check(uiAutomation.performGlobalAction(
            android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_HOME,
        ))
        Thread.sleep(750)
        targetContext.startActivity(fixtureIntent().addFlags(
            Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT,
        ))
        await { activity.hasWindowFocus() }
        awaitSharedSpendHome()
        Thread.sleep(750)
        check(E2EVaultKeys.protectedReads.get() == 1)
        check(NativeBridge.viewingStatus() == 0)
        check(activity.testAuth.snapshot().toString() == coldAuthentication.toString())
        val resumeAuthentication = activity.testAuth.snapshot()
        val resumeProtectedReads = E2EVaultKeys.protectedReads.get()

        stage = "cold entry exact restored account reveal"
        val coldAccountSha256 = revealAccountExportHash(activity)
        check(coldAccountSha256 == expectedAccountSha256)
        val recordAfter = sha256(Files.readAllBytes(root.resolve("vault/vault.bin")))
        check(recordAfter == expectedRecordSha256)

        report.putString("coldEntryEvidence", JSONObject()
            .put("schema", "seal.android-cold-entry-viewing.v1")
            .put("syntheticOnly", true)
            .put("persistedCustody", true)
            .put("originalProcessId", originalProcessId)
            .put("processId", android.os.Process.myPid())
            .put("protectedReadsAtPrompt", 1)
            .put("coldProtectedReads", 1)
            .put("coldAuthenticationEvents", coldAuthentication)
            .put("viewingStatusAfterColdBootstrap", NativeBridge.viewingStatus())
            .put("resumeProtectedReads", resumeProtectedReads)
            .put("resumeAuthenticationEvents", resumeAuthentication)
            .put("accountRevealProtectedReads", E2EVaultKeys.protectedReads.get() - resumeProtectedReads)
            .put("recordSha256", recordAfter)
            .put("accountSha256", coldAccountSha256)
            .put("sameRestoredRecord", true)
            .put("sameRestoredAccount", true)
            .put("createOrReseedFallback", false)
            .put("returnedHome", true)
            .toString())
        finish(Activity.RESULT_OK, report)
    }

    private fun runRestoreEntryPath(report: Bundle) {
        check(targetContext.packageName == "com.chainapsis.seal.e2e")
        val root = targetContext.noBackupFilesDir.toPath().resolve("e2e-recovery")
        Files.createDirectories(root.resolve("vault"))
        listOf("vault/vault.bin", "vault/vault.expected", "key-marker", "restore-entry-checkpoint.json")
            .forEach { Files.deleteIfExists(root.resolve(it)) }

        val activity = startActivitySync(
            fixtureIntent().addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        ) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()

        stage = "cancel clears actual system recovery input"
        awaitFlutter("Restore wallet")
        clickFlutter(FlutterControlId.SETUP_RESTORE)
        await { descendants(activity.window.decorView).any { it is AndroidRecoveryOverlay } }
        lateinit var cancelledInput: EditText
        mainNow {
            cancelledInput = recoveryWordInput(activity.window.decorView)
            cancelledInput.setText("aban")
            check(cancelledInput.text.toString() == "aban")
        }
        click(activity, R.id.vault_native_recovery_close)
        await { descendants(activity.window.decorView).none { it is AndroidRecoveryOverlay } }
        mainNow { check(cancelledInput.text.isEmpty()) }
        awaitFlutter("Restore wallet")

        stage = "background clears accepted and partially typed recovery input"
        clickFlutter(FlutterControlId.SETUP_RESTORE)
        await { descendants(activity.window.decorView).any { it is AndroidRecoveryOverlay } }
        enterWord(activity, "abandon")
        lateinit var backgroundInput: EditText
        mainNow {
            backgroundInput = recoveryWordInput(activity.window.decorView)
            backgroundInput.setText("ar")
        }
        check(uiAutomation.performGlobalAction(
            android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_HOME,
        ))
        await { descendants(activity.window.decorView).none { it is AndroidRecoveryOverlay } }
        mainNow { check(backgroundInput.text.isEmpty()) }
        targetContext.startActivity(fixtureIntent().addFlags(
            Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT,
        ))
        await { activity.hasWindowFocus() }
        awaitFlutter("Restore wallet")
        check(!Files.exists(root.resolve("vault/vault.bin")))
        check(!Files.exists(root.resolve("vault/vault.expected")))

        stage = "actual welcome restore entry"
        clickFlutter(FlutterControlId.SETUP_RESTORE)
        await { descendants(activity.window.decorView).any { it is AndroidRecoveryOverlay } }

        stage = "system keyboard restore words and protected completion"
        verifyAtomicRestoreWordInput(activity, report)
        enterAndRestore(activity, acceptedWords = 1, report = report)
        allow(activity)
        awaitSharedSpendHome(expectedHeading = "Connect your wallet app")
        mainNow {
            check(activity.lastInventoryState == VaultInventoryState.LOCKED)
            check(!activity.nativeVault.isBusy && !activity.nativeVault.hasCleanupFault)
        }

        val recordPath = root.resolve("vault/vault.bin")
        check(Files.isRegularFile(recordPath, java.nio.file.LinkOption.NOFOLLOW_LINKS))
        val recordBeforeReveal = sha256(Files.readAllBytes(recordPath))
        stage = "restored account reveal"
        val accountSha256 = revealAccountExportHash(activity)
        val recordAfterReveal = sha256(Files.readAllBytes(recordPath))
        check(recordAfterReveal == recordBeforeReveal)

        val checkpoint = JSONObject()
            .put("schema", "seal.android-restore-entry-checkpoint.v1")
            .put("processId", android.os.Process.myPid())
            .put("expectationSha256", sha256(Files.readAllBytes(root.resolve("vault/vault.expected"))))
            .put("keyMarkerSha256", sha256(Files.readAllBytes(root.resolve("key-marker"))))
            .put("recordSha256", recordAfterReveal)
            .put("accountSha256", accountSha256)
        val checkpointPath = root.resolve("restore-entry-checkpoint.json")
        Files.write(
            checkpointPath,
            checkpoint.toString().encodeToByteArray(),
            java.nio.file.StandardOpenOption.CREATE_NEW,
            java.nio.file.StandardOpenOption.WRITE,
        )
        android.system.Os.chmod(checkpointPath.toString(), 0x180)

        report.putString("restoreEntryEvidence", JSONObject()
            .put("schema", "seal.android-restore-entry.v1")
            .put("syntheticOnly", true)
            .put("processId", android.os.Process.myPid())
            .put("actualWelcomeRestore", true)
            .put("cancelClearedText", true)
            .put("backgroundClearedText", true)
            .put("cancelledInputNeverPersisted", true)
            .put("systemWordInput", true)
            .put("backupChallenge", false)
            .put("completeRestore", true)
            .put("recordSha256", recordAfterReveal)
            .put("accountSha256", accountSha256)
            .put("recordUnchangedByAccountReveal", true)
            .put("readyHome", true)
            .put("earlyReturnBeforeSigning", true)
            .toString())
        finish(Activity.RESULT_OK, report)
    }

    private fun revealAccountExportHash(activity: E2EMainActivity): String {
        activity.pairingContextExport?.fill(0)
        activity.pairingContextExport = null
        clickFlutter(FlutterControlId.HOME_CONNECT_WALLET)
        awaitFlutter("Share viewing access")
        activateFlutterAssistive(FlutterControlId.ACCOUNT_EXPORT_APPROVE)
        check(activity.testAuth.dialog?.isShowing != true)
        awaitFlutterScreenText(FlutterScreenId.ACCOUNT_QR, "To your wallet app")
        val account = checkNotNull(activity.pairingContextExport)
        check(account.isNotEmpty())
        val digest = sha256(account)
        clickFlutter(FlutterControlId.ACCOUNT_EXPORT_HIDE)
        awaitSharedSpendHome(expectedHeading = "Ready to sign")
        account.fill(0)
        activity.pairingContextExport = null
        return digest
    }

    private fun requireCanonicalVotingAuthorization(activity: E2EMainActivity, approved: Boolean) {
        val auth = activity.testAuth.snapshot()
        CanonicalPairedVotingFacts.requireAuthorization(
            E2EVaultKeys.protectedReads.get(),
            List(auth.length()) { auth.getJSONObject(it).getString("event") },
            approved,
        )
    }

    private fun verifyCanonicalVotingReview(
        activity: E2EMainActivity,
        network: String,
    ): CanonicalPairedVotingFacts {
        val facts = mainNowResult {
            CanonicalPairedVotingFacts.fromNative(
                canonicalPairedProfile, activity.signingRoundReviewSnapshot(), network,
            )
        }
        revealFlutter("Account 0")
        revealFlutter("Zcash $network")
        revealFlutter("Delegate ${formatZat(facts.delegatedAmountZat)} ZEC")
        revealFlutter("No funds are sent")
        revealFlutter("Round\n${facts.roundName}")
        revealFlutter("Delegation recipient, ${fullAddressLabel(facts.hotkeyAddress).removePrefix("Full address, ")}")
        clickFlutter(FlutterControlId.REVIEW_DELEGATION_DETAILS)
        revealFlutter("Amount before rounding\n${formatZat(facts.rawAmountZat)} ZEC")
        revealFlutter("Snapshot height\n${facts.snapshotHeight}")
        if (facts.memberDelegatedAmountsZat.size > 1) {
            facts.memberDelegatedAmountsZat.forEachIndexed { index, amount ->
                revealFlutter("Part ${index + 1} of ${facts.memberDelegatedAmountsZat.size}\n${formatZat(amount)} ZEC")
            }
        }
        clickFlutter(FlutterControlId.ACTION_CLOSE)
        return facts
    }

    private fun runCanonicalPaired(
        namespace: String,
        source: CanonicalPairedSource,
        report: Bundle,
    ) {
        check(targetContext.packageName == "com.chainapsis.seal.e2e")
        check(VaultNetwork.selected().label == "mainnet") { "A cold process must start Mainnet" }
        val contract = CanonicalPairedSigningContract.open(
            targetContext.filesDir.toPath(),
            namespace,
            source,
            canonicalPairedProfile,
            canonicalLinkedCase,
        )
        contract.reset()
        val root = targetContext.noBackupFilesDir.toPath().resolve("e2e-recovery")
        Files.deleteIfExists(root.resolve("vault/vault.bin"))
        Files.deleteIfExists(root.resolve("vault/vault.expected"))
        Files.deleteIfExists(root.resolve("key-marker"))
        val activity = startActivitySync(
            fixtureIntent().addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        ) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()

        stage = "canonical paired fixture restoration"
        verifyAppNavigation(activity)
        enterAndRestore(activity)
        allow(activity)
        awaitSharedSpendHome(expectedHeading = "Connect your wallet app")
        CanonicalPairedSigningContract.validateSelectedNetwork(
            source,
            VaultNetwork.selected().label,
        )

        stage = "canonical paired authenticated account display"
        scrollFlutterToTop()
        clickFlutter(FlutterControlId.HOME_CONNECT_WALLET)
        awaitFlutter("Share viewing access")
        activateFlutterAssistive(FlutterControlId.ACCOUNT_EXPORT_APPROVE)
        check(activity.testAuth.dialog?.isShowing != true)
        awaitFlutterScreenText(FlutterScreenId.ACCOUNT_QR, "To your wallet app")
        val pairing = activity.pairingContextExport?.copyOf()
            ?: error("Missing canonical paired account context")
        val pairingBytes = pairing.size
        val pairingSha256 = CanonicalPairedSigningContract.sha256(pairing)
        val pairingReady = try {
            contract.publishPairing(pairing)
        } finally {
            pairing.fill(0)
        }
        mainNow { activity.window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
        try {
            awaitTwoAppFile(120_000, contract::pairingConsumedExists)
            contract.readPairingConsumed(pairingReady, pairingSha256, pairingBytes)
        } finally {
            mainNow { activity.window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
            activity.pairingContextExport?.fill(0)
            activity.pairingContextExport = null
        }
        clickFlutter(FlutterControlId.ACCOUNT_EXPORT_HIDE)
        awaitSharedSpendHome()
        E2EVaultKeys.protectedReads.set(0)
        mainNow {
            activity.appFaultCounters.reset()
            activity.testAuth.resetEvidence()
        }

        val linked = canonicalLinkedCase
        if (linked == null) {
            val evidence = runCanonicalPairedExchange(activity, contract, namespace, source, report,
                pairingReady, pairingSha256)
            report.putString("canonicalPairedEvidence", evidence.toString())
        } else {
            val phases = CanonicalPairedSigningContract.linkedPhases(linked)
            val evidence = JSONArray()
            for ((index, phase) in phases.withIndex()) {
                awaitTwoAppFile(120_000) { contract.linkedPhaseOpenExists(index) }
                val phaseContract = contract.openLinkedPhase(index, pairingSha256)
                E2EVaultKeys.protectedReads.set(0)
                mainNow { activity.testAuth.resetEvidence() }
                val actual = runCanonicalPairedExchange(activity, phaseContract, namespace, source, report,
                    pairingReady, pairingSha256)
                contract.finishLinkedPhase(phaseContract)
                evidence.put(JSONObject().put("phase", phase).put("evidence", actual))
            }
            val completeSha256 = contract.publishLinkedComplete()
            report.putString("canonicalPairedLinkedEvidence", JSONObject()
                .put("schema", "seal.android-canonical-linked-tex-evidence.v1").put("syntheticOnly", true)
                .put("namespace", namespace).put("runId", evidence.getJSONObject(0).getJSONObject("evidence").getString("runId"))
                .put("network", source.network).put("vaultCommit", source.vaultCommit).put("vaultTree", source.vaultTree)
                .put("companionCommit", source.companionCommit).put("companionTree", source.companionTree)
                .put("case", linked).put("signedPhases", JSONArray(phases)).put("phases", evidence)
                .put("globalCompleteSha256", completeSha256).toString())
        }
        finish(Activity.RESULT_OK, report)
    }

    private fun runCanonicalPairedExchange(
        activity: E2EMainActivity,
        contract: CanonicalPairedSigningContract,
        namespace: String,
        source: CanonicalPairedSource,
        report: Bundle,
        pairingReady: Long,
        pairingSha256: String,
    ): JSONObject {
        stage = "canonical paired dynamic signing-round request"
        awaitTwoAppFile(120_000, contract::requestExists)
        val request = contract.readRequest(pairingReady, pairingSha256)
        try {
            activity.twoAppRequestFrames = request.frames
            scrollFlutterToTop()
            clickFlutter(FlutterControlId.ACTION_SCAN_REQUEST)
            val voting = canonicalPairedProfile.votingMembers != null
            val reviewHeading = when {
                voting -> "Delegate voting power"
                contract.linkedPhase == "original-send" -> "Review transactions"
                else -> "Review payment"
            }
            awaitFlutter(reviewHeading)
            val votingFacts = if (voting) verifyCanonicalVotingReview(activity, source.network) else null
            val beforeSlide = activity.signingRoundRuntimeDiagnostic()
            check(beforeSlide.getBoolean("ownerPresent") && beforeSlide.getBoolean("reviewPresent"))
            check(!beforeSlide.getBoolean("responsePresent"))
            check(E2EVaultKeys.protectedReads.get() == 0)
            check(activity.testAuth.snapshot().length() == 0)
            if (voting) requireCanonicalVotingAuthorization(activity, approved = false)

            stage = "canonical paired protected signing"
            activateFlutterAssistive(FlutterControlId.REVIEW_APPROVE)
            stage = "canonical paired approval authentication"
            allow(activity)
            stage = "canonical paired response presentation"
            awaitFlutterScreenText(FlutterScreenId.RESPONSE, "Show to your wallet app")
            stage = "canonical paired native matrix snapshot"
            val frameEvidence = signingRoundFrameSnapshot(activity)
                ?: error("Missing canonical signing-round response matrices")
            fun diagnostic(name: String, value: JSONObject): JSONObject =
                if (contract.linkedPhase != null) contract.publishLinkedDiagnostic(name, value)
                else preserveCanonicalDiagnostic(activity, namespace, name, value)
            canonicalPairedMatrixEvidence = diagnostic("response-native-matrices.json", frameEvidence)
            diagnostic(
                "response-pre-decode-diagnostic.json",
                JSONObject().put("syntheticOnly", true).put("stage", stage)
                    .put("requestSha256", request.requestSha256)
                    .put("nativeMatrix", canonicalPairedMatrixEvidence)
                    .put("runtime", canonicalPairedResponseDiagnostic(activity)),
            )
            stage = "canonical paired pure native matrix decode"
            val decodedFrames = decodeSigningRoundMatrices(frameEvidence)
            stage = "canonical paired displayed response capture"
            val pixelEvidence = captureSigningRoundResponseFrames(
                activity = activity,
                expected = decodedFrames,
                filePrefix = if (contract.linkedPhase == null) "canonical-paired-$namespace"
                    else "canonical-paired-$namespace-${contract.linkedPhase}",
                progress = JSONObject()
                    .put("lane", "canonical-paired")
                    .put("namespace", namespace)
                    .put("requestSha256", request.requestSha256),
            )
            val protectedReadDelta = E2EVaultKeys.protectedReads.get()
            val authenticationEventDelta = activity.testAuth.snapshot().length()
            check(protectedReadDelta == 1 && authenticationEventDelta == 2)
            if (voting) requireCanonicalVotingAuthorization(activity, approved = true)
            val afterSign = activity.signingRoundRuntimeDiagnostic()
            check(afterSign.getBoolean("ownerPresent") && afterSign.getBoolean("responsePresent"))
            val responseFrames = List(decodedFrames.length()) { decodedFrames.getString(it) }
            val responseFramesSha256 = CanonicalPairedSigningContract.frameCycleSha256(responseFrames)
            stage = "canonical paired response receipt"
            val responseReady = contract.publishResponse(
                request,
                decodedFrames,
                pixelEvidence,
                protectedReadDelta,
                authenticationEventDelta,
            )
            mainNow { activity.window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
            val responseSha256 = try {
                stage = "canonical paired response handoff"
                awaitTwoAppFile(120_000, contract::responseConsumedExists)
                contract.readResponseConsumed(
                    responseReady,
                    request,
                    responseFramesSha256,
                    responseFrames.size,
                )
            } finally {
                mainNow { activity.window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
            }
            val authenticationAfterSign = activity.testAuth.snapshot().toString()
            clickFlutter(FlutterControlId.RESPONSE_DONE)
            awaitSigningRoundHome()
            val retained = activity.signingRoundRuntimeDiagnostic()
            check(retained.getBoolean("ownerPresent"))
            check(retained.getString("ownerPhase") == "IDLE")
            check(!retained.getBoolean("stagePresent"))
            check(!retained.getBoolean("reviewPresent"))
            check(retained.getBoolean("responsePresent"))
            check(E2EVaultKeys.protectedReads.get() == protectedReadDelta)
            check(activity.testAuth.snapshot().toString() == authenticationAfterSign)
            if (contract.linkedPhase != null) {
                contract.publishLinkedPhaseComplete(request, responseSha256,
                    retained.getString("ownerPhase"), retained.getBoolean("responsePresent"))
            } else {
                contract.publishComplete(request, responseSha256)
            }
            if (votingFacts != null) {
                requireCanonicalVotingAuthorization(activity, approved = true)
                check(activity.appFaultCounters.finishCalls.get() == 1)
                report.putString("canonicalPairedVotingEvidence", JSONObject()
                    .put("profile", canonicalPairedProfile.argument)
                    .put("roundId", votingFacts.roundId)
                    .put("roundName", votingFacts.roundName)
                    .put("snapshotHeight", votingFacts.snapshotHeight)
                    .put("hotkeyAddress", votingFacts.hotkeyAddress)
                    .put("delegatedAmountZat", votingFacts.delegatedAmountZat)
                    .put("rawAmountZat", votingFacts.rawAmountZat)
                    .put("memberRequestDigests", JSONArray(votingFacts.memberRequestDigests))
                    .put("memberDelegatedAmountsZat", JSONArray(votingFacts.memberDelegatedAmountsZat))
                    .put("protectedReadDelta", protectedReadDelta)
                    .put("authenticationEventDelta", authenticationEventDelta)
                    .put("finishCalls", activity.appFaultCounters.finishCalls.get())
                    .toString())
            }

            val evidence = JSONObject()
                .put("schema", "seal.android-canonical-paired-evidence.v1")
                .put("namespace", namespace)
                .put("network", source.network)
                .put("source", canonicalPairedProfile.requestSource)
                .put("pairingSha256", pairingSha256)
                .put("runId", request.runId)
                .put("ownerRequestId", request.ownerRequestId)
                .put("roundIndex", request.roundIndex)
                .put("nativeExportReceiptSha256", request.nativeExportReceiptSha256)
                .put("requestSha256", request.requestSha256)
                .put("requestBytes", request.requestBytes)
                .put("requestFrameCount", request.frames.size)
                .put("canonicalCoordinatorAccepted", true)
                .put("protectedReadDelta", protectedReadDelta)
                .put("authenticationEventDelta", authenticationEventDelta)
                .put("responseFramesSha256", responseFramesSha256)
                .put("responseSha256", responseSha256)
                .put("responseMatrices", frameEvidence)
                .put("decodedResponseFrames", decodedFrames)
                .put("displayedResponseFrames", pixelEvidence)
                .put("retainedOwnerPhase", retained.getString("ownerPhase"))
                .put("retainedResponsePresent", retained.getBoolean("responsePresent"))
                .put("returnedHome", true)
            return evidence
        } finally {
            activity.twoAppRequestFrames = null
        }
    }

    private fun runCurrentPaired(
        namespace: String,
        profile: String,
        immediateNoteCount: Int?,
        report: Bundle,
    ) {
        check(targetContext.packageName == "com.chainapsis.seal.e2e")
        val contract = CurrentPairedSigningContract.open(
            targetContext.filesDir.toPath(),
            namespace,
            profile,
            immediateNoteCount,
        )
        contract.reset()
        val root = targetContext.noBackupFilesDir.toPath().resolve("e2e-recovery")
        Files.deleteIfExists(root.resolve("vault/vault.bin"))
        Files.deleteIfExists(root.resolve("vault/vault.expected"))
        Files.deleteIfExists(root.resolve("key-marker"))
        val activity = startActivitySync(
            fixtureIntent().addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        ) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()

        stage = "current paired fixture restoration"
        verifyAppNavigation(activity)
        enterAndRestore(activity)
        allow(activity)
        awaitSharedSpendHome(expectedHeading = "Connect your wallet app")
        E2EVaultKeys.protectedReads.set(0)
        mainNow { activity.testAuth.resetEvidence() }

        stage = "current paired authenticated account display"
        scrollFlutterToTop()
        clickFlutter(FlutterControlId.HOME_CONNECT_WALLET)
        awaitFlutter("Share viewing access")
        activateFlutterAssistive(FlutterControlId.ACCOUNT_EXPORT_APPROVE)
        check(activity.testAuth.dialog?.isShowing != true)
        awaitFlutterScreenText(FlutterScreenId.ACCOUNT_QR, "To your wallet app")
        val pairing = activity.pairingContextExport?.copyOf()
            ?: error("Missing current paired account context")
        val pairingSha256 = CurrentPairedSigningContract.sha256(pairing)
        val pairingReady = try {
            contract.publishPairing(pairing)
        } finally {
            pairing.fill(0)
        }
        mainNow { activity.window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
        try {
            awaitTwoAppFile(120_000, contract::pairingConsumedExists)
            contract.readPairingConsumed(pairingReady, pairingSha256)
        } finally {
            mainNow { activity.window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
            activity.pairingContextExport?.fill(0)
            activity.pairingContextExport = null
        }
        clickFlutter(FlutterControlId.ACCOUNT_EXPORT_HIDE)
        awaitSharedSpendHome()
        E2EVaultKeys.protectedReads.set(0)
        mainNow {
            activity.appFaultCounters.reset()
            activity.testAuth.resetEvidence()
        }
        val viewingStatusBeforeScan = NativeBridge.viewingStatus()
        check(viewingStatusBeforeScan == 0) { "Process viewing identity is not ready before request scan" }

        stage = "current paired dynamic request"
        awaitTwoAppFile(120_000, contract::requestExists)
        val request = contract.readRequest(pairingReady)
        try {
            activity.twoAppRequestFrames = request.frames
            scrollFlutterToTop()
            clickFlutter(FlutterControlId.ACTION_SCAN_REQUEST)
            allow(activity)
            awaitFlutter(if (profile == "immediate") "Review migration" else "Review payment")
            val beforeSlide = activity.sharedSpendRuntimeDiagnostic()
            check(beforeSlide.getInt("authenticationPresented") == 0)
            check(beforeSlide.getInt("authenticationResolved") == 0)
            check(beforeSlide.getInt("protectedReads") == 0)
            check(activity.appFaultCounters.reviewNativeCalls.get() == 1)
            val reviewPacket = activity.sharedSpendReviewPacket
                ?: error("Missing current paired native review")
            check(reviewPacket.size == SharedSpendBinding.BYTES + request.nativeReview.size)
            val actualReview = reviewPacket.copyOfRange(SharedSpendBinding.BYTES, reviewPacket.size)
            try {
                check(actualReview.contentEquals(request.nativeReview)) {
                    "Current paired native review differs from the SDK oracle"
                }
            } finally {
                actualReview.fill(0)
            }
            try {
                verifyCurrentPairedDisclosure(
                    JSONObject(request.nativeReview.toString(Charsets.UTF_8)),
                    profile,
                    immediateNoteCount,
                    report,
                )
            } catch (error: Throwable) {
                val failedStage = stage
                try {
                    mainNow {
                        check(
                            descendants(activity.window.decorView).none {
                                it is AndroidRecoveryOverlay || it is AndroidPhraseOverlay
                            },
                        ) { "Refusing to capture a protected native overlay" }
                    }
                    sendSharedSpendFailureDiagnostic(activity, failedStage, error)
                } catch (diagnosticError: Throwable) {
                    error.addSuppressed(diagnosticError)
                }
                throw error
            }
            contract.publishReviewReady(request, CurrentPairedSigningContract.sha256(request.nativeReview))

            stage = "current paired protected signing"
            activateFlutterAssistive(FlutterControlId.REVIEW_APPROVE)
            allow(activity)
            awaitFlutterScreenText(FlutterScreenId.RESPONSE, "Show to your wallet app")
            val afterSign = activity.sharedSpendRuntimeDiagnostic()
            check(afterSign.getInt("authenticationPresented") == 1)
            check(afterSign.getInt("authenticationResolved") == 1)
            check(afterSign.getInt("protectedReads") == 1)
            check(activity.appFaultCounters.reviewProtectedReads.get() == 0)
            check(activity.appFaultCounters.signProtectedReads.get() == 1)
            check(activity.appFaultCounters.finishCalls.get() == 1)
            val response = activity.sharedSpendResponse?.copyOf()
                ?: error("Missing current paired native response")
            val responseSha256 = CurrentPairedSigningContract.sha256(response)
            val responseReady = try {
                contract.publishResponse(response, request)
            } finally {
                response.fill(0)
                activity.sharedSpendResponse?.fill(0)
                activity.sharedSpendResponse = null
            }
            mainNow { activity.window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
            try {
                awaitTwoAppFile(120_000, contract::responseConsumedExists)
                contract.readResponseConsumed(responseReady, request.requestSha256, responseSha256)
            } finally {
                mainNow { activity.window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
            }
            clickFlutter(FlutterControlId.RESPONSE_DONE)
            awaitSharedSpendHome()
            val closed = activity.sharedSpendRuntimeDiagnostic()
            check(closed.getInt("ownerCount") == 0 && !closed.getBoolean("cleanupFault"))
            val viewingEvidence = JSONObject()
                .put("schema", "seal.android-current-paired-viewing.v1")
                .put("viewingStatusBeforeScan", viewingStatusBeforeScan)
                .put("beforeSlide", JSONObject()
                    .put("authenticationPresented", beforeSlide.getInt("authenticationPresented"))
                    .put("authenticationResolved", beforeSlide.getInt("authenticationResolved"))
                    .put("protectedReads", beforeSlide.getInt("protectedReads"))
                    .put("reviewNativeCalls", activity.appFaultCounters.reviewNativeCalls.get())
                    .put("reviewPacketPresent", true))
                .put("afterSign", JSONObject()
                    .put("authenticationPresented", afterSign.getInt("authenticationPresented"))
                    .put("authenticationResolved", afterSign.getInt("authenticationResolved"))
                    .put("protectedReads", afterSign.getInt("protectedReads"))
                    .put("reviewProtectedReads", activity.appFaultCounters.reviewProtectedReads.get())
                    .put("signProtectedReads", activity.appFaultCounters.signProtectedReads.get())
                    .put("finishCalls", activity.appFaultCounters.finishCalls.get())
                    .put("responsePresent", afterSign.getBoolean("responsePresent")))
                .put("authenticationEvents", activity.testAuth.snapshot())
                .put("terminalOwnerCount", closed.getInt("ownerCount"))
                .put("terminalCleanupFault", closed.getBoolean("cleanupFault"))
            report.putString("currentPairedViewingEvidence", viewingEvidence.toString())
            contract.publishComplete(request.requestSha256, responseSha256)
            report.putString("currentPairedNamespace", namespace)
            report.putString("currentPairedProfile", profile)
            if (immediateNoteCount != null) {
                report.putInt("currentPairedImmediateNoteCount", immediateNoteCount)
            }
            report.putString("currentPairedPairingSha256", pairingSha256)
            report.putString("currentPairedRequestSha256", request.requestSha256)
            report.putString("currentPairedResponseSha256", responseSha256)
            report.putBoolean("currentPairedReturnedHome", true)
            finish(Activity.RESULT_OK, report)
        } finally {
            request.nativeReview.fill(0)
            activity.sharedSpendReviewPacket?.fill(0)
            activity.sharedSpendReviewPacket = null
            activity.sharedSpendResponse?.fill(0)
            activity.sharedSpendResponse = null
            activity.twoAppRequestFrames = null
        }
    }

    private fun verifyCurrentPairedDisclosure(
        review: JSONObject,
        profile: String,
        immediateNoteCount: Int?,
        report: Bundle,
    ) {
        CurrentPairedSigningContract.validateNativeReview(review, profile, immediateNoteCount)
        val outputs = review.getJSONArray("outputs")
        val payments = mutableListOf<JSONObject>()
        val internal = mutableListOf<JSONObject>()
        val addressEvidence = org.json.JSONArray()
        repeat(outputs.length()) { index ->
            val output = outputs.getJSONObject(index)
            when (output.getString("role")) {
                "external_payment", "owned_external_payment" -> payments.add(output)
                "owned_internal" -> internal.add(output)
                else -> error("Unknown current paired output role")
            }
        }
        if (profile == "immediate") {
            check(payments.isEmpty() && internal.size == 1)
            val output = internal.single()
            revealFlutter("Amount")
            revealFlutter("${formatZat(output.getLong("amount_zat"))} ZEC")
            revealFlutter("Fees")
            revealFlutter("${formatZat(review.getLong("fee_zat"))} ZEC")
            revealFlutter("Belongs to Account 0 · verified by this phone")
            revealFlutter(poolLabel(output.getString("pool")))
            verifyCurrentPairedOwnedAddress(
                output = output,
                internalIndex = 0,
                globalOutputIndex = 0,
                evidence = addressEvidence,
            )
            check(flutterNode("Migration complete in") == null) {
                "Immediate review must not claim migration timing"
            }
        } else {
            if (payments.size > 1) {
                revealFlutter("Amount")
                revealFlutter("${formatZat(payments.sumOf { it.getLong("amount_zat") })} ZEC")
                revealFlutter("Tx fee")
                revealFlutter("${formatZat(review.getLong("fee_zat"))} ZEC")
            }
            payments.forEachIndexed { index, payment ->
                if (payments.size > 1) revealFlutter("Recipient ${index + 1} of ${payments.size}")
                revealFlutter("${formatZat(payment.getLong("amount_zat"))} ZEC")
                revealFlutter("To")
                if (payment.getString("role") == "owned_external_payment") {
                    revealFlutter("This address belongs to Account 0")
                }
                revealFlutter(payment.getString("address"))
                revealFlutter("Output pool · ${poolLabel(payment.getString("pool"))}")
            }
            if (payments.size == 1) {
                revealFlutter("Tx fee")
                revealFlutter("${formatZat(review.getLong("fee_zat"))} ZEC")
            }
            if (internal.isEmpty()) {
                revealFlutter("No change returned")
            } else {
                internal.forEachIndexed { index, output ->
                    val label = if (internal.size == 1) "Change" else {
                        "Change ${index + 1} of ${internal.size}"
                    }
                    revealFlutter(label)
                    revealFlutter("${formatZat(output.getLong("amount_zat"))} ZEC")
                    revealFlutter("Back to Account 0 · verified by this phone")
                    revealFlutter(poolLabel(output.getString("pool")))
                    verifyCurrentPairedOwnedAddress(
                        output,
                        index,
                        payments.size + index,
                        addressEvidence,
                    )
                }
            }
        }
        report.putString("currentPairedOwnedAddressChecks", addressEvidence.toString())
        revealFlutter("Total leaving Account 0")
        revealFlutter("${formatZat(review.getLong("external_debit_zat"))} ZEC")
        revealFlutter("Signing with")
        revealFlutter("Account 0 · Zcash ${review.getString("network")}")
        revealFlutter("Expires at block")
        revealFlutter(review.getLong("expiry_height").toString())
    }

    private fun verifyCurrentPairedOwnedAddress(
        output: JSONObject,
        internalIndex: Int,
        globalOutputIndex: Int,
        evidence: org.json.JSONArray,
    ) {
        val address = output.getString("address")
        val addressRole = FlutterIndexedControlId.reviewOutputAddress(globalOutputIndex)
        check(flutterNode(addressRole) == null) {
            "Current paired owned address role must start outside the closed details sheet"
        }
        val collapsedVisibleCountBefore = visibleFlutterNodeCount(address)
        check(collapsedVisibleCountBefore == 0) {
            "Current paired owned address must start collapsed"
        }
        clickFlutter(FlutterControlId.REVIEW_TRANSACTION_DETAILS)
        for (attempt in 0 until 40) {
            if (flutterNode(addressRole) != null && visibleFlutterNodeCount(address) == 1) break
            Thread.sleep(100)
        }
        checkNotNull(flutterNode(addressRole)) {
            "Current paired owned address role did not appear in transaction details"
        }
        val expandedVisibleCount = visibleFlutterNodeCount(address)
        check(expandedVisibleCount == 1) {
            "Current paired owned address did not expand exactly once"
        }
        val (bounds, viewport) = currentPairedOwnedAddressGeometry(addressRole)
        clickFlutter(FlutterControlId.ACTION_CLOSE)
        for (attempt in 0 until 40) {
            if (flutterNode(addressRole) == null && visibleFlutterNodeCount(address) == 0) break
            Thread.sleep(100)
        }
        check(flutterNode(addressRole) == null) {
            "Current paired owned address role remained after closing transaction details"
        }
        val collapsedVisibleCountAfter = visibleFlutterNodeCount(address)
        check(collapsedVisibleCountAfter == 0) {
            "Current paired owned address did not collapse"
        }
        evidence.put(JSONObject()
            .put("index", internalIndex)
            .put("addressSha256", CurrentPairedSigningContract.sha256(address.encodeToByteArray()))
            .put("left", bounds.left)
            .put("top", bounds.top)
            .put("right", bounds.right)
            .put("bottom", bounds.bottom)
            .put("viewportLeft", viewport.left)
            .put("viewportTop", viewport.top)
            .put("viewportRight", viewport.right)
            .put("viewportBottom", viewport.bottom)
            .put("collapsedVisibleCountBefore", collapsedVisibleCountBefore)
            .put("expandedVisibleCount", expandedVisibleCount)
            .put("collapsedVisibleCountAfter", collapsedVisibleCountAfter))
    }

    private fun currentPairedOwnedAddressGeometry(
        addressRole: FlutterIndexedControlId,
    ): Pair<android.graphics.Rect, android.graphics.Rect> {
        repeat(40) {
            val addressNode = flutterNode(addressRole)
            if (addressNode != null) {
                val scroll = currentPairedReviewScroll(addressNode)
                val bounds = android.graphics.Rect().also(addressNode::getBoundsInScreen)
                val viewport = android.graphics.Rect().also(scroll::getBoundsInScreen)
                if (addressNode.isVisibleToUser && !bounds.isEmpty && viewport.contains(bounds)) {
                    return bounds to viewport
                }
                if (scroll.performAction(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD)) {
                    Thread.sleep(200)
                    return@repeat
                }
            }
            Thread.sleep(100)
        }
        error("Current paired owned address is outside the review scroll viewport")
    }

    private fun currentPairedReviewScroll(node: AccessibilityNodeInfo): AccessibilityNodeInfo {
        var ancestor: AccessibilityNodeInfo? = node
        while (ancestor != null) {
            if (ancestor.className?.toString() == "android.widget.ScrollView") return ancestor
            ancestor = ancestor.parent
        }
        error("Missing current paired review scroll viewport")
    }

    private fun visibleFlutterNodeCount(label: String): Int {
        var count = 0
        fun visit(node: AccessibilityNodeInfo) {
            val matches = node.text?.toString() == label ||
                node.contentDescription?.toString()?.lineSequence()?.any { it == label } == true
            if (matches && node.isVisibleToUser) count += 1
            repeat(node.childCount) { node.getChild(it)?.let(::visit) }
        }
        uiAutomation.rootInActiveWindow?.let(::visit)
        return count
    }

    private fun verifyNativeProducerPairing(activity: E2EMainActivity, profile: String) {
        stage = "native producer authenticated pairing identity"
        scrollFlutterToTop()
        clickFlutter(FlutterControlId.HOME_CONNECT_WALLET)
        awaitFlutter("Share viewing access")
        activateFlutterAssistive(FlutterControlId.ACCOUNT_EXPORT_APPROVE)
        check(activity.testAuth.dialog?.isShowing != true)
        awaitFlutterScreenText(FlutterScreenId.ACCOUNT_QR, "To your wallet app")
        val expected = targetContext.assets.open(
            "native-vault-producer/$profile/account-export.cbor",
        ).use { it.readBytes() }
        val descriptor = targetContext.assets.open("native-vault-producer/$profile/manifest.json").use {
            JSONObject(it.readBytes().toString(Charsets.UTF_8))
        }
        check(descriptor.getString("schema") == "vizor.native-vault-roundtrip.fixture.v1")
        check(descriptor.getString("fixture") == "testnet-$profile")
        check(descriptor.getString("network") == "testnet")
        checkUrMessageType(descriptor.getString("account_ur_type"), VaultUrMessageType.ACCOUNT)
        checkUrMessageType(descriptor.getString("request_ur_type"), VaultUrMessageType.SIGN_REQUEST)
        checkUrMessageType(descriptor.getString("response_ur_type"), VaultUrMessageType.SIGN_RESPONSE)
        val account = descriptor.getJSONObject("files").getJSONObject("account")
        check(account.keys().asSequence().toSet() == setOf("path", "bytes", "sha256"))
        check(account.getString("path") == "account-export.cbor")
        check(account.getInt("bytes") == expected.size)
        check(account.getString("sha256") == sha256(expected))
        val exported = activity.pairingContextExport
            ?: error("Missing authenticated pairing context")
        check(exported.contentEquals(expected))
        clickFlutter(FlutterControlId.ACCOUNT_EXPORT_HIDE)
        awaitSharedSpendHome()
        exported.fill(0)
        check(exported.all { it == 0.toByte() })
        activity.pairingContextExport = null
    }

    private fun verifyNativeCorpusPairing(activity: E2EMainActivity, case: String): JSONObject {
        stage = "native corpus authenticated pairing identity"
        scrollFlutterToTop()
        clickFlutter(FlutterControlId.HOME_CONNECT_WALLET)
        awaitFlutter("Share viewing access")
        activateFlutterAssistive(FlutterControlId.ACCOUNT_EXPORT_APPROVE)
        check(activity.testAuth.dialog?.isShowing != true)
        awaitFlutterScreenText(FlutterScreenId.ACCOUNT_QR, "To your wallet app")
        val expected = targetContext.assets.open(
            "native-producer-roundtrip/$case/account-export.cbor",
        ).use { it.readBytes() }
        val sourceManifestBytes = targetContext.assets.open(
            "native-producer-roundtrip/$case/source-manifest.json",
        ).use { it.readBytes() }
        val sourceManifest = JSONObject(sourceManifestBytes.toString(Charsets.UTF_8))
        val request = targetContext.assets.open(
            "native-producer-roundtrip/$case/request.cbor",
        ).use { it.readBytes() }
        val generatedManifest = targetContext.assets.open(
            "native-producer-roundtrip/$case/manifest.json",
        ).use { JSONObject(it.readBytes().toString(Charsets.UTF_8)) }
        check(generatedManifest.keys().asSequence().toSet() == setOf(
            "schema", "case", "network", "source", "account_ur_type", "request_ur_type",
            "expected_response_ur_type", "account_export", "request", "expected_review",
            "source_manifest", "proof_or_finalization_verified",
        ))
        check(generatedManifest.getString("schema") == "vizor.native-corpus-ui-fixture.v1")
        check(generatedManifest.getString("case") == case)
        check(generatedManifest.getString("network") == case.substringBefore('-'))
        checkUrMessageType(generatedManifest.getString("account_ur_type"), VaultUrMessageType.ACCOUNT)
        checkUrMessageType(generatedManifest.getString("request_ur_type"), VaultUrMessageType.SIGN_REQUEST)
        checkUrMessageType(generatedManifest.getString("expected_response_ur_type"), VaultUrMessageType.SIGN_RESPONSE)
        val account = generatedManifest.getJSONObject("account_export")
        check(account.keys().asSequence().toSet() == setOf("bytes", "sha256"))
        check(account.getInt("bytes") == expected.size)
        check(account.getString("sha256") == sha256(expected))
        val requestDescriptor = generatedManifest.getJSONObject("request")
        check(requestDescriptor.keys().asSequence().toSet() == setOf("bytes", "sha256"))
        check(requestDescriptor.getInt("bytes") == request.size)
        check(requestDescriptor.getString("sha256") == sha256(request))
        check(sourceManifest.keys().asSequence().toSet() == setOf(
            "schema", "source", "fixture", "network", "native_network", "native_nu6_3_activation",
            "account_index", "public_entropy_hex", "public_seed_kind", "base_account_commitment",
            "funding_source", "compact_source", "producer", "review", "proof", "files",
            "account_export_derivation", "account_ur_type", "request_ur_type", "response_ur_type",
            "admission", "synthetic_only",
        ))
        check(sourceManifest.getString("schema") == "vizor.native-vault-roundtrip.fixture.v1")
        check(sourceManifest.getString("fixture") == case)
        check(sourceManifest.getString("network") == case.substringBefore('-'))
        checkUrMessageType(sourceManifest.getString("account_ur_type"), VaultUrMessageType.ACCOUNT)
        checkUrMessageType(sourceManifest.getString("request_ur_type"), VaultUrMessageType.SIGN_REQUEST)
        checkUrMessageType(sourceManifest.getString("response_ur_type"), VaultUrMessageType.SIGN_RESPONSE)
        val sourceAccount = sourceManifest.getJSONObject("files").getJSONObject("account")
        check(sourceAccount.keys().asSequence().toSet() == setOf("path", "bytes", "sha256"))
        check(sourceAccount.getString("path") == "account-export.cbor")
        check(sourceAccount.getInt("bytes") == expected.size)
        check(sourceAccount.getString("sha256") == sha256(expected))
        val exported = activity.pairingContextExport
            ?: error("Missing authenticated corpus pairing context")
        check(exported.contentEquals(expected))
        clickFlutter(FlutterControlId.ACCOUNT_EXPORT_HIDE)
        awaitSharedSpendHome()
        exported.fill(0)
        check(exported.all { it == 0.toByte() })
        activity.pairingContextExport = null
        return JSONObject()
            .put("producerCommit", generatedManifest.getJSONObject("source").getString("producer_commit"))
            .put("corpusIndexSha256", generatedManifest.getJSONObject("source").getString("corpus_index_sha256"))
            .put("pairingSha256", sha256(expected))
            .put("requestSha256", sha256(request))
            .put(
                "expectedReviewSha256",
                generatedManifest.getJSONObject("expected_review").getString("sha256"),
            )
            .put("sourceManifestSha256", sha256(sourceManifestBytes))
    }

    private fun verifyNativeImmediatePairing(activity: E2EMainActivity, case: String): JSONObject {
        stage = "native Immediate authenticated pairing identity"
        scrollFlutterToTop()
        clickFlutter(FlutterControlId.HOME_CONNECT_WALLET)
        awaitFlutter("Share viewing access")
        activateFlutterAssistive(FlutterControlId.ACCOUNT_EXPORT_APPROVE)
        check(activity.testAuth.dialog?.isShowing != true)
        awaitFlutterScreenText(FlutterScreenId.ACCOUNT_QR, "To your wallet app")
        val root = "native-immediate-producer/$case"
        val expected = targetContext.assets.open("$root/account-export.cbor").use { it.readBytes() }
        val request = targetContext.assets.open("$root/request.cbor").use { it.readBytes() }
        val sourceIndex = targetContext.assets.open("$root/source-index.json").use { it.readBytes() }
        val cases = targetContext.assets.open("$root/cases.json").use { it.readBytes() }
        val requestFrames = targetContext.assets.open("$root/request-frames.json").use {
            JSONObject(it.readBytes().toString(Charsets.UTF_8))
        }
        val generatedManifest = targetContext.assets.open("$root/manifest.json").use {
            JSONObject(it.readBytes().toString(Charsets.UTF_8))
        }
        val network = nativeImmediateNetwork(case)
        val expectedFrames = if (case.endsWith("-3")) 22 else 104
        val transport = generatedManifest.getJSONObject("request_transport")
        check(generatedManifest.getString("schema") == "vizor.native-immediate-ui-fixture.v1")
        check(generatedManifest.getString("case") == case)
        check(generatedManifest.getString("network") == network)
        checkUrMessageType(generatedManifest.getString("account_ur_type"), VaultUrMessageType.ACCOUNT)
        checkUrMessageType(generatedManifest.getString("request_ur_type"), VaultUrMessageType.SIGN_REQUEST)
        checkUrMessageType(generatedManifest.getString("expected_response_ur_type"), VaultUrMessageType.SIGN_RESPONSE)
        val account = generatedManifest.getJSONObject("account_export")
        check(account.keys().asSequence().toSet() == setOf("bytes", "sha256"))
        check(account.getInt("bytes") == expected.size)
        check(account.getString("sha256") == sha256(expected))
        val requestDescriptor = generatedManifest.getJSONObject("request")
        check(requestDescriptor.keys().asSequence().toSet() == setOf("bytes", "sha256"))
        check(requestDescriptor.getInt("bytes") == request.size)
        check(requestDescriptor.getString("sha256") == sha256(request))
        val sourceDescriptor = generatedManifest.getJSONObject("source_index")
        check(sourceDescriptor.keys().asSequence().toSet() == setOf("bytes", "sha256"))
        check(sourceDescriptor.getInt("bytes") == sourceIndex.size)
        check(sourceDescriptor.getString("sha256") == sha256(sourceIndex))
        val casesDescriptor = generatedManifest.getJSONObject("cases")
        check(casesDescriptor.keys().asSequence().toSet() == setOf("bytes", "sha256"))
        check(casesDescriptor.getInt("bytes") == cases.size)
        check(casesDescriptor.getString("sha256") == sha256(cases))
        check(generatedManifest.getLong("target_amount_zat") > 0)
        check(generatedManifest.getLong("external_payment_zat") == 0L)
        check(generatedManifest.getLong("external_debit_zat") == generatedManifest.getLong("fee_zat"))
        check(!generatedManifest.getBoolean("all_note_selection_authenticated"))
        check(transport.getInt("fragment_data_bytes") == 200)
        check(transport.getInt("primary_frame_interval_ms") == 200)
        check(transport.getInt("primary_frame_count") == expectedFrames)
        check(transport.getString("scope") == "companion_primary_cycle_configuration")
        check(!transport.getBoolean("camera_measurement"))
        check(requestFrames.getInt("maxFragmentDataBytes") == 200)
        check(requestFrames.getInt("cadenceMs") == 200)
        check(requestFrames.getJSONArray("frames").length() == expectedFrames)
        val exported = activity.pairingContextExport
            ?: error("Missing authenticated Immediate pairing context")
        check(exported.contentEquals(expected))
        clickFlutter(FlutterControlId.ACCOUNT_EXPORT_HIDE)
        awaitSharedSpendHome()
        exported.fill(0)
        check(exported.all { it == 0.toByte() })
        activity.pairingContextExport = null
        return JSONObject()
            .put("producerCommit", generatedManifest.getJSONObject("source").getString("producer_commit"))
            .put("corpusIndexSha256", generatedManifest.getJSONObject("source").getString("corpus_index_sha256"))
            .put("pairingSha256", sha256(expected))
            .put("requestSha256", sha256(request))
            .put(
                "expectedReviewSha256",
                generatedManifest.getJSONObject("expected_review").getString("sha256"),
            )
            .put("sourceIndexSha256", sha256(sourceIndex))
            .put("casesSha256", sha256(cases))
            .put("requestTransport", JSONObject(transport.toString()))
    }

    private fun nativeImmediateNetwork(case: String): String = when {
        case.startsWith("main-") -> "mainnet"
        case.startsWith("test-") -> "testnet"
        else -> error("Unknown native Immediate network")
    }

    private fun verifyNativeCorpusReviewVisibility(
        assetRoot: String,
        case: String,
        network: String,
        reviewPacket: ByteArray,
        immediateMigration: Boolean = false,
    ): JSONObject {
        check(reviewPacket.size in (SharedSpendBinding.BYTES + 2)..(SharedSpendBinding.BYTES + 128 * 1024))
        val reviewBytes = reviewPacket.copyOfRange(SharedSpendBinding.BYTES, reviewPacket.size)
        val expectedBytes = targetContext.assets.open(
            "$assetRoot/$case/expected-review.json",
        ).use { it.readBytes() }
        check(reviewBytes.contentEquals(expectedBytes)) {
            "Native review JSON differs from the immutable host fixture"
        }
        val review = JSONObject(reviewBytes.toString(Charsets.UTF_8))
        reviewBytes.fill(0)
        val expectedKeys = setOf(
            "account_commitment", "action_counts", "consensus_branch_id",
            "conventional_fee_zat", "effect_hash", "expiry_height", "external_debit_zat",
            "external_payment_zat", "fee_above_standard", "fee_overpay_zat", "fee_zat", "inputs", "network",
            "outputs", "pool_balances", "request_digest", "request_id", "required_signatures",
            "resource_usage", "review_hash", "schema_version", "scope", "shielded_sighash",
            "transaction_version",
        )
        check(review.keys().asSequence().toSet() == expectedKeys)
        check(review.get("fee_above_standard") is Boolean)
        check(review.getString("network") == network)

        val outputs = review.getJSONArray("outputs")
        val payments = mutableListOf<JSONObject>()
        val internal = mutableListOf<JSONObject>()
        repeat(outputs.length()) { index ->
            val output = outputs.getJSONObject(index)
            when (output.getString("role")) {
                "external_payment", "owned_external_payment" -> payments.add(output)
                "owned_internal" -> internal.add(output)
                else -> error("Unknown schema-2 output role")
            }
        }
        check(payments.sumOf { it.getLong("amount_zat") } == review.getLong("external_payment_zat"))
        check(
            payments.filter { it.getString("role") == "external_payment" }
                .sumOf { it.getLong("amount_zat") } + review.getLong("fee_zat") ==
                review.getLong("external_debit_zat"),
        )
        val requiredInputs = review.getJSONArray("inputs").let { inputs ->
            (0 until inputs.length()).map { inputs.getJSONObject(it) }.filter {
                it.getString("authorization") == "required"
            }
        }
        val selectedInputZat = requiredInputs.sumOf { it.getLong("value_zat") }
        val balances = review.getJSONArray("pool_balances")
        val sourcePools = (0 until balances.length()).map { balances.getJSONObject(it) }
            .filter { it.getLong("input_zat") != 0L }
            .joinToString(", ") { poolLabel(it.getString("pool")) }
        check(sourcePools.isNotEmpty())
        val sourceFact = "From Account 0, spending from ${formatZat(selectedInputZat)} ZEC, input pool $sourcePools"
        revealFlutter(sourceFact)
        if (immediateMigration) check(payments.isEmpty() && internal.size == 1)
        payments.forEachIndexed { index, output ->
            val title = if (payments.size == 1) "To recipient" else "Recipient ${index + 1} of ${payments.size}"
            revealFlutter("$title, ${formatZat(output.getLong("amount_zat"))} ZEC")
            revealFlutter("Recipient pool, ${poolLabel(output.getString("pool"))}")
            revealFlutter(fullAddressLabel(output.getString("address")))
            if (output.getString("role") == "owned_external_payment") revealFlutter("This address belongs to Account 0")
            check(output.getString("memo_kind") == "empty")
            revealFlutter("Message, Empty memo")
        }
        revealFlutter("Network fee, ${formatZat(review.getLong("fee_zat"))} ZEC")
        if (internal.isEmpty()) revealFlutter("Back to you\n0 ZEC")
        revealFlutter("Total leaving Account 0\n${formatZat(review.getLong("external_debit_zat"))} ZEC")
        revealFlutter("Signing with\nAccount 0 · Zcash ${review.getString("network")}")
        val expiryFact = "Expires at block\n${review.getLong("expiry_height")}"
        check(flutterNode(expiryFact)?.isVisibleToUser != true)
        revealFlutter("Transaction details")
        clickFlutter(FlutterControlId.REVIEW_TRANSACTION_DETAILS)
        internal.forEach { output ->
            revealFlutter("Back to you, ${formatZat(output.getLong("amount_zat"))} ZEC")
            revealFlutter("Change pool, ${poolLabel(output.getString("pool"))}")
            revealFlutter(fullAddressLabel(output.getString("address")))
        }
        repeat(outputs.length()) { index ->
            val output = outputs.getJSONObject(index)
            check(output.getString("memo_kind") == "empty")
            val memoHex = output.getString("memo_hex")
            check(memoHex.length == 1024 && memoHex.matches(Regex("[0-9a-f]+")))
            revealFlutter("Raw memo bytes, $memoHex")
        }
        revealFlutter(expiryFact)
        clickFlutter(FlutterControlId.ACTION_CLOSE)
        check(flutterNode(expiryFact)?.isVisibleToUser != true)
        scrollFlutterToTop()
        revealFlutter(sourceFact)

        return JSONObject()
            .put("expectedReviewSha256", sha256(expectedBytes))
            .put("fieldCount", expectedKeys.size)
            .put("paymentCount", payments.size)
            .put("internalOutputCount", internal.size)
            .put("paymentAddresses", org.json.JSONArray(payments.map { it.getString("address") }))
            .put("ownedExternalAddresses", org.json.JSONArray(payments.filter {
                it.getString("role") == "owned_external_payment"
            }.map { it.getString("address") }))
            .put("internalAddresses", org.json.JSONArray(internal.map { it.getString("address") }))
            .put("noChangeReturned", internal.isEmpty())
    }

    private fun accessibilityDescendants(root: AccessibilityNodeInfo): List<AccessibilityNodeInfo> {
        val result = mutableListOf<AccessibilityNodeInfo>()
        fun visit(node: AccessibilityNodeInfo) {
            result.add(node)
            repeat(node.childCount) { node.getChild(it)?.let(::visit) }
        }
        visit(root)
        return result
    }

    private fun accessibilityLines(node: AccessibilityNodeInfo): List<String> =
        (node.text?.toString() ?: node.contentDescription?.toString())
            ?.lineSequence()
            ?.toList()
            .orEmpty()

    private fun isVisibleAccessibilityNode(node: AccessibilityNodeInfo): Boolean {
        val bounds = android.graphics.Rect().also(node::getBoundsInScreen)
        return node.isVisibleToUser && !bounds.isEmpty
    }

    private fun nativeImmediateTargetAmount(reviewPacket: ByteArray): Long {
        check(reviewPacket.size > SharedSpendBinding.BYTES)
        val review = JSONObject(
            reviewPacket.copyOfRange(SharedSpendBinding.BYTES, reviewPacket.size).toString(Charsets.UTF_8),
        )
        val outputs = review.getJSONArray("outputs")
        val targets = (0 until outputs.length()).map { outputs.getJSONObject(it) }.filter {
            it.getString("role") == "owned_internal" && it.getString("pool") == "ironwood"
        }
        check(targets.size == 1 && targets.single().getLong("amount_zat") > 0)
        return targets.single().getLong("amount_zat")
    }

    private fun formatZat(value: Long): String {
        check(value >= 0)
        val whole = value / 100_000_000
        val remainder = value % 100_000_000
        if (remainder == 0L) return whole.toString()
        return "$whole.${remainder.toString().padStart(8, '0').trimEnd('0')}"
    }

    private fun poolLabel(value: String): String = when (value) {
        "transparent" -> "Transparent"
        "sapling" -> "Sapling"
        "orchard" -> "Orchard"
        "ironwood" -> "Ironwood"
        else -> error("Unknown review pool")
    }

    private fun runCameraPath(report: Bundle) {
        check(targetContext.packageName == "com.chainapsis.seal.e2e")
        val root = targetContext.noBackupFilesDir.toPath().resolve("e2e-recovery")
        Files.deleteIfExists(root.resolve("vault/vault.bin"))
        Files.deleteIfExists(root.resolve("vault/vault.expected"))
        Files.deleteIfExists(root.resolve("key-marker"))
        val activity = startActivitySync(
            fixtureIntent()
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra("vaultCameraPath", true),
        ) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()
        check(activity.intent.getBooleanExtra("vaultCameraPath", false))

        stage = "camera-path synthetic restoration"
        verifyAppNavigation(activity)
        enterAndRestore(activity)
        allow(activity)
        awaitLockedHome()
        mainNow {
            check(!activity.nativeVault.isBusy)
            check(activity.lastInventoryState == VaultInventoryState.LOCKED)
        }

        stage = "production camera request start"
        scrollFlutterToTop()
        clickFlutter(FlutterControlId.ACTION_SCAN_REQUEST)
        awaitFlutter("Show a signing request or receiving address from your wallet app.")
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
        val expectedRequestDigest = "03f57a07467c63941b8685c28a7ab4c66602f3b7aff7231deb21883f2405689c"
        val expectedReviewHash = "96ffe45a2882b32043f8e56bf869f23dd1cd535ec6f8ac7b1dcca6a4a9003c40"
        val expectedEffectHash = "a1d02dea1d85e6111acd619635c7adb9cf855fa297646fe02893faac9156dc81"
        var cameraXRuntimeEvidence: JSONObject? = null
        try {
            sendStatus(2, Bundle().apply { putString("cameraStage", "native_review_observed") })
            awaitFlutterScreenText(FlutterScreenId.REVIEW, "Review payment")
            await {
                activity.productionCameraTransferEvidence().let { evidence ->
                    cameraXRuntimeEvidence = evidence
                    evidence.optBoolean("presentationReleased") &&
                        evidence.optInt("hostChildCount", -1) == 0 &&
                        evidence.optJSONArray("cameraXEvents")?.let { events ->
                            (0 until events.length()).map { events.getJSONObject(it).getString("name") }.containsAll(
                                listOf(
                                    "cameraXOpen", "cameraXPreviewStreaming", "cameraXClosing",
                                    "captureRecordUnbound", "cameraXClosed", "captureRecordCameraClosed",
                                    "captureRecordAppWorkDrained", "presentationHostReleased",
                                    "captureRecordPresentationReleased",
                                ),
                            )
                        } == true
                }
            }
            val cameraXEvidence = checkNotNull(cameraXRuntimeEvidence)
            check(cameraXEvidence.getString("schema") == "vizor.sm25.production-camera-x-transfer.v1")
            check(cameraXEvidence.getString("provenance") == "production-camera-x")
            check(!cameraXEvidence.getBoolean("syntheticCameraEvidence"))
            check(cameraXEvidence.getString("productionViewClass") == "com.chainapsis.seal.QrCameraView")
            check(cameraXEvidence.getInt("viewCount") == 1)
            check(cameraXEvidence.getString("sourcePurpose") == "UNIFIED")
            check(cameraXEvidence.getString("sourceHandle") == activity.productionCameraHandle())
            check(cameraXEvidence.getString("selectedPurpose") == "SHARED_SPEND")
            check(cameraXEvidence.getString("selectedHandle") != cameraXEvidence.getString("sourceHandle"))
            check(cameraXEvidence.getBoolean("samePhysicalCapture"))
            check(cameraXEvidence.getLong("consumerEpoch") == 2L)
            val eventOrdinals = cameraXEvidence.getJSONArray("cameraXEvents").let { events ->
                (0 until events.length()).associate { index ->
                    events.getJSONObject(index).let { it.getString("name") to it.getInt("ordinal") }
                }
            }
            check(checkNotNull(eventOrdinals["cameraXOpen"]) < checkNotNull(eventOrdinals["cameraXClosing"]))
            check(checkNotNull(eventOrdinals["cameraXPreviewStreaming"]) < checkNotNull(eventOrdinals["cameraXClosing"]))
            check(checkNotNull(eventOrdinals["cameraXClosing"]) < checkNotNull(eventOrdinals["captureRecordUnbound"]))
            check(checkNotNull(eventOrdinals["captureRecordUnbound"]) < checkNotNull(eventOrdinals["cameraXClosed"]))
            check(checkNotNull(eventOrdinals["cameraXClosed"]) < checkNotNull(eventOrdinals["captureRecordCameraClosed"]))
            check(checkNotNull(eventOrdinals["captureRecordCameraClosed"]) <
                checkNotNull(eventOrdinals["captureRecordAppWorkDrained"]))
            check(checkNotNull(eventOrdinals["captureRecordAppWorkDrained"]) <
                checkNotNull(eventOrdinals["presentationHostReleased"]))
            check(checkNotNull(eventOrdinals["presentationHostReleased"]) <
                checkNotNull(eventOrdinals["captureRecordPresentationReleased"]))
            check(cameraXEvidence.getJSONObject("captureDebts").let { debts ->
                ScanCaptureDebt.entries.all { debts.getInt(it.name) == 0 }
            })
            check(cameraXEvidence.getString("selectedMailboxStatus") == "retired")
            val cameraRequestFrameCount = targetContext.assets.open("native-vault/request-frames.json").use {
                JSONObject(it.readBytes().toString(Charsets.UTF_8)).getJSONArray("frames").length()
            }
            check(cameraXEvidence.getInt("selectedMailboxRevision") == cameraRequestFrameCount)
            check(cameraXEvidence.getString("selectedMailboxPhase") == "scanReady")
            check(cameraXEvidence.getBoolean("selectedMailboxConsumed"))
            check(cameraXEvidence.getBoolean("selectedMailboxRetired"))
            check(!cameraXEvidence.getBoolean("admissionActive"))
            check(cameraXEvidence.getBoolean("unboundObserved"))
            check(cameraXEvidence.getBoolean("cameraClosedObserved"))
            check(cameraXEvidence.getBoolean("channelRetired"))
            check(cameraXEvidence.getBoolean("captureUseClosed"))
            check(cameraXEvidence.getBoolean("appWorkDrained"))
            check(cameraXEvidence.getBoolean("closedAndDrained"))
            check(cameraXEvidence.getBoolean("presentationReleased"))
            check(!cameraXEvidence.getBoolean("providerBound"))
            check(!cameraXEvidence.getBoolean("previewBound"))
            check(!cameraXEvidence.getBoolean("analysisBound"))
            check(cameraXEvidence.getInt("hostChildCount") == 0)
            val expectedReview = targetContext.assets.open("native-vault/review.json").use {
                JSONObject(it.readBytes().toString(Charsets.UTF_8))
            }
            verifyTransactionValueFlow(expectedReview, listOf(expectedReview.getJSONObject("external")))
            scrollFlutterToTop()
            revealFlutter("Zcash testnet")
            revealFlutter("Message, Seal G1 synthetic external memo")
            revealFlutter("Transaction details")
            clickFlutter(FlutterControlId.REVIEW_TRANSACTION_DETAILS)
            revealFlutter("Request digest")
            revealFlutter(expectedRequestDigest)
            revealFlutter("Effect hash")
            revealFlutter(expectedEffectHash)
            revealFlutter("Shielded signature hash")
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
        clickFlutter(FlutterControlId.ACTION_CLOSE_REQUEST)
        awaitLockedHome()
        await { !activity.hasCameraReviewOwner() && !activity.nativeVault.isBusy }
        check(!AndroidVaultStorageGate.process.hasForeignOwner(null))
        check(activity.requestCaptures.snapshot().length() == 0)
        check(activity.productionCameraFactorySelected.get() && activity.productionCameraViewCount.get() == 1)

        report.putString(
            "cameraPathReport",
            JSONObject()
                .put("schema", "seal.android-camera-path.v2")
                .put("syntheticOnly", JSONArray(listOf(
                    "vault custody", "authentication", "presented QR fixture pixels",
                )))
                .put("productionFactorySelected", true)
                .put("productionViewCount", 1)
                .put("injectedRequestCaptures", 0)
                .put("cameraXRuntime", checkNotNull(cameraXRuntimeEvidence))
                .put("addressCameraXCoverage", false)
                .put("requestDigest", expectedRequestDigest)
                .put("reviewHash", expectedReviewHash)
                .put("effectHash", expectedEffectHash)
                .put("reviewFixtureSha256", sha256(targetContext.assets.open("native-vault/review.json").use { it.readBytes() }))
                .put("frozenAfterLateFrames", true)
                .put("discardedToLockedHome", true)
                .put("reviewOwnerAbsent", true)
                .put("nativeIdle", true)
                .toString(),
        )
        sendStatus(2, Bundle().apply { putString("cameraStage", "discarded") })
        finish(Activity.RESULT_OK, report)
    }

    private fun sha256(bytes: ByteArray): String = java.security.MessageDigest.getInstance("SHA-256")
        .digest(bytes).joinToString("") { "%02x".format(it.toInt() and 255) }

    private fun checkUrMessageType(type: String, expected: VaultUrMessageType) {
        val header = "ur:$type/".toByteArray(Charsets.US_ASCII)
        try {
            check(NativeBridge.urMessageType(header) == expected.nativeValue) {
                "Published UR type does not match the SDK message family"
            }
        } finally {
            header.fill(0)
        }
    }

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
                .putExtra("vaultTwoAppNamespace", namespace)
                .putExtra(
                    "vaultMultipleRecipient",
                    profile == TwoAppSigningProfile.MULTIPLE_RECIPIENT,
                )
                .putExtra(
                    "vaultIndependentBatch",
                    profile == TwoAppSigningProfile.INDEPENDENT_BATCH,
                ),
        ) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()
        check(activity.intent.getStringExtra("vaultTwoAppNamespace") == namespace)
        check(
            activity.intent.getBooleanExtra("vaultMultipleRecipient", false) ==
                (profile == TwoAppSigningProfile.MULTIPLE_RECIPIENT),
        )
        check(
            activity.intent.getBooleanExtra("vaultIndependentBatch", false) ==
                (profile == TwoAppSigningProfile.INDEPENDENT_BATCH),
        )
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
        enterAndRestore(activity)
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
        clickFlutter(FlutterControlId.ACTION_SCAN_REQUEST)
        awaitFlutterScreenText(FlutterScreenId.REQUEST_SCAN, "Review before you sign")
        if (profile == TwoAppSigningProfile.MULTIPLE_RECIPIENT) {
            clickFlutter(FlutterTestOnlyControlId.REVIEW_MULTIPLE_RECIPIENTS)
        } else if (profile == TwoAppSigningProfile.INDEPENDENT_BATCH) {
            clickFlutter(FlutterTestOnlyControlId.REVIEW_MULTIPLE_TRANSACTIONS)
        }
        clickFlutter(FlutterControlId.ACTION_START_SCAN)
        allow(activity)
        awaitFlutter(
            when (profile) {
                TwoAppSigningProfile.MULTIPLE_RECIPIENT -> "Review recipients"
                TwoAppSigningProfile.INDEPENDENT_BATCH -> "Review transactions"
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
        awaitFlutterScreenText(FlutterScreenId.RESPONSE, "Signed response")
        scrollFlutterToTop()
        val responseFrameCount = if (profile == TwoAppSigningProfile.INDEPENDENT_BATCH) 3 else 1
        awaitFlutter("Signed response QR frame 1 of $responseFrameCount. Scan with your wallet app.")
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
        try {
            if (profile == TwoAppSigningProfile.INDEPENDENT_BATCH) {
                captureIndependentTwoAppResponse(activity, contract)
            }
            publish("signed_response", responseSize, responseSha256)
            awaitTwoAppFile(120_000, contract::handoffExists)
            try {
                contract.readHandoff(nativeResponseSeconds, responseSha256)
            } catch (_: Exception) {
                publish("handoff_rejected", responseSize, responseSha256, "invalid_handoff")
                error("Two-app handoff rejected")
            }
        } finally {
            mainNow { activity.window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
            contract.retireNativeResponse(responseSha256)
        }
        publish("handoff_accepted", responseBytes = responseSize, responseSha256 = responseSha256)
        clickFlutter(FlutterTestOnlyControlId.RESPONSE_ACKNOWLEDGE)
        awaitFlutter("Signed locally")
        check(flutterNode("Signed response QR frame 1 of $responseFrameCount. Scan with your wallet app.") == null)
        clickFlutter(FlutterTestOnlyControlId.ACTION_HOME)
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
        clickFlutter(FlutterControlId.QR_PAUSE)
        val hashes = mutableListOf<String>()
        for (index in 1..3) {
            awaitFlutter("Signed response QR frame $index of 3. Scan with your wallet app.")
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
            if (index < 3) clickFlutter(FlutterControlId.QR_NEXT_FRAME)
        }
        contract.publishResponseCaptureManifest(hashes)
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
            val reads = E2EVaultKeys.protectedReads.get()
            val authentication = activity.testAuth.snapshot().toString()
            var result: Result<AndroidQrLifetimeLease?>? = null
            mainNow { activity.nativeVault.beginReviewScan { result = it } }
            await { result != null }
            check(activity.testAuth.dialog?.isShowing != true)
            check(activity.testAuth.snapshot().toString() == authentication)
            check(E2EVaultKeys.protectedReads.get() == reads)
            val borrowed = result!!.getOrThrow()!!.also {
                check(it.lifetime == AndroidQrLifetime.Untimed)
            }.lease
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
            val reads = E2EVaultKeys.protectedReads.get()
            val authentication = activity.testAuth.snapshot().toString()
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
            await { callbacks.get() == 1 && !activity.nativeVault.isBusy && !AndroidVaultStorageGate.process.hasForeignOwner(null) }
            check(activity.testAuth.dialog?.isShowing != true)
            check(activity.testAuth.snapshot().toString() == authentication)
            check(E2EVaultKeys.protectedReads.get() == reads)
            mainNow {
                check(!activity.nativeVault.hasCleanupFault)
                check(NativeBridge.cancelNativeHandle(handle!!) in setOf(2, 5))
                handle!!.fill(0)
                AndroidVaultStorageGate.process.reserveRemoval().close()
            }
        }
        report.putBoolean("undeliveredScanStartCleanup", true)
    }

    private fun runRetirementAuth(report: Bundle) {
        check(targetContext.packageName == "com.chainapsis.seal.e2e")
        val root = targetContext.noBackupFilesDir.toPath().resolve("e2e-recovery")
        val paths = listOf(root.resolve("vault/vault.bin"), root.resolve("vault/vault.expected"), root.resolve("key-marker"))
        paths.forEach { Files.deleteIfExists(it) } // Existing public synthetic fixture only.
        val activity = startActivitySync(fixtureIntent().addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()
        mainNow { activity.beginRestore() }
        await { descendants(activity.window.decorView).any { it is AndroidRecoveryOverlay } }
        enterAndRestore(activity); allow(activity)
        await { activity.recoveryResult != null && !activity.nativeVault.isBusy }
        mainNow { activity.recoveryResult!!.getOrThrow() }
        val original = paths.map { Files.readAllBytes(it) }
        val reads = E2EVaultKeys.protectedReads.get()
        var completed: Result<VaultRetirementOutcome>? = null
        fun overlay() = descendants(activity.window.decorView).filterIsInstance<AndroidRetirementOverlay>().singleOrNull()
        fun launch(id: String) {
            completed = null
            mainNow { activity.presentRetirement(id) { completed = it } }
            await { overlay() != null }
            check(activity.testAuth.dialog?.isShowing != true)
            mainNow { descendants(checkNotNull(overlay())).filterIsInstance<android.widget.CheckBox>().single().performClick() }
            click(activity, R.id.vault_native_retirement_confirm)
            await { activity.testAuth.dialog?.isShowing == true }
        }
        stage = "retirement credential screen-off without QR-setting request"
        launch("81".repeat(32))
        mainNow {
            val field = MainActivity::class.java.getDeclaredField("qrPreferenceRequestId").apply { isAccessible = true }
            check(field.get(activity) == null)
            // Invoke the actual receiver/lifecycle target, not a separate policy fake.
            MainActivity::class.java.getDeclaredMethod("cancelCredentialForScreenOff").apply { isAccessible = true }.invoke(activity)
        }
        await { completed != null && overlay() == null && activity.testAuth.dialog == null }
        check(completed!!.getOrThrow() == VaultRetirementOutcome.CANCELLED)
        paths.forEachIndexed { index, path -> check(Files.readAllBytes(path).contentEquals(original[index])) }
        stage = "retirement denied credential retries on same native confirmation"
        launch("82".repeat(32)); val sameOverlay = mainNowResult { overlay() }
        deny(activity)
        await {
            activity.testAuth.dialog == null &&
                descendants(checkNotNull(overlay())).filterIsInstance<Button>().any {
                    it.id == R.id.vault_native_retirement_confirm &&
                        it.text == "Remove wallet" && it.isEnabled
                }
        }
        check(mainNowResult { overlay() === sameOverlay }); check(completed == null)
        mainNow {
            check(descendants(checkNotNull(overlay())).filterIsInstance<TextView>().any {
                it.text == "Removal not completed. Nothing was removed. Try again or keep this wallet." && it.isShown
            })
        }
        paths.forEachIndexed { index, path -> check(Files.readAllBytes(path).contentEquals(original[index])) }
        click(activity, R.id.vault_native_retirement_confirm); allow(activity)
        await { completed != null && overlay() == null && !AndroidVaultStorageGate.process.removalPending }
        check(completed!!.getOrThrow() == VaultRetirementOutcome.REMOVED)
        check(paths.none { Files.exists(it) }); check(E2EVaultKeys.protectedReads.get() == reads)
        original.forEach { it.fill(0) }
        report.putString("retirementAuthEvidence", JSONObject().put("syntheticOnly", true)
            .put("noEntryPrompt", true).put("screenOffWithoutQrSettingRevokes", true)
            .put("sameConfirmationRetry", true).put("approvedRemoval", true)
            .put("protectedSeedReads", 0).put("physicalCredential", "open").toString())
        finish(Activity.RESULT_OK, report)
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
            mainNow {
                val title = descendants(checkNotNull(overlay())).filterIsInstance<TextView>().single {
                    it.id == R.id.vault_native_retirement_title
                }
                check(title.text.toString() == "Remove wallet from this phone")
                check(title.isAccessibilityHeading)
            }
        }
        fun consent() {
            mainNow {
                val checkbox = descendants(overlay()!!).filterIsInstance<android.widget.CheckBox>().single()
                check(checkbox.isEnabled && !checkbox.isChecked)
                checkbox.performClick()
                check(checkbox.isChecked)
                check(descendants(overlay()!!).filterIsInstance<Button>().single {
                    it.id == R.id.vault_native_retirement_confirm
                }.also { check(it.text.toString() == "Remove wallet") }.isEnabled)
            }
            waitForIdleSync()
        }

        stage = "native retirement final checkbox and cancelled intent"
        launch("71".repeat(32))
        mainNow {
            val final = descendants(overlay()!!).filterIsInstance<Button>().single {
                it.id == R.id.vault_native_retirement_confirm
            }
            check(final.text.toString() == "Remove wallet")
            check(!final.isEnabled)
            final.performClick()
            check(AndroidVaultStorageGate.process.removalPending)
            check(activity.testAuth.dialog == null)
        }
        unchanged()
        capture(activity, report, "retirementConfirmPng")
        click(activity, R.id.vault_native_retirement_keep)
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
            launch("73".repeat(32)); consent(); click(activity, R.id.vault_native_retirement_confirm); allow(activity)
            check(entered.await(5, java.util.concurrent.TimeUnit.SECONDS))
            mainNow {
                val busyClose = descendants(checkNotNull(overlay())).filterIsInstance<Button>().single {
                    it.id == R.id.vault_native_retirement_keep
                }
                check(busyClose.text == "Close")
                check(!busyClose.isEnabled && !busyClose.hasOnClickListeners())
                check(descendants(checkNotNull(overlay())).filterIsInstance<Button>().none { it.text == "Keep wallet" })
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
        enterAndRestore(activity); allow(activity)
        await { activity.recoveryResult != null && !activity.nativeVault.isBusy }
        mainNow { activity.recoveryResult!!.getOrThrow() }
        launch("74".repeat(32))
        mainNow {
            AndroidVaultRetirementRegistry.process.cancel("73".repeat(32)) { check(it.getOrThrow() == VaultRetirementStatus.ABSENT) }
            check(overlay() != null && AndroidVaultStorageGate.process.removalPending)
        }
        consent(); click(activity, R.id.vault_native_retirement_confirm); allow(activity)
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
        awaitFlutter("Create wallet")
        val paths = listOf(activity.testRoot.resolve("vault/vault.bin"),
            activity.testRoot.resolve("vault/vault.expected"), activity.testRoot.resolve("key-marker"))
        val removals = E2EVaultKeys.removals.get()
        var protectedReadDelta = 0
        var emptyInventories = 0
        fun restore() {
            verifyAppNavigation(activity)
            enterAndRestore(activity)
            allow(activity)
            awaitLockedHome()
            mainNow { check(activity.lastInventoryState == VaultInventoryState.LOCKED) }
        }
        fun openFinal() {
            clickFlutter(FlutterControlId.RETIREMENT_ENTRY)
            awaitFlutter("Remove this wallet?")
            mainNow { check(descendants(activity.window.decorView).none { it is AndroidRetirementOverlay }) }
            activateFlutterAssistive(FlutterControlId.RETIREMENT_APPROVE)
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
            click(activity, R.id.vault_native_retirement_confirm); allow(activity)
            awaitFlutter("Wallet removed from this phone. Any other copies are unchanged.")
            awaitFlutter("Create wallet")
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
        openFlutterSettings(); revealFlutter("View recovery words")
        stage = "Flutter healthy retirement cancellation"
        val original = paths.map { Files.readAllBytes(it) }
        openFinal(); click(activity, R.id.vault_native_retirement_keep)
        awaitFlutter("Removal cancelled. Your wallet has not been removed by this attempt.")
        paths.forEachIndexed { index, path -> check(Files.readAllBytes(path).contentEquals(original[index])) }
        original.forEach { it.fill(0) }
        clickFlutter(FlutterControlId.RETIREMENT_KEEP); revealFlutter("View recovery words")

        stage = "Flutter corrupt-vault retirement and semantic-fault clearing"
        val ciphertext = Files.readAllBytes(paths[0])
        ciphertext[ciphertext.lastIndex] = (ciphertext.last().toInt() xor 1).toByte()
        Files.write(paths[0], ciphertext); ciphertext.fill(0)
        clickFlutter(FlutterControlId.PHRASE_ENTRY)
        activateFlutterAssistive(FlutterControlId.PHRASE_APPROVE); allow(activity)
        awaitFlutter("Your wallet data didn't pass its check")
        check(flutterNode("Check again") == null)
        openFinal(); remove()

        stage = "Flutter fresh restoration after exact removed receipt and empty proof"
        restore()
        openFlutterSettings(); revealFlutter("View recovery words")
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

    private fun launchFlutterCreation(activity: E2EMainActivity) {
        stage = "Flutter bootstrap and preparation"
        clickFlutter(FlutterControlId.SETUP_CREATE)
        clickFlutter(FlutterControlId.SETUP_CHECK_PROTECTION)
        clickFlutter(FlutterControlId.SETUP_CHECK_PROTECTION)
        stage = "Flutter creation launch"
        clickFlutter(FlutterControlId.SETUP_CREATE)
        await { descendants(activity.window.decorView).any { it is AndroidRecoveryOverlay } }
    }

    private fun launchFlutterRestorationFromPreparation(activity: E2EMainActivity) {
        stage = "Flutter restoration launch"
        clickFlutter(FlutterControlId.ACTION_BACK)
        awaitFlutter("Prepare this phone")
        clickFlutter(FlutterControlId.ACTION_BACK)
        awaitFlutter("Restore wallet")
        clickFlutter(FlutterControlId.SETUP_RESTORE)
        await { descendants(activity.window.decorView).any { it is AndroidRecoveryOverlay } }
    }

    private fun verifyAppNavigation(activity: E2EMainActivity) {
        launchFlutterCreation(activity)
        click(activity, R.id.vault_native_recovery_close)
        revealFlutter("Vault setup cancelled.")
        // Cancellation copy can precede the post-modal storage barrier. Wait
        // for the public setup action to be admitted before navigating back.
        await { flutterNode(FlutterControlId.SETUP_CREATE, action = true) != null }
        launchFlutterRestorationFromPreparation(activity)
    }

    private fun verifyPassphraseWallet(activity: E2EMainActivity, report: Bundle) {
        val publicPassphrase = " public café passphrase "
        val mismatch = "public cafe passphrase"
        E2EVaultKeys.protectedReads.set(0)
        mainNow { activity.testAuth.resetEvidence() }

        stage = "Flutter passphrase wallet native entry"
        openFlutterSettings()
        revealFlutter("Open a passphrase wallet")
        clickFlutter(FlutterControlId.PASSPHRASE_ENTRY)
        await { descendants(activity.window.decorView).any { it is AndroidPassphraseOverlay } }
        verifyPassphraseMasking(activity, report)
        capture(activity, report, "passphraseOverlayPng")
        if (passphraseUiOnly) {
            verifyPassphraseImeReachability(activity, report)
            val pendingInputs = mainNowResult {
                val overlay = descendants(activity.window.decorView)
                    .filterIsInstance<AndroidPassphraseOverlay>().single()
                passphraseInputs(overlay).also { inputs ->
                    inputs.forEach { it.setText("public cancellation probe") }
                }
            }
            click(activity, R.id.vault_native_passphrase_cancel)
            await { descendants(activity.window.decorView).none { it is AndroidPassphraseOverlay } }
            mainNow {
                check(pendingInputs.all { it.editableText.isEmpty() && !it.isAttachedToWindow }) {
                    "Cancelled passphrase fields must be empty and detached"
                }
            }
            report.putBoolean("passphraseCancellationClearedBothFields", true)
            report.putString(
                "passphraseUiEvidence",
                org.json.JSONObject()
                    .put("schema", "seal.android-passphrase-native-ui.v1")
                    .put("syntheticOnly", true)
                    .put("keyboardReachability", true)
                    .put("physicalKeyboardClaim", false)
                    .toString(),
            )
            return
        }
        mainNow {
            val overlay = descendants(activity.window.decorView).filterIsInstance<AndroidPassphraseOverlay>().single()
            val inputs = passphraseInputs(overlay)
            check(inputs.map { it.contentDescription.toString() } == listOf("Passphrase", "Confirm passphrase"))
            checkPassphraseInputPrivacy(inputs)
            inputs[0].setText(publicPassphrase)
            inputs[1].setText(mismatch)
        }
        check(flutterNode(publicPassphrase) == null && flutterNode(mismatch) == null)
        click(activity, R.id.vault_native_passphrase_open)
        await { descendants(activity.window.decorView).filterIsInstance<TextView>().any {
            it.text.toString() == "The passphrases do not match. Enter them again."
        } }
        check(E2EVaultKeys.protectedReads.get() == 0)
        check(activity.testAuth.snapshot().length() == 0)

        stage = "Flutter passphrase wallet one protected read and credential retry"
        mainNow {
            val overlay = descendants(activity.window.decorView).filterIsInstance<AndroidPassphraseOverlay>().single()
            val inputs = passphraseInputs(overlay).asSequence()
            inputs.forEach { it.setText(publicPassphrase) }
        }
        check(flutterNode(publicPassphrase) == null)
        click(activity, R.id.vault_native_passphrase_open)
        await { activity.testAuth.dialog?.isShowing == true }
        check(E2EVaultKeys.protectedReads.get() == 1)
        deny(activity)
        await { descendants(activity.window.decorView).filterIsInstance<Button>().any {
            it.text.toString() == "Try unlocking again" && it.isShown
        } }
        check(E2EVaultKeys.protectedReads.get() == 1)
        mainNow { check(activity.nativeVault.passphraseContextKind() == AndroidPassphraseContextKind.UNAVAILABLE) }
        click(activity, R.id.vault_native_passphrase_open)
        await { activity.testAuth.dialog?.isShowing == true }
        check(E2EVaultKeys.protectedReads.get() == 1)
        allow(activity)
        awaitFlutter("Passphrase wallet opened.")
        mainNow {
            check(descendants(activity.window.decorView).none { it is AndroidPassphraseOverlay })
            check(activity.nativeVault.passphraseContextKind() == AndroidPassphraseContextKind.PASSPHRASE)
        }
        check(E2EVaultKeys.protectedReads.get() == 1)
        val passphraseAuthentication = activity.testAuth.snapshot()
        check(passphraseAuthentication.length() == 4)

        stage = "Flutter selected passphrase account QR after consent"
        clickFlutter(FlutterControlId.ACTION_BACK)
        clickFlutter(FlutterControlId.ACTION_BACK)
        awaitLockedHome()
        clickFlutter(FlutterControlId.HOME_CONNECT_WALLET)
        awaitFlutter("Connect a wallet app")
        activateFlutterAssistive(FlutterControlId.ACCOUNT_EXPORT_APPROVE)
        check(activity.testAuth.dialog?.isShowing != true)
        awaitFlutterScreenText(FlutterScreenId.ACCOUNT_QR, "To your wallet app")
        val pairing = checkNotNull(activity.pairingContextExport)
        check(pairing.isNotEmpty())
        check(!pairing.containsSubsequence(publicPassphrase.encodeToByteArray()))
        mainNow { check(activity.nativeVault.passphraseContextKind() == AndroidPassphraseContextKind.PASSPHRASE) }
        val accountQrEvidence = capturePassphraseAccountQrFrames(activity)
        val pairingHash = sha256(pairing)
        pairing.fill(0)
        activity.pairingContextExport = null
        clickFlutter(FlutterControlId.ACCOUNT_EXPORT_HIDE)
        awaitLockedHome()
        check(E2EVaultKeys.protectedReads.get() == 2)
        val readsBeforeBackground = E2EVaultKeys.protectedReads.get()
        val authenticationBeforeBackground = activity.testAuth.snapshot()

        stage = "Flutter passphrase wallet closes on actual Home background"
        check(uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_HOME))
        await {
            !activity.hasWindowFocus() && !activity.nativeVault.isBusy &&
                activity.nativeVault.passphraseContextKind() == AndroidPassphraseContextKind.BASE
        }
        targetContext.startActivity(fixtureIntent().addFlags(
            Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT,
        ))
        await { activity.hasWindowFocus() }
        awaitLockedHome()
        check(E2EVaultKeys.protectedReads.get() == readsBeforeBackground)
        check(activity.testAuth.snapshot().toString() == authenticationBeforeBackground.toString())

        report.putString("passphraseWalletEvidence", JSONObject()
            .put("schema", "seal.android-passphrase-wallet.v1")
            .put("syntheticOnly", true)
            .put("publicPassphraseUtf8Hex", hex(publicPassphrase.encodeToByteArray()))
            .put("publicPassphraseUtf8Length", publicPassphrase.encodeToByteArray().size)
            .put("confirmationEquivalent", true)
            .put("mismatchRejectedBeforeAuthentication", true)
            .put("passphraseProtectedReads", 1)
            .put("passphraseAuthenticationEvents", passphraseAuthentication)
            .put("accountQrProtectedReads", 1)
            .put("selectedPairingSha256", pairingHash)
            .put("selectedPairingContainsPublicPassphrase", false)
            .put("selectedAccountQr", accountQrEvidence)
            .put("backgroundProtectedReads", E2EVaultKeys.protectedReads.get() - readsBeforeBackground)
            .put("backgroundRestoredBase", true)
            .put("physicalAuthenticationClaim", false)
            .toString())
    }

    private fun capturePassphraseAccountQrFrames(activity: E2EMainActivity): JSONObject {
        val labelPattern = Regex(
            "Account QR frame ([1-6]) of ([1-6])\\. Scan with your wallet app\\.",
        )
        fun current() = currentFlutterQrFrame(FlutterQrFrameKind.ACCOUNT, labelPattern)

        await { current() != null }
        val total = current()?.second ?: error("Missing selected account QR frame count")
        check(total in 1..6)
        if (total > 1) {
            clickFlutter(FlutterControlId.QR_PAUSE)
            repeat(total) {
                if (current()?.first == 1) return@repeat
                clickFlutter(FlutterControlId.QR_NEXT_FRAME)
                Thread.sleep(100)
            }
            check(current()?.let { it.first to it.second } == (1 to total))
        }

        val frames = org.json.JSONArray()
        mainNow { activity.window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
        try {
            for (index in 1..total) {
                await { current()?.let { it.first == index && it.second == total } == true }
                val node = checkNotNull(current()).third
                check(node.isVisibleToUser)
                val bounds = android.graphics.Rect().also(node::getBoundsInScreen)
                check(!bounds.isEmpty)
                val screen = publicScreenshot(
                    qrPrefix = "ur:",
                    pureQrBounds = bounds,
                )
                try {
                    val decoded = decodeQrCropText(screen, bounds)
                    check(decoded.matches(Regex("^ur:[a-z0-9-]+/$index-$total/[a-z0-9]+$")))
                    val crop = Bitmap.createBitmap(
                        screen,
                        bounds.left,
                        bounds.top,
                        bounds.width(),
                        bounds.height(),
                    )
                    try {
                        val output = ByteArrayOutputStream()
                        check(crop.compress(Bitmap.CompressFormat.PNG, 100, output))
                        val bytes = output.toByteArray()
                        check(bytes.size in 1..8 * 1024 * 1024)
                        val file = activity.filesDir.resolve("passphrase-account-qr-$index-of-$total.png")
                        file.writeBytes(bytes)
                        val parts = Base64.encodeToString(bytes, Base64.NO_WRAP).chunked(32 * 1024)
                        check(parts.size in 1..384)
                        parts.forEachIndexed { part, value -> sendStatus(2, Bundle().apply {
                            putString("passphraseAccountQr${index}Part", "$part/${parts.size}:$value")
                        }) }
                        frames.put(JSONObject()
                            .put("ordinal", index)
                            .put("total", total)
                            .put("decoded", decoded)
                            .put("pngSha256", sha256(bytes))
                            .put("sandboxPath", file.absolutePath))
                    } finally {
                        if (crop !== screen) crop.recycle()
                    }
                } finally {
                    screen.recycle()
                }
                if (index < total) {
                    clickFlutter(FlutterControlId.QR_NEXT_FRAME)
                    await { current()?.first == index + 1 }
                }
            }
        } finally {
            mainNow { activity.window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
        }
        return JSONObject()
            .put("frameCount", total)
            .put("framePolicy", "1..6")
            .put("pixelDecode", "ZXing QR detector from screenshot crop")
            .put("physicalCameraClaim", false)
            .put("frames", frames)
    }

    private fun ByteArray.containsSubsequence(needle: ByteArray): Boolean {
        if (needle.isEmpty()) return true
        return indices.any { start ->
            start + needle.size <= size && needle.indices.all { offset -> this[start + offset] == needle[offset] }
        }
    }

    private fun verifyAccountNavigation(activity: E2EMainActivity, report: Bundle) {
        stage = "Flutter viewing-key acknowledgement and denied authentication"
        clickFlutter(FlutterControlId.HOME_CONNECT_WALLET)
        awaitFlutter("Share viewing access")
        stage = "Flutter viewing-only account QR display"
        activateFlutterAssistive(FlutterControlId.ACCOUNT_EXPORT_APPROVE)
        check(activity.testAuth.dialog?.isShowing != true)
        awaitFlutterScreenText(FlutterScreenId.ACCOUNT_QR, "To your wallet app")
        clickFlutter(FlutterControlId.QR_PAUSE)
        awaitFlutter("Play QR")
        // Only this excluded test target, after restoring the fixed public
        // fixture, permits screenshots of its actual Flutter QR surface.
        mainNow { activity.window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
        try {
            for (index in 1..2) {
                val label = "Account QR frame $index of 2. Scan with your wallet app."
                if (flutterNode(label) == null) clickFlutter(FlutterControlId.QR_NEXT_FRAME)
                scrollFlutterToTop()
                awaitFlutter(label)
                val qrNode = checkNotNull(flutterNode(label))
                check(qrNode.isVisibleToUser)
                val qrBounds = android.graphics.Rect().also(qrNode::getBoundsInScreen)
                check(!qrBounds.isEmpty)
                Thread.sleep(150)
                val screen = publicScreenshot(
                    qrPrefix = "ur:",
                    pureQrBounds = qrBounds,
                    diagnosticFrameOrdinal = index,
                )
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
        clickFlutter(FlutterControlId.ACCOUNT_EXPORT_HIDE)
        awaitLockedHome()
        // A second fresh protected reveal must succeed. A stale-id hide could
        // otherwise return absent while the first native display stays busy.
        clickFlutter(FlutterControlId.HOME_CONNECT_WALLET)
        activateFlutterAssistive(FlutterControlId.ACCOUNT_EXPORT_APPROVE)
        check(activity.testAuth.dialog?.isShowing != true)
        awaitFlutterScreenText(FlutterScreenId.ACCOUNT_QR, "To your wallet app")
        clickFlutter(FlutterControlId.ACCOUNT_EXPORT_HIDE)
        awaitLockedHome()
        report.putBoolean("flutterAccountFlow", true)
    }

    private fun flutterNode(label: String): AccessibilityNodeInfo? {
        val root = uiAutomation.rootInActiveWindow ?: return null
        check(root.packageName?.toString() == targetContext.packageName) {
            "Unexpected accessibility owner for text oracle: ${root.packageName}"
        }
        fun matches(node: AccessibilityNodeInfo): Boolean {
            if (node.text?.toString() == label) return true
            val description = node.contentDescription?.toString() ?: return false
            if (description == label) return true
            // Android joins a Flutter label and its semantic state with a comma.
            return description.lineSequence().any { it == label } || description.startsWith("$label, ")
        }
        fun visit(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
            if (matches(node)) return node
            repeat(node.childCount) { node.getChild(it)?.let { child -> visit(child)?.let { found -> return found } } }
            return null
        }
        return visit(root)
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

    private fun flutterScreenNode(id: FlutterScreenId): AccessibilityNodeInfo? {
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
        check(matches.size <= 1) { "Duplicate visible Flutter screen ${id.value}: ${matches.size}" }
        return matches.singleOrNull()
    }

    private enum class FlutterQrFrameKind(val idPrefix: String) {
        ACCOUNT("vault.qr.account.frame."),
        RESPONSE("vault.qr.response.frame."),
    }

    private fun currentFlutterQrFrame(
        kind: FlutterQrFrameKind,
        labelPattern: Regex,
    ): Triple<Int, Int, AccessibilityNodeInfo>? {
        val root = uiAutomation.rootInActiveWindow ?: return null
        check(root.packageName?.toString() == targetContext.packageName) {
            "Unexpected accessibility owner for ${kind.idPrefix}: ${root.packageName}"
        }
        val matches = mutableListOf<Triple<Int, Int, AccessibilityNodeInfo>>()
        fun visit(node: AccessibilityNodeInfo) {
            val idIndex = node.viewIdResourceName.orEmpty()
                .removePrefix(kind.idPrefix)
                .takeIf { node.viewIdResourceName?.startsWith(kind.idPrefix) == true }
                ?.toIntOrNull()
            if (node.isVisibleToUser && idIndex != null) {
                accessibilityLines(node).forEach { line ->
                    val match = labelPattern.matchEntire(line) ?: return@forEach
                    val index = match.groupValues[1].toInt()
                    val count = match.groupValues[2].toInt()
                    check(index == idIndex && count in 1..256 && index in 1..count)
                    matches.add(Triple(index, count, node))
                }
            }
            repeat(node.childCount) { node.getChild(it)?.let(::visit) }
        }
        visit(root)
        check(matches.size <= 1) { "Duplicate visible ${kind.name.lowercase()} QR frames: ${matches.size}" }
        return matches.singleOrNull()
    }

    private fun awaitFlutterScreen(id: FlutterScreenId) {
        repeat(300) {
            if (flutterScreenNode(id)?.isVisibleToUser == true) return
            Thread.sleep(50)
        }
        error("Flutter screen deadline exceeded: ${id.value}")
    }

    private fun awaitFlutterScreenText(
        id: FlutterScreenId,
        expectedText: String,
        readyAction: FlutterControlRole? = null,
    ) {
        repeat(300) {
            val screen = flutterScreenNode(id)
            if (screen != null && (flutterTextNode(screen, expectedText) != null ||
                    hasFlutterScreenHeader(screen, expectedText)) &&
                (readyAction == null || flutterNode(readyAction, action = true) != null)) return
            Thread.sleep(50)
        }
        error("Flutter screen text deadline exceeded: ${id.value} / $expectedText")
    }

    // Shared task markers belong to the body; Scaffold's AppBar is a sibling.
    // This is a read-only copy assertion, never an action-target fallback.
    private fun hasFlutterScreenHeader(screen: AccessibilityNodeInfo, expectedText: String): Boolean {
        val root = uiAutomation.rootInActiveWindow ?: return false
        val ownPackage = targetContext.packageName
        if (root.packageName?.toString() != ownPackage || screen.windowId != root.windowId) return false
        val rootBounds = android.graphics.Rect().also(root::getBoundsInScreen)
        val bodyBounds = android.graphics.Rect().also(screen::getBoundsInScreen)
        if (rootBounds.isEmpty || bodyBounds.isEmpty || !rootBounds.contains(bodyBounds)) return false
        var matches = 0
        fun visit(node: AccessibilityNodeInfo) {
            val exactCopy = node.text?.toString() == expectedText ||
                node.contentDescription?.toString() == expectedText
            if (exactCopy && node.packageName?.toString() == ownPackage &&
                node.windowId == screen.windowId && node.isVisibleToUser &&
                !node.isClickable && !node.isEditable && !node.isPassword) {
                val bounds = android.graphics.Rect().also(node::getBoundsInScreen)
                if (!bounds.isEmpty && rootBounds.contains(bounds) && bounds.bottom <= bodyBounds.top) matches++
            }
            repeat(node.childCount) { node.getChild(it)?.let(::visit) }
        }
        visit(root)
        check(matches <= 1) { "Duplicate visible header for typed screen copy assertion" }
        return matches == 1
    }

    private fun flutterTextNode(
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

    private fun verifyExpandedRequestNavigation(activity: E2EMainActivity, report: Bundle) {
        if (independentBatch) {
            verifyIndependentBatchRequestNavigation(activity, report)
            return
        }
        if (multipleRecipient) {
            verifyMultipleRecipientRequestNavigation(activity, report)
            return
        }
        error("Expanded request navigation requires an expanded signing profile")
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
            if (recipients.size > 1 && index > 0) {
                clickFlutter(FlutterIndexedControlId.reviewOutputSummary(index))
            }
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
        clickFlutter(FlutterControlId.ACTION_SCAN_REQUEST)
        awaitFlutterScreenText(FlutterScreenId.REQUEST_SCAN, "Review before you sign")
        clickFlutter(FlutterTestOnlyControlId.REVIEW_MULTIPLE_RECIPIENTS)
        clickFlutter(FlutterControlId.ACTION_START_SCAN)
        allow(activity)
        awaitFlutterScreenText(FlutterScreenId.REVIEW, "Review recipients")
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
        awaitFlutterScreenText(FlutterScreenId.RESPONSE, "Signed response")
        captureExpandedResponseQr(activity, report, "MultipleRecipient")
        val signed = activity.signedFixtureResponse ?: error("No fresh multiple-recipient response")
        check(signed.size in 1..1536)
        report.putString("flutterMultipleRecipientResponseHex", hex(signed))
        signed.fill(0)
        activity.signedFixtureResponse = null
        clickFlutter(FlutterTestOnlyControlId.RESPONSE_ACKNOWLEDGE)
        awaitFlutter("Signed locally")
        clickFlutter(FlutterTestOnlyControlId.ACTION_HOME)
        awaitLockedHome()
    }

    private fun verifyIndependentBatchRequestNavigation(activity: E2EMainActivity, report: Bundle) {
        val expected = targetContext.assets.open("independent-batch-native-vault/review.json").use {
            JSONObject(it.readBytes().toString(Charsets.UTF_8))
        }
        scrollFlutterToTop()
        clickFlutter(FlutterControlId.ACTION_SCAN_REQUEST)
        awaitFlutterScreenText(FlutterScreenId.REQUEST_SCAN, "Review before you sign")
        clickFlutter(FlutterTestOnlyControlId.REVIEW_MULTIPLE_TRANSACTIONS)
        clickFlutter(FlutterControlId.ACTION_START_SCAN)
        allow(activity)
        awaitFlutterScreenText(FlutterScreenId.REVIEW, "Review transactions")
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
        awaitFlutterScreenText(FlutterScreenId.RESPONSE, "Signed response")
        captureExpandedResponseQr(activity, report, "IndependentBatch")
        val signed = activity.signedFixtureResponse ?: error("No fresh independent-batch response")
        check(signed.size in 1..1536)
        report.putString("flutterIndependentBatchResponseHex", hex(signed))
        signed.fill(0)
        activity.signedFixtureResponse = null
        clickFlutter(FlutterTestOnlyControlId.RESPONSE_ACKNOWLEDGE)
        awaitFlutter("Signed locally")
        clickFlutter(FlutterTestOnlyControlId.ACTION_HOME)
        awaitLockedHome()
    }

    private fun captureExpandedResponseQr(activity: E2EMainActivity, report: Bundle, profile: String) {
        scrollFlutterToTop()
        val labelPattern = Regex("Signed response QR frame ([1-9][0-9]?) of ([1-9][0-9]?)\\. Scan with your wallet app\\.")
        fun current() = currentFlutterQrFrame(FlutterQrFrameKind.RESPONSE, labelPattern)
        await { current() != null }
        val total = current()?.second ?: error("Missing signed response QR frame count")
        check(total in 1..6)
        if (total > 1) {
            clickFlutter(FlutterControlId.QR_PAUSE)
            repeat(total) {
                if (current()?.first == 1) return@repeat
                clickFlutter(FlutterControlId.QR_NEXT_FRAME)
                Thread.sleep(100)
            }
            check(current()?.let { it.first to it.second } == (1 to total))
        }
        recordResponseStatusBarAppearance(activity, report, profile, "BeforeCapture")
        report.putBoolean("flutter${profile}ResponseStatusContrastRequired", true)
        mainNow { activity.window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
        try {
            recordResponseStatusBarAppearance(activity, report, profile, "DuringCapture")
            for (index in 1..total) {
                awaitFlutter("Signed response QR frame $index of $total. Scan with your wallet app.")
                Thread.sleep(100)
                val screen = publicScreenshot(qrPrefix = "ur:", checkStatusContrast = true)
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
                    clickFlutter(FlutterControlId.QR_NEXT_FRAME)
                    await { current()?.first == index + 1 }
                }
            }
            report.putBoolean("flutter${profile}ResponseStatusContrastPassed", true)
        } finally {
            mainNow { activity.window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
            recordResponseStatusBarAppearance(activity, report, profile, "AfterCapture")
        }
        report.putInt("expandedResponseFrameCount", total)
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
            if (!scrollFlutterForward()) swipeFlutter(forward = true)
            Thread.sleep(150)
        }
        error("Review field deadline exceeded: $label")
    }

    private fun verifyAddressNavigation(activity: E2EMainActivity, report: Bundle) {
        val cases = targetContext.assets.open("native-vault/receive-addresses.json").use {
            JSONObject(it.readBytes().toString(Charsets.UTF_8)).getJSONArray("cases")
        }
        val names = listOf("rotated_external", "rotated_external", "internal_change", "other_account")
        for ((index, name) in names.withIndex()) {
            val reads = E2EVaultKeys.protectedReads.get()
            val authentication = activity.testAuth.snapshot().toString()
            scrollFlutterToTop()
            clickFlutter(FlutterTestOnlyControlId.ADDRESS_ENTRY)
            awaitFlutterScreenText(FlutterScreenId.ADDRESS_SCAN, "Check a receiving address")
            clickFlutter(FlutterTestOnlyControlId.ACTION_SCAN_ADDRESS)
            stage = "Flutter keyless receive-address ownership $name"
            val title = when (name) {
                "rotated_external" -> "Receive address verified"
                "internal_change" -> "This is a change address"
                else -> "Not from Account 0"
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
            for (fact in listOf("Account 0", "Zcash testnet", "Unified address")) revealFlutter(fact)
            if (name != "rotated_external") check(flutterNode("Receive address verified") == null)
            if (index > 0) {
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
            }
            check(activity.testAuth.dialog?.isShowing != true)
            check(activity.testAuth.snapshot().toString() == authentication)
            check(E2EVaultKeys.protectedReads.get() == reads)
            clickFlutter(FlutterControlId.RESPONSE_HIDE_HOME)
            awaitLockedHome()
            check(activity.testAuth.snapshot().toString() == authentication)
            check(E2EVaultKeys.protectedReads.get() == reads)
            check(flutterNode("Checked address") == null)
            mainNow { check(!activity.nativeVault.isBusy && !activity.nativeVault.hasCleanupFault) }
        }
        report.putString("flutterAddressCaptures", activity.addressCaptures.snapshot().toString())
        report.putBoolean("flutterAddressFlow", true)
    }

    // App-owned AX policy regression with public probes. Never call the broad
    // component capture helpers or retain node/event values in this lane.
    private fun runSensitiveAccessibilityBaseline(report: Bundle) {
        check(targetContext.packageName == "com.chainapsis.seal.e2e")
        val root = targetContext.noBackupFilesDir.toPath().resolve("e2e-recovery")
        check(!Files.exists(root.resolve("vault/vault.bin"))) {
            "Accessibility baseline requires a new disposable app sandbox"
        }
        val prefixEventCount = java.util.concurrent.atomic.AtomicInteger()
        val inputEventCount = java.util.concurrent.atomic.AtomicInteger()
        val exposedServiceCells = java.util.concurrent.atomic.AtomicInteger()
        val automation = getUiAutomation(android.app.UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES)
        fun configureServices(value: String) {
            val command = "settings put secure enabled_accessibility_services " +
                if (value.isEmpty()) "null" else value
            android.os.ParcelFileDescriptor.AutoCloseInputStream(automation.executeShellCommand(command)).use { it.readBytes() }
            android.os.ParcelFileDescriptor.AutoCloseInputStream(automation.executeShellCommand(
                "settings put secure accessibility_enabled " + if (value.isEmpty()) "0" else "1"
            )).use { it.readBytes() }
        }
        val runNonce = java.util.UUID.randomUUID().toString().replace("-", "")
        configureServices("")
        for (name in listOf("SensitiveAxToolService", "SensitiveAxNonToolService")) {
            val file = java.io.File(targetContext.filesDir, "$name.json")
            check(!file.exists() || file.delete())
        }
        java.io.File(targetContext.filesDir, "SensitiveAxRun.json").writeText(
            JSONObject().put("nonce", runNonce).toString())
        // Instrumentation startup may stop packages and clear enabled services.
        // Enable these excluded services only after the audit owns its process.
        configureServices(listOf("SensitiveAxToolService", "SensitiveAxNonToolService").joinToString(":") {
            "com.chainapsis.seal.e2e/com.chainapsis.seal.$it"
        })
        automation.setOnAccessibilityEventListener { event ->
            if (event.eventType == android.view.accessibility.AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED) {
                inputEventCount.incrementAndGet()
                if (event.text.any { it?.toString()?.contains("aban") == true } ||
                    event.beforeText?.toString()?.contains("aban") == true) {
                    prefixEventCount.incrementAndGet()
                }
            }
        }
        val activity = startActivitySync(fixtureIntent().addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            .putExtra("vaultCreationMode", true)) as E2EMainActivity
        currentActivity = activity
        val evidence = JSONObject().put("schema", "vault.sensitive-accessibility-baseline.v1")
            .put("syntheticOnly", true).put("sdk", android.os.Build.VERSION.SDK_INT)
            .put("rawValuesRetained", false).put("screenshotsTaken", false)
            .put("scope", "actual restore overlay; direct nodes and UiAutomation events/tree")
        try {
            waitForIdleSync()
            mainNow { activity.beginRestore() }
            await { descendants(activity.window.decorView).any { it is AndroidRecoveryOverlay } }
            mainNow {
                val overlay = descendants(activity.window.decorView).filterIsInstance<AndroidRecoveryOverlay>().single()
                val input = recoveryWordInput(overlay)
                input.requestFocus()
                input.setText("aban")
                val node = input.createAccessibilityNodeInfo()
                val prefixExposed = node.text?.toString()?.contains("aban") == true
                evidence.put("prefixExposedInDirectNode", prefixExposed)
                check(!prefixExposed && node.contentDescription == "Recovery word input")
                check(node.extras.isEmpty && node.availableExtraData.isEmpty())
                check(input.accessibilityNodeProvider == null)
                val suggestions = descendants(overlay).filterIsInstance<Button>().count {
                    it.text.toString() == "abandon"
                }
                evidence.put("visualContextualSuggestionPresent", suggestions > 0)
                check(suggestions > 0) { "The public prefix must produce a contextual suggestion" }
                val candidate = descendants(overlay).filterIsInstance<Button>().single {
                    it.id == R.id.vault_native_recovery_suggestion_0
                }
                check(candidate.text == "abandon")
                val candidateNode = candidate.createAccessibilityNodeInfo()
                check(candidateNode.text == null && candidateNode.contentDescription == "Word suggestion 1")
                check(candidateNode.extras.isEmpty && candidateNode.availableExtraData.isEmpty())
            }
            waitForIdleSync()
            // The accepted words are the existing public BIP39 fixture only.
            repeat(24) { position ->
                mainNow {
                    val overlay = descendants(activity.window.decorView).filterIsInstance<AndroidRecoveryOverlay>().single()
                    recoveryWordInput(overlay)
                        .setText(if (position == 23) "art" else "abandon")
                }
                mainNow {
                    val overlay = descendants(activity.window.decorView).filterIsInstance<AndroidRecoveryOverlay>().single()
                    val suggestion = descendants(overlay).filterIsInstance<Button>().single {
                        it.id == R.id.vault_native_recovery_suggestion_0
                    }
                    check(suggestion.text.toString() == if (position == 23) "art" else "abandon")
                    check(suggestion.isEnabled && suggestion.performClick())
                }
                waitForIdleSync()
            }
            mainNow {
                val overlay = descendants(activity.window.decorView).filterIsInstance<AndroidRecoveryOverlay>().single()
                val cells = descendants(overlay).filterIsInstance<NativeSecretWordCell>().toList()
                val exposed = cells.withIndex().count { (position, cell) ->
                    cell.createAccessibilityNodeInfo().text?.toString() == if (position == 23) "art" else "abandon"
                }
                evidence.put("directWordCellCount", cells.size).put("directExposedWordCount", exposed)
                check(cells.size == 24 && exposed == 0) { "Recovery word values must stay out of AX" }
                cells.forEachIndexed { position, cell ->
                    val node = cell.createAccessibilityNodeInfo()
                    check(node.contentDescription == "Recovery word ${position + 1}")
                    check(node.extras.isEmpty && node.availableExtraData.isEmpty())
                    check(cell.accessibilityNodeProvider == null)
                    check(cell.isClickable && node.actionList.any { it.id == AccessibilityNodeInfo.ACTION_CLICK })
                    if (android.os.Build.VERSION.SDK_INT >= 34) check(cell.isAccessibilityDataSensitive)
                }
            }
            fun countPublishedWords(node: AccessibilityNodeInfo?) {
                if (node == null) return
                if (node.text?.toString() in setOf("abandon", "art")) exposedServiceCells.incrementAndGet()
                for (index in 0 until node.childCount) countPublishedWords(node.getChild(index))
            }
            waitForIdleSync()
            countPublishedWords(automation.rootInActiveWindow)
            evidence.put("uiautomationExposedWordNodeCount", exposedServiceCells.get())
            check(exposedServiceCells.get() == 0)
            evidence.put("textChangeEventsObserved", inputEventCount.get())
            evidence.put("prefixBearingEventsObserved", prefixEventCount.get())
            mainNow {
                val overlay = descendants(activity.window.decorView).filterIsInstance<AndroidRecoveryOverlay>().single()
                val first = descendants(overlay).filterIsInstance<NativeSecretWordCell>().first()
                check(first.performAccessibilityAction(AccessibilityNodeInfo.ACTION_CLICK, null))
                val input = recoveryWordInput(overlay)
                check(input.isEnabled && input.text.isEmpty())
                check(input.createAccessibilityNodeInfo().contentDescription == "Recovery word input")
            }
            evidence.put("ordinalReplaceActionWorks", true)
            // Delivery depends on the platform/service classification. A zero
            // count is an observation, not proof that all services are blocked.
            mainNow {
                val overlay = descendants(activity.window.decorView).filterIsInstance<AndroidRecoveryOverlay>().single()
                val close = descendants(overlay).single { it.id == R.id.vault_native_recovery_close }
                check(close.isClickable && close.contentDescription == "Cancel")
                check(close.performClick())
            }
            await { activity.recoveryResult != null && !activity.nativeVault.isBusy }
            mainNow {
                check((activity.recoveryResult!!.exceptionOrNull() as? VaultFailure)?.code == VaultFailureCode.CANCELLED)
                check(descendants(activity.window.decorView).none { it is AndroidRecoveryOverlay })
            }
            check(!Files.exists(root.resolve("vault/vault.bin")))
            evidence.put("cancelledAndDrained", true).put("protectedRecordCreated", false)
            verifyAdditionalSensitiveSurfaces(activity, evidence, runNonce)
            check(prefixEventCount.get() == 0) { "Private input text reached UiAutomation events" }
            val serviceEvidence = JSONObject()
            for (name in listOf("SensitiveAxToolService", "SensitiveAxNonToolService")) {
                val file = java.io.File(targetContext.filesDir, "$name.json")
                await {
                    runCatching {
                        val value = JSONObject(file.readText())
                        value.getString("runNonce") == runNonce && value.getInt("eventsExamined") > 0
                    }.getOrDefault(false)
                }
                val value = JSONObject(file.readText())
                check(value.getBoolean("connected") && value.getString("runNonce") == runNonce)
                check(value.getBoolean("isAccessibilityTool") == (name == "SensitiveAxToolService"))
                check(!value.getBoolean("rawNodeDetected") && !value.getBoolean("rawEventDetected") &&
                    !value.getBoolean("rawExtraDetected")) { "App-owned private values reached an accessibility service" }
                if (name == "SensitiveAxToolService" || android.os.Build.VERSION.SDK_INT < 34) {
                    check(value.getInt("ordinalNodes") > 0 && value.getInt("taggedProbeEvents") >= 2)
                }
                serviceEvidence.put(name, value)
            }
            evidence.put("serviceResults", serviceEvidence)
            report.putString("sensitiveAccessibilityBaseline", evidence.toString())
        } finally {
            automation.setOnAccessibilityEventListener(null)
            mainNow {
                descendants(activity.window.decorView).filterIsInstance<AndroidRecoveryOverlay>().forEach { it.close() }
            }
            configureServices("")
        }
        finish(Activity.RESULT_OK, report)
    }

    private fun verifyAdditionalSensitiveSurfaces(activity: E2EMainActivity, evidence: JSONObject, runNonce: String) {
        fun recovery() = descendants(activity.window.decorView).filterIsInstance<AndroidRecoveryOverlay>().single()
        fun recoveryButton(id: Int, expectedText: String) =
            descendants(recovery()).filterIsInstance<Button>().single { it.id == id }.also {
                check(it.text.toString() == expectedText)
            }
        fun closeRecovery() {
            mainNow { recovery().close() }
            await { activity.recoveryResult != null && !activity.nativeVault.isBusy }
            mainNow {
                check((activity.recoveryResult!!.exceptionOrNull() as? VaultFailure)?.code == VaultFailureCode.CANCELLED)
            }
        }
        stage = "AX public creation presentation and synthetic confirmation"
        mainNow {
            val publicDraft = activity.createRecoveryNative { false }
            activity.recoveryNativeOverride = object : RecoveryNative by publicDraft {
                // A restored public draft cannot pass Rust's generated-backup
                // challenge. This UI-only probe never commits that draft.
                override fun challenge(token: ByteArray) = byteArrayOf(0, 0, 0, 0, 0, 1, 23)
            }
            activity.beginCreate()
        }
        await { descendants(activity.window.decorView).any { it is AndroidRecoveryOverlay } }
        mainNow {
            check(activity.nativeProductionCreates.get() == 0 && activity.nativePublicDraftRestores.get() == 1)
            val cells = descendants(recovery()).filterIsInstance<NativeSecretWordCell>().toList()
            check(cells.size == 24)
            cells.forEachIndexed { position, cell ->
                assertPublicNativeWordCell(cell, position)
                check(cell.createAccessibilityNodeInfo().text == null)
            }
            check(recoveryButton(
                R.id.vault_native_recovery_primary,
                "I've written all 24 words",
            ).performClick())
            val input = recoveryWordInput(checkNotNull(recovery()))
            input.setText("aban")
            check(input.createAccessibilityNodeInfo().text == null)
        }
        closeRecovery()
        mainNow { activity.recoveryNativeOverride = null }
        evidence.put("publicCreatePresentationAndConfirmationProtected", true)
            .put("backupChallengeSynthetic", true)

        // Persist only the fixed public fixture to exercise the real stored-word
        // and passphrase overlays. All authorization below is the existing mock.
        stage = "AX public persisted restore"
        mainNow { activity.beginRestore() }
        repeat(24) { position ->
            mainNow {
                recoveryWordInput(checkNotNull(recovery()))
                    .setText((if (position == 23) "art" else "abandon") + " ")
            }
        }
        mainNow {
            check(recoveryButton(R.id.vault_native_recovery_primary, "Restore wallet").performClick())
        }
        allow(activity)
        await { activity.recoveryResult != null && !activity.nativeVault.isBusy }
        mainNow { check(activity.recoveryResult!!.isSuccess) }
        evidence.put("publicFixtureRecordCreated", true)

        stage = "AX stored phrase presentation"
        var phraseClosed: Result<Unit>? = null
        mainNow { activity.presentPhrase("a7".repeat(32)) { phraseClosed = it } }
        allow(activity)
        await { descendants(activity.window.decorView).filterIsInstance<NativeSecretWordCell>().count() == 24 }
        mainNow {
            val overlay = descendants(activity.window.decorView).filterIsInstance<AndroidPhraseOverlay>().single()
            descendants(overlay).filterIsInstance<NativeSecretWordCell>().forEachIndexed { position, cell ->
                assertPublicNativeWordCell(cell, position)
                check(cell.createAccessibilityNodeInfo().text == null)
            }
            val done = descendants(overlay).filterIsInstance<Button>().single {
                it.id == R.id.vault_native_phrase_done
            }
            check(done.text.toString() == "Done viewing")
            check(done.performClick())
        }
        await { phraseClosed != null && !activity.nativeVault.isBusy }
        mainNow { check(phraseClosed!!.isSuccess) }
        evidence.put("storedPhraseProtectedAndClosed", true)

        stage = "AX passphrase nodes events records and extra data"
        var passphraseClosed: Result<Unit>? = null
        mainNow { activity.presentPassphrase("a8".repeat(32)) { passphraseClosed = it } }
        await { descendants(activity.window.decorView).any { it is AndroidPassphraseOverlay } }
        val inputs = mainNowResult {
            val overlay = descendants(activity.window.decorView).filterIsInstance<AndroidPassphraseOverlay>().single()
            passphraseInputs(overlay).also { fields ->
                check(fields.size == 2)
                fields.forEach { field ->
                    field.setText("public-ax-passphrase")
                    check(field.text.toString() == "public-ax-passphrase")
                    check(field.transformationMethod is android.text.method.PasswordTransformationMethod)
                    val node = field.createAccessibilityNodeInfo()
                    check(node.text == null && node.isPassword && node.isEditable)
                    check(node.extras.isEmpty && node.availableExtraData.isEmpty())
                    check(field.accessibilityNodeProvider == null)
                    node.extras.putString("public-extra-probe", "public-ax-passphrase")
                    checkNotNull(field.accessibilityDelegate).addExtraDataToAccessibilityNodeInfo(field, node,
                        AccessibilityNodeInfo.EXTRA_DATA_TEXT_CHARACTER_LOCATION_KEY, Bundle())
                    check(node.extras.isEmpty && node.text == null)
                    val event = android.view.accessibility.AccessibilityEvent.obtain(
                        android.view.accessibility.AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED)
                    event.action = AccessibilityNodeInfo.ACTION_SET_TEXT
                    event.text.add("public-ax-passphrase"); event.beforeText = "public-ax-passphrase"
                    val record = android.view.accessibility.AccessibilityRecord.obtain()
                    record.text.add("public-ax-passphrase"); record.beforeText = "public-ax-passphrase"
                    record.parcelableData = Bundle().apply { putString("probe", "public-ax-passphrase") }
                    event.appendRecord(record)
                    field.sendAccessibilityEventUnchecked(event)
                }
            }
        }
        waitForIdleSync()
        val toolFile = java.io.File(targetContext.filesDir, "SensitiveAxToolService.json")
        await { runCatching {
            val value = JSONObject(toolFile.readText())
            value.getString("runNonce") == runNonce && value.getInt("taggedProbeEvents") >= 2
        }.getOrDefault(false) }
        mainNow {
            val overlay = descendants(activity.window.decorView).filterIsInstance<AndroidPassphraseOverlay>().single()
            val cancel = descendants(overlay).filterIsInstance<Button>().single {
                it.id == R.id.vault_native_passphrase_cancel
            }
            check(cancel.text.toString() == "Cancel")
            check(cancel.performClick())
        }
        await { passphraseClosed != null && !activity.nativeVault.isBusy }
        mainNow {
            check((passphraseClosed!!.exceptionOrNull() as? VaultFailure)?.code == VaultFailureCode.CANCELLED)
            check(inputs.all { it.text.isEmpty() && !it.isAttachedToWindow })
        }
        evidence.put("passphraseInputsAndRecordsProtected", true).put("passphraseCancelledAndCleared", true)
    }

    private fun verifyNativeAccessibilitySurfaces(activity: E2EMainActivity, report: Bundle) {
        val configuration = activity.resources.configuration
        val dark = configuration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK ==
            android.content.res.Configuration.UI_MODE_NIGHT_YES
        fun animationScale(name: String) = android.provider.Settings.Global.getFloat(
            activity.contentResolver,
            name,
            -1f,
        )
        val windowScale = animationScale(android.provider.Settings.Global.WINDOW_ANIMATION_SCALE)
        val transitionScale = animationScale(android.provider.Settings.Global.TRANSITION_ANIMATION_SCALE)
        val animatorScale = animationScale(android.provider.Settings.Global.ANIMATOR_DURATION_SCALE)
        val expectedDark = nativeAccessibilityTheme == "dark"
        check(configuration.fontScale >= 1.99f && dark == expectedDark)
        check(windowScale == 0f && transitionScale == 0f && animatorScale == 0f)

        stage = "native accessibility phrase grid and scroll to action"
        var phraseCompleted: Result<Unit>? = null
        mainNow { activity.presentPhrase("98".repeat(32)) { phraseCompleted = it } }
        allow(activity)
        fun phraseOverlay() = descendants(activity.window.decorView).filterIsInstance<AndroidPhraseOverlay>().single()
        await {
            descendants(phraseOverlay()).filterIsInstance<TextView>().any {
                it.id == R.id.vault_native_phrase_title
            }
        }
        mainNow {
            val overlay = phraseOverlay()
            val title = descendants(overlay).filterIsInstance<TextView>().single {
                it.id == R.id.vault_native_phrase_title
            }
            check(title.text.toString() == "Your recovery words")
            check(title.isAccessibilityHeading)
            val cells = descendants(overlay).filterIsInstance<NativeSecretWordCell>().toList()
            check(cells.size == 24)
            cells.forEachIndexed { position, cell ->
                assertPublicNativeWordCell(cell, position)
                val node = cell.createAccessibilityNodeInfo()
                check(node.text == null && node.contentDescription == "Recovery word ${position + 1}")
            }
        }
        capture(activity, report, "phraseAccessibilityTopPng")
        mainNow {
            descendants(phraseOverlay()).filterIsInstance<android.widget.ScrollView>().single().post {
                descendants(phraseOverlay()).filterIsInstance<android.widget.ScrollView>().single().fullScroll(View.FOCUS_DOWN)
            }
        }
        await {
            val done = descendants(phraseOverlay()).filterIsInstance<Button>().single {
                it.id == R.id.vault_native_phrase_done
            }
            check(done.text.toString() == "Done viewing")
            val rect = android.graphics.Rect()
            done.getGlobalVisibleRect(rect) && rect.height() == done.height && done.isEnabled
        }
        capture(activity, report, "phraseAccessibilityPng")
        click(activity, R.id.vault_native_phrase_done)
        await { phraseCompleted != null && descendants(activity.window.decorView).none { it is AndroidPhraseOverlay } }
        phraseCompleted!!.getOrThrow()

        stage = "native accessibility removal heading and cancellation"
        var retirementCompleted: Result<VaultRetirementOutcome>? = null
        mainNow { activity.presentRetirement("79".repeat(32)) { retirementCompleted = it } }
        await { descendants(activity.window.decorView).any { it is AndroidRetirementOverlay } }
        mainNow {
            val overlay = descendants(activity.window.decorView).filterIsInstance<AndroidRetirementOverlay>().single()
            check(descendants(overlay).filterIsInstance<TextView>().single {
                it.text.toString() == "Remove wallet from this phone"
            }.isAccessibilityHeading)
        }
        capture(activity, report, "retirementAccessibilityPng")
        click(activity, R.id.vault_native_retirement_keep)
        await { retirementCompleted != null && descendants(activity.window.decorView).none { it is AndroidRetirementOverlay } }
        check(retirementCompleted!!.getOrThrow() == VaultRetirementOutcome.CANCELLED)

        report.putString(
            "nativeAccessibilityEvidence",
            JSONObject()
                .put("schema", "seal.android-native-accessibility.v1")
                .put("syntheticOnly", true)
                .put("fontScale", configuration.fontScale.toDouble())
                .put("requestedTheme", nativeAccessibilityTheme)
                .put("dark", dark)
                .put("activityUiMode", configuration.uiMode)
                .put("activityUiModeNightMask", configuration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK)
                .put("restoreBackgroundRgb", report.getString("restorePngBackgroundRgb"))
                .put("confirmBackgroundRgb", report.getString("confirmPngBackgroundRgb"))
                .put("phraseBackgroundRgb", report.getString("phraseAccessibilityPngBackgroundRgb"))
                .put("retirementBackgroundRgb", report.getString("retirementAccessibilityPngBackgroundRgb"))
                .put("windowAnimationScale", windowScale.toDouble())
                .put("transitionAnimationScale", transitionScale.toDouble())
                .put("animatorDurationScale", animatorScale.toDouble())
                .put("recoveryModalIsolated", report.getBoolean("nativeModalSemanticsIsolated"))
                .put("recoveryCleanupRestored", report.getBoolean("nativeModalSemanticsRestoredAfterCleanup"))
                .put("phraseGridScrolledToAction", true)
                .put("phraseHeadingAndGridSemantics", true)
                .put("retirementHeadingSemantics", true)
                .put("retirementCancelled", true)
                .toString(),
        )
    }

    private fun verifyPhraseNavigation(activity: E2EMainActivity, report: Bundle) {
        stage = "Flutter phrase warning and denied authentication"
        openFlutterSettings()
        revealFlutter("View recovery words")
        clickFlutter(FlutterControlId.PHRASE_ENTRY)
        awaitFlutter("View in private")
        mainNow {
            check(descendants(activity.window.decorView).none { it is AndroidPhraseOverlay })
            check(activity.testAuth.dialog == null)
        }
        fun launch() {
            activateFlutterAssistive(FlutterControlId.PHRASE_APPROVE)
        }
        launch()
        await { activity.testAuth.dialog?.isShowing == true }
        mainNow { activity.testAuth.dialog!!.getButton(android.content.DialogInterface.BUTTON_NEGATIVE).performClick() }
        awaitFlutter("Device authentication was denied. Your recovery words were not shown.")
        mainNow { check(!activity.nativeVault.isBusy && descendants(activity.window.decorView).none { it is AndroidPhraseOverlay }) }

        fun currentOverlay(): AndroidPhraseOverlay = descendants(activity.window.decorView).filterIsInstance<AndroidPhraseOverlay>().single()
        fun assertGrid() {
            await {
                descendants(currentOverlay()).filterIsInstance<TextView>().any {
                    it.id == R.id.vault_native_phrase_title
                }
            }
            mainNow {
                val overlay = currentOverlay()
                val title = descendants(overlay).filterIsInstance<TextView>().single {
                    it.id == R.id.vault_native_phrase_title
                }
                check(title.text.toString() == "Your recovery words")
                check(title.isAccessibilityHeading)
                val cells = descendants(overlay).filterIsInstance<NativeSecretWordCell>().toList()
                check(cells.size == 24)
                cells.forEachIndexed { position, cell ->
                    assertPublicNativeWordCell(cell, position)
                    val info = cell.createAccessibilityNodeInfo()
                    check(info.contentDescription.toString() == "Recovery word ${position + 1}")
                    check(info.text == null)
                }
                check(activity.window.attributes.flags and android.view.WindowManager.LayoutParams.FLAG_SECURE != 0)
            }
        }

        stage = "Flutter native phrase grid and acknowledged hide"
        launch(); allow(activity)
        await {
            descendants(activity.window.decorView).filterIsInstance<android.widget.TextView>().any {
                it.id == R.id.vault_native_phrase_title
            }
        }
        assertGrid()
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

        click(activity, R.id.vault_native_phrase_done)
        awaitFlutter("Recovery words hidden.")
        mainNow { check(!activity.nativeVault.isBusy && descendants(activity.window.decorView).none { it is AndroidPhraseOverlay }) }

        stage = "Flutter native phrase back cancellation"
        launch(); allow(activity); assertGrid()
        check(uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_BACK))
        awaitFlutter("Phrase viewing cancelled.")
        stage = "Flutter native phrase background retirement"
        launch(); allow(activity); assertGrid()
        check(uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_HOME))
        await { !activity.hasWindowFocus() && !activity.nativeVault.isBusy && descendants(activity.window.decorView).none { it is AndroidPhraseOverlay } }
        targetContext.startActivity(fixtureIntent()
            .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK or android.content.Intent.FLAG_ACTIVITY_REORDER_TO_FRONT))
        await { activity.hasWindowFocus() }
        awaitFlutter("Phrase viewing cancelled.")
        mainNow { check(!activity.nativeVault.isBusy && descendants(activity.window.decorView).none { it is AndroidPhraseOverlay }) }
        clickFlutter(FlutterControlId.PHRASE_CLOSE)
        revealFlutter("View recovery words")

        stage = "native phrase completion callback isolation"
        val callbacks = java.util.concurrent.CopyOnWriteArrayList<String>()
        mainNow { activity.presentPhrase("98".repeat(32)) { callbacks.add("launch"); error("Synthetic callback failure") } }
        allow(activity); assertGrid()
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
            .put("cases", org.json.JSONArray(listOf("denied", "allWords", "back", "background", "callbackIsolation")))
            .put("wordCounts", org.json.JSONArray(listOf(24))).put("callbackOrder", org.json.JSONArray(callbacks)).toString())
    }

    private fun verifyCustodyFaultNavigation(activity: E2EMainActivity, report: Bundle) {
        stage = "Flutter protected ciphertext corruption and recovery guidance"
        // Direct component prompts are outside Flutter's private-operation
        // state and can leave a public unavailable observation. Resolve it
        // through the real public retry before starting this app-owned intent.
        if (flutterNode(FlutterControlId.SETTINGS_RECHECK, action = true) != null) {
            clickFlutter(FlutterControlId.SETTINGS_RECHECK)
        }
        revealFlutter("View recovery words")
        val path = activity.testRoot.resolve("vault/vault.bin")
        val corrupted = Files.readAllBytes(path)
        corrupted[corrupted.lastIndex] = (corrupted.last().toInt() xor 1).toByte()
        Files.write(path, corrupted)
        java.nio.channels.FileChannel.open(path, java.nio.file.StandardOpenOption.WRITE).use { it.force(true) }
        mainNow { check(activity.inspectNativeInventory().state == VaultInventoryState.LOCKED) }
        clickFlutter(FlutterControlId.PHRASE_ENTRY)
        activateFlutterAssistive(FlutterControlId.PHRASE_APPROVE)
        allow(activity)
        awaitFlutter("Your wallet data didn't pass its check")
        mainNow { check(!activity.nativeVault.isBusy && descendants(activity.window.decorView).none { it is AndroidPhraseOverlay }) }
        check(flutterNode("Check again") == null)
        check(flutterNode("Create wallet") == null)
        clickFlutter(FlutterControlId.RECOVERY_STEPS)
        awaitFlutter("Recover on another signer")
        clickFlutter(FlutterControlId.RECOVERY_EXPOSURE)
        awaitFlutter("Protect a fresh wallet")
        check(uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_HOME))
        await { !activity.hasWindowFocus() }
        targetContext.startActivity(fixtureIntent()
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT))
        await { activity.hasWindowFocus() }
        awaitFlutter("Protect a fresh wallet")
        clickFlutter(FlutterControlId.SETUP_BACK_TO_CHECK)
        awaitFlutter("Your wallet data didn't pass its check")
        check(flutterNode("Check again") == null)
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
        pureQrBounds: android.graphics.Rect? = null,
        diagnosticFrameOrdinal: Int? = null,
    ): Bitmap {
        check(qrPrefix == null || qrTextPredicate == null)
        check(diagnosticFrameOrdinal == null || qrPrefix != null)
        check(
            pureQrBounds == null ||
                passphrasePath && diagnosticFrameOrdinal == null && qrPrefix == "ur:" ||
                (signingRoundPath || signingRoundLifetimePath || canonicalPairedPath) &&
                    diagnosticFrameOrdinal == null &&
                    qrPrefix == "ur:" ||
                appFlow && !multipleRecipient && !independentBatch &&
                diagnosticFrameOrdinal in 1..2 &&
                qrPrefix == "ur:",
        )
        val qrCropBounds = pureQrBounds?.let { android.graphics.Rect(it) }
        qrCropDecodeFailure = null
        failedQrRaster = null
        var lastFailedImage: Bitmap? = null
        var lastDecodeSucceeded = false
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
            var decodeSucceeded = false
            if (qrPrefix != null || qrTextPredicate != null) {
                if (qrCropBounds != null) {
                    val (succeeded, matched) = decodeQrCrop(
                        image,
                        qrCropBounds,
                        checkNotNull(qrPrefix),
                    )
                    decodeSucceeded = succeeded
                    visible = matched
                } else {
                    val pixels = IntArray(image.width * image.height)
                    image.getPixels(pixels, 0, image.width, 0, 0, image.width, image.height)
                    visible = runCatching {
                        val decoded = ScreenshotQrDecoder.decode(pixels, image.width, image.height).valueOrThrow()
                        decodeSucceeded = true
                        decoded.length in 1..4096 &&
                            (qrTextPredicate?.invoke(decoded) ?: decoded.startsWith(checkNotNull(qrPrefix)))
                    }.getOrDefault(false)
                    pixels.fill(0)
                }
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
            if (visible) {
                lastFailedImage?.recycle()
                return image
            }
            lastFailedImage?.recycle()
            lastFailedImage = image
            lastDecodeSucceeded = decodeSucceeded
            Thread.sleep(100)
        }
        if ((signingRoundPath || canonicalPairedPath) && qrCropBounds != null && lastFailedImage != null) {
            check(targetContext.packageName == "com.chainapsis.seal.e2e")
            val file = checkNotNull(currentActivity).filesDir.resolve("signing-round-qr-raster-failure.png")
            val output = ByteArrayOutputStream()
            check(lastFailedImage.compress(Bitmap.CompressFormat.PNG, 100, output))
            val bytes = output.toByteArray()
            file.writeBytes(bytes)
            val evidence = JSONObject()
                .put("path", file.absolutePath).put("bounds", qrCropBounds.toShortString())
                .put("bytes", bytes.size).put("sha256", sha256(bytes))
                .put("width", lastFailedImage.width).put("height", lastFailedImage.height)
                .put("decodeSucceeded", lastDecodeSucceeded)
                .put("decodeFailure", qrCropDecodeFailure ?: JSONObject.NULL)
            failedQrRaster = evidence
            sendStatus(2, Bundle().apply {
                putString("signingRoundQrRasterFailure", evidence.toString())
            })
        }
        if (diagnosticFrameOrdinal != null) {
            check(appFlow && !multipleRecipient && !independentBatch)
            check(targetContext.packageName == "com.chainapsis.seal.e2e")
            try {
                sendAccountQrFailureDiagnostic(
                    image = lastFailedImage,
                    frameOrdinal = diagnosticFrameOrdinal,
                    cropDecodeSucceeded = lastDecodeSucceeded,
                )
            } finally {
                lastFailedImage?.recycle()
            }
        } else {
            lastFailedImage?.recycle()
        }
        error("Public-fixture pixels did not reach the required visible state")
    }

    private fun decodeQrCrop(
        image: Bitmap,
        bounds: android.graphics.Rect,
        qrPrefix: String,
    ): Pair<Boolean, Boolean> {
        val attempt = observedQrCrop(image, bounds)
        return runCatching {
            val decoded = attempt.valueOrThrow()
            true to (decoded.length in 1..4096 && decoded.startsWith(qrPrefix))
        }.onFailure {
            retainQrCropFailure(it, attempt.operation, bounds)
        }.getOrDefault(false to false)
    }

    private fun retainQrCropFailure(
        failure: Throwable,
        operation: String,
        bounds: android.graphics.Rect,
    ) {
        qrCropDecodeFailure = JSONObject()
            .put("exceptionClass", failure.javaClass.name)
            .put("causeClass", failure.cause?.javaClass?.name ?: JSONObject.NULL)
            .put("operation", operation)
            .put("bounds", bounds.toShortString())
    }

    private fun observedQrCrop(
        image: Bitmap,
        bounds: android.graphics.Rect,
    ): ScreenshotQrDecoder.Attempt {
        qrCropDecodeFailure = null
        check(
            !bounds.isEmpty && bounds.left >= 0 && bounds.top >= 0 &&
                bounds.right <= image.width && bounds.bottom <= image.height &&
                bounds.width() in 1..4096 && bounds.height() in 1..4096,
        )
        val crop = Bitmap.createBitmap(image, bounds.left, bounds.top, bounds.width(), bounds.height())
        val pixels = IntArray(crop.width * crop.height)
        var operation = "Bitmap.getPixels"
        return try {
            crop.getPixels(pixels, 0, crop.width, 0, 0, crop.width, crop.height)
            operation = "ScreenshotQrDecoder.decode"
            ScreenshotQrDecoder.decode(pixels, crop.width, crop.height).also { attempt ->
                attempt.failure?.let { retainQrCropFailure(it, attempt.operation, bounds) }
            }
        } catch (failure: Throwable) {
            retainQrCropFailure(failure, operation, bounds)
            throw failure
        } finally {
            pixels.fill(0)
            if (crop !== image) crop.recycle()
        }
    }

    private fun decodeQrCropText(
        image: Bitmap,
        bounds: android.graphics.Rect,
    ): String = observedQrCrop(image, bounds).valueOrThrow()

    private fun sendAccountQrFailureDiagnostic(
        image: Bitmap?,
        frameOrdinal: Int,
        cropDecodeSucceeded: Boolean,
    ) {
        check(frameOrdinal in 1..2)
        val diagnostic = JSONObject()
            .put("cropDecodeSuccess", cropDecodeSucceeded)
            .put("frameOrdinal", frameOrdinal)
            .toString()
        accountQrFailureDiagnostic = diagnostic
        sendStatus(2, Bundle().apply {
            putString("accountQrFailureDiagnostic", diagnostic)
        })

        if (image == null) return
        val output = ByteArrayOutputStream()
        check(image.compress(Bitmap.CompressFormat.PNG, 100, output))
        val png = output.toByteArray()
        check(png.size in 1..8 * 1024 * 1024)
        val parts = Base64.encodeToString(png, Base64.NO_WRAP).chunked(32 * 1024)
        check(parts.size in 1..384)
        parts.forEachIndexed { index, value ->
            sendStatus(2, Bundle().apply {
                putString("accountQrFailureScreenshotPart", "$index/${parts.size}:$value")
            })
        }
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
        val visible = listOf("Wallet locked", "Vault storage needs attention", "Device protection", "Check what Vizor can see", "To your wallet app", "Create wallet", "Other options",
            "Review payment", "Review transactions", "Review shielding", "Review migration", "Review internal move",
            "Review transfer", "Show response",
            "Delegate voting power", "Continue voting delegation", "Show to your wallet app",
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

    private fun sendSharedSpendFailureDiagnostic(
        activity: E2EMainActivity,
        failedStage: String,
        error: Throwable,
    ): JSONObject {
        val nodes = org.json.JSONArray()
        fun text(value: CharSequence?): String? = value?.toString()
            ?.replace('\n', '|')
            ?.take(160)
            ?.takeIf { it.isNotEmpty() }
        fun visit(node: AccessibilityNodeInfo, parent: Int, depth: Int) {
            if (nodes.length() >= 128 || depth > 20) return
            val index = nodes.length()
            val bounds = android.graphics.Rect().also(node::getBoundsInScreen)
            nodes.put(
                JSONObject()
                    .put("index", index)
                    .put("parent", parent)
                    .put("depth", depth)
                    .put("class", text(node.className))
                    .put("text", text(node.text))
                    .put("description", text(node.contentDescription))
                    .put("visible", node.isVisibleToUser)
                    .put("enabled", node.isEnabled)
                    .put("clickable", node.isClickable)
                    .put("bounds", "${bounds.left},${bounds.top},${bounds.right},${bounds.bottom}"),
            )
            repeat(node.childCount) { child -> node.getChild(child)?.let { visit(it, index, depth + 1) } }
        }
        uiAutomation.rootInActiveWindow?.let { visit(it, -1, 0) }
        val diagnostic = activity.sharedSpendRuntimeDiagnostic()
            .put("failedStage", failedStage.take(512))
            .put("failureType", error.javaClass.simpleName)
            .put("uiNodeCount", nodes.length())
            .put("uiTree", nodes)
        val encoded = diagnostic.toString()
        check(encoded.toByteArray().size in 1..96 * 1024)
        val diagnosticParts = encoded.chunked(24 * 1024)
        diagnosticParts.forEachIndexed { index, value ->
            sendStatus(2, Bundle().apply {
                putString("sharedSpendFailureDiagnosticPart", "$index/${diagnosticParts.size}:$value")
            })
        }

        mainNow { activity.window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
        waitForIdleSync()
        val screenshot = try { uiAutomation.takeScreenshot() } finally {
            mainNow { activity.window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
        }
        screenshot?.let { source ->
            val longest = maxOf(source.width, source.height)
            val scale = minOf(1.0, 256.0 / longest.toDouble())
            val width = maxOf(1, (source.width * scale).toInt())
            val height = maxOf(1, (source.height * scale).toInt())
            val bounded = Bitmap.createScaledBitmap(source, width, height, false)
            try {
                val output = ByteArrayOutputStream()
                check(bounded.compress(Bitmap.CompressFormat.PNG, 100, output))
                val png = output.toByteArray()
                check(png.size in 1..256 * 1024)
                val parts = Base64.encodeToString(png, Base64.NO_WRAP).chunked(24 * 1024)
                check(parts.size in 1..16)
                parts.forEachIndexed { index, value ->
                    sendStatus(2, Bundle().apply {
                        putString("sharedSpendFailureScreenshotPart", "$index/${parts.size}:$value")
                    })
                }
                diagnostic
                    .put("screenshotWidth", width)
                    .put("screenshotHeight", height)
                    .put("screenshotPngSha256", sha256(png))
            } finally {
                if (bounded !== source) bounded.recycle()
                source.recycle()
            }
        }
        return diagnostic
    }

    private fun awaitSharedSpendHome(expectedHeading: String? = null) {
        awaitFlutterScreen(FlutterScreenId.HOME)
        if (expectedHeading != null) awaitFlutter(expectedHeading)
        if (restoreEntryPath) revealFlutter("Connect a wallet app")
        awaitFlutterActions(FlutterControlId.ACTION_SCAN_REQUEST, FlutterControlId.HOME_CONNECT_WALLET)
        await {
            val activity = currentActivity ?: error("Missing owned app activity")
            val runtime = activity.sharedSpendRuntimeDiagnostic()
            activity.lastInventoryState == VaultInventoryState.LOCKED &&
                !activity.nativeVault.isBusy &&
                runtime.getInt("ownerCount") == 0 &&
                !runtime.getBoolean("cleanupFault")
        }
        mainNow {
            val activity = currentActivity ?: error("Missing owned app activity")
            val runtime = activity.sharedSpendRuntimeDiagnostic()
            check(activity.lastInventoryState == VaultInventoryState.LOCKED)
            check(!activity.nativeVault.isBusy)
            check(runtime.getInt("ownerCount") == 0)
            check(!runtime.getBoolean("cleanupFault"))
        }
        selectFixtureNetworkAfterWalletReady()
    }

    private fun awaitSigningRoundHome(expectedOwners: Int = 1) {
        awaitFlutterScreen(FlutterScreenId.HOME)
        awaitFlutterActions(FlutterControlId.ACTION_SCAN_REQUEST, FlutterControlId.HOME_CONNECT_WALLET)
        await {
            val activity = currentActivity ?: error("Missing owned app activity")
            activity.lastInventoryState == VaultInventoryState.LOCKED &&
                !activity.nativeVault.isBusy &&
                activity.sharedSpendRuntimeDiagnostic().getInt("ownerCount") == expectedOwners &&
                !activity.unifiedRuntimeDiagnostic().getBoolean("ownerPresent") &&
                !activity.unifiedRuntimeDiagnostic().getBoolean("passivePresent")
        }
        mainNow {
            val activity = currentActivity ?: error("Missing owned app activity")
            check(activity.lastInventoryState == VaultInventoryState.LOCKED)
            check(!activity.nativeVault.isBusy)
            check(activity.sharedSpendRuntimeDiagnostic().getInt("ownerCount") == expectedOwners)
            check(!activity.unifiedRuntimeDiagnostic().getBoolean("ownerPresent"))
            check(!activity.unifiedRuntimeDiagnostic().getBoolean("passivePresent"))
            check(!activity.unifiedRuntimeDiagnostic().getBoolean("addressOwnerPresent"))
            val capture = activity.previewHandoffRuntimeDiagnostic()
            check(capture.getBoolean("syntheticCaptureResourcesReleased"))
            check(!capture.getBoolean("activeCapture"))
            check(capture.getBoolean("allReleased"))
        }
    }

    private fun awaitFlutterActions(vararg ids: FlutterControlRole) {
        repeat(300) {
            if (ids.all { flutterNode(it, action = true) != null }) return
            Thread.sleep(50)
        }
        val missing = ids.filter { flutterNode(it, action = true) == null }
        stage = "$stage / missingActions=${missing.joinToString(",") { it.value }}"
        error("Flutter action deadline exceeded")
    }

    private fun awaitLockedHome() {
        await {
            val activity = currentActivity ?: error("Missing owned app activity")
            activity.lastInventoryState == VaultInventoryState.LOCKED && !activity.nativeVault.isBusy
        }
        awaitFlutterScreen(FlutterScreenId.HOME)
        revealFlutter("Scan request")
        selectFixtureNetworkAfterWalletReady()
    }

    private fun verifyPassphraseImeReachability(activity: E2EMainActivity, report: Bundle) {
        stage = "Native passphrase keyboard reachability"
        mainNow {
            val overlay = descendants(activity.window.decorView)
                .filterIsInstance<AndroidPassphraseOverlay>()
                .single()
            val inputs = passphraseInputs(overlay)
            checkPassphraseInputPrivacy(inputs)
            val first = inputs.first()
            check(first.requestFocus())
            val input = activity.getSystemService(android.view.inputmethod.InputMethodManager::class.java)
            check(input.showSoftInput(first, android.view.inputmethod.InputMethodManager.SHOW_IMPLICIT))
        }
        await {
            androidx.core.view.ViewCompat.getRootWindowInsets(activity.window.decorView)
                ?.isVisible(androidx.core.view.WindowInsetsCompat.Type.ime()) == true
        }

        val configuration = activity.resources.configuration
        val rootInsets = checkNotNull(
            androidx.core.view.ViewCompat.getRootWindowInsets(activity.window.decorView),
        )
        val evidence = org.json.JSONObject()
            .put("screenWidthDp", configuration.screenWidthDp)
            .put("screenHeightDp", configuration.screenHeightDp)
            .put("fontScale", configuration.fontScale.toDouble())
            .put("imeVisible", rootInsets.isVisible(androidx.core.view.WindowInsetsCompat.Type.ime()))
            .put("imeBottomPx", rootInsets.getInsets(androidx.core.view.WindowInsetsCompat.Type.ime()).bottom)
            .put(
                "defaultInputMethod",
                android.provider.Settings.Secure.getString(
                    activity.contentResolver,
                    android.provider.Settings.Secure.DEFAULT_INPUT_METHOD,
                ),
            )
            .put(
                "nightMode",
                configuration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK,
            )
        val controls = listOf(
            R.id.vault_native_passphrase_cancel to "Cancel",
            R.id.vault_native_passphrase_input to "Passphrase",
            R.id.vault_native_passphrase_confirmation to "Confirm passphrase",
            R.id.vault_native_passphrase_open to "Open wallet",
        )
        var allReachable = true
        controls.forEach { (id, expectedLabel) ->
            val targetEvidence = mainNowResult {
                val overlay = descendants(activity.window.decorView)
                    .filterIsInstance<AndroidPassphraseOverlay>()
                    .single()
                val target = descendants(overlay).single { it.id == id }
                when (target) {
                    is android.widget.EditText -> check(
                        target.contentDescription.toString() == expectedLabel,
                    )
                    is android.widget.Button -> check(target.text.toString() == expectedLabel)
                    is android.widget.ImageButton -> check(target.contentDescription.toString() == expectedLabel)
                    else -> error("Unexpected passphrase control type for $id")
                }
                if (target is android.widget.EditText) check(target.requestFocus())
                target.requestRectangleOnScreen(android.graphics.Rect(0, 0, target.width, target.height), true)
                activity.window.decorView.requestLayout()
                target
            }
            waitForIdleSync()
            Thread.sleep(150)
            val item = mainNowResult {
                val visibleFrame = android.graphics.Rect().also(activity.window.decorView::getWindowVisibleDisplayFrame)
                val targetBounds = android.graphics.Rect()
                val globallyVisible = targetEvidence.getGlobalVisibleRect(targetBounds)
                val reachable = globallyVisible && targetEvidence.isShown && targetEvidence.isEnabled &&
                    targetBounds.left >= visibleFrame.left && targetBounds.right <= visibleFrame.right &&
                    targetBounds.top >= visibleFrame.top && targetBounds.bottom <= visibleFrame.bottom
                org.json.JSONObject()
                    .put("visibleFrame", "${visibleFrame.left},${visibleFrame.top},${visibleFrame.right},${visibleFrame.bottom}")
                    .put("bounds", "${targetBounds.left},${targetBounds.top},${targetBounds.right},${targetBounds.bottom}")
                    .put("shown", targetEvidence.isShown)
                    .put("enabled", targetEvidence.isEnabled)
                    .put("reachable", reachable)
            }
            evidence.put(expectedLabel, item)
            if (!item.getBoolean("reachable")) allReachable = false
        }
        report.putString("passphraseImeGeometry", evidence.toString())
        sendStatus(2, Bundle().apply { putString("passphraseImeGeometry", evidence.toString()) })
        captureNativeFile(activity, report, "passphraseImePng")
        check(allReachable) { "Passphrase controls are not all reachable above the IME: $evidence" }
        mainNow {
            activity.getSystemService(android.view.inputmethod.InputMethodManager::class.java)
                .hideSoftInputFromWindow(activity.window.decorView.windowToken, 0)
            activity.window.decorView.clearFocus()
        }
    }

    private fun captureNativeFile(activity: Activity, report: Bundle, key: String) {
        mainNow {
            val view = activity.window.decorView
            val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
            try {
                view.draw(android.graphics.Canvas(bitmap))
                val file = java.io.File(activity.filesDir, "native-$key.png")
                java.io.FileOutputStream(file).use { output ->
                    check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, output))
                }
                report.putString(key, file.absolutePath)
            } finally {
                bitmap.recycle()
            }
        }
    }

    private fun runPolishCatalog(profile: String, report: Bundle) {
        check(targetContext.packageName == "com.chainapsis.seal.e2e")
        polishAppearance?.let { AppAppearance.write(targetContext, it) }
        val fileProfile = polishAppearance?.let { "${it.wire}-$profile" } ?: profile
        val activity = startActivitySync(fixtureIntent().addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()
        val directory = java.io.File(activity.filesDir, "polish-catalog").apply { mkdirs() }
        val metrics = JSONArray()
        val backupFailureCapture = polishCaptureIds?.singleOrNull()?.takeIf {
            it in setOf("create-confirm-mismatch", "create-confirm-exhausted", "create-confirm-fresh-start")
        }
        val authenticationLockedCapture = polishCaptureIds == setOf("create-authentication-locked")
        check(!authenticationLockedCapture || (polishReleased2075 && polishNativeFollowup &&
            polishAppearance == null && !polishNativeEntryOnly))
        var creationFromFlutter = false
        var catalogSettingsOpen = false
        val serif = activity.assets.open("flutter_assets/assets/fonts/YoungSerif-Regular.ttf").use { it.readBytes() }
        val serifHash = java.security.MessageDigest.getInstance("SHA-256").digest(serif).joinToString("") { "%02x".format(it) }
        check(serif.size == 106608 && serifHash == "42bb2602364b28569fdce5eeb6ab3d81cf8090ba81b211f1229ed69f33155523")
        // Capture-only supplement: preserve FLAG_SECURE and the existing public
        // fixture checks. System screenshots may redact the app; keep their raw
        // pixels separately from the native View.draw layer and report IME bounds.
        fun catalogImeVisible() = mainNowResult {
            activity.window.decorView.rootWindowInsets?.isVisible(android.view.WindowInsets.Type.ime()) == true
        }
        fun hideCatalogIme() {
            mainNow {
                val imm = activity.getSystemService(android.content.Context.INPUT_METHOD_SERVICE)
                    as android.view.inputmethod.InputMethodManager
                imm.hideSoftInputFromWindow(activity.window.decorView.windowToken, 0)
            }
            val deadline = SystemClock.uptimeMillis() + 3000
            while (catalogImeVisible() && SystemClock.uptimeMillis() < deadline) Thread.sleep(25)
            waitForIdleSync()
        }
        fun recordCatalogIme(id: String, focusObservation: JSONObject? = null) {
            val observation = focusObservation ?: JSONObject()
            observation.put("requested", true)
            if (focusObservation == null) metrics.getJSONObject(metrics.length() - 1).put("keyboard", observation)
            val focusAt = SystemClock.uptimeMillis()
            val editor = mainNowResult {
                val focused = activity.window.decorView.findFocus() as? EditText
                focused?.takeIf { it.isShown && it.isEnabled } ?: descendants(activity.window.decorView)
                    .filterIsInstance<EditText>().firstOrNull { it.isShown && it.isEnabled }
            }
            if (editor == null) {
                observation.put("available", false).put("reason", "No enabled visible editor; keyboard is dismissed by the product state")
                return
            }
            mainNow {
                editor.requestFocus()
                val imm = activity.getSystemService(android.content.Context.INPUT_METHOD_SERVICE)
                    as android.view.inputmethod.InputMethodManager
                imm.showSoftInput(editor, android.view.inputmethod.InputMethodManager.SHOW_IMPLICIT)
            }
            val deadline = SystemClock.uptimeMillis() + 5000
            while (!catalogImeVisible() && SystemClock.uptimeMillis() < deadline) Thread.sleep(25)
            waitForIdleSync()
            if (focusObservation == null) Thread.sleep(300)
            observation.put("focus_request_uptime_ms", focusAt)
                .put("observation_uptime_ms", SystemClock.uptimeMillis())
                .put("manual_scroll_before_capture", focusObservation == null)
            if (!catalogImeVisible()) {
                observation.put("available", false).put("reason", "Actual system IME did not become visible")
                return
            }
            observation.put("available", true).put("actual_system_ime", true).put("flag_secure_preserved", true)
            val scroll = mainNowResult { descendants(activity.window.decorView).filterIsInstance<android.widget.ScrollView>().firstOrNull() }
            val original = mainNowResult { scroll?.scrollY ?: 0 }
            val bottom = mainNowResult { maxOf(0, (scroll?.getChildAt(0)?.height ?: 0) - (scroll?.height ?: 0)) }
            val step = mainNowResult { maxOf(1, (scroll?.height ?: activity.window.decorView.height) - 96) }
            val pages = if (focusObservation != null) 1 else (1 + (bottom + step - 1) / step).coerceIn(1, 32)
            val captures = JSONArray()
            observation.put("captures", captures).put("segments", pages)
            try {
                repeat(pages) { page ->
                    val phase = if (focusObservation != null) "focus-immediate-keyboard" else "keyboard"
                    val name = "polish-android-$id-$fileProfile-$phase-s${page + 1}"
                    if (focusObservation == null) mainNow { scroll?.scrollTo(0, minOf(bottom, page * step)) }
                    waitForIdleSync()
                    val item = mainNowResult {
                        val view = activity.window.decorView
                        check(view.rootWindowInsets.isVisible(android.view.WindowInsets.Type.ime()))
                        check(activity.window.attributes.flags and android.view.WindowManager.LayoutParams.FLAG_SECURE != 0)
                        val location = IntArray(2).also(view::getLocationOnScreen)
                        val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
                        try {
                            view.draw(android.graphics.Canvas(bitmap))
                            java.io.FileOutputStream(java.io.File(directory, "$name-view.png")).use {
                                check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it))
                            }
                        } finally { bitmap.recycle() }
                        JSONObject().put("segment", page + 1).put("view_image", "$name-view.png")
                            .put("view_x_px", location[0]).put("view_y_px", location[1])
                            .put("view_width_px", view.width).put("view_height_px", view.height)
                            .put("ime_bottom_px", view.rootWindowInsets.getInsets(android.view.WindowInsets.Type.ime()).bottom)
                            .put("scroll_y_px", scroll?.scrollY ?: 0)
                            .put("input_focused", editor.hasFocus())
                            .put("input_bounds_px", JSONObject().apply {
                                val origin = IntArray(2).also(editor::getLocationOnScreen)
                                put("x", origin[0]); put("y", origin[1]); put("width", editor.width); put("height", editor.height)
                            })
                            .put("input_visible_bounds_px", JSONObject().apply {
                                val visible = android.graphics.Rect()
                                put("visible", editor.getGlobalVisibleRect(visible))
                                put("left", visible.left); put("top", visible.top); put("right", visible.right); put("bottom", visible.bottom)
                            })
                    }
                    val system = uiAutomation.takeScreenshot()
                    if (system != null) {
                        try {
                            java.io.FileOutputStream(java.io.File(directory, "$name-system.png")).use {
                                check(system.compress(Bitmap.CompressFormat.PNG, 100, it))
                            }
                            item.put("system_image", "$name-system.png").put("system_width_px", system.width)
                                .put("system_height_px", system.height)
                        } finally { system.recycle() }
                    } else item.put("system_capture_unavailable", true)
                    if (polishHostCapture) {
                        val hostName = "$name-host.png"
                        val acknowledgement = java.io.File(directory, "$hostName.done")
                        check(!acknowledgement.exists())
                        java.io.File(directory, "host-capture-request.json").writeText(
                            JSONObject().put("image_name", hostName).put("screen_id", id)
                                .put("profile", profile).put("public_fixture_only", true).toString())
                        val hostDeadline = SystemClock.uptimeMillis() + 15000
                        while (!acknowledgement.exists() && SystemClock.uptimeMillis() < hostDeadline) Thread.sleep(25)
                        check(acknowledgement.exists()) { "Owned emulator host screenshot acknowledgement missing" }
                        item.put("host_image", hostName).put("host_capture_method", "Owned emulator console display screenshot; secure flags unchanged")
                    }
                    captures.put(item)
                }
            } finally {
                if (focusObservation == null) {
                    mainNow { scroll?.scrollTo(0, original) }
                    hideCatalogIme()
                }
            }
        }
        fun record(id: String) {
            if (polishCaptureIds?.let { id !in it } == true) return
            if (polishNativeCorrections && id !in setOf("create-words", "create-confirm", "create-confirm-partial",
                    "dice-base-words", "dice-entry", "dice-before-minimum", "dice-minimum", "dice-biased", "dice-final-words",
                    "restore-entry", "restore-checksum-error", "restore-review", "restore-keep-current", "privacy-cover")) return
            if (polishNativeFollowup && !polishReleased2075 && id !in setOf("create-words", "create-confirm", "create-confirm-partial", "create-confirm-done", "create-save", "create-protecting", "passphrase-space",
                    "dice-base-words", "dice-entry", "dice-before-minimum", "dice-minimum", "dice-biased", "dice-final-words",
                    "restore-entry", "restore-checksum-error", "restore-review", "restore-keep-current", "restore-keep-current-suggestions", "restore-protecting",
                    "phrase-unlock", "recovery-words", "remove-native-confirmation", "remove-native-acknowledged",
                    "remove-native-pending", "passphrase-empty-error", "privacy-cover")) return
            if (polishChangedWords && id !in setOf("create-words", "create-confirm", "create-save", "dice-base-words", "recovery-words")) return
            if (polishAppearance != null && id !in setOf("restore-entry", "restore-invalid", "passphrase-entry", "recovery-words", "remove-native-confirmation")) return
            stage = "native catalog $profile $id"
            // Observe initial focused input before the ordinary no-IME/full-scroll
            // capture changes either the keyboard or scroll position. This is
            // public capture evidence, not compositor frame-timing acceptance.
            val focusObservation = if (polishReleased2075 && profile.startsWith("dense-") &&
                id in setOf("create-confirm", "restore-entry")) JSONObject() else null
            focusObservation?.let { recordCatalogIme(id, it) }
            if (polishReleased2075) hideCatalogIme()
            waitForIdleSync()
            await {
                descendants(activity.window.decorView).filter {
                    it is AndroidRecoveryOverlay || it is AndroidPassphraseOverlay || it is AndroidPhraseOverlay || it is AndroidRetirementOverlay
                }.all { (it as ViewGroup).getChildAt(0)?.alpha == 1f }
            }
            Thread.sleep(100)
            mainNow {
                val view = activity.window.decorView
                val activityIdentity = System.identityHashCode(activity)
                val gate = AndroidVaultStorageGate.process
                val ownerBefore = Triple(activity.nativeVault.isBusy, gate.hasForeignOwner(null), gate.removalPending)
                val secureBefore = activity.window.attributes.flags and android.view.WindowManager.LayoutParams.FLAG_SECURE != 0
                val appearance = polishAppearance
                val appearanceMetrics = JSONObject()
                if (appearance != null) {
                    check(secureBefore)
                    val overlays = descendants(view).filter { it is AndroidRecoveryOverlay || it is AndroidPassphraseOverlay ||
                        it is AndroidPhraseOverlay || it is AndroidRetirementOverlay }.toList()
                    check(overlays.isNotEmpty())
                    val osMode = activity.resources.configuration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK
                    check(osMode == if (profile.endsWith("dark")) android.content.res.Configuration.UI_MODE_NIGHT_YES else
                        android.content.res.Configuration.UI_MODE_NIGHT_NO)
                    val expectedDark = AppAppearance.isDark(activity, appearance)
                    val contexts = JSONArray()
                    overlays.forEach { overlay ->
                        val dark = overlay.context.resources.configuration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK ==
                            android.content.res.Configuration.UI_MODE_NIGHT_YES
                        check(dark == expectedDark) { "Scoped native palette differs from acknowledged theme" }
                        val background = overlay.background as android.graphics.drawable.ColorDrawable
                        check(android.graphics.Color.alpha(background.color) == 255 && overlay.alpha == 1f)
                        contexts.put(JSONObject().put("overlay", overlay.javaClass.simpleName).put("dark", dark)
                            .put("background_alpha", android.graphics.Color.alpha(background.color)).put("view_alpha", overlay.alpha.toDouble()))
                    }
                    appearanceMetrics.put("theme", appearance.wire).put("os_night_mode",
                        activity.resources.configuration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK)
                        .put("contexts", contexts).put("activity_identity", activityIdentity)
                        .put("flag_secure", true).put("owner_before", JSONArray(listOf(ownerBefore.first, ownerBefore.second, ownerBefore.third)))
                }
                val words = descendants(view).filterIsInstance<NativeSecretWordCell>().map {
                    it.createAccessibilityNodeInfo().text?.toString()
                }.toList()
                val publicPhrases = listOf(List(23) { "abandon" } + "art", PublicDiceRecoveryNative.BASE_WORDS.split(' '), PublicDiceRecoveryNative.RESULT_WORDS.split(' ')) +
                    (if (id == "restore-checksum-error") listOf(List(24) { "abandon" }) else emptyList())
                check(words.isEmpty() || publicPhrases.any { phrase -> words.withIndex().all {
                    it.value.isNullOrEmpty() || it.index < phrase.size && it.value == phrase[it.index]
                } }) { "Non-public recovery-word screenshot refused" }
                if (appearance != null && (id == "recovery-words" || words.any { !it.isNullOrEmpty() })) {
                    val ownerAfter = Triple(activity.nativeVault.isBusy, gate.hasForeignOwner(null), gate.removalPending)
                    check(ownerBefore == ownerAfter)
                    check(System.identityHashCode(activity) == activityIdentity &&
                        activity.window.attributes.flags and android.view.WindowManager.LayoutParams.FLAG_SECURE != 0)
                    appearanceMetrics.put("owner_after", JSONArray(listOf(ownerAfter.first, ownerAfter.second, ownerAfter.third)))
                        .put("same_activity", true)
                    metrics.put(JSONObject().put("screen_id", id).put("profile", profile)
                        .put("missing", "not captured for security: recovery words are visible")
                        .put("appearance", appearanceMetrics).put("rendered", false))
                    return@mainNow
                }
                val scroll = descendants(view).filterIsInstance<android.widget.ScrollView>().firstOrNull()
                val original = scroll?.scrollY ?: 0
                val bottom = maxOf(0, (scroll?.getChildAt(0)?.height ?: 0) - (scroll?.height ?: 0))
                val step = maxOf(1, (scroll?.height ?: view.height) - 96)
                val pages = (1 + (bottom + step - 1) / step).coerceIn(1, 32)
                val edgeSamples = JSONArray()
                try {
                    repeat(pages) { page ->
                        scroll?.scrollTo(0, minOf(bottom, page * step))
                        (scroll as? NativeEdgeFadeScrollView)?.let { fade ->
                            edgeSamples.put(JSONObject().put("segment", page + 1).put("scroll_y_px", fade.scrollY)
                                .put("top_fade", fade.showsTopFade).put("bottom_fade", fade.showsBottomFade)
                                .put("vertical_indicator", fade.isVerticalScrollBarEnabled)
                                .put("horizontal_indicator", fade.isHorizontalScrollBarEnabled))
                        }
                        val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
                        try {
                            view.draw(android.graphics.Canvas(bitmap))
                            java.io.FileOutputStream(java.io.File(directory, "polish-android-$id-$fileProfile-s${page + 1}.png")).use {
                                check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it))
                            }
                        } finally { bitmap.recycle() }
                    }
                } finally { scroll?.scrollTo(0, original) }
                if (appearance != null) {
                    check(System.identityHashCode(activity) == activityIdentity)
                    val ownerAfter = Triple(activity.nativeVault.isBusy, gate.hasForeignOwner(null), gate.removalPending)
                    check(ownerBefore == ownerAfter)
                    check(activity.window.attributes.flags and android.view.WindowManager.LayoutParams.FLAG_SECURE != 0)
                    appearanceMetrics.put("owner_after", JSONArray(listOf(ownerAfter.first, ownerAfter.second, ownerAfter.third)))
                        .put("same_activity", true).put("flag_secure_before_after", true)
                }
                val density = activity.resources.displayMetrics.density.toDouble()
                val insets = view.rootWindowInsets?.getInsets(android.view.WindowInsets.Type.systemBars())
                val headers = JSONArray()
                val chips = JSONArray()
                listOf(R.id.vault_native_recovery_keep_word, R.id.vault_native_recovery_suggestion_0,
                    R.id.vault_native_recovery_suggestion_1, R.id.vault_native_recovery_suggestion_2,
                    R.id.vault_native_recovery_suggestion_3, R.id.vault_native_recovery_suggestion_4).forEachIndexed { ordinal, resource ->
                    descendants(view).filterIsInstance<Button>().singleOrNull { it.id == resource && it.isShown }?.let { chip ->
                        chips.put(JSONObject().put("role", if (ordinal == 0) "keep-current" else "suggestion-$ordinal")
                            .put("width_px", chip.width).put("height_px", chip.height).put("font_px", chip.textSize.toDouble()))
                    }
                }
                descendants(view).filterIsInstance<TextView>().filter { it.isAccessibilityHeading }.forEach { title ->
                    check(title.autoSizeTextType == TextView.AUTO_SIZE_TEXT_TYPE_NONE)
                    val layout = title.layout
                    if (layout != null) repeat(layout.lineCount) { line -> check(layout.getEllipsisCount(line) == 0) }
                    val location = IntArray(2).also(title::getLocationInWindow)
                    headers.put(JSONObject().put("title", title.text.toString())
                        .put("window_x_px", location[0]).put("window_y_px", location[1])
                        .put("line_height_px", layout?.let { it.getLineBottom(0) - it.getLineTop(0) } ?: title.lineHeight)
                        .put("natural_font_line_height_px", title.lineHeight)
                        .put("font_px", title.textSize.toDouble()).put("max_lines", title.maxLines)
                        .put("line_count", title.lineCount).put("auto_size", title.autoSizeTextType)
                        .put("available_width_px", title.width).put("visible_height_px", title.height))
                }
                metrics.put(JSONObject().put("screen_id", id).put("profile", profile)
                    .put("width", view.width / density).put("height", view.height / density)
                    .put("pixel_width", view.width).put("pixel_height", view.height)
                    .put("safe_area_top", (insets?.top ?: 0) / density)
                    .put("safe_area_bottom", (insets?.bottom ?: 0) / density)
                    .put("pixel_ratio", density).put(if (appearance == null) "actual_body_text_scale" else "configured_font_scale", activity.resources.configuration.fontScale.toDouble())
                    .put("appearance", if (appearance != null) appearanceMetrics else null)
                    .put("scroll_content_height", (scroll?.getChildAt(0)?.height ?: 0) / density)
                    .put("scroll_viewport_height", (scroll?.height ?: 0) / density)
                    .put("segments", pages).put("keyboard_included", false).put("public_fixture_only", true)
                    .put("young_serif_asset_sha256", serifHash).put("young_serif_asset_bytes", serif.size)
                    .put("chip_geometry", chips)
                    .put("edge_samples", edgeSamples)
                    .put("header_geometry", headers))
            }
            focusObservation?.let { metrics.getJSONObject(metrics.length() - 1).put("focused_input_immediate", it) }
            if (polishReleased2075 && id in setOf("create-confirm", "create-confirm-partial", "create-confirm-done", "create-confirm-mismatch",
                    "restore-entry", "restore-prefix-unique", "restore-prefix-multiple", "restore-keep-current",
                    "restore-keep-current-suggestions", "passphrase-entry", "passphrase-masked", "passphrase-empty-error", "passphrase-space")) {
                recordCatalogIme(id)
            }
        }
        fun recovery() = descendants(activity.window.decorView).filterIsInstance<AndroidRecoveryOverlay>().singleOrNull()
        fun closeRecovery() {
            mainNow { recovery()?.close() }
            await { recovery() == null && !activity.nativeVault.isBusy }
        }
        if (polishNativeCoverOnly) {
            mainNow { MainActivity::class.java.getDeclaredMethod("coverReviewDisplay").apply { isAccessible = true }.invoke(activity) }
            record("privacy-cover")
            java.io.File(directory, "metrics-$fileProfile.json").writeText(metrics.toString(2))
            report.putString("polishCatalogDirectory", directory.absolutePath)
            report.putBoolean("publicFixtureOnly", true)
            report.putBoolean("osAuthenticationEstablished", false)
            finish(Activity.RESULT_OK, report)
            return
        }
        if (polishAppearance == null && !polishNativeEntryOnly && polishCaptureIds != setOf("passphrase-space")) {
            stage = "public native create screenshots"
            mainNow {
                val direct = DirectRecoveryNative { false }
                activity.recoveryNativeOverride = object : RecoveryNative by direct {
                    // Keep the native creation phase; replace only the display
                    // packet before any generated word can reach a screenshot.
                    override fun words(token: ByteArray) = ByteArray(52).also { it[51] = 102 }
                    private var checks = 0
                    override fun checkConfirmation(token: ByteArray, answers: ByteArray): Long {
                        if (authenticationLockedCapture) {
                            // Public visual fixture only; no Rust confirmation acceptance evidence.
                            check(answers.size == 6)
                            return 0L
                        }
                        if (backupFailureCapture == null) return direct.checkConfirmation(token, answers)
                        // Display-only public fixture, not a cryptographic check PASS.
                        // Real mismatch/budget/zeroization are covered by Rust/ABI tests.
                        check(answers.size == 6)
                        checks++
                        if (backupFailureCapture != "create-confirm-mismatch" && checks == 3) {
                            check(direct.abort(token) == 0)
                            return 25L shl 32
                        }
                        check(checks in 1..2)
                        return (24L shl 32) or (3 - checks).toLong()
                    }
                }
                activity.recoveryResult = null
            }
            // Protected handoff requires the real Dart private-operation owner.
            launchFlutterCreation(activity)
            creationFromFlutter = true
            await { recovery() != null }
            record("create-words")
            click(activity, R.id.vault_native_recovery_primary)
            await { recovery() != null && descendants(recovery()!!).filterIsInstance<TextView>()
                .any { it.text.toString().startsWith("Enter word ") } }
            record("create-confirm")
            if (polishChangedWords || polishNativeFollowup) {
                if (polishNativeFollowup) {
                    enterWord(activity, "abandon")
                    record("create-confirm-partial")
                }
                repeat(if (polishNativeFollowup) 2 else 3) { enterWord(activity, "abandon") }
                mainNow {
                    val confirm = recovery()!!.findViewById<Button>(R.id.vault_native_recovery_primary)
                    check(confirm.isEnabled && confirm.text.toString() == "Confirm backup")
                    check(!recoveryWordInput(recovery()!!).isEnabled)
                    check(recoveryWordInput(recovery()!!).visibility == View.GONE)
                    check(descendants(recovery()!!).filterIsInstance<android.widget.HorizontalScrollView>()
                        .single().visibility == View.GONE)
                    check(descendants(recovery()!!).filterIsInstance<TextView>().none { it.text == "Backup confirmed" })
                    val session = AndroidRecoveryOverlay::class.java.getDeclaredField("session")
                        .apply { isAccessible = true }.get(recovery()!!) as AndroidRecoverySession
                    check(session.mode == AndroidRecoverySession.Mode.CREATE &&
                        session.phase == AndroidRecoverySession.Phase.CONFIRMING && session.answerCount == 3)
                }
                if (polishCaptureIds?.contains("create-confirm-done") == true) {
                    await {
                        val insets = activity.window.decorView.rootWindowInsets
                        stage = "confirm done inset settling: ime=${insets?.isVisible(android.view.WindowInsets.Type.ime())}" +
                            " bottom=${insets?.getInsets(android.view.WindowInsets.Type.ime())?.bottom}" +
                            " bars=${insets?.getInsets(android.view.WindowInsets.Type.systemBars())?.bottom}" +
                            " padding=${recovery()?.paddingBottom} layout=${recovery()?.isLayoutRequested}"
                        insets != null && !insets.isVisible(android.view.WindowInsets.Type.ime()) &&
                            insets.getInsets(android.view.WindowInsets.Type.ime()).bottom == 0 &&
                            recovery()?.let { !it.isLayoutRequested && it.paddingBottom <=
                                insets.getInsets(android.view.WindowInsets.Type.systemBars()).bottom } == true
                    }
                }
                record("create-confirm-done")
                if (polishCaptureIds?.contains("create-confirm-done") == true) {
                    metrics.getJSONObject(metrics.length() - 1).put("recovery_mode", "CREATE")
                        .put("recovery_phase", "CONFIRMING").put("answer_count", 3)
                        .put("explicit_confirmation_pending", true)
                }
                if (polishCaptureIds == setOf("create-confirm-done")) {
                    closeRecovery()
                    awaitFlutter("Vault setup cancelled.")
                    awaitFlutterActions(FlutterControlId.SETUP_CREATE)
                    java.io.File(directory, "metrics-$fileProfile.json").writeText(metrics.toString(2))
                    report.putString("polishCatalogDirectory", directory.absolutePath)
                    report.putBoolean("publicFixtureOnly", true)
                    report.putBoolean("osAuthenticationEstablished", false)
                    finish(Activity.RESULT_OK, report)
                    return
                }
                if (authenticationLockedCapture) {
                    mainNow {
                        val overlay = checkNotNull(recovery())
                        val session = AndroidRecoveryOverlay::class.java.getDeclaredField("session")
                            .apply { isAccessible = true }.get(overlay) as AndroidRecoverySession
                        check(!activity.nativeVault.isBusy && activity.testAuth.snapshot().length() == 0)
                        check(session.checkConfirmation() == AndroidRecoverySession.BackupCheck.MATCHED)
                        // Reuse the view-only authenticationFailure fixture from
                        // RecoveryInputPresentationTest. No coordinator admission:
                        // erase the real ephemeral draft before clearing its local token.
                        check(session.commit({ token, _ ->
                            check(checkNotNull(activity.recoveryNativeOverride).abort(token) == 0)
                            true
                        }, { false }))
                        val retry: () -> Boolean = { false }
                        AndroidRecoveryOverlay::class.java.declaredMethods
                            .single { it.name == "authenticationRetry" }.apply { isAccessible = true }
                            .invoke(overlay, VaultFailureCode.AUTHENTICATION_LOCKED, retry)
                        check(session.phase == AndroidRecoverySession.Phase.COMMITTING)
                        check(descendants(overlay).none { it is NativeSecretWordCell || it is android.widget.EditText })
                        check(descendants(overlay).filterIsInstance<TextView>().any {
                            it.text.toString() == activity.getString(R.string.native_auth_locked)
                        })
                        check(!activity.nativeVault.isBusy && activity.testAuth.snapshot().length() == 0)
                        check(activity.testAuth.dialog?.isShowing != true)
                    }
                    record("create-authentication-locked")
                    check(metrics.length() == 1)
                    metrics.getJSONObject(0)
                        .put("authentication_result_source", "capture_only_public_fixture_mock")
                        .put("authentication_failure", "AUTHENTICATION_LOCKED")
                        .put("real_rust_confirmation_established", false)
                        .put("os_lockout_established", false)
                        .put("os_authentication_exercised", false)
                        .put("protected_custody_exercised", false)
                        .put("ephemeral_native_draft_aborted", true)
                    closeRecovery()
                    awaitFlutterActions(FlutterControlId.SETUP_CREATE)
                    java.io.File(directory, "metrics-$fileProfile.json").writeText(metrics.toString(2))
                    report.putString("polishCatalogDirectory", directory.absolutePath)
                    report.putBoolean("publicFixtureOnly", true)
                    report.putBoolean("osAuthenticationEstablished", false)
                    report.putBoolean("osLockoutEstablished", false)
                    finish(Activity.RESULT_OK, report)
                    return
                }
                if (backupFailureCapture != null) {
                    val attempts = if (backupFailureCapture == "create-confirm-mismatch") 1 else 3
                    repeat(attempts) { attempt ->
                        if (attempt > 0) repeat(3) { enterWord(activity, "abandon") }
                        click(activity, R.id.vault_native_recovery_primary)
                        await {
                            val current = recovery() ?: return@await false
                            val session = AndroidRecoveryOverlay::class.java.getDeclaredField("session")
                                .apply { isAccessible = true }.get(current) as AndroidRecoverySession
                            if (attempt == 2) session.phase == AndroidRecoverySession.Phase.EXHAUSTED
                            else session.phase == AndroidRecoverySession.Phase.CONFIRMING && session.answerCount == 0
                        }
                    }
                    if (backupFailureCapture == "create-confirm-fresh-start") {
                        click(activity, R.id.vault_native_recovery_primary)
                        await {
                            val current = recovery() ?: return@await false
                            val session = AndroidRecoveryOverlay::class.java.getDeclaredField("session")
                                .apply { isAccessible = true }.get(current) as AndroidRecoverySession
                            session.phase == AndroidRecoverySession.Phase.REVEALING &&
                                session.selectedCount == 24 && session.answerCount == 0 &&
                                !session.confirmationMatched && session.wordIndex(0) == 0 && session.wordIndex(23) == 102
                        }
                    }
                    record(backupFailureCapture)
                    metrics.getJSONObject(metrics.length() - 1)
                        .put("confirmation_result_source", "capture_only_public_fixture_mock")
                        .put("real_rust_confirmation_established", false)
                        .put("attempts_presented", attempts)
                        .put("fresh_draft_started", backupFailureCapture == "create-confirm-fresh-start")
                    closeRecovery()
                    awaitFlutterActions(FlutterControlId.SETUP_CREATE)
                    java.io.File(directory, "metrics-$fileProfile.json").writeText(metrics.toString(2))
                    report.putString("polishCatalogDirectory", directory.absolutePath)
                    report.putBoolean("publicFixtureOnly", true)
                    report.putBoolean("osAuthenticationEstablished", false)
                    finish(Activity.RESULT_OK, report)
                    return
                }
                click(activity, R.id.vault_native_recovery_primary)
                await { descendants(recovery()!!).filterIsInstance<TextView>().any { it.text.toString() == "Backup confirmed" } }
                mainNow {
                    val labels = descendants(recovery()!!).filterIsInstance<Button>().map { it.text.toString() }.toList()
                    check("Save wallet" in labels && "Confirm backup" !in labels)
                }
                record("create-save")
                if (polishCaptureIds?.contains("create-protecting") == true) {
                    val session = mainNowResult {
                        AndroidRecoveryOverlay::class.java.getDeclaredField("session")
                            .apply { isAccessible = true }.get(recovery()!!) as AndroidRecoverySession
                    }
                    mainNow { check(session.mode == AndroidRecoverySession.Mode.CREATE) }
                    click(activity, R.id.vault_native_recovery_primary)
                    await { activity.testAuth.dialog?.isShowing == true }
                    mainNow {
                        check(session.phase == AndroidRecoverySession.Phase.COMMITTING)
                        check(activity.nativeVault.isBusy && activity.recoveryResult == null)
                        val events = activity.testAuth.snapshot()
                        check(events.length() == 1 && events.getJSONObject(0).getString("event") == "presented")
                    }
                    record("create-protecting")
                    metrics.getJSONObject(metrics.length() - 1)
                        .put("recovery_mode", session.mode.name)
                        .put("recovery_phase", session.phase.name)
                        .put("authentication_boundary", "synthetic_prompt_pending_before_authorization")
                        .put("authentication_prompt_pixels_included", false)
                        .put("protected_commit_completed", false)
                        .put("public_display_adapter", "existing_words_only_override_no_generated_words_captured")
                    closeRecovery()
                    awaitFlutterActions(FlutterControlId.SETUP_CREATE)
                    mainNow {
                        check(session.phase == AndroidRecoverySession.Phase.CLOSED)
                        check(activity.testAuth.dialog == null)
                        check(activity.lastInventoryState == VaultInventoryState.EMPTY)
                        check(!activity.nativeVault.isBusy)
                        check(!AndroidVaultStorageGate.process.hasForeignOwner(null))
                        check(!AndroidVaultStorageGate.process.removalPending)
                    }
                    metrics.getJSONObject(metrics.length() - 1).put("cancelled_cleanup_passed", true)
                    java.io.File(directory, "metrics-$fileProfile.json").writeText(metrics.toString(2))
                    report.putString("polishCatalogDirectory", directory.absolutePath)
                    report.putBoolean("publicFixtureOnly", true)
                    report.putBoolean("osAuthenticationEstablished", false)
                    finish(Activity.RESULT_OK, report)
                    return
                }
            }
            closeRecovery()
            awaitFlutter("Vault setup cancelled.")
            awaitFlutterActions(FlutterControlId.SETUP_CREATE)
            if (polishChangedWords || polishNativeFollowup) {
                mainNow { activity.recoveryNativeOverride = PublicDiceRecoveryNative(); activity.beginCreateDice() }
                await { recovery() != null }
                record("dice-base-words")
                if (polishNativeFollowup) {
                    click(activity, R.id.vault_native_recovery_primary)
                    record("dice-entry")
                    fun roll(face: Int) = mainNow {
                        descendants(recovery()!!).filterIsInstance<Button>().single {
                            it.id == R.id.vault_native_recovery_dice_face && it.text.toString() == face.toString()
                        }.performClick()
                    }
                    PublicDiceRecoveryNative.PUBLIC_DICE_ROLLS.dropLast(1).forEach { roll(it.digitToInt()) }
                    mainNow { check(!recovery()!!.findViewById<Button>(R.id.vault_native_recovery_dice_finish).isEnabled) }
                    record("dice-before-minimum")
                    roll(PublicDiceRecoveryNative.PUBLIC_DICE_ROLLS.last().digitToInt())
                    mainNow { check(recovery()!!.findViewById<Button>(R.id.vault_native_recovery_dice_finish).isEnabled) }
                    record("dice-minimum")
                    click(activity, R.id.vault_native_recovery_dice_finish)
                    record("dice-final-words")
                    closeRecovery()
                    mainNow { activity.recoveryNativeOverride = PublicDiceRecoveryNative(biasedPublicFixture = true); activity.beginCreateDice() }
                    await { recovery() != null }
                    click(activity, R.id.vault_native_recovery_primary)
                    repeat(50) { roll(1) }
                    click(activity, R.id.vault_native_recovery_dice_finish)
                    record("dice-biased")
                }
                closeRecovery()
            }
        }
        mainNow { activity.recoveryNativeOverride = null; activity.recoveryResult = null }
        if (creationFromFlutter) launchFlutterRestorationFromPreparation(activity)
        else verifyAppNavigation(activity)
        await { recovery() != null }
        record("restore-entry")
        mainNow {
            recoveryWordInput(recovery()!!).apply {
                setText("notaword"); onEditorAction(android.view.inputmethod.EditorInfo.IME_ACTION_DONE)
            }
        }
        record("restore-invalid")
        repeat(3) { enterWord(activity, "abandon") }; record("restore-partial")
        if (polishNativeEntryOnly || polishReleased2075) {
            mainNow { recoveryWordInput(recovery()!!).setText("cab") }
            record("restore-prefix-multiple")
            mainNow { recoveryWordInput(recovery()!!).setText("abando") }
            record("restore-prefix-unique")
            mainNow { recoveryWordInput(recovery()!!).setText("") }
        }
        repeat(21) { enterWord(activity, "abandon") }
        click(activity, R.id.vault_native_recovery_primary); record("restore-checksum-error")
        mainNow { descendants(recovery()!!).filterIsInstance<NativeSecretWordCell>().last().performClick() }
        enterWord(activity, "art"); record("restore-review")
        if (polishNativeFollowup) {
            mainNow { descendants(recovery()!!).filterIsInstance<NativeSecretWordCell>().first().performClick() }
            record("restore-keep-current")
            mainNow { recoveryWordInput(recovery()!!).apply { setText("ab"); setSelection(text.length) } }
            record("restore-keep-current-suggestions")
            click(activity, R.id.vault_native_recovery_keep_word)
        }
        stage = "native catalog $profile restore submit"
        click(activity, R.id.vault_native_recovery_primary); record("restore-protecting")
        stage = "native catalog $profile restore authorization"
        try {
            allow(activity)
        } catch (failure: Throwable) {
            runCatching {
                val original = activity.recoveryResult?.exceptionOrNull()
                report.putString("catalogRestoreFailure", JSONObject()
                    .put("schema", "vizor.native-catalog-public-restore-diagnostic.v1")
                    .put("authorizationDialogShowing", activity.testAuth.dialog?.isShowing == true)
                    .put("vaultBusy", activity.nativeVault.isBusy)
                    .put("completionCode", (original as? VaultFailure)?.code?.name)
                    .put("completionOrigin", JSONArray(original?.stackTrace?.take(8)?.map {
                        "${it.className}.${it.methodName}:${it.lineNumber}"
                    } ?: emptyList<String>()))
                    .put("publicFixtureOnly", true).toString())
            }
            throw failure
        }
        awaitLockedHome()
        check(recovery() == null && !activity.nativeVault.isBusy)
        if (!polishNativeEntryOnly && polishCaptureIds != setOf("passphrase-space")) {
            openFlutterSettings()
            catalogSettingsOpen = true
            revealFlutter("View recovery words")
            clickFlutter(FlutterControlId.PHRASE_ENTRY)
            awaitFlutterActions(FlutterControlId.PHRASE_APPROVE)
            activateFlutterAssistive(FlutterControlId.PHRASE_APPROVE)
            await { descendants(activity.window.decorView).any { it is AndroidPhraseOverlay } }
            if (polishNativeFollowup) record("phrase-unlock")
            allow(activity)
            await { descendants(activity.window.decorView).filterIsInstance<NativeSecretWordCell>().count() == 24 }
            record("recovery-words")
            click(activity, R.id.vault_native_phrase_done)
            awaitFlutterScreen(FlutterScreenId.SETTINGS)
            await { !activity.nativeVault.isBusy && descendants(activity.window.decorView).none { it is AndroidPhraseOverlay } }
            revealFlutter("View recovery words")
        }
        if (!polishChangedWords) {
            if (!catalogSettingsOpen) openFlutterSettings()
            catalogSettingsOpen = true
            revealFlutter("Open a passphrase wallet")
            clickFlutter(FlutterControlId.PASSPHRASE_ENTRY)
            await { descendants(activity.window.decorView).any { it is AndroidPassphraseOverlay } }
            if (polishCaptureIds == setOf("passphrase-space")) {
                mainNow {
                    val overlay = descendants(activity.window.decorView).filterIsInstance<AndroidPassphraseOverlay>().single()
                    passphraseInputs(overlay).forEach { it.setText("public fixture\u00a0\u3000") }
                    check(overlay.findViewWithTag<View>(R.string.native_passphrase_space_warning).isShown)
                    overlay.findViewById<Button>(R.id.vault_native_passphrase_open).let { check(it.isEnabled) }
                }
                record("passphrase-space")
                click(activity, R.id.vault_native_passphrase_open)
                await { activity.testAuth.dialog?.isShowing == true }
                mainNow {
                    val overlay = descendants(activity.window.decorView).filterIsInstance<AndroidPassphraseOverlay>().single()
                    check(overlay.findViewWithTag<View>(R.string.native_passphrase_space_warning).visibility == View.GONE)
                    check(passphraseInputs(overlay).all { it.editableText.isEmpty() })
                    overlay.close()
                }
                await { !activity.nativeVault.isBusy && descendants(activity.window.decorView).none { it is AndroidPassphraseOverlay } }
                awaitFlutterScreen(FlutterScreenId.SETTINGS)
                metrics.getJSONObject(0).put("matching_space_input_reached_authentication", true)
                    .put("cancelled_cleanup_passed", true)
                java.io.File(directory, "metrics-$fileProfile.json").writeText(metrics.toString(2))
                report.putString("polishCatalogDirectory", directory.absolutePath)
                report.putBoolean("publicFixtureOnly", true)
                report.putBoolean("osAuthenticationEstablished", false)
                finish(Activity.RESULT_OK, report)
                return
            }
            record("passphrase-entry")
            if (polishAppearance == null) {
                var masked = false
                mainNow {
                    val overlay = descendants(activity.window.decorView).filterIsInstance<AndroidPassphraseOverlay>().single()
                    val fields = passphraseInputs(overlay)
                    masked = fields.size == 2 && fields.all { it.transformationMethod is android.text.method.PasswordTransformationMethod }
                    if (masked) fields.forEach { it.setText("public capture fixture") }
                    else metrics.put(JSONObject().put("screen_id", "passphrase-masked").put("profile", profile)
                        .put("missing", "Capture refused: native passphrase fields did not expose the expected password transformation")
                        .put("field_count", fields.size).put("transformation_classes", JSONArray(fields.map {
                            it.transformationMethod?.javaClass?.simpleName ?: "none"
                        })).put("fixed_public_probe_unchanged", JSONArray(fields.map { field ->
                            val publicProbe = "public-capture-probe"
                            field.transformationMethod?.getTransformation(publicProbe, field)?.toString() == publicProbe
                        })))
                }
                if (masked) record("passphrase-masked")
            }
            if (polishNativeEntryOnly || polishNativeFollowup) {
                mainNow {
                    val overlay = descendants(activity.window.decorView).filterIsInstance<AndroidPassphraseOverlay>().single()
                    passphraseInputs(overlay).forEach { it.editableText.clear() }
                    overlay.findViewById<Button>(R.id.vault_native_passphrase_open).performClick()
                }
                record("passphrase-empty-error")
            }
            if (polishReleased2075) {
                mainNow {
                    val overlay = descendants(activity.window.decorView).filterIsInstance<AndroidPassphraseOverlay>().single()
                    passphraseInputs(overlay).forEach { it.setText("public fixture\u00a0\u3000") }
                    check(overlay.findViewWithTag<View>(R.string.native_passphrase_space_warning).isShown)
                }
                record("passphrase-space")
            }
            mainNow { descendants(activity.window.decorView).filterIsInstance<AndroidPassphraseOverlay>().single().close() }
            await { !activity.nativeVault.isBusy && descendants(activity.window.decorView).none { it is AndroidPassphraseOverlay } }
            awaitFlutterScreen(FlutterScreenId.SETTINGS)
        }
        if (polishAppearance != null || polishNativeFollowup) {
            await { !activity.nativeVault.isBusy && !AndroidVaultStorageGate.process.hasForeignOwner(null) &&
                !AndroidVaultStorageGate.process.removalPending }
            if (!catalogSettingsOpen) openFlutterSettings()
            clickFlutter(FlutterControlId.RETIREMENT_ENTRY)
            awaitFlutter("Remove this wallet?")
            activateFlutterAssistive(FlutterControlId.RETIREMENT_APPROVE)
            await { descendants(activity.window.decorView).any { it is AndroidRetirementOverlay } }
            record("remove-native-confirmation")
            if (polishNativeFollowup) {
                mainNow { descendants(activity.window.decorView).filterIsInstance<android.widget.CheckBox>().single().isChecked = true }
                record("remove-native-acknowledged")
                click(activity, R.id.vault_native_retirement_confirm)
                record("remove-native-pending")
                deny(activity)
                await { descendants(activity.window.decorView).filterIsInstance<AndroidRetirementOverlay>().singleOrNull()?.let { overlay ->
                    overlay.findViewById<android.widget.ImageButton>(R.id.vault_native_retirement_keep).isEnabled
                } == true }
            }
            click(activity, R.id.vault_native_retirement_keep)
            await { descendants(activity.window.decorView).none { it is AndroidRetirementOverlay } &&
                !activity.nativeVault.isBusy && !AndroidVaultStorageGate.process.removalPending }
            awaitFlutter("Removal cancelled")
            awaitFlutterActions(FlutterControlId.RETIREMENT_KEEP)
            clickFlutter(FlutterControlId.RETIREMENT_KEEP)
            revealFlutter("View recovery words")
        }
        if (polishNativeEntryOnly || polishNativeFollowup) {
            mainNow {
                MainActivity::class.java.getDeclaredMethod("coverReviewDisplay").apply { isAccessible = true }.invoke(activity)
            }
            record("privacy-cover")
        }
        java.io.File(directory, "metrics-$fileProfile.json").writeText(metrics.toString(2))
        report.putString("polishCatalogDirectory", directory.absolutePath)
        report.putBoolean("publicFixtureOnly", true)
        report.putBoolean("osAuthenticationEstablished", false)
        finish(Activity.RESULT_OK, report)
    }

    private fun runPolishCredentialCatalog(profile: String, report: Bundle) {
        check(targetContext.packageName == "com.chainapsis.seal.e2e")
        val activity = startActivitySync(fixtureIntent().addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()
        val directory = java.io.File(activity.filesDir, "polish-credentials").apply { mkdirs() }
        val rows = JSONArray()
        for ((id, title, subtitle) in listOf(
            Triple("auto-close-disable-passcode", activity.getString(R.string.native_auth_qr_timeout_title),
                "Confirm your device credential to keep QR screens open"),
            Triple("remove-passcode", "Remove wallet", "Confirm your device credential to remove this wallet"),
        )) {
            val result = java.util.concurrent.atomic.AtomicReference<QrAutoCloseCredentialResult?>()
            lateinit var prompt: AutoCloseable
            mainNow { prompt = AndroidDeviceCredentialPrompt.authenticate(activity, title, subtitle) { result.set(it) } }
            Thread.sleep(1000)
            val activePackage = uiAutomation.rootInActiveWindow?.packageName?.toString().orEmpty()
            val pending = result.get() == null
            val row = JSONObject().put("screen_id", id).put("profile", profile)
                .put("pending_after_one_second", pending).put("active_package", activePackage)
                .put("source", "current production AndroidDeviceCredentialPrompt; no seed or custody operation")
            if (pending && activePackage == "com.android.systemui") {
                val bitmap = checkNotNull(uiAutomation.takeScreenshot())
                try {
                    val file = java.io.File(directory, "polish-android-$id-$profile.png")
                    java.io.FileOutputStream(file).use { check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it)) }
                    row.put("image", file.name).put("pixel_width", bitmap.width).put("pixel_height", bitmap.height)
                } finally { bitmap.recycle() }
            } else row.put("missing", "No system credential sheet: ${result.get()?.name ?: activePackage}")
            mainNow { prompt.close() }
            await { result.get() != null }
            row.put("terminal_result", result.get()!!.name)
            rows.put(row)
        }
        check(uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_RECENTS))
        Thread.sleep(700)
        val cover = checkNotNull(uiAutomation.takeScreenshot())
        try {
            val file = java.io.File(directory, "polish-android-privacy-cover-$profile.png")
            java.io.FileOutputStream(file).use { check(cover.compress(Bitmap.CompressFormat.PNG, 100, it)) }
            rows.put(JSONObject().put("screen_id", "privacy-cover").put("profile", profile)
                .put("image", file.name).put("pixel_width", cover.width).put("pixel_height", cover.height)
                .put("source", "actual owned emulator Recents; FLAG_SECURE remains enabled"))
        } finally { cover.recycle() }
        java.io.File(directory, "metrics-$profile.json").writeText(rows.toString(2))
        finish(Activity.RESULT_OK, report)
    }

    private fun openFlutterSettings() {
        scrollFlutterToTop()
        clickFlutter(FlutterControlId.SETTINGS_ENTRY)
    }

    private fun holdFlutterApproval() {
        val role = flutterNode(FlutterControlId.REVIEW_APPROVE)
            ?: error("Missing hold approval role")
        val node = flutterNode(FlutterControlId.REVIEW_APPROVE, action = true)
            ?: error("Missing hold approval")
        check(accessibilityLines(role).map { it.substringBefore(", ") }.count { it == "Hold to sign" } == 1) {
            "Hold approval copy does not match the identified review control"
        }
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

    private fun clickFlutter(id: FlutterControlRole) = clickFlutter(listOf(id))

    private fun activateFlutterAssistive(id: FlutterControlRole) {
        stage = "Flutter assistive action: ${id.value}"
        val role = flutterNode(id) ?: error("Missing assistive Flutter role")
        val node = flutterNode(id, action = true) ?: error("Missing assistive Flutter action")
        assistiveApprovalCopy(id, role)
        check(node.performAction(AccessibilityNodeInfo.ACTION_CLICK))
        Thread.sleep(150)
    }

    private fun assistiveApprovalCopy(
        id: FlutterControlRole,
        node: AccessibilityNodeInfo,
    ): String {
        val labels = accessibilityLines(node).map { it.substringBefore(", ") }
        val expected = when (id) {
            FlutterControlId.ACCOUNT_EXPORT_APPROVE -> Regex("^Slide to show QR$")
            FlutterControlId.PHRASE_APPROVE -> Regex("^Slide to view words$")
            FlutterControlId.RETIREMENT_APPROVE -> Regex("^Slide to remove$")
            FlutterControlId.REVIEW_APPROVE -> Regex(
                "^Slide to (send|protect|move|delegate) [0-9]+(?:\\.[0-9]{1,8})? ${fixtureAmountUnit()}$",
            )
            else -> error("No approval-copy contract for ${id.value}")
        }
        val matches = labels.filter(expected::matches)
        check(matches.size == 1) {
            "Approval copy for ${id.value} did not match exactly once: $labels"
        }
        return matches.single()
    }

    private fun clickFlutter(ids: List<FlutterControlRole>) {
        stage = "Flutter action: ${ids.joinToString(" or ") { it.value }}"
        repeat(40) {
            val node = ids.firstNotNullOfOrNull { flutterNode(it, action = true) }
            if (node != null && node.performAction(AccessibilityNodeInfo.ACTION_CLICK)) {
                Thread.sleep(150)
                return
            }
            fun scroll(node: AccessibilityNodeInfo): Boolean {
                if (node.isScrollable && node.performAction(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD)) return true
                repeat(node.childCount) { node.getChild(it)?.let { if (scroll(it)) return true } }
                return false
            }
            if (uiAutomation.rootInActiveWindow?.let { scroll(it) } != true) {
                swipeFlutter(forward = true)
            }
            Thread.sleep(200)
        }
        val found = ids.firstNotNullOfOrNull { flutterNode(it) }
        val bounds = android.graphics.Rect()
        found?.getBoundsInScreen(bounds)
        val candidates = mutableListOf<String>()
        fun inspect(node: AccessibilityNodeInfo) {
            sequenceOf(node.text, node.contentDescription).filterNotNull().forEach {
                val value = it.toString()
                if (ids.any { node.viewIdResourceName == it.value } && value.length < 160) {
                    candidates.add(value.replace('\n', '|'))
                }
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
            event.source = android.view.InputDevice.SOURCE_TOUCHSCREEN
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
        fun publish(source: java.nio.file.Path, target: AndroidVaultPublishTarget = AndroidVaultPublishTarget.RECORD) = NativeBridge.publishVaultFile(
            directory.toString().encodeToByteArray(), source.fileName.toString().encodeToByteArray(),
            target.wire)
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
            val expectation = Files.createTempFile(directory, ".expected-", ".tmp")
            Files.write(expectation, ByteArray(VaultExpectationCodec.BYTES))
            check(publish(expectation, AndroidVaultPublishTarget.RECORD) == 3)
            check(publish(expectation, AndroidVaultPublishTarget.EXPECTATION) == 0)
            check(Files.size(directory.resolve("vault.expected")) == VaultExpectationCodec.BYTES.toLong())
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
            check(inspectAndroidVaultHeader(path) == (2 to AndroidVaultProfile.STRONGBOX))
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
            // Failed publication conservatively retains its temporary. Remove
            // only this test-owned directory after the storage assertions.
            Files.walk(directory).use { entries ->
                entries.sorted(java.util.Comparator.reverseOrder()).forEach { Files.delete(it) }
            }
        }
    }

    private fun enterAndRestore(activity: E2EMainActivity, acceptedWords: Int = 0, report: Bundle? = null) {
        repeat(23 - acceptedWords) { enterWord(activity, "abandon") }
        if (restoreEntryPath) {
            captureNativeFile(activity, checkNotNull(report), "restoreBeforeWord24Png")
            enterWord(activity, "abandon")
            mainNow {
                check(descendants(activity.window.decorView).filterIsInstance<NativeSecretWordCell>().count() == 24)
                check(descendants(activity.window.decorView).filterIsInstance<TextView>().any { it.text.toString() == "Check your 24 words" })
            }
            click(activity, R.id.vault_native_recovery_primary)
            await { descendants(activity.window.decorView).filterIsInstance<Button>().any { it.text.toString() == "Fix a word to continue" && !it.isEnabled } }
            mainNow { check(activity.testAuth.dialog == null) }
            captureNativeFile(activity, checkNotNull(report), "restoreChecksumErrorPng")
            mainNow { descendants(activity.window.decorView).filterIsInstance<NativeSecretWordCell>().last().performClick() }
            enterWord(activity, "art")
            captureNativeFile(activity, checkNotNull(report), "restoreReviewPng")
            mainNow { descendants(activity.window.decorView).filterIsInstance<NativeSecretWordCell>().elementAt(1).performClick() }
            click(activity, R.id.vault_native_recovery_keep_word)
            await { descendants(activity.window.decorView).filterIsInstance<TextView>().any { it.text.toString() == "Check your 24 words" } }
        } else enterWord(activity, "art")
        if (restoreEntryPath) {
            await { activity.window.decorView.rootWindowInsets?.isVisible(android.view.WindowInsets.Type.ime()) != true }
            mainNow {
                val action = descendants(activity.window.decorView).filterIsInstance<Button>()
                    .single { it.id == R.id.vault_native_recovery_primary }
                check(action.text.toString() == "Restore wallet")
                val visible = android.graphics.Rect()
                activity.window.decorView.getWindowVisibleDisplayFrame(visible)
                val actionRect = android.graphics.Rect()
                check(action.getGlobalVisibleRect(actionRect))
                check(actionRect.height() == action.height && actionRect.bottom <= visible.bottom)
            }
        }
        click(activity, R.id.vault_native_recovery_primary)
        if (activity.multiWalletStoreMode) {
            enterPublicTestWalletPasscode(activity)
        }
    }

    private fun enterPublicTestWalletPasscode(activity: E2EMainActivity) {
        await {
            descendants(activity.window.decorView)
                .filterIsInstance<WalletPasscodeOverlay>()
                .singleOrNull()?.isShown == true
        }
        listOf(R.string.native_wallet_set, R.string.native_wallet_confirm).forEach { title ->
            mainNow {
                val overlay = descendants(activity.window.decorView)
                    .filterIsInstance<WalletPasscodeOverlay>()
                    .single { it.isShown }
                check(descendants(overlay).filterIsInstance<TextView>().any {
                    it.text.toString() == activity.getString(title)
                })
                val keys = descendants(overlay).filterIsInstance<Button>()
                    .filter { it.isShown && it.isEnabled }
                    .toList()
                publicTestWalletPasscode.forEach { digit ->
                    val key = keys.single { it.text.toString() == digit.toString() }
                    check(key.performClick())
                }
            }
            waitForIdleSync()
        }
        await {
            descendants(activity.window.decorView).none {
                it is WalletPasscodeOverlay && it.isShown
            }
        }
    }

    private fun showRecoveryKeyboard(activity: E2EMainActivity) {
        mainNow {
            val input = recoveryWordInput(activity.window.decorView)
            input.requestFocus()
            val ime = activity.getSystemService(android.content.Context.INPUT_METHOD_SERVICE)
                as android.view.inputmethod.InputMethodManager
            ime.showSoftInput(input, android.view.inputmethod.InputMethodManager.SHOW_IMPLICIT)
        }
        await {
            recoveryWordInput(activity.window.decorView)
                .rootWindowInsets?.isVisible(android.view.WindowInsets.Type.ime()) == true
        }
    }

    private fun verifyAtomicRestoreWordInput(activity: E2EMainActivity, report: Bundle) {
        showRecoveryKeyboard(activity)
        captureNativeFile(activity, report, "restoreEmptyPng")
        mainNow {
            val overlay = descendants(activity.window.decorView).filterIsInstance<AndroidRecoveryOverlay>().single()
            val input = recoveryWordInput(overlay)
            input.setText("ABANDON!")
            check(input.text.all { it in 'a'..'z' || it == ' ' })
            check(descendants(overlay).filterIsInstance<TextView>().any {
                it.text.toString() == "0 of 24 words entered · Word 1"
            })
            input.setText("abandonxx")
            check(input.text.toString() == "abandonx")
            input.setText("abandön")
            check(input.text.all { it in 'a'..'z' || it == ' ' })
            check(descendants(activity.window.decorView).any { it === overlay })
            input.setText("zzzz ")
            check(input.text.toString() == "zzzz")
            input.append("a")
            check(input.text.toString() == "zzzza")
            check(descendants(activity.window.decorView).any { it === overlay })
            check(descendants(overlay).filterIsInstance<TextView>().any {
                it.text.toString() == "0 of 24 words entered · Word 1"
            })
            input.setText("")
            val connection = checkNotNull(input.onCreateInputConnection(android.view.inputmethod.EditorInfo()))
            check(connection.commitText("abandon ", 1))
            check(input.text.isEmpty())
            check(descendants(overlay).filterIsInstance<TextView>().any {
                it.text.toString() == "1 of 24 words entered · Word 2"
            })
        }
        mainNow {
            descendants(activity.window.decorView).filterIsInstance<NativeSecretWordCell>().first().performClick()
            var input = recoveryWordInput(activity.window.decorView)
            input.setText("ab")
            input.onEditorAction(android.view.inputmethod.EditorInfo.IME_ACTION_NEXT)
            check(input.text.toString() == "ab")
            input.setText("aban")
            check(input.text.toString() == "aban")
        }
        showRecoveryKeyboard(activity)
        var inputRect = android.graphics.Rect()
        var suggestionsRect = android.graphics.Rect()
        var visibleFrame = android.graphics.Rect()
        await {
            val overlay = descendants(activity.window.decorView).filterIsInstance<AndroidRecoveryOverlay>().single()
            val input = recoveryWordInput(overlay)
            val suggestions = descendants(overlay).filterIsInstance<android.widget.HorizontalScrollView>().single()
            activity.window.decorView.getWindowVisibleDisplayFrame(visibleFrame)
            input.getGlobalVisibleRect(inputRect) && suggestions.getGlobalVisibleRect(suggestionsRect) &&
                inputRect.height() == input.height && suggestionsRect.height() == suggestions.height &&
                inputRect.bottom <= suggestionsRect.top && suggestionsRect.bottom <= visibleFrame.bottom
        }
        report.putString("restoreImeGeometry", JSONObject()
            .put("inputBottom", inputRect.bottom).put("suggestionsTop", suggestionsRect.top)
            .put("suggestionsBottom", suggestionsRect.bottom).put("imeTop", visibleFrame.bottom)
            .put("nativeOnly", true).toString())
        captureNativeFile(activity, report, "restoreUniquePrefixPng")
        mainNow {
            val input = recoveryWordInput(activity.window.decorView)
            input.onEditorAction(android.view.inputmethod.EditorInfo.IME_ACTION_NEXT)
            check(input.text.isEmpty())
        }
        await { descendants(activity.window.decorView).filterIsInstance<NativeSecretWordCell>().count() == 24 }
        mainNow {
            descendants(activity.window.decorView).filterIsInstance<NativeSecretWordCell>().first().performClick()
            val edited = recoveryWordInput(activity.window.decorView)
            edited.setText("aban ")
            check(edited.text.isEmpty())
            check(descendants(activity.window.decorView).filterIsInstance<TextView>().any {
                it.text.toString() == "1 of 24 words entered · Word 2"
            })
        }
        report.putString("restoreWordInputEvidence", JSONObject()
            .put("schema", "seal.android-restore-word-input.v1")
            .put("systemImeVisible", true)
            .put("atomicWordAndSpace", true)
            .put("uniquePrefixReturn", true)
            .put("uniquePrefixSpace", true)
            .put("ambiguousPrefixNotAccepted", true)
            .put("noAutomaticAdvance", true)
            .put("invalidCharactersNonterminal", true)
            .put("invalidSubmittedWordRemainsEditable", true)
            .put("ninthLetterFiltered", true)
            .toString())
    }

    private fun capture(activity: Activity, report: Bundle, key: String) {
        mainNow {
            val view = activity.window.decorView
            descendants(view).filter {
                it is AndroidRecoveryOverlay || it is AndroidPhraseOverlay || it is AndroidPassphraseOverlay
            }.forEach { modal ->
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
            if (nativeAccessibilityPath) {
                val sampleX = (8 * activity.resources.displayMetrics.density).toInt().coerceIn(0, bitmap.width - 1)
                val sampleY = (bitmap.height / 2).coerceIn(0, bitmap.height - 1)
                val sampledRgb = bitmap.getPixel(sampleX, sampleY) and 0x00ffffff
                val expectedRgb = if (nativeAccessibilityTheme == "dark") 0x151b1d else 0xf8f7f3
                check(sampledRgb == expectedRgb) {
                    "Native $nativeAccessibilityTheme overlay background differed for $key: " +
                        "#%06X".format(java.util.Locale.ROOT, sampledRgb)
                }
                report.putString("${key}BackgroundRgb", "#%06X".format(java.util.Locale.ROOT, sampledRgb))
            }
            bitmap.recycle()
            if (nativeAccessibilityPath) {
                val file = java.io.File(activity.filesDir, "native-accessibility-$key.png")
                file.writeBytes(output.toByteArray())
                report.putString(key, file.absolutePath)
            } else {
                report.putString(key, Base64.encodeToString(output.toByteArray(), Base64.NO_WRAP))
            }
        }
    }

    private fun enterWord(activity: E2EMainActivity, word: String) {
        if (restoreEntryPath) showRecoveryKeyboard(activity)
        mainNow {
            val input = recoveryWordInput(activity.window.decorView)
            check(input.isEnabled)
            check(input.inputType and android.text.InputType.TYPE_MASK_CLASS ==
                android.text.InputType.TYPE_CLASS_TEXT)
            check(input.inputType and android.text.InputType.TYPE_MASK_VARIATION ==
                android.text.InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD)
            check(input.inputType and android.text.InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS != 0)
            check(input.imeOptions and android.view.inputmethod.EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING != 0)
            check(input.privateImeOptions ==
                "com.android.inputmethod.latin.noMicrophoneKey,com.google.android.inputmethod.latin.noMicrophoneKey")
            check(input.importantForAutofill == View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS)
            check(input.importantForContentCapture == View.IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS)
            check(!input.isSaveEnabled)
            input.setText(word)
            input.setSelection(word.length)
            input.onEditorAction(android.view.inputmethod.EditorInfo.IME_ACTION_NEXT)
        }
        waitForIdleSync()
        if (restoreEntryPath) {
            var geometry = "not measured"
            repeat(30) {
                var visibleAboveKeyboard = false
                mainNow {
                    val input = descendants(activity.window.decorView).filterIsInstance<EditText>().singleOrNull {
                        it.id == R.id.vault_native_recovery_word_input
                    }
                    if (input == null) {
                        val review = descendants(activity.window.decorView).filterIsInstance<TextView>().any {
                            it.text.toString() == "Check your 24 words"
                        }
                        visibleAboveKeyboard = review && activity.window.decorView.rootWindowInsets
                            ?.isVisible(android.view.WindowInsets.Type.ime()) != true
                    } else if (!input.isEnabled) {
                        visibleAboveKeyboard = true
                    } else {
                        val visible = android.graphics.Rect()
                        activity.window.decorView.getWindowVisibleDisplayFrame(visible)
                        val inputRect = android.graphics.Rect()
                        val hasRect = input.getGlobalVisibleRect(inputRect)
                        val imeVisible = input.rootWindowInsets?.isVisible(android.view.WindowInsets.Type.ime()) == true
                        geometry = "input=$inputRect height=${input.height} viewport=$visible ime=$imeVisible"
                        visibleAboveKeyboard = imeVisible && hasRect && inputRect.height() == input.height &&
                            inputRect.bottom <= visible.bottom
                    }
                }
                if (visibleAboveKeyboard) return
                Thread.sleep(50)
            }
            error("Recovery input must remain fully visible above the actual system keyboard: $geometry")
        }
    }

    // Execute against the actual production overlay and Android framework. A
    // source-order check or inputType alone cannot detect a replaced transform.
    private fun verifyPassphraseMasking(activity: E2EMainActivity, report: Bundle) {
        stage = "Native passphrase masking on both fields"
        mainNow {
            val overlay = descendants(activity.window.decorView)
                .filterIsInstance<AndroidPassphraseOverlay>().single()
            val inputs = passphraseInputs(overlay)
            check(inputs.map { it.contentDescription.toString() } == listOf("Passphrase", "Confirm passphrase"))
            checkPassphraseInputPrivacy(inputs)
            val publicProbe = "public masking probe 42"
            try {
                inputs.forEach { input ->
                    check(input.isSingleLine)
                    check(input.imeOptions and android.view.inputmethod.EditorInfo.IME_FLAG_NO_EXTRACT_UI != 0)
                    check(input.imeOptions and android.view.inputmethod.EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING != 0)
                    check(!input.isSaveEnabled)
                    check(input.importantForAutofill == View.IMPORTANT_FOR_AUTOFILL_NO)
                    check(input.importantForContentCapture == View.IMPORTANT_FOR_CONTENT_CAPTURE_NO)
                    check(input.filterTouchesWhenObscured)
                    check(!input.isTextSelectable)
                    input.setText(publicProbe)
                    val fieldLabel = descendants(overlay).filterIsInstance<TextView>().single {
                        it !is EditText && it.labelFor == input.id
                    }
                    check(fieldLabel.isShown && fieldLabel.text == input.contentDescription) {
                        "A filled passphrase field must retain its visible label"
                    }
                    val transformation = input.transformationMethod
                    check(transformation is android.text.method.PasswordTransformationMethod) {
                        "Passphrase fields must retain the platform password transformation"
                    }
                    val masked = transformation.getTransformation(input.editableText, input).toString()
                    check(masked.length == publicProbe.length && masked != publicProbe &&
                        masked.all { it == '\u2022' }) {
                        "The framework must mask the complete fixed public probe on both fields"
                    }
                    val node = input.createAccessibilityNodeInfo()
                    try {
                        check(node.isPassword && node.text == null && node.contentDescription == input.contentDescription)
                    } finally {
                        node.recycle()
                    }
                }
            } finally {
                inputs.forEach { it.editableText.clear() }
            }
            check(inputs.all { it.editableText.isEmpty() })
        }
        report.putString("passphraseMaskingEvidence", JSONObject()
            .put("schema", "seal.android-passphrase-masking.v1")
            .put("syntheticOnly", true)
            .put("fieldCount", 2)
            .put("platformPasswordTransformation", true)
            .put("publicProbeMasked", true)
            .put("probeClearedBeforeCapture", true)
            .put("productionAuthenticationExecuted", false)
            .toString())
    }

    private fun checkPassphraseInputPrivacy(inputs: List<EditText>) {
        check(inputs.size == 2)
        inputs.forEach { input ->
            check(input.inputType and android.text.InputType.TYPE_MASK_CLASS ==
                android.text.InputType.TYPE_CLASS_TEXT)
            check(input.inputType and android.text.InputType.TYPE_MASK_VARIATION ==
                android.text.InputType.TYPE_TEXT_VARIATION_PASSWORD)
            check(input.privateImeOptions ==
                "com.android.inputmethod.latin.noMicrophoneKey,com.google.android.inputmethod.latin.noMicrophoneKey")
        }
    }

    private fun click(activity: E2EMainActivity, id: Int, index: Int = 0) {
        mainNow {
            val owner = currentNativeOverlay(activity)
            val matches = descendants(owner).filter { it.isShown && it.id == id }.toList()
            if (id != R.id.vault_native_recovery_dice_face) {
                check(index == 0 && matches.size == 1) {
                    "Expected one visible native control $id, found ${matches.size}"
                }
            } else {
                check(index in matches.indices) {
                    "Missing visible native dice control $id at $index; found ${matches.size}"
                }
            }
            val button = matches[index]
            check(button.isClickable)
            check(button.isEnabled)
            check(button.performClick())
        }
        waitForIdleSync()
    }

    private fun currentNativeOverlay(activity: E2EMainActivity): View =
        descendants(activity.window.decorView).filter {
            it.isShown && (it is AndroidRecoveryOverlay || it is AndroidRetirementOverlay ||
                it is AndroidPhraseOverlay || it is AndroidPassphraseOverlay)
        }.single()

    private fun recoveryWordInput(root: View): EditText = descendants(root).filterIsInstance<EditText>().single {
        it.id == R.id.vault_native_recovery_word_input
    }

    private fun passphraseInputs(root: View): List<EditText> = listOf(
        descendants(root).filterIsInstance<EditText>().single {
            it.id == R.id.vault_native_passphrase_input
        },
        descendants(root).filterIsInstance<EditText>().single {
            it.id == R.id.vault_native_passphrase_confirmation
        },
    )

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

    private fun deny(activity: E2EMainActivity) {
        await { activity.testAuth.dialog?.isShowing == true }
        mainNow {
            val button = checkNotNull(
                activity.testAuth.dialog?.getButton(android.content.DialogInterface.BUTTON_NEGATIVE),
            )
            check(button.isEnabled && button.performClick())
        }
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
