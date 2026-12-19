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
    clearedFailures: (Int) -> Unit = ClearedFailureReports::publish,
) : MultiWalletOperations(
    owner, keys, native, wallet, clock, ensureStorage, selectionAdmission,
    clearedFailures,
) {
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

    override fun prepareAuthorizedCreation(authorization: ByteArray): VaultProtectedCreation {
        val use = acquireUse()
        try {
            val (cipher, envelope) = prepareRootRead()
            return Creation(
                cipher, envelope.profile, envelope, null, null,
                use, authorization.copyOf(),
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
        private val use: AndroidVaultStorageGate.Use,
        private val authorization: ByteArray,
    ) : VaultProtectedCreation {
        override val commitsViewing = true
        private val consumed = AtomicBoolean(false)
        private val published = AtomicBoolean(false)
        private var setupBiometric: AndroidVaultBiometrics.PendingEnrollment? = null
        private var setupBiometricBound = false
        override val durableMutation get() = published.get()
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
            var root: ByteArray? = null
            try {
                lifetime.requireActive(ticket)
                root = openRoot(authenticated, lifetime, ticket)
                ensureDocument(root, lifetime, ticket)
                val checked = authorization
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
                return ByteArray(0)
            } catch (failure: Exception) {
                if (published.get() || hasCustodyUncertainty()) {
                    wallet.lock()
                    throw VaultFailure(VaultFailureCode.STORAGE)
                }
                consumed.set(false)
                throw failure
            } finally {
                root?.fill(0)
                viewingToken?.fill(0)
            }
        }

        override fun close() {
            authorization.fill(0)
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
