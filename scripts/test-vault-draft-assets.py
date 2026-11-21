#!/usr/bin/env python3
"""Verify the committed SVG source, all density variants and lossless pixels."""
import hashlib
import json
from pathlib import Path
import xml.etree.ElementTree as ET
from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
assets = ROOT / 'app/assets/figma'
manifest = json.loads((ROOT / 'design/figma-ui/manifest.json').read_text())
assert manifest['renderer'] == 'resvg-py 0.3.2 0.46.0'
expected = {'welcome-logo', 'home-dial-ticks', 'home-dial-ring', 'icon-qr',
            'home-lock-shackle', 'home-lock-body', 'home-lock-highlight',
            'icon-cog', 'icon-link', 'icon-shield-outline', 'icon-cross', 'icon-flashlight-on',
            'icon-chevron-left', 'how-online-badge', 'how-offline-badge',
            'how-arrow-down', 'how-arrow-up', 'ready-outer-circle',
            'ready-inner-circle', 'ready-shield'}
assert {Path(e['source']).stem for e in manifest['entries']} == expected
assert {p.stem for p in (assets / 'source').glob('*.svg')} == expected
for entry in manifest['entries']:
    source = assets / 'source' / entry['source']
    assert hashlib.sha256(source.read_bytes()).hexdigest() == entry['source_sha256']
    svg = ET.fromstring(source.read_bytes())
    assert (float(svg.get('width')), float(svg.get('height'))) == (entry['width'], entry['height'])
    assert [v['scale'] for v in entry['variants']] == [1, 2, 3]
    for variant in entry['variants']:
        image_path = assets / variant['file']
        assert image_path.stat().st_size > 0
        assert hashlib.sha256(image_path.read_bytes()).hexdigest() == variant['sha256']
        image = Image.open(image_path).convert('RGBA')
        assert list(image.size) == variant['size']
        assert hashlib.sha256(image.tobytes()).hexdigest() == variant['rgba_sha256']
assert {Path(e['source']).stem for e in manifest['bitmaps']} == {
    'home-castle', 'how-wallet-icon', 'setup-phones', 'readiness-light'}
for entry in manifest['bitmaps']:
    source = ROOT / entry['source']
    assert hashlib.sha256(source.read_bytes()).hexdigest() == entry['source_sha256']
    original = Image.open(source).convert('RGBA')
    output = assets / entry['file']
    assert hashlib.sha256(output.read_bytes()).hexdigest() == entry['sha256']
    decoded = Image.open(output).convert('RGBA')
    assert list(decoded.size) == entry['size']
    assert decoded.tobytes() == original.tobytes()
    assert hashlib.sha256(decoded.tobytes()).hexdigest() == entry['rgba_sha256']
# Check the exact launcher slots consumed by each platform.
icon_dir = ROOT / 'app/ios/Runner/Assets.xcassets/AppIcon.appiconset'
catalog = json.loads((icon_dir / 'Contents.json').read_text())['images']
for slot in catalog:
    size = round(float(slot['size'].split('x')[0]) * int(slot['scale'][:-1]))
    icon = Image.open(icon_dir / slot['filename'])
    assert icon.size == (size, size) and icon.mode == 'RGB'
    assert icon.getpixel((0, 0)) == (58, 58, 58)

resources = ROOT / 'app/android/app/src/main/res'
for density, size in [('mdpi', 48), ('hdpi', 72), ('xhdpi', 96), ('xxhdpi', 144), ('xxxhdpi', 192)]:
    icon = Image.open(resources / f'mipmap-{density}/ic_launcher.png')
    assert icon.size == (size, size) and icon.getpixel((0, 0)) == (58, 58, 58)
foreground = Image.open(resources / 'drawable-xxxhdpi/vault_launcher_mark.png')
assert foreground.size == (432, 432)
alpha = foreground.getchannel('A')
assert alpha.getextrema() == (0, 255)
# All visible ink must fit the adaptive icon's central 66dp safe circle.
assert all((x + .5 - 216) ** 2 + (y + .5 - 216) ** 2 <= 132 ** 2
           for y in range(432) for x in range(432) if alpha.getpixel((x, y)))
print(f'PASS: {len(expected)} SVG sources, {len(expected) * 3} density variants, '
      f'{len(manifest["bitmaps"])} lossless bitmaps and both launcher icon sets')
