package com.keplr.vizor.vault

import android.os.SystemClock

/** Private platform packets; none of these capabilities cross MethodChannel. */
internal interface SigningRoundNative {
    /** What Rust's one round is doing now, as a [RoundPhase]. */
    fun phase(): Int
    fun begin(): ByteArray
    fun frame(scan: ByteArray, fragment: ByteArray): ByteArray
    fun stopped(scan: ByteArray): ByteArray
    fun review(review: ByteArray): ByteArray
    fun prepareHidden(scan: ByteArray): ByteArray?
    fun preparedReview(candidate: ByteArray): ByteArray?
    fun commitPrepared(candidate: ByteArray, binding: ByteArray): ByteArray?
    fun approve(review: ByteArray, binding: ByteArray): ByteArray
    fun redisplay(display: ByteArray, acknowledgement: ByteArray): ByteArray
    fun responseFrame(display: ByteArray, acknowledgement: ByteArray, index: Int): ByteArray
}

internal object DirectSigningRoundNative : SigningRoundNative {
    override fun phase() = NativeBridge.roundPhase()
    override fun begin() = NativeBridge.roundScanBegin()
    override fun frame(scan: ByteArray, fragment: ByteArray) = NativeBridge.roundScanFrame(scan, fragment)
    override fun stopped(scan: ByteArray) = NativeBridge.roundCameraStopped(scan)
    override fun review(review: ByteArray) = NativeBridge.vaultRoundReview(review)
    override fun prepareHidden(scan: ByteArray) = NativeBridge.roundPrepareHidden(scan)
    override fun preparedReview(candidate: ByteArray) = NativeBridge.roundPreparedReview(candidate)
    override fun commitPrepared(candidate: ByteArray, binding: ByteArray) =
        AndroidSessionSelection.process.admit(
            { NativeBridge.roundCommitPrepared(candidate, binding) },
            { it?.fill(0) },
        )
    override fun approve(review: ByteArray, binding: ByteArray) =
        NativeBridge.roundApproveObserved(review, binding, SystemClock.elapsedRealtime())
    override fun redisplay(display: ByteArray, acknowledgement: ByteArray) = NativeBridge.roundRedisplay(display, acknowledgement, SystemClock.elapsedRealtime())
    override fun responseFrame(display: ByteArray, acknowledgement: ByteArray, index: Int) = NativeBridge.roundResponseFrame(display, acknowledgement, index)
}
