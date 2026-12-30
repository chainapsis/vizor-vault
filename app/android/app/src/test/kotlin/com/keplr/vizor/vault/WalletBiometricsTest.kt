package com.keplr.vizor.vault

import android.app.Activity
import android.hardware.biometrics.BiometricPrompt
import android.security.keystore.UserNotAuthenticatedException
import com.keplr.vizor.vault.AndroidVaultBiometrics.Outcome
import java.nio.file.Files
import java.security.KeyStore
import javax.crypto.SecretKey
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.Implementation
import org.robolectric.annotation.Implements

// Substitute only the hardware key. Keep the real credential and removal prompt callbacks.
@Implements(AndroidVaultBiometrics::class, isInAndroidSdk = false)
class BiometricKeyFixture {
    @Implementation fun keyStore(): KeyStore =
        object : KeyStore(FaultingMetadataKeyStoreSpi(), null, "AndroidKeyStore") {}.apply { load(null) }

    @Implementation fun verifyBiometricKey(key: SecretKey, testProvider: Boolean) = Unit
}

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class WalletBiometricsTest {
    private lateinit var controller: ActivityController<Activity>
    private lateinit var activity: Activity
    private val walletId = ByteArray(16) { 0x35 }

    @Before fun setUp() {
        controller = Robolectric.buildActivity(Activity::class.java).setup()
        activity = controller.get()
    }

    @After fun tearDown() {
        controller.pause().stop().destroy()
        walletId.fill(0)
    }

    @Test
    @Config(shadows = [BiometricKeyFixture::class])
    fun credentialPromptDistinguishesLockoutsFromRemovalFallback() {
        val path = activity.noBackupFilesDir.toPath().resolve("vault-biometric-v1")
            .resolve(walletId.joinToString("") { "%02x".format(it.toInt() and 0xff) })
        Files.createDirectories(path.parent)
        val record = byteArrayOf(3, WalletSigningPolicy.CREDENTIAL.wire) + ByteArray(16 + 12 + 48) { 1 }
        Files.write(path, record)
        val previousPresence = FaultingMetadataKeyStoreSpi.present
        val previousReads = FaultingMetadataKeyStoreSpi.reads
        FaultingMetadataKeyStoreSpi.present = true
        try {
            WalletCredentialBinding(WalletCredentialMethod.PIN, walletId.copyOf()).use { binding ->
                fun prompt(code: Int, removal: Boolean): Outcome {
                    val results = mutableListOf<Outcome>()
                    val signal = if (removal) {
                        AndroidVaultBiometrics.authenticateForRemoval(activity, binding) { results += it }
                    } else {
                        AndroidVaultBiometrics.authenticateCredential(activity, binding) { results += it }
                    }
                    checkNotNull(signal) { "Prompt did not start: $results" }
                    org.robolectric.shadows.ShadowBiometricPrompt.authenticateCurrentSessionWithError(code, "Public fixture")
                    org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
                    return results.single()
                }
                val expected = mapOf(
                    BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT to Outcome.LOCKED_OUT,
                    BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT_PERMANENT to Outcome.LOCKED_OUT,
                    BiometricPrompt.BIOMETRIC_ERROR_TIMEOUT to Outcome.CANCELLED,
                    BiometricPrompt.BIOMETRIC_ERROR_UNABLE_TO_PROCESS to Outcome.CANCELLED,
                    BiometricPrompt.BIOMETRIC_ERROR_CANCELED to Outcome.CANCELLED,
                    BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED to Outcome.CANCELLED,
                    BiometricPrompt.BIOMETRIC_ERROR_HW_UNAVAILABLE to Outcome.UNAVAILABLE,
                    BiometricPrompt.BIOMETRIC_ERROR_HW_NOT_PRESENT to Outcome.UNAVAILABLE,
                    BiometricPrompt.BIOMETRIC_ERROR_NO_BIOMETRICS to Outcome.UNAVAILABLE,
                    BiometricPrompt.BIOMETRIC_ERROR_VENDOR to Outcome.STORAGE,
                )
                assertEquals(expected, expected.keys.associateWith { prompt(it, removal = false) })
                for ((code, outcome) in expected) {
                    assertEquals(if (outcome == Outcome.LOCKED_OUT) Outcome.UNAVAILABLE else outcome,
                        prompt(code, removal = true))
                }
                assertTrue(Files.readAllBytes(path).contentEquals(record))
            }
        } finally {
            FaultingMetadataKeyStoreSpi.present = previousPresence
            FaultingMetadataKeyStoreSpi.reads = previousReads
            Files.deleteIfExists(path)
        }
    }

    @Test fun removalFallbackAcceptsOnlyUnavailableEnrollmentOrLockoutErrors() {
        for (code in listOf(BiometricPrompt.BIOMETRIC_ERROR_HW_UNAVAILABLE,
            BiometricPrompt.BIOMETRIC_ERROR_HW_NOT_PRESENT, BiometricPrompt.BIOMETRIC_ERROR_NO_BIOMETRICS,
            BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT, BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT_PERMANENT)) {
            assertEquals(AndroidVaultBiometrics.Outcome.UNAVAILABLE, AndroidVaultBiometrics.removalPromptFailure(code))
        }
        for (code in listOf(BiometricPrompt.BIOMETRIC_ERROR_CANCELED, BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED,
            BiometricPrompt.BIOMETRIC_ERROR_TIMEOUT, BiometricPrompt.BIOMETRIC_ERROR_UNABLE_TO_PROCESS)) {
            assertEquals(AndroidVaultBiometrics.Outcome.CANCELLED, AndroidVaultBiometrics.removalPromptFailure(code))
        }
        assertEquals(AndroidVaultBiometrics.Outcome.STORAGE, AndroidVaultBiometrics.removalPromptFailure(Int.MAX_VALUE))
    }

    @Test fun setupErrorObserverCannotChangeLockoutOutcomesAndRunsOnMainBeforeCompletion() {
        val prompt = AndroidVaultBiometrics::class.java.declaredMethods.single { it.name == "prompt" }
            .apply { isAccessible = true }
        for (code in listOf(BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT, BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT_PERMANENT)) {
            for (observing in listOf(false, true)) {
                val calls = mutableListOf<String>()
                var result: AndroidVaultBiometrics.Outcome? = null
                val observer: ((Int) -> Unit)? = if (!observing) null else { error ->
                    assertEquals(android.os.Looper.getMainLooper(), android.os.Looper.myLooper())
                    assertEquals(code, error)
                    calls += "observer"
                }
                val completed: (AndroidVaultBiometrics.Outcome, javax.crypto.Cipher?) -> Unit = { outcome, _ ->
                    calls += "completed"
                    result = outcome
                }
                val cipher = javax.crypto.Cipher.getInstance("AES/GCM/NoPadding").apply {
                    init(javax.crypto.Cipher.ENCRYPT_MODE, javax.crypto.spec.SecretKeySpec(ByteArray(32), "AES"))
                }
                prompt.invoke(AndroidVaultBiometrics, activity, cipher, R.string.native_biometric_turn_on, observer, completed)
                org.robolectric.shadows.ShadowBiometricPrompt.authenticateCurrentSessionWithError(code, "Public fixture")
                org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
                assertEquals(AndroidVaultBiometrics.Outcome.LOCKED_OUT, result)
                assertEquals(if (observing) listOf("observer", "completed") else listOf("completed"), calls)
            }
        }
    }

    @Test fun onlyDocumentedTransientBiometricFailuresRemainRetryable() {
        assertEquals(AndroidVaultBiometrics.Outcome.UNAVAILABLE,
            AndroidVaultBiometrics.providerFailure(UserNotAuthenticatedException()))
        for (code in listOf(BiometricPrompt.BIOMETRIC_ERROR_HW_UNAVAILABLE,
                BiometricPrompt.BIOMETRIC_ERROR_UNABLE_TO_PROCESS,
                BiometricPrompt.BIOMETRIC_ERROR_TIMEOUT)) {
            assertEquals(AndroidVaultBiometrics.Outcome.UNAVAILABLE, AndroidVaultBiometrics.promptFailure(code))
        }
        for (code in listOf(BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT,
                BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT_PERMANENT)) {
            assertEquals(AndroidVaultBiometrics.Outcome.LOCKED_OUT, AndroidVaultBiometrics.promptFailure(code))
        }
        assertEquals(AndroidVaultBiometrics.Outcome.CANCELLED,
            AndroidVaultBiometrics.promptFailure(BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED))
        for (code in listOf(BiometricPrompt.BIOMETRIC_ERROR_NO_SPACE,
                BiometricPrompt.BIOMETRIC_ERROR_SECURITY_UPDATE_REQUIRED,
                BiometricPrompt.BIOMETRIC_ERROR_VENDOR,
                BiometricPrompt.BIOMETRIC_ERROR_NO_BIOMETRICS,
                BiometricPrompt.BIOMETRIC_ERROR_HW_NOT_PRESENT, Int.MAX_VALUE)) {
            assertEquals(AndroidVaultBiometrics.Outcome.STORAGE, AndroidVaultBiometrics.promptFailure(code))
        }
    }

    @Test fun malformedPresentRecordsReportStorageWithoutRetiringTheBinding() {
        val path = activity.noBackupFilesDir.toPath().resolve("vault-biometric-v1")
            .resolve(walletId.joinToString("") { "%02x".format(it.toInt() and 0xff) })
        Files.createDirectories(path.parent)
        val binding = WalletCredentialBinding(WalletCredentialMethod.PIN, walletId.copyOf())
        try {
            for (record in listOf(ByteArray(0), byteArrayOf(2), ByteArray(77) { 1 })) {
                Files.write(path, record)
                assertTrue(AndroidVaultBiometrics.isConfigured(activity, walletId))
                var outcome: AndroidVaultBiometrics.Outcome? = null

                assertNull(AndroidVaultBiometrics.authenticate(activity, binding, R.string.native_biometric_second_step) { outcome = it })

                assertEquals(AndroidVaultBiometrics.Outcome.STORAGE, outcome)
                assertTrue(Files.readAllBytes(path).contentEquals(record))
            }
            Files.delete(path)
            Files.createDirectory(path)
            var outcome: AndroidVaultBiometrics.Outcome? = null
            assertNull(AndroidVaultBiometrics.authenticate(activity, binding, R.string.native_biometric_second_step) { outcome = it })
            assertEquals(AndroidVaultBiometrics.Outcome.STORAGE, outcome)
            assertTrue(Files.isDirectory(path))
        } finally {
            Files.deleteIfExists(path)
            binding.close()
        }
    }

    @Test fun absentRecordStillReportsNotConfigured() {
        val binding = WalletCredentialBinding(WalletCredentialMethod.PASSWORD, walletId.copyOf())
        try {
            var outcome: AndroidVaultBiometrics.Outcome? = null
            assertNull(AndroidVaultBiometrics.authenticate(activity, binding, R.string.native_biometric_second_step) { outcome = it })
            assertEquals(AndroidVaultBiometrics.Outcome.NOT_CONFIGURED, outcome)
        } finally { binding.close() }
    }

    @Test fun expiredAuthorizationCannotDeleteAnExistingBindingOrBeginEnrollment() {
        val path = activity.noBackupFilesDir.toPath().resolve("vault-biometric-v1")
            .resolve(walletId.joinToString("") { "%02x".format(it.toInt() and 0xff) })
        Files.createDirectories(path.parent)
        val record = byteArrayOf(2)
        Files.write(path, record)
        val binding = WalletCredentialBinding(WalletCredentialMethod.PASSWORD, walletId.copyOf())
        try {
            var outcome: AndroidVaultBiometrics.Outcome? = null
            assertNull(AndroidVaultBiometrics.enroll(activity, binding, current = { false }) { outcome = it })
            assertEquals(AndroidVaultBiometrics.Outcome.CANCELLED, outcome)
            assertTrue(Files.readAllBytes(path).contentEquals(record))
        } finally {
            Files.deleteIfExists(path)
            binding.close()
        }
    }
}
