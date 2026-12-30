#!/usr/bin/env bash
# Verify a universal APK built with the project's release key before staging.
set -euo pipefail
version=$(awk '/^version:/{split($2,a,"+"); print a[1]}' pubspec.yaml)
sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
tools="$sdk/build-tools/36.0.0"
apk=build/app/outputs/flutter-apk/app-release.apk
expected=$(cat android/release-cert.sha256)
certificate=$("$tools/apksigner" verify --print-certs "$apk")
actual=$(awk '/Signer #1 certificate SHA-256 digest:/ {print $NF}' <<<"$certificate")
[[ "$actual" == "$expected" && -n "$actual" ]] || { echo "Unexpected APK signing certificate" >&2; exit 1; }
badging=$("$tools/aapt" dump badging "$apk")
grep -Fq "package: name='com.muse.manager.muse_manager'" <<<"$badging"
grep -Fq "versionName='$version'" <<<"$badging"
files=$(unzip -Z1 "$apk")
for abi in arm64-v8a armeabi-v7a x86_64; do
  grep -Fxq "lib/$abi/libapp.so" <<<"$files"
  grep -Fxq "lib/$abi/libflutter.so" <<<"$files"
done
mkdir -p dist
cp "$apk" "dist/MultiNest-$version-Android-universal.apk"
echo "Verified Android signing certificate SHA-256: $actual"
