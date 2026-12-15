package provider

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"

	"github.com/hashicorp/terraform-plugin-framework/path"
	"github.com/hashicorp/terraform-plugin-framework/resource"
	"github.com/hashicorp/terraform-plugin-framework/resource/schema"
	"github.com/hashicorp/terraform-plugin-framework/resource/schema/booldefault"
	"github.com/hashicorp/terraform-plugin-framework/resource/schema/mapplanmodifier"
	"github.com/hashicorp/terraform-plugin-framework/resource/schema/planmodifier"
	"github.com/hashicorp/terraform-plugin-framework/resource/schema/stringplanmodifier"
	"github.com/hashicorp/terraform-plugin-framework/types"
	"github.com/openduty/terraform-provider-openduty/modules/agent"
)

type agentResource struct{ c *Client }

func newAgent() resource.Resource { return &agentResource{} }

type agentModel struct {
	ID      types.String `tfsdk:"id"`
	Owner   types.String `tfsdk:"deployment_id"`
	Host    types.String `tfsdk:"host"`
	Server  types.String `tfsdk:"server"`
	Labels  types.Map    `tfsdk:"labels"`
	Binary  types.String `tfsdk:"binary"`
	SHA     types.String `tfsdk:"sha256"`
	Version types.String `tfsdk:"agent_version"`
	Digest  types.String `tfsdk:"installed_sha256"`
	Healthy types.Bool   `tfsdk:"healthy"`
	Present types.Bool   `tfsdk:"identity_present"`
	Adopt   types.Bool   `tfsdk:"adopt_legacy"`
}

func (*agentResource) Metadata(_ context.Context, req resource.MetadataRequest, resp *resource.MetadataResponse) {
	resp.TypeName = req.ProviderTypeName + "_agent"
}
func (*agentResource) Schema(_ context.Context, _ resource.SchemaRequest, resp *resource.SchemaResponse) {
	replace := []planmodifier.String{stringplanmodifier.RequiresReplace()}
	resp.Schema = schema.Schema{Description: "Manages a dedicated Linux systemd agent over SSH. Destroy revokes the identity and removes the managed installation. Use modules/agent for deployment IDs and binary validation.", Attributes: map[string]schema.Attribute{
		"id":               schema.StringAttribute{Computed: true, Description: "Enrolled agent UUID."},
		"identity_present": schema.BoolAttribute{Computed: true, Description: "Whether the host retains the enrolled identity. Loss requires replacement."},
		"deployment_id":    schema.StringAttribute{Required: true, PlanModifiers: replace, Description: "Stable UUID unique to this deployment."},
		"host":             schema.StringAttribute{Required: true, PlanModifiers: replace, Description: "SSH alias or user@host with passwordless sudo."},
		"server":           schema.StringAttribute{Required: true, PlanModifiers: replace, Description: "TLS gRPC hostname:port."},
		"labels":           schema.MapAttribute{Required: true, PlanModifiers: []planmodifier.Map{mapplanmodifier.RequiresReplace()}, ElementType: types.StringType, Description: "Enrolment labels. Changes require replacement."},
		"binary":           schema.StringAttribute{Optional: true, Description: "Absolute path to the local Linux agent."},
		"sha256":           schema.StringAttribute{Optional: true, Description: "Pinned SHA-256 of the local binary."},
		"agent_version":    schema.StringAttribute{Optional: true, Description: "Exact release tag instead of binary and sha256."},
		"installed_sha256": schema.StringAttribute{Computed: true, Description: "Digest verified at installation."},
		"healthy":          schema.BoolAttribute{Optional: true, Computed: true, Default: booldefault.StaticBool(true), Description: "Leave true to repair drift."},
		"adopt_legacy":     schema.BoolAttribute{Optional: true, Computed: true, Default: booldefault.StaticBool(false), Description: "Adopt a matching legacy bootstrap installation during creation."},
	}}
}
func (r *agentResource) Configure(_ context.Context, req resource.ConfigureRequest, resp *resource.ConfigureResponse) {
	r.c = clientOf(req.ProviderData, &resp.Diagnostics)
}

var agentUUID = regexp.MustCompile("^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$")
var agentDigest = regexp.MustCompile("^[a-f0-9]{64}$")
var agentHost = regexp.MustCompile("^[a-zA-Z0-9_][a-zA-Z0-9_.@:-]*$")
var agentServer = regexp.MustCompile("^[a-zA-Z0-9_.-]+:[0-9]{1,5}$")

// Keep the old UUID in state until Delete has revoked it, even if the host is empty.
func (*agentResource) ModifyPlan(ctx context.Context, req resource.ModifyPlanRequest, resp *resource.ModifyPlanResponse) {
	if req.State.Raw.IsNull() || req.Plan.Raw.IsNull() {
		return
	}
	var old agentModel
	if resp.Diagnostics.Append(req.State.Get(ctx, &old)...); resp.Diagnostics.HasError() {
		return
	}
	if !old.Present.ValueBool() {
		resp.RequiresReplace = append(resp.RequiresReplace, path.Root("identity_present"))
	}
}

// Run only provider-embedded scripts. SSH output is a private protocol, never a diagnostic.
func (m agentModel) run(ctx context.Context, action, token string) (string, error) {
	var labels map[string]string
	if m.Labels.ElementsAs(ctx, &labels, false).HasError() {
		return "", fmt.Errorf("invalid labels")
	}
	b, _ := json.Marshal(labels)
	if !agentUUID.MatchString(m.Owner.ValueString()) || !agentHost.MatchString(m.Host.ValueString()) || !agentServer.MatchString(m.Server.ValueString()) {
		return "", fmt.Errorf("invalid deployment UUID, SSH host or server address")
	}
	dir, err := os.MkdirTemp("", "openduty-agent-*")
	if err != nil {
		return "", err
	}
	defer os.RemoveAll(dir)
	for name, data := range map[string][]byte{"manage.sh": []byte(agent.Manage), "openduty-agent.service": agent.Unit} {
		if err := os.WriteFile(filepath.Join(dir, name), data, 0600); err != nil {
			return "", err
		}
	}
	digest := m.Digest.ValueString()
	if action == "install" {
		digest = m.SHA.ValueString()
	}
	cmd := exec.CommandContext(ctx, "bash", "-c", agent.Install)
	cmd.Dir = dir
	cmd.Stdin = strings.NewReader(token + "\n")
	cmd.Env = append(os.Environ(),
		"ACTION="+action, "HOST="+m.Host.ValueString(), "SERVER="+m.Server.ValueString(),
		"OWNER="+m.Owner.ValueString(), "EXPECTED="+m.ID.ValueString(),
		fmt.Sprintf("ADOPT=%t", m.Adopt.ValueBool()), fmt.Sprintf("LABELS_HASH=%x", sha256.Sum256(b)),
		fmt.Sprintf("UNIT_HASH=%x", sha256.Sum256(agent.Unit)), "AGENT_VERSION="+m.Version.ValueString(),
		"BINARY="+m.Binary.ValueString(), "DIGEST="+digest,
		"OPENDUTY_TOKEN=", "OPENDUTY_PASSWORD=", "TOKEN=")
	out, err := cmd.Output()
	if err != nil {
		return "", fmt.Errorf("agent %s failed on %s. Check SSH, sudo, deployment ownership, identity and installation prerequisites", action, m.Host.ValueString())
	}
	return strings.TrimSpace(string(out)), nil
}

func (r *agentResource) install(ctx context.Context, m *agentModel) error {
	if !m.Healthy.ValueBool() {
		return fmt.Errorf("healthy must be true")
	}
	if m.Version.IsNull() {
		if !filepath.IsAbs(m.Binary.ValueString()) || !agentDigest.MatchString(m.SHA.ValueString()) {
			return fmt.Errorf("provide an absolute binary path and SHA-256")
		}
	} else if m.Version.ValueString() == "" || !m.Binary.IsNull() || !m.SHA.IsNull() {
		return fmt.Errorf("provide agent_version alone or binary and sha256")
	}
	var enrol struct {
		Token string `json:"enrolment_token"`
	}
	if m.ID.ValueString() == "" {
		var labels map[string]string
		if m.Labels.ElementsAs(ctx, &labels, false).HasError() {
			return fmt.Errorf("invalid labels")
		}
		if err := r.c.do(ctx, "POST", "/api/v1/agents/enrolments", map[string]any{"labels": labels, "ttl_minutes": 10}, &enrol); err != nil {
			return err
		}
	}
	result, err := m.run(ctx, "install", enrol.Token)
	if err != nil {
		return err
	}
	id, digest, _ := strings.Cut(result, " ")
	if !agentUUID.MatchString(id) || !agentDigest.MatchString(digest) || (m.ID.ValueString() != "" && id != m.ID.ValueString()) {
		return fmt.Errorf("unexpected agent identity or digest")
	}
	m.ID = types.StringValue(id)
	m.Present = types.BoolValue(true)
	m.Digest = types.StringValue(digest)
	return nil
}

func (r *agentResource) Create(ctx context.Context, req resource.CreateRequest, resp *resource.CreateResponse) {
	var m agentModel
	if resp.Diagnostics.Append(req.Plan.Get(ctx, &m)...); resp.Diagnostics.HasError() {
		return
	}
	if err := r.install(ctx, &m); err != nil {
		resp.Diagnostics.AddError("Could not install agent", err.Error())
		return
	}
	resp.Diagnostics.Append(resp.State.Set(ctx, &m)...)
}
func (r *agentResource) Update(ctx context.Context, req resource.UpdateRequest, resp *resource.UpdateResponse) {
	var m, old agentModel
	resp.Diagnostics.Append(req.State.Get(ctx, &old)...)
	resp.Diagnostics.Append(req.Plan.Get(ctx, &m)...)
	if resp.Diagnostics.HasError() {
		return
	}
	m.ID = old.ID
	if err := r.install(ctx, &m); err != nil {
		resp.Diagnostics.AddError("Could not update agent", err.Error())
		return
	}
	resp.Diagnostics.Append(resp.State.Set(ctx, &m)...)
}
func (r *agentResource) Read(ctx context.Context, req resource.ReadRequest, resp *resource.ReadResponse) {
	var m agentModel
	if resp.Diagnostics.Append(req.State.Get(ctx, &m)...); resp.Diagnostics.HasError() {
		return
	}
	status, err := m.run(ctx, "inspect", "")
	if err != nil {
		resp.Diagnostics.AddError("Could not inspect agent", err.Error())
		return
	}
	switch status {
	case "healthy", "drift", "absent":
		m.Healthy = types.BoolValue(status == "healthy")
		m.Present = types.BoolValue(status != "absent")
	default:
		resp.Diagnostics.AddError("Unexpected inspection result", "Check SSH and sudo configuration.")
		return
	}
	resp.Diagnostics.Append(resp.State.Set(ctx, &m)...)
}
func (r *agentResource) Delete(ctx context.Context, req resource.DeleteRequest, resp *resource.DeleteResponse) {
	var m agentModel
	if resp.Diagnostics.Append(req.State.Get(ctx, &m)...); resp.Diagnostics.HasError() {
		return
	}
	if !agentUUID.MatchString(m.ID.ValueString()) {
		resp.Diagnostics.AddError("Invalid agent ID", "Cannot revoke an invalid UUID.")
		return
	}
	status, err := m.run(ctx, "remove", "")
	if err != nil {
		resp.Diagnostics.AddError("Could not remove agent", err.Error())
		return
	}
	if status != "removed" && status != "absent" {
		resp.Diagnostics.AddError("Unexpected removal result", "Check SSH and sudo configuration.")
		return
	}
	err = r.c.do(ctx, "POST", "/api/v1/agents/"+m.ID.ValueString()+"/revoke", nil, nil)
	if err != nil && !IsNotFound(err) {
		resp.Diagnostics.AddError("Could not revoke agent", err.Error())
	}
}
