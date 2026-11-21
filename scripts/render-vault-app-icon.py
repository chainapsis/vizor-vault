#!/usr/bin/env python3
"""Render the public Vault branding from the original Figma vector.

Run with: uv run --python 3.12 --with resvg-py==0.3.2 --with Pillow==11.3.0 python scripts/render-vault-app-icon.py
"""
from io import BytesIO
import json
from pathlib import Path

from PIL import Image
import resvg_py

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "design/figma-ui/source/vault-lock.svg"
IOS = ROOT / "app/ios/Runner/Assets.xcassets/AppIcon.appiconset"
ANDROID = ROOT / "app/android/app/src/main/res"
BACKGROUND = "#3a3a3a"


def lock_layer(pixels):
    # The mark's own size and position inside the Figma 50 x 50 App Icon.
    scale = pixels / 50
    png = resvg_py.svg_to_bytes(svg_path=str(SOURCE), width=round(26.7861 * scale),
                                height=round(36.499 * scale), skip_system_fonts=True)
    mark = Image.open(BytesIO(png)).convert("RGBA")
    layer = Image.new("RGBA", (pixels, pixels))
    layer.alpha_composite(mark, (round(11.61 * scale), round(6.25 * scale)))
    return layer


def main():
    layer = lock_layer(2048)
    master = Image.new("RGB", layer.size, BACKGROUND)
    master.paste(layer, mask=layer.getchannel("A"))

    def tile(size):
        return master.resize((size, size), Image.Resampling.LANCZOS)

    # Several idioms share filenames in the asset catalog.
    for item in json.loads((IOS / "Contents.json").read_text())["images"]:
        size = round(float(item["size"].split("x")[0]) * int(item["scale"][:-1]))
        tile(size).save(IOS / item["filename"])

    for density, size in (("mdpi", 48), ("hdpi", 72), ("xhdpi", 96),
                          ("xxhdpi", 144), ("xxxhdpi", 192)):
        tile(size).save(ANDROID / f"mipmap-{density}/ic_launcher.png")

    # Android masks a 108dp viewport; the 72dp tile keeps all ink inside
    # the central 66dp safe circle. The system supplies the charcoal ground.
    foreground = Image.new("RGBA", (432, 432))
    foreground.alpha_composite(layer.resize((288, 288), Image.Resampling.LANCZOS), (72, 72))
    foreground.save(ANDROID / "drawable-xxxhdpi/vault_launcher_mark.png")
    symbol = layer.crop(layer.getbbox())
    symbol.thumbnail((256, 344), Image.Resampling.LANCZOS)
    symbol.save(ROOT / "app/assets/marks/vault-lock-symbol.webp", lossless=True, exact=True)
    tile(320).save(ROOT / "app/assets/marks/vault-lock.webp", lossless=True, exact=True)


if __name__ == "__main__":
    main()
