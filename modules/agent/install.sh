#!/usr/bin/env bash
# Send the installer and single-use credential over the authenticated SSH stream.
set -euo pipefail
[[ $TOKEN =~ ^odenr_[0-9a-f]+$ && $DIGEST =~ ^[0-9a-f]{64}$ ]]
export -n TOKEN
remote=(ssh -o BatchMode=yes -o StrictHostKeyChecking=yes -- "$HOST")
work=$("${remote[@]}" 'umask 077; mktemp -d /tmp/openduty.XXXXXXXXXX')
[[ $work =~ ^/tmp/openduty\.[a-zA-Z0-9]+$ ]]
trap '"${remote[@]}" "rm -rf -- $work"' EXIT
"${remote[@]}" "cat > $work/agent" < "$BINARY"
"${remote[@]}" "cat > $work/unit" < openduty-agent.service
{
  printf 'set -euo pipefail\nwork=%q\nserver=%q\nlabels=%q\ndigest=%q\ntoken=%q\n' "$work" "$SERVER" "$LABELS_HASH" "$DIGEST" "$TOKEN"
  cat <<'INSTALL'
umask 077
state=/var/lib/openduty-agent/agent.json
marker=/etc/openduty/terraform-agent
unit=/etc/systemd/system/openduty-agent.service
if [[ -f $marker ]]; then
  [[ $(cat "$marker") == "$server $labels" ]] || {
    echo 'Server or labels changed. Revoke and retire the existing identity before re-enrolment.' >&2
    exit 1
  }
elif [[ -e $state || -e /etc/openduty/agent.env || -e /usr/local/bin/openduty-agent ]] || systemctl cat openduty-agent.service >/dev/null 2>&1; then
  echo 'Refusing to overwrite an unmanaged agent.' >&2
  exit 1
fi
printf '%s  %s\n' "$digest" "$work/agent" | sha256sum -c -
getent passwd openduty-agent >/dev/null || useradd --system --user-group --home-dir /var/lib/openduty-agent --shell /usr/sbin/nologin openduty-agent
mkdir -p /etc/openduty
printf '%s %s\n' "$server" "$labels" > "$marker"
install -m 0755 "$work/agent" /usr/local/bin/openduty-agent.new
mv -f /usr/local/bin/openduty-agent.new /usr/local/bin/openduty-agent
install -m 0644 "$work/unit" "$unit"
printf 'OPENDUTY_SERVER=%s\n' "$server" > /etc/openduty/agent.env
trap 'rm -f /run/openduty-agent-enrol.env' EXIT
if [[ ! -s $state ]]; then
  printf 'OPENDUTY_ENROL_TOKEN=%s\n' "$token" > /run/openduty-agent-enrol.env
fi
systemctl daemon-reload
systemctl enable openduty-agent
systemctl restart openduty-agent
for ((i=0;i<60;i++)); do
  if [[ -s $state ]] && systemctl is-active --quiet openduty-agent; then exit 0; fi
  sleep 1
done
echo 'Agent failed to enrol. Check the TLS endpoint and service journal.' >&2
exit 1
INSTALL
} | "${remote[@]}" 'sudo -n bash -s'
