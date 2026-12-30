package com.keplr.vizor.vault

internal enum class VaultFailureCode {
    PASSCODE_MISMATCH, PASSCODE_UNAVAILABLE, PASSCODE_DELAYED, WALLET_FULL,
    BACKUP_EXHAUSTED, RECOVERY_INTERRUPTED, PHRASE_INTERRUPTED,
    INACTIVE, BUSY, CANCELLED, EXPIRED, DENIED, UNAVAILABLE, RETIREMENT_REFUSED,
    BIOMETRICS_LOCKED_OUT,
    BIOMETRIC_POLICY_CHANGED_FINGERPRINT, BIOMETRIC_POLICY_CHANGED_BIOMETRICS,
    ALREADY_EXISTS, MISSING, CORRUPT, CUSTODY_MISSING, CUSTODY_CORRUPT, STORAGE, NATIVE,
    RESOURCE_LIMIT, UNSUPPORTED_ADDRESS, EXTERNAL_SAPLING_RECIPIENT, ORCHARD_INFLOW, SAPLING_NEW_FUNDS, CONSENSUS_BRANCH_EXPIRY, EXPIRY_OUT_OF_RANGE, UNREVIEWABLE_MEMO,
    MAINNET_BLOCKED_PENDING_AUDIT, HYBRID_NOT_SUPPORTED, FEE_EXCEEDS_MINIMUM,
    UNSUPPORTED_REQUEST, UNSUPPORTED_VERSION, ROUND_CONTINUATION_UNAVAILABLE, SCAN_PURPOSE_REQUEST_NOT_ALLOWED,
    ONE_TIME_ADDRESS_VERIFICATION_DISABLED, ONE_TIME_ADDRESS_VERIFICATION_SETTING_UNAVAILABLE,
    PQ_TRANSPARENT_NOT_OWNED,
    // Valid custody that is unbound or bound to another network; never corrupt.
    NETWORK_MISMATCH,
    INVALID_INPUT,
    BINDING_MISMATCH,
    MIXED_PURPOSE,
    SIGNING_FAILED,
    SCREEN_CAPTURE_ACTIVE, RECOVERY_SCREENSHOT_EXPOSURE,
}

// Stable codes only: provider exception messages can contain private metadata.
internal class VaultFailure(
    val code: VaultFailureCode,
    val diagnostic: VaultCryptoDiagnostic? = null,
    val waitMs: Long = 0,
    val cancelledByUser: Boolean = false,
    /** The failure keeps its code, but ends viewing as a custody fault on a fresh read does. */
    val invalidatesViewing: Boolean = false,
    /** Rust u32 status, without a platform-owned display-name translation. */
    val nativeStatus: Long? = null,
) : Exception(code.name)

internal fun nativeStatusFailure(status: Int, invalidatesViewing: Boolean = false) =
    VaultFailure(VaultFailureCode.NATIVE, invalidatesViewing = invalidatesViewing,
        nativeStatus = status.toLong() and 0xffff_ffffL)

internal fun VaultFailure.signingErrorResult(): Map<String, Any?> =
    if (nativeStatus != null) mapOf("nativeStatus" to nativeStatus)
    else mapOf("code" to code.name.lowercase(java.util.Locale.ROOT))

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

internal object AndroidVaultPolicy {
    // Constants match KeyProperties; keeping this predicate free of Android
    // calls lets JVM tests exercise the same production acceptance rules.
    const val PURPOSES = 1 or 2

    fun accepts(profile: AndroidVaultProfile, key: VaultKeyObservation): Boolean =
        key.apiLevel >= 31 && key.securityLevel == profile.keyLevel &&
            key.keySize == 256 && key.purposes == PURPOSES &&
            key.blockModes == setOf("GCM") && key.encryptionPaddings == setOf("NoPadding") &&
            key.generated && key.nonExportable && !key.authenticationRequired &&
            key.authenticationTypes == 0 && !key.hardwareAuthentication &&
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

    fun <T> transition(body: () -> T): T = synchronized(lock) {
        generation++
        body()
    }
}

/// Background always cancels. No success callback alone can grant key access.
internal class AndroidVaultLifetime(private val now: () -> Long = { System.nanoTime() / 1_000_000 }) {
    class Ticket internal constructor(val generation: Long, deadline: Long) {
        var deadline = deadline
            internal set
    }
    /** Rust owns signing approval and protected credential windows. */
    companion object { const val NO_DEADLINE = Long.MAX_VALUE }

    private val lock = Any()
    private var generation = 0L
    private var active = false
    private var pending: Ticket? = null

    fun resume() = synchronized(lock) { active = true }
    // Resuming never revives a key-access ticket from an inactive Activity.
    fun reserve(deadline: Long = NO_DEADLINE): Ticket = synchronized(lock) {
        if (!active) throw VaultFailure(VaultFailureCode.INACTIVE)
        if (pending != null) throw VaultFailure(VaultFailureCode.BUSY)
        if (now() >= deadline) throw VaultFailure(VaultFailureCode.EXPIRED)
        Ticket(++generation, deadline).also { pending = it }
    }

    fun bindSubmission(ticket: Ticket, deadline: Long) = synchronized(lock) {
        if (pending != ticket || ticket.deadline != NO_DEADLINE) throw VaultFailure(VaultFailureCode.CANCELLED)
        val current = now()
        if (deadline <= current || deadline - current > VaultLimits.PROTECTED_ACTION_MS)
            throw VaultFailure(VaultFailureCode.EXPIRED)
        ticket.deadline = deadline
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
