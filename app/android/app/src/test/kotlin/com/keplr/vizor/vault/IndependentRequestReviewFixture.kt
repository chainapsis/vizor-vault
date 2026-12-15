package com.keplr.vizor.vault

// Lossless typed valid review from the cf16 public ordinary-send exporter.
// Entire corpus SHA256: b020a575d8a7570980a894667bb6e48a7dd5dd7fd10c27167b75761983557784.
// Adapter contract tests compare this map with the hash-pinned actual capture.
// Kept separate from the unchanged historical schema2 presentation fixture.
internal fun currentIndependentPaymentReviewProjection(): Map<String, Any?> = mapOf<String, Any?>(
    "account_commitment" to "c549028edae2820e0591f92cac47038df5abfb0f82528dff5b51dc314f00fbd6",
    "content" to mapOf<String, Any?>(
        "change_index_unusual" to false,
        "fee_above_standard" to false,
        "fee_zat" to 20000,
        "members" to listOf<Any?>(
            mapOf<String, Any?>(
                "change_index_unusual" to false,
                "ordinal" to 0,
                "review" to mapOf<String, Any?>(
                    "account_commitment" to "c549028edae2820e0591f92cac47038df5abfb0f82528dff5b51dc314f00fbd6",
                    "action_counts" to listOf<Any?>(
                        mapOf<String, Any?>(
                            "actions" to 0,
                            "pool" to "transparent"
                        ),
                        mapOf<String, Any?>(
                            "actions" to 2,
                            "pool" to "orchard"
                        ),
                        mapOf<String, Any?>(
                            "actions" to 2,
                            "pool" to "ironwood"
                        )
                    ),
                    "change_index_unusual" to false,
                    "consensus_branch_id" to 933566043,
                    "conventional_fee_zat" to 20000,
                    "effect_hash" to "4fb862ec74beb7f703537ab33c17350eea19e691c0cec0b98423f13c9ceef817",
                    "expiry_height" to 3428194,
                    "external_debit_zat" to 30000,
                    "external_payment_zat" to 10000,
                    "fee_above_standard" to false,
                    "fee_overpay_zat" to 0,
                    "fee_zat" to 20000,
                    "inputs" to listOf<Any?>(
                        mapOf<String, Any?>(
                            "action_index" to 0,
                            "address_source" to "standard",
                            "authorization" to "required",
                            "nullifier" to "1d88781e25417fa9db119e1f8a5434859fc1db4546bfdb6c2a088ff4667a7010",
                            "pool" to "orchard",
                            "randomized_key" to "a6325a2085972b130c9fcf2212d82bc03cdafb8bb9bb43033f5f6e9a8592d2b1",
                            "value_zat" to 0
                        ),
                        mapOf<String, Any?>(
                            "action_index" to 1,
                            "address_source" to "standard",
                            "authorization" to "required",
                            "nullifier" to "8de10755d931826bbb59e792d25dab7520ecc82b75c55df3dc4dc9ff745cc818",
                            "pool" to "orchard",
                            "randomized_key" to "dc534dceeaaff88bad03d14963f49aa4d5fd29d88e8383453c9f3b28a666fe18",
                            "value_zat" to 100000
                        ),
                        mapOf<String, Any?>(
                            "action_index" to 0,
                            "address_source" to "standard",
                            "authorization" to "preauthorized_dummy",
                            "nullifier" to "26021df6a1ed3320d4cbb0ce0798eb1d8235cbbe78b135ceb42f8596a270f904",
                            "pool" to "ironwood",
                            "randomized_key" to "a7587abbb0e411676b8dd2409ade7b1bc259011066b1ce1c982440c501eb8b85",
                            "value_zat" to 0
                        ),
                        mapOf<String, Any?>(
                            "action_index" to 1,
                            "address_source" to "standard",
                            "authorization" to "preauthorized_dummy",
                            "nullifier" to "a3b4bea9a293099382d7803755dee0f095a760377efa20089444edeb8b125e14",
                            "pool" to "ironwood",
                            "randomized_key" to "6143f22c795639464e12f26a434caaf2a4cc7c7d701b0c09562a6f02abc27c93",
                            "value_zat" to 0
                        )
                    ),
                    "network" to "mainnet",
                    "opaque_zero_outputs" to listOf<Any?>(
                        mapOf<String, Any?>(
                            "count" to 1,
                            "pool" to "orchard"
                        ),
                        mapOf<String, Any?>(
                            "count" to 1,
                            "pool" to "ironwood"
                        )
                    ),
                    "outputs" to listOf<Any?>(
                        mapOf<String, Any?>(
                            "action_index" to 0,
                            "address" to "u1essp5mc0hj69x0pwy3akdhxs78vusd79upcx0xslwnqyrzl3n092y85scml6wr5u3mkg63k6yhttjxqmgl6t34xspv3n59kenq4d4ghk",
                            "address_kind" to "unified",
                            "amount_zat" to 70000,
                            "memo_hex" to "f600000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000",
                            "memo_kind" to "empty",
                            "pool" to "orchard",
                            "receiver_hex" to "fe7bb20e5da65e4607fca6b9894a19948c3a7d78d0fe0d81e4519c7dc7d9e230b8a3ad28182117f0302db9",
                            "receiver_kind" to "orchard",
                            "role" to "owned_internal"
                        ),
                        mapOf<String, Any?>(
                            "action_index" to 0,
                            "address" to "u1ndztj8e2c0dg52j67w60und2w6uyt5q743dkw9sfrndv8uzlgjurwmu6km8cyn8sgplmyxdtxqen2yxt2t402p87zka3s4tsk50es6pe",
                            "address_kind" to "unified",
                            "amount_zat" to 10000,
                            "memo_hex" to "f600000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000",
                            "memo_kind" to "empty",
                            "pool" to "ironwood",
                            "receiver_hex" to "315ebd5f57664fe8727a0fe49929adbae7de7fad45a3368a945ca8db66ae947d7e281168f93f834fb5ceab",
                            "receiver_kind" to "orchard",
                            "role" to "external_payment"
                        )
                    ),
                    "pool_balances" to listOf<Any?>(
                        mapOf<String, Any?>(
                            "input_zat" to 100000,
                            "net_zat" to 30000,
                            "output_zat" to 70000,
                            "pool" to "orchard"
                        ),
                        mapOf<String, Any?>(
                            "input_zat" to 0,
                            "net_zat" to -10000,
                            "output_zat" to 10000,
                            "pool" to "ironwood"
                        ),
                        mapOf<String, Any?>(
                            "input_zat" to 0,
                            "net_zat" to 0,
                            "output_zat" to 0,
                            "pool" to "transparent"
                        )
                    ),
                    "request_digest" to "51fa1669b21fb3e78562790009f3493ae8928d8de683a275a26646aefb310acc",
                    "request_id" to "f34c63477b0bec0e1a869591003c0c81c08c4073f7492f6717ce681ddcf2a866",
                    "required_signatures" to listOf<Any?>(
                        mapOf<String, Any?>(
                            "action_index" to 0,
                            "pool" to "orchard"
                        ),
                        mapOf<String, Any?>(
                            "action_index" to 1,
                            "pool" to "orchard"
                        )
                    ),
                    "resource_usage" to mapOf<String, Any?>(
                        "required_signatures" to 2,
                        "review_cbor_bytes" to 1911,
                        "signer_pczt_bytes" to 3155,
                        "total_actions" to 4
                    ),
                    "review_hash" to "1f009d48ae97fef7482f0c2c0d25d6a7ebf1325970dcd0d306b0bb1cdc99abd5",
                    "schema_version" to 1,
                    "scope" to mapOf<String, Any?>(
                        "kind" to "single"
                    ),
                    "shielded_sighash" to "4fb862ec74beb7f703537ab33c17350eea19e691c0cec0b98423f13c9ceef817",
                    "transaction_version" to 6,
                    "transparent_inputs" to emptyList<Any?>()
                )
            )
        ),
        "pools" to listOf<Any?>(
            mapOf<String, Any?>(
                "external_output_zat" to 0,
                "input_zat" to 0,
                "net_zat" to "0",
                "owned_output_zat" to 0,
                "pool" to "transparent"
            ),
            mapOf<String, Any?>(
                "external_output_zat" to 0,
                "input_zat" to 100000,
                "net_zat" to "30000",
                "owned_output_zat" to 70000,
                "pool" to "orchard"
            ),
            mapOf<String, Any?>(
                "external_output_zat" to 10000,
                "input_zat" to 0,
                "net_zat" to "0",
                "owned_output_zat" to 0,
                "pool" to "ironwood"
            )
        ),
        "total_leaving_zat" to 30000,
        "verified_intermediates" to emptyList<Any?>()
    ),
    "member_count" to 1,
    "network" to "mainnet",
    "operation_id" to "f34c63477b0bec0e1a869591003c0c81c08c4073f7492f6717ce681ddcf2a866",
    "profile" to "signing_request",
    "projected_response_geometry" to mapOf<String, Any?>(
        "canonical_bytes" to 284,
        "fragment_count" to 1,
        "max_qr_side" to null,
        "qr_payload_bytes" to null
    ),
    "purpose" to "payment",
    "request_digest" to "09c896d9a9386ceb206122406f950ce08eb3b285c52a7ea673e3064bde0587f7",
    "review_binding" to "ff25149ab9dff7eaadfea753b9107ab2a2083ee690dba9a514a19cbd967ae987",
    "schema_version" to 1
)
