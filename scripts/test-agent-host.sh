#!/usr/bin/env bash
# Run the actual root script only in a disposable container with a fake systemctl.
set -euo pipefail
cd "$(dirname "$0")/.."
docker run --rm -i -v "$PWD/modules/agent:/module:ro" python:3-slim bash -eu <<'CONTAINER'
cat >/usr/local/bin/systemctl <<'STUB'
#!/bin/bash
set -eu
case "$1" in
  cat) test -f /etc/systemd/system/openduty-agent.service ;;
  daemon-reload) ;;
  enable) touch /enabled ;;
  restart)
    test ! -f /fail || exit 1
    mkdir -p /var/lib/openduty-agent
    if [[ ! -s /var/lib/openduty-agent/agent.json ]]; then
      test -s /run/openduty-agent-enrol.env
      echo '{"agent_id":"00000000-0000-0000-0000-000000000001","session_token":"private"}' >/var/lib/openduty-agent/agent.json
    else
      test ! -e /run/openduty-agent-enrol.env
    fi
    touch /active ;;
  is-active) test -f /active ;;
  is-enabled) test -f /enabled ;;
  disable) test "$2" = --now; rm -f /active /enabled ;;
  *) exit 1 ;;
esac
STUB
chmod +x /usr/local/bin/systemctl
export work=/tmp/stage server=duty.example.com:9090 labels=abc owner=one adopt=false expected='' token=odenr_1234
mkdir "$work"
echo fixture > "$work/agent"
cp /module/openduty-agent.service "$work/unit"
digest=$(sha256sum "$work/agent" | cut -d' ' -f1)
unit_hash=$(sha256sum "$work/unit" | cut -d' ' -f1)
export digest unit_hash
run() { action=$1 bash /module/manage.sh; }
id=00000000-0000-0000-0000-000000000001
binary=/usr/local/bin/openduty-agent
state=/var/lib/openduty-agent/agent.json
marker=/etc/openduty/terraform-agent
touch "$binary"
if run install; then exit 1; fi
test -f "$binary"
rm "$binary"
touch /fail
if run install; then exit 1; fi
test ! -e /run/openduty-agent-enrol.env
rm /fail
test "$(run install)" = "$id $digest"
expected=$id
token=''
test "$(run inspect)" = healthy
for file in "$binary" /etc/openduty/agent.env /active /enabled /etc/systemd/system/openduty-agent.service; do
  rm "$file"
  test "$(run inspect)" = drift
  test "$(run install)" = "$id $digest"
  test "$(run inspect)" = healthy
done
echo changed >/etc/openduty/agent.env
test "$(run inspect)" = drift
owner=other
if run remove || run install; then exit 1; fi
test -f "$state"
echo "$server $labels" > "$marker"
if run install; then exit 1; fi
adopt=true
test "$(run install)" = "$id $digest"
touch /var/lib/openduty-agent/unrelated
expected=00000000-0000-0000-0000-000000000002
if run remove; then exit 1; fi
expected=$id
rm "$state"
test "$(run inspect)" = absent
if run install; then exit 1; fi
echo "{\"agent_id\":\"$id\"}" > "$state"
test "$(run remove)" = removed
test "$(run remove)" = absent
test -f /var/lib/openduty-agent/unrelated
for file in "$state" "$binary" "$marker" /active /enabled /etc/openduty/agent.env /etc/systemd/system/openduty-agent.service; do
  test ! -e "$file"
done
CONTAINER
