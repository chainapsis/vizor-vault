package com.chainapsis.seal

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class AppVersionMetadataTest {
    @Test fun reportsTheActualPackageFields() {
        assertEquals(mapOf("version" to 1, "name" to "0.1.0", "build" to "2026101909"),
            appVersionMetadataPayload("0.1.0", 2026101909L))
    }
    @Test fun unavailableOrMalformedMetadataHasNoInventedVersion() {
        for ((name, build) in listOf(null to null, "" to 1L, "0.1.0\n" to 1L, "0.1.0" to -1L)) {
            val result = appVersionMetadataPayload(name, build)
            assertEquals(setOf("version", "name", "build"), result.keys)
            assertNull(result["name"]); assertNull(result["build"])
        }
    }
}
