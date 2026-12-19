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

/** Exact selected-vault credential verification; no protected-read authority is implied. */
internal interface VaultSelectedAuthorization : AutoCloseable {
    fun prepareWithCredential(
        credential: ByteArray,
        lifetime: AndroidVaultLifetime,
        ticket: AndroidVaultLifetime.Ticket,
    ): VaultCredentialAttempt

    /** Consume a Rust-issued selected-wallet grant without a second Kotlin credential attempt. */
    fun acceptGrant(
        grant: ByteArray,
        lifetime: AndroidVaultLifetime,
        ticket: AndroidVaultLifetime.Ticket,
    ): ByteArray = throw VaultFailure(VaultFailureCode.NATIVE)

    /** Release a taken Rust grant when the flow ends before command 5 consumed it. */
    fun releaseGrant(grant: ByteArray): Boolean = false
}

/** Selected-wallet secret read that reserves and verifies the shared PIN budget on submit. */
internal interface VaultSelectedRead : VaultProtectedRead, VaultSelectedAuthorization {
    fun finishWithPasscode(
        passcode: ByteArray,
        lifetime: AndroidVaultLifetime,
        ticket: AndroidVaultLifetime.Ticket,
    ): ByteArray

    override fun prepareWithCredential(
        credential: ByteArray,
        lifetime: AndroidVaultLifetime,
        ticket: AndroidVaultLifetime.Ticket,
    ): VaultCredentialAttempt {
        val result = finishWithPasscode(credential, lifetime, ticket)
        return object : VaultCredentialAttempt {
            override val binding: WalletCredentialBinding? = null
            override fun commit(lifetime: AndroidVaultLifetime, ticket: AndroidVaultLifetime.Ticket) = result
            override fun close() = result.fill(0)
        }
    }
}

/** Authorization settles first; only an exact later consume spends the retained native read grant. */
internal interface VaultWordRead : VaultSelectedRead {
    fun consumeWords(lifetime: AndroidVaultLifetime, ticket: AndroidVaultLifetime.Ticket): ByteArray
}

/** A credential action whose Rust mutation remains prepared until its optional second factor. */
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
    val retryableFailure: Boolean get() = false
    fun attachSetupBiometric(enrollment: AndroidVaultBiometrics.PendingEnrollment): Unit {
        throw VaultFailure(VaultFailureCode.NATIVE)
    }
    fun authorizeSetupPIN(
        lifetime: AndroidVaultLifetime,
        ticket: AndroidVaultLifetime.Ticket,
    ): ByteArray = throw VaultFailure(VaultFailureCode.NATIVE)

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
    fun prepareCreation(profile: AndroidVaultProfile, passcode: ByteArray): VaultProtectedCreation
    fun prepareAuthorizedCreation(authorization: ByteArray): VaultProtectedCreation =
        throw VaultFailure(VaultFailureCode.NATIVE)
    fun prepareAccountDisclosureAuthorization(lease: ByteArray): VaultSelectedAuthorization =
        throw VaultFailure(VaultFailureCode.UNAVAILABLE)
    /** A fresh purpose-6 read whose commit returns only the account QR display with Quantum-Safe keys. */
    fun preparePqAccountQr(operation: ByteArray): VaultSelectedAuthorization =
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
