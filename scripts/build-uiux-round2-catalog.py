#!/usr/bin/env python3
"""Assemble the immutable Round 1 key set into the Round 2 Flutter catalog."""

from __future__ import annotations

import argparse
import hashlib
import html
import json
import os
from collections import Counter, defaultdict
from pathlib import Path


EXPECTED_KEY_COUNT = 256
EXPECTED_KEY_SHA256 = "4a7b39440c090244fc1be07b43194ce63d612748433188b1a2bfed6eb4c5393f"
EXPECTED_SOURCE = "b5bb3b93ba94217dd6be3cdfd577de42c2f8c48e"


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
            "replacement_variant": "unified-scan-unsupported",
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
        variants = len(entry.get("round2_variants", []))
        badges = [
            f"<span>{html.escape(entry['state'])}</span>" if entry.get("state") else "",
            f"<span>{details} detail captures</span>" if details else "",
            f"<span>{variants} Round 2 variants</span>" if variants else "",
            "<span class='mapped'>F1 mapped</span>" if mapping else "",
            "<span class='missing'>honest missing</span>" if entry.get("missing") else "",
        ]
        image_html = (
            f"<a href='{html.escape(image)}'><img loading='lazy' src='{html.escape(image)}'></a>"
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
            f"<p>{html.escape(entry.get('note', ''))}</p>{mapping_html}"
            "</article>"
        )
    counts = manifest["counts"]
    return f"""<!doctype html>
<html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Vizor Vault Round 2 Flutter catalog</title>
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
<h1>Vizor Vault Round 2 — full Flutter catalog</h1>
<p class="summary">{counts['entries']} stable Round 1 keys · {counts['rendered']} rendered · {counts['missing']} honest non-Flutter/non-screen entries · {counts['detail_sheet_groups']} details-sheet viewport groups · source {manifest['production_revision']}</p>
<main class="grid">{''.join(cards)}</main></body></html>"""


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--surfaces", type=Path, required=True)
    parser.add_argument("--requests", type=Path, required=True)
    parser.add_argument("--supplement", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--capture-harness-revision", required=True)
    args = parser.parse_args()

    surfaces = load(args.surfaces)
    requests = load(args.requests)
    supplement = load(args.supplement)
    assert surfaces["schema"] == requests["schema"] == "vizor-vault.screen-catalog.v1"
    assert surfaces["source_revision"] == requests["source_revision"] == EXPECTED_SOURCE
    assert supplement["sourceRevision"] == EXPECTED_SOURCE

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
            entry["round2_variants"] = variants[identity]

    retired_address_routes = {
        ("Address check", "address-check-ready"): "home-single-scan-request",
        ("Address check", "address-check-scan"): "unified-scan-neutral",
    }
    for identity, replacement in retired_address_routes.items():
        entry = merged[identity]
        assert entry.get("missing"), (identity, entry)
        mapping = entry.get("f1_state_mapping")
        assert mapping is not None, (identity, entry)
        assert mapping["replacement_variant"] == replacement, (identity, mapping)

    neutral = variants[("Ordinary send", "ordinary-permission-pending")]
    selected = variants[("Ordinary send", "ordinary-scan")]
    assert {item["scenario"] for item in neutral} >= {
        "unified-scan-neutral",
        "unified-scan-unsupported",
    }
    assert {item["scenario"] for item in selected} == {
        "unified-selected-request-step-1"
    }

    entries = [merged[identity] for identity in keys]
    detail_groups, detail_records = collect_detail_contract(entries)
    rendered = sum(preview(entry) is not None for entry in entries)
    missing = sum(preview(entry) is None for entry in entries)
    flow_counts = Counter(entry["flow"] for entry in entries)
    mapped = sum("f1_state_mapping" in entry for entry in entries)
    manifest = {
        "schema": "vizor-vault.screen-catalog.v1",
        "generated": "2026-10-24",
        "production_revision": EXPECTED_SOURCE,
        "capture_harness_revision": args.capture_harness_revision,
        "synthetic_only": True,
        "native_catalog": {
            "status": "separate_advanced_catalog",
            "entry_count": 16,
            "duplicated_here": False,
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
        },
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
