package com.chainapsis.seal

import org.junit.Assert.*
import org.junit.Test

class AccountRevealTest {
    @Test fun revealAndCancellationRequireAnExactVersionedOpaqueId() {
        val id = "ab".repeat(32)
        val request = mapOf("version" to 1, "id" to id)
        assertEquals(id, AccountReveal.parse(request))
        for (invalid in listOf(null, request - "id", request + ("version" to true), request + ("version" to 1.0),
            request + ("id" to id.uppercase()), request + ("id" to id.drop(1)), request + ("seed" to byteArrayOf()))) {
            assertNull(AccountReveal.parse(invalid))
        }
    }
}
