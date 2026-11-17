# Private Vizor Companion Integration Contract

Vizor companion implementation lives in the complete private repository [chainapsis/vizor-wallet-offline-companion](https://github.com/chainapsis/vizor-wallet-offline-companion). It retains the original source history and all companion changes. Work directly in this repository and commit normal verifiable units. Patch injection is no longer a source delivery or reproduction step.

The companion implements independent account admission, owned UR sessions, atomic account/binding storage, Flutter onboarding/bootstrap recovery, an isolated iOS import/restart lane and native ordinary signing with atomic checkpoint, owned submission, observation-only restart recovery and transactional result acknowledgement. The recorded ordinary native verification scope is `native-ordinary-durable-submission-and-original-pczt-verification`; current shared-spend source, native and application acceptance are separate gates below. Dedicated desktop/mobile transaction routes, lifecycle drain and durable result adoption are implemented. Actual ordinary two-app software execution has passed with an Android signer/iOS companion, two separate iOS apps and an iOS signer/Android companion. Dedicated multiple-recipient and independent-batch Android-signer/iOS-companion software lanes also pass at their recorded revisions. TEX application acceptance, audit closure, release and physical acceptance remain outstanding. Ordinary signing and basic wallet tasks take priority; TEX is a later extension.

## Current released-product identity

[The current product record](../integration/vizor/CURRENT_PAIRING.md) names
Companion 4016, its actual product/SDK source pins and the current Vault release.
It distinguishes recorded user/device checks from fresh software verification.
The schema-3 `pairing.toml` and catalogs below remain frozen historical replay
authorities, not current-product source or installation claims. No old checkpoint
is relabelled and no verifier input is changed by the new product record.

## Current account contract

The current account QR and TEX extension contain no capability field. Vault
feature entry points, OT discovery and issuance do not inspect feature bits.
The Companion retains signer-kind/account-zero/network and exact identity
binding checks; Vault refuses unsupported or disabled requests before review
and signs nothing. See [the exact current codec](CORE_TRANSACTION_CONTRACT.md).
Earlier revision-bound checkpoints below retain their historical evidence and
do not authorize decoding their old capability-bearing account layouts.

If current binding metadata is invalid or unavailable, offer an explicit
same-account reconnect. Replace only pairing data, preserving the account UUID,
UFVK, birthday, addresses, settings, history and balance. Never require account
deletion or reimport, and never derive a current binding by converting an old
account QR. No capability columns, accepted masks, feature constraints,
compatibility parser or migration belongs to the current contract.

## Source storage and confidentiality

The designated writable checkout is `/Users/rowan/keplr-workspace/vizor-companion-android-device`, backed by the complete private repository at `/Users/rowan/keplr-workspace/vizor-wallet-offline-local`. Its active `rowan/` branch changes with the assigned task; confirm its current owner and branch before writing. The historical schema-3 manifest retains `rowan/offline-core-integration` and pins the exact source commit/tree for its dated verification. The checkout's only remote is `https://github.com/chainapsis/vizor-wallet-offline-companion.git`. The private repository is the durable full-source record. The PoC keeps protocol specifications, independent canonical validation/fixtures and `integration/vizor/pairing.toml`; it does not carry a parallel patch series or development mirror. Strict source verification uses a disposable standalone checkout with its own complete Git objects, only the private origin and the installed tracked guard; a linked development worktree does not satisfy that ownership check.

After a fresh clone, install the companion's local push guard:

```bash
python3 scripts/install-private-companion-guard.py
```

The guard checks the exact destination, current GitHub PRIVATE visibility and a `rowan/` branch, rejecting `main`, tags, deletion and non-fast-forward updates. It prevents ordinary accidental pushes; a person who deliberately changes local Git configuration or bypasses hooks can bypass it. Verify visibility and ordinary ancestry again before batched private delivery. The inherited scheduled GitHub Actions workflow is disabled in the new private copy; development delivery does not authorize a release or deployment.

`/Users/rowan/keplr-workspace/vizor-wallet` and public `chainapsis/vizor-wallet`, including local/remote `main`, remain read-only. Do not add the public upstream as a push destination or expose integration through public branches, PRs, patches or artifacts. A private copy must be verified as private; its name is not evidence of visibility. Never commit real wallet data, environment files, production secrets, signing keys or provisioning assets.

## Paired full-source verification

The strict schema-3 `pairing.toml` pins the private repository and branch, exact companion commit/tree, original source-history base, exact canonical PoC commit/tree, generated validation-snapshot provenance hash and fixed test command lists. The historical ordinary vector hash remains a separate vector-compatibility check, not SDK identity. Unknown fields and older schemas are rejected. Python 3.9/3.10 use the bounded flat TOML parser; Python 3.11+ use `tomllib`. See [the integration runner contract](../integration/vizor/README.md).

The verifier runs directly against the clean, committed private companion checkout. It never applies patches, changes its refs or source, or reads/writes the original public checkout. Before and after testing it verifies the exact commit/tree, preserved source-history ancestry, sole private fetch/push URL, development branch, owned Git objects and installed guard. Dirty source, unexpected remotes, shared objects, symlinks or guard tampering fail. A separate remote-free assembly pins the canonical PoC; only this independent PoC source is copied for testing.

### Canonical native catalog checkpoint — 2026-10-17 UTC

The private canonical branch and schema-3 manifest now pin Companion
`1081cbd2ee9d3c5ee142e9b5ee5b580d9f1ba754` / tree
`04a987905a911522622d9beb8bc6ea13ecf6140e`. At pairing/verifier source
`7e0b97eb7c48304f8f54fb637f7c7c1ba516058c`, the complete strict lane passes
859 normal executions, seven resource executions and two compile-failure docs,
with zero failed/ignored tests and all 31 checks passing. Independent receipt
review verifies the exact catalogs, log/tool/resource hashes, preserved sources
and independent complete private checkout.

Only the Companion revision and tree change in the manifest. Canonical SDK
`e6a8719`, generated snapshot, immutable native inventory, fixed commands and
resource hashes stay unchanged. The inventory's embedded `31dbf2e2` revision is
its original listing provenance; it is distinct from this new execution at
`1081cbd2`. Cargo caches are reused with identity and lease checks, so this is
not clean-cache or reproducibility evidence. Earlier app executions keep their
recorded revisions. Current app/fault, full audit, formatting/Clippy, physical
and signed-distribution acceptance remain separate.

### Complete native catalog checkpoint — 2026-10-16 UTC

Verifier/pairing source `081b45063405ce744d8b4b305195b7d5aded5490` passes the
complete strict lane at Companion `31dbf2e2c1c76da6b0a57abc570ff129de8d9d17`
/ tree `54221ff1a59b93d8d61a71d9cf431f4569560957` and canonical SDK
`e6a8719d7ff8e59254a49f4e22875c469659cbe7`: 859 normal executions, seven
resource-backed executions and two compile-failure docs, with no ignored tests.
All 32 commands and their before/after source bindings pass. The unchanged
catalog retains exactly three manually coordinated app-fixture exclusions;
resource cases execute separately with verified canonical parameters and the
frozen producer/response inputs.

The three changed Companion paths since the actual `87a73ead` app runs are
test-only, including a guarded re-export. The Mainnet/Testnet internal Sapling
fixture retains public refusal and exact cleanup before exercising positive
wallet accounting. Product admission remains unchanged. Source equivalence
preserves the attribution of earlier apps; it is not a fresh app or reproducible
binary result. Strict fmt and all-target Clippy remain failed, separately from
this passing native lane. Physical and signed-distribution acceptance remain
open. See [PRODUCT_ACCEPTANCE.md](PRODUCT_ACCEPTANCE.md) for the exact limits.

### Reverse core app checkpoint — 2026-10-17 UTC

Vault `1241acec` and PRIVATE Companion test candidate `1081cbd2` have
independently accepted iOS-signer/Android-Vizor evidence for ordinary, self,
actual Max, four internal changes, and Immediate with three and seventeen
Orchard inputs. Five app runs finish normally. Ordinary's completed app results
are separately recovered after a host output-observation error; its original
harness remains failed. Every completed flow verifies displayed request/response
pixels, the original-PCZT signature set, fresh proof/checkpoint, one loopback
submission, history/ACK, empty outbox and both Homes.

The candidate changes only three Android capture-test files; all other 3,955
tracked leaf records match `31dbf2e2`. Native catalog and fixture execution retain
that earlier revision. Candidate publication is limited to the private
`rowan/offline-capture-surface-lifecycle` branch; the canonical paired branch and
manifest remain at `31dbf2e2`, and SDK `e6a8719` is unchanged. Synthetic execution
does not close physical, distribution, audit or existing formatting/Clippy gates.
See [PRODUCT_ACCEPTANCE.md](PRODUCT_ACCEPTANCE.md) for exact source identities
and the distinct ordinary recovery and 104-part host-capture boundaries.

### Android core app checkpoint — 2026-10-16 UTC

Six fresh Android-signer/iOS-Vizor cases pass at Companion
`31dbf2e2c1c76da6b0a57abc570ff129de8d9d17` and canonical SDK `e6a8719`:
ordinary, self, actual native Max over three notes, four internal changes, and
Immediate migration with three and seventeen Orchard inputs. Ordinary/self/Max
execute at Vault `ab188c6`; four-change and both Immediate cases execute at
`2186733`. Only excluded Android test sources differ, and the application APK
is byte-identical across those two Vault revisions.

Every case imports the displayed account QR, cold-restarts the same connected
account, retains the actual native producer plan, independently decodes displayed
request/response pixels, verifies the complete signature set against the original
PCZT and finishes fresh proof, checkpoint, one loopback submission, native history,
result ACK, empty outbox and both Homes. Each has an independent receipt review.
The four owned change cards each require full-address expansion inside the review
scroll viewport and collapse before the next card. The successful retry preserves
the initial pre-sign test failure and the existing Companion data identity.

These are synthetic custody/authentication, injected-camera and loopback software
results. They do not replace physical measurements, complete either platform's
matrix or change the separate strict-formatting/Clippy and distribution gates.
See [PRODUCT_ACCEPTANCE.md](PRODUCT_ACCEPTANCE.md) for exact scope and sources.

### Standalone Sapling source and app checkpoint — 2026-10-16 UTC

This is historical evidence for a route that the current Vault contract has
removed. Current builds reject every Sapling spend or output before review.

Companion `87a73ead47a9f9cb7d6b251994eebf18e7ec9317` admits standalone
Sapling addresses through normal Mainnet and Testnet ordinary address entry.
The native owner still requires the correct paired capability, immutable account
view context, verified canonical public parameters and supported transaction
shape. Neither the viewing context nor cached proving files grant another route.
Sapling spends and owned-internal Sapling recipients through the public ordinary
route remain refused. Internal producer fixtures do not establish product
admission.

At that Companion and Vault `df7d688b7c6914e8545289137f9ef17df977bf42`, fresh
Android-signer/iOS-Vizor and two-iOS app runs pass with actual account connection,
cold restart, mobile composition, independently decoded displayed request and
response pixels, complete original-PCZT signature verification, fresh proving,
checkpoint, one loopback submission, native history, result ACK, empty outbox and
both Homes. The canonical SDK remains
`e6a8719d7ff8e59254a49f4e22875c469659cbe7`. These selected synthetic app
results retain their actual source revisions; a later test-only fixture repair
does not turn them into fresh app executions. The later complete native
execution is recorded separately above. Current quality,
full paired-platform, physical and signed-distribution gates are separate.
See [PRODUCT_ACCEPTANCE.md](PRODUCT_ACCEPTANCE.md) for substitutions and limits.

### Source and host checkpoint — 2026-10-16

The committed [schema-3 manifest](../integration/vizor/pairing.toml) and exact native
catalog are the current source authority. A later manifest revision does not
inherit any execution result below without its own exact source attribution.

At this dated checkpoint, Companion
`f067b4bbdfcf18e0143a6683a36aefa28ea64586` / tree
`db8488cd23df31a370a35f980b5082cf3f64dc08` paired with canonical SDK
`e6a8719d7ff8e59254a49f4e22875c469659cbe7`. The exact catalog contained
**857 normal executions plus six explicit resource-backed executions**, with two
additional one-use compile-failure doc tests. The complete strict native lane
passed at Companion `8f540e201cd923f026fb27f238edbcd7dd34c217` and that
canonical SDK. The `f067b4bb` source had the same Rust subtree
`2d0f4f2e898ac1c70be3c1c51af8d46aeda78747`; this was source-equivalence
evidence, not a fresh native execution at `f067b4bb`.

The exact fully qualified catalog covered canonical protocol/core/host, Companion
ordinary/shared-spend owners and Immediate producers, adjacent
Keystone/key/voting/Gift Card/sync/PCZT/send/outbox/mined-recovery behavior, and
both vendored SDK packages. The canonical host command included its normally
ignored proof/parameter cases. The six separate Companion resource commands
executed with canonical public Sapling files; one also repeated a normal producer
case, so execution counts were not unique test counts. The Unix catalog excluded
only the three externally coordinated fixture services plus the separately
executed ignored resource cases; the frozen producer roundtrip additionally
consumed an independently accepted native app response. Default selectors
excluded only the named resource cases executed separately and the manual
app-fixture services. Unknown exclusions, missing/extra/duplicate cases, failures
and skips could not pass. Both public account vectors regenerated byte for byte
against canonical envelopes and the private Companion copy.

The `f067b4bb` combined Dart handoff recorded 200 normal tests, 181 mobile tests
and zero analyzer findings. Native or Dart acceptance did not establish paired
application acceptance, a positive public Sapling-recipient route, physical
camera/custody acceptance or named-chain confirmation. Later paired iOS app
checkpoints and their exact source pins are recorded in
[PRODUCT_ACCEPTANCE.md](PRODUCT_ACCEPTANCE.md). The complete paired-platform
matrix and physical acceptance remain open. Historical ordinary execution at Vault
`68f187f` / Companion `6ca70af945ad` and self/Max execution at Vault `02ddaab` /
Companion `2318d7a0e` retain only their recorded revisions, synthetic
substitutions and case scope.

The companion vendors canonical validation/protocol sources and public vectors
required by those sources at the paired PoC revision. `PROVENANCE.json` records
every original/output hash and the only permitted transform: expanding five
workspace package fields in two manifests. Immutable Git objects and exact
inventory/bytes remain checked before and after execution. The wallet
root/workspace/resolver, root-only default member, unconditional local SDK
production dependencies and pinned crates.io PCZT version/checksum remain
required. Production declarations disable default features and request no SDK
features. Root feature forwarding cannot enable privileged SDK behavior.

Raw Cargo metadata is preserved without filtering. It may merge the existing
same-path `seal-core` dev dependency with `native-vault`, used by the test-only
native responder. That declaration does not authorize privileged production
features. The verifier crosschecks raw normal/build tree output against raw
compiler-artifact JSON from one successful normal host `cargo check --lib`.
The root and both SDK libraries must have the exact metadata package, manifest
and library target identities, non-test profiles and matching feature lists;
production SDK artifacts cannot enable `native-vault` or `test-authorization`.
The fixture-only host/mobile packages remain excluded. Normal/build tree lines
may show different feature sets for the same transitive package in separate
resolver contexts. Preserve those observations rather than unifying them; root
and SDK observations must still match their exact attested compiler features.
The tree supports the check; it is not by itself proof of the exact compilation. Existing online
proof/finalization features remain separate from this SDK boundary.

The production context binds source/manifest/lock/provenance before and after
the check, exact commands, exit results, executable hashes, pinned compiler,
host target, configuration and relevant build environment. Missing, stale,
malformed, test-profile or contradictory evidence fails. Cargo-generated
hardlinked artifacts are read stably inside the selected target and copied
into the evidence directory, with hashes and file observations. Later target
reuse does not alter those preserved bytes. Source and raw evidence inputs
retain their single-link, non-symlink rules. This context establishes only the
recorded successful normal host compilation, not tests, linked-library runtime,
Flutter/app acceptance, attribution or distribution acceptance.

Atomic receipts record the full-source model, exact companion/PoC revisions and trees, manifest/verifier/compiler hashes, commands, actual required test names and hashed logs, independently regenerated vectors, source preservation and guards. Cargo metadata, normal/build tree and compiler JSON stdout each have separate diagnostic stderr files and hashes. The strict caller collects the production prelude in its own pinned context without changing the frozen native test catalog; its receipts include the additional tree and normal-library check commands. Compiler/configuration drift and source or manifest mutation fail the run. Records remain in ignored `artifacts/`; ignored goal/review notes are never verification inputs.

Default runs use new build targets. Explicit `--reuse-cache` records use of private ignored caches and is not a source-only rebuild claim. Cargo offline dependency resolution is not an OS process network sandbox. Flutter/app lanes run separately. A native pass establishes bounded owner/review/QR/proof/checkpoint/submission/reconciliation/ACK behavior. Application lifecycle wiring has focused tests and all three ordinary two-app lanes pass separately. TEX application acceptance, audit closure, release and physical acceptance require additional evidence. Synthetic RPC and stored scan observations do not establish named-chain submission or confirmation.

## Two-app ordinary software boundary

`scripts/two-app-android-signer-e2e.py` drives the Android signer and a separate
task-owned iOS companion simulator. `scripts/two-app-ios-e2e.py` targets two
separate iOS simulators. Distinct devices keep foreground switching from
cancelling an active request. Both runners provision only a public synthetic
wallet and loopback test chain; they never load production wallet data.

Both ordinary two-app lanes pass native proposal, immutable review,
fresh protected retrieval and signing, original-PCZT signature verification,
real proof/final transaction construction, one captured RPC submission,
account-scoped history adoption, transient owner retirement and durable ACK.
The signer hides its response QR and returns to locked Home. A captured
request-screen QR frame must belong to the native displayed request cycle;
the complete decoded cycle enters an excluded test camera adapter. The
actual response screenshot is independently decoded and supplied to the
companion's native scanner. Sensor acquisition and complete request-cycle
pixel decoding are not established.

`verify-response-transport` checks the fresh native CBOR against decoded
response frames. Production companion verification against its original PCZT
establishes signature authority; transport equality alone does not. The
frozen-vector `verify-response-frames` command retains its separate original
fixture verification and is not substituted for dynamic companion requests.

Receipts retain exact source input, installed artifact and screenshot hashes,
native request/response bindings, the actual transmitted transaction and
process results in ignored artifacts. Receipts identify the tested revisions;
later focused fixes require their own boundary checks. Synthetic custody, injected camera
frames, debug test artifacts and an accepting loopback RPC do not establish
physical authentication, supported radios/cameras, named-chain confirmation,
release custody or distribution acceptance.

## Expanded two-app software boundary

[Product acceptance](PRODUCT_ACCEPTANCE.md) records each exact paired revision.
Multiple-recipient signing binds one immutable four-recipient transaction;
independent-batch signing additionally binds three ordered raw originals and
rejects their substitution. Both runners independently decode the complete
request/response image cycles and verify exact signature maps, reconstructed
request bytes, effects, proofs and extracted transactions before submission.
The independent controller adopts all child history before one parent ACK;
one native transaction clears children, parent membership and retained locks.
These expanded runs use synthetic custody, injected decoded input, Debug
artifacts and loopback RPC. They do not establish expanded process restart,
sensor acquisition, real OS authentication, runtime network isolation,
named-chain confirmation, release or physical acceptance.

## Response receipt and proof lifetime

A complete canonical response returns `received` with zero remaining fragment
counters. This confirms response reassembly; it does not assert valid signatures,
proof completion or submission. One native worker retains the original request,
input reservation and immutable review while independently verifying signatures
and generating proofs. Exchange expiry cannot discard already admitted work.
Close, revocation, failure and panic preserve exact-owner drain before release.
The UI retires its scanner and may tell the signer to hide its response as soon
as receipt is observed; no user acknowledgement gates native proof or submission.
Successful verification starts a separate fixed 120-second checkpoint window.
Retries do not refresh either phase, and committed durable work does not expire
with its former transient owner. App navigation/disposal must retain the accepted
lifecycle lease through checkpoint, submission, result adoption and ACK.

The paired account grants no Sapling route. The native owner rejects every
Sapling spend or output, including zero-value and dummy outputs, before review.
Historical standalone-Sapling checkpoints above retain only their recorded
source revisions and do not describe the current product contract. Unsupported
funding and operation routes remain refused. Internal producer proof coverage
does not establish another exposed user flow or physical acceptance.

## Durable ordinary checkpoint

Only the native ordinary operation UUID enters checkpoint admission. The native
owner supplies the original verified PCZT, matching signatures, proposal input
owner, network, account and verified account commitment. No app-facing family,
payload or account selector grants signing or submission authority.

The wallet writer serializes checkpoint against cancellation and account
mutation. The exact proposal-time database identity is checked before raw
existing-only SQLite open, again before WAL/configuration, and at final native
admission. One transaction inserts the signed operation and transfers the input
reservation from session to durable signed ownership. SQL insertion, ownership
transfer and COMMIT failures roll back together and retain the same verified
material for retry within its fixed post-proof checkpoint deadline. Expiry, clock
rollback, revocation or shutdown at final admission prevents commit.

The shared signed-operation table distinguishes fixed Ledger and Offline signer
families. Existing Ledger queries, broadcast, ACK and outcome/failure mutations
cannot adopt Offline rows. Both deployed fourteen-column Ledger schemas migrate
by explicit column copy with Ledger defaults and unchanged payload/result bytes.
An Offline row requires ordinary send semantics, no external reference, and
32-byte native account/transaction bindings. Operation IDs remain unique across
families within each network.

After commit, transient close never unlocks durable inputs. Repeating a live
token resolves the current durable metadata, including after the original signing
deadline. Read-only restart recovery re-derives the authoritative account binding;
it does not require the lost process owner or create a new signing authorization.
Account deletion independently refuses both signed-pending and result-pending
Offline rows before library deletion within the same transaction.

The checkpoint feeds the dedicated native submission owner described below.
Dedicated application routes and reset/account-switch/navigation/background
drains own accepted submission through durable result adoption and ACK. Native
close is idempotent after retirement and does not affect a replacement owner;
an exact active owner with the wrong profile is rejected. Post-ACK account
refresh remains owned through route disposal. Unsupported ordinary recipient
forms reject in the composer and confirmation path before native preparation.

## Native ordinary submission and result acknowledgement

Submission loads one fixed-family Offline row from the authoritative account and
revalidates its ordinary profile, original effect, full signatures/proof, expiry
and result transaction ID before installing a worker or returning a cached final.
The real signature is removed only from a temporary unsigned review view; the
unchanged stored proof/signature copies still pass the shared cryptographic
verifier. No caller supplies a replacement payload or grants a generic broadcast.

The process lease binds the held database file identity, network, account,
operation UUID and generation. Path aliases share a lease; a copied database has
an independent owner even when it contains the same UUID. A same-path file
replacement cannot adopt, acknowledge or delete an existing task. Caller-future
cancellation drops only a listener, and duplicate listeners share the accepted
worker. A failed or panicked worker retains a tombstone until explicit recovery
matches its immutable native bindings and durable state.

| Native state | Existing outbox representation | Permitted next action |
| --- | --- | --- |
| Ready to submit | `signed_pending_broadcast`, no status or `retryable_error` | Submit the existing payload; reconciliation reads without changing it |
| Reconciliation required | `result_pending_ack` with `submission_pending`, `broadcast_unknown` or `broadcasted_storage_failed` | Observe the existing effect; no second submission or ACK |
| Final | `result_pending_ack` with `broadcasted`, `expired` or `rejected` | Replay the cached result and explicitly ACK after app adoption |

The persisted state/family CHECK constraints remain unchanged. An immutable
schema fixture from the preceding companion revision verifies checkpoint and
submission without rebuilding the table or changing existing Ledger rows.
Existing Ledger clean sends retain their immediate cleanup behavior; Offline
successful results remain durable until explicitly acknowledged.

Immediately before transport, one SQLite transaction verifies the exact signed
sidecar and authoritative original input lock and commits `submission_pending`.
Only then may the worker send the validated transaction. Every post-await read
and writable reopen rechecks the captured file/account binding; writes use an
existing-only bound opener. Route failure before intent remains retryable.
Transport ambiguity or post-submit storage failure preserves a reconciliation
obligation. Accepted work continues through shutdown while new admission closes.

Recovery has no RPC or resubmission path. Exact current mined evidence requires
full parsing and the original transaction ID, allowing randomized binding
signature bytes. Malformed/missing mined payloads and historical mining awaiting
a rescan cannot establish completion. Expiry requires a fully scanned wallet
strictly past the last valid block and a consistent chain height; an advanced
network tip alone is insufficient. Incomplete unmined raw evidence stays pending.

ACK revalidates the account, signed original and final result. In one transaction
it deletes only the exact Offline outbox row, derives the input from the validated
nullifier and authoritative account, checks the sidecar's owner/operation/phase/
expiry/retain/input and unlocks only that input for its owner. The SDK may already
have removed that lock when storing the exact spend. A missing sidecar requires
independent mined or fully scanned expiry evidence. Extra/mismatched rows,
unexpected ephemeral reservations, failed unlock/delete counts or COMMIT errors
roll back the outbox and lock mutations together. An exact repeat after committed
ACK returns `Absent`; no extra permanent acknowledgement history is stored.

Nineteen native submission cases cover actual synthetic SQLite/PCZT proofs and
loopback RPC, dropped/duplicate listeners, pre/post-intent and lost-final faults,
new-process recovery, corrupted admission/final data, the frozen schema, copied
files/path aliases, replacement/missing-file cutpoints, strict ACK ownership and
rollback, mined payload/rescan guards, fully scanned expiry and shutdown. These
are native component checks. The dedicated application path below has separate
controller, widget and lifecycle evidence; these native checks alone do not
establish application transaction execution.
The held identity and process writer protect app-owned mutation boundaries, not
a hostile OS replacing descriptors or controlling the process.

## Account and protocol boundary

The integration base is `857c047c6bb7de47f41025e7b8f47ab950b73bb4`. Account storage, native ordinary ownership and the dedicated application path enforce the following contract. Ordinary two-app software execution passes separately; expanded application and physical acceptance remain outstanding:

- PoC `AccountExport` carries network, account index, seed fingerprint, UFVK and account commitment, plus optional informational Mainnet wallet-start key 22. This hint is outside account identity/hash. Vizor confirms the supplied block-height number or asks for manual input when absent; host input cannot expand signer capabilities.
- Dart/Rust signer kinds distinguish Keystone, Ledger, Offline and unavailable. Offline uses the distinct key source `vizor.hardware.offline.v1`. An explicit unknown source remains hardware/unavailable; only an absent native source identifies software. Legacy backfill accepts only Keystone/Ledger and never overwrites an explicit source.
- Persist the canonical current account envelope and commitment with the account in one Rust DB transaction. Recompute the commitment from authoritative DB network/index/UFVK during bootstrap; missing or inconsistent metadata leaves that account unavailable. Deletion removes the metadata in the account's deletion transaction. Secure-store UI metadata cannot widen signer capabilities.
- Desktop/mobile ordinary send uses a distinct offline-signer payload and lifecycle. It does not reuse Keystone's incompatible application wire format.
- Match request ID, account commitment, request digest, review binding, exact action set and signature locations to the original pending PCZT. Verify every signature against that PCZT's actual sighash and keys before applying it. Do not trust response hashes or indexes as proof by themselves.
- Keep proposal ownership through proof/finalization, submission and durable result persistence. Cancellation and late responses must not affect another proposal. Clearly distinguish signing completion from submission and confirmation.

The frozen initial product slice is the ordinary Ironwood reference in [G1_REFERENCE.md](G1_REFERENCE.md). The integrated shared single-transaction route additionally admits the exact core shapes in [CORE_TRANSACTION_CONTRACT.md](CORE_TRANSACTION_CONTRACT.md), including self, true Max and Immediate migration, only after profile-specific native/account/network admission. Independent batches, linked TEX, swaps, payment-link batches, voting and Private scheduled migration require separate support and verification before exposure. Both companion and signer enforce the admitted slice. Vizor retains sync, RPC, proving, finalization and broadcast; the signer retains only bounded QR exchange, local validation, review and authorized signing.

The decoder checks the exact current seven-element canonical v1 account array,
real network-specific UFVK decoding/re-encoding and independently recomputed
commitment. No capability word is parsed or stored. The fingerprint is untrusted
derivation metadata outside the account commitment; neither the commitment nor
QR framing authenticates a peer. No birthday is inferred when key 22 is absent; a present hint is user-confirmed import metadata.

The current kind-9 Connect payload is exactly
`[1, 9, nested_kind_1_bytes]`. Its nested account export carries the canonical
Orchard-plus-P2PKH ZIP-316 UFVK and commitment. Vizor derives and tracks public
receiving, change and refund addresses from that UFVK on the same account row.
It rejects the unshipped four-element Sapling-context and five-element
transparent-context drafts and provides no compatibility or in-place migration
for either. Standalone kind-1 export and kind-6 linked-TEX extension wire
shapes remain unchanged.

The Vault rejects every transaction containing a Sapling spend or output,
including zero-value and dummy outputs, before review. Vizor must ask the
recipient for a Unified Address or transparent address and must not construct
an internal Sapling-change route.

An owned scan is terminal after completion, error or cancellation. Its original 120-second monotonic lifetime includes the wait before the first frame. It validates the canonical `ur:bytes` wrapper and fountain metadata before fountain ingestion, rejects conflicting primary fragments and mixed sessions, and bounds account envelopes to 1,536 bytes, UFVKs to 1,024 bytes, frames to 4,096 bytes, source parts to 128, sequences to 1,024, unique fragments to 256, attempts to 512 and cumulative input to 512 KiB. Errors and diagnostics exclude the viewing key, fingerprint and account commitment. These software limits have no physical-camera measurement claim.

## Authoritative account storage and operation gates

The native scan API owns a random UUID and Rust `Instant` from open through completion. Dart cannot supply the clock. Cancellation closes only the matching owner; stale calls cannot retire a replacement. A completed payload is re-decoded and admitted again by the dedicated import API. Generic hardware import cannot assign Offline or unavailable identity.

The feature-owned Flutter controller serializes native open/retirement and accepts one receive at a time with no frame backlog. It bounds decoded strings before native ingress, deduplicates camera frames, and retains at most 256 frames and 512 KiB. Its UI timer can only shorten the native lifetime. Completion copies a bounded canonical draft with its exact network; late results, network replacement and disposal cannot publish an old draft. Disposal clears draft/listeners/frame bookkeeping. A process-lifetime retirement queue retains an ambiguous exact owner and retries it before another controller opens; retirement snapshots cannot await their own pending open. These controller tests use injected native results. Dedicated camera, route and lifecycle call sites use this owner; the global Keystone decoder is not involved.

## Account-scanning onboarding

The hardware picker offers a distinct Vizor Vault/Offline signer for the selected supported network. Desktop and mobile use dedicated scan and birthday routes with one immutable canonical draft; its account-zero binding must match that network and needs no account-selection step. Desktop reuses the shared wallet-birthday component and mobile delegates the same selection to its existing height/date interface. The companion never requests a mnemonic from the signer. First-wallet setup prepares credentials, imports the account and commits credentials in that order; an already configured wallet skips credential creation.

The feature owns its camera controller, decoded-frame subscription and retirement. The pinned scanner's initial forced stop drains its shared listener before automatic start; the native account scan opens only after that initialization succeeds. Backgrounding, cancellation, completion, network change and route departure stop admission immediately and await exact native/camera retirement. A pending camera start must drain before replacement. Uncertain platform stop/dispose remains a sticky failure; SDK state flags cannot stand in for a successful platform acknowledgement.

Navigation observes the pinned router's resolved parse without introducing asynchronous startup for ordinary routes. Each owned parse has a fresh generation; only its committed result may release the pending-navigation barrier. An invalid target returning to the same scan, an asynchronous downstream redirect, superseded parsing, and mobile imperative/system pops cannot restart scanning early or reuse an old camera's retirement receipt. A fresh scan invalidates all previous settlement callbacks. Network drift removes the canonical draft from downstream routes; import independently rechecks the scanned, stored and current RPC networks before account or journal mutation.

Scan errors expose fixed messages and a deliberate retry. The camera surface is removed after interruption; narrow layouts and enlarged text can scroll to the error and retry action. Camera widgets, route tests and setup tests use injected public frames, platform-channel acknowledgements and recording account/security adapters. They verify UI and ownership composition. Actual native import through Flutter requires the separate app lane below; neither lane establishes physical camera acquisition or an end-to-end companion transaction.

## Isolated iOS app import and process restart

The separate companion app lane requires a booted, task-owned iOS Simulator with no existing companion installation. It uses public synthetic account material and the actual native scan/import API, wallet database, account/security providers and mobile credential/unlock screens. A narrow test router and Home, decoded-frame camera input, inert sync and disabled remote birthday metadata keep its scope explicit. Unrelated native background startup is omitted only in the guarded test build.

An exact Debug/Simulator Swift compilation condition, fixed companion bundle identity and fresh sixteen-character lowercase hexadecimal namespace must agree with the Dart build settings. Native bootstrap validates these inputs before any Keychain access. Fresh-install cleanup and accessibility migration use only the isolated service allowlist; ordinary wallet, biometric, migration and outbox services are excluded. The app rechecks the native service identity before initializing secure storage. Release and physical builds cannot activate the native test scope. Pure native and Dart tests reject malformed namespaces, mismatched bundles and invalid networks.

Prepare imports the canonical account through production mobile routes and configures a synthetic six-digit passcode. A separate app process must begin locked and recover the same UUID, canonical address, birthday, database and verified binding after actual passcode unlock. The runner prevents Flutter's default uninstall between phases, requires distinct process IDs and validates exact receipts tied to the owned Simulator, namespace and source tree. No mnemonic is imported. Offline transaction routes remain unavailable.

After verification, the app clears the exact test Keychain namespace and owned database. The runner proves phase exit, removes only its own installation and retains the Simulator. Scoped failure cleanup never changes the original failed result. The receipt records source, fixture, compiler/build-setting and log hashes, and limits network observations to the Dart HTTP-client tripwire and accepted connections at the configured loopback RPC listener. It does not establish an OS network sandbox, full normal startup/Home, hardware custody, real authentication, camera sensor exchange or transaction execution. The repeatable command and resource-record contract are in [the integration runner README](../integration/vizor/README.md).

## Authoritative import

An admitted Vault account is account zero with a supported network and a verified current account binding. Its birthday must be between 1 and `u32::MAX`; it is supplied separately because AccountExport v1 has none. Account, initial receive address and `ext_vizor_offline_accounts` binding are written in one wallet extension transaction. Metadata insert or account deletion failure rolls back all account-scoped changes. No mnemonic is imported into the online companion.

Bootstrap reads native key source, index, UFVK and metadata from one SQLite snapshot and recomputes the commitment. It checks metadata type and length before allocating the commitment. Missing, malformed or mismatched metadata leaves Offline unavailable; an inspection error blocks startup. Stored Flutter UI metadata grants no capability. Interrupted import validates signer kind, index and verified binding before treating an existing account as recovered. Name, profile and order may be restored from the journal; birthday remains authoritative in the wallet DB, including existing legacy birthday normalization.

Generic transaction availability remains disabled for Offline accounts. Dedicated routes admit only a verified account-zero binding on the selected supported network and an explicitly supported profile. Advertising capability bits alone cannot activate a path. Generic Send, Swap/Pay, Gift Card funding, shielding, migration preparation and voting mutation/signature storage reject Offline/unavailable sources before proposal stores, secrets, provider intents, sidecar writes or new network work. Relevant native entries independently re-check the source. Existing signed migration outbox reconciliation and cleanup remain available.

Gift Card receipt spends from its isolated software card wallet; the recipient supplies an address and does not sign the card's spend. An Offline recipient therefore does not bypass the source guard and is not excluded from receipt. Tests use only public synthetic card material with no funds. Native tests keep the confirmed CardInput path gated when the source is relabeled Offline/unavailable; Flutter regression checks verify that an Offline recipient still reaches the isolated card source.

Ordinary Offline signing uses an operation/profile-specific availability policy. Changing a global Offline flag to available would also release unrelated Swap, Gift Card, voting and migration routes. Each expanded profile must pass its own schema, review, native-owner and independent-host acceptance before exposure.

## Ordinary companion application flow

The dedicated Rust/FRB API exposes proposal identifiers, immutable review,
bounded QR text and durable result metadata. Original PCZT, signatures, proofs,
private review bindings and spending secrets remain native. Errors expose fixed
codes and messages instead of internal database or transaction diagnostics.

Desktop and mobile ordinary send enter a dedicated review/request/response
screen. The request QR uses black square modules on white with a four-module
quiet zone. Camera callbacks are bounded, serialized and tied to the current
screen generation; background and navigation retire capture. Native timeouts
remain authoritative and cannot be renewed by a screen transition.
The existing generic fee and Max estimators continue to reject Offline sources.
The dedicated shared-spend Max path instead retains the authoritative production
Max proposal, fee and selected inputs through signing. That source/native path
is implemented, and a self/Max paired-app run has separate revision-bounded
software evidence. Current-source paired acceptance and physical acceptance
remain open; the legacy desktop ordinary route does not gain Max by implication.

A lifecycle lease begins before recovery or proposal creation. Exact checkpoint
publication transfers input ownership to the durable row; closing the transient
token afterward cannot release those inputs. Lost checkpoint replies recover
the exact operation before deciding whether to retry. Accepted submission,
application result adoption and ACK outlive route disposal. Unknown submission
results remain durable and recover through observation-only reconciliation.
Broadcasted adoption requires the exact account-scoped transaction in native
wallet history. The recovery host resumes saved work after unlock/restart and
never re-submits an ambiguous result.

Account changes quiesce transient work and drain accepted work. An unresolved
durable result defers a destructive mutation with a fixed recovery message,
instead of waiting indefinitely or deleting the row. Full reset holds the app
mutation gate from native wallet-wide readiness through deletion. Ordinary
lock/background does not invoke the irreversible process-shutdown gate.

Focused component and widget checks cover these paths. A test-only host fixture
can export a public synthetic spendable wallet and serve bounded loopback RPC;
it is excluded from production and does not itself establish an app round trip.
These component checks alone do not establish two-app execution; recorded app
lanes provide separate evidence. Camera acquisition, named-chain confirmation
and physical acceptance remain separate gates.

## Native ordinary request and original-PCZT verification

`wallet::offline::signing::PreparedOrdinaryRequest` reads the authoritative Offline source, derivation, UFVK and verified binding from one native SQLite snapshot. This historical ordinary path admits only the legacy account-zero Ironwood shape on the selected supported network; cap-7 shared requests use the shared validator and schema-2 review contract. The wallet retains the original PCZT, creates a CSPRNG request identifier and derives the complete review and its expected hash locally. Callers cannot supply that hash or replace the retained original.

The distinct Compact signer view preserves the FVK and preauthorized dummy spend required by independent validation. The private proposal owner stays in the original and is removed from exported bytes. Any remaining proprietary field in the global, transparent, Sapling, Orchard or Ironwood maps rejects export. The view and original must have identical transaction effects and actual shielded sighash after the original anchor is restored locally for comparison. The original must independently require exactly the reviewed real Ironwood signature location and randomized key. Keystone's batch redaction and wire decoder are not reused.

Response verification consumes the prepared request on success or error. It rechecks retained original bytes, canonical request, full review, private expected hash and original binding before decoding the bounded canonical response. Request/account/digest/review bindings and the exact signature set must match. The upstream signer verifies the signature against the same original randomized key and sighash before applying it. Only that verified result can invoke the existing online proof and extraction helpers; proven effects and extracted transaction identity must equal the original. The offline app still performs no proof generation or finalization.

Eleven native regressions cover frozen cross-implementation request/full-review/final identity, substituted response bindings or signatures/locations, mutated retained bytes, original-owner removal, unknown metadata rejection and authoritative DB source/binding. A fresh public synthetic note is scanned and selected with the production ordinary spend/fee/change policies, proposed as V6 and passed through the actual pinned PCZT builder, fresh synthetic signature, real proofs and extraction. The harness uses an explicit synthetic activation schedule and testnet address parameters; a separate regtest-address case remains rejected. Frozen PoC and vendored core/protocol tests run under their respective dependency graphs.

## Native ordinary proposal ownership

The dedicated native proposer accepts only the admitted single-recipient Ironwood/V6 profile, independently rechecks authoritative account/binding and preserves production input/fee/change policy. It marks proposal provenance and captures the database file identity/account under the wallet writer before persisting input locks. Generic proposal consumers cannot sign it. Native claim validates account/network/path/binding/profile/input references and atomically moves both the proposal and unlock capability into one operation, reusing the captured file identity. It never leaves a generic discard capability behind.

A CSPRNG operation token owns the immutable original/request/review, response reassembler and original 120-second monotonic lifetime. Repeated QR cycles and fresh callbacks cannot extend that lifetime. Complete response admission consumes the prepared request before asynchronous verification/proof work. Replay is busy; it cannot cancel the accepted worker. Aborted preparation wakes its owned network wait. Aborted response handling revokes publication while the actual blocking worker retains the lock until it drains. Late work must recheck the exact token, phase, deadline and current account/file binding before publication.

Cancellation releases only the exact ephemeral owner after accepted work drains. Cleanup failure retains a retryable tombstone and blocks replacement/deletion. Generic cleanup also checks proposal-time file identity before writable open/unlock; a same-account replacement at the same path cannot inherit the proposal. A lock tombstone remains authoritative even after generic discard removes the proposal. Native account deletion and shutdown inspect these owners. Full wallet reset, account switching, navigation and background use the application drains described above; complete app E2E remains required.

Sixteen native owner regressions use real SQLite and scanned public synthetic notes, the production proposer/PCZT builder, actual bounded QR exchange, independent signature checks, real proof/extraction, concurrent discard/claim, exact cancellation, original expiry/rollback, response replay, aborted asynchronous tasks, account/file replacement, cleanup faults and shutdown. Live expiry lookup cancellation uses only an owned loopback listener. Synthetic activation/chain-tip inputs do not establish named-chain submission.

Stored request/response/proven buffers and cached primary QR strings are zeroizing. QR encoding, decoded protocol objects and returned frames still create temporary ordinary-heap copies of recipient/amount/memo metadata; no spending secret is present. This residual belongs in the full privacy audit, and these tests do not claim complete allocator/caller erasure.

The native primitives grant no generic application availability. Global Offline operation gates remain closed; each admitted shared single-transaction profile applies its own exact lifecycle, account/network/profile and durable adoption/ACK policy. Independent batch, linked TEX, Private scheduled migration and other unadvertised profiles remain unavailable. Component evidence does not establish complete app execution.

The separate Flutter lane requires the pinned Flutter SDK and cached locked dependencies. Run `fvm flutter pub get --offline` and `fvm flutter analyze --no-pub`, then the account model/bootstrap/recovery, send, payment-link, migration, swap and voting regressions. Every mobile-targeted test invocation uses `--tags mobile --run-skipped --dart-define=VIZOR_FORM_FACTOR=mobile`. Source checks and widget tests do not establish camera, simulator app flows or physical acceptance.

## Required integration verification

The private companion must carry tests for:

1. Cross-implementation account/request/response vectors, canonical decoding, bounds, unsupported versions and capability rejection.
2. Account import, birthday selection, signer-kind persistence, bootstrap and exact desktop/mobile routing.
3. Valid response application to the original PCZT; wrong account/request/review, missing/extra/duplicate/invalid signatures and stale sessions rejected before submission.
4. Cancellation, timeout, account switching/deletion, proposal locking, late callbacks and durable result persistence at the real integration boundaries.
5. Adjacent software, Keystone and Ledger send paths using their existing contracts.
6. A physical release-build QR round trip and named test-chain submission with independent confirmation after custody, signing and distribution acceptance are available.

Synthetic adapter tests may progress before mobile custody. They do not establish physical camera usability, real account pairing, native authorization or test-chain acceptance. Integration changes remain private regardless of whether the software tests pass.


### Selected wallet-start handoff

Vault stores a restored unknown/month/height choice in its encrypted slot and
resolves selected Mainnet base-wallet months using its pinned offline table.
Created wallets use their saved creation month with the same table cap. Testnet
and passphrase contexts omit the hint. Native account display schema 2 reports
the actual optional key-22 height; local setup channel v2 is advisory and bound
to the exact selected session. These local schemas are not QR versions.

The approved consumer handoff says Vizor shows a received height in its existing
Block height input and lets the user confirm or move earlier. Vault's month is
not reconstructed there. Older QR decoders ignoring key 22 still require manual
selection. This unit does not import a Companion vendor pin, modify its FRB or
integration pairing authority, or claim new consumer/device acceptance; Claude
hands reviewed consumer commits across that boundary separately.
