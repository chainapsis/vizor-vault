package com.keplr.vizor.vault

import android.app.Activity
import android.content.Context
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.CancellationSignal
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyInfo
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import java.nio.ByteBuffer
import java.nio.file.Files
import java.nio.file.NoSuchFileException
import java.nio.file.StandardCopyOption
import java.security.KeyStore
import java.security.SecureRandom
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import java.util.concurrent.atomic.AtomicBoolean

internal enum class WalletCredentialMethod(val wire: Byte) {
    PIN(1), PASSWORD(2);

    companion object {
        fun fromWire(value: Byte): WalletCredentialMethod? = entries.firstOrNull { it.wire == value }
    }
}

internal fun walletCredentialMethod(bytes: ByteArray): WalletCredentialMethod? = when {
    bytes.size == 6 && bytes.all { it.toInt() in 48..57 } -> WalletCredentialMethod.PIN
    bytes.size in 8..64 && bytes.all { it.toInt() in 0x21..0x7e } &&
        bytes.any { it.toInt().toChar().isLetter() } &&
        bytes.any { it.toInt().toChar().isDigit() } &&
        bytes.any { !it.toInt().toChar().isLetterOrDigit() } -> WalletCredentialMethod.PASSWORD
    else -> null
}

internal interface WalletCredentialOverlay : AutoCloseable {
    val blocksUserBack: Boolean
    fun handleBack(): Boolean
    fun interrupt(failure: VaultFailure)
}

internal data class WalletCredentialBinding(
    val method: WalletCredentialMethod,
    val walletId: ByteArray,
) : AutoCloseable {
    init { require(walletId.size == 16) }
    override fun close() = walletId.fill(0)

    companion object {
        fun parse(bytes: ByteArray): WalletCredentialBinding? {
            if (bytes.size != 17) return null
            val method = WalletCredentialMethod.fromWire(bytes[0]) ?: return null
            val id = bytes.copyOfRange(1, 17)
            if (id.all { it == 0.toByte() }) { id.fill(0); return null }
            return WalletCredentialBinding(method, id)
        }
    }
}

internal fun readSelectedCredentialBinding(): WalletCredentialBinding = WalletNative.call(22).use { reply ->
    if (reply.outcome != 0) throw walletRefusal(reply)
    WalletCredentialBinding.parse(reply.extra) ?: throw VaultFailure(VaultFailureCode.NATIVE)
}

internal fun strictlyDeleteBiometricBinding(
    aliasId: ByteArray,
    deleteAlias: () -> Unit,
    aliasStillExists: () -> Boolean,
    deleteRecord: () -> Unit,
    recordStillExists: () -> Boolean,
) {
    try {
        deleteAlias()
        if (aliasStillExists()) throw VaultFailure(VaultFailureCode.STORAGE)
        deleteRecord()
        if (recordStillExists()) throw VaultFailure(VaultFailureCode.STORAGE)
    } catch (_: Exception) {
        throw VaultFailure(VaultFailureCode.STORAGE)
    } finally {
        aliasId.fill(0)
    }
}

internal object AndroidVaultBiometrics {
    enum class Outcome { NOT_CONFIGURED, SUCCESS, CANCELLED, INVALIDATED, UNAVAILABLE, STORAGE }

    private const val PREFIX = "com.keplr.vizor.vault.biometric.v1."
    private const val RECORD_VERSION: Byte = 2
    private const val ALIAS_ID_BYTES = 16
    private const val CHALLENGE_BYTES = 32
    private const val IV_BYTES = 12

    fun displayName(context: Context): String {
        val manager = context.packageManager
        return if (manager.hasSystemFeature(android.content.pm.PackageManager.FEATURE_FINGERPRINT) &&
            !manager.hasSystemFeature(android.content.pm.PackageManager.FEATURE_FACE)) "Fingerprint"
        else "Biometrics"
    }

    fun isAvailable(context: Context): Boolean {
        val visualOverride = context.packageName.endsWith(".e2e") &&
            (context as? Activity)?.intent?.getBooleanExtra("vaultBiometricVisualAvailable", false) == true
        return visualOverride || android.os.Build.VERSION.SDK_INT >= 31 &&
            context.getSystemService(BiometricManager::class.java)
                .canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG) == BiometricManager.BIOMETRIC_SUCCESS
    }

    fun isConfigured(context: Context, walletId: ByteArray): Boolean = try {
        Files.readAttributes(recordPath(context, walletId), java.nio.file.attribute.BasicFileAttributes::class.java)
        true
    } catch (_: NoSuchFileException) {
        false
    } catch (_: Exception) {
        true
    }

    fun configuredForSettings(context: Context, walletId: ByteArray): Boolean =
        readRecord(context, walletId)?.use { true } ?: false

    fun disable(context: Context, walletId: ByteArray) {
        val aliasId = try {
            readRecord(context, walletId)?.use { it.aliasId.copyOf() }
        } catch (_: Exception) {
            throw VaultFailure(VaultFailureCode.STORAGE)
        } ?: return
        val path = recordPath(context, walletId)
        val store = try { keyStore() } catch (_: Exception) {
            aliasId.fill(0)
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
        val name = alias(aliasId)
        strictlyDeleteBiometricBinding(
            aliasId = aliasId,
            deleteAlias = { store.deleteEntry(name) },
            aliasStillExists = { store.containsAlias(name) },
            deleteRecord = { Files.deleteIfExists(path) },
            recordStillExists = {
                try {
                    Files.readAttributes(path, java.nio.file.attribute.BasicFileAttributes::class.java)
                    true
                } catch (_: NoSuchFileException) {
                    false
                }
            },
        )
    }

    fun authenticate(
        activity: Activity,
        binding: WalletCredentialBinding,
        reason: String,
        completed: (Outcome) -> Unit,
    ): CancellationSignal? {
        val walletId = binding.walletId.copyOf()
        val record = try { readRecord(activity, walletId) } catch (_: Exception) {
            walletId.fill(0); completed(Outcome.UNAVAILABLE); return null
        } ?: return null.also { walletId.fill(0); completed(Outcome.NOT_CONFIGURED) }
        val cipher = try {
            val key = keyStore().getKey(alias(record.aliasId), null) as? SecretKey ?: run {
                record.close()
                return invalidated(activity, walletId) { walletId.fill(0); completed(it) }
            }
            Cipher.getInstance("AES/GCM/NoPadding").apply {
                init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, record.iv))
            }
        } catch (_: KeyPermanentlyInvalidatedException) {
            record.close()
            return invalidated(activity, walletId) { walletId.fill(0); completed(it) }
        } catch (_: Exception) {
            record.close()
            walletId.fill(0)
            completed(Outcome.UNAVAILABLE); return null
        }
        return prompt(activity, cipher, reason) { result, authenticated ->
            if (result != Outcome.SUCCESS || authenticated == null) {
                record.close()
                walletId.fill(0)
                completed(result); return@prompt
            }
            val plaintext = try { authenticated.doFinal(record.ciphertext) }
            catch (_: KeyPermanentlyInvalidatedException) {
                record.close(); completeInvalidation(activity, walletId, completed); return@prompt
            } catch (_: AEADBadTagException) {
                record.close(); completeInvalidation(activity, walletId, completed); return@prompt
            } catch (_: Exception) {
                record.close()
                walletId.fill(0)
                completed(Outcome.UNAVAILABLE); return@prompt
            }
            record.close()
            val valid = plaintext.size == CHALLENGE_BYTES && plaintext.any { it != 0.toByte() }
            plaintext.fill(0)
            if (valid) { walletId.fill(0); completed(Outcome.SUCCESS) }
            else completeInvalidation(activity, walletId, completed)
        }
    }

    fun enroll(
        activity: Activity,
        binding: WalletCredentialBinding,
        completed: (Outcome) -> Unit,
    ): CancellationSignal? {
        try { disable(activity, binding.walletId) } catch (_: Exception) {
            completed(Outcome.STORAGE)
            return null
        }
        return try { beginEnrollment(activity, binding.method) { outcome, pending ->
            if (outcome != Outcome.SUCCESS || pending == null) {
                pending?.close()
                completed(outcome)
                return@beginEnrollment
            }
            try {
                pending.bind(binding)
                pending.commit()
                completed(Outcome.SUCCESS)
            } catch (failure: Exception) {
                pending.close()
                completed(if ((failure as? VaultFailure)?.code == VaultFailureCode.STORAGE)
                    Outcome.STORAGE else Outcome.UNAVAILABLE)
            }
        } } catch (failure: Exception) {
            completed(if ((failure as? VaultFailure)?.code == VaultFailureCode.STORAGE)
                Outcome.STORAGE else Outcome.UNAVAILABLE)
            null
        }
    }

    /**
     * Performs the system biometric check before setup owns a wallet id. The
     * returned enrollment owns one random per-vault key until command 14 binds
     * it to the exact wallet identity or setup closes it.
     */
    fun beginEnrollment(
        activity: Activity,
        method: WalletCredentialMethod,
        completed: (Outcome, PendingEnrollment?) -> Unit,
    ): CancellationSignal? {
        if (!isAvailable(activity) || activity.packageName.endsWith(".e2e") &&
            activity.intent.getBooleanExtra("vaultBiometricVisualAvailable", false)) {
            completed(Outcome.UNAVAILABLE, null)
            return null
        }
        val aliasId = ByteArray(ALIAS_ID_BYTES).also(SecureRandom()::nextBytes)
        val keyName = alias(aliasId)
        val key = try { generateHardwareKey(keyName) }
        catch (_: Exception) {
            aliasId.fill(0); completed(Outcome.UNAVAILABLE, null); return null
        }
        val cipher = try {
            Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key) }
        } catch (_: Exception) {
            runCatching { keyStore().deleteEntry(keyName) }
            aliasId.fill(0); completed(Outcome.UNAVAILABLE, null); return null
        }
        return prompt(activity, cipher, "Confirm biometrics for this vault") { outcome, authenticated ->
            if (outcome != Outcome.SUCCESS || authenticated == null) {
                runCatching { keyStore().deleteEntry(keyName) }
                aliasId.fill(0)
                completed(outcome, null)
                return@prompt
            }
            val challenge = ByteArray(CHALLENGE_BYTES)
            try {
                SecureRandom().nextBytes(challenge)
                val ciphertext = authenticated.doFinal(challenge)
                completed(Outcome.SUCCESS, PendingEnrollment(
                    activity.applicationContext, method, aliasId,
                    authenticated.iv.copyOf(), ciphertext,
                ))
            } catch (_: Exception) {
                runCatching { keyStore().deleteEntry(keyName) }
                aliasId.fill(0)
                completed(Outcome.UNAVAILABLE, null)
            } finally { challenge.fill(0) }
        }
    }

    internal class PendingEnrollment(
        private val context: Context,
        val method: WalletCredentialMethod,
        private val aliasId: ByteArray,
        private val iv: ByteArray,
        private val ciphertext: ByteArray,
    ) : AutoCloseable {
        private val settled = AtomicBoolean(false)
        private var boundWalletId: ByteArray? = null

        @Synchronized fun bind(binding: WalletCredentialBinding) {
            check(!settled.get())
            if (binding.method != method) throw VaultFailure(VaultFailureCode.BINDING_MISMATCH)
            boundWalletId?.let { current ->
                if (exactEquals(current, binding.walletId)) return
                removeRecordIfOwned(current)
                current.fill(0)
                boundWalletId = null
            }
            writeRecord(context, binding.walletId, aliasId, iv, ciphertext)
            boundWalletId = binding.walletId.copyOf()
        }

        @Synchronized fun commit() {
            check(boundWalletId != null)
            if (!settled.compareAndSet(false, true)) return
            eraseOwnedBytes()
        }

        @Synchronized override fun close() {
            if (!settled.compareAndSet(false, true)) return
            val exactAlias = aliasId.copyOf()
            boundWalletId?.let { walletId -> runCatching { removeRecordIfOwned(walletId) } }
            runCatching { keyStore().deleteEntry(alias(exactAlias)) }
            exactAlias.fill(0)
            eraseOwnedBytes()
        }

        private fun removeRecordIfOwned(walletId: ByteArray) {
            val current = readRecord(context, walletId)
            val matches = current != null && exactEquals(current.aliasId, aliasId)
            current?.close()
            if (matches) Files.deleteIfExists(recordPath(context, walletId))
        }

        private fun eraseOwnedBytes() {
            aliasId.fill(0); iv.fill(0); ciphertext.fill(0)
            boundWalletId?.fill(0); boundWalletId = null
        }
    }

    private fun prompt(
        activity: Activity,
        cipher: Cipher,
        reason: String,
        completed: (Outcome, Cipher?) -> Unit,
    ): CancellationSignal {
        val cancellation = CancellationSignal()
        val settled = AtomicBoolean(false)
        fun finish(outcome: Outcome, authenticated: Cipher?) {
            if (!settled.compareAndSet(false, true)) return
            if (cancellation.isCanceled) completed(Outcome.CANCELLED, null)
            else completed(outcome, authenticated)
        }
        val prompt = BiometricPrompt.Builder(activity)
            .setTitle("Unlock Vizor Vault")
            .setSubtitle(reason)
            .setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
            .setNegativeButton("Cancel", activity.mainExecutor) { _, _ -> finish(Outcome.CANCELLED, null) }
            .build()
        prompt.authenticate(BiometricPrompt.CryptoObject(cipher), cancellation, activity.mainExecutor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                    finish(Outcome.SUCCESS, result.cryptoObject?.cipher)
                }

                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                    val outcome = when (errorCode) {
                        BiometricPrompt.BIOMETRIC_ERROR_CANCELED,
                        BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED -> Outcome.CANCELLED
                        else -> Outcome.UNAVAILABLE
                    }
                    finish(outcome, null)
                }
            })
        return cancellation
    }

    private fun generateHardwareKey(name: String): SecretKey {
        fun generate(strongBox: Boolean): SecretKey {
            val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
            val builder = KeyGenParameterSpec.Builder(name, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setUserAuthenticationRequired(true)
                .setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG)
                .setInvalidatedByBiometricEnrollment(true)
            if (strongBox) builder.setIsStrongBoxBacked(true)
            generator.init(builder.build())
            return generator.generateKey()
        }
        val key = try { generate(true) } catch (_: Exception) {
            runCatching { keyStore().deleteEntry(name) }
            generate(false)
        }
        val factory = javax.crypto.SecretKeyFactory.getInstance(key.algorithm, "AndroidKeyStore")
        val info = factory.getKeySpec(key, KeyInfo::class.java) as KeyInfo
        if (info.securityLevel !in setOf(KeyProperties.SECURITY_LEVEL_TRUSTED_ENVIRONMENT,
                KeyProperties.SECURITY_LEVEL_STRONGBOX)) {
            keyStore().deleteEntry(name)
            throw IllegalStateException("Biometric key is not hardware-backed")
        }
        return key
    }

    private fun invalidated(
        context: Context,
        walletId: ByteArray,
        completed: (Outcome) -> Unit,
    ): CancellationSignal? {
        completeInvalidation(context, walletId, completed)
        return null
    }

    private fun completeInvalidation(
        context: Context,
        walletId: ByteArray,
        completed: (Outcome) -> Unit,
    ) {
        val outcome = try {
            disable(context, walletId)
            Outcome.INVALIDATED
        } catch (_: Exception) {
            Outcome.STORAGE
        }
        walletId.fill(0)
        completed(outcome)
    }

    private fun writeRecord(
        context: Context,
        walletId: ByteArray,
        aliasId: ByteArray,
        iv: ByteArray,
        ciphertext: ByteArray,
    ) {
        require(aliasId.size == ALIAS_ID_BYTES)
        require(iv.size == IV_BYTES && ciphertext.size == CHALLENGE_BYTES + 16)
        val path = recordPath(context, walletId)
        Files.createDirectories(path.parent)
        val temporary = path.resolveSibling(path.fileName.toString() + ".new")
        val bytes = ByteBuffer.allocate(1 + ALIAS_ID_BYTES + IV_BYTES + ciphertext.size)
            .put(RECORD_VERSION).put(aliasId).put(iv).put(ciphertext).array()
        try {
            Files.write(temporary, bytes)
            Files.move(temporary, path, StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
        } finally { bytes.fill(0); Files.deleteIfExists(temporary) }
    }

    private class Record(
        val aliasId: ByteArray,
        val iv: ByteArray,
        val ciphertext: ByteArray,
    ) : AutoCloseable {
        override fun close() { aliasId.fill(0); iv.fill(0); ciphertext.fill(0) }
    }

    private fun readRecord(context: Context, walletId: ByteArray): Record? {
        val bytes = try { Files.readAllBytes(recordPath(context, walletId)) }
        catch (_: NoSuchFileException) { return null }
        return try {
            if (bytes.size != 1 + ALIAS_ID_BYTES + IV_BYTES + CHALLENGE_BYTES + 16 ||
                bytes[0] != RECORD_VERSION)
                throw IllegalStateException("Malformed biometric binding")
            Record(
                bytes.copyOfRange(1, 1 + ALIAS_ID_BYTES),
                bytes.copyOfRange(1 + ALIAS_ID_BYTES, 1 + ALIAS_ID_BYTES + IV_BYTES),
                bytes.copyOfRange(1 + ALIAS_ID_BYTES + IV_BYTES, bytes.size),
            )
        } finally { bytes.fill(0) }
    }

    private fun recordPath(context: Context, walletId: ByteArray) =
        context.noBackupFilesDir.toPath().resolve("vault-biometric-v1").resolve(hex(walletId))
    private fun alias(aliasId: ByteArray) = PREFIX + hex(aliasId)
    private fun exactEquals(left: ByteArray, right: ByteArray): Boolean {
        if (left.size != right.size) return false
        var difference = 0
        left.indices.forEach { difference = difference or (left[it].toInt() xor right[it].toInt()) }
        return difference == 0
    }
    private fun hex(bytes: ByteArray) = bytes.joinToString("") { "%02x".format(it.toInt() and 0xff) }
    private fun keyStore() = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
}
