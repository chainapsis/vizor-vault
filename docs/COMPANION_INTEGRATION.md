# Private Vizor Companion Integration Contract

This specification defines private source storage, reproduction and companion acceptance. The private bundle implements an independent bounded account-export decoder, native owned UR sessions, atomic account import and metadata storage, and Flutter account models, bootstrap and interrupted-import recovery. Unsupported transaction operations fail closed. Ten full-index patches include dedicated desktop/mobile account onboarding, an isolated iOS app import/restart lane and a native ordinary request/response primitive. Public interoperability vectors, a paired manifest, guarded local assemblies and an executable native verifier preserve the source. The native verifier scope is `ordinary-request-review-and-original-pczt-verification`; Flutter and app checks run separately. The ordinary native lane verifies immutable review, original-PCZT signatures, real proof and extraction. Application proposal ownership, submission and physical acceptance remain incomplete.

## Source storage and confidentiality

The durable integration delta belongs in this private PoC repository:

```text
integration/vizor/
  README.md
  pairing.toml
  patches/0001-*.patch
  patches/0002-*.patch
  patches/0003-*.patch
  patches/0004-*.patch
  patches/0005-*.patch
  patches/0006-*.patch
  patches/0007-*.patch
  patches/0008-*.patch
scripts/materialize-vizor-integration.py
scripts/test-vizor-materializer.py
scripts/verify-vizor-integration.sh
scripts/verify-vizor-integration.py
scripts/test-vizor-integration-verifier.py
scripts/verify-companion-validation-snapshot.py
scripts/test-companion-validation-snapshot.py
```

See `integration/vizor/README.md` for materialization, verification and the strict manifest schema.

The patch series contains both Vizor implementation and Vizor-side tests, exported from local commits with full indexes and binary patch support. It does not contain a copied Vizor checkout, build output, environment files, real wallet data or signing assets. Small synthetic fixture copies are permitted only with checks against the canonical PoC fixture hashes.

Development source lives at `/Users/rowan/keplr-workspace/vizor-wallet-offline-local` on `rowan/offline-companion`, in a standalone local Git checkout with **no network remote**, no object alternates and a deny-all pre-push hook. Reproduction uses a new guarded checkout for each run. A linked worktree of the existing Vizor clone inherits its public remote configuration and is therefore not the default for this integration. The assembled checkout is disposable; the private patch series is its durable backup.

Never modify or move local or remote `main` in `/Users/rowan/keplr-workspace/vizor-wallet`. Keep unrelated work intact. Do not push integration changes, patches, assembled source, test fixtures or review artifacts to a public repository or PR. Feature branches and draft PRs in a public repository remain public. Local commits are permitted within an authorized integration task. Any private remote delivery requires explicit authorization and a current visibility/access check. Repository visibility and access settings must not be changed as a workaround.

If sustained collaboration needs private assembled-source CI, shared review or full integration history, a separately authorized private mirror may replace the patch workflow. A fork of public upstream must not be assumed private. There is no new remote repository in the current delivery.

## Paired revision manifest

`pairing.toml` must identify:

- Manifest schema and protocol versions, and the upstream repository identity.
- Exact 40-character Vizor base commit, already available in the selected read-only local source.
- Exact 40-character PoC revision and the SHA-256 of its committed `fixtures/ordinary-send/manifest.json`.
- Ordered patch paths and SHA-256 hashes; patch paths must remain within the integration directory.
- Expected resulting Git tree hash after all patches.
- Required PoC and Vizor test commands, including the mobile form-factor define where applicable.

The materializer requires a new or empty destination outside the source checkout; it never reuses a populated checkout. Before creating the destination, it validates the strict manifest schema, ordered patch paths and hashes, full-index patch format, canonical upstream identity, exact locally available base object, PoC revision and committed canonical fixture hash. It does not perform network operations.

It initializes a standalone destination with no remote, disables inherited Git configuration, and installs and verifies a pinned deny-all `pre-push` hook before locally fetching the base object or applying confidential patches. It does not use object alternates, three-way patch recovery or manual repair. It aborts a failed patch series to the pinned base and accepts the result only when the checkout is clean and its tree exactly matches the manifest. A later mismatch or interruption can leave private material only in this already guarded, no-remote destination. The source checkout and user data remain unchanged. The guard prevents ordinary accidental pushes; it is not an adversarial boundary against a person who deliberately edits local Git configuration or bypasses hooks, so an assembled checkout must remain remote-free. Base upgrades are explicit changes to the manifest and patch series, followed by the complete integration test contract.

Materialization is distinct from integration verification. The command prints the manifest's explicit PoC and Vizor test commands but never executes them or claims their results.

The verifier assembles the exact pinned PoC and patched Vizor in a new private `artifacts/` directory. It executes the fixed Cargo metadata command, manifest's locked offline Cargo tests and pinned public vector generator, without shell evaluation. The contract requires 288 unit/integration tests: 20 PoC protocol, 22 host, 14 PoC core, 42 named companion, 26 Keystone, 46 account-key, 54 voting API, 8 voting-session, 22 Gift Card input, 14 vendored core and 20 vendored protocol tests. Both core copies additionally require their one-use authorization compile-failure doc test. No required case may fail or be skipped. A zero-test result cannot pass. Generated vectors must match both the pinned PoC and private Vizor copy byte for byte, and each envelope must match its original fixture.

The companion vendors the canonical validation/protocol sources and ordinary public vectors from the paired PoC revision. `PROVENANCE.json` records exact original/output hashes and the only permitted transform: expanding five workspace package fields in the two manifests. The verifier compares immutable Git objects, provenance, complete file inventory and bytes, rejects symlinks and special filesystem entries, and checks the actual Cargo graph. The graph must have the exact wallet root/workspace, root-only default member, direct unconditional feature-free dependencies, no privileged feature forwarding and one pinned PCZT Git source. Production must not activate `native-vault` or `test-authorization` or include the fixture-only host/mobile packages. An empty workspace-member `default` label is allowed only with an exactly empty definition. The online wallet's existing proof/finalization features are separate from the validation feature boundary. Source and graph evidence are checked again after execution; release attribution and distribution acceptance remain separate.

The receipt records the manifest, ordered patch hashes, observed PoC revision/tree, resulting Vizor tree, exact toolchain paths/versions/hashes, verifier source hashes, commands, test names and log hashes. Cargo metadata JSON stdout and diagnostic stderr are recorded and hashed separately. Checks reverify remote-free assemblies, their push guards, unchanged source state and bundle inputs. Unexpected Cargo configuration or a changed compiler executable fails verification. Reports are published atomically; failures and interruptions retain a failed or incomplete record.

The default uses new build directories. Explicit `--reuse-cache` uses only private ignored caches and records that choice; it is not source-only rebuild evidence. Cargo's offline dependency mode does not sandbox test/build process networking. Cargo searches ancestor workspaces, so the PoC excludes `artifacts` from its workspace; a metadata regression verifies that assembled Vizor retains its own workspace, lockfile, patch tables and profiles. See the [Cargo workspace reference](https://doc.rust-lang.org/cargo/reference/workspaces.html#the-members-and-exclude-fields).

Generated records stay in ignored `artifacts/`; source, tests, patch series and the manifest carry the repeatable contract in the private repository. Local-only goal and review notes are not reproduction inputs. Flutter regression checks run separately from this Cargo verifier. A bounded native pass does not establish Flutter onboarding, camera pairing, app proposal lifecycle, transaction submission, a complete audit or physical acceptance.

## Account and protocol boundary

The integration base is `857c047c6bb7de47f41025e7b8f47ab950b73bb4`. The account-storage slice and native ordinary primitive enforce the following contract; application transaction ownership and submission remain incomplete:

- PoC `AccountExport` carries network, account index, seed fingerprint, UFVK, capabilities and account commitment, but no birthday height. Vizor hardware account import requires a birthday. The initial pairing design reuses Vizor's birthday selection after account QR import; automatic birthday import requires an explicit protocol revision. Host input cannot expand signer capabilities.
- Dart/Rust signer kinds distinguish Keystone, Ledger, Offline and unavailable. Offline uses the distinct key source `vizor.hardware.offline.v1`. An explicit unknown source remains hardware/unavailable; only an absent native source identifies software. Legacy backfill accepts only Keystone/Ledger and never overwrites an explicit source.
- Persist advertised protocol/capabilities and commitment with the account in one Rust DB transaction. Recompute the commitment from authoritative DB network/index/UFVK during bootstrap; missing or inconsistent metadata leaves that account unavailable. Deletion removes the metadata in the account's deletion transaction. Secure-store UI metadata cannot widen signer capabilities.
- Desktop/mobile send and broadcast routes need an offline-signer payload and lifecycle. Reusing Keystone's screen structure is permissible; reusing its incompatible application wire format is not.
- Match request ID, account commitment, request digest, review binding, exact action set and signature locations to the original pending PCZT. Verify every signature against that PCZT's actual sighash and keys before applying it. Do not trust response hashes or indexes as proof by themselves.
- Keep proposal ownership through proof/finalization, submission and durable result persistence. Cancellation and late responses must not affect another proposal. Clearly distinguish signing completion from submission and confirmation.

The initial supported product slice is the reference ordinary Ironwood send described in [G1_REFERENCE.md](G1_REFERENCE.md). TEX flows, swaps, payment-link batches, voting and migrations require separate support and verification before exposure. Both companion and signer enforce the supported slice. Vizor retains sync, RPC, proving, finalization and broadcast; the signer retains only bounded QR exchange, local validation, review and authorized signing.

The decoder checks the exact canonical v1 account array, real network-specific UFVK decoding/re-encoding, known capabilities and independently recomputed commitment. Its separate local pairing policy admits only testnet/account zero with capability bits 3. The fingerprint is untrusted derivation metadata outside the account commitment; neither the commitment nor QR framing authenticates a peer. No birthday is inferred.

An owned scan is terminal after completion, error or cancellation. Its original 120-second monotonic lifetime includes the wait before the first frame. It validates the canonical `ur:bytes` wrapper and fountain metadata before fountain ingestion, rejects conflicting primary fragments and mixed sessions, and bounds account envelopes to 1,536 bytes, UFVKs to 1,024 bytes, frames to 4,096 bytes, source parts to 128, sequences to 1,024, unique fragments to 256, attempts to 512 and cumulative input to 512 KiB. Errors and diagnostics exclude the viewing key, fingerprint and account commitment. These software limits have no physical-camera measurement claim.

## Authoritative account storage and operation gates

The native scan API owns a random UUID and Rust `Instant` from open through completion. Dart cannot supply the clock. Cancellation closes only the matching owner; stale calls cannot retire a replacement. A completed payload is re-decoded and admitted again by the dedicated import API. Generic hardware import cannot assign Offline or unavailable identity.

The feature-owned Flutter controller serializes native open/retirement and accepts one receive at a time with no frame backlog. It bounds decoded strings before native ingress, deduplicates camera frames, and retains at most 256 frames and 512 KiB. Its UI timer can only shorten the native lifetime. Completion copies a bounded canonical draft with its exact network; late results, network replacement and disposal cannot publish an old draft. Disposal clears draft/listeners/frame bookkeeping. A process-lifetime retirement queue retains an ambiguous exact owner and retries it before another controller opens; retirement snapshots cannot await their own pending open. These controller tests use injected native results. Dedicated camera, route and lifecycle call sites use this owner; the global Keystone decoder is not involved.

## Account-scanning onboarding

The testnet hardware picker offers a distinct offline signer. Desktop and mobile use dedicated scan and birthday routes with one immutable canonical draft; account zero needs no account-selection step. Desktop reuses the shared wallet-birthday component and mobile delegates the same selection to its existing height/date interface. The companion never requests a mnemonic from the signer. First-wallet setup prepares credentials, imports the account and commits credentials in that order; an already configured wallet skips credential creation.

The feature owns its camera controller, decoded-frame subscription and retirement. The pinned scanner's initial forced stop drains its shared listener before automatic start; the native account scan opens only after that initialization succeeds. Backgrounding, cancellation, completion, network change and route departure stop admission immediately and await exact native/camera retirement. A pending camera start must drain before replacement. Uncertain platform stop/dispose remains a sticky failure; SDK state flags cannot stand in for a successful platform acknowledgement.

Navigation observes the pinned router's resolved parse without introducing asynchronous startup for ordinary routes. Each owned parse has a fresh generation; only its committed result may release the pending-navigation barrier. An invalid target returning to the same scan, an asynchronous downstream redirect, superseded parsing, and mobile imperative/system pops cannot restart scanning early or reuse an old camera's retirement receipt. A fresh scan invalidates all previous settlement callbacks. Network drift removes the canonical draft from downstream routes; import independently rechecks the scanned, stored and current RPC networks before account or journal mutation.

Scan errors expose fixed messages and a deliberate retry. The camera surface is removed after interruption; narrow layouts and enlarged text can scroll to the error and retry action. Camera widgets, route tests and setup tests use injected public frames, platform-channel acknowledgements and recording account/security adapters. They verify UI and ownership composition. Actual native import through Flutter requires the separate app lane below; neither lane establishes physical camera acquisition or an end-to-end companion transaction.

## Isolated iOS app import and process restart

The separate companion app lane requires a booted, task-owned iOS Simulator with no existing companion installation. It uses public synthetic account material and the actual native scan/import API, wallet database, account/security providers and mobile credential/unlock screens. A narrow test router and Home, decoded-frame camera input, inert sync and disabled remote birthday metadata keep its scope explicit. Unrelated native background startup is omitted only in the guarded test build.

An exact Debug/Simulator Swift compilation condition, fixed companion bundle identity and fresh sixteen-character lowercase hexadecimal namespace must agree with the Dart build settings. Native bootstrap validates these inputs before any Keychain access. Fresh-install cleanup and accessibility migration use only the isolated service allowlist; ordinary wallet, biometric, migration and outbox services are excluded. The app rechecks the native service identity before initializing secure storage. Release and physical builds cannot activate the native test scope. Pure native and Dart tests reject malformed namespaces, mismatched bundles and invalid networks.

Prepare imports the canonical account through production mobile routes and configures a synthetic six-digit passcode. A separate app process must begin locked and recover the same UUID, canonical address, birthday, database and verified binding after actual passcode unlock. The runner prevents Flutter's default uninstall between phases, requires distinct process IDs and validates exact receipts tied to the owned Simulator, namespace and source tree. No mnemonic is imported. Offline transaction routes remain unavailable.

After verification, the app clears the exact test Keychain namespace and owned database. The runner proves phase exit, removes only its own installation and retains the Simulator. Scoped failure cleanup never changes the original failed result. The receipt records source, fixture, compiler/build-setting and log hashes, and limits network observations to the Dart HTTP-client tripwire and accepted connections at the configured loopback RPC listener. It does not establish an OS network sandbox, full normal startup/Home, hardware custody, real authentication, camera sensor exchange or transaction execution. The repeatable command and resource-record contract are in [the bundle README](../integration/vizor/README.md).

## Authoritative import

An admitted account is testnet/account zero with capabilities 3. Its birthday must be between 1 and `u32::MAX`; it is supplied separately because AccountExport v1 has none. Account, initial receive address and `ext_vizor_offline_accounts` binding are written in one wallet extension transaction. Metadata insert or account deletion failure rolls back all account-scoped changes. No mnemonic is imported into the online companion.

Bootstrap reads native key source, index, UFVK and metadata from one SQLite snapshot and recomputes the commitment. It checks metadata type and length before allocating the commitment. Missing, malformed or mismatched metadata leaves Offline unavailable; an inspection error blocks startup. Stored Flutter UI metadata grants no capability. Interrupted import validates signer kind, index and verified binding before treating an existing account as recovered. Name, profile and order may be restored from the journal; birthday remains authoritative in the wallet DB, including existing legacy birthday normalization.

This intermediate slice disables all Offline transaction signing. Advertising capability bits does not activate a companion route. Send, Swap/Pay, Gift Card funding, shielding, migration preparation and voting mutation/signature storage reject Offline/unavailable sources before proposal stores, secrets, provider intents, sidecar writes or new network work. Relevant native entries independently re-check the source. Existing signed migration outbox reconciliation and cleanup remain available.

Gift Card receipt spends from its isolated software card wallet; the recipient supplies an address and does not sign the card's spend. An Offline recipient therefore does not bypass the source guard and is not excluded from receipt. Tests use only public synthetic card material with no funds. Native tests keep the confirmed CardInput path gated when the source is relabeled Offline/unavailable; Flutter regression checks verify that an Offline recipient still reaches the isolated card source.

Enabling ordinary Offline signing later requires an operation/profile-specific availability policy. Changing a global Offline flag to available would also release unrelated Swap, Gift Card, voting and migration routes. Each expanded profile must pass its own schema, review, native-owner and independent-host acceptance before exposure.

## Native ordinary request and original-PCZT verification

`wallet::offline::signing::PreparedOrdinaryRequest` reads the authoritative Offline source, derivation, UFVK and verified binding from one native SQLite snapshot. It admits only the existing testnet/account-zero ordinary Ironwood profile. The wallet retains the original PCZT, creates a CSPRNG request identifier and derives the complete review and its expected hash locally. Callers cannot supply that hash or replace the retained original.

The distinct Compact signer view preserves the FVK and preauthorized dummy spend required by independent validation. The private proposal owner stays in the original and is removed from exported bytes. Any remaining proprietary field in the global, transparent, Sapling, Orchard or Ironwood maps rejects export. The view and original must have identical transaction effects and actual shielded sighash after the original anchor is restored locally for comparison. The original must independently require exactly the reviewed real Ironwood signature location and randomized key. Keystone's batch redaction and wire decoder are not reused.

Response verification consumes the prepared request on success or error. It rechecks retained original bytes, canonical request, full review, private expected hash and original binding before decoding the bounded canonical response. Request/account/digest/review bindings and the exact signature set must match. The upstream signer verifies the signature against the same original randomized key and sighash before applying it. Only that verified result can invoke the existing online proof and extraction helpers; proven effects and extracted transaction identity must equal the original. The offline app still performs no proof generation or finalization.

Eleven native regressions cover frozen cross-implementation request/full-review/final identity, substituted response bindings or signatures/locations, mutated retained bytes, original-owner removal, unknown metadata rejection and authoritative DB source/binding. A fresh public synthetic note is scanned and selected with the production ordinary spend/fee/change policies, proposed as V6 and passed through the actual pinned PCZT builder, fresh synthetic signature, real proofs and extraction. The harness uses an explicit synthetic activation schedule and testnet address parameters; a separate regtest-address case remains rejected. Frozen PoC and vendored core/protocol tests run under their respective dependency graphs.

This primitive grants no application availability, proposal lock ownership, cancellation/deadline, broadcast or durable result capability. Global Offline operation gates remain closed. A dedicated ordinary-only path must transfer the exact proposal/lock owner into a native pending operation, retain its original lifetime through QR and asynchronous work, drain account/navigation/lifecycle cancellation, and hand verified results into durable submission/reconciliation before app execution can be accepted. Expanded transaction profiles remain unavailable.

The separate Flutter lane requires the pinned Flutter SDK and cached locked dependencies. Run `fvm flutter pub get --offline` and `fvm flutter analyze --no-pub`, then the account model/bootstrap/recovery, send, payment-link, migration, swap and voting regressions. Every mobile-targeted test invocation uses `--tags mobile --run-skipped --dart-define=VIZOR_FORM_FACTOR=mobile`. Source checks and widget tests do not establish camera, simulator app flows or physical acceptance.

## Required integration verification

The private patch series must carry tests for:

1. Cross-implementation account/request/response vectors, canonical decoding, bounds, unsupported versions and capability rejection.
2. Account import, birthday selection, signer-kind persistence, bootstrap and exact desktop/mobile routing.
3. Valid response application to the original PCZT; wrong account/request/review, missing/extra/duplicate/invalid signatures and stale sessions rejected before submission.
4. Cancellation, timeout, account switching/deletion, proposal locking, late callbacks and durable result persistence at the real integration boundaries.
5. Adjacent software, Keystone and Ledger send paths using their existing contracts.
6. A physical release-build QR round trip and named test-chain submission with independent confirmation after custody, signing and distribution acceptance are available.

Synthetic adapter tests may progress before mobile custody. They do not establish physical camera usability, real account pairing, native authorization or test-chain acceptance. Integration changes remain private regardless of whether the software tests pass.
