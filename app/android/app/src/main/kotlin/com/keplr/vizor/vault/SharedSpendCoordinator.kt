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

internal fun VaultFailure.signingRefusal(id: String): Map<String, Any?>? {
    val refusal = nativeStatus?.toInt()?.let { it in vaultRequestRefusalStatuses } ?: (code in vaultRequestRefusalFailures)
    if (!refusal) return null
    val result = signingErrorResult().toMutableMap()
    diagnostic?.let { result["diagnostic"] = it.wire() }
    return mapOf("version" to 1, "kind" to "sharedSpend", "id" to id, "phase" to "error", "result" to result)
}

/** Approval and response presentation of the one signing round. */
internal class AndroidSharedSpendCoordinator(
    scheduler: VaultScheduler,
    /** Runs the credential work of one approval and answers once it drained. */
    private val sign: (id: String, lease: ByteArray, completion: (Result<ByteArray>) -> Unit) -> Unit,
    request: (event: Int, arg: Long, reply: (Int) -> Unit) -> Unit,
    foreground: () -> Boolean,
    registerCamera: (String) -> Boolean,
    clearCamera: (String) -> Unit,
    event: (Map<String, Any?>) -> Unit,
    beginKeepAwake: (String) -> Boolean = { true },
    endKeepAwake: (String) -> Unit = {},
    private val approvalPresentationClear: (String) -> Boolean = { true },
    native: SigningRoundNative = DirectSigningRoundNative,
    ownerRetained: (String, Boolean) -> Boolean = { _, closing -> !closing },
    preparationAdmission: () -> Unit = {
        AndroidSessionSelection.process.refusal(Admit.OWNED, AdmissionFact.FOREGROUND)?.let { throw VaultFailure(it) }
    },
    jsonDecoder: ((ByteArray) -> Map<String, Any?>)? = null,
) : SigningRoundLifecycle(
    scheduler, native, request, foreground, registerCamera, clearCamera, event,
    jsonDecoder, beginKeepAwake, endKeepAwake, preparationAdmission, ownerRetained,
) {
    @Synchronized fun finishRound(id: String, reviewId: String, binding: String, admitted: () -> Unit = {},
        completion: (Result<Map<String, Any?>>) -> Unit) {
        scheduler.requireMain()
        if (!approvalPresentationClear(id)) return completion(failure(VaultFailureCode.BUSY))
        val current = operation?.takeIf { it.id == id && !it.ending && native.phase() == RoundPhase.REVIEW }
        val review = current?.review?.takeIf { it.id == reviewId && it.binding.hex() == binding }
        if (current == null || review == null) return completion(failure(VaultFailureCode.CANCELLED))
        if (!live(current)) return completion(failure(VaultFailureCode.INACTIVE))
        // Exact review authority confirms delivery. The scan alias has none over later work.
        current.scan?.erase(); current.scan = null
        val lease = try { approveReview(review).also { admitted() } } catch (failure: Exception) {
            return settleApproval(current, review, Result.failure(failure), false, completion)
        }
        try { sign(id, lease) { settleApproval(current, review, it, true, completion) } } finally { lease.fill(0) }
    }

    /** Closing the prompt or its expiry may keep the review. Rust decides. */
    private fun settleApproval(current: Operation, review: Review, result: Result<ByteArray>, prompted: Boolean,
        completion: (Result<Map<String, Any?>>) -> Unit) = scheduler.main {
        val error = result.exceptionOrNull()
        val keeps = synchronized(this) { prompted && retained(current) } &&
            (error as? VaultFailure)?.code in setOf(VaultFailureCode.CANCELLED, VaultFailureCode.EXPIRED)
        request(LifecycleEvent.ROUND_SETTLED, if (keeps) 1 else 0) { reply -> synchronized(this) {
            val replied = if (operation !== current || current.ending) failure(VaultFailureCode.CANCELLED)
                else if (reply == LifecycleReply.ROUND_RESPONSE) result.mapCatching { show(current, review, it) }
                else Result.failure(error ?: VaultFailure(VaultFailureCode.NATIVE))
            result.getOrNull()?.fill(0)
            val ended = operation === current && !current.ending && replied.isFailure && reply != LifecycleReply.ROUND_REVIEW
            if (!ended) return@synchronized completion(replied)
            // The event and credential completion can arrive in either order.
            (replied.exceptionOrNull() as? VaultFailure)?.signingRefusal(current.id)?.let { scheduler.main { event(it) } }
            if (reply == LifecycleReply.STORAGE) latchCleanupFault()
            close(current, LifecycleEvent.ROUND_END) { completion(replied) }
        } }
    }

    private fun show(current: Operation, review: Review, pair: ByteArray): Map<String, Any?> {
        requirePair(pair)
        current.response = Response(pair.copyOf(), review.requestDigest, review.binding.hex(),
            review.itemCount, review.canonicalBytes, review.frameCount)
        review.erase(); current.review = null
        return responseReply(current)
    }

    override fun responseReply(current: Operation): Map<String, Any?> {
        val response = current.response ?: fail(VaultFailureCode.CANCELLED)
        // Metadata alone can settle behind the cover. Frame reads still require foreground.
        if (!retained(current)) fail(VaultFailureCode.CANCELLED)
        val displayToken = response.pair.copyOfRange(0, 32)
        val acknowledgement = response.pair.copyOfRange(32, 64)
        val packet = try { native.redisplay(displayToken, acknowledgement) }
            finally { displayToken.fill(0); acknowledgement.fill(0) }
        try {
            if (packet.size !in 5..(ResponseLimits.maximumMetadataBytes + 4)) fail(VaultFailureCode.NATIVE)
            requireStatus(packet)
            val metadata = RoundResponseMetadata.parse(decodeObject(packet.copyOfRange(4, packet.size)),
                checkNotNull(current.nativeOperationId))
            if (metadata.requestDigest != response.requestDigest || metadata.aggregateReviewHash != response.reviewBinding ||
                metadata.itemCount != response.itemCount ||
                metadata.canonicalBytes != response.canonicalBytes || metadata.frameCount != response.frameCount ||
                response.metadata?.let { it != metadata } == true) fail(VaultFailureCode.NATIVE)
            response.metadata = metadata
            response.displayId = randomId()
            return mapOf("version" to 1, "id" to current.id, "phase" to "response", "displayId" to response.displayId,
                "frameCount" to metadata.frameCount, "coarserFrameCounts" to metadata.coarserFrameCounts,
                "repairFrameCount" to metadata.repairFrameCount)
        } finally { packet.fill(0) }
    }

    /** Hides at once. The answer waits for a frame worker that still runs. */
    fun concealRound(id: String, displayId: String, completion: (Boolean) -> Unit) {
        val hidden = synchronized(this) {
            operation?.takeIf { it.id == id }?.response?.takeIf { it.displayId == displayId }?.also { it.displayId = null } != null
        }
        if (!hidden) return completion(false)
        request(LifecycleEvent.ROUND_HIDE, 0) { completion(it == LifecycleReply.ROUND_HIDDEN) }
    }

    @Synchronized fun redisplayRound(id: String): Result<Map<String, Any?>> = runCatching {
        val current = operation?.takeIf { it.id == id && !it.ending } ?: fail(VaultFailureCode.CANCELLED)
        if (current.scan != null || current.review != null || current.frameRunning) fail(VaultFailureCode.BUSY)
        if (!live(current)) fail(VaultFailureCode.INACTIVE)
        responseReply(current)
    }

    @Synchronized fun roundResponseFrame(
        id: String, displayId: String, index: Int, originalUse: AndroidVaultStorageGate.Use,
        originalCurrent: () -> Boolean, completion: (Result<RoundResponseFrame>) -> Unit,
    ) {
        scheduler.requireMain()
        val current = operation?.takeIf { it.id == id }
        val response = current?.response
        val metadata = response?.metadata
        val refusal = when {
            current == null || response == null || metadata == null || response.displayId != displayId ||
                !originalCurrent() || !retained(current) || metadata.countForSlot(index) == null -> VaultFailureCode.CANCELLED
            !live(current) -> VaultFailureCode.INACTIVE
            current.frameRunning -> VaultFailureCode.BUSY
            else -> null
        }
        if (refusal != null || current == null || response == null || metadata == null) {
            try { completion(failure(refusal ?: VaultFailureCode.CANCELLED)) } finally { originalUse.close() }
            return
        }
        current.frameRunning = true
        val display = response.pair.copyOfRange(0, 32)
        val acknowledgement = response.pair.copyOfRange(32, 64)
        fun acknowledged() {
            current.frameRunning = false
            // A destroyed Activity may already have abandoned its exact
            // root. Keep this child until pending native cleanup also ACKs.
            if (operation === current && current.ending) current.onClosed.add { originalUse.close() }
            else originalUse.close()
        }
        try { scheduler.worker {
            val result = try { runCatching { native.responseFrame(display, acknowledgement, index) } }
                finally { display.fill(0); acknowledgement.fill(0) }
            scheduler.main {
                synchronized(this) {
                    var produced: RoundResponseFrame? = null
                    val reply = result.mapCatching { packet ->
                        try {
                            if (operation !== current || current.response !== response || response.displayId != displayId ||
                                !originalCurrent() || !retained(current)) fail(VaultFailureCode.CANCELLED)
                            produced = parseRoundResponseFrame(packet, index, metadata)
                            if (!live(current)) fail(VaultFailureCode.INACTIVE)
                            checkNotNull(produced)
                        } finally { packet.fill(0) }
                    }
                    try { completion(reply) } finally { produced?.close(); acknowledged() }
                }
            }
        } } catch (failure: Throwable) {
            display.fill(0); acknowledgement.fill(0)
            try { completion(Result.failure(failure)) } finally { acknowledged() }
        }
    }
}
