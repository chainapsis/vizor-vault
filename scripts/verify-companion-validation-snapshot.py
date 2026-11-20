#!/usr/bin/env python3
"""Verify private companion validation source against the paired PoC objects."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import runpy
import stat

from cargo_native_cache import CacheError, COMPANION_SOURCE, git_source_inventory, source_digest


SOURCE = runpy.run_path(str(Path(__file__).with_name("private-companion-source.py")))
GIT = SOURCE["run_git"]
PREFIXES = (
    "crates/seal-core",
    "crates/seal-protocol",
    "fixtures/ordinary-send",
    "fixtures/independent-batch",
    "fixtures/multiple-recipient",
    "fixtures/producer-contract",
    "fixtures/approved-schedule-producer",
    "fixtures/native-vault",
    "fixtures/user-entropy",
    "crates/seal-mobile/test-fixtures/linked-tex-native-vault",
)
PACKAGE_FIELDS = {
    "version": "0.1.0", "edition": "2024", "rust-version": "1.97",
    "publish": False, "license": "MIT OR Apache-2.0",
}
PCZT_VERSION = "0.1.0-rc8"
PCZT_SOURCE = "registry+https://github.com/rust-lang/crates.io-index"
PCZT_CHECKSUM = "480e62ba83ec84a5dc11866efa8d63d104d4ba81a44c02cb61024823b1487156"
README = """# Pinned offline transaction validation

This repository-local snapshot comes from the private PoC revision and source
files recorded in PROVENANCE.json. Source files and public synthetic vectors
are unchanged. The two crate manifests only expand workspace package fields.
The original package declaration is MIT OR Apache-2.0; source history and
attribution remain tied to the recorded private repository revision.

The online companion uses validation and canonical protocol APIs only.
Production dependencies must not enable test-authorization or native-vault,
and must not depend on vault-test-host. The existing online wallet unifies
PCZT proving/finalization features separately; this is not a signer-only graph.

The private integration verifier compares every listed source/output hash
and exact file bytes against its pinned PoC assembly. Release attribution
and distribution acceptance are separate from this development snapshot.
"""


class SnapshotError(RuntimeError):
    pass


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def production_inputs(companion: Path) -> dict:
    """Bind the existing native source inventory, including untracked sources."""
    companion = companion.absolute()
    SOURCE["reject_symlink_components"](companion)
    files = git_source_inventory(companion, COMPANION_SOURCE)
    inputs = {"native_source_sha256": source_digest(companion, files, COMPANION_SOURCE)}
    for name in ("rust/Cargo.toml", "rust/Cargo.lock", "rust/vendor/seal/PROVENANCE.json",
                 "flutter_rust_bridge.yaml", "pubspec.lock"):
        path = companion / name
        if path.exists() or path.is_symlink():
            inputs[name] = sha256(evidence_bytes(path))
        elif name.startswith("rust/"):
            raise SnapshotError("A required production input is missing.")
        else:
            inputs[name] = None
    return inputs


def evidence_bytes(path: Path) -> bytes:
    return regular_bytes(path, single_link=True)


def regular_file(path: Path, *, single_link: bool) -> tuple[bytes, dict]:
    SOURCE["reject_symlink_components"](path)
    def observation(info):
        return {key: getattr(info, "st_" + key) for key in
                ("dev", "ino", "mode", "nlink", "size", "mtime_ns", "ctime_ns")}
    before = observation(path.lstat())
    if not stat.S_ISREG(before["mode"]) or (single_link and before["nlink"] != 1):
        raise SnapshotError("Production evidence must be a single-linked regular file.")
    with path.open("rb") as handle:
        opened = observation(os.fstat(handle.fileno()))
        data = handle.read()
        after = observation(os.fstat(handle.fileno()))
    if not before == opened == after == observation(path.lstat()) or len(data) != after["size"]:
        raise SnapshotError("Production evidence changed while it was read.")
    return data, after


def regular_bytes(path: Path, *, single_link: bool) -> bytes:
    return regular_file(path, single_link=single_link)[0]


def json_document(data: bytes | str):
    def pairs(values):
        result = {}
        for key, value in values:
            if key in result:
                raise SnapshotError("A production JSON record repeats a field.")
            result[key] = value
        return result
    return json.loads(data, object_pairs_hook=pairs)


def verify_production_environment(environment: dict, tools: dict, target: Path) -> None:
    expected = {"RUSTUP_TOOLCHAIN": "1.97.1", "CARGO_NET_OFFLINE": "true",
                "CARGO_BUILD_JOBS": "2", "CARGO_TARGET_DIR": str(target),
                "RUSTC": tools["tools"]["rustc"]["path"]}
    if "CARGO_HOME" in environment:
        expected["CARGO_HOME"] = tools["cargo_home"]
    if environment != expected:
        raise SnapshotError("Production compiler environment/overrides differ from the pinned normal host check.")


def verify_no_cargo_configuration(companion: Path, cargo_home: Path) -> None:
    if not cargo_home.is_absolute():
        raise SnapshotError("The production Cargo home is not absolute.")
    candidates = {cargo_home / "config", cargo_home / "config.toml"}
    for parent in (companion, companion / "rust", *companion.parents):
        candidates.update((parent / ".cargo/config", parent / ".cargo/config.toml"))
    if any(path.exists() or path.is_symlink() for path in candidates):
        raise SnapshotError("Cargo configuration contradicts the pinned normal production context.")


def production_commands() -> dict[str, list[str]]:
    return {
        "metadata": ["cargo", "metadata", "--locked", "--offline", "--manifest-path",
                     "rust/Cargo.toml", "--format-version", "1"],
        "tree": ["cargo", "tree", "--locked", "--offline", "--manifest-path", "rust/Cargo.toml",
                 "--edges", "normal,build", "-p", "rust_lib_zcash_wallet", "--prefix", "none",
                 "--format", "{p} features=[{f}]"],
        "compiler": ["cargo", "check", "--locked", "--offline", "--manifest-path",
                     "rust/Cargo.toml", "--lib", "--message-format=json-render-diagnostics"],
    }


def expected_snapshot(poc: Path, revision: str) -> tuple[dict, dict[str, bytes]]:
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
    paths = GIT(["ls-tree", "-r", "--name-only", revision, "--", *PREFIXES], cwd=poc).stdout.splitlines()
    required_fixtures = list(PREFIXES[2:5])
    if "crates/seal-core/src/spend_v2.rs" in paths:
        required_fixtures.append("fixtures/producer-contract")
    if "crates/seal-core/src/operation_prototype.rs" in paths:
        required_fixtures.append("fixtures/producer-contract")
        operation_source = GIT([
            "show", revision + ":crates/seal-core/src/operation_prototype.rs",
        ], cwd=poc, text=False).stdout
        if b"../../fixtures/approved-schedule-producer" in operation_source:
            required_fixtures.append("fixtures/approved-schedule-producer")
    if "crates/seal-core/src/dice_entropy.rs" in paths:
        required_fixtures.append("fixtures/user-entropy")
    if "crates/seal-core/src/native_vault.rs" in paths:
        required_fixtures.append("fixtures/native-vault")
    if "crates/seal-core/src/transparent_operation.rs" in paths:
        required_fixtures.append("crates/seal-mobile/test-fixtures/linked-tex-native-vault")
    if not paths or not all(prefix + "/Cargo.toml" in paths for prefix in PREFIXES[:2]) or not all(
        any(name.startswith(prefix + "/") for name in paths) for prefix in required_fixtures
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
        "schema": "vizor.offline-validation-snapshot.v2",
        "source_repository": "chainapsis/vizor-offline-wallet-poc",
        "source_revision": revision, "source_tree": tree,
        "declared_license": "MIT OR Apache-2.0", "package_fields": PACKAGE_FIELDS, "files": records,
    }
    files["PROVENANCE.json"] = (json.dumps(provenance, indent=2, sort_keys=True) + "\n").encode()
    files["README.md"] = README.encode()
    return provenance, files


def verify_sources(poc: Path, companion: Path, revision: str) -> dict:
    try:
        SOURCE["reject_symlink_components"](companion)
    except SOURCE["SourceError"] as error:
        raise SnapshotError("The companion path contains a symlink.") from error
    provenance, expected = expected_snapshot(poc, revision)
    destination = companion / "rust/vendor/seal"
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


def verify_graph_structure(metadata: dict, companion: Path) -> dict:
    packages = metadata["packages"]
    if any(package["name"] in {"seal-test-host", "seal-mobile"} for package in packages):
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
    merged_features = {}
    for name in ("seal-core", "seal-protocol"):
        matches = [package for package in packages if package["name"] == name]
        if len(matches) != 1:
            raise SnapshotError("The companion validation crate is missing or duplicated.")
        package = matches[0]
        expected_path = companion / "rust/vendor/seal/crates" / name / "Cargo.toml"
        if Path(package["manifest_path"]) != expected_path or package["version"] != "0.1.0" or package.get("source") is not None:
            raise SnapshotError("The companion validation crate resolves outside its pinned snapshot.")
        members.add(package["id"])
        active = nodes[package["id"]]["features"]
        edges = [dependency for dependency in root["deps"] if dependency["pkg"] == package["id"]]
        if len(edges) != 1 or {"kind": None, "target": None} not in edges[0]["dep_kinds"]:
            raise SnapshotError("The validation crate is not a direct production dependency.")
        declarations = [dependency for dependency in root_package["dependencies"] if dependency["name"] == name]
        normal = [dependency for dependency in declarations if dependency["kind"] is None]
        development = [dependency for dependency in declarations if dependency["kind"] == "dev"]
        if len(normal) != 1 or len(development) > 1 or len(declarations) != len(normal) + len(development):
            raise SnapshotError("The companion validation dependency declaration is ambiguous.")
        declaration = normal[0]
        if declaration["kind"] is not None or declaration["target"] is not None or (
            declaration["uses_default_features"] is not False or declaration["features"] != []
            or declaration["optional"] is not False or declaration["source"] is not None
            or Path(declaration["path"]) != expected_path.parent
        ):
            raise SnapshotError("The validation dependency must be unconditional and feature-free.")
        expected_kinds = [{"kind": None, "target": None}]
        permitted_merged = {"default"}
        if development:
            dev = development[0]
            if name != "seal-core" or dev["target"] is not None or (
                dev["uses_default_features"] is not False or dev["optional"] is not False
                or dev["source"] is not None or Path(dev["path"]) != expected_path.parent
                or dev["features"] != ["native-vault"] or dev["rename"] != declaration["rename"]
            ):
                raise SnapshotError("The test-only native responder declaration differs from its same-path contract.")
            expected_kinds.append({"kind": "dev", "target": None})
            permitted_merged.add("native-vault")
        kinds = edges[0]["dep_kinds"]
        if len(kinds) != len(expected_kinds) or any(kind not in kinds for kind in expected_kinds):
            raise SnapshotError("The validation dependency has an unexpected build or conditional edge.")
        if set(active) - permitted_merged or (
            "default" in active and package.get("features", {}).get("default") != []
        ):
            raise SnapshotError("Merged validation features are not explained by the declared contexts.")
        alias = declaration["rename"] or name
        for values in root_package["features"].values():
            for value in values:
                dependency, separator, feature = value.partition("/")
                if separator and dependency.rstrip("?") == alias and (
                    feature != "default" or package.get("features", {}).get("default") != []
                ):
                    raise SnapshotError("A root feature can enable privileged validation behavior.")
        merged_features[name] = active
    if set(metadata["workspace_members"]) != members or metadata["workspace_default_members"] != [root_id]:
        raise SnapshotError("The companion workspace member contract differs from the paired wallet.")
    pczt = [package for package in packages if package["name"] == "zakura-pczt"]
    if len(pczt) != 1 or pczt[0]["version"] != PCZT_VERSION or pczt[0]["source"] != PCZT_SOURCE:
        raise SnapshotError("PCZT does not resolve exclusively to the pinned crates.io release.")
    verify_pczt_lock(workspace / "Cargo.lock")
    return {"metadata_validation_features": merged_features, "pczt_source": pczt[0]["source"],
            "pczt_checksum": PCZT_CHECKSUM, "pczt_features": nodes[pczt[0]["id"]]["features"]}


def verify_graph(metadata: dict, companion: Path, production_context: Path) -> dict:
    receipt = verify_graph_structure(metadata, companion)
    production = verify_production_context(metadata, companion, production_context)
    return {**receipt, "validation_features": production["features"], "production_context": production}


def tree_package_label(package: dict) -> str:
    label = package["name"] + " v" + package["version"]
    if any("proc-macro" in target["kind"] for target in package.get("targets", [])):
        label += " (proc-macro)"
    if package.get("source") is None:
        label += " (" + str(Path(package["manifest_path"]).parent) + ")"
    elif package["source"].startswith("git+"):
        url, revision = package["source"][4:].rsplit("#", 1)
        label += " (" + url + "#" + revision[:8] + ")"
    return label


def compiler_messages(path: Path) -> list[dict]:
    try:
        messages = [json_document(line) for line in evidence_bytes(path).decode().splitlines() if line.strip()]
    except (ValueError, UnicodeError) as error:
        raise SnapshotError("Production compiler output is not raw JSON-lines.") from error
    if not messages or any(not isinstance(message, dict) for message in messages):
        raise SnapshotError("Production compiler messages are missing or malformed.")
    finished = [message for message in messages if message.get("reason") == "build-finished"]
    if len(finished) != 1 or finished[0].get("success") is not True or messages[-1] != finished[0]:
        raise SnapshotError("The normal production compilation did not finish successfully.")
    if any(message.get("message", {}).get("level") == "error" for message in messages):
        raise SnapshotError("Compiler errors contradict the successful production result.")
    return messages


def compiler_output_paths(metadata: dict, messages: list[dict], target: Path) -> list[Path]:
    ids = {metadata["resolve"]["root"]} | {
        package["id"] for package in metadata["packages"] if package["name"] in {"seal-core", "seal-protocol"}
    }
    if not target.is_absolute() or ".." in target.parts:
        raise SnapshotError("The production target directory is not an absolute contained path.")
    paths = set()
    for message in messages:
        if message.get("reason") != "compiler-artifact" or message.get("package_id") not in ids:
            continue
        for name in message["filenames"]:
            path = Path(name)
            if not path.is_absolute() or ".." in path.parts or target not in path.parents:
                raise SnapshotError("A production compiler artifact escaped the selected target directory.")
            paths.add(path)
    if not paths:
        raise SnapshotError("The production compile supplied no bound output files.")
    return sorted(paths)


def compiler_outputs(metadata: dict, messages: list[dict], target: Path, capture: Path | None = None) -> dict:
    records = {}
    for path in compiler_output_paths(metadata, messages, target):
        # Cargo normally hardlinks .rmeta/.rlib within its owned target.
        # Raw evidence and source inputs keep the single-link restriction.
        data, observation = regular_file(path, single_link=False)
        record = {"sha256": sha256(data), "observation": observation}
        if capture is not None:
            saved = capture / (sha256(str(path).encode()) + ".bin")
            with saved.open("xb") as handle:
                handle.write(data)
            record["snapshot"] = str(saved)
        records[str(path)] = record
    return records


def compiler_output_files(metadata: dict, messages: list[dict], target: Path) -> dict:
    return {name: record["sha256"] for name, record in compiler_outputs(metadata, messages, target).items()}


def verify_production_context(metadata: dict, companion: Path, path: Path) -> dict:
    try:
        if path.name != "context.json" or (path.parent / "failure.json").exists() or (
            json_document(evidence_bytes(path)) != json_document(evidence_bytes(path.parent / "report.json"))
        ):
            raise SnapshotError("Production context was not completely published by its collector.")
        return _verify_production_context(metadata, companion, path)
    except (OSError, ValueError, KeyError, TypeError, AttributeError, CacheError, SOURCE["SourceError"]) as error:
        raise SnapshotError("Production context evidence is missing or malformed.") from error


def _verify_production_context(metadata: dict, companion: Path, path: Path) -> dict:
    context = json_document(evidence_bytes(path))
    if context["schema"] != "vizor.production-validation-context.v1" or context["status"] != "complete" or context["cwd"] != str(companion):
        raise SnapshotError("Production evidence belongs to another root or contract.")
    if context["before"] != context["after"] or context["after"] != production_inputs(companion):
        raise SnapshotError("Production evidence source/manifest/lock/provenance is stale or changed.")
    tools = context["toolchain"]
    if tools["toolchain"] != "1.97.1" or tools["cargo_configuration"] != "none":
        raise SnapshotError("The production toolchain/configuration is not pinned.")
    verify_no_cargo_configuration(companion, Path(tools["cargo_home"]))
    if not tools["tools"]["cargo"]["version"].startswith("cargo 1.97.1 "):
        raise SnapshotError("The production Cargo version differs from the pinned toolchain.")
    for tool in ("cargo", "rustc"):
        record = tools["tools"][tool]
        if sha256(evidence_bytes(Path(record["path"]))) != record["sha256"]:
            raise SnapshotError("The production tool executable changed.")
    rustc_version = tools["tools"]["rustc"]["version"]
    if not rustc_version.startswith("rustc 1.97.1 ") or re.search(r"(?m)^host: \S+$", rustc_version) is None:
        raise SnapshotError("The normal production host/compiler identity is missing.")
    if context["target"]["kind"] != "host":
        raise SnapshotError("This production check only attests the recorded host target.")
    target = Path(context["target"]["directory"])
    environment = context["environment"]
    verify_production_environment(environment, tools, target)
    logs = {}
    for name, command in production_commands().items():
        check = context["checks"][name]
        cargo = tools["tools"]["cargo"]
        if check["arguments"] != command or check["source"] != str(companion) or check["target"] != str(target) or (
            type(check["exit_code"]) is not int or check["exit_code"] != 0
            or check["executable"] != cargo["path"] or check["executable_sha256"] != cargo["sha256"]
        ):
            raise SnapshotError("Production command/exit/root identity contradicts the expected normal library check.")
        logs[name] = evidence_bytes(Path(check["log"]))
        if sha256(logs[name]) != check["log_sha256"] or sha256(evidence_bytes(Path(check["stderr_log"]))) != check["stderr_sha256"]:
            raise SnapshotError("A raw production command output changed.")
    if json_document(logs["metadata"]) != metadata:
        raise SnapshotError("The raw metadata is not the compiler context's original input.")
    packages = {package["id"]: package for package in metadata["packages"]}
    nodes = {node["id"]: node for node in metadata["resolve"]["nodes"]}
    if len(packages) != len(metadata["packages"]) or len(nodes) != len(metadata["resolve"]["nodes"]):
        raise SnapshotError("Cargo package or node identities are duplicated.")
    reachable, pending = set(), [metadata["resolve"]["root"]]
    while pending:
        package_id = pending.pop()
        if package_id in reachable:
            continue
        reachable.add(package_id)
        pending.extend(dep["pkg"] for dep in nodes[package_id]["deps"]
                       if any(kind["kind"] in {None, "build"} for kind in dep["dep_kinds"]))
    tree_features = {}
    for line in logs["tree"].decode().splitlines():
        match = re.fullmatch(r"(.+?) features=\[([^\]]*)\](?: \(\*\))?", line)
        if match is None:
            raise SnapshotError("The raw normal/build tree format differs from its command.")
        display, values = match.groups()
        matches = [package for package in packages.values() if display == tree_package_label(package)]
        if len(matches) != 1 or matches[0]["id"] not in reachable:
            raise SnapshotError("The tree package is ambiguous or lacks a normal/build metadata path.")
        package_id = matches[0]["id"]
        features = tuple(sorted(values.split(","))) if values else ()
        # Resolver 2 may compile ordinary transitive dependencies separately in
        # host/build contexts. Preserve observations instead of unifying them.
        tree_features.setdefault(package_id, set()).add(features)
    root = metadata["resolve"]["root"]
    expected = {root} | {package["id"] for package in packages.values() if package["name"] in {"seal-core", "seal-protocol"}}
    messages = compiler_messages(Path(context["checks"]["compiler"]["log"]))
    artifacts = {}
    for message in messages:
        if message.get("reason") != "compiler-artifact":
            continue
        package_id = message["package_id"]
        if package_id not in packages or message["profile"]["test"] is not False:
            raise SnapshotError("Unknown-package or test-profile artifacts entered the production compile.")
        if package_id not in expected:
            continue
        package = packages[package_id]
        if package_id in artifacts or message["manifest_path"] != package["manifest_path"] or (
            message["target"] not in package["targets"] or not message["filenames"]
            or set(message["target"]["kind"]) - {"lib", "rlib", "staticlib", "cdylib", "dylib"}
        ):
            raise SnapshotError("The compiler artifact target/package is duplicated or not the normal library.")
        features = sorted(message["features"])
        if tree_features.get(package_id) != {tuple(features)} or set(features) - set(nodes[package_id]["features"]):
            raise SnapshotError("Compiler features contradict tree or merged metadata evidence.")
        if package_id != root and (set(features) - {"default"} or (
            "default" in features and package.get("features", {}).get("default") != []
        )):
            raise SnapshotError("The normal production artifact enables a privileged validation feature.")
        artifacts[package_id] = features
    if set(artifacts) != expected:
        raise SnapshotError("The successful normal compile did not attest root and both canonical SDK libraries.")
    # Completed evidence uses immutable copies, not a target that subsequent
    # Cargo test/check commands may legitimately reuse or clean.
    files = context["artifact_files"]
    if {str(item) for item in compiler_output_paths(metadata, messages, target)} != set(files) or set(files) != set(context["artifact_snapshots"]):
        raise SnapshotError("The captured compiler output inventory contradicts its raw messages.")
    for name, record in context["artifact_snapshots"].items():
        saved = Path(record["snapshot"])
        observation = record["observation"]
        expected_snapshot = path.parent / "outputs" / (sha256(name.encode()) + ".bin")
        if saved != expected_snapshot or sha256(evidence_bytes(saved)) != files[name] or (
            record["sha256"] != files[name]
            or any(type(observation[key]) is not int for key in ("dev", "ino", "mode", "nlink", "size", "mtime_ns", "ctime_ns"))
            or observation["nlink"] < 1 or observation["ino"] < 1
            or observation["size"] != saved.stat().st_size or not stat.S_ISREG(observation["mode"])
        ):
            raise SnapshotError("A preserved compiler output or its observation is missing or contradictory.")
    return {"scope": "successful normal host cargo check, not test or linked-library runtime",
            "features": {packages[key]["name"]: artifacts[key] for key in expected if key != root},
            "context_sha256": sha256(evidence_bytes(path)), "host": re.search(r"(?m)^host: (\S+)$", rustc_version)[1]}


def verify_pczt_lock(path: Path) -> None:
    # Inspect the exact quoted identity fields emitted by Cargo, without requiring
    # a TOML package on macOS Python 3.9. Cargo's locked resolution parses the file.
    try:
        text = path.read_text()
    except (OSError, UnicodeError) as error:
        raise SnapshotError("The pinned PCZT lockfile is unavailable.") from error
    matches = []
    for block in re.split(r"(?m)^\[\[package\]\]\s*$", text)[1:]:
        fields = {}
        for key, raw in re.findall(r'^(name|version|source|checksum) = (".*")$', block, re.MULTILINE):
            if key in fields:
                raise SnapshotError("A lockfile package repeats an identity field.")
            try:
                fields[key] = json.loads(raw)
            except ValueError as error:
                raise SnapshotError("A lockfile package has an invalid identity field.") from error
        if fields.get("name") == "zakura-pczt":
            matches.append(fields)
    expected = {"name": "zakura-pczt", "version": PCZT_VERSION,
                "source": PCZT_SOURCE, "checksum": PCZT_CHECKSUM}
    if matches != [expected]:
        raise SnapshotError("The PCZT lockfile source, version or checksum differs from the pinned release.")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--poc", required=True, type=Path)
    parser.add_argument("--companion", required=True, type=Path)
    parser.add_argument("--revision", required=True)
    parser.add_argument("--metadata", required=True, type=Path)
    parser.add_argument("--production-context", required=True, type=Path)
    arguments = parser.parse_args()
    receipt = verify_sources(arguments.poc.absolute(), arguments.companion.absolute(), arguments.revision)
    receipt.update(verify_graph(json.loads(arguments.metadata.read_text()), arguments.companion.absolute(),
                                arguments.production_context))
    print(json.dumps(receipt, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
