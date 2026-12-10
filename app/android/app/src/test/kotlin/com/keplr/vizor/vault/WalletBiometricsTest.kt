package com.keplr.vizor.vault

import android.app.Activity
import android.hardware.biometrics.BiometricPrompt
import android.security.keystore.UserNotAuthenticatedException
import java.nio.file.Files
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

    @Test fun setupCapabilityKeepsUnavailableCausesSeparateWithoutAuthorizing() {
        assertEquals(AndroidVaultBiometrics.Availability.AVAILABLE,
            AndroidVaultBiometrics.classifySetupAvailability(android.hardware.biometrics.BiometricManager.BIOMETRIC_SUCCESS))
        assertEquals(AndroidVaultBiometrics.Availability.NOT_ENROLLED,
            AndroidVaultBiometrics.classifySetupAvailability(android.hardware.biometrics.BiometricManager.BIOMETRIC_ERROR_NONE_ENROLLED))
        assertEquals(AndroidVaultBiometrics.Availability.NO_HARDWARE,
            AndroidVaultBiometrics.classifySetupAvailability(android.hardware.biometrics.BiometricManager.BIOMETRIC_ERROR_NO_HARDWARE))
        assertEquals(AndroidVaultBiometrics.Availability.UNAVAILABLE,
            AndroidVaultBiometrics.classifySetupAvailability(BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT))
        assertEquals(AndroidVaultBiometrics.Availability.UNAVAILABLE,
            AndroidVaultBiometrics.classifySetupAvailability(android.hardware.biometrics.BiometricManager.BIOMETRIC_ERROR_HW_UNAVAILABLE))
        for (code in listOf(BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT, BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT_PERMANENT)) {
            assertEquals(AndroidVaultBiometrics.Availability.LOCKED_OUT,
                AndroidVaultBiometrics.classifySetupPromptError(code))
        }
        assertEquals(AndroidVaultBiometrics.Availability.UNAVAILABLE,
            AndroidVaultBiometrics.classifySetupPromptError(BiometricPrompt.BIOMETRIC_ERROR_HW_UNAVAILABLE))
        assertEquals(AndroidVaultBiometrics.Availability.UNAVAILABLE,
            AndroidVaultBiometrics.classifySetupAvailability(Int.MAX_VALUE))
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
                prompt.invoke(AndroidVaultBiometrics, activity, cipher, "Public fixture", observer, completed)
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

                assertNull(AndroidVaultBiometrics.authenticate(activity, binding, "Synthetic test") { outcome = it })

                assertEquals(AndroidVaultBiometrics.Outcome.STORAGE, outcome)
                assertTrue(Files.readAllBytes(path).contentEquals(record))
            }
            Files.delete(path)
            Files.createDirectory(path)
            var outcome: AndroidVaultBiometrics.Outcome? = null
            assertNull(AndroidVaultBiometrics.authenticate(activity, binding, "Synthetic test") { outcome = it })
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
            assertNull(AndroidVaultBiometrics.authenticate(activity, binding, "Synthetic test") { outcome = it })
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
