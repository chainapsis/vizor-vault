package com.keplr.vizor.vault

import android.app.Activity
import java.nio.ByteBuffer
import java.nio.file.Files
import java.nio.channels.FileChannel
import java.nio.file.Path
import java.nio.file.StandardOpenOption.READ
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class WalletSigningPolicyTest {
    private lateinit var controller: ActivityController<Activity>
    private lateinit var activity: Activity
    private val walletId = ByteArray(16) { 0x45 }
    private val alias = ByteArray(16) { 0x23 }
    private val iv = ByteArray(12) { 0x34 }
    private val challenge = ByteArray(48) { 0x56 }
    private val path get() = activity.noBackupFilesDir.toPath().resolve("vault-biometric-v1")
        .resolve(walletId.joinToString("") { "%02x".format(it.toInt() and 255) })

    @Before fun setUp() {
        controller = Robolectric.buildActivity(Activity::class.java).setup()
        activity = controller.get()
        Files.createDirectories(path.parent)
        Files.deleteIfExists(path)
    }

    @After fun tearDown() {
        Files.deleteIfExists(path)
        controller.pause().stop().destroy()
    }

    private fun syncDirectory(path: Path) { FileChannel.open(path, READ).use { it.force(true) } }

    private fun record(policy: Byte = 1) = ByteBuffer.allocate(78)
        .put(3).put(policy).put(alias).put(iv).put(challenge).array()

    @Test fun invalidatedPolicyCodesUseOnlyTheReportedFixedBiometricNames() {
        val manager = org.robolectric.Shadows.shadowOf(activity.packageManager)
        manager.setSystemFeature(android.content.pm.PackageManager.FEATURE_FACE, false)
        manager.setSystemFeature(android.content.pm.PackageManager.FEATURE_FINGERPRINT, true)
        assertEquals(VaultFailureCode.BIOMETRIC_POLICY_CHANGED_FINGERPRINT,
            AndroidVaultBiometrics.policyChangedFailureCode(activity))
        assertEquals("vault_biometric_policy_changed_fingerprint",
            androidVaultChannelCode(AndroidVaultBiometrics.policyChangedFailureCode(activity)))
        manager.setSystemFeature(android.content.pm.PackageManager.FEATURE_FACE, true)
        assertEquals(VaultFailureCode.BIOMETRIC_POLICY_CHANGED_BIOMETRICS,
            AndroidVaultBiometrics.policyChangedFailureCode(activity))
        assertEquals("vault_biometric_policy_changed_biometrics",
            androidVaultChannelCode(AndroidVaultBiometrics.policyChangedFailureCode(activity)))
        assertNull(biometricOutcomeFailure(AndroidVaultBiometrics.Outcome.INVALIDATED))
    }

    @Test fun absentMarkerMeansBothExtraSecurityOffAndCredentialOnly() {
        assertEquals(WalletSigningPolicy.CREDENTIAL to false,
            AndroidVaultBiometrics.signingSettings(activity, walletId))
        AndroidVaultBiometrics.configureSigningPolicy(activity, walletId, WalletSigningPolicy.CREDENTIAL) { true }
        assertFalse(Files.exists(path))
        val failure = runCatching {
            AndroidVaultBiometrics.configureSigningPolicy(activity, walletId,
                WalletSigningPolicy.CREDENTIAL_THEN_BIOMETRICS, syncDirectory = ::syncDirectory) { true }
        }.exceptionOrNull() as VaultFailure
        assertEquals(VaultFailureCode.UNAVAILABLE, failure.code)
        assertFalse(Files.exists(path))
    }

    @Test fun policyMutationPreservesTheExactBiometricBindingAndReadsBackTheChoice() {
        val original = record()
        Files.write(path, original)
        AndroidVaultBiometrics.configureSigningPolicy(activity, walletId,
            WalletSigningPolicy.CREDENTIAL_THEN_BIOMETRICS, syncDirectory = ::syncDirectory) { true }
        val changed = Files.readAllBytes(path)
        assertEquals(2.toByte(), changed[1])
        assertArrayEquals(original.copyOfRange(2, original.size), changed.copyOfRange(2, changed.size))
        assertEquals(WalletSigningPolicy.CREDENTIAL_THEN_BIOMETRICS to true,
            AndroidVaultBiometrics.signingSettings(activity, walletId))
        AndroidVaultBiometrics.deleteRecordDurably(path, syncDirectory = ::syncDirectory)
        assertEquals(WalletSigningPolicy.CREDENTIAL to false,
            AndroidVaultBiometrics.signingSettings(activity, walletId))
    }

    @Test fun malformedOrOldRecordsNeverSelectTheDefault() {
        for (bytes in listOf(ByteArray(0), ByteArray(77), record(0), record(3), record().also { it[0] = 2 })) {
            Files.write(path, bytes)
            val failure = runCatching { AndroidVaultBiometrics.signingSettings(activity, walletId) }
                .exceptionOrNull() as VaultFailure
            assertEquals(VaultFailureCode.STORAGE, failure.code)
            assertArrayEquals(bytes, Files.readAllBytes(path))
        }
    }

    @Test fun revokedMutationKeepsTheOriginalChoiceAndEnrollment() {
        val original = record()
        Files.write(path, original)
        val failure = runCatching {
            AndroidVaultBiometrics.configureSigningPolicy(activity, walletId,
                WalletSigningPolicy.CREDENTIAL_THEN_BIOMETRICS) { false }
        }.exceptionOrNull() as VaultFailure
        assertEquals(VaultFailureCode.CANCELLED, failure.code)
        assertArrayEquals(original, Files.readAllBytes(path))
    }

    @Test fun newEnrollmentDefaultsToCredentialWithoutChangingChallengeMaterial() {
        val binding = WalletCredentialBinding(WalletCredentialMethod.PASSWORD, walletId.copyOf())
        val pending = AndroidVaultBiometrics.PendingEnrollment(activity, binding.method,
            alias.copyOf(), iv.copyOf(), challenge.copyOf(), cleanupMaterial = { _, _ -> }, syncDirectory = ::syncDirectory)
        try {
            pending.bind(binding)
            pending.commit()
            assertEquals(WalletSigningPolicy.CREDENTIAL to true,
                AndroidVaultBiometrics.signingSettings(activity, walletId))
            assertArrayEquals(record(), Files.readAllBytes(path))
        } finally { pending.close(); binding.close() }
    }

    @Test fun configureWireAcceptsOnlyTheTwoExactCurrentChoices() {
        for (policy in WalletSigningPolicy.entries)
            assertEquals(policy, WalletSigningPolicy.fromRequest(mapOf("version" to 1, "policy" to policy.channelValue)))
        for (input in listOf(null, emptyMap<String, Any>(), mapOf("version" to 1L, "policy" to "credential"),
            mapOf("version" to 2, "policy" to "credential"), mapOf("version" to 1, "policy" to "biometrics"),
            mapOf("version" to 1, "policy" to "credential", "factor" to false)))
            assertNull(WalletSigningPolicy.fromRequest(input))
    }
}
