package com.keplr.vizor.vault

import java.nio.ByteBuffer

internal fun unifiedIdentity(value: Any?): String? = (value as? String)?.takeIf {
    CameraFramePolicy.isValidHandle(it) && it.any { digit -> digit != '0' }
}

internal enum class UnifiedScanPurpose { ANY, ADDRESS }

internal data class UnifiedScanCommand(
    val method: String, val id: String, val handle: String? = null, val generation: Long? = null,
    val selection: String? = null, val selectedHandle: String? = null, val revision: Int? = null,
    val purpose: UnifiedScanPurpose? = null,
) {
    companion object {
        val methods = setOf("startUnifiedScan", "adoptUnifiedScan", "acknowledgeUnifiedScanSelection",
            "cancelUnifiedScan", "acknowledgeUnifiedScanCancelledHidden", "readSelectedScanState",
            "consumeSelectedScanState", "acknowledgeScanPresentation")
        fun parse(method: String, value: Any?): UnifiedScanCommand? {
            if (method !in methods) return null
            val source = value as? Map<*, *> ?: return null
            val version = if (method == "startUnifiedScan") 2 else 1
            if (source["version"] !is Int || source["version"] != version) return null
            val id = unifiedIdentity(source["id"]) ?: return null
            if (method == "startUnifiedScan") {
                if (source.keys != setOf("version", "id", "purpose")) return null
                val purpose = when (source["purpose"]) {
                    "any" -> UnifiedScanPurpose.ANY
                    "address" -> UnifiedScanPurpose.ADDRESS
                    else -> return null
                }
                return UnifiedScanCommand(method, id, purpose = purpose)
            }
            if (method in setOf("readSelectedScanState", "consumeSelectedScanState", "acknowledgeScanPresentation")) {
                val extras = when (method) {
                    "consumeSelectedScanState" -> setOf("revision")
                    "acknowledgeScanPresentation" -> setOf("selection")
                    else -> emptySet()
                }
                if (source.keys != setOf("version", "id", "handle") + extras) return null
                val handle = unifiedIdentity(source["handle"]) ?: return null
                val revision = if (method == "consumeSelectedScanState") {
                    when (val raw = source["revision"]) {
                        is Int -> raw.toLong()
                        is Long -> raw
                        else -> return null
                    }.takeIf { it in 1..Int.MAX_VALUE.toLong() }?.toInt() ?: return null
                } else null
                val selection = if (method == "acknowledgeScanPresentation") {
                    (source["selection"] as? String)?.takeIf { it in setOf("request", "address") } ?: return null
                } else null
                return UnifiedScanCommand(method, id, handle, selection = selection, revision = revision)
            }
            val extras = if (method == "acknowledgeUnifiedScanSelection") setOf("selection", "selectedHandle") else emptySet()
            if (source.keys != setOf("version", "id", "handle", "generation") + extras) return null
            val handle = unifiedIdentity(source["handle"]) ?: return null
            val generation = when (val raw = source["generation"]) {
                is Int -> raw.toLong()
                is Long -> raw
                else -> return null
            }.takeIf { it > 0 } ?: return null
            if (extras.isEmpty()) return UnifiedScanCommand(method, id, handle, generation)
            val selection = (source["selection"] as? String)?.takeIf { it in setOf("request", "address") } ?: return null
            val selected = unifiedIdentity(source["selectedHandle"])?.takeIf { it != handle } ?: return null
            return UnifiedScanCommand(method, id, handle, generation, selection, selected)
        }
    }
}

internal fun unifiedFailure(status: Int): VaultFailureCode = when (status) {
    1 -> VaultFailureCode.INVALID_INPUT
    3 -> VaultFailureCode.BINDING_MISMATCH
    8 -> VaultFailureCode.SIGNING_FAILED
    2, 6 -> VaultFailureCode.CANCELLED
    4 -> VaultFailureCode.BUSY
    5 -> VaultFailureCode.EXPIRED
    7, 14, 15 -> VaultFailureCode.UNAVAILABLE
    9 -> VaultFailureCode.STORAGE
    11 -> VaultFailureCode.NETWORK_MISMATCH
    13 -> VaultFailureCode.RESOURCE_LIMIT
    19 -> VaultFailureCode.UNSUPPORTED_ADDRESS
    27 -> VaultFailureCode.EXTERNAL_SAPLING_RECIPIENT
    28 -> VaultFailureCode.ORCHARD_INFLOW
    29 -> VaultFailureCode.SAPLING_NEW_FUNDS
    30 -> VaultFailureCode.MIXED_PURPOSE
    20 -> VaultFailureCode.CONSENSUS_BRANCH_EXPIRY
    31 -> VaultFailureCode.EXPIRY_OUT_OF_RANGE
    21 -> VaultFailureCode.ONE_TIME_ADDRESS_VERIFICATION_DISABLED
    32 -> VaultFailureCode.PQ_TRANSPARENT_SIGNING_DISABLED
    22 -> VaultFailureCode.UNSUPPORTED_REQUEST
    23 -> VaultFailureCode.UNSUPPORTED_VERSION
    26 -> VaultFailureCode.ROUND_CONTINUATION_UNAVAILABLE
    else -> VaultFailureCode.NATIVE
}

internal fun consumeUnifiedLease(packet: ByteArray?, now: Long): AndroidQrLifetimeLease {
    if (packet == null) throw VaultFailure(VaultFailureCode.STORAGE)
    if (packet.size != 44 || ByteBuffer.wrap(packet).int !in (0..23).filter { it != 12 } + (26..32)) {
        packet.fill(0)
        throw VaultFailure(VaultFailureCode.STORAGE)
    }
    return consumeQrLifetimeLeasePacket(packet, now)
}

internal class UnifiedRoundAdoption private constructor(
    val scan: ByteArray, val unique: Int, val expected: Int, val lifetime: AndroidQrLifetime, val ready: Boolean,
) : AutoCloseable {
    override fun close() { scan.fill(0) }
    companion object {
        fun consume(packet: ByteArray?, original: AndroidQrLifetime, now: Long): UnifiedRoundAdoption {
            if (packet == null) throw VaultFailure(VaultFailureCode.STORAGE)
            var scan: ByteArray? = null
            try {
                if (packet.size != 56) throw VaultFailure(VaultFailureCode.STORAGE)
                val value = ByteBuffer.wrap(packet)
                val status = value.int
                if (status !in (0..23).filter { it != 12 } + (26..32)) throw VaultFailure(VaultFailureCode.STORAGE)
                if (status == 4 && (4 until packet.size).all { packet[it] == 0.toByte() }) throw VaultFailure(VaultFailureCode.BUSY)
                if (status !in setOf(0, 4)) {
                    if ((4 until packet.size).any { packet[it] != 0.toByte() }) throw VaultFailure(VaultFailureCode.STORAGE)
                    throw VaultFailure(unifiedFailure(status))
                }
                val token = ByteArray(32).also(value::get)
                scan = token
                val unique = value.int; val expected = value.int
                val lifetime = original.tightened(value.int, value.int, now)
                val state = value.int
                if (token.all { it == 0.toByte() } || unique !in 0..512 || expected !in 0..180 ||
                    state !in 1..3 || (status == 0) != (state == 3) || lifetime == null) throw VaultFailure(VaultFailureCode.STORAGE)
                lifetime.failure(now)?.let { throw VaultFailure(it) }
                return UnifiedRoundAdoption(token, unique, expected, lifetime, state == 3).also { scan = null }
            } finally { scan?.fill(0); packet.fill(0) }
        }
    }
}

internal class UnifiedSpendAdoption private constructor(
    val scan: ByteArray,
    val unique: Int,
    val expected: Int,
    val lifetime: AndroidQrLifetime,
    val complete: Boolean,
) : AutoCloseable {
    override fun close() { scan.fill(0) }

    companion object {
        fun consume(packet: ByteArray?, original: AndroidQrLifetime): UnifiedSpendAdoption {
            if (packet == null) throw VaultFailure(VaultFailureCode.STORAGE)
            var scan: ByteArray? = null
            try {
                if (packet.size != 44) throw VaultFailure(VaultFailureCode.STORAGE)
                val source = ByteBuffer.wrap(packet)
                val status = source.int
                val token = ByteArray(32).also(source::get)
                scan = token
                val unique = source.int
                val expected = source.int
                if (status == 4 && token.all { it == 0.toByte() } && unique == 0 && expected == 0) {
                    throw VaultFailure(VaultFailureCode.BUSY)
                }
                if (status !in setOf(0, 4)) {
                    if (token.any { it != 0.toByte() } || unique != 0 || expected != 0) {
                        throw VaultFailure(VaultFailureCode.STORAGE)
                    }
                    throw VaultFailure(unifiedFailure(status))
                }
                val complete = status == 0
                if (token.all { it == 0.toByte() } ||
                    complete && (unique != 0 || expected != 0) ||
                    !complete && (unique !in 1..256 || expected !in 1..128)) {
                    throw VaultFailure(VaultFailureCode.STORAGE)
                }
                return UnifiedSpendAdoption(token, unique, expected, original, complete).also { scan = null }
            } finally {
                scan?.fill(0)
                packet.fill(0)
            }
        }
    }
}

/** One observed capture stop, not a copied flag attached to a new handle. */
internal class UnifiedCaptureStop internal constructor(val handle: String, val admission: CameraAdmission?,
    val evidence: CameraStopEvidence = CameraStopEvidence.CLOSED) {
    private var consumed = false
    fun transfer(expected: CameraAdmission): UnifiedStoppedTransfer {
        check(!consumed && admission == expected && handle == expected.handle && evidence == CameraStopEvidence.CLOSED)
        consumed = true
        return UnifiedStoppedTransfer(expected)
    }
}

internal class UnifiedStoppedTransfer internal constructor(private val capture: CameraAdmission) {
    var selectedHandle: String? = null
        private set
    fun claim(selected: String) {
        if (selectedHandle != null || unifiedIdentity(selected) == null || selected == capture.handle) throw VaultFailure(VaultFailureCode.STORAGE)
        selectedHandle = selected
    }
}
