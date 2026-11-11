package com.chainapsis.seal

import android.app.Activity
import android.app.Instrumentation
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Bundle
import android.os.Build
import android.security.keystore.KeyProperties
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.FrameLayout
import java.nio.ByteBuffer
import org.json.JSONArray
import org.json.JSONObject
import java.nio.file.Files
import javax.crypto.Cipher
import javax.crypto.spec.SecretKeySpec

/** Test APK only: actual Rust/JNI and Android ciphertext writer with public BIP39
 * fixtures. Root lives only in this test's RAM. No Keystore/auth bypass in product. */
class MultiWalletInstrumentation : Instrumentation() {
    private val rows = JSONArray()
    private var step = "start"
    private lateinit var location: java.io.File
    private fun record(name: String, body: () -> Unit) {
        step = name
        body()
        rows.put(JSONObject().put("name", name).put("pass", true))
    }

    override fun onCreate(arguments: Bundle?) {
        super.onCreate(arguments)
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
            nativeFlow()
            coordinatorFreshRoot()
            keypad()
            val report =
                JSONObject().put("schema", "vault.native.multi-wallet.phase3.v1").put("rows", rows)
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
    private fun nativeFlow() {
        check(WalletNative.lock())
        val directory = location.toPath().resolve("ciphertext")
        var failDraftCommit = true
        var stagingDraft = false
        val writer = AndroidWalletFiles(directory, stage = { stage ->
            if (stagingDraft && failDraftCommit && stage == WalletWriteStage.WRITTEN) {
                failDraftCommit = false
                stagingDraft = false
                throw java.io.IOException("injected command14 precommit failure")
            }
        })
        val keys = InstrumentationRootKeys()
        var exactOldDocumentCancelProofs = 0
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
                return reply
            }

            override fun clock(context: android.content.Context): ByteArray =
                WalletNative.clock(context)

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

        fun action(
            kind: Int,
            pin: ByteArray,
            authorization: ByteArray = empty()
        ): Pair<Int, ByteArray> {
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
                source.long
                val token = ByteArray(32).also(source::get)
                return outcome to token
            } finally {
                packet.fill(0)
            }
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
            val activity = startActivitySync(
                Intent(targetContext, E2EMainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra("vaultMultiWalletStoreMode", true)
            ) as E2EMainActivity
            runOnMainSync {
                activity.presentRecovery(
                    AndroidRecoverySession.Mode.RESTORE,
                    AndroidVaultProfile.STRONGBOX,
                ) {}
            }
            val words = ByteArray(48).also { it[47] = 102 }
            val draftPacket = try {
                NativeBridge.vaultRestore(words)
            } finally {
                words.fill(0)
            }
            val draft = try {
                check(draftPacket.size == 36 && ByteBuffer.wrap(draftPacket).int == 0)
                draftPacket.copyOfRange(4, 36)
            } finally {
                draftPacket.fill(0)
            }
            val pin = byteArrayOf(48, 49, 50, 51, 52, 53)
            var completion: Result<ByteArray?>? = null
            try {
                step = "coordinator-submit-first-wallet"
                runOnMainSync {
                    check(
                        activity.nativeVault.completeRestoredDraft(
                            AndroidVaultProfile.STRONGBOX,
                            pin,
                            draft,
                            android.os.SystemClock.elapsedRealtime() + 300_000,
                            { _, retry -> retry() },
                        ) { completion = it }
                    )
                }
                awaitCondition("coordinator-auth-prompt-or-terminal") {
                    activity.testAuth.dialog?.isShowing == true || completion != null
                }
                completion?.getOrThrow()
                runOnMainSync {
                    activity.testAuth.dialog
                        ?.getButton(android.content.DialogInterface.BUTTON_POSITIVE)
                        ?.performClick()
                }
                awaitCondition("coordinator-first-wallet-completion") { completion != null }
                val outcome = checkNotNull(completion)
                outcome.getOrThrow()?.fill(0)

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
                val directory = activity.testRoot.resolve("multi-wallet")
                check(Files.isRegularFile(directory.resolve("root.bin")))
                check(Files.isRegularFile(directory.resolve("wallets.bin")))
                check(Files.isRegularFile(directory.resolve("attempts.bin")))
                check(activity.inspectNativeInventory().state == VaultInventoryState.LOCKED)
            } finally {
                pin.fill(0)
                draft.fill(0)
                runOnMainSync { activity.finish() }
                waitForIdleSync()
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
                authenticationRequired = true,
                authenticationTypes = AndroidVaultPolicy.AUTHENTICATION_TYPES,
                authenticationValiditySeconds = 0,
                hardwareAuthentication = true,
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
