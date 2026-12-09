# Identical in both lab roots (stuttgart-things#4612):
#   LabDA clusters/labda/vsphere/sthings-infra/zitadel-config
#   LabUL clusters/labul/vsphere/infra-sthings/zitadel-portal-config
# main.tf, variables.tf and outputs.tf are the same files; what
# differs per lab is only in lab.auto.tfvars, users.auto.tfvars,
# backend.tf (where the state lives), the lab's CA (<lab>-root-ca.pem), the
# pipeline's key (zitadel-key.sops.json) and state access (state-access.yaml).
# Keep them in sync: a diff of the two directories must show only those files
# and the README.

provider "zitadel" {
  domain = var.zitadel_domain
  # Intentionally omit `port`: passing 443 explicitly makes the provider
  # expect issuer "https://<domain>:443" while ZITADEL's discovery doc
  # reports "https://<domain>" (no port) → "issuer does not match".
  # No `insecure` either: it means plain http, not "skip TLS verify". The
  # Vault PKI CA comes in through SSL_CERT_FILE on the dev VM (README) or the
  # Dagger module's --ca-certs in the pipeline (#5047).
  #
  # The key of the machine user `terraform`: exactly one of the two
  # (variables.tf). The FILE on the dev VM (TF_VAR_zitadel_jwt_profile_file),
  # its CONTENT in the pipeline (zitadel-key.sops.json, decrypted into the
  # module's secret terraform.tfvars.json).
  jwt_profile_file = var.zitadel_jwt_profile_file
  jwt_profile_json = var.zitadel_jwt_profile_json
}

locals {
  issuer = "https://${var.zitadel_domain}"

  # Base URLs without a trailing slash, so "<url>/auth/callback" has one.
  portals                 = { for name, url in var.portals : name => trimsuffix(url, "/") }
  backstages              = { for name, url in var.backstages : name => trimsuffix(url, "/") }
  claim_machinery_portals = { for name, url in var.claim_machinery_portals : name => trimsuffix(url, "/") }
  vaults                  = { for name, url in var.vaults : name => trimsuffix(url, "/") }

  # sthings-portal as an OIDC client: code flow, basic auth, groups (roles)
  # and preferred_username read from the ID token (the module defaults).
  portal_apps = {
    for name, url in local.portals : name => {
      redirect_uris             = ["${url}/auth/callback"]
      post_logout_redirect_uris = ["${url}/auth/login"]
    }
  }

  # Clients that are not portals, e.g. Headlamp: the same settings, the
  # redirect URIs as given. Roles and email in the ID token: a kube-apiserver
  # behind Headlamp maps username (email) and groups (roles) from it alone.
  other_apps = {
    for name, app in var.oidc_apps : name => {
      redirect_uris             = app.redirect_uris
      post_logout_redirect_uris = app.post_logout_redirect_uris
    }
  }

  # Backstage's OIDC provider: code flow + refresh, roles and
  # preferred_username in the ID token, where the zitadelProjectRoles
  # resolver reads them (sthings-backstage docs/zitadel.md).
  backstage_apps = {
    for name, url in local.backstages : name => {
      redirect_uris               = ["${url}/api/auth/oidc/handler/frame"]
      post_logout_redirect_uris   = ["${url}/"]
      grant_types                 = ["OIDC_GRANT_TYPE_AUTHORIZATION_CODE", "OIDC_GRANT_TYPE_REFRESH_TOKEN"]
      # JWT access tokens (#927 phase 6a): Backstage orders through
      # machinery-order-service with the user's access token (scaffolder
      # field/action machinery-order, sthings-backstage docs/machinery-order.md),
      # and the service -- like claim-machinery-api -- verifies JWTs only.
      # The sign-in ID token is unchanged.
      access_token_type           = "OIDC_TOKEN_TYPE_JWT"
      access_token_role_assertion = true
    }
  }

  # claims CLI login (`claims login`, device authorization flow, claims#98).
  # Public client (no secret), JWT access tokens: claim-machinery-api only
  # verifies JWTs. The loopback redirect is unused by the device flow, but
  # the provider requires one, and it is the only kind ZITADEL allows for
  # native apps.
  claims_cli_app = {
    (var.claim_machinery_cli_app_name) = {
      redirect_uris               = ["http://127.0.0.1/callback"]
      app_type                    = "OIDC_APP_TYPE_NATIVE"
      auth_method_type            = "OIDC_AUTH_METHOD_TYPE_NONE"
      grant_types                 = ["OIDC_GRANT_TYPE_DEVICE_CODE", "OIDC_GRANT_TYPE_REFRESH_TOKEN"]
      access_token_type           = "OIDC_TOKEN_TYPE_JWT"
      access_token_role_assertion = true
    }
  }

  # sthings-portals in front of claim-machinery-api: the portal client
  # settings, but in the sthings-backstage project (see module "backstage").
  claim_machinery_portal_apps = {
    for name, url in local.claim_machinery_portals : name => {
      redirect_uris             = ["${url}/auth/callback"]
      post_logout_redirect_uris = ["${url}/auth/login"]
    }
  }

  # Vault's OIDC auth method reads roles (bound_claims) and
  # preferred_username (user_claim) from the ID token. Only the UI callback:
  # the CLI's http://localhost:8250 would need dev_mode.
  vault_apps = {
    for name, url in local.vaults : name => {
      redirect_uris               = ["${url}/ui/vault/auth/oidc/oidc/callback"]
      post_logout_redirect_uris   = ["${url}/ui/"]
      access_token_role_assertion = true
    }
  }

  # Argo CD's OIDC login (#4595, #4596): argocd-server runs the code flow
  # (confidential client, basic auth) and reads the groups from the ID token.
  # UI only: `argocd login --sso` redirects to http://localhost:8085, which
  # would need dev_mode -- log in in the UI and use `argocd account
  # generate-token` / the session for CLI work.
  argocds = { for name, url in var.argocds : name => trimsuffix(url, "/") }
  argocd_apps = merge({
    for name, url in local.argocds : name => {
      redirect_uris             = ["${url}/auth/callback"]
      post_logout_redirect_uris = ["${url}/"]
    }
  }, local.kargo_apps, local.argo_workflows_apps)

  # Kargo's OIDC login (#4859) in the SAME project: whoever may run Argo CD
  # may run Kargo, and Kargo maps the same list claim (argocd_roles):
  # argocd-admin -> admin, argocd-reader -> viewer (flux kargo-oidc). The UI
  # runs the code flow with PKCE in the browser: a public user agent client,
  # no secret.
  #
  # `kargo login --sso` (#5240) gets its own NATIVE client <name>-cli: the
  # CLI redirects to http://localhost:<port>/auth/callback, and ZITADEL takes
  # an http localhost redirect only from a native client (a user agent client
  # would need dev_mode). The port is pinned (`--port 18080`) so the redirect
  # matches exactly. Same project, so the same argocd_roles claim and the same
  # admin/viewer mapping; Kargo's api.oidc.cliClientID (flux kargo-oidc,
  # KARGO_OIDC_CLI_CLIENT_ID) makes the API accept its tokens. The client ID
  # (no secret) goes to Vault <cluster>/kargo-oidc, key cli_client_id.
  kargos = { for name, url in var.kargos : name => trimsuffix(url, "/") }
  kargo_apps = merge({
    for name, url in local.kargos : name => {
      redirect_uris             = ["${url}/login"]
      post_logout_redirect_uris = ["${url}/"]
      app_type                  = "OIDC_APP_TYPE_USER_AGENT"
      auth_method_type          = "OIDC_AUTH_METHOD_TYPE_NONE"
    }
    }, {
    for name, url in local.kargos : "${name}-cli" => {
      redirect_uris    = ["http://localhost:${var.kargo_cli_callback_port}/auth/callback"]
      app_type         = "OIDC_APP_TYPE_NATIVE"
      auth_method_type = "OIDC_AUTH_METHOD_TYPE_NONE"
      grant_types      = ["OIDC_GRANT_TYPE_AUTHORIZATION_CODE", "OIDC_GRANT_TYPE_REFRESH_TOKEN"]
    }
  })

  # Argo Workflows' SSO login (#5023) in the SAME project, like Kargo: whoever
  # may run Argo CD may run Argo Workflows. argo-server runs the code flow
  # itself, so the client is confidential (web, basic auth, the module's
  # default), redirect <url>/oauth2/callback. Groups come from the same list
  # claim (argocd_roles; argocd catalog cicd/argo-workflows sso.groupsClaim):
  # argocd-admin -> ServiceAccount argo-workflows-sso-admin, argocd-reader ->
  # argo-workflows-sso-viewer.
  argo_workflows = { for name, url in var.argo_workflows : name => trimsuffix(url, "/") }
  argo_workflows_apps = {
    for name, url in local.argo_workflows : name => {
      redirect_uris             = ["${url}/oauth2/callback"]
      post_logout_redirect_uris = ["${url}/"]
    }
  }

  # Argo CD matches RBAC groups only against a claim that is a string or a
  # list (util/jwt GetScopeValues, checked on v3.6.1). ZITADEL puts the roles
  # into the token as a map (urn:zitadel:iam:org:project:roles), so the action
  # zitadel_action.argocd_roles copies the keys of THIS project's grants into
  # a flat list under this claim.
  argocd_roles_claim = "argocd_roles"

  # Grafana's generic OAuth login (#4697): the server runs the code flow with
  # PKCE (confidential client, basic auth) and maps the project roles of the
  # ID token to Admin / Editor / Viewer (role_attribute_path). UI only.
  grafanas = { for name, url in var.grafanas : name => trimsuffix(url, "/") }
  grafana_apps = {
    for name, url in local.grafanas : name => {
      redirect_uris             = ["${url}/login/generic_oauth"]
      post_logout_redirect_uris = ["${url}/login"]
    }
  }

  # Harbor login (#5023): Harbor runs the code flow server side (confidential
  # web client) and keeps a refresh token, which keeps the CLI secret of
  # `docker login` valid past the ID token's lifetime. Its groups claim must be
  # a list; the action zitadel_action.harbor_groups copies the keys of THIS
  # project's grants into harbor_groups_claim.
  harbors = { for name, url in var.harbors : name => trimsuffix(url, "/") }
  harbor_apps = {
    for name, url in local.harbors : name => {
      redirect_uris             = ["${url}/c/oidc/callback"]
      post_logout_redirect_uris = ["${url}/"]
      grant_types               = ["OIDC_GRANT_TYPE_AUTHORIZATION_CODE", "OIDC_GRANT_TYPE_REFRESH_TOKEN"]
    }
  }
  harbor_groups_claim = "harbor_groups"

  # Rancher login (#5023): Rancher's genericoidc provider runs the code flow
  # server side (confidential web client), callback <url>/verify-auth. Its
  # groups claim must be a list; the action zitadel_action.rancher_groups
  # copies the keys of THIS project's grants into rancher_groups_claim, and
  # the Rancher side binds those groups to global roles
  # (clusters/labul/vsphere/platform-sthings/rancher-oidc).
  ranchers = { for name, url in var.ranchers : name => trimsuffix(url, "/") }
  rancher_apps = {
    for name, url in local.ranchers : name => {
      redirect_uris             = ["${url}/verify-auth"]
      post_logout_redirect_uris = ["${url}/"]
    }
  }
  rancher_groups_claim = "rancher_groups"

  # MinIO console login (#5023): the console runs the code flow server side
  # (confidential web client). MinIO reads its policies from a claim that must
  # be a string or a list of policy names; ZITADEL sends roles as a map, so the
  # action zitadel_action.minio_policy puts the policies of THIS project's
  # grants, mapped as below, into a flat list under minio_policy_claim.
  minios = { for name, url in var.minios : name => trimsuffix(url, "/") }
  minio_apps = {
    for name, url in local.minios : name => {
      redirect_uris             = ["${url}/oauth_callback"]
      post_logout_redirect_uris = ["${url}/login"]
    }
  }
  minio_policy_claim = "minio_policy"

  # Kasten K10 (flux infra/k10 components/oidc): K10 impersonates the user
  # with groups from a claim that must be a LIST; ZITADEL sends the project
  # roles as a map. zitadel_action.kubernetes_groups copies the roles of the
  # kubernetes project into this claim, so K10's groups (prefixed zitadel:)
  # equal what the apiserver's CEL builds and oidc-rbac binds.
  kubernetes_groups_claim = "kubernetes_groups"
  minio_role_policies = {
    "minio-admin"     = "consoleAdmin"
    "minio-readwrite" = "readwrite"
    "minio-readonly"  = "readonly"
  }

  # Kubernetes logins (#4879): ONE native app per lab, trusted as audience by
  # the kube-apiserver of every RKE2 cluster of the lab. kubelogin
  # (kubectl oidc-login) runs the code flow with PKCE on a loopback port
  # (its defaults 8000, fallback 18000) or the device flow; refresh tokens
  # keep a session alive past the ID token. Public client: the client ID is
  # not a secret, so it goes into git (the clusters' authentication config).
  # The apiserver reads email (username) and the project roles (groups) from
  # the ID token.
  kubernetes_app = {
    (var.kubernetes_app_name) = {
      redirect_uris    = ["http://localhost:8000", "http://localhost:18000"]
      app_type         = "OIDC_APP_TYPE_NATIVE"
      auth_method_type = "OIDC_AUTH_METHOD_TYPE_NONE"
      grant_types      = ["OIDC_GRANT_TYPE_AUTHORIZATION_CODE", "OIDC_GRANT_TYPE_DEVICE_CODE", "OIDC_GRANT_TYPE_REFRESH_TOKEN"]
    }
  }

  # Headlamp on the lab's RKE2 clusters (#4879): ONE web client per lab with a
  # redirect per cluster, in the kubernetes project, so its ID token carries
  # the same k8s-* roles as kubelogin's. Its client ID is lab-wide too and is
  # the second audience of every cluster's authentication config. Headlamp
  # runs the code flow server side (confidential, basic auth); the secret is
  # lab-wide. A new cluster is a new entry: the client ID does not change.
  kubernetes_headlamps = { for name, url in var.kubernetes_headlamps : name => trimsuffix(url, "/") }
  kubernetes_headlamp_app = length(local.kubernetes_headlamps) == 0 ? {} : {
    (var.kubernetes_headlamp_app_name) = {
      redirect_uris             = [for name in sort(keys(local.kubernetes_headlamps)) : "${local.kubernetes_headlamps[name]}/oidc-callback"]
      post_logout_redirect_uris = [for name in sort(keys(local.kubernetes_headlamps)) : "${local.kubernetes_headlamps[name]}/"]
    }
  }

  # oauth2-proxy (#5023): one confidential web app per cluster, shared by
  # every proxy on it (one Secret, one cookie for the cluster domain).
  kubernetes_oauth2_proxy_apps = {
    for cluster, urls in var.kubernetes_oauth2_proxies : "oauth2-proxy-${cluster}" => {
      redirect_uris             = [for url in sort(urls) : "${trimsuffix(url, "/")}/oauth2/callback"]
      post_logout_redirect_uris = [for url in sort(urls) : "${trimsuffix(url, "/")}/"]
    }
  }

  backstage_app_names = concat(keys(local.backstage_apps), keys(local.claims_cli_app), keys(local.claim_machinery_portal_apps))
}

# Org lookup (default org `ZITADEL`) and the human users of
# users.auto.tfvars. Their roles are granted per project below.
module "users" {
  source = "git::https://github.com/stuttgart-things/zitadel-base-setup//modules/org-users?ref=v0.2.0"

  org_id                 = var.org_id
  users                  = var.users
  user_initial_passwords = var.user_initial_passwords
}

# sthings-portal login (#4118): project sthings-portal, roles portal-admin /
# portal-user, one client per portal and per oidc_apps entry (Headlamp).
module "portal" {
  source = "git::https://github.com/stuttgart-things/zitadel-base-setup//modules/oidc-project?ref=v0.2.0"

  org_id       = module.users.org_id
  project_name = "sthings-portal"
  roles        = var.portal_project_roles
  apps         = merge(local.portal_apps, local.other_apps)
  user_ids     = module.users.user_ids
  user_roles   = { for name, u in var.users : name => u.roles }
}

# sthings-backstage login (sthings-backstage#200) and claim-machinery-api
# order auth (#4380). claim-machinery-api has no project of its own: it
# accepts tokens of this project (AUTH_OIDC_AUDIENCE = its ID), because the
# identity-bound parameters map exactly the Backstage roles to groups, so a
# user orders for their team with the roles Backstage shows the order under.
# Hence the claims CLI, the machine users and the portals in front of the API
# are clients / users of this project too: ZITADEL asserts only the roles of
# the client's own project (checked on v4.19.2, #4380).
module "backstage" {
  source = "git::https://github.com/stuttgart-things/zitadel-base-setup//modules/oidc-project?ref=v0.2.0"

  org_id        = module.users.org_id
  project_name  = "sthings-backstage"
  roles         = var.backstage_project_roles
  apps          = merge(local.backstage_apps, local.claims_cli_app, local.claim_machinery_portal_apps)
  user_ids      = module.users.user_ids
  user_roles    = var.backstage_roles
  machine_users = var.claim_machinery_machine_users
}

# Personal Vault login via OIDC (#4605): project vault, one client per Vault.
# Only where the lab has a Vault entry in var.vaults. The Vault side (auth
# method, roles bound to these role keys) is in the Vault's own root, e.g.
# clusters/labda/vsphere/vault-vsphere/terraform/oidc.tf.
module "vault" {
  source = "git::https://github.com/stuttgart-things/zitadel-base-setup//modules/oidc-project?ref=v0.2.0"
  count  = length(var.vaults) > 0 ? 1 : 0

  org_id       = module.users.org_id
  project_name = "vault"
  roles        = var.vault_project_roles
  apps         = local.vault_apps
  user_ids     = module.users.user_ids
  user_roles   = var.vault_roles
}

# Argo CD login via OIDC (#4595, #4596): project argocd, one client per Argo
# CD. Only where the lab has an entry in var.argocds. The Argo CD side
# (argocd-cm oidc.config, argocd-rbac-cm) is flux's argo-cd-oidc component,
# switched on in the platform cluster's cicd/platform.yaml.
module "argocd" {
  source = "git::https://github.com/stuttgart-things/zitadel-base-setup//modules/oidc-project?ref=v0.2.0"
  count  = length(var.argocds) + length(var.kargos) + length(var.argo_workflows) > 0 ? 1 : 0

  org_id       = module.users.org_id
  project_name = "argocd"
  roles        = var.argocd_project_roles
  apps         = local.argocd_apps
  user_ids     = module.users.user_ids
  user_roles   = var.argocd_roles
}

# Grafana login via OIDC (#4697): project grafana, one client per Grafana.
# Only where the lab has an entry in var.grafanas. The Grafana side
# (grafana.ini auth.generic_oauth) is a patch on kube-prometheus-stack in the
# platform cluster's infra/platform.yaml. Grafana reads the roles map
# (urn:zitadel:iam:org:project:roles) directly, no action needed.
module "grafana" {
  source = "git::https://github.com/stuttgart-things/zitadel-base-setup//modules/oidc-project?ref=v0.2.0"
  count  = length(var.grafanas) > 0 ? 1 : 0

  org_id       = module.users.org_id
  project_name = "grafana"
  roles        = var.grafana_project_roles
  apps         = local.grafana_apps
  user_ids     = module.users.user_ids
  user_roles   = var.grafana_roles
}

# Harbor login via OIDC (#5023): project harbor, one client per Harbor. Only
# where the lab has an entry in var.harbors. The Harbor side is flux's
# harbor-oidc component (CONFIG_OVERWRITE_JSON from a Secret), switched on in
# the platform cluster's apps/platform.yaml.
module "harbor" {
  source = "git::https://github.com/stuttgart-things/zitadel-base-setup//modules/oidc-project?ref=v0.2.0"
  count  = length(var.harbors) > 0 ? 1 : 0

  org_id       = module.users.org_id
  project_name = "harbor"
  roles        = var.harbor_project_roles
  apps         = local.harbor_apps
  user_ids     = module.users.user_ids
  user_roles   = var.harbor_roles
}

# Rancher login via OIDC (#5023): project rancher, one client per Rancher.
# Only where the lab has an entry in var.ranchers. The Rancher side
# (rancher2_auth_config_generic_oidc, group -> global role bindings) is its
# own root, clusters/labul/vsphere/platform-sthings/rancher-oidc.
module "rancher" {
  source = "git::https://github.com/stuttgart-things/zitadel-base-setup//modules/oidc-project?ref=v0.2.0"
  count  = length(var.ranchers) > 0 ? 1 : 0

  org_id       = module.users.org_id
  project_name = "rancher"
  roles        = var.rancher_project_roles
  apps         = local.rancher_apps
  user_ids     = module.users.user_ids
  user_roles   = var.rancher_roles
}

# MinIO console login via OIDC (#5023): project minio, one client per MinIO
# console. Only where the lab has an entry in var.minios. The MinIO side is
# flux's minio-oidc component (MINIO_IDENTITY_OPENID_*), switched on in the
# platform cluster's apps/platform.yaml.
module "minio" {
  source = "git::https://github.com/stuttgart-things/zitadel-base-setup//modules/oidc-project?ref=v0.2.0"
  count  = length(var.minios) > 0 ? 1 : 0

  org_id       = module.users.org_id
  project_name = "minio"
  roles        = var.minio_project_roles
  apps         = local.minio_apps
  user_ids     = module.users.user_ids
  user_roles   = var.minio_roles
}

# Kubernetes logins via OIDC (#4879): project kubernetes, one native client
# per lab (local.kubernetes_app). Roles are lab-wide: a grant here applies on
# every cluster of the lab; what a role may do is RBAC in git, bound to
# zitadel:<role> (the groups CEL of the authentication config).
module "kubernetes" {
  source = "git::https://github.com/stuttgart-things/zitadel-base-setup//modules/oidc-project?ref=v0.2.0"

  org_id       = module.users.org_id
  project_name = "kubernetes"
  roles        = var.kubernetes_project_roles
  apps         = merge(local.kubernetes_app, local.kubernetes_headlamp_app, local.kubernetes_oauth2_proxy_apps)
  user_ids     = module.users.user_ids
  user_roles   = var.kubernetes_roles
}

# The flat role list Argo CD's RBAC needs (local.argocd_roles_claim, see
# locals): a ZITADEL action (v1) on "pre userinfo creation" of the token
# flow. It runs for every token of the org, but only adds the claim when the
# user holds roles on the argocd project; other clients ignore an unknown
# claim. With id_token_userinfo_assertion (the module default) the claim is
# in the ID token, where argocd-server reads it.
#
# allowed_to_fail: a broken script must not lock everyone out of every app
# of the org -- the Argo CD login then lacks the claim and RBAC falls back to
# policy.default.
resource "zitadel_action" "argocd_roles" {
  count = length(module.argocd)

  org_id          = module.users.org_id
  name            = "argocdRoles" # must equal the function name
  timeout         = "10s"
  allowed_to_fail = true
  script          = <<-EOT
    function argocdRoles(ctx, api) {
      var grants = ctx.v1.user.grants;
      if (grants == undefined || grants.count == 0) {
        return;
      }
      var roles = [];
      grants.grants.forEach(function (grant) {
        if (grant.projectId !== '${module.argocd[0].project_id}') {
          return;
        }
        grant.roles.forEach(function (role) {
          roles.push(role);
        });
      });
      if (roles.length > 0) {
        api.v1.claims.setClaim('${local.argocd_roles_claim}', roles);
      }
    }
  EOT
}

resource "zitadel_action" "harbor_groups" {
  count = length(module.harbor)

  org_id          = module.users.org_id
  name            = "harborGroups" # must equal the function name
  timeout         = "10s"
  allowed_to_fail = true
  script          = <<-EOT
    function harborGroups(ctx, api) {
      var grants = ctx.v1.user.grants;
      if (grants == undefined || grants.count == 0) {
        return;
      }
      var groups = [];
      grants.grants.forEach(function (grant) {
        if (grant.projectId !== '${module.harbor[0].project_id}') {
          return;
        }
        grant.roles.forEach(function (role) {
          groups.push(role);
        });
      });
      if (groups.length > 0) {
        api.v1.claims.setClaim('${local.harbor_groups_claim}', groups);
      }
    }
  EOT
}

resource "zitadel_action" "rancher_groups" {
  count = length(module.rancher)

  org_id          = module.users.org_id
  name            = "rancherGroups" # must equal the function name
  timeout         = "10s"
  allowed_to_fail = true
  script          = <<-EOT
    function rancherGroups(ctx, api) {
      var grants = ctx.v1.user.grants;
      if (grants == undefined || grants.count == 0) {
        return;
      }
      var groups = [];
      grants.grants.forEach(function (grant) {
        if (grant.projectId !== '${module.rancher[0].project_id}') {
          return;
        }
        grant.roles.forEach(function (role) {
          groups.push(role);
        });
      });
      if (groups.length > 0) {
        api.v1.claims.setClaim('${local.rancher_groups_claim}', groups);
      }
    }
  EOT
}

resource "zitadel_action" "minio_policy" {
  count = length(module.minio)

  org_id          = module.users.org_id
  name            = "minioPolicy" # must equal the function name
  timeout         = "10s"
  allowed_to_fail = true
  script          = <<-EOT
    function minioPolicy(ctx, api) {
      var grants = ctx.v1.user.grants;
      if (grants == undefined || grants.count == 0) {
        return;
      }
      var policyOf = ${jsonencode(local.minio_role_policies)};
      var policies = [];
      grants.grants.forEach(function (grant) {
        if (grant.projectId !== '${module.minio[0].project_id}') {
          return;
        }
        grant.roles.forEach(function (role) {
          if (policyOf[role] !== undefined) {
            policies.push(policyOf[role]);
          }
        });
      });
      if (policies.length > 0) {
        api.v1.claims.setClaim('${local.minio_policy_claim}', policies);
      }
    }
  EOT
}

# The flat role list of the kubernetes project (local.kubernetes_groups_claim)
# for clients that cannot read the roles map -- Kasten K10's OIDC login. Not
# counted: the kubernetes project exists in every lab.
resource "zitadel_action" "kubernetes_groups" {
  org_id          = module.users.org_id
  name            = "kubernetesGroups" # must equal the function name
  timeout         = "10s"
  allowed_to_fail = true
  script          = <<-EOT
    function kubernetesGroups(ctx, api) {
      var grants = ctx.v1.user.grants;
      if (grants == undefined || grants.count == 0) {
        return;
      }
      var groups = [];
      grants.grants.forEach(function (grant) {
        if (grant.projectId !== '${module.kubernetes.project_id}') {
          return;
        }
        grant.roles.forEach(function (role) {
          groups.push(role);
        });
      });
      if (groups.length > 0) {
        api.v1.claims.setClaim('${local.kubernetes_groups_claim}', groups);
      }
    }
  EOT
}

# ONE resource per org, flow and trigger: it owns the complete action list of
# "pre userinfo creation". Another action for that trigger goes into
# action_ids here, not into a second zitadel_trigger_actions (the two would
# overwrite each other). Before #4596 the trigger had no actions in either lab.
resource "zitadel_trigger_actions" "pre_userinfo" {
  # Always 1 since kubernetes_groups (uncounted), but kept as a count so the
  # address stays pre_userinfo[0] -- dropping it would plan a replace.
  count = 1

  org_id       = module.users.org_id
  flow_type    = "FLOW_TYPE_CUSTOMISE_TOKEN"
  trigger_type = "TRIGGER_TYPE_PRE_USERINFO_CREATION"
  action_ids   = concat(zitadel_action.argocd_roles[*].id, zitadel_action.minio_policy[*].id, zitadel_action.harbor_groups[*].id, zitadel_action.rancher_groups[*].id, [zitadel_action.kubernetes_groups.id])
}

# Token lifetimes of the whole instance (#4981). They apply to EVERY client:
# portals, Backstage, Argo CD, Kargo, Grafana, Vault, Headlamp, kubelogin.
# ID and access tokens last a working day (8 h, ZITADEL's default is 12 h):
# a kube-apiserver checks only `exp`, so a revoked role takes effect at the
# next refresh, 8 h at the latest. Clients with offline_access (kubelogin,
# Backstage) refresh silently; refresh tokens keep the values below.
# Durations as Go prints them ("8h0m0s"), as the API returns them: "8h"
# would show a diff on every plan.
#
# This resource sets an existing instance setting: there is nothing to
# create, and a destroy does not reset it. The data source shows the values
# as they are before an apply (output oidc_settings_live).
data "zitadel_default_oidc_settings" "live" {}

resource "zitadel_default_oidc_settings" "this" {
  id_token_lifetime             = var.oidc_id_token_lifetime
  access_token_lifetime         = var.oidc_access_token_lifetime
  refresh_token_idle_expiration = var.oidc_refresh_token_idle_expiration
  refresh_token_expiration      = var.oidc_refresh_token_expiration
}
