package provider

import (
	"context"

	"encoding/json"
	"fmt"
	"github.com/hashicorp/terraform-plugin-framework/resource/schema/mapplanmodifier"

	"github.com/hashicorp/terraform-plugin-framework-validators/stringvalidator"
	"github.com/hashicorp/terraform-plugin-framework/path"
	"github.com/hashicorp/terraform-plugin-framework/resource"
	"github.com/hashicorp/terraform-plugin-framework/resource/schema"
	"github.com/hashicorp/terraform-plugin-framework/resource/schema/booldefault"
	"github.com/hashicorp/terraform-plugin-framework/resource/schema/int64default"
	"github.com/hashicorp/terraform-plugin-framework/resource/schema/planmodifier"
	"github.com/hashicorp/terraform-plugin-framework/resource/schema/stringplanmodifier"
	"github.com/hashicorp/terraform-plugin-framework/schema/validator"
	"github.com/hashicorp/terraform-plugin-framework/types"
)

type celestiaResource struct{ c *Client }

func newCelestiaCheck() resource.Resource { return &celestiaResource{} }

type celestiaModel struct {
	ID              types.String `tfsdk:"id"`
	ServiceID       types.String `tfsdk:"service_id"`
	Name            types.String `tfsdk:"name"`
	Target          types.String `tfsdk:"target"`
	IntervalSeconds types.Int64  `tfsdk:"interval_seconds"`
	TimeoutSeconds  types.Int64  `tfsdk:"timeout_seconds"`
	Kind            types.String `tfsdk:"kind"`
	Config          types.Map    `tfsdk:"config"`
	Selector        types.Map    `tfsdk:"agent_selector"`
	Enabled         types.Bool   `tfsdk:"enabled"`
}

func (r *celestiaResource) Metadata(_ context.Context, req resource.MetadataRequest, resp *resource.MetadataResponse) {
	resp.TypeName = req.ProviderTypeName + "_celestia_check"
}

func (r *celestiaResource) Schema(_ context.Context, _ resource.SchemaRequest, resp *resource.SchemaResponse) {
	resp.Schema = schema.Schema{
		Description: "A Celestia mainnet validator or consensus node check. Requires agent protocol 8.",
		Attributes: map[string]schema.Attribute{
			"id": schema.StringAttribute{Computed: true, PlanModifiers: []planmodifier.String{stringplanmodifier.UseStateForUnknown()}},
			"service_id": schema.StringAttribute{Required: true, Description: "Service the check belongs to. Changing it replaces the check.",
				PlanModifiers: []planmodifier.String{stringplanmodifier.RequiresReplace()}},
			"name": schema.StringAttribute{Required: true},
			"target": schema.StringAttribute{Required: true, Description: "A consensus address or RPC origin without credentials. Changing it replaces the check (the server keeps the address fixed, so its history stays with one address).",
				PlanModifiers: []planmodifier.String{stringplanmodifier.RequiresReplace()}},
			"interval_seconds": schema.Int64Attribute{Optional: true, Computed: true, Default: int64default.StaticInt64(60), Description: "Seconds between runs. At least 10."},
			"timeout_seconds":  schema.Int64Attribute{Optional: true, Computed: true, Default: int64default.StaticInt64(10), Description: "Must be below the interval."},
			"kind":             schema.StringAttribute{Required: true, Validators: []validator.String{stringvalidator.OneOf("celestia_validator", "celestia_node")}, PlanModifiers: []planmodifier.String{stringplanmodifier.RequiresReplace()}},
			"config":           schema.MapAttribute{Required: true, ElementType: types.Int64Type, Description: "Numeric thresholds. Use {} for defaults."},
			"agent_selector":   schema.MapAttribute{Required: true, ElementType: types.StringType, PlanModifiers: []planmodifier.Map{mapplanmodifier.RequiresReplace()}, Description: "Agent labels or hosted location selector."},
			"enabled":          schema.BoolAttribute{Optional: true, Computed: true, Default: booldefault.StaticBool(true), Description: "A disabled check does not run."},
		},
	}
}

func (r *celestiaResource) Configure(_ context.Context, req resource.ConfigureRequest, resp *resource.ConfigureResponse) {
	r.c = clientOf(req.ProviderData, &resp.Diagnostics)
}

func (r *celestiaResource) Create(ctx context.Context, req resource.CreateRequest, resp *resource.CreateResponse) {
	var m celestiaModel
	if resp.Diagnostics.Append(req.Plan.Get(ctx, &m)...); resp.Diagnostics.HasError() {
		return
	}
	var config map[string]int64
	var selector map[string]string
	resp.Diagnostics.Append(m.Config.ElementsAs(ctx, &config, false)...)
	resp.Diagnostics.Append(m.Selector.ElementsAs(ctx, &selector, false)...)
	if resp.Diagnostics.HasError() {
		return
	}
	in := map[string]any{"service_id": m.ServiceID.ValueString(), "name": m.Name.ValueString(), "kind": m.Kind.ValueString(), "agent_selector": selector, "target": m.Target.ValueString(),
		"interval_seconds": m.IntervalSeconds.ValueInt64(), "timeout_seconds": m.TimeoutSeconds.ValueInt64(), "config": config}
	var out struct{ ID string }
	if err := r.c.do(ctx, "POST", "/api/v1/checks", in, &out); err != nil {
		resp.Diagnostics.AddError("Could not create the check", err.Error())
		return
	}
	m.ID = types.StringValue(out.ID)
	if !m.Enabled.ValueBool() {
		if err := r.c.do(ctx, "PATCH", "/api/v1/checks/"+out.ID, map[string]any{"enabled": false}, nil); err != nil {
			// Keep the check that now exists in state, so the next apply does not create a second one.
			resp.Diagnostics.Append(resp.State.Set(ctx, m)...)
			resp.Diagnostics.AddError("The check was created but could not be disabled", err.Error())
			return
		}
	}
	resp.Diagnostics.Append(resp.State.Set(ctx, m)...)
}

func (r *celestiaResource) Read(ctx context.Context, req resource.ReadRequest, resp *resource.ReadResponse) {
	var m celestiaModel
	if resp.Diagnostics.Append(req.State.Get(ctx, &m)...); resp.Diagnostics.HasError() {
		return
	}
	var l struct {
		C []struct {
			ID, Name, Kind, Target string
			ServiceID              string            `json:"service_id"`
			Interval               int64             `json:"interval_seconds"`
			Timeout                int64             `json:"timeout_seconds"`
			Enabled                bool              `json:"enabled"`
			Config                 json.RawMessage   `json:"config"`
			Selector               map[string]string `json:"agent_selector"`
		} `json:"checks"`
	}
	if err := r.c.do(ctx, "GET", "/api/v1/checks", nil, &l); err != nil {
		resp.Diagnostics.AddError("Could not read checks", err.Error())
		return
	}
	for _, c := range l.C {
		if c.ID != m.ID.ValueString() {
			continue
		}
		if c.Kind != "celestia_node" && c.Kind != "celestia_validator" {
			resp.Diagnostics.AddError("Not a Celestia check", fmt.Sprintf("Found kind %s", c.Kind))
			return
		}
		m.Kind = types.StringValue(c.Kind)
		var limits map[string]int64
		if err := json.Unmarshal(c.Config, &limits); err != nil {
			resp.Diagnostics.AddError("Invalid Celestia limits", err.Error())
			return
		}
		cfg, d := types.MapValueFrom(ctx, types.Int64Type, limits)
		resp.Diagnostics.Append(d...)
		sel, d := types.MapValueFrom(ctx, types.StringType, c.Selector)
		resp.Diagnostics.Append(d...)
		if resp.Diagnostics.HasError() {
			return
		}
		m.Config, m.Selector = cfg, sel
		m.ServiceID, m.Name, m.Target = types.StringValue(c.ServiceID), types.StringValue(c.Name), types.StringValue(c.Target)
		m.IntervalSeconds, m.TimeoutSeconds, m.Enabled = types.Int64Value(c.Interval), types.Int64Value(c.Timeout), types.BoolValue(c.Enabled)
		resp.Diagnostics.Append(resp.State.Set(ctx, m)...)
		return
	}
	resp.State.RemoveResource(ctx)
}

func (r *celestiaResource) Update(ctx context.Context, req resource.UpdateRequest, resp *resource.UpdateResponse) {
	var m, st celestiaModel
	resp.Diagnostics.Append(req.Plan.Get(ctx, &m)...)
	resp.Diagnostics.Append(req.State.Get(ctx, &st)...)
	if resp.Diagnostics.HasError() {
		return
	}
	m.ID = st.ID
	var config map[string]int64
	resp.Diagnostics.Append(m.Config.ElementsAs(ctx, &config, false)...)
	if resp.Diagnostics.HasError() {
		return
	}
	// config replaces the whole set of options, which is what lets an option be removed again. Credentials are
	// left alone: the server keeps them unless secrets or clear_secrets is sent.
	in := map[string]any{"name": m.Name.ValueString(), "interval_seconds": m.IntervalSeconds.ValueInt64(), "timeout_seconds": m.TimeoutSeconds.ValueInt64(),
		"config": config, "enabled": m.Enabled.ValueBool()}
	if err := r.c.do(ctx, "PATCH", "/api/v1/checks/"+m.ID.ValueString(), in, nil); err != nil {
		resp.Diagnostics.AddError("Could not update the check", err.Error())
		return
	}
	resp.Diagnostics.Append(resp.State.Set(ctx, m)...)
}

func (r *celestiaResource) Delete(ctx context.Context, req resource.DeleteRequest, resp *resource.DeleteResponse) {
	var m celestiaModel
	if resp.Diagnostics.Append(req.State.Get(ctx, &m)...); resp.Diagnostics.HasError() {
		return
	}
	if err := r.c.do(ctx, "DELETE", "/api/v1/checks/"+m.ID.ValueString(), nil, nil); err != nil && !IsNotFound(err) {
		resp.Diagnostics.AddError("Could not delete the check", err.Error())
	}
}

func (r *celestiaResource) ImportState(ctx context.Context, req resource.ImportStateRequest, resp *resource.ImportStateResponse) {
	resp.Diagnostics.Append(resp.State.SetAttribute(ctx, path.Root("id"), req.ID)...)
}
