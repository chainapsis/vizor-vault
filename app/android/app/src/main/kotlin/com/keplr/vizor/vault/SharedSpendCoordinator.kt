package com.keplr.vizor.vault

internal data class SharedSpendScanProgress(
    val complete: Boolean,
    val uniqueFragments: Int,
    val expectedFragments: Int,
    val lifetime: AndroidQrLifetime,
)

internal data class SharedSpendAdoption(
    val handle: String,
    val lifetime: AndroidQrLifetime,
    val stagedFinalCandidate: Boolean = false,
)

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
) {
    private val rounds = AndroidSigningRoundAdapter(
        scheduler,
        DirectSigningRoundNative,
        protected,
        foreground,
        registerCamera,
        clearCamera,
        event,
        beginKeepAwake = beginKeepAwake,
        endKeepAwake = endKeepAwake,
        approvalPresentationClear = approvalPresentationClear,
    )

    val hasOwner get() = rounds.hasOwner
    val hasCleanupFault get() = rounds.hasCleanupFault
    val reviewsPublicKeys get() = rounds.reviewsPublicKeys

    fun ownsRound(id: String) = rounds.owns(id)
    fun ownsUnifiedRound(id: String, handle: String) = rounds.ownsStage(id, handle)
    fun unifiedPresentationReady(id: String, handle: String) = rounds.presentationReady(id, handle)
    fun attachCapture(id: String, handle: String, capture: ScanCaptureRecord) =
        rounds.attachCapture(id, handle, capture)
    fun cameraLifetime(handle: String) = rounds.cameraLifetime(handle)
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
        completion: (Result<Map<String, Any?>>) -> Unit,
    ) = rounds.acknowledgeHidden(id, handle, completion)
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
        completion: (Result<Boolean>) -> Unit,
    ) = rounds.cancelScan(id, handle, completion)
    fun cancelCapturedRoundScan(
        id: String,
        handle: String,
        capture: ScanCaptureRecord,
        completion: (Result<Boolean>) -> Unit,
    ) = rounds.cancelCapturedScan(id, handle, capture, completion)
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
