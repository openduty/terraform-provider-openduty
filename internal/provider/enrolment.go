package provider

import (
	"context"

	"github.com/hashicorp/terraform-plugin-framework/ephemeral"
	"github.com/hashicorp/terraform-plugin-framework/ephemeral/schema"
	"github.com/hashicorp/terraform-plugin-framework/path"
	"github.com/hashicorp/terraform-plugin-framework/types"
)

type enrolment struct{ c *Client }

func (*openduty) EphemeralResources(context.Context) []func() ephemeral.EphemeralResource {
	return []func() ephemeral.EphemeralResource{func() ephemeral.EphemeralResource { return &enrolment{} }}
}

func (*enrolment) Metadata(_ context.Context, req ephemeral.MetadataRequest, resp *ephemeral.MetadataResponse) {
	resp.TypeName = req.ProviderTypeName + "_agent_enrolment"
}

func (*enrolment) Schema(_ context.Context, _ ephemeral.SchemaRequest, resp *ephemeral.SchemaResponse) {
	resp.Schema = schema.Schema{
		Description: "Creates a single-use OpenDuty agent enrolment token valid for ten minutes. Terraform 1.10 or later keeps ephemeral values out of plans and state.",
		Attributes: map[string]schema.Attribute{
			"labels": schema.MapAttribute{Optional: true, ElementType: types.StringType, Description: "Labels assigned by the server when this agent enrols."},
			"token":  schema.StringAttribute{Computed: true, Sensitive: true, Description: "Pass to one agent on its first start as OPENDUTY_ENROL_TOKEN."},
		},
	}
}

func (e *enrolment) Configure(_ context.Context, req ephemeral.ConfigureRequest, resp *ephemeral.ConfigureResponse) {
	e.c = clientOf(req.ProviderData, &resp.Diagnostics)
}

func (e *enrolment) Open(ctx context.Context, req ephemeral.OpenRequest, resp *ephemeral.OpenResponse) {
	var labels map[string]string
	resp.Diagnostics.Append(req.Config.GetAttribute(ctx, path.Root("labels"), &labels)...)
	if resp.Diagnostics.HasError() {
		return
	}
	var out struct {
		Token string `json:"enrolment_token"`
	}
	if err := e.c.do(ctx, "POST", "/api/v1/agents/enrolments", map[string]any{"labels": labels, "ttl_minutes": 10}, &out); err != nil {
		resp.Diagnostics.AddError("Could not enrol agent", err.Error())
		return
	}
	if out.Token == "" {
		resp.Diagnostics.AddError("Missing enrolment token", "OpenDuty returned an empty token.")
		return
	}
	resp.Diagnostics.Append(resp.Result.SetAttribute(ctx, path.Root("token"), out.Token)...)
}
