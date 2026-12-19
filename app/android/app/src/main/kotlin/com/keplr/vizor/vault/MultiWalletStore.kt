package com.keplr.vizor.vault

import android.content.Context
import java.util.concurrent.atomic.AtomicBoolean
import javax.crypto.Cipher

/** Root fetch stays per-operation and hardware-bound. Wallet PIN checks remain native. */
internal class AndroidMultiWalletStore(
    context: Context,
    owner: AndroidVaultStorageGate.Owner,
    keys: MultiWalletRootKeys = SystemVaultKeys(ROOT_ALIAS),
    native: VaultNativeAccess = DirectVaultNativeAccess,
    wallet: WalletNativeClient = WalletNative,
    clock: () -> ByteArray = { wallet.clock(context) },
    ensureStorage: () -> Boolean = { AndroidWalletStorage.ensureInstalled(context) },
    selectionAdmission: SessionSelection = AndroidSessionSelection.process,
    retireBiometricEnrollment: (WalletCredentialBinding) -> Unit = {
        AndroidVaultBiometrics.disable(context, it.walletId)
    },
    onClearedFailures: () -> Unit = {},
    ensureSecurityLog: () -> Boolean = { WalletSecurityLog.forApp(context).ensureInstalled() },
) : MultiWalletOperations(
    context, owner, keys, native, wallet, clock, ensureStorage, selectionAdmission,
    retireBiometricEnrollment, onClearedFailures, ensureSecurityLog,
) {
    internal val setupWallet: WalletNativeClient get() = wallet

    private fun ensureDocument(
        root: ByteArray,
        lifetime: AndroidVaultLifetime,
        ticket: AndroidVaultLifetime.Ticket
    ) {
        lifetime.requireActive(ticket)
        val (_, flags) = observeCustody()
        if ((flags and WalletObserveFlag.DOCUMENT) != 0) return
        wallet.call(1, *WalletPackets.finishRoot(root)).use { empty ->
            if (empty.outcome != 0) throw walletRefusal(empty)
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
            reconcileAuthenticated(root)
            wallet.call(
                2, *WalletPackets.reserveAction(
                    root, clock(), authorization,
                    if (interactiveSetup) byteArrayOf(6, 1) else byteArrayOf(kind.toByte()),
                ),
            ).use { reserved ->
                if (reserved.outcome != 0) throw walletRefusal(reserved)
                var finished = false
                try {
                    lifetime.requireActive(ticket)
                    wallet.call(
                        3, *WalletPackets.probe(root, pin, clock(), reserved.token),
                    ).use { prepared ->
                        if (prepared.outcome != 7) throw walletRefusal(prepared)
                        val settled = commitStaged(prepared.token, lifetime, ticket)
                        documentChanged = settled.riskedWrite
                        if (documentChanged) afterDocumentCommit()
                        settled.requireSuccess()
                        val result = acknowledge(prepared.token, lifetime, ticket)
                        if (documentChanged && result.outcome != 0) {
                            result.close()
                            throw VaultFailure(VaultFailureCode.STORAGE)
                        }
                        finished = true
                        return result
                    }
                } finally {
                    if (!finished && !cancelPreparedMutation(reserved.token))
                        throw VaultFailure(VaultFailureCode.STORAGE)
                }
            }
        } catch (error: Exception) {
            if (documentChanged || hasCustodyUncertainty()) {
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
        if (walletCredentialMethod(passcode) == null) throw VaultFailure(VaultFailureCode.INVALID_INPUT)
        val use = acquireUse()
        try {
            var (state, _) = observeCustody()
            if (state == WalletOrphanCode.INTERRUPTED_SETUP) {
                // Only key + pending journal reaches this cleanup branch.
                requirePendingSetupKey(keys)
                keys.deleteFixed()
                keys.requireAbsent()
                state = WalletOrphanCode.ABSENT
            }
            when (state) {
                WalletOrphanCode.ROOT_ONLY, WalletOrphanCode.BOTH -> {
                    val (cipher, envelope) = prepareRootRead(readRootRecord())
                    return Creation(cipher, envelope.profile, envelope, null, null, passcode.copyOf(), use)
                }
                WalletOrphanCode.ABSENT, WalletOrphanCode.PREPARE_ONLY -> {}
                WalletOrphanCode.CORRUPT -> throw VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
                WalletOrphanCode.CUSTODY_MISSING, WalletOrphanCode.DOCUMENT_ONLY ->
                    throw VaultFailure(VaultFailureCode.CUSTODY_MISSING)
                else -> throw VaultFailure(VaultFailureCode.UNAVAILABLE)
            }
            keys.requireAbsent()
            val generated = wallet.call(
                0, *WalletPackets.generate(WalletRootFact.ABSENT.toByte()),
            )
            try {
                if (generated.outcome != 0 || generated.extra.size != 64) throw walletRefusal(generated)
                val key = keys.generate(profile)
                if (!WalletRootKeyAdmission.accepts(profile, key.observation)) {
                    keys.deleteCreated(key)
                    throw VaultFailure(VaultFailureCode.UNAVAILABLE)
                }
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
            var root: ByteArray? = null
            try {
                lifetime.requireActive(ticket)
                root = openRoot(null, lifetime, ticket)
                ensureDocument(root, lifetime, ticket)
                perform(root, 6, pin, ByteArray(0), lifetime, ticket, interactiveSetup = true).use {
                    if (it.outcome != 0) throw walletRefusal(it)
                    return it.token.copyOf()
                }
            } finally {
                root?.fill(0)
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
                                if (!owner.isCurrent) throw VaultFailure(VaultFailureCode.CANCELLED)
                                val storeId = value.copyOfRange(16, 32)
                                try {
                                    wallet.call(
                                        WalletCommand.ROOT_RECORD,
                                        *WalletPackets.rootRecord(record, storeId),
                                    ).use { reply ->
                                        if (reply.outcome != 0) throw walletRefusal(reply)
                                    }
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
                    wallet.call(
                        14, *WalletPackets.setupDraft(
                            root, answers, draftToken, checked,
                            VaultSetupMonth.setupCommand(if (restored) 2 else 1, VaultSetupMonth.local()),
                        ),
                    ).use { prepared ->
                        if (prepared.outcome != 7) throw walletRefusal(prepared)
                        var acknowledged = false
                        try {
                            if (setupBiometric != null) {
                                val binding = WalletCredentialBinding.parse(prepared.extra)
                                    ?: throw VaultFailure(VaultFailureCode.BINDING_MISMATCH)
                                binding.use { setupBiometric?.bind(it) }
                                setupBiometricBound = true
                            }
                            val settled = commitStaged(prepared.token, lifetime, ticket)
                            if (settled.riskedWrite) published.set(true)
                            settled.requireSuccess()
                            acknowledge(prepared.token, lifetime, ticket).use {
                                if (it.outcome != 0) throw walletRefusal(it)
                            }
                            published.set(true)
                            acknowledged = true
                            setupBiometric?.commit()
                            setupBiometricBound = false
                        } finally {
                            if (!acknowledged) {
                                val unchanged = runCatching { cancelPreparedMutation(prepared.token) }.getOrDefault(false)
                                if (!unchanged) {
                                    published.set(true)
                                    throw VaultFailure(VaultFailureCode.STORAGE)
                                }
                            }
                        }
                    }
                } finally {
                    try {
                        if (!wallet.release(checked)) throw VaultFailure(VaultFailureCode.STORAGE)
                    } finally { checked.fill(0) }
                }
                completed = true
                pin.fill(0)
                return ByteArray(0)
            } catch (failure: Exception) {
                if (published.get() || hasCustodyUncertainty()) {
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
            if (setupBiometricBound && (published.get() || hasCustodyUncertainty())) {
                // The wallet may survive restart. Keep its required factor even
                // when native publication/ACK could not be confirmed.
                use.block()
                if (runCatching { enrollment?.commit() }.isFailure) clean = false
            } else if (runCatching { enrollment?.close() }.isFailure) clean = false
            if (runCatching { envelope?.close() }.isFailure) clean = false
            if (runCatching { generated?.close() }.isFailure) clean = false
            if (runCatching {
                if (generatedKey != null) {
                    val (state, flags) = observeCustody()
                    if (state == WalletOrphanCode.INTERRUPTED_SETUP &&
                        (flags and (WalletObserveFlag.ROOT_RECORD or WalletObserveFlag.DOCUMENT or WalletObserveFlag.COUNTER)) == 0
                    ) {
                        requirePendingSetupKey(keys)
                        keys.deleteCreated(generatedKey)
                    }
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
    }
}
