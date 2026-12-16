# openduty_celestia_check

Requires OpenDuty migration 0092 and protocol 8 agents. Select a service with an escalation policy. For mainnet signing, use the public consensus hex or celestiavalcons address.

```hcl
resource "openduty_celestia_check" "signing" {
  service_id     = openduty_service.s.id
  name           = "Celestia signing"
  kind           = "celestia_validator"
  target         = var.consensus_address
  config         = { missed_blocks = 5, min_signed_percent = 95 }
  agent_selector = { hosted = "true" }
}

resource "openduty_celestia_check" "sync" {
  service_id     = openduty_service.s.id
  name           = "Celestia consensus sync"
  kind           = "celestia_node"
  target         = "http://127.0.0.1:26657"
  config         = { max_lag = 15, max_age_seconds = 60 }
  agent_selector = { host = "validator" }
}
```

Use a private agent on the node for loopback. Both maps are required. Use `config = {}` for defaults. Optional `interval_seconds` and `timeout_seconds` default to 60 and 10. Import by check ID.
