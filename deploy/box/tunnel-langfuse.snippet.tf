# =============================================================================
# Cloudflare edge for Langfuse — MERGE these blocks into shared-infra's
# terraform/cloudflare-tunnel.tf (shared-infra owns the box's tunnel + Access).
# Mirrors the existing `odoo_erp` Access-gated self_hosted app. After editing:
#   cd shared-infra/terraform && terraform apply
#   terraform output langfuse_app_aud   # → add to ACCESS_AUD_TAGS (shared-infra .env.prod)
# =============================================================================

# 1) Tunnel ingress — ADD this ingress_rule INSIDE the existing
#    cloudflare_zero_trust_tunnel_cloudflared_config.box `config {}` block,
#    BEFORE the catch-all `http_status:404` rule:
#
#   ingress_rule {
#     hostname = "langfuse.${var.email_domain}"   # single-level → Universal SSL *.kanmegne.com
#     service  = "http://traefik:80"
#   }

# 2) DNS — ADD this entry to the `local.tunnel_hostnames` map:
#
#   langfuse = "langfuse"

# 3) Access app + owner-only policy (append as new resources) ------------------
resource "cloudflare_zero_trust_access_application" "langfuse" {
  account_id                = var.cloudflare_account_id
  name                      = "Langfuse (self-host)"
  domain                    = "langfuse.${var.email_domain}"
  type                      = "self_hosted"
  session_duration          = "24h"
  allowed_idps              = var.enable_authentik_idp ? [cloudflare_zero_trust_access_identity_provider.authentik[0].id] : []
  auto_redirect_to_identity = false
}

resource "cloudflare_zero_trust_access_policy" "langfuse_allow" {
  account_id     = var.cloudflare_account_id
  application_id = cloudflare_zero_trust_access_application.langfuse.id
  name           = "allow owner (email)"
  precedence     = 1
  decision       = "allow"
  include {
    email = [var.alert_email]   # same owner identity used by the Odoo/admin apps
  }
}

output "langfuse_app_aud" {
  description = "AUD of the Langfuse Access app — add to ACCESS_AUD_TAGS so the access-verifier accepts it."
  value       = cloudflare_zero_trust_access_application.langfuse.aud
}
