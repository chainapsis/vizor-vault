#!/usr/bin/env python3
"""Verify private companion validation source against the paired PoC objects."""

from __future__ import annotations

import argparse
from dataclasses import dataclass
import hashlib
import json
from pathlib import Path
import re
import runpy
import stat


SOURCE = runpy.run_path(str(Path(__file__).with_name("private-companion-source.py")))
GIT = SOURCE["run_git"]
PACKAGE_FIELDS = {
    "version": "0.1.0", "edition": "2024", "rust-version": "1.95",
    "publish": False, "license": "MIT OR Apache-2.0",
}
PCZT_REVISION = "ad963341be56f5e72ad98d3d042067ab03c08153"
README_TEMPLATE = """# Pinned offline transaction validation

This repository-local snapshot comes from the private PoC revision and source
files recorded in PROVENANCE.json. Source files and public synthetic vectors
are unchanged. The two crate manifests only expand workspace package fields.
The original package declaration is MIT OR Apache-2.0; source history and
attribution remain tied to the recorded private repository revision.

The online companion uses validation and canonical protocol APIs only.
Production dependencies must not enable test-authorization or native-vault,
and must not depend on {test_host_package}. The existing online wallet unifies
PCZT proving/finalization features separately; this is not a signer-only graph.

The private integration verifier compares every listed source/output hash
and exact file bytes against its pinned PoC assembly. Release attribution
and distribution acceptance are separate from this development snapshot.
"""


@dataclass(frozen=True)
class SnapshotLayout:
    prefixes: tuple[str, ...]
    crate_names: tuple[str, str]
    vendor_directory: str
    test_host_package: str


LAYOUTS = {
    "baseline": SnapshotLayout(
        prefixes=(
            "crates/seal-core",
            "crates/seal-protocol",
            "fixtures/ordinary-send",
            "fixtures/independent-batch",
            "fixtures/multiple-recipient",
        ),
        crate_names=("seal-core", "seal-protocol"),
        vendor_directory="seal",
        test_host_package="seal-test-host",
    ),
    "advanced": SnapshotLayout(
        prefixes=(
            "crates/haze-core",
            "crates/haze-protocol",
            "fixtures/ordinary-send",
            "fixtures/independent-batch",
            "fixtures/multiple-recipient",
            "fixtures/native-vault-mixed-pool",
        ),
        crate_names=("haze-core", "haze-protocol"),
        vendor_directory="haze",
        test_host_package="haze-test-host",
    ),
}


class SnapshotError(RuntimeError):
    pass


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def snapshot_layout(name: str) -> SnapshotLayout:
    try:
        return LAYOUTS[name]
    except (KeyError, TypeError) as error:
        raise SnapshotError("The snapshot layout is not supported.") from error


def expected_snapshot(
    poc: Path, revision: str, *, layout: str = "baseline",
) -> tuple[dict, dict[str, bytes]]:
    profile = snapshot_layout(layout)
    if re.fullmatch(r"[a-f0-9]{40}", revision) is None:
        raise SnapshotError("The snapshot requires an exact PoC revision.")
    tree = GIT(["rev-parse", revision + "^{tree}"], cwd=poc).stdout.strip()
    root_manifest = GIT(["show", revision + ":Cargo.toml"], cwd=poc, text=False).stdout.decode()
    package_section = re.search(r"(?ms)^\[workspace\.package\]\n(.*?)(?=^\[|\Z)", root_manifest)
    if package_section is None:
        raise SnapshotError("The canonical workspace package fields are missing.")
    # The fixed package contract is checked against its canonical declaration;
    # changing it requires an explicit snapshot-format change.
    for key, value in PACKAGE_FIELDS.items():
        literal = str(value).lower() if isinstance(value, bool) else json.dumps(value)
        if not re.search(rf"(?m)^{re.escape(key)} = {re.escape(literal)}$", package_section.group(1)):
            raise SnapshotError("The canonical package fields have changed.")
    paths = GIT([
        "ls-tree", "-r", "--name-only", revision, "--", *profile.prefixes,
    ], cwd=poc).stdout.splitlines()
    if not paths or not all(
        prefix + "/Cargo.toml" in paths for prefix in profile.prefixes[:2]
    ) or not all(
        any(name.startswith(prefix + "/") for name in paths) for prefix in profile.prefixes[2:]
    ):
        raise SnapshotError("The canonical validation crates are incomplete.")
    files = {}
    records = {}
    for name in paths:
        if Path(name).is_absolute() or ".." in Path(name).parts:
            raise SnapshotError("A canonical snapshot path is invalid.")
        mode = GIT(["ls-tree", revision, "--", name], cwd=poc).stdout.split()[0]
        if mode != "100644":
            raise SnapshotError("Snapshot inputs must be ordinary source files.")
        source = GIT(["show", revision + ":" + name], cwd=poc, text=False).stdout
        output = source
        if name.endswith("/Cargo.toml"):
            manifest = source.decode()
            for key, value in PACKAGE_FIELDS.items():
                literal = str(value).lower() if isinstance(value, bool) else json.dumps(value)
                manifest, count = re.subn(
                    rf"(?m)^{re.escape(key)}\.workspace = true$", f"{key} = {literal}", manifest,
                )
                if count != 1:
                    raise SnapshotError("A validation manifest no longer matches the standalone transform.")
            output = manifest.encode()
        files[name] = output
        records[name] = {
            "source_sha256": sha256(source), "sha256": sha256(output), "bytes": len(output),
            "transform": "standalone-package-fields" if output != source else "identity",
        }
    provenance = {
        "schema": "vizor.offline-validation-snapshot.v1",
        "source_repository": "chainapsis/vizor-offline-wallet-poc",
        "source_revision": revision, "source_tree": tree,
        "declared_license": "MIT OR Apache-2.0", "package_fields": PACKAGE_FIELDS, "files": records,
    }
    files["PROVENANCE.json"] = (json.dumps(provenance, indent=2, sort_keys=True) + "\n").encode()
    files["README.md"] = README_TEMPLATE.format(
        test_host_package=profile.test_host_package,
    ).encode()
    return provenance, files


def verify_sources(
    poc: Path, companion: Path, revision: str, *, layout: str = "baseline",
) -> dict:
    profile = snapshot_layout(layout)
    try:
        SOURCE["reject_symlink_components"](companion)
    except SOURCE["SourceError"] as error:
        raise SnapshotError("The companion path contains a symlink.") from error
    provenance, expected = expected_snapshot(poc, revision, layout=layout)
    destination = companion / "rust/vendor" / profile.vendor_directory
    for parent in (companion / "rust", companion / "rust/vendor", destination):
        if parent.is_symlink() or not parent.is_dir():
            raise SnapshotError("The companion snapshot is not an ordinary directory.")
    entries = list(destination.rglob("*"))
    modes = {path: path.lstat().st_mode for path in entries}
    if any(not (stat.S_ISREG(mode) or stat.S_ISDIR(mode)) for mode in modes.values()):
        raise SnapshotError("The companion snapshot contains a non-source filesystem entry.")
    observed = {path.relative_to(destination).as_posix() for path, mode in modes.items() if stat.S_ISREG(mode)}
    if observed != set(expected):
        raise SnapshotError("The companion snapshot file inventory differs from the paired source.")
    for name, value in expected.items():
        path = destination / name
        if not path.is_file() or path.read_bytes() != value:
            raise SnapshotError("The companion validation source differs from its paired revision.")
    return {
        "revision": revision, "tree": provenance["source_tree"],
        "file_count": len(provenance["files"]),
        "provenance_sha256": sha256(expected["PROVENANCE.json"]),
        "source_files": provenance["files"],
    }


def verify_graph(metadata: dict, companion: Path, *, layout: str = "baseline") -> dict:
    profile = snapshot_layout(layout)
    packages = metadata["packages"]
    if any(package["name"] in {
        "haze-test-host", "haze-mobile", "seal-test-host", "seal-mobile",
    } for package in packages):
        raise SnapshotError("A signer or fixture-only service entered the companion graph.")
    nodes = {node["id"]: node for node in metadata["resolve"]["nodes"]}
    root_id = metadata["resolve"]["root"]
    root_packages = [package for package in packages if package["id"] == root_id]
    workspace = companion / "rust"
    if len(root_packages) != 1 or root_packages[0]["name"] != "rust_lib_zcash_wallet" or (
        Path(root_packages[0]["manifest_path"]) != workspace / "Cargo.toml"
    ) or Path(metadata["workspace_root"]) != workspace:
        raise SnapshotError("The companion root package or workspace is not the paired wallet.")
    root_package = root_packages[0]
    root = nodes[root_id]
    manifest = (workspace / "Cargo.toml").read_text()
    workspace_section = re.search(r"(?ms)^\[workspace\]\n(.*?)(?=^\[|\Z)", manifest)
    if workspace_section is None or not re.search(r'(?m)^resolver = "2"$', workspace_section.group(1)):
        raise SnapshotError("The companion workspace resolver differs from the pinned contract.")
    members = {root_id}
    features = {}
    for name in profile.crate_names:
        matches = [package for package in packages if package["name"] == name]
        if len(matches) != 1:
            raise SnapshotError("The companion validation crate is missing or duplicated.")
        package = matches[0]
        expected_path = (
            companion / "rust/vendor" / profile.vendor_directory / "crates" / name / "Cargo.toml"
        )
        if Path(package["manifest_path"]) != expected_path or package["version"] != "0.1.0":
            raise SnapshotError("The companion validation crate resolves outside its pinned snapshot.")
        members.add(package["id"])
        active = nodes[package["id"]]["features"]
        if set(active) - {"default"} or (
            "default" in active and package.get("features", {}).get("default") != []
        ):
            raise SnapshotError("The companion enabled a privileged validation-crate feature.")
        if not any(dependency["pkg"] == package["id"] and dependency["dep_kinds"] == [
            {"kind": None, "target": None}
        ] for dependency in root["deps"]):
            raise SnapshotError("The validation crate is not a direct production dependency.")
        declarations = [dependency for dependency in root_package["dependencies"] if dependency["name"] == name]
        if len(declarations) != 1:
            raise SnapshotError("The companion validation dependency declaration is ambiguous.")
        declaration = declarations[0]
        if declaration["kind"] is not None or declaration["target"] is not None or (
            declaration["uses_default_features"] is not False or declaration["features"] != []
            or declaration["optional"] is not False or declaration["source"] is not None
            or Path(declaration["path"]) != expected_path.parent
        ):
            raise SnapshotError("The validation dependency must be unconditional and feature-free.")
        alias = declaration["rename"] or name
        for values in root_package["features"].values():
            for value in values:
                dependency, separator, feature = value.partition("/")
                if separator and dependency.rstrip("?") == alias and (
                    feature != "default" or package.get("features", {}).get("default") != []
                ):
                    raise SnapshotError("A root feature can enable privileged validation behavior.")
        features[name] = active
    if set(metadata["workspace_members"]) != members or metadata["workspace_default_members"] != [root_id]:
        raise SnapshotError("The companion workspace member contract differs from the paired wallet.")
    pczt = [package for package in packages if package["name"] == "zakura-pczt"]
    if len(pczt) != 1 or pczt[0]["version"] != "0.1.0-rc4" or pczt[0]["source"] != (
        "git+https://github.com/zakura-core/wallet-libraries?rev=" + PCZT_REVISION + "#" + PCZT_REVISION
    ):
        raise SnapshotError("PCZT does not resolve exclusively to the paired companion Git source.")
    return {"validation_features": features, "pczt_source": pczt[0]["source"],
            "pczt_features": nodes[pczt[0]["id"]]["features"]}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--poc", required=True, type=Path)
    parser.add_argument("--companion", required=True, type=Path)
    parser.add_argument("--revision", required=True)
    parser.add_argument("--metadata", required=True, type=Path)
    parser.add_argument("--layout", choices=tuple(LAYOUTS), default="baseline")
    arguments = parser.parse_args()
    receipt = verify_sources(
        arguments.poc.absolute(), arguments.companion.absolute(), arguments.revision,
        layout=arguments.layout,
    )
    receipt.update(verify_graph(
        json.loads(arguments.metadata.read_text()), arguments.companion.absolute(),
        layout=arguments.layout,
    ))
    print(json.dumps(receipt, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
