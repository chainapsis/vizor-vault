#!/usr/bin/env bash
set -euo pipefail
# The validators rely on assert; optimization would strip them and report a pass.
unset PYTHONOPTIMIZE

task_root="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
cd "$task_root"
lane="${1:-host}"
case "$lane" in host|android|ios|ios-tests|signing-ui|all) ;; *) echo "Usage: verify.sh host|android|ios|ios-tests|signing-ui|all" >&2; exit 1 ;; esac
if [[ "$lane" == android || "$lane" == all ]]; then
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
  : "${VAULT_SIGNING_UI_CONFIG:?Set the six-case platform adapter run configuration.}"
  : "${VAULT_SIGNING_UI_RECEIPTS:?Set a new directory for the six signing UI execution receipts.}"
fi

if [[ "$lane" == host || "$lane" == all ]]; then
  python3 scripts/test-verify-java-prerequisite.py
  python3 scripts/test-native-vault-catalog.py
  python3 -I -B scripts/generate-vault-icons.py --check
  python3 scripts/test-check-clean-source.py
  python3 scripts/test-crate-boundaries.py
  python3 scripts/test-verify-ios-native-vault.py
  python3 scripts/test-mobile-abi-harness.py
  python3 scripts/test-account-export-evidence.py
  python3 scripts/test-check-native-status-table.py
  python3 scripts/check-native-status-table.py
  python3 scripts/test-generate-native-status.py
  python3 scripts/generate-native-status.py --check
  python3 scripts/test-check-native-refusal-names.py
  python3 scripts/check-native-refusal-names.py
  python3 scripts/check-third-party-patches.py
  python3 scripts/test-verify-signing-ui-gate.py
  python3 scripts/test-capture-preflight.py
  python3 scripts/test-native-build-rustc.py
  python3 scripts/test-verify-android-creation-mode.py
  python3 scripts/test-verify-android-recovery.py
  python3 scripts/test-verify-android-last-wallet-removal.py
  python3 scripts/test-verify-ios-last-wallet-removal.py
  python3 scripts/test-verify-ios-app.py
  python3 scripts/test-verify-ios-creation-mode.py
  python3 scripts/test-verify-android-source-parts.py
  python3 scripts/test-verify-ios-source-parts.py
  python3 scripts/test-verify-android-intake-budgets.py
  python3 scripts/test-verify-ios-intake-budgets.py
  python3 scripts/test-verify-android-byte-boundaries.py
  python3 scripts/test-verify-ios-byte-boundaries.py
  cargo fmt --all -- --check
  cargo test --locked -p vault-mobile
  cargo test --locked -p vault-core
  cargo test --locked -p vault-store --features test-authorization
  cargo test --locked -p vault-pq
  # The vendored zakura-protocol is not a workspace member; its own tests run on a copy under its published lockfile.
  mkdir -p "$task_root/artifacts"
  third_party_run="$(mktemp -d "$task_root/artifacts/third-party-tests.XXXXXX")"
  cp -R third_party/zakura-protocol-5.4.0 "$third_party_run/"
  (cd "$third_party_run/zakura-protocol-5.4.0" && cargo test --locked --lib --target-dir "$task_root/target/third-party")
  cargo clippy --locked -p vault-mobile --all-targets -- -D warnings
  cargo build --locked -p vault-mobile --target-dir "$task_root/target"
  mkdir -p "$task_root/artifacts"
  abi_fixture_run="$(mktemp -d "$task_root/artifacts/mobile-round-abi.XXXXXX")"
  cargo run --locked -p vault-test-host --bin package_signing_round_app_e2e -- "$abi_fixture_run/fixtures"
  python3 scripts/check-mobile-abi.py --target-dir "$task_root/target" --round-fixtures "$abi_fixture_run/fixtures"
  python3 scripts/check-mobile-address.py --target-dir "$task_root/target"
  python3 scripts/check-mobile-phrase.py --target-dir "$task_root/target"
  python3 scripts/check-mobile-boundary.py
  python3 scripts/check-signer-boundary.py
  # The flat response owner is retired. Preserve original-PCZT verification of
  # the frozen canonical round response, alongside the live round C ABI above
  # and the separately required native signing-UI gate.
  cargo test --locked -p vault-test-host --bin verify_signing_round_app_response
  (
    cd app
    fvm flutter pub get --enforce-lockfile
    fvm dart format --output=none --set-exit-if-changed lib test
    fvm flutter analyze --no-pub
    fvm flutter test --no-pub
  )
fi
if [[ "$lane" == android || "$lane" == all ]]; then
  (cd app && fvm flutter pub get --enforce-lockfile)
  bash scripts/build-mobile-native.sh android clippy
  (cd app/android && ./gradlew :app:assembleInspection testDebugUnitTest)
  python3 scripts/inspect-android-artifact.py --profile inspection
fi
if [[ "$lane" == ios || "$lane" == all ]]; then
  (cd app && fvm flutter build ios --simulator --debug)
  (cd app && fvm flutter build ios --release --no-codesign)
  python3 scripts/inspect-ios-artifact.py
fi
if [[ "$lane" == ios-tests || "$lane" == all ]]; then
  rm -f "$task_root/artifacts/ios-native-vault-verification.json" \
    "$task_root/artifacts/ios-native-recovery/report.json" \
    "$task_root/artifacts/ios-native-scan-verification.json"
  rm -rf "$task_root/artifacts/ios-native-pairing"
  # Restore Simulator Debug inputs after the separate device Release build lane.
  (cd app && fvm flutter build ios --simulator --debug)
  mkdir -p "$task_root/artifacts"
  task_test_directory="$(mktemp -d "$task_root/artifacts/ios-native-tests.XXXXXX")"
  task_test_result="$task_test_directory/RunnerTests.xcresult"
  xcodebuild -workspace app/ios/Runner.xcworkspace -scheme Runner \
    -configuration Debug -sdk iphonesimulator -destination "$VAULT_IOS_TEST_DESTINATION" \
    CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- \
    -parallel-testing-enabled NO -collect-test-diagnostics never -only-testing:RunnerTests \
    -resultBundlePath "$task_test_result" test
  python3 scripts/verify-ios-native-vault.py "$task_test_result"
  swift scripts/verify-ios-pairing-qr.swift "$task_test_result"
fi
if [[ "$lane" == signing-ui || "$lane" == all ]]; then
  python3 scripts/verify-signing-ui-gate.py run-all \
    --config "$VAULT_SIGNING_UI_CONFIG" \
    --output "$VAULT_SIGNING_UI_RECEIPTS"
fi
