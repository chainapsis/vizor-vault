# Vizor profile pictures for Vault (R5-04 replacement)

Copied verbatim by Claude on 2026-10-27 from chainapsis/vizor-wallet `assets/profile_pictures/` (last asset commit `59376db487980eb178cef38d2febe29de4f7cba6`), so Vault sessions do not need to open the Vizor repository (8-15). 15 PNG files, 160x160. The source repository is Apache-2.0 and owned by the same organization; keep this provenance note with the assets in Vault.

User decision (2026-10-27): the six generated avatars are rejected ("프사 좀 별론데;; vizor처럼 인물"). Replace them with this set. Labels/IDs follow Vizor's `lib/src/core/profile_pictures.dart` pattern (IDs `01`–`15`).

Verify with `shasum -a 256 -c SHA256SUMS`.

## Vault conversion

The source PNG hashes are preserved in `SOURCE_SHA256SUMS`. The app bundles only the corresponding lossless WebP files. Every WebP is 160x160 and was verified byte-for-byte against its source PNG after both files were decoded to RGBA pixels. `SHA256SUMS` verifies the bundled WebP bytes.
