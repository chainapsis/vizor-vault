package com.keplr.vizor.vault

import org.json.JSONArray
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** The schedule that Rust's response metadata gives. */
@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [35])
class ResponseScheduleFixtureTest {
    private fun JSONArray.ints() = List(length()) { getInt(it) }

    @Test fun responseMetadataMatchesRust() {
        val cases = IndependentAdapterCaptures.load("response-metadata.json").getJSONArray("cases")
        val accepted = mutableSetOf<String>()
        for (i in 0 until cases.length()) {
            val row = cases.getJSONObject(i)
            val json = row.getJSONObject("metadata")
            // Rust publishes only accepted metadata; Dart refuses the others.
            if (!row.getBoolean("accepted")) continue
            val parsed = RoundResponseMetadata.parse(IndependentNativeReviews.fields(json), json.getString("operationId"))
            accepted.add(row.getString("family"))
            assertEquals(json.getInt("frameCount"), parsed.frameCount)
            assertEquals(json.getJSONArray("coarserFrameCounts").ints(), parsed.coarserFrameCounts)
            assertEquals(json.getInt("repairFrameCount"), parsed.repairFrameCount)
        }
        assertEquals(setOf("ordinary", "bonsai"), accepted)
    }

}
