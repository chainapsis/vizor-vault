package com.keplr.vizor.vault

import android.app.Activity
import android.app.Instrumentation
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Bundle
import android.os.Build
import android.security.keystore.KeyProperties
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyInfo
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.NumberPicker
import android.widget.TextView
import java.nio.ByteBuffer
import java.text.DateFormatSymbols
import java.util.Locale
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.nio.file.Files
import java.security.MessageDigest
import java.security.KeyStore
import java.util.concurrent.Executors
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/** Test APK only: actual Rust/JNI and Android ciphertext writer with public BIP39
 * fixtures. The deterministic native-flow case keeps its RAM root; actual-keystore-flow
 * uses AndroidKeyStore and an isolated test-only software-admission seam. */
class MultiWalletInstrumentation : Instrumentation() {
    private val rows = JSONArray()
    private var step = "start"
    private lateinit var location: java.io.File
    private var requestedCase = "native-flow"
    private var removalPhase: String? = null
    private var removalNamespace: String? = null
    private var retirementStage: String? = null
    private var retirementBackground = false
    private var custodyScenario: String? = null
    private var installPhase: String? = null
    private var setupKillStage: String? = null
    private var wrongPinScenario: String? = null
    private fun record(name: String, body: () -> Unit) {
        step = name
        body()
        rows.put(JSONObject().put("name", name).put("pass", true))
    }

    override fun onCreate(arguments: Bundle?) {
        super.onCreate(arguments)
        requestedCase = arguments?.getString("case") ?: "native-flow"
        check(requestedCase in setOf("native-flow", "coordinator-fresh-root", "keystore-policy", "actual-keystore-flow", "actual-keystore-last-removal", "actual-keystore-custody", "actual-keystore-storage-install", "actual-keystore-wrong-pin", "temporary-cleanup", "privacy-lock-epoch"))
        if (requestedCase == "actual-keystore-last-removal") {
            removalPhase = arguments?.getString("phase").also {
                check(it in setOf("create", "remove", "reopen", "restore", "open-restored",
                    "remove-restored", "create-again", "open-created", "setup-retirement", "duplicate-pin",
                    "setup-kill", "full-store"))
            }
            if (removalPhase == "setup-kill") {
                setupKillStage = arguments?.getString("stage").also {
                    check(it in setOf("journal", "key", "root", "journal-finished", "document", "after-pin"))
                }
            }
            if (removalPhase == "setup-retirement") {
                retirementStage = arguments?.getString("stage").also {
                    check(it in setOf("set", "confirm", "masked", "revealed", "quiz", "quiz-complete",
                        "restore-entry", "restore-all-entered"))
                }
                retirementBackground = when (arguments?.getString("retire")) {
                    "background" -> true
                    "cancel" -> false
                    else -> error("Unknown setup retirement event")
                }
            }
            removalNamespace = arguments?.getString("namespace").also {
                check(it != null && it.matches(Regex("h1-[a-z0-9-]{1,60}")))
            }
        }
        if (requestedCase == "actual-keystore-custody") {
            custodyScenario = arguments?.getString("scenario").also {
                check(it in setOf("attempts", "root", "wallets", "key"))
            }
            removalNamespace = arguments?.getString("namespace").also {
                check(it != null && it.matches(Regex("h1-[a-z0-9-]{1,60}")))
            }
        }
        if (requestedCase == "actual-keystore-storage-install") {
            installPhase = arguments?.getString("phase").also {
                check(it in setOf("fail", "retry"))
            }
            removalNamespace = arguments?.getString("namespace").also {
                check(it != null && it.matches(Regex("h1-[a-z0-9-]{1,60}")))
            }
        }
        if (requestedCase == "actual-keystore-wrong-pin") {
            wrongPinScenario = arguments?.getString("scenario").also {
                check(it in setOf("unlock", "delete", "change-pin"))
            }
            removalNamespace = arguments?.getString("namespace").also {
                check(it != null && it.matches(Regex("h1-[a-z0-9-]{1,60}")))
            }
        }
        start()
    }

    override fun onStart() {
        val result = Bundle()
        try {
            check(targetContext.packageName == "com.keplr.vizor.vault.e2e")
            location = java.io.File(
                targetContext.noBackupFilesDir,
                "multi-wallet-phase3-${System.nanoTime()}"
            ).apply { mkdirs() }
            when (requestedCase) {
                "privacy-lock-epoch" -> privacyLockEpoch()
                "temporary-cleanup" -> actualFilesystemTemporaryCleanup()
                "keystore-policy" -> realKeyStorePolicy()
                "actual-keystore-flow" -> actualKeystoreFlow()
                "actual-keystore-last-removal" -> actualKeystoreLastRemoval()
                "actual-keystore-custody" -> actualKeystoreCustody()
                "actual-keystore-storage-install" -> actualKeystoreStorageInstall()
                "actual-keystore-wrong-pin" -> actualKeystoreWrongPin()
                "coordinator-fresh-root" -> coordinatorFreshRoot()
                else -> nativeFlow()
            }
            val report =
                JSONObject().put("schema", "vault.native.multi-wallet.phase3.v1").put("rows", rows)
                    .put("case", requestedCase)
                    .put(
                        "notEstablished",
                        JSONArray(
                            listOf(
                                "OS credential authentication",
                                "hardware-backed root",
                                "power-loss durability",
                                "physical device"
                            )
                        )
                    )
            java.io.File(location, "report.json").writeText(report.toString(2))
            result.putString(
                "report",
                java.io.File(location, "report.json").absolutePath
            )
            result.putString("status", "PASS")
            finish(Activity.RESULT_OK, result)
        } catch (failure: Throwable) {
            result.putString("status", "FAIL")
            result.putString(
                "step",
                step
            )
            result.putString("failureClass", failure.javaClass.name)
            result.putString(
                "failureMessage",
                if (requestedCase in setOf("actual-keystore-last-removal", "actual-keystore-flow",
                        "actual-keystore-custody", "actual-keystore-storage-install",
                        "actual-keystore-wrong-pin")) {
                    "withheld for protected flow"
                } else failure.message ?: "none"
            )
            result.putString("failureCode", (failure as? VaultFailure)?.code?.name ?: "none")
            failure.stackTrace.firstOrNull { it.className.startsWith("com.keplr.vizor.vault") }?.let {
                result.putString("failureSite", "${it.methodName}:${it.lineNumber}")
            }
            finish(Activity.RESULT_CANCELED, result)
        }
    }

    private fun empty() = ByteArray(0)

    /** Actual Rust/JNI adapters, with OS-safe facts and a deterministic 0..100 ms
     * clock. This establishes epoch accounting, not OS authentication or pixels. */
    private fun privacyLockEpoch() {
        check(WalletNative.lock())
        val failures = mutableListOf<String>()
        for (background in listOf(false, true)) for (painted in listOf(false, true)) {
            step = "privacy-lock-epoch-background-$background-painted-$painted"
            var clock = 0L
            fun report(event: Int, facts: Int = 0, arg: Long = 0) = LifecycleResult.decode(
                NativeBridge.lifecycleEvent(event, clock, facts or AdmissionFact.DEVICE_SAFE, arg))
            val front = AdmissionFact.FOREGROUND or if (painted) AdmissionFact.UNCOVERED else 0
            val privacy = AppPrivacyCoverGate(RustPrivacyTransitionDriver, { false }, {}, {}, {})
            privacy.attach()
            privacy.observeInventory(PrivacyInventory.OCCUPIED)
            fun release(tuple: AppPrivacyTuple) = privacy.ready(tuple, { true }, { true }, { true }, { false })
            check(release(checkNotNull(privacy.current)).status == AppPrivacyReadyStatus.RELEASED)
            repeat(2) { attempt ->
                clock = 0
                val before = checkNotNull(privacy.current)
                val lock = if (background) report(LifecycleEvent.LOCK_NOW)
                    else report(LifecycleEvent.USER_LOCK, front, if (painted) 1 else 0)
                check(lock.flags and LifecycleFlag.DRAIN != 0)
                if (lock.effects and LifecycleEffect.COVER != 0) privacy.selectionTransition(selectionRetired = true)
                clock = 50
                val settledEffects = LifecycleEffect.REFRESH_COVER or LifecycleEffect.KEEP_FRAME
                val settledLock = generateSequence {
                    report(LifecycleEvent.DRAIN)
                    report(LifecycleEvent.WAKE, front, lock.ticket)
                }.take(4).first { it.effects and settledEffects != 0 }
                check(background || settledLock.reply == LifecycleReply.LOCKED)
                if (settledLock.effects and LifecycleEffect.KEEP_FRAME != 0)
                    privacy.observeOperationSettlement(PrivacyInventory.OCCUPIED, true)
                else privacy.observeInventory(PrivacyInventory.OCCUPIED)
                val settled = checkNotNull(privacy.current)
                if (settled.selectionEpoch != before.selectionEpoch + 1) {
                    failures += "$step attempt=$attempt: ${before.selectionEpoch}->${settled.selectionEpoch}"
                }
                clock = 100
                check(release(before).status == AppPrivacyReadyStatus.STALE)
                check(checkNotNull(privacy.current).selectionEpoch == settled.selectionEpoch)
                check(release(settled).status == AppPrivacyReadyStatus.RELEASED)
                rows.put(JSONObject().put("name", step).put("attempt", attempt).put("pass", true)
                    .put("beforeSelectionEpoch", before.selectionEpoch)
                    .put("afterSelectionEpoch", settled.selectionEpoch).put("completionMs", 50)
                    .put("lateReadyMs", clock).put("actualRustJni", true))
            }
            privacy.detach()
        }
        check(failures.isEmpty()) { failures.joinToString("; ") }
    }

    private fun realKeyStorePolicy() {
        val noAuthAlias = "com.keplr.vizor.vault.e2e.multi-wallet.no-auth.${System.nanoTime()}"
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        fun delete(alias: String) {
            KeyStore.getInstance("AndroidKeyStore").apply { load(null) }.deleteEntry(alias)
        }
        try {
            step = "real-keystore-no-auth-generate"
            KeyGenerator.getInstance("AES", "AndroidKeyStore").apply {
                init(
                    KeyGenParameterSpec.Builder(
                        noAuthAlias,
                        KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
                    ).setKeySize(256)
                        .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                        .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                        .setRandomizedEncryptionRequired(true)
                        .setUserAuthenticationRequired(false)
                        .build()
                )
            }.generateKey()
            step = "real-keystore-no-auth-load"
            keyStore.load(null)
            check(keyStore.containsAlias(noAuthAlias))
            val noAuth = keyStore.getKey(noAuthAlias, null) as? SecretKey
                ?: error("Generated AndroidKeyStore alias did not load as SecretKey")
            val noAuthObservation = observeRealKey(noAuth)
            val noAuthAccepted = AndroidVaultPolicy.accepts(
                AndroidVaultProfile.TEE,
                noAuthObservation,
            )
            check(!noAuthObservation.authenticationRequired)
            check(noAuthObservation.authenticationTypes == 0)
            if (noAuthObservation.securityLevel == KeyProperties.SECURITY_LEVEL_SOFTWARE) {
                check(!noAuthAccepted)
            }
            val publicRoot = ByteArray(64) { index -> (index + 1).toByte() }
            val publicAad = "vault.e2e.android-keystore.roundtrip".encodeToByteArray()
            val encrypt = Cipher.getInstance("AES/GCM/NoPadding").apply {
                init(Cipher.ENCRYPT_MODE, noAuth)
                updateAAD(publicAad)
            }
            val ciphertext = encrypt.doFinal(publicRoot)
            val decrypted = Cipher.getInstance("AES/GCM/NoPadding").run {
                init(
                    Cipher.DECRYPT_MODE,
                    noAuth,
                    javax.crypto.spec.GCMParameterSpec(128, encrypt.iv),
                )
                updateAAD(publicAad)
                doFinal(ciphertext)
            }
            check(decrypted.contentEquals(publicRoot))
            publicRoot.fill(0)
            publicAad.fill(0)
            ciphertext.fill(0)
            decrypted.fill(0)
            rows.put(
                JSONObject().put("name", "real-android-keystore-no-auth-roundtrip")
                    .put("pass", true)
                    .put("securityLevel", noAuthObservation.securityLevel)
                    .put("authenticationRequired", noAuthObservation.authenticationRequired)
                    .put("authenticationTypes", noAuthObservation.authenticationTypes)
                    .put("hardwareAuthentication", noAuthObservation.hardwareAuthentication)
                    .put("productionPolicyAccepted", noAuthAccepted)
                    .put("aesGcmRoundTrip", true)
                    .put(
                        "hardwareClaim",
                        if (noAuthAccepted) "tee-policy-accepted" else "software-key-policy-rejected",
                    )
            )

        } finally {
            runCatching { delete(noAuthAlias) }
        }
    }

    private fun observeRealKey(key: SecretKey): VaultKeyObservation {
        val info = SecretKeyFactory.getInstance("AES", "AndroidKeyStore")
            .getKeySpec(key, KeyInfo::class.java) as KeyInfo
        val exported = key.encoded
        val nonExportable = exported == null
        exported?.fill(0)
        return VaultKeyObservation(
            apiLevel = Build.VERSION.SDK_INT,
            securityLevel = info.securityLevel,
            keySize = info.keySize,
            purposes = info.purposes,
            blockModes = info.blockModes.toSet(),
            encryptionPaddings = info.encryptionPaddings.toSet(),
            generated = info.origin == KeyProperties.ORIGIN_GENERATED,
            nonExportable = nonExportable,
            authenticationRequired = info.isUserAuthenticationRequired,
            authenticationTypes = info.userAuthenticationType,
            authenticationValiditySeconds = info.userAuthenticationValidityDurationSeconds,
            hardwareAuthentication = info.isUserAuthenticationRequirementEnforcedBySecureHardware,
            onBodyReuse = info.isUserAuthenticationValidWhileOnBody,
        )
    }

    private fun actualFilesystemTemporaryCleanup() {
        record("actual-filesystem-abandoned-wallet-temporary-cleanup") {
            val directory = location.toPath().resolve("temporary-cleanup")
            Files.createDirectory(directory)
            android.system.Os.chmod(directory.toString(), 0x1c0)
            val committed = mapOf(
                "wallets.bin" to ByteArray(1652) { 0x51 },
                "attempts.bin" to ByteArray(128) { 0x52 },
                "root.bin" to ByteArray(103) { 0x53 },
                "root.prepare" to ByteArray(25) { 0x54 },
            )
            committed.forEach { (name, bytes) ->
                val path = directory.resolve(name)
                Files.write(path, bytes)
                android.system.Os.chmod(path.toString(), 0x180)
            }
            val abandoned = listOf(
                ".wallets.bin.1234567890abcdef.tmp",
                ".attempts.bin.abcdef0123456789.tmp",
                ".root.bin.0123456789abcdef.tmp",
                ".root.prepare.fedcba9876543210.tmp",
            )
            for (name in abandoned) {
                val path = directory.resolve(name)
                Files.write(path, ByteArray(64) { 0x5a })
                android.system.Os.chmod(path.toString(), 0x180)
            }
            AndroidWalletStorage.resetForTest()
            check(AndroidWalletStorage.ensureInstalled(directory))
            abandoned.forEach { name -> check(!Files.exists(directory.resolve(name))) { "abandoned temp remained: $name" } }
            committed.forEach { (name, bytes) ->
                check(Files.readAllBytes(directory.resolve(name)).contentEquals(bytes))
            }
        }
    }

    // Genuine generated words stay in the existing native-only relay. This
    // case never draws a bitmap or exports labels while words could be shown.
    private fun actualKeystoreLastRemoval() {
        val phase = checkNotNull(removalPhase)
        val namespace = checkNotNull(removalNamespace)
        val activity = startActivitySync(
            Intent(targetContext, E2EMainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra("vaultActualSystemStoreMode", true)
                .putExtra("vaultActualSystemSetupAdmission", true)
                .putExtra("vaultWalkthroughR3", true)
                .putExtra("vaultE2ERootNamespace", namespace),
        ) as E2EMainActivity
        val path = java.io.File(location, "last-removal-$phase.json")
        fun onMain(body: () -> Unit) = runOnMainSync(body)
        fun primary() {
            if (RecoveryInputUi(this, activity).isVisible()) {
                RecoveryInputUi(this, activity).continueRestore()
                return
            }
            if (WordDisplayUi(this).isVisible()) {
                WordDisplayUi(this).continueBackup()
                return
            }
            onMain {
                check(descendants(activity.window.decorView).filterIsInstance<Button>()
                    .single { it.isShown && it.id == R.id.vault_native_recovery_primary }
                    .performClick())
            }
            waitForIdleSync()
        }
        fun hasTitle(value: String) = descendants(activity.window.decorView).filterIsInstance<TextView>()
            .any { it.isShown && it.text.toString() == value }
        fun flutterNode(id: String): android.view.accessibility.AccessibilityNodeInfo? {
            fun find(node: android.view.accessibility.AccessibilityNodeInfo): android.view.accessibility.AccessibilityNodeInfo? {
                if (node.isVisibleToUser && node.viewIdResourceName == id) return node
                repeat(node.childCount) { index -> node.getChild(index)?.let { find(it)?.let { return it } } }
                return null
            }
            return uiAutomation.rootInActiveWindow?.let(::find)
        }
        fun clickFlutter(id: String, scrollToReveal: Boolean = false) {
            step = "h1-flutter-$id"
            fun action(): android.view.accessibility.AccessibilityNodeInfo? {
                val role = flutterNode(id) ?: return null
                fun actionable(node: android.view.accessibility.AccessibilityNodeInfo) =
                    node.packageName?.toString() == targetContext.packageName &&
                        node.isVisibleToUser && node.isEnabled && node.isClickable
                val children = mutableListOf<android.view.accessibility.AccessibilityNodeInfo>()
                fun visit(node: android.view.accessibility.AccessibilityNodeInfo) {
                    if (actionable(node)) children.add(node)
                    repeat(node.childCount) { node.getChild(it)?.let(::visit) }
                }
                repeat(role.childCount) { role.getChild(it)?.let(::visit) }
                check(children.size <= 1)
                children.singleOrNull()?.let { return it }
                if (actionable(role)) return role
                val parents = mutableListOf<android.view.accessibility.AccessibilityNodeInfo>()
                var parent = role.parent
                while (parent?.packageName?.toString() == targetContext.packageName) {
                    if (actionable(parent!!)) parents.add(parent!!)
                    parent = parent!!.parent
                }
                check(parents.size <= 1)
                return parents.singleOrNull()
            }
            if (scrollToReveal) {
                fun scrollForward(node: android.view.accessibility.AccessibilityNodeInfo): Boolean {
                    if (node.packageName?.toString() != targetContext.packageName || !node.isVisibleToUser) {
                        return false
                    }
                    if (node.isScrollable &&
                        node.performAction(android.view.accessibility.AccessibilityNodeInfo.ACTION_SCROLL_FORWARD)
                    ) return true
                    return (0 until node.childCount).any { index ->
                        node.getChild(index)?.let(::scrollForward) == true
                    }
                }
                // The new Prepare layout can start with manual confirmations below the dock.
                for (attempt in 0 until 10) {
                    if (action() != null) break
                    uiAutomation.rootInActiveWindow?.let(::scrollForward)
                    waitForIdleSync()
                    android.os.SystemClock.sleep(200)
                }
            }
            awaitCondition(step) { action() != null }
            check(action()!!.performAction(android.view.accessibility.AccessibilityNodeInfo.ACTION_CLICK))
            waitForIdleSync()
        }
        fun openedHome() {
            awaitCondition("h1-credential-dismissed") { !CredentialUi(this).isVisible() }
            awaitCondition("h1-unlock-delivered-to-home") {
                var settled = false
                onMain { settled = !activity.nativeVault.isBusy && activity.admissionRefusal(Admit.START) == null &&
                    !AndroidVaultStorageGate.process.hasForeignOwner(null) }
                settled && NativeBridge.viewingStatus() == 0 &&
                    (flutterNode("vault.home.dismiss_introduction") != null ||
                        flutterNode("vault.settings.entry") != null)
            }
            if (flutterNode("vault.home.dismiss_introduction") != null) {
                check(flutterNode("vault.settings.entry") == null)
                clickFlutter("vault.home.dismiss_introduction")
            }
            awaitCondition("h1-home-introduction-dismissed") {
                flutterNode("vault.home.dismiss_introduction") == null &&
                    flutterNode("vault.settings.entry") != null
            }
            var settled = false
            onMain { settled = !activity.nativeVault.isBusy && activity.admissionRefusal(Admit.START) == null &&
                !AndroidVaultStorageGate.process.hasForeignOwner(null) }
            check(settled && NativeBridge.viewingStatus() == 0)
        }
        fun openCompletedVault() {
            openedHome()
            check(flutterNode("vault.screen.account_export") == null)
        }
        fun continueSetupPreparation(create: Boolean, additionalVault: Boolean = false) {
            val entry = if (create) "vault.setup.create" else "vault.setup.restore"
            if (!additionalVault) {
                awaitCondition("h1-how-continue") {
                    flutterNode("vault.setup.how_continue") != null
                }
                clickFlutter("vault.setup.how_continue")
            }
            awaitCondition("h1-prepare-check-protection") {
                flutterNode("vault.setup.check_protection") != null
            }
            for (check in listOf("vault.setup.confirm_phone_passcode", "vault.setup.confirm_offline",
                "vault.setup.confirm_airplane", "vault.setup.confirm_wifi",
                "vault.setup.confirm_bluetooth", "vault.setup.confirm_location")) {
                if (flutterNode(check) != null) clickFlutter(check)
            }
            for (check in listOf("vault.setup.confirm_update", "vault.setup.confirm_paper")) {
                clickFlutter(check, scrollToReveal = true)
            }
            clickFlutter("vault.setup.check_protection")
            awaitCondition("h1-readiness-result-ready") { flutterNode(entry)?.isEnabled == true }
            clickFlutter(entry)
            awaitCondition("h1-public-setup-lock") { SetupLockUi(this).isVisible() }
        }
        fun ordinarySetup(create: Boolean) {
            awaitCondition("h1-empty-welcome-before-setup") {
                activity.lastInventoryState == VaultInventoryState.EMPTY && flutterNode("vault.setup.create") != null
            }
            val entry = if (create) "vault.setup.create" else "vault.setup.restore"
            clickFlutter(entry)
            continueSetupPreparation(create)
        }
        fun checkDuplicateBeforeWords() {
            // Settings owns the real Dart addition route and its single native transfer.
            clickFlutter("vault.settings.entry")
            clickFlutter("vault.settings.add_wallet", scrollToReveal = true)
            awaitCondition("addition-introduction") {
                flutterNode("vault.setup.how_continue") != null
            }
            clickFlutter("vault.setup.how_continue")
            clickFlutter("vault.setup.create")
            continueSetupPreparation(create = true, additionalVault = true)
            enterSetAndConfirmPasscode(activity)
            awaitCondition("setup-duplicate-before-words") {
                CredentialUi(this).hasLabel("Another vault uses this PIN. Choose a different PIN.")
            }
            onMain {
                check(descendants(activity.window.decorView).none {
                    it.id == R.id.vault_native_recovery_show_words ||
                        it.id == R.id.vault_native_recovery_word_input
                })
            }
            CredentialUi(this).back()
            awaitCondition("setup-duplicate-back-returns-to-setup-lock") {
                flutterNode("vault.screen.setup_lock") != null
            }
            clickFlutter("vault.action.back")
            // Cancellation revokes the claimed owner and leaves a public Welcome.
            awaitCondition("setup-duplicate-cancelled-returned-to-welcome") {
                recoveryOwner(activity) == null &&
                    flutterNode("vault.screen.welcome") != null
            }
        }
        fun fillPublicRestore() {
            val input = RecoveryInputUi(this, activity)
            input.awaitVisible()
            repeat(24) { input.enterWord(if (it == 23) "art" else "abandon") }
            awaitCondition("setup-public-restore-all-entered") { input.isComplete() }
        }
        fun testSetupRetirement(stage: String, background: Boolean) {
            val restoring = stage in setOf("restore-entry", "restore-all-entered")
            val mode = if (restoring) AndroidRecoverySession.Mode.RESTORE else AndroidRecoverySession.Mode.CREATE
            var result: Result<Unit>? = null
            val case = "setup-retire-$stage-${if (background) "background" else "cancel"}"
            step = "$case-show-pad"
            awaitCondition("$case-active-empty-owner") {
                activity.hasWindowFocus() && activity.lastInventoryState == VaultInventoryState.EMPTY &&
                    activity.admissionRefusal(Admit.START) == null
            }
            onMain { activity.presentRecovery(mode, AndroidVaultProfile.TEE) { result = it } }
            SetupLockUi(this).select()
            awaitCondition(step) {
                result?.exceptionOrNull()?.let { throw it }
                CredentialUi(this).hasLabel("Set a PIN")
            }
            when (stage) {
                "set", "confirm" -> {
                    if (stage == "confirm") {
                        submitPasscode()
                        step = "$case-confirm-pad"
                        awaitCondition(step) { CredentialUi(this).hasLabel("Confirm PIN") }
                    }
                    CredentialUi(this).enterPinPrefix(intArrayOf(1))
                    onMain {
                        check(descendants(activity.window.decorView).none {
                            it.id == R.id.vault_native_recovery_show_words
                        })
                    }
                }
                else -> {
                    step = "$case-submit-pin"
                    enterSetAndConfirmPasscode(activity)
                    step = "$case-recovery-owner"
                    if (restoring) {
                        awaitCondition(step) {
                            result?.exceptionOrNull()?.let { throw it }
                            RecoveryInputUi(this, activity).isVisible() && recoveryOwner(activity)?.restoreInputActive == true
                        }
                        if (stage != "restore-entry") {
                            step = "$case-restore-all-entered"
                            fillPublicRestore()
                        }
                    } else {
                        awaitCondition(step) {
                            result?.exceptionOrNull()?.let { throw it }
                            SetupBackupUi(this).introductionVisible()
                        }
                        if (stage != "masked") {
                            SetupBackupUi(this).revealWords()
                            if (stage in setOf("quiz", "quiz-complete")) {
                                WordDisplayUi(this).awaitVisible()
                                primary()
                                if (stage == "quiz-complete") {
                                    repeat(24) { index -> check(SetupBackupUi(this).answerGeneratedQuiz(activity) == index + 1) }
                                    awaitCondition(step) { SetupBackupUi(this).confirmedVisible() }
                                }
                            }
                        }
                    }
                }
            }
            step = "$case-retire-owner"
            if (background) {
                check(uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_HOME))
                step = "$case-background-leave"
                // A lost window focus is only onPause. Wait for actual onStop
                // before returning so the test reaches background retirement
                // instead of a transient Home/foreground race.
                awaitCondition(step) {
                    activity.lifecycle.currentState == androidx.lifecycle.Lifecycle.State.CREATED &&
                        !activity.hasWindowFocus() && !activity.nativeVault.isBusy
                }
                step = "$case-foreground-return"
                targetContext.startActivity(
                    Intent(targetContext, E2EMainActivity::class.java)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
                        .putExtra("vaultMultiWalletStoreMode", true)
                        .putExtra("vaultActualSystemStoreMode", true)
                        .putExtra("vaultActualSystemSetupAdmission", true)
                        .putExtra("vaultE2ERootNamespace", namespace),
                )
                awaitCondition(step) {
                    activity.lifecycle.currentState == androidx.lifecycle.Lifecycle.State.RESUMED &&
                        activity.hasWindowFocus()
                }
            } else {
                val backup = SetupBackupUi(this)
                if (stage == "masked" &&
                    (backup.introductionVisible() || backup.confirmedVisible() || backup.exhaustedVisible())) backup.exit()
                else onMain {
                    checkNotNull(recoveryOwner(activity)).close()
                }
            }
            step = "$case-drain-owner"
            awaitCondition(step) { result != null && activity.hasWindowFocus() && activity.admissionRefusal(Admit.START) == null }
            val expected = if (background) VaultFailureCode.RECOVERY_INTERRUPTED else VaultFailureCode.CANCELLED
            check((result!!.exceptionOrNull() as? VaultFailure)?.code == expected)
            check(activity.inspectNativeInventory().state == VaultInventoryState.EMPTY)
            onMain {
                check(!RecoveryInputUi(this, activity).isVisible())
                check(!ExtraWordUi(this, activity).isVisible())
                activity.clearGeneratedWords()
            }
        }
        fun testSetupKill(target: String) {
            val stage = setupKillStage
            step = "setup-kill-$target-enter"
            ordinarySetup(true)
            SetupLockUi(this).select()
            val ui = CredentialUi(this)
            awaitCondition("setup-kill-$target-set-pin") { ui.hasLabel("Set a PIN") }
            submitPasscode()
            awaitCondition("setup-kill-$target-confirm-pin") { ui.hasLabel("Confirm PIN") }
            if (stage == "after-pin") {
                submitPasscode()
                awaitCondition("setup-kill-$target-after-pin") { SetupBackupUi(this).introductionVisible() }
                android.util.Log.i("VaultE2E", "setup-kill-$target-halt-after-pin")
                Runtime.getRuntime().halt(72)
                error("Process halt returned")
            }
            val directory = activity.testRoot.resolve("multi-wallet")
            val watcher = Thread {
                val deadline = android.os.SystemClock.elapsedRealtime() + 60_000L
                while (android.os.SystemClock.elapsedRealtime() < deadline) {
                    val alias = if (stage == "key") runCatching { activity.actualSystemKeys.contains() }.getOrDefault(false) else false
                    val journal = Files.isRegularFile(directory.resolve("root.prepare"))
                    val root = Files.isRegularFile(directory.resolve("root.bin"))
                    val document = Files.isRegularFile(directory.resolve("wallets.bin"))
                    val finished = if (journal) runCatching {
                        Files.readAllBytes(directory.resolve("root.prepare"))[8] == 1.toByte()
                    }.getOrDefault(false) else false
                    val hit = when (stage) {
                        "journal" -> journal && !root && !document
                        "key" -> alias && !root && !document
                        "root" -> root && !document
                        "journal-finished" -> finished && !document
                        "document" -> document && !journal
                        else -> false
                    }
                    if (hit) {
                        android.util.Log.i("VaultE2E", "setup-kill-$target-halt-$stage alias=$alias journal=$journal finished=$finished root=$root document=$document")
                        Runtime.getRuntime().halt(71)
                    }
                    Thread.sleep(1)
                }
            }
            watcher.isDaemon = true
            watcher.start()
            submitPasscode()
            android.os.SystemClock.sleep(30_000)
            error("Setup kill watcher did not reach $stage")
        }
        val setup = phase in setOf("create", "restore", "create-again")
        val coldPIN = phase in setOf("remove", "open-restored", "remove-restored", "open-created", "duplicate-pin")
        try {
            if (phase == "setup-kill") {
                val target = checkNotNull(removalNamespace)
                testSetupKill(target)
            }
            if (phase == "full-store") {
                step = "full-store-create-base"
                ordinarySetup(true)
                enterSetAndConfirmPasscode(activity)
                awaitCondition("full-store-words") { SetupBackupUi(this).introductionVisible() }
                SetupBackupUi(this).revealWords()
                WordDisplayUi(this).awaitVisible()
                primary()
                for (question in 1..24) {
                    awaitCondition("full-store-question-$question") { SetupBackupUi(this).quizReady() }
                    check(SetupBackupUi(this).answerGeneratedQuiz(activity) == question)
                    waitForIdleSync()
                }
                awaitCondition("full-store-confirmed") { SetupBackupUi(this).confirmedVisible() }
                SetupBackupUi(this).save()
                openCompletedVault()
                val additions = listOf(123457, 123458, 123459, 123460)
                for ((index, pin) in additions.withIndex()) {
                    step = "full-store-add-$index-settings"
                    android.util.Log.i("VaultE2E", "full-store-add-$index-start")
                    clickFlutter("vault.settings.entry")
                    awaitCondition("full-store-add-$index-settings-visible") {
                        flutterNode("vault.screen.settings") != null
                    }
                    clickFlutter("vault.settings.add_wallet", scrollToReveal = true)
                    awaitCondition("full-store-add-$index-intro") {
                        flutterNode("vault.setup.how_continue") != null
                    }
                    clickFlutter("vault.setup.how_continue")
                    awaitCondition("full-store-add-$index-welcome") {
                        flutterNode("vault.setup.restore") != null
                    }
                    clickFlutter("vault.setup.restore")
                    awaitCondition("full-store-add-$index-prepare") {
                        flutterNode("vault.setup.check_protection") != null
                    }
                    for (check in listOf("vault.setup.confirm_phone_passcode", "vault.setup.confirm_offline",
                        "vault.setup.confirm_airplane", "vault.setup.confirm_wifi",
                        "vault.setup.confirm_bluetooth", "vault.setup.confirm_location")) {
                        if (flutterNode(check) != null) clickFlutter(check)
                    }
                    for (check in listOf("vault.setup.confirm_update", "vault.setup.confirm_paper")) {
                        clickFlutter(check, scrollToReveal = true)
                    }
                    clickFlutter("vault.setup.check_protection")
                    awaitCondition("full-store-add-$index-ready") {
                        flutterNode("vault.setup.restore")?.isEnabled == true
                    }
                    clickFlutter("vault.setup.restore")
                    awaitCondition("full-store-add-$index-lock") { SetupLockUi(this).isVisible() }
                    SetupLockUi(this).select()
                    val credentials = CredentialUi(this)
                    val digits = pin.toString().map { it.digitToInt() }.toIntArray()
                    awaitCondition("full-store-add-$index-set-pin") { credentials.hasLabel("Set a PIN") }
                    credentials.enterPin(digits)
                    awaitCondition("full-store-add-$index-confirm-pin") { credentials.hasLabel("Confirm PIN") }
                    credentials.enterPin(digits)
                    awaitCondition("full-store-add-$index-restore") {
                        RecoveryInputUi(this, activity).isVisible() &&
                            recoveryOwner(activity)?.restoreInputActive == true
                    }
                    fillPublicRestore()
                    primary()
                    openedHome()
                    android.util.Log.i("VaultE2E", "full-store-add-$index-complete")
                }
                step = "full-store-settings-full"
                clickFlutter("vault.settings.entry")
                awaitCondition("full-store-row-visible") { flutterNode("vault.settings.add_wallet") != null }
                fun accessibilityLabels(): List<String> {
                    val labels = mutableListOf<String>()
                    fun visit(node: android.view.accessibility.AccessibilityNodeInfo) {
                        node.text?.toString()?.let(labels::add)
                        node.contentDescription?.toString()?.let(labels::add)
                        repeat(node.childCount) { index -> node.getChild(index)?.let(::visit) }
                    }
                    uiAutomation.rootInActiveWindow?.let(::visit)
                    return labels
                }
                check(accessibilityLabels().any { it.contains("5 of 5") }) {
                    "Full store did not show 5 of 5 in Settings: ${accessibilityLabels().filter { it.contains("Add another") || it.contains("5") }}"
                }
                val row = checkNotNull(flutterNode("vault.settings.add_wallet"))
                step = "full-store-disabled-tap"
                row.performAction(android.view.accessibility.AccessibilityNodeInfo.ACTION_CLICK)
                waitForIdleSync()
                android.os.SystemClock.sleep(500)
                check(flutterNode("vault.setup.how_continue") == null &&
                    flutterNode("vault.settings.add_wallet") != null) {
                    "Full store accepted an addition tap"
                }
                val wire = activity.inspectNativeInventory().wire()
                path.writeText(JSONObject().put("phase", phase).put("namespace", namespace)
                    .put("pid", android.os.Process.myPid()).put("inventory", JSONObject(wire))
                    .put("walletCount", 5).put("settingsRow", "5 of 5").put("additionDisabled", true)
                    .put("realAndroidKeyStore", true).put("testOnlySoftwareAdmission", true).toString(2))
                rows.put(JSONObject().put("name", "actual-keystore-full-store")
                    .put("pass", true).put("phase", phase).put("walletCount", 5)
                    .put("settingsRow", "5 of 5").put("additionDisabled", true))
                return
            }
            if (phase == "setup-retirement") {
                val stage = checkNotNull(retirementStage)
                testSetupRetirement(stage, retirementBackground)
                path.writeText(JSONObject()
                    .put("phase", phase).put("namespace", namespace)
                    .put("pid", android.os.Process.myPid()).put("stage", stage)
                    .put("background", retirementBackground)
                    .put("emptyAfterRetirement", true).put("privateViewsAbsent", true)
                    .put("generatedWordsExported", false).toString(2))
                return
            }
            if (setup) {
                ordinarySetup(phase != "restore")
                enterSetAndConfirmPasscode(activity)
                if (phase == "restore") {
                    fillPublicRestore()
                    primary()
                } else {
                    step = "h1-created-words-masked"
                    awaitCondition(step) { SetupBackupUi(this).introductionVisible() }
                    onMain { check(descendants(activity.window.decorView).none { it.id == R.id.vault_native_recovery_word_input }) }
                    SetupBackupUi(this).revealWords()
                    waitForIdleSync()
                    step = "h1-created-words-revealed"
                    WordDisplayUi(this).awaitVisible()
                    check(WordDisplayUi(this).assertPositionsOnly() == 24)
                    primary()
                    for (question in 1..24) {
                        awaitCondition("h1-Flutter-backup-question-$question") { SetupBackupUi(this).quizReady() }
                        check(SetupBackupUi(this).answerGeneratedQuiz(activity) == question)
                        waitForIdleSync()
                    }
                    awaitCondition("h1-backup-confirmed") { SetupBackupUi(this).confirmedVisible() }
                    SetupBackupUi(this).save()
                }
                openCompletedVault()
                activity.clearGeneratedWords()
            } else if (coldPIN) {
                step = "h1-cold-unlock"
                awaitCondition(step) { CredentialUi(this).isVisible() }
                submitPasscode()
                openedHome()
                if (phase == "duplicate-pin") {
                    checkDuplicateBeforeWords()
                }
                if (phase in setOf("remove", "remove-restored")) {
                    var removal: Result<Unit>? = null
                    step = "h1-removal-request"
                    onMain { activity.presentActualSystemRemoval { removal = it } }
                    awaitCondition("h1-real-removal-pin") { CredentialUi(this).isVisible() }
                    step = "h1-real-removal-submit"
                    submitPasscode()
                    awaitCondition("h1-removal-complete") { removal != null && !activity.nativeVault.isBusy }
                    removal!!.getOrThrow()
                    check(NativeBridge.viewingStatus() != 0)
                }
            }
            val inventory = activity.inspectNativeInventory()
            val wire = inventory.wire()
            val observation = activity.actualSystemKeyObservation()
            check(observation.securityLevel == KeyProperties.SECURITY_LEVEL_SOFTWARE)
            check(!AndroidVaultPolicy.accepts(AndroidVaultProfile.TEE, observation))
            check(activity.actualSystemKeys.load(AndroidVaultStorageForm.bound(AndroidVaultProfile.TEE, VaultNetwork.MAINNET)).key.encoded == null)
            val root = WalletNative.call(36).use { reply ->
                check(reply.outcome == 0 && reply.extra.size == 103)
                reply.extra.copyOf()
            }
            val retained = activity.testRoot.resolve("h1-retained-root-record.bin")
            val rootProfile: String
            try {
                WalletRootEnvelope.parse(root).use { envelope -> rootProfile = envelope.profile.wireId }
                if (phase == "create") java.nio.file.Files.write(retained, root)
                val expected = java.nio.file.Files.readAllBytes(retained)
                try { check(root.contentEquals(expected)) } finally { expected.fill(0) }
                check(rootProfile == "android-tee")
                check(inventory.profile == null || inventory.profile!!.wireId == rootProfile)
            } finally { root.fill(0) }
            path.writeText(JSONObject().put("phase", phase).put("pid", android.os.Process.myPid())
                .put("namespace", namespace).put("inventory", JSONObject(wire))
                .put("viewingStatus", NativeBridge.viewingStatus()).put("realAndroidKeyStore", true)
                .put("securityLevel", observation.securityLevel).put("productHardwarePolicyAccepted", false)
                .put("testOnlySoftwareAdmission", true).put("retainedRootProfile", rootProfile)
                .put("rootRecordUnchanged", true).put("walletProfile", inventory.profile?.wireId ?: JSONObject.NULL)
                .put("ordinarySetup", setup).put("homeOpened", phase != "reopen")
                .put("coldPINAccepted", coldPIN).toString(2))
            if (phase == "reopen") {
                step = "h1-new-process-welcome"
                awaitCondition(step) { flutterNode("vault.setup.create") != null }
                check(wire == mapOf("version" to 1, "state" to "empty", "recoveryEligible" to false))
            }
            rows.put(JSONObject().put("name", "actual-keystore-last-removal-$phase")
                .put("pass", true).put("phase", phase).put("pid", android.os.Process.myPid())
                .put("inventory", JSONObject(wire)).put("diagnostic", path.absolutePath))
        } finally {
            activity.clearGeneratedWords()
            // Only the opaque encrypted root record stays in the test sandbox;
            // no generated word, dictionary index or plaintext root is exported.
        }
    }

    private fun actualKeystoreCustody() {
        val scenario = checkNotNull(custodyScenario)
        val namespace = checkNotNull(removalNamespace)
        val base = targetContext.noBackupFilesDir.toPath().resolve("e2e-recovery").resolve(namespace)
        val directory = base.resolve("multi-wallet")
        val backup = base.resolve("custody-backup")
        val files = listOf("attempts.bin", "root.bin", "wallets.bin")
        val keys = SystemVaultKeys("com.keplr.vizor.vault.e2e.$namespace")
        step = "custody-$scenario-prepare"
        Files.createDirectories(directory)
        Files.createDirectories(backup)
        if (files.any { !Files.isRegularFile(backup.resolve(it)) }) {
            for (name in files) {
                check(Files.isRegularFile(directory.resolve(name))) { "occupied store missing $name before backup" }
                Files.copy(directory.resolve(name), backup.resolve(name),
                    java.nio.file.StandardCopyOption.REPLACE_EXISTING)
            }
        }
        // Restore the complete occupied store before removing exactly one item.
        for (name in files) {
            Files.copy(backup.resolve(name), directory.resolve(name),
                java.nio.file.StandardCopyOption.REPLACE_EXISTING)
        }
        Files.deleteIfExists(directory.resolve("root.prepare"))
        val keyBefore = keys.contains()
        check(keyBefore) { "Keystore key missing before $scenario probe" }
        when (scenario) {
            "attempts" -> Files.delete(directory.resolve("attempts.bin"))
            "root" -> Files.delete(directory.resolve("root.bin"))
            "wallets" -> Files.delete(directory.resolve("wallets.bin"))
            "key" -> {
                keys.deleteFixed()
                keys.requireAbsent()
            }
        }
        val remaining = files.filter { Files.isRegularFile(directory.resolve(it)) }.associateWith {
            sha256(Files.readAllBytes(directory.resolve(it)))
        }
        val activity = startActivitySync(
            Intent(targetContext, E2EMainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra("vaultMultiWalletStoreMode", true)
                .putExtra("vaultActualSystemStoreMode", true)
                .putExtra("vaultActualSystemSetupAdmission", true)
                .putExtra("vaultWalkthroughR3", true)
                .putExtra("vaultE2ERootNamespace", namespace),
        ) as E2EMainActivity
        fun flutterNode(id: String): android.view.accessibility.AccessibilityNodeInfo? {
            fun find(node: android.view.accessibility.AccessibilityNodeInfo): android.view.accessibility.AccessibilityNodeInfo? {
                if (node.isVisibleToUser && node.viewIdResourceName == id) return node
                repeat(node.childCount) { index -> node.getChild(index)?.let { find(it)?.let { return it } } }
                return null
            }
            return uiAutomation.rootInActiveWindow?.let(::find)
        }
        val expected = when (scenario) {
            "attempts" -> VaultInventoryState.LOCKED
            else -> VaultInventoryState.MISSING
        }
        try {
            step = "custody-$scenario-observed"
            awaitCondition("custody-$scenario-inventory-${expected.name}") {
                activity.lastInventoryState == expected
            }
            val observed = checkNotNull(activity.lastInventoryState)
            check(observed == expected) { "Custody $scenario inventory $observed != $expected" }
            if (scenario == "attempts") {
                step = "custody-$scenario-unlock-prompt"
                awaitCondition("custody-$scenario-unlock-prompt") { CredentialUi(this).isVisible() }
                check(flutterNode("vault.setup.create") == null)
            } else {
                step = "custody-$scenario-setup-hidden"
                android.os.SystemClock.sleep(1_000)
                check(flutterNode("vault.setup.create") == null) { "Setup offered for custody $scenario" }
                check(flutterNode("vault.setup.restore") == null)
            }
            for ((name, digest) in remaining) {
                check(sha256(Files.readAllBytes(directory.resolve(name))) == digest) {
                    "Remaining file $name changed during $scenario probe"
                }
            }
            val keyAfter = keys.contains()
            if (scenario == "key") check(!keyAfter) else check(keyAfter)
            val removedAbsent = when (scenario) {
                "attempts" -> !Files.exists(directory.resolve("attempts.bin"))
                "root" -> !Files.exists(directory.resolve("root.bin"))
                "wallets" -> !Files.exists(directory.resolve("wallets.bin"))
                "key" -> true
                else -> false
            }
            check(removedAbsent) { "App restored or recreated the removed $scenario custody item" }
            val metadata = JSONObject().put("scenario", scenario).put("namespace", namespace)
                .put("pid", android.os.Process.myPid()).put("inventory", observed.name)
                .put("keyPresentBefore", keyBefore).put("keyPresentAfter", keyAfter)
                .put("remainingFilesUnchanged", true).put("removedItemStillAbsent", true)
                .put("realAndroidKeyStore", true).put("setupShown", false)
                .put("unlockPromptShown", scenario == "attempts")
            java.io.File(location, "custody-$scenario.json").writeText(metadata.toString(2))
            rows.put(JSONObject().put("name", "actual-keystore-custody-$scenario")
                .put("pass", true).put("scenario", scenario).put("inventory", observed.name))
        } finally {
            runOnMainSync { activity.finish() }
            waitForIdleSync()
            awaitCondition("custody-$scenario-activity-destroyed") { activity.isDestroyed }
            // Restore files for the next one-at-a-time scenario; the key probe is last.
            for (name in files) {
                if (Files.isRegularFile(backup.resolve(name))) {
                    Files.copy(backup.resolve(name), directory.resolve(name),
                        java.nio.file.StandardCopyOption.REPLACE_EXISTING)
                }
            }
            activity.clearGeneratedWords()
        }
    }

    private fun actualKeystoreStorageInstall() {
        val phase = checkNotNull(installPhase)
        val namespace = checkNotNull(removalNamespace)
        if (phase == "fail") {
            record("actual-keystore-storage-install-fails-once") {
                step = "storage-install-invalid-path"
                AndroidWalletStorage.resetForTest()
                val blocker = location.toPath().resolve("not-a-directory")
                Files.write(blocker, byteArrayOf(1))
                val invalid = blocker.resolve("vault-area")
                val failed = AndroidWalletStorage.ensureInstalled(invalid)
                check(!failed) { "Storage install unexpectedly accepted an invalid path" }
                rows.put(JSONObject().put("name", "storage-install-failure-observed")
                    .put("pass", true).put("pid", android.os.Process.myPid())
                    .put("installResult", false))
            }
            return
        }
        record("actual-keystore-storage-install-retry-after-restart") {
            step = "storage-install-retry-activity"
            val directory = targetContext.noBackupFilesDir.toPath().resolve("e2e-recovery")
                .resolve(namespace).resolve("multi-wallet")
            val activity = startActivitySync(
                Intent(targetContext, E2EMainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra("vaultMultiWalletStoreMode", true)
                    .putExtra("vaultActualSystemStoreMode", true)
                    .putExtra("vaultActualSystemSetupAdmission", true)
                    .putExtra("vaultE2ERootNamespace", namespace),
            ) as E2EMainActivity
            try {
                awaitCondition("storage-install-retry-inventory") {
                    activity.lastInventoryState == VaultInventoryState.EMPTY
                }
                check(AndroidWalletStorage.ensureInstalled(directory))
                val metadata = JSONObject().put("phase", phase)
                    .put("pid", android.os.Process.myPid()).put("inventory", "empty")
                    .put("installRetrySucceeded", true).put("realAndroidKeyStore", true)
                java.io.File(location, "storage-install-$phase.json").writeText(metadata.toString(2))
                rows.put(JSONObject().put("name", "storage-install-retry-after-restart")
                    .put("pass", true).put("inventory", "empty"))
            } finally {
                runOnMainSync { activity.finish() }
                waitForIdleSync()
                awaitCondition("storage-install-retry-activity-destroyed") { activity.isDestroyed }
                activity.clearGeneratedWords()
            }
        }
    }

    private fun actualKeystoreWrongPin() {
        val scenario = checkNotNull(wrongPinScenario)
        val namespace = checkNotNull(removalNamespace)
        val directory = targetContext.noBackupFilesDir.toPath().resolve("e2e-recovery")
            .resolve(namespace).resolve("multi-wallet")
        val files = listOf("attempts.bin", "root.bin", "wallets.bin")
        fun digest(name: String): String {
            val path = directory.resolve(name)
            return if (Files.isRegularFile(path)) sha256(Files.readAllBytes(path)) else "absent"
        }
        fun tuple(): JSONObject = JSONObject()
            .put("attempts.bin", digest("attempts.bin"))
            .put("root.bin", digest("root.bin"))
            .put("wallets.bin", digest("wallets.bin"))
        val before = tuple()
        val keys = SystemVaultKeys("com.keplr.vizor.vault.e2e.$namespace")
        check(files.all { Files.isRegularFile(directory.resolve(it)) }) { "Occupied store incomplete" }
        check(keys.contains()) { "Keystore key missing before wrong-pin probe" }
        AndroidWalletStorage.resetForTest()
        check(AndroidWalletStorage.ensureInstalled(directory))
        check(WalletNative.lock())
        val gate = AndroidVaultStorageGate()
        val owner = gate.reserveOwner()
        val store = AndroidMultiWalletStore(
            targetContext, owner, keys,
            ensureStorage = { true },
            selectionAdmission = SessionSelection(),
        )
        fun perform(kind: Int, pin: ByteArray): Pair<Int, Long> {
            val prepared = store.prepareWalletAction(kind, pin, ByteArray(0))
            val lifetime = AndroidVaultLifetime().also { it.resume() }
            val ticket = lifetime.reserve()
            try {
                val packet = try {
                    prepared.finish(prepared.cipher, lifetime, ticket)
                } catch (failure: VaultFailure) {
                    return when (failure.code) {
                        VaultFailureCode.PASSCODE_MISMATCH -> 1 to failure.waitMs
                        VaultFailureCode.PASSCODE_DELAYED -> 4 to failure.waitMs
                        else -> throw failure
                    }
                }
                try {
                    check(packet.size == 44)
                    val source = ByteBuffer.wrap(packet)
                    val outcome = source.int
                    val waitMs = source.long
                    val token = ByteArray(32).also(source::get)
                    token.fill(0)
                    return outcome to waitMs
                } finally {
                    packet.fill(0)
                }
            } finally {
                lifetime.cancel(ticket)
                prepared.close()
            }
        }
        var outcome = -1
        var waitMs = 0L
        try {
            val kind = when (scenario) {
                "unlock" -> 1
                "change-pin" -> 3
                "delete" -> 5
                else -> error("Unknown wrong-pin scenario")
            }
            if (kind == 3 || kind == 5) {
                val correct = byteArrayOf(48, 49, 50, 51, 52, 53)
                val unlocked = try { perform(1, correct) } finally { correct.fill(0) }
                check(unlocked.first == 0) { "Could not establish selected wallet for $scenario: ${unlocked.first}" }
            }
            val wrong = byteArrayOf(49, 49, 49, 49, 49, 49)
            val result = try { perform(kind, wrong) } finally { wrong.fill(0) }
            outcome = result.first
            waitMs = result.second
        } finally {
            owner.close()
        }
        check(outcome == 1 || outcome == 4) { "Wrong PIN unexpectedly returned outcome $outcome" }
        val after = tuple()
        check(after.getString("root.bin") == before.getString("root.bin")) { "Wrong PIN changed root.bin" }
        check(after.getString("wallets.bin") == before.getString("wallets.bin")) { "Wrong PIN changed wallets.bin" }
        check(keys.contains()) { "Wrong PIN removed the Keystore key" }
        val metadata = JSONObject()
            .put("scenario", scenario).put("namespace", namespace)
            .put("pid", android.os.Process.myPid())
            .put("outcome", outcome).put("waitMs", waitMs)
            .put("attemptsBeforeSha256", before.getString("attempts.bin"))
            .put("attemptsAfterSha256", after.getString("attempts.bin"))
            .put("rootUnchanged", true).put("documentUnchanged", true)
            .put("keyPresent", true).put("realAndroidKeyStore", true)
        java.io.File(location, "wrong-pin-$scenario.json").writeText(metadata.toString(2))
        rows.put(JSONObject().put("name", "actual-keystore-wrong-pin-$scenario")
            .put("pass", true).put("outcome", outcome).put("waitMs", waitMs)
            .put("documentUnchanged", true))
        WalletNative.lock()
    }

    private fun actualKeystoreFlow() {
        record("actual-android-keystore-create-lock-unlock-sign") {
            check(WalletNative.lock())
            check(NativeBridge.signerNetwork() == 1) { "A cold process must start Mainnet" }
            val namespace = "actual-system-${System.nanoTime()}"
            val activity = startActivitySync(
                Intent(targetContext, E2EMainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra("vaultActualSystemStoreMode", true)
                    .putExtra("vaultActualSystemSetupAdmission", true)
                    .putExtra("vaultE2ERootNamespace", namespace),
            ) as E2EMainActivity
            val fixtureRoot = activity.testRoot
            try {
                // Activity creation precedes Flutter's first storage observation.
                // Wait for that public read to release its gate before setup.
                step = "actual-keystore-initial-inventory"
                awaitCondition("actual-keystore-initial-inventory") {
                    activity.lastInventoryState == VaultInventoryState.EMPTY
                }
                waitForIdleSync()
                step = "actual-keystore-public-restore-entry"
                var launchState = JSONObject()
                runOnMainSync {
                    val foreground = MainActivity::class.java.getDeclaredField("isForeground")
                        .apply { isAccessible = true }.getBoolean(activity)
                    launchState = JSONObject().put("nativeForeground", foreground)
                        .put("windowFocus", activity.hasWindowFocus())
                        .put("admission", activity.admissionRefusal(Admit.START)?.name)
                        .put("custodyFault", activity.recoveryCustodyFault())
                    activity.beginRestore()
                }
                val launchFailure = activity.recoveryResult?.exceptionOrNull()
                launchState.put("rejectionCode", (launchFailure as? VaultFailure)?.code?.name ?: "none")
                java.io.File(location, "actual-keystore-launch-state.json").writeText(launchState.toString(2))
                check(launchFailure == null) { "Restore launch rejected: $launchState" }
                enterSetAndConfirmPasscode(activity)
                val input = RecoveryInputUi(this, activity)
                input.awaitVisible()
                repeat(24) { position ->
                    step = "actual-keystore-public-restore-word-$position"
                    input.enterWord(if (position == 23) "art" else "abandon")
                }
                input.continueRestore()
                awaitCondition("actual-keystore-create-completion") {
                    activity.recoveryResult != null && !activity.nativeVault.isBusy &&
                        recoveryOwner(activity) == null
                }
                checkNotNull(activity.recoveryResult).getOrThrow()

                step = "actual-keystore-keyinfo-and-root-files"
                val observation = activity.actualSystemKeyObservation()
                check(observation.securityLevel == KeyProperties.SECURITY_LEVEL_SOFTWARE)
                check(!AndroidVaultPolicy.accepts(AndroidVaultProfile.TEE, observation))
                check(!observation.authenticationRequired && observation.authenticationTypes == 0)
                val directory = fixtureRoot.resolve("multi-wallet")
                val rootPath = directory.resolve("root.bin")
                val walletsPath = directory.resolve("wallets.bin")
                val attemptsPath = directory.resolve("attempts.bin")
                check(Files.isRegularFile(rootPath) && Files.isRegularFile(walletsPath) &&
                    Files.isRegularFile(attemptsPath))
                val rootRecord = Files.readAllBytes(rootPath)
                val rootEnvelope = try { WalletRootEnvelope.parse(rootRecord) }
                finally { rootRecord.fill(0) }
                val root = rootEnvelope.use { envelope ->
                    val wrapping = activity.actualSystemKeys.load(
                        AndroidVaultStorageForm.bound(AndroidVaultProfile.TEE, VaultNetwork.MAINNET),
                    )
                    check(wrapping.key.encoded == null)
                    Cipher.getInstance("AES/GCM/NoPadding").run {
                        init(Cipher.DECRYPT_MODE, wrapping.key, GCMParameterSpec(128, envelope.iv))
                        updateAAD(WalletRootEnvelope.aad(envelope.profile))
                        doFinal(envelope.ciphertext)
                    }
                }
                try {
                    check(root.size == 64)
                    WalletNative.call(8, *WalletPackets.validateRoot(root, WalletNative.clock(targetContext))).use { check(it.outcome == 0) }
                } finally { root.fill(0) }

                step = "actual-keystore-lock-and-native-wallet-flow-unlock"
                check(WalletNative.lock())
                check(NativeBridge.viewingInvalidate() == 0)
                var unlock: Result<Unit>? = null
                runOnMainSync { activity.presentActualSystemUnlock { unlock = it } }
                awaitCondition("actual-keystore-unlock-keypad") { CredentialUi(this).isVisible() }
                submitPasscode()
                awaitCondition("actual-keystore-native-wallet-flow-opened") {
                    unlock != null
                }
                step = "actual-keystore-unlock-result"
                check(unlock!!.getOrThrow() == Unit)
                val viewingStatus = NativeBridge.viewingStatus()
                check(viewingStatus == 0) { "viewing status after unlock=$viewingStatus" }

                step = "actual-keystore-product-network-entry"
                var activated: Boolean? = null
                runOnMainSync { activity.activateFixtureNetwork(2) { activated = it } }
                CredentialUi(this).awaitPrompt("Enter your PIN")
                submitPasscode()
                awaitCondition("actual-keystore-testnet-entry") { activated != null }
                check(activated == true && NativeBridge.signerNetwork() == 2)
                val signing = actualKeystoreFlutterSigning(activity)

                rows.put(
                    JSONObject().put("name", "actual-android-keystore-store-and-signing-receipt")
                        .put("pass", true)
                        .put("securityLevel", observation.securityLevel)
                        .put("keyInfoObserved", true)
                        .put("nonExportable", observation.nonExportable)
                        .put("aesGcmRootDecrypt", true)
                        .put("rootFileBytes", Files.size(rootPath))
                        .put("walletFileBytes", Files.size(walletsPath))
                        .put("attemptFileBytes", Files.size(attemptsPath))
                        .put("productHardwarePolicyAccepted", false)
                        .put("testOnlySoftwareAdmission", true)
                        .put("coldNetwork", "mainnet")
                        .put("signingNetwork", "testnet")
                        .put("requestInput", "public QR frames through Dart Scan Request")
                        .put("signing", signing)
                        .put("nativeRoundFinishObserved", true)
                        .put("responseEncoding", "visible protected response QR semantics; no pixel capture")
                        .put("frontend", JSONArray(listOf(
                            "native recovery word entry",
                            "Flutter set and confirm credential operation",
                            "Flutter wallet-entry credential operation",
                            "Flutter Scan Request and verified review",
                            "Flutter signing credential operation",
                            "Flutter protected response and Done cleanup",
                        )))
                        .put("frontendNotCovered", JSONArray(listOf(
                            "Flutter Settings tap sequence",
                            "camera sensor and QR pixel decoding",
                        ))),
                )
            } finally {
                runCatching {
                    runOnMainSync {
                        activity.componentOwner?.close()
                        activity.componentOwner = null
                        activity.finish()
                    }
                    waitForIdleSync()
                    awaitCondition("actual-keystore-activity-destroyed") { activity.isDestroyed }
                }
                runCatching { activity.removeActualSystemKey() }
                runCatching { fixtureRoot.toFile().deleteRecursively() }
                WalletNative.lock()
            }
        }
    }

    /** Public request feed only; operation issuance, approval and credentials stay on the real Dart route. */
    private fun actualKeystoreFlutterSigning(activity: E2EMainActivity): JSONObject {
        val ui = CredentialUi(this)
        fun node(id: String): android.view.accessibility.AccessibilityNodeInfo? {
            val root = uiAutomation.rootInActiveWindow ?: return null
            if (root.packageName?.toString() != targetContext.packageName) return null
            fun find(value: android.view.accessibility.AccessibilityNodeInfo): android.view.accessibility.AccessibilityNodeInfo? {
                if (value.isVisibleToUser && value.viewIdResourceName == id) return value
                repeat(value.childCount) { value.getChild(it)?.let { child -> find(child)?.let { return it } } }
                return null
            }
            return find(root)
        }
        fun click(id: String) {
            step = "actual-keystore-flutter-$id"
            val deadline = android.os.SystemClock.elapsedRealtime() + 15_000
            while (android.os.SystemClock.elapsedRealtime() < deadline) {
                val role = node(id)
                var action = role
                if (role != null) {
                    fun childAction(value: android.view.accessibility.AccessibilityNodeInfo): android.view.accessibility.AccessibilityNodeInfo? {
                        if (value.isVisibleToUser && value.isEnabled && value.isClickable) return value
                        repeat(value.childCount) { value.getChild(it)?.let { child -> childAction(child)?.let { return it } } }
                        return null
                    }
                    action = childAction(role)
                    var parent = role.parent
                    while (action == null && parent?.packageName?.toString() == targetContext.packageName) {
                        if (parent!!.isVisibleToUser && parent!!.isEnabled && parent!!.isClickable) action = parent
                        parent = parent!!.parent
                    }
                }
                if (action?.performAction(android.view.accessibility.AccessibilityNodeInfo.ACTION_CLICK) == true) {
                    waitForIdleSync(); return
                }
                fun scroll(value: android.view.accessibility.AccessibilityNodeInfo): Boolean {
                    if (value.isScrollable && value.performAction(android.view.accessibility.AccessibilityNodeInfo.ACTION_SCROLL_FORWARD)) return true
                    return (0 until value.childCount).any { value.getChild(it)?.let(::scroll) == true }
                }
                uiAutomation.rootInActiveWindow?.takeIf { it.packageName?.toString() == targetContext.packageName }?.let(::scroll)
                android.os.SystemClock.sleep(50)
            }
            error("Public Flutter signing control unavailable")
        }
        fun mainField(name: String): Any? = MainActivity::class.java.getDeclaredField(name)
            .apply { isAccessible = true }.get(activity)
        fun field(owner: Any, name: String): Any? {
            var type: Class<*>? = owner.javaClass
            while (type != null) {
                try {
                    return type.getDeclaredField(name).apply { isAccessible = true }.get(owner)
                } catch (_: NoSuchFieldException) {
                    type = type.superclass
                }
            }
            error("Missing field $name")
        }
        fun authCount(event: String): Int {
            val events = activity.testAuth.snapshot()
            return (0 until events.length()).count { events.getJSONObject(it).getString("event") == event }
        }

        step = "actual-keystore-dart-home"
        awaitCondition(step) { node(FlutterControlId.HOME_DISMISS_INTRODUCTION.value) != null ||
            node(FlutterControlId.ACTION_SCAN_REQUEST.value) != null ||
            node(FlutterControlId.HOME_CONNECTION_WARNING.value) != null ||
            node(FlutterControlId.HOME_IGNORE_CONNECTION_WARNING.value) != null }
        if (node(FlutterControlId.ACTION_SCAN_REQUEST.value) == null &&
            node(FlutterControlId.HOME_CONNECTION_WARNING.value) != null) {
            click(FlutterControlId.HOME_CONNECTION_WARNING.value)
            awaitCondition("actual-keystore-dart-home-connection-warning") {
                node(FlutterControlId.HOME_IGNORE_CONNECTION_WARNING.value) != null
            }
        }
        if (node(FlutterControlId.HOME_IGNORE_CONNECTION_WARNING.value) != null)
            click(FlutterControlId.HOME_IGNORE_CONNECTION_WARNING.value)
        if (node(FlutterControlId.HOME_DISMISS_INTRODUCTION.value) != null)
            click(FlutterControlId.HOME_DISMISS_INTRODUCTION.value)
        awaitCondition("actual-keystore-dart-home-scan") {
            node(FlutterControlId.ACTION_SCAN_REQUEST.value) != null
        }
        val source = targetContext.assets.open("${NativeRoundFixture.BASE}-request-frames.json").use {
            JSONObject(it.readBytes().toString(Charsets.UTF_8)).getJSONArray("frames")
        }
        val frames = (0 until source.length()).map(source::getString)
        check(frames.isNotEmpty())
        val readsBefore = activity.selectedPayloadReads.get()
        val finishesBefore = activity.appFaultCounters.finishCalls.get()
        runOnMainSync { check(activity.componentOwner == null); activity.testAuth.resetEvidence() }
        activity.twoAppRequestFrames = frames
        click(FlutterControlId.ACTION_SCAN_REQUEST.value)
        step = "actual-keystore-dart-home-unlock"
        awaitCondition(step) { node(FlutterControlId.HOME_UNLOCK.value)?.let {
            it.isEnabled && it.isClickable
        } == true || node(FlutterScreenId.REQUEST_SCAN.value) != null ||
            node(FlutterScreenId.REVIEW.value) != null }
        val homeUnlock = node(FlutterControlId.HOME_UNLOCK.value)
        if (homeUnlock != null) {
            // This full-screen role owns the unlock action. Searching its
            // children could select Back instead of opening the scanner.
            check(homeUnlock.isEnabled && homeUnlock.isClickable)
            check(homeUnlock.performAction(android.view.accessibility.AccessibilityNodeInfo.ACTION_CLICK))
            waitForIdleSync()
        }
        step = "actual-keystore-dart-verified-review"
        awaitCondition(step) { node(FlutterScreenId.REVIEW.value) != null &&
            node(FlutterControlId.REVIEW_APPROVE.value) != null }
        runOnMainSync {
            check(activity.unifiedRequestPresentationConfirmed())
            val state = activity.signingRoundRuntimeDiagnostic()
            check(state.getBoolean("ownerPresent") && state.getBoolean("reviewPresent") && !state.getBoolean("responsePresent"))
        }
        check(activity.selectedPayloadReads.get() == readsBefore && authCount("presented") == 0)
        click(FlutterControlId.REVIEW_APPROVE.value)
        step = "actual-keystore-dart-signing-credential"
        awaitCondition(step) { ui.isPin() }
        var operation: CredentialOperationOwner? = null
        runOnMainSync {
            val registry = checkNotNull(mainField("credentialOperations"))
            operation = field(registry, "active") as CredentialOperationOwner
            val scope = checkNotNull(mainField("nativeScope"))
            check(field(scope, "credential") === operation)
            check(checkNotNull(operation).hasPrivateWork &&
                CredentialOperationProtocol.operation(checkNotNull(operation).operation))
            check(activity.testAuth.presentation != null)
        }
        submitPasscode()
        step = "actual-keystore-dart-response"
        awaitCondition(step) { node(FlutterScreenId.RESPONSE.value) != null }
        check(checkNotNull(operation).completedSuccessfully)
        check(activity.selectedPayloadReads.get() - readsBefore == 1)
        check(activity.appFaultCounters.finishCalls.get() - finishesBefore == 1)
        check(authCount("presented") == 1 && authCount("resolved") == 1)
        var frameCount = 0
        var responseBytes = 0
        runOnMainSync {
            val shared = (checkNotNull(mainField("sharedSpends\$delegate")) as Lazy<*>).value!!
            val owner = checkNotNull(field(shared, "operation"))
            val response = checkNotNull(field(owner, "response"))
            frameCount = field(response, "frameCount") as Int
            responseBytes = field(response, "canonicalBytes") as Int
            check(frameCount in 1..ResponseLimits.maximumFrames && responseBytes in 1..ResponseLimits.maximumEnvelopeBytes)
            check(field(response, "itemCount") == 1)
        }
        val visibleFrames = mutableSetOf<Int>()
        awaitCondition("actual-keystore-visible-response-frames") {
            for (index in 1..frameCount) if (node(FlutterIndexedControlId.responseQrFrame(index).value) != null) visibleFrames += index
            visibleFrames.size == frameCount
        }
        click(FlutterControlId.RESPONSE_DONE.value)
        step = "actual-keystore-dart-response-cleanup"
        awaitCondition(step) { node(FlutterScreenId.HOME.value) != null && node(FlutterScreenId.RESPONSE.value) == null &&
            !activity.signingRoundRuntimeDiagnostic().getBoolean("ownerPresent") && !activity.nativeVault.isBusy }
        activity.twoAppRequestFrames = null
        return JSONObject().put("dartScanReviewApproval", true).put("normalCredentialOperationAdmitted", true)
            .put("homeUnlockActionPerformed", homeUnlock != null)
            .put("sameNativePurposeCredentialOwner", true).put("credentialOperationCompleted", true)
            .put("selectedPayloadReads", 1).put("nativeFinishCalls", 1).put("credentialPrompts", 1)
            .put("requestFrames", frames.size).put("visibleResponseFrames", visibleFrames.size)
            .put("responseBytes", responseBytes).put("responseClosedToHome", true)
            .put("directFinishRoundCalled", false).put("responsePixelsCaptured", false)
            .put("responsePayloadExported", false).put("rawAccessibilityTreeRetained", false)
    }

    private fun enterSetAndConfirmPasscode(activity: E2EMainActivity) {
        val ui = CredentialUi(this)
        val lock = SetupLockUi(this)
        awaitCondition("setup-lock-or-flutter-credential") { lock.isVisible() || ui.isVisible() }
        if (lock.isVisible()) lock.select()
        runOnMainSync {
            check(descendants(activity.window.decorView).none {
                it.id == R.id.vault_native_recovery_word_input ||
                    it.id == R.id.vault_native_recovery_show_words
            })
        }
        for (title in listOf("Set a PIN", "Confirm PIN")) {
            ui.awaitPrompt(title)
            submitPasscode()
        }
    }

    private fun recoveryOwner(activity: E2EMainActivity): AndroidRecoveryOwner? =
        MainActivity::class.java.getDeclaredField("recoveryOwner")
            .apply { isAccessible = true }.get(activity) as? AndroidRecoveryOwner

    private fun <T> runOnMainValue(body: () -> T): T {
        var result: Result<T>? = null
        runOnMainSync { result = runCatching(body) }
        return checkNotNull(result).getOrThrow()
    }

    private fun submitPasscode() = CredentialUi(this).enterPin(intArrayOf(0, 1, 2, 3, 4, 5))

    private fun sha256(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    private fun nativeFlow() {
        check(WalletNative.lock())
        val directory = location.toPath().resolve("ciphertext")
        check(AndroidWalletStorage.ensureInstalled(directory)) { "vault storage install failed" }
        var failDraftCommit = true
        var stagingDraft = false
        var clockOffsetMs = 0L
        fun shiftedClock(context: android.content.Context): ByteArray =
            WalletNative.clock(context).also { value ->
                if (clockOffsetMs != 0L) {
                    check(value.size == 24)
                    val bytes = ByteBuffer.wrap(value)
                    bytes.putLong(16, Math.addExact(bytes.getLong(16), clockOffsetMs))
                }
            }
        val keys = InstrumentationRootKeys()
        var cancelChangeCalls = 0
        var successfulSelectedPayloadReads = 0
        var successfulReauthorizationGrants = 0
        var selectedFinishDispatches = 0
        var publicFixtureRoot = ByteArray(0)
        WalletNative.call(0, *WalletPackets.generate(WalletRootFact.ABSENT.toByte())).use { generated ->
            check(generated.outcome == 0 && generated.extra.size == 64)
            val root = generated.extra
            publicFixtureRoot = root.copyOf()
            val key = keys.install()
            val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply {
                init(Cipher.ENCRYPT_MODE, key.key)
                updateAAD(WalletRootEnvelope.aad(AndroidVaultProfile.TEE))
            }
            val encrypted = cipher.doFinal(root)
            val record = WalletRootEnvelope(
                AndroidVaultProfile.TEE,
                cipher.iv.copyOf(),
                encrypted,
            ).use { it.encode() }
            val id = root.copyOfRange(16, 32)
            try {
                WalletNative.call(
                    35, *WalletPackets.rootRecord(record, id),
                ).use { written -> check(written.outcome == 0) }
                WalletNative.call(
                    1, *WalletPackets.finishRoot(root),
                ).use { created -> check(created.outcome == 0) }
            } finally {
                encrypted.fill(0)
                record.fill(0)
                id.fill(0)
            }
        }
        val gate = AndroidVaultStorageGate()
        val owner = gate.reserveOwner()
        val observedWallet = object : WalletNativeClient {
            override fun call(command: Int, vararg supplied: ByteArray): WalletReply {
                if (command == 33 && stagingDraft && failDraftCommit) {
                    failDraftCommit = false
                    stagingDraft = false
                    throw java.io.IOException("injected precommit failure")
                }
                val reply = WalletNative.call(command, *supplied)
                if (command == 14 && reply.outcome == 7) {
                    stagingDraft = true
                }
                if (command == 4 && reply.outcome == 0 && reply.token.any { it != 0.toByte() }) {
                    successfulReauthorizationGrants++
                }
                if (command == 5 && reply.outcome == 0 && reply.extra.size == 80) {
                    successfulSelectedPayloadReads++
                }
                return reply
            }

            override fun clock(context: android.content.Context): ByteArray =
                shiftedClock(context)

            override fun release(token: ByteArray): Boolean = WalletNative.release(token)

            override fun cancelChange(token: ByteArray): Int? {
                cancelChangeCalls++
                return WalletNative.cancelChange(token)
            }

            override fun lock(): Boolean = WalletNative.lock()
        }
        val store = AndroidMultiWalletStore(
            targetContext,
            owner,
            keys,
            native = object : VaultNativeAccess by DirectVaultNativeAccess {
                override fun roundFinish(lease: ByteArray, payload: ByteBuffer): ByteArray {
                    selectedFinishDispatches++
                    return ByteBuffer.allocate(6)
                        .putInt(0)
                        .put(byteArrayOf(0xa1.toByte(), 0x02))
                        .array()
                }
            },
            wallet = observedWallet,
            ensureStorage = { true },
            selectionAdmission = SessionSelection(),
        )

        fun draft(): ByteArray {
            val words = ByteArray(48)
            words[47] = 102
            val packet = try {
                NativeBridge.vaultRestore(words)
            } finally {
                words.fill(0)
            }
            try {
                check(packet.size == 36 && ByteBuffer.wrap(packet).int == 0)
                return packet.copyOfRange(4, 36)
            } finally {
                packet.fill(0)
            }
        }

        fun finishCreation(token: ByteArray): Result<Unit> = runCatching {
            val authorization = ByteArray(32) { 0x51 }
            val prepared = try {
                store.prepareAuthorizedCreation(authorization)
            } finally {
                authorization.fill(0)
            }
            val lifetime = AndroidVaultLifetime().also { it.resume() }
            val ticket = lifetime.reserve()
            try {
                prepared.completeRestoreAndPersist(
                    prepared.cipher,
                    token,
                    lifetime,
                    ticket,
                ).fill(0)
            } finally {
                lifetime.cancel(ticket)
                prepared.close()
            }
        }

        fun actionWithWait(
            kind: Int,
            pin: ByteArray,
            authorization: ByteArray = empty()
        ): Triple<Int, Long, ByteArray> {
            val prepared = store.prepareWalletAction(kind, pin, authorization)
            val lifetime = AndroidVaultLifetime().also { it.resume() }
            val ticket = lifetime.reserve()
            val packet = try {
                prepared.finish(prepared.cipher, lifetime, ticket)
            } finally {
                lifetime.cancel(ticket)
                prepared.close()
            }
            try {
                check(packet.size == 44)
                val source = ByteBuffer.wrap(packet)
                val outcome = source.int
                val wait = source.long
                val token = ByteArray(32).also(source::get)
                return Triple(outcome, wait, token)
            } finally {
                packet.fill(0)
            }
        }

        fun action(
            kind: Int,
            pin: ByteArray,
            authorization: ByteArray = empty()
        ): Pair<Int, ByteArray> = actionWithWait(kind, pin, authorization).let {
            it.first to it.third
        }

        fun delayedAction(kind: Int, pin: ByteArray): Pair<Int, Long> {
            val prepared = store.prepareWalletAction(kind, pin, ByteArray(0))
            val lifetime = AndroidVaultLifetime().also { it.resume() }
            val ticket = lifetime.reserve()
            try {
                val packet = prepared.finish(prepared.cipher, lifetime, ticket)
                try {
                    check(packet.size == 44)
                    val source = ByteBuffer.wrap(packet)
                    return source.int to source.long
                } finally {
                    packet.fill(0)
                }
            } catch (failure: VaultFailure) {
                if (failure.code != VaultFailureCode.PASSCODE_DELAYED) throw failure
                return 4 to failure.waitMs
            } finally {
                lifetime.cancel(ticket)
                prepared.close()
            }
        }

        val first = byteArrayOf(48, 49, 50, 51, 52, 53)
        val changed = byteArrayOf(49, 50, 51, 52, 53, 54)
        val draft = draft()
        try {
            record("production-creation-preserves-draft-until-durable-ack") {
                step = "draft-precommit-call"
                val failed = finishCreation(draft)
                step = "draft-precommit-result"
                check(failed.isFailure)
                check(cancelChangeCalls == 1)
                val beforeAck = NativeBridge.vaultWords(draft)
                try {
                    step = "draft-before-ack-live"
                    check(beforeAck.size == 52 && ByteBuffer.wrap(beforeAck).int == 0) {
                        "draft readback status=${beforeAck.takeIf { it.size >= 4 }?.let { ByteBuffer.wrap(it).int }} size=${beforeAck.size}"
                    }
                } finally {
                    beforeAck.fill(0)
                }
                step = "draft-retry-call"
                check(finishCreation(draft).isSuccess)
                val afterAck = NativeBridge.vaultWords(draft)
                try {
                    step = "draft-after-ack-consumed"
                    check(afterAck.size >= 4 && ByteBuffer.wrap(afterAck).int != 0)
                } finally {
                    afterAck.fill(0)
                }
                step = "draft-viewing-status"
                check(NativeBridge.viewingStatus() == 0)
            }
            // The injected command-14 retry above leaves one extra durable duplicate-PIN
            // reservation. Decay only that harness-owned history before this bounded sequence.
            clockOffsetMs = 3_600_000L
            record("production-triggering-mismatch-carries-delay-to-the-keypad") {
                check(WalletNative.lock())
                var triggering: VaultFailure? = null
                for (index in 0 until 6) {
                    step = "mismatch-attempt-${index + 1}-action"
                    val refused = actionWithWait(1, changed)
                    step = "mismatch-attempt-${index + 1}-reply"
                    try {
                        check(refused.first == 1)
                        WalletReply(
                            refused.first,
                            refused.second,
                            refused.third.copyOf(),
                            ByteArray(0),
                            ByteArray(0),
                            ByteArray(0),
                        ).use { reply ->
                            val failure = walletRefusal(reply)
                            check(failure.code == VaultFailureCode.PASSCODE_MISMATCH)
                            if (failure.waitMs > 0) {
                                triggering = failure
                            } else {
                                check(failure.waitMs == 0L)
                            }
                        }
                    } finally {
                        refused.third.fill(0)
                    }
                    if (triggering != null) break
                }
                val failure = checkNotNull(triggering)
                check(failure.waitMs > 0)
                step = "mismatch-delay-verified"
                // The JVM overlay regression consumes this exact failure shape. Starting the
                // production Activity here would retire the native selection under test.
                clockOffsetMs = 86_400_000L
                step = "mismatch-restore-open-selection"
                val reopened = action(1, first)
                try {
                    check(reopened.first == 0)
                } finally {
                    reopened.second.fill(0)
                }
            }
            val binding = WalletPresentation.binding()
            try {
                record("production-change-does-not-retain-entropy-between-inputs") {
                    val old = action(3, first)
                    check(old.first == 0)
                    try {
                        val updated = action(4, changed, old.second)
                        try {
                            check(updated.first == 0)
                        } finally {
                            updated.second.fill(0)
                        }
                    } finally {
                        old.second.fill(0)
                    }
                    val current = WalletPresentation.binding()
                    try {
                        check(binding.contentEquals(current))
                    } finally {
                        current.fill(0)
                    }
                }
            } finally {
                binding.fill(0)
            }
            record("production-presentation-writes-through-durable-ack") {
                val session = WalletPresentation.selectionSessionBytes()
                val prepared = try {
                    store.preparePresentation("Public fixture".encodeToByteArray(), 3, session)
                } finally {
                    session.fill(0)
                }
                val lifetime = AndroidVaultLifetime().also { it.resume() }
                val ticket = lifetime.reserve()
                try {
                    prepared.finish(prepared.cipher, lifetime, ticket).fill(0)
                    check(prepared.durableMutation)
                } finally {
                    lifetime.cancel(ticket)
                    prepared.close()
                }
            }
            record("production-selected-signing-retries-after-jni-passcode-mismatch") {
                val operation = ByteArray(32) { 0x40 }
                val prepared = store.prepareRoundSigning(operation)
                val lifetime = AndroidVaultLifetime().also { it.resume() }
                val ticket = lifetime.reserve()
                val grant = ByteArray(32) { 0x52 }
                try {
                    val refused = runCatching {
                        prepared.acceptGrant(ByteArray(0), lifetime, ticket)
                    }.exceptionOrNull() as? VaultFailure
                    check(refused?.code == VaultFailureCode.INVALID_INPUT) {
                        "empty-grant failure=${refused?.code}"
                    }
                    check(selectedFinishDispatches == 0)

                    val response = prepared.acceptGrant(grant, lifetime, ticket)
                    try {
                        check(response.contentEquals(byteArrayOf(0xa1.toByte(), 0x02)))
                    } finally {
                        response.fill(0)
                    }
                    check(selectedFinishDispatches == 1)
                } finally {
                    grant.fill(0)
                    lifetime.cancel(ticket)
                    prepared.close()
                    operation.fill(0)
                }
            }
            record("production-stale-presentation-session-is-rejected-by-actual-store-and-jni") {
                val stale = WalletPresentation.selectionSessionBytes().also { it[0]++ }
                try {
                    val failure = runCatching {
                        store.preparePresentation("Rejected fixture".encodeToByteArray(), 4, stale)
                    }.exceptionOrNull() as? VaultFailure
                    check(failure?.code == VaultFailureCode.CANCELLED)
                } finally {
                    stale.fill(0)
                }
            }
            record("production-selected-read-requires-fresh-reauth-grant") {
                val readsBefore = successfulSelectedPayloadReads
                val grantsBefore = successfulReauthorizationGrants
                val prepared = store.prepareRoundSigning(ByteArray(32) { 0x41 })
                val lifetime = AndroidVaultLifetime().also { it.resume() }
                val ticket = lifetime.reserve()
                val grant = ByteArray(32) { 0x53 }
                try {
                    step = "selected-read-without-passcode"
                    val blocked = runCatching {
                        prepared.finish(prepared.cipher, lifetime, ticket)
                    }.exceptionOrNull() as? VaultFailure
                    check(blocked?.code == VaultFailureCode.INVALID_INPUT) {
                        "no-grant failure=${blocked?.code}"
                    }
                    step = "selected-read-without-passcode-counters"
                    check(successfulReauthorizationGrants == grantsBefore) {
                        "unexpected grant delta=${successfulReauthorizationGrants - grantsBefore}"
                    }
                    check(successfulSelectedPayloadReads == readsBefore) {
                        "unexpected selected-read delta=${successfulSelectedPayloadReads - readsBefore}"
                    }

                    step = "selected-read-with-fresh-passcode"
                    val afterMaterialRead = runCatching {
                        prepared.acceptGrant(grant, lifetime, ticket).fill(0)
                    }
                    step = "selected-read-fresh-reauth-grant"
                    check(successfulReauthorizationGrants == grantsBefore) {
                        val failure = afterMaterialRead.exceptionOrNull()
                        "unexpected grant delta=${successfulReauthorizationGrants - grantsBefore}, failure=${failure?.javaClass?.simpleName}, code=${(failure as? VaultFailure)?.code}"
                    }
                    step = "selected-read-command-5-material"
                    check(successfulSelectedPayloadReads == readsBefore + 1) {
                        "selected-read delta=${successfulSelectedPayloadReads - readsBefore}, failure=${afterMaterialRead.exceptionOrNull()?.javaClass?.simpleName}"
                    }
                } finally {
                    grant.fill(0)
                    lifetime.cancel(ticket)
                    prepared.close()
                }
            }
            record("prepared-pq-receive-uses-real-jni-without-authentication-or-root-read") {
                val generation = WalletPresentation.binding()
                check(NativeBridge.networkBindCurrent(generation) == 0)
                val authorization = consumeNativeBeginPacket(NativeBridge.networkAuthorizationBegin(generation))
                val lifetime = AndroidVaultLifetime().also { it.resume() }
                val ticket = lifetime.reserve()
                try {
                    store.prepareNetworkSwitchAuthorization(authorization).use { prepared ->
                        val grant = ByteArray(32) { 0x54 }
                        try {
                            prepared.acceptGrant(grant, lifetime, ticket).fill(0)
                        } finally {
                            grant.fill(0)
                        }
                    }
                    val packet = NativeBridge.networkSwitchBegin(2, generation, authorization)
                    val token = try {
                        check(packet.size == 40 && ByteBuffer.wrap(packet).int == 0)
                        check(ByteBuffer.wrap(packet, 36, 4).int == 1)
                        packet.copyOfRange(4, 36)
                    } finally { packet.fill(0) }
                    try {
                        store.prepareNetworkEntry(token).use { prepared ->
                            prepared.finish(prepared.cipher, lifetime, ticket).fill(0)
                        }
                        check(NativeBridge.networkSwitchCommit(token) == 0)
                    } finally { token.fill(0) }

                    val sessions = object : VaultNativeSessions {
                        override fun closeHidden(reply: (Int) -> Unit) =
                            AndroidAutoLock.process(targetContext).request(LifecycleEvent.CLOSE_HIDDEN, reply = reply)
                        override fun beginPhrase(): ByteArray = error("Unexpected protected reveal")
                        override fun beginAccountExport(kind: Int, intent: ByteArray): ByteArray {
                            check(kind == AndroidAccountExportKind.RECEIVE_ADDRESS.nativeValue)
                            return NativeBridge.vaultExportBegin(kind, intent)
                        }
                        override fun finishAccountExport(token: ByteArray) = NativeBridge.vaultExportFinish(token)
                        override fun cancelAccountExport(token: ByteArray) = NativeBridge.vaultExportCancel(token)
                        override fun passphraseStatus() = NativeBridge.passphraseStatus()
                        override fun abortDraft(token: ByteArray) = NativeBridge.vaultAbort(token)
                        override fun cancelHandle(handle: ByteArray) = NativeBridge.cancelNativeHandle(handle)
                        override fun reset(): Boolean = error("Unexpected reset")
                    }
                    val coordinatorGate = AndroidVaultStorageGate()
                    val coordinatorOwner = coordinatorGate.reserveOwner()
                    val coordinator = AndroidVaultCoordinator(
                        store = { scopedOwner -> AndroidMultiWalletStore(targetContext, scopedOwner, keys,
                            wallet = observedWallet, ensureStorage = { true },
                            selectionAdmission = SessionSelection()) },
                        admission = AndroidRustAdmission(), scheduler = SystemVaultScheduler(), sessions = sessions,
                        owner = { coordinatorOwner }, onCustodyAdmission = {},
                    )
                    runOnMainSync { coordinator.resume() }
                    try {
                    fun verifyPreparedAddress(network: String, ids: List<String>) {
                        val rootReads = keys.loads
                        val selectedReads = successfulSelectedPayloadReads
                        val grants = successfulReauthorizationGrants
                        var previous: String? = null
                        for (id in ids.map { it.repeat(32) }) {
                            var result: Result<ByteArray?>? = null
                            runOnMainSync { coordinator.exportAccount(id, AndroidAccountExportKind.RECEIVE_ADDRESS) { result = it } }
                            awaitCondition("prepared-address-native-display") { result != null }
                            val display = checkNotNull(checkNotNull(result).getOrThrow())
                            val decoded = JSONObject(display.decodeToString())
                            check(decoded.getString("kind") == "receiveAddress")
                            // The shielded half is a fresh random address; only the prepared one repeats.
                            val prepared = decoded.getJSONObject("quantumSafe")
                            check(decoded.getString("network") == network)
                            if (network == "mainnet") {
                                check(prepared.getString("address").startsWith("tu1"))
                            } else {
                                // Public key-0 vector from fixtures/mobile/pq-public-vault-testnet.json.
                                check(prepared.getString("address") ==
                                    "tutest1lfqxvuzmsd6f5x5ce9dqjmmvjlrnvtmkytmhlr38wmwyf83kvfr6xsespxj9pqjg3eqq6av0duancpkwwcknddvy")
                            }
                            previous?.let { check(it == prepared.toString()) }
                            previous = prepared.toString()
                            var retired: Result<Unit>? = null
                            runOnMainSync { coordinator.discardResponse { retired = it } }
                            awaitCondition("prepared-address-display-retired") { retired != null }
                            checkNotNull(retired).getOrThrow()
                            check(display.all { it == 0.toByte() })
                            check(keys.loads == rootReads)
                            check(successfulSelectedPayloadReads == selectedReads)
                            check(successfulReauthorizationGrants == grants)
                        }
                        check(!coordinator.hasCleanupFault)
                    }
                    verifyPreparedAddress("testnet", listOf("6a", "6b"))
                    val restored = NativeBridge.networkSwitchBegin(1, generation, ByteArray(0))
                    val restoreToken = try {
                        check(restored.size == 40 && ByteBuffer.wrap(restored).int == 0)
                        check(ByteBuffer.wrap(restored, 36, 4).int == 0)
                        restored.copyOfRange(4, 36)
                    } finally { restored.fill(0) }
                    try { check(NativeBridge.networkSwitchCommit(restoreToken) == 0) }
                    finally { restoreToken.fill(0) }
                    verifyPreparedAddress("mainnet", listOf("6c", "6d"))
                    } finally { coordinatorOwner.close() }
                } finally {
                    generation.fill(0); authorization.fill(0); lifetime.cancel(ticket)
                }
            }
            record("production-old-pin-refused-and-new-pin-opens") {
                check(WalletNative.lock())
                step = "production-old-pin-call"
                val old = action(1, first)
                step = "production-new-pin-call"
                val fresh = action(1, changed)
                try {
                    check(old.first == 1)
                    check(fresh.first == 0)
                } finally {
                    old.second.fill(0)
                    fresh.second.fill(0)
                }
            }
            record("production-delete-commits-empty-document-and-keeps-root") {
                val deleted = action(5, changed)
                try {
                    check(deleted.first == 0)
                } finally {
                    deleted.second.fill(0)
                }
                WalletNative.call(7, *WalletPackets.hint()).use { hint ->
                    check(hint.outcome == 0 && hint.extra.single() == 0.toByte())
                }
                check(Files.isRegularFile(directory.resolve("wallets.bin")))
                check(Files.isRegularFile(directory.resolve("root.bin")))
            }
            record("production-occupied-recovery-requires-transferred-setup-authority") {
                step = "recovery-entry-initial-empty-replacement"
                val additionDraft = draft()
                try {
                    val created = finishCreation(additionDraft)
                    check(created.isSuccess) { "replacementFailure=${(created.exceptionOrNull() as? VaultFailure)?.code}" }
                } finally {
                    additionDraft.fill(0)
                }
                step = "recovery-entry-selected-before-activity"
                WalletNative.call(13).use { selected ->
                    check(selected.outcome == 0) { "selectedOutcome=${selected.outcome}" }
                }
                // A fresh app has an EMPTY synthetic store, which legitimately
                // opens Restore and waits for input. This negative admission
                // case needs its own explicitly corrupt multi-wallet store.
                val foreignNamespace = "unavailable-entry-${System.nanoTime()}"
                val foreignRoot = targetContext.noBackupFilesDir.toPath()
                    .resolve("e2e-recovery").resolve(foreignNamespace)
                val foreignWallet = Files.createDirectories(foreignRoot.resolve("multi-wallet"))
                val foreignRootRecord = foreignWallet.resolve("root.bin")
                Files.write(foreignRootRecord, ByteArray(103))
                android.system.Os.chmod(foreignRootRecord.toString(), 0x180)
                val activity = startActivitySync(
                    Intent(
                        targetContext,
                        E2EMainActivity::class.java
                    ).putExtra("vaultE2ERootNamespace", foreignNamespace)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                ) as E2EMainActivity
                try {
                    val foreignInventory = java.util.concurrent.atomic.AtomicReference<VaultInventoryState>()
                    runOnMainSync { foreignInventory.set(activity.inspectNativeInventory().state) }
                    check(foreignInventory.get() !in setOf(VaultInventoryState.EMPTY, VaultInventoryState.LOCKED)) {
                        "Expected an unavailable foreign wallet store, got ${foreignInventory.get()}"
                    }
                    step = "recovery-entry-unpermitted-activity-call"
                    val entry = java.util.concurrent.atomic.AtomicReference<Result<Unit>?>(null)
                    runOnMainSync {
                        // Direct admission/refusal coverage; this is not a UI-completion actor.
                        activity.admitSetupFlow(SetupFlowRequest("ab".repeat(32), launch = RecoveryLaunch(
                            AndroidRecoverySession.Mode.RESTORE, AndroidVaultProfile.TEE)),
                            object : io.flutter.plugin.common.MethodChannel.Result {
                                override fun success(value: Any?) { error("Foreign store admitted setup") }
                                override fun error(code: String, message: String?, details: Any?) {
                                    val failure = VaultFailureCode.entries.singleOrNull {
                                        "vault_${it.name.lowercase(java.util.Locale.ROOT)}" == code
                                    } ?: VaultFailureCode.NATIVE
                                    entry.set(Result.failure(VaultFailure(failure)))
                                }
                                override fun notImplemented() { error("Missing setup admission") }
                            })
                    }
                    // This Activity has a different fixture store, so its
                    // unavailable inventory cannot authorize or retire this source.
                    // Matching occupied presenter admission is covered separately.
                    step = "recovery-entry-unavailable-inventory-does-not-authorize"
                    awaitCondition("unavailable recovery admission completion") { entry.get() != null }
                    check((entry.get()?.exceptionOrNull() as? VaultFailure)?.code == VaultFailureCode.UNAVAILABLE)
                    WalletNative.call(13).use { selected -> check(selected.outcome == 0) }
                    step = "recovery-entry-real-source-transfer"
                    WalletNative.beginAdditionTransfer(current = { owner.isCurrent })
                    WalletNative.call(13).use { selected -> check(selected.outcome == 6) }
                    val now = WalletNative.clock(targetContext)
                    WalletNative.call(
                        2, *WalletPackets.reserveAction(publicFixtureRoot, now, empty(), byteArrayOf(6)),
                    ).use { unclaimed ->
                        check(unclaimed.outcome == 6) { "unclaimedAdditionOutcome=${unclaimed.outcome}" }
                        check(unclaimed.counter.isEmpty())
                        check(unclaimed.token.all { it == 0.toByte() })
                    }
                    WalletNative.claimAdditionRecovery()
                    WalletNative.call(
                        2, *WalletPackets.reserveAction(publicFixtureRoot, now, empty(), byteArrayOf(6)),
                    ).use { claimed ->
                        check(claimed.outcome == 0) { "claimedAdditionOutcome=${claimed.outcome}" }
                        check(claimed.token.any { it != 0.toByte() })
                        check(WalletNative.release(claimed.token))
                    }
                    val replay = runCatching { WalletNative.claimAdditionRecovery() }
                    check((replay.exceptionOrNull() as? VaultFailure)?.code == VaultFailureCode.CANCELLED)
                    step = "recovery-entry-lock-revokes-claimed-permission"
                    WalletNative.lockUntilSettled(current = { owner.isCurrent })
                    WalletNative.call(18).use { retired -> check(retired.outcome == 6) }
                    record("production-corrupt-counter-recovers-to-durable-maximum-delay") {
                        val originalDocument = Files.readAllBytes(directory.resolve("wallets.bin"))
                        val attempts = directory.resolve("attempts.bin")
                        Files.write(attempts, byteArrayOf(1, 2, 3))
                        val delayed = delayedAction(1, first)
                        check(delayed.first == 4 && delayed.second == 3_600_000L) {
                            "unexpected delayed outcome=${delayed.first} wait=${delayed.second}"
                        }
                        check(Files.size(attempts) == 128L)
                        check(originalDocument.contentEquals(Files.readAllBytes(directory.resolve("wallets.bin"))))
                        originalDocument.fill(0)
                    }
                } finally {
                    runOnMainSync { activity.finish() }
                    waitForIdleSync()
                    awaitCondition("native-flow-recovery-activity-destroyed") {
                        activity.isDestroyed
                    }
                    Files.deleteIfExists(foreignRootRecord)
                    Files.deleteIfExists(foreignWallet)
                    Files.deleteIfExists(foreignRoot)
                }
            }
        } finally {
            publicFixtureRoot.fill(0)
            first.fill(0)
            changed.fill(0)
            draft.fill(0)
            owner.close()
            WalletNative.lock()
        }
    }

    private fun coordinatorFreshRoot() {
        record("e2e-activity-coordinator-creates-first-wallet-through-production-store") {
            step = "coordinator-fresh-root-start"
            check(WalletNative.lock())
            val fixtureNamespace = "multi-wallet-${System.nanoTime()}"
            val activity = startActivitySync(
                Intent(targetContext, E2EMainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra("vaultE2ERootNamespace", fixtureNamespace)
            ) as E2EMainActivity
            val fixtureRoot = activity.testRoot
            try {
                // A real user can only start after the first public observation
                // has returned and the Welcome window is interactive. Do not race
                // its storage observation by calling native admission directly.
                step = "coordinator-initial-inventory-and-window"
                awaitCondition("coordinator-initial-inventory-and-window") {
                    runOnMainValue {
                        activity.lastInventoryState == VaultInventoryState.EMPTY &&
                            activity.hasWindowFocus() && activity.admissionRefusal(Admit.START) == null
                    }
                }
                waitForIdleSync()
                step = "coordinator-submit-first-wallet"
                var launchFailure: VaultFailureCode? = null
                var launchCompleted = false
                runOnMainSync {
                    activity.beginRestore()
                    launchCompleted = activity.recoveryResult != null
                    launchFailure = (activity.recoveryResult?.exceptionOrNull() as? VaultFailure)?.code
                }
                check(!launchCompleted) { "Coordinator restore entry unexpectedly completed: $launchFailure" }
                enterSetAndConfirmPasscode(activity)
                val input = RecoveryInputUi(this, activity)
                input.awaitVisible()
                repeat(24) { input.enterWord(if (it == 23) "art" else "abandon") }
                input.continueRestore()
                awaitCondition("coordinator-first-wallet-completion") {
                    activity.recoveryResult != null && !activity.nativeVault.isBusy &&
                            recoveryOwner(activity) == null
                }
                checkNotNull(activity.recoveryResult).getOrThrow()
                step = "coordinator-setup-viewing-status"
                check(NativeBridge.viewingStatus() == 0)

                step = "coordinator-durable-order"
                val events = activity.multiWalletCommandSnapshot()
                val duplicate = events.indexOf("duplicate-check-6")
                val draftWrite = events.indexOf("draft-14")
                val duplicateAck = events.indices.firstOrNull {
                    it > duplicate && it < draftWrite && events[it] == "ack-4"
                } ?: -1
                val draftAck = events.indices.firstOrNull {
                    it > draftWrite && events[it] == "ack-4"
                } ?: -1
                check(
                    duplicate >= 0 && duplicateAck > duplicate &&
                            draftWrite > duplicateAck && draftAck > draftWrite
                ) {
                    "unexpected command order $events"
                }
                step = "coordinator-durable-files"
                val directory = fixtureRoot.resolve("multi-wallet")
                check(Files.isRegularFile(directory.resolve("root.bin")))
                check(Files.isRegularFile(directory.resolve("wallets.bin")))
                check(Files.isRegularFile(directory.resolve("attempts.bin")))
                step = "coordinator-native-inventory"
                check(activity.inspectNativeInventory().state == VaultInventoryState.LOCKED)
                val authenticationBeforeInspect = activity.testAuth.snapshot().toString()
                val selectedPayloadReadsBeforeInspect = activity.selectedPayloadReads.get()
                var inspection: Map<*, *>? = null
                var inspectionFailure: String? = null
                runOnMainSync {
                    val method = MainActivity::class.java.getDeclaredMethod(
                        "inspectVaultWithViewing",
                        MethodChannel.Result::class.java,
                    ).apply { isAccessible = true }
                    method.invoke(activity, object : MethodChannel.Result {
                        override fun success(result: Any?) {
                            inspection = result as? Map<*, *>
                        }

                        override fun error(code: String, message: String?, details: Any?) {
                            inspectionFailure = code
                        }

                        override fun notImplemented() {
                            inspectionFailure = "not_implemented"
                        }
                    })
                }
                awaitCondition("setup-success-inspection") {
                    inspection != null || inspectionFailure != null
                }
                step = if (inspectionFailure != null) {
                    "coordinator-inspection-error-$inspectionFailure"
                } else {
                    "coordinator-inspection-status-${inspection?.get("status") ?: "missing"}"
                }
                check(inspectionFailure == null)
                check(inspection?.get("status") == "opened")
                step = "coordinator-unlock-viewing-status"
                check(NativeBridge.viewingStatus() == 0)
                step = "coordinator-no-pin-read-or-second-auth"
                check(activity.selectedPayloadReads.get() == selectedPayloadReadsBeforeInspect)
                check(activity.testAuth.snapshot().toString() == authenticationBeforeInspect)
                runOnMainSync {
                    check(!CredentialUi(this).isVisible())
                }
            } finally {
                runOnMainSync { activity.finish() }
                waitForIdleSync()
                awaitCondition("coordinator-activity-destroyed") { activity.isDestroyed }
                check(!Files.exists(fixtureRoot) || fixtureRoot.toFile().deleteRecursively())
                WalletNative.lock()
            }
        }
    }

    private fun awaitCondition(name: String, condition: () -> Boolean) {
        val deadline = android.os.SystemClock.elapsedRealtime() + 30_000
        while (!condition() && android.os.SystemClock.elapsedRealtime() < deadline) {
            waitForIdleSync()
            android.os.SystemClock.sleep(10)
        }
        check(condition()) { "Timed out waiting for $name" }
    }

    private class InstrumentationRootKeys : MultiWalletRootKeys {
        private var current: VaultWrappingKey? = null
        var loads = 0
            private set

        fun install(): VaultWrappingKey = current ?: wrappingKey().also { current = it }

        override fun contains(): Boolean = current != null

        override fun generate(profile: AndroidVaultProfile): VaultWrappingKey {
            check(current == null)
            return wrappingKey(profile).also { current = it }
        }

        override fun load(): VaultWrappingKey {
            loads++
            return checkNotNull(current)
        }

        override fun load(form: AndroidVaultStorageForm): VaultWrappingKey = load()

        override fun deleteCreated(key: VaultWrappingKey) {
            if (current === key) current = null
        }

        override fun deleteFixed() {
            current = null
        }

        override fun requireAbsent() {
            check(current == null)
        }

        private fun wrappingKey(
            profile: AndroidVaultProfile = AndroidVaultProfile.TEE,
        ) = VaultWrappingKey(
            SecretKeySpec(ByteArray(32) { 0x5A }, "AES"),
            VaultKeyObservation(
                apiLevel = Build.VERSION_CODES.S,
                securityLevel = profile.keyLevel,
                keySize = 256,
                purposes = AndroidVaultPolicy.PURPOSES,
                blockModes = setOf(KeyProperties.BLOCK_MODE_GCM),
                encryptionPaddings = setOf(KeyProperties.ENCRYPTION_PADDING_NONE),
                generated = true,
                nonExportable = true,
                authenticationRequired = false,
                authenticationTypes = 0,
                authenticationValiditySeconds = -1,
                hardwareAuthentication = false,
                onBodyReuse = false,
            ),
        )
    }

    private fun descendants(view: View): List<View> =
        listOf(view) + if (view is ViewGroup) (0 until view.childCount).flatMap {
            descendants(
                view.getChildAt(it)
            )
        } else emptyList()

}
