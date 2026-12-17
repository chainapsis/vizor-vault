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

    @Test fun rejectsHistoricalPqRoundsWithoutConvertingThem() {
        val fixture = File("../../../fixtures/app/pq-transparent-reviews.json")
        val cases = JSONObject(fixture.readText()).getJSONObject("cases")
        for (name in listOf("payment", "move_in", "move_out", "shielding")) {
            val source = cases.getJSONObject(name)
            assertEquals(2, source.getInt("schema_version"))
            assertFalse(name, validSigningRoundReview(fields(source), source.getString("review_binding")) { "testnet" })
        }
    }

    @Test fun rustPqReviewsHaveOneClosedIndependentRequestOfTheirOwn() {
        val families = IndependentAdapterCaptures.load("pq-review.json").getJSONArray("families")
        assertEquals(PQ_REVIEW_FAMILIES,
            (0 until families.length()).map { families.getJSONObject(it).getString("family") })
        for (index in 0 until families.length()) {
            val family = families.getJSONObject(index)
            val name = family.getString("family")
            val cases = family.getJSONArray("cases")
            val source = (0 until cases.length()).map(cases::getJSONObject)
                .single { it.getString("id") == "valid" }.getJSONObject("review")
            val review = fields(source)
            val content = fields(source.getJSONObject("content"))
            fun accepted(change: Pair<String, Any?>) =
                validSigningRoundReview(review + change, source.getString("review_binding")) { "testnet" }
            assertEquals(name, "pq_transparent", review["purpose"])
            assertTrue(name, accepted("content" to content))
            assertEquals(name, 14, content.size)
            if (name.startsWith("transparent_")) {
                // Transparent coins paying another wallet are a send that leaves with its fee.
                assertEquals(name, "send", content["action"])
                assertEquals(name, "transparent", content["input_kind"])
                val outputs = content["outputs"] as List<*>
                assertEquals(name, 1, outputs.map { it as Map<*, *> }.count {
                    it["kind"] == "pq_transparent" && it["role"] == "recipient" && it["headline"] == true &&
                        (it["address"] as String).startsWith("tutest1")
                })
                assertEquals(name, (content["headline_zat"] as Number).toLong() + (content["fee_zat"] as Number).toLong(),
                    (content["total_leaving_zat"] as Number).toLong())
            }
            for ((key, value) in content) {
                val missing = content - key
                val extra = "unexpected_$key" to value
                assertFalse("$name missing $key", accepted("content" to missing))
                assertFalse("$name extra $key", accepted("content" to (content + extra)))
                assertFalse("$name renamed $key", accepted("content" to (missing + extra)))
            }
            assertFalse(accepted("purpose" to "payment"))
            assertFalse(accepted("member_count" to 2))
            assertFalse(accepted("end_ordinal" to 2))
            assertFalse(accepted("end_ordinal" to null))
            assertFalse(accepted("content" to content - "action"))
            assertFalse(accepted("content" to content + ("members" to emptyList<Any>())))
            assertFalse(accepted("review_binding" to "00".repeat(32)))
        }
    }
}
