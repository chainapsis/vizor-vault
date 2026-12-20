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
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
            generateKey()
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
