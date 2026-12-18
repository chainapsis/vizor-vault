package com.keplr.vizor.vault

internal data class SharedSpendScanProgress(
    val complete: Boolean,
    val uniqueFragments: Int,
    val expectedFragments: Int,
)

internal data class SharedSpendAdoption(
    val handle: String,
    val replacementCandidate: Boolean = false,
)

internal enum class SigningScanCancelStatus(val wire: String) { REVOKED("revoked"), ABSENT("absent") }

internal data class SigningScanCancelOutcome(val status: SigningScanCancelStatus, val retained: Boolean) {
    fun wire(id: String): Map<String, Any?> = mapOf(
        "version" to 1, "id" to id, "status" to status.wire, "retained" to retained,
    )
}

/** The storage owner implements this without exposing decrypted bytes. */
internal interface SharedSpendProtectedAccess {
    fun finishRound(
        id: String,
        lease: ByteArray,
        requestRetire: ByteArray,
        terminal: ByteArray,
        deadline: Long,
        completion: (Result<ByteArray>) -> Unit,
    ) {
        completion(Result.failure(VaultFailure(VaultFailureCode.NATIVE)))
    }

    fun cancel(completion: ((Result<Unit>) -> Unit)? = null)
}

/** Round-only facade retained under the existing channel owner name. */
internal class AndroidSharedSpendCoordinator(
    scheduler: VaultScheduler,
    protected: SharedSpendProtectedAccess,
    foreground: () -> Boolean,
    registerCamera: (String) -> Boolean,
    clearCamera: (String) -> Unit,
    event: (Map<String, Any?>) -> Unit,
    beginKeepAwake: (String) -> Boolean = { true },
    endKeepAwake: (String) -> Unit = {},
    approvalPresentationClear: (String) -> Boolean = { true },
    native: SigningRoundNative = DirectSigningRoundNative,
    ownerRetained: (String, Boolean) -> Boolean = { _, closing -> !closing },
) {
    private val rounds = AndroidSigningRoundAdapter(
        scheduler,
        native,
        protected,
        foreground,
        registerCamera,
        clearCamera,
        event,
        beginKeepAwake = beginKeepAwake,
        endKeepAwake = endKeepAwake,
        approvalPresentationClear = approvalPresentationClear,
        preparationAdmission = {
            AndroidSessionSelection.process.refusal(Admit.OWNED, AdmissionFact.FOREGROUND)?.let { throw VaultFailure(it) }
        },
        ownerRetained = ownerRetained,
    )

    fun roundObservationForTest() = rounds.observationForTest()
    fun roundReviewForTest(reader: SigningRoundNative) = rounds.reviewForTest(reader)

    val hasOwner get() = rounds.hasOwner
    fun hasSigningDisplay(id: String) = rounds.hasSigningDisplay(id)
    val hasCleanupFault get() = rounds.hasCleanupFault

    fun ownsRound(id: String) = rounds.owns(id)
    fun roundScanCleanupOwner(id: String, alias: String) = rounds.scanCleanupOwner(id, alias)
    fun ownsUnifiedRound(id: String, handle: String) = rounds.ownsStage(id, handle)
    fun attachCapture(id: String, handle: String, capture: ScanCaptureRecord) =
        rounds.attachCapture(id, handle, capture)
    fun ownsCamera(handle: String) = rounds.ownsCamera(handle)
    fun adoptUnifiedRound(
        id: String,
        first: UnifiedRoundAdoption,
        capture: ScanCaptureRecord,
        activate: Boolean,
    ) = rounds.adoptInitial(id, first, capture, activate)
    fun startRound(id: String) = rounds.start(id)
    fun acknowledgeRoundHidden(
        id: String,
        handle: String,
        ownerCurrent: () -> Boolean = { true },
        completion: (Result<Map<String, Any?>>) -> Unit,
    ) = rounds.acknowledgeHidden(id, handle, ownerCurrent, completion)
    fun finishRound(
        id: String,
        reviewId: String,
        binding: String,
        completion: (Result<Map<String, Any?>>) -> Unit,
    ) = rounds.finish(id, reviewId, binding, completion)
    fun finishRound(id: String, reviewId: String, binding: String, admitted: () -> Unit,
        completion: (Result<Map<String, Any?>>) -> Unit) = rounds.finish(id, reviewId, binding, admitted, completion)
    fun concealRound(id: String, displayId: String, completion: (Boolean) -> Unit) =
        rounds.conceal(id, displayId, completion)
    fun roundResponseFrame(
        id: String,
        displayId: String,
        index: Int,
        originalUse: AndroidVaultStorageGate.Use,
        originalCurrent: () -> Boolean,
        completion: (Result<RoundResponseFrame>) -> Unit,
    ) = rounds.frame(id, displayId, index, originalUse, originalCurrent, completion)
    fun redisplayRound(id: String) = rounds.redisplay(id)
    fun cancelRoundScan(
        id: String,
        handle: String,
        ownerCurrent: () -> Boolean = { true },
        completion: (Result<SigningScanCancelOutcome>) -> Unit,
    ) = rounds.cancelScan(id, handle, ownerCurrent, completion)
    fun cancelCapturedRoundScan(
        id: String,
        handle: String,
        capture: ScanCaptureRecord,
        ownerCurrent: () -> Boolean = { true },
        completion: (Result<SigningScanCancelOutcome>) -> Unit,
    ) = rounds.cancelCapturedScan(id, handle, capture, ownerCurrent, completion)
    fun reconcileRoundScanCancellation(
        id: String,
        handle: String,
        outcome: SigningScanCancelOutcome,
        ownerCurrent: () -> Boolean,
    ) = rounds.reconcileScanCancellation(id, handle, outcome, ownerCurrent)
    fun cancelRoundReview(
        id: String,
        reviewId: String,
        completion: (Result<Boolean>) -> Unit,
    ) = rounds.cancelReview(id, reviewId, completion)
    fun terminateRound(id: String, completion: (Result<Boolean>) -> Unit) =
        rounds.terminate(id, completion)
    fun allowsCamera(handle: String) = rounds.allowsCamera(handle)
    fun scanFrame(handle: String, fragment: ByteArray) = rounds.scanFrame(handle, fragment)
    fun allowsTerminalResponse(handle: String) = rounds.allowsStopped(handle)
    fun cameraStopped(handle: String) = rounds.cameraStopped(handle)
    fun cancelHandle(handle: String) = rounds.cancelCamera(handle)
    fun rejectResourceLimit(handle: String) = rounds.cancelCamera(handle)
    fun interrupt() = rounds.interrupt()
    fun restoreKeepAwake() = rounds.restoreKeepAwake()
}
