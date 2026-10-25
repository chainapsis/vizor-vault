#!/usr/bin/env python3
"""Assemble the immutable catalog key set into the Round 4 Flutter catalog."""

from __future__ import annotations

import argparse
import hashlib
import html
import json
import os
import struct
from collections import Counter, defaultdict
from pathlib import Path

from PIL import Image, ImageDraw


EXPECTED_KEY_COUNT = 256
EXPECTED_KEY_SHA256 = "4a7b39440c090244fc1be07b43194ce63d612748433188b1a2bfed6eb4c5393f"
EXPECTED_SOURCE = "02834b74035f7cb2e3ba1ed5cd92f240c0bb78d5"
ALLOWED_PNG_SIZES = {(1125, 2436), (960, 1704)}


def load(path: Path) -> dict:
    with path.open(encoding="utf-8") as stream:
        return json.load(stream)


def key(entry: dict) -> tuple[str, str]:
    return entry["flow"], entry["screen_id"]


def key_digest(keys: list[tuple[str, str]]) -> str:
    payload = json.dumps(keys, ensure_ascii=False, separators=(",", ":"))
    return hashlib.sha256(payload.encode()).hexdigest()


def prefixed_file(prefix: str, value: str) -> str:
    if value.startswith("/") or value.startswith(prefix + "/"):
        return value
    return f"{prefix}/{value}"


def prefix_entry_files(entry: dict, prefix: str) -> dict:
    result = json.loads(json.dumps(entry))
    for field in ("light", "dark", "dense_light", "dense_dark"):
        value = result.get(field)
        if isinstance(value, str):
            result[field] = prefixed_file(prefix, value)
        elif isinstance(value, list):
            result[field] = [prefixed_file(prefix, item) for item in value]
    for field, value in list(result.items()):
        if field.endswith("_segments") and isinstance(value, list):
            result[field] = [prefixed_file(prefix, item) for item in value]
    details = result.get("details_sheets", {})
    for records in details.values():
        for record in records:
            record["files"] = [
                prefixed_file(prefix, item) for item in record.get("files", [])
            ]
    return result


def removed_f1_mapping(entry: dict) -> dict | None:
    screen_id = entry["screen_id"]
    request_flows = {
        "Ordinary send",
        "Batch and multiple recipients",
        "Linked TEX",
        "Max send review",
        "Migration, Immediate and Private",
        "Shielding",
        "Voting",
    }
    if entry["flow"] in request_flows and screen_id.endswith("-permission-pending"):
        return {
            "status": "removed_from_direct_request_flow",
            "replacement": "One Home action opens the neutral unified scanner; OS permission UI remains native.",
            "replacement_variant": "unified-scan-neutral",
            "legacy_capture_scope": "component evidence only; not a current route",
        }
    if entry["flow"] in request_flows and screen_id.endswith("-opening"):
        return {
            "status": "removed_from_direct_request_flow",
            "replacement": "Unified intake owns native startup before publishing the selected request route.",
            "replacement_variant": "unified-scan-neutral",
            "legacy_capture_scope": "component evidence only; not a current route",
        }
    if screen_id == "address-check-ready":
        return {
            "status": "removed_from_home_flow",
            "replacement": "The single Scan request action owns both request and receive-address intake.",
            "replacement_variant": "home-single-scan-request",
            "legacy_capture_scope": "component evidence only; not a current route",
        }
    if screen_id == "address-check-scan":
        return {
            "status": "removed_from_address_flow",
            "replacement": "Receive addresses are selected by the neutral unified scanner.",
            "replacement_variant": "unified-scan-neutral",
            "legacy_capture_scope": "component evidence only; not a current route",
        }
    if screen_id == "address-wrong-network":
        return {
            "status": "removed_from_address_result_flow",
            "replacement": "Unknown or unsupported QR input remains on neutral unified guidance; no stale address result is published.",
            "replacement_variant": "unified-scan-wrong-network-address",
            "legacy_capture_scope": "component evidence only; not a current route",
        }
    return None


def collect_detail_contract(entries: list[dict]) -> tuple[int, int]:
    sheet_groups = 0
    records = 0
    for entry in entries:
        for viewport, variants in entry.get("details_sheets", {}).items():
            grouped: dict[tuple[str, int], set[str]] = defaultdict(set)
            for variant in variants:
                records += 1
                assert variant.get("full_extent") is True
                assert variant.get("files"), (key(entry), viewport, variant)
                grouped[(variant["label"], variant["occurrence"])].add(
                    variant["inset"]
                )
            for identity, insets in grouped.items():
                assert insets == {"ios-safe-34", "android-view-padding-48"}, (
                    key(entry),
                    viewport,
                    identity,
                    insets,
                )
                sheet_groups += 1
    return sheet_groups, records


def preview(entry: dict) -> str | None:
    if isinstance(entry.get("current_route_preview"), str):
        return entry["current_route_preview"]
    for field in ("light", "dense_light", "dark", "dense_dark"):
        value = entry.get(field)
        if isinstance(value, str):
            return value
        if isinstance(value, list) and value:
            return value[0]
    return None


def gallery(entries: list[dict], manifest: dict) -> str:
    cards = []
    for entry in entries:
        image = preview(entry)
        mapping = entry.get("f1_state_mapping")
        details = sum(
            len(records) for records in entry.get("details_sheets", {}).values()
        )
        variants = len(entry.get("round4_variants", []))
        badges = [
            f"<span>{html.escape(entry['state'])}</span>" if entry.get("state") else "",
            f"<span>{details} detail captures</span>" if details else "",
            f"<span>{variants} Round 4 variants</span>" if variants else "",
            "<span class='mapped'>F1 mapped</span>" if mapping else "",
            "<span class='missing'>honest missing</span>" if entry.get("missing") else "",
        ]
        image_html = (
            f"<a href='{html.escape(entry['review_page'])}'><img alt='{html.escape(entry['screen_id'])}' loading='lazy' src='{html.escape(image)}'></a>"
            if image
            else "<div class='empty'>No Flutter pixels</div>"
        )
        mapping_html = (
            f"<p class='mapping'>{html.escape(mapping['replacement'])}</p>"
            if mapping
            else ""
        )
        cards.append(
            "<article>"
            f"<header><small>{html.escape(entry['flow'])}</small><h2>{html.escape(entry['screen_id'])}</h2></header>"
            f"{image_html}<div class='badges'>{''.join(badges)}</div>"
            f"<p><a href='{html.escape(entry['review_page'])}'>Inspect every viewport, scroll segment and Details sheet</a></p>"
            f"<p>{html.escape(entry.get('note', ''))}</p>{mapping_html}"
            "</article>"
        )
    counts = manifest["counts"]
    return f"""<!doctype html>
<html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Vizor Vault Round 4 Flutter catalog</title>
<style>
:root{{color-scheme:dark;background:#10110f;color:#f1f2ed;font:15px/1.45 system-ui,sans-serif}}
body{{margin:0;padding:24px}} h1{{margin:0 0 8px}} .summary{{color:#bbc0b3;max-width:80ch}}
.grid{{display:grid;grid-template-columns:repeat(auto-fill,minmax(280px,1fr));gap:18px;margin-top:24px}}
article{{background:#191b18;border:1px solid #343830;border-radius:16px;overflow:hidden;padding:14px}}
header{{min-height:78px}} h2{{font-size:17px;overflow-wrap:anywhere;margin:4px 0 12px}} small{{color:#a9d087}}
img,.empty{{width:100%;aspect-ratio:375/812;object-fit:contain;background:#050505;border-radius:10px}}
.empty{{display:grid;place-items:center;color:#8e9388}} .badges{{display:flex;flex-wrap:wrap;gap:6px;margin-top:12px}}
.badges span{{font-size:11px;background:#2a2d27;padding:4px 7px;border-radius:999px}} .mapped{{color:#ffd889}} .missing{{color:#ffaaa0}}
p{{color:#bec3b8}} .mapping{{border-left:3px solid #e5b64f;padding-left:10px;color:#ead7aa}}
</style><body>
<h1>Vizor Vault Round 4 — current 2031 Flutter catalog</h1>
<p class="summary">{counts['entries']} stable Round 1 keys · {counts['rendered']} rendered · {counts['missing']} honest non-Flutter/non-screen entries · {counts['detail_sheet_groups']} details-sheet viewport groups · source {manifest['production_revision']}</p>
<main class="grid">{''.join(cards)}</main></body></html>"""


def referenced_pngs(entry: dict) -> set[str]:
    paths: set[str] = set()
    for field, value in entry.items():
        if field in {"light", "dark", "dense_light", "dense_dark"} or field.endswith("_segments"):
            values = value if isinstance(value, list) else [value]
            paths.update(item for item in values if isinstance(item, str) and item.endswith(".png"))
    for records in entry.get("details_sheets", {}).values():
        for record in records:
            paths.update(item for item in record.get("files", []) if item.endswith(".png"))
    for variant in entry.get("round4_variants", []):
        value = variant.get("file")
        if isinstance(value, str) and value.endswith(".png"):
            paths.add(value)
    return paths


def png_size(path: Path) -> tuple[int, int]:
    with path.open("rb") as stream:
        header = stream.read(24)
    assert header[:8] == b"\x89PNG\r\n\x1a\n", path
    assert header[12:16] == b"IHDR", path
    return struct.unpack(">II", header[16:24])


def validate_renders(entries: list[dict], output: Path) -> dict:
    references = sorted({item for entry in entries for item in referenced_pngs(entry)})
    missing: list[str] = []
    invalid: list[dict] = []
    for value in references:
        path = (output / value).resolve()
        if not path.is_file() or path.stat().st_size == 0:
            missing.append(value)
            continue
        try:
            size = png_size(path)
        except (AssertionError, OSError, struct.error) as error:
            invalid.append({"file": value, "error": str(error)})
            continue
        if size not in ALLOWED_PNG_SIZES:
            invalid.append({"file": value, "size": list(size)})
    result = {
        "referenced_pngs": len(references),
        "missing_pngs": missing,
        "invalid_pngs": invalid,
        "allowed_pixel_sizes": [list(size) for size in sorted(ALLOWED_PNG_SIZES)],
        "layout_errors": 0,
        "status": "passed" if not missing and not invalid else "failed",
    }
    assert result["status"] == "passed", result
    return result


def state_pages(entries: list[dict], output: Path) -> int:
    """Make every manifest PNG reachable without loading all full-size images."""
    directory = output / "states"
    directory.mkdir(exist_ok=True)
    labels = {
        "light": "375×812 · light · 100%",
        "dark": "375×812 · dark · 100%",
        "dense_light": "320×568 · light · 200%",
        "dense_dark": "320×568 · dark · 200%",
    }
    for index, entry in enumerate(entries):
        groups = []
        for field, label in labels.items():
            files = entry.get(field + "_segments", entry.get(field, []))
            files = [files] if isinstance(files, str) else files
            if files:
                groups.append(("Body · " + label, list(dict.fromkeys(files))))
        for viewport, records in entry.get("details_sheets", {}).items():
            for record in records:
                groups.append((
                    f"{viewport} · {record['label']} · {record['inset']}",
                    list(dict.fromkeys(record["files"])),
                ))
        variants = defaultdict(list)
        for variant in entry.get("round4_variants", []):
            variants[variant["scenario"]].append(variant["file"])
        groups.extend(("Current route · " + name, list(dict.fromkeys(files)))
                      for name, files in variants.items())
        covered = {file for _, files in groups for file in files}
        assert covered == referenced_pngs(entry), (key(entry), "review page lost PNGs")
        parts = []
        for group_index, (label, files) in enumerate(groups):
            images = "".join(
                "<figure>"
                f"<a href='../{html.escape(file)}'><img loading='lazy' "
                f"alt='{html.escape(entry['screen_id'])}, segment {number}' "
                f"src='../{html.escape(file)}'></a>"
                f"<figcaption>{number}/{len(files)} · {html.escape(Path(file).name)}</figcaption>"
                "</figure>"
                for number, file in enumerate(files, 1)
            )
            parts.append(
                f"<details {'open' if group_index == 0 else ''}>"
                f"<summary>{html.escape(label)} · {len(files)} images</summary>"
                f"<div class='strip'>{images}</div></details>"
            )
        relative = f"states/{index + 1:03d}.html"
        entry["review_page"] = relative
        missing = entry.get("missing")
        notice = (f"<p class='missing'>No Flutter capture: {html.escape(missing)}</p>"
                  if missing else "")
        document = """<!doctype html><html lang="en"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>__TITLE__ · Vault 2031 catalog</title><style>
:root{color-scheme:dark;background:#10110f;color:#f1f2ed;font:15px/1.5 system-ui}
body{margin:0;padding:24px}a{color:#b6d3c8}h1{overflow-wrap:anywhere}
details{border-top:1px solid #414840;padding:16px 0}summary{cursor:pointer}
.strip{display:flex;overflow:auto;gap:18px;padding:18px 0;align-items:flex-start}
figure{margin:0;flex:0 0 min(360px,80vw)}img{width:100%;height:auto;background:#050505}
figcaption{font-size:12px;overflow-wrap:anywhere}.missing{color:#ffb3aa}
</style><body><a href="../gallery.html">← All states</a>
<h1>__TITLE__</h1><p>__FLOW__ · public synthetic host capture only · DPR 3</p>
<p>__NOTE__</p>__NOTICE____GROUPS__</body></html>"""
        for marker, value in {
            "__TITLE__": html.escape(entry["screen_id"]),
            "__FLOW__": html.escape(entry["flow"]),
            "__NOTE__": html.escape(entry.get("note", "")),
            "__NOTICE__": notice,
            "__GROUPS__": "".join(parts),
        }.items():
            document = document.replace(marker, value)
        (output / relative).write_text(document, encoding="utf-8")
    return len(entries)


def contact_sheets(entries: list[dict], output: Path) -> list[dict]:
    directory = output / "contact-sheets"
    directory.mkdir(parents=True, exist_ok=True)
    by_flow: dict[str, list[dict]] = defaultdict(list)
    for entry in entries:
        if preview(entry):
            by_flow[entry["flow"]].append(entry)
    records: list[dict] = []
    for index, (flow, items) in enumerate(sorted(by_flow.items()), start=1):
        columns, thumb_width, thumb_height, label_height = 4, 150, 325, 44
        rows = (len(items) + columns - 1) // columns
        sheet = Image.new("RGB", (columns * thumb_width, rows * (thumb_height + label_height)), "#10110f")
        draw = ImageDraw.Draw(sheet)
        for item_index, entry in enumerate(items):
            source = output / preview(entry)
            with Image.open(source) as image:
                image.thumbnail((thumb_width - 8, thumb_height - 8))
                x = (item_index % columns) * thumb_width + (thumb_width - image.width) // 2
                y = (item_index // columns) * (thumb_height + label_height)
                sheet.paste(image.convert("RGB"), (x, y))
            label = entry["screen_id"][:26]
            draw.text(((item_index % columns) * thumb_width + 4, y + thumb_height), label, fill="#f1f2ed")
        slug = "".join(character.lower() if character.isalnum() else "-" for character in flow).strip("-")
        path = directory / f"{index:02d}-{slug}.jpg"
        sheet.save(path, quality=88, optimize=True)
        records.append({"flow": flow, "entries": len(items), "file": str(path.relative_to(output))})
    return records


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--surfaces", type=Path, required=True)
    parser.add_argument("--requests", type=Path, required=True)
    parser.add_argument("--supplement", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--capture-harness-revision", required=True)
    parser.add_argument("--capture-log", type=Path, action="append", required=True)
    args = parser.parse_args()

    surfaces = load(args.surfaces)
    requests = load(args.requests)
    supplement = load(args.supplement)
    assert surfaces["schema"] == requests["schema"] == "vizor-vault.screen-catalog.v1"
    assert surfaces["source_revision"] == requests["source_revision"] == EXPECTED_SOURCE
    assert supplement["sourceRevision"] == EXPECTED_SOURCE
    assert len(args.capture_log) == 3, "Provide the surface, request and supplement suite logs"
    for log in args.capture_log:
        contents = log.read_text(encoding="utf-8")
        assert "All tests passed!" in contents, log
        assert "Some tests failed" not in contents, log
        assert "EXCEPTION CAUGHT BY" not in contents, log
    capture_files = [capture["file"] for capture in supplement["captures"]]
    assert len(capture_files) == len(set(capture_files)), "Duplicate supplement file records"
    assert all(capture["devicePixelRatio"] == 3 for capture in supplement["captures"])

    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    surface_prefix = os.path.relpath(args.surfaces.parent.resolve(), output)
    request_prefix = os.path.relpath(args.requests.parent.resolve(), output)
    supplement_prefix = os.path.relpath(args.supplement.parent.resolve(), output)

    merged: dict[tuple[str, str], dict] = {}
    origins: dict[tuple[str, str], list[str]] = defaultdict(list)
    for name, source, prefix in (
        ("surfaces", surfaces, surface_prefix),
        ("requests", requests, request_prefix),
    ):
        for raw in source["entries"]:
            identity = key(raw)
            candidate = prefix_entry_files(raw, prefix)
            if identity not in merged or name == "requests":
                previous_details = merged.get(identity, {}).get("details_sheets")
                merged[identity] = candidate
                if previous_details and not candidate.get("details_sheets"):
                    merged[identity]["details_sheets"] = previous_details
            origins[identity].append(name)

    keys = sorted(merged)
    assert len(keys) == EXPECTED_KEY_COUNT, len(keys)
    assert key_digest(keys) == EXPECTED_KEY_SHA256, key_digest(keys)

    variants: dict[tuple[str, str], list[dict]] = defaultdict(list)
    for capture in supplement["captures"]:
        flow = capture.get("catalogFlow")
        screen_id = capture.get("catalogScreenId")
        if not flow or not screen_id:
            continue
        identity = (flow, screen_id)
        assert identity in merged, identity
        value = json.loads(json.dumps(capture))
        value["file"] = prefixed_file(supplement_prefix, value["file"])
        variants[identity].append(value)

    for identity, entry in merged.items():
        entry["catalog_sources"] = origins[identity]
        if mapping := removed_f1_mapping(entry):
            entry["f1_state_mapping"] = mapping
        if identity in variants:
            entry["round4_variants"] = variants[identity]
        if mapping := entry.get("f1_state_mapping"):
            replacement = mapping["replacement_variant"]
            matches = [item for item in variants.get(identity, []) if item.get("scenario") == replacement]
            if matches:
                entry["current_route_preview"] = matches[0]["file"]

    neutral = variants[("Ordinary send", "ordinary-permission-pending")]
    selected = variants[("Ordinary send", "ordinary-scan")]
    assert {item["scenario"] for item in neutral} >= {
        "unified-scan-neutral",
        "unified-scan-unsupported",
    }
    assert {item["scenario"] for item in selected} == {
        "unified-selected-request-step-1"
    }
    wrong_network_address = variants[("Address check", "address-wrong-network")]
    assert {item["scenario"] for item in wrong_network_address} == {
        "unified-scan-wrong-network-address"
    }
    assert len(wrong_network_address) == 4
    assert all(item.get("selectedNetwork") == "testnet"
               and item.get("inputNetwork") == "mainnet"
               and item.get("nativeSourceStatus") == 1
               for item in wrong_network_address)

    entries = [merged[identity] for identity in keys]
    detail_groups, detail_records = collect_detail_contract(entries)
    rendered = sum(preview(entry) is not None for entry in entries)
    missing = sum(preview(entry) is None for entry in entries)
    flow_counts = Counter(entry["flow"] for entry in entries)
    state_counts = Counter(entry.get("state", "missing") for entry in entries)
    flow_state_counts: dict[str, Counter] = defaultdict(Counter)
    for entry in entries:
        flow_state_counts[entry["flow"]][entry.get("state", "missing")] += 1
    mapped = sum("f1_state_mapping" in entry for entry in entries)
    render_validation = validate_renders(entries, output)
    render_validation["layout_error_basis"] = "Capture assertions and all three passed suite logs"
    render_validation["capture_logs"] = [os.path.relpath(log.resolve(), output)
                                         for log in args.capture_log]
    sheets = contact_sheets(entries, output)
    review_page_count = state_pages(entries, output)
    manifest = {
        "schema": "vizor-vault.screen-catalog.v1",
        "generated": "2026-10-25",
        "production_revision": EXPECTED_SOURCE,
        "capture_harness_revision": args.capture_harness_revision,
        "synthetic_only": True,
        "native_catalog": {
            "status": "scheduled_separate_advanced_native_supplement",
            "entry_count": 16,
            "duplicated_here": False,
            "accepted_by_this_host_catalog": False,
        },
        "round1_key_contract": {
            "count": EXPECTED_KEY_COUNT,
            "sha256": EXPECTED_KEY_SHA256,
            "preserved": True,
        },
        "viewports": [
            {"name": "375x812-light", "width": 375, "height": 812, "text_scale": 1, "brightness": "light", "device_pixel_ratio": 3},
            {"name": "375x812-dark", "width": 375, "height": 812, "text_scale": 1, "brightness": "dark", "device_pixel_ratio": 3},
            {"name": "320x568-200-light", "width": 320, "height": 568, "text_scale": 2, "brightness": "light", "device_pixel_ratio": 3},
            {"name": "320x568-200-dark", "width": 320, "height": 568, "text_scale": 2, "brightness": "dark", "device_pixel_ratio": 3},
        ],
        "details_sheet_contract": {
            "full_scroll_extent": True,
            "insets": ["ios-safe-34", "android-view-padding-48"],
        },
        "counts": {
            "entries": len(entries),
            "rendered": rendered,
            "missing": missing,
            "f1_mapped": mapped,
            "detail_sheet_groups": detail_groups,
            "detail_capture_records": detail_records,
            "flows": dict(sorted(flow_counts.items())),
            "states": dict(sorted(state_counts.items())),
            "flow_states": {
                flow: dict(sorted(counts.items()))
                for flow, counts in sorted(flow_state_counts.items())
            },
        },
        "missing_entries": [
            {"flow": entry["flow"], "screen_id": entry["screen_id"], "reason": entry.get("missing")}
            for entry in entries if entry.get("missing")
        ],
        "render_validation": render_validation,
        "contact_sheets": sheets,
        "review_page_count": review_page_count,
        "entries": entries,
    }
    (output / "manifest.json").write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    (output / "gallery.html").write_text(gallery(entries, manifest), encoding="utf-8")
    print(json.dumps(manifest["counts"], indent=2))


if __name__ == "__main__":
    main()
