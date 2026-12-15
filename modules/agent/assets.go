// Package agent holds the scripts shipped with the provider.
package agent

import _ "embed"

//go:embed install.sh
var Install string

//go:embed manage.sh
var Manage string

//go:embed openduty-agent.service
var Unit []byte
