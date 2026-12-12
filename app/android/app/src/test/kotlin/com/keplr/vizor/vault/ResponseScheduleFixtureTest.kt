package com.keplr.vizor.vault

import java.io.File
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Slot lookups over the schedules that Rust's response metadata gives. */
@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class ResponseScheduleFixtureTest {
    private val operation = "44".repeat(32)
    private fun facts(case: JSONObject) = mapOf<String, Any?>("ok" to true, "kind" to "signingRoundResponse",
        "protocolVersion" to 1, "operationId" to operation, "roundIndex" to 0, "roundDigest" to "11".repeat(32),
        "aggregateReviewHash" to "22".repeat(32), "acceptedPrefixDigest" to "33".repeat(32), "itemCount" to 1,
        "canonicalBytes" to case.getInt("canonicalBytes"), "frameCount" to case.getInt("frameCount"), "maxSide" to 117,
        "coarserFrameCounts" to case.getJSONArray("coarserFrameCounts").ints(),
        "repairFrameCount" to case.getInt("repairFrameCount"))
    private fun JSONArray.ints() = List(length()) { getInt(it) }

    @Test fun primaryFrameLimitMatchesRust() {
        val limits = JSONObject(File("../../../fixtures/mobile/response-limits.json").readText()).getJSONObject("platform")
        val maximum = limits.getInt("maximumFrames")
        assertTrue(signingRoundResponseFrameCountAllowed(maximum))
        assertFalse(signingRoundResponseFrameCountAllowed(maximum + 1))
    }

    @Test fun slotLookupsFollowTheScheduleRustSends() {
        val cases = JSONObject(File("../../../fixtures/mobile/response-schedules.json").readText()).getJSONArray("cases")
        assertTrue(cases.length() > 0)
        for (case in List(cases.length()) { cases.getJSONObject(it) }) {
            val parsed = RoundResponseMetadata.parse(facts(case), operation, 0)
            val starts = case.getJSONArray("starts")
            for (part in 0 until starts.length()) {
                val start = starts.getJSONArray(part)
                val end = if (part + 1 < starts.length()) starts.getJSONArray(part + 1).getInt(0) else case.getInt("slotCount")
                for (index in listOf(start.getInt(0), end - 1)) {
                    assertEquals("${case.getInt("canonicalBytes")} $index", start.getInt(1), parsed.countForSlot(index))
                    assertEquals(start.getBoolean(2), parsed.isPrimarySlot(index))
                }
            }
            assertNull(parsed.countForSlot(case.getInt("slotCount")))
            assertNull(parsed.countForSlot(-1))
        }
    }
}
