package com.keplr.vizor.vault


/** What native is about to do. [checksExpiry] lets an expired return fence first. */
internal enum class Admit(val raw: Int, val checksExpiry: Boolean = true) {
    START(AdmitPurpose.START), READ(AdmitPurpose.READ, false), CLOSE(AdmitPurpose.CLOSE), RESUME(AdmitPurpose.RESUME), CAMERA(AdmitPurpose.CAMERA, false), OWNED(AdmitPurpose.OWNED)
}

internal data class SessionTransitionResult(
    val status: Int, val flags: Int, val ticket: Long = 0, val revision: Long = 0,
    val generation: Long = 0, val walletEpoch: Long = 0,
) {
    val lockPending get() = flags and SessionCommand.LOCK_PENDING != 0
    val closePending get() = flags and SessionCommand.CLOSE_PENDING != 0
    val faulted get() = flags and SessionCommand.CLEANUP_FAULT != 0
    companion object {
        fun unavailable() = SessionTransitionResult(9, SessionCommand.LOCK_PENDING or SessionCommand.CLEANUP_FAULT)
        fun decode(packet: ByteArray?): SessionTransitionResult? {
            val bytes = SessionTransitionResultPacket.decode(packet) ?: return null
            val status = bytes.status; val flags = bytes.flags; val ticket = bytes.ticket
            val revision = bytes.revision; val generation = bytes.generation; val epoch = bytes.walletEpoch
            if (status !in sessionTransitionStatuses || flags and 63.inv() != 0 || ticket < 0) return null
            return SessionTransitionResult(status, flags, ticket, revision, generation, epoch)
        }
    }
}

internal fun interface SessionTransitionDriver {
    fun activityFlags(): Int = NativeBridge.activityFlags()
    fun call(command: Int, ticket: Long): SessionTransitionResult
    fun admission(purpose: Int, facts: Int): Int = NativeBridge.admission(purpose, facts)
}

internal object RustSessionTransitionDriver : SessionTransitionDriver {
    override fun call(command: Int, ticket: Long): SessionTransitionResult {
        val result = runCatching { SessionTransitionResult.decode(NativeBridge.sessionTransition(command, ticket)) }.getOrNull()
        if (result != null && !(command == SessionCommand.ADMISSION_BEGIN && result.status == 0 && result.ticket <= 0)) return result
        if (command != SessionCommand.CLEANUP_FAILED) runCatching { NativeBridge.sessionTransition(SessionCommand.CLEANUP_FAILED, 0) }
        return SessionTransitionResult.unavailable()
    }
}

/** No selection state is retained here. Rust owns every fence and permit. */
internal class SessionSelection(
    internal val driver: SessionTransitionDriver = RustSessionTransitionDriver,
    private val beforeAdmission: () -> Boolean = AndroidAutoLock::checkBeforeAdmission,
) {
    fun command(command: Int, ticket: Long = 0): SessionTransitionResult =
        runCatching { driver.call(command, ticket) }.getOrDefault(SessionTransitionResult.unavailable())
    fun state() = command(SessionCommand.STATE)
    fun isDraining() = state().lockPending

    /** Rust's one admission decision; null admits. A bridge failure reads as storage. */
    fun refusal(purpose: Admit, facts: Int): VaultFailureCode? {
        val current = if (purpose.checksExpiry && !beforeAdmission()) facts and AdmissionFact.FOREGROUND.inv() else facts
        return when (runCatching { driver.admission(purpose.raw, current) }.getOrNull()) {
            AdmissionCode.OK -> null
            AdmissionCode.INACTIVE -> VaultFailureCode.INACTIVE
            AdmissionCode.BUSY -> VaultFailureCode.BUSY
            else -> VaultFailureCode.STORAGE
        }
    }

    /** Acquiring a native storage use is atomic with Lock admission through a
     * bounded Rust permit. No native mutex or OS call runs under a Rust guard. */
    fun <T> admit(body: () -> T, rejected: (T) -> Unit): T {
        if (!beforeAdmission()) throw VaultFailure(VaultFailureCode.INACTIVE)
        val permit = command(SessionCommand.ADMISSION_BEGIN)
        if (permit.status != 0 || permit.ticket <= 0) throw VaultFailure(
            if (permit.status == VaultStatusCode.PENDING) VaultFailureCode.BUSY else VaultFailureCode.STORAGE)
        var ended = false
        try {
            val value = body()
            ended = true
            if (command(SessionCommand.ADMISSION_END, permit.ticket).status != 0) {
                rejected(value)
                throw VaultFailure(VaultFailureCode.STORAGE)
            }
            return value
        } finally {
            if (!ended) command(SessionCommand.ADMISSION_END, permit.ticket)
        }
    }
}

internal object AndroidSessionSelection { val process = SessionSelection() }
