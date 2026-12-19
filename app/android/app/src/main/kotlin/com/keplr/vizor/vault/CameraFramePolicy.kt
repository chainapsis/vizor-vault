package com.keplr.vizor.vault

import java.util.Locale

internal object CameraFramePolicy {
    const val MAX_FRAGMENT_BYTES = VaultLimits.UR_FRAGMENT_BYTES
    private val handlePattern = Regex("^[0-9a-f]{64}$")

    fun isValidHandle(handle: String): Boolean = handlePattern.matches(handle)

    /** A UR may be drawn in uppercase, for a smaller code. It is read in lowercase. */
    fun lowercaseUr(text: String): String =
        if (text.startsWith("UR:")) text.lowercase(Locale.ROOT) else text

    fun fragmentError(fragment: String): String? {
        if (fragment.isEmpty() || !fragment.isAscii()) {
            return "camera_invalid_fragment"
        }
        if (fragment.toByteArray(Charsets.UTF_8).size > MAX_FRAGMENT_BYTES) {
            return "camera_resource_limit"
        }
        return null
    }

    fun channelError(fragment: String): String? = when (val error = fragmentError(fragment)) {
        "camera_invalid_fragment" -> "camera_invalid_frame"
        else -> error
    }

    fun nativePayload(purpose: CameraPurpose, handle: String, fragment: String): ByteArray? {
        if (purpose != CameraPurpose.REQUEST_REVIEW || !isValidHandle(handle) ||
            fragmentError(fragment) != null) return null
        return fragment.toByteArray(Charsets.UTF_8)
    }

    private fun String.isAscii(): Boolean = all { it.code in 0..0x7f }
}
