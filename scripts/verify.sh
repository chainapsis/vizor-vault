#!/usr/bin/env bash
set -euo pipefail
# The validators rely on assert; optimization would strip them and report a pass.
unset PYTHONOPTIMIZE

task_root="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
cd "$task_root"
task_target_dir="${CARGO_TARGET_DIR:-$task_root/target}"
# Where sccache is in use, share compiled crates with other checkouts, as native-build-rustc.py
# does for the app libraries. Tests that read their own folder through env! are not shared.
SCCACHE_BASEDIRS="$(pwd -P)"
export SCCACHE_BASEDIRS SCCACHE_BASEDIRS_VERBATIM_ENV_DEPS=CARGO_MANIFEST_DIR,CARGO_MANIFEST_PATH
lane="${1:-host}"
case "$lane" in host|android|android-e2e|ios|ios-tests|signing-ui|all) ;; *) echo "Usage: verify.sh host|android|android-e2e|ios|ios-tests|signing-ui|all" >&2; exit 1 ;; esac
# A successful lane still requires a complete report for the selected scope.
task_check_run="${VAULT_REQUIRED_CHECK_RUN:-$task_root/artifacts/required-checks/$(date -u +%Y%m%dT%H%M%SZ)-$$}"
[[ "$task_check_run" == /* ]] || task_check_run="$task_root/$task_check_run"
if [[ -f "$task_check_run/run.json" ]]; then
  python3 -I -B scripts/required-checks.py resume --run "$task_check_run"
else
  python3 -I -B scripts/required-checks.py init --run "$task_check_run" \
    --base "${VAULT_REQUIRED_CHECK_BASE:-HEAD}" --lane "$lane"
fi
run_check() {
  local task_check_id="$1"
  shift
  python3 -I -B "$task_root/scripts/required-checks.py" step \
    --run "$task_check_run" --id "$task_check_id" --cwd "$PWD" -- "$@"
}
finish_checks() {
  local task_lane_exit=$?
  trap - EXIT
  set +e
  python3 -I -B "$task_root/scripts/required-checks.py" finish \
    --run "$task_check_run" --parent-exit "$task_lane_exit"
  local task_report_exit=$?
  printf 'Required-check completeness exit: %s; original lane exit: %s\n' "$task_report_exit" "$task_lane_exit" >&2
  if (( task_lane_exit != 0 )); then
    exit "$task_lane_exit"
  fi
  exit "$task_report_exit"
}
trap finish_checks EXIT

if [[ "$lane" == android || "$lane" == android-e2e || "$lane" == all ]]; then
  task_gradle_daemon=--no-daemon
  if [[ "${VAULT_GRADLE_DAEMON:-0}" == 1 ]]; then
    task_gradle_daemon=--daemon
  fi
  task_java=java
  if [[ -n "${JAVA_HOME:-}" ]]; then
    task_java="$JAVA_HOME/bin/java"
  fi
  if ! task_java_settings="$("$task_java" -XshowSettings:properties -version 2>&1)"; then
    echo "Android JVM tests require a working JDK 21 or newer. Set JAVA_HOME to that JDK." >&2
    exit 1
  fi
  task_java_major="$(printf '%s\n' "$task_java_settings" | awk '$1 == "java.specification.version" && $2 == "=" { print $3; exit }')"
  if [[ ! "$task_java_major" =~ ^[0-9]+$ ]] || (( task_java_major < 21 )); then
    printf 'Android JVM tests require JDK 21 or newer (found %s). Set JAVA_HOME to that JDK.\n' "${task_java_major:-unknown}" >&2
    exit 1
  fi
  task_jdk_home="$(printf '%s\n' "$task_java_settings" | awk '$1 == "java.home" && $2 == "=" { sub(/^[[:space:]]*java\.home[[:space:]]*=[[:space:]]*/, ""); print; exit }')"
  if [[ -z "$task_jdk_home" || ! -x "$task_jdk_home/bin/javac" ]] ||
      ! "$task_jdk_home/bin/javac" -version >/dev/null 2>&1; then
    echo "Android verification requires JDK 21 or newer including working javac tools. Set JAVA_HOME to that JDK." >&2
    exit 1
  fi
fi
if [[ "$lane" == ios-tests || "$lane" == all ]]; then
  : "${VAULT_IOS_TEST_DESTINATION:?Set an explicit platform=iOS Simulator,id=<simulator UDID> destination.}"
  [[ "$VAULT_IOS_TEST_DESTINATION" == "platform=iOS Simulator,id="* ]] || {
    echo "Native tests require an explicit simulator destination; physical devices are outside this lane." >&2
    exit 1
  }
fi
if [[ "$lane" == signing-ui || "$lane" == all ]]; then
  : "${VAULT_SIGNING_UI_CONFIG:?Set the eight-case platform adapter run configuration.}"
  : "${VAULT_SIGNING_UI_RECEIPTS:?Set a new directory for the eight signing UI execution receipts.}"
fi



if [[ "$lane" == host || "$lane" == all ]]; then
  run_check host.registry-selftest python3 -I -B scripts/test-required-checks.py
  run_check host.test-optimized-verifiers python3 -I -B scripts/test-optimized-verifiers.py -v
  run_check host.test-check-doc-links python3 -I -B scripts/check-doc-links.py --self-test
  run_check host.check-doc-links python3 -I -B scripts/check-doc-links.py
  run_check host.test-check-doc-claims python3 -I -B scripts/test-check-doc-claims.py -v
  run_check host.check-doc-claims python3 -I -B scripts/check-doc-claims.py
  run_check host.test-check-dependency-pins python3 -I -B scripts/test-check-dependency-pins.py -v
  run_check host.check-dependency-pins python3 -I -B scripts/check-dependency-pins.py
  run_check host.test-check-prose-invariants python3 -I -B scripts/test-check-prose-invariants.py -v
  run_check host.check-prose-invariants python3 -I -B scripts/check-prose-invariants.py
  run_check host.test-check-wallet-parity python3 -I -B scripts/check-wallet-parity.py --self-test
  run_check host.check-wallet-parity python3 -I -B scripts/check-wallet-parity.py
  run_check host.name-boundary python3 -I -B scripts/test-account-qr-name-boundary.py -v
  run_check host.wire-protocol cargo test --locked -p vizor-vault-protocol
  run_check host.test-verify-java-prerequisite python3 scripts/test-verify-java-prerequisite.py -v
  run_check host.test-native-vault-catalog python3 scripts/test-native-vault-catalog.py
  run_check host.generate-vault-icons python3 -I -B scripts/generate-vault-icons.py --check
  run_check host.subset-material-symbols python3 -I -B scripts/subset-material-symbols.py --check
  run_check host.test-check-localization python3 -I -B scripts/test-check-localization.py -v
  run_check host.check-localization python3 -I -B scripts/check-localization.py
  run_check host.test-check-clean-source python3 scripts/test-check-clean-source.py -v
  run_check host.test-crate-release python3 -I scripts/test-crate-release.py
  run_check host.test-crate-boundaries python3 scripts/test-crate-boundaries.py
  run_check host.test-verify-ios-native-vault python3 scripts/test-verify-ios-native-vault.py -v
  run_check host.test-mobile-abi-harness python3 scripts/test-mobile-abi-harness.py
  run_check host.test-account-export-evidence python3 scripts/test-account-export-evidence.py
  run_check host.test-check-native-status-table python3 scripts/test-check-native-status-table.py
  run_check host.check-native-status-table python3 scripts/check-native-status-table.py --check
  run_check host.test-check-native-refusal-names python3 scripts/test-check-native-refusal-names.py -v
  run_check host.check-native-refusal-names python3 scripts/check-native-refusal-names.py
  run_check host.test-check-zakura-dependencies python3 scripts/test-check-zakura-dependencies.py -v
  run_check host.check-zakura-dependencies python3 scripts/check-zakura-dependencies.py
  run_check host.test-check-hash-domains python3 scripts/test-check-hash-domains.py
  run_check host.check-hash-domains python3 scripts/check-hash-domains.py
  run_check host.test-verify-signing-ui-gate python3 scripts/test-verify-signing-ui-gate.py
  run_check host.test-capture-preflight python3 scripts/test-capture-preflight.py
  run_check host.test-device-lock python3 scripts/test-device-lock.py -v
  run_check host.test-native-build-rustc python3 scripts/test-native-build-rustc.py
  run_check host.test-verify-android-creation-mode python3 scripts/test-verify-android-creation-mode.py -v
  run_check host.test-verify-android-recovery python3 scripts/test-verify-android-recovery.py
  run_check host.test-verify-android-last-wallet-removal python3 scripts/test-verify-android-last-wallet-removal.py -v
  run_check host.test-verify-ios-last-wallet-removal python3 scripts/test-verify-ios-last-wallet-removal.py -v
  run_check host.test-verify-ios-app python3 scripts/test-verify-ios-app.py
  run_check host.test-verify-ios-creation-mode python3 scripts/test-verify-ios-creation-mode.py -v
  run_check host.test-verify-android-source-parts python3 scripts/test-verify-android-source-parts.py -v
  run_check host.test-verify-ios-source-parts python3 scripts/test-verify-ios-source-parts.py
  run_check host.test-verify-android-intake-budgets python3 scripts/test-verify-android-intake-budgets.py -v
  run_check host.test-verify-ios-intake-budgets python3 scripts/test-verify-ios-intake-budgets.py
  run_check host.test-verify-android-byte-boundaries python3 scripts/test-verify-android-byte-boundaries.py -v
  run_check host.test-verify-ios-byte-boundaries python3 scripts/test-verify-ios-byte-boundaries.py
  run_check host.test-mobile-release python3 -B scripts/mobile/test_release.py -v
  run_check host.rust-format cargo fmt --all -- --check
  unset VAULT_WRITE_RESPONSE_LIMITS_FIXTURE VAULT_WRITE_ADAPTER_CONTRACTS
  run_check host.test-vault-mobile cargo nextest run --locked -p vizor-vault-mobile --no-fail-fast --status-level skip --final-status-level none --color never
  run_check host.doc-vault-mobile cargo test --locked -p vizor-vault-mobile --doc
  run_check host.test-vault-simulator cargo test --locked --release -p vizor-vault-simulator
  run_check host.test-vault-core cargo nextest run --locked -p vizor-vault-core --no-fail-fast --status-level skip --final-status-level none --color never
  run_check host.test-vault-store cargo nextest run --locked -p vizor-vault-store --features test-authorization --no-fail-fast --status-level skip --final-status-level none --color never
  run_check host.doc-vault-store cargo test --locked -p vizor-vault-store --features test-authorization --doc
  run_check host.clippy-vault-mobile cargo clippy --locked -p vizor-vault-mobile --all-targets -- -D warnings
  run_check host.clippy-vault-simulator cargo clippy --locked -p vizor-vault-simulator --all-targets -- -D warnings
  run_check host.mobile-build cargo rustc --locked -p vizor-vault-mobile --lib --crate-type cdylib --target-dir "$task_target_dir"
  mkdir -p "$task_root/artifacts"
  abi_fixture_run="$(mktemp -d "$task_root/artifacts/mobile-round-abi.XXXXXX")"
  run_check host.abi-fixtures cargo run --locked -p vizor-vault-test-host --bin package_signing_round_app_e2e -- "$abi_fixture_run/fixtures"
  run_check host.mobile-abi python3 scripts/check-mobile-abi.py --target-dir "$task_target_dir" --round-fixtures "$abi_fixture_run/fixtures"
  run_check host.mobile-address python3 scripts/check-mobile-address.py --target-dir "$task_target_dir"
  run_check host.mobile-phrase python3 scripts/check-mobile-phrase.py --target-dir "$task_target_dir"
  run_check host.check-mobile-boundary python3 scripts/check-mobile-boundary.py
  run_check host.test-channel-contracts python3 -I -B scripts/test-channel-contracts.py -v
  run_check host.check-channel-contracts python3 -I -B scripts/check-channel-contracts.py
  run_check host.check-signer-boundary python3 scripts/check-signer-boundary.py
  # The flat response owner is retired. Preserve original-PCZT verification of
  # the frozen canonical round response, alongside the live round C ABI above
  # and the separately required native signing-UI gate.
  run_check host.test-vault-test-host-verify_signing_round_app_response cargo test --locked -p vizor-vault-test-host --bin verify_signing_round_app_response
  # Member shapes, compact view bounds and the capacity model of every round
  # member kind.
  run_check host.test-vault-test-host-round_capacity cargo test --locked -p vizor-vault-test-host --test round_capacity
  run_check host.test-signing-capacity-model python3 -B scripts/signing_capacity/test_capacity.py -v
  (
    cd app
    run_check host.pub fvm flutter pub get --enforce-lockfile
    run_check host.format fvm dart format --output=none --set-exit-if-changed lib test
    run_check host.analyze fvm flutter analyze --no-pub
    run_check host.flutter fvm flutter test --no-pub --concurrency="${VAULT_FLUTTER_CONCURRENCY:-12}" --file-reporter "json:$task_check_run/flutter-events.jsonl"
  )
fi
if [[ "$lane" == android || "$lane" == all ]]; then
  (cd app && run_check android.pub fvm flutter pub get --enforce-lockfile)
  run_check android.native-preflight bash scripts/build-mobile-native.sh android clippy
  (cd app/android && run_check android.jvm.debug ./gradlew "$task_gradle_daemon" --max-workers=8 :app:assembleInspection testDebugUnitTest)
  run_check android.inspection python3 scripts/inspect-android-artifact.py --profile inspection
fi
if [[ "$lane" == android-e2e || "$lane" == all ]]; then
  (cd app/android && run_check android.jvm.e2e ./gradlew "$task_gradle_daemon" --max-workers=8 -PvaultNativeE2e=true :app:testE2eUnitTest)
fi
if [[ "$lane" == ios || "$lane" == all ]]; then
  (cd app && run_check ios.simulator-build fvm flutter build ios --simulator --debug)
  (cd app && run_check ios.release-build fvm flutter build ios --release --no-codesign)
  run_check ios.inspection python3 scripts/inspect-ios-artifact.py
fi
if [[ "$lane" == ios-tests || "$lane" == all ]]; then
  rm -f "$task_root/artifacts/ios-native-vault-verification.json" \
    "$task_root/artifacts/ios-native-recovery/report.json" \
    "$task_root/artifacts/ios-native-scan-verification.json"
  rm -rf "$task_root/artifacts/ios-native-pairing"
  # Restore Simulator Debug inputs after the separate device Release build lane.
  (cd app && run_check ios.tests-build fvm flutter build ios --simulator --debug)
  mkdir -p "$task_root/artifacts"
  task_test_directory="$(mktemp -d "$task_root/artifacts/ios-native-tests.XXXXXX")"
  task_test_result="$task_test_directory/RunnerTests.xcresult"
  run_check ios.runner-tests xcodebuild -workspace app/ios/Runner.xcworkspace -scheme Runner \
    -configuration Debug -sdk iphonesimulator -destination "$VAULT_IOS_TEST_DESTINATION" \
    -derivedDataPath "${VAULT_IOS_DERIVED_DATA:-$task_root/artifacts/DerivedData-ios}" -jobs 12 \
    CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- \
    -parallel-testing-enabled NO -collect-test-diagnostics never -only-testing:RunnerTests \
    -resultBundlePath "$task_test_result" test
  run_check ios.native-verifier python3 scripts/verify-ios-native-vault.py "$task_test_result"
  run_check ios.pairing-verifier swift scripts/verify-ios-pairing-qr.swift "$task_test_result"
fi
if [[ "$lane" == signing-ui || "$lane" == all ]]; then
  run_check signing-ui.eight-case python3 scripts/verify-signing-ui-gate.py run-all --parallel \
    --config "$VAULT_SIGNING_UI_CONFIG" \
    --output "$VAULT_SIGNING_UI_RECEIPTS"
fi
