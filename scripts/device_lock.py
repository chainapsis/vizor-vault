#!/usr/bin/env python3
"""Per-device exclusive lock files for Vizor Vault UI test runs.

Lock files live in /private/tmp (or --lock-dir in tests):
  - iOS simulator:    vault-ui-test.ios-<UDID>.lock
  - Android emulator: vault-ui-test.android-<port>.lock
  - Legacy shared:    vault-ui-test.lock

Files are created exclusively with O_EXCL (never flock), contain:
  pid <pid> <sha9> <name> <HH:MM:SS>
and are removed only by the owner that created them. While legacy runners
still coordinate through vault-ui-test.lock, the legacy simulator UDID and
emulator port also acquire and hold vault-ui-test.lock. Other devices never
touch the legacy lock file.
"""
from __future__ import annotations

import argparse
from contextlib import contextmanager
import errno
import os
from pathlib import Path
import re
import signal
import stat
import subprocess
import sys
import time
from typing import Iterator

DEFAULT_LOCK_DIR = Path("/private/tmp")
LEGACY_LOCK_NAME = "vault-ui-test.lock"
LEGACY_IOS_UDID = "8CC0263E-C675-41E1-94C9-4C6FD1AA4277"
LEGACY_ANDROID_PORT = "5584"

UUID_RE = re.compile(r"^[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}$")
PORT_RE = re.compile(r"^[0-9]{1,5}$")
SHA9_RE = re.compile(r"^[0-9a-f]{9}$")
NAME_RE = re.compile(r"^[A-Za-z0-9._-]+$")
CLOCK_RE = re.compile(r"^[0-9]{2}:[0-9]{2}:[0-9]{2}$")
MAX_LOCK_BYTES = 4096


class DeviceLockError(RuntimeError):
    pass


class DeviceLockTimeout(DeviceLockError):
    pass


def normalize_device(platform: str, device: str) -> tuple[str, str]:
    if platform == "ios":
        normalized = device.strip().upper()
        if not UUID_RE.fullmatch(normalized):
            raise DeviceLockError(f"invalid iOS simulator UDID: {device!r}")
        return "ios", normalized
    if platform == "android":
        raw = device.strip()
        if raw.startswith("emulator-"):
            raw = raw.removeprefix("emulator-")
        if not PORT_RE.fullmatch(raw):
            raise DeviceLockError(f"invalid Android emulator port: {device!r}")
        port = int(raw)
        if not 1 <= port <= 65535:
            raise DeviceLockError(f"Android emulator port out of range: {device!r}")
        return "android", str(port)
    raise DeviceLockError(f"unsupported platform: {platform!r}")


def lock_paths(
    platform: str,
    device: str,
    *,
    lock_dir: Path = DEFAULT_LOCK_DIR,
) -> list[Path]:
    """Return lock paths in acquisition order (legacy first when bridged)."""
    kind, ident = normalize_device(platform, device)
    base = Path(lock_dir)
    if kind == "ios":
        device_lock = base / f"vault-ui-test.ios-{ident}.lock"
        uses_legacy = ident == LEGACY_IOS_UDID
    else:
        device_lock = base / f"vault-ui-test.android-{ident}.lock"
        uses_legacy = ident == LEGACY_ANDROID_PORT
    if uses_legacy:
        return [base / LEGACY_LOCK_NAME, device_lock]
    return [device_lock]


def format_lock_payload(
    *,
    pid: int,
    sha9: str,
    name: str,
    clock: str | None = None,
) -> bytes:
    if type(pid) is not int or pid <= 0:
        raise DeviceLockError(f"invalid owner pid: {pid!r}")
    if not SHA9_RE.fullmatch(sha9):
        raise DeviceLockError(f"invalid sha9 (expected 9 lowercase hex chars): {sha9!r}")
    if not NAME_RE.fullmatch(name):
        raise DeviceLockError(f"invalid lock name: {name!r}")
    stamp = time.strftime("%H:%M:%S") if clock is None else clock
    if not CLOCK_RE.fullmatch(stamp):
        raise DeviceLockError(f"invalid clock timestamp: {stamp!r}")
    return f"pid {pid} {sha9} {name} {stamp}\n".encode("ascii")


def _try_create_exclusive(path: Path, payload: bytes) -> bool:
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL
    if hasattr(os, "O_NOFOLLOW"):
        flags |= os.O_NOFOLLOW
    try:
        fd = os.open(path, flags, 0o644)
    except FileExistsError:
        return False
    except OSError as error:
        if error.errno == errno.EEXIST:
            return False
        raise DeviceLockError(f"failed to create lock {path}: {error}") from error
    try:
        written = 0
        while written < len(payload):
            n = os.write(fd, payload[written:])
            if n <= 0:
                raise DeviceLockError(f"short write while creating lock {path}")
            written += n
        os.fsync(fd)
    except Exception:
        os.close(fd)
        try:
            os.unlink(path)
        except OSError:
            pass
        raise
    os.close(fd)
    return True


def _read_lock_bytes(path: Path) -> bytes | None:
    flags = os.O_RDONLY
    if hasattr(os, "O_NOFOLLOW"):
        flags |= os.O_NOFOLLOW
    try:
        fd = os.open(path, flags)
    except FileNotFoundError:
        return None
    except OSError as error:
        if error.errno == errno.ELOOP:
            return None
        raise
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_size > MAX_LOCK_BYTES:
            return None
        return os.read(fd, MAX_LOCK_BYTES + 1)
    finally:
        os.close(fd)


def _unlink_if_owned(path: Path, expected_payload: bytes) -> bool:
    actual = _read_lock_bytes(path)
    if actual != expected_payload:
        return False
    try:
        os.unlink(path)
    except FileNotFoundError:
        return False
    return True


class DeviceLock:
    """Exclusive per-device lock (plus legacy bridge when required)."""

    def __init__(
        self,
        platform: str,
        device: str,
        *,
        sha9: str,
        name: str,
        lock_dir: Path = DEFAULT_LOCK_DIR,
        owner_pid: int | None = None,
        timeout_s: float = 1800.0,
        poll_interval_s: float = 0.2,
    ) -> None:
        self.platform, self.device = normalize_device(platform, device)
        self.lock_dir = Path(lock_dir)
        self.paths = lock_paths(self.platform, self.device, lock_dir=self.lock_dir)
        self.owner_pid = os.getpid() if owner_pid is None else owner_pid
        self.sha9 = sha9
        self.name = name
        self.timeout_s = float(timeout_s)
        self.poll_interval_s = float(poll_interval_s)
        self.payload: bytes | None = None
        self._held: list[Path] = []

    def acquire(self) -> list[Path]:
        if self._held:
            raise DeviceLockError("lock already held by this instance")
        self.lock_dir.mkdir(parents=True, exist_ok=True)
        payload = format_lock_payload(pid=self.owner_pid, sha9=self.sha9, name=self.name)
        deadline = time.monotonic() + self.timeout_s
        while True:
            acquired: list[Path] = []
            all_ok = True
            for path in self.paths:
                if _try_create_exclusive(path, payload):
                    acquired.append(path)
                else:
                    all_ok = False
                    break
            if all_ok:
                self.payload = payload
                self._held = acquired
                return list(acquired)
            for path in reversed(acquired):
                _unlink_if_owned(path, payload)
            if time.monotonic() >= deadline:
                raise DeviceLockTimeout(
                    f"timed out waiting for lock(s) {[str(p) for p in self.paths]} "
                    f"after {self.timeout_s}s"
                )
            time.sleep(self.poll_interval_s)

    def release(self) -> list[Path]:
        removed: list[Path] = []
        if self.payload is None:
            return removed
        payload = self.payload
        held = self._held
        self._held = []
        self.payload = None
        for path in reversed(held):
            if _unlink_if_owned(path, payload):
                removed.append(path)
        return removed


@contextmanager
def device_lock(
    platform: str,
    device: str,
    *,
    sha9: str,
    name: str,
    lock_dir: Path = DEFAULT_LOCK_DIR,
    owner_pid: int | None = None,
    timeout_s: float = 1800.0,
    poll_interval_s: float = 0.2,
) -> Iterator[DeviceLock]:
    lock = DeviceLock(
        platform,
        device,
        sha9=sha9,
        name=name,
        lock_dir=lock_dir,
        owner_pid=owner_pid,
        timeout_s=timeout_s,
        poll_interval_s=poll_interval_s,
    )
    lock.acquire()
    try:
        yield lock
    finally:
        lock.release()


def _run_with_lock(args: argparse.Namespace) -> int:
    command = list(args.command)
    if command and command[0] == "--":
        command = command[1:]
    if not command:
        raise DeviceLockError("missing command to execute after --")

    lock = DeviceLock(
        args.platform,
        args.device,
        sha9=args.sha9,
        name=args.name,
        lock_dir=args.lock_dir,
        timeout_s=args.timeout,
        poll_interval_s=args.poll_interval,
    )
    child: subprocess.Popen[bytes] | None = None
    received_signal: int | None = None

    def _forward_signal(signum: int, _frame: object) -> None:
        nonlocal received_signal
        received_signal = signum
        if child is not None and child.poll() is None:
            try:
                os.killpg(child.pid, signum)
            except ProcessLookupError:
                pass
            except OSError:
                try:
                    child.send_signal(signum)
                except OSError:
                    pass

    prev_sigterm = signal.signal(signal.SIGTERM, _forward_signal)
    prev_sigint = signal.signal(signal.SIGINT, _forward_signal)
    try:
        held = lock.acquire()
        if args.verbose:
            print(
                f"LOCK_ACQUIRED {time.strftime('%H:%M:%S')} "
                f"paths={','.join(str(p) for p in held)} "
                f"content={lock.payload.decode('ascii').strip() if lock.payload else ''}",
                flush=True,
            )
        if received_signal is not None:
            return 128 + received_signal
        child = subprocess.Popen(command, start_new_session=True)
        if received_signal is not None:
            _forward_signal(received_signal, None)
        while True:
            try:
                rc = child.wait()
                break
            except InterruptedError:
                continue
        if rc < 0:
            return 128 + abs(rc)
        if received_signal is not None and rc == 0:
            return 128 + received_signal
        return rc
    finally:
        signal.signal(signal.SIGTERM, prev_sigterm)
        signal.signal(signal.SIGINT, prev_sigint)
        removed = lock.release()
        if args.verbose and removed:
            print(
                f"LOCK_RELEASED {time.strftime('%H:%M:%S')} "
                f"paths={','.join(str(p) for p in removed)}",
                flush=True,
            )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="subcommand", required=True)

    paths_cmd = sub.add_parser("paths", help="Print lock paths for a device")
    paths_cmd.add_argument("--platform", choices=("ios", "android"), required=True)
    paths_cmd.add_argument("--device", required=True)
    paths_cmd.add_argument("--lock-dir", type=Path, default=DEFAULT_LOCK_DIR)

    run_cmd = sub.add_parser("run", help="Hold device lock(s) while running a command")
    run_cmd.add_argument("--platform", choices=("ios", "android"), required=True)
    run_cmd.add_argument("--device", required=True)
    run_cmd.add_argument("--sha9", required=True)
    run_cmd.add_argument("--name", required=True)
    run_cmd.add_argument("--lock-dir", type=Path, default=DEFAULT_LOCK_DIR)
    run_cmd.add_argument("--timeout", type=float, default=1800.0)
    run_cmd.add_argument("--poll-interval", type=float, default=0.2)
    run_cmd.add_argument("--verbose", action="store_true")
    run_cmd.add_argument("command", nargs=argparse.REMAINDER)

    args = parser.parse_args(argv)
    try:
        if args.subcommand == "paths":
            for path in lock_paths(args.platform, args.device, lock_dir=args.lock_dir):
                print(path)
            return 0
        if args.subcommand == "run":
            return _run_with_lock(args)
        raise DeviceLockError(f"unknown subcommand: {args.subcommand}")
    except DeviceLockTimeout as error:
        print(f"LOCK_TIMEOUT: {error}", file=sys.stderr)
        return 4
    except DeviceLockError as error:
        print(f"LOCK_ERROR: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())


@contextmanager
def parallel_bridge(sha9: str, *, lock_dir: Path = DEFAULT_LOCK_DIR):
    """One parent owns the legacy exclusion while children take device locks."""
    bridge = DeviceLock("ios", LEGACY_IOS_UDID, name="signing-parallel", sha9=sha9, lock_dir=lock_dir)
    bridge.paths = [lock_dir / LEGACY_LOCK_NAME]
    bridge.acquire()
    try:
        yield
    finally:
        bridge.release()


@contextmanager
def adapter_lock(platform: str, device: str, name: str, *, lock_dir: Path = DEFAULT_LOCK_DIR):
    sha = subprocess.check_output(["git", "rev-parse", "HEAD"],
                                  cwd=Path(__file__).resolve().parent, text=True).strip()[:9]
    lock = DeviceLock(platform, device, sha9=sha, name=name, lock_dir=lock_dir)
    if len(lock.paths) == 2:
        payload = _read_lock_bytes(lock.paths[0]) or b""
        if re.fullmatch(rb"pid %d %s signing-parallel \d\d:\d\d:\d\d\n" %
                        (os.getppid(), sha.encode()), payload):
            lock.paths = lock.paths[1:]
    lock.acquire()
    try:
        yield
    finally:
        lock.release()
