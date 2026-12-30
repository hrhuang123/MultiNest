#!/usr/bin/env bash
# Package an already-built Release app. Use a fresh staging folder every time.
set -euo pipefail
version=$(awk '/^version:/{split($2,a,"+"); print a[1]}' pubspec.yaml)
source_app=build/macos/Build/Products/Release/MultiNest.app
actual=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$source_app/Contents/Info.plist")
[[ "$actual" == "$version" ]] || { echo "Rebuild for $version first" >&2; exit 1; }
archs=$(lipo -archs "$source_app/Contents/MacOS/MultiNest")
case "$archs" in
  arm64|x86_64) arch="$archs" ;;
  'x86_64 arm64'|'arm64 x86_64') arch=universal ;;
  *) echo "Unexpected architectures: $archs" >&2; exit 1 ;;
esac
mkdir -p dist
image="dist/MultiNest-$version-macOS-$arch.dmg"
stage=$(mktemp -d "$PWD/build/mac-stage.XXXXXX")
app="$stage/MultiNest.app"
ditto "$source_app" "$app"
for cpu in $archs; do
  for framework in "$app"/Contents/Frameworks/*.framework; do
    name=$(basename "$framework" .framework)
    lipo "$framework/$name" -verify_arch "$cpu"
  done
done
codesign --force --sign - --entitlements macos/Runner/Release.entitlements "$app"
codesign --verify --deep --strict "$app"
ln -s /Applications "$stage/Applications"
hdiutil create -volname MultiNest -srcfolder "$stage" -format UDZO -fs HFS+ "$image"
hdiutil verify "$image"
