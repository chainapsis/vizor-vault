package com.keplr.vizor.vault

import android.content.Context
import com.keplr.vizor.vault.AndroidMultiWalletStore.Companion.ROOT_ALIAS
import com.keplr.vizor.vault.AndroidMultiWalletStore.Companion.filesForApp

/** Ordinary observations acquire the gate. An existing owner must use its own lease. */
internal object MultiWalletInventory {
    fun read(context: Context): AndroidVaultInventory =
        read(AndroidVaultStorageGate.process, filesForApp(context), SystemVaultKeys(ROOT_ALIAS), WalletNative)

    fun readForOwner(context: Context, owner: AndroidVaultStorageGate.Owner): AndroidVaultInventory =
        readForOwner(owner, filesForApp(context), SystemVaultKeys(ROOT_ALIAS), WalletNative)

    fun capacityReached(context: Context): Boolean =
        capacityReached(AndroidVaultStorageGate.process, filesForApp(context), WalletNative)

    fun capacityReachedForOwner(context: Context, owner: AndroidVaultStorageGate.Owner): Boolean =
        capacityReachedForOwner(owner, filesForApp(context), WalletNative)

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

    internal fun read(
        gate: AndroidVaultStorageGate,
        files: AndroidWalletFiles,
        keys: MultiWalletRootKeys,
        wallet: WalletNativeClient,
    ): AndroidVaultInventory = observe { gate.acquireObservation().use { inspectInventory(files, keys, wallet) } }

    internal fun readForOwner(
        owner: AndroidVaultStorageGate.Owner,
        files: AndroidWalletFiles,
        keys: MultiWalletRootKeys,
        wallet: WalletNativeClient,
    ): AndroidVaultInventory = observe { owner.acquireUse().use { inspectInventory(files, keys, wallet) } }

    private inline fun observe(read: () -> AndroidVaultInventory): AndroidVaultInventory = try {
        read()
    } catch (_: Exception) {
        AndroidVaultInventory(VaultInventoryState.UNAVAILABLE)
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
