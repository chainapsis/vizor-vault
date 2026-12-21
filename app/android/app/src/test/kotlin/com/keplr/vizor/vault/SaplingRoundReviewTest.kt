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
        assertEquals(9522, bytes.size)
        assertEquals("f97c0166da32cc16b569185ceefdfd46403b53c518b9cc99f2411948da6fe3ab",
            MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) })
        val source = IndependentNativeReviews.decode(bytes)
        assertEquals(2, source["schema_version"])
        assertNull(signingRoundReviewFacts(source))
    }

    @Test fun actualRustSaplingReviewLeavesInputSourcesToRust() {
        val payment = IndependentNativeReviews.payment("sapling-self.json", "testnet", 20_000, 419)
        payment.assertSapling()
        assertTrue(payment.acceptsMutation())
        for ((index, input) in payment.inputs.withIndex()) {
            if (input["pool"] != "sapling") continue
            // Rust rejects these sources on Sapling before publication
            // (producer_row_07_payment_sapling_input_sources).
            for (source in listOf("one_time", "refund")) {
                val changed = input + ("address_source" to source)
                assertTrue(payment.acceptsMutation(inputs = payment.inputs.mapIndexed { i, original ->
                    if (i == index) changed else original
                }))
            }
        }
    }

    @Test fun actualRustSaplingReviewLeavesPoolProofsToRust() {
        val payment = IndependentNativeReviews.payment("sapling-self.json", "testnet", 20_000, 419)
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
            assertTrue(payment.acceptsMutation(inputs = changed))
        }
        val withoutSapling = pools.filter { it["pool"] != "sapling" }

        // Rust owns the pool proof (producer_row_13_payment_sapling_positive_pool_set).
        // These post-producer changes leave all inputs intact.
        val invalid = listOf(
            withoutSapling,
            pools + listOf(pools[1]),
            pools.mapIndexed { index, pool -> if (index == 2) pool + ("pool" to "sapling") else pool },
            pools.mapIndexed { index, pool -> if (index == 1) pool + ("pool" to "sprout") else pool },
        )
        for (changed in invalid) assertTrue(payment.acceptsMutation(pools = changed))
    }
}
