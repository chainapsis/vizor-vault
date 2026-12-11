# Vault icons

Each approved vector source is one SVG in this directory. `icons.json`
declares whether the glyph is used by Flutter, native views or both. For the
native target, the generator resolves the callers for UIKit and Android
separately. Keep the original geometry and stroke-width exceptions. Callers
supply the display size, tint and accessibility label.

Install `requirements.txt` in a local Python development environment before
running the icon check or the host gate. The check verifies that declarations
match production callers, then generates the Dart and native outputs in a
temporary directory and compares them byte for byte with the checked-in files.
In Swift, spell out `IOSVaultIcon` at the call site so the checker can distinguish
local template icons from other UIKit cases.

A platform with no native callers has no generated templates. If iOS has no
callers, remove its `IOSVaultIcon` enum and image sets together; unresolved enum
references and stale image sets still fail the check. The shared `native`
declaration is the union of iOS and Android callers, so retain it while either
platform uses the glyph. Flutter declarations and outputs remain independent.

```sh
python3 scripts/generate-vault-icons.py --check
```

To regenerate after editing the SVGs, run:

```sh
python scripts/generate-vault-icons.py
python scripts/test-generate-vault-icons.py
```

The generator writes `app/lib/core/design/widgets/vault_icon_paths.g.dart`,
iOS template SVG image sets and Android tintable VectorDrawables. Remove
obsolete templates when deleting a glyph or changing its targets. The
generator verifies the resulting inventory after writing.

The converter normalizes viewBoxes into a 24-unit square with proportional
centering. It expands strokes and transforms with picosvg and resolves binary
layer masks into filled paths before generating the platform outputs.


`pool_shield.svg` and `pool_transparent.svg` retain Vizor Wallet's shield-Z and
circle-Z signs (Apache-2.0), as supplied by the prototype's
`lib/core/widgets/pool_badge.dart`. They are Flutter-only presentation assets;
the verified review facts select the sign, never address-prefix inference.
