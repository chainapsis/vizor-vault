# Private Vizor integration bundle

This directory is the durable, private input to the Vizor integration workflow. Six patches implement an independent account codec, native owned UR sessions, atomic account/binding storage, Flutter bootstrap/import recovery, unsupported-operation gates and dedicated account-scanning onboarding. Desktop/mobile birthday, persona and credential routes retain the exact canonical draft. The camera and scan owner drain before route replacement or a fresh scan. The bundle has public interoperability vectors, a paired manifest, guarded remote-free assemblies and an executable native verifier. Its scope remains `account-storage-and-operation-gates`; Flutter controller, camera and route checks run separately. Actual camera/native import composition and transaction execution remain outstanding.

## Bundle shape

The bundle uses this structure:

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
```

`pairing.toml` has this strict schema. The placeholder values below are documentation, not a usable manifest.

Python 3.11 and newer use the standard-library TOML parser. The Python 3.9/3.10 compatibility parser intentionally supports only this schema's basic `key = value` assignments, full-line comments, quoted strings, integers, one-line string arrays and `[[patches]]` tables. Keep command arrays on one line and do not use inline comments or additional TOML features.

```toml
schema_version = 1
protocol_version = 1
upstream = "chainapsis/vizor-wallet"
base_commit = "<exact 40-character Vizor commit>"
poc_revision = "<exact 40-character PoC commit>"
fixture_manifest_sha256 = "<SHA-256 of fixtures/ordinary-send/manifest.json at poc_revision>"
expected_tree = "<exact 40-character resulting Vizor tree>"
poc_test_commands = ["<explicit PoC verification command>"]
vizor_test_commands = ["<explicit Vizor verification command>"]

[[patches]]
path = "patches/0001-example.patch"
sha256 = "<SHA-256 of the exact patch bytes>"
```

Patch order is manifest order. Every patch must stay below `patches/`, be a regular file, carry full 40-character index lines and match its SHA-256. Export an authorized private commit range with binary data and full indexes:

```bash
git format-patch --full-index --binary --output-directory /path/to/private-bundle/patches <base>..HEAD
```

Record the patch paths and hashes only after the final files are in place. Updating the Vizor base, PoC revision, fixture or patch bytes requires a corresponding manifest update and a new expected tree.

## Materialize source

Use an existing read-only local clone that identifies `chainapsis/vizor-wallet` as one of its configured remotes and already contains the exact base object. The command does not fetch from a network:

```bash
python3 scripts/materialize-vizor-integration.py \
  --manifest integration/vizor/pairing.toml \
  --source /Users/rowan/keplr-workspace/vizor-wallet \
  --destination /Users/rowan/keplr-workspace/vizor-wallet-offline-reproduction
```

The destination must be absent or an empty directory outside the source tree. The materializer validates the complete bundle and source before creating it. It then initializes a standalone repository, installs and verifies a deny-all `pre-push` hook, imports the pinned base through a local object fetch, and applies the patch series with three-way recovery disabled. It configures no remote and no object alternates. It finishes only when the checkout is clean and its tree exactly matches `expected_tree`.

The source checkout is never changed. A patch failure is aborted back to the pinned base. A later failure or interruption can leave confidential material only in the standalone destination, where the no-remote state and push guard are already installed. Do not reuse a nonempty or dirty checkout as the destination.

The push guard prevents an ordinary accidental push and pins the local hook path so inherited Git configuration cannot replace it. It is not a security boundary against a person who can edit the destination's Git configuration or invoke Git while deliberately bypassing hooks. Never add a remote to an assembled checkout.

Materialization only assembles source. It reports the manifest's PoC and Vizor verification commands but does not execute them. Running those commands, collecting results and accepting the integration remain a separate workflow.

## Verify the account-storage bundle

The verifier uses the canonical manifest and a new output directory below private ignored artifacts:

```bash
bash scripts/verify-vizor-integration.sh \
  --source /Users/rowan/keplr-workspace/vizor-wallet \
  --output /Users/rowan/keplr-workspace/vizor-offline-wallet-poc/artifacts/companion-account-run
```

Each invocation requires a new output path. The development checkout is already populated and is never reused as a materialization destination. The runner verifies 229 tests from pinned assemblies: 20 protocol, 22 host, 31 named companion, 26 Keystone, 46 account-key, 54 voting API, 8 voting-session and 22 Gift Card input tests. It regenerates both public account vectors. Original envelopes, pinned vectors and the private Vizor copy must match exactly. Atomic `report.json` records scope, revisions, tree, patch/vector/compiler/verifier hashes, test names/log hashes, source preservation and verified push guards. A zero-test or skipped-test result fails.

By default builds use new targets. Optional `--reuse-cache` reuses only private ignored Cargo targets and records the choice. This is not a clean rebuild claim. Cargo offline mode limits dependency resolution; it does not provide an OS network sandbox. Flutter checks run separately. No Flutter onboarding/camera pairing, transaction submission or physical-device acceptance follows from this native pass. The account-storage and operation contract is specified in [COMPANION_INTEGRATION.md](../../docs/COMPANION_INTEGRATION.md).

`fixtures/companion-account/vectors.json` originates in the PoC's independent protocol implementation. The companion has a test-only copy, not a dependency on the PoC decoder. Regenerate with `seal-test-host companion-account-vectors <destination.json>` from the paired PoC revision. The fingerprint is untrusted derivation metadata; current pairing policy is testnet/account zero with capabilities 3.

## Verify the materializer

The synthetic test suite creates only temporary repositories and uses no network:

```bash
python3 scripts/test-vizor-materializer.py
python3 scripts/test-vizor-integration-verifier.py
```

Materializer tests cover full-index binary patches, manifest/source binding, hashes/tree identity, traversal/symlinks, empty/nonempty destinations, source preservation, no-remote/guard invariants, inherited Git configuration and partial-apply cleanup. Verifier tests use disposable Git repositories and synthetic checks for pinned assemblies, real nested Cargo workspace discovery, failures, zero/ignored tests, clean HEAD changes, source/manifest/vector/config/compiler mutations and atomic report publication. This suite does not run Cargo builds or provide the actual companion test result; the real verifier does.
