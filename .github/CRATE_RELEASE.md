# Vault crate releases

Only `vizor-vault-protocol` (Rust import `vizor_vault_protocol`) and
`vizor-vault-core` (`vizor_vault_core`) are public packages. The app, store,
simulator and test host stay unpublished. Publishing discloses the packaged
source, metadata and Git revision even while this repository is private.

Use the repository [release-crates skill](../.agents/skills/release-crates/SKILL.md)
for version PRs, Actions dispatch and recovery from partial uploads.

## Before the first release

1. Review the package contents, third-party notices, license, locked dependency
   warnings and public API. From a clean, reviewed `main` checkout run
   the host gate, then run the following commands. Inspect both archives in
   `target/package/tmp-crate/`. Tests use fixtures from the source repository.
   Cargo skips integration test targets excluded from the distribution.

   ```sh
   bash scripts/verify.sh host
   python3 -I scripts/test-crate-release.py
   python3 -I scripts/crate_release.py verify
   ```

2. Protect `main`, require independent review of release tooling, manifests
   and lockfiles, and restrict bypass. Set the repository Actions variable
   `CRATE_PUBLISHERS` to a space-separated list of approved GitHub logins.
   Configure the `crates-io` environment with exactly one selected branch
   (`main`, no tags), required reviewers, self-review prevention and
   administrator bypass disabled. If the repository plan lacks these controls,
   leave publishing disabled. Verify mode works without the environment.
   Keep `publish-crates.yml` on the default branch so GitHub can
   [accept manual dispatches](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/manually-run-a-workflow).
   Select `main` for both modes even when the default branch differs.
3. With explicit release approval, sign in to crates.io, verify email and use
   a short-lived token scoped to publishing new crates. From the same clean
   commit run the following commands separately, waiting for protocol to
   appear on crates.io before publishing core. Revoke the token afterward.
   Never save a registry token in Actions secrets.

   ```sh
   cargo publish --locked --registry crates-io -p vizor-vault-protocol
   cargo publish --locked --registry crates-io -p vizor-vault-core
   ```

4. For each package, confirm the registry checksum against the verified
   archive, invite a second trusted individual owner and the approved
   GitHub publisher team, and verify acceptance. Configure GitHub Trusted
   Publishing separately on each crate with repository
   `chainapsis/vizor-vault`, workflow filename `publish-crates.yml` and
   environment `crates-io`. Enable Trusted Publishing Only on both.
   See the [registry instructions](https://crates.io/docs/trusted-publishing/).

## Subsequent releases

Bump the workspace version and the exact protocol dependency in core together
in a reviewed PR. Refresh both Cargo lockfiles. Run **Publish Vault crates**
on `main` in `verify` mode, review the commit and checksums, then dispatch
`publish` on that same commit. The reviewer should compare the verification
receipt in the run with the reviewed release before approval. Reruns check
both the original dispatcher and the person rerunning the workflow.

Verification builds both packages before authentication. The publish job
repackages the same commit without executing Cargo builds, compares both
hashes, then uses OIDC for the upload. It checks crates.io checksums and
GitHub repository, run ID and commit attribution. If the upload is partial,
inspect both registry records and rerun the failed job in the same workflow
run while `main` is unchanged. Only an already verified protocol release
can be skipped to finish core. Stop on any attribution or checksum mismatch.

## Wallet SDK coordination

Existing Wallet snapshots and simulator pins stay on their recorded revisions.
Before importing this revision, update the Wallet SDK manifest transformer
for the new crate directories, dependency names and explicit publish setting.
Update Wallet's Rust imports and simulator package selection
(`-p vizor-vault-simulator`) before running against a local checkout.
The simulator executable remains `vault-sim`. Reconcile Zakura version
pins and rerun Wallet parity and simulator checks before switching to
registry dependencies.
