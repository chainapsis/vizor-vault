#!/usr/bin/env python3
"""Validate an immutable full private companion checkout and paired PoC source.

This module never applies patches, changes the companion or contacts a remote.
The verifier runs against the committed private checkout directly.
"""

from __future__ import annotations

import ast
import hashlib
import os
from pathlib import Path
import re
import stat
import subprocess
from typing import Any

try:
    import tomllib
except ImportError:
    tomllib = None

ROOT = Path(__file__).resolve().parents[1]
REPOSITORY = "chainapsis/vizor-wallet-offline-companion"
PRIVATE_URL = "https://github.com/" + REPOSITORY + ".git"
BRANCH = "rowan/offline-core-integration"
HISTORICAL_VECTOR_MANIFEST_PATH = "fixtures/ordinary-send/manifest.json"
HOOK_MARKER = "private source verification: pushes are disabled"
HOOK_EXIT = 97
HEX40 = re.compile(r"^[0-9a-f]{40}$")
HEX64 = re.compile(r"^[0-9a-f]{64}$")


class SourceError(RuntimeError):
    """The exact committed source or its private destination is invalid."""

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
GIT_ENV["GIT_OPTIONAL_LOCKS"] = "0"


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
        # could redirect a source, manifest, or destination path.
        if index > 1 and current.is_symlink():
            raise SourceError(f"Symlink path component is not allowed: {current}")


def parse_fallback_toml(text: str) -> dict[str, Any]:
    result: dict[str, Any] = {}
    current: dict[str, Any] = result
    for line_number, source_line in enumerate(text.splitlines(), start=1):
        line = source_line.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("["):
            raise SourceError(f"Unsupported TOML table on line {line_number}")
        if "=" not in line:
            raise SourceError(f"Invalid TOML assignment on line {line_number}")
        key, raw_value = (item.strip() for item in line.split("=", 1))
        if not re.fullmatch(r"[a-z0-9_]+", key):
            raise SourceError(f"Invalid manifest key on line {line_number}: {key}")
        try:
            value = ast.literal_eval(raw_value)
        except (SyntaxError, ValueError) as error:
            raise SourceError(
                f"Unsupported TOML value on line {line_number}; use quoted strings, integers, or one-line arrays"
            ) from error
        if key in current:
            raise SourceError(f"Duplicate manifest key on line {line_number}: {key}")
        current[key] = value
    return result


def load_manifest(path: Path) -> dict[str, Any]:
    reject_symlink_components(path)
    if not path.is_file() or path.is_symlink():
        raise SourceError(f"Manifest must be a regular file: {path}")
    data = path.read_bytes()
    try:
        if tomllib is not None:
            parsed = tomllib.loads(data.decode("utf-8"))
        else:
            parsed = parse_fallback_toml(data.decode("utf-8"))
    except (UnicodeDecodeError, ValueError) as error:
        raise SourceError(f"Invalid manifest TOML: {error}") from error
    if not isinstance(parsed, dict):
        raise SourceError("Manifest root must be a table")
    return parsed


def require_string(manifest: dict[str, Any], key: str, pattern: re.Pattern[str] | None = None) -> str:
    value = manifest.get(key)
    if not isinstance(value, str) or not value:
        raise SourceError(f"Manifest field {key} must be a non-empty string")
    if pattern is not None and pattern.fullmatch(value) is None:
        raise SourceError(f"Manifest field {key} has an invalid value")
    return value


def require_commands(manifest: dict[str, Any], key: str) -> list[str]:
    value = manifest.get(key)
    if not isinstance(value, list) or not value:
        raise SourceError(f"Manifest field {key} must be a non-empty string array")
    commands: list[str] = []
    for command in value:
        if not isinstance(command, str) or not command.strip() or any(ord(char) < 32 for char in command):
            raise SourceError(f"Manifest field {key} contains an invalid command")
        commands.append(command)
    return commands


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def working_source_digest(source: Path, *, require_index_match: bool = False) -> str:
    flags = run_git(["ls-files", "-v", "-z"], cwd=source).stdout.split("\0")
    if any(entry and (entry[0].islower() or entry[0] == "S") for entry in flags):
        raise SourceError("Tracked source cannot use assume-unchanged or skip-worktree flags")
    digest = hashlib.sha256()
    entries = run_git(["ls-files", "--stage", "-z"], cwd=source).stdout.split("\0")
    for entry in entries:
        if not entry:
            continue
        metadata, name = entry.split("\t", 1)
        mode, expected, stage = metadata.split()
        if stage != "0" or mode not in {"100644", "100755"}:
            raise SourceError("Tracked source must use resolved regular files")
        path = source / name
        reject_symlink_components(path)
        details = path.lstat()
        if not stat.S_ISREG(details.st_mode):
            raise SourceError("Tracked source must be a regular working file")
        blob = hashlib.sha1()
        blob.update(f"blob {details.st_size}\0".encode())
        with path.open("rb") as handle:
            for chunk in iter(lambda: handle.read(1024 * 1024), b""):
                blob.update(chunk)
        observed = blob.hexdigest()
        executable = bool(details.st_mode & stat.S_IXUSR)
        if require_index_match and (observed != expected or executable != (mode == "100755")):
            raise SourceError("Working source bytes or executable mode differ from the committed index")
        digest.update(name.encode() + b"\0" + mode.encode() + b"\0" + observed.encode() + b"\0")
    return digest.hexdigest()


def validate_poc_binding(
    revision: str,
    expected_tree: str,
    expected_historical_vector_hash: str,
) -> dict[str, str]:
    exists = run_git(["cat-file", "-e", f"{revision}^{{commit}}"], cwd=ROOT, check=False)
    if exists.returncode != 0:
        raise SourceError("PoC revision is not available in this repository")
    tree = run_git(["rev-parse", f"{revision}^{{tree}}"], cwd=ROOT).stdout.strip()
    if tree != expected_tree:
        raise SourceError("Canonical PoC tree does not match the paired source")
    fixture = run_git(
        ["show", f"{revision}:{HISTORICAL_VECTOR_MANIFEST_PATH}"],
        cwd=ROOT,
        text=False,
        check=False,
    )
    if fixture.returncode != 0:
        raise SourceError(
            f"PoC revision does not contain {HISTORICAL_VECTOR_MANIFEST_PATH}"
        )
    observed = hashlib.sha256(fixture.stdout).hexdigest()
    if observed != expected_historical_vector_hash:
        raise SourceError("Historical ordinary vector manifest does not match the PoC revision")
    return {
        "revision": revision,
        "tree": tree,
        "historical_vector_manifest": HISTORICAL_VECTOR_MANIFEST_PATH,
        "historical_vector_manifest_sha256": observed,
    }


def hook_path(destination: Path) -> Path:
    git_directory = Path(run_git(["rev-parse", "--absolute-git-dir"], cwd=destination).stdout.strip())
    return git_directory / "source-verification-hooks" / "pre-push"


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
        raise SourceError("Verification assembly unexpectedly has a remote")
    hook = hook_path(destination)
    configured = run_git(["config", "--local", "--get", "core.hooksPath"], cwd=destination).stdout.strip()
    if configured != str(hook.parent) or not hook.is_file() or hook.is_symlink():
        raise SourceError("Deny-all pre-push guard is not installed at the pinned local path")
    if sha256(hook) != expected_hash or not os.access(hook, os.X_OK):
        raise SourceError("Deny-all pre-push guard integrity check failed")
    probe = subprocess.run(
        [str(hook), "source-probe", "local"],
        cwd=destination,
        env=GIT_ENV,
        capture_output=True,
        text=True,
    )
    if probe.returncode != HOOK_EXIT or HOOK_MARKER not in probe.stderr:
        raise SourceError("Deny-all pre-push guard did not reject the probe")
    alternates = hook.parent.parent / "objects" / "info" / "alternates"
    if alternates.exists():
        raise SourceError("Destination may not borrow source objects through alternates")
    working_source_digest(destination, require_index_match=True)


def validate_manifest(path: Path, manifest: dict[str, Any]) -> dict[str, Any]:
    fields = {
        "schema_version", "protocol_version", "companion_repository", "companion_branch",
        "companion_revision", "base_commit", "poc_revision", "poc_tree",
        "validation_snapshot_provenance_sha256", "fixture_manifest_sha256",
        "expected_tree", "native_inventory_manifest_sha256", "native_inventory_sha256", "native_test_catalog_sha256",
        "sapling_spend_params_sha256", "sapling_output_params_sha256",
        "frozen_native_producer_index_sha256", "poc_test_commands", "vizor_test_commands",
    }
    if set(manifest) != fields:
        raise SourceError("The full-source pairing manifest has missing or unknown fields")
    if type(manifest["schema_version"]) is not int or manifest["schema_version"] != 3:
        raise SourceError("The full private companion requires source schema version 3")
    if type(manifest["protocol_version"]) is not int or manifest["protocol_version"] != 1:
        raise SourceError("The paired protocol version is unsupported")
    if manifest["companion_repository"] != REPOSITORY or manifest["companion_branch"] != BRANCH:
        raise SourceError("The companion repository or development branch changed")
    for name in ("companion_revision", "base_commit", "poc_revision", "poc_tree", "expected_tree"):
        require_string(manifest, name, HEX40)
    require_string(manifest, "validation_snapshot_provenance_sha256", HEX64)
    require_string(manifest, "fixture_manifest_sha256", HEX64)
    for name in ("native_inventory_manifest_sha256", "native_inventory_sha256", "native_test_catalog_sha256",
                 "sapling_spend_params_sha256", "sapling_output_params_sha256",
                 "frozen_native_producer_index_sha256"):
        require_string(manifest, name, HEX64)
    result = dict(manifest)
    result["historical_vector_hash"] = manifest["fixture_manifest_sha256"]
    result["poc_commands"] = require_commands(manifest, "poc_test_commands")
    result["vizor_commands"] = require_commands(manifest, "vizor_test_commands")
    return result


def validate_companion(source: Path, manifest: dict[str, Any]) -> dict[str, str]:
    reject_symlink_components(source)
    if not source.is_dir() or source.is_symlink():
        raise SourceError("The companion must be a regular standalone working tree")
    if Path(run_git(["rev-parse", "--show-toplevel"], cwd=source).stdout.strip()).resolve() != source.resolve():
        raise SourceError("Select the companion working-tree root")
    directory = Path(run_git(["rev-parse", "--absolute-git-dir"], cwd=source).stdout.strip())
    reject_symlink_components(directory)
    if directory.resolve() != (source / ".git").resolve() or not directory.is_dir():
        raise SourceError("The companion must own a standalone Git directory")
    if (directory / "objects/info/alternates").exists():
        raise SourceError("The companion must own its Git objects")
    if run_git(["rev-parse", "--is-shallow-repository"], cwd=source).stdout.strip() != "false":
        raise SourceError("The complete companion source history cannot be shallow")
    if run_git(["remote"], cwd=source).stdout.splitlines() != ["origin"]:
        raise SourceError("The companion may have only the designated private origin")
    for direction in ([], ["--push"]):
        if run_git(["remote", "get-url", *direction, "--all", "origin"], cwd=source).stdout.splitlines() != [PRIVATE_URL]:
            raise SourceError("An unexpected fetch or push destination is configured")
    branch = run_git(["branch", "--show-current"], cwd=source).stdout.strip()
    if branch != manifest["companion_branch"]:
        raise SourceError("The companion is not on its pinned development branch")
    head = run_git(["rev-parse", "HEAD"], cwd=source).stdout.strip()
    tree = run_git(["rev-parse", "HEAD^{tree}"], cwd=source).stdout.strip()
    if head != manifest["companion_revision"] or tree != manifest["expected_tree"]:
        raise SourceError("The companion commit/tree differs from the paired source")
    if run_git(["merge-base", "--is-ancestor", manifest["base_commit"], head], cwd=source, check=False).returncode:
        raise SourceError("The full companion must retain the original source history")
    objects = run_git(["rev-list", "--objects", "--missing=print", head], cwd=source)
    if any(line.startswith("?") for line in objects.stdout.splitlines()):
        raise SourceError("The full companion has missing source-history objects")
    if run_git(["status", "--porcelain"], cwd=source).stdout:
        raise SourceError("Commit all companion source before integration verification")
    working_digest = working_source_digest(source, require_index_match=True)
    hooks = directory / "private-companion-hooks"
    configured = run_git(["config", "--local", "--get", "core.hooksPath"], cwd=source).stdout.strip()
    if configured != str(hooks):
        raise SourceError("The private destination/visibility guard is not installed")
    hook = hooks / "pre-push"
    expected = source / "scripts/private-companion-pre-push.sh"
    for path in (hook, expected):
        reject_symlink_components(path)
        if not path.is_file() or path.is_symlink():
            raise SourceError("The private push guard must be a regular file")
    guard = sha256(expected)
    if sha256(hook) != guard or not os.access(hook, os.X_OK):
        raise SourceError("The installed private push guard differs from committed source")
    probe = subprocess.run([str(hook)], cwd=source, env=GIT_ENV, capture_output=True)
    if probe.returncode != HOOK_EXIT:
        raise SourceError("The private push guard did not reject an invalid destination")
    return {"head": head, "tree": tree, "origin": PRIVATE_URL, "branch": branch,
            "working_source_sha256": working_digest, "full_history": "verified",
            "push_guard_sha256": guard}
