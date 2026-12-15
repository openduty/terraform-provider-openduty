#!/usr/bin/env bash
# install.sh supplies the variables over stdin before this script runs as root.
# shellcheck disable=SC2154
set -euo pipefail
umask 077
state=/var/lib/openduty-agent/agent.json
marker=/etc/openduty/terraform-agent
unit=/etc/systemd/system/openduty-agent.service
binary=/usr/local/bin/openduty-agent
config=/etc/openduty/agent.env
service=openduty-agent.service
exec 9>/run/openduty-terraform.lock
flock -x 9
for file in "$state" "$marker" "$unit" "$binary" "$config" /run/openduty-agent-enrol.env; do
  if [[ -L $file || ( -e $file && ! -f $file ) ]]; then exit 1; fi
done

identity() {
  python3 -c 'import json,sys,uuid
with open(sys.argv[1]) as f:
    print(uuid.UUID(json.load(f)["agent_id"]))' "$state"
}

if [[ -f $marker ]]; then
  recorded=$(cat "$marker")
  if [[ $recorded != "$owner $server $labels" ]]; then
    [[ $action == install && $adopt == true && $recorded == "$server $labels" && -s $state ]] || exit 1
  fi
elif [[ -e $state || -e $config || -e $binary || -e $unit ]] || systemctl cat "$service" >/dev/null 2>&1; then
  exit 1
elif [[ $action != install ]]; then
  echo absent
  exit 0
fi

if [[ -s $state ]]; then
  current=$(identity)
  [[ -z $expected || $current == "$expected" ]] || exit 1
elif [[ $action == install && -n $expected ]]; then
  # Never silently enrol a second identity during repair.
  exit 1
fi

case "$action" in
  inspect)
    if [[ ! -s $state ]]; then
      echo absent
    elif [[ -x $binary && -f $unit && -f $config ]] &&
       printf '%s  %s\n' "$digest" "$binary" "$unit_hash" "$unit" | sha256sum --check --status &&
       printf 'OPENDUTY_SERVER=%s\n' "$server" | cmp -s - "$config" &&
       systemctl is-enabled --quiet "$service" && systemctl is-active --quiet "$service"; then
      echo healthy
    else
      echo drift
    fi
    exit 0 ;;
  remove)
    if [[ -f $unit ]] || systemctl is-active --quiet "$service" || systemctl is-enabled --quiet "$service"; then
      systemctl disable --now "$service" >&2
    fi
    rm -f -- "$unit" "$binary" "$config" "$state" /run/openduty-agent-enrol.env
    systemctl daemon-reload
    rm -f -- "$marker"
    echo removed
    exit 0 ;;
  install) ;;
  *) exit 1 ;;
esac

printf '%s  %s\n' "$digest" "$work/agent" "$unit_hash" "$work/unit" | sha256sum --check --status
getent passwd openduty-agent >/dev/null || useradd --system --user-group --home-dir /var/lib/openduty-agent --shell /usr/sbin/nologin openduty-agent
mkdir -p /etc/openduty
printf '%s %s %s\n' "$owner" "$server" "$labels" > "$marker"
tmp=$(mktemp /usr/local/bin/openduty-agent.XXXXXXXXXX)
trap 'rm -f -- "$tmp" /run/openduty-agent-enrol.env' EXIT
install -m 0755 "$work/agent" "$tmp"
mv -f "$tmp" "$binary"
install -m 0644 "$work/unit" "$unit"
printf 'OPENDUTY_SERVER=%s\n' "$server" > "$config"
if [[ ! -s $state ]]; then
  printf 'OPENDUTY_ENROL_TOKEN=%s\n' "$token" > /run/openduty-agent-enrol.env
fi
systemctl daemon-reload
systemctl enable "$service" >&2
systemctl restart "$service"
for ((i=0;i<60;i++)); do
  if [[ -s $state ]] && systemctl is-active --quiet "$service"; then
    id=$(identity)
    [[ -z $expected || $id == "$expected" ]] || exit 1
    printf '%s %s\n' "$id" "$digest"
    exit 0
  fi
  sleep 1
done
exit 1
