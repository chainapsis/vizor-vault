package com.keplr.vizor.vault

import org.junit.Assert.assertEquals
import org.junit.Assert.fail
import org.junit.Test

class VaultTemporaryAttributesTest {
    private val maximum = 119

    private fun rejects(body: () -> Unit) {
        try { body(); fail("Expected storage failure") }
        catch (failure: VaultFailure) { assertEquals(VaultFailureCode.STORAGE, failure.code) }
    }

    @Test fun temporaryAttributesRequireRegularPrivateSingleLinkOwnedBoundedFile() {
        val valid = VaultTemporaryAttributes(true, maximum.toLong(), 501, 1, 0x180)
        validateVaultTemporaryAttributesAtMost(valid, maximum, 501)
        validateVaultTemporaryAttributesAtMost(valid.copy(size = 0), maximum, 501)
        rejects {
            validateVaultTemporaryAttributesAtMost(valid.copy(size = maximum + 1L), maximum, 501)
        }
        for (unsafe in listOf(
            valid.copy(regular = false),
            valid.copy(size = -1),
            valid.copy(uid = 502),
            valid.copy(links = 2),
            valid.copy(mode = 0x184),
        )) rejects {
            validateVaultTemporaryAttributesAtMost(unsafe, maximum, 501)
        }
    }
}
