#!/usr/bin/env python3
"""Exercise real Cargo flag selection and native compiler path remapping."""

import base64
import json
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
FLAGS = runpy.run_path(str(ROOT / "scripts/native-build-rustc.py"))["remap_flags"]
HOST = subprocess.check_output(["rustc", "-vV"], cwd=ROOT, text=True).split("host: ", 1)[1].splitlines()[0]


class NativeCompilerTests(unittest.TestCase):
    def test_maps_both_lexical_and_resolved_cargo_home(self):
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            real = base / "real cache"
            real.mkdir()
            alias = base / "cache alias"
            alias.symlink_to(real, target_is_directory=True)
            flags = FLAGS(ROOT, {"CARGO_HOME": str(alias)})
            self.assertIn(str(alias) + "=/cargo", flags)
            self.assertIn(str(real.resolve()) + "=/cargo", flags)

    @staticmethod
    def sanitized_cargo_env(base_env, wrapper, cache, supplied=None):
        env = dict(base_env)
        # Keep final and intermediate artifacts inside this disposable fixture.
        for key in list(env):
            if key in {"RUSTFLAGS", "CARGO_ENCODED_RUSTFLAGS", "RUSTC_WRAPPER", "RUSTC_WORKSPACE_WRAPPER",
                       "CARGO_BUILD_RUSTFLAGS", "CARGO_BUILD_RUSTC_WRAPPER", "VAULT_NATIVE_INHERITED_RUSTC_WRAPPER",
                       "CARGO_TARGET_DIR", "CARGO_BUILD_TARGET_DIR", "CARGO_BUILD_BUILD_DIR"} or (
                key.startswith("CARGO_TARGET_") and key.endswith("_RUSTFLAGS")
            ):
                env.pop(key)
        env.update(CARGO_HOME=str(cache), CARGO_NET_OFFLINE="true", RUSTC_WRAPPER=str(wrapper))
        env.update(supplied or {})
        return env

    def cargo_case(self, config="", supplied=None, denied=False, nested_cache=False):
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            project = base / "source with spaces"
            scripts = project / "scripts"
            scripts.mkdir(parents=True)
            wrapper = scripts / "native-build-rustc.py"
            shutil.copy2(ROOT / "scripts/native-build-rustc.py", wrapper)
            wrapper.chmod(0o755)
            (project / "Cargo.toml").write_text('[package]\nname="flag-test"\nversion="0.1.0"\nedition="2021"\n')
            (project / "build.rs").write_text(
                'fn main() { if std::env::var_os("CARGO_CFG_GETRANDOM_BACKEND").is_some() '
                '{ panic!("configured backend reached build guard"); } }\n')
            source = project / "src"
            source.mkdir()
            (source / "main.rs").write_text(
                '#[cfg(not(kept_config))] compile_error!("caller cfg lost");\n'
                'fn main() { println!("{}", file!()); }\n')
            cargo_dir = project / ".cargo"
            cargo_dir.mkdir()
            (cargo_dir / "config.toml").write_text(config)
            cache = (project if nested_cache else base) / "cargo home"
            cache.mkdir()
            env = self.sanitized_cargo_env(os.environ, wrapper, cache, supplied)
            result = subprocess.run(["cargo", "build", "--offline", "--target", HOST], cwd=project,
                                    env=env, capture_output=True, text=True)
            if denied:
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("configured backend reached build guard", result.stderr)
            else:
                self.assertEqual(result.returncode, 0, result.stderr)
                executable = project / "target" / HOST / "debug/flag-test"
                value = subprocess.check_output([str(executable)], text=True).strip()
                self.assertIn(value, ["src/main.rs", "/vizor-offline/source/src/main.rs"])

    def test_real_cargo_preserves_build_config_flags(self):
        self.cargo_case('[build]\nrustflags=["--cfg", "kept_config"]\n')

    def test_cargo_fixture_ignores_inherited_output_directories(self):
        variables = ("CARGO_TARGET_DIR", "CARGO_BUILD_TARGET_DIR", "CARGO_BUILD_BUILD_DIR")
        for selected in [(key,) for key in variables] + [variables]:
            with self.subTest(variables=selected):
                inherited = {key: f"/outer/{key}" for key in selected}
                cleaned = self.sanitized_cargo_env({**os.environ, **inherited}, Path("/wrapper"), Path("/cache"))
                for key in selected:
                    self.assertNotIn(key, cleaned)
        with tempfile.TemporaryDirectory() as directory:
            outputs = {}
            for key in variables:
                output = Path(directory) / key
                output.mkdir(parents=True)
                (output / "keep.txt").write_text("outer build output must stay untouched")
                outputs[key] = str(output)
            with patch.dict(os.environ, outputs):
                self.cargo_case('[build]\nrustflags=["--cfg", "kept_config"]\n')
                for key, output in outputs.items():
                    self.assertEqual(os.environ[key], output)
                    self.assertEqual(sorted(path.name for path in Path(output).iterdir()), ["keep.txt"])
                    self.assertEqual((Path(output) / "keep.txt").read_text(),
                                     "outer build output must stay untouched")

    def test_real_cargo_preserves_target_config_flags(self):
        self.cargo_case('[target.' + HOST + ']\nrustflags=["--cfg", "kept_config"]\n')

    def test_real_cargo_preserves_cfg_target_flags(self):
        self.cargo_case('[target.\'cfg(unix)\']\nrustflags=["--cfg", "kept_config"]\n')

    def test_real_cargo_preserves_build_environment_flags(self):
        self.cargo_case(supplied={"CARGO_BUILD_RUSTFLAGS": "--cfg kept_config"})

    def test_real_cargo_preserves_target_environment_flags(self):
        self.cargo_case(supplied={"CARGO_TARGET_" + HOST.upper().replace("-", "_") + "_RUSTFLAGS": "--cfg kept_config"})

    def test_real_cargo_preserves_plain_flag_precedence(self):
        self.cargo_case('[build]\nrustflags=["--cfg", "discarded_config"]\n', {"RUSTFLAGS": "--cfg kept_config"})

    def test_real_cargo_preserves_encoded_flag_precedence(self):
        self.cargo_case(supplied={"RUSTFLAGS": "--cfg discarded_config",
                                  "CARGO_ENCODED_RUSTFLAGS": "--cfg\x1fkept_config"})

    def test_configured_backend_still_reaches_the_build_guard(self):
        self.cargo_case('[target.' + HOST + ']\nrustflags=["--cfg", \'getrandom_backend="custom"\']\n', denied=True)

    def test_real_rustc_uses_the_more_specific_root_and_preserves_cfg(self):
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "source with spaces"
            source.mkdir()
            cache = source / "cargo home"
            cache.mkdir()
            program = cache / "example.rs"
            program.write_text('#[cfg(not(kept_config))] compile_error!("caller cfg lost");\n'
                               'fn main() { println!("{}", file!()); }\n')
            executable = source / "example"
            subprocess.run(["rustc", "--cfg", "kept_config", *FLAGS(source, {"CARGO_HOME": str(cache)}),
                            str(program), "-o", str(executable)], cwd=ROOT, check=True, capture_output=True, text=True)
            self.assertEqual(subprocess.check_output([str(executable)], text=True).strip(), "/cargo/example.rs")

    def test_inherited_wrapper_receives_original_args_and_added_maps(self):
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            inherited = base / "existing wrapper"
            inherited.write_text('#!/usr/bin/env python3\nimport json,os,sys\n'
                                 'open(os.environ["CAPTURE"],"w").write(json.dumps([sys.argv[1:],'
                                 '{k:v for k,v in os.environ.items() if k.startswith("SCCACHE_BASEDIRS")}]))\n')
            inherited.chmod(0o755)
            capture = base / "args.json"
            env = dict(os.environ, VAULT_NATIVE_INHERITED_RUSTC_WRAPPER=str(inherited), CAPTURE=str(capture),
                       SCCACHE_BASEDIRS="/another/checkout", SCCACHE_BASEDIRS_VERBATIM_ENV_DEPS="")
            original = ["workspace wrapper", "rustc", "--cfg", 'getrandom_backend="custom"', "some file.rs"]
            subprocess.run([str(ROOT / "scripts/native-build-rustc.py"), *original], env=env, check=True)
            actual, cache = json.loads(capture.read_text())
            self.assertEqual(actual[:len(original)], original)
            self.assertIn(str(ROOT) + "=/vizor-offline/source", actual)
            self.assertEqual(cache, {"SCCACHE_BASEDIRS": str(ROOT),
                                     "SCCACHE_BASEDIRS_VERBATIM_ENV_DEPS": "CARGO_MANIFEST_DIR,CARGO_MANIFEST_PATH"})

    def test_android_and_ios_build_wrappers_leave_cargo_flags_untouched(self):
        for lane in ["android", "ios"]:
            with self.subTest(lane=lane), tempfile.TemporaryDirectory() as directory:
                base = Path(directory)
                project = base / "source with spaces"
                scripts = project / "scripts"
                scripts.mkdir(parents=True)
                for name in ("build-mobile-native.sh", "native-build-rustc.py", "read-fixture-network.py"):
                    shutil.copy2(ROOT / "scripts" / name, scripts / name)
                tool_dir = base / "tools"
                tool_dir.mkdir()
                rustup = tool_dir / "rustup"
                rustup.write_text('#!/bin/sh\nprintf "%s\\n" aarch64-linux-android aarch64-apple-ios\n')
                rustup.chmod(0o755)
                cargo = tool_dir / "cargo"
                cargo.write_text('#!/usr/bin/env python3\nimport json,os,sys\n'
                                 'open(os.environ["CAPTURE"],"w").write(json.dumps({"args":sys.argv[1:],'
                                 '"env":{k:v for k,v in os.environ.items() if k in '
                                 '["RUSTFLAGS","CARGO_ENCODED_RUSTFLAGS","CARGO_BUILD_RUSTFLAGS",'
                                 '"RUSTC_WRAPPER","VAULT_NATIVE_INHERITED_RUSTC_WRAPPER"]}}))\n')
                cargo.chmod(0o755)
                ndk = base / "ndk/toolchains/llvm/prebuilt/darwin-x86_64/bin"
                ndk.mkdir(parents=True)
                clang = ndk / "aarch64-linux-android30-clang"
                clang.touch()
                clang.chmod(0o755)
                capture = base / "flags.json"
                supplied = {"RUSTFLAGS": "--cfg plain", "CARGO_ENCODED_RUSTFLAGS": "--cfg\x1fencoded",
                            "CARGO_BUILD_RUSTFLAGS": "--cfg configured"}
                env = dict(os.environ, **supplied)
                env.update(PATH=str(tool_dir) + os.pathsep + env["PATH"], CAPTURE=str(capture),
                           RUSTC_WRAPPER="/caller/wrapper", ANDROID_NDK_HOME=str(base / "ndk"),
                           CONFIGURATION="Release", PLATFORM_NAME="iphoneos",
                           VAULT_E2E_FIXTURE_NETWORK="mainnet")
                subprocess.run(["bash", str(scripts / "build-mobile-native.sh"), lane, "clippy"],
                               cwd=project, env=env, check=True, capture_output=True, text=True)
                actual = json.loads(capture.read_text())
                for key, value in supplied.items():
                    self.assertEqual(actual["env"][key], value)
                self.assertEqual(actual["env"]["VAULT_NATIVE_INHERITED_RUSTC_WRAPPER"], "/caller/wrapper")
                self.assertEqual(actual["env"]["RUSTC_WRAPPER"], str(scripts / "native-build-rustc.py"))
                self.assertIn("--release", actual["args"])
                self.assertNotIn("--features", actual["args"])

                home = base / "cargo home"
                home.mkdir()
                (home / "config.toml").write_text('[build]\nrustc-wrapper = "/tools/sccache"\n')
                env.update(CARGO_HOME=str(home), CARGO_TARGET_DIR=str(base / "external target"))
                env.pop("RUSTC_WRAPPER")
                env.pop("CARGO_BUILD_RUSTC_WRAPPER", None)
                for supplied_wrapper, expected in [({}, "/tools/sccache"),
                                                    ({"CARGO_BUILD_RUSTC_WRAPPER": "/override"}, "/override"),
                                                    ({"RUSTC_WRAPPER": ""}, "")]:
                    subprocess.run(["bash", str(scripts / "build-mobile-native.sh"), lane, "clippy"],
                                   cwd=project, env={**env, **supplied_wrapper}, check=True)
                    actual = json.loads(capture.read_text())
                    self.assertEqual(actual["env"]["VAULT_NATIVE_INHERITED_RUSTC_WRAPPER"], expected)
                    self.assertIn(env["CARGO_TARGET_DIR"], actual["args"])


if __name__ == "__main__":
    unittest.main()
