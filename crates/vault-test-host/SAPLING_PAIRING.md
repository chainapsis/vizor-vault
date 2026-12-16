# Scoped Sapling pairing on the synthetic host

This experiment has no UR type, product decoder, SDK export or mobile entry
point. The [current account contract](../vault-protocol/PROTOCOL.md#vv-account)
still applies. Its disclosure risk remains open.

## Producer and consumer boundary

Only the synthetic producer may see the original UFVK. Restore the selected
account locally and pass its export to [Projection](src/sapling_pairing.rs).
The producer checks index zero and asks AccountContext to verify the source
commitment, network and exact canonical component set before projection.
Supply the fingerprint from the same trusted restoration. The UFVK alone
cannot authenticate a claimed seed fingerprint.

The consumer receives the candidate body, an independently trusted pin and
the requested operation. A pin contains network, candidate ID and a separately
trusted derivation fingerprint. Tests model that channel using a second
restoration. Never use the scanned body to populate its own pin. Without
a trusted comparison the host cannot admit a first pairing. Neither the name
nor a signature under a key supplied by that same body establishes trust.

## Wallet reproduction contract

Use the public 256-bit zero entropy BIP-39 fixture, empty extra word and
account zero on each network. Keep the fixture source outside the importer.
Independently implement the following [bounded encoding](src/sapling_pairing/wire.rs)
and derive the verifier from the projected transparent component.

Use definite-length CBOR maps with ascending unsigned keys, shortest widths,
no extra fields and no trailing bytes. Reject bodies larger than 2048 bytes.
Here bN means exactly N bytes. Encode nested maps directly.

| Body key | Value |
| --- | --- |
| 2 | Mainnet 1 or Testnet 2 |
| 3 | Account index 0 |
| 4 | ZIP 32 fingerprint b32 |
| 5 | Profile map below |
| 6 | Candidate ID b32 |
| 21 | Optional UTF-8 name up to 64 bytes |
| 23 and 24 | Both required in quantum mode and both absent in plain mode |

| Profile key | Value |
| --- | --- |
| 2 | Experimental profile 1 |
| 3 | Orchard FVK b96 |
| 4 | Transparent account public key b65 |
| 5 | External Sapling FVK b96 |
| 6 | Internal Sapling FVK b96 |
| 7 | Address policy 1, Vault-issued addresses |

Each Sapling slot contains ak, nk and ovk in that order, 32 bytes each.
Parse both slots and require equal ak and distinct nk. These checks cannot
prove the pair came from the same account. Compare the recomputed ID to the
trusted pin even when the embedded ID matches. Keep the Sapling diversifier
key in Vault. Never fill a missing key with zeros to construct a DFVK.

Encode only body keys 2, 3 and 5 as a new three-entry map (376 bytes).
Hash ASCII `vizor-vault/scope-account/v1`, one zero byte and that map in
sequence with SHA-256. Use the raw digest as key 6. This experimental domain
requires review before product registration. A name or issued address list
change must not rotate the ID. Compare key 4 separately before storage.

For quantum mode, issue two distinct receivers at indices 0 and 1 using the
new ID. Follow the [PQ encoding and low-S verification rules](../vault-protocol/PROTOCOL.md#quantum-storage-keys)
with the projected external transparent child 0/0 and the recomputed ID.
Use the existing canonical value 23 in the binding digest. The synthetic
producer verifies reissued keys before encoding. A previous ID's signature
cannot be carried forward. No private signing material enters admission.

### Comparison vectors

Each entry below is a SHA-256 checksum of the indicated bytes. The ID
checksum is a second hash for comparison only. The unsigned plain body
without a name is 446 bytes. The signed quantum body without a name is 608
bytes. A 64-byte name adds 67 bytes to either. Verify signature validity
independently of the signer's choice of nonce.

| Input | Mainnet | Testnet |
| --- | --- | --- |
| ID | `81d2563beced50100e0728ea7421b28f43de01b179dd369587d1ce0d7e8ef819` | `8c3d442d8eb1de403918433fd89865813b2795dffb679a15252e0a306eac446d` |
| Plain body without name | `827a0eda46e01de5d0b51be2aca9cd1147153f6f97d08e75a9090ccf1433fcf1` | `8649b6a2ab9115e1d16b5626a39ca8f3a6d2a6d813b2c67b53303db1b6137939` |
| PQ binding digest | `48dadb15b33ad9d0c4ad441738137d23b4fa31aff02f6f97bab74b264b71fa01` | `03b80911f66587e756a294a37d4eea0752f401ffc7f56bf605ca5611b5687839` |

## Export rehearsal before independent review

[SyntheticExport](src/sapling_pairing/export.rs) restores only the public
fixture above. The caller supplies a network, previously trusted pin, mode
and optional synthetic label. On every export the producer reconstructs
the viewing identity, projects the local account and checks network, ID
and fingerprint before PQ reissue. In quantum mode it compares both
receivers with the current material-backed export. The host uses the
existing vault-pq issuer with the fixed fixture seed and the locally
computed scoped ID. It checks admission again before returning the body.
This does not grant access to a real seed or model reveal authorization.

The [transport vectors](tests/sapling_profile_vectors/export.rs) give the
maximum UR text bytes and QR side in modules per primary cycle. They cover
both networks, no name and a 64-byte UTF-8 name. Each cycle must recover
the exact candidate bytes. The test uses uppercase QR text at error
correction M and checks the shared 117-module limit.

| Profile | Body bytes | 2 frames | 4 frames | 8 frames |
| --- | ---: | ---: | ---: | ---: |
| Plain | 446 | 498 / 73 | 276 / 57 | 164 / 45 |
| Plain with name | 513 | 568 / 77 | 310 / 57 | 182 / 49 |
| Quantum | 608 | 662 / 85 | 356 / 61 | 204 / 49 |
| Quantum with name | 675 | 730 / 85 | 390 / 65 | 222 / 53 |

The host uses a same-length synthetic label internally. It never exports
a product QR. The control compares the primary fragments from the host
fountain encoder and the current account encoder on current-format public
fixtures. QR rendering and UR reassembly are separate checks. These values
do not measure camera performance, mobile display JSON or device memory.

A paired ID change also changes the payment request digest. On each
network the current Vault accepts the original PQ payment for preparation
and rejects the same transaction under the scoped ID with WrongAccount.
The current product decoder must continue to reject candidate account
bodies. Changing these expectations requires a coordinated review of
identity, signing and response ownership across both applications.

## Persistence and recovery requirements

The [single-slot SQLite model](tests/sapling_profile_vectors/storage.rs)
stores only a validated candidate body in a temporary fixture database.
It validates both incoming and prior state in an immediate transaction.
Plain rescans preserve stored PQ keys. Reopening requires the expected
mode and pin from outside the database. Replacing the row with an older
plain export must fail when the caller expects quantum mode. This models
a trusted state requirement and provides no rollback protection by itself.

The [scanner check](tests/sapling_viewing_profile.rs) consumes admitted slots.
It verifies an unregistered external receipt, internal change, global note
positions and later spend detection. Keep an authenticated address index
separate from identity. Unknown recipients must remain discoverable without
guessing their original index. Recovery requires separate evidence for
address reissuance, incremental WalletRead updates, durable witnesses,
restart, rescans and chain rewinds against a full replay.

## Independent review before product adoption

- Check whether either single-scope approval plus the full paired transcript
  preserves the intended cross-scope boundary, including backups, address
  records and repeated approvals. Prior full DFVK disclosure remains relevant.
- Establish how first comparison, fingerprint provenance, scope order and
  expected mode survive recovery without trusting the scanned account itself.
- Reproduce the vectors without the producer's encoder or derived child key.
  Reject changed origins, swapped scopes even with a recomputed ID, noncanonical
  encodings, PQ omission, receiver reordering and cross-ID signatures.
- Confirm that the signer reconstructs the projection locally before any
  binding and that account, request, review and response ownership agree.
  Recheck QR bounds and both mobile capture paths before enabling a profile.

Run the synthetic checks from the workspace root.

```sh
cargo test --locked -p vault-test-host --test sapling_profile_vectors --test sapling_viewing_profile --test sapling_owned_padding
```
