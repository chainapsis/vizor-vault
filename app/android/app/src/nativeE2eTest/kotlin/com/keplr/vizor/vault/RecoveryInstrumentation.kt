package com.keplr.vizor.vault

import android.app.Activity
import android.app.Instrumentation
import android.content.Intent
import android.graphics.Bitmap
import android.os.Bundle
import android.os.SystemClock
import android.provider.Settings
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
        // ScreenCopy.fullAddress groups the complete value from its first character.
        return "Full address, " + address.trim().chunked(4).joinToString(" ")
    }

    private fun reviewBlockHeight(height: Long): String =
        height.toString().replace(Regex("\\B(?=(\\d{3})+(?!\\d))"), ",")

    private var requestedFixtureNetwork: String? = null
    private var realKeystoreProbe = false
    private var securityLogAppearance: SystemAppearance? = null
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
        "backup-show-again", "words-home", "words-screen-off", "save-reuses-setup-authorization",
        "rounds-background", "response-back", "permission-settings",
        "kill-words", "kill-review", "kill-response", "cold-observe",
    )
    private enum class WalkthroughControl(override val value: String) : FlutterControlRole {
        OPEN_SETTINGS("vault.action.open_settings"),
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
    private var polishFg13 = false
    private var polishFg14 = false
    private var polishFg15 = false
    private var polishChangedWords = false
    private var polishAppearance: SystemAppearance? = null
    private var unlockCaptureAppearance: SystemAppearance? = null
    private var unlockCaptureCreating = false
    private var unlockCapturePIN = false
    private var entryWaitingCapture = false
    private var randomPersonaCapture = false
    private var malformedPasswordExpectedEnabled: Boolean? = null
    private var currentBaseWalletName: String? = null
    private var retirementAuthPath = false
    private var stage = "startup"
    private var currentActivity: E2EMainActivity? = null
    private var appFlow = false
    private var cameraPath = false
    private var sharedSpendPath = false
    private var unifiedSupplementPath = false
    private var receiveIssuancePath = false
    private var signingRoundPath = false
    private var signingRoundLifetimePath = false
    private var canonicalPairedPath = false
    private var signingRoundProfile: String? = null
    private var coldEntryPath = false
    private var restoreEntryPath = false
    private var prepareSettingsPath = false
    private var passphrasePath = false
    private var settingsCapture = false
    private var passphraseUiOnly = false
    private var nativeAccessibilityPath = false
    private var phrasePagesPath = false
    private var sensitiveAccessibilityBaseline = false
    private var nativeAccessibilityTheme = "dark"
    private var nativeAccessibilityScale = 2f
    private var nativeHiddenCapture = false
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
    private var nativeSetupDesignArguments: Bundle? = null
    private var nativeCredentialDesignArguments: Bundle? = null
    private var saveBusyArguments: Bundle? = null

    override fun onCreate(arguments: Bundle?) {
        super.onCreate(arguments)
        val lane = arguments?.getString("lane")
        if (lane == "save-busy") {
            saveBusyArguments = Bundle(arguments)
            start()
            return
        }
        if (lane == "security-log") {
            securityLogAppearance = checkNotNull(SystemAppearance.parse(arguments.getString("appearance")))
        }
        if (lane == "native-credential-design") {
            nativeCredentialDesignArguments = Bundle(arguments)
            start()
            return
        }
        if (lane == "native-setup-design") {
            nativeSetupDesignArguments = Bundle(arguments)
            start()
            return
        }
        if (lane == "vault-unlock-capture") {
            unlockCaptureAppearance = checkNotNull(SystemAppearance.parse(arguments.getString("appearance")))
            unlockCaptureCreating = arguments.getString("setup") == "create"
            unlockCapturePIN = arguments.getString("credential") == "pin"
            val item3 = arguments.getString("item3")
            check(item3 == null || item3 == "true")
            entryWaitingCapture = item3 == "true"
            check(!unlockCapturePIN || unlockCaptureCreating || entryWaitingCapture)
            check(!entryWaitingCapture || !unlockCaptureCreating)
            randomPersonaCapture = arguments.getString("randomPersona") == "true"
            check(!randomPersonaCapture || (!unlockCaptureCreating && !unlockCapturePIN))
            malformedPasswordExpectedEnabled = arguments.getString("malformedPasswordExpectedEnabled")?.let {
                check(it == "true" || it == "false")
                it == "true"
            }
            check(malformedPasswordExpectedEnabled == null || (!unlockCaptureCreating && !unlockCapturePIN))
            check(!entryWaitingCapture || (!randomPersonaCapture && malformedPasswordExpectedEnabled == null))
        }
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
            polishFg13 = arguments.getString("polishFg13") == "true"
            polishFg14 = arguments.getString("polishFg14") == "true"
            polishFg15 = arguments.getString("polishFg15") == "true"
            val boardCaptures = listOf(polishFg13, polishFg14, polishFg15).count { it }
            check(boardCaptures <= 1)
            check(boardCaptures == 0 || (polishReleased2075 && polishNativeFollowup))
            check(polishCaptureIds == null || polishNativeFollowup)
            check(!polishNativeFollowup || (!polishCredential && !polishNativeEntryOnly && !arguments.containsKey("polishAppearance")))
            check(!polishNativeEntryOnly || !polishCredential)
            if (arguments.containsKey("polishAppearance")) {
                polishAppearance = checkNotNull(SystemAppearance.parse(arguments.getString("polishAppearance")))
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
        prepareSettingsPath = lane == "prepare-settings-round-trip"
        appFlow = lane == "app" || restoreEntryPath
        cameraPath = lane == "camera"
        sharedSpendPath = lane == "shared-spend"
        unifiedSupplementPath = lane == "unified-scan"
        receiveIssuancePath = lane == "receive-issuance"
        signingRoundPath = lane == "signing-round"
        signingRoundLifetimePath = lane == "signing-round-lifetime"
        canonicalPairedPath = lane == "canonical-paired"
        signingRoundProfile = arguments?.getString("signingRoundProfile")
        check(signingRoundProfile == null ||
            (signingRoundPath && signingRoundProfile in setOf("continuation", "hidden", "voting-single", "voting-multi")))
        coldEntryPath = lane == "cold-entry"
        passphrasePath = lane == "passphrase"
        passphraseUiOnly = arguments?.getString("passphraseUiOnly") == "true"
        check(!passphraseUiOnly || passphrasePath)
        settingsCapture = arguments?.getString("settingsCapture") == "true"
        check(!settingsCapture || passphraseUiOnly)
        nativeAccessibilityPath = lane == "native-accessibility"
        phrasePagesPath = lane == "phrase-pages"
        sensitiveAccessibilityBaseline = lane == "sensitive-accessibility-baseline"
        nativeAccessibilityTheme = arguments?.getString("nativeAccessibilityTheme") ?: "dark"
        check(nativeAccessibilityTheme in setOf("dark", "light", "system-dark", "system-light"))
        check(nativeAccessibilityPath || arguments?.getString("nativeAccessibilityTheme") == null)
        val accessibilityScale = arguments?.getString("nativeAccessibilityScale")
        check(accessibilityScale == null || (nativeAccessibilityPath && accessibilityScale in setOf("1", "2")))
        nativeAccessibilityScale = accessibilityScale?.toFloat() ?: 2f
        nativeHiddenCapture = arguments?.getString("nativeHiddenCapture") == "true"
        check(!nativeHiddenCapture || nativeAccessibilityPath)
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
        check(requestedProfile == null || requestedProfile in CurrentPairedSigningContract.PROFILES) {
            "Retired flat profiles require the historical fixture pin"
        }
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
        saveBusyArguments?.let { RecoverySaveBusyFixture(this).run(it); return }
        nativeCredentialDesignArguments?.let { NativeCredentialDesignFixture(this).run(it); return }
        nativeSetupDesignArguments?.let { NativeSetupDesignFixture(this).run(it); return }
        val report = Bundle()
        check(!byteBoundaryPath && !intakeBudgetPath && !sharedSpendPath && currentPairedNamespace == null) {
            "Retired flat intake actors cannot exercise the current product; select the canonical round lane."
        }
        check(nativeRemoveControls == null) { "The obsolete single-wallet remove fixture is unavailable." }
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
            securityLogAppearance?.let { appearance ->
                runSecurityLogCapture(appearance, report)
                finish(Activity.RESULT_OK, report)
                return
            }
            unlockCaptureAppearance?.let { appearance ->
                runVaultUnlockCapture(appearance, unlockCaptureCreating, unlockCapturePIN,
                    malformedPasswordExpectedEnabled, report)
                finish(Activity.RESULT_OK, report)
                return
            }
            if (nativeAccessibilityPath) {
                (if (nativeAccessibilityTheme.endsWith("dark")) SystemAppearance.DARK
                else SystemAppearance.LIGHT).apply(this)
            }
            polishProfile?.let {
                if (polishCredential) runPolishCredentialCatalog(it, report) else runPolishCatalog(it, report)
                return
            }
            if (realKeystoreProbe) {
                check(targetContext.packageName == "com.keplr.vizor.vault.e2e")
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
            if (prepareSettingsPath) {
                runPrepareSettingsRoundTrip(report)
                return
            }
            check(!retirementAuthPath) { "The obsolete single-wallet retirement fixture is unavailable." }
            if (sensitiveAccessibilityBaseline) { runSensitiveAccessibilityBaseline(report); return }
            configureFixtureNetwork(report)
            creationFilesystemNonce?.let { nonce ->
                report.putString("creationFilesystemReport", CreationFilesystemProbe.run(targetContext, nonce).toString())
                finish(Activity.RESULT_OK, report)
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

            if (receiveIssuancePath) {
                runReceiveIssuance(report)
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
                    TwoAppSigningProfile.ORDINARY,
                    report,
                )
                return
            }
            if (passphraseUiOnly) {
                runPassphraseForm(report)
                return
            }
            if (appFlow || nativeAccessibilityPath || passphrasePath) {
                check(targetContext.packageName == "com.keplr.vizor.vault.e2e")
                val root = targetContext.noBackupFilesDir.toPath().resolve("e2e-recovery")
                Files.deleteIfExists(root.resolve("vault/vault.bin"))
                Files.deleteIfExists(root.resolve("vault/vault.expected"))
                Files.deleteIfExists(root.resolve("key-marker"))
                if (nativeAccessibilityPath || passphrasePath) {
                    listOf(
                        "multi-wallet/wallets.bin",
                        "multi-wallet/root.bin",
                        "multi-wallet/attempts.bin",
                    ).forEach { Files.deleteIfExists(root.resolve(it)) }
                }
            }
            var activity = startActivitySync(fixtureIntent()
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra("vaultPublicRecoveryFixture", phrasePagesPath)
                .apply {
                    if (phrasePagesPath) putExtra("vaultE2ERootNamespace", "phrase-pages-${java.util.UUID.randomUUID()}")
                }) as E2EMainActivity
            currentActivity = activity
            var accessibilitySibling: View? = null
            waitForIdleSync()
            check(targetContext.packageName == "com.keplr.vizor.vault.e2e")
            check(targetContext.packageManager.getApplicationIcon(targetContext.packageName)
                is android.graphics.drawable.AdaptiveIconDrawable)
            report.putBoolean("nativeVaultAdaptiveIconSelected", true)
            if (phrasePagesPath) {
                verifyPhraseGrid(activity, report)
                finish(Activity.RESULT_OK, report)
                return
            }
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
            } else {
                var underlyingTouches = 0
                val underlying = mainNowResult {
                    val content = activity.findViewById<ViewGroup>(android.R.id.content)
                    activity.nativeVault.cancel()
                    Files.deleteIfExists(activity.testRoot.resolve("vault/vault.bin"))
                    Files.deleteIfExists(activity.testRoot.resolve("vault/vault.expected"))
                    Files.deleteIfExists(activity.testRoot.resolve("key-marker"))
                    View(activity).apply {
                        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES
                        setOnTouchListener { _, _ -> underlyingTouches++; true }
                        content.addView(this, ViewGroup.LayoutParams(
                            ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT,
                        ))
                        accessibilitySibling = this
                        activity.beginRestore()
                    }
                }
                if (activity.multiWalletStoreMode) enterPublicTestWalletPasscode(activity)
                await {
                    descendants(activity.window.decorView).any {
                        it.id == R.id.vault_native_recovery_word_input && it.isShown
                    }
                }
                stage = "restore input isolation after setup PIN"
                mainNow {
                    val content = underlying.parent as ViewGroup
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
                }
            }
            capture(activity, report, "restorePng")
            enterAndRestore(activity, report = report)
            if (!nativeAccessibilityPath) capture(activity, report, "restoreSubmissionPng")
            stage = "protect restored vault"
            if (!appFlow && !passphrasePath && !activity.multiWalletStoreMode) {
                allow(activity, setPasscode = true)
            }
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
                E2EVaultKeys.protectedReads.set(0)
                mainNow { activity.testAuth.resetEvidence() }
                verifyAddressNavigation(activity, report)
                verifyPhraseNavigation(activity, report)
                check(activity.requestCaptures.snapshot().length() == 0)
                report.putString(
                    "flutterBasicAuthenticationEvents",
                    activity.testAuth.snapshot().toString(),
                )
                report.putInt("flutterBasicProtectedReads", E2EVaultKeys.protectedReads.get())
                verifyUndeliveredScanStarts(activity, report)
                verifyCurrentAccountNavigation(activity, report)
            } else {
                await { activity.recoveryResult != null && !activity.nativeVault.isBusy }
                mainNow {
                    activity.recoveryResult!!.getOrThrow()
                    check(accessibilitySibling?.importantForAccessibility == View.IMPORTANT_FOR_ACCESSIBILITY_YES)
                    (accessibilitySibling?.parent as? ViewGroup)?.removeView(accessibilitySibling)
                    accessibilitySibling = null
                    report.putBoolean("nativeModalSemanticsRestoredAfterCleanup", true)
                }
            }

            if (nativeAccessibilityPath) {
                verifyNativeAccessibilitySurfaces(activity, report)
                report.putString("status", "PASS")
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
            var accountFailure: VaultFailure? = null
            stage = "explicit viewing-key export"
            val readsBeforeAccount = E2EVaultKeys.protectedReads.get()
            val selectedReadsBeforeAccount = activity.selectedPayloadReads.get()
            val authenticationBeforeAccount = activity.testAuth.snapshot().toString()
            mainNow {
                activity.nativeVault.exportAccount("01".repeat(32)) { result ->
                    result.fold({ exported ->
                        check(exported.second == AndroidQrLifetime.Untimed)
                        account = exported.first
                    }, { accountFailure = it as VaultFailure })
                }
            }
            if (activity.multiWalletStoreMode) {
                await { activity.testAuth.overlay?.isShown == true || accountFailure != null }
                check(accountFailure == null && account == null)
                enterPublicTestWalletPasscode(activity, setPasscode = false)
                await { account != null }
                val expected = targetContext.assets.open("native-vault/compiled-account-export.cbor").use { it.readBytes() }
                check(account!!.contentEquals(expected))
                mainNow { activity.nativeVault.discardResponse { check(it.isSuccess) } }
                await { !activity.nativeVault.isBusy }
                check(account!!.all { it == 0.toByte() })
            } else {
                // This excluded flat-storage fixture has no selected-vault verifier.
                // It cannot acquire ACCOUNT authority through a generic read.
                await { accountFailure != null && !activity.nativeVault.isBusy }
                check(accountFailure!!.code == VaultFailureCode.UNAVAILABLE)
                check(account == null)
                check(activity.testAuth.snapshot().toString() == authenticationBeforeAccount)
            }
            check(E2EVaultKeys.protectedReads.get() == readsBeforeAccount +
                if (activity.multiWalletStoreMode) 2 else 0)
            check(activity.selectedPayloadReads.get() == selectedReadsBeforeAccount)

            stage = "retired direct flat intake commands are unavailable"
            val readsBeforeRetiredCalls = E2EVaultKeys.protectedReads.get()
            val authenticationBeforeRetiredCalls = activity.testAuth.snapshot().toString()
            for (op in listOf("open", "scanbegin", "scanframe")) {
                val command = JSONObject().put("op", op).toString().encodeToByteArray()
                val packet = NativeBridge.call(command)
                try {
                    val rejected = JSONObject(packet.toString(Charsets.UTF_8))
                    check(!rejected.getBoolean("ok") && rejected.getString("error") == "invalid_json")
                } finally { command.fill(0); packet.fill(0) }
            }
            check(E2EVaultKeys.protectedReads.get() == readsBeforeRetiredCalls)
            check(activity.testAuth.snapshot().toString() == authenticationBeforeRetiredCalls)
            report.putBoolean("retiredFlatDirectCommandsRejectedWithoutProtectedRead", true)

            mainNow { activity.componentOwner!!.close(); activity.componentOwner = null }
            if (appFlow) {
                verifyCustodyFaultNavigation(activity, report)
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
            await { activity.testAuth.overlay?.isShown == true }
            mainNow {
                activity.testKeys.cleanupNoop = true
                activity.testAuth.overlay!!.close()
            }
            await { activity.recoveryResult != null }
            mainNow {
                check((activity.recoveryResult!!.exceptionOrNull() as VaultFailure).code == VaultFailureCode.STORAGE)
                activity.beginCreate()
                check((activity.recoveryResult!!.exceptionOrNull() as VaultFailure).code == VaultFailureCode.STORAGE)
                check(descendants(activity.window.decorView).none { it is AndroidRecoveryOverlay })
            }
            report.putString("stream", "Atomic no-replace publication, held-directory file retirement, native recovery, modal isolation, confirmed vault, export, retired flat-command refusal and cleanup-fault gating passed; canonical round signing runs in its separate lane. Synthetic custody only.\n")
            finish(Activity.RESULT_OK, report)
        } catch (error: Throwable) {
            accountQrFailureDiagnostic?.let {
                report.putString("accountQrFailureDiagnostic", it)
            }
            if (appFlow) {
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
            val location = error.stackTrace.firstOrNull { it.className.startsWith("com.keplr.vizor.vault") }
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

    private fun configureFixtureNetwork(report: Bundle) {
        check(targetContext.packageName == "com.keplr.vizor.vault.e2e")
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
        recordFixtureNetworkSelection(activatedByFixture = false)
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

    private fun recordFixtureNetworkSelection(activatedByFixture: Boolean) {
        fixtureNetworkReport?.putString("runtimeNetworkEntry", JSONObject()
            .put("coldNetwork", "mainnet")
            .put("fixtureNetwork", if (fixtureNetworkTarget == 1) "mainnet" else "testnet")
            .put("observedRuntimeNetwork", if (NativeBridge.signerNetwork() == 1) "mainnet" else "testnet")
            .put("activatedByFixture", activatedByFixture).toString())
    }

    private fun selectFixtureNetworkAfterWalletReady() {
        if (fixtureNetworkSelectionRunning || NativeBridge.signerNetwork() == fixtureNetworkTarget) return
        check(fixtureNetworkTarget == 2)
        val activity = checkNotNull(currentActivity)
        check(activity.lastInventoryState == VaultInventoryState.LOCKED)
        fixtureNetworkSelectionRunning = true
        try {
            val result = java.util.concurrent.atomic.AtomicReference<Boolean?>()
            mainNow { activity.activateFixtureNetwork(fixtureNetworkTarget, result::set) }
            await { result.get() != null }
            check(result.get() == true && NativeBridge.signerNetwork() == fixtureNetworkTarget)
            awaitFlutterScreen(FlutterScreenId.HOME)
            revealFlutter("Scan request")
            recordFixtureNetworkSelection(activatedByFixture = true)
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
        .putExtra("vaultNativeProducerProfile", nativeProducerProfile)
        .putExtra("vaultNativeCorpusCase", nativeCorpusCase)
        .putExtra("vaultNativeImmediateCase", nativeImmediateCase)
        .putExtra(
            "vaultMultiWalletStoreMode",
            restoreEntryPath || coldEntryPath || polishNativeEntryOnly ||
                nativeAccessibilityPath || phrasePagesPath || passphrasePath,
        )
        .putExtra("vaultAppFaultScenario", appFaultScenario?.wireName)
        .putExtra("vaultSourcePartBoundaryScenario", sourcePartBoundaryScenario?.wireName)
        .putExtra("vaultIntakeBudgetScenario", intakeBudgetScenario)
        .putExtra("vaultByteBoundaryScenario", byteBoundaryScenario)
        .putExtra("vaultSigningFaultScenario", signingFaultScenario?.wireName)

    private fun runAppFaults(report: Bundle) {
        check(targetContext.packageName == "com.keplr.vizor.vault.e2e")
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
        awaitSharedSpendHome()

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
            .put("schema", "vault.android-app-faults.v3")
            .put("syntheticCustodyOnly", true)
            .put("fixtureSchema", "vizor.app-fault-fixtures.v2")
            .put("callbackKind", "native_camera_frame")
            .put("cases", cases)
        report.putString("appFaultEvidence", evidence.toString())
        finish(Activity.RESULT_OK, report)
    }


    private fun runSourcePartBoundary(report: Bundle) {
        check(targetContext.packageName == "com.keplr.vizor.vault.e2e")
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
        awaitSharedSpendHome()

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
            .put("schema", "vault.android-source-part-boundary.v1")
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
        check(targetContext.packageName == "com.keplr.vizor.vault.e2e")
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
            .put("schema", "vault.android-signing-fault-permission.v1")
            .put("syntheticCustodyOnly", true)
            .put("case", case)
        mainNow { activity.finish() }
        await { activity.isDestroyed }
        report.putString("signingFaultPermissionEvidence", evidence.toString())
        finish(Activity.RESULT_OK, report)
    }

    private fun runSigningFaults(report: Bundle) {
        check(targetContext.packageName == "com.keplr.vizor.vault.e2e")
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
            await { activity.testAuth.overlay?.isShown == true }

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
                    await { activity.testAuth.overlay?.isShown == true }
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
                    await { activity.testAuth.overlay?.isShown == true }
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
                    await { activity.testAuth.overlay?.isShown == true }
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
                    await { activity.testAuth.overlay?.isShown == true }
                    allow(activity)
                    awaitFlutterScreenText(FlutterScreenId.RESPONSE, "Show to your wallet app")
                    completeResponseToUsableHome()
                    stage = "signing-fault response acknowledged Home"
                    awaitSharedSpendHome()
                    activity.signingFaultControl.record("firstResponseDisplayedAndClosed")
                    cases.put(signingFaultCase(
                        activity, scenario, "response_acknowledged", listOf("Review payment", "Show to your wallet app"),
                    ))
                }
                SigningFaultScenario.BACKGROUND_HELD_SIGN_COMPLETION -> {
                    await { activity.testAuth.overlay?.isShown == true }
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
                    awaitSharedSpendHome()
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
                    await { activity.testAuth.overlay?.isShown == true }
                    val replacementBefore = activity.signingFaultRuntimeDiagnostic()
                    check(mainNowResult { original.testAuth.dispatchSavedSigningSuccess() })
                    waitForIdleSync()
                    val replacementAfter = activity.signingFaultRuntimeDiagnostic()
                    val oldCompletionAffectedReplacement =
                        activity.testAuth.overlay?.isShown != true ||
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
                    await { activity.testAuth.overlay?.isShown == true }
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
            .put("schema", "vault.android-signing-faults-batch.v1")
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
        awaitSharedSpendHome()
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
            "voting-single", "voting-multi", "base-owned-sapling-ironwood", "base-external-sapling-ironwood",
        ))
        check(round in 0..1 && (case !in setOf("base-ordinary-ironwood", "voting-single", "voting-multi", "base-owned-sapling-ironwood", "base-external-sapling-ironwood") || round == 0))
        val root = "signing-round-v1/$case/rounds/${round.toString().padStart(3, '0')}"
        val frameBytes = targetContext.assets.open("$root-request-frames.json").use { it.readBytes() }
        val source = JSONObject(frameBytes.toString(Charsets.UTF_8))
        check(source.getString("schema") == "vault.signing-round-app-e2e-frames.v1")
        check(source.getString("message") == "SigningRoundRequest")
        check(source.getInt("fragmentDataBytes") == 200)
        val values = source.getJSONArray("frames")
        val frames = List(values.length()) { index -> values.getString(index) }
        check(frames.size == when (case to round) {
            "voting-single" to 0 -> 12
            "voting-multi" to 0 -> 23
            "base-ordinary-ironwood" to 0 -> 9
            "base-owned-sapling-ironwood" to 0 -> 30
            "base-external-sapling-ironwood" to 0 -> 31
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
        awaitAccountExportReady()
        startAccountDisclosure(activity)
        authorizeAccountDisclosure(activity)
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
        check(index.getString("schema") == "vault.signing-round-app-e2e-fixtures.v1")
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
        check(targetContext.packageName == "com.keplr.vizor.vault.e2e")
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
        val selectedPayloadReads = activity.selectedPayloadReads.get()
        fun presentedPasscodes(): Int {
            val events = activity.testAuth.snapshot()
            return (0 until events.length()).count {
                events.getJSONObject(it).getString("event") == "presented"
            }
        }
        val passcodePrompts = presentedPasscodes()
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
                voting -> "Sign vote"
                fixture.case == "base-owned-sapling-ironwood" -> "Move to Ironwood"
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
            if (fixture.case == "base-owned-sapling-ironwood") {
                val expected = targetContext.assets.open("signing-round-v1/${fixture.case}/rounds/000-review.json").use {
                    JSONObject(it.readBytes().toString(Charsets.UTF_8))
                }
                check(expected.getLong("feeZat") == 20_000L && expected.getLong("totalLeavingZat") == 20_000L)
                check(currentSharedSigningAction().contains("move 0.0198 TAZ"))
                // Actual accessible review, not only the packaged oracle.
                clickFlutter(FlutterControlId.REVIEW_TRANSACTION_DETAILS)
                revealFlutter("2 notes · Sapling")
                revealFlutter("Ironwood")
                clickFlutter(FlutterControlId.ACTION_BACK)
                awaitReviewAfterDetails(reviewTitle)
                revealFlutter("Tx fee")
                awaitFlutter("0.0002 TAZ")
            }
            if (fixture.case == "base-external-sapling-ironwood") {
                check(currentSharedSigningAction().contains("send 0.0198 TAZ"))
                clickFlutter(FlutterControlId.REVIEW_TRANSACTION_DETAILS)
                revealFlutter("2 notes · Sapling")
                revealFlutter("Ironwood")
                clickFlutter(FlutterControlId.ACTION_BACK)
                awaitReviewAfterDetails(reviewTitle)
                revealFlutter("Total leaving")
                awaitFlutter("0.02 TAZ")
            }
            if (voting) verifyVotingRoundReview(fixture.case)
            if (fixture.case in setOf("base-owned-transparent-two-round", "nfkd-hidden-owned-transparent-two-round")) {
                awaitFlutter("Request ${fixture.round + 1} of 2")
            }
            if (assertReviewHasNoAuthorization) {
                check(activity.selectedPayloadReads.get() == selectedPayloadReads)
                check(presentedPasscodes() == passcodePrompts)
            }
            activateFlutterAssistive(FlutterControlId.REVIEW_APPROVE)
            allow(activity)
        }
        awaitFlutterScreenText(FlutterScreenId.RESPONSE, "Show to Vizor Wallet")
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
            val selectedPayloadReadDelta = activity.selectedPayloadReads.get() - selectedPayloadReads
            val selectedPasscodePromptDelta = presentedPasscodes() - passcodePrompts
            check(authDelta == 2)
            check(selectedPayloadReadDelta == 1 && selectedPasscodePromptDelta == 1)
            // Lifecycle observation only; no competing native frame RPC or pixel inspection.
            return JSONObject().put("case", fixture.case).put("round", fixture.round)
                .put("protectedReadDelta", readDelta).put("authenticationEventDelta", authDelta)
                .put("selectedPayloadReadDelta", selectedPayloadReadDelta)
                .put("selectedPasscodePromptDelta", selectedPasscodePromptDelta)
                .put("syntheticOsAuthenticationPromptDelta", 0)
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
        if (fixture.case in setOf("voting-single", "voting-multi")) {
            scrollFlutterToTop()
            revealFlutter("Round 1 of 1 · Step 2 of 2")
            revealFlutter("Screen stays awake. Scan this with Vizor Wallet to finish this request.")
        }
        if (fixture.case in setOf("base-owned-sapling-ironwood", "base-external-sapling-ironwood")) {
            revealFlutter("Anyone who scans this can see this vault's Sapling activity.")
        }
        if (completeResponse && fixture.finalRound) {
            completeResponseToUsableHome()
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
        val selectedPayloadReadDelta = activity.selectedPayloadReads.get() - selectedPayloadReads
        val selectedPasscodePromptDelta = presentedPasscodes() - passcodePrompts
        check(authDelta == if (replay) 0 else 2)
        check(selectedPayloadReadDelta == if (replay) 0 else 1)
        check(selectedPasscodePromptDelta == if (replay) 0 else 1)
        return JSONObject()
            .put("case", fixture.case)
            .put("round", fixture.round)
            .put("replay", replay)
            .put("requestFrameCount", fixture.frames.size)
            .put("requestSha256", fixture.requestSha256)
            .put("acceptedFixtureResponseSha256", fixture.responseSha256)
            .put("protectedReadDelta", readDelta)
            .put("authenticationEventDelta", authDelta)
            .put("selectedPayloadReadDelta", selectedPayloadReadDelta)
            .put("selectedPasscodePromptDelta", selectedPasscodePromptDelta)
            .put("syntheticOsAuthenticationPromptDelta", 0)
            .put("responseMatrices", frameEvidence)
            .put("decodedResponseFrames", decodedFrames)
            .put("displayedResponseFrames", uiFrames)
            .put("responsePixelEvidence", "ZXing native-matrix raster and displayed screenshot crop")
            .put("responseCryptographicVerification", "pending-independent-host-verifier")
    }

    private fun verifyVotingRoundReview(case: String) {
        val expected = targetContext.assets.open("signing-round-v1/$case/rounds/000-review.json")
            .use { JSONObject(it.readBytes().toString(Charsets.UTF_8)) }
        check(expected.getString("schema") == "vault.recoverable-voting-app-review.v1")
        check(expected.getString("sourceIndexSha256") ==
            "44ed1c1f7072dd6e48cd760405a2708c9327e7db699509c918db2b44667823bc")
        check(expected.getLong("feeZat") == 0L && expected.getLong("totalLeavingZat") == 0L)
        revealFlutter("Voting power · Round 1 of 1")
        revealFlutter("Voting power ${formatZat(expected.getLong("delegatedAmountZat"))} ${fixtureAmountUnit()}")
        revealFlutter("Delegation recipient, ${fullAddressLabel(expected.getString("hotkeyAddress")).removePrefix("Full address, ")}")
        revealFlutter("No funds are sent")
        revealFlutter("Account\n${checkNotNull(currentBaseWalletName)}")
        revealFlutter("Type\nVoting")
        revealFlutter("Network\nZcash testnet")
        revealFlutter("Voting round\n${expected.getString("roundName")}")
        revealFlutter("Snapshot height\n${reviewBlockHeight(expected.getLong("snapshotHeight"))}")
        revealFlutter("Round name and snapshot are from Vizor Wallet.")
        clickFlutter(FlutterControlId.REVIEW_DELEGATION_DETAILS)
        revealFlutter(checkNotNull(currentBaseWalletName))
        revealFlutter("Zcash testnet")
        revealFlutter("Voting power")
        revealFlutter("${formatZat(expected.getLong("delegatedAmountZat"))} ${fixtureAmountUnit()}")
        revealFlutter("Amount before rounding")
        revealFlutter("${formatZat(expected.getLong("rawAmountZat"))} ${fixtureAmountUnit()}")
        val members = expected.getJSONArray("memberDelegatedAmountsZat")
        check(members.length() == expected.getInt("memberCount"))
        if (members.length() > 1) repeat(members.length()) { index ->
            revealFlutter("Part ${index + 1} of ${members.length()}")
            revealFlutter("${formatZat(members.getLong(index))} ${fixtureAmountUnit()}")
        }
        revealFlutter("Snapshot height")
        revealFlutter(reviewBlockHeight(expected.getLong("snapshotHeight")))
        revealFlutter("Delegation recipient, ${fullAddressLabel(expected.getString("hotkeyAddress")).removePrefix("Full address, ")}")
        clickFlutterLabel("Back to review")
        awaitReviewAfterDetails("Sign vote")
    }

    private fun openSigningRoundHiddenContext(activity: E2EMainActivity): JSONObject {
        val baseWalletName = checkNotNull(currentBaseWalletName)
        val reads = E2EVaultKeys.protectedReads.get()
        val auth = activity.testAuth.snapshot().length()
        openFlutterSettings()
        revealFlutter("Open hidden vault")
        clickFlutter(FlutterControlId.PASSPHRASE_ENTRY)
        await { descendants(activity.window.decorView).any { it is AndroidPassphraseOverlay } }
        mainNow {
            val overlay = descendants(activity.window.decorView)
                .filterIsInstance<AndroidPassphraseOverlay>()
                .single()
            val inputs = passphraseInputs(overlay)
            check(inputs.map { it.contentDescription.toString() } == listOf("Extra word", "Confirm extra word"))
            checkPassphraseInputPrivacy(inputs)
            inputs[0].setText("Café")
            inputs[1].setText("Cafe\u0301")
        }
        check(flutterNode("Café") == null && flutterNode("Cafe\u0301") == null)
        click(activity, R.id.vault_native_passphrase_open)
        awaitFlutter("Close hidden vault")
        awaitFlutterActions(FlutterControlId.PASSPHRASE_ENTRY)
        check(flutterNode("Hidden vault opened.") == null)
        mainNow {
            check(descendants(activity.window.decorView).none { it is AndroidPassphraseOverlay })
            check(activity.nativeVault.passphraseContextKind() == AndroidPassphraseContextKind.PASSPHRASE)
        }
        val events = activity.testAuth.snapshot()
        check(events.length() == auth)
        check(E2EVaultKeys.protectedReads.get() == reads + 1)
        clickFlutter(FlutterControlId.ACTION_BACK)
        awaitLockedHome()
        check(flutterNode(FlutterControlId.HOME_WALLET_NAME)?.contentDescription?.toString() == "Hidden vault")
        check(flutterNode(baseWalletName) == null)
        check(flutterNode("Close hidden vault now")?.let { it.isVisibleToUser && it.isEnabled && it.isClickable } == true)
        return JSONObject()
            .put("protectedReads", 1)
            .put("passcodePresentations", 0)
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
        var alignmentHops = 0
        signingRoundFrameCaptureProgress = progress
            .put("frameCount", total)
            .put("alignmentHopLimit", total)
            .put("alignmentHops", alignmentHops)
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
                    if (observed != null) {
                        check(observed.second == total && observed.first in 1..total) {
                            "Unexpected signing-round response ordinal or count"
                        }
                    }
                    lastObserved = observed?.let { it.first to it.second }
                    observed?.let { it.first == expectedOrdinal && it.second == total } == true
                }
                completed = true
            } finally {
                traceTransition("$event-await-observed", lastObserved, expectedOrdinal, transition, captureIndex, completed)
            }
        }
        fun pausedWitness(): Boolean =
            flutterNode(FlutterControlId.QR_PLAY, action = true) != null &&
                flutterNode(FlutterControlId.QR_PAUSE) == null

        fun alignOrdinal(
            event: String,
            expectedOrdinal: Int,
            captureIndex: Int = 0,
        ): Triple<Int, Int, AccessibilityNodeInfo> {
            check(expectedOrdinal in 1..total)
            stage = "signing-round capture $event align expected=$expectedOrdinal count=$total captureIndex=$captureIndex"
            traceTransition("$event-align-enter", observeOrdinal(), expectedOrdinal,
                transition = alignmentHops, captureIndex = captureIndex)
            while (true) {
                check(total == 1 || pausedWitness()) { "Signing-round QR is not paused" }
                val observed = current() ?: error("Missing paused signing-round response ordinal")
                check(observed.second == total && observed.first in 1..total) {
                    "Unexpected signing-round response ordinal or count"
                }
                if (observed.first == expectedOrdinal) return observed
                // Share the original one-cycle normalization allowance across
                // the whole response, including any rejected capture retry.
                check(total > 1 && alignmentHops < total) {
                    "Signing-round response alignment hop budget exhausted"
                }
                val transition = alignmentHops++
                progress.put("alignmentHops", alignmentHops)
                val next = if (observed.first == total) 1 else observed.first + 1
                traceTransition("$event-next-before", observed.first to observed.second, next,
                    transition = transition, captureIndex = captureIndex)
                clickFlutter(FlutterControlId.QR_NEXT_FRAME)
                traceTransition("$event-next-returned", observeOrdinal(), next,
                    transition = transition, captureIndex = captureIndex)
                awaitOrdinal(event, next, transition = transition, captureIndex = captureIndex)
            }
        }

        if (total > 1) {
            traceTransition("pause-before", observeOrdinal())
            clickFlutter(FlutterControlId.QR_PAUSE)
            await { pausedWitness() }
            traceTransition("pause-returned", observeOrdinal())
        }
        alignOrdinal("normalize", 1)

        mainNow { activity.window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
        try {
            for (index in 1..total) {
                val expectedFrame = expected.getString(index - 1)
                var matched: JSONObject? = null
                for (attemptIndex in 0 until 30) {
                    val observedBefore = alignOrdinal("capture-index", index, captureIndex = index)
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
        check(canonicalPairedPath && targetContext.packageName == "com.keplr.vizor.vault.e2e")
        check(namespace.matches(Regex("^[a-f0-9]{32}$")))
        check(name in setOf(
            "response-native-matrices.json", "response-pre-decode-diagnostic.json",
            "response-failure-diagnostic.json",
        ))
        val directory = activity.filesDir.toPath().resolve("vault-canonical-paired").resolve(namespace)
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

    private fun runReceiveIssuance(report: Bundle) {
        check(targetContext.packageName == "com.keplr.vizor.vault.e2e")
        val activity = startActivitySync(
            fixtureIntent().putExtra("vaultMultiWalletStoreMode", true)
                .putExtra("vaultPublicRecoveryFixture", true)
                .putExtra("vaultE2ERootNamespace", "receive-issuance-${java.util.UUID.randomUUID()}")
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        ) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()
        verifyAppNavigation(activity)
        enterAndRestore(activity)
        awaitLockedHome()
        val baseWalletName = checkNotNull(currentBaseWalletName)
        val reads = E2EVaultKeys.protectedReads.get()
        val authentication = activity.testAuth.snapshot().length()
        val directory = java.io.File(activity.filesDir, "receive-issuance").apply { mkdirs() }
        fun pixels(name: String) {
            mainNow { activity.window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
            try {
                Thread.sleep(200)
                val bitmap = checkNotNull(uiAutomation.takeScreenshot())
                try {
                    java.io.File(directory, "receive-$name.png").outputStream().use {
                        check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it))
                    }
                } finally {
                    bitmap.recycle()
                }
            } finally {
                mainNow { activity.window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE) }
            }
        }
        fun capture(name: String): String {
            stage = "receive issuance $name"
            await { flutterNode(FlutterControlId.RECEIVE_ADDRESS_QR) != null }
            pixels(name)
            var addressNode: AccessibilityNodeInfo? = null
            for (attempt in 0..<40) {
                val visible = flutterNode(FlutterControlId.RECEIVE_ADDRESS_VALUE)
                if (visible != null && visible.isVisibleToUser) {
                    addressNode = visible
                    break
                }
                if (!scrollFlutterForward()) swipeFlutter(forward = true)
                Thread.sleep(150)
            }
            val node = checkNotNull(addressNode) { "The displayed address is not reachable" }
            val address = listOfNotNull(node.text, node.contentDescription).map { it.toString() }
                .distinct().single { it.matches(Regex("(u|utest)1[023456789acdefghjklmnpqrstuvwxyz]+")) }
            check(flutterNode("Enter a vault’s PIN") == null)
            return address
        }
        clickFlutter(FlutterControlId.HOME_SHOW_MY_ADDRESS)
        val original = capture("original")
        clickFlutter(FlutterControlId.RECEIVE_ADDRESS_ROTATE)
        val rotated = capture("rotated")
        check(original != rotated)
        mainNow { activity.unifiedAddressFixture = "rotated_external" }
        clickFlutter(FlutterControlId.HOME_CHECK_RECEIVE_ADDRESS)
        allowSigningRoundCameraIfPrompted()
        awaitFlutter("This address belongs to $baseWalletName")
        await { activity.unifiedCaptures.addressReleaseReady(0) }
        mainNow { activity.unifiedCaptures.completeAddress(0) }
        pixels("check-confirmed")
        clickFlutter(FlutterControlId.RESPONSE_HIDE_HOME)
        awaitSigningRoundHome(expectedOwners = 0)
        check(E2EVaultKeys.protectedReads.get() == reads)
        check(activity.testAuth.snapshot().length() == authentication)
        java.io.File(directory, "visible.json").writeText(JSONArray(listOf(original, rotated)).toString())
        report.putString("receiveIssuanceDirectory", directory.absolutePath)
        report.putBoolean("plainAddressVerifiedWithoutProtectedReads", true)
        finish(Activity.RESULT_OK, report)
    }

    private fun runUnifiedScanSupplement(report: Bundle) {
        check(targetContext.packageName == "com.keplr.vizor.vault.e2e")
        val activity = startActivitySync(
            fixtureIntent()
                .putExtra("vaultMultiWalletStoreMode", true)
                .putExtra("vaultPublicRecoveryFixture", true)
                .putExtra("vaultE2ERootNamespace", "unified-address-${java.util.UUID.randomUUID()}")
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        ) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()
        verifyAppNavigation(activity)
        enterAndRestore(activity)
        awaitSharedSpendHome()
        val baseWalletName = checkNotNull(currentBaseWalletName)
        val reads = E2EVaultKeys.protectedReads.get()
        val authentication = activity.testAuth.snapshot().length()
        val results = JSONArray()
        for (name in listOf("rotated_external", "internal_change", "other_account")) {
            stage = "unified address $name through Home Scan Request"
            mainNow { activity.unifiedAddressFixture = name }
            clickFlutter(FlutterControlId.ACTION_SCAN_REQUEST)
            allowSigningRoundCameraIfPrompted()
            val title = when (name) {
                "rotated_external" -> "This address belongs to $baseWalletName"
                "internal_change" -> "This is a change address"
                else -> "Address not confirmed"
            }
            awaitFlutter(title)
            val expectedAddress = mainNowResult {
                activity.addressCaptures.snapshot().getJSONObject(results.length()).getString("address")
            }
            revealFlutter(fullAddressLabel(expectedAddress))
            if (name != "rotated_external")
                check(flutterNode("This address belongs to $baseWalletName") == null)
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
        // owner. Do not mistake the Home Scan Request action for its heading.
        awaitFlutterScreenText(FlutterScreenId.REQUEST_SCAN, "Scan a request")
        awaitFlutterActions(FlutterControlId.REQUEST_CANCEL)
        check(flutterNode(FlutterControlId.ACTION_SCAN_REQUEST, action = true) == null)
        awaitUnsupportedScanMessage(report)
        clickFlutter(FlutterControlId.REQUEST_CANCEL)
        awaitSigningRoundHome(expectedOwners = 0)
        await { activity.allUnifiedCapturesReleased() }
        mainNow { activity.unifiedCaptures.completeRejected(activity) }
        openFlutterSettings()
        awaitFlutterScreen(FlutterScreenId.SETTINGS)
        check(NativeBridge.signerNetwork() == fixtureNetworkTarget)
        val settings = checkNotNull(flutterScreenNode(FlutterScreenId.SETTINGS))
        check(flutterTextNode(settings, "Network") == null)
        clickFlutter(FlutterControlId.ACTION_BACK)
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
            .put("unknownCancelled", true).put("settingsAccessibleAfterCancel", true)
            .put("additionalProtectedReads", E2EVaultKeys.protectedReads.get() - reads)
            .put("finalNative", mainNowResult { activity.unifiedRuntimeDiagnostic() }).toString())
        finish(Activity.RESULT_OK, report)
    }

    private fun awaitUnsupportedScanMessage(report: Bundle) {
        val message = "This QR isn't a request or address from your wallet app."
        val guidance = "Keep the camera on your wallet app's QR until it finishes."
        // Flutter's Android bridge combines a semantic label and its value in
        // one node. Compare complete public phrases within the scanner only.
        val expected = setOf(message, guidance)
        var guidancePublished = false
        fun includesStatus(node: AccessibilityNodeInfo): Boolean {
            if (node.isVisibleToUser && node.packageName?.toString() == targetContext.packageName) {
                val values = listOfNotNull(node.text?.toString(), node.contentDescription?.toString())
                if (values.any { value ->
                    val fields = value.split("\n", ", ").map(String::trim).toSet()
                    guidancePublished = guidancePublished || guidance in fields
                    message in fields && fields.all { it in expected }
                }) return true
            }
            return (0 until node.childCount).any { child ->
                node.getChild(child)?.let(::includesStatus) == true
            }
        }
        try {
            await { flutterScreenNode(FlutterScreenId.REQUEST_SCAN)?.let(::includesStatus) == true }
        } catch (failure: Throwable) {
            report.putBoolean("unsupportedScanGuidancePublished", guidancePublished)
            throw failure
        }
    }

    private fun runSigningRoundPath(report: Bundle) {
        check(targetContext.packageName == "com.keplr.vizor.vault.e2e")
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
                .put("protectedReads", 0)
                .put("passcodePresentations", 0)
        } else null
        E2EVaultKeys.protectedReads.set(0)
        activity.selectedPayloadReads.set(0)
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
            check(activity.selectedPayloadReads.get() == 1)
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
            check(activity.selectedPayloadReads.get() == 2)
            check(activity.appFaultCounters.finishCalls.get() == 2)
        } else if (continuationOnly) {
            cases.put(presentSigningRound(activity, linked0, replay = false))
            cases.put(presentSigningRound(activity, linked1, replay = false))
            check(activity.selectedPayloadReads.get() == 2)
            check(activity.appFaultCounters.finishCalls.get() == 2)
        } else {
            cases.put(presentSigningRound(activity, ordinary, replay = false))

            stage = "signing-round future child rejected before parent"
            val selectedReadsBeforeBadStage = activity.selectedPayloadReads.get()
            activity.twoAppRequestFrames = linked1.frames
            scrollFlutterToTop()
            clickFlutter(FlutterControlId.ACTION_SCAN_REQUEST)
            awaitFlutterScreenText(FlutterScreenId.REQUEST_SCAN, "This payment can't be signed here")
            check(activity.selectedPayloadReads.get() == selectedReadsBeforeBadStage)
            clickFlutter(FlutterControlId.ACTION_CLOSE_REQUEST)
            awaitSigningRoundHome(expectedOwners = 0)

            cases.put(presentSigningRound(activity, linked0, replay = false))
            cases.put(presentSigningRound(activity, linked1, replay = false))
            cases.put(presentSigningRound(activity, signingRoundAsset("base-owned-sapling-ironwood", 0), replay = false))
            cases.put(presentSigningRound(activity, signingRoundAsset("base-external-sapling-ironwood", 0), replay = false))
            check(activity.selectedPayloadReads.get() == 5)
            check(activity.appFaultCounters.finishCalls.get() == 5)
        }
        var hiddenBackgroundEvidence: JSONObject? = null
        if (hiddenOnly) {
            val selectedReads = activity.selectedPayloadReads.get()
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
            check(activity.selectedPayloadReads.get() == selectedReads)
            check(activity.testAuth.snapshot().toString() == authentication)
            hiddenBackgroundEvidence = JSONObject()
                .put("restoredBase", true)
                .put("ownerAbsent", true)
                .put("additionalProtectedReads", 0)
                .put("additionalSelectedPayloadReads", 0)
                .put("additionalAuthenticationPresentations", 0)
        }
        report.putString(
            "signingRoundEvidence",
            JSONObject()
                .put("schema", "vault.android-signing-round-app-e2e.v2")
                .put("syntheticOnly", org.json.JSONArray(listOf(
                    "vault custody", "public fixture passcode", "decoded camera frames",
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
        check(targetContext.packageName == "com.keplr.vizor.vault.e2e")
        val scenario = checkNotNull(walkthroughCase)
        walkthroughDirectory = java.io.File(targetContext.filesDir, "walkthrough-r3/$walkthroughRun").apply {
            check(!exists()); check(mkdirs())
        }
        var failureType: String? = null
        var failureDiagnostic: JSONObject? = null
        try {
            configureFixtureNetwork(report)
            val activity = startActivitySync(Intent(targetContext, E2EMainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK).putExtra("vaultWalkthroughR3", true)
                .putExtra("vaultCameraPath", scenario == "permission-settings")) as E2EMainActivity
            currentActivity = activity
            check(activity.walkthroughR3 && !activity.creationMode)
            check(activity.recoveryNativeOverride == null)
            if (scenario == "cold-observe") walkthroughColdObserve(activity)
            else {
                check(!Files.exists(activity.testRoot.resolve("vault/vault.bin")))
                if (scenario.startsWith("backup-") || scenario in setOf("words-home", "words-screen-off",
                        "save-reuses-setup-authorization", "kill-words")) walkthroughRecovery(activity, scenario)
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
            mainNow { activity.clearGeneratedWords() }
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
            "protection" to "Readiness check result", "locked" to "Wallet locked",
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
            .put("syntheticPasscodeOverlay", activity.testAuth.overlay?.isShown == true)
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
                if (mainValue { activity.testAuth.overlay?.isShown == true }) {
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
        launchFlutterRestoration(activity)
        enterAndRestore(activity)
        allow(activity)
        walkthroughPublicFixture = true // Only the fixed23 abandon + art path above; no create call.
        walkthroughAwaitHome(activity, normalUnlock = true)
        check(activity.walkthroughGeneratedCreates() == 0)
        selectFixtureNetworkAfterWalletReady()
        walkthroughCheckpoint("public_restored_home")
    }

    private fun walkthroughAnswer(activity: E2EMainActivity, wrong: Boolean) {
        repeat(if (wrong) 1 else 24) { expected ->
            mainNow {
                val index = activity.answerGeneratedQuiz(wrong)
                if (!wrong) check(index == expected + 1)
            }
            waitForIdleSync()
        }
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
        await { activity.walkthroughGeneratedCreates() == 1 && activity.hasGeneratedWords() }
        SetupBackupUi(this).revealWords()
        if (scenario in setOf("words-home", "words-screen-off", "kill-words")) {
            check(mainValue { activity.window.attributes.flags and
                android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON != 0 })
            if (scenario == "kill-words") { walkthroughKillCheckpoint(activity, "words"); return }
            walkthroughCheckpoint(scenario, waitForHost = true) // Host records dumpsys and actual Home/Power.
            await { !recoveryOwnerActive(activity) }
            check(!activity.hasGeneratedWords())
            walkthroughSensitive = false
            awaitFlutterScreen(FlutterScreenId.WELCOME)
            awaitFlutter("Vault setup stopped when Vizor Vault left the screen. Nothing was saved. Start setup again.")
            check(mainValue { activity.window.attributes.flags and
                android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON == 0 })
            return
        }
        click(activity, R.id.vault_native_recovery_primary)
        if (scenario.startsWith("backup-exhaust-")) {
            repeat(3) { walkthroughAnswer(activity, wrong = true) }
            walkthroughChecks(activity, listOf(24 to 2, 24 to 1, 25 to 0))
            check(activity.hasGeneratedWords())
            check(mainValue { descendants(activity.window.decorView).none { it is NativeSecretWordCell } })
            if (scenario == "backup-exhaust-restart") {
                click(activity, R.id.vault_native_recovery_primary)
                check(activity.walkthroughGeneratedCreates() == 1 && activity.hasGeneratedWords())
                click(activity, R.id.vault_native_recovery_close)
            } else {
                if (scenario == "backup-exhaust-back") {
                    check(uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_BACK))
                } else click(activity, R.id.vault_native_recovery_close)
            }
            await { !recoveryOwnerActive(activity) }
            check(!activity.hasGeneratedWords())
            walkthroughSensitive = false
            if (scenario != "backup-exhaust-restart") {
                awaitFlutterScreen(FlutterScreenId.WELCOME)
                awaitFlutterActions(FlutterControlId.SETUP_CREATE)
                check(flutterNode("Vault setup cancelled.") == null)
            } else {
                // Ordinary cancellation returns to the usable preparation result.
                awaitFlutter("You confirm")
                awaitFlutterActions(FlutterControlId.SETUP_CREATE)
                check(flutterScreenNode(FlutterScreenId.WELCOME) == null)
                check(flutterNode("Vault setup cancelled.") == null)
            }
            check(flutterNode("Vault setup stopped when Vizor Vault left the screen. Nothing was saved. Start setup again.") == null)
            check(!Files.exists(activity.testRoot.resolve("vault/vault.bin")))
            walkthroughCheckpoint("backup_final_flutter_" +
                if (scenario == "backup-exhaust-restart") "protection_cancelled" else "welcome_silent")
            return
        }
        val misses = when (scenario) {
            "backup-retry-save" -> {
                walkthroughAnswer(activity, wrong = true)
                listOf(24 to 2)
            }
            "backup-show-again" -> {
                repeat(3) { walkthroughAnswer(activity, wrong = true) }
                val exhausted = listOf(24 to 2, 24 to 1, 25 to 0)
                walkthroughChecks(activity, exhausted)
                click(activity, R.id.vault_native_recovery_primary)
                check(activity.walkthroughGeneratedCreates() == 1)
                click(activity, R.id.vault_native_recovery_primary)
                exhausted
            }
            else -> emptyList()
        }
        val remaining = if (scenario == "backup-retry-save") 2 else 3
        walkthroughAnswer(activity, wrong = false)
        val expected = misses + List(23) { 1 to remaining } + (0 to remaining)
        walkthroughChecks(activity, expected)
        val promptsBeforeSave = activity.testAuth.snapshot().length()
        SetupBackupUi(this).save()
        await { !recoveryOwnerActive(activity) }
        check(activity.testAuth.snapshot().length() == promptsBeforeSave)
        if (scenario == "save-reuses-setup-authorization")
            walkthroughCheckpoint("save_reused_checked_setup_authorization")
        check(!activity.hasGeneratedWords())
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
            awaitFlutter("This payment can't be signed here")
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
        completeResponseToUsableHome()
        walkthroughAwaitHome(activity)
        walkthroughCheckpoint("response_done_home")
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
        check(targetContext.packageName == "com.keplr.vizor.vault.e2e")
        val root = targetContext.noBackupFilesDir.toPath().resolve("e2e-recovery")
        Files.deleteIfExists(root.resolve("vault/vault.bin"))
        Files.deleteIfExists(root.resolve("vault/vault.expected"))
        Files.deleteIfExists(root.resolve("key-marker"))
        val activity = startActivitySync(
            fixtureIntent().putExtra("vaultMultiWalletStoreMode", true)
                .putExtra("vaultE2ERootNamespace", "signing-lifetime-${java.util.UUID.randomUUID()}")
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        ) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()

        stage = "signing-round lifetime public fixture restoration"
        verifyAppNavigation(activity)
        enterAndRestore(activity)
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
            val rootLoads = E2EVaultKeys.protectedReads.get()
            val selectedReads = activity.selectedPayloadReads.get()
            check(uiAutomation.performGlobalAction(
                android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_HOME,
            ))
            await { !activity.hasWindowFocus() && !activity.nativeVault.isBusy }
            await { !activity.signingRoundRuntimeDiagnostic().getBoolean("ownerPresent") }
            targetContext.startActivity(Intent(activity.intent).addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT,
            ))
            await { activity.hasWindowFocus() }
            await { descendants(activity.window.decorView).any { it is WalletPasscodeOverlay && it.isShown } }
            assertNativeOwnerAbsent()
            check(activity.selectedPayloadReads.get() == selectedReads)
            enterPublicTestWalletPasscode(activity, setPasscode = false, unlock = true)
            awaitSigningRoundHome(expectedOwners = 0)
            assertNativeOwnerAbsent()
            check(E2EVaultKeys.protectedReads.get() == rootLoads + 1)
            check(activity.selectedPayloadReads.get() == selectedReads)
        }

        stage = "signing-round review closes on actual Home background"
        activity.twoAppRequestFrames = ordinary.frames
        scrollFlutterToTop()
        clickFlutter(FlutterControlId.ACTION_SCAN_REQUEST)
        awaitFlutterScreenText(FlutterScreenId.REVIEW, "Review payment")
        check(E2EVaultKeys.protectedReads.get() == 0)
        check(activity.testAuth.snapshot().length() == 0)
        backgroundAndReturn()
        check(E2EVaultKeys.protectedReads.get() == 1)
        check(activity.testAuth.snapshot().length() == 0)

        stage = "signing-round synthetic credential signs while active"
        cases.put(presentSigningRound(
            activity,
            ordinary,
            replay = false,
            completeResponse = false,
        ))
        check(E2EVaultKeys.protectedReads.get() == 3)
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
        check(E2EVaultKeys.protectedReads.get() == 4)
        check(activity.testAuth.snapshot().toString() == authentication.toString())

        report.putString(
            "signingRoundLifetimeEvidence",
            JSONObject()
                .put("schema", "vault.android-signing-round-lifetime-e2e.v1")
                .put("syntheticOnly", org.json.JSONArray(listOf(
                    "vault custody", "authentication", "decoded camera frames",
                )))
                .put("network", "testnet")
                .put("pairingSha256", pairingSha256)
                .put("reviewBackgroundOwnerAbsent", true)
                .put("reviewBackgroundProtectedReads", 1)
                .put("reviewBackgroundAuthenticationEvents", 0)
                .put("signedCases", cases)
                .put("signProtectedReads", 2)
                .put("signAuthenticationEvents", authentication)
                .put("doneRetainedResponse", true)
                .put("responseBackgroundOwnerAbsent", true)
                .put("responseBackgroundAdditionalProtectedReads", 1)
                .put("responseBackgroundAdditionalAuthenticationEvents", 0)
                .put("reviewBackgroundSelectedPayloadReads", 0)
                .put("responseBackgroundAdditionalSelectedPayloadReads", 0)
                .put("viewingUnlocks", 2)
                .put("physicalAuthenticationClaim", false)
                .toString(),
        )
        activity.twoAppRequestFrames = null
        finish(Activity.RESULT_OK, report)
    }


    private fun runColdEntryPath(report: Bundle) {
        check(targetContext.packageName == "com.keplr.vizor.vault.e2e")
        val root = targetContext.noBackupFilesDir.toPath().resolve("e2e-recovery")
        check(Files.exists(root.resolve("multi-wallet/wallets.bin"))) {
            "Cold-entry lane requires custody persisted by an earlier process"
        }
        val checkpointPath = root.resolve("restore-entry-checkpoint.json")
        check(Files.isRegularFile(checkpointPath, java.nio.file.LinkOption.NOFOLLOW_LINKS)) {
            "Cold-entry lane requires the exact restore-entry checkpoint"
        }
        val checkpoint = JSONObject(Files.readAllBytes(checkpointPath).toString(Charsets.UTF_8))
        check(checkpoint.getString("schema") == "vault.android-restore-entry-checkpoint.v2")
        val expectedRecordSha256 = checkpoint.getString("recordSha256")
        val expectedAccountSha256 = checkpoint.getString("accountSha256")
        val originalProcessId = checkpoint.getInt("processId")
        check(originalProcessId != android.os.Process.myPid()) {
            "Cold reopen must run in a different app process"
        }
        check(sha256(Files.readAllBytes(root.resolve("multi-wallet/root.bin"))) == checkpoint.getString("rootEnvelopeSha256"))
        check(sha256(Files.readAllBytes(root.resolve("key-marker"))) == checkpoint.getString("keyMarkerSha256"))
        val recordBefore = sha256(Files.readAllBytes(root.resolve("multi-wallet/wallets.bin")))
        check(recordBefore == expectedRecordSha256)
        E2EVaultKeys.protectedReads.set(0)
        var activity = startActivitySync(
            fixtureIntent().addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        ) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()

        stage = "cold entry current wallet PIN"
        await { descendants(activity.window.decorView).any { it is WalletPasscodeOverlay && it.isShown } }
        val readsAtPrompt = E2EVaultKeys.protectedReads.get()
        check(NativeBridge.viewingStatus() != 0)
        enterPublicTestWalletPasscode(activity, setPasscode = false, unlock = true)
        awaitSharedSpendHome()
        check(NativeBridge.viewingStatus() == 0)
        val coldReads = E2EVaultKeys.protectedReads.get()
        check(coldReads > readsAtPrompt)
        check(activity.testAuth.snapshot().length() == 0)

        stage = "background resume locks before returning to PIN"
        check(uiAutomation.performGlobalAction(
            android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_HOME,
        ))
        await { NativeBridge.viewingStatus() != 0 }
        targetContext.startActivity(fixtureIntent().addFlags(
            Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT,
        ))
        await { activity.hasWindowFocus() }
        await { descendants(activity.window.decorView).any { it is WalletPasscodeOverlay && it.isShown } }
        check(flutterNode(FlutterControlId.ACTION_SCAN_REQUEST, action = true) == null)
        enterPublicTestWalletPasscode(activity, setPasscode = false, unlock = true)
        awaitSharedSpendHome()
        check(NativeBridge.viewingStatus() == 0)
        check(activity.testAuth.snapshot().length() == 0)
        val resumeProtectedReads = E2EVaultKeys.protectedReads.get()
        check(resumeProtectedReads > coldReads)

        stage = "cold entry exact restored account reveal"
        val coldAccountSha256 = revealAccountExportHash(activity)
        check(coldAccountSha256 == expectedAccountSha256)
        val recordAfter = sha256(Files.readAllBytes(root.resolve("multi-wallet/wallets.bin")))
        check(recordAfter == expectedRecordSha256)

        report.putString("coldEntryEvidence", JSONObject()
            .put("schema", "vault.android-cold-entry-viewing.v2")
            .put("syntheticOnly", true)
            .put("persistedCustody", true)
            .put("originalProcessId", originalProcessId)
            .put("processId", android.os.Process.myPid())
            .put("rootReadsAtPrompt", readsAtPrompt)
            .put("coldRootReads", coldReads)
            .put("coldUnlockPIN", true)
            .put("viewingStatusAfterColdBootstrap", NativeBridge.viewingStatus())
            .put("resumeProtectedReads", resumeProtectedReads)
            .put("resumeUnlockPIN", true)
            .put("backgroundLocked", true)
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
        check(targetContext.packageName == "com.keplr.vizor.vault.e2e")
        val root = targetContext.noBackupFilesDir.toPath().resolve("e2e-recovery")
        Files.createDirectories(root.resolve("vault"))
        listOf("vault/vault.bin", "vault/vault.expected", "key-marker", "multi-wallet/wallets.bin", "multi-wallet/root.bin", "multi-wallet/attempts.bin", "restore-entry-checkpoint.json")
            .forEach { Files.deleteIfExists(root.resolve(it)) }

        val activity = startActivitySync(
            fixtureIntent().addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        ) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()

        stage = "cancel clears actual system recovery input"
        awaitFlutter("Restore from secret passphrase")
        launchFlutterRestoration(activity)
        lateinit var cancelledInput: EditText
        mainNow {
            cancelledInput = recoveryWordInput(activity.window.decorView)
            cancelledInput.setText("aban")
            check(cancelledInput.text.toString() == "aban")
        }
        click(activity, R.id.vault_native_recovery_close)
        await { !recoveryOwnerActive(activity) }
        mainNow { check(cancelledInput.text.isEmpty()) }
        awaitFlutter("You confirm")
        awaitFlutterActions(FlutterControlId.SETUP_RESTORE)
        check(flutterScreenNode(FlutterScreenId.WELCOME) == null)
        check(flutterNode("Vault setup cancelled.") == null)
        mainNow {
            check(activity.lastInventoryState == VaultInventoryState.EMPTY)
            check(!activity.nativeVault.isBusy && !activity.nativeVault.hasCleanupFault)
            check(!AndroidVaultStorageGate.process.hasForeignOwner(null))
            check(activity.testAuth.overlay?.isShown != true)
            check(descendants(activity.window.decorView).none { it is WalletPasscodeOverlay })
        }

        stage = "background clears accepted and partially typed recovery input"
        clickFlutter(FlutterControlId.SETUP_RESTORE)
        enterPublicTestWalletPasscode(activity)
        await { descendants(activity.window.decorView).any {
            it.id == R.id.vault_native_recovery_word_input && it.isShown
        } }
        enterWord(activity, "abandon")
        lateinit var backgroundInput: EditText
        mainNow {
            backgroundInput = recoveryWordInput(activity.window.decorView)
            backgroundInput.setText("ar")
        }
        check(uiAutomation.performGlobalAction(
            android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_HOME,
        ))
        await { !recoveryOwnerActive(activity) }
        mainNow { check(backgroundInput.text.isEmpty()) }
        targetContext.startActivity(fixtureIntent().addFlags(
            Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT,
        ))
        await { activity.hasWindowFocus() }
        awaitFlutterScreen(FlutterScreenId.WELCOME)
        // Actual background retires transient presentation notices. Check the
        // returned setup destination/action, not the old native restore title.
        awaitFlutterActions(FlutterControlId.SETUP_RESTORE)
        mainNow {
            check(activity.lastInventoryState == VaultInventoryState.EMPTY)
            check(!activity.nativeVault.isBusy && !activity.nativeVault.hasCleanupFault)
            check(!AndroidVaultStorageGate.process.hasForeignOwner(null))
            check(activity.testAuth.overlay?.isShown != true)
            check(descendants(activity.window.decorView).none { it is WalletPasscodeOverlay })
        }
        check(!Files.exists(root.resolve("vault/vault.bin")))
        check(!Files.exists(root.resolve("vault/vault.expected")))

        stage = "actual welcome restore entry"
        launchFlutterRestoration(activity)

        stage = "system keyboard restore words and protected completion"
        verifyAtomicRestoreWordInput(activity, report)
        enterAndRestore(activity, acceptedWords = 3, report = report)
        // Restore has already committed after the current setup controls.
        mainNow { check(activity.testAuth.overlay?.isShown != true) }
        awaitSharedSpendHome()
        mainNow {
            check(activity.lastInventoryState == VaultInventoryState.LOCKED)
            check(!activity.nativeVault.isBusy && !activity.nativeVault.hasCleanupFault)
        }

        val recordPath = root.resolve("multi-wallet/wallets.bin")
        check(Files.isRegularFile(recordPath, java.nio.file.LinkOption.NOFOLLOW_LINKS))
        val recordBeforeReveal = sha256(Files.readAllBytes(recordPath))
        stage = "restored account reveal"
        val accountSha256 = revealAccountExportHash(activity)
        val recordAfterReveal = sha256(Files.readAllBytes(recordPath))
        check(recordAfterReveal == recordBeforeReveal)

        val checkpoint = JSONObject()
            .put("schema", "vault.android-restore-entry-checkpoint.v2")
            .put("processId", android.os.Process.myPid())
            .put("rootEnvelopeSha256", sha256(Files.readAllBytes(root.resolve("multi-wallet/root.bin"))))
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
            .put("schema", "vault.android-restore-entry.v2")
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

    private fun runSecurityLogCapture(appearance: SystemAppearance, report: Bundle) {
        check(targetContext.packageName == "com.keplr.vizor.vault.e2e")
        appearance.apply(this)
        val activity = startActivitySync(fixtureIntent().addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            .putExtra("vaultMultiWalletStoreMode", true)
            .putExtra("vaultPublicRecoveryFixture", true)
            .putExtra("vaultE2ERootNamespace", "security-log-${java.util.UUID.randomUUID()}")) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()
        awaitFlutterScreen(FlutterScreenId.WELCOME)
        launchFlutterRestoration(activity)
        enterAndRestore(activity)
        awaitFlutterScreen(FlutterScreenId.HOME)
        check(activity.walkthroughGeneratedCreates() == 0)
        val commands = activity.multiWalletCommandSnapshot()
        check(commands.indexOf("duplicate-check-6") >= 0 &&
            commands.indexOf("draft-14") > commands.indexOf("duplicate-check-6") &&
            commands.lastIndexOf("ack-4") > commands.indexOf("draft-14"))
        clickFlutter(FlutterControlId.SETTINGS_ENTRY)
        awaitFlutterScreen(FlutterScreenId.SETTINGS)
        revealFlutter("Security log")
        fun captureLogScreen(name: String) {
            // Only restored public fixture metadata is visible; production never clears FLAG_SECURE.
            val secure = android.view.WindowManager.LayoutParams.FLAG_SECURE
            val hadProtection = mainValue { activity.window.attributes.flags and secure != 0 }
            mainNow { activity.window.clearFlags(secure) }
            try {
                waitForIdleSync(); Thread.sleep(200)
                val bitmap = checkNotNull(uiAutomation.takeScreenshot())
                val file = activity.filesDir.resolve("$name-android-${appearance.wire}.png")
                try { file.outputStream().use { check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it)) } }
                finally { bitmap.recycle() }
                report.putString(name, file.absolutePath)
            } finally { if (hadProtection) mainNow { activity.window.addFlags(secure) } }
        }
        captureLogScreen("settings")
        clickFlutter(FlutterControlId.SETTINGS_SECURITY_LOG)
        awaitFlutter("Vault restored")
        awaitFlutter("Local events only. No amounts or addresses stored.")
        captureLogScreen("security-log")
    }

    /** Catalogs use actual public setup admission and the native credential check, never a prebuilt draft. */
    internal fun startCheckedRecoveryComponent(
        activity: E2EMainActivity, mode: AndroidRecoverySession.Mode,
    ): AndroidRecoveryOverlay {
        check(activity.multiWalletStoreMode && activity.intent.getBooleanExtra("vaultPublicRecoveryFixture", false))
        currentActivity = activity
        try {
            val action = if (mode == AndroidRecoverySession.Mode.CREATE)
                FlutterControlId.SETUP_CREATE else FlutterControlId.SETUP_RESTORE
            clickFlutter(action)
            continueFlutterPreparation(action)
            clickFlutter(action)
            enterPublicTestWalletPasscode(activity)
            if (mode == AndroidRecoverySession.Mode.CREATE) SetupBackupUi(this).revealWords()
            await { descendants(activity.window.decorView).filterIsInstance<AndroidRecoveryOverlay>()
                .any { it.isShown } }
            return mainNowResult {
                descendants(activity.window.decorView).filterIsInstance<AndroidRecoveryOverlay>().single { it.isShown }
            }
        } catch (failure: Throwable) {
            val cleanup = runCatching {
                mainNow { activity.finish() }
                awaitRecoveryComponentClosed(activity)
            }
            cleanup.exceptionOrNull()?.let(failure::addSuppressed)
            throw failure
        }
    }

    internal fun awaitRecoveryComponentClosed(activity: E2EMainActivity) {
        await { !recoveryOwnerActive(activity) }
    }

    private fun runVaultUnlockCapture(
        appearance: SystemAppearance, creating: Boolean, usePIN: Boolean,
        malformedExpectedEnabled: Boolean?, report: Bundle,
        afterPublicRestore: ((E2EMainActivity) -> Unit)? = null,
    ) {
        check(targetContext.packageName == "com.keplr.vizor.vault.e2e")
        appearance.apply(this)
        val launch = fixtureIntent().addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            .putExtra("vaultMultiWalletStoreMode", true)
            .putExtra("vaultPasswordCustodyCapture", true)
            .putExtra("vaultBiometricVisualAvailable", true)
            .putExtra("vaultPublicRecoveryFixture", creating)
            .apply {
                if (entryWaitingCapture) putExtra("vaultE2ERootNamespace", "entry-waiting-${java.util.UUID.randomUUID()}")
                if (afterPublicRestore != null) putExtra("vaultE2ERootNamespace", "public-presentation-${java.util.UUID.randomUUID()}")
            }
        var activity = startActivitySync(launch) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()
        val password = "PublicFixture1!"
        val publicPresentationOnly = afterPublicRestore != null
        var window = activity.window.decorView

        fun progress(label: String, fraction: Float) {
            stage = "setup progress $label at $fraction"
            if (fraction == 0.25f) {
                await { SetupLockUi(this).isVisible() }
                return
            }
            await {
                descendants(window).filterIsInstance<NativeSetupProgress>().any {
                    it.isShown && it.contentDescription == label &&
                        kotlin.math.abs(it.fraction - fraction) < 0.001f
                }
            }
        }
        fun capture(name: String) {
            if (entryWaitingCapture || publicPresentationOnly) return
            val secure = android.view.WindowManager.LayoutParams.FLAG_SECURE
            val hadProtection = mainNowResult {
                val active = activity.window.attributes.flags and secure != 0
                activity.window.clearFlags(secure)
                active
            }
            try {
                waitForIdleSync()
                Thread.sleep(250)
                val bitmap = checkNotNull(uiAutomation.takeScreenshot())
                val path = activity.filesDir.resolve("unlock-${appearance.wire}-$name.png")
                try {
                    path.outputStream().use { check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it)) }
                } finally { bitmap.recycle() }
                report.putString(name, path.absolutePath)
            } finally {
                if (hadProtection) mainNow { activity.window.addFlags(secure) }
            }
        }
        fun enterPassword(candidate: String) {
            await { descendants(window).filterIsInstance<WalletPasswordOverlay>().any { it.isShown } }
            mainNow {
                val overlay = descendants(window).filterIsInstance<WalletPasswordOverlay>().single { it.isShown }
                check(activity.window.attributes.flags and android.view.WindowManager.LayoutParams.FLAG_SECURE != 0)
                val fields = descendants(overlay).filterIsInstance<EditText>().filter { it.isShown }.toList()
                check(fields.size in 1..2)
                fields.forEach { it.setText(candidate) }
                val submit = descendants(overlay).filterIsInstance<Button>().first {
                    it.isShown && it.isEnabled && it.text.toString() == "Continue"
                }
                check(submit.performClick())
                check(fields.all { it.text.isEmpty() })
            }
        }

        val setup = if (creating) FlutterControlId.SETUP_CREATE else FlutterControlId.SETUP_RESTORE
        val lock = "Step 2 of 3: Lock"
        val backup = "Step 3 of 3: Back up"
        stage = "set up a vault credential"
        clickFlutter(setup)
        continueFlutterPreparation(setup)
        capture("prepare")
        clickFlutter(setup)
        progress(lock, 0.25f)
        capture("unlock-method")
        if (usePIN) {
            enterPublicTestWalletPasscode(activity,
                selectSetupBiometrics = !entryWaitingCapture && !publicPresentationOnly, captureSetupPage = { title, _ ->
                val setting = title == R.string.native_wallet_set
                progress(lock, if (setting) 0.5f else 0.75f)
                capture(if (setting) "set-pin" else "confirm-pin")
            })
        } else {
            selectWalletCredential(window, "Password", biometrics = !entryWaitingCapture && !publicPresentationOnly)
            progress(lock, 0.6f)
            await {
                activity.window.decorView.rootWindowInsets?.isVisible(
                    android.view.WindowInsets.Type.ime(),
                ) == true
            }
            capture("set-password")
            enterPassword(password)
        }
        // The fixture reports unavailable enrollment after the single method-page opt-in.
        // No second biometric-choice page is allowed.
        if (!entryWaitingCapture && !publicPresentationOnly) await { descendants(window).filterIsInstance<TextView>().any {
            it.isShown && it.text.toString() == activity.getString(R.string.native_biometric_setup_later)
        } }
        if (creating) {
            await { SetupBackupUi(this).introductionVisible() }
            capture("backup")
            report.putString("stream", "Public synthetic credential setup passed through Back up.\n")
            return
        }
        progress(backup, 0.08f)
        capture("restore-words")
        repeat(23) { enterWord(activity, "abandon") }
        enterWord(activity, "art")
        progress(backup, 1f)
        await { descendants(window).filterIsInstance<TextView>().any {
            it.isShown && it.text.toString() == "All 24 words entered."
        } }
        capture("restore-all-entered")
        click(activity, R.id.vault_native_recovery_primary)
        awaitFlutterScreen(FlutterScreenId.HOME)
        capture("restore-first-home")
        awaitSharedSpendHome()

        afterPublicRestore?.let { it(activity); return }

        if (entryWaitingCapture) {
            runEntryWaitingCapture(activity, appearance, usePIN, password, report)
            return
        }

        if (randomPersonaCapture) {
            fun editable(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
                if (node.isEditable) return node
                repeat(node.childCount) {
                    node.getChild(it)?.let { child -> editable(child)?.let { return it } }
                }
                return null
            }
            fun semanticDescription(id: FlutterControlId): String = checkNotNull(
                flutterNode(id)?.contentDescription?.toString(),
            ) { "Missing semantic description for ${id.value}" }
            fun currentPersona(): Pair<String, Int> {
                val homeName = semanticDescription(FlutterControlId.HOME_WALLET_NAME)
                check(homeName !in setOf("Wallet", "Vault 1", "Account 0", "Hidden vault")) {
                    "Generated persona used a fallback name: $homeName"
                }
                openFlutterSettings()
                awaitFlutterScreenText(FlutterScreenId.SETTINGS, "Settings")
                val settings = semanticDescription(FlutterControlId.SETTINGS_NAME)
                check(settings.startsWith("$homeName.")) {
                    "Settings persona did not retain the Home name"
                }
                val picture = Regex("(?:^|[.,] )Profile (0[1-9]|1[0-5])(?:[.,]|$)")
                    .find(settings)?.groupValues?.get(1)?.toInt()
                    ?: error("Settings persona has no generated picture 1..15")
                return homeName to picture
            }

            val generated = currentPersona()
            report.putString("generatedName", generated.first)
            report.putInt("generatedAvatar", generated.second)
            clickFlutter(FlutterControlId.ACTION_BACK)
            awaitFlutterScreen(FlutterScreenId.HOME)
            capture("random-name-home")
            openFlutterSettings()
            awaitFlutterScreenText(FlutterScreenId.SETTINGS, "Settings")
            clickFlutter(FlutterControlId.SETTINGS_NAME)
            awaitFlutter("Name and picture")
            check(checkNotNull(editable(checkNotNull(
                flutterNode(FlutterControlId.SETTINGS_NAME_INPUT),
            ))).text?.toString() == generated.first)
            capture("random-name-settings-profile")
            clickFlutter(FlutterControlId.ACTION_BACK)
            awaitFlutterScreenText(FlutterScreenId.SETTINGS, "Settings")
            clickFlutter(FlutterControlId.ACTION_BACK)
            awaitFlutterScreen(FlutterScreenId.HOME)

            stage = "generated persona survives activity reopen"
            mainNow { activity.finish() }
            await { activity.isDestroyed }
            activity = startActivitySync(launch) as E2EMainActivity
            currentActivity = activity
            window = activity.window.decorView
            waitForIdleSync()
            await {
                descendants(window).any { it is WalletPasscodeOverlay && it.isShown } ||
                    flutterScreenNode(FlutterScreenId.HOME)?.isVisibleToUser == true
            }
            if (descendants(window).any { it is WalletPasscodeOverlay && it.isShown }) {
                selectWalletCredential(window, "Password")
                enterPassword(password)
            }
            awaitSharedSpendHome()
            check(currentPersona() == generated) {
                "Generated persona changed after activity reopen"
            }
            report.putString(
                "stream",
                "Generated wallet persona remained stable across Home, Settings and password-authorized reopen.\n",
            )
            return
        }

        stage = "locked wallet requires its password"
        openFlutterSettings()
        awaitFlutterSemanticValue("Unlock method", "Password")
        capture("settings")
        clickFlutter(FlutterControlId.SETTINGS_UNLOCK_METHOD)
        awaitFlutter("Change password")
        awaitFlutterSemanticValue("Change password", "Password")
        capture("unlock-settings")
        clickFlutter(FlutterControlId.ACTION_BACK)
        awaitFlutterScreenText(FlutterScreenId.SETTINGS, "Settings")
        clickFlutter(FlutterControlId.SETTINGS_LOCK_WALLET)
        await { descendants(window).filterIsInstance<WalletPasscodeOverlay>().any { it.isShown } }
        capture("locked-method")
        selectWalletCredential(window, "Password")
        await { descendants(window).filterIsInstance<WalletPasswordOverlay>().any { it.isShown } }
        if (malformedExpectedEnabled != null) {
            mainNow {
                val overlay = descendants(window).filterIsInstance<WalletPasswordOverlay>().single { it.isShown }
                val input = descendants(overlay).filterIsInstance<EditText>().single { it.isShown }
                input.setText("abcdefgh!")
                val submit = descendants(overlay).filterIsInstance<Button>().single {
                    it.isShown && it.text.toString() == "Continue"
                }
                check(submit.isEnabled == malformedExpectedEnabled) {
                    "Malformed existing password Continue enabled=${submit.isEnabled}, expected=$malformedExpectedEnabled"
                }
            }
            capture("unlock-password-malformed")
            report.putString("stream",
                "Public malformed existing password rendered with Continue enabled=$malformedExpectedEnabled.\n")
            return
        }
        capture("unlock-password")
        enterPassword("WrongFixture2!")
        await { descendants(window).filterIsInstance<TextView>().any {
            it.isShown && it.text.toString() == "That password didn’t open a vault."
        } }
        enterPassword(password)
        awaitSharedSpendHome()

        stage = "protected action requires a fresh password"
        openFlutterSettings()
        clickFlutter(FlutterControlId.PHRASE_ENTRY)
        awaitFlutterActions(FlutterControlId.PHRASE_APPROVE)
        activateFlutterAssistive(FlutterControlId.PHRASE_APPROVE)
        await { descendants(window).filterIsInstance<WalletPasswordOverlay>().any { it.isShown } }
        check(descendants(window).filterIsInstance<TextView>().any {
            it.isShown && it.text.toString() == "Enter your password"
        })
        capture("reauthorize")
        enterPassword(password)
        await { descendants(window).filterIsInstance<AndroidPhraseOverlay>().any { it.isShown } }
        report.putString("stream", "Public synthetic password restore, setup progress, cold unlock and fresh authorization passed.\n")
    }

    /** Real public fixture restore/reentry/removal; no result or frame delivery is held. */
    private fun runEntryWaitingCapture(
        activity: E2EMainActivity, appearance: SystemAppearance, usePIN: Boolean,
        password: String, report: Bundle,
    ) {
        val capture = EntryWaitingCapture(this, activity, appearance, usePIN)
        fun views() = descendants(activity.window.decorView)
        fun visible(role: FlutterControlRole) = flutterNode(role)?.let { it.isVisibleToUser && it.isEnabled } == true
        fun home() = flutterScreenNode(FlutterScreenId.HOME)?.isVisibleToUser == true &&
            visible(FlutterControlId.SETTINGS_ENTRY)
        fun removed() = flutterNode("Vault removed")?.isVisibleToUser == true
        fun submit(purpose: WalletPasscodePurpose) {
            await { views().any { it.isShown && if (usePIN) it is WalletPasscodeOverlay else it is WalletPasswordOverlay } }
            mainNow {
                val overlay = if (usePIN) views().filterIsInstance<WalletPasscodeOverlay>().single { it.isShown }
                    else views().filterIsInstance<WalletPasswordOverlay>().single { it.isShown }
                check(EntryWaitingCapture.field(overlay, "purpose") == purpose)
                if (usePIN) {
                    for (digit in publicTestWalletPasscode) check(descendants(overlay).filterIsInstance<Button>()
                        .single { it.isShown && it.isEnabled && it.text.toString() == digit.toString() }.performClick())
                } else {
                    val fields = descendants(overlay).filterIsInstance<EditText>().filter { it.isShown }.toList()
                    check(fields.size == 1 && fields.single().text.isEmpty())
                    fields.single().setText(password)
                    check(descendants(overlay).filterIsInstance<Button>().single {
                        it.isShown && it.isEnabled && it.text.toString() == "Continue" }.performClick())
                    check(fields.single().text.isEmpty())
                }
            }
        }
        try {
            capture.requiredPublicStill("restored-home", ::home)
            openFlutterSettings()
            awaitFlutterScreen(FlutterScreenId.SETTINGS)
            clickFlutter(FlutterControlId.SETTINGS_LOCK_WALLET)
            await { views().filterIsInstance<WalletPasscodeOverlay>().any { it.isShown } }
            if (!usePIN) selectWalletCredential(activity.window.decorView, "Password")
            capture.requiredCredentialStill("before-entry", WalletPasscodePurpose.UNLOCK)
            capture.event("entry-submission")
            submit(WalletPasscodePurpose.UNLOCK)
            capture.observeTransition("entry-waiting", ::home, waiting = true,
                beforeTerminalCheck = { handleHomeConnectionWarningIfPresent(onlyAlreadyOpen = true) })
            awaitSharedSpendHome()
            capture.requiredPublicStill("usable-home", ::home)
            // Usability means a real enabled action, not merely a Home node.
            openFlutterSettings()
            awaitFlutterScreen(FlutterScreenId.SETTINGS)
            clickFlutter(FlutterControlId.ACTION_BACK)
            awaitSharedSpendHome()
            capture.event("home-settings-back-verified")

            openFlutterSettings()
            clickFlutter(FlutterControlId.RETIREMENT_ENTRY)
            awaitFlutter("Remove this vault?")
            awaitFlutterActions(FlutterControlId.RETIREMENT_APPROVE)
            capture.requiredPublicStill("removal-consent") {
                visible(FlutterControlId.RETIREMENT_APPROVE) && flutterNode("Remove this vault?")?.isVisibleToUser == true
            }
            activateFlutterAssistive(FlutterControlId.RETIREMENT_APPROVE)
            capture.requiredCredentialStill("removal-credential", WalletPasscodePurpose.DELETE)
            capture.event("removal-credential-submission")
            submit(WalletPasscodePurpose.DELETE)
            capture.observeTransition("removal-pending", ::removed, waiting = false) {
                flutterNode("Removing vault…")?.isVisibleToUser == true &&
                    flutterNode("Remove this vault?")?.isVisibleToUser == true
            }
            awaitFlutter("Vault removed")
            capture.requiredRemovedStill(::removed)
            report.putString("entryWaitingCaptureDirectory", capture.directory.absolutePath)
            report.putString("stream", "Actual public fixture restore, credential entry, usable Home and consent-authorized removal; optional transient stills may be missing. No delivery hold or hardware claim.\n")
        } finally { capture.finish() }
    }

    /**
     * Public empty-store lifecycle probe for Prepare's four app-owned Settings
     * shortcuts. No recovery overlay, fixture words, key, or wallet owner is
     * created. Native still executes its ordinary lifecycle Lock; this actor
     * only proves the public Prepare frame survives the retirement handshake.
     */
    private fun runPrepareSettingsRoundTrip(report: Bundle) {
        check(targetContext.packageName == "com.keplr.vizor.vault.e2e")
        val root = targetContext.noBackupFilesDir.toPath().resolve("e2e-recovery")
        listOf(
            "vault/vault.bin", "vault/vault.expected", "key-marker",
            "multi-wallet/wallets.bin", "multi-wallet/root.bin", "multi-wallet/attempts.bin",
        ).forEach { Files.deleteIfExists(root.resolve(it)) }

        val activity = startActivitySync(
            fixtureIntent().addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        ) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()
        await { activity.hasWindowFocus() }
        mainNow { check(activity.inspectNativeInventory().state == VaultInventoryState.EMPTY) }

        stage = "Prepare Settings public entry"
        awaitFlutter("Set up new vault")
        clickFlutter(FlutterControlId.SETUP_CREATE)
        awaitFlutter("Two phones, one wallet")
        clickFlutter(FlutterControlId.SETUP_HOW_CONTINUE)
        awaitFlutter("Prepare this phone")
        clickFlutterLabel("Update the system")
        clickFlutterLabel("Have pen and paper")
        awaitFlutterChecked("Update the system")
        awaitFlutterChecked("Have pen and paper")

        val lifecycle = java.util.concurrent.CopyOnWriteArrayList<String>()
        val observer = androidx.lifecycle.LifecycleEventObserver { _, event ->
            if (event in setOf(
                    androidx.lifecycle.Lifecycle.Event.ON_PAUSE,
                    androidx.lifecycle.Lifecycle.Event.ON_STOP,
                    androidx.lifecycle.Lifecycle.Event.ON_START,
                    androidx.lifecycle.Lifecycle.Event.ON_RESUME,
                )) {
                lifecycle += "lifecycle:${event.name}"
            }
        }
        val productionLock = mainValue { activity.lifecycleWalletLock }
        mainNow {
            activity.lifecycle.addObserver(observer)
            activity.lifecycleWalletLock = {
                lifecycle += "nativeLock:start"
                productionLock().also { lifecycle += "nativeLock:result:$it" }
            }
        }

        val globalKeys = listOf("airplane_mode_on", "bluetooth_on", "wifi_on")
        val originalGlobals = globalKeys.associateWith(::readPublicGlobal)
        val locationManager = checkNotNull(activity.getSystemService(android.location.LocationManager::class.java))
        val originalLocation = locationManager.isLocationEnabled
        val locationDuringVisit = !originalLocation
        val cases = listOf(listOf(
            "Turn off Wi-Fi", "connections",
            "cmd location set-location-enabled $locationDuringVisit",
            "Turn off Location Services", if (locationDuringVisit) "On" else "Off",
        ))
        val startedActions = java.util.concurrent.CopyOnWriteArrayList<String>()
        val activityMonitor = object : Instrumentation.ActivityMonitor() {
            override fun onStartActivity(intent: Intent): Instrumentation.ActivityResult? {
                intent.action?.let(startedActions::add)
                return null
            }
        }
        addMonitor(activityMonitor)
        val rows = JSONArray()
        try {
            // Location is observed independently; Bluetooth cannot mask its value.
            for ((label, target, setting, observed, expected) in cases) {
                lifecycle.clear()
                startedActions.clear()
                val actions = checkNotNull(ConnectionSettings.actions(target))
                val resolutions = actions.map { action ->
                    val component = Intent(action).resolveActivity(activity.packageManager)
                    JSONObject()
                        .put("action", action)
                        .put(
                            "resolvedComponent",
                            component?.flattenToShortString() ?: JSONObject.NULL,
                        )
                }
                stage = "Prepare Settings $label open"
                scrollFlutterToTop()
                clickFlutterLabel(label)
                stage = "Prepare Settings $label foreground"
                var foregroundPackage: String? = null
                await {
                    val startedAction = startedActions.filter(actions::contains).lastOrNull()
                    val allowedPackages = if (startedAction in setOf(
                            Settings.Panel.ACTION_INTERNET_CONNECTIVITY,
                            Settings.Panel.ACTION_WIFI,
                        )) {
                        setOf("com.android.settings", "com.android.systemui")
                    } else {
                        setOf("com.android.settings")
                    }
                    uiAutomation.rootInActiveWindow?.packageName?.toString()?.let { observed ->
                        (observed in allowedPackages).also { accepted ->
                            if (accepted) foregroundPackage = observed
                        }
                    } == true
                }
                val attempts = startedActions.filter(actions::contains)
                check(attempts.isNotEmpty() && attempts == attempts.distinct()) { startedActions }
                val startedAction = attempts.last()
                val startedIndex = actions.indexOf(startedAction)
                check(startedIndex >= 0 && !resolutions[startedIndex].isNull("resolvedComponent")) {
                    resolutions
                }
                lifecycle += "settings:visible"
                executePublicShell(setting)
                await { locationManager.isLocationEnabled == locationDuringVisit }
                check(uiAutomation.performGlobalAction(
                    android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_BACK,
                ))
                stage = "Prepare Settings $label return focus"
                await {
                    activity.hasWindowFocus() &&
                        uiAutomation.rootInActiveWindow?.packageName?.toString() == targetContext.packageName
                }
                lifecycle += "app:focused"
                stage = "Prepare Settings $label restored Prepare"
                scrollFlutterToTop()
                awaitFlutter("Prepare this phone")
                lifecycle += "prepare:visible"
                stage = "Prepare Settings $label restored confirmations"
                revealFlutter("Update the system")
                revealFlutter("Have pen and paper")
                awaitFlutterChecked("Update the system")
                awaitFlutterChecked("Have pen and paper")
                stage = "Prepare Settings $label refreshed reading"
                check(locationManager.isLocationEnabled == locationDuringVisit)
                scrollFlutterToTop()
                revealFlutter(observed)
                val window = android.graphics.Rect().also(checkNotNull(uiAutomation.rootInActiveWindow)::getBoundsInScreen)
                val observedBounds = android.graphics.Rect().also(checkNotNull(flutterNode(observed))::getBoundsInScreen)
                if (observedBounds.bottom > window.top + window.height() * 3 / 4) {
                    swipeFlutter(forward = true)
                    waitForIdleSync()
                }
                captureNativeFile(activity, report, "prepareAfterSettingsPng")
                awaitPrepareRowValue(observed, expected)
                await {
                    MainActivity::class.java.getDeclaredField("walletEntryPrivacyCover")
                        .apply { isAccessible = true }.get(activity) == null
                }
                lifecycle += "retirementCover:released"
                mainNow {
                    check(activity.inspectNativeInventory().state == VaultInventoryState.EMPTY)
                    check(!activity.nativeVault.isBusy)
                }
                val events = lifecycle.toList()
                val lock = events.indexOf("nativeLock:start")
                val resumed = events.indexOf("lifecycle:ON_RESUME")
                val prepared = events.indexOf("prepare:visible")
                check(lock >= 0 && resumed > lock && prepared > resumed) { events }
                check(events.any { it == "nativeLock:result:true" }) { events }
                rows.put(
                    JSONObject()
                        .put("target", label)
                        .put("foregroundPackage", checkNotNull(foregroundPackage))
                        .put("candidateResolutions", JSONArray(resolutions))
                        .put("startAttempts", JSONArray(attempts))
                        .put("startedAction", startedAction)
                        .put("startedResolvedComponent", resolutions[startedIndex].getString("resolvedComponent"))
                        .put("fallbackUsed", startedIndex > 0)
                        .put("freshReading", observed)
                        .put("freshValue", expected)
                        .put("nativeLocationDuringVisit", locationDuringVisit)
                        .put("manualChecksPreserved", true)
                        .put("inventory", "EMPTY")
                        .put("retirementCoverReleased", true)
                        .put("events", JSONArray(events)),
                )
            }
        } finally {
            removeMonitor(activityMonitor)
            mainNow {
                activity.lifecycleWalletLock = productionLock
                activity.lifecycle.removeObserver(observer)
            }
            executePublicShell("cmd location set-location-enabled $originalLocation")
            originalGlobals.forEach(::restorePublicGlobal)
            // Settings observers can finish restoring a radio after the shell
            // command returns. Keep exact equality, with bounded off-main polling.
            val restoreDeadline = android.os.SystemClock.elapsedRealtime() + 5_000L
            var restoredGlobals = globalKeys.associateWith(::readPublicGlobal)
            while (restoredGlobals != originalGlobals &&
                android.os.SystemClock.elapsedRealtime() < restoreDeadline
            ) {
                Thread.sleep(50)
                restoredGlobals = globalKeys.associateWith(::readPublicGlobal)
            }
            check(restoredGlobals == originalGlobals && locationManager.isLocationEnabled == originalLocation) {
                "Settings probe did not restore the owned emulator's global state: " +
                    "expected=$originalGlobals actual=$restoredGlobals"
            }
        }
        report.putString(
            "prepareSettingsRoundTripEvidence",
            JSONObject()
                .put("schema", "vault.android-prepare-settings-round-trip.v2")
                .put("publicEmptyStoreOnly", true)
                .put("physicalDeviceUsed", false)
                .put("privateOwnerExemption", false)
                .put("walletAdditionExemption", false)
                .put("globalStateRestored", true)
                .put("rows", rows)
                .toString(),
        )
        finish(Activity.RESULT_OK, report)
    }

    private fun executePublicShell(command: String) {
        check(command in setOf(
            "settings put global airplane_mode_on 1",
            "settings put global airplane_mode_on 0",
            "cmd location set-location-enabled false",
            "cmd location set-location-enabled true",
            "settings put global bluetooth_on 0",
            "settings put global bluetooth_on 1",
            "settings put global wifi_on 3",
        ))
        uiAutomation.executeShellCommand(command).use { descriptor ->
            java.io.FileInputStream(descriptor.fileDescriptor).use { it.readBytes() }
        }
    }

    private fun awaitPrepareRowValue(label: String, expected: String) {
        stage = "Prepare refreshed connection value"
        val facts = setOf("On", "Off", "Check manually")
        var observed = "no visible row"
        try { await {
            val description = flutterSettingNode(label)?.contentDescription?.toString()
            if (description == "$label, $expected" || description == "$expected, $label") return@await true
            val row = flutterNode(label) ?: return@await false
            val lines = accessibilityLines(row)
            val labelledFacts = lines.filter(facts::contains)
            if (expected in labelledFacts) return@await true
            val labelBounds = android.graphics.Rect().apply { row.getBoundsInScreen(this) }
            if (!row.isVisibleToUser || labelBounds.isEmpty) return@await false
            val visibleFacts = mutableListOf<String>()
            fun containsValue(node: AccessibilityNodeInfo): Boolean {
                val fact = listOfNotNull(node.text?.toString(), node.contentDescription?.toString())
                    .firstOrNull(facts::contains)
                if (node.isVisibleToUser && fact != null) {
                    val bounds = android.graphics.Rect().apply { node.getBoundsInScreen(this) }
                    visibleFacts += "$fact@$bounds"
                    if (fact == expected && bounds.left >= labelBounds.right &&
                        bounds.centerY() in labelBounds.top..labelBounds.bottom) return true
                }
                return (0 until node.childCount).any { node.getChild(it)?.let(::containsValue) == true }
            }
            val matched = uiAutomation.rootInActiveWindow?.let(::containsValue) == true
            observed = "row=$labelBounds labelled=$labelledFacts visible=$visibleFacts"
            matched
        } } catch (error: IllegalStateException) {
            throw IllegalStateException("Expected Prepare value $expected. $observed", error)
        }
    }

    private fun readPublicGlobal(key: String): String {
        check(key in setOf("airplane_mode_on", "bluetooth_on", "wifi_on"))
        return uiAutomation.executeShellCommand("settings get global $key").use { descriptor ->
            java.io.FileInputStream(descriptor.fileDescriptor).bufferedReader().use { it.readText().trim() }
        }.also { check(it == "null" || it.matches(Regex("-?[0-9]+"))) }
    }

    private fun restorePublicGlobal(key: String, value: String) {
        check(key in setOf("airplane_mode_on", "bluetooth_on", "wifi_on"))
        val command = if (value == "null") {
            "settings delete global $key"
        } else {
            check(value.matches(Regex("-?[0-9]+")))
            "settings put global $key $value"
        }
        uiAutomation.executeShellCommand(command).use { descriptor ->
            java.io.FileInputStream(descriptor.fileDescriptor).use { it.readBytes() }
        }
    }

    private fun awaitAccountExportReady() {
        // Home also labels its Connect action with this title. Require the
        // owned destination screen and usable approval role before proceeding.
        awaitFlutterScreenText(
            FlutterScreenId.ACCOUNT_EXPORT,
            "Connect Vizor Wallet",
            readyAction = FlutterControlId.ACCOUNT_EXPORT_APPROVE,
        )
    }

    private fun startAccountDisclosure(activity: E2EMainActivity) {
        mainNow {
            activity.pairingContextExport?.fill(0)
            activity.pairingContextExport = null
        }
        activateFlutterAssistive(FlutterControlId.ACCOUNT_EXPORT_APPROVE)
    }

    private fun authorizeAccountDisclosure(activity: E2EMainActivity) {
        check(activity.multiWalletStoreMode)
        await { activity.testAuth.overlay?.isShown == true }
        check(activity.pairingContextExport == null)
        val protectedReadsBefore = E2EVaultKeys.protectedReads.get()
        val selectedReadsBefore = activity.selectedPayloadReads.get()
        enterPublicTestWalletPasscode(activity, setPasscode = false)
        // Credential verification opens the OS root envelope; selected-wallet
        // secret material must never be read by ACCOUNT verification.
        check(E2EVaultKeys.protectedReads.get() == protectedReadsBefore + 1)
        check(activity.selectedPayloadReads.get() == selectedReadsBefore)
    }

    private fun revealAccountExportHash(activity: E2EMainActivity): String {
        activity.pairingContextExport?.fill(0)
        activity.pairingContextExport = null
        clickFlutter(FlutterControlId.HOME_CONNECT_WALLET)
        awaitAccountExportReady()
        startAccountDisclosure(activity)
        authorizeAccountDisclosure(activity)
        awaitFlutterScreenText(FlutterScreenId.ACCOUNT_QR, "Scan with Vizor Wallet")
        val account = checkNotNull(activity.pairingContextExport)
        check(account.isNotEmpty())
        val digest = sha256(account)
        clickFlutter(FlutterControlId.ACCOUNT_EXPORT_HIDE)
        awaitSharedSpendHome()
        account.fill(0)
        activity.pairingContextExport = null
        return digest
    }

    private fun requireCanonicalVotingAuthorization(
        activity: E2EMainActivity, approved: Boolean, selectedPayloadReadsBefore: Int,
    ) {
        val auth = activity.testAuth.snapshot()
        CanonicalPairedVotingFacts.requireAuthorization(
            activity.selectedPayloadReads.get() - selectedPayloadReadsBefore,
            List(auth.length()) { auth.getJSONObject(it).getString("event") },
            approved,
        )
    }

    private fun verifyCanonicalVotingReview(
        activity: E2EMainActivity,
        network: String,
    ): CanonicalPairedVotingFacts {
        val baseWalletName = checkNotNull(currentBaseWalletName)
        val facts = mainNowResult {
            CanonicalPairedVotingFacts.fromNative(
                canonicalPairedProfile, activity.signingRoundReviewSnapshot(), network,
            )
        }
        val unit = if (network == "testnet") "TAZ" else "ZEC"
        revealFlutter("Voting power · Round 1 of 1")
        revealFlutter("Voting power ${formatZat(facts.delegatedAmountZat)} $unit")
        revealFlutter("Delegation recipient, ${fullAddressLabel(facts.hotkeyAddress).removePrefix("Full address, ")}")
        revealFlutter("No funds are sent")
        revealFlutter("Account\n${checkNotNull(currentBaseWalletName)}")
        revealFlutter("Type\nVoting")
        if (network == "testnet") revealFlutter("Network\nZcash testnet")
        revealFlutter("Voting round\n${facts.roundName}")
        revealFlutter("Snapshot height\n${reviewBlockHeight(facts.snapshotHeight)}")
        revealFlutter("Round name and snapshot are from Vizor Wallet.")
        clickFlutter(FlutterControlId.REVIEW_DELEGATION_DETAILS)
        revealFlutter(baseWalletName)
        revealFlutter(if (network == "testnet") "Zcash testnet" else "Zcash mainnet")
        revealFlutter("Voting power")
        revealFlutter("${formatZat(facts.delegatedAmountZat)} $unit")
        revealFlutter("Amount before rounding")
        revealFlutter("${formatZat(facts.rawAmountZat)} $unit")
        if (facts.memberDelegatedAmountsZat.size > 1) {
            facts.memberDelegatedAmountsZat.forEachIndexed { index, amount ->
                revealFlutter("Part ${index + 1} of ${facts.memberDelegatedAmountsZat.size}")
                revealFlutter("${formatZat(amount)} $unit")
            }
        }
        revealFlutter("Voting round")
        revealFlutter(facts.roundName)
        revealFlutter("Snapshot height")
        revealFlutter(reviewBlockHeight(facts.snapshotHeight))
        revealFlutter("Snapshot and round name are from your wallet app.")
        revealFlutter("Delegation recipient, ${fullAddressLabel(facts.hotkeyAddress).removePrefix("Full address, ")}")
        clickFlutterLabel("Back to review")
        awaitReviewAfterDetails("Sign vote")
        return facts
    }

    private fun runCanonicalPaired(
        namespace: String,
        source: CanonicalPairedSource,
        report: Bundle,
    ) {
        check(targetContext.packageName == "com.keplr.vizor.vault.e2e")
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
            fixtureIntent().putExtra("vaultMultiWalletStoreMode", true)
                .putExtra("vaultE2ERootNamespace", "canonical-paired-${java.util.UUID.randomUUID()}")
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        ) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()

        stage = "canonical paired fixture restoration"
        verifyAppNavigation(activity)
        enterAndRestore(activity)
        awaitSharedSpendHome()
        CanonicalPairedSigningContract.validateSelectedNetwork(
            source,
            VaultNetwork.selected().label,
        )

        stage = "canonical paired authenticated account display"
        scrollFlutterToTop()
        clickFlutter(FlutterControlId.HOME_CONNECT_WALLET)
        awaitAccountExportReady()
        startAccountDisclosure(activity)
        authorizeAccountDisclosure(activity)
        awaitFlutterScreenText(FlutterScreenId.ACCOUNT_QR, "Scan with Vizor Wallet")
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
                .put("schema", "vault.android-canonical-linked-tex-evidence.v1").put("syntheticOnly", true)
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
        val selectedPayloadReadsBefore = activity.selectedPayloadReads.get()
        stage = "canonical paired dynamic signing-round request"
        awaitTwoAppFile(120_000, contract::requestExists)
        val request = contract.readRequest(pairingReady, pairingSha256)
        try {
            activity.twoAppRequestFrames = request.frames
            scrollFlutterToTop()
            clickFlutter(FlutterControlId.ACTION_SCAN_REQUEST)
            val voting = canonicalPairedProfile.votingMembers != null
            val reviewHeading = when {
                voting -> "Sign vote"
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
            if (voting) requireCanonicalVotingAuthorization(activity, approved = false, selectedPayloadReadsBefore = selectedPayloadReadsBefore)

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
            val protectedReadDelta = activity.selectedPayloadReads.get() - selectedPayloadReadsBefore
            val rootLoadDelta = E2EVaultKeys.protectedReads.get()
            val authenticationEventDelta = activity.testAuth.snapshot().length()
            check(protectedReadDelta == 1 && rootLoadDelta == 2 && authenticationEventDelta == 2)
            if (voting) requireCanonicalVotingAuthorization(activity, approved = true, selectedPayloadReadsBefore = selectedPayloadReadsBefore)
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
            completeResponseToUsableHome()
            awaitSigningRoundHome()
            val retained = activity.signingRoundRuntimeDiagnostic()
            check(retained.getBoolean("ownerPresent"))
            check(retained.getString("ownerPhase") == "IDLE")
            check(!retained.getBoolean("stagePresent"))
            check(!retained.getBoolean("reviewPresent"))
            check(retained.getBoolean("responsePresent"))
            check(E2EVaultKeys.protectedReads.get() == rootLoadDelta)
            check(activity.selectedPayloadReads.get() - selectedPayloadReadsBefore == protectedReadDelta)
            check(activity.testAuth.snapshot().toString() == authenticationAfterSign)
            if (contract.linkedPhase != null) {
                contract.publishLinkedPhaseComplete(request, responseSha256,
                    retained.getString("ownerPhase"), retained.getBoolean("responsePresent"))
            } else {
                contract.publishComplete(request, responseSha256)
            }
            if (votingFacts != null) {
                requireCanonicalVotingAuthorization(activity, approved = true, selectedPayloadReadsBefore = selectedPayloadReadsBefore)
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
                .put("schema", "vault.android-canonical-paired-evidence.v1")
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
        awaitAccountExportReady()
        activateFlutterAssistive(FlutterControlId.ACCOUNT_EXPORT_APPROVE)
        check(activity.testAuth.overlay?.isShown != true)
        awaitFlutterScreenText(FlutterScreenId.ACCOUNT_QR, "Scan with Vizor Wallet")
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
        awaitAccountExportReady()
        activateFlutterAssistive(FlutterControlId.ACCOUNT_EXPORT_APPROVE)
        check(activity.testAuth.overlay?.isShown != true)
        awaitFlutterScreenText(FlutterScreenId.ACCOUNT_QR, "Scan with Vizor Wallet")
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
        awaitAccountExportReady()
        activateFlutterAssistive(FlutterControlId.ACCOUNT_EXPORT_APPROVE)
        check(activity.testAuth.overlay?.isShown != true)
        awaitFlutterScreenText(FlutterScreenId.ACCOUNT_QR, "Scan with Vizor Wallet")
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
        check(targetContext.packageName == "com.keplr.vizor.vault.e2e")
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
            check(cameraXEvidence.getString("productionViewClass") == "com.keplr.vizor.vault.QrCameraView")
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
                .put("schema", "vault.android-camera-path.v2")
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
            .put("schema", "vault.android-camera-diagnostic.v2")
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
        check(targetContext.packageName == "com.keplr.vizor.vault.e2e")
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


    private fun verifyUndeliveredScanStarts(activity: E2EMainActivity, report: Bundle) {
        stage = "undelivered address scan start"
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
            activity.startAddressScan("68".repeat(32), result)
        }
        await { callbacks.get() == 1 && !activity.nativeVault.isBusy && !AndroidVaultStorageGate.process.hasForeignOwner(null) }
        check(activity.testAuth.overlay?.isShown != true)
        check(activity.testAuth.snapshot().toString() == authentication)
        check(E2EVaultKeys.protectedReads.get() == reads)
        mainNow {
            check(!activity.nativeVault.hasCleanupFault)
            check(NativeBridge.cancelNativeHandle(handle!!) in setOf(2, 5))
            handle!!.fill(0)
            AndroidVaultStorageGate.process.reserveRemoval().close()
        }
        report.putBoolean("undeliveredAddressScanStartCleanup", true)
    }


    private fun launchFlutterCreation(activity: E2EMainActivity) {
        stage = "Flutter bootstrap and preparation"
        clickFlutter(FlutterControlId.SETUP_CREATE)
        continueFlutterPreparation(FlutterControlId.SETUP_CREATE)
        stage = "Flutter creation launch"
        clickFlutter(FlutterControlId.SETUP_CREATE)
        enterPublicTestWalletPasscode(activity)
        await { SetupBackupUi(this).introductionVisible() }
    }

    private fun launchFlutterRestoration(activity: E2EMainActivity) {
        stage = "Flutter restoration preparation"
        clickFlutter(FlutterControlId.SETUP_RESTORE)
        continueFlutterPreparation(FlutterControlId.SETUP_RESTORE)
        stage = "Flutter restoration launch"
        clickFlutter(FlutterControlId.SETUP_RESTORE)
        enterPublicTestWalletPasscode(activity)
        await { descendants(activity.window.decorView).any { it is AndroidRecoveryOverlay } }
    }

    private fun continueFlutterPreparation(resultAction: FlutterControlId) {
        awaitFlutter("Two phones, one wallet")
        clickFlutter(FlutterControlId.SETUP_HOW_CONTINUE)
        awaitFlutter("Prepare this phone")
        awaitFlutter("Check this phone")
        val checks = listOf(
            FlutterControlId.SETUP_CONFIRM_PHONE_PASSCODE,
            FlutterControlId.SETUP_CONFIRM_OFFLINE,
            FlutterControlId.SETUP_CONFIRM_AIRPLANE,
            FlutterControlId.SETUP_CONFIRM_WIFI,
            FlutterControlId.SETUP_CONFIRM_BLUETOOTH,
            FlutterControlId.SETUP_CONFIRM_LOCATION,
            FlutterControlId.SETUP_CONFIRM_UPDATE,
            FlutterControlId.SETUP_CONFIRM_PAPER,
        )
        val required = setOf(FlutterControlId.SETUP_CONFIRM_UPDATE, FlutterControlId.SETUP_CONFIRM_PAPER)
        val witnessed = mutableSetOf<FlutterControlId>()
        val deadline = android.os.SystemClock.elapsedRealtime() + 45_000L
        var scrolls = 0
        var started = false
        while (android.os.SystemClock.elapsedRealtime() < deadline) {
            var tapped = false
            for (id in checks) {
                val control = flutterNode(id, action = true) ?: continue
                check(control.isCheckable) { "Prepare role must expose its actual checked state: ${id.value}" }
                if (control.isChecked) witnessed += id
                else {
                    stage = "Prepare confirmation: ${id.value}"
                    check(control.performAction(AccessibilityNodeInfo.ACTION_CLICK))
                    var checked = false
                    while (android.os.SystemClock.elapsedRealtime() < deadline) {
                        checked = flutterNode(id) == null || flutterNode(id, action = true)?.isChecked == true
                        if (checked) break
                        Thread.sleep(50)
                    }
                    check(checked) { "Prepare checked-state transition exceeded its original deadline: ${id.value}" }
                    tapped = true
                    break
                }
            }
            if (!tapped && witnessed.containsAll(required) &&
                flutterNode(FlutterControlId.SETUP_CHECK_PROTECTION, action = true) != null) {
                val action = checkNotNull(flutterNode(FlutterControlId.SETUP_CHECK_PROTECTION, action = true))
                check(action.performAction(AccessibilityNodeInfo.ACTION_CLICK))
                started = true
                break
            }
            if (!tapped) {
                swipeFlutter(forward = scrolls++ < 12)
                Thread.sleep(150)
            }
        }
        check(started) { "Actual manual Prepare checks did not enable Check this phone within the action budget" }
        awaitFlutter("You confirm")
        awaitFlutterActions(resultAction)
    }

    private fun launchFlutterRestorationFromPreparation(activity: E2EMainActivity) {
        stage = "Flutter creation result back to welcome"
        clickFlutter(FlutterControlId.ACTION_BACK)
        awaitFlutter("Prepare this phone")
        clickFlutter(FlutterControlId.ACTION_BACK)
        awaitFlutter("Two phones, one wallet")
        clickFlutter(FlutterControlId.ACTION_BACK)
        revealFlutter("Restore from secret passphrase")
        launchFlutterRestoration(activity)
    }

    private fun verifyAppNavigation(activity: E2EMainActivity) {
        launchFlutterCreation(activity)
        SetupBackupUi(this).exit()
        await { !recoveryOwnerActive(activity) }
        scrollFlutterToTop()
        awaitFlutter("You confirm")
        awaitFlutterActions(FlutterControlId.SETUP_CREATE)
        check(flutterScreenNode(FlutterScreenId.WELCOME) == null)
        check(flutterNode("Vault setup cancelled.") == null)
        launchFlutterRestorationFromPreparation(activity)
    }

    private fun runPassphraseForm(report: Bundle) {
        check(targetContext.packageName == "com.keplr.vizor.vault.e2e")
        val activity = startActivitySync(
            fixtureIntent()
                .putExtra("vaultMultiWalletStoreMode", true)
                .putExtra("vaultPublicRecoveryFixture", true)
                .putExtra("vaultE2ERootNamespace", "passphrase-form-${java.util.UUID.randomUUID()}")
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        ) as E2EMainActivity
        currentActivity = activity
        waitForIdleSync()
        launchFlutterRestoration(activity)
        enterAndRestore(activity)
        if (settingsCapture) {
            awaitLockedHome()
        } else {
            awaitSharedSpendHome()
        }
        verifyPassphraseWallet(activity, report)
        awaitFlutterScreen(FlutterScreenId.SETTINGS)
        await { flutterNode(FlutterControlId.PASSPHRASE_ENTRY, action = true) != null }
        if (settingsCapture) {
            clickFlutter(FlutterControlId.PHRASE_ENTRY)
            awaitFlutterActions(FlutterControlId.PHRASE_APPROVE)
            activateFlutterAssistive(FlutterControlId.PHRASE_APPROVE)
            await { descendants(activity.window.decorView).any { it is WalletPasscodeOverlay && it.isShown } }
            captureNativeFile(activity, report, "settingsPhrasePIN")
            enterPublicTestWalletPasscode(activity, setPasscode = false)
            await { descendants(activity.window.decorView).filterIsInstance<NativeSecretWordCell>().count() == 24 }
            val phrase = mainNowResult {
                descendants(activity.window.decorView).filterIsInstance<AndroidPhraseOverlay>().single()
            }
            mainNow {
                assertPublicNativeWordGrid(descendants(phrase).filterIsInstance<NativeSecretWordCell>().toList())
                check(descendants(phrase).filterIsInstance<TextView>().any {
                    it.text.toString() == checkNotNull(currentBaseWalletName)
                })
            }
            captureNativeFile(activity, report, "settingsPhraseReshow")
            mainNow { descendants(phrase).filterIsInstance<android.widget.ScrollView>().single().fullScroll(View.FOCUS_DOWN) }
            waitForIdleSync()
            captureNativeFile(activity, report, "settingsPhraseReshowBottom")
            click(activity, R.id.vault_native_phrase_done)
            awaitFlutterScreen(FlutterScreenId.SETTINGS)
            await { descendants(activity.window.decorView).none { it is AndroidPhraseOverlay } }
            report.putBoolean("publicPhraseReshowRetired", true)
        }
        finish(Activity.RESULT_OK, report)
    }

    private fun verifyPassphraseWallet(activity: E2EMainActivity, report: Bundle) {
        val baseWalletName = checkNotNull(currentBaseWalletName)
        val publicPassphrase = " public café passphrase "
        val mismatch = "public cafe passphrase"
        E2EVaultKeys.protectedReads.set(0)
        mainNow { activity.testAuth.resetEvidence() }

        stage = "Flutter hidden vault native entry"
        openFlutterSettings()
        revealFlutter("Open hidden vault")
        clickFlutter(FlutterControlId.PASSPHRASE_ENTRY)
        await { descendants(activity.window.decorView).any { it is AndroidPassphraseOverlay } }
        capture(activity, report, "passphraseOverlayPng")
        verifyPassphraseMasking(activity, report)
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
                    .put("schema", "vault.android-passphrase-native-ui.v1")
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
            check(inputs.map { it.contentDescription.toString() } == listOf("Extra word", "Confirm extra word"))
            checkPassphraseInputPrivacy(inputs)
            inputs[0].setText(publicPassphrase)
            inputs[1].setText(mismatch)
        }
        check(flutterNode(publicPassphrase) == null && flutterNode(mismatch) == null)
        mainNow {
            check(!activity.findViewById<View>(R.id.vault_native_passphrase_open).isEnabled)
        }
        check(E2EVaultKeys.protectedReads.get() == 0)
        check(activity.testAuth.snapshot().length() == 0)

        stage = "Flutter hidden vault one protected read without credential prompt"
        mainNow {
            val overlay = descendants(activity.window.decorView).filterIsInstance<AndroidPassphraseOverlay>().single()
            val inputs = passphraseInputs(overlay).asSequence()
            inputs.forEach { it.setText(publicPassphrase) }
        }
        check(flutterNode(publicPassphrase) == null)
        click(activity, R.id.vault_native_passphrase_open)
        awaitFlutter("Close hidden vault")
        awaitFlutterActions(FlutterControlId.PASSPHRASE_ENTRY)
        check(flutterNode("Hidden vault opened.") == null)
        mainNow {
            check(descendants(activity.window.decorView).none { it is AndroidPassphraseOverlay })
            check(activity.nativeVault.passphraseContextKind() == AndroidPassphraseContextKind.PASSPHRASE)
        }
        check(E2EVaultKeys.protectedReads.get() == 1)
        val passphraseAuthentication = activity.testAuth.snapshot()
        check(passphraseAuthentication.length() == 0)

        stage = "Flutter selected passphrase account QR after hidden open"
        clickFlutter(FlutterControlId.ACTION_BACK)
        awaitLockedHome()
        check(flutterNode(FlutterControlId.HOME_WALLET_NAME)?.contentDescription?.toString() == "Hidden vault")
        check(flutterNode(baseWalletName) == null)
        check(flutterNode("Close hidden vault now")?.let { it.isVisibleToUser && it.isEnabled && it.isClickable } == true)
        clickFlutter(FlutterControlId.HOME_CONNECT_WALLET)
        awaitAccountExportReady()
        startAccountDisclosure(activity)
        authorizeAccountDisclosure(activity)
        awaitFlutterScreenText(FlutterScreenId.ACCOUNT_QR, "Scan with Vizor Wallet")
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
        check(E2EVaultKeys.protectedReads.get() == 1)
        val readsBeforeBackground = E2EVaultKeys.protectedReads.get()
        val authenticationBeforeBackground = activity.testAuth.snapshot()

        stage = "Flutter hidden vault closes on actual Home background"
        check(uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_HOME))
        await {
            !activity.hasWindowFocus() && !activity.nativeVault.isBusy &&
                activity.nativeVault.passphraseContextKind() == AndroidPassphraseContextKind.BASE
        }
        targetContext.startActivity(fixtureIntent().addFlags(
            Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT,
        ))
        await { activity.hasWindowFocus() }
        enterPublicTestWalletPasscode(activity, setPasscode = false, unlock = true)
        awaitLockedHome()
        check(flutterNode(FlutterControlId.HOME_WALLET_NAME)?.contentDescription?.toString() == baseWalletName)
        check(flutterNode("Hidden vault") == null)
        check(flutterNode("Close hidden vault now") == null)
        check(E2EVaultKeys.protectedReads.get() > readsBeforeBackground)
        check(activity.testAuth.snapshot().toString() == authenticationBeforeBackground.toString())

        report.putString("passphraseWalletEvidence", JSONObject()
            .put("schema", "vault.android-passphrase-wallet.v1")
            .put("syntheticOnly", true)
            .put("publicPassphraseUtf8Hex", hex(publicPassphrase.encodeToByteArray()))
            .put("publicPassphraseUtf8Length", publicPassphrase.encodeToByteArray().size)
            .put("confirmationEquivalent", true)
            .put("mismatchRejectedBeforeAuthentication", true)
            .put("passphraseProtectedReads", 1)
            .put("passphraseAuthenticationEvents", passphraseAuthentication)
            .put("accountQrProtectedReads", 0)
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

    private fun verifyCurrentAccountNavigation(parent: E2EMainActivity, report: Bundle) {
        // The basic recovery lane retains flat-storage fault/retirement fixtures.
        // ACCOUNT disclosure instead owns a serial current-format vault activity.
        val accountActivity = startActivitySync(fixtureIntent()
            .putExtra("vaultMultiWalletStoreMode", true)
            .putExtra("vaultE2ERootNamespace", "account-disclosure-${java.util.UUID.randomUUID()}")
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) as E2EMainActivity
        currentActivity = accountActivity
        try {
            waitForIdleSync()
            check(accountActivity.multiWalletStoreMode)
            verifyAppNavigation(accountActivity)
            enterAndRestore(accountActivity)
            awaitSharedSpendHome()
            E2EVaultKeys.protectedReads.set(0)
            mainNow { accountActivity.testAuth.resetEvidence() }
            val selectedReadsBeforeDisclosure = accountActivity.selectedPayloadReads.get()
            verifyAccountNavigation(accountActivity, report)
            check(!accountActivity.nativeVault.isBusy && accountActivity.pairingContextExport == null)
            report.putString("accountDisclosureAuthenticationEvents", accountActivity.testAuth.snapshot().toString())
            check(E2EVaultKeys.protectedReads.get() == 5)
            check(accountActivity.selectedPayloadReads.get() == selectedReadsBeforeDisclosure)
            report.putInt("accountDisclosureProtectedReads", E2EVaultKeys.protectedReads.get())
            report.putInt("accountDisclosureSelectedPayloadReads",
                accountActivity.selectedPayloadReads.get() - selectedReadsBeforeDisclosure)
        } finally {
            mainNow { accountActivity.finish() }
            await { accountActivity.isDestroyed && parent.hasWindowFocus() }
            currentActivity = parent
            check(!parent.nativeVault.isBusy)
        }
    }

    private fun verifyAccountNavigation(activity: E2EMainActivity, report: Bundle) {
        stage = "Flutter viewing-key acknowledgement and denied authentication"
        clickFlutter(FlutterControlId.HOME_CONNECT_WALLET)
        awaitAccountExportReady()
        startAccountDisclosure(activity)
        await { activity.testAuth.overlay?.isShown == true }
        check(activity.pairingContextExport == null)
        val readsBeforeCancellation = E2EVaultKeys.protectedReads.get()
        val selectedReadsBeforeCancellation = activity.selectedPayloadReads.get()
        mainNow { activity.testAuth.overlay!!.close() }
        await { !activity.nativeVault.isBusy && activity.testAuth.overlay == null }
        check(activity.pairingContextExport == null)
        check(E2EVaultKeys.protectedReads.get() == readsBeforeCancellation)
        check(activity.selectedPayloadReads.get() == selectedReadsBeforeCancellation)
        awaitAccountExportReady()
        stage = "Flutter credential-gated account QR display"
        startAccountDisclosure(activity)
        authorizeAccountDisclosure(activity)
        awaitFlutterScreenText(FlutterScreenId.ACCOUNT_QR, "Scan with Vizor Wallet")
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
        mainNow {
            activity.pairingContextExport?.fill(0)
            activity.pairingContextExport = null
        }
        // A second fresh protected reveal must succeed. A stale-id hide could
        // otherwise return absent while the first native display stays busy.
        clickFlutter(FlutterControlId.HOME_CONNECT_WALLET)
        awaitAccountExportReady()
        startAccountDisclosure(activity)
        authorizeAccountDisclosure(activity)
        awaitFlutterScreenText(FlutterScreenId.ACCOUNT_QR, "Scan with Vizor Wallet")
        clickFlutter(FlutterControlId.ACCOUNT_EXPORT_HIDE)
        awaitLockedHome()
        mainNow {
            activity.pairingContextExport?.fill(0)
            activity.pairingContextExport = null
        }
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

    private fun flutterSettingNode(label: String): AccessibilityNodeInfo? {
        val root = uiAutomation.rootInActiveWindow ?: return null
        check(root.packageName?.toString() == targetContext.packageName) {
            "Unexpected accessibility owner for on/off oracle: ${root.packageName}"
        }
        val descriptions = setOf(
            "$label, On",
            "On, $label",
            "$label, Off",
            "Off, $label",
            "$label, Check manually",
            "Check manually, $label",
            "$label, PIN",
            "PIN, $label",
            "$label, Password",
            "Password, $label",
        )
        fun visit(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
            if (node.contentDescription?.toString() in descriptions) return node
            repeat(node.childCount) {
                node.getChild(it)?.let { child -> visit(child)?.let { found -> return found } }
            }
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

    private fun dismissHomeIntroduction() {
        await {
            homeConnectionRemediationIsOpen() ||
                flutterNode(FlutterControlId.HOME_CONNECTION_WARNING, action = true) != null ||
                flutterNode(FlutterControlId.HOME_DISMISS_INTRODUCTION, action = true) != null ||
                flutterNode(FlutterControlId.ACTION_SCAN_REQUEST, action = true) != null
        }
        // Predicates run on the app main thread. Drive UI actions outside
        // them so Flutter can render the existing remediation sheet.
        handleHomeConnectionWarningIfPresent()
        await {
            flutterNode(FlutterControlId.HOME_DISMISS_INTRODUCTION, action = true) != null ||
                flutterNode(FlutterControlId.ACTION_SCAN_REQUEST, action = true) != null
        }
        if (flutterNode(FlutterControlId.HOME_DISMISS_INTRODUCTION, action = true) != null) {
            check(flutterNode(FlutterControlId.ACTION_SCAN_REQUEST, action = true) == null)
            clickFlutter(FlutterControlId.HOME_DISMISS_INTRODUCTION)
            await { flutterNode(FlutterControlId.HOME_DISMISS_INTRODUCTION) == null }
        }
    }

    private fun handleHomeConnectionWarningIfPresent(onlyAlreadyOpen: Boolean = false): Boolean {
        if (homeConnectionRemediationIsOpen()) {
            // Ignore may be below the sheet viewport; the shared click actor
            // scrolls it into view rather than requiring it to start clickable.
            clickFlutter(FlutterControlId.HOME_IGNORE_CONNECTION_WARNING)
            return true
        }
        if (!onlyAlreadyOpen && flutterNode(FlutterControlId.HOME_CONNECTION_WARNING, action = true) != null) {
            clickFlutter(FlutterControlId.HOME_CONNECTION_WARNING)
            clickFlutter(FlutterControlId.HOME_IGNORE_CONNECTION_WARNING)
            return true
        }
        return false
    }

    private fun homeConnectionRemediationIsOpen(): Boolean =
        flutterNode(FlutterControlId.HOME_IGNORE_CONNECTION_WARNING) != null ||
            flutterNode("Set this phone offline")?.let(::isVisibleAccessibilityNode) == true

    /** Done returns directly to a clean Home with its primary scan action usable. */
    private fun completeResponseToUsableHome() {
        clickFlutter(FlutterControlId.RESPONSE_DONE)
        awaitFlutterScreen(FlutterScreenId.HOME)
        awaitFlutterActions(FlutterControlId.ACTION_SCAN_REQUEST)
        val scan = checkNotNull(flutterNode(FlutterControlId.ACTION_SCAN_REQUEST, action = true))
        check(scan.isVisibleToUser && scan.isEnabled && scan.isClickable)
        check(flutterNode("The response QR was closed. Check your wallet app before signing this request again.") == null)
        check(flutterNode(FlutterControlId.ACTION_CLOSE, action = true) == null)
    }

    private fun awaitFlutterScreen(id: FlutterScreenId) {
        repeat(300) {
            if (id == FlutterScreenId.HOME) handleHomeConnectionWarningIfPresent(onlyAlreadyOpen = true)
            if (flutterScreenNode(id)?.isVisibleToUser == true) {
                if (id == FlutterScreenId.HOME) dismissHomeIntroduction()
                return
            }
            Thread.sleep(50)
        }
        error("Flutter screen deadline exceeded: ${id.value}")
    }

    private fun awaitReviewAfterDetails(expectedTitle: String) {
        stage = "Flutter details return: ${FlutterScreenId.REVIEW.value} / $expectedTitle / ${FlutterControlId.REVIEW_APPROVE.value}"
        awaitFlutterScreenText(
            FlutterScreenId.REVIEW, expectedTitle, readyAction = FlutterControlId.REVIEW_APPROVE,
        )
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
        val baseWalletName = checkNotNull(currentBaseWalletName)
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
                "rotated_external" -> "This address belongs to $baseWalletName"
                "internal_change" -> "This is a change address"
                else -> "Address not confirmed"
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
            if (name == "rotated_external") revealFlutter(baseWalletName)
            revealFlutter("Shielded")
            check(flutterNode("$baseWalletName · Zcash testnet") == null)
            if (name != "rotated_external")
                check(flutterNode("This address belongs to $baseWalletName") == null)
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
            check(activity.testAuth.overlay?.isShown != true)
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
        check(targetContext.packageName == "com.keplr.vizor.vault.e2e")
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
            "com.keplr.vizor.vault.e2e/com.keplr.vizor.vault.$it"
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
            enterPublicTestWalletPasscode(activity)
            await { descendants(activity.window.decorView).any { it is AndroidRecoveryOverlay } }
            mainNow {
                val overlay = descendants(activity.window.decorView).filterIsInstance<AndroidRecoveryOverlay>().single()
                val input = recoveryWordInput(overlay)
                input.requestFocus()
                input.setText("aban")
                val node = input.createAccessibilityNodeInfo()
                val prefixExposed = node.text?.toString()?.contains("aban") == true
                evidence.put("prefixExposedInDirectNode", prefixExposed)
                check(!prefixExposed && node.contentDescription == "Word input")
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
                    check(node.contentDescription == "Word ${position + 1}")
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
                check(input.createAccessibilityNodeInfo().contentDescription == "Word input")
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
            val publicQuiz = E2EPublicBackupQuiz().apply { prepare(0, 102) }
            activity.recoveryNativeOverride = object : RecoveryNative by publicDraft {
                override fun beginQuiz(token: ByteArray) = publicQuiz.begin()
                override fun chooseQuiz(token: ByteArray, generation: Long, option: Int) =
                    publicQuiz.choose(generation, option)
                override fun returnQuiz(token: ByteArray) = publicQuiz.returnToWords()
            }
            activity.beginCreate()
        }
        enterPublicTestWalletPasscode(activity)
        SetupBackupUi(this).revealWords()
        await { descendants(activity.window.decorView).any { it is AndroidRecoveryOverlay } }
        mainNow {
            check(activity.nativeProductionCreates.get() == 0 && activity.nativePublicDraftRestores.get() == 1)
            val cells = descendants(recovery()).filterIsInstance<NativeSecretWordCell>().toList()
            assertPublicNativeWordGrid(cells)
            cells.forEach { cell -> check(cell.createAccessibilityNodeInfo().text == null) }
            check(recoveryButton(R.id.vault_native_recovery_primary, "I wrote them down").performClick())
            val choices = descendants(recovery()).filterIsInstance<Button>().filter {
                (it.tag as? String)?.startsWith("backup-option-") == true
            }.toList()
            check(choices.size == 5)
            check(choices.all { it.createAccessibilityNodeInfo().text == null })
        }
        closeRecovery()
        mainNow { activity.recoveryNativeOverride = null }
        evidence.put("publicCreatePresentationAndConfirmationProtected", true)
            .put("backupChallengeSynthetic", true)

        // Persist only the fixed public fixture to exercise the real stored-word
        // and passphrase overlays. All authorization below is the existing mock.
        stage = "AX public persisted restore"
        mainNow { activity.beginRestore() }
        enterPublicTestWalletPasscode(activity)
        repeat(24) { position ->
            mainNow {
                recoveryWordInput(checkNotNull(recovery()))
                    .setText((if (position == 23) "art" else "abandon") + " ")
            }
        }
        mainNow {
            check(recoveryButton(R.id.vault_native_recovery_primary, "Continue").performClick())
        }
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
            val cells = descendants(overlay).filterIsInstance<NativeSecretWordCell>().toList()
            assertPublicNativeWordGrid(cells)
            cells.forEach { cell -> check(cell.createAccessibilityNodeInfo().text == null) }
            check(descendants(overlay).filterIsInstance<Button>().single {
                it.id == R.id.vault_native_phrase_done
            }.performClick())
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

    private fun assertMaskedRecoveryAccessibilityTree() {
        waitForIdleSync()
        var root: AccessibilityNodeInfo? = null
        val deadline = SystemClock.uptimeMillis() + 5_000
        while (root == null && SystemClock.uptimeMillis() < deadline) {
            val candidate = uiAutomation.rootInActiveWindow
            if (candidate?.packageName?.toString() == targetContext.packageName) root = candidate
            else Thread.sleep(50)
        }
        val current = checkNotNull(root) { "The masked recovery app window was not published" }
        val hierarchy = accessibilityDescendants(current).joinToString("\n") { node ->
            listOf(node.text, node.contentDescription, node.hintText, node.stateDescription)
                .joinToString("|") { it?.toString().orEmpty() }
        }
        check(!Regex("\\b(?:abandon|art)\\b", RegexOption.IGNORE_CASE).containsMatchIn(hierarchy)) {
            "The masked recovery accessibility hierarchy published a public fixture word"
        }
    }

    private fun verifyPhraseGrid(activity: E2EMainActivity, report: Bundle) {
        stage = "public fixture 24-word grid"
        await { activity.hasWindowFocus() && activity.lastInventoryState == VaultInventoryState.EMPTY }
        mainNow {
            activity.recoveryNativeOverride = activity.createRecoveryNative { false }
            activity.beginCreate()
        }
        fun overlay() = descendants(activity.window.decorView).filterIsInstance<AndroidRecoveryOverlay>().single()
        fun assertGrid() = mainNow {
            val current = overlay()
            val cells = descendants(current).filterIsInstance<NativeSecretWordCell>().toList()
            assertPublicNativeWordGrid(cells)
            val grid = descendants(current).filterIsInstance<NativeSecretWordGrid>().single()
            val rows = (0 until grid.childCount).map { grid.getChildAt(it) as android.widget.LinearLayout }
            val columns = rows.first().childCount
            check(columns in 1..3 && rows.size * columns == 24)
            check(rows.all { it.childCount == columns })
            val configuration = activity.resources.configuration
            if (configuration.fontScale == 1f && configuration.screenWidthDp >= 375) check(columns == 3)
            if (configuration.fontScale >= 2f && configuration.screenWidthDp <= 375) check(columns == 1)
            cells.forEach { cell ->
                val paint = NativeSecretWordCell::class.java.getDeclaredField("wordPaint")
                    .apply { isAccessible = true }.get(cell) as android.graphics.Paint
                check(paint.measureText("abandon") <= cell.width)
                val node = cell.createAccessibilityNodeInfo()
                check(node.text == null)
                check(node.contentDescription?.toString()?.startsWith("Word ") == true)
            }
            check(descendants(current).filterIsInstance<TextView>().single {
                it.id == R.id.vault_native_recovery_title
            }.let { it.text.toString() == "Your secret passphrase" && it.isAccessibilityHeading })
            check(descendants(current).filterIsInstance<TextView>().any {
                it.text.toString() == "Write these 24 words on paper, in order."
            })
            check(descendants(current).filterIsInstance<TextView>().any {
                it.text.toString() == "Never type these words into another phone or app."
            })
        }
        fun capturePage(name: String, surface: () -> View = ::overlay) = mainNow {
            val view = surface()
            val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
            view.draw(android.graphics.Canvas(bitmap))
            val file = java.io.File(activity.filesDir, "$name.png")
            file.outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
            bitmap.recycle()
            report.putString(name, file.absolutePath)
        }
        fun assertBottomReachable(captureName: String? = null) {
            mainNow {
                val scroll = descendants(overlay()).filterIsInstance<android.widget.ScrollView>().single()
                scroll.scrollTo(0, maxOf(0, scroll.getChildAt(0).height - scroll.height))
            }
            waitForIdleSync()
            mainNow {
                val current = overlay()
                val warning = descendants(current).filterIsInstance<TextView>().single {
                    it.text.toString() == "Never type these words into another phone or app."
                }
                val warningBounds = android.graphics.Rect()
                check(warning.getGlobalVisibleRect(warningBounds) && warningBounds.height() > 0)
                val actionBounds = android.graphics.Rect()
                check(current.findViewById<View>(R.id.vault_native_recovery_primary)
                    .getGlobalVisibleRect(actionBounds) && actionBounds.height() > 0)
            }
            captureName?.let(::capturePage)
            mainNow {
                val current = overlay()
                val scroll = descendants(current).filterIsInstance<android.widget.ScrollView>().single()
                scroll.scrollTo(0, 0)
                scroll.post { scroll.scrollTo(0, 0) }
            }
            waitForIdleSync()
            SystemClock.sleep(100)
            waitForIdleSync()
            mainNow {
                check(descendants(overlay()).filterIsInstance<android.widget.ScrollView>().single().scrollY == 0)
            }
        }

        stage = "public creation PIN before words"
        enterPublicTestWalletPasscode(activity, captureSetupPage = { title, pad ->
            val confirming = title == R.string.native_wallet_confirm
            mainNow {
                val progress = pad.findViewById<NativeSetupProgress>(R.id.vault_native_setup_progress)
                check(progress.contentDescription == "Step 2 of 3: Lock")
                check(progress.fraction == if (confirming) 0.75f else 0.5f)
                check(descendants(pad).filterIsInstance<TextView>().none { it.text.toString() == "New vault" })
            }
            capturePage(if (confirming) "native-confirm-pin" else "native-set-pin") { pad }
        })
        stage = "public fixture word-free backup introduction"
        await { SetupBackupUi(this).introductionVisible() }
        mainNow { check(descendants(activity.window.decorView).none { it is NativeSecretWordCell }) }
        assertMaskedRecoveryAccessibilityTree()
        report.putBoolean("publicBackupIntroductionContainsNoWords", true)
        SetupBackupUi(this).revealWords()
        await { descendants(overlay()).filterIsInstance<NativeSecretWordCell>().count() == 24 }
        assertGrid()
        assertBottomReachable("phrase-grid-bottom-public")
        capturePage("phrase-grid-top-public")
        var cells = emptyList<NativeSecretWordCell>()
        mainNow { cells = descendants(overlay()).filterIsInstance<NativeSecretWordCell>().toList() }
        click(activity, R.id.vault_native_recovery_primary)
        await { descendants(overlay()).filterIsInstance<Button>()
            .count { (it.tag as? String)?.startsWith("backup-option-") == true } == 5 }
        mainNow {
            val quiz = descendants(overlay()).filterIsInstance<TextView>().toList()
            check(quiz.any { it.text.toString() == "Select word 1" })
            check(quiz.any { it.text.toString() == "3 wrong picks left" })
            check(quiz.none { it.text.toString() == "Confirm backup" })
            check(overlay().findViewById<View>(R.id.vault_native_setup_progress)
                .contentDescription == "Step 3 of 3: Back up")
        }
        capturePage("native-backup-quiz")
        click(activity, R.id.vault_native_recovery_close)
        await { !recoveryOwnerActive(activity) }
        mainNow {
            check(cells.all { !it.isAttachedToWindow })
            activity.recoveryNativeOverride = null
        }
        stage = "public restore PIN and first word"
        mainNow { activity.beginRestore() }
        enterPublicTestWalletPasscode(activity)
        await { descendants(activity.window.decorView)
            .any { it.id == R.id.vault_native_recovery_word_input && it.isShown } }
        mainNow {
            val restore = descendants(overlay()).toList()
            check(restore.filterIsInstance<android.widget.EditText>().size == 1)
            check(restore.filterIsInstance<TextView>().any {
                it.text.toString() == "Enter your secret passphrase"
            })
            val advance = overlay().findViewById<Button>(R.id.vault_native_recovery_primary)
            check(advance.text.toString() == "Continue" && !advance.isEnabled)
            assertRestoreProgress(overlay(), "0 of 24 words entered · Word 1")
        }
        capturePage("native-restore-word-entry")
        click(activity, R.id.vault_native_recovery_close)
        await { !recoveryOwnerActive(activity) }

        report.putString(
            "stream",
            "Public 24-word grid, row order, accessibility labels and concealment passed.\n",
        )
        report.putString("phraseLayoutProfile", JSONObject()
            .put("widthDp", activity.resources.configuration.screenWidthDp)
            .put("heightDp", activity.resources.configuration.screenHeightDp)
            .put("fontScale", activity.resources.configuration.fontScale.toDouble())
            .put("dark", AppAppearance.isDark(activity))
            .put("warningAndActionReachable", true)
            .toString())
    }

    private fun verifyNativeAccessibilitySurfaces(activity: E2EMainActivity, report: Bundle) {
        val configuration = activity.resources.configuration
        fun animationScale(name: String) = android.provider.Settings.Global.getFloat(
            activity.contentResolver,
            name,
            -1f,
        )
        val windowScale = animationScale(android.provider.Settings.Global.WINDOW_ANIMATION_SCALE)
        val transitionScale = animationScale(android.provider.Settings.Global.TRANSITION_ANIMATION_SCALE)
        val animatorScale = animationScale(android.provider.Settings.Global.ANIMATOR_DURATION_SCALE)
        val expectedDark = nativeAccessibilityTheme.endsWith("dark")
        check(kotlin.math.abs(configuration.fontScale - nativeAccessibilityScale) < 0.01f)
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
        val surfaceConfiguration = mainNowResult { phraseOverlay().resources.configuration }
        val dark = surfaceConfiguration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK ==
            android.content.res.Configuration.UI_MODE_NIGHT_YES
        check(kotlin.math.abs(surfaceConfiguration.fontScale - nativeAccessibilityScale) < 0.01f && dark == expectedDark)
        mainNow {
            val overlay = phraseOverlay()
            val title = descendants(overlay).filterIsInstance<TextView>().single {
                it.id == R.id.vault_native_phrase_title
            }
            check(title.text.toString() == "Your Secret Passphrase")
            check(title.isAccessibilityHeading)
            val cells = descendants(overlay).filterIsInstance<NativeSecretWordCell>().toList()
            assertPublicNativeWordGrid(cells)
            cells.forEach { cell ->
                val node = cell.createAccessibilityNodeInfo()
                check(node.text == null)
            }
        }
        capture(activity, report, "phraseAccessibilityTopPng")
        mainNow {
            val scroll = descendants(phraseOverlay()).filterIsInstance<android.widget.ScrollView>().single()
            scroll.scrollTo(0, maxOf(0, scroll.getChildAt(0).height - scroll.height))
        }
        await {
            val scroll = descendants(phraseOverlay()).filterIsInstance<android.widget.ScrollView>().single()
            val last = descendants(scroll).filterIsInstance<NativeSecretWordCell>().last()
            val lastBounds = android.graphics.Rect()
            val done = descendants(phraseOverlay()).filterIsInstance<Button>().single {
                it.id == R.id.vault_native_phrase_done
            }
            check(done.text.toString() == "Hide")
            val rect = android.graphics.Rect()
            (scroll.getChildAt(0).height <= scroll.height || scroll.scrollY > 0) &&
                last.getGlobalVisibleRect(lastBounds) && lastBounds.height() == last.height &&
                done.getGlobalVisibleRect(rect) && rect.height() == done.height && done.isEnabled
        }
        capture(activity, report, "phraseAccessibilityPng")
        click(activity, R.id.vault_native_phrase_done)
        await { phraseCompleted != null && descendants(activity.window.decorView).none { it is AndroidPhraseOverlay } }
        phraseCompleted!!.getOrThrow()

        stage = "native accessibility removal headings and cancel"
        val inventoryBefore = mainNowResult { activity.inspectNativeInventory() }
        check(inventoryBefore.state != VaultInventoryState.EMPTY)
        val walletName = mainNowResult { checkNotNull(WalletPresentation.read().name) }
        var removal: Result<VaultRetirementOutcome>? = null
        mainNow { activity.presentRetirement("99".repeat(32)) { removal = it } }
        await {
            descendants(activity.window.decorView).filterIsInstance<WalletPasscodeOverlay>()
                .singleOrNull()?.isShown == true
        }
        capture(activity, report, "removeAccessibilityPng")
        mainNow {
            val overlay = descendants(activity.window.decorView).filterIsInstance<WalletPasscodeOverlay>().single()
            val headings = descendants(overlay).filterIsInstance<TextView>()
                .filter { it.isShown && it.isAccessibilityHeading }.map { it.text.toString() }.toSet()
            check(headings == setOf("Enter this vault’s PIN"))
            check(descendants(overlay).filterIsInstance<TextView>().any {
                it.text.toString() == activity.getString(
                    R.string.native_wallet_remove_body,
                    walletName,
                )
            })
            val back = descendants(overlay).filterIsInstance<android.widget.ImageButton>()
                .single { it.contentDescription == activity.getString(R.string.native_wallet_back) }
            check(back.isShown && back.isEnabled && back.performClick())
        }
        await {
            removal != null && descendants(activity.window.decorView).none { it is WalletPasscodeOverlay }
        }
        check(removal!!.getOrThrow() == VaultRetirementOutcome.CANCELLED)
        check(mainNowResult { activity.inspectNativeInventory() } == inventoryBefore)

        if (nativeHiddenCapture) verifyNativeHiddenDesign(activity, report)

        report.putString(
            "nativeAccessibilityEvidence",
            JSONObject()
                .put("schema", "vault.android-native-accessibility.v1")
                .put("syntheticOnly", true)
                .put("fontScale", configuration.fontScale.toDouble())
                .put("requestedTheme", nativeAccessibilityTheme)
                .put("dark", dark)
                .put("activityUiMode", configuration.uiMode)
                .put("activityUiModeNightMask", configuration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK)
                .put("nativeSurfaceUiMode", surfaceConfiguration.uiMode)
                .put("restoreBackgroundRgb", report.getString("restorePngBackgroundRgb"))
                .put("confirmBackgroundRgb", report.getString("confirmPngBackgroundRgb"))
                .put("phraseBackgroundRgb", report.getString("phraseAccessibilityPngBackgroundRgb"))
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

    /** Excluded renderer: public native field fixtures, no hidden-vault submission. */
    private fun verifyNativeHiddenDesign(activity: E2EMainActivity, report: Bundle) {
        stage = "public native hidden-vault design"
        var completed: Result<Unit>? = null
        mainNow { activity.presentPassphrase("ab".repeat(32)) { completed = it } }
        fun overlay() = descendants(activity.window.decorView).filterIsInstance<AndroidPassphraseOverlay>().single()
        await { descendants(activity.window.decorView).any { it is AndroidPassphraseOverlay && it.isShown } }
        val fields = mainNowResult { passphraseInputs(overlay()).also(::checkPassphraseInputPrivacy) }
        fun frames(prefix: String) {
            mainNow {
                activity.getSystemService(android.view.inputmethod.InputMethodManager::class.java)
                    ?.hideSoftInputFromWindow(overlay().windowToken, 0)
                fields.forEach { it.clearFocus() }
            }
            waitForIdleSync()
            await { activity.window.decorView.rootWindowInsets?.isVisible(android.view.WindowInsets.Type.ime()) != true }
            val scroll = mainNowResult { descendants(overlay()).filterIsInstance<android.widget.ScrollView>().single() }
            val bottom = mainNowResult { maxOf(0, scroll.getChildAt(0).height - scroll.height) }
            val step = mainNowResult { (scroll.height * .78f).toInt().coerceAtLeast(1) }
            val pages = (1 + (bottom + step - 1) / step).coerceAtMost(24)
            repeat(pages) { page ->
                mainNow { scroll.scrollTo(0, minOf(bottom, page * step)) }
                waitForIdleSync()
                capture(activity, report, "${prefix}S${page + 1}Png")
            }
            report.putInt(prefix + "Segments", pages)
        }
        frames("hiddenEntry")
        mainNow {
            fields.last().onEditorAction(android.view.inputmethod.EditorInfo.IME_ACTION_DONE)
        }
        waitForIdleSync()
        Thread.sleep(200)
        frames("hiddenError")
        mainNow {
            fields.forEach { it.setText("public fixture"); it.clearFocus() }
            checkPassphraseInputPrivacy(fields)
            check(overlay().findViewById<View>(R.id.vault_native_passphrase_open).isEnabled)
        }
        frames("hiddenMasked")
        mainNow { overlay().close() }
        await { completed != null && !activity.nativeVault.isBusy && descendants(activity.window.decorView).none { it is AndroidPassphraseOverlay } }
        check((completed!!.exceptionOrNull() as? VaultFailure)?.code == VaultFailureCode.CANCELLED)
        mainNow { check(fields.all { it.text.isEmpty() && !it.isAttachedToWindow }) }
        report.putBoolean("nativeHiddenPublicFixtureCancelledAndCleared", true)
    }

    private fun verifyPhraseNavigation(activity: E2EMainActivity, report: Bundle) {
        stage = "Flutter phrase warning and denied authentication"
        openFlutterSettings()
        revealFlutter("Show secret passphrase")
        clickFlutter(FlutterControlId.PHRASE_ENTRY)
        awaitFlutter("View in private")
        mainNow {
            check(descendants(activity.window.decorView).none { it is AndroidPhraseOverlay })
            check(activity.testAuth.overlay == null)
        }
        fun launch() {
            if (flutterScreenNode(FlutterScreenId.SETTINGS)?.isVisibleToUser == true) {
                revealFlutter("Show secret passphrase")
                clickFlutter(FlutterControlId.PHRASE_ENTRY)
                awaitFlutter("View in private")
            }
            activateFlutterAssistive(FlutterControlId.PHRASE_APPROVE)
        }
        launch()
        await { activity.testAuth.overlay?.isShown == true }
        deny(activity)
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
                check(title.text.toString() == "Your Secret Passphrase")
                check(title.isAccessibilityHeading)
                val cells = descendants(overlay).filterIsInstance<NativeSecretWordCell>().toList()
                assertPublicNativeWordGrid(cells)
                cells.forEach { cell ->
                    val info = cell.createAccessibilityNodeInfo()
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
        awaitFlutterScreen(FlutterScreenId.SETTINGS)
        awaitFlutterActions(FlutterControlId.PHRASE_ENTRY)
        check(flutterNode("Secret passphrase hidden.") == null)
        mainNow { check(!activity.nativeVault.isBusy && descendants(activity.window.decorView).none { it is AndroidPhraseOverlay }) }

        stage = "Flutter native phrase back cancellation"
        launch(); allow(activity); assertGrid()
        check(uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_BACK))
        awaitFlutterScreen(FlutterScreenId.SETTINGS)
        revealFlutter("Show secret passphrase")
        awaitFlutterActions(FlutterControlId.PHRASE_ENTRY)
        check(flutterNode("Secret passphrase viewing cancelled.") == null)
        mainNow { check(!activity.nativeVault.isBusy && descendants(activity.window.decorView).none { it is AndroidPhraseOverlay }) }
        stage = "Flutter native phrase background retirement"
        launch(); allow(activity); assertGrid()
        check(uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_HOME))
        await { !activity.hasWindowFocus() && !activity.nativeVault.isBusy && descendants(activity.window.decorView).none { it is AndroidPhraseOverlay } }
        targetContext.startActivity(fixtureIntent()
            .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK or android.content.Intent.FLAG_ACTIVITY_REORDER_TO_FRONT))
        await { activity.hasWindowFocus() }
        awaitFlutter("Viewing stopped")
        awaitFlutter("Your secret passphrase was hidden because the screen locked or you left Vizor Vault. View it again in a private place.")
        awaitFlutterActions(FlutterControlId.PHRASE_CLOSE)
        check(flutterNode("Secret passphrase viewing cancelled.") == null)
        mainNow { check(!activity.nativeVault.isBusy && descendants(activity.window.decorView).none { it is AndroidPhraseOverlay }) }
        clickFlutter(FlutterControlId.PHRASE_CLOSE)
        awaitFlutterScreen(FlutterScreenId.SETTINGS)
        revealFlutter("Show secret passphrase")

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
        revealFlutter("Show secret passphrase")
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
        check(flutterNode("Set up new vault") == null)
        check(flutterNode("Restore from secret passphrase") == null)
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
        report.putString("flutterCustodyFaultCases", JSONObject().put("schema", "vault.custody-fault-ui.v1")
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
                appFlow &&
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
            check(targetContext.packageName == "com.keplr.vizor.vault.e2e")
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
            check(appFlow)
            check(targetContext.packageName == "com.keplr.vizor.vault.e2e")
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
        val visible = listOf("Wallet locked", "Vault storage needs attention", "Readiness check result", "Check what Vizor can see", "To your wallet app", "Create wallet", "Other options",
            "Review payment", "Review transactions", "Review shielding", "Review migration", "Review internal move",
            "Review transfer", "Show response",
            "Delegate voting power", "Continue voting delegation", "Show to your wallet app",
            "View in private", "View secret passphrase",
            "Secret passphrase viewing cancelled.", "Secret passphrase viewing did not complete. Try again while this app is active.",
            "The account could not be revealed. Keep your secret passphrase and inspect this device before retrying.",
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

    private fun awaitSharedSpendHome() {
        awaitFlutterScreen(FlutterScreenId.HOME)
        // Introductory guidance is gone; the live account and action roles
        // are the Home witnesses after the explicit introduction dismissal.
        stage = "shared-spend visible Home account and actions"
        scrollFlutterToTop()
        awaitGeneratedBaseWalletName()
        if (restoreEntryPath) revealFlutter("Connect Vizor Wallet")
        awaitReachableHomeActions()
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
        awaitReachableHomeActions()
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

    private fun awaitReachableHomeActions() {
        // The current compact Home scrolls. Prove each existing action is
        // visible and enabled on this same screen, ending at Scan Request.
        for (id in listOf(FlutterControlId.HOME_CONNECT_WALLET, FlutterControlId.ACTION_SCAN_REQUEST)) {
            var found = false
            for (forward in listOf(true, false)) {
                repeat(20) {
                    check(flutterScreenNode(FlutterScreenId.HOME)?.isVisibleToUser == true)
                    if (flutterNode(id, action = true) != null) {
                        found = true
                        return@repeat
                    }
                    if (!found) {
                        swipeFlutter(forward)
                        Thread.sleep(150)
                    }
                }
                if (found) break
            }
            check(found) { "Home action is not reachable: ${id.value}" }
            awaitFlutterActions(id)
        }
        check(flutterScreenNode(FlutterScreenId.HOME)?.isVisibleToUser == true)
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

    private fun awaitGeneratedBaseWalletName() {
        await {
            val name = flutterNode(FlutterControlId.HOME_WALLET_NAME)
                ?.contentDescription?.toString() ?: return@await false
            if (name == "Hidden vault") return@await true
            if (name.isBlank() || name in setOf("Wallet", "Account 0") ||
                name.matches(Regex("Vault [0-9]+"))) return@await false
            currentBaseWalletName = name
            true
        }
    }

    private fun awaitLockedHome() {
        await {
            val activity = currentActivity ?: error("Missing owned app activity")
            activity.lastInventoryState == VaultInventoryState.LOCKED && !activity.nativeVault.isBusy
        }
        awaitFlutterScreen(FlutterScreenId.HOME)
        awaitGeneratedBaseWalletName()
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
            val open = overlay.findViewById<View>(R.id.vault_native_passphrase_open)
            check(!open.isEnabled)
            inputs.forEach { it.setText("public keyboard probe") }
            check(open.isEnabled)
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
            R.id.vault_native_passphrase_input to "Extra word",
            R.id.vault_native_passphrase_confirmation to "Enter it again",
            R.id.vault_native_passphrase_open to "Open",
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
            val overlay = descendants(activity.window.decorView).filterIsInstance<AndroidPassphraseOverlay>().single()
            passphraseInputs(overlay).forEach { it.editableText.clear() }
            check(!overlay.findViewById<View>(R.id.vault_native_passphrase_open).isEnabled)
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
        check(targetContext.packageName == "com.keplr.vizor.vault.e2e")
        (polishAppearance ?: if (profile.endsWith("dark")) SystemAppearance.DARK
        else SystemAppearance.LIGHT).apply(this)
        val fileProfile = polishAppearance?.let { "${it.wire}-$profile" } ?: profile
        val publicPresentationIds = setOf("wallet-name", "connect-introduction")
        val selectedPublic = polishCaptureIds?.takeIf { ids -> ids.any { it in publicPresentationIds } }
        if (selectedPublic != null) {
            check(profile in setOf("light", "dark"))
            check(selectedPublic.isNotEmpty() && selectedPublic.all { it in publicPresentationIds })
            val appearance = if (profile.endsWith("dark")) SystemAppearance.DARK else SystemAppearance.LIGHT
            runVaultUnlockCapture(appearance, creating = false, usePIN = false, malformedExpectedEnabled = null, report) { owned ->
                capturePublicPresentationCatalog(owned, profile, selectedPublic, report)
            }
            finish(Activity.RESULT_OK, report)
            return
        }
        val publicPhraseReshow = polishCaptureIds == setOf("recovery-words", "recovery-words-bottom")
        val publicBackupCapture = polishCaptureIds?.any {
            it in setOf("create-introduction", "create-confirm-exhausted", "create-save", "create-protecting")
        } == true
        val intent = fixtureIntent().addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (publicPhraseReshow || publicBackupCapture) intent.putExtra("vaultMultiWalletStoreMode", true)
        // Existing isolated public-restored fixture for visual CREATE coverage;
        // this does not establish generated-backup or hardware custody correctness.
        if (publicBackupCapture) intent.putExtra("vaultPublicRecoveryFixture", true)
        val activity = startActivitySync(intent) as E2EMainActivity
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
        val serif = activity.assets.open("flutter_assets/assets/fonts/YoungSerif-Medium.ttf").use { it.readBytes() }
        val serifHash = java.security.MessageDigest.getInstance("SHA-256").digest(serif).joinToString("") { "%02x".format(it) }
        check(serif.size == 280128 && serifHash == "f9e187cffb65be6295fd52653890f83b1983a47196df8e4c2ffaddefed8aec29")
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
        fun recordPublicBackup(id: String) {
            val backup = SetupBackupUi(this)
            await { when (id) {
                "create-introduction" -> backup.introductionVisible() && backup.revealEnabled()
                "create-confirm-exhausted" -> backup.exhaustedVisible()
                "create-save", "create-confirm-done" -> backup.confirmedVisible() && backup.saveEnabled()
                "create-protecting" -> backup.confirmedVisible() && backup.savingVisible() && !backup.saveEnabled()
                else -> false
            } }
            val secure = android.view.WindowManager.LayoutParams.FLAG_SECURE
            val before = mainNowResult {
                check(descendants(activity.window.decorView).none { it is NativeSecretWordCell })
                val ownership = Triple(activity.nativeVault.isBusy,
                    AndroidVaultStorageGate.process.hasForeignOwner(null),
                    AndroidVaultStorageGate.process.removalPending)
                check(activity.window.attributes.flags and secure != 0)
                activity.window.clearFlags(secure)
                ownership
            }
            try {
                waitForIdleSync()
                // Settle the public entrance fade for a static After; this
                // neither acknowledges its frame nor drives native work.
                Thread.sleep(350)
                val bitmap = checkNotNull(uiAutomation.takeScreenshot())
                try {
                    java.io.File(directory, "polish-android-$id-$fileProfile-s1.png")
                        .outputStream().use { check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it)) }
                } finally { bitmap.recycle() }
            } finally {
                mainNow {
                    activity.window.addFlags(secure)
                    check(activity.window.attributes.flags and secure != 0)
                }
            }
            mainNow {
                check(before == Triple(activity.nativeVault.isBusy,
                    AndroidVaultStorageGate.process.hasForeignOwner(null),
                    AndroidVaultStorageGate.process.removalPending))
            }
            metrics.put(JSONObject().put("screen_id", id).put("profile", profile)
                .put("public_fixture_only", true).put("actual_flutter_screen", true)
                .put("capture_method", "isolated E2E UiAutomation screenshot; secure flag restored")
                .put("flag_secure_restored", true).put("same_native_owner", true))
        }
        fun record(id: String) {
            if (polishCaptureIds?.let { id !in it } == true) return
            if (polishNativeCorrections && id !in setOf("create-words", "create-confirm", "create-confirm-partial",
                    "restore-entry", "restore-checksum-error", "restore-all-entered", "privacy-cover")) return
            if (polishNativeFollowup && !polishReleased2075 && id !in setOf("create-words", "create-confirm", "create-confirm-partial", "create-confirm-done", "create-save", "create-protecting", "passphrase-space",
                    "restore-entry", "restore-checksum-error", "restore-all-entered", "restore-protecting",
                    "restore-wallet-start-none", "restore-wallet-start-month", "restore-wallet-start-back-review", "restore-wallet-start-height",
                    "phrase-unlock", "recovery-words", "remove-native-confirmation", "remove-native-acknowledged",
                    "remove-native-pending", "passphrase-empty-error", "privacy-cover")) return
            if (polishChangedWords && id !in setOf("create-words", "create-confirm", "create-save", "recovery-words")) return
            if (polishAppearance != null && id !in setOf("restore-entry", "restore-invalid", "passphrase-entry", "recovery-words", "remove-native-confirmation")) return
            stage = "native catalog $profile $id"
            if (id in setOf("create-introduction", "create-confirm-exhausted", "create-save",
                    "create-confirm-done", "create-protecting")) {
                recordPublicBackup(id)
                return
            }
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
                    it is AndroidRecoveryOverlay || it is AndroidPassphraseOverlay || it is AndroidPhraseOverlay || it is WalletPasscodeOverlay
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
                        it is AndroidPhraseOverlay || it is WalletPasscodeOverlay }.toList()
                    check(overlays.isNotEmpty())
                    val osMode = activity.resources.configuration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK
                    check(osMode == if (appearance.dark) android.content.res.Configuration.UI_MODE_NIGHT_YES else
                        android.content.res.Configuration.UI_MODE_NIGHT_NO)
                    val expectedDark = appearance.dark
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
                if (id == "create-words" || id == "recovery-words") {
                    assertPublicNativeWordGrid(descendants(view).filterIsInstance<NativeSecretWordCell>().toList())
                }
                val words = descendants(view).filterIsInstance<NativeSecretWordCell>().map {
                    it.createAccessibilityNodeInfo().text?.toString()
                }.toList()
                val publicPhrases = listOf(List(23) { "abandon" } + "art") +
                    (if (id == "restore-checksum-error") listOf(List(24) { "abandon" }) else emptyList())
                check(words.isEmpty() || publicPhrases.any { phrase -> words.withIndex().all {
                    it.value.isNullOrEmpty() || it.value == phrase.getOrNull(it.index)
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
                        (scroll as? NativeEdgeFadeScrollView)?.let { plainScroll ->
                            edgeSamples.put(JSONObject().put("segment", page + 1)
                                .put("scroll_y_px", plainScroll.scrollY)
                                .put("vertical_indicator", plainScroll.isVerticalScrollBarEnabled)
                                .put("horizontal_indicator", plainScroll.isHorizontalScrollBarEnabled))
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
                listOf(R.id.vault_native_recovery_suggestion_0,
                    R.id.vault_native_recovery_suggestion_1, R.id.vault_native_recovery_suggestion_2,
                    R.id.vault_native_recovery_suggestion_3, R.id.vault_native_recovery_suggestion_4).forEachIndexed { ordinal, resource ->
                    descendants(view).filterIsInstance<Button>().singleOrNull { it.id == resource && it.isShown }?.let { chip ->
                        chips.put(JSONObject().put("role", "suggestion-${ordinal + 1}")
                            .put("width_px", chip.width).put("height_px", chip.height).put("font_px", chip.textSize.toDouble()))
                    }
                }
                descendants(view).filterIsInstance<TextView>().filter { it.isAccessibilityHeading }.forEach { title ->
                    check(title.autoSizeTextType == TextView.AUTO_SIZE_TEXT_TYPE_NONE)
                    val layout = title.layout
                    if (title.parent is NativeRecoveryTitleBar) {
                        check(title.contentDescription.toString() == title.text.toString())
                        check(layout != null && layout.lineCount > 0 &&
                            layout.getLineEnd(layout.lineCount - 1) == title.text.length)
                    }
                    if (layout != null) repeat(layout.lineCount) { line -> check(layout.getEllipsisCount(line) == 0) }
                    if (polishFg15 && title.isShown && title is NativeVizorText &&
                        title.lineBoxSp == VaultFoundationTokens.title.lineHeightSp) {
                        val promptLayout = checkNotNull(layout)
                        val copy = title.text.toString()
                        val floor = android.util.TypedValue.applyDimension(
                            android.util.TypedValue.COMPLEX_UNIT_SP, 16f, title.resources.displayMetrics,
                        )
                        check(title.textSize >= floor - 0.5f) { "Passcode heading below the reading floor" }
                        for (line in 1 until promptLayout.lineCount) {
                            val offset = promptLayout.getLineStart(line)
                            check(copy[offset - 1].isWhitespace() || copy[offset].isWhitespace()) {
                                "Passcode heading breaks inside a word"
                            }
                        }
                    }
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
                    "passphrase-entry", "passphrase-masked", "passphrase-empty-error", "passphrase-space")) {
                recordCatalogIme(id)
            }
        }
        fun recovery() = MainActivity::class.java.getDeclaredField("recoveryOverlay")
            .apply { isAccessible = true }.get(activity) as? AndroidRecoveryOverlay
        fun closeRecovery() {
            val backup = SetupBackupUi(this)
            if (backup.introductionVisible() || backup.confirmedVisible() || backup.exhaustedVisible()) backup.exit()
            else mainNow { recovery()?.close() }
            await { recovery() == null && !activity.nativeVault.isBusy }
        }
        if (polishFg15) {
            fun open(
                purpose: WalletPasscodePurpose,
                failure: VaultFailure? = null,
                name: String? = null,
                authorizationDetail: String? = null,
            ) = mainNowResult {
                val parent = activity.findViewById<ViewGroup>(android.R.id.content)
                WalletPasscodeOverlay(activity, purpose, { digits, reply ->
                    // Only public fixture digits enter this capture-only owner.
                    digits.fill(0)
                    if (failure != null) reply(Result.failure(failure))
                }, { done -> done(Result.success(Unit)) }, {}, name,
                    showsSetupProgress = purpose == WalletPasscodePurpose.SET,
                    authorizationDetail = authorizationDetail).also { it.present(parent) }
            }
            fun enter(overlay: WalletPasscodeOverlay, count: Int) = mainNow {
                val digit = descendants(overlay).filterIsInstance<Button>().single { it.text.toString() == "1" }
                repeat(count) { check(digit.isEnabled); check(digit.performClick()) }
            }
            fun close(overlay: WalletPasscodeOverlay) {
                mainNow { overlay.close() }
                await { overlay.parent == null }
            }
            fun hasLabel(overlay: WalletPasscodeOverlay, label: Int) =
                descendants(overlay).filterIsInstance<TextView>().any {
                    it.isShown && it.text.toString() == activity.getString(label)
                }

            fun verifyPINBodyVisible(overlay: WalletPasscodeOverlay) = mainNow {
                if (!profile.startsWith("dense")) return@mainNow
                val views = descendants(overlay)
                val keys = views.filterIsInstance<Button>()
                    .filter { it.text.toString().singleOrNull()?.isDigit() == true }.toList()
                check(keys.size == 10)
                val scroll = views.filterIsInstance<android.widget.ScrollView>().single()
                val scrollBounds = android.graphics.Rect()
                check(scroll.getGlobalVisibleRect(scrollBounds))
                for (key in keys) {
                    val keyBounds = android.graphics.Rect()
                    check(key.getGlobalVisibleRect(keyBounds) &&
                        keyBounds.top >= scrollBounds.bottom && keyBounds.height() == key.height) {
                        "A public keypad target is clipped or intrudes into the prompt"
                    }
                }
                descendants(scroll).filter {
                    it.isShown && (it is TextView && it.text.isNotBlank() ||
                        it.contentDescription?.toString()?.endsWith("digits entered") == true)
                }.forEach { item ->
                    val visible = android.graphics.Rect()
                    check(item.getGlobalVisibleRect(visible) && visible.height() == item.height) {
                        "Clipped public PIN ${item.javaClass.simpleName}: scroll=$scrollBounds view=${item.height} visible=$visible"
                    }
                }
            }
            fun eraseKey(overlay: WalletPasscodeOverlay) = descendants(overlay)
                .filterIsInstance<Button>().single {
                    it.contentDescription.toString() == activity.getString(R.string.native_wallet_erase)
                }

            val setup = open(WalletPasscodePurpose.SET, VaultFailure(VaultFailureCode.PASSCODE_UNAVAILABLE))
            verifyPINBodyVisible(setup)
            check(mainNowResult { !eraseKey(setup).isShown })
            record("passcode-set-after-restore")
            enter(setup, 6)
            await { hasLabel(setup, R.string.native_wallet_confirm) }
            record("passcode-confirm")
            verifyPINBodyVisible(setup)
            enter(setup, 6)
            await { hasLabel(setup, R.string.native_wallet_different) }
            record("passcode-duplicate")
            verifyPINBodyVisible(setup)
            close(setup)

            val unlock = open(WalletPasscodePurpose.UNLOCK, VaultFailure(VaultFailureCode.PASSCODE_MISMATCH))
            record("passcode-unlock")
            verifyPINBodyVisible(unlock)
            enter(unlock, 1)
            check(mainNowResult { eraseKey(unlock).isShown && eraseKey(unlock).compoundDrawables[1] != null })
            record("passcode-unlock-input-one")
            enter(unlock, 4)
            record("passcode-unlock-input-five")
            enter(unlock, 1)
            await { hasLabel(unlock, R.string.native_wallet_no_match) }
            record("passcode-no-match")
            close(unlock)

            val waiting = open(WalletPasscodePurpose.UNLOCK,
                VaultFailure(VaultFailureCode.PASSCODE_DELAYED, waitMs = 30_000))
            enter(waiting, 6)
            await {
                descendants(waiting).filterIsInstance<TextView>().any {
                    it.isShown && it.text.toString().startsWith("Try again in ")
                }
            }
            verifyPINBodyVisible(waiting)
            check(mainNowResult {
                descendants(waiting).filterIsInstance<Button>()
                    .filter { it.text.toString() in ('0'..'9').map(Char::toString) }
                    .let { digits -> digits.count() == 10 && digits.all { !it.isEnabled && it.alpha < .6f } }
            })
            record("passcode-wait")
            close(waiting)

            val remove = open(WalletPasscodePurpose.DELETE, name = "A long public fixture wallet name for this display test")
            record("passcode-delete")
            close(remove)

            if (polishCaptureIds?.contains("passcode-old") == true) {
                val previous = open(WalletPasscodePurpose.OLD_PASSCODE)
                record("passcode-old")
                close(previous)
            }

            val phrase = open(WalletPasscodePurpose.REAUTHORIZE,
                authorizationDetail = targetContext.getString(R.string.native_wallet_pin_named_phrase_detail, "Vault 1"))
            record("passcode-authorize-phrase")
            verifyPINBodyVisible(phrase)
            close(phrase)
            val authorization = open(WalletPasscodePurpose.REAUTHORIZE,
                authorizationDetail = targetContext.getString(R.string.native_wallet_pin_sign_payment_detail, "1.25 ZEC", "u1qz7f3…kc2m9p8"))
            record("passcode-authorize-signing")
            verifyPINBodyVisible(authorization)
            enter(authorization, 6)
            check(mainNowResult { descendants(authorization).filterIsInstance<Button>().none { it.isEnabled } })
            record("passcode-authorize-submitting")
            close(authorization)
            java.io.File(directory, "metrics-$fileProfile.json").writeText(metrics.toString(2))
            report.putString("polishCatalogDirectory", directory.absolutePath)
            report.putBoolean("publicFixtureOnly", true)
            finish(Activity.RESULT_OK, report)
            return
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
        if (!publicPhraseReshow && !polishFg14 && polishAppearance == null && !polishNativeEntryOnly && polishCaptureIds != setOf("passphrase-space")) {
            stage = "public native create screenshots"
            mainNow {
                val direct = DirectRecoveryNative { false }
                activity.recoveryNativeOverride = object : RecoveryNative by direct {
                    // Keep the native creation phase; replace only the display
                    // packet before any generated word can reach a screenshot.
                    override fun words(token: ByteArray) = ByteArray(52).also { it[51] = 102 }
                    private val quiz = E2EPublicBackupQuiz().apply { prepare(0, 102) }
                    override fun beginQuiz(token: ByteArray) = quiz.begin()
                    override fun chooseQuiz(token: ByteArray, generation: Long, option: Int) =
                        quiz.choose(generation, option)
                    override fun returnQuiz(token: ByteArray) = quiz.returnToWords()
                }
                activity.recoveryResult = null
            }
            // Protected handoff requires the real Dart private-operation owner.
            launchFlutterCreation(activity)
            creationFromFlutter = true
            record("create-introduction")
            SetupBackupUi(this).revealWords()
            await { recovery() != null && recovery()?.parent != null }
            record("create-words")
            click(activity, R.id.vault_native_recovery_primary)
            stage = "native catalog $profile public backup quiz"
            fun quizSession(): AndroidRecoverySession =
                AndroidRecoveryOverlay::class.java.getDeclaredField("recoverySession").apply { isAccessible = true }
                    .get(checkNotNull(recovery())) as AndroidRecoverySession
            fun answer(option: Int) {
                // Native quiz feedback deliberately disables clicks until its
                // next rendered choices. Looper idle alone does not prove that.
                await {
                    descendants(checkNotNull(recovery())).filterIsInstance<Button>().any {
                        it.tag == "backup-option-$option" && it.isShown && it.isEnabled && it.isClickable
                    }
                }
                val previous = mainNowResult { quizSession().quizGeneration }
                mainNow {
                    val choice = descendants(checkNotNull(recovery())).filterIsInstance<Button>().single {
                        it.tag == "backup-option-$option"
                    }
                    check(choice.isEnabled && choice.isClickable && choice.performClick())
                }
                await {
                    val overlay = checkNotNull(recovery())
                    quizSession().quizGeneration > previous && (overlay.isPubliclyDetached ||
                        descendants(overlay).filterIsInstance<Button>().any {
                            it.tag == "backup-option-$option" && it.isShown && it.isEnabled && it.isClickable
                        })
                }
            }
            await { recovery() != null && quizSession().quizIndex == 0 }
            record("create-confirm")
            if (polishFg13) {
                answer(2)
                check(quizSession().quizTriesLeft == 2)
                record("create-confirm-mismatch")
                repeat(2) { answer(2) }
                check(quizSession().phase == AndroidRecoverySession.Phase.EXHAUSTED)
                await { SetupBackupUi(this).exhaustedVisible() }
                record("create-confirm-exhausted")
                SetupBackupUi(this).showWordsAgain()
                await { quizSession().phase == AndroidRecoverySession.Phase.REVEALING }
                record("create-confirm-fresh-start")
                click(activity, R.id.vault_native_recovery_primary)
                check(quizSession().quizIndex == 0 && quizSession().quizTriesLeft == 3)
                record("create-quiz-restart")
                answer(1)
                record("create-confirm-partial")
                repeat(22) { answer(1) }
                check(quizSession().quizIndex == 23)
                record("create-confirm-last-word")
                answer(1)
                check(quizSession().quizVerified)
                record("create-confirm-done")
            } else if (polishChangedWords || polishNativeFollowup) {
                if (backupFailureCapture == null) {
                    answer(1)
                    if (polishNativeFollowup) record("create-confirm-partial")
                    repeat(23) { answer(1) }
                    check(quizSession().quizVerified)
                    check(descendants(checkNotNull(recovery())).none { it is EditText })
                    record("create-confirm-done")
                    if (polishCaptureIds?.contains("create-confirm-done") == true) {
                        metrics.getJSONObject(metrics.length() - 1).put("recovery_mode", "CREATE")
                            .put("recovery_phase", "CONFIRMING").put("word_count", 24)
                            .put("native_save_pending", true)
                    }
                    if (polishCaptureIds == setOf("create-confirm-done")) {
                        closeRecovery()
                        awaitFlutter("You confirm")
                        awaitFlutterActions(FlutterControlId.SETUP_CREATE)
                        check(flutterScreenNode(FlutterScreenId.WELCOME) == null)
                        check(flutterNode("Vault setup cancelled.") == null)
                        java.io.File(directory, "metrics-$fileProfile.json").writeText(metrics.toString(2))
                        report.putString("polishCatalogDirectory", directory.absolutePath)
                        report.putBoolean("publicFixtureOnly", true)
                        report.putBoolean("osAuthenticationEstablished", false)
                        finish(Activity.RESULT_OK, report)
                        return
                    }
                }
                if (authenticationLockedCapture) {
                    mainNow {
                        val overlay = checkNotNull(recovery())
                        val session = AndroidRecoveryOverlay::class.java.getDeclaredField("recoverySession")
                            .apply { isAccessible = true }.get(overlay) as AndroidRecoverySession
                        check(!activity.nativeVault.isBusy && activity.testAuth.snapshot().length() == 0)
                        check(session.quizVerified)
                        // Reuse the view-only authenticationFailure fixture from
                        // RecoveryInputPresentationTest. No coordinator admission:
                        // erase the real ephemeral draft before clearing its local token.
                        check(session.commit({ token, _ ->
                            check(checkNotNull(activity.recoveryNativeOverride).abort(token) == 0)
                            true
                        }, { _ ->
                            false
                        }))
                        val retry: () -> Boolean = { false }
                        AndroidRecoveryOverlay::class.java.declaredMethods
                            .single { it.name == "authenticationRetry" }.apply { isAccessible = true }
                            .invoke(overlay, VaultFailureCode.PASSCODE_DELAYED, retry)
                        check(session.phase == AndroidRecoverySession.Phase.COMMITTING)
                        check(descendants(overlay).none { it is NativeSecretWordCell || it is android.widget.EditText })
                        check(descendants(overlay).filterIsInstance<TextView>().any {
                            it.text.toString() == activity.getString(R.string.native_wallet_lock_unconfirmed)
                        })
                        check(!activity.nativeVault.isBusy && activity.testAuth.snapshot().length() == 0)
                        check(activity.testAuth.overlay?.isShown != true)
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
                        answer(2)
                        await {
                            val current = quizSession()
                            if (attempt == 2) current.phase == AndroidRecoverySession.Phase.EXHAUSTED
                            else current.phase == AndroidRecoverySession.Phase.CONFIRMING &&
                                current.quizIndex == 0 && current.quizTriesLeft == 2 - attempt
                        }
                    }
                    if (backupFailureCapture == "create-confirm-fresh-start") {
                        SetupBackupUi(this).showWordsAgain()
                        await {
                            val current = quizSession()
                            current.phase == AndroidRecoverySession.Phase.REVEALING &&
                                current.selectedCount == 24 && !current.quizVerified &&
                                current.wordIndex(0) == 0 && current.wordIndex(23) == 102
                        }
                    }
                    record(backupFailureCapture)
                    metrics.getJSONObject(metrics.length() - 1)
                        .put("confirmation_result_source", "capture_only_public_fixture_mock")
                        .put("real_rust_confirmation_established", false)
                        .put("attempts_presented", attempts)
                        .put("same_draft_reshown", backupFailureCapture == "create-confirm-fresh-start")
                    closeRecovery()
                    awaitFlutterActions(FlutterControlId.SETUP_CREATE)
                    java.io.File(directory, "metrics-$fileProfile.json").writeText(metrics.toString(2))
                    report.putString("polishCatalogDirectory", directory.absolutePath)
                    report.putBoolean("publicFixtureOnly", true)
                    report.putBoolean("osAuthenticationEstablished", false)
                    finish(Activity.RESULT_OK, report)
                    return
                }
                await { SetupBackupUi(this).confirmedVisible() }
                record("create-save")
                if (polishCaptureIds?.contains("create-protecting") == true) {
                    val entered = java.util.concurrent.CountDownLatch(1)
                    val release = java.util.concurrent.CountDownLatch(1)
                    mainNow { activity.recoveryCommitBarrier = {
                        entered.countDown()
                        check(release.await(15, java.util.concurrent.TimeUnit.SECONDS))
                    } }
                    try {
                        SetupBackupUi(this).save()
                        check(entered.await(10, java.util.concurrent.TimeUnit.SECONDS))
                        await { SetupBackupUi(this).savingVisible() }
                        check(SetupBackupUi(this).confirmedVisible() && !SetupBackupUi(this).saveEnabled())
                        mainNow { check(activity.nativeVault.isBusy && recovery()?.isPubliclyDetached == true) }
                        record("create-protecting")
                    } finally {
                        release.countDown()
                        mainNow { activity.recoveryCommitBarrier = null }
                    }
                    await { recovery() == null && !activity.nativeVault.isBusy }
                    awaitFlutterScreen(FlutterScreenId.HOME)
                    awaitGeneratedBaseWalletName()
                    dismissHomeIntroduction()
                    awaitFlutterActions(FlutterControlId.ACTION_SCAN_REQUEST)
                    mainNow {
                        check(!AndroidVaultStorageGate.process.hasCleanupFault)
                        check(!AndroidVaultStorageGate.process.hasForeignOwner(null))
                        check(activity.inspectNativeInventory().state == VaultInventoryState.LOCKED)
                    }
                    metrics.getJSONObject(metrics.length() - 1)
                        .put("busy_surface", "actual_flutter_confirmed_with_disabled_save")
                        .put("accepted_native_worker_held", true)
                        .put("synthetic_publication_and_cleanup_completed", true)
                        .put("actual_usable_home_observed", true)
                        .put("fresh_authorization_requested", false)
                    java.io.File(directory, "metrics-$fileProfile.json").writeText(metrics.toString(2))
                    report.putString("polishCatalogDirectory", directory.absolutePath)
                    report.putBoolean("publicFixtureOnly", true)
                    report.putBoolean("osAuthenticationEstablished", false)
                    finish(Activity.RESULT_OK, report)
                    return
                }
            }
            closeRecovery()
            if (!polishFg13) awaitFlutter("You confirm")
            awaitFlutterActions(FlutterControlId.SETUP_CREATE)
            if (!polishFg13) check(flutterScreenNode(FlutterScreenId.WELCOME) == null)
            check(flutterNode("Vault setup cancelled.") == null)
        }
        mainNow { activity.recoveryNativeOverride = null; activity.recoveryResult = null }
        if (polishFg13) {
            java.io.File(directory, "metrics-$fileProfile.json").writeText(metrics.toString(2))
            report.putString("polishCatalogDirectory", directory.absolutePath)
            report.putBoolean("publicFixtureOnly", true)
            finish(Activity.RESULT_OK, report)
            return
        }
        if (polishFg14 || publicPhraseReshow) launchFlutterRestoration(activity)
        else if (creationFromFlutter) launchFlutterRestorationFromPreparation(activity)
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
        click(activity, R.id.vault_native_recovery_primary)
        repeat(23) { enterWord(activity, "abandon") }
        enterWord(activity, "art"); record("restore-all-entered")
        if (polishFg14) {
            closeRecovery()
            java.io.File(directory, "metrics-$fileProfile.json").writeText(metrics.toString(2))
            report.putString("polishCatalogDirectory", directory.absolutePath)
            report.putBoolean("publicFixtureOnly", true)
            finish(Activity.RESULT_OK, report)
            return
        }
        stage = "native catalog $profile restore submit"
        click(activity, R.id.vault_native_recovery_primary)
        record("restore-protecting")
        stage = "native catalog $profile restore authorization"
        try {
            if (activity.multiWalletStoreMode) {
                enterPublicTestWalletPasscode(activity)
            } else {
                allow(activity)
            }
        } catch (failure: Throwable) {
            runCatching {
                val original = activity.recoveryResult?.exceptionOrNull()
                report.putString("catalogRestoreFailure", JSONObject()
                    .put("schema", "vizor.native-catalog-public-restore-diagnostic.v1")
                    .put("passcodeOverlayShowing", activity.testAuth.overlay?.isShown == true)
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
            revealFlutter("Show secret passphrase")
            clickFlutter(FlutterControlId.PHRASE_ENTRY)
            awaitFlutterActions(FlutterControlId.PHRASE_APPROVE)
            activateFlutterAssistive(FlutterControlId.PHRASE_APPROVE)
            if (activity.multiWalletStoreMode) {
                await { descendants(activity.window.decorView).any { it is WalletPasscodeOverlay && it.isShown } }
                if (polishNativeFollowup && !publicPhraseReshow) record("phrase-unlock")
                enterPublicTestWalletPasscode(activity, setPasscode = false)
            } else {
                await { descendants(activity.window.decorView).any { it is AndroidPhraseOverlay } }
                if (polishNativeFollowup) record("phrase-unlock")
                allow(activity)
            }
            await { descendants(activity.window.decorView).filterIsInstance<NativeSecretWordCell>().count() == 24 }
            if (publicPhraseReshow) mainNow {
                val phrase = descendants(activity.window.decorView).filterIsInstance<AndroidPhraseOverlay>().single()
                assertPublicNativeWordGrid(descendants(phrase).filterIsInstance<NativeSecretWordCell>().toList())
            }
            record("recovery-words")
            if (publicPhraseReshow) {
                mainNow {
                    val phrase = descendants(activity.window.decorView).filterIsInstance<AndroidPhraseOverlay>().single()
                    descendants(phrase).filterIsInstance<android.widget.ScrollView>().single().fullScroll(View.FOCUS_DOWN)
                }
                waitForIdleSync()
                record("recovery-words-bottom")
            }
            click(activity, R.id.vault_native_phrase_done)
            awaitFlutterScreen(FlutterScreenId.SETTINGS)
            await { !activity.nativeVault.isBusy && descendants(activity.window.decorView).none { it is AndroidPhraseOverlay } }
            revealFlutter("Show secret passphrase")
            if (publicPhraseReshow) {
                check(descendants(activity.window.decorView).none { it is NativeSecretWordCell })
                java.io.File(directory, "metrics-$fileProfile.json").writeText(metrics.toString(2))
                report.putString("polishCatalogDirectory", directory.absolutePath)
                report.putBoolean("publicFixtureOnly", true)
                report.putBoolean("selectedWalletPIN", true)
                finish(Activity.RESULT_OK, report)
                return
            }
        }
        if (!polishChangedWords) {
            if (!catalogSettingsOpen) openFlutterSettings()
            catalogSettingsOpen = true
            revealFlutter("Open hidden vault")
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
                await { activity.testAuth.overlay?.isShown == true }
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

    /** The moved Flutter pages use the real restored selection, without editing or account disclosure. */
    private fun capturePublicPresentationCatalog(
        activity: E2EMainActivity, profile: String, ids: Set<String>, report: Bundle,
    ) {
        val capture = PublicPresentationCapture(this, activity, profile)
        fun shown(role: FlutterControlRole) = flutterNode(role)?.let { it.isVisibleToUser && it.isEnabled } == true
        report.putString("polishCatalogDirectory", capture.directory.absolutePath)
        report.putString("polishCatalogMetrics", capture.metricsFile.absolutePath)
        report.putBoolean("publicFixtureOnly", true)
        try {
            if ("wallet-name" in ids) {
                openFlutterSettings()
                awaitFlutterScreen(FlutterScreenId.SETTINGS)
                clickFlutter(FlutterControlId.SETTINGS_NAME)
                awaitFlutter("Name and picture")
                capture.record("wallet-name") {
                    flutterNode("Name and picture")?.isVisibleToUser == true &&
                        flutterNode(FlutterControlId.SETTINGS_NAME_INPUT)?.isVisibleToUser == true &&
                        flutterNode("Save")?.let { it.isVisibleToUser && it.isEnabled } == true &&
                        shown(FlutterControlId.ACTION_BACK) &&
                        flutterScreenNode(FlutterScreenId.ACCOUNT_QR)?.isVisibleToUser != true
                }
                clickFlutter(FlutterControlId.ACTION_BACK)
                awaitFlutterScreen(FlutterScreenId.SETTINGS)
                clickFlutter(FlutterControlId.ACTION_BACK)
                awaitSharedSpendHome()
            }
            if ("connect-introduction" in ids) {
                clickFlutter(FlutterControlId.HOME_CONNECT_WALLET)
                awaitAccountExportReady()
                capture.record("connect-introduction") {
                    flutterScreenNode(FlutterScreenId.ACCOUNT_EXPORT)?.isVisibleToUser == true &&
                        flutterNode("Connect Vizor Wallet")?.isVisibleToUser == true &&
                        shown(FlutterControlId.ACCOUNT_EXPORT_APPROVE) &&
                        shown(FlutterControlId.ACTION_BACK) &&
                        flutterScreenNode(FlutterScreenId.ACCOUNT_QR)?.isVisibleToUser != true
                }
                // Do not activate Show account QR or enter native authorization.
                clickFlutter(FlutterControlId.ACTION_BACK)
                awaitSharedSpendHome()
            }
        } finally { capture.finish() }
    }

    private fun runPolishCredentialCatalog(profile: String, report: Bundle): Nothing =
        error("The obsolete phone-credential catalog is unavailable: $profile/${report.size()}")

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

    private fun clickFlutterLabel(label: String) {
        stage = "Flutter public action: $label"
        repeat(40) {
            var node = flutterNode(label) ?: flutterSettingNode(label)
            while (node != null) {
                if (node.isVisibleToUser && node.isEnabled && node.isClickable &&
                    node.performAction(AccessibilityNodeInfo.ACTION_CLICK)) {
                    Thread.sleep(150)
                    return
                }
                node = node.parent
            }
            if (!scrollFlutterForward()) swipeFlutter(forward = true)
            Thread.sleep(150)
        }
        error("Flutter public action deadline exceeded: $label")
    }

    private fun awaitFlutterChecked(label: String) {
        await {
            var node = flutterNode(label)
            while (node != null) {
                if (node.isCheckable && node.isChecked) return@await true
                node = node.parent
            }
            false
        }
    }

    private fun awaitFlutterSemanticValue(label: String, expected: String) {
        await {
            flutterSettingNode(label)?.contentDescription?.toString()?.let { description ->
                description == "$label, $expected" ||
                    description == "$expected, $label"
            } == true
        }
    }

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
        val lines = accessibilityLines(node)
        val labels = if (id == FlutterControlId.ACCOUNT_EXPORT_APPROVE) {
            lines
        } else {
            lines.map { it.substringBefore(", ") }
        }
        val expected = when (id) {
            FlutterControlId.ACCOUNT_EXPORT_APPROVE -> Regex("^Show account QR$")
            FlutterControlId.PHRASE_APPROVE -> Regex("^Slide to view secret passphrase$")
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
        if (ids.any { it in setOf(FlutterControlId.ACTION_SCAN_REQUEST,
                FlutterControlId.HOME_CONNECT_WALLET, FlutterControlId.HOME_SHOW_MY_ADDRESS) } &&
            handleHomeConnectionWarningIfPresent()) {
            dismissHomeIntroduction()
        }
        stage = "Flutter action: ${ids.joinToString(" or ") { it.value }}"
        repeat(40) {
            val target = ids.firstNotNullOfOrNull { id ->
                flutterNode(id, action = true)?.let { id to it }
            }
            if (target != null && target.second.performAction(AccessibilityNodeInfo.ACTION_CLICK)) {
                if (target.first == FlutterControlId.ACTION_SCAN_REQUEST) completeHomeUnlockIfPresented()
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

    private fun completeHomeUnlockIfPresented() {
        stage = "Flutter Home unlock before request scanner"
        repeat(300) {
            val root = uiAutomation.rootInActiveWindow
            val owner = root?.packageName?.toString()
            if (owner == targetContext.packageName) {
                if (flutterScreenNode(FlutterScreenId.REQUEST_SCAN)?.isVisibleToUser == true) return
                val role = flutterNode(FlutterControlId.HOME_UNLOCK)
                if (role != null && role.isVisibleToUser && role.isEnabled && role.isClickable) {
                    check(accessibilityLines(role).map { it.substringBefore(", ") }
                        .count { it == "Unlock Vizor Vault" } == 1)
                    // This role owns its accessibility action. Its full-screen
                    // bounds also contain Back, which must not become the actor.
                    check(role.performAction(AccessibilityNodeInfo.ACTION_CLICK))
                    return
                }
            } else if (owner?.contains("permissioncontroller") == true) {
                // The direct scanner path can already have requested camera
                // permission. Preserve the caller's existing allow/deny actor.
                return
            }
            Thread.sleep(50)
        }
        error("Scan Request showed neither its Home unlock action nor the scanner")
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
                .put("schema", "vault.android-vault-removal-files.v1").put("syntheticOnly", true)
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
        first.startQuiz()
        check(first.quizIndex == 0)
        first.close()
        val stale = editor()
        check(NativeBridge.resetOwner())
        val replacement = editor()
        try { stale.close(); error("Expected unconfirmed stale cleanup") }
        catch (failure: VaultFailure) { check(failure.code == VaultFailureCode.STORAGE) }
        replacement.startQuiz()
        check(replacement.quizIndex == 0)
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
                check(descendants(activity.window.decorView).filterIsInstance<NativeSecretWordCell>().count() == 1)
                check(descendants(activity.window.decorView).filterIsInstance<TextView>().any { it.text.toString() == "All 24 words entered." })
            }
            click(activity, R.id.vault_native_recovery_primary)
            await { descendants(activity.window.decorView).filterIsInstance<Button>().any { it.text.toString() == "Start over" && it.isEnabled } }
            mainNow { check(activity.testAuth.overlay == null) }
            captureNativeFile(activity, checkNotNull(report), "restoreChecksumErrorPng")
            click(activity, R.id.vault_native_recovery_primary)
            mainNow {
                val overlay = descendants(activity.window.decorView).filterIsInstance<AndroidRecoveryOverlay>().single()
                assertRestoreProgress(overlay, "0 of 24 words entered · Word 1")
            }
            repeat(23) { enterWord(activity, "abandon") }
            enterWord(activity, "art")
            captureNativeFile(activity, checkNotNull(report), "restoreAllEnteredPng")
        } else enterWord(activity, "art")
        if (nativeAccessibilityPath) {
            await { descendants(activity.window.decorView).filterIsInstance<NativeSecretWordCell>().count() == 1 }
            capture(activity, checkNotNull(report), "confirmPng")
        }
        if (restoreEntryPath) {
            await { activity.window.decorView.rootWindowInsets?.isVisible(android.view.WindowInsets.Type.ime()) != true }
            mainNow {
                val action = descendants(activity.window.decorView).filterIsInstance<Button>()
                    .single { it.id == R.id.vault_native_recovery_primary }
                check(action.text.toString() == "Continue")
                val visible = android.graphics.Rect()
                activity.window.decorView.getWindowVisibleDisplayFrame(visible)
                val actionRect = android.graphics.Rect()
                check(action.getGlobalVisibleRect(actionRect))
                check(actionRect.height() == action.height && actionRect.bottom <= visible.bottom)
            }
        }
        click(activity, R.id.vault_native_recovery_primary)
    }

    private fun enterPublicTestWalletPasscode(
        activity: E2EMainActivity,
        setPasscode: Boolean = true,
        unlock: Boolean = false,
        selectSetupBiometrics: Boolean = false,
        captureSetupPage: ((Int, WalletPasscodeOverlay) -> Unit)? = null,
    ) {
        check(captureSetupPage == null || setPasscode)
        await {
            descendants(activity.window.decorView)
                .any { it.isShown && it is WalletPasscodeOverlay } || SetupLockUi(this).isVisible()
        }
        if (SetupLockUi(this).isVisible()) {
            selectWalletCredential(activity.window.decorView, "6-digit PIN", selectSetupBiometrics)
        }
        val titles = if (setPasscode) {
            listOf(R.string.native_wallet_set, R.string.native_wallet_confirm)
        } else {
            listOf(if (unlock) R.string.native_wallet_enter else R.string.native_wallet_reauthorize)
        }
        titles.forEach { title ->
            await {
                descendants(activity.window.decorView).filterIsInstance<WalletPasscodeOverlay>()
                    .singleOrNull { it.isShown }?.let { overlay ->
                        descendants(overlay).filterIsInstance<TextView>()
                            .any { it.text.toString() == activity.getString(title) } &&
                            descendants(overlay).filterIsInstance<Button>()
                                .count { it.text.toString().matches(Regex("[0-9]")) && it.isEnabled } == 10
                    } == true
            }
            captureSetupPage?.invoke(title, mainNowResult {
                descendants(activity.window.decorView).filterIsInstance<WalletPasscodeOverlay>().single { it.isShown }
            })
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

    private fun selectWalletCredential(window: View, title: String, biometrics: Boolean = false) {
        val lock = SetupLockUi(this)
        if (lock.isVisible()) {
            lock.select(password = title == "Password", biometrics = biometrics)
            return
        }
        mainNow {
            check(!biometrics)
            val pin = descendants(window).filterIsInstance<WalletPasscodeOverlay>().singleOrNull { it.isShown }
            val password = descendants(window).filterIsInstance<WalletPasswordOverlay>().singleOrNull { it.isShown }
            val current: View = when (title) {
                "Password" -> { if (password != null) return@mainNow; checkNotNull(pin) }
                "6-digit PIN" -> { if (pin != null) return@mainNow; checkNotNull(password) }
                else -> error("Unknown public credential fixture method")
            }
            check(descendants(current).filterIsInstance<Button>().single {
                it.isShown && it.text.toString() == (if (title == "Password") "Use a password" else "Use a 6-digit PIN")
            }.performClick())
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

    private fun assertRestoreProgress(overlay: AndroidRecoveryOverlay, detail: String) {
        val node = overlay.findViewById<View>(R.id.vault_native_setup_progress).createAccessibilityNodeInfo()
        check(node.contentDescription == "Step 3 of 3: Back up")
        check(node.stateDescription == detail)
        check(descendants(overlay).filterIsInstance<TextView>().none { it.text.toString() == detail })
    }

    private fun verifyAtomicRestoreWordInput(activity: E2EMainActivity, report: Bundle) {
        showRecoveryKeyboard(activity)
        captureNativeFile(activity, report, "restoreEmptyPng")
        mainNow {
            val overlay = descendants(activity.window.decorView).filterIsInstance<AndroidRecoveryOverlay>().single()
            val input = recoveryWordInput(overlay)
            input.setText("ABANDON!")
            check(input.text.all { it in 'a'..'z' || it == ' ' })
            assertRestoreProgress(overlay, "0 of 24 words entered · Word 1")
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
            assertRestoreProgress(overlay, "0 of 24 words entered · Word 1")
            input.setText("")
            val connection = checkNotNull(input.onCreateInputConnection(android.view.inputmethod.EditorInfo()))
            check(connection.commitText("abandon ", 1))
            check(input.text.isEmpty())
            assertRestoreProgress(overlay, "1 of 24 words entered · Word 2")
        }
        mainNow {
            val input = recoveryWordInput(activity.window.decorView)
            input.setText("ab")
            input.onEditorAction(android.view.inputmethod.EditorInfo.IME_ACTION_NEXT)
            check(input.text.toString() == "ab")
            input.setText("aban")
            check(input.text.toString() == "aban")
            val overlay = descendants(activity.window.decorView).filterIsInstance<AndroidRecoveryOverlay>().single()
            assertRestoreProgress(overlay, "1 of 24 words entered · Word 2")
        }
        mainNow {
            val input = recoveryWordInput(activity.window.decorView)
            input.onEditorAction(android.view.inputmethod.EditorInfo.IME_ACTION_NEXT)
            check(input.text.isEmpty())
            val overlay = descendants(activity.window.decorView).filterIsInstance<AndroidRecoveryOverlay>().single()
            assertRestoreProgress(overlay, "2 of 24 words entered · Word 3")
            val third = recoveryWordInput(activity.window.decorView)
            third.setText("aban ")
            check(third.text.isEmpty())
            assertRestoreProgress(overlay, "3 of 24 words entered · Word 4")
        }
    }

    private fun capture(activity: Activity, report: Bundle, key: String) {
        mainNow {
            val view = activity.window.decorView
            descendants(view).filter {
                it is AndroidRecoveryOverlay || it is AndroidPhraseOverlay ||
                    it is AndroidPassphraseOverlay || it is WalletPasscodeOverlay
            }.filter { modal ->
                // A retiring modal may remain mounted under its replacement.
                // Only the current owner isolates every older sibling.
                val parent = modal.parent as? ViewGroup
                parent != null && parent.indexOfChild(modal) == parent.childCount - 1
            }.forEach { modal ->
                val parent = modal.parent as ViewGroup
                repeat(parent.childCount) { index ->
                    val sibling = parent.getChildAt(index)
                    if (sibling !== modal) check(sibling.importantForAccessibility == View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS)
                }
                if (modal is WalletPasscodeOverlay) {
                    // PIN exposes its current prompt as the visible heading landmark.
                    val headings = descendants(modal).filterIsInstance<TextView>().filter {
                        it.isShown && it.isAccessibilityHeading && !it.text.isNullOrEmpty()
                    }.toList()
                    check(headings.size == 1)
                    check(headings.map { it.text.toString() }.distinct().size == headings.size)
                } else check(!modal.accessibilityPaneTitle.isNullOrEmpty())
                descendants(modal).filterIsInstance<Button>().forEach { button ->
                    val background = button.background
                    val ripple = when (background) {
                        is android.graphics.drawable.RippleDrawable -> background
                        is android.graphics.drawable.StateListDrawable ->
                            background.current as? android.graphics.drawable.RippleDrawable
                        else -> null
                    }
                    check(ripple != null)
                    check(background.isStateful && ripple.isStateful)
                }
                report.putBoolean("nativeModalSemanticsIsolated", true)
                report.putString("nativeModalSemanticsOwner", modal.javaClass.simpleName)
            }
            val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
            view.draw(android.graphics.Canvas(bitmap))
            val output = ByteArrayOutputStream()
            bitmap.compress(Bitmap.CompressFormat.PNG, 100, output)
            if (nativeAccessibilityPath) {
                val sampleX = (8 * activity.resources.displayMetrics.density).toInt().coerceIn(0, bitmap.width - 1)
                val sampleY = (bitmap.height / 2).coerceIn(0, bitmap.height - 1)
                val sampledRgb = bitmap.getPixel(sampleX, sampleY) and 0x00ffffff
                val expectedRgb = if (nativeAccessibilityTheme.endsWith("dark")) 0x1b1f1f else 0xf7f7f7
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
                            it.text.toString() == "All 24 words entered."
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
            check(inputs.map { it.contentDescription.toString() } == listOf("Extra word", "Confirm extra word"))
            checkPassphraseInputPrivacy(inputs)
            val open = overlay.findViewById<View>(R.id.vault_native_passphrase_open)
            check(!open.isEnabled)
            val publicProbe = "public masking probe 42"
            try {
                inputs.forEachIndexed { index, input ->
                    check(input.isSingleLine)
                    check(input.imeOptions and android.view.inputmethod.EditorInfo.IME_FLAG_NO_EXTRACT_UI != 0)
                    check(input.imeOptions and android.view.inputmethod.EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING != 0)
                    check(!input.isSaveEnabled)
                    check(input.importantForAutofill == View.IMPORTANT_FOR_AUTOFILL_NO)
                    check(input.importantForContentCapture == View.IMPORTANT_FOR_CONTENT_CAPTURE_NO)
                    check(input.filterTouchesWhenObscured)
                    check(!input.isTextSelectable)
                    input.setText(publicProbe)
                    check(open.isEnabled == (index == 1))
                    val fieldLabel = descendants(overlay).filterIsInstance<TextView>().single {
                        it !is EditText && it.labelFor == input.id
                    }
                    check(fieldLabel.isShown) { "A filled passphrase field must retain its visible label" }
                    check(android.text.TextUtils.equals(fieldLabel.text, input.contentDescription)) {
                        "The filled passphrase field label must still describe its input"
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
            check(!open.isEnabled)
        }
        report.putString("passphraseMaskingEvidence", JSONObject()
            .put("schema", "vault.android-passphrase-masking.v1")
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

    private fun recoveryOwnerActive(activity: E2EMainActivity): Boolean =
        MainActivity::class.java.getDeclaredField("setupFlow").apply { isAccessible = true }.get(activity) != null ||
            MainActivity::class.java.getDeclaredField("recoveryOverlay").apply { isAccessible = true }.get(activity) != null

    private fun click(activity: E2EMainActivity, id: Int) {
        val backup = SetupBackupUi(this)
        if (id == R.id.vault_native_recovery_close &&
            (backup.introductionVisible() || backup.exhaustedVisible() || backup.confirmedVisible())) { backup.exit(); return }
        if (id == R.id.vault_native_recovery_primary && backup.confirmedVisible()) { backup.save(); return }
        if (id == R.id.vault_native_recovery_primary && backup.exhaustedVisible()) { backup.showWordsAgain(); return }
        mainNow {
            val owner = currentNativeOverlay(activity)
            val matches = descendants(owner).filter { it.isShown && it.id == id }.toList()
            check(matches.size == 1) {
                "Expected one visible native control $id, found ${matches.size}"
            }
            val button = matches.single()
            check(button.isClickable)
            check(button.isEnabled)
            check(button.performClick())
        }
        waitForIdleSync()
    }

    private fun currentNativeOverlay(activity: E2EMainActivity): View =
        descendants(activity.window.decorView).filter {
            it.isShown && (it is AndroidRecoveryOverlay || it is WalletPasscodeOverlay ||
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

    private fun allow(activity: E2EMainActivity, setPasscode: Boolean = false) {
        var showingPasscode = false
        var failure: VaultFailureCode? = null
        await {
            showingPasscode = descendants(activity.window.decorView).any {
                it.isShown && it is WalletPasscodeOverlay
            } || SetupLockUi(this).isVisible()
            failure = (activity.recoveryResult?.exceptionOrNull() as? VaultFailure)?.code
            showingPasscode || failure != null
        }
        if (!showingPasscode) {
            stage = "$stage / ${failure?.name}"
            throw VaultFailure(failure ?: VaultFailureCode.NATIVE)
        }
        enterPublicTestWalletPasscode(activity, setPasscode = setPasscode)
    }

    private fun deny(activity: E2EMainActivity) {
        await { activity.testAuth.overlay?.isShown == true }
        mainNow { activity.testAuth.overlay!!.close() }
    }

    private fun await(predicate: () -> Boolean) {
        repeat(300) {
            var done = false
            mainNow { done = predicate() }
            if (done) return
            Thread.sleep(50)
        }
        val caller = Throwable().stackTrace.firstOrNull {
            it.className == RecoveryInstrumentation::class.java.name && it.methodName != "await"
        }
        error("Native component deadline exceeded at ${caller?.methodName ?: "unknown"}:${caller?.lineNumber ?: -1}")
    }

    private fun descendants(view: View): Sequence<View> = sequence {
        yield(view)
        if (view is ViewGroup) repeat(view.childCount) { yieldAll(descendants(view.getChildAt(it))) }
    }

    private fun hex(bytes: ByteArray) = bytes.joinToString("") { "%02x".format(it.toInt() and 255) }
    private fun decodeHex(value: String) = value.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
}
