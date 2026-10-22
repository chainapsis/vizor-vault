#!/usr/bin/env python3
"""Verify native packaging retires only the superseded library after validation."""

import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class NativeLibraryRenameTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.base = Path(self.temporary.name)
        self.project = self.base / "source with spaces"
        self.scripts = self.project / "scripts"
        self.scripts.mkdir(parents=True)
        shutil.copy2(
            ROOT / "scripts/build-mobile-native.sh",
            self.scripts / "build-mobile-native.sh",
        )
        (self.scripts / "native-build-rustc.py").write_text(
            "#!/usr/bin/env python3\n"
        )
        (self.scripts / "native-build-rustc.py").chmod(0o755)
        (self.scripts / "check-rng-backend.py").write_text(
            "#!/usr/bin/env python3\n"
            "import os, sys\n"
            "raise SystemExit(1 if os.environ.get('FAKE_RNG_FAIL') else 0)\n"
        )
        (self.scripts / "check-rng-backend.py").chmod(0o755)

        self.tools = self.base / "tools"
        self.tools.mkdir()
        (self.tools / "rustup").write_text(
            "#!/bin/sh\n"
            "printf '%s\\n' aarch64-linux-android aarch64-apple-ios\n"
        )
        (self.tools / "rustup").chmod(0o755)
        (self.tools / "cargo").write_text(
            "#!/usr/bin/env python3\n"
            "import os, pathlib, sys\n"
            "if os.environ.get('FAKE_CARGO_FAIL'):\n"
            "    raise SystemExit(1)\n"
            "args = sys.argv[1:]\n"
            "if args[0] == 'build':\n"
            "    target = args[args.index('--target') + 1]\n"
            "    target_dir = pathlib.Path(args[args.index('--target-dir') + 1])\n"
            "    suffix = '.so' if target == 'aarch64-linux-android' else '.a'\n"
            "    output = target_dir / target / 'release' / ('libvault_mobile' + suffix)\n"
            "    output.parent.mkdir(parents=True, exist_ok=True)\n"
            "    output.write_bytes(b'new vault library')\n"
        )
        (self.tools / "cargo").chmod(0o755)

        self.ndk = self.base / "ndk"
        ndk_tools = self.ndk / "toolchains/llvm/prebuilt/darwin-x86_64/bin"
        ndk_tools.mkdir(parents=True)
        for name in ("aarch64-linux-android30-clang", "llvm-ar"):
            tool = ndk_tools / name
            tool.write_text("#!/bin/sh\nexit 0\n")
            tool.chmod(0o755)

    def tearDown(self):
        self.temporary.cleanup()

    def run_script(self, lane, action="build", **overrides):
        env = dict(os.environ)
        env.update(
            PATH=str(self.tools) + os.pathsep + env["PATH"],
            ANDROID_NDK_HOME=str(self.ndk),
            PLATFORM_NAME="iphoneos",
        )
        env.update(overrides)
        return subprocess.run(
            ["bash", str(self.scripts / "build-mobile-native.sh"), lane, action],
            cwd=self.project,
            env=env,
            capture_output=True,
            text=True,
        )

    def packaging_paths(self, lane):
        if lane == "android":
            output = self.project / "app/android/app/src/main/jniLibs/arm64-v8a"
            return output / "libseal_mobile.so", output / "libvault_mobile.so"
        output = self.project / "app/ios/Native/iphoneos"
        return output / "libseal_mobile.a", output / "libvault_mobile.a"

    def seed_packaged_libraries(self, lane):
        old, new = self.packaging_paths(lane)
        old.parent.mkdir(parents=True)
        old.write_bytes(b"old seal library")
        unrelated = old.parent / "libunrelated.a"
        unrelated.write_bytes(b"unrelated library")
        return old, new, unrelated

    def test_successful_android_and_ios_builds_replace_only_old_library(self):
        for lane in ("android", "ios"):
            with self.subTest(lane=lane):
                old, new, unrelated = self.seed_packaged_libraries(lane)

                result = self.run_script(lane)

                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertFalse(old.exists())
                self.assertEqual(new.read_bytes(), b"new vault library")
                self.assertEqual(unrelated.read_bytes(), b"unrelated library")

    def test_failed_build_preserves_existing_old_library(self):
        old, new, unrelated = self.seed_packaged_libraries("android")

        result = self.run_script("android", FAKE_CARGO_FAIL="1")

        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(old.read_bytes(), b"old seal library")
        self.assertFalse(new.exists())
        self.assertEqual(unrelated.read_bytes(), b"unrelated library")

    def test_failed_rng_validation_preserves_existing_old_library(self):
        old, new, unrelated = self.seed_packaged_libraries("ios")

        result = self.run_script("ios", FAKE_RNG_FAIL="1")

        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(old.read_bytes(), b"old seal library")
        self.assertFalse(new.exists())
        self.assertEqual(unrelated.read_bytes(), b"unrelated library")

    def test_failed_clippy_preserves_existing_old_library(self):
        old, new, unrelated = self.seed_packaged_libraries("android")

        result = self.run_script("android", "clippy", FAKE_CARGO_FAIL="1")

        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(old.read_bytes(), b"old seal library")
        self.assertFalse(new.exists())
        self.assertEqual(unrelated.read_bytes(), b"unrelated library")


if __name__ == "__main__":
    unittest.main()
