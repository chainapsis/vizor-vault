#!/usr/bin/env python3
"""Observe task-owned emulator app-UID counters; never infer network isolation."""

import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import re
import runpy
import selectors
import stat
import subprocess
import sys
import time
import uuid


ROOT = Path(__file__).resolve().parents[1]
SCHEMA = "vizor.android-uid-network.v1"
COUNTERS = ("rxBytes", "rxPackets", "txBytes", "txPackets")
PACKAGES = ("com.keplr.vizor.vault.e2e", "com.keplr.vizor.vault.inspection")
MAX_DUMP = 4 * 1024 * 1024
# Android 16 NetworkStatsService.dumpAppUidStatsMapLocked and BpfDump.dumpMap.
# https://android.googlesource.com/platform/packages/modules/Connectivity/+/refs/heads/android16-release/service-t/src/com/android/server/net/NetworkStatsService.java
MAP_HEADER = "uid rxBytes rxPackets txBytes txPackets"
LIMITS = [
    "Only the selected app UID is retained; this does not detect attempted or blocked network calls.",
    "BPF counters and identity checks are separate observations, not an atomic capture.",
    "Absent UID rows, unavailable maps and changed identities are not zero traffic.",
    "Emulator observations do not establish physical radios, OS trust or product-wide network isolation.",
]


def parse_uid_map(text, uid):
    if len(text.encode()) > MAX_DUMP:
        raise RuntimeError("Network dump exceeds its bound")
    lines = [line.strip() for line in text.splitlines()]
    if lines.count("mAppUidStatsMap: OK") != 1 or lines.count("mAppUidStatsMap:") != 1:
        raise RuntimeError("App UID BPF map is unavailable or ambiguous")
    start = lines.index("mAppUidStatsMap:") + 1
    if start >= len(lines) or lines[start] != MAP_HEADER:
        raise RuntimeError("Unknown app UID counter schema")
    found = None
    terminated = False
    for line in lines[start + 1:]:
        if line in ("mStatsMapA:", "mStatsMapB:", "mIfaceStatsMap:"):
            terminated = True
            break
        if not line:
            continue
        if not re.fullmatch(r"[0-9]{1,10}(?:\s+[0-9]{1,20}){4}", line):
            raise RuntimeError("Incomplete or unstable app UID map dump")
        values = [int(value) for value in line.split()]
        if values[0] >= 2**32 or any(value >= 2**64 for value in values[1:]):
            raise RuntimeError("App UID counters exceed their integer bounds")
        if values[0] == uid:
            if found is not None:
                raise RuntimeError("Duplicate target UID during map iteration")
            found = dict(zip(COUNTERS, values[1:]))
    if not terminated:
        raise RuntimeError("Truncated app UID map dump")
    return found


def package_uid(text, package):
    rows = []
    for line in text.splitlines():
        match = re.fullmatch(r"package:([a-zA-Z0-9_.]+) uid:([0-9]{1,10})", line.strip())
        if not match:
            raise RuntimeError("Unknown package UID listing")
        rows.append((match[1], int(match[2])))
    selected = [uid for name, uid in rows if name == package]
    if len(selected) != 1 or not 10000 <= selected[0] < 20000:
        raise RuntimeError("Selected package does not have one user-zero app UID")
    if sum(uid == selected[0] for _, uid in rows) != 1:
        raise RuntimeError("Selected app UID is shared")
    return selected[0]


def compare_snapshots(before, after):
    for value in (before, after):
        if value.get("schema") != SCHEMA or value.get("status") != "captured":
            raise RuntimeError("Both snapshots must contain observed counters")
        counts = value.get("counters")
        if not isinstance(counts, dict) or set(counts) != set(COUNTERS):
            raise RuntimeError("Incomplete counter values")
        if any(type(number) is not int or not 0 <= number < 2**64 for number in counts.values()):
            raise RuntimeError("Invalid counter values")
        for key in ("startedAtUnixNs", "completedAtUnixNs"):
            if type(value.get(key)) is not int or value[key] <= 0:
                raise RuntimeError("Invalid snapshot time")
        if value["startedAtUnixNs"] > value["completedAtUnixNs"]:
            raise RuntimeError("Reversed snapshot time")
        target = value.get("target")
        if not isinstance(target, dict) or set(target) != {
            "serial", "avd", "bootId", "package", "uid", "apkSha256", "apkPathSha256"
        }:
            raise RuntimeError("Incomplete target identity")
        if (
            not isinstance(target["serial"], str) or not re.fullmatch(r"emulator-[0-9]+", target["serial"])
            or not isinstance(target["avd"], str) or not re.fullmatch(r"[a-zA-Z0-9_.-]{1,100}", target["avd"])
            or target["package"] not in PACKAGES or type(target["uid"]) is not int or not 10000 <= target["uid"] < 20000
            or not isinstance(target["bootId"], str) or not re.fullmatch(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}", target["bootId"])
        ):
            raise RuntimeError("Invalid target identity")
        for digest in (value.get("collectorSha256"), target["apkSha256"], target["apkPathSha256"]):
            if not isinstance(digest, str) or not re.fullmatch(r"[0-9a-f]{64}", digest):
                raise RuntimeError("Invalid source or APK digest")
    if not before.get("target") or before["target"] != after.get("target"):
        raise RuntimeError("Device, boot, UID or installed APK identity changed")
    if before.get("collectorSha256") != after.get("collectorSha256"):
        raise RuntimeError("Collector source changed between snapshots")
    if before["completedAtUnixNs"] > after["startedAtUnixNs"]:
        raise RuntimeError("Snapshot windows overlap or are reversed")
    delta = {key: after["counters"][key] - before["counters"][key] for key in COUNTERS}
    if any(value < 0 for value in delta.values()):
        raise RuntimeError("App UID counters reset between snapshots")
    return {"schema": "vizor.android-uid-network-delta.v1", "status": "observed",
            "target": before["target"], "delta": delta, "networkIsolationEstablished": False,
            "limits": LIMITS}


def adb_output(command):
    process = subprocess.Popen([str(value) for value in command], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    selector = selectors.DefaultSelector()
    output = bytearray()
    deadline = time.monotonic() + 30
    try:
        os.set_blocking(process.stdout.fileno(), False)
        selector.register(process.stdout, selectors.EVENT_READ)
        while selector.get_map():
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise RuntimeError("ADB observation timed out")
            for key, _ in selector.select(remaining):
                chunk = os.read(key.fd, 65536)
                if not chunk:
                    selector.unregister(key.fileobj)
                    continue
                output.extend(chunk)
                if len(output) > MAX_DUMP:
                    raise RuntimeError("ADB observation exceeds its bound")
        if process.wait(timeout=max(0.01, deadline - time.monotonic())) != 0:
            raise RuntimeError("ADB observation failed")
        return bytes(output).decode("utf-8")
    finally:
        selector.close()
        if process.poll() is None:
            process.kill()  # Only this observer's local ADB reader, never an app.
            process.wait(timeout=5)
        process.stdout.close()


def app_identity(target, package):
    uid = package_uid(adb_output([*target, "shell", "cmd", "package", "list", "packages", "--user", "0", "-U"]), package)
    paths = adb_output([*target, "shell", "pm", "path", package]).splitlines()
    if len(paths) != 1 or not re.fullmatch(r"package:/data/app/[a-zA-Z0-9_./=+~-]+/base\.apk", paths[0]):
        raise RuntimeError("Installed package must have one base APK")
    path = paths[0][len("package:"):]
    result = adb_output([*target, "shell", "sha256sum", path]).split()
    if len(result) != 2 or not re.fullmatch(r"[0-9a-f]{64}", result[0]) or result[1] != path:
        raise RuntimeError("Cannot bind the installed APK digest")
    return {"package": package, "uid": uid, "apkSha256": result[0], "apkPathSha256": hashlib.sha256(path.encode()).hexdigest()}


def collect(serial, avd, package):
    if not re.fullmatch(r"emulator-[0-9]+", serial) or package not in PACKAGES:
        raise RuntimeError("Observer accepts only explicitly owned test emulator packages")
    resource_path = ROOT / "artifacts/platform-test-resources.json"
    details = resource_path.lstat()
    if resource_path.is_symlink() or not stat.S_ISREG(details.st_mode) or details.st_nlink != 1 or not 0 < details.st_size <= 64 * 1024:
        raise RuntimeError("Task resource descriptor must be one bounded regular file")
    resources = json.loads(resource_path.read_text())["android_emulator"]
    if resources["name"] != avd or serial != f"emulator-{resources['port']}":
        raise RuntimeError("Target does not match the task-owned resource descriptor")
    inspection = runpy.run_path(str(ROOT / "scripts/inspect-android-artifact.py"))
    sdk = inspection["find_build_tools"]()[0]
    target = [sdk / "platform-tools/adb", "-s", serial]
    if adb_output([*target, "emu", "avd", "name"]).splitlines() != [avd, "OK"]:
        raise RuntimeError("Unexpected emulator AVD")
    if adb_output([*target, "shell", "getprop", "ro.kernel.qemu"]).strip() != "1":
        raise RuntimeError("Target is not an emulator")
    boot = adb_output([*target, "shell", "cat", "/proc/sys/kernel/random/boot_id"]).strip()
    if not re.fullmatch(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}", boot):
        raise RuntimeError("Invalid emulator boot identity")
    before = app_identity(target, package)
    # Read the cumulative BPF map, not coarse historical buckets. No forced
    # poll, radio change, package installation, launch, stop or reset occurs.
    raw = adb_output([*target, "shell", "dumpsys", "netstats"])
    counters = parse_uid_map(raw, before["uid"])
    after = app_identity(target, package)
    boot_after = adb_output([*target, "shell", "cat", "/proc/sys/kernel/random/boot_id"]).strip()
    if before != after or boot_after != boot:
        raise RuntimeError("App or boot identity changed during observation")
    return {"target": {"serial": serial, "avd": avd, "bootId": boot, **before},
            "counters": counters, "dumpSha256": hashlib.sha256(raw.encode()).hexdigest(),
            "dumpBytes": len(raw.encode())}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--serial", required=True)
    parser.add_argument("--avd", required=True)
    parser.add_argument("--package", required=True, choices=PACKAGES)
    args = parser.parse_args()
    base = ROOT / "artifacts/android-uid-network"
    if (ROOT / "artifacts").is_symlink() or base.is_symlink():
        raise RuntimeError("Observation output must remain in the task artifacts directory")
    out = base / uuid.uuid4().hex
    out.mkdir(parents=True, exist_ok=False)
    report = {"schema": SCHEMA, "startedAtUnixNs": time.time_ns(),
              "collectorSha256": hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
              "networkIsolationEstablished": False, "limits": LIMITS}
    code = 1
    try:
        report.update(collect(args.serial, args.avd, args.package))
        report["status"] = "captured" if report["counters"] is not None else "unavailable"
        code = 0 if report["status"] == "captured" else 2
    except (RuntimeError, OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as error:
        report.update(status="failed", error=str(error))
    report.update(completedAtUnixNs=time.time_ns(), recordedAtUtc=datetime.datetime.now(datetime.timezone.utc).isoformat())
    path = out / "snapshot.json"
    with path.open("x") as stream:
        json.dump(report, stream, indent=2)
        stream.write("\n")
    print(json.dumps({"status": report["status"], "report": str(path), "networkIsolationEstablished": False}))
    return code


if __name__ == "__main__":
    sys.exit(main())
