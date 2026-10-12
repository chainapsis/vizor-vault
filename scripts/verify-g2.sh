#!/usr/bin/env bash
set -euo pipefail

task_root="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
cd "$task_root"
lane="${1:-host}"
case "$lane" in host|android|ios|ios-tests|all) ;; *) echo "Usage: verify-g2.sh host|android|ios|ios-tests|all" >&2; exit 1 ;; esac
if [[ "$lane" == ios-tests || "$lane" == all ]]; then
  : "${SEAL_IOS_TEST_DESTINATION:?Set an explicit platform=iOS Simulator,id=<simulator UDID> destination.}"
  [[ "$SEAL_IOS_TEST_DESTINATION" == "platform=iOS Simulator,id="* ]] || {
    echo "Native tests require an explicit simulator destination; physical devices are outside this lane." >&2
    exit 1
  }
fi

if [[ "$lane" == host || "$lane" == all ]]; then
  cargo fmt --all -- --check
  cargo test --locked -p seal-mobile
  cargo clippy --locked -p seal-mobile --all-targets -- -D warnings
  cargo build --locked -p seal-mobile --target-dir "$task_root/target"
  python3 scripts/check-mobile-abi.py
  python3 scripts/check-mobile-boundary.py
  python3 scripts/check-signer-boundary.py
  (
    cd app
    fvm flutter pub get --enforce-lockfile
    fvm dart format --output=none --set-exit-if-changed lib test
    fvm flutter analyze --no-pub
    fvm flutter test --no-pub
  )
fi
if [[ "$lane" == android || "$lane" == all ]]; then
  # Flutter creates ignored local.properties and wrapper files in a fresh checkout.
  (cd app && fvm flutter build apk --release --target-platform android-arm64)
  (cd app/android && ./gradlew testDebugUnitTest)
  python3 scripts/inspect-android-artifact.py
fi
if [[ "$lane" == ios || "$lane" == all ]]; then
  (cd app && fvm flutter build ios --simulator --debug)
  (cd app && fvm flutter build ios --release --no-codesign)
  python3 scripts/inspect-ios-artifact.py
fi
if [[ "$lane" == ios-tests || "$lane" == all ]]; then
  if [[ "$lane" == ios-tests ]]; then
    (cd app && fvm flutter build ios --simulator --debug)
  fi
  xcodebuild -workspace app/ios/Runner.xcworkspace -scheme Runner \
    -configuration Debug -sdk iphonesimulator -destination "$SEAL_IOS_TEST_DESTINATION" \
    CODE_SIGNING_ALLOWED=NO -only-testing:RunnerTests test
fi
