package com.keplr.vizor.vault

/** Private platform packets; none of these capabilities cross MethodChannel. */
internal interface SigningRoundNative {
    fun begin(): ByteArray
    fun frame(scan: ByteArray, fragment: ByteArray): ByteArray
    fun stopped(scan: ByteArray): ByteArray
    fun hidden(hidden: ByteArray): ByteArray
    fun review(review: ByteArray): ByteArray
    fun prepareHidden(hidden: ByteArray): ByteArray?
    fun preparedReview(candidate: ByteArray): ByteArray?
    fun commitPrepared(candidate: ByteArray, binding: ByteArray): ByteArray?
    fun preparedState(candidate: ByteArray): ByteArray?
    fun abortPrepared(candidate: ByteArray): ByteArray?
    fun approve(review: ByteArray, binding: ByteArray, terminal: ByteArray): ByteArray
    fun rollback(lease: ByteArray): ByteArray
    fun redisplay(display: ByteArray, acknowledgement: ByteArray): ByteArray
    fun responseFrame(display: ByteArray, acknowledgement: ByteArray, index: Int): ByteArray
    fun selectedNetwork(): Int
    fun cancel(scan: ByteArray): Int
    fun conceal(request: ByteArray): Int
    fun terminate(terminal: ByteArray): Int
}

internal object DirectSigningRoundNative : SigningRoundNative {
    override fun begin() = NativeBridge.roundScanBegin()
    override fun frame(scan: ByteArray, fragment: ByteArray) = NativeBridge.roundScanFrame(scan, fragment)
    override fun stopped(scan: ByteArray) = NativeBridge.roundCameraStopped(scan)
    override fun hidden(hidden: ByteArray) = NativeBridge.roundAcknowledgeHidden(hidden)
    override fun review(review: ByteArray) = NativeBridge.vaultRoundReview(review)
    override fun prepareHidden(hidden: ByteArray) = NativeBridge.roundPrepareHidden(hidden)
    override fun preparedReview(candidate: ByteArray) = NativeBridge.roundPreparedReview(candidate)
    override fun commitPrepared(candidate: ByteArray, binding: ByteArray) =
        AndroidSessionSelection.process.admit(
            { NativeBridge.roundCommitPrepared(candidate, binding) },
            { it?.fill(0) },
        )
    override fun preparedState(candidate: ByteArray) = NativeBridge.roundPreparedState(candidate)
    override fun abortPrepared(candidate: ByteArray) = NativeBridge.roundAbortPrepared(candidate)
    override fun approve(review: ByteArray, binding: ByteArray, terminal: ByteArray) = NativeBridge.roundApproveObserved(review, binding, terminal)
    override fun rollback(lease: ByteArray) = NativeBridge.roundRollback(lease)
    override fun redisplay(display: ByteArray, acknowledgement: ByteArray) = NativeBridge.roundRedisplay(display, acknowledgement)
    override fun responseFrame(display: ByteArray, acknowledgement: ByteArray, index: Int) = NativeBridge.roundResponseFrame(display, acknowledgement, index)
    override fun selectedNetwork() = NativeBridge.signerNetwork()
    override fun cancel(scan: ByteArray) = NativeBridge.roundCancelIntake(scan)
    override fun conceal(request: ByteArray) = NativeBridge.roundConcealRequest(request)
    override fun terminate(terminal: ByteArray) = NativeBridge.roundTerminalCancel(terminal)
}
