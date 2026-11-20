package com.keplr.vizor.vault

import org.junit.Assert.assertThrows
import org.junit.Test
import org.json.JSONObject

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
        addressKind: String = "unified",
        memoKind: String = "empty",
    ) = CurrentPairedReviewOutput(
        pool = pool,
        role = role,
        addressKind = addressKind,
        receiverKind = "orchard",
        amountZat = amount,
        memoKind = memoKind,
    )

    private fun shape(
        inputs: List<CurrentPairedReviewInput>,
        outputs: List<CurrentPairedReviewOutput>,
        fee: Long,
        externalPayment: Long,
        externalDebit: Long,
        requiredSignatures: List<Pair<String, Int>> = inputs.filter {
            it.authorization == "required"
        }.map { it.pool to it.actionIndex },
    ) = CurrentPairedReviewShape(
        schemaVersion = 2,
        network = "mainnet",
        transactionVersion = 6,
        scopeKeys = setOf("kind"),
        scopeKind = "single",
        bindings = List(6) { hash },
        inputs = inputs,
        outputs = outputs,
        requiredSignatures = requiredSignatures,
        requiredSignatureCount = requiredSignatures.size,
        feeZat = fee,
        conventionalFeeZat = fee,
        feeOverpayZat = 0,
        externalPaymentZat = externalPayment,
        externalDebitZat = externalDebit,
    )

    private fun dynamicOrdinaryReview() = shape(
        inputs = listOf(
            input(7, 100_000),
            input(3, 0),
            input(12, 100_000),
            input(1, 0, "preauthorized_dummy"),
        ),
        outputs = listOf(
            output("owned_internal", "ironwood", 40_000),
            output("external_payment", "ironwood", 150_000),
        ),
        requiredSignatures = listOf(
            "ironwood" to 12,
            "ironwood" to 3,
            "ironwood" to 7,
        ),
        fee = 10_000,
        externalPayment = 150_000,
        externalDebit = 160_000,
    )

    private fun ordinaryReview() = shape(
        inputs = listOf(input(0, 100_000), input(1, 100_000)),
        outputs = listOf(
            output("external_payment", "ironwood", 150_000),
            output("owned_internal", "ironwood", 40_000),
        ),
        fee = 10_000,
        externalPayment = 150_000,
        externalDebit = 160_000,
    )

    private fun selfReview() = shape(
        inputs = listOf(
            input(0, 100_000, pool = "orchard"),
            input(1, 0, pool = "orchard"),
            input(0, 0, "preauthorized_dummy"),
            input(1, 0, "preauthorized_dummy"),
        ),
        outputs = listOf(
            output("owned_external_payment", "ironwood", 10_000),
            output("owned_internal", "orchard", 70_000),
        ),
        fee = 20_000,
        externalPayment = 10_000,
        externalDebit = 20_000,
    )

    private fun maximumReview() = shape(
        inputs = listOf(
            input(0, 100_000),
            input(1, 100_000),
        ),
        outputs = listOf(output("external_payment", "ironwood", 190_000)),
        fee = 10_000,
        externalPayment = 190_000,
        externalDebit = 200_000,
    )

    private fun immediateReview(noteCount: Int): CurrentPairedReviewShape {
        val fee = 20_000L
        return shape(
            inputs = List(noteCount) { input(it, 100_000, pool = "orchard") } +
                input(0, 0, "preauthorized_dummy"),
            outputs = listOf(output("owned_internal", "ironwood", noteCount * 100_000L - fee)),
            fee = fee,
            externalPayment = 0,
            externalDebit = fee,
        )
    }

    private fun fourChangeReview() = shape(
        inputs = listOf(
            input(0, 0, "preauthorized_dummy"),
            input(1, 0, "preauthorized_dummy"),
            input(2, 100_000_000),
            input(3, 0, "preauthorized_dummy"),
            input(4, 0, "preauthorized_dummy"),
        ),
        outputs = listOf(output("external_payment", "ironwood", 10_000)) +
            List(4) { output("owned_internal", "ironwood", 24_991_250) },
        fee = 25_000,
        externalPayment = 10_000,
        externalDebit = 35_000,
    )

    @Test
    fun ordinaryRetainsEveryDynamicRequiredLocation() {
        CurrentPairedSigningContract.validateReviewShape(dynamicOrdinaryReview())
    }

    @Test
    fun ordinaryRejectsOmittedExtraAndDuplicateRequiredLocations() {
        val base = dynamicOrdinaryReview()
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
    fun ordinaryRejectsOutputFundingMemoAndFeeDrift() {
        val base = dynamicOrdinaryReview()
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
                if (index == 1) value.copy(addressKind = "transparent") else value
            }),
            base.copy(outputs = base.outputs.mapIndexed { index, value ->
                if (index == 1) value.copy(receiverKind = "transparent") else value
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
    fun saplingInputsAndOutputsAreRejectedBeforeAnyClosedProfile() {
        val base = dynamicOrdinaryReview()
        val values = listOf(
            base.copy(inputs = base.inputs.mapIndexed { index, value ->
                if (index == 0) value.copy(pool = "sapling") else value
            }),
            base.copy(outputs = base.outputs.mapIndexed { index, value ->
                if (index == 1) value.copy(pool = "sapling") else value
            }),
            base.copy(outputs = base.outputs.mapIndexed { index, value ->
                if (index == 1) value.copy(addressKind = "sapling") else value
            }),
            base.copy(outputs = base.outputs.mapIndexed { index, value ->
                if (index == 1) value.copy(receiverKind = "sapling") else value
            }),
        )
        values.forEach { value ->
            assertThrows(IllegalArgumentException::class.java) {
                CurrentPairedSigningContract.validateReviewShape(value)
            }
        }
    }

    @Test
    fun closedCoreProfilesAcceptExactSemanticShapes() {
        CurrentPairedSigningContract.validateReviewShape(ordinaryReview(), "ordinary")
        CurrentPairedSigningContract.validateReviewShape(selfReview(), "self")
        CurrentPairedSigningContract.validateReviewShape(maximumReview(), "maximum")
        CurrentPairedSigningContract.validateReviewShape(fourChangeReview(), "ordinary-four-change")
        CurrentPairedSigningContract.validateReviewShape(immediateReview(3), "immediate", 3)
        CurrentPairedSigningContract.validateReviewShape(immediateReview(17), "immediate", 17)
    }

    @Test
    fun maximumAcceptsZeroChangeAndRejectsSubstitution() {
        CurrentPairedSigningContract.validateReviewShape(maximumReview(), "maximum")
        assertThrows(IllegalArgumentException::class.java) {
            CurrentPairedSigningContract.validateReviewShape(
                maximumReview().copy(
                    outputs = maximumReview().outputs + output("owned_internal", "ironwood", 1),
                ),
                "maximum",
            )
        }
    }

    @Test
    fun crossProfileReviewSubstitutionFailsBeforeSigning() {
        val values = listOf(
            ordinaryReview() to "maximum",
            selfReview() to "ordinary",
            ordinaryReview() to "self",
            maximumReview() to "ordinary",
            fourChangeReview() to "ordinary",
            immediateReview(3) to "ordinary",
        )
        values.forEach { (review, profile) ->
            assertThrows(IllegalArgumentException::class.java) {
                CurrentPairedSigningContract.validateReviewShape(review, profile)
            }
        }
    }

    @Test
    fun ordinaryAllowsDynamicZeroInputsButRequiresEveryOwnedSignature() {
        val base = ordinaryReview()
        val ownedZeroLocation = "ironwood" to 2
        val withOwnedZero = base.copy(
            inputs = base.inputs + input(2, 0),
            requiredSignatures = base.requiredSignatures + ownedZeroLocation,
            requiredSignatureCount = base.requiredSignatureCount + 1,
        )
        CurrentPairedSigningContract.validateReviewShape(withOwnedZero, "ordinary")
        CurrentPairedSigningContract.validateReviewShape(
            base.copy(inputs = base.inputs + input(2, 0, "preauthorized_dummy")),
            "ordinary",
        )
        assertThrows(IllegalArgumentException::class.java) {
            CurrentPairedSigningContract.validateReviewShape(
                withOwnedZero.copy(
                    requiredSignatures = base.requiredSignatures,
                    requiredSignatureCount = base.requiredSignatureCount,
                ),
                "ordinary",
            )
        }
    }

    @Test
    fun immediateNoteCountAndOwnedZeroSignatureSetAreImmutable() {
        assertThrows(IllegalArgumentException::class.java) {
            CurrentPairedSigningContract.validateReviewShape(immediateReview(3), "immediate", 17)
        }
        assertThrows(IllegalArgumentException::class.java) {
            CurrentPairedSigningContract.validateReviewShape(immediateReview(3), "immediate", null)
        }
        assertThrows(IllegalArgumentException::class.java) {
            CurrentPairedSigningContract.validateReviewShape(
                ordinaryReview().copy(
                    requiredSignatures = listOf("ironwood" to 0),
                    requiredSignatureCount = 1,
                ),
                "ordinary",
            )
        }
    }

    @Test
    fun fourChangeRejectsCountValueAndRoleSubstitution() {
        val base = fourChangeReview()
        val values = listOf(
            base.copy(outputs = base.outputs.dropLast(1)),
            base.copy(outputs = base.outputs.mapIndexed { index, value ->
                if (index == 1) value.copy(amountZat = value.amountZat - 1) else value
            }),
            base.copy(outputs = base.outputs.mapIndexed { index, value ->
                if (index == 4) value.copy(role = "external_payment") else value
            }),
        )
        values.forEach { value ->
            assertThrows(IllegalArgumentException::class.java) {
                CurrentPairedSigningContract.validateReviewShape(value, "ordinary-four-change")
            }
        }
    }

    @Test
    fun sourceStaysBoundToSelectedClosedProfile() {
        val fields = setOf(
            "schema", "syntheticOnly", "namespace", "runId", "network", "profile",
            "pocCommit", "pocTree", "companionCommit", "companionTree",
        )
        fun source(profile: String) = CurrentPairedSourceShape(
            keys = fields,
            schema = "vault.current-paired-android-request.v1",
            syntheticOnly = true,
            namespace = "01".repeat(16),
            runId = hash,
            network = "mainnet",
            profile = profile,
            sourceIdentities = listOf(
                "a".repeat(40), "b".repeat(40), "c".repeat(40), "d".repeat(40),
            ),
        )
        CurrentPairedSigningContract.PROFILES.forEach { profile ->
            CurrentPairedSigningContract.validateSourceShape(
                source(profile),
                "vault.current-paired-android-request.v1",
                expectedProfile = profile,
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            CurrentPairedSigningContract.validateSourceShape(
                source("ordinary"),
                "vault.current-paired-android-request.v1",
                expectedProfile = "maximum",
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            CurrentPairedSigningContract.validateSourceShape(
                source("ordinary").copy(network = "testnet"),
                "vault.current-paired-android-request.v1",
                expectedProfile = "ordinary",
            )
        }
    }

    @Test
    fun immediateControlSelectionRequiresExactNoteCount() {
        CurrentPairedSigningContract.validateProfileSelection("immediate", 3)
        CurrentPairedSigningContract.validateProfileSelection("immediate", 17)
        CurrentPairedSigningContract.PROFILES.filter { it != "immediate" }.forEach {
            CurrentPairedSigningContract.validateProfileSelection(it, null)
        }
        listOf<Int?>(null, 2, 4, 16, 18).forEach {
            assertThrows(IllegalArgumentException::class.java) {
                CurrentPairedSigningContract.validateProfileSelection("immediate", it)
            }
        }
        assertThrows(IllegalArgumentException::class.java) {
            CurrentPairedSigningContract.validateProfileSelection("ordinary", 3)
        }

        CurrentPairedSigningContract.validateImmediateNoteCountRaw(true, 3, 3)
        CurrentPairedSigningContract.validateImmediateNoteCountRaw(true, JSONObject.NULL, null)
        listOf(
            false to null,
            true to JSONObject.NULL,
            true to "3",
            true to 3.0,
            true to true,
            true to 17,
        ).forEach { (hasField, raw) ->
            assertThrows(IllegalArgumentException::class.java) {
                CurrentPairedSigningContract.validateImmediateNoteCountRaw(hasField, raw, 3)
            }
        }
        assertThrows(IllegalArgumentException::class.java) {
            CurrentPairedSigningContract.validateImmediateNoteCountRaw(true, 3, null)
        }
    }
}
