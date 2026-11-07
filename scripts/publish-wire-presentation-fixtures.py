#!/usr/bin/env python3
"""Publish native-rendered public presentation DTOs after a wire fixture pass.

This is host test tooling only. It uses existing public producers/native encoders;
it does not rewrite hashes or decode the previous wire format.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--generated-root", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    generated = args.generated_root.resolve(strict=True)
    manifest = generated / "protocol-v1-manifest.json"
    corpus = json.loads(manifest.read_text())
    for entry in corpus["files"]:
        source = generated / entry["path"]
        if source.stat().st_size != entry["bytes"] or digest(source) != entry["sha256"]:
            raise RuntimeError(f"changed coordinated fixture: {entry['path']}")
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=False)
    exports = [
        ("account", "display::tests::export_public_account_display_artifact", True,
         "VAULT_ACCOUNT_DISPLAY_EXPORT_PATH", "account-display.json"),
        ("spend", "spend_api::tests::export_public_spend_review_artifact", True,
         "VAULT_SPEND_REVIEW_EXPORT_PATH", "spend-review.json"),
        ("round", "round_api::tests::export_actual_schema2_round_review_artifact", True,
         "VAULT_ROUND_REVIEW_EXPORT_PATH", "round-review.json"),
        ("owned", "round_api::tests::owned_transparent_dependency_completes_two_base_rounds", False,
         "VAULT_OWNED_TRANSPARENT_ROUND_REVIEW_EXPORT_PATH", "owned-review.json"),
        ("one-time", "round_api::tests::one_time_mixed_round_projects_sources_and_verifies_the_native_response", False,
         "VAULT_OTIVK_ROUND_REVIEW_EXPORT_PATH", "one-time-review.json"),
        ("fees", "spend_api::actual_producer_tests::k4_fee_policy_real_pczt_native_reviews_and_nu7_exports", False,
         "VAULT_FEE_REVIEW_EXPORT_DIR", "fees"),
    ]
    producers = []
    for label, selector, ignored, key, relative in exports:
        environment = dict(os.environ)
        environment[key] = str(output / relative)
        command = ["cargo", "test", "--locked", "--offline", "-p", "vault-mobile", "--lib", selector, "--"]
        if ignored:
            command.append("--ignored")
        command += ["--exact", "--test-threads=1"]
        log = output / f"{label}.log"
        with log.open("xb") as stream:
            subprocess.run(command, cwd=ROOT, env=environment, stdout=stream,
                           stderr=subprocess.STDOUT, check=True)
        producers.append({"selector": selector, "command": command, "log": log.name,
                          "export": relative})
    copies = [
        (output / "account-display.json", "app/test/fixtures/account-display.json"),
        *[(output / "spend-review.json", path) for path in (
            "app/test/fixtures/spend_v2_review.json",
            "crates/vault-mobile/test-fixtures/spend-v2-review.json",
            "crates/vault-test-host/test-fixtures/native-spend-v2-review.json")],
        *[(output / "round-review.json", path) for path in (
            "app/test/fixtures/signing_round_schema2_review.json",
            "app/android/app/src/test/resources/round-review-schema2.json",
            "app/ios/RunnerTests/round-review-schema2.json")],
        (output / "owned-review.json", "app/test/fixtures/signing_round_owned_transparent_review.json"),
        *[(output / "one-time-review.json", path) for path in (
            "app/test/fixtures/signing_round_one_time_mixed_review.json",
            "app/ios/RunnerTests/one-time-mixed-round-review.json")],
        (generated / "runtime-inputs/native-corpus-qr/testnet-ordinary/expected-review.json",
         "app/test/fixtures/vault2084_opaque_native_review.json"),
    ]
    copies += [(path, "app/test/fixtures/native_fee_reviews/" + str(path.relative_to(output / "fees")))
               for path in sorted((output / "fees").rglob("*")) if path.is_file()]
    entries = []
    for source, relative in copies:
        target = ROOT / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, target)
        entries.append({"path": relative, "bytes": target.stat().st_size,
                        "sha256": digest(target)})
    provenance = {"publicFixturesOnly": True, "factsEdited": False,
                  "runtimeCompatibilityCode": False,
                  "baseRevision": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip(),
                  "workingSourceFiles": {name: digest(ROOT / name) for name in (
                      "scripts/publish-wire-presentation-fixtures.py",
                      "crates/vault-mobile/src/display.rs",
                      "crates/vault-mobile/src/spend_api.rs",
                      "crates/vault-mobile/src/round_api.rs",
                      "crates/vault-mobile/src/spend_api/actual_producer_tests.rs")},
                  "coordinatedManifestSha256": digest(manifest), "producers": producers,
                  "files": entries}
    encoded = json.dumps(provenance, indent=2) + "\n"
    (output / "publication.json").write_text(encoded)
    (ROOT / "app/test/fixtures/wire-compaction-provenance.json").write_text(encoded)
    for name, relative in [
        ("signing_round_schema2_review.provenance.json", "signing_round_schema2_review.json"),
        ("signing_round_one_time_mixed_review.provenance.json", "signing_round_one_time_mixed_review.json"),
        ("vault2084_opaque_native_review.provenance.json", "vault2084_opaque_native_review.json"),
    ]:
        (ROOT / "app/test/fixtures" / name).write_text(json.dumps({
            "source": "wire-compaction-provenance.json", "publicFixturesOnly": True,
            "sha256": digest(ROOT / "app/test/fixtures" / relative),
        }, indent=2) + "\n")
    print(f"Published {len(entries)} native/public presentation fixtures")


if __name__ == "__main__":
    main()
