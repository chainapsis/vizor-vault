package com.chainapsis.seal

// Lossless typed projection of the verbatim round-review-schema2.json test resource.
// Emitted by vault-mobile export_actual_schema2_round_review_artifact at
// 0abed494; original facts are preserved by the Rust fee-warning projection.
// See app/test/fixtures/fee-warning-projection-provenance.json.
// Host Android org.json methods are stubs, so the projection validator consumes
// this generated map while the separate resource pins the original JSON bytes.
internal fun actualRustSchema2PaymentReview(): Map<String, Any?> = mapOf<String, Any?>(
    "schema_version" to 2,
    "profile" to "signing_round_v1",
    "purpose" to "payment",
    "operation_id" to "f34c63477b0bec0e1a869591003c0c81c08c4073f7492f6717ce681ddcf2a866",
    "manifest_digest" to "037d3783353e251a9a3b74d45208b2bb10f59b529f6ceb30eff4df17c6cfaacb",
    "round_index" to 0,
    "roundCount" to 1,
    "first_ordinal" to 0,
    "end_ordinal" to 1,
    "expected_prefix_digest" to null,
    "projected_prefix_digest" to "8f0ce65622abf1a0505c1cf0b97a47da0e955e9bf16e32ed8c63457d1158e4fe",
    "final_round" to true,
    "review_binding" to "b164a976901bf2326fc8f88993a841e5f42a1745c11b168b9becbd87ffc2e443",
    "projected_response_geometry" to mapOf<String, Any?>(
        "canonical_bytes" to 493,
        "fragment_count" to 2,
        "max_qr_side" to null,
        "qr_payload_bytes" to null
    ),
    "content" to mapOf<String, Any?>(
        "fee_zat" to 20000,
        "fee_above_standard" to false,
        "total_leaving_zat" to 30000,
        "pools" to listOf<Any?>(
            mapOf<String, Any?>(
                "pool" to "transparent",
                "input_zat" to 0,
                "owned_output_zat" to 0,
                "external_output_zat" to 0,
                "net_zat" to "0"
            ),
            mapOf<String, Any?>(
                "pool" to "orchard",
                "input_zat" to 100000,
                "owned_output_zat" to 70000,
                "external_output_zat" to 0,
                "net_zat" to "30000"
            ),
            mapOf<String, Any?>(
                "pool" to "ironwood",
                "input_zat" to 0,
                "owned_output_zat" to 0,
                "external_output_zat" to 10000,
                "net_zat" to "0"
            )
        ),
        "verified_intermediates" to emptyList<Any?>(),
        "members" to listOf<Any?>(
            mapOf<String, Any?>(
                "global_ordinal" to 0,
                "review" to mapOf<String, Any?>(
                    "schema_version" to 3,
                    "request_id" to "f34c63477b0bec0e1a869591003c0c81c08c4073f7492f6717ce681ddcf2a866",
                    "request_digest" to "62b0fc7f75d976cc26a92bda852620d5ce7fe9dc2877bf2e6a9be1f06451d97f",
                    "review_hash" to "490df992afac2c99a36294c895c05ded59a601715d15dc0f0736773a942c2464",
                    "network" to "mainnet",
                    "account_commitment" to "2d76d597363efbeff47247e7d3f408fc0036147f031e65cc01f151270b1d4297",
                    "transaction_version" to 6,
                    "consensus_branch_id" to 933566043,
                    "expiry_height" to 3428194,
                    "scope" to mapOf<String, Any?>(
                        "kind" to "single"
                    ),
                    "effect_hash" to "4fb862ec74beb7f703537ab33c17350eea19e691c0cec0b98423f13c9ceef817",
                    "shielded_sighash" to "4fb862ec74beb7f703537ab33c17350eea19e691c0cec0b98423f13c9ceef817",
                    "inputs" to listOf<Any?>(
                        mapOf<String, Any?>(
                            "pool" to "orchard",
                            "action_index" to 0,
                            "value_zat" to 0,
                            "nullifier" to "1d88781e25417fa9db119e1f8a5434859fc1db4546bfdb6c2a088ff4667a7010",
                            "randomized_key" to "a6325a2085972b130c9fcf2212d82bc03cdafb8bb9bb43033f5f6e9a8592d2b1",
                            "authorization" to "required",
                            "address_source" to "standard"
                        ),
                        mapOf<String, Any?>(
                            "pool" to "orchard",
                            "action_index" to 1,
                            "value_zat" to 100000,
                            "nullifier" to "8de10755d931826bbb59e792d25dab7520ecc82b75c55df3dc4dc9ff745cc818",
                            "randomized_key" to "dc534dceeaaff88bad03d14963f49aa4d5fd29d88e8383453c9f3b28a666fe18",
                            "authorization" to "required",
                            "address_source" to "standard"
                        ),
                        mapOf<String, Any?>(
                            "pool" to "ironwood",
                            "action_index" to 0,
                            "value_zat" to 0,
                            "nullifier" to "26021df6a1ed3320d4cbb0ce0798eb1d8235cbbe78b135ceb42f8596a270f904",
                            "randomized_key" to "a7587abbb0e411676b8dd2409ade7b1bc259011066b1ce1c982440c501eb8b85",
                            "authorization" to "preauthorized_dummy",
                            "address_source" to "standard"
                        ),
                        mapOf<String, Any?>(
                            "pool" to "ironwood",
                            "action_index" to 1,
                            "value_zat" to 0,
                            "nullifier" to "a3b4bea9a293099382d7803755dee0f095a760377efa20089444edeb8b125e14",
                            "randomized_key" to "6143f22c795639464e12f26a434caaf2a4cc7c7d701b0c09562a6f02abc27c93",
                            "authorization" to "preauthorized_dummy",
                            "address_source" to "standard"
                        )
                    ),
                    "transparent_inputs" to emptyList<Any?>(),
                    "outputs" to listOf<Any?>(
                        mapOf<String, Any?>(
                            "pool" to "orchard",
                            "action_index" to 0,
                            "role" to "owned_internal",
                            "address_kind" to "unified",
                            "receiver_kind" to "orchard",
                            "address" to "u1essp5mc0hj69x0pwy3akdhxs78vusd79upcx0xslwnqyrzl3n092y85scml6wr5u3mkg63k6yhttjxqmgl6t34xspv3n59kenq4d4ghk",
                            "receiver_hex" to "fe7bb20e5da65e4607fca6b9894a19948c3a7d78d0fe0d81e4519c7dc7d9e230b8a3ad28182117f0302db9",
                            "amount_zat" to 70000,
                            "memo_hex" to "f600000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000",
                            "memo_kind" to "empty"
                        ),
                        mapOf<String, Any?>(
                            "pool" to "ironwood",
                            "action_index" to 0,
                            "role" to "external_payment",
                            "address_kind" to "unified",
                            "receiver_kind" to "orchard",
                            "address" to "u1ndztj8e2c0dg52j67w60und2w6uyt5q743dkw9sfrndv8uzlgjurwmu6km8cyn8sgplmyxdtxqen2yxt2t402p87zka3s4tsk50es6pe",
                            "receiver_hex" to "315ebd5f57664fe8727a0fe49929adbae7de7fad45a3368a945ca8db66ae947d7e281168f93f834fb5ceab",
                            "amount_zat" to 10000,
                            "memo_hex" to "f600000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000",
                            "memo_kind" to "empty"
                        )
                    ),
                    "pool_balances" to listOf<Any?>(
                        mapOf<String, Any?>(
                            "pool" to "orchard",
                            "input_zat" to 100000,
                            "output_zat" to 70000,
                            "net_zat" to 30000
                        ),
                        mapOf<String, Any?>(
                            "pool" to "ironwood",
                            "input_zat" to 0,
                            "output_zat" to 10000,
                            "net_zat" to -10000
                        ),
                        mapOf<String, Any?>(
                            "pool" to "transparent",
                            "input_zat" to 0,
                            "output_zat" to 0,
                            "net_zat" to 0
                        )
                    ),
                    "fee_zat" to 20000,
                    "conventional_fee_zat" to 20000,
                    "fee_overpay_zat" to 0,
                    "fee_above_standard" to false,
                    "external_payment_zat" to 10000,
                    "external_debit_zat" to 30000,
                    "required_signatures" to listOf<Any?>(
                        mapOf<String, Any?>(
                            "pool" to "orchard",
                            "action_index" to 0
                        ),
                        mapOf<String, Any?>(
                            "pool" to "orchard",
                            "action_index" to 1
                        )
                    ),
                    "action_counts" to listOf<Any?>(
                        mapOf<String, Any?>(
                            "pool" to "transparent",
                            "actions" to 0
                        ),
                        mapOf<String, Any?>(
                            "pool" to "orchard",
                            "actions" to 2
                        ),
                        mapOf<String, Any?>(
                            "pool" to "ironwood",
                            "actions" to 2
                        )
                    ),
                    "resource_usage" to mapOf<String, Any?>(
                        "signer_pczt_bytes" to 3155,
                        "total_actions" to 4,
                        "required_signatures" to 2,
                        "review_cbor_bytes" to 1912
                    )
                )
            )
        )
    )
)
