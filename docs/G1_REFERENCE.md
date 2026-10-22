# G1 Reference Contract

Status: G1 Rust reference profile. This contract defines the first supported
software profile and its repeatable validation gates. It makes no
physical-device, native custody, camera, chain-acceptance, or real-funds claim.

## Compatibility baseline

The independent implementation uses the following immutable local Vizor baseline:

| Input | Pin |
| --- | --- |
| Vizor repository | `chainapsis/vizor-wallet` |
| Vizor commit | `d7279650cfde8fbb20c820193b40d56bdc7037d0` |
| Baseline `rust/Cargo.lock` SHA-256 | `b46b3447107e022137ba120b1fefea76c610415e8318d025844bb43094e3e86e` |
| PCZT | `zakura-pczt = 0.1.0-rc4` |
| PCZT published source revision | `f94186c7153ba14af6f9ce21898942c2c788d611` |
| Orchard implementation | `zakura-orchard = 2.0.0` |
| Orchard published source revision | `57f208e5f888bc3c63b08ca385da6f317984191a` |
| Transaction primitives, keys, protocol, address | corresponding `zakura-* = 2.0.0` crates |
| Rust | `1.95.0`, recorded in `rust-toolchain.toml` |

Published source revisions come from the crates' `.cargo_vcs_info.json`; registry
archive checksums and the resolved transitive versions are separate pins in
`Cargo.lock`. This baseline is a compatibility target, not a claim about the
latest deployed Vizor release. Vizor's checkout and `main` stay read-only.

The actual wallet path in this baseline is
`rust/src/wallet/sync/pczt.rs::create_pczt_from_proposal`, which calls the pinned
client backend. That backend's `data_api/wallet.rs` constructs a
`Builder` with `BuildConfig::Standard`, then uses `build_for_pczt`,
`Creator::build_from_parts`, and `IoFinalizer::finalize_io`. The reference host
uses these public transaction-construction roles with synthetic notes and
witnesses instead of reading a user's wallet database. The frozen fixture
manifest identifies the precise roles, source pins, bytes, hashes, and results.

## First supported transaction profile

| Dimension | Initial reference profile |
| --- | --- |
| Key | synthetic seed, ZIP 32 account 0, no BIP 39 passphrase |
| Network | test-network identity and key derivation; local policy fixes the branch |
| PCZT encoding | version 2 |
| Transaction | version 6, version-group ID `0xd884b698` |
| Consensus branch | NU6.3, `0x37a5165b` |
| Global lock/modification policy | fallback lock time `Some(0)`; modification bitmap `0`; expiry is reviewed, not asserted current |
| Input and output pool | Ironwood, note version 3 |
| Bundle flags and balance | flags `0x07`; declared nonnegative value sum must equal verified inputs minus outputs |
| Economic shape | exactly two actions with one real spend, one external recipient, genuine internal change, and one preauthorized dummy spend |
| Signer form | pre-authorization compact signer view; nonzero output memos must be plaintext and verifiably reconstructed |
| Host form | full base PCZT, then proven PCZT and extracted final transaction; these are not the signer wire profile |
| Unsupported product forms | transparent, Sapling, TEX, migration, swap/voting protocols, multiple accounts, multisig, arbitrary messages |
| Receiving address | canonical Orchard-only Unified Address; default and rotating diversifiers |

This is an Ironwood-only first profile, not a claim that both shielded pools have
been validated. Under the pinned NU6.3 rules, Orchard-pool version 3 disables
cross-address transfers, while Ironwood version 3 enables them. The authoritative
selection is `zakura-primitives::transaction::components::orchard::bundle_version_for_branch`.
An ordinary external Orchard-pool send under that branch cannot satisfy the
minimum useful-send contract.

The transport uses the pinned backend's `SignerView::Compact`: it retains the
viewing-key and dummy-authorization data needed for independent checks, replaces
resolvable ciphertext fields with memo plaintext, and clears witnesses, proof,
binding key and V6 anchors. The current Keystone batch view removes additional
dummy fields and is outside this first profile. Compact fields are resolved with
the pinned PCZT implementation before cryptographic verification; a present,
incorrect commitment is rejected rather than overwritten.

The pinned test-network parameters activate NU6.3 at height 4,134,000. Synthetic
construction can use a later target height without querying a node. This does not
establish that any fabricated note or witness exists on a real chain, or that an
expiry or anchor is current.

## Metadata and memo policy

The pinned backend adds `zcash_client_backend:proposal_info` to the global map
and `zcash_client_backend:output_info` to outputs for its own wallet
persistence. Its public signer redaction removes those entries. The offline
signer does not need them to authorize a spend. Other opaque proprietary entries
may be retained within the parser limits; they are ignored and never influence
ownership, change, amounts, fees, network, review or authorization. Known
standard fields retain their defined semantics and must pass verification.
Required semantic fields cannot be supplied by a proprietary summary.

An external output's user-facing Unified Address must contain the exact
cryptographically verified Orchard receiver. Internal change is identified from
the local account key; its canonical address is derived locally even when the
host supplies no user-facing address. The upstream wallet attaches a user-facing
address to external outputs and does not require one for internal change.

The review carries the exact 512 memo bytes and their classification. The pinned
PCZT `Output::encrypt_ciphertext_from_memo`, called by `resolve_fields`, rebuilds
the note ciphertext from the verified recipient, value, random seed, spend
nullifier and exact memo, and rejects a different ephemeral public key. The
reconstructed ciphertext is included in the signed transaction hash. The host
verifies the signature against its original ciphertext. The pinned builder does
not populate an outgoing cipher key, so it cannot be a required verification
input. Text, empty and explicitly arbitrary/future memo forms remain
distinct; unsupported or invalid encodings fail. Change requires an empty memo.
An encrypted nonzero output without verifiable compact memo plaintext is outside
this first profile. No memo is silently displayed as empty because plaintext is
missing. Product display of binary bytes, control characters and truncation
remains a G2/G3 UI requirement.

## Assurance matrix

| Field or assertion | Independent local check | Remaining trust or online requirement |
| --- | --- | --- |
| Account and network | compare locally derived account commitment and fixed network/branch/version policy | a PCZT does not discover the canonical chain or current tip |
| Real input authority | derive account 0 FVK; verify note recipient, nullifier, randomized signing key and value consistency | note existence, unspentness and canonical anchor require chain validation |
| Output receiver and amount | verify note/value commitments; derive review from output fields | the human must recognize the intended recipient |
| Change | independently derive ownership, including internal scope | host labels and derivation hints do not establish ownership |
| Fee | checked input/output/value-balance arithmetic | current network or merchant fee expectations are separate |
| Memo | reconstruct the signed ciphertext from verified note fields and the exact compact memo | the host verifies the returned signature against its original ciphertext; display rules must expose misleading or binary content |
| Dummy/padding | apply the pinned zero-value, signing-principal and ciphertext rules | a host flag is insufficient |
| Approval | consume the exact immutable review-bound request once | synthetic G1 authorization does not prove human review or OS authentication |
| Returned signature | original-PCZT action set and pinned upstream cryptographic verification | request identifiers and hashes alone are not authorization |
| Proof and final transaction | host generates real proofs, extracts and verifies the transaction using pinned roles | proof success does not establish chain inclusion or confirmation |
| QR | deterministic encoding, bounded in-memory/file reassembly | camera reliability and physical air gap remain unverified |

## Transport and implementation identity

Use registered `ur:bytes` framing, bytewords and fountain coding. Its CBOR byte
string contains a deterministic, versioned neutral Zcash-signer envelope.
Account export, request and response are distinct message forms. `seal` is the
frozen PoC implementation identifier, not a finalized product name; a custom UR
type is not needed for branding. Neither a type name, vendor field, QR scan,
checksum, nor account export authenticates the other app.

The envelope carries the network and account commitment. A signing request has a
caller-generated random 32-byte nonce and the exact signer-PCZT byte string.
The canonical request commitment covers all of those fields. Responses bind the
original request commitment and the core-derived review commitment to explicit
pool/action/signature tuples. Capabilities describe supported behavior; host
capabilities never expand local policy.

### Deterministic envelope schema

All arrays have a fixed field order and definite lengths. Integers use their
shortest CBOR encoding; trailing data and a noncanonical re-encoding are rejected.
`bstrN` is exactly N bytes. The UR payload is one canonical CBOR `bstr` containing
one of these canonical arrays:

```text
AccountExport = [1, 1, network, account_index, fingerprint:bstr32,
                 canonical_ufvk:tstr, capabilities:u32, account_id:bstr32]
SigningRequest = [1, 2, request_id:bstr32, network, account_id:bstr32,
                  exact_pczt:bstr, request_digest:bstr32]
SigningResponse = [1, 3, request_id:bstr32, account_id:bstr32,
                   request_digest:bstr32, review_hash:bstr32, signatures:array]
ActionSignature = [pool, action_index:u32, signature:bstr64]
```

Network IDs are 1 for mainnet and 2 for testnet. Pool IDs are 1 transparent,
2 Sapling, 3 Orchard and 4 Ironwood. Wire representation does not grant signing
support for a pool or network. Signature tuples sort by `(pool, action_index)`;
duplicates, an empty set and oversized sets are invalid. Account capability bit
0 describes Orchard receiving-address verification, bit 1 describes the
historical Ironwood signing profile, and bit 2 advertises the compiled
review-schema 2 single-transaction contract. A cap-3 export remains legacy
ordinary only; cap 7 does not advertise batches, linked TEX, or dependent
migration authority. These are admission signals, not a negotiation of weaker
policy. Capability bits are excluded from `account_id`, so upgrading the
advertisement does not change the account identity.

```text
account_id = SHA256("zcash-offline-signer/account/v1" || 0x00 ||
                    CBOR([network, account_index, canonical_ufvk]))
request_digest = SHA256("zcash-offline-signer/request/v1" || 0x00 ||
                        CBOR([1, request_id, network, account_id, exact_pczt]))
```

`canonical_ufvk` must be the canonical encoding obtained from the local account's
key implementation. The generic protocol crate bounds the string and validates
its commitment; it does not replace Zcash key decoding and account validation in
the core/host. Test nonces are deterministic synthetic data; production callers
must generate them using a native CSPRNG.

### Review commitment

The core derives this review from verified PCZT fields, using a definite CBOR
array with 13 elements. All integers use their shortest encoding. Output arrays
occupy explicit external and change positions; input and signature arrays use
action order.

```text
Review = [1, network, account_id:bstr32, tx_version:u32, branch:u32, pool,
          expiry:u32, fee_zat:u64, action_count:u32, inputs:array,
          external:Output, change:Output, required_signatures:array]
Input = [action_index:u32, value_zat:u64, nullifier:bstr32, randomized_key:bstr32]
Output = [action_index:u32, address:tstr, raw_receiver:bstr43, value_zat:u64,
          exact_memo:bstr512, memo_kind]
RequiredSignature = [pool, action_index:u32]
review_hash = SHA256("zcash-offline-signer/review/v1" || 0x00 || CBOR(Review))
```

Memo kinds are 0 empty, 1 text and 2 arbitrary/future. The first profile uses pool
4 (Ironwood). The effect hash is the pinned `TxIdDigester`/`to_txid` transaction
ID digest, distinct from both the review commitment and shielded signature hash.
The response carries both the review hash and the request digest. Even equal
economic reviews do not authorize different request bytes or nonces.
Digest byte arrays use their raw byte order. A transaction ID's canonical RPC
and explorer hex encoding reverses those bytes; the fixture manifest records
that display form separately from raw transaction-ID/effect bytes.

Provisional transport and parser caps are software limits. They must be measured
against frozen fixtures, exercised at their boundaries, and revalidated with
cameras and supported devices before G3. Invalid input, timeout and cancellation
discard the single accumulator. Duplicate acceptance must still consume a bounded
ingest/work budget. Check lengths and fountain headers before allocating or
calling the upstream decoder; check PCZT collection lengths before parsing them
into owned collections.

| Resource | Provisional software maximum |
| --- | --- |
| Exact PCZT | 64 KiB |
| Canonical envelope | 70 KiB |
| Outer UR payload | envelope maximum plus 9 bytes for its CBOR byte-string header |
| Fountain data | 800 bytes by default; 1,536 bytes maximum per part |
| Encoded fragment URI | 4,096 bytes |
| Fountain source parts | 128 |
| Sequence number / unique parts | 1,024 / 256 |
| Ingest attempts, including duplicates | 512 |
| Cumulative URI bytes, including duplicates | 512 KiB |
| Accumulator lifetime | 120 seconds from the first fragment; monotonic caller clock |
| Response signatures / UFVK text | 16 / 1,024 ASCII bytes |
| PCZT action ceiling / supported useful-send shape | 16 / exactly 2 Ironwood actions |
| Generic PCZT collection entries and individual raw string/byte fields | 1,024; the whole PCZT also has a 64 KiB ceiling |

These caps bound host-side software parsing and work. The useful-send profile is
stricter than the generic action ceiling. A partial request is never a signing
request. Any error or explicit cancellation clears the accumulator; completion
also clears it before accepting another request. Reordered and exact duplicate
parts are accepted within the same budgets. A mixed fountain message is rejected
and clears the pending message.

## Native secret boundary

G1 exposes a Rust contract with borrowed native seed bytes and a single owner of
the immutable request. Synthetic authorization is an explicitly test-only
capability. The production adapter must bind the operating system's successful
key-access operation to that already reviewed request. It cannot submit a new
PCZT after authentication or share one approval with another request.

Android uses Kotlin/native to JNI or a direct native ABI to Rust. iOS uses Swift
to a direct C ABI to Rust. Flutter exchanges opaque handles and nonsecret commands
or review/results. A seed must not pass through MethodChannel, Dart strings or
typed lists, Dart FRB serialization, or separately linked copies of a session
registry. G1 does not implement or substantiate platform custody or these adapters.

Owned transient secrets must have bounded lifetimes and cleanup; borrowed memory
remains the native caller's responsibility. Do not promise removal of copies
inside the OS, FFI runtime or upstream crypto types. Account/viewing data, review
data, memos, PCZT bytes and signatures remain private even when they contain no
spending secret.

The reference borrows the seed and derives upstream key types for the duration
of the signing call. It does not establish end-to-end memory erasure for those
types. Production native adapters, key-type cleanup and recovery-word input and
display require their own G2 implementation and review.

## Build and validation separation

Select `vault-core` independently from `vault-test-host` when building or inspecting
dependencies. Cargo feature unification can otherwise enable circuit or prover
features through the host. A workspace-wide successful build is not evidence for
the signer-only boundary.

`scripts/check-signer-boundary.py` checks the selected normal/build dependency
graph for database, RPC, networking and proving packages/features. Source review
is also required. `scripts/inspect-dependency-pins.py` records lockfile checksums,
published revisions and comparisons with cached registry archives.

`fixtures/receive-addresses.json` freezes default and rotating external addresses,
an internal address and rejection vectors for other keys, account 1, another
network, and unsupported standalone or mixed receivers. The address test checks
the recovered diversifier index and scope, as well as exact rejection variants.
Intentional regeneration uses
`UPDATE_RECEIVE_ADDRESS_VECTORS=1 cargo test --locked -p vault-test-host --test address_vectors`;
normal verification never rewrites the file. The host's `generate` command
writes or overwrites generated artifacts and their manifest without clearing
unrelated destination files, and must be used intentionally;
randomized proofs and signatures need not reproduce identical bytes.

`scripts/check-clean-source.py` copies only versionable tracked and pending files
into a temporary empty directory with a separate target directory. G1 does not
authorize a commit, so this records exact source hashes rather than claiming an
uncreated clean-checkout commit. It excludes ignored execution notes, secrets,
build outputs and artifacts, and verifies that the delivered source does not
depend on them. Rust and Cargo's download cache are shared inputs. This is
rebuild evidence, not independently reproducible release-binary evidence.

On macOS, `scripts/verify-g1.sh` runs the focused tests and Clippy lanes,
independent signer graph check, release host build, a measured real proof,
dependency-pin inspection and the clean-source rebuild. `scripts/measure-proof.py`
uses `/usr/bin/time -l` and records binary/input hashes, CPU/OS, elapsed time and
maximum resident memory under ignored `artifacts/`. It reads the frozen base
without replacing it. Its single Mac sample is not evidence for phone memory,
phone signing latency or camera reliability.
