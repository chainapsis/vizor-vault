package com.keplr.vizor.vault

import java.nio.ByteBuffer

internal class VaultEnvelope private constructor(
    val version: Int,
    val profile: AndroidVaultProfile,
    val iv: ByteArray,
    val ciphertext: ByteArray,
) : AutoCloseable {
    fun encode(): ByteArray =
        ByteBuffer.allocate(BYTES).put(MAGIC).putShort(version.toShort()).put(profile.tag).put(iv).put(ciphertext).array()

    override fun close() { iv.fill(0); ciphertext.fill(0) }

    companion object {
        const val HEADER_BYTES = 11
        const val PLAINTEXT_BYTES = VaultLimits.VAULT_PAYLOAD_BYTES
        const val BYTES = 8 + 2 + 1 + 12 + PLAINTEXT_BYTES + 16
        private val MAGIC = byteArrayOf(0x56, 0x5a, 0x41, 0x56, 0x4c, 0x54, 0x31, 0)
        // Keep the current network-authenticated envelope bytes unchanged.
        private const val BOUND_VERSION = 2

        private fun domain(network: VaultNetwork) =
            "com.keplr.vizor.vault/vault/bip39-english-24/${network.label}/0".encodeToByteArray()

        fun aad(profile: AndroidVaultProfile, network: VaultNetwork): ByteArray {
            val domain = domain(network)
            return ByteBuffer.allocate(MAGIC.size + 4 + domain.size).put(MAGIC)
                .putShort(BOUND_VERSION.toShort()).put(profile.tag).put(network.wire).put(domain).array()
        }

        fun aad(form: AndroidVaultStorageForm): ByteArray = aad(form.profile, form.network)

        fun encrypted(profile: AndroidVaultProfile, iv: ByteArray, ciphertext: ByteArray): VaultEnvelope {
            if (iv.size != 12 || ciphertext.size != PLAINTEXT_BYTES + 16) {
                throw VaultFailure(VaultFailureCode.CORRUPT)
            }
            return VaultEnvelope(BOUND_VERSION, profile, iv.copyOf(), ciphertext.copyOf())
        }

        fun parse(bytes: ByteArray): VaultEnvelope {
            if (bytes.size != BYTES) throw VaultFailure(VaultFailureCode.CORRUPT)
            val source = ByteBuffer.wrap(bytes)
            val (version, profile) = parseRecordHeader(bytes.copyOfRange(0, HEADER_BYTES))
            source.position(HEADER_BYTES)
            return VaultEnvelope(version, profile, ByteArray(12).also { source.get(it) },
                ByteArray(PLAINTEXT_BYTES + 16).also { source.get(it) })
        }

        fun parseHeader(bytes: ByteArray): AndroidVaultProfile {
            val (version, profile) = parseRecordHeader(bytes)
            if (version != BOUND_VERSION) throw VaultFailure(VaultFailureCode.CORRUPT)
            return profile
        }

        fun parseRecordHeader(bytes: ByteArray): Pair<Int, AndroidVaultProfile> {
            if (bytes.size != HEADER_BYTES) throw VaultFailure(VaultFailureCode.CORRUPT)
            val source = ByteBuffer.wrap(bytes)
            val marker = ByteArray(8).also { source.get(it) }
            val version = source.short.toInt()
            if (!marker.contentEquals(MAGIC) || version != BOUND_VERSION) {
                throw VaultFailure(VaultFailureCode.CORRUPT)
            }
            return version to AndroidVaultProfile.fromTag(source.get())
        }
    }

    fun matches(form: AndroidVaultStorageForm): Boolean = version == form.version && profile == form.profile
}
