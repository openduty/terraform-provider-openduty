#!/usr/bin/env bash
# Called by scripts/acceptance.sh --agent-vm with a disposable local server.
set -euo pipefail
trap 'echo "VM test failed at line $LINENO" >&2' ERR
umask 077
work=${1:?Use scripts/acceptance.sh --agent-vm}
db=$2 grpc=$3 source_dir=$4
repo=$PWD
export LIMA_HOME
LIMA_HOME=$(mktemp -d /tmp/odvm.XXXXXXXX)
tls=""
cleanup() {
  set +e
  if [[ -n $tls ]]; then kill "$tls"; wait "$tls"; fi
  if [[ -d $LIMA_HOME/probe ]]; then
    limactl delete -f probe || { echo "Check Lima cleanup in $LIMA_HOME" >&2; exit 1; }
  fi
  rm -rf "$LIMA_HOME"
}
trap cleanup EXIT
trap 'exit 1' INT TERM
for tool in limactl cosign terraform openssl ssh shasum; do command -v "$tool" >/dev/null; done
go build -o "$work/terraform-provider-openduty" .
cp -R modules/agent "$work/agent"
cd "$work"
echo "Starting isolated Ubuntu VM"
limactl start -y --name=probe --plain --memory=1 --cpus=2 --set='.ssh.loadDotSSHPubKeys=false' template:ubuntu-24.04
export REAL_SSH
REAL_SSH=$(command -v ssh)
cat > ssh <<'SSH'
#!/usr/bin/env bash
exec "$REAL_SSH" -F "$LIMA_HOME/probe/ssh.config" "$@"
SSH
chmod +x ssh
export PATH="$work:$PATH"
remote() { ssh -o StrictHostKeyChecking=yes lima-probe "$@"; }
sql() { echo "$1" | $PG_ADMIN_CMD -d "$db" -At; }

# Only the guest trusts this test certificate. Both host listeners bind loopback.
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=host.lima.internal \
  -addext subjectAltName=DNS:host.lima.internal -keyout server.key -out server.crt 2>openssl.log
remote 'sudo -n tee /usr/local/share/ca-certificates/openduty.crt >/dev/null && sudo -n update-ca-certificates' < server.crt
python3 "$repo/scripts/agent-tls.py" "$grpc" >tls.port 2>tls.log &
tls=$!
for _ in {1..50}; do test -s tls.port && break; sleep .1; done
test -s tls.port
export TF_VAR_endpoint
TF_VAR_endpoint="host.lima.internal:$(cat tls.port)"
case $(remote uname -m) in
  aarch64) arch=arm64 ;;
  x86_64) arch=amd64 ;;
  *) exit 1 ;;
esac
(cd "$source_dir" && GOOS=linux GOARCH=$arch CGO_ENABLED=0 go build \
  -ldflags "-X github.com/openduty/openduty/internal/version.Version=vm-upgrade" \
  -o "$work/upgrade" ./cmd/openduty-agent)
export TF_CLI_CONFIG_FILE="$work/terraform.rc"
cat > terraform.rc <<CONFIG
provider_installation {
  dev_overrides { "openduty/openduty" = "$work" }
  direct {}
}
CONFIG
cat > main.tf <<'TF'
terraform {
  required_providers {
    openduty = { source = "openduty/openduty" }
  }
}
provider "openduty" {}
variable "endpoint" { type = string }
variable "upgrade" { type = bool }
module "probe" {
  source        = "./agent"
  host          = "lima-probe"
  labels        = { site = "vm-test" }
  server        = var.endpoint
  agent_version = var.upgrade ? null : "v0.1.0"
  binary        = var.upgrade ? "./upgrade" : null
  sha256        = var.upgrade ? filesha256("./upgrade") : null
}
output "agent_id" { value = module.probe.agent_id }
TF
export TF_VAR_upgrade=false
tf() { terraform "$@" >>terraform.log 2>&1; }
save_plan() {
  local name=$1
  shift
  tf plan -input=false -out="$name.plan" "$@"
  terraform show -json "$name.plan" >"$name.json"
}
check_host() {
  remote 'systemctl is-enabled --quiet openduty-agent && systemctl is-active --quiet openduty-agent &&
    sudo -n test ! -e /run/openduty-agent-enrol.env'
  test "$(terraform output -raw agent_id)" = "$id"
  tf plan -detailed-exitcode
}
# The server rotates the session on every authenticated connection.
connection() {
  sql "SELECT md5(session_hash) FROM agent WHERE id='$id' AND state='active'
       AND labels='{\"site\":\"vm-test\"}'::jsonb AND prev_session_hash IS NOT NULL;"
}
connected() {
  local current
  for _ in {1..90}; do
    current=$(connection)
    if [[ -n $current && $current != "${1:-}" ]]; then return; fi
    sleep 1
  done
  echo "Timed out waiting for authenticated agent connection" >&2
  exit 1
}
check_secrets() {
  # Include the compressed plan entries, state backups and both boot journals.
  python3 - <<'PY'
import os
from pathlib import Path
from zipfile import ZipFile

def check(name, data):
    for secret in (b"odenr_", b"odses_", os.environ["OPENDUTY_PASSWORD"].encode()):
        if secret in data:
            raise SystemExit(f"Credential found in {name}")

for pattern in ("*.json", "*.log", "terraform.tfstate*"):
    for path in Path(".").glob(pattern):
        check(path, path.read_bytes())
for path in Path(".").glob("*.plan"):
    with ZipFile(path) as plan:
        for entry in plan.namelist():
            check(f"{path}/{entry}", plan.read(entry))
PY
}
echo "Installing signed release and checking TLS enrolment"
tf get
save_plan install
tf apply install.plan
id=$(terraform output -raw agent_id)
[[ $id =~ ^[0-9a-f-]{36}$ ]] || exit 1
connected
check_host
check_secrets
echo "Restarting VM and checking persistence"
boot=$(remote cat /proc/sys/kernel/random/boot_id)
previous=$(connection)
remote 'sudo -n journalctl -u openduty-agent --no-pager' >before-reboot.log
PATH=${PATH#*:} limactl restart probe
test "$(remote cat /proc/sys/kernel/random/boot_id)" != "$boot"
connected "$previous"
check_host
echo "Upgrading in place"
previous=$(connection)
export TF_VAR_upgrade=true
save_plan upgrade
tf apply upgrade.plan
connected "$previous"
check_host
test "$(remote /usr/local/bin/openduty-agent --version)" = vm-upgrade
echo "Repairing stopped service, missing binary and changed configuration"
remote 'sudo -n systemctl stop openduty-agent && sudo -n rm /usr/local/bin/openduty-agent &&
  sudo -n truncate -s 0 /etc/openduty/agent.env'
previous=$(connection)
save_plan repair
python3 -c 'import json
changes = [r["change"] for r in json.load(open("repair.json"))["resource_changes"] if r["type"]=="openduty_agent"]
assert len(changes)==1 and changes[0]["actions"]==["update"] and not changes[0]["before"]["healthy"]'
tf apply repair.plan
connected "$previous"
check_host
test "$(sql 'SELECT count(*) FROM agent;')" = 1
echo "Replacing a lost identity and checking the old ID is revoked"
remote 'sudo -n systemctl stop openduty-agent && sudo -n rm /var/lib/openduty-agent/agent.json'
old_id=$id
save_plan replace
python3 -c 'import json
changes = [r["change"] for r in json.load(open("replace.json"))["resource_changes"] if r["type"]=="openduty_agent"]
assert len(changes)==1 and changes[0]["actions"]==["delete","create"]'
tf apply replace.plan
id=$(terraform output -raw agent_id)
[[ $id =~ ^[0-9a-f-]{36}$ && $id != "$old_id" ]] || exit 1
test "$(sql "SELECT state FROM agent WHERE id='$old_id';")" = revoked
connected
check_host
echo "Destroying installation and checking revocation"
save_plan destroy -destroy
tf apply destroy.plan
test "$(sql "SELECT state FROM agent WHERE id='$id';")" = revoked
remote 'sudo -n journalctl -u openduty-agent --no-pager' >after-reboot.log
# shellcheck disable=SC2016 # Expand the path on the guest.
remote 'if systemctl is-active --quiet openduty-agent || systemctl is-enabled --quiet openduty-agent; then exit 1; fi
  for f in /usr/local/bin/openduty-agent /etc/systemd/system/openduty-agent.service /etc/openduty/{agent.env,terraform-agent} /var/lib/openduty-agent/agent.json /run/openduty-agent-enrol.env; do
    sudo -n test ! -e "$f" || exit 1
  done'
check_secrets
echo "Agent VM lifecycle passed"
