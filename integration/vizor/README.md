# Private Vizor companion source

The complete companion source and Git history live in [chainapsis/vizor-wallet-offline-companion](https://github.com/chainapsis/vizor-wallet-offline-companion). Edit and commit directly in its private working copy. This PoC retains the paired source manifest and independent protocol/validation fixtures; patch application is no longer part of development or verification.

## Development checkout

The current device checkout is `/Users/rowan/keplr-workspace/vizor-companion-android-device` on `rowan/offline-core-integration`. A fresh checkout uses the private repository directly:

```bash
git clone --branch rowan/offline-core-integration https://github.com/chainapsis/vizor-wallet-offline-companion.git
cd vizor-wallet-offline-companion
python3 scripts/install-private-companion-guard.py
```

Keep only the designated private `origin`. Its installed guard checks the exact URL, live GitHub PRIVATE visibility and `rowan/` branches, rejecting `main`, tags, deletion and non-fast-forward updates. Check visibility and ancestry before ordinary batched pushes. The public Vizor checkout/repository and local/remote `main` remain read-only. The new private copy's inherited scheduled Actions workflow is disabled; no release/deployment is implied.

## Exact source pairing

`pairing.toml` uses strict schema 3. Its committed values are authoritative; these placeholders only explain the shape:

```toml
schema_version = 3
protocol_version = 1
companion_repository = "chainapsis/vizor-wallet-offline-companion"
companion_branch = "rowan/offline-core-integration"
companion_revision = "<exact companion commit>"
base_commit = "<original source-history base>"
poc_revision = "<exact canonical PoC commit>"
poc_tree = "<exact canonical PoC tree>"
validation_snapshot_provenance_sha256 = "<generated validation snapshot provenance SHA-256>"
fixture_manifest_sha256 = "<historical ordinary vector manifest SHA-256>"
expected_tree = "<exact companion Git tree>"
poc_test_commands = ["<fixed canonical PoC command>"]
vizor_test_commands = ["<fixed companion command>"]
```

Unknown fields, old schemas, patch tables, symbolic revisions, canonical tree or generated-provenance mismatches and unapproved destinations fail. The historical ordinary vector hash remains a separate byte-for-byte compatibility check; it is not the SDK source identity. Python 3.9/3.10 support only these flat assignments and one-line string arrays; Python 3.11+ use `tomllib`. Updating companion code requires a normal private commit and a matching revision/tree update here. The canonical PoC pin changes only when the vendored validation source/fixtures are deliberately refreshed; the two repository heads do not need to match.

## Verify the full private checkout

Run from the PoC against the clean committed companion:

```bash
bash scripts/verify-vizor-integration.sh \
  --source /Users/rowan/keplr-workspace/vizor-wallet-offline-local \
  --output /Users/rowan/keplr-workspace/vizor-offline-wallet-poc/artifacts/companion-owner-run
```

Every invocation requires a new private ignored output directory. The runner tests the companion directly and never injects source, applies patches, changes its refs, or touches the original public Vizor checkout. It verifies exact commit/tree, original-base ancestry, complete non-shallow history, no missing objects/alternates, sole private fetch/push destination, branch and installed guard before and after testing. Tracked working bytes and executable modes are independently hashed against the committed index; hidden assume-unchanged/skip-worktree flags, symlinks and unresolved files fail. The paired canonical PoC alone is assembled into a separate remote-free, deny-push source directory.

Schema 3 pins the current shared-spend validation source before any native checks run. The native command inventory remains the prior strict ordinary scope, `native-ordinary-durable-submission-and-original-pczt-verification`, pending a separate reviewed inventory refresh. A source-identity update alone therefore does not claim a full pass for the current companion. The existing strict gate requires **567 unit/integration tests plus two one-use compile-failure docs**: 24 canonical protocol, 34 host, 17 canonical core, 49 account/transaction validation, 47 named native owner/checkpoint/submission, 3 ordinary API, 26 Keystone, 46 account-key, 54 voting API, 8 voting-session, 22 Gift Card input, 13 shared sync, 15 proposal-lock recovery, 29 PCZT, 107 send, 19 signed-outbox family/checkpoint, 13 mined recovery, 17 vendored core and 24 vendored protocol. Native multiple-recipient and independent-batch regressions alone do not establish app acceptance; separate software app evidence is recorded in PRODUCT_ACCEPTANCE.md. The send lane explicitly includes its ordinarily ignored construction regression. Required test failures, skips, missing names, duplicates and zero-test success fail the receipt.

The lane regenerates both public account vectors and checks original canonical envelopes. Exact vendored source/provenance/inventory/bytes and production Cargo metadata are checked before and after execution. Validation cannot activate native-vault/test-authorization or depend on fixture-only host/mobile code; existing online proof/finalization features stay separately enabled. Metadata stdout and diagnostic stderr are hashed separately. Atomic receipts bind the full private source, observed revisions/trees, working-byte digest, compiler/verifier/manifest/vector hashes, exact test names/logs and preserved source snapshots. Preservation watches the current checkout's branch, HEAD, upstream and protected local/remote main refs, plus actual tracked/untracked bytes and status. Independent worktree branch commits may proceed; a change to the pinned checkout, protected refs, manifest, canonical source, graph or toolchain still fails the run.

Default builds use new targets. Optional `--reuse-cache` reuses only private ignored targets and records that limitation; it is not a clean-source rebuild. Cargo offline mode controls dependency resolution, not OS process networking. Native tests use public synthetic SQLite notes, bounded QR, signatures and real proofs. Flutter/app lifecycle/transaction routing, full app E2E, full audit, camera/custody/distribution/update/recovery and physical/named-chain acceptance remain separate gates.

## Tooling regressions

```bash
python3 scripts/test-private-companion-source.py
python3 scripts/test-vizor-integration-verifier.py
python3 scripts/test-companion-validation-snapshot.py
```

These disposable-Git/synthetic checks cover exact source and history, private destinations/guards, physical working bytes and index flags, source/manifest/vector/compiler/config mutations, complete required test sets, source/graph rejection and atomic receipts. They do not execute the actual companion Cargo lane. Companion-side `scripts/test-private-companion-guard.py` separately exercises push admission without network; `scripts/e2e/test-offline-pairing-runner.py` checks receipt/observer/working-source behavior without launching an app.

## Separate iOS app import and restart

The companion's `scripts/e2e/flutter-ios-offline-pairing.py` runs the actual native import/bootstrap/restart lane from the private working copy. It requires an owned booted iOS Simulator and exact resource/owner record, no preexisting app, the pinned Flutter SDK and cached dependencies. A guarded Debug/Simulator-only namespace restricts native Keychain/DB cleanup. Public decoded camera input, inert sync and a narrow test Home remain explicit test adapters. Prepare and resume must execute in different processes, restore the same authoritative account/binding and exact database, observe zero scoped RPC attempts, then clear only owned test state and remove the test app. Source bytes/guard are rechecked after execution. This lane does not establish physical camera acquisition, full normal startup, OS authentication or transaction submission.

The complete account, ownership and remaining application contract is in [COMPANION_INTEGRATION.md](../../docs/COMPANION_INTEGRATION.md). Software results cannot become overall MVP or physical acceptance claims.
