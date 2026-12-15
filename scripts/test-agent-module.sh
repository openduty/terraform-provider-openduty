#!/usr/bin/env bash
# Real Terraform and enrolment API. Stub the SSH boundary so no host is modified.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$root"
go build -o "$tmp/terraform-provider-openduty" .
cp -R modules/agent "$tmp/agent"
cd "$tmp"
export TF_CLI_CONFIG_FILE="$tmp/terraform.rc" PATH="$tmp:$PATH" TEST_WORK="$tmp"
cat > terraform.rc <<CONFIG
provider_installation {
  dev_overrides { "openduty/openduty" = "$tmp" }
  direct {}
}
CONFIG
cat > ssh <<'SSH'
#!/usr/bin/env bash
set -eu
[[ -z ${TOKEN:-} ]]
case "${!#}" in
  *mktemp*) echo /tmp/openduty.1234567890 ;;
  'cat > '*agent) cmp - "$TEST_WORK/binary" ;;
  'cat > '*unit) cmp - "$TEST_WORK/agent/openduty-agent.service" ;;
  'sudo -n bash -s')
    cat > "$TEST_WORK/request"
    bash -n "$TEST_WORK/request"
    grep -Eq '^token=odenr_[0-9a-f]+$' "$TEST_WORK/request"
    touch "$TEST_WORK/installed" ;;
  'rm -rf -- '*) ;;
  *) exit 1 ;;
esac
SSH
chmod +x ssh
echo fixture > binary
cat > main.tf <<'TF'
terraform {
  required_providers {
    openduty = { source = "openduty/openduty" }
  }
}
provider "openduty" {}
module "probe" {
  source = "./agent"
  host = "deploy@probe.example.com"
  server = "duty.example.com:9090"
  binary = "./binary"
  sha256 = filesha256("./binary")
}
TF
terraform get
terraform validate
terraform plan -out=plan
terraform apply plan
test -f installed
terraform show -json plan > plan.json
if grep -q 'odenr_' plan.json terraform.tfstate; then
  echo "Unexpected enrolment credential in plan or state" >&2
  exit 1
fi
terraform plan -detailed-exitcode
