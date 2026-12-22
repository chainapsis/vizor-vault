package com.keplr.vizor.vault

import java.util.zip.CRC32
import org.json.JSONArray

internal fun JSONArray.frameBytes(index: Int, maximum: Int = VaultLimits.QR_FRAME_BYTES): ByteArray {
    val frame = getJSONArray(index)
    require(frame.length() in 1..maximum)
    return ByteArray(frame.length()) { offset ->
        val value = frame.get(offset)
        require(value is Int && value in 0..255)
        value.toByte()
    }
}

internal fun ByteArray.frameJson(): JSONArray = JSONArray().also { array ->
    forEach { array.put(it.toInt() and 255) }
}

internal fun ByteArray.frameCost(): Int = size * 2 + 3

/** Fixture-only bounds for excluded E2E payload builders; production decisions are in Rust. */
internal object E2ECameraFixturePolicy {
    const val MAX_FRAGMENT_BYTES = VaultLimits.QR_FRAME_BYTES
    private val handlePattern = Regex("^[0-9a-f]{64}$")

    fun isValidHandle(handle: String): Boolean = handlePattern.matches(handle)

    // Test-only order check for the source pass. Each frame may pack several
    // contiguous shards. Rust validates the complete message and its checksum.
    fun isSourceFrame(bytes: ByteArray, kind: Int, index: Int, total: Int): Boolean {
        if (bytes.size !in 23..MAX_FRAGMENT_BYTES || index !in 1..total || total !in 1..256) return false
        var pos = 0
        fun byte(): Int = if (pos < bytes.size) bytes[pos++].toInt() and 255 else -1
        fun integer(tag: Int): Int {
            if (byte() != tag) return -1
            var value = 0
            for (shift in 0..14 step 7) {
                val b = byte()
                if (b < 0) return -1
                value = value or ((b and 127) shl shift)
                if (b < 128) return if (b == 0 && shift > 0) -1 else value
            }
            return -1
        }
        if (integer(8) != 1 || integer(16) != kind) return false
        val length = integer(24)
        if (length <= 0 || byte() != 37) return false
        pos += 4 // Body CRC
        val shards = integer(40)
        val first = integer(48)
        val size = integer(58)
        if (shards !in 1..256 || shards % total != 0 || size <= 0) return false
        val packed = shards / total
        val shardBytes = 2 * ((length + 2 * shards - 1) / (2 * shards))
        if (first != (index - 1) * packed || size != packed * shardBytes) return false
        pos += size
        if (pos != bytes.size - 5 || byte() != 69) return false
        val crc = CRC32().apply { update(bytes, 0, bytes.size - 5) }.value
        return (0..24 step 8).all { byte() == ((crc ushr it).toInt() and 255) }
    }

    fun fragmentError(fragment: ByteArray): String? {
        if (fragment.isEmpty()) return "camera_invalid_fragment"
        if (fragment.size > MAX_FRAGMENT_BYTES) return "camera_resource_limit"
        return null
    }

    fun nativePayload(purpose: CameraPurpose, handle: String, fragment: ByteArray): ByteArray? {
        if (purpose != CameraPurpose.REQUEST_REVIEW || !isValidHandle(handle) ||
            fragmentError(fragment) != null) return null
        return fragment.copyOf()
    }
}
