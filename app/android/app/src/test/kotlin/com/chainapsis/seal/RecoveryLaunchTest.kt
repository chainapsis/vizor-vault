package com.chainapsis.seal

import org.junit.Assert.*
import org.junit.Test

class RecoveryLaunchTest {
    private val request = mapOf("version" to 1, "mode" to "restore", "profile" to "android-strongbox")

    @Test fun onlyExactVersionModeAndAndroidProfilesLaunch() {
        for (mode in listOf("create", "createDice", "restore")) for (profile in AndroidVaultProfile.entries) {
            val parsed = RecoveryLaunch.parse(request + mapOf("mode" to mode, "profile" to profile.wireId))!!
            val expected = if (mode == "createDice") "CREATE_DICE" else mode.uppercase()
            assertEquals(expected, parsed.mode.name)
            assertEquals(profile, parsed.profile)
            assertEquals(mode != "restore", RecoveryLaunch.isCreation(parsed.mode))
        }
        for (invalid in listOf(null, byteArrayOf(), emptyMap<String, Any>(), request + ("version" to true),
            request + ("version" to 1.0), request + ("version" to 2), request - "mode", request + ("mode" to "dice"),
            request + ("profile" to "ios-keychain-user-presence"), request + ("profile" to "software"),
            request + ("words" to byteArrayOf()))) assertNull(RecoveryLaunch.parse(invalid))
    }

    @Test fun onlyConfirmedCompletionAndCleanCancellationReturnStatus() {
        assertEquals(mapOf("version" to 1, "status" to "completed"), RecoveryLaunch.completed(Result.success(Unit)))
        for (code in VaultFailureCode.entries) {
            val value = RecoveryLaunch.completed(Result.failure(VaultFailure(code)))
            if (code == VaultFailureCode.CANCELLED) assertEquals(mapOf("version" to 1, "status" to "cancelled"), value)
            else assertNull(value)
        }
        assertNull(RecoveryLaunch.completed(Result.failure(IllegalStateException("private context"))))
    }
}
