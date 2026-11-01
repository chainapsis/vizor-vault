# Native fee review fixtures

These six public fixtures come from the real SDK Builder and native review/signing owner in core donor `3f026d67a7e9eb4cb55fad9cadf4f4bdedd0b1e4`. They cover NU6.3 and NU7 with low, standard and high fees. `signer.pczt`, `spend-review.json`, `round-review.json` and the producer's `provenance.json` were copied byte for byte; all 18 recorded SHA-256 values were checked when copied.

The exports were generated before the producer donor was committed. That donor contains the generator and its native signing regressions in `crates/vault-mobile/src/spend_api/actual_producer_tests.rs`. The producer checked each returned signature against its original PCZT. These fixtures make no proof, finalization, broadcast, platform authentication or physical-device claim.

`native_fee_review_test.dart` checks the strict Dart adapters and fee-warning presentation. It does not replace native cryptographic validation. Negative controls mutate copied JSON only; positive NU7 inputs use the genuine Builder output, without changing transaction headers or amounts.
