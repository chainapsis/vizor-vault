---
name: release-crates
description: >-
  Prepare a Vizor Vault Rust release PR, verify the protocol and core packages,
  dispatch an authorized crates.io release, or investigate a partial upload.
  Use for Vault crate version bumps and publication, excluding app and simulator releases.
---

# Release Vizor Vault crates

Follow the [release checklist](../../../.github/CRATE_RELEASE.md) from the
repository root. Only `vizor-vault-protocol` and `vizor-vault-core` ship to
crates.io. Publishing exposes their sources and Git revision publicly.

Choose the requested stage. A readiness review is read-only. Preparing a PR
or verifying packages grants no permission to publish. If the request is
ambiguous, report the current version and next step before any dispatch.

## Prepare a version PR

1. Check the target version against both crates.io histories, including
   yanked versions. If either crate has never been registered, follow
   **Before the first release** in the checklist. Leave short-lived token
   handling to the maintainer. Never use a local token to recover from a
   failed Actions release. If both crates exist and either already has
   the target version, inspect the previous release instead of reusing it.
2. On a release branch from the reviewed base, set `[workspace.package].version`
   in `Cargo.toml` and the exact `=X.Y.Z` requirement on `vizor-vault-protocol`
   in `crates/vizor-vault-core/Cargo.toml` together. Preserve the path and
   publish settings. Refresh the two lockfiles without a blanket upgrade.

   ```sh
   cargo tree -p vizor-vault-core --depth 0
   cargo tree --manifest-path examples/wasm/Cargo.toml --depth 0
   git diff -- Cargo.lock examples/wasm/Cargo.lock
   python3 -I scripts/test-crate-release.py
   ```

3. Check that only expected workspace versions changed in the locks. Summarize
   public API and Wallet SDK impact, dependency warnings and validation in the
   PR. Keep the WASM example's own version independent. For a local dry run
   use a clean commit and a fresh Cargo target directory to avoid reusing
   archives of the same version from a different commit.

   ```sh
   target_dir=$(mktemp -d) && CARGO_TARGET_DIR="$target_dir" python3 -I scripts/crate_release.py verify
   ```

   Inspect both archives in `$target_dir/package/tmp-crate/` and remove
   the temporary directory you created after review.

## Verify a reviewed release

Check that the [workflow](../../../.github/workflows/publish-crates.yml)
exists on the repository default branch and on `main` in `chainapsis/vizor-vault`.
Always dispatch from `main`. Compare its remote head with the
reviewed release commit. If they differ, stop and identify the change.
Set `REVIEWED_SHA` to the full commit ID from the review. For an Actions
verification run, dispatch once.

```sh
head_sha=$(gh api repos/chainapsis/vizor-vault/git/ref/heads/main --jq .object.sha) &&
  test "$head_sha" = "${REVIEWED_SHA:?Set the reviewed commit ID}" &&
  gh workflow run publish-crates.yml -R chainapsis/vizor-vault --ref main -f mode=verify
```

Capture the returned run URL. If missing, match the workflow, actor, dispatch
time and commit in Actions. Never redispatch while the outcome is unclear.
Check the run's head SHA and the **Verify Vault release** job result.
Record the `receipt=` line from the package step with the commit, version
and both SHA-256 checksums.
Stop here for a verification request.

## Publish an approved version

Require explicit authorization for this version and commit. Confirm the
reviewed verification receipt, publisher access and environment settings
from the checklist. Use the verified commit as `REVIEWED_SHA` and recheck
the remote head immediately before dispatch.

```sh
head_sha=$(gh api repos/chainapsis/vizor-vault/git/ref/heads/main --jq .object.sha) &&
  test "$head_sha" = "${REVIEWED_SHA:?Set the reviewed commit ID}" &&
  gh workflow run publish-crates.yml -R chainapsis/vizor-vault --ref main -f mode=publish
```

This run verifies again. Compare its receipt with the reviewed one. On a
mismatch, flag the run and withhold approval. Include the run URL and
both receipts in the handoff for the independent `crates-io` reviewer. Report pending approval
separately from completion. Never self-approve or bypass the environment.

## Confirm or recover

Check **Publish verified packages** and the registry confirmation step in
the exact publish run. Report both crate versions, checksums, commit and run
URL. The [release script](../../../scripts/crate_release.py) checks the
GitHub repository, run ID and commit for each non-yanked registry record.

If protocol alone landed, check its attribution and checksum against that
run. With retry authorization and unchanged `main`, rerun the failed job
**in the original run** so its run ID still matches. Never start a fresh
publish dispatch to finish a partial upload. Stop on core alone, a moved
head, conflicting registry evidence or an uncertain upload result.
