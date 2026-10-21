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
        (self.companion / "rust/Cargo.lock").write_text(
            'version = 4\n\n[[package]]\nname = "zakura-pczt"\n'
            + f'version = "{API["PCZT_VERSION"]}"\nsource = "{API["PCZT_SOURCE"]}"\n'
            + f'checksum = "{API["PCZT_CHECKSUM"]}"\n'
        )

    def verify(self):
        return API["verify_sources"](self.poc, self.companion, self.revision)

    def graph(self):
        packages = [{"name": "rust_lib_zcash_wallet", "id": "root", "features": {},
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
        return {"packages": packages, "resolve": {"root": "root", "nodes": nodes},
                "workspace_root": str(self.companion / "rust"),
                "workspace_members": ["root", "seal-core", "seal-protocol"], "workspace_default_members": ["root"]}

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
        self.assertEqual(API["verify_graph"](self.graph(), self.companion)["validation_features"],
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
                API["verify_graph"](metadata, self.companion)
        metadata = self.graph()
        metadata["resolve"]["nodes"][0]["deps"][0]["dep_kinds"] = [{"kind": "dev", "target": None}]
        with self.assertRaises(ERROR):
            API["verify_graph"](metadata, self.companion)

    def test_target_conditional_and_privileged_dependency_declarations_are_rejected(self):
        metadata = self.graph()
        metadata["resolve"]["nodes"][0]["deps"][0]["dep_kinds"][0]["target"] = "cfg(target_os = \"ios\")"
        with self.assertRaises(ERROR):
            API["verify_graph"](metadata, self.companion)
        for field, value in [("kind", "dev"), ("target", "cfg(unix)"), ("uses_default_features", True),
                             ("features", ["native-vault"]), ("optional", True), ("path", "/elsewhere")]:
            metadata = self.graph()
            metadata["packages"][0]["dependencies"][0][field] = value
            with self.subTest(field=field), self.assertRaises(ERROR):
                API["verify_graph"](metadata, self.companion)
        for alias, feature in [("seal-core", "native-vault"), ("seal-core?", "test-authorization"),
                               ("validation", "native-vault")]:
            metadata = self.graph()
            if alias == "validation":
                metadata["packages"][0]["dependencies"][0]["rename"] = alias
            metadata["packages"][0]["features"] = {"dangerous": [f"{alias}/{feature}"]}
            with self.subTest(alias=alias, feature=feature), self.assertRaises(ERROR):
                API["verify_graph"](metadata, self.companion)

    def test_root_identity_members_and_resolver_cannot_be_replaced(self):
        for field, value in [("workspace_root", "/another/workspace"),
                             ("workspace_members", ["root", "seal-core"]),
                             ("workspace_default_members", ["seal-core"])]:
            metadata = self.graph()
            metadata[field] = value
            with self.subTest(field=field), self.assertRaises(ERROR):
                API["verify_graph"](metadata, self.companion)
        for field, value in [("name", "another_root"), ("manifest_path", "/another/Cargo.toml")]:
            metadata = self.graph()
            metadata["packages"][0][field] = value
            with self.subTest(field=field), self.assertRaises(ERROR):
                API["verify_graph"](metadata, self.companion)
        (self.companion / "rust/Cargo.toml").write_text('[workspace]\nresolver = "3"\n')
        with self.assertRaises(ERROR):
            API["verify_graph"](self.graph(), self.companion)

    def test_workspace_default_label_requires_an_empty_feature_definition(self):
        metadata = self.graph()
        metadata["packages"][1]["features"] = {"default": []}
        metadata["resolve"]["nodes"][1]["features"] = ["default"]
        self.assertEqual(API["verify_graph"](metadata, self.companion)["validation_features"]["seal-core"], ["default"])
        metadata["packages"][1]["features"]["default"] = ["native-vault"]
        with self.assertRaises(ERROR):
            API["verify_graph"](metadata, self.companion)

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
                API["verify_graph"](metadata, self.companion)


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
                API["verify_graph"](self.graph(), self.companion)
        path.unlink()
        with self.assertRaises(ERROR):
            API["verify_graph"](self.graph(), self.companion)

    def test_previous_snapshot_schema_is_not_a_current_format(self):
        path = self.snapshot / "PROVENANCE.json"
        old = json.loads(path.read_text())
        old["schema"] = "vizor.offline-validation-snapshot.v1"
        path.write_text(json.dumps(old))
        with self.assertRaises(ERROR):
            self.verify()


if __name__ == "__main__":
    unittest.main()
