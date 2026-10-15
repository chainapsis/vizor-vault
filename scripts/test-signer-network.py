#!/usr/bin/env python3
"""Check strict native selection from Flutter's encoded build input."""

import base64
import importlib.util
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

module_path = Path(__file__).with_name("read-signer-network.py")
spec = importlib.util.spec_from_file_location("signer_network", module_path)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


def encoded(value: str) -> str:
    return base64.b64encode(value.encode()).decode()


class SignerNetworkTests(unittest.TestCase):
    def test_native_build_wrapper_preserves_selection_in_system_bash(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            scripts = root / "scripts"
            scripts.mkdir()
            for name in ("build-mobile-native.sh", "read-signer-network.py"):
                shutil.copyfile(module_path.with_name(name), scripts / name)
            tools = root / "bin"
            tools.mkdir()
            linker = root / "ndk/toolchains/llvm/prebuilt/darwin-x86_64/bin/aarch64-linux-android30-clang"
            linker.parent.mkdir(parents=True)
            linker.write_text("#!/bin/sh\nexit 0\n")
            linker.chmod(0o755)
            (tools / "rustup").write_text("#!/bin/sh\nprintf '%s\\n' aarch64-linux-android\n")
            (tools / "cargo").write_text(
                "#!/bin/sh\nprintf '%s\\n' \"$@\" > cargo-arguments.txt\n"
                "mkdir -p target/aarch64-linux-android/release\n"
                "printf synthetic > target/aarch64-linux-android/release/libseal_mobile.so\n"
            )
            for tool in tools.iterdir():
                tool.chmod(0o755)
            for configuration, defines, expected in (
                ("Debug", "", "testnet"),
                ("Release", encoded("SEAL_SIGNER_NETWORK=mainnet"), "mainnet"),
                ("Release", "", None),
            ):
                with self.subTest(configuration=configuration, expected=expected):
                    arguments = root / "cargo-arguments.txt"
                    arguments.unlink(missing_ok=True)
                    env = dict(os.environ, PATH=str(tools) + os.pathsep + os.environ["PATH"],
                               ANDROID_NDK_HOME=str(root / "ndk"), CONFIGURATION=configuration,
                               DART_DEFINES=defines, SEAL_REQUIRE_EXPLICIT_NETWORK="false")
                    result = subprocess.run(["/bin/bash", str(scripts / "build-mobile-native.sh"), "android"],
                                            env=env, text=True, capture_output=True)
                    if expected is None:
                        self.assertNotEqual(result.returncode, 0)
                        self.assertFalse(arguments.exists())
                    else:
                        self.assertEqual(result.returncode, 0, result.stderr)
                        flags = arguments.read_text().splitlines()
                        self.assertEqual(flags[flags.index("--features") + 1], expected)
                        self.assertIn("--no-default-features", flags)

    def test_default_keeps_the_frozen_testnet_lane(self):
        self.assertEqual(module.signer_network(""), "testnet")
        self.assertEqual(module.signer_network(encoded("OTHER_INPUT=value")), "testnet")

    def test_one_explicit_input_selects_the_same_native_network(self):
        for network in ("mainnet", "testnet"):
            defines = ",".join((encoded("OTHER_INPUT=value"), encoded(f"SEAL_SIGNER_NETWORK={network}")))
            self.assertEqual(module.signer_network(defines), network)

    def test_release_requires_explicit_selection(self):
        for defines in ("", encoded("OTHER_INPUT=value")):
            with self.assertRaises(ValueError):
                module.signer_network(defines, require_explicit=True)
        self.assertEqual(module.signer_network(encoded("SEAL_SIGNER_NETWORK=mainnet"), require_explicit=True), "mainnet")

    def test_unknown_or_duplicate_network_is_rejected(self):
        for value in ("", "main", "Mainnet", "regtest", "mainnet\n"):
            with self.assertRaises(ValueError):
                module.signer_network(encoded(f"SEAL_SIGNER_NETWORK={value}"))
        for second in ("mainnet", "testnet"):
            with self.assertRaises(ValueError):
                module.signer_network(
                    encoded("SEAL_SIGNER_NETWORK=mainnet") + "," + encoded(f"SEAL_SIGNER_NETWORK={second}")
                )

    def test_malformed_and_unbounded_flags_never_select_a_network(self):
        for value in ("?", "a", encoded("SEAL_SIGNER_NETWORK"), "x" * (16 * 1024 + 1), ",".join([encoded("A=B")] * 65)):
            with self.assertRaises(ValueError):
                module.signer_network(value)


if __name__ == "__main__":
    unittest.main()
