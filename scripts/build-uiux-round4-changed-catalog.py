#!/usr/bin/env python3
"""Build the bounded Round 4 changed-screen overlay catalog.

This is deliberately not a new full catalog run. It preserves the immutable
256-key baseline by reference and overlays only final-source changed screens.
"""

from __future__ import annotations

import argparse
import hashlib
import html
import json
import os
import struct
from pathlib import Path

from PIL import Image, ImageDraw


SCHEMA = "vizor-vault.screen-catalog.v1"
BASELINE_COUNT = 256
BASELINE_KEY_SHA256 = "4a7b39440c090244fc1be07b43194ce63d612748433188b1a2bfed6eb4c5393f"
PRODUCT_REVISION = "bd4edb09a32eb5564e9b847cf4576d696f091968"
PIXEL_SIZES = {(1125, 2436), (960, 1704)}


def load(path: Path) -> dict:
    with path.open(encoding="utf-8") as stream:
        return json.load(stream)


def key(entry: dict) -> tuple[str, str]:
    return entry["flow"], entry["screen_id"]


def key_digest(keys: list[tuple[str, str]]) -> str:
    payload = json.dumps(keys, ensure_ascii=False, separators=(",", ":"))
    return hashlib.sha256(payload.encode()).hexdigest()


def png_size(path: Path) -> tuple[int, int]:
    with path.open("rb") as stream:
        header = stream.read(24)
    assert header[:8] == b"\x89PNG\r\n\x1a\n", path
    assert header[12:16] == b"IHDR", path
    return struct.unpack(">II", header[16:24])


def baseline_preview(entry: dict) -> str | None:
    value = entry.get("current_route_preview")
    if isinstance(value, str):
        return value
    for field in ("light", "dense_light", "dark", "dense_dark"):
        value = entry.get(field)
        if isinstance(value, str):
            return value
        if isinstance(value, list) and value:
            return value[0]
    return None


# Every overlay entry keeps the original immutable (flow, screen_id) identity.
# Patterns select complete scroll/inset evidence from the four bounded sources.
OVERLAYS = [
    ("Home", "home-ready", "core", ["home-ready-*", "ux-followup-migration-home-*", "ux-followup-application-settings-failed-home-*"], ["R4-04", "R4-06", "R4-07"]),
    ("First run", "storage-preparation", "core", ["storage-preparation-*"], ["R4-07"]),
    ("First run", "protection-pending", "core", ["protection-pending-*"], ["R4-07"]),
    ("Account connect", "account-connect-consent", "core", ["account-connect-consent-*"], ["R4-06", "R4-11"]),
    ("Settings", "recovery-warning", "core", ["recovery-warning-*"], ["R4-11"]),
    ("Settings", "settings", "followup", ["ux-followup-settings-*", "ux-followup-settings-about-*"], ["R4-08"]),
    ("Settings", "remove-intro", "followup", ["ux-followup-removal-idle-*"], ["R4-02"]),
    ("Settings", "remove-pending", "followup", ["ux-followup-removal-busy-*", "ux-followup-removal-unconfirmed-*", "ux-followup-removal-cleanup-uncertain-*"], ["R4-02"]),
    ("Errors and recovery", "request-error-camera-permission", "followup", ["ux-followup-request-camera-permission-*"], ["R4-03", "R4-04"]),
    ("Errors and recovery", "request-error-wrong-network", "followup", ["ux-followup-request-wrong-network-*"], ["R4-03", "R4-04"]),
    ("Errors and recovery", "vault-problem-inconsistent", "followup", ["ux-followup-storage-*", "ux-followup-storage-support-*"], ["R4-03", "R4-07"]),
    ("Home", "recovery-guide", "followup", ["ux-followup-recovery-support-*"], ["R4-03"]),
    ("Max send review", "max-send-review", "core", ["max-send-review-*"], ["R4-05", "R4-06", "R4-09", "R3-01"]),
    ("Batch and multiple recipients", "multiple-recipient-review", "request", ["multiple-recipient-review-*"], ["R4-05", "R4-06", "R3-01"]),
    ("Migration, Immediate and Private", "migration-review", "request", ["migration-immediate-single-review-*"], ["R4-05", "R4-06", "R4-10", "R3-01"]),
    ("Migration, Immediate and Private", "migration-authorizing", "request", ["migration-immediate-single-authorizing-*"], ["R4-10"]),
    ("Migration, Immediate and Private", "migration-response", "request", ["migration-immediate-single-response-*"], ["R4-13"]),
    ("Migration, Immediate and Private", "migration-private-round-1-review", "request", ["migration-private-round-1-review-*"], ["R4-05", "R4-06", "R4-10", "R3-01"]),
    ("Migration, Immediate and Private", "migration-private-round-1-authorizing", "request", ["migration-private-round-1-authorizing-*"], ["R4-10"]),
    ("Migration, Immediate and Private", "migration-private-round-1-response", "request", ["migration-private-round-1-response-*"], ["R4-01", "R4-13"]),
    ("Migration, Immediate and Private", "migration-private-round-2-review", "request", ["migration-private-round-2-review-*"], ["R4-05", "R4-06", "R4-10", "R3-01"]),
    ("Migration, Immediate and Private", "migration-private-round-2-authorizing", "request", ["migration-private-round-2-authorizing-*"], ["R4-10"]),
    ("Migration, Immediate and Private", "migration-private-round-2-response", "request", ["migration-private-round-2-response-*"], ["R4-13"]),
    ("Ordinary send", "ordinary-response", "request", ["ordinary-response-*"], ["R4-13"]),
    ("Ordinary send", "ordinary-verifying", "request", ["ordinary-verifying-*"], ["R4-03"]),
    ("Voting", "voting-round-2-review", "request", ["voting-round-2-review-*"], ["R4-05", "R4-06", "R4-07", "R3-01"]),
    ("Voting", "voting-round-2-response", "request", ["voting-round-2-response-*"], ["R4-13"]),
    ("Shielding", "shielding-details", "shielding", ["shielding-details-*"], ["R4-12"]),
    ("Shielding", "shielding-multiple-inputs-details", "shielding", ["shielding-multiple-inputs-details-*"], ["R4-12"]),
]


COVERAGE = {
    "R4-01": "Multi-round response title uses the action while Request n/m remains authoritative.",
    "R4-02": "Removal pending keeps progress and one keep-open instruction; preflight advice remains only before launch.",
    "R4-03": "Typed refusal/problem copy removes title repetition while preserving cause, fix location, and next action.",
    "R4-04": "Wrong-network and camera failures expose guarded Settings actions; failed system launch returns a bounded Home notice.",
    "R4-05": "Reassurance callouts keep title/icon; exposure warnings keep their descriptions.",
    "R4-06": "Repeated account/viewing chips are removed while the path and privacy consent remain.",
    "R4-07": "Redundant secondary explanation is removed from Home, preparation/protection, storage, account QR, and voting examples.",
    "R4-08": "Single-row Settings group headings and the redundant Testnet subtitle are removed.",
    "R4-09": "Zero-valued Max-send change row is omitted without changing totals.",
    "R4-10": "Immediate remains migration; private multi-round steps consistently use transfer/move language.",
    "R4-11": "Flutter consent keeps one exposure warning; native word screens remain an Advanced-owned supplement.",
    "R4-12": "Shielding Details says Spending from and preserves the exact verified amount; native labels remain separate.",
    "R4-13": "Compact response screens prioritize the QR and keep the countdown directly below it.",
    "R3-01": "Account labels and amount+ZEC captions stay nonbreaking at 200% without dropping exact values.",
}


def files_for(directory: Path, patterns: list[str]) -> list[Path]:
    files: list[Path] = []
    for pattern in patterns:
        files.extend(directory.glob(pattern))
    return sorted({path for path in files if path.suffix == ".png"})


def relative_link(output: Path, name: str, target: Path) -> None:
    link = output / name
    relative = os.path.relpath(target.resolve(), output.resolve())
    if link.is_symlink():
        assert os.readlink(link) == relative, (link, os.readlink(link), relative)
        return
    assert not link.exists(), link
    link.symlink_to(relative, target_is_directory=True)


def make_contact_sheet(entries: list[dict], output: Path) -> None:
    thumb_w, thumb_h, label_h = 180, 390, 54
    sheet = Image.new("RGB", (thumb_w * 2, (thumb_h + label_h) * len(entries)), "#10110f")
    draw = ImageDraw.Draw(sheet)
    for row, entry in enumerate(entries):
        for column, field in enumerate(("baseline_preview", "current_preview")):
            with Image.open(output / entry[field]) as image:
                image.thumbnail((thumb_w - 10, thumb_h - 10))
                x = column * thumb_w + (thumb_w - image.width) // 2
                y = row * (thumb_h + label_h)
                sheet.paste(image.convert("RGB"), (x, y))
        label = f"{entry['flow']} / {entry['screen_id']}"[:52]
        draw.text((6, row * (thumb_h + label_h) + thumb_h), label, fill="#f1f2ed")
    sheet.save(output / "changed-screen-overlay.jpg", quality=86, optimize=True)


def make_gallery(entries: list[dict], manifest: dict) -> str:
    cards = []
    for entry in entries:
        badges = "".join(f"<span>{html.escape(item)}</span>" for item in entry["fix_ids"])
        cards.append(
            "<article><header>"
            f"<small>{html.escape(entry['flow'])}</small><h2>{html.escape(entry['screen_id'])}</h2>"
            f"<div class='badges'>{badges}</div></header><div class='pair'>"
            f"<figure><img loading='lazy' src='{html.escape(entry['baseline_preview'])}'><figcaption>Baseline 256</figcaption></figure>"
            f"<figure><img loading='lazy' src='{html.escape(entry['current_preview'])}'><figcaption>Current {html.escape(manifest['production_revision'][:8])}</figcaption></figure>"
            f"</div><details><summary>{len(entry['captures'])} current PNGs · full scroll/insets</summary><ul>"
            + "".join(f"<li><a href='{html.escape(path)}'>{html.escape(Path(path).name)}</a></li>" for path in entry["captures"])
            + "</ul></details></article>"
        )
    return f"""<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Vizor Vault Round 4 changed-screen overlay</title><style>
:root{{color-scheme:dark;background:#10110f;color:#f1f2ed;font:14px/1.45 system-ui,sans-serif}}body{{margin:0;padding:24px}}h1{{margin:0 0 8px}}.summary{{max-width:88ch;color:#bfc5b9}}.grid{{display:grid;grid-template-columns:repeat(auto-fill,minmax(520px,1fr));gap:16px;margin-top:22px}}article{{background:#191b18;border:1px solid #343830;border-radius:14px;padding:14px;overflow:hidden}}h2{{font-size:16px;margin:4px 0}}small{{color:#a9d087}}.pair{{display:grid;grid-template-columns:1fr 1fr;gap:10px}}figure{{margin:0}}img{{width:100%;height:380px;object-fit:contain;background:#050505;border-radius:9px}}figcaption{{text-align:center;color:#bbc0b3}}.badges{{display:flex;gap:5px;flex-wrap:wrap;margin:8px 0}}.badges span{{background:#2b3028;border-radius:999px;padding:3px 7px;font-size:11px}}details{{margin-top:10px}}ul{{max-height:220px;overflow:auto;padding-left:20px}}a{{color:#b6d3c8}}
</style><body><h1>Vizor Vault Round 4 — changed-screen overlay</h1><p class="summary">{len(entries)} original catalog identities · {manifest['counts']['current_pngs']} current PNGs · immutable baseline 256 preserved by reference · exact 375×812/320×568 grid, DPR 3. Baseline is comparison context, not current evidence.</p><p><a href="changed-screen-overlay.jpg">Open compact contact sheet</a> · <a href="manifest.json">Open manifest</a></p><main class="grid">{''.join(cards)}</main></body></html>"""


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--baseline", type=Path, required=True)
    parser.add_argument("--core", type=Path, required=True)
    parser.add_argument("--followup", type=Path, required=True)
    parser.add_argument("--request", type=Path, required=True)
    parser.add_argument("--shielding", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--capture-harness-revision", required=True)
    args = parser.parse_args()

    baseline = load(args.baseline)
    assert baseline["schema"] == SCHEMA
    baseline_entries = {key(entry): entry for entry in baseline["entries"]}
    keys = sorted(baseline_entries)
    assert len(keys) == BASELINE_COUNT
    assert key_digest(keys) == BASELINE_KEY_SHA256

    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    sources = {
        "core": args.core.resolve(),
        "followup": args.followup.resolve(),
        "request": args.request.resolve(),
        "shielding": args.shielding.resolve(),
    }
    relative_link(output, "baseline256", args.baseline.parent)
    for name, directory in sources.items():
        relative_link(output, name, directory)

    entries = []
    referenced: set[Path] = set()
    for flow, screen_id, source, patterns, fix_ids in OVERLAYS:
        identity = (flow, screen_id)
        assert identity in baseline_entries, identity
        captures = files_for(sources[source], patterns)
        assert captures, identity
        referenced.update(captures)
        preview = next((path for path in captures if "375" in path.name and "light" in path.name), captures[0])
        old_preview = baseline_preview(baseline_entries[identity])
        assert old_preview, identity
        entries.append({
            "flow": flow,
            "screen_id": screen_id,
            "baseline_state": baseline_entries[identity].get("state"),
            "fix_ids": fix_ids,
            "baseline_preview": f"baseline256/{old_preview}",
            "current_preview": f"{source}/{preview.name}",
            "captures": [f"{source}/{path.name}" for path in captures],
            "capture_source": source,
        })

    invalid = [str(path) for path in referenced if png_size(path) not in PIXEL_SIZES]
    assert not invalid, invalid
    coverage = []
    for fix_id, summary in COVERAGE.items():
        mapped = [
            {"flow": entry["flow"], "screen_id": entry["screen_id"]}
            for entry in entries if fix_id in entry["fix_ids"]
        ]
        assert mapped, fix_id
        coverage.append({"id": fix_id, "status": "covered", "summary": summary, "original_catalog_keys": mapped})

    manifest = {
        "schema": SCHEMA,
        "catalog_kind": "round4_changed_screen_overlay",
        "generated": "2026-10-26",
        "production_revision": PRODUCT_REVISION,
        "capture_harness_revision": args.capture_harness_revision,
        "synthetic_only": True,
        "baseline_catalog": {
            "manifest": "baseline256/manifest.json",
            "production_revision": baseline["production_revision"],
            "round1_key_contract": {"count": BASELINE_COUNT, "sha256": BASELINE_KEY_SHA256, "preserved": True},
            "usage": "comparison reference only; current claims come from the bounded overlay captures",
        },
        "viewports": [
            {"width": 375, "height": 812, "text_scale": 1, "themes": ["light", "dark"], "device_pixel_ratio": 3},
            {"width": 320, "height": 568, "text_scale": 2, "themes": ["light", "dark"], "device_pixel_ratio": 3},
        ],
        "details_contract": {"full_scroll_extent": True, "bottom_insets": [34, 48], "shielding_recaptured_on_final_source": True},
        "capture_sources": {
            "core": {"path": "core", "product_revision": PRODUCT_REVISION, "states": 6},
            "followup": {"path": "followup", "product_revision": PRODUCT_REVISION, "states": 14},
            "shielding": {"path": "shielding", "product_revision": PRODUCT_REVISION, "states": 2},
            "request": {
                "path": "request",
                "product_revision": PRODUCT_REVISION,
                "embedded_source_label": "60393470-followup-working-tree",
                "attribution": "Captured from the final product working tree immediately before it was committed as bd4edb09; the embedded label is a stale harness constant. The later 12c1fc83 commit changes capture-grid tooling only.",
                "historical_94_reused": False,
            },
        },
        "retired_or_mapped": [
            {"flow": "Address check", "screen_id": "address-check-ready", "status": "retired_standalone_harness_state", "replacement": "Home single Scan request action"},
            {"flow": "Address check", "screen_id": "address-check-scan", "status": "retired_standalone_harness_state", "replacement": "neutral unified scanner"},
        ],
        "native_placeholders": {
            "status": "pending_advanced_supplement",
            "linked_manifest": None,
            "scope": ["R4-11", "R4-12", "NN-02", "N12"],
            "note": "No native pixels, simulator, emulator, or device evidence is duplicated or claimed by this Flutter overlay.",
        },
        "excluded_inputs": [
            "round4-layout-copy-followup-20261026 (wrong 390x844/320x740 grid)",
            "round4-layout-copy-followup-exact-grid-20261026 (partial 54-PNG run)",
            "round4-layout-copy-20261025 (historical 94-PNG source set; superseded here)",
        ],
        "coverage": coverage,
        "counts": {"overlay_entries": len(entries), "current_pngs": len(referenced), "covered_fix_ids": len(coverage), "uncovered_flutter_fix_ids": 0},
        "uncovered": [],
        "entries": entries,
    }
    (output / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    (output / "gallery.html").write_text(make_gallery(entries, manifest), encoding="utf-8")
    make_contact_sheet(entries, output)
    print(json.dumps(manifest["counts"], indent=2))


if __name__ == "__main__":
    main()
