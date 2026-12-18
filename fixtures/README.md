# Public fixtures

All inputs here are public synthetic test data and must never receive funds.
The public BIP39 zero-entropy account derives a 64-byte seed; it is different
from the raw all-zero 32-byte SDK seed. Each family's manifest/index owns its
file hashes, source selectors and case facts. Keep these records with the
artifacts rather than duplicating them in prose. Evidence limits are owned by
the [security contract](../docs/SECURITY.md#threat-model-and-evidence).

## Regeneration

Run from the repository root into a fresh output directory. Proofs, padding
and signatures may be randomized: compare verified effects, identity and shape,
not a fresh execution's bytes with captured hashes.

The coordinated current-wire generator is:

    cargo run --locked -p vault-test-host --bin generate_protocol_v1_fixtures -- <repo-root> <fresh-output>

It restages retained producer inputs and generates current account and round
wire outputs; it does not recreate an external producer capture.
[Publication](../crates/vault-test-host/src/bin/publish_protocol_v1_fixtures.rs)
checks the generated file inventory before copying to a target workspace:

    cargo run --locked -p vault-test-host --bin publish_protocol_v1_fixtures -- <generated-root> <target-workspace>

In the table, **coordinated** means that generator. A missing local producer is
listed explicitly; do not substitute a synthetic reconstruction for a captured
producer or silently rewrite its provenance.

| Directory | Regeneration entry point / retained input |
| --- | --- |
| adapter-contracts/pq-inputs | [Frozen PQ inputs and current adapter exports](#adapter-contracts) |
| account-export | No local generator is retained. Synthetic parser vectors from an independent CBOR encoder; mainnet-named-former-start-height is an account QR from a version that sent key 22; testnet-quantum-storage is testnet with key 23 holding two synthetic 40-byte keys, written by hand. |
| android-e2e | vault-test-host native-producer-response-qr-fixture maximum-no-change `<response.cbor>` `<fresh-output>` produces frames.json and expected-matrices.json. Write each text fixture as payload, side and row-major modules, one per line; frame 1 is the corruption control and frame 2 the pure-barcode control. |
| android-e2e/qr-decoder | No local image-plane generator is retained. Keep the recorded compressed planes and adjacent expected-text files; each .y.z is zlib-compressed 8-bit row-major luminance, row stride=width and pixel stride=1. Preserve the rotation metadata in the instrumentation fixture. |
| app | No current publisher recreates all retained UI snapshots. Their review files use retired schemas (round envelope 2 with member review 3, or standalone spend review 2) that the current Rust producer cannot emit; parser tests reject them or re-author their member facts. Current payment reviews are generated in independent-native-reviews. wire-compaction-provenance.json owns their source hashes/selectors. Current native account measurements use VAULT_SAPLING_ACCOUNT_QR_ARTIFACT_DIRECTORY=`<fresh-output>` cargo test --locked -p vault-mobile display::tests::export_public_account_qr_artifacts -- --ignored --exact; these are new measurements, not byte-for-byte reconstruction of the older account DTO. Local schema revisions are not QR-wire versions. |
| app/spend_v2_review.json | Retained standalone display input for Flutter tests. For current payment members use `hash-domains-v1/adapter-contracts/batch-review.json` without changing its schema or binding. |
| app/native_fee_reviews | No current local fee-capture exporter: the SDK Builder/native producer donor is 3f026d67a7e9eb4cb55fad9cadf4f4bdedd0b1e4. Retain its byte-for-byte signer/review/provenance exports; provenance.json owns the six NU6.3/NU7 fee cases and hashes. |
| app/pq-transparent-reviews.json | Retained for historical envelope rejection. Rust checks its content and response geometry. Current reviews are pinned by `pq_adapter_contract_matches_live_owner` in `hash-domains-v1/adapter-contracts/pq-review.json`. |
| approved-schedule-producer | Coordinated restaging of the retained private Companion capture. Array order is execution order; part identity is a lookup, not authority to reorder an approved schedule. |
| independent-native-reviews | Generated: the producer tests named in manifest.json write each current payment review from the live Rust owner and derive the manifest, and `cargo test -p vault-mobile` fails on a stale, missing or unlisted file or a stale consumer manifest pin. Regenerate with VAULT_WRITE_ADAPTER_CONTRACTS=1 cargo test --locked -p vault-mobile --lib round_api::tests. |
| independent-native-review-inputs | owned-transparent-mainnet.payment.pczt is the retained payment child of one linked TEX pair from vault-test-host's round_tex_fixture builder, which randomizes the funding transaction. Only its review is regenerated. To replace it, run round_api::tests::owned_transparent_dependency_completes_two_base_rounds with VAULT_OWNED_TRANSPARENT_ROUND_REVIEW_EXPORT_PATH=`<fresh-output>`/owned-transparent.json and keep the child PCZT of the exported owned-transparent.request.cbor. |
| native-immediate-producer | Coordinated restaging. Original Companion producer: cee14604d3e6ef7855f44a277ce63f9303a1183e, tree 222a51431c5614aac3194b7b040978ddb268af40. INDEX.json binds captured files; it is not another transaction producer. |
| native-producer-roundtrip | Coordinated restaging; retained originals come from Companion cee14604d3e6ef7855f44a277ce63f9303a1183e. Revalidate signatures and proof-only continuity against those originals. |
| hash-domains-v1/adapter-contracts | [Review samples and PQ inputs including linked TEX](#adapter-contracts) |
| mobile/pq-public-vault-testnet.json | Pinned by [the core Bonsai key tests](../crates/vault-core/tests/bonsai/keys.rs), which derive key 0 of the public test mnemonic with the test wallet; vault-mobile and the iOS tests read it. Change it only together with that test. |
| native-vault | vault-test-host vault-fixture `<fresh-output>` generates the proved public vault corpus; vault-receive-fixture `<fresh-json>` generates receive-address cases. QR helpers are in [main.rs](../crates/vault-test-host/src/main.rs). The retained account is explicitly Orchard-only, not the product's general UFVK profile. |
| native-vault-producer | Immutable Companion capture; use its INDEX.json source/lock/file bindings. A new producer export is a separately reviewed replacement, not in-repo regeneration. |
| native-vault-producer-proofs | Immutable proof-only supplement from Companion 23e97e5702a9c94ee0228c20264e1ce0c0ead503. Canonical full public Sapling parameters are external inputs; retained VK prefixes are diagnostics. |
| producer-contract | The private Companion's send::producer_vectors tests export with VIZOR_PUBLIC_PRODUCER_VECTOR_DIR=`<fresh-output>`; VIZOR_PROVE_PUBLIC_PRODUCER_VECTORS=1 enables optional proof runs. Preserve the pinned snapshot below. |
| review-display | Generated: the payment values Flutter presents (fee, total leaving, payment and change amounts, recipients with roles and address kinds, memo kinds and warning flags), projected from the typed Rust review by [`review_display`](../crates/vault-mobile/src/round_api/tests/review_display.rs). Each file names its independent-native-reviews input or embeds its review: the linked transparent round with a verified intermediate, Ironwood shielding of transparent coins, an above-standard fee payment whose retained input is `independent-native-review-inputs/above-standard-fee.signer.pczt` (exported once by `export_above_standard_fee_input` from the seeded fee fixture builder, public synthetic seed), the funding parent of `hash-domains-v1/independent-request-differing-flags.json` signed alone (unusual change index), and the `main-immediate-3` Orchard-to-Ironwood migration from `hash-domains-v1/native-immediate-producer`. `pq/` holds two linked TEX payments from the synthetic Bonsai wallet with the values the TEX route shows: one with an own-key payment, and one at the fee limit where B pays one zatoshi; the generator also checks that a fee of the whole intermediate is refused. `cargo test -p vault-mobile` fails on a stale, missing or unlisted file, and the Flutter review display test decodes each review and compares. Regenerate with VAULT_WRITE_ADAPTER_CONTRACTS=1 cargo test --locked -p vault-mobile --lib round_api::tests. |
| sapling-owned-migration | VAULT_SAPLING_PADDING_OUTPUT=`<fresh-output>` cargo test --locked -p vault-test-host --test sapling_owned_padding actual_producer_retains_owned_padding_and_unsigned_sapling_spends -- --exact |
| sapling-payments | Retained copies from the core proof run e1e686ff. Reproduce external-ironwood, transparent, owned-transparent and transparent-script-hash with measure_sapling_signing testnet `<destination>` 2 `<verified-params>` `<fresh-output>` nu7 v6. |
| sapling-self-only | cargo run --locked -p vault-test-host --bin measure_sapling_signing -- testnet `<sapling-or-ironwood>` 2 `<verified-params>` `<fresh-output>`. Keep the refused orchard capture as a negative control below. |
| support-matrix | Hand-maintained. [`support_matrix_rows_match_live_review_and_refusal`](../crates/vault-mobile/src/round_api/tests/support_matrix.rs) checks every row against the live review or refusal of its sample, and Wallet imports the file through its SDK update. A known gap is a row where Wallet creates the request and Vault does not process it, or the reverse. |
| transparent-operations | Coordinated, or stage_protocol_v1_transparent_rounds `<repo-root>` `<fresh-output>`, restages retained originals/proofs/signatures with current round envelopes. It does not create a new online producer run. |
| transparent-tex-operations | Same restager. These cases derive TEX restrictions from the retained ordinary P2PKH originals; they are not fresh Companion TEX producer captures. |

## Adapter contracts

[The frozen PQ manifest](adapter-contracts/pq-inputs/manifest.json) covers
`send`, `move_in`, `move_out` and `shielding`. The PQ review contract also covers
`transparent_send` and `transparent_mixed_send`: transparent coins paying another
wallet's Quantum-Safe address, alone or beside the account's own key, which review
shows as sends. [`pq_adapter_contract_matches_live_owner`](../crates/vault-mobile/src/round_api/tests/pq_contract.rs)
builds their requests from the public test wallet and checks them against
`hash-domains-v1/adapter-contracts/pq-inputs`; the regeneration command below writes them. Its original producer
[`export_pq_adapter_capture`](../crates/vault-mobile/src/round_api/tests/pq_contract.rs)
refuses to overwrite that directory. [`export_hash_domain_captures`](../crates/vault-protocol/tests/hash_domain_captures.rs)
rebinds these four requests for the current hash domains.

The linked TEX input, [`tex_payment.request.cbor`](hash-domains-v1/adapter-contracts/pq-inputs/tex_payment.request.cbor),
and its review [`bonsai-tex.json`](hash-domains-v1/adapter-contracts/bonsai-tex.json) come from
[`linked_tex_adapter_contract_signs_both_transactions_in_one_approval`](../crates/vault-mobile/src/round_api/pq_tests/linked_tex.rs).
The export of the other inputs alone cannot reproduce them.

The [coin round samples](hash-domains-v1/adapter-contracts/coin-round-review.json)
pin the action, headline and recipient count for nine Testnet payments
produced by the synthetic wallet and reviewed by the live Rust owner.
The adjacent `coin-*.json` payment envelopes drive Flutter decode and screen
tests. The two randomized Ironwood requests in `coin-round-inputs/` freeze
public test inputs for byte-for-byte Rust regeneration.

Regenerate the [review and response samples](hash-domains-v1/adapter-contracts)
including linked TEX from the repository root.

```sh
VAULT_WRITE_ADAPTER_CONTRACTS=1 cargo test --locked -p vault-mobile --lib adapter_contract
```

## Captured facts that regeneration cannot replace

- producer-contract is the private Companion snapshot from
  f91210c288b7e591a1abfd7f8ed6015f7363f03e, SDK
  ad963341be56f5e72ad98d3d042067ab03c08153. The original INDEX.json SHA-256 is
  12dafa3e3a387a9b4ba05fdf3b6e67da483592f6c163e5af689c2fd19c81d79a.
  The three immediate-migration cases have since replaced their former
  envelopes with a current `request.cbor` built from the retained
  `signer.pczt`; VAULT_WRITE_ADAPTER_CONTRACTS=1 cargo test --locked -p
  vault-core --lib immediate_migration_producer rewrites it.
  Its index binds payload and source/lock hashes. Fresh OsRng execution does
  not reproduce these bytes.
  Sapling-output proof/extraction was deferred when parameters were unavailable.
  The remaining old envelopes measure the producer, not an admitted wire format; apply
  current [validation and pool policy](../crates/vault-protocol/PROTOCOL.md#admission-refusal-and-response-handling)
  without truncating or silently repartitioning oversized captures.
- native-vault-producer is Companion
  16dabe97bcc34e258eb73ce39f6c38efc631463e, canonical validation source
  8e95acbdaf835e11a5b83bd5572972f2f2769be1. Its original INDEX hash is
  8909e290ceb07ab239a9e262505445c7c5f1fc5a2a7e77445aa43dba75554fa6.
  Its public BIP39 account differs from producer-contract's raw seed.
  Its Sapling self-recipient case does not claim automatic Sapling change.
- native-vault-producer-proofs preserves the preceding account/request/original
  and the Android response captured at 34f1c0d (report SHA-256
  550807bf3f37866d367223499109fa9c3635966aca0dc3ac8275fd13da63ac1a).
  Supplement INDEX SHA-256:
  cf4724d5c559f07568196f6b15e6dac3d1d49d37590613d448771ca663c20ddf.
  Only proof fields enrich the original; the exporter creates no replacement
  response and needs no protected seed.
- sapling-self-only/orchard is a negative regression: Orchard output exceeds
  Orchard input by 1,980,000 zat, forbidden from NU6.3 onward. Keep its original
  bytes, hashes and consensus-status.json; do not regenerate it as admitted
  migration. The current refusal is SpendError::SaplingOrchardInflow.
  Cryptographic extraction alone did not check that pool-flow rule.
- native-vault/stored-vaults.json is a vault file written by
  fbef5e1ade6797edd576a493a52037a04fa12f75 from public words. Its current-format
  slots must open and its nonzero reserved start metadata must be rejected.
  Keep the captured bytes; do not regenerate it.
- sapling-viewing-account/mainnet-wallet-start-419200-account.cbor is an account QR
  from a version that sent key 22. Current code cannot write it.

The commands above describe producers, not completed runs. Current per-file
manifests remain the authority for bytes; no fixture data is changed by a
documentation update.
