package com.keplr.vizor.vault

import org.json.JSONObject

internal const val MAX_NATIVE_BYTES = 256 * 1024

internal fun MainActivity.reserveCamera(viewId: Int, handle: String): CameraAdmission? {
    if (!cameraAllowed(handle)) return null
    return cameraAdmissions.reserve(viewId, handle)
}

internal fun MainActivity.currentCameraConsumer(physical: CameraAdmission): CameraAdmission? = cameraAdmissions.currentConsumer(physical)

internal fun MainActivity.canPublishCameraPreview(record: ScanCaptureRecord, physical: CameraAdmission,
    viewId: Int, expectedEpoch: Long): Boolean {
    val state = cameraPreviewPresentation(record, physical, viewId) ?: return false
    if (state.consumerEpoch != expectedEpoch) return false
    val consumer = cameraAdmissions.currentConsumer(physical) ?: return false
    if (state.ingressOpen) return isCameraActive(consumer)
    // The successful endpoint rebind can precede selection ACK. The same
    // visible preview is informational; its decoder ingress remains closed.
    val binding = state.pausedBinding ?: return false
    return physical.purpose == CameraPurpose.UNIFIED &&
        binding.rootGeneration == record.source.rootGeneration && binding.id == record.source.id &&
        binding.captureGeneration == physical.generation && binding.captureToken == physical.token &&
        binding.viewId == viewId && binding.consumerEpoch == expectedEpoch && binding.purpose == CameraPurpose.SHARED_SPEND &&
        consumer.handle == binding.handle && consumer.purpose == binding.purpose && cameraAdmissions.isActive(consumer)
}

internal fun MainActivity.attachCamera(admission: CameraAdmission, close: () -> Unit,
    stop: (((Result<CameraStopEvidence>) -> Unit) -> Unit)? = null, freeze: (() -> Boolean)? = null): Boolean =
    cameraAllowed(admission.handle) && cameraAdmissions.attach(admission, close, stop, freeze)

internal fun MainActivity.freezeUnifiedPreview(admission: CameraAdmission, preview: androidx.camera.view.PreviewView): Boolean =
    isCameraActive(admission) && frozenPreview.freeze(admission, preview)
internal fun MainActivity.observeSelectedPreview(admission: CameraAdmission, preview: androidx.camera.view.PreviewView): Boolean =
    isCameraActive(admission) && frozenPreview.observeSelected(admission, preview)

internal fun MainActivity.ownsCamera(admission: CameraAdmission): Boolean = when (admission.purpose) {
    CameraPurpose.UNIFIED -> unifiedScans.ownsCamera(admission.handle)
    CameraPurpose.SHARED_SPEND -> sharedSpends.ownsCamera(admission.handle)
    CameraPurpose.RECEIVE_ADDRESS -> addressScans.ownsHandle(admission.handle)
}

internal fun MainActivity.acceptUnifiedCamera(admission: CameraAdmission, bytes: ByteArray): Boolean = rustAdmission.transition {
    if (admission.purpose != CameraPurpose.UNIFIED || !isCameraActive(admission)) { bytes.fill(0); false }
    else unifiedScans.frame(admission, bytes)
}

internal fun MainActivity.failUnifiedCamera(admission: CameraAdmission, code: VaultFailureCode) = rustAdmission.transition {
    if (admission.purpose == CameraPurpose.UNIFIED && cameraAdmissions.isActive(admission)) unifiedScans.cameraFailure(admission.handle, code)
}
internal fun MainActivity.unsupportedUnifiedCamera(admission: CameraAdmission) = rustAdmission.transition {
    if (admission.purpose == CameraPurpose.UNIFIED && isCameraActive(admission)) unifiedScans.unsupported(admission.handle)
}

internal fun MainActivity.isCameraActive(admission: CameraAdmission): Boolean =
    cameraAllowed(admission.handle) && cameraAdmissions.isActive(admission) &&
        cameraAdmissions.recordFor(admission)?.ingressOpen != false

internal fun MainActivity.rejectSharedSpendCameraResource(admission: CameraAdmission): Boolean =
    admission.purpose == CameraPurpose.SHARED_SPEND && isCameraActive(admission) &&
        sharedSpends.rejectResourceLimit(admission.handle)

internal fun MainActivity.dispatchCameraFrame(admission: CameraAdmission, payload: ByteArray): ByteArray? {
    if (admission.purpose != CameraPurpose.SHARED_SPEND ||
        payload.size > MAX_NATIVE_BYTES || !isCameraActive(admission)) return null
    val progress = rustAdmission.transition {
        if (!isCameraActive(admission)) null else sharedSpends.scanFrame(admission.handle, payload)
    } ?: return null
    return progress.fold(
        { value -> JSONObject()
            .put("ok", true)
            .put("handle", admission.handle)
            .put("status", if (value.complete) "preflightComplete" else "incomplete")
            .put("uniqueFragments", value.uniqueFragments)
            .put("expectedFragments", value.expectedFragments)
            .toString().encodeToByteArray() },
        { error -> if ((error as? VaultFailure)?.code == VaultFailureCode.INACTIVE) return null
            JSONObject()
            .put("ok", false)
            .put("handle", admission.handle)
            .put("error", ((error as? VaultFailure)?.code ?: VaultFailureCode.NATIVE).name.lowercase(java.util.Locale.ROOT))
            .toString().encodeToByteArray() },
    )
}

internal fun MainActivity.acceptAddressCamera(admission: CameraAdmission, text: String): Boolean = rustAdmission.transition {
    admission.purpose == CameraPurpose.RECEIVE_ADDRESS && isCameraActive(admission) &&
        addressScans.acceptCandidate(admission.handle, text) { cameraAdmissions.completeIntake(admission) }
}

internal fun MainActivity.confirmAddressCameraStopped(admission: CameraAdmission): Boolean =
    admission.purpose == CameraPurpose.RECEIVE_ADDRESS && addressScans.cameraStopped(admission.handle)

internal fun MainActivity.acceptSharedSpendPreflight(admission: CameraAdmission): Boolean =
    // CAPTURE_STOPPING deliberately closes isCameraActive/new-frame
    // admission. Only the exact still-owned camera may deliver the
    // terminal response that starts physical-stop observation.
    // A final frame that lands during transient inactivity still stops the
    // camera; the stage then waits behind the cover for hidden acknowledgement.
    admission.purpose == CameraPurpose.SHARED_SPEND && canDeliverCameraPreflight() &&
        !sharedSpends.hasCleanupFault && cameraAdmissions.isActive(admission) &&
        sharedSpends.allowsTerminalResponse(admission.handle)

internal fun MainActivity.confirmSharedSpendCameraStopped(admission: CameraAdmission): Boolean = rustAdmission.transition {
    admission.purpose == CameraPurpose.SHARED_SPEND && cameraAdmissions.isActive(admission) &&
        cameraAdmissions.recordFor(admission)?.closedAndDrained == true && sharedSpends.cameraStopped(admission.handle)
}

internal fun MainActivity.cancelSharedSpendCamera(admission: CameraAdmission) {
    if (admission.purpose == CameraPurpose.SHARED_SPEND) sharedSpends.cancelHandle(admission.handle)
}

internal fun MainActivity.cancelAddressCamera(admission: CameraAdmission) {
    if (admission.purpose == CameraPurpose.RECEIVE_ADDRESS) addressScans.cancelHandle(admission.handle)
}

internal fun MainActivity.cancelCamera(admission: CameraAdmission) {
    if (!isCameraActive(admission)) return
    if (sharedSpends.cancelHandle(admission.handle)) return
    if (addressScans.ownsHandle(admission.handle)) { addressScans.cancelHandle(admission.handle); return }
    cameraAdmissions.clearHandle(admission.handle)?.invoke()
}

internal fun MainActivity.releaseCamera(admission: CameraAdmission) {
    if (cameraAdmissions.release(admission)) {
        frozenPreview.cameraDisposed(admission)
        if (admission.purpose == CameraPurpose.SHARED_SPEND) sharedSpends.cancelHandle(admission.handle)
        if (addressScans.ownsHandle(admission.handle)) addressScans.cancelHandle(admission.handle)
    }
}
