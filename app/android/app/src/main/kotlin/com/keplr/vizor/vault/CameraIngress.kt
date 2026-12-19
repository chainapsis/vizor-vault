package com.keplr.vizor.vault

import org.json.JSONObject

internal fun MainActivity.acceptUnifiedCamera(admission: CameraAdmission, bytes: ByteArray): Boolean = rustAdmission.transition {
    if (admission.purpose != CameraPurpose.UNIFIED) { bytes.fill(0); false }
    else unifiedScans.frame(admission, bytes)
}

internal fun MainActivity.failUnifiedCamera(admission: CameraAdmission, code: VaultFailureCode) = rustAdmission.transition {
    if (admission.purpose == CameraPurpose.UNIFIED) unifiedScans.cameraFailure(admission.handle, code)
}

internal fun MainActivity.unsupportedUnifiedCamera(admission: CameraAdmission) = rustAdmission.transition {
    if (admission.purpose == CameraPurpose.UNIFIED) unifiedScans.unsupported(admission.handle)
}

internal data class CameraFrameReply(val payload: ByteArray, val terminal: Boolean)

internal fun MainActivity.dispatchCameraFrame(admission: CameraAdmission, payload: ByteArray): ByteArray? =
    dispatchCameraFrameReply(admission, payload)?.payload

internal fun MainActivity.dispatchCameraFrameReply(admission: CameraAdmission, payload: ByteArray): CameraFrameReply? {
    if (admission.purpose != CameraPurpose.REQUEST_REVIEW) return null
    val progress = rustAdmission.transition {
        sharedSpends.scanFrame(admission.handle, payload)
    } ?: return null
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
                .put("error", ((error as? VaultFailure)?.code ?: VaultFailureCode.NATIVE).name.lowercase(java.util.Locale.ROOT))
                .toString().encodeToByteArray(), false) },
    )
}

internal fun MainActivity.acceptAddressCamera(admission: CameraAdmission, text: String): Boolean = rustAdmission.transition {
    admission.purpose == CameraPurpose.RECEIVE_ADDRESS && addressScans.acceptCandidate(admission.handle, text)
}

internal fun MainActivity.confirmAddressCameraStopped(admission: CameraAdmission): Boolean =
    admission.purpose == CameraPurpose.RECEIVE_ADDRESS && addressScans.cameraStopped(admission.handle)

internal fun MainActivity.acceptSharedSpendPreflight(admission: CameraAdmission): Boolean =
    admission.purpose == CameraPurpose.REQUEST_REVIEW && canDeliverCameraPreflight() &&
        !sharedSpends.hasCleanupFault && sharedSpends.allowsTerminalResponse(admission.handle)

internal fun MainActivity.confirmSharedSpendCameraStopped(admission: CameraAdmission): Boolean = rustAdmission.transition {
    admission.purpose == CameraPurpose.REQUEST_REVIEW && sharedSpends.cameraStopped(admission.handle)
}
