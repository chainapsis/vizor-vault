# Figma-first display assets

Source: approved Vault Setup file `jhozt3bbbVYms9MkpGJgoI`, Welcome
`9127:34456`, Home `9131:37264`, first-run `9146:141271`, scan `9135:42248`.
The setup introduction (`9127:34817`) adds the exported online/offline badges,
exchange arrows and the Vizor wallet icon. The unchanged original bitmap is
kept under `design/figma-ui/source`, outside the runtime asset bundle; only its
verified lossless WebP is shipped. The shared bar uses the supplied cropped
chevron, mirrored as the source frame does inside its24-point glyph slot.
The provided exports are preserved byte for byte in `app/assets/figma/source`.
They are artwork, not screenshots of a screen or replacements for interactive UI.
The app's own account avatars remain dynamic; no sample profile/camera picture
from the design is shipped.

The development-only `scripts/render-vault-draft-assets.py` uses resvg-py
0.3.2 (resvg 0.46.0), checked before rendering, to render the SVG filters, then Pillow 11.3.0 for lossless
WebP, checked before rendering. There is no runtime SVG or network dependency. `design/figma-ui/manifest.json` records
source hashes, logical dimensions, variant sizes, file and decoded RGBA hashes.
PNG-to-WebP decoded pixels are checked on every generation. Flutter selects
1x, 2x or 3x, while `VaultDraftAsset` keeps the source's logical dimensions.
SVG sources are not listed as runtime assets.

```sh
VAULT_RESVG_PYTHON=/path/to/development-venv/bin/python \
  python3 scripts/render-vault-draft-assets.py
python3 scripts/test-vault-draft-assets.py
```

The exact private Figma file and licensed supplied exports are the source of
these assets. No external project code or copy was imported. The bundled Young
Serif Regular remains the approved substitute for the draft's unavailable
Medium; no font was added.

The manifest is development evidence only and is not bundled at runtime. The
asset bundle test excludes retired artwork and this manifest. Run the Python
integrity check above with every asset change; it checks all sources, file hashes
and decoded pixels rather than trusting the generator receipt.

## Vault lock and two-phone introduction

The Vault Setup artwork uses the pink lock from the App Icon at
`9198:2844` and the two-phone illustration at `9198:2865`. The lock’s
original gradient vector lives in `source/vault-lock.svg`. The launcher
uses the charcoal tile, with platform-managed corners and adaptive masking.
The bare lock is used during the readiness check and on completion. Online
and offline badges belong to the phone explanation. Keep them off the launcher.

Run the following from the repository root to regenerate the platform icon
sizes and both Flutter marks. The draft-assets renderer above regenerates the
lossless two-phone illustration from `source/setup-phones.png` and the isolated readiness backdrop from node `9208:2689`.

```sh
uv run --python 3.12 --with resvg-py==0.3.2 --with Pillow==11.3.0 python scripts/render-vault-app-icon.py
```
