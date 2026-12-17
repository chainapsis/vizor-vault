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
`vault_core::bonsai::account_keys` issuer with the fixed fixture seed and the locally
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

## Recovery with an independent current record

**Decision remains pending.** The [host model](src/sapling_recovery.rs)
assumes a trusted Vault retains a complete current record outside the Wallet
backup domain. Authentication here means exact comparison with that record
in the same process. There is no new signature format, persistent monotonic
counter, QR message or SDK interface.

### Trust and issuance

1. For a known fresh public fixture, restore account zero on the selected
   network separately from the scanned body. Compare the full candidate ID
   (including profile, policy and ordered scopes), network, derivation
   fingerprint and minimum mode. A single-use selection requires an exact
   independent receipt with a fresh random 32-byte epoch. The epoch stays
   outside the pairing body. A product still needs an authenticated
   comparison ceremony and cancellation handling. The test shows how a pin taken from the altered
   body itself would accept a changed fingerprint.
2. Start with an explicit empty list. Each transition retains the ID, advances
   the generation once and may raise the PQ floor or append one local issuance,
   or do both. Check the PQ binding and compare the receiver list with the
   restored account. A plain rescan cannot replace a quantum record.
3. The snapshot binds the PQ promotion generation and each issuance
   generation, purpose, scope, actual diversifier index and receiver.
   External issuance searches from the requested index.
   The internal fixture supports only the default change receiver. Duplicate
   indices within a scope and duplicate receivers fail. Only a confirmed
   match supplies an index for a discovered note. Independently rederive
   internal change from the original account before accepting it.
4. During an outstanding write, block use of both snapshots. Confirm only
   after exact readback of the pending snapshot and fresh admission of the
   corresponding body. Recheck the confirmed record on restart. A chain
   rewind must never rewind this state.

The [rollback controls](tests/sapling_profile_vectors/recovery.rs) restore
the old body, minimum mode, generation and address list together. The
authority borrows an independent history across reopenings. Pending and
confirmed records survive closing this handle. The fixture compares the
whole fixed-width local record byte for byte, including unused addresses.
A new enrollment for the same seed rejects the previous receipt and saved
record. Missing history stops recovery and issuance. This assumes a trusted
controller distinguishes new enrollment from recovery. A newly authorized
plain enrollment can still accept an identical unversioned plain body.
Rolling back the trusted history itself is outside this model.
A genuine old signature cannot prove freshness.
Product design must specify durable pending state, how to reconcile an
interrupted confirmation and how to recover when both backups are stale.

### Disclosure boundary

The fixture owner reconstructs the UFVK locally. Only the bounded profile
and typed issuance data cross into the model. Recovery rejects the current
account export, UFVK, Sapling DFVK, serialized external incoming viewing key,
full encoded UIVK and raw diversifier key. Tests also reject each viewing
container added as an extra field to an otherwise valid body.
The vectors round-trip a real UIVK for each network before testing rejection.
Its Sapling incoming component contains the external diversifier key.
The scanner receives only scope viewing components. Historical disclosure and unknown history
remain subject to the combined-capability warning.

Separate review must inventory backups, device transfer, database journals,
SDK exports, caches, diagnostics and QR responses. Closed input grammar
alone cannot establish absence of disclosure or prove cryptographic scope
separation. Neither a new ID nor a fresh pairing revokes prior access.

### WalletRead acceptance criteria

The [file test](tests/sapling_profile_vectors/witness.rs) uses one external
note on each network and surrounding commitments from a second account. It
persists a real incremental witness with the position, commitment, receiver,
nullifier, root and height. A separate known-good checkpoint supplies a
witness checksum before decoding. After reopening, append one commitment,
detect corruption, rewind and compare a replacement branch against full
tree replay. The address generation and PQ floor stay current throughout.

The [two-input test](src/sapling_signing_measurement/recovery.rs) reopens
SQLite and reconstructs external and internal notes at positions zero and
two, separated by a foreign leaf. Indices stay null until issuance matches.
The first fork spends the external note. Replacing that fork restores both
inputs. The test compares the new root with replay and feeds the restored
paths into the signing builder. Run the extraction variant with existing
public proving parameters on both fixture networks.

```sh
VAULT_NU8_SAPLING_PARAMS="$HOME/.zcash-params" cargo test --locked -p vault-test-host --lib extract_from_reopened_replacement_branch -- --ignored
```

The current UFVK contract still authorizes signing. The scope views are
used to check the restored inputs and apply proof keys. This experiment
does not authorize transactions under the candidate ID. It closes SQLite
connections within one process and retains trusted checkpoints in memory.
WalletRead integration still needs atomic note and unspent-set updates,
durable chain checkpoints, deduplication by account, pool, transaction and
output, and process restart and rescan comparison with full replay. Missing
trusted checkpoints require rescan from an authenticated height. Never
persist proof-generation keys with a checkpoint.

### Persistent authority and separate processes

The [persistent fixture](src/sapling_recovery/persistent.rs) adds an
independent anchor to the earlier in-memory experiment. It is confined to
unit tests and uses public synthetic accounts only. The fixture owner assigns
one fixed storage namespace per account. Commissioning is a privileged
one-time action in that namespace. An open error never commissions a new
owner. A candidate must not let the scanning party choose another namespace.

| Store | Contents | Recovery rule |
| --- | --- | --- |
| Anchor | Append-only revisions of the journal digest | Outside the restore domain. Require the last revision before trusting the journal. |
| Journal | Epoch, network, initial mode, tip and all prepare/confirm events | Recompute the digest, then replay every event from the restored fixture account. |
| History replica | Complete account and issuance snapshot plus body | Require an exact match, including unused receivers. |
| Wallet | Second replica, discovered notes, indices, paths and spent state | Verify the replica separately from chain replay. A fork cannot rewind authority. |

The Vault comparison is derived before reading a scan. The scanner derives
network, full account commitment, derivation fingerprint and PQ mode from
the body. Both comparison records include the independently supplied epoch
challenge. Enrollment requires the reviewed values to match both records,
then verifies the body again. Neither a label nor an abbreviated ID can
stand in for this comparison. The fixture models comparison data only.
No display, remote authentication or challenge signature is implemented.

Journal and anchor updates share one immediate SQLite transaction in
file-backed rollback-journal mode with full synchronization. The digest
covers the initial selection, tip, ordered requests, bodies, snapshots and
pending flags. It is an equality check against independent state. An
untrusted copy of the digest cannot authenticate itself. This models an
atomic owner operation on one host. An actual monotonic service must supply
equivalent serialization and durability across its own failure boundary.

1. Persist the pending operation before publishing either replica. Block
   reads and subsequent transitions while pending.
2. Commit the history replica and then the Wallet replica independently.
   An interrupted publication may leave a genuine old Wallet and a genuine
   new history. Neither authorizes use. Republish only the verified pending
   record. Do not infer success from agreement between local copies.
3. Reopen both files and check the complete pending record and body before
   advancing the confirmed seal. A confirmed stale replica requires
   independent recovery. The fixture refuses to auto-repair it.
4. Reject restoration of both replicas together, even when accompanied by
   their genuine old journal or the original pre-enrollment challenge.
   Missing independent storage blocks recovery. Losing or rolling back the
   anchor along with everything else is outside this guarantee. SQLite on
   its own does not provide rollback protection.

The [process test](src/sapling_signing_measurement/recovery/restart.rs)
starts a fresh executable for each stage on each network. It exits with
code 73 during the Wallet transaction without running Rust destructors.
Later processes verify the split state, repair it, confirm promotion,
scan, register two receivers, observe a spend, replace its branch and
reopen for extraction. They rebuild reference checkpoints from the public
chain fixture. No live History, witness or checkpoint crosses a process
boundary. The final rollback exercise runs after the extraction stage.

```sh
cargo test --locked -p vault-test-host --lib interrupted_promotion_and_reorg_across_processes
VAULT_NU8_SAPLING_PARAMS="$HOME/.zcash-params" cargo test --locked -p vault-test-host --lib extract_after_process_restart -- --ignored
```

This is a WalletRead model. Real synchronization, arbitrary crash points
during note/index updates, chain authentication, hardware rollback resistance,
device loss, production comparison UX and independent scope review remain
open. The product signing, account wire and SDK contracts are unchanged.
