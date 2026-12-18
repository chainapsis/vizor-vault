package com.keplr.vizor.vault

import android.content.Context

/** Command 34/36 metadata and key-policy observation; never authenticates a document. */
internal object WalletCustody {
    fun rootFact(keys: MultiWalletRootKeys): Byte =
        if (keys.contains()) WalletRootFact.WRAPPED_KEY.toByte() else WalletRootFact.ABSENT.toByte()

    fun observe(wallet: WalletNativeClient, keys: MultiWalletRootKeys): Pair<Int, Int> {
        val empty = ByteArray(0)
        return wallet.call(
            WalletCommand.OBSERVE, empty, empty, empty, empty, empty, empty, empty,
            byteArrayOf(rootFact(keys)),
        ).use { reply ->
            if (reply.outcome != 0 || reply.extra.size != 2) {
                throw VaultFailure(VaultFailureCode.UNAVAILABLE)
            }
            (reply.extra[0].toInt() and 255) to (reply.extra[1].toInt() and 255)
        }
    }

    fun uncertain(wallet: WalletNativeClient, keys: MultiWalletRootKeys): Boolean = try {
        (observe(wallet, keys).second and WalletObserveFlag.UNCERTAIN) != 0
    } catch (_: Exception) {
        true
    }
}

internal object MultiWalletInventory {
    fun read(context: Context): AndroidVaultInventory =
        read(AndroidVaultStorageGate.process, SystemVaultKeys(AndroidMultiWalletStore.ROOT_ALIAS), WalletNative)

    fun readForOwner(context: Context, owner: AndroidVaultStorageGate.Owner): AndroidVaultInventory =
        readForOwner(owner, SystemVaultKeys(AndroidMultiWalletStore.ROOT_ALIAS), WalletNative)

    fun capacityReached(context: Context): Boolean =
        capacityReached(AndroidVaultStorageGate.process, WalletNative)

    fun capacityReachedForOwner(context: Context, owner: AndroidVaultStorageGate.Owner): Boolean =
        capacityReachedForOwner(owner, WalletNative)

    fun renewAdditionRecovery(context: Context, owner: AndroidVaultStorageGate.Owner, attempt: ByteArray) {
        owner.acquireUse().use {
            val empty = ByteArray(0)
            WalletNative.call(26, empty, empty, empty, empty, empty, attempt, empty).use { reply ->
                if (reply.outcome != 0) throw walletRefusal(reply)
            }
        }
    }

    internal fun capacityReached(gate: AndroidVaultStorageGate, wallet: WalletNativeClient): Boolean =
        gate.acquireObservation().use { capacityReached(wallet) }

    internal fun capacityReachedForOwner(owner: AndroidVaultStorageGate.Owner, wallet: WalletNativeClient): Boolean =
        owner.acquireUse().use { capacityReached(wallet) }

    private fun capacityReached(wallet: WalletNativeClient): Boolean =
        wallet.call(16).use { hint ->
            if (hint.outcome != 0 || hint.extra.size != 1 || hint.extra[0] !in 0.toByte()..1.toByte()) {
                throw VaultFailure(VaultFailureCode.CORRUPT)
            }
            hint.extra[0] == 1.toByte()
        }

    internal fun read(
        gate: AndroidVaultStorageGate,
        keys: MultiWalletRootKeys,
        wallet: WalletNativeClient,
    ): AndroidVaultInventory = observe { gate.acquireObservation().use { inspectInventory(keys, wallet) } }

    internal fun readForOwner(
        owner: AndroidVaultStorageGate.Owner,
        keys: MultiWalletRootKeys,
        wallet: WalletNativeClient,
    ): AndroidVaultInventory = observe { owner.acquireUse().use { inspectInventory(keys, wallet) } }

    private inline fun observe(read: () -> AndroidVaultInventory): AndroidVaultInventory = try {
        read()
    } catch (_: Exception) {
        AndroidVaultInventory(VaultInventoryState.UNAVAILABLE)
    }

    private fun inspectInventory(
        keys: MultiWalletRootKeys,
        wallet: WalletNativeClient,
    ): AndroidVaultInventory = try {
        val (state, _) = WalletCustody.observe(wallet, keys)
        when (state) {
            WalletOrphanCode.ABSENT, WalletOrphanCode.PREPARE_ONLY -> {
                keys.requireAbsent()
                AndroidVaultInventory(VaultInventoryState.EMPTY)
            }
            WalletOrphanCode.ROOT_ONLY -> {
                // A root record without a document is the old pre-document setup
                // observation; setup can resume with the existing root.
                AndroidVaultInventory(VaultInventoryState.EMPTY)
            }
            WalletOrphanCode.INTERRUPTED_SETUP -> {
                requirePendingSetupKey(keys)
                AndroidVaultInventory(VaultInventoryState.EMPTY)
            }
            WalletOrphanCode.BOTH -> {
                val root = wallet.call(WalletCommand.READ_ROOT_RECORD).use { reply ->
                    if (reply.outcome != 0 || reply.extra.size != VaultLimits.WALLET_ROOT_RECORD_BYTES) {
                        throw VaultFailure(VaultFailureCode.CORRUPT)
                    }
                    reply.extra.copyOf()
                }
                try {
                    WalletRootEnvelope.parse(root).use { envelope ->
                        val observation = keys.observationForInventory(
                            AndroidVaultStorageForm.bound(envelope.profile, VaultNetwork.MAINNET),
                        )
                        if (!WalletRootKeyAdmission.accepts(envelope.profile, observation)) {
                            throw VaultFailure(VaultFailureCode.UNAVAILABLE)
                        }
                        AndroidVaultInventory(VaultInventoryState.LOCKED, envelope.profile, true)
                    }
                } finally {
                    root.fill(0)
                }
            }
            WalletOrphanCode.CUSTODY_MISSING, WalletOrphanCode.DOCUMENT_ONLY ->
                AndroidVaultInventory(VaultInventoryState.MISSING)
            WalletOrphanCode.CORRUPT -> AndroidVaultInventory(VaultInventoryState.CORRUPT)
            else -> AndroidVaultInventory(VaultInventoryState.UNAVAILABLE)
        }
    } catch (failure: Exception) {
        AndroidVaultInventory(when ((failure as? VaultFailure)?.code) {
            VaultFailureCode.CORRUPT, VaultFailureCode.CUSTODY_CORRUPT -> VaultInventoryState.CORRUPT
            VaultFailureCode.MISSING, VaultFailureCode.CUSTODY_MISSING -> VaultInventoryState.MISSING
            else -> VaultInventoryState.UNAVAILABLE
        })
    }
}
