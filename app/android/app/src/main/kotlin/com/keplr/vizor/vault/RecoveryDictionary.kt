package com.keplr.vizor.vault

internal fun consumeRecoveryDictionary(packet: ByteArray): List<String> = try {
    if (packet.size < 4 || packet.packetReader().int != 0) throw VaultFailure(VaultFailureCode.NATIVE)
    String(packet, 4, packet.size - 4, Charsets.US_ASCII).trimEnd('\n').split('\n')
} finally { packet.fill(0) }
