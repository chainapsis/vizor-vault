#!/usr/bin/env python3
"""Materialize a guarded, no-remote Vizor checkout from a pinned patch manifest.

This command assembles source only. It never runs integration test commands and
never performs a network operation.
"""

from __future__ import annotations

import argparse
import ast
import hashlib
import os
from pathlib import Path
import re
import shlex
import stat
import subprocess
import sys
from typing import Any

try:
    import tomllib
except ImportError:  # Python 3.9/3.10 fallback for this intentionally small schema.
    tomllib = None


ROOT = Path(__file__).resolve().parents[1]
CANONICAL_UPSTREAM = "chainapsis/vizor-wallet"
FIXTURE_PATH = "fixtures/ordinary-send/manifest.json"
HOOK_MARKER = "vizor-offline materializer: pushes are disabled"
HOOK_EXIT = 97
HEX40 = re.compile(r"^[0-9a-f]{40}$")
HEX64 = re.compile(r"^[0-9a-f]{64}$")
FULL_INDEX = re.compile(rb"(?m)^index [0-9a-f]{40}\.\.[0-9a-f]{40}(?: [0-7]{6})?$")
DIFF_HEADER = re.compile(rb"(?m)^diff --git (.+)$")


class MaterializeError(RuntimeError):
    """An expected validation or assembly failure."""


def clean_git_environment() -> dict[str, str]:
    environment = dict(os.environ)
    for key in list(environment):
        if key in {
            "GIT_DIR",
            "GIT_WORK_TREE",
            "GIT_COMMON_DIR",
            "GIT_OBJECT_DIRECTORY",
            "GIT_ALTERNATE_OBJECT_DIRECTORIES",
            "GIT_INDEX_FILE",
            "GIT_CONFIG",
            "GIT_CONFIG_COUNT",
            "GIT_CONFIG_PARAMETERS",
            "GIT_REPLACE_REF_BASE",
        } or re.fullmatch(r"GIT_CONFIG_(?:KEY|VALUE)_\d+", key):
            environment.pop(key, None)
    environment.update({
        "GIT_CONFIG_NOSYSTEM": "1",
        "GIT_CONFIG_GLOBAL": os.devnull,
        "GIT_NO_LAZY_FETCH": "1",
        "GIT_TERMINAL_PROMPT": "0",
    })
    return environment


GIT_ENV = clean_git_environment()


def run_git(
    arguments: list[str],
    *,
    cwd: Path,
    check: bool = True,
    text: bool = True,
) -> subprocess.CompletedProcess[Any]:
    return subprocess.run(
        ["git", "--no-replace-objects", *arguments],
        cwd=cwd,
        env=GIT_ENV,
        check=check,
        capture_output=True,
        text=text,
    )


def reject_symlink_components(path: Path, *, allow_missing_leaf: bool = False) -> None:
    absolute = path.absolute()
    parts = absolute.parts
    current = Path(parts[0])
    for index, part in enumerate(parts[1:], start=1):
        current /= part
        if not current.exists() and not current.is_symlink():
            if allow_missing_leaf and index == len(parts) - 1:
                return
            continue
        # macOS exposes system-owned aliases such as /var -> /private/var.
        # Reject symlinks below that filesystem-root boundary, where a caller
        # could redirect a source, manifest, patch, or destination path.
        if index > 1 and current.is_symlink():
            raise MaterializeError(f"Symlink path component is not allowed: {current}")


def parse_fallback_toml(text: str) -> dict[str, Any]:
    result: dict[str, Any] = {}
    current: dict[str, Any] = result
    for line_number, source_line in enumerate(text.splitlines(), start=1):
        line = source_line.strip()
        if not line or line.startswith("#"):
            continue
        if line == "[[patches]]":
            patches = result.setdefault("patches", [])
            if not isinstance(patches, list):
                raise MaterializeError("patches must be an array of tables")
            current = {}
            patches.append(current)
            continue
        if line.startswith("["):
            raise MaterializeError(f"Unsupported TOML table on line {line_number}")
        if "=" not in line:
            raise MaterializeError(f"Invalid TOML assignment on line {line_number}")
        key, raw_value = (item.strip() for item in line.split("=", 1))
        if not re.fullmatch(r"[a-z0-9_]+", key):
            raise MaterializeError(f"Invalid manifest key on line {line_number}: {key}")
        try:
            value = ast.literal_eval(raw_value)
        except (SyntaxError, ValueError) as error:
            raise MaterializeError(
                f"Unsupported TOML value on line {line_number}; use quoted strings, integers, or one-line arrays"
            ) from error
        if key in current:
            raise MaterializeError(f"Duplicate manifest key on line {line_number}: {key}")
        current[key] = value
    return result


def load_manifest(path: Path) -> dict[str, Any]:
    reject_symlink_components(path)
    if not path.is_file() or path.is_symlink():
        raise MaterializeError(f"Manifest must be a regular file: {path}")
    data = path.read_bytes()
    try:
        if tomllib is not None:
            parsed = tomllib.loads(data.decode("utf-8"))
        else:
            parsed = parse_fallback_toml(data.decode("utf-8"))
    except (UnicodeDecodeError, ValueError) as error:
        raise MaterializeError(f"Invalid manifest TOML: {error}") from error
    if not isinstance(parsed, dict):
        raise MaterializeError("Manifest root must be a table")
    return parsed


def require_string(manifest: dict[str, Any], key: str, pattern: re.Pattern[str] | None = None) -> str:
    value = manifest.get(key)
    if not isinstance(value, str) or not value:
        raise MaterializeError(f"Manifest field {key} must be a non-empty string")
    if pattern is not None and pattern.fullmatch(value) is None:
        raise MaterializeError(f"Manifest field {key} has an invalid value")
    return value


def require_commands(manifest: dict[str, Any], key: str) -> list[str]:
    value = manifest.get(key)
    if not isinstance(value, list) or not value:
        raise MaterializeError(f"Manifest field {key} must be a non-empty string array")
    commands: list[str] = []
    for command in value:
        if not isinstance(command, str) or not command.strip() or any(ord(char) < 32 for char in command):
            raise MaterializeError(f"Manifest field {key} contains an invalid command")
        commands.append(command)
    return commands


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def canonical_remote_identity(url: str) -> str | None:
    value = url.strip().removesuffix("/").removesuffix(".git")
    patterns = (
        r"https?://github\.com/(?P<identity>[^/]+/[^/]+)",
        r"ssh://git@github\.com/(?P<identity>[^/]+/[^/]+)",
        r"git@github\.com:(?P<identity>[^/]+/[^/]+)",
    )
    for pattern in patterns:
        match = re.fullmatch(pattern, value)
        if match:
            return match.group("identity")
    return None


def validate_source(source: Path, base_commit: str, upstream: str) -> None:
    reject_symlink_components(source)
    if not source.is_dir() or source.is_symlink():
        raise MaterializeError(f"Source must be a regular local directory: {source}")
    try:
        top = Path(run_git(["rev-parse", "--show-toplevel"], cwd=source).stdout.strip()).resolve()
    except subprocess.CalledProcessError as error:
        raise MaterializeError("Source is not a Git working tree") from error
    if top != source.resolve():
        raise MaterializeError("Source must name the Git working-tree root")
    remotes = run_git(
        ["config", "--local", "--get-regexp", r"^remote\..*\.url$"],
        cwd=source,
        check=False,
    )
    identities = {
        identity
        for line in remotes.stdout.splitlines()
        if " " in line
        for identity in [canonical_remote_identity(line.split(None, 1)[1])]
        if identity is not None
    }
    if upstream not in identities:
        raise MaterializeError(
            f"Source has no local remote identifying canonical upstream {upstream}"
        )
    exists = run_git(["cat-file", "-e", f"{base_commit}^{{commit}}"], cwd=source, check=False)
    if exists.returncode != 0:
        raise MaterializeError("Exact Vizor base commit is not available in the local source")
    resolved = run_git(["rev-parse", f"{base_commit}^{{commit}}"], cwd=source).stdout.strip()
    if resolved != base_commit:
        raise MaterializeError("Vizor base did not resolve to the exact manifest commit")


def validate_poc_binding(revision: str, expected_fixture_hash: str) -> None:
    exists = run_git(["cat-file", "-e", f"{revision}^{{commit}}"], cwd=ROOT, check=False)
    if exists.returncode != 0:
        raise MaterializeError("PoC revision is not available in this repository")
    fixture = run_git(["show", f"{revision}:{FIXTURE_PATH}"], cwd=ROOT, text=False, check=False)
    if fixture.returncode != 0:
        raise MaterializeError(f"PoC revision does not contain {FIXTURE_PATH}")
    observed = hashlib.sha256(fixture.stdout).hexdigest()
    if observed != expected_fixture_hash:
        raise MaterializeError("Canonical fixture manifest hash does not match the PoC revision")


def safe_patch_path(manifest_directory: Path, relative: str) -> Path:
    if not relative or "\\" in relative:
        raise MaterializeError(f"Invalid patch path: {relative!r}")
    pure = Path(relative)
    if pure.is_absolute() or any(part in {"", ".", ".."} for part in pure.parts):
        raise MaterializeError(f"Patch path must be normalized and relative: {relative}")
    if not pure.parts or pure.parts[0] != "patches":
        raise MaterializeError(f"Patch path must remain under patches/: {relative}")
    candidate = manifest_directory / pure
    reject_symlink_components(candidate)
    if not candidate.is_file() or candidate.is_symlink():
        raise MaterializeError(f"Patch must be a regular file: {relative}")
    if candidate.resolve().parent != (manifest_directory / pure.parent).resolve():
        raise MaterializeError(f"Patch escapes the manifest directory: {relative}")
    return candidate


def validate_diff_path(value: str) -> None:
    if not value.startswith(("a/", "b/")):
        raise MaterializeError(f"Patch diff path lacks an a/ or b/ prefix: {value}")
    relative = Path(value[2:])
    if relative.is_absolute() or any(part in {"", ".", "..", ".git"} for part in relative.parts):
        raise MaterializeError(f"Unsafe path in patch: {value}")


def validate_patch_format(path: Path) -> None:
    data = path.read_bytes()
    headers = DIFF_HEADER.findall(data)
    if not headers:
        raise MaterializeError(f"Patch has no diff entries: {path.name}")
    blocks = re.split(rb"(?m)(?=^diff --git )", data)
    diff_blocks = [block for block in blocks if block.startswith(b"diff --git ")]
    for block in diff_blocks:
        first_line = block.splitlines()[0].decode("utf-8", "strict")
        try:
            parts = shlex.split(first_line)
        except ValueError as error:
            raise MaterializeError(f"Invalid quoted path in {path.name}") from error
        if len(parts) != 4:
            raise MaterializeError(f"Invalid diff header in {path.name}")
        validate_diff_path(parts[2])
        validate_diff_path(parts[3])
        if FULL_INDEX.search(block) is None:
            raise MaterializeError(f"Patch lacks a full 40-character index: {path.name}")
        if b"new file mode 120000" in block or b"new mode 120000" in block:
            raise MaterializeError(f"Patch may not introduce a symlink: {path.name}")


def validate_manifest(path: Path, manifest: dict[str, Any]) -> dict[str, Any]:
    allowed = {
        "schema_version", "protocol_version", "upstream", "base_commit",
        "poc_revision", "fixture_manifest_sha256", "expected_tree",
        "poc_test_commands", "vizor_test_commands", "patches",
    }
    unknown = set(manifest) - allowed
    if unknown:
        raise MaterializeError(f"Unknown manifest fields: {', '.join(sorted(unknown))}")
    schema_version = manifest.get("schema_version")
    if type(schema_version) is not int or schema_version != 1:
        raise MaterializeError("schema_version must be the integer 1")
    protocol_version = manifest.get("protocol_version")
    if type(protocol_version) is not int or protocol_version != 1:
        raise MaterializeError("protocol_version must be the integer 1")
    upstream = require_string(manifest, "upstream")
    if upstream != CANONICAL_UPSTREAM:
        raise MaterializeError(f"upstream must be {CANONICAL_UPSTREAM}")
    base_commit = require_string(manifest, "base_commit", HEX40)
    poc_revision = require_string(manifest, "poc_revision", HEX40)
    fixture_hash = require_string(manifest, "fixture_manifest_sha256", HEX64)
    expected_tree = require_string(manifest, "expected_tree", HEX40)
    poc_commands = require_commands(manifest, "poc_test_commands")
    vizor_commands = require_commands(manifest, "vizor_test_commands")
    patch_entries = manifest.get("patches")
    if not isinstance(patch_entries, list) or not patch_entries:
        raise MaterializeError("patches must be a non-empty array of tables")
    patches: list[Path] = []
    seen: set[str] = set()
    for index, entry in enumerate(patch_entries, start=1):
        if not isinstance(entry, dict) or set(entry) != {"path", "sha256"}:
            raise MaterializeError(f"Patch {index} must contain only path and sha256")
        relative = entry["path"]
        expected_hash = entry["sha256"]
        if not isinstance(relative, str) or not isinstance(expected_hash, str) or not HEX64.fullmatch(expected_hash):
            raise MaterializeError(f"Patch {index} has invalid path or sha256")
        if relative in seen:
            raise MaterializeError(f"Duplicate patch path: {relative}")
        seen.add(relative)
        patch = safe_patch_path(path.parent, relative)
        if sha256(patch) != expected_hash:
            raise MaterializeError(f"Patch hash mismatch: {relative}")
        validate_patch_format(patch)
        patches.append(patch)
    return {
        "upstream": upstream,
        "base_commit": base_commit,
        "poc_revision": poc_revision,
        "fixture_hash": fixture_hash,
        "expected_tree": expected_tree,
        "poc_commands": poc_commands,
        "vizor_commands": vizor_commands,
        "patches": patches,
    }


def validate_destination(source: Path, destination: Path) -> None:
    reject_symlink_components(destination, allow_missing_leaf=True)
    if destination.is_symlink():
        raise MaterializeError("Destination may not be a symlink")
    if destination.exists():
        if not destination.is_dir():
            raise MaterializeError("Destination must be a directory")
        if any(destination.iterdir()):
            raise MaterializeError("Destination must be new or empty")
    parent = destination.parent
    reject_symlink_components(parent)
    if not parent.is_dir():
        raise MaterializeError("Destination parent must already exist")
    source_resolved = source.resolve()
    destination_resolved = parent.resolve() / destination.name
    if destination_resolved == source_resolved or source_resolved in destination_resolved.parents:
        raise MaterializeError("Destination must be outside the source working tree")


def hook_path(destination: Path) -> Path:
    git_directory = Path(run_git(["rev-parse", "--absolute-git-dir"], cwd=destination).stdout.strip())
    return git_directory / "materializer-hooks" / "pre-push"


def install_push_guard(destination: Path) -> str:
    hook = hook_path(destination)
    hook.parent.mkdir(mode=0o700)
    content = f"#!/bin/sh\necho '{HOOK_MARKER}' >&2\nexit {HOOK_EXIT}\n"
    hook.write_text(content, encoding="utf-8")
    hook.chmod(stat.S_IRUSR | stat.S_IWUSR | stat.S_IXUSR)
    run_git(["config", "--local", "core.hooksPath", str(hook.parent)], cwd=destination)
    run_git(["config", "--local", "remote.pushDefault", "__push_disabled__"], cwd=destination)
    return hashlib.sha256(content.encode()).hexdigest()


def verify_guard(destination: Path, expected_hash: str) -> None:
    if run_git(["remote"], cwd=destination).stdout.strip():
        raise MaterializeError("Materialized destination unexpectedly has a remote")
    hook = hook_path(destination)
    configured = run_git(["config", "--local", "--get", "core.hooksPath"], cwd=destination).stdout.strip()
    if configured != str(hook.parent) or not hook.is_file() or hook.is_symlink():
        raise MaterializeError("Deny-all pre-push guard is not installed at the pinned local path")
    if sha256(hook) != expected_hash or not os.access(hook, os.X_OK):
        raise MaterializeError("Deny-all pre-push guard integrity check failed")
    probe = subprocess.run(
        [str(hook), "materializer-probe", "local"],
        cwd=destination,
        env=GIT_ENV,
        capture_output=True,
        text=True,
    )
    if probe.returncode != HOOK_EXIT or HOOK_MARKER not in probe.stderr:
        raise MaterializeError("Deny-all pre-push guard did not reject the probe")
    alternates = hook.parent.parent / "objects" / "info" / "alternates"
    if alternates.exists():
        raise MaterializeError("Destination may not borrow source objects through alternates")


def abort_am(destination: Path) -> None:
    run_git(["am", "--abort"], cwd=destination, check=False)


def materialize(manifest_path: Path, source: Path, destination: Path) -> dict[str, Any]:
    manifest_path = manifest_path.absolute()
    source = source.absolute()
    destination = destination.absolute()
    manifest = validate_manifest(manifest_path, load_manifest(manifest_path))
    validate_destination(source, destination)
    validate_source(source, manifest["base_commit"], manifest["upstream"])
    validate_poc_binding(manifest["poc_revision"], manifest["fixture_hash"])

    destination.mkdir(mode=0o700, exist_ok=True)
    guard_hash: str | None = None
    try:
        run_git(["init", "--quiet"], cwd=destination)
        guard_hash = install_push_guard(destination)
        verify_guard(destination, guard_hash)
        run_git(["config", "--local", "user.name", "Vizor Offline Materializer"], cwd=destination)
        run_git(["config", "--local", "user.email", "materializer.invalid"], cwd=destination)
        run_git(
            ["fetch", "--quiet", "--no-tags", str(source), manifest["base_commit"]],
            cwd=destination,
        )
        run_git(["checkout", "--quiet", "--detach", "FETCH_HEAD"], cwd=destination)
        observed_base = run_git(["rev-parse", "HEAD"], cwd=destination).stdout.strip()
        if observed_base != manifest["base_commit"]:
            raise MaterializeError("Local object fetch did not check out the exact base")
        verify_guard(destination, guard_hash)
        try:
            run_git(
                ["am", "--no-3way", "--keep-cr", *[str(path) for path in manifest["patches"]]],
                cwd=destination,
            )
        except (subprocess.CalledProcessError, KeyboardInterrupt) as error:
            abort_am(destination)
            verify_guard(destination, guard_hash)
            if isinstance(error, KeyboardInterrupt):
                raise
            detail = error.stderr.strip() if error.stderr else "git am failed"
            raise MaterializeError(f"Patch series did not apply exactly: {detail}") from error
        verify_guard(destination, guard_hash)
        tree = run_git(["rev-parse", "HEAD^{tree}"], cwd=destination).stdout.strip()
        if tree != manifest["expected_tree"]:
            raise MaterializeError(
                f"Resulting tree mismatch: expected {manifest['expected_tree']}, observed {tree}"
            )
        if run_git(["status", "--porcelain"], cwd=destination).stdout:
            raise MaterializeError("Materialized checkout is unexpectedly dirty")
    except BaseException:
        if guard_hash is not None and (destination / ".git").exists():
            try:
                verify_guard(destination, guard_hash)
            except MaterializeError:
                pass
        raise
    return {
        **manifest,
        "destination": destination,
        "tree": tree,
    }


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Build a guarded no-remote Vizor checkout from a pinned local patch manifest."
    )
    parser.add_argument("--manifest", required=True, type=Path)
    parser.add_argument("--source", required=True, type=Path)
    parser.add_argument("--destination", required=True, type=Path)
    return parser.parse_args()


def main() -> int:
    arguments = parse_args()
    try:
        result = materialize(arguments.manifest, arguments.source, arguments.destination)
    except MaterializeError as error:
        print(f"materialization failed: {error}", file=sys.stderr)
        return 1
    except subprocess.CalledProcessError as error:
        detail = error.stderr.strip() if isinstance(error.stderr, str) and error.stderr else "Git command failed"
        print(f"materialization failed: {detail}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        print("materialization interrupted; guarded destination retained", file=sys.stderr)
        return 130
    print(f"Materialized guarded checkout: {result['destination']}")
    print(f"Vizor base: {result['base_commit']}")
    print(f"Resulting tree: {result['tree']}")
    print("Remotes: none; deny-all pre-push guard: verified")
    print("Integration checks were not executed. Manifest commands remain:")
    for command in result["poc_commands"]:
        print(f"  PoC: {command}")
    for command in result["vizor_commands"]:
        print(f"  Vizor: {command}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
