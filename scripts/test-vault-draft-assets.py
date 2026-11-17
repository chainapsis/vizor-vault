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
assert {Path(e['source']).stem for e in manifest['bitmaps']} == {'how-wallet-icon'}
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
print(f'PASS: {len(expected)} SVG sources, {len(expected) * 3} density variants and {len(manifest["bitmaps"])} lossless bitmap')
