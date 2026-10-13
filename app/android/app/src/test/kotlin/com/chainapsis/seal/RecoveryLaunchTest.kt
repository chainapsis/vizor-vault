package com.chainapsis.seal

import org.junit.Assert.*
import org.junit.Test

class RecoveryLaunchTest {
    private val request = mapOf("version" to 1, "mode" to "restore", "profile" to "android-strongbox")

    @Test fun onlyExactVersionModeAndAndroidProfilesLaunch() {
        for (mode in listOf("create", "restore")) for (profile in AndroidVaultProfile.entries) {
            val parsed = RecoveryLaunch.parse(request + mapOf("mode" to mode, "profile" to profile.wireId))!!
            assertEquals(mode.uppercase(), parsed.mode.name)
            assertEquals(profile, parsed.profile)
        }
        for (invalid in listOf(null, byteArrayOf(), emptyMap<String, Any>(), request + ("version" to true),
            request + ("version" to 1.0), request + ("version" to 2), request - "mode", request + ("mode" to "reveal"),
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
