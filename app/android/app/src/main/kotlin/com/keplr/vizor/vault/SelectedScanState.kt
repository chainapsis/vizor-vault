package com.keplr.vizor.vault

import java.util.Locale

/** Native-only binding; none of the capture/epoch fields are channel arguments. */
internal data class SelectedScanBinding(
    val rootGeneration: Long,
    val id: String,
    val handle: String,
    val captureGeneration: Long,
    val consumerEpoch: Long,
    val captureToken: Long,
    val viewId: Int,
    val purpose: CameraPurpose,
    val transportBounds: SelectedScanTransportBounds,
) {
    init {
        require(rootGeneration > 0 && captureGeneration > 0 && consumerEpoch > 0 && captureToken > 0 && viewId >= 0)
        require(unifiedIdentity(id) != null && unifiedIdentity(handle) != null && purpose == CameraPurpose.SHARED_SPEND)
    }
}

/** Implemented by the exact capture record, not by signing-stage presence. */
internal interface ScanCaptureCloseState {
    val closedAndDrained: Boolean
    val presentationReleased: Boolean
}

internal enum class SelectedScanTransportBounds(
    val maxUniqueFragments: Int,
    val maxSourceParts: Int,
) {
    SPEND(maxUniqueFragments = 256, maxSourceParts = 128),
    ROUND(
        maxUniqueFragments = ResponseLimits.requestUniqueFragments,
        maxSourceParts = ResponseLimits.requestSourceParts,
    ),
}

/** One retained camera-state snapshot. Transport replies never discard its terminal. */
internal class SelectedScanMailbox(
    private val binding: SelectedScanBinding,
    unique: Int,
    expected: Int,
    private val capture: ScanCaptureCloseState,
    private val bounds: SelectedScanTransportBounds,
) {
    private var revision = 1
    private var phase = "scanning"
    private var consumed = false
    private var unique = unique
    private var expected = expected
    private var code: VaultFailureCode? = null
    private var nativeStatus: Long? = null
    private var retired = false
    private var contractFault = false
    val hasContractFault get() = synchronized(this) { contractFault }

    init { validateProgress(unique, expected, allowCompleteZero = true) }

    @Synchronized fun progress(key: SelectedScanBinding, unique: Int, expected: Int): Boolean {
        exact(key)
        validateProgress(unique, expected, allowCompleteZero = false)
        if (phase != "scanning") return false
        if (unique < this.unique) fault()
        val changed = unique != this.unique || expected != this.expected
        if (!changed) return false
        advance()
        this.unique = unique; this.expected = expected
        return true
    }

    @Synchronized fun ready(key: SelectedScanBinding, unique: Int, expected: Int): Boolean {
        exact(key)
        validateProgress(unique, expected, allowCompleteZero = true)
        if (!capture.closedAndDrained) fault()
        if (phase == "scanReady" && this.unique == unique && this.expected == expected) return false
        if (phase != "scanning") { contractFault = true; return false }
        if (!(unique == 0 && expected == 0) && unique < this.unique) fault()
        advance()
        this.unique = unique; this.expected = expected
        phase = "scanReady"
        consumed = false
        return true
    }

    @Synchronized fun failure(key: SelectedScanBinding, phase: String, code: VaultFailureCode, nativeStatus: Long? = null): Boolean {
        exact(key)
        if (phase !in setOf("error", "revoked")) fault()
        if (nativeStatus != null && (nativeStatus !in 1..0xffff_ffffL || phase != "error" || code != VaultFailureCode.NATIVE)) fault()
        if (this.phase in setOf("error", "revoked")) {
            if (this.phase != phase || this.code != code || this.nativeStatus != nativeStatus) contractFault = true
            return false
        }
        if (this.phase == "scanReady" && consumed) { contractFault = true; return false }
        advance()
        this.phase = phase; this.code = code; this.nativeStatus = nativeStatus; consumed = false
        return true
    }

    /** Cleanup joins preserve the first terminal and never rewrite a consumed review edge. */
    @Synchronized fun failureIfPending(key: SelectedScanBinding, phase: String, code: VaultFailureCode, nativeStatus: Long? = null): Boolean {
        exact(key, allowRetired = true)
        if (retired || this.phase in setOf("error", "revoked") || this.phase == "scanReady" && consumed) return false
        return failure(key, phase, code, nativeStatus)
    }

    @Synchronized fun read(key: SelectedScanBinding): Map<String, Any?> {
        exact(key, allowRetired = true)
        if (retired) return base() + mapOf("status" to "retired")
        val result = base() + mapOf("status" to "snapshot", "revision" to revision, "phase" to phase, "consumed" to consumed)
        return if (phase in setOf("error", "revoked")) result +
            (nativeStatus?.let { mapOf("nativeStatus" to it) }
                ?: mapOf("code" to checkNotNull(code).name.lowercase(Locale.ROOT)))
        else result + mapOf("progress" to mapOf("uniqueFragments" to unique, "expectedFragments" to expected))
    }

    @Synchronized fun consume(key: SelectedScanBinding, requested: Int): Map<String, Any?> {
        exact(key)
        if (requested !in 1..revision) throw VaultFailure(VaultFailureCode.CANCELLED)
        if (requested != revision) return base() + mapOf("revision" to requested, "status" to "changed")
        if (phase == "scanning") throw VaultFailure(VaultFailureCode.BUSY)
        consumed = true
        return base() + mapOf("revision" to revision, "status" to "consumed")
    }

    @Synchronized fun hint(key: SelectedScanBinding): Map<String, Any?> {
        exact(key)
        return base() + mapOf("revision" to revision)
    }

    /** Only native terminal cleanup calls this; consume alone cannot retire state. */
    @Synchronized fun retire(key: SelectedScanBinding) {
        exact(key)
        if (!capture.closedAndDrained || !capture.presentationReleased) fault()
        retired = true
    }

    private fun base(): Map<String, Any?> = mapOf("version" to 1, "id" to binding.id, "handle" to binding.handle)

    private fun exact(key: SelectedScanBinding, allowRetired: Boolean = false) {
        if (key != binding || retired && !allowRetired) throw VaultFailure(VaultFailureCode.CANCELLED)
    }
    private fun validateProgress(unique: Int, expected: Int, allowCompleteZero: Boolean) {
        if (allowCompleteZero && unique == 0 && expected == 0) return
        if (unique !in 1..bounds.maxUniqueFragments || expected !in 1..bounds.maxSourceParts) {
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
    }
    private fun advance() {
        if (revision == Int.MAX_VALUE) fault()
        revision++
    }
    private fun fault(): Nothing {
        contractFault = true
        throw VaultFailure(VaultFailureCode.STORAGE)
    }
}
