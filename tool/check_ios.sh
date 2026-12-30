#!/usr/bin/env bash
# Compile only for the simulator architecture of this Mac. No team or device is needed.
set -euo pipefail
flutter build ios --debug --simulator --config-only --no-pub
xcodebuild -workspace ios/Runner.xcworkspace -scheme Runner \
  -sdk iphonesimulator -configuration Debug -destination 'generic/platform=iOS Simulator' \
  ARCHS="$(uname -m)" ONLY_ACTIVE_ARCH=YES \
  BUILD_DIR="$PWD/build/ios" CODE_SIGNING_ALLOWED=NO build
