# Proof supplement for the frozen native-vault producer inputs

This immutable public synthetic supplement was exported from PRIVATE Companion
commit `23e97e5702a9c94ee0228c20264e1ce0c0ead503`. Its 27 indexed files are
preserved byte-for-byte; this README is outside `INDEX.json`.
INDEX SHA256: `cf4724d5c559f07568196f6b15e6dac3d1d49d37590613d448771ca663c20ddf`.

Each account, compact PCZT, retained original and request exactly matches the
existing `../native-vault-producer` corpus. Each response exactly matches the
accepted Android native-producer app capture at `34f1c0d`, with report SHA256
`550807bf3f37866d367223499109fa9c3635966aca0dc3ac8275fd13da63ac1a`.
The exporter produces no replacement response and requires no protected seed.

The supplement adds genuine `proven-original.pczt` and final transaction bytes.
Only proof fields enrich the original: native owner, baseline preauthorizations,
effects and all other fields remain unchanged. Independent host verification
must first validate the frozen request/account/response and exact signature set,
then verify this proof-only continuity and extract the final transaction with
both canonical Sapling verification keys. The VK prefixes in this folder are
diagnostics; full verified public ceremony parameters remain external inputs.

Root verified every source Git blob, indexed artifact size/hash, original input
and actual captured response byte, and canonical parameter/VK-prefix provenance
before import. This byte-provenance check is separate from cryptographic host
acceptance. Existing app evidence still uses synthetic custody, authentication
and decoded camera input; proof completion does not establish physical custody,
camera transport, real funds or named-chain acceptance.
