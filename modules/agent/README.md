# Install one OpenDuty agent

Use this module for a dedicated Linux systemd host and an existing OpenDuty
server. The Terraform runner needs Terraform 1.10+, Bash, OpenSSH, a trusted
host key in known_hosts, and one of the binary sources below.
The SSH account needs noninteractive sudo. The host needs Bash, GNU coreutils,
cmp, flock, Python 3, useradd, and access to the server's TLS gRPC endpoint.
Use a provider build containing the [agent resource](../../docs/resources/agent.md).

Configure the provider through
`OPENDUTY_URL` and `OPENDUTY_TOKEN` using an administrator account.
With this repository checked out beside your Terraform project, choose one installation method.

## Download a pinned release

Install curl, cosign and shasum on the runner. Set `agent_version` to an exact
OpenDuty release tag compatible with your server. The example targets the planned v0.1.0 release. Until the tag is available,
use the local binary option below. The provider has its own version.

```hcl
terraform {
  required_providers {
    openduty = { source = "openduty/openduty" }
  }
}

provider "openduty" {}

module "agent" {
  source        = "../terraform-provider-openduty/modules/agent"
  host          = "deploy@probe.example.com"
  server        = "duty.example.com:9090"
  labels        = { region = "eu" }
  agent_version = "v0.1.0"
}
```

On apply, the runner queries the SSH host for its OS and CPU, selects the
Linux amd64 or arm64 binary and downloads it and its Sigstore bundle from
GitHub. Cosign must verify the binary against the OpenDuty release workflow
for that exact tag and the GitHub Actions issuer before upload. The host checks
the SHA-256 digest before installation. Change the tag to upgrade. An unchanged
apply skips the download.

## Supply a local binary

For offline installation, omit `agent_version`. Follow the
[release verification instructions](https://github.com/openduty/openduty/blob/main/guides/install.md)
for the target CPU and pin the verified digest. Replace the `agent_version`
line in the module block with these inputs and declare
`variable "agent_sha256" { type = string }` in the root module.

```hcl
  binary = "${path.root}/openduty-agent_linux_amd64"
  sha256 = var.agent_sha256
```

## Apply and retire

With a development override, run `terraform get` to resolve the local module,
then `terraform plan` and `terraform apply`. Creation mints a ten-minute
enrolment token and sends it via SSH stdin. The installer deletes its
temporary file in /run on exit. Avoid SSH sessions that record stdin.
The module exposes `agent_id`. Neither the enrolment token nor the host's
session token enters the plan or state.

Refresh requires SSH and sudo. Terraform checks the binary and unit digests,
server configuration, identity, and whether systemd has enabled and started
the service. Apply repairs drift and upgrades in place. If installation fails,
correct the cause and retry with the same Terraform state. A missing identity,
changed host, server or labels requires replacement and revokes the old ID.
Keep the old host reachable until replacement finishes.

Destroy stops and disables the service, removes its unit, binary, environment
files, `/var/lib/openduty-agent/agent.json` and ownership marker, then revokes
the recorded UUID in OpenDuty. It leaves the system account, directories and
other files alone. Retry destroy if revocation fails. An already removed
installation still allows revocation. A conflicting marker or identity blocks
management, so check the SSH destination and state before proceeding.

## Migrate from the bootstrap module

Back up Terraform state and confirm the host's existing agent ID in OpenDuty.
Keep the same host, server and labels. Set `adopt_legacy = true` on the module
for the first apply. The plan retires the old `terraform_data.agent` record,
which had no uninstall action, and creates a deployment ID and managed agent.
Adoption requires the original matching `/etc/openduty/terraform-agent`
marker and an existing identity. Verify the output ID, remove the opt-in and
apply again. Future destroys remove the installation and revoke its identity.
