#!/usr/bin/env python3
"""Render approved SVG exports with their filters, without a runtime SVG parser.

Development only: Pillow and resvg-py 0.3.2 (resvg 0.46.0). Set
VAULT_RESVG_PYTHON to that environment's Python; Pillow is used by this script.
SVG source bytes are kept intact. Flutter selects the lossless 1x/2x/3x assets.
"""
from pathlib import Path
import hashlib
import io
import json
import os
import subprocess
import sys
import xml.etree.ElementTree as ET
from PIL import Image, __version__ as pillow_version

ROOT = Path(__file__).resolve().parents[1]
ASSETS = ROOT / 'app/assets/figma'


def sha(data):
    return hashlib.sha256(data).hexdigest()


def main():
    if pillow_version != '11.3.0':
        raise SystemExit(f'Unexpected Pillow version: {pillow_version}')
    python = os.environ.get('VAULT_RESVG_PYTHON', sys.executable)
    version = subprocess.check_output([python, '-c',
        'import resvg_py; print(resvg_py.__version__, resvg_py.__resvg_version__)'], text=True).strip()
    if version != '0.3.2 0.46.0':
        raise SystemExit(f'Unexpected development renderer: {version}')
    entries = []
    for source in sorted((ASSETS / 'source').glob('*.svg')):
        svg = ET.fromstring(source.read_bytes())
        entry = dict(source=source.name, source_sha256=sha(source.read_bytes()),
                     width=float(svg.attrib['width']), height=float(svg.attrib['height']), variants=[])
        for scale in [1, 2, 3]:
            png = subprocess.check_output([python, '-c',
                'import resvg_py,sys; sys.stdout.buffer.write(resvg_py.svg_to_bytes(svg_path=sys.argv[1], zoom=int(sys.argv[2]), skip_system_fonts=True))',
                str(source), str(scale)])
            image = Image.open(io.BytesIO(png)).convert('RGBA')
            destination = ASSETS / ('' if scale == 1 else f'{scale}.0x') / (source.stem + '.webp')
            destination.parent.mkdir(exist_ok=True)
            image.save(destination, 'WEBP', lossless=True, exact=True)
            decoded = Image.open(destination).convert('RGBA')
            if decoded.size != image.size or decoded.tobytes() != image.tobytes():
                raise SystemExit(f'Lossless conversion changed pixels: {destination}')
            entry['variants'].append(dict(scale=scale, size=list(image.size),
                file=str(destination.relative_to(ASSETS)), sha256=sha(destination.read_bytes()),
                rgba_sha256=sha(image.tobytes())))
        entries.append(entry)
    bitmaps = []
    for source in sorted((ROOT / 'design/figma-ui/source').glob('*.png')):
        image = Image.open(source).convert('RGBA')
        destination = ASSETS / (source.stem + '.webp')
        image.save(destination, 'WEBP', lossless=True, exact=True)
        decoded = Image.open(destination).convert('RGBA')
        if decoded.size != image.size or decoded.tobytes() != image.tobytes():
            raise SystemExit(f'Lossless conversion changed pixels: {destination}')
        bitmaps.append(dict(source=str(source.relative_to(ROOT)),
            source_sha256=sha(source.read_bytes()), file=destination.name,
            size=list(image.size), sha256=sha(destination.read_bytes()),
            rgba_sha256=sha(image.tobytes())))
    (ROOT / 'design/figma-ui/manifest.json').write_text(json.dumps(dict(renderer='resvg-py '+version,
        entries=entries, bitmaps=bitmaps), indent=2) + '\n')
    print(f'Rendered {len(entries)} unchanged SVG sources at 1x, 2x and 3x; lossless pixels verified.')


if __name__ == '__main__':
    main()
