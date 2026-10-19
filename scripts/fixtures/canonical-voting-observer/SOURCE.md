# Canonical voting observer format fixtures

These six JSON files are byte-for-byte copies from the PRIVATE Companion commit
`3014d2d02d0ff060a1062e3b608892dd3be4c2b4`, under
`test/integration_support/fixtures/voting-observer/`.
They preserve the one- and two-member native export, accept and completion
shapes emitted by `integration_test/support/offline_canonical_voting_observer.dart`.

These are public synthetic **format-only** examples produced by fake API tests.
Their zero-valued signature records are not cryptographic evidence, native
persistence evidence, a paired-app result or proof of source provenance.
The request and response placeholders are `[9, 8, 7]` and `[4, 5]` respectively.

The observer hashes the actual compact insertion-ordered `jsonEncode` receipt
bytes. The golden files are pretty-printed for source review. Their whole-file
hashes consequently differ from the receipt hashes embedded in the examples;
the host tests reconstruct that documented encoding only for this format test.
Runtime validation hashes the exact received receipt bytes without reserializing.
