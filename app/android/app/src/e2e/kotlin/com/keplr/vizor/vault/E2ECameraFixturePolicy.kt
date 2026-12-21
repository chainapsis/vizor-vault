package com.keplr.vizor.vault

import java.util.zip.CRC32

/** Fixture-only bounds for excluded E2E payload builders; production decisions are in Rust. */
internal object E2ECameraFixturePolicy {
    const val MAX_FRAGMENT_BYTES = VaultLimits.UR_FRAGMENT_BYTES
    private val handlePattern = Regex("^[0-9a-f]{64}$")

    fun isValidHandle(handle: String): Boolean = handlePattern.matches(handle)

    // Test-only order check for the source pass. Each frame may pack several
    // contiguous shards. Rust validates the complete message and its checksum.
    fun isSourceFrame(frame: String, kind: Int, index: Int, total: Int): Boolean {
        if (frame.length !in 49..MAX_FRAGMENT_BYTES || frame.length % 2 == 0 ||
            !frame.startsWith("VQ:") || index !in 1..total || total !in 1..256) return false
        val bytes = ByteArray((frame.length - 3) / 2)
        try {
            for (i in bytes.indices) {
                val hi = frame[3 + 2 * i].digitToIntOrNull(16) ?: return false
                val lo = frame[4 + 2 * i].digitToIntOrNull(16) ?: return false
                bytes[i] = ((hi shl 4) or lo).toByte()
            }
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
        } finally {
            bytes.fill(0)
        }
    }

    fun fragmentError(fragment: String): String? {
        if (fragment.isEmpty() || !fragment.all { it.code in 0..0x7f }) return "camera_invalid_fragment"
        if (fragment.toByteArray(Charsets.UTF_8).size > MAX_FRAGMENT_BYTES) return "camera_resource_limit"
        return null
    }

    fun nativePayload(purpose: CameraPurpose, handle: String, fragment: String): ByteArray? {
        if (purpose != CameraPurpose.REQUEST_REVIEW || !isValidHandle(handle) ||
            fragmentError(fragment) != null) return null
        return fragment.toByteArray(Charsets.UTF_8)
    }
}
