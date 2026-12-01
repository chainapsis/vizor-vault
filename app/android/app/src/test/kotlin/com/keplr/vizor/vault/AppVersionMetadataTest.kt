package com.keplr.vizor.vault

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class AppVersionMetadataTest {
    @Test fun reportsTheActualPackageFields() {
        assertEquals(mapOf("version" to 1, "name" to "0.1.0", "build" to "2026101909",
            "supportedNetworkUpgrade" to "SDK upgrade"),
            appVersionMetadataPayload("0.1.0", 2026101909L, "SDK upgrade"))
    }
    @Test fun unavailableOrMalformedMetadataHasNoInventedVersion() {
        for ((name, build) in listOf(null to null, "" to 1L, "0.1.0\n" to 1L, "0.1.0" to -1L)) {
            val result = appVersionMetadataPayload(name, build, "SDK upgrade")
            assertEquals(setOf("version", "name", "build", "supportedNetworkUpgrade"), result.keys)
            assertNull(result["name"]); assertNull(result["build"])
            assertNull(result["supportedNetworkUpgrade"])
        }
    }
    @Test fun unsupportedMetadataIsUnavailableWithoutGuessingOrReadingCustody() {
        for (upgrade in listOf(null, "", "SDK\nupgrade", "\u00e9", "x".repeat(81))) {
            val result = appVersionMetadataPayload("0.1.0", 1L, upgrade)
            assertEquals(setOf("version", "name", "build", "supportedNetworkUpgrade"), result.keys)
            assertNull(result["supportedNetworkUpgrade"])
            assertNull(result["name"]); assertNull(result["build"])
        }
        assertEquals("x".repeat(80),
            appVersionMetadataPayload("0.1.0", 1L, "x".repeat(80))["supportedNetworkUpgrade"])
    }
}
