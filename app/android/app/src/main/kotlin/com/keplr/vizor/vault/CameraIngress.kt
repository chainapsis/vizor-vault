package com.keplr.vizor.vault

import java.nio.ByteBuffer
import java.util.Locale
import org.json.JSONObject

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
        fun decode(packet: ByteArray?): CameraFrameResult? {
            if (packet == null || packet.size != 64) return null
            val fields = ByteBuffer.wrap(packet); val status = fields.int
            return CameraFrameResult(LifecycleResult(fields.int, fields.int, fields.int, fields.long, fields.long, status),
                fields.int, fields.int, fields.int, fields.int, fields.long, fields.int, fields.int)
        }
    }
}

internal fun MainActivity.submitCameraFrame(cameraId: Long, epoch: Long, raw: ByteArray): CameraFrameResult? =
    rustAdmission.transition { CameraFrameResult.decode(NativeBridge.cameraFrame(cameraId, epoch, raw)) }

internal fun MainActivity.finishCameraFrame(cameraId: Long, claim: Long, delivered: Boolean) {
    if (claim != 0L) NativeBridge.cameraFrameDelivered(
        cameraId, claim, if (delivered) CameraFrameDelivery.DELIVERED else CameraFrameDelivery.FAILED,
    )
}

/** Applies the Rust lifecycle fields and updates the Kotlin owner on main. */
internal fun MainActivity.completeCameraFrame(admission: CameraAdmission, result: CameraFrameResult): CameraFrameReply? {
    lifecycleDriver.applyNativeResult(result.lifecycle)
    return when (CameraPurpose.fromRust(result.purpose)) {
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
            CameraFrameReply(JSONObject()
                .put("ok", false)
                .put("handle", admission.handle)
                .put("error", ((error as? VaultFailure)?.code ?: VaultFailureCode.NATIVE).name.lowercase(Locale.ROOT))
                .toString().encodeToByteArray(), false) },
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
    return try {
        if (result.claim != 0L) { apply(result); result.outcome == CameraFrame.TERMINAL } else false
    } finally { finishCameraFrame(admission.token, result.claim, true) }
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
