# Identical in both lab roots (#4612). Names and values are those of the
# roots before the consolidation; consumers read them unchanged.

output "issuer" {
  description = "config.authOidcIssuer / AUTH_OIDC_ISSUER / ZITADEL_ISSUER / oidc_discovery_url / claims login --issuer."
  value       = local.issuer
}

output "org_id" {
  description = "Organization that owns projects, apps and users (Vault: the <orgId> in the bound_claims pointers)."
  value       = module.users.org_id
}

output "user_ids" {
  description = "User name => ZITADEL user ID."
  value       = module.users.user_ids
}

output "project_id" {
  description = "ID of the sthings-portal project."
  value       = module.portal.project_id
}

output "client_ids" {
  description = "Portal / oidc_apps name => client ID (config.authOidcClientId, STHINGS_PORTAL_OIDC_CLIENT_ID)."
  value       = module.portal.client_ids
  sensitive   = true

  precondition {
    condition     = length(setintersection(keys(var.portals), keys(var.oidc_apps))) == 0
    error_message = "oidc_apps and portals share a name; app names are the keys of client_ids / client_secrets."
  }
}

output "client_secrets" {
  description = "Portal / oidc_apps name => client secret (key oidc-client-secret of the portal's auth Secret)."
  value       = module.portal.client_secrets
  sensitive   = true
}

output "backstage_project_id" {
  description = "ID of the sthings-backstage project (zitadelProjectRoles option projectId)."
  value       = module.backstage.project_id
}

output "backstage_client_ids" {
  description = "Backstage name => ZITADEL_CLIENT_ID."
  value       = { for name in keys(var.backstages) : name => module.backstage.client_ids[name] }
  sensitive   = true

  precondition {
    condition     = length(distinct(local.backstage_app_names)) == length(local.backstage_app_names)
    error_message = "backstages, claim_machinery_portals and claim_machinery_cli_app_name share a name; they are apps of the same project."
  }
}

output "backstage_client_secrets" {
  description = "Backstage name => ZITADEL_CLIENT_SECRET."
  value       = { for name in keys(var.backstages) : name => module.backstage.client_secrets[name] }
  sensitive   = true
}

output "claim_machinery_audience" {
  description = "AUTH_OIDC_AUDIENCE of claim-machinery-api (the sthings-backstage project ID)."
  value       = module.backstage.project_id
}

output "claim_machinery_token_url" {
  description = "CLAIM_API_OIDC_TOKEN_URL."
  value       = "${local.issuer}/oauth/v2/token"
}

output "claim_machinery_scope" {
  description = "CLAIM_API_OIDC_SCOPE: puts the project into aud and the roles into the token (claims login adds offline_access)."
  value       = "openid profile urn:zitadel:iam:org:project:id:${module.backstage.project_id}:aud urn:zitadel:iam:org:projects:roles"
}

output "claim_machinery_cli_client_id" {
  description = "claims login --client-id (public client)."
  value       = module.backstage.client_ids[var.claim_machinery_cli_app_name]
  sensitive   = true
}

output "claim_machinery_client_ids" {
  description = "Machine user => CLAIM_API_OIDC_CLIENT_ID."
  value       = module.backstage.machine_client_ids
  sensitive   = true
}

output "claim_machinery_client_secrets" {
  description = "Machine user => CLAIM_API_OIDC_CLIENT_SECRET."
  value       = module.backstage.machine_client_secrets
  sensitive   = true
}

output "claim_machinery_portal_client_ids" {
  description = "Portal app (sthings-backstage project) => STHINGS_PORTAL_OIDC_CLIENT_ID."
  value       = { for name in keys(var.claim_machinery_portals) : name => module.backstage.client_ids[name] }
  sensitive   = true
}

output "claim_machinery_portal_client_secrets" {
  description = "Portal app (sthings-backstage project) => oidc-client-secret of the portal's auth Secret."
  value       = { for name in keys(var.claim_machinery_portals) : name => module.backstage.client_secrets[name] }
  sensitive   = true
}

output "vault_project_id" {
  description = "ID of the vault project (#4605); null without var.vaults."
  value       = one(module.vault[*].project_id)
}

output "vault_client_ids" {
  description = "Vault name => oidc_client_id (vault-vsphere terraform: TF_VAR_oidc_client_id)."
  value       = length(module.vault) > 0 ? module.vault[0].client_ids : {}
  sensitive   = true
}

output "vault_client_secrets" {
  description = "Vault name => oidc_client_secret (vault-vsphere terraform: TF_VAR_oidc_client_secret)."
  value       = length(module.vault) > 0 ? module.vault[0].client_secrets : {}
  sensitive   = true
}

output "argocd_project_id" {
  description = "ID of the argocd project (#4596); null without var.argocds."
  value       = one(module.argocd[*].project_id)
}

output "argocd_client_ids" {
  description = "Argo CD / Kargo / Argo Workflows name => client ID (ARGO_CD_OIDC_CLIENT_ID of the argo-cd-oidc component; Argo Workflows: client-id of argo-workflows-sso)."
  value       = length(module.argocd) > 0 ? module.argocd[0].client_ids : {}
  sensitive   = true
}

output "argocd_client_secrets" {
  description = "Argo CD / Kargo / Argo Workflows name => client secret (Kargo: empty, public client) (Argo CD: key clientSecret of the Secret argocd-oidc-zitadel in the argocd namespace; Argo Workflows: client-secret of argo-workflows-sso)."
  value       = length(module.argocd) > 0 ? module.argocd[0].client_secrets : {}
  sensitive   = true
}

output "argocd_roles_claim" {
  description = "The ID token claim with the flat argocd role list (argocd-rbac-cm scopes)."
  value       = local.argocd_roles_claim
}

output "grafana_project_id" {
  description = "ID of the grafana project (#4697); null without var.grafanas. Goes into Grafana's scope urn:zitadel:iam:org:project:id:<id>:aud."
  value       = one(module.grafana[*].project_id)
}

output "grafana_client_ids" {
  description = "Grafana name => client ID (auth.generic_oauth client_id)."
  value       = length(module.grafana) > 0 ? module.grafana[0].client_ids : {}
  sensitive   = true
}

output "grafana_client_secrets" {
  description = "Grafana name => client secret (key GF_AUTH_GENERIC_OAUTH_CLIENT_SECRET of the Secret grafana-oidc-zitadel in the monitoring namespace)."
  value       = length(module.grafana) > 0 ? module.grafana[0].client_secrets : {}
  sensitive   = true
}

output "kubernetes_project_id" {
  description = "ID of the kubernetes project (#4879)."
  value       = module.kubernetes.project_id
}

output "kubernetes_client_id" {
  description = "Client ID of the lab's kubernetes app: the audience in every RKE2 cluster's authentication config and kubelogin's --oidc-client-id. Public (no secret)."
  value       = nonsensitive(module.kubernetes.client_ids[var.kubernetes_app_name])
}

output "kubernetes_headlamp_client_id" {
  description = "Client ID of the lab-wide Headlamp app (#4879): the second audience in every RKE2 cluster's authentication config and Headlamp's OIDC client ID. null without var.kubernetes_headlamps."
  value       = length(var.kubernetes_headlamps) > 0 ? nonsensitive(module.kubernetes.client_ids[var.kubernetes_headlamp_app_name]) : null
}

output "kubernetes_headlamp_client_secret" {
  description = "Client secret of the lab-wide Headlamp app (#4879), for every Headlamp of the lab. null without var.kubernetes_headlamps."
  value       = length(var.kubernetes_headlamps) > 0 ? module.kubernetes.client_secrets[var.kubernetes_headlamp_app_name] : null
  sensitive   = true
}

# The instance's token lifetimes as read before this run's changes (#4981):
# compare them with the plan of zitadel_default_oidc_settings.this.
output "oidc_settings_live" {
  value = {
    id_token_lifetime             = data.zitadel_default_oidc_settings.live.id_token_lifetime
    access_token_lifetime         = data.zitadel_default_oidc_settings.live.access_token_lifetime
    refresh_token_idle_expiration = data.zitadel_default_oidc_settings.live.refresh_token_idle_expiration
    refresh_token_expiration      = data.zitadel_default_oidc_settings.live.refresh_token_expiration
  }
}

output "kubernetes_oauth2_proxy_client_ids" {
  description = "Cluster => client ID of its oauth2-proxy app (#5023): `client-id` of the cluster's oauth2-proxy Secret."
  value       = { for cluster in keys(var.kubernetes_oauth2_proxies) : cluster => nonsensitive(module.kubernetes.client_ids["oauth2-proxy-${cluster}"]) }
}

output "kubernetes_oauth2_proxy_client_secrets" {
  description = "Cluster => client secret of its oauth2-proxy app (#5023): `client-secret` of the cluster's oauth2-proxy Secret."
  value       = { for cluster in keys(var.kubernetes_oauth2_proxies) : cluster => module.kubernetes.client_secrets["oauth2-proxy-${cluster}"] }
  sensitive   = true
}

output "minio_project_id" {
  description = "ID of the minio project (#5023); null without var.minios."
  value       = one(module.minio[*].project_id)
}

output "minio_client_ids" {
  description = "MinIO console name => client ID (`client-id` of the Secret minio-oidc-zitadel in the minio namespace)."
  value       = length(module.minio) > 0 ? module.minio[0].client_ids : {}
  sensitive   = true
}

output "minio_client_secrets" {
  description = "MinIO console name => client secret (`client-secret` of the Secret minio-oidc-zitadel in the minio namespace)."
  value       = length(module.minio) > 0 ? module.minio[0].client_secrets : {}
  sensitive   = true
}

output "minio_policy_claim" {
  description = "Name of the list claim with the user's MinIO policies (MINIO_OIDC_CLAIM of flux's minio-oidc)."
  value       = local.minio_policy_claim
}

output "harbor_project_id" {
  description = "ID of the harbor project (#5023); null without var.harbors."
  value       = one(module.harbor[*].project_id)
}

output "harbor_client_ids" {
  description = "Harbor name => client ID (oidc_client_id in overrides.json of the Secret harbor-oidc-zitadel)."
  value       = length(module.harbor) > 0 ? module.harbor[0].client_ids : {}
  sensitive   = true
}

output "harbor_client_secrets" {
  description = "Harbor name => client secret (oidc_client_secret in overrides.json of the Secret harbor-oidc-zitadel)."
  value       = length(module.harbor) > 0 ? module.harbor[0].client_secrets : {}
  sensitive   = true
}

output "rancher_project_id" {
  description = "ID of the rancher project (#5023); null without var.ranchers."
  value       = one(module.rancher[*].project_id)
}

output "rancher_client_ids" {
  description = "Rancher name => client ID (TF_VAR_oidc_client_id of the rancher-oidc root)."
  value       = length(module.rancher) > 0 ? module.rancher[0].client_ids : {}
  sensitive   = true
}

output "rancher_client_secrets" {
  description = "Rancher name => client secret (TF_VAR_oidc_client_secret of the rancher-oidc root)."
  value       = length(module.rancher) > 0 ? module.rancher[0].client_secrets : {}
  sensitive   = true
}

output "rancher_groups_claim" {
  description = "Name of the list claim with the user's rancher roles (groups_field of Rancher's genericoidc)."
  value       = local.rancher_groups_claim
}

output "harbor_groups_claim" {
  description = "Name of the list claim with the user's harbor roles (oidc_groups_claim of Harbor)."
  value       = local.harbor_groups_claim
}
