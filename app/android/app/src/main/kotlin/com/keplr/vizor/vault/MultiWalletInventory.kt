package com.keplr.vizor.vault

import android.content.Context
import com.keplr.vizor.vault.AndroidMultiWalletStore.Companion.ROOT_ALIAS
import java.nio.file.Path

/** Installs the Rust vault area once per process before any wallet command. */
internal object AndroidWalletStorage {
    @Volatile private var installed = false

    fun defaultPath(context: Context): Path =
        VaultNamespace.directory(context.applicationContext.noBackupFilesDir.toPath(), "vault-root-v1")

    @Synchronized
    fun ensureInstalled(path: Path): Boolean {
        if (installed) return true
        val bytes = path.toString().toByteArray(Charsets.UTF_8)
        return when (NativeBridge.storageInstall(StorageArea.VAULT, bytes)) {
            VaultStatusCode.OK, VaultStatusCode.PENDING -> {
                installed = true
                true
            }
            else -> false
        }
    }

    fun ensureInstalled(context: Context): Boolean = ensureInstalled(defaultPath(context))

    @Synchronized
    internal fun resetForTest() { installed = false }
}

/** Command 34/36 metadata and key-policy observation; never authenticates a document. */
internal object WalletCustody {
    fun rootFact(keys: MultiWalletRootKeys): Byte =
        if (keys.contains()) WalletRootFact.WRAPPED_KEY.toByte() else WalletRootFact.ABSENT.toByte()

    fun observe(wallet: WalletNativeClient, keys: MultiWalletRootKeys): Pair<Int, Int> {
        return wallet.call(
            WalletCommand.OBSERVE, *WalletPackets.observe(rootFact(keys)),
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
    fun read(context: Context): AndroidVaultInventory {
        if (!AndroidWalletStorage.ensureInstalled(context)) return AndroidVaultInventory(VaultInventoryState.UNAVAILABLE)
        return read(AndroidVaultStorageGate.process, SystemVaultKeys(ROOT_ALIAS), WalletNative)
    }

    fun readForOwner(context: Context, owner: AndroidVaultStorageGate.Owner): AndroidVaultInventory {
        if (!AndroidWalletStorage.ensureInstalled(context)) return AndroidVaultInventory(VaultInventoryState.UNAVAILABLE)
        return readForOwner(owner, SystemVaultKeys(ROOT_ALIAS), WalletNative)
    }

    fun capacityReached(context: Context): Boolean {
        if (!AndroidWalletStorage.ensureInstalled(context)) throw VaultFailure(VaultFailureCode.UNAVAILABLE)
        return capacityReached(AndroidVaultStorageGate.process, SystemVaultKeys(ROOT_ALIAS), WalletNative)
    }

    fun capacityReachedForOwner(context: Context, owner: AndroidVaultStorageGate.Owner): Boolean {
        if (!AndroidWalletStorage.ensureInstalled(context)) throw VaultFailure(VaultFailureCode.UNAVAILABLE)
        return capacityReachedForOwner(owner, SystemVaultKeys(ROOT_ALIAS), WalletNative)
    }

    fun renewAdditionRecovery(context: Context, owner: AndroidVaultStorageGate.Owner, attempt: ByteArray) {
        if (!AndroidWalletStorage.ensureInstalled(context)) throw VaultFailure(VaultFailureCode.UNAVAILABLE)
        renewAdditionRecovery(owner, WalletNative, attempt)
    }

    internal fun renewAdditionRecovery(
        owner: AndroidVaultStorageGate.Owner,
        wallet: WalletNativeClient,
        attempt: ByteArray,
    ) {
        owner.acquireUse().use {
            wallet.call(26, *WalletPackets.renewAddition(attempt)).use { reply ->
                if (reply.outcome != 0) throw walletRefusal(reply)
            }
        }
    }

    internal fun capacityReached(
        gate: AndroidVaultStorageGate,
        keys: MultiWalletRootKeys,
        wallet: WalletNativeClient,
    ): Boolean = gate.acquireObservation().use { capacityReached(keys, wallet) }

    internal fun capacityReachedForOwner(
        owner: AndroidVaultStorageGate.Owner,
        keys: MultiWalletRootKeys,
        wallet: WalletNativeClient,
    ): Boolean = owner.acquireUse().use { capacityReached(keys, wallet) }

    private fun capacityReached(keys: MultiWalletRootKeys, wallet: WalletNativeClient): Boolean {
        val (state, flags) = WalletCustody.observe(wallet, keys)
        if ((flags and WalletObserveFlag.DOCUMENT) == 0) {
            // Flags zero is also a read/format failure, never proof of an empty
            // document. Only definite document-less setup states answer false.
            when (state) {
                WalletOrphanCode.ABSENT, WalletOrphanCode.PREPARE_ONLY,
                WalletOrphanCode.ROOT_ONLY -> return false
                WalletOrphanCode.CUSTODY_MISSING, WalletOrphanCode.DOCUMENT_ONLY ->
                    throw VaultFailure(VaultFailureCode.CUSTODY_MISSING)
                WalletOrphanCode.CORRUPT -> throw VaultFailure(VaultFailureCode.CORRUPT)
                WalletOrphanCode.INTERRUPTED_SETUP, WalletOrphanCode.UNAVAILABLE,
                WalletOrphanCode.UNCERTAIN -> throw VaultFailure(VaultFailureCode.UNAVAILABLE)
                else -> throw VaultFailure(VaultFailureCode.CORRUPT)
            }
        }
        return wallet.call(16, *WalletPackets.capacity()).use { hint ->
            if (hint.outcome != 0 || hint.extra.size != 1 || hint.extra[0] !in 0.toByte()..1.toByte()) {
                throw VaultFailure(VaultFailureCode.CORRUPT)
            }
            hint.extra[0] == 1.toByte()
        }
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

    private fun readRootRecord(wallet: WalletNativeClient): ByteArray =
        wallet.call(WalletCommand.READ_ROOT_RECORD, *WalletPackets.readRootRecord()).use { reply ->
            if (reply.outcome != 0 || reply.extra.size != VaultLimits.WALLET_ROOT_RECORD_BYTES) {
                throw VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
            }
            reply.extra.copyOf()
        }

    private fun admitRoot(keys: MultiWalletRootKeys, profile: AndroidVaultProfile) {
        val observation = keys.observationForInventory(
            AndroidVaultStorageForm.bound(profile, VaultNetwork.MAINNET),
        )
        if (!WalletRootKeyAdmission.accepts(profile, observation)) {
            throw VaultFailure(VaultFailureCode.UNAVAILABLE)
        }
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
                val root = readRootRecord(wallet)
                try {
                    WalletRootEnvelope.parse(root).use { envelope ->
                        admitRoot(keys, envelope.profile)
                    }
                } finally { root.fill(0) }
                AndroidVaultInventory(VaultInventoryState.EMPTY)
            }
            WalletOrphanCode.INTERRUPTED_SETUP -> {
                requirePendingSetupKey(keys)
                AndroidVaultInventory(VaultInventoryState.EMPTY)
            }
            WalletOrphanCode.BOTH -> {
                val root = readRootRecord(wallet)
                try {
                    WalletRootEnvelope.parse(root).use { envelope ->
                        admitRoot(keys, envelope.profile)
                        wallet.call(7, *WalletPackets.hint()).use { hint ->
                            if (hint.outcome != 0) throw walletRefusal(hint)
                            if (hint.extra.size != 1) throw VaultFailure(VaultFailureCode.CORRUPT)
                            when (hint.extra[0].toInt() and 255) {
                                0 -> AndroidVaultInventory(VaultInventoryState.EMPTY)
                                1 -> AndroidVaultInventory(VaultInventoryState.LOCKED, envelope.profile, true)
                                else -> throw VaultFailure(VaultFailureCode.CORRUPT)
                            }
                        }
                    }
                } finally { root.fill(0) }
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
