package com.chainapsis.seal

import org.json.JSONArray
import org.json.JSONObject
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import java.security.SecureRandom
import java.util.Locale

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
internal data class SharedSpendResponse(val displayId: String, val frameCount: Int, val lifetime: AndroidQrLifetime)
private data class SharedSpendPhase(val value: Int, val lifetime: AndroidQrLifetime)

internal enum class SharedSpendProfile(val nativeValue: Int, val wireName: String) {
    SHARED_SPEND(1, "shared_spend_v2"),
    LINKED_TEX_V1(2, "linked_tex_v1"),
    TRANSPARENT_OPERATION_V1(3, "transparent_operation_v1"),
    INDEPENDENT_BATCH(4, "independent_transaction_batch_v1");

    val usesGenericNativeLifetime get() = this != SHARED_SPEND

    companion object {
        fun fromNative(value: Int): SharedSpendProfile? = entries
            .singleOrNull { it.nativeValue == value }
            ?.takeIf { it == SHARED_SPEND || it == INDEPENDENT_BATCH }
    }
}

internal class TransparentOperationBinding private constructor(
    private val encoded: ByteArray,
) : SharedSpendApprovalBinding {
    override val profile = SharedSpendProfile.TRANSPARENT_OPERATION_V1
    override val handleHex get() = encoded.copyOfRange(0, 32).hex()

    override fun matches(value: Map<*, *>): Boolean {
        if (value.keys != FIELD_NAMES.toSet() || value["profile"] != profile.wireName) return false
        val candidate = ByteArray(BYTES)
        return try {
            BINARY_FIELDS.forEachIndexed { index, name ->
                val hex = value[name] as? String ?: return false
                if (!hex.decodeLowerHex(candidate, index * 32)) return false
            }
            encoded.contentEquals(candidate)
        } finally { candidate.fill(0) }
    }

    override fun channelValue(): Map<String, String> = buildMap {
        put("profile", profile.wireName)
        BINARY_FIELDS.forEachIndexed { index, name ->
            put(name, encoded.copyOfRange(index * 32, index * 32 + 32).hex())
        }
    }

    override fun <T> withBytes(body: (ByteArray) -> T): T = body(encoded)
    override fun close() = encoded.fill(0)

    companion object {
        const val BYTES = 3 * 32
        val BINARY_FIELDS = listOf("handle", "operationDigest", "reviewHash")
        val FIELD_NAMES = listOf("profile") + BINARY_FIELDS
        fun parse(bytes: ByteArray): TransparentOperationBinding? =
            bytes.takeIf { it.size == BYTES && it.any { byte -> byte != 0.toByte() } }
                ?.let { TransparentOperationBinding(it.copyOf()) }
    }
}

internal sealed interface SharedSpendApprovalBinding : AutoCloseable {
    val profile: SharedSpendProfile
    val handleHex: String
    fun matches(value: Map<*, *>): Boolean
    fun channelValue(): Map<String, String>
    fun <T> withBytes(body: (ByteArray) -> T): T
}

internal class SharedSpendBinding private constructor(
    private val encoded: ByteArray,
) : SharedSpendApprovalBinding {
    override val profile = SharedSpendProfile.SHARED_SPEND
    override val handleHex get() = encoded.copyOfRange(0, 32).hex()

    override fun matches(value: Map<*, *>): Boolean {
        if (value.keys != FIELD_NAMES.toSet()) return false
        val candidate = ByteArray(BYTES)
        return try {
            FIELD_NAMES.forEachIndexed { index, name ->
                val hex = value[name] as? String ?: return false
                if (!hex.decodeLowerHex(candidate, index * 32)) return false
            }
            encoded.contentEquals(candidate)
        } finally {
            candidate.fill(0)
        }
    }

    override fun channelValue(): Map<String, String> = FIELD_NAMES.mapIndexed { index, name ->
        name to encoded.copyOfRange(index * 32, index * 32 + 32).hex()
    }.toMap()

    override fun <T> withBytes(body: (ByteArray) -> T): T = body(encoded)

    override fun close() = encoded.fill(0)

    companion object {
        const val BYTES = 7 * 32
        val FIELD_NAMES = listOf(
            "handle", "requestId", "requestDigest", "accountCommitment",
            "reviewHash", "effectHash", "shieldedSighash",
        )

        fun parse(bytes: ByteArray): SharedSpendBinding? =
            bytes.takeIf { it.size == BYTES && it.any { byte -> byte != 0.toByte() } }
                ?.let { SharedSpendBinding(it.copyOf()) }
    }
}

internal class LinkedTexBinding private constructor(
    private val encoded: ByteArray,
) : SharedSpendApprovalBinding {
    override val profile = SharedSpendProfile.LINKED_TEX_V1
    override val handleHex get() = encoded.copyOfRange(0, 32).hex()

    override fun matches(value: Map<*, *>): Boolean {
        if (value.keys != FIELD_NAMES.toSet()) return false
        if (value["profile"] != profile.wireName) return false
        val candidate = ByteArray(BYTES)
        return try {
            BINARY_FIELDS.forEachIndexed { index, name ->
                val hex = value[name] as? String ?: return false
                if (!hex.decodeLowerHex(candidate, index * 32)) return false
            }
            encoded.contentEquals(candidate)
        } finally {
            candidate.fill(0)
        }
    }

    override fun channelValue(): Map<String, String> = buildMap {
        put("profile", profile.wireName)
        BINARY_FIELDS.forEachIndexed { index, name ->
            put(name, encoded.copyOfRange(index * 32, index * 32 + 32).hex())
        }
    }

    override fun <T> withBytes(body: (ByteArray) -> T): T = body(encoded)
    override fun close() = encoded.fill(0)

    companion object {
        const val BYTES = 3 * 32
        val BINARY_FIELDS = listOf("handle", "linkedDigest", "reviewHash")
        val FIELD_NAMES = listOf("profile") + BINARY_FIELDS

        fun parse(bytes: ByteArray): LinkedTexBinding? =
            bytes.takeIf { it.size == BYTES && it.any { byte -> byte != 0.toByte() } }
                ?.let { LinkedTexBinding(it.copyOf()) }
    }
}

internal class IndependentBatchBinding private constructor(
    private val encoded: ByteArray,
) : SharedSpendApprovalBinding {
    override val profile = SharedSpendProfile.INDEPENDENT_BATCH
    override val handleHex get() = encoded.copyOfRange(0, 32).hex()

    override fun matches(value: Map<*, *>): Boolean {
        if (value.keys != FIELD_NAMES.toSet() || value["profile"] != profile.wireName) return false
        val candidate = ByteArray(BYTES)
        return try {
            BINARY_FIELDS.forEachIndexed { index, name ->
                val hex = value[name] as? String ?: return false
                if (!hex.decodeLowerHex(candidate, index * 32)) return false
            }
            encoded.contentEquals(candidate)
        } finally { candidate.fill(0) }
    }

    override fun channelValue(): Map<String, String> = buildMap {
        put("profile", profile.wireName)
        BINARY_FIELDS.forEachIndexed { index, name ->
            put(name, encoded.copyOfRange(index * 32, index * 32 + 32).hex())
        }
    }

    override fun <T> withBytes(body: (ByteArray) -> T): T = body(encoded)
    override fun close() = encoded.fill(0)

    companion object {
        const val BYTES = 3 * 32
        val BINARY_FIELDS = listOf("handle", "batchDigest", "reviewHash")
        val FIELD_NAMES = listOf("profile") + BINARY_FIELDS

        fun parse(bytes: ByteArray): IndependentBatchBinding? =
            bytes.takeIf { it.size == BYTES && it.any { byte -> byte != 0.toByte() } }
                ?.let { IndependentBatchBinding(it.copyOf()) }
    }
}

internal data class SharedSpendReview(
    val binding: SharedSpendApprovalBinding,
    val review: Map<String, Any?>,
)

internal data class SharedSpendFrame(
    val index: Int,
    val count: Int,
    val size: Int,
    val modules: String,
)

internal interface SharedSpendNative {
    fun beginScan(): ByteArray
    fun scanFrame(handle: ByteArray, fragment: ByteArray): ByteArray
    fun cameraStopped(handle: ByteArray): Int
    fun phase(token: ByteArray): ByteArray
    fun requestProfile(token: ByteArray): Int
    fun begin(profile: SharedSpendProfile, binding: ByteArray): ByteArray
    fun status(profile: SharedSpendProfile, lease: ByteArray): Int
    fun abort(profile: SharedSpendProfile, lease: ByteArray): Int
    fun rollback(profile: SharedSpendProfile, lease: ByteArray): ByteArray
    fun cancelHandle(handle: ByteArray): Int
    fun render(profile: SharedSpendProfile, lease: ByteArray, response: ByteArray): ByteArray
}

internal object DirectSharedSpendNative : SharedSpendNative {
    override fun beginScan() = NativeBridge.spendScanBegin()
    override fun scanFrame(handle: ByteArray, fragment: ByteArray) = NativeBridge.spendScanFrame(handle, fragment)
    override fun cameraStopped(handle: ByteArray) = NativeBridge.spendCameraStopped(handle)
    override fun phase(token: ByteArray) = NativeBridge.spendPhase(token)
    override fun requestProfile(token: ByteArray) = NativeBridge.spendRequestProfile(token)
    override fun begin(profile: SharedSpendProfile, binding: ByteArray) = when (profile) {
        SharedSpendProfile.SHARED_SPEND -> NativeBridge.spendBegin(binding)
        SharedSpendProfile.INDEPENDENT_BATCH -> NativeBridge.spendBeginIndependentBatch(binding)
        SharedSpendProfile.LINKED_TEX_V1,
        SharedSpendProfile.TRANSPARENT_OPERATION_V1 -> throw VaultFailure(VaultFailureCode.UNSUPPORTED_REQUEST)
    }
    override fun status(profile: SharedSpendProfile, lease: ByteArray) = when (profile) {
        SharedSpendProfile.SHARED_SPEND -> NativeBridge.spendStatus(lease)
        SharedSpendProfile.INDEPENDENT_BATCH -> NativeBridge.nativeOperationStatus(lease)
        SharedSpendProfile.LINKED_TEX_V1,
        SharedSpendProfile.TRANSPARENT_OPERATION_V1 -> throw VaultFailure(VaultFailureCode.UNSUPPORTED_REQUEST)
    }
    override fun abort(profile: SharedSpendProfile, lease: ByteArray) = when (profile) {
        SharedSpendProfile.SHARED_SPEND -> NativeBridge.spendAbort(lease)
        SharedSpendProfile.INDEPENDENT_BATCH -> NativeBridge.abortNativeOperation(lease, 1)
        SharedSpendProfile.LINKED_TEX_V1,
        SharedSpendProfile.TRANSPARENT_OPERATION_V1 -> throw VaultFailure(VaultFailureCode.UNSUPPORTED_REQUEST)
    }
    override fun rollback(profile: SharedSpendProfile, lease: ByteArray) = when (profile) {
        SharedSpendProfile.SHARED_SPEND -> NativeBridge.spendRollback(lease)
        SharedSpendProfile.INDEPENDENT_BATCH -> NativeBridge.rollbackNativeOperation(lease)
        SharedSpendProfile.LINKED_TEX_V1,
        SharedSpendProfile.TRANSPARENT_OPERATION_V1 -> throw VaultFailure(VaultFailureCode.UNSUPPORTED_REQUEST)
    }
    override fun cancelHandle(handle: ByteArray) = NativeBridge.cancelNativeHandle(handle)
    override fun render(profile: SharedSpendProfile, lease: ByteArray, response: ByteArray) = when (profile) {
        SharedSpendProfile.SHARED_SPEND -> NativeBridge.spendRenderResponse(lease, response)
        SharedSpendProfile.INDEPENDENT_BATCH -> NativeBridge.renderNativeResponse(lease, response)
        SharedSpendProfile.LINKED_TEX_V1,
        SharedSpendProfile.TRANSPARENT_OPERATION_V1 -> throw VaultFailure(VaultFailureCode.UNSUPPORTED_REQUEST)
    }
}

/** The storage owner implements this without exposing decrypted bytes. */
internal interface SharedSpendProtectedAccess {
    fun review(profile: SharedSpendProfile, handle: ByteArray, deadline: Long, completion: (Result<ByteArray>) -> Unit)
    fun finish(
        id: String,
        profile: SharedSpendProfile,
        lease: ByteArray,
        deadline: Long,
        completion: (Result<ByteArray>) -> Unit,
    )
    fun finishRound(
        id: String, lease: ByteArray, requestRetire: ByteArray, terminal: ByteArray, deadline: Long,
        completion: (Result<ByteArray>) -> Unit,
    ) { completion(Result.failure(VaultFailure(VaultFailureCode.NATIVE))) }
    fun cancel(completion: ((Result<Unit>) -> Unit)? = null)
}

internal class AndroidSharedSpendCoordinator(
    private val scheduler: VaultScheduler,
    private val native: SharedSpendNative,
    private val protected: SharedSpendProtectedAccess,
    private val foreground: () -> Boolean,
    private val registerCamera: (String) -> Boolean,
    private val clearCamera: (String) -> Unit,
    private val event: (Map<String, Any?>) -> Unit,
    private val reviewDecoder: (SharedSpendProfile, ByteArray) -> SharedSpendReview? = ::parseSigningReview,
    private val displayDecoder: (SharedSpendProfile, ByteArray, SharedSpendApprovalBinding) -> List<SharedSpendFrame>? = ::parseSigningDisplay,
    private val beginKeepAwake: (String) -> Boolean = { true },
    private val endKeepAwake: (String) -> Unit = {},
    private val approvalPresentationClear: (String) -> Boolean = { true },
) {
    private enum class Phase { SCANNING, CAPTURE_STOPPING, CAPTURE_STOPPED, REVIEW_AUTH, REVIEW, SIGN_AUTH, RESPONSE, RETIRING }
    private class Operation(val id: String, val handle: ByteArray, var lifetime: AndroidQrLifetime) {
        var phase = Phase.SCANNING
        var profile: SharedSpendProfile? = null
        var binding: SharedSpendApprovalBinding? = null
        var lease: ByteArray? = null
        var displayId: String? = null
        var frames: List<SharedSpendFrame>? = null
        var timer: AutoCloseable? = null
        var capture: ScanCaptureRecord? = null
        var captureBinding: SelectedScanBinding? = null
        var uniqueFragments = 0
        var expectedFragments = 0
        val cleanupWaiters = mutableListOf<(Result<Boolean>) -> Unit>()
    }

    private var operation: Operation? = null
    private var cleanupFault = false
    private val rounds = AndroidSigningRoundAdapter(scheduler, DirectSigningRoundNative, protected,
        foreground, registerCamera, clearCamera, event,
        beginKeepAwake = beginKeepAwake, endKeepAwake = endKeepAwake, approvalPresentationClear = approvalPresentationClear)
    val hasOwner get() = synchronized(this) { operation != null || rounds.hasOwner }
    val hasCleanupFault get() = synchronized(this) { cleanupFault || rounds.hasCleanupFault }
    fun ownsRound(id: String) = rounds.owns(id)
    fun ownsUnifiedRound(id: String, handle: String) = rounds.ownsStage(id, handle)
    fun ownsUnifiedSpend(id: String, handle: String) = synchronized(this) {
        operation?.let { it.id == id && it.handle.hex() == handle && it.captureBinding != null } == true
    }
    fun unifiedPresentationReady(id: String, handle: String) = rounds.presentationReady(id, handle)
    fun attachCapture(id: String, handle: String, capture: ScanCaptureRecord): Boolean =
        if (rounds.ownsCamera(handle)) rounds.attachCapture(id, handle, capture)
        else operation?.let { it.id == id && it.handle.hex() == handle } == true
    fun cameraLifetime(handle: String) = if (rounds.ownsCamera(handle)) rounds.cameraLifetime(handle)
        else operation?.takeIf { it.handle.hex() == handle }?.lifetime
    @Synchronized fun adoptUnifiedRound(id: String, first: UnifiedRoundAdoption, capture: ScanCaptureRecord,
        activate: Boolean): Result<SharedSpendAdoption> {
        if (operation != null) {
            cleanupFault = true
            rounds.rejectUnified(first.scan)
            return Result.failure(VaultFailure(VaultFailureCode.STORAGE))
        }
        return rounds.adoptInitial(id, first, capture, activate)
    }
    @Synchronized fun adoptUnifiedSpend(
        id: String,
        first: UnifiedSpendAdoption,
        capture: ScanCaptureRecord,
        activate: Boolean,
    ): Result<SharedSpendAdoption> = runCatching {
        scheduler.requireMain()
        if (operation != null || rounds.hasOwner || cleanupFault) {
            if (runCatching { native.cancelHandle(first.scan) }.getOrNull() !in setOf(0, 2, 5)) {
                cleanupFault = true
            }
            throw VaultFailure(if (cleanupFault) VaultFailureCode.STORAGE else VaultFailureCode.BUSY)
        }
        val active = activate && foreground()
        val awake = active && runCatching { beginKeepAwake(id) }.getOrDefault(false)
        if (!active || !awake) {
            if (runCatching { native.cancelHandle(first.scan) }.getOrNull() !in setOf(0, 2, 5)) {
                cleanupFault = true
            }
            throw VaultFailure(if (cleanupFault) VaultFailureCode.STORAGE else
                if (!active) VaultFailureCode.CANCELLED else VaultFailureCode.BUSY)
        }
        val handle = first.scan.copyOf()
        val alias = handle.hex()
        val profile = if (first.complete) {
            val nativeProfile = runCatching { native.requestProfile(handle) }.getOrNull()
            SharedSpendProfile.fromNative(nativeProfile ?: -1) ?: run {
                if (runCatching { native.cancelHandle(handle) }.getOrNull() !in setOf(0, 2, 5)) {
                    cleanupFault = true
                }
                handle.fill(0)
                endKeepAwake(id)
                throw VaultFailure(if (cleanupFault) VaultFailureCode.STORAGE else
                    if (nativeProfile in setOf(2, 3)) VaultFailureCode.UNSUPPORTED_REQUEST else VaultFailureCode.NATIVE)
            }
        } else null
        val key = try {
            capture.selectRequest(
                capture.source,
                alias,
                first.unique,
                first.expected,
                first.lifetime,
                SelectedScanTransportBounds.SPEND,
            )
        } catch (failure: Exception) {
            if (runCatching { native.cancelHandle(handle) }.getOrNull() !in setOf(0, 2, 5)) {
                cleanupFault = true
            }
            handle.fill(0)
            endKeepAwake(id)
            throw if (cleanupFault) VaultFailure(VaultFailureCode.STORAGE) else failure
        }
        val current = Operation(id, handle, first.lifetime).also {
            it.capture = capture
            it.captureBinding = key
            it.uniqueFragments = first.unique
            it.expectedFragments = first.expected
            it.profile = profile
            it.phase = if (first.complete) Phase.CAPTURE_STOPPING else Phase.SCANNING
            operation = it
        }
        try {
            arm(current)
            SharedSpendAdoption(alias, first.lifetime)
        } catch (failure: Exception) {
            retire(current, (failure as? VaultFailure)?.code ?: VaultFailureCode.STORAGE)
            throw failure
        }
    }

    @Synchronized fun cancelUnifiedSpend(
        id: String,
        handle: String,
        completion: (Result<Unit>) -> Unit,
    ) {
        scheduler.requireMain()
        val current = operation?.takeIf {
            it.id == id && it.handle.hex() == handle && it.captureBinding != null
        }
        if (current == null) {
            completion(Result.success(Unit))
            return
        }
        current.cleanupWaiters.add { completion(it.map { Unit }) }
        retire(current, VaultFailureCode.CANCELLED)
    }
    @Synchronized fun startRound(id: String): Result<SharedSpendAdoption> {
        if (operation != null) return Result.failure(VaultFailure(VaultFailureCode.BUSY))
        return rounds.start(id)
    }
    fun acknowledgeRoundHidden(id: String, handle: String, completion: (Result<Map<String, Any?>>) -> Unit) = rounds.acknowledgeHidden(id, handle, completion)
    fun finishRound(id: String, reviewId: String, binding: String, completion: (Result<Map<String, Any?>>) -> Unit) =
        rounds.finish(id, reviewId, binding, completion)
    fun concealRound(id: String, displayId: String, completion: (Boolean) -> Unit) = rounds.conceal(id, displayId, completion)
    fun roundResponseFrame(
        id: String, displayId: String, index: Int, originalUse: AndroidVaultStorageGate.Use,
        originalCurrent: () -> Boolean, completion: (Result<RoundResponseFrame>) -> Unit,
    ) = rounds.frame(id, displayId, index, originalUse, originalCurrent, completion)
    fun redisplayRound(id: String) = rounds.redisplay(id)
    fun cancelRoundScan(id: String, handle: String, completion: (Result<Boolean>) -> Unit) = rounds.cancelScan(id, handle, completion)
    fun cancelCapturedRoundScan(id: String, handle: String, capture: ScanCaptureRecord, completion: (Result<Boolean>) -> Unit) =
        rounds.cancelCapturedScan(id, handle, capture, completion)
    fun cancelRoundReview(id: String, reviewId: String, completion: (Result<Boolean>) -> Unit) = rounds.cancelReview(id, reviewId, completion)
    fun terminateRound(id: String, completion: (Result<Boolean>) -> Unit) = rounds.terminate(id, completion)

    @Synchronized fun start(id: String): Result<SharedSpendAdoption> {
        scheduler.requireMain()
        if (cleanupFault) return Result.failure(VaultFailure(VaultFailureCode.STORAGE))
        if (operation != null || rounds.hasOwner) return Result.failure(VaultFailure(VaultFailureCode.BUSY))
        if (!foreground()) return Result.failure(VaultFailure(VaultFailureCode.INACTIVE))
        val packet = runCatching { native.beginScan() }.getOrElse {
            return Result.failure(VaultFailure(VaultFailureCode.NATIVE))
        }
        val parsed = parseScanPacket(packet, expectedHandle = null)
        packet.fill(0)
        if (parsed == null || parsed.first.complete) return Result.failure(VaultFailure(VaultFailureCode.NATIVE))
        val handle = parsed.second
        val hex = handle.hex()
        if (!runCatching { registerCamera(hex) }.getOrDefault(false)) {
            native.cancelHandle(handle)
            handle.fill(0)
            return Result.failure(VaultFailure(VaultFailureCode.BUSY))
        }
        val phase = nativePhase(handle, 1) ?: run {
            native.cancelHandle(handle)
            handle.fill(0)
            return Result.failure(VaultFailure(VaultFailureCode.NATIVE))
        }
        val current = Operation(id, handle, phase.lifetime)
        operation = current
        arm(current)
        if (!beginKeepAwake(id)) {
            retire(current, VaultFailureCode.BUSY)
            return Result.failure(VaultFailure(VaultFailureCode.BUSY))
        }
        return Result.success(SharedSpendAdoption(hex, phase.lifetime))
    }

    @Synchronized fun allowsCamera(handle: String): Boolean {
        if (rounds.ownsCamera(handle)) return rounds.allowsCamera(handle)
        val current = operation ?: return false
        return current.phase == Phase.SCANNING && current.handle.hex() == handle && active(current) == null
    }

    @Synchronized fun scanFrame(handle: String, fragment: ByteArray): Result<SharedSpendScanProgress> {
        if (rounds.ownsCamera(handle)) return rounds.scanFrame(handle, fragment)
        val current = operation
            ?.takeIf { it.phase == Phase.SCANNING && it.handle.hex() == handle }
            ?: return Result.failure(VaultFailure(VaultFailureCode.CANCELLED))
        active(current)?.let { retire(current, it); return Result.failure(VaultFailure(it)) }
        val packet = runCatching { native.scanFrame(current.handle, fragment) }.getOrElse {
            retire(current, VaultFailureCode.NATIVE)
            return Result.failure(VaultFailure(VaultFailureCode.NATIVE))
        }
        active(current)?.let {
            packet.fill(0)
            retire(current, it)
            return Result.failure(VaultFailure(it))
        }
        if (isCanonicalResourceLimitPacket(packet)) {
            packet.fill(0)
            retire(current, VaultFailureCode.RESOURCE_LIMIT)
            return Result.failure(VaultFailure(VaultFailureCode.RESOURCE_LIMIT))
        }
        if (isCanonicalUnsupportedAddressPacket(packet)) {
            packet.fill(0)
            retire(current, VaultFailureCode.UNSUPPORTED_ADDRESS)
            return Result.failure(VaultFailure(VaultFailureCode.UNSUPPORTED_ADDRESS))
        }
        if (isCanonicalConsensusBranchExpiryPacket(packet)) {
            packet.fill(0)
            retire(current, VaultFailureCode.CONSENSUS_BRANCH_EXPIRY)
            return Result.failure(VaultFailure(VaultFailureCode.CONSENSUS_BRANCH_EXPIRY))
        }
        if (isCanonicalOneTimeVerificationDisabledPacket(packet)) {
            packet.fill(0)
            retire(current, VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED)
            return Result.failure(VaultFailure(VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED))
        }
        canonicalProtocolFailure(packet)?.let { failure ->
            packet.fill(0)
            retire(current, failure)
            return Result.failure(VaultFailure(failure))
        }
        val parsed = parseScanPacket(packet, current.handle)
        packet.fill(0)
        if (parsed == null) {
            retire(current, VaultFailureCode.NATIVE)
            return Result.failure(VaultFailure(VaultFailureCode.NATIVE))
        }
        val phase = nativePhase(current.handle, if (parsed.first.complete) 2 else 1)
        if (phase == null) {
            retire(current, VaultFailureCode.NATIVE)
            return Result.failure(VaultFailure(VaultFailureCode.NATIVE))
        }
        current.lifetime = current.lifetime.tightenedPhase(phase.lifetime) ?: run {
            retire(current, VaultFailureCode.NATIVE)
            return Result.failure(VaultFailure(VaultFailureCode.NATIVE))
        }
        arm(current)
        val progress = parsed.first.copy(lifetime = current.lifetime)
        // A complete C/JNI packet carries 0/0, not a new progress sample.
        // Keep the last observed counters for the selected scanReady snapshot.
        if (!progress.complete) {
            current.uniqueFragments = progress.uniqueFragments
            current.expectedFragments = progress.expectedFragments
        }
        val channelLifetime = progress.lifetime.channelValue(scheduler.now()) ?: run {
            retire(current, VaultFailureCode.EXPIRED)
            return Result.failure(VaultFailure(VaultFailureCode.EXPIRED))
        }
        if (progress.complete) {
            val nativeProfile = runCatching { native.requestProfile(current.handle) }.getOrNull()
            val profile = nativeProfile?.let(SharedSpendProfile::fromNative)
            if (profile == null) {
                val failure = if (nativeProfile in setOf(2, 3)) {
                    VaultFailureCode.UNSUPPORTED_REQUEST
                } else VaultFailureCode.NATIVE
                retire(current, failure)
                return Result.failure(VaultFailure(failure))
            }
            current.profile = profile
            current.phase = Phase.CAPTURE_STOPPING
        }
        else emit(current, "scanProgress", mapOf(
            "uniqueFragments" to progress.uniqueFragments,
            "expectedFragments" to progress.expectedFragments,
            "lifetime" to channelLifetime,
        ))
        return Result.success(progress)
    }

    @Synchronized fun awaitingCaptureStop(handle: String): Boolean =
        operation?.let { it.phase == Phase.CAPTURE_STOPPING && it.handle.hex() == handle } == true

    /** Allows delivery of the one terminal scan response without reopening
     * admission for another camera frame. */
    @Synchronized fun allowsTerminalResponse(handle: String): Boolean {
        if (rounds.ownsCamera(handle)) return rounds.allowsStopped(handle)
        val current = operation ?: return false
        return current.phase == Phase.CAPTURE_STOPPING && current.handle.hex() == handle &&
            active(current) == null
    }

    @Synchronized fun cameraStopped(handle: String): Boolean {
        if (rounds.ownsCamera(handle)) return rounds.cameraStopped(handle)
        scheduler.requireMain()
        val current = operation?.takeIf {
            it.phase == Phase.CAPTURE_STOPPING && it.handle.hex() == handle
        } ?: return false
        active(current)?.let { retire(current, it); return false }
        if (native.cameraStopped(current.handle) != 0) {
            retire(current, VaultFailureCode.NATIVE)
            return false
        }
        clearCamera(handle)
        current.phase = Phase.CAPTURE_STOPPED
        val phase = nativePhase(current.handle, 3) ?: run {
            retire(current, VaultFailureCode.NATIVE)
            return false
        }
        current.lifetime = phase.lifetime
        arm(current)
        val channelLifetime = phase.lifetime.channelValue(scheduler.now()) ?: run {
            retire(current, VaultFailureCode.EXPIRED)
            return false
        }
        emit(current, "scanReady", mapOf(
            "handle" to handle,
            "lifetime" to channelLifetime,
        ))
        return true
    }

    @Synchronized fun acknowledgeCaptureHidden(
        id: String,
        completion: ((Result<Map<String, Any?>>) -> Unit)? = null,
    ): Boolean {
        scheduler.requireMain()
        val current = operation?.takeIf { it.id == id && it.phase == Phase.CAPTURE_STOPPED } ?: return false
        active(current)?.let { retire(current, it); return false }
        val profile = current.profile ?: return false
        val phase = nativePhase(current.handle, 3) ?: run {
            retire(current, VaultFailureCode.NATIVE)
            return false
        }
        current.lifetime = current.lifetime.tightenedPhase(phase.lifetime) ?: run {
            retire(current, VaultFailureCode.NATIVE)
            return false
        }
        arm(current)
        val actionDeadline = current.lifetime.protectedActionDeadline(scheduler.now()) ?: run {
            retire(current, VaultFailureCode.EXPIRED)
            return false
        }
        current.phase = Phase.REVIEW_AUTH
        protected.review(profile, current.handle.copyOf(), actionDeadline) { result ->
            scheduler.requireMain()
            synchronized(this) {
                if (operation !== current || current.phase != Phase.REVIEW_AUTH) {
                    result.getOrNull()?.fill(0)
                    return@synchronized
                }
                val failure = active(current) ?: result.exceptionOrNull()?.let(::failureCode)
                if (failure != null) {
                    result.getOrNull()?.fill(0)
                    retire(current, failure)
                    completion?.invoke(Result.failure(VaultFailure(failure)))
                    return@synchronized
                }
                val review = result.getOrNull()?.let { reviewDecoder(profile, it) }
                result.getOrNull()?.fill(0)
                if (review == null || review.binding.handleHex != current.handle.hex()) {
                    review?.binding?.close()
                    retire(current, VaultFailureCode.NATIVE)
                    completion?.invoke(Result.failure(VaultFailure(VaultFailureCode.NATIVE)))
                    return@synchronized
                }
                current.binding = review.binding
                current.phase = Phase.REVIEW
                val phase = nativePhase(current.handle, 5)
                if (phase == null) {
                    review.binding.close()
                    current.binding = null
                    retire(current, VaultFailureCode.NATIVE)
                    completion?.invoke(Result.failure(VaultFailure(VaultFailureCode.NATIVE)))
                    return@synchronized
                }
                current.lifetime = phase.lifetime
                arm(current)
                val channelLifetime = phase.lifetime.channelValue(scheduler.now()) ?: run {
                    retire(current, VaultFailureCode.EXPIRED)
                    completion?.invoke(Result.failure(VaultFailure(VaultFailureCode.EXPIRED)))
                    return@synchronized
                }
                val reviewResult = mutableMapOf<String, Any?>(
                    "binding" to review.binding.channelValue(),
                    "review" to review.review,
                    "lifetime" to channelLifetime,
                )
                if (profile != SharedSpendProfile.SHARED_SPEND) {
                    reviewResult["profile"] = profile.wireName
                }
                if (completion == null) emit(current, "review", reviewResult)
                else completion.invoke(Result.success(mapOf(
                    "version" to 1,
                    "kind" to "sharedSpend",
                    "id" to current.id,
                    "phase" to "review",
                    "result" to reviewResult,
                )))
            }
        }
        return completion != null || operation === current && current.phase in setOf(Phase.REVIEW_AUTH, Phase.REVIEW)
    }

    @Synchronized fun finish(id: String, binding: Map<*, *>, completion: (Result<SharedSpendResponse>) -> Unit) {
        scheduler.requireMain()
        if (!approvalPresentationClear(id)) { completion(Result.failure(VaultFailure(VaultFailureCode.BUSY))); return }
        val current = operation?.takeIf { it.id == id && it.phase == Phase.REVIEW }
        val held = current?.binding
        if (current == null || held == null || !held.matches(binding)) {
            completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
            return
        }
        active(current)?.let { retire(current, it); completion(Result.failure(VaultFailure(it))); return }
        val reviewLifetime = current.lifetime
        val profile = current.profile
        if (profile == null || held.profile != profile) {
            completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
            return
        }
        val packet = held.withBytes { native.begin(profile, it) }
        if (packet.size == 36 && ByteBuffer.wrap(packet).int == 21 &&
            (4 until 36).all { packet[it] == 0.toByte() }) {
            packet.fill(0)
            retire(current, VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED)
            completion(Result.failure(VaultFailure(VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED)))
            return
        }
        if (packet.size == 36 && (4 until 36).all { packet[it] == 0.toByte() }) {
            val failure = when (ByteBuffer.wrap(packet).int) {
                22 -> VaultFailureCode.UNSUPPORTED_REQUEST
                23 -> VaultFailureCode.UNSUPPORTED_VERSION
                else -> null
            }
            if (failure != null) {
                packet.fill(0)
                retire(current, failure)
                completion(Result.failure(VaultFailure(failure)))
                return
            }
        }
        val lease = consumeFixedPacket(packet, 32)
        if (lease == null) {
            retire(current, VaultFailureCode.NATIVE)
            completion(Result.failure(VaultFailure(VaultFailureCode.NATIVE)))
            return
        }
        current.lease = lease
        current.phase = Phase.SIGN_AUTH
        val signingPhase = nativePhase(lease, 6)
        if (signingPhase == null) {
            retire(current, VaultFailureCode.NATIVE)
            completion(Result.failure(VaultFailure(VaultFailureCode.NATIVE)))
            return
        }
        current.lifetime = signingPhase.lifetime
        arm(current)
        val actionDeadline = current.lifetime.protectedActionDeadline(scheduler.now())
        if (actionDeadline == null) {
            retire(current, VaultFailureCode.EXPIRED)
            completion(Result.failure(VaultFailure(VaultFailureCode.EXPIRED)))
            return
        }
        protected.finish(current.id, profile, lease.copyOf(), actionDeadline) { result ->
            scheduler.requireMain()
            synchronized(this) {
                if (operation !== current || current.phase != Phase.SIGN_AUTH) {
                    result.getOrNull()?.fill(0)
                    completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
                    return@synchronized
                }
                val lifecycleFailure = active(current)
                val resultFailure = result.exceptionOrNull()?.let(::failureCode)
                if (lifecycleFailure == null && resultFailure == VaultFailureCode.CANCELLED) {
                    result.getOrNull()?.fill(0)
                    val rollback = rollbackAuthorization(current, profile, lease, reviewLifetime)
                    if (rollback == null) {
                        completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
                    } else {
                        retire(current, rollback)
                        completion(Result.failure(VaultFailure(rollback)))
                    }
                    return@synchronized
                }
                val failure = lifecycleFailure ?: resultFailure
                if (failure != null) {
                    result.getOrNull()?.fill(0)
                    retire(current, failure)
                    completion(Result.failure(VaultFailure(failure)))
                    return@synchronized
                }
                val response = result.getOrThrow()
                val display = try { renderDisplay(profile, lease, response, held) }
                    finally { response.fill(0) }
                if (display == null) {
                    retire(current, VaultFailureCode.NATIVE)
                    completion(Result.failure(VaultFailure(VaultFailureCode.NATIVE)))
                    return@synchronized
                }
                current.frames = display.first
                current.displayId = randomId()
                current.phase = Phase.RESPONSE
                current.lifetime = display.second
                arm(current)
                completion(Result.success(SharedSpendResponse(
                    current.displayId!!, display.first.size, display.second,
                )))
            }
        }
    }

    @Synchronized fun frame(id: String, displayId: String, index: Int): SharedSpendFrame? =
        operation?.takeIf {
            it.id == id && it.phase == Phase.RESPONSE && it.displayId == displayId && active(it) == null
        }?.frames?.getOrNull(index)

    @Synchronized fun displayId(id: String): String? =
        if (rounds.owns(id)) rounds.displayId(id) else operation?.takeIf { it.id == id }?.displayId

    @Synchronized fun matchesDisplay(id: String, displayId: String?): Boolean {
        val current = operation?.takeIf { it.id == id } ?: return false
        return current.displayId?.let { it == displayId } ?: (displayId == null)
    }

    @Synchronized fun cancel(id: String): Boolean {
        scheduler.requireMain()
        val current = operation?.takeIf { it.id == id } ?: return false
        retire(current, VaultFailureCode.CANCELLED)
        return true
    }

    @Synchronized fun cancelHandle(handle: String): Boolean {
        if (rounds.ownsCamera(handle)) return rounds.cancelCamera(handle)
        scheduler.requireMain()
        val current = operation?.takeIf { it.handle.hex() == handle } ?: return false
        retire(current, VaultFailureCode.CANCELLED)
        return true
    }

    @Synchronized fun rejectResourceLimit(handle: String): Boolean {
        if (rounds.ownsCamera(handle)) return rounds.cancelCamera(handle)
        scheduler.requireMain()
        val current = operation?.takeIf { it.handle.hex() == handle && it.phase == Phase.SCANNING }
            ?: return false
        active(current)?.let { retire(current, it); return false }
        if (nativePhase(current.handle, 1) == null) return false
        retire(current, VaultFailureCode.RESOURCE_LIMIT)
        return true
    }

    @Synchronized fun acknowledgeHidden(
        id: String,
        displayId: String?,
        completion: (Result<Boolean>) -> Unit,
    ): Boolean {
        scheduler.requireMain()
        val current = operation?.takeIf { it.id == id }
        if (current == null) {
            completion(if (cleanupFault) Result.failure(VaultFailure(VaultFailureCode.STORAGE)) else Result.success(false))
            return false
        }
        if (!(current.displayId?.let { it == displayId } ?: (displayId == null))) {
            completion(Result.failure(VaultFailure(VaultFailureCode.CANCELLED)))
            return false
        }
        current.cleanupWaiters.add(completion)
        retire(current, VaultFailureCode.CANCELLED)
        return true
    }

    @Synchronized fun interrupt() {
        rounds.interrupt()
        scheduler.requireMain()
        operation?.let { retire(it, VaultFailureCode.CANCELLED) }
    }

    private fun arm(current: Operation) {
        current.timer?.close()
        current.timer = null
        val remaining = current.lifetime.remainingMilliseconds(scheduler.now()) ?: return
        current.timer = scheduler.timeout(remaining.toLong()) {
            synchronized(this) { if (operation === current) retire(current, VaultFailureCode.EXPIRED) }
        }
    }

    private fun active(current: Operation): VaultFailureCode? = when {
        cleanupFault -> VaultFailureCode.STORAGE
        !foreground() -> VaultFailureCode.CANCELLED
        current.lifetime.failure(scheduler.now()) != null -> VaultFailureCode.EXPIRED
        else -> null
    }

    private fun retire(current: Operation, reason: VaultFailureCode) {
        if (operation !== current || current.phase == Phase.RETIRING) return
        current.phase = Phase.RETIRING
        current.timer?.close()
        // Scan failures can arrive on CameraX's analyzer. Revoke the exact
        // native owner immediately on that worker, then move camera/UI and
        // protected-storage cleanup to the main thread.
        val hasLease = current.lease != null
        val nativeStatus = runCatching {
            current.lease?.let { lease -> current.profile?.let { native.abort(it, lease) } }
                ?: native.cancelHandle(current.handle)
        }.getOrNull()
        val accepted = if (hasLease) setOf(0, 5, 6) else setOf(0, 2, 5)
        if (nativeStatus !in accepted) cleanupFault = true
        scheduler.main {
            scheduler.requireMain()
            synchronized(this) {
                if (operation !== current || current.phase != Phase.RETIRING) return@synchronized
                runCatching { clearCamera(current.handle.hex()) }.onFailure { cleanupFault = true }
                runCatching {
                    protected.cancel { cleanup -> completeRetirement(current, reason, cleanup) }
                }.onFailure { failure ->
                    completeRetirement(current, reason, Result.failure(failure))
                }
            }
        }
    }

    private fun completeRetirement(
        current: Operation,
        reason: VaultFailureCode,
        cleanup: Result<Unit>,
    ) {
        scheduler.requireMain()
        synchronized(this) {
            if (operation !== current || current.phase != Phase.RETIRING) return
            if (cleanup.isFailure) cleanupFault = true
            current.binding?.close()
            current.lease?.fill(0)
            current.handle.fill(0)
            current.frames = null
            operation = null
            endKeepAwake(current.id)
            if (reason != VaultFailureCode.CANCELLED) {
                emit(current, "error", mapOf("code" to reason.name.lowercase(Locale.ROOT)))
            } else {
                emit(current, "revoked", emptyMap())
            }
            val result = if (cleanupFault) {
                Result.failure(VaultFailure(VaultFailureCode.STORAGE))
            } else {
                Result.success(true)
            }
            current.cleanupWaiters.toList().forEach { runCatching { it(result) } }
            current.cleanupWaiters.clear()
        }
    }

    private fun emit(current: Operation, phase: String, result: Map<String, Any?>) {
        val capture = current.capture
        val key = current.captureBinding
        if (capture != null && key != null && phase in setOf("scanProgress", "scanReady", "error", "revoked")) {
            val mailbox = capture.selectedMailbox ?: run {
                cleanupFault = true
                return
            }
            val accepted = when (phase) {
                "scanProgress" -> mailbox.progress(
                    key,
                    result["uniqueFragments"] as? Int ?: return,
                    result["expectedFragments"] as? Int ?: return,
                    current.lifetime,
                )
                "scanReady" -> mailbox.ready(
                    key,
                    current.uniqueFragments,
                    current.expectedFragments,
                    current.lifetime,
                )
                else -> mailbox.failureIfPending(
                    key,
                    phase,
                    VaultFailureCode.entries.firstOrNull {
                        it.name.lowercase(Locale.ROOT) == result["code"]
                    } ?: VaultFailureCode.CANCELLED,
                )
            }
            if (!accepted) {
                if (mailbox.hasContractFault) capture.failCleanup()
                return
            }
            val debt = capture.admit(ScanCaptureDebt.MAIN, key.consumerEpoch) ?: return
            val delivery = SelectedScanHintDelivery(event, mailbox.hint(key), debt)
            scheduler.main(delivery::run)
            return
        }
        event(mapOf(
            "version" to 1,
            "kind" to "sharedSpend",
            "id" to current.id,
            "phase" to phase,
            "result" to result,
        ))
    }

    private fun parseScanPacket(packet: ByteArray, expectedHandle: ByteArray?): Pair<SharedSpendScanProgress, ByteArray>? {
        if (packet.size != 44) return null
        val source = ByteBuffer.wrap(packet)
        val status = source.int
        val handle = ByteArray(32).also(source::get)
        val unique = source.int
        val expected = source.int
        if (handle.all { it == 0.toByte() } || (expectedHandle != null && !handle.contentEquals(expectedHandle)) ||
            status !in setOf(0, 4) ||
            expectedHandle == null && (unique != 0 || expected != 0) ||
            expectedHandle != null && status == 0 && (unique != 0 || expected != 0) ||
            expectedHandle != null && status == 4 &&
                (unique !in 1..SelectedScanTransportBounds.SPEND.maxUniqueFragments ||
                    expected !in 1..SelectedScanTransportBounds.SPEND.maxSourceParts)) {
            handle.fill(0)
            return null
        }
        return SharedSpendScanProgress(
            status == 0 && expectedHandle != null, unique, expected, AndroidQrLifetime.Untimed,
        ) to handle
    }

    private fun isCanonicalResourceLimitPacket(packet: ByteArray): Boolean {
        if (packet.size != 44) return false
        val source = ByteBuffer.wrap(packet)
        if (source.int != 13) return false
        if ((4 until 36).any { packet[it] != 0.toByte() }) return false
        source.position(36)
        return source.int == 0 && source.int == 0
    }

    private fun isCanonicalUnsupportedAddressPacket(packet: ByteArray): Boolean {
        if (packet.size != 44) return false
        val source = ByteBuffer.wrap(packet)
        if (source.int != 19) return false
        if ((4 until 36).any { packet[it] != 0.toByte() }) return false
        source.position(36)
        return source.int == 0 && source.int == 0
    }

    private fun isCanonicalConsensusBranchExpiryPacket(packet: ByteArray): Boolean {
        if (packet.size != 44) return false
        val source = ByteBuffer.wrap(packet)
        if (source.int != 20) return false
        if ((4 until 36).any { packet[it] != 0.toByte() }) return false
        source.position(36)
        return source.int == 0 && source.int == 0
    }

    private fun isCanonicalOneTimeVerificationDisabledPacket(packet: ByteArray): Boolean {
        if (packet.size != 44) return false
        val source = ByteBuffer.wrap(packet)
        if (source.int != 21) return false
        if ((4 until 36).any { packet[it] != 0.toByte() }) return false
        source.position(36)
        return source.int == 0 && source.int == 0
    }

    private fun canonicalProtocolFailure(packet: ByteArray): VaultFailureCode? {
        if (packet.size != 44 || (4 until 44).any { packet[it] != 0.toByte() }) return null
        return when (ByteBuffer.wrap(packet).int) {
            1 -> VaultFailureCode.INVALID_INPUT
            3 -> VaultFailureCode.BINDING_MISMATCH
            8 -> VaultFailureCode.SIGNING_FAILED
            11 -> VaultFailureCode.NETWORK_MISMATCH
            22 -> VaultFailureCode.UNSUPPORTED_REQUEST
            23 -> VaultFailureCode.UNSUPPORTED_VERSION
            else -> null
        }
    }

    private fun consumeFixedPacket(packet: ByteArray, size: Int): ByteArray? = try {
        if (packet.size != 4 + size || ByteBuffer.wrap(packet).int != 0) null
        else packet.copyOfRange(4, packet.size).takeIf { it.any { byte -> byte != 0.toByte() } }
    } finally { packet.fill(0) }

    private fun consumeVariablePacket(packet: ByteArray, maximum: Int): ByteArray? = try {
        if (packet.size !in 5..(4 + maximum) || ByteBuffer.wrap(packet).int != 0) null
        else packet.copyOfRange(4, packet.size)
    } finally { packet.fill(0) }

    private fun renderDisplay(
        profile: SharedSpendProfile,
        lease: ByteArray,
        response: ByteArray,
        binding: SharedSpendApprovalBinding,
    ): Pair<List<SharedSpendFrame>, AndroidQrLifetime>? {
        val packet = runCatching { native.render(profile, lease, response) }.getOrNull() ?: return null
        if (profile != SharedSpendProfile.INDEPENDENT_BATCH) {
            val rendered = consumeVariablePacket(packet, profile.maximumDisplayBytes) ?: return null
            val frames = try { displayDecoder(profile, rendered, binding) }
                finally { rendered.fill(0) }
            val lifetime = nativePhase(lease, 8)?.lifetime
            return if (frames == null || lifetime == null) null else frames to lifetime
        }
        var rendered: ByteArray? = null
        return try {
            if (packet.size !in 13..(12 + profile.maximumDisplayBytes)) return null
            val source = ByteBuffer.wrap(packet)
            if (source.int != 0) return null
            val lifetimeKind = source.int
            val remainingMs = source.int
            val lifetime = AndroidQrLifetime.capture(lifetimeKind, remainingMs, scheduler.now()) ?: return null
            rendered = packet.copyOfRange(12, packet.size)
            val frames = displayDecoder(profile, rendered, binding) ?: return null
            frames to lifetime
        } finally {
            rendered?.fill(0)
            packet.fill(0)
        }
    }

    private fun nativePhase(token: ByteArray, expected: Int): SharedSpendPhase? {
        val packet = runCatching { native.phase(token) }.getOrNull() ?: return null
        return try {
            if (packet.size != 16) return null
            val source = ByteBuffer.wrap(packet)
            if (source.int != 0) return null
            val phase = source.int
            val kind = source.int
            val remaining = source.int
            val lifetime = AndroidQrLifetime.capture(kind, remaining, scheduler.now())
            if (phase != expected || lifetime == null) null else SharedSpendPhase(phase, lifetime)
        } finally { packet.fill(0) }
    }

    private fun rollbackAuthorization(
        current: Operation,
        profile: SharedSpendProfile,
        lease: ByteArray,
        reviewLifetime: AndroidQrLifetime,
    ): VaultFailureCode? {
        val packet = runCatching { native.rollback(profile, lease) }.getOrNull()
            ?: return VaultFailureCode.NATIVE
        val restored = try {
            if (packet.size != 12) return VaultFailureCode.NATIVE
            val source = ByteBuffer.wrap(packet)
            if (source.int != 0) return VaultFailureCode.NATIVE
            AndroidQrLifetime.capture(source.int, source.int, scheduler.now())
                ?: return VaultFailureCode.NATIVE
        } finally {
            packet.fill(0)
        }
        current.lifetime = reviewLifetime.tightenedPhase(restored)
            ?: return VaultFailureCode.NATIVE
        current.lease?.fill(0)
        current.lease = null
        current.phase = Phase.REVIEW
        arm(current)
        return null
    }

    private fun failureCode(error: Throwable): VaultFailureCode =
        (error as? VaultFailure)?.code ?: VaultFailureCode.NATIVE

    private fun AndroidQrLifetime.tightenedPhase(observed: AndroidQrLifetime): AndroidQrLifetime? = when (this) {
        is AndroidQrLifetime.Untimed -> if (observed is AndroidQrLifetime.Untimed) this else null
        is AndroidQrLifetime.Timed -> if (observed is AndroidQrLifetime.Timed)
            AndroidQrLifetime.Timed(minOf(deadline, observed.deadline)) else null
    }

    companion object {
        private const val SCAN_TIMEOUT = 120_000L
        private const val REVIEW_TIMEOUT = 300_000L
        private const val AUTH_TIMEOUT = 120_000L
        private const val RESPONSE_TIMEOUT = 120_000L
        private const val MAX_DISPLAY_BYTES = 192 * 1024
        private val SharedSpendProfile.maximumDisplayBytes get() = MAX_DISPLAY_BYTES
        private fun randomId(): String = ByteArray(32).also(SecureRandom()::nextBytes).hex()
    }
}

private val SHARED_SPEND_REVIEW_FIELDS = setOf(
    "schema_version", "request_id", "request_digest", "review_hash", "network",
    "account_commitment", "transaction_version", "consensus_branch_id", "expiry_height",
    "scope", "effect_hash", "shielded_sighash", "inputs", "outputs", "opaque_zero_outputs", "pool_balances",
    "fee_zat", "conventional_fee_zat", "fee_overpay_zat", "fee_above_standard", "change_index_unusual", "external_payment_zat",
    "external_debit_zat", "required_signatures", "action_counts", "resource_usage",
)

private val LINKED_TEX_REVIEW_ENVELOPE_FIELDS = setOf(
    "ok", "handle", "profile", "linkedDigest", "reviewHash", "review",
)

private val LINKED_TEX_REVIEW_FIELDS = setOf(
    "network", "account_commitment", "expiry_height", "funding_input_zat",
    "shielded_change_zat", "ephemeral_value_zat", "funding_fee_zat",
    "recipient_value_zat", "payment_fee_zat", "total_debit_zat",
    "ephemeral_index", "ephemeral_output_index", "recipient_p2pkh_hash",
    "recipient_tex_address",
)

private val TRANSPARENT_OPERATION_REVIEW_ENVELOPE_FIELDS = setOf(
    "ok", "handle", "profile", "operationDigest", "reviewHash", "review",
)

private val TRANSPARENT_OPERATION_REVIEW_FIELDS = setOf(
    "schema_version", "network", "account_commitment", "presentation_kind",
    "amount_zat", "total_fee_zat", "total_debit_zat", "recipient",
    "owned_internal_outputs", "transaction_count", "transactions",
)

private val INDEPENDENT_BATCH_REVIEW_ENVELOPE_FIELDS = setOf(
    "ok", "handle", "profile", "batchDigest", "reviewHash", "review", "lifetime",
)

private val INDEPENDENT_BATCH_REVIEW_FIELDS = setOf(
    "network", "account_commitment", "batch_id", "batch_digest", "items",
    "total_recipient_zat", "total_fee_zat", "total_debit_zat", "fee_above_standard",
)

private val INDEPENDENT_BATCH_ITEM_FIELDS = setOf(
    "index", "request_id", "request_digest", "review_hash", "effect_hash", "review",
)

private fun parseSigningReview(profile: SharedSpendProfile, packet: ByteArray): SharedSpendReview? = when (profile) {
    SharedSpendProfile.SHARED_SPEND -> parseSharedSpendReview(packet)
    SharedSpendProfile.LINKED_TEX_V1 -> parseLinkedTexReview(packet)
    SharedSpendProfile.TRANSPARENT_OPERATION_V1 -> parseTransparentOperationReview(packet)
    SharedSpendProfile.INDEPENDENT_BATCH -> parseIndependentBatchReview(packet)
}

private fun parseIndependentBatchReview(packet: ByteArray): SharedSpendReview? {
    if (packet.size !in (IndependentBatchBinding.BYTES + 2)..(IndependentBatchBinding.BYTES + 128 * 1024)) return null
    val prefix = packet.copyOfRange(0, IndependentBatchBinding.BYTES)
    val binding = (try { IndependentBatchBinding.parse(prefix) } finally { prefix.fill(0) }) ?: return null
    val json = packet.copyOfRange(IndependentBatchBinding.BYTES, packet.size)
    var accepted = false
    return try {
        val root = JSONObject(json.toString(Charsets.UTF_8))
        if (root.keys().asSequence().toSet() != INDEPENDENT_BATCH_REVIEW_ENVELOPE_FIELDS ||
            root.optBoolean("ok") != true ||
            root.optString("profile") != SharedSpendProfile.INDEPENDENT_BATCH.wireName) return null
        val handle = root.optString("handle")
        val batchDigest = root.optString("batchDigest")
        val reviewHash = root.optString("reviewHash")
        if (!handle.isLowerHex(32) || !batchDigest.isLowerHex(32) || !reviewHash.isLowerHex(32)) return null
        val review = root.optJSONObject("review")?.toMap() ?: return null
        if (!validateIndependentBatchReview(review, batchDigest)) return null
        val lifetime = root.optJSONObject("lifetime") ?: return null
        if (lifetime.keys().asSequence().toSet() !in setOf(
                setOf("kind"), setOf("kind", "remainingMs"),
            ) || lifetime.optString("kind") !in setOf("untimed", "timed") ||
            lifetime.optString("kind") == "timed" && lifetime.optInt("remainingMs", 0) <= 0) return null
        val expected = binding.channelValue()
        if (expected["handle"] != handle || expected["batchDigest"] != batchDigest ||
            expected["reviewHash"] != reviewHash) return null
        accepted = true
        SharedSpendReview(binding, review)
    } catch (_: Exception) { null }
    finally {
        if (!accepted) binding.close()
        json.fill(0)
    }
}

private fun validateIndependentBatchReview(value: Map<String, Any?>, batchDigest: String): Boolean {
    fun Any?.bytes(count: Int): Boolean = this is List<*> && size == count && all {
        (it is Int && it in 0..255) || (it is Long && it in 0L..255L)
    }
    fun Any?.uint(): Boolean = (this is Int && this >= 0) || (this is Long && this >= 0)
    if (value.keys != INDEPENDENT_BATCH_REVIEW_FIELDS || value["network"] !in setOf("mainnet", "testnet") ||
        !value["account_commitment"].bytes(32) || !value["batch_id"].bytes(32) ||
        !value["batch_digest"].bytes(32) || (value["batch_digest"] as List<*>).joinToString("") {
            "%02x".format((it as Number).toInt())
        } != batchDigest || !value["total_recipient_zat"].uint() || !value["total_fee_zat"].uint() ||
        !value["total_debit_zat"].uint() || value["fee_above_standard"] !is Boolean) return false
    val items = value["items"] as? List<*> ?: return false
    return value["fee_above_standard"] == items.any { raw ->
        @Suppress("UNCHECKED_CAST") val item = raw as? Map<String, Any?> ?: return@any false
        @Suppress("UNCHECKED_CAST") val review = item["review"] as? Map<String, Any?> ?: return@any false
        review["fee_above_standard"] == true
    } && items.size in 2..4 && items.withIndex().all { (index, raw) ->
        @Suppress("UNCHECKED_CAST") val item = raw as? Map<String, Any?> ?: return@all false
        @Suppress("UNCHECKED_CAST") val review = item["review"] as? Map<String, Any?> ?: return@all false
        item.keys == INDEPENDENT_BATCH_ITEM_FIELDS && item["index"] == index &&
            item["request_id"].bytes(32) && item["request_digest"].bytes(32) &&
            item["review_hash"].bytes(32) && item["effect_hash"].bytes(32) &&
            validateIndependentItemReview(review)
    }
}

private fun validateIndependentItemReview(value: Map<String, Any?>): Boolean {
    fun Any?.uint(): Boolean = (this is Int && this >= 0) || (this is Long && this >= 0)
    fun Any?.bytes(count: Int): Boolean = this is List<*> && size == count && all {
        (it is Int && it in 0..255) || (it is Long && it in 0L..255L)
    }
    fun output(raw: Any?): Boolean {
        @Suppress("UNCHECKED_CAST") val item = raw as? Map<String, Any?> ?: return false
        return item.keys == setOf("action_index", "address", "receiver", "amount_zat", "memo", "memo_kind") &&
            item["action_index"].uint() && (item["address"] as? String)?.length?.let { it in 1..512 } == true &&
            (item["receiver"] as? List<*>)?.let { it.isNotEmpty() && it.size <= 512 && it.all { byte ->
                (byte is Int && byte in 0..255) || (byte is Long && byte in 0L..255L)
            } } == true && item["amount_zat"].uint() && item["memo"].bytes(512) &&
            item["memo_kind"] in setOf("empty", "text", "arbitrary")
    }
    if (value.keys != setOf(
            "network", "account_commitment", "transaction_version", "consensus_branch_id",
            "pool", "inputs", "external", "change", "fee_zat", "fee_above_standard", "expiry_height", "action_count",
        ) || value["network"] !in setOf("mainnet", "testnet") || !value["account_commitment"].bytes(32) ||
        !value["transaction_version"].uint() || !value["consensus_branch_id"].uint() ||
        value["pool"] != "ironwood" || !value["fee_zat"].uint() || value["fee_above_standard"] !is Boolean || !value["expiry_height"].uint() ||
        !value["action_count"].uint() || !output(value["external"]) || !output(value["change"])) return false
    val inputs = value["inputs"] as? List<*> ?: return false
    return inputs.isNotEmpty() && inputs.size <= 64 && inputs.all { raw ->
        @Suppress("UNCHECKED_CAST") val input = raw as? Map<String, Any?> ?: return@all false
        input.keys == setOf("action_index", "value_zat", "nullifier", "randomized_key") &&
            input["action_index"].uint() && input["value_zat"].uint() &&
            input["nullifier"].bytes(32) && input["randomized_key"].bytes(32)
    }
}

private fun parseTransparentOperationReview(packet: ByteArray): SharedSpendReview? {
    if (packet.size !in 2..(128 * 1024)) return null
    var binding: TransparentOperationBinding? = null
    return try {
        val root = JSONObject(packet.toString(Charsets.UTF_8))
        if (root.keys().asSequence().toSet() != TRANSPARENT_OPERATION_REVIEW_ENVELOPE_FIELDS ||
            root.optBoolean("ok") != true ||
            root.optString("profile") != SharedSpendProfile.TRANSPARENT_OPERATION_V1.wireName) return null
        val handle = root.optString("handle")
        val operationDigest = root.optString("operationDigest")
        val reviewHash = root.optString("reviewHash")
        if (!handle.isLowerHex(32) || !operationDigest.isLowerHex(32) || !reviewHash.isLowerHex(32)) return null
        val review = root.optJSONObject("review")?.toMap() ?: return null
        if (!validateTransparentOperationReview(review)) return null
        val raw = ByteArray(TransparentOperationBinding.BYTES)
        try {
            if (!handle.decodeLowerHex(raw, 0) || !operationDigest.decodeLowerHex(raw, 32) ||
                !reviewHash.decodeLowerHex(raw, 64)) return null
            binding = TransparentOperationBinding.parse(raw) ?: return null
        } finally { raw.fill(0) }
        val accepted = binding
        binding = null
        SharedSpendReview(accepted, review)
    } catch (_: Exception) { null }
    finally { binding?.close() }
}

internal fun validateTransparentOperationReview(value: Map<String, Any?>): Boolean {
    fun Any?.uint() = (this is Int && this >= 0) || (this is Long && this >= 0)
    fun Any?.byteArray(count: Int) = this is List<*> && size == count && all {
        (it is Int && it in 0..255) || (it is Long && it in 0L..255L)
    }
    fun Any?.objects(): List<Map<String, Any?>>? = (this as? List<*>)?.map {
        @Suppress("UNCHECKED_CAST")
        it as? Map<String, Any?> ?: return null
    }
    fun Any?.memoBytes(): ByteArray? {
        val values = this as? List<*> ?: return null
        if (values.size != 512) return null
        return ByteArray(values.size) { index ->
            val value = values[index]
            val integer = when (value) {
                is Int -> value
                is Long -> value.takeIf { it in 0L..255L }?.toInt()
                else -> null
            } ?: return null
            if (integer !in 0..255) return null
            integer.toByte()
        }
    }
    fun validMemo(kind: String, memoKind: Any?, memo: Any?): Boolean {
        if (kind == "transparent" || kind == "tex") return memoKind == "none" && memo == null
        val bytes = memo.memoBytes() ?: return false
        val empty = bytes[0] == 0xf6.toByte() && bytes.drop(1).all { it == 0.toByte() }
        return when (memoKind) {
            "empty" -> empty
            "text" -> !empty && (bytes[0].toInt() and 0xff) <= 0xf4 && try {
                var end = bytes.size
                while (end > 0 && bytes[end - 1] == 0.toByte()) end--
                Charsets.UTF_8.newDecoder()
                    .onMalformedInput(CodingErrorAction.REPORT)
                    .onUnmappableCharacter(CodingErrorAction.REPORT)
                    .decode(ByteBuffer.wrap(bytes, 0, end))
                true
            } catch (_: Exception) { false }
            "arbitrary" -> (bytes[0].toInt() and 0xff) > 0xf4
            else -> false
        }
    }
    fun validAddress(kind: String, network: String, address: Any?): Boolean {
        val text = address as? String ?: return false
        val bech32 = "[qpzry9x8gf2tvdw0s3jn54khce6mua7l]"
        val base58 = "[123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz]"
        return when (kind to network) {
            "transparent" to "mainnet" -> Regex("^t[13]$base58{33}$").matches(text)
            "transparent" to "testnet" -> Regex("^(tm|t2)$base58{33}$").matches(text)
            "tex" to "mainnet" -> Regex("^tex1$bech32{38}$").matches(text)
            "tex" to "testnet" -> Regex("^textest1$bech32{38}$").matches(text)
            "unified" to "mainnet" -> text.length in 106..512 && Regex("^u1$bech32+$").matches(text)
            "unified" to "testnet" -> text.length in 110..512 && Regex("^utest1$bech32+$").matches(text)
            else -> false
        }
    }
    if (value.keys != TRANSPARENT_OPERATION_REVIEW_FIELDS || value["schema_version"] != 1 ||
        value["network"] !in setOf("mainnet", "testnet") || !value["account_commitment"].byteArray(32) ||
        value["presentation_kind"] !in setOf("payment", "linked_payment", "shielding") ||
        !value["amount_zat"].uint() || !value["total_fee_zat"].uint() || !value["total_debit_zat"].uint() ||
        value["transaction_count"] !in setOf(1, 2)) return false
    val recipient = value["recipient"]
    if (recipient != null) {
        @Suppress("UNCHECKED_CAST") val item = recipient as? Map<String, Any?> ?: return false
        val kind = item["kind"] as? String ?: return false
        if (item.keys != setOf("kind", "address", "memo_kind", "memo") || kind !in setOf("unified", "transparent", "tex") ||
            !validAddress(kind, value["network"] as String, item["address"]) ||
            !validMemo(kind, item["memo_kind"], item["memo"])) return false
    }
    val outputs = value["owned_internal_outputs"].objects() ?: return false
    if (outputs.size > 64 || outputs.any { it.keys != setOf("pool", "amount_zat") ||
            it["pool"] !in setOf("transparent", "orchard", "ironwood") || !it["amount_zat"].uint() }) return false
    val transactions = value["transactions"].objects() ?: return false
    if (transactions.size != value["transaction_count"] || transactions.size !in 1..2 || transactions.any {
            it.keys != setOf("fee_zat", "expiry_height", "transparent_input_count", "shielded_input_count", "temporary_output_zat", "temporary_input_zat") ||
                !it.values.all { field -> field.uint() } ||
                ((it["transparent_input_count"] as Number).toLong() > 64) ||
                ((it["shielded_input_count"] as Number).toLong() > 64)
        }) return false
    return when (value["presentation_kind"]) {
        "payment" -> recipient != null && transactions.size == 1
        "linked_payment" -> recipient != null && transactions.size == 2
        "shielding" -> recipient == null && outputs.any { it["pool"] in setOf("orchard", "ironwood") && (it["amount_zat"] as Number).toLong() > 0 }
        else -> false
    }
}

private fun parseSharedSpendReview(packet: ByteArray): SharedSpendReview? {
    if (packet.size !in (SharedSpendBinding.BYTES + 2)..(SharedSpendBinding.BYTES + 128 * 1024)) return null
    val binding = SharedSpendBinding.parse(packet.copyOfRange(0, SharedSpendBinding.BYTES)) ?: return null
    val json = packet.copyOfRange(SharedSpendBinding.BYTES, packet.size)
    var accepted = false
    return try {
        val objectValue = JSONObject(json.toString(Charsets.UTF_8))
        if (objectValue.keys().asSequence().toSet() != SHARED_SPEND_REVIEW_FIELDS) return null
        val mapped = objectValue.toMap() ?: return null
        if (!validateSharedSpendReview(mapped)) return null
        val identities = mapOf(
            "request_id" to "requestId", "request_digest" to "requestDigest",
            "account_commitment" to "accountCommitment", "review_hash" to "reviewHash",
            "effect_hash" to "effectHash", "shielded_sighash" to "shieldedSighash",
        )
        val bindingMap = binding.channelValue()
        if (identities.any { (jsonName, bindingName) -> mapped[jsonName] != bindingMap[bindingName] }) return null
        accepted = true
        SharedSpendReview(binding, mapped)
    } catch (_: Exception) {
        null
    } finally {
        if (!accepted) binding.close()
        json.fill(0)
    }
}

private fun parseLinkedTexReview(packet: ByteArray): SharedSpendReview? {
    if (packet.size !in 2..(128 * 1024)) return null
    var binding: LinkedTexBinding? = null
    return try {
        val root = JSONObject(packet.toString(Charsets.UTF_8))
        if (root.keys().asSequence().toSet() != LINKED_TEX_REVIEW_ENVELOPE_FIELDS ||
            root.optBoolean("ok") != true || root.optString("profile") != SharedSpendProfile.LINKED_TEX_V1.wireName) return null
        val handle = root.optString("handle")
        val linkedDigest = root.optString("linkedDigest")
        val reviewHash = root.optString("reviewHash")
        if (!handle.isLowerHex(32) || !linkedDigest.isLowerHex(32) || !reviewHash.isLowerHex(32)) return null
        val review = root.optJSONObject("review")?.toMap() ?: return null
        if (!validateLinkedTexReview(review)) return null
        val raw = ByteArray(LinkedTexBinding.BYTES)
        try {
            if (!handle.decodeLowerHex(raw, 0) || !linkedDigest.decodeLowerHex(raw, 32) ||
                !reviewHash.decodeLowerHex(raw, 64)) return null
            binding = LinkedTexBinding.parse(raw) ?: return null
        } finally { raw.fill(0) }
        val acceptedBinding = binding
        binding = null
        SharedSpendReview(acceptedBinding, review)
    } catch (_: Exception) {
        null
    } finally {
        binding?.close()
    }
}

internal fun validateLinkedTexReview(
    value: Map<String, Any?>,
    selectedNetwork: String = VaultNetwork.selected().label,
): Boolean {
    fun Any?.uint() = (this is Int && this >= 0) || (this is Long && this >= 0)
    fun Any?.byteArray(count: Int) = this is List<*> && size == count && all {
        (it is Int && it in 0..255) || (it is Long && it in 0L..255L)
    }
    if (selectedNetwork !in setOf("mainnet", "testnet")) return false
    val bech32 = "[qpzry9x8gf2tvdw0s3jn54khce6mua7l]"
    val recipientPattern = if (selectedNetwork == "mainnet") "^tex1$bech32{38}$" else "^textest1$bech32{38}$"
    return value.keys == LINKED_TEX_REVIEW_FIELDS &&
        value["network"] == selectedNetwork &&
        value["account_commitment"].byteArray(32) &&
        value["recipient_p2pkh_hash"].byteArray(20) &&
        (value["recipient_tex_address"] as? String)?.let(Regex(recipientPattern)::matches) == true &&
        listOf(
            "expiry_height", "funding_input_zat", "shielded_change_zat", "ephemeral_value_zat",
            "funding_fee_zat", "recipient_value_zat", "payment_fee_zat", "total_debit_zat",
            "ephemeral_index", "ephemeral_output_index",
        ).all { value[it].uint() }
}

internal fun validateShieldedInputAddressSource(input: Map<*, *>): Boolean =
    input["address_source"] in setOf("standard", "one_time", "refund") &&
        (input["address_source"] == "standard" || (input["pool"] == "ironwood" && input["authorization"] == "required"))

internal fun validateOpaqueZeroOutputs(value: Any?): Boolean {
    val outputs = value as? List<*> ?: return false
    if (outputs.size > 2) return false
    var previousPool = -1
    for (raw in outputs) {
        val item = raw as? Map<*, *> ?: return false
        if (item.keys != setOf("pool", "count")) return false
        val pool = when (item["pool"]) {
            "orchard" -> 0
            "ironwood" -> 1
            else -> return false
        }
        val count = when (val count = item["count"]) {
            is Int -> count.toLong()
            is Long -> count
            else -> return false
        }
        if (pool <= previousPool || count !in 1..0xffff_ffffL) return false
        previousPool = pool
    }
    return true
}

internal fun validateSharedSpendReview(value: Map<String, Any?>): Boolean {
    fun Map<String, Any?>.exact(vararg names: String) = keys == names.toSet()
    fun Any?.uint() = (this is Int && this >= 0) || (this is Long && this >= 0)
    fun Any?.hex(bytes: Int? = null): Boolean = this is String && length % 2 == 0 &&
        (bytes == null || length == bytes * 2) && all { it in '0'..'9' || it in 'a'..'f' }
    fun objects(name: String): List<Map<String, Any?>>? = (value[name] as? List<*>)?.map {
        @Suppress("UNCHECKED_CAST")
        it as? Map<String, Any?> ?: return null
    }
    if (value["schema_version"] != 2 || value["network"] !in setOf("mainnet", "testnet") ||
        value["transaction_version"] !in setOf(5, 6) || !(value["consensus_branch_id"].uint()) ||
        !(value["expiry_height"].uint()) || !(value["fee_zat"].uint()) ||
        !(value["conventional_fee_zat"].uint()) || !(value["fee_overpay_zat"].uint()) ||
        value["fee_above_standard"] !is Boolean || value["change_index_unusual"] !is Boolean ||
        !(value["external_payment_zat"].uint()) || !(value["external_debit_zat"].uint()) ||
        !value["request_id"].hex(32) || !value["request_digest"].hex(32) ||
        !value["review_hash"].hex(32) || !value["account_commitment"].hex(32) ||
        !value["effect_hash"].hex(32) || !value["shielded_sighash"].hex(32)) return false
    @Suppress("UNCHECKED_CAST")
    val scope = value["scope"] as? Map<String, Any?> ?: return false
    if (!scope.exact("kind") || scope["kind"] != "single") return false
    val pools = setOf("transparent", "orchard", "ironwood")
    val inputs = objects("inputs") ?: return false
    if (inputs.any { item -> !item.exact("pool", "action_index", "value_zat", "nullifier", "randomized_key", "authorization", "address_source") ||
            item["pool"] !in pools || !item["action_index"].uint() || !item["value_zat"].uint() ||
            !item["nullifier"].hex(32) || !item["randomized_key"].hex(32) ||
            item["authorization"] !in setOf("required", "preauthorized_dummy") ||
            !validateShieldedInputAddressSource(item) }) return false
    val outputs = objects("outputs") ?: return false
    if (!validateOpaqueZeroOutputs(value["opaque_zero_outputs"])) return false
    if (outputs.any { item -> !item.exact("pool", "action_index", "role", "address_kind", "receiver_kind", "address", "receiver_hex", "amount_zat", "memo_hex", "memo_kind") ||
            item["pool"] !in pools || !item["action_index"].uint() || !item["amount_zat"].uint() ||
            item["role"] !in setOf("external_payment", "owned_external_payment", "owned_internal") ||
            item["address_kind"] !in setOf("unified", "transparent", "tex") ||
            item["receiver_kind"] !in setOf("transparent", "orchard") ||
            (item["address"] as? String).isNullOrEmpty() || (item["receiver_hex"] as? String).isNullOrEmpty() ||
            !item["receiver_hex"].hex() ||
            (item["memo_hex"] != null && !item["memo_hex"].hex()) ||
            item["memo_kind"] !in setOf("none", "empty", "text", "arbitrary") }) return false
    val balances = objects("pool_balances") ?: return false
    if (balances.any { item -> !item.exact("pool", "input_zat", "output_zat", "net_zat") ||
            item["pool"] !in pools || !item["input_zat"].uint() || !item["output_zat"].uint() ||
            item["net_zat"] !is Int && item["net_zat"] !is Long }) return false
    val signatures = objects("required_signatures") ?: return false
    if (signatures.any { item -> !item.exact("pool", "action_index") || item["pool"] !in pools || !item["action_index"].uint() }) return false
    val actions = objects("action_counts") ?: return false
    if (actions.any { item -> !item.exact("pool", "actions") || item["pool"] !in pools || !item["actions"].uint() }) return false
    @Suppress("UNCHECKED_CAST")
    val resources = value["resource_usage"] as? Map<String, Any?> ?: return false
    return resources.exact("signer_pczt_bytes", "total_actions", "required_signatures", "review_cbor_bytes") &&
        resources.values.all { it.uint() }
}

private val SHARED_SPEND_DISPLAY_FIELDS = setOf(
    "ok", "kind", "protocolVersion", "requestId", "accountCommitment", "requestDigest",
    "reviewHash", "effectHash", "frames",
)

private val LINKED_TEX_DISPLAY_FIELDS = setOf(
    "ok", "kind", "protocolVersion", "profile", "requestId", "accountCommitment",
    "texContextCommitment", "linkedDigest", "reviewHash", "frames",
)

private val TRANSPARENT_OPERATION_DISPLAY_FIELDS = setOf(
    "ok", "kind", "protocolVersion", "profile", "operationId", "accountCommitment",
    "contextCommitment", "operationDigest", "reviewHash", "transactionCount", "frames",
)

private val INDEPENDENT_BATCH_DISPLAY_FIELDS = setOf(
    "ok", "kind", "protocolVersion", "profile", "batchId", "accountCommitment",
    "batchDigest", "reviewHash", "itemCount", "frames",
)

private fun parseSigningDisplay(
    profile: SharedSpendProfile,
    bytes: ByteArray,
    binding: SharedSpendApprovalBinding,
): List<SharedSpendFrame>? = when (profile) {
    SharedSpendProfile.SHARED_SPEND -> parseSharedSpendDisplay(bytes, binding as? SharedSpendBinding ?: return null)
    SharedSpendProfile.LINKED_TEX_V1 -> parseLinkedTexDisplay(bytes, binding as? LinkedTexBinding ?: return null)
    SharedSpendProfile.TRANSPARENT_OPERATION_V1 -> parseTransparentOperationDisplay(
        bytes, binding as? TransparentOperationBinding ?: return null,
    )
    SharedSpendProfile.INDEPENDENT_BATCH -> parseIndependentBatchDisplay(
        bytes, binding as? IndependentBatchBinding ?: return null,
    )
}

private fun parseIndependentBatchDisplay(
    bytes: ByteArray,
    binding: IndependentBatchBinding,
): List<SharedSpendFrame>? = try {
    val root = JSONObject(bytes.toString(Charsets.UTF_8))
    if (root.keys().asSequence().toSet() != INDEPENDENT_BATCH_DISPLAY_FIELDS ||
        root.optBoolean("ok") != true || root.optString("kind") != "independentBatchResponse" ||
        root.optInt("protocolVersion") != 1 ||
        root.optString("profile") != SharedSpendProfile.INDEPENDENT_BATCH.wireName) return null
    val expected = binding.channelValue()
    if (root.optString("batchDigest") != expected["batchDigest"] ||
        root.optString("reviewHash") != expected["reviewHash"] ||
        !root.optString("batchId").isLowerHex(32) ||
        !root.optString("accountCommitment").isLowerHex(32) ||
        root.optInt("itemCount") !in 2..4) return null
    parseSigningFrames(root.optJSONArray("frames") ?: return null)
} catch (_: Exception) { null }

private fun parseTransparentOperationDisplay(
    bytes: ByteArray,
    binding: TransparentOperationBinding,
): List<SharedSpendFrame>? = try {
    val root = JSONObject(bytes.toString(Charsets.UTF_8))
    if (root.keys().asSequence().toSet() != TRANSPARENT_OPERATION_DISPLAY_FIELDS ||
        root.optBoolean("ok") != true || root.optString("kind") != "transparentOperationResponse" ||
        root.optInt("protocolVersion") != 1 ||
        root.optString("profile") != SharedSpendProfile.TRANSPARENT_OPERATION_V1.wireName) return null
    val expected = binding.channelValue()
    if (root.optString("operationDigest") != expected["operationDigest"] ||
        root.optString("reviewHash") != expected["reviewHash"] ||
        !root.optString("operationId").isLowerHex(32) ||
        !root.optString("accountCommitment").isLowerHex(32) ||
        !root.optString("contextCommitment").isLowerHex(32) ||
        root.optInt("transactionCount") !in 1..2) return null
    parseSigningFrames(root.optJSONArray("frames") ?: return null)
} catch (_: Exception) { null }

private fun parseSharedSpendDisplay(bytes: ByteArray, binding: SharedSpendBinding): List<SharedSpendFrame>? = try {
    val root = JSONObject(bytes.toString(Charsets.UTF_8))
    if (root.keys().asSequence().toSet() != SHARED_SPEND_DISPLAY_FIELDS || root.optBoolean("ok") != true ||
        root.optString("kind") != "signingResponse" || root.optInt("protocolVersion") != 1) return null
    val expected = binding.channelValue()
    if (root.optString("requestId") != expected["requestId"] ||
        root.optString("requestDigest") != expected["requestDigest"] ||
        root.optString("accountCommitment") != expected["accountCommitment"] ||
        root.optString("reviewHash") != expected["reviewHash"] ||
        root.optString("effectHash") != expected["effectHash"]) return null
    parseSigningFrames(root.optJSONArray("frames") ?: return null)
} catch (_: Exception) { null }

private fun parseLinkedTexDisplay(bytes: ByteArray, binding: LinkedTexBinding): List<SharedSpendFrame>? = try {
    val root = JSONObject(bytes.toString(Charsets.UTF_8))
    if (root.keys().asSequence().toSet() != LINKED_TEX_DISPLAY_FIELDS || root.optBoolean("ok") != true ||
        root.optString("kind") != "linkedTexResponse" || root.optInt("protocolVersion") != 1 ||
        root.optString("profile") != SharedSpendProfile.LINKED_TEX_V1.wireName) return null
    val expected = binding.channelValue()
    if (root.optString("linkedDigest") != expected["linkedDigest"] ||
        root.optString("reviewHash") != expected["reviewHash"] ||
        !root.optString("requestId").isLowerHex(32) ||
        !root.optString("accountCommitment").isLowerHex(32) ||
        !root.optString("texContextCommitment").isLowerHex(32)) return null
    parseSigningFrames(root.optJSONArray("frames") ?: return null)
} catch (_: Exception) { null }

internal fun sharedResponseFrameCountAllowed(count: Int): Boolean = count in 1..12

private fun parseSigningFrames(values: JSONArray): List<SharedSpendFrame>? {
    if (!sharedResponseFrameCountAllowed(values.length())) return null
    return List(values.length()) { index ->
        val frame = values.optJSONObject(index) ?: return null
        if (frame.keys().asSequence().toSet() != setOf("size", "modules")) return null
        val size = frame.optInt("size", 0)
        val modules = frame.optString("modules")
        if (size !in 21..117 || size % 4 != 1 || modules.length != size * size ||
            modules.any { it != '0' && it != '1' }) return null
        SharedSpendFrame(index, values.length(), size, modules)
    }
}

private fun ByteArray.hex() = joinToString("") { "%02x".format(it) }

private fun String.decodeLowerHex(destination: ByteArray, offset: Int): Boolean {
    if (length != 64 || any { it !in '0'..'9' && it !in 'a'..'f' }) return false
    repeat(32) { index -> destination[offset + index] = substring(index * 2, index * 2 + 2).toInt(16).toByte() }
    return true
}

private fun Any?.isLowerHex(bytes: Int): Boolean = this is String && isLowerHex(bytes)

private fun String.isLowerHex(bytes: Int): Boolean =
    length == bytes * 2 && all { it in '0'..'9' || it in 'a'..'f' }

private fun JSONObject.toMap(): Map<String, Any?>? = keys().asSequence().associateWith { key ->
    when (val value = get(key)) {
        JSONObject.NULL -> null
        is JSONObject -> value.toMap() ?: return null
        is JSONArray -> value.toList() ?: return null
        is String, is Int, is Long, is Boolean -> value
        else -> return null
    }
}

private fun JSONArray.toList(): List<Any?>? = List(length()) { index ->
    when (val value = get(index)) {
        JSONObject.NULL -> null
        is JSONObject -> value.toMap() ?: return null
        is JSONArray -> value.toList() ?: return null
        is String, is Int, is Long, is Boolean -> value
        else -> return null
    }
}
