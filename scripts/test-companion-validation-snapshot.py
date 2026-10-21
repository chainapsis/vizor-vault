#!/usr/bin/env python3
"""Source tamper and dependency-boundary checks using temporary repositories."""

import copy
import json
import os
from pathlib import Path
import runpy
import tempfile
import unittest


API = runpy.run_path(str(Path(__file__).with_name("verify-companion-validation-snapshot.py")))
GIT = API["GIT"]
ERROR = API["SnapshotError"]


class SnapshotTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.poc = self.root / "poc"
        self.poc.mkdir()
        GIT(["init", "-q"], cwd=self.poc)
        GIT(["config", "user.name", "Snapshot test"], cwd=self.poc)
        GIT(["config", "user.email", "snapshot@example.invalid"], cwd=self.poc)
        fields = API["PACKAGE_FIELDS"]
        root_manifest = "[workspace.package]\n" + "".join(
            f"{key} = {str(value).lower() if isinstance(value, bool) else json.dumps(value)}\n"
            for key, value in fields.items()
        )
        (self.poc / "Cargo.toml").write_text(root_manifest)
        for name in ["seal-core", "seal-protocol"]:
            crate = self.poc / "crates" / name
            (crate / "src").mkdir(parents=True)
            (crate / "Cargo.toml").write_text(
                f'[package]\nname = "{name}"\n' + "".join(f"{key}.workspace = true\n" for key in fields)
            )
            (crate / "src/lib.rs").write_text("pub fn canonical_boundary() {}\n")
        fixture = self.poc / "fixtures/ordinary-send/signer-view.pczt"
        fixture.parent.mkdir(parents=True)
        fixture.write_bytes(b"public synthetic bytes\x00\xff")
        batch_fixture = self.poc / "fixtures/independent-batch/request.cbor"
        batch_fixture.parent.mkdir(parents=True)
        batch_fixture.write_bytes(b"public batch bytes\x00\xff")
        multiple_fixture = self.poc / "fixtures/multiple-recipient/signer-view.pczt"
        multiple_fixture.parent.mkdir(parents=True)
        multiple_fixture.write_bytes(b"public multiple-recipient bytes\x00\xff")
        GIT(["add", "."], cwd=self.poc)
        GIT(["commit", "-qm", "test: create synthetic snapshot source"], cwd=self.poc)
        self.revision = GIT(["rev-parse", "HEAD"], cwd=self.poc).stdout.strip()
        self.companion = self.root / "companion"
        self.snapshot = self.companion / "rust/vendor/seal"
        self.provenance, expected = API["expected_snapshot"](self.poc, self.revision)
        for name, data in expected.items():
            path = self.snapshot / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
        (self.companion / "rust/Cargo.toml").write_text(
            '[workspace]\nresolver = "2"\n\n[package]\nname = "rust_lib_zcash_wallet"\n'
        )
        GIT(["init", "-q"], cwd=self.companion)
        (self.companion / "rust/Cargo.lock").write_text(
            'version = 4\n\n[[package]]\nname = "zakura-pczt"\n'
            + f'version = "{API["PCZT_VERSION"]}"\nsource = "{API["PCZT_SOURCE"]}"\n'
            + f'checksum = "{API["PCZT_CHECKSUM"]}"\n'
        )

    def verify(self):
        return API["verify_sources"](self.poc, self.companion, self.revision)

    def graph(self):
        packages = [{"name": "rust_lib_zcash_wallet", "version": "0.1.0", "id": "root", "features": {},
                     "manifest_path": str(self.companion / "rust/Cargo.toml"), "dependencies": []}]
        nodes = [{"id": "root", "features": [], "deps": []}]
        for name in ["seal-core", "seal-protocol"]:
            packages.append({"name": name, "id": name, "version": "0.1.0", "manifest_path": str(
                self.snapshot / "crates" / name / "Cargo.toml"
            )})
            nodes.append({"id": name, "features": [], "deps": []})
            nodes[0]["deps"].append({"pkg": name, "dep_kinds": [{"kind": None, "target": None}]})
            packages[0]["dependencies"].append({
                "name": name, "kind": None, "target": None, "rename": None, "optional": False,
                "source": None, "uses_default_features": False, "features": [],
                "path": str(self.snapshot / "crates" / name),
            })
        packages.append({"name": "zakura-pczt", "id": "pczt", "version": API["PCZT_VERSION"],
                         "source": API["PCZT_SOURCE"]})
        nodes.append({"id": "pczt", "features": ["signer", "prover"], "deps": []})
        for package in packages[:3]:
            package["targets"] = [{"kind": ["lib"], "crate_types": ["lib"],
                "name": package["name"].replace("-", "_"),
                "src_path": str(Path(package["manifest_path"]).parent / "src/lib.rs"),
                "edition": "2024", "doc": True, "doctest": True, "test": True}]
        return {"packages": packages, "resolve": {"root": "root", "nodes": nodes},
                "workspace_root": str(self.companion / "rust"),
                "workspace_members": ["root", "seal-core", "seal-protocol"], "workspace_default_members": ["root"]}

    def context(self, metadata, compiled=None):
        """Explicit synthetic Cargo output; never executes Cargo or a compiler."""
        stage = Path(tempfile.mkdtemp(dir=self.root))
        products = stage / "synthetic-products"
        products.mkdir()
        tools = {}
        for name in ("cargo", "rustc"):
            file = stage / name
            file.write_bytes(b"synthetic tool, not executable")
            tools[name] = {"path": str(file.resolve()), "sha256": API["sha256"](file.read_bytes()),
                "version": name + " 1.97.1 (synthetic)" + ("\nhost: synthetic-host" if name == "rustc" else "")}
        compiled = compiled or {"root": [], "seal-core": [], "seal-protocol": []}
        tree = []
        messages = []
        for package in metadata["packages"][:3]:
            feature = compiled.get(package["id"], [])
            tree.append(API["tree_package_label"](package) + " features=[" + ",".join(feature) + "]")
            file = products / (package["name"] + ".rmeta")
            file.write_bytes(b"synthetic compiled artifact")
            messages.append({"reason": "compiler-artifact", "package_id": package["id"],
                "manifest_path": package["manifest_path"], "target": package["targets"][0],
                "profile": {"test": False}, "features": feature, "filenames": [str(file)], "fresh": True})
        messages.append({"reason": "build-finished", "success": True})
        payloads = {"metadata": json.dumps(metadata), "tree": "\n".join(tree) + "\n",
                    "compiler": "\n".join(json.dumps(message) for message in messages) + "\n"}
        checks = {}
        for name, command in API["production_commands"]().items():
            file = stage / (name + ".log")
            file.write_text(payloads[name])
            stderr = stage / (name + ".stderr.log")
            stderr.write_text("")
            checks[name] = {"arguments": command, "source": str(self.companion), "target": str(products),
                "exit_code": 0, "executable": tools["cargo"]["path"], "executable_sha256": tools["cargo"]["sha256"],
                "log": str(file), "log_sha256": API["sha256"](file.read_bytes()),
                "stderr_log": str(stderr), "stderr_sha256": API["sha256"](b"")}
        inputs = API["production_inputs"](self.companion)
        outputs = stage / "outputs"
        outputs.mkdir()
        snapshots = API["compiler_outputs"](metadata, messages, products, outputs)
        context = {"schema": "vizor.production-validation-context.v1", "status": "complete", "cwd": str(self.companion),
            "target": {"kind": "host", "directory": str(products)},
            "toolchain": {"toolchain": "1.97.1", "cargo_home": str(stage / "cargo-home"), "cargo_configuration": "none", "tools": tools},
            "environment": {"RUSTUP_TOOLCHAIN": "1.97.1", "CARGO_NET_OFFLINE": "true",
                            "CARGO_BUILD_JOBS": "2", "CARGO_TARGET_DIR": str(products), "RUSTC": tools["rustc"]["path"]},
            "before": inputs, "after": inputs, "checks": checks,
            "artifact_files": {name: record["sha256"] for name, record in snapshots.items()},
            "artifact_snapshots": snapshots}
        path = stage / "context.json"
        path.write_text(json.dumps(context))
        (stage / "report.json").write_text(json.dumps(context))
        return path

    def check_graph(self, metadata, compiled=None):
        API["verify_graph_structure"](metadata, self.companion)
        return API["verify_graph"](metadata, self.companion, self.context(metadata, compiled))

    def dev_graph(self):
        metadata = self.graph()
        dev = copy.deepcopy(metadata["packages"][0]["dependencies"][0])
        dev.update(kind="dev", features=["native-vault"])
        metadata["packages"][0]["dependencies"].append(dev)
        metadata["resolve"]["nodes"][0]["deps"][0]["dep_kinds"].append({"kind": "dev", "target": None})
        metadata["resolve"]["nodes"][1]["features"] = ["native-vault"]
        return metadata

    def test_merged_test_features_require_clean_actual_production_evidence(self):
        metadata = self.dev_graph()
        result = self.check_graph(metadata)
        self.assertEqual(result["metadata_validation_features"]["seal-core"], ["native-vault"])
        self.assertEqual(result["validation_features"]["seal-core"], [])
        self.assertEqual(metadata["resolve"]["nodes"][1]["features"], ["native-vault"])
        with self.assertRaises(ERROR):
            self.check_graph(metadata, {"root": [], "seal-core": ["native-vault"], "seal-protocol": []})

    def test_dev_declaration_cannot_disguise_production_build_conditional_or_foreign_edges(self):
        original = self.dev_graph()
        variants = []
        for field, value in [("path", "/elsewhere"), ("source", "registry+elsewhere"),
                             ("target", "cfg(unix)"), ("kind", "build"),
                             ("features", ["test-authorization"]), ("uses_default_features", True),
                             ("optional", True), ("rename", "other")]:
            metadata = copy.deepcopy(original)
            metadata["packages"][0]["dependencies"][-1][field] = value
            variants.append(metadata)
        for index in (0, 2):
            metadata = copy.deepcopy(original)
            metadata["packages"][0]["dependencies"].append(copy.deepcopy(metadata["packages"][0]["dependencies"][index]))
            variants.append(metadata)
        for kinds in ([{"kind": None, "target": None}] * 2,
                      [{"kind": None, "target": None}, {"kind": "dev", "target": "cfg(unix)"}]):
            metadata = copy.deepcopy(original)
            metadata["resolve"]["nodes"][0]["deps"][0]["dep_kinds"] = kinds
            variants.append(metadata)
        for index, metadata in enumerate(variants):
            with self.subTest(index=index), self.assertRaises(ERROR):
                self.check_graph(metadata)

    def mutate_context(self, path, mutate):
        context = json.loads(path.read_text())
        mutate(context)
        path.write_text(json.dumps(context))
        (path.parent / "report.json").write_text(json.dumps(context))

    def mutate_output(self, path, name, mutate):
        def change(context):
            record = context["checks"][name]
            output = Path(record["log"])
            output.write_text(mutate(output.read_text()))
            record["log_sha256"] = API["sha256"](output.read_bytes())
        self.mutate_context(path, change)

    def test_missing_stale_wrong_root_failed_command_or_changed_raw_output_is_rejected(self):
        metadata = self.dev_graph()
        with self.assertRaises(ERROR):
            API["verify_graph"](metadata, self.companion, self.root / "missing-context.json")
        changes = [lambda c: c.update(cwd="/another-checkout"),
                   lambda c: c.update(before={"stale": True}, after={"stale": True}),
                   lambda c: c.update(after={"changed": True}),
                   lambda c: c["checks"]["compiler"].update(exit_code=101),
                   lambda c: c["checks"]["compiler"].update(arguments=["cargo", "test", "--lib"]),
                   lambda c: c["checks"]["compiler"].update(source="/another-checkout"),
                   lambda c: c["checks"]["compiler"].update(log_sha256="0" * 64),
                   lambda c: c["target"].update(kind="unbound-target"),
                   lambda c: c.update(status="failed"),
                   lambda c: c["environment"].pop("RUSTC"),
                   lambda c: c["environment"].update(RUSTC="/different/compiler"),
                   lambda c: c["environment"].update(RUSTFLAGS="--cfg injected"),
                   lambda c: c["environment"].update(RUSTC_WRAPPER="/wrapper"),
                   lambda c: c["environment"].update(CARGO_PROFILE_DEV_DEBUG="0"),
                   lambda c: c["environment"].update(CARGO_TARGET_SYNTHETIC_HOST_LINKER="/linker"),
                   lambda c: c["environment"].update(CARGO_BUILD_TARGET="foreign"),
                   lambda c: c["toolchain"].update(toolchain="1.95.0")]
        for index, mutate in enumerate(changes):
            path = self.context(metadata)
            self.mutate_context(path, mutate)
            with self.subTest(index=index), self.assertRaises(ERROR):
                API["verify_graph"](metadata, self.companion, path)
        path = self.context(metadata)
        source = self.snapshot / "crates/seal-core/src/new-untracked.rs"
        source.write_text("// synthetic changed source\n")
        with self.assertRaises(ERROR):
            API["verify_graph"](metadata, self.companion, path)

    def test_compiler_requires_exact_root_sdk_non_test_libraries_and_success(self):
        metadata = self.dev_graph()
        def altered(raw, change):
            messages = [json.loads(line) for line in raw.splitlines()]
            change(messages)
            return "\n".join(json.dumps(message) for message in messages) + "\n"
        changes = [lambda m: m[1].update(package_id="another-sdk"),
                   lambda m: m[1]["profile"].update(test=True),
                   lambda m: m[0].update(manifest_path="/wrong/Cargo.toml"),
                   lambda m: m[1]["target"].update(src_path="/wrong/lib.rs"),
                   lambda m: m[1]["target"].update(kind=["test"]),
                   lambda m: m[-1].update(success=False),
                   lambda m: m.pop(2), lambda m: m.insert(1, copy.deepcopy(m[1])),
                   lambda m: m.insert(0, {"reason": "compiler-message", "message": {"level": "error"}})]
        for index, mutate in enumerate(changes):
            path = self.context(metadata)
            self.mutate_output(path, "compiler", lambda raw: altered(raw, mutate))
            with self.subTest(index=index), self.assertRaises(ERROR):
                API["verify_graph"](metadata, self.companion, path)
        for text in ("not JSON\n", '{"reason":"build-finished","success":true}\n'):
            path = self.context(metadata)
            self.mutate_output(path, "compiler", lambda raw: text)
            with self.assertRaises(ERROR):
                API["verify_graph"](metadata, self.companion, path)

    def test_tree_and_compiler_must_agree_without_rewriting_raw_metadata(self):
        metadata = self.dev_graph()
        for name, change in [
            ("tree", lambda raw: raw.replace("seal-core v0.1.0", "foreign-core v0.1.0")),
            ("tree", lambda raw: raw.replace("features=[]", "features=[native-vault]", 1)),
            ("metadata", lambda raw: raw.replace('"native-vault"', '"test-authorization"')),
        ]:
            path = self.context(metadata)
            self.mutate_output(path, name, change)
            with self.subTest(name=name), self.assertRaises(ERROR):
                API["verify_graph"](metadata, self.companion, path)
        path = self.context(metadata)
        context = json.loads(path.read_text())
        Path(next(iter(context["artifact_snapshots"].values()))["snapshot"]).write_bytes(b"changed captured artifact")
        with self.assertRaises(ERROR):
            API["verify_graph"](metadata, self.companion, path)

    def test_transitive_resolver_contexts_stay_distinct_without_weakening_sdk_agreement(self):
        metadata = self.dev_graph()
        dependency = {"id": "host-dependency", "name": "synthetic-transitive", "version": "0.1.0", "source": "registry+synthetic"}
        metadata["packages"].append(dependency)
        metadata["resolve"]["nodes"].append({"id": dependency["id"], "features": ["host", "target"], "deps": []})
        metadata["resolve"]["nodes"][0]["deps"].append({"pkg": dependency["id"], "dep_kinds": [{"kind": "build", "target": None}]})
        path = self.context(metadata)
        label = API["tree_package_label"](dependency)
        self.mutate_output(path, "tree", lambda raw: raw + label + " features=[host]\n" + label + " features=[target]\n")
        self.assertEqual(API["verify_graph"](metadata, self.companion, path)["validation_features"]["seal-core"], [])
        sdk = API["tree_package_label"](metadata["packages"][1])
        self.mutate_output(path, "tree", lambda raw: raw + sdk + " features=[native-vault]\n")
        with self.assertRaisesRegex(ERROR, "Compiler features contradict"):
            API["verify_graph"](metadata, self.companion, path)

    def test_cargo_output_hardlinks_are_preserved_but_evidence_links_are_rejected(self):
        metadata = self.dev_graph()
        path = self.context(metadata)
        context = json.loads(path.read_text())
        product = Path(next(iter(context["artifact_files"])))
        os.link(product, product.with_suffix(".hardlink"))
        self.assertEqual(API["verify_graph"](metadata, self.companion, path)["validation_features"]["seal-core"], [])
        saved = Path(context["artifact_snapshots"][str(product)]["snapshot"])
        original = saved.read_bytes()
        product.write_bytes(b"later target reuse")
        self.assertEqual(saved.read_bytes(), original)
        API["verify_graph"](metadata, self.companion, path)
        product.unlink()
        API["verify_graph"](metadata, self.companion, path)
        for select in (lambda c: path, lambda c: Path(c["checks"]["metadata"]["log"]),
                       lambda c: Path(next(iter(c["artifact_snapshots"].values()))["snapshot"]),
                       lambda c: self.companion / "rust/Cargo.lock"):
            path = self.context(metadata)
            context = json.loads(path.read_text())
            linked = select(context)
            link = linked.with_name(linked.name + ".other-link")
            os.link(linked, link)
            with self.subTest(file=linked), self.assertRaises(ERROR):
                API["verify_graph"](metadata, self.companion, path)
            link.unlink()

    def test_unpublished_pending_or_failed_context_is_not_success_evidence(self):
        metadata = self.dev_graph()
        for mode in ("pending", "report-missing", "report-different", "failed"):
            path = self.context(metadata)
            if mode == "pending":
                pending = path.with_name("context.pending.json")
                path.rename(pending)
                path = pending
            elif mode == "report-missing":
                (path.parent / "report.json").unlink()
            elif mode == "report-different":
                (path.parent / "report.json").write_text('{"status":"collecting"}')
            else:
                (path.parent / "failure.json").write_text('{"status":"failed"}')
            with self.subTest(mode=mode), self.assertRaises(ERROR):
                API["verify_graph"](metadata, self.companion, path)

    def test_output_symlinks_escape_and_duplicate_json_fields_are_rejected(self):
        metadata = self.dev_graph()
        for mode in ("symlink", "outside", "traversal"):
            path = self.context(metadata)
            context = json.loads(path.read_text())
            messages = API["compiler_messages"](Path(context["checks"]["compiler"]["log"]))
            product = Path(messages[0]["filenames"][0])
            if mode == "symlink":
                saved = product.with_suffix(".saved")
                product.rename(saved)
                product.symlink_to(saved)
            else:
                outside = path.parent / "outside.rmeta"
                outside.write_bytes(b"not a target output")
                messages[0]["filenames"] = [str(outside) if mode == "outside" else str(product.parent / ".." / outside.name)]
            with self.subTest(mode=mode), self.assertRaises((ERROR, API["SOURCE"]["SourceError"])):
                API["compiler_output_files"](metadata, messages, Path(context["target"]["directory"]))
        path = self.context(metadata)
        path.write_text(path.read_text().replace('"status": "complete"', '"status":"failed","status":"complete"'))
        with self.assertRaises(ERROR):
            API["verify_graph"](metadata, self.companion, path)

    def test_exact_source_and_standalone_manifest_pass(self):
        result = self.verify()
        self.assertEqual(result["file_count"], 7)
        self.assertEqual(self.provenance["schema"], "vizor.offline-validation-snapshot.v2")
        self.assertEqual(
            {
                "fixtures/ordinary-send/signer-view.pczt",
                "fixtures/independent-batch/request.cbor",
                "fixtures/multiple-recipient/signer-view.pczt",
            },
            {name for name in result["source_files"] if name.startswith("fixtures/")},
        )
        manifest = (self.snapshot / "crates/seal-core/Cargo.toml").read_text()
        self.assertIn('rust-version = "1.97"', manifest)
        self.assertNotIn(".workspace", manifest)
        self.assertEqual(self.check_graph(self.graph())["validation_features"],
                         {"seal-core": [], "seal-protocol": []})

    def test_later_worktree_edits_cannot_change_pinned_source(self):
        (self.poc / "crates/seal-core/src/lib.rs").write_text("uncommitted later edit\n")
        self.verify()

    def test_each_required_public_fixture_family_must_exist_in_the_revision(self):
        fixture = self.poc / "fixtures/independent-batch/request.cbor"
        fixture.unlink()
        GIT(["add", "."], cwd=self.poc)
        GIT(["commit", "-qm", "test: remove required fixture family"], cwd=self.poc)
        revision = GIT(["rev-parse", "HEAD"], cwd=self.poc).stdout.strip()
        with self.assertRaises(ERROR):
            API["expected_snapshot"](self.poc, revision)

    def test_shared_spend_source_requires_its_producer_fixture_family(self):
        (self.poc / "crates/seal-core/src/spend_v2.rs").write_text("// synthetic module\n")
        GIT(["add", "."], cwd=self.poc)
        GIT(["commit", "-qm", "test: add shared spend source without vectors"], cwd=self.poc)
        revision = GIT(["rev-parse", "HEAD"], cwd=self.poc).stdout.strip()
        with self.assertRaises(ERROR):
            API["expected_snapshot"](self.poc, revision)

    def test_shared_spend_producer_vectors_are_pinned_and_tamper_checked(self):
        (self.poc / "crates/seal-core/src/spend_v2.rs").write_text("// synthetic module\n")
        name = "fixtures/producer-contract/max-no-change/signer-view.pczt"
        fixture = self.poc / name
        fixture.parent.mkdir(parents=True)
        fixture.write_bytes(b"public producer bytes\x00\xff")
        GIT(["add", "."], cwd=self.poc)
        GIT(["commit", "-qm", "test: pin shared spend producer vectors"], cwd=self.poc)
        self.revision = GIT(["rev-parse", "HEAD"], cwd=self.poc).stdout.strip()
        _, expected = API["expected_snapshot"](self.poc, self.revision)
        for path, data in expected.items():
            output = self.snapshot / path
            output.parent.mkdir(parents=True, exist_ok=True)
            output.write_bytes(data)
        self.assertEqual(expected[name], fixture.read_bytes())
        self.verify()
        (self.snapshot / name).write_bytes(b"changed producer bytes")
        with self.assertRaises(ERROR):
            self.verify()

    def test_native_and_transparent_test_fixture_closure_is_required_and_pinned(self):
        modules = {
            "native_vault": "fixtures/native-vault/account-export.cbor",
            "dice_entropy": "fixtures/user-entropy/coldcard-vectors.json",
            "transparent_operation": "crates/seal-mobile/test-fixtures/linked-tex-native-vault/payment-signer.pczt",
        }
        for module, name in modules.items():
            (self.poc / f"crates/seal-core/src/{module}.rs").write_text("// synthetic module\n")
        GIT(["add", "."], cwd=self.poc)
        GIT(["commit", "-qm", "test: add native modules without vectors"], cwd=self.poc)
        revision = GIT(["rev-parse", "HEAD"], cwd=self.poc).stdout.strip()
        with self.assertRaises(ERROR):
            API["expected_snapshot"](self.poc, revision)
        for name in modules.values():
            path = self.poc / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b"public native test vector")
        GIT(["add", "."], cwd=self.poc)
        GIT(["commit", "-qm", "test: include native fixture closure"], cwd=self.poc)
        revision = GIT(["rev-parse", "HEAD"], cwd=self.poc).stdout.strip()
        _, expected = API["expected_snapshot"](self.poc, revision)
        for name in modules.values():
            self.assertEqual(expected[name], b"public native test vector")
        self.assertNotIn("crates/seal-mobile/Cargo.toml", expected)

    def test_modified_source_or_provenance_is_rejected(self):
        for name in [
            "crates/seal-core/src/lib.rs",
            "PROVENANCE.json",
            "fixtures/ordinary-send/signer-view.pczt",
            "fixtures/independent-batch/request.cbor",
            "fixtures/multiple-recipient/signer-view.pczt",
        ]:
            path = self.snapshot / name
            original = path.read_bytes()
            with self.subTest(name=name):
                path.write_bytes(original + b"tampered")
                with self.assertRaises(ERROR):
                    self.verify()
                path.write_bytes(original)

    def test_operation_source_requires_the_approved_schedule_capture(self):
        (self.poc / "crates/seal-core/src/operation_prototype.rs").write_text(
            'const FIXTURE_ROOT: &str = "../../fixtures/approved-schedule-producer";\n'
        )
        fixture = self.poc / "fixtures/producer-contract/graph.json"
        fixture.parent.mkdir(parents=True)
        fixture.write_bytes(b"public synthetic graph")
        GIT(["add", "."], cwd=self.poc)
        GIT(["commit", "-qm", "test: add operation source without schedule capture"], cwd=self.poc)
        revision = GIT(["rev-parse", "HEAD"], cwd=self.poc).stdout.strip()
        with self.assertRaises(ERROR):
            API["expected_snapshot"](self.poc, revision)

    def test_approved_schedule_capture_is_pinned_and_tamper_checked(self):
        (self.poc / "crates/seal-core/src/operation_prototype.rs").write_text(
            'const FIXTURE_ROOT: &str = "../../fixtures/approved-schedule-producer";\n'
        )
        graph = self.poc / "fixtures/producer-contract/graph.json"
        graph.parent.mkdir(parents=True)
        graph.write_bytes(b"public synthetic graph")
        name = "fixtures/approved-schedule-producer/fanout/nodes/000/compact.pczt"
        fixture = self.poc / name
        fixture.parent.mkdir(parents=True)
        fixture.write_bytes(b"public frozen schedule node\x00\xff")
        GIT(["add", "."], cwd=self.poc)
        GIT(["commit", "-qm", "test: pin approved schedule capture"], cwd=self.poc)
        self.revision = GIT(["rev-parse", "HEAD"], cwd=self.poc).stdout.strip()
        _, expected = API["expected_snapshot"](self.poc, self.revision)
        for path, data in expected.items():
            output = self.snapshot / path
            output.parent.mkdir(parents=True, exist_ok=True)
            output.write_bytes(data)
        self.assertEqual(expected[name], fixture.read_bytes())
        self.verify()
        (self.snapshot / name).write_bytes(b"substituted schedule node")
        with self.assertRaises(ERROR):
            self.verify()

    def test_prior_operation_projection_does_not_require_a_later_capture(self):
        (self.poc / "crates/seal-core/src/operation_prototype.rs").write_text("// graph-only projection\n")
        graph = self.poc / "fixtures/producer-contract/graph.json"
        graph.parent.mkdir(parents=True)
        graph.write_bytes(b"public synthetic graph")
        GIT(["add", "."], cwd=self.poc)
        GIT(["commit", "-qm", "test: pin graph-only operation projection"], cwd=self.poc)
        revision = GIT(["rev-parse", "HEAD"], cwd=self.poc).stdout.strip()
        _, expected = API["expected_snapshot"](self.poc, revision)
        self.assertFalse(any(name.startswith("fixtures/approved-schedule-producer/") for name in expected))

    def test_missing_and_extra_files_are_rejected(self):
        path = self.snapshot / "crates/seal-core/src/lib.rs"
        original = path.read_bytes()
        path.unlink()
        with self.assertRaises(ERROR):
            self.verify()
        path.write_bytes(original)
        (self.snapshot / "unknown.rs").write_text("extra")
        with self.assertRaises(ERROR):
            self.verify()

    def test_symlinked_input_or_parent_is_rejected(self):
        path = self.snapshot / "crates/seal-core/src/lib.rs"
        path.unlink()
        path.symlink_to(self.poc / "crates/seal-core/src/lib.rs")
        with self.assertRaises(ERROR):
            self.verify()
        path.unlink()
        path.write_text("pub fn canonical_boundary() {}\n")
        old = self.snapshot.parent / "moved-seal"
        self.snapshot.rename(old)
        self.snapshot.symlink_to(old, target_is_directory=True)
        with self.assertRaises(ERROR):
            self.verify()

    def test_special_entries_and_symlinked_companion_ancestors_are_rejected(self):
        fifo = self.snapshot / "unexpected-fifo"
        os.mkfifo(fifo)
        with self.assertRaises(ERROR):
            self.verify()
        fifo.unlink()
        alias = self.root / "companion-alias"
        alias.symlink_to(self.companion, target_is_directory=True)
        with self.assertRaises(ERROR):
            API["verify_sources"](self.poc, alias, self.revision)
        parent_alias = self.root / "parent-alias"
        parent_alias.symlink_to(self.root, target_is_directory=True)
        with self.assertRaises(ERROR):
            API["verify_sources"](self.poc, parent_alias / "companion", self.revision)

    def test_privileged_features_or_nonproduction_dependency_are_rejected(self):
        for feature in ["native-vault", "test-authorization", "unknown-feature"]:
            metadata = self.graph()
            metadata["resolve"]["nodes"][1]["features"] = [feature]
            with self.subTest(feature=feature), self.assertRaises(ERROR):
                self.check_graph(metadata)
        metadata = self.graph()
        metadata["resolve"]["nodes"][0]["deps"][0]["dep_kinds"] = [{"kind": "dev", "target": None}]
        with self.assertRaises(ERROR):
            self.check_graph(metadata)

    def test_target_conditional_and_privileged_dependency_declarations_are_rejected(self):
        metadata = self.graph()
        metadata["resolve"]["nodes"][0]["deps"][0]["dep_kinds"][0]["target"] = "cfg(target_os = \"ios\")"
        with self.assertRaises(ERROR):
            self.check_graph(metadata)
        for field, value in [("kind", "dev"), ("target", "cfg(unix)"), ("uses_default_features", True),
                             ("features", ["native-vault"]), ("optional", True), ("path", "/elsewhere")]:
            metadata = self.graph()
            metadata["packages"][0]["dependencies"][0][field] = value
            with self.subTest(field=field), self.assertRaises(ERROR):
                self.check_graph(metadata)
        for alias, feature in [("seal-core", "native-vault"), ("seal-core?", "test-authorization"),
                               ("validation", "native-vault")]:
            metadata = self.graph()
            if alias == "validation":
                metadata["packages"][0]["dependencies"][0]["rename"] = alias
            metadata["packages"][0]["features"] = {"dangerous": [f"{alias}/{feature}"]}
            with self.subTest(alias=alias, feature=feature), self.assertRaises(ERROR):
                self.check_graph(metadata)

    def test_root_identity_members_and_resolver_cannot_be_replaced(self):
        for field, value in [("workspace_root", "/another/workspace"),
                             ("workspace_members", ["root", "seal-core"]),
                             ("workspace_default_members", ["seal-core"])]:
            metadata = self.graph()
            metadata[field] = value
            with self.subTest(field=field), self.assertRaises(ERROR):
                self.check_graph(metadata)
        for field, value in [("name", "another_root"), ("manifest_path", "/another/Cargo.toml")]:
            metadata = self.graph()
            metadata["packages"][0][field] = value
            with self.subTest(field=field), self.assertRaises(ERROR):
                self.check_graph(metadata)
        (self.companion / "rust/Cargo.toml").write_text('[workspace]\nresolver = "3"\n')
        with self.assertRaises(ERROR):
            self.check_graph(self.graph())

    def test_workspace_default_label_requires_an_empty_feature_definition(self):
        metadata = self.graph()
        metadata["packages"][1]["features"] = {"default": []}
        metadata["resolve"]["nodes"][1]["features"] = ["default"]
        self.assertEqual(self.check_graph(metadata, {"root": [], "seal-core": ["default"], "seal-protocol": []})["validation_features"]["seal-core"], ["default"])
        metadata["packages"][1]["features"]["default"] = ["native-vault"]
        with self.assertRaises(ERROR):
            self.check_graph(metadata)

    def test_external_source_duplicate_pczt_and_fixture_services_are_rejected(self):
        base = self.graph()
        variants = []
        external = copy.deepcopy(base)
        external["packages"][1]["manifest_path"] = "/mutable/sibling/Cargo.toml"
        variants.append(external)
        duplicate = copy.deepcopy(base)
        duplicate["packages"].append(copy.deepcopy(duplicate["packages"][-1]))
        variants.append(duplicate)
        wrong_source = copy.deepcopy(base)
        wrong_source["packages"][-1]["source"] = "git+https://example.invalid/pczt#" + "0" * 40
        variants.append(wrong_source)
        fixture = copy.deepcopy(base)
        fixture["packages"].append({"name": "seal-test-host", "id": "fixture"})
        variants.append(fixture)
        for index, metadata in enumerate(variants):
            with self.subTest(variant=index), self.assertRaises(ERROR):
                self.check_graph(metadata)


    def test_pczt_lock_requires_exact_version_registry_checksum_and_single_package(self):
        path = self.companion / "rust/Cargo.lock"
        original = path.read_text()
        variants = [
            original.replace(API["PCZT_VERSION"], "0.1.0-rc4"),
            original.replace(API["PCZT_SOURCE"], "registry+https://example.invalid/index"),
            original.replace(API["PCZT_CHECKSUM"], "0" * 64),
            original + original[original.index("[[package]]"):],
            original + 'checksum = "' + API["PCZT_CHECKSUM"] + '"\n',
            'version = 4\n',
        ]
        for index, text in enumerate(variants):
            path.write_text(text)
            with self.subTest(variant=index), self.assertRaises(ERROR):
                self.check_graph(self.graph())
        path.unlink()
        with self.assertRaises(ERROR):
            self.check_graph(self.graph())

    def test_previous_snapshot_schema_is_not_a_current_format(self):
        path = self.snapshot / "PROVENANCE.json"
        old = json.loads(path.read_text())
        old["schema"] = "vizor.offline-validation-snapshot.v1"
        path.write_text(json.dumps(old))
        with self.assertRaises(ERROR):
            self.verify()


if __name__ == "__main__":
    unittest.main()
