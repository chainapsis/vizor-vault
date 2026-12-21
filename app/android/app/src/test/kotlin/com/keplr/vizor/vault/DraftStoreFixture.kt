package com.keplr.vizor.vault

import android.content.Context
import java.util.concurrent.atomic.AtomicBoolean
import javax.crypto.Cipher

/** Root fetch stays per-operation and hardware-bound. Wallet PIN checks remain native. */
internal class DraftStoreFixture(
    context: Context,
    owner: AndroidVaultStorageGate.Owner,
    keys: MultiWalletRootKeys = SystemVaultKeys(ROOT_ALIAS),
    native: VaultNativeAccess = DirectVaultNativeAccess,
    wallet: WalletNativeClient = WalletNative,
    clock: () -> ByteArray = { wallet.clock(context) },
    ensureStorage: () -> Boolean = { AndroidWalletStorage.ensureInstalled(context) },
    selectionAdmission: SessionSelection = AndroidSessionSelection.process,
    onClearedFailures: () -> Unit = {},
) : AndroidMultiWalletStore(context, owner, keys, native, wallet, clock, ensureStorage, selectionAdmission, onClearedFailures) {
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

    fun prepareAuthorizedCreation(authorization: ByteArray): VaultProtectedCreation {
        val use = acquireUse()
        try {
            val (cipher, envelope) = prepareRootRead()
            return Creation(cipher, envelope, use, authorization.copyOf())
        } catch (failure: Exception) {
            use.close()
            throw failure
        }
    }

    private inner class Creation(
        override val cipher: Cipher,
        private val envelope: WalletRootEnvelope,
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
                root = rootAfterKeyAccess(authenticated, cipher, envelope)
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
            if (runCatching { envelope.close() }.isFailure) clean = false
            if (!clean) {
                use.block()
                use.close()
                throw VaultFailure(VaultFailureCode.STORAGE)
            }
            use.close()
        }
    }

}

internal interface VaultProtectedCreation : AutoCloseable {
    val cipher: Cipher
    val commitsViewing: Boolean
    val durableMutation: Boolean get() = false
    fun attachSetupBiometric(enrollment: AndroidVaultBiometrics.PendingEnrollment): Unit {
        throw VaultFailure(VaultFailureCode.NATIVE)
    }

    fun confirmAndPersist(
        authenticated: Cipher?,
        token: ByteArray,
        answers: ByteArray,
        lifetime: AndroidVaultLifetime,
        ticket: AndroidVaultLifetime.Ticket,
        viewingToken: ByteArray? = null
    ): ByteArray

    fun completeRestoreAndPersist(
        authenticated: Cipher?, token: ByteArray,
        lifetime: AndroidVaultLifetime,
        ticket: AndroidVaultLifetime.Ticket, viewingToken: ByteArray? = null
    ): ByteArray
}

internal class AndroidViewingInstallOwner(
    token: ByteArray,
    private val native: VaultNativeAccess,
) {
    private var owned: ByteArray? = token.copyOf()
    init { token.fill(0) }
    @Synchronized fun copyToken(): ByteArray = owned?.copyOf()
        ?: throw VaultFailure(VaultFailureCode.CANCELLED)
    @Synchronized fun commit(): Boolean {
        val token = owned ?: return false
        owned = null
        return try {
            if (native.viewingInstallCommit(token) == 0) true
            else {
                native.viewingInstallCancel(token)
                false
            }
        } finally { token.fill(0) }
    }
    @Synchronized fun cancel(): Boolean {
        val token = owned ?: return true
        owned = null
        return try { native.viewingInstallCancel(token) in installCancelStatuses }
        finally { token.fill(0) }
    }
}
