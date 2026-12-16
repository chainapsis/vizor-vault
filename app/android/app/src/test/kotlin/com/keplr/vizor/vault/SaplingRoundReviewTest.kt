package com.keplr.vizor.vault

import java.io.File
import java.security.MessageDigest
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36])
class SaplingRoundReviewTest {
    @Test fun rejectsHistoricalSaplingReviewWithoutConversion() {
        val bytes = File("../../../fixtures/app/sapling-self-only-native-review.json").readBytes()
        assertEquals(9518, bytes.size)
        assertEquals("12672e25dc8596d27b8f31ca7b903485ba744462dc84975c8c8eb33528548aca",
            MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) })
        val source = IndependentNativeReviews.decode(bytes)
        assertEquals(2, source["schema_version"])
        assertFalse(validSigningRoundReview(source, source["review_binding"] as String) { "testnet" })
    }

    @Test fun actualRustSaplingReviewRetainsPendingInputSourceChecksWithoutRepeatingPoolProofs() {
        val payment = IndependentNativeReviews.payment("sapling-self.json", "testnet", 20_000, 422)
        payment.assertSapling()
        assertTrue(payment.acceptsTestnetMutation())
        for ((index, input) in payment.inputs.withIndex()) {
            if (input["pool"] != "sapling") continue
            fun accepts(replacement: Map<String, Any?>): Boolean =
                payment.acceptsTestnetMutation(inputs = payment.inputs.mapIndexed { i, original ->
                    if (i == index) replacement else original
                })

            assertFalse(accepts(input - "address_source"))
            for (invalid in listOf(null, 1, "unknown")) {
                assertFalse(accepts(input + ("address_source" to invalid)))
            }
            // Android checks the closed source and required authorization. Rust rejects
            // these sources on Sapling before publication (producer_row_07_payment_sapling_input_sources).
            for (source in listOf("one_time", "refund")) {
                val changed = input + ("address_source" to source)
                assertTrue(accepts(changed))
                assertFalse(accepts(changed - "authorization"))
                assertFalse(accepts(changed + ("authorization" to "preauthorized_dummy")))
            }
        }
    }

    @Test fun actualRustSaplingReviewChecksClosedTypesWithoutRepeatingPoolProofs() {
        val payment = IndependentNativeReviews.payment("sapling-self.json", "testnet", 20_000, 422)
        payment.assertSapling()
        assertEquals(listOf("ironwood", "ironwood", "sapling", "sapling"), payment.outputs.map { it["pool"] })
        assertEquals(listOf("owned_internal", "owned_internal", "owned_external_payment", "owned_internal"),
            payment.outputs.map { it["role"] })

        val inputs = payment.inputs
        val pools = payment.pools
        val saplingInput = inputs.indexOfFirst { it["pool"] == "sapling" }
        for (addressSource in listOf("one_time", "refund")) {
            val changed = inputs.mapIndexed { i, input ->
                if (i == saplingInput) input + ("address_source" to addressSource) else input
            }
            assertTrue(payment.acceptsTestnetMutation(inputs = changed))
        }
        val unknownInputs = inputs.map { input -> if (input["pool"] == "sapling") input + ("pool" to "sprout") else input }
        val withoutSapling = pools.filter { it["pool"] != "sapling" }
        assertFalse(payment.acceptsTestnetMutation(inputs = unknownInputs))
        assertFalse(payment.acceptsTestnetMutation(inputs = unknownInputs, pools = withoutSapling))

        // Rust owns the pool proof (producer_row_13_payment_sapling_positive_pool_set).
        // These post-producer changes leave all inputs intact.
        val invalid = listOf(
            withoutSapling,
            pools + listOf(pools[1]),
            pools.mapIndexed { index, pool -> if (index == 2) pool + ("pool" to "sapling") else pool },
            pools.mapIndexed { index, pool -> if (index == 1) pool + ("pool" to "sprout") else pool },
        )
        for (changed in invalid) assertTrue(payment.acceptsTestnetMutation(pools = changed))
    }
}
