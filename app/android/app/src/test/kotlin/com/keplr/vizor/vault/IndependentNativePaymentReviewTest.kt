package com.keplr.vizor.vault

import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36])
class IndependentNativePaymentReviewTest {
    @Test fun mixedRequiredIronwoodSourcesTestnet() {
        val payment = IndependentNativeReviews.payment("mixed.json", "testnet", 15_000, 353)
        val inputs = payment.inputs
        assertEquals(listOf("refund", "one_time", "standard"), inputs.map { it["address_source"] })
        assertTrue(inputs.all { it["pool"] == "ironwood" && it["authorization"] == "required" })
        for (source in listOf("refund", "one_time")) {
            val changed = inputs.map { input ->
                if (input["address_source"] == source) input + ("authorization" to "preauthorized_dummy") else input
            }
            assertFalse(source, payment.acceptsTestnetMutation(inputs = changed))
        }
    }

    @Test fun orchardToOwnedExternalIronwoodMainnet() {
        val payment = IndependentNativeReviews.payment("owned-external.json", "mainnet", 20_000, 284)
        val required = payment.inputs.filter { it["authorization"] == "required" }
        assertEquals(listOf("orchard", "orchard"), required.map { it["pool"] })
        assertEquals(listOf("orchard", "ironwood"), payment.outputs.map { it["pool"] })
        assertEquals(listOf("owned_internal", "owned_external_payment"), payment.outputs.map { it["role"] })
    }

    @Test fun ephemeralTransparentToTexMainnet() {
        val payment = IndependentNativeReviews.payment("owned-transparent.json", "mainnet", 10_000, 215)
        assertTrue(payment.inputs.isEmpty())
        assertEquals("ephemeral", payment.transparentInputs.single()["scope"])
        val output = payment.outputs.single()
        assertEquals("transparent", output["pool"])
        assertEquals("tex", output["address_kind"])
        assertEquals("external_payment", output["role"])
    }

    @Test fun plainTransparentWithIronwoodChangeMainnet() {
        val payment = IndependentNativeReviews.payment("plain-t-mainnet.json", "mainnet", 15_000, 215)
        assertEquals("external", payment.transparentInputs.single()["scope"])
        assertEquals(listOf("ironwood", "transparent"), payment.outputs.map { it["pool"] })
        assertEquals(listOf("owned_internal", "external_payment"), payment.outputs.map { it["role"] })
        assertEquals("transparent", payment.outputs.last()["address_kind"])
    }

    @Test fun saplingConsolidationTestnet() {
        val payment = IndependentNativeReviews.payment("sapling-consolidation.json", "testnet", 10_000, 422)
        payment.assertSapling()
        assertEquals(listOf("sapling", "sapling"), payment.outputs.map { it["pool"] })
        assertEquals(listOf("owned_external_payment", "owned_internal"), payment.outputs.map { it["role"] })
    }

    @Test fun saplingToExternalIronwoodTestnet() {
        val payment = IndependentNativeReviews.payment("payments/external-ironwood.json", "testnet", 20_000, 422)
        payment.assertSapling()
        val ironwood = payment.outputs.filter { it["pool"] == "ironwood" }
        assertEquals(listOf("owned_internal", "external_payment"), ironwood.map { it["role"] })
    }

    @Test fun saplingToOwnedTransparentTestnet() {
        val payment = IndependentNativeReviews.payment("payments/owned-transparent.json", "testnet", 15_000, 422)
        payment.assertSapling()
        assertEquals("owned_external_payment", payment.outputs.single { it["pool"] == "transparent" }["role"])
    }

    @Test fun saplingToTransparentTestnet() {
        val payment = IndependentNativeReviews.payment("payments/transparent.json", "testnet", 15_000, 422)
        payment.assertSapling()
        val output = payment.outputs.single { it["pool"] == "transparent" }
        assertEquals("external_payment", output["role"])
        assertEquals(50, (output["receiver_hex"] as String).length)
    }

    @Test fun saplingToTransparentScriptHashTestnet() {
        val payment = IndependentNativeReviews.payment("payments/transparent-script-hash.json", "testnet", 15_000, 422)
        payment.assertSapling()
        val output = payment.outputs.single { it["pool"] == "transparent" }
        assertEquals("external_payment", output["role"])
        assertEquals(46, (output["receiver_hex"] as String).length)
    }
}
