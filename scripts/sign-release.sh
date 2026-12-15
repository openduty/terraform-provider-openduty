#!/usr/bin/env bash
# Sign a staged build in an isolated keyring. Never print the credentials.
set -euo pipefail
: "${GPG_PRIVATE_KEY:?GPG_PRIVATE_KEY is required}" "${PASSPHRASE:?PASSPHRASE is required}"
export -n GPG_PRIVATE_KEY PASSPHRASE
version=${1:?Usage: sign-release.sh VERSION [PUBLIC_KEY]}
key=${2:-release/signing-key.asc}
prefix=terraform-provider-openduty_$version
sums=dist/${prefix}_SHA256SUMS
test -s "$sums"
test -s "$key"
export GNUPGHOME
GNUPGHOME=$(mktemp -d)
cleanup() {
  gpgconf --kill gpg-agent || true
  rm -rf "$GNUPGHOME"
}
trap cleanup EXIT
fingerprint=$(gpg --batch --with-colons --show-keys "$key" | awk -F: '$1=="fpr" && !seen++ {print $10}')
test -n "$fingerprint"
printf '%s\n' "$GPG_PRIVATE_KEY" | gpg --batch --import
printf '%s\n' "$PASSPHRASE" | gpg --batch --pinentry-mode loopback --passphrase-fd 0 \
  --local-user "$fingerprint" --output "$sums.sig" --detach-sign "$sums"
cp terraform-registry-manifest.json "dist/${prefix}_manifest.json"
bash scripts/verify-release.sh "$version" dist "$key"
