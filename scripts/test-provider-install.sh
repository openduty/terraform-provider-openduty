#!/usr/bin/env bash
# With a directory, install from verified release archives. Otherwise use the public registry.
set -euo pipefail
cli=${1:?Usage: test-provider-install.sh terraform|tofu VERSION [DIRECTORY]}
version=${2:?Missing provider version}
case "$cli" in
  terraform) registry=registry.terraform.io ;;
  tofu) registry=registry.opentofu.org ;;
  *) exit 1 ;;
esac
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
unset TF_DATA_DIR TF_PLUGIN_CACHE_DIR TF_CLI_ARGS TF_CLI_ARGS_init TF_CLI_ARGS_validate
export TF_CLI_CONFIG_FILE="$work/cli.tfrc"
export OPENTOFU_ENFORCE_GPG_VALIDATION=true
cp -R modules/agent "$work/agent"
if [[ -n ${3:-} ]]; then
  mirror="$work/mirror/$registry/openduty/openduty"
  mkdir -p "$mirror"
  cp "$3"/terraform-provider-openduty_"$version"_*.zip "$mirror/"
  printf 'provider_installation {\n  filesystem_mirror { path = "%s/mirror" }\n}\n' "$work" > "$TF_CLI_CONFIG_FILE"
else
  printf 'provider_installation {\n  direct {}\n}\n' > "$TF_CLI_CONFIG_FILE"
fi
cd "$work"
cat > main.tf <<TF
terraform {
  required_providers {
    openduty = {
      source  = "openduty/openduty"
      version = "= $version"
    }
  }
}
provider "openduty" {}
module "probe" {
  source        = "./agent"
  host          = "deploy@probe.example.com"
  server        = "duty.example.com:9090"
  agent_version = "v0.1.0"
}
TF
"$cli" init -input=false -no-color
"$cli" validate -no-color
grep -Fq "provider \"$registry/openduty/openduty\"" .terraform.lock.hcl
grep -Fq "version     = \"$version\"" .terraform.lock.hcl
grep -Eq '"h1:[^"]+"' .terraform.lock.hcl
"$cli" init -input=false -no-color -lockfile=readonly
