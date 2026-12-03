package com.keplr.vizor.vault

import android.view.accessibility.AccessibilityManager
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class VaultToastTimingTest {
    @Test fun requestsTextAndIconTimeoutAndPreservesTheRecommendation() {
        var calls = 0
        val reply = VaultToastTiming.reply(mapOf("version" to 1)) { duration, flags ->
            calls++
            assertEquals(4_000, duration)
            assertEquals(AccessibilityManager.FLAG_CONTENT_TEXT or AccessibilityManager.FLAG_CONTENT_ICONS, flags)
            assertEquals(3, flags)
            12_000
        }
        assertEquals(1, calls)
        assertEquals(mapOf("version" to 1, "milliseconds" to 12_000), reply)
    }

    @Test fun recommendationNeverShortensTheBaseDuration() {
        for ((recommended, expected) in listOf(
            Int.MIN_VALUE to 4_000, -1 to 4_000, 0 to 4_000,
            3_999 to 4_000, 4_000 to 4_000, Int.MAX_VALUE to Int.MAX_VALUE,
        )) {
            val reply = VaultToastTiming.reply(mapOf("version" to 1)) { _, _ -> recommended }
            assertEquals(mapOf("version" to 1, "milliseconds" to expected), reply)
        }
    }

    @Test fun rejectsNonExactRequestsWithoutConsultingAccessibilitySettings() {
        val invalid = listOf(
            null, 1, emptyMap<String, Any?>(),
            mapOf("version" to null), mapOf("version" to true),
            mapOf("version" to "1"), mapOf("version" to 1L), mapOf("version" to 1.0),
            mapOf("version" to 0), mapOf("version" to 2),
            mapOf("version" to 1, "milliseconds" to 4_000),
        )
        for (arguments in invalid) {
            assertNull(VaultToastTiming.reply(arguments) { _, _ ->
                throw AssertionError("Invalid requests must not consult accessibility settings")
            })
        }
    }
}
