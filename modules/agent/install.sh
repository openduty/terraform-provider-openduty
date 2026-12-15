#!/usr/bin/env bash
# Send the installer and single-use credential over the authenticated SSH stream.
set -euo pipefail
IFS= read -r TOKEN
[[ $ACTION != install || -n $EXPECTED || $TOKEN =~ ^odenr_[0-9a-f]+$ ]] || exit 1
export -n TOKEN
remote=(ssh -o BatchMode=yes -o StrictHostKeyChecking=yes -- "$HOST")
manage() {
  {
    printf "set -euo pipefail\n"
    printf "action=%q\nowner=%q\nexpected=%q\nadopt=%q\nunit_hash=%q\n" "$ACTION" "$OWNER" "$EXPECTED" "$ADOPT" "$UNIT_HASH"
    printf "work=%q\nserver=%q\nlabels=%q\ndigest=%q\ntoken=%q\n" "$work" "$SERVER" "$LABELS_HASH" "$DIGEST" "$TOKEN"
    cat manage.sh
  } | "${remote[@]}" "sudo -n bash -s"
}
work=
if [[ $ACTION != install ]]; then manage; exit 0; fi
download=
cleanup() {
  if [[ -n $download ]]; then rm -rf -- "$download"; fi
  if [[ $work =~ ^/tmp/openduty\.[a-zA-Z0-9]+$ ]]; then "${remote[@]}" "rm -rf -- $work"; fi
}
trap cleanup EXIT

if [[ -n ${AGENT_VERSION:-} ]]; then
  [[ $AGENT_VERSION =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]] || exit 1
  target=$("${remote[@]}" 'uname -s -m')
  case "$target" in
    'Linux x86_64'|'Linux amd64') arch=amd64 ;;
    'Linux aarch64'|'Linux arm64') arch=arm64 ;;
    *) echo "Unsupported agent target: $target" >&2; exit 1 ;;
  esac

  download=$(mktemp -d)
  repo=https://github.com/openduty/openduty
  asset=openduty-agent_${AGENT_VERSION}_linux_${arch}
  BINARY=$download/$asset
  for suffix in '' .sigstore.json; do
    curl -q -fsSL --proto '=https' -o "$BINARY$suffix" "$repo/releases/download/$AGENT_VERSION/$asset$suffix"
    [[ -s $BINARY$suffix ]] || exit 1
  done
  cosign verify-blob --bundle "$BINARY.sigstore.json" \
    --certificate-identity "$repo/.github/workflows/release.yml@refs/tags/$AGENT_VERSION" \
    --certificate-oidc-issuer https://token.actions.githubusercontent.com "$BINARY" >&2
  # Carry the verified digest across SSH for the existing remote check.
  DIGEST=$(shasum -a 256 < "$BINARY")
  DIGEST=${DIGEST%% *}
fi
[[ $DIGEST =~ ^[0-9a-f]{64}$ ]] || exit 1
work=$("${remote[@]}" 'umask 077; mktemp -d /tmp/openduty.XXXXXXXXXX')
[[ $work =~ ^/tmp/openduty\.[a-zA-Z0-9]+$ ]] || exit 1
"${remote[@]}" "cat > $work/agent" < "$BINARY"
"${remote[@]}" "cat > $work/unit" < openduty-agent.service
manage
