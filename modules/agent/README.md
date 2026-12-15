# Install one OpenDuty agent

Use this module for a dedicated Linux systemd host and an existing OpenDuty
server. The Terraform runner needs Terraform 1.10+, Bash, OpenSSH, a trusted
host key in known_hosts, and a verified Linux agent binary for the target CPU.
The SSH account needs noninteractive sudo. The host needs GNU coreutils,
useradd, and access to the server's TLS gRPC endpoint.

Follow the [release verification instructions](https://github.com/openduty/openduty/blob/main/guides/install.md)
and pin the verified SHA-256 digest. Configure the provider through
`OPENDUTY_URL` and `OPENDUTY_TOKEN` using an administrator account.
With this repository checked out beside your Terraform project, use the following configuration.

```hcl
terraform {
  required_providers {
    openduty = { source = "openduty/openduty" }
  }
}

provider "openduty" {}

variable "agent_sha256" { type = string }

module "agent" {
  source = "../terraform-provider-openduty/modules/agent"
  host   = "deploy@probe.example.com"
  server = "duty.example.com:9090"
  labels = { region = "eu" }
  binary = "${path.root}/openduty-agent_linux_amd64"
  sha256 = var.agent_sha256
}
```

With a development override, run `terraform get` to resolve the local module,
then `terraform plan` and `terraform apply`. The provider can mint a fresh
ten-minute token during planning and apply. Terraform keeps it out of saved
plans and state. The installer sends it via SSH stdin and deletes its temporary
file in /run after enrolment. Avoid SSH sessions that record stdin.

The module installs the agent under /usr/local/bin, enables the systemd unit,
and checks for an active service and a persisted identity. A changed checksum
upgrades the binary in place. The installer refuses unmanaged installations and
changes to the server or labels of an existing identity.

This module bootstraps the host. It does not poll for drift or remove software
on destroy. To retire a host, revoke the agent in OpenDuty, disable and stop
`openduty-agent`, and remove its unit, binary, /etc/openduty/agent.env,
/etc/openduty/terraform-agent and /var/lib/openduty-agent after confirming
you no longer need its identity. Then remove the module from your configuration.
