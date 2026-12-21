package com.keplr.vizor.vault

import java.nio.ByteBuffer

/** Distinct encrypted root record, not an 80-byte seed envelope. */
internal class WalletRootEnvelope(
    val profile: AndroidVaultProfile,
    val iv: ByteArray,
    val ciphertext: ByteArray
) : AutoCloseable {
    fun encode(): ByteArray =
        ByteBuffer.allocate(103).put(MAGIC).putShort(1).put(profile.tag).put(iv).put(ciphertext)
            .array()

    override fun close() {
        iv.fill(0)
        ciphertext.fill(0)
    }

    companion object {
        private val MAGIC = "VVROOT01".encodeToByteArray()
        fun aad(profile: AndroidVaultProfile): ByteArray = MAGIC + byteArrayOf(
            0,
            1,
            profile.tag
        ) + "vault.multi-wallet.root.v1".encodeToByteArray()

        fun parse(bytes: ByteArray): WalletRootEnvelope {
            if (bytes.size != 103 || !bytes.copyOfRange(0, 8)
                    .contentEquals(MAGIC) || bytes[8] != 0.toByte() || bytes[9] != 1.toByte()
            ) throw VaultFailure(VaultFailureCode.CUSTODY_CORRUPT)
            return WalletRootEnvelope(
                AndroidVaultProfile.fromTag(bytes[10]),
                bytes.copyOfRange(11, 23),
                bytes.copyOfRange(23, 103)
            )
        }
    }
}

internal fun requirePendingSetupKey(keys: MultiWalletRootKeys) {
    val observation = keys.observationForInventory(
        AndroidVaultStorageForm.bound(AndroidVaultProfile.TEE, VaultNetwork.MAINNET),
    )
    if (AndroidVaultProfile.entries.none { WalletRootKeyAdmission.accepts(it, observation) }) {
        throw VaultFailure(VaultFailureCode.UNAVAILABLE)
    }
}
