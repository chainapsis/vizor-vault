#!/usr/bin/env python3
"""Provenance guard for disk-bounded, long-lived Cargo integration targets."""

from __future__ import annotations

from dataclasses import asdict, dataclass
import fcntl
import hashlib
import json
import os
from pathlib import Path
import shutil
import shlex
import stat
import subprocess
from typing import Iterable, Mapping


SCHEMA = "vizor.cargo-native-cache.v1"
MARKER = ".vizor-native-cache.json"


class CacheError(RuntimeError):
    pass


def helper_sha256() -> str:
    return hashlib.sha256(_file_bytes(Path(__file__).resolve(strict=True))).hexdigest()


def _hash_parts(parts: Iterable[bytes]) -> str:
    value = hashlib.sha256()
    for part in parts:
        value.update(len(part).to_bytes(8, "big"))
        value.update(part)
    return value.hexdigest()


def _file_bytes(path: Path) -> bytes:
    info = path.lstat()
    if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
        raise CacheError(f"Native cache input must be an unlinked regular file: {path}")
    return path.read_bytes()


def _source_file_bytes(root: Path, path: Path) -> bytes:
    try:
        parent = path.parent.resolve(strict=True)
    except OSError as error:
        raise CacheError(f"Native cache source parent is unavailable: {path}") from error
    if not parent.is_relative_to(root):
        raise CacheError(f"Native cache source parent escaped its checkout: {path}")
    return _file_bytes(path)


@dataclass(frozen=True)
class SourceSpec:
    scopes: tuple[str, ...]
    required: tuple[str, ...]
    lock_file: str
    manifest_root: str


COMPANION_SOURCE = SourceSpec(
    scopes=("rust",),
    required=("rust/Cargo.toml", "rust/Cargo.lock"),
    lock_file="rust/Cargo.lock",
    manifest_root="rust",
)


POC_SOURCE = SourceSpec(
    scopes=("Cargo.toml", "Cargo.lock", "crates"),
    required=("Cargo.toml", "Cargo.lock"),
    lock_file="Cargo.lock",
    manifest_root=".",
)


def source_digest(checkout: Path, files: Iterable[str], spec: SourceSpec = COMPANION_SOURCE) -> str:
    root = checkout.resolve(strict=True)
    records: list[bytes] = []
    seen: set[str] = set()
    for relative in sorted(files):
        normalized = Path(relative)
        if normalized.is_absolute() or ".." in normalized.parts:
            raise CacheError("Native cache source inventory escaped its checkout")
        name = normalized.as_posix()
        in_scope = any(name == scope or name.startswith(scope + "/") for scope in spec.scopes)
        if name in seen or not in_scope:
            raise CacheError("Native cache source inventory is invalid")
        seen.add(name)
        path = root / normalized
        if not path.exists() and not path.is_symlink():
            records.extend((name.encode(), b"<deleted-tracked-source>"))
        else:
            records.extend((name.encode(), _source_file_bytes(root, path)))
    if not records or not set(spec.required).issubset(seen):
        raise CacheError("Native cache source inventory lacks Cargo inputs")
    return _hash_parts(records)


def git_source_inventory(checkout: Path, spec: SourceSpec = COMPANION_SOURCE) -> list[str]:
    result = subprocess.run(
        [
            "git", "-C", str(checkout), "ls-files", "-z", "--cached", "--others",
            "--exclude-standard", "--", *spec.scopes,
        ],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=True,
    )
    return [item.decode() for item in result.stdout.split(b"\0") if item]


def filesystem_source_inventory(
    checkout: Path,
    spec: SourceSpec = POC_SOURCE,
) -> list[str]:
    """Inventory a deliberately assembled source tree that has no Git index.

    Directory symlinks and other non-regular leaves are returned as leaves so
    ``source_digest`` rejects them instead of following them.
    """
    root = checkout.resolve(strict=True)
    inventory: list[str] = []

    def visit(relative: Path) -> None:
        path = root / relative
        try:
            info = path.lstat()
        except FileNotFoundError:
            return
        if stat.S_ISDIR(info.st_mode):
            with os.scandir(path) as entries:
                names = sorted(entry.name for entry in entries)
            for name in names:
                visit(relative / name)
        else:
            inventory.append(relative.as_posix())

    for scope in spec.scopes:
        visit(Path(scope))
    return sorted(set(inventory))


def compiler_environment(environment: Mapping[str, str]) -> dict[str, str]:
    exact = {
        "AR", "CC", "CFLAGS", "CXX", "CXXFLAGS", "MACOSX_DEPLOYMENT_TARGET",
        "RUSTC", "RUSTDOC", "RUSTDOCFLAGS", "RUSTFLAGS", "RUSTUP_TOOLCHAIN", "SDKROOT",
        "HOST_AR", "HOST_CC", "HOST_CFLAGS", "HOST_CXX", "HOST_CXXFLAGS",
        "TARGET_AR", "TARGET_CC", "TARGET_CFLAGS", "TARGET_CXX", "TARGET_CXXFLAGS",
        "CARGO_BUILD_RUSTC", "CARGO_BUILD_RUSTC_WRAPPER",
        "CARGO_BUILD_RUSTC_WORKSPACE_WRAPPER", "CARGO_BUILD_RUSTFLAGS",
        "CARGO_BUILD_TARGET", "CARGO_TARGET_DIR",
    }
    prefixes = (
        "AR_", "CC_", "CFLAGS_", "CXX_", "CXXFLAGS_", "RUSTC_",
        "CARGO_ENCODED_RUSTFLAGS", "CARGO_PROFILE_", "CARGO_TARGET_",
    )
    return {
        key: value
        for key, value in sorted(environment.items())
        if key in exact or key.startswith(prefixes)
    }


def compiler_override_executables(environment: Mapping[str, str]) -> list[Path]:
    exact = {
        "AR", "CC", "CXX", "HOST_AR", "HOST_CC", "HOST_CXX", "TARGET_AR",
        "TARGET_CC", "TARGET_CXX", "RUSTC_WRAPPER", "RUSTC_WORKSPACE_WRAPPER",
        "RUSTDOC", "CARGO_BUILD_RUSTC", "CARGO_BUILD_RUSTC_WRAPPER",
        "CARGO_BUILD_RUSTC_WORKSPACE_WRAPPER",
    }
    selected: list[Path] = []
    for key, value in sorted(environment.items()):
        is_target_linker = (
            key.startswith("CARGO_TARGET_") and key.endswith("_LINKER")
        )
        is_target_tool = key.startswith(("AR_", "CC_", "CXX_"))
        if key not in exact and not is_target_linker and not is_target_tool:
            continue
        try:
            arguments = shlex.split(value)
        except ValueError as error:
            raise CacheError(f"Compiler override {key} cannot be parsed") from error
        if not arguments:
            raise CacheError(f"Compiler override {key} is empty")
        executable = shutil.which(arguments[0], path=environment.get("PATH"))
        if executable is None:
            raise CacheError(f"Compiler override {key} is unavailable")
        selected.append(Path(executable).resolve(strict=True))
    return sorted(set(selected))


def _cargo_configuration_files(checkout: Path, environment: Mapping[str, str]) -> list[Path]:
    cargo_home = Path(environment.get("CARGO_HOME", str(Path.home() / ".cargo"))).resolve()
    directories = [checkout.resolve(), checkout.resolve() / "rust"]
    directories.extend(checkout.resolve().parents)
    candidates = {
        directory / name
        for directory in directories
        for name in (".cargo/config", ".cargo/config.toml")
    }
    candidates.update({cargo_home / "config", cargo_home / "config.toml"})
    return sorted(candidates)


def cargo_configuration_digest(checkout: Path, environment: Mapping[str, str]) -> str:
    records: list[bytes] = []
    for path in _cargo_configuration_files(checkout, environment):
        records.append(str(path).encode())
        records.append(_file_bytes(path) if path.exists() or path.is_symlink() else b"<absent>")
    return _hash_parts(records)


@dataclass(frozen=True)
class CacheIdentity:
    checkout: str
    rustc_path: str
    cargo_path: str
    source_sha256: str
    cargo_lock_sha256: str
    rustc_sha256: str
    rustc_version_sha256: str
    cargo_sha256: str
    cargo_version_sha256: str
    cargo_configuration_sha256: str
    compiler_override_tools_sha256: str
    compiler_environment_sha256: str

    @property
    def identity_sha256(self) -> str:
        encoded = json.dumps(asdict(self), sort_keys=True, separators=(",", ":")).encode()
        return _hash_parts([encoded])

def make_identity(
    checkout: Path,
    files: Iterable[str],
    *,
    rustc_path: Path,
    rustc_version: str,
    cargo_path: Path,
    cargo_version: str,
    environment: Mapping[str, str],
    compiler_override_tools: Iterable[Path] = (),
    source_spec: SourceSpec = COMPANION_SOURCE,
) -> CacheIdentity:
    root = checkout.resolve(strict=True)
    lock = root / source_spec.lock_file
    return CacheIdentity(
        checkout=str(root),
        rustc_path=str(rustc_path.resolve(strict=True)),
        cargo_path=str(cargo_path.resolve(strict=True)),
        source_sha256=source_digest(root, files, source_spec),
        cargo_lock_sha256=hashlib.sha256(_source_file_bytes(root, lock)).hexdigest(),
        rustc_sha256=hashlib.sha256(_file_bytes(rustc_path)).hexdigest(),
        rustc_version_sha256=hashlib.sha256(rustc_version.encode()).hexdigest(),
        cargo_sha256=hashlib.sha256(_file_bytes(cargo_path)).hexdigest(),
        cargo_version_sha256=hashlib.sha256(cargo_version.encode()).hexdigest(),
        cargo_configuration_sha256=cargo_configuration_digest(root, environment),
        compiler_override_tools_sha256=_hash_parts(
            item
            for path in sorted({candidate.resolve(strict=True) for candidate in compiler_override_tools})
            for item in (str(path).encode(), _file_bytes(path))
        ),
        compiler_environment_sha256=hashlib.sha256(
            json.dumps(compiler_environment(environment), sort_keys=True, separators=(",", ":")).encode()
        ).hexdigest(),
    )


def collect_identity(
    checkout: Path,
    environment: Mapping[str, str],
    source_spec: SourceSpec = COMPANION_SOURCE,
    source_files: Iterable[str] | None = None,
) -> CacheIdentity:
    toolchain = environment.get("RUSTUP_TOOLCHAIN")
    if not toolchain:
        raise CacheError("RUSTUP_TOOLCHAIN must be pinned before native cache selection")
    rustup = shutil.which("rustup", path=environment.get("PATH"))
    if not rustup:
        raise CacheError("Pinned Rust toolchain resolver is unavailable")

    tools: dict[str, tuple[Path, str]] = {}
    for name, version_arguments in (
        ("rustc", ["--version", "--verbose"]),
        ("cargo", ["--version", "--verbose"]),
    ):
        override = environment.get("RUSTC") if name == "rustc" else None
        if override:
            selected = shutil.which(override, path=environment.get("PATH"))
            if selected is None:
                raise CacheError("RUSTC override is unavailable")
        else:
            selected = subprocess.run(
                [rustup, "which", "--toolchain", toolchain, name],
                env=dict(environment), capture_output=True, text=True, check=True,
            ).stdout.strip()
        executable = Path(selected).resolve(strict=True)
        version = subprocess.run(
            [str(executable), *version_arguments],
            env=dict(environment), capture_output=True, text=True, check=True,
        ).stdout
        tools[name] = (executable, version)
    return make_identity(
        checkout,
        git_source_inventory(checkout, source_spec) if source_files is None else source_files,
        rustc_path=tools["rustc"][0],
        rustc_version=tools["rustc"][1],
        cargo_path=tools["cargo"][0],
        cargo_version=tools["cargo"][1],
        environment=environment,
        source_spec=source_spec,
        compiler_override_tools=compiler_override_executables(environment),
    )


def pin_cache_environment(environment: Mapping[str, str], target: Path) -> dict[str, str]:
    pinned = dict(environment)
    toolchain = pinned.get("RUSTUP_TOOLCHAIN")
    if not toolchain:
        raise CacheError("RUSTUP_TOOLCHAIN must be pinned before native cache selection")
    rustup = shutil.which("rustup", path=pinned.get("PATH"))
    if rustup is None:
        raise CacheError("Pinned Rust toolchain resolver is unavailable")
    selected = subprocess.run(
        [rustup, "which", "--toolchain", toolchain, "rustc"],
        env=pinned, capture_output=True, text=True, check=True,
    ).stdout.strip()
    pinned["RUSTC"] = str(Path(selected).resolve(strict=True))
    pinned["CARGO_TARGET_DIR"] = str(target.absolute())
    return pinned


def workspace_metadata(
    identity: CacheIdentity,
    checkout: Path,
    manifest: Path,
    environment: Mapping[str, str],
) -> dict:
    if environment.get("RUSTC") != identity.rustc_path:
        raise CacheError("Cargo metadata environment does not pin the accepted rustc")
    result = subprocess.run(
        [
            identity.cargo_path, "metadata", "--locked", "--offline",
            "--manifest-path", str(manifest), "--format-version", "1",
        ],
        cwd=checkout, env=dict(environment), capture_output=True, check=False,
    )
    if result.returncode:
        raise CacheError("Pinned Cargo metadata failed: " + result.stderr.decode(errors="replace")[-2048:])
    try:
        value = json.loads(result.stdout)
    except ValueError as error:
        raise CacheError("Pinned Cargo metadata was not JSON") from error
    if not isinstance(value, dict):
        raise CacheError("Pinned Cargo metadata was not an object")
    return value


def require_identity_unchanged(
    expected: CacheIdentity,
    checkout: Path,
    environment: Mapping[str, str],
    source_spec: SourceSpec = COMPANION_SOURCE,
    source_files: Iterable[str] | None = None,
) -> None:
    actual = collect_identity(
        checkout, environment, source_spec=source_spec, source_files=source_files,
    )
    if actual != expected:
        raise CacheError("Native cache identity changed during build or fixture startup")


def marker_value(identity: CacheIdentity) -> dict:
    return {
        "schema": SCHEMA,
        "helperSha256": helper_sha256(),
        "identitySha256": identity.identity_sha256,
        "inputs": asdict(identity),
    }


def local_workspace_packages(
    metadata: Mapping[str, object],
    checkout: Path,
    source_spec: SourceSpec = COMPANION_SOURCE,
) -> list[str]:
    packages = metadata.get("packages")
    members = metadata.get("workspace_members")
    if not isinstance(packages, list) or not isinstance(members, list):
        raise CacheError("Cargo metadata lacks workspace packages")
    member_ids = set(members)
    root = (checkout.resolve(strict=True) / source_spec.manifest_root).resolve(strict=True)
    names: list[str] = []
    for package in packages:
        if not isinstance(package, dict) or package.get("id") not in member_ids:
            continue
        name = package.get("name")
        manifest = package.get("manifest_path")
        if package.get("source") is not None or not isinstance(name, str) or not isinstance(manifest, str):
            raise CacheError("Workspace package metadata is not local")
        manifest_path = Path(manifest).resolve(strict=True)
        if not manifest_path.is_relative_to(root):
            raise CacheError("Workspace package escaped selected manifest source")
        names.append(name)
    if not names or len(names) != len(member_ids) or len(set(names)) != len(names):
        raise CacheError("Cargo metadata workspace membership is incomplete")
    return sorted(names)


class CacheLease:
    """Exclusive ownership of one stable shared target through fixture exit."""

    def __init__(self, target: Path, identity: CacheIdentity):
        self.identity = identity
        self.target = target
        if self.target.is_symlink():
            raise CacheError("Native cache target must not be a symlink")
        self.target.mkdir(parents=True, exist_ok=True)
        if not self.target.is_dir() or self.target.is_symlink():
            raise CacheError("Native cache target must be a directory")
        lock_path = self.target.with_name(
            f".{self.target.name}.vizor-native-cache.lock"
        )
        flags = os.O_CREAT | os.O_RDWR
        if hasattr(os, "O_NOFOLLOW"):
            flags |= os.O_NOFOLLOW
        try:
            descriptor = os.open(lock_path, flags, 0o600)
        except OSError as error:
            raise CacheError("Native cache lease lock is unavailable") from error
        lock_info = os.fstat(descriptor)
        if not stat.S_ISREG(lock_info.st_mode) or lock_info.st_nlink != 1:
            os.close(descriptor)
            raise CacheError("Native cache lease lock must be an unlinked regular file")
        self._lock = os.fdopen(descriptor, "a+b")
        fcntl.flock(self._lock, fcntl.LOCK_EX)

    @property
    def marker(self) -> Path:
        return self.target / MARKER

    def reusable(self) -> bool:
        try:
            marker_info = self.marker.lstat()
        except FileNotFoundError:
            return False
        if not stat.S_ISREG(marker_info.st_mode) or marker_info.st_nlink != 1:
            return False
        try:
            return json.loads(self.marker.read_bytes()) == marker_value(self.identity)
        except (OSError, ValueError):
            return False

    def prepare_commands(self, manifest: Path, packages: Iterable[str]) -> list[list[str]]:
        if self.reusable():
            return []
        if self.marker.is_symlink():
            raise CacheError("Native cache marker must not be a symlink")
        if self.marker.exists():
            self.marker.unlink()
        package_list = sorted(set(packages))
        if not package_list:
            raise CacheError("No local workspace packages were selected for cache invalidation")
        command = [
            self.identity.cargo_path, "clean", "--locked", "--offline",
            "--manifest-path", str(manifest), "--target-dir",
            str(self.target),
        ]
        for package in package_list:
            command.extend(("-p", package))
        return [command]

    def commit(self) -> None:
        value = marker_value(self.identity)
        temporary = self.marker.with_suffix(f".pending-{os.getpid()}")
        if temporary.exists() or temporary.is_symlink():
            raise CacheError("Stale native cache marker temporary exists")
        with temporary.open("xb") as stream:
            stream.write((json.dumps(value, sort_keys=True) + "\n").encode())
            stream.flush()
            os.fsync(stream.fileno())
        temporary.replace(self.marker)

    def close(self) -> None:
        if not self._lock.closed:
            fcntl.flock(self._lock, fcntl.LOCK_UN)
            self._lock.close()

    def __enter__(self) -> "CacheLease":
        return self

    def __exit__(self, *_exc) -> None:
        self.close()


@dataclass
class PreparedCompanionCache:
    checkout: Path
    environment: dict[str, str]
    identity: CacheIdentity
    lease: CacheLease
    packages: list[str]
    helper_digest: str

    def fixture_command(self, fixture_test: str) -> list[str]:
        return [
            self.identity.cargo_path, "test", "--locked", "--offline",
            "--manifest-path", "rust/Cargo.toml", "--lib", fixture_test,
            "--", "--ignored", "--exact", "--nocapture",
        ]

    def verify_unchanged(self) -> None:
        require_identity_unchanged(
            self.identity, self.checkout, self.environment, COMPANION_SOURCE,
            git_source_inventory(self.checkout, COMPANION_SOURCE),
        )
        if helper_sha256() != self.helper_digest:
            raise CacheError("Native cache helper changed during fixture execution")

    def mark_ready(self) -> None:
        self.verify_unchanged()
        self.lease.commit()

    def receipt(self) -> dict:
        return {
            "target": str(self.lease.target),
            "packages": self.packages,
            "marker": marker_value(self.identity),
            "helperSha256": self.helper_digest,
            "markerCommittedAfterReady": False,
            "verifiedUnchangedAfterExit": False,
        }

    def close(self) -> None:
        self.lease.close()


def prepare_companion_cache(
    checkout: Path,
    target: Path,
    environment: Mapping[str, str],
    fixture_test: str,
    run_command,
) -> PreparedCompanionCache:
    helper_digest = helper_sha256()
    pinned = pin_cache_environment(dict(environment, CARGO_INCREMENTAL="0"), target)
    files = git_source_inventory(checkout, COMPANION_SOURCE)
    identity = collect_identity(checkout, pinned, COMPANION_SOURCE, files)
    lease = CacheLease(target, identity)
    try:
        require_identity_unchanged(
            identity, checkout, pinned, COMPANION_SOURCE,
            git_source_inventory(checkout, COMPANION_SOURCE),
        )
        metadata = workspace_metadata(identity, checkout, checkout / "rust/Cargo.toml", pinned)
        packages = local_workspace_packages(metadata, checkout, COMPANION_SOURCE)
        for command in lease.prepare_commands(checkout / "rust/Cargo.toml", packages):
            run_command("fixture-cache-clean", command, cwd=checkout, environment=pinned)
        run_command(
            "fixture-host-build",
            [
                identity.cargo_path, "test", "--locked", "--offline",
                "--manifest-path", "rust/Cargo.toml", "--lib", fixture_test,
                "--no-run",
            ],
            cwd=checkout,
            environment=pinned,
        )
        prepared = PreparedCompanionCache(
            checkout, pinned, identity, lease, packages, helper_digest,
        )
        prepared.verify_unchanged()
        return prepared
    except BaseException:
        lease.close()
        raise
