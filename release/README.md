# Provider release guide

## Signing key custody

The [public signing key](signing-key.asc) for OpenDuty Terraform Provider
Release Signing is RSA 4096 and expires on 2028-12-14. Its full fingerprint is
`4725 88B9 2CB9 63DD 8826  AA11 B88E 0CE2 4EFE 298C`.

Use a dedicated passphrase-protected RSA signing key for this provider. Keep
the encrypted backup and revocation certificate outside the checkout with the
release maintainers. Store the passphrase separately. Restrict changes to
release workflows and tags to trusted maintainers. Never place private material
in issues, command arguments, release notes, logs or commits.

Export only the public key to `release/signing-key.asc`. Check the full
fingerprint with `gpg --show-keys --fingerprint release/signing-key.asc` against
the maintainer's record. Update the fingerprint here when rotating the key.
Set the repository Actions secrets `GPG_PRIVATE_KEY` (armored private key) and
`PASSPHRASE`. Run the Release workflow manually from the trusted default branch.
It signs a local snapshot, verifies it against the checked-in public key, then
installs it from a filesystem mirror. Manual runs cannot publish.

For rotation, create and back up a new key, register its public key with both
registries, review the new fingerprint and public key in Git, then update both
secrets and repeat the manual rehearsal. Keep previous public keys available
for historical verification. If a key is compromised, suspend publication,
remove the affected secrets, revoke the key, notify both registries and
publish the affected fingerprint and replacement instructions.

## Rehearse locally

Use GoReleaser 2.20.5, GnuPG, Python 3, OpenSSL and the desired CLIs.
Run in a disposable checkout because `--clean` replaces its dist directory.

```sh
goreleaser release --clean --snapshot --skip=publish
bash scripts/test-release-signing.sh 0.0.1
bash scripts/test-provider-install.sh terraform 0.0.1 dist
bash scripts/test-provider-install.sh tofu 0.0.1 dist
```

The snapshot version is only for local tests. The signing test generates
and removes a disposable key and signature. It checks missing credentials,
a wrong passphrase, a changed archive and a changed checksum file. Mirror
installs calculate local lock hashes. They do not test registry trust.

## Publish and verify

1. Confirm the [compatible server tag](https://github.com/openduty/openduty/issues/125).
   Replace the baseline commit in the CI matrix with that tag, retain main,
   and record the minimum server version in the README and release notes.
2. Run CI, `scripts/acceptance.sh --agent-vm` and the manual signing rehearsal.
   Check the versioned notes in `release/vX.Y.Z.md`. Tag the reviewed commit.
3. The tag workflow verifies the signature, archive contents, checksums and
   protocol manifest, then tests a local install before publishing the draft.
   To verify the published files from the same trusted checkout, download
   them to a new directory and run `bash scripts/verify-release.sh X.Y.Z DIRECTORY`.
4. Register the public key and provider in the
   [Terraform Registry](https://developer.hashicorp.com/terraform/registry/providers/publishing)
   and [OpenTofu Registry](https://opentofu.org/registry/). Confirm the version,
   all six platform packages and documentation on each listing.
5. Run both commands below without a mirror. Each creates a new directory,
   pins the version, initializes, validates the configuration, checks the
   lock entry and repeats initialization with a read-only lock file.

```sh
bash scripts/test-provider-install.sh terraform 0.1.0
bash scripts/test-provider-install.sh tofu 0.1.0
```

Check the signing key reported by each CLI against the published fingerprint.
Document the installation example and registry links after both checks pass.
