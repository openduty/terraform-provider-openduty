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
[[ -z ${TOKEN:-} ]] || exit 1
case "${!#}" in
  'uname -s -m') echo "$TARGET" ;;
  *mktemp*) touch "$TEST_WORK/staged"; echo /tmp/openduty.1234567890 ;;
  'cat > '*agent) cmp - "$TEST_WORK/binary" ;;
  'cat > '*unit) cmp - "$TEST_WORK/agent/openduty-agent.service" ;;
  'sudo -n bash -s')
    cat > "$TEST_WORK/request"
    bash -n "$TEST_WORK/request"
    cd "$TEST_WORK"
    if grep -qx action=inspect request; then
      if test -f absent; then echo absent; elif test -f drift; then echo drift; else echo healthy; fi
    elif grep -qx action=remove request; then
      touch removed
      echo removed
    else
      if test -f identity; then
        grep -Fxq "expected=$(cat identity)" request
        if grep -q odenr_ request; then exit 1; fi
      else
        grep -Eq '^token=odenr_[0-9a-f]+$' request
        echo "${TEST_AGENT_ID:?Run scripts/acceptance.sh with a disposable server}" > identity
      fi
      digest=$(shasum -a 256 < binary | cut -d' ' -f1)
      grep -Fxq "digest=$digest" request
      rm -f drift
      touch installed
      echo "$(cat identity) $digest"
    fi ;;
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
variable "tag" {
  type = string
  default = null
}
module "probe" {
  source = "./agent"
  host = "deploy@probe.example.com"
  server = "duty.example.com:9090"
  agent_version = var.tag
  binary = var.tag == null ? "./binary" : null
  sha256 = var.tag == null ? filesha256("./binary") : null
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
grep -Fq "$(cat identity)" terraform.tfstate
touch drift
terraform plan -out=repair
terraform show -json repair > repair.json
python3 -c 'import json
changes = [r["change"] for r in json.load(open("repair.json"))["resource_changes"] if r["type"]=="openduty_agent"]
assert len(changes)==1 and changes[0]["actions"]==["update"]
assert not changes[0]["before"]["healthy"] and changes[0]["after"]["healthy"]'
terraform apply repair
test ! -f drift
terraform plan -detailed-exitcode

# Exercise the download path without contacting GitHub or installing cosign.
cat > curl <<'CURL'
#!/usr/bin/env bash
set -eu
[[ -z ${TOKEN:-} ]] || exit 1
while [[ $1 != -o ]]; do shift; done
asset=openduty-agent_${TAG}_linux_${ARCH}
base=https://github.com/openduty/openduty/releases/download/$TAG/$asset
case "$3" in
  "$base") cp "$TEST_WORK/binary" "$2" ;;
  "$base.sigstore.json")
    [[ ${FAILURE:-} != missing ]] || exit 1
    shasum -a 256 < "$TEST_WORK/binary" > "$2"
    if [[ ${FAILURE:-} == tampered ]]; then echo changed >> "${2%.sigstore.json}"; fi ;;
  *) exit 1 ;;
esac
CURL
cat > cosign <<'COSIGN'
#!/usr/bin/env bash
set -eu
[[ -z ${TOKEN:-} && $1 == verify-blob && $2 == --bundle && $3 == "$8.sigstore.json" ]] || exit 1
[[ $4 == --certificate-identity && $5 == "https://github.com/openduty/openduty/.github/workflows/release.yml@refs/tags/$TAG" ]] || exit 1
[[ $6 == --certificate-oidc-issuer && $7 == https://token.actions.githubusercontent.com ]] || exit 1
shasum -a 256 < "$8" | cmp - "$3"
touch "$TEST_WORK/verified"
COSIGN
chmod +x curl cosign
for TAG in v1.0.0 v1.0.1; do
  export TAG TF_VAR_tag=$TAG
  if [[ $TAG == v1.0.0 ]]; then
    export TARGET='Linux x86_64' ARCH=amd64
  else
    export TARGET='Linux aarch64' ARCH=arm64
  fi
  echo "$TAG $ARCH" > binary
  rm -f installed verified
  terraform apply -auto-approve
  rm installed verified staged
  terraform apply -auto-approve
  [[ ! -e installed && ! -e verified && ! -e staged ]] || exit 1
  terraform plan -detailed-exitcode
done

touch absent
terraform plan -out=replace
terraform show -json replace > replace.json
python3 -c 'import json
changes = [r["change"] for r in json.load(open("replace.json"))["resource_changes"] if r["type"]=="openduty_agent"]
assert len(changes)==1 and changes[0]["actions"]==["delete","create"]'
terraform destroy -auto-approve
test -f removed
cd agent
export ACTION=install EXPECTED="" OWNER=test ADOPT=false UNIT_HASH=abc DIGEST=""
export HOST=probe TOKEN=odenr_1234 SERVER=duty.example.com:9090 LABELS_HASH=abc AGENT_VERSION=$TAG
for FAILURE in missing tampered unsupported; do
  export FAILURE
  if [[ $FAILURE == unsupported ]]; then export TARGET='Linux riscv64'; fi
  if bash install.sh <<< "$TOKEN"; then echo "Unexpected success: $FAILURE" >&2; exit 1; fi
  [[ ! -e ../staged && ! -e ../verified ]] || exit 1
done
