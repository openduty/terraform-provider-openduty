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

variable "binary" {
  type        = string
  description = "Path to a verified openduty-agent Linux binary on the Terraform runner."
}

variable "sha256" {
  type        = string
  description = "Expected SHA-256 digest of the binary."
}

variable "labels" {
  type    = map(string)
  default = {}
}

ephemeral "openduty_agent_enrolment" "site" {
  labels = var.labels
}

resource "terraform_data" "agent" {
  triggers_replace = {
    host   = var.host
    server = var.server
    labels = var.labels
    sha256 = var.sha256
    unit   = filesha256("${path.module}/openduty-agent.service")
    script = filesha256("${path.module}/install.sh")
  }

  lifecycle {
    precondition {
      condition     = filesha256(var.binary) == var.sha256
      error_message = "Agent binary checksum mismatch."
    }
  }

  provisioner "local-exec" {
    command     = "bash install.sh"
    working_dir = path.module
    environment = {
      HOST        = var.host
      SERVER      = var.server
      LABELS_HASH = sha256(jsonencode(var.labels))
      BINARY      = abspath(var.binary)
      DIGEST      = var.sha256
      TOKEN       = ephemeral.openduty_agent_enrolment.site.token
    }
  }
}
