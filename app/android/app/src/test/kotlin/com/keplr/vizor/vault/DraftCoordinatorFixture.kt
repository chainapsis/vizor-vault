package com.keplr.vizor.vault

/** Exercise pre-cutover storage fixtures without shipping a second setup entry point. */
internal class DraftCoordinatorFixture(
    private val scheduler: VaultScheduler,
    private val native: VaultNativeAccess,
    private val owner: AndroidVaultStorageGate.Owner,
    private val abort: (ByteArray) -> Int,
    private val prepare: (ByteArray) -> VaultProtectedCreation,
) {
    private val lifetime = AndroidVaultLifetime(scheduler::now).also { it.resume() }
    var hasCleanupFault = false
        private set
    val isBusy get() = lifetime.hasPending()

    fun stop() = lifetime.background()

    fun cancel(completion: (Result<Unit>) -> Unit) {
        stop()
        try {
            scheduler.worker { scheduler.main { completion(Result.success(Unit)) } }
        } catch (_: Exception) {
            hasCleanupFault = true
            owner.block()
            completion(Result.failure(VaultFailure(VaultFailureCode.STORAGE)))
        }
    }

    fun completeRestoredDraft(profile: AndroidVaultProfile, token: ByteArray, deadline: Long,
        setupAuthorization: ByteArray, completion: (Result<ByteArray?>) -> Unit) =
        createConfirmedDraft(profile, token, byteArrayOf(), deadline, setupAuthorization,
            restored = true, completion = completion)

    fun createConfirmedDraft(profile: AndroidVaultProfile, token: ByteArray, answers: ByteArray, deadline: Long,
        setupAuthorization: ByteArray, setupBiometric: AndroidVaultBiometrics.PendingEnrollment? = null,
        restored: Boolean = false, completion: (Result<ByteArray?>) -> Unit): Boolean {
        scheduler.requireMain()
        check(profile == AndroidVaultProfile.STRONGBOX)
        fun refused(code: VaultFailureCode): Boolean {
            if (runCatching { setupBiometric?.close() }.isFailure) hasCleanupFault = true
            completion(Result.failure(VaultFailure(if (hasCleanupFault) VaultFailureCode.STORAGE else code)))
            return false
        }
        if (token.size != 32 || answers.isNotEmpty()) return refused(VaultFailureCode.CORRUPT)
        if (deadline <= scheduler.now() || deadline - scheduler.now() > VaultLimits.SETUP_DRAFT_MS)
            return refused(VaultFailureCode.EXPIRED)
        val viewing = AndroidViewingInstallOwner(consumeNativeBeginPacket(native.viewingInstallBegin()), native)
        val ticket = try { lifetime.reserve(deadline) } catch (failure: VaultFailure) {
            if (!viewing.cancel()) hasCleanupFault = true
            return refused(failure.code)
        }
        val draft = token.copyOf()
        val authorization = setupAuthorization.copyOf()
        scheduler.worker {
            val result = runCatching {
                lifetime.requireActive(ticket)
                prepare(authorization).use { prepared ->
                    setupBiometric?.let { prepared.attachSetupBiometric(it) }
                    val borrowed = viewing.copyToken()
                    try {
                        val product = if (restored) prepared.completeRestoreAndPersist(
                            prepared.cipher, draft, lifetime, ticket, borrowed)
                        else prepared.confirmAndPersist(prepared.cipher, draft, answers, lifetime, ticket, borrowed)
                        product.fill(0)
                    } finally { borrowed.fill(0) }
                }
                lifetime.requireActive(ticket)
                if (!viewing.commit()) throw VaultFailure(VaultFailureCode.STORAGE)
                null
            }
            if (result.isFailure) {
                if (runCatching { abort(draft) in draftReleasedStatuses }.getOrDefault(false).not()) hasCleanupFault = true
                if (!viewing.cancel()) hasCleanupFault = true
            }
            authorization.fill(0)
            draft.fill(0)
            lifetime.cancel(ticket)
            scheduler.main {
                completion(if (hasCleanupFault) Result.failure(VaultFailure(VaultFailureCode.STORAGE)) else result)
            }
        }
        return true
    }
}
