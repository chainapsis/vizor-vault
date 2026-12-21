package com.keplr.vizor.vault

import android.app.Activity
import android.hardware.biometrics.BiometricPrompt
import android.os.SystemClock
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Emulator cases for S6c Android (run ONLY through /private/tmp/vault-ui-test.lock
 * with a real Rust library and unlocked wallet). No emulator/lock is touched when
 * these helpers are compiled into `:app:assembleE2eAndroidTest`.
 */
internal object S6cSettingsE2eCases {
    /** Verifies S9 removal prompt mapping on the Android runtime. */
    fun verifyRemovalPromptMapping(): Boolean {
        val timeout = AndroidVaultBiometrics.settingsRemovalOutcome(BiometricPrompt.BIOMETRIC_ERROR_TIMEOUT)
        val unable = AndroidVaultBiometrics.settingsRemovalOutcome(BiometricPrompt.BIOMETRIC_ERROR_UNABLE_TO_PROCESS)
        val hwUnavailable = AndroidVaultBiometrics.settingsRemovalOutcome(BiometricPrompt.BIOMETRIC_ERROR_HW_UNAVAILABLE)
        val lockout = AndroidVaultBiometrics.settingsRemovalOutcome(BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT)
        return timeout == SettingsBiometric.CANCELLED &&
            unable == SettingsBiometric.CANCELLED &&
            hwUnavailable == SettingsBiometric.UNAVAILABLE &&
            lockout == SettingsBiometric.LOCKOUT
    }

    /** Verifies real Rust `vault_appearance_begin` / `vault_appearance_finish` gating. */
    fun verifyAppearanceTicket(): Boolean {
        val now = SystemClock.elapsedRealtime()
        val begun = NativeBridge.appearanceBegin(now) ?: return false
        if (begun.size != 20) return false
        val b = ByteBuffer.wrap(begun).order(ByteOrder.BIG_ENDIAN)
        if (b.int != VaultStatusCode.OK) return false
        val ticket = b.long
        if (ticket == 0L) return false
        val finished = NativeBridge.appearanceFinish(ticket, AppearanceWork.OK, AppearanceTheme.DARK, now + 5)
            ?: return false
        if (finished.size != 16) return false
        val f = ByteBuffer.wrap(finished).order(ByteOrder.BIG_ENDIAN)
        val status = f.int
        val outcome = f.int
        val theme = f.int
        val apply = f.int
        // Stale second finish on the same ticket must return apply == 0.
        val stale = NativeBridge.appearanceFinish(ticket, AppearanceWork.OK, AppearanceTheme.LIGHT, now + 10)
            ?: return false
        val s = ByteBuffer.wrap(stale).order(ByteOrder.BIG_ENDIAN)
        val staleApply = s.getInt(12)
        return status == VaultStatusCode.OK &&
            outcome == AppearanceOutcome.COMPLETED &&
            theme == AppearanceTheme.DARK &&
            apply == 1 &&
            staleApply == 0
    }

    /** Verifies real Rust `vault_retirement_result` mapping for durable delete vs uncertain. */
    fun verifyRetirementResultMapping(): Boolean {
        val removed = mapRustRetirementOutcome(CredentialOutcome.COMPLETED_CHANGED, targetCurrent = true)
        val cancelled = mapRustRetirementOutcome(CredentialOutcome.CANCELLED, targetCurrent = true)
        val absent = mapRustRetirementOutcome(CredentialOutcome.CANCELLED, targetCurrent = false)
        val uncertain = mapRustRetirementOutcome(CredentialOutcome.CLEANUP_UNCERTAIN, targetCurrent = true)
        return removed == RetirementOutcome.REMOVED &&
            cancelled == RetirementOutcome.CANCELLED &&
            absent == RetirementOutcome.ABSENT &&
            uncertain == RetirementOutcome.CLEANUP_UNCERTAIN &&
            retirementOutcomeIsError(uncertain) &&
            !retirementOutcomeIsError(removed)
    }

    /** Placeholder checklist executed manually on an unlocked emulator:
     *  1. Enable biometrics (verifies POLICY_READ -> BIOMETRIC_PROMPT -> BIOMETRIC_BIND -> readback -> log source 5).
     *  2. Disable biometrics (S9 timeout/unable -> CANCELLED, lockout/hw -> fallback -> log source 5).
     *  3. Signing policy toggle (CREDENTIAL <-> THEN_BIOMETRICS -> log source 6).
     *  4. Rename and picture twice in a row (verifies no log row, readback matches).
     *  5. Rename then background (verifies CHANGED is durable success, no error, no repeat).
     */
    @Suppress("UNUSED_PARAMETER")
    fun verifyAllOnDevice(activity: Activity): Map<String, Boolean> = mapOf(
        "s9RemovalPromptMapping" to verifyRemovalPromptMapping(),
        "appearanceTicket" to verifyAppearanceTicket(),
        "retirementResultMapping" to verifyRetirementResultMapping(),
    )
}
