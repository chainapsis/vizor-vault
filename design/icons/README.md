# Vault icons

The 46 monochrome icons in `source/` are the approved shared Vault artwork.
Preserve their geometry and original stroke-width exceptions. State colors,
display sizes and accessible labels belong to the existing call sites.

`filled/` contains one `currentColor` fill path per 24-unit icon. The same
geometry is compiled into Flutter paths, iOS template SVG image sets with
preserved vector representation, and Android tintable VectorDrawables.
There is no runtime SVG package, font icon dependency or source parser.

To change approved artwork, edit its source SVG and regenerate with a
development virtual environment containing `requirements.txt`:

```sh
python scripts/generate-vault-icons.py
cd app
fvm dart format lib/ui/vault_icon_paths.g.dart
```

The dev-only converter uses picosvg to expand inherited paints, transforms
and strokes. Because picosvg does not support SVG masks, this script resolves
the source's binary white/black masks with ordered Boolean path operations
before merging each icon into one nonzero fill path. It rejects other mask
paints instead of silently dropping them. The original filled silhouettes,
cutouts, overlays and rounded line ends remain vector geometry.
See the [picosvg documentation](https://github.com/googlefonts/picosvg) for
its supported geometry operations and mask limitation.

Android requires a base fill color in XML; opaque black is a template only.
Native callers must tint it with the existing state color. iOS template
images and Flutter paint likewise inherit the current call-site color.

The four Prepare-only glyphs (Wi-Fi, Bluetooth, cellular and update) are in
`dart-only/source/`, with flattened paths in `dart-only/filled/`. The same
generator merges these into the Dart enum/path table and leaves the shared
shared iOS/Android templates unchanged. These approved UI additions have no native
call sites and do not add native resources or runtime dependencies. Duplicate
shared and Dart-only names are rejected.


The 17 Settings-only exports in `dart-only/source/settings_*.svg` come from the
approved Vizor Wallet icon set. The prefix preserves the shared native glyphs
with similar names. Their original source bytes are retained; the generator
normalizes 16-unit and non-square viewBoxes into the 24-unit Dart paint grid
using proportional xMidYMid centering. Native templates remain unchanged.
Run `python scripts/test-generate-vault-icons.py` in the converter environment
to verify square, non-square and offset coordinate normalization.

The backup quiz uses `priority_high.svg` (U+E645) and the passphrase warning
uses `warning_circle.svg` (U+F8B6) from the bundled Material Symbols Rounded
font. Both filled, weight-400 outlines are centered in the 24-unit grid. The font's source hash and Apache-2.0 license are recorded
in `app/assets/fonts/material-symbols/`.
