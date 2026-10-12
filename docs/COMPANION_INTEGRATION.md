# Private Vizor Companion Integration Contract

This specification defines storage, reproduction and validation of future Vizor integration. The guarded local materializer and its synthetic tests now exist. No Vizor integration implementation, pairing manifest, confidential patch series, integration test runner or assembled checkout exists yet. The current synthetic host is not Vizor integration.

## Source storage and confidentiality

The durable integration delta belongs in this private PoC repository. Its proposed layout is:

```text
integration/vizor/
  README.md
  pairing.toml
  patches/0001-*.patch
scripts/materialize-vizor-integration.py
scripts/test-vizor-materializer.py
scripts/verify-vizor-integration.sh
```

The verification runner remains future work. See `integration/vizor/README.md` for the exact materializer command and manifest example.

The patch series contains both Vizor implementation and Vizor-side tests, exported from local commits with full indexes and binary patch support. It does not contain a copied Vizor checkout, build output, environment files, real wallet data or signing assets. Small synthetic fixture copies are permitted only with checks against the canonical PoC fixture hashes.

The assembled application should live at `/Users/rowan/keplr-workspace/vizor-wallet-offline-local`, in a standalone local Git checkout with **no network remote** and a deny-all pre-push hook. This path is reserved; it has not been created. A linked worktree of the existing Vizor clone inherits its public remote configuration and is therefore not the default for this integration. The assembled checkout is disposable; the private patch series is its durable backup.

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

The verification runner records the PoC commit, Vizor base, patch hashes, resulting Vizor tree, toolchain versions, test commands and results together. It rejects unexpected source changes. Generated records stay in ignored `artifacts/`; source, tests, patch series and the manifest carry the repeatable contract in the private repository. Local-only goal and review notes are not reproduction inputs.

## Account and protocol boundary

The inspected Vizor baseline is `d7279650cfde8fbb20c820193b40d56bdc7037d0`. These observations must be checked again against the selected integration base:

- PoC `AccountExport` carries network, account index, seed fingerprint, UFVK, capabilities and account commitment, but no birthday height. Vizor hardware account import requires a birthday. The initial pairing design reuses Vizor's birthday selection after account QR import; automatic birthday import requires an explicit protocol revision. Host input cannot expand signer capabilities.
- Vizor's Dart/Rust signer kinds and persisted key sources currently distinguish Keystone and Ledger. Add a distinct offline signer kind across import, persistence, bootstrap, account display and send routing. An unknown explicit signer kind must fail closed instead of becoming Keystone or a software account.
- Desktop/mobile send and broadcast routes need an offline-signer payload and lifecycle. Reusing Keystone's screen structure is permissible; reusing its incompatible application wire format is not.
- Match request ID, account commitment, request digest, review binding, exact action set and signature locations to the original pending PCZT. Verify every signature against that PCZT's actual sighash and keys before applying it. Do not trust response hashes or indexes as proof by themselves.
- Keep proposal ownership through proof/finalization, submission and durable result persistence. Cancellation and late responses must not affect another proposal. Clearly distinguish signing completion from submission and confirmation.

The initial supported product slice is the reference ordinary Ironwood send described in [G1_REFERENCE.md](G1_REFERENCE.md). TEX flows, swaps, payment-link batches, voting and migrations require separate support and verification before exposure. Both companion and signer enforce the supported slice. Vizor retains sync, RPC, proving, finalization and broadcast; the signer retains only bounded QR exchange, local validation, review and authorized signing.

## Required integration verification

The private patch series must carry tests for:

1. Cross-implementation account/request/response vectors, canonical decoding, bounds, unsupported versions and capability rejection.
2. Account import, birthday selection, signer-kind persistence, bootstrap and exact desktop/mobile routing.
3. Valid response application to the original PCZT; wrong account/request/review, missing/extra/duplicate/invalid signatures and stale sessions rejected before submission.
4. Cancellation, timeout, account switching/deletion, proposal locking, late callbacks and durable result persistence at the real integration boundaries.
5. Adjacent software, Keystone and Ledger send paths using their existing contracts.
6. A physical release-build QR round trip and named test-chain submission with independent confirmation after custody, signing and distribution acceptance are available.

Synthetic adapter tests may progress before mobile custody. They do not establish physical camera usability, real account pairing, native authorization or test-chain acceptance. Integration changes remain private regardless of whether the software tests pass.
