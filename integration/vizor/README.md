# Private Vizor integration bundle

This directory is the durable, private input to the Vizor integration workflow. The materializer and its synthetic tests exist. An actual pairing manifest, confidential patch series, integration runner and assembled checkout do not exist yet, so this repository does not claim a working Vizor integration.

## Bundle shape

An authorized integration change will add this structure:

```text
integration/vizor/
  README.md
  pairing.toml
  patches/0001-*.patch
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
  --destination /Users/rowan/keplr-workspace/vizor-wallet-offline-local
```

The destination must be absent or an empty directory outside the source tree. The materializer validates the complete bundle and source before creating it. It then initializes a standalone repository, installs and verifies a deny-all `pre-push` hook, imports the pinned base through a local object fetch, and applies the patch series with three-way recovery disabled. It configures no remote and no object alternates. It finishes only when the checkout is clean and its tree exactly matches `expected_tree`.

The source checkout is never changed. A patch failure is aborted back to the pinned base. A later failure or interruption can leave confidential material only in the standalone destination, where the no-remote state and push guard are already installed. Do not reuse a nonempty or dirty checkout as the destination.

The push guard prevents an ordinary accidental push and pins the local hook path so inherited Git configuration cannot replace it. It is not a security boundary against a person who can edit the destination's Git configuration or invoke Git while deliberately bypassing hooks. Never add a remote to an assembled checkout.

Materialization only assembles source. It reports the manifest's PoC and Vizor verification commands but does not execute them. Running those commands, collecting results and accepting the integration remain a separate workflow.

## Verify the materializer

The synthetic test suite creates only temporary repositories and uses no network:

```bash
python3 scripts/test-vizor-materializer.py
```

It covers full-index binary patches, manifest and source binding, hashes and tree identity, traversal and symlink rejection, empty and nonempty destinations, source preservation, the no-remote/guard invariants, inherited Git configuration and partial-apply cleanup.
