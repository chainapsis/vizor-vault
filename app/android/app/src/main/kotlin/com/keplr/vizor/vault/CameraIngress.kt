package com.keplr.vizor.vault

import org.json.JSONObject

internal fun cameraStatusOK(status: Int, gate: AndroidVaultStorageGate = AndroidVaultStorageGate.process): Boolean {
    if (status == VaultStatusCode.INTERNAL) gate.block()
    return status == VaultStatusCode.OK
}

internal fun cameraPermissionReply(result: LifecycleResult) =
    if (cameraStatusOK(result.status)) result.reply else LifecycleReply.PERMISSION_UNAVAILABLE

internal fun cameraDeliveryStatus(status: Int, gate: AndroidVaultStorageGate = AndroidVaultStorageGate.process) {
    if (status != VaultStatusCode.OK) gate.block()
}

internal fun addressInvalidFrame(handle: String) = CameraFrameReply(
    JSONObject().put("ok", true).put("handle", handle).put("status", "addressInvalid")
        .toString().encodeToByteArray(), false,
)

internal fun reviewCameraError(code: VaultFailureCode?) = CameraFrameReply(
    JSONObject().put("ok", false).put("error", when (code) {
        VaultFailureCode.RESOURCE_LIMIT -> "camera_resource_limit"
        VaultFailureCode.EXPIRED -> "camera_timeout"
        VaultFailureCode.INVALID_INPUT -> "camera_invalid_frame"
        else -> "camera_native"
    }).toString().encodeToByteArray(), false,
)

internal data class CameraFrameReply(val payload: ByteArray, val terminal: Boolean)

/** One authoritative S8d frame-policy result; native executes its explicit outcome. */
internal class CameraFrameResult(
    val lifecycle: LifecycleResult,
    val outcome: Int,
    val error: Int,
    val errorStatus: Int,
    val purpose: Int,
    val claim: Long,
    val uniqueFragments: Int,
    val expectedFragments: Int,
) {
    companion object {
        fun decode(packet: ByteArray?): CameraFrameResult? = CameraFrameResultPacket.decode(packet)?.let {
            CameraFrameResult(LifecycleResult(it.effects, it.reply, it.flags, it.ticket, it.wakeMs, it.status, it.dirtyOwners),
                it.outcome, it.error, it.errorStatus, it.purpose, it.claim, it.uniqueFragments, it.expectedFragments)
        }
    }
}

internal fun MainActivity.submitCameraFrame(cameraId: Long, epoch: Long, raw: ByteArray): CameraFrameResult? =
    rustAdmission.transition { CameraFrameResult.decode(NativeBridge.cameraFrame(cameraId, epoch, raw)) }

internal fun MainActivity.finishCameraFrame(cameraId: Long, claim: Long, delivered: Boolean) {
    if (claim != 0L) cameraDeliveryStatus(NativeBridge.cameraFrameDelivered(
        cameraId, claim, if (delivered) CameraFrameDelivery.DELIVERED else CameraFrameDelivery.FAILED,
    ))
}

/** Applies the Rust lifecycle fields and updates the Kotlin owner on main. */
internal fun MainActivity.completeCameraFrame(admission: CameraAdmission, result: CameraFrameResult): CameraFrameReply? {
    if (!cameraStatusOK(result.lifecycle.status)) return null
    lifecycleDriver.applyNativeResult(result.lifecycle)
    return when (CameraPurpose.fromRust(result.purpose)) {
        CameraPurpose.RECEIVE_ADDRESS -> if (result.outcome in setOf(CameraFrame.PROGRESS, CameraFrame.ERROR))
            addressInvalidFrame(admission.handle) else null
        CameraPurpose.UNIFIED -> { unifiedScans.cameraFrame(admission); null }
        CameraPurpose.REQUEST_REVIEW -> requestReviewCameraReply(admission, result)
        else -> null
    }
}

private fun MainActivity.requestReviewCameraReply(admission: CameraAdmission, result: CameraFrameResult): CameraFrameReply? {
    val progress = sharedSpends.cameraFrameResult(admission.handle, result)
    return progress.fold(
        { value -> CameraFrameReply(JSONObject()
            .put("ok", true)
            .put("handle", admission.handle)
            .put("status", if (value.complete) "preflightComplete" else "incomplete")
            .put("uniqueFragments", value.uniqueFragments)
            .put("expectedFragments", value.expectedFragments)
            .toString().encodeToByteArray(), value.complete) },
        { error -> if ((error as? VaultFailure)?.code == VaultFailureCode.INACTIVE) return null
            reviewCameraError((error as? VaultFailure)?.code) },
    )
}

internal fun MainActivity.failUnifiedCamera(admission: CameraAdmission, code: VaultFailureCode) = rustAdmission.transition {
    if (admission.purpose == CameraPurpose.UNIFIED) unifiedScans.cameraFailure(admission.handle, code)
}

private fun MainActivity.deliverCameraFrame(
    admission: CameraAdmission, raw: ByteArray, apply: (CameraFrameResult) -> Unit,
): Boolean {
    val epoch = RustCameraAdapter.leaseFor(admission.token)?.consumerEpoch ?: admission.generation
    val result = submitCameraFrame(admission.token, epoch, raw) ?: return false
    var delivered = false
    return try {
        if (!cameraStatusOK(result.lifecycle.status)) return false
        if (result.claim != 0L) { apply(result); delivered = true; result.outcome == CameraFrame.TERMINAL } else false
    } finally { finishCameraFrame(admission.token, result.claim, delivered) }
}

private fun MainActivity.acceptCameraBytes(admission: CameraAdmission, bytes: ByteArray): Boolean = try {
    deliverCameraFrame(admission, bytes) { completeCameraFrame(admission, it) }
} finally { bytes.fill(0) }

internal fun MainActivity.acceptUnifiedCamera(admission: CameraAdmission, bytes: ByteArray): Boolean =
    acceptCameraBytes(admission, bytes)

internal fun MainActivity.dispatchCameraFrame(admission: CameraAdmission, payload: ByteArray): ByteArray? =
    dispatchCameraFrameReply(admission, payload)?.payload

internal fun MainActivity.dispatchCameraFrameReply(admission: CameraAdmission, payload: ByteArray): CameraFrameReply? {
    if (admission.purpose != CameraPurpose.REQUEST_REVIEW) return null
    var reply: CameraFrameReply? = null
    deliverCameraFrame(admission, payload) { reply = requestReviewCameraReply(admission, it) }
    return reply
}

internal fun MainActivity.acceptAddressCamera(admission: CameraAdmission, text: String): Boolean =
    acceptCameraBytes(admission, text.encodeToByteArray())
