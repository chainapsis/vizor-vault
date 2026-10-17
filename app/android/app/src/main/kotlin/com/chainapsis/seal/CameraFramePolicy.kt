package com.chainapsis.seal

import org.json.JSONObject

internal object CameraFramePolicy {
    const val MAX_FRAGMENT_BYTES = 4096
    private val handlePattern = Regex("^[0-9a-f]{64}$")

    fun isValidHandle(handle: String): Boolean = handlePattern.matches(handle)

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

    /**
     * Shared-spend JNI consumes the decoded UR fragment directly. The legacy
     * review scanner still consumes its historical JSON command envelope.
     */
    fun nativePayload(purpose: CameraPurpose, handle: String, fragment: String): ByteArray? {
        if (!isValidHandle(handle) || fragmentError(fragment) != null) return null
        return if (purpose == CameraPurpose.SHARED_SPEND) {
            fragment.toByteArray(Charsets.UTF_8)
        } else {
            JSONObject()
                .put("op", "scanframe")
                .put("handle", handle)
                .put("fragment", fragment)
                .toString()
                .toByteArray(Charsets.UTF_8)
        }
    }

    private fun String.isAscii(): Boolean = all { it.code in 0..0x7f }
}
