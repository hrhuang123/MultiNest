#!/usr/bin/env bash
# Create a new publishing identity once. Never replace an existing one.
set -euo pipefail
umask 077
dir="${MULTINEST_SIGNING_DIR:-$HOME/.config/multinest/android}"
if [[ -e "$dir" || -L "$dir" ]]; then
  echo "Signing directory already exists. Reuse or restore its key." >&2
  exit 1
fi
command -v openssl >/dev/null
command -v keytool >/dev/null
mkdir -p "$(dirname "$dir")"
mkdir -m 700 "$dir"
openssl rand -hex 32 >"$dir/password"
keytool -genkeypair -keystore "$dir/release.p12" -storetype PKCS12 \
  -alias multinest -keyalg RSA -keysize 3072 -validity 10950 \
  -storepass:file "$dir/password" -dname 'CN=MultiNest Release'
echo "Back up release.p12 and password securely outside the repository."
