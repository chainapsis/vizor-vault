package com.chainapsis.seal

import javax.crypto.Cipher

/** Native coordinator contracts
no secret parameter/result is a channel value. */
internal interface VaultProtectedRead : AutoCloseable {
    val cipher: Cipher
    val durableMutation: Boolean get() = false
    fun finish(
        authenticated: Cipher?,
        lifetime: AndroidVaultLifetime,
        ticket: AndroidVaultLifetime.Ticket
    ): ByteArray
}

/** Selected-wallet secret read that reserves and verifies the shared PIN budget on submit. */
internal interface VaultSelectedRead : VaultProtectedRead {
    fun finishWithPasscode(
        passcode: ByteArray,
        lifetime: AndroidVaultLifetime,
        ticket: AndroidVaultLifetime.Ticket,
    ): ByteArray
}

internal interface VaultProtectedCreation : AutoCloseable {
    val cipher: Cipher
    val commitsViewing: Boolean
    val durableMutation: Boolean get() = false
    val retryableFailure: Boolean get() = false
    fun confirmAndPersist(
        authenticated: Cipher?,
        token: ByteArray,
        answers: ByteArray,
        lifetime: AndroidVaultLifetime,
        ticket: AndroidVaultLifetime.Ticket,
        viewingToken: ByteArray? = null
    ): ByteArray

    fun completeRestoreAndPersist(
        authenticated: Cipher?, token: ByteArray, walletStart: WalletStartChoice,
        lifetime: AndroidVaultLifetime,
        ticket: AndroidVaultLifetime.Ticket, viewingToken: ByteArray? = null
    ): ByteArray
}

internal interface VaultProtectedStore {
    fun prepareCreation(profile: AndroidVaultProfile, passcode: ByteArray): VaultProtectedCreation
    fun preparePhraseReveal(handle: ByteArray): VaultProtectedRead
    fun prepareSigning(
        operation: ByteArray,
        begin: () -> ByteArray,
    ): VaultProtectedRead
    fun prepareSharedSpendSigning(lease: ByteArray): VaultProtectedRead
    fun prepareIndependentBatchSigning(lease: ByteArray): VaultProtectedRead
    fun prepareFrozenIndependentBatchSigning(
        operation: ByteArray,
        begin: () -> ByteArray,
    ): VaultProtectedRead
    fun prepareRoundSigning(
        lease: ByteArray,
        terminal: ByteArray,
        onPublished: () -> Unit
    ): VaultProtectedRead

    fun prepareNetworkEntry(token: ByteArray): VaultProtectedRead
    fun preparePassphraseOpen(token: ByteArray): VaultProtectedRead
    fun preparePresentation(name: ByteArray, avatar: Int, session: ByteArray): VaultProtectedRead
    fun prepareWalletAction(
        kind: Int,
        passcode: ByteArray,
        authorization: ByteArray
    ): VaultProtectedRead
}
