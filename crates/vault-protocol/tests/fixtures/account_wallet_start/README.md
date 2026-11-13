# Public wallet-start protocol vectors

These are parser-level synthetic account maps, not spendable accounts. The UFVK
text is the explicit public placeholder `uview1public-wallet-start-fixture`.
No real wallet or secret input was used.

The `.hex` files contain deterministic CBOR without a version key. The three
maps with key 22 exercise Mainnet Sapling activation (419200), a normal height
(3529200) with display-name key 21, and `u32::MAX`. Absence is covered on both
networks, with and without a display name. The manifest pins raw-body SHA-256,
account IDs, and each old-decoder projection without key 22.

The vectors were generated with an independent shortest-form CBOR/SHA-256
implementation. The exact pre-key-22 protocol crate independently reconstructs
the omitted-field vectors and decodes the new vectors with both its map decoder
and its single-frame UR receiver:

```sh
python3 crates/vault-protocol/tests/check_wallet_start_compatibility.py \
  --output /absolute/workspace/.worktrees/fresh-wallet-start-compatibility
```

This host-only runner requires local Git history for commit
`7337dee9d3aae60ad3b76cd543caa37aa2e9c0a7`. It does not read or build Companion.
That commit's protocol tree is byte-identical to the published SDK pin
`63860351`; both identities are in `manifest.json`. Only the temporary probe is
added to the archived baseline. Source/target scratch directories are removed
after execution; the probe, log and result remain in the fresh output directory.
No legacy decoder is linked into the product.

Current codec tests assert exact re-encoding, omission, type/range/canonical
checks, stable account/request binding, and the one-QR transport. The key is a
non-authority hint, outside the UFVK and semantic hashes. Hidden-context export,
storage, month conversion, native/Flutter surfaces and copy are separate stages.
