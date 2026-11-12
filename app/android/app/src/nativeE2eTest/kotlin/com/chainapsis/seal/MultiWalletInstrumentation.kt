package com.chainapsis.seal

import android.app.Activity
import android.app.Instrumentation
import android.app.KeyguardManager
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
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import java.nio.ByteBuffer
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.nio.file.Files
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.SecretKeySpec

/** Test APK only: actual Rust/JNI and Android ciphertext writer with public BIP39
 * fixtures. Root lives only in this test's RAM. No Keystore/auth bypass in product. */
class MultiWalletInstrumentation : Instrumentation() {
    private val rows = JSONArray()
    private var step = "start"
    private lateinit var location: java.io.File
    private var requestedCase = "all"
    private fun record(name: String, body: () -> Unit) {
        step = name
        body()
        rows.put(JSONObject().put("name", name).put("pass", true))
    }

    override fun onCreate(arguments: Bundle?) {
        super.onCreate(arguments)
        requestedCase = arguments?.getString("case") ?: "all"
        check(requestedCase in setOf("all", "native-flow", "keystore-policy"))
        start()
    }

    override fun onStart() {
        val result = Bundle()
        try {
            check(targetContext.packageName == "com.chainapsis.seal.e2e")
            location = java.io.File(
                targetContext.noBackupFilesDir,
                "multi-wallet-phase3-${System.nanoTime()}"
            ).apply { mkdirs() }
            if (requestedCase == "keystore-policy") {
                realKeyStorePolicy()
            } else {
                nativeFlow()
            }
            if (requestedCase == "all") {
                coordinatorFreshRoot()
                keypad()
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
            result.putString("failureMessage", failure.message ?: "none")
            result.putString("failureCode", (failure as? VaultFailure)?.code?.name ?: "none")
            finish(Activity.RESULT_CANCELED, result)
        }
    }

    private fun empty() = ByteArray(0)

    private fun realKeyStorePolicy() {
        val noAuthAlias = "com.chainapsis.seal.e2e.multi-wallet.no-auth.${System.nanoTime()}"
        val legacyAlias = "com.chainapsis.seal.e2e.multi-wallet.legacy-auth.${System.nanoTime()}"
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

            val deviceSecure = targetContext.getSystemService(KeyguardManager::class.java)
                ?.isDeviceSecure == true
            if (!deviceSecure) {
                rows.put(
                    JSONObject().put("name", "real-android-keystore-legacy-auth-policy")
                        .put("pass", true)
                        .put("status", "not-run-device-credential-not-configured")
                        .put("deviceSecure", false)
                        .put("authenticationUiInvoked", false)
                )
                return
            }

            step = "real-keystore-legacy-auth-generate"
            KeyGenerator.getInstance("AES", "AndroidKeyStore").apply {
                init(
                    KeyGenParameterSpec.Builder(
                        legacyAlias,
                        KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
                    ).setKeySize(256)
                        .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                        .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                        .setRandomizedEncryptionRequired(true)
                        .setUserAuthenticationRequired(true)
                        .setUserAuthenticationParameters(0, KeyProperties.AUTH_DEVICE_CREDENTIAL)
                        .build()
                )
            }.generateKey()
            step = "real-keystore-legacy-auth-load"
            keyStore.load(null)
            val legacy = keyStore.getKey(legacyAlias, null) as? SecretKey
                ?: error("Legacy AndroidKeyStore alias did not load as SecretKey")
            val legacyObservation = observeRealKey(legacy)
            val legacyMatched = matchesRetiredAuthenticatedRootPolicy(
                AndroidVaultProfile.TEE,
                legacyObservation,
            )
            check(legacyObservation.authenticationRequired)
            rows.put(
                JSONObject().put("name", "real-android-keystore-legacy-auth-policy")
                    .put("pass", true)
                    .put("status", "observed")
                    .put("deviceSecure", true)
                    .put("securityLevel", legacyObservation.securityLevel)
                    .put("authenticationRequired", legacyObservation.authenticationRequired)
                    .put("authenticationTypes", legacyObservation.authenticationTypes)
                    .put("authenticationValiditySeconds", legacyObservation.authenticationValiditySeconds)
                    .put("hardwareAuthentication", legacyObservation.hardwareAuthentication)
                    .put("legacyPolicyMatched", legacyMatched)
                    .put("authenticationUiInvoked", false)
                    .put("cipherInitialized", false)
            )
        } finally {
            runCatching { delete(noAuthAlias) }
            runCatching { delete(legacyAlias) }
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

    private fun matchesRetiredAuthenticatedRootPolicy(
        profile: AndroidVaultProfile,
        key: VaultKeyObservation,
    ): Boolean = key.apiLevel >= 31 && key.securityLevel == profile.keyLevel &&
        key.keySize == 256 && key.purposes == AndroidVaultPolicy.PURPOSES &&
        key.blockModes == setOf("GCM") && key.encryptionPaddings == setOf("NoPadding") &&
        key.generated && key.nonExportable && key.authenticationRequired &&
        key.authenticationTypes == 1 && key.authenticationValiditySeconds in setOf(-1, 0) &&
        key.hardwareAuthentication && !key.onBodyReuse

    private fun nativeFlow() {
        check(WalletNative.lock())
        val directory = location.toPath().resolve("ciphertext")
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
        val writer = AndroidWalletFiles(directory, stage = { stage ->
            if (stagingDraft && failDraftCommit && stage == WalletWriteStage.WRITTEN) {
                failDraftCommit = false
                stagingDraft = false
                throw java.io.IOException("injected command14 precommit failure")
            }
        })
        val keys = InstrumentationRootKeys()
        var exactOldDocumentCancelProofs = 0
        var successfulSelectedPayloadReads = 0
        var successfulReauthorizationGrants = 0
        WalletNative.call(0).use { generated ->
            check(generated.outcome == 0 && generated.extra.size == 64)
            val root = generated.extra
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
                writer.createRootRecord(record)
                WalletNative.call(1, root).use { emptyDocument ->
                    check(emptyDocument.outcome == 0)
                    writer.createDocument(emptyDocument.document, id)
                }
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

            override fun cancel(token: ByteArray, originalDocument: ByteArray?): Boolean {
                if (originalDocument != null) exactOldDocumentCancelProofs++
                return WalletNative.cancel(token, originalDocument)
            }

            override fun lock(): Boolean = WalletNative.lock()
        }
        val store = AndroidMultiWalletStore(
            targetContext,
            owner,
            keys,
            writer,
            wallet = observedWallet,
            lockAdmission = WalletLockAdmission(),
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
            val prepared = store.prepareCreation(
                AndroidVaultProfile.TEE,
                byteArrayOf(48, 49, 50, 51, 52, 53),
            )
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
                check(exactOldDocumentCancelProofs == 1)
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
                check(binding.contentEquals(WalletPresentation.binding()))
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
                val prepared = store.prepareSigning(ByteArray(32) { 0x41 }) {
                    ByteArray(32) { 0x51 }
                }
                val lifetime = AndroidVaultLifetime().also { it.resume() }
                val ticket = lifetime.reserve()
                try {
                    step = "selected-read-without-passcode"
                    val blocked = runCatching {
                        prepared.finish(prepared.cipher, lifetime, ticket)
                    }.exceptionOrNull() as? VaultFailure
                    check(blocked?.code == VaultFailureCode.INVALID_INPUT) {
                        "no-PIN failure=${blocked?.code}"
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
                        prepared.finishWithPasscode(changed, lifetime, ticket).fill(0)
                    }
                    step = "selected-read-fresh-reauth-grant"
                    check(successfulReauthorizationGrants == grantsBefore + 1) {
                        val failure = afterMaterialRead.exceptionOrNull()
                        "grant delta=${successfulReauthorizationGrants - grantsBefore}, failure=${failure?.javaClass?.simpleName}, code=${(failure as? VaultFailure)?.code}"
                    }
                    step = "selected-read-command-5-material"
                    check(successfulSelectedPayloadReads == readsBefore + 1) {
                        "selected-read delta=${successfulSelectedPayloadReads - readsBefore}, failure=${afterMaterialRead.exceptionOrNull()?.javaClass?.simpleName}"
                    }
                } finally {
                    lifetime.cancel(ticket)
                    prepared.close()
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
                WalletNative.call(7, empty(), writer.snapshot().document!!).use { hint ->
                    check(hint.outcome == 0 && hint.extra.single() == 0.toByte())
                }
                check(Files.isRegularFile(writer.directory.resolve("wallets.bin")))
                check(Files.isRegularFile(writer.directory.resolve("root.bin")))
            }
            record("production-recovery-entry-locks-selected-wallet-before-addition") {
                val additionDraft = draft()
                try {
                    check(finishCreation(additionDraft).isSuccess)
                } finally {
                    additionDraft.fill(0)
                }
                WalletNative.call(13).use { selected ->
                    check(selected.outcome == 0)
                }
                val activity = startActivitySync(
                    Intent(
                        targetContext,
                        E2EMainActivity::class.java
                    ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                ) as E2EMainActivity
                try {
                    runOnMainSync {
                        activity.presentRecovery(
                            AndroidRecoverySession.Mode.RESTORE,
                            AndroidVaultProfile.TEE
                        ) {}
                    }
                    WalletNative.call(13).use { selected ->
                        check(selected.outcome == 6)
                    }
                } finally {
                    runOnMainSync { activity.finish() }
                    waitForIdleSync()
                    awaitCondition("native-flow-recovery-activity-destroyed") {
                        activity.isDestroyed
                    }
                }
            }
            record("production-corrupt-counter-recovers-to-durable-maximum-delay") {
                val originalDocument = writer.document()!!.copyOf()
                Files.write(writer.directory.resolve("attempts.bin"), byteArrayOf(1, 2, 3))
                val delayed = delayedAction(1, first)
                check(delayed.first == 4 && delayed.second == 3_600_000L)
                check(Files.size(writer.directory.resolve("attempts.bin")) == 128L)
                check(originalDocument.contentEquals(writer.document()))
                originalDocument.fill(0)
            }
        } finally {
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
                    .putExtra("vaultMultiWalletStoreMode", true)
                    .putExtra("vaultE2ERootNamespace", fixtureNamespace)
            ) as E2EMainActivity
            val fixtureRoot = activity.testRoot
            try {
                step = "coordinator-submit-first-wallet"
                runOnMainSync { activity.beginRestore() }
                repeat(24) { position ->
                    runOnMainSync {
                        val input = descendants(activity.window.decorView)
                            .filterIsInstance<EditText>()
                            .single { it.id == R.id.vault_native_recovery_word_input }
                        val word = if (position == 23) "art" else "abandon"
                        input.setText(word)
                        input.setSelection(word.length)
                        input.onEditorAction(android.view.inputmethod.EditorInfo.IME_ACTION_NEXT)
                    }
                    waitForIdleSync()
                }
                awaitCondition("coordinator-restore-review") {
                    descendants(activity.window.decorView).filterIsInstance<Button>().any {
                        it.isShown && it.id == R.id.vault_native_recovery_primary
                    }
                }
                runOnMainSync {
                    val action = descendants(activity.window.decorView).filterIsInstance<Button>()
                        .single { it.isShown && it.id == R.id.vault_native_recovery_primary }
                    check(action.performClick())
                }
                listOf(R.string.native_wallet_set, R.string.native_wallet_confirm).forEach { title ->
                    awaitCondition("coordinator-passcode-$title") {
                        descendants(activity.window.decorView)
                            .filterIsInstance<WalletPasscodeOverlay>()
                            .singleOrNull { it.isShown }
                            ?.let { overlay ->
                                descendants(overlay).filterIsInstance<android.widget.TextView>().any {
                                    it.text.toString() == activity.getString(title)
                                }
                            } == true
                    }
                    runOnMainSync {
                        val overlay = descendants(activity.window.decorView)
                            .filterIsInstance<WalletPasscodeOverlay>()
                            .single { it.isShown }
                        val keys = descendants(overlay).filterIsInstance<Button>()
                            .filter { it.isShown && it.isEnabled }
                        listOf(0, 1, 2, 3, 4, 5).forEach { digit ->
                            check(keys.single { it.text.toString() == digit.toString() }.performClick())
                        }
                    }
                    waitForIdleSync()
                }
                awaitCondition("coordinator-first-wallet-completion") {
                    activity.recoveryResult != null && !activity.nativeVault.isBusy &&
                            descendants(activity.window.decorView).none {
                                it is AndroidRecoveryOverlay || it is WalletPasscodeOverlay
                            }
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
                    check(descendants(activity.window.decorView).none { it is WalletPasscodeOverlay })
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

        fun install(): VaultWrappingKey = current ?: wrappingKey().also { current = it }

        override fun contains(): Boolean = current != null

        override fun generate(profile: AndroidVaultProfile): VaultWrappingKey {
            check(current == null)
            return wrappingKey(profile).also { current = it }
        }

        override fun load(): VaultWrappingKey = checkNotNull(current)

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

    private fun keypad() {
        step = "native-keypad"
        val activity = startActivitySync(
            Intent(
                targetContext,
                E2EMainActivity::class.java
            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        )
        try {
            for (compact in listOf(false, true)) for (dark in listOf(false, true)) {
                runOnMainSync {
                    val configuration =
                        android.content.res.Configuration(activity.resources.configuration)
                    configuration.fontScale = if (compact) 2f else 1f
                    @Suppress("DEPRECATION")
                    activity.resources.updateConfiguration(
                        configuration,
                        activity.resources.displayMetrics
                    )
                    AppAppearance.write(
                        activity,
                        if (dark) AppAppearance.Theme.DARK else AppAppearance.Theme.LIGHT
                    )
                    val parent = activity.findViewById<ViewGroup>(android.R.id.content)
                    val density = activity.resources.displayMetrics.density
                    val width = ((if (compact) 320 else 390) * density).toInt()

                    val height = ((if (compact) 740 else 844) * density).toInt()
                    val profile =
                        "${if (compact) "320-200" else "390"}-${if (dark) "dark" else "light"}"

                    fun capture(view: WalletPasscodeOverlay, name: String) {
                        NativeEntryMotion.cancel(view)
                        view.measure(
                            View.MeasureSpec.makeMeasureSpec(
                                width,
                                View.MeasureSpec.EXACTLY
                            ), View.MeasureSpec.makeMeasureSpec(height, View.MeasureSpec.EXACTLY)
                        )
                        view.layout(0, 0, width, height)
                        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                        view.draw(Canvas(bitmap))
                        java.io.File(location, "$name-$profile.png")
                            .outputStream().use {
                                bitmap.compress(
                                    Bitmap.CompressFormat.PNG,
                                    100,
                                    it
                                )
                            }
                        bitmap.recycle()
                    }

                    fun screen(purpose: WalletPasscodePurpose) =
                        WalletPasscodeOverlay(activity, purpose,
                            { pin, done ->
                                check(pin.size == 6)
                                done(Result.success(ByteArray(0)))
                            },
                            { done -> done(Result.success(Unit)) }, {}, "Public fixture",
                            if (purpose == WalletPasscodePurpose.UNLOCK) {
                                { result -> check(result.isSuccess) }
                            } else null,
                        ).also { it.present(parent) }

                    val set = screen(WalletPasscodePurpose.SET)
                    capture(set, "set")
                    val buttons = descendants(set).filterIsInstance<Button>()
                    for (digit in 1..6) buttons.single { it.text == digit.toString() }
                        .performClick()
                    capture(set, "confirm")
                    set.close()
                    val unlock = screen(WalletPasscodePurpose.UNLOCK)
                    capture(unlock, "unlock")
                    val footer = descendants(unlock).filterIsInstance<Button>().single {
                        it.text == activity.getString(R.string.native_wallet_create_or_restore)
                    }
                    check(footer.lineCount in 1..2)
                    repeat(footer.lineCount) { line ->
                        check(footer.layout.getEllipsisCount(line) == 0)
                    }
                    check(
                        footer.layout.getLineBottom(footer.lineCount - 1) <=
                            footer.height - footer.compoundPaddingBottom
                    )
                    check(footer.bottom <= unlock.height)
                    unlock.showFeedback(VaultFailure(VaultFailureCode.PASSCODE_MISMATCH))
                    capture(
                        unlock,
                        "no-match"
                    )
                    unlock.showFeedback(
                        VaultFailure(
                            VaultFailureCode.PASSCODE_DELAYED,
                            waitMs = 30000
                        )
                    )
                    capture(unlock, "wait")
                    unlock.close()
                    val remove = screen(WalletPasscodePurpose.DELETE)
                    capture(
                        remove,
                        "delete"
                    )
                    remove.close()
                    record("native-keypad-$profile") {}
                }
                waitForIdleSync()
            }
        } finally {
            runOnMainSync { activity.finish() }
        }
    }
}
