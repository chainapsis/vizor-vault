package com.keplr.vizor.vault

/** Native relay descriptor for one Rust camera lease; never a Dart capability. */
internal data class CameraAdmission(
    val token: Long,
    val viewId: Int,
    val handle: String,
    val generation: Long,
    val purpose: CameraPurpose,
)

internal enum class CameraStopEvidence { CLOSED, NEVER_STARTED }
