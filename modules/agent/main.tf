terraform {
  required_version = ">= 1.10"
  required_providers {
    openduty = { source = "openduty/openduty" }
  }
}

variable "host" {
  type        = string
  description = "SSH destination with a trusted host key and passwordless sudo."
  validation {
    condition     = can(regex("^[a-zA-Z0-9_][a-zA-Z0-9_.@:-]*$", var.host))
    error_message = "Use an SSH host alias or user@host."
  }
}

variable "server" {
  type        = string
  description = "TLS gRPC endpoint, for example duty.example.com:9090."
  validation {
    condition     = can(regex("^[a-zA-Z0-9_.-]+:[0-9]{1,5}$", var.server))
    error_message = "Use hostname:port."
  }
}

variable "agent_version" {
  type        = string
  default     = null
  description = "Exact OpenDuty release tag to download and verify on the runner."
  validation {
    condition     = var.agent_version == null || can(regex("^v[0-9]+[.][0-9]+[.][0-9]+(-[0-9A-Za-z.-]+)?$", var.agent_version))
    error_message = "Pin an OpenDuty release tag such as v0.1.0."
  }
}

variable "binary" {
  default     = null
  type        = string
  description = "Path to a verified openduty-agent Linux binary on the Terraform runner."
}

variable "sha256" {
  default     = null
  type        = string
  description = "Expected SHA-256 digest of the binary."
}

variable "labels" {
  type    = map(string)
  default = {}
}

variable "adopt_legacy" {
  type        = bool
  default     = false
  description = "Take ownership of an existing installation from the bootstrap module."
}

# Keep ownership stable across repairs and retries, even if enrolment fails.
resource "terraform_data" "deployment" {}

resource "openduty_agent" "site" {
  deployment_id = terraform_data.deployment.id
  host          = var.host
  server        = var.server
  labels        = var.labels
  binary        = var.binary == null ? null : abspath(var.binary)
  sha256        = var.sha256
  agent_version = var.agent_version
  adopt_legacy  = var.adopt_legacy

  lifecycle {
    precondition {
      condition = var.agent_version == null ? (
        var.sha256 != null && try(filesha256(var.binary), null) == var.sha256
      ) : (var.binary == null && var.sha256 == null)
      error_message = "Provide either agent_version alone or a readable binary with its matching SHA-256 digest."
    }
  }
}

output "agent_id" {
  value = openduty_agent.site.id
}
