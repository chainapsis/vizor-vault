package com.keplr.vizor.vault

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

/** Exact selected-vault authorization; consumes a Rust-issued grant without a second Kotlin attempt. */
internal interface VaultSelectedAuthorization : AutoCloseable {
    fun acceptGrant(
        grant: ByteArray,
        lifetime: AndroidVaultLifetime,
        ticket: AndroidVaultLifetime.Ticket,
    ): ByteArray = throw VaultFailure(VaultFailureCode.NATIVE)

    /** Release a taken Rust grant when the flow ends before command 5 consumed it. */
    fun releaseGrant(grant: ByteArray): Boolean = false
}

internal interface VaultSelectedRead : VaultProtectedRead, VaultSelectedAuthorization

/** Authorization settles first; only an exact later consume spends the retained native read grant. */
internal interface VaultWordRead : VaultSelectedRead {
    fun consumeWords(lifetime: AndroidVaultLifetime, ticket: AndroidVaultLifetime.Ticket): ByteArray
}

/** A credential action whose Kotlin mutation remains prepared until its optional second factor. */
internal interface VaultCredentialAction : VaultProtectedRead {
    fun prepareFirstFactor(
        authenticated: Cipher?,
        lifetime: AndroidVaultLifetime,
        ticket: AndroidVaultLifetime.Ticket,
    ): VaultCredentialAttempt
}

internal interface VaultCredentialAttempt : AutoCloseable {
    val binding: WalletCredentialBinding?
    fun commit(
        lifetime: AndroidVaultLifetime,
        ticket: AndroidVaultLifetime.Ticket,
    ): ByteArray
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

internal interface VaultProtectedStore {
    fun prepareAuthorizedCreation(authorization: ByteArray): VaultProtectedCreation =
        throw VaultFailure(VaultFailureCode.NATIVE)
    fun prepareAccountDisclosureAuthorization(lease: ByteArray): VaultSelectedAuthorization =
        throw VaultFailure(VaultFailureCode.UNAVAILABLE)
    /** A fresh purpose-6 read whose commit returns only the account QR display with Quantum-Safe keys. */
    fun preparePqAccountQr(operation: ByteArray, onAuthorized: () -> Unit = {}): VaultSelectedAuthorization =
        throw VaultFailure(VaultFailureCode.UNAVAILABLE)
    fun prepareNetworkSwitchAuthorization(token: ByteArray): VaultSelectedAuthorization =
        throw VaultFailure(VaultFailureCode.UNAVAILABLE)
    fun preparePhraseReveal(handle: ByteArray): VaultProtectedRead
    fun prepareRoundSigning(
        lease: ByteArray,
        beforeFinish: () -> Unit = {},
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
