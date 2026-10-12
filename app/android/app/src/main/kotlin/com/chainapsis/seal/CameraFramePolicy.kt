package com.chainapsis.seal

internal object CameraFramePolicy {
    const val MAX_FRAGMENT_BYTES = 4096
    private val handlePattern = Regex("^[0-9a-f]{64}$")

    fun isValidHandle(handle: String): Boolean = handlePattern.matches(handle)

    fun fragmentError(fragment: String): String? {
        if (fragment.isEmpty() ||
            !fragment.isAscii() ||
            fragment.toByteArray(Charsets.UTF_8).size > MAX_FRAGMENT_BYTES
        ) {
            return "camera_invalid_fragment"
        }
        return null
    }

    private fun String.isAscii(): Boolean = all { it.code in 0..0x7f }
}
