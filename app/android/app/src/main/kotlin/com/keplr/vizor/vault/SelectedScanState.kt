package com.keplr.vizor.vault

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
) {
    init {
        require(rootGeneration > 0 && captureGeneration > 0 && consumerEpoch > 0 && captureToken > 0 && viewId >= 0)
        require(unifiedIdentity(id) != null && unifiedIdentity(handle) != null && purpose == CameraPurpose.REQUEST_REVIEW)
    }
}

/** Implemented by the exact capture record, not by signing-stage presence. */
internal interface ScanCaptureCloseState {
    val closedAndDrained: Boolean
    val presentationReleased: Boolean
}
