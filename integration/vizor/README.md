# Private Vizor companion source

The complete companion source and Git history live in [chainapsis/vizor-wallet-offline-companion](https://github.com/chainapsis/vizor-wallet-offline-companion). Edit and commit directly in its private working copy. This PoC retains the paired source manifest and independent protocol/validation fixtures; patch application is no longer part of development or verification.

## Current product record

[CURRENT_PAIRING.md](CURRENT_PAIRING.md) names the current released-product pair
and its acceptance limits. `pairing.toml` below is the frozen schema-3 historical
validation input; it does not identify the current installed product. Neither
record inherits the other record's test or device results.

## Development checkout

The designated writable checkout is `/Users/rowan/keplr-workspace/vizor-companion-android-device`; its active `rowan/` branch is task-specific and must be checked before writing. The historical validation manifest retains `rowan/offline-core-integration` and its exact revision/tree as the authority for that frozen replay. A fresh verification checkout uses the private repository directly:

```bash
git clone --branch rowan/offline-core-integration https://github.com/chainapsis/vizor-wallet-offline-companion.git
cd vizor-wallet-offline-companion
python3 scripts/install-private-companion-guard.py
```

Keep only the designated private `origin`. Its installed guard checks the exact URL, live GitHub PRIVATE visibility and `rowan/` branches, rejecting `main`, tags, deletion and non-fast-forward updates. Check visibility and ancestry before ordinary batched pushes. The public Vizor checkout/repository and local/remote `main` remain read-only. The new private copy's inherited scheduled Actions workflow is disabled; no release/deployment is implied.

## Exact source pairing

`pairing.toml` uses strict schema 3. Its committed values remain authoritative for its historical validation lane; these placeholders only explain the shape:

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
native_inventory_manifest_sha256 = "<reviewed listing manifest SHA-256>"
native_inventory_sha256 = "<reviewed full inventory SHA-256>"
native_test_catalog_sha256 = "<committed exact test catalog SHA-256>"
sapling_spend_params_sha256 = "<canonical public spend parameter SHA-256>"
sapling_output_params_sha256 = "<canonical public output parameter SHA-256>"
frozen_native_producer_index_sha256 = "<reviewed producer corpus index SHA-256>"
poc_test_commands = ["<fixed canonical PoC command>"]
vizor_test_commands = ["<fixed companion command>"]
```

Unknown fields, old schemas, patch tables, symbolic revisions, canonical tree or generated-provenance mismatches and unapproved destinations fail. The historical ordinary vector hash remains a separate byte-for-byte compatibility check; it is not the SDK source identity. Python 3.9/3.10 support only these flat assignments and one-line string arrays; Python 3.11+ use `tomllib`. Updating companion code requires a normal private commit and a matching revision/tree update here. The canonical PoC pin changes only when the vendored validation source/fixtures are deliberately refreshed; the two repository heads do not need to match.

## Verify the full private checkout

Run from the PoC against the clean committed companion:

```bash
bash scripts/verify-vizor-integration.sh \
  --source /path/to/independent-vizor-wallet-offline-companion \
  --output /Users/rowan/keplr-workspace/vizor-offline-wallet-poc/artifacts/companion-owner-run \
  --sapling-spend-params /path/to/sapling-spend.params \
  --sapling-output-params /path/to/sapling-output.params \
  --frozen-native-producer-dir /path/to/reviewed-producer-corpus \
  --native-response-report /path/to/passing-native-response-report.json
```

Every invocation requires a new private ignored output directory. The runner tests the companion directly and never injects source, applies patches, changes its refs, or touches the original public Vizor checkout. It verifies exact commit/tree, original-base ancestry, complete non-shallow history, no missing objects/alternates, sole private fetch/push destination, branch and installed guard before and after testing. Tracked working bytes and executable modes are independently hashed against the committed index; hidden assume-unchanged/skip-worktree flags, symlinks and unresolved files fail. The paired canonical PoC alone is assembled into a separate remote-free, deny-push source directory.

Schema 3 pins the shared-spend source and reviewed native inventory before checks run. The committed `pairing.toml` values and `scripts/vizor-native-test-catalog.py` are authoritative; runtime output cannot update or bless them. The recorded 2026-10-16 strict checkpoint executed **857 normal tests, six separate resource-backed tests and two one-use compile-failure docs** at Companion `8f540e201cd923f026fb27f238edbcd7dd34c217` and canonical PoC `e6a8719d7ff8e59254a49f4e22875c469659cbe7`. Later same-Rust source equivalence was not a fresh execution and does not transfer this PASS to another manifest revision. One resource case also appears in the normal producer command; these are execution counts, not counts of unique names.

The catalog covers ordinary/shared-spend ownership, checkpoint/submission, Immediate producers, adjacent Keystone/key/voting/Gift Card/sync/PCZT/send/mined-recovery behavior, and both canonical and vendored SDK packages. The three externally coordinated fixture services are exact manual exclusions; ignored proof cases are explicitly executed with their required resources. The canonical host command uses `--include-ignored` to execute all 96 cases, including its six proof/parameter cases. The six separate Companion resource commands additionally verify the canonical public Sapling files; the frozen producer case consumes the reviewed corpus index and passing immutable native-response report. Missing resources, changed hashes/sizes, skipped or failed required cases, duplicate/extra names and zero-test success cannot produce a passing receipt.

The resource paths are supplied explicitly to the verifier. Supply both public Sapling files under their canonical filenames in one directory; the host proof tests receive that verified directory explicitly. The receipt records logical input names, sizes and hashes without copying private paths or payload diagnostics. Fresh proof-output directories are created below the new verification output. A listing or synthetic orchestration run is inventory evidence only; it is not a native-suite pass. Full native acceptance requires executing this gate against the exact independent object-owning Companion checkout.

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
