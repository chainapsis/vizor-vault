package com.keplr.vizor.vault

import java.io.File
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36])
class PqRoundReviewTest {
    private fun fields(obj: JSONObject): Map<String, Any?> =
        obj.keys().asSequence().associateWith { decoded(obj.get(it)) }

    private fun decoded(value: Any?): Any? = when (value) {
        JSONObject.NULL -> null
        is JSONObject -> fields(value)
        is JSONArray -> List(value.length()) { decoded(value.get(it)) }
        else -> value
    }

    @Test fun rustPqReviewsHaveOneClosedRoundOfTheirOwn() {
        val fixture = File("../../../fixtures/app/pq-transparent-reviews.json")
        val cases = JSONObject(fixture.readText()).getJSONObject("cases")
        for (name in listOf("payment", "move_in", "move_out", "shielding")) {
            val source = cases.getJSONObject(name)
            val review = fields(source)
            val content = fields(source.getJSONObject("content"))
            fun accepted(change: Pair<String, Any?>) =
                validSigningRoundReview(review + change, source.getString("review_binding")) { "testnet" }
            assertEquals(name, "pq_transparent", review["purpose"])
            assertTrue(name, accepted("content" to content))
            assertFalse(accepted("purpose" to "payment"))
            assertFalse(accepted("end_ordinal" to 2))
            assertFalse(accepted("content" to content - "action"))
            assertFalse(accepted("content" to content + ("members" to emptyList<Any>())))
            assertFalse(accepted("review_binding" to "00".repeat(32)))
        }
    }
}
