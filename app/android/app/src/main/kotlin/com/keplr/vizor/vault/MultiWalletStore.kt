package com.keplr.vizor.vault

import android.content.Context

/** Root fetch stays per-operation and hardware-bound. Wallet PIN checks remain native. */
internal open class AndroidMultiWalletStore(
    context: Context,
    owner: AndroidVaultStorageGate.Owner,
    keys: MultiWalletRootKeys = SystemVaultKeys(ROOT_ALIAS),
    native: VaultNativeAccess = DirectVaultNativeAccess,
    wallet: WalletNativeClient = WalletNative,
    clock: () -> ByteArray = { wallet.clock(context) },
    ensureStorage: () -> Boolean = { AndroidWalletStorage.ensureInstalled(context) },
    selectionAdmission: SessionSelection = AndroidSessionSelection.process,
    onClearedFailures: () -> Unit = {},
) : MultiWalletOperations(
    owner, keys, native, wallet, clock, ensureStorage, selectionAdmission,
    onClearedFailures, rustAuthorizedRead = native === DirectVaultNativeAccess,
) {

    companion object {
        const val ROOT_ALIAS = "com.keplr.vizor.vault.multi-wallet.root.v1"
    }
}
