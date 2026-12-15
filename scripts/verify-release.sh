#!/usr/bin/env bash
# Verify only against the public key distributed with this provider.
set -euo pipefail
version=${1:?Usage: verify-release.sh VERSION DIRECTORY [PUBLIC_KEY]}
dir=${2:?Missing release directory}
key=${3:-release/signing-key.asc}
prefix=terraform-provider-openduty_$version
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
gpg --batch --homedir "$scratch" --dearmor --output "$scratch/release.gpg" "$key"
cd "$dir"
gpgv --homedir "$scratch" --keyring "$scratch/release.gpg" "$prefix"_SHA256SUMS.sig "$prefix"_SHA256SUMS
python3 - "$prefix" <<'PY'
import hashlib
import json
from pathlib import Path
import sys
import zipfile

prefix = sys.argv[1]
manifest = prefix + "_manifest.json"
expected = {manifest}
for system in ("darwin", "linux", "windows"):
    for arch in ("amd64", "arm64"):
        expected.add(f"{prefix}_{system}_{arch}.zip")

for line in Path(prefix + "_SHA256SUMS").read_text().splitlines():
    digest, name = line.split()
    if name not in expected:
        sys.exit(f"Unexpected or duplicate entry: {name}")
    expected.remove(name)
    if hashlib.sha256(Path(name).read_bytes()).hexdigest() != digest:
        sys.exit(f"Checksum mismatch: {name}")
    if name == manifest:
        if json.loads(Path(name).read_text()) != {"version": 1, "metadata": {"protocol_versions": ["6.0"]}}:
            sys.exit("Unexpected Terraform registry manifest")
    else:
        binary = prefix.replace("openduty_", "openduty_v")
        if "_windows_" in name:
            binary += ".exe"
        with zipfile.ZipFile(name) as archive:
            if archive.namelist() != [binary] or archive.testzip() is not None:
                sys.exit(f"Invalid provider archive: {name}")
if expected:
    sys.exit(f"Unsigned files: {sorted(expected)}")
print("Verified all six provider archives and the protocol manifest")
PY
