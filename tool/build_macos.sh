#!/usr/bin/env bash
# Single-architecture builds avoid an Xcode/Flutter lipo compatibility issue.
set -euo pipefail
arch=${1:-$(uname -m)}
case "$arch" in arm64|x86_64) ;; *) echo "Expected arm64 or x86_64" >&2; exit 1 ;; esac
flutter build macos --release --no-pub --config-only \
  --dart-define="MULTINEST_REPOSITORY=${GITHUB_REPOSITORY:-}"
xcodebuild -workspace macos/Runner.xcworkspace -scheme Runner \
  -configuration Release -destination 'generic/platform=macOS' \
  ARCHS="$arch" ONLY_ACTIVE_ARCH=NO -derivedDataPath "$PWD/build/macos" build
./tool/package_macos.sh
