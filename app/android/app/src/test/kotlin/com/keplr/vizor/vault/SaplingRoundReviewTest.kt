package com.keplr.vizor.vault

import java.io.File
import java.security.MessageDigest
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36])
class SaplingRoundReviewTest {
    private fun decoded(value: Any?): Any? = when (value) {
        JSONObject.NULL -> null
        is JSONObject -> value.keys().asSequence().associateWith { decoded(value.get(it)) }
        is JSONArray -> (0 until value.length()).map { decoded(value.get(it)) }
        else -> value
    }

    @Test fun actualRustSaplingReviewRetainsPendingInputSourceChecksWithoutRepeatingPoolProofs() {
        val bytes = File("../../../fixtures/app/sapling-self-only-native-review.json").readBytes()
        assertEquals(9518, bytes.size)
        assertEquals("12672e25dc8596d27b8f31ca7b903485ba744462dc84975c8c8eb33528548aca",
            MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) })
        @Suppress("UNCHECKED_CAST")
        val source = decoded(JSONObject(bytes.toString(Charsets.UTF_8))) as Map<String, Any?>
        val binding = source["review_binding"] as String
        fun accepted(value: Map<String, Any?>) = validSigningRoundReview(value, binding) { "testnet" }
        assertTrue(accepted(source))
        @Suppress("UNCHECKED_CAST")
        val content = source["content"] as Map<String, Any?>
        @Suppress("UNCHECKED_CAST")
        val pools = content["pools"] as List<Map<String, Any?>>
        assertEquals(listOf("transparent", "sapling", "orchard", "ironwood"), pools.map { it["pool"] })
        assertEquals(20000, content["fee_zat"])
        @Suppress("UNCHECKED_CAST")
        val members = content["members"] as List<Map<String, Any?>>
        @Suppress("UNCHECKED_CAST")
        val member = members.first()["review"] as Map<String, Any?>
        @Suppress("UNCHECKED_CAST")
        val inputs = member["inputs"] as List<Map<String, Any?>>
        val saplingInput = inputs.indexOfFirst { it["pool"] == "sapling" }
        assertTrue(saplingInput >= 0)
        assertEquals("required", inputs[saplingInput]["authorization"])
        for (addressSource in listOf("one_time", "refund")) {
            val changedInputs = inputs.mapIndexed { i, input -> if (i == saplingInput) input + ("address_source" to addressSource) else input }
            val changedMembers = listOf(members.first() + ("review" to member + ("inputs" to changedInputs)))
            assertFalse(accepted(source + ("content" to content + ("members" to changedMembers))))
        }
        val unknownInputs = inputs.map { input -> if (input["pool"] == "sapling") input + ("pool" to "sprout") else input }
        val unknownMembers = listOf(members.first() + ("review" to member + ("inputs" to unknownInputs)))
        val unknownContent = content + ("members" to unknownMembers) + ("pools" to pools.filter { it["pool"] != "sapling" })
        assertFalse(accepted(source + ("content" to unknownContent)))
        val invalid = listOf(
            pools.filter { it["pool"] != "sapling" },
            pools + listOf(pools[1]),
            pools.mapIndexed { index, pool -> if (index == 2) pool + ("pool" to "sapling") else pool },
            pools.mapIndexed { index, pool -> if (index == 1) pool + ("pool" to "sprout") else pool },
        )
        // producer_row_13_payment_sapling_positive_pool_set proves rejection with inputs intact.
        // These post-producer variants show this consumer no longer recomputes that pool policy.
        for (changed in invalid) assertTrue(accepted(source + ("content" to content + ("pools" to changed))))
    }
}
