package com.keplr.vizor.vault

import android.os.CancellationSignal
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey

/** Emulator OS effects only. The real encrypted challenge, wallet binding and Rust work remain mandatory. */
internal class CoveragePromptDevice(private val activity: E2EMainActivity) : BiometricPromptDevice {
    @Volatile var prompts = 0
    @Volatile var cancelNext = false
    @Volatile var afterWrite: (() -> Unit)? = null

    override fun createKey(alias: String): SecretKey =
        KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
            init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setKeySize(256)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
            generateKey().also { verifyKey(alias, it) }
        }

    // Only the emulator prompt is simulated. The challenge key must still
    // be the generated, non-exportable AndroidKeyStore key for this record.
    override fun verifyKey(alias: String, key: SecretKey) {
        val factory = javax.crypto.SecretKeyFactory.getInstance(key.algorithm, "AndroidKeyStore")
        val info = factory.getKeySpec(key, android.security.keystore.KeyInfo::class.java)
            as android.security.keystore.KeyInfo
        check(info.keystoreAlias == alias && info.origin == KeyProperties.ORIGIN_GENERATED)
        check(key.encoded == null && key.algorithm == KeyProperties.KEY_ALGORITHM_AES && info.keySize == 256)
        check(info.purposes == (KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT))
        check(info.blockModes.singleOrNull() == KeyProperties.BLOCK_MODE_GCM)
        check(info.encryptionPaddings.singleOrNull() == KeyProperties.ENCRYPTION_PADDING_NONE)
    }

    override fun prompt(signal: CancellationSignal, respond: (Boolean) -> Unit) {
        activity.mainExecutor.execute {
            prompts++
            val cancel = cancelNext
            cancelNext = false
            respond(!cancel && !signal.isCanceled)
        }
    }

    override fun policyWritten() { afterWrite?.invoke() }
}
