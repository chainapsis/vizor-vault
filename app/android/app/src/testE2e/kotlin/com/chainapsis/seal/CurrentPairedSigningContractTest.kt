package com.chainapsis.seal

import org.junit.Assert.assertThrows
import org.junit.Test

class CurrentPairedSigningContractTest {
    private val hash = "11".repeat(32)

    private fun input(
        index: Int,
        value: Long,
        authorization: String = "required",
        pool: String = "ironwood",
    ) = CurrentPairedReviewInput(pool, index, value, authorization)

    private fun output(
        role: String,
        pool: String,
        amount: Long,
        addressKind: String = if (pool == "sapling") "sapling" else "unified",
        memoKind: String = "empty",
    ) = CurrentPairedReviewOutput(
        pool = pool,
        role = role,
        addressKind = addressKind,
        receiverKind = if (pool == "sapling") "sapling" else "orchard",
        amountZat = amount,
        memoKind = memoKind,
    )

    private fun review() = CurrentPairedReviewShape(
        schemaVersion = 2,
        network = "mainnet",
        transactionVersion = 6,
        scopeKeys = setOf("kind"),
        scopeKind = "single",
        bindings = List(6) { hash },
        inputs = listOf(
            input(7, 100_000),
            input(3, 0),
            input(12, 100_000),
            input(1, 0, "preauthorized_dummy"),
        ),
        outputs = listOf(
            output("owned_internal", "ironwood", 40_000),
            output("external_payment", "sapling", 150_000),
        ),
        requiredSignatures = listOf(
            "ironwood" to 12,
            "ironwood" to 3,
            "ironwood" to 7,
        ),
        requiredSignatureCount = 3,
        feeZat = 10_000,
        conventionalFeeZat = 10_000,
        feeOverpayZat = 0,
        externalPaymentZat = 150_000,
        externalDebitZat = 160_000,
    )

    @Test
    fun `current public Sapling review retains every dynamic required location`() {
        CurrentPairedSigningContract.validateReviewShape(review())
    }

    @Test
    fun `current public Sapling review rejects omitted extra and duplicate required locations`() {
        val base = review()
        val values = listOf(
            base.copy(requiredSignatures = base.requiredSignatures.drop(1)),
            base.copy(
                requiredSignatures = base.requiredSignatures + ("ironwood" to 99),
                requiredSignatureCount = 4,
            ),
            base.copy(
                requiredSignatures = base.requiredSignatures + ("ironwood" to 7),
                requiredSignatureCount = 4,
            ),
        )
        values.forEach { value ->
            assertThrows(IllegalArgumentException::class.java) {
                CurrentPairedSigningContract.validateReviewShape(value)
            }
        }
    }

    @Test
    fun `current public Sapling review rejects output funding and fee drift`() {
        val base = review()
        val values = listOf(
            base.copy(transactionVersion = 5),
            base.copy(outputs = base.outputs.drop(1)),
            base.copy(outputs = base.outputs + output("owned_internal", "ironwood", 1)),
            base.copy(outputs = base.outputs.mapIndexed { index, value ->
                if (index == 0) value.copy(amountZat = 0) else value
            }),
            base.copy(outputs = base.outputs.mapIndexed { index, value ->
                if (index == 0) value.copy(pool = "orchard") else value
            }),
            base.copy(outputs = base.outputs.mapIndexed { index, value ->
                if (index == 0) value.copy(pool = "transparent") else value
            }),
            base.copy(outputs = base.outputs.mapIndexed { index, value ->
                if (index == 1) value.copy(addressKind = "unified") else value
            }),
            base.copy(outputs = base.outputs.mapIndexed { index, value ->
                if (index == 1) value.copy(pool = "ironwood") else value
            }),
            base.copy(outputs = base.outputs.mapIndexed { index, value ->
                if (index == 1) value.copy(role = "owned_internal") else value
            }),
            base.copy(outputs = base.outputs.mapIndexed { index, value ->
                if (index == 1) value.copy(memoKind = "text") else value
            }),
            base.copy(inputs = base.inputs.mapIndexed { index, value ->
                if (index == 3) value.copy(valueZat = 1) else value
            }),
            base.copy(externalDebitZat = 159_999),
            base.copy(conventionalFeeZat = 9_999),
            base.copy(feeOverpayZat = 1),
        )
        values.forEach { value ->
            assertThrows(IllegalArgumentException::class.java) {
                CurrentPairedSigningContract.validateReviewShape(value)
            }
        }
    }

    @Test
    fun `current paired source is closed to mainnet public Sapling profile`() {
        val fields = setOf(
            "schema", "syntheticOnly", "namespace", "runId", "network", "profile",
            "pocCommit", "pocTree", "companionCommit", "companionTree",
        )
        val source = CurrentPairedSourceShape(
            keys = fields,
            schema = "seal.current-paired-android-request.v1",
            syntheticOnly = true,
            namespace = "01".repeat(16),
            runId = hash,
            network = "mainnet",
            profile = CurrentPairedSigningContract.PROFILE,
            sourceIdentities = listOf(
                "a".repeat(40), "b".repeat(40), "c".repeat(40), "d".repeat(40),
            ),
        )
        CurrentPairedSigningContract.validateSourceShape(
            source,
            "seal.current-paired-android-request.v1",
        )
        for (invalid in listOf(
            source.copy(network = "testnet"),
            source.copy(profile = "ordinary"),
        )) {
            assertThrows(IllegalArgumentException::class.java) {
                CurrentPairedSigningContract.validateSourceShape(
                    invalid,
                    "seal.current-paired-android-request.v1",
                )
            }
        }
    }
}
