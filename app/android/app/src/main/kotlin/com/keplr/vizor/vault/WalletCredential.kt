package com.keplr.vizor.vault
import androidx.annotation.StringRes
import android.app.Activity
import android.content.Context
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.CancellationSignal
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyInfo
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.security.keystore.UserNotAuthenticatedException
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.NoSuchFileException
import java.nio.file.Path
import java.nio.file.StandardCopyOption
import java.nio.file.StandardOpenOption.CREATE
import java.nio.file.StandardOpenOption.TRUNCATE_EXISTING
import java.nio.file.StandardOpenOption.WRITE
import java.security.KeyStore
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import java.util.concurrent.atomic.AtomicBoolean
internal enum class WalletSigningPolicy(val wire: Byte, val channelValue: String) {
    CREDENTIAL(1, "credential"), CREDENTIAL_THEN_BIOMETRICS(2, "credentialThenBiometrics");
    companion object {
        fun fromWire(value: Byte) = entries.firstOrNull { it.wire == value }
        fun fromChannel(value: Any?) = entries.firstOrNull { it.channelValue == value }
        fun fromRequest(arguments: Any?): WalletSigningPolicy? {
            val fields = arguments as? Map<*, *> ?: return null
            if (fields.keys != setOf("version", "policy") || fields["version"] !is Int || fields["version"] != 1)
                return null
            return fromChannel(fields["policy"])
        }
    }
}
internal fun walletCredentialMethod(bytes: ByteArray): WalletCredentialMethod? = when {
    bytes.size == VaultLimits.PIN_DIGITS && bytes.all { it.toInt() in 48..57 } -> WalletCredentialMethod.PIN
    bytes.size in VaultLimits.PASSWORD_MIN_BYTES..VaultLimits.PASSWORD_MAX_BYTES && bytes.all { it.toInt() in 0x21..0x7e } &&
        bytes.any { it.toInt().toChar().isLetter() } &&
        bytes.any { it.toInt().toChar().isDigit() } &&
        bytes.any { !it.toInt().toChar().isLetterOrDigit() } -> WalletCredentialMethod.PASSWORD
    else -> null
}
internal interface WalletCredentialHandle : AutoCloseable {
    fun prepareBiometrics(ready: (Boolean) -> Unit)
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
            val method = WalletCredentialMethod.entries.firstOrNull { it.wire == bytes[0] } ?: return null
            val id = bytes.copyOfRange(1, 17)
            if (id.all { it == 0.toByte() }) { id.fill(0); return null }
            return WalletCredentialBinding(method, id)
        }
    }
}
internal fun readSelectedCredentialBinding(): WalletCredentialBinding = WalletNative.call(22, *WalletPackets.credentialBinding()).use { reply ->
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
internal fun strictlyClosePendingBiometricMaterial(
    aliasId: ByteArray,
    walletId: ByteArray?,
    recordIsOwned: () -> Boolean,
    deleteAlias: () -> Unit,
    aliasStillExists: () -> Boolean,
    deleteRecord: () -> Unit,
    recordStillExists: () -> Boolean,
) {
    var cleanupFailed = false
    val ownsRecord = try { walletId != null && recordIsOwned() }
    catch (_: Exception) { cleanupFailed = true; false }
    var aliasRemoved = false
    try {
        deleteAlias()
        aliasRemoved = !aliasStillExists()
        if (!aliasRemoved) cleanupFailed = true
    } catch (_: Exception) {
        cleanupFailed = true
    }
    if (aliasRemoved && ownsRecord) try {
        deleteRecord()
        if (recordStillExists()) cleanupFailed = true
    } catch (_: Exception) {
        cleanupFailed = true
    }
    aliasId.fill(0)
    walletId?.fill(0)
    if (cleanupFailed) throw VaultFailure(VaultFailureCode.STORAGE)
}
internal interface BiometricPromptDevice {
    fun createKey(alias: String): SecretKey
    fun verifyKey(alias: String, key: SecretKey)
    fun prompt(signal: CancellationSignal, respond: (Boolean) -> Unit)
    fun policyWritten()
}

private fun promptDevice(context: Context): BiometricPromptDevice? =
    if (BuildConfig.BUILD_TYPE == "e2e") (context as? MainActivity)?.biometricPromptDevice else null

internal object AndroidVaultBiometrics {
    enum class Outcome { NOT_CONFIGURED, SUCCESS, CANCELLED, INVALIDATED, UNAVAILABLE, LOCKED_OUT, STORAGE }
    internal fun providerFailure(failure: Exception): Outcome =
        if (failure is UserNotAuthenticatedException) Outcome.UNAVAILABLE else Outcome.STORAGE
    internal fun authenticationResult(outcome: Outcome, hasCipher: Boolean): Outcome =
        if (outcome == Outcome.SUCCESS && !hasCipher) Outcome.STORAGE else outcome
    internal fun promptFailure(errorCode: Int): Outcome = when (errorCode) {
        BiometricPrompt.BIOMETRIC_ERROR_CANCELED,
        BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED -> Outcome.CANCELLED
        BiometricPrompt.BIOMETRIC_ERROR_HW_UNAVAILABLE,
        BiometricPrompt.BIOMETRIC_ERROR_UNABLE_TO_PROCESS,
        BiometricPrompt.BIOMETRIC_ERROR_TIMEOUT -> Outcome.UNAVAILABLE
        BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT,
        BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT_PERMANENT -> Outcome.LOCKED_OUT
        else -> Outcome.STORAGE
    }
    private fun credentialPromptFailure(errorCode: Int): Outcome = when (errorCode) {
        BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT,
        BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT_PERMANENT -> Outcome.LOCKED_OUT
        else -> removalPromptFailure(errorCode)
    }
    internal fun removalPromptFailure(errorCode: Int): Outcome = when (errorCode) {
        BiometricPrompt.BIOMETRIC_ERROR_HW_UNAVAILABLE,
        BiometricPrompt.BIOMETRIC_ERROR_HW_NOT_PRESENT,
        BiometricPrompt.BIOMETRIC_ERROR_NO_BIOMETRICS,
        BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT,
        BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT_PERMANENT -> Outcome.UNAVAILABLE
        BiometricPrompt.BIOMETRIC_ERROR_CANCELED,
        BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED,
        BiometricPrompt.BIOMETRIC_ERROR_TIMEOUT,
        BiometricPrompt.BIOMETRIC_ERROR_UNABLE_TO_PROCESS -> Outcome.CANCELLED
        else -> Outcome.STORAGE
    }
    /** Maps raw removal prompt error codes for Rust settings DISABLE (review S9). */
    internal fun settingsRemovalOutcome(errorCode: Int): Int = when (errorCode) {
        BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT,
        BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT_PERMANENT -> SettingsBiometric.LOCKOUT
        else -> when (removalPromptFailure(errorCode)) {
            Outcome.SUCCESS -> SettingsBiometric.SUCCESS
            Outcome.UNAVAILABLE -> SettingsBiometric.UNAVAILABLE
            Outcome.LOCKED_OUT -> SettingsBiometric.LOCKOUT
            Outcome.INVALIDATED -> SettingsBiometric.INVALIDATED
            Outcome.CANCELLED -> SettingsBiometric.CANCELLED
            Outcome.NOT_CONFIGURED -> SettingsBiometric.NOT_CONFIGURED
            Outcome.STORAGE -> SettingsBiometric.STORAGE
        }
    }
    private const val PREFIX = "com.keplr.vizor.vault.biometric.v1."
    private const val RECORD_VERSION: Byte = 3
    private const val ALIAS_ID_BYTES = 16
    private const val CHALLENGE_BYTES = 32
    private const val IV_BYTES = 12
    fun displayName(context: Context): String {
        val manager = context.packageManager
        return if (manager.hasSystemFeature(android.content.pm.PackageManager.FEATURE_FINGERPRINT) &&
            !manager.hasSystemFeature(android.content.pm.PackageManager.FEATURE_FACE)) "Fingerprint"
        else "Biometrics"
    }
    fun policyChangedFailureCode(context: Context): VaultFailureCode =
        if (displayName(context) == "Fingerprint") VaultFailureCode.BIOMETRIC_POLICY_CHANGED_FINGERPRINT
        else VaultFailureCode.BIOMETRIC_POLICY_CHANGED_BIOMETRICS
    enum class Availability { AVAILABLE, NO_HARDWARE, NOT_ENROLLED, LOCKED_OUT, UNAVAILABLE }
    /** Presentation only. Authorization continues to use isAvailable and the OS prompt. */
    fun setupAvailability(context: Context): Availability {
        if (isAvailable(context)) return Availability.AVAILABLE
        if (android.os.Build.VERSION.SDK_INT < 31) return Availability.UNAVAILABLE
        return classifySetupAvailability(
            context.getSystemService(BiometricManager::class.java)
                .canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG),
        )
    }
    internal fun classifySetupAvailability(status: Int): Availability = when (status) {
        BiometricManager.BIOMETRIC_SUCCESS -> Availability.AVAILABLE
        BiometricManager.BIOMETRIC_ERROR_NO_HARDWARE -> Availability.NO_HARDWARE
        BiometricManager.BIOMETRIC_ERROR_NONE_ENROLLED -> Availability.NOT_ENROLLED
        else -> Availability.UNAVAILABLE
    }
    /** Lockout is reported by the prompt, never by canAuthenticate. */
    fun isAvailable(context: Context): Boolean {
        val visualOverride = context.packageName.endsWith(".e2e") &&
            (context as? Activity)?.intent?.getBooleanExtra("vaultBiometricVisualAvailable", false) == true
        return promptDevice(context) != null || visualOverride || android.os.Build.VERSION.SDK_INT >= 31 &&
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
    fun signingSettings(context: Context, walletId: ByteArray): Pair<WalletSigningPolicy, Boolean> = try {
        readRecord(context, walletId)?.use { it.policy to true } ?: (WalletSigningPolicy.CREDENTIAL to false)
    } catch (_: Exception) { throw VaultFailure(VaultFailureCode.STORAGE) }
    fun signingPolicy(context: Context, walletId: ByteArray): WalletSigningPolicy =
        signingSettings(context, walletId).first
    fun configureSigningPolicy(
        context: Context,
        walletId: ByteArray,
        policy: WalletSigningPolicy,
        syncDirectory: (Path) -> Unit = ::syncVaultDirectory,
        current: () -> Boolean,
    ) {
        if (!current()) throw VaultFailure(VaultFailureCode.CANCELLED)
        val record = try { readRecord(context, walletId) }
        catch (_: Exception) { throw VaultFailure(VaultFailureCode.STORAGE) }
        if (record == null) {
            if (policy != WalletSigningPolicy.CREDENTIAL) throw VaultFailure(VaultFailureCode.UNAVAILABLE)
            if (!current()) throw VaultFailure(VaultFailureCode.CANCELLED)
            return
        }
        record.use {
            writeRecord(context, walletId, it.aliasId, it.iv, it.ciphertext,
                { AndroidVaultStorageGate.process.block() }, policy = policy,
                syncDirectory = syncDirectory, current = current)
        }
    }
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
            deleteRecord = { deleteRecordDurably(path) },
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
        @StringRes reason: Int,
        completed: (Outcome) -> Unit,
    ): CancellationSignal? = authenticate(activity, binding, reason,
        retireInvalidated = true, classifyFailure = ::promptFailure, completed = completed)
    /** Removal must retain an invalidated binding until its credential fallback succeeds. */
    fun authenticateForRemoval(
        activity: Activity,
        binding: WalletCredentialBinding,
        completed: (Outcome) -> Unit,
    ): CancellationSignal? = authenticate(activity, binding, R.string.native_biometric_turn_off,
        retireInvalidated = false, classifyFailure = ::removalPromptFailure, completed = completed)
    /** Rust decides whether an INVALIDATED result retires through its explicit work action. */
    internal fun authenticateCredential(
        activity: Activity,
        binding: WalletCredentialBinding,
        completed: (Outcome) -> Unit,
    ): CancellationSignal? = authenticate(activity, binding, R.string.native_biometric_second_step,
        retireInvalidated = false, classifyFailure = ::credentialPromptFailure, completed = completed)
    private fun authenticate(
        activity: Activity,
        binding: WalletCredentialBinding,
        @StringRes reason: Int,
        retireInvalidated: Boolean,
        classifyFailure: (Int) -> Outcome,
        completed: (Outcome) -> Unit,
    ): CancellationSignal? {
        val walletId = binding.walletId.copyOf()
        val record = try { readRecord(activity, walletId) } catch (_: Exception) {
            walletId.fill(0); completed(Outcome.STORAGE); return null
        } ?: return null.also { walletId.fill(0); completed(Outcome.NOT_CONFIGURED) }
        val cipher = try {
            val key = keyStore().getKey(alias(record.aliasId), null) as? SecretKey ?: run {
                record.close()
                return invalidated(activity, walletId, retireInvalidated) { walletId.fill(0); completed(it) }
            }
            promptDevice(activity)?.verifyKey(alias(record.aliasId), key)
                ?: verifyBiometricKey(key, allowTestProvider(activity))
            Cipher.getInstance("AES/GCM/NoPadding").apply {
                init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, record.iv))
            }
        } catch (_: KeyPermanentlyInvalidatedException) {
            record.close()
            return invalidated(activity, walletId, retireInvalidated) { walletId.fill(0); completed(it) }
        } catch (failure: Exception) {
            record.close()
            walletId.fill(0)
            completed(providerFailure(failure)); return null
        }
        return promptWithPolicy(activity, cipher, reason, null, classifyFailure) { result, authenticated ->
            if (result != Outcome.SUCCESS || authenticated == null) {
                record.close()
                walletId.fill(0)
                completed(result); return@promptWithPolicy
            }
            val plaintext = try { authenticated.doFinal(record.ciphertext) }
            catch (_: KeyPermanentlyInvalidatedException) {
                record.close(); completeInvalidation(activity, walletId, retireInvalidated, completed); return@promptWithPolicy
            } catch (failure: Exception) {
                record.close()
                walletId.fill(0)
                completed(providerFailure(failure)); return@promptWithPolicy
            }
            val valid = try {
                record.close()
                plaintext.size == CHALLENGE_BYTES && plaintext.any { it != 0.toByte() }
            } finally { plaintext.fill(0) }
            if (valid) { walletId.fill(0); completed(Outcome.SUCCESS) }
            else { walletId.fill(0); completed(Outcome.STORAGE) }
        }
    }
    fun enroll(
        activity: Activity,
        binding: WalletCredentialBinding,
        current: () -> Boolean,
        completed: (Outcome) -> Unit,
    ): EnrollmentOperation? {
        if (!current()) { completed(Outcome.CANCELLED); return null }
        try { disable(activity, binding.walletId) } catch (_: Exception) {
            completed(Outcome.STORAGE)
            return null
        }
        return try { beginEnrollment(activity, binding.method) { outcome, pending ->
            if (outcome != Outcome.SUCCESS || pending == null) {
                val cleanup = runCatching { pending?.close() }
                completed(if (cleanup.isFailure) Outcome.STORAGE else outcome)
                return@beginEnrollment
            }
            completed(completeEnrollment(binding, pending, current))
        } } catch (failure: Exception) {
            completed(providerFailure(failure))
            null
        }
    }
    internal fun completeEnrollment(
        binding: WalletCredentialBinding,
        pending: PendingEnrollment,
        current: () -> Boolean,
    ): Outcome = try {
        if (!current()) throw VaultFailure(VaultFailureCode.CANCELLED)
        pending.bind(binding)
        if (!current()) throw VaultFailure(VaultFailureCode.CANCELLED)
        pending.commit()
        Outcome.SUCCESS
    } catch (failure: Exception) {
        val cleanup = runCatching { pending.close() }
        if (cleanup.isFailure) Outcome.STORAGE
        else if ((failure as? VaultFailure)?.code == VaultFailureCode.CANCELLED)
            Outcome.CANCELLED else providerFailure(failure)
    }
    /**
     * Performs the system biometric check before setup owns a wallet id. The
     * returned enrollment owns one random per-vault key until command 14 binds
     * it to the exact wallet identity or setup closes it.
     */
    fun beginEnrollment(
        activity: Activity,
        method: WalletCredentialMethod,
        setupPromptError: ((Int) -> Unit)? = null,
        completed: (Outcome, PendingEnrollment?) -> Unit,
    ): EnrollmentOperation? {
        if (!isAvailable(activity) || activity.packageName.endsWith(".e2e") &&
            activity.intent.getBooleanExtra("vaultBiometricVisualAvailable", false)) {
            completed(Outcome.UNAVAILABLE, null)
            return null
        }
        val aliasId = ByteArray(ALIAS_ID_BYTES).also(SecureRandom()::nextBytes)
        val keyName = alias(aliasId)
        val allowUnverifiedTestSecurityLevel = allowTestProvider(activity)
        val key = try { promptDevice(activity)?.createKey(keyName) ?: generateHardwareKey(keyName, allowUnverifiedTestSecurityLevel) }
        catch (failure: Exception) {
            finishEnrollmentFailure(keyName, aliasId, failure, completed)
            return null
        }
        val cipher = try {
            Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key) }
        } catch (failure: Exception) {
            finishEnrollmentFailure(keyName, aliasId, failure, completed)
            return null
        }
        val operation = EnrollmentOperation(aliasId, keyName)
        val delivered = AtomicBoolean(false)
        fun deliver(outcome: Outcome, pending: PendingEnrollment?) {
            if (!delivered.compareAndSet(false, true)) {
                if (runCatching { pending?.close() }.isFailure)
                    AndroidVaultStorageGate.process.block()
                return
            }
            try { completed(outcome, pending) }
            catch (_: Exception) {
                runCatching { pending?.close() }
                AndroidVaultStorageGate.process.block()
            }
        }
        return try {
            val signal = prompt(activity, cipher, R.string.native_biometric_turn_on, onError = setupPromptError) { outcome, authenticated ->
            if (outcome != Outcome.SUCCESS || authenticated == null) {
                val cleanup = runCatching { operation.close() }
                deliver(if (cleanup.isFailure) Outcome.STORAGE else outcome, null)
                return@prompt
            }
            val challenge = ByteArray(CHALLENGE_BYTES)
            var ciphertext: ByteArray? = null
            var iv: ByteArray? = null
            try {
                SecureRandom().nextBytes(challenge)
                ciphertext = authenticated.doFinal(challenge)
                iv = authenticated.iv.copyOf()
            } catch (failure: Exception) {
                val cleanup = runCatching { operation.close() }
                deliver(if (cleanup.isFailure) Outcome.STORAGE else providerFailure(failure), null)
            } finally { challenge.fill(0) }
            val encrypted = ciphertext
            val initializationVector = iv
            if (encrypted != null && initializationVector != null) {
                val pending = operation.transfer(
                    activity.applicationContext, method, initializationVector, encrypted)
                if (pending == null) {
                    initializationVector.fill(0); encrypted.fill(0)
                    deliver(Outcome.CANCELLED, null)
                } else deliver(Outcome.SUCCESS, pending)
            }
            }
            operation.attach(AutoCloseable { signal.cancel() })
            operation
        } catch (failure: Exception) {
            val cleanup = runCatching { operation.close() }
            deliver(if (cleanup.isFailure) Outcome.STORAGE else providerFailure(failure), null)
            null
        }
    }
    internal class EnrollmentOperation(
        private val aliasId: ByteArray,
        private val keyName: String,
        private val deleteKey: (String) -> Unit = ::deleteKeyStrict,
        private val blockCustody: () -> Unit = { AndroidVaultStorageGate.process.block() },
    ) : AutoCloseable {
        private var cancellation: AutoCloseable? = null
        private var settled = false
        private var transferred = false
        private var cleanupFailed = false
        @Synchronized fun attach(value: AutoCloseable) {
            if (!settled) {
                cancellation = value
                return
            }
            try { value.close() } catch (_: Exception) {
                cleanupFailed = true
                blockCustody()
                throw VaultFailure(VaultFailureCode.STORAGE)
            }
        }
        @Synchronized fun transfer(
            context: Context?,
            method: WalletCredentialMethod,
            iv: ByteArray,
            ciphertext: ByteArray,
        ): PendingEnrollment? {
            if (settled) return null
            settled = true
            transferred = true
            cancellation = null
            return PendingEnrollment(context, method, aliasId, iv, ciphertext)
        }
        @Synchronized override fun close() {
            if (settled) {
                if (cleanupFailed) throw VaultFailure(VaultFailureCode.STORAGE)
                return
            }
            settled = true
            val ownedCancellation = cancellation.also { cancellation = null }
            var clean = transferred
            if (!transferred && runCatching { deleteKey(keyName) }.isSuccess) clean = true
            if (runCatching { ownedCancellation?.close() }.isFailure) clean = false
            aliasId.fill(0)
            if (!clean) {
                cleanupFailed = true
                blockCustody()
                throw VaultFailure(VaultFailureCode.STORAGE)
            }
        }
    }
    internal class PendingEnrollment(
        private val context: Context?,
        val method: WalletCredentialMethod,
        private val aliasId: ByteArray,
        private val iv: ByteArray,
        private val ciphertext: ByteArray,
        private val cleanupMaterial: ((ByteArray, ByteArray?) -> Unit)? = null,
        private val blockCustody: () -> Unit = { AndroidVaultStorageGate.process.block() },
        private val writeBinding: ((WalletCredentialBinding, ByteArray, ByteArray, ByteArray) -> Unit)? = null,
        private val syncDirectory: (Path) -> Unit = ::syncVaultDirectory,
    ) : AutoCloseable {
        private val settled = AtomicBoolean(false)
        private var cleanupFailed = false
        private var boundWalletId: ByteArray? = null
        @Synchronized fun bind(binding: WalletCredentialBinding) {
            check(!settled.get())
            if (binding.method != method) throw VaultFailure(VaultFailureCode.BINDING_MISMATCH)
            boundWalletId?.let { current ->
                if (context != null && exactEquals(current, binding.walletId) &&
                    recordOwnedBy(context, current)) return
                if (context != null) removeRecordIfOwned(current)
                current.fill(0)
                boundWalletId = null
            }
            boundWalletId = binding.walletId.copyOf()
            if (writeBinding != null) writeBinding.invoke(binding, aliasId, iv, ciphertext)
            else writeRecord(checkNotNull(context), binding.walletId, aliasId, iv, ciphertext,
                blockCustody, syncDirectory = syncDirectory)
        }
        @Synchronized fun commit() {
            check(boundWalletId != null)
            if (!settled.compareAndSet(false, true)) return
            eraseOwnedBytes()
        }
        @Synchronized override fun close() {
            if (!settled.compareAndSet(false, true)) {
                if (cleanupFailed) throw VaultFailure(VaultFailureCode.STORAGE)
                return
            }
            val walletId = boundWalletId?.copyOf()
            val keyName = alias(aliasId)
            try {
                if (cleanupMaterial != null) cleanupMaterial.invoke(aliasId, walletId)
                else {
                    val exactContext = checkNotNull(context)
                    val store = keyStore()
                    strictlyClosePendingBiometricMaterial(
                        aliasId = aliasId,
                        walletId = walletId,
                        recordIsOwned = { walletId != null && recordOwnedBy(exactContext, walletId) },
                        deleteAlias = { store.deleteEntry(keyName) },
                        aliasStillExists = { store.containsAlias(keyName) },
                        deleteRecord = {
                            walletId?.let { deleteRecordDurably(recordPath(exactContext, it), blockCustody) }
                        },
                        recordStillExists = { walletId != null && recordExists(exactContext, walletId) },
                    )
                }
            } catch (failure: Exception) {
                aliasId.fill(0); walletId?.fill(0)
                cleanupFailed = true
                blockCustody()
                throw VaultFailure(VaultFailureCode.STORAGE)
            } finally {
                walletId?.fill(0)
                eraseOwnedBytes()
            }
        }
        private fun removeRecordIfOwned(walletId: ByteArray) {
            val exactContext = checkNotNull(context)
            if (!recordOwnedBy(exactContext, walletId)) return
            val path = recordPath(exactContext, walletId)
            try {
                deleteRecordDurably(path, blockCustody)
            } catch (failure: Exception) {
                if (failure is VaultFailure) throw failure
                throw VaultFailure(VaultFailureCode.STORAGE)
            }
        }
        private fun recordOwnedBy(context: Context, walletId: ByteArray): Boolean {
            val current = readRecord(context, walletId)
            return try { current != null && exactEquals(current.aliasId, aliasId) }
            finally { current?.close() }
        }
        private fun eraseOwnedBytes() {
            aliasId.fill(0); iv.fill(0); ciphertext.fill(0)
            boundWalletId?.fill(0); boundWalletId = null
        }
    }
    private fun prompt(
        activity: Activity,
        cipher: Cipher,
        @StringRes reason: Int,
        onError: ((Int) -> Unit)? = null,
        completed: (Outcome, Cipher?) -> Unit,
    ): CancellationSignal {
        return promptWithPolicy(activity, cipher, reason, onError, ::promptFailure, completed)
    }
    private fun promptWithPolicy(
        activity: Activity, cipher: Cipher, @StringRes reason: Int, onError: ((Int) -> Unit)?,
        failure: (Int) -> Outcome,
        completed: (Outcome, Cipher?) -> Unit,
    ): CancellationSignal {
        val cancellation = CancellationSignal()
        val settled = AtomicBoolean(false)
        fun finish(outcome: Outcome, authenticated: Cipher?, errorCode: Int? = null) {
            if (!settled.compareAndSet(false, true)) return
            // The main-executor callback reports presentation context once. An
            // observer cannot prevent settlement or alter authentication.
            if (errorCode != null) runCatching { onError?.invoke(errorCode) }
            if (cancellation.isCanceled) completed(Outcome.CANCELLED, null)
            else completed(authenticationResult(outcome, authenticated != null), authenticated)
        }
        promptDevice(activity)?.let { device ->
            device.prompt(cancellation) { matched ->
                if (matched) finish(Outcome.SUCCESS, cipher) else finish(Outcome.CANCELLED, null)
            }
            return cancellation
        }
        val copy = AppLanguagePreferences.localized(activity)
        val prompt = BiometricPrompt.Builder(activity)
            .setTitle(copy.getString(R.string.native_biometric_title))
            .setSubtitle(copy.getString(reason))
            .setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
            .setNegativeButton(copy.getString(R.string.native_biometric_cancel), activity.mainExecutor) { _, _ -> finish(Outcome.CANCELLED, null) }
            .build()
        prompt.authenticate(BiometricPrompt.CryptoObject(cipher), cancellation, activity.mainExecutor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                    finish(Outcome.SUCCESS, result.cryptoObject?.cipher)
                }
                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                    finish(failure(errorCode), null, errorCode)
                }
            })
        return cancellation
    }
    private fun generateHardwareKey(name: String, allowUnverifiedTestSecurityLevel: Boolean = false): SecretKey {
        fun generate(strongBox: Boolean): SecretKey {
            val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
            val builder = KeyGenParameterSpec.Builder(name, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setKeySize(256)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setUserAuthenticationRequired(true)
                .setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG)
                .setInvalidatedByBiometricEnrollment(true)
            if (strongBox) builder.setIsStrongBoxBacked(true)
            generator.init(builder.build())
            return generator.generateKey()
        }
        val key = try { generate(true) } catch (_: android.security.keystore.StrongBoxUnavailableException) {
            deleteKeyStrict(name)
            generate(false)
        }
        // The caller deletes the new alias on any failure, including provider inspection.
        verifyBiometricKey(key, allowUnverifiedTestSecurityLevel)
        return key
    }

    private fun allowTestProvider(activity: Activity) = activity.packageName.endsWith(".e2e") &&
        activity.intent.getBooleanExtra("vaultBiometricLifecycleAllowUnverifiedKeystore", false)

    private fun verifyBiometricKey(key: SecretKey, testProvider: Boolean) {
        if (android.os.Build.VERSION.SDK_INT < 31) throw VaultFailure(VaultFailureCode.STORAGE)
        val factory = javax.crypto.SecretKeyFactory.getInstance(key.algorithm, "AndroidKeyStore")
        val info = factory.getKeySpec(key, KeyInfo::class.java) as KeyInfo
        val encoded = key.encoded
        encoded?.fill(0)
        val policy = BiometricKeyPolicy(
            info.securityLevel, key.algorithm, info.keySize, info.purposes, info.blockModes.toList(),
            info.encryptionPaddings.toList(), info.origin, encoded == null, info.isUserAuthenticationRequired,
            info.userAuthenticationType, info.userAuthenticationValidityDurationSeconds,
            info.isUserAuthenticationRequirementEnforcedBySecureHardware,
            info.isInvalidatedByBiometricEnrollment, info.isUserAuthenticationValidWhileOnBody,
            info.isTrustedUserPresenceRequired,
        )
        if (!policy.accepted(testProvider)) throw VaultFailure(VaultFailureCode.STORAGE)
    }
    private fun deleteKeyStrict(name: String) {
        val store = keyStore()
        store.deleteEntry(name)
        if (store.containsAlias(name)) throw VaultFailure(VaultFailureCode.STORAGE)
    }
    private fun finishEnrollmentFailure(
        keyName: String,
        aliasId: ByteArray,
        failure: Exception,
        completed: (Outcome, PendingEnrollment?) -> Unit,
    ) {
        val cleanup = runCatching { deleteKeyStrict(keyName) }
        aliasId.fill(0)
        if (cleanup.isFailure) AndroidVaultStorageGate.process.block()
        completed(if (cleanup.isFailure) Outcome.STORAGE else providerFailure(failure), null)
    }
    private fun invalidated(
        context: Context,
        walletId: ByteArray,
        retire: Boolean = true,
        completed: (Outcome) -> Unit,
    ): CancellationSignal? {
        completeInvalidation(context, walletId, retire, completed)
        return null
    }
    private fun completeInvalidation(
        context: Context,
        walletId: ByteArray,
        retire: Boolean,
        completed: (Outcome) -> Unit,
    ) {
        val outcome = try {
            if (retire) disable(context, walletId)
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
        blockCustody: () -> Unit,
        policy: WalletSigningPolicy = WalletSigningPolicy.CREDENTIAL,
        syncDirectory: (Path) -> Unit = ::syncVaultDirectory,
        current: () -> Boolean = { true },
    ) {
        require(aliasId.size == ALIAS_ID_BYTES)
        require(iv.size == IV_BYTES && ciphertext.size == CHALLENGE_BYTES + 16)
        val path = recordPath(context, walletId)
        val temporary = path.resolveSibling(path.fileName.toString() + ".new")
        val bytes = ByteBuffer.allocate(2 + ALIAS_ID_BYTES + IV_BYTES + ciphertext.size)
            .put(RECORD_VERSION).put(policy.wire).put(aliasId).put(iv).put(ciphertext).array()
        try { writeRecordDurably(path, temporary, bytes, blockCustody = blockCustody,
            syncDirectory = syncDirectory, current = current) }
        finally { bytes.fill(0) }
    }
    internal enum class RecordWriteStage { DIRECTORY_PERSISTED, FILE_SYNCED, REPLACED, DIRECTORY_SYNCED, READ_BACK }
    internal fun writeRecordDurably(
        path: Path,
        temporary: Path,
        bytes: ByteArray,
        syncDirectory: (Path) -> Unit = ::syncVaultDirectory,
        stage: (RecordWriteStage) -> Unit = {},
        blockCustody: () -> Unit = { AndroidVaultStorageGate.process.block() },
        current: () -> Boolean = { true },
    ) {
        val directory = path.parent
        var cleanupFailed = false
        var replaced = false
        try {
            if (!current()) throw VaultFailure(VaultFailureCode.CANCELLED)
            Files.createDirectories(directory)
            syncDirectory(checkNotNull(directory.parent))
            stage(RecordWriteStage.DIRECTORY_PERSISTED)
            FileChannel.open(temporary, CREATE, TRUNCATE_EXISTING, WRITE, NOFOLLOW_LINKS).use { channel ->
                val input = bytes.packetReader()
                while (input.hasRemaining()) channel.write(input)
                channel.force(true)
            }
            stage(RecordWriteStage.FILE_SYNCED)
            if (!current()) throw VaultFailure(VaultFailureCode.CANCELLED)
            Files.move(temporary, path, StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
            replaced = true
            stage(RecordWriteStage.REPLACED)
            syncDirectory(directory)
            stage(RecordWriteStage.DIRECTORY_SYNCED)
            val readback = Files.readAllBytes(path)
            try {
                if (!readback.contentEquals(bytes)) throw VaultFailure(VaultFailureCode.STORAGE)
            } finally { readback.fill(0) }
            stage(RecordWriteStage.READ_BACK)
        } catch (failure: Exception) {
            StorageFullNotice.observeWriteFailure(failure)
            if (!replaced && (failure as? VaultFailure)?.code == VaultFailureCode.CANCELLED) throw failure
            runCatching(blockCustody)
            throw VaultFailure(VaultFailureCode.STORAGE)
        } finally {
            try {
                if (Files.deleteIfExists(temporary)) syncDirectory(directory)
                if (recordExists(temporary)) cleanupFailed = true
            } catch (_: Exception) {
                cleanupFailed = true
            }
            if (cleanupFailed) {
                runCatching(blockCustody)
                throw VaultFailure(VaultFailureCode.STORAGE)
            }
        }
    }
    internal fun deleteRecordDurably(
        path: Path,
        blockCustody: () -> Unit = { AndroidVaultStorageGate.process.block() },
        delete: (Path) -> Boolean = Files::deleteIfExists,
        syncDirectory: (Path) -> Unit = ::syncVaultDirectory,
    ) {
        try {
            delete(path)
            syncDirectory(path.parent)
            if (recordExists(path)) throw VaultFailure(VaultFailureCode.STORAGE)
        } catch (_: Exception) {
            runCatching(blockCustody)
            throw VaultFailure(VaultFailureCode.STORAGE)
        }
    }
    private class Record(
        val policy: WalletSigningPolicy,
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
            if (bytes.size != 2 + ALIAS_ID_BYTES + IV_BYTES + CHALLENGE_BYTES + 16 ||
                bytes[0] != RECORD_VERSION)
                throw IllegalStateException("Malformed biometric binding")
            val policy = WalletSigningPolicy.fromWire(bytes[1])
                ?: throw IllegalStateException("Malformed signing policy")
            Record(
                policy,
                bytes.copyOfRange(2, 2 + ALIAS_ID_BYTES),
                bytes.copyOfRange(2 + ALIAS_ID_BYTES, 2 + ALIAS_ID_BYTES + IV_BYTES),
                bytes.copyOfRange(2 + ALIAS_ID_BYTES + IV_BYTES, bytes.size),
            )
        } finally { bytes.fill(0) }
    }
    private fun recordPath(context: Context, walletId: ByteArray) =
        context.noBackupFilesDir.toPath().resolve("vault-biometric-v1").resolve(hex(walletId))
    private fun recordExists(context: Context, walletId: ByteArray) = recordExists(recordPath(context, walletId))
    private fun recordExists(path: java.nio.file.Path): Boolean = try {
        Files.readAttributes(path, java.nio.file.attribute.BasicFileAttributes::class.java)
        true
    } catch (_: NoSuchFileException) {
        false
    }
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
