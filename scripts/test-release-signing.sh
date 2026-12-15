#!/usr/bin/env bash
# Exercise signing with a disposable key. Run after a non-publishing build.
set -euo pipefail
version=${1:?Missing build version}
export GNUPGHOME
GNUPGHOME=$(mktemp -d)
sums=dist/terraform-provider-openduty_${version}_SHA256SUMS
test ! -e "$sums.sig"
cleanup() {
  gpgconf --kill gpg-agent || true
  rm -rf "$GNUPGHOME"
  rm -f "$sums.sig"
}
trap cleanup EXIT
pass=$(openssl rand -hex 32)
printf '%s\n' "$pass" | gpg --batch --pinentry-mode loopback --passphrase-fd 0 \
  --quick-generate-key 'Provider signing test <test@example.invalid>' rsa3072 sign 1d
gpg --armor --export > "$GNUPGHOME/test.asc"
private=$(printf '%s\n' "$pass" | gpg --batch --pinentry-mode loopback --passphrase-fd 0 --armor --export-secret-keys)
sign() { bash scripts/sign-release.sh "$version" "$GNUPGHOME/test.asc"; }
if GPG_PRIVATE_KEY="" PASSPHRASE="$pass" sign; then exit 1; fi
if GPG_PRIVATE_KEY="$private" PASSPHRASE="" sign; then exit 1; fi
if GPG_PRIVATE_KEY="$private" PASSPHRASE=wrong sign; then exit 1; fi
GPG_PRIVATE_KEY="$private" PASSPHRASE="$pass" sign
bad="$GNUPGHOME/bad"
mkdir "$bad"
cp "$sums" "$sums.sig" "$bad/"
prefix=terraform-provider-openduty_${version}
for file in dist/"$prefix"_*.zip dist/"$prefix"_manifest.json; do
  ln -s "$PWD/$file" "$bad/"
done
reject() {
  if bash scripts/verify-release.sh "$version" "$bad" "$GNUPGHOME/test.asc"; then exit 1; fi
}
archive=${prefix}_darwin_amd64.zip
rm "$bad/$archive"
echo tampered > "$bad/$archive"
reject
echo modified >> "$bad/${sums##*/}"
reject
echo 'Signing checks passed'
