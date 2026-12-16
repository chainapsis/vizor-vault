package com.keplr.vizor.vault

import android.content.Context
import android.os.SystemClock
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicBoolean
import javax.crypto.Cipher

/** Distinct encrypted root record, not an 80-byte seed envelope. */
internal class WalletRootEnvelope(
    val profile: AndroidVaultProfile,
    val iv: ByteArray,
    val ciphertext: ByteArray
) : AutoCloseable {
    fun encode(): ByteArray =
        ByteBuffer.allocate(103).put(MAGIC).putShort(1).put(profile.tag).put(iv).put(ciphertext)
            .array()

    override fun close() {
        iv.fill(0)
        ciphertext.fill(0)
    }

    companion object {
        private val MAGIC = "VVROOT01".encodeToByteArray()
        fun aad(profile: AndroidVaultProfile): ByteArray = MAGIC + byteArrayOf(
            0,
            1,
            profile.tag
        ) + "vault.multi-wallet.root.v1".encodeToByteArray()

        fun parse(bytes: ByteArray): WalletRootEnvelope {
            if (bytes.size != 103 || !bytes.copyOfRange(0, 8)
                    .contentEquals(MAGIC) || bytes[8] != 0.toByte() || bytes[9] != 1.toByte()
            ) throw VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
            return WalletRootEnvelope(
                AndroidVaultProfile.fromTag(bytes[10]),
                bytes.copyOfRange(11, 23),
                bytes.copyOfRange(23, 103)
            )
        }
    }
}

internal fun walletRefusal(reply: WalletReply): VaultFailure = when (reply.outcome) {
    1 -> VaultFailure(VaultFailureCode.PASSCODE_MISMATCH, waitMs = reply.waitMs)
    2 -> VaultFailure(VaultFailureCode.PASSCODE_UNAVAILABLE)
    3 -> VaultFailure(VaultFailureCode.WALLET_FULL)
    4 -> VaultFailure(VaultFailureCode.PASSCODE_DELAYED, waitMs = reply.waitMs)
    6 -> VaultFailure(VaultFailureCode.CANCELLED)
    7 -> VaultFailure(VaultFailureCode.BUSY)
    8 -> VaultFailure(VaultFailureCode.INVALID_INPUT)
    else -> VaultFailure(VaultFailureCode.STORAGE)
}

private const val WALLET_OPERATION_DEADLINE_MS = 120_000L

/**
 * Transfers the exact selected-wallet action into Rust's post-lock setup
 * permission. A pending reply only polls the drain started by this call.
 */
internal fun WalletNativeClient.beginAdditionTransfer(
    current: () -> Boolean,
    now: () -> Long = SystemClock::elapsedRealtime,
    pause: (Long) -> Unit = Thread::sleep,
) {
    val deadline = now() + WALLET_OPERATION_DEADLINE_MS
    while (true) {
        if (!current()) throw VaultFailure(VaultFailureCode.CANCELLED)
        call(17).use { reply ->
            when (reply.outcome) {
                0 -> return
                7 -> if (now() >= deadline) throw VaultFailure(VaultFailureCode.STORAGE)
                else -> throw walletRefusal(reply)
            }
        }
        pause(10)
    }
}

/** Claims the one pending Rust permission for the first occupied recovery entry. */
internal fun WalletNativeClient.claimAdditionRecovery(): ByteArray {
    call(18).use { reply ->
        if (reply.outcome != 0) throw walletRefusal(reply)
        if (reply.extra.size != 8) throw VaultFailure(VaultFailureCode.STORAGE)
        return reply.extra.copyOf()
    }
}

/** Finishes generic Lock without allowing a stale owner to reach a successor. */
internal fun WalletNativeClient.lockUntilSettled(
    current: () -> Boolean = { true },
    now: () -> Long = SystemClock::elapsedRealtime,
    pause: (Long) -> Unit = Thread::sleep,
) {
    val deadline = now() + WALLET_OPERATION_DEADLINE_MS
    while (true) {
        if (!current()) throw VaultFailure(VaultFailureCode.CANCELLED)
        if (lock()) return
        if (now() >= deadline) throw VaultFailure(VaultFailureCode.STORAGE)
        pause(10)
    }
}

/**
 * Wrong PIN or password entries reported by successful checks and not yet written. The count
 * lives in process memory only, outside any Activity, until the standard vault's log is
 * reachable; later reports add to it, saturating at 255.
 */
internal object ClearedFailureReports {
    @Volatile var listener: (() -> Unit)? = null
    private var pending = 0
    fun publish(count: Int) {
        synchronized(this) { pending = minOf(255, pending + count) }
        runCatching { listener?.invoke() }
    }
    @Synchronized fun pending(): Int = pending
    @Synchronized fun take(): Int = pending.also { pending = 0 }
    /** Puts back a taken count whose write did not happen, without asking for another write. */
    @Synchronized fun restore(count: Int) { pending = minOf(255, pending + count) }
}

/** Root fetch stays per-operation and hardware-bound. Wallet PIN checks remain native. */
internal class AndroidMultiWalletStore(
    context: Context,
    owner: AndroidVaultStorageGate.Owner,
    keys: MultiWalletRootKeys = SystemVaultKeys(ROOT_ALIAS),
    files: AndroidWalletFiles = filesForApp(context),
    native: VaultNativeAccess = DirectVaultNativeAccess,
    wallet: WalletNativeClient = WalletNative,
    clock: () -> ByteArray = { wallet.clock(context) },
    selectionAdmission: SessionSelection = AndroidSessionSelection.process,
    retireBiometricEnrollment: (WalletCredentialBinding) -> Unit = {
        AndroidVaultBiometrics.disable(context, it.walletId)
    },
    clearedFailures: (Int) -> Unit = ClearedFailureReports::publish,
) : MultiWalletOperations(
    context, owner, keys, files, native, wallet, clock, selectionAdmission,
    retireBiometricEnrollment, clearedFailures,
) {
    private fun ensureDocument(
        root: ByteArray,
        lifetime: AndroidVaultLifetime,
        ticket: AndroidVaultLifetime.Ticket
    ) {
        val snapshot = files.snapshot()
        if (snapshot.document != null) {
            return
        }
        val id = root.copyOfRange(16, 32)
        try {
            // Authenticate the existing root before completing an interrupted setup.
            reconcileAuthenticated(root, snapshot)
            files.confirmRootIfPrepared(id)
            wallet.call(1, root).use { empty ->
                if (empty.outcome != 0) throw walletRefusal(empty)
                lifetime.commit(ticket) {
                    if (!owner.isCurrent) throw VaultFailure(VaultFailureCode.CANCELLED)
                    files.createDocument(empty.document, id)
                }
            }
        } finally {
            id.fill(0)
        }
    }

    private fun perform(
        root: ByteArray,
        kind: Int,
        pin: ByteArray,
        authorization: ByteArray,
        lifetime: AndroidVaultLifetime,
        ticket: AndroidVaultLifetime.Ticket,
        interactiveSetup: Boolean = false,
        afterDocumentCommit: () -> Unit = {}
    ): WalletReply {
        var documentChanged = false
        try {
            lifetime.requireActive(ticket)
            val initial = files.snapshot()
            val document = initial.document ?: throw VaultFailure(VaultFailureCode.CUSTODY_MISSING)
            reconcileAuthenticated(root, initial)
            wallet.call(
                2,
                root,
                document,
                initial.counter ?: ByteArray(0),
                ByteArray(0),
                ByteArray(0),
                clock(),
                authorization,
                if (interactiveSetup) byteArrayOf(6, 1) else byteArrayOf(kind.toByte()),
            ).use { reserved ->
                if (reserved.outcome != 0) {
                    if (reserved.counter.isNotEmpty()) {
                        lifetime.commit(ticket) {
                            files.checkpoint(initial, reserved.counter) {
                                owner.isCurrent && lifetime.isActive(ticket)
                            }
                        }
                    }
                    throw walletRefusal(reserved)
                }
                var finished = false
                try {
                    val checkpoint = if (reserved.counter.isEmpty()) {
                        throw VaultFailure(VaultFailureCode.STORAGE)
                    } else {
                        lifetime.commit(ticket) {
                            files.checkpoint(initial, reserved.counter) {
                                owner.isCurrent && lifetime.isActive(ticket)
                            }
                        }
                    }
                    lifetime.requireActive(ticket)
                    wallet.call(
                        3,
                        root,
                        document,
                        checkpoint.counter ?: ByteArray(0),
                        pin,
                        ByteArray(0),
                        clock(),
                        reserved.token,
                    ).use { prepared ->
                        if (prepared.outcome != 7) {
                            throw walletRefusal(prepared)
                        }
                        val stored = lifetime.commit(ticket) {
                            val changesDocument = !prepared.document.contentEquals(checkpoint.document)
                            files.commit(
                                checkpoint,
                                prepared.document,
                                prepared.counter
                            ) { owner.isCurrent && lifetime.isActive(ticket) }.also {
                                documentChanged = changesDocument
                                if (changesDocument) afterDocumentCommit()
                            }
                        }
                        val result = acknowledge(prepared.token, stored, lifetime, ticket)
                        if (documentChanged && result.outcome != 0) {
                            result.close()
                            throw VaultFailure(VaultFailureCode.STORAGE)
                        }
                        finished = true
                        return result
                    }
                } finally {
                    if (!finished && !cancelPreparedMutation(reserved.token, document)) {
                        throw VaultFailure(VaultFailureCode.STORAGE)
                    }
                }
            }
        } catch (error: Exception) {
            if (documentChanged || files.hasCustodyUncertainty()) {
                files.latchUncertainty()
                wallet.lock()
                throw VaultFailure(VaultFailureCode.STORAGE)
            }
            throw error
        }
    }

    override fun prepareCreation(
        profile: AndroidVaultProfile,
        passcode: ByteArray
    ): VaultProtectedCreation {
        if (walletCredentialMethod(passcode) == null) throw VaultFailure(
            VaultFailureCode.INVALID_INPUT
        )
        val use = acquireUse()
        try {
            val root = files.rootRecord()
            if (root != null) {
                val (cipher, envelope) = prepareRootRead(root)
                return Creation(cipher, envelope.profile, envelope, null, null, passcode.copyOf(), use)
            }
            if (files.pendingRootPreparation()) {
                // This journal precedes key generation, so a retry may remove
                // its interrupted setup key before removing the journal.
                if (keys.contains()) {
                    requirePendingSetupKey(keys)
                    keys.deleteFixed()
                }
                keys.requireAbsent()
                files.clearPrepareOnly(false)
            }
            keys.requireAbsent()
            files.reconcileEmpty()
            val generated = wallet.call(0)
            try {
                if (generated.outcome != 0 || generated.extra.size != 64) throw walletRefusal(
                    generated
                )
                val storeId = generated.extra.copyOfRange(16, 32)
                try {
                    files.prepareRoot(storeId)
                } finally {
                    storeId.fill(0)
                }
                val key = keys.generate(profile)
                if (!WalletRootKeyAdmission.accepts(profile, key.observation)) throw VaultFailure(
                    VaultFailureCode.UNAVAILABLE
                )
                val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                    .apply { init(Cipher.ENCRYPT_MODE, key.key) }
                return Creation(cipher, profile, null, generated, key, passcode.copyOf(), use)
            } catch (failure: Exception) {
                generated.close()
                throw failure
            }
        } catch (failure: Exception) {
            use.close()
            throw failure
        }
    }

    override fun prepareAuthorizedCreation(authorization: ByteArray): VaultProtectedCreation {
        val use = acquireUse()
        try {
            val (cipher, envelope) = prepareRootRead()
            return Creation(
                cipher, envelope.profile, envelope, null, null,
                ByteArray(0), use, authorization.copyOf(),
            )
        } catch (failure: Exception) {
            use.close()
            throw failure
        }
    }

    private inner class Creation(
        override val cipher: Cipher,
        private val profile: AndroidVaultProfile,
        private val envelope: WalletRootEnvelope?,
        private val generated: WalletReply?,
        private val generatedKey: VaultWrappingKey?,
        private val pin: ByteArray,
        private val use: AndroidVaultStorageGate.Use,
        private val authorization: ByteArray? = null,
    ) : VaultProtectedCreation {
        override val commitsViewing = true
        private val consumed = AtomicBoolean(false)
        private val published = AtomicBoolean(false)
        private val retryable = AtomicBoolean(false)
        private var setupBiometric: AndroidVaultBiometrics.PendingEnrollment? = null
        private var setupBiometricBound = false
        override val durableMutation get() = published.get()
        override val retryableFailure get() = retryable.get()
        override fun attachSetupBiometric(enrollment: AndroidVaultBiometrics.PendingEnrollment) {
            if (setupBiometric != null && setupBiometric !== enrollment) {
                throw VaultFailure(VaultFailureCode.CANCELLED)
            }
            setupBiometric = enrollment
        }
        override fun confirmAndPersist(
            authenticated: Cipher?,
            token: ByteArray,
            answers: ByteArray,
            lifetime: AndroidVaultLifetime,
            ticket: AndroidVaultLifetime.Ticket,
            viewingToken: ByteArray?
        ): ByteArray =
            finish(authenticated, lifetime, ticket, viewingToken, false, token, answers)

        override fun completeRestoreAndPersist(
            authenticated: Cipher?,
            token: ByteArray,

            lifetime: AndroidVaultLifetime,
            ticket: AndroidVaultLifetime.Ticket,
            viewingToken: ByteArray?
        ): ByteArray =
            finish(authenticated, lifetime, ticket, viewingToken, true, token, ByteArray(0))

        override fun authorizeSetupPIN(
            lifetime: AndroidVaultLifetime,
            ticket: AndroidVaultLifetime.Ticket,
        ): ByteArray {
            if (!consumed.compareAndSet(false, true)) throw VaultFailure(VaultFailureCode.CANCELLED)
            lifetime.requireActive(ticket)
            val root = openRoot(null, lifetime, ticket)
            try {
                ensureDocument(root, lifetime, ticket)
                perform(root, 6, pin, ByteArray(0), lifetime, ticket, interactiveSetup = true).use {
                    if (it.outcome != 0) throw walletRefusal(it)
                    return it.token.copyOf()
                }
            } finally {
                root.fill(0)
                pin.fill(0)
            }
        }

        private fun openRoot(
            authenticated: Cipher?,
            lifetime: AndroidVaultLifetime,
            ticket: AndroidVaultLifetime.Ticket,
        ): ByteArray {
            return if (envelope != null) {
                rootAfterKeyAccess(authenticated, cipher, envelope)
            } else {
                val value = generated?.extra ?: throw VaultFailure(VaultFailureCode.NATIVE)
                cipher.updateAAD(WalletRootEnvelope.aad(profile))
                val encrypted = cipher.doFinal(value)
                try {
                    WalletRootEnvelope(
                        profile,
                        cipher.iv.copyOf(),
                        encrypted.copyOf()
                    ).use { wrapped ->
                        val record = wrapped.encode()
                        try {
                            lifetime.commit(ticket) {
                                files.createRootRecord(record)
                                val storeId = value.copyOfRange(16, 32)
                                try {
                                    files.finishRoot(storeId)
                                } finally {
                                    storeId.fill(0)
                                }
                            }
                        } finally {
                            record.fill(0)
                        }
                    }
                } finally {
                    encrypted.fill(0)
                }
                value.copyOf()
            }
        }

        private fun finish(
            authenticated: Cipher?,
            lifetime: AndroidVaultLifetime,
            ticket: AndroidVaultLifetime.Ticket,
            viewingToken: ByteArray?,
            restored: Boolean,
            draftToken: ByteArray,
            answers: ByteArray,

        ): ByteArray {
            if (!consumed.compareAndSet(false, true)) throw VaultFailure(VaultFailureCode.CANCELLED)
            retryable.set(false)
            var root: ByteArray? = null
            var completed = false
            try {
                lifetime.requireActive(ticket)
                root = openRoot(authenticated, lifetime, ticket)
                ensureDocument(root, lifetime, ticket)
                val checked = authorization ?: perform(
                    root, 6, pin, ByteArray(0), lifetime, ticket,
                ).use {
                    if (it.outcome != 0) throw walletRefusal(it)
                    it.token.copyOf()
                }
                try {
                    val snapshot = files.snapshot()
                    wallet.call(
                        14,
                        root,
                        snapshot.document ?: ByteArray(0),
                        snapshot.counter ?: ByteArray(0),
                        answers,
                        draftToken,
                        ByteArray(0),
                        checked,
                        VaultSetupMonth.setupCommand(if (restored) 2 else 1, VaultSetupMonth.local()),
                    ).use { prepared ->
                        if (prepared.outcome != 7) {
                            throw walletRefusal(prepared)
                        }
                        var acknowledged = false
                        try {
                            if (setupBiometric != null) {
                                val binding = WalletCredentialBinding.parse(prepared.extra)
                                    ?: throw VaultFailure(VaultFailureCode.BINDING_MISMATCH)
                                binding.use { setupBiometric?.bind(it) }
                                setupBiometricBound = true
                            }
                            val stored = lifetime.commit(ticket) {
                                files.commit(
                                    snapshot,
                                    prepared.document,
                                    prepared.counter
                                ) {
                                    owner.isCurrent && lifetime.isActive(ticket)
                                }.also { published.set(true) }
                            }
                            acknowledge(prepared.token, stored, lifetime, ticket).use {
                                if (it.outcome != 0) {
                                    throw walletRefusal(it)
                                }
                            }
                            acknowledged = true
                            setupBiometric?.commit()
                            setupBiometricBound = false
                        } finally {
                            if (!acknowledged && !cancelPreparedMutation(
                                    prepared.token,
                                    snapshot.document ?: ByteArray(0)
                                )
                            ) {
                                throw VaultFailure(VaultFailureCode.STORAGE)
                            }
                        }
                    }
                } finally {
                    try {
                        if (!wallet.cancel(checked)) throw VaultFailure(VaultFailureCode.STORAGE)
                    } finally { checked.fill(0) }
                }
                completed = true
                pin.fill(0)
                return ByteArray(0)
            } catch (failure: Exception) {
                if (published.get() || files.hasCustodyUncertainty()) {
                    files.latchUncertainty()
                    wallet.lock()
                    throw VaultFailure(VaultFailureCode.STORAGE)
                }
                retryable.set(true)
                consumed.set(false)
                throw failure
            } finally {
                root?.fill(0)
                if (completed) {
                    pin.fill(0)
                }
                viewingToken?.fill(0)
            }
        }

        override fun close() {
            pin.fill(0)
            authorization?.fill(0)
            var clean = true
            val enrollment = setupBiometric.also { setupBiometric = null }
            if (setupBiometricBound && (published.get() || files.hasCustodyUncertainty())) {
                // The wallet may survive restart. Keep its required factor even
                // when native publication/ACK could not be confirmed.
                use.block()
                if (runCatching { enrollment?.commit() }.isFailure) clean = false
            } else if (runCatching { enrollment?.close() }.isFailure) clean = false
            if (runCatching { envelope?.close() }.isFailure) clean = false
            if (runCatching { generated?.close() }.isFailure) clean = false
            if (runCatching {
                if (generatedKey != null && files.rootRecord() == null && files.snapshot().document == null) {
                    keys.deleteCreated(generatedKey)
                    files.clearPrepareOnly(false)
                }
            }.isFailure) clean = false
            if (!clean) {
                use.block()
                use.close()
                throw VaultFailure(VaultFailureCode.STORAGE)
            }
            use.close()
        }
    }

    companion object {
        const val ROOT_ALIAS = "com.keplr.vizor.vault.multi-wallet.root.v1"
        fun filesForApp(context: Context) =
            AndroidWalletFiles(context.noBackupFilesDir.toPath().resolve("vault-root-v1"))

        fun inventory(context: Context): AndroidVaultInventory = inventory(
            AndroidVaultStorageGate.process,
            filesForApp(context),
            SystemVaultKeys(ROOT_ALIAS),
            WalletNative,
        )

        fun inventoryForOwner(
            context: Context,
            owner: AndroidVaultStorageGate.Owner,
        ): AndroidVaultInventory = inventoryForOwner(
            owner,
            filesForApp(context),
            SystemVaultKeys(ROOT_ALIAS),
            WalletNative,
        )

        fun capacityReached(context: Context): Boolean = capacityReached(
            AndroidVaultStorageGate.process,
            filesForApp(context),
            WalletNative,
        )

        fun capacityReachedForOwner(
            context: Context,
            owner: AndroidVaultStorageGate.Owner,
        ): Boolean = capacityReachedForOwner(owner, filesForApp(context), WalletNative)

        fun renewAdditionRecovery(context: Context, owner: AndroidVaultStorageGate.Owner, attempt: ByteArray) {
            owner.acquireUse().use {
                val document = filesForApp(context).document() ?: throw VaultFailure(VaultFailureCode.STORAGE)
                try {
                    WalletNative.call(26, ByteArray(0), document, ByteArray(0), ByteArray(0),
                        ByteArray(0), ByteArray(0), attempt).use { reply ->
                        if (reply.outcome != 0) throw walletRefusal(reply)
                    }
                } finally { document.fill(0) }
            }
        }

        internal fun capacityReached(
            gate: AndroidVaultStorageGate,
            files: AndroidWalletFiles,
            wallet: WalletNativeClient,
        ): Boolean = gate.acquireObservation().use {
            capacityReached(files, wallet)
        }

        internal fun capacityReachedForOwner(
            owner: AndroidVaultStorageGate.Owner,
            files: AndroidWalletFiles,
            wallet: WalletNativeClient,
        ): Boolean = owner.acquireUse().use {
            capacityReached(files, wallet)
        }

        private fun capacityReached(
            files: AndroidWalletFiles,
            wallet: WalletNativeClient,
        ): Boolean {
            val document = files.document() ?: return false
            return try {
                wallet.call(16, ByteArray(0), document).use { hint ->
                    if (hint.outcome != 0 || hint.extra.size != 1 ||
                        hint.extra[0] !in 0.toByte()..1.toByte()
                    ) throw VaultFailure(VaultFailureCode.CORRUPT)
                    hint.extra[0] == 1.toByte()
                }
            } finally {
                document.fill(0)
            }
        }

        internal fun inventory(
            gate: AndroidVaultStorageGate,
            files: AndroidWalletFiles,
            keys: MultiWalletRootKeys,
            wallet: WalletNativeClient,
        ): AndroidVaultInventory = try {
            gate.acquireObservation().use {
                inspectInventory(files, keys, wallet)
            }
        } catch (_: Exception) {
            AndroidVaultInventory(VaultInventoryState.UNAVAILABLE)
        }

        internal fun inventoryForOwner(
            owner: AndroidVaultStorageGate.Owner,
            files: AndroidWalletFiles,
            keys: MultiWalletRootKeys,
            wallet: WalletNativeClient,
        ): AndroidVaultInventory = try {
            owner.acquireUse().use {
                inspectInventory(files, keys, wallet)
            }
        } catch (_: Exception) {
            AndroidVaultInventory(VaultInventoryState.UNAVAILABLE)
        }

        private fun requirePendingSetupKey(keys: MultiWalletRootKeys) {
            val observation = keys.observationForInventory(
                AndroidVaultStorageForm.bound(AndroidVaultProfile.TEE, VaultNetwork.MAINNET),
            )
            if (AndroidVaultProfile.entries.none { WalletRootKeyAdmission.accepts(it, observation) }) {
                throw VaultFailure(VaultFailureCode.UNAVAILABLE)
            }
        }

        private fun inspectInventory(
            files: AndroidWalletFiles,
            keys: MultiWalletRootKeys,
            wallet: WalletNativeClient,
        ): AndroidVaultInventory {
            return try {
                files.removeAbandonedTemporaries()
                val root = files.rootRecord()
                if (root == null) {
                    val pending = files.pendingRootPreparation()
                    if (!pending) keys.requireAbsent()
                    else if (keys.contains()) requirePendingSetupKey(keys)
                    return AndroidVaultInventory(VaultInventoryState.EMPTY)
                }
                val envelope = try {
                    WalletRootEnvelope.parse(root)
                } finally {
                    root.fill(0)
                }
                envelope.use {
                    val observation = keys.observationForInventory(
                        AndroidVaultStorageForm.bound(it.profile, VaultNetwork.MAINNET)
                    )
                    if (!WalletRootKeyAdmission.accepts(it.profile, observation)) {
                        throw VaultFailure(VaultFailureCode.UNAVAILABLE)
                    }
                    val document = files.document() ?: return AndroidVaultInventory(VaultInventoryState.EMPTY)
                    try {
                        wallet.call(7, ByteArray(0), document).use { hint ->
                            if (hint.outcome != 0 || hint.extra.size != 1 ||
                                hint.extra[0] !in 0.toByte()..1.toByte()
                            ) throw VaultFailure(VaultFailureCode.CORRUPT)
                            if (hint.extra[0] == 0.toByte()) {
                                AndroidVaultInventory(VaultInventoryState.EMPTY)
                            } else {
                                AndroidVaultInventory(VaultInventoryState.LOCKED, envelope.profile, true)
                            }
                        }
                    } finally {
                        document.fill(0)
                    }
                }
            } catch (failure: Exception) {
                AndroidVaultInventory(when ((failure as? VaultFailure)?.code) {
                    VaultFailureCode.CORRUPT, VaultFailureCode.CUSTODY_CORRUPT -> VaultInventoryState.CORRUPT
                    VaultFailureCode.MISSING, VaultFailureCode.CUSTODY_MISSING -> VaultInventoryState.MISSING
                    else -> VaultInventoryState.UNAVAILABLE
                })
            }
        }
    }
}
