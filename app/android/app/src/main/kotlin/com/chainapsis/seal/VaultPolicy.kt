package com.chainapsis.seal

internal enum class VaultFailureCode {
    PASSCODE_MISMATCH, PASSCODE_UNAVAILABLE, PASSCODE_DELAYED, WALLET_FULL,
    BACKUP_EXHAUSTED, RECOVERY_INTERRUPTED, PHRASE_INTERRUPTED,
    INACTIVE, BUSY, CANCELLED, EXPIRED, DENIED, UNAVAILABLE,
    AUTHENTICATION_REQUIRED, AUTHENTICATION_CANCELLED,
    AUTHENTICATION_FAILED, AUTHENTICATION_LOCKED, AUTHENTICATION_TIMEOUT, AUTHENTICATION_UNAVAILABLE,
    ALREADY_EXISTS, MISSING, CORRUPT, CUSTODY_MISSING, CUSTODY_CORRUPT, STORAGE, NATIVE,
    RESOURCE_LIMIT, UNSUPPORTED_ADDRESS, CONSENSUS_BRANCH_EXPIRY,
    UNSUPPORTED_REQUEST, UNSUPPORTED_VERSION, ROUND_CONTINUATION_UNAVAILABLE, SCAN_PURPOSE_REQUEST_NOT_ALLOWED,
    ONE_TIME_ADDRESS_VERIFICATION_DISABLED, ONE_TIME_ADDRESS_VERIFICATION_SETTING_UNAVAILABLE,
    // Valid custody that is unbound or bound to another network; never corrupt.
    NETWORK_MISMATCH,
    INVALID_INPUT,
    BINDING_MISMATCH,
    SIGNING_FAILED,
}

internal fun VaultFailureCode.isAuthenticationRetryable(): Boolean = this in setOf(
    VaultFailureCode.CANCELLED, VaultFailureCode.DENIED,
    VaultFailureCode.AUTHENTICATION_CANCELLED, VaultFailureCode.AUTHENTICATION_FAILED,
    VaultFailureCode.AUTHENTICATION_LOCKED, VaultFailureCode.AUTHENTICATION_TIMEOUT,
    VaultFailureCode.AUTHENTICATION_UNAVAILABLE,
)

internal fun VaultFailureCode.isRecoverableAuthenticationOutcome(): Boolean = this in setOf(
    VaultFailureCode.AUTHENTICATION_CANCELLED, VaultFailureCode.AUTHENTICATION_FAILED,
    VaultFailureCode.AUTHENTICATION_LOCKED, VaultFailureCode.AUTHENTICATION_TIMEOUT,
    VaultFailureCode.AUTHENTICATION_UNAVAILABLE,
)

internal fun VaultFailureCode.authenticationOutcome(): VaultFailureCode = when (this) {
    VaultFailureCode.CANCELLED -> VaultFailureCode.AUTHENTICATION_CANCELLED
    VaultFailureCode.DENIED -> VaultFailureCode.AUTHENTICATION_FAILED
    else -> this
}

// Stable codes only: provider exception messages can contain private metadata.
internal class VaultFailure(
    val code: VaultFailureCode,
    val diagnostic: VaultCryptoDiagnostic? = null,
    val waitMs: Long = 0,
) : Exception(code.name)

internal enum class AndroidVaultProfile(val wireId: String, val tag: Byte, val keyLevel: Int) {
    STRONGBOX("android-strongbox", 1, 2),
    TEE("android-tee", 2, 1),
    ;

    companion object {
        fun fromTag(tag: Byte): AndroidVaultProfile =
            entries.singleOrNull { it.tag == tag } ?: throw VaultFailure(VaultFailureCode.CORRUPT)
    }
}

internal data class VaultKeyObservation(
    val apiLevel: Int,
    val securityLevel: Int,
    val keySize: Int,
    val purposes: Int,
    val blockModes: Set<String>,
    val encryptionPaddings: Set<String>,
    val generated: Boolean,
    val nonExportable: Boolean,
    val authenticationRequired: Boolean,
    val authenticationTypes: Int,
    val authenticationValiditySeconds: Int,
    val hardwareAuthentication: Boolean,
    val onBodyReuse: Boolean,
)

private const val DOCUMENTED_AUTH_PER_USE_VALIDITY_SECONDS = -1
private const val KEYSTORE2_AUTH_PER_USE_VALIDITY_SECONDS = 0

// KeyInfo documents -1; Keystore2 reports 0 when no auth timeout is present.
// Neither representation authorizes reuse for a positive duration.
internal fun isPerUseAuthenticationValidity(seconds: Int?): Boolean =
    seconds == DOCUMENTED_AUTH_PER_USE_VALIDITY_SECONDS ||
        seconds == KEYSTORE2_AUTH_PER_USE_VALIDITY_SECONDS

internal object AndroidVaultPolicy {
    // Constants match KeyProperties; keeping this predicate free of Android
    // calls lets JVM tests exercise the same production acceptance rules.
    const val AUTHENTICATION_TYPES = 1
    const val PURPOSES = 1 or 2

    fun accepts(profile: AndroidVaultProfile, key: VaultKeyObservation): Boolean =
        key.apiLevel >= 31 && key.securityLevel == profile.keyLevel &&
            key.keySize == 256 && key.purposes == PURPOSES &&
            key.blockModes == setOf("GCM") && key.encryptionPaddings == setOf("NoPadding") &&
            key.generated && key.nonExportable && key.authenticationRequired &&
            key.authenticationTypes == AUTHENTICATION_TYPES &&
            isPerUseAuthenticationValidity(key.authenticationValiditySeconds) &&
            key.hardwareAuthentication &&
            !key.onBodyReuse
}

/// Serializes native dispatch with custody transitions, including camera workers.
internal class AndroidRustAdmission {
    private val lock = Any()
    private var generation = 0L

    fun ticket(): Long = synchronized(lock) { generation }
    fun isCurrent(ticket: Long): Boolean = synchronized(lock) { generation == ticket }

    fun <T> dispatch(ticket: Long, body: () -> T): T? = synchronized(lock) {
        if (ticket != generation) null else body()
    }

    fun <T> withPolicyBarrier(body: () -> T): T = synchronized(lock) { body() }

    fun <T> transition(body: () -> T): T = synchronized(lock) {
        generation++
        body()
    }
}

/// Background always cancels. No success callback alone can grant key access.
internal class AndroidVaultLifetime(private val now: () -> Long = { System.nanoTime() / 1_000_000 }) {
    class Ticket internal constructor(val generation: Long, val deadline: Long)

    private val lock = Any()
    private var generation = 0L
    private var active = false
    private var pending: Ticket? = null

    fun resume() = synchronized(lock) { active = true }
    fun requireForeground() = synchronized(lock) {
        if (!active) throw VaultFailure(VaultFailureCode.INACTIVE)
    }
    // Resuming never revives a key-access ticket from an inactive Activity.
    fun pause() = background()
    fun reserve(deadline: Long = Long.MAX_VALUE): Ticket = synchronized(lock) {
        if (!active) throw VaultFailure(VaultFailureCode.INACTIVE)
        if (pending != null) throw VaultFailure(VaultFailureCode.BUSY)
        if (now() >= deadline) throw VaultFailure(VaultFailureCode.EXPIRED)
        Ticket(++generation, deadline).also { pending = it }
    }

    fun isCurrent(ticket: Ticket): Boolean = synchronized(lock) { pending == ticket }
    fun isActive(ticket: Ticket): Boolean = synchronized(lock) { active && pending == ticket && now() < ticket.deadline }
    fun requireActive(ticket: Ticket) = synchronized(lock) {
        if (!active || pending != ticket) throw VaultFailure(VaultFailureCode.CANCELLED)
        if (now() >= ticket.deadline) throw VaultFailure(VaultFailureCode.EXPIRED)
    }
    fun hasPending(): Boolean = synchronized(lock) { pending != null }

    fun <T> commit(ticket: Ticket, body: () -> T): T = synchronized(lock) {
        if (!active || pending != ticket) throw VaultFailure(VaultFailureCode.CANCELLED)
        if (now() >= ticket.deadline) throw VaultFailure(VaultFailureCode.EXPIRED)
        body()
    }

    fun background() = synchronized(lock) {
        active = false
        pending = null
        generation++
    }

    fun cancel(ticket: Ticket) = synchronized(lock) {
        if (pending == ticket) {
            pending = null
            generation++
        }
    }
}
